// Accounts: Google, then a code from an authenticator app, then a plan.
import { tongue, translate } from "./words.js";
import { b64, cookie, DAY, digest, enc, hex, random } from "./tools.js";
import { esc, form, google as withGoogle, page, picture, wrong } from "./pages.js";
import * as totp from "./totp.js";
import * as polar from "./polar.js";

const YEAR = 365 * DAY, HALF = 15 * 60_000, TRIES = 5;
const set = (name, value, seconds, how = "Lax") => `__Host-${name}=${value}; Path=/; Max-Age=${seconds}; HttpOnly; Secure; SameSite=${how}`;
const go = (to, cookies = []) => {
  const h = new Headers({ Location: to, "Cache-Control": "no-store" });
  for (const c of cookies) h.append("Set-Cookie", c);
  return new Response(null, { status: 303, headers: h });
};
/** Where to continue after signing in: only pages of ours. */
const next = (s) => (/^\/(account|app|mac\?[\w=&-]+)$/.test(s || "") ? s : "/account");

async function start(env, account, full) {
  const token = b64(random(32)), life = full ? YEAR : HALF;
  await env.DB.prepare("INSERT INTO sessions VALUES (?, ?, ?, ?)").bind(await digest(token), account, full ? 1 : 0, Date.now() + life).run();
  return set("s", token, life / 1000);
}

/** {account row, full, session} for this browser, or null. */
export async function who(request, env) {
  const token = cookie(request, "__Host-s");
  if (!token) return null;
  const id = await digest(token);
  const r = await env.DB.prepare("SELECT accounts.*, sessions.full AS full FROM sessions JOIN accounts ON accounts.id = sessions.account WHERE sessions.id = ? AND sessions.until > ?").bind(id, Date.now()).first();
  return r && { ...r, session: id };
}

/** "on", "read" (30 days to look, after 7 days of grace) or "off". */
export const server = (a, now = Date.now()) => (!a.server_until ? "off" : now < a.server_until + 7 * DAY ? "on" : now < a.server_until + 37 * DAY ? "read" : "off");
export const ai = (a, now = Date.now()) => a.ai_until > now;

// ---- Google
async function google(request, env, url) {
  if (!env.GOOGLE_CLIENT_ID || !env.GOOGLE_CLIENT_SECRET || !env.SEAL_KEY) return page("Sign-in opens soon", "<p>Accounts are not open yet. The app itself is free and does not need one.</p>", { status: 503 });
  const state = b64(random(24)), verifier = b64(random(32)), nonce = b64(random(24));
  const to = new URL("https://accounts.google.com/o/oauth2/v2/auth");
  to.search = new URLSearchParams({
    client_id: env.GOOGLE_CLIENT_ID, redirect_uri: `${env.APP_URL}/auth/google/callback`, response_type: "code", scope: "openid email profile", state, nonce, prompt: "select_account",
    code_challenge: b64(await crypto.subtle.digest("SHA-256", enc.encode(verifier))), code_challenge_method: "S256",
  });
  return go(to.href, [set("g", `${state}.${verifier}.${nonce}.${b64(enc.encode(next(url.searchParams.get("next"))))}`, 600)]);
}

