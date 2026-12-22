import { DurableObject } from "cloudflare:workers";
import { newKeys, push, subscription } from "../../src/colleo/phone/worker/push.js";
import { DAY, hex, random } from "./tools.js";

// What this account costs, in millionths of a dollar, at Cloudflare's list prices.
const COST = { heard: 0.0075, second: 1.6, row: 1, put: 4.5, get: 0.36, gigabyteMonth: 18_500, call: 0.45 };
const ALL = 1_500_000, LIVE = 1_400_000;        // a month's limit, and where the live picture stops first
const LIVE_SECONDS = 200 * 3600, ROOM_FOR_FILES = 5e9;
const INCOME = 3_300_000;                        // of $4, after Polar's fees
const AWAKE = 10_000;                            // ms this object stays awake after something happened
const BOX = 1_400_000, MAIL_MAX = 200, PHONES_MAX = 8;
const ID = /^[0-9a-f]{8}$/, NAME = /^[0-9a-f]{32}$/;
const month = () => new Date().toISOString().slice(0, 7);
const sealed = (b) => typeof b === "string" && b.length < BOX && /^[\w-]+$/.test(b);

/**
 * Where one account's Mac and phones meet. Everything of the user's is in
 * boxes (see ../app/link.js) that this object stores and passes on and cannot
 * open. It sees ids, sizes and times.
 */
