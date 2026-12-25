//! Energy VAD with adaptive noise floor, hangover, and noise escape.
//! Port of `src/colleo/audio/vad.py`.

#[derive(Debug, Clone, PartialEq)]
pub struct VADEvent {
    pub kind: &'static str, // "start" | "speech" | "end"
    pub pcm: Vec<u8>,
    pub t: f64,
}

pub fn rms_dbfs(pcm: &[u8]) -> f64 {
    let pairs = pcm.len() / 2;
    if pairs == 0 {
        return -120.0;
    }
    let mut acc = 0.0f64;
    for chunk in pcm[..pairs * 2].as_chunks::<2>().0 {
        let sample = i16::from_le_bytes(*chunk) as f64;
        acc += sample * sample;
    }
    let mean = acc / (pairs as f64);
    if mean <= 0.0 {
        return -120.0;
    }
    20.0 * (mean.sqrt() / 32768.0).log10()
}

pub struct EnergyVAD {
    pub rate: usize,
    pub margin_db: f64,
    pub min_db: f64,
    pub start_ms: usize,
    pub hangover_ms: usize,
    pub noise_escape_ms: usize,
    pub noise_escape_db: f64,
    pub noise_steady_db: f64,
    pub max_utterance_s: f64,
    pub noise_db: f64,
    voiced_samples: usize,
    silent_samples: usize,
    steady_samples: usize,
    steady_lo: f64,
    steady_hi: f64,
    peak_db: f64,
    active: bool,
    buf: Vec<u8>,
    pre: Vec<Vec<u8>>,
    total_samples: usize,
}

impl Default for EnergyVAD {
    fn default() -> Self {
        Self::new(16_000)
    }
}

impl EnergyVAD {
    pub fn new(rate: usize) -> Self {
        Self {
            rate,
            margin_db: 12.0,
            min_db: -45.0,
            start_ms: 90,
            hangover_ms: 500,
            noise_escape_ms: 750,
            noise_escape_db: 10.0,
            noise_steady_db: 6.0,
            max_utterance_s: 20.0,
            noise_db: -60.0,
            voiced_samples: 0,
            silent_samples: 0,
            steady_samples: 0,
            steady_lo: 0.0,
            steady_hi: 0.0,
            peak_db: -120.0,
            active: false,
            buf: Vec::new(),
            pre: Vec::new(),
            total_samples: 0,
        }
    }

    fn t(&self) -> f64 {
        (self.total_samples as f64) / (self.rate.max(1) as f64)
    }

    pub fn feed(&mut self, pcm: &[u8], emit_speech: bool) -> Vec<VADEvent> {
        if pcm.is_empty() {
            return Vec::new();
        }
        let samples = pcm.len() / 2;
        self.total_samples += samples;
        let db = rms_dbfs(pcm);
        let voiced = db > self.min_db.max(self.noise_db + self.margin_db);
        if !voiced && !self.active {
            self.noise_db = 0.95 * self.noise_db + 0.05 * db;
        }
        let mut out = Vec::new();
        if !self.active {
            self.pre.push(pcm.to_vec());
            if self.pre.len() > 10 {
                self.pre.remove(0);
            }
            if voiced {
                self.voiced_samples += samples;
                self.peak_db = self.peak_db.max(db);
            } else {
                self.voiced_samples = 0;
                self.peak_db = -120.0;
            }
            if self.voiced_samples * 1000 >= self.start_ms * self.rate {
                self.active = true;
                self.silent_samples = 0;
                self.steady_samples = 0;
                self.buf.clear();
                for c in &self.pre {
                    self.buf.extend_from_slice(c);
                }
                out.push(VADEvent {
                    kind: "start",
                    pcm: Vec::new(),
                    t: self.t(),
                });
            }
            return out;
        }
        self.buf.extend_from_slice(pcm);
        if voiced {
            self.peak_db = self.peak_db.max(db);
            self.silent_samples = 0;
        } else {
            self.silent_samples += samples;
        }
        self.update_steady(db, voiced, samples);
        if emit_speech {
            out.push(VADEvent {
                kind: "speech",
                pcm: self.buf.clone(),
                t: self.t(),
            });
        }
        let escaped = self.noise_escape_ms > 0 && self.steady_samples * 1000 >= self.noise_escape_ms * self.rate;
        if escaped {
            self.noise_db = self.noise_db.max(self.steady_hi);
        }
        let max_samples = (self.max_utterance_s * (self.rate as f64)) as usize;
        if self.silent_samples * 1000 >= self.hangover_ms * self.rate || escaped || (self.buf.len() / 2) >= max_samples
        {
            out.push(VADEvent {
                kind: "end",
                pcm: std::mem::take(&mut self.buf),
                t: self.t(),
            });
            self.active = false;
            self.voiced_samples = 0;
            self.peak_db = -120.0;
            self.pre.clear();
        }
        out
    }

    fn update_steady(&mut self, db: f64, voiced: bool, samples: usize) {
        if !voiced {
            return;
        }
        if db > self.peak_db - self.noise_escape_db {
            self.steady_samples = 0;
            return;
        }
        let lo = self.steady_lo.min(db);
        let hi = self.steady_hi.max(db);
        if self.steady_samples > 0 && hi - lo <= self.noise_steady_db {
            self.steady_lo = lo;
            self.steady_hi = hi;
            self.steady_samples += samples;
        } else {
            self.steady_lo = db;
            self.steady_hi = db;
            self.steady_samples = samples;
        }
    }

    pub fn flush(&mut self) -> Vec<VADEvent> {
        if self.active && !self.buf.is_empty() {
            self.active = false;
            return vec![VADEvent {
                kind: "end",
                pcm: std::mem::take(&mut self.buf),
                t: self.t(),
            }];
        }
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chunk(amp: i16, samples: usize) -> Vec<u8> {
        let mut out = Vec::with_capacity(samples * 2);
        for _ in 0..samples {
            out.extend_from_slice(&amp.to_le_bytes());
        }
        out
    }

    #[test]
    fn ends_on_silence_and_escapes_steady_fan_noise() {
        let mut vad = EnergyVAD::new(16_000);
        let loud = chunk(6000, 320); // 20 ms
        let fan = chunk(800, 320); // steady sound well below speech
        let silence = chunk(0, 320);

        let mut events = Vec::new();
        for _ in 0..10 {
            events.extend(vad.feed(&loud, false));
        }
        assert!(events.iter().any(|e| e.kind == "start"));
        for _ in 0..45 {
            events.extend(vad.feed(&fan, false));
        }
        assert!(
            events.iter().any(|e| e.kind == "end"),
            "fan noise must trigger noise escape"
        );

        // Second utterance ends cleanly on silence hangover.
        let mut vad2 = EnergyVAD::new(16_000);
        for _ in 0..10 {
            vad2.feed(&loud, false);
        }
        let mut ended = false;
        for _ in 0..30 {
            if vad2.feed(&silence, false).iter().any(|e| e.kind == "end") {
                ended = true;
                break;
            }
        }
        assert!(ended);
    }
}
