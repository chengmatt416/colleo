"""The decision model on the user's own computer: first, free, and never trusted when unsure."""

import asyncio

import pytest

from colleo.decide.base import Answer, Question
from colleo.decide.device import DeviceDecider

Q = Question("target", "choice", "Which one?", options=["1. Reply", "2. Archive", "none of these"])


class Session:
    def __init__(self, reply):
        self.reply, self.asked = reply, None

    async def request(self, key, kind, timeout, **data):
        assert kind == "decide.request" and data["decide_id"] == key
        self.asked = data
        return self.reply


class Online:
    name = "online"

    def __init__(self):
        self.calls = 0

    async def decide(self, questions, *, text="", images=(), state=None):
        self.calls += 1
        return [Answer(questions[0].name, "choice", choice="2. Archive", confidence=0.9)]

    async def locate(self, instruction, frame):
        return {"confidence": 0.8}


def ask(reply, online=None, q=Q):
    s = Session(reply)
    return s, asyncio.run(DeviceDecider(s, online).decide([q], text="answer Ben"))[0]


def test_a_sure_answer_stays_on_the_computer():
    online = Online()
    s, a = ask([0.8, 0.1, 0.1], online)
    assert (a.choice, a.confidence, online.calls) == ("1. Reply", 0.8, 0)
    assert s.asked["options"] == Q.options and s.asked["text"] == "answer Ben"


@pytest.mark.parametrize("reply", [None, [0.5, 0.3, 0.2], [0.9], [2, 0, 0], [True, 0.0, 0.0], "x"])
def test_unsure_missing_or_broken_answers_go_online(reply):
    online = Online()
    _, a = ask(reply, online)
    assert a.choice == "2. Archive" and online.calls == 1


def test_without_an_online_model_the_caller_sees_how_unsure_it_is():
    assert ask([0.5, 0.3, 0.2])[1].confidence == 0.5
    with pytest.raises(TimeoutError):
        ask(None)


def test_yes_no_questions_are_not_sent_to_it():
    s, _ = ask([1.0], Online(), Question("done", "predicate", "Is it done?"))
    assert s.asked is None


def test_pictures_are_only_read_online():
    assert asyncio.run(DeviceDecider(Session(None), Online()).locate("x", None)) == {"confidence": 0.8}
    assert asyncio.run(DeviceDecider(Session(None)).locate("x", None)) is None
