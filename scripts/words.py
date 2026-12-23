"""The sentences people see, and whether every language has them.

    scripts/words.py list            every English sentence in the Mac app, one per line, {0} for a part that changes
    scripts/words.py permissions Colleo.app   the questions macOS asks for the app, in every language
    scripts/words.py build           src/colleo/lang/<code>.json from en.txt and src/<code>.txt
    scripts/words.py check           sentences in the app that no list knows, and damaged or missing translations

A translation (src/<code>.txt) has the same lines as en.txt; "#21" before a line says: this is line 21.

The app looks its text up when it is drawn (app/Sources/ColleoCore/Words.swift), so the source stays plain English.
"""

import ast
import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LANG = ROOT / "src/colleo/lang"
PHONE = ROOT / "src/colleo/phone/worker/words.txt"
SKIP_FILES = re.compile(
    r"SelfTest|Shots|Render|Bench|Words\.swift|colleo-client|colleo-webkit|FixtureApp|DiagnosticReport|DrawGeometry|OpenTarget|SecureFieldMask|Theme\.swift|ApplicationNames"
)
SKIP_LINE = re.compile(
    r"^\s*//|\b(log|print|NSLog|fatalError|precondition|assert|debugPrint|Regex|NSRegularExpression|hasPrefix|hasSuffix|contains|forKey|identifier|systemName|systemImage: \"|case let)\b\s*\("
)


def literals(text: str):
    """(position, value) of each string literal; pieces joined with + count as one. \\(x) becomes {n}."""
    i, n = 0, len(text)
    out = []
    while i < n:
        if text.startswith("//", i):
            i = text.find("\n", i) if "\n" in text[i:] else n
            continue
        if text.startswith('"""', i):
            i = text.find('"""', i + 3) + 3
            continue
        if text[i] != '"' or text[i - 1] == "#":
            i += 1
            continue
        start, i, val, holes = i, i + 1, "", 0
        while i < n and text[i] != '"':
            if text.startswith("\\(", i):
                depth, i = 1, i + 2
                while depth and i < n:
                    if text[i] == '"':  # a string inside the hole
                        i += 1
                        while text[i] != '"':
                            i += 2 if text[i] == "\\" else 1
                    depth += {"(": 1, ")": -1}.get(text[i], 0)
                    i += 1
                val += f"\0{holes}\0"
                holes += 1
            elif text[i] == "\\":
                u = re.match(r"\\u\{([0-9A-Fa-f]+)\}", text[i:])
                val += chr(int(u[1], 16)) if u else {"n": "\n", "t": "\t"}.get(text[i + 1], text[i + 1])
                i += len(u[0]) if u else 2
            else:
                val += text[i]
                i += 1
        i += 1
        if out and re.fullmatch(r"\s*\+\s*", text[out[-1][1] : start]):
            s, _, before = out.pop()
            out.append((s, i, before + val))
        else:
            out.append((start, i, val))
    for s, _, v in out:
        count = iter(range(99))
        yield s, re.sub(r"\0\d+\0", lambda _, count=count: f"{{{next(count)}}}", v)


def app_sentences(only: str = "") -> dict[str, str]:
    found: dict[str, str] = {}
    for f in sorted((ROOT / "app/Sources").rglob("*.swift")):
        if SKIP_FILES.search(f.as_posix()) or only not in f.name:
            continue
        text = f.read_text(encoding="utf-8")
        for pos, v in literals(text):
            v = v.strip(" ")  # " Turn it on here." follows another sentence
            line = text[text.rfind("\n", 0, pos) + 1 : text.find("\n", pos)]
            words = re.sub(r"\{\d+\}", "", v)
            if SKIP_LINE.search(line) or not re.search(r"[A-Za-z]{2}", words) or "\n\n" in v:
                continue
            if (
                not re.match(r"[A-Z“{…$]|\d+\. [A-Z]|macOS |[a-z]+ ", v)
                or re.fullmatch(r"[\w.:/@+=\-]*[_./:@=][\w.:/@+=\-{}]*", v)
                or re.search(r"[<\\]|->|=>|\$\{|^\w+ =|https?://\S+$|=\{\d\}|%[@dls.]|^[a-z]+ -", v)
            ):
                continue
            if re.fullmatch(r"[a-z]+", v) or re.fullmatch(r"[A-Z][a-z]+[A-Z]\w*", v):
                continue
            found.setdefault(v, f"{f.name}:{text.count(chr(10), 0, pos) + 1}")
    return found


