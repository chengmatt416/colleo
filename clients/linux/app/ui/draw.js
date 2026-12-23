"use strict";
// Drawings over the screen, the companion, the plan's sticky note and the live
// preview (DrawLayer.swift, BuddyViews.swift, PlanViews.swift). The page to be
// is in the address: #draw, #companion, #note, #preview, #hands.

const PAGE = location.hash.slice(1);
const root = h("div");
document.body.append(root);

// ---- drawings

const COLORS = { red: "#ff3b30", orange: "#ff9500", yellow: "#ffcc00", green: "#34c759", mint: "#00c7be", teal: "#30b0c7", cyan: "#32ade6", blue: "#007aff", indigo: "#5856d6", purple: "#af52de", pink: "#ff2d55", brown: "#a2845e", gray: "#8e8e93", white: "#ffffff", black: "#000000" };
const GLYPHS = { "star.fill": "★", star: "☆", checkmark: "✓", "checkmark.circle.fill": "✓", xmark: "✕", "exclamationmark.triangle.fill": "⚠", "exclamationmark.triangle": "⚠", "info.circle": "ℹ", "info.circle.fill": "ℹ", lightbulb: "💡", "lightbulb.fill": "💡", "heart.fill": "♥", "flag.fill": "⚑", "questionmark.circle": "?", "arrow.right": "→", "arrow.left": "←", "arrow.up": "↑", "arrow.down": "↓", "hand.point.right.fill": "☞", "cursorarrow.click": "➤", "gearshape": "⚙", "gearshape.fill": "⚙", "magnifyingglass": "⌕", "folder.fill": "🗀", "trash.fill": "🗑" };
const canopy = () => getComputedStyle(document.documentElement).getPropertyValue("--canopy").trim();
const colorOf = (i) => COLORS[i.color] || i.color || canopy();
const born = new Map();
let layer, cards = new Map(), frame = 0;

const opacity = (i, t) => Math.min(1, t / 0.15) * (i.left === null ? 1 : Math.min(1, Math.max(0, (i.left - t + 0.8) / 0.8)));
function progress(i, t) {
  const u = Math.min(1, t / i.drawTime);
  return ["pen", "marker", "stroke"].includes(i.shape) ? u : 1 - (1 - u) ** 3;
}

function bend(i) {
  const [a, b] = [i.points[0], i.points[i.points.length - 1]], d = Math.hypot(b[0] - a[0], b[1] - a[1]);
  if (i.straight || d <= 1) return null;
  let n = [-(b[1] - a[1]) / d, (b[0] - a[0]) / d];
  if (n[1] > 0 || (n[1] === 0 && n[0] > 0)) n = [-n[0], -n[1]];
  const by = Math.min(d * 0.2, 80);
  return [(a[0] + b[0]) / 2 + n[0] * by, (a[1] + b[1]) / 2 + n[1] * by];
}

// The shape as points, so any part of it can be drawn while it grows.
function outline(i) {
  const [x, y, w, k] = i.rect, out = [];
  if (i.shape === "box") {
    const r = Math.min(8, Math.min(w, k) / 3);
    out.push([x + r, y]);
    for (const [cx, cy, from] of [[x + w - r, y + r, -90], [x + w - r, y + k - r, 0], [x + r, y + k - r, 90], [x + r, y + r, 180]]) {
      for (let a = 0; a <= 90; a += 15) out.push([cx + r * Math.cos(((from + a) * Math.PI) / 180), cy + r * Math.sin(((from + a) * Math.PI) / 180)]);
    }
    out.push([x + r, y]);
  } else if (["circle", "ellipse"].includes(i.shape)) {
    for (let a = 0; a <= 72; a++) out.push([x + w / 2 + (w / 2) * Math.cos(-Math.PI / 2 + (a * Math.PI) / 36), y + k / 2 + (k / 2) * Math.sin(-Math.PI / 2 + (a * Math.PI) / 36)]);
  } else if (i.shape === "arrow" && bend(i)) {
    const [a, b, c] = [i.points[0], i.points[1], bend(i)];
    for (let t = 0; t <= 1.0001; t += 0.04) out.push([0, 1].map((n) => (1 - t) ** 2 * a[n] + 2 * t * (1 - t) * c[n] + t * t * b[n]));
  } else if (["stroke", "pen", "marker"].includes(i.shape)) {
    const p = i.points;
    for (let j = 0; j < p.length - 1; j++) { // Catmull-Rom, as Smooth.segments
      const [p0, p1, p2, p3] = [p[Math.max(0, j - 1)], p[j], p[j + 1], p[Math.min(p.length - 1, j + 2)]];
      const c1 = [0, 1].map((n) => p1[n] + (p2[n] - p0[n]) / 6), c2 = [0, 1].map((n) => p2[n] - (p3[n] - p1[n]) / 6);
      for (let t = 0; t <= 1; t += 0.125) out.push([0, 1].map((n) => (1 - t) ** 3 * p1[n] + 3 * t * (1 - t) ** 2 * c1[n] + 3 * t * t * (1 - t) * c2[n] + t ** 3 * p2[n]));
    }
  } else out.push(...i.points);
  return out;
}

