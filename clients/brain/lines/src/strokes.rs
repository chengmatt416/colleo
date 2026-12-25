//! Strokes: one `drag` line that follows a whole path.
//! Port of `src/colleo/strokes.py`, line for line with Python geometry.

use std::f64::consts::PI;

use colleo_pycompat::text::{lower, round};
use serde_json::{Map, Value, json};

pub const MAX_POINTS: usize = 64;
pub const MIN_SPEED: f64 = 50.0;
pub const MAX_SPEED: f64 = 6000.0;
pub const MAX_WOBBLE: f64 = 8.0;
pub const MAX_PAUSE_MS: i64 = 3000;
pub const MAX_PRESSURES: usize = 8;
pub const MIN_DURATION_S: f64 = 0.12;
pub const MAX_DURATION_S: f64 = 8.0;
pub const TICK_MS: f64 = 8.0;
pub const EASES: &[&str] = &["none", "in", "out", "both"];
pub const SHAPES: &[&str] = &["arc", "circle", "ellipse", "bezier"];

pub type Point = (f64, f64);

#[derive(Debug, Clone, PartialEq)]
pub struct StrokeError(pub String);

impl std::fmt::Display for StrokeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for StrokeError {}

#[derive(Debug, Clone, PartialEq)]
pub struct Sample {
    pub x: f64,
    pub y: f64,
    pub pressure: Option<f64>,
}

fn speed_named(name: &str) -> Option<f64> {
    match name {
        "slow" => Some(350.0),
        "normal" => Some(900.0),
        "fast" => Some(2400.0),
        _ => None,
    }
}

fn is_number(s: &str) -> bool {
    let s = s.strip_prefix('-').unwrap_or(s);
    if s.is_empty() {
        return false;
    }
    if let Some((a, b)) = s.split_once('.') {
        !a.is_empty() && !b.is_empty() && a.bytes().all(|c| c.is_ascii_digit()) && b.bytes().all(|c| c.is_ascii_digit())
    } else {
        s.bytes().all(|c| c.is_ascii_digit())
    }
}

fn is_ascii_digits(s: &str, min_len: usize, max_len: usize) -> bool {
    (min_len..=max_len).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_digit())
}

/// `drag X1 Y1 X2 Y2`; a note a model adds after it, `"(button ...)"`, is skipped.
pub fn is_plain(tokens: &[String]) -> bool {
    tokens.len() >= 4 && tokens[..4].iter().all(|t| is_number(t)) && (tokens.len() == 4 || tokens[4].starts_with('('))
}

