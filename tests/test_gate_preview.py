"""computer.safety.started names where a line will act, so the overlay can fly
there while the gate decides. Feedback only: a line the user declines still
never reaches the client."""

import asyncio
import json

from brain_host import as_brain_host
from test_server import ack, client, send

from colleo.providers.fake import FakeProvider


def planner(monkeypatch, *lines):
    as_brain_host(monkeypatch, "macos")

    class Planner(FakeProvider):
        async def stream(self, *a, **kw):
            for line in lines:
                yield line + "\n"

    monkeypatch.setattr("colleo.server.session.get_provider", lambda *_: Planner())


async def run_task(mode="dry-run", approve=True, stop_when=None):
    """Every event of one typed task: commands acknowledged, confirmations
    answered with `approve`, until the task ends (or, after a declined
    confirmation, half a second later, then Stop)."""
    seen = []
    async with client(mode, platform="macos") as (ws, s):
        await send(ws, "input.text.append", text="do the task")
        declined_at = None
        loop = asyncio.get_running_loop()
        async with asyncio.timeout(5):
            while declined_at is None or loop.time() < declined_at + 0.5:
                try:
                    raw = await asyncio.wait_for(ws.recv(), 0.1)
                except TimeoutError:
                    continue
                e = json.loads(raw)
                seen.append(e)
                d = e["data"]
                if e["type"] == "computer.commands":
                    for c in d["cmds"]:
                        await ack(ws, c)
                elif e["type"] == "confirm.request":
                    await send(ws, "confirm.reply", confirm_id=d["confirm_id"], approved=approve)
                    if not approve and declined_at is None:
                        declined_at = loop.time()
                elif (e["type"] == "task.updated" and d.get("state") in ("done", "stopped")) or (
                    stop_when and stop_when(e)
                ):
                    break
        await s.stop()
        return seen, list(s.acted)


def test_started_carries_the_target_before_the_gate_answers(monkeypatch):
    planner(monkeypatch, "click 4 6", 'done "ok"')
    seen, acted = asyncio.run(run_task())
    kinds = [e["type"] for e in seen]
    started = seen[kinds.index("computer.safety.started")]["data"]
    assert started["target"] == dict(x=4, y=6, display=7) and started["frame_seq"] == 17
    first = next(e["data"]["cmds"][0] for e in seen if e["type"] == "computer.commands")
    assert first["cmd_id"] == started["cmd_id"] and first["target"] == started["target"]
    assert kinds.index("computer.safety.started") < kinds.index("computer.commands")
    assert [a[2] for a in acted] == ["click 4 6"]


def test_lines_without_a_point_send_no_target(monkeypatch):
    planner(monkeypatch, 'say "hello"', 'done "ok"')
    seen, _ = asyncio.run(run_task())
    started = [e["data"] for e in seen if e["type"] == "computer.safety.started"]
    assert started and all("target" not in d and "frame_seq" not in d for d in started)


def test_a_declined_line_shows_its_target_but_never_reaches_the_client(monkeypatch):
    from colleo.safety.gate import SafetyGate, Verdict

    async def risky(self, cmd, frame=None, context="", under="", targets=(), held=(), app=None):
        return Verdict("confirm", "risk 0.90 >= 0.6", 0.9)

    from colleo.server import dispatch

    monkeypatch.setattr(SafetyGate, "assess", risky)
    # This planner stands in for a real model: Background asks before a
    # risky click, where dry-run would only record that it would ask.
    monkeypatch.setattr(dispatch, "SCRIPTED_VENDORS", set())
    planner(monkeypatch, "click 4 6", 'done "ok"')
    seen, acted = asyncio.run(run_task("background", approve=False))
    kinds = [e["type"] for e in seen]
    assert seen[kinds.index("computer.safety.started")]["data"]["target"]["x"] == 4
    assert "confirm.request" in kinds
    assert not any(
        c["line"] == "click 4 6" for e in seen if e["type"] == "computer.commands" for c in e["data"]["cmds"]
    )
    assert not acted
    # The brain withdraws the preview, so the overlay goes back.
    assert [e["data"]["summary"] for e in seen if e["type"] == "confirm.request"].count("click 4 6") == 1, (
        "a refused step is not asked about twice"
    )
    assert withdrawn(seen)[0] == seen[kinds.index("computer.safety.started")]["data"]["cmd_id"]


def withdrawn(seen):
    return [e["data"]["cmd_id"] for e in seen if e["type"] == "computer.safety.finished" and e["data"].get("withdrawn")]


