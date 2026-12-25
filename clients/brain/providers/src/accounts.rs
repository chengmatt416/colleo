//! Probe locally signed-in agent CLIs (`codex`, `claude`, `agy`) using trusted executables and trimmed env.
//! Port of `src/colleo/accounts.py`.

use std::collections::{BTreeMap, HashSet};
use std::env;
#[cfg(unix)]
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use serde_json::Value;
use tokio::process::Command;

pub const TIMEOUT: Duration = Duration::from_secs(5);
pub const LIMIT: usize = 64 * 1024;

pub const SIGNED_IN: &str = "signed-in";
pub const API_KEY_ONLY: &str = "api-key-only";
pub const SIGNED_OUT: &str = "signed-out";
pub const UNKNOWN: &str = "unknown";
pub const TIMED_OUT: &str = "timed-out";
pub const MISSING: &str = "missing";

const KEEP_ENV_KEYS: &[&str] = &[
    "HOME",
    "USER",
    "LOGNAME",
    "PATH",
    "TMPDIR",
    "TEMP",
    "TMP",
    "SHELL",
    "LANG",
    "LC_ALL",
    "TERM",
    "XDG_CONFIG_HOME",
    "XDG_DATA_HOME",
    "XDG_CACHE_HOME",
    "USERPROFILE",
    "APPDATA",
    "LOCALAPPDATA",
    "CLAUDE_CONFIG_DIR",
    "CODEX_HOME",
];

#[derive(Debug, Clone, Copy)]
pub struct AgentCli {
    pub id: &'static str,
    pub binary: &'static str,
    pub args: &'static [&'static str],
    pub account: &'static str,
    pub route: &'static str,
}

pub const CLIS: &[AgentCli] = &[
    AgentCli {
        id: "codex",
        binary: "codex",
        args: &["login", "status"],
        account: "ChatGPT",
        route: "provider chatgpt: (no API key)",
    },
    AgentCli {
        id: "claude",
        binary: "claude",
        args: &["auth", "status"],
        account: "Claude",
        route: "an Anthropic API key (other apps may not use a Claude plan)",
    },
    AgentCli {
        id: "antigravity",
        binary: "agy",
        args: &["login", "--status"],
        account: "Antigravity",
        route: "colleagues only (the main model needs an API key or a ChatGPT plan)",
    },
];

pub fn home_dir() -> PathBuf {
    env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

pub fn candidate_dirs(home: &Path) -> Vec<PathBuf> {
    let mut dirs = vec![
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
        home.join(".local/bin"),
        home.join(".npm-global/bin"),
        home.join(".codex/bin"),
        home.join(".antigravity/bin"),
        PathBuf::from("/usr/bin"),
    ];
    if let Ok(path) = env::var("PATH") {
        for p in env::split_paths(&path) {
            if p.is_absolute() {
                dirs.push(p);
            }
        }
    }
    dirs
}

#[cfg(unix)]
pub fn trusted_executable(path: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    meta.is_file() && (meta.mode() & 0o111 != 0) && (meta.mode() & 0o002 == 0)
}

#[cfg(not(unix))]
pub fn trusted_executable(path: &Path) -> bool {
    path.is_file()
}

pub fn find_cli(binary: &str, home: &Path) -> Option<PathBuf> {
    let mut seen = HashSet::new();
    for dir in candidate_dirs(home) {
        if !seen.insert(dir.clone()) {
            continue;
        }
        let candidate = dir.join(binary);
        if trusted_executable(&candidate) {
            return Some(candidate);
        }
        #[cfg(windows)]
        {
            let exe = dir.join(format!("{binary}.exe"));
            if trusted_executable(&exe) {
                return Some(exe);
            }
        }
    }
    None
}

/// Minimal child environment with API keys stripped so CLIs use their own sign-in only.
pub fn child_env() -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for k in KEEP_ENV_KEYS {
        if let Ok(v) = env::var(k) {
            out.insert((*k).to_string(), v);
        }
    }
    out
}

