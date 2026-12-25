//! Multi-Surface Concurrency Arbiter, Exclusive Leases, Priority Queue & FSM.
//! Port of `src/colleo/arbiter.py`.

use std::collections::BTreeMap;
use std::time::Instant;

use colleo_config::RuntimeConfig;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Priority {
    KillswitchTakeover = 0,
    BossPip = 1,
    StaffMcp = 2,
    LowLevelMcp = 3,
}

impl Priority {
    pub fn name(self) -> &'static str {
        match self {
            Priority::KillswitchTakeover => "KILLSWITCH_TAKEOVER",
            Priority::BossPip => "BOSS_PIP",
            Priority::StaffMcp => "STAFF_MCP",
            Priority::LowLevelMcp => "LOW_LEVEL_MCP",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum SurfaceState {
    Idle,
    Leasing,
    RunningBg,
    PlanExecuting,
    AwaitingConsent,
    AwaitingLockdown,
    LockdownCountdown,
    LockdownActive,
    LockdownRestoring,
    Paused,
    Completed,
    Aborted,
}

impl SurfaceState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Idle => "IDLE",
            Self::Leasing => "LEASING",
            Self::RunningBg => "RUNNING_BG",
            Self::PlanExecuting => "PLAN_EXECUTING",
            Self::AwaitingConsent => "AWAITING_CONSENT",
            Self::AwaitingLockdown => "AWAITING_LOCKDOWN",
            Self::LockdownCountdown => "LOCKDOWN_COUNTDOWN",
            Self::LockdownActive => "LOCKDOWN_ACTIVE",
            Self::LockdownRestoring => "LOCKDOWN_RESTORING",
            Self::Paused => "PAUSED",
            Self::Completed => "COMPLETED",
            Self::Aborted => "ABORTED",
        }
    }

    pub fn allowed_next(self) -> &'static [SurfaceState] {
        use SurfaceState::*;
        match self {
            Idle => &[Leasing],
            Leasing => &[RunningBg, Aborted, Idle],
            RunningBg => &[
                PlanExecuting,
                AwaitingConsent,
                AwaitingLockdown,
                Paused,
                Completed,
                Aborted,
            ],
            PlanExecuting => &[RunningBg, Paused, Aborted],
            AwaitingConsent => &[RunningBg, Aborted],
            AwaitingLockdown => &[LockdownCountdown, RunningBg, Aborted],
            LockdownCountdown => &[LockdownActive, RunningBg, Aborted],
            LockdownActive => &[LockdownRestoring],
            LockdownRestoring => &[RunningBg, Paused, Aborted],
            Paused => &[RunningBg, Aborted],
            Completed => &[Idle],
            Aborted => &[Idle],
        }
    }

    pub fn is_terminal(self) -> bool {
        matches!(self, Self::Idle | Self::Completed | Self::Aborted)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SurfaceError {
    pub code: String,
    pub message: String,
}

impl SurfaceError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

impl std::fmt::Display for SurfaceError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for SurfaceError {}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ProcessIdentity {
    pub pid: u32,
    pub start_ts: f64,
}

#[derive(Debug, Clone)]
pub struct SurfaceLease {
    pub surface_id: String,
    pub lease_token: String,
    pub owner_kind: String,
    pub owner_id: String,
    pub priority: Priority,
    pub app_bundle_id: String,
    pub process_identity: ProcessIdentity,
    pub window_id: u64,
    pub acquired_at: f64,
    pub ttl_ms: u64,
    pub exclusive_per_app: bool,
    pub paused_at: Option<f64>,
}

#[derive(Debug, Clone)]
pub struct SurfaceRecord {
    pub surface_id: String,
    pub job_id: Option<String>,
    pub goal: Option<String>,
    pub state: SurfaceState,
    pub lease: SurfaceLease,
    pub created_at: f64,
    pub progress_summary: String,
    pub pending_consent_reason: Option<String>,
    pub nudges: Vec<String>,
    pub events_emitted: u64,
    pub result: Option<Value>,
    pub paused_reason: Option<String>,
}

impl SurfaceRecord {
    pub fn transition(&mut self, next: SurfaceState) -> Result<(), SurfaceError> {
        if !self.state.allowed_next().contains(&next) {
            return Err(SurfaceError::new(
                "INVALID_STATE_TRANSITION",
                format!(
                    "Surface {}: cannot transition {} -> {}",
                    self.surface_id,
                    self.state.as_str(),
                    next.as_str()
                ),
            ));
        }
        self.state = next;
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct QueuedRequest {
    pub request_id: String,
    pub job_id: String,
    pub goal: String,
    pub owner_kind: String,
    pub owner_id: String,
    pub priority: Priority,
    pub app_bundle_id: String,
    pub process_identity: ProcessIdentity,
    pub window_id: u64,
    pub exclusive_per_app: bool,
    pub enqueued_at: f64,
}

#[derive(Default)]
pub struct GlobalLockdownMutex {
    holder: Option<String>,
    waiters: Vec<(Priority, f64, String)>,
}

impl GlobalLockdownMutex {
    pub fn holder(&self) -> Option<&str> {
        self.holder.as_deref()
    }

    pub fn request(&mut self, surface_id: &str, priority: Priority, now: f64) -> bool {
        if self.holder.as_deref() == Some(surface_id) {
            return true;
        }
        if self.holder.is_none() {
            if self.waiters.is_empty() {
                self.holder = Some(surface_id.to_string());
                return true;
            }
            self.waiters
                .sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.total_cmp(&b.1)));
            if self.waiters[0].2 == surface_id {
                self.waiters.remove(0);
                self.holder = Some(surface_id.to_string());
                return true;
            }
        }
        if !self.waiters.iter().any(|w| w.2 == surface_id) {
            self.waiters.push((priority, now, surface_id.to_string()));
            self.waiters
                .sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.total_cmp(&b.1)));
        }
        false
    }

    pub fn release(&mut self, surface_id: &str) {
        self.waiters.retain(|w| w.2 != surface_id);
        if self.holder.as_deref() == Some(surface_id) {
            self.holder = None;
        }
    }

    pub fn force_clear(&mut self) {
        self.holder = None;
        self.waiters.clear();
    }
}