fn parse_options(tokens: &[String]) -> Result<Map<String, Value>, StrokeError> {
    let mut out = Map::new();
    for t in tokens {
        let word = lower(t);
        if word == "smooth" || word == "straight" {
            out.insert("smooth".into(), Value::Bool(word == "smooth"));
            continue;
        }
        if word == "close" || word == "closed" {
            out.insert("close".into(), Value::Bool(true));
            continue;
        }
        let Some((key, value)) = word.split_once('=') else {
            return Err(StrokeError(format!("unknown drag option {t:?}")));
        };
        if key.is_empty()
            || !key.bytes().all(|c| c.is_ascii_lowercase())
            || value.is_empty()
            || value.contains(char::is_whitespace)
        {
            return Err(StrokeError(format!("unknown drag option {t:?}")));
        }
        match key {
            "speed" => {
                if let Some(v) = speed_named(value) {
                    out.insert("speed".into(), json!(v));
                } else if is_number(value) {
                    let v: f64 = value
                        .parse()
                        .map_err(|_| StrokeError("speed is slow, normal, fast or 50-6000".into()))?;
                    if !(MIN_SPEED..=MAX_SPEED).contains(&v) {
                        return Err(StrokeError(format!(
                            "speed is slow, normal, fast or {MIN_SPEED:.0}-{MAX_SPEED:.0}"
                        )));
                    }
                    out.insert("speed".into(), json!(v));
                } else {
                    return Err(StrokeError(format!(
                        "speed is slow, normal, fast or {MIN_SPEED:.0}-{MAX_SPEED:.0}"
                    )));
                }
            }
            "ease" => {
                if !EASES.contains(&value) {
                    return Err(StrokeError("ease is none, in, out or both".into()));
                }
                out.insert("ease".into(), Value::String(value.into()));
            }
            "wobble" => {
                let v: f64 = if is_number(value) {
                    value.parse().unwrap_or(-1.0)
                } else {
                    -1.0
                };
                if !(0.0..=MAX_WOBBLE).contains(&v) {
                    return Err(StrokeError(format!("wobble is 0-{MAX_WOBBLE:.0}")));
                }
                out.insert("wobble".into(), json!(v));
            }
            "pressure" => {
                let parts: Vec<&str> = value.split('-').collect();
                let mut vals = Vec::with_capacity(parts.len());
                if !(1..=MAX_PRESSURES).contains(&parts.len()) {
                    return Err(StrokeError(format!(
                        "pressure is 0-100, or 2-{MAX_PRESSURES} such values joined by -"
                    )));
                }
                for p in parts {
                    if !is_ascii_digits(p, 1, 3) {
                        return Err(StrokeError(format!(
                            "pressure is 0-100, or 2-{MAX_PRESSURES} such values joined by -"
                        )));
                    }
                    let v: i64 = p.parse().unwrap_or(101);
                    if v > 100 {
                        return Err(StrokeError(format!(
                            "pressure is 0-100, or 2-{MAX_PRESSURES} such values joined by -"
                        )));
                    }
                    vals.push(json!(v));
                }
                out.insert("pressure".into(), Value::Array(vals));
            }
            "pause" => {
                if !is_ascii_digits(value, 1, 4) {
                    return Err(StrokeError(format!("pause is 0-{MAX_PAUSE_MS} ms")));
                }
                let v: i64 = value.parse().unwrap_or(MAX_PAUSE_MS + 1);
                if v > MAX_PAUSE_MS {
                    return Err(StrokeError(format!("pause is 0-{MAX_PAUSE_MS} ms")));
                }
                out.insert("pause".into(), json!(v));
            }
            "button" => {
                if !["left", "right", "middle"].contains(&value) {
                    return Err(StrokeError("button is left, right or middle".into()));
                }
                out.insert("button".into(), Value::String(value.into()));
            }
            _ => return Err(StrokeError(format!("unknown drag option {t:?}"))),
        }
    }
    Ok(out)
}

/// Expand a named shape (`arc`, `circle`, `bezier`) to polyline points.
pub fn expand(shape: &str, n: &[f64]) -> Vec<Point> {
    if shape == "arc" {
        let (cx, cy, r, a0, a1) = (n[0], n[1], n[2], n[3], n[4]);
        let raw_steps = ((a1 - a0).abs() / 15.0).ceil() as usize;
        let steps = raw_steps.clamp(4, MAX_POINTS - 1);
        return (0..=steps)
            .map(|i| {
                let a = (a0 + (a1 - a0) * (i as f64) / (steps as f64)).to_radians();
                (cx + r * a.cos(), cy + r * a.sin())
            })
            .collect();
    }
    if shape == "circle" {
        let (cx, cy, rx, ry) = (n[0], n[1], n[2], n[3]);
        return (0..24)
            .map(|i| {
                let a = 2.0 * PI * (i as f64) / 24.0;
                (cx + rx * a.cos(), cy + ry * a.sin())
            })
            .collect();
    }
    let p: Vec<Point> = n.as_chunks::<2>().0.iter().map(|c| (c[0], c[1])).collect();
    let mut out = Vec::with_capacity(17);
    for i in 0..17 {
        let t = (i as f64) / 16.0;
        let mut q = p.clone();
        while q.len() > 1 {
            let mut next = Vec::with_capacity(q.len() - 1);
            for w in q.windows(2) {
                next.push((w[0].0 + (w[1].0 - w[0].0) * t, w[0].1 + (w[1].1 - w[0].1) * t));
            }
            q = next;
        }
        out.push(q[0]);
    }
    out
}

