"""A quick call: the line stays open and what is said is meant for Colleo."""

import asyncio
import json

import pytest
from test_server import client, send

from colleo.server import commander, intent, voice


@pytest.mark.parametrize("text", ["Hang up.", "okay bye", "Goodbye Colleo", "end the call", "掛斷"])
def test_words_that_hang_up(text):
    assert commander.hangs_up(text)


@pytest.mark.parametrize("text", ["say goodbye to Anna", "open Mail and hang up the banner", "call Ben"])
def test_words_that_do_not(text):
    assert not commander.hangs_up(text)


class Heard:
    """The session as far as HandsFree needs it."""


def call(monkeypatch, on=True):
    monkeypatch.setattr(voice, "pick_stt", lambda s, source: object())
    monkeypatch.setattr(voice, "get_decider", lambda *a: None)

    class S:
        cfg = type("C", (), {"decider": "local"})()
        planning = work = None

    return voice.HandsFree(S(), "voice:mac", call=on)


def test_in_a_call_a_plain_question_is_meant_for_colleo(monkeypatch):
    async def go():
        assert await call(monkeypatch)._judge("What is on my screen?") == (True, True)
        assert await call(monkeypatch)._judge("okay, thanks") == (False, True)
        assert await call(monkeypatch, on=False)._judge("the weather is nice today") == (False, True)

    asyncio.run(go())


def test_its_own_spoken_lines_are_never_a_request():
    async def go():
        async with client("dry-run") as (ws, s):
            await s.emit("say", text="I archived the mail about the parcel.")
            assert commander.is_echo("I archived the mail about the parcel", list(s.said_lines), s.clock.now())

    asyncio.run(go())


def test_the_call_reaches_the_voice_loop(monkeypatch):
    seen = []

    async def go():
        async with client("dry-run") as (ws, s):

            async def start(spec, on=False):
                seen.append((spec, on))

            s.hands_free_start = start
            await send(ws, "live.start", provider="voice:mac", speak=True, call=True)
            for _ in range(50):
                if seen:
                    break
                await asyncio.sleep(0.02)

    asyncio.run(go())
    assert seen == [("voice:mac", True)] and json.dumps(seen)


class Model:
    name = "tap"

    def __init__(self, choice):
        self.choice, self.asked = choice, []

    async def decide(self, questions, *, text="", images=(), state=None):
        self.asked.append((questions[0], text))
        from types import SimpleNamespace

        return [SimpleNamespace(name="intent", choice=self.choice, probability=0.9)]


@pytest.mark.parametrize(
    "choice,expected",
    [("hang_up", "live_stop"), ("stop", "stop"), ("queue", "queue"), ("ignore", None), ("unfinished", "held")],
)
def test_a_model_decides_what_the_words_mean(monkeypatch, choice, expected):
    """Never a word list while a model can say: the words here fit none of them."""
    model = Model(choice)
    did = []

    async def go():
        h = call(monkeypatch)
        s = h.s
        s.said_lines, s.clock, s.current, s.tasks = [], type("K", (), {"now": lambda self: 0.0})(), None, {}
        s.answer_prompt = lambda text: False
        s.tap_model = lambda: model
        s._spawn = asyncio.ensure_future
        s.turn_busy = lambda: True
        s.planning = object()

        async def record(name, *a, **k):
            did.append(name if name != "take" else k["meant"])
            return k.get("meant")

        s.stop = lambda: record("stop")
        s.live_stop = lambda: record("live_stop")
        s.emit = lambda *a, **k: asyncio.sleep(0)
        s.take_words = lambda text, **k: record("take", **k)
        await h.heard("I reckon we are finished talking for today")
        await asyncio.sleep(0.01)
        if h.held:
            did.append("held")
            h._drop_held()

    asyncio.run(go())
    assert did == ([expected] if expected else [])
    question, text = model.asked[0]
    assert "hang_up" in question.options and "finished talking" in text


def test_typed_words_are_always_for_colleo():
    kinds = intent.possible(task="x", review=True, call=False, spoken=False)
    assert "ignore" not in kinds and "hang_up" not in kinds and "approve" in kinds
