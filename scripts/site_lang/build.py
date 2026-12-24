"""The website's languages. One file each: docs/lang/<code>.js, from en.txt (the key of every line) and the translations.

A translation has the same lines as en.txt. "#21" before a line says: this is line 21 of en.txt.
Run: python3 scripts/site_lang/build.py   (scripts/translate.py site <codes> fills in what is missing)
"""

import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).parent
OUT = HERE.parents[1] / "docs/lang"
NAMES = {
    "en": "English",
    "zh-Hant": "繁體中文",
    "zh-Hans": "简体中文",
    "ja": "日本語",
    "ko": "한국어",
    "es": "Español",
    "pt-BR": "Português (Brasil)",
    "fr": "Français",
    "de": "Deutsch",
    "it": "Italiano",
    "nl": "Nederlands",
    "sv": "Svenska",
    "da": "Dansk",
    "nb": "Norsk",
    "fi": "Suomi",
    "pl": "Polski",
    "cs": "Čeština",
    "hu": "Magyar",
    "ro": "Română",
    "el": "Ελληνικά",
    "tr": "Türkçe",
    "ru": "Русский",
    "uk": "Українська",
    "ar": "العربية",
    "he": "עברית",
    "fa": "فارسی",
    "hi": "हिन्दी",
    "bn": "বাংলা",
    "id": "Bahasa Indonesia",
    "ms": "Bahasa Melayu",
    "vi": "Tiếng Việt",
    "th": "ไทย",
    "fil": "Filipino",
}
KEEP = re.compile(
    r"\{\w+\}|ChatGPT|Claude Code|Claude|Codex|Cursor(?!ul)|OpenRouter|Cloudflare|GitHub|Ollama|Cedar|Delta|Ardia"
)
keys = (HERE / "en.txt").read_text(encoding="utf-8").splitlines()
SAME = [
    "iPad",
    "ChatGPT",
    "Claude",
    "Google AI",
    "Claude Code",
    "AGY",
    "0.9.0",
    "Mac",
    "155 MB",
]  # names and numbers, equal everywhere
bad, made = [], ["en"]
for f in sorted((HERE / "src").glob("*.txt")):
    lines = []
    for raw in f.read_text(encoding="utf-8").splitlines():
        if m := re.fullmatch(r"#(\d+)", raw):
            if int(m[1]) != len(lines) + 1:
                bad.append(f"{f.name}: #{m[1]} but it is line {len(lines) + 1}")
        else:
            lines.append(raw.strip())
    if len(lines) != len(keys):
        bad.append(f"{f.name}: {len(lines)} lines, not {len(keys)}")
        continue
    for n, (k, v) in enumerate(zip(keys, lines), 1):
        if not v or sorted(KEEP.findall(k)) != sorted(KEEP.findall(v)):
            bad.append(f"{f.name}:{n}: {k!r} -> {v!r}")
    if f.stem not in NAMES:
        bad.append(f"{f.name}: no name for this language")
    (OUT / f"{f.stem}.js").write_text(
        f"(window.WORDS ??= {{}})[{json.dumps(f.stem)}] = "
        + json.dumps(dict(zip(keys + SAME, lines + SAME)), ensure_ascii=False, separators=(",", ":"))
        + ";\n",
        encoding="utf-8",
    )
    made.append(f.stem)
(OUT / "list.js").write_text(
    "window.LANGS = " + json.dumps({c: n for c, n in NAMES.items() if c in made}, ensure_ascii=False) + ";\n",
    encoding="utf-8",
)
print(len(made), "languages:", " ".join(c for c in NAMES if c in made))
print("\n".join(bad))
sys.exit(bool(bad))
