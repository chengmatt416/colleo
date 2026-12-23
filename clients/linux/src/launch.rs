//! `open "name"` for the app: an installed app by its desktop entry, a folder
//! in the user's home, or a web link. Nothing is run through a shell, and a
//! name that matches nothing opens nothing.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub path: PathBuf,
    /// `Name` and every `Name[xx]`, the first one untranslated.
    pub names: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Target {
    App(Entry),
    Folder(PathBuf),
    Url(String),
}

/// The names of a `.desktop` file, or None when it is not an app to offer.
pub fn parse_entry(path: &Path, text: &str) -> Option<Entry> {
    let mut names = Vec::new();
    let mut inside = false;
    let (mut app, mut hidden, mut exec) = (false, false, false);
    for line in text.lines().map(str::trim) {
        if line.starts_with('[') {
            inside = line == "[Desktop Entry]";
            continue;
        }
        let Some((key, value)) = line.split_once('=').filter(|_| inside) else {
            continue;
        };
        let (key, value) = (key.trim(), value.trim());
        match key {
            "Type" => app = value == "Application",
            "Exec" => exec = !value.is_empty(),
            "NoDisplay" | "Hidden" => hidden |= value == "true",
            "Name" => names.insert(0, value.to_string()),
            _ if key.starts_with("Name[") => names.push(value.to_string()),
            _ => {}
        }
    }
    (app && exec && !hidden && !names.is_empty()).then(|| Entry {
        path: path.to_path_buf(),
        names,
    })
}

/// Where desktop entries live, the user's own first (basedir spec).
pub fn entry_dirs(env: &dyn Fn(&str) -> Option<String>) -> Vec<PathBuf> {
    let set = |k: &str| env(k).filter(|v| !v.is_empty());
    let home = set("XDG_DATA_HOME").or_else(|| set("HOME").map(|h| format!("{h}/.local/share")));
    let shared = set("XDG_DATA_DIRS").unwrap_or_else(|| "/usr/local/share:/usr/share".into());
    home.iter()
        .map(String::as_str)
        .chain(shared.split(':'))
        .chain(["/var/lib/snapd/desktop", "/var/lib/flatpak/exports/share"])
        .filter(|d| d.starts_with('/'))
        .map(|d| Path::new(d).join("applications"))
        .collect()
}

pub fn entries(dirs: &[PathBuf]) -> Vec<Entry> {
    let mut out: Vec<Entry> = Vec::new();
    for dir in dirs {
        let mut files: Vec<PathBuf> = std::fs::read_dir(dir)
            .map(|d| d.flatten().map(|f| f.path()).collect())
            .unwrap_or_default();
        files.sort();
        for path in files {
            if path.extension().is_some_and(|e| e == "desktop")
                && !out.iter().any(|e| e.path.file_name() == path.file_name())
                && let Ok(text) = std::fs::read_to_string(&path)
                && let Some(entry) = parse_entry(&path, &text)
            {
                out.push(entry);
            }
        }
    }
    out
}

/// What `name` opens. An exact app name first, then a folder, then an app
/// whose name starts with it when only one does.
pub fn find(name: &str, entries: &[Entry], home: &Path) -> Option<Target> {
    let name = name.trim();
    let lower = name.to_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") {
        return Some(Target::Url(name.into()));
    }
    let id = |e: &Entry| {
        e.path
            .file_stem()
            .map(|s| s.to_string_lossy().to_lowercase())
            .unwrap_or_default()
    };
    if let Some(e) = entries
        .iter()
        .find(|e| e.names.iter().any(|n| n.to_lowercase() == lower) || id(e) == lower)
    {
        return Some(Target::App(e.clone()));
    }
    let folder = match name.strip_prefix("~/") {
        Some(rest) => home.join(rest),
        None if name == "~" || lower == "home" => home.to_path_buf(),
        None if name.starts_with('/') => PathBuf::from(name),
        None => home.join(name),
    };
    // Only folders under the user's home, whatever `..` or links say.
    if let (Ok(folder), Ok(home)) = (folder.canonicalize(), home.canonicalize())
        && folder.is_dir()
        && folder.starts_with(&home)
    {
        return Some(Target::Folder(folder));
    }
    let mut starts = entries
        .iter()
        .filter(|e| e.names.iter().any(|n| n.to_lowercase().starts_with(&lower)));
    match (starts.next(), starts.next()) {
        (Some(e), None) if lower.chars().count() >= 3 => Some(Target::App(e.clone())),
        _ => None,
    }
}