async function returned(request, env, url) {
  const [state, verifier, nonce, after] = (cookie(request, "__Host-g") || "").split(".");
  const again = (text) => page("That did not work", `<p>${text}</p><p><a class="button" href="/auth/google">Try again</a></p>`, { status: 400, headers: { "Set-Cookie": set("g", "", 0) } });
  if (!state || url.searchParams.get("state") !== state) return again("This sign-in was started somewhere else, or it took too long.");
  if (!url.searchParams.get("code")) return again("Google did not confirm the sign-in.");
  const r = await fetch(env.GOOGLE_TOKEN || "https://oauth2.googleapis.com/token", {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "authorization_code", code: url.searchParams.get("code"), client_id: env.GOOGLE_CLIENT_ID, client_secret: env.GOOGLE_CLIENT_SECRET, redirect_uri: `${env.APP_URL}/auth/google/callback`, code_verifier: verifier }),
  });
  if (!r.ok) return again("Google did not confirm the sign-in.");
  // Straight from Google over TLS, so the claims need no signature check (OpenID Connect Core 3.1.3.7).
  const t = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob((await r.json()).id_token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0))));
  if (!["https://accounts.google.com", "accounts.google.com"].includes(t.iss) || t.aud !== env.GOOGLE_CLIENT_ID || t.nonce !== nonce || t.exp * 1000 < Date.now() || !t.sub) return again("Google’s answer was not for this sign-in.");
  if (!t.email || t.email_verified !== true) return again("This Google account has no confirmed email address.");
  // The account is made here, before any payment, so that a payment always finds its owner.
  await env.DB.prepare("INSERT INTO accounts (id, google, email, name, created) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (google) DO UPDATE SET email = ?3, name = ?4")
    .bind(hex(random(16)), t.sub, t.email, String(t.name || "").slice(0, 80), Date.now()).run();
  const a = await env.DB.prepare("SELECT id FROM accounts WHERE google = ?").bind(t.sub).first();
  return go(`/account/code?next=${encodeURIComponent(new TextDecoder().decode(Uint8Array.from(atob(after.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0))))}`, [await start(env, a.id, false), set("g", "", 0)]);
}

// ---- the second step
const six = (after, label) => `<form class="six" method="post" action="/account/code?next=${encodeURIComponent(after)}"><label>${label}<input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" pattern="[0-9 ]*" required autofocus></label><button>Continue</button></form>`;
const setup = async (env, a, after, why = "") => {
  // The secret is made once and waits, unconfirmed, until its first right code.
  let secret;
  if (a.totp?.startsWith("new:")) secret = await totp.open(env, a.id, a.totp.slice(4));
  else {
    secret = random(20);
    await env.DB.prepare("UPDATE accounts SET totp = ? WHERE id = ? AND totp IS NULL").bind(`new:${await totp.seal(env, a.id, secret)}`, a.id).run();
  }
  const key = totp.base32(secret), link = `otpauth://totp/${encodeURIComponent(`Colleo:${a.email}`)}?secret=${key}&issuer=Colleo`;
  return page("Protect your account", `<p>Colleo needs a second step, because this account leads to your computer. Scan this with Google Authenticator or any other authenticator app.</p>
<p class="touch"><a class="button plain" href="${esc(link)}">Open my authenticator app</a></p><details><summary>I cannot scan it</summary><p>Enter this key in the app:<br><b class="key">${key.match(/.{4}/g).join(" ")}</b></p></details>
${wrong(why)}${six(after, "The 6 digits from the app")}`, { status: why ? 400 : 200, step: 2, scene: why ? "guard no" : "guard", prop: picture(link) });
};
const asking = (after, why = "") => page("Enter your code", `<p>Open your authenticator app and enter the 6 digits for Colleo.</p>
${wrong(why)}${six(after, "The 6 digits from the app")}<details class="lost"><summary>I lost my authenticator app</summary>${form(`/account/code?next=${encodeURIComponent(after)}`, '<label>One of your recovery codes<input name="code" autocomplete="off" autocapitalize="characters" spellcheck="false" maxlength="20" required></label>', "Use this code", "plain")}</details>`, { status: why ? 400 : 200, scene: why ? "guard no" : "guard" });

