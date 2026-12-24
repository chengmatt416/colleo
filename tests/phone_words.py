"""The phone and iPad app in other languages, in a real browser engine: every screen is opened, and English that
was left over, or text that does not fit, is listed. Run by hand, like phone_motion.py:

    .venv/bin/python tests/phone_words.py FOLDER zh-Hant de ar
"""

import asyncio
import base64
import glob
import http.server
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import httpx
import phone_motion as pm
from PIL import Image
from websockets.asyncio.client import connect

SETTINGS = [
    dict(key="m", group="How it works", title="Input mode", kind="choice", value="drive",
         options=[dict(value="drive", title="Your mouse"), dict(value="bg", title="Background")]),
    dict(key="s", group="Safety", title="Smart safety check", note="Off: simple word rules decide what needs your OK.", kind="switch", value=True),
]  # fmt: skip
SCREENS = {
    "decide": "0",
    "list": "close(),at.view=null,go('p1')",
    "plan": "open('plan')",
    "chat": "open('chat')",
    "board": "open('board')",
    "settings": "open('settings')",
    "mac": "open('mac')",
    "teams": "teams()",
    "new project": "projectForm()",
    "new colleague": "colleagueForm()",
    "colleague": "colleagueForm(team().colleagues[1])",
    "merge": "mergeSheet(team().projects[0])",
    "language": "languages()",
    "animations": "animations()",
    "notifications": "notifications()",
    "draw": "sketch('p1')",
}
# Their own words, and names: the test's data is English on purpose.
OWN = {s for s in re.findall(r'"((?:[^"\\]|\\.)*)"', json.dumps([pm.DOCS, "iPhone", "Colleo", "Claude Code"]))}
LEFT = """(()=>{const seen=[],bad=[];const skip=(t)=>!/[A-Za-z]{3}/.test(t);
for(const e of document.querySelectorAll('body *')){if(e.closest('script,style')||!e.getClientRects().length)continue;
for(const n of e.childNodes)if(n.nodeType===3&&!skip(n.data))seen.push(n.data.trim());
for(const a of ['aria-label','placeholder','title','alt'])if(e.getAttribute(a)&&!skip(e.getAttribute(a)))seen.push(e.getAttribute(a));
if(['BUTTON','B','H1','H2'].includes(e.tagName)&&e.scrollWidth>e.clientWidth+2&&e.clientWidth&&getComputedStyle(e).textOverflow!=='ellipsis'&&getComputedStyle(e).display!=='inline')bad.push(e.textContent.slice(0,50))}
return JSON.stringify({seen,bad,wide:document.documentElement.scrollWidth-innerWidth})})()"""


