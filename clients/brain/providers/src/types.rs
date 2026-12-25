//! Shared provider contract: Frame, Message, Delta, StreamTiming, ProviderError.
//! Port of `src/colleo/providers/base.py`.

use std::time::Instant;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use colleo_gate::redact::redact;
use serde::{Deserialize, Serialize};
use tokio::sync::mpsc;

#[derive(Debug, Clone)]
pub struct Frame {
    pub jpeg: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub mime: String,
    pub t: f64,
    pub meta: serde_json::Value,
}

impl Frame {
    pub fn b64(&self) -> String {
        STANDARD.encode(&self.jpeg)
    }

    pub fn data_url(&self) -> String {
        format!("data:{};base64,{}", self.mime, self.b64())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Message {
    pub role: String,
    pub content: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Delta {
    Plain(String),
    Positioned {
        text: String,
        offset: usize,
        attempt: usize,
    },
}

impl Delta {
    pub fn text(&self) -> &str {
        match self {
            Delta::Plain(s) => s,
            Delta::Positioned { text, .. } => text,
        }
    }
}

#[derive(Debug, Clone)]
pub struct StreamTiming {
    pub request_start: Instant,
    pub headers_at: Option<Instant>,
    pub first_token_at: Option<Instant>,
    pub done_at: Option<Instant>,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
    pub cached_tokens: Option<u64>,
    pub cost_usd: Option<f64>,
    pub truncated: bool,
}

impl Default for StreamTiming {
    fn default() -> Self {
        Self {
            request_start: Instant::now(),
            headers_at: None,
            first_token_at: None,
            done_at: None,
            input_tokens: None,
            output_tokens: None,
            cached_tokens: None,
            cost_usd: None,
            truncated: false,
        }
    }
}

impl StreamTiming {
    pub fn mark_headers(&mut self) {
        if self.headers_at.is_none() {
            self.headers_at = Some(Instant::now());
        }
    }

    pub fn mark_token(&mut self) {
        if self.first_token_at.is_none() {
            self.first_token_at = Some(Instant::now());
        }
    }

    pub fn mark_done(&mut self) {
        self.done_at = Some(Instant::now());
    }
}

#[derive(Debug, Clone)]
pub struct ProviderError {
    pub message: String,
    pub status: Option<u16>,
    pub retry_after_s: Option<f64>,
}

impl ProviderError {
    pub fn new(message: impl AsRef<str>) -> Self {
        Self {
            message: redact(message.as_ref(), &[]),
            status: None,
            retry_after_s: None,
        }
    }

    pub fn http(status: u16, host: &str, body: &str) -> Self {
        let scrubbed = redact(body, &[]);
        let snippet: String = scrubbed.chars().take(240).collect();
        Self {
            message: format!("HTTP {status} from {host}: {snippet}"),
            status: Some(status),
            retry_after_s: None,
        }
    }

    pub fn is_blip(&self) -> bool {
        matches!(self.status, Some(429 | 500 | 502 | 503 | 504))
    }

    pub fn reasoning_mandatory(&self) -> bool {
        self.status == Some(400) && self.message.to_ascii_lowercase().contains("reasoning is mandatory")
    }
}

impl std::fmt::Display for ProviderError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for ProviderError {}

pub type StreamSender = mpsc::Sender<Result<Delta, ProviderError>>;

/// Async streaming model provider contract.
#[allow(async_fn_in_trait)]
pub trait Provider: Send + Sync {
    fn name(&self) -> &str;
    fn coordinate_space(&self) -> &'static str {
        "pixels"
    }
    async fn stream_into(
        &self,
        messages: &[Message],
        images: &[Frame],
        max_tokens: u32,
        tx: StreamSender,
    ) -> Result<StreamTiming, ProviderError>;
}
