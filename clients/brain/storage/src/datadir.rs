//! Read-only inspection of Colleo's data folder for `colleo doctor`.
//! Port of `src/colleo/datadir.py`.

use std::fs::{self, File};
use std::io::Write;
use std::path::Path;

use regex::Regex;
use rusqlite::{Connection, OpenFlags};
use serde_json::Value;

pub const NOTES_FILE: &str = "app_notes.json";
pub const TASKS_FILE: &str = "tasks.sqlite";
pub const CATALOG_DIR: &str = "catalog";
pub const RUNS_DIR: &str = "runs";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoreInfo {
    pub name: String,
    pub holds: String,
    pub size: u64,
    pub problem: String,
}

fn human(size: u64) -> String {
    if size < 1024 {
        format!("{size} B")
    } else if size < 1024 * 1024 {
        format!("{:.0} KB", size as f64 / 1024.0)
    } else {
        format!("{:.1} MB", size as f64 / (1024.0 * 1024.0))
    }
}

fn tree_size(path: &Path) -> u64 {
    if path.is_file() {
        return fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    }
    let mut total = 0u64;
    let Ok(rd) = fs::read_dir(path) else {
        return 0;
    };
    for entry in rd.flatten() {
        let p = entry.path();
        if p.is_file() {
            total += fs::metadata(&p).map(|m| m.len()).unwrap_or(0);
        } else if p.is_dir() {
            total += tree_size(&p);
        }
    }
    total
}

#[cfg(unix)]
fn privacy(folder: &Path) -> (&'static str, String) {
    use std::os::unix::fs::MetadataExt;
    let Ok(meta) = fs::metadata(folder) else {
        return ("missing", "not created yet".into());
    };
    let uid = unsafe { libc_geteuid() };
    let mode = meta.mode() & 0o7777;
    if meta.uid() != uid {
        return ("shared", format!("owned by user {}, not you", meta.uid()));
    }
    if mode & 0o077 != 0 {
        return ("shared", format!("mode {mode:04o}: other users can read it"));
    }
    ("private", format!("mode {mode:04o}"))
}

#[cfg(unix)]
unsafe fn libc_geteuid() -> u32 {
    unsafe extern "C" {
        fn geteuid() -> u32;
    }
    unsafe { geteuid() }
}

#[cfg(not(unix))]
fn privacy(folder: &Path) -> (&'static str, String) {
    if !folder.exists() {
        ("missing", "not created yet".into())
    } else {
        ("private", "your user profile's access rules apply".into())
    }
}

fn writable(folder: &Path) -> String {
    if !folder.is_dir() {
        return "missing".into();
    }
    let mut rand_bytes = [0u8; 6];
    let _ = getrandom::fill(&mut rand_bytes);
    let name = format!(
        ".doctor-{}.tmp",
        rand_bytes.iter().map(|b| format!("{b:02x}")).collect::<String>()
    );
    let probe = folder.join(name);
    match File::options().write(true).create_new(true).open(&probe) {
        Ok(mut f) => {
            let _ = f.flush();
            drop(f);
            let _ = fs::remove_file(&probe);
            "writable".into()
        }
        Err(e) => format!("not writable ({e})"),
    }
}

fn notes_problem(path: &Path) -> String {
    let text = match fs::read_to_string(path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return String::new(),
        Err(e) => return format!("cannot be read ({e})"),
    };
    if text.trim().is_empty() {
        return String::new();
    }
    let val: Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(_) => return "is not valid JSON (fix or delete it, or run: colleo notes clear)".into(),
    };
    if !val.is_object() || !val.get("apps").is_some_and(Value::is_object) {
        return "has no apps table (fix or delete it, or run: colleo notes clear)".into();
    }
    String::new()
}

fn tasks_problem(path: &Path) -> String {
    if !path.exists() {
        return String::new();
    }
    let db = match Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX)
    {
        Ok(d) => d,
        Err(e) => return format!("cannot be opened ({e})"),
    };
    match db.query_row("SELECT count(*) FROM tasks", [], |r| r.get::<_, i64>(0)) {
        Ok(_) => String::new(),
        Err(e) => format!("cannot be read ({e})"),
    }
}

