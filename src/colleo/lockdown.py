"""Pause-first Temporary Main Screen Lockdown Manager (Section 3.2).

Enforces every safety invariant:
1. Pause First (mandatory): freezes surface in AWAITING_LOCKDOWN (zero events emitted)
   before consent banner or policy countdown begins.
2. Global Foreground Lockdown Mutex: strictly one surface at a time.
3. Consent or Policy Gate: manual Boss consent (default) or integrity-protected
   policy rule (still displays non-blocking pre-lock countdown banner!).
4. Hard Duration Cap (`max_lockdown_duration_ms` from RuntimeConfig).
5. Unblockable Emergency Abort Chord (`emergency_abort_chord`).
6. macOS System Security Dialog Auto-Abort (TCC, Keychain, Touch ID, Secure Input).
7. Clean Restore of saved frontmost app, window focus, and physical cursor coordinates.
"""

from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass
from typing import Any, Callable

from .arbiter import SurfaceArbiter, SurfaceError, SurfaceState
from .policy_store import RuntimeConfig, SecurityPolicyStore


@dataclass
class SavedForegroundState:
    app_bundle_id: str
    window_id: int | None
    cursor_x: float
    cursor_y: float


@dataclass
class LockdownOutcome:
    ok: bool
    aborted_reason: str | None = None
    restored: bool = False
    duration_ms: float = 0.0
    used_policy_authorization: bool = False


class LockdownBridge:
    """Platform hook implemented natively on macOS by `LockdownShield.swift`."""

    def capture_foreground(self) -> SavedForegroundState:
        return SavedForegroundState(app_bundle_id="com.apple.Finder", window_id=None, cursor_x=0.0, cursor_y=0.0)

    def engage_shield(self, target_app: str, abort_chord: str) -> None:
        pass

    def release_shield(self) -> None:
        pass

    def restore_foreground(self, saved: SavedForegroundState, restore_cursor: bool) -> None:
        pass

    def active_frontmost_bundle(self) -> str:
        return ""

    def is_secure_input_active(self) -> bool:
        return False


