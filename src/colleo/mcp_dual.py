"""Dual Scoped MCP Server Layer (Section 4): Staff MCP + Low-Level Control MCP.

Both servers route strictly through the same `SurfaceArbiter`, `PlanEngine`,
`LockdownManager`, `SecurityPolicyStore`, and opaque-handle Vault bridge.
Zero plaintext secret values ever appear in MCP inputs, outputs, or logs.
"""

from __future__ import annotations

import secrets
from typing import Any, Callable, Protocol

from .arbiter import Priority, ProcessIdentity, SurfaceArbiter, SurfaceError
from .lockdown import LockdownManager
from .plan_engine import PlanEngine, PlanValidationError
from .policy_store import RuntimeConfig, SecurityPolicyStore
from .settle import compute_ax_delta


class VaultBridge(Protocol):
    def list_handles(self, app_bundle_id: str, origin: str | None) -> list[dict[str, Any]]: ...
    def fill_secret(
        self,
        *,
        secret_handle: str,
        app_bundle_id: str,
        process_identity: ProcessIdentity,
        origin: str | None,
        field_locator: str,
    ) -> dict[str, Any]: ...


class StaffMCPServer:
    """Server A: High-level job delegation, supervision, nudging, and artifact retrieval."""

    def __init__(self, arbiter: SurfaceArbiter, config: RuntimeConfig) -> None:
        self.arbiter = arbiter
        self.config = config
        self.endpoint = config.mcp["staff_server_transport"]

    def staff_assign_task(
        self,
        *,
        goal: str,
        target_app: str,
        process_identity: ProcessIdentity,
        window_id: int,
        constraints: list[str] | None = None,
        allow_lockdown_request: bool = False,
        priority: int = int(Priority.STAFF_MCP),
        fail_if_busy: bool = False,
    ) -> dict[str, Any]:
        job_id = f"job_{secrets.token_hex(4)}"
        res = self.arbiter.acquire_surface(
            owner_kind="staff_mcp",
            owner_id=job_id,
            priority=Priority(priority),
            app_bundle_id=target_app,
            process_identity=process_identity,
            window_id=window_id,
            job_id=job_id,
            goal=goal,
            fail_if_busy=fail_if_busy,
            allow_queue=not fail_if_busy,
        )
        res["allow_lockdown_request"] = allow_lockdown_request
        res["constraints"] = constraints or []
        return res

    def staff_get_status(self, job_id: str) -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return {
            "job_id": job_id,
            "surface_id": rec.surface_id,
            "state": rec.state.value,
            "progress_summary": rec.progress_summary,
            "active_substep": rec.active_substep,
            "pending_consent_reason": rec.pending_consent_reason,
            "queued_nudges": len(rec.nudges),
            "events_emitted": rec.events_emitted,
        }

    def staff_nudge(self, job_id: str, instruction: str, *, source: str = "staff_mcp") -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return self.arbiter.nudge(rec.surface_id, instruction, source=source)

    def staff_pause(self, job_id: str) -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return self.arbiter.pause_surface(rec.surface_id, reason="Paused via Staff MCP")

    def staff_resume(self, job_id: str) -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return self.arbiter.resume_surface(rec.surface_id)

    def staff_cancel(self, job_id: str, reason: str = "Cancelled via Staff MCP") -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return self.arbiter.release_surface(rec.surface_id, abort=True, reason=reason)

    def staff_get_result(self, job_id: str) -> dict[str, Any]:
        rec = self.arbiter.get_by_job(job_id)
        return {
            "job_id": job_id,
            "surface_id": rec.surface_id,
            "state": rec.state.value,
            "result": rec.result,
            "artifacts": rec.artifacts,
        }

    def staff_list_surfaces(self) -> dict[str, Any]:
        return self.arbiter.list_surfaces()


