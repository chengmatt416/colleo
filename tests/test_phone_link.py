"""The Mac's line to the phone server: what leaves the Mac, and what a phone
may ask for. The server itself is played here; tests/phone_live.py runs the
real one."""

import asyncio
import base64
import functools
import io
import json
import struct
import sys

from pathlib import Path

import httpx
import pytest
from PIL import Image

from colleo.phone import link
from colleo.types import Frame
from test_team_server import DRAFT, Brain, World, connected, until

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="phones and colleagues need macOS")

STATE = {"url": "https://phone.test", "client_id": "mac", "client_secret": "s3cret", "name": "colleo-1"}


def run_async(f):
    @functools.wraps(f)
    def sync(*a, **k):
        asyncio.run(asyncio.wait_for(f(*a, **k), 30))

    return sync


class Server:
    def __init__(self):
        self.docs, self.out, self.files, self.up, self.frames = {}, [], {}, asyncio.Queue(), []

    def connect(self, url, **kw):
        assert url == "wss://phone.test/mac/socket" and kw["additional_headers"]["CF-Access-Client-Secret"] == "s3cret"
        return self

    async def __aenter__(self):
        self.up.put_nowait({"t": "hello", "devices": [], "files": []})
        return self

    async def __aexit__(self, *a):
        return False

    async def send(self, text):
        if isinstance(text, bytes):
            return self.frames.append(text)
        m = json.loads(text)
        self.out.append(m)
        if m["t"] == "put":
            self.docs[m["key"]] = m["value"]

    async def close(self):
        pass

    def __aiter__(self):
        return self

    async def __anext__(self):
        return json.dumps(await self.up.get())

    def http(self, q):
        name = q.url.path.rpartition("/")[2]
        if q.method == "PUT":
            self.files[name] = q.content
            return httpx.Response(200, json={})
        return httpx.Response(200, content=self.files[name]) if name in self.files else httpx.Response(404)

    async def do(self, _id="1", **cmd):
        self.up.put_nowait({"t": "do", "id": _id, "device": "d1", "cmd": cmd})
        await until(lambda: self.replies(_id))
        return self.replies(_id)[0]

    def replies(self, key):
        return [m for m in self.out if m["t"] == "reply" and m["id"] == key]


@pytest.fixture
def world(tmp_path, monkeypatch):
    w = World(tmp_path, monkeypatch, Brain(ask={"questions": []}, team=DRAFT))
    w.server = Server()
    (tmp_path / "data").mkdir(exist_ok=True)
    w.hub.phone.path.write_text(json.dumps(STATE))
    w.hub.phone = link.Phone(w.hub, connect=w.server.connect, transport=httpx.MockTransport(w.server.http))
    monkeypatch.setattr(link, "SETTLE_S", 0)
    return w


async def project(w):
    return (await w.hub.new_project("Shop", str(w.site), [w.mia.id, w.theo.id])).project.id


@run_async
async def test_phones_see_the_project_and_nothing_private(world):
    w = world
    async with connected(w):
        key = await project(w)
        w.hub.offices[key].say("colleo", f"See {link.Path.home()}/secret/notes.txt")
        w.hub.phone.changed()
        await until(lambda: w.server.docs.get(f"chat:{key}"))
        everything = json.dumps(w.server.docs)
        assert str(w.site) not in everything and str(link.Path.home()) not in everything and "~/secret" in everything
        assert [p["title"] for p in w.server.docs["team"]["projects"]] == ["Shop"]
        assert {c["name"] for c in w.server.docs["team"]["colleagues"]} == {"Mia", "Theo"}
        await until(lambda: any(m["t"] == "only" for m in w.server.out))


