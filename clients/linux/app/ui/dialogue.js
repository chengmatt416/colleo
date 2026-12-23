"use strict";
// What Colleo does now, what it asks and its plan, in a small window of its own
// (OrbDialogueView.swift, PlanViews.swift).

const box = h("div.talk");
document.body.append(box);
watchRects(box);
let shape = "";
let words = "";
let word = 0;
let speak = 0;

const chip = (title, act, o = {}) => h("button.chip" + (o.filled ? ".filled" : ".glass") + (o.picked ? ".picked" : ""), { "data-hit": true, onclick: act }, title, o.key ? h("kbd", o.key) : null);

function capsule(s) {
  const color = s.orb === "error" ? "var(--cutaway)" : ["waiting", "paused"].includes(s.orb) ? "var(--hold)" : s.busy || s.orb === "done" ? "var(--ok)" : "var(--ink2)";
  return h("div.doing",
    h("button.capsule.glass" + (s.busy ? ".busy" : ""), { "data-hit": true, title: T("Click to open the Colleo bar"), onclick: () => post("open") },
      h("span.state" + (s.busy ? ".beat" : ""), { style: { background: color } }), h("span.words"), s.task ? h("span.since") : null),
    s.busy ? h("button.stopper.glass", { "data-hit": true, title: T("Stop task"), onclick: () => post("stop") }) : null);
}

// Word by word, the newest one lit; a long line starts over at its end.
function stream(text) {
  const line = box.querySelector(".words");
  if (!line) return;
  if (text !== words || !line.childNodes.length) {
    words = text;
    word = 0;
    line.replaceChildren(...text.split(/\s+/).slice(0, 120).map((w) => h("span", w)));
    clearInterval(speak);
    speak = setInterval(step, line.childNodes.length > 24 ? 140 : 210);
    step(true);
  }
  function step(first) {
    const all = line.childNodes;
    if (first !== true) word += 1;
    if (word >= all.length + 8) { if (all.length > 14) word = 0; else return clearInterval(speak); }
    const at = Math.min(word, all.length - 1);
    all.forEach((e, i) => { e.className = i === at ? "now" : i > at ? "later" : ""; });
    if (line.scrollWidth > line.clientWidth) line.scrollTo({ left: all[at].offsetLeft - line.offsetLeft - line.clientWidth / 2 + all[at].offsetWidth / 2, behavior: "smooth" });
  }
}

function asked(s) {
  const q = s.prompt;
  const over = { onmouseenter: () => post("hover", { on: true }), onmouseleave: () => post("hover", { on: false }) };
  const said = h("div.bubble.glass.solid-edge", { "data-hit": true, ...over }, q.text, h("span.left"));
  const reply = (value) => () => post("reply", { id: q.id, value });
  if (q.kind === "clarify") {
    const field = h("input", { placeholder: T("Reply…"), onfocus: () => post("typing"), onkeydown: (e) => {
      if (e.isComposing) return;
      if (e.key === "Enter" && field.value.trim()) reply(field.value)();
      if (e.key === "Escape") { if (field.value) field.value = ""; else reply(null)(); }
    } });
    return [said, h("div.replybox.glass", { "data-hit": true }, field, h("button.sendoff", { title: T("Send"), onclick: () => field.value.trim() && reply(field.value)() }, svg("0 0 24 24", 11, 11, "M12 20V5M5 11l7-7 7 7", 3)))];
  }
  if (q.kind === "decision") return [said, h("div.chips", { style: { "flex-wrap": "wrap", "justify-content": "center" } }, q.options.map((o, i) => chip(o, reply(i + 1), { key: String(i + 1), picked: s.highlight === i + 1 })))];
  return [said, h("div.chips", chip(T("No"), reply(false), { key: "esc", picked: s.highlight === 0 }), chip(T("Approve"), reply(true), { key: "↩", filled: true, picked: s.highlight === 1 }))];
}

// ---- the plan card

