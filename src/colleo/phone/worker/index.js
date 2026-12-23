import { visitor } from "./access.js";
import { Room } from "./room.js";
import page from "./app.html";
import style from "./app.css";
import script from "./app.js.txt";
import worker from "./sw.js.txt";
import icon from "./icon.png";
import words from "./words.txt";

// A phone asks for its own language: English, the key of every line, and that one.
const wordsFor = (code) => (code ? words.split("\n").filter((l) => l.startsWith("en\t") || l.startsWith(`${code}\t`)).join("\n") : words);

export { Room };

const NAME = /^[0-9a-f]{32}\.(jpg|jpeg|png|gif|webp|heic|mp4|mov|m4v|pdf|pcm)$/;
const TYPES = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", heic: "image/heic", mp4: "video/mp4", mov: "video/quicktime", m4v: "video/mp4", pdf: "application/pdf", pcm: "application/octet-stream" };
const FROM_PHONE = 25 << 20;
const FROM_MAC = 95 << 20;
const MANIFEST = JSON.stringify({
  name: "Colleo", short_name: "Colleo", id: "/", start_url: "/", scope: "/", display: "standalone",
  background_color: "#f5f5f8", theme_color: "#f5f5f8", icons: [{ src: "/public/icon.png", sizes: "512x512", type: "image/png", purpose: "any maskable" }],
});
const SAFE = {
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; media-src 'self' blob:; connect-src 'self'; manifest-src 'self'; worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
  "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff", "Cache-Control": "no-cache",
};
const text = (body, type) => new Response(body, { headers: { ...SAFE, "Content-Type": type } });
const no = (status, error) => Response.json({ error }, { status, headers: SAFE });

async function store(request, env, room, name, limit) {
  const size = Number(request.headers.get("Content-Length")), type = TYPES[name.split(".")[1]];
  if (!request.body || !(size > 0)) return no(411, "The file is empty.");
  if (size > limit) return no(413, `The file is larger than ${limit >> 20} MB.`);
  await env.FILES.put(name, request.body, { httpMetadata: { contentType: type } });
  await room.file(name, type);
  return Response.json({ file: name });
}

async function show(request, env, name) {
  const f = await env.FILES.get(name, { range: request.headers, onlyIf: request.headers });
  if (!f) return no(404, "This file is gone.");
  const h = new Headers({ "Content-Type": TYPES[name.split(".")[1]], "Accept-Ranges": "bytes", "Cache-Control": "private, max-age=86400", "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "sandbox", ETag: f.httpEtag });
  if (!("body" in f)) return new Response(null, { status: 304, headers: h });
  const part = request.headers.has("Range") && f.range;
  if (part) {
    const from = part.offset ?? f.size - part.suffix, length = part.length ?? f.size - from;
    h.set("Content-Range", `bytes ${from}-${from + length - 1}/${f.size}`);
    h.set("Content-Length", String(length));
  } else h.set("Content-Length", String(f.size));
  return new Response(f.body, { status: part ? 206 : 200, headers: h });
}

function enter(request, room, who) {
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return no(426, "This address is for live connections.");
  const headers = new Headers(request.headers);
  headers.set("x-colleo-who", who);
  return room.fetch(new Request("https://room/", { headers }));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url), path = url.pathname;
    if (path === "/public/icon.png") return text(icon, "image/png");
    if (path === "/public/manifest.json") return text(MANIFEST, "application/manifest+json");
    const who = await visitor(request, env);
    if (!who) return no(403, "Cloudflare Access does not protect this address yet, or you are not signed in. Colleo stays closed until then.");
    const room = env.ROOM.getByName("mac"), at = path.match(/^\/(?:mac\/)?file\/([^/]+)$/)?.[1];
    if (at && !NAME.test(at)) return no(404, "There is no such file.");
    try {
      if (who.mac) {
        if (path === "/mac/socket") return await enter(request, room, "mac");
        if (at && request.method === "PUT") return await store(request, env, room, at, FROM_MAC);
        if (at && request.method === "GET") return await show(request, env, at);
        return no(404, "There is nothing here.");
      }
      if (request.method === "GET" && path === "/") return text(page, "text/html; charset=utf-8");
      if (request.method === "GET" && path === "/app.css") return text(style, "text/css; charset=utf-8");
      if (request.method === "GET" && path === "/app.js") return text(script, "text/javascript; charset=utf-8");
      if (request.method === "GET" && path === "/words.txt") return text(wordsFor(new URL(request.url).search.slice(1)), "text/plain; charset=utf-8");
      if (request.method === "GET" && path === "/sw.js") return text(worker, "text/javascript; charset=utf-8");
      // Everything below changes or shows something: only from this app's own pages.
      const upgrade = request.headers.has("Upgrade");
      if ((request.method !== "GET" || upgrade) && request.headers.get("Origin") !== url.origin) return no(403, "Not from this app.");
      if (path === "/api/pair" && request.method === "POST") {
        const d = await request.json(), r = await room.pair(String(d.code || ""), d.name, who.email);
        if (r.error) return no(400, r.error);
        return new Response("{}", { headers: { ...SAFE, "Content-Type": "application/json", "Set-Cookie": `colleo=${r.cookie}; Path=/; Max-Age=31536000; HttpOnly; Secure; SameSite=Strict` } });
      }
      const cookie = request.headers.get("Cookie")?.match(/(?:^|;\s*)colleo=([0-9a-f.]+)/)?.[1];
      const device = await room.device(cookie, who.email);
      if (!device) return no(401, "This phone is not paired.");
      if (path === "/api/me") return Response.json(device, { headers: SAFE });
      if (path === "/api/socket") return await enter(request, room, device.id);
      if (at && request.method === "GET") return await show(request, env, at);
      if (at && request.method === "PUT") return await store(request, env, room, at, FROM_PHONE);
      if (path === "/api/do" && request.method === "POST") {
        const d = await request.json(), r = await room.do(device.id, String(d.id || ""), d.cmd);
        return Response.json(r, { status: r.error ? 409 : 200, headers: SAFE });
      }
      if (path === "/api/push" && request.method === "POST") {
        const d = await request.json();
        await room.subscribe(device.id, d.sub, d.every !== false);
        return Response.json({}, { headers: SAFE });
      }
      return no(404, "There is nothing here.");
    } catch (e) {
      console.error(JSON.stringify({ at: path, error: String(e) }));
      return no(500, "That did not work. Try again.");
    }
  },
};
