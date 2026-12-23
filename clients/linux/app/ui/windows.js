"use strict";
// The app's ordinary windows: #settings, #setup and #history
// (SettingsView.swift, PhonePane.swift, TeamViews.swift, OnboardingView.swift, HistoryView.swift).

const PAGE = location.hash.slice(1);
const root = h("div.window");
document.body.append(root);
const set = (key, value) => post("set", { key, value });
const team = (action, more) => post("team", { action, ...more });
const own = {}; // what this window alone knows: the pane, open sections, typed text
const again = () => { shape = ""; render(S); };
const keep = (key, first) => { if (!(key in own)) own[key] = first; return own[key]; };
let shape = "";

// ---- parts

const sect = (title, ...kids) => h("section.sect", h("h2", T(title)), kids);
const line = (title, detail, ...val) => h("div.line", h("span.what", T(title), detail ? h("small", T(detail)) : null), h("span.val", val));
const note = (text, ...parts) => h("p.faint", T(text, ...parts));
const heavy = (text) => h("b", { style: { "font-size": "15px" } }, T(text));

function flip(title, detail, on, act) {
  return h("button.line", { role: "switch", "aria-checked": String(on), style: { width: "100%" }, onclick: () => act(!on) },
    h("span.what", T(title), detail ? h("small", T(detail)) : null), h("span.switch" + (on ? ".on" : "")));
}
const toggle = (title, detail, key) => flip(title, detail, S.values[key], (on) => set(key, on));

function segs(options, value, act, why, notes = {}) {
  return h("span.segs", { role: "group" }, options.map(([v, title]) => h("button" + (v === value ? ".on" : ""), { disabled: !!(why && why[v]), title: (why && why[v]) || (notes[v] && T(notes[v])) || null, "aria-pressed": String(v === value), onclick: () => act(v) }, T(title))));
}
function menu(options, value, act, width = 190) {
  return h("select.field", { style: { width: `${width}px` }, onchange: (e) => act(e.target.value) }, options.map(([v, title]) => h("option", { value: v, selected: v === value }, title)));
}
// A text the user types: it stays while the window is redrawn, and counts on Return or when it is left.
function text(key, value, act, o = {}) {
  const e = h("input.field" + (o.mono ? ".mono" : ""), { type: o.secret ? "password" : "text", autocomplete: "off", spellcheck: "false", placeholder: o.hint ? T(o.hint) : "", style: { width: `${o.width || 190}px` }, "data-key": key,
    oninput: () => { own[key] = e.value; if (o.typed) o.typed(e.value); }, onkeydown: (k) => { if (k.key === "Enter" && !k.isComposing) act(e.value); }, onblur: () => { if (!o.secret && !o.button && e.value !== value) act(e.value); } });
  e.value = key in own ? own[key] : value;
  return e;
}
function more(key, ...kids) {
  const on = keep("more-" + key, false);
  return [h("button.more", { onclick: () => { own["more-" + key] = !on; again(); } }, T(on ? "Fewer options" : "More options") + (on ? " ▴" : " ▾")), on ? kids : null];
}
const stepper = (value, unit, low, high, by, act) => [h("span.mono", `${value} ${unit}`), h("button.btn", { "aria-label": "−", disabled: value <= low, onclick: () => act(Math.max(low, value - by)) }, "−"), h("button.btn", { "aria-label": "+", disabled: value >= high, onclick: () => act(Math.min(high, value + by)) }, "+")];

// ---- settings

const STATUS = { connected: "Connected", connecting: "Connecting…", unreachable: "Offline", off: "Idle" };
const MODES = [["dry-run", "Dry-run"], ["background", "Background"], ["drive", "Drive"], ["guide", "Guide"]];
const MODE_NOTES = { "dry-run": "Shows what it would do. Nothing is clicked.", background: "Acts in your apps while you keep working. Your pointer stays put.", drive: "Uses your real mouse and keyboard. Move to take over.", guide: "Explains, points and draws. You do the clicking; it never acts." };
const PANES = [
  ["general", "General", "How Colleo works for you."],
  ["model", "Model & Voice", "What thinks, listens and speaks."],
  ["safety", "Safety & Privacy", "When Colleo asks you, and what this computer lets it do."],
  ["colleagues", "Colleagues", "Who works on your projects, and with which tool."],
  ["phone", "Phone & iPad", "Your team in your pocket, wherever you are."],
  ["memory", "Memory", "What Colleo remembers about you."],
  ["screens", "Screens", "What each of your screens is for."],
  ["shortcuts", "Shortcuts", "Global keys to summon, talk, or stop."],
];
const ICONS = { general: "general", model: "model", safety: "shield", colleagues: "team", phone: "device", memory: "memory", screens: "screens", shortcuts: "keys" };

const provider = () => S.providers.find((p) => p.name === S.values.provider) || S.providers[0];
const onPlan = () => ["chatgpt", "antigravity", "colleo"].includes(provider().vendor);

function general() {
  const v = S.values;
  return [
    card(h("div.line.brainline", mini(28, "cursor", false, { connected: "var(--ok)", unreachable: "var(--cutaway)" }[S.status]), h("span.what", h("b", `${v.provider} · ${v.model}`), h("small.short", T(STATUS[S.status]) + (S.note ? ` — ${S.note}` : ""))),
      h("span.val", btn("Change…", () => { own.pane = "model"; again(); })))),
    sect("Control", card(
      line("Input mode", null, segs(MODES, v.mode, (m) => set("mode", m), v.driveConsent ? {} : { drive: T("Turn on Allow Drive mode in Safety & Privacy first") }, MODE_NOTES)),
      line("Speed", null, h("small.faint", T("Careful")), h("input", { type: "range", min: "0", max: "1", step: "0.5", value: String(v.speed), "aria-label": T("Speed"), onchange: (e) => set("speed", Number(e.target.value)) }), h("small.faint", T("Fast"))),
      flip("Open Colleo at login", null, S.login, (on) => post("login", { on })),
      line("Language", null, menu([["", T("Same as this Mac")], ...S.languages], v.language, (c) => set("language", c))))),
    more("general",
      card(toggle("Draw guidance on screen", "Arrows, highlights, and notes. Esc clears them.", "drawingOn"), toggle("Return focus after sending", null, "dismissOnSubmit")),
      sect("Work plans", card(toggle("Start plans by themselves", "Off: a plan waits for you. Risky steps ask either way.", "planAutoAccept"),
        v.planAutoAccept ? line("Time to review", null, stepper(v.planAutoSeconds, "s", 3, 120, 1, (n) => set("planAutoSeconds", n))) : null,
        toggle("Show the progress note", "A sticky note at the top right while a plan runs.", "showPlanNote"))),
      sect("Preview, updates & help", card(toggle("Show a live preview", "A small window with the app Colleo works in.", "showPreview"),
        line("Updates", null, S.update.back ? btn(T("Go back to {0}…", S.update.back), () => post("update_back")) : null, btn(S.update.title, () => post("update"), "", { disabled: !S.update.on })),
        line("What you asked before", null, btn("Open history", () => post("history"))),
        line("Diagnostics", null, S.reported ? h("small.faint", T("Copied")) : null, btn("Copy report", () => post("report")))))),
  ];
}

