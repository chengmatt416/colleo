"""Continuous voice for every model: talk any time, also while a task runs.

The microphone streams in; each utterance is found by the VAD, turned into
text, checked (is it meant for Colleo, is it finished?) and handed to
`Session.take_words`, which starts, steers, queues, answers or stops. Nothing
here waits inside the microphone path, and speech alone never stops a task.

Two sources for the text, picked by the user (Settings > Voice):

  voice:mac       on this computer only: the local Whisper server or a
                  downloaded model, else Apple's speech through the app
  voice:provider  the model's company: Antigravity hears the recording itself;
                  OpenAI, Gemini and the others use their speech-to-text

It stands in for a LiveAgent in `Session.live`.
"""

from __future__ import annotations

import asyncio
import base64
import re
import uuid
from types import SimpleNamespace

from ..audio import local_speech
from ..audio.early import EarlyTranscriber
from ..audio.local_speech import LocalSpeechError
from ..audio.stt import APPLE, NO_APP, AudioTooLong, MissingSTTKey, make_stt, voice_stays_local
from ..audio.utterance import clean_transcript, heard_speech, is_stop
from ..audio.vad import EnergyVAD
from ..audio.voice import INTENT_COMPLETE, stt_failure_reason
from ..config import split_spec
from ..decide import base as dq
from ..decide import get_decider
from ..redact import redact
from . import commander, intent

RATE = 24000
HANGOVER_MS = 600
UNFINISHED_WAIT_S = 2.5  # how long an unfinished sentence waits for its rest
BUSY_WAIT_S = 20.0  # the last step may still be ending when the user speaks
JUDGE_TIMEOUT_S = 2.5
APPLE_TIMEOUT_S = 12.0  # plus a quarter of the recording's length
MAX_SPEECH_S = 120  # as push to talk; a longer recording would not fit one message to the app
MAX_WAITING = 4  # utterances not transcribed yet; older ones are dropped
AGY_VENDORS = {"antigravity", "agy"}
# The speech-to-text of a model company, for a model picked there.
VENDOR_STT = {
    "openai": "openai:gpt-4o-mini-transcribe",
    "gemini": "gemini:",
    "groq": "groq:whisper-large-v3-turbo",
    "deepseek": "deepseek:",
}
_TRAILS_OFF = re.compile(
    r"(?:\b(?:and|or|but|the|a|an|to|of|for|with|in|on|at|from|then|so|because|my|your|this|um+|uh+|er+|like)|"
    r"\.\.\.|…|,|，|、|然後|然后|還有|还有|跟|和|那個|那个|就是)\s*$",
    re.I,
)


class VoiceUnavailable(ValueError):
    """Continuous voice cannot start, in words for the user."""


def source_of(spec: str) -> str | None:
    """ "mac" or "provider" for a live spec this pipeline serves, else None."""
    vendor, rest = split_spec(spec)
    if vendor == "voice":
        return "provider" if rest == "provider" else "mac"
    if vendor.removesuffix("-live") in AGY_VENDORS:
        return "provider"
    return None


class AppleSpeech:
    """Apple's on-device recognizer in the app. In continuous voice the app
    still has the audio it just sent, so only the frame range travels (`span`);
    any other recording, such as one from a phone, goes along."""

    name = "apple:on-device"

    def __init__(self, session):
        self.s = session
        self.span = None

    async def transcribe(self, pcm: bytes, rate: int) -> str:
        key = "u_" + uuid.uuid4().hex
        if "speech.local" not in self.s.capabilities:
            raise LocalSpeechError("Apple speech needs the Colleo app.", NO_APP)
        if self.span is not None:
            (first, last), more = self.span, {}
        else:
            if len(pcm) > MAX_SPEECH_S * rate * 2:
                raise AudioTooLong("Apple", len(pcm) / rate / 2, MAX_SPEECH_S)
            first = last = 0
            more = {"audio": base64.b64encode(pcm).decode(), "rate": rate}
        limit = APPLE_TIMEOUT_S + len(pcm) / rate / 2 / 4
        text = await self.s.request(key, "speech.request", limit, utterance_id=key, from_seq=first, to_seq=last, **more)
        if not isinstance(text, str):
            raise RuntimeError("Apple speech did not answer")
        return text


class AgySpeech:
    """The user's Antigravity plan listens to the recording itself."""

    name = "antigravity"

    def __init__(self, provider):
        self.provider = provider

    async def transcribe(self, pcm: bytes, rate: int) -> str:
        return await self.provider.transcribe(pcm, rate)


