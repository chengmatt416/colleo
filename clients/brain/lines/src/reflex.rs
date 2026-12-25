//! Reflex rules: one `react` line that plays a fast game by itself.
//! Port of `src/colleo/reflex.py`, line for line.

use colleo_pycompat::text::lower;
use serde_json::{Map, Value, json};

pub const MAX_SECONDS: i64 = 60;
pub const MAX_RULES: usize = 8;
pub const MIN_BOX: i64 = 4;
pub const MAX_BOX_AREA: i64 = 4_000_000;
pub const DEFAULT_EVERY_MS: i64 = 120;
const SIDES: &[&str] = &["right", "left", "top", "bottom"];

#[derive(Debug, Clone, PartialEq)]
pub struct ReflexError(pub String);

impl std::fmt::Display for ReflexError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for ReflexError {}

fn is_color(s: &str) -> bool {
    s.len() == 7 && s.starts_with('#') && s[1..].bytes().all(|c| c.is_ascii_hexdigit())
}

fn is_int(s: &str) -> bool {
    let s = s.strip_prefix('-').unwrap_or(s);
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}

fn is_game_key(k: &str) -> bool {
    matches!(k, "up" | "down" | "left" | "right" | "space")
        || (k.len() == 1 && k.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit()))
}

struct Words {
    w: Vec<String>,
    i: usize,
}

impl Words {
    fn new(text: &str) -> Self {
        let w = text.replace(',', " ").split_whitespace().map(String::from).collect();
        Self { w, i: 0 }
    }

    fn peek(&self) -> String {
        self.w.get(self.i).map(|s| lower(s)).unwrap_or_default()
    }

    fn next(&mut self, what: &str) -> Result<String, ReflexError> {
        let Some(s) = self.w.get(self.i) else {
            return Err(ReflexError(format!("react is missing {what}")));
        };
        self.i += 1;
        Ok(lower(s))
    }

    fn take(&mut self, word: &str) -> bool {
        if self.peek() == word {
            self.i += 1;
            true
        } else {
            false
        }
    }

    fn number(&mut self, what: &str, lo: i64, hi: i64) -> Result<i64, ReflexError> {
        let raw = self.next(what)?;
        let t = raw.strip_suffix("ms").unwrap_or(&raw);
        if !is_int(t) {
            return Err(ReflexError(format!("react needs {what} from {lo} to {hi}, not {t}")));
        }
        let v: i64 = t
            .parse()
            .map_err(|_| ReflexError(format!("react needs {what} from {lo} to {hi}, not {t}")))?;
        if !(lo..=hi).contains(&v) {
            return Err(ReflexError(format!("react needs {what} from {lo} to {hi}, not {t}")));
        }
        Ok(v)
    }

    fn color(&mut self) -> Result<String, ReflexError> {
        let t = self.next("a colour")?;
        if !is_color(&t) {
            return Err(ReflexError(format!("react colours are #RRGGBB, not {t}")));
        }
        Ok(t)
    }

    fn r#box(&mut self) -> Result<Vec<i64>, ReflexError> {
        let x = self.number("X", 0, 100_000)?;
        let y = self.number("Y", 0, 100_000)?;
        let w = self.number("W", MIN_BOX, 100_000)?;
        let h = self.number("H", MIN_BOX, 100_000)?;
        if w * h > MAX_BOX_AREA {
            return Err(ReflexError("a react box is too large".into()));
        }
        Ok(vec![x, y, w, h])
    }
}

