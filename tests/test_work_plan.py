"""Work plans: triage, questions, the proposal, running, repair and follow-ups.
Real WebSocket frames, scripted models, no OS input."""

import asyncio
import json

import pytest

from colleo import workplan as wp
from colleo.decide.fake import FakeDecider
from colleo.providers.fake import FakeProvider
from test_server import send
from test_task_control import CAPS, session

PLAN = [*CAPS, "plan"]
BIG = "research three laptops, compare them, and then write a report in Pages"


def steps(*titles):
    return [{"title": t, "details": [f"do {t}", f"check {t}"], "done_when": f"{t} shows"} for t in titles]


class Model(FakeProvider):
    """Answers each kind of prompt from its own list."""

    def __init__(self, ask=None, draft=None, fix=(), amend=(), turns=()):
        super().__init__()
        self.ask = [ask if ask is not None else {"simple": False, "questions": []}]
        self.draft = list(draft or [{"title": "Laptops", "summary": "s", "steps": steps("Collect", "Write")}])
        self.fix, self.amend, self.turns = list(fix), list(amend), list(turns)
        self.seen = {"ask": [], "draft": [], "fix": [], "amend": [], "turn": []}

    async def stream(self, messages, **kw):
        text = "\n".join(m.content for m in messages)
        kind = next(
            (
                k
                for k, p in (("ask", wp.ASK), ("draft", wp.DRAFT), ("fix", wp.FIX), ("amend", wp.AMEND))
                if messages[0].content == p
            ),
            "turn",
        )
        self.seen[kind].append(text)
        if kind == "turn":
            reply = self.turns.pop(0) if self.turns else 'done "ok"\n'
        else:
            reply = getattr(self, kind).pop(0)
        if callable(reply):
            reply = await reply()
        yield reply if isinstance(reply, str) else json.dumps(reply)


def plans(c):
    return [d for k, d in c.events if k == "plan.updated"]


async def begin(c, text=BIG):
    await send(c.ws, "plan.set", on=True)
    await send(c.ws, "input.text.append", text=text)


async def approve(c):
    p = await c.wait("plan.updated", state="review")
    await send(c.ws, "plan.reply", plan_id=p["plan_id"], action="start", rev=p["rev"])
    return p


@pytest.fixture
def live(monkeypatch):
    def make(model, decider=None, caps=PLAN, **kw):
        d = decider or FakeDecider({"risk": 0.0, "step_done": 0.99})
        monkeypatch.setattr("colleo.server.work.get_provider", lambda *_: model)
        monkeypatch.setattr("colleo.server.work.get_decider", lambda *_: d)
        return session(monkeypatch, model, d, caps, **kw)

    return make


# ------------------------------------------------------------ data
@pytest.mark.parametrize(
    "text,expected",
    [
        ("open Safari", False),
        ("turn the volume down", False),
        ("打開 Safari", False),
        ("make a plan to tidy my desktop", True),
        ("先規劃再整理桌面", True),
        ("research laptops, then compare the prices, after that build a table and finally email it", True),
    ],
)
def test_wording_that_settles_whether_a_plan_is_needed(text, expected):
    assert wp.needs_plan(text) is expected


def test_middling_requests_are_left_to_a_model():
    assert wp.needs_plan("find the invoice from the hotel in my mail and save it to the desktop folder") is None


def test_a_plan_is_read_out_of_chatter_and_fences():
    assert wp.read_json('Here {it} is:\n```json\n{"a": 1}\n```') == {"a": 1}
    with pytest.raises(wp.PlanUnreadable):
        wp.read_json("no")


def planned(*titles):
    w = wp.WorkPlan("r", 1)
    w.propose({"title": "T", "steps": steps(*titles)})
    return w


def test_rework_never_touches_what_ran_and_never_loses_a_step():
    w = planned("a", "b", "c", "d")
    w.finish(w.steps[0], wp.DONE, "fine")
    w.steps[1].status = wp.ACTIVE
    w.rework(
        {"remaining": [{"id": "s1", "title": "hacked"}, {"title": "new"}, {"id": "s4"}, "s99"], "remove": ["s2"]},
        "added",
    )
    assert [(s.title, s.status) for s in w.steps] == [
        ("a", "done"),
        ("b", "active"),
        ("new", "pending"),
        ("d", "pending"),
        ("c", "pending"),
    ]
    assert w.steps[2].origin == "added"