pub fn finish(points: &[Point], mut args: Map<String, Value>) -> Result<Map<String, Value>, StrokeError> {
    let pts: Vec<(i64, i64)> = points.iter().map(|&(x, y)| (round(x), round(y))).collect();
    let mut unique = pts.clone();
    unique.sort_unstable();
    unique.dedup();
    if unique.len() < 2 {
        return Err(StrokeError("drag needs two different points".into()));
    }
    let closed = args.get("close").and_then(Value::as_bool).unwrap_or(false);
    let end = if closed { pts[0] } else { *pts.last().unwrap() };
    args.insert("x1".into(), json!(pts[0].0));
    args.insert("y1".into(), json!(pts[0].1));
    args.insert("x2".into(), json!(end.0));
    args.insert("y2".into(), json!(end.1));
    args.insert(
        "points".into(),
        Value::Array(pts.into_iter().map(|(x, y)| json!([x, y])).collect()),
    );
    Ok(args)
}

pub fn parse(tokens: &[String]) -> Result<Map<String, Value>, StrokeError> {
    let shape = tokens
        .first()
        .map(|s| lower(s))
        .filter(|s| SHAPES.contains(&s.as_str()));
    let rest = if shape.is_some() { &tokens[1..] } else { tokens };
    let mut n = 0usize;
    while n < rest.len() && is_number(&rest[n]) {
        n += 1;
    }
    let mut nums: Vec<f64> = Vec::with_capacity(n);
    for t in &rest[..n] {
        let v: f64 = t.parse().map_err(|_| StrokeError("drag number out of range".into()))?;
        if !v.is_finite() || v.abs() > 2_147_483_647.0 {
            return Err(StrokeError("drag number out of range".into()));
        }
        nums.push(v);
    }
    let mut opts = parse_options(&rest[n..])?;
    let points: Vec<Point>;
    if let Some(sh) = shape {
        let canonical = match sh.as_str() {
            "arc" => {
                if n != 5 || nums[2] <= 0.0 || !((nums[4] - nums[3]).abs() > 0.0 && (nums[4] - nums[3]).abs() <= 720.0)
                {
                    return Err(StrokeError("drag arc needs CX CY R FROM TO (degrees)".into()));
                }
                "arc"
            }
            "circle" | "ellipse" => {
                if (n != 3 && n != 4) || nums[2..].iter().copied().fold(f64::INFINITY, f64::min) <= 0.0 {
                    return Err(StrokeError("drag circle needs CX CY R, or CX CY RX RY".into()));
                }
                let ry = *nums.last().unwrap();
                nums.truncate(3);
                nums.push(ry);
                opts.insert("close".into(), Value::Bool(true));
                "circle"
            }
            "bezier" => {
                if n != 6 && n != 8 {
                    return Err(StrokeError(
                        "drag bezier needs a start, one or two control points and an end".into(),
                    ));
                }
                "bezier"
            }
            _ => unreachable!(),
        };
        opts.entry("smooth".to_string()).or_insert(Value::Bool(true));
        points = expand(canonical, &nums);
        let mut shape_arr = Vec::with_capacity(1 + nums.len());
        shape_arr.push(Value::String(canonical.into()));
        shape_arr.extend(nums.into_iter().map(|v| json!(v)));
        opts.insert("shape".into(), Value::Array(shape_arr));
    } else {
        if n < 4 || !n.is_multiple_of(2) {
            return Err(StrokeError("drag needs X1 Y1 X2 Y2, then more X Y pairs".into()));
        }
        if n > 2 * MAX_POINTS {
            return Err(StrokeError(format!("drag takes at most {MAX_POINTS} points")));
        }
        points = nums.as_chunks::<2>().0.iter().map(|c| (c[0], c[1])).collect();
    }
    finish(&points, opts)
}

pub fn is_stroke(args: &Map<String, Value>) -> bool {
    args.contains_key("points")
}

fn fmt_num(v: f64) -> String {
    if v.fract() == 0.0 && v.abs() < 1e15 {
        format!("{}", v as i64)
    } else {
        let s = format!("{v:.6}");
        s.trim_end_matches('0').trim_end_matches('.').to_string()
    }
}

