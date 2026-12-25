//! Streaming SSE adapters for OpenRouter, OpenAI-compatible (Ollama/LM Studio/vLLM/DeepSeek/Vercel/etc.),
//! Anthropic Messages API, Google Gemini `streamGenerateContent`, and offline FakeProvider.

use std::sync::Arc;
use std::time::Duration;

use colleo_config::{Config, split_spec};
use futures_util::StreamExt;
use reqwest::Client;
use serde_json::{Value, json};
use url::Url;

use crate::types::{Delta, Frame, Message, Provider, ProviderError, StreamSender, StreamTiming};

pub const REASONING_HEADROOM: u32 = 2048;
pub const ANTHROPIC_API_VERSION: &str = "2023-06-01";

fn host_of(base_url: &str) -> String {
    Url::parse(base_url)
        .ok()
        .and_then(|u| u.host_str().map(String::from))
        .unwrap_or_else(|| "provider".into())
}

fn build_client(base_url: &str) -> Result<Client, ProviderError> {
    let mut b = Client::builder().connect_timeout(Duration::from_secs(15));
    if Url::parse(base_url)
        .ok()
        .is_some_and(|u| colleo_config::is_loopback(u.host_str()))
    {
        b = b.no_proxy();
    }
    b.build().map_err(|e| ProviderError::new(e.to_string()))
}

/// Extract `data:` JSON lines from an SSE byte stream.
async fn read_sse_events(
    resp: reqwest::Response,
    timing: &mut StreamTiming,
    mut on_event: impl FnMut(&Value, &mut StreamTiming) -> Result<bool, ProviderError>,
) -> Result<(), ProviderError> {
    let mut buf = String::new();
    let mut stream = resp.bytes_stream();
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
            if data.is_empty() || data == "[DONE]" {
                if data == "[DONE]" {
                    timing.mark_done();
                    return Ok(());
                }
                continue;
            }
            let val: Value = match serde_json::from_str(data) {
                Ok(v) => v,
                Err(_) => continue,
            };
            if on_event(&val, timing)? {
                timing.mark_done();
                return Ok(());
            }
        }
    }
    timing.mark_done();
    Ok(())
}

pub struct OpenAICompatProvider {
    pub vendor: String,
    pub model: String,
    pub name: String,
    pub base_url: String,
    api_key: Option<String>,
    pub think_off: bool,
    pub reasoning_effort: String,
    session_id: String,
}

impl OpenAICompatProvider {
    fn build_payload(
        &self,
        messages: &[Message],
        images: &[Frame],
        max_tokens: u32,
        reasoning_required: bool,
    ) -> Value {
        let mut out: Vec<Value> = messages
            .iter()
            .map(|m| json!({ "role": m.role, "content": m.content }))
            .collect();
        if !images.is_empty() {
            if out.is_empty() || out.last().unwrap()["role"] != "user" {
                out.push(json!({ "role": "user", "content": "" }));
            }
            let text = out.last().unwrap()["content"].as_str().unwrap_or("").to_string();
            let mut parts: Vec<Value> = images
                .iter()
                .map(|f| json!({ "type": "image_url", "image_url": { "url": f.data_url() } }))
                .collect();
            if !text.is_empty() {
                parts.push(json!({ "type": "text", "text": text }));
            }
            out.last_mut().unwrap()["content"] = Value::Array(parts);
        }
        let mut p = json!({
            "model": self.model,
            "messages": out,
            "stream": true,
            "max_tokens": if reasoning_required { max_tokens + REASONING_HEADROOM } else { max_tokens },
            "temperature": 0.2,
            "stream_options": { "include_usage": true },
        });
        if self.vendor == "openrouter" {
            p["reasoning"] = if reasoning_required {
                json!({ "effort": "low", "exclude": true })
            } else {
                json!({ "enabled": false })
            };
            p["usage"] = json!({ "include": true });
            p["session_id"] = json!(self.session_id);
        } else if self.think_off {
            p["reasoning_effort"] = json!("none");
            p["think"] = json!(false);
        } else if !self.reasoning_effort.trim().is_empty() {
            p["reasoning_effort"] = json!(self.reasoning_effort.trim());
        }
        p
    }
    pub fn new(
        vendor: impl Into<String>,
        model: impl Into<String>,
        api_key: Option<String>,
        base_url: impl Into<String>,
        think_off: bool,
        reasoning_effort: String,
    ) -> Self {
        let vendor = vendor.into();
        let model = model.into();
        let name = format!("{vendor}:{model}");
        let mut sid = [0u8; 16];
        let _ = getrandom::fill(&mut sid);
        Self {
            vendor,
            model,
            name,
            base_url: base_url.into(),
            api_key,
            think_off,
            reasoning_effort,
            session_id: hex::encode(sid),
        }
    }
}

