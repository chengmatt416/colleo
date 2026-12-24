"""Which model a colleague works with: the tools' own lists, plain words, and
a switch in the middle of work."""

import asyncio
import stat
import sys

import pytest

from colleo.team import models
from colleo.team.engines import Finished
from colleo.team.store import TeamError, TeamStep
from test_team_office import run, until, world, writes  # noqa: F401

LISTS = {
    "claude": [("opus", "Opus 5.6"), ("sonnet", "Sonnet 5.6"), ("claude-opus-5-5", "Opus 5.5")],
    "agy": [
        ("gemini-4-neon-high", "Gemini Neon (High)"),
        ("gemini-4-neon-low", "Gemini Neon (Low)"),
        ("claude-opus-5-5-low", "Claude Opus 5.5 (Low)"),
    ],
    "codex": [("gpt-6-luna", "GPT-6-Luna")],
}

mac = pytest.mark.skipif(sys.platform == "win32", reason="colleagues need macOS")


@pytest.mark.parametrize(
    "text, now, then",
    [
        ("switch to Opus", ("claude", ""), ("claude", "opus")),
        ("Please switch to Opus 5.5.", ("claude", ""), ("claude", "claude-opus-5-5")),
        ("use Opus 5.5 from now on", ("agy", ""), ("agy", "claude-opus-5-5-low")),
        ("switch to AGY", ("claude", "opus"), ("agy", "")),
        ("switch to Claude Code with Opus", ("agy", ""), ("claude", "opus")),
        ("use gemini neon", ("claude", ""), ("agy", "gemini-4-neon-high")),
        ("use gemini neon", ("agy", "claude-opus-5-5-low"), ("agy", "gemini-4-neon-low")),  # the same effort as before
        ("換成 GPT-6 Luna", ("claude", ""), ("codex", "gpt-6-luna")),
        ("改用 Codex 吧", ("claude", ""), ("codex", "")),
        ("use the blue one", ("claude", ""), None),
        ("switch to Opus 9", ("claude", ""), None),
    ],
)
def test_plain_words_name_a_model(text, now, then):
    assert models.meant(models.plain(text), now, LISTS) == then


@pytest.mark.parametrize(
    "text",
    [
        "compare Claude and Gemini on the page",
        "use Opus and then fix the header, it is too tall for the phone and it hides the menu",
    ],
)
def test_longer_words_are_not_guessed(text):
    what = models.plain(text)
    assert not what or models.meant(what, ("claude", ""), LISTS) is None
    assert models.about(text)


def test_a_model_name_is_never_an_option(world):  # noqa: F811
    assert not models.valid("--dangerously-skip-permissions") and not models.valid("a b") and models.valid("opus[1m]")
    with pytest.raises(TeamError):
        world.store.save_colleague({"id": world.mia.id, "model": "--x"})


def test_another_tool_starts_at_its_own_choice(world):  # noqa: F811
    s = world.store
    s.save_colleague({"id": world.mia.id, "model": "opus"})
    assert s.save_colleague({"id": world.mia.id, "role": "design"}).model == "opus"
    assert s.save_colleague({"id": world.mia.id, "engine": "agy"}).model == ""


TOOL = """#!{py}
import json, sys
if sys.argv[1:] == ["models"]:
    print("Fetching available models...")
    print("gemini-4-neon-high\\tGemini Neon (High)")
    print("--bad\\tNo")
    print("gemini-helium-low\\tGemini Helium (Low)")
for line in sys.stdin:
    m = json.loads(line)
    if m.get("type") == "control_request":
        print(json.dumps({{"type": "control_response", "response": {{"response": {{"account": {{"email": "x"}}, "models": [
            {{"value": "default", "displayName": "Default"}}, {{"value": "opus", "displayName": "Opus 5.6"}}]}}}}}}), flush=True)
    if m.get("method") == "model/list":
        print(json.dumps({{"id": 2, "result": {{"data": [
            {{"id": "gpt-6-luna", "displayName": "GPT-6-Luna"}}, {{"id": "old", "hidden": True}}]}}}}), flush=True)
"""


