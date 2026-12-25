//! Adaptive Settle Detector, AX Delta Snapshots, Fast-Path Matcher & Speculative Safety.
//! Port of `src/colleo/settle.py`.

use std::collections::BTreeSet;
use std::future::Future;
use std::time::{Duration, Instant};

use colleo_config::{RuntimeConfig, SecurityPolicyStore};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SettleOutcome {
    pub settled: bool,
    pub elapsed_ms: f64,
    pub reason: String, // "quiet_window" | "max_wait"
    pub change_events: usize,
}

pub struct AdaptiveSettleDetector {
    pub quiet_window: Duration,
    pub max_wait: Duration,
    pub poll_interval: Duration,
    pub frame_diff_threshold: f64,
}

impl AdaptiveSettleDetector {
    pub fn from_config(cfg: &RuntimeConfig) -> Self {
        let t = cfg.section("settle_and_timing");
        Self {
            quiet_window: Duration::from_millis(t["settle_quiet_window_ms"].as_u64().unwrap_or(90)),
            max_wait: Duration::from_millis(t["settle_max_wait_ms"].as_u64().unwrap_or(1500)),
            poll_interval: Duration::from_millis(t["settle_poll_interval_ms"].as_u64().unwrap_or(20)),
            frame_diff_threshold: t["frame_diff_threshold"].as_f64().unwrap_or(0.008),
        }
    }

    pub fn fast_scroll_default() -> Self {
        Self {
            quiet_window: Duration::from_millis(60),
            max_wait: Duration::from_millis(600),
            poll_interval: Duration::from_millis(16),
            frame_diff_threshold: 0.008,
        }
    }

    /// Wait until change token & frame diff remain quiet for `quiet_window`, capped by `max_wait`.
    pub async fn wait_until_settled(&self, mut read_change_token: impl FnMut() -> (u64, f64)) -> SettleOutcome {
        let start = Instant::now();
        let (mut last_token, _last_diff) = read_change_token();
        let mut last_change = start;
        let mut changes = 0usize;

        loop {
            let now = Instant::now();
            let elapsed = now.duration_since(start);
            let (token, diff) = read_change_token();
            if token != last_token || diff >= self.frame_diff_threshold {
                last_token = token;
                last_change = now;
                changes += 1;
            }
            if now.duration_since(last_change) >= self.quiet_window {
                return SettleOutcome {
                    settled: true,
                    elapsed_ms: (elapsed.as_secs_f64() * 100_000.0).round() / 100.0,
                    reason: "quiet_window".into(),
                    change_events: changes,
                };
            }
            if elapsed >= self.max_wait {
                return SettleOutcome {
                    settled: false,
                    elapsed_ms: (elapsed.as_secs_f64() * 100_000.0).round() / 100.0,
                    reason: "max_wait".into(),
                    change_events: changes,
                };
            }
            tokio::time::sleep(self.poll_interval).await;
        }
    }
}

pub fn compute_ax_delta(before: &Map<String, Value>, after: &Map<String, Value>) -> Value {
    let mut keys: BTreeSet<&String> = BTreeSet::new();
    keys.extend(before.keys());
    keys.extend(after.keys());
    let changed: Vec<String> = keys
        .into_iter()
        .filter(|k| before.get(*k) != after.get(*k))
        .cloned()
        .collect();
    json!({
        "changed_fields": changed,
        "before_count": before.len(),
        "after_count": after.len(),
        "changed_roi": after.get("changed_roi").cloned().unwrap_or(Value::Null),
    })
}

pub struct FastPathMatcher {
    enabled: bool,
    compiled: Vec<(String, Regex, String)>,
}