fn spawn(program: &str, args: &[&std::ffi::OsStr]) -> Result<(), String> {
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("bad_command: {program}: {e}"))?;
    std::thread::spawn(move || child.wait()); // reaped whenever it ends
    Ok(())
}

pub fn open(name: &str) -> Result<(&'static str, Option<String>), String> {
    let env = |k: &str| std::env::var(k).ok();
    let home = PathBuf::from(env("HOME").ok_or("open_not_found")?);
    let target = find(name, &entries(&entry_dirs(&env)), &home).ok_or("open_not_found")?;
    match target {
        Target::App(e) => {
            spawn("gio", &["launch".as_ref(), e.path.as_os_str()])?;
            Ok(("app", e.names.first().cloned()))
        }
        Target::Folder(p) => spawn("xdg-open", &[p.as_os_str()]).map(|()| ("folder", None)),
        Target::Url(u) => spawn("xdg-open", &[u.as_ref()]).map(|()| ("url", None)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(file: &str, body: &str) -> Option<Entry> {
        parse_entry(Path::new(file), &format!("[Desktop Entry]\n{body}"))
    }

    #[test]
    fn only_apps_that_show_in_the_menu_are_offered() {
        let e = entry("/a/firefox.desktop", "Type=Application\nName[zh_TW]=火狐\nName=Firefox\nExec=firefox %u\n[Desktop Action new]\nName=New Window\n").unwrap();
        assert_eq!(e.names, ["Firefox", "火狐"], "an action's name is not the app's");
        assert!(entry("/a/x.desktop", "Type=Application\nName=X\nExec=x\nNoDisplay=true").is_none());
        assert!(entry("/a/x.desktop", "Type=Link\nName=X\nURL=https://x").is_none());
        assert!(
            entry("/a/x.desktop", "Type=Application\nName=X").is_none(),
            "nothing to run"
        );
    }

    #[test]
    fn a_name_opens_one_known_thing_or_nothing() {
        let app = |f: &str, n: &str| Entry {
            path: format!("/a/{f}.desktop").into(),
            names: vec![n.into()],
        };
        let list = [
            app("firefox", "Firefox"),
            app("org.gnome.TextEditor", "Text Editor"),
            app("org.gnome.Terminal", "Terminal"),
            app("term2", "Terminator"),
        ];
        let base = std::env::temp_dir().join(format!("colleo-launch-{}", std::process::id()));
        let home = base.join("home");
        std::fs::create_dir_all(home.join("Documents")).unwrap();
        std::fs::create_dir_all(base.join("other")).unwrap();
        let at = |n: &str| find(n, &list, &home);
        assert_eq!(at("firefox"), Some(Target::App(list[0].clone())));
        assert_eq!(at("ORG.GNOME.TEXTEDITOR"), Some(Target::App(list[1].clone())));
        assert_eq!(at("Text"), Some(Target::App(list[1].clone())));
        assert_eq!(at("Term"), None, "two apps start with it");
        assert!(matches!(at("Documents"), Some(Target::Folder(_))));
        assert!(matches!(at("~/Documents"), Some(Target::Folder(_))));
        assert_eq!(at("../other"), None, "outside the home folder");
        assert_eq!(at("/etc"), None);
        assert_eq!(at("file:///etc/passwd"), None);
        assert_eq!(
            at("https://example.com"),
            Some(Target::Url("https://example.com".into()))
        );
        std::fs::remove_dir_all(base).unwrap();
    }
}