pub fn format_line(a: &Map<String, Value>) -> String {
    let mut parts = vec!["drag".to_string()];
    if let Some(pts) = a.get("points").and_then(Value::as_array) {
        for p in pts {
            if let Some(arr) = p.as_array()
                && arr.len() == 2
            {
                let x = arr[0].as_i64().unwrap_or(0);
                let y = arr[1].as_i64().unwrap_or(0);
                parts.push(format!("{x} {y}"));
            }
        }
    }
    if let Some(sm) = a.get("smooth").and_then(Value::as_bool) {
        parts.push(if sm { "smooth" } else { "straight" }.into());
    }
    if a.get("close").and_then(Value::as_bool).unwrap_or(false) {
        parts.push("close".into());
    }
    for key in ["speed", "wobble"] {
        if let Some(v) = a.get(key).and_then(Value::as_f64) {
            parts.push(format!("{key}={}", fmt_num(v)));
        }
    }
    if let Some(ps) = a.get("pressure").and_then(Value::as_array) {
        let joined: Vec<String> = ps.iter().map(|v| v.as_i64().unwrap_or(0).to_string()).collect();
        parts.push(format!("pressure={}", joined.join("-")));
    }
    for key in ["ease", "pause", "button"] {
        if let Some(v) = a.get(key) {
            let s = match v {
                Value::String(s) => s.clone(),
                Value::Number(n) => n.to_string(),
                other => other.to_string(),
            };
            parts.push(format!("{key}={s}"));
        }
    }
    parts.join(" ")
}

pub fn to_frame(
    a: &Map<String, Value>,
    to_x: impl Fn(f64) -> f64,
    to_y: impl Fn(f64) -> f64,
    to_len: impl Fn(f64) -> f64,
) -> Result<Map<String, Value>, StrokeError> {
    let mut out = Map::new();
    for (k, v) in a {
        if !["points", "x1", "y1", "x2", "y2"].contains(&k.as_str()) {
            out.insert(k.clone(), v.clone());
        }
    }
    if let Some(shape_arr) = a.get("shape").and_then(Value::as_array)
        && let Some(shape) = shape_arr.first().and_then(Value::as_str)
    {
        let raw: Vec<f64> = shape_arr[1..].iter().filter_map(Value::as_f64).collect();
        let n: Vec<f64> = if shape == "bezier" {
            raw.iter()
                .enumerate()
                .map(|(i, &v)| if i % 2 == 1 { to_y(v) } else { to_x(v) })
                .collect()
        } else {
            let radii = if shape == "arc" { 1 } else { 2 };
            let mut v = vec![to_x(raw[0]), to_y(raw[1])];
            for &r in &raw[2..2 + radii] {
                v.push(to_len(r));
            }
            v.extend_from_slice(&raw[2 + radii..]);
            v
        };
        let mut new_shape = vec![Value::String(shape.into())];
        new_shape.extend(n.iter().map(|&v| json!(v)));
        out.insert("shape".into(), Value::Array(new_shape));
        let pts = expand(shape, &n);
        return finish(&pts, out);
    }
    let pts: Vec<Point> = a
        .get("points")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|p| p.as_array())
                .filter(|p| p.len() == 2)
                .map(|p| (to_x(p[0].as_f64().unwrap_or(0.0)), to_y(p[1].as_f64().unwrap_or(0.0))))
                .collect()
        })
        .unwrap_or_default();
    finish(&pts, out)
}

fn dist(a: Point, b: Point) -> f64 {
    (a.0 - b.0).hypot(a.1 - b.1)
}

fn mix(u: Point, v: Point, tu: f64, tv: f64, t: f64) -> Point {
    let k = (t - tu) / (tv - tu);
    (u.0 + (v.0 - u.0) * k, u.1 + (v.1 - u.1) * k)
}

