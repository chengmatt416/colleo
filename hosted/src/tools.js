export const enc = new TextEncoder();
export const DAY = 86_400_000;
export const hex = (b) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
export const b64 = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export const unb64 = (s) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
export const random = (n) => crypto.getRandomValues(new Uint8Array(n));
export const digest = async (s) => hex(await crypto.subtle.digest("SHA-256", enc.encode(s)));
export const same = (a, b) => {
  const x = enc.encode(String(a)), y = enc.encode(String(b));
  return x.length === y.length && crypto.subtle.timingSafeEqual(x, y);
};
export const cookie = (request, name) => request.headers.get("Cookie")?.match(new RegExp(`(?:^|;\\s*)${name}=([^;]+)`))?.[1];
export const problem = (status, error, more = {}) => Response.json({ error, ...more }, { status, headers: { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" } });