@run_async
async def test_a_phone_writes_draws_and_is_told_what_failed(world):
    w = world
    async with connected(w):
        key = await project(w)
        assert (await w.server.do("a", action="say", project=key, text="@Mia hello"))["ok"]
        assert w.hub.store.posts(key)[-1].text == "@Mia hello"
        drawing = f"{'a' * 32}.png"
        w.server.files[drawing] = b"\x89PNG\r\n\x1a\n" + b"0" * 40
        assert (await w.server.do("b", action="board.add", project=key, file=drawing, title="Sketch"))["ok"]
        pin = w.hub.store.pins(key)[0]
        assert (pin.title, pin.who) == ("Sketch", "you") and link.Path(pin.file).read_bytes() == w.server.files[drawing]
        # It goes back up under its own name, and the phone's copy is dropped.
        await until(lambda: w.server.docs.get(f"board:{key}", [{}])[0].get("file"))
        assert w.server.files[w.server.docs[f"board:{key}"][0]["file"]] == w.server.files[drawing]
        assert {"t": "forget", "file": drawing} in w.server.out
        for bad in (
            {"action": "memory.clear"},
            {"action": "phone.setup"},
            {"action": "phone.off"},
            {"action": "say", "project": "nope", "text": "x"},
            {"action": "board.add", "project": key, "file": "/etc/passwd"},
            {"action": "board.add", "project": key, "file": "../../../../etc/passwd.png"},
        ):
            r = await w.server.do(json.dumps(bad), **bad)
            assert r["ok"] is False and r["error"], bad
        # The same request twice, after a broken connection, counts once.
        n = len(w.hub.store.posts(key))
        w.server.up.put_nowait(
            {
                "t": "do",
                "id": "a",
                "device": "d1",
                "seq": 5,
                "cmd": {"action": "say", "project": key, "text": "@Mia hello"},
            }
        )
        await until(lambda: {"t": "got", "seq": 5} in w.server.out)
        await asyncio.sleep(0.05)
        assert len(w.hub.store.posts(key)) == n


@run_async
async def test_a_question_is_answered_from_the_phone_and_its_card_closes(world):
    w = world
    async with connected(w):
        await until(lambda: w.hub.phone.online)
        s = w.hub.session
        events, emit = [], s.emit

        async def spy(kind, /, **d):
            events.append((kind, d))
            await emit(kind, **d)

        s.emit = spy
        ask = asyncio.create_task(
            s.request("k1", "confirm.request", 5, confirm_id="k1", cmd_id=None, summary="Send the email", countdown_s=5)
        )
        await until(lambda: any(m["t"] == "notify" for m in w.server.out))
        note = next(m for m in w.server.out if m["t"] == "notify")
        assert (
            note["urgent"] and note["ask"]["options"] == ["Allow", "Don't allow"] and note["body"] == "Send the email"
        )
        assert (await w.server.do("n", action="answer", id="k1", choice=7))["ok"] is False
        assert not ask.done()
        assert (await w.server.do("y", action="answer", id="k1", choice=0))["ok"]
        assert await ask is True and ("request.closed", {"id": "k1"}) in events
        assert "already" in (await w.server.do("z", action="answer", id="k1", choice=0))["error"]
        no = asyncio.create_task(
            s.request("k2", "confirm.request", 5, confirm_id="k2", cmd_id=None, summary="Delete", countdown_s=5)
        )
        await until(lambda: "k2" in w.hub.phone.asks)
        await w.server.do("d", action="answer", id="k2", choice=1)
        assert await no is False
        pick = asyncio.create_task(
            s.request(
                "k3",
                "decision.request",
                5,
                decision_id="k3",
                cmd_id=None,
                prompt="Which?",
                options=["Red", "Blue"],
                countdown_s=5,
            )
        )
        await until(lambda: "k3" in w.hub.phone.asks)
        await w.server.do("p", action="answer", id="k3", choice=1)
        assert await pick == (2, "Blue")


def picture(seq, size=(1440, 900)):
    out = io.BytesIO()
    Image.new("RGB", size, "#f4f1ea").save(out, "JPEG")
    return Frame(jpeg=out.getvalue(), width=size[0], height=size[1], t=0.0, seq=seq)


def frames(w):
    """The live pictures sent so far: (device, what it says, the picture)."""
    out = []
    for b in w.server.frames:
        n = struct.unpack(">H", b[8:10])[0]
        out.append((b[:8].decode().strip(), json.loads(b[10 : 10 + n]), b[10 + n :]))
    return out


