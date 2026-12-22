"""Reflex rules: one `react` line that plays a fast game by itself.

    react 30s when object 220 300 60 40 press up; stop when still 1500 100 100 600 300

The client watches small boxes of the screen many times a second and does the
rule's action the moment its check holds, with no model call. The model writes
the rules, then looks at the result and adjusts them.

    react SECONDSs RULE; RULE; ...                1-60 s, 1-8 rules
    RULE   when CHECK ACTION [every MS]           at most once per MS (default 120)
           stop when CHECK                        ends the line

    CHECK  object X Y W H                         something other than the box's plain background is in it
           clear X Y W H                          only background is in it
           color #RRGGBB X Y W H                  that colour is in it
           arrives MS X Y W H [from right|left|top|bottom]
                                                  something moving through the box reaches its far side
                                                  (the player's side) within MS, however fast it moves
           #RRGGBB below|above N X Y W H          that colour's middle is below or above screen line N
           #RRGGBB below|above gap #RRGGBB X Y W H
                                                  ... or the middle of the nearest gap in the other colour
           still MS X Y W H                       nothing in the box moved for that long

    ACTION press KEY | hold KEY MS | click X Y | click it
           steer #BODY to #GOAL step N            arrow keys towards the goal colour on a grid of N px
                                                  cells, around everything else (its check needs a box)

Only game keys: arrows, space and single letters or digits. The Swift client
has the same grammar (ColleoCore/Reflex.swift).
"""

from __future__ import annotations

import re
from typing import Any

MAX_SECONDS = 60
MAX_RULES = 8
MIN_BOX, MAX_BOX_AREA = 4, 4_000_000
DEFAULT_EVERY_MS = 120
KEYS = {"up", "down", "left", "right", "space"} | set("abcdefghijklmnopqrstuvwxyz0123456789")
SIDES = ("right", "left", "top", "bottom")
_COLOR = re.compile(r"#[0-9a-f]{6}$", re.I)
_INT = re.compile(r"-?\d+$")


class ReflexError(ValueError):
    """Why a react line is refused, in words for the model."""


class _Words:
    def __init__(self, text: str):
        self.w = text.replace(",", " ").split()
        self.i = 0

    def peek(self) -> str:
        return self.w[self.i].lower() if self.i < len(self.w) else ""

    def next(self, what: str) -> str:
        if self.i >= len(self.w):
            raise ReflexError(f"react is missing {what}")
        self.i += 1
        return self.w[self.i - 1].lower()

    def take(self, word: str) -> bool:
        if self.peek() == word:
            self.i += 1
            return True
        return False

    def number(self, what: str, lo: int, hi: int) -> int:
        t = self.next(what).removesuffix("ms")
        if not _INT.fullmatch(t) or not lo <= int(t) <= hi:
            raise ReflexError(f"react needs {what} from {lo} to {hi}, not {t}")
        return int(t)

    def color(self) -> str:
        t = self.next("a colour")
        if not _COLOR.fullmatch(t):
            raise ReflexError(f"react colours are #RRGGBB, not {t}")
        return t

    def box(self) -> list[int]:
        x, y = (self.number(n, 0, 100_000) for n in ("X", "Y"))
        w, h = (self.number(n, MIN_BOX, 100_000) for n in ("W", "H"))
        if w * h > MAX_BOX_AREA:
            raise ReflexError("a react box is too large")
        return [x, y, w, h]


def _check(t: _Words) -> dict[str, Any]:
    word = t.next("a check")
    if word in ("object", "clear"):
        return {"check": word, "box": t.box()}
    if word in ("color", "colour"):
        return {"check": "color", "color": t.color(), "box": t.box()}
    if word == "still":
        return {"check": "still", "ms": t.number("MS", 200, 10_000), "box": t.box()}
    if word == "arrives":
        c = {"check": "arrives", "ms": t.number("MS", 10, 2000), "box": t.box(), "side": "right"}
        if t.take("from"):
            c["side"] = t.next("a side")
            if c["side"] not in SIDES:
                raise ReflexError(f"react arrives from {', '.join(SIDES)}")
        return c
    if _COLOR.fullmatch(word):
        side = t.next("below or above")
        if side not in ("below", "above"):
            raise ReflexError("react compares a colour with below or above")
        c = {"check": side, "color": word}
        if t.take("gap"):
            c["gap"] = t.color()
        else:
            c["line"] = t.number("a screen line", 0, 100_000)
        return c | {"box": t.box()}
    raise ReflexError(f"react does not know the check {word!r}")


def _key(t: _Words) -> str:
    k = t.next("a key").removeprefix("arrow").strip("_-")
    if k not in KEYS:
        raise ReflexError(f"react only presses arrows, space, letters and digits, not {k}")
    return k


