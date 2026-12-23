"""Every sentence the Mac app shows is in the word list, and no translation lost a name, an address or a changing part."""

import json
import plistlib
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


def test_macos_asks_in_every_language(tmp_path):
    words.permissions(tmp_path)
    made = sorted(tmp_path.glob("Contents/Resources/*.lproj/InfoPlist.strings"))
    assert len(made) == len(list(words.LANG.glob("*.json")))
    for f in made:
        said = plistlib.loads(f.read_bytes())
        assert said.keys() == words.permission_texts().keys()
        assert not set(said.values()) & set(words.permission_texts().values()), f.parent.name  # none left in English
