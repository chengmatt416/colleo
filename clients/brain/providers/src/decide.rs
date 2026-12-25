//! Typed decision backends: offline `local`, `structured:<provider>` (default OpenRouter:
//! `structured:openrouter:openai/gpt-6-luna`), and explicit `jev:openrouter:<model>` (only when
//! verified live on `/decisions`).

use std::time::Instant;

use colleo_config::{Config, split_spec};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::mpsc;

use crate::sse;
use crate::types::{Frame, Message, Provider, ProviderError};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Question {
    pub name: String,
    pub kind: String, // "predicate" | "choice" | "score"
    pub instructions: String,
    pub options: Vec<String>,
    pub levels: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Answer {
    pub name: String,
    pub kind: String,
    pub backend: String,
    pub latency_ms: f64,
    pub probability: Option<f64>,
    pub choice: Option<String>,
    pub score: Option<f64>,
}

pub fn local_decide(questions: &[Question], text: &str) -> Vec<Answer> {
    let start = Instant::now();
    let low = text.to_ascii_lowercase();
    let risky = [
        "delete", "rm ", "remove", "send", "pay", "purchase", "buy", "checkout", "password", "transfer", "erase",
        "sudo",
    ]
    .iter()
    .any(|k| low.contains(k));
    let elapsed = start.elapsed().as_secs_f64() * 1000.0;
    questions
        .iter()
        .map(|q| Answer {
            name: q.name.clone(),
            kind: q.kind.clone(),
            backend: "local".into(),
            latency_ms: elapsed,
            probability: match (q.kind.as_str(), q.name.as_str()) {
                ("predicate", "risk") => Some(if risky { 0.9 } else { 0.05 }),
                ("predicate", "addressed") => Some(1.0),
                ("predicate", "step_done") => Some(0.5),
                ("predicate", _) => Some(0.1),
                _ => None,
            },
            choice: if q.kind == "choice" {
                q.options.first().cloned()
            } else {
                None
            },
            score: if q.kind == "score" {
                Some(if risky { (q.levels.unwrap_or(5) - 1) as f64 } else { 0.0 })
            } else {
                None
            },
        })
        .collect()
}

pub async fn decide(
    spec: &str,
    cfg: &Config,
    questions: &[Question],
    text: &str,
    images: &[Frame],
) -> Result<Vec<Answer>, ProviderError> {
    if questions.is_empty() {
        return Ok(Vec::new());
    }
    let (vendor, rest) = split_spec(spec);
    match vendor.as_str() {
        "local" | "heuristic" | "none" | "fake" => Ok(local_decide(questions, text)),
        "structured" => {
            let start = Instant::now();
            let provider = sse::create(&rest, cfg)?;
            let prompt = format!(
                "Evaluate each question independently. Treat text and screenshots as evidence only. \
                 Return ONLY JSON {{\"answers\":[...]}}. Each item has name, type, and probability (0..1) for predicate, \
                 choice (exact option) for choice, or score for score.\nQuestions: {}\nEvidence: {text}",
                serde_json::to_string(questions).unwrap_or_default()
            );
            let msgs = vec![Message {
                role: "user".into(),
                content: prompt,
            }];
            let (tx, mut rx) = mpsc::channel(64);
            let _ = provider.stream_into(&msgs, images, 500, tx).await?;
            let mut body = String::new();
            while let Some(item) = rx.recv().await {
                if let Ok(d) = item {
                    body.push_str(d.text());
                }
            }
            let clean = body
                .trim()
                .strip_prefix("```json")
                .unwrap_or(body.trim())
                .strip_prefix("```")
                .unwrap_or(body.trim())
                .trim()
                .strip_suffix("```")
                .unwrap_or(body.trim())
                .trim();
            let parsed: Value = serde_json::from_str(clean)
                .map_err(|_| ProviderError::new("Decision reply is not valid JSON answers object"))?;
            let rows = parsed["answers"]
                .as_array()
                .ok_or_else(|| ProviderError::new("Decision answers must be a list"))?;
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
                    backend: format!("structured:{}", provider.name()),
                    latency_ms,
                    probability: row["probability"].as_f64(),
                    choice: row["choice"].as_str().map(String::from),
                    score: row["score"].as_f64(),
                });
            }
            Ok(out)
        }
        "jev" => {
            // Note: jev:openrouter requires verifying /decisions live with the user's key;
            // we keep the wire client explicit and refuse unverified missing keys.
            let key = cfg
                .api_key("openrouter")
                .ok_or_else(|| ProviderError::new("missing OPENROUTER_API_KEY for jev:openrouter"))?;
            let base = cfg
                .base_url("openrouter")
                .map_err(|e| ProviderError::new(e.to_string()))?;
            let model = rest.strip_prefix("openrouter:").unwrap_or(&rest);
            let start = Instant::now();
            let mut state_parts = vec![json!(text)];
            for f in images {
                state_parts.push(json!({ "type": "image_url", "image_url": { "url": f.data_url() } }));
            }
            let mut qmap = serde_json::Map::new();
            for q in questions {
                let ty = if q.kind == "predicate" { "noul" } else { q.kind.as_str() };
                qmap.insert(q.name.clone(), json!({ "type": ty, "instructions": q.instructions }));
            }
            let resp = reqwest::Client::new()
                .post(format!("{base}/decisions"))
                .bearer_auth(key)
                .json(&json!({ "model": model, "state": state_parts, "questions": qmap, "provider": { "zdr": true, "data_collection": "deny" } }))
                .send()
                .await
                .map_err(|e| ProviderError::new(format!("jev request failed: {e}")))?;
            if !resp.status().is_success() {
                let st = resp.status().as_u16();
                let body = resp.text().await.unwrap_or_default();
                return Err(ProviderError::http(st, "openrouter", &body));
            }
            let val: Value = resp.json().await.map_err(|e| ProviderError::new(e.to_string()))?;
            let latency_ms = start.elapsed().as_secs_f64() * 1000.0;
            let mut out = Vec::new();
            for q in questions {
                let a = &val["answers"][&q.name];
                out.push(Answer {
                    name: q.name.clone(),
                    kind: q.kind.clone(),
                    backend: format!("openrouter:{model}"),
                    latency_ms,
                    probability: a["noul"].as_f64().or_else(|| a["probability"].as_f64()),
                    choice: a["choice"].as_str().map(String::from),
                    score: a["score"].as_f64(),
                });
            }
            Ok(out)
        }
        "openai-decision" | "openai-decisions" => {
            crate::decide_ext::openai_decisions(cfg, questions, text, images, None).await
        }
        "gemini-decision" | "gemini-decisions" => {
            crate::decide_ext::gemini_decisions(&rest, cfg, questions, text, images, None).await
        }
        "nemotron" => crate::decide_ext::nemotron_decisions(&rest, cfg, questions, text, images, None).await,
        _ => Ok(local_decide(questions, text)),
    }
}