function trace(c, points, k) {
  let total = 0;
  const parts = points.slice(1).map((p, n) => { const d = Math.hypot(p[0] - points[n][0], p[1] - points[n][1]); total += d; return d; });
  let left = total * k;
  c.beginPath();
  c.moveTo(...points[0]);
  for (let n = 0; n < parts.length && left > 0; n++) {
    const f = Math.min(1, parts[n] ? left / parts[n] : 1);
    c.lineTo(...[0, 1].map((a) => points[n][a] + (points[n + 1][a] - points[n][a]) * f));
    left -= parts[n];
  }
}

function pill(c, i, text, x, y) {
  const glyph = GLYPHS[i.icon] || "", color = colorOf(i);
  c.font = "600 12.5px Ubuntu, system-ui, 'Noto Sans CJK TC', sans-serif";
  const label = (glyph ? glyph + " " : "") + text;
  const w = Math.min(420, c.measureText(label).width) + 38, height = 24;
  const left = Math.max(4, Math.min(innerWidth - w - 4, x - w / 2)), top = Math.max(4, Math.min(innerHeight - height - 4, y));
  c.save();
  Object.assign(c, { shadowColor: "rgba(0,0,0,.25)", shadowBlur: 8, shadowOffsetY: 2, fillStyle: color });
  c.beginPath(); c.roundRect(left, top, w, height, height / 2); c.fill();
  c.restore();
  Object.assign(c, { strokeStyle: "rgba(255,255,255,.85)", lineWidth: 1 });
  c.stroke();
  brand(c, left + 15, top + height / 2, "#fff", color);
  Object.assign(c, { font: "600 12.5px Ubuntu, system-ui, 'Noto Sans CJK TC', sans-serif", fillStyle: "#fff", textAlign: "left", textBaseline: "middle" });
  c.fillText(label, left + 28, top + height / 2 + 0.5, 420);
}

// Colleo's own mark: a drawing never passes for the app under it.
function brand(c, x, y, disc, ink) {
  c.fillStyle = disc;
  c.beginPath(); c.arc(x, y, 7, 0, 7); c.fill();
  Object.assign(c, { font: "800 9.5px Ubuntu, system-ui, sans-serif", fillStyle: ink, textAlign: "center", textBaseline: "middle" });
  c.fillText("F", x, y + 0.5);
}

