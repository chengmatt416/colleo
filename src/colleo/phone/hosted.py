"""Colleo's own server: signing this Mac in, and the seal on everything that
goes through it. The other end is hosted/app/link.js.txt; both make the same
boxes: 12 random bytes and AES-256-GCM, bound to what the box is for.

The server is a stranger here. It can delay or lose messages, but it cannot
read them, change them, or make up a command: a phone gets its key only after
proving that it knows the code this Mac shows."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import struct
import time
from collections import deque
from contextlib import suppress
from pathlib import Path

import httpx
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from websockets.exceptions import ConnectionClosedOK

URL = "https://colleo.ideastone.tech"
PAGES = "https://raw.githubusercontent.com/chengmatt416/colleo/main/hosted/pages.json"  # fingerprints of every version we served
AGENT = "Colleo/1.0"
ABC = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
LETTERS, TRIES = 12, 5
PART, OVER = 1 << 20, 28
FRESH = 300  # seconds a command may be on its way
LATER = {"say", "board.add"}  # these may wait on the server for a Mac that is off
CSP = "script-src 'self';"
SERVED = ("/app", "/app.js", "/link.js", "/sw.js", "/app.css", "/words.txt")


def b64(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def unb64(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def shut(key: bytes, what: str, data: bytes) -> bytes:
    iv = os.urandom(12)
    return iv + AESGCM(key).encrypt(iv, data, what.encode())


def unshut(key: bytes, what: str, box: bytes) -> bytes:
    return AESGCM(key).decrypt(box[:12], box[12:], what.encode())


def seal(key: bytes, what: str, value) -> str:
    return b64(shut(key, what, json.dumps(value, ensure_ascii=False).encode()))


def unseal(key: bytes, what: str, box: str):
    return json.loads(unshut(key, what, unb64(box)))


def new_code() -> str:
    return "".join(secrets.choice(ABC) for _ in range(LETTERS))


def agree(private: ec.EllipticCurvePrivateKey, phone_pub: bytes, code: str) -> tuple[bytes, bytes]:
    """(the device's key, the key for proofs). Slow on purpose: about a fifth of a second."""
    mine = private.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    shared = private.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), phone_pub))
    both = mine + phone_pub
    root = shared + hashlib.pbkdf2_hmac("sha256", code.encode(), both, 600_000)
    a, b = (
        HKDF(algorithm=hashes.SHA256(), length=32, salt=both, info=i).derive(root)
        for i in (b"colleo device", b"colleo proof")
    )
    return a, b


