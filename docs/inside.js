// What Colleo does and what it needs, under the first screen. Every feature is acted out by the same orbs.
(() => {
const box = $(".inside"), put = (tag, cls, ...kids) => { const e = el(tag, cls); e.append(...kids.flat().filter((k) => k != null)); return e; };
const T = (tag, s, cls = "") => el(tag, cls, t(s));
const orb = (i, cls = "") => face(i, cls);
let timers = []; const later = (ms, f) => timers.push(setTimeout(f, calm.matches ? 0 : ms)), clear = () => { timers.forEach(clearTimeout); timers = []; };
const type = (e, s, from, ms = 34) => [...s].forEach((c, k) => later(from + k * ms, () => { e.textContent += c; }));

const FEATURES = [
  ["In your apps", "It clicks and types in the apps you have, in a window behind yours. Your own pointer stays free.", (b) => {
    const a = el("i", "in"), c = el("i", "in"), go = T("em", "Send"), back = put("div", "app far", T("strong", "Invoice"), a, c, go), front = put("div", "app near", T("strong", "Your work"), el("i", "ln"), el("i", "ln"), el("i", "ln")), o = put("b", "hand", orb(1)), you = put("b", "you", svg("M5 3l14 8-6 2-3 6z"));
    b.append(back, front, o, you); later(700, () => o.classList.add("a")); type(a, "Studio North", 1200); later(1900, () => o.classList.add("b")); type(c, "$240", 2400, 90); later(3000, () => o.classList.add("c")); later(3700, () => { go.classList.add("ok"); go.textContent = t("Sent"); });
  }],
  ["In a browser of its own", "Websites open in the background, several at once. For a sign-in or a payment it hands the page to you, then goes on.", (b) => {
    const tabs = ["Oven shops", "Prices", "Reviews"].map((s, n) => { const x = put("div", "tabw", el("i"), T("strong", s), el("i", "ln"), el("i", "ln"), el("i", "ln"), orb(n, "busy")); x.style.setProperty("--i", n); return x; }), note = put("div", "handed", orb(1, "stuck"), T("strong", "Please sign in, then I go on.")), ok = btn("go", t("Done"), () => { Sound.yes(); ok.disabled = true; note.classList.add("ok"); $("strong", note).textContent = t("Thank you. Your password stayed yours."); $(".orb", note).className = "orb blue"; });
    note.append(ok); b.append(put("div", "tabsw", tabs)); later(1700, () => b.append(note));
  }],
  ["The model you want", "Choose one for the whole team, for one colleague, or for a single step. Colleo never changes it by itself.", (b) => {
    const M = [["Opus 5.6", "Claude Code"], ["Gemini Neon High", "AGY"], ["GPT", "Codex"], ["Sonnet 5.6", "Claude Code"]];
    b.append(put("ul", "models", ["Design the page", "Find the photos", "Add prices and orders"].map((s, n) => { let k = n; const name = el("strong"), plan = el("small"), show = () => { [name.textContent, plan.textContent] = M[k]; }, p = btn("model", null, () => { k = (k + 1) % M.length; Sound.press(); show(); }); show(); p.append(name, plan); const li = put("li", "", orb(n), T("span", s), p); li.style.setProperty("--i", n); return li; })));
  }],
  ["A safe room", "Programs you do not trust run in a small computer of their own. You choose how far it reaches. Nothing in it can touch your Mac.", (b) => {
    const L = [["Open", "The whole internet"], ["Closed", "Only download servers. It asks for more."], ["Stays on this Mac", "No way out at all"]]; let k = 1;
    const wall = put("div", "wall", orb(1, "busy"), el("i", "ln"), el("i", "ln")), way = el("b", "way"), out = T("span", "Internet", "net"), say = el("p"), row = el("div", "lv"), show = () => { b.dataset.k = k; say.textContent = t(L[k][1]); [...row.children].forEach((x, n) => x.setAttribute("aria-pressed", n === k)); };
    L.forEach(([s], n) => row.append(btn("own", t(s), () => { k = n; Sound.press(); show(); }))); show(); b.append(put("div", "saferoom", put("div", "path", wall, way, out), say, row));
  }],
  ["Quick call", "One press opens a line that stays open. Talk, interrupt, change your mind. Colleo sorts it out until you hang up.", (b) => {
    const cap = T("span", "I’m here. Just talk, I’ll sort it out."), list = el("div", "said"); b.append(put("div", "bar oncall", orb(0, "talk"), cap, el("time", "", "0:07"), put("i", "round red", svg("M4 14c4-4 12-4 16 0l-2 3-4-1v-3h-4v3l-4 1z"))), list);
    [["Make the title blue", "Changes it now"], ["After that, print it", "Does it next"], ["What time is it in Paris?", "Answers you"]].forEach(([s, k], n) => later(700 + n * 1100, () => { list.append(put("p", "say", el("span", "", quote(s)), T("em", k))); }));
  }],
  ["Your team", "Up to eight colleagues, each with a name, a role and a voice. Everyone works in a separate copy until you merge.", (b) => {
    const rows = [["Mia", "Claude Code"], ["Theo", "Codex"], ["Ines", "AGY"]].map(([n, tool], i) => put("li", "", orb(i, "busy"), el("strong", "", n), el("span", "", tool), el("i", "pr"))), go = btn("go", t("Merge into my folder"), () => { ul.classList.add("in"); Sound.yes(); go.textContent = t("Merged"); go.disabled = true; }); const ul = put("ul", "mates", rows); b.append(ul, go); go.disabled = true; later(2700, () => { go.disabled = false; $$(".orb", ul).forEach((o) => o.classList.remove("busy")); });
  }],
  ["Questions", "It asks once, in large type. Press a number, click, or say it. Return allows, Esc denies.", (b) => {
    const list = el("div", "opts"); ["Friday", "Saturday", "Say no kindly"].forEach((s, n) => { const o = btn("", null, () => { Sound.yes(); $$("button", list).forEach((x) => x.className = x === o ? "yes" : "no"); later(1500, () => $$("button", list).forEach((x) => (x.className = ""))); }); o.append(el("b", "", n + 1), T("span", s)); o.style.setProperty("--i", n); list.append(o); });
    b.append(put("div", "cap2", orb(0, "stuck"), T("strong", "Ben asks about lunch. Which day?")), list);
  }],
  ["From your phone", "Watch your Mac live, answer, talk to the team, or take the mouse. It is a web app, so there is no app store.", (b) => {
    const mini = put("div", "mini2", el("i"), el("i"), el("i"), put("b", "hand", orb(2))), hold = T("p", "Hold to talk to the team", "talkb"); b.append(put("div", "deskmac", mini.cloneNode(true)), put("div", "handset", T("small", "Your Mac, live"), mini, hold)); later(1500, () => { hold.classList.add("held"); hold.textContent = quote("Make the button bigger"); }); later(2700, () => { hold.classList.remove("held"); hold.textContent = t("Bigger it is. Look now."); b.classList.add("bigger"); });
  }],
  ["On every screen", "Give each screen a job. On one that is only yours, Colleo never clicks, types or looks.", (b) => {
    const jobs = ["Only mine", "Dashboard", "Agents at work"]; b.append(put("div", "screens", [0, 1, 2].map((n) => { let k = n; const s = btn("scrn", null, () => { k = (k + 1) % 3; Sound.press(); show(); }), show = () => { s.dataset.k = k; s.replaceChildren(k ? put("span", "crew", orb(0, "busy"), orb(1, "busy"), orb(2, "busy")) : svg("M5 3l14 8-6 2-3 6z"), T("strong", jobs[k])); }; show(); return s; })), T("small", "Tap a screen to change its job"));
  }],
  ["Memory", "It remembers what you tell it about yourself, in small parts. See every part, correct it or delete it.", (b) => {
    const parts = [["Style", "Short and friendly mails"], ["Work", "Invoices go to Anna"], ["Tools", "Drafts stay in Notes"]].map(([k, s], n) => { const li = put("li", "", T("strong", k), T("span", s)), x = btn("del", "×", () => { Sound.press(); li.classList.add("gone"); setTimeout(() => li.remove(), calm.matches ? 0 : 260); }); x.setAttribute("aria-label", t("Forget this")); li.style.setProperty("--i", n); li.append(x); return li; });
    b.append(put("ul", "parts", parts));
  }],
  ["Drawing and games", "One stroke can follow a whole curve, with its own speed and pressure. In simple games it reacts without asking a model.", (b) => {
    const s = document.createElementNS("http://www.w3.org/2000/svg", "svg"); s.setAttribute("viewBox", "0 0 400 260"); s.setAttribute("class", "stroke"); s.innerHTML = '<path pathLength="1" d="M30 190C70 60 130 40 150 130S90 230 130 210 230 60 270 80 240 210 290 200 350 120 372 70"/>'; b.append(put("div", "sheet2", s, put("b", "pen", orb(1))));
  }],
];
function svg(d) { const s = document.createElementNS("http://www.w3.org/2000/svg", "svg"); s.setAttribute("viewBox", "0 0 24 24"); s.setAttribute("aria-hidden", "true"); s.innerHTML = `<path d="${d}"/>`; return s; }

function features() {
  const list = el("div", "names"), show = el("div", "show"), say = el("p", "tells"), rider = put("b", "rider", orb(0)); show.setAttribute("aria-hidden", "false"); let at = -1;
  const names = FEATURES.map(([n], i) => btn("nm", t(n), () => { pick(i); Sound.press(); })); list.append(...names, rider);
  const spot = (i) => (small.matches ? [names[i].offsetLeft + names[i].offsetWidth / 2 - 18, -4] : [0, names[i].offsetTop + names[i].offsetHeight / 2 - 18]);
  function pick(i) {
    if (at === i && i) { /* again: play it once more */ }
    const was = at; at = i; clear(); names.forEach((b, n) => b.setAttribute("aria-pressed", n === i)); show.className = "show"; show.replaceChildren(); void show.offsetWidth; show.className = `show f${i}`; FEATURES[i][2](show); say.textContent = t(FEATURES[i][1]);
    const [x, y] = spot(i); rider.firstChild.className = `orb ${TINT[i % 3]}`; rider.style.transform = `translate(${x}px, ${y}px)`;
    if (small.matches) list.scrollTo({ left: names[i].offsetLeft - list.clientWidth / 2 + names[i].offsetWidth / 2, behavior: calm.matches ? "auto" : "smooth" });
    if (was >= 0 && was !== i && !calm.matches) { const [a, c] = spot(was), f = []; for (let n = 0; n <= 12; n++) { const p = n / 12, h = 46 * Math.sin(Math.PI * p); f.push({ transform: `translate(${a + (x - a) * p - (small.matches ? 0 : h * 0.5)}px, ${c + (y - c) * p - (small.matches ? h : 0)}px)` }); } rider.animate(f, { duration: 420, easing: "cubic-bezier(.45, 0, .55, 1)" }); }
  }
  const s = put("section", "does", T("h2", "What they do all day"), put("div", "both", list, put("div", "side", show, say)));
  s.play = () => at < 0 && pick(0); s.again = () => at >= 0 && pick(at); return s;
}

// ---- "What do you already have?": which plan does which work.
const HAVE = [["ChatGPT", ["ChatGPT plan"], "Codex"], ["Claude", ["Claude Code"], "Claude Code"], ["Google AI", ["AGY"], "AGY"], ["An API key", ["Your key"], null], ["A model on this Mac", ["Your own model"], null]];
function plans() {
  const on = new Set([0]), row = el("div", "have"), out = el("div", "gets"); out.setAttribute("aria-live", "polite");
  const draw = () => {
    const mine = HAVE.filter((_, i) => on.has(i)), tools = mine.map((h) => h[2]).filter(Boolean), small1 = mine.map((h) => t(h[1][0]));
    const people = tools.length ? NAMES.map((n, i) => put("li", "", orb(i), el("strong", "", n), el("span", "", tools[i % tools.length]))) : [T("li", "Add a ChatGPT, Claude or Google plan to give projects to a team.")];
    const order = small1.length ? small1.map((s, i) => put("li", "", el("strong", "", s), T("span", i ? "takes over when the one above is used up" : "goes first"))) : [T("li", "Start with the demo. It needs no plan and no key.")];
    out.replaceChildren(put("div", "", T("h3", "Small jobs"), put("ul", "", order)), put("div", "", T("h3", "Projects"), put("ul", "", people)));
    const notes = []; if (on.has(1)) notes.push("Colleo starts the official Claude Code with your own sign-in. Anthropic has not said yet whether an app may do that."); if (on.has(3)) notes.push("Colleo asks before it switches to a paid key."); if (on.size === 1 && on.has(4)) notes.push("Nothing leaves your Mac."); notes.forEach((n) => out.append(T("p", n)));
  };
  HAVE.forEach(([n], i) => { const b = btn("own", t(n), () => { on.has(i) ? on.delete(i) : on.add(i); b.setAttribute("aria-pressed", on.has(i)); Sound.press(); draw(); }); b.setAttribute("aria-pressed", on.has(i)); row.append(b); }); draw();
  return put("section", "plans", T("h2", "What do you already pay for?"), T("p", "Colleo uses that. You choose the order."), row, out);
}

// ---- The minute as the boss: the whole thing, played through.
function trial() { return put("section", "trial", T("h2", "Be the boss for a minute"), T("p", "Pick a job. Your team does it right here, and you make the calls."), put("div", "staff", orb(0), orb(1), orb(2)), el("div", "jobs")); }

// ---- The last word: press Esc twice, here too.
let esc = () => {};
function word() {
  const crew = put("div", "loose", [0, 1, 2].map((i) => put("b", "runner", orb(i, "busy")))), h = T("h2", "Esc twice stops everything"), key = btn("key", "esc", () => press()), tip = T("p", "Try it. Press the key twice.", "try"); let last = 0, off = false;
  const press = () => { const now = Date.now(); key.classList.remove("hit"); void key.offsetWidth; key.classList.add("hit"); Sound.press(); if (off) { off = false; } else if (now - last < 1000) { off = true; Sound.done(); } last = off ? 0 : now; s.classList.toggle("off", off); $$(".orb", crew).forEach((o, i) => (o.className = `orb ${TINT[i]} ${off ? "stuck" : "busy"}`)); tip.textContent = t(off ? "All stopped. Press once more to go on." : "Try it. Press the key twice."); };
  const s = put("section", "word", h, crew, put("div", "keys", key, tip), put("ul", "facts", [["Done means tested", "Colleo runs the test of every step itself. A coordinator who did none of the work then tries everything you asked for."], ["A merge always waits for you", "Colleagues work in copies. Your folder changes only when you press Merge."], ["You choose how much it asks", "Permission mode asks before it sends, deletes, pays or signs in. Auto mode, the default, does not."], ["We don’t watch", "No telemetry and no account. Your screen goes only to the AI you picked."]].map(([a, b]) => put("li", "", T("strong", a), T("span", b)))));
  esc = press; return s;
}

const SPECS = [["Version", "0.9.0"], ["Price", "Free and open source (MIT)"], ["Mac", "macOS 14 or later, Apple silicon"], ["Download", "155 MB"], ["iPhone and iPad", "Web app on the Home Screen, with notifications and Apple Pencil"], ["Battery", "The screen is read only while someone needs it"], ["Browser of its own", "Optional download, built on Ardia"], ["Safe rooms", "Optional, needs macOS 26 or later"], ["Second screen", "iPad over Sidecar, no server needed"], ["Windows and Linux", "Preview with fewer features, on GitHub"], ["AI plans", "ChatGPT, Claude, Google AI"], ["AI keys", "OpenAI, Anthropic, Gemini, OpenRouter, DeepSeek and more"], ["On your own Mac", "Ollama, LM Studio, vLLM"], ["Voice to text", "Built into macOS, or a downloaded model. Up to 99 languages"], ["Team", "Up to 8 colleagues, as many projects as you like"], ["Works with other agents", "MCP server for Claude Code, Codex and Cursor"]];
function specs() {
  const list = el("dl"); SPECS.forEach(([k, v]) => list.append(put("div", "", T("dt", k), T("dd", v))));
  const site = "/", repo = "https://github.com/chengmatt416/colleo", links = [["Account", site + "account"], ["Privacy", site + "privacy/"], ["Terms", site + "terms/"], ["What leaves your computer", site + "what-leaves-your-computer/"], ["Source code", repo], ["All downloads", repo + "/releases/latest"]].map(([n, u]) => { const a = T("a", n); a.href = u; return a; });
  const get = btn("btn", t("Download for Mac"), download);
  return put("section", "specs", T("h2", "The small print, in large print"), list, put("div", "last", get, put("nav", "", links), T("small", "Colleo is not affiliated with OpenAI, Anthropic, Google, Apple or Cloudflare.")));
}

const scroller = $(".home"), head = $("header"); let parts = [];
function draw() { clear(); parts = [features(), trial(), plans(), word(), specs()]; box.replaceChildren(...parts); offers(); watch(); tint(); }
let eyes; function watch() { eyes?.disconnect(); eyes = new IntersectionObserver((es) => es.forEach((e) => { e.target.classList.toggle("seen", e.isIntersecting || e.target.classList.contains("seen")); e.target.classList.toggle("inview", e.isIntersecting); if (e.isIntersecting && e.target.play) e.target.play(); }), { root: scroller, threshold: 0.12 }); parts.forEach((p) => eyes.observe(p)); }
function tint() { const on = body.dataset.at === "home", under = on ? [...parts].reverse().find((p) => p.getBoundingClientRect().top <= 34) : null; body.toggleAttribute("data-deep", on && !!parts[0] && parts[0].getBoundingClientRect().top < innerHeight * 0.4); head.style.background = under ? getComputedStyle(under).backgroundColor : on && scroller.scrollTop > 20 ? "var(--sky)" : ""; head.classList.toggle("dark", !!under?.classList.contains("word")); }
scroller.addEventListener("scroll", tint, { passive: true }); new MutationObserver(tint).observe(body, { attributeFilter: ["data-at"] });
document.addEventListener("keydown", (e) => { if (e.key === "Escape" && body.dataset.at === "home" && parts[3]?.classList.contains("inview")) esc(); });
const see = (n) => { away(); body.dataset.at = "home"; parts[n].scrollIntoView({ behavior: "instant" }); };
$(".cue").onclick = () => see(0); window.seeAll = () => see(0);
window.drawInside = draw; draw();
// Version and size come from the release itself.
fetch("/download/latest.json").then((r) => r.json()).then((d) => { SPECS[0][1] = d.version; SPECS.find((s) => s[0] === "Download")[1] = `${Math.round(d.size / 1e6)} MB`; draw(); }).catch(() => {});
// Addresses of the old page: /#download, /#pricing, /#security
if (location.hash === "#download") setup(); else if (location.hash === "#try") see(1); else if (location.hash === "#pricing") see(2); else if (location.hash === "#security") see(3); else if (location.hash === "#everything") see(0);
})();