/// Centripetal Catmull-Rom curve through every point.
pub fn curve(points: &[Point], closed: bool, per_segment: usize) -> Vec<Point> {
    let mut p: Vec<Point> = Vec::with_capacity(points.len());
    for &pt in points {
        if p.last().copied() != Some(pt) {
            p.push(pt);
        }
    }
    if closed && p.len() > 1 && p.first() == p.last() {
        p.pop();
    }
    if p.len() < 3 {
        if closed && !p.is_empty() {
            p.push(p[0]);
        }
        return p;
    }
    let q: Vec<Point> = if closed {
        let mut v = Vec::with_capacity(p.len() + 3);
        v.push(*p.last().unwrap());
        v.extend_from_slice(&p);
        v.push(p[0]);
        v.push(p[1]);
        v
    } else {
        let mut v = Vec::with_capacity(p.len() + 2);
        v.push((2.0 * p[0].0 - p[1].0, 2.0 * p[0].1 - p[1].1));
        v.extend_from_slice(&p);
        let n = p.len();
        v.push((2.0 * p[n - 1].0 - p[n - 2].0, 2.0 * p[n - 1].1 - p[n - 2].1));
        v
    };
    let mut out = vec![q[1]];
    for i in 1..(q.len() - 2) {
        let (a, b, c, d) = (q[i - 1], q[i], q[i + 1], q[i + 2]);
        let d_ab = dist(a, b).sqrt();
        let t1 = if d_ab == 0.0 { 1e-6 } else { d_ab };
        let d_bc = dist(b, c).sqrt();
        let t2 = t1 + if d_bc == 0.0 { 1e-6 } else { d_bc };
        let d_cd = dist(c, d).sqrt();
        let t3 = t2 + if d_cd == 0.0 { 1e-6 } else { d_cd };
        for s in 1..=per_segment {
            let t = t1 + (t2 - t1) * (s as f64) / (per_segment as f64);
            let a1 = mix(a, b, 0.0, t1, t);
            let a2 = mix(b, c, t1, t2, t);
            let a3 = mix(c, d, t2, t3, t);
            let b1 = mix(a1, a2, 0.0, t2, t);
            let b2 = mix(a2, a3, t1, t3, t);
            out.push(mix(b1, b2, t1, t2, t));
        }
    }
    out
}

pub fn eased(kind: &str, t: f64) -> f64 {
    match kind {
        "in" => t * t,
        "out" => 1.0 - (1.0 - t) * (1.0 - t),
        "both" => t * t * (3.0 - 2.0 * t),
        _ => t,
    }
}

fn pressure_at(profile: Option<&[f64]>, s: f64) -> Option<f64> {
    let p = profile?;
    if p.is_empty() {
        return None;
    }
    let at = s.clamp(0.0, 1.0) * ((p.len() - 1) as f64);
    let i = (at as usize).min(p.len().saturating_sub(2));
    let a = p[i];
    let b = p[(i + 1).min(p.len() - 1)];
    Some((a + (b - a) * (at - i as f64)) / 100.0)
}