const ok = (cli) => S.accounts[cli] === "signed-in";

// "Sign in with …", then what the tool is waiting for, or why it did not work.
function signIn(cli) {
  const at = S.signing[cli], codex = cli === "codex";
  if (at && "page" in at) return h("div.stack", h("div.val", spin(), h("span.faint", T(codex ? "Finish signing in on the page Codex opened in your browser." : "Finish signing in on the page Antigravity opened in your browser.")), small("Cancel", () => post("sign_in_cancel", { cli }))),
    at.page ? small("No page opened? Open the sign-in page", () => post("link", { url: at.page }), { title: at.page }) : null);
  if (at) return h("div.val", h("span.faint.warn", at.failed), S.accounts[cli] === "missing" ? null : small("Try again", () => post("sign_in", { cli })));
  if (!["signed-out", "unknown", "timed-out", "api-key-only"].includes(S.accounts[cli])) return null;
  return h("div", btn(codex ? "Sign in with ChatGPT" : "Sign in with Antigravity", () => post("sign_in", { cli }), "", { title: T(codex ? "Runs codex login for you, then switches Colleo to your ChatGPT plan. Codex opens its sign-in page and keeps its own sign-in; Colleo never sees it." : "Runs agy login for you, then switches Colleo to your Antigravity plan. Antigravity keeps its own sign-in; Colleo never sees it.") }));
}

const quotaBar = (label, left) => { const n = Math.round(left * 100); return h("div.quota", { role: "img", "aria-label": T(label) + `: ${n}%` }, h("small", T(label)), h("span.bar", h("i" + (left < .15 ? ".low" : left < .35 ? ".mid" : ".fine"), { style: { width: `${n}%` } })), h("span.mono", `${n}%`)); };

function plan(cli) {
  const codex = cli === "codex", on = provider().vendor === (codex ? "chatgpt" : "antigravity"), use = (x) => post("plan_use", { cli, on: x });
  if (!own.looked) { own.looked = true; post("accounts", { quota: true }); }
  const known = S.router.find((r) => r.id === (S.values.model || "auto").toLowerCase());
  return h("div.stack", { style: { padding: "14px" } },
    h("button.val", { role: "switch", "aria-checked": String(on), disabled: !on && !ok(cli), onclick: () => use(!on) }, h("span.switch" + (on ? ".on" : "")), h("span", T(codex ? "Use my ChatGPT plan" : "Use my Antigravity plan"))),
    note(codex ? "Plans with your ChatGPT plan through the Codex CLI you signed in with. No API key; Colleo only runs the CLI and never reads your Codex sign-in."
      : "Plans with your Antigravity subscription through the agy CLI, with Quota-Smart Auto Routing across Hydrogen, Helium, Carbon and Neon. No API key."),
    codex ? null : h("div.sunk", h("div.val", heavySmall("Auto Router"), menu([...S.router.map((r) => [r.id, T(r.title)]), ...(known ? [] : [["", T("Custom ({0})", S.values.model)]])], known ? known.id : "", (m) => m && post("router", { model: m }), 280)),
      h("small.faint", known ? T(known.detail) : T('Pinned to Antigravity model "{0}".', S.values.model))),
    !codex && S.quota && ok(cli) ? h("div.sunk", h("div.val", h("small.faint", { style: { flex: 1 } }, T("Antigravity Gemini Quota")), S.quotaBusy ? spin() : small("Refresh", () => post("quota"))),
      S.quota["5h"] === null ? null : quotaBar("5-hour window", S.quota["5h"]), S.quota.weekly === null ? null : quotaBar("Weekly window", S.quota.weekly)) : null,
    h("div.val", h("small.faint", (ok(cli) ? "✓ " : "ⓘ ") + S.signText[cli]), small("Check again", () => post("accounts", { quota: true }))),
    signIn(cli));
}
const heavySmall = (text) => h("b", { style: { "font-size": "12.5px" } }, T(text));

// The service's own models, the ones that read the screen first.
function modelMenu() {
  const list = S.modelList, sees = list.filter((m) => m.sees), rest = list.filter((m) => !m.sees);
  if (own.listed !== S.values.provider) { own.listed = S.values.provider; post("models"); }
  if (!list.length) return null;
  const group = (title, all) => all.length ? h("optgroup", { label: T(title) }, all.map((m) => h("option", { value: m.id }, m.id))) : null;
  return h("select.field", { "aria-label": T("Choose a model"), style: { width: "84px" }, onchange: (e) => { delete own.model; set("model", e.target.value); } }, h("option", { value: "", selected: true, disabled: true }, T("Choose")),
    group("Reads the screen", sees.slice(0, 80)), group(sees.length ? "Text only, or not stated" : "Models", rest.slice(0, 60)));
}


const riskTag = (text) => h("span.risk", T(text));
function riskRow(title, name, warning, on, act) {
  return card(h("button.line", { role: "switch", "aria-checked": String(on), style: { width: "100%", "align-items": "flex-start" }, onclick: () => act(!on) },
    h("span.what", T(title), " ", riskTag(name), h("small", { style: { "margin-top": "5px" } }, T(warning))), h("span.switch" + (on ? ".on" : ""))));
}

