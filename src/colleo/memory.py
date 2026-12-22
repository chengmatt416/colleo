"""What Colleo knows about its user: typed facts in a tree, not a text file.

The planner never gets the whole store. It gets the index (the branches, how
much is in each) and opens a branch, then a twig, when the task needs it. Every
fact has a kind, a source and the user's own words it rests on: a fact without
such words is refused, so nothing read off a screen or a web page can become a
memory. Facts are context, never permission: the safety gate does not read them.

One owner-only SQLite file in the data folder (~/.colleo/memory.sqlite).
"""

from __future__ import annotations

import os
import re
import sqlite3
import threading
import time
from dataclasses import asdict, dataclass
from pathlib import Path

from .redact import redact

FILE_NAME = "memory.sqlite"
BRANCHES = {
    "person": "who the user is: name, language, places, roles",
    "style": "how they like to be spoken to and how work should look",
    "tools": "apps, services and settings they prefer",
    "work": "how they work: habits, standards, routines",
    "projects": "their projects: goals, decisions, conventions",
    "people": "people they mention and how they relate to them",
}
KINDS = ("fact", "preference", "rule", "decision")
MAX_DEPTH = 4
MAX_FACTS = 2000
MAX_VALUE = 400
OPEN_LIMIT = 40
_PART = re.compile(r"[^\W_][\w .&+#'-]{0,47}", re.UNICODE)
_WORD = re.compile(r"\w+", re.UNICODE)


class MemoryRefused(ValueError):
    """A path or fact the store does not take."""


@dataclass(frozen=True)
class Fact:
    id: int
    path: str
    kind: str
    value: str
    evidence: str
    source: str  # told: the user said to remember it; noticed: the agent proposed it
    updated: float

    def payload(self) -> dict:
        return asdict(self)


def clean_path(path: str) -> str:
    parts = [p.strip().lower() for p in path.split("/")] if isinstance(path, str) else []
    if not 2 <= len(parts) <= MAX_DEPTH or parts[0] not in BRANCHES:
        raise MemoryRefused(f"a memory path is branch/name[/name], with a branch of: {', '.join(BRANCHES)}")
    if not all(_PART.fullmatch(p) for p in parts):
        raise MemoryRefused("each part of a memory path is a short plain name")
    return "/".join(parts)


def _clean_text(text, what: str, limit: int) -> str:
    text = " ".join(text.split()) if isinstance(text, str) else ""
    if not text or not text.isprintable():
        raise MemoryRefused(f"the {what} is empty or not plain text")
    if len(text) > limit:
        raise MemoryRefused(f"the {what} is longer than {limit} characters")
    if redact(text) != text:
        raise MemoryRefused("passwords, keys and other secrets are never remembered")
    return text


def _said(evidence: str, words: str) -> bool:
    """Whether `evidence` is a run of the user's own words."""
    want, have = _WORD.findall(evidence.casefold()), _WORD.findall(words.casefold())
    n = len(want)
    return n > 0 and any(have[i : i + n] == want for i in range(len(have) - n + 1))


