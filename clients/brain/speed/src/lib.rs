//! Unified speed, concurrency, micro-plan, and lockdown core for Colleo's Rust brain.
//!
//! Replaces the previously un-wired Python split (`settle.py`, `arbiter.py`,
//! `plan_engine.py`, `lockdown.py`) so `Session`, `Brain`, and `MCP` share one engine.

pub mod arbiter;
pub mod lockdown;
pub mod plan_engine;
pub mod settle;

pub use arbiter::{Priority, ProcessIdentity, SurfaceArbiter, SurfaceError, SurfaceState};
pub use lockdown::{LockdownBridge, LockdownManager, LockdownOutcome, SavedForegroundState};
pub use plan_engine::{PlanEngine, PlanResult, PlanValidationError, validate_plan};
pub use settle::{
    AdaptiveSettleDetector, FastPathMatcher, SafetyCheckResult, SettleOutcome, compute_ax_delta,
    speculative_safety_check,
};
