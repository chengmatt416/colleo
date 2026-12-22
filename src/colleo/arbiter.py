"""Multi-Surface Concurrency Arbiter, Exclusive Leases, Priority Queue & 10-State FSM.

Enforces Section 2 of the macOS v1 redesign specification:
- Configurable `max_concurrent_surfaces` (read strictly from RuntimeConfig)
- Exclusive `(process_identity, window_id)` leases where `process_identity` binds
  both PID and process start timestamp (prevents PID-reuse hijacking)
- Optional app-level exclusive lease (`exclusive_per_app: true`)
- Strict global priority hierarchy:
    KILLSWITCH_TAKEOVER > BOSS_PIP > STAFF_MCP > LOW_LEVEL_MCP
- Full unified surface state machine with validated transitions
- Mid-flight `nudge` queue (supports both MCP `staff_nudge` and Boss voice steer!)
"""

from __future__ import annotations

import secrets
import time
from dataclasses import dataclass, field
from enum import Enum, IntEnum
from typing import Any

from .policy_store import RuntimeConfig


class Priority(IntEnum):
    KILLSWITCH_TAKEOVER = 0
    BOSS_PIP = 1
    STAFF_MCP = 2
    LOW_LEVEL_MCP = 3


class SurfaceState(str, Enum):
    IDLE = "IDLE"
    LEASING = "LEASING"
    RUNNING_BG = "RUNNING_BG"
    PLAN_EXECUTING = "PLAN_EXECUTING"
    AWAITING_CONSENT = "AWAITING_CONSENT"
    AWAITING_LOCKDOWN = "AWAITING_LOCKDOWN"
    LOCKDOWN_COUNTDOWN = "LOCKDOWN_COUNTDOWN"
    LOCKDOWN_ACTIVE = "LOCKDOWN_ACTIVE"
    LOCKDOWN_RESTORING = "LOCKDOWN_RESTORING"
    PAUSED = "PAUSED"
    COMPLETED = "COMPLETED"
    ABORTED = "ABORTED"


ALLOWED_TRANSITIONS: dict[SurfaceState, frozenset[SurfaceState]] = {
    SurfaceState.IDLE: frozenset({SurfaceState.LEASING}),
    SurfaceState.LEASING: frozenset({SurfaceState.RUNNING_BG, SurfaceState.ABORTED, SurfaceState.IDLE}),
    SurfaceState.RUNNING_BG: frozenset(
        {
            SurfaceState.PLAN_EXECUTING,
            SurfaceState.AWAITING_CONSENT,
            SurfaceState.AWAITING_LOCKDOWN,
            SurfaceState.PAUSED,
            SurfaceState.COMPLETED,
            SurfaceState.ABORTED,
        }
    ),
    SurfaceState.PLAN_EXECUTING: frozenset({SurfaceState.RUNNING_BG, SurfaceState.PAUSED, SurfaceState.ABORTED}),
    SurfaceState.AWAITING_CONSENT: frozenset({SurfaceState.RUNNING_BG, SurfaceState.ABORTED}),
    SurfaceState.AWAITING_LOCKDOWN: frozenset(
        {SurfaceState.LOCKDOWN_COUNTDOWN, SurfaceState.RUNNING_BG, SurfaceState.ABORTED}
    ),
    SurfaceState.LOCKDOWN_COUNTDOWN: frozenset(
        {SurfaceState.LOCKDOWN_ACTIVE, SurfaceState.RUNNING_BG, SurfaceState.ABORTED}
    ),
    SurfaceState.LOCKDOWN_ACTIVE: frozenset({SurfaceState.LOCKDOWN_RESTORING}),
    SurfaceState.LOCKDOWN_RESTORING: frozenset({SurfaceState.RUNNING_BG, SurfaceState.PAUSED, SurfaceState.ABORTED}),
    SurfaceState.PAUSED: frozenset({SurfaceState.RUNNING_BG, SurfaceState.ABORTED}),
    SurfaceState.COMPLETED: frozenset({SurfaceState.IDLE}),
    SurfaceState.ABORTED: frozenset({SurfaceState.IDLE}),
}


