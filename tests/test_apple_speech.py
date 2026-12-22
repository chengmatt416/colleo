"""Speech-to-text by Apple's recognizer in the Mac app (`--stt apple`)."""

import asyncio
import base64
import json
import math
import struct

import pytest

from colleo.audio.local_speech import LocalSpeechError
from colleo.audio.stt import make_stt, voice_stays_local
from colleo.config import Config
from colleo.safety.egress import stt_is_local
from colleo.server.voice import AppleSpeech, pick_stt
from test_server import client, send

TONE = b"".join(struct.pack("<h", int(9000 * math.sin(i / 9))) for i in range(24000))


async def with_app(cfg_stt, use, answer="open safari", caps=("speech.local",)):
    """Runs `use(session)` while a stand-in app answers speech requests."""
    asked = []
    async with client("background", capabilities=list(caps)) as (ws, s):
        s.cfg.stt = cfg_stt

        async def app():
            while True:
                e = json.loads(await ws.recv())
                if e["type"] == "speech.request":
                    asked.append(e["data"])
                    await send(ws, "speech.result", utterance_id=e["data"]["utterance_id"], text=answer)

        job = asyncio.create_task(app())
        try:
            return await asyncio.wait_for(use(s), 10), asked
        finally:
            job.cancel()


@pytest.fixture(autouse=True)
def no_downloaded_model(monkeypatch):
    monkeypatch.setattr("colleo.audio.local_speech.downloaded", lambda exclude="": None)


def test_the_recording_goes_to_the_app_and_nowhere_else():
    text, asked = asyncio.run(with_app("apple", lambda s: s.transcribe(TONE)))
    assert text == "open safari" and len(asked) == 1
    assert base64.b64decode(asked[0]["audio"]) == TONE and asked[0]["rate"] == 24000
    cfg = Config(provider="fake", stt="apple")
    assert voice_stays_local(cfg) and stt_is_local("apple", cfg)


def test_a_phone_recording_uses_apple_when_the_chosen_speech_cannot_work():
    text, asked = asyncio.run(with_app("off", lambda s: s.transcribe(TONE, apple=True)))
    assert text == "open safari" and len(asked) == 1

    async def talk_key(s):
        with pytest.raises(Exception):  # noqa: B017
            await s.transcribe(TONE)  # the app has its own copy and falls back itself

    assert asyncio.run(with_app("off", talk_key))[1] == []


def test_the_chosen_speech_comes_first_for_a_phone():
    text, asked = asyncio.run(with_app("fake:chosen", lambda s: s.transcribe(TONE, apple=True)))
    assert text == "chosen" and asked == []


def test_no_answer_or_no_app_is_an_error_and_a_long_recording_is_not_sent():
    async def fails(s):
        with pytest.raises(Exception):  # noqa: B017
            await s.transcribe(TONE)

    assert len(asyncio.run(with_app("apple", fails, answer=None))[1]) == 1
    assert asyncio.run(with_app("apple", fails, caps=()))[1] == []

    async def long(s):
        with pytest.raises(Exception, match="120 s"):
            await s.transcribe(TONE * 121)

    assert asyncio.run(with_app("apple", long))[1] == []
    with pytest.raises(LocalSpeechError):
        make_stt("apple", Config(provider="fake"))


def test_continuous_voice_uses_apple_when_it_is_chosen(monkeypatch):
    monkeypatch.setattr("colleo.audio.local_speech.downloaded", lambda exclude="": "parakeet:v3")

    async def use(s):
        return pick_stt(s, "mac")

    assert isinstance(asyncio.run(with_app("apple", use))[0], AppleSpeech)


def test_push_to_talk_with_apple_starts_the_task():
    async def use(s):
        said = []

        async def start(text, user=False, **kw):
            said.append(text)

        s.start = start
        s.feed_early(TONE)
        assert s.early is None
        await s.listen(TONE)
        return said

    said, asked = asyncio.run(with_app("apple", use))
    assert said == ["open safari"] and len(asked) == 1
