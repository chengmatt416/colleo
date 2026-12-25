//! Single batched Office tool helpers (up to 12 steps, `$N` backrefs, safe path confinement, confirmation gate).
//! Port of `src/colleo/office/tool.py`.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use regex::Regex;
use serde_json::Value;

pub const MAX_STEPS: usize = 12;
pub const MAX_TEXT: usize = 12_000;
const ALLOWED_EXTS: &[&str] = &[
    "docx", "xlsx", "pptx", "pdf", "csv", "md", "html", "json", "zip", "png", "jpg", "jpeg", "gif", "webp",
];

fn re_asks() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"(^|_)(delete|send|share|publish|unpublish|connect|manage|settings|start|control|presenters|audience)(_|$)")
            .expect("regex")
    })
}

pub fn needs_confirmation(name: &str) -> bool {
    if name == "doc_comment"
        || name.starts_with("delete_slide_page")
        || name.starts_with("delete_visual_comment")
        || name.starts_with("delete_slide_file")
    {
        return false;
    }
    re_asks().is_match(name)
}

pub fn resolve_backref<'a>(value: &'a str, ids: &'a BTreeMap<usize, String>) -> Result<&'a str, String> {
    if let Some(rest) = value.strip_prefix('$')
        && !rest.is_empty()
        && rest.bytes().all(|b| b.is_ascii_digit())
    {
        let idx: usize = rest.parse().map_err(|_| "invalid step reference".to_string())?;
        return ids
            .get(&idx)
            .map(String::as_str)
            .ok_or_else(|| format!("step {idx} of this call returned no id"));
    }
    Ok(value)
}

pub fn confine_path(root: &Path, rel: &str, writing: bool) -> Result<PathBuf, String> {
    let root_canon = std::fs::canonicalize(root).map_err(|_| "office folder unavailable".to_string())?;
    let rel_path = Path::new(rel);
    if rel_path.is_absolute()
        || rel_path
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir))
    {
        return Err("the file must be in your own folder".into());
    }
    let ext = rel_path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    if !ALLOWED_EXTS.contains(&ext.as_str()) {
        return Err("that is no document, spreadsheet, presentation or picture".into());
    }
    if writing
        && rel_path
            .components()
            .any(|c| c.as_os_str().to_string_lossy().starts_with('.'))
    {
        return Err("hidden files are not written".into());
    }
    let full = root_canon.join(rel_path);
    if full == root_canon || !full.starts_with(&root_canon) {
        return Err("the file must be in your own folder".into());
    }
    Ok(full)
}

pub fn validate_batch(steps: &Value) -> Result<&[Value], String> {
    let arr = steps
        .as_array()
        .ok_or_else(|| r#"steps must be a list like [{"do": "doc_create", "title": "..."}]"#.to_string())?;
    if arr.is_empty() {
        return Err("steps must not be empty".into());
    }
    Ok(&arr[..arr.len().min(MAX_STEPS)])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enforces_path_confinement_backrefs_and_confirmation_rules() {
        let dir = std::env::temp_dir().join(format!("colleo-office-test-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        assert!(confine_path(&dir, "../evil.xlsx", true).is_err());
        assert!(confine_path(&dir, ".secret.xlsx", true).is_err());
        assert!(confine_path(&dir, "script.sh", true).is_err());
        assert!(confine_path(&dir, "report.xlsx", true).is_ok());
        assert!(needs_confirmation("doc_share"));
        assert!(!needs_confirmation("doc_comment"));
        let ids = BTreeMap::from([(1usize, "doc_abc".into())]);
        assert_eq!(resolve_backref("$1", &ids).unwrap(), "doc_abc");
        assert!(resolve_backref("$2", &ids).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