let edits = null; // the waiting steps as the user is changing them
let open = new Set();
let change = "";
let planId = "";
const waiting = (p) => edits || p.steps.filter((x) => x.status === "pending").map((x) => ({ id: x.id, title: x.title, ...(x.who ? { who: x.who } : {}) }));
const kept = (rows) => rows.filter((x) => x.title.trim());
const RING = "M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18Z";
const MARK = { done: [RING, "M7.8 12.3l3 3 5.6-6.4"], active: [RING, "M12 8.5a3.5 3.5 0 1 0 0 7a3.5 3.5 0 1 0 0-7Z"], failed: [RING, "M9 9l6 6M15 9l-6 6"], skipped: [RING, "M8 12h8"], pending: [RING] };
const MARK_SAYS = { done: "Done", active: "Working on it", failed: "Did not work", skipped: "Skipped", pending: "Not started" };
const planMark = (status) => svg("0 0 24 24", 15, 15, MARK[status], 2.2, status === "done" ? "solid" : status === "active" ? "dotted" : "");
const triangle = () => svg("0 0 10 10", 9, 9, "M2.2 1.2L8.6 5L2.2 8.8Z", 0, "tri");
window.stepMenu = (id, does) => {
  const at = S.plan ? waiting(S.plan).findIndex((x) => x.id === id) : -1;
  if (at >= 0) changeRows(S.plan, (r) => (does ? r.splice(at + does, 0, ...r.splice(at, 1)) : r.splice(at, 1)), true);
};

function saveEdits(p) {
  if (!["review", "drafting"].includes(p.state) && edits) post("plan_edit", { steps: kept(edits), rev: p.rev });
}
function changeRows(p, fn, save) {
  const rows = waiting(p).map((x) => ({ ...x }));
  fn(rows);
  edits = rows;
  post("plan_hold");
  if (save) { saveEdits(p); shape = ""; render(S); }
}

// Who does the step; a click gives it to someone else.
function whoDoes(p, x, title, at) {
  const who = at === null ? x.who : waiting(p)[at].who || x.who, c = S.people.find((y) => y.id === who);
  if (!who) return null;
  return h("span.does", c ? c.name : "", orb(c && c.color, 22), at === null ? null : h("select", { title: T("Give this step to someone else"), "aria-label": T("{0} is done by {1}. Change", title, c ? c.name : T("nobody")), onchange: (e) => changeRows(p, (r) => { r[at].who = e.target.value; }, true) },
    S.people.map((y) => h("option", { value: y.id, selected: y.id === who }, [y.name, y.role].filter(Boolean).join(", ")))));
}

function planRow(p, x, title, at) {
  const shown = open.has(x.id) || x.status === "active";
  const details = title === x.title ? x.details || [] : [];
  const move = (by) => changeRows(p, (r) => r.splice(at + by, 0, ...r.splice(at, 1)), true);
  const calm = p.state === "review" || x.status === "pending", last = at !== null && at === waiting(p).length - 1;
  const e = h("div.step." + x.status, { oncontextmenu: () => { if (at !== null) post("step_menu", { id: x.id, first: !at, last }); } }, h("div.row",
    h("span.grip", { title: T("Drag to reorder"), "aria-hidden": "true" }, at === null ? "" : "≡"),
    h("button.turn" + (shown && calm ? ".open" : "") + (calm && !details.length ? ".bare" : ""), { "aria-label": `${title}, ${T(MARK_SAYS[x.status])}`, "aria-description": details.length ? T("Shows the details") : null, style: x.status === "done" ? { color: "var(--ok)" } : x.status === "failed" ? { color: "var(--cutaway)" } : {}, onclick: () => { post("plan_hold"); if (!open.delete(x.id)) open.add(x.id); shape = ""; render(S); } }, calm ? triangle() : planMark(x.status)),
    at === null ? h("span.title", title) : h("input", { value: title, "aria-label": T("Step"), onfocus: () => post("typing"), oninput: (ev) => { const v = ev.target.value; changeRows(p, (r) => { r[at].title = v; }); }, onchange: () => saveEdits(p),
      onkeydown: (ev) => { if (ev.altKey && ev.key === "ArrowUp" && at) move(-1); if (ev.altKey && ev.key === "ArrowDown" && at < waiting(p).length - 1) move(1); if (ev.key === "Enter" && !ev.isComposing) ev.target.blur(); } }),
    ["fix", "added"].includes(x.origin) ? h("span.tag", T(x.origin)) : null,
    whoDoes(p, x, title, at),
    at === null ? null : h("button.bin", { title: T("Remove this step"), "aria-label": T("Remove {0}", title), onclick: () => changeRows(p, (r) => r.splice(at, 1), true) }, svg("0 0 24 24", 13, 13, "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13M10 11v5M14 11v5", 1.8))),
  shown && details.length ? h("ul", details.map((d) => h("li" + (d.done ? ".done" : ""), h("i", d.done ? "✓" : "•"), d.text))) : null);
  if (at !== null) {
    e.querySelector(".grip").onpointerdown = (down) => {
      let from = down.clientY, now = at;
      e.classList.add("dragging");
      e.setPointerCapture(down.pointerId);
      e.onpointermove = (m) => {
        const by = m.clientY - from > 22 ? 1 : m.clientY - from < -22 ? -1 : 0;
        const rows = waiting(p);
        if (!by || !rows[now + by]) return;
        changeRows(p, (r) => r.splice(now + by, 0, ...r.splice(now, 1)));
        const other = by > 0 ? e.nextElementSibling : e.previousElementSibling;
        if (by > 0) other.after(e); else other.before(e);
        now += by;
        from += by * 30;
      };
      e.onpointerup = () => { e.onpointermove = null; saveEdits(p); shape = ""; render(S); };
    };
  }
  return e;
}

