// Small helps on the account pages. Every page works without this file.
const $ = (s, e = document) => e.querySelector(s), calm = matchMedia("(prefers-reduced-motion: reduce)");

// One press is enough: a code counts once, so a second send would be refused.
document.addEventListener("submit", (e) => { const f = e.target; if (f.classList.contains("busy")) return e.preventDefault(); f.classList.add("busy"); });
addEventListener("pageshow", () => document.querySelectorAll(".busy").forEach((f) => f.classList.remove("busy")));

// Six boxes that show what is in the one real field, and send it when it is full.
const form = $(".six"), field = form && $("input", form), eyes = $(".eyes");
if (form) {
  const box = document.createElement("span"), cells = Array.from({ length: 6 }, () => document.createElement("i")); box.className = "boxes"; field.replaceWith(box); box.append(...cells, field); cells.forEach((c) => c.setAttribute("aria-hidden", "true"));
  const show = () => cells.forEach((c, i) => { const v = field.value[i] || ""; if (v && c.textContent !== v) { c.classList.remove("in"); void c.offsetWidth; c.classList.add("in"); } c.textContent = v; c.classList.toggle("now", i === Math.min(5, field.value.length)); });
  field.removeAttribute("maxlength"); // a pasted "123 456" is cut below, after its space is gone
  field.addEventListener("input", () => { field.value = field.value.replace(/\D/g, "").slice(0, 6); show(); look(-6 + field.value.length * 2, 10); if (field.value.length === 6) form.requestSubmit(); });
  show(); if (matchMedia("(pointer: fine)").matches) field.focus();
}

function look(x, y) { if (eyes) eyes.style.transform = `translate(${x}px, ${y}px)`; }
if (eyes && !calm.matches) addEventListener("pointermove", (e) => { if (e.pointerType !== "mouse") return; const r = $(".marble").getBoundingClientRect(), dx = e.clientX - r.left - r.width / 2, dy = e.clientY - r.top - r.height / 2, d = Math.hypot(dx, dy) || 1, k = 20 * Math.min(1, d / 400); look((dx / d) * k, (dy / d) * k); }, { passive: true });

const keep = $(".keep-row");
if (keep) {
  keep.hidden = false; const text = ["Colleo, colleo.ideastone.tech", ...[...document.querySelectorAll(".codes li")].map((l) => l.textContent)].join("\n") + "\n";
  const done = (b) => { const [a, z] = b.children; a.hidden = true; z.hidden = false; setTimeout(() => { a.hidden = false; z.hidden = true; }, 1800); };
  $("[data-copy]").onclick = async (e) => { const b = e.currentTarget; try { await navigator.clipboard.writeText(text); done(b); } catch { getSelection().selectAllChildren($(".codes")); } };
  $("[data-save]").onclick = (e) => { const a = document.createElement("a"); a.href = URL.createObjectURL(new Blob([text], { type: "text/plain" })); a.download = "colleo-recovery-codes.txt"; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 5000); done(e.currentTarget); };
}
// Waiting for the payment: look again by itself for a minute.
const again = $("[data-again]");
if (again) { const n = +(sessionStorage.getItem("again") || 0); if (n < 12) setTimeout(() => { sessionStorage.setItem("again", n + 1); location.reload(); }, 5000); } else sessionStorage.removeItem("again");
// A page without this motion (the phone app, the start page) ends it early. That is no error.
for (const n of ["pageswap", "pagereveal"]) addEventListener(n, (e) => { for (const p of ["ready", "finished", "updateCallbackDone"]) e.viewTransition?.[p]?.catch(() => {}); });
