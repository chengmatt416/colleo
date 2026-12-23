import qr from "qrcode-generator";

export const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
const HEAD = {
  "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store, no-transform", "Referrer-Policy": "same-origin", "X-Content-Type-Options": "nosniff",
  "Strict-Transport-Security": "max-age=31536000",
  // Payment and Google are where a form here may lead.
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; form-action 'self' https://polar.sh https://*.polar.sh https://accounts.google.com; frame-ancestors 'none'; base-uri 'none'",
};

const MARBLE = `<svg class="marble" aria-hidden="true" xmlns="http://www.w3.org/2000/svg" viewBox="88 82 336 336"><defs><radialGradient id="gi1" cx=".36" cy=".26" r=".85"><stop offset="0" stop-color="#d8ecff"/><stop offset=".5" stop-color="#5fa0ff"/><stop offset="1" stop-color="#2358cf"/></radialGradient><clipPath id="ci1"><circle cx="256" cy="250" r="168"/></clipPath></defs><circle cx="256" cy="250" r="168" fill="url(#gi1)"/><g clip-path="url(#ci1)"><path d="M70 330C150 200 230 420 300 280S420 170 470 230L470 300C420 250 380 300 330 370S170 430 70 400Z" fill="#fb6b45" opacity=".95"/><path d="M60 380C160 300 240 470 320 350S430 260 480 300L480 350C430 320 390 350 340 420S180 480 80 440Z" fill="#ffd25e" opacity=".95"/></g><ellipse cx="205.6" cy="152.56" rx="57.120" ry="28.560" fill="#fff" opacity=".62" transform="rotate(-24 205.6 152.56)"/><path d="M151.84 350.8 A146.16 146.16 0 0 0 360.159 350.8" fill="none" stroke="#fff" stroke-width="8.4" stroke-linecap="round" opacity=".45"/><g class="eyes"><rect x="201.4" y="199.6" width="28.560" height="60.48" rx="14.280" fill="#14151b"/><rect x="282.039" y="199.6" width="28.560" height="60.48" rx="14.280" fill="#14151b"/></g></svg>`;
const G = '<svg class="g" viewBox="0 0 48 48" aria-hidden="true"><path fill="#4285f4" d="M45.1 24.5c0-1.6-.1-3.1-.4-4.5H24v8.5h11.8a10.1 10.1 0 0 1-4.4 6.6v5.5h7.1c4.2-3.8 6.6-9.5 6.6-16.1z"/><path fill="#34a853" d="M24 46c5.9 0 10.9-2 14.5-5.4l-7.1-5.5a13.2 13.2 0 0 1-19.7-6.9H4.3v5.7A22 22 0 0 0 24 46z"/><path fill="#fbbc05" d="M11.7 28.2a13.2 13.2 0 0 1 0-8.4v-5.7H4.3a22 22 0 0 0 0 19.8z"/><path fill="#ea4335" d="M24 10.8c3.2 0 6.1 1.1 8.4 3.3l6.3-6.3A22 22 0 0 0 4.3 14.1l7.4 5.7A13.1 13.1 0 0 1 24 10.8z"/></svg>';
export const google = (to) => `<p><a class="button" href="${to}">${G}<span>Continue with Google</span></a></p>`;
const STEPS = 4;

/** One page: a scene with the marble (and what it holds) beside the words. `step` 1 to 4 is the way to a new account. */
export function page(title, body, { status = 200, headers = {}, step = 0, scene = "", prop = "" } = {}) {
  const way = step ? `<div class="way at${step}"><i></i><i></i><i></i><i></i><b></b><span class="unseen">Step ${step} of ${STEPS}</span></div>` : "";
  return new Response(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<title>${esc(title)} · Colleo</title><link rel="icon" href="/favicon.svg" type="image/svg+xml"><link rel="stylesheet" href="/account.css"><script src="/account.js" type="module"></script></head>
<body class="${scene || (status >= 400 ? "sorry" : "calm")}"><div class="scene"><a class="home" href="/">Colleo</a><div class="stage">${prop}<div class="who">${MARBLE}</div></div></div>
<div class="side"><main>${way}<h1>${esc(title)}</h1>
${body}
</main>
<footer><a href="/privacy/">Privacy</a> <a href="/terms/">Terms</a></footer></div></body></html>`, { status, headers: { ...HEAD, ...headers } });
}

export const form = (to, inner, label, kind = "") => `<form method="post" action="${to}">${inner}<button class="${kind}">${esc(label)}</button></form>`;
export const wrong = (text) => (text ? `<p class="wrong" role="alert">${esc(text)}</p>` : "");

export function picture(text) {
  const q = qr(0, "M");
  q.addData(text); q.make();
  const n = q.getModuleCount();
  let d = "";
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) if (q.isDark(y, x)) d += `M${x + 4} ${y + 4}h1v1h-1z`;
  return `<svg class="qr" viewBox="0 0 ${n + 8} ${n + 8}" role="img" aria-label="Code for your authenticator app"><path fill="#fff" d="M0 0h${n + 8}v${n + 8}H0z"/><path d="${d}"/></svg>`;
}