def test_an_edit_of_an_older_version_keeps_what_was_added_since():
    w = planned("a", "b")
    rev = w.rev
    w.append("late")
    w.edit([{"id": "s2", "title": "b!"}], rev)
    assert [s.title for s in w.steps] == ["b!", "late"]  # "a" was removed, "late" was not seen
    w.edit([{"id": "s2", "title": "b!"}], w.rev)
    assert [s.title for s in w.steps] == ["b!"]


def test_a_retry_fits_in_a_full_plan():
    w = planned("a")
    while len(w.steps) < wp.MAX_STEPS:
        w.append(f"x{len(w.steps)}")
    w.finish(w.steps[0], wp.FAILED)
    w.retry(w.steps[0])
    assert w.pending[0].title == "a" and w.pending[0].root == "s1"


# ------------------------------------------------------------ session
def test_questions_then_a_reviewed_plan_that_runs_step_by_step(live):
    m = Model(
        ask={
            "simple": False,
            "questions": [
                {"question": "Which budget?", "options": ["Low", "High"]},
                {"question": "Which language?", "options": ["English", "French"]},
            ],
        },
        turns=["task done 1\nclick 4 6\n", 'done "facts: A, B"\n', 'done "report saved"\n'],
    )

    async def run():
        async with live(m) as (c, s):
            await begin(c)
            q = await c.wait("decision.request")
            assert q["options"] == ["Low", "High", "Something else…"]
            await send(c.ws, "decision.reply", decision_id=q["decision_id"], choice=2, label="High")
            await c.wait("decision.request", 2)
            await send(c.ws, "input.text.append", text="German please")  # words instead of an option
            p = await approve(c)
            assert [x["title"] for x in p["steps"]] == ["Collect", "Write"]
            assert not c.lines()  # nothing ran before the yes
            await c.wait("task.updated", state="done")
            assert plans(c)[-1]["state"] == "done"
            assert "Which budget?\nAnswer: High" in m.seen["draft"][0]
            assert "German please" in m.seen["draft"][0]
            assert any(
                x["steps"]
                and x["steps"][0]["status"] == "active"
                and x["steps"][0]["details"][0]["done"]
                and not x["steps"][0]["details"][1]["done"]
                for x in plans(c)
            )
            assert "facts: A, B" in m.seen["turn"][-1]  # the next step knows the result
            assert len(s.tasks.list()) == 1 and s.work is None

    asyncio.run(run())


def test_a_chore_starts_at_once(live):
    m = Model()

    async def run():
        async with live(m) as (c, _):
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("task.updated", state="done")
            assert not plans(c) and not m.seen["ask"]

    asyncio.run(run())


@pytest.mark.parametrize("choice,asked", [("work", 1), ("chore", 0)])
def test_the_decider_judges_a_middling_request(live, choice, asked):
    m = Model()
    d = FakeDecider({"risk": 0.0, "step_done": 0.99, "needs_plan": choice})

    async def run():
        async with live(m, d) as (c, _):
            await send(
                c.ws,
                "input.text.append",
                text="find the invoice from the hotel in my mail and save it to the desktop folder",
            )
            if asked:
                await approve(c)
            await c.wait("task.updated", state="done")
            assert len(m.seen["ask"]) == asked

    asyncio.run(run())


def test_the_model_may_say_it_is_simple_and_the_plan_leaves_the_screen(live):
    m = Model(ask={"simple": True})

    async def run():
        async with live(m) as (c, _):
            await send(
                c.ws,
                "input.text.append",
                text="research laptops, then compare them, then write a report about all of it",
            )
            await c.wait("task.updated", state="done")
            assert plans(c)[-1]["state"] == "stopped" and not plans(c)[-1]["steps"]

    asyncio.run(run())


def test_a_client_without_the_capability_never_gets_a_plan(live):
    m = Model()

    async def run():
        async with live(m, caps=CAPS) as (c, _):
            await begin(c)
            await c.wait("task.updated", state="done")
            assert not plans(c) and not m.seen["ask"]

    asyncio.run(run())


def test_review_edit_revise_in_words_then_go_ahead(live):
    m = Model(draft=[{"title": "T", "steps": steps("a", "b", "c")}, {"title": "T", "steps": steps("x", "y")}])

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            p = await c.wait("plan.updated", state="review")
            await send(
                c.ws,
                "plan.reply",
                plan_id=p["plan_id"],
                action="edit",
                rev=p["rev"],
                steps=[{"id": "s3", "title": "c"}, {"id": "s1", "title": "a2"}],
            )
            p2 = await c.wait("plan.updated", 2, state="review")
            assert [x["title"] for x in p2["steps"]] == ["c", "a2"]
            await send(c.ws, "plan.reply", plan_id=p["plan_id"], action="start", rev=p["rev"])  # the older version
            await send(c.ws, "input.text.append", text="only use two sources")
            p3 = await c.wait("plan.updated", 4, state="review")
            assert [x["title"] for x in p3["steps"]] == ["x", "y"]
            assert "only use two sources" in m.seen["draft"][1] and not m.seen["turn"]
            await send(c.ws, "input.text.append", text="go ahead")
            await c.wait("task.updated", state="done")

    asyncio.run(run())


