"""The office with scripted engines and real git."""

import asyncio
import subprocess
import sys

import pytest

from colleo.team import office as of
from colleo.team.engines import Doing, Finished
from colleo.team.store import Project, TeamError, TeamStep, TeamStore, addressed, mentioned

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="colleagues need macOS")


class Script:
    """An engine that runs a function per turn."""

    def __init__(self, who, copy, fn, log):
        self.who, self.copy, self.fn, self.log, self.session = who, copy, fn, log, ""
        self.stop = asyncio.Event()

    async def turn(self, text):
        self.session = self.session or f"s-{self.who.name}"
        self.log.append((self.who.name, text))
        self.stop.clear()
        yield Doing("Thinking hard")
        out = await self.fn(self, text)
        yield out if isinstance(out, Finished) else Finished(True, out or "")

    async def interrupt(self):
        self.stop.set()

    async def close(self):
        pass


@pytest.fixture
def world(tmp_path):
    site = tmp_path / "site"
    site.mkdir()
    git = lambda *a: subprocess.run(["git", *a], cwd=site, check=True, capture_output=True, text=True).stdout  # noqa: E731
    git("init", "-q")
    git("config", "user.name", "U")
    git("config", "user.email", "u@x.invalid")
    (site / "a.txt").write_text("one\n")
    git("add", ".")
    git("commit", "-qm", "first")
    store = TeamStore(tmp_path / "team.sqlite")
    mia = store.save_colleague({"name": "Mia", "role": "front end", "engine": "claude"})
    theo = store.save_colleague({"name": "Theo", "role": "server", "engine": "codex"})

    class W:
        pass

    w = W()
    w.site, w.store, w.mia, w.theo, w.git = site, store, mia, theo, git
    w.log, w.news, w.ran, w.fns = [], [], [], {}

    async def outside(ask):
        w.ran.append(ask.data["what"])
        return "it worked"

    def engine(who, copy, tmp, system, session):
        e = Script(who, copy, w.fns[who.name], w.log)
        e.session = session
        return e

    def build():
        return of.Office(
            store,
            tmp_path / "copies",
            engine,
            changed=lambda: None,
            news=lambda *n: w.news.append(n),
            outside=outside,
        )

    w.build = build
    w.project = lambda *steps: Project("p1", "Payments", "add payments", str(site), steps=list(steps))
    yield w
    store.close()


def run(coro):
    async def go():
        async with asyncio.timeout(20):
            await coro

    asyncio.run(go())


async def until(test):
    while not test():
        await asyncio.sleep(0.01)


def writes(office, file, text="x\n", done="ready"):
    async def fn(e, _):
        (e.copy / file).write_text(text)
        await office.tool(e.who.id, "step_done", {"text": done})

    return fn


def test_steps_run_in_order_and_reach_the_project_only_by_merging(world):
    w = world

    async def go():
        o = w.build()
        w.fns = {"Theo": writes(o, "server.txt", done="the endpoint is /pay"), "Mia": writes(o, "page.txt")}
        await o.open(
            w.project(TeamStep("s1", "Server", w.theo.id, ["a", "b"]), TeamStep("s2", "Page", w.mia.id, after=["s1"]))
        )
        with pytest.raises(TeamError):
            await o.open(w.project())
        await o.running
        assert [n for n, _ in w.log] == ["Theo", "Mia"]
        assert "the endpoint is /pay" in w.log[1][1]
        assert (o.place(w.mia.id) / "server.txt").exists()  # she had Theo's work
        snap = o.snapshot()
        assert snap["state"] == "ready" and snap["progress"] == 1.0 and snap["changes"]["files"] == 2
        assert sorted(p.name for p in w.site.iterdir()) == [".git", "a.txt"]
        await o.merge()
        assert (w.site / "page.txt").exists() and (w.site / "server.txt").exists()
        assert "Mia" in w.git("log", "-1", "--format=%B")
        assert o.place("team").exists()  # the team stays for what comes next
        assert w.store.project("p1").state == "merged"

    run(go())


def test_two_colleagues_work_at_once_and_conflicts_go_back(world):
    w = world

    async def go():
        o = w.build()
        both = asyncio.Barrier(2)

        async def clash(e, text):
            if "conflicts" in text:
                subprocess.run(
                    ["git", "merge", "-X", "ours", "--no-edit", "team"], cwd=e.copy, check=True, capture_output=True
                )
            else:
                await both.wait()  # both are working at this moment
                (e.copy / "a.txt").write_text(e.who.name)
            await o.tool(e.who.id, "step_done", {"text": "ok"})

        w.fns = {"Theo": clash, "Mia": clash}
        await o.open(w.project(TeamStep("s1", "A", w.theo.id), TeamStep("s2", "B", w.mia.id)))
        await o.running
        assert len(w.log) == 3 and o.project.state == "ready"
        await o.close()

    run(go())