fn rand_hex(bytes: usize) -> String {
    let mut buf = vec![0u8; bytes];
    let _ = getrandom::fill(&mut buf);
    hex::encode(buf)
}

pub struct AcquireParams {
    pub owner_kind: String,
    pub owner_id: String,
    pub priority: Priority,
    pub app_bundle_id: String,
    pub process_identity: ProcessIdentity,
    pub window_id: u64,
    pub job_id: Option<String>,
    pub goal: Option<String>,
    pub exclusive_per_app: bool,
    pub ttl_ms: Option<u64>,
    pub fail_if_busy: bool,
    pub allow_queue: bool,
}

pub struct SurfaceArbiter {
    pub config: RuntimeConfig,
    origin: Instant,
    pub surfaces: BTreeMap<String, SurfaceRecord>,
    pub jobs: BTreeMap<String, String>,
    pub queue: Vec<QueuedRequest>,
    pub lockdown_mutex: GlobalLockdownMutex,
    pub active_dialog_blocks_input: bool,
}

impl SurfaceArbiter {
    pub fn new(config: RuntimeConfig) -> Self {
        Self {
            config,
            origin: Instant::now(),
            surfaces: BTreeMap::new(),
            jobs: BTreeMap::new(),
            queue: Vec::new(),
            lockdown_mutex: GlobalLockdownMutex::default(),
            active_dialog_blocks_input: false,
        }
    }

    pub fn now_s(&self) -> f64 {
        self.origin.elapsed().as_secs_f64()
    }

    pub fn max_surfaces(&self) -> usize {
        self.config.section("concurrency")["max_concurrent_surfaces"]
            .as_u64()
            .unwrap_or(1) as usize
    }

    pub fn active_count(&self) -> usize {
        self.surfaces.values().filter(|s| !s.state.is_terminal()).count()
    }

    fn has_lease_conflict(
        &self,
        pid: &ProcessIdentity,
        window_id: u64,
        app: &str,
        exclusive_per_app: bool,
    ) -> Option<String> {
        let app_excl = exclusive_per_app || self.config.is_exclusive_per_app(app);
        for rec in self.surfaces.values().filter(|s| !s.state.is_terminal()) {
            if rec.lease.process_identity == *pid && rec.lease.window_id == window_id {
                return Some(rec.surface_id.clone());
            }
            if (app_excl || rec.lease.exclusive_per_app) && rec.lease.app_bundle_id == app {
                return Some(rec.surface_id.clone());
            }
        }
        None
    }