fn parse_check(t: &mut Words) -> Result<Map<String, Value>, ReflexError> {
    let word = t.next("a check")?;
    let mut c = Map::new();
    match word.as_str() {
        "object" | "clear" => {
            c.insert("check".into(), Value::String(word));
            c.insert("box".into(), json!(t.r#box()?));
            Ok(c)
        }
        "color" | "colour" => {
            c.insert("check".into(), Value::String("color".into()));
            c.insert("color".into(), Value::String(t.color()?));
            c.insert("box".into(), json!(t.r#box()?));
            Ok(c)
        }
        "still" => {
            c.insert("check".into(), Value::String("still".into()));
            c.insert("ms".into(), json!(t.number("MS", 200, 10_000)?));
            c.insert("box".into(), json!(t.r#box()?));
            Ok(c)
        }
        "arrives" => {
            c.insert("check".into(), Value::String("arrives".into()));
            c.insert("ms".into(), json!(t.number("MS", 10, 2000)?));
            c.insert("box".into(), json!(t.r#box()?));
            let side = if t.take("from") {
                let s = t.next("a side")?;
                if !SIDES.contains(&s.as_str()) {
                    return Err(ReflexError(format!("react arrives from {}", SIDES.join(", "))));
                }
                s
            } else {
                "right".into()
            };
            c.insert("side".into(), Value::String(side));
            Ok(c)
        }
        w if is_color(w) => {
            let side = t.next("below or above")?;
            if side != "below" && side != "above" {
                return Err(ReflexError("react compares a colour with below or above".into()));
            }
            c.insert("check".into(), Value::String(side));
            c.insert("color".into(), Value::String(w.into()));
            if t.take("gap") {
                c.insert("gap".into(), Value::String(t.color()?));
            } else {
                c.insert("line".into(), json!(t.number("a screen line", 0, 100_000)?));
            }
            c.insert("box".into(), json!(t.r#box()?));
            Ok(c)
        }
        _ => Err(ReflexError(format!("react does not know the check {word:?}"))),
    }
}

fn parse_key(t: &mut Words) -> Result<String, ReflexError> {
    let raw = t.next("a key")?;
    let k = raw
        .strip_prefix("arrow")
        .unwrap_or(&raw)
        .trim_matches(|c| c == '_' || c == '-');
    if !is_game_key(k) {
        return Err(ReflexError(format!(
            "react only presses arrows, space, letters and digits, not {k}"
        )));
    }
    Ok(k.into())
}

fn parse_action(t: &mut Words) -> Result<Map<String, Value>, ReflexError> {
    t.take("then");
    let word = t.next("an action")?;
    let mut a = Map::new();
    match word.as_str() {
        "press" => {
            a.insert("do".into(), Value::String("press".into()));
            a.insert("key".into(), Value::String(parse_key(t)?));
            Ok(a)
        }
        "hold" => {
            a.insert("do".into(), Value::String("hold".into()));
            a.insert("key".into(), Value::String(parse_key(t)?));
            a.insert("hold_ms".into(), json!(t.number("MS", 20, 3000)?));
            Ok(a)
        }
        "click" => {
            if t.take("it") {
                a.insert("do".into(), Value::String("click_it".into()));
            } else {
                let x = t.number("X", 0, 100_000)?;
                let y = t.number("Y", 0, 100_000)?;
                a.insert("do".into(), Value::String("click".into()));
                a.insert("at".into(), json!([x, y]));
            }
            Ok(a)
        }
        "steer" => {
            let body = t.color()?;
            if !t.take("to") {
                return Err(ReflexError(
                    "react steers one colour to another: steer #BODY to #GOAL step N".into(),
                ));
            }
            let goal = t.color()?;
            if !t.take("step") {
                return Err(ReflexError("react steer needs step N (the cell size in px)".into()));
            }
            let step = t.number("the cell size", 4, 200)?;
            a.insert("do".into(), Value::String("steer".into()));
            a.insert("body".into(), Value::String(body));
            a.insert("goal".into(), Value::String(goal));
            a.insert("step".into(), json!(step));
            Ok(a)
        }
        _ => Err(ReflexError(format!("react does not know the action {word:?}"))),
    }
}

pub fn parse(rest: &str) -> Result<Map<String, Value>, ReflexError> {
    let trimmed = rest.trim();
    let (head, body) = match trimmed.split_once(' ') {
        Some((h, b)) => (h, b),
        None => (trimmed, ""),
    };
    let head_low = lower(head);
    let secs_str = head_low.strip_suffix('s').unwrap_or(&head_low);
    let seconds: i64 = if !secs_str.is_empty() && secs_str.bytes().all(|c| c.is_ascii_digit()) {
        secs_str.parse().unwrap_or(0)
    } else {
        0
    };
    if !(1..=MAX_SECONDS).contains(&seconds) {
        return Err(ReflexError(format!(
            "react starts with how long it runs, 1s to {MAX_SECONDS}s"
        )));
    }
    let mut rules: Vec<Value> = Vec::new();
    for part in body.split(';').map(str::trim).filter(|p| !p.is_empty()) {
        let mut t = Words::new(part);
        let stop = t.take("stop");
        if !t.take("when") {
            return Err(ReflexError("each react rule starts with when, or stop when".into()));
        }
        let mut rule = parse_check(&mut t)?;
        if stop {
            rule.insert("do".into(), Value::String("stop".into()));
        } else {
            let act = parse_action(&mut t)?;
            for (k, v) in act {
                rule.insert(k, v);
            }
            let every = if t.take("every") {
                t.number("MS", 16, 10_000)?
            } else {
                DEFAULT_EVERY_MS
            };
            rule.insert("every".into(), json!(every));
        }
        let leftover = t.peek();
        if !leftover.is_empty() {
            return Err(ReflexError(format!("react did not expect {leftover:?}")));
        }
        rules.push(Value::Object(rule));
    }
    if rules.is_empty() || rules.len() > MAX_RULES {
        return Err(ReflexError(format!("react takes 1 to {MAX_RULES} rules")));
    }
    if rules.iter().all(|r| r["do"].as_str() == Some("stop")) {
        return Err(ReflexError("react needs a rule that does something".into()));
    }
    let mut out = Map::new();
    out.insert("seconds".into(), json!(seconds));
    out.insert("rules".into(), Value::Array(rules));
    Ok(out)
}

pub fn format_line(a: &Map<String, Value>) -> String {
    let seconds = a.get("seconds").and_then(Value::as_i64).unwrap_or(0);
    let mut out = Vec::new();
    if let Some(rules) = a.get("rules").and_then(Value::as_array) {
        for rv in rules {
            let Some(r) = rv.as_object() else { continue };
            let box_str = r["box"]
                .as_array()
                .map(|b| {
                    b.iter()
                        .map(|v| v.as_i64().unwrap_or(0).to_string())
                        .collect::<Vec<_>>()
                        .join(" ")
                })
                .unwrap_or_default();
            let c = r["check"].as_str().unwrap_or("");
            let check = match c {
                "object" | "clear" => format!("{c} {box_str}"),
                "color" => format!("color {} {box_str}", r["color"].as_str().unwrap_or("")),
                "still" => format!("still {} {box_str}", r["ms"].as_i64().unwrap_or(0)),
                "arrives" => format!(
                    "arrives {} {box_str} from {}",
                    r["ms"].as_i64().unwrap_or(0),
                    r["side"].as_str().unwrap_or("right")
                ),
                _ => {
                    let target = if let Some(g) = r.get("gap").and_then(Value::as_str) {
                        format!("gap {g}")
                    } else {
                        r["line"].as_i64().unwrap_or(0).to_string()
                    };
                    format!("{} {c} {target} {box_str}", r["color"].as_str().unwrap_or(""))
                }
            };
            let d = r["do"].as_str().unwrap_or("");
            if d == "stop" {
                out.push(format!("stop when {check}"));
                continue;
            }
            let action = match d {
                "press" => format!("press {}", r["key"].as_str().unwrap_or("")),
                "hold" => format!(
                    "hold {} {}",
                    r["key"].as_str().unwrap_or(""),
                    r["hold_ms"].as_i64().unwrap_or(0)
                ),
                "click_it" => "click it".into(),
                "click" => format!(
                    "click {} {}",
                    r["at"][0].as_i64().unwrap_or(0),
                    r["at"][1].as_i64().unwrap_or(0)
                ),
                "steer" => format!(
                    "steer {} to {} step {}",
                    r["body"].as_str().unwrap_or(""),
                    r["goal"].as_str().unwrap_or(""),
                    r["step"].as_i64().unwrap_or(0)
                ),
                _ => String::new(),
            };
            out.push(format!(
                "when {check} {action} every {}",
                r["every"].as_i64().unwrap_or(DEFAULT_EVERY_MS)
            ));
        }
    }
    format!("react {seconds}s {}", out.join("; "))
}

pub fn places(a: &Map<String, Value>) -> Vec<(i64, i64)> {
    let mut out = Vec::new();
    if let Some(rules) = a.get("rules").and_then(Value::as_array) {
        for r in rules {
            if let Some(b) = r.get("box").and_then(Value::as_array)
                && b.len() == 4
            {
                let (x, y, w, h) = (
                    b[0].as_i64().unwrap_or(0),
                    b[1].as_i64().unwrap_or(0),
                    b[2].as_i64().unwrap_or(0),
                    b[3].as_i64().unwrap_or(0),
                );
                out.push((x, y));
                out.push((x + w - 1, y + h - 1));
            }
            if let Some(at) = r.get("at").and_then(Value::as_array)
                && at.len() == 2
            {
                out.push((at[0].as_i64().unwrap_or(0), at[1].as_i64().unwrap_or(0)));
            }
        }
    }
    out
}

pub fn to_frame(
    a: &Map<String, Value>,
    to_x: impl Fn(i64) -> i64,
    to_y: impl Fn(i64) -> i64,
    len_x: impl Fn(i64) -> i64,
    len_y: impl Fn(i64) -> i64,
) -> Map<String, Value> {
    let mut rules = Vec::new();
    if let Some(arr) = a.get("rules").and_then(Value::as_array) {
        for rv in arr {
            let Some(orig) = rv.as_object() else { continue };
            let mut r = orig.clone();
            if let Some(b) = orig.get("box").and_then(Value::as_array)
                && b.len() == 4
            {
                let (x, y, w, h) = (
                    b[0].as_i64().unwrap_or(0),
                    b[1].as_i64().unwrap_or(0),
                    b[2].as_i64().unwrap_or(0),
                    b[3].as_i64().unwrap_or(0),
                );
                r.insert(
                    "box".into(),
                    json!([to_x(x), to_y(y), MIN_BOX.max(len_x(w)), MIN_BOX.max(len_y(h))]),
                );
            }
            if let Some(line) = orig.get("line").and_then(Value::as_i64) {
                r.insert("line".into(), json!(to_y(line)));
            }
            if let Some(at) = orig.get("at").and_then(Value::as_array)
                && at.len() == 2
            {
                r.insert(
                    "at".into(),
                    json!([to_x(at[0].as_i64().unwrap_or(0)), to_y(at[1].as_i64().unwrap_or(0))]),
                );
            }
            if let Some(step) = orig.get("step").and_then(Value::as_i64) {
                r.insert("step".into(), json!(4.max(len_x(step))));
            }
            rules.push(Value::Object(r));
        }
    }
    let mut out = Map::new();
    out.insert("seconds".into(), a["seconds"].clone());
    out.insert("rules".into(), Value::Array(rules));
    out
}

pub fn summary(a: &Map<String, Value>) -> String {
    let mut does = Vec::new();
    if let Some(rules) = a.get("rules").and_then(Value::as_array) {
        for r in rules {
            let d = r["do"].as_str().unwrap_or("");
            let what = match d {
                "press" => Some("press"),
                "hold" => Some("hold"),
                "click" | "click_it" => Some("click"),
                "steer" => Some("steer with"),
                _ => None,
            };
            if let Some(w) = what {
                let words = if let Some(k) = r.get("key").and_then(Value::as_str) {
                    format!("{w} {k}")
                } else if d == "steer" {
                    "steer with the arrows".into()
                } else {
                    "click".into()
                };
                if !does.contains(&words) {
                    does.push(words);
                }
            }
        }
    }
    let top: Vec<&str> = does.iter().take(4).map(String::as_str).collect();
    format!(
        "play by itself for {} s ({})",
        a["seconds"].as_i64().unwrap_or(0),
        top.join(", ")
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parity_with_reflex_fixture() {
        let raw = include_str!("../../../../tests/fixtures/reflex/samples.json");
        let data: Value = serde_json::from_str(raw).unwrap();
        for item in data["ok"].as_array().unwrap() {
            let line = item["line"].as_str().unwrap();
            let rest = line.strip_prefix("react ").unwrap();
            let parsed = parse(rest).unwrap_or_else(|e| panic!("{line}: {e}"));
            assert_eq!(format_line(&parsed), item["canonical"].as_str().unwrap(), "{line}");
        }
        for bad in data["bad"].as_array().unwrap() {
            let line = bad.as_str().unwrap();
            let rest = line.strip_prefix("react ").unwrap();
            assert!(parse(rest).is_err(), "should fail: {line}");
        }
    }
}
