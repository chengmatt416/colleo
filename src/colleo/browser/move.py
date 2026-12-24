"""Moves a tab from one browser to another: Colleo's own and the user's Ardia.

It arrives with its sign-in, its storage, the pages before it, what was typed
and chosen, how far it was scrolled, and the same in its embedded pages. What
a script only keeps in its memory cannot leave a running page: such a page
starts anew at the same address. Passwords, card numbers and chosen files are
never read; the user puts them in again.

It all goes from one program on this computer to the other through a local
connection. Nothing of it reaches a model, a log or a file.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
from collections.abc import Awaitable, Callable
from pathlib import Path
from urllib.parse import urlsplit

from .bridge import EMPTY, SCRIPT, Protocol, origin

PAGE = Path(__file__).with_name("page.js")
PAGES_BEFORE = 8
LOAD_S = 12
MOST = 900_000  # of one message; the framework takes 1 MB


class Direct:
    """A tab of Colleo's own browser."""

    def __init__(self, p: Protocol, target: str):
        self.p, self.target, self.s = p, target, ""

    async def __aenter__(self):
        self.s = (await self.p.call("Target.attachToTarget", targetId=self.target, flatten=True))["sessionId"]
        return self

    async def __aexit__(self, *_):
        await self.p.call("Target.detachFromTarget", sessionId=self.s)

    async def call(self, method: str, child: str | None = None, **params) -> dict:
        return await self.p.call(method, child or self.s, **params)

    async def children(self) -> list[str]:
        self.p.children.clear()
        await self.call("Target.setAutoAttach", autoAttach=True, waitForDebuggerOnStart=False, flatten=True)
        return list(self.p.children)

    async def empty(self, url: str) -> None:
        """An empty page at that address. Nothing is asked of the website."""
        await self.call("Fetch.enable")
        await self.call("Page.navigate", url=url)
        await self.call("Runtime.evaluate", expression="1")
        await self.call("Fetch.disable")

    async def real(self) -> None:
        """From here on pages come from the websites again."""


class ByFramework:
    """A tab of the user's own Ardia: only through the framework, which Ardia
    asks the user about, and which keeps the key to it for itself."""

    def __init__(self, run: Callable[..., Awaitable[dict]]):
        self.run = run  # (argv..., stdin=) -> data
        self.seen: int | None = None  # the last event, once pages are held back

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_):
        pass

    async def call(self, method: str, child: str | None = None, **params) -> dict:
        where = ("--cdp-session", child) if child else ()
        r = await self.run("cdp", method, "--params", "-", *where, stdin=json.dumps(params))
        return r.get("result") or {}

    async def children(self) -> list[str]:
        await self.call("Target.setAutoAttach", autoAttach=True, waitForDebuggerOnStart=False, flatten=True)
        out = []
        for c in (await self.run("cdp", "session")).get("children") or []:
            if isinstance(c, dict) and c.get("type") == "iframe":
                out.append(c.get("sessionId") or "")
        return [c for c in out if c]

    async def empty(self, url: str) -> None:
        if self.seen is None:
            await self.call("Fetch.enable", patterns=[{"urlPattern": "*", "resourceType": "Document"}])
            self.seen = (await self.run("cdp", "session")).get("next") or 0
        # Not Page.navigate: the framework would wait for it, and our answer for the framework.
        go = f"setTimeout(() => {{ location.href = {json.dumps(url)} }}), 1"
        await self.call("Runtime.evaluate", expression=go, userGesture=True)
        e = (await self.run("cdp", "wait", "Fetch.requestPaused", "--since", str(self.seen)))["event"]
        self.seen = e["seq"]
        head = [{"name": "Content-Type", "value": "text/html"}, {"name": "Cache-Control", "value": "no-store"}]
        what = e["params"]["requestId"]
        await self.call("Fetch.fulfillRequest", requestId=what, responseCode=200, responseHeaders=head, body=EMPTY)
        there = "new Promise(r => document.readyState === 'complete' ? r(1) : addEventListener('load', () => r(1)))"
        await self.call("Runtime.evaluate", expression=there, awaitPromise=True)

    async def real(self) -> None:
        if self.seen is not None:
            await self.call("Fetch.disable")


async def _frames(tab) -> list[tuple[str, str | None, int]]:
    """(address, child, world) of the page and every page embedded in it."""
    out = []

    async def tree(child: str | None, node: dict) -> None:
        f = node["frame"]
        w = await tab.call("Page.createIsolatedWorld", child, frameId=f["id"], worldName="colleo")
        if "executionContextId" in w:
            out.append((f["url"], child, w["executionContextId"]))
        for below in node.get("childFrames") or []:
            await tree(child, below)

    for child in [None, *await tab.children()]:  # an embedded page of another website runs apart
        r = await tab.call("Page.getFrameTree", child)
        if "frameTree" in r:
            await tree(child, r["frameTree"])
    return out


async def _in(tab, frame: tuple[str, str | None, int], expression: str):
    r = await tab.call(
        "Runtime.evaluate", frame[1], contextId=frame[2], expression=expression, awaitPromise=True, returnByValue=True
    )
    return (r.get("result") or {}).get("value")


