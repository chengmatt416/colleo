//! Optional Dexter-1 pointer lane client (msgpack over WebSocket).
//! Port of `src/colleo/point/wire.py` & `dexter.py`.

use colleo_config::{Config, is_loopback};
use serde::{Deserialize, Serialize};
use url::Url;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PointResult {
    pub x: f64,
    pub y: f64,
    pub action: String,
    pub confidence: f64,
}

/// Refuse cleartext `ws://` to non-loopback hosts unless explicitly allowed.
pub fn validate_dexter_url(raw: &str, allow_cleartext: bool) -> Result<String, String> {
    let u = Url::parse(raw).map_err(|_| "invalid Dexter URL".to_string())?;
    match u.scheme() {
        "wss" => Ok(raw.to_string()),
        "ws" => {
            if is_loopback(u.host_str()) || allow_cleartext {
                Ok(raw.to_string())
            } else {
                Err("refusing cleartext ws:// to non-loopback Dexter server; use wss:// or SSH tunnel".into())
            }
        }
        _ => Err("Dexter URL must use ws:// or wss://".into()),
    }
}

pub fn encode_request(instruction: &str, jpeg: &[u8]) -> Result<Vec<u8>, String> {
    let payload = serde_json::json!({
        "instruction": instruction,
        "image_len": jpeg.len(),
    });
    rmp_serde::to_vec(&payload).map_err(|e| e.to_string())
}

pub fn is_enabled(cfg: &Config) -> bool {
    !cfg.pointer.trim().is_empty() && (!cfg.dexter_url.trim().is_empty() || cfg.pointer.contains("ws"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dexter_url_rejects_remote_cleartext() {
        assert!(validate_dexter_url("ws://127.0.0.1:8080/ws", false).is_ok());
        assert!(validate_dexter_url("wss://dexter.example.com/ws", false).is_ok());
        assert!(validate_dexter_url("ws://dexter.example.com/ws", false).is_err());
        assert!(validate_dexter_url("ws://dexter.example.com/ws", true).is_ok());
    }
}
