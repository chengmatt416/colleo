"""`react` lines: the grammar, its limits, and the same answers as the Swift parser."""

import json
from pathlib import Path

import pytest

from colleo import reflex
from colleo.commands import Command, Rejected, parse_line

FIXTURE = Path(__file__).parent / "fixtures" / "reflex" / "samples.json"
SAMPLES = json.loads(FIXTURE.read_text(encoding="utf-8"))


@pytest.mark.parametrize("sample", SAMPLES["ok"], ids=lambda s: s["line"][:50])
def test_good_lines_have_one_canonical_form(sample):
    a = reflex.parse(sample["line"].partition(" ")[2])
    assert reflex.format_line(a) == sample["canonical"]
    assert reflex.parse(sample["canonical"].partition(" ")[2]) == a


@pytest.mark.parametrize("line", SAMPLES["bad"])
def test_bad_lines_are_refused(line):
    with pytest.raises(reflex.ReflexError):
        reflex.parse(line.partition(" ")[2])


def test_a_rule_watching_outside_the_screenshot_is_refused():
    assert isinstance(parse_line("react 5s when object 10 10 40 20 press up", width=100, height=100), Command)
    assert isinstance(parse_line("react 5s when object 90 10 40 20 press up", width=100, height=100), Rejected)
    assert isinstance(parse_line("react 5s when object 10 10 40 20 click 200 5", width=100, height=100), Rejected)


def test_it_never_presses_a_shortcut():
    for key in ("cmd", "return", "escape", "delete", "tab", "cmd+q", "f5"):
        with pytest.raises(reflex.ReflexError):
            reflex.parse(f"5s when object 10 10 40 20 press {key}")