impl Provider for OpenAICompatProvider {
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
        if self.base_url.is_empty() {
            return Err(ProviderError::new(format!("no base URL for {}", self.vendor)));
        }
        if self.vendor == "openrouter" && self.api_key.is_none() {
            return Err(ProviderError::new("no OpenRouter API key (set OPENROUTER_API_KEY)"));
        }
        let client = build_client(&self.base_url)?;
        let url = format!("{}/chat/completions", self.base_url);
        let host = host_of(&self.base_url);
        let mut reasoning_req = false;

        loop {
            let mut timing = StreamTiming::default();
            let payload = self.build_payload(messages, images, max_tokens, reasoning_req);
            let mut req = client.post(&url).json(&payload);
            if let Some(ref k) = self.api_key {
                req = req.bearer_auth(k);
            }
            if self.vendor == "openrouter" {
                req = req.header("x-title", "Colleo");
            }
            let resp = req
                .send()
                .await
                .map_err(|e| ProviderError::new(format!("{} request failed: {e}", self.vendor)))?;
            timing.mark_headers();
            let status = resp.status().as_u16();
            if !resp.status().is_success() {
                let body = resp.text().await.unwrap_or_default();
                let err = ProviderError::http(status, &host, &body);
                if self.vendor == "openrouter" && !reasoning_req && err.reasoning_mandatory() {
                    reasoning_req = true;
                    continue;
                }
                return Err(err);
            }
            let tx_c = tx.clone();
            let mut t_ref = timing.clone();
            read_sse_events(resp, &mut t_ref, |ev, timing| {
                if let Some(err) = ev.get("error") {
                    let msg = err.get("message").and_then(Value::as_str).unwrap_or("error");
                    return Err(ProviderError::new(format!("{} error: {msg}", self.vendor)));
                }
                if let Some(choices) = ev.get("choices").and_then(Value::as_array) {
                    for c in choices {
                        if let Some(txt) = c["delta"]["content"].as_str()
                            && !txt.is_empty()
                        {
                            timing.mark_token();
                            let _ = tx_c.try_send(Ok(Delta::Plain(txt.to_string())));
                        }
                        if c["finish_reason"].as_str() == Some("length") {
                            timing.truncated = true;
                        }
                    }
                }
                if let Some(usage) = ev.get("usage") {
                    timing.input_tokens = usage["prompt_tokens"].as_u64();
                    timing.output_tokens = usage["completion_tokens"].as_u64();
                    timing.cached_tokens = usage["prompt_tokens_details"]["cached_tokens"].as_u64();
                    timing.cost_usd = usage["cost"].as_f64();
                }
                Ok(false)
            })
            .await?;
            return Ok(t_ref);
        }
    }
}

pub struct AnthropicProvider {
    pub model: String,
    pub name: String,
    pub base_url: String,
    api_key: Option<String>,
}

