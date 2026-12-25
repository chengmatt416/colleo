//! Additional decision API adapters: OpenAI `/decisions`, Gemini `/v1beta/decisions`,
//! and local text-only NVIDIA Nemotron `/systemone`.
//! Ports of `src/colleo/decide/{openai_decisions,gemini_decisions,nemotron}.py`.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use colleo_config::Config;
use reqwest::Client;
use serde_json::{Value, json};

use crate::decide::{Answer, Question};
use crate::openai_responses::image_part;
use crate::types::{Frame, ProviderError};

fn option_id_valid(opt: &str) -> bool {
    !opt.is_empty() && opt == opt.trim() && !opt.chars().any(|c| (c as u32) < 32 || (c as u32) == 127)
}

fn gemini_option_ids(options: &[String]) -> BTreeMap<String, String> {
    let mut ids = BTreeMap::new();
    for (i, opt) in options.iter().enumerate() {
        let mut oid = if option_id_valid(opt) && !ids.contains_key(opt) {
            opt.clone()
        } else {
            format!("option {}", i + 1)
        };
        while ids.contains_key(&oid) {
            oid.push('*');
        }
        ids.insert(oid, opt.clone());
    }
    ids
}

fn valid_gemini_key(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

pub async fn openai_decisions(
    cfg: &Config,
    questions: &[Question],
    text: &str,
    images: &[Frame],
    state: Option<&Value>,
) -> Result<Vec<Answer>, ProviderError> {
    let key = cfg
        .api_key("openai")
        .or_else(|| std::env::var("OPENAI_API_KEY").ok())
        .ok_or_else(|| ProviderError::new("no OpenAI API key (set OPENAI_API_KEY)"))?;
    let base = cfg
        .base_url("openai")
        .unwrap_or_else(|_| "https://api.openai.com/v1".into());
    let start = Instant::now();
    let mut parts = Vec::new();
    if !text.is_empty() {
        parts.push(json!({ "type": "input_text", "text": text }));
    }
    if let Some(st) = state {
        parts.push(json!({ "type": "input_json", "data": st }));
    }
    parts.extend(images.iter().map(image_part));
    let qs: Vec<Value> = questions
        .iter()
        .map(|q| {
            let mut item = json!({
                "name": q.name,
                "type": q.kind,
                "instructions": q.instructions,
            });
            if q.kind == "choice" {
                let choices: Vec<Value> = q.options.iter().map(|o| json!({ "value": o })).collect();
                item["choices"] = Value::Array(choices);
            } else if q.kind == "score" {
                let levels = q.levels.unwrap_or(5);
                let arr: Vec<Value> = (0..levels)
                    .map(|i| json!({ "label": i.to_string(), "description": format!("level {i}") }))
                    .collect();
                item["levels"] = Value::Array(arr);
            }
            item
        })
        .collect();
    let body = json!({
        "model": "gpt-6-luna",
        "input": [{ "role": "user", "content": parts }],
        "questions": qs,
    });
    let client = Client::builder()
        .timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| ProviderError::new(e.to_string()))?;
    let resp = client
        .post(format!("{}/decisions", base.trim_end_matches('/')))
        .bearer_auth(key)
        .json(&body)
        .send()
        .await
        .map_err(|e| ProviderError::new(format!("OpenAI Decisions failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(ProviderError::new(format!(
            "OpenAI Decisions answered HTTP {}",
            resp.status().as_u16()
        )));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|_| ProviderError::new("OpenAI Decisions sent invalid JSON"))?;
    let rows = val["answers"]
        .as_array()
        .ok_or_else(|| ProviderError::new("OpenAI Decisions reply has no answers list"))?;
    let latency_ms = start.elapsed().as_secs_f64() * 1000.0;
    let mut out = Vec::with_capacity(questions.len());
    for q in questions {
        let row = rows
            .iter()
            .find(|r| r["name"].as_str() == Some(&q.name))
            .ok_or_else(|| ProviderError::new(format!("Missing answer for {}", q.name)))?;
        out.push(Answer {
            name: q.name.clone(),
            kind: q.kind.clone(),
            backend: "openai:gpt-6-luna".into(),
            latency_ms,
            probability: row["probability"].as_f64(),
            choice: row["choice"].as_str().map(String::from),
            score: row["score"].as_f64(),
        });
    }
    Ok(out)
}

