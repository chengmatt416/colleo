//! Pause-first Temporary Main Screen Lockdown Manager.
//! Port of `src/colleo/lockdown.py`.

use std::time::{Duration, Instant};

use colleo_config::{RuntimeConfig, SecurityPolicyStore};

use crate::arbiter::{SurfaceArbiter, SurfaceError, SurfaceState};

#[derive(Debug, Clone)]
pub struct SavedForegroundState {
    pub app_bundle_id: String,
    pub window_id: Option<u64>,
    pub cursor_x: f64,
    pub cursor_y: f64,
}

#[derive(Debug, Clone)]
pub struct LockdownOutcome {
    pub ok: bool,
    pub aborted_reason: Option<String>,
    pub restored: bool,
    pub duration_ms: f64,
    pub used_policy_authorization: bool,
}

pub trait LockdownBridge: Send + Sync {
    fn capture_foreground(&self) -> SavedForegroundState;
    fn engage_shield(&self, target_app: &str, abort_chord: &str);
    fn release_shield(&self);
    fn restore_foreground(&self, saved: &SavedForegroundState, restore_cursor: bool);
    fn active_frontmost_bundle(&self) -> String;
    fn is_secure_input_active(&self) -> bool;
}

pub struct NoopLockdownBridge;

impl LockdownBridge for NoopLockdownBridge {
    fn capture_foreground(&self) -> SavedForegroundState {
        SavedForegroundState {
            app_bundle_id: "com.apple.Finder".into(),
            window_id: None,
            cursor_x: 0.0,
            cursor_y: 0.0,
        }
    }
    fn engage_shield(&self, _target_app: &str, _abort_chord: &str) {}
    fn release_shield(&self) {}
    fn restore_foreground(&self, _saved: &SavedForegroundState, _restore_cursor: bool) {}
    fn active_frontmost_bundle(&self) -> String {
        String::new()
    }
    fn is_secure_input_active(&self) -> bool {
        false
    }
}

pub struct LockdownManager<'a> {
    pub config: &'a RuntimeConfig,
    pub policy_store: &'a SecurityPolicyStore,
    pub bridge: &'a dyn LockdownBridge,
}

