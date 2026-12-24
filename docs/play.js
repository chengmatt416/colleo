// The visitor runs a small company for a minute. The Mac, phone and iPad here are drawings of the real app;
// everything on them reacts, and every decision changes the thing being made.
const $ = (q, r = document) => r.querySelector(q), $$ = (q, r = document) => [...r.querySelectorAll(q)];
const body = document.body, calm = matchMedia("(prefers-reduced-motion: reduce)"), small = matchMedia("(max-width: 760px)");
const NAMES = ["Mia", "Theo", "Ines"], TINT = ["coral", "blue", "green"], SPRING = getComputedStyle(document.documentElement).getPropertyValue("--spring") || "ease-out", OUT = "cubic-bezier(.23, 1, .32, 1)", BOTH = "cubic-bezier(.77, 0, .175, 1)";
window.WORDS ??= {};
/** The language somebody asked for, in the spelling of our files: zh-TW is zh-Hant, pt is pt-BR, no is nb. */
const known = (want) => {
  const w = (want || "").toLowerCase(), all = Object.keys(LANGS), two = w.split("-")[0];
  if (two === "zh") return /hant|tw|hk|mo/.test(w) ? "zh-Hant" : "zh-Hans";
  const same = { no: "nb", nn: "nb", iw: "he", in: "id", tl: "fil" }[two] || two;
  return all.find((l) => l.toLowerCase() === w) || all.find((l) => l.toLowerCase().split("-")[0] === same);
};
let lang = [new URLSearchParams(location.search).get("lang"), localStorage.getItem("colleo-lang"), ...navigator.languages].map(known).find(Boolean) || "en";
const MISS = (window.MISS = new Set());
const t = (s) => { const w = window.WORDS[lang]; if (w && s && !(s in w)) MISS.add(s); return w?.[s] ?? s; };
const fill = (s, o) => t(s).replace(/\{(\w+)\}/g, (_, k) => o[k]);
const el = (tag, cls = "", text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const MARKS = { "zh-Hant": "「」", ja: "「」", de: "„“", cs: "„“", pl: "„”", ro: "„”", hu: "„”", fr: ["« ", " »"], es: "«»", it: "«»", nb: "«»", el: "«»", ru: "«»", uk: "«»", fa: "«»", sv: "””", fi: "””" };
const quote = (s) => { const [a, b] = MARKS[lang] || "“”"; return a + t(s) + b; };
const face = (i, cls = "") => el("b", `orb ${TINT[i]} ${cls}`);
const btn = (cls, text, act) => { const b = el("button", cls, text); b.type = "button"; if (act) b.onclick = act; return b; };

// ---- Time. Everything waits through hold(), so a visitor can leave or jump ahead at any moment.
class Left extends Error {}
let run = 0, chap = -1, target = -1;
const open = new Set(), fast = () => chap < target;
const quiet = (p) => p.catch((e) => { if (!(e instanceof Left)) throw e; });
function hold(set, auto) {
  const me = run;
  if (fast()) return Promise.resolve(auto?.());
  return new Promise((ok, no) => {
    let over = false;
    const end = (v) => { if (over) return; over = true; open.delete(skip); me === run ? ok(v) : no(new Left()); }, skip = () => end(me === run ? auto?.() : null);
    open.add(skip); set(end);
  });
}
const wait = (ms) => hold((end) => setTimeout(end, calm.matches ? Math.min(ms, 260) : ms));
const flush = () => [...open].forEach((f) => f());

// ---- The three colleagues. They live on the Mac's own layer, so they move with it.
const mac = $(".mac"), wind = $(".wind"), glass = $(".glass"), island = $(".island"), note = $(".note"), phone = $(".phone .scr"), pad = $(".pad .scr"), coach = $(".coach"), marble = $(".marble"), flood = $(".flood");
const who = $$(".team .who").map((e, i) => ({ e, ball: $(".orb", e), i, x: 0, y: 0, k: 0.42 }));
const local = (x, y) => { const r = mac.getBoundingClientRect(), s = r.width / mac.offsetWidth || 1; return [(x - r.left) / s, (y - r.top) / s]; };
const size = () => (small.matches ? 0.34 : 0.42);
/** Jump to a point on the screen (the feet land there): even pace across, a thrown ball's arc, then weight. */
async function jump(o, cx, cy, k = size(), ms = 560) {
  const [x, y] = local(cx, cy), from = [o.x, o.y], far = Math.hypot(x - from[0], y - from[1]);
  Object.assign(o, { x, y }); fit(o); o.ball.style.scale = o.k = k; o.e.getAnimations().forEach((a) => a.id === "jump" && a.cancel()); o.e.style.transform = `translate(${x}px, ${y}px)`;
  if (calm.matches || fast() || far < 3) return;
  const up = Math.min(130, 30 + far * 0.24), f = [], n = 16, at = `translate(${x}px, ${y}px)`;
  for (let i = 0; i <= n; i++) { const p = i / n, e = p < 0.5 ? 2 * p * p : 1 - (-2 * p + 2) ** 2 / 2, s = 0.2 * Math.abs(1 - 2 * p) * Math.sin(Math.PI * p); f.push({ transform: `translate(${from[0] + (x - from[0]) * e}px, ${from[1] + (y - from[1]) * e - 4 * p * (1 - p) * up}px) scale(${1 - s}, ${1 + s})`, offset: p * 0.76 }); }
  f.push({ transform: `${at} scale(1.2, .8)`, offset: 0.85 }, { transform: `${at} scale(.95, 1.06)`, offset: 0.93 }, { transform: at, offset: 1 });
  const a = o.e.animate(f, { duration: ms / 0.76 }); a.id = "jump"; setTimeout(() => a.playState === "running" && Sound.land(o.i), ms * 0.98); await a.finished.catch(() => {});
}
/** Keep the words of a colleague at the edge inside the screen. */
function fit(o) { const s = $("s", o.e), w = s.offsetWidth / 2 + 8, x = o.x + mac.offsetLeft - mac.offsetWidth / 2; s.style.setProperty("--dx", `${Math.max(0, w - x) - Math.max(0, x + w - innerWidth)}px`); }
function says(i, text, ms = 1700) { if (!text || fast()) return; const s = $("s", who[i].e); s.textContent = t(text); fit(who[i]); s.classList.add("on"); clearTimeout(s.off); s.off = setTimeout(() => s.classList.remove("on"), ms); }
const mood = (i, m) => who.forEach((o, n) => (i == null || n === i) && (o.ball.className = `orb ${TINT[n]} ${m || ""}`));
/** Where each one stands in the open view. */
function place(i) {
  if (S.view === "plan") { const n = $(`.track li[data-at~="${i}"] .perch`); if (n?.offsetParent) return n; }
  if (S.view === "meet") return $$(".seats div")[i];
  return $(`.spot[data-i="${i}"]`);
}
const feet = (e) => { const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.bottom]; };
const settle = (only) => Promise.all(who.map((o) => (only == null || o.i === only) && !o.away && jump(o, ...feet(place(o.i)), S.view === "meet" ? (o.i === S.talks ? 1 : 0.62) * (small.matches ? 0.66 : 1) : size(), 460)));

