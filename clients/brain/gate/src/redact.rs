//! Scrub credentials from text before it is shown or logged.
//! Port of `src/colleo/redact.py`.

use std::collections::HashSet;
use std::sync::{Mutex, OnceLock};

use regex::Regex;

pub const MARK: &str = "[redacted]";
pub const MAX_SCAN: usize = 64 * 1024;
const MIN_SECRET_LEN: usize = 8;

const DEFAULT_KEY_ENVS: &[&str] = &[
    "OPENAI_API_KEY",
    "ANTHROPIC_API_KEY",
    "CLAUDE_API_KEY",
    "GEMINI_API_KEY",
    "GOOGLE_API_KEY",
    "OPENROUTER_API_KEY",
    "DEEPSEEK_API_KEY",
    "AI_GATEWAY_API_KEY",
    "GROQ_API_KEY",
    "XAI_API_KEY",
    "MISTRAL_API_KEY",
    "QWEN_API_KEY",
    "DASHSCOPE_API_KEY",
    "MOONSHOT_API_KEY",
    "ZAI_API_KEY",
    "TOGETHER_API_KEY",
    "FIREWORKS_API_KEY",
    "CEREBRAS_API_KEY",
    "TYPESAFE_API_KEY",
    "COLLEO_MCP_TOKEN",
    "COLLEO_DEXTER_KEY",
    "DEXTER_SERVER_KEY",
    "OLLAMA_API_KEY",
    "OPENAI_COMPATIBLE_API_KEY",
];

fn extra_envs() -> &'static Mutex<HashSet<String>> {
    static E: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
    E.get_or_init(|| Mutex::new(HashSet::new()))
}

pub fn remember_env(name: &str) {
    if !name.is_empty() {
        extra_envs()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(name.to_string());
    }
}

pub fn configured_secrets() -> Vec<String> {
    let mut vals: HashSet<String> = HashSet::new();
    let extras = extra_envs().lock().unwrap_or_else(|e| e.into_inner()).clone();
    for (k, v) in std::env::vars() {
        let ku = k.to_ascii_uppercase();
        if v.len() >= MIN_SECRET_LEN
            && (DEFAULT_KEY_ENVS.contains(&k.as_str())
                || extras.contains(&k)
                || ku.ends_with("_API_KEY")
                || ku.ends_with("_KEY")
                || ku.ends_with("_TOKEN")
                || ku.ends_with("_SECRET"))
        {
            vals.insert(v);
        }
    }
    let mut out: Vec<String> = vals.into_iter().collect();
    out.sort_by_key(|s| std::cmp::Reverse(s.len()));
    out
}

fn scrub_url_credentials(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut first = true;
    for part in text.split_inclusive(char::is_whitespace) {
        let _ = first;
        first = false;
        let ws_start = part.find(char::is_whitespace).unwrap_or(part.len());
        let (tok, ws) = part.split_at(ws_start);
        if let Some(scheme_end) = tok.find("://")
            && let Some(at) = tok.rfind('@')
            && at >= scheme_end + 3
        {
            out.push_str(&tok[..scheme_end + 3]);
            out.push_str(MARK);
            out.push_str(&tok[at..]);
        } else {
            out.push_str(tok);
        }
        out.push_str(ws);
    }
    out
}

/// Scrub configured env secret values, `extra` values, URL credentials, and common token shapes.
pub fn redact(text: &str, extra: &[&str]) -> String {
    if text.is_empty() {
        return String::new();
    }
    let mut end = MAX_SCAN.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    let mut s = scrub_url_credentials(&text[..end]);

    let mut secrets: Vec<String> = configured_secrets();
    for e in extra {
        if e.len() >= MIN_SECRET_LEN {
            secrets.push((*e).to_string());
        }
    }
    secrets.sort_by_key(|v| std::cmp::Reverse(v.len()));
    secrets.dedup();
    for secret in secrets {
        if s.contains(&secret) {
            s = s.replace(&secret, MARK);
        }
    }

    static RULES: OnceLock<Vec<(Regex, &'static str)>> = OnceLock::new();
    let rules = RULES.get_or_init(|| {
        vec![
            (Regex::new(r"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=\-]{6,}").unwrap(), "$1 [redacted]"),
            (
                Regex::new(r#"(?i)([?&;](?:key|api[_-]?key|apikey|access[_-]?token|token|secret|sig|signature|x-amz-signature|x-amz-security-token|x-amz-credential|x-goog-signature|x-goog-credential)=)[^&\s"'<>]+"#).unwrap(),
                "${1}[redacted]",
            ),
            (
                Regex::new(r#"(?i)((?:x-goog-api-key|x-api-key|api[_-]?key|access[_-]?token)"?\s*[:=]\s*"?)[^\s"',;&}]{6,}"#).unwrap(),
                "${1}[redacted]",
            ),
            (
                Regex::new(r#"(?i)(\b(?:signature|accountkey|sharedaccesskey|sharedaccesssignature)"?\s*=\s*"?)[^\s"',;&}]{6,}"#).unwrap(),
                "${1}[redacted]",
            ),
            (Regex::new(r"\bsk-[A-Za-z0-9_\-]{8,}").unwrap(), MARK),
            (Regex::new(r"\bxox[abposr]-[A-Za-z0-9\-]{8,}").unwrap(), MARK),
            (Regex::new(r"\bvck_[A-Za-z0-9_\-]{16,}").unwrap(), MARK),
            (Regex::new(r"\bAIza[0-9A-Za-z_\-]{30,}").unwrap(), MARK),
            (Regex::new(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}").unwrap(), MARK),
        ]
    });
    for (re, repl) in rules {
        s = re.replace_all(&s, *repl).into_owned();
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scrubs_tokens_urls_and_extra_secrets() {
        let out = redact(
            "Authorization: Bearer sk-or-v1-1234567890abcdef and https://user:pw@proxy:8080/x",
            &[],
        );
        assert!(!out.contains("1234567890abcdef"));
        assert!(!out.contains("pw@"));
        assert!(out.contains("https://[redacted]@proxy:8080/x"));
        let synthetic_param = ["abc", "123", "456", "789"].concat();
        let out2 = redact(&format!("failed with ?api_key={synthetic_param}"), &[]);
        assert_eq!(out2, "failed with ?api_key=[redacted]");
        let out3 = redact("my secret customvalue123", &["customvalue123"]);
        assert_eq!(out3, "my secret [redacted]");
    }
}