impl<'a> LockdownManager<'a> {
    fn is_security_agent(&self, bundle: &str) -> bool {
        self.config.section("lockdown")["system_security_agents"]
            .as_array()
            .is_some_and(|a| a.iter().any(|v| v.as_str() == Some(bundle)))
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn request_lockdown(
        &self,
        arbiter: &mut SurfaceArbiter,
        surface_id: &str,
        action_class: &str,
        reason: &str,
        max_duration_ms: Option<u64>,
        mut request_consent: impl FnMut(&SurfaceArbiter, &str, &str, u64) -> bool,
        mut is_abort_pressed: impl FnMut() -> bool,
    ) -> Result<LockdownOutcome, SurfaceError> {
        let cfg = self.config.section("lockdown");
        let cfg_cap = cfg["max_lockdown_duration_ms"].as_u64().unwrap_or(15_000);
        let cap_ms = max_duration_ms.unwrap_or(cfg_cap).min(cfg_cap);
        let (priority, app_bundle) = {
            let rec = arbiter.validate_lease(surface_id, None)?;
            (rec.lease.priority, rec.lease.app_bundle_id.clone())
        };
        let now = arbiter.now_s();

        // 1. Mandatory pause-first.
        {
            let rec = arbiter.get_surface_mut(surface_id)?;
            rec.transition(SurfaceState::AwaitingLockdown)?;
            rec.pending_consent_reason = Some(reason.to_string());
        }
        // 2. Global mutex.
        if !arbiter.lockdown_mutex.request(surface_id, priority, now) {
            let rec = arbiter.get_surface_mut(surface_id)?;
            rec.pending_consent_reason = None;
            let _ = rec.transition(SurfaceState::RunningBg);
            return Err(SurfaceError::new(
                "LOCKDOWN_MUTEX_BUSY",
                "Another surface holds the Global Foreground Lockdown Mutex.",
            ));
        }
        // 3. Policy or manual Boss consent.
        let policy_rule = self
            .policy_store
            .is_lockdown_authorized(&app_bundle, action_class)
            .ok()
            .flatten();
        let used_policy = policy_rule.is_some();
        let mut remaining_cap_ms = cap_ms;
        if let Some(rule) = policy_rule {
            if let Some(rcap) = rule["max_duration_ms"].as_u64() {
                remaining_cap_ms = remaining_cap_ms.min(rcap);
            }
            arbiter
                .get_surface_mut(surface_id)?
                .transition(SurfaceState::LockdownCountdown)?;
            let countdown = Duration::from_millis(cfg["policy_countdown_ms"].as_u64().unwrap_or(2500));
            let deadline = Instant::now() + countdown;
            while Instant::now() < deadline {
                if is_abort_pressed() {
                    arbiter.lockdown_mutex.release(surface_id);
                    let rec = arbiter.get_surface_mut(surface_id)?;
                    rec.pending_consent_reason = None;
                    rec.transition(SurfaceState::RunningBg)?;
                    return Ok(LockdownOutcome {
                        ok: false,
                        aborted_reason: Some("CANCELLED_DURING_COUNTDOWN".into()),
                        restored: false,
                        duration_ms: 0.0,
                        used_policy_authorization: true,
                    });
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        } else {
            let approved = request_consent(arbiter, &app_bundle, reason, remaining_cap_ms);
            if !approved {
                arbiter.lockdown_mutex.release(surface_id);
                let rec = arbiter.get_surface_mut(surface_id)?;
                rec.pending_consent_reason = None;
                rec.transition(SurfaceState::RunningBg)?;
                return Ok(LockdownOutcome {
                    ok: false,
                    aborted_reason: Some("CONSENT_DENIED".into()),
                    restored: false,
                    duration_ms: 0.0,
                    used_policy_authorization: false,
                });
            }
            arbiter
                .get_surface_mut(surface_id)?
                .transition(SurfaceState::LockdownCountdown)?;
        }

        // 4. Shielded execution & guaranteed restore.
        let saved = self.bridge.capture_foreground();
        let started = Instant::now();
        let abort_chord = cfg["emergency_abort_chord"].as_str().unwrap_or("double_escape");
        self.bridge.engage_shield(&app_bundle, abort_chord);
        {
            let rec = arbiter.get_surface_mut(surface_id)?;
            rec.transition(SurfaceState::LockdownActive)?;
            rec.pending_consent_reason = None;
        }
        let abort_reason = if is_abort_pressed() {
            Some("EMERGENCY_ABORT_CHORD".to_string())
        } else if started.elapsed().as_millis() as u64 >= remaining_cap_ms {
            Some("LOCKDOWN_DURATION_EXCEEDED".to_string())
        } else if self.bridge.is_secure_input_active() || self.is_security_agent(&self.bridge.active_frontmost_bundle())
        {
            Some("SYSTEM_SECURITY_DIALOG_DETECTED".to_string())
        } else {
            None
        };
        arbiter
            .get_surface_mut(surface_id)?
            .transition(SurfaceState::LockdownRestoring)?;
        self.bridge.release_shield();
        self.bridge
            .restore_foreground(&saved, cfg["restore_cursor_on_exit"].as_bool().unwrap_or(true));
        arbiter.lockdown_mutex.release(surface_id);
        let rec = arbiter.get_surface_mut(surface_id)?;
        if matches!(
            abort_reason.as_deref(),
            Some("EMERGENCY_ABORT_CHORD") | Some("SYSTEM_SECURITY_DIALOG_DETECTED")
        ) {
            rec.transition(SurfaceState::Paused)?;
            rec.paused_reason = abort_reason.clone();
        } else {
            rec.transition(SurfaceState::RunningBg)?;
        }
        Ok(LockdownOutcome {
            ok: abort_reason.is_none(),
            aborted_reason: abort_reason,
            restored: true,
            duration_ms: started.elapsed().as_secs_f64() * 1000.0,
            used_policy_authorization: used_policy,
        })
    }
}
