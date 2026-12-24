"""This Mac's line to the phone server.

The Mac calls out, from any network, and stays the only source of truth: it
sends small documents (projects, chats, boards, what the Mac does) whenever
they change, and carries out what the user's paired phones ask, from a short
list of things. File paths, folders, code and memory never leave the Mac.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import math
import os
import random
import re
import struct
import secrets
import tempfile
import time
from collections import deque
from io import BytesIO
from contextlib import suppress
from pathlib import Path

import httpx
from PIL import Image
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

from ..audio.utterance import clean_transcript
from ..redact import redact
from ..team.copies import CopyError
from ..team.lock import LockUnavailable
from ..team.store import TeamError
from . import cloudflare, hosted

CODE_MINUTES = 10
RECENT = 20  # projects whose chat and board the phone gets
LOG_LINES = 60
AI_LOOK_S = 300  # how often the number of the included AI is asked for
UPLOAD_MAX = 95 << 20
PULL_MAX = 25 << 20
KINDS = {"jpg", "jpeg", "png", "gif", "webp", "heic", "mp4", "mov", "m4v", "pdf"}
SETTLE_S = 0.25
EDGES = (480, 960, 1280)  # sizes of live pictures; the phone asks for what its connection carries
FRAME_S = 2.0  # how long a picture request waits for something new
HANDS_S = 6.0  # a phone in control says so every two seconds; without that everything is let go
HANDS_MAX = 200
LOCAL = "sidecar"  # the control center on an iPad used as a second screen
OFF, WORKING, NEEDS, ON = "off", "working", "needs", "on"


class Refused(Exception):
    """Told to the phone, word for word."""


def tidy(text) -> str:
    """No secrets and not the name of the user's home folder."""
    return redact(str(text)).replace(str(Path.home()), "~")


