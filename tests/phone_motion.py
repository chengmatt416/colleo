"""The phone app in a real browser engine, touched like a phone: pages that
travel, the way back under the finger, sheets, questions, the walkie-talkie,
and the quiet version for Sidecar. Run by hand; it needs Playwright's headless Chromium.

    .venv/bin/python tests/phone_motion.py [folder for pictures] [motion | hands]

hands is the Mac under control: fingers, trackpad, both keyboards. Without a
part both run; the two parts can run at the same time.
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
import time
from pathlib import Path

import httpx
from PIL import Image, ImageDraw
from websockets.asyncio.client import connect

W = Path(__file__).parent.parent / "src/colleo/phone/worker"
FILES = {
    "/": ("app.html", "text/html"),
    "/app.css": ("app.css", "text/css"),
    "/app.js": ("app.js.txt", "text/javascript"),
    "/words.txt": ("words.txt", "text/plain"),
}
POLICY = re.search(r'"Content-Security-Policy": "([^"]+)"', (W / "index.js").read_text())[1]


class Pages(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path, _, how = self.path.partition("?")
        if path not in FILES:
            self.send_response(404)
            return self.end_headers()
        name, kind = FILES[path]
        body = (W / name).read_text()
        if how == "sidecar" and path == "/":
            body = body.replace("/app.js", "/app.js?sidecar")
        if how == "sidecar" and path == "/app.js":
            body = body.replace('location.protocol === "colleo:"', "true")
        self.send_response(200)
        self.send_header("Content-Type", f"{kind}; charset=utf-8")
        self.send_header("Content-Security-Policy", POLICY)
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *a):
        pass


def picture():
    im = Image.new("RGB", (1440, 900), "#dfe6f2")
    d = ImageDraw.Draw(im)
    d.rectangle((120, 90, 1320, 820), fill="#fff")
    for i in range(9):
        d.rectangle((170, 150 + i * 60, 1200 - i * 40, 170 + i * 60), fill="#c9cfdb")
    b = io.BytesIO()
    im.save(b, "JPEG")
    return base64.b64encode(b.getvalue()).decode()


NOW = time.time()
TEAM = [
    dict(id=k, name=n, role=r, color=c, engine="claude", screen="ask")
    for k, n, r, c in (
        ("mia", "Mia", "Design", "coral"),
        ("theo", "Theo", "Server", "blue"),
        ("ines", "Ines", "Testing", "green"),
    )
]
STEPS = [
    "Design the contact form",
    "Save each message on the server",
    "Connect the form",
    "Test on phone and computer",
    "Write a short guide",
]
ASK = dict(
    id="a1",
    who="ines",
    kind="choice",
    prompt="Should the phone number be required?",
    options=["Yes, always", "No, optional"],
    free=True,
)


def plan(done, at, state="running", asks=(ASK,)):
    return dict(
        id="p1",
        title="Contact form",
        state=state,
        members=["mia", "theo", "ines"],
        problems=[],
        changes=None,
        asks=list(asks),
        steps=[
            dict(id=f"s{i}", title=t, who="mia", details=[], status="done" if i in done else "todo")
            for i, t in enumerate(STEPS)
        ],
        colleagues=[dict(id=k, state="working", doing="Working on it", step=f"s{i}") for k, i in at.items()],
    )


MODELS = {
    "claude": [dict(id="opus", title="Opus 5.6"), dict(id="sonnet", title="Sonnet 5.6")],
    "agy": [dict(id="gemini-4-neon-high", title="Gemini Neon (High)")],
}


def team(done):
    return dict(
        colleagues=TEAM,
        desks=["mia"],
        models=MODELS,
        projects=[
            dict(id="p1", title="Contact form", state="running", progress=done / 5, members=["mia", "theo", "ines"])
        ],
    )


CHAT = [
    dict(id=i, who=w, kind="chat", text=t, at=NOW - 900 + i * 60)
    for i, (w, t) in enumerate(
        [
            ("mia", "The form is ready to look at."),
            ("you", "Great. Use the darker blue."),
            ("theo", "Messages are saved now."),
            ("mia", "Darker blue it is."),
            ("ines", "I need a decision."),
        ],
        1,
    )
]
DOCS = {
    "team": team(2),
    "mac": dict(busy=False, label="", task="", log=[], asks=[], plan=None),
    "settings": [],
    "project:p1": plan({0, 1}, {"mia": 2, "ines": 3}),
    "chat:p1": CHAT,
    "board:p1": [
        dict(id=i, who=w, kind="text", title=t, text="", link="", at=NOW, slides=[])
        for i, (w, t) in enumerate([("theo", "Ninety days is common"), ("mia", "Colours")], 1)
    ],
}
FAKE = """window.sent=[];window.PIC=%s;window.DOCS=%s;const of=window.fetch;window.fetch=async(u,o)=>u==='/api/me'?new Response(JSON.stringify({name:'iPhone'}),{status:200}):String(u).startsWith('/file/')?new Response('{}',{status:200}):of(u,o);
window.hands_=[];const answer=(say,m)=>{if(m.t==='hands')hands_.push(...m.e);if(m.t==='frame')setTimeout(()=>say({t:'frame',who:m.who,n:m.n,waited:0,jpeg:window.PIC}),40);if(m.t==='do'){sent.push(m.cmd);setTimeout(()=>say({t:'reply',id:m.id,ok:true}),20)}};
const hello=()=>({t:'hello',docs:window.DOCS,mac:true,key:'',push:true,every:true});
window.webkit={messageHandlers:{colleo:{postMessage(m){if(m.t==='open')setTimeout(()=>fromMac(hello()),20);sent.push(m);answer((x)=>fromMac(x),m)}}}};
window.WebSocket=class{constructor(){window.sock=this;this.readyState=0;setTimeout(()=>{this.readyState=1;this.onopen();this.say(hello())},20)}say(m){this.onmessage({data:JSON.stringify(m)})}
send(t){if(t!=='ping')answer((m)=>this.say(m),JSON.parse(t))}close(){}};
window.say=(m)=>window.sock?sock.say(m):fromMac(m);
navigator.mediaDevices&&(navigator.mediaDevices.getUserMedia=async()=>{const c=new AudioContext(),o=c.createOscillator(),d=c.createMediaStreamDestination();o.connect(d);o.start();return d.stream});""" % (
    json.dumps(picture()),
    json.dumps(DOCS),
)


async def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else tempfile.mkdtemp())
    out.mkdir(parents=True, exist_ok=True)
    part = sys.argv[2] if len(sys.argv) > 2 else ""
    exe = sorted(
        glob.glob(
            os.path.expanduser("~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell")
        )
    )[-1]
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    profile = tempfile.TemporaryDirectory()
    pr = subprocess.Popen(
        [
            exe,
            "--remote-debugging-port=0",
            f"--user-data-dir={profile.name}",
            "--no-first-run",
            "--hide-scrollbars",
            "--autoplay-policy=no-user-gesture-required",
            "about:blank",
        ],
        stderr=subprocess.PIPE,
        text=True,
    )
    errors, shots = [], []
    try:
        while "ws://" not in (line := pr.stderr.readline()):
            pass
        base = "http://" + line.split("ws://")[1].split("/")[0]
        await asyncio.sleep(0.6)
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
                        errors.append(
                            r["params"]["exceptionDetails"].get("exception", {}).get("description", "?")[:300]
                        )
                    if r.get("method") == "Log.entryAdded" and "Security" in r["params"]["entry"]["text"]:
                        errors.append(r["params"]["entry"]["text"][:200])
                    if r.get("id") == k:
                        return r.get("result", r)

            async def js(e):
                r = await c("Runtime.evaluate", expression=e, awaitPromise=True, returnByValue=True)
                if "exceptionDetails" in r:
                    errors.append(f"{e[:70]} -> {r['exceptionDetails'].get('exception', {}).get('description')}"[:300])
                return r["result"].get("value")

            async def shot():
                r = await c("Page.captureScreenshot", format="png")
                shots.append(Image.open(io.BytesIO(base64.b64decode(r["data"]))).convert("RGB"))

            async def finger(kind, x=0, y=0):
                await c(
                    "Input.dispatchTouchEvent",
                    type=f"touch{kind}",
                    touchPoints=[] if kind == "End" else [dict(x=x, y=y)],
                )

            async def drag(a, b, steps=10, lift=True, start=True):
                if start:
                    await finger("Start", *a)
                for i in range(1, steps + 1):
                    await finger("Move", a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps)
                    await asyncio.sleep(0.016)
                if lift:
                    await finger("End")

            async def tap(selector, wait=0.9):
                at = await js(
                    f"(()=>{{const r=$({json.dumps(selector)})?.getBoundingClientRect();return r&&[r.x+r.width/2,r.y+r.height/2]}})()"
                )
                if not at:
                    return errors.append(f"nothing at {selector}")
                await finger("Start", *at)
                await finger("End")
                await asyncio.sleep(wait)

            async def put(key, value):
                await js(f"say({json.dumps(dict(t='put', key=key, value=value))})")

            async def check(what, expression):
                if not await js(expression):
                    left = await js(
                        "JSON.stringify({bodies:[...bodies.keys()],slides:slides.size,hold:draw.hold,ghosts:$('#ghosts').childElementCount,hidden:[...document.querySelectorAll('#app [data-m]')].filter((e)=>e.style.opacity==='0').map((e)=>e.dataset.m),at,over:$('#over').lastChild?.className,hash:location.hash})"
                    )
                    errors.append(f"FAILED {what} {left}")
                print("ok " if not errors or what not in errors[-1] else "NO ", what)

            CLEAN = "bodies.size===0&&slides.size===0&&!draw.hold&&!$('#ghosts').childElementCount&&(!!$('.stage')||[...document.querySelectorAll('#app [data-m]')].every((e)=>e.style.opacity!=='0'))"

            async def load(w, h, how="", dark=False):
                await c("Emulation.setDeviceMetricsOverride", width=w, height=h, deviceScaleFactor=1, mobile=True)
                await c("Emulation.setTouchEmulationEnabled", enabled=True)
                await c(
                    "Emulation.setEmulatedMedia",
                    features=[dict(name="prefers-color-scheme", value="dark" if dark else "light")],
                )
                await c("Page.navigate", url="about:blank")
                await c("Page.navigate", url=f"http://127.0.0.1:{srv.server_port}/{how}")
                await asyncio.sleep(1)

            for d in ("Runtime", "Page", "Log"):
                await c(f"{d}.enable")
            await c("Page.addScriptToEvaluateOnNewDocument", source=FAKE)

            if part != "hands":
                # Phone
                await load(390, 844)
                await js(
                    "window.cost=[];const t0=tick;tick=(t)=>{const a=performance.now();t0(t);cost.push(performance.now()-a)}"
                )
                await check("a question fills the screen", "!!$('.decide')")
                await shot()
                await drag((200, 200), (205, 330), lift=False)
                await shot()
                await drag((205, 330), (205, 560), steps=5, start=False)
                await asyncio.sleep(0.14)
                await shot()
                await asyncio.sleep(1)
                await check("pulled down, it waits in the list", "!$('.decide')&&!!$('.side .ask')&&" + CLEAN)
                await shot()
                await tap('[data-f="row:plan"]', 0.12)
                await shot()
                await asyncio.sleep(1)
                await check("the plan is open and still", "location.hash==='#p1/plan'&&" + CLEAN)
                await shot()
                await drag((6, 400), (200, 400), lift=False)
                await shot()
                await put("project:p1", plan({0, 1}, {"mia": 2, "ines": 3}))
                await check("news waits for the finger", "draw.due==='news'")
                await drag((200, 400), (30, 400), steps=8, start=False)
                await asyncio.sleep(1)
                await check(
                    "changed its mind: still the plan",
                    "location.hash==='#p1/plan'&&at.view==='plan'&&!!$('.main .step')&&" + CLEAN,
                )
                await drag((6, 400), (330, 400), steps=6)
                await asyncio.sleep(1)
                await check("back to the list", "at.view===null&&location.hash==='#p1'&&" + CLEAN)
                await tap('[data-f="row:plan"]')
                await put("project:p1", plan({0, 1, 2}, {"mia": 4, "ines": 3}))
                await asyncio.sleep(0.2)
                await shot()
                await asyncio.sleep(1)
                await check("a finished step", "document.querySelectorAll('.step.done').length===3&&" + CLEAN)
                await js("$('.step .tile').scrollIntoView({block:'center'})")
                await tap(".step .tile", 0.15)
                await shot()
                await asyncio.sleep(1)
                await check("the window is large", "!!$('.stage img').src&&" + CLEAN)
                await shot()
                await drag((200, 400), (215, 560), lift=False)
                await shot()
                await drag((215, 560), (215, 660), steps=4, start=False)
                await asyncio.sleep(1.1)
                await check("and back in its place", "!$('.stage')&&" + CLEAN)
                await tap(".main .back")
                await tap('[data-f="row:chat"]')
                await shot()
                await put("chat:p1", [*CHAT, dict(id=9, who="you", kind="chat", text="Make it optional.", at=NOW)])
                await asyncio.sleep(1)
                await check("a new message", "document.querySelectorAll('.post').length===6&&" + CLEAN)
                await js("sketch('p1')")
                await asyncio.sleep(0.6)
                await drag((80, 300), (300, 420))
                await tap(".draw .go", 0.5)
                await shot()
                await put(
                    "board:p1",
                    [
                        dict(
                            id=9,
                            who="you",
                            kind="image",
                            title="Sketch",
                            text="",
                            file="b" * 32 + ".png",
                            link="",
                            at=NOW,
                            slides=[],
                        ),
                        *DOCS["board:p1"],
                    ],
                )
                await js("go('p1/board')")
                await asyncio.sleep(0.15)
                await shot()
                await asyncio.sleep(1.2)
                await check(
                    "the drawing is on the board",
                    "$('.pin img').src.startsWith('blob:')&&$('.pin img').naturalWidth>0&&" + CLEAN,
                )
                await shot()
                await js("go('p1')")
                await asyncio.sleep(1)
                talk = await js(
                    "(()=>{const r=$('.talk').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()"
                )
                await finger("Start", *talk)
                await asyncio.sleep(0.9)
                await put("chat:p1", CHAT)
                await check(
                    "talking, and news does not cut it off", "!!$('.talk.on')&&$('.talk.on').isConnected&&talk.level>0"
                )
                await shot()
                await finger("End")
                await asyncio.sleep(1.3)
                await check("the recording was sent", "sent.some((x)=>x.action==='walkie')&&" + CLEAN)
                await js("later.clear();decide()")
                await asyncio.sleep(1.1)
                await tap(".answers button", 0.2)
                await shot()
                await put("project:p1", plan({0, 1, 2}, {"mia": 4, "ines": 3}, asks=()))
                await asyncio.sleep(1.2)
                await check("answered", "sent.some((x)=>x.action==='decide'&&x.choice===0)&&!$('.decide')&&" + CLEAN)
                await js("go('p1/plan')")
                await asyncio.sleep(0.8)
                await put("project:p1", plan({0, 1, 2, 3, 4}, {}, "ready", ()))
                await asyncio.sleep(0.75)
                await shot()
                await asyncio.sleep(2)
                await check("finished", "document.querySelectorAll('.crew .orb').length===3&&" + CLEAN)
                await js("teams()")
                await asyncio.sleep(0.8)
                await drag((195, 844 - await js("$('.sheet').offsetHeight") + 14), (195, 830), steps=6)
                await asyncio.sleep(0.8)
                await check("a sheet pulled away", "!$('.sheet')&&" + CLEAN)
                await js("for(const v of ['plan','chat','board','plan'])go('p1/'+v);back()")
                await asyncio.sleep(1.4)
                await check("quick changes end well", CLEAN)
                print(
                    await js(
                        "`work per frame: ${(cost.reduce((a,b)=>a+b)/cost.length).toFixed(2)} ms on average, ${Math.max(...cost).toFixed(1)} at most, ${cost.length} frames`"
                    )
                )
                await js("history.replaceState(null,'','#p1')")

                # Less motion
                await c("Emulation.setEmulatedMedia", features=[dict(name="prefers-reduced-motion", value="reduce")])
                await js("go('p1/plan')")
                await check("Reduce Motion: nothing travels", "bodies.size===0&&!!$('.main .step')")

                # iPad, dark
                await load(1180, 820, dark=True)
                await js("later.add('a1');deciding=null;close();go('p1/plan')")
                await asyncio.sleep(1)
                await shot()
                await js("go('p1/chat')")
                await asyncio.sleep(0.13)
                await shot()
                await asyncio.sleep(1)
                await check("iPad: chat", CLEAN)
                await js("go('p1/plan')")
                await asyncio.sleep(1)
                await tap("aside .tile")
                await check("iPad: window", "!!$('.stage')&&" + CLEAN)

                # Sidecar
                await load(1180, 820, "?sidecar")
                await js(
                    "later.add('a1');deciding=null;close();window.most=0;setInterval(()=>most=Math.max(most,bodies.size,slides.size),4)"
                )
                for step in ("go('p1/chat')", "go('p1/plan')", "watch('mia')", "close();draw()", "teams()", "close()"):
                    await js(step)
                    await asyncio.sleep(0.3)
                await check(
                    "Sidecar: nothing moves under the Pencil", "most===0&&LOCAL&&!$('#ghosts').childElementCount"
                )
                await put("project:p1", plan({0, 1, 2}, {"mia": 4, "ines": 3}))
                await asyncio.sleep(0.1)
                await check(
                    "Sidecar: progress still glides",
                    "most>0&&[...bodies.values()].every((b)=>b.hops.every((h)=>h.h<8))",
                )
                await asyncio.sleep(1)
                await check("Sidecar: at rest", CLEAN)

            if part != "motion":
                # The Mac under control
                async def did(what):
                    await asyncio.sleep(0.12)
                    got = await js("JSON.stringify(hands_.splice(0))")
                    return json.loads(got)

                async def two(a, b, a2, b2, steps=8):
                    await c(
                        "Input.dispatchTouchEvent",
                        type="touchStart",
                        touchPoints=[dict(x=a[0], y=a[1], id=0), dict(x=b[0], y=b[1], id=1)],
                    )
                    for i in range(1, steps + 1):
                        k = i / steps
                        await c(
                            "Input.dispatchTouchEvent",
                            type="touchMove",
                            touchPoints=[
                                dict(x=a[0] + (a2[0] - a[0]) * k, y=a[1] + (a2[1] - a[1]) * k, id=0),
                                dict(x=b[0] + (b2[0] - b[0]) * k, y=b[1] + (b2[1] - b[1]) * k, id=1),
                            ],
                        )
                        await asyncio.sleep(0.016)
                    await finger("End")

                def expect(what, ok, got=""):
                    print("ok " if ok else "NO ", what)
                    if not ok:
                        errors.append(f"FAILED {what} {str(got)[:400]}")

                await load(390, 844)
                await js("localStorage.clear();later.add('a1');deciding=null;close();watch('mac')")
                await asyncio.sleep(1)
                await shot()
                await check(
                    "watching: the prompt is below, a Control button above",
                    "!!$('.stage .under textarea')&&!!$('.steer')&&!$('.deck')",
                )
                await tap(".steer", 0.7)
                await check(
                    "control starts, the prompt is an orb",
                    "sent.some((x)=>x.action==='control.start')&&!!$('.deck')&&!!$('.askorb')&&getComputedStyle($('.under')).display==='none'",
                )
                await shot()
                mid = await js(
                    "(()=>{const r=$('.glass .live').getBoundingClientRect();return [r.x,r.y,r.width,r.height]})()"
                )
                at_ = lambda x, y: (mid[0] + mid[2] * x, mid[1] + mid[3] * y)  # noqa: E731
                await did("")
                await finger("Start", *at_(0.25, 0.5))
                await finger("End")
                got = await did("tap")
                expect(
                    "a tap clicks there",
                    [e[0] for e in got] == ["d", "u"]
                    and abs(got[0][2] - 0.25) < 0.01
                    and abs(got[0][3] - 0.5) < 0.01
                    and got[0][4] == 1,
                    got,
                )
                await asyncio.sleep(0.5)
                for _ in range(2):
                    await finger("Start", *at_(0.6, 0.4))
                    await finger("End")
                    await asyncio.sleep(0.06)
                got = await did("double")
                expect("two taps are a double click", [e[4] for e in got if e[0] == "d"] == [1, 2], got)
                await drag(at_(0.5, 0.8), at_(0.5, 0.2))
                got = await did("scroll")
                expect("a finger scrolls", got and {e[0] for e in got} == {"s"} and sum(e[4] for e in got) < -200, got)
                await asyncio.sleep(1.2)
                await did("")
                await finger("Start", *at_(0.3, 0.3))
                await asyncio.sleep(0.6)
                await drag(at_(0.3, 0.3), at_(0.7, 0.6), start=False)
                got = await did("drag")
                expect(
                    "hold, then drag",
                    got[0][0] == "d"
                    and got[-1][0] == "u"
                    and abs(got[0][2] - 0.3) < 0.01
                    and abs(got[-1][2] - 0.7) < 0.02,
                    got,
                )
                await finger("Start", *at_(0.3, 0.3))
                await asyncio.sleep(0.6)
                await finger("End")
                got = await did("right")
                expect("hold and let go is a right click", [e[:2] for e in got] == [["d", 1], ["u", 1]], got)
                await two(at_(0.4, 0.5), at_(0.6, 0.5), at_(0.1, 0.5), at_(0.9, 0.5))
                got = await did("zoom")
                wide = await js("$('.glass .live').getBoundingClientRect().width")
                expect("a pinch enlarges only here", not got and wide > mid[2] * 2.5, (got, wide))
                await shot()
                spot_ = await js(
                    "(()=>{const r=$('.glass .live').getBoundingClientRect(),g=$('.glass').getBoundingClientRect();return [(195-r.x)/r.width,(g.y+200-r.y)/r.height,g.y+200]})()"
                )
                await finger("Start", 195, spot_[2])
                await finger("End")
                got = await did("tap in the enlarged part")
                expect(
                    "a tap in the enlarged picture still lands right",
                    abs(got[0][2] - spot_[0]) < 0.005 and abs(got[0][3] - spot_[1]) < 0.005,
                    (got, spot_),
                )
                await tap('.line1 [data-v="pad"]', 0.3)
                await js("0")
                await did("")
                await drag((150, 300), (230, 330))
                got = await did("pad")
                expect("trackpad: a finger moves the pointer", got and {e[0] for e in got} == {"m"}, got)
                await finger("Start", 60, 500)
                await finger("End")
                tapped = await did("pad tap")
                expect(
                    "trackpad: a tap clicks at the pointer",
                    tapped and tapped[0][2:4] == got[-1][1:3],
                    (tapped, got[-1:]),
                )
                await asyncio.sleep(0.5)
                await two((150, 400), (230, 400), (150, 330), (230, 330))
                got = await did("pad scroll")
                expect("trackpad: two fingers scroll", got and {e[0] for e in got} == {"s"}, got)
                await two((150, 400), (230, 400), (151, 401), (231, 401), steps=1)
                got = await did("pad right")
                expect("trackpad: a two-finger tap is a right click", [e[:2] for e in got] == [["d", 1], ["u", 1]], got)
                await shot()
                # The phone's keyboard, live
                await js("$('.deck textarea').focus()")
                await check("the hint shows", "!$('.ghosttext').hidden")
                await did("")
                await c("Input.insertText", text="hello")
                got = await did("live")
                expect("live typing goes through", "".join(e[1] for e in got if e[0] == "t") == "hello", got)
                await js(
                    "(()=>{const f=$('.deck textarea');f.value=f.value.replace('hello','help 你好');f.dispatchEvent(new Event('input'))})()"
                )
                got = await did("autocorrect")
                expect(
                    "a correction is retyped",
                    sum(e[:3] == ["k", "delete", 1] for e in got) == 2
                    and [e[1] for e in got if e[0] == "t"] == ["p 你好"],
                    got,
                )
                await c("Input.imeSetComposition", text="ㄋㄧ", selectionStart=2, selectionEnd=2)
                got = await did("composing")
                expect("characters being composed wait", not got, got)
                await c("Input.insertText", text="你")
                got = await did("composed")
                expect("then arrive finished", [e[1] for e in got if e[0] == "t"] == ["你"], got)
                await js("(()=>{const f=$('.deck textarea');f.value='';f.dispatchEvent(new Event('input'))})()")
                got = await did("erase")
                await js("(()=>{const f=$('.deck textarea');f.value='';f.dispatchEvent(new Event('input'))})()")
                got = await did("backspace in an empty field")
                expect("Backspace works in an empty field", got == [["k", "delete", 1], ["k", "delete", 0]], got)
                await shot()
                await check(
                    "one slim row of keys, nothing else",
                    "!$('.strip').hidden&&$('.switches').hidden&&$('.deck').offsetHeight<60&&[...document.querySelectorAll('.strip .key')].filter((k)=>k.offsetParent).length===8",
                )
                await tap(".strip .swap", 0.1)
                await did("")
                await tap('.strip [aria-label="Left"]', 0.1)
                got = await did("arrow")
                expect("the arrows are behind one key", got == [["k", "left", 1], ["k", "left", 0]], got)
                await tap(".strip .swap", 0.1)
                await tap(".strip .opts", 0.2)
                await tap('.switches [data-v="field"]', 0.2)
                await check(
                    "the field keeps the keyboard open",
                    "document.activeElement===$('.deck textarea')&&$('.deck textarea').value===''",
                )
                await c("Input.insertText", text="Dear team")
                got = await did("field")
                expect("the field waits", not got, got)
                await tap('.switches [data-v="live"]', 0.2)
                await tap('.switches [data-v="field"]', 0.2)
                await check("and keeps its words through a switch", "$('.deck textarea').value==='Dear team'")
                await did("")
                await shot()
                await tap(".deck .send", 0.1)
                got = await did("send")
                expect("sent when finished", got == [["t", "Dear team"]], got)
                # The computer's keyboard
                await tap('.switches [data-v="mac"]', 0.3)
                await did("")
                await tap('.macboard [aria-label="Command"]', 0.1)
                await tap('.macboard [aria-label="c"]', 0.1)
                got = await did("chord")
                expect("Command, then C", got == [["k", "cmd", 1], ["k", "c", 1], ["k", "c", 0], ["k", "cmd", 0]], got)
                await check(
                    "it fits the phone",
                    "[...document.querySelectorAll('.key')].filter((k)=>k.offsetParent).every((k)=>{const r=k.getBoundingClientRect();return r.left>=0&&r.right<=innerWidth&&r.bottom<=innerHeight&&r.width>=20})",
                )
                await shot()
                at2 = await js(
                    "(()=>{const r=$('.macboard [aria-label=\"a\"]').getBoundingClientRect();return [r.x+9,r.y+9]})()"
                )
                await finger("Start", *at2)
                await asyncio.sleep(0.75)
                await finger("End")
                got = await did("repeat")
                expect("a held key repeats", sum(e == ["k", "a", 1] for e in got) > 3 and got[-1] == ["k", "a", 0], got)
                await tap(".askorb", 0.4)
                await check(
                    "the orb opens the prompt",
                    "getComputedStyle($('.under')).display==='block'&&getComputedStyle($('.deck')).display==='none'&&document.activeElement===$('.under textarea')",
                )
                await shot()
                await tap(".askorb", 0.3)
                await js("sock.say({t:'hands',on:false,why:'Stopped on your Mac.'})")
                await asyncio.sleep(0.2)
                await check(
                    "ended on the Mac: back to watching",
                    "!hands&&!$('.deck')&&!!$('.stage > .live')&&getComputedStyle($('.under')).display!=='none'&&$('#toast').textContent==='Stopped on your Mac.'",
                )
                await tap(".steer", 0.6)
                await js("sent.length=0")
                await tap(".stage .bar .icon", 0.9)
                await check(
                    "leaving lets go of the Mac", "sent.some((x)=>x.action==='control.stop')&&!hands&&!$('.stage')"
                )
                await load(1180, 820)
                await js("later.add('a1');deciding=null;close();localStorage.handsKeys='mac';watch('mac')")
                await asyncio.sleep(0.8)
                await tap(".steer", 0.6)
                await check("iPad: control starts", "!!$('.deck .show')")
                await tap(".deck .show", 0.4)
                await shot()
                await did("")
                await c(
                    "Input.dispatchMouseEvent",
                    type="mousePressed",
                    x=600,
                    y=300,
                    button="right",
                    clickCount=1,
                    pointerType="mouse",
                )
                await c(
                    "Input.dispatchMouseEvent",
                    type="mouseReleased",
                    x=600,
                    y=300,
                    button="right",
                    clickCount=1,
                    pointerType="mouse",
                )
                got = await did("mouse")
                expect(
                    "iPad: a mouse works directly", [e[:2] for e in got if e[0] in "du"] == [["d", 1], ["u", 1]], got
                )
                await js("localStorage.clear();hands.end()")
    finally:
        pr.kill()
        pr.wait()
        profile.cleanup()
        srv.shutdown()
    for k, group in {"phone": [x for x in shots if x.width < 700], "ipad": [x for x in shots if x.width > 700]}.items():
        w, h = (300, 650) if k == "phone" else (900, 626)
        if not group:
            continue
        wide = 7 if k == "phone" else 2
        sheet = Image.new("RGB", ((w + 8) * wide, (h + 8) * -(-len(group) // wide)), "#888")
        for i, im in enumerate(group):
            sheet.paste(im.resize((w, h)), ((i % wide) * (w + 8), i // wide * (h + 8)))
        sheet.save(out / f"{k}.png")
    print("pictures in", out)
    print("\n".join(["PROBLEMS", *errors]) if errors else "all good")
    sys.exit(bool(errors))


if __name__ == "__main__":
    asyncio.run(main())