def turns(monkeypatch, *replies):
    """A planner that writes `replies[i]` on turn i, then only `done`."""
    as_brain_host(monkeypatch, "macos")
    calls = []

    class Planner(FakeProvider):
        async def stream(self, *a, **kw):
            calls.append(1)
            for line in replies[len(calls) - 1] if len(calls) <= len(replies) else ['done "ok"']:
                yield line + "\n"

    monkeypatch.setattr("colleo.server.session.get_provider", lambda *_: Planner())


def test_a_sent_line_is_never_withdrawn(monkeypatch):
    planner(monkeypatch, "click 4 6", 'done "ok"')
    seen, acted = asyncio.run(run_task())
    assert acted and withdrawn(seen) == []


def test_an_allowed_line_dropped_as_stale_is_withdrawn(monkeypatch):
    from colleo.server import dispatch

    monkeypatch.setattr(dispatch, "stale", lambda *a: True)  # the screen moved under the target
    turns(monkeypatch, ["click 4 6"])
    # The brain then waits for a fresh frame to replan: stop at the withdrawal.
    seen, acted = asyncio.run(run_task(stop_when=lambda e: e["data"].get("withdrawn") is True))
    started = next(e["data"] for e in seen if e["type"] == "computer.safety.started" and "target" in e["data"])
    assert started["cmd_id"] in withdrawn(seen)
    sent = [c["cmd_id"] for e in seen if e["type"] == "computer.commands" for c in e["data"]["cmds"]]
    assert started["cmd_id"] not in sent and not acted


def test_a_line_the_repeat_guard_skips_is_withdrawn(monkeypatch):
    from colleo.brain.loop import Brain

    monkeypatch.setattr(Brain, "_repeats", lambda self, cmd: cmd.verb == "click")
    turns(monkeypatch, ["click 4 6"])
    seen, acted = asyncio.run(run_task())
    started = next(e["data"] for e in seen if e["type"] == "computer.safety.started" and "target" in e["data"])
    assert started["cmd_id"] in withdrawn(seen) and not acted


def test_a_line_stopped_after_the_working_label_is_withdrawn(monkeypatch):
    # #168: WireSink checks the stop again after its "Working" label and posts
    # nothing; that line never went out, so its preview is taken back.
    from colleo.brain.loop import Brain
    from colleo.server.session import Session

    stopped = []
    label, stopping = Session.label, Brain._stopping

    async def label_then_stop(self, value):
        await label(self, value)
        if value == "Working":
            stopped.append(1)  # the stop lands while the label goes out

    monkeypatch.setattr(Session, "label", label_then_stop)
    monkeypatch.setattr(Brain, "_stopping", lambda self: bool(stopped) or stopping(self))
    turns(monkeypatch, ["click 4 6"])
    seen, acted = asyncio.run(run_task(stop_when=lambda e: e["data"].get("withdrawn") is True))
    started = next(e["data"] for e in seen if e["type"] == "computer.safety.started" and "target" in e["data"])
    assert stopped and started["cmd_id"] in withdrawn(seen)
    sent = [c["cmd_id"] for e in seen if e["type"] == "computer.commands" for c in e["data"]["cmds"]]
    assert started["cmd_id"] not in sent and not acted


NOTE = 'type "1. Bank: statement\\n2. Shop: order shipped"'


def test_a_note_of_several_lines_waits_for_the_user_and_then_is_typed(monkeypatch):
    monkeypatch.setattr("colleo.server.dispatch.SCRIPTED_VENDORS", set())  # ask, as with a real model
    planner(monkeypatch, NOTE, 'done "ok"')
    seen, acted = asyncio.run(run_task("background"))
    ask = next(e["data"] for e in seen if e["type"] == "confirm.request")
    assert ask["countdown_s"] >= 120  # time to read it, not three seconds
    assert len(acted) == 1


def lines_of(seen):
    return [c["line"] for e in seen if e["type"] == "computer.commands" for c in e["data"]["cmds"]]


def test_a_note_in_the_notes_app_does_not_ask(monkeypatch):
    monkeypatch.setattr("colleo.server.dispatch.SCRIPTED_VENDORS", set())
    planner(monkeypatch, 'open "Notes"', "press cmd+n", NOTE, 'done "ok"')
    seen, _ = asyncio.run(run_task("background"))
    assert NOTE in lines_of(seen) and not [e for e in seen if e["type"] == "confirm.request"]
    # A click may have gone to another app: then it asks again.
    planner(monkeypatch, 'open "Notes"', "click 4 6", NOTE, 'done "ok"')
    seen, _ = asyncio.run(run_task("background"))
    assert [e for e in seen if e["type"] == "confirm.request"]


