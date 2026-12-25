//! Strict idle screen rest controller.
//! Uses `cfg.screen_rest_s` (4.0s default on 8 GB Macs) so resting clients emit 0 idle frames.

use std::time::Instant;

pub struct ScreenRest {
    pub screen_on: bool,
    pub last_needed: Instant,
    pub last_said: (bool, Option<u32>),
    pub rest_s: f64,
    pub can_rest: bool,
}

impl ScreenRest {
    pub fn new(rest_s: f64) -> Self {
        Self {
            screen_on: true,
            last_needed: Instant::now(),
            last_said: (true, None),
            rest_s: rest_s.max(0.5),
            can_rest: false,
        }
    }

    /// Mark screen as needed right now. Returns `Some((on, fps))` if `screen.need` must be emitted.
    pub fn need_screen(&mut self) -> Option<(bool, Option<u32>)> {
        self.last_needed = Instant::now();
        if !self.can_rest {
            return None;
        }
        self.screen_on = true;
        let next = (true, None);
        if self.last_said != next {
            self.last_said = next;
            Some(next)
        } else {
            None
        }
    }

    /// Check whether idle timeout elapsed while nothing uses the screen.
    /// Returns `Some((false, None))` when transitioning to rest.
    pub fn poll_rest(&mut self, in_use: bool) -> Option<(bool, Option<u32>)> {
        if !self.can_rest || in_use || !self.screen_on {
            return None;
        }
        if self.last_needed.elapsed().as_secs_f64() < self.rest_s {
            return None;
        }
        self.screen_on = false;
        let next = (false, None);
        if self.last_said != next {
            self.last_said = next;
            Some(next)
        } else {
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn enters_rest_after_timeout_and_wakes_immediately() {
        let mut sr = ScreenRest::new(0.5);
        sr.can_rest = true;
        sr.last_needed = Instant::now() - Duration::from_millis(600);
        assert_eq!(sr.poll_rest(true), None);
        assert_eq!(sr.poll_rest(false), Some((false, None)));
        assert!(!sr.screen_on);
        assert_eq!(sr.need_screen(), Some((true, None)));
        assert!(sr.screen_on);
    }
}
