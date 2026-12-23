//! The app's shortcuts: hold one to talk, press one to open the bar. The Mac
//! app's defaults are Control-Space and Shift-Command-Space; here Command is
//! the Super key.
//!
//! X11 grabs exactly these keys on the root window, so no other key is read
//! and the focused app does not also type them. Wayland binds them through
//! the GlobalShortcuts portal next to the stop shortcut
//! (`portal_dbus::start_shortcuts`).

use crate::keysyms;

pub const TALK: &str = "colleo-talk";
pub const OPEN: &str = "colleo-open";
pub const CALL: &str = "colleo-call";
/// Hold to talk to the whole team.
pub const WALKIE: &str = "colleo-walkie";

#[derive(Debug, Clone, PartialEq)]
pub struct Shortcut {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    pub logo: bool,
    pub key: String,
}

impl Shortcut {
    /// `ctrl+space`, `super+shift+space`. One key and at least one modifier:
    /// a bare key would be taken from every app.
    pub fn parse(text: &str) -> Result<Shortcut, String> {
        let mut s = Shortcut {
            ctrl: false,
            alt: false,
            shift: false,
            logo: false,
            key: String::new(),
        };
        for part in text.split('+').map(|p| p.trim().to_ascii_lowercase()) {
            match part.as_str() {
                "ctrl" | "control" => s.ctrl = true,
                "alt" | "option" => s.alt = true,
                "shift" => s.shift = true,
                "super" | "logo" | "cmd" | "win" => s.logo = true,
                "" => return Err(format!("not a shortcut: {text}")),
                _ if s.key.is_empty() => s.key = part,
                _ => return Err(format!("one key only: {text}")),
            }
        }
        if !(s.ctrl || s.alt || s.logo) || s.key == "escape" || s.key == "esc" {
            return Err(format!("a shortcut needs Ctrl, Alt or Super and a key: {text}"));
        }
        s.keysym()?;
        Ok(s)
    }

    pub fn keysym(&self) -> Result<u32, String> {
        keysyms::keysym(&self.key)
    }

    /// The core protocol's modifier mask: Shift, Control, Mod1 (Alt), Mod4 (Super).
    pub fn mask(&self) -> u16 {
        u16::from(self.shift) | u16::from(self.ctrl) << 2 | u16::from(self.alt) << 3 | u16::from(self.logo) << 6
    }

    /// The portal's `preferred_trigger` (the XDG shortcuts spec).
    pub fn trigger(&self) -> String {
        let mut out = String::new();
        for (on, name) in [
            (self.ctrl, "CTRL+"),
            (self.alt, "ALT+"),
            (self.shift, "SHIFT+"),
            (self.logo, "LOGO+"),
        ] {
            if on {
                out.push_str(name);
            }
        }
        out + &self.key
    }
}

/// Which shortcuts to bind, by id.
pub type Bindings = Vec<(&'static str, Shortcut)>;

/// A shortcut went down (true) or up (false).
pub type Pressed = std::sync::Arc<dyn Fn(&str, bool) + Send + Sync>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shortcuts_parse_as_the_user_writes_them() {
        let talk = Shortcut::parse("Ctrl+Space").unwrap();
        assert_eq!((talk.mask(), talk.trigger().as_str()), (4, "CTRL+space"));
        let open = Shortcut::parse("super+shift+space").unwrap();
        assert_eq!((open.mask(), open.trigger().as_str()), (65, "SHIFT+LOGO+space"));
        for bad in ["space", "shift+a", "ctrl+", "ctrl+a+b", "ctrl+escape", "ctrl+nokey"] {
            assert!(Shortcut::parse(bad).is_err(), "{bad}");
        }
    }
}