class ControlMCPServer:
    """Server B: Direct atomic observation, input, micro-plan, and secret-fill primitives."""

    def __init__(
        self,
        arbiter: SurfaceArbiter,
        config: RuntimeConfig,
        policy_store: SecurityPolicyStore,
        plan_engine: PlanEngine,
        lockdown_manager: LockdownManager,
        vault: VaultBridge | None = None,
    ) -> None:
        self.arbiter = arbiter
        self.config = config
        self.policy_store = policy_store
        self.plan_engine = plan_engine
        self.lockdown_manager = lockdown_manager
        self.vault = vault
        self.endpoint = config.mcp["low_level_server_transport"]

    def ctrl_acquire_surface(
        self,
        *,
        target_app: str,
        process_identity: ProcessIdentity,
        window_id: int,
        lease_ttl_ms: int | None = None,
        owner_id: str = "ctrl_client",
    ) -> dict[str, Any]:
        return self.arbiter.acquire_surface(
            owner_kind="low_level_mcp",
            owner_id=owner_id,
            priority=Priority.LOW_LEVEL_MCP,
            app_bundle_id=target_app,
            process_identity=process_identity,
            window_id=window_id,
            ttl_ms=lease_ttl_ms,
            fail_if_busy=True,
            allow_queue=False,
        )

    def ctrl_release_surface(self, surface_id: str) -> dict[str, Any]:
        return self.arbiter.release_surface(surface_id, abort=False, reason="Released by Control MCP")

    def ctrl_observe(
        self,
        surface_id: str,
        *,
        include_screenshot: bool = True,
        include_ax_tree: bool = True,
        max_ax_depth: int = 8,
        observer: Callable[[], dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        self.arbiter.validate_lease(surface_id)
        snap = observer() if observer else {"screenshot": None, "ax_tree": {}, "redacted": True}
        return {
            "surface_id": surface_id,
            "redacted": bool(snap.get("redacted", True)),
            "screenshot": snap.get("screenshot") if include_screenshot else None,
            "ax_tree": snap.get("ax_tree") if include_ax_tree else None,
            "max_ax_depth": max_ax_depth,
        }

    def ctrl_act(
        self,
        surface_id: str,
        *,
        action: str,
        params: dict[str, Any],
        return_post_state: bool = True,
        executor: Callable[[str, dict[str, Any]], dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        rec = self.arbiter.validate_lease(surface_id)
        if not self.arbiter.can_emit_synthetic_input(surface_id):
            raise SurfaceError("INPUT_BLOCKED", f"Synthetic input blocked on surface {surface_id}.")
        before = executor("snapshot", {}) if (executor and return_post_state) else {}
        outcome = executor(action, params) if executor else {"ok": True}
        rec.events_emitted += 1
        after = executor("snapshot", {}) if (executor and return_post_state) else {}
        return {
            "surface_id": surface_id,
            "action": action,
            "ok": bool(outcome.get("ok", True)),
            "delta": compute_ax_delta(before, after) if return_post_state else None,
        }

    async def ctrl_execute_plan(
        self,
        surface_id: str,
        plan: dict[str, Any],
        *,
        get_window_state: Callable[[], dict[str, Any]],
        emit_event: Callable[[dict[str, Any]], dict[str, Any] | None],
        is_cancelled: Callable[[], bool] | None = None,
    ) -> dict[str, Any]:
        try:
            res = await self.plan_engine.execute(
                surface_id,
                plan,
                get_window_state=get_window_state,
                emit_event=emit_event,
                is_cancelled=is_cancelled,
            )
            return {
                "ok": res.ok,
                "kind": res.kind,
                "completed_steps": res.completed_steps,
                "abort_reason": res.abort_reason,
                "last_state_diff": res.last_state_diff,
                "pointer_released": res.pointer_released,
            }
        except PlanValidationError as exc:
            return {"ok": False, "error_code": exc.code, "error": exc.message, "completed_steps": 0}

    def ctrl_list_vault_handles(self, surface_id: str, *, origin: str | None = None) -> list[dict[str, Any]]:
        rec = self.arbiter.validate_lease(surface_id)
        self.policy_store.require_verified()
        if self.vault is None:
            return []
        handles = self.vault.list_handles(rec.lease.app_bundle_id, origin)
        # Defense in depth: strip any unexpected plaintext keys before returning.
        allowed = {"secret_handle", "label", "field_tier", "bound_apps", "bound_origins"}
        return [{k: v for k, v in h.items() if k in allowed} for h in handles]

    def ctrl_fill_secret(
        self,
        surface_id: str,
        *,
        secret_handle: str,
        target_field_locator: str,
        origin: str | None = None,
    ) -> dict[str, Any]:
        rec = self.arbiter.validate_lease(surface_id)
        self.policy_store.require_verified()
        if self.vault is None:
            raise SurfaceError("VAULT_UNAVAILABLE", "Confidential Vault is not attached.")
        return self.vault.fill_secret(
            secret_handle=secret_handle,
            app_bundle_id=rec.lease.app_bundle_id,
            process_identity=rec.lease.process_identity,
            origin=origin,
            field_locator=target_field_locator,
        )

    async def ctrl_request_lockdown(
        self,
        surface_id: str,
        *,
        reason: str,
        action_class: str,
        max_duration_ms: int | None = None,
        request_consent: Callable[[str, str, int], bool] | None = None,
        is_abort_pressed: Callable[[], bool] | None = None,
        execute_op: Callable[[], Any] | None = None,
    ) -> dict[str, Any]:
        out = await self.lockdown_manager.request_lockdown(
            surface_id,
            action_class=action_class,
            reason=reason,
            max_duration_ms=max_duration_ms,
            request_consent=request_consent,
            is_abort_pressed=is_abort_pressed,
            execute_op=execute_op,
        )
        return {
            "ok": out.ok,
            "aborted_reason": out.aborted_reason,
            "restored": out.restored,
            "duration_ms": out.duration_ms,
            "used_policy_authorization": out.used_policy_authorization,
        }
