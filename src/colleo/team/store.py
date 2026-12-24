"""Colleagues, projects, the team chat and the board, in one owner-only SQLite file."""

from __future__ import annotations

import json
import os
import re
import sqlite3
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .models import valid

FILE_NAME = "team.sqlite"
ENGINES = ("claude", "agy", "codex")
COLORS = ("coral", "blue", "green", "violet", "amber", "teal", "pink", "slate")
SCREEN = ("ask", "allow", "never")
MAX_COLLEAGUES = 8
RESERVED = {"you", "me", "user", "everyone", "all", "team", "colleo"}
_NAME = re.compile(r"[^\W\d_][\w'-]{0,19}", re.UNICODE)

TODO, WORKING, DONE = "todo", "working", "done"


@dataclass
class Colleague:
    id: str
    name: str
    role: str = ""
    engine: str = "claude"
    model: str = ""
    color: str = "coral"
    voice: str = ""
    screen: str = "ask"  # taking the front screen: ask, allow, never
    spare: str = ""  # the tool that takes over when the plan is used up; empty: the user is asked
    spare_model: str = ""


@dataclass
class TeamStep:
    id: str
    title: str
    who: str  # colleague id
    details: list[str] = field(default_factory=list)
    after: list[str] = field(default_factory=list)  # step ids that come first
    status: str = TODO
    ticked: int = 0  # details done
    note: str = ""
    checks: list[dict] = field(default_factory=list)  # {command, ok, out}, run by Colleo
    unproven: str = ""  # why nothing could be run
    seen: bool = False  # the coordinator has looked at it
    engine: str = ""  # the tool and model the user chose for this step alone; empty: the colleague's own
    model: str = ""


@dataclass
class Project:
    id: str
    title: str
    request: str
    folder: str
    summary: str = ""
    state: str = "running"  # new (no work yet), running, paused, ready (to merge), merged, stopped
    steps: list[TeamStep] = field(default_factory=list)
    problems: list[dict] = field(default_factory=list)  # {id, who, text, open}
    sessions: dict[str, str] = field(default_factory=dict)  # colleague -> engine session
    created: float = 0.0
    members: list[str] = field(default_factory=list)  # colleague ids; empty: everyone
    report: list[dict] = field(default_factory=list)  # the coordinator's last look: {what, result, how}
    rounds: int = 0  # how often the coordinator sent work back

    @property
    def under_way(self) -> bool:
        return self.state in ("running", "paused", "ready")

    @property
    def open(self) -> bool:
        """People can talk, meet and change things: also after a merge."""
        return self.under_way or self.state == "merged"

    @property
    def members_open(self) -> bool:
        """Work can be added: also the first of a new project."""
        return self.open or self.state == "new"

    def step(self, key) -> TeamStep | None:
        return next((s for s in self.steps if s.id == key), None)

    def progress(self) -> float:
        """0..1: finished steps, and the ticked details of the others."""
        if not self.steps:
            return 0.0
        part = lambda s: 1.0 if s.status == DONE else 0.9 * s.ticked / len(s.details) if s.details else 0.0  # noqa: E731
        return sum(map(part, self.steps)) / len(self.steps)


@dataclass(frozen=True)
class Post:
    id: int
    project: str
    who: str  # colleague id, "you" or "colleo"
    kind: str  # chat, progress, error, question, done
    text: str
    mentions: tuple[str, ...]
    at: float


@dataclass(frozen=True)
class Pin:
    """Something shown on a project's board."""

    id: int
    project: str
    who: str  # colleague id or "you"
    kind: str  # text, link, image, video, pdf, slides
    title: str
    text: str = ""
    link: str = ""
    file: str = ""
    slides: tuple[dict, ...] = ()  # {title, points, text, image, say}
    at: float = 0.0


class TeamError(ValueError):
    """What the user asked for does not fit; the message is for them."""