function keyRow(name, hint) {
  const typed = keep("key-" + name, "");
  if (S.keys.includes(name) && !own["replace-" + name]) {
    return [tag(true, "Saved"), h("span", { style: { flex: 1 } }), btn("Replace", () => { own["replace-" + name] = true; again(); }), btn("Remove", () => post("key", { name, value: "" }))];
  }
  const save = () => { const value = own["key-" + name].trim(); if (value) { post("key", { name, value }); delete own["key-" + name]; delete own["replace-" + name]; again(); } };
  const b = btn("Save", save, "go", { disabled: !typed });
  return [text("key-" + name, "", save, { secret: true, hint: hint || "Paste key", width: 220, typed: (v) => { b.disabled = !v.trim(); } }), b];
}

function apiKey() {
  const name = keep("account", provider().key || "OPENAI_API_KEY");
  return sect("API key (in your keyring)", card(h("div.line", menu(S.keyNames.map((k) => [k, k]), name, (k) => { own.account = k; again(); }, 190), keyRow(name))));
}

function chores() {
  const list = S.chores, order = list.map((c) => c.id), put = (ids) => post("chores", { ids });
  const swap = (i, by) => { const o = [...order]; o.splice(i + by, 0, ...o.splice(i, 1)); put(o); };
  const step = (sign, title, on, act) => h("button.pm", { "aria-label": title, title, disabled: !on, onclick: act }, sign);
  if (!own.looked) { own.looked = true; post("accounts"); }
  return sect("Who does chores", card(
    list.map((c, i) => h("div.line", h("span.what", c.title, c.connection ? [" ", h("span.kind" + (c.connection === "RISKY" ? ".risk" : ""), T(c.connection))] : null, h("small", T(c.detail))), h("span.val",
      list.length > 1 ? [step("↑", T("Move {0} up", c.title), i > 0, () => swap(i, -1)), step("↓", T("Move {0} down", c.title), i < list.length - 1, () => swap(i, 1))] : null,
      c.id === "main" ? null : step("✕", T("Remove {0}", c.title), true, () => put(order.filter((x) => x !== c.id)))))),
    S.moreChores.length ? h("div.line", h("span.what", h("small", T(list.length > 1 ? "The first one works. The next takes over when a plan is used up." : "Add another plan or key to take over when this one is used up."))), h("span.val",
      h("select.field", { "aria-label": T("Add"), style: { width: "92px" }, onchange: (e) => put([...order, e.target.value]) }, h("option", { value: "", selected: true, disabled: true }, T("Add")), S.moreChores.map((c) => h("option", { value: c.id }, c.title)))))
      : list.length === 1 ? h("div.line", h("span.what", h("small", T("Sign in to AGY or Claude Code, or save an API key, to let another one take over.")))) : null,
    list.slice(1).some((c) => c.paid) ? line("Before using a paid key", null, segs([[false, "Ask me"], [true, "Just use it"]], S.values.paidFallback, (x) => set("paidFallback", x))) : null));
}

function speech() {
  return S.speech.map((m) => {
    const on = m.state === "ready", used = on && S.values.speechModel === m.id, busy = S.speechWorking === m.id, bad = typeof m.state === "string" && m.state.startsWith("failed");
    return h("div.line", h("span.what", m.name, h("small" + (bad ? ".warn" : ""), bad ? m.state.slice(8) : [m.id === S.speechTip ? T("Recommended · {0}", m.size) : m.size, h("br"), T(m.what)])), h("span.val",
      busy ? [h("span.bar", h("i", { style: { width: `${Math.round(m.state * 100)}%` } })), h("span.mono", `${Math.round(m.state * 100)}%`), btn("Cancel", () => post("speech", { what: "cancel" }))]
        : used ? [tag(true, "In use"), btn("Remove", () => post("speech", { what: "remove", id: m.id }))]
          : on ? [btn("Use", () => set("speechModel", m.id), "go"), btn("Remove", () => post("speech", { what: "remove", id: m.id }))]
            : btn(bad ? "Try again" : "Download", () => post("speech", { what: "install", id: m.id }), "", { disabled: !!S.speechWorking })));
  });
}

function model() {
  const v = S.values, vendor = provider().vendor;
  return [
    S.offer && vendor === "fake" ? card(h("div.line", h("span.what", { style: { "font-weight": "400" } }, S.offer.note), S.offer.provider ? btnSaid(S.offer.title, () => post("offer")) : null)) : null,
    sect("Model", card(
      line("Provider & model", null, menu(S.providers.map((p) => [p.name, p.vendor === "antigravity" ? T("{0} (SUPER RISKY)", p.name) : p.name]), v.provider, (p) => { delete own.model; delete own.account; own.looked = false; set("provider", p); }, 130), text("model", v.model, (m) => { delete own.model; set("model", m.trim()); }, { mono: true, width: 122 }), modelMenu()),
      line("Status", null, tag(S.status === "connected", "Connected", STATUS[S.status]), S.status === "unreachable" ? btn("Retry", () => post("connect")) : null),
      vendor === "colleo" ? h("div.line", h("span.faint", S.included || T("Included in your Colleo plan."))) : vendor === "chatgpt" ? plan("codex") : vendor === "antigravity" ? plan("antigravity") : null)),
    chores(),
    onPlan() ? null : apiKey(),
    v.agyAsMainModel && (ok("antigravity") || vendor === "antigravity") ? card(h("div.line", h("span.what", T("AGY voice ready"), h("small", T("Talk any time, also while it works. Your plan, no API key."))), tag(true, "Zero key"))) : null,
    sect("Voice", card(
      line("Microphone", null, menu([["", T("System default")], ...S.microphones.map((m) => [m.id, m.name])], v.microphone, (m) => set("microphone", m))),
      toggle("Speak replies out loud", null, "voiceOn"))),
    v.voiceSource === "computer" ? sect("Speech to text", card(speech())) : null,
    more("model", card(
      line("Turn speech into text", null, segs([["computer", "On this Mac"], ["provider", "Send to provider"]], v.voiceSource, (x) => set("voiceSource", x))),
      toggle("Keep voice on this Mac", null, "voiceLocal"),
      line("Language you speak", null, menu(S.spoken.map(([c, n]) => [c, T(n)]), v.voiceLanguage, (c) => set("voiceLanguage", c))),
      line("Live voice model", "Used while you talk any time or are in a call.", menu([["", "Gemini Live"], ["openai-realtime:gpt-realtime", "OpenAI Realtime"], ["voice:provider", T("The model above")]], v.liveProvider, (x) => set("liveProvider", x))),
      v.voiceOn ? line("Reply voice", null, segs([["system", "Mac"], ["openai", "OpenAI"]], v.voiceEngine, (x) => set("voiceEngine", x)), btn("Test", () => post("test_voice"))) : null),
    onPlan() ? apiKey() : null,
    riskRow("Faster connection to Claude Code", "RISKY", "For power users only. Colleo asks your Claude plan for every step itself, which is about a third faster. Anthropic does not clearly allow this and could limit or close your account. You use it at your own risk. Off: the STABLE connection.", S.risky.includes("agent:claude"), (on) => post("risky", { id: "agent:claude", on })),
    riskRow("Direct connection to AGY", "RISKY", "For power users only. Colleo asks your Google plan for every step itself. Google's terms do not allow this and it can suspend your Google account. It is hardly faster than STABLE. You use it at your own risk. Off: the STABLE connection.", S.risky.includes("agent:agy"), (on) => post("risky", { id: "agent:agy", on })),
    riskRow("Use AGY as the main model", "SUPER RISKY", "Google allows an Antigravity plan only in its own tools. Using it here can get your Google account suspended, with everything in it. A Gemini API key does the same job without this risk.", v.agyAsMainModel, (on) => post("agy_main", { on }))),
  ];
}
const btnSaid = (title, act) => h("button.btn.go", { onclick: act }, title);