async function codes(request, env, url, a) {
  const after = next(url.searchParams.get("next"));
  if (a.full) return go(after);
  const fresh = !a.totp || a.totp.startsWith("new:");
  if (request.method === "GET") return fresh ? setup(env, a, after) : asking(after);
  const again = (why) => (fresh ? setup(env, a, after, why) : asking(after, why));
  if (a.locked > Date.now()) return again("Too many wrong codes. Wait 15 minutes and try again.");
  const given = String((await request.formData()).get("code") || "").replace(/[\s-]/g, "").toUpperCase();
  let ok = false, shown = null;
  if (/^\d{6}$/.test(given) && a.totp) {
    const s = await totp.step(await totp.open(env, a.id, a.totp.replace(/^new:/, "")), given, a.totp_last);
    // Only one request can use a step, however many arrive at once.
    ok = !!s && (await env.DB.prepare("UPDATE accounts SET totp_last = ?1, totp = ?2, tries = 0 WHERE id = ?3 AND totp_last < ?1").bind(s, a.totp.replace(/^new:/, ""), a.id).run()).meta.changes === 1;
  } else if (!fresh && given.length === 16) {
    ok = (await env.DB.prepare("DELETE FROM recovery WHERE account = ? AND code = ?").bind(a.id, await digest(given)).run()).meta.changes === 1;
  }
  if (!ok) {
    await env.DB.prepare("UPDATE accounts SET tries = CASE WHEN tries + 1 >= ?1 THEN 0 ELSE tries + 1 END, locked = CASE WHEN tries + 1 >= ?1 THEN ?2 ELSE locked END WHERE id = ?3").bind(TRIES, Date.now() + HALF, a.id).run();
    return again("That is not the code. Check that your phone’s clock is right, and use the newest code.");
  }
  if (fresh) {
    shown = Array.from({ length: 10 }, () => totp.base32(random(10)));
    await env.DB.batch([env.DB.prepare("DELETE FROM recovery WHERE account = ?").bind(a.id), ...(await Promise.all(shown.map(async (c) => env.DB.prepare("INSERT INTO recovery VALUES (?, ?)").bind(a.id, await digest(c)))))]);
  }
  await env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(a.session).run();
  const full = await start(env, a.id, true);
  if (!shown) return go(after, [full]);
  return page("Keep these codes", `<p>Each one lets you in once if you lose your authenticator app. Write them down or save them in a password manager. You will not see them again.</p>
<p class="keep-row" hidden><button class="plain" data-copy><span>Copy the codes</span><span hidden>Copied</span></button><button class="plain" data-save><span>Save as a file</span><span hidden>Saved</span></button></p>
<p><a class="button" href="${esc(after)}">I have saved them</a></p>`, { headers: { "Set-Cookie": full }, step: 3, scene: "keep", prop: `<div class="slip"><ul class="codes">${shown.map((c) => `<li>${c.match(/.{4}/g).join("-")}</li>`).join("")}</ul></div>` });
}

// ---- the account page
const when = (ms) => new Date(ms).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
// The AI is sold only when it can be used.
const plans = (env) => `<div class="plans">
${form("/account/pay?plan=server", "<h2>Our server</h2><p>Your phone and iPad, connected and sealed. 200 hours of live screen a month, 5 GB for files.</p><p class=price>$4 a month</p>", "Choose the server")}
${env.OPENROUTER_KEY && env.AI_OPEN === "yes" ? form("/account/pay?plan=ai", "<h2>AI included</h2><p>GLM 5.3 Flash built into Colleo. Up to $15 of AI use, at least $7.50, counted at the model’s official price.</p><p class=price>$10 a month</p>", "Choose the AI") + form("/account/pay?plan=both", "<h2>Both</h2><p>The server and the AI in one payment.</p><p class=price>$14 a month</p>", "Choose both") : ""}</div>`;

