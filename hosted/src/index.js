import { Room } from "./room.js";
import { Purse, serve } from "./ai.js";
import * as accounts from "./account.js";
import * as polar from "./polar.js";
import { DAY, problem } from "./tools.js";
import page from "../../src/colleo/phone/worker/app.html";
import style from "../../src/colleo/phone/worker/app.css";
import script from "../../src/colleo/phone/worker/app.js.txt";
import icon from "../../src/colleo/phone/worker/icon.png";
import words from "../../src/colleo/phone/worker/words.txt";
import link from "../app/link.js.txt";
import worker from "../app/sw.js.txt";

export { Purse, Room };

// A phone asks for its own language: English, the key of every line, and that one. A Mac compares the whole list.
const wordsFor = (code) => (code ? words.split("\n").filter((l) => l.startsWith("en\t") || l.startsWith(`${code}\t`)).join("\n") : words);

const NAME = /^[0-9a-f]{32}$/, FROM_PHONE = 25 << 20, FROM_MAC = 95 << 20;
const MANIFEST = JSON.stringify({
  name: "Colleo", short_name: "Colleo", id: "/app", start_url: "/app", scope: "/", display: "standalone",
  background_color: "#f5f5f8", theme_color: "#f5f5f8", icons: [{ src: "/public/icon.png", sizes: "512x512", type: "image/png", purpose: "any maskable" }],
});
// The pages of the app are the same for everyone, so that every Mac can compare them (see ../../src/colleo/phone/hosted.py).
const SAFE = {
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; media-src 'self' blob:; connect-src 'self'; manifest-src 'self'; worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
  "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff", "Cache-Control": "no-cache, no-transform", "Strict-Transport-Security": "max-age=31536000",
};
const text = (body, type) => new Response(body, { headers: { ...SAFE, "Content-Type": type } });
const APP = {
  "/app": () => text(page.replace('<script src="/app.js">', '<script src="/link.js"></script>\n<script src="/app.js">'), "text/html; charset=utf-8"),
  "/app.css": () => text(style, "text/css; charset=utf-8"),
  "/app.js": () => text(script, "text/javascript; charset=utf-8"),
  "/words.txt": (url) => text(wordsFor(url.search.slice(1)), "text/plain; charset=utf-8"),
  "/link.js": () => text(link, "text/javascript; charset=utf-8"),
  "/sw.js": () => text(worker, "text/javascript; charset=utf-8"),
  "/public/icon.png": () => text(icon, "image/png"),
  "/public/manifest.json": () => text(MANIFEST, "application/manifest+json"),
};

// The app itself, for anybody: files of a release, put there by hosted/release.sh.
const RELEASE = { "/download/Colleo.dmg": "application/x-apple-diskimage", "/download/SHA256SUMS": "text/plain; charset=utf-8", "/download/latest.json": "application/json" };
async function download(request, env, path) {
  // The browser plugin's control program; the app checks its checksum (src/colleo/browser/pins.json).
  const type = RELEASE[path] ?? (/^\/download\/(browser\/colleo-browse-[\w.]+-(mac|linux)-(arm64|x64)|rooms\/colleo-room-[\w.]+-mac-arm64)\.tar\.gz$/.test(path) ? "application/gzip" : undefined);
  if (!type || !["GET", "HEAD"].includes(request.method)) return null;
  const headers = { "Content-Type": type, "X-Content-Type-Options": "nosniff", "Accept-Ranges": "bytes", "Cache-Control": "public, max-age=300, no-transform", "Strict-Transport-Security": "max-age=31536000" };
  if (path.endsWith(".dmg")) headers["Content-Disposition"] = 'attachment; filename="Colleo.dmg"';
  if (request.method === "HEAD") {
    const h = await env.RELEASES.head(path.slice(10));
    return h && new Response(null, { headers: { ...headers, "Content-Length": String(h.size), ETag: h.httpEtag } });
  }
  // A download that stopped goes on where it was (Range), and the same file is not sent twice (If-None-Match).
  let f;
  try { f = await env.RELEASES.get(path.slice(10), { range: request.headers, onlyIf: request.headers }); } catch { return problem(416, "There is no such part."); }
  if (!f) return null;
  headers.ETag = f.httpEtag;
  if (!f.body) return new Response(null, { status: request.headers.has("If-None-Match") ? 304 : 412, headers });
  if (!request.headers.has("Range") || !f.range) return new Response(f.body, { headers: { ...headers, "Content-Length": String(f.size) } });
  const length = f.range.suffix ? Math.min(f.range.suffix, f.size) : f.range.length ?? f.size - (f.range.offset ?? 0), from = f.range.suffix ? f.size - length : f.range.offset ?? 0;
  return new Response(f.body, { status: 206, headers: { ...headers, "Content-Length": String(length), "Content-Range": `bytes ${from}-${from + length - 1}/${f.size}` } });
}