def _action(t: _Words) -> dict[str, Any]:
    t.take("then")
    word = t.next("an action")
    if word == "press":
        return {"do": "press", "key": _key(t)}
    if word == "hold":
        return {"do": "hold", "key": _key(t), "hold_ms": t.number("MS", 20, 3000)}
    if word == "click":
        if t.take("it"):
            return {"do": "click_it"}
        return {"do": "click", "at": [t.number("X", 0, 100_000), t.number("Y", 0, 100_000)]}
    if word == "steer":
        body = t.color()
        if not t.take("to"):
            raise ReflexError("react steers one colour to another: steer #BODY to #GOAL step N")
        goal = t.color()
        if not t.take("step"):
            raise ReflexError("react steer needs step N (the cell size in px)")
        return {"do": "steer", "body": body, "goal": goal, "step": t.number("the cell size", 4, 200)}
    raise ReflexError(f"react does not know the action {word!r}")


def parse(rest: str) -> dict[str, Any]:
    head, _, body = rest.strip().partition(" ")
    seconds = head.lower().removesuffix("s")
    if not seconds.isdigit() or not 1 <= int(seconds) <= MAX_SECONDS:
        raise ReflexError(f"react starts with how long it runs, 1s to {MAX_SECONDS}s")
    rules = []
    for part in filter(None, (p.strip() for p in body.split(";"))):
        t = _Words(part)
        stop = t.take("stop")
        if not t.take("when"):
            raise ReflexError("each react rule starts with when, or stop when")
        rule = _check(t)
        if stop:
            rule["do"] = "stop"
        else:
            rule |= _action(t)
            rule["every"] = t.number("MS", 16, 10_000) if t.take("every") else DEFAULT_EVERY_MS
        if t.peek():
            raise ReflexError(f"react did not expect {t.peek()!r}")
        rules.append(rule)
    if not rules or len(rules) > MAX_RULES:
        raise ReflexError(f"react takes 1 to {MAX_RULES} rules")
    if all(r["do"] == "stop" for r in rules):
        raise ReflexError("react needs a rule that does something")
    return {"seconds": int(seconds), "rules": rules}


def format_line(a: dict[str, Any]) -> str:
    out = []
    for r in a["rules"]:
        box = " ".join(map(str, r["box"]))
        c = r["check"]
        if c in ("object", "clear"):
            check = f"{c} {box}"
        elif c == "color":
            check = f"color {r['color']} {box}"
        elif c == "still":
            check = f"still {r['ms']} {box}"
        elif c == "arrives":
            check = f"arrives {r['ms']} {box} from {r['side']}"
        else:
            check = f"{r['color']} {c} {'gap ' + r['gap'] if 'gap' in r else r['line']} {box}"
        if r["do"] == "stop":
            out.append(f"stop when {check}")
            continue
        action = {
            "press": lambda r=r: f"press {r['key']}",
            "hold": lambda r=r: f"hold {r['key']} {r['hold_ms']}",
            "click_it": lambda r=r: "click it",
            "click": lambda r=r: f"click {r['at'][0]} {r['at'][1]}",
            "steer": lambda r=r: f"steer {r['body']} to {r['goal']} step {r['step']}",
        }[r["do"]]()
        out.append(f"when {check} {action} every {r['every']}")
    return f"react {a['seconds']}s " + "; ".join(out)


def places(a: dict[str, Any]):
    """Every point that must be on the screenshot."""
    for r in a["rules"]:
        x, y, w, h = r["box"]
        yield x, y
        yield x + w - 1, y + h - 1
        if "at" in r:
            yield tuple(r["at"])


def to_frame(a: dict[str, Any], to_x, to_y, len_x, len_y) -> dict[str, Any]:
    """The rules with every place and size converted from the model's grid."""
    rules = []
    for r in a["rules"]:
        r = dict(r)
        x, y, w, h = r["box"]
        r["box"] = [to_x(x), to_y(y), max(MIN_BOX, len_x(w)), max(MIN_BOX, len_y(h))]
        if "line" in r:
            r["line"] = to_y(r["line"])
        if "at" in r:
            r["at"] = [to_x(r["at"][0]), to_y(r["at"][1])]
        if "step" in r:
            r["step"] = max(4, len_x(r["step"]))
        rules.append(r)
    return {"seconds": a["seconds"], "rules": rules}


def summary(a: dict[str, Any]) -> str:
    """For the confirmation: what it may do by itself, in a few words."""
    does = []
    for r in a["rules"]:
        what = {"press": "press", "hold": "hold", "click": "click", "click_it": "click", "steer": "steer with"}.get(
            r["do"]
        )
        if what:
            words = f"{what} {r['key']}" if "key" in r else ("steer with the arrows" if r["do"] == "steer" else "click")
            if words not in does:
                does.append(words)
    return f"play by itself for {a['seconds']} s ({', '.join(does[:4])})"