async function home(env, url, a) {
  if (polar.ready(env) && (url.searchParams.has("paid") || Date.now() - a.checked > DAY)) {
    try { await polar.refresh(env, a.id); a = { ...a, ...(await env.DB.prepare("SELECT * FROM accounts WHERE id = ?").bind(a.id).first()) }; } catch (e) { console.error(JSON.stringify({ at: "refresh", error: String(e) })); }
  }
  const has = server(a), smart = ai(a), waiting = url.searchParams.has("paid") && has !== "on" && !smart;
  const leave = `<h2>Leave</h2>${form("/account/out", "", "Sign out on this device", "plain")}<details><summary>Delete my account</summary><p>This ends your plan now, and deletes the account and everything stored on our server. Your Mac and your projects are not touched.</p>${form("/account/delete", '<label>Type DELETE<input name="sure" autocomplete="off" required></label>', "Delete my account", "danger")}</details>`;
  if (has === "off" && !smart && !waiting && !polar.ready(env)) return page("Your account is ready", `<p>Signed in as ${esc(a.email)}.</p>
<p><b>Our server opens soon.</b> Until then, use Colleo on your Mac, or connect your phone through your own Cloudflare account. Both are free.</p>
<p><a class="button" href="/#download">Get Colleo for Mac</a></p><p class="small">An account without a plan is deleted after 30 days. You can create it again at any time.</p>${leave}`, { step: 4, scene: "cheer" });
  if (has === "off" && !smart) return page(waiting ? "Your payment is on its way" : "Choose a plan", `${waiting ? '<p>Polar has not confirmed it yet. This normally takes a few seconds.</p><p><a class="button" data-again href="/account?paid=1">Check again</a></p>' : `<p>Signed in as ${esc(a.email)}. Your account is ready once a plan is paid. You can cancel at any time.</p>${plans(env)}`}${leave}`, { step: 4, scene: waiting ? "wait" : "choose" });
  const purse = smart ? await env.PURSE.getByName(a.id).look(a.ai_sub, a.ai_from, a.ai_until) : null;
  return page(`Hello ${a.name.split(" ")[0] || "again"}`, `<p>Signed in as ${esc(a.email)}.</p>
<h2>Your plan</h2><ul>${has === "on" ? `<li>Server, paid until ${when(a.server_until)}</li>` : has === "read" ? `<li>The server plan ended. You can read your data until ${when(a.server_until + 37 * DAY)}.</li>` : ""}
${purse ? `<li>AI, paid until ${when(a.ai_until)}. ${purse.left}% of this part is left${purse.next ? `, and the next part comes on ${when(purse.next)}` : ""}.</li>` : ""}</ul>
${form("/account/manage", "", "Change, cancel or see receipts", "plain")}
<h2>Connect</h2><ol><li>On your Mac, open Colleo, then Settings, Phone &amp; iPad, and choose Use Colleo’s server.</li><li>On your phone, scan the code your Mac shows, or open <a href="/app">colleo.ideastone.tech/app</a>.</li></ol>
${leave}`, { scene: url.searchParams.has("paid") ? "cheer" : "calm" });
}

// ---- a Mac signs in: it opens /mac?c=<hash of a secret only it has>&n=<two digits it shows>
async function mac(request, env, url, a) {
  const c = url.searchParams.get("c") || "", n = url.searchParams.get("n") || "";
  if (!/^[0-9a-f]{64}$/.test(c) || !/^\d\d$/.test(n)) return page("Start on your Mac", "<p>In Colleo, open Settings, Phone &amp; iPad, and choose Use Colleo’s server.</p>", { status: 400 });
  if (server(a) === "off" && !ai(a)) return go("/account");
  if (request.method === "GET") return page("Connect this Mac?", `<p>Your Mac shows a number. Is it this one?</p><p>Only continue if you have just pressed the button in Colleo on your own Mac. A Mac that is connected to this account now will be disconnected.</p>${form(`/mac?c=${c}&n=${n}`, "", "Yes, connect it")}<p><a href="/account">No</a></p>`, { scene: "ask", prop: `<p class="number">${n}</p>` });
  await env.DB.prepare("INSERT OR REPLACE INTO mac_asks VALUES (?, ?, ?)").bind(c, a.id, Date.now() + 5 * 60_000).run();
  return page("Your Mac is connected", "<p>Go back to Colleo on your Mac. It shows the code for your phone there.</p>", { scene: "cheer" });
}

