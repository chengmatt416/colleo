"""The app reads the screen only while a picture is needed (server/screen.py)."""

import asyncio
import json
from io import BytesIO

from PIL import Image

from colleo.config import load_config
from colleo.server import screen
from colleo.server.session import HEADER, Session


class Wire:
    def __init__(self):
        self.sent = []

    async def send(self, message):
        if isinstance(message, str):
            e = json.loads(message)
            if e["type"] == "screen.need":
                self.sent.append(e["data"])


def picture(shade):
    b = BytesIO()
    Image.new("RGB", (64, 48), (shade, shade, shade)).save(b, "JPEG")
    return b.getvalue()


def frame(s, seq, shade=10):
    s.media(HEADER.pack(1, 1.0 + seq, seq) + picture(shade))


def in_a_session(test):
    def run(monkeypatch):
        async def go():
            real = asyncio.sleep
            monkeypatch.setattr(screen, "REST_S", 0.2)
            monkeypatch.setattr(screen.asyncio, "sleep", lambda t: real(min(t, 0.05)))
            s = Session(load_config(), ws=Wire())
            s.capabilities = {"screen.rest"}
            try:
                await test(s, monkeypatch)
            finally:
                s.stop_screen_watch()

        asyncio.run(go())

    run.__name__ = test.__name__
    return run


async def until(test, limit=3):
    async with asyncio.timeout(limit):
        while not test():
            await asyncio.sleep(0.02)


@in_a_session
async def test_rests_when_nothing_needs_it_and_forgets_the_old_picture(s, monkeypatch):
    frame(s, 1)
    s.need_screen()
    await until(lambda: s.ws.sent == [{"on": False}])
    assert s.ring.newest() is None
    frame(s, 2)  # was on its way when the app was told
    assert s.ring.newest() is None


@in_a_session
async def test_a_step_wakes_it_and_waits_for_a_new_picture(s, monkeypatch):
    frame(s, 1)
    s.need_screen()
    await until(lambda: s.ws.sent)
    step = asyncio.create_task(s.fresh())
    await until(lambda: s.ws.sent[-1] == {"on": True})
    assert not step.done()
    frame(s, 2, 90)
    await asyncio.wait_for(step, 2)
    assert s.ring.newest().seq == 2


@in_a_session
async def test_stays_on_during_a_task(s, monkeypatch):
    s.job = asyncio.create_task(asyncio.Event().wait())
    s.need_screen()
    for _ in range(12):
        await asyncio.sleep(0.05)
    assert s.ws.sent == [] and s.screen_on
    s.job.cancel()
    await until(lambda: s.ws.sent == [{"on": False}])


@in_a_session
async def test_one_picture_a_second_while_a_helper_works_without_looking(s, monkeypatch):
    monkeypatch.setattr(screen, "SLOW_S", 0.3)
    s.job = asyncio.create_task(asyncio.Event().wait())
    s.need_screen()
    async with s.chores.busy:
        await until(lambda: s.ws.sent == [{"on": True, "fps": 1}])
        s.need_screen()  # it looks again
        await until(lambda: s.ws.sent[-1] == {"on": True})
    s.job.cancel()


@in_a_session
async def test_stop_does_not_swallow_the_wake_word(s, monkeypatch):
    s.need_screen()
    await until(lambda: s.ws.sent == [{"on": False}])
    s.need_screen()
    for t in list(s._answers):
        t.cancel()
    await until(lambda: s.ws.sent[-1] == {"on": True})


@in_a_session
async def test_an_older_app_is_never_told(s, monkeypatch):
    s.capabilities = set()
    frame(s, 1)
    s.need_screen()
    for _ in range(8):
        await asyncio.sleep(0.05)
    assert s.ws.sent == [] and s.ring.newest() is not None
