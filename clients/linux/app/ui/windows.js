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

const card = (...kids) => h("div.cardbox", kids);
const sect = (title, ...kids) => h("section.sect", h("h2", T(title)), kids);
const line = (title, detail, ...val) => h("div.line", h("span.what", T(title), detail ? h("small", T(detail)) : null), h("span.val", val));
const btn = (title, act, kind = "", o = {}) => h("button.btn" + (kind ? "." + kind : ""), { onclick: act, ...o }, T(title));
const tag = (on, yes, no) => h("span.tagged" + (on ? ".on" : ""), on ? "✓ " : "", T(on ? yes : no));
const note = (text, ...parts) => h("p.faint", T(text, ...parts));
const heavy = (text) => h("b", { style: { "font-size": "15px" } }, T(text));

function flip(title, detail, on, act) {
  return h("button.line", { role: "switch", "aria-checked": String(on), style: { width: "100%" }, onclick: () => act(!on) },
    h("span.what", T(title), detail ? h("small", T(detail)) : null), h("span.switch" + (on ? ".on" : "")));
}
const toggle = (title, detail, key) => flip(title, detail, S.values[key], (on) => set(key, on));

function segs(options, value, act, why) {
  return h("span.segs", { role: "group" }, options.map(([v, title]) => h("button" + (v === value ? ".on" : ""), { disabled: !!(why && why[v]), title: (why && why[v]) || null, "aria-pressed": String(v === value), onclick: () => act(v) }, T(title))));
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
    card(line(`${v.provider} · ${v.model}`, STATUS[S.status], btn("Change…", () => { own.pane = "model"; again(); }))),
    sect("Control", card(
      line("Input mode", null, segs(MODES, v.mode, (m) => set("mode", m), v.driveConsent ? null : { drive: T("Turn on Allow Drive mode in Safety & Privacy first") })),
      line("Speed", null, h("small.faint", T("Careful")), h("input", { type: "range", min: "0", max: "1", step: "0.5", value: String(v.speed), "aria-label": T("Speed"), onchange: (e) => set("speed", Number(e.target.value)) }), h("small.faint", T("Fast"))),
      flip("Open Colleo at login", null, S.login, (on) => post("login", { on })),
      line("Language", null, menu([["", T("Same as this Mac")], ...S.languages], v.language, (c) => set("language", c))))),
    more("general",
      card(toggle("Draw guidance on screen", "Arrows, highlights, and notes. Esc clears them.", "drawingOn"), toggle("Return focus after sending", null, "dismissOnSubmit"), toggle("Show the companion", "The small pointer that shows where Colleo works.", "showCompanion")),
      sect("Work plans", card(toggle("Start plans by themselves", "Off: a plan waits for you. Risky steps ask either way.", "planAutoAccept"),
        v.planAutoAccept ? line("Time to review", null, stepper(v.planAutoSeconds, "s", 3, 120, 1, (n) => set("planAutoSeconds", n))) : null,
        toggle("Show the progress note", "A sticky note at the top right while a plan runs.", "showPlanNote"))),
      sect("Preview, updates & help", card(toggle("Show a live preview", "A small window with the app Colleo works in.", "showPreview"),
        line("Updates", S.update ? S.update.note : null, btn(S.update && S.update.link ? "Get the update" : "Check for updates", () => post("update"))),
        line("What you asked before", null, btn("Open history", () => post("history"))),
        line("Diagnostics", null, S.reported ? h("small.faint", T("Copied")) : null, btn("Copy report", () => post("report")))))),
  ];
}

const ok = (cli) => S.accounts[cli] === "signed-in";
const small = (title, act, o) => h("button.linkish", { onclick: act, ...o }, T(title));
const spin = () => h("i.spin", { "aria-hidden": "true" });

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