pub fn classify(id: &str, code: i32, text: &str) -> &'static str {
    match id {
        "codex" => {
            let t = text.to_ascii_lowercase();
            if code != 0 || t.contains("not logged in") {
                SIGNED_OUT
            } else if t.contains("chatgpt") {
                SIGNED_IN
            } else if t.contains("api key") {
                API_KEY_ONLY
            } else {
                UNKNOWN
            }
        }
        "claude" => {
            if code != 0 {
                return SIGNED_OUT;
            }
            let (Some(start), Some(end)) = (text.find('{'), text.rfind('}')) else {
                return UNKNOWN;
            };
            if end < start {
                return UNKNOWN;
            }
            match serde_json::from_str::<Value>(&text[start..=end]) {
                Ok(v) => match v.get("loggedIn").and_then(Value::as_bool) {
                    Some(true) => SIGNED_IN,
                    Some(false) => SIGNED_OUT,
                    None => UNKNOWN,
                },
                Err(_) => UNKNOWN,
            }
        }
        _ => {
            if code == 0 {
                SIGNED_IN
            } else {
                SIGNED_OUT
            }
        }
    }
}

pub async fn check_cli(cli: AgentCli, home: &Path, timeout: Duration) -> &'static str {
    let Some(exe) = find_cli(cli.binary, home) else {
        return MISSING;
    };
    let mut cmd = Command::new(&exe);
    cmd.args(cli.args)
        .current_dir(home)
        .env_clear()
        .envs(child_env())
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let Ok(child) = cmd.spawn() else {
        return TIMED_OUT;
    };
    let Ok(Ok(out)) = tokio::time::timeout(timeout, child.wait_with_output()).await else {
        return TIMED_OUT;
    };
    let mut combined = out.stdout;
    combined.extend_from_slice(&out.stderr);
    combined.truncate(LIMIT);
    let text = String::from_utf8_lossy(&combined);
    classify(cli.id, out.status.code().unwrap_or(1), &text)
}

pub async fn detect_all() -> BTreeMap<&'static str, &'static str> {
    let home = home_dir();
    let (codex, claude, agy) = tokio::join!(
        check_cli(CLIS[0], &home, TIMEOUT),
        check_cli(CLIS[1], &home, TIMEOUT),
        check_cli(CLIS[2], &home, TIMEOUT),
    );
    BTreeMap::from([(CLIS[0].id, codex), (CLIS[1].id, claude), (CLIS[2].id, agy)])
}

pub fn summary(found: &BTreeMap<&'static str, &'static str>) -> Vec<String> {
    CLIS.iter()
        .map(|c| {
            let state = found.get(c.id).copied().unwrap_or(MISSING);
            let word = match state {
                SIGNED_IN => "signed in",
                API_KEY_ONLY => "signed in with an API key",
                SIGNED_OUT => "not signed in",
                UNKNOWN => "sign-in state unknown",
                TIMED_OUT => "no answer within 5 s",
                _ => "not found",
            };
            if state == SIGNED_IN {
                format!("{} ({}): {word}; use {}", c.account, c.binary, c.route)
            } else {
                format!("{} ({}): {word}", c.account, c.binary)
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_cli_outputs() {
        assert_eq!(classify("codex", 0, "Logged in using ChatGPT"), SIGNED_IN);
        assert_eq!(classify("codex", 0, "Logged in using an API key"), API_KEY_ONLY);
        assert_eq!(classify("codex", 1, "Not logged in"), SIGNED_OUT);
        assert_eq!(classify("claude", 0, r#"{"loggedIn": true}"#), SIGNED_IN);
        assert_eq!(classify("claude", 0, r#"{"loggedIn": false}"#), SIGNED_OUT);
        assert_eq!(classify("antigravity", 0, ""), SIGNED_IN);
        assert_eq!(classify("antigravity", 1, ""), SIGNED_OUT);
    }
}
