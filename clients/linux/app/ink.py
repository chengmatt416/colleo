"""Drawings: where a draw line lands on the screen, and which ones are up.

The lines are read by the brain's own parser (src/colleo/commands.py), so the
app refuses what the brain refuses: a text that asks for a password, a link, a
point outside the picture. Places and rules are the Mac app's
(app/Sources/ColleoCore/DrawGeometry.swift). `ui/draw.js` paints them.
"""

import importlib
import itertools
import math
import sys
import types
from pathlib import Path

LIFE = 6.0
FADE = 0.8
MAX_ON_SCREEN, MAX_KEPT = 24, 8
PACED = ("stroke", "pen", "marker")


def brain_module(name):
    """A module of the brain's `colleo` package, without what the package needs to run."""
    here = Path(__file__).resolve().parent
    found = [here.parents[2] / "src/colleo", *sorted(here.parent.glob("python/lib/python3*/site-packages/colleo"))]
    folder = next(p for p in found if (p / "commands.py").is_file())
    if "colleo" not in sys.modules:
        package = types.ModuleType("colleo")
        package.__path__ = [str(folder)]
        package.__version__ = "0"
        sys.modules["colleo"] = package
    return importlib.import_module("colleo." + name)


class Anyone:
    """Every #N is fine to parse here: the client already looked it up."""

    table = None

    def get(self, n, default=None):
        return {"n": n, "role": "", "title": ""}


def read(line, frame):
    c = brain_module("commands").parse_line(line, width=frame[0], height=frame[1], elements=Anyone())
    return c if type(c).__name__ == "Command" else None


def bounding(points):
    xs, ys = [p[0] for p in points], [p[1] for p in points]
    return [min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys)]


def edge(rect, start):
    """Where the line from `start` to the middle of `rect` meets its edge."""
    cx, cy = rect[0] + rect[2] / 2, rect[1] + rect[3] / 2
    dx, dy = start[0] - cx, start[1] - cy
    t = min(rect[2] / 2 / abs(dx) if dx else math.inf, rect[3] / 2 / abs(dy) if dy else math.inf, 1)
    return [cx + dx * t, cy + dy * t]


def place(shape, a, region, frame, element, screen):
    """Rect, points and anchor in screen coordinates; None when the app picks the place."""
    kx, ky = region[2] / frame[0], region[3] / frame[1]

    def at(x, y):
        return [region[0] + (x + 0.5) * kx, region[1] + (y + 0.5) * ky]

    def size(x, y, w, h):
        return [region[0] + x * kx, region[1] + y * ky, w * kx, h * ky]

    if element:
        x, y, w, h = size(*element)
        if shape == "circle":
            r = math.hypot(w, h) / 2 + 4
            return [x + w / 2 - r, y + h / 2 - r, 2 * r, 2 * r], [], None
        if shape in ("box", "ellipse"):
            dx, dy = (4, 4) if shape == "box" else (10, 8)
            return [x - dx, y - dy, w + 2 * dx, h + 2 * dy], [], None
        if shape == "arrow":
            starts = [
                [x - 90 if left else x + w + 90, y - 54 if up else y + h + 54]
                for left, up in ((True, True), (False, True), (True, False), (False, False))
            ]

            def fits(p):
                return 12 <= p[0] - screen[0] <= screen[2] - 12 and 12 <= p[1] - screen[1] <= screen[3] - 12

            start = next(filter(fits, starts), starts[0])
            points = [start, edge([x - 6, y - 6, w + 12, h + 12], start)]
            return bounding(points), points, start
        if shape == "step":
            return [x - 17, y + h / 2 - 13, 26, 26], [], [x - 4, y + h / 2]
        return [x, y, w, h], [], [x + w / 2, y + h + 6] if shape == "label" else [x + w + 12, y]
    if shape in ("box", "ellipse", "erase"):
        return size(a["x"], a["y"], a["w"], a["h"]), [], None
    if shape == "circle":
        (x, y), r = at(a["x"], a["y"]), a["r"] * kx
        return [x - r, y - r, 2 * r, 2 * r], [], None
    if shape in ("line", "arrow"):
        points = [at(a["x1"], a["y1"]), at(a["x2"], a["y2"])]
        return bounding(points), points, points[0]
    if shape == "stroke":
        points = [at(*p) for p in a["pts"]]
        return bounding(points), points, None
    if shape in ("pen", "marker"):
        xs, ys = (itertools.accumulate((m[i] for m in a["moves"]), initial=a[k]) for i, k in ((0, "x"), (1, "y")))
        points = [at(x, y) for x, y in zip(xs, ys)]
        return bounding(points), points, None
    if "x" not in a:
        return None
    x, y = at(a["x"], a["y"])
    return [x - 13, y - 13, 26, 26], [], [x, y]


