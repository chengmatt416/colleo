"""Instructive task tests: clarify/choose parsing, prompt, and mid-action asking."""

from __future__ import annotations

import asyncio

from colleo.act.executor import ExecResult
from colleo.brain.loop import ActionTiming, Brain, BrainConfig
from colleo.brain.prompt import system_prompt
from colleo.clock import SessionClock
from colleo.commands import GUIDE_VERBS, MUTATING, Command, Rejected, parse_line
from colleo.safety.gate import Verdict
from colleo.types import Frame


def _frame() -> Frame:
    return Frame(seq=1, t=0.0, width=100, height=100, jpeg=b"")


class _StubRing:
    changes = 0
    seq = 1

    def latest(self, n: int = 1):
        return [_frame()]

    def newest(self):
        return _frame()

    async def wait_first(self, timeout: float = 5):
        return _frame()

    async def wait_change_after(self, t: float, timeout: float, client_t=None):
        return _frame()

    async def wait_for(self, predicate, timeout: float, poll=None):
        return _frame()


class _StubGate:
    held: set[str] = set()
    confirm = None

    def mouse_held(self):
        return False

    async def assess(self, cmd, frame, context, **kwargs):
        return Verdict("allow", "ok")

    async def finalize(self, cmd, verdict):
        return verdict


class _StubSink:
    def __init__(self, clarify_reply=None, decision_reply=None):
        from colleo.act.events import HeldState
        from colleo.safety.killswitch import KillSwitch

        self.held = HeldState()
        self.killswitch = KillSwitch()
        self.clarify_reply = clarify_reply
        self.decision_reply = decision_reply
        self.ran: list[str] = []

    async def execute(self, cmd: Command, frame: Frame | None) -> ExecResult:
        self.ran.append(cmd.verb)
        res = ExecResult(cmd)
        if cmd.verb == "clarify":
            res.clarify_text = self.clarify_reply
        elif cmd.verb == "choose":
            if self.decision_reply is not None:
                res.decision_choice, res.decision_label = self.decision_reply
        return res

    def release_all(self):
        return []


def test_clarify_and_choose_parsing_and_safety_sets():
    c = parse_line('clarify "What should the subject say?"', width=100, height=100)
    assert isinstance(c, Command) and c.verb == "clarify"
    assert c.args["text"] == "What should the subject say?"
    assert "clarify" in GUIDE_VERBS and "clarify" not in MUTATING
    assert "choose" in GUIDE_VERBS and "choose" not in MUTATING

    assert isinstance(parse_line('clarify ""', width=100, height=100), Rejected)
    assert isinstance(parse_line(f'clarify "{"x" * 241}"', width=100, height=100), Rejected)

    ch = parse_line('choose "Which folder?" "Work" "Personal" "Archive"', width=100, height=100)
    assert isinstance(ch, Command) and ch.verb == "choose"
    assert ch.args["prompt"] == "Which folder?"
    assert ch.args["options"] == ["Work", "Personal", "Archive"]
    assert isinstance(parse_line('choose "Pick?" "Only one"', width=100, height=100), Rejected)
    assert isinstance(parse_line('choose "Pick?" "A" "B" "C" "D" "E"', width=100, height=100), Rejected)


def test_system_prompt_includes_instructive_task_guidance():
    on = system_prompt(instructive_task=True)
    off = system_prompt(instructive_task=False)
    assert "Instructive task:" in on
    assert "clarify " in on and "choose " in on
    assert "Instructive task:" not in off


def test_asking_while_acting_feeds_answer_and_skips_speculative_followup():
    sink = _StubSink(clarify_reply="Weekly sync notes")
    brain = Brain(
        provider=None,  # unused: dispatching commands directly
        decider=None,
        ring=_StubRing(),
        executor=sink,
        clock=SessionClock(),
        gate=_StubGate(),
        printer=lambda _: None,
        config=BrainConfig(dry_run=True, instructive_task=True),
    )
    brain.task = "send an email to Alex"

    async def run():
        frame = _frame()
        # Action before asking runs immediately
        c1 = Command("note", {"text": "Opened Mail"}, 'note "Opened Mail"')
        await brain._dispatch(c1, ActionTiming(turn=1, index=0, command=c1.raw), frame)
        # Mid-task clarification pauses, gathers user's answer, and sets _asked_turn
        c2 = Command("clarify", {"text": "What subject?"}, 'clarify "What subject?"')
        await brain._dispatch(c2, ActionTiming(turn=1, index=1, command=c2.raw), frame)
        # Speculative line written after asking is skipped until next turn
        c3 = Command("type", {"text": "guess"}, 'type "guess"')
        await brain._dispatch(c3, ActionTiming(turn=1, index=2, command=c3.raw), frame)

    asyncio.run(run())
    assert sink.ran == ["note", "clarify"]
    assert brain._asked_turn is True
    assert any("Weekly sync notes" in line for line in brain.feedback)
    assert any("skipped: waiting for user answer" in line for line in brain.confirmed)


def test_an_answer_stays_known_for_the_whole_task():
    """Feedback is sent once and each turn may be a new conversation: an answer
    kept only there made the model ask the same question again minutes later."""
    from colleo.brain.prompt import build_context

    brain = Brain(
        provider=None,
        decider=None,
        ring=_StubRing(),
        executor=_StubSink(clarify_reply="Weekly sync", decision_reply=(1, "By file type")),
        clock=SessionClock(),
        gate=_StubGate(),
        printer=lambda _: None,
        config=BrainConfig(dry_run=True, instructive_task=True),
    )
    brain.task = "tidy this folder"

    async def run():
        for i, raw in enumerate(['choose "How to sort?" "By file type" "By topic"', 'clarify "What subject?"']):
            cmd = parse_line(raw, width=100, height=100)
            brain._asked_turn = False
            await brain._dispatch(cmd, ActionTiming(turn=i, index=0, command=raw), _frame())

    asyncio.run(run())
    brain.feedback = []  # what every turn does after it was sent
    for turn in (2, 40):
        text = build_context(
            task=brain.task,
            frame=_frame(),
            turn=turn,
            max_turns=0,
            held="",
            confirmed=[],
            feedback=[],
            answers=brain.answers,
        )
        assert '"How to sort?": "By file type"' in text and '"What subject?": "Weekly sync"' in text
        assert "never ask it again" in text
    assert "never ask it again" not in build_context(
        task="x", frame=_frame(), turn=1, max_turns=0, held="", confirmed=[], feedback=[]
    )