// Off and dim, with the reason under it, while no model on this computer can do it.
function smart(v) {
  const row = toggle("Smart safety check", S.judge || T("{0} on this computer decides which steps need your OK. Turn it off on a slower computer; simple word rules decide then.", S.judgeModel || ""), "smartSafety");
  if (S.judge) { row.disabled = true; row.querySelector(".switch").classList.remove("on"); row.setAttribute("aria-checked", "false"); }
  return row;
}
function safety() {
  const v = S.values;
  return [
    sect("Approval mode", card(line("Action mode", null, segs([[true, "Permission (asks)"], [false, "Auto (runs)"]], v.confirmRisky, (x) => set("confirmRisky", x))),
      v.confirmRisky ? smart(v) : null)),
    sect("Permissions", card(S.permissions.map((p) => line(p.name, p.why, tag(p.ok, "Allowed", "Not yet"), p.act ? btn(p.act, () => post("permission", { id: p.id }), p.ok ? "" : "go") : null)))),
    more("safety",
      card(line("Wait for my answer", null, stepper(v.countdown, "s", 30, 120, 30, (n) => set("countdown", n))),
        toggle("Allow Drive mode", S.stopKey ? T("Uses your real pointer & keyboard. {0} stops it.", S.stopKey) : "Uses your real pointer & keyboard. Press Esc twice to stop.", "driveConsent")),
      sect("Screen sharing & memory", card(
        line("Share", null, segs([["screen", "Whole screen"], ["app", "One app"]], v.captureMode, (x) => set("captureMode", x))),
        v.captureMode === "app" ? line("App", null, menu([["", T("Pick an app")], ...[...new Set([v.privateApp, ...S.apps])].filter(Boolean).map((a) => [a, a])], v.privateApp, (a) => set("privateApp", a))) : null,
        toggle("Remember recent tasks", null, "memory"),
        S.memory.tasks.length || S.memory.preferences.length ? h("div.line", h("span.what", T("{0} saved tasks", S.memory.tasks.length)), btn("Clear", () => post("forget"))) : null))),
  ];
}

function colleagues() {
  const all = (S.team && S.team.colleagues) || [], engines = (S.team && S.team.engines) || [];
  if (S.status !== "connected") return [note("Your team starts with Colleo. Connect first."), btn("Start Colleo", () => post("connect"), "go")];
  if (S.team && S.team.unavailable) return [note(S.team.unavailable)];
  const c = all.find((x) => x.id === own.picked) || all[0];
  const save = (o) => team("colleague.save", { colleague: { id: c.id, name: c.name, ...o } });
  const free = ["Mia", "Theo", "Ines", "Noah", "Lena", "Kai", "Ada", "Sam"].find((n) => !all.some((x) => x.name === n)) || "Alex";
  return [
    h("div", { style: { display: "flex", gap: "6px", "flex-wrap": "wrap" } },
      all.map((x) => h("button", { style: { width: "66px", height: "74px", "border-radius": "12px", background: x === c ? "var(--card-on)" : "none" }, onclick: () => { own.picked = x.id; again(); } }, orb(x.color, 38), h("div", { style: { "font-size": "12px" } }, x.name))),
      all.length < 8 && engines.length ? h("button", { style: { width: "66px", height: "74px" }, title: T("Add a colleague"), onclick: () => team("colleague.save", { colleague: { name: free, role: "", engine: engines[0] } }) }, h("div", { style: { "font-size": "24px" } }, "+"), h("div", { style: { "font-size": "12px" } }, T("Add"))) : null),
    c ? card(
      line("Name", null, text("name-" + c.id, c.name, (v) => { delete own["name-" + c.id]; if (v.trim()) save({ name: v.trim() }); })),
      line("Good at", null, text("role-" + c.id, c.role || "", (v) => { delete own["role-" + c.id]; save({ role: v }); }, { hint: "For example design and front end", width: 260 })),
      line("Colour", null, Object.keys(TINTS).map((n) => h("button", { title: n, style: { "border-radius": "50%", padding: "2px", border: `1.5px solid ${c.color === n ? "var(--w-ink)" : "transparent"}`, "line-height": "0" }, onclick: () => save({ color: n }) }, h("i", { style: { display: "block", width: "18px", height: "18px", "border-radius": "50%", background: TINTS[n] } })))),
      line("Works with", null, segs(ENGINES, c.engine, (e) => save({ engine: e, model: "" }), Object.fromEntries(ENGINES.filter(([e]) => !engines.includes(e)).map(([e]) => [e, T("Not installed on this Mac")])))),
      h("div.line", h("p.faint", T("{0} reads the project folder and sends what the work needs to {1}, through your own account.", c.name, { claude: "Anthropic", agy: "Google", codex: "OpenAI" }[c.engine] || ""))),
      line("Voice", null, menu([["", T("Chosen by Colleo")], ...S.voices.map((v) => [v, v])], c.voice || "", (v) => save({ voice: v })), btn("Listen", () => post("present", { who: c.id, text: T("Hi, I am {0}.", c.name) }))),
      line("May take the whole screen", null, menu([["ask", T("Asks every time")], ["allow", T("Always")], ["never", T("Never")]], c.screen || "ask", (x) => save({ screen: x }))),
      h("div.line", h("button.faint" + (own.sure === c.id ? ".warn" : ""), { onclick: () => { if (own.sure === c.id) { team("colleague.remove", { id: c.id }); own.sure = null; } else own.sure = c.id; again(); } }, T(own.sure === c.id ? "Really remove {0}?" : "Remove {0}", c.name))))
      : note(engines.length ? "No colleagues yet. Add one to hand over real project work." : "Set up one of the tools below to begin."),
    toolList(),
    S.teamProblem ? h("p.faint.warn", S.teamProblem) : null,
    card(toggle("Show the project in the island", null, "showIsland"),
      line("Dashboard animations", null, segs([["calm", "Calm"], ["lively", "Lively"], ["showy", "Showy"]], S.values.dashboardMotion, (v) => set("dashboardMotion", v))),
      toggle("Sound when a project is finished or needs you", null, "dashboardSounds")),
  ];
}