@run_async
async def test_the_screen_is_shown_only_when_allowed_and_only_when_it_changed(world, monkeypatch):
    w = world
    monkeypatch.setattr(link, "FRAME_S", 0.2)

    async def ask(n, **more):
        had = len(w.server.frames)
        w.server.up.put_nowait({"t": "frame", "device": "d1", "who": "mac", "n": n, "edge": 700, **more})
        await until(lambda: len(w.server.frames) > had)
        return frames(w)[-1]

    async with connected(w):
        await until(lambda: w.hub.phone.online)
        ring = w.hub.session.ring
        ring.push(picture(10_001))
        device, head, jpeg = await ask(0)
        assert device == "d1" and "Settings" in head["error"] and not jpeg
        await w.hub.command({"action": "phone.screen", "ok": True})
        _, head, jpeg = await ask(0)
        assert "error" not in head and Image.open(io.BytesIO(jpeg)).size == (480, 300)
        _, head, jpeg = await ask(1)  # nothing changed: said so, and how long it waited
        assert not jpeg and head["n"] == 1 and head["waited"] >= 200
        ring.push(picture(10_002))
        assert (await ask(2, edge=5000))[2]
        await w.hub.command({"action": "phone.screen", "ok": False})
        assert "error" in (await ask(3))[1]


@run_async
async def test_the_ipad_app_on_the_mac_needs_no_server(world):
    w = world
    seen = []

    async def tell(**m):
        await w.hub.command({"action": "phone.local", "text": json.dumps(m)})

    async with connected(w):
        key = await project(w)
        s, emit = w.hub.session, w.hub.session.emit

        async def spy(kind, /, **d):
            if kind == "phone.local":
                seen.append(d["message"])
            return await emit(kind, **d)

        s.emit = spy
        await tell(t="open")
        await until(lambda: seen)
        assert seen[0]["t"] == "hello" and f"chat:{key}" in seen[0]["docs"]
        drawing = f"{'c' * 32}.jpg"
        w.hub.phone.inbox.mkdir(parents=True, exist_ok=True)
        (w.hub.phone.inbox / drawing).write_bytes(picture(1).jpeg)
        await tell(
            t="do",
            id="p",
            cmd={"action": "board.add", "project": key, "file": drawing, "title": "Sketch", "text": "@Mia look"},
        )
        await until(lambda: any(m["t"] == "reply" and m["id"] == "p" for m in seen))
        assert next(m for m in seen if m["t"] == "reply")["ok"] and not (w.hub.phone.inbox / drawing).exists()
        await until(lambda: any(m.get("key") == f"board:{key}" and m["value"] for m in seen))
        assert all(link.Path(f).is_file() for m in seen for f in (m.get("files") or {}).values())
        for bad in ("../../etc/passwd", f"{'c' * 32}/x.jpg", drawing):
            await tell(t="do", id=bad, cmd={"action": "board.add", "project": key, "file": bad})
            await until(lambda: any(m.get("id") == bad for m in seen))  # noqa: B023
            assert next(m for m in seen if m.get("id") == bad).get("error")
        s.ring.push(picture(10_001))
        await tell(t="frame", who="mac", n=0, edge=960)
        await until(lambda: any(m["t"] == "frame" for m in seen))
        assert base64.b64decode(next(m for m in seen if m["t"] == "frame")["jpeg"])[:2] == b"\xff\xd8"
        await tell(t="close")
        n = len(seen)
        w.hub.phone.changed()
        await asyncio.sleep(0.1)
        assert len(seen) == n


@run_async
async def test_talking_reaches_the_colleague_and_the_phone_hears_the_answer(world, monkeypatch):
    w = world
    async with connected(w):
        key = await project(w)
        s = w.hub.session

        async def words(pcm, apple=False):
            assert apple  # Apple's speech may stand in: the app has no copy of a phone's recording
            assert pcm == b"\0\0" * 100
            return "Theo, how is it going?"

        async def speak(who, text):
            return "Nearly done."

        monkeypatch.setattr(s, "transcribe", words)
        monkeypatch.setattr(w.hub.offices[key], "speak", speak)
        clip = f"{'b' * 32}.pcm"
        w.server.files[clip] = b"\0\0" * 100
        assert (await w.server.do("w", action="walkie", project=key, file=clip))["ok"]
        await until(lambda: any(m["t"] == "voice" for m in w.server.out))
        v = next(m for m in w.server.out if m["t"] == "voice")
        assert (v["to"], v["who"], v["text"]) == ("d1", w.theo.id, "Nearly done.")


