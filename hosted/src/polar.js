// Payment. Polar sells the plans; its messages only tell us to look, and what
// counts is what its API then says. So a lost, repeated, late or forged
// message can neither lock out someone who paid nor let in someone who did not.
import { b64, DAY, enc, same, unb64 } from "./tools.js";

export const ready = (env) => !!(env.POLAR_TOKEN && env.POLAR_SERVER && env.POLAR_AI && env.POLAR_BOTH);
const call = (env, path, init = {}) => fetch(env.POLAR_API + path, { ...init, headers: { Authorization: `Bearer ${env.POLAR_TOKEN}`, "Content-Type": "application/json", ...init.headers } });

/** Bring the account's plan up to date from Polar. Throws when Polar cannot be reached: then the old plan stays. */
export async function refresh(env, account) {
  const r = await call(env, `/v1/customers/external/${account}/state`);
  if (r.status !== 404 && !r.ok) throw new Error(`Polar answered ${r.status}`);
  const subs = r.status === 404 ? [] : (await r.json()).active_subscriptions || [];
  let server = 0, ai = null;
  for (const s of subs) {
    const from = Date.parse(s.current_period_start), until = Date.parse(s.current_period_end) || from + 31 * DAY;
    if ([env.POLAR_SERVER, env.POLAR_BOTH].includes(s.product_id)) server = Math.max(server, until);
    if ([env.POLAR_AI, env.POLAR_BOTH].includes(s.product_id) && (!ai || until > ai.until)) ai = { sub: s.id, from, until };
  }
  // An ended server plan keeps the day it ended, for the days of grace; an ended AI plan stops at once.
  await env.DB.prepare(`UPDATE accounts SET customer = MAX(customer, ?1), server_until = CASE WHEN ?2 > 0 THEN ?2 ELSE MIN(server_until, ?3) END,
    ai_sub = ?4, ai_from = ?5, ai_until = ?6, checked = ?3, warned = CASE WHEN ?2 > 0 THEN 0 ELSE warned END WHERE id = ?7`)
    .bind(r.status === 404 ? 0 : 1, server, Date.now(), ai?.sub ?? null, ai?.from ?? 0, ai?.until ?? 0, account).run();
  return subs;
}

export async function checkout(env, account, plan) {
  const product = { server: env.POLAR_SERVER, ai: env.POLAR_AI, both: env.POLAR_BOTH }[plan];
  if (!product || (plan !== "server" && !(env.OPENROUTER_KEY && env.AI_OPEN === "yes"))) throw new Error("no such plan");
  const r = await call(env, "/v1/checkouts/", { method: "POST", body: JSON.stringify({ products: [product], external_customer_id: account.id, customer_email: account.email, success_url: `${env.APP_URL}/account?paid=1` }) });
  if (!r.ok) throw new Error(`Polar answered ${r.status}`);
  return (await r.json()).url;
}

export async function portal(env, account) {
  const r = await call(env, "/v1/customer-sessions/", { method: "POST", body: JSON.stringify({ external_customer_id: account }) });
  if (!r.ok) throw new Error(`Polar answered ${r.status}`);
  return (await r.json()).customer_portal_url;
}

/** End every subscription now. Throws unless Polar confirms each one. */
export async function end(env, account) {
  for (const s of await refresh(env, account)) {
    const r = await call(env, `/v1/subscriptions/${s.id}`, { method: "DELETE" });
    if (!r.ok) throw new Error(`Polar answered ${r.status}`);
  }
}

/** Standard Webhooks: is this really from Polar, and recent? */
export async function genuine(env, headers, body, now = Date.now()) {
  const id = headers.get("webhook-id"), at = headers.get("webhook-timestamp"), given = headers.get("webhook-signature");
  if (!env.POLAR_WEBHOOK_SECRET || !id || !given || Math.abs(now / 1000 - Number(at)) > 300 || !Number(at)) return false;
  const secret = env.POLAR_WEBHOOK_SECRET, keys = [enc.encode(secret)]; // older secrets are used as they are written
  if (secret.startsWith("whsec_")) try { keys.push(unb64(secret.slice(6))); } catch { /* not base64 */ }
  for (const raw of keys) {
    const key = await crypto.subtle.importKey("raw", raw, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const mine = b64(await crypto.subtle.sign("HMAC", key, enc.encode(`${id}.${at}.${body}`)));
    for (const s of given.split(" ")) if (s.startsWith("v1,") && same(mine, s.slice(3).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, ""))) return true;
  }
  return false;
}

export async function hook(request, env, ctx) {
  const body = await request.text();
  if (body.length > 200_000 || !(await genuine(env, request.headers, body))) return new Response("not from Polar", { status: 403 });
  const id = request.headers.get("webhook-id"), event = JSON.parse(body), d = event.data || {};
  if (await env.DB.prepare("SELECT 1 FROM hooks WHERE id = ?").bind(id).first()) return new Response(null, { status: 202 });
  const account = d.customer?.external_id || d.external_id;
  if (account && (await env.DB.prepare("SELECT 1 FROM accounts WHERE id = ?").bind(account).first())) await refresh(env, account); // throws: Polar sends it again
  await env.DB.prepare("INSERT OR IGNORE INTO hooks VALUES (?, ?)").bind(id, Date.now()).run();
  return new Response(null, { status: 202 });
}
