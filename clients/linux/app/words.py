"""The app's words in the person's language, as in the Mac app (app/Sources/ColleoCore/Words.swift).

The code is written in English; a sentence is looked up when it is shown. The
lists are the Mac app's own (`src/colleo/lang/<code>.json`, English to
translation, `{0}` for a part that changes), so both say the same thing. Where
such a sentence says "Mac", this one says "computer".
"""

import json
import locale
import os
import re
import time
from pathlib import Path

NAMES = [
    ("en", "English"), ("zh-Hant", "繁體中文"), ("zh-Hans", "简体中文"), ("ja", "日本語"), ("ko", "한국어"),
    ("es", "Español"), ("pt-BR", "Português (Brasil)"), ("fr", "Français"), ("de", "Deutsch"), ("it", "Italiano"),
    ("nl", "Nederlands"), ("sv", "Svenska"), ("da", "Dansk"), ("nb", "Norsk"), ("fi", "Suomi"), ("pl", "Polski"),
    ("cs", "Čeština"), ("hu", "Magyar"), ("ro", "Română"), ("el", "Ελληνικά"), ("tr", "Türkçe"), ("ru", "Русский"),
    ("uk", "Українська"), ("ar", "العربية"), ("he", "עברית"), ("fa", "فارسی"), ("hi", "हिन्दी"), ("bn", "বাংলা"),
    ("id", "Bahasa Indonesia"), ("ms", "Bahasa Melayu"), ("vi", "Tiếng Việt"), ("th", "ไทย"), ("fil", "Filipino"),
]  # fmt: skip
RIGHT_TO_LEFT = ("ar", "he", "fa")
# What the Mac app calls the computer it runs on. Other languages say "PC",
# which bends like "Mac" does.
COMPUTER = {
    "en": (("this Mac", "this computer"), ("your Mac", "your computer"), ("the Mac", "the computer"), ("Mac", "computer")),
    "zh-Hant": (("這台 Mac ", "這台電腦"), ("這台 Mac", "這台電腦"), ("你的 Mac ", "你的電腦"), ("你的 Mac", "你的電腦"), (" Mac ", "電腦"), (" Mac", "電腦"), ("Mac ", "電腦"), ("Mac", "電腦")),
    "zh-Hans": (("这台 Mac ", "这台电脑"), ("这台 Mac", "这台电脑"), ("你的 Mac ", "你的电脑"), ("你的 Mac", "你的电脑"), (" Mac ", "电脑"), (" Mac", "电脑"), ("Mac ", "电脑"), ("Mac", "电脑")),
}  # fmt: skip


def computer(code):
    return COMPUTER.get(code, (("Mac", "PC"),))


def for_team_page(script, code):
    """The phone app's script for this computer: in the app's language, and saying what it runs on."""
    look = "function tr(text) {"
    if look not in script:
        return script
    script = script.replace(look, "function trMac(text) {", 1)
    return (
        script
        + f"""
function tr(text) {{
  const out = trMac(text);
  return typeof out === "string" ? {json.dumps(computer(code))}.reduce((t, [mac, own]) => t.replaceAll(mac, own), out) : out;
}}
"""
    ).replace('"use strict";', f'"use strict";\nlocalStorage.lang = {json.dumps(code)};', 1)


def pick(chosen, preferred, have):
    """The person's choice when there is a list for it, or the first of the system's languages that has one."""
    for want in [*filter(None, [chosen]), *preferred]:
        w = want.replace("_", "-").split(".")[0].lower()
        two = w.split("-")[0]
        if two == "zh":
            code = "zh-Hant" if any(x in w for x in ("hant", "tw", "hk", "mo")) else "zh-Hans"
        else:
            code = {"no": "nb", "nn": "nb", "iw": "he", "in": "id", "tl": "fil", "pt": "pt-BR"}.get(two, two)
        if code == "en" or code in have:
            return code
    return "en"


def system_languages(env=os.environ):
    out = [x for x in env.get("LANGUAGE", "").split(":") if x]
    out += [env[k] for k in ("LC_ALL", "LC_MESSAGES", "LANG") if env.get(k)]
    try:
        out.append(locale.getlocale()[0] or "")
    except ValueError:
        pass
    return [x for x in out if x and x not in ("C", "POSIX") and not x.startswith("C.")]


class Words:
    def __init__(self, code="en", folders=()):
        """`folders`: where `<code>.json` lists are; a later folder adds to the earlier ones."""
        self.code = code
        self.exact = {}
        for folder in folders if code != "en" else ():
            try:
                self.exact.update(json.loads((Path(folder) / f"{code}.json").read_text(encoding="utf-8")))
            except (OSError, ValueError):
                pass
        self._patterns = []
        for english, own in self.exact.items():
            if "{0}" not in english:
                continue
            letters = sum(c.isalpha() for c in re.sub(r"\{\d\}", "", english))
            if letters >= 8:  # fewer would catch text that somebody else wrote
                parts = re.split(r"\{\d\}", english)
                self._patterns.append((letters, re.compile("(.+?)".join(map(re.escape, parts)), re.S), own))
        self._patterns.sort(key=lambda p: -p[0])

    def here(self, text):
        for mac, own in computer(self.code):
            text = text.replace(mac, own)
        return text

    def look(self, text):
        """The translation, still naming the Mac; None when there is none."""
        if text in self.exact:
            return self.exact[text]
        for _, pattern, own in self._patterns:
            if len(text) <= 600 and (m := pattern.fullmatch(text)):
                return re.sub(r"\{(\d)\}", lambda n: m[int(n[1]) + 1] if int(n[1]) < len(m.groups()) else "", own)
        return None

    def __call__(self, text, *parts):
        """`text` in the person's language, its `{0}`, `{1}` filled with `parts`."""
        out = self.exact.get(text, text) if parts else (self.look(text) or text)
        out = self.here(out)
        return re.sub(r"\{(\d)\}", lambda n: str(parts[int(n[1])]) if int(n[1]) < len(parts) else n[0], out)

    def day(self, when):
        """A day without its year, "30 Dec"."""
        t = time.localtime(when)
        if self.code in ("zh-Hant", "zh-Hans", "ja"):
            return f"{t.tm_mon}月{t.tm_mday}日"
        if self.code == "ko":
            return f"{t.tm_mon}월 {t.tm_mday}일"
        return time.strftime("%-d %b", t)

    def table(self):
        """English to what is shown, for the pages. Only sentences that change."""
        return {k: self.here(v) for k, v in self.exact.items()}
