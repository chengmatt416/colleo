//! Binary media header (`>BdI`), owner-token HMAC proof, task ID block allocator, and JSON envelopes.
//! Exact parity with `src/colleo/server/__init__.py` and `docs/PROTOCOL.md`.

use std::collections::HashSet;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

use hmac::{Hmac, KeyInit, Mac};
use serde_json::{Value, json};
use sha2::Sha256;

pub const MEDIA_HEADER_LEN: usize = 13; // >BdI: u8 + f64 + u32 big-endian
pub const MEDIA_FRAME: u8 = 1;
pub const MEDIA_MIC_PCM: u8 = 2;
pub const MEDIA_VOICE_PCM: u8 = 3;
pub const MEDIA_PHONE_VIDEO: u8 = 4;

pub const OWNER_TOKEN_ENV: &str = "COLLEO_OWNER_TOKEN";
pub const OWNER_APP_ROLE: &[u8] = b"colleo owner app\n";
pub const OWNER_BRAIN_ROLE: &[u8] = b"colleo owner brain\n";

const TASK_ID_BLOCK: u64 = 100_000;

pub fn pack_media_header(kind: u8, ts: f64, seq: u32) -> [u8; MEDIA_HEADER_LEN] {
    let mut out = [0u8; MEDIA_HEADER_LEN];
    out[0] = kind;
    out[1..9].copy_from_slice(&ts.to_be_bytes());
    out[9..13].copy_from_slice(&seq.to_be_bytes());
    out
}

pub fn unpack_media_header(msg: &[u8]) -> Result<(u8, f64, u32, &[u8]), &'static str> {
    if msg.len() < MEDIA_HEADER_LEN {
        return Err("media frame shorter than header");
    }
    let kind = msg[0];
    let ts = f64::from_be_bytes(msg[1..9].try_into().expect("8 bytes"));
    let seq = u32::from_be_bytes(msg[9..13].try_into().expect("4 bytes"));
    if !ts.is_finite() || ts < 0.0 {
        return Err("invalid timestamp");
    }
    Ok((kind, ts, seq, &msg[MEDIA_HEADER_LEN..]))
}

pub fn take_owner_token() -> Option<String> {
    let tok = std::env::var(OWNER_TOKEN_ENV).ok();
    // SAFETY: called once at startup on main thread before worker threads read env.
    unsafe { std::env::remove_var(OWNER_TOKEN_ENV) };
    tok.filter(|t| t.len() >= 32)
}

pub fn owner_proof_hex(token: &str, role: &[u8], nonce: &str) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(token.as_bytes()).expect("HMAC accepts any key");
    mac.update(role);
    mac.update(nonce.as_bytes());
    hex::encode(mac.finalize().into_bytes())
}

pub fn valid_nonce(nonce: &str) -> bool {
    (32..=128).contains(&nonce.len()) && nonce.bytes().all(|b| b.is_ascii_alphanumeric())
}

pub struct OwnerVerifier {
    token: Option<String>,
    used_nonces: Mutex<HashSet<String>>,
}

impl OwnerVerifier {
    pub fn new(token: Option<String>) -> Self {
        Self {
            token,
            used_nonces: Mutex::new(HashSet::new()),
        }
    }

    pub fn owner_only(&self) -> bool {
        self.token.is_some()
    }

    /// Verify and consume `owner_nonce` / `owner_proof` from `session.create` data.
    pub fn verify_and_pop(&self, data: &mut serde_json::Map<String, Value>) -> Option<String> {
        let nonce = data.remove("owner_nonce").and_then(|v| v.as_str().map(String::from));
        let presented = data.remove("owner_proof").and_then(|v| v.as_str().map(String::from));
        let _ = data.remove("owner_token"); // old raw-token form is rejected
        let token = self.token.as_deref()?;
        let nonce = nonce?;
        let presented = presented?;
        if !valid_nonce(&nonce) {
            return None;
        }
        let Ok(presented_bytes) = hex::decode(&presented) else {
            return None;
        };
        let mut mac = Hmac::<Sha256>::new_from_slice(token.as_bytes()).ok()?;
        mac.update(OWNER_APP_ROLE);
        mac.update(nonce.as_bytes());
        mac.verify_slice(&presented_bytes).ok()?;
        let mut used = self.used_nonces.lock().unwrap_or_else(|e| e.into_inner());
        if !used.insert(nonce.clone()) {
            return None;
        }
        Some(owner_proof_hex(token, OWNER_BRAIN_ROLE, &nonce))
    }
}

pub struct TaskIdAllocator {
    next: AtomicU64,
}

impl TaskIdAllocator {
    pub fn new_process_block() -> Self {
        static BLOCK: AtomicU64 = AtomicU64::new(0);
        static BASE: OnceLock<u64> = OnceLock::new();
        let base = *BASE.get_or_init(|| {
            let mut buf = [0u8; 8];
            let _ = getrandom::fill(&mut buf);
            // Random 35-bit prefix * 100_000 (stays below JS safe integer 2^53).
            let prefix = u64::from_le_bytes(buf) & ((1u64 << 35) - 1);
            prefix * TASK_ID_BLOCK
        });
        let idx = BLOCK.fetch_add(1, Ordering::Relaxed);
        Self {
            next: AtomicU64::new(base + idx * TASK_ID_BLOCK + 1),
        }
    }

    pub fn next_id(&self) -> u64 {
        self.next.fetch_add(1, Ordering::Relaxed)
    }
}

pub fn make_event(kind: &str, session_id: &str, ts: f64, data: Value) -> String {
    let mut id_bytes = [0u8; 16];
    let _ = getrandom::fill(&mut id_bytes);
    json!({
        "type": kind,
        "id": format!("evt_{}", hex::encode(id_bytes)),
        "session": session_id,
        "ts": ts,
        "data": data,
    })
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_header_roundtrip_and_owner_hmac_replay_block() {
        let h = pack_media_header(MEDIA_FRAME, 12.5, 42);
        let (k, ts, seq, body) = unpack_media_header(&h).unwrap();
        assert_eq!((k, ts, seq, body.len()), (MEDIA_FRAME, 12.5, 42, 0));

        let tok = "a".repeat(40);
        let nonce = "N".repeat(32);
        let proof = owner_proof_hex(&tok, OWNER_APP_ROLE, &nonce);
        let v = OwnerVerifier::new(Some(tok.clone()));
        let mut d = serde_json::Map::new();
        d.insert("owner_nonce".into(), json!(nonce));
        d.insert("owner_proof".into(), json!(proof));
        let ans = v.verify_and_pop(&mut d).unwrap();
        assert_eq!(ans, owner_proof_hex(&tok, OWNER_BRAIN_ROLE, &nonce));
        assert!(d.is_empty());
        // Replay of the same nonce must fail.
        let mut d2 = serde_json::Map::new();
        d2.insert("owner_nonce".into(), json!(nonce));
        d2.insert("owner_proof".into(), json!(proof));
        assert!(v.verify_and_pop(&mut d2).is_none());
    }
}
