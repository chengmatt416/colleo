"""Download, check and remove the two parts of the browser plugin."""

from __future__ import annotations

import hashlib
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
from collections.abc import Callable
from pathlib import Path

from . import OWN, home, save_settings, settings

KIT, ENGINE = "kit", "engine"
FREE_MB = 900  # both parts unpacked, and the downloads while they unpack


class InstallError(RuntimeError):
    pass


def machine() -> str:
    system = {"darwin": "mac", "linux": "linux"}.get(sys.platform, sys.platform)
    return f"{system}-{'arm64' if platform.machine().lower() in ('arm64', 'aarch64') else 'x64'}"


def pins() -> dict:
    return json.loads(Path(__file__).with_name("pins.json").read_text(encoding="utf-8"))


def pin(part: str) -> dict | None:
    return pins()[part]["files"].get(machine())


def supported() -> bool:
    return pin(KIT) is not None and pin(ENGINE) is not None


def folder(part: str, root: Path | None = None) -> Path:
    """The version is in the name: an update is a new folder, never a mix."""
    return (root or home()) / f"{part}-{pins()[part]['version']}"


def program(part: str, root: Path | None = None) -> Path | None:
    p = pin(part)
    return folder(part, root) / p["program"] if p else None


def webkit_program() -> Path | None:
    """Colleo's WebKit browser. It comes with the app, which says where."""
    if sys.platform != "darwin":
        return None
    p = Path(os.environ.get("COLLEO_WEBKIT") or "/nonexistent")
    return p if p.is_file() and os.access(p, os.X_OK) else None


def ready(kit_only: bool = False, root: Path | None = None) -> bool:
    parts = (KIT,) if kit_only else (KIT, ENGINE)
    return all((p := program(x, root)) is not None and p.is_file() for x in parts)


def outdated(root: Path | None = None) -> bool:
    """An older version is there, the one this Colleo wants is not."""
    root = root or home()
    return not ready(root=root) and any(root.glob(f"{ENGINE}-*"))


def _fetch(url: str, sha256: str, to: Path, step: Callable[[int], None]) -> None:
    import httpx

    digest = hashlib.sha256()
    try:
        with httpx.stream("GET", url, follow_redirects=True, timeout=httpx.Timeout(30, connect=15)) as r:
            r.raise_for_status()
            with to.open("wb") as f:
                for block in r.iter_bytes(1 << 18):
                    f.write(block)
                    digest.update(block)
                    step(len(block))
    except httpx.HTTPError as exc:
        raise InstallError(f"The download stopped ({type(exc).__name__}). Try again.") from exc
    if digest.hexdigest() != sha256:
        raise InstallError("The download is damaged or was changed. Nothing was installed.")


def _unpack(file: Path, to: Path) -> None:
    to.mkdir()
    if file.suffix == ".zip":
        # The app holds links, which Python's zipfile writes out as files.
        tool = ["/usr/bin/ditto", "-x", "-k", str(file), str(to)]
        if sys.platform != "darwin":
            tool = ["unzip", "-q", str(file), "-d", str(to)]
        if subprocess.run(tool, stdin=subprocess.DEVNULL, capture_output=True).returncode != 0:
            raise InstallError("The browser could not be unpacked. Is the disk full?")
    else:
        with tarfile.open(file) as t:
            t.extractall(to, filter="data")


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def install(progress: Callable[[float], None] = lambda _: None, kit_only: bool = False, root: Path | None = None):
    """Both parts, or only the framework for a user who picks their own Ardia."""
    root = root or home()
    if pin(KIT) is None or (pin(ENGINE) is None and not kit_only):
        raise InstallError("The browser is not available for this computer yet.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    root.chmod(0o700)
    todo = [p for p in ((KIT,) if kit_only else (KIT, ENGINE)) if not program(p, root).is_file()]
    if todo and shutil.disk_usage(root).free < FREE_MB << 20:
        raise InstallError(f"The browser needs {FREE_MB} MB of free disk space.")
    total, got = sum(pin(p)["size"] for p in todo) or 1, 0

    def step(n: int) -> None:
        nonlocal got
        got += n
        progress(min(0.97, got / total * 0.97))

    for part in todo:
        p = pin(part)
        with tempfile.TemporaryDirectory(prefix=".part-", dir=root) as tmp:
            file = Path(tmp) / ("x.zip" if p["url"].endswith(".zip") else "x.tar.gz")
            local = os.environ.get(f"COLLEO_BROWSER_{part.upper()}")  # a file built here; the checksum still counts
            if local:
                shutil.copyfile(local, file)
                if hashlib.sha256(file.read_bytes()).hexdigest() != p["sha256"]:
                    raise InstallError(f"{local} is not the {part} this Colleo expects.")
                step(p["size"])
            else:
                _fetch(p["url"], p["sha256"], file, step)
            _unpack(file, Path(tmp) / "out")
            if not (Path(tmp) / "out" / p["program"]).is_file():
                raise InstallError("The download does not hold the browser.")
            shutil.rmtree(folder(part, root), ignore_errors=True)
            os.replace(Path(tmp) / "out", folder(part, root))
    for part in (KIT, ENGINE):  # the versions before this one
        for old in root.glob(f"{part}-*"):
            if old != folder(part, root):
                shutil.rmtree(old, ignore_errors=True)
    if not settings(root).get("port"):
        save_settings(root, port=_free_port())
    if "use" not in settings(root) and not kit_only:
        save_settings(root, use=OWN)
    progress(1.0)


def remove(root: Path | None = None) -> None:
    """Everything, the sign-ins included."""
    from .engine import Engine

    root = root or home()
    Engine(root).stop_now()
    Engine(root).forget_webkit()
    shutil.rmtree(root, ignore_errors=True)
    if root.exists():
        raise InstallError("Some files of the browser could not be removed.")