@pytest.mark.skipif(sys.platform == "win32", reason="colleagues need macOS")
def test_the_lists_come_from_the_tools_themselves(tmp_path):
    exe = tmp_path / "tool"
    exe.write_text(TOOL.format(py=sys.executable))
    exe.chmod(exe.stat().st_mode | stat.S_IXUSR)

    async def go():
        ask = lambda e: models.offered.real(e, str(exe), {}, tmp_path)  # noqa: E731
        assert await ask("agy") == [
            ("gemini-4-neon-high", "Gemini Neon (High)"),
            ("gemini-helium-low", "Gemini Helium (Low)"),
        ]
        assert await ask("claude") == [("opus", "Opus 5.6")]
        assert await ask("codex") == [("gpt-6-luna", "GPT-6-Luna")]
        assert await models.offered.real("agy", str(tmp_path / "none"), {}, tmp_path) == []

    asyncio.run(go())


@mac
def test_a_switch_in_the_middle_goes_on_with_the_new_tool(world):  # noqa: F811
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            if e.who.engine == "claude":
                (e.copy / "half.txt").write_text("half\n")
                await e.stop.wait()
                return Finished(False, "interrupted")
            return await writes(o, "page.txt")(e, text)

        w.fns = {"Mia": mia}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id, ["the form"])))
        await until(lambda: (o.place(w.mia.id) / "half.txt").exists())
        o.desks[w.mia.id].who = w.store.save_colleague({"id": w.mia.id, "engine": "agy", "model": "gemini-4-neon-high"})
        await o.switch(w.mia.id)
        await until(lambda: o.project.state == "ready")
        told = w.log[-1][1]  # the new tool knows the work and that it was begun
        assert "Your step now: Page" in told and "the form" in told and "git status" in told
        assert set(o.shown.names) == {"half.txt", "page.txt"}
        await o.close()

    run(go())


@mac
def test_a_tool_that_does_not_stop_is_ended(world, monkeypatch):  # noqa: F811
    w = world
    monkeypatch.setattr("colleo.team.office.SWAP_S", 0.1)

    async def go():
        o = w.build()
        closed = asyncio.Event()

        async def mia(e, text):
            if e.who.engine == "claude":

                async def close():
                    closed.set()

                e.close = close
                await closed.wait()
                raise __import__("colleo.team.engines", fromlist=["x"]).EngineError("Claude Code stopped")
            return await writes(o, "page.txt")(e, text)

        w.fns = {"Mia": mia}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: w.log)
        o.desks[w.mia.id].who = w.store.save_colleague({"id": w.mia.id, "engine": "codex"})
        await o.switch(w.mia.id)
        await until(lambda: o.project.state == "ready")
        assert not o.asks
        await o.close()

    run(go())


@mac
def test_a_switch_answers_the_question_of_a_used_up_plan(world):  # noqa: F811
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            if e.who.engine == "claude":
                return Finished(False, "usage limit reached", True)
            return await writes(o, "page.txt")(e, text)

        w.fns = {"Mia": mia}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: o.asks)
        o.desks[w.mia.id].who = w.store.save_colleague({"id": w.mia.id, "engine": "agy"})
        await o.switch(w.mia.id)
        await until(lambda: o.project.state == "ready")
        assert not o.asks
        await o.close()

    run(go())


@mac
def test_the_team_stays_after_a_merge(world):  # noqa: F811
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            if "Your step now" in text:
                return await writes(o, "page.txt")(e, text)
            if "colour" in text:
                assert (e.copy / "mine.txt").exists()  # what the user did after the merge is here
                (e.copy / "page.txt").write_text("blue\n")
                return "It is blue now."
            return "Fine."

        w.fns = {"Mia": mia}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: o.project.state == "ready")
        await o.merge()
        assert o.project.state == "merged" and o.project.open and o.place(w.mia.id).exists()
        (w.site / "mine.txt").write_text("my own\n")
        w.git("add", ".")
        w.git("commit", "-qm", "mine")

        # A chat, with a change in it: it can be merged as well.
        o.from_user("@Mia change the colour")
        await until(lambda: o.project.state == "ready")
        assert o.shown.names == ("page.txt",)
        assert (w.site / "page.txt").read_text() == "x\n"
        await o.merge()
        assert (w.site / "page.txt").read_text() == "blue\n" and (w.site / "mine.txt").exists()

        # A pause, as in a meeting, does not bring a finished merge back.
        await o.pause()
        o.resume()
        assert o.project.state == "merged"

        # More work goes on from there.
        w.fns = {"Mia": writes(o, "more.txt")}
        o.desks[w.mia.id].engine = None
        o.add_work(w.mia.id, "one more page")
        await until(lambda: o.project.state == "ready")
        assert o.shown.names == ("more.txt",)
        await o.close()

    run(go())


