"""Colleo's own browser: started without a window, shown when the user wants.

The app's setup command and the brain are two processes, so what runs is kept
in a small file, and starting and stopping happen under one lock.
"""

from __future__ import annotations

import asyncio
import json
import os
import signal
import socket
import subprocess
import time
import urllib.request
import uuid
from contextlib import contextmanager, suppress
from pathlib import Path

from . import WEBKIT, core, home, port, save_settings, settings
from .install import ENGINE, program, webkit_program

try:
    import fcntl
except ImportError:  # Windows: the plugin is not offered there yet, but the brain loads this file
    fcntl = None

HIDDEN, SHOWN, SIGN_IN = "hidden", "shown", "sign-in"
START_S = 20


class EngineBusy(RuntimeError):
    pass


class Engine:
    def __init__(self, root: Path | None = None):
        self.root = root or home()

    @property
    def core(self) -> str:
        return core(self.root)

    def used(self) -> bool:
        """Whether this engine can hold sign-ins at all."""
        if self.core == WEBKIT:
            return bool(settings(self.root).get("store"))
        return (self.root / "profile").is_dir()

    # ------------------------------------------------------------ what runs
    def _state(self) -> dict:
        try:
            value = json.loads((self.root / "running.json").read_text(encoding="utf-8"))
            return value if isinstance(value, dict) else {}
        except (OSError, ValueError):
            return {}

    def running(self) -> dict | None:
        """{"pid", "how"} of the browser when it is alive and really ours."""
        s = self._state()
        pid = s.get("pid")
        if not isinstance(pid, int):
            return None
        out = subprocess.run(["/bin/ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout
        ours = str(self.root) + ("/profile" if s.get("core") != WEBKIT else " ")
        return s if ours in out else None

    @contextmanager
    def _lock(self):
        self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (self.root / "engine.lock").open("w") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            yield

    def address(self) -> str | None:
        """The browser's own socket when it answers, else None."""
        if self.core == WEBKIT:
            path = str(self.root / "webkit.sock")
            try:
                with socket.socket(socket.AF_UNIX) as s:
                    s.connect(path)
                return path
            except OSError:
                return None
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port(self.root)}/json/version", timeout=1) as r:
                return json.loads(r.read())["webSocketDebuggerUrl"]
        except (OSError, ValueError, KeyError):
            return None

    def _holds_port(self, pid: int) -> bool:
        """Another program could sit on that port and play the browser."""
        p = f"-iTCP:{port(self.root)}"
        out = subprocess.run(
            ["/usr/sbin/lsof", "-nP", "-a", "-p", str(pid), p, "-sTCP:LISTEN", "-t"], capture_output=True
        )
        return out.stdout.strip() == str(pid).encode()

    # --------------------------------------------------------- start and stop
    def _start(self, how: str, urls: list[str]) -> None:
        if self.core == WEBKIT:
            return self._run(how, self._webkit(how, urls), {}, lambda _: self.address() is not None)
        exe, p = program(ENGINE, self.root), port(self.root)
        if exe is None or not exe.is_file() or p is None:
            raise EngineBusy("Colleo's browser is not installed.")
        profile = self.root / "profile"
        profile.mkdir(mode=0o700, exist_ok=True)
        argv = [
            str(exe),
            f"--user-data-dir={profile}",
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-sync",
            # No "find devices on your network" question; and a page that was
            # left gives its memory back (see saver.py).
            "--disable-features=MediaRouter,BackForwardCache",
            # Ardia's own choice: scripts tidy their memory soon after a page is quiet.
            "--js-flags=--no-memory-reducer-limit-based --gc-memory-reducer-start-delay-ms=4000 --memory-reducer-delay-ms=4000",
            # Its own key store: the system's is shared with a Chromium the
            # user may have. The folder is private and closed to every helper.
            "--use-mock-keychain",
            "--window-size=1280,900",
        ]
        if how != SIGN_IN:  # nobody can steer it while the user types a password
            argv.append(f"--remote-debugging-port={p}")
        if how == HIDDEN:
            argv += ["--headless=new", "--mute-audio"]
        ready = lambda pid: self.address() and self._holds_port(pid)  # noqa: E731
        self._run(how, [*argv, *(urls or ["about:blank"])], {}, ready)
        if how != SIGN_IN:
            self._session(put=True)

    def _webkit(self, how: str, urls: list[str]) -> list[str]:
        exe = webkit_program()
        if exe is None:
            raise EngineBusy("Colleo's WebKit browser is not part of this Colleo.")
        store = settings(self.root).get("store")
        if not store:
            store = str(uuid.uuid4()).upper()
            save_settings(self.root, store=store)
        (self.root / "webkit.sock").unlink(missing_ok=True)
        return [str(exe), "--folder", str(self.root), "--store", store, "--how", how, *urls]

    def forget_webkit(self) -> None:
        """WebKit keeps its files in the user's Library, under a number."""
        store, exe = settings(self.root).get("store"), webkit_program()
        if store and exe:
            subprocess.run(
                [str(exe), "--forget", "--store", store], stdin=subprocess.DEVNULL, capture_output=True, timeout=30
            )
        for name in ("webkit-session.json", "origins.json"):
            (self.root / name).unlink(missing_ok=True)
        if store:
            save_settings(self.root, store=None)

    def _session(self, put: bool) -> None:
        """Chromium drops sign-ins "until the browser closes" when it closes.
        It closes often here, to save memory, so they are put back."""
        from . import bridge

        file = self.root / bridge.SESSION

        async def go():
            async with bridge.Protocol(self) as p:
                if put:
                    await bridge._chromium_put(p, json.loads(file.read_text(encoding="utf-8")))
                    return
                left = [c for c in await bridge._chromium_cookies(p) if "expires" not in c]
                file.unlink(missing_ok=True)
                if left:
                    file.touch(mode=0o600)
                    file.write_text(json.dumps(left), encoding="utf-8")

        if put and not file.is_file():
            return
        with suppress(OSError, ValueError, KeyError, TimeoutError):  # never a reason not to start or stop
            asyncio.run(go())

    def _run(self, how: str, argv: list[str], more: dict, ready) -> None:
        env = {
            k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "PATH", "DISPLAY")
        } | more
        with (self.root / "engine.log").open("w") as log:
            proc = subprocess.Popen(
                argv,
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=log,
                env=env,
                start_new_session=True,
            )
        (self.root / "running.json").write_text(
            json.dumps({"pid": proc.pid, "how": how, "core": self.core}), encoding="utf-8"
        )
        end = time.monotonic() + START_S
        while how != SIGN_IN and not ready(proc.pid):
            if proc.poll() is not None or time.monotonic() > end:
                self._stop()
                raise EngineBusy("Colleo's browser did not start. Remove and install it again in Settings.")
            time.sleep(0.1)

    def _stop(self) -> None:
        s = self.running()
        if s is not None:
            pid = s["pid"]
            if s.get("how") != SIGN_IN and s.get("core") != WEBKIT and self.core != WEBKIT:
                self._session(put=False)
            for sig, wait in ((signal.SIGTERM, 6), (signal.SIGKILL, 2)):  # the first one saves the sign-ins
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    break
                end = time.monotonic() + wait
                while time.monotonic() < end and self.running() is not None:
                    try:
                        os.waitpid(pid, os.WNOHANG)
                    except ChildProcessError:
                        pass
                    time.sleep(0.05)
                if self.running() is None:
                    break
        (self.root / "running.json").unlink(missing_ok=True)

    def ensure_now(self) -> int | None:
        """The port of a browser that answers, started when needed (WebKit has none)."""
        with self._lock():
            s = self.running()
            if s and s.get("how") == SIGN_IN:
                raise EngineBusy(
                    "The user is signing in to websites in this browser now. Go on without it, or try later."
                )
            if not s or s.get("core", self.core) != self.core or not self.address():
                self._stop()
                self._start(HIDDEN, [])
            return port(self.root)

    def open_now(self, how: str, urls: list[str] | None = None) -> None:
        """The browser again, in another way (a window, or a sign-in window)."""
        with self._lock():
            self._stop()
            self._start(how, urls or [])

    def stop_now(self) -> None:
        with self._lock():
            self._stop()

    def close_hidden(self) -> None:
        """Colleo ends, or starts after a crash: no browser stays behind that
        nobody sees. A window the user has open is theirs to close."""
        if (self.running() or {}).get("how") == HIDDEN:
            self.stop_now()

    async def ensure(self) -> int:
        return await asyncio.to_thread(self.ensure_now)

    async def stop(self) -> None:
        await asyncio.to_thread(self.stop_now)

    async def ask(self, limit: float = 60, **request) -> dict:
        """One request to the WebKit browser, and its answer."""
        reader, writer = await asyncio.open_unix_connection(str(self.root / "webkit.sock"), limit=1 << 27)
        try:
            writer.write(json.dumps(request).encode() + b"\n")
            async with asyncio.timeout(limit):
                await writer.drain()
                line = await reader.readline()
        finally:
            writer.close()
        reply = json.loads(line or b"{}")
        if not reply.get("success"):
            raise EngineBusy(str(reply.get("error") or "Colleo's browser gave no answer."))
        return reply
