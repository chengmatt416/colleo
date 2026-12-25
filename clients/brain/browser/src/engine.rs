//! Background browser engine manager.
//! Picks Ardia WebKit by default on <= 8 GB Macs (`cfg.resolved_browser_engine(ram_gb)`),
//! with Chromium fallback when requested or when WebKit is unavailable.

use std::path::{Path, PathBuf};

use colleo_config::Config;
#[cfg(unix)]
use serde_json::{Value, json};
#[cfg(unix)]
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

pub const CHROMIUM: &str = "chromium";
pub const WEBKIT: &str = "webkit";
pub const OFF: &str = "off";

#[derive(Debug, Clone)]
pub struct EngineSelection {
    pub engine: &'static str, // "webkit" | "chromium"
    pub reason: String,
    pub root: PathBuf,
}

pub fn default_home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join(".colleo")
        .join("browser")
}

pub fn select_engine(cfg: &Config, ram_gb: u64, root: PathBuf) -> EngineSelection {
    let chosen = cfg.resolved_browser_engine(ram_gb);
    let reason = if cfg.browser_engine.eq_ignore_ascii_case("auto") {
        if chosen == WEBKIT {
            format!("auto: {ram_gb} GB RAM <= 8 GB -> Ardia WebKit default for lower memory")
        } else {
            format!("auto: {ram_gb} GB RAM > 8 GB -> Chromium")
        }
    } else {
        format!("configured: {}", cfg.browser_engine)
    };
    EngineSelection {
        engine: chosen,
        reason,
        root,
    }
}

pub fn webkit_argv(exe: &Path, root: &Path, store_id: &str, how: &str, urls: &[String]) -> Vec<String> {
    let mut argv = vec![
        exe.to_string_lossy().into_owned(),
        "--folder".into(),
        root.to_string_lossy().into_owned(),
        "--store".into(),
        store_id.to_string(),
        "--how".into(),
        how.to_string(),
    ];
    argv.extend(urls.iter().cloned());
    argv
}

#[cfg(unix)]
pub async fn ask_webkit(root: &Path, request: &Value) -> Result<Value, String> {
    let sock = root.join("webkit.sock");
    let stream = tokio::net::UnixStream::connect(&sock)
        .await
        .map_err(|e| format!("Colleo WebKit browser unavailable: {e}"))?;
    let (r, mut w) = stream.into_split();
    w.write_all(format!("{request}\n").as_bytes())
        .await
        .map_err(|e| e.to_string())?;
    w.flush().await.map_err(|e| e.to_string())?;
    let mut line = String::new();
    BufReader::new(r)
        .read_line(&mut line)
        .await
        .map_err(|e| e.to_string())?;
    let reply: Value = serde_json::from_str(&line).unwrap_or_else(|_| json!({}));
    if reply.get("success").and_then(Value::as_bool) != Some(true) {
        return Err(reply
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("Colleo's browser gave no answer.")
            .to_string());
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefers_webkit_on_8gb_mac_and_chromium_above() {
        let cfg = Config::default();
        let low = select_engine(&cfg, 8, PathBuf::from("/tmp/b"));
        assert_eq!(low.engine, WEBKIT);
        let high = select_engine(&cfg, 16, PathBuf::from("/tmp/b"));
        assert_eq!(high.engine, CHROMIUM);
    }
}