const spaced = (code) => code.match(code.length > 6 ? /.{1,4}/g : /.{1,3}/g).join(" ");
const step = (n, title, detail, ...act) => h("div", { style: { display: "flex", gap: "14px" } }, h("span.keycap", { style: { height: "28px", "line-height": "26px" } }, String(n)), h("div", heavy(title), h("p.faint", { style: { margin: "4px 0 8px", "font-size": "13px" } }, T(detail)), h("div.val", { style: { display: "flex", gap: "8px" } }, act)));

function tokenSteps(p) {
  const go = () => { if ((own.token || "").trim().length >= 20) { team("phone.setup", { secret: own.token.trim() }); own.token = ""; own.renew = false; again(); } };
  return [step(1, "Create a key at Cloudflare", "The page is filled in for you. Choose Continue to summary, then Create Token. If “Access: Service Tokens” is not in the list, add it with Edit.", btn("Open Cloudflare", () => post("link", { url: p.token_page }))),
    step(2, "Paste it here", "Colleo uses it once for the setup and does not keep it. You can delete it at Cloudflare afterwards.", text("token", "", go, { secret: true, hint: "Paste the key", width: 250 }), btn(own.renew ? "Update" : "Set up", go, "go"))];
}

function phone() {
  const p = S.phone;
  if (!p) return [note(S.team && S.team.unavailable ? S.team.unavailable : "Colleo is starting. This page fills in a moment."), S.status === "connected" ? null : btn("Start Colleo", () => post("connect"), "go")];
  if (p.state === "working") {
    if (!p.number) return [heavy(p.step || "Setting up"), note("This takes about a minute.")];
    return [heavy("Sign in in your browser. It shows this number:"), h("div", { style: { "font-size": "64px", "font-weight": "700" } }, p.number), note("If it shows another one, do not continue there."),
      h("div.val", btn("Open the page again", () => post("link", { url: p.link })), btn("Cancel", () => team("phone.cancel")))];
  }
  if (p.state === "needs") {
    const send = () => team("phone.setup", { email: own.email || "" });
    return [heavy(p.problem || "One more thing is needed."), p.needs === "account" ? h("div.val", (p.options || []).map((o) => btn(o.name, () => team("phone.setup", { account: o.id }))))
      : p.needs === "email" ? h("div.val", text("email", "", send, { hint: "you@example.com", width: 250, button: true }), btn("Continue", send, "go")) : p.needs === "token" ? tokenSteps(p)
        : h("div.val", p.link ? btn("Open Cloudflare", () => post("link", { url: p.link })) : null, btn("Try again", () => team("phone.setup"), "go"))];
  }
  if (p.state === "off" || own.renew) {
    if (own.renew) return [note("This Colleo brings a newer phone app. Your phones stay connected."), tokenSteps(p), btn("Not now", () => { own.renew = false; again(); })];
    if (own.mine) return [note("It runs in your own Cloudflare account, where a free plan is normally enough. Only you and the members of that account can sign in, and each device also needs a code from this Mac. Plans, chat and board pictures are copied there."), tokenSteps(p), btn("Back", () => { own.mine = false; again(); })];
    const place = (title, detail, b) => h("div.cardbox", { style: { padding: "16px" } }, heavy(title), h("p.faint", { style: { margin: "6px 0 12px", "font-size": "13px" } }, T(detail)), b);
    return [p.problem ? heavy(p.problem) : null, note("See your team's progress, answer questions, chat, draw and talk from your phone or iPad."),
      place("Your own server", "Free with most Cloudflare accounts. Takes about five minutes to set up.", btn("Set up my own", () => { own.mine = true; again(); }, "go")),
      place("Colleo's server", "Coming soon, for $4 a month. Sign in with Google, scan a code, done. Everything is sealed on this Mac, so the server cannot read it.", btn("Use Colleo's server", () => team("phone.hosted")))];
  }
  const ago = (t) => { const s = Date.now() / 1000 - t, f = new Intl.RelativeTimeFormat(document.documentElement.lang || "en", { numeric: "auto" }); return s < 3600 ? f.format(-Math.round(s / 60), "minute") : s < 86400 ? f.format(-Math.round(s / 3600), "hour") : f.format(-Math.round(s / 86400), "day"); };
  return [
    p.problem || !p.online ? heavy(p.problem || "This Mac is not connected to your phone server at the moment. It tries again by itself.") : null,
    p.code ? h("div", { style: { display: "flex", gap: "22px" } }, S.qr ? qr(S.qr) : null, h("div", heavy("1. Scan this with your phone or iPad"),
      h("p.faint", { style: { "font-size": "13px" } }, T(p.hosted ? "Sign in as {0}. On an iPhone or iPad, add the page to the Home Screen and open it there." : "Sign in with {0}, or with Cloudflare if you are a member of the account. On an iPhone or iPad, add the page to the Home Screen and open it there.", p.email || "")),
      heavy(p.hosted ? "2. If it asks, enter this code" : "2. Enter this code"), h("div", { style: { "font-size": "30px", "font-weight": "600", "user-select": "text", "-webkit-user-select": "text" } }, spaced(p.code)), note("It works once, for ten minutes.")))
      : h("div.val", btn(p.devices.length ? "Connect another" : "Connect a phone or iPad", () => team("phone.code"), "go", { disabled: !p.online }), p.outdated ? btn("Update the phone app…", () => { own.renew = true; again(); }) : null),
    p.devices.length ? card(p.devices.map((d) => h("div.line", h("span.what", `${d.name} ${d.id.slice(0, 4).toUpperCase()}`, h("small", (d.online ? T("Open now") : T("Last seen {0}", ago(d.seen))) + (d.push ? " · " + T("Gets notifications") : ""))), btn("Remove", () => team("phone.remove", { id: d.id }))))) : null,
    more("phone", card(
      flip("Phones may see this Mac's screen", "Only while you look at it. Your colleagues' own windows can always be watched.", p.screen, (ok) => team("phone.screen", { ok })),
      p.screen ? flip("Phones may control this Mac", "Your own mouse and keyboard, from a paired phone or iPad, after you tap Control there. Anyone holding that unlocked device can then do what you can do here.", p.control, (ok) => team("phone.control", { ok })) : null),
    !p.email ? null : p.hosted ? note("You use Colleo's server as {0}. What your phones see is sealed on this Mac first.", p.email)
      : p.url ? note("You sign in at {0} as {1}. Everyone in your Cloudflare account can sign in too, with their Cloudflare login, and needs a code from this Mac to connect a device.", p.url.replace("https://", ""), p.email) : null,
    p.hosted && p.url ? btn("Open my account page", () => post("link", { url: p.url + "/account" })) : null,
    own.off ? h("div.val", h("span.faint", h("b", T("Turn off the phone and iPad app?")), " ", p.hosted ? T("All phones are disconnected and what they saw is deleted from the server. Your plan goes on until you cancel it on your account page.")
      : T("All phones are disconnected and what they saw is deleted from the server. The empty server “{0}” stays in your Cloudflare account until you delete it there.", p.server || "colleo")), btn("Turn off", () => { own.off = false; team("phone.off"); }, "bad"), btn("Cancel", () => { own.off = false; again(); })) : btn("Turn off…", () => { own.off = true; again(); })),
  ];
}

