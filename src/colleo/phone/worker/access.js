// Who is asking. Cloudflare Access signs in everyone before a request gets
// here; this checks its signature again, so a Worker that Access does not
// protect answers nobody.

const bytes = (s) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
const json = (s) => JSON.parse(new TextDecoder().decode(bytes(s)));

// Access's public keys: the same for every request, so they may be kept.
let keys = new Map();
let asked = 0;

async function key(env, kid) {
  if (!keys.has(kid) && Date.now() - asked > 10_000) {
    asked = Date.now();
    const r = await fetch(`${env.TEAM_DOMAIN}/cdn-cgi/access/certs`);
    if (!r.ok) throw new Error(`Access keys: ${r.status}`);
    const found = new Map();
    for (const k of (await r.json()).keys) {
      found.set(k.kid, await crypto.subtle.importKey("jwk", k, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]));
    }
    keys = found;
  }
  return keys.get(kid);
}

/** {mac: true}, {email} or null. */
export async function visitor(request, env) {
  if (!env.TEAM_DOMAIN || !env.ACCESS_AUD || !env.MAC_ID) return null; // not set up: closed
  const token = request.headers.get("Cf-Access-Jwt-Assertion") || "";
  const [head, body, sig] = token.split(".");
  if (!sig) return null;
  try {
    const h = json(head), c = json(body);
    const k = h.alg === "RS256" && (await key(env, h.kid));
    if (!k || !(await crypto.subtle.verify("RSASSA-PKCS1-v1_5", k, bytes(sig), new TextEncoder().encode(`${head}.${body}`)))) return null;
    const now = Date.now() / 1000;
    if (c.iss !== env.TEAM_DOMAIN || ![c.aud].flat().includes(env.ACCESS_AUD) || !(c.exp > now) || c.nbf > now + 60) return null;
    if (c.common_name) return c.common_name === env.MAC_ID ? { mac: true } : null;
    return c.email ? { email: c.email } : null;
  } catch (e) {
    console.error(JSON.stringify({ at: "access", error: String(e) }));
    return null;
  }
}
