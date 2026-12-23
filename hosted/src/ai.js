// The included AI. Every call first takes the most it could cost out of the
// account's budget, and only then goes to OpenRouter; what it did not use
// comes back. So the real bill cannot pass the budget, whatever happens.
import { DurableObject } from "cloudflare:workers";
import { DAY, problem } from "./tools.js";

export const MODEL = "z-ai/glm-5.3-flash";
const PRICE = { in: 0.15, out: 0.5 };           // Z.ai's official dollars per million tokens; hosts above it are never used
const BUDGET = 7_500_000;                       // millionths of a dollar for each payment
const TAP = { model: "typesafe/jev-1.16", price: 0.05 };  // finds what to tap; double its price today, and only hosts under it are used
const PARTS = 4;                                // it opens in weekly parts, which limits the loss when a payment is taken back
const OUT_MAX = 16_000, IMAGES = 6, IMAGE_TOKENS = 12_000, BODY = 12_000_000, AT_ONCE = 4, STALE = 20 * 60_000;

export class Purse extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`CREATE TABLE IF NOT EXISTS spent (period TEXT PRIMARY KEY, cost REAL NOT NULL);
      CREATE TABLE IF NOT EXISTS held (id TEXT PRIMARY KEY, period TEXT NOT NULL, cost REAL NOT NULL, at INTEGER NOT NULL);`);
  }
  #state(sub, from, until) {
    const period = `${sub}/${from}`, now = Date.now(), part = Math.min(PARTS, Math.floor((now - from) / (7 * DAY)) + 1);
    // A call that never came back has cost, at most, what was held for it.
    for (const h of this.sql.exec("SELECT * FROM held WHERE at < ?", now - STALE).toArray()) this.settle(h.id, h.cost);
    const spent = this.sql.exec("SELECT cost FROM spent WHERE period = ?", period).toArray()[0]?.cost || 0;
    const held = this.sql.exec("SELECT COALESCE(SUM(cost), 0) AS c, COUNT(*) AS n FROM held WHERE period = ?", period).one();
    const open = (BUDGET * part) / PARTS;
    return { period, open, free: until > now ? open - spent - held.c : 0, busy: held.n, next: part < PARTS ? from + part * 7 * DAY : 0 };
  }
  look(sub, from, until) {
    const s = this.#state(sub, from, until);
    return { left: Math.max(0, Math.min(100, Math.floor((s.free / (BUDGET / PARTS)) * 100))), next: s.next };
  }
  hold(sub, from, until, most) {
    const s = this.#state(sub, from, until);
    if (s.busy >= AT_ONCE) return { error: "busy" };
    if (most > s.free) return { error: "empty", next: s.next };
    const id = crypto.randomUUID();
    this.sql.exec("INSERT INTO held VALUES (?, ?, ?, ?)", id, s.period, most, Date.now());
    return { id };
  }
  settle(id, cost) {
    const h = this.sql.exec("DELETE FROM held WHERE id = ? RETURNING *", id).toArray()[0];
    if (h) this.sql.exec("INSERT INTO spent VALUES (?1, ?2) ON CONFLICT (period) DO UPDATE SET cost = cost + ?2", h.period, cost);
  }
  async erase() { await this.ctx.storage.deleteAll(); }
}

/** The request as we send it, and the most it can cost in millionths of a dollar. Throws a sentence. */
export function prepare(d) {
  if (!Array.isArray(d.messages) || !d.messages.length) throw new Error("There is nothing to answer.");
  let images = 0;
  const messages = d.messages.map((m) => ({ ...m, content: Array.isArray(m.content) ? m.content.map((p) => {
    if (p?.type === "text") return { type: "text", text: String(p.text) };
    if (p?.type === "image_url" && /^data:image\/(jpeg|png|webp);base64,/.test(p.image_url?.url)) { images++; return { type: "image_url", image_url: { url: p.image_url.url } }; }
    throw new Error("Only text and pictures can be sent.");
  }) : m.content }));
  if (images > IMAGES) throw new Error("There are too many pictures in one request.");
  const out = Math.min(OUT_MAX, Math.max(1, Number(d.max_tokens || d.max_completion_tokens) || 4096));
  const body = {
    // Little thinking unless asked for more, and one host for each task, which reuses the start of the prompt.
    reasoning: { effort: "low", exclude: true }, ...(/^[0-9a-f]{32}$/.test(d.session_id) ? { session_id: d.session_id } : {}),
    model: MODEL, messages, max_tokens: out, stream: d.stream === true,
    ...Object.fromEntries(["temperature", "top_p", "tools", "tool_choice", "parallel_tool_calls", "response_format", "reasoning", "stop", "seed"].filter((k) => d[k] !== undefined).map((k) => [k, d[k]])),
    provider: { zdr: true, data_collection: "deny", sort: "price", max_price: { prompt: PRICE.in, completion: PRICE.out } },
  };
  // A token is at least one byte, so the bytes are never fewer than the tokens.
  const words = JSON.stringify({ ...body, messages: messages.map((m) => ({ ...m, content: Array.isArray(m.content) ? m.content.map((p) => (p.type === "text" ? p : "")) : m.content })) });
  return { body, most: (new TextEncoder().encode(words).length + 2000 + images * IMAGE_TOKENS) * PRICE.in + out * PRICE.out };
}

