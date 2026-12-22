// The small Mac on the home page. Its scenes are states of one picture: every
// part knows where it stands in each scene (try.css), so any step can be
// interrupted, and nothing is ever swapped out.
const desk = document.querySelector(".desk"), $ = (q) => desk.querySelector(q), $$ = (q) => [...desk.querySelectorAll(q)];
const line = $(".line"), go = $(".go"), picks = $(".picks"), point = $(".point"), team = $(".team");
const calm = matchMedia("(prefers-reduced-motion: reduce)");
const WHO = ["Mia", "Theo", "Ines"], COLOR = { Mia: "coral", Theo: "blue", Ines: "sun" };
const STEPS = [["Draw the form", 0], ["Send it by email", 1], ["Check the answers", 2], ["Try it on a phone", 0]];
let run = 0, said, next, given;
const wait = (ms) => new Promise((ok) => setTimeout(ok, calm.matches ? Math.min(ms, 500) : ms));
const make = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; };

/** Only what a scene shows can be used. */
function scene(name) {
  const inside = desk.contains(document.activeElement);
  desk.dataset.scene = name;
  for (const [q, on] of [[".card", name === "plan"], [".hand", name === "phone"], [".fin", name === "end"]]) $(q).inert = !on;
  const first = { plan: ".card .do", phone: ".hand button", end: ".fin .do" }[name];
  if (inside && first) $(first).focus({ preventScroll: true });
}
async function type(text) {
  const me = run;
  clearTimeout(type.timer);
  line.textContent = "";
  line.setAttribute("aria-label", text);
  if (calm.matches) { line.textContent = text; return; }
  for (const c of text) { if (me !== run) return; line.textContent += c; await wait(24); }
}
/** The bar says something; `act` is what Go or Return does. */
function say(text, act, label = "Go") {
  picks.replaceChildren(); desk.dataset.picks = "";
  next = act; go.hidden = !act; go.textContent = label;
  return type(text);
}
function choose(text, options, done) {
  next = null; go.hidden = true;
  line.textContent = text; line.setAttribute("aria-label", text);
  picks.replaceChildren(...options.map((o, i) => {
    const b = make("button"); b.type = "button"; b.style.setProperty("--i", i);
    b.append(make("b", "", String(i + 1)), make("span", "", o));
    b.onclick = () => { picks.replaceChildren(); desk.dataset.picks = ""; done(o); };
    return b;
  }));
  desk.dataset.picks = options.length;
  if (desk.contains(document.activeElement) || document.activeElement === document.body) picks.firstChild.focus({ preventScroll: true });
}
const at = (e) => { const a = e.getBoundingClientRect(), d = desk.getBoundingClientRect(); return [a.left - d.left + a.width / 2, a.top - d.top + a.height / 2]; };
const move = (e, frames, ms) => (calm.matches ? wait(0) : e.animate(frames, { duration: ms, easing: "cubic-bezier(.77, 0, .175, 1)", fill: "forwards" }).finished);
const stand = (who, x) => $(`.team [data-w=${who}]`).style.setProperty("--x", x);
const hop = (who) => calm.matches || $(`.team [data-w=${who}]`).animate([{ translate: "0 0" }, { translate: "0 -34px", scale: ".94 1.08" }, { translate: "0 0", scale: "1.1 .88" }, { translate: "0 0", scale: "1" }], { duration: 560, easing: "cubic-bezier(.23, 1, .32, 1)" });

function begin() {
  run++;
  said = { folder: "", swaps: 0, tel: "" };
  given = STEPS.map((s) => WHO[s[1]]);
  for (const e of $$("[data-p], .slip li, .folders i")) e.classList.remove("on", "got");
  for (const e of [point, $(".paper")]) for (const a of e.getAnimations()) a.cancel();
  $(".paper").classList.remove("gone"); $(".tel").textContent = "Phone";
  scene("ask");
  say("Save this invoice", where);
}
const where = () => choose("Where should I save this?", ["Work", "Personal", "Archive", "Taxes"], save);

async function save(folder) {
  const me = run, paper = $(".paper"), box = $(`[data-f=${folder}]`);
  said.folder = folder;
  say(`Saving it in ${folder}`);
  const [px, py] = at(paper), [bx, by] = at(box), p = (x, y) => `translate(${x}px, ${y}px)`;
  point.classList.add("on");
  await move(point, [{ transform: p(desk.clientWidth * 0.55, desk.clientHeight * 0.7) }, { transform: p(px, py) }], 520);
  if (me !== run) return;
  await Promise.all([move(point, [{ transform: p(px, py) }, { transform: p(bx, by) }], 760), move(paper, [{ transform: "none" }, { transform: `${p(bx - px, by - py)} rotate(-6deg) scale(.22)` }], 760)]);
  if (me !== run) return;
  paper.classList.add("gone"); point.classList.remove("on"); box.classList.add("got");
  line.textContent = `Saved in ${folder}`;
  await wait(1100);
  if (me === run) say("Add a contact form to Anna’s site", plan);
}