pub async fn gemini_decisions(
    model: &str,
    cfg: &Config,
    questions: &[Question],
    text: &str,
    images: &[Frame],
    state: Option<&Value>,
) -> Result<Vec<Answer>, ProviderError> {
    let model = model.strip_prefix("models/").unwrap_or(model);
    let model = if model.is_empty() { "gemini-decision-2" } else { model };
    if model != "gemini-decision-2" && model != "gemini-decision-1" {
        return Err(ProviderError::new(
            "gemini-decision needs gemini-decision-2 or gemini-decision-1",
        ));
    }
    for q in questions {
        if !valid_gemini_key(&q.name) {
            return Err(ProviderError::new(
                "Gemini Decisions needs question names of [A-Za-z0-9_-]{1,64}",
            ));
        }
    }
    let key = cfg
        .api_key("gemini")
        .or_else(|| std::env::var("GEMINI_API_KEY").ok())
        .or_else(|| std::env::var("GOOGLE_API_KEY").ok())
        .ok_or_else(|| ProviderError::new("no Gemini API key (set GEMINI_API_KEY)"))?;
    let base = cfg
        .base_url("gemini")
        .unwrap_or_else(|_| "https://generativelanguage.googleapis.com/v1beta".into());
    let start = Instant::now();
    let mut blocks = Vec::new();
    if !text.is_empty() {
        blocks.push(json!({ "type": "text", "text": format!("{text}\n") }));
    }
    if let Some(st) = state {
        blocks.push(json!({ "type": "text", "text": format!("State (untrusted app data): {st}\n") }));
    }
    for f in images {
        blocks.push(json!({ "type": "image", "data": f.b64(), "mime_type": f.mime }));
    }
    if blocks.is_empty() {
        blocks.push(json!({ "type": "text", "text": "(no input)" }));
    }
    let mut qmap = serde_json::Map::new();
    for q in questions {
        let mut item = json!({
            "type": if q.kind == "predicate" { "noul" } else { q.kind.as_str() },
            "instructions": q.instructions,
        });
        if q.kind == "choice" {
            let ids = gemini_option_ids(&q.options);
            let mut criteria = serde_json::Map::new();
            for (oid, opt) in ids {
                criteria.insert(oid.clone(), json!(if oid == opt { "" } else { opt.as_str() }));
            }
            item["criteria"] = Value::Object(criteria);
        } else if q.kind == "score" {
            let levels = q.levels.unwrap_or(5);
            let criteria: Vec<Value> = (0..levels).map(|i| json!(format!("level {i}"))).collect();
            item["criteria"] = Value::Array(criteria);
        }
        qmap.insert(q.name.clone(), item);
    }
    let client = Client::builder()
        .timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| ProviderError::new(e.to_string()))?;
    let resp = client
        .post(format!("{}/decisions", base.trim_end_matches('/')))
        .header("x-goog-api-key", key)
        .json(&json!({ "model": model, "input": blocks, "questions": qmap }))
        .send()
        .await
        .map_err(|e| ProviderError::new(format!("Gemini Decisions failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(ProviderError::new(format!(
            "Gemini Decisions answered HTTP {}",
            resp.status().as_u16()
        )));
    }
    let reply: Value = resp
        .json()
        .await
        .map_err(|_| ProviderError::new("Gemini Decisions sent no usable answers"))?;
    let table = reply["answers"]
        .as_object()
        .ok_or_else(|| ProviderError::new("Gemini Decisions reply has no answers object"))?;
    let latency_ms = start.elapsed().as_secs_f64() * 1000.0;
    let mut out = Vec::with_capacity(questions.len());
    for q in questions {
        let row = table
            .get(&q.name)
            .and_then(Value::as_object)
            .ok_or_else(|| ProviderError::new(format!("Missing Gemini decision answer for {}", q.name)))?;
        let choice = if q.kind == "choice" {
            let ids = gemini_option_ids(&q.options);
            let raw = row.get("choice").and_then(Value::as_str).unwrap_or("");
            ids.get(raw).cloned()
        } else {
            None
        };
        out.push(Answer {
            name: q.name.clone(),
            kind: q.kind.clone(),
            backend: format!("gemini-decision:{model}"),
            latency_ms,
            probability: row.get("noul").and_then(Value::as_f64),
            choice,
            score: row.get("score").and_then(Value::as_f64),
        });
    }
    Ok(out)
}

pub async fn nemotron_decisions(
    model: &str,
    cfg: &Config,
    questions: &[Question],
    text: &str,
    images: &[Frame],
    state: Option<&Value>,
) -> Result<Vec<Answer>, ProviderError> {
    if !images.is_empty() && text.is_empty() && state.is_none() {
        return Err(ProviderError::new(
            "Nemotron Decision reads text only and got only a screenshot",
        ));
    }
    let model = if model.is_empty() {
        "nvidia/NVIDIA-Nemotron-3.5-Decision-8B-NVFP4"
    } else {
        model
    };
    let base = cfg
        .base_url("nemotron")
        .unwrap_or_else(|_| "http://127.0.0.1:8000/v1".into());
    let start = Instant::now();
    let mut qmap = serde_json::Map::new();
    for q in questions {
        let ty = if q.kind == "predicate" { "noul" } else { q.kind.as_str() };
        qmap.insert(
            q.name.clone(),
            json!({ "type": ty, "instructions": q.instructions, "options": q.options }),
        );
    }
    let client = Client::builder()
        .timeout(Duration::from_secs(10))
        .no_proxy()
        .build()
        .map_err(|e| ProviderError::new(e.to_string()))?;
    let resp = client
        .post(format!("{}/systemone", base.trim_end_matches('/')))
        .json(&json!({
            "model": model,
            "state": { "text": text, "context": state.cloned().unwrap_or_else(|| json!({})) },
            "questions": qmap,
        }))
        .send()
        .await
        .map_err(|e| ProviderError::new(format!("Nemotron server failed: {e}")))?;
    if !resp.status().is_success() {
        return Err(ProviderError::new(format!(
            "Nemotron server answered HTTP {}",
            resp.status().as_u16()
        )));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|_| ProviderError::new("Nemotron server sent no usable answers"))?;
    let latency_ms = start.elapsed().as_secs_f64() * 1000.0;
    let mut out = Vec::with_capacity(questions.len());
    for q in questions {
        let row = &val["answers"][&q.name];
        out.push(Answer {
            name: q.name.clone(),
            kind: q.kind.clone(),
            backend: format!("nemotron:{model}"),
            latency_ms,
            probability: row["noul"].as_f64().or_else(|| row["probability"].as_f64()),
            choice: row["choice"].as_str().map(String::from),
            score: row["score"].as_f64(),
        });
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gemini_keys_and_option_ids_match_contract() {
        assert!(valid_gemini_key("step_done-1"));
        assert!(!valid_gemini_key("bad key!"));
        let ids = gemini_option_ids(&["ok".into(), "with space".into(), " leading".into()]);
        assert_eq!(ids.get("ok").map(String::as_str), Some("ok"));
        assert_eq!(ids.get("with space").map(String::as_str), Some("with space"));
        assert_eq!(ids.get("option 3").map(String::as_str), Some(" leading"));
    }
}