/** A question about what to tap: one at a time, about a list or one picture. Throws a sentence. */
export function tap(d) {
  const q = d?.questions?.target, kind = q?.type;
  if (!Array.isArray(d?.state) || Object.keys(d.questions || {}).length !== 1 || !["choice", "box"].includes(kind)) throw new Error("Only questions about what to tap are answered here.");
  let images = 0;
  const state = d.state.slice(0, 4).map((p) => {
    if (typeof p === "string") return p;
    if (p?.type === "image_url" && /^data:image\/(jpeg|png|webp);base64,/.test(p.image_url?.url) && ++images === 1) return { type: "image_url", image_url: { url: p.image_url.url } };
    throw new Error("Only text and one picture can be sent.");
  });
  const criteria = kind === "choice" ? Object.fromEntries(Object.entries(q.criteria || {}).slice(0, 100).map(([k, v]) => [k, String(v)])) : undefined;
  const body = { model: TAP.model, state, questions: { target: { type: kind, instructions: String(q.instructions), criteria } }, provider: { zdr: true, data_collection: "deny", max_price: { prompt: TAP.price, completion: TAP.price } } };
  const words = JSON.stringify({ ...body, state: state.filter((p) => typeof p === "string") });
  return { body, most: (new TextEncoder().encode(words).length + 4000 + images * IMAGE_TOKENS) * TAP.price };
}

const failed = (status, message, code) => Response.json({ error: { message, code } }, { status, headers: { "Cache-Control": "no-store" } });

export async function chat(request, env, ctx, account, read = prepare, path = "chat/completions") {
  if (!env.OPENROUTER_KEY) return failed(503, "The included AI opens soon.", "not_open");
  if (Number(request.headers.get("Content-Length")) > BODY) return failed(413, "The request is too large.", "too_large");
  let ready;
  try { ready = read(JSON.parse(await request.text())); } catch (e) { return failed(400, e instanceof SyntaxError ? "That is not a request." : e.message, "bad_request"); }
  const purse = env.PURSE.getByName(account.id), held = await purse.hold(account.ai_sub, account.ai_from, account.ai_until, ready.most);
  if (held.error === "busy") return failed(429, "Too many requests at once. Try again in a moment.", "busy");
  if (held.error) return failed(402, held.next ? `The included AI for this week is used up. More comes on ${new Date(held.next).toISOString().slice(0, 10)}. Until then you can use your ChatGPT plan or your own key.` : "The included AI for this month is used up. Until your plan renews you can use your ChatGPT plan or your own key.", "used_up");
  let r;
  try {
    r = await fetch(env.OPENROUTER || `https://openrouter.ai/api/v1/${path}`, { method: "POST", headers: { Authorization: `Bearer ${env.OPENROUTER_KEY}`, "Content-Type": "application/json", "HTTP-Referer": env.APP_URL, "X-Title": "Colleo" }, body: JSON.stringify(ready.body) });
  } catch (e) {
    await purse.settle(held.id, ready.most); // it may have been answered and paid for
    return failed(502, "The AI could not be reached. Try again.", "unreachable");
  }
  if (!r.ok) {
    await r.body?.cancel();
    await purse.settle(held.id, 0); // refused requests are not billed
    console.error(JSON.stringify({ at: "ai", status: r.status }));
    return failed(r.status === 429 ? 429 : 502, "The AI is busy. Try again in a moment.", "upstream");
  }
  const real = (u) => (Number.isFinite(u?.cost) ? u.cost * 1e6 : ready.most);
  if (!ready.body.stream) {
    const d = await r.json().catch(() => null);
    await purse.settle(held.id, d ? real(d.usage) : ready.most);
    if (!d) return failed(502, "The AI's answer was not complete. Try again.", "upstream");
    return Response.json({ ...d, usage: d.usage && { ...d.usage, cost: undefined, cost_details: undefined } }, { headers: { "Cache-Control": "no-store" } });
  }
  // One copy goes to the Mac at once; the other is read to its end for the price, also when the Mac hangs up.
  const [out, count] = r.body.tee();
  ctx.waitUntil((async () => {
    let usage = null, rest = "";
    try {
      for await (const part of count.pipeThrough(new TextDecoderStream())) {
        const lines = (rest + part).split("\n");
        rest = lines.pop();
        for (const l of lines) if (l.startsWith("data: {")) try { usage = JSON.parse(l.slice(6)).usage || usage; } catch { /* not for us */ }
      }
    } finally { await purse.settle(held.id, real(usage)); }
  })());
  return new Response(out, { headers: { "Content-Type": "text/event-stream", "Cache-Control": "no-store" } });
}

export async function serve(request, env, ctx, account, path) {
  if (account.ai_until <= Date.now()) return failed(402, "This account has no AI plan.", "no_plan");
  if (path === "/ai/v1/models" && request.method === "GET") return Response.json({ data: [{ id: MODEL, object: "model" }] });
  if (path === "/ai/usage" && request.method === "GET") return Response.json(await env.PURSE.getByName(account.id).look(account.ai_sub, account.ai_from, account.ai_until));
  if (path === "/ai/v1/chat/completions" && request.method === "POST") return chat(request, env, ctx, account);
  if (path === "/ai/v1/decisions" && request.method === "POST") return chat(request, env, ctx, account, tap, "decisions");
  return problem(404, "There is nothing here.");
}