function plan(s) {
  const p = s.plan, review = p.state === "review", drafting = p.state === "drafting";
  const counted = p.steps.filter((x) => x.status !== "skipped");
  const done = counted.filter((x) => x.status === "done").length;
  const rows = waiting(p);
  const start = () => { post("plan_start", edits ? { steps: kept(edits) } : {}); edits = null; };
  return h("div.plan.glass.solid-edge" + (drafting ? ".busy" : ""), { "data-hit": true, role: "group", "aria-label": T(review ? "Proposed plan" : "Plan"), inert: drafting, onpointerdown: () => post("plan_hold") },
    h("header", h("div", h("h1", p.title), h("button.x", { title: T(review ? "Drop this plan (Esc)" : "Close the plan"), "aria-label": T(review ? "Drop this plan" : "Close the plan"), onclick: () => (review ? post("plan_cancel") : post("plan_open", { on: false })) }, review ? icon.cancel(11) : svg("0 0 24 24", 14, 14, "M6 15l6-6 6 6", 2.5))),
      h("p", drafting ? T("Changing the plan…") : p.note || (review ? p.summary : T("{0} of {1} done", done, counted.length)))),
    h("div.steps", p.steps.filter((x) => x.status !== "pending").map((x) => planRow(p, x, x.title, null)),
      rows.map((r, i) => { const x = p.steps.find((y) => y.id === r.id); return x ? planRow(p, x, r.title, i) : null; }),
      review && p.assumptions.length ? h("div.assumed", svg("0 0 24 24", 13, 13, "M9 18h6M10 21h4M9 15c0-2-3-3.5-3-7a6 6 0 0 1 12 0c0 3.5-3 5-3 7Z", 1.8), " " + T("I assumed:") + " " + p.assumptions.join(" · ")) : null),
    h("footer", h("input", { value: change, placeholder: T(review ? "Ask for a change…" : "Add something…"), onfocus: () => post("typing"), oninput: (e) => { change = e.target.value; post("plan_hold"); },
      onkeydown: (e) => { if (e.key === "Enter" && !e.isComposing && change.trim()) { if (edits) post("plan_edit", { steps: kept(edits), rev: p.rev }); post("plan_revise", { text: change }); change = ""; e.target.value = ""; } } }),
    review || drafting ? h("button.main.picked", { id: "start", disabled: !kept(rows).length || drafting, onclick: start }, T("Start"))
      : h("button.main", { onclick: () => post(s.run.paused ? "resume" : "pause") }, T(s.run.paused ? "Resume" : "Pause"))));
}

