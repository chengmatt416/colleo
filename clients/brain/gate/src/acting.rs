//! One agent acts on this computer at a time.
//! Port of `src/colleo/safety/acting.py`.
//!
//! Production builds ALWAYS lock `~/.colleo/acting.lock` regardless of
//! `data_dir` or environment variables, so a model typing commands into a
//! terminal cannot spawn a second agent behind the first one's back.
//! An isolated path override exists ONLY under `#[cfg(any(test, feature = "test-locks"))]`.

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

pub const FILE_NAME: &str = "acting.lock";
pub const MESSAGE: &str =
    "Another Colleo agent is acting on this computer. Stop it first (Esc twice, or Stop in the app), then try again.";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ActingError {
    AgentActing(String),
    LockUnavailable(String),
}

impl std::fmt::Display for ActingError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ActingError::AgentActing(m) | ActingError::LockUnavailable(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for ActingError {}

pub fn default_lock_path() -> PathBuf {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join(".colleo").join(FILE_NAME)
}

#[cfg(unix)]
fn try_flock_exclusive(file: &File) -> bool {
    use std::os::unix::io::AsRawFd;
    const LOCK_EX: i32 = 2;
    const LOCK_NB: i32 = 4;
    unsafe extern "C" {
        fn flock(fd: i32, operation: i32) -> i32;
    }
    unsafe { flock(file.as_raw_fd(), LOCK_EX | LOCK_NB) == 0 }
}

#[cfg(not(unix))]
fn try_flock_exclusive(_file: &File) -> bool {
    true
}

#[cfg(unix)]
fn open_owner_only(path: &Path) -> std::io::Result<File> {
    use std::os::unix::fs::OpenOptionsExt;
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(path)
}

#[cfg(not(unix))]
fn open_owner_only(path: &Path) -> std::io::Result<File> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
}

struct SharedState {
    file: Option<File>,
    held: HashMap<Option<String>, usize>,
}

fn shared_state() -> &'static Mutex<SharedState> {
    static S: OnceLock<Mutex<SharedState>> = OnceLock::new();
    S.get_or_init(|| {
        Mutex::new(SharedState {
            file: None,
            held: HashMap::new(),
        })
    })
}

fn lock_at(path: &Path) -> Result<File, ActingError> {
    if let Some(parent) = path.parent()
        && let Err(e) = fs::create_dir_all(parent)
    {
        return Err(ActingError::LockUnavailable(format!(
            "Colleo cannot create its acting lock ({e}), so it will not act. Check that your home folder is writable, then try again."
        )));
    }
    #[cfg(unix)]
    if let Some(parent) = path.parent() {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(parent, fs::Permissions::from_mode(0o700));
    }
    let file = open_owner_only(path).map_err(|e| {
        ActingError::LockUnavailable(format!(
            "Colleo cannot create its acting lock ({e}), so it will not act. Check that your home folder is writable, then try again."
        ))
    })?;
    if !try_flock_exclusive(&file) {
        return Err(ActingError::AgentActing(MESSAGE.into()));
    }
    Ok(file)
}

/// Exclusive process+intra-process guard for acting runs.
pub struct ActingGuard {
    key: Option<String>,
    #[allow(dead_code)]
    dedicated: Option<File>,
}

impl Drop for ActingGuard {
    fn drop(&mut self) {
        if self.dedicated.is_some() {
            return;
        }
        let mut st = shared_state().lock().unwrap_or_else(|e| e.into_inner());
        st.held.remove(&self.key);
        if st.held.is_empty() {
            st.file.take(); // releases flock on close
        }
    }
}

/// Acquire the global acting lock exclusively (used by CLI `run --live`).
pub fn acquire_exclusive() -> Result<ActingGuard, ActingError> {
    let file = lock_at(&default_lock_path())?;
    Ok(ActingGuard {
        key: None,
        dedicated: Some(file),
    })
}

/// Acquire a shared slot for the main background run alongside colleagues' desks.
pub fn acquire_beside_desks() -> Result<ActingGuard, ActingError> {
    acquire_shared_at(None, &default_lock_path())
}

/// Acquire a desk slot for one colleague working in `app`.
pub fn acquire_desk(app: &str) -> Result<ActingGuard, ActingError> {
    acquire_shared_at(Some(app.to_lowercase()), &default_lock_path())
}

/// Test/debug-only isolated lock path (disabled in release builds without `test-locks`).
#[cfg(any(test, feature = "test-locks"))]
pub fn acquire_exclusive_at(path: &Path) -> Result<ActingGuard, ActingError> {
    let file = lock_at(path)?;
    Ok(ActingGuard {
        key: None,
        dedicated: Some(file),
    })
}

fn acquire_shared_at(key: Option<String>, path: &Path) -> Result<ActingGuard, ActingError> {
    let mut st = shared_state().lock().unwrap_or_else(|e| e.into_inner());
    if st.held.contains_key(&key) {
        let msg = match &key {
            Some(app) => format!("A colleague is already working in {app}."),
            None => MESSAGE.into(),
        };
        return Err(ActingError::AgentActing(msg));
    }
    if st.held.is_empty() {
        st.file = Some(lock_at(path)?);
    }
    st.held.insert(key.clone(), 1);
    Ok(ActingGuard { key, dedicated: None })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exclusive_lock_blocks_second_holder_and_releases_on_drop() {
        let tmp = std::env::temp_dir().join(format!("colleo-acting-test-{}.lock", std::process::id()));
        let g1 = acquire_exclusive_at(&tmp).unwrap();
        assert!(matches!(acquire_exclusive_at(&tmp), Err(ActingError::AgentActing(_))));
        drop(g1);
        let g2 = acquire_exclusive_at(&tmp).unwrap();
        drop(g2);
        let _ = fs::remove_file(&tmp);
    }

    #[test]
    fn desk_slots_share_process_lock_but_exclude_same_app() {
        let tmp = std::env::temp_dir().join(format!("colleo-desk-test-{}.lock", std::process::id()));
        let a = acquire_shared_at(Some("safari".into()), &tmp).unwrap();
        let b = acquire_shared_at(Some("notes".into()), &tmp).unwrap();
        let m = acquire_shared_at(None, &tmp).unwrap();
        assert!(acquire_shared_at(Some("safari".into()), &tmp).is_err());
        assert!(acquire_shared_at(None, &tmp).is_err());
        drop((a, b, m));
        let _ = fs::remove_file(&tmp);
    }
}
