"""Tests for Antigravity (`agy`) subscription Live Voice mode."""

from __future__ import annotations

import asyncio
import struct

from colleo.live import make_backend
from colleo.live.antigravity import AntigravityLiveBackend
from colleo.types import Frame


class _StubAGYProvider:
    def __init__(self, reply: str) -> None:
        self.reply = reply
        self.seen_images = 0
        self.seen_messages = []

    async def stream(self, messages, images=()):
        self.seen_messages = list(messages)
        self.seen_images = len(images)
        yield self.reply


def _pcm(amp: int, ms: int, rate: int = 16_000) -> bytes:
    n = int(rate * ms / 1000)
    return struct.pack("<" + "h" * n, *([amp] * n))


def test_make_backend_resolves_antigravity_and_agy_aliases():
    b1 = make_backend("antigravity-live:auto", None)
    b2 = make_backend("agy-live:auto-saver", None)
    assert isinstance(b1, AntigravityLiveBackend) and b1.model == "auto"
    assert isinstance(b2, AntigravityLiveBackend) and b2.model == "auto-saver"


def test_agy_live_voice_turn_emits_transcript_and_tool_call():
    stub = _StubAGYProvider('open "Safari"\nclarify "Which tab?"')
    backend = AntigravityLiveBackend(
        "auto",
        provider=stub,
        transcriber=lambda pcm, rate: "open Safari",
        silence_ms=200,
    )

    async def run():
        await backend.connect("system prompt", [])
        await backend.send_frame(Frame(seq=1, t=0.0, width=100, height=100, jpeg=b"jpg"))
        # Voiced audio followed by silence triggers VAD end-of-utterance -> AGY planning
        await backend.send_audio(_pcm(5000, 120), 16_000)
        await backend.send_audio(_pcm(0, 250), 16_000)
        await backend.close()
        out = []
        async for ev in backend.events():
            out.append(ev)
        return out

    events = asyncio.run(run())
    kinds = [e.kind for e in events]
    assert "activity" in kinds
    assert "transcript_in" in kinds
    assert "tool_call" in kinds
    assert "turn_complete" in kinds
    tc = next(e for e in events if e.kind == "tool_call")
    assert tc.name == "act"
    assert tc.args["lines"] == ['open "Safari"', 'clarify "Which tab?"']
    assert stub.seen_images == 1


def test_agy_live_send_text_and_barge_in():
    stub = _StubAGYProvider('say "Done"')
    backend = AntigravityLiveBackend("auto", provider=stub)

    async def run():
        await backend.connect("system", [])
        await backend.send_text("say hello")
        await backend.close()
        return [e async for e in backend.events()]

    events = asyncio.run(run())
    assert any(e.kind == "transcript_in" and e.text == "say hello" for e in events)
    assert any(e.kind == "tool_call" and e.args["lines"] == ['say "Done"'] for e in events)