@pytest.mark.parametrize("how", ["button", "words"])
def test_cancel_in_review_runs_nothing(live, how):
    m = Model()

    async def run():
        async with live(m) as (c, s):
            await begin(c)
            p = await c.wait("plan.updated", state="review")
            if how == "button":
                await send(c.ws, "plan.reply", plan_id=p["plan_id"], action="cancel")
            else:
                await send(c.ws, "input.text.append", text="stop")
            await c.wait("task.updated", state="stopped")
            assert plans(c)[-1]["state"] == "stopped" and not m.seen["turn"]
            await c.wait("computer.label.updated", label="Paused" if how == "words" else "Listening")
            assert s.work is None and s.current is None
            await c.push()  # a stop waits for a new screenshot
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("task.updated", state="done")

    asyncio.run(run())


def test_a_failed_step_gets_new_steps_and_the_work_finishes(live, monkeypatch):
    m = Model(
        fix=[
            {
                "note": "Use the other menu",
                "remaining": [{"title": "Collect another way", "details": ["x"]}, {"id": "s2"}],
            }
        ]
    )
    results = iter(["max_turns", "done", "done"])
    monkeypatch.setattr("colleo.server.work.WorkControl._run_step", runner(results))

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("task.updated", state="done")
            last = plans(c)[-1]
            assert [(x["title"], x["status"], x["origin"]) for x in last["steps"]] == [
                ("Collect", "failed", "plan"),
                ("Collect another way", "done", "fix"),
                ("Write", "done", "plan"),
            ]
            assert last["note"] == "Use the other menu"

    asyncio.run(run())


class Ran:
    confirmed = ("click 1 1",)
    said = ()


def runner(results):
    from colleo.brain.loop import RunResult

    async def step(self, step):
        status = next(results)
        return RunResult(
            status, summary=f"{step.title} result", error=None if status == "done" else "button gone"
        ), Ran()

    return step


@pytest.mark.parametrize("pick,end", [("Skip this step", "done"), ("Stop here", "stopped")])
def test_three_repairs_then_the_user_decides(live, monkeypatch, pick, end):
    again = {"note": "again", "remaining": [{"title": "Retry"}]}
    m = Model(fix=[again, again, again])
    monkeypatch.setattr("colleo.server.work.WorkControl._run_step", runner(iter(["max_turns"] * 4 + ["done"])))

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            q = await c.wait("decision.request")
            assert len(m.seen["fix"]) == 3 and "button gone" in q["prompt"]
            await send(
                c.ws, "decision.reply", decision_id=q["decision_id"], choice=q["options"].index(pick) + 1, label=pick
            )
            await c.wait("task.updated", state=end)

    asyncio.run(run())


def test_a_changed_goal_needs_a_yes(live, monkeypatch):
    m = Model(fix=[{"goal_change": "Pages is missing. Use TextEdit?", "remaining": [{"title": "TextEdit"}]}])
    monkeypatch.setattr("colleo.server.work.WorkControl._run_step", runner(iter(["max_turns", "done", "done"])))

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            q = await c.wait("decision.request")
            assert "TextEdit" in q["prompt"] and plans(c)[-1]["steps"][0]["status"] == "failed"
            await send(c.ws, "decision.reply", decision_id=q["decision_id"], choice=1, label="Yes, do that")
            await c.wait("task.updated", state="done")

    asyncio.run(run())


def test_a_repair_the_model_cannot_write_is_a_plain_retry(live, monkeypatch):
    async def broken():
        raise RuntimeError("network")

    m = Model(fix=[broken])
    monkeypatch.setattr("colleo.server.work.WorkControl._run_step", runner(iter(["max_turns", "done", "done"])))

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("task.updated", state="done")
            assert [x["title"] for x in plans(c)[-1]["steps"]] == ["Collect", "Collect", "Write"]

    asyncio.run(run())


