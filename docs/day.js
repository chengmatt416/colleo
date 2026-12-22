// The marble in the header is the sun: it follows the page, and dragging it moves the day.
const bar = document.querySelector(".day"), sun = bar.querySelector("input"), clock = bar.querySelector("output");
const hours = [...document.querySelectorAll("[data-at]")];
let held = false;
const stops = () => hours.map((s) => [s.offsetTop - 64, Number(s.dataset.at)]);
const between = (list, from, to, x) => {
  if (x <= list[0][from]) return list[0][to];
  for (let i = 1; i < list.length; i++) {
    const a = list[i - 1], b = list[i];
    if (x <= b[from]) return a[to] + ((b[to] - a[to]) * (x - a[from])) / (b[from] - a[from] || 1);
  }
  return list.at(-1)[to];
};
const say = (m) => {
  const t = `${Math.floor(m / 60)}:${String(Math.floor(m % 60)).padStart(2, "0")}`;
  clock.value = t;
  sun.setAttribute("aria-valuetext", t);
};
const follow = () => { if (held) return; const m = between(stops(), 0, 1, scrollY); sun.value = m; say(m); };
bar.hidden = false;
let due = false;
addEventListener("scroll", () => { if (!due) { due = true; requestAnimationFrame(() => { due = false; follow(); }); } }, { passive: true });
addEventListener("resize", follow);
sun.addEventListener("input", () => { held = true; say(sun.value); scrollTo({ top: between(stops(), 1, 0, Number(sun.value)), behavior: "instant" }); });
for (const e of ["change", "pointerup", "blur"]) sun.addEventListener(e, () => { held = false; });
follow();