def pick_stt(session, source: str):
    cfg = session.cfg
    if source == "mac":
        if split_spec(cfg.stt)[0] == APPLE:
            return AppleSpeech(session)
        if voice_stays_local(cfg) or split_spec(cfg.stt)[0] == "fake":
            return make_stt(cfg.stt, cfg)
        if (spec := local_speech.downloaded()) is not None:
            return make_stt(spec, cfg)
        if "speech.local" in session.capabilities:
            return AppleSpeech(session)
        raise VoiceUnavailable("No speech model on this computer. Download one in Settings > Voice.")
    if voice_stays_local(cfg):
        raise VoiceUnavailable("Voice stays on this Mac is on. Pick On this Mac, or turn it off in Settings > Voice.")
    vendor = split_spec(cfg.provider)[0]
    if vendor in AGY_VENDORS:
        from ..providers import get_provider

        return AgySpeech(get_provider(cfg.provider, cfg))
    if split_spec(cfg.stt)[0] == "fake":
        return make_stt(cfg.stt, cfg)
    for spec in (VENDOR_STT.get(vendor), cfg.stt):
        if spec is None or split_spec(spec)[0] == "off":
            continue
        try:
            has_key = cfg.api_key(split_spec(spec)[0]) is not None
        except Exception:
            has_key = False
        if has_key:
            return make_stt(spec, cfg)
    raise VoiceUnavailable(
        "Your model cannot take audio with the keys saved here. Pick On this Mac in Settings > Voice."
    )