def test_a_follow_up_while_working_changes_the_plan_and_nothing_stops(live):
    gate = asyncio.Event()

    async def held():
        await gate.wait()
        return 'done "ok"\n'

    m = Model(turns=[held], amend=[{"note": "Added the email", "remaining": [{"id": "s2"}, {"title": "Email it"}]}])

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("plan.updated", state="running")
            await send(c.ws, "input.text.append", text="after that email it to Dana")
            await c.wait("plan.updated", note="Added the email")
            assert (await c.wait("voice.routed"))["route"] == "queue"
            assert plans(c)[-1]["steps"][0]["status"] == "active"
            gate.set()
            await c.wait("task.updated", state="done")
            assert [(x["title"], x["status"], x["origin"]) for x in plans(c)[-1]["steps"]] == [
                ("Collect", "done", "plan"),
                ("Write", "done", "plan"),
                ("Email it", "done", "added"),
            ]

    asyncio.run(run())


def test_a_follow_up_at_the_very_end_is_waited_for_and_never_lost(live):
    async def slow():
        await asyncio.sleep(0.4)
        return "not json"

    gate = asyncio.Event()

    async def held():
        await gate.wait()
        return 'done "ok"\n'

    m = Model(draft=[{"title": "T", "steps": steps("Only")}], turns=[held], amend=[slow, "still not json"])

    async def run():
        async with live(m) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("plan.updated", state="running")
            await send(c.ws, "input.text.append", text="after that open my calendar")
            await c.wait("voice.routed")
            gate.set()  # the last step ends before the plan is changed
            await c.wait("task.updated", state="done")
            assert [x["title"] for x in plans(c)[-1]["steps"]] == ["Only", "after that open my calendar"]

    asyncio.run(run())


def test_pause_between_steps_holds_the_next_one(live, monkeypatch):
    ran = []
    go = asyncio.Event()

    async def step(self, st):
        from colleo.brain.loop import RunResult

        ran.append(st.title)
        if len(ran) == 1:
            await go.wait()
        return RunResult("done", summary="ok"), Ran()

    monkeypatch.setattr("colleo.server.work.WorkControl._run_step", step)

    async def run():
        async with live(Model()) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("plan.updated", state="running")
            await send(c.ws, "task.pause")
            await c.wait("run.state", paused=True)
            go.set()
            await asyncio.sleep(0.2)
            assert ran == ["Collect"]
            await send(c.ws, "task.resume")
            await c.wait("task.updated", state="done")
            assert ran == ["Collect", "Write"]

    asyncio.run(run())


def test_the_gate_hears_the_users_words_and_not_only_the_step(live):
    seen = []

    class Spy(FakeDecider):
        async def decide(self, questions, *, text="", images=(), state=None):
            seen.append(text)
            return await super().decide(questions, text=text, images=images, state=state)

    m = Model(draft=[{"title": "T", "steps": steps("Send the money")}], turns=["click 4 6\n", 'done "ok"\n'])

    async def run():
        async with live(m, Spy({"risk": 0.0, "step_done": 0.99})) as (c, _):
            await begin(c)
            await approve(c)
            await c.wait("task.updated", state="done")
            gate = [t for t in seen if "Recent:" in t]
            assert gate and all(BIG in t and "Colleo's own plan: Send the money" in t for t in gate)

    asyncio.run(run())


def test_bad_replies_are_refused(live):
    async def run():
        async with live(Model()) as (c, s):
            for bad in (
                {"action": "run"},
                {"action": "edit"},
                {"action": "revise", "text": " "},
                {"action": "start", "rev": True},
                {"action": "edit", "steps": "x"},
            ):
                with pytest.raises(ValueError):
                    await s.plan_reply({"plan_id": "p", **bad})
            await s.plan_reply({"plan_id": "old", "action": "start"})  # a plan that is over: nothing

    asyncio.run(run())


def test_the_user_gives_one_step_its_own_model():
    from colleo.workplan import Step, WorkPlan

    w = WorkPlan("x", 1)
    w.steps = [Step("s1", "Page", who="mia"), Step("s2", "Server", who="mia")]
    w.edit(
        [
            {"id": "s1", "title": "Page", "who": "theo", "engine": "agy", "model": "neon"},
            {"id": "s2", "title": "Server"},
        ],
        w.rev,
    )
    assert w.steps[0].payload()["engine"] == "agy" and w.steps[0].model == "neon" and w.steps[0].who == "theo"
    assert "engine" not in w.steps[1].payload()
    w.edit([{"id": "s1", "title": "Page"}, {"id": "s2", "title": "Server"}], w.rev)
    assert w.steps[0].engine == "agy"  # an older client says nothing about it
    w.edit([{"id": "s1", "title": "Page", "engine": "", "model": ""}, {"id": "s2", "title": "Server"}], w.rev)
    assert not w.steps[0].engine and not w.steps[0].model