class Board:
    """The drawings that are up."""

    def __init__(self):
        self.items = []
        self.ids = itertools.count(1)

    def line(self, e, screen, now):
        """Take a `line` event. Returns where the companion goes: (x, y, label) or None."""
        region, frame = e.get("region"), e.get("frame")
        if not region or not frame:
            region, frame = screen, screen[2:]
        c = read(e["line"], frame)
        if not c:
            return None
        shape = c.verb[3:] if c.verb.startswith("el_") else c.verb
        a, element = c.args, e.get("element")
        shapes = brain_module("draw").DRAW_VERBS
        if shape == "clear":
            self.items.clear()
        elif shape == "erase" and "id" in a:
            self.items = [i for i in self.items if i["name"] != a["id"]]
        elif shape in shapes or shape == "answer":
            spot = place(shape, a, region, frame, element, screen)
            if shape == "erase":
                x, y, w, h = spot[0]
                self.items = [
                    i for i in self.items if not i["rect"] or not touches(i["rect"], [x - 2, y - 2, w + 4, h + 4])
                ]
                return None
            self.add(shape, a, spot, bool(element), now)
            return (*spot[1][-1], None) if spot and spot[1] else None
        else:
            return target(a, region, frame, element)
        return None

    def add(self, shape, a, spot, on_element, now):
        rect, points, anchor = spot or (None, [], None)
        keep = bool(a.get("keep")) or shape == "answer"
        draw = 0.45
        if shape in PACED:
            length = sum(math.dist(p, q) for p, q in zip(points, points[1:]))
            speed = a.get("speed", 700)
            speed = {"slow": 300, "normal": 700, "fast": 1600}.get(speed, speed)
            draw = min(6, max(0.2, length / speed))
        name = a.get("id")
        item = {
            "id": next(self.ids), "name": name, "shape": shape, "rect": rect, "points": points,
            "anchor": anchor or (rect and [rect[0] + rect[2] / 2, rect[1] + rect[3]]), "onElement": on_element,
            "text": a.get("text") or a.get("label"), "color": a.get("color"), "width": a.get("width"),
            "icon": a.get("icon"), "step": a.get("n") if shape == "step" else None, "straight": bool(a.get("straight")), "keep": keep,
            "drawTime": draw, "until": None if keep else now + draw + LIFE,
        }  # fmt: skip
        self.items = [i for i in self.items if not name or i["name"] != name]
        kept = [i for i in self.items if i["keep"]]
        if keep and len(kept) >= MAX_KEPT:
            self.items.remove(kept[0])
        while len(self.items) >= MAX_ON_SCREEN:
            self.items.remove(next((i for i in self.items if not i["keep"]), self.items[0]))
        self.items.append(item)

    def drop(self, ident):
        self.items = [i for i in self.items if i["id"] != ident]

    def expire(self, now):
        """Take away what has faded. True while some of the rest will."""
        self.items = [i for i in self.items if i["until"] is None or i["until"] + FADE > now]
        return any(i["until"] is not None for i in self.items)


def touches(a, b):
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


def target(a, region, frame, element):
    """Where a click, a point or a drag goes, on the screen."""
    if element:
        x, y = element[0] + element[2] / 2, element[1] + element[3] / 2
    elif "x" in a and "y" in a:
        x, y = a["x"], a["y"]
    elif "x2" in a:
        x, y = a["x2"], a["y2"]
    else:
        return None
    return region[0] + x * region[2] / frame[0], region[1] + y * region[3] / frame[1], a.get("label")
