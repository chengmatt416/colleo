//! Restricted local micro-plan validator and tick-driven executor.
//! Port of `src/colleo/plan_engine.py`.

use std::collections::BTreeSet;
use std::time::{Duration, Instant};

use colleo_config::{RuntimeConfig, SecurityPolicyStore};
use serde_json::{Value, json};

use crate::arbiter::{ProcessIdentity, SurfaceArbiter, SurfaceState};

pub const PERMITTED_KINDS: &[&str] = &["stroke_batch", "click_burst", "repeat_loop"];
pub const PERMITTED_LOOP_PRIMITIVES: &[&str] = &["click", "scroll", "press_key", "ax_action"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlanValidationError {
    pub code: String,
    pub message: String,
}

impl PlanValidationError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

impl std::fmt::Display for PlanValidationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for PlanValidationError {}

#[derive(Debug, Clone)]
pub struct PlanResult {
    pub ok: bool,
    pub kind: String,
    pub completed_steps: usize,
    pub abort_reason: Option<String>,
    pub emitted_events: Vec<Value>,
    pub pointer_released: bool,
}

fn contains_disallowed(obj: &Value, disallowed: &BTreeSet<String>) -> Option<String> {
    match obj {
        Value::Object(m) => {
            for (k, v) in m {
                let kl = k.to_ascii_lowercase();
                if disallowed.contains(&kl)
                    || matches!(
                        kl.as_str(),
                        "url" | "navigate_to" | "shell_cmd" | "secret_handle" | "branch" | "if" | "else"
                    )
                {
                    return Some(kl);
                }
                if matches!(
                    kl.as_str(),
                    "kind" | "action" | "primitive" | "verb" | "op" | "step_action"
                ) && let Some(s) = v.as_str()
                {
                    let vl = s.to_ascii_lowercase();
                    if disallowed.contains(&vl) {
                        return Some(vl);
                    }
                }
                if let Some(bad) = contains_disallowed(v, disallowed) {
                    return Some(bad);
                }
            }
            None
        }
        Value::Array(arr) => arr.iter().find_map(|item| contains_disallowed(item, disallowed)),
        _ => None,
    }
}

pub fn validate_plan(
    plan: &Value,
    config: &RuntimeConfig,
    policy_store: &SecurityPolicyStore,
) -> Result<(), PlanValidationError> {
    if !plan.is_object() {
        return Err(PlanValidationError::new("INVALID_PLAN", "Plan must be a JSON object."));
    }
    let policy = policy_store
        .require_verified()
        .map_err(|e| PlanValidationError::new("POLICY_UNVERIFIED", e.to_string()))?;
    let disallowed: BTreeSet<String> = policy["safety_gate_rules"]["disallowed_plan_verbs"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(|s| s.to_ascii_lowercase())
                .collect()
        })
        .unwrap_or_default();
    if let Some(bad) = contains_disallowed(plan, &disallowed) {
        return Err(PlanValidationError::new(
            "PLAN_SCOPE_VIOLATION",
            format!("Disallowed operation {bad:?} in restricted plan."),
        ));
    }
    let kind = plan["kind"].as_str().unwrap_or("");
    if !PERMITTED_KINDS.contains(&kind) {
        return Err(PlanValidationError::new(
            "UNSUPPORTED_PLAN_KIND",
            format!("Plan kind {kind:?} not allowed."),
        ));
    }
    let limits = config.section("plan_limits");
    let max_dur = limits["max_plan_duration_ms"].as_u64().unwrap_or(15_000);
    if let Some(d) = plan.get("max_duration_ms").and_then(Value::as_u64)
        && d > max_dur
    {
        return Err(PlanValidationError::new(
            "PLAN_LIMIT_EXCEEDED",
            format!("max_duration_ms {d} exceeds limit {max_dur}."),
        ));
    }
    match kind {
        "stroke_batch" => {
            let cb = &plan["canvas_bounds"];
            if !cb.is_object() || !["x", "y", "w", "h"].iter().all(|k| cb.get(*k).is_some()) {
                return Err(PlanValidationError::new(
                    "INVALID_BOUNDS",
                    "stroke_batch requires canvas_bounds.",
                ));
            }
            let strokes = plan["strokes"]
                .as_array()
                .filter(|a| !a.is_empty())
                .ok_or_else(|| PlanValidationError::new("INVALID_STROKES", "stroke_batch requires strokes[]."))?;
            let max_strokes = limits["max_strokes_per_plan"].as_u64().unwrap_or(24) as usize;
            let max_pts = limits["max_points_per_stroke"].as_u64().unwrap_or(256) as usize;
            if strokes.len() > max_strokes {
                return Err(PlanValidationError::new("PLAN_LIMIT_EXCEEDED", "Too many strokes."));
            }
            for s in strokes {
                let pts = s["points"]
                    .as_array()
                    .filter(|a| a.len() >= 2)
                    .ok_or_else(|| PlanValidationError::new("INVALID_STROKE", "stroke needs >= 2 points."))?;
                if pts.len() > max_pts {
                    return Err(PlanValidationError::new(
                        "PLAN_LIMIT_EXCEEDED",
                        "Too many points in stroke.",
                    ));
                }
                for p in pts {
                    let Some(arr) = p.as_array().filter(|a| a.len() == 2) else {
                        return Err(PlanValidationError::new("INVALID_POINT", "point must be [x, y]."));
                    };
                    let (x, y) = (arr[0].as_f64().unwrap_or(-1.0), arr[1].as_f64().unwrap_or(-1.0));
                    if !(0.0..=1.0).contains(&x) || !(0.0..=1.0).contains(&y) {
                        return Err(PlanValidationError::new("POINT_OUT_OF_BOUNDS", "point outside [0..1]."));
                    }
                }
            }
        }
        "click_burst" => {
            let targets = plan["targets"]
                .as_array()
                .filter(|a| !a.is_empty())
                .ok_or_else(|| PlanValidationError::new("INVALID_TARGETS", "click_burst requires targets[]."))?;
            let max_clicks = limits["max_clicks_per_burst"].as_u64().unwrap_or(20) as usize;
            if targets.len() > max_clicks {
                return Err(PlanValidationError::new("PLAN_LIMIT_EXCEEDED", "Too many clicks."));
            }
        }
        "repeat_loop" => {
            let prim = plan["step_action"]["primitive"].as_str().unwrap_or("");
            if !PERMITTED_LOOP_PRIMITIVES.contains(&prim) {
                return Err(PlanValidationError::new(
                    "INVALID_STEP_ACTION",
                    "Unsupported loop primitive.",
                ));
            }
            let max_iter = plan["max_iterations"].as_u64().unwrap_or(0);
            let lim_iter = limits["max_loop_iterations"].as_u64().unwrap_or(40);
            if max_iter < 1 || max_iter > lim_iter {
                return Err(PlanValidationError::new(
                    "PLAN_LIMIT_EXCEEDED",
                    "max_iterations out of bounds.",
                ));
            }
            if !plan["progress_assertion"].is_object() {
                return Err(PlanValidationError::new(
                    "MISSING_PROGRESS_ASSERTION",
                    "repeat_loop requires progress_assertion.",
                ));
            }
        }
        _ => {}
    }
    Ok(())
}

