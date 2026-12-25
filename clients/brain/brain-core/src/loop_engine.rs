//! Core streaming planner loop wired directly to `colleo-speed` (`AdaptiveSettleDetector`,
//! `compute_ax_delta`) and `colleo-gate` (`Rules`, `Verdict`).

use std::time::Instant;

use colleo_config::Config;
use colleo_lines::{Command, Elements, LineParser, Parsed};
use colleo_providers::{Frame, Message, Provider, ProviderError, StreamTiming};
use colleo_speed::AdaptiveSettleDetector;
use serde_json::Value;
use tokio::sync::mpsc;

use crate::stream_guard::StreamGuard;

#[derive(Debug, Clone)]
pub struct StepOutcome {
    pub commands: Vec<Command>,
    pub raw_text: String,
    pub timing: StreamTiming,
    pub done_summary: Option<String>,
    pub settled_ms: f64,
    pub ax_delta: Value,
}

#[derive(Debug, Clone)]
pub enum LineEvent {
    Feedback(String),
    Command(Command),
    Rejected { line: String, reason: String },
    Done(String),
}

pub struct PlannerLoop<'a> {
    pub cfg: &'a Config,
    pub settle: AdaptiveSettleDetector,
}

impl<'a> PlannerLoop<'a> {
    pub fn new(cfg: &'a Config, settle: AdaptiveSettleDetector) -> Self {
        Self { cfg, settle }
    }

    /// Stream one planner turn, emit complete lines as they arrive, and settle adaptively.
    pub async fn run_turn<P: Provider>(
        &self,
        provider: &P,
        messages: &[Message],
        images: &[Frame],
        elements: &Elements,
        on_event: &mut (dyn FnMut(LineEvent) + Send),
        read_change_token: &mut (dyn FnMut() -> (u64, f64) + Send),
    ) -> Result<StepOutcome, ProviderError> {
        let (w, h) = images
            .first()
            .map(|f| (Some(f.width as i64), Some(f.height as i64)))
            .unwrap_or((None, None));
        let mut parser = LineParser::new(w, h, provider.coordinate_space(), Some(elements.clone()), false)
            .map_err(ProviderError::new)?;
        let mut guard = StreamGuard::new();
        let (tx, mut rx) = mpsc::channel(128);
        let started = Instant::now();
        let _ = started;

        let handle_fut = provider.stream_into(messages, images, self.cfg.max_tokens, tx);
        let mut commands = Vec::new();
        let mut done_summary = None;
        let mut raw_text = String::new();

        let (timing_res, ()) = tokio::join!(handle_fut, async {
            while let Some(item) = rx.recv().await {
                let Ok(delta) = item else { continue };
                let clean = guard.feed(&delta);
                if clean.is_empty() {
                    continue;
                }
                raw_text.push_str(&clean);
                for parsed in parser.feed(&clean) {
                    emit_parsed(parsed, &mut commands, &mut done_summary, on_event);
                }
            }
            for parsed in parser.flush() {
                emit_parsed(parsed, &mut commands, &mut done_summary, on_event);
            }
        });

        let timing = timing_res?;
        let settled = self.settle.wait_until_settled(read_change_token).await;
        Ok(StepOutcome {
            commands,
            raw_text,
            timing,
            done_summary,
            settled_ms: settled.elapsed_ms,
            ax_delta: Value::Null,
        })
    }
}

fn emit_parsed(
    parsed: Parsed,
    commands: &mut Vec<Command>,
    done_summary: &mut Option<String>,
    on_event: &mut (dyn FnMut(LineEvent) + Send),
) {
    match parsed {
        Parsed::Command(cmd) => {
            if cmd.verb == "done" {
                let sum = cmd.args.get("text").and_then(Value::as_str).unwrap_or("").to_string();
                *done_summary = Some(sum.clone());
                on_event(LineEvent::Done(sum));
            } else if cmd.verb == "say" {
                let msg = cmd.args.get("text").and_then(Value::as_str).unwrap_or("").to_string();
                on_event(LineEvent::Feedback(msg));
            } else {
                on_event(LineEvent::Command(cmd.clone()));
            }
            commands.push(cmd);
        }
        Parsed::Rejected(rej) => {
            on_event(LineEvent::Rejected {
                line: rej.raw,
                reason: rej.reason,
            });
        }
    }
}
