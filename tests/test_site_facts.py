"""The website states the current release facts: Colleo runs on Mac, Windows and Linux.

AI answers quote these pages, so a page that still reads "macOS only" or names an old
release as the newest gets repeated as fact.
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# The site source; the public repo has no scripts/, it serves the same pages from docs/
# with {{REPO_URL}} filled in.
SITE = ROOT / "scripts" / "public" / "site"
if not SITE.is_dir():
    SITE = ROOT / "docs"

# Phrases from before v0.3.0 that would tell a reader Colleo is Mac-only or out of date.
STALE = [
    "Colleo runs on macOS today",
    "Colleo runs on macOS 14 or later, and Windows",
    "in preview from v0.2.0",
    "v0.2.0 adds",
    "1,200+",
    "190+ forks",
    "Colleo is built from source today",
]


def pages():
    return sorted(SITE.rglob("*.html")) + [SITE / "llms.txt"]


def test_no_page_repeats_pre_release_platform_facts():
    found = [
        f"{p.relative_to(SITE)}: {phrase}"
        for p in pages()
        for phrase in STALE
        if phrase in p.read_text(encoding="utf-8")
    ]
    assert found == []


# Other products' names, and the name this project had before.
NOT_OURS = re.compile("sky" + "dive|free" + "fall|open" + "sky|hey" + "clicky", re.I)


def test_no_page_leans_on_another_products_name():
    root = Path(__file__).resolve().parents[1]
    files = [*pages(), root / "README.md", root / "CONTRIBUTING.md", root / "SECURITY.md"]
    # The README thanks the project Colleo is built on: at the very top, and once more beside the licence. The name stands nowhere else.
    top = re.compile(r'^<p align="center">Built on <a href="https://github.com/walid.*$', re.M)
    credit = re.compile(r"^Colleo is based on the open-source project \[.*$", re.M)
    readme = (root / "README.md").read_text(encoding="utf-8")
    assert top.search("\n".join(readme.splitlines()[:8])) and len(top.findall(readme)) == 1
    assert len(credit.findall(readme)) == 1
    rest = lambda p: credit.sub("", top.sub("", p.read_text(encoding="utf-8")))  # noqa: E731
    assert [p.name for p in files if NOT_OURS.search(rest(p))] == []


def test_llms_txt_says_colleo_is_not_macos_only():
    text = (SITE / "llms.txt").read_text(encoding="utf-8")
    assert "Mac, Windows and Linux" in text.split("\n\n", 2)[1]
    assert "not macOS only" in text
