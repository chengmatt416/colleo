//! Two-level work plan data model, validation, and 3-try failure escalation.
//! Port of `src/colleo/workplan.py`.

use serde::{Deserialize, Serialize};

pub const MAX_RETRIES_BEFORE_ASK: u32 = 3;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlanStep {
    pub id: String,
    pub title: String,
    pub done_check: String,
    pub details: Vec<String>,
    pub status: String, // "todo" | "running" | "done" | "failed"
    pub attempts: u32,
    pub model: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WorkPlan {
    pub id: String,
    pub goal: String,
    pub steps: Vec<PlanStep>,
    pub total_failures: u32,
}

impl WorkPlan {
    pub fn new(id: impl Into<String>, goal: impl Into<String>, steps: Vec<PlanStep>) -> Self {
        Self {
            id: id.into(),
            goal: goal.into(),
            steps,
            total_failures: 0,
        }
    }

    pub fn next_step_mut(&mut self) -> Option<&mut PlanStep> {
        self.steps.iter_mut().find(|s| s.status == "todo")
    }

    pub fn mark_done(&mut self, step_id: &str) -> bool {
        if let Some(s) = self.steps.iter_mut().find(|s| s.id == step_id) {
            s.status = "done".into();
            return true;
        }
        false
    }

    /// Record a failed step attempt; returns true when escalation to the user is required (after 3 tries).
    pub fn record_failure(&mut self, step_id: &str, fallback: Option<PlanStep>) -> bool {
        self.total_failures += 1;
        if let Some(idx) = self.steps.iter().position(|s| s.id == step_id) {
            self.steps[idx].attempts += 1;
            self.steps[idx].status = "failed".into();
            if self.steps[idx].attempts >= MAX_RETRIES_BEFORE_ASK {
                return true;
            }
            if let Some(alt) = fallback {
                self.steps.insert(idx + 1, alt);
            }
        }
        self.total_failures >= MAX_RETRIES_BEFORE_ASK
    }

    pub fn is_complete(&self) -> bool {
        !self.steps.is_empty() && self.steps.iter().all(|s| s.status == "done")
    }
}