class Phone:
    def __init__(self, hub, connect=connect, transport=None):
        self.hub, self.connect, self.transport = hub, connect, transport
        self.path = hub.dir / "phone.json"
        self.state = self._load()
        self.now = ON if self.state.get("url") else OFF
        self.step = self.problem = self.needs = self.link = ""
        self.options: list[dict] = []
        self.token = ""  # only while a setup waits for one more answer
        self.account = hosted.Account(hub.dir, transport=transport)
        self.number = ""  # to compare with the browser, while this Mac signs in at Colleo's server
        self.checked = 0.0  # when the server's app was last compared with the published one
        self.code = None
        self.code_until = 0.0
        self.devices: list[dict] = []
        self.online = False
        self.ws = None
        self.sent: dict[str, str] = {}
        self.stored: set[str] = set()  # files the server has
        self.names: dict[tuple, str] = {}  # (path, time, size) -> its name there
        self.failed: set[str] = set()
        self.log: deque = deque(maxlen=LOG_LINES)
        self.asks: dict[str, dict] = {}  # the main session's open questions
        self.told: set[str] = set()  # asks a phone was already notified of
        self.tasks: dict[str, str] = {}
        self.settings: list[dict] = []  # what the app lets a phone change
        self.plan: dict | None = None
        self.label = ""
        self.done: deque = deque(maxlen=500)  # what phones asked for, once each
        self.looks: dict[tuple[str, str], int] = {}  # (device, who) -> the last picture sent
        self.hands = ""  # the device that has the mouse and keyboard now
        self.viewer = ""  # the device that gets this screen as video
        self.viewed = 0.0  # when it last said so
        self.reel: asyncio.Queue | None = None
        self.rolling: asyncio.Task | None = None
        self.touches: asyncio.Queue = asyncio.Queue()
        self.playing: asyncio.Task | None = None
        self.allowance: asyncio.Task | None = None  # keeps the included AI's number fresh
        self.answer: asyncio.Future | None = None
        self.seal: hosted.Keys | None = None  # only with Colleo's server
        self.local = False  # the Sidecar control center is open
        self.local_sent: dict[str, str] = {}
        self.dirty = asyncio.Event()
        self.jobs: set[asyncio.Task] = set()
        self.line: asyncio.Task | None = None
        self.setting: asyncio.Task | None = None
        self.redraw: asyncio.Task | None = None
        self.places: dict[str, str] = {}  # file name -> where it is, for the app only

    # ------------------------------------------------------------ kept on this Mac
    def _load(self) -> dict:
        try:
            d = json.loads(self.path.read_text())
            return d if isinstance(d, dict) else {}
        except (OSError, ValueError):
            return {}

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=self.path.parent)  # made readable for the user only
        with os.fdopen(fd, "w") as f:
            json.dump(self.state, f)
        os.replace(tmp, self.path)

    def spawn(self, coro) -> None:
        t = asyncio.create_task(coro)
        self.jobs.add(t)
        t.add_done_callback(self.jobs.discard)

    # ------------------------------------------------------------ for Settings
    def payload(self) -> dict:
        code = self.code if self.code_until > time.time() else None
        return {
            "state": self.now,
            "online": self.online,
            "screen": bool(self.state.get("screen")),
            "control": bool(self.state.get("control")),
            "devices": [
                {k: d[k] for k in ("id", "name", "online", "push")} | {"seen": d["seen"] / 1000} for d in self.devices
            ],
            "token_page": cloudflare.TOKEN_PAGE,
            "outdated": self.now == ON and not self.hosted and self.state.get("version") != cloudflare.version(),
            "hosted": self.hosted,
            **({"ai": self.ai} if self.ai else {}),
            **{
                k: v
                for k, v in (
                    ("step", self.step),
                    ("number", self.number),
                    ("problem", self.problem),
                    ("needs", self.needs),
                    ("link", self.link),
                    ("options", self.options),
                    ("url", self.state.get("url")),
                    ("email", self.state.get("email")),
                    ("server", self.state.get("name")),
                )
                if v
            },
            **({"code": code, "code_until": self.code_until} if code else {}),
        }

    async def publish(self) -> None:
        if self.hub.session is not None:
            await self.hub.session.emit("team.phone", **self.payload())

    async def command(self, action: str, d: dict) -> None:
        match action:
            case "phone.setup":
                if self.setting is None or self.setting.done():
                    self.setting = asyncio.create_task(
                        self.setup(str(d.get("secret") or ""), str(d.get("email") or ""), str(d.get("account") or ""))
                    )
            case "phone.hosted":  # sign in at Colleo's server
                if self.setting is None or self.setting.done():
                    self.setting = asyncio.create_task(self.join())
            case "phone.cancel":
                if self.setting is not None and self.number:
                    self.setting.cancel()
                    self.now, self.number, self.link, self.step = OFF, "", "", ""
            case "phone.code":
                await self.new_code()
            case "phone.remove":
                await self.send({"t": "remove", "id": str(d.get("id") or "")})
            case "phone.screen":
                self.state["screen"] = d.get("ok") is True
                self.save()
                if not self.state["screen"]:
                    await self.let_go("Turned off on your Mac.")
                    await self.cut()
            case "phone.control":
                self.state["control"] = d.get("ok") is True
                self.save()
                if not self.state["control"]:
                    await self.let_go("Turned off on your Mac.")
            case "phone.hands":  # the app's answer, or it ended there
                if self.answer is not None and not self.answer.done():
                    self.answer.set_result((d.get("ok") is True, str(d.get("text") or "")))
                elif d.get("ok") is not True:
                    await self.let_go(str(d.get("text") or ""), told=True)
                return
            case "phone.film":  # this app has no video now: single pictures instead
                if d.get("ok") is not True:
                    await self.cut(told=True)
                return
            case "phone.off":
                await self.off()
            case "phone.show":
                pass
            case "phone.local":
                return await self.from_local(json.loads(str(d.get("text") or "")))
            case _:
                raise ValueError("unknown phone command")
        await self.publish()

    async def setup(self, token: str, email: str, account: str) -> None:
        self.token = token.strip() or self.token
        was = self.now
        if not self.token:
            self.now, self.needs, self.problem = NEEDS, "token", "Paste the token from Cloudflare first."
            return await self.publish()
        self.now, self.problem, self.needs, self.link, self.options = WORKING, "", "", "", []

        def say(text):
            self.step = text
            self.spawn(self.publish())

        try:
            await cloudflare.deploy(
                self.token, self.state, self.save, say, email=email, account=account, transport=self.transport
            )
        except cloudflare.SetupError as exc:
            self.now, self.problem, self.needs, self.link, self.options = (
                NEEDS,
                str(exc),
                exc.needs or "retry",
                exc.link,
                exc.options,
            )
            if exc.needs == "token":
                self.token = ""
        except Exception as exc:
            self.now, self.problem, self.needs = (
                NEEDS,
                f"The setup stopped: {type(exc).__name__}. Press Try again.",
                "retry",
            )
        else:
            self.now, self.token = ON, ""
            self.start()
            if was != ON and await self.connected():
                await self.new_code()
        self.step = ""
        await self.publish()

    @property
    def hosted(self) -> bool:
        return self.state.get("hosted") is True

    async def join(self) -> None:
        """Use Colleo's own server: the user signs in in the browser, and this
        Mac gets a key that opens nothing but its place there."""
        self.now, self.problem, self.needs, self.options = WORKING, "", "", []
        if not (self.account.token and (d := await self.account.look()) and d.get("server") == "on"):
            self.link, self.number, verifier = self.account.begin()
            self.step = "Continue in your browser"
            await self.publish()
            ok = await self.account.wait(verifier)
            self.link = self.number = self.step = ""
            if not ok or self.account.state.get("server") is not True:
                self.now = OFF
                if ok:
                    await self.account.look()
                    self.start()
                self.problem = (
                    "Nobody signed in. Try again."
                    if not ok
                    else "You are signed in. Choose Colleo AI under Model & Voice. For your phone you also need the server plan."
                    if self.ai
                    else "This account has no server plan. You can add one on your account page."
                )
                await self.publish()
                await self.publish()
                return
        self.state = {
            "url": self.account.url,
            "hosted": True,
            "email": self.account.state.get("email"),
            "screen": False,
            "control": False,
        }
        self.save()
        self.now = ON
        self.start()
        if await self.connected():
            await self.new_code()
        await self.publish()
        await self.publish()

    async def connected(self, seconds=20) -> bool:
        for _ in range(seconds * 10):
            if self.online:
                return True
            await asyncio.sleep(0.1)
        return False

    async def new_code(self) -> None:
        if not self.online:
            self.problem = (
                "This Mac has no connection to your phone server. Check the internet connection and try again."
            )
            return
        self.problem = ""
        self.code, self.code_until = (
            hosted.new_code() if self.hosted else f"{secrets.randbelow(10**6):06d}",
            time.time() + CODE_MINUTES * 60,
        )
        await self.send({"t": "code", "code": self.code, "minutes": CODE_MINUTES})

    async def off(self) -> None:
        """Forget the phones and everything on the server, then hang up. The empty
        server stays in the user's Cloudflare account, behind the sign-in."""
        if self.now == ON and not self.online:
            raise ValueError("connect to the internet first, so that the phones and their data can be removed")
        await self.send({"t": "wipe"})
        if self.ws is not None:
            await self.ws.close()
        await self.stop()
        if self.hosted and not self.account.state.get("ai"):
            await self.account.leave()
        self.now, self.devices, self.code, self.problem = OFF, [], None, ""
        self.state = {}
        self.path.unlink(missing_ok=True)

    # ------------------------------------------------------------ the line
    @property
    def ai(self) -> dict | None:
        """The included AI: how much of this week's part is left, in percent, and when more comes."""
        d = self.account.state.get("purse")
        if not self.account.token or not self.account.state.get("ai") or not isinstance(d, dict):
            return None
        return {"left": int(d.get("left") or 0), "next": (d.get("next") or 0) / 1000}

    async def _count(self) -> None:
        while self.account.token:
            before = self.ai
            await self.account.look()
            if self.ai != before:
                await self.publish()
            await asyncio.sleep(AI_LOOK_S if self.ai else 3600)

    def start(self) -> None:
        if self.account.token and (self.allowance is None or self.allowance.done()):
            self.allowance = asyncio.create_task(self._count())
        if self.now == ON and (self.line is None or self.line.done()):
            self.line = asyncio.create_task(self._run())

    async def stop(self) -> None:
        tasks = [t for t in (self.line, *self.jobs) if t and t is not asyncio.current_task()]
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self.line, self.ws, self.online = None, None, False

    async def close(self) -> None:
        for t in (self.setting, self.redraw, self.allowance):
            if t:
                t.cancel()
        await self.stop()

    @property
    def mine(self) -> dict:
        if self.hosted:
            return {"Authorization": f"Bearer {self.account.token}"}
        return {"CF-Access-Client-Id": self.state["client_id"], "CF-Access-Client-Secret": self.state["client_secret"]}

    @property
    def door(self) -> str:
        return self.state["url"] + ("/api/mac" if self.hosted else "/mac")

    async def _trusted(self) -> bool:
        """Is the phone app that Colleo's server hands out the published one? A
        changed one could show what it opens to somebody else."""
        if not self.hosted or time.time() - self.checked < 6 * 3600:
            return True
        found = await hosted.genuine(self.account)
        if found in ("", "unknown"):  # nothing known to be wrong
            self.checked = time.time() - (0 if not found else 5 * 3600)
            return True
        self.problem = "The phone app on Colleo's server is not the published one, so this Mac sends nothing there. Update Colleo. If this stays, do not use the phone app."
        await self.publish()
        return False

    def _anew(self) -> None:
        self.sent = {}
        self.dirty.set()

    async def _run(self) -> None:
        pause = 1.0
        while True:
            began = time.monotonic()
            if not await self._trusted():
                await asyncio.sleep(900)
                continue
            try:
                async with self.connect(
                    self.door.replace("http", "ws", 1) + "/socket",
                    additional_headers=self.mine,
                    user_agent_header=cloudflare.AGENT,
                    max_size=2 << 20,
                    compression=None,  # pictures and video are compressed, or sealed for the phone
                    ping_interval=25,
                    ping_timeout=20,
                ) as ws:
                    self.seal = hosted.Keys(self.state, self.save) if self.hosted else None
                    ws = hosted.Line(ws, self.seal, self._anew) if self.hosted else ws
                    self.ws, self.sent = ws, {}
                    writer = asyncio.create_task(self._sync())
                    try:
                        async for raw in ws:
                            self._heard(json.loads(raw))
                    finally:
                        writer.cancel()
            except InvalidStatus as exc:
                code = exc.response.status_code
                if self.hosted:
                    self.problem = {
                        401: "Another Mac uses this account now, or you signed out. Turn the phone app off here and sign in again.",
                        402: "Your server plan has ended. Renew it on your account page to connect your phones again.",
                    }.get(code, "")
                    pause = max(pause, 30) if code in (401, 402) else pause
                    await self.publish()
                else:
                    self.problem = (
                        "Cloudflare does not let this Mac in any more. Set the phone up again."
                        if code in (401, 403)
                        else ""
                    )
            except (OSError, ConnectionClosed, TimeoutError, ValueError):
                pass
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                self.problem = f"The line to your phone server broke: {type(exc).__name__}."
            self.ws = None
            await self.let_go()
            await self.cut()
            if self.online:
                self.online = False
                await self.publish()
            pause = 1.0 if time.monotonic() - began > 60 else min(pause * 2, 60)
            await asyncio.sleep(pause * random.uniform(0.7, 1.3))

    async def send(self, message: dict) -> None:
        if self.ws is not None:
            with suppress(ConnectionClosed):
                await self.ws.send(json.dumps(message, ensure_ascii=False))

    def _heard(self, m: dict) -> None:
        match m.get("t"):
            case "hello":
                self.online, self.problem = True, ""
                self.stored = (
                    hosted.Stored(m.get("files") or [], self.seal.hidden) if self.hosted else set(m.get("files") or [])
                )
                self.failed.clear()
                self.devices = m.get("devices") or []
                self.dirty.set()
                self.spawn(self.publish())
            case "devices":
                self.devices = m.get("devices") or []
                if self.hands and not any(d["id"] == self.hands and d["online"] for d in self.devices):
                    self.spawn(self.let_go())
                if self.viewer and not any(d["id"] == self.viewer and d["online"] for d in self.devices):
                    self.spawn(self.cut())
                if m.get("paired"):
                    self.code = None
                self.spawn(self.publish())
            case "code.used":
                self.code, self.problem = None, "Someone typed a wrong code five times, so it is not valid any more."
                self.spawn(self.publish())
            case "nothing":  # a waiting message that was not a phone's: it must not come again
                self.spawn(self.send({"t": "got", "seq": m["seq"]}))
            case "do":
                self.spawn(self._do(m))
            case "frame":
                self.spawn(self._frame(m))
            case "film":
                self.spawn(self._film(m))
            case "hands":
                if self.hands and m.get("device") == self.hands and self.touches.qsize() < HANDS_MAX:
                    self.touches.put_nowait(_well_formed(m.get("e")))

    # ------------------------------------------------------------ the user's own mouse and keyboard, from a phone
    async def take(self, device: str) -> None:
        if device == LOCAL:
            raise Refused("You are at this Mac already.")
        if not self.state.get("screen"):
            raise Refused("Seeing the screen is off. On your Mac, turn it on in Settings, Phone & iPad.")
        if not self.state.get("control"):
            raise Refused("Controlling your Mac is off. On your Mac, turn it on in Settings, Phone & iPad.")
        if self.answer is not None or (self.hands and self.hands != device):
            raise Refused("Another device controls your Mac now.")
        await self.let_go()
        self.answer = asyncio.get_running_loop().create_future()
        try:
            name = next((d["name"] for d in self.devices if d["id"] == device), "Your phone")
            await self.hub.session.emit("phone.hands", on=True, name=str(name))
            async with asyncio.timeout(5):
                ok, why = await self.answer
        except TimeoutError:
            ok, why = False, "Your Mac did not answer."
            await self.hub.session.emit("phone.hands", on=False)
        finally:
            self.answer = None
        if not ok:
            raise Refused(why or "Your Mac did not allow it.")
        self.hands, self.touches = device, asyncio.Queue()
        self.playing = asyncio.create_task(self._play(self.hub.session, self.touches))

    async def _play(self, session, touches) -> None:
        """In order, one after the other. Silence means that the phone is gone."""
        try:
            while True:
                async with asyncio.timeout(HANDS_S):
                    e = await touches.get()
                if e:
                    await session.emit("phone.hands", events=e)
        except TimeoutError:
            await self.let_go("The connection was lost.")

    async def let_go(self, why: str = "", told=False) -> None:
        """`told`: the app ended it and knows."""
        device, self.hands = self.hands, ""
        if not device:
            return
        if self.playing is not asyncio.current_task():
            self.playing.cancel()
        if not told and self.hub.session is not None:
            await self.hub.session.emit("phone.hands", on=False)
        if why:
            await self.send({"t": "hands", "to": device, "on": False, "why": why})

    # ------------------------------------------------------------ this screen as video, for the phone that looks
    async def _film(self, m: dict) -> None:
        """`on` starts it and says every two seconds that somebody still looks."""
        device, session = str(m.get("device") or ""), self.hub.session
        if m.get("on") is False:
            if device == self.viewer:
                await self.cut(told=True)
            return
        if m.get("on") is True and device != self.viewer:
            try:
                self._camera(device, "mac")
                free = not self.viewer  # one film at a time; a second phone gets single pictures
            except Refused:  # the single pictures say why
                free = False
            if not free:
                return await self.send({"t": "film", "to": device, "on": False})
            self.viewer, self.viewed, self.reel = device, time.monotonic(), asyncio.Queue()
            self.rolling = asyncio.create_task(self._roll(device, self.reel))
            await session.screen_ready()  # the video begins from the running screen reader
            return await session.emit("phone.film", on=True, fps=30 if self.hosted else 60)
        if device != self.viewer or session is None:
            return
        self.viewed = time.monotonic()
        try:
            self._camera(device, "mac")
        except Refused:  # turned off, or held for a password: the single pictures say why
            return await self.cut()
        said = {}
        if isinstance(m.get("seen"), int) and not isinstance(m["seen"], bool):
            said["seen"] = m["seen"]
        if m.get("key") is True:
            said["key"] = True
        if said:
            await session.emit("phone.film", **said)

    def filmed(self, session, packet: bytes) -> None:
        """A picture from the app. The app sends no more than the phone keeps up with."""
        if self.viewer and session is self.hub.session and self.reel.qsize() < 60:
            self.reel.put_nowait(packet)

    async def _roll(self, device: str, reel: asyncio.Queue) -> None:
        while time.monotonic() - self.viewed < HANDS_S:
            with suppress(TimeoutError):
                async with asyncio.timeout(1):
                    packet = await reel.get()
                if self.ws is not None:
                    with suppress(ConnectionClosed):
                        await self.ws.send(device.encode()[:8].ljust(8) + packet)
        await self.cut()

    async def cut(self, told=False) -> None:
        """`told`: the app or the phone ended it and knows."""
        device, self.viewer = self.viewer, ""
        if not device:
            return
        if self.rolling is not asyncio.current_task():
            self.rolling.cancel()
        if self.hub.session is not None:
            await self.hub.session.emit("phone.film", on=False)
        await self.send({"t": "film", "to": device, "on": False})

    # ------------------------------------------------------------ the iPad as a second screen (Sidecar)
    async def to_local(self, message: dict) -> None:
        if self.local and self.hub.session is not None:
            await self.hub.session.emit("phone.local", message=message)

    async def from_local(self, m: dict) -> None:
        """What a phone would send to the server, from the control center in the app."""
        match m.get("t"):
            case "open":
                self.local, self.local_sent = True, {}
                docs = self.docs()
                self.local_sent = {k: json.dumps(v, ensure_ascii=False, sort_keys=True) for k, v in docs.items()}
                await self.to_local(
                    {
                        "t": "hello",
                        "id": LOCAL,
                        "mac": True,
                        "docs": docs,
                        "files": self.places,
                        "inbox": str(self.inbox),
                    }
                )
            case "close":
                self.local = False
                self.looks = {k: v for k, v in self.looks.items() if k[0] != LOCAL}
            case "do":
                await self._do({**m, "device": LOCAL})
            case "frame":
                await self._frame({**m, "device": LOCAL})

    async def _sync_local(self) -> None:
        await asyncio.sleep(SETTLE_S)
        docs = self.docs()
        for key, value in docs.items():
            text = json.dumps(value, ensure_ascii=False, sort_keys=True)
            if self.local_sent.get(key) != text:
                self.local_sent[key] = text
                await self.to_local({"t": "put", "key": key, "value": value, "files": self.places})
        for key in [k for k in self.local_sent if k not in docs]:
            del self.local_sent[key]
            await self.to_local({"t": "drop", "key": key})

    @property
    def inbox(self) -> Path:
        """Drawings from the control center, on their way to the board."""
        return self.hub.dir / "sidecar"

    # ------------------------------------------------------------ what the phone sees
    def changed(self) -> None:
        if self.now == ON:
            self.dirty.set()
        if self.local and (self.redraw is None or self.redraw.done()):
            self.redraw = asyncio.create_task(self._sync_local())

    async def _sync(self) -> None:
        while True:
            await self.dirty.wait()
            await asyncio.sleep(SETTLE_S)
            self.dirty.clear()
            missing: list[tuple[str, str]] = []
            docs = self.docs(missing)
            for key, value in docs.items():
                text = json.dumps(value, ensure_ascii=False, sort_keys=True)
                if self.sent.get(key) != text:
                    await self.send({"t": "put", "key": key, "value": value})
                    self.sent[key] = text
            keys, files = (
                sorted(docs),
                sorted({x["file"] for k, v in docs.items() if k.startswith("board:") for x in v if x.get("file")}),
            )
            if self.sent.get("") != (now := json.dumps([keys, files])):
                await self.send({"t": "only", "keys": keys, "files": files})
                self.sent[""] = now
            await self.notify_asks()
            for path, name in missing:
                try:
                    await self.upload(name, path=path)
                except (httpx.HTTPError, OSError):
                    self.failed.add(name)  # tried again on the next connection
                self.dirty.set()

    def docs(self, missing: list | None = None) -> dict:
        hub, s = self.hub, self.hub.session
        everyone = [c.id for c in hub.store.colleagues()]
        projects = [hub.offices[p.id].project if p.id in hub.offices else p for p in hub.store.projects(100)]
        out = {
            "team": {
                "colleagues": [
                    {
                        "id": c.id,
                        "name": c.name,
                        "role": c.role,
                        "color": c.color,
                        "engine": c.engine,
                        "model": c.model,
                        "spare": c.spare,
                        "spare_model": c.spare_model,
                        "screen": c.screen,
                    }
                    for c in hub.store.colleagues()
                ],
                "projects": [
                    {
                        "id": p.id,
                        "title": p.title,
                        "state": p.state,
                        "progress": round(p.progress(), 3),
                        "members": p.members or everyone,
                    }
                    for p in projects
                ],
                "desks": sorted(hub.desks),
                "models": {e: [{"id": k, "title": t} for k, t in v] for e, v in hub._lists().items()},
            },
            "mac": {
                "busy": bool(s and s.turn_busy()),
                "label": self.label,
                "task": next(reversed(self.tasks.values()), ""),
                "log": list(self.log),
                "asks": list(self.asks.values()),
                "plan": self.plan,
            },
        }
        if self.settings:
            out["settings"] = json.loads(tidy(json.dumps(self.settings, ensure_ascii=False)))
        for p in projects[:RECENT] + [p for p in projects[RECENT:] if p.under_way]:
            if p.id in hub.offices and p.open:
                d = hub.offices[p.id].snapshot()
                changes = d.pop("changes")
                for k in ("folder", "at"):
                    d.pop(k)
                d["changes"] = changes and {k: changes[k] for k in ("files", "added", "removed")}
                out[f"project:{p.id}"] = json.loads(tidy(json.dumps(d, ensure_ascii=False)))
            out[f"chat:{p.id}"] = [
                {"id": m.id, "who": m.who, "kind": m.kind, "text": tidy(m.text)[:4000], "at": m.at}
                for m in hub.store.posts(p.id, 100)
            ]
            out[f"board:{p.id}"] = [
                {
                    "id": x.id,
                    "who": x.who,
                    "kind": x.kind,
                    "title": tidy(x.title),
                    "text": tidy(x.text)[:3000],
                    "link": x.link,
                    "at": x.at,
                    "slides": [{"title": tidy(q.get("title") or "")} for q in x.slides],
                    **self._picture(x, missing),
                }
                for x in hub.store.pins(p.id, 60)
            ]
        return out

    def _picture(self, pin, missing) -> dict:
        path = pin.file or next((q["image"] for q in pin.slides if q.get("image")), "")
        kind = Path(path).suffix.lower().lstrip(".")
        try:
            at = os.stat(path) if path and kind in KINDS else None
        except OSError:
            at = None
        if at is None or not 0 < at.st_size <= UPLOAD_MAX:
            return {}
        key = (path, at.st_mtime_ns, at.st_size)
        if key not in self.names:
            self.names[key] = f"{hashlib.sha256(repr(key).encode()).hexdigest()[:32]}.{kind}"
        name = self.names[key]
        self.places[name] = path
        if missing is None or name in self.stored:
            return {"file": name}
        if missing is not None and name not in self.failed:
            missing.append((path, name))
        return {}

    async def upload(self, name: str, *, path: str = "", data: bytes = b"") -> None:
        if path:
            data = await asyncio.to_thread(Path(path).read_bytes)
        async with httpx.AsyncClient(
            timeout=300, transport=self.transport, headers={"User-Agent": cloudflare.AGENT, **self.mine}
        ) as http:
            r = await http.put(
                f"{self.door}/file/{self.seal.hidden('file', name) if self.hosted else name}",
                content=await asyncio.to_thread(hosted.shut_file, self.seal.content[0], name, data)
                if self.hosted
                else data,
            )
            r.raise_for_status()
        self.stored.add(name)

    async def fetch(self, name: str, local=False) -> bytes:
        """A file a phone sent. The server lets only well-formed names through."""
        kind = str(name).rpartition(".")[2]
        if len(str(name)) != 33 + len(kind) or not str(name)[:32].isalnum() or kind not in KINDS | {"pcm"}:
            raise Refused("That file is not one from your phone.")
        if local:
            f = self.inbox / str(name)
            try:
                data = await asyncio.to_thread(f.read_bytes)
            except OSError:
                raise Refused("The drawing did not arrive. Send it again.") from None
            f.unlink(missing_ok=True)
            return data
        out = bytearray()
        async with (
            httpx.AsyncClient(
                timeout=120, transport=self.transport, headers={"User-Agent": cloudflare.AGENT, **self.mine}
            ) as http,
            http.stream("GET", f"{self.door}/file/{self.seal.hidden('file', name) if self.hosted else name}") as r,
        ):
            if r.status_code != 200:
                raise Refused("The file did not arrive. Send it again.")
            async for part in r.aiter_bytes():
                out += part
                if len(out) > PULL_MAX:
                    raise Refused("The file is too large.")
        await self.send({"t": "forget", "file": name})
        if self.hosted:
            try:
                return await asyncio.to_thread(hosted.unshut_file, self.seal.content, name, bytes(out))
            except ValueError:
                raise Refused("The file did not arrive whole. Send it again.") from None
        return bytes(out)

    # ------------------------------------------------------------ what the Mac does, as it is told to the app
    def told_app(self, kind: str, d: dict) -> None:
        """Every event for the app passes here once (Session.emit)."""
        if kind in ("phone.local", "phone.hands", "phone.film"):
            return
        ask = None
        match kind:
            case "computer.label.updated":
                self.label = d["label"]
            case "confirm.request":
                ask = (d["confirm_id"], "confirm", d["summary"], ["Allow", "Don't allow"])
            case "takeover.request":
                # The real pointer is given away at the Mac only; the app holds to that too.
                self.notify(
                    "Your Mac asks",
                    f"It wants to use your mouse and keyboard. Answer on your Mac. {d['reason']}",
                    "mac",
                    tag=d["takeover_id"],
                )
            case "decision.request":
                ask = (d["decision_id"], "decision", d["prompt"], d["options"])
            case "clarify.request":
                # Picking a folder needs the Mac itself.
                ask = None if d.get("folder") else (d["clarify_id"], "clarify", d["prompt"], [])
            case "request.closed":
                self.asks.pop(d["id"], None)
            case "say":
                self._line("colleo", d.get("text") or "")
            case "error":
                self._line("colleo", d.get("message") or "")
            case "plan.updated":
                self.plan = (
                    json.loads(tidy(json.dumps(d, ensure_ascii=False)))
                    if d["state"] not in ("done", "stopped")
                    else None
                )
            case "task.updated" if d.get("origin") == "user":
                self._task(d)
            case "team.news" if d["kind"] != "ask":
                o = self.hub.offices.get(d["project"])
                self.notify(
                    self.hub_name(d["who"]) + (f", {o.project.title}" if o else ""),
                    d["text"],
                    f"{d['project']}/chat",
                    tag=f"news-{d['project']}-{d['who']}",
                )
        if ask:
            key, how, prompt, options = ask
            self.asks[key] = {
                "id": key,
                "kind": how,
                "prompt": tidy(prompt),
                "options": [tidy(o) for o in options],
                "free": how == "clarify",
            }
        if kind not in ("team.phone", "computer.safety.started", "computer.safety.finished", "computer.commands"):
            self.changed()

    def hub_name(self, who: str) -> str:
        c = self.hub.store.colleague(who)
        return c.name if c else "Colleo"

    def _line(self, who: str, text: str) -> None:
        if text := tidy(text).strip():
            self.log.append({"who": who, "text": text[:2000], "at": time.time()})

    def _task(self, d) -> None:
        key = d["task_id"]
        if key not in self.tasks:
            self.tasks[key] = tidy(d["title"])[:200]
            if d["state"] not in ("done", "stopped") and not any(
                x["who"] == "you" and x["text"] == self.tasks[key] for x in list(self.log)[-3:]
            ):
                self._line("you", d["title"])
        elif d["state"] == "done" and d["task_id"] not in self.told:
            self.told.add(key)
            self._line("colleo", "Done.")
            self.notify("Your Mac is done", self.tasks[key], "mac", tag="mac-done")

    def notify(self, title: str, body: str, open: str, tag: str, ask: dict | None = None) -> None:
        body = tidy(body)
        if self.now != ON:
            return
        self.spawn(
            self.send(
                {
                    "t": "notify",
                    "title": tidy(title)[:80],
                    "body": body[:300],
                    "open": open,
                    "tag": tag,
                    "urgent": ask is not None,
                    **({"ask": ask} if ask else {}),
                }
            )
        )

    async def notify_asks(self) -> None:
        for a in list(self.asks.values()):
            if a["id"] not in self.told:
                self.told.add(a["id"])
                self.notify(
                    "Your Mac asks",
                    a["prompt"],
                    "mac",
                    a["id"],
                    {"options": a["options"], "cmd": {"action": "answer", "id": a["id"], "kind": a["kind"]}},
                )
        for o in self.hub.offices.values():
            for a in list(o.asks.values()):
                if a.id not in self.told:
                    self.told.add(a.id)
                    self.notify(
                        f"{self.hub_name(a.who)} asks",
                        a.prompt,
                        f"{o.project.id}/plan",
                        a.id,
                        {"options": [tidy(x) for x in a.options], "cmd": {"action": "decide", "id": a.id}},
                    )

    # ------------------------------------------------------------ what a phone may ask for
    async def _do(self, m: dict) -> None:
        key, device = str(m.get("id") or ""), str(m.get("device") or "")
        if m.get("seq") is not None:
            await self.send({"t": "got", "seq": m["seq"]})
        if (device, key) in self.done:
            return
        self.done.append((device, key))
        try:
            d = m["cmd"]
            r = await self.act({k: v for k, v in d.items() if isinstance(v, (str, int, bool))}, device) or {}
        except Refused as exc:
            r = {"error": str(exc)}
        except (TeamError, CopyError, LockUnavailable, ValueError) as exc:
            r = {"error": tidy(exc)[:300] or "That did not work on your Mac."}
        except Exception:
            r = {"error": "That did not work on your Mac."}
        answer = {"t": "reply", "to": device, "id": key, "ok": "error" not in r, **r}
        await (self.to_local(answer) if device == LOCAL else self.send(answer))
        self.changed()

    async def act(self, d: dict, device: str) -> dict | None:
        hub, s = self.hub, self.hub.session
        if s is None:
            raise Refused("Colleo is not open on your Mac.")
        action, text, project = d.get("action"), str(d.get("text") or "").strip()[:4000], str(d.get("project") or "")
        if project and hub.store.project(project) is None:
            raise Refused("That project is gone.")
        needs = {
            "say",
            "work",
            "board.add",
            "board.remove",
            "pause",
            "resume",
            "stop",
            "merge",
            "project.save",
            "project.remove",
            "problem.close",
        }
        members = [x for x in str(d.get("members") or "").split(",") if x]
        if action in needs and not project:
            raise Refused("Choose a project first.")
        match action:
            case "control.start":
                await self.take(device)
            case "control.stop":
                if self.hands == device:
                    await self.let_go()
            case "say":
                await hub.command({"action": "say", "project": project, "text": text})
            case "work":
                await hub.command({"action": "project.work", "project": project, "text": text})
            case "pause" | "resume" | "stop" | "merge":
                # A phone asks its user before it sends this.
                await hub.command({"action": action, "project": project, "ok": True})
            case "decide":
                if not any(str(d.get("id")) in o.asks for o in hub.offices.values()):
                    raise Refused("That was already answered.")
                await hub.command({"action": "decide", "id": d["id"], "text": text})
            case "board.add":
                await self._pin(d, text, project, device)
            case "project.new":
                return {"project": await self._new_project(d, text, members)}
            case "project.save":
                await hub.command(
                    {"action": action, "project": project, "text": str(d.get("title") or ""), "to": members}
                )
            case "project.remove" | "board.remove" | "problem.close":
                await hub.command({"action": action, "project": project, "id": d.get("id")})
            case "colleague.save":
                old = hub.store.colleague(d.get("id"))
                if d.get("id") and old is None:
                    raise Refused("That colleague is gone.")
                if d.get("screen") == "allow" and (old is None or old.screen != "allow"):
                    raise Refused(
                        "Letting a colleague use the whole screen without asking is only possible on your Mac."
                    )
                keep = ("id", "name", "role", "engine", "color", "screen")
                value = {k: d[k] for k in keep if d.get(k)}
                for k in ("model", "spare", "spare_model"):  # "" is a choice too
                    if isinstance(d.get(k), str):
                        value[k] = d[k]
                await hub.command({"action": action, "colleague": value})
            case "colleague.remove":
                await hub.command({"action": action, "id": d.get("id")})
            case "settings.set":
                await self._set(d)
            case "answer":
                self._answer(d, text)
            case "plan":
                if s.work is None or s.work.state != "review" or s.work.rev != d.get("rev"):
                    raise Refused("The plan has changed. Look at it again.")
                await s.plan_reply(
                    {"plan_id": s.work.id, "action": "start" if d.get("go") is True else "cancel", "rev": s.work.rev}
                )
            case "walkie":
                words = await self._words(d)
                await hub.view_quietly(project) if project else None
                self.spawn(
                    hub.walkie(
                        words,
                        hub.offices.get(project),
                        lambda who, reply: self.send(
                            {"t": "voice", "to": device, "who": who, "text": tidy(reply)[:1000]}
                        ),
                    )
                )
            case "ask":
                words = await self._words(d) if d.get("file") else text
                if not words:
                    raise Refused("Say what your Mac should do.")
                self._line("you", words)
                s._spawn(s.words_or_error(words, spoken=bool(d.get("file"))))
            case "halt":
                await s.stop()
            case _:
                raise Refused("That is not something the Mac can do.")

    async def _new_project(self, d, work: str, members: list[str]) -> str:
        """A phone cannot look through folders: a project gets a new one in
        ~/Colleo, or shares the folder of a project the phone names."""
        hub = self.hub
        title = " ".join(str(d.get("title") or "").split())[:90]
        if not title:
            raise Refused("Give the project a name.")
        if not any(hub.store.colleague(k) for k in members):
            raise Refused("Choose at least one colleague.")
        made = None
        if d.get("where"):
            like = hub.store.project(str(d["where"]))
            if like is None:
                raise Refused("That project is gone.")
            folder = like.folder
        else:
            name = re.sub(r"[/:\\\x00-\x1f]+", " ", title).strip(" .")[:60] or "Project"
            home = Path.home() / "Colleo"
            made = next(f for i in range(1, 1000) if not (f := home / (name if i == 1 else f"{name} {i}")).exists())
            made.mkdir(parents=True)
            folder = str(made)
        try:
            o = await hub.new_project(title, folder, members)
        except Exception:
            if made is not None:
                with suppress(OSError):
                    made.rmdir()  # only while it is still empty
            raise
        await hub.publish()
        if work:
            await hub.plan(o.project, work)
        return o.project.id

    async def _set(self, d) -> None:
        item = next((x for x in self.settings if x.get("key") == d.get("key")), None)
        if item is None:
            raise Refused("This can only be changed on your Mac.")
        value = d.get("value")
        fits = isinstance(value, bool) if item["kind"] == "switch" else value in [o["value"] for o in item["options"]]
        if not fits:
            raise Refused("That is not one of the choices.")
        if item.get("restarts") and self.hub.session.turn_busy():
            raise Refused("Your Mac is working. Change this when it is done, or stop it first.")
        await self.hub.session.emit("settings.set", key=item["key"], value=value)

    async def _words(self, d) -> str:
        pcm = await self.fetch(d.get("file") or "")
        try:
            words = clean_transcript(await self.hub.session.transcribe(pcm, apple=True)).strip()
        except Exception:
            raise Refused(
                "Your Mac could not turn that into text. Type it, or set up speech in Colleo's settings."
            ) from None
        if not words:
            raise Refused("Nothing was heard. Hold the button while you speak.")
        return words

    async def _pin(self, d, text, project, device) -> None:
        add = {
            "action": "board.add",
            "project": project,
            "text": text,
            "title": str(d.get("title") or ""),
            "link": str(d.get("link") or ""),
        }
        if not d.get("file"):
            return await self.hub.command(add)
        data = await self.fetch(d["file"], device == LOCAL)
        with tempfile.TemporaryDirectory() as tmp:
            f = Path(tmp) / f"phone.{str(d['file']).rpartition('.')[2]}"
            f.write_bytes(data)
            await self.hub.command({**add, "file": str(f)})

    def _answer(self, d, text) -> None:
        s, a = self.hub.session, self.asks.get(str(d.get("id")))
        if a is None or a["id"] not in s.pending:
            raise Refused("That was already answered.")
        i = d.get("choice")
        if a["kind"] == "clarify":
            if not text:
                raise Refused("Write an answer first.")
            return s.resolve(a["id"], text)
        if isinstance(i, bool) or not isinstance(i, int) or not 0 <= i < len(a["options"]):
            raise Refused("Choose one of the answers.")
        s.resolve(a["id"], (i + 1, a["options"][i]) if a["kind"] == "decision" else i == 0)

    # ------------------------------------------------------------ live pictures
    def _camera(self, device: str, who: str):
        """The session whose screen or app window is meant."""
        if who == "mac":
            if device != LOCAL and not self.state.get("screen"):
                raise Refused("Seeing the screen is off. On your Mac, turn it on in Settings, Phone & iPad.")
            s = self.hub.session
        else:
            s = self.hub.desks.get(who)
        if s is None:
            raise Refused(f"{self.hub_name(who)} is not using an app now.")
        if s.frames_held is not None:
            raise Refused("There is no live picture at the moment.")
        s.need_screen()
        return s

    async def _frame(self, m: dict) -> None:
        """One picture for one request: a slow connection asks less often, and
        nothing is sent to a phone that stopped looking."""
        device, who, n = str(m.get("device") or ""), str(m.get("who") or ""), int(m.get("n") or 0)
        edge = max((e for e in EDGES if e <= int(m.get("edge") or 0)), default=EDGES[0])
        try:
            s = self._camera(device, who)
            if n == 0:
                self.looks.pop((device, who), None)  # just opened: the picture as it is
            began = time.monotonic()
            end = began + FRAME_S
            while (f := s.ring.newest()) is None or f.seq == self.looks.get((device, who)):
                if time.monotonic() > end:
                    break
                await asyncio.sleep(0.015 if device == self.hands else 0.05)
            new = f is not None and f.seq != self.looks.get((device, who))
            if new:
                self.looks[device, who] = f.seq  # before the work: another request may wait for the next one
            jpeg = await asyncio.to_thread(_smaller, f.jpeg, edge) if new else b""
            error, waited = "", round((time.monotonic() - began) * 1000)
        except Refused as exc:
            jpeg, error, waited = b"", str(exc), 0
        head = json.dumps({"who": who, "n": n, "waited": waited, **({"error": error} if error else {})}).encode()
        if device == LOCAL:
            return await self.to_local(
                {
                    "t": "frame",
                    "who": who,
                    "n": n,
                    "waited": waited,
                    "error": error,
                    "jpeg": base64.b64encode(jpeg).decode(),
                }
            )
        if self.ws is not None:
            with suppress(ConnectionClosed):
                await self.ws.send(device.encode()[:8].ljust(8) + struct.pack(">H", len(head)) + head + jpeg)


def _well_formed(events) -> list:
    """Short lists that begin with a word, of words and plain numbers. The app looks at the rest."""
    fine = lambda x: (  # noqa: E731
        isinstance(x, str) or (isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x))
    )  # noqa: E731
    return (
        [
            e
            for e in events[:HANDS_MAX]
            if isinstance(e, list) and 2 <= len(e) <= 5 and isinstance(e[0], str) and all(map(fine, e))
        ]
        if isinstance(events, list)
        else []
    )


def _smaller(jpeg: bytes, edge: int) -> bytes:
    with Image.open(BytesIO(jpeg)) as im:
        im.thumbnail((edge, edge))
        out = BytesIO()
        im.convert("RGB").save(out, "JPEG", quality=62)
    return out.getvalue()
