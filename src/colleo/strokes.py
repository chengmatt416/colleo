"""Strokes: one `drag` line that follows a whole path.

    drag X1 Y1 X2 Y2 [X3 Y3 ...] [options]      through 2-64 points
    drag arc CX CY R FROM TO [options]          degrees, 0 = right, 90 = down
    drag circle CX CY R [RY] [options]          a closed circle or ellipse
    drag bezier X1 Y1 CX1 CY1 [CX2 CY2] X2 Y2   one Bezier curve

Options:
    smooth | straight      a curve through the points (default from 3 points) or corners
    close                  back to the first point
    speed=slow|normal|fast|50..6000   points per second
    ease=none|in|out|both  how the speed ramps (default both for 2 points, else none)
    wobble=0..8            hand-drawn wobble, in points
    pressure=P | A-B-C     pen pressure 0..100, one value or a profile along the stroke
    pause=0..3000          hold still this many ms before letting go (drop targets)
    button=left|right|middle

A plain `drag X1 Y1 X2 Y2` keeps its old meaning and arguments. The Swift
client has the same grammar and geometry (ColleoCore/Stroke.swift); shapes
are expanded to points here, so a client only ever reads points and options.
"""

from __future__ import annotations

import math
import re
from dataclasses import dataclass
from typing import Any

MAX_POINTS = 64
SPEEDS = {"slow": 350.0, "normal": 900.0, "fast": 2400.0}
MIN_SPEED, MAX_SPEED = 50.0, 6000.0
EASES = ("none", "in", "out", "both")
MAX_WOBBLE = 8.0
MAX_PAUSE_MS = 3000
MAX_PRESSURES = 8
MIN_DURATION_S = 0.12
MAX_DURATION_S = 8.0  # a longer path is drawn faster, so a line always ends in time
TICK_MS = 8
SHAPES = ("arc", "circle", "ellipse", "bezier")
_OPTION = re.compile(r"([a-z]+)=(\S+)$", re.I)
_NUMBER = re.compile(r"-?\d+(?:\.\d+)?$")

Point = tuple[float, float]


class StrokeError(ValueError):
    """Why a stroke line is refused, in words for the model."""


def is_plain(tokens: list[str]) -> bool:
    """`drag X1 Y1 X2 Y2`; a note a model adds after it, "(button ...)", is
    skipped as it always was."""
    return all(_NUMBER.fullmatch(t) for t in tokens[:4]) and (
        len(tokens) == 4 or (len(tokens) > 4 and tokens[4].startswith("("))
    )


