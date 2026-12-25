//! Local CLI-backed providers (`chatgpt:` via Codex CLI, `antigravity:` via `agy`,
//! and opt-in `claude-plan:` gated strictly on `COLLEO_RISKY_CLAUDE=1`).
//! Never reads or copies foreign credential files; runs each CLI with a trimmed env.

use std::process::Stdio;
use std::time::Duration;

use serde_json::json;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;

use crate::accounts::{child_env, find_cli, home_dir};
use crate::types::{Delta, Frame, Message, Provider, ProviderError, StreamSender, StreamTiming};

pub struct ClaudePlanProvider {
    pub model: String,
    pub name: String,
}

impl ClaudePlanProvider {
    pub fn new(model: impl Into<String>) -> Self {
        let m = model.into();
        let model = if m.is_empty() { "haiku".into() } else { m };
        Self {
            name: format!("claude-plan:{model}"),
            model,
        }
    }
}

impl Provider for ClaudePlanProvider {
    fn name(&self) -> &str {
        &self.name
    }

    async fn stream_into(
        &self,
        messages: &[Message],
        images: &[Frame],
        _max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError> {
        if std::env::var("COLLEO_RISKY_CLAUDE").as_deref() != Ok("1") {
            return Err(ProviderError::new(
                "claude-plan is disabled unless COLLEO_RISKY_CLAUDE=1 is explicitly enabled",
            ));
        }
        let exe = find_cli("claude", &home_dir())
            .ok_or_else(|| ProviderError::new("Claude Code is not installed on this computer"))?;
        let system: String = messages
            .iter()
            .filter(|m| m.role == "system" && !m.content.is_empty())
            .map(|m| m.content.as_str())
            .collect::<Vec<_>>()
            .join("\n\n");
        let convo: String = messages
            .iter()
            .filter(|m| m.role != "system" && !m.content.is_empty())
            .map(|m| format!("[{}]\n{}", m.role, m.content))
            .collect::<Vec<_>>()
            .join("\n\n");
        let mut blocks: Vec<serde_json::Value> = images
            .iter()
            .map(|f| json!({"type": "image", "source": {"type": "base64", "media_type": f.mime, "data": f.b64()}}))
            .collect();
        blocks.push(json!({"type": "text", "text": if convo.is_empty() { "Look at the screen and write the next lines." } else { &convo }}));
        let mut timing = StreamTiming::default();
        let mut child = Command::new(exe)
            .args([
                "-p",
                "--model",
                &self.model,
                "--input-format",
                "stream-json",
                "--output-format",
                "stream-json",
                "--verbose",
                "--include-partial-messages",
                "--tools",
                "",
                "--strict-mcp-config",
                "--setting-sources",
                "",
                "--no-session-persistence",
                "--system-prompt",
                &system,
            ])
            .current_dir(std::env::temp_dir())
            .env_clear()
            .envs(child_env())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .map_err(|e| ProviderError::new(format!("failed to start claude: {e}")))?;
        timing.mark_headers();
        if let Some(mut stdin) = child.stdin.take() {
            let line = format!(
                "{}\n",
                json!({"type": "user", "message": {"role": "user", "content": blocks}})
            );
            let _ = stdin.write_all(line.as_bytes()).await;
            let _ = stdin.flush().await;
            drop(stdin);
        }
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| ProviderError::new("claude stdout unavailable"))?;
        let mut lines = BufReader::new(stdout).lines();
        let mut said = false;
        while let Ok(Some(line)) = tokio::time::timeout(Duration::from_secs(60), lines.next_line())
            .await
            .map_err(|_| ProviderError::new("Claude Code stopped answering"))?
        {
            let Ok(v) = serde_json::from_str::<serde_json::Value>(&line) else {
                continue;
            };
            match v.get("type").and_then(serde_json::Value::as_str) {
                Some("stream_event") => {
                    if v["event"]["delta"]["type"].as_str() == Some("text_delta")
                        && let Some(t) = v["event"]["delta"]["text"].as_str()
                        && !t.is_empty()
                    {
                        timing.mark_token();
                        said = true;
                        let _ = tx.try_send(Ok(Delta::Plain(t.to_string())));
                    }
                }
                Some("result") => {
                    let text = v["result"].as_str().unwrap_or("");
                    if v["is_error"].as_bool() == Some(true) || v["subtype"].as_str() != Some("success") {
                        return Err(ProviderError::new(format!(
                            "Claude Code: {}",
                            text.chars().take(200).collect::<String>()
                        )));
                    }
                    if !said && !text.is_empty() {
                        timing.mark_token();
                        let _ = tx.try_send(Ok(Delta::Plain(text.to_string())));
                    }
                    break;
                }
                _ => {}
            }
        }
        timing.mark_done();
        let _ = child.kill().await;
        Ok(timing)
    }
}

pub struct CodexPlanProvider {
    pub model: String,
    pub name: String,
}

impl CodexPlanProvider {
    pub fn new(model: impl Into<String>) -> Self {
        let m = model.into();
        let model = if m.is_empty() { "default".into() } else { m };
        Self {
            name: format!("chatgpt:{model}"),
            model,
        }
    }
}

impl Provider for CodexPlanProvider {
    fn name(&self) -> &str {
        &self.name
    }

    async fn stream_into(
        &self,
        messages: &[Message],
        _images: &[Frame],
        _max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError> {
        let exe = find_cli("codex", &home_dir())
            .ok_or_else(|| ProviderError::new("Codex CLI is not installed on this computer"))?;
        let prompt: String = messages
            .iter()
            .map(|m| format!("[{}]\n{}", m.role, m.content))
            .collect::<Vec<_>>()
            .join("\n\n");
        let mut timing = StreamTiming::default();
        let mut cmd = Command::new(exe);
        cmd.arg("exec")
            .arg("--skip-git-repo-check")
            .arg("--sandbox")
            .arg("read-only");
        if self.model != "default" {
            cmd.args(["--model", &self.model]);
        }
        cmd.arg("-")
            .current_dir(std::env::temp_dir())
            .env_clear()
            .envs(child_env())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        let mut child = cmd
            .spawn()
            .map_err(|e| ProviderError::new(format!("failed to start codex: {e}")))?;
        timing.mark_headers();
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(prompt.as_bytes()).await;
            let _ = stdin.flush().await;
            drop(stdin);
        }
        let out = tokio::time::timeout(Duration::from_secs(90), child.wait_with_output())
            .await
            .map_err(|_| ProviderError::new("Codex CLI timed out"))?
            .map_err(|e| ProviderError::new(format!("Codex CLI failed: {e}")))?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr);
            return Err(ProviderError::new(format!(
                "Codex CLI: {}",
                err.chars().take(200).collect::<String>()
            )));
        }
        let text = String::from_utf8_lossy(&out.stdout).to_string();
        if !text.is_empty() {
            timing.mark_token();
            let _ = tx.try_send(Ok(Delta::Plain(text)));
        }
        timing.mark_done();
        Ok(timing)
    }
}
