//! Stale control-socket hygiene for `~/.colleo/control-*.sock`.
//!
//! Prior crashes or killed brains leave behind dead Unix domain sockets
//! (400+ accumulated over time). On startup and clean exit, probe each
//! `control-*.sock` file: if nothing accepts a connection (ECONNREFUSED /
//! ENOENT / dead peer), remove it safely. Live sockets are untouched.

use std::path::Path;

#[cfg(unix)]
fn is_socket_dead(path: &Path) -> bool {
    use std::fs;
    use std::io::ErrorKind;
    use std::os::unix::fs::FileTypeExt;
    use std::os::unix::net::UnixStream;
    let Ok(meta) = fs::symlink_metadata(path) else {
        return false;
    };
    if !meta.file_type().is_socket() {
        return false;
    }
    match UnixStream::connect(path) {
        Ok(_live) => false,
        Err(e) => matches!(
            e.kind(),
            ErrorKind::ConnectionRefused | ErrorKind::NotFound | ErrorKind::InvalidInput
        ),
    }
}

/// Remove dead `control-*.sock` files from `data_dir`. Returns count removed.
pub fn cleanup_stale_control_sockets(data_dir: &Path) -> usize {
    #[cfg(not(unix))]
    {
        let _ = data_dir;
        0
    }
    #[cfg(unix)]
    {
        use std::fs;
        let Ok(entries) = fs::read_dir(data_dir) else {
            return 0;
        };
        let mut removed = 0usize;
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if name.starts_with("control-")
                && name.ends_with(".sock")
                && is_socket_dead(&path)
                && fs::remove_file(&path).is_ok()
            {
                removed += 1;
            }
        }
        removed
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn cleans_dead_sockets_and_keeps_live_ones() {
        use std::fs;
        use std::os::unix::net::UnixListener;
        let dir = Path::new("/tmp").join(format!("colleo-socktest-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let dead = dir.join("control-99991.sock");
        {
            let _l = UnixListener::bind(&dead).unwrap();
        }
        let live = dir.join("control-99992.sock");
        let _live_listener = UnixListener::bind(&live).unwrap();
        let unrelated = dir.join("control-notes.txt");
        fs::write(&unrelated, "keep").unwrap();

        let n = cleanup_stale_control_sockets(&dir);
        assert_eq!(n, 1);
        assert!(!dead.exists());
        assert!(live.exists());
        assert!(unrelated.exists());

        let _ = fs::remove_dir_all(&dir);
    }
}