    pub fn acquire_surface(&mut self, p: AcquireParams) -> Result<Value, SurfaceError> {
        if self.config.is_excluded_app(&p.app_bundle_id) {
            return Err(SurfaceError::new(
                "APP_EXCLUDED_BY_POLICY",
                format!("App {} is excluded from background automation.", p.app_bundle_id),
            ));
        }
        if let Some(conflict) =
            self.has_lease_conflict(&p.process_identity, p.window_id, &p.app_bundle_id, p.exclusive_per_app)
        {
            return Err(SurfaceError::new(
                "SURFACE_LEASE_CONFLICT",
                format!(
                    "Window ({}, {}) or app {} is already leased by {conflict}.",
                    p.process_identity.pid, p.window_id, p.app_bundle_id
                ),
            ));
        }
        let now = self.now_s();
        if self.active_count() >= self.max_surfaces() {
            if p.priority == Priority::BossPip
                && self.config.section("concurrency")["boss_preemption_mode"].as_str()
                    == Some("preempt_lowest_priority_mcp")
                && let Some(victim) = self.lowest_priority_mcp()
            {
                let _ = self.pause_surface(&victim, "Preempted by Boss PiP session");
                let _ = self.release_surface(&victim, true, "Preempted by Boss PiP session");
            }
            if self.active_count() >= self.max_surfaces() {
                if p.fail_if_busy || !p.allow_queue {
                    return Err(SurfaceError::new(
                        "SURFACE_CAPACITY_EXHAUSTED",
                        format!("All {} background surface slots are in use.", self.max_surfaces()),
                    ));
                }
                let jid = p.job_id.unwrap_or_else(|| format!("job_{}", rand_hex(4)));
                let req_id = format!("q_{}", rand_hex(4));
                self.queue.push(QueuedRequest {
                    request_id: req_id.clone(),
                    job_id: jid.clone(),
                    goal: p.goal.unwrap_or_default(),
                    owner_kind: p.owner_kind,
                    owner_id: p.owner_id,
                    priority: p.priority,
                    app_bundle_id: p.app_bundle_id,
                    process_identity: p.process_identity,
                    window_id: p.window_id,
                    exclusive_per_app: p.exclusive_per_app,
                    enqueued_at: now,
                });
                self.queue.sort_by(|a, b| {
                    a.priority
                        .cmp(&b.priority)
                        .then_with(|| a.enqueued_at.total_cmp(&b.enqueued_at))
                });
                let pos = self.queue.iter().position(|r| r.request_id == req_id).unwrap_or(0) + 1;
                return Ok(json!({
                    "status": "QUEUED",
                    "job_id": jid,
                    "queue_position": pos,
                    "surface_id": Value::Null
                }));
            }
        }
        let surface_id = format!("surf_{}", rand_hex(4));
        let lease_token = format!("lease_{}", rand_hex(8));
        let ttl_ms = p.ttl_ms.unwrap_or_else(|| {
            self.config.section("concurrency")["default_lease_ttl_ms"]
                .as_u64()
                .unwrap_or(600_000)
        });
        let exclusive = p.exclusive_per_app || self.config.is_exclusive_per_app(&p.app_bundle_id);
        let mut rec = SurfaceRecord {
            surface_id: surface_id.clone(),
            job_id: p.job_id.clone(),
            goal: p.goal,
            state: SurfaceState::Idle,
            lease: SurfaceLease {
                surface_id: surface_id.clone(),
                lease_token: lease_token.clone(),
                owner_kind: p.owner_kind,
                owner_id: p.owner_id,
                priority: p.priority,
                app_bundle_id: p.app_bundle_id,
                process_identity: p.process_identity.clone(),
                window_id: p.window_id,
                acquired_at: now,
                ttl_ms,
                exclusive_per_app: exclusive,
                paused_at: None,
            },
            created_at: now,
            progress_summary: String::new(),
            pending_consent_reason: None,
            nudges: Vec::new(),
            events_emitted: 0,
            result: None,
            paused_reason: None,
        };
        rec.transition(SurfaceState::Leasing)?;
        rec.transition(SurfaceState::RunningBg)?;
        self.surfaces.insert(surface_id.clone(), rec);
        if let Some(ref jid) = p.job_id {
            self.jobs.insert(jid.clone(), surface_id.clone());
        }
        Ok(json!({
            "status": "RUNNING_BG",
            "surface_id": surface_id,
            "job_id": p.job_id,
            "lease_token": lease_token,
            "process_identity": { "pid": p.process_identity.pid, "start_ts": p.process_identity.start_ts },
            "window_id": p.window_id,
        }))
    }

    fn lowest_priority_mcp(&self) -> Option<String> {
        let mut cands: Vec<&SurfaceRecord> = self
            .surfaces
            .values()
            .filter(|s| {
                !s.state.is_terminal()
                    && matches!(s.lease.owner_kind.as_str(), "staff_mcp" | "low_level_mcp")
                    && !matches!(s.state, SurfaceState::LockdownActive | SurfaceState::LockdownRestoring)
            })
            .collect();
        cands.sort_by(|a, b| {
            b.lease
                .priority
                .cmp(&a.lease.priority)
                .then_with(|| b.created_at.total_cmp(&a.created_at))
        });
        cands.first().map(|s| s.surface_id.clone())
    }

