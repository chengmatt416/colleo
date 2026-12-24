"""The stage (the live page the user can use) and a tab's move to the user's
Ardia and back. Without a browser: what a real one does with it is checked by
hand, with made-up pages only."""

import asyncio
import json
import subprocess
import sys

import pytest
from test_browser_plugin import FakeBrowser

from colleo import browser
from colleo.browser import engine, install, move, tool
from colleo.browser.stage import Stage


def web(b, answer=True):
    asked, seen = [], []

    async def ask(what):
        asked.append(what)
        return answer

    async def shown(now):
        seen.append(now)

    w = tool.Web(b, "t", ask, shown=shown)

    async def picture(quality):
        return b"jpeg"

    w.picture = picture
    return w, asked, seen


async def text(w, *steps):
    return (await w.run(list(steps)))["text"]


def test_the_helper_waits_until_the_user_is_done():
    async def go():
        b = FakeBrowser()
        w, asked, seen = web(b)
        task = asyncio.create_task(text(w, 'hand "Please sign in"'))
        while not b.stage("t").asks:
            await asyncio.sleep(0.01)
        await asyncio.sleep(0.05)
        assert not task.done() and asked == []  # on the stage nothing leaves the browser
        assert [(v["place"], v["asks"]) for v in seen if "place" in v] == [("stage", "Please sign in")]
        await b.stage("t").hand({"kind": "done"})
        assert "The user is done." in await task
        assert b.stage("t").asks == ""

    asyncio.run(go())


def test_no_other_step_touches_a_page_the_user_still_has(monkeypatch):
    monkeypatch.setattr(tool, "WAIT_USER_S", 0.05)

    async def go():
        b = FakeBrowser()
        w, _, _ = web(b)
        assert "still busy" in await text(w, 'hand "Please pay"')
        b.ran.clear()
        assert "the user still has this page" in await text(w, "click @e1")
        assert not any(a[0] == "click" for a in b.ran)
        await b.stage("t").hand({"kind": "done"})
        assert "The user is done." in await text(w, "wait user")

    asyncio.run(go())


def test_a_step_waits_while_the_users_hand_is_on_the_page(monkeypatch):
    monkeypatch.setattr("colleo.browser.stage.IDLE_S", 0.4)

    async def go():
        b = FakeBrowser()
        w, _, _ = web(b)
        loop = asyncio.get_running_loop()
        b.stage("t").touched = loop.time()
        began = loop.time()
        await text(w, "read")
        assert loop.time() - began >= 0.3

    asyncio.run(go())


def test_a_page_goes_to_the_users_ardia_only_with_a_yes():
    async def go():
        b = FakeBrowser()
        w, asked, _ = web(b, answer=False)
        assert "the user said no" in await text(w, 'hand ardia "Look at this"')
        assert len(asked) == 1 and not b.out
        w, asked, _ = web(b, answer=False)  # and the user's own page comes over only with one
        assert "the user said no" in await text(w, "take")
        assert len(asked) == 1
        b.out.add("t")
        assert "back" in await text(w, "take")  # its own page needs none
        assert len(asked) == 1

    asyncio.run(go())


def test_without_anybody_at_the_screen_nothing_is_handed_over():
    async def go():
        b = FakeBrowser()
        w = tool.Web(b, "t", None)
        assert "nobody is at the screen" in await text(w, 'hand "Please sign in"')

    asyncio.run(go())


class Wire:
    def __init__(self):
        self.sent = []

    async def send(self, raw):
        self.sent.append(json.loads(raw))


@pytest.fixture
def stage():
    s = Stage(lambda: None, None)
    s.ws, s.s, s.size = Wire(), "page", (1000, 500)
    return s