// ---- One game.
let S = null;
const news = (j) => ({ j, c: { ...j.start }, view: "plan", made: new Set(), done: 0, at: [], owner: j.steps.map((s) => s[1]), steps: j.steps.map((s) => s[0]), n: 0, chat: [], cards: [], notes: [], queue: [], talks: null });
const L = (s) => t(s);
/** Draw the result everywhere it is shown. */
function draw(pop) {
  $$(".art").forEach((a) => { if (a.fixed) return; a.innerHTML = S.j.art(S.c, L); const all = !a.closest(".frame") || S.made.has("*"); $$("[data-p]", a).forEach((p) => p.classList.toggle("on", all || S.made.has(p.dataset.p) || (p.dataset.p === "btn" && S.made.has("nav")))); });
  if (pop && !calm.matches) $$(`.art [data-p="${pop}"]`).forEach((p) => p.animate([{ transform: "scale(.9)" }, { transform: "scale(1.05)", offset: 0.5 }, { transform: "none" }], { duration: 420, easing: OUT }));
}
/** The new look spreads over the whole picture from where the visitor pressed. */
async function spread(change, x, y) {
  const a = $(".frame .art"), r = a.getBoundingClientRect();
  if (calm.matches || fast() || S.view !== "stage") { change(); return draw(); }
  const old = a.firstElementChild.cloneNode(true); change(); draw(); const now = a.firstElementChild; a.prepend(old); Object.assign(now.style, { position: "absolute", inset: 0 }); Sound.whoosh();
  await now.animate([{ clipPath: `circle(0 at ${x - r.left}px ${y - r.top}px)` }, { clipPath: `circle(${Math.hypot(r.width, r.height) * 1.2}px at ${x - r.left}px ${y - r.top}px)` }], { duration: 820, easing: BOTH }).finished; old.remove(); now.style.position = "";
}
const set = (k, i) => { if (k) S.c[k] = i; S.n++; };

// ---- The Mac.
function view(v, by) {
  if (S.view === "meet" && by) return;
  S.view = v; mac.dataset.view = v; $$(".view", wind).forEach((e) => { const on = e.dataset.v === v; e.inert = !on; e.classList.toggle("on", on); });
  $$(".top nav button").forEach((b) => b.setAttribute("aria-pressed", b.dataset.v === v)); if (by) Sound.press();
  mood(); settle(); S.seen?.(v);
}
// The window has come to rest somewhere else: everybody stands on their place again.
wind.addEventListener("transitionend", (e) => { if (e.target === wind && e.propertyName !== "opacity" && S && body.dataset.at === "play" && mac.hasAttribute("data-on") && !mac.classList.contains("hero")) settle(); });
$$(".top nav button").forEach((b) => (b.onclick = () => S && view(b.dataset.v, true)));
$(".chatbtn").onclick = () => { const c = $(".wind .chat"), on = c.toggleAttribute("data-on"); c.inert = !on; Sound.press(); $(".chatbtn").classList.remove("dot"); S && settle(); if (on && !small.matches) $("input", c).focus({ preventScroll: true }); };
const total = () => S.steps.length;
function progress() {
  $(".title").textContent = t(S.j.title); $(".count").textContent = fill("{n} of {m} steps", { n: S.done, m: total() });
  const ol = $(".track");
  if (ol.childElementCount !== total()) ol.replaceChildren(...S.steps.map((s) => { const li = el("li"); li.append(el("i", "perch"), el("i", "dot"), el("span", "", t(s))); return li; }));
  [...ol.children].forEach((li, i) => { li.className = i < S.done ? "done" : S.at.includes(i) ? "now" : ""; li.dataset.at = S.at.map((x, n) => (x === i ? n : "")).join(" "); });
  ol.style.setProperty("--done", total() > 1 ? Math.min(1, S.done / (total() - 1)) : 1);
  drawNote(); drawIsland(); if (S.view === "plan") settle();
}
/** One more step is finished, and everybody takes the next thing. */
function step(n) { while (S.done < Math.min(n, total())) { S.done++; if (!fast()) Sound.paper(); } S.at = [0, 1, 2].map((p) => { for (let i = S.done; i < total(); i++) if (S.owner[i] === p) return i; return null; }); progress(); }
const crew = () => { const d = el("span", "crew"); NAMES.forEach((_, i) => d.append(face(i))); return d; };
function drawIsland(ask) {
  const p = Math.round((S.done / total()) * 100);
  island.classList.toggle("ask", !!ask); const top = el("span", "row"); top.append(ask ? face(ask.who, "stuck") : crew(), el("b", "job2", t(S.j.title)), el("em", "", ask ? t("Needs you") : `${p}%`));
  const more = el("span", "more");
  if (ask) { const w = el("span"); w.append(el("strong", "", t(ask.q)), el("small", "", fill("{who} waits for your answer", { who: NAMES[ask.who] }))); more.append(w, el("u", "", t("Answer"))); }
  else { const bars = el("span", "bars"); S.steps.forEach((_, i) => bars.append(el("i", i < S.done ? "f" : i === S.done ? "h" : ""))); const n = S.steps[S.done]; more.append(el("strong", "", t(S.j.title)), bars, el("small", "", n ? `${NAMES[S.owner[S.done]]}: ${t(n)}` : t("Every step is done"))); }
  island.replaceChildren(top, more);
}
island.onclick = () => { if (!S || S.isle) return S?.isle?.(); island.classList.toggle("open"); Sound.press(); };
function drawNote() {
  const box = el("span"), was = +note.dataset.done || 0; box.append(el("strong", "", t(S.j.title)));
  S.steps.forEach((s, i) => { const r = el("span", `l ${i < S.done ? "x" : ""} ${i >= was ? "new" : ""}`); r.append(face(S.owner[i]), el("i", "", t(s))); box.append(r); });
  S.queue.forEach((q) => box.append(el("span", "l later", `+ ${t(q)}`))); note.replaceChildren(el("b", "tally", `${S.done}/${total()}`), box); note.dataset.done = S.done;
}
note.onclick = () => { note.classList.toggle("big"); Sound.paper(); };

