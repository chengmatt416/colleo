//! Core Live-mode target resolution and AX element delta helpers.
//! Grounded in `src/colleo/live/resolve.py` and `src/colleo/live/agent.py`.

use std::collections::BTreeMap;

use serde_json::{Value, json};

#[derive(Debug, Clone, PartialEq)]
pub struct ResolvedTarget {
    pub x: i64,
    pub y: i64,
    pub source: &'static str, // "ax" | "element_ref" | "grounder"
    pub label: String,
}

/// Match a target description against an accessibility element list (case-insensitive substring).
pub fn resolve_from_elements(query: &str, elements: &[Value]) -> Option<ResolvedTarget> {
    let needle = query.trim().to_ascii_lowercase();
    if needle.is_empty() {
        return None;
    }
    let mut best: Option<(usize, ResolvedTarget)> = None;
    for el in elements {
        if el.get("enabled").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let title = el.get("title").and_then(Value::as_str).unwrap_or("");
        let label = el.get("label").and_then(Value::as_str).unwrap_or("");
        let hay = format!("{title} {label}").to_ascii_lowercase();
        let score = if title.eq_ignore_ascii_case(&needle) || label.eq_ignore_ascii_case(&needle) {
            3
        } else if hay.contains(&needle) {
            1
        } else {
            0
        };
        if score == 0 {
            continue;
        }
        let x = el.get("x").and_then(Value::as_i64).unwrap_or(0);
        let y = el.get("y").and_then(Value::as_i64).unwrap_or(0);
        let w = el.get("w").and_then(Value::as_i64).unwrap_or(0);
        let h = el.get("h").and_then(Value::as_i64).unwrap_or(0);
        let cand = ResolvedTarget {
            x: x + w / 2,
            y: y + h / 2,
            source: "ax",
            label: if !title.is_empty() { title } else { label }.to_string(),
        };
        if best.as_ref().is_none_or(|(s, _)| score > *s) {
            best = Some((score, cand));
        }
    }
    best.map(|(_, t)| t)
}

/// Compute a compact structured delta between two AX snapshots for prompt efficiency.
pub fn compute_ax_delta(before: &[Value], after: &[Value]) -> Value {
    let key_of = |v: &Value| -> String {
        format!(
            "{}:{}@{}",
            v.get("role").and_then(Value::as_str).unwrap_or(""),
            v.get("title").and_then(Value::as_str).unwrap_or(""),
            v.get("id").and_then(Value::as_str).unwrap_or("")
        )
    };
    let prev: BTreeMap<String, &Value> = before.iter().map(|v| (key_of(v), v)).collect();
    let next: BTreeMap<String, &Value> = after.iter().map(|v| (key_of(v), v)).collect();
    let added: Vec<String> = next.keys().filter(|k| !prev.contains_key(*k)).cloned().collect();
    let removed: Vec<String> = prev.keys().filter(|k| !next.contains_key(*k)).cloned().collect();
    let mut changed = Vec::new();
    for (k, nv) in &next {
        if let Some(pv) = prev.get(k)
            && pv.get("value") != nv.get("value")
        {
            changed.push(json!({ "element": k, "before": pv.get("value"), "after": nv.get("value") }));
        }
    }
    json!({
        "added": added,
        "removed": removed,
        "changed": changed,
        "unchanged": added.is_empty() && removed.is_empty() && changed.is_empty(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_exact_element_and_computes_ax_delta() {
        let before = vec![
            json!({"id": "1", "role": "AXButton", "title": "Save", "x": 100, "y": 200, "w": 80, "h": 30}),
            json!({"id": "2", "role": "AXTextField", "title": "Name", "value": "old"}),
        ];
        let after = vec![
            json!({"id": "1", "role": "AXButton", "title": "Save", "x": 100, "y": 200, "w": 80, "h": 30}),
            json!({"id": "2", "role": "AXTextField", "title": "Name", "value": "new"}),
            json!({"id": "3", "role": "AXStaticText", "title": "Saved"}),
        ];
        let target = resolve_from_elements("save", &before).unwrap();
        assert_eq!((target.x, target.y), (140, 215));
        let delta = compute_ax_delta(&before, &after);
        assert_eq!(delta["unchanged"], false);
        assert_eq!(delta["added"].as_array().unwrap().len(), 1);
        assert_eq!(delta["changed"].as_array().unwrap().len(), 1);
    }
}