function build(s) {
  if (s.prompt) return asked(s);
  if (s.desk) return [h("div.bubble.glass", { "data-hit": true, style: { "text-align": "left" } }, s.desk), h("div.chips", chip(T("Dismiss"), () => post("dismiss")))];
  if (s.problem && s.answer) return [h("div.bubble.glass.solid-edge.error", { "data-hit": true }, s.answer), h("div.chips", chip(T("Dismiss"), () => post("dismiss")), s.status === "unreachable" ? chip(T("Try again"), () => post("connect"), { filled: true }) : null)];
  if (s.planCard) return [plan(s)];
  const out = [capsule(s)];
  const p = s.plan;
  if (p && p.steps.length && !["done", "stopped"].includes(p.state)) {
    const counted = p.steps.filter((x) => x.status !== "skipped");
    out.push(chip(T("Plan · {0} of {1}", counted.filter((x) => x.status === "done").length, counted.length), () => post("plan_open", { on: true })));
  }
  if (s.run.paused) out.push(h("div.chips", chip(T("Stop"), () => post("stop")), s.handsOn ? chip(T("Hand back"), () => post("preview_take"), { filled: true }) : chip(T("Resume"), () => post("resume"), { filled: true })));
  else if (s.run.takeover) out.push(h("div.hint.glass", { "data-hit": true }, s.stopKey ? T("{0} stops everything", s.stopKey) : T("Move the mouse to pause · Esc twice stops")));
  else if (s.answer && !s.busy && s.answer.length > 60) {
    out.push(h("div.bubble.glass", { "data-hit": true, style: { "text-align": "left" } }, markdown(s.answer)),
      h("div.chips", chip(T("Copy"), () => post("copy_answer")), s.mode === "background" || s.mode === "drive" ? chip(T("Insert"), () => post("insert_answer")) : null, chip(T("Dismiss"), () => post("dismiss"))));
  }
  return out;
}

render = (s, again) => {
  if (s.prompt) s.prompt.at = performance.now();
  s.at = performance.now();
  const p = s.plan;
  if (p && `${p.plan_id}#${p.rev}` !== planId) { planId = `${p.plan_id}#${p.rev}`; if (p.state === "review" || !box.contains(document.activeElement)) edits = null; }
  const typing = box.contains(document.activeElement) && document.activeElement.localName === "input";
  const next = JSON.stringify([s.desk, s.prompt && [s.prompt.id, s.highlight], s.problem && s.answer, s.planCard && p, !s.busy && s.answer, s.orb, s.busy, s.run, s.handsOn, !!s.task, p && !s.planCard && p.steps.map((x) => x.status)]);
  if ((next !== shape && !(typing && s.planCard && !again && !JSON.parse(shape || "[]")[0])) || again) {
    shape = next;
    words = "";
    box.replaceChildren(...build(s));
  }
  stream(s.doing);
  tick();
  rects();
};

function tick() {
  if (!S) return;
  const gone = (performance.now() - S.at) / 1000;
  const q = S.prompt, left = box.querySelector(".left");
  if (q && left) left.style.transform = `scaleX(${Math.max(0, q.held ? q.left : q.left - gone) / q.total})`;
  const time = box.querySelector(".since");
  if (time && S.task) time.textContent = since(S.task.for + gone);
  const start = document.getElementById("start");
  if (start) start.textContent = S.planLeft === null ? T("Start") : T("Start in {0} s", Math.max(0, Math.ceil(S.planLeft - gone)));
}
setInterval(tick, 200);

document.addEventListener("keydown", (e) => {
  if (!S || e.isComposing || e.target.localName === "input") return;
  if (S.prompt) {
    if (S.prompt.kind === "clarify") return;
    const pick = S.prompt.kind === "decision";
    if (e.key === "Escape") post("reply", { id: S.prompt.id, value: pick ? null : false });
    else if (e.key === "Enter") post("reply", { id: S.prompt.id, value: pick ? S.highlight : S.highlight === 1 });
  } else if (S.planCard && S.plan.state === "review") {
    if (e.key === "Escape") post("plan_cancel");
    else if (e.key === "Enter") document.getElementById("start").click();
  }
});
