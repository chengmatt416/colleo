//! Per-app notes store (`~/.colleo/app-notes.json`).
//! Port of `src/colleo/app_notes.py`.

use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

pub const FILE_NAME: &str = "app-notes.json";
pub const MAX_APPS: usize = 10;
pub const MAX_LINES: usize = 5;
pub const MAX_CHARS: usize = 200;
pub const MAX_APP_NAME: usize = 256;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppNotesError(pub String);

impl std::fmt::Display for AppNotesError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for AppNotesError {}

pub fn app_key(name: &str) -> String {
    let mut k = name.trim().to_lowercase();
    for suffix in [".app", ".exe"] {
        if let Some(s) = k.strip_suffix(suffix) {
            k = s.to_string();
        }
    }
    k.trim().to_string()
}

fn is_printable(s: &str) -> bool {
    !s.chars().any(|c| c.is_control())
}

fn check_app(name: &str) -> Result<String, AppNotesError> {
    if app_key(name).is_empty() {
        return Err(AppNotesError("app name is empty".into()));
    }
    let name = name.trim().to_string();
    if name.chars().count() > MAX_APP_NAME || !is_printable(&name) {
        return Err(AppNotesError(format!(
            "app name must be printable and at most {MAX_APP_NAME} characters"
        )));
    }
    Ok(name)
}

fn check_line(line: &str) -> Result<String, AppNotesError> {
    let line = line.trim().to_string();
    if line.is_empty() {
        return Err(AppNotesError("note is empty".into()));
    }
    if !is_printable(&line) {
        return Err(AppNotesError("a note is one line of plain text".into()));
    }
    if line.chars().count() > MAX_CHARS {
        return Err(AppNotesError(format!("a note is at most {MAX_CHARS} characters")));
    }
    Ok(line)
}

pub struct AppNotes {
    pub path: PathBuf,
}

impl AppNotes {
    pub fn in_data_dir(data_dir: &Path) -> Self {
        Self {
            path: data_dir.join(FILE_NAME),
        }
    }

    pub fn all(&self) -> Result<BTreeMap<String, Vec<String>>, AppNotesError> {
        let text = match fs::read_to_string(&self.path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(BTreeMap::new()),
            Err(e) => return Err(AppNotesError(format!("cannot read {}: {e}", self.path.display()))),
        };
        let raw: Value = serde_json::from_str(&text)
            .map_err(|e| AppNotesError(format!("cannot read {}: {e}", self.path.display())))?;
        let ver = raw.get("version").and_then(Value::as_i64).unwrap_or(1);
        if ver != 1 {
            return Err(AppNotesError(format!("unsupported app-notes version {ver}")));
        }
        let Some(apps) = raw.get("apps").and_then(Value::as_object) else {
            return Err(AppNotesError("no apps table".into()));
        };
        let mut out = BTreeMap::new();
        for (name, lines) in apps {
            if out.len() >= MAX_APPS {
                break;
            }
            let Ok(name) = check_app(name) else { continue };
            let Some(arr) = lines.as_array() else { continue };
            let kept: Vec<String> = arr
                .iter()
                .filter_map(Value::as_str)
                .filter_map(|l| check_line(l).ok())
                .take(MAX_LINES)
                .collect();
            if !kept.is_empty() {
                out.insert(name, kept);
            }
        }
        Ok(out)
    }

    pub fn for_app(&self, name: &str) -> Option<(String, Vec<String>)> {
        let key = app_key(name);
        if key.is_empty() {
            return None;
        }
        let all = self.all().ok()?;
        all.into_iter().find(|(app, _)| app_key(app) == key)
    }

    pub fn add(&self, app: &str, line: &str) -> Result<(), AppNotesError> {
        let app = check_app(app)?;
        let line = check_line(line)?;
        let mut data = self.all()?;
        let target = app_key(&app);
        let existing_key = data.keys().find(|k| app_key(k) == target).cloned();
        let entry = match existing_key {
            Some(k) => data.entry(k).or_default(),
            None => {
                if data.len() >= MAX_APPS {
                    return Err(AppNotesError(format!("at most {MAX_APPS} apps can have notes")));
                }
                data.entry(app).or_default()
            }
        };
        if entry.len() >= MAX_LINES {
            return Err(AppNotesError(format!("at most {MAX_LINES} notes per app")));
        }
        entry.push(line);
        self.save(&data)
    }

    pub fn remove(&self, app: &str) -> Result<bool, AppNotesError> {
        let mut data = self.all()?;
        let target = app_key(app);
        let key = data.keys().find(|k| app_key(k) == target).cloned();
        if let Some(k) = key {
            data.remove(&k);
            self.save(&data)?;
            Ok(true)
        } else {
            Ok(false)
        }
    }

    pub fn clear(&self) -> Result<(), AppNotesError> {
        match fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(AppNotesError(format!("cannot clear notes: {e}"))),
        }
    }

    fn save(&self, data: &BTreeMap<String, Vec<String>>) -> Result<(), AppNotesError> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| AppNotesError(e.to_string()))?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = fs::set_permissions(parent, fs::Permissions::from_mode(0o700));
            }
        }
        let body = serde_json::to_vec_pretty(&json!({ "version": 1, "apps": data }))
            .map_err(|e| AppNotesError(e.to_string()))?;
        let tmp = self.path.with_extension("json.tmp");
        let mut f = open_private(&tmp).map_err(|e| AppNotesError(e.to_string()))?;
        f.write_all(&body).map_err(|e| AppNotesError(e.to_string()))?;
        f.write_all(b"\n").map_err(|e| AppNotesError(e.to_string()))?;
        f.sync_all().map_err(|e| AppNotesError(e.to_string()))?;
        drop(f);
        fs::rename(&tmp, &self.path).map_err(|e| AppNotesError(e.to_string()))
    }
}

fn open_private(path: &Path) -> std::io::Result<File> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(path)
    }
    #[cfg(not(unix))]
    {
        OpenOptions::new().write(true).create(true).truncate(true).open(path)
    }
}
