"""Write the fingerprints of the phone app that the server hands out: into the
Mac app (src/colleo/phone/pages.json) and the public list (hosted/pages.json).
Older ones stay on the list. Run before every deploy: python hosted/pages.py"""

import hashlib
import json
from pathlib import Path

HERE = Path(__file__).parent
WORKER = HERE.parent / "src/colleo/phone/worker"
page = (
    (WORKER / "app.html")
    .read_text(encoding="utf-8")
    .replace('<script src="/app.js">', '<script src="/link.js"></script>\n<script src="/app.js">')
)
assert "/link.js" in page
now = {
    "/app": page.encode(),
    "/app.js": (WORKER / "app.js.txt").read_bytes(),
    "/link.js": (HERE / "app/link.js.txt").read_bytes(),
    "/sw.js": (HERE / "app/sw.js.txt").read_bytes(),
    "/words.txt": (WORKER / "words.txt").read_bytes(),
    "/app.css": (WORKER / "app.css").read_bytes(),
}
public = HERE / "pages.json"
listed = json.loads(public.read_text(encoding="utf-8")) if public.exists() else {}
for path, body in now.items():
    h = hashlib.sha256(body).hexdigest()
    listed[path] = [h, *[x for x in listed.get(path, []) if x != h]]
for f in (public, HERE.parent / "src/colleo/phone/pages.json"):
    f.write_text(json.dumps(listed, indent=1) + "\n", encoding="utf-8")