impl Provider for AnthropicProvider {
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
            .as_deref()
            .ok_or_else(|| ProviderError::new("no Anthropic API key (set ANTHROPIC_API_KEY)"))?;
        let mut timing = StreamTiming::default();
        let system = messages
            .iter()
            .filter(|m| m.role == "system")
            .map(|m| m.content.as_str())
            .collect::<Vec<_>>()
            .join("\n\n");
        let mut convo: Vec<Value> = messages
            .iter()
            .filter(|m| m.role != "system")
            .map(|m| json!({ "role": m.role, "content": [{ "type": "text", "text": m.content }] }))
            .collect();
        if !images.is_empty() {
            if convo.is_empty() || convo.last().unwrap()["role"] != "user" {
                convo.push(json!({ "role": "user", "content": [] }));
            }
            let mut blocks: Vec<Value> = images
                .iter()
                .map(|f| json!({ "type": "image", "source": { "type": "base64", "media_type": f.mime, "data": f.b64() } }))
                .collect();
            if let Some(existing) = convo.last().unwrap()["content"].as_array() {
                blocks.extend(existing.iter().cloned());
            }
            convo.last_mut().unwrap()["content"] = Value::Array(blocks);
        }
        let mut payload = json!({ "model": self.model, "max_tokens": max_tokens, "messages": convo, "stream": true });
        if !system.is_empty() {
            payload["system"] = json!(system);
        }
        let client = build_client(&self.base_url)?;
        let resp = client
            .post(format!("{}/messages", self.base_url))
            .header("x-api-key", key)
            .header("anthropic-version", ANTHROPIC_API_VERSION)
            .json(&payload)
            .send()
            .await
            .map_err(|e| ProviderError::new(format!("Anthropic request failed: {e}")))?;
        timing.mark_headers();
        if !resp.status().is_success() {
            let status = resp.status().as_u16();
            let body = resp.text().await.unwrap_or_default();
            return Err(ProviderError::http(status, &host_of(&self.base_url), &body));
        }
        let tx_c = tx.clone();
        read_sse_events(resp, &mut timing, |ev, timing| {
            match ev["type"].as_str() {
                Some("content_block_delta") => {
                    if ev["delta"]["type"].as_str() == Some("text_delta")
                        && let Some(t) = ev["delta"]["text"].as_str()
                        && !t.is_empty()
                    {
                        timing.mark_token();
                        let _ = tx_c.try_send(Ok(Delta::Plain(t.to_string())));
                    }
                }
                Some("message_start") => {
                    timing.input_tokens = ev["message"]["usage"]["input_tokens"].as_u64();
                }
                Some("message_delta") => {
                    timing.output_tokens = ev["usage"]["output_tokens"].as_u64();
                    if ev["delta"]["stop_reason"].as_str() == Some("max_tokens") {
                        timing.truncated = true;
                    }
                }
                Some("error") => {
                    let kind = ev["error"]["type"].as_str().unwrap_or("unknown");
                    return Err(ProviderError::new(format!("Anthropic error: {kind}")));
                }
                Some("message_stop") => return Ok(true),
                _ => {}
            }
            Ok(false)
        })
        .await?;
        Ok(timing)
    }
}

pub struct GeminiProvider {
    pub model: String,
    pub name: String,
    pub base_url: String,
    api_key: Option<String>,
}

impl Provider for GeminiProvider {
    fn name(&self) -> &str {
        &self.name
    }

