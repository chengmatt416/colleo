import { DurableObject } from "cloudflare:workers";
import { newKeys, push, subscription } from "./push.js";

const CODE_TRIES = 5;
const LATER = new Set(["say", "board.add"]); // what may wait for a Mac that is offline
const MAIL_MAX = 200;
const DAY = 86_400_000;

const hex = (b) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
const digest = async (s) => hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
const same = (a, b) => a.length === b.length && crypto.subtle.timingSafeEqual(new TextEncoder().encode(a), new TextEncoder().encode(b));

/**
 * Where one Mac and its phones meet. The Mac calls in from wherever it is and
 * keeps small documents here (projects, chats, boards); phones get them at
 * once and after every change, also while the Mac is offline.
 */
export class Room extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    ctx.blockConcurrencyWhile(async () => {
      this.sql.exec(`
        CREATE TABLE IF NOT EXISTS docs (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS devices (id TEXT PRIMARY KEY, name TEXT NOT NULL, email TEXT NOT NULL, secret TEXT NOT NULL,
          push TEXT, every INTEGER NOT NULL DEFAULT 1, seen INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS mail (seq INTEGER PRIMARY KEY AUTOINCREMENT, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS files (name TEXT PRIMARY KEY, type TEXT NOT NULL, at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      `);
      if (!this.meta("vapid")) this.keep("vapid", await newKeys());
    });
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  // ---- small helpers
  meta(key) {
    const r = this.sql.exec("SELECT value FROM meta WHERE key = ?", key).toArray()[0];
    return r && JSON.parse(r.value);
  }
  keep(key, value) {
    this.sql.exec("INSERT OR REPLACE INTO meta VALUES (?, ?)", key, JSON.stringify(value));
  }
  get mac() {
    return this.ctx.getWebSockets("mac").find((w) => w.readyState === 1);
  }
  phones(id) {
    return this.ctx.getWebSockets(id ? `phone:${id}` : "phone");
  }
  send(sockets, message) {
    const text = JSON.stringify(message);
    for (const w of [sockets].flat()) {
      try { w?.send(text); } catch { /* it just closed */ }
    }
  }
  devices() {
    return this.sql.exec("SELECT id, name, email, seen, push IS NOT NULL AS push FROM devices ORDER BY seen DESC").toArray().map((d) => ({ ...d, push: !!d.push, online: this.phones(d.id).length > 0 }));
  }

  // ---- called by the Worker
  /** The device a cookie belongs to, or null. */
  async device(cookie, email) {
    const [id, secret] = String(cookie || "").split(".");
    const d = secret && this.sql.exec("SELECT * FROM devices WHERE id = ?", id).toArray()[0];
    return d && d.email === email && same(d.secret, await digest(secret)) ? { id: d.id, name: d.name } : null;
  }

  /** A phone shows the code the Mac shows: {cookie} or {error}. */
  async pair(code, name, email) {
    const now = this.meta("code");
    if (!now || now.until < Date.now()) return { error: "This code is not valid any more. Get a new one on your Mac." };
    if (!/^\d{6}$/.test(code) || !same(now.code, code)) {
      now.tries = (now.tries || 0) + 1;
      this.keep("code", now.tries >= CODE_TRIES ? null : now);
      if (now.tries >= CODE_TRIES) this.send(this.mac, { t: "code.used" });
      return { error: now.tries >= CODE_TRIES ? "Too many tries. Get a new code on your Mac." : "That is not the code. Check it on your Mac." };
    }
    this.keep("code", null); // good once, taken before anything waits
    const id = hex(crypto.getRandomValues(new Uint8Array(4))), secret = hex(crypto.getRandomValues(new Uint8Array(32)));
    this.sql.exec("INSERT INTO devices (id, name, email, secret, seen) VALUES (?, ?, ?, ?, ?)", id, String(name || "Phone").slice(0, 40), email, await digest(secret), Date.now());
    this.send(this.mac, { t: "devices", devices: this.devices(), paired: id });
    return { cookie: `${id}.${secret}` };
  }

  subscribe(id, sub, every) {
    this.sql.exec("UPDATE devices SET push = ?, every = ? WHERE id = ?", sub ? JSON.stringify(subscription(sub)) : null, every ? 1 : 0, id);
    this.send(this.mac, { t: "devices", devices: this.devices() });
  }

  file(name, type) {
    this.sql.exec("INSERT OR REPLACE INTO files VALUES (?, ?, ?)", name, type, Date.now());
  }

  /** One thing a phone wants done. {ok}, {later} or {error}. */
  do(device, id, cmd) {
    if (typeof cmd?.action !== "string" || JSON.stringify(cmd).length > 20_000) return { error: "That is not something the Mac can do." };
    const mail = { t: "do", id, device, cmd };
    if (this.mac) { this.send(this.mac, mail); return { ok: true }; }
    if (!LATER.has(cmd.action)) return { error: "Your Mac is offline. Try again when it is back." };
    if (this.sql.exec("SELECT COUNT(*) AS n FROM mail").one().n >= MAIL_MAX) return { error: "Too much is waiting for your Mac already." };
    this.sql.exec("INSERT INTO mail (value) VALUES (?)", JSON.stringify(mail));
    return { later: true };
  }

  // ---- live connections
  async fetch(request) {
    const who = request.headers.get("x-colleo-who"), [here, there] = Object.values(new WebSocketPair());
    if (who === "mac") {
      for (const old of this.ctx.getWebSockets("mac")) old.close(4000, "another connection from the Mac");
      this.ctx.acceptWebSocket(there, ["mac"]);
      this.send(there, { t: "hello", devices: this.devices(), files: this.sql.exec("SELECT name FROM files").toArray().map((f) => f.name) });
      for (const m of this.sql.exec("SELECT * FROM mail ORDER BY seq").toArray()) this.send(there, { ...JSON.parse(m.value), seq: m.seq });
      this.send(this.phones(), { t: "mac", on: true });
    } else {
      this.ctx.acceptWebSocket(there, ["phone", `phone:${who}`]);
      there.serializeAttachment({ id: who, looking: true });
      this.sql.exec("UPDATE devices SET seen = ? WHERE id = ?", Date.now(), who);
      const docs = {};
      for (const d of this.sql.exec("SELECT * FROM docs").toArray()) docs[d.key] = JSON.parse(d.value);
      const me = this.sql.exec("SELECT push IS NOT NULL AS push, every FROM devices WHERE id = ?", who).one();
      this.send(there, { t: "hello", id: who, mac: !!this.mac, docs, key: this.meta("vapid").pub, push: !!me.push, every: !!me.every });
      this.send(this.mac, { t: "devices", devices: this.devices() });
    }
    return new Response(null, { status: 101, webSocket: here });
  }

  async webSocketMessage(ws, text) {
    if (typeof text !== "string") {
      // A live picture from the Mac: 8 letters for the phone it is for, then the rest.
      if (!this.ctx.getTags(ws).includes("mac") || text.byteLength < 9) return;
      for (const w of this.phones(new TextDecoder().decode(text.slice(0, 8)))) w.send(text.slice(8));
      return;
    }
    let m;
    try { m = JSON.parse(text); } catch { return; }
    if (this.ctx.getTags(ws).includes("mac")) return this.fromMac(m);
    const { id } = ws.deserializeAttachment();
    if (m.t === "looking") ws.serializeAttachment({ id, looking: m.on === true });
    if (m.t === "frame") this.send(this.mac, { t: "frame", device: id, who: String(m.who), n: Number(m.n), edge: Number(m.edge) });
    if (m.t === "film") this.send(this.mac, { t: "film", device: id, on: m.on, seen: m.seen, key: m.key });
    if (m.t === "hands" && Array.isArray(m.e) && text.length < 20_000) this.send(this.mac, { t: "hands", device: id, e: m.e }); // never stored
    if (m.t === "do") {
      const r = this.do(id, m.id, m.cmd);
      if (!r.ok) this.send(ws, { t: "reply", id: m.id, ...r });
    }
  }

  async webSocketClose(ws, code) {
    if (code !== 1006) ws.close();
    this.left(ws);
  }
  webSocketError(ws) {
    this.left(ws);
  }
  left(ws) {
    if (this.ctx.getTags(ws).includes("mac")) {
      if (!this.ctx.getWebSockets("mac").some((w) => w !== ws && w.readyState === 1)) this.send(this.phones(), { t: "mac", on: false });
    } else this.send(this.mac, { t: "devices", devices: this.devices() });
  }

  async fromMac(m) {
    switch (m.t) {
      case "put":
        this.sql.exec("INSERT OR REPLACE INTO docs VALUES (?, ?)", m.key, JSON.stringify(m.value));
        this.send(this.phones(), { t: "put", key: m.key, value: m.value });
        break;
      case "only": { // everything the Mac still has; the rest is gone
        const gone = this.sql.exec("SELECT key FROM docs").toArray().map((d) => d.key).filter((k) => !m.keys.includes(k));
        for (const key of gone) {
          this.sql.exec("DELETE FROM docs WHERE key = ?", key);
          this.send(this.phones(), { t: "drop", key });
        }
        const old = this.sql.exec("SELECT name FROM files WHERE at < ?", Date.now() - DAY).toArray().map((f) => f.name).filter((n) => !m.files.includes(n)).slice(0, 500);
        for (const n of old) this.sql.exec("DELETE FROM files WHERE name = ?", n);
        if (old.length) await this.env.FILES.delete(old);
        break;
      }
      case "forget": // a picture nobody needs any more
        this.sql.exec("DELETE FROM files WHERE name = ?", m.file);
        await this.env.FILES.delete(m.file);
        break;
      case "code":
        this.keep("code", { code: m.code, until: Date.now() + m.minutes * 60_000 });
        break;
      case "remove":
        this.sql.exec("DELETE FROM devices WHERE id = ?", m.id);
        for (const w of this.phones(m.id)) w.close(4001, "removed on the Mac");
        this.send(this.mac, { t: "devices", devices: this.devices() });
        break;
      case "wipe": { // the user turned the phone off
        for (const w of this.phones()) w.close(4001, "turned off on the Mac");
        const all = this.sql.exec("SELECT name FROM files").toArray().map((f) => f.name);
        for (const t of ["docs", "devices", "mail", "files"]) this.sql.exec(`DELETE FROM ${t}`);
        this.keep("code", null);
        for (let i = 0; i < all.length; i += 1000) await this.env.FILES.delete(all.slice(i, i + 1000));
        break;
      }
      case "got":
        this.sql.exec("DELETE FROM mail WHERE seq = ?", m.seq);
        break;
      case "reply":
        this.send(this.phones(m.to), { ...m, to: undefined });
        break;
      case "hands":
      case "film":
      case "voice":
        this.send(this.phones(m.to), { ...m, to: undefined });
        break;
      case "notify":
        await this.notify(m);
        break;
    }
  }

  async notify(m) {
    const vapid = this.meta("vapid"), contact = this.env.APP_URL || "https://example.com";
    const to = this.sql.exec("SELECT id, push, every FROM devices WHERE push IS NOT NULL").toArray()
      .filter((d) => (m.urgent || d.every) && !this.phones(d.id).some((w) => w.deserializeAttachment()?.looking));
    await Promise.all(to.map(async (d) => {
      try {
        const { title, body, tag, open, ask } = m;
        if (!(await push(JSON.parse(d.push), { title, body, tag, open, ask }, vapid, contact, m.urgent))) this.sql.exec("UPDATE devices SET push = NULL WHERE id = ?", d.id);
      } catch (e) {
        console.error(JSON.stringify({ at: "notify", error: String(e) }));
      }
    }));
  }
}