async function store(request, env, account, room, name, limit) {
  const size = Number(request.headers.get("Content-Length"));
  if (!request.body || !(size > 0)) return problem(411, "The file is empty.");
  if (size > limit) return problem(413, `The file is larger than ${limit >> 20} MB.`);
  const why = await room.room(name, size);
  if (why) return problem(409, why);
  await env.FILES.put(`${account.id}/${name}`, request.body, { httpMetadata: { contentType: "application/octet-stream" } });
  return Response.json({ file: name });
}
async function show(request, env, account, room, name) {
  if (!(await room.read())) return problem(429, "This month's limit is reached.");
  // Phones read long files in parts (link.js): "bytes=a-b" and nothing else.
  const ask = request.headers.get("Range")?.match(/^bytes=(\d+)-(\d+)$/), from = Number(ask?.[1]), key = `${account.id}/${name}`;
  let f;
  try { f = await env.FILES.get(key, ask ? { range: { offset: from, length: Number(ask[2]) - from + 1 } } : {}); } catch { return problem(416, "There is no such part."); }
  if (!f) return problem(404, "This file is gone.");
  const length = ask ? Math.min(Number(ask[2]) + 1, f.size) - from : f.size;
  return new Response(f.body, { status: ask ? 206 : 200, headers: {
    "Content-Type": "application/octet-stream", "Content-Length": String(length), ...(ask ? { "Content-Range": `bytes ${from}-${from + length - 1}/${f.size}` } : {}),
    "Cache-Control": "private, no-store, no-transform", "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "sandbox" } });
}
function enter(request, room, who, read) {
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return problem(426, "This address is for live connections.");
  const headers = new Headers(request.headers);
  headers.set("x-colleo-who", who); headers.set("x-colleo-read", read ? "1" : "0");
  return room.fetch(new Request("https://room/", { headers }));
}

/** What a Mac asks for, with its token. */
async function fromMac(request, env, ctx, path, account) {
  if (path.startsWith("/ai/")) return serve(request, env, ctx, account, path);
  const plan = accounts.server(account), room = env.ROOM.getByName(account.id), file = path.match(/^\/api\/mac\/file\/([^/]+)$/)?.[1];
  if (path === "/api/mac/me") return Response.json({ email: account.email, server: plan, ai: accounts.ai(account), ...(accounts.ai(account) ? { purse: await env.PURSE.getByName(account.id).look(account.ai_sub, account.ai_from, account.ai_until) } : {}) });
  if (path === "/api/mac/out" && request.method === "POST") { await room.fresh(); await env.DB.prepare("DELETE FROM macs WHERE account = ?").bind(account.id).run(); return Response.json({}); }
  if (plan !== "on") return problem(402, "The server plan of this account has ended.");
  if (path === "/api/mac/socket") return enter(request, room, "mac");
  if (file && NAME.test(file)) return request.method === "PUT" ? store(request, env, account, room, file, FROM_MAC) : show(request, env, account, room, file);
  return problem(404, "There is nothing here.");
}

/** What a signed-in phone asks for. */
async function fromPhone(request, env, url, path) {
  if ((request.method !== "GET" || request.headers.has("Upgrade")) && request.headers.get("Origin") !== url.origin) return problem(403, "Not from this app.");
  const account = await accounts.who(request, env);
  if (!account?.full) return problem(403, "Sign in first.", { signin: true });
  const plan = accounts.server(account), room = env.ROOM.getByName(account.id);
  if (plan === "off") return problem(403, "This account has no server plan.", { signin: true });
  if (path === "/api/pair" && plan === "on") {
    if (request.method === "GET") { const c = await room.code(); return c ? Response.json(c) : problem(400, "There is no code on your Mac now. Get a new one there."); }
    if (!(await env.SLOW.limit({ key: account.id })).success) return problem(429, "Too many tries. Wait a minute.");
    const r = await room.pair(await request.json());
    return r.error ? problem(400, r.error) : Response.json(r);
  }
  const device = request.headers.get("x-colleo-device") || url.searchParams.get("device") || "";
  if (!/^[0-9a-f]{8}$/.test(device) || !(await room.exists(device))) return problem(401, "This phone is not paired.");
  if (path === "/api/me") return Response.json({});
  if (path === "/api/socket") return enter(request, room, device, plan === "read");
  const file = path.match(/^\/api\/file\/([^/]+)$/)?.[1];
  if (file && NAME.test(file) && request.method === "GET") return show(request, env, account, room, file);
  if (plan !== "on") return problem(402, "Your plan has ended. Renew it to continue.");
  if (file && NAME.test(file) && request.method === "PUT") return store(request, env, account, room, file, FROM_PHONE);
  if (path === "/api/do" && request.method === "POST") { const r = await room.up(device, await request.json()); return Response.json(r, { status: r.error ? 409 : 200 }); }
  if (path === "/api/push" && request.method === "POST") { const d = await request.json(); await room.subscribe(device, d.sub, d.every !== false); return Response.json({}); }
  return problem(404, "There is nothing here.");
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url), path = url.pathname;
    try {
      if (APP[path] && request.method === "GET") return APP[path](url);
      if (path.startsWith("/download/")) { const r = await download(request, env, path); if (r) return r; }
      if (path === "/polar/webhook" && request.method === "POST") return await polar.hook(request, env, ctx);
      const door = path === "/mac" || path.startsWith("/account") || path.startsWith("/auth/");
      if (door || path === "/api/mac/token") {
        if (!(await env.SLOW.limit({ key: `${path}/${request.headers.get("CF-Connecting-IP")}` })).success && path !== "/api/mac/token") return problem(429, "Too many tries. Wait a minute.");
        return door ? await accounts.pages(request, env, url) : request.method === "POST" ? await accounts.token(request, env) : problem(405, "That is not how this works.");
      }
      if (path.startsWith("/api/mac/") || path.startsWith("/ai/")) {
        const account = await accounts.fromMac(request, env);
        return account ? await fromMac(request, env, ctx, path, account) : problem(401, "This Mac is not signed in.");
      }
      if (path.startsWith("/api/")) return await fromPhone(request, env, url, path);
      return env.ASSETS.fetch(new Request(new URL("/404", url), { headers: request.headers })).then((r) => new Response(r.body, { status: 404, headers: r.headers }));
    } catch (e) {
      console.error(JSON.stringify({ at: path, error: String(e) }));
      return problem(500, "That did not work. Try again.");
    }
  },

  async scheduled(event, env) {
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare("DELETE FROM sessions WHERE until < ?").bind(now), env.DB.prepare("DELETE FROM mac_asks WHERE until < ?").bind(now), env.DB.prepare("DELETE FROM hooks WHERE at < ?").bind(now - 30 * DAY),
    ]);
    if (!polar.ready(env)) return; // without Polar nobody can have paid, and nothing can be sure either
    // Look every plan up that has run out or was not looked at for a day, so a lost message does not matter.
    for (const a of (await env.DB.prepare("SELECT id FROM accounts WHERE customer = 1 AND (checked < ?1 OR server_until BETWEEN 1 AND ?2) ORDER BY checked LIMIT 300").bind(now - DAY, now).all()).results) {
      await polar.refresh(env, a.id).catch((e) => console.error(JSON.stringify({ at: "refresh", error: String(e) })));
    }
    // Signed up a month ago and never paid: gone, but only if Polar says today that it does not know them.
    for (const a of (await env.DB.prepare("SELECT id FROM accounts WHERE customer = 0 AND created < ? LIMIT 100").bind(now - 30 * DAY).all()).results) {
      try { await polar.refresh(env, a.id); } catch { continue; }
      if (!(await env.DB.prepare("SELECT customer FROM accounts WHERE id = ?").bind(a.id).first())?.customer) await accounts.erase(env, a.id);
    }
    // A server plan that ended: write first, delete a week after that. Without a way to write, nothing is deleted.
    if (!env.EMAIL || !env.EMAIL_FROM) return;
    for (const a of (await env.DB.prepare("SELECT * FROM accounts WHERE server_until > 0 AND server_until < ? LIMIT 100").bind(now - 30 * DAY).all()).results) {
      if (!a.warned) {
        await env.EMAIL.send({ to: a.email, from: env.EMAIL_FROM, subject: "Your Colleo data will be deleted soon", text: `Your Colleo server plan ended on ${new Date(a.server_until).toISOString().slice(0, 10)}. In a week we delete the sealed data on our server. Your Mac and your projects are not touched.\n\nTo keep it, renew the plan: ${env.APP_URL}/account` });
        await env.DB.prepare("UPDATE accounts SET warned = ? WHERE id = ?").bind(now, a.id).run();
      } else if (a.warned < now - 7 * DAY && now > a.server_until + 37 * DAY) {
        await env.ROOM.getByName(a.id).erase();
        await env.DB.prepare("UPDATE accounts SET server_until = 0, warned = 0 WHERE id = ?").bind(a.id).run();
      }
    }
  },
};