@run_async
async def test_a_code_and_turning_it_off(world):
    w = world
    async with connected(w):
        p = w.hub.phone
        await until(lambda: p.online)
        assert p.path.stat().st_mode & 0o777 in (0o600, 0o644)
        await w.hub.command({"action": "phone.code"})
        code = next(m for m in w.server.out if m["t"] == "code")
        assert len(code["code"]) == 6 and p.payload()["code"] == code["code"]
        assert "s3cret" not in json.dumps(p.payload())
        p.save()
        assert p.path.stat().st_mode & 0o777 == 0o600
        w.server.up.put_nowait(
            {
                "t": "devices",
                "paired": "d1",
                "devices": [{"id": "d1", "name": "iPhone", "email": "x", "seen": 1000, "push": False, "online": True}],
            }
        )
        await until(lambda: p.devices)
        assert "code" not in p.payload() and p.payload()["devices"][0]["name"] == "iPhone"
        await w.hub.command({"action": "phone.off"})
        assert {"t": "wipe"} in w.server.out and p.now == "off" and not p.path.exists()


@run_async
async def test_a_phone_makes_changes_and_removes_projects_and_colleagues(world, monkeypatch, tmp_path):
    w = world
    monkeypatch.setattr(link.Path, "home", lambda: tmp_path / "home")
    async with connected(w):
        key = await project(w)
        do = w.server.do
        assert "name" in (await do("1", action="project.new", title=" ", members=w.mia.id))["error"]
        assert "colleague" in (await do("2", action="project.new", title="Trip", members="nobody"))["error"]
        assert not (tmp_path / "home" / "Colleo").exists()
        for n, name in (("3", "Trip"), ("4", "Trip 2")):
            r = await do(n, action="project.new", title="../Trip", members=f"{w.mia.id},{w.theo.id}")
            p = w.hub.store.project(r["project"])
            assert Path(p.folder).parent == (tmp_path / "home" / "Colleo").resolve() and Path(p.folder).name.endswith(
                name
            )
        r = await do("5", action="project.new", title="More", members=w.mia.id, where=key)
        assert w.hub.store.project(r["project"]).folder == w.hub.store.project(key).folder
        await until(lambda: any(p["id"] == r["project"] for p in w.server.docs["team"]["projects"]))
        assert str(tmp_path) not in json.dumps(w.server.docs)
        assert (await do("6", action="project.save", project=r["project"], title="Better", members=w.theo.id))["ok"]
        p = w.hub.store.project(r["project"])
        assert (p.title, p.members) == ("Better", [w.theo.id])
        assert (await do("7", action="project.remove", project=r["project"]))["ok"] and w.hub.store.project(
            r["project"]
        ) is None
        assert w.site.is_dir()
        assert (
            await do("8", action="colleague.save", name="Ada", role="Tests", engine="codex", color="teal", screen="ask")
        )["ok"]
        ada = next(c for c in w.hub.store.colleagues() if c.name == "Ada")
        assert "Mac" in (await do("9", action="colleague.save", id=ada.id, name="Ada", screen="allow"))["error"]
        assert (await do("10", action="colleague.save", id=ada.id, name="Ada", role="Writing"))["ok"]
        assert (w.hub.store.colleague(ada.id).role, w.hub.store.colleague(ada.id).engine) == ("Writing", "codex")
        assert (await do("11", action="colleague.remove", id=ada.id))["ok"] and w.hub.store.colleague(ada.id) is None
        await do("12", action="board.add", project=key, text="A note")
        pin = w.hub.store.pins(key)[0]
        assert (await do("13", action="board.remove", project=key, id=pin.id))["ok"] and not w.hub.store.pins(key)


