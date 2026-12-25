//! Unified MCP crate: dual Staff+Control MCP, single batched office tool, and bearer-token validator.

pub mod dual;
pub mod office;

use serde_json::{Value, json};
#[cfg(unix)]
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

/// Verify `Authorization: Bearer <COLLEO_MCP_TOKEN>` in constant time.
pub fn verify_bearer(header: Option<&str>, expected_token: &str) -> bool {
    if expected_token.len() < 32 || !expected_token.is_ascii() || expected_token.contains(' ') {
        return false;
    }
    let Some(h) = header else { return false };
    let Some(tok) = h.strip_prefix("Bearer ") else {
        return false;
    };
    if tok.len() != expected_token.len() {
        return false;
    }
    tok.bytes()
        .zip(expected_token.bytes())
        .fold(0u8, |acc, (a, b)| acc | (a ^ b))
        == 0
}

/// Forward one JSON control request to the running Colleo brain Unix socket.
#[cfg(unix)]
pub async fn call_control_socket(sock_path: &std::path::Path, req: &Value) -> Result<Value, String> {
    let stream = tokio::net::UnixStream::connect(sock_path)
        .await
        .map_err(|e| format!("control socket unavailable: {e}"))?;
    let (r, mut w) = stream.into_split();
    w.write_all(format!("{req}\n").as_bytes())
        .await
        .map_err(|e| e.to_string())?;
    w.flush().await.map_err(|e| e.to_string())?;
    let mut line = String::new();
    BufReader::new(r)
        .read_line(&mut line)
        .await
        .map_err(|e| e.to_string())?;
    let resp: Value = serde_json::from_str(&line).map_err(|_| "invalid control reply".to_string())?;
    if let Some(err) = resp.get("error").and_then(Value::as_str) {
        return Err(err.to_string());
    }
    Ok(resp.get("value").cloned().unwrap_or(Value::Null))
}

pub fn tools_manifest() -> Value {
    json!([
        { "name": "colleo_observe", "description": "Return latest JPEG frame, sequence, mode, label, and tasks." },
        { "name": "colleo_run_task", "description": "Start a task in the active mode." },
        { "name": "colleo_task_status", "description": "Look up one task by task_id." },
        { "name": "colleo_tasks", "description": "List active, queued, done, and stopped tasks." },
        { "name": "colleo_act", "description": "Run validated command lines through safety." },
        { "name": "colleo_decide", "description": "Ask predicate, choice, or score questions about the screen." },
        { "name": "colleo_stop", "description": "Cancel the running task and pending commands." },
        { "name": "colleo_set_mode", "description": "Select a supported mode while idle." },
        { "name": "colleo_office", "description": "Run up to 12 batched document/sheet/slide steps." }
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bearer_validation_rejects_short_or_wrong_tokens() {
        let good = "a".repeat(32);
        assert!(verify_bearer(Some(&format!("Bearer {good}")), &good));
        assert!(!verify_bearer(Some("Bearer wrong"), &good));
        assert!(!verify_bearer(Some("Bearer short"), "short"));
        assert!(!verify_bearer(None, &good));
    }
}