    pub fn get_surface(&self, surface_id: &str) -> Result<&SurfaceRecord, SurfaceError> {
        self.surfaces
            .get(surface_id)
            .ok_or_else(|| SurfaceError::new("SURFACE_NOT_FOUND", format!("Unknown surface: {surface_id}")))
    }

    pub fn get_surface_mut(&mut self, surface_id: &str) -> Result<&mut SurfaceRecord, SurfaceError> {
        self.surfaces
            .get_mut(surface_id)
            .ok_or_else(|| SurfaceError::new("SURFACE_NOT_FOUND", format!("Unknown surface: {surface_id}")))
    }

    pub fn validate_lease(&self, surface_id: &str, token: Option<&str>) -> Result<&SurfaceRecord, SurfaceError> {
        let rec = self.get_surface(surface_id)?;
        if rec.state.is_terminal() {
            return Err(SurfaceError::new(
                "LEASE_NOT_ACTIVE",
                format!("Surface {surface_id} lease is no longer active."),
            ));
        }
        if let Some(t) = token
            && rec.lease.lease_token != t
        {
            return Err(SurfaceError::new(
                "INVALID_LEASE_TOKEN",
                format!("Invalid lease token for surface {surface_id}."),
            ));
        }
        Ok(rec)
    }

    pub fn can_emit_synthetic_input(&self, surface_id: &str) -> bool {
        if self.active_dialog_blocks_input {
            return false;
        }
        self.surfaces.get(surface_id).is_some_and(|r| {
            matches!(
                r.state,
                SurfaceState::RunningBg | SurfaceState::PlanExecuting | SurfaceState::LockdownActive
            )
        })
    }

    pub fn nudge(&mut self, surface_id: &str, instruction: &str, source: &str) -> Result<Value, SurfaceError> {
        let clean = instruction.trim();
        if clean.is_empty() {
            return Err(SurfaceError::new("EMPTY_NUDGE", "Nudge instruction must not be empty."));
        }
        let rec = self.get_surface_mut(surface_id)?;
        rec.nudges.push(format!("[{source}] {clean}"));
        Ok(json!({
            "surface_id": surface_id,
            "state": rec.state.as_str(),
            "queued_nudges": rec.nudges.len()
        }))
    }

    pub fn pause_surface(&mut self, surface_id: &str, reason: &str) -> Result<Value, SurfaceError> {
        let now = self.now_s();
        let rec = self.get_surface_mut(surface_id)?;
        if rec.state == SurfaceState::Paused {
            return Ok(json!({ "surface_id": surface_id, "state": "PAUSED" }));
        }
        if rec.state == SurfaceState::LockdownActive {
            rec.transition(SurfaceState::LockdownRestoring)?;
            self.lockdown_mutex.release(surface_id);
        }
        let rec = self.get_surface_mut(surface_id)?;
        if rec.state.allowed_next().contains(&SurfaceState::Paused) {
            rec.transition(SurfaceState::Paused)?;
            rec.lease.paused_at = Some(now);
            rec.paused_reason = Some(reason.to_string());
        }
        Ok(json!({ "surface_id": surface_id, "state": rec.state.as_str(), "reason": reason }))
    }

    pub fn release_surface(&mut self, surface_id: &str, abort: bool, reason: &str) -> Result<Value, SurfaceError> {
        let _ = abort;
        self.lockdown_mutex.release(surface_id);
        let rec = self.get_surface_mut(surface_id)?;
        if rec.state == SurfaceState::LockdownActive {
            rec.transition(SurfaceState::LockdownRestoring)?;
        }
        if !rec.state.is_terminal() {
            rec.transition(SurfaceState::Aborted)?;
            rec.paused_reason = if reason.is_empty() {
                None
            } else {
                Some(reason.to_string())
            };
        }
        if rec.state != SurfaceState::Idle {
            rec.transition(SurfaceState::Idle)?;
        }
        self.promote_queue();
        Ok(json!({ "surface_id": surface_id, "state": "IDLE", "reason": reason }))
    }

