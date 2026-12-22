"""Without a turn limit, only the agent (done, say) or the user ends a task."""

import asyncio

import pytest
from brain_host import as_brain_host
from test_background_recovery import planner, refuse
from test_brain import _clicks, _live, _screen_moves_after_each_action
from test_server import ack, client, send, until
from test_unreadable_reply_retry import Planner

from colleo.brain import loop
from colleo.config import Config
from colleo.providers.base import ProviderError

pytestmark = pytest.mark.no_turn_limit


@pytest.fixture(autouse=True)
def short_waits(monkeypatch):
    monkeypatch.setattr(loop, "REST_MAX_S", 0.01)


def go(script, moves=False, **cfg):
    brain, provider, backend, _ = _live(script, max_turns=0, max_seconds=0, **cfg)
    if moves:
        _screen_moves_after_each_action(brain)
    return asyncio.run(brain.run("finish the job")), provider, backend, brain


def test_a_long_task_goes_on_past_every_old_limit():
    result, _, backend, _ = go(["click 900 700\n"] * 150 + ['say "It needs your code."\n'], moves=True)
    assert result.status == "asked" and result.turns == 151 and _clicks(backend) == 150


def test_a_still_screen_is_told_and_does_not_end_the_task():
    result, provider, _, _ = go([f"click {100 + 20 * i} 300\n" for i in range(30)] + ['say "Nothing reacts."\n'])
    assert result.status == "asked" and result.turns == 31
    assert any("Nobody ends this task for you" in str(c) for c in provider.calls)


def test_a_repeated_action_is_skipped_and_the_agent_decides():
    result, _, backend, _ = go(["click 746 519\n"] * 8 + ['say "The button is dead."\n'])
    assert result.status == "asked" and result.turns == 9 and _clicks(backend) == 2


def test_done_said_again_and_again_is_the_agents_own_end():
    result, *_ = go('done "finished"\n', verify_done=True)
    assert result.status == "unverified" and result.turns == 3


def test_a_busy_model_is_waited_out_with_longer_waits():
    busy = ProviderError("HTTP 503 from x", status=503)
    brain, *_ = _live("", max_turns=0, max_seconds=0, early_done_threshold=None)
    brain.provider, brain.waits = Planner(*[busy] * 4, 'say "Here."\n'), []

    async def soon(wait):
        brain.waits.append(wait)

    brain._blip_sleep = soon
    result = asyncio.run(brain.run("finish the job"))
    assert result.status == "asked" and brain.waits == sorted(brain.waits) and len(brain.waits) == 4


def test_the_app_has_no_limit_unless_the_user_sets_one():
    assert Config().turns_for("drive") == 0 and Config(max_turns=7).turns_for("drive") == 7


@pytest.mark.parametrize(
    "mode, error", [("drive", "no_target_app"), ("background", "target_changed"), ("background", "new")]
)
def test_a_failed_line_goes_back_to_the_agent(monkeypatch, mode, error):
    as_brain_host(monkeypatch, "macos")
    seen = []
    planner(monkeypatch, [["press cmd+l"], ["press cmd+t"], ['say "It does not work."']], seen)

    async def run():
        async with client(mode, platform="macos", drive_consent=True) as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            await send(ws, "input.text.append", text="open a tab")
            await refuse(ws, (await until(ws, "computer.commands"))["cmds"][0], error)
            for line in ("press cmd+t", 'say "It does not work."'):  # the app speaks a say line
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["line"] == line
                await ack(ws, c)
            await until(ws, "task.updated", state="done")

    asyncio.run(run())
    assert len(seen) == 3


@pytest.mark.parametrize("turn, sent", [(["click 4 6"], 0), (["moving", "click 4 6"], 1)])
def test_a_changed_target_is_looked_at_again_unless_it_keeps_moving(monkeypatch, turn, sent):
    from colleo.server import dispatch

    as_brain_host(monkeypatch, "macos")
    monkeypatch.setattr(dispatch, "stale", lambda cmd, *a: cmd.verb == "click")
    seen = []
    planner(monkeypatch, [turn, ['say "ok"']], seen)

    async def run():
        n = 0
        async with client("background", platform="macos") as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            await send(ws, "input.text.append", text="press the ball")
            import json

            async with asyncio.timeout(9):
                while True:
                    e = json.loads(await ws.recv())
                    if e["type"] == "computer.commands":
                        n += sum(c["line"].startswith("click") for c in e["data"]["cmds"])
                        for c in e["data"]["cmds"]:
                            await ack(ws, c)
                    if e["type"] == "task.updated" and e["data"].get("state") in ("done", "stopped"):
                        return n

    assert asyncio.run(run()) == sent
    assert ("aim again" in seen[-1][1]) == (sent == 0)