/** The hint at the bottom says what to do, and does it when pressed. */
function hint(text, act, els = []) { coach.firstElementChild.textContent = t(text); coach.onclick = act; coach.classList.add("on"); coach.classList.toggle("big", els.length > 0 && els.every((e) => !e.offsetParent)); $$(".pulse").forEach((e) => e.classList.remove("pulse")); els.forEach((e) => e.classList.add("pulse")); }
const calmHint = () => { coach.classList.remove("on"); $$(".pulse").forEach((e) => e.classList.remove("pulse")); };
/** Wait until the visitor has done something. arm(done) connects it and gives back what the hint button does. */
const gate = (text, els, arm, auto) => hold((end) => { const act = arm(end); hint(text, act || end, els); }, auto).then((v) => (calmHint(), v));
const until = (v, text) => (S.view === v ? Promise.resolve() : gate(text, [$(`.top [data-v=${v}]`)], (end) => { S.seen = (x) => x === v && end(); return () => view(v, true); }, () => view(v)).then(() => (S.seen = null)));

/** The big choice menu. 1 to 4 on the keyboard, or press. Gives back [index, x, y]. */
function choose(i, q, opts) {
  closeChat();
  const h = el("div", "cap2"), list = el("div", "opts"); h.append(el("span", "gap"), el("strong", "", t(q)));
  const done = (n, b, end) => { const r = b.getBoundingClientRect(); $$("button", list).forEach((x, m) => { x.disabled = true; x.classList.add(m === n ? "yes" : "no"); }); Sound.yes(); setTimeout(() => { if (glass.contains(h)) glass.replaceChildren(); }, calm.matches ? 0 : 380); who[i].away = false; delete mac.dataset.asks; settle(i); end([n, r.left + r.width / 2, r.top]); };
  return hold((end) => {
    opts.forEach((o, n) => { const b = btn("", null); b.style.setProperty("--i", n); b.append(el("b", "", n + 1), el("span", "", t(o))); b.onclick = () => done(n, b, end); list.append(b); });
    glass.className = "glass ask"; glass.replaceChildren(h, list); mac.dataset.asks = ""; Sound.ask(); who[i].away = true; h.style.animation = "none"; const r = h.firstChild.getBoundingClientRect(); h.style.animation = ""; jump(who[i], r.left + r.width / 2, r.bottom, small.matches ? 0.28 : 0.34); if (matchMedia("(hover: hover)").matches) list.firstChild.focus({ preventScroll: true });
  }, () => { glass.replaceChildren(); delete mac.dataset.asks; who[i].away = false; return [0, innerWidth / 2, innerHeight / 2]; });
}

/** Somebody talks: words on screen, voice when the computer has one. cut() stops it at once. */
let cut = null;
function talk(i, text, cap) {
  const s = t(text); S.talks = i; mood(null, ""); mood(i, "talk"); if (S.view === "meet") settle(); cap.replaceChildren(...(/[\u3400-\u9fff]/.test(s) ? [...s] : s.split(/(?<= )/)).map((w, n) => { const e = el("span", "", w); e.style.setProperty("--n", n); return e; }));
  const ms = 700 + s.length * (/[\u3400-\u9fff]/.test(s) ? 165 : 48);
  return hold((end) => { const stop = () => { cut = null; mood(i, ""); S && (S.talks = null); end(); }; cut = () => { Sound.hush(); stop(); }; if (!Sound.say(s, lang, i, stop)) setTimeout(stop, calm.matches ? 500 : ms); else setTimeout(stop, ms * 2.6); }, () => { S.talks = null; });
}

// ---- Chat, on the Mac and on the phone.
function chat(i, text, raw) { S.chat.push([i, raw ? text : t(text)]); $$(".chat .lines").forEach(drawChat); $(".chatbtn").classList.toggle("dot", i !== null && !$(".wind .chat").hasAttribute("data-on")); }
function drawChat(box) { box.replaceChildren(...S.chat.map(([i, s]) => { const m = el("div", i === null ? "me" : "msg"); if (i === null) m.append(el("p", "", s)); else { const w = el("div"); w.append(el("strong", "", NAMES[i]), el("p", "", s)); m.append(face(i), w); } return m; })); box.scrollTop = 1e6; }
$$(".field").forEach((f) => (f.onsubmit = (e) => { e.preventDefault(); const i = $("input", f), v = i.value.trim(); if (!v || !S) return; i.value = ""; Sound.press(); if (f.closest(".chat")) sent(v); else pin(v); }));
function sent(v) { const me = run; S.n++; chat(null, v, true); const i = S.chat.length % 3; setTimeout(() => me === run && (chat(i, ["Good idea. I’ll use that.", "Noted. The others have it too.", "Understood."][i]), Sound.land(i)), 1100); S.wrote?.(v); }

// ---- The board: cards you can throw around.
function card(cls, x, y, r, ...kids) {
  const c = el("div", `card ${cls}`); c.append(...kids); c.style.cssText = `left:${x}%;top:${y}%;--r:${r}deg`; $(".cards").append(c); S.cards.push(c);
  let g = null; const pos = { x: 0, y: 0 }, put = () => (c.style.translate = `${pos.x}px ${pos.y}px`);
  c.onpointerdown = (e) => { c.setPointerCapture(e.pointerId); c.style.transition = ""; $(".cards").append(c); g = { x: e.clientX - pos.x, y: e.clientY - pos.y, px: e.clientX, py: e.clientY, at: e.timeStamp, vx: 0, vy: 0 }; c.classList.add("held"); Sound.paper(); };
  c.onpointermove = (e) => { if (!g) return; const dt = Math.max(1, e.timeStamp - g.at); g.vx = g.vx * 0.6 + ((e.clientX - g.px) / dt) * 0.4; g.vy = g.vy * 0.6 + ((e.clientY - g.py) / dt) * 0.4; g.px = e.clientX; g.py = e.clientY; g.at = e.timeStamp; pos.x = e.clientX - g.x; pos.y = e.clientY - g.y; put(); c.style.setProperty("--lean", `${Math.max(-9, Math.min(9, g.vx * 7))}deg`); };
  c.onpointerup = c.onpointercancel = () => { if (!g) return; const b = $(".cards"), w = b.clientWidth, h = b.clientHeight; pos.x = Math.max(-c.offsetLeft - 10, Math.min(w - c.offsetLeft - c.offsetWidth + 10, pos.x + g.vx * 90)); pos.y = Math.max(-c.offsetTop, Math.min(h - c.offsetTop - c.offsetHeight + 10, pos.y + g.vy * 90)); c.style.transition = `translate 420ms ${OUT}`; put(); c.style.setProperty("--lean", "0deg"); c.classList.remove("held"); g = null; S?.moved?.(); };
  if (!fast()) Sound.land(S.cards.length % 3); return c;
}
function pin(text) { S.n++; S.notes.push(text); const k = S.notes.length; card("post", small.matches ? 44 : 62 - k * 3, small.matches ? 30 + k * 5 : 12 + k * 9, k % 2 ? 2 : -3, el("p", "", text)); setTimeout(() => S && says(0, "Got it. We’ll follow that."), 500); S.pinned?.(text); }