def test_questions_and_outside_actions_wait_for_the_user(world):
    w = world

    async def go():
        o = w.build()

        async def fn(e, text):
            if "Your step now" in text:
                assert "asked" in await o.tool(e.who.id, "outside_action", {"text": "brew install x", "why": "needed"})
                assert "still wait" in await o.tool(e.who.id, "step_done", {"text": "early"})
            elif "it worked" in text:
                await o.tool(e.who.id, "ask_user", {"text": "Which currency?", "options": ["Euro", "Dollar"]})
            elif "Euro" in text:
                await o.tool(e.who.id, "outside_action", {"text": "rm -rf /"})
            elif "said no" in text:
                await o.tool(e.who.id, "step_done", {"text": "fine"})

        w.fns = {"Mia": fn}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        for choice in ("Allow once", "Euro", "No, find another way"):
            await until(lambda: o.asks and o.desks[w.mia.id].state == of.STUCK)
            assert choice == "Euro" or w.ran == ([] if choice == "Allow once" else ["brew install x"])
            await o.decide(next(iter(o.asks)), choice)
        await o.running
        assert w.ran == ["brew install x"] and o.project.state == "ready"
        await o.close()

    run(go())


def test_words_that_are_not_an_option_never_allow_anything(world):
    w = world

    async def go():
        o = w.build()

        async def fn(e, text):
            if "Your step now" in text:
                await o.tool(e.who.id, "outside_action", {"text": "brew install x"})
            else:
                await o.tool(e.who.id, "step_done", {"text": text})

        w.fns = {"Mia": fn}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: o.asks)
        await o.decide(next(iter(o.asks)), "allow? why would you need that")
        await o.running
        assert w.ran == [] and "why would you" in o.project.steps[0].note
        await o.close()

    run(go())


def test_the_user_reaches_a_colleague_in_the_middle_of_work(world):
    w = world

    async def go():
        o = w.build()

        async def fn(e, text):
            if "blue" in text:
                await o.tool(e.who.id, "step_done", {"text": "blue it is"})
            else:
                await e.stop.wait()
                return Finished(False, "interrupted")

        w.fns = {"Mia": fn}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: w.log)
        o.from_user("@Mia use the blue one")
        await o.running
        assert o.project.steps[0].note == "blue it is"
        await o.close()

    run(go())


def test_colleagues_do_not_chat_forever(world):
    w = world

    async def go():
        o = w.build()
        release = asyncio.Event()

        async def theo(e, text):
            if "Your step now" in text:
                await release.wait()
                await o.tool(e.who.id, "step_done", {"text": "ok"})
            else:
                return "@Mia and what do you think?"

        async def mia(e, text):
            return "@Mia hm" if "Your step" in text else "@Mia I am not sure"

        async def ping(e, text):
            await o.tool(e.who.id, "team_chat", {"text": "@Theo hm?"})

        w.fns = {"Theo": theo, "Mia": ping}
        await o.open(w.project(TeamStep("s1", "Server", w.theo.id)))
        o.from_user("@Mia ask Theo something")
        await until(lambda: w.log)
        for _ in range(10):
            await o.tool(w.mia.id, "team_chat", {"text": "@Theo hm?"})
        assert [a.kind for a in o.asks.values()] == ["chat"]
        assert o.desks[w.theo.id].inbox.qsize() <= of.CHAT_LIMIT
        release.set()
        await o.running
        await o.close()

    run(go())


def test_a_pause_stops_everyone_and_a_restart_goes_on(world):
    w = world

    async def go():
        o = w.build()

        async def slow(e, text):
            await e.stop.wait()
            return Finished(False, "interrupted")

        w.fns = {"Mia": slow}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: w.log)
        await o.pause(of.MEETING)
        assert o.snapshot()["state"] == "paused" and o.snapshot()["colleagues"][0]["state"] == "meeting"
        await asyncio.sleep(0.05)
        assert len(w.log) == 1  # nobody works in a meeting
        await o.close()
        saved = w.store.project("p1")
        assert saved.sessions == {f"{w.mia.id}:claude": "s-Mia"}
        o2 = w.build()
        w.fns = {"Mia": writes(o2, "page.txt")}
        await o2.open(saved)
        await o2.running
        assert o2.project.state == "ready"
        await o2.close()

    run(go())


def test_an_engine_that_keeps_failing_asks_the_user(world, monkeypatch):
    w = world
    monkeypatch.setattr(of, "TRIES", 1)

    async def go():
        o = w.build()
        bad = True

        async def fn(e, text):
            if bad:
                return Finished(False, "usage limit reached", True)
            await o.tool(e.who.id, "step_done", {"text": "ok"})

        w.fns = {"Mia": fn}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await until(lambda: o.asks)
        assert "usage limit" in next(iter(o.asks.values())).prompt
        bad = False
        await o.decide(next(iter(o.asks)), "Try again")
        await until(lambda: o.project.state == "ready")
        await o.close()

    run(go())


