"""Colleo's own server as people meet it: a real browser signs up, pays and
pairs as a phone; the real Mac code answers; the seal, the plans and the
budget of the included AI are tried. Google, Polar and OpenRouter are played
here. Run by hand; it needs node, wrangler and Playwright's headless Chromium.

    .venv/bin/python tests/hosted_live.py [folder for pictures] [--closed: before payment is connected] [--wide]
"""

import asyncio
import base64
import glob
import hashlib
import hmac
import http.server
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httpx
import pytest
from websockets.asyncio.client import connect

ROOT = Path(__file__).parent.parent
sys.path[:0] = [str(ROOT / "src"), str(ROOT / "tests")]
from colleo.phone import hosted, link  # noqa: E402
from test_team_server import DRAFT, Brain, World, connected  # noqa: E402

PORT, FAKE = 8790, 8791
BASE = f"http://localhost:{PORT}"
SEEN = {"person": "1", "plans": {}, "ai": [], "cost": 0.0001, "ended": []}
CLOSED = "--closed" in sys.argv and not sys.argv.remove("--closed")  # before payment is connected
WIDE = "--wide" in sys.argv and not sys.argv.remove("--wide")
HOOK = "whsec_" + base64.b64encode(b"k" * 32).decode()


def part(d):
    return base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")


class Others(http.server.BaseHTTPRequestHandler):
    """Google's token endpoint, Polar's API and OpenRouter."""

    def answer(self, d, status=200, kind="application/json"):
        body = d if isinstance(d, bytes) else json.dumps(d).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        text = self.rfile.read(int(self.headers["Content-Length"] or 0)).decode()
        if self.path == "/token":
            q = parse_qs(text)
            who, nonce = q["code"][0].split("~")
            assert q["code_verifier"] and q["client_secret"] == ["gs"]
            return self.answer(
                {
                    "id_token": f"x.{part({'iss': 'https://accounts.google.com', 'aud': 'gid', 'sub': who, 'nonce': nonce, 'exp': time.time() + 60, 'email': f'p{who}@example.com', 'email_verified': True, 'name': 'Ada Test'})}.x"
                }
            )
        d = json.loads(text)
        if self.path == "/v1/checkouts/":
            SEEN["wants"] = (d["external_customer_id"], d["products"][0])
            return self.answer({"url": "https://polar.sh/checkout/1"}, 201)
        if self.path == "/ai":
            SEEN["ai"].append(d)
            usage = {"prompt_tokens": 10, "completion_tokens": 5, "cost": SEEN["cost"]}
            if d.get("stream"):
                return self.answer(
                    f'data: {{"choices":[{{"delta":{{"content":"hi"}}}}]}}\n\ndata: {json.dumps({"choices": [], "usage": usage})}\n\ndata: [DONE]\n\n'.encode(),
                    kind="text/event-stream",
                )
            return self.answer({"choices": [{"message": {"role": "assistant", "content": "hi"}}], "usage": usage})
        self.answer({}, 404)

    def do_GET(self):
        m = re.match(r"/v1/customers/external/(\w+)/state", self.path)
        if m and m[1] in SEEN["plans"]:
            now = time.time()
            at = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))  # noqa: E731
            return self.answer(
                {
                    "active_subscriptions": [
                        {
                            "id": f"s-{p}",
                            "product_id": p,
                            "current_period_start": at(now - 60),
                            "current_period_end": at(now + 30 * 86400),
                        }
                        for p in SEEN["plans"][m[1]]
                    ]
                }
            )
        self.answer({}, 404)

    def do_DELETE(self):
        SEEN["ended"].append(self.path)
        self.answer({})

    def log_message(self, *a):
        pass


def ok(what, good, got=""):
    print(("ok   " if good else "FAIL ") + what, "" if good else got)
    ok.bad += not good


ok.bad = 0


