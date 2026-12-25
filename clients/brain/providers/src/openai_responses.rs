//! OpenAI Responses API streaming adapter (`POST /responses`).
//! Port of `src/colleo/providers/openai_responses.py`.

use std::time::Duration;

use futures_util::StreamExt;
use reqwest::Client;
use serde_json::{Value, json};
use url::Url;

use crate::types::{Delta, Frame, Message, Provider, ProviderError, StreamSender, StreamTiming};

pub fn image_part(frame: &Frame) -> Value {
    json!({
        "type": "input_image",
        "image_url": frame.data_url()
    })
}

pub fn build_inputs(messages: &[Message], images: &[Frame]) -> Vec<Value> {
    let mut items: Vec<Value> = messages
        .iter()
        .map(|m| json!({ "role": m.role, "content": m.content }))
        .collect();
    if !images.is_empty() {
        if items.is_empty() || items.last().unwrap()["role"] != "user" {
            items.push(json!({ "role": "user", "content": "" }));
        }
        let text = items.last().unwrap()["content"].as_str().unwrap_or("").to_string();
        let mut parts = Vec::new();
        if !text.is_empty() {
            parts.push(json!({ "type": "input_text", "text": text }));
        }
        parts.extend(images.iter().map(image_part));
        items.last_mut().unwrap()["content"] = Value::Array(parts);
    }
    items
}

pub struct OpenAIResponsesProvider {
    pub model: String,
    pub name: String,
    pub base_url: String,
    api_key: Option<String>,
}

impl OpenAIResponsesProvider {
    pub fn new(model: impl Into<String>, api_key: Option<String>, base_url: impl Into<String>) -> Self {
        let model = model.into();
        Self {
            name: format!("openai:{model}"),
            model,
            base_url: base_url.into().trim_end_matches('/').to_string(),
            api_key,
        }
    }
}

impl Provider for OpenAIResponsesProvider {
    fn name(&self) -> &str {
        &self.name
    }

    async fn stream_into(
        &self,
        messages: &[Message],
        images: &[Frame],
        max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError> {
        let key = self
            .api_key
            .clone()
            .or_else(|| std::env::var("OPENAI_API_KEY").ok())
            .ok_or_else(|| ProviderError::new("no OpenAI API key (set OPENAI_API_KEY)"))?;
        let mut timing = StreamTiming::default();
        let host = Url::parse(&self.base_url)
            .ok()
            .and_then(|u| u.host_str().map(String::from))
            .unwrap_or_else(|| "api.openai.com".into());
        let body = json!({
            "model": self.model,
            "input": build_inputs(messages, images),
            "stream": true,
            "store": false,
            "max_output_tokens": max_tokens,
        });
        let client = Client::builder()
            .timeout(Duration::from_secs(60))
            .build()
            .map_err(|e| ProviderError::new(e.to_string()))?;
        let resp = client
            .post(format!("{}/responses", self.base_url))
            .bearer_auth(key)
            .json(&body)
            .send()
            .await
            .map_err(|e| ProviderError::new(format!("OpenAI Responses request failed: {e}")))?;
        timing.mark_headers();
        if !resp.status().is_success() {
            let status = resp.status().as_u16();
            let err_body = resp.text().await.unwrap_or_default();
            return Err(ProviderError::http(status, &host, &err_body));
        }
        let mut buf = String::new();
        let mut stream = resp.bytes_stream();
        let mut saw_event = false;
        while let Some(chunk_res) = stream.next().await {
            let chunk = chunk_res.map_err(|e| ProviderError::new(format!("stream read error: {e}")))?;
            buf.push_str(&String::from_utf8_lossy(&chunk));
            while let Some(nl) = buf.find('\n') {
                let line = buf[..nl].trim_end_matches('\r').to_string();
                buf.drain(..=nl);
                let Some(raw) = line.strip_prefix("data:") else {
                    continue;
                };
                let data = raw.trim();
                if data == "[DONE]" {
                    timing.mark_done();
                    return Ok(timing);
                }
                let ev: Value = serde_json::from_str(data)
                    .map_err(|_| ProviderError::new(format!("{host} sent a reply that is not valid JSON")))?;
                saw_event = true;
                match ev.get("type").and_then(Value::as_str) {
                    Some("response.output_text.delta") => {
                        if let Some(d) = ev.get("delta").and_then(Value::as_str) {
                            timing.mark_token();
                            let _ = tx.try_send(Ok(Delta::Plain(d.to_string())));
                        }
                    }
                    Some("response.completed") => {
                        timing.mark_done();
                        if let Some(u) = ev.get("response").and_then(|r| r.get("usage")) {
                            timing.input_tokens = u.get("input_tokens").and_then(Value::as_u64);
                            timing.output_tokens = u.get("output_tokens").and_then(Value::as_u64);
                        }
                        return Ok(timing);
                    }
                    Some(k @ ("error" | "response.failed" | "response.incomplete" | "response.refusal.done")) => {
                        return Err(ProviderError::new(format!("OpenAI Responses: {k}")));
                    }
                    _ => {}
                }
            }
        }
        if !saw_event {
            return Err(ProviderError::new(format!("{host} sent no stream events")));
        }
        Err(ProviderError::new("Responses stream ended prematurely"))
    }
}