class SurfaceError(RuntimeError):
    """Structured error carrying a stable protocol error code."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class ProcessIdentity:
    """PID paired with process start timestamp to defeat PID-reuse hijacking."""

    pid: int
    start_ts: float


@dataclass
class SurfaceLease:
    surface_id: str
    lease_token: str
    owner_kind: str  # "boss_pip" | "staff_mcp" | "low_level_mcp"
    owner_id: str
    priority: Priority
    app_bundle_id: str
    process_identity: ProcessIdentity
    window_id: int
    acquired_at: float
    ttl_ms: int
    exclusive_per_app: bool = False
    paused_at: float | None = None

    @property
    def target_key(self) -> tuple[ProcessIdentity, int]:
        return (self.process_identity, self.window_id)


@dataclass
class SurfaceRecord:
    surface_id: str
    job_id: str | None
    goal: str | None
    state: SurfaceState
    lease: SurfaceLease
    created_at: float
    progress_summary: str = ""
    active_substep: str = ""
    pending_consent_reason: str | None = None
    nudges: list[str] = field(default_factory=list)
    events_emitted: int = 0
    result: dict[str, Any] | None = None
    artifacts: list[dict[str, Any]] = field(default_factory=list)
    paused_reason: str | None = None

    def transition(self, next_state: SurfaceState) -> None:
        allowed = ALLOWED_TRANSITIONS[self.state]
        if next_state not in allowed:
            raise SurfaceError(
                "INVALID_STATE_TRANSITION",
                f"Surface {self.surface_id}: cannot transition {self.state.value} -> {next_state.value}",
            )
        self.state = next_state


@dataclass
class QueuedRequest:
    request_id: str
    job_id: str
    goal: str
    owner_kind: str
    owner_id: str
    priority: Priority
    app_bundle_id: str
    process_identity: ProcessIdentity
    window_id: int
    exclusive_per_app: bool
    enqueued_at: float


class GlobalLockdownMutex:
    """Only one surface across the entire application may enter lockdown at a time."""

    def __init__(self) -> None:
        self._holder: str | None = None
        self._waiters: list[tuple[Priority, float, str]] = []

    @property
    def holder(self) -> str | None:
        return self._holder

    def request(self, surface_id: str, priority: Priority, now: float) -> bool:
        if self._holder == surface_id:
            return True
        if self._holder is None:
            if not self._waiters:
                self._holder = surface_id
                return True
            self._waiters.sort(key=lambda w: (w[0], w[1]))
            if self._waiters[0][2] == surface_id:
                self._waiters.pop(0)
                self._holder = surface_id
                return True
        if not any(w[2] == surface_id for w in self._waiters):
            self._waiters.append((priority, now, surface_id))
            self._waiters.sort(key=lambda w: (w[0], w[1]))
        return False

    def release(self, surface_id: str) -> None:
        self._waiters = [w for w in self._waiters if w[2] != surface_id]
        if self._holder == surface_id:
            self._holder = None

    def force_clear(self) -> None:
        self._holder = None
        self._waiters.clear()


class SurfaceArbiter:
    """Central coordinator managing leases, capacity, priority queues, and lockdown mutex."""

    def __init__(self, config: RuntimeConfig, clock=time.monotonic) -> None:
        self.config = config
        self.clock = clock
        self.surfaces: dict[str, SurfaceRecord] = {}
        self.jobs: dict[str, str] = {}  # job_id -> surface_id
        self.queue: list[QueuedRequest] = []
        self.lockdown_mutex = GlobalLockdownMutex()
        self.active_dialog_blocks_input = False

    @property
    def max_surfaces(self) -> int:
        return int(self.config.concurrency["max_concurrent_surfaces"])

    def _active_surfaces(self) -> list[SurfaceRecord]:
        terminal = {SurfaceState.IDLE, SurfaceState.COMPLETED, SurfaceState.ABORTED}
        return [s for s in self.surfaces.values() if s.state not in terminal]

    def active_count(self) -> int:
        return len(self._active_surfaces())

    def _has_lease_conflict(
        self, process_identity: ProcessIdentity, window_id: int, app_bundle_id: str, exclusive_per_app: bool
    ) -> SurfaceRecord | None:
        app_exclusive = exclusive_per_app or self.config.is_exclusive_per_app(app_bundle_id)
        for rec in self._active_surfaces():
            if rec.lease.process_identity == process_identity and rec.lease.window_id == window_id:
                return rec
            if app_exclusive and rec.lease.app_bundle_id == app_bundle_id:
                return rec
            if rec.lease.exclusive_per_app and rec.lease.app_bundle_id == app_bundle_id:
                return rec
        return None

    def acquire_surface(
        self,
        *,
        owner_kind: str,
        owner_id: str,
        priority: Priority,
        app_bundle_id: str,
        process_identity: ProcessIdentity,
        window_id: int,
        job_id: str | None = None,
        goal: str | None = None,
        exclusive_per_app: bool = False,
        ttl_ms: int | None = None,
        fail_if_busy: bool = False,
        allow_queue: bool = False,
    ) -> dict[str, Any]:
        """Acquire an exclusive Surface Lease or queue according to RuntimeConfig."""
        if self.config.is_excluded_app(app_bundle_id):
            raise SurfaceError("APP_EXCLUDED_BY_POLICY", f"App {app_bundle_id} is excluded from background automation.")

        conflict = self._has_lease_conflict(process_identity, window_id, app_bundle_id, exclusive_per_app)
        if conflict is not None:
            raise SurfaceError(
                "SURFACE_LEASE_CONFLICT",
                f"Window ({process_identity.pid}, {window_id}) or app {app_bundle_id} is already leased by {conflict.surface_id}.",
            )

        now = self.clock()
        if self.active_count() >= self.max_surfaces:
            if (
                priority == Priority.BOSS_PIP
                and self.config.concurrency["boss_preemption_mode"] == "preempt_lowest_priority_mcp"
            ):
                victim = self._lowest_priority_mcp()
                if victim is not None:
                    self.pause_surface(victim.surface_id, reason="Preempted by Boss PiP session")
                    self.release_surface(victim.surface_id, abort=True, reason="Preempted by Boss PiP session")
            if self.active_count() >= self.max_surfaces:
                if fail_if_busy or not allow_queue:
                    raise SurfaceError(
                        "SURFACE_CAPACITY_EXHAUSTED",
                        f"All {self.max_surfaces} background surface slots are in use.",
                    )
                jid = job_id or f"job_{secrets.token_hex(4)}"
                req = QueuedRequest(
                    request_id=f"q_{secrets.token_hex(4)}",
                    job_id=jid,
                    goal=goal or "",
                    owner_kind=owner_kind,
                    owner_id=owner_id,
                    priority=priority,
                    app_bundle_id=app_bundle_id,
                    process_identity=process_identity,
                    window_id=window_id,
                    exclusive_per_app=exclusive_per_app or self.config.is_exclusive_per_app(app_bundle_id),
                    enqueued_at=now,
                )
                self.queue.append(req)
                self.queue.sort(key=lambda r: (r.priority, r.enqueued_at))
                pos = self.queue.index(req) + 1
                return {"status": "QUEUED", "job_id": jid, "queue_position": pos, "surface_id": None}

        surface_id = f"surf_{secrets.token_hex(4)}"
        lease_token = f"lease_{secrets.token_hex(8)}"
        effective_ttl = int(ttl_ms if ttl_ms is not None else self.config.concurrency["default_lease_ttl_ms"])
        lease = SurfaceLease(
            surface_id=surface_id,
            lease_token=lease_token,
            owner_kind=owner_kind,
            owner_id=owner_id,
            priority=priority,
            app_bundle_id=app_bundle_id,
            process_identity=process_identity,
            window_id=window_id,
            acquired_at=now,
            ttl_ms=effective_ttl,
            exclusive_per_app=exclusive_per_app or self.config.is_exclusive_per_app(app_bundle_id),
        )
        rec = SurfaceRecord(
            surface_id=surface_id,
            job_id=job_id,
            goal=goal,
            state=SurfaceState.IDLE,
            lease=lease,
            created_at=now,
        )
        rec.transition(SurfaceState.LEASING)
        rec.transition(SurfaceState.RUNNING_BG)
        self.surfaces[surface_id] = rec
        if job_id is not None:
            self.jobs[job_id] = surface_id
        return {
            "status": SurfaceState.RUNNING_BG.value,
            "surface_id": surface_id,
            "job_id": job_id,
            "lease_token": lease_token,
            "process_identity": {"pid": process_identity.pid, "start_ts": process_identity.start_ts},
            "window_id": window_id,
        }

    def _lowest_priority_mcp(self) -> SurfaceRecord | None:
        candidates = [
            s
            for s in self._active_surfaces()
            if s.lease.owner_kind in {"staff_mcp", "low_level_mcp"}
            and s.state not in {SurfaceState.LOCKDOWN_ACTIVE, SurfaceState.LOCKDOWN_RESTORING}
        ]
        if not candidates:
            return None
        candidates.sort(key=lambda s: (-int(s.lease.priority), -s.created_at))
        return candidates[0]

    def get_surface(self, surface_id: str) -> SurfaceRecord:
        rec = self.surfaces.get(surface_id)
        if rec is None:
            raise SurfaceError("SURFACE_NOT_FOUND", f"Unknown surface: {surface_id}")
        return rec

    def get_by_job(self, job_id: str) -> SurfaceRecord:
        sid = self.jobs.get(job_id)
        if sid is None:
            raise SurfaceError("JOB_NOT_FOUND", f"Unknown job: {job_id}")
        return self.get_surface(sid)

    def validate_lease(self, surface_id: str, lease_token: str | None = None) -> SurfaceRecord:
        rec = self.get_surface(surface_id)
        if rec.state in {SurfaceState.IDLE, SurfaceState.COMPLETED, SurfaceState.ABORTED}:
            raise SurfaceError("LEASE_NOT_ACTIVE", f"Surface {surface_id} lease is no longer active.")
        if lease_token is not None and rec.lease.lease_token != lease_token:
            raise SurfaceError("INVALID_LEASE_TOKEN", f"Invalid lease token for surface {surface_id}.")
        return rec

    def can_emit_synthetic_input(self, surface_id: str) -> bool:
        """Globally hard-block synthetic input while any Vault/policy dialog is open."""
        if self.active_dialog_blocks_input:
            return False
        rec = self.surfaces.get(surface_id)
        if rec is None:
            return False
        return rec.state in {
            SurfaceState.RUNNING_BG,
            SurfaceState.PLAN_EXECUTING,
            SurfaceState.LOCKDOWN_ACTIVE,
        }

    def nudge(self, surface_id: str, instruction: str, *, source: str = "boss") -> dict[str, Any]:
        """Inject a mid-flight correction (MCP staff_nudge or Boss voice steer)."""
        rec = self.get_surface(surface_id)
        clean = instruction.strip()
        if not clean:
            raise SurfaceError("EMPTY_NUDGE", "Nudge instruction must not be empty.")
        rec.nudges.append(f"[{source}] {clean}")
        return {"surface_id": surface_id, "state": rec.state.value, "queued_nudges": len(rec.nudges)}

    def pause_surface(self, surface_id: str, *, reason: str = "Paused by Boss") -> dict[str, Any]:
        rec = self.get_surface(surface_id)
        if rec.state == SurfaceState.PAUSED:
            return {"surface_id": surface_id, "state": rec.state.value}
        if rec.state == SurfaceState.LOCKDOWN_ACTIVE:
            rec.transition(SurfaceState.LOCKDOWN_RESTORING)
            self.lockdown_mutex.release(surface_id)
        if SurfaceState.PAUSED in ALLOWED_TRANSITIONS[rec.state]:
            rec.transition(SurfaceState.PAUSED)
            rec.lease.paused_at = self.clock()
            rec.paused_reason = reason
        return {"surface_id": surface_id, "state": rec.state.value, "reason": reason}

    def resume_surface(self, surface_id: str) -> dict[str, Any]:
        rec = self.get_surface(surface_id)
        if rec.state != SurfaceState.PAUSED:
            raise SurfaceError("NOT_PAUSED", f"Surface {surface_id} is {rec.state.value}, not PAUSED.")
        ttl_s = self.config.concurrency["paused_lease_ttl_ms"] / 1000.0
        if rec.lease.paused_at is not None and (self.clock() - rec.lease.paused_at) > ttl_s:
            self.release_surface(surface_id, abort=True, reason="Paused lease expired")
            raise SurfaceError("PAUSED_LEASE_EXPIRED", f"Surface {surface_id} paused lease expired.")
        rec.lease.paused_at = None
        rec.paused_reason = None
        rec.transition(SurfaceState.RUNNING_BG)
        return {"surface_id": surface_id, "state": rec.state.value}

    def complete_surface(
        self, surface_id: str, summary: str, artifacts: list[dict[str, Any]] | None = None
    ) -> dict[str, Any]:
        rec = self.get_surface(surface_id)
        self.lockdown_mutex.release(surface_id)
        rec.result = {"summary": summary, "completed_at": self.clock()}
        if artifacts:
            rec.artifacts = artifacts
        if rec.state == SurfaceState.RUNNING_BG:
            rec.transition(SurfaceState.COMPLETED)
        rec.transition(SurfaceState.IDLE)
        self._promote_queue()
        return {"surface_id": surface_id, "state": SurfaceState.COMPLETED.value, "summary": summary}

    def release_surface(self, surface_id: str, *, abort: bool = False, reason: str = "") -> dict[str, Any]:
        rec = self.get_surface(surface_id)
        self.lockdown_mutex.release(surface_id)
        if abort and rec.state == SurfaceState.LOCKDOWN_ACTIVE:
            rec.transition(SurfaceState.LOCKDOWN_RESTORING)
        if rec.state not in {SurfaceState.IDLE, SurfaceState.COMPLETED, SurfaceState.ABORTED}:
            rec.transition(SurfaceState.ABORTED if abort else SurfaceState.ABORTED)
            rec.paused_reason = reason or None
        if rec.state != SurfaceState.IDLE:
            rec.transition(SurfaceState.IDLE)
        self._promote_queue()
        return {"surface_id": surface_id, "state": SurfaceState.IDLE.value, "reason": reason}

    def emergency_killswitch(self) -> list[str]:
        """Unconditional Boss override: pauses/aborts every active surface and clears lockdown."""
        affected: list[str] = []
        self.lockdown_mutex.force_clear()
        for rec in self._active_surfaces():
            if rec.state == SurfaceState.LOCKDOWN_ACTIVE:
                rec.transition(SurfaceState.LOCKDOWN_RESTORING)
            if SurfaceState.PAUSED in ALLOWED_TRANSITIONS[rec.state]:
                rec.transition(SurfaceState.PAUSED)
                rec.paused_reason = "Emergency Killswitch"
                affected.append(rec.surface_id)
            elif SurfaceState.ABORTED in ALLOWED_TRANSITIONS[rec.state]:
                rec.transition(SurfaceState.ABORTED)
                rec.paused_reason = "Emergency Killswitch"
                affected.append(rec.surface_id)
        return affected

    def _promote_queue(self) -> list[dict[str, Any]]:
        promoted: list[dict[str, Any]] = []
        while self.queue and self.active_count() < self.max_surfaces:
            req = self.queue[0]
            if self._has_lease_conflict(req.process_identity, req.window_id, req.app_bundle_id, req.exclusive_per_app):
                break
            self.queue.pop(0)
            res = self.acquire_surface(
                owner_kind=req.owner_kind,
                owner_id=req.owner_id,
                priority=req.priority,
                app_bundle_id=req.app_bundle_id,
                process_identity=req.process_identity,
                window_id=req.window_id,
                job_id=req.job_id,
                goal=req.goal,
                exclusive_per_app=req.exclusive_per_app,
            )
            promoted.append(res)
        return promoted

    def list_surfaces(self) -> dict[str, Any]:
        return {
            "active_count": self.active_count(),
            "max_concurrent_surfaces": self.max_surfaces,
            "lockdown_holder": self.lockdown_mutex.holder,
            "active": [
                {
                    "surface_id": s.surface_id,
                    "job_id": s.job_id,
                    "owner_kind": s.lease.owner_kind,
                    "priority": s.lease.priority.name,
                    "app_bundle_id": s.lease.app_bundle_id,
                    "window_id": s.lease.window_id,
                    "state": s.state.value,
                    "queued_nudges": len(s.nudges),
                    "progress_summary": s.progress_summary,
                }
                for s in self._active_surfaces()
            ],
            "queued": [
                {
                    "request_id": q.request_id,
                    "job_id": q.job_id,
                    "priority": q.priority.name,
                    "app_bundle_id": q.app_bundle_id,
                    "window_id": q.window_id,
                    "queue_position": i + 1,
                }
                for i, q in enumerate(self.queue)
            ],
        }