class TeamStore:
    def __init__(self, path: str | Path):
        self.path = Path(path).expanduser()
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.close(os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600))
        os.chmod(self.path, 0o600)
        self.db = sqlite3.connect(self.path, timeout=5)
        with self.db:
            self.db.execute("CREATE TABLE IF NOT EXISTS colleagues(id TEXT PRIMARY KEY, data TEXT NOT NULL)")
            self.db.execute(
                "CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY, created REAL, data TEXT NOT NULL)"
            )
            self.db.execute(
                "CREATE TABLE IF NOT EXISTS posts(id INTEGER PRIMARY KEY, project TEXT NOT NULL, who TEXT NOT NULL, "
                "kind TEXT NOT NULL, text TEXT NOT NULL, mentions TEXT NOT NULL, at REAL NOT NULL)"
            )
            self.db.execute("CREATE INDEX IF NOT EXISTS posts_project ON posts(project, id)")
            self.db.execute(
                "CREATE TABLE IF NOT EXISTS pins(id INTEGER PRIMARY KEY, project TEXT NOT NULL, at REAL NOT NULL, data TEXT NOT NULL)"
            )
            self.db.execute("CREATE INDEX IF NOT EXISTS pins_project ON pins(project, id)")

    def close(self):
        self.db.close()

    # ------------------------------------------------------------ colleagues
    def colleagues(self) -> list[Colleague]:
        return [Colleague(**json.loads(r[0])) for r in self.db.execute("SELECT data FROM colleagues ORDER BY rowid")]

    def colleague(self, key) -> Colleague | None:
        return next((c for c in self.colleagues() if c.id == key), None)

    def save_colleague(self, value: dict) -> Colleague:
        known = {c.id: c for c in self.colleagues()}
        old = known.get(value.get("id"))
        if old is None and len(known) >= MAX_COLLEAGUES:
            raise TeamError(f"a team has at most {MAX_COLLEAGUES} colleagues")
        text = lambda k, n: " ".join(str(value.get(k, getattr(old, k, "")) or "").split())[:n]  # noqa: E731
        name = text("name", 20)
        if not _NAME.fullmatch(name) or name.casefold() in RESERVED:
            raise TeamError("a name is one word, such as Mia")
        if any(c.name.casefold() == name.casefold() and c is not old for c in known.values()):
            raise TeamError(f"there is already a colleague called {name}")
        engine = text("engine", 10) or "claude"
        # A model belongs to one tool: with another tool it starts at that tool's own choice.
        model = text("model", 80) if "model" in value or old is None or old.engine == engine else ""
        if not valid(model):
            raise TeamError("that is not the name of a model")
        c = Colleague(
            old.id if old else uuid.uuid4().hex[:8],
            name,
            text("role", 200),
            engine,
            model,
            text("color", 10) or COLORS[len(known) % len(COLORS)],
            text("voice", 200),
            text("screen", 10) or "ask",
            spare := text("spare", 10),
            text("spare_model", 80) if spare else "",
        )
        if (c.spare and c.spare not in ENGINES) or not valid(c.spare_model):
            raise TeamError("unknown tool or model for when the plan is used up")
        if c.engine not in ENGINES or c.color not in COLORS or c.screen not in SCREEN:
            raise TeamError("unknown engine, colour or screen setting")
        with self.db:
            self.db.execute(
                "INSERT INTO colleagues VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
                (c.id, json.dumps(asdict(c))),
            )
        return c

    def remove_colleague(self, key) -> None:
        with self.db:
            self.db.execute("DELETE FROM colleagues WHERE id=?", (key,))

    # ------------------------------------------------------------ projects
    def projects(self, limit=50) -> list[Project]:
        rows = self.db.execute("SELECT data FROM projects ORDER BY created DESC LIMIT ?", (limit,))
        return [self._project(r[0]) for r in rows]

    def project(self, key) -> Project | None:
        row = self.db.execute("SELECT data FROM projects WHERE id=?", (key,)).fetchone()
        return self._project(row[0]) if row else None

    @staticmethod
    def _project(raw) -> Project:
        d = json.loads(raw)
        return Project(**{**d, "steps": [TeamStep(**s) for s in d["steps"]]})

    def save_project(self, p: Project) -> None:
        p.created = p.created or time.time()
        with self.db:
            self.db.execute(
                "INSERT INTO projects VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
                (p.id, p.created, json.dumps(asdict(p))),
            )

    def remove_project(self, key: str) -> None:
        with self.db:
            for table, column in (("projects", "id"), ("posts", "project"), ("pins", "project")):
                self.db.execute(f"DELETE FROM {table} WHERE {column}=?", (key,))

    # ------------------------------------------------------------ board
    def pin(self, project: str, who: str, kind: str, title: str, **more) -> Pin:
        at = time.time()
        data = {"who": who, "kind": kind, "title": title, **more}
        with self.db:
            cur = self.db.execute("INSERT INTO pins(project, at, data) VALUES(?,?,?)", (project, at, json.dumps(data)))
        return self._pin(cur.lastrowid, project, at, json.dumps(data))

    @staticmethod
    def _pin(key, project, at, raw) -> Pin:
        d = json.loads(raw)
        return Pin(key, project, at=at, **{**d, "slides": tuple(d.get("slides") or ())})

    def pins(self, project: str, limit=100) -> list[Pin]:
        """The newest first."""
        rows = self.db.execute(
            "SELECT id, project, at, data FROM pins WHERE project=? ORDER BY id DESC LIMIT ?", (project, limit)
        )
        return [self._pin(*r) for r in rows]

    def unpin(self, project: str, key: int) -> Pin | None:
        pin = next((p for p in self.pins(project, 10_000) if p.id == key), None)
        if pin:
            with self.db:
                self.db.execute("DELETE FROM pins WHERE id=?", (key,))
        return pin

    # ------------------------------------------------------------ chat
    def post(self, project: str, who: str, text: str, kind="chat", mentions=()) -> Post:
        at = time.time()
        with self.db:
            cur = self.db.execute(
                "INSERT INTO posts(project, who, kind, text, mentions, at) VALUES(?,?,?,?,?,?)",
                (project, who, kind, text, json.dumps(list(mentions)), at),
            )
        return Post(cur.lastrowid, project, who, kind, text, tuple(mentions), at)

    def posts(self, project: str, limit=200) -> list[Post]:
        rows = self.db.execute(
            "SELECT id, project, who, kind, text, mentions, at FROM posts WHERE project=? ORDER BY id DESC LIMIT ?",
            (project, limit),
        ).fetchall()
        return [Post(*r[:5], tuple(json.loads(r[5])), r[6]) for r in reversed(rows)]