def totp(key, step=0):
    k = base64.b32decode(key + "=" * (-len(key) % 8))
    h = hmac.digest(k, (int(time.time() // 30) + step).to_bytes(8, "big"), "sha1")
    o = h[19] & 15
    return f"{(int.from_bytes(h[o : o + 4], 'big') & 0x7FFFFFFF) % 10**6:06d}"


def configure(tmp):
    text = re.sub(r"^\s*//.*$", "", (ROOT / "hosted/wrangler.jsonc").read_text(), flags=re.M)
    c = json.loads(text)
    for k in ("routes", "workers_dev", "preview_urls", "triggers"):
        c.pop(k, None)
    o = f"http://localhost:{FAKE}"
    c["d1_databases"][0]["database_id"] = "test"
    c["ratelimits"][0]["simple"]["limit"] = 1000
    c["vars"] = {
        "APP_URL": BASE,
        "POLAR_API": o,
        "POLAR_SERVER": "ps",
        "POLAR_AI": "pa",
        "POLAR_BOTH": "pb",
        "GOOGLE_TOKEN": o + "/token",
        "OPENROUTER": o + "/ai",
        "SEAL_KEY": base64.urlsafe_b64encode(b"s" * 32).decode().rstrip("="),
        "GOOGLE_CLIENT_ID": "gid",
        "GOOGLE_CLIENT_SECRET": "gs",
        "POLAR_TOKEN": "" if CLOSED else "pt",
        "POLAR_WEBHOOK_SECRET": HOOK,
        "OPENROUTER_KEY": "ok",
        "AI_OPEN": "yes",
    }
    f = ROOT / "hosted/wrangler.test.json"
    f.write_text(json.dumps(c))
    run = ["wrangler", "-c", str(f)]
    subprocess.run(
        [
            "wrangler",
            "d1",
            "execute",
            "colleo",
            "--local",
            "--persist-to",
            tmp,
            "-c",
            str(f),
            "--file",
            str(ROOT / "hosted/schema.sql"),
        ],
        cwd=ROOT / "hosted",
        check=True,
        capture_output=True,
    )
    return subprocess.Popen(
        [run[0], "dev", "-c", str(f), "--port", str(PORT), "--persist-to", tmp],
        cwd=ROOT / "hosted",
        stdout=open(f"{tmp}/dev.log", "w"),
        stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL,
        start_new_session=True,
    )


async def soon(f, seconds=8):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        r = f()
        r = await r if asyncio.iscoroutine(r) else r
        if r:
            return r
        await asyncio.sleep(0.1)
    return None


class Tab:
    """One browser page, told what to do over Chrome's own line."""

    def __init__(self, ws):
        self.ws, self.n, self.waits, self.errors = ws, 0, {}, []

    async def c(self, method, **p):
        self.n += 1
        f = self.waits[self.n] = asyncio.get_running_loop().create_future()
        await self.ws.send(json.dumps({"id": self.n, "method": method, "params": p}))
        return await asyncio.wait_for(f, 20)

    async def listen(self):
        async for raw in self.ws:
            m = json.loads(raw)
            if "id" in m:
                self.waits.pop(m["id"]).set_result(m.get("result") or m)
            elif m["method"] == "Runtime.exceptionThrown":
                self.errors.append(m["params"]["exceptionDetails"].get("exception", {}).get("description", "")[:300])
            elif m["method"] == "Runtime.consoleAPICalled" and m["params"]["type"] in ("error", "warning"):
                self.errors.append(str([a.get("value") or a.get("description") for a in m["params"]["args"]])[:300])
            elif m["method"] == "Fetch.requestPaused":
                asyncio.create_task(self.elsewhere(m["params"]))

    async def elsewhere(self, p):
        u = urlparse(p["request"]["url"])
        if u.hostname == "accounts.google.com":
            q = parse_qs(u.query)
            self.asked = q
            to = f"{BASE}/auth/google/callback?state={q['state'][0]}&code={SEEN['person']}~{q['nonce'][0]}"
        else:
            who, plan = SEEN["wants"]
            SEEN["plans"].setdefault(who, []).append(plan)
            to = f"{BASE}/account?paid=1"
        await self.c(
            "Fetch.fulfillRequest",
            requestId=p["requestId"],
            responseCode=302,
            responseHeaders=[{"name": "Location", "value": to}],
        )

    async def js(self, e):
        r = await self.c("Runtime.evaluate", expression=e, awaitPromise=True, returnByValue=True)
        return r.get("result", {}).get("value")

    async def go(self, path):
        await self.c("Page.navigate", url=path if path.startswith("http") else BASE + path)
        await asyncio.sleep(0.4)

    async def has(self, text, seconds=8):
        return bool(await soon(lambda: self.js(f"document.body?.innerText.includes({json.dumps(text)})"), seconds))

    async def click(self, text):
        await self.js(
            f"[...document.querySelectorAll('button,a')].find(b => b.innerText.trim() === {json.dumps(text)})?.click()"
        )
        await asyncio.sleep(0.5)

    async def fill(self, value, where="input"):
        await self.js(
            f"(()=>{{const i=document.querySelector({json.dumps(where)}); i.focus(); i.value={json.dumps(value)}; i.dispatchEvent(new Event('input',{{bubbles:true}}))}})()"
        )

    async def shot(self, name):
        if len(sys.argv) > 1:
            await asyncio.sleep(1.4)
            Path(sys.argv[1]).mkdir(exist_ok=True)
            (Path(sys.argv[1]) / f"{name}.png").write_bytes(
                base64.b64decode((await self.c("Page.captureScreenshot", captureBeyondViewport=True))["data"])
            )


async def story(t, api, tmp):
    # ---- nobody gets in
    for p in ("/api/me", "/api/pair", f"/api/file/{'a' * 32}"):
        ok(f"{p} needs a sign-in", (await api.get(p)).status_code == 403)
    ok(
        "a Mac needs its token",
        (await api.get("/api/mac/me")).status_code == 401
        and (await api.get("/ai/usage", headers={"Authorization": "Bearer " + "a" * 43})).status_code == 401,
    )
    ok(
        "another site cannot post",
        (await api.post("/account/pay?plan=server", headers={"Origin": "https://evil.example"})).status_code == 403,
    )
    ok(
        "a sign-in from elsewhere is refused",
        (await api.get("/auth/google/callback?state=a&code=b")).status_code == 400,
    )

    # ---- an account
    await t.go("/account")
    await t.shot("0-sign-in")
    await t.click("Continue with Google")
    ok(
        "the second step comes before anything else",
        await t.has("Protect your account"),
        await t.js("document.body.innerText"),
    )
    ok(
        "Google is asked with state, nonce and PKCE",
        all(t.asked.get(k) for k in ("state", "nonce", "code_challenge"))
        and t.asked["scope"] == ["openid email profile"],
    )
    await t.shot("1-protect")
    await t.go("/account")
    ok("it cannot be skipped", await t.has("Protect your account"))
    key = (await t.js("document.querySelector('.key').textContent")).replace(" ", "")
    await t.fill("000000")
    await t.click("Continue")
    ok("a wrong code is refused", await t.has("That is not the code"))
    ok("and the key stays the same", (await t.js("document.querySelector('.key').textContent")).replace(" ", "") == key)
    used = totp(key, -1)
    await t.fill(used)
    await t.click("Continue")
    ok("recovery codes are shown once", await t.has("Keep these codes"))
    spare = await t.js("[...document.querySelectorAll('.codes li')].map(x=>x.textContent)")
    ok("ten of them", len(spare) == 10, spare)
    await t.shot("2-codes")
    await t.click("I have saved them")
    if CLOSED:
        ok("nothing is sold before payment works", await t.has("Our server opens soon."))
        ok("and no price is asked", not await t.js("document.querySelector('.plans')"))
        await t.shot("3-closed")
        return
    ok("no plan yet: the plans", await t.has("Choose a plan"))
    await t.shot("3-plans")
    await t.go("/app")
    ok("the phone app sends people without a plan to the plans", await t.has("Choose a plan"))
    await t.click("Choose both")
    ok("after paying the account is ready", await t.has("Hello Ada"), await t.js("document.body.innerText"))
    await t.shot("4-account")
    who = SEEN["wants"][0]

    # ---- the Mac
    monkey = pytest.MonkeyPatch()
    folder = Path(tmp) / "mac"
    folder.mkdir()
    monkey.setenv("COLLEO_SERVER", BASE)
    monkey.setattr(link, "SETTLE_S", 0)
    w = World(folder, monkey, Brain(ask={"questions": []}, team=DRAFT))
    ph = w.hub.phone
    broke, came = [], hosted.Line._came

    async def heard(line, m):
        try:
            return await came(line, m)
        except Exception:
            broke.append(traceback.format_exc()[-600:])
            raise

    monkey.setattr(hosted.Line, "_came", heard)
    async with connected(w):
        project = (await w.hub.new_project("Shop window", str(w.site), [w.mia.id, w.theo.id])).project.id
        w.hub.offices[project].say("colleo", "SECRET-WORDS in the chat")
        picture = folder / "p.png"
        from PIL import Image

        Image.effect_noise((1400, 1100), 90).save(picture)
        await ph.command("phone.hosted", {})
        await soon(lambda: ph.link)
        ok(
            "the Mac shows a number",
            re.fullmatch(r"\d\d", ph.number) is not None and ph.payload()["number"] == ph.number,
        )
        await t.go(ph.link)
        ok("the browser shows the same one", await t.js("document.querySelector('.number').textContent") == ph.number)
        await t.shot("5-mac")
        await t.click("Yes, connect it")
        ok(
            "the Mac is online and has a code",
            await soon(lambda: ph.online and ph.code, 20),
            (ph.now, ph.problem, ph.online),
        )
        code = ph.code
        ok("the code is long", re.fullmatch(r"[A-Z2-7]{12}", code or "") is not None)

        # ---- the phone
        await t.go("/app")
        ok("the phone asks for the code", await t.has("Connect to your Mac"))
        await t.fill("A" * 12)
        ok("a wrong code is refused by the Mac", await t.has("That is not the code"))
        ok("and nobody is paired", not ph.state["paired"])
        await t.shot("6-code")
        await t.fill(code.lower())
        ok(
            "the right code connects, and the project is there",
            await t.has("Shop window", 20),
            await t.js("document.body.innerText"),
        )
        await asyncio.sleep(1)
        await t.shot("7-phone")
        ok("the Mac knows the phone by name", ph.devices and ph.devices[0]["name"] == "Browser", ph.devices)
        if not ph.devices:
            raise SystemExit(f"stopped: {ph.problem} {broke}")
        phone_id = ph.devices[0]["id"]

        # ---- both ways
        r = await t.js(f"act({{action:'say',project:'{project}',text:'HELLO-FROM-PHONE'}})")
        ok(
            "a message reaches the Mac",
            bool(r and r.get("ok")) and any("HELLO-FROM-PHONE" in m.text for m in w.hub.store.posts(project, 50)),
            r,
        )
        ok(
            "and comes back into the chat",
            await soon(lambda: t.js(f"JSON.stringify(docs['chat:{project}']||'').includes('HELLO-FROM-PHONE')")),
        )

        # ---- files
        w.hub.board_add(w.hub.offices[project], "Picture", "Picture", "", str(picture))
        ph.changed()
        name = await soon(lambda: t.js(f"(docs['board:{project}']||[]).find(x=>x.file)?.file"), 20)
        size = await t.js(
            f"fetch('/file/{name}').then(r=>r.arrayBuffer()).then(b=>crypto.subtle.digest('SHA-256',b)).then(d=>[...new Uint8Array(d)].map(x=>x.toString(16).padStart(2,'0')).join(''))"
        )
        ok(
            f"a picture of {picture.stat().st_size >> 10} KB is the same on the phone",
            size == hashlib.sha256(picture.read_bytes()).hexdigest(),
            (name, size),
        )
        ok(
            "and it is shown",
            await soon(
                lambda: t.js(
                    f"(async()=>{{const i=new Image(); i.src='/file/{name}'; await i.decode(); return i.naturalWidth}})()"
                )
            )
            == 1400,
        )
        got = await t.js(
            f"fetch('/file/{name}',{{headers:{{Range:'bytes=1048570-1048585'}}}}).then(async r=>[r.status,r.headers.get('content-range'),[...new Uint8Array(await r.arrayBuffer())]])"
        )
        ok(
            "a player can ask for a part",
            got
            and got[0] == 206
            and bytes(got[2]) == picture.read_bytes()[1048570 : 1048570 + len(got[2])]
            and len(got[2]) > 0,
            got,
        )
        sent = await t.js("upload(new Blob([new Uint8Array(3000000).fill(7)]),'png')")
        ok("a picture from the phone arrives whole", sent and await ph.fetch(sent) == b"\x07" * 3000000, sent)

        # ---- the screen as video: sealed on the way, whole and in order in the browser
        await w.hub.command({"action": "phone.screen", "ok": True})
        await t.js(
            "window.reel=[];cams.set('mac+',{img:document.createElement('canvas'),film:{close(){},take:(h,d)=>reel.push([h.n,d.length,d[0],d.at(-1)])}});post({t:'film',on:true});1"
        )
        began = await soon(lambda: ph.viewer, 5)
        for n in range(1, 31):
            head = json.dumps({"t": "film", "n": n, "key": n == 1}).encode()
            data = bytes([n]) * (200_000 if n == 1 else 9_000)
            w.hub.session.media(struct.pack(">BdI", 4, 1.0, n) + struct.pack(">H", len(head)) + head + data)
        want = [[n, 200_000 if n == 1 else 9_000, n, n] for n in range(1, 31)]
        ok(
            "the screen's video arrives whole and in order",
            began and await soon(lambda: t.js("reel.length===30"), 8) and await t.js("reel") == want,
            await t.js("JSON.stringify(reel).slice(0,300)"),
        )
        await t.js("cams.delete('mac+');post({t:'film',on:false});1")
        ok("and ends when nobody looks", await soon(lambda: not ph.viewer, 5) is not None and not ph.viewer)

        # ---- what the server has
        await asyncio.sleep(0.5)
        stored = b"".join(
            f.read_bytes() for f in Path(tmp).rglob("*") if f.is_file() and "mac" not in f.relative_to(tmp).parts
        )
        # Long enough that random bytes do not spell them by chance.
        found = [
            x[:20]
            for x in (
                b"SECRET-WORDS",
                b"HELLO-FROM-PHONE",
                b"Shop window",
                b"page and design",
                picture.read_bytes()[2000:2040],
                code.encode(),
            )
            if x in stored
        ]
        ok(f"the server has nothing readable ({len(stored) >> 10} KB searched)", not found, found)
        ok("and it does have the boxes", stored.count(ph.seal.hidden("doc", "team").encode()) > 0)

        # ---- a false server cannot make commands up or repeat them
        did = len(w.hub.store.posts(project, 100))
        line = ph.ws
        box = hosted.seal(
            ph.seal.device(phone_id),
            f"up|{phone_id}",
            {"t": "do", "id": "x1", "at": time.time() * 1000, "cmd": {"action": "say"}},
        )
        ok(
            "a real one is let through once",
            (line._up({"device": phone_id, "box": box}) or {}).get("t") == "do"
            and line._up({"device": phone_id, "box": box}) is None,
        )
        old = hosted.seal(
            ph.seal.device(phone_id),
            f"up|{phone_id}",
            {"t": "do", "id": "x2", "at": (time.time() - 900) * 1000, "cmd": {"action": "ask"}},
        )
        ok("an old one is not", line._up({"device": phone_id, "box": old}) is None)
        ok(
            "nor one under another name, or changed",
            line._up({"device": "deadbeef", "box": box}) is None
            and line._up({"device": phone_id, "box": box[:-4] + "AAAA"}) is None,
        )
        ok("nothing was done", len(w.hub.store.posts(project, 100)) == did)

        # ---- the Mac away
        await ph.stop()
        await t.js("0")
        ok("the phone sees the Mac leave", await soon(lambda: t.js("mac === false")))
        r = await t.js(f"act({{action:'say',project:'{project}',text:'WAITED-FOR-YOU'}})")
        ok("a message waits", bool(r and r.get("later")), r)
        r = await t.js("act({action:'ask',text:'x'})")
        ok("a command does not", "offline" in str(r and r.get("error")), r)
        ph.start()
        ok(
            "it arrives when the Mac is back",
            await soon(lambda: any("WAITED-FOR-YOU" in m.text for m in w.hub.store.posts(project, 50))),
        )

        # ---- the app is the published one
        ph.account.url = BASE
        ok(
            "the served app is the published one",
            await hosted.genuine(ph.account) == "",
            await hosted.genuine(ph.account),
        )

        # ---- the included AI
        mac = {"Authorization": f"Bearer {ph.account.token}"}
        ask = {"messages": [{"role": "user", "content": "hi"}], "max_tokens": 100, "model": "something/expensive"}
        r = await api.post("/ai/v1/chat/completions", json=ask, headers=mac)
        ok("the AI answers", r.status_code == 200 and r.json()["choices"][0]["message"]["content"] == "hi", r.text)
        up = SEEN["ai"][-1]
        ok(
            "with our model, private hosts and a price limit",
            up["model"] == "z-ai/glm-5.3-flash"
            and up["provider"]["zdr"] is True
            and up["provider"]["max_price"] == {"prompt": 0.15, "completion": 0.5},
            up,
        )
        ok("little thinking unless asked", up["reasoning"]["effort"] == "low" and "session_id" not in up, up)
        where = {"type": "choice", "instructions": "Which one?", "criteria": {"1. Save": "1. Save", "none": "none"}}
        r = await api.post(
            "/ai/v1/decisions", json={"model": "x", "state": ["app"], "questions": {"target": where}}, headers=mac
        )
        up = SEEN["ai"][-1]
        ok(
            "the tap model answers, with private hosts",
            r.status_code == 200 and up["model"] == "typesafe/jev-1.16" and up["provider"]["zdr"] is True,
            r.text,
        )
        r = await api.post(
            "/ai/v1/decisions",
            json={"state": ["app"], "questions": {"risk": {"type": "score", "instructions": "Risky?"}}},
            headers=mac,
        )
        ok("it answers nothing but taps", r.status_code == 400, r.text)
        r = await api.post("/ai/v1/chat/completions", json={**ask, "stream": True}, headers=mac)
        ok("and streams", "[DONE]" in r.text)
        # The same as the app does it: the provider with this Mac's sign-in as its key.
        from colleo.config import Config
        from colleo.providers import Message, get_provider

        cfg = Config(data_dir=str(ph.account.path.parent))
        cfg.base_urls = {**cfg.base_urls, "colleo": BASE + "/ai/v1"}

        async def say(room=20):
            model = get_provider("colleo:z-ai/glm-5.3-flash", cfg)
            return "".join([x async for x in model.stream([Message("user", "hi")], max_tokens=room)])

        ok("Colleo AI answers in the app", await say() == "hi")
        await ph.account.look()
        ok("the app knows how much is left", 0 < ph.ai["left"] <= 100 and ph.ai["next"] > time.time(), ph.ai)
        ok(
            "a file address is refused",
            (
                await api.post(
                    "/ai/v1/chat/completions",
                    json={
                        "messages": [
                            {
                                "role": "user",
                                "content": [{"type": "image_url", "image_url": {"url": "https://x.example/a.png"}}],
                            }
                        ]
                    },
                    headers=mac,
                )
            ).status_code
            == 400,
        )
        SEEN["cost"] = 0.004
        big = {**ask, "max_tokens": 16000}
        n, total = 0, sum(0.0001 for _ in SEEN["ai"])
        while n < 600:
            rs = await asyncio.gather(*[api.post("/ai/v1/chat/completions", json=big, headers=mac) for _ in range(4)])
            n += sum(r.status_code == 200 for r in rs)
            if any(r.status_code == 402 for r in rs):
                break
        real = total + n * 0.004
        ok(f"this week's part stops at $1.875 (real ${real:.3f})", 1.80 < real <= 1.875, (n, real))
        ok("and says when more comes", "More comes on" in next(r.text for r in rs if r.status_code == 402))
        try:
            for _ in range(12):  # what the parallel ones held and did not use is free again
                said = await say(16000)
        except Exception as exc:
            said = str(exc)
        ok("the app says it in words", "used up" in said and "ChatGPT plan" in said, said)
        await ph.account.look()
        ok("and shows that nothing is left", ph.ai["left"] == 0, ph.ai)

        # ---- payment messages
        async def tell(body, id="m1", key=b"k" * 32, at=None):
            at = str(int(at or time.time()))
            sig = base64.b64encode(hmac.digest(key, f"{id}.{at}.{body}".encode(), "sha256")).decode()
            return (
                await api.post(
                    "/polar/webhook",
                    content=body,
                    headers={"webhook-id": id, "webhook-timestamp": at, "webhook-signature": f"v1,{sig}"},
                )
            ).status_code

        body = json.dumps({"type": "customer.state_changed", "data": {"external_id": who}})
        ok(
            "a false payment message is refused",
            await tell(body, key=b"z" * 32) == 403 and await tell(body, at=time.time() - 900) == 403,
        )
        SEEN["plans"][who] = ["ps"]
        ok("a real one is taken, also twice", await tell(body) == 202 and await tell(body) == 202)
        ok(
            "the AI plan ended with it",
            (await api.post("/ai/v1/chat/completions", json=ask, headers=mac)).status_code == 402,
        )
        SEEN["plans"][who] = []
        await tell(body, id="m2")
        ok(
            "an ended server plan has days of grace",
            (await api.get("/api/mac/me", headers=mac)).json()["server"] == "on",
        )

        # ---- a second sign-in needs a new code, and a spare one works once
        await t.go("/account")
        await t.click("Sign out on this device")
        await t.go("/account")
        await t.click("Continue with Google")
        ok("coming back asks for a code", await t.has("Enter your code"))
        await t.fill(used)
        await t.click("Continue")
        ok("a used code does not work again", await t.has("That is not the code"))
        await t.js("document.querySelector('.lost').open = true")
        await t.fill(spare[0], ".lost input")
        await t.click("Use this code")
        ok("a recovery code does", await t.has("Hello Ada"))

        # ---- removing a phone, then the account
        before = ph.state["keys"][0]
        await ph.command("phone.remove", {"id": phone_id})
        ok(
            "a removed phone is gone, and the key is new",
            await soon(lambda: not ph.devices) is not None
            and ph.state["keys"][0] != before
            and phone_id not in ph.state["paired"],
        )
        await t.go("/app")
        ok("it has to pair again", await t.has("Connect to your Mac"))
        SEEN["plans"][who] = ["ps"]
        await t.go("/account")
        await t.js("document.querySelectorAll('details').forEach(d=>d.open=true)")
        await t.fill("DELETE")
        await t.click("Delete my account")
        ok("the account can be deleted", await t.has("Your account is deleted"), await t.js("document.body.innerText"))
        ok("its payment ended first", "/v1/subscriptions/s-ps" in SEEN["ended"], SEEN["ended"])
        ok("and the Mac is signed out", (await api.get("/api/mac/me", headers=mac)).status_code == 401)
        ok(
            "its files are gone",
            b"" == b"".join(f.read_bytes()[:1] for f in Path(tmp).rglob("*") if "blobs" in f.parts and f.is_file()),
            [str(f) for f in Path(tmp).rglob("*") if "blobs" in f.parts][:5],
        )
        await ph.stop()
    monkey.undo()


async def main():
    threading.Thread(
        target=http.server.ThreadingHTTPServer(("127.0.0.1", FAKE), Others).serve_forever, daemon=True
    ).start()
    exe = sorted(
        glob.glob(
            os.path.expanduser("~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell")
        )
    )[-1]
    with (
        tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp,
        tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile,
    ):
        dev = configure(tmp)
        chrome = subprocess.Popen(
            [
                exe,
                "--remote-debugging-port=0",
                f"--user-data-dir={profile}",
                "--no-first-run",
                "--hide-scrollbars",
                "about:blank",
            ],
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            while "ws://" not in (row := chrome.stderr.readline()):
                pass
            tools = "http://" + row.split("ws://")[1].split("/")[0]
            async with httpx.AsyncClient(base_url=BASE, timeout=30) as api:

                async def up():
                    if "ERROR" in Path(tmp, "dev.log").read_text():
                        return "broken"
                    try:
                        return (await api.get("/app")).status_code == 200
                    except httpx.HTTPError:
                        return False

                if await soon(up, 40) is not True:
                    print(Path(tmp, "dev.log").read_text()[-3000:])
                    raise SystemExit(1)
                page = next(x for x in httpx.get(tools + "/json").json() if x["type"] == "page")
                async with connect(page["webSocketDebuggerUrl"], max_size=1 << 26) as ws:
                    t = Tab(ws)
                    ear = asyncio.create_task(t.listen())
                    await t.c("Page.enable")
                    await t.c("Runtime.enable")
                    await t.c(
                        "Emulation.setDeviceMetricsOverride",
                        width=1440 if WIDE else 430,
                        height=900,
                        deviceScaleFactor=1,
                        mobile=not WIDE,
                    )
                    await t.c(
                        "Fetch.enable",
                        patterns=[
                            {"urlPattern": "https://accounts.google.com/*"},
                            {"urlPattern": "https://polar.sh/*"},
                        ],
                    )
                    try:
                        await asyncio.wait_for(story(t, api, tmp), 150)
                    finally:
                        ear.cancel()
                        print("page errors:", t.errors)
                        log = Path(tmp, "dev.log").read_text()
                        print("\n".join(x[:300] for x in log.splitlines() if "rror" in x or '"at"' in x)[-3000:])
        finally:
            chrome.terminate()
            if dev.poll() is None:
                os.killpg(dev.pid, 15)
            (ROOT / "hosted/wrangler.test.json").unlink(missing_ok=True)
    print("all fine" if not ok.bad else f"{ok.bad} failed")
    raise SystemExit(bool(ok.bad))


if __name__ == "__main__":
    asyncio.run(main())