class UserMemory:
    def __init__(self, path: str | Path):
        self.path = Path(path).expanduser()
        self._lock = threading.RLock()
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        # Made owner-only before SQLite writes anything into it.
        os.close(os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600))
        os.chmod(self.path, 0o600)
        self._db = sqlite3.connect(self.path, timeout=5, check_same_thread=False)
        self._db.execute("PRAGMA secure_delete=ON")  # a forgotten fact leaves the file too
        with self._db:
            self._db.execute(
                "CREATE TABLE IF NOT EXISTS facts(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, "
                "kind TEXT NOT NULL, value TEXT NOT NULL, evidence TEXT NOT NULL, source TEXT NOT NULL, "
                "updated REAL NOT NULL)"
            )

    @classmethod
    def in_data_dir(cls, data_dir: str | Path) -> UserMemory:
        return cls(Path(data_dir).expanduser() / FILE_NAME)

    def close(self) -> None:
        with self._lock:
            self._db.close()

    def _rows(self, where: str = "", args: tuple = ()) -> list[Fact]:
        with self._lock:
            rows = self._db.execute(
                f"SELECT id, path, kind, value, evidence, source, updated FROM facts {where}", args
            ).fetchall()
        return [Fact(*r) for r in rows]

    # ------------------------------------------------------------ reading, part by part
    def index(self) -> str:
        """The top level only: what the planner always sees. Empty when there is nothing."""
        with self._lock:
            paths = [r[0] for r in self._db.execute("SELECT path FROM facts ORDER BY path")]
        lines = []
        for branch, about in BRANCHES.items():
            under = [p.split("/")[1] for p in paths if p.startswith(branch + "/")]
            if under:
                names = list(dict.fromkeys(under))
                more = f" and {len(names) - 6} more" if len(names) > 6 else ""
                lines.append(f"{branch} ({len(under)}): {', '.join(names[:6])}{more}  [{about}]")
        return "\n".join(lines)

    def open(self, path: str) -> list[Fact]:
        """The facts at or below one place in the tree, the newest first."""
        path = "/".join(p.strip().lower() for p in str(path).strip("/ ").split("/"))
        if path.split("/")[0] not in BRANCHES:
            raise MemoryRefused(f"no such branch; there are: {', '.join(BRANCHES)}")
        # substr, not LIKE: a name may hold % or _.
        return self._rows(
            "WHERE path = ? OR substr(path, 1, ?) = ? ORDER BY updated DESC LIMIT ?",
            (path, len(path) + 1, path + "/", OPEN_LIMIT),
        )

    def find(self, text: str, limit: int = 8) -> list[Fact]:
        words = {w for w in _WORD.findall(str(text).casefold()) if len(w) > 1}
        scored = []
        for f in self._rows():
            have = set(_WORD.findall(f"{f.path} {f.value}".casefold()))
            if hits := len(words & have):
                scored.append((hits, f.updated, f))
        return [f for *_, f in sorted(scored, key=lambda s: s[:2], reverse=True)[:limit]]

    def all(self) -> list[Fact]:
        return self._rows("ORDER BY path")

    # ------------------------------------------------------------ writing
    def remember(self, path: str, value: str, *, evidence: str, words: str, kind: str = "fact", told=False) -> Fact:
        """Keep one fact, replacing what was at `path`. `evidence` must be a
        part of `words`, which the caller takes from the user's own requests."""
        path = clean_path(path)
        if kind not in KINDS:
            raise MemoryRefused(f"a memory is one of: {', '.join(KINDS)}")
        value = _clean_text(value, "fact", MAX_VALUE)
        evidence = _clean_text(evidence, "quote", MAX_VALUE)
        if not _said(evidence, words):
            raise MemoryRefused("only what the user said themselves is remembered; quote their words")
        return self._put(path, kind, value, evidence, "told" if told else "noticed")

    def edit(self, path: str, value: str, kind: str = "fact") -> Fact:
        """The user's own change in Settings: their typing is the evidence."""
        if kind not in KINDS:
            raise MemoryRefused(f"a memory is one of: {', '.join(KINDS)}")
        value = _clean_text(value, "fact", MAX_VALUE)
        return self._put(clean_path(path), kind, value, value, "told")

    def _put(self, path, kind, value, evidence, source) -> Fact:
        with self._lock, self._db:
            known = self._db.execute("SELECT 1 FROM facts WHERE path = ?", (path,)).fetchone()
            if not known and self._db.execute("SELECT count(*) FROM facts").fetchone()[0] >= MAX_FACTS:
                raise MemoryRefused("the memory is full; forget something first")
            self._db.execute(
                "INSERT INTO facts(path, kind, value, evidence, source, updated) VALUES(?,?,?,?,?,?) "
                "ON CONFLICT(path) DO UPDATE SET kind=excluded.kind, value=excluded.value, "
                "evidence=excluded.evidence, source=excluded.source, updated=excluded.updated",
                (path, kind, value, evidence, source, time.time()),
            )
        return self._rows("WHERE path = ?", (path,))[0]

    def forget(self, fact_id: int) -> bool:
        with self._lock, self._db:
            return self._db.execute("DELETE FROM facts WHERE id = ?", (fact_id,)).rowcount > 0

    def clear(self) -> None:
        with self._lock:
            with self._db:
                self._db.execute("DELETE FROM facts")
            self._db.execute("VACUUM")