pub struct WindowSnapshot {
    pub process_identity: ProcessIdentity,
    pub bounds: (f64, f64, f64, f64),
}

pub struct PlanEngine<'a> {
    pub config: &'a RuntimeConfig,
    pub policy_store: &'a SecurityPolicyStore,
}

impl<'a> PlanEngine<'a> {
    fn drifted(&self, a: (f64, f64, f64, f64), b: (f64, f64, f64, f64)) -> bool {
        let lim = self.config.section("plan_limits")["max_bounds_drift_px"]
            .as_f64()
            .unwrap_or(4.0);
        (a.0 - b.0).abs() > lim || (a.1 - b.1).abs() > lim || (a.2 - b.2).abs() > lim || (a.3 - b.3).abs() > lim
    }

    pub async fn execute(
        &self,
        arbiter: &mut SurfaceArbiter,
        surface_id: &str,
        plan: &Value,
        mut get_state: impl FnMut() -> WindowSnapshot,
        mut emit_event: impl FnMut(Value) -> Value,
        mut is_cancelled: impl FnMut() -> bool,
    ) -> Result<PlanResult, PlanValidationError> {
        validate_plan(plan, self.config, self.policy_store)?;
        if arbiter.validate_lease(surface_id, None).is_err() || !arbiter.can_emit_synthetic_input(surface_id) {
            return Ok(PlanResult {
                ok: false,
                kind: plan["kind"].as_str().unwrap_or("").into(),
                completed_steps: 0,
                abort_reason: Some("INPUT_BLOCKED_BY_DIALOG".into()),
                emitted_events: Vec::new(),
                pointer_released: true,
            });
        }
        let limits = self.config.section("plan_limits");
        let tick = Duration::from_millis(limits["plan_tick_interval_ms"].as_u64().unwrap_or(12));
        let max_dur_ms = plan
            .get("max_duration_ms")
            .and_then(Value::as_u64)
            .unwrap_or(limits["max_plan_duration_ms"].as_u64().unwrap_or(15_000))
            .min(limits["max_plan_duration_ms"].as_u64().unwrap_or(15_000));
        let max_dur = Duration::from_millis(max_dur_ms);
        let max_no_prog = limits["max_no_progress"].as_u64().unwrap_or(3) as usize;
        let initial = get_state();
        let started = Instant::now();

        let _ = arbiter
            .get_surface_mut(surface_id)
            .and_then(|r| r.transition(SurfaceState::PlanExecuting));
        let mut emitted = Vec::new();
        let mut completed = 0usize;
        let mut pointer_down = false;
        let mut abort_reason: Option<String> = None;

        let check = |arb: &SurfaceArbiter,
                     get_s: &mut dyn FnMut() -> WindowSnapshot,
                     cancel: &mut dyn FnMut() -> bool|
         -> Option<String> {
            if cancel() {
                return Some("CANCELLED".into());
            }
            if !arb.can_emit_synthetic_input(surface_id) {
                return Some("PREEMPTED".into());
            }
            if started.elapsed() > max_dur {
                return Some("PLAN_DURATION_EXCEEDED".into());
            }
            let cur = get_s();
            if cur.process_identity != initial.process_identity {
                return Some("PROCESS_IDENTITY_CHANGED".into());
            }
            if self.drifted(initial.bounds, cur.bounds) {
                return Some("WINDOW_BOUNDS_DRIFTED".into());
            }
            None
        };

        let kind = plan["kind"].as_str().unwrap_or("").to_string();
        match kind.as_str() {
            "stroke_batch" => {
                let cb = &plan["canvas_bounds"];
                let (bx, by, bw, bh) = (
                    cb["x"].as_f64().unwrap_or(0.0),
                    cb["y"].as_f64().unwrap_or(0.0),
                    cb["w"].as_f64().unwrap_or(0.0),
                    cb["h"].as_f64().unwrap_or(0.0),
                );
                for stroke in plan["strokes"].as_array().into_iter().flatten() {
                    for (idx, pt) in stroke["points"].as_array().into_iter().flatten().enumerate() {
                        if let Some(why) = check(arbiter, &mut get_state, &mut is_cancelled) {
                            abort_reason = Some(why);
                            break;
                        }
                        let x = bx + pt[0].as_f64().unwrap_or(0.0) * bw;
                        let y = by + pt[1].as_f64().unwrap_or(0.0) * bh;
                        let ev =
                            json!({ "type": if idx == 0 { "pointer_down" } else { "pointer_move" }, "x": x, "y": y });
                        emit_event(ev.clone());
                        emitted.push(ev);
                        if idx == 0 {
                            pointer_down = true;
                        }
                        tokio::time::sleep(tick).await;
                    }
                    if pointer_down {
                        let up = json!({ "type": "pointer_up", "forced_release": abort_reason.is_some() });
                        emit_event(up.clone());
                        emitted.push(up);
                        pointer_down = false;
                    }
                    if abort_reason.is_some() {
                        break;
                    }
                    completed += 1;
                }
            }
            "click_burst" => {
                let delay = Duration::from_millis(
                    plan.get("inter_click_delay_ms")
                        .and_then(Value::as_u64)
                        .unwrap_or(tick.as_millis() as u64),
                );
                for target in plan["targets"].as_array().into_iter().flatten() {
                    if let Some(why) = check(arbiter, &mut get_state, &mut is_cancelled) {
                        abort_reason = Some(why);
                        break;
                    }
                    let ev = json!({ "type": "click", "target": target });
                    let res = emit_event(ev.clone());
                    if res["missing"].as_bool() == Some(true)
                        && plan
                            .get("abort_on_target_missing")
                            .and_then(Value::as_bool)
                            .unwrap_or(true)
                    {
                        abort_reason = Some("TARGET_MISSING".into());
                        break;
                    }
                    emitted.push(ev);
                    completed += 1;
                    if !delay.is_zero() {
                        tokio::time::sleep(delay).await;
                    }
                }
            }
            "repeat_loop" => {
                let max_iter = plan["max_iterations"].as_u64().unwrap_or(1) as usize;
                let prim = plan["step_action"]["primitive"].as_str().unwrap_or("scroll");
                let params = plan["step_action"]["params"].clone();
                let mut no_prog = 0usize;
                for _ in 0..max_iter {
                    if let Some(why) = check(arbiter, &mut get_state, &mut is_cancelled) {
                        abort_reason = Some(why);
                        break;
                    }
                    let ev = json!({ "type": prim, "params": params });
                    let res = emit_event(ev.clone());
                    emitted.push(ev);
                    completed += 1;
                    if res["stop_matched"].as_bool() == Some(true) {
                        break;
                    }
                    if res["progressed"].as_bool() == Some(true) {
                        no_prog = 0;
                    } else {
                        no_prog += 1;
                        if no_prog >= max_no_prog {
                            abort_reason = Some(format!("MAX_NO_PROGRESS_REACHED ({no_prog})"));
                            break;
                        }
                    }
                    tokio::time::sleep(tick).await;
                }
            }
            _ => {}
        }
        if pointer_down {
            let up = json!({ "type": "pointer_up", "forced_release": true });
            emit_event(up.clone());
            emitted.push(up);
        }
        if let Ok(r) = arbiter.get_surface_mut(surface_id)
            && r.state == SurfaceState::PlanExecuting
        {
            let _ = r.transition(SurfaceState::RunningBg);
            r.events_emitted += emitted.len() as u64;
        }
        Ok(PlanResult {
            ok: abort_reason.is_none(),
            kind,
            completed_steps: completed,
            abort_reason,
            emitted_events: emitted,
            pointer_released: true,
        })
    }
}