function qr(rows) {
  const n = rows.length, c = h("canvas.qr", { "aria-label": T("Code with the address {0}", S.phone.url || "") });
  c.width = c.height = n * 6;
  const g = c.getContext("2d");
  g.fillStyle = "#fff"; g.fillRect(0, 0, n * 6, n * 6);
  g.fillStyle = "#000";
  rows.forEach((r, y) => [...r].forEach((x, i) => { if (x === "#") g.fillRect(i * 6, y * 6, 6, 6); }));
  return c;
}

const BRANCHES = [["person", "About you"], ["style", "How you like things"], ["tools", "Your apps and tools"], ["work", "Your work"], ["projects", "Projects"], ["people", "People"]];
function memory() {
  const facts = S.facts || [], of = (f) => f.path.split("/")[0], open_ = keep("branches", new Set());
  const all = [...BRANCHES, ["", "More"]].map(([b, title]) => [b, title, facts.filter((f) => (b ? of(f) === b : !BRANCHES.some(([x]) => x === of(f))))]).filter(([, , f]) => f.length);
  const save = (f, v) => { own.edit = null; delete own.fact; team("memory.save", { id: f.path, text: v }); again(); };
  const fact = (f) => h("div.fact", h("span.what", h("small", f.path.split("/").pop()), own.edit === f.id ? text("fact", f.value, (v) => save(f, v), { width: 380, button: true }) : h("div", f.value), f.evidence ? h("small", T("You said: “{0}”", f.evidence)) : null),
    h("button", { onclick: () => { if (own.edit === f.id) return save(f, "fact" in own ? own.fact : f.value); own.edit = f.id; delete own.fact; again(); } }, T(own.edit === f.id ? "Save" : "Edit")),
    h("button", { onclick: () => team("memory.forget", { id: String(f.id) }) }, T("Forget")));
  const branch = ([b, title, f]) => [h("button.branch" + (open_.has(b) ? ".open" : ""), { "aria-expanded": String(open_.has(b)), onclick: () => { if (!open_.delete(b)) open_.add(b); again(); } }, h("i", "▸"), h("span", T(title)), h("small.mono", String(f.length))), open_.has(b) ? f.map(fact) : null];
  return [card(toggle("Remember me", "Only from your own words, kept on this Mac. Colleo sees the names and opens a part when a task needs it.", "memory")),
    facts.length ? [h("div.cardbox.branches", all.map(branch)), h("button.faint" + (own.clear ? ".warn" : ""), { onclick: () => { if (own.clear) team("memory.clear"); own.clear = !own.clear; again(); } }, T(own.clear ? "Really forget everything?" : "Forget everything"))]
      : note("Nothing yet. Say something like “From now on, answer in German” while you give Colleo a task.")];
}

const ROLES = [["none", "Shared", "Colleo may work and show its notes here."], ["mine", "Only mine", "Agents never click, look or show anything here."], ["dashboard", "Dashboard", "Your team’s page and chat fill this screen."],
  ["wall", "Agents at work", "The windows agents work in, live and side by side."], ["control", "Tablet", "The tablet app, for touch and pen. A tablet you use as a second screen gets it by itself."]];
function screens() {
  const all = S.screens;
  return [note(all.length < 2 ? "You have one screen, so you and Colleo share it. Connect another one to give each its own purpose. All of this is optional." : "Give each screen a purpose, or leave them shared. Colleo remembers a screen when you connect it again."),
    all.length > 1 && S.sharedScreen ? h("p", { style: { margin: 0, "font-weight": "500" } }, T("No screen is shared, so agents work on {0}.", S.sharedScreen)) : null,
    all.map((s) => h("div.cardbox.screen", h("div", h("b", s.name), h("small.mono", `${s.w} × ${s.h}`)),
      all.length > 1 ? [segs(ROLES.map(([r, t]) => [r, t]), s.role, (r) => post("screen_role", { key: s.key, role: r })), note(ROLES.find(([r]) => r === s.role)[2])] : null))];
}

const KEYS = { escape: "Esc", return: "Return", delete: "Backspace", forwarddelete: "Delete", pageup: "Page Up", pagedown: "Page Down", left: "←", right: "→", up: "↑", down: "↓" };
const shown = (k) => k.split("+").map((p) => KEYS[p] || p[0].toUpperCase() + p.slice(1)).join(" + ");
const NAMES = { Space: "space", Enter: "return", Backspace: "delete", Delete: "forwarddelete", ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right", Tab: "tab", Home: "home", End: "end", PageUp: "pageup", PageDown: "pagedown",
  Minus: "-", Equal: "=", BracketLeft: "[", BracketRight: "]", Backslash: "\\", Semicolon: ";", Quote: "'", Comma: ",", Period: ".", Slash: "/", Backquote: "`" };