export class Room extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.pairing = new Map(); // device id -> who waits for the Mac's answer
    this.last = 0;            // when something last happened
    this.unsaved = 0;
    ctx.blockConcurrencyWhile(() => this.make());
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async make() {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS docs (key TEXT PRIMARY KEY, box TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS devices (id TEXT PRIMARY KEY, keys TEXT NOT NULL, push TEXT, every INTEGER NOT NULL DEFAULT 1, seen INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS mail (seq INTEGER PRIMARY KEY AUTOINCREMENT, device TEXT NOT NULL, box TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS files (name TEXT PRIMARY KEY, size INTEGER NOT NULL, at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    `);
    if (!this.meta("vapid")) this.keep("vapid", await newKeys());
    this.use = this.meta("use") || {};
  }

  meta(key) {
    const r = this.sql.exec("SELECT value FROM meta WHERE key = ?", key).toArray()[0];
    return r && JSON.parse(r.value);
  }
  keep(key, value) { this.sql.exec("INSERT OR REPLACE INTO meta VALUES (?, ?)", key, JSON.stringify(value)); }
  get mac() { return this.ctx.getWebSockets("mac").find((w) => w.readyState === 1); }
  phones(id) { return this.ctx.getWebSockets(id ? `phone:${id}` : "phone"); }
  send(sockets, message) {
    const text = JSON.stringify(message);
    for (const w of [sockets].flat()) try { w?.send(text); } catch { /* it just closed */ }
  }
  devices() {
    return this.sql.exec("SELECT id, seen, push IS NOT NULL AS push FROM devices ORDER BY seen DESC").toArray().map((d) => ({ ...d, push: !!d.push, online: this.phones(d.id).length > 0 }));
  }

  // ---- the meter
  /** Count what just happened. False: this month's limit is reached. */
  spend(cost, live) {
    const now = Date.now();
    if (this.use.month !== month()) this.use = { month: month(), cost: 0, live: 0, seconds: 0, told: 0, stop: false };
    const awake = Math.min(AWAKE, now - this.last) / 1000;
    this.use.cost += cost + awake * COST.second; this.use.seconds += awake;
    if (live) this.use.live += Math.min(2, (now - (this.lively || 0)) / 1000), this.lively = now;
    this.last = now;
    this.unsaved += cost + awake * COST.second;
    if (this.unsaved > 1000) { this.unsaved = 0; this.use.cost += COST.row; this.keep("use", this.use); }
    if (this.use.seconds - this.use.told > 600) this.tell();
    return this.use.cost < ALL;
  }
  get liveOk() { return this.use.month !== month() || (this.use.cost < LIVE && this.use.live < LIVE_SECONDS && !this.use.stop); }
  /** Add this object's time to everyone's, and stop live pictures before the shared bill can pass the income. */
  tell() {
    const add = Math.round(this.use.seconds - this.use.told);
    this.use.told += add;
    this.ctx.waitUntil((async () => {
      await this.env.DB.prepare("INSERT INTO months VALUES (?1, ?2) ON CONFLICT (month) DO UPDATE SET seconds = seconds + ?2").bind(month(), add).run();
      const { seconds } = await this.env.DB.prepare("SELECT seconds FROM months WHERE month = ?").bind(month()).first();
      const { n } = await this.env.DB.prepare("SELECT COUNT(*) AS n FROM accounts WHERE server_until > ?").bind(Date.now()).first();
      // 400,000 GB-s are included; after that every started million costs $12.50, whatever part of it is used.
      const bill = Math.ceil(Math.max(0, seconds * 0.128 - 380_000) / 1e6) * 12_500_000;
      this.use.stop = bill > 0 && bill > n * INCOME;
    })().catch((e) => console.error(JSON.stringify({ at: "months", error: String(e) }))));
  }
  usage() {
    const u = this.use.month === month() ? this.use : { cost: 0, live: 0 };
    return { live: Math.min(100, Math.round(Math.max(u.live / LIVE_SECONDS, u.cost / LIVE) * 100)), files: Math.round((this.size() / ROOM_FOR_FILES) * 100) };
  }
  size() { return this.sql.exec("SELECT COALESCE(SUM(size), 0) AS n FROM files").one().n; }

  // ---- called by the Worker
  exists(id) { return this.sql.exec("SELECT 1 FROM devices WHERE id = ?", String(id)).toArray().length > 0; }
  code() {
    const c = this.meta("code");
    return c && c.until > Date.now() && this.mac ? { pub: c.pub } : null;
  }

  /** A phone that has seen the Mac's code proves it to the Mac; only the Mac can judge. */
  async pair(m) {
    this.spend(COST.call);
    if (!this.code()) return { error: "This code is not valid any more. Get a new one on your Mac." };
    if (![m.pub, m.proof, m.name].every((x) => sealed(x) && x.length < 600)) return { error: "That is not the code. Check it on your Mac." };
    if (this.sql.exec("SELECT COUNT(*) AS n FROM devices").one().n >= PHONES_MAX) return { error: `This account has ${PHONES_MAX} devices. Remove one on your Mac first.` };
    if (this.pairing.size > 4) return { error: "Another device is being connected. Try again in a moment." };
    const id = hex(random(4));
    const answer = new Promise((done) => { this.pairing.set(id, done); setTimeout(() => done(null), 15_000); });
    this.send(this.mac, { t: "pair", device: id, pub: m.pub, proof: m.proof, name: m.name });
    const r = await answer;
    this.pairing.delete(id);
    if (!r) return { error: "Your Mac did not answer. Check that it is on and online." };
    if (!r.ok || !sealed(r.keys) || !sealed(r.proof)) return { error: r.last ? "Too many tries. Get a new code on your Mac." : "That is not the code. Check it on your Mac." };
    this.keep("code", null);
    this.sql.exec("INSERT INTO devices (id, keys, seen) VALUES (?, ?, ?)", id, r.keys, Date.now());
    this.send(this.mac, { t: "devices", devices: this.devices(), paired: id });
    return { id, keys: r.keys, proof: r.proof };
  }

  subscribe(id, sub, every) {
    this.sql.exec("UPDATE devices SET push = ?, every = ? WHERE id = ?", sub ? JSON.stringify(subscription(sub)) : null, every ? 1 : 0, id);
    this.send(this.mac, { t: "devices", devices: this.devices() });
  }

  /** May this file be stored? Its place is kept before the bytes come. */
  room(name, size) {
    if (!NAME.test(name)) return "There is no such file.";
    const old = this.sql.exec("SELECT size FROM files WHERE name = ?", name).toArray()[0]?.size || 0;
    if (this.size() - old + size > ROOM_FOR_FILES) return "The 5 GB for files are full. Remove something from a board.";
    // A month of storage is counted when the file comes.
    if (!this.spend(COST.put + COST.call + (size / 1e9) * COST.gigabyteMonth)) return "This month's limit is reached.";
    this.sql.exec("INSERT OR REPLACE INTO files VALUES (?, ?, ?)", name, size, Date.now());
    return "";
  }
  read() { return this.spend(COST.get + COST.call); }

  /** Something from a phone for the Mac. {ok}, {later} or {error}. */
  up(device, m) {
    if (!sealed(m.box)) return { error: "That is not something the Mac can do." };
    if (this.mac) { this.send(this.mac, { t: "up", device, box: m.box }); return { ok: true }; }
    if (!m.later) return { error: "Your Mac is offline. Try again when it is back." };
    if (m.box.length > 60_000 || this.sql.exec("SELECT COUNT(*) AS n FROM mail").one().n >= MAIL_MAX) return { error: "Too much is waiting for your Mac already." };
    this.sql.exec("INSERT INTO mail (device, box) VALUES (?, ?)", device, m.box);
    return { later: true };
  }

  /** Another Mac took the account over: nothing sealed for the old one is of use to it. */
  async fresh() {
    for (const w of this.ctx.getWebSockets("mac")) w.close(4003, "another Mac is connected now");
    await this.clear("Your account has a new Mac");
  }
  async clear(why) {
    for (const w of this.phones()) w.close(4001, why);
    const all = this.sql.exec("SELECT name FROM files").toArray().map((f) => f.name);
    for (const t of ["docs", "devices", "mail", "files"]) this.sql.exec(`DELETE FROM ${t}`);
    this.keep("code", null);
    await this.drop(all);
  }
  async drop(names) {
    for (let i = 0; i < names.length; i += 1000) await this.env.FILES.delete(names.slice(i, i + 1000).map((n) => `${this.ctx.id.name}/${n}`));
  }
  async erase() {
    for (const w of this.ctx.getWebSockets()) w.close(4001, "the account was deleted");
    await this.clear("the account was deleted");
    await this.ctx.storage.deleteAll();
    await this.make(); // empty, but usable again if the person comes back
  }

  // ---- live connections
  async fetch(request) {
    const who = request.headers.get("x-colleo-who"), readOnly = request.headers.get("x-colleo-read") === "1", [here, there] = Object.values(new WebSocketPair());
    this.spend(COST.call);
    if (who === "mac") {
      for (const old of this.ctx.getWebSockets("mac")) old.close(4000, "another connection from the Mac");
      this.ctx.acceptWebSocket(there, ["mac"]);
      this.send(there, { t: "hello", devices: this.devices(), files: this.sql.exec("SELECT name FROM files").toArray().map((f) => f.name), usage: this.usage() });
      for (const m of this.sql.exec("SELECT * FROM mail ORDER BY seq").toArray()) this.send(there, { t: "up", device: m.device, box: m.box, seq: m.seq });
      this.send(this.phones(), { t: "mac", on: true });
    } else {
      this.ctx.acceptWebSocket(there, ["phone", `phone:${who}`]);
      there.serializeAttachment({ id: who, looking: true, read: readOnly });
      this.sql.exec("UPDATE devices SET seen = ? WHERE id = ?", Date.now(), who);
      const docs = {}, me = this.sql.exec("SELECT keys, push IS NOT NULL AS push, every FROM devices WHERE id = ?", who).one();
      // In parts, so that no message grows past what a connection carries.
      this.send(there, { t: "keys", box: me.keys });
      let size = 0;
      const part = () => { this.send(there, { t: "docs", docs }); for (const k of Object.keys(docs)) delete docs[k]; size = 0; };
      for (const d of this.sql.exec("SELECT * FROM docs").toArray()) { if (size + d.box.length > 700_000) part(); docs[d.key] = d.box; size += d.box.length; }
      part();
      this.send(there, { t: "hello", id: who, mac: !!this.mac && !readOnly, key: this.meta("vapid").pub, push: !!me.push, every: !!me.every });
      this.send(this.mac, { t: "devices", devices: this.devices() });
    }
    return new Response(null, { status: 101, webSocket: here });
  }

  async webSocketMessage(ws, text) {
    const isMac = this.ctx.getTags(ws).includes("mac");
    if (typeof text !== "string") {
      // A live picture from the Mac: 8 letters for the phone it is for, then a box.
      if (!isMac || text.byteLength < 9 || !this.spend(COST.heard, true) || !this.liveOk) return;
      for (const w of this.phones(new TextDecoder().decode(text.slice(0, 8)))) w.send(text.slice(8));
      return;
    }
    let m;
    try { m = JSON.parse(text); } catch { return; }
    const paid = this.spend(COST.heard);
    if (isMac) return this.fromMac(m, paid);
    const at = ws.deserializeAttachment();
    if (m.t === "looking") ws.serializeAttachment({ ...at, looking: m.on === true });
    if (m.t !== "up") return;
    const id = String(m.id || "").slice(0, 64);
    if (at.read) return this.send(ws, { t: "reply", id, error: "Your plan has ended. Renew it to continue." });
    if (!paid) return this.send(ws, { t: "reply", id, error: "This month's limit is reached. It starts again next month." });
    if (m.live && !this.liveOk) return this.send(ws, { t: "limit" });
    const r = this.up(at.id, m);
    if (!r.ok && !m.live) this.send(ws, { t: "reply", id, ...r });
  }

  async webSocketClose(ws, code) {
    if (code !== 1006) try { ws.close(); } catch { /* closed already */ }
    this.left(ws);
  }
  webSocketError(ws) { this.left(ws); }
  left(ws) {
    if (this.ctx.getTags(ws).includes("mac")) {
      if (!this.ctx.getWebSockets("mac").some((w) => w !== ws && w.readyState === 1)) this.send(this.phones(), { t: "mac", on: false });
    } else this.send(this.mac, { t: "devices", devices: this.devices() });
  }

  async fromMac(m, paid) {
    switch (m.t) {
      case "put":
        if (!paid || !NAME.test(m.key) || !sealed(m.box)) break;
        this.spend(COST.row);
        this.sql.exec("INSERT OR REPLACE INTO docs VALUES (?, ?)", m.key, m.box);
        this.send(this.phones(), { t: "put", key: m.key, box: m.box });
        break;
      case "only": { // everything the Mac still has; the rest is gone
        const docs = new Set(m.keys), files = new Set(m.files);
        for (const { key } of this.sql.exec("SELECT key FROM docs").toArray()) if (!docs.has(key)) {
          this.sql.exec("DELETE FROM docs WHERE key = ?", key);
          this.send(this.phones(), { t: "drop", key });
        }
        const old = this.sql.exec("SELECT name FROM files WHERE at < ?", Date.now() - DAY).toArray().map((f) => f.name).filter((n) => !files.has(n)).slice(0, 500);
        for (const n of old) this.sql.exec("DELETE FROM files WHERE name = ?", n);
        await this.drop(old);
        break;
      }
      case "forget":
        if (!NAME.test(m.file)) break;
        this.sql.exec("DELETE FROM files WHERE name = ?", m.file);
        await this.drop([m.file]);
        break;
      case "code":
        this.keep("code", m.pub && sealed(m.pub) ? { pub: m.pub, until: Date.now() + Math.min(15, Number(m.minutes) || 0) * 60_000 } : null);
        break;
      case "paired":
        this.pairing.get(m.device)?.(m);
        break;
      case "keys": // a new key for everything kept here, sealed for one phone
        if (ID.test(m.device) && sealed(m.box)) { this.sql.exec("UPDATE devices SET keys = ? WHERE id = ?", m.box, m.device); this.send(this.phones(m.device), { t: "keys", box: m.box }); }
        break;
      case "remove":
        this.sql.exec("DELETE FROM devices WHERE id = ?", String(m.id));
        this.sql.exec("DELETE FROM mail WHERE device = ?", String(m.id));
        for (const w of this.phones(String(m.id))) w.close(4001, "removed on the Mac");
        this.send(this.mac, { t: "devices", devices: this.devices() });
        break;
      case "wipe":
        await this.clear("turned off on the Mac");
        break;
      case "got":
        this.sql.exec("DELETE FROM mail WHERE seq = ?", m.seq);
        break;
      case "to":
        if (ID.test(m.to) && sealed(m.box)) this.send(this.phones(m.to), { t: "to", box: m.box });
        break;
      case "notify":
        if (paid && sealed(m.box) && m.box.length < 3500) await this.notify(m);
        break;
    }
  }

  async notify(m) {
    const vapid = this.meta("vapid");
    const to = this.sql.exec("SELECT id, push, every FROM devices WHERE push IS NOT NULL").toArray()
      .filter((d) => (m.urgent || d.every) && !this.phones(d.id).some((w) => w.deserializeAttachment()?.looking));
    await Promise.all(to.map(async (d) => {
      try {
        if (!(await push(JSON.parse(d.push), { box: m.box }, vapid, this.env.APP_URL, m.urgent === true))) this.sql.exec("UPDATE devices SET push = NULL WHERE id = ?", d.id);
      } catch (e) { console.error(JSON.stringify({ at: "notify", error: String(e) })); }
    }));
  }
}