impl FastPathMatcher {
    pub fn from_config(cfg: &RuntimeConfig) -> Self {
        let fp = cfg.section("fast_path_grammar");
        let enabled = fp["enabled"].as_bool().unwrap_or(false);
        let mut compiled = Vec::new();
        if let Some(patterns) = fp["patterns"].as_array() {
            for entry in patterns {
                if let (Some(name), Some(pat), Some(action)) = (
                    entry["name"].as_str(),
                    entry["pattern"].as_str(),
                    entry["action"].as_str(),
                ) && let Ok(re) = Regex::new(&format!("(?i){pat}"))
                {
                    compiled.push((name.to_string(), re, action.to_string()));
                }
            }
        }
        Self { enabled, compiled }
    }

    pub fn match_text(&self, text: &str) -> Option<Value> {
        if !self.enabled {
            return None;
        }
        let cleaned = text.trim();
        for (name, re, action) in &self.compiled {
            if let Some(caps) = re.captures(cleaned) {
                let groups: Vec<Value> = caps
                    .iter()
                    .skip(1)
                    .map(|m| m.map_or(Value::Null, |x| Value::String(x.as_str().to_string())))
                    .collect();
                return Some(json!({ "name": name, "action": action, "groups": groups }));
            }
        }
        None
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct SafetyCheckResult {
    pub outcome: String, // "allow" | "confirm" | "deny"
    pub risk: f64,
    pub reason: String,
    pub fast_path: bool,
}

pub async fn speculative_safety_check<F, Fut>(
    action_text: &str,
    action_class: &str,
    policy_store: &SecurityPolicyStore,
    async_risk_scorer: Option<F>,
) -> Result<SafetyCheckResult, colleo_config::PolicyTamperError>
where
    F: FnOnce(String) -> Fut,
    Fut: Future<Output = f64>,
{
    let policy = policy_store.require_verified()?;
    let rules = &policy["safety_gate_rules"];
    if let Some(patterns) = rules["hard_deny_patterns"].as_array() {
        for p in patterns.iter().filter_map(Value::as_str) {
            if let Ok(re) = Regex::new(&format!("(?i){p}"))
                && re.is_match(action_text)
            {
                return Ok(SafetyCheckResult {
                    outcome: "deny".into(),
                    risk: 1.0,
                    reason: format!("Matched hard-deny rule: {p}"),
                    fast_path: true,
                });
            }
        }
    }
    if rules["always_confirm_classes"]
        .as_array()
        .is_some_and(|a| a.iter().any(|v| v.as_str() == Some(action_class)))
    {
        return Ok(SafetyCheckResult {
            outcome: "confirm".into(),
            risk: 0.95,
            reason: format!("Action class {action_class} requires Boss confirmation."),
            fast_path: true,
        });
    }
    let Some(scorer) = async_risk_scorer else {
        return Ok(SafetyCheckResult {
            outcome: "allow".into(),
            risk: 0.0,
            reason: "Passed deterministic policy checks.".into(),
            fast_path: true,
        });
    };
    let risk = scorer(action_text.to_string()).await;
    let threshold = rules["risk_threshold"].as_f64().unwrap_or(0.6);
    if risk >= threshold {
        Ok(SafetyCheckResult {
            outcome: "confirm".into(),
            risk,
            reason: format!("Risk score {risk:.2} >= threshold {threshold:.2}."),
            fast_path: false,
        })
    } else {
        Ok(SafetyCheckResult {
            outcome: "allow".into(),
            risk,
            reason: format!("Risk score {risk:.2} < threshold {threshold:.2}."),
            fast_path: false,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn adaptive_settle_finishes_promptly_after_quiet_window() {
        let det = AdaptiveSettleDetector {
            quiet_window: Duration::from_millis(40),
            max_wait: Duration::from_millis(500),
            poll_interval: Duration::from_millis(10),
            frame_diff_threshold: 0.01,
        };
        let t0 = Instant::now();
        let mut tok = 0u64;
        let out = det
            .wait_until_settled(|| {
                if t0.elapsed() < Duration::from_millis(20) {
                    tok += 1;
                }
                (tok, 0.0)
            })
            .await;
        assert!(out.settled);
        assert_eq!(out.reason, "quiet_window");
        assert!(out.elapsed_ms < 250.0, "expected prompt settle, got {}", out.elapsed_ms);
    }
}
