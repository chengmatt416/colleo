//! Pure Dexter gesture row classifier and command line converter.
//! Port of `src/colleo/point/gestures.py`.

pub const MOVE_MIN_PX: i64 = 3;
pub const DRAG_MIN_PX: i64 = 4;
pub const SCROLL_PX: i64 = 40;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rect {
    pub x: i64,
    pub y: i64,
    pub w: i64,
    pub h: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Gesture {
    pub kind: &'static str, // move | hold | release | click | double | right | scroll
    pub x: f64,
    pub y: f64,
    pub ticks: i64,
}

pub fn classify(
    rows: &[[f64; 5]],
    held: bool,
    button_threshold: f64,
    scroll_threshold: f64,
    scroll_gain: f64,
) -> Gesture {
    let last = rows.last().copied().unwrap_or([0.0; 5]);
    let (x, y) = (last[0], last[1]);
    if rows.iter().any(|r| r[3] > button_threshold) {
        return Gesture {
            kind: "right",
            x,
            y,
            ticks: 0,
        };
    }
    let scroll: f64 = rows
        .iter()
        .filter(|r| r[4].abs() >= scroll_threshold)
        .map(|r| r[4])
        .sum::<f64>()
        * scroll_gain;
    if scroll != 0.0 {
        let mut ticks = scroll as i64;
        if ticks == 0 {
            ticks = if scroll > 0.0 { 1 } else { -1 };
        }
        return Gesture {
            kind: "scroll",
            x,
            y,
            ticks,
        };
    }
    let left: Vec<bool> = rows.iter().map(|r| r[2] > button_threshold).collect();
    let mut prev = held;
    let mut presses = 0usize;
    for &now in &left {
        if now && !prev {
            presses += 1;
        }
        prev = now;
    }
    let kind = if presses >= 2 {
        "double"
    } else if !left.is_empty() && left.iter().all(|&b| b) {
        "hold"
    } else if held {
        "release"
    } else if left.first() == Some(&true) || presses > 0 {
        "click"
    } else {
        "move"
    };
    Gesture { kind, x, y, ticks: 0 }
}

pub fn to_px(x: f64, y: f64, capture: Rect) -> (i64, i64) {
    let px = (capture.x as f64 + x.clamp(0.0, 1.0) * capture.w as f64).round() as i64;
    let py = (capture.y as f64 + y.clamp(0.0, 1.0) * capture.h as f64).round() as i64;
    (px.min(capture.x + capture.w - 1), py.min(capture.y + capture.h - 1))
}

pub struct Lane {
    pub capture: Rect,
    pub cursor: Option<(i64, i64)>,
    pub hold_from: Option<(i64, i64)>,
    pub sent: Vec<String>,
}

impl Lane {
    pub fn new(capture: Rect) -> Self {
        Self {
            capture,
            cursor: None,
            hold_from: None,
            sent: Vec::new(),
        }
    }

    pub fn held(&self) -> bool {
        self.hold_from.is_some()
    }

    pub fn lines(&mut self, g: &Gesture) -> Vec<String> {
        let (x, y) = to_px(g.x, g.y, self.capture);
        let mut out = Vec::new();
        if g.kind == "hold" {
            if self.hold_from.is_none() {
                self.hold_from = Some((x, y));
            }
        } else if g.kind == "release" {
            let (sx, sy) = self.hold_from.take().unwrap_or((x, y));
            if (sx - x).abs() + (sy - y).abs() < DRAG_MIN_PX {
                out.push(format!("click {sx} {sy}"));
            } else {
                out.push(format!("drag {sx} {sy} {x} {y}"));
            }
        } else if self.held() {
            self.hold_from = None;
        }
        match g.kind {
            "click" => {
                out.push(format!("click {x} {y}"));
                self.cursor = Some((x, y));
            }
            "double" => {
                out.push(format!("double {x} {y}"));
                self.cursor = Some((x, y));
            }
            "right" => {
                out.push(format!("click {x} {y} right"));
                self.cursor = Some((x, y));
            }
            "scroll" => {
                out.push(format!("scroll {x} {y} 0 {}", -g.ticks * SCROLL_PX));
                self.cursor = Some((x, y));
            }
            "move" => {
                if self
                    .cursor
                    .is_none_or(|(lx, ly)| (lx - x).abs() + (ly - y).abs() >= MOVE_MIN_PX)
                {
                    out.push(format!("move {x} {y}"));
                    self.cursor = Some((x, y));
                }
            }
            _ => {
                self.cursor = Some((x, y));
            }
        }
        self.sent.extend(out.iter().cloned());
        out
    }
}

pub fn presses_twice(rows: &[[f64; 5]], threshold: f64) -> bool {
    for col in [2usize, 3usize] {
        let mut prev = false;
        let mut count = 0;
        for r in rows {
            let down = r[col] >= threshold;
            if down && !prev {
                count += 1;
            }
            prev = down;
        }
        if count >= 2 {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hold_and_release_emit_drag_or_click() {
        let mut lane = Lane::new(Rect {
            x: 0,
            y: 0,
            w: 1000,
            h: 1000,
        });
        assert!(
            lane.lines(&Gesture {
                kind: "hold",
                x: 0.1,
                y: 0.1,
                ticks: 0
            })
            .is_empty()
        );
        assert_eq!(
            lane.lines(&Gesture {
                kind: "release",
                x: 0.5,
                y: 0.5,
                ticks: 0
            }),
            vec!["drag 100 100 500 500"]
        );
        assert!(
            lane.lines(&Gesture {
                kind: "hold",
                x: 0.2,
                y: 0.2,
                ticks: 0
            })
            .is_empty()
        );
        assert_eq!(
            lane.lines(&Gesture {
                kind: "release",
                x: 0.201,
                y: 0.201,
                ticks: 0
            }),
            vec!["click 200 200"]
        );
    }
}