@run_async
async def test_a_phone_changes_only_the_settings_the_app_lists(world):
    w = world
    async with connected(w):
        assert "Mac" in (await w.server.do("0", action="settings.set", key="voiceOn", value=True))["error"]
        w.hub.phone.settings = [
            {"key": "voiceOn", "group": "Voice", "title": "Speak", "kind": "switch", "value": False},
            {
                "key": "mode",
                "group": "Work",
                "title": "Mode",
                "kind": "pick",
                "value": "background",
                "restarts": True,
                "options": [{"value": "background", "title": "B"}, {"value": "guide", "title": "G"}],
            },
        ]
        w.hub.phone.changed()
        await until(lambda: w.server.docs.get("settings"))
        s, sent = w.hub.session, []
        emit = s.emit

        async def spy(kind, /, **d):
            if kind == "settings.set":
                sent.append((d["key"], d["value"]))
            await emit(kind, **d)

        s.emit = spy
        for n, key, value in (
            ("1", "driveConsent", True),
            ("2", "confirmRisky", False),
            ("3", "voiceOn", "yes"),
            ("4", "mode", "drive"),
        ):
            assert not (await w.server.do(n, action="settings.set", key=key, value=value))["ok"], key
        assert sent == []
        assert (await w.server.do("5", action="settings.set", key="voiceOn", value=True))["ok"]
        assert (await w.server.do("6", action="settings.set", key="mode", value="guide"))["ok"]
        assert sent == [("voiceOn", True), ("mode", "guide")]
        s.turn_busy = lambda: True
        assert "working" in (await w.server.do("7", action="settings.set", key="mode", value="background"))["error"]


@run_async
async def test_a_phone_takes_the_mouse_only_when_the_mac_allows_it(world, monkeypatch):
    w = world
    monkeypatch.setattr(link, "HANDS_S", 0.3)
    async with connected(w):
        await until(lambda: w.hub.phone.online)
        s, emit, seen, answer = w.hub.session, w.hub.session.emit, [], {"ok": True}

        async def app(kind, /, **d):
            if kind == "phone.hands":
                seen.append(d)
                if d.get("on"):
                    asyncio.create_task(w.hub.command({"action": "phone.hands", **answer}))
            await emit(kind, **d)

        s.emit = app
        devices = [
            {"id": k, "name": n, "email": "x", "seen": 0, "push": False, "online": True}
            for k, n in (("d1", "iPhone"), ("d2", "iPad"))
        ]
        w.server.up.put_nowait({"t": "devices", "devices": devices})
        touch = lambda device="d1", e=(("m", 0.5, 0.5),): w.server.up.put_nowait(  # noqa: E731
            {"t": "hands", "device": device, "e": [list(x) for x in e]}
        )  # noqa: E731
        ended = lambda: [m for m in w.server.out if m["t"] == "hands"]  # noqa: E731

        # Off, and off again without the screen: nothing reaches the app.
        assert "Settings" in (await w.server.do("1", action="control.start"))["error"]
        await w.hub.command({"action": "phone.control", "ok": True})
        assert "Settings" in (await w.server.do("2", action="control.start"))["error"]
        touch()
        await w.hub.command({"action": "phone.screen", "ok": True})
        await asyncio.sleep(0.05)
        assert not seen

        # The app has a say.
        answer = {"ok": False, "text": "Your Mac is locked."}
        assert (await w.server.do("3", action="control.start"))["error"] == "Your Mac is locked."
        answer = {"ok": True}
        seen.clear()
        assert (await w.server.do("4", action="control.start"))["ok"] and seen == [{"on": True, "name": "iPhone"}]

        # In order, only from that phone, and only what is well formed.
        touch("d2")
        for i in range(30):
            touch(e=[("m", i / 100, 0)])
        touch(e=[("t", "hi"), ("m",), (1, 2), ("m", True, 0), ("k", "a", float("nan"))])
        await until(lambda: len(seen) == 32)
        assert [d["events"][0][1] for d in seen[1:31]] == [i / 100 for i in range(30)] and seen[31] == {
            "events": [["t", "hi"]]
        }
        w.server.up.put_nowait({"t": "do", "id": "5", "device": "d2", "cmd": {"action": "control.start"}})
        await until(lambda: w.server.replies("5"))
        assert "Another device" in w.server.replies("5")[0]["error"]

        # Silence: everything is let go, and the phone hears why.
        await until(lambda: ended())
        assert seen[-1] == {"on": False} and ended()[-1]["why"] and not w.hub.phone.hands

        # Stopped at the Mac, by the switch there, and when the phone goes away.
        await w.server.do("6", action="control.start")
        await w.hub.command({"action": "phone.hands", "ok": False, "text": "Stopped on your Mac."})
        assert ended()[-1]["why"] == "Stopped on your Mac." and not w.hub.phone.hands
        await w.server.do("7", action="control.start")
        await w.hub.command({"action": "phone.control", "ok": False})
        assert seen[-1] == {"on": False} and not w.hub.phone.hands
        await w.hub.command({"action": "phone.control", "ok": True})
        await w.server.do("8", action="control.start")
        w.server.up.put_nowait({"t": "devices", "devices": devices[1:]})
        await until(lambda: not w.hub.phone.hands)
        n = len(seen)
        touch()
        await asyncio.sleep(0.05)
        assert len(seen) == n


