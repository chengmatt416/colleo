//! SQLite task & note store (`~/.colleo/tasks.sqlite`).
//! Port of `src/colleo/tasks/store.py`.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};

pub const FILE_NAME: &str = "tasks.sqlite";

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TaskRecord {
    pub id: i64,
    pub title: String,
    pub status: String, // "queued" | "active" | "done" | "stopped"
    pub notes: Vec<String>,
    pub updated: f64,
}

fn now_s() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

pub struct TaskStore {
    pub path: PathBuf,
    db: Mutex<Connection>,
}

impl TaskStore {
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, String> {
        let path = path.into();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let conn = Connection::open(&path).map_err(|e| e.to_string())?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS tasks(
               id INTEGER PRIMARY KEY,
               title TEXT NOT NULL,
               status TEXT NOT NULL,
               notes TEXT NOT NULL DEFAULT '[]',
               updated REAL NOT NULL
             );",
        )
        .map_err(|e| e.to_string())?;
        Ok(Self {
            path,
            db: Mutex::new(conn),
        })
    }

    pub fn in_data_dir(data_dir: &Path) -> Result<Self, String> {
        Self::open(data_dir.join(FILE_NAME))
    }

    pub fn add(&self, title: &str, activate: bool) -> Result<TaskRecord, String> {
        let conn = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let status = if activate { "active" } else { "queued" };
        let ts = now_s();
        if activate {
            conn.execute("UPDATE tasks SET status='queued' WHERE status='active'", [])
                .map_err(|e| e.to_string())?;
        }
        conn.execute(
            "INSERT INTO tasks(title, status, notes, updated) VALUES(?1, ?2, '[]', ?3)",
            params![title, status, ts],
        )
        .map_err(|e| e.to_string())?;
        let id = conn.last_insert_rowid();
        Ok(TaskRecord {
            id,
            title: title.into(),
            status: status.into(),
            notes: Vec::new(),
            updated: ts,
        })
    }

    pub fn set_status(&self, id: i64, status: &str) -> Result<(), String> {
        let conn = self.db.lock().unwrap_or_else(|e| e.into_inner());
        conn.execute(
            "UPDATE tasks SET status=?1, updated=?2 WHERE id=?3",
            params![status, now_s(), id],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn note(&self, id: i64, line: &str) -> Result<(), String> {
        let conn = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let raw: String = conn
            .query_row("SELECT notes FROM tasks WHERE id=?1", params![id], |r| r.get(0))
            .map_err(|e| e.to_string())?;
        let mut notes: Vec<String> = serde_json::from_str(&raw).unwrap_or_default();
        notes.push(line.to_string());
        let enc = serde_json::to_string(&notes).map_err(|e| e.to_string())?;
        conn.execute(
            "UPDATE tasks SET notes=?1, updated=?2 WHERE id=?3",
            params![enc, now_s(), id],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn list(&self, limit: i64) -> Result<Vec<TaskRecord>, String> {
        let conn = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let mut stmt = conn
            .prepare("SELECT id, title, status, notes, updated FROM tasks ORDER BY id DESC LIMIT ?1")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![limit], |r| {
                let raw_notes: String = r.get(3)?;
                Ok(TaskRecord {
                    id: r.get(0)?,
                    title: r.get(1)?,
                    status: r.get(2)?,
                    notes: serde_json::from_str(&raw_notes).unwrap_or_default(),
                    updated: r.get(4)?,
                })
            })
            .map_err(|e| e.to_string())?
            .filter_map(Result::ok)
            .collect();
        Ok(rows)
    }
}