def js_literals(text: str, i: int = 0, end: str | None = None):
    """The value of each string in JavaScript; ${x} becomes {n}. Returns (values, position after `end`)."""
    out, n, depth, code = [], len(text), 0, ""
    while i < n:
        c = text[i]
        if end and c == "}" and not depth:
            return out, i + 1
        depth += {"{": 1, "}": -1}.get(c, 0)
        if text.startswith("//", i) and not code.endswith(":"):
            i = (text.find("\n", i) + 1 or n + 1) - 1
            continue
        if text.startswith("/*", i):
            i = text.find("*/", i) + 2
            continue
        if c == "/" and re.search(r"[(,=:\[!&|?{};]$", code.rstrip()):  # a regular expression
            i += 1
            inside = False
            while text[i] != "/" or inside:
                inside = {"[": True, "]": False}.get(text[i], inside)
                i += 2 if text[i] == "\\" else 1
            i, code = i + 1, code + "/"
            continue
        if c not in "\"'`":
            i, code = i + 1, code[-20:] + c
            continue
        i, val, holes = i + 1, "", 0
        while text[i] != c:
            if c == "`" and text.startswith("${", i):
                more, i = js_literals(text, i + 2, "}")
                out += more
                val += f"{{{holes}}}"
                holes += 1
            elif text[i] == "\\":
                val += {"n": "\n"}.get(text[i + 1], text[i + 1])
                i += 2
            else:
                val += text[i]
                i += 1
        out.append(val)
        i, code = i + 1, code + '"'
    return out, i


def shown(v: str) -> bool:
    """Does this string look like something a person reads?"""
    words = re.sub(r"\{\d+\}", "", v)
    if not re.search(r"[A-Za-z]{2}", words) or not re.match(r"[A-Z“{…]|[a-z]+ [a-z]+ ", v) or "\n" in v:
        return False
    if re.fullmatch(r"\S*[_/:@=#.]\S*", v) or re.fullmatch(r"[A-Z][a-z]+[A-Z]\w*|[A-Z\d -]+", v):
        return False
    return not re.search(r"[<>;=\\]|https?://|px\b|\{\d\}(px|%(?! done)|deg|ms|rad)|^\w+: |\)$|^M\d|^[A-Z][a-z]+-", v)


def phone_sentences() -> dict[str, str]:
    """The phone app, its servers, and the settings that the Mac app sends to it."""
    found: dict[str, str] = {}
    worker = ROOT / "src/colleo/phone/worker"
    for f in (
        worker / "app.js.txt",
        worker / "index.js",
        worker / "room.js",
        ROOT / "hosted/app/link.js.txt",
        ROOT / "hosted/src/index.js",
        ROOT / "hosted/src/room.js",
    ):
        for v in js_literals(f.read_text(encoding="utf-8"))[0]:
            v = v.strip(" ")
            if shown(v):
                found.setdefault(v, f.name)
    # The account pages are HTML: what stands between two tags is one sentence.
    for f in (ROOT / "hosted/src/account.js", ROOT / "hosted/src/pages.js", ROOT / "hosted/src/polar.js"):
        for v in js_literals(f.read_text(encoding="utf-8"))[0]:
            for part in re.split(r"<[^>]*>", v) if re.search(r"</?[a-z]", v) else [v]:
                count = iter(range(99))
                s = re.sub(r"\{\d+\}", lambda _, count=count: f"{{{next(count)}}}", part.replace("&amp;", "&").strip())
                if shown(s) and re.search(r"[a-z]{2}", s):
                    found.setdefault(s, f.name)
    return found


def brain_sentences() -> dict[str, str]:
    """What the background program says to a person: errors and messages, not its instructions for models."""
    found: dict[str, str] = {}
    for f in sorted((ROOT / "src/colleo").rglob("*.py")):
        if not re.search(r"/(server|team|phone)/", f.as_posix()) and f.name not in ("errors.py",):
            continue
        tree = ast.parse(f.read_text(encoding="utf-8"))
        for node in ast.walk(tree):
            parts: list[ast.expr] = []
            if isinstance(node, ast.Call):
                name = getattr(node.func, "attr", getattr(node.func, "id", ""))
                if re.search(
                    r"Error|Refused|Problem|Exception|Stop$|^(fail|error|refuse|toast|notify|banner|_error|_fail|_refuse|_say_error|narrate|label)$",
                    name,
                ):
                    parts += node.args
                parts += [
                    k.value
                    for k in node.keywords
                    if k.arg in ("error", "message", "label", "why", "body", "detail", "hint", "reason")
                ]
            elif isinstance(node, ast.Dict):
                parts += [
                    v
                    for k, v in zip(node.keys, node.values)
                    if isinstance(k, ast.Constant)
                    and k.value in ("error", "message", "label", "why", "body", "note", "hint")
                ]
            for p in parts:
                for x in ast.walk(p):
                    if isinstance(x, ast.JoinedStr):
                        count = iter(range(99))
                        v = "".join(
                            str(y.value) if isinstance(y, ast.Constant) else f"{{{next(count)}}}" for y in x.values
                        )
                    elif isinstance(x, ast.Constant) and isinstance(x.value, str):
                        v = x.value
                    else:
                        continue
                    v = v.strip(" ")
                    if shown(v) and " " in v and len(v) < 300:
                        found.setdefault(v, f"{f.name}:{x.lineno}")
    # A piece of an f-string is also found on its own: only the whole one counts.
    whole = [k for k in found if "{0}" in k]
    return {k: w for k, w in found.items() if not any(k != o and k in o for o in whole)}