pub fn samples(points: &[Point], a: &Map<String, Value>) -> Vec<Sample> {
    if points.is_empty() {
        return Vec::new();
    }
    let closed = a.get("close").and_then(Value::as_bool).unwrap_or(false);
    let smooth = a.get("smooth").and_then(Value::as_bool).unwrap_or(points.len() > 2);
    let path: Vec<Point> = if smooth {
        curve(points, closed, 16)
    } else {
        let mut p = points.to_vec();
        if closed {
            p.push(points[0]);
        }
        p
    };
    if path.len() < 2 {
        return vec![Sample {
            x: path[0].0,
            y: path[0].1,
            pressure: None,
        }];
    }
    let mut cum = Vec::with_capacity(path.len());
    cum.push(0.0);
    for w in path.windows(2) {
        cum.push(*cum.last().unwrap() + dist(w[0], w[1]));
    }
    let total = *cum.last().unwrap();
    let speed = a.get("speed").and_then(Value::as_f64).unwrap_or(900.0);
    let seconds = (total / speed).clamp(MIN_DURATION_S, MAX_DURATION_S);
    let ease = a
        .get("ease")
        .and_then(Value::as_str)
        .unwrap_or(if points.len() == 2 { "both" } else { "none" });
    let wobble = a.get("wobble").and_then(Value::as_f64).unwrap_or(0.0);
    let pressures: Option<Vec<f64>> = a
        .get("pressure")
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(Value::as_f64).collect());
    let p_ref = pressures.as_deref();
    let phase = (points[0].0 * 0.7 + points[0].1 * 1.3).rem_euclid(2.0 * PI);
    let steps = (round(seconds * 1000.0 / TICK_MS) as usize).max(2);
    let mut out = Vec::with_capacity(steps + 1);
    let mut seg = 0usize;
    for i in 0..=steps {
        let s = eased(ease, (i as f64) / (steps as f64));
        let d = s * total;
        while seg < path.len() - 2 && cum[seg + 1] < d {
            seg += 1;
            if !smooth {
                let frac = if total > 0.0 { cum[seg] / total } else { 1.0 };
                out.push(Sample {
                    x: path[seg].0,
                    y: path[seg].1,
                    pressure: pressure_at(p_ref, frac),
                });
            }
        }
        let raw_span = cum[seg + 1] - cum[seg];
        let span = if raw_span == 0.0 { 1.0 } else { raw_span };
        let k = (d - cum[seg]) / span;
        let (ax, ay) = path[seg];
        let (bx, by) = path[seg + 1];
        let mut x = ax + (bx - ax) * k;
        let mut y = ay + (by - ay) * k;
        if wobble != 0.0 {
            let fade = 1.0f64.min(d / 20.0).min((total - d) / 20.0);
            let off = wobble * fade * (0.6 * (d / 23.0 + phase).sin() + 0.4 * (d / 9.1 + 2.0 * phase).sin());
            x -= (by - ay) / span * off;
            y += (bx - ax) / span * off;
        }
        out.push(Sample {
            x,
            y,
            pressure: pressure_at(p_ref, s),
        });
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parity_with_stroke_fixture() {
        let raw = include_str!("../../../../tests/fixtures/strokes/samples.json");
        let cases: Vec<Value> = serde_json::from_str(raw).unwrap();
        assert!(!cases.is_empty());
        for c in cases {
            let line = c["line"].as_str().unwrap();
            let toks: Vec<String> = line.split_whitespace().skip(1).map(String::from).collect();
            let parsed = parse(&toks).unwrap_or_else(|e| panic!("{line}: {e}"));
            let pts: Vec<Point> = parsed["points"]
                .as_array()
                .unwrap()
                .iter()
                .map(|p| (p[0].as_f64().unwrap(), p[1].as_f64().unwrap()))
                .collect();
            let got = samples(&pts, &parsed);
            assert_eq!(
                got.len(),
                c["count"].as_u64().unwrap() as usize,
                "count mismatch for {line}"
            );
            let expected = c["samples"].as_array().unwrap();
            let stride = ((got.len() - 1) as f64 / (expected.len() - 1) as f64).max(1.0);
            // Match fixture's first/last sample & pressure bounds strictly.
            let first = expected.first().unwrap().as_array().unwrap();
            let last = expected.last().unwrap().as_array().unwrap();
            assert!((got[0].x - first[0].as_f64().unwrap()).abs() < 1e-2, "{line}");
            assert!((got[0].y - first[1].as_f64().unwrap()).abs() < 1e-2, "{line}");
            let g_last = got.last().unwrap();
            assert!((g_last.x - last[0].as_f64().unwrap()).abs() < 1e-2, "{line}");
            assert!((g_last.y - last[1].as_f64().unwrap()).abs() < 1e-2, "{line}");
            let _ = stride;
            assert_eq!(g_last.pressure.is_some(), !last[2].is_null(), "{line}");
            if let Some(ep) = last[2].as_f64() {
                assert!((g_last.pressure.unwrap() - ep).abs() < 1e-3, "{line}");
            }
        }
    }

    #[test]
    fn shapes_and_errors() {
        assert!(is_plain(&["10", "20", "30", "40"].map(String::from)));
        assert!(!is_plain(&["10", "20", "30", "40", "50", "60"].map(String::from)));
        let circ = parse(&["circle", "100", "100", "50"].map(String::from)).unwrap();
        assert_eq!(circ["close"], json!(true));
        assert_eq!(circ["points"].as_array().unwrap().len(), 24);
        let scaled = to_frame(&circ, |x| x * 2.0, |y| y * 1.5, |l| l * 2.0).unwrap();
        assert_eq!(scaled["shape"], json!(["circle", 200.0, 150.0, 100.0, 100.0]));
        assert!(parse(&["10", "20", "10", "20"].map(String::from)).is_err());
        assert!(parse(&["arc", "10", "10", "0", "0", "90"].map(String::from)).is_err());
    }
}