export async function token(request, env) {
  const { verifier } = await request.json(), c = await digest(String(verifier || ""));
  const ask = await env.DB.prepare("DELETE FROM mac_asks WHERE challenge = ? AND until > ? RETURNING account").bind(c, Date.now()).first();
  if (!ask) return Response.json({ waiting: true });
  const made = b64(random(32));
  const a = await env.DB.prepare("SELECT * FROM accounts WHERE id = ?").bind(ask.account).first();
  await env.DB.prepare("INSERT OR REPLACE INTO macs VALUES (?, ?, ?)").bind(await digest(made), ask.account, Date.now()).run();
  await env.ROOM.getByName(ask.account).fresh();
  return Response.json({ token: made, email: a.email, server: server(a) !== "off", ai: ai(a) });
}

/** The account a Mac's token belongs to, or null. */
export async function fromMac(request, env) {
  const t = request.headers.get("Authorization")?.match(/^Bearer ([\w-]{43})$/)?.[1];
  return t ? env.DB.prepare("SELECT accounts.* FROM macs JOIN accounts ON accounts.id = macs.account WHERE macs.token = ?").bind(await digest(t)).first() : null;
}

export async function erase(env, id) {
  await env.ROOM.getByName(id).erase(id);
  await env.PURSE.getByName(id).erase();
  await env.DB.batch(["recovery", "sessions", "macs", "mac_asks"].map((t) => env.DB.prepare(`DELETE FROM ${t} WHERE account = ?`).bind(id)).concat(env.DB.prepare("DELETE FROM accounts WHERE id = ?").bind(id)));
}

export async function pages(request, env, url) {
  return translate(await answer(request, env, url), tongue(request));
}
async function answer(request, env, url) {
  const path = url.pathname, post = request.method === "POST";
  if (!post && request.method !== "GET") return new Response(null, { status: 405 });
  if (post && request.headers.get("Origin") !== url.origin) return page("Not from this site", "<p>Go back and try again.</p>", { status: 403 });
  if (path === "/auth/google" && !post) return google(request, env, url);
  if (path === "/auth/google/callback" && !post) return returned(request, env, url);
  const a = await who(request, env), here = path === "/mac" ? path + url.search : "/account";
  if (!a) return page("Sign in to Colleo", `<p>You need an account only for our server or the included AI. New here? The same button creates your account.</p>${polar.ready(env) ? "" : "<p><b>Our server opens soon.</b> You can create your account now. The app on your Mac works without one.</p>"}${withGoogle(`/auth/google?next=${encodeURIComponent(path === "/mac" ? next(here) : next(url.searchParams.get("next")))}`)}`, { step: 1, scene: "hello", prop: '<i class="pal a"></i><i class="pal b"></i><i class="pal c"></i>' });
  if (path === "/account/out" && post) { await env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(a.session).run(); return go("/", [set("s", "", 0)]); }
  if (path === "/account/code") return codes(request, env, url, a);
  if (!a.full) return go(`/account/code?next=${encodeURIComponent(next(here))}`);
  if (path === "/mac") return mac(request, env, url, a);
  try {
    if (path === "/account" && !post) return await home(env, url, a);
    if (path === "/account/pay" && post) return go(await polar.checkout(env, a, url.searchParams.get("plan")));
    if (path === "/account/manage" && post) return go(await polar.portal(env, a.id));
    if (path === "/account/delete" && post) {
      if (String((await request.formData()).get("sure")).trim() !== "DELETE") return page("Nothing was deleted", '<p>Type DELETE in capital letters to delete the account.</p><p><a class="button" href="/account">Back</a></p>', { status: 400 });
      if (a.customer) await polar.end(env, a.id); // first the payments, so nobody pays for an account that is gone
      await erase(env, a.id);
      return page("Your account is deleted", "<p>The plan has ended and the stored data is gone. The app on your Mac keeps working.</p>", { headers: { "Set-Cookie": set("s", "", 0) } });
    }
  } catch (e) {
    console.error(JSON.stringify({ at: path, error: String(e) }));
    return page("Payment is not reachable", '<p>Nothing has changed. Try again in a few minutes.</p><p><a class="button" href="/account">Back</a></p>', { status: 502 });
  }
  return page("There is nothing here", '<p><a href="/account">Go to your account</a></p>', { status: 404 });
}