def master() -> list[str]:
    return [x.replace("\\n", "\n") for x in (LANG / "en.txt").read_text(encoding="utf-8").splitlines()]


def damaged(en: str, to: str) -> bool:
    """A name, address or changing part got lost. An ending like the "s" of "{0} project{1}" may be left out."""
    marks = re.findall(r"\{\d+\}", en)
    if not to.strip() or [m for m in re.findall(r"\{\d+\}", to) if m not in marks]:
        return True
    lost = [m for m in marks if m not in to and not re.search(r"[a-z]" + re.escape(m) + r"( |$|\.)", en)]
    keep = r"https?://\S+|~/[\w./]*\w|make app|chmod 700|codex login|agy login|ollama pull|openrouter\.ai/keys|⌃Space"
    return bool(lost) or sorted(set(re.findall(keep, en))) != sorted(set(re.findall(keep, to)))


def read(f: Path) -> tuple[list[str], list[str]]:
    lines: list[str] = []
    bad: list[str] = []
    for raw in f.read_text(encoding="utf-8").splitlines():
        if m := re.fullmatch(r"#(\d+)", raw):
            if int(m[1]) != len(lines) + 1:
                bad.append(f"{f.name}: #{m[1]} is line {len(lines) + 1}")
        else:
            lines.append(raw.replace("\\n", "\n"))
    return lines, bad


def build() -> list[str]:
    keys, bad = master(), []
    made: dict[str, dict[str, str]] = {}
    for f in sorted((LANG / "src").glob("*.txt")):
        lines, off = read(f)
        bad += off
        if len(lines) != len(keys):
            bad.append(f"{f.name}: {len(lines)} lines, en.txt has {len(keys)}")
            continue
        bad += [f"{f.name}:{n}: {k!r} -> {v!r}" for n, (k, v) in enumerate(zip(keys, lines), 1) if damaged(k, v)]
        made[f.stem] = dict(zip(keys, lines))
        (LANG / f"{f.stem}.json").write_text(
            json.dumps(dict(zip(keys, lines)), ensure_ascii=False, indent=0) + "\n", encoding="utf-8"
        )
    # The phone gets one small file: its own sentences, English first, then every language in the same order.
    mine = {*phone_sentences(), *brain_sentences(), *app_sentences(only="PhoneSettings.swift")}
    few = [k for k in keys if k in mine]
    rows = {"en": few} | {c: [m[k] for k in few] for c, m in made.items()}
    PHONE.write_text(
        "".join(f"{c}\t{json.dumps(r, ensure_ascii=False, separators=(',', ':'))}\n" for c, r in rows.items()),
        encoding="utf-8",
    )
    return bad


def permission_texts() -> dict[str, str]:
    """What macOS shows when it asks for the microphone, the screen and so on: {key in Info.plist: English}."""
    plist = plistlib.loads((ROOT / "app/Resources/Colleo-Info.plist").read_bytes())
    return {k: v for k, v in plist.items() if k.endswith("UsageDescription")}


def permissions(app: Path) -> None:
    """Put them into a built app in every language: Contents/Resources/<code>.lproj/InfoPlist.strings."""
    texts = permission_texts()
    for f in sorted(LANG.glob("*.json")):
        said = json.loads(f.read_text(encoding="utf-8"))
        folder = app / "Contents/Resources" / f"{f.stem}.lproj"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "InfoPlist.strings").write_bytes(plistlib.dumps({k: said[v] for k, v in texts.items()}))


def check() -> list[str]:
    known = set(master()) | {
        x.replace("\\n", "\n") for x in (LANG / "not-shown.txt").read_text(encoding="utf-8").splitlines()
    }
    bad = [
        f"new sentence, add it to en.txt or not-shown.txt: {k!r} ({w})"
        for k, w in (
            app_sentences()
            | phone_sentences()
            | brain_sentences()
            | dict.fromkeys(permission_texts().values(), "Info.plist")
        ).items()
        if k not in known
    ]
    before = {f: f.read_text(encoding="utf-8") for f in [*LANG.glob("*.json"), PHONE]}
    bad += build()
    return bad + [
        f"{f.name} is not up to date: run scripts/words.py build"
        for f, t in before.items()
        if f.read_text(encoding="utf-8") != t
    ]


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "check"
    if what == "permissions":
        permissions(Path(sys.argv[2]))
    elif what == "list":
        for k, where in app_sentences().items():
            print(where, "|", k.replace("\n", "\\n"))
    else:
        out = build() if what == "build" else check()
        print("\n".join(out) or f"words: ok, {len(master())} sentences, {len(list(LANG.glob('*.json')))} languages")
        sys.exit(bool(out))