    pub fn emergency_killswitch(&mut self) -> Vec<String> {
        let mut affected = Vec::new();
        self.lockdown_mutex.force_clear();
        let ids: Vec<String> = self
            .surfaces
            .values()
            .filter(|s| !s.state.is_terminal())
            .map(|s| s.surface_id.clone())
            .collect();
        for id in ids {
            if let Some(rec) = self.surfaces.get_mut(&id) {
                if rec.state == SurfaceState::LockdownActive {
                    let _ = rec.transition(SurfaceState::LockdownRestoring);
                }
                if rec.state.allowed_next().contains(&SurfaceState::Paused) {
                    let _ = rec.transition(SurfaceState::Paused);
                    rec.paused_reason = Some("Emergency Killswitch".into());
                    affected.push(id);
                } else if rec.state.allowed_next().contains(&SurfaceState::Aborted) {
                    let _ = rec.transition(SurfaceState::Aborted);
                    rec.paused_reason = Some("Emergency Killswitch".into());
                    affected.push(id);
                }
            }
        }
        affected
    }

    fn promote_queue(&mut self) {
        while !self.queue.is_empty() && self.active_count() < self.max_surfaces() {
            let next = self.queue[0].clone();
            if self
                .has_lease_conflict(
                    &next.process_identity,
                    next.window_id,
                    &next.app_bundle_id,
                    next.exclusive_per_app,
                )
                .is_some()
            {
                break;
            }
            self.queue.remove(0);
            let _ = self.acquire_surface(AcquireParams {
                owner_kind: next.owner_kind,
                owner_id: next.owner_id,
                priority: next.priority,
                app_bundle_id: next.app_bundle_id,
                process_identity: next.process_identity,
                window_id: next.window_id,
                job_id: Some(next.job_id),
                goal: Some(next.goal),
                exclusive_per_app: next.exclusive_per_app,
                ttl_ms: None,
                fail_if_busy: false,
                allow_queue: false,
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn cfg(max_s: u64) -> RuntimeConfig {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
        let mut c = RuntimeConfig::load(
            &root.join("config/runtime_config.default.json"),
            &root.join("config/runtime_config.schema.json"),
        )
        .unwrap();
        c.raw["concurrency"]["max_concurrent_surfaces"] = json!(max_s);
        c
    }

    #[test]
    fn concurrency_queue_and_lease_isolation() {
        let mut arb = SurfaceArbiter::new(cfg(2));
        let p = |n: u32| ProcessIdentity {
            pid: 1000 + n,
            start_ts: 10.0 + n as f64,
        };
        let r1 = arb
            .acquire_surface(AcquireParams {
                owner_kind: "staff_mcp".into(),
                owner_id: "s1".into(),
                priority: Priority::StaffMcp,
                app_bundle_id: "com.apple.Safari".into(),
                process_identity: p(1),
                window_id: 1,
                job_id: Some("j1".into()),
                goal: Some("g1".into()),
                exclusive_per_app: false,
                ttl_ms: None,
                fail_if_busy: false,
                allow_queue: true,
            })
            .unwrap();
        assert_eq!(r1["status"], "RUNNING_BG");
        // Same (pid, window_id) must conflict.
        assert_eq!(
            arb.acquire_surface(AcquireParams {
                owner_kind: "low_level_mcp".into(),
                owner_id: "c1".into(),
                priority: Priority::LowLevelMcp,
                app_bundle_id: "com.apple.Safari".into(),
                process_identity: p(1),
                window_id: 1,
                job_id: None,
                goal: None,
                exclusive_per_app: false,
                ttl_ms: None,
                fail_if_busy: false,
                allow_queue: false,
            })
            .unwrap_err()
            .code,
            "SURFACE_LEASE_CONFLICT"
        );
        let _r2 = arb
            .acquire_surface(AcquireParams {
                owner_kind: "staff_mcp".into(),
                owner_id: "s2".into(),
                priority: Priority::StaffMcp,
                app_bundle_id: "com.apple.Notes".into(),
                process_identity: p(2),
                window_id: 2,
                job_id: Some("j2".into()),
                goal: None,
                exclusive_per_app: false,
                ttl_ms: None,
                fail_if_busy: false,
                allow_queue: true,
            })
            .unwrap();
        let r3 = arb
            .acquire_surface(AcquireParams {
                owner_kind: "staff_mcp".into(),
                owner_id: "s3".into(),
                priority: Priority::StaffMcp,
                app_bundle_id: "com.apple.Music".into(),
                process_identity: p(3),
                window_id: 3,
                job_id: Some("j3".into()),
                goal: None,
                exclusive_per_app: false,
                ttl_ms: None,
                fail_if_busy: false,
                allow_queue: true,
            })
            .unwrap();
        assert_eq!(r3["status"], "QUEUED");
        assert_eq!(r3["queue_position"], 1);
    }
}