def shut_file(key: bytes, name: str, data: bytes) -> bytes:
    n = max(1, -(-len(data) // PART))
    return b"".join(shut(key, f"file|{name}|{i}|{n}", data[i * PART : (i + 1) * PART]) for i in range(n))


def unshut_file(keys: list[bytes], name: str, data: bytes) -> bytes:
    n = max(1, -(-len(data) // (PART + OVER)))
    for key in keys:
        with suppress(InvalidTag):
            return b"".join(
                unshut(key, f"file|{name}|{i}|{n}", data[i * (PART + OVER) : (i + 1) * (PART + OVER)]) for i in range(n)
            )
    raise ValueError("the file was changed on its way")


class Stored:
    """The server's list of files, asked by their real names."""

    def __init__(self, names, hidden):
        self.names, self.hidden = set(names), hidden

    def __contains__(self, name) -> bool:
        return self.hidden("file", name) in self.names

    def add(self, name) -> None:
        self.names.add(self.hidden("file", name))


class Keys:
    """What this Mac keeps for the phones, inside phone.json."""

    def __init__(self, state: dict, save):
        self.state, self.save = state, save
        state.setdefault("keys", [b64(os.urandom(32))])
        state.setdefault("names", b64(os.urandom(32)))
        state.setdefault("paired", {})  # device id -> {key, name}
        state.setdefault("seen", [])

    @property
    def content(self) -> list[bytes]:
        return [unb64(k) for k in self.state["keys"]]

    def device(self, id: str) -> bytes | None:
        d = self.state["paired"].get(id)
        return d and unb64(d["key"])

    def hidden(self, kind: str, name: str) -> str:
        return hmac.new(unb64(self.state["names"]), f"{kind}|{name}".encode(), "sha256").hexdigest()[:32]

    def ring(self, id: str, key: bytes) -> str:
        return seal(key, f"keys|{id}", {"keys": self.state["keys"], "names": self.state["names"]})

    def turn(self) -> None:
        """A new key for what comes next; the older ones only open old files."""
        self.state["keys"] = [b64(os.urandom(32)), *self.state["keys"][:20]]
        self.save()


class Line:
    """Looks like the connection to a server of the user's own (link.py), and
    seals and opens on the way."""

    def __init__(self, ws, keys: Keys, again):
        self.ws, self.keys, self.again = ws, keys, again  # again(): every document has to be sent anew
        self.code, self.private, self.tries, self.until = "", None, 0, 0.0
        self.out: deque[str] = deque()

    async def close(self) -> None:
        await self.ws.close()

    async def _send(self, d: dict) -> None:
        await self.ws.send(json.dumps(d))

    async def send(self, message: str | bytes) -> None:
        k = self.keys
        if isinstance(message, bytes):  # a live picture: 8 letters for the phone, then the picture
            id = message[:8].decode().strip()
            if key := k.device(id):
                await self.ws.send(
                    message[:8] + shut(key, f"live|{id}", struct.pack(">d", time.time() * 1000) + message[8:])
                )
            return
        m = json.loads(message)
        match m["t"]:
            case "put":
                name = k.hidden("doc", m["key"])
                await self._send(
                    {
                        "t": "put",
                        "key": name,
                        "box": seal(k.content[0], f"doc|{name}", {"key": m["key"], "value": m["value"]}),
                    }
                )
            case "only":
                await self._send(
                    {
                        "t": "only",
                        "keys": [k.hidden("doc", x) for x in m["keys"]],
                        "files": [k.hidden("file", x) for x in m["files"]],
                    }
                )
            case "forget":
                await self._send({"t": "forget", "file": k.hidden("file", m["file"])})
            case "notify":
                box = {x: v for x, v in m.items() if x not in ("t", "urgent")}
                await self._send(
                    {"t": "notify", "urgent": m.get("urgent") is True, "box": seal(k.content[0], "push", box)}
                )
            case "code":
                self.code, self.tries, self.until = m["code"], 0, time.time() + m["minutes"] * 60
                self.private = ec.generate_private_key(ec.SECP256R1())
                pub = self.private.public_key().public_bytes(
                    serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
                )
                await self._send({"t": "code", "pub": b64(pub), "minutes": m["minutes"]})
            case "remove":
                await self._send(m)
                if k.state["paired"].pop(m["id"], None):
                    k.turn()  # the removed phone knows the old key
                    for id in k.state["paired"]:
                        await self._send({"t": "keys", "device": id, "box": k.ring(id, k.device(id))})
                    self.again()
            case "wipe":
                k.state["paired"] = {}
                await self._send(m)
            case "got":
                await self._send(m)
            case _:  # reply, voice, hands: for one phone
                id = m.get("to")
                if key := k.device(str(id)):
                    await self._send(
                        {"t": "to", "to": id, "box": seal(key, f"to|{id}", {**m, "at": time.time() * 1000})}
                    )

    def __aiter__(self):
        return self

    async def __anext__(self) -> str:
        while not self.out:
            try:
                raw = await self.ws.recv()
            except ConnectionClosedOK:
                raise StopAsyncIteration from None
            m = await self._came(json.loads(raw))
            if m:
                self.out.append(json.dumps(m))
        return self.out.popleft()

    async def _came(self, m: dict) -> dict | None:
        k = self.keys
        match m.get("t"):
            case "hello" | "devices":
                known = k.state["paired"]
                m["devices"] = [
                    {**d, "name": known[d["id"]]["name"]} for d in m.get("devices") or [] if d.get("id") in known
                ]
                return m
            case "pair":
                return await self._pair(m)
            case "up":
                return self._up(m)
        return None

    async def _pair(self, m: dict) -> dict | None:
        k = self.keys
        id, answer = str(m.get("device") or ""), {"t": "paired", "device": m.get("device"), "ok": False}
        if not self.code or time.time() > self.until:
            await self._send(answer)
            return None
        self.tries += 1  # before the work, so that many at once do not get more
        last = self.tries >= TRIES
        try:
            key, proof = await asyncio.to_thread(agree, self.private, unb64(m["pub"]), self.code)
            right = hmac.compare_digest(hmac.digest(proof, f"phone|{m['name']}".encode(), "sha256"), unb64(m["proof"]))
            name = str(unseal(key, "name", m["name"]))[:40] if right else ""
        except (ValueError, KeyError, TypeError, InvalidTag):
            right = False
        if not right:
            if last:
                self.code = ""
                await self._send({"t": "code", "pub": None, "minutes": 0})
            await self._send({**answer, "last": last})
            return {"t": "code.used"} if last else None
        self.code = ""
        k.state["paired"][id] = {"key": b64(key), "name": name}
        k.save()
        ring = k.ring(id, key)
        await self._send(
            {
                **answer,
                "ok": True,
                "keys": ring,
                "proof": b64(hmac.digest(proof, f"mac|{id}|{ring}".encode(), "sha256")),
            }
        )
        return None

    def _up(self, m: dict) -> dict | None:
        """Something a phone asks for, if it is really from it, new, and not a repeat."""
        id, k = str(m.get("device") or ""), self.keys
        # Whatever is wrong with a waiting message, it must not come back for ever.
        gone = {"t": "nothing", "seq": m["seq"]} if m.get("seq") is not None else None
        key = k.device(id)
        try:
            d = unseal(key, f"up|{id}", m["box"]) if key else None
        except (InvalidTag, ValueError):
            d = None
        if not isinstance(d, dict) or d.get("t") not in ("do", "frame", "film", "hands"):
            return gone
        waits = d["t"] == "do" and isinstance(d.get("cmd"), dict) and d["cmd"].get("action") in LATER
        if not waits and abs(time.time() - float(d.get("at") or 0) / 1000) > FRESH:
            return gone
        if d["t"] == "do":
            mark = f"{id}/{d.get('id')}"
            if mark in k.state["seen"]:
                return gone
            k.state["seen"] = [*k.state["seen"][-999:], mark]
            k.save()
        return {
            **{x: v for x, v in d.items() if x != "at"},
            "device": id,
            **({"seq": m["seq"]} if m.get("seq") is not None else {}),
        }


# ------------------------------------------------------------ the account
class Account:
    """This Mac's sign-in at Colleo's server, for the phone and for the included AI."""

    def __init__(self, folder: Path, url: str = "", transport=None):
        self.path, self.url, self.transport = (
            folder / "account.json",
            url or os.environ.get("COLLEO_SERVER") or URL,
            transport,
        )
        try:
            self.state = json.loads(self.path.read_text())
        except (OSError, ValueError):
            self.state = {}

    @property
    def token(self) -> str:
        return str(self.state.get("token") or "")

    @property
    def headers(self) -> dict:
        return {"Authorization": f"Bearer {self.token}", "User-Agent": AGENT}

    def http(self, timeout=30) -> httpx.AsyncClient:
        return httpx.AsyncClient(timeout=timeout, transport=self.transport, headers={"User-Agent": AGENT})

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(self.state, f)

    def begin(self) -> tuple[str, str, str]:
        """(the page to open, the number to compare, the secret that fetches the token)"""
        verifier, number = secrets.token_urlsafe(32), f"{secrets.randbelow(100):02d}"
        return f"{self.url}/mac?c={hashlib.sha256(verifier.encode()).hexdigest()}&n={number}", number, verifier

    async def wait(self, verifier: str, minutes=15) -> bool:
        end = time.monotonic() + minutes * 60
        async with self.http() as http:
            while time.monotonic() < end:
                with suppress(httpx.HTTPError, ValueError):
                    d = (await http.post(f"{self.url}/api/mac/token", json={"verifier": verifier})).json()
                    if d.get("token"):
                        self.state = {k: d.get(k) for k in ("token", "email", "server", "ai")}
                        self.save()
                        return True
                await asyncio.sleep(2)
        return False

    async def look(self) -> dict | None:
        """What the account has now; None when nobody can say. A refused token signs this Mac out."""
        if not self.token:
            return None
        try:
            async with self.http() as http:
                r = await http.get(f"{self.url}/api/mac/me", headers=self.headers)
        except httpx.HTTPError:
            return None
        if r.status_code == 401:
            self.forget()
        if r.status_code != 200:
            return None
        d = r.json()
        self.state |= {k: d.get(k) for k in ("email", "server", "ai", "purse")}
        self.save()
        return d

    def forget(self) -> None:
        self.state = {}
        self.path.unlink(missing_ok=True)

    async def leave(self) -> None:
        with suppress(httpx.HTTPError):
            async with self.http() as http:
                await http.post(f"{self.url}/api/mac/out", headers=self.headers)
        self.forget()


# ------------------------------------------------------------ is the server's app the one we published?
# Cloudflare adds a script of its own to pages. Without a source it cannot run
# under the page's rules (CSP above), so it is taken out before comparing.
_ADDED = re.compile(rb"<script>(?:(?!</script>).)*/cdn-cgi/challenge-platform/(?:(?!</script>).)*</script>", re.S)


def fingerprint(path: str, body: bytes) -> str:
    return hashlib.sha256(_ADDED.sub(b"", body) if path == "/app" else body).hexdigest()


async def genuine(account: Account) -> str:
    """ "" when every file of the phone app is one we published, "unknown" when
    that cannot be found out now, or the name of the file that differs."""
    try:
        async with account.http() as http:
            mine = json.loads(Path(__file__).with_name("pages.json").read_text())
            got = {}
            for p in SERVED:
                r = await http.get(account.url + p)
                if r.status_code != 200:
                    return "unknown"
                if p == "/app" and CSP not in r.headers.get("content-security-policy", ""):
                    return p
                got[p] = fingerprint(p, r.content)
            wrong = [p for p, h in got.items() if h not in mine.get(p, [])]
            if not wrong:
                return ""
            r = await http.get(PAGES)
            if r.status_code != 200:
                return "unknown"
            listed = r.json()
            return next((p for p in wrong if got[p] not in listed.get(p, [])), "")
    except (httpx.HTTPError, OSError, ValueError):
        return "unknown"