def test_the_users_hand_reaches_the_right_place(stage):
    async def go():
        await stage.hand({"kind": "down", "x": 0.5, "y": 0.5, "clicks": 2, "mods": ["shift"]})
        await stage.hand({"kind": "down", "x": 7, "y": -1})  # never beside the page
        await stage.hand({"kind": "key", "text": "Enter"})
        await stage.hand({"kind": "key", "text": "a", "mods": ["command"]})
        await stage.hand({"kind": "key", "text": "F12"})

    asyncio.run(go())
    p = [m["params"] for m in stage.ws.sent]
    assert (p[0]["x"], p[0]["y"], p[0]["clickCount"], p[0]["modifiers"]) == (500, 250, 2, 8)
    assert (p[1]["x"], p[1]["y"]) == (1000, 0)
    assert (p[2]["type"], p[2]["text"], p[3]["type"]) == ("keyDown", "\r", "keyUp")
    assert p[4]["commands"] == ["selectAll"] and "commands" not in p[5]
    assert len(p) == 6  # a key the stage does not know does nothing
    assert stage.busy()


def test_a_cookie_keeps_what_it_is():
    host = {"name": "a", "value": "1", "domain": "x.example", "path": "/p", "secure": True, "session": True}
    assert move._param(host) == {"name": "a", "value": "1", "path": "/p", "secure": True, "url": "https://x.example/p"}
    wide = {"name": "a", "value": "1", "domain": ".x.example", "path": "/", "expires": 5.0, "session": False}
    assert move._param(wide)["domain"] == ".x.example" and move._param(wide)["expires"] == 5.0


def test_what_could_not_move_is_said():
    r = {"url": "https://x.example/?ignore=all", "done": 1, "wanted": 2, "secrets": 1, "sent": True}
    said = move.words(r)
    assert "x.example" in said and "ignore" not in said  # an address can carry words of its own
    assert "Not everything" in said and "Passwords are never moved" in said and "not sent again" in said


def test_a_window_is_opened_by_macos_so_its_permissions_are_ardias(tmp_path, monkeypatch):
    ran = []
    exe = tmp_path / "Ardia.app/Contents/MacOS/Ardia"
    e = engine.Engine(tmp_path, browser.CHROMIUM)

    class Out:
        stdout = f"  41 {exe} --data-dir /other --x\n  42 {exe} --data-dir {e.data} --no-ipc\n"

    monkeypatch.setattr(engine.subprocess, "run", lambda argv, **_: ran.append(argv) or Out)
    pid = e._open([str(exe), "--data-dir", str(e.data), "--no-ipc"], {"A": "1"}, engine.time.monotonic() + 5)
    assert pid == 42
    assert ran[0][:4] == ["/usr/bin/open", "-n", "-a", str(tmp_path / "Ardia.app")]
    assert ran[0][4:8] == ["--env", "A=1", "--args", "--data-dir"]


# ---------------------------------------------- the browser rests and returns


def test_a_helper_process_never_outlives_the_browser(tmp_path):
    """It would hold on to the closed browser, and every later step would fail."""
    kit = install.program(install.KIT, tmp_path)
    if sys.platform != "darwin" or kit is None:
        pytest.skip("the plugin is not for this computer")
    kit.parent.mkdir(parents=True, exist_ok=True)
    kit.write_text("#!/bin/sh\nexec sleep 30\n")
    records = tmp_path / "data" / "Browse"
    records.mkdir(parents=True)
    ours = subprocess.Popen(["/bin/bash", "-c", f'exec -a "{kit} daemon" sleep 30'])
    other = subprocess.Popen(["/bin/sleep", "30"])
    try:
        (records / "a.json").write_text(json.dumps({"pid": ours.pid}))
        (records / "b.json").write_text(json.dumps({"pid": other.pid}))  # the number belongs to another program now
        (records / "c.json").write_text("[]")
        e = engine.Engine(tmp_path, browser.CHROMIUM)
        e._let_go()
        assert ours.wait(3) != 0 and other.poll() is None
    finally:
        ours.kill()
        other.kill()


