// The device's language, chosen the same way as on the start page (play.js).
const known = (want) => {
  const w = (want || "").toLowerCase(), all = Object.keys(LANGS), two = w.split("-")[0];
  if (two === "zh") return /hant|tw|hk|mo/.test(w) ? "zh-Hant" : "zh-Hans";
  const same = { no: "nb", nn: "nb", iw: "he", in: "id", tl: "fil" }[two] || two;
  return all.find((l) => l.toLowerCase() === w) || all.find((l) => l.toLowerCase().split("-")[0] === same);
};
const lang = [localStorage.getItem("colleo-lang"), ...navigator.languages].map(known).find(Boolean) || "en";
if (lang !== "en") {
  const s = document.createElement("script"); s.src = `/lang/${lang}.js`;
  s.onload = () => {
    document.documentElement.lang = lang; document.documentElement.dir = /^(ar|he|fa)$/.test(lang) ? "rtl" : "ltr";
    document.querySelectorAll("[data-t]").forEach((e) => (e.textContent = WORDS[lang][e.textContent] ?? e.textContent));
    document.title = `${document.querySelector("h1").textContent} · Colleo`;
  };
  document.head.append(s);
}
