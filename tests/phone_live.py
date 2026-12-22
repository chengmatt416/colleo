"""The real phone server, run by hand against `wrangler dev` behind a stand-in
for Cloudflare Access, a small proxy that signs the same kind of token. Not part of the test suite: it needs node.

    .venv/bin/python tests/phone_live.py http://localhost:8788
"""

import asyncio
import json
import sys

import httpx
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

BASE = sys.argv[1]
WS = BASE.replace("http", "ws")
MAC = {"CF-Access-Client-Id": "mac", "CF-Access-Client-Secret": "x"}


class Line:
    def __init__(self, ws):
        self.ws = ws

    async def get(self, kind, **match):
        async with asyncio.timeout(5):
            while True:
                m = json.loads(await self.ws.recv())
                if m["t"] == kind and all(m.get(k) == v for k, v in match.items()):
                    return m

    async def put(self, **m):
        await self.ws.send(json.dumps(m))


def mac():
    return connect(f"{WS}/mac/socket", additional_headers=MAC)


def phone(cookie):
    return connect(f"{WS}/api/socket", origin=BASE, additional_headers={"Cookie": cookie})


async def main():
    async with httpx.AsyncClient(base_url=BASE) as http:
        # Who gets in
        for who in ("none", "forged", "expired", "aud", "othermac"):
            for path in ("/", "/app.js", "/api/me", "/mac/socket", f"/file/{'a' * 32}.png"):
                assert (await http.get(path, headers={"x-as": who})).status_code == 403, (who, path)
        assert (await http.get("/public/icon.png", headers={"x-as": "none"})).status_code == 200
        assert (await http.get("/public/manifest.json", headers={"x-as": "none"})).json()["name"] == "Colleo"
        page = await http.get("/")
        assert page.status_code == 200 and "default-src 'none'" in page.headers["content-security-policy"]
        assert (await http.get("/api/me")).status_code == 401
        assert (await http.get("/mac/socket")).status_code == 401  # a person is not the Mac
        assert (await http.get("/", headers=MAC)).status_code == 404  # and the Mac is no person
        print("sign-in ok")

        async with mac() as raw:
            m = Line(raw)
            await m.get("hello")
            await m.put(t="wipe")
            await m.put(t="put", key="team", value={"projects": []})
            await m.put(t="code", code="123456", minutes=10)
            origin = {"Origin": BASE}
            await asyncio.sleep(0.2)
            assert (await http.post("/api/pair", json={"code": "123456"})).status_code == 403  # from another site
            assert (await http.post("/api/pair", json={"code": "000000"}, headers=origin)).status_code == 400
            r = await http.post("/api/pair", json={"code": "123456", "name": "Test phone"}, headers=origin)
            assert r.status_code == 200, r.text
            jar = r.headers["set-cookie"]
            assert all(x in jar for x in ("HttpOnly", "Secure", "SameSite=Strict"))
            cookie = jar.split(";")[0]
            assert (await m.get("devices"))["devices"][0]["name"] == "Test phone"
            assert (
                await http.post("/api/pair", json={"code": "123456"}, headers=origin)
            ).status_code == 400  # once only
            assert (await http.get("/api/me", headers={"Cookie": cookie})).status_code == 200
            assert (
                await http.get("/api/me", headers={"Cookie": cookie, "x-as": "else@example.com"})
            ).status_code == 401
            await m.put(t="code", code="111111", minutes=10)
            await asyncio.sleep(0.1)
            for _ in range(5):
                assert (await http.post("/api/pair", json={"code": "222222"}, headers=origin)).status_code == 400
            await m.get("code.used")
            assert (await http.post("/api/pair", json={"code": "111111"}, headers=origin)).status_code == 400
            print("pairing ok")

            try:
                async with connect(
                    f"{WS}/api/socket", origin="https://evil.example", additional_headers={"Cookie": cookie}
                ):
                    raise AssertionError("another site got in")
            except InvalidStatus as e:
                assert e.response.status_code == 403
            async with phone(cookie) as raw2:
                p = Line(raw2)
                hello = await p.get("hello")
                assert hello["mac"] and hello["docs"]["team"] == {"projects": []} and len(hello["key"]) == 87
                await m.put(t="put", key="chat:1", value=[{"text": "hi"}])
                assert (await p.get("put"))["value"] == [{"text": "hi"}]
                await p.put(t="do", id="q1", cmd={"action": "ask", "text": "x"})
                d = await m.get("do")
                assert d["cmd"]["text"] == "x"
                await m.put(t="reply", to=d["device"], id="q1", ok=True)
                assert (await p.get("reply"))["ok"]
                # Files, with ranges
                name = f"{'c' * 32}.mp4"
                assert (
                    await http.put(f"/file/{name}", content=b"0123456789", headers={"Cookie": cookie, **origin})
                ).status_code == 200
                r = await http.get(f"/file/{name}", headers={"Cookie": cookie, "Range": "bytes=2-5"})
                assert (r.status_code, r.content, r.headers["content-range"]) == (206, b"2345", "bytes 2-5/10"), (
                    r.status_code,
                    r.headers,
                )
                assert (await http.get(f"/mac/file/{name}", headers=MAC)).content == b"0123456789"
                assert (
                    await http.put("/file/x.html", content=b"1", headers={"Cookie": cookie, **origin})
                ).status_code == 404
                await m.put(t="forget", file=name)
                await asyncio.sleep(0.2)
                assert (await http.get(f"/file/{name}", headers={"Cookie": cookie})).status_code == 404
                # Subscriptions go to push services only
                r = await http.post(
                    "/api/push",
                    json={"sub": {"endpoint": "https://evil.example/x", "keys": {"p256dh": "", "auth": ""}}},
                    headers={"Cookie": cookie, **origin},
                )
                assert r.status_code == 500
                # The Mac leaves
                await raw.close()
                assert (await p.get("mac"))["on"] is False
                await p.put(t="do", id="q2", cmd={"action": "ask", "text": "x"})
                assert "offline" in (await p.get("reply", id="q2"))["error"]
                await p.put(t="do", id="q3", cmd={"action": "say", "text": "later"})
                assert (await p.get("reply", id="q3"))["later"]
                async with mac() as raw3:
                    m = Line(raw3)
                    h = await m.get("hello")
                    d = await m.get("do")
                    assert d["cmd"]["text"] == "later"
                    await m.put(t="got", seq=d["seq"])
                    await p.get("mac", on=True)
                    await m.put(t="only", keys=["team"], files=[])
                    assert (await p.get("drop"))["key"] == "chat:1"
                    await m.put(t="remove", id=h["devices"][0]["id"])
                    try:
                        while True:
                            async with asyncio.timeout(5):
                                await raw2.recv()
                    except ConnectionClosed as e:
                        assert e.rcvd.code == 4001
                    assert (await http.get("/api/me", headers={"Cookie": cookie})).status_code == 401
        print("live, files, offline and removal ok")


asyncio.run(main())