class LockdownManager:
    def __init__(
        self,
        arbiter: SurfaceArbiter,
        config: RuntimeConfig,
        policy_store: SecurityPolicyStore,
        bridge: LockdownBridge | None = None,
    ) -> None:
        self.arbiter = arbiter
        self.config = config
        self.policy_store = policy_store
        self.bridge = bridge or LockdownBridge()

    def _is_system_security_agent(self, bundle_id: str) -> bool:
        return bundle_id in set(self.config.lockdown["system_security_agents"])

    async def request_lockdown(
        self,
        surface_id: str,
        *,
        action_class: str,
        reason: str,
        max_duration_ms: int | None = None,
        request_consent: Callable[[str, str, int], bool] | None = None,
        is_abort_pressed: Callable[[], bool] | None = None,
        execute_op: Callable[[], Any] | None = None,
    ) -> LockdownOutcome:
        rec = self.arbiter.validate_lease(surface_id)
        cfg = self.config.lockdown
        cap_ms = min(
            int(max_duration_ms if max_duration_ms is not None else cfg["max_lockdown_duration_ms"]),
            int(cfg["max_lockdown_duration_ms"]),
        )

        # 1. Mandatory Pause First: zero events may emit before consent/countdown.
        rec.transition(SurfaceState.AWAITING_LOCKDOWN)
        rec.pending_consent_reason = reason

        # 2. Global Mutex Acquisition.
        if not self.arbiter.lockdown_mutex.request(surface_id, rec.lease.priority, time.monotonic()):
            rec.pending_consent_reason = None
            rec.transition(SurfaceState.RUNNING_BG)
            raise SurfaceError("LOCKDOWN_MUTEX_BUSY", "Another surface holds the Global Foreground Lockdown Mutex.")

        # 3. Consent or Integrity-Protected Policy Gate.
        policy_rule = self.policy_store.is_lockdown_authorized(rec.lease.app_bundle_id, action_class)
        used_policy = policy_rule is not None
        if used_policy:
            cap_ms = min(cap_ms, int(policy_rule["max_duration_ms"]))
            countdown_s = int(cfg["policy_countdown_ms"]) / 1000.0
            rec.transition(SurfaceState.LOCKDOWN_COUNTDOWN)
            deadline = time.monotonic() + countdown_s
            while time.monotonic() < deadline:
                if is_abort_pressed and is_abort_pressed():
                    self.arbiter.lockdown_mutex.release(surface_id)
                    rec.pending_consent_reason = None
                    rec.transition(SurfaceState.RUNNING_BG)
                    return LockdownOutcome(
                        ok=False, aborted_reason="CANCELLED_DURING_COUNTDOWN", used_policy_authorization=True
                    )
                await asyncio.sleep(0.01)
        else:
            approved = bool(request_consent and request_consent(rec.lease.app_bundle_id, reason, cap_ms))
            if not approved:
                self.arbiter.lockdown_mutex.release(surface_id)
                rec.pending_consent_reason = None
                rec.transition(SurfaceState.RUNNING_BG)
                return LockdownOutcome(ok=False, aborted_reason="CONSENT_DENIED", used_policy_authorization=False)
            rec.transition(SurfaceState.LOCKDOWN_COUNTDOWN)

        # 4. Shielded Foreground Execution with hard cap + abort chord + TCC auto-abort.
        saved = self.bridge.capture_foreground()
        started = time.monotonic()
        abort_reason: str | None = None
        try:
            self.bridge.engage_shield(rec.lease.app_bundle_id, cfg["emergency_abort_chord"])
            rec.transition(SurfaceState.LOCKDOWN_ACTIVE)
            rec.pending_consent_reason = None

            if is_abort_pressed and is_abort_pressed():
                abort_reason = "EMERGENCY_ABORT_CHORD"
            elif self.bridge.is_secure_input_active() or self._is_system_security_agent(
                self.bridge.active_frontmost_bundle()
            ):
                abort_reason = "SYSTEM_SECURITY_DIALOG_DETECTED"
            elif execute_op is not None:
                op_result = execute_op()
                if asyncio.iscoroutine(op_result):
                    op_task = asyncio.create_task(op_result)
                    while not op_task.done():
                        if is_abort_pressed and is_abort_pressed():
                            op_task.cancel()
                            abort_reason = "EMERGENCY_ABORT_CHORD"
                            break
                        if self.bridge.is_secure_input_active() or self._is_system_security_agent(
                            self.bridge.active_frontmost_bundle()
                        ):
                            op_task.cancel()
                            abort_reason = "SYSTEM_SECURITY_DIALOG_DETECTED"
                            break
                        if (time.monotonic() - started) * 1000.0 >= cap_ms:
                            op_task.cancel()
                            abort_reason = "LOCKDOWN_DURATION_EXCEEDED"
                            break
                        await asyncio.sleep(0.01)
                    if not op_task.cancelled():
                        await op_task
        finally:
            rec.transition(SurfaceState.LOCKDOWN_RESTORING)
            self.bridge.release_shield()
            self.bridge.restore_foreground(saved, restore_cursor=bool(cfg["restore_cursor_on_exit"]))
            self.arbiter.lockdown_mutex.release(surface_id)
            if abort_reason in {"EMERGENCY_ABORT_CHORD", "SYSTEM_SECURITY_DIALOG_DETECTED"}:
                rec.transition(SurfaceState.PAUSED)
                rec.paused_reason = abort_reason
            else:
                rec.transition(SurfaceState.RUNNING_BG)

        return LockdownOutcome(
            ok=abort_reason is None,
            aborted_reason=abort_reason,
            restored=True,
            duration_ms=round((time.monotonic() - started) * 1000.0, 2),
            used_policy_authorization=used_policy,
        )