const COMBOS = ["talk", "open", "call", "walkie", "stop"];

// What is wrong with these keys, as {text, blocking}; null when nothing is (ShortcutRules).
function clash(combo, key) {
  const parts = combo.split("+"), last = parts[parts.length - 1], no = (...text) => ({ text: T(...text), blocking: true });
  if (last === "escape") return no("Esc is kept for stopping everything.");
  if (COMBOS.some((k) => k !== key && S.values[k] === combo)) return no("{0} is already a Colleo shortcut. Each one needs its own keys.", shown(combo));
  if (!parts.slice(0, -1).some((m) => m !== "shift") && !/^f\d+$/.test(last)) return no("Add Ctrl, Alt or Super so normal typing never triggers it.");
  const used = S.reserved[combo];
  return used ? no("{0} is used by this Mac for {1}.", shown(combo), T(used)) : null;
}

// The keys, "Change" to press others, "Remove" where an action may have none.
function recorder(key, clearable) {
  const v = S.values[key], waits = own.record === key, wrong = own.wrong && own.wrong.key === key ? own.wrong : v ? clash(v, key) : null;
  return h("span.recorder", h("span.val", h("span.keycap" + (waits ? ".wait" : ""), { "data-key": "record-" + key }, waits ? T("Press keys") : v ? shown(v) : T("None")),
    btn(waits ? "Cancel" : "Change", () => { own.record = waits ? null : key; own.wrong = null; again(); }), clearable && v && !waits ? btn("Remove", () => { own.wrong = null; set(key, ""); }) : null), wrong ? h("small.warn", wrong.text) : null);
}
document.addEventListener("keydown", (e) => {
  if (!own.record) { if (e.key === "Escape" && PAGE !== "setup") post("close"); return; }
  e.preventDefault();
  if (["Control", "Alt", "Shift", "Meta", "Super", "OS", "AltGraph", "Dead", "Process"].includes(e.key)) return;
  const key = own.record, c = e.code, name = NAMES[c] || (/^Key[A-Z]$|^Digit\d$/.test(c) ? c.slice(-1).toLowerCase() : e.key.toLowerCase());
  const mods = [e.ctrlKey && "ctrl", e.altKey && "alt", e.shiftKey && "shift", (e.metaKey || e.getModifierState("Super")) && "super"].filter(Boolean);
  own.record = null;
  if (name !== "escape" || mods.length) {
    const combo = [...mods, name].join("+"), wrong = clash(combo, key);
    own.wrong = wrong && { ...wrong, key };
    if (!wrong) set(key, combo);
  }
  again();
});

function shortcuts() {
  return [card(line("Push to talk (hold)", null, recorder("talk")), line("Open the Colleo bar", null, recorder("open", true)),
    line("Emergency stop", null, S.stopKey ? h("span.keycap", S.stopKey) : [h("span.keycap", "Esc"), h("span.keycap", "Esc")]),
    line("Start or end a call", null, recorder("call", true)), line("Walkie-talkie to your team (hold)", null, recorder("walkie", true)), line("Alternate stop", null, recorder("stop", true))),
  S.shortcutNote ? h("p.faint.warn", T(S.shortcutNote)) : null,
  note(S.stopKey ? "On this desktop {0} stops everything: it does not let apps watch for Esc." : "Double-Esc always stops everything. The shortcuts of your desktop are skipped automatically.", S.stopKey || ""),
  S.values.talk !== "ctrl+space" ? h("div", btn("Restore Ctrl + Space", () => set("talk", "ctrl+space"))) : null];
}

const PANE = { general, model, safety, colleagues, phone, memory, screens, shortcuts };

function settings(s) {
  const pane = keep("pane", s.pane || "general"), rare = PANES.findIndex(([p]) => p === pane) > 4 || own.rare;
  const row = ([id, title]) => h("button" + (id === pane ? ".on" : ""), { onclick: () => { own.pane = id; post("pane", { id }); again(); } }, icon[ICONS[id]](), T(title));
  const [, title, sub] = PANES.find(([p]) => p === pane);
  return [
    h("div.side", h("div.brand", h("img", { src: "colleo://ui/icon.svg", alt: "" }), h("span", h("b", "Colleo"), h("small", T(STATUS[s.status])))),
      h("nav", PANES.slice(0, 5).map(row), h("button", { style: { color: "var(--w-ink2)" }, onclick: () => { own.rare = !rare; again(); } }, icon.chevron(), T("More")), rare ? PANES.slice(5).map(row) : null),
      h("div.foot", h("button", { onclick: () => post("setup") }, icon.again(), T("Setup wizard…")), h("small", T("Version {0}", s.version)))),
    h("div.detail", h("header", h("h1", T(title)), h("p", T(sub))), h("div.panes", PANE[pane]())),
  ];
}

// ---- history

const CLOCKS = [["see", "See", "var(--ink3)"], ["send", "Send", "color-mix(in srgb, var(--ink3) 50%, transparent)"], ["think", "Think", "var(--canopy)"], ["act", "Act", "var(--canopy-hi)"], ["app", "App", "var(--sky)"], ["check", "Check", "color-mix(in srgb, var(--sky) 45%, transparent)"]];
const say = (x) => (x.detail ? T(x.text, x.detail) : T(x.text));
const total = (x) => (x.clock ? CLOCKS.reduce((n, [k]) => n + (x.clock[k] || 0), 0) : 0);

const lasted = (n) => (n < 10 ? `${n.toFixed(1)} s` : n < 60 ? `${Math.round(n)} s` : n < 3600 ? `${Math.round(n / 60)} min` : `${Math.round(n / 3600)} h`);
const landed = (state) => h("i.landed." + state, state === "active" ? null : state === "done" ? "✓" : "✕");

