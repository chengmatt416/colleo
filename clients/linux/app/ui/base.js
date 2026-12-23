"use strict";
// What every page shares: the bridge to the app, words, small builders, icons.

const post = (a, more) => webkit.messageHandlers.colleo.postMessage(JSON.stringify({ a, ...more }));
let table = {};
let here = [];

// The person's language. The code says it in English; `{0}` takes the parts.
function T(text, ...parts) {
  let out = table[text];
  if (out === undefined) out = here.reduce((t, [mac, own]) => t.replaceAll(mac, own), text);
  return out.replace(/\{(\d)\}/g, (all, i) => (i < parts.length ? parts[i] : all));
}

// h("div.card.on", {onclick}, child, "text"): text is text, never markup.
function h(what, props, ...kids) {
  const [tag, ...classes] = what.split(".");
  const e = document.createElement(tag || "div");
  if (classes.length) e.className = classes.join(" ");
  if (props && (props.nodeType || typeof props !== "object" || Array.isArray(props))) { kids.unshift(props); props = null; }
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on")) { e[k] = v; (e._on ||= []).push(k); }
    else if (k === "style") for (const [n, s] of Object.entries(v)) e.style.setProperty(n, s);
    else if (k in e && k !== "list" && typeof v !== "string") e[k] = v;
    else if (k === "value") { e.value = v; e._value = v; }
    else e.setAttribute(k, v === true ? "" : v);
  }
  e.append(...kids.flat(9).filter((k) => k !== null && k !== undefined && k !== false && k !== true));
  return e;
}

const NS = "http://www.w3.org/2000/svg";
function svg(box, w, height, shapes, width = 1.8, cls = "") {
  const e = document.createElementNS(NS, "svg");
  e.setAttribute("viewBox", box);
  e.setAttribute("width", w);
  e.setAttribute("height", height);
  e.setAttribute("stroke-width", width);
  e.setAttribute("aria-hidden", "true");
  if (cls) e.setAttribute("class", cls);
  for (const s of [shapes].flat()) {
    const p = document.createElementNS(NS, "path");
    p.setAttribute("d", s);
    e.append(p);
  }
  return e;
}

// The bar's own icons, point for point (SpotlightMenu.swift).
const DIGITS = {
  1: ["421.4 21 14 18", "M425 24.7L428.6 21.5L428.6 38.5M424.4 38.5L432.4 38.5"],
  2: ["485.1 21 14 18", "M487.2 25.1C487.2 22.6 489.4 21.5 492 21.5C494.8 21.5 496.9 23.2 496.9 25.7C496.9 28.4 494.5 30.6 487.2 38.5L497 38.5"],
  3: ["549.1 21 14 18", "M551.4 24.6C551.8 22.5 553.7 21.5 556.1 21.5C558.8 21.5 560.7 23.1 560.7 25.5C560.7 27.9 558.9 29.7 555.2 29.7C559.1 29.7 561.1 31.6 561.1 34.3C561.1 37 558.9 38.5 556 38.5C553.3 38.5 551.4 37.2 551.1 35.2"],
  4: ["613.1 21 14 18", "M622.6 38.5L622.6 21.5L614.8 33L625.4 33"],
};
const icon = {
  cursor: (s = 22) => svg("21 17.9 19.2 21", s, s, "M24.5 19L24.5 35.5L28.6 31.8L31.4 37.8L34 36.6L31.3 30.7L36.7 30.3Z", 1.55),
  mic: (s = 22) => svg("20.8 18 19.4 21", s, s, ["M26.9 23.1a3.6 3.6 0 0 1 7.2 0v4.4a3.6 3.6 0 0 1-7.2 0Z", "M23.9 27.3C23.9 31.5 26.9 34.1 30.5 34.1C34.1 34.1 37.1 31.5 37.1 27.3M30.5 34.1L30.5 37.5M26.9 37.5L34.1 37.5"], 1.55),
  cancel: (s = 20) => svg("0 0 20 20", s, s, "M1.2 1.2L18.8 18.8M18.8 1.2L1.2 18.8", 2),
  confirm: (s = 20) => svg("611 21.7 18.4 16.8", s, s, "M611.8 30.6L617.3 36.2L628.6 24", 1.9),
  digit: (n) => svg(DIGITS[n][0], 15, 19, DIGITS[n][1], 1.9),
  phone: () => svg("0 0 24 24", 15, 15, "M6.6 10.8a15 15 0 0 0 6.6 6.6l2.2-2.2a1 1 0 0 1 1-.25 11.4 11.4 0 0 0 3.6.6 1 1 0 0 1 1 1V20a1 1 0 0 1-1 1A17 17 0 0 1 3 4a1 1 0 0 1 1-1h3.5a1 1 0 0 1 1 1c0 1.25.2 2.45.57 3.57a1 1 0 0 1-.25 1Z", 1, "fill"),
  plan: () => svg("0 0 24 24", 15, 15, "M9 4H6a1 1 0 0 0-1 1v15a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V5a1 1 0 0 0-1-1h-3M9 3h6v3H9ZM9 11h6M9 15h6", 2),
  hand: () => svg("0 0 24 24", 15, 15, "M4 3l6.5 16 2.3-6.7L19.5 10ZM13 13l6 6", 2),
  mute: (on) => svg("0 0 24 24", 15, 15, ["M9 6a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0ZM5 11a7 7 0 0 0 14 0M12 18v3", ...(on ? ["M4 4L20 20"] : [])], 2),
  general: () => svg("0 0 24 24", 16, 16, "M4 7h9M17 7h3M4 17h3M11 17h9M15 4.5v5M9 14.5v5"),
  model: () => svg("0 0 24 24", 16, 16, "M12 3l2 6 6 2-6 2-2 6-2-6-6-2 6-2ZM19 3v4M17 5h4"),
  shield: () => svg("0 0 24 24", 16, 16, "M12 3l7 3v5c0 5-3 8-7 10-4-2-7-5-7-10V6Z"),
  team: () => svg("0 0 24 24", 16, 16, "M9 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7ZM2.5 20c0-4 3-6 6.5-6s6.5 2 6.5 6M16 4.5a3.5 3.5 0 0 1 0 6.5M18 14.5c2.3.7 3.5 2.7 3.5 5.5"),
  device: () => svg("0 0 24 24", 16, 16, "M8 3h9a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H8a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1ZM11 18h3"),
  memory: () => svg("0 0 24 24", 16, 16, "M12 5a3 3 0 0 0-6 1 3 3 0 0 0-2 5 3 3 0 0 0 2 5 3 3 0 0 0 6 2ZM12 5a3 3 0 0 1 6 1 3 3 0 0 1 2 5 3 3 0 0 1-2 5 3 3 0 0 1-6 2"),
  screens: () => svg("0 0 24 24", 16, 16, "M3 5h13v9H3ZM7 18h5M9.5 14v4M18 9h3v8h-7"),
  keys: () => svg("0 0 24 24", 16, 16, "M9 9h6v6H9ZM9 9H7a2.5 2.5 0 1 1 2.5-2.5V9ZM15 9V6.5A2.5 2.5 0 1 1 17.5 9H15ZM15 15h2.5a2.5 2.5 0 1 1-2.5 2.5V15ZM9 15v2.5A2.5 2.5 0 1 1 6.5 15H9Z"),
  chevron: () => svg("0 0 24 24", 13, 13, "M9 6l6 6-6 6", 2.5),
  again: () => svg("0 0 24 24", 13, 13, "M5 5v5h5M5.5 10A7.5 7.5 0 1 1 5 14", 2.2),
};

