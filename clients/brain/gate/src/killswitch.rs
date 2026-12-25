//! Kill switch: Esc twice within `window_s` (default 1.0 s) stops everything.
//! Port of `src/colleo/safety/killswitch.py`.

use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

pub struct KillSwitch {
    window_s: f64,
    last_esc: Mutex<Option<f64>>,
    stopped: AtomicBool,
    reason: Mutex<Option<String>>,
}

impl KillSwitch {
    pub fn new(window_s: f64) -> Self {
        Self {
            window_s,
            last_esc: Mutex::new(None),
            stopped: AtomicBool::new(false),
            reason: Mutex::new(None),
        }
    }

    pub fn on_escape(&self, t: f64) -> bool {
        let mut last = self.last_esc.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(prev) = *last
            && (0.0..=self.window_s).contains(&(t - prev))
        {
            *last = None;
            drop(last);
            self.trigger("Esc pressed twice");
            return true;
        }
        *last = Some(t);
        false
    }

    pub fn trigger(&self, reason: impl Into<String>) {
        if !self.stopped.swap(true, Ordering::SeqCst) {
            *self.reason.lock().unwrap_or_else(|e| e.into_inner()) = Some(reason.into());
        }
    }

    pub fn stopped(&self) -> bool {
        self.stopped.load(Ordering::SeqCst)
    }

    pub fn reason(&self) -> Option<String> {
        self.reason.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn double_escape_triggers_within_window() {
        let ks = KillSwitch::new(1.0);
        assert!(!ks.on_escape(1.0));
        assert!(!ks.stopped());
        assert!(!ks.on_escape(2.5));
        assert!(!ks.stopped());
        assert!(ks.on_escape(3.2));
        assert!(ks.stopped());
        assert_eq!(ks.reason().as_deref(), Some("Esc pressed twice"));
    }
}
