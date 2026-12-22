// Web Push without a library: VAPID (RFC 8292) and aes128gcm (RFC 8291).

const enc = new TextEncoder();
export const b64 = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export const unb64 = (s) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
const join = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
};
async function hkdf(salt, secret, info, length) {
  const k = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, length * 8));
}

/** A new key pair for this server: {pub, jwk}. */
export async function newKeys() {
  const k = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  return { pub: b64(await crypto.subtle.exportKey("raw", k.publicKey)), jwk: await crypto.subtle.exportKey("jwk", k.privateKey) };
}

/** The body of a push message. `test` fixes the random parts for the RFC's example. */
export async function encrypt(text, p256dh, auth, test) {
  const theirs = unb64(p256dh), curve = { name: "ECDH", namedCurve: "P-256" };
  const mine = test?.keys ?? (await crypto.subtle.generateKey(curve, true, ["deriveBits"]));
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", mine.publicKey));
  const salt = test?.salt ?? crypto.getRandomValues(new Uint8Array(16));
  const peer = await crypto.subtle.importKey("raw", theirs, curve, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: peer }, mine.privateKey, 256));
  const ikm = await hkdf(unb64(auth), shared, join(enc.encode("WebPush: info\0"), theirs, pub), 32);
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);
  const aes = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, aes, join(enc.encode(text), new Uint8Array([2]))));
  return join(salt, new Uint8Array([0, 0, 16, 0, pub.length]), pub, sealed);
}

const HOSTS = /(^|\.)(push\.apple\.com|fcm\.googleapis\.com|push\.services\.mozilla\.com|notify\.windows\.com)$/;

/** A phone's subscription, checked: messages only ever go to the browsers' push services. */
export function subscription(s) {
  const u = new URL(String(s?.endpoint));
  if (u.protocol !== "https:" || !HOSTS.test(u.hostname) || unb64(s.keys.p256dh).length !== 65 || unb64(s.keys.auth).length !== 16) throw new Error("not a push subscription");
  return { endpoint: u.href, p256dh: s.keys.p256dh, auth: s.keys.auth };
}

/** Send one message. False: the phone took its permission back. */
export async function push(sub, message, vapid, contact, urgent) {
  const key = await crypto.subtle.importKey("jwk", vapid.jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const part = (o) => b64(enc.encode(JSON.stringify(o)));
  const claim = `${part({ typ: "JWT", alg: "ES256" })}.${part({ aud: new URL(sub.endpoint).origin, exp: Math.floor(Date.now() / 1000) + 43200, sub: contact })}`;
  const sig = b64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(claim)));
  const r = await fetch(sub.endpoint, {
    method: "POST",
    headers: { Authorization: `vapid t=${claim}.${sig}, k=${vapid.pub}`, "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream", TTL: urgent ? "3600" : "14400", Urgency: urgent ? "high" : "normal" },
    body: await encrypt(JSON.stringify(message), sub.p256dh, sub.auth),
  });
  await r.body?.cancel();
  if (!r.ok && r.status !== 404 && r.status !== 410) console.error(JSON.stringify({ at: "push", status: r.status }));
  return r.status !== 404 && r.status !== 410;
}