async def main() -> None:
    out, codes = Path(sys.argv[1]), sys.argv[2:]
    out.mkdir(parents=True, exist_ok=True)
    exe = sorted(glob.glob(os.path.expanduser("~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell")))[-1]  # fmt: skip
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), pm.Pages)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    profile = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
    pr = subprocess.Popen(
        [exe, "--remote-debugging-port=0", f"--user-data-dir={profile.name}", "--hide-scrollbars", "about:blank"],
        stderr=subprocess.PIPE, text=True,
    )  # fmt: skip
    found = 0
    docs = pm.DOCS | {"settings": SETTINGS}
    try:
        while "ws://" not in (line := pr.stderr.readline()):
            pass
        base = "http://" + line.split("ws://")[1].split("/")[0]
        await asyncio.sleep(0.5)
        page = next(x for x in httpx.get(base + "/json").json() if x["type"] == "page")
        async with connect(page["webSocketDebuggerUrl"], max_size=1 << 26) as ws:
            n = 0

            async def c(method, **p):
                nonlocal n
                n += 1
                k = n
                await ws.send(json.dumps(dict(id=k, method=method, params=p)))
                while True:
                    r = json.loads(await asyncio.wait_for(ws.recv(), 15))
                    if r.get("method") == "Runtime.exceptionThrown":
                        print(
                            "ERROR", r["params"]["exceptionDetails"].get("exception", {}).get("description", "?")[:300]
                        )
                    if r.get("id") == k:
                        return r.get("result", r)

            async def js(e):
                r = await c("Runtime.evaluate", expression=e, awaitPromise=True, returnByValue=True)
                if "exceptionDetails" in r:
                    print("ERROR", e[:60], r["exceptionDetails"].get("exception", {}).get("description", "")[:200])
                return r["result"].get("value")

            await c("Runtime.enable")
            await c("Page.enable")
            await c("Page.addScriptToEvaluateOnNewDocument", source=pm.FAKE + f"window.DOCS={json.dumps(docs)};")
            for code in codes:
                shots, left = [], {}
                for w, h in ((390, 844), (1180, 820)):
                    await c("Emulation.setDeviceMetricsOverride", width=w, height=h, deviceScaleFactor=1, mobile=True)
                    await c("Page.navigate", url=f"http://127.0.0.1:{srv.server_port}/")
                    await asyncio.sleep(0.3)
                    await js(f"localStorage.clear();localStorage.lang={json.dumps(code)};localStorage.feel='calm'")
                    await c("Page.navigate", url=f"http://127.0.0.1:{srv.server_port}/")
                    await asyncio.sleep(0.9)
                    for name, go in SCREENS.items():
                        if name == "list":  # the question has had its picture
                            quiet = {
                                "t": "put",
                                "key": "project:p1",
                                "value": pm.plan({0, 1}, {"mia": 2, "ines": 3}, asks=()),
                            }
                            await js(f"say({json.dumps(quiet)})")
                            await asyncio.sleep(0.4)
                        await js(f"$('.sheet,.draw,.decide')&&close(),{go},0")
                        await asyncio.sleep(0.5)
                        got = json.loads(await js(LEFT))
                        for t in (re.sub("[\u2068\u2069]", "", x) for x in got["seen"]):
                            if re.search(r"[A-Za-z]{3,} [A-Za-z]{2,}", t) or t in KEYS:
                                if t not in OWN and t not in KEPT.get(code, set()):
                                    left.setdefault(t, f"{name} {w}")
                        for t in got["bad"]:
                            left.setdefault(f"does not fit: {t}", f"{name} {w}")
                        if got["wide"] > 0:
                            left[f"page is {got['wide']} px too wide"] = f"{name} {w}"
                        r = await c("Page.captureScreenshot", format="png")
                        shots.append(Image.open(io.BytesIO(base64.b64decode(r["data"]))).convert("RGB"))
                small, big = shots[: len(SCREENS)], shots[len(SCREENS) :]
                for kind, group, (w, h), wide in (("phone", small, (300, 650), 7), ("ipad", big, (590, 410), 4)):
                    sheet = Image.new("RGB", ((w + 8) * wide, (h + 8) * -(-len(group) // wide)), "#888")
                    for i, im in enumerate(group):
                        sheet.paste(im.resize((w, h)), ((i % wide) * (w + 8), i // wide * (h + 8)))
                    sheet.save(out / f"{kind}-{code}.png")
                found += len(left)
                print(f"{code}: {len(left)} to look at")
                for t, where in left.items():
                    print(f"   {where}: {t[:110]!r}")
    finally:
        pr.kill()
        pr.wait()
        profile.cleanup()
        srv.shutdown()
    sys.exit(bool(found))


rows = {r.split("\t")[0]: json.loads(r.split("\t")[1]) for r in (pm.W / "words.txt").read_text().splitlines()}
KEYS = set(rows["en"])
KEPT = {c: {b for a, b in zip(rows["en"], r) if a == b} | set(r) if c not in ("zh-Hant", "zh-Hans", "ja", "ko", "ar") else
        {b for a, b in zip(rows["en"], r) if a == b} for c, r in rows.items()}  # fmt: skip
if __name__ == "__main__":
    asyncio.run(main())