// ---- The chapters.
const CH = ["Hand over", "Work", "Meet", "Phone", "iPad", "Call", "Finish"];
function chapter(k) { chap = k; closeChat(); $(".name").dataset.ch = t(CH[k]); if (chap >= target) target = -1; $$(".rail button").forEach((b, i) => { b.toggleAttribute("aria-current", i === k); b.classList.toggle("past", i < k); if (i === k) $(".rail").scrollTo({ left: b.offsetLeft - innerWidth / 2 + b.offsetWidth / 2, behavior: calm.matches ? "auto" : "smooth" }); }); }
function rail() { $(".rail").replaceChildren(...CH.map((c, i) => { const li = el("li"), b = btn("", t(c), () => { Sound.press(); if (i > chap) { target = i; flush(); } else start(S.j, null, i); }); li.append(b); return li; })); }
/** After a jump ahead the stage is put in order once. */
const closeChat = () => { $(".wind .chat").removeAttribute("data-on"); $(".wind .chat").inert = true; };
const tidy = () => { closeChat(); glass.replaceChildren(); glass.className = "glass"; island.classList.remove("open", "ask"); S.isle = null; calmHint(); delete mac.dataset.asks; delete mac.dataset.call; who.forEach((o) => (o.away = false)); };
const device = async (d) => { body.dataset.dev = d; await wait(760); settle(); };

