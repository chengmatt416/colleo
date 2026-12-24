"""When the app reads the screen.

Reading the screen costs battery, so a client that can rest (`screen.rest`)
does it only while a picture is needed: during a task, while a live model
watches, while a phone looks, and for a moment afterwards. `need_screen()` says
that one is needed now; `screen_ready()` also waits for the first new one.
Pictures from before a rest are dropped: nothing is ever planned on them."""

import asyncio
import time
from contextlib import suppress

from .voice import HandsFree

REST_S = 8.0  # the last need was this long ago: the app stops reading the screen
SLOW_S = 10.0  # AGY or Claude Code works without looking for this long: one picture a second
FIRST_S = 5.0  # the longest wait for the first picture after a rest


class ScreenRest:
    def init_screen(self):
        self.screen_on = True  # the app begins with the screen on
        self.screen_needed = time.monotonic()
        self._screen_said = (True, None)
        self._screen_watch = None
        self._screen_word = None  # its own task: Stop cancels the session's other ones
        self.ring.on_need = self.need_screen

    @property
    def can_rest(self):
        return "screen.rest" in self.capabilities

    def screen_in_use(self):
        if self.turn_busy() or (self.live is not None and not isinstance(self.live, HandsFree)):
            return True
        phone = self.team_hub.phone if self.team_hub is not None and self.team_hub.session is self else None
        return phone is not None and bool(phone.viewer or phone.hands)

    def need_screen(self):
        self.screen_needed = time.monotonic()
        if not self.can_rest:
            return
        self.screen_on = True
        if self._screen_said != (True, None):
            self._screen_word = asyncio.create_task(self._say_screen())
        if self._screen_watch is None or self._screen_watch.done():
            self._screen_watch = asyncio.create_task(self._watch_screen())

    async def screen_ready(self):
        """A picture from after the last rest is there, or none came in time."""
        self.need_screen()
        if self.can_rest and self.ring.newest() is None and self.frames_held is None:
            await self.ring.wait_first(FIRST_S)

    async def _say_screen(self):
        """Tell the app what holds now, once: changes since the call count."""
        quiet = time.monotonic() - self.screen_needed >= SLOW_S
        slow = self.screen_on and quiet and self._chores is not None and self._chores.busy.locked()
        now = (self.screen_on, 1 if slow else None)
        if now == self._screen_said:
            return
        self._screen_said = now
        with suppress(Exception):  # the app is gone: the session ends by itself
            await self.emit("screen.need", on=now[0], **({"fps": now[1]} if now[1] else {}))

    async def _watch_screen(self):
        while True:
            await asyncio.sleep(1)
            if time.monotonic() - self.screen_needed < REST_S:
                continue
            if self.screen_in_use():
                await self._say_screen()
                continue
            self.screen_on = False
            self.ring.clear()
            return await self._say_screen()

    def stop_screen_watch(self):
        if self._screen_watch is not None:
            self._screen_watch.cancel()