function one(c, i, t) {
  const color = colorOf(i), k = progress(i, t), alpha = opacity(i, t);
  c.globalAlpha = alpha;
  if (i.shape === "step") {
    const s = k < 0.7 ? 0.6 + (0.48 * k) / 0.7 : 1.08 - (0.08 * (k - 0.7)) / 0.3, [x, y] = i.anchor;
    c.save();
    Object.assign(c, { shadowColor: "rgba(0,0,0,.3)", shadowBlur: 8, shadowOffsetY: 2, fillStyle: color });
    c.beginPath(); c.arc(x, y, 13 * s, 0, 7); c.fill();
    c.restore();
    Object.assign(c, { strokeStyle: "#fff", lineWidth: 2 });
    c.stroke();
    Object.assign(c, { font: `700 ${13 * s}px Ubuntu, system-ui, sans-serif`, fillStyle: "#fff", textAlign: "center", textBaseline: "middle" });
    c.fillText(String(i.step || 1), x, y + 0.5);
    if (i.text && k > 0.5) pill(c, i, i.text, x, y + 19);
    return;
  }
  if (i.shape === "label") return pill(c, i, i.text, ...i.anchor);
  if (i.shape === "text") {
    brand(c, i.anchor[0] + 7, i.anchor[1], color, "#fff");
    c.save();
    Object.assign(c, { font: "600 15px Ubuntu, system-ui, 'Noto Sans CJK TC', sans-serif", fillStyle: color, textAlign: "left", textBaseline: "middle", shadowColor: "rgba(0,0,0,.55)", shadowBlur: 4 });
    c.fillText(i.text, i.anchor[0] + 18, i.anchor[1]);
    c.restore();
    return;
  }
  const w = i.width || { marker: 16, arrow: 3.5, stroke: 3.5, pen: 3.5 }[i.shape] || 3, points = outline(i);
  Object.assign(c, { lineCap: "round", lineJoin: "round" });
  if (i.shape === "marker") {
    trace(c, points, k);
    Object.assign(c, { globalAlpha: alpha * 0.38, strokeStyle: color, lineWidth: w });
    c.stroke();
    return;
  }
  c.save();
  Object.assign(c, { shadowColor: color, shadowBlur: 10, strokeStyle: color, lineWidth: w, globalAlpha: alpha * 0.55 });
  trace(c, points, k); c.stroke();
  c.restore();
  Object.assign(c, { strokeStyle: "rgba(0,0,0,.28)", lineWidth: w + 2.5 });
  trace(c, points, k); c.stroke();
  Object.assign(c, { strokeStyle: color, lineWidth: w });
  c.stroke();
  if (i.shape === "box" && k >= 1) { c.globalAlpha = alpha * 0.08; c.fillStyle = color; c.fill(); c.globalAlpha = alpha; }
  if (i.shape === "arrow" && k > 0.8) {
    const from = bend(i) || i.points[0], b = i.points[1], a = Math.atan2(b[1] - from[1], b[0] - from[0]), size = 11 + w * 1.6;
    c.globalAlpha = alpha * Math.min(1, (k - 0.8) / 0.2);
    c.beginPath(); c.moveTo(...b);
    for (const by of [-Math.PI / 7, Math.PI / 7]) c.lineTo(b[0] - Math.cos(a + by) * size, b[1] - Math.sin(a + by) * size);
    c.closePath();
    Object.assign(c, { strokeStyle: "rgba(0,0,0,.28)", lineWidth: 2.5, fillStyle: color });
    c.stroke(); c.fill();
  }
  if (i.text && k > 0.6) {
    c.globalAlpha = alpha * Math.min(1, (k - 0.6) / 0.4);
    const down = i.points.length && i.points[0][1] > i.points[i.points.length - 1][1];
    const [x, y] = i.points.length ? [i.points[0][0], i.points[0][1] + (down ? 8 : -32)] : [i.rect[0] + i.rect[2] / 2, i.rect[1] + i.rect[3] + 6];
    pill(c, i, i.text, x, y + 30 > innerHeight && i.rect ? i.rect[1] - 30 : y);
  }
}

// A note or the answer: beside its target, never over it, never off the screen.
function callout(i) {
  const answer = i.shape === "answer";
  const e = h("div.sheet.glass.solid-edge" + (answer ? ".answer" : ""), { "data-hit": answer || null },
    h("header", h("i.mark", { style: { background: colorOf(i) } }, "F"), h("span", answer ? "Colleo" : ""),
      answer ? [h("button.mini", { onclick: () => post("copy", { text: i.text }) }, T("Copy")), h("button.mini", { title: T("Dismiss"), onclick: () => post("drop", { id: i.id }) }, "✕")] : null),
    h("div.body", answer ? markdown(i.text) : i.text.split("\n").map((l) => h("div", l))));
  root.append(e);
  const [w, height] = [e.offsetWidth, e.offsetHeight], r = i.anchor ? (i.onElement ? i.rect : [...i.anchor, 0, 0]) : null;
  let x = innerWidth - w - 40, y = 90;
  if (r) {
    x = r[0] + r[2] + 14 + w < innerWidth ? r[0] + r[2] + 14 : r[0] - w - 14;
    y = r[1];
    if (x < 8) { x = Math.max(8, Math.min(innerWidth - w - 8, r[0])); y = r[1] + r[3] + 14 + height < innerHeight ? r[1] + r[3] + 14 : r[1] - height - 14; }
  }
  e.style.left = `${x}px`;
  e.style.top = `${Math.max(8, Math.min(innerHeight - height - 8, y))}px`;
  return e;
}

