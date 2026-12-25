//! Run each streamed command line exactly once, even across retries or out-of-order chunks.
//! Port of `src/colleo/brain/stream_guard.py`.

use std::collections::BTreeMap;

use colleo_providers::Delta;

pub const MAX_PENDING: usize = 256;

#[derive(Default)]
pub struct StreamGuard {
    pub text: String,
    pub attempt: usize,
    got: String,
    pending: BTreeMap<usize, String>,
    pub repeats: usize,
    pub reordered: usize,
    pub restarts: usize,
    pub diverged: Option<String>,
}

impl StreamGuard {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn missing(&self) -> usize {
        self.pending.len()
    }

    pub fn feed(&mut self, delta: &Delta) -> String {
        if self.diverged.is_some() {
            return String::new();
        }
        let (o, s, attempt) = match delta {
            Delta::Plain(t) => {
                self.got.push_str(t);
                return self.emit();
            }
            Delta::Positioned { text, offset, attempt } => (*offset, text.as_str(), *attempt),
        };
        if attempt < self.attempt {
            self.repeats += 1;
            return String::new();
        }
        if attempt > self.attempt {
            self.attempt = attempt;
            self.restarts += 1;
            self.got.clear();
            self.pending.clear();
        }
        let end = o.saturating_add(s.len());
        let have = self.got.len();
        if end <= have {
            if self.got.get(o..end) != Some(s) {
                return self.stop("the same part of the reply arrived with different text");
            }
            self.repeats += 1;
            return String::new();
        }
        if o > have {
            if let Some(prev) = self.pending.get(&o) {
                if prev != s {
                    return self.stop("the same part of the reply arrived with different text");
                }
                self.repeats += 1;
                return String::new();
            }
            if self.pending.len() >= MAX_PENDING {
                return self.stop("too many chunks out of order");
            }
            self.pending.insert(o, s.to_string());
            self.reordered += 1;
            return String::new();
        }
        let overlap = have - o;
        if self.got.get(o..) != s.get(..overlap) {
            return self.stop("the same part of the reply arrived with different text");
        }
        self.got.push_str(&s[overlap..]);
        self.drain();
        self.emit()
    }

    fn drain(&mut self) {
        while !self.pending.is_empty() {
            let have = self.got.len();
            let ready: Vec<usize> = self.pending.keys().copied().filter(|&o| o <= have).collect();
            if ready.is_empty() {
                return;
            }
            for o in ready {
                let Some(s) = self.pending.remove(&o) else { continue };
                let end = o + s.len();
                if end <= self.got.len() {
                    if self.got.get(o..end) != Some(s.as_str()) {
                        self.stop("the same part of the reply arrived with different text");
                        return;
                    }
                    continue;
                }
                let overlap = self.got.len() - o;
                if self.got.get(o..) != s.get(..overlap) {
                    self.stop("the same part of the reply arrived with different text");
                    return;
                }
                self.got.push_str(&s[overlap..]);
            }
        }
    }

    fn emit(&mut self) -> String {
        if self.diverged.is_some() {
            return String::new();
        }
        let n = self.text.len();
        if self.got.len() <= n {
            if self.text.get(..self.got.len()) != Some(self.got.as_str()) {
                return self.stop("the model started its reply over with different lines");
            }
            return String::new();
        }
        if self.got.get(..n) != Some(self.text.as_str()) {
            return self.stop("the model started its reply over with different lines");
        }
        let new = self.got[n..].to_string();
        self.text = self.got.clone();
        new
    }

    fn stop(&mut self, why: &str) -> String {
        self.diverged = Some(why.to_string());
        self.pending.clear();
        String::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deduplicates_reorders_and_catches_divergence() {
        let mut g = StreamGuard::new();
        assert_eq!(
            g.feed(&Delta::Positioned {
                text: "click 1 2\n".into(),
                offset: 0,
                attempt: 0
            }),
            "click 1 2\n"
        );
        assert_eq!(
            g.feed(&Delta::Positioned {
                text: "click 1 2\n".into(),
                offset: 0,
                attempt: 0
            }),
            ""
        );
        assert_eq!(g.repeats, 1);
        assert_eq!(
            g.feed(&Delta::Positioned {
                text: "done\n".into(),
                offset: 15,
                attempt: 0
            }),
            ""
        );
        assert_eq!(
            g.feed(&Delta::Positioned {
                text: "wait\n".into(),
                offset: 10,
                attempt: 0
            }),
            "wait\ndone\n"
        );
        // Conflicting retry must diverge and stop emitting.
        assert_eq!(
            g.feed(&Delta::Positioned {
                text: "click 9 9\n".into(),
                offset: 0,
                attempt: 1
            }),
            ""
        );
        assert!(g.diverged.is_some());
    }
}