async function handOver(j) {
  const say = t(j.say), b = el("div", "bar"), s = el("span"); b.append(el("i", "mini"), s); glass.className = "glass"; glass.replaceChildren(b);
  if (calm.matches || fast()) s.textContent = say; else for (const ch of say) { s.textContent += ch; Sound.key(); await wait(30); }
  await wait(300);
  await hold((end) => {
    const p = el("div", "plan"), list = el("ol"), rows = () => list.replaceChildren(...S.steps.map((x, i) => {
      const li = el("li"); li.style.setProperty("--i", i); const f = btn("swap", null, () => { S.owner[i] = (S.owner[i] + 1) % 3; S.n++; f.replaceChildren(face(S.owner[i]), el("span", "", NAMES[S.owner[i]])); f.animate([{ transform: "scale(.8)" }, { transform: "none" }], { duration: 300, easing: OUT }); Sound.land(S.owner[i]); });
      f.append(face(S.owner[i]), el("span", "", NAMES[S.owner[i]])); f.setAttribute("aria-label", `${t(x)}: ${NAMES[S.owner[i]]}`); const del = btn("del", "×", () => { S.steps.splice(i, 1); S.owner.splice(i, 1); S.n++; Sound.paper(); rows(); }); del.setAttribute("aria-label", t("Remove this step")); del.disabled = S.steps.length < 4; li.append(el("span", "", t(x)), f, del); return li; }));
    rows(); const more = btn("quiet", `+ ${t(j.extra)}`, () => { S.steps.push(j.extra); S.owner.push(1); S.n++; Sound.land(1); more.remove(); rows(); }), go = btn("go", t("Start"), () => { Sound.yes(); end(); }), foot = el("div", "acts"); foot.append(more, go);
    p.append(el("h4", "", t(j.title)), list, el("small", "", t(j.guess)), foot); glass.append(p); Sound.ask(); hint("Give a step to somebody else, or press Start", () => go.click(), [go, $(".swap", list)]);
  });
  calmHint(); mac.dataset.on = ""; glass.replaceChildren(); progress(); step(0);
  if (!fast()) { const m = marble.getBoundingClientRect(); who.forEach((o) => { [o.x, o.y] = local(innerWidth / 2 + (o.i - 1) * 60, innerHeight * 0.6); o.e.style.transform = `translate(${o.x}px, ${o.y}px)`; }); Sound.whoosh(); }
  who.forEach((o) => (o.e.style.opacity = 1)); await wait(420); view("plan"); await wait(900);
}
async function work(j) {
  says(0, S.steps[S.at[0] ?? 0]); await wait(1100); await until("stage", "Open the Stage and watch them work"); await wait(420);
  const part = (p) => $(`.frame [data-p="${p}"]`);
  for (const [p, i, line] of j.make) { if (!fast()) { const r = part(p).getBoundingClientRect(); who[i].away = true; await jump(who[i], r.left + r.width * (0.3 + i * 0.2), r.top + Math.min(24, r.height * 0.3)); } S.made.add(p); draw(p); says(i, line); mood(i, "busy"); await wait(420); mood(i); }
  S.made.add("*"); draw(); who.forEach((o) => (o.away = false)); settle(); step(1); await wait(700);
  const [a, x, y] = await choose(j.ask.who, j.ask.q, j.ask.o); await spread(() => set(j.ask.k, a), x, y); says(j.ask.who, j.ask.re); chat(j.ask.who, j.ask.re); await wait(900);
  const pic = el("div", "thumb"); pic.append(el("div", "art")); card("photo", 5, 7, -2.5, pic, el("strong", "", t("How it looks now"))); draw();
  card("", small.matches ? 8 : 42, small.matches ? 54 : 8, 1.6, el("strong", "", t(j.fact[0])), el("p", "", t(j.fact[1])), el("small", "", t(j.fact[2])));
  await until("board", "They left you something on the Board"); await wait(300);
  const f = $(".view[data-v=board] .field"); $("input", f).value = t(j.hint);
  await gate("Leave a note for the team, or throw a card around", [$("button", f)], (end) => { S.pinned = end; return () => f.requestSubmit(); }, () => pin(t(j.hint))); S.pinned = null; step(2); await wait(1300);
  // The island opens by itself when somebody needs the visitor.
  drawIsland(j.isle); island.classList.add("open"); mood(j.isle.who, "stuck"); if (!fast()) Sound.ask();
  await gate("The island says somebody needs you", [], (end) => { S.isle = () => { Sound.press(); end(); }; return S.isle; }); S.isle = null; island.classList.remove("open"); mood(); drawIsland();
  const [b] = await choose(j.isle.who, j.isle.q, j.isle.o); set(j.isle.k, b); draw(); view("stage"); says(j.isle.who, j.isle.re); await wait(1300);
}
async function meet(j) {
  const go = $(".meetbtn"), cap = $(".cap"), box = $(".answers"), list = $(".view[data-v=meet] ul"); list.replaceChildren(); box.replaceChildren(); cap.replaceChildren();
  await gate("Two things are easier to talk about. Start a meeting", [go], (end) => { go.onclick = end; return () => go.click(); }); if (!fast()) Sound.dial(); view("meet"); mood(); await wait(900);
  for (const m of j.meet) {
    const said = talk(m.who, m.say, cap);
    const pick = await hold((end) => { box.replaceChildren(...m.o.map((o, i) => { const b = btn("pill", null, () => end(i)); b.append(el("b", "", i + 1), el("span", "", t(o))); return b; })); hint("Answer whenever you like. They stop talking when you do", () => end(0), []); }, () => 0);
    cut?.(); await said; calmHint(); box.replaceChildren(); set(m.k, pick); draw(); const li = el("li"); li.append(face(m.who), el("span", "", t(m.note[pick]))); list.append(li); if (!fast()) Sound.yes(); settle(); await wait(650);
  }
  if (!fast()) { cap.textContent = t("Check the notes. Then everyone goes back to work."); await gate("End the meeting", [], (end) => { const b = btn("pill go", t("Confirm, back to work"), end); box.replaceChildren(b); b.classList.add("pulse"); }); Sound.hang(); }
  box.replaceChildren(); step(3); view("stage"); await wait(900);
}
async function onPhone(j) {
  const P = j.phone; let live;
  const home = () => {
    const h = el("div", "home2"), ask = el("div", "tile"); h.append(el("h4", "", t(j.title)));
    live = el("button", "live"); live.type = "button"; const a = el("div", "art"); live.append(a, el("span", "", t("Your Mac, live"))); live.onclick = () => { Sound.press(); live.classList.toggle("zoom"); }; h.append(live);
    const row = (name, sub, act) => { const b = btn("line", null, act); b.append(el("strong", "", t(name)), el("span", "", sub)); return b; };
    h.append(row("Plan", fill("{n} of {m} steps", { n: S.done, m: total() }), () => planPage()), row("Chat", S.chat.at(-1)?.[1] || "", () => chatPage()));
    const talkb = btn("talkb", t("Hold to talk to the team")); h.append(talkb); phone.replaceChildren(h); draw(); return talkb;
  };
  const page = (title, ...kids) => { const p = el("div", "page"), b = btn("back", `‹ ${t(title)}`, () => { p.classList.add("bye"); Sound.press(); setTimeout(() => p.remove(), calm.matches ? 0 : 300); }); p.append(b, ...kids); phone.append(p); Sound.press(); return p; };
  const planPage = () => { const ol = el("ol", "steps"); S.steps.forEach((s, i) => { const li = el("li", i < S.done ? "done" : ""); li.append(el("i"), el("span", "", t(s)), face(S.owner[i])); ol.append(li); }); page("Plan", ol); };
  const chatPage = () => { const c = el("div", "chat"), f = $(".wind .chat .field").cloneNode(true); f.onsubmit = $(".wind .chat .field").onsubmit; $("input", f).placeholder = t("Message, @ for someone"); c.append(el("div", "lines"), f); page("Chat", c); drawChat($(".lines", c)); };
  if (!fast()) {
    const lock = el("div", "lock"), n = btn("push", null), w = el("span"); w.append(el("strong", "", fill("{who} asks", { who: NAMES[P.who] })), el("span", "", t(P.q))); n.append(face(P.who, "stuck"), w); lock.append(el("time", "", new Date().toLocaleTimeString(lang, { hour: "2-digit", minute: "2-digit", hourCycle: "h23" })), el("p", "", t("You are on the bus. They kept working.")), n); phone.replaceChildren(lock); await device("phone"); Sound.buzz(); navigator.vibrate?.([30, 60, 30]);
    await gate("Your phone buzzes. Open it", [n], (end) => { n.onclick = end; }); Sound.press();
  } else await device("phone");
  const pick = await hold((end) => { const s = el("div", "sheet"), o = el("div", "opts"); s.append(face(P.who, "stuck"), el("small", "", `${NAMES[P.who]}, ${t(j.title)}`), el("h4", "", t(P.q)), o); P.o.forEach((x, i) => { const b = btn(i ? "" : "first", null, () => { b.classList.add("yes"); Sound.yes(); setTimeout(() => end(i), calm.matches ? 0 : 260); }); b.append(el("b", "", i + 1), el("span", "", t(x))); o.append(b); }); phone.replaceChildren(s); hint("Decide with your thumb", () => $("button", o).click()); }, () => 0);
  calmHint(); set(P.k, pick); const talkb = home(); chat(P.who, ["Thank you! Back to work.", "All right."][pick]); await wait(900);
  const [line, k, i, back] = j.hold;
  await gate("Hold the button and talk", [talkb], (end) => {
    let at = 0, timer; const said = () => { clearTimeout(timer); end(); }, down = (e) => { e.preventDefault?.(); if (at) return; at = Date.now(); talkb.classList.add("held"); talkb.textContent = quote(line); Sound.press(); navigator.vibrate?.(20); timer = setTimeout(said, 2200); }, up = () => at && setTimeout(said, Math.max(0, 1100 - (Date.now() - at)));
    talkb.onpointerdown = down; talkb.onpointerup = talkb.onpointercancel = up; talkb.onkeydown = (e) => e.key === " " || e.key === "Enter" ? down(e) : 0; talkb.onkeyup = up; return () => { down({}); up(); };
  });
  set(k, true); draw(k === "big" ? "btn" : k === "dessert" ? "letter" : "r0"); talkb.className = "talkb answer"; const cap = el("span"); talkb.replaceChildren(face(i, "talk"), cap); if (!fast()) { await talk(i, back, cap); says(i, "Done"); chat(null, line); chat(i, back); }
  home().onclick = null; await gate("Look around, then take the iPad", [], (end) => { const b = $(".talkb"); b.onpointerdown = null; b.textContent = t("Next: the iPad"); b.onclick = () => (Sound.press(), end()); return () => b.click(); });
}
async function onPad(j) {
  const wrap = el("div", "sketch"), a = el("div", "art"), cv = el("canvas"), tools = el("div", "tools"); wrap.append(a, cv); let ink = "#e0334f", marks = [], ctx;
  const again = () => { ctx.clearRect(0, 0, cv.width, cv.height); marks.forEach(([c, pts]) => { ctx.strokeStyle = c; ctx.beginPath(); pts.forEach(([x, y, p], i) => { ctx.lineWidth = 5 + p * 5; i ? ctx.lineTo(x, y) : ctx.moveTo(x, y); }); ctx.stroke(); }); };
  pad.replaceChildren(wrap, tools); draw(); await device("pad"); phone.replaceChildren();
  if (!fast()) {
    const r = cv.getBoundingClientRect(), d = devicePixelRatio, z = r.width / cv.offsetWidth || 1; cv.width = cv.offsetWidth * d; cv.height = cv.offsetHeight * d; ctx = cv.getContext("2d"); ctx.scale(d, d); ctx.lineCap = ctx.lineJoin = "round";
    const xy = (e) => { const q = cv.getBoundingClientRect(), s = q.width / cv.offsetWidth; return [(e.clientX - q.left) / s, (e.clientY - q.top) / s, e.pressure || 0.4]; };
    let on = null; cv.onpointerdown = (e) => { cv.setPointerCapture(e.pointerId); marks.push([ink, (on = [xy(e)])]); again(); }; cv.onpointermove = (e) => { if (!on) return; (e.getCoalescedEvents?.() || [e]).forEach((q) => on.push(xy(q))); again(); if (on.length % 6 === 0) Sound.pen(); }; cv.onpointerup = cv.onpointercancel = () => { on = null; };
    ["#e0334f", "#2f74f0", "#17181d"].forEach((c, i) => { const b = btn("inkb", null, () => { ink = c; $$(".inkb", tools).forEach((x) => x.setAttribute("aria-pressed", x === b)); Sound.press(); }); b.style.setProperty("--c", c); b.setAttribute("aria-pressed", !i); b.setAttribute("aria-label", t(["Red pen", "Blue pen", "Black pen"][i])); tools.append(b); });
    const send = btn("go", t("Send to the team")); tools.append(btn("quiet", t("Undo"), () => { marks.pop(); again(); Sound.paper(); }), send);
    const names = Object.keys(j.edits);
    const hit = await gate("Circle what should be different, then send it", [send], (end) => {
      send.onclick = () => {
        if (!marks.length) { const p = $(`[data-p="${names[0]}"]`, a).getBoundingClientRect(), q = cv.getBoundingClientRect(), s = q.width / cv.offsetWidth, cx = (p.left + p.width / 2 - q.left) / s, cy = (p.top + p.height / 2 - q.top) / s, pts = Array.from({ length: 44 }, (_, i) => [cx + Math.cos(i / 6.6 - 2) * (p.width / 2 / s + 12 + i * 0.2), cy + Math.sin(i / 6.6 - 2) * (p.height / 2 / s + 10), 0.4]); let i = 0; const m = [ink, []]; marks.push(m); const tick = () => { m[1].push(...pts.slice(i, (i += 3))); again(); Sound.pen(); i < 44 ? requestAnimationFrame(tick) : setTimeout(() => end(names[0]), 350); }; return tick(); }
        const pts = marks.flatMap((m) => m[1]), q = cv.getBoundingClientRect(), s = q.width / cv.offsetWidth, xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]), mx = q.left + ((Math.min(...xs) + Math.max(...xs)) / 2) * s, my = q.top + ((Math.min(...ys) + Math.max(...ys)) / 2) * s;
        const near = names.map((n) => { const e = $(`[data-p="${n}"]`, a); if (!e) return [1e9, n]; const b = e.getBoundingClientRect(), dx = Math.max(b.left - mx, 0, mx - b.right), dy = Math.max(b.top - my, 0, my - b.bottom); return [Math.hypot(dx, dy) * 1e3 + b.width * b.height / 1e3, n]; }).sort((x, y) => x[0] - y[0])[0][1]; end(near);
      };
      return () => send.click();
    }, () => names[0]);
    Sound.whoosh(); if (!calm.matches && hit) cv.animate([{ transform: "none", opacity: 1 }, { transform: "translateY(-60%) scale(.2)", opacity: 0 }], { duration: 520, easing: BOTH, fill: "forwards" }); await wait(620);
    const [k, n, v] = j.edits[hit || names[0]]; if (v) { S.c[k] = $(`[data-p="${hit}"]`, a).dataset.n; } else cycle(S.c, k, n); S.n++; draw(hit); Sound.yes(); const who1 = el("div", "toast"); who1.append(face(0), el("span", "", t("I see what you mean. Better?"))); pad.append(who1); chat(null, "A drawing"); await wait(2000);
  }
  // A full-screen decision by touch: two versions, tap the winner.
  const now = S.c[j.pad.k] || 0, other = now ? 0 : 1, pick = await hold((end) => {
    const d = el("div", "duel"); [now, other].forEach((v, i) => { const b = btn("", null, () => { b.classList.add("win"); d.classList.add("over"); Sound.done(); setTimeout(() => end(v), calm.matches ? 100 : 720); }), x = el("div", "art"); x.fixed = true; x.innerHTML = j.art({ ...S.c, [j.pad.k]: v }, L); $$("[data-p]", x).forEach((p) => p.classList.add("on")); b.append(x, el("strong", "", i + 1)); d.append(b); });
    const h = el("div", "duelbox"); h.append(el("h4", "", t(j.pad.q)), d); pad.replaceChildren(h); Sound.ask(); hint("Tap the one you want", () => $("button", d).click());
  }, () => now);
  calmHint(); S.c[j.pad.k] = pick; S.n++; draw(); step(4); pad.replaceChildren(); await device("mac");
}
async function call(j) {
  const mic = btn("bar", null); mic.append(el("i", "mini"), el("span", "", t("Quick call"))); glass.className = "glass"; glass.replaceChildren(mic);
  await gate("Start a quick call. The line stays open", [mic], (end) => { mic.onclick = end; }); if (fast()) { glass.replaceChildren(); step(5); return; }
  Sound.dial(); mac.dataset.call = ""; settle(); const b = el("div", "bar oncall"), f = el("span", "f"), cap = el("span", "cap3"), clock = el("time", "", "0:00"), from = Date.now(); let over = false, muted = false;
  const tick = setInterval(() => { const s = Math.floor((Date.now() - from) / 1000); clock.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; }, 500);
  const m = btn("round", null, () => { muted = !muted; m.setAttribute("aria-pressed", muted); Sound.press(); }), h = btn("round red", null); m.innerHTML = `<svg viewBox="0 0 24 24"><path d="M12 3a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3ZM6 11a6 6 0 0 0 12 0M12 17v4"/></svg>`; h.innerHTML = `<svg viewBox="0 0 24 24"><path d="M4 14c4-5 12-5 16 0l-2 3-4-1v-3h-4v3l-4 1-2-3Z" fill="currentColor"/></svg>`; m.setAttribute("aria-label", t("Mute")); h.setAttribute("aria-label", t("Hang up"));
  f.append(face(0)); b.append(f, cap, clock, m, h); const says2 = el("div", "lines2"); glass.replaceChildren(b, says2); view("stage");
  const speakAs = async (i, s) => { f.replaceChildren(face(i, "talk")); await talk(i, s, cap); f.firstChild?.classList.remove("talk"); };
  quiet(speakAs(0, "I’m here. Just talk, I’ll sort it out."));
  await hold((end) => {
    let n = 0; const finish = () => { if (over) return; over = true; cut?.(); Sound.hang(); end(); }; h.onclick = finish;
    j.call.forEach(([line, k, i, back], q) => { const c = btn("say", null); c.append(el("span", "", quote(line))); c.onclick = async () => { if (muted) m.click(); cut?.(); S.n++; n++; c.disabled = true; c.classList.remove("pulse"); if (small.matches) setTimeout(() => c.remove(), 2600); c.append(el("em", "", t(["Changes it now", "Does it next", "Answers you"][q]))); Sound.yes(); cap.textContent = quote(line); await wait(520); if (q === 0) { S.c[k] = true; draw(); mood(i, "busy"); } if (q === 1) { S.queue.push(line); drawNote(); note.classList.add("ping"); setTimeout(() => note.classList.remove("ping"), 900); } await speakAs(i, back); if (n >= 2) bye.classList.add("pulse"); }; const run2 = c.onclick; c.onclick = () => quiet(run2()); says2.append(c); });
    const bye = btn("say", null, () => { cap.textContent = quote("That’s all, bye!"); setTimeout(finish, 500); }); bye.append(el("span", "", quote("That’s all, bye!")), el("em", "", t("Hangs up"))); says2.append(bye); hint("Say something. You can interrupt them at any time", () => (($(".say:not(:disabled)", says2)) || bye).click(), [$(".say", says2)]);
  });
  clearInterval(tick); delete mac.dataset.call; settle(); calmHint(); glass.replaceChildren(); mood(); const q = j.call[1]; if (S.queue.length) { await wait(500); says(q[2], "Now the other thing"); mood(q[2], "busy"); await wait(1100); S.c[q[1]] = true; S.queue = []; draw(); mood(); if (!fast()) Sound.paper(); } step(5); await wait(900);
}
async function finishUp(j) {
  step(total()); view("plan"); drawIsland(); island.classList.toggle("open", !small.matches); const box = $(".merge"), b = btn("go", t("Merge into my folder")); box.hidden = false; box.replaceChildren(crew(), el("strong", "", t("Every step is done")), el("p", "", t("Your folder is unchanged until you merge.")), b); if (!fast()) Sound.done(); who.forEach((o) => setTimeout(() => S && says(o.i, ["Ready!", "Have a look", "All checked"][o.i], 750), o.i * 900)); setTimeout(() => S?.j === j && island.classList.remove("open"), 2600);
  await gate("The last word is yours", [b], (end) => { b.onclick = end; }); S.n++; if (j.id === "mail") S.c.clean = 1; island.classList.remove("open"); view("stage"); draw(); Sound.done(); mac.classList.add("hero"); await wait(300); who.forEach((o) => { const h = feet(place(o.i)); setTimeout(() => S && jump(o, h[0], h[1] + 1, size() * 1.35, 420), o.i * 110); o.x += 9; }); await wait(1900); mac.classList.remove("hero"); end();
}

