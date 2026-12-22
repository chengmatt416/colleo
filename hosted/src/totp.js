// Codes from an authenticator app (RFC 6238: SHA-1, 30 seconds, 6 digits) and the sealing of their secret.
import { b64, enc, random, same, unb64 } from "./tools.js";

const ABC = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
export function base32(bytes) {
  let bits = 0, n = 0, out = "";
  for (const b of bytes) {
    n = (n << 8) | b; bits += 8;
    while (bits >= 5) { out += ABC[(n >>> (bits - 5)) & 31]; bits -= 5; }
    n &= (1 << bits) - 1;
  }
  return bits ? out + ABC[(n << (5 - bits)) & 31] : out;
}

export async function code(secret, step) {
  const key = await crypto.subtle.importKey("raw", secret, { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const at = new DataView(new ArrayBuffer(8));
  at.setUint32(0, Math.floor(step / 2 ** 32)); at.setUint32(4, step >>> 0);
  const h = new DataView(await crypto.subtle.sign("HMAC", key, at.buffer));
  return String((h.getUint32(h.getUint8(19) & 15) & 0x7fffffff) % 1_000_000).padStart(6, "0");
}

/** The 30-second step a code belongs to (one early or late is fine), or 0. A step works once. */
export async function step(secret, given, last, now = Date.now()) {
  const at = Math.floor(now / 30_000);
  let found = 0;
  for (const s of [at - 1, at, at + 1]) if (s > last && same(await code(secret, s), given)) found = s;
  return found;
}

const sealing = (env) => crypto.subtle.importKey("raw", unb64(env.SEAL_KEY), "AES-GCM", false, ["encrypt", "decrypt"]);
export async function seal(env, account, bytes) {
  const iv = random(12);
  return `${b64(iv)}.${b64(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(account) }, await sealing(env), bytes))}`;
}
export async function open(env, account, text) {
  const [iv, box] = text.split(".").map(unb64);
  return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: enc.encode(account) }, await sealing(env), box));
}