def test_names_in_words(world):
    team = world.store.colleagues()
    mia, theo = world.mia.id, world.theo.id
    assert mentioned("@mia and @You, not mail@Theox", team) == [mia, "you"]
    assert mentioned("@everyone", team) == [mia, theo]
    assert addressed("Mia, use the blue one", team) == ([mia], "use the blue one")
    assert addressed("Everyone: stop testing", team) == ([mia, theo], "stop testing")
    assert addressed("Use the blue one, Mia", team) == ([], "Use the blue one, Mia")
    for bad in ("", "You", "Two Words", "mia"):
        with pytest.raises(TeamError):
            world.store.save_colleague({"name": bad})


def test_screen_work_put_off_runs_when_the_user_is_away(world):
    w = world
    results = []

    async def mia(e, text):
        results.append(text)
        if "Your step now" in text:
            await o.tool(w.mia.id, "use_screen", {"text": "drag the files", "why": "upload"})
            return ""
        await o.tool(w.mia.id, "step_done", {"text": "uploaded"})

    w.fns["Mia"] = mia

    o = w.build()

    async def run():
        async with asyncio.timeout(15):
            await o.open(Project("p1", "T", "t", str(w.site), steps=[TeamStep("s1", "Upload", w.mia.id)]))
            while not o.asks:
                await asyncio.sleep(0.02)
            ask = next(iter(o.asks.values()))
            assert ask.options == ["Allow this time", "Always allow Mia", of.LATER, "No, find another way"]
            await o.decide(ask.id, of.LATER)
            await asyncio.sleep(0.2)
            assert w.ran == [] and len(results) == 1
            o.away()
            while o.project.state != "ready":
                await asyncio.sleep(0.02)
            assert len(w.ran) == 1
            await o.close()

    asyncio.run(run())


def test_a_decision_for_someone_free_becomes_a_step_and_opens_a_finished_project_again(world):
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            (e.copy / ("french.txt" if "add French" in text.split("Your step now")[-1] else "page.txt")).write_text(
                "x\n"
            )
            await o.tool(e.who.id, "step_done", {"text": "ok"})

        w.fns = {"Theo": writes(o, "tests.txt"), "Mia": mia}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id), TeamStep("s2", "Tests", w.theo.id, after=["s1"])))
        await o.running
        assert o.project.state == "ready"
        first = o.shown.commit
        o.add_work(w.mia.id, "add French")
        assert o.project.state == "running" and o.shown is None
        await o.running
        assert o.project.state == "ready" and o.shown.commit != first
        await o.merge()
        assert (w.site / "french.txt").exists()

    run(go())


def test_a_decision_comes_before_the_steps_that_have_not_started(world):
    w = world

    async def go():
        o = w.build()
        go_on = asyncio.Event()

        async def theo(e, text):
            await go_on.wait()
            await o.tool(e.who.id, "step_done", {"text": "ok"})

        w.fns = {"Theo": theo, "Mia": writes(o, "french.txt")}
        await o.open(w.project(TeamStep("s1", "Server", w.theo.id), TeamStep("s2", "Review", w.theo.id, after=["s1"])))
        await until(lambda: o.desks[w.theo.id].step)
        o.add_work(w.mia.id, "add French")
        assert [s.title for s in o.project.steps] == ["Server", "add French", "Review"]
        go_on.set()
        await o.running
        assert [s.status for s in o.project.steps] == ["done"] * 3
        assert (o.place(w.theo.id) / "french.txt").exists()  # the review saw it
        await o.close()

    run(go())


def test_what_a_free_colleague_changes_for_the_user_is_part_of_the_work_and_litter_is_not(world):
    w = world

    async def go():
        o = w.build()

        async def mia(e, text):
            (e.copy / "__pycache__").mkdir(exist_ok=True)
            (e.copy / "__pycache__" / "x.pyc").write_text("x")
            if "darker" in text:
                (e.copy / "dark.txt").write_text("x\n")
                return "Done."
            (e.copy / "page.txt").write_text("x\n")
            await o.tool(e.who.id, "step_done", {"text": "ok"})

        w.fns = {"Mia": mia, "Theo": writes(o, "t.txt")}
        await o.open(w.project(TeamStep("s1", "Page", w.mia.id)))
        await o.running
        o.from_user("@Mia please make it darker")
        await until(lambda: "dark.txt" in o.shown.names)
        assert sorted(o.shown.names) == ["dark.txt", "page.txt"]
        await o.close()

    run(go())