    fn coordinate_space(&self) -> &'static str {
        "norm1000"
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
            .as_deref()
            .ok_or_else(|| ProviderError::new("no Gemini API key (set GEMINI_API_KEY)"))?;
        let mut timing = StreamTiming::default();
        let system = messages
            .iter()
            .filter(|m| m.role == "system")
            .map(|m| m.content.as_str())
            .collect::<Vec<_>>()
            .join("\n\n");
        let mut contents: Vec<Value> = messages
            .iter()
            .filter(|m| m.role != "system")
            .map(|m| {
                let role = if m.role == "assistant" { "model" } else { "user" };
                json!({ "role": role, "parts": [{ "text": m.content }] })
            })
            .collect();
        if !images.is_empty() {
            if contents.is_empty() || contents.last().unwrap()["role"] != "user" {
                contents.push(json!({ "role": "user", "parts": [] }));
            }
            let mut parts: Vec<Value> = images
                .iter()
                .map(|f| json!({ "inline_data": { "mime_type": f.mime, "data": f.b64() } }))
                .collect();
            if let Some(existing) = contents.last().unwrap()["parts"].as_array() {
                parts.extend(existing.iter().cloned());
            }
            contents.last_mut().unwrap()["parts"] = Value::Array(parts);
        }
        let mut payload = json!({
            "contents": contents,
            "generationConfig": { "maxOutputTokens": max_tokens + REASONING_HEADROOM, "temperature": 0.2 }
        });
        if !system.is_empty() {
            payload["systemInstruction"] = json!({ "parts": [{ "text": system }] });
        }
        let url = format!("{}/models/{}:streamGenerateContent?alt=sse", self.base_url, self.model);
        let client = build_client(&self.base_url)?;
        let resp = client
            .post(url)
            .header("x-goog-api-key", key)
            .json(&payload)
            .send()
            .await
            .map_err(|e| ProviderError::new(format!("Gemini request failed: {e}")))?;
        timing.mark_headers();
        if !resp.status().is_success() {
            let status = resp.status().as_u16();
            let body = resp.text().await.unwrap_or_default();
            return Err(ProviderError::http(status, &host_of(&self.base_url), &body));
        }
        let tx_c = tx.clone();
        read_sse_events(resp, &mut timing, |ev, timing| {
            if let Some(err) = ev.get("error") {
                return Err(ProviderError::new(format!(
                    "Gemini error: {}",
                    err["status"].as_str().unwrap_or("unknown")
                )));
            }
            for cand in ev["candidates"].as_array().into_iter().flatten() {
                for part in cand["content"]["parts"].as_array().into_iter().flatten() {
                    if let Some(t) = part["text"].as_str()
                        && !t.is_empty()
                        && part["thought"].as_bool() != Some(true)
                    {
                        timing.mark_token();
                        let _ = tx_c.try_send(Ok(Delta::Plain(t.to_string())));
                    }
                }
                if cand["finishReason"].as_str() == Some("MAX_TOKENS") {
                    timing.truncated = true;
                }
            }
            if let Some(u) = ev.get("usageMetadata") {
                timing.input_tokens = u["promptTokenCount"].as_u64();
                timing.output_tokens = u["candidatesTokenCount"].as_u64();
            }
            Ok(false)
        })
        .await?;
        Ok(timing)
    }
}

/// Offline scripted provider for tests, demos, and `bench-speed`.
pub struct FakeProvider {
    pub name: String,
    pub script: Arc<std::sync::Mutex<Vec<String>>>,
    pub ttft_ms: u64,
}

impl FakeProvider {
    pub fn demo() -> Self {
        Self {
            name: "fake:demo".into(),
            script: Arc::new(std::sync::Mutex::new(vec![
                "say \"Demo dry run: no API key or network used.\"\ndone \"demo complete\"\n".into(),
            ])),
            ttft_ms: 0,
        }
    }

    pub fn scripted(turns: Vec<String>, ttft_ms: u64) -> Self {
        Self {
            name: "fake:scripted".into(),
            script: Arc::new(std::sync::Mutex::new(turns)),
            ttft_ms,
        }
    }
}

impl Provider for FakeProvider {
    fn name(&self) -> &str {
        &self.name
    }

