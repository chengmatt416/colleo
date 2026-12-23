// Turns the page into an open book when there is room for one. Without this file, or on a phone, it is a stack of sheets.
const $ = (s, e = document) => e.querySelector(s), body = document.body, cover = $(".cover"), pages = $(".pages"), text = $(".text"), out = $(".turn output"), [back, next] = document.querySelectorAll(".turn button");
const room = matchMedia("(min-width: 1000px) and (min-height: 620px)"), calm = matchMedia("(prefers-reduced-motion: reduce)");
let at = 0, spreads = 1, wide = 0, moving = null, turned = 0;

const place = () => { text.style.transform = at ? `translateX(${-at * wide}px)` : ""; };
const spreadOf = (e) => Math.max(0, Math.min(spreads - 1, Math.floor((e.getBoundingClientRect().left - pages.getBoundingClientRect().left + 2) / wide) + at));
function numbers() {
  $(".no.l", pages).textContent = at ? at * 2 + 1 : ""; $(".no.r", pages).textContent = at * 2 + 2;
  out.textContent = `${at * 2 + 1}–${at * 2 + 2} / ${spreads * 2}`; back.disabled = !at; next.disabled = at === spreads - 1;
}
function lay() {
  moving?.(); const part = at / spreads; body.classList.toggle("paged", room.matches);
  if (!room.matches) { text.style.transform = ""; return; }
  text.style.transform = ""; wide = pages.clientWidth; const m = text.offsetLeft;
  spreads = Math.ceil(Math.round((text.scrollWidth + 2 * m) / (wide / 2)) / 2);
  at = 0; document.querySelectorAll(".toc a").forEach((a) => { const h = $(a.hash), r = h.getBoundingClientRect(); $("b", a).textContent = Math.floor((r.left - pages.getBoundingClientRect().left + 2) / (wide / 2)) + 1; });
  at = Math.min(spreads - 1, Math.round(part * spreads)); place(); numbers();
}
/** A picture of one page, for the leaf that turns. */
function half(n, right, cls = "") {
  const h = document.createElement("div"), t = text.cloneNode(true), no = document.createElement("span");
  h.className = `half ${right ? "right" : "left"} ${cls}`; h.style.setProperty("--w", `${text.offsetWidth}px`); h.style.setProperty("--m", getComputedStyle(pages).getPropertyValue("--m"));
  t.querySelectorAll("[id]").forEach((e) => e.removeAttribute("id")); t.style.transform = `translateX(${-n * wide - (right ? wide / 2 : 0)}px)`;
  no.className = `no ${right ? "r" : "l"}`; no.textContent = n || right ? n * 2 + (right ? 2 : 1) : ""; h.append(t, no); return h;
}
const sheet = (cls, ...kids) => { const e = document.createElement("div"); e.className = cls; e.inert = true; e.append(...kids); cover.append(e); return e; };
function turn(to) {
  if (!room.matches || to === at || to < 0 || to >= spreads) return;
  moving?.(); const from = at, on = to > from; turned = performance.now();
  if (calm.matches) { at = to; place(); numbers(); return; }
  const hold = sheet(`hold ${on ? "at-left" : "at-right"}`, half(from, !on)), leaf = sheet(`leaf ${on ? "at-right" : "at-left"}`, half(from, on), half(to, !on, "back"));
  at = to; place(); numbers();
  const a = leaf.animate([{ transform: "rotateY(0)" }, { transform: `rotateY(${on ? -180 : 180}deg)` }], { duration: 640, easing: "cubic-bezier(.45, .05, .25, 1)", fill: "forwards" });
  const end = () => { moving = null; a.cancel(); hold.remove(); leaf.remove(); }; moving = end; a.onfinish = () => moving === end && end();
}
/** The first time in a visit, the closed book opens. */
function open() {
  try { if (sessionStorage.getItem("book")) return; sessionStorage.setItem("book", 1); } catch { return; }
  if (calm.matches || !room.matches || at) return;
  const f = document.createElement("div"), s = document.createElement("strong"), i = new Image(); f.className = "front"; s.textContent = $("h1").textContent; i.src = "/img/marble.svg"; i.alt = ""; f.append(s, i);
  const leaf = sheet("leaf at-right", f, half(0, false, "back")), o = { duration: 1150, delay: 260, easing: "cubic-bezier(.6, 0, .2, 1)", fill: "both" }, gone = [$(".board"), pages].map((e) => e.animate([{ clipPath: "inset(-20px -20px -20px 50%)" }, { clipPath: "inset(-20px -20px -20px 50%)", offset: 0.98 }, { clipPath: "inset(-20px)" }], { ...o, easing: "linear" }));
  const all = [leaf.animate([{ transform: "rotateY(0)" }, { transform: "rotateY(-180deg)" }], o), cover.animate([{ transform: "translateX(-25%)" }, { transform: "none" }], o), ...gone];
  const end = () => { moving = null; all.forEach((a) => a.cancel()); leaf.remove(); }; moving = end; all[0].onfinish = () => moving === end && end();
}
back.onclick = () => turn(at - 1); next.onclick = () => turn(at + 1);
document.addEventListener("keydown", (e) => { if (e.metaKey || e.ctrlKey || e.altKey) return; const d = { ArrowRight: 1, PageDown: 1, ArrowDown: 1, ArrowLeft: -1, PageUp: -1, ArrowUp: -1 }[e.key] || (e.key === " " && !e.target.closest("button, a") ? (e.shiftKey ? -1 : 1) : 0); if (d && room.matches) { e.preventDefault(); turn(at + d); } });
let push = 0, last = 0;
addEventListener("wheel", (e) => { if (!room.matches || e.ctrlKey) return; const now = performance.now(), d = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY; if (now - last > 160) push = 0; last = now; if (now - turned < 700) return; push += d; if (Math.abs(push) > 60) { turn(at + Math.sign(push)); push = 0; } }, { passive: true });
let x0 = null; cover.addEventListener("touchstart", (e) => (x0 = e.touches.length === 1 ? e.touches[0].clientX : null), { passive: true }); cover.addEventListener("touchend", (e) => { if (x0 === null) return; const d = e.changedTouches[0].clientX - x0; if (Math.abs(d) > 50) turn(at - Math.sign(d)); }, { passive: true });
document.addEventListener("click", (e) => { const a = e.target.closest('a[href^="#"]'); if (!a || !room.matches) return; e.preventDefault(); history.replaceState(null, "", a.hash); turn(spreadOf($(a.hash))); });
// Finding a word, or moving with Tab, makes the browser scroll the page sideways: go to that spread instead.
pages.addEventListener("scroll", () => { const n = Math.round(pages.scrollLeft / wide); pages.scrollLeft = 0; pages.scrollTop = 0; if (n) { moving?.(); at = Math.max(0, Math.min(spreads - 1, at + n)); place(); numbers(); } });
room.addEventListener("change", lay); addEventListener("resize", lay); lay();
const wanted = location.hash.length > 1 && document.getElementById(decodeURIComponent(location.hash.slice(1))); if (wanted && room.matches) { pages.scrollLeft = 0; at = spreadOf(wanted); place(); numbers(); } else open();
