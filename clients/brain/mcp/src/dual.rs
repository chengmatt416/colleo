//! Dual scoped MCP server layer (`StaffMCPServer` + `ControlMCPServer`),
//! routed strictly through `colleo_speed::SurfaceArbiter` and `colleo_config::SecurityPolicyStore`.
//! Port of `src/colleo/mcp_dual.py`.

use std::sync::Arc;

use colleo_config::{RuntimeConfig, SecurityPolicyStore};
use colleo_speed::arbiter::{AcquireParams, Priority, ProcessIdentity, SurfaceArbiter, SurfaceError};
use serde_json::{Value, json};
use tokio::sync::Mutex;

pub struct StaffMCPServer {
    pub arbiter: Arc<Mutex<SurfaceArbiter>>,
    pub config: RuntimeConfig,
}

impl StaffMCPServer {
    pub fn new(arbiter: Arc<Mutex<SurfaceArbiter>>, config: RuntimeConfig) -> Self {
        Self { arbiter, config }
    }

    pub async fn staff_assign_task(
        &self,
        goal: &str,
        target_app: &str,
        process_identity: ProcessIdentity,
        window_id: u64,
        priority: Priority,
        fail_if_busy: bool,
    ) -> Result<Value, SurfaceError> {
        let job_id = format!("job_{}", std::process::id());
        let mut arb = self.arbiter.lock().await;
        arb.acquire_surface(AcquireParams {
            owner_kind: "staff_mcp".into(),
            owner_id: job_id.clone(),
            priority,
            app_bundle_id: target_app.into(),
            process_identity,
            window_id,
            job_id: Some(job_id),
            goal: Some(goal.to_string()),
            ttl_ms: None,
            exclusive_per_app: self.config.is_exclusive_per_app(target_app),
            fail_if_busy,
            allow_queue: !fail_if_busy,
        })
    }

    pub async fn staff_nudge(&self, surface_id: &str, instruction: &str) -> Result<Value, SurfaceError> {
        self.arbiter.lock().await.nudge(surface_id, instruction, "staff_mcp")
    }

    pub async fn staff_pause(&self, surface_id: &str) -> Result<Value, SurfaceError> {
        self.arbiter
            .lock()
            .await
            .pause_surface(surface_id, "Paused via Staff MCP")
    }

    pub async fn staff_cancel(&self, surface_id: &str, reason: &str) -> Result<Value, SurfaceError> {
        self.arbiter.lock().await.release_surface(surface_id, true, reason)
    }
}

pub struct ControlMCPServer {
    pub arbiter: Arc<Mutex<SurfaceArbiter>>,
    pub config: RuntimeConfig,
    pub policy_store: SecurityPolicyStore,
}

impl ControlMCPServer {
    pub fn new(arbiter: Arc<Mutex<SurfaceArbiter>>, config: RuntimeConfig, policy_store: SecurityPolicyStore) -> Self {
        Self {
            arbiter,
            config,
            policy_store,
        }
    }

    /// Reject secret-bearing plaintext arguments before invoking any control primitive.
    pub fn reject_plaintext_secrets(args: &Value) -> Result<(), String> {
        let s = args.to_string().to_ascii_lowercase();
        for forbidden in ["password", "secret_value", "plaintext_secret", "credit_card", "cvv"] {
            if s.contains(forbidden) {
                return Err(format!(
                    "Control MCP refuses field {forbidden:?}; pass an opaque secret handle"
                ));
            }
        }
        Ok(())
    }

    pub async fn control_list_surfaces(&self) -> Value {
        let arb = self.arbiter.lock().await;
        json!({ "active_count": arb.active_count(), "max_surfaces": arb.max_surfaces() })
    }
}
