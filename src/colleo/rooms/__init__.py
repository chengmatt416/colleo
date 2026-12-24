"""Rooms: sandboxes, each a small computer of its own inside this one.

A program in a room sees nothing of this computer: not its files, its network
or its other rooms. How far it may reach is the room's level:

OPEN    the public internet, through Colleo's door (door.py)
CLOSED  only addresses that are on the room's list; the user is asked for more
LOCAL   nothing. And only a model that runs on this computer may see what is
        inside, because whatever an agent reads goes to its model.

engine.py runs the program that holds one room (rooms/ in the repository),
store.py remembers the rooms, tool.py is what agents get.
"""

from __future__ import annotations

import os
from pathlib import Path

OPEN, CLOSED, LOCAL = "open", "closed", "local"
LEVELS = (LOCAL, CLOSED, OPEN)  # from the strictest


def wider(a: str, b: str) -> bool:
    """Whether level `b` allows more than `a`."""
    return LEVELS.index(b) > LEVELS.index(a)


def home() -> Path:
    return Path(os.environ.get("COLLEO_ROOMS_HOME") or Path.home() / ".colleo" / "rooms")


_shared = None


def shared():
    """The rooms of this computer, one keeper for all agents."""
    global _shared
    if _shared is None:
        from . import install
        from .store import Rooms

        _shared = Rooms(program=install.files)
    return _shared


def ready() -> bool:
    """The user installed sandboxes and did not switch them off."""
    from . import install
    from .store import Rooms

    return install.files() is not None and not Rooms().settings()["off"]