@mac
def test_a_conversation_belongs_to_the_tool_that_had_it(world):  # noqa: F811
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            if e.who.engine == "agy":
                e.session = "agy-1"
                await e.stop.wait()
                return Finished(False, "interrupted")
            if e.session == "gone":
                return Finished(False, "No conversation found with session ID: gone")
            assert e.session == "s-Mia" and "Your step now: Page" in text  # a new one
            e.session = "claude-1"
            return await writes(o, "page.txt")(e, text)

        w.fns = {"Mia": mia}
        w.store.save_colleague({"id": w.mia.id, "engine": "agy"})
        p = w.project(TeamStep("s1", "Page", w.mia.id))
        p.sessions = {f"{w.mia.id}:claude": "gone"}  # Claude Code has cleaned up since
        await o.open(p)
        await until(lambda: w.log)
        o.desks[w.mia.id].who = w.store.save_colleague({"id": w.mia.id, "engine": "claude"})
        await o.switch(w.mia.id)
        await until(lambda: o.project.state == "ready")
        assert not o.asks
        assert p.sessions == {f"{w.mia.id}:agy": "agy-1", f"{w.mia.id}:claude": "claude-1"}
        await o.close()

    run(go())


@mac
def test_one_step_with_another_model_and_then_their_own_again(world):  # noqa: F811
    w, used = world, []

    async def go():
        o = w.build()

        async def mia(e, text):
            used.append((e.who.engine, e.who.model))
            await writes(o, f"{len(used)}.txt")(e, text)

        w.fns = {"Mia": mia}
        first = TeamStep("s1", "Design", w.mia.id, engine="agy", model="gemini-4-neon-high")
        await o.open(w.project(first, TeamStep("s2", "Texts", w.mia.id)))
        await until(lambda: o.project.state == "ready")
        assert used == [("agy", "gemini-4-neon-high"), ("claude", "")]
        assert o.snapshot()["steps"][0]["engine"] == "agy" and "engine" not in o.snapshot()["steps"][1]
        assert o.desks[w.mia.id].who == w.store.colleague(w.mia.id)
        with pytest.raises(TeamError, match="finished"):
            o.assign("s1", w.theo.id, "", "")
        await o.close()

    run(go())


@mac
def test_steps_change_hands_while_the_team_works(world):  # noqa: F811
    w, did = world, []

    async def go():
        o = w.build()

        async def mia(e, text):
            did.append(("Mia", e.who.engine))
            if e.who.engine == "claude":
                await e.stop.wait()
                return Finished(False, "interrupted")
            await writes(o, "page.txt")(e, text)

        async def theo(e, text):
            did.append(("Theo", e.who.engine, e.who.model))
            await writes(o, "server.txt")(e, text)

        w.fns = {"Mia": mia, "Theo": theo}
        p = w.project(TeamStep("s1", "Page", w.mia.id), TeamStep("s2", "Server", w.mia.id, after=["s1"]))
        p.members = [w.mia.id]
        await o.open(p)
        await until(lambda: did)
        with pytest.raises(TeamError, match="working on it"):
            o.assign("s1", w.theo.id, "", "")
        o.assign("s2", w.theo.id, "codex", "gpt-6-luna")  # Theo was not in the project
        o.assign("s1", w.mia.id, "agy", "")  # in the middle of the step
        await until(lambda: o.project.state == "ready")
        assert did == [("Mia", "claude"), ("Mia", "agy"), ("Theo", "codex", "gpt-6-luna")]
        assert w.theo.id in o.project.members
        await o.close()

    run(go())