async function start(j, from, to = 0) {
  Sound.hush(); cut = null; run++; flush(); const me = run; S = news(j); chap = -1; target = to; tidy(); progressReset(); body.dataset.dev = "mac"; Sound.key(); rail();
  document.documentElement.style.setProperty("--flood", `var(--${j.c})`); const r = from?.getBoundingClientRect(), x = r ? r.left + 38 : innerWidth / 2, y = r ? r.top + r.height / 2 : innerHeight / 2, was = body.dataset.at; body.dataset.at = "play";
  if (was !== "play") { Sound.whoosh(); flood.getAnimations().forEach((a) => a.cancel()); flood.style.clipPath = "none"; if (!calm.matches) flood.animate([{ clipPath: `circle(0 at ${x}px ${y}px)` }, { clipPath: `circle(150vmax at ${x}px ${y}px)` }], { duration: 760, easing: BOTH }); }
  try { for (const [k, f] of [handOver, work, meet, onPhone, onPad, call, finishUp].entries()) { chapter(k); if (!fast() && k && k === to && me === run) { tidy(); if (S.view === "meet") view("stage"); mac.dataset.on = ""; draw(); progress(); setTimeout(() => me === run && settle(), 800); } await f(j); } } catch (e) { if (!(e instanceof Left)) throw e; }
}
function progressReset() { delete mac.dataset.on; mac.classList.remove("hero"); $(".track").replaceChildren(); $(".cards").replaceChildren(); $(".merge").hidden = true; note.className = "note"; note.dataset.done = 0; phone.replaceChildren(); pad.replaceChildren(); $(".wind .chat").removeAttribute("data-on"); $(".wind .chat").inert = true; $$(".wind .lines").forEach((e) => e.replaceChildren()); $(".chatbtn").classList.remove("dot"); $(".frame .art").innerHTML = S.j.art(S.c, L); $(".view[data-v=board] input").placeholder = t("Write a note, paste a link, or @ someone"); $(".wind .chat input").placeholder = t("Message, @ for someone"); who.forEach((o) => { o.e.style.opacity = 0; o.away = false; $("s", o.e).classList.remove("on"); }); mood(); S.view = "plan"; mac.dataset.view = "plan"; $$(".view", wind).forEach((e) => { e.classList.toggle("on", e.dataset.v === "plan"); e.inert = e.dataset.v !== "plan"; }); $$(".top nav button").forEach((b) => b.setAttribute("aria-pressed", b.dataset.v === "plan")); }
const shut = () => { flood.style.clipPath = "circle(0)"; if (!calm.matches) flood.animate([{ clipPath: "circle(150vmax at 72vw 70vh)" }, { clipPath: "circle(0 at 72vw 70vh)" }], { duration: 700, easing: BOTH }); };
function away() { run++; Sound.hush(); cut = null; target = -1; flush(); calmHint(); if (body.dataset.at === "play") shut(); }
function end() { const j = S.j, n = S.n; away(); $(".end h2").textContent = t(j.end[0]); $(".end p").textContent = `${fill("{n} decisions, all yours.", { n })} ${t(j.end[1])}`; offers(); $(".end").classList.remove("skip"); $(".end").scrollTop = 0; body.dataset.at = "end"; }
function home() { away(); if (body.dataset.at === "home") $(".home").scrollTo({ top: 0, behavior: calm.matches ? "auto" : "smooth" }); body.dataset.at = "home"; }

