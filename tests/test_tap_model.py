"""The decision model finds what to tap, and nothing else."""

import asyncio
from types import SimpleNamespace

import pytest

from colleo.config import Config
from colleo.decide import tap_decider
from colleo.decide.base import Answer
from colleo.elements import parse_table
from colleo.point.chooser import ChooserPointer
from colleo.types import Frame

W, H = 1000, 500
FRAME = Frame(jpeg=b"x", width=W, height=H, t=1.0)
TABLE = parse_table(
    dict(
        table="t1",
        frame_seq=1,
        frame=[W, H],
        elements=[
            dict(n=1, role="AXButton", title="Save", x=10, y=10, w=80, h=20),
            dict(n=2, role="AXButton", title="Send", x=10, y=50, w=80, h=20),
            dict(n=3, role="AXButton", title="Undo", x=10, y=90, w=80, h=20, enabled=False),
        ],
    )
)


class Model:
    name = "test"

    def __init__(self, pick=None, sure=0.9, box=None):
        self.pick, self.sure, self.box, self.asked = pick, sure, box, []

    async def decide(self, questions, **_):
        self.asked += questions
        choice = next((o for o in questions[0].options if self.pick and self.pick in o), "none of these")
        return [Answer("target", "choice", choice=choice, probabilities={choice: self.sure})]

    async def locate(self, what, frame):
        return self.box


def tap(model, words, table=TABLE, **kw):
    ran = []

    async def dispatch(line):
        ran.append(line)
        return True

    pointer = ChooserPointer(model, lambda: table)
    result = asyncio.run(pointer.point(words, frames=SimpleNamespace(newest=lambda: FRAME), dispatch=dispatch, **kw))
    return ran, result


BOX = dict(left=0.2, right=0.4, top=0.4, bottom=0.6, confidence=0.9)


def test_from_the_list():
    model = Model("Send")
    ran, result = tap(model, "Click Send")
    assert ran == ["press #2"] and result.status == "done"
    assert not any("Undo" in o for o in model.asked[0].options)  # disabled: nothing to press


@pytest.mark.parametrize(
    "words, line", [("double click Save", "double 50 20"), ("right-click Save", "click 50 20 right")]
)
def test_other_clicks_use_the_place(words, line):
    assert tap(Model("Save"), words)[0] == [line]


def test_from_the_picture_when_the_list_has_nothing():
    assert tap(Model(box=BOX), "Click the logo")[0] == ["click 300 250"]
    assert tap(Model(box=BOX), "Click the logo", table=None)[0] == ["click 300 250"]


@pytest.mark.parametrize("model", [Model("Send", sure=0.3), Model(box={**BOX, "confidence": 0.54}), Model()])
def test_unsure_taps_nothing(model):
    ran, result = tap(model, "Click Send")
    assert ran == [] and result.status == "impossible" and "look" in result.detail


def test_drags_and_stops():
    assert tap(Model("Save"), "Drag Save to the left")[0] == []
    ran, result = tap(Model("Save"), "Click Save", should_stop=lambda: True)
    assert ran == [] and result.status == "stopped"


def test_a_broken_model_is_an_error_not_a_tap():
    class Broken(Model):
        async def decide(self, *a, **k):
            raise OSError("down")

    ran, result = tap(Broken(), "Click Save")
    assert ran == [] and result.status == "error"


def test_it_follows_the_main_model_and_can_be_off(monkeypatch):
    monkeypatch.setenv("OPENROUTER_API_KEY", "k")
    assert tap_decider(Config(provider="openrouter:x/y")).name == "openrouter:typesafe/jev-1.16"
    # A key that is only lying around is never spent.
    assert tap_decider(Config(provider="chatgpt:auto")) is None
    assert tap_decider(Config(provider="openrouter:x/y", chooser="off")) is None


def test_safety_and_routing_use_no_paid_model():
    assert Config().decider == "local"


def test_the_place_in_a_picture_is_checked(monkeypatch):
    from colleo.decide.jev import JevDecider

    model = JevDecider("m", api_key="k", openrouter=True)
    sent = []

    def answer(box, confidence=0.9):
        async def send(body):
            sent.append(body)
            return {"answers": {"target": {"type": "box", "box": box, "confidence": confidence}}}

        monkeypatch.setattr(model, "_send", send)
        return asyncio.run(model.locate("Send", FRAME))

    good = dict(left=0.1, right=0.2, top=0.1, bottom=0.2)
    assert answer(good) == {**good, "confidence": 0.9}
    assert answer({**good, "right": 0.05}) is None  # inside out
    assert answer({**good, "right": 7}) is None
    assert answer(None) is None
