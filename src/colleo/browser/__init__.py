"""The browser plugin: optional, installed by the user, driven in the background.

Two parts are downloaded to ~/.colleo/browser when the user installs it: a
plain Chromium, and Colleo's build of Ardia's agent control framework
(Apache-2.0, see browser/NOTICE in the repository). They are separate programs
that Colleo starts; no code of theirs is part of Colleo. Instead of Colleo's
own browser the user can pick the Ardia they already have.

Colleo's own browser has two engines, like Ardia: Chromium as described above,
and the WebKit that is already in macOS, run by a small program inside
Colleo.app (app/Sources/colleo-webkit). The user picks one; bridge.py carries
the sign-ins over.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

OWN, ARDIA, OFF = "own", "ardia", "off"
CHROMIUM, WEBKIT = "chromium", "webkit"


def home() -> Path:
    return Path(os.environ.get("COLLEO_BROWSER_HOME") or Path.home() / ".colleo" / "browser")


def settings(root: Path | None = None) -> dict:
    try:
        value = json.loads(((root or home()) / "settings.json").read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def save_settings(root: Path | None = None, **change) -> dict:
    root = root or home()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    value = settings(root) | change
    part = root / "settings.json.part"
    part.write_text(json.dumps(value), encoding="utf-8")
    os.replace(part, root / "settings.json")
    return value


def port(root: Path | None = None) -> int | None:
    """Where Colleo's own browser listens. Fixed at install, so that the lock
    of a colleague can name it: past the gate nobody may steer the browser."""
    value = settings(root).get("port")
    return value if isinstance(value, int) and 1024 < value < 65536 else None


def core(root: Path | None = None) -> str:
    """The engine of Colleo's own browser."""
    return WEBKIT if settings(root).get("core") == WEBKIT else CHROMIUM


def chosen(root: Path | None = None) -> str:
    """Which browser helpers use now: OWN, ARDIA or OFF."""
    from .install import ready, webkit_program

    which = settings(root).get("use", OWN)
    if which == OWN and core(root) == WEBKIT:
        return OWN if webkit_program() else OFF
    if which == OFF or not ready(kit_only=which == ARDIA, root=root):
        return OFF
    return which if which in (OWN, ARDIA) else OFF