fn catalog_problem(folder: &Path) -> String {
    if !folder.is_dir() {
        return String::new();
    }
    let Ok(rd) = fs::read_dir(folder) else {
        return String::new();
    };
    let mut files: Vec<_> = rd
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "json"))
        .collect();
    files.sort();
    for path in files {
        let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("catalog.json");
        let Ok(raw) = fs::read_to_string(&path) else {
            return format!("{name} cannot be read (it is fetched again on the next lookup)");
        };
        let Ok(val) = serde_json::from_str::<Value>(&raw) else {
            return format!("{name} cannot be read (it is fetched again on the next lookup)");
        };
        if !val.is_object() || !val.get("models").is_some_and(Value::is_array) {
            return format!("{name} has no model list (it is fetched again on the next lookup)");
        }
    }
    String::new()
}

pub fn stores(data_dir: &Path) -> Vec<StoreInfo> {
    let mut out = Vec::new();
    let notes = data_dir.join(NOTES_FILE);
    if notes.exists() {
        out.push(StoreInfo {
            name: NOTES_FILE.into(),
            holds: "per-app notes".into(),
            size: tree_size(&notes),
            problem: notes_problem(&notes),
        });
    }
    let tasks = data_dir.join(TASKS_FILE);
    if tasks.exists() {
        out.push(StoreInfo {
            name: TASKS_FILE.into(),
            holds: "tasks, notes and history".into(),
            size: tree_size(&tasks),
            problem: tasks_problem(&tasks),
        });
    }
    let catalog = data_dir.join(CATALOG_DIR);
    if catalog.is_dir() {
        let lists = fs::read_dir(&catalog)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|e| e.path().extension().is_some_and(|ext| ext == "json"))
            .count();
        out.push(StoreInfo {
            name: format!("{CATALOG_DIR}/"),
            holds: format!("{lists} saved model list(s)"),
            size: tree_size(&catalog),
            problem: catalog_problem(&catalog),
        });
    }
    let runs = data_dir.join(RUNS_DIR);
    if runs.is_dir() {
        let re = Regex::new(r"^\d{8}-\d{6}-[0-9a-f]{6}\.jsonl$").expect("valid log regex");
        let logs = fs::read_dir(&runs)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|e| e.path().is_file() && e.file_name().to_str().is_some_and(|n| re.is_match(n)))
            .count();
        out.push(StoreInfo {
            name: format!("{RUNS_DIR}/"),
            holds: format!("{logs} timing log(s)"),
            size: tree_size(&runs),
            problem: String::new(),
        });
    }
    out
}

pub fn report(data_dir: &Path) -> Vec<String> {
    let (priv_state, why) = privacy(data_dir);
    let mut lines = vec![format!(
        "\nData folder: {} ({priv_state}, {}; {why})",
        data_dir.display(),
        writable(data_dir)
    )];
    let items = stores(data_dir);
    if items.is_empty() {
        lines.push("  nothing stored yet".into());
        return lines;
    }
    let width = items.iter().map(|s| s.name.len()).max().unwrap_or(0);
    for store in items {
        let detail = if store.problem.is_empty() {
            &store.holds
        } else {
            &store.problem
        };
        lines.push(format!("  {:<width$}  {:>8}  {detail}", store.name, human(store.size)));
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_missing_and_corrupt_stores_without_modifying_files() {
        let dir = std::env::temp_dir().join(format!("colleo-datadir-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join(NOTES_FILE), "{bad json").unwrap();
        fs::create_dir_all(dir.join(CATALOG_DIR)).unwrap();
        fs::write(dir.join(CATALOG_DIR).join("openrouter.json"), r#"{"models":[]}"#).unwrap();
        let items = stores(&dir);
        assert_eq!(items.len(), 2);
        assert!(items[0].problem.contains("not valid JSON"));
        assert!(items[1].problem.is_empty());
        let lines = report(&dir);
        assert!(lines[0].contains("writable"));
        let _ = fs::remove_dir_all(&dir);
    }
}