    async fn stream_into(
        &self,
        _messages: &[Message],
        _images: &[Frame],
        _max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError> {
        let mut timing = StreamTiming::default();
        if self.ttft_ms > 0 {
            tokio::time::sleep(Duration::from_millis(self.ttft_ms)).await;
        }
        let text = {
            let mut q = self.script.lock().unwrap_or_else(|e| e.into_inner());
            if q.is_empty() {
                "done \"script finished\"\n".into()
            } else {
                q.remove(0)
            }
        };
        timing.mark_headers();
        timing.mark_token();
        for line in text.split_inclusive('\n') {
            let _ = tx.try_send(Ok(Delta::Plain(line.to_string())));
        }
        timing.mark_done();
        Ok(timing)
    }
}

pub enum AnyProvider {
    OpenAICompat(OpenAICompatProvider),
    OpenAIResponses(crate::openai_responses::OpenAIResponsesProvider),
    Anthropic(AnthropicProvider),
    Gemini(GeminiProvider),
    ClaudePlan(crate::cli_agents::ClaudePlanProvider),
    CodexPlan(crate::cli_agents::CodexPlanProvider),
    Fake(FakeProvider),
}

impl Provider for AnyProvider {
    fn name(&self) -> &str {
        match self {
            Self::OpenAICompat(p) => p.name(),
            Self::OpenAIResponses(p) => p.name(),
            Self::Anthropic(p) => p.name(),
            Self::Gemini(p) => p.name(),
            Self::ClaudePlan(p) => p.name(),
            Self::CodexPlan(p) => p.name(),
            Self::Fake(p) => p.name(),
        }
    }

    fn coordinate_space(&self) -> &'static str {
        match self {
            Self::Gemini(p) => p.coordinate_space(),
            _ => "pixels",
        }
    }

    async fn stream_into(
        &self,
        messages: &[Message],
        images: &[Frame],
        max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError> {
        match self {
            Self::OpenAICompat(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::OpenAIResponses(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::Anthropic(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::Gemini(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::ClaudePlan(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::CodexPlan(p) => p.stream_into(messages, images, max_tokens, tx).await,
            Self::Fake(p) => p.stream_into(messages, images, max_tokens, tx).await,
        }
    }
}

pub fn create(spec: &str, cfg: &Config) -> Result<AnyProvider, ProviderError> {
    let (vendor, model) = split_spec(spec);
    match vendor.as_str() {
        "fake" => Ok(AnyProvider::Fake(FakeProvider::demo())),
        "claude-plan" => Ok(AnyProvider::ClaudePlan(crate::cli_agents::ClaudePlanProvider::new(
            model,
        ))),
        "chatgpt" | "codex" => Ok(AnyProvider::CodexPlan(crate::cli_agents::CodexPlanProvider::new(model))),
        "openai-responses" => Ok(AnyProvider::OpenAIResponses(
            crate::openai_responses::OpenAIResponsesProvider::new(
                model,
                cfg.api_key("openai"),
                cfg.base_url("openai").map_err(|e| ProviderError::new(e.to_string()))?,
            ),
        )),
        "anthropic" => Ok(AnyProvider::Anthropic(AnthropicProvider {
            name: format!("anthropic:{model}"),
            model,
            base_url: cfg
                .base_url("anthropic")
                .map_err(|e| ProviderError::new(e.to_string()))?,
            api_key: cfg.api_key("anthropic"),
        })),
        "gemini" => Ok(AnyProvider::Gemini(GeminiProvider {
            name: format!("gemini:{}", model.strip_prefix("models/").unwrap_or(&model)),
            model: model.strip_prefix("models/").unwrap_or(&model).into(),
            base_url: cfg.base_url("gemini").map_err(|e| ProviderError::new(e.to_string()))?,
            api_key: cfg.api_key("gemini"),
        })),
        v => {
            let base = cfg.base_url(v).map_err(|e| ProviderError::new(e.to_string()))?;
            let think_off = v == "ollama" && !cfg.ollama_think(&model);
            Ok(AnyProvider::OpenAICompat(OpenAICompatProvider::new(
                v,
                model,
                cfg.api_key(v),
                base,
                think_off,
                cfg.reasoning_effort.clone(),
            )))
        }
    }
}
