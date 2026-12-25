//! macOS `sandbox-exec` confinement profile and stripped environment for virtual colleagues.
//! Port of `src/colleo/team/lock.py`.

use std::collections::BTreeMap;
use std::env;
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;

pub const SANDBOX_EXEC: &str = "/usr/bin/sandbox-exec";

const STATE_DIRS: &[&str] = &[".claude", ".codex", ".gemini", ".npm", ".cache", "Library/Caches"];
const STEERING_FILES: &[&str] = &[
    ".claude/settings.json",
    ".claude/settings.local.json",
    ".claude/CLAUDE.md",
    ".codex/config.toml",
    ".codex/AGENTS.md",
    ".codex/hooks.json",
    ".gemini/settings.json",
    ".gemini/GEMINI.md",
    ".gemini/antigravity-cli/settings.json",
];
const STEERING_DIRS: &[&str] = &[
    ".claude/hooks",
    ".claude/skills",
    ".claude/agents",
    ".claude/commands",
    ".claude/plugins",
    ".codex/rules",
    ".codex/skills",
    ".codex/plugins",
];
const SECRET_DIRS: &[&str] = &[
    ".ssh",
    ".aws",
    ".gnupg",
    ".netrc",
    ".config/gh",
    ".colleo",
    "Library/WebKit/ai.colleo.app.webkit",
    "Library/HTTPStorages/ai.colleo.app.webkit",
];

fn quote_sb(path: &Path) -> Result<String, String> {
    let text = path.to_string_lossy();
    if text.chars().any(|c| c.is_control()) {
        return Err("a folder name holds control characters".into());
    }
    Ok(format!("\"{}\"", text.replace('\\', "\\\\").replace('"', "\\\"")))
}

fn subpaths(paths: &[std::path::PathBuf]) -> Result<String, String> {
    let mut out = Vec::with_capacity(paths.len());
    for p in paths {
        out.push(format!("(subpath {})", quote_sb(p)?));
    }
    Ok(out.join(" "))
}

pub fn profile(
    copy: &Path,
    tmp: &Path,
    socket: Option<&Path>,
    home: &Path,
    browser_port: Option<u16>,
) -> Result<String, String> {
    let home = std::fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
    let copy = std::fs::canonicalize(copy).unwrap_or_else(|_| copy.to_path_buf());
    let tmp = std::fs::canonicalize(tmp).unwrap_or_else(|_| tmp.to_path_buf());
    let rx = regex::escape(&home.to_string_lossy()).replace('"', "\\\"");

    let mut write_allow = vec![copy.clone(), tmp.clone()];
    write_allow.extend(STATE_DIRS.iter().map(|s| home.join(s)));

    let mut steering: Vec<std::path::PathBuf> = STEERING_FILES.iter().map(|s| home.join(s)).collect();
    steering.extend(STEERING_DIRS.iter().map(|s| home.join(s)));

    let secrets: Vec<std::path::PathBuf> = SECRET_DIRS.iter().map(|s| home.join(s)).collect();
    let colleo_dir = home.join(".colleo");

    let mut lines = vec![
        "(version 1)".into(),
        "(allow default)".into(),
        "(deny file-write*)".into(),
        format!("(allow file-write* {}", subpaths(&write_allow)?),
        format!("  (regex #\"^{rx}/\\.claude\\.json\") (regex #\"^/private/tmp/claude-[0-9a-f]+-cwd$\")"),
        "  (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/ptmx\")".into(),
        "  (regex #\"^/dev/(ttys[0-9]+|fd/.*|dtracehelper)$\"))".into(),
        format!("(deny file-write* {})", subpaths(&steering)?),
        format!("(deny file-read* {})", subpaths(&secrets)?),
        format!("(allow file-read* {})", subpaths(&[copy.clone(), tmp])?),
    ];
    for parent in copy.ancestors().skip(1) {
        if parent.starts_with(&colleo_dir) {
            lines.push(format!("(allow file-read-metadata (literal {}))", quote_sb(parent)?));
        }
    }
    lines.push(format!(
        "(deny network-outbound (remote unix-socket (subpath {})))",
        quote_sb(&colleo_dir)?
    ));
    lines.push("(deny appleevent-send)".into());
    lines.push("(deny lsopen)".into());
    lines.push("(deny process-exec (literal \"/usr/bin/osascript\") (literal \"/usr/bin/open\"))".into());
    if let Some(p) = browser_port {
        lines.push(format!("(deny network-outbound (remote tcp \"localhost:{p}\"))"));
    }
    if let Some(sock) = socket {
        let s = quote_sb(sock)?;
        lines.push(format!("(allow network-outbound (remote unix-socket (literal {s})))"));
        lines.push(format!("(allow file-read* (literal {s}))"));
    }
    Ok(lines.join("\n"))
}