def test_a_dangerous_command_is_asked_about_not_blocked(monkeypatch):
    monkeypatch.setattr("colleo.server.dispatch.SCRIPTED_VENDORS", set())
    planner(monkeypatch, 'type "sudo rm -rf /tmp/x"', 'done "ok"')
    seen, acted = asyncio.run(run_task("background"))
    ask = next(e["data"] for e in seen if e["type"] == "confirm.request")
    assert ask["summary"].startswith("Careful") and "sudo rm" in ask["summary"] and len(acted) == 1


def test_a_no_leaves_the_step_out_and_the_task_goes_on(monkeypatch):
    monkeypatch.setattr("colleo.server.dispatch.SCRIPTED_VENDORS", set())
    turns(monkeypatch, [NOTE], ["click 4 6"], ['done "ok"'])

    async def run():
        seen = []
        async with client("background", platform="macos") as (ws, s):
            await send(ws, "input.text.append", text="do the task")
            async with asyncio.timeout(15):
                while True:
                    e = json.loads(await ws.recv())
                    seen.append(e)
                    if e["type"] == "confirm.request":
                        await send(ws, "confirm.reply", confirm_id=e["data"]["confirm_id"], approved=False)
                    elif e["type"] == "computer.commands":
                        for c in e["data"]["cmds"]:
                            await ack(ws, c)
                    elif e["type"] == "task.updated" and e["data"].get("state") in ("done", "stopped"):
                        return seen

    seen = asyncio.run(run())
    assert seen[-1]["data"]["state"] == "done" and lines_of(seen)[0] == "click 4 6"


def test_the_model_on_the_mac_decides_and_the_word_rules_stand_in(monkeypatch):
    from colleo.commands import parse_line
    from colleo.decide.app import AppJudge
    from colleo.safety.gate import SafetyGate

    class S:
        answer = "ordinary"

        async def request(self, key, kind, wait, **d):
            self.asked = d
            return self.answer

    s = S()
    gate = SafetyGate(AppJudge(s), live=True, platform="macos")
    line = parse_line('type "please send the report"')
    judge = lambda c, **kw: asyncio.run(gate.assess(c, None, "Task: write a note\nRecent: ", **kw)).action  # noqa: E731
    assert judge(line) == "allow" and s.asked["task"] == "write a note" and "send the report" in s.asked["step"]
    s.answer = "sends"
    assert judge(line) == "confirm"
    s.answer = None  # it did not answer in time
    assert judge(line) == "confirm"
    # A button that says so asks whatever the model thinks.
    s.answer = "ordinary"
    assert judge(parse_line("click 4 6"), targets=[{"role": "button", "title": "寄出"}]) == "confirm"


def test_the_brain_asks_the_model_in_the_app(monkeypatch):
    monkeypatch.setattr("colleo.server.dispatch.SCRIPTED_VENDORS", set())
    line = 'type "please send the report tomorrow"'

    async def run(kind):
        turns(monkeypatch, [line], ['done "ok"'])
        seen = []
        async with client("background", platform="macos", capabilities=["judge"]) as (ws, s):
            s.cfg.decider = "local"
            await send(ws, "input.text.append", text="write a note")
            async with asyncio.timeout(15):
                while True:
                    e = json.loads(await ws.recv())
                    seen.append(e["type"])
                    if e["type"] == "judge.request":
                        assert e["data"]["step"].startswith("type") and e["data"]["task"] == "write a note"
                        await ws.send(
                            json.dumps(
                                {"type": "judge.reply", "data": {"judge_id": e["data"]["judge_id"], "kind": kind}}
                            )
                        )
                    elif e["type"] == "confirm.request":
                        await send(ws, "confirm.reply", confirm_id=e["data"]["confirm_id"], approved=True)
                    elif e["type"] == "computer.commands":
                        for c in e["data"]["cmds"]:
                            await ack(ws, c)
                    elif e["type"] == "task.updated" and e["data"].get("state") in ("done", "stopped"):
                        return seen

    plain, risky = asyncio.run(run("ordinary")), asyncio.run(run("sends"))
    assert "judge.request" in plain and "confirm.request" not in plain
    assert "confirm.request" in risky