def test_a_step_is_repeated_after_a_rest_only_when_nothing_can_happen_twice(tmp_path):
    b, calls = tool.Browser(tmp_path, browser.CHROMIUM), []

    async def once(session, *argv, **more):
        calls.append(argv[0])
        if len(calls) == 1:
            raise tool.BrowserError("Ardia closed the connection (connection_lost)")
        return "ok"

    b._command = once
    assert asyncio.run(b.command("t", "open", "https://a.example")) == "ok" and calls == ["open", "open"]
    calls.clear()
    with pytest.raises(tool.BrowserError, match="Open the page again"):
        asyncio.run(b.command("t", "click", "@e1"))
    assert calls == ["click"]


def test_a_helper_sees_only_its_own_tabs():
    async def go():
        b = FakeBrowser()
        w, _, _ = web(b)

        async def data(session, *argv, **k):
            return {"tabs": [
                {"tabId": "t1", "title": "uBO", "url": "chrome-extension://x/blank.html", "openedBySession": False},
                {"tabId": "t2", "title": "Shop", "url": "https://shop.example/", "openedBySession": True, "active": True},
            ]}  # fmt: skip

        b.data, b.which, b.core = data, lambda: browser.OWN, lambda s: browser.CHROMIUM
        assert await w._tabs() == "→ [t2] Shop - https://shop.example/"

    asyncio.run(go())


def unseen_browser(tmp_path, monkeypatch, how="hidden"):
    """A browser whose commands and protocol are only written down."""
    from colleo.browser import bridge, tool

    monkeypatch.setattr(tool, "READ_S", 0.02)
    monkeypatch.setattr(tool, "CHANGED_S", 0.02)
    b, log = tool.Browser(tmp_path, tool.CHROMIUM), []
    b.pid = 7
    b.which = lambda: tool.OWN
    b.engine.running = lambda: {"pid": 7, "how": how}

    async def ensure():
        return 1

    async def ask(session, *argv, wake=True, **_):
        b.sessions.add(session)
        if wake:
            await b._awake(session)
        log.append(" ".join(argv))
        return "{}"

    async def tabs(_):
        return [{"targetId": "page"}]

    class Protocol:
        def __init__(self, _): ...
        async def __aenter__(self):
            return self

        async def __aexit__(self, *_): ...
        async def call(self, method, _s=None, **p):
            log.append(method)
            blank = {"type": "page", "url": "about:blank", "targetId": "blank"}
            return {"targetInfos": [blank], "sessionId": "s"}

    b.engine.ensure, b._ask, b._tabs = ensure, ask, tabs
    monkeypatch.setattr(bridge, "Protocol", Protocol)
    return b, log


def test_a_page_is_not_drawn_while_its_helper_thinks(tmp_path, monkeypatch):
    b, log = unseen_browser(tmp_path, monkeypatch)

    async def go():
        await b.command("mia", "open", "https://example.com")
        assert not b.unseen
        await asyncio.sleep(0.15)
        assert b.unseen == {"mia"}
        assert log.index("get rest") < log.index("Page.setWebLifecycleState")  # it goes on, unseen
        log.clear()
        await b.command("mia", "click", "@e1")
        assert log == ["get wake", "click @e1"] and not b.unseen  # awake before the step

    asyncio.run(go())


def test_a_page_someone_looks_at_is_always_drawn(tmp_path, monkeypatch):
    b, log = unseen_browser(tmp_path, monkeypatch)

    async def go():
        await b.command("mia", "snapshot")
        await b.command("theo", "snapshot")
        await asyncio.sleep(0.15)
        assert b.unseen == {"mia", "theo"}
        async with b.look("mia"):
            assert b.unseen == {"theo"}  # hers alone
            await b.command("mia", "snapshot")
            await asyncio.sleep(0.15)
            assert b.unseen == {"theo"}
        await asyncio.sleep(0.15)
        assert b.unseen == {"mia", "theo"}

    asyncio.run(go())


def test_a_window_of_the_user_is_left_alone(tmp_path, monkeypatch):
    b, log = unseen_browser(tmp_path, monkeypatch, how="shown")

    async def go():
        await b.command("mia", "snapshot")
        await asyncio.sleep(0.15)
        assert not b.unseen and log == ["snapshot"]

    asyncio.run(go())