def mentioned(text: str, team: list[Colleague]) -> list[str]:
    """Colleague ids named with @ in a message; "you" is the user."""
    names = {c.name.casefold(): c.id for c in team}
    found = []
    for word in re.findall(r"@([\w'-]+)", text):
        word = word.casefold()
        ids = (
            [c.id for c in team]
            if word in ("everyone", "all", "team")
            else ["you"]
            if word in ("you", "user")
            else [names[word]]
            if word in names
            else []
        )
        found += [i for i in ids if i not in found]
    return found


def addressed(text: str, team: list[Colleague]) -> tuple[list[str], str]:
    """Who a spoken or typed line is for: "Mia, use the blue one" -> ([mia], "use the blue one").
    No name at the start: ([], text)."""
    by_name = {c.name.casefold(): c.id for c in team}
    rest = re.sub(r"^\s*(?:hey |hi |ok |okay )", "", text, flags=re.I).strip()
    to: list[str] = []
    last = ""
    while m := re.match(
        r"@?([\w'-]+?)(\s*[,:，、：]\s*(?:(?:and|und|y|et|和|跟)\s+)?|\s+-\s+|\s*(?:&|和|跟)\s*|\s+(?:and|und|y|et)\s+)(.+)",
        rest,
        re.I | re.S,
    ):
        word = m[1].casefold()
        if not to and word in ("everyone", "everybody", "team", "all", "大家", "各位"):
            return [c.id for c in team], m[3].strip()
        if word not in by_name:
            break
        to.append(by_name[word])
        rest, last = m[3].strip(), m[2].strip()
        if last[:1] in tuple(":：-"):
            break
    if last[:1] not in tuple(",，、:：-"):
        return [], text.strip()  # "Mia and I talked": nobody is spoken to
    return list(dict.fromkeys(to)), rest
