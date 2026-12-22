"""Setting up the phone server in a Cloudflare account that is made up here."""

import asyncio
import functools
import json

import httpx
import pytest

from colleo.phone import cloudflare as cf

OWNER = "you@example.com"
MEMBERS = {"cloudflare_account_member": {"account_id": "a1"}}


def run_async(f):
    @functools.wraps(f)
    def sync(*a, **k):
        asyncio.run(asyncio.wait_for(f(*a, **k), 30))

    return sync


class Account:
    """Just enough of Cloudflare's API, and of the server it then runs."""

    def __init__(self, **odd):
        self.odd, self.calls, self.scripts, self.open, self.apps, self.org, self.sub = (
            odd,
            [],
            {},
            False,
            {},
            None,
            None,
        )
        self.accounts = [{"id": "a1", "name": f"{OWNER}'s Account"}]
        self.buckets, self.idps, self.tokens = [], [], []

    def __call__(self, q: httpx.Request) -> httpx.Response:
        if q.url.host != "api.cloudflare.com":
            return self.server(q)
        path = q.url.path.removeprefix("/client/v4").removeprefix("/accounts/a1")
        body = json.loads(q.content) if q.headers.get("content-type", "").startswith("application/json") else None
        self.calls.append((q.method, path))
        assert q.headers["authorization"] == "Bearer good" or self.fail(9109, "Invalid access token", 403)
        if path in self.odd:
            return self.fail(*self.odd[path])
        ok = lambda result: httpx.Response(200, json={"success": True, "result": result})  # noqa: E731
        match q.method, path:
            case "GET", "/accounts":
                return ok(self.accounts)
            case "GET", "/workers/subdomain":
                return ok({"subdomain": self.sub}) if self.sub else self.fail(10007, "none", 404)
            case "PUT", "/workers/subdomain":
                self.sub = body["subdomain"]
                return ok(body)
            case "POST", "/r2/buckets":
                self.buckets.append(body["name"])
                return ok(body)
            case "GET", "/access/organizations":
                return ok(self.org) if self.org else self.fail(1, "none", 404)
            case "POST", "/access/organizations":
                self.org = {"auth_domain": "calm-owl.cloudflareaccess.com"}
                return ok(self.org)
            case "GET", "/access/identity_providers":
                return ok(self.idps)
            case "POST", "/access/identity_providers":
                self.idps.append(body)
                return ok(body)
            case "POST", "/access/service_tokens":
                self.tokens.append(body)
                return ok({"id": "t1", "client_id": "mac.access", "client_secret": "s3cret"})
            case "POST" | "PUT", p if p.startswith("/access/apps"):
                key = p.rpartition("/")[2] if q.method == "PUT" else f"app{len(self.apps)}"
                self.apps[key] = body
                return ok({"id": key, "aud": "aud1"})
            case "GET", "/workers/scripts":
                return ok([{"id": k, "migration_tag": "v1"} for k in self.scripts])
            case "PUT", p:
                self.scripts[p.rpartition("/")[2]] = q.content
                return ok({})
            case "POST", p if p.endswith("/subdomain"):
                assert self.apps, "an address before the sign-in"
                self.open = body["enabled"]
                return ok({})
        raise AssertionError((q.method, path))

    def fail(self, code, message, status=400):
        return httpx.Response(status, json={"success": False, "errors": [{"code": code, "message": message}]})

    def server(self, q):
        assert self.open
        if q.headers.get("cf-access-client-secret") == "s3cret":
            return httpx.Response(404, json={"error": "There is nothing here."})
        return (
            httpx.Response(200, text="hello")
            if self.odd.get("open")
            else httpx.Response(302, headers={"location": "https://calm-owl.cloudflareaccess.com"})
        )


async def run(cloud, state=None, token="good", **kw):
    state, saves = {} if state is None else state, []
    await cf.deploy(
        token,
        state,
        lambda: saves.append(dict(state)),
        lambda t: None,
        transport=httpx.MockTransport(cloud),
        wait=0,
        **kw,
    )
    return state


@run_async
async def test_one_token_sets_everything_up_behind_the_sign_in():
    a = Account()
    s = await run(a)
    host = s["host"]
    assert s["url"] == f"https://{host}" and host == f"{s['name']}.{a.sub}.workers.dev"
    door, icon = a.apps["app0"], a.apps["app1"]
    assert door["domain"] == host and [p["decision"] for p in door["policies"]] == ["allow", "non_identity"]
    assert door["policies"][0]["include"] == [{"email": {"email": OWNER}}, MEMBERS]
    assert icon["domain"] == f"{host}/public" and [i["type"] for i in a.idps] == ["onetimepin", "cloudflare"]
    assert a.idps[1]["config"] == {"restrict_to_account_members": True}
    sent = a.scripts[s["name"]]
    for name in cf.FILES:
        assert f'filename="{name}"'.encode() in sent
    assert b"new_sqlite_classes" in sent and b"s3cret" not in sent
    assert "good" not in json.dumps(s)  # the token is not kept
    # Again, for a newer version: nothing is made twice and the data stays.
    a.calls.clear()
    await run(a, s)
    assert b"new_sqlite_classes" not in a.scripts[s["name"]]
    assert len(a.buckets) == len(a.tokens) == len(a.scripts) == 1 and len(a.apps) == len(a.idps) == 2


@run_async
async def test_a_setup_that_broke_off_goes_on():
    a, s = Account(**{"/access/service_tokens": (10000, "Authentication error", 403)}), {}
    with pytest.raises(cf.SetupError, match="Access: Service Tokens") as e:
        await run(a, s)
    assert e.value.needs == "token" and not a.open and s["name"] in a.buckets
    a.odd.clear()
    await run(a, s)
    assert a.open and a.buckets == [s["name"]]


@pytest.mark.parametrize(
    "odd,needs,word",
    [
        ({"/r2/buckets": (10042, "enable R2")}, "retry", "R2"),
        ({"open": True}, "retry", "sign-in did not protect"),
    ],
)
@run_async
async def test_what_is_wrong_is_said_and_nothing_stays_open(odd, needs, word):
    a, s = Account(**odd), {}
    with pytest.raises(cf.SetupError, match=word) as e:
        await run(a, s)
    assert e.value.needs == needs and not a.open and "url" not in s


@run_async
async def test_it_asks_for_what_it_cannot_know():
    a = Account()
    a.accounts = [{"id": "a1", "name": "One"}, {"id": "a2", "name": "Two"}]
    with pytest.raises(cf.SetupError) as e:
        await run(a)
    assert e.value.needs == "account" and [o["name"] for o in e.value.options] == ["One", "Two"]
    with pytest.raises(cf.SetupError) as e:
        await run(a, account="a1")
    assert e.value.needs == "email"
    s = {}
    with pytest.raises(cf.SetupError):
        await run(a, s, account="a1")
    await run(a, s, email="Me@Example.com")  # the account is remembered
    assert (
        a.apps["app0"]["policies"][0]["include"] == [{"email": {"email": "me@example.com"}}, MEMBERS]
        and s["account"] == "a1"
    )


@run_async
async def test_no_connection_is_not_a_crash():
    def down(q):
        raise httpx.ConnectError("no route")

    with pytest.raises(cf.SetupError, match="could not be reached"):
        await run(down)
