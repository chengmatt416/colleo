import list from "../../src/colleo/phone/worker/words.txt";

// The account pages in the visitor's language. The pages are made in English; every piece of text between two
// tags is looked up here (the same lists as the phone app and the Mac app, see src/colleo/lang).
const rows = new Map(list.split("\n").filter(Boolean).map((l) => [l.slice(0, l.indexOf("\t")), l.slice(l.indexOf("\t") + 1)]));
const made = new Map();
const RTL = ["ar", "he", "fa"];

/** The first language the browser asks for that we have; English when it comes first. */
export function tongue(request) {
  const asked = (request.headers.get("Accept-Language") || "").split(",").map((x) => { const [tag, q] = x.trim().split(";q="); return [tag, q === undefined ? 1 : Number(q) || 0]; }).sort((a, b) => b[1] - a[1]);
  for (const [tag] of asked) {
    const t = tag.toLowerCase(), base = t.split("-")[0];
    const code = base === "zh" ? (/hant|tw|hk|mo/.test(t) ? "zh-Hant" : "zh-Hans") : { pt: "pt-BR", no: "nb", nn: "nb", tl: "fil", iw: "he", in: "id" }[base] || base;
    if (rows.has(code)) return code;
  }
  return "en";
}
function book(code) {
  if (!made.has(code)) {
    const en = JSON.parse(rows.get("en")), to = JSON.parse(rows.get(code)), exact = new Map(), patterns = [];
    en.forEach((k, i) => (k.includes("{0}") ? patterns.push({ parts: k.split(/\{\d+\}/), to: to[i] }) : exact.set(k, to[i])));
    patterns.sort((a, b) => b.parts.join("").length - a.parts.join("").length);
    made.set(code, { exact, patterns });
  }
  return made.get(code);
}
export function say(code, text) {
  if (code === "en") return text;
  const { exact, patterns } = book(code), known = exact.get(text);
  if (known) return known;
  for (const { parts, to } of patterns) {
    const last = parts.at(-1);
    if (parts.join("").replace(/[^A-Za-z]/g, "").length < 4 || !text.startsWith(parts[0]) || !text.endsWith(last) || text.length < parts[0].length + last.length) continue;
    const values = []; let rest = text.slice(parts[0].length, text.length - last.length), fits = true;
    for (const p of parts.slice(1, -1)) { const i = rest.indexOf(p); if (i < 1) { fits = false; break; } values.push(rest.slice(0, i)); rest = rest.slice(i + p.length); }
    if (!fits || !rest) continue;
    values.push(rest);
    return to.replace(/\{(\d+)\}/g, (m, n) => date(code, values[n] ?? m));
  }
  return text;
}
const MONTHS = "January February March April May June July August September October November December".split(" ");
function date(code, v) {
  const m = v.match(/^(\d{1,2}) ([A-Z][a-z]+) (\d{4})$/), month = m && MONTHS.indexOf(m[2]);
  return m && month >= 0 ? new Date(Date.UTC(m[3], month, m[1])).toLocaleDateString(code, { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" }) : v;
}
const plain = (s) => s.replace(/&#(\d+);/g, (m, n) => String.fromCharCode(n)).replace(/&amp;/g, "&");
const safe = (s) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
export async function translate(response, code) {
  if (code === "en" || !response.headers.get("Content-Type")?.startsWith("text/html")) return response;
  const html = (await response.text()).replace(/>([^<]*[A-Za-z][^<]*)</g, (m, t) => {
    const [, a, core, b] = t.match(/^(\s*)([\s\S]*?)(\s*)$/), en = plain(core), tail = en.endsWith(" · Colleo") ? " · Colleo" : "", to = say(code, en.slice(0, en.length - tail.length)) + tail;
    return to === en ? m : `>${a}${safe(to)}${b}<`;
  }).replace('<html lang="en">', `<html lang="${code}" dir="${RTL.includes(code) ? "rtl" : "ltr"}">`);
  return new Response(html, { status: response.status, headers: response.headers });
}
