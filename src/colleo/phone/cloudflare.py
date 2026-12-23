"""Puts the phone server into the user's own Cloudflare account.

One API token, used for the setup and never stored. Order matters: Access (the
sign-in) exists before the server has an address, and the result is checked
from outside. Every made thing is written down at once, so a setup that broke
off goes on where it was.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import re
import secrets
from pathlib import Path
from urllib.parse import quote

import httpx

API = "https://api.cloudflare.com/client/v4"
AGENT = "Colleo/1.0 (phone setup)"
WORKER = Path(__file__).with_name("worker")
FILES = {
    "index.js": "application/javascript+module",
    "access.js": "application/javascript+module",
    "push.js": "application/javascript+module",
    "room.js": "application/javascript+module",
    "app.html": "text/plain",
    "app.css": "text/plain",
    "app.js.txt": "text/plain",
    "sw.js.txt": "text/plain",
    "words.txt": "text/plain",
    "icon.png": "application/octet-stream",
}
DATE = "2026-12-01"
TAG = "v1"
DOOR = "members"  # who may sign in; part of the version, so an older server is offered the update
# What the token may do. Cloudflare drops keys it does not know without a word,
# and has not published one for service tokens: see SERVICE_TOKENS.
PERMISSIONS = [
    {"key": k, "type": t}
    for k, t in (
        ("workers_scripts", "edit"),
        ("workers_r2", "edit"),
        ("access", "edit"),
        ("access_acct", "edit"),
        ("access_service_tokens", "edit"),
        ("account_settings", "read"),
    )
]
TOKEN_PAGE = (
    "https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys="
    + quote(json.dumps(PERMISSIONS, separators=(",", ":")), safe="")
    + "&accountId=*&zoneId=all&name=Colleo%20phone%20setup"
)
SERVICE_TOKENS = "Access: Service Tokens"


class SetupError(Exception):
    """In plain words, with where to go. `needs`: what the user must give."""

    def __init__(self, message: str, needs: str = "", options: list[dict] | None = None, link: str = ""):
        super().__init__(message)
        self.needs, self.options, self.link = needs, options or [], link


def version() -> str:
    h = hashlib.sha256(DOOR.encode())
    for name in FILES:
        h.update((WORKER / name).read_bytes())
    return h.hexdigest()[:16]


class Cloudflare:
    def __init__(self, token: str, transport: httpx.AsyncBaseTransport | None = None):
        self.http = httpx.AsyncClient(
            base_url=API,
            timeout=60,
            transport=transport,
            headers={"Authorization": f"Bearer {token}", "User-Agent": AGENT},
        )

    async def call(self, method: str, path: str, permission: str, *, missing_ok=False, **kw):
        try:
            r = await self.http.request(method, path, **kw)
        except httpx.HTTPError as exc:
            raise SetupError(
                f"Cloudflare could not be reached ({type(exc).__name__}). Check your internet connection and try again."
            ) from None
        try:
            d = r.json()
        except ValueError:
            d = {}
        if r.is_success and d.get("success", True):
            return d.get("result")
        if missing_ok and r.status_code == 404:
            return None
        errors = d.get("errors") or [{}]
        code, said = errors[0].get("code"), str(errors[0].get("message") or f"error {r.status_code}")[:200]
        if r.status_code == 401 or code in (6003, 9109, 1000):
            raise SetupError(
                "Cloudflare does not accept this token. Create a new one and paste all of it.", needs="token"
            )
        if r.status_code == 403 or code == 10000:
            raise SetupError(
                f"The token may not use “{permission}”. On Cloudflare's token page, add “{permission}” with Edit, then paste the new token.",
                needs="token",
            )
        e = SetupError(f"Cloudflare said: {said}")
        e.code = code
        raise e

    async def close(self):
        await self.http.aclose()


async def deploy(
    token: str, state: dict, save, say, *, email: str = "", account: str = "", transport=None, wait: float = 3
) -> None:
    """Fill `state` until the server runs. `save()` keeps it, `say(text)` shows the step."""
    cf = Cloudflare(token.strip(), transport)
    try:
        await _deploy(cf, state, save, say, email.strip(), account, transport, wait)
    finally:
        await cf.close()


async def _deploy(cf, state, save, say, email, account, transport, wait):
    say("Looking at your account")
    accounts = await cf.call("GET", "/accounts", "Account Settings", params={"per_page": 50}) or []
    if not accounts:
        raise SetupError(
            "This token reaches no account. Under Account Resources choose your account, then paste the new token.",
            needs="token",
        )
    made = state.get("bucket") and state.get("account")  # things already exist there
    wanted = made or account or state.get("account")
    chosen = (
        next((a for a in accounts if a["id"] == wanted), None)
        if wanted
        else accounts[0]
        if len(accounts) == 1
        else None
    )
    if chosen is None:
        if made:
            raise SetupError(
                "This token is for another Cloudflare account than the phone server. Use the account you set it up with.",
                needs="token",
            )
        raise SetupError(
            "Which Cloudflare account should it be in?",
            needs="account",
            options=[{"id": a["id"], "name": a["name"]} for a in accounts],
        )
    state["account"] = chosen["id"]
    save()
    found = re.search(r"[^\s@'\"<>]+@[^\s@'\"<>]+\.[a-z]{2,}", str(chosen.get("name")), re.I)
    email = email or state.get("email") or (found.group(0) if found else "")
    if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
        raise SetupError("Which email address do you want to sign in with on your phone?", needs="email")
    a = f"/accounts/{chosen['id']}"
    state["email"] = email.lower()
    state.setdefault("name", f"colleo-{secrets.token_hex(3)}")
    save()
    name = state["name"]

    sub = await cf.call("GET", f"{a}/workers/subdomain", "Workers Scripts", missing_ok=True)
    if not (sub or {}).get("subdomain"):
        sub = await cf.call(
            "PUT", f"{a}/workers/subdomain", "Workers Scripts", json={"subdomain": f"colleo-{secrets.token_hex(4)}"}
        )
    host = f"{name}.{sub['subdomain']}.workers.dev"

    say("Making a place for pictures and videos")
    if not state.get("bucket"):
        try:
            await cf.call("POST", f"{a}/r2/buckets", "Workers R2 Storage", json={"name": name})
        except SetupError as exc:
            if getattr(exc, "code", None) == 10042:
                raise SetupError(
                    "Turn on R2 storage in Cloudflare once. It has a free amount, but Cloudflare asks for a payment method. Then press Try again.",
                    needs="retry",
                    link=f"https://dash.cloudflare.com/{chosen['id']}/r2/overview",
                ) from None
            if getattr(exc, "code", None) != 10004:  # 10004: it is already ours
                raise
        state["bucket"] = name
        save()

    say("Setting up the sign-in")
    org = await cf.call(
        "GET", f"{a}/access/organizations", "Access: Organizations, Identity Providers, and Groups", missing_ok=True
    )
    if not (org or {}).get("auth_domain"):
        try:
            org = await cf.call(
                "POST",
                f"{a}/access/organizations",
                "Access: Organizations, Identity Providers, and Groups",
                json={"name": "Colleo"},
            )
        except SetupError as exc:
            if exc.needs:
                raise
            raise SetupError(
                "Open Zero Trust in Cloudflare once and choose the free plan. Then press Try again.",
                needs="retry",
                link="https://one.dash.cloudflare.com/",
            ) from None
    ways = (
        await cf.call("GET", f"{a}/access/identity_providers", "Access: Organizations, Identity Providers, and Groups")
        or []
    )
    if not ways:
        await cf.call(
            "POST",
            f"{a}/access/identity_providers",
            "Access: Organizations, Identity Providers, and Groups",
            json={"name": "One-time PIN", "type": "onetimepin", "config": {}},
        )
    if not any(w.get("type") == "cloudflare" for w in ways):
        # The members rule below only knows people who sign in with Cloudflare.
        await cf.call(
            "POST",
            f"{a}/access/identity_providers",
            "Access: Organizations, Identity Providers, and Groups",
            json={"name": "Cloudflare", "type": "cloudflare", "config": {"restrict_to_account_members": True}},
        )
    if not state.get("client_secret"):
        t = await cf.call(
            "POST",
            f"{a}/access/service_tokens",
            SERVICE_TOKENS,
            json={"name": f"{name} (this Mac)", "duration": "forever"},
        )
        state.update(token_id=t["id"], client_id=t["client_id"], client_secret=t["client_secret"])
        save()
    door = {
        "type": "self_hosted",
        "name": "Colleo",
        "domain": host,
        "session_duration": "730h",
        "app_launcher_visible": False,
        "http_only_cookie_attribute": True,
        "same_site_cookie_attribute": "lax",
        "policies": [
            # Everyone in the Cloudflare account, also who joins later. A device still needs a code from the Mac.
            {
                "name": "You and your organization",
                "decision": "allow",
                "precedence": 1,
                "include": [
                    {"email": {"email": state["email"]}},
                    {"cloudflare_account_member": {"account_id": chosen["id"]}},
                ],
            },
            {
                "name": "This Mac",
                "decision": "non_identity",
                "precedence": 2,
                "include": [{"service_token": {"token_id": state["token_id"]}}],
            },
        ],
    }
    if state.get("app_id"):
        app = await cf.call("PUT", f"{a}/access/apps/{state['app_id']}", "Access: Apps and Policies", json=door)
    else:
        app = await cf.call("POST", f"{a}/access/apps", "Access: Apps and Policies", json=door)
    state.update(app_id=app["id"], aud=app["aud"], team=f"https://{org['auth_domain']}", host=host)
    save()
    if not state.get("public_id"):
        # Only the icon and the app's name: phones fetch these without the sign-in.
        p = await cf.call(
            "POST",
            f"{a}/access/apps",
            "Access: Apps and Policies",
            json={
                "type": "self_hosted",
                "name": "Colleo icon",
                "domain": f"{host}/public",
                "app_launcher_visible": False,
                "policies": [
                    {"name": "Everyone", "decision": "bypass", "precedence": 1, "include": [{"everyone": {}}]}
                ],
            },
        )
        state["public_id"] = p["id"]
        save()

    say("Uploading the phone app")
    scripts = await cf.call("GET", f"{a}/workers/scripts", "Workers Scripts") or []
    tag = next((s.get("migration_tag") for s in scripts if s.get("id") == name), None)
    meta = {
        "main_module": "index.js",
        "compatibility_date": DATE,
        "observability": {"enabled": True, "head_sampling_rate": 1},
        "bindings": [
            {"type": "durable_object_namespace", "name": "ROOM", "class_name": "Room"},
            {"type": "r2_bucket", "name": "FILES", "bucket_name": state["bucket"]},
            *(
                {"type": "plain_text", "name": k, "text": v}
                for k, v in (
                    ("TEAM_DOMAIN", state["team"]),
                    ("ACCESS_AUD", state["aud"]),
                    ("MAC_ID", state["client_id"]),
                    ("APP_URL", f"https://{host}"),
                )
            ),
        ],
        **({} if tag == TAG else {"migrations": {"new_tag": TAG, "steps": [{"new_sqlite_classes": ["Room"]}]}}),
    }
    parts = [("metadata", (None, json.dumps(meta), "application/json"))]
    parts += [(f, (f, (WORKER / f).read_bytes(), kind)) for f, kind in FILES.items()]
    await cf.call("PUT", f"{a}/workers/scripts/{name}", "Workers Scripts", files=parts)

    say("Opening the address")
    await cf.call(
        "POST",
        f"{a}/workers/scripts/{name}/subdomain",
        "Workers Scripts",
        json={"enabled": True, "previews_enabled": False},
    )
    say("Checking that nobody else gets in")
    try:
        await _check(host, state, transport, wait)
    except SetupError:
        await cf.call(
            "POST",
            f"{a}/workers/scripts/{name}/subdomain",
            "Workers Scripts",
            json={"enabled": False, "previews_enabled": False},
        )
        raise
    state.update(url=f"https://{host}", version=version())
    save()


async def _check(host, state, transport, wait):
    """A stranger must meet the sign-in, and this Mac must get through it."""
    mac = {"CF-Access-Client-Id": state["client_id"], "CF-Access-Client-Secret": state["client_secret"]}
    async with httpx.AsyncClient(timeout=20, transport=transport, headers={"User-Agent": AGENT}) as http:
        for _ in range(40):  # a new address takes a moment to exist everywhere
            try:
                stranger = await http.get(f"https://{host}/")
                if stranger.is_success:
                    raise SetupError(
                        "The sign-in did not protect the address, so it was closed again. Press Try again.",
                        needs="retry",
                    )
                known = await http.get(f"https://{host}/mac/ready", headers=mac)
                if (
                    stranger.status_code in (302, 401, 403)
                    and known.status_code == 404
                    and "nothing here" in known.text
                ):
                    return
            except httpx.HTTPError:
                pass
            await asyncio.sleep(wait)
    raise SetupError("The new address does not answer yet. Wait a minute and press Try again.", needs="retry")