function plan() {
  say("Here is a plan. Change it, or start");
  $(".card ul").replaceChildren(...STEPS.map(([text], i) => {
    const li = make("li"), face = make("button", `orb ${COLOR[given[i]]}`), name = make("span", "", given[i]);
    li.style.setProperty("--i", i);
    face.type = "button";
    const label = () => face.setAttribute("aria-label", `${text}: ${given[i]}. Give it to somebody else`);
    label();
    face.onclick = () => {
      given[i] = WHO[(WHO.indexOf(given[i]) + 1) % 3]; said.swaps++;
      face.className = `orb ${COLOR[given[i]]}`; name.textContent = given[i]; label();
      if (!calm.matches) face.animate([{ scale: ".7" }, { scale: "1.16" }, { scale: "1" }], { duration: 320, easing: "cubic-bezier(.23, 1, .32, 1)" });
    };
    li.append(face, make("b", "", text), name);
    return li;
  }));
  scene("plan");
}

async function step(i) { // somebody goes to the step, and it is done
  const me = run;
  stand(given[i], i); hop(given[i]);
  await wait(650);
  for (const e of $$(`[data-p="${i}"]`)) { if (me !== run) return false; e.classList.add("on"); await wait(260); }
  if (me !== run) return false;
  if (i !== 2) $$(".slip li")[i].classList.add("on");
  await wait(420);
  return me === run;
}
async function work() {
  scene("work");
  WHO.forEach((w) => stand(w, given.indexOf(w) < 0 ? 3.6 : given.indexOf(w)));
  say("They work. You can do something else");
  if (!(await step(0)) || !(await step(1))) return;
  stand(given[2], 2); hop(given[2]);
  $(".hand small").textContent = `${given[2]} asks`; $(".hand .orb").className = `orb ${COLOR[given[2]]}`;
  await wait(700);
  if (desk.dataset.scene !== "work") return;
  say(`${given[2]} has a question. It reaches your phone`);
  scene("phone");
}
async function answer(tel) {
  said.tel = tel;
  $(".tel").textContent = tel === "always" ? "Phone (required)" : "Phone (optional)";
  scene("work");
  say("Thank you, going on");
  if (!(await step(2))) return;
  $$(".slip li")[2].classList.add("on");
  if (!(await step(3))) return;
  WHO.forEach((w, i) => setTimeout(hop, i * 110, w));
  choose("Ready. Put it into your project?", ["Merge", "Not yet"], end);
}
async function end(how) {
  const me = run;
  say(how === "Merge" ? "Merged" : "Your own folder has not changed");
  WHO.forEach((w, i) => setTimeout(hop, i * 90, w));
  await wait(900);
  if (me !== run) return;
  $(".fin h3").textContent = "That was your whole part";
  $(".fin p").textContent = `The invoice is in ${said.folder}, the phone number is ${said.tel === "always" ? "required" : "optional"}${said.swaps ? ", the work was shared the way you wanted" : ""}, and ${how === "Merge" ? "the form is in your project" : "the form waits until you say so"}.`;
  scene("end");
}

go.onclick = () => next?.();
$(".card .do").onclick = work;
for (const b of $$(".hand button")) b.onclick = () => answer(b.dataset.tel);
$(".again").onclick = begin;
let near = false;
document.addEventListener("keydown", (e) => {
  if (!near || e.metaKey || e.ctrlKey || e.altKey || (document.activeElement !== document.body && !desk.contains(document.activeElement))) return;
  const list = desk.dataset.scene === "phone" ? $$(".hand button") : [...picks.children], n = Number(e.key);
  if (n && list[n - 1]) { e.preventDefault(); list[n - 1].click(); }
  else if (e.key === "Enter" && document.activeElement === document.body) { e.preventDefault(); desk.dataset.scene === "plan" ? work() : next?.(); }
});
// It starts when somebody sees it, not before.
let begun = false;
new IntersectionObserver(([x]) => { near = x.intersectionRatio > 0.45; if (near && !begun) { begun = true; begin(); } }, { threshold: [0, 0.45, 0.6] }).observe(desk);
scene("ask");

// The day's download, when the server knows it.
fetch("/download/latest.json").then((r) => (r.ok ? r.json() : null)).then((d) => { if (d) document.querySelector("#build").textContent = `Version ${d.version}, ${Math.round(d.size / 1e6)} MB. Free. macOS 14 or later, Apple silicon.`; }).catch(() => {});