function history(s) {
  const find = (own.find || "").trim().toLowerCase(), all = s.tasks.filter((t) => t.title.toLowerCase().includes(find)), here = document.documentElement.lang || "en";
  const date = (t) => new Date(t.started * 1000), day = (t) => { const now = new Date(), y = new Date(); y.setDate(now.getDate() - 1); return date(t).toDateString() === now.toDateString() ? "Today" : date(t).toDateString() === y.toDateString() ? "Yesterday" : "Earlier"; };
  const when = (t) => (day(t) === "Earlier" ? date(t).toLocaleDateString(here, { day: "numeric", month: "short" }) : T(day(t)));
  const time = (t) => date(t).toLocaleTimeString(here, { hour: "numeric", minute: "2-digit" });
  const t = all.find((x) => x.run === own.run) || all.find((x) => x.state !== "active") || all[0];
  const long = (x) => (x.ended || Date.now() / 1000) - x.started, clock = (x, k) => (x.clock || {})[k] || 0;
  const wide = t ? Math.max(1, ...t.steps.map(total)) : 1, waited = t ? t.steps.reduce((n, x) => n + (x.waited || 0), 0) : 0;
  const part = (x, k, color) => { const n = clock(x, k), held = k === "act" ? Math.min(n, x.waited || 0) : 0, w = (ms) => ({ width: `${(ms / wide) * 100}%` });
    return n ? [h("i", { style: { ...w(n - held), background: color, "min-width": "1.5px" } }), held ? h("i.held", { style: w(held) }) : null] : null; };
  return [
    h("div.past", h("input.field", { "data-key": "find", placeholder: T("Search tasks"), "aria-label": T("Search tasks"), value: own.find || "", oninput: (e) => { own.find = e.target.value; again(); } }),
      h("div.list", ["Today", "Yesterday", "Earlier"].map((d) => { const some = all.filter((x) => day(x) === d); return some.length ? [h("h2", T(d)), some.map((x) => h("button.task" + (x === t ? ".on" : ""), { onclick: () => { own.run = x.run; again(); } }, landed(x.state === "active" || x.state === "done" ? x.state : "failed"), h("span", h("b", x.title), h("small", time(x))), h("span.mono", lasted(long(x)))))] : null; }))),
    t ? h("div.detail.done", h("div.panes", h("header", h("h1", t.title), h("p", `${when(t)} ${time(t)} · ${T({ "dry-run": "Dry-run", background: "Background", drive: "Drive", guide: "Guide" }[t.mode] || t.mode)} · ${T("{0} actions", t.steps.length)} · ${long(t).toFixed(1)} s` + (waited ? T(", {0} s of it waiting for you", (waited / 1000).toFixed(1)) : ""))),
      t.notes.length ? h("div.sunken", t.notes.join(" ")) : null,
      h("div.clocks", { "aria-hidden": "true" }, CLOCKS.map(([, name, color]) => h("span", h("i", { style: { background: color } }), T(name))), h("span", h("i.held"), T("Waited for you"))),
      h("div", t.steps.map((x, i) => h("div.action", { role: "group", "aria-label": T("Action {0}, {1}, {2} seconds: think {3} milliseconds, act {4}", i + 1, say(x), (total(x) / 1000).toFixed(1), Math.round(clock(x, "think")), Math.round(clock(x, "act"))) },
        h("span.mono.faint", String(i + 1)), h("span.what", h("span.mono", x.line), h("small", say(x))), h("b." + x.state, x.state === "done" ? "✓" : x.state === "failed" ? "✕" : "…"),
        h("span.six", { title: CLOCKS.map(([k, n]) => `${T(n)} ${Math.round(clock(x, k))} ms`).join("  ") }, h("span", CLOCKS.map(([k, , color]) => part(x, k, color))), x.waited ? h("small", T("waited {0} s for you", (x.waited / 1000).toFixed(1))) : null),
        h("span.mono.sum", `${(total(x) / 1000).toFixed(2)} s`)))),
      h("div.val", btn("Replay in Dry-run", () => post("replay", { run: t.run })), btn("Copy log", () => post("copy", { text: t.steps.map((x) => `${x.line}\t${(total(x) / 1000).toFixed(2)} s`).join("\n") })))))
      : h("div.empty", T(find ? "No tasks match your search" : "No tasks yet")),
  ];
}

// Once, before any picture is sent, and again when somebody new would get one (ShareView.swift).
function disclosure(s) {
  const app = s.values.captureMode === "app", c = s.consent;
  return [h("header", h("img", { src: "colleo://ui/icon.svg", alt: "" }), h("h1", T("Before Colleo starts"))),
    h("p.selectable", s.disclosure), c && c.added && c.added !== c.recipients ? h("p", h("b", T("New since you last agreed: {0}.", c.added))) : null,
    app ? [h("div.val", h("span.faint", T("App to share")), h("select.field", { "aria-label": T("App to share in Private mode"), style: { width: "200px" }, onchange: (e) => set("privateApp", e.target.value) },
      h("option", { value: "" }, T("Pick an app")), [...new Set([s.values.privateApp, ...s.apps])].filter(Boolean).map((a) => h("option", { value: a, selected: a === s.values.privateApp }, a)))), h("p.faint", s.sharing)]
      : note("Private mode sends only the windows of one app you pick."),
    h("div.val", btn("I understand", () => post("agree", { ok: true }), "go", { disabled: !c }), small(app ? "Share the whole screen" : "Use Private mode instead", () => set("captureMode", app ? "screen" : "app")))];
}

render = (s) => {
  const next = JSON.stringify([s, own]);
  if (next === shape) return;
  shape = next;
  const at = document.activeElement, key = at && at.dataset && at.dataset.key, from = key && at.selectionStart;
  const scroll = [...document.querySelectorAll(".panes, .mid, .list")].map((e) => e.scrollTop);
  root.classList.toggle("setup", PAGE === "setup");
  root.classList.toggle("before", PAGE === "disclosure");
  root.replaceChildren(...{ settings, setup, history, disclosure }[PAGE](s).flat(9).filter(Boolean));
  if (PAGE === "disclosure") { const last = root.lastElementChild.getBoundingClientRect(); post("fit", { h: Math.ceil(last.bottom + 28) }); }
  const lists = document.querySelectorAll(".panes, .mid, .list");
  if (own.pane === own.shownPane) scroll.forEach((y, i) => { if (lists[i]) lists[i].scrollTop = y; });
  own.shownPane = own.pane;
  shape = JSON.stringify([s, own]);
  const e = key && document.querySelector(`[data-key="${CSS.escape(key)}"]`);
  if (e) { e.focus(); if (from !== null && e.setSelectionRange) e.setSelectionRange(from, from); }
};
window.pane = (id) => { own.pane = id; if (S) again(); };
