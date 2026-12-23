"use strict";
// A live window of an app someone else works in, with its buttons
// (PiPSupervisionView.swift): the preview, a colleague's preview, the wall and
// the stage. `act(what, more)` gets: size, pause, resume, take, hide, steer, nudge.

// The picture of a live window: it keeps the window's shape, so marks land on it.
// `area` holds it and is as large as there is room.
const shots = {}; // who -> the last picture and where it is from
const sizes = new ResizeObserver((all) => all.forEach((e) => fitShot(e.target)));
function liveArea(who, ...more) {
  const area = h("div.area", { "data-live": who, "data-keep": true, "data-id": "live-" + who }, h("div.shot", h("div.clip", h("img", { alt: "" })), h("div.marks"), svg("21 17.9 19.2 21", 16, 18, "M24.5 19L24.5 35.5L28.6 31.8L31.4 37.8L34 36.6L31.3 30.7L36.7 30.3Z", 1.8, "ghost"), more), h("div.wait"));
  sizes.observe(area);
  if (shots[who]) putShot(area, shots[who]);
  return area;
}
function putShot(area, e) {
  area._shot = e;
  area.querySelector("img").src = "data:image/jpeg;base64," + e.jpeg;
  fitShot(area);
}
function fitShot(area) {
  const box = area.querySelector(".shot"), shot = area._shot;
  area.querySelector(".wait").hidden = !!shot;
  box.hidden = !shot;
  if (!shot) return;
  const [x, y, w, k] = shot.window, [rx, ry, rw, rk] = shot.region;
  const f = Math.min(area.clientWidth / w, area.clientHeight / k);
  box.style.width = `${w * f}px`;
  box.style.height = `${k * f}px`;
  const img = box.querySelector("img");
  Object.assign(img.style, { width: `${rw * f}px`, height: `${rk * f}px`, left: `${(rx - x) * f}px`, top: `${(ry - y) * f}px` });
  box.querySelector(".marks").replaceChildren(...shot.covered.map(([cx, cy, cw, ch]) => {
    const mark = h("div.locked", svg("0 0 24 24", 11, 11, "M7 11V8a5 5 0 0 1 10 0v3M5.5 11h13v9.5h-13Z", 2.2));
    Object.assign(mark.style, { left: `${(rx - x + cx * rw) * f}px`, top: `${(ry - y + cy * rk) * f}px`, width: `${Math.max(20, cw * rw * f)}px`, height: `${Math.max(14, ch * rk * f)}px` });
    return mark;
  }));
  const c = area._cursor, ghost = box.querySelector(".ghost"), inside = c && c[0] >= x && c[1] >= y && c[0] <= x + w && c[1] <= y + k;
  ghost.style.display = inside ? "" : "none";
  if (inside) Object.assign(ghost.style, { left: `${(c[0] - x) * f}px`, top: `${(c[1] - y) * f}px` });
}
window.picture = (e) => { // `who`: whose window; "colleo": Colleo's own work
  const who = e.who || "colleo";
  if (e.gone) return void delete shots[who];
  shots[who] = e;
  for (const area of document.querySelectorAll("[data-live]")) if (area.dataset.live === who) putShot(area, e);
};

class Surface {
  constructor(act, o = {}) {
    this.act = act;
    this.o = o;
    this.s = null;
    this.el = h("div.glass.pip", { "data-hit": true, onmousedown: (e) => { if (o.drag && e.button === 0 && !e.target.closest("button, input, .shot")) o.drag(); } },
      h("header"), (this.area = liveArea(o.who || "colleo", h("small.intent"))),
      h("form.nudge", { hidden: true, onsubmit: (e) => this.nudge(e) }, h("input", { placeholder: T("Nudge this surface…"), onkeydown: (e) => { if (e.key === "Escape") this.steer(false); } })));
    if (!o.stays) this.area.onclick = () => act("size");
  }

  show(s) {
    this.s = s;
    const card = this.el, act = this.act;
    const button = (icon, label, say, fn) => h("button.pick", { title: T(label), "aria-label": T(say), onclick: fn }, icon);
    card.querySelector("header").replaceChildren(...h("div", h("i." + (["Paused", "Your turn"].includes(s.state) ? "hold" : "ink")), h("b", s.app), h("small", s.in && s.state === "Working" ? T("in {0}", s.in) : T(s.state).toLowerCase()), h("span.gap"),
      button(svg("0 0 24 24", 13, 13, "M21 12a8 8 0 0 1-8 8H4l2-3.3A8 8 0 1 1 21 12Z", 1.9), "Nudge / Steer", "Nudge surface", () => this.steer(card.querySelector("form").hidden)),
      s.handsOn ? null : button(s.paused ? svg("0 0 24 24", 13, 13, "M7 4.5v15l12-7.5Z", 1, "fill") : svg("0 0 24 24", 13, 13, "M6.5 4.5h3.6v15H6.5ZM13.9 4.5h3.6v15h-3.6Z", 1, "fill"), s.paused ? "Resume" : "Pause", s.paused ? "Resume surface" : "Pause surface", () => act(s.paused ? "resume" : "pause")),
      h("button.hand" + (s.handsOn ? ".on" : ""), { title: T(s.handsOn ? "Colleo goes on from here" : "Pause Colleo and use this window yourself"), "aria-label": T(s.handsOn ? "Hand back to Colleo" : "Take over window"), onclick: () => act("take") }, T(s.handsOn ? "Hand back" : "Take over")),
      this.o.stays ? button(svg("0 0 24 24", 11, 11, this.folded ? "M5 9l7 7 7-7" : "M5 15l7-7 7 7", 2.6), this.folded ? "Expand preview" : "Collapse preview", this.folded ? "Expand PiP preview" : "Collapse PiP preview", () => { this.folded = !this.folded; this.show(this.s); })
        : button(svg("0 0 20 20", 10, 10, "M2 2L18 18M18 2L2 18", 2.6), "Hide for this task", "Hide preview for this task", () => act("hide"))).childNodes);
    card.classList.toggle("folded", !!this.folded);
    card.setAttribute("aria-label", T("Colleo live preview"));
    this.area.title = this.o.stays ? "" : T(s.expanded ? "Click to shrink" : "Click to enlarge");
    card.querySelector(".intent").textContent = s.intent || "";
    card.querySelector(".intent").hidden = !s.intent;
    this.area._cursor = s.cursor;
    fitShot(this.area);
  }

  steer(on) {
    const form = this.el.querySelector("form.nudge");
    form.hidden = !on;
    this.act("steer", { on });
    if (on) form.firstChild.focus();
  }

  nudge(e) {
    e.preventDefault();
    const field = e.target.firstChild, text = field.value.trim();
    if (!text) return;
    this.act("nudge", { text });
    field.value = "";
    this.steer(false);
  }
}
