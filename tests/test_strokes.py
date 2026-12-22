"""Strokes: a `drag` line that follows a whole path (src/colleo/strokes.py)."""

from __future__ import annotations

import json
import math
from pathlib import Path

import pytest

from colleo import strokes
from colleo.act.events import HeldState, plan_events
from colleo.brain.prompt import system_prompt
from colleo.commands import Command, LineParser, Rejected, parse_line

FIXTURE = Path(__file__).parent / "fixtures/strokes/samples.json"
LINES = [
    "drag 10 10 200 40",
    "drag 10 10 200 40 pause=300 ease=in",
    "drag 10 10 60 90 140 20 220 110",
    "drag 10 10 60 90 140 20 220 110 straight speed=fast",
    "drag 40 40 160 40 160 140 40 140 close straight",
    "drag 40 40 160 40 160 140 40 140 close wobble=3 speed=slow",
    "drag 10 100 80 20 150 100 pressure=10-90-30 ease=both",
    "drag circle 200 200 80 speed=1500 pressure=50",
    "drag arc 200 200 90 0 180",
    "drag bezier 10 200 60 10 240 10 300 200 ease=out",
]


def cmd(line, **kw):
    c = parse_line(line, width=400, height=400, **kw)
    assert isinstance(c, Command), c
    return c


def current():
    out = []
    for line in LINES:
        c = cmd(line)
        args = c.args if "points" in c.args else dict(c.args, points=[(10, 10), (200, 40)])
        path = strokes.samples([(float(x), float(y)) for x, y in args["points"]], args)
        keep = path[:: max(1, len(path) // 12)] + path[-1:]
        out.append(
            {
                "line": c.raw,
                "count": len(path),
                "samples": [
                    [round(p.x, 4), round(p.y, 4), None if p.pressure is None else round(p.pressure, 4)] for p in keep
                ],
            }
        )
    return out


def test_the_geometry_the_swift_client_is_checked_against():
    """app/Tests/ColleoCoreTests/StrokeTests.swift reads the same file. After
    a wanted change: python tests/test_strokes.py writes it again."""
    assert json.loads(json.dumps(current())) == json.loads(FIXTURE.read_text())


def test_a_plain_drag_is_unchanged():
    c = cmd("drag 1 2 3 4")
    assert c.args == {"x1": 1, "y1": 2, "x2": 3, "y2": 4} and c.raw == "drag 1 2 3 4"


def test_shapes_become_points_and_keep_what_was_written():
    c = cmd("drag circle 200 200 80")
    assert len(c.args["points"]) == 24 and c.args["close"] and c.as_written == "drag circle 200 200 80"
    assert "circle" not in c.raw and c.raw.endswith("smooth close")
    # The two ends are what the safety gate and the preview read.
    assert (c.args["x1"], c.args["y1"]) == (c.args["x2"], c.args["y2"]) == (280, 200)
    again = cmd(c.raw)
    assert again.args["points"] == c.args["points"] and again.raw == c.raw


@pytest.mark.parametrize(
    "line",
    [
        "drag 1 2 3 4 5",
        "drag 1 2 3 4 sideways",
        "drag 5 5 5 5 smooth",
        "drag 1 2 3 4 pressure=101",
        "drag 1 2 3 4 pressure=5--6",
        "drag 1 2 3 4 speed=99999",
        "drag 1 2 3 4 wobble=nan",
        "drag 1 2 3 4 pause=9999",
        "drag circle 10 10 80",
        "drag arc 10 10 5 90 90",
        "drag bezier 1 1 2 2",
        "drag " + " ".join(["1 2 3 4"] * 40),
    ],
)
def test_bad_strokes_are_refused_with_a_reason(line):
    out = parse_line(line, width=400, height=400)
    assert isinstance(out, Rejected) and out.reason


def test_a_circle_on_the_grid_stays_round():
    p = LineParser(width=1600, height=800, space="norm1000")
    (c,) = p.feed("drag circle 500 500 100\n")
    xs, ys = [x for x, _ in c.args["points"]], [y for _, y in c.args["points"]]
    assert abs((max(xs) - min(xs)) - (max(ys) - min(ys))) <= 2


def test_a_curve_passes_through_every_point_and_ends_exactly():
    pts = [(0.0, 0.0), (50.0, 80.0), (55.0, 82.0), (300.0, 10.0)]
    path = strokes.curve(pts, closed=False)
    assert all(min(math.dist(p, q) for q in path) < 1e-6 for p in pts)
    out = strokes.samples(pts, {"wobble": 8.0})
    assert math.dist((out[-1].x, out[-1].y), pts[-1]) < 1e-6
    assert max(math.dist((a.x, a.y), (b.x, b.y)) for a, b in zip(out, out[1:])) < 16


def test_a_stroke_always_ends_in_time():
    far = [(0.0, 0.0), (1e5, 0.0), (0.0, 1e5)]
    assert len(strokes.samples(far, {"speed": 50.0})) * strokes.TICK_MS <= strokes.MAX_DURATION_S * 1000 + 50


def test_events_press_once_follow_and_let_go_at_the_end():
    c = cmd("drag 10 100 80 20 150 100 pressure=10-90 button=right pause=200")
    evs = plan_events(c, _mapping(), HeldState())
    kinds = [e.kind for e in evs if e.kind != "sleep"]
    assert kinds[:2] == ["mouse_move", "mouse_down"] and kinds[-1] == "mouse_up" and kinds.count("mouse_down") == 1
    drags = [e for e in evs if e.kind == "mouse_drag"]
    assert drags[-1].pressure == pytest.approx(0.9) and all(e.button == "right" for e in drags)
    assert evs[-2].ms == 200


def _mapping():
    class Identity:
        def to_global(self, x, y):
            return float(x), float(y)

    return Identity()


def test_the_prompt_offers_strokes_only_to_clients_that_draw_them():
    assert "drag circle CX CY R" in system_prompt(strokes=True)
    assert "drag circle" not in system_prompt() and "drag circle" not in system_prompt(strokes=True, guide=True)


if __name__ == "__main__":
    FIXTURE.write_text(json.dumps(current(), indent=1) + "\n")