def _options(tokens: list[str]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for t in tokens:
        word = t.lower()
        if word in ("smooth", "straight"):
            out["smooth"] = word == "smooth"
            continue
        if word in ("close", "closed"):
            out["close"] = True
            continue
        m = _OPTION.fullmatch(word)
        if m is None:
            raise StrokeError(f"unknown drag option {t!r}")
        key, value = m.groups()
        if key == "speed":
            if value in SPEEDS:
                out["speed"] = SPEEDS[value]
            elif _NUMBER.fullmatch(value) and MIN_SPEED <= float(value) <= MAX_SPEED:
                out["speed"] = float(value)
            else:
                raise StrokeError(f"speed is slow, normal, fast or {MIN_SPEED:.0f}-{MAX_SPEED:.0f}")
        elif key == "ease":
            if value not in EASES:
                raise StrokeError("ease is none, in, out or both")
            out["ease"] = value
        elif key == "wobble":
            if not _NUMBER.fullmatch(value) or not 0 <= float(value) <= MAX_WOBBLE:
                raise StrokeError(f"wobble is 0-{MAX_WOBBLE:.0f}")
            out["wobble"] = float(value)
        elif key == "pressure":
            parts = value.split("-")
            if not 1 <= len(parts) <= MAX_PRESSURES or not all(
                re.fullmatch(r"[0-9]{1,3}", p) and int(p) <= 100 for p in parts
            ):
                raise StrokeError(f"pressure is 0-100, or 2-{MAX_PRESSURES} such values joined by -")
            out["pressure"] = [int(p) for p in parts]
        elif key == "pause":
            if not re.fullmatch(r"[0-9]{1,4}", value) or int(value) > MAX_PAUSE_MS:
                raise StrokeError(f"pause is 0-{MAX_PAUSE_MS} ms")
            out["pause"] = int(value)
        elif key == "button":
            if value not in ("left", "right", "middle"):
                raise StrokeError("button is left, right or middle")
            out["button"] = value
        else:
            raise StrokeError(f"unknown drag option {t!r}")
    return out


def expand(shape: str, n: list[float]) -> list[Point]:
    """The points of a named shape."""
    if shape == "arc":
        cx, cy, r, a0, a1 = n
        steps = max(4, min(MAX_POINTS - 1, math.ceil(abs(a1 - a0) / 15)))
        angles = [math.radians(a0 + (a1 - a0) * i / steps) for i in range(steps + 1)]
        return [(cx + r * math.cos(a), cy + r * math.sin(a)) for a in angles]
    if shape == "circle":
        cx, cy, rx, ry = n
        return [
            (cx + rx * math.cos(2 * math.pi * i / 24), cy + ry * math.sin(2 * math.pi * i / 24)) for i in range(24)
        ]
    p = [(n[i], n[i + 1]) for i in range(0, len(n), 2)]
    out = []
    for i in range(17):
        q, t = list(p), i / 16
        while len(q) > 1:
            q = [(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t) for a, b in zip(q, q[1:])]
        out.append(q[0])
    return out


def parse(tokens: list[str]) -> dict[str, Any]:
    """Arguments of a stroke line: x1 y1 x2 y2 (its two ends, what the safety
    gate and the target preview read), points, and only the options given.
    `shape` is kept so a line written on the 0-1000 grid can be redrawn in
    pixels: scaling its points would turn a circle into an ellipse."""
    shape = tokens[0].lower() if tokens and tokens[0].lower() in SHAPES else None
    rest = tokens[1:] if shape else tokens
    n = 0
    while n < len(rest) and _NUMBER.fullmatch(rest[n]):
        n += 1
    nums = [float(t) for t in rest[:n]]
    if any(abs(v) > 2**31 - 1 for v in nums):
        raise StrokeError("drag number out of range")
    opts = _options(rest[n:])
    if shape is None:
        if n < 4 or n % 2:
            raise StrokeError("drag needs X1 Y1 X2 Y2, then more X Y pairs")
        if n > 2 * MAX_POINTS:
            raise StrokeError(f"drag takes at most {MAX_POINTS} points")
        points: list[Point] = [(nums[i], nums[i + 1]) for i in range(0, n, 2)]
        out: dict[str, Any] = {}
    else:
        if shape == "arc" and (n != 5 or nums[2] <= 0 or not 0 < abs(nums[4] - nums[3]) <= 720):
            raise StrokeError("drag arc needs CX CY R FROM TO (degrees)")
        if shape in ("circle", "ellipse"):
            if n not in (3, 4) or min(nums[2:]) <= 0:
                raise StrokeError("drag circle needs CX CY R, or CX CY RX RY")
            nums, shape = [*nums[:3], nums[-1]], "circle"
            opts["close"] = True
        if shape == "bezier" and n not in (6, 8):
            raise StrokeError("drag bezier needs a start, one or two control points and an end")
        opts.setdefault("smooth", True)
        points, out = expand(shape, nums), {"shape": [shape, *nums]}
    return finish(points, {**out, **opts})


def finish(points: list[Point], args: dict[str, Any]) -> dict[str, Any]:
    pts = [(round(x), round(y)) for x, y in points]
    if len(set(pts)) < 2:
        raise StrokeError("drag needs two different points")
    end = pts[0] if args.get("close") else pts[-1]
    ends = {"x1": pts[0][0], "y1": pts[0][1], "x2": end[0], "y2": end[1]}
    return {**ends, "points": pts, **args}


def is_stroke(args: dict[str, Any]) -> bool:
    return "points" in args


def _num(v: float) -> str:
    return f"{v:g}"


def format_line(a: dict[str, Any]) -> str:
    """The canonical wire line: points and options, never a shape name."""
    parts = ["drag", *(f"{x} {y}" for x, y in a["points"])]
    if "smooth" in a:
        parts.append("smooth" if a["smooth"] else "straight")
    if a.get("close"):
        parts.append("close")
    for key in ("speed", "wobble"):
        if key in a:
            parts.append(f"{key}={_num(a[key])}")
    if "pressure" in a:
        parts.append("pressure=" + "-".join(map(str, a["pressure"])))
    parts += [f"{key}={a[key]}" for key in ("ease", "pause", "button") if key in a]
    return " ".join(parts)


def to_frame(a: dict[str, Any], to_x, to_y, to_len) -> dict[str, Any]:
    """The same stroke with its places converted (0-1000 grid to pixels)."""
    out = {k: v for k, v in a.items() if k not in ("points", "x1", "y1", "x2", "y2")}
    if "shape" not in a:
        return finish([(to_x(x), to_y(y)) for x, y in a["points"]], out)
    shape, *n = a["shape"]
    if shape == "bezier":
        n = [to_y(v) if i % 2 else to_x(v) for i, v in enumerate(n)]
    else:
        radii = 1 if shape == "arc" else 2
        n = [to_x(n[0]), to_y(n[1]), *(to_len(r) for r in n[2 : 2 + radii]), *n[2 + radii :]]
    out["shape"] = [shape, *n]
    return finish(expand(shape, n), out)


# ------------------------------------------------------------------ geometry
@dataclass(frozen=True)
class Sample:
    x: float
    y: float
    pressure: float | None  # 0..1


def curve(p: list[Point], closed: bool, per_segment: int = 16) -> list[Point]:
    """A centripetal Catmull-Rom curve through every point: it passes through
    them all and, unlike the uniform kind, never loops between uneven ones."""
    p = [q for i, q in enumerate(p) if i == 0 or q != p[i - 1]]
    if closed and p[0] == p[-1]:
        p = p[:-1]
    if len(p) < 3:
        return p + p[:1] if closed else p
    if closed:
        q = [p[-1], *p, p[0], p[1]]
    else:
        q = [
            (2 * p[0][0] - p[1][0], 2 * p[0][1] - p[1][1]),
            *p,
            (2 * p[-1][0] - p[-2][0], 2 * p[-1][1] - p[-2][1]),
        ]
    out = [q[1]]
    for i in range(1, len(q) - 2):
        a, b, c, d = q[i - 1 : i + 3]
        t1 = math.sqrt(math.dist(a, b)) or 1e-6
        t2 = t1 + (math.sqrt(math.dist(b, c)) or 1e-6)
        t3 = t2 + (math.sqrt(math.dist(c, d)) or 1e-6)

        def mix(u: Point, v: Point, tu: float, tv: float, t: float) -> Point:
            k = (t - tu) / (tv - tu)
            return u[0] + (v[0] - u[0]) * k, u[1] + (v[1] - u[1]) * k

        for s in range(1, per_segment + 1):
            t = t1 + (t2 - t1) * s / per_segment
            a1, a2, a3 = mix(a, b, 0, t1, t), mix(b, c, t1, t2, t), mix(c, d, t2, t3, t)
            out.append(mix(mix(a1, a2, 0, t2, t), mix(a2, a3, t1, t3, t), t1, t2, t))
    return out


def eased(kind: str, t: float) -> float:
    if kind == "in":
        return t * t
    if kind == "out":
        return 1 - (1 - t) ** 2
    if kind == "both":
        return t * t * (3 - 2 * t)
    return t


def samples(points: list[Point], a: dict[str, Any]) -> list[Sample]:
    """Where the pointer is every TICK_MS along the stroke, first point
    included. `points` are screen points; `a` holds the options."""
    closed = bool(a.get("close"))
    smooth = a.get("smooth", len(points) > 2)
    path = curve(points, closed) if smooth else points + (points[:1] if closed else [])
    dist = [0.0]
    for p, q in zip(path, path[1:]):
        dist.append(dist[-1] + math.dist(p, q))
    total = dist[-1]
    seconds = min(MAX_DURATION_S, max(MIN_DURATION_S, total / a.get("speed", SPEEDS["normal"])))
    ease = a.get("ease", "both" if len(points) == 2 else "none")
    wobble, pressures = a.get("wobble", 0.0), a.get("pressure")
    phase = (points[0][0] * 0.7 + points[0][1] * 1.3) % (2 * math.pi)
    steps = max(2, round(seconds * 1000 / TICK_MS))
    out: list[Sample] = []
    seg = 0
    for i in range(steps + 1):
        s = eased(ease, i / steps)
        d = s * total
        while seg < len(path) - 2 and dist[seg + 1] < d:
            seg += 1
            if not smooth:  # corners are kept exactly, whatever the speed
                out.append(Sample(*path[seg], _pressure(pressures, dist[seg] / total if total else 1.0)))
        span = dist[seg + 1] - dist[seg] or 1.0
        k = (d - dist[seg]) / span
        (ax, ay), (bx, by) = path[seg], path[seg + 1]
        x, y = ax + (bx - ax) * k, ay + (by - ay) * k
        if wobble:
            fade = min(1.0, d / 20, (total - d) / 20)  # both ends stay where asked
            off = wobble * fade * (0.6 * math.sin(d / 23 + phase) + 0.4 * math.sin(d / 9.1 + 2 * phase))
            x, y = x - (by - ay) / span * off, y + (bx - ax) / span * off
        out.append(Sample(x, y, _pressure(pressures, s)))
    return out


def _pressure(profile: list[int] | None, s: float) -> float | None:
    if not profile:
        return None
    at = max(0.0, min(1.0, s)) * (len(profile) - 1)
    i = min(int(at), max(0, len(profile) - 2))
    a, b = profile[i], profile[min(i + 1, len(profile) - 1)]
    return (a + (b - a) * (at - i)) / 100