pub fn locked_argv(
    argv: &[String],
    copy: &Path,
    tmp: &Path,
    socket: Option<&Path>,
    home: &Path,
    browser_port: Option<u16>,
) -> Result<Vec<String>, String> {
    if !cfg!(target_os = "macos") || !Path::new(SANDBOX_EXEC).exists() {
        return Err("colleagues need macOS: this computer has no sandbox to keep them in their own copy".into());
    }
    let prof = profile(copy, tmp, socket, home, browser_port)?;
    let mut out = vec![SANDBOX_EXEC.into(), "-p".into(), prof];
    out.extend(argv.iter().cloned());
    Ok(out)
}

pub fn child_env(tmp: &Path) -> BTreeMap<String, String> {
    static DROP: OnceLock<Regex> = OnceLock::new();
    let drop_re = DROP.get_or_init(|| {
        Regex::new(r"(?i)KEY|TOKEN|SECRET|PASSWORD|CREDENTIAL|^SSH_|^COLLEO|^CLAUDE|^ANTHROPIC|^OPENAI|^GIT_")
            .expect("regex")
    });
    let mut out = BTreeMap::new();
    for (k, v) in env::vars() {
        if !drop_re.is_match(&k) {
            out.insert(k, v);
        }
    }
    let schemes = ["https://", "http://", "ssh://", "git@", "git://", "/", "file://"];
    let mut idx = 0usize;
    for s in schemes {
        out.insert(
            format!("GIT_CONFIG_KEY_{idx}"),
            "url.colleo-no-push:.pushInsteadOf".into(),
        );
        out.insert(format!("GIT_CONFIG_VALUE_{idx}"), s.into());
        idx += 1;
    }
    out.insert(format!("GIT_CONFIG_KEY_{idx}"), "credential.helper".into());
    out.insert(format!("GIT_CONFIG_VALUE_{idx}"), String::new());
    idx += 1;
    out.insert(format!("GIT_CONFIG_KEY_{idx}"), "commit.gpgsign".into());
    out.insert(format!("GIT_CONFIG_VALUE_{idx}"), "false".into());
    idx += 1;
    out.insert("GIT_CONFIG_COUNT".into(), idx.to_string());
    out.insert("GIT_TERMINAL_PROMPT".into(), "0".into());
    out.insert("TMPDIR".into(), tmp.to_string_lossy().into_owned());
    out.insert("CLAUDE_CODE_TMPDIR".into(), tmp.to_string_lossy().into_owned());
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sandbox_profile_denies_secrets_steering_and_osascript() {
        let home = std::path::PathBuf::from("/").join("Users").join("tester");
        let p = profile(
            Path::new("/tmp/colleo-copy"),
            Path::new("/tmp/colleo-tmp"),
            None,
            &home,
            Some(9222),
        )
        .unwrap();
        assert!(p.contains("(deny file-write*)"));
        assert!(p.contains(".ssh"));
        assert!(p.contains(".claude/settings.json"));
        assert!(p.contains("/usr/bin/osascript"));
        assert!(p.contains("localhost:9222"));
    }
}