@run_async
async def test_two_requests_under_way_get_two_pictures(world):
    w = world
    async with connected(w):
        await until(lambda: w.hub.phone.online)
        await w.hub.command({"action": "phone.screen", "ok": True})
        ring = w.hub.session.ring
        for n in (0, 1):
            w.server.up.put_nowait({"t": "frame", "device": "d1", "who": "mac", "n": n, "edge": 480})
            await asyncio.sleep(0)
        ring.push(picture(20_001))
        await until(lambda: len(frames(w)) == 1)
        ring.push(picture(20_002))
        await until(lambda: len(frames(w)) == 2)
        assert all(f[2] for f in frames(w))


@run_async
async def test_the_screen_as_video_for_the_phone_that_looks(world, monkeypatch):
    from colleo.phone import link

    monkeypatch.setattr(link, "HANDS_S", 0.5)
    w = world
    async with connected(w):
        await until(lambda: w.hub.phone.online)
        s, emit, seen = w.hub.session, w.hub.session.emit, []

        async def app(kind, /, **d):
            if kind == "phone.film":
                seen.append(d)
            await emit(kind, **d)

        s.emit = app
        say = lambda device="d1", **m: w.server.up.put_nowait({"t": "film", "device": device, **m})  # noqa: E731
        ended = lambda: [m["to"] for m in w.server.out if m["t"] == "film"]  # noqa: E731
        packet = lambda n: b"\x00\x02{}" + bytes([n])  # noqa: E731
        film = lambda n: s.media(struct.pack(">BdI", 4, 1.0, n) + packet(n))  # noqa: E731

        # The screen is not shown to phones: nothing starts, and nothing the app sends goes out.
        say(on=True)
        await until(lambda: ended() == ["d1"])
        film(1)
        await asyncio.sleep(0.05)
        assert not seen and not w.server.frames

        await w.hub.command({"action": "phone.screen", "ok": True})
        say(on=True)
        await until(lambda: seen)
        assert seen == [{"on": True, "fps": 60}]
        for n in range(20):
            film(n)
        await until(lambda: len(w.server.frames) == 20)
        assert w.server.frames == [b"d1      " + packet(n) for n in range(20)]  # in order, untouched, for that phone

        # What it has shown goes to the app; another phone has no say and gets single pictures.
        say(seen=19)
        say(key=True)
        say("d2", seen=3)
        say("d2", on=True)
        await until(lambda: ended() == ["d1", "d2"])
        assert seen[1:] == [{"seen": 19}, {"key": True}] and w.hub.phone.viewer == "d1"

        # Silence ends it; so do the switch, the app, and the phone itself.
        await until(lambda: not w.hub.phone.viewer)
        assert seen[-1] == {"on": False} and ended()[-1] == "d1"
        for stop in (
            w.hub.command({"action": "phone.screen", "ok": False}),
            w.hub.command({"action": "phone.film", "ok": False}),
        ):
            await w.hub.command({"action": "phone.screen", "ok": True}) if not w.hub.phone.state.get("screen") else None
            say(on=True)
            await until(lambda: w.hub.phone.viewer == "d1")
            await stop
            assert not w.hub.phone.viewer and seen[-1] == {"on": False}
        say(on=True)
        await until(lambda: w.hub.phone.viewer == "d1")
        say(on=False)
        await until(lambda: not w.hub.phone.viewer)
        n = len(w.server.frames)
        film(99)
        await asyncio.sleep(0.05)
        assert len(w.server.frames) == n