const TOOLS = [["claude", "Claude Code", "Claude account"], ["codex", "Codex", "ChatGPT account"], ["antigravity", "AGY", "Google account"]];
// One line for each coding tool: ready, or the one button that gets it ready.
function toolList() {
  if (!own.looked) { own.looked = true; post("accounts"); }
  return [card(TOOLS.map(([cli, name, account]) => {
    const at = S.accounts[cli], busy = S.settingUp === cli, needs = { missing: "Set up", "signed-out": "Sign in" }[at];
    const say = busy ? T("Finish in the Terminal window that opened. Colleo notices when it is done.") : T(at === "missing" ? "Works with your {0}. Not on this Mac yet." : at === "signed-out" ? "Sign in with your {0}." : "Works with your {0}.", T(account));
    return h("div.line", h("span.what", name, h("small", say)), h("span.val", busy ? [spin(), small("Cancel", () => post("tool_cancel"))] : !at ? h("small.faint", T("Checking")) : needs ? btn(needs, () => post("tool", { cli }), "", { disabled: !!S.settingUp, title: T("Opens Terminal, where {0} is installed if needed and signs you in", name) }) : tag(true, "Ready")));
  })), S.setupProblem ? h("p.faint.warn", S.setupProblem) : null];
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
  const step = (sign, title, on, act) => h("button.step", { "aria-label": title, title, disabled: !on, onclick: act }, sign);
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
    return h("div.line", h("span.what", m.name, h("small" + (bad ? ".warn" : ""), bad ? m.state.slice(8) : T(m.what))), h("span.val",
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

function safety() {
  const v = S.values;
  return [
    sect("Approval mode", card(line("Action mode", null, segs([[true, "Permission (asks)"], [false, "Auto (runs)"]], v.confirmRisky, (x) => set("confirmRisky", x))))),
    sect("Permissions", card(S.permissions.map((p) => line(p.name, p.why, tag(p.ok, "Allowed", "Not yet"), p.act ? btn(p.act, () => post("permission", { id: p.id }), p.ok ? "" : "go") : null)))),
    more("safety",
      card(line("Wait for my answer", null, stepper(v.countdown, "s", 30, 120, 30, (n) => set("countdown", n))),
        toggle("Allow Drive mode", "Uses your real pointer & keyboard. Press Esc twice to stop.", "driveConsent")),
      sect("Screen sharing & memory", card(
        line("Share", null, segs([["screen", "Whole screen"], ["app", "One app"]], v.captureMode, (x) => set("captureMode", x))),
        v.captureMode === "app" ? line("App", null, menu([["", T("Pick an app")], ...[...new Set([v.privateApp, ...S.apps])].filter(Boolean).map((a) => [a, a])], v.privateApp, (a) => set("privateApp", a))) : null,
        toggle("Remember recent tasks", null, "memory"),
        S.memory.tasks.length || S.memory.preferences.length ? h("div.line", h("span.what", T("{0} saved tasks", S.memory.tasks.length)), btn("Clear", () => post("forget"))) : null))),
    S.recipients ? note("Data goes to {0}", S.recipients) : null,
  ];
}

const ENGINES = [["claude", "Claude Code"], ["agy", "AGY"], ["codex", "Codex"]];
const TINTS = { coral: "#ff7246", blue: "#5e9bff", green: "#2fb981", violet: "#9a7bff", amber: "#f2a93b", teal: "#2ab3c0", pink: "#f0709f", slate: "#8390a6" };
const face = (c, size = 38) => h("span.face", { style: { width: `${size}px`, height: `${size}px`, background: TINTS[c] || TINTS.slate, display: "inline-block" } });

function colleagues() {
  const all = (S.team && S.team.colleagues) || [], engines = (S.team && S.team.engines) || [];
  if (S.status !== "connected") return [note("Your team starts with Colleo. Connect first."), btn("Start Colleo", () => post("connect"), "go")];
  if (S.team && S.team.unavailable) return [note(S.team.unavailable)];
  const c = all.find((x) => x.id === own.picked) || all[0];
  const save = (o) => team("colleague.save", { colleague: { id: c.id, name: c.name, ...o } });
  const free = ["Mia", "Theo", "Ines", "Noah", "Lena", "Kai", "Ada", "Sam"].find((n) => !all.some((x) => x.name === n)) || "Alex";
  return [
    h("div", { style: { display: "flex", gap: "6px", "flex-wrap": "wrap" } },
      all.map((x) => h("button", { style: { width: "66px", height: "74px", "border-radius": "12px", background: x === c ? "var(--card-on)" : "none" }, onclick: () => { own.picked = x.id; again(); } }, face(x.color), h("div", { style: { "font-size": "12px" } }, x.name))),
      all.length < 8 && engines.length ? h("button", { style: { width: "66px", height: "74px" }, title: T("Add a colleague"), onclick: () => team("colleague.save", { colleague: { name: free, role: "", engine: engines[0] } }) }, h("div", { style: { "font-size": "24px" } }, "+"), h("div", { style: { "font-size": "12px" } }, T("Add"))) : null),
    c ? card(
      line("Name", null, text("name-" + c.id, c.name, (v) => { delete own["name-" + c.id]; if (v.trim()) save({ name: v.trim() }); })),
      line("Good at", null, text("role-" + c.id, c.role || "", (v) => { delete own["role-" + c.id]; save({ role: v }); }, { hint: "For example design and front end", width: 260 })),
      line("Colour", null, Object.keys(TINTS).map((n) => h("button", { title: n, style: { "border-radius": "50%", padding: "2px", border: `1.5px solid ${c.color === n ? "var(--w-ink)" : "transparent"}`, "line-height": "0" }, onclick: () => save({ color: n }) }, face(n, 18)))),
      line("Works with", null, segs(ENGINES, c.engine, (e) => save({ engine: e, model: "" }), Object.fromEntries(ENGINES.filter(([e]) => !engines.includes(e)).map(([e]) => [e, T("Not installed on this Mac")])))),
      h("div.line", h("p.faint", T("{0} reads the project folder and sends what the work needs to {1}, through your own account.", c.name, { claude: "Anthropic", agy: "Google", codex: "OpenAI" }[c.engine] || ""))),
      line("May take the whole screen", null, menu([["ask", T("Asks every time")], ["allow", T("Always")], ["never", T("Never")]], c.screen || "ask", (x) => save({ screen: x }))),
      h("div.line", h("button.faint" + (own.sure === c.id ? ".warn" : ""), { onclick: () => { if (own.sure === c.id) { team("colleague.remove", { id: c.id }); own.sure = null; } else own.sure = c.id; again(); } }, T(own.sure === c.id ? "Really remove {0}?" : "Remove {0}", c.name))))
      : note(engines.length ? "No colleagues yet. Add one to hand over real project work." : "Set up one of the tools below to begin."),
    toolList(),
    card(toggle("Sound when a project is finished or needs you", null, "teamSounds"), line("Your team", null, btn("Open", () => post("team_window"), "go"))),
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
    p.hosted && p.url ? btn("Open my account page", () => post("link", { url: p.url + "/account" })) : null,
    own.off ? h("div.val", h("span.faint", T("All phones are disconnected and what they saw is deleted from the server.")), btn("Turn off", () => { own.off = false; team("phone.off"); }, "bad"), btn("Cancel", () => { own.off = false; again(); })) : btn("Turn off…", () => { own.off = true; again(); })),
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
  const facts = S.facts || [], in_ = (b) => facts.filter((f) => f.path.split("/")[0] === b);
  const others = facts.filter((f) => !BRANCHES.some(([b]) => f.path.split("/")[0] === b));
  const branch = (title, all) => all.length ? card(h("div.line", h("span.what", T(title)), String(all.length)), all.map((f) => h("div.line", h("span.what", { style: { "font-weight": "400" } }, h("small", f.path.split("/").pop()), own.edit === f.id ? text("fact", f.value, (v) => { own.edit = null; delete own.fact; team("memory.save", { id: f.path, text: v }); again(); }, { width: 330 }) : f.value, f.evidence ? h("small", T("You said: “{0}”", f.evidence)) : null),
    h("span.val", btn("Edit", () => { own.edit = f.id; delete own.fact; again(); }), btn("Forget", () => team("memory.forget", { id: f.path })))))) : null;
  return [card(toggle("Remember me", "Only from your own words, kept on this Mac. Colleo sees the names and opens a part when a task needs it.", "memory")),
    facts.length ? [BRANCHES.map(([b, title]) => branch(title, in_(b))), branch("More", others), h("button.faint" + (own.clear ? ".warn" : ""), { onclick: () => { if (own.clear) team("memory.clear"); own.clear = !own.clear; again(); } }, T(own.clear ? "Really forget everything?" : "Forget everything"))]
      : note("Nothing yet. Say something like “From now on, answer in German” while you give Colleo a task.")];
}

function screens() {
  return [card(S.screens.map((s, i) => line(s.name, `${s.w} × ${s.h}`, s.primary ? tag(true, "Main screen") : null, h("span.keycap", String(i + 1))))),
    card(line("Show your team on another screen", S.screens.length > 1 ? null : "Connect a second screen to use this.", btn("Open", () => post("team_window", { screen: true }), "", { disabled: S.screens.length < 2 })))];
}

const KEYS = { escape: "Esc", return: "Return", delete: "Backspace", forwarddelete: "Delete", pageup: "Page Up", pagedown: "Page Down", left: "←", right: "→", up: "↑", down: "↓" };
const shown = (k) => k.split("+").map((p) => KEYS[p] || p[0].toUpperCase() + p.slice(1)).join(" + ");
const NAMES = { Space: "space", Enter: "return", Backspace: "delete", Delete: "forwarddelete", ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right", Tab: "tab", Home: "home", End: "end", PageUp: "pageup", PageDown: "pagedown",
  Minus: "-", Equal: "=", BracketLeft: "[", BracketRight: "]", Backslash: "\\", Semicolon: ";", Quote: "'", Comma: ",", Period: ".", Slash: "/", Backquote: "`" };
const COMBOS = ["talk", "open", "call", "walkie", "stop"];

// What is wrong with these keys, as {text, blocking}; null when nothing is (ShortcutRules).
function clash(combo, key) {
  const parts = combo.split("+"), last = parts[parts.length - 1], no = (...text) => ({ text: T(...text), blocking: true });
  if (last === "escape") return no("Esc is kept for stopping: Esc twice always stops everything.");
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

// ---- setup

const STEPS = ["agent", "share", "permissions", "voice", "team", "practice"];
const COPY = {
  agent: ["Pick your agent", "It plans every step. Use an account already on this Mac, or set one up."],
  share: ["What is sent, and to whom", "Nothing leaves your Mac until you agree."],
  permissions: ["Let Colleo see, hear and act", "What this computer allows. Each button opens the right place."],
  voice: ["Talk to it", "Pick a speech model to keep your voice on this Mac. Answers appear written on screen."],
  team: ["Meet your team", "Colleagues do the real project work. Set them up one by one; one is enough to start."],
  practice: ["Try it safely", "Optional. A dry run on your own screen: Colleo plans and shows, and clicks nothing."],
};

const SETUP = {
  agent() {
    const v = S.values, p = provider(), manual = keep("manual", !["ChatGPT plan", "Demo"].includes(v.provider));
    const choice = (name, detail, on, act) => h("button.choice" + (on ? ".on" : ""), { onclick: act }, h("b", name), h("small", detail));
    return [
      h("div.choices", choice("ChatGPT plan", S.signText.codex, v.provider === "ChatGPT plan", () => { own.manual = false; set("provider", "ChatGPT plan"); }),
        choice(T("Configure manually"), T("An API key, kept in your keyring, or a model running on this Mac"), manual, () => { own.manual = true; if (onPlan() || p.vendor === "fake") set("provider", "OpenRouter"); again(); })),
      onPlan() ? card(plan("codex")) : null,
      manual ? card(line("Service", null, menu(S.providers.filter((x) => !["chatgpt", "fake"].includes(x.vendor)).map((x) => [x.name, x.name]), v.provider, (x) => { delete own.model; set("provider", x); }), p.where ? btn("Get a key", () => post("link", { url: "https://" + p.where })) : null),
        p.key ? h("div.line", h("span.what", T("{0} API key", p.name)), keyRow(p.key, "Paste the key")) : null, line("Model", null, text("model", v.model, (m) => { delete own.model; set("model", m.trim()); }, { mono: true, width: 260 })),
        p.key ? h("div.line", h("p.faint", T("Kept as {0} in your login keyring.", p.key))) : null) : null,
      h("button.more", { onclick: () => { own.manual = false; set("provider", "Demo"); } }, (v.provider === "Demo" ? "✓ " : "") + T("Just looking? Use the Demo model")),
      v.provider === "Demo" ? note("Demo runs on this Mac and never acts. It shows a plan and where it would act. Pick a real model to get work done.") : null,
    ];
  },
  share() {
    const v = S.values;
    return [card(h("div", { style: { padding: "16px", "font-size": "14px", "line-height": "1.5" } }, S.disclosure)),
      card(line("Share", null, segs([["screen", "Whole screen"], ["app", "One app"]], v.captureMode, (x) => set("captureMode", x))),
        v.captureMode === "app" ? line("App to share", "Only this app's windows are sent. The rest is blacked out.", menu([["", T("Pick an app")], ...[...new Set([v.privateApp, ...S.apps])].filter(Boolean).map((a) => [a, a])], v.privateApp, (a) => set("privateApp", a))) : null),
      note("The brain says again who receives your data when it connects, and nothing is sent before you answer.")];
  },
  permissions: () => [card(S.permissions.map((p) => line(p.name, p.why, tag(p.ok, "Allowed", "Not yet"), p.act ? btn(p.act, () => post("permission", { id: p.id }), p.ok ? "" : "go") : null)))],
  voice: () => [sect("Speech to text", card(speech())), card(line("Microphone", null, menu([["", T("System default")], ...S.microphones.map((m) => [m.id, m.name])], S.values.microphone, (m) => set("microphone", m))), toggle("Speak replies out loud", null, "voiceOn")),
    card(h("div.line", h("span.what", T("Hold")), h("span.keycap", shown(S.values.talk)), h("small.faint", T("Or press")), h("span.keycap", shown(S.values.open || "ctrl+space"))))],
  team: () => [toolList(), note("Colleo only asks each tool whether it is signed in. It never opens their sign-in files.")],
  practice() {
    const v = S.values;
    return [card(h("div.line", h("span.what", T("Or try “{0}” on your screen", "scroll down"), h("small", T("Dry run: Colleo looks and plans on your real screen, and clicks nothing. Uses the model you picked."))), btn("Show me", () => post("practice"), "go"))),
      card(line("Mode", null, segs([["background", "Background: acts for you"], ["guide", "Guide: points, you click"]], v.mode, (m) => set("mode", m))),
        h("div.line", S.stopKey ? h("span.keycap", S.stopKey) : [h("span.keycap", "Esc"), h("span.keycap", "Esc")], h("span.what", T(S.stopKey ? "Press it to stop everything, any time." : "Press Esc twice to stop everything, any time."))),
        h("div.line", h("span.what", T(v.confirmRisky ? "It asks first before sends, deletes, purchases, payments and passwords." : "Auto mode is on: it works without asking. To approve sends, deletes and payments first, choose Permission in Settings > Safety.")))),
      card(flip("Open Colleo at login", null, S.login, (on) => post("login", { on })), toggle("Remember my recent tasks", "Kept on this Mac. A short summary goes with each request.", "memory"))];
  },
};

function setup() {
  const at = STEPS.indexOf(S.values.onboardingStep) < 0 ? 0 : STEPS.indexOf(S.values.onboardingStep), id = STEPS[at];
  const go = (n) => (n >= STEPS.length ? post("setup_done") : set("onboardingStep", STEPS[n]));
  const last = at === STEPS.length - 1;
  const missing = id === "agent" && !!provider().key && !S.keys.includes(provider().key);
  return [
    h("div.top", h("img", { src: "colleo://ui/icon.svg", alt: "" }), h("h1", T(COPY[id][0])), h("p", T(COPY[id][1]))),
    h("div.mid", SETUP[id]()),
    h("div.end", at ? btn("Back", () => go(at - 1)) : h("span", { style: { width: "70px" } }), h("span.dots", STEPS.map((_, i) => h("i" + (i === at ? ".on" : "")))),
      ["agent", "voice", "team"].includes(id) ? btn("Skip", () => go(at + 1)) : null, btn(id === "share" ? "I understand" : last ? "Done" : "Continue", () => go(at + 1), "go", { disabled: missing })),
  ];
}

// ---- history

const CLOCKS = [["see", "See", "var(--ink3)"], ["send", "Send", "color-mix(in srgb, var(--ink3) 50%, transparent)"], ["think", "Think", "var(--canopy)"], ["act", "Act", "var(--canopy-hi)"], ["app", "App", "var(--sky)"], ["check", "Check", "color-mix(in srgb, var(--sky) 45%, transparent)"]];
const say = (x) => (x.detail ? T(x.text, x.detail) : T(x.text));
const total = (x) => (x.clock ? CLOCKS.reduce((n, [k]) => n + (x.clock[k] || 0), 0) : 0);

function history(s) {
  const find = (own.find || "").toLowerCase(), all = s.tasks.filter((t) => t.title.toLowerCase().includes(find));
  const day = (t) => { const d = new Date(t.started * 1000), now = new Date(), y = new Date(now - 864e5); return d.toDateString() === now.toDateString() ? "Today" : d.toDateString() === y.toDateString() ? "Yesterday" : "Earlier"; };
  const time = (t) => new Date(t.started * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const t = all.find((x) => x.run === own.run) || all[0];
  const long = (x) => (x.ended || Date.now() / 1000) - x.started;
  const wide = t ? Math.max(1, ...t.steps.map(total)) : 1;
  return [
    h("div.past", h("input.field", { "data-key": "find", placeholder: T("Search tasks"), value: own.find || "", oninput: (e) => { own.find = e.target.value; again(); } }),
      h("div.list", ["Today", "Yesterday", "Earlier"].map((d) => { const some = all.filter((x) => day(x) === d); return some.length ? [h("h2", T(d)), some.map((x) => h("button" + (x === t ? ".on" : ""), { onclick: () => { own.run = x.run; again(); } }, h("b", (x.state === "done" ? "✓ " : x.state === "active" ? "● " : "✕ ") + x.title), h("small", `${time(x)} · ${since(long(x))}`)))] : null; }))),
    t ? h("div.detail", h("header", h("h1", t.title), h("p", `${T(day(t))} ${time(t)} · ${T({ "dry-run": "Dry-run", background: "Background", drive: "Drive", guide: "Guide" }[t.mode] || t.mode)} · ${t.steps.length} · ${since(long(t))}`)),
      h("div.panes", t.notes.length ? h("div.cardbox", { style: { padding: "12px" } }, markdown(t.notes.join("\n"))) : null,
        h("div.clocks", CLOCKS.map(([, name, color]) => h("span", h("i", { style: { display: "inline-block", width: "8px", height: "8px", "border-radius": "2px", background: color, "margin-right": "4px" } }), T(name))), h("span", h("i", { style: { display: "inline-block", width: "8px", height: "8px", background: "var(--hold)", "margin-right": "4px" } }), T("Waited for you"))),
        card(t.steps.map((x, i) => h("div.line", h("span.mono.faint", String(i + 1)), h("span.what", say(x), h("small.mono", x.line)), h("span" + (x.state === "failed" ? ".warn" : ""), x.state === "done" ? "✓" : x.state === "failed" ? "✕" : "…"),
          h("span", { style: { width: "200px" }, title: CLOCKS.map(([k, n]) => `${T(n)} ${Math.round((x.clock || {})[k] || 0)} ms`).join("  ") }, h("span", { style: { display: "flex", gap: "1px", height: "10px" } }, CLOCKS.map(([k, , color]) => h("i", { style: { width: `${(((x.clock || {})[k] || 0) / wide) * 100}%`, background: color, "border-radius": "2px" } }))), x.waited ? h("small", { style: { color: "var(--hold)", "font-size": "10px" } }, T("waited {0} s for you", (x.waited / 1000).toFixed(1))) : null),
          h("span.mono", `${(total(x) / 1000).toFixed(2)} s`)))),
        h("div.val", { style: { display: "flex", gap: "8px" } }, btn("Replay in Dry-run", () => post("replay", { run: t.run })), btn("Copy log", () => post("copy", { text: t.steps.map((x) => `${x.line}\t${(total(x) / 1000).toFixed(2)} s`).join("\n") })), h("span", { style: { flex: 1 } }), btn("Clear history", () => post("history_clear")))))
      : h("div.empty", T("No tasks yet")),
  ];
}

render = (s) => {
  const next = JSON.stringify([s, own]);
  if (next === shape) return;
  shape = next;
  const at = document.activeElement, key = at && at.dataset && at.dataset.key, from = key && at.selectionStart;
  const scroll = [...document.querySelectorAll(".panes, .mid, .list")].map((e) => e.scrollTop);
  root.classList.toggle("setup", PAGE === "setup");
  root.replaceChildren(...{ settings, setup, history }[PAGE](s).flat(9).filter(Boolean));
  const lists = document.querySelectorAll(".panes, .mid, .list");
  if (own.pane === own.shownPane) scroll.forEach((y, i) => { if (lists[i]) lists[i].scrollTop = y; });
  own.shownPane = own.pane;
  const e = key && document.querySelector(`[data-key="${CSS.escape(key)}"]`);
  if (e) { e.focus(); if (from !== null && e.setSelectionRange) e.setSelectionRange(from, from); }
};
window.pane = (id) => { own.pane = id; if (S) again(); };
