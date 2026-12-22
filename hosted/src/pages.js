import qr from "qrcode-generator";

export const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
const HEAD = {
  "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store, no-transform", "Referrer-Policy": "same-origin", "X-Content-Type-Options": "nosniff",
  "Strict-Transport-Security": "max-age=31536000",
  // Payment and Google are where a form here may lead.
  "Content-Security-Policy": "default-src 'none'; style-src 'self'; img-src 'self' data:; form-action 'self' https://polar.sh https://*.polar.sh https://accounts.google.com; frame-ancestors 'none'; base-uri 'none'",
};

export function page(title, body, { status = 200, headers = {} } = {}) {
  return new Response(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<title>${esc(title)} · Colleo</title><link rel="icon" href="/favicon.svg" type="image/svg+xml"><link rel="stylesheet" href="/account.css"></head>
<body><header><a href="/"><img src="/img/marble.svg" alt="" width="40" height="40"> Colleo</a></header>
<main><h1>${esc(title)}</h1>
${body}
</main><footer><a href="/privacy/">Privacy</a> <a href="/terms/">Terms</a></footer></body></html>`, { status, headers: { ...HEAD, ...headers } });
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