async def _value(tab, expression: str):
    r = await tab.call("Runtime.evaluate", expression=expression, awaitPromise=True, returnByValue=True)
    return (r.get("result") or {}).get("value")


def _text(file: Path) -> str:
    return f"({file.read_text(encoding='utf-8').strip()})"


async def read(tab) -> dict:
    past = await tab.call("Page.getNavigationHistory")
    entries = past["entries"][: past["currentIndex"] + 1]
    frames, storage = [], {}
    for f in await _frames(tab):
        got = await _in(tab, f, f"{_text(PAGE)}.read()")
        if not isinstance(got, dict):
            continue
        frames.append(got)
        o = origin(got["url"])
        if o and o not in storage and isinstance(kept := await _in(tab, f, f"{_text(SCRIPT)}.dump()"), dict):
            storage[o] = kept
    urls = [f["url"] for f in frames if origin(f["url"])]
    if not origin(entries[-1]["url"]) or not urls:
        raise ValueError("this page cannot be moved")
    return {
        "url": entries[-1]["url"],
        "before": [e["url"] for e in entries[:-1] if origin(e["url"])][-PAGES_BEFORE:],
        "sent": entries[-1].get("transitionType") == "form_submit",
        "frames": frames,
        "storage": storage,
        "cookies": (await tab.call("Network.getCookies", urls=urls)).get("cookies") or [],
    }


def _param(c: dict) -> dict:
    keep = ("name", "value", "domain", "path", "secure", "httpOnly", "sameSite", "priority", "partitionKey")
    out = {k: c[k] for k in keep if k in c}
    if not c["domain"].startswith("."):  # for this host only
        out["url"] = f"{'https' if c.get('secure') else 'http'}://{out.pop('domain')}{c['path']}"
    if not c.get("session") and c.get("expires", -1) > 0:
        out["expires"] = c["expires"]
    return out


async def write(tab, what: dict) -> dict:
    """Into an empty tab. {"done", "wanted"}: how much of what was typed came back."""
    if what["cookies"]:
        r = await tab.call("Network.setCookies", cookies=[_param(c) for c in what["cookies"]])
        if "error" in r:  # one that is refused does not stop the others
            for c in what["cookies"]:
                await tab.call("Network.setCookies", cookies=[_param(c)])
    await tab.call("Page.enable")
    for o, kept in what["storage"].items():
        if not kept.get("local") and not kept.get("dbs"):
            continue
        if len(json.dumps(kept)) > MOST:
            kept = kept | {"dbs": []}
        with contextlib.suppress(TimeoutError):
            await tab.empty(o + "/")
            await _value(tab, f"{_text(SCRIPT)}.load({json.dumps(kept)})")

    sessions = {}
    for f in what["frames"]:
        sessions.setdefault(f["origin"], f["session"])
    first = f"""(() => {{ const all = {json.dumps(sessions)}[location.origin];
        if (all) try {{ if (!sessionStorage.length) for (const k in all) sessionStorage.setItem(k, all[k]); }} catch {{}} }})()"""
    for i, url in enumerate(what["before"]):  # the way back is there; nothing is asked of the websites
        await tab.empty(url)
        if i == 0:
            await tab.call("Page.resetNavigationHistory")
    await tab.real()
    once = (await tab.call("Page.addScriptToEvaluateOnNewDocument", source=first)).get("identifier")
    r = await tab.call("Page.navigate", url=what["url"])
    if r.get("errorText"):
        raise ConnectionError(f"the page did not open ({r['errorText']})")
    for _ in range(LOAD_S * 5):
        await asyncio.sleep(0.2)
        if await _value(tab, "document.readyState") == "complete":
            break
    if once:
        await tab.call("Page.removeScriptToEvaluateOnNewDocument", identifier=once)
    if not what["before"]:
        await tab.call("Page.resetNavigationHistory")
    await asyncio.sleep(0.3)  # what the page builds after it is loaded
    left, done, wanted = list(what["frames"]), 0, 0
    for i, f in enumerate(await _frames(tab)):
        mine = next((x for x in left if x["url"] == f[0]), left[0] if i == 0 and left else None)
        if mine is None:
            continue
        left.remove(mine)
        got = await _in(tab, f, f"{_text(PAGE)}.write({json.dumps(mine)})") or {}
        done, wanted = done + got.get("done", 0), wanted + sum(x is not None for x in mine["fields"])
    return {
        "done": done, "wanted": wanted, "secrets": sum(f["left"] for f in what["frames"]),
        "url": what["url"], "sent": what["sent"],
    }  # fmt: skip


def words(r: dict) -> str:
    """What the helper should know about a tab that arrived."""
    out = [f"The page of {urlsplit(r['url']).hostname} arrived with its sign-in, storage and the pages before it."]
    if r["done"] < r["wanted"]:
        out.append("Not everything that was typed could be put back: look before you go on.")
    if r["secrets"]:
        out.append("Passwords are never moved: the user puts them in again.")
    if r["sent"]:
        out.append("The page came from a form that was sent. It was only opened again, not sent again.")
    return " ".join(out)