class HandsFree:
    """One continuous voice session."""

    def __init__(self, session, spec: str, call: bool = False):
        self.s = session
        self.call = call  # a quick call: what is said is meant for Colleo
        self.source = source_of(spec) or "mac"
        self.stt = pick_stt(session, self.source)
        self.backend = SimpleNamespace(name=f"voice:{self.source}", max_fps=1.0)
        try:
            self.decider = get_decider(session.cfg.decider, session.cfg)
        except Exception:
            self.decider = None
        self.vad = EnergyVAD(rate=RATE, hangover_ms=HANGOVER_MS)
        self.jobs: asyncio.Queue = asyncio.Queue()
        self.worker = None
        self.early = None
        self.seqs: list[int] = []  # of the chunks the VAD may still put in an utterance
        self.held = ""  # an unfinished sentence waiting for its rest
        self.flusher = None
        self.failures = 0
        self.speaking = False
        self._notices = set()

    async def start(self):
        warm = getattr(self.stt, "warm", None)
        if warm is not None:
            self._spawn(warm())
        self.worker = asyncio.create_task(self._work())

    def cancel_tools(self):
        """Stop was pressed: nothing said before it starts anything now."""
        self._drop_held()
        while not self.jobs.empty():
            self.jobs.get_nowait()
        return []

    async def close(self):
        self._drop_held()
        if self.early is not None:
            self.early.cancel()
        tasks = [t for t in (self.worker, *self._notices) if t is not None]
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)

    # ------------------------------------------------------------ hearing
    def feed_audio(self, pcm: bytes, seq: int = 0):
        """From the socket: never waits."""
        self.seqs.append(seq)
        events = self.vad.feed(pcm, emit_speech=False)
        for ev in events:
            if ev.kind == "start":
                self.speaking = True
                self._cancel_flush()
                if self._transcribes_here:
                    self.early = EarlyTranscriber(self.stt, RATE, noise_db=self.vad.noise_db)
                self._spawn(self.s.emit("live.activity", who="user", active=True))
            elif ev.kind == "end":
                self.speaking = False
                early, self.early = self.early, None
                while self.jobs.qsize() >= MAX_WAITING:
                    self.jobs.get_nowait()
                span = (self.seqs[0], self.seqs[-1])
                self.seqs.clear()
                self.jobs.put_nowait((ev.pcm, span, early))
                self._spawn(self.s.emit("live.activity", who="user", active=False))
        if self.early is not None and not events:
            self.early.feed(pcm, self.vad.utterance)
        if not self.speaking:
            del self.seqs[:-10]  # the VAD's pre-roll

    @property
    def _transcribes_here(self):
        return self.source == "mac" and not isinstance(self.stt, AppleSpeech)

    async def _work(self):
        while True:
            pcm, span, early = await self.jobs.get()
            try:
                await self._utterance(pcm, span, early)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                await self.s.emit("error", code="audio", message=redact(str(exc))[:200])

    async def _utterance(self, pcm, span, early):
        if not heard_speech(pcm, RATE):
            return
        try:
            text = await early.take() if early is not None else None
            if text is None:
                if isinstance(self.stt, AppleSpeech):
                    self.stt.span = span
                text = await self.stt.transcribe(pcm, RATE)
        except Exception as exc:
            self.failures += 1
            if self.failures in (1, 5):  # say it once, and again if it keeps failing
                why = "no key for speech" if isinstance(exc, MissingSTTKey) else stt_failure_reason(exc)
                await self.s.emit("error", code="audio", message=f"Could not hear that: {why}"[:200])
            return
        self.failures = 0
        text = clean_transcript(text)
        if text:
            await self.heard(text)

    # ------------------------------------------------------------ understanding
    async def heard(self, text):
        """One transcript: stop at once, answer an open question, wait for the
        rest of an unfinished sentence, or hand it over."""
        s = self.s
        if commander.is_echo(text, list(s.said_lines), s.clock.now()):
            return
        if is_stop(text) and (not self.call or s.turn_busy() or s.work is not None):
            self._drop_held()
            await self._show(text)
            await s.stop()
            return
        if s.answer_prompt(text):
            await self._show(text)
            return
        text, self.held = f"{self.held} {text}".strip(), ""
        self._cancel_flush()
        work, busy = s.work, s.turn_busy()
        task = work.title if work is not None else ""
        if not task and busy:
            current = s.tasks.get(s.current) if s.current else None
            task = current.title if current else "a task"
        review = work is not None and work.state == "review"
        kind = await intent.judge(s, text, task=task, review=review, call=self.call)
        if kind is None:  # no model could say: the words decide
            meant, complete = await self._judge(text)
            if self.call and commander.hangs_up(text):
                kind = "hang_up"
            elif not meant:
                return
            elif not complete:
                kind = "unfinished"
        if kind == "hang_up":
            s._spawn(s.live_stop())  # a running task goes on
        elif kind == "unfinished":
            self.held = text
            self.flusher = asyncio.create_task(self._flush_later())
        elif kind == "stop":
            await self._show(text)
            await s.stop()
        elif kind != "ignore":
            await self._send(text, kind)

    async def _judge(self, text):
        """(meant for Colleo, a finished request)."""
        trails_off = _TRAILS_OFF.search(text) is not None
        if self.call and self.s.work is None and commander.small_talk(text):
            return False, True
        if self.s.planning is not None:
            return True, not trails_off  # the auto-commander decides what it is
        if self.decider is not None:
            try:
                async with asyncio.timeout(JUDGE_TIMEOUT_S):
                    answers = await self.decider.decide([dq.addressed_to_agent(), INTENT_COMPLETE], text=text)
                p = {a.name: a.probability for a in answers}
                if p.get("addressed_to_agent") is not None:
                    done = p.get(INTENT_COMPLETE.name)
                    return p["addressed_to_agent"] >= (0.2 if self.call else 0.5), not trails_off and (
                        done is None or done >= 0.35
                    )
            except Exception:
                pass
        # Nobody could judge it: only clear instructions start a task.
        return self.call and not commander.small_talk(text) or commander.instruction(text), not trails_off

    async def _flush_later(self):
        await asyncio.sleep(UNFINISHED_WAIT_S)
        self.flusher = None
        text, self.held = self.held, ""
        if text:
            await self._send(text)

    async def _send(self, text, kind=None):
        s = self.s
        try:
            waited = 0.0
            while s.turn_busy() and s.planning is None and s.work is None and waited < BUSY_WAIT_S:
                await asyncio.sleep(0.1)  # between two steps: wait, the words are not lost
                waited += 0.1
            if s.turn_busy() and s.planning is None and s.work is None:
                await s.emit("error", code="busy", message="Still finishing the last step. Say that again.")
                return
            busy = s.planning is not None or s.work is not None
            if not busy:
                await self._show(text)
            route = await s.take_words(text, spoken=True, call=self.call, meant=kind if busy else None)
            if busy and route != "ignore":
                await self._show(text)
        except Exception as exc:
            s.last_error = str(exc)
            code = "missing_key" if type(exc).__name__ == "MissingKey" else "task"
            await s.emit("error", code=code, message=redact(str(exc))[:300])

    async def _show(self, text):
        await self.s.emit("live.transcript", role="user", text=text, final=True)

    # ------------------------------------------------------------ helpers
    def _spawn(self, coro):
        t = asyncio.create_task(coro)
        self._notices.add(t)
        t.add_done_callback(lambda t: (self._notices.discard(t), t.cancelled() or t.exception()))

    def _cancel_flush(self):
        if self.flusher is not None:
            self.flusher.cancel()
            self.flusher = None

    def _drop_held(self):
        self._cancel_flush()
        self.held = ""