function paint() {
  frame = 0;
  const d = devicePixelRatio, c = layer.getContext("2d"), now = performance.now() / 1000;
  if (layer.width !== innerWidth * d || layer.height !== innerHeight * d) { layer.width = innerWidth * d; layer.height = innerHeight * d; }
  c.setTransform(d, 0, 0, d, 0, 0);
  c.clearRect(0, 0, innerWidth, innerHeight);
  let moving = false;
  for (const i of S.items) {
    const t = now - born.get(i.id);
    moving = moving || t < i.drawTime + 0.2 || i.left !== null;
    if (cards.has(i.id)) cards.get(i.id).style.opacity = opacity(i, t);
    else one(c, i, t);
  }
  if (moving) frame = requestAnimationFrame(paint);
}

const PAGES = {
  draw(s) {
    if (!layer) { root.className = "board"; layer = h("canvas"); layer.style.cssText = "width:100%;height:100%"; root.append(layer); watchRects(root); }
    const now = performance.now() / 1000, ids = new Set(s.items.map((i) => i.id));
    for (const i of s.items) {
      if (!born.has(i.id)) born.set(i.id, now);
      if (["card", "answer"].includes(i.shape) && !cards.has(i.id)) cards.set(i.id, callout(i));
    }
    for (const [id, e] of cards) if (!ids.has(id)) { e.remove(); cards.delete(id); }
    for (const id of born.keys()) if (!ids.has(id)) born.delete(id);
    if (!frame) frame = requestAnimationFrame(paint);
    rects();
  },

  companion(s) {
    const state = s.orb, hold = ["waiting", "paused"].includes(state);
    const [a, b] = hold ? ["var(--hold)", "var(--hold-deep)"] : state === "error" ? ["var(--cutaway)", "var(--cutaway)"] : ["var(--canopy-hi)", "var(--canopy-deep)"];
    const drop = h("div.drop" + (hold ? ".hold" : state === "error" ? ".error" : ""));
    // A circle with a tangent point at (3, 3), which is where it points.
    drop.innerHTML = `<svg viewBox="0 0 28 28" width="28" height="28"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop class="a" offset="0"/><stop class="b" offset="1"/></linearGradient></defs><path d="M3 3L18.43 7.34A9 9 0 1 1 7.34 18.43Z" fill="url(#g)" stroke="rgba(255,255,255,.95)" stroke-width="1.6"/><ellipse cx="12.5" cy="12.5" rx="4.5" ry="3" transform="rotate(-45 12.5 12.5)" fill="rgba(255,255,255,.35)" stroke="none"/></svg>`;
    drop.style.setProperty("--a", a);
    drop.style.setProperty("--b", b);
    if (state === "listening") drop.append(h("span.pulse"));
    if (hold || state === "done" || state === "error") {
      const m = h("span", { style: { position: "absolute", left: "11px", top: "9.5px", color: "#fff", font: "800 9.5px Ubuntu, system-ui" } }, hold ? "❚❚" : state === "done" ? "✓" : "!");
      drop.append(m);
    }
    const dot = hold ? "var(--hold)" : state === "error" ? "var(--cutaway)" : state === "done" ? "var(--landed)" : "var(--canopy)";
    const label = s.pointing || (s.orb === "idle" ? "" : s.doing);
    root.classList.toggle("flip", !!s.flip);
    root.replaceChildren(drop, label ? h("div.namepill.glass", h("span.state", { style: { background: dot } }), h("span", { style: { overflow: "hidden", "text-overflow": "ellipsis" } }, label)) : "");
  },

  note(s) {
    if (s.project) return projectNote(s);
    const p = s.plan;
    if (!p) return root.replaceChildren();
    const counted = p.steps.filter((x) => x.status !== "skipped");
    const status = s.run.paused ? T("Paused") : { fixing: T("Finding another way"), waiting: T("Waiting for you"), done: T("All done"), stopped: T("Stopped") }[p.state] || T("{0} of {1}", counted.filter((x) => x.status === "done").length, counted.length);
    let from = 0;
    if (p.steps.length > 8) {
      const at = [p.steps.findIndex((x) => x.status === "active"), p.steps.findIndex((x) => x.status === "pending"), p.steps.length].find((n) => n >= 0);
      from = Math.min(Math.max(0, at - 2), p.steps.length - 8);
    }
    const shown = p.steps.slice(from, from + 8), after = p.steps.length - from - shown.length;
    const boxed = "M10 16Q48 7 86 12Q93 50 88 90Q50 97 8 92Q5 52 12 10";
    const pen = { done: "M24 48Q38 60 46 76Q66 22 110 -10", failed: "M26 28Q54 48 74 76M74 26Q46 54 24 76", skipped: "M26 54Q50 47 74 50", active: "M24 52Q50 47 74 51M54 31Q68 40 75 51Q67 62 53 72" };
    root.replaceChildren(h("div.note", { "data-hit": true, title: p.title, "aria-label": T("Plan progress: {0}, {1}", p.title, status) }, h("header", h("span", p.title), h("small", status)),
      from ? h("small", T("{0} earlier", from)) : null,
      shown.map((x) => h("div", h("div.item." + x.status, svg("0 0 100 100", 12, 12, [boxed, ...(pen[x.status] ? [pen[x.status]] : [])], 11), h("span" + (["done", "failed", "skipped"].includes(x.status) ? ".gone" : x.status === "active" ? ".active" : ""), x.title), ["fix", "added"].includes(x.origin) ? h("small", `(${T(x.origin)})`) : null),
        x.status === "active" ? (x.details || []).slice(0, 6).map((d) => h("div.sub", (d.done ? "✓ " : "– ") + d.text)) : null)),
      after > 0 ? h("small", T("{0} more", after)) : null, p.note ? h("div.sub", p.note) : null));
    rects();
  },

  // A phone has the mouse and keyboard, with a way to end it (HandsPill.swift).
  hands(s) {
    root.replaceChildren(h("div.hands.glass", { "data-hit": true, role: "status", onmousedown: (e) => { if (e.button === 0 && !e.target.closest("button")) post("drag"); } },
      s.name === "iPad" ? svg("0 0 24 24", 17, 17, "M5 3h14a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1ZM10 18h4") : icon.device(),
      h("span", T("{0} controls this Mac", s.name)), h("button.btn", { onclick: () => post("hands_stop") }, T("Stop"))));
    rects();
  },

  preview(s) {
    if (!surface) root.append((surface = new Surface(s.who ? desk : own, { who: s.who, drag: () => post("drag") })).el);
    surface.show(s);
    rects();
  },
};
// The project the team works on (ProjectNoteView).
function projectNote({ project: p, others, people }) {
  const rows = 7, of = (id) => people.find((x) => x.id === id) || {}, name = (id) => of(id).name || "Colleo";
  const at = p.steps.findIndex((x) => x.status !== "done");
  const from = p.steps.length > rows ? Math.min(Math.max(0, (at < 0 ? p.steps.length : at) - 1), p.steps.length - rows) : 0;
  const after = p.steps.length - from - rows, done = p.steps.filter((x) => x.status === "done").length;
  root.replaceChildren(h("div.note.wide", { "data-hit": true }, h("header", h("span", p.title), h("small", p.state === "paused" ? T("Paused") : p.state === "ready" ? T("All done") : T("{0} of {1}", done, p.steps.length))),
    from ? h("small.sub", T("{0} done before", from)) : null,
    p.steps.slice(from, from + rows).map((x) => h("div", h("div.item", orb(of(x.who).color, 17, "calm", { still: true }), h("span" + (x.status === "done" ? ".gone" : x.status === "working" ? ".active" : ""), x.title)),
      x.status === "working" ? (x.details || []).slice(0, 6).map((d) => h("div.sub", d.done ? "✓ " : "– ", h("span" + (d.done ? ".gone" : ""), d.text))) : null)),
    after > 0 ? h("small.sub", T("{0} more", after)) : null,
    p.asks.slice(0, 2).map((a) => h("div.urgent", T("{0} asks: {1}", name(a.who), a.prompt))),
    others.map((o) => h("div.other", h("span", o.title), h("small" + (o.asks.length ? ".urgent" : ""), o.asks.length ? T("needs you") : `${Math.round(o.progress * 100)}%`))),
    p.state === "ready" ? h("div.urgent", T("Your turn: look, then merge")) : null));
  rects();
}
let surface;
const own = (what, more) => ({ size: () => post("preview_size"), take: () => post("preview_take"), hide: () => post("preview_hide"), steer: () => post("preview_nudge", more), nudge: () => post("ask", more), pause: () => post("pause"), resume: () => post("resume") })[what]();
const desk = (what, more) => ({ size: () => post("desk_size"), steer: () => post("preview_nudge", more), nudge: () => post("team", { action: "say", text: more.text, to: [S.who] }) }[what] || (() => post("desk", { who: S.who, what: what === "resume" ? "pause" : what })))();
if (["note", "preview", "hands"].includes(PAGE)) watchRects(root);
render = (s) => PAGES[PAGE](s);
