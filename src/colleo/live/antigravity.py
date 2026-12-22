"""Antigravity (`agy`) subscription Live Voice backend.

Lets users with ONLY an Antigravity subscription (`agy login`, zero API keys)
use Colleo's always-on Live Voice mode with real-time barge-in:
- Uses Colleo's energy VAD (`voiced`) to detect speech start/end and emit
  `activity` + `interrupted` immediately when the user speaks over the agent.
- Transcribes speech through Colleo's local/configured STT (never requiring
  an OpenAI or Gemini API key) or accepts direct `send_text` transcripts.
- Streams each spoken turn + latest screen frame through `AntigravityProvider`
  (`agy acp` with Quota-Smart Auto Router: `auto` / `auto-max` / `auto-saver`),
  turning the planner's command lines into Live `tool_call` (`act`) and
  `transcript_out` events.
"""

from __future__ import annotations

import asyncio
from typing import AsyncIterator, Sequence

from ..types import Frame, ToolSpec
from .agent import voiced
from .base import LiveEvent, Usage


class AntigravityLiveBackend:
    """Live voice + screen backend powered purely by the user's `agy` subscription."""

    max_fps = 1.0
    burst_fps = 2.0
    audio_rate = 16_000
    prefers_crops = False

    def __init__(
        self,
        model: str = "auto",
        *,
        provider=None,
        transcriber=None,
        silence_ms: int = 420,
        config=None,
    ) -> None:
        self.model = (model or "auto").strip()
        self.name = f"antigravity-live:{self.model}"
        self.config = config
        self._provider = provider
        self._transcriber = transcriber
        self.silence_s = max(0.15, silence_ms / 1000.0)
        self.q: asyncio.Queue[LiveEvent] = asyncio.Queue()
        self.system = ""
        self.tools: list[str] = []
        self._latest_frame: Frame | None = None
        self._speaking = False
        self._responding = False
        self._quiet_s = 0.0
        self._audio_buf = bytearray()
        self._calls = 0
        self._closed = False
        self.history: list[tuple[str, str]] = []
        self.results: list[tuple[str, dict]] = []

    def _ensure_provider(self):
        if self._provider is None:
            from ..config import load_config
            from ..providers import get_provider

            cfg = self.config if self.config is not None else load_config()
            self._provider = get_provider(f"antigravity:{self.model}", cfg)
        return self._provider

    async def connect(self, system: str, tools: Sequence[ToolSpec]) -> None:
        self.system = system
        self.tools = [t.name for t in tools]
        self._closed = False

    async def send_frame(self, frame: Frame, note: str = "") -> bool:
        self._latest_frame = frame
        return True

    async def send_audio(self, pcm: bytes, rate: int) -> None:
        if self._closed or not pcm:
            return
        dur = len(pcm) / 2.0 / max(rate, 1)
        if voiced(pcm):
            if not self._speaking:
                self._speaking = True
                self._audio_buf.clear()
                if self._responding:
                    self._responding = False
                    await self.q.put(LiveEvent("interrupted"))
                await self.q.put(LiveEvent("activity", active=True))
            self._audio_buf.extend(pcm)
            self._quiet_s = 0.0
            return

        if not self._speaking:
            return

        self._audio_buf.extend(pcm)
        self._quiet_s += dur
        if self._quiet_s >= self.silence_s:
            captured = bytes(self._audio_buf)
            self._audio_buf.clear()
            self._speaking = False
            self._quiet_s = 0.0
            await self.q.put(LiveEvent("activity", active=False))
            await self._handle_utterance(captured, rate)

    async def _handle_utterance(self, pcm: bytes, rate: int) -> None:
        text = ""
        if self._transcriber is not None:
            try:
                out = self._transcriber(pcm, rate)
                if asyncio.iscoroutine(out):
                    out = await out
                text = (out or "").strip()
            except Exception as exc:
                await self.q.put(LiveEvent("error", text=f"AGY live transcription error: {exc}"))
                return
        if not text:
            return
        await self.q.put(LiveEvent("transcript_in", text=text, final=True))
        await self._plan_turn(text)

    async def send_text(self, text: str) -> None:
        if self._closed:
            return
        clean = text.strip()
        if not clean:
            return
        if self._responding:
            self._responding = False
            await self.q.put(LiveEvent("interrupted"))
        await self.q.put(LiveEvent("transcript_in", text=clean, final=True))
        await self._plan_turn(clean)

    async def _plan_turn(self, user_text: str) -> None:
        from ..providers.base import Message

        self._responding = True
        try:
            provider = self._ensure_provider()
            images = [self._latest_frame] if self._latest_frame is not None else []
            recent = "\n".join(f"User: {u}\nAgent: {a}" for u, a in self.history[-4:])
            prompt_body = f"Recent:\n{recent}\n\nUser says: {user_text}" if recent else f"User says: {user_text}"
            messages = [
                Message("system", self.system or "Reply with Colleo command lines ONLY."),
                Message("user", prompt_body),
            ]
            chunks: list[str] = []
            async for piece in provider.stream(messages, images=images):
                if not self._responding or self._closed:
                    return
                if isinstance(piece, str):
                    chunks.append(piece)
            reply = "".join(chunks).strip()
            self.history.append((user_text, reply))
            lines = [ln.strip() for ln in reply.splitlines() if ln.strip() and not ln.strip().startswith("```")]
            if lines:
                self._calls += 1
                await self.q.put(
                    LiveEvent("tool_call", call_id=f"agy_{self._calls}", name="act", args={"lines": lines})
                )
            elif reply:
                await self.q.put(LiveEvent("transcript_out", text=reply, final=True))
            await self.q.put(LiveEvent("turn_complete"))
        except Exception as exc:
            await self.q.put(LiveEvent("error", text=f"AGY live error: {exc}"))
        finally:
            self._responding = False

    async def send_tool_result(self, call_id: str, name: str, result: dict) -> None:
        self.results.append((name, result))
        await self.q.put(LiveEvent("usage", usage=Usage()))

    async def events(self) -> AsyncIterator[LiveEvent]:
        while True:
            ev = await self.q.get()
            yield ev
            if ev.kind == "closed":
                return

    async def close(self) -> None:
        self._closed = True
        self._responding = False
        await self.q.put(LiveEvent("closed"))


def create(model: str, config=None, **kw) -> AntigravityLiveBackend:
    return AntigravityLiveBackend(model or "auto", config=config, **kw)