// ---- After Download: how to open it, then how the phone connects. Prices come with the choice, not before.
// Our own server is not open yet: it comes last and has no button. Once payment works: "Set it up", which goes to /account.
const WAYS = [["On your own Cloudflare", "One click puts it in your own account.", "$0", "to us", ["The same phone and iPad app", "Only people you allow get in", "Cloudflare’s own limits and prices apply"], "Show me how"], ["Just the Mac for now", "Add your phone later, whenever you like.", "$0", "", ["Everything you just saw on the Mac"], "I’m ready"], ["Easy, we host it", "Coming soon", "$4", "a month, once it opens", ["Your phone and iPad reach your Mac from anywhere", "Locked on your own devices. We can’t read it", "200 hours of live screen and 5 GB of files a month", "Stop any time"], "Coming soon"]];
const REPO = "https://github.com/chengmatt416/colleo";
const NEXT = { "Show me how": () => location.assign(`${REPO}#phone-and-ipad`), "I’m ready": () => seeAll() };
/** Mac: the file comes from this site. Windows and Linux: their previews are on GitHub. A phone gets the page only. */
function download() {
  const here = navigator.userAgentData?.platform || navigator.platform || "", touch = navigator.maxTouchPoints > 1;
  if (/^(win|linux x86)/i.test(here) && !touch) return location.assign(`${REPO}/releases/latest`);
  if (/^mac/i.test(here) && !touch) { const a = el("a"); a.href = "/download/Colleo.dmg"; a.download = "Colleo.dmg"; document.body.append(a); a.click(); a.remove(); }
  setup();
}
function setup() {
  away(); if (body.dataset.at === "home" || body.dataset.at === "end") Sound.done(); body.dataset.at = "setup"; const box = $(".setup"), touch = matchMedia("(pointer: coarse) and (hover: none)").matches;
  const a = el("div", "openit"), sys = el("div", "sys"), ok = btn("sysb", t("Open Anyway")), tip = el("p", "", t("Apple doesn’t know Colleo yet, so your Mac asks once. Try it here first:")); sys.append(el("strong", "", t("Privacy & Security")), el("span", "", t("“Colleo” was blocked to protect your Mac.")), ok); ok.onclick = () => { Sound.yes(); sys.classList.add("ok"); ok.textContent = t("That’s all"); };
  a.append(el("h2", "", t(touch ? "Send it to your Mac" : "Colleo is on its way")), touch ? btn("btn", t("Share the link"), () => navigator.share?.({ title: "Colleo", url: "https://colleo.ideastone.tech" }).catch(() => {})) : tip, sys);
  const q = el("div", "ways"), row = el("div", "three"), out = el("div", "price"); q.append(el("h3", "", t("Should your phone reach your Mac too?")), row, out);
  WAYS.forEach(([n, s, p, per, list, go]) => { const b = btn("way", null, () => { Sound.yes(); $$(".way", row).forEach((x) => x.setAttribute("aria-pressed", x === b)); const big = el("p", "sum"); big.append(el("strong", "", p), el("span", "", per ? t(per) : "")); const ul = el("ul"); list.forEach((x) => ul.append(el("li", "", t(x)))); const side = el("div"); side.append(big, el("small", "", t("The app itself stays free.")), NEXT[go] ? btn("btn", t(go), NEXT[go]) : el("p", "soon", t(go))); out.replaceChildren(side, ul); out.classList.remove("on"); void out.offsetWidth; out.classList.add("on"); if (small.matches) out.scrollIntoView({ behavior: calm.matches ? "auto" : "smooth", block: "nearest" }); }); b.setAttribute("aria-pressed", false); b.append(el("strong", "", t(n)), el("span", "", t(s))); row.append(b); });
  box.replaceChildren(a, q); box.scrollTop = 0;
}

