"""Fill in missing translations with AGY (its official command line, headless), a batch at a time.

    scripts/translate.py app nl sv          src/colleo/lang/src/<code>.txt
    scripts/translate.py site nl sv         the same for the website's list

Finished lines are kept in <folder>/.cache/<code>.json, so it can be stopped and started again, and a changed
English sentence is the only one that is asked again. Lines that lose a name, a command or a changing part are
asked again and never written.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import words

ROOT = Path(__file__).resolve().parents[1]
MODEL = os.environ.get("COLLEO_TRANSLATE_MODEL", "gemini-4-hydrogen-low")
BATCH = int(os.environ.get("COLLEO_TRANSLATE_BATCH", "220"))
LISTS = {"app": ROOT / "src/colleo/lang", "site": ROOT / "scripts/site_lang"}
NAMES = {
    "zh-Hans": "Simplified Chinese as used in mainland China",
    "zh-Hant": "Traditional Chinese as used in Taiwan",
    "ja": "Japanese",
    "ko": "Korean",
    "es": "Spanish (neutral)",
    "pt-BR": "Brazilian Portuguese",
    "fr": "French",
    "de": "German",
    "it": "Italian",
    "nl": "Dutch",
    "sv": "Swedish",
    "da": "Danish",
    "nb": "Norwegian Bokmål",
    "fi": "Finnish",
    "pl": "Polish",
    "cs": "Czech",
    "hu": "Hungarian",
    "ro": "Romanian",
    "el": "Greek",
    "tr": "Turkish",
    "ru": "Russian",
    "uk": "Ukrainian",
    "ar": "Modern Standard Arabic",
    "he": "Hebrew",
    "fa": "Persian",
    "hi": "Hindi",
    "bn": "Bengali",
    "id": "Indonesian",
    "ms": "Malay",
    "vi": "Vietnamese",
    "th": "Thai",
    "fil": "Filipino",
}
BRANDS = re.compile(
    r"Colleo|ChatGPT|OpenAI|Anthropic|Claude Code|Claude|Codex|Cursor|OpenRouter|Cloudflare|GitHub|Ollama|Cedar|Delta|AGY|Antigravity|Gemini|"
    r"Hugging Face|Finder|iPad|iPhone|macOS|\bMac\b|\bEsc\b|\bAPI\b|\{[a-z]\w*\}|--stt|--?\w+ -nP"
)
# Czech and Polish give these names an ending: "na iPhonie", "tym Makiem".
BENDS = ("iPhone", "Mac", "Ollama")
ASK = """Translate the interface texts of Colleo into {name}. Colleo is a Mac app: AI "colleagues" work on the user's projects, \
the user is the boss. Its places: Dashboard, Board (a pin board), Stage (live view of a colleague's work), island (small bar at the \
camera notch), sticky note, quick call, meeting, walkie-talkie. "Brain" is the app's background program. "Drive", "Background", \
"Guide", "Dry run" are its modes. "Plan" is a work plan, or a paid subscription when it is about ChatGPT, Claude, Antigravity or Colleo.

Rules:
- Natural, short and simple, like Apple's own {name} texts. Friendly, not stiff. Buttons stay short.
- Use the names macOS itself uses in {name} for its settings and permissions.
- Keep exactly as they are: {{0}}, {{1}}, {{name}}, product names (Colleo, ChatGPT, Claude Code, AGY, Codex, Mac, iPad, Esc, API ...), \
commands, web addresses, file paths, keyboard symbols and \\n.
- "{{0}} project{{1}}": {{1}} is only the English plural ending. Leave it out and write what suits any number.
- Never add, explain or leave out anything. Do not use tools. Do not open files.

Answer with one JSON object only: the same numbers as keys, the {name} text as values.

{texts}"""


def whole(en: str, to) -> bool:
    if (
        not isinstance(to, str)
        or not to.strip()
        or "\n" in to
        or words.damaged(en, to)
        or to.count("\\n") != en.count("\\n")
    ):
        return False
    # "Macs" and "Macens" are fine: the name is still there.
    return all((b[:-1] if b in BENDS else b) in to for b in BRANDS.findall(en)) and len(to) < 60 + 4 * len(en)


def ask(name: str, texts: dict[str, str]) -> dict:
    prompt = ASK.format(name=name, texts=json.dumps(texts, ensure_ascii=False, indent=0))
    with tempfile.TemporaryDirectory() as empty:  # nothing of the project in reach
        try:
            r = subprocess.run(
                ["agy", "-p", prompt, "--model", MODEL, "--mode", "plan", "--sandbox", "--output-format", "text"],
                cwd=empty,
                capture_output=True,
                text=True,
                timeout=240,
                stdin=subprocess.DEVNULL,
            )
        except subprocess.TimeoutExpired:
            return {}
    a, b = r.stdout.find("{"), r.stdout.rfind("}")
    try:
        return json.loads(r.stdout[a : b + 1])
    except ValueError:
        print("no answer:", (r.stderr or r.stdout).strip()[:200], file=sys.stderr)
        return {}


def run(which: str, code: str) -> str:
    folder = LISTS[which]
    keys = (folder / "en.txt").read_text(encoding="utf-8").splitlines()
    store = folder / ".cache" / f"{code}.json"
    store.parent.mkdir(exist_ok=True)
    done = json.loads(store.read_text(encoding="utf-8")) if store.exists() else {}
    out = folder / "src" / f"{code}.txt"
    if not done and out.exists():  # lines written by hand stay
        old = [x for x in out.read_text(encoding="utf-8").splitlines() if not re.fullmatch(r"#\d+", x)]
        done = dict(zip(keys, old))
    for size in (BATCH, BATCH, 40, 12):
        todo = [k for k in dict.fromkeys(keys) if k not in done]
        parts = [todo[i : i + size] for i in range(0, len(todo), size)]
        for part in parts:
            got = ask(NAMES[code], {str(i): k for i, k in enumerate(part, 1)})
            got = {n: v.strip().replace("\n", "\\n") if isinstance(v, str) else v for n, v in got.items()}
            done |= {k: got[str(i)] for i, k in enumerate(part, 1) if whole(k, got.get(str(i)))}
            store.write_text(json.dumps(done, ensure_ascii=False, indent=0), encoding="utf-8")
    left = [k for k in keys if k not in done]
    if left:
        return f"{code}: {len(left)} left: {left[:4]}"
    out.write_text(
        "".join((f"#{n}\n" if n % 20 == 1 else "") + done[k] + "\n" for n, k in enumerate(keys, 1)), encoding="utf-8"
    )
    return f"{code}: done"


if __name__ == "__main__":
    with ThreadPoolExecutor(int(os.environ.get("COLLEO_TRANSLATE_LANES", "4"))) as pool:
        for line in pool.map(lambda c: run(sys.argv[1], c), sys.argv[2:]):
            print(line, flush=True)
