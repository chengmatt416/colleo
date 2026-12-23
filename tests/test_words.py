"""Every sentence the Mac app shows is in the word list, and no translation lost a name, an address or a changing part."""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import words  # noqa: E402


def test_every_sentence_is_listed_and_every_translation_is_whole():
    assert words.check() == []


def test_a_translation_that_drops_something_is_caught():
    assert words.damaged("Open {0}", "Ouvrir")
    assert words.damaged("Run: make app", "Führe das aus")
    assert words.damaged("Open {0}", "Ouvrir {0} {1}")
    assert not words.damaged("{0} project{1}", "{0} Projekte")


def test_lists_hold_the_same_sentences():
    keys = set(words.master())
    for f in words.LANG.glob("*.json"):
        assert set(json.loads(f.read_text(encoding="utf-8"))) == keys, f.name
