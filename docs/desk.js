// The first screen: a drawing of the real app at work on one project. It waits for the visitor's answers, as the app does,
// and every answer changes the website the colleagues are making.
(() => {
const box = $(".desk"), J = JOBS[0], WITH = ["Claude Code", "Codex", "AGY"];
const put = (tag, cls, ...kids) => { const e = el(tag, cls); e.append(...kids.flat().filter((k) => k != null)); return e; };
const ASK = [J.ask, J.isle, J.phone];
let c, done, asked, timer, live = false;

/** One look at everything: the browser, the phone, the plan and the question belong to one state. */
function draw() {
  $$(".art", box).forEach((e) => (e.innerHTML = J.art(c, t)));
  $$(".steps li", box).forEach((li, i) => { li.className = i < done ? "done" : i < done + 2 && done < 5 ? "now" : ""; });
  $$(".bars i", box).forEach((b, i) => (b.className = i < done ? "f" : i === done ? "h" : ""));
  $(".count2", box).textContent = fill("{a} of {b}", { a: done, b: J.steps.length });
}
function ask() {
  const q = ASK[asked], out = $(".wants", box);
  if (q) {
    out.replaceChildren(put("div", "cap2", face(q.who, "stuck"), el("strong", "", t(q.q))), put("div", "picks", q.o.map((o, n) => { const b = btn("pick", null, () => answer(q, n, b)); b.append(el("b", "", n + 1), el("span", "", t(o))); return b; })));
  } else {
    const go = btn("go", t("Merge into my folder"), () => { Sound.done(); done = 5; draw(); out.replaceChildren(put("div", "cap2 fin", put("div", "crew", [0, 1, 2].map((i) => face(i))), el("strong", "", t("Merged"))), put("div", "picks", btn("pick next", t("Give them a job yourself"), () => $(".trial").scrollIntoView({ behavior: calm.matches ? "auto" : "smooth" })))); });
    out.replaceChildren(put("div", "cap2", put("div", "crew", [0, 1, 2].map((i) => face(i))), el("strong", "", t("Ready. Nothing changed in your folder yet."))), put("div", "picks", go));
  }
  out.classList.remove("in"); void out.offsetWidth; out.classList.add("in");
}
function answer(q, n, b) {
  Sound.yes(); $$(".pick", box).forEach((x) => { x.disabled = true; x.classList.toggle("yes", x === b); }); c[q.k] = n; asked++; done = Math.min(4, asked + 1); draw();
  $(".wants .orb", box).className = `orb ${TINT[q.who]} busy`; clearTimeout(timer); timer = setTimeout(ask, calm.matches ? 200 : 1100);
}
function build() {
  clearTimeout(timer); c = { ...J.start }; done = 1; asked = 0;
  const art = () => { const f = el("div", "frame2"); f.append(el("div", "art")); return f; };
  const plan = put("div", "win work", el("h3", "", t(J.title)), put("ol", "steps", J.steps.map(([s, who]) => put("li", "", el("i", "tick"), el("span", "", t(s)), put("small", "", face(who, "busy"), el("span", "", WITH[who]))))));
  const web = put("div", "win web", put("div", "addr", el("i"), el("i"), el("i"), el("span", "", "annas-bakery.example"), face(1, "busy")), art());
  const isle = put("div", "isle", put("div", "crew", [0, 1, 2].map((i) => face(i))), put("div", "bars", J.steps.map(() => el("i"))), el("span", "count2"));
  box.replaceChildren(put("div", "glassmac", isle, web, plan, el("div", "wants")), put("div", "pocket", art()));
  draw(); ask();
}
// The colleagues only move while somebody can see them.
new IntersectionObserver(([e]) => { live = e.isIntersecting; box.toggleAttribute("data-rest", !live); }, { root: $(".home") }).observe(box);
$(".totry").onclick = () => $(".trial").scrollIntoView({ behavior: calm.matches ? "auto" : "smooth" });
window.drawDesk = build; build();
})();