function offers() { $$(".jobs").forEach((box) => box.replaceChildren(...JOBS.filter((j) => !box.classList.contains("more") || j !== S?.j).map((j) => { const b = btn("job", null, () => start(j, b)); b.style.setProperty("--c", `var(--${j.c})`); b.append(el("i", `orb ${{ sun: "amber" }[j.c] || j.c}`), el("span", "", t(j.say))); return b; }))); }
let asked;
/** Fetch one language, then draw everything again in it. A language that can't be fetched leaves the page as it is. */
async function speakIn(l) {
  asked = l;
  if (l !== "en" && !WORDS[l]) await new Promise((ok) => { const s = el("script"); s.src = `/lang/${l}.js`; s.onload = s.onerror = ok; document.head.append(s); });
  if (asked !== l) return;
  if (l !== "en" && !WORDS[l]) l = lang === l ? "en" : lang;
  lang = l; document.documentElement.lang = l; document.documentElement.dir = /^(ar|he|fa)$/.test(l) ? "rtl" : "ltr"; $(".lang").value = l; $$("[data-t]").forEach((e) => { e.dataset.en ??= e.textContent; e.textContent = t(e.dataset.en); }); mute(); offers(); window.drawDesk?.(); window.drawInside?.(); $(".close").setAttribute("aria-label", t("Go to the start page")); const at = body.dataset.at; if (at === "setup") setup(); else if (at === "play" || (at === "end" && !$(".end").classList.contains("skip"))) home();
}
function mute() { const b = $(".mute"); b.setAttribute("aria-pressed", Sound.on); $("span", b).textContent = t(Sound.on ? "Sound on" : "Sound off"); }
$(".mute").onclick = () => { Sound.on = !Sound.on; mute(); if (Sound.on) Sound.yes(); };
$(".lang").replaceChildren(...Object.entries(LANGS).map(([k, n]) => { const o = el("option", "", n); o.value = k; o.lang = k; return o; }));
$(".lang").onchange = (e) => { localStorage.setItem("colleo-lang", e.target.value); speakIn(e.target.value); }; $(".close").onclick = () => (Sound.press(), home()); $(".name").onclick = (e) => { e.preventDefault(); home(); }; $$(".get").forEach((b) => (b.onclick = download));
document.addEventListener("keydown", (e) => { if (e.target.matches("input, select") || body.dataset.at !== "play") return; if (e.key === "Escape") return home(); const b = $$(".glass.ask .opts button, .answers .pill, .sheet .opts button, .duel button").filter((x) => !x.disabled)[+e.key - 1]; if (b) { e.preventDefault(); b.click(); } });
addEventListener("resize", () => S && body.dataset.at === "play" && who.forEach((o) => { if (o.away) return; const [x, y] = local(...feet(place(o.i))); Object.assign(o, { x, y }); o.e.style.transform = `translate(${x}px, ${y}px)`; }));
addEventListener("pointermove", (e) => { if (e.pointerType !== "mouse" || body.dataset.at === "play") return; const r = marble.getBoundingClientRect(), dx = e.clientX - r.left - r.width / 2, dy = e.clientY - r.top - r.height / 2, d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 500) * r.width * 0.05; marble.style.setProperty("--ex", `${(dx / d) * k}px`); marble.style.setProperty("--ey", `${(dy / d) * k}px`); });
// The device changed its language while the page is open. A language somebody chose here stays.
addEventListener("languagechange", () => { if (!localStorage.getItem("colleo-lang") && !new URLSearchParams(location.search).get("lang") && body.dataset.at !== "play") speakIn(navigator.languages.map(known).find(Boolean) || "en"); });
speakIn(lang);
