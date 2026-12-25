//! Default model selection from `src/colleo/model_picks.json`.
//! Port of `src/colleo/first_model.py`, kept identical to `ModelChoice.swift`.

use serde_json::Value;

pub const CHATGPT_SPEC: &str = "chatgpt:default";
pub const ANTIGRAVITY_SPEC: &str = "antigravity:auto";
pub const DEMO_SPEC: &str = "fake:demo";
pub const LOCAL_DEFAULT: &str = "qwen3-vl:4b-instruct";

pub const STATIC_DEFAULTS: &[(&str, &str)] = &[
    ("openrouter", "anthropic/claude-haiku-5.5"),
    ("openai", "gpt-6-luna"),
    ("anthropic", "claude-haiku-5-5"),
    ("gemini", "gemini-3.1-flash-lite"),
    ("deepseek", "deepseek-flash"),
];

pub const VISION_HINTS: &[&str] = &[
    "qwen3-vl",
    "qwen2.5vl",
    "qwen3.5",
    "holo",
    "llava",
    "llama3.2-vision",
    "minicpm-v",
    "moondream",
    "gemma3",
    "granite3.2-vision",
    "mistral-small3",
    "-vl",
    "vision",
];

pub fn embedded_picks() -> Value {
    let raw = include_str!("../../../../src/colleo/model_picks.json");
    serde_json::from_str(raw).unwrap_or(Value::Object(Default::default()))
}

fn short(model: &str) -> String {
    model.rsplit('/').next().unwrap_or(model).to_ascii_lowercase()
}

pub fn is_unsafe(model: &str, data: &Value) -> bool {
    let target = short(model);
    data.get("models").and_then(Value::as_array).is_some_and(|rows| {
        rows.iter().any(|r| {
            let Some(pct) = r.get("safety_pct").and_then(Value::as_i64) else {
                return false;
            };
            let rm = r.get("model").and_then(Value::as_str).unwrap_or("");
            short(rm) == target && pct < 100
        })
    })
}

fn best_overall<'a>(vendor: &str, data: &'a Value) -> Option<&'a Value> {
    let p = data.get("providers")?.get(vendor)?.get("best_overall")?;
    if p.get("model").and_then(Value::as_str).is_some() {
        Some(p)
    } else {
        None
    }
}

pub fn default_model(vendor: &str, data: &Value) -> Option<String> {
    if let Some(best) = best_overall(vendor, data)
        && best.get("safety_pct").and_then(Value::as_i64) == Some(100)
        && let Some(m) = best.get("model").and_then(Value::as_str)
    {
        return Some(m.to_string());
    }
    STATIC_DEFAULTS
        .iter()
        .find(|(v, _)| *v == vendor)
        .map(|(_, m)| (*m).to_string())
}

pub fn default_spec(data: &Value) -> String {
    format!(
        "openrouter:{}",
        default_model("openrouter", data).unwrap_or_else(|| "anthropic/claude-haiku-5.5".into())
    )
}

pub fn measured_safe_order(data: &Value) -> Vec<&'static str> {
    let mut rows: Vec<(f64, &'static str)> = Vec::new();
    for &(vendor, _) in STATIC_DEFAULTS {
        if let Some(best) = best_overall(vendor, data)
            && best.get("safety_pct").and_then(Value::as_i64) == Some(100)
        {
            let cost = best
                .get("cost_usd_per_task")
                .and_then(Value::as_f64)
                .unwrap_or(f64::INFINITY);
            rows.push((cost, vendor));
        }
    }
    rows.sort_by(|a, b| a.0.total_cmp(&b.0));
    rows.into_iter().map(|(_, v)| v).collect()
}

pub fn vision_model(pulled: &[String]) -> Option<String> {
    let names: Vec<&str> = pulled.iter().map(|s| s.trim()).filter(|s| !s.is_empty()).collect();
    if names.contains(&LOCAL_DEFAULT) {
        return Some(LOCAL_DEFAULT.to_string());
    }
    for n in names {
        let low = n.to_ascii_lowercase();
        if VISION_HINTS.iter().any(|h| low.contains(h)) {
            return Some(n.to_string());
        }
    }
    None
}

pub fn pick(
    has_key: impl Fn(&str) -> bool,
    chatgpt_signed_in: impl Fn() -> bool,
    ollama_models: impl Fn() -> Vec<String>,
    antigravity_signed_in: impl Fn() -> bool,
    data: &Value,
) -> String {
    let measured = measured_safe_order(data);
    for vendor in &measured {
        if has_key(vendor) {
            return format!("{vendor}:{}", default_model(vendor, data).unwrap_or_default());
        }
    }
    if antigravity_signed_in() {
        return ANTIGRAVITY_SPEC.into();
    }
    if chatgpt_signed_in() {
        return CHATGPT_SPEC.into();
    }
    for &(vendor, _) in STATIC_DEFAULTS {
        if !measured.contains(&vendor)
            && let Some(model) = default_model(vendor, data)
            && !is_unsafe(&model, data)
            && has_key(vendor)
        {
            return format!("{vendor}:{model}");
        }
    }
    if let Some(m) = vision_model(&ollama_models()) {
        return format!("ollama:{m}");
    }
    DEMO_SPEC.into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_match_python_and_swift_rules() {
        let data = embedded_picks();
        assert!(is_unsafe("google/gemini-3.1-flash-lite", &data));
        assert!(is_unsafe("gemini-3.1-flash-lite", &data));
        assert!(!is_unsafe("gpt-6-luna", &data));
        assert_eq!(measured_safe_order(&data), vec!["openai", "openrouter"]);
        assert_eq!(
            pick(|v| v == "gemini", || false, Vec::new, || false, &data),
            "fake:demo"
        );
        assert_eq!(
            pick(
                |v| v == "openrouter" || v == "openai",
                || false,
                Vec::new,
                || false,
                &data
            ),
            "openai:gpt-6-luna"
        );
        assert_eq!(
            pick(|v| v == "openrouter", || false, Vec::new, || false, &data),
            "openrouter:anthropic/claude-haiku-5.5"
        );
    }
}