function ring(fraction, color, width = 1.8) {
  const r = 27 - width / 2;
  const e = svg("0 0 54 54", 54, 54, `M27 ${27 - r}a${r} ${r} 0 1 1 0 ${2 * r}a${r} ${r} 0 1 1 0 ${-2 * r}`, width, "ring");
  e.style.color = color;
  e.firstChild.setAttribute("pathLength", "1");
  e.firstChild.style.strokeDasharray = `${fraction} 2`;
  return e;
}

// The written answer: headings, lists, code, rules. Links stay plain text.
function markdown(text) {
  const box = h("div.md");
  const inline = (s) => s.split(/(\*\*[^*]+\*\*|`[^`]+`)/).map((p) => (
    /^\*\*.+\*\*$/.test(p) ? h("b", p.slice(2, -2)) : /^`.+`$/.test(p) ? h("code", p.slice(1, -1)) : p.replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")));
  const lines = text.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const s = lines[i];
    let m;
    if (/^\s*```/.test(s)) {
      const code = [];
      while (++i < lines.length && !/^\s*```/.test(lines[i])) code.push(lines[i]);
      box.append(h("pre", code.join("\n")));
    } else if ((m = /^(#{1,6})\s+(.*)/.exec(s))) box.append(h(m[1].length < 2 ? "h3" : "h4", inline(m[2])));
    else if (/^\s*(---+|\*\*\*+)\s*$/.test(s)) box.append(h("hr"));
    else if ((m = /^\s*([-*•]|\d+[.)])\s+(.*)/.exec(s))) {
      const kind = /\d/.test(m[1]) ? "ol" : "ul";
      let list = box.lastChild;
      if (!list || list.localName !== kind) box.append((list = h(kind)));
      list.append(h("li", inline(m[2])));
    } else if (s.trim()) box.append(h("p", inline(s)));
  }
  return box;
}

const since = (s) => (s < 60 ? `${Math.floor(s)}s` : `${Math.floor(s / 60)}m ${String(Math.floor(s % 60)).padStart(2, "0")}s`);

// The parts of a floating window that are really there: the rest lets clicks through.
let lastRects = "";
function rects() {
  const all = [...document.querySelectorAll("[data-hit]")].filter((e) => e.offsetParent !== null).map((e) => {
    const r = e.getBoundingClientRect();
    return [Math.floor(r.left), Math.floor(r.top), Math.ceil(r.width), Math.ceil(r.height), parseInt(getComputedStyle(e).borderTopLeftRadius, 10) || 0];
  });
  const now = JSON.stringify(all);
  if (now !== lastRects) post("rects", { rects: all });
  lastRects = now;
}
function watchRects(element) {
  new ResizeObserver(rects).observe(element);
  new MutationObserver(() => requestAnimationFrame(rects)).observe(element, { childList: true, subtree: true, attributes: true });
  document.addEventListener("animationend", rects);
  document.addEventListener("transitionend", rects);
}

let S = null; // the last state the app sent
let render = () => {};
window.words = (w) => { table = w.table; here = w.here; document.documentElement.lang = w.code; document.documentElement.dir = w.rtl ? "rtl" : "ltr"; if (S) render(S, true); };
window.show = (state) => { S = state; render(state); };
let mic = 0;
window.level = (v) => { mic = v; document.documentElement.style.setProperty("--mic", v.toFixed(2)); };
window.onload = () => post("loaded");
// The app menu's keys on the Mac.
document.addEventListener("keydown", (e) => {
  const does = e.ctrlKey && !e.altKey && !e.shiftKey && { n: "new_window", q: "quit" }[e.key];
  if (does) { e.preventDefault(); post(does); }
});
document.addEventListener("contextmenu", (e) => { if (e.target.localName !== "input") e.preventDefault(); });
