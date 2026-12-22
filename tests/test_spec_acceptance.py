"""Acceptance Verification Matrix (Section 10): T1–T7, T11, T12 + Dual MCP + Voice Steer + Settle."""

from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path

import pytest

from colleo.arbiter import Priority, ProcessIdentity, SurfaceArbiter, SurfaceError, SurfaceState
from colleo.lockdown import LockdownBridge, LockdownManager, SavedForegroundState
from colleo.mcp_dual import ControlMCPServer, StaffMCPServer
from colleo.plan_engine import PlanEngine, PlanValidationError, validate_plan
from colleo.policy_store import (
    ConfigValidationError,
    FileKeyring,
    PolicyTamperError,
    SecurityPolicyStore,
    load_runtime_config,
)
from colleo.settle import AdaptiveSettleDetector, FastPathMatcher, speculative_safety_check

ROOT = Path(__file__).resolve().parent.parent
CONFIG_DIR = ROOT / "config"


def _make_env(tmp_path: Path, max_surfaces: int | None = None, max_no_progress: int | None = None):
    tmp_path.mkdir(parents=True, exist_ok=True)
    cfg_data = json.loads((CONFIG_DIR / "runtime_config.default.json").read_text(encoding="utf-8"))
    if max_surfaces is not None:
        cfg_data["concurrency"]["max_concurrent_surfaces"] = max_surfaces
    if max_no_progress is not None:
        cfg_data["plan_limits"]["max_no_progress"] = max_no_progress
    cfg_path = tmp_path / "runtime_config.json"
    cfg_path.write_text(json.dumps(cfg_data), encoding="utf-8")
    cfg = load_runtime_config(cfg_path, CONFIG_DIR / "runtime_config.schema.json")

    policy_path = tmp_path / "security_policy.json"
    mac_path = tmp_path / "security_policy.mac"
    keyring = FileKeyring(tmp_path / "policy.key")
    policy_store = SecurityPolicyStore(
        policy_path=policy_path,
        schema_path=CONFIG_DIR / "security_policy.schema.json",
        mac_path=mac_path,
        keyring=keyring,
    )
    default_policy = json.loads((CONFIG_DIR / "security_policy.default.json").read_text(encoding="utf-8"))
    policy_store.sign_and_save(default_policy, boss_confirmed=True)

    arbiter = SurfaceArbiter(cfg)
    plan_engine = PlanEngine(arbiter, cfg, policy_store)
    return cfg, policy_store, arbiter, plan_engine


def _pid(n: int) -> ProcessIdentity:
    return ProcessIdentity(pid=1000 + n, start_ts=1700000000.0 + n)


# T1: Concurrency overflow (QUEUED or SURFACE_CAPACITY_EXHAUSTED)
def test_t1_concurrency_limit_and_queue(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path, max_surfaces=2)
    staff = StaffMCPServer(arbiter, cfg)
    r1 = staff.staff_assign_task(goal="g1", target_app="com.apple.Safari", process_identity=_pid(1), window_id=1)
    r2 = staff.staff_assign_task(goal="g2", target_app="com.apple.Notes", process_identity=_pid(2), window_id=2)
    assert r1["status"] == "RUNNING_BG" and r2["status"] == "RUNNING_BG"

    r3 = staff.staff_assign_task(goal="g3", target_app="com.apple.Music", process_identity=_pid(3), window_id=3)
    assert r3["status"] == "QUEUED" and r3["queue_position"] == 1

    with pytest.raises(SurfaceError) as exc:
        staff.staff_assign_task(
            goal="g4", target_app="com.apple.Photos", process_identity=_pid(4), window_id=4, fail_if_busy=True
        )
    assert exc.value.code == "SURFACE_CAPACITY_EXHAUSTED"

    # Voice-steer nudge routes directly into active Staff job
    n = staff.staff_nudge(r1["job_id"], "pick the second result", source="voice_steer")
    assert n["queued_nudges"] == 1


# T2: Lease isolation between Staff MCP and Low-Level Control MCP
def test_t2_exclusive_surface_lease_isolation(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path, max_surfaces=3)
    staff = StaffMCPServer(arbiter, cfg)
    ctrl = ControlMCPServer(arbiter, cfg, policy, engine, LockdownManager(arbiter, cfg, policy))
    p = _pid(10)
    r1 = staff.staff_assign_task(goal="edit", target_app="com.apple.Safari", process_identity=p, window_id=77)
    assert r1["status"] == "RUNNING_BG"

    with pytest.raises(SurfaceError) as exc:
        ctrl.ctrl_acquire_surface(target_app="com.apple.Safari", process_identity=p, window_id=77)
    assert exc.value.code == "SURFACE_LEASE_CONFLICT"


# T3: Lockdown Pause-First invariant
def test_t3_lockdown_pause_first_before_consent(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path)
    bridge = LockdownBridge()
    lm = LockdownManager(arbiter, cfg, policy, bridge)
    rec = arbiter.acquire_surface(
        owner_kind="boss_pip",
        owner_id="b1",
        priority=Priority.BOSS_PIP,
        app_bundle_id="com.figma.Desktop",
        process_identity=_pid(20),
        window_id=9,
    )
    surface_id = rec["surface_id"]
    observed_states = []

    def consent(app, reason, cap_ms):
        s = arbiter.get_surface(surface_id)
        observed_states.append(s.state)
        assert not arbiter.can_emit_synthetic_input(surface_id)  # zero events allowed before consent
        return False

    out = asyncio.run(
        lm.request_lockdown(surface_id, action_class="canvas_drag", reason="Drag artboard", request_consent=consent)
    )
    assert observed_states == [SurfaceState.AWAITING_LOCKDOWN]
    assert out.aborted_reason == "CONSENT_DENIED"
    assert arbiter.lockdown_mutex.holder is None
    assert arbiter.get_surface(surface_id).state == SurfaceState.RUNNING_BG


# T4 & T5: Lockdown abort chord + restore & macOS security dialog auto-abort
class _MockLockdownBridge(LockdownBridge):
    def __init__(self, front_during="com.figma.Desktop", secure_input=False):
        self.engaged = False
        self.released = False
        self.restored_state = None
        self.front_during = front_during
        self.secure_input = secure_input

    def capture_foreground(self):
        return SavedForegroundState(app_bundle_id="com.apple.Safari", window_id=1, cursor_x=420.0, cursor_y=310.0)

    def engage_shield(self, target_app: str, abort_chord: str):
        self.engaged = True

    def release_shield(self):
        self.released = True

    def restore_foreground(self, saved, restore_cursor: bool):
        self.restored_state = (saved, restore_cursor)

    def active_frontmost_bundle(self):
        return self.front_during

    def is_secure_input_active(self):
        return self.secure_input


def test_t4_and_t5_lockdown_abort_and_security_dialog_auto_abort(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path)
    # T4: emergency abort chord
    b4 = _MockLockdownBridge()
    lm4 = LockdownManager(arbiter, cfg, policy, b4)
    s4 = arbiter.acquire_surface(
        owner_kind="boss_pip",
        owner_id="b",
        priority=Priority.BOSS_PIP,
        app_bundle_id="com.figma.Desktop",
        process_identity=_pid(30),
        window_id=1,
    )["surface_id"]
    out4 = asyncio.run(
        lm4.request_lockdown(
            s4,
            action_class="canvas_drag",
            reason="Drag",
            request_consent=lambda *_: True,
            is_abort_pressed=lambda: True,
        )
    )
    assert out4.aborted_reason == "EMERGENCY_ABORT_CHORD"
    assert b4.released and b4.restored_state is not None
    assert b4.restored_state[0].cursor_x == 420.0 and b4.restored_state[1] is True
    assert arbiter.lockdown_mutex.holder is None
    assert arbiter.get_surface(s4).state == SurfaceState.PAUSED

    # T5: TCC / Keychain dialog during lockdown auto-aborts immediately
    b5 = _MockLockdownBridge(front_during="com.apple.SecurityAgent", secure_input=True)
    lm5 = LockdownManager(arbiter, cfg, policy, b5)
    s5 = arbiter.acquire_surface(
        owner_kind="boss_pip",
        owner_id="b2",
        priority=Priority.BOSS_PIP,
        app_bundle_id="com.apple.Notes",
        process_identity=_pid(31),
        window_id=2,
    )["surface_id"]
    out5 = asyncio.run(
        lm5.request_lockdown(
            s5,
            action_class="canvas_drag",
            reason="Drag",
            request_consent=lambda *_: True,
        )
    )
    assert out5.aborted_reason == "SYSTEM_SECURITY_DIALOG_DETECTED"
    assert b5.released and arbiter.lockdown_mutex.holder is None
    assert arbiter.get_surface(s5).state == SurfaceState.PAUSED


# T6: Restricted plan rejects navigation, form submit, fill_secret pre-tick-0
def test_t6_restricted_plan_rejection(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path)
    bad_plans = [
        {"kind": "click_burst", "targets": [{"open_url": "https://evil.example"}]},
        {
            "kind": "repeat_loop",
            "step_action": {"primitive": "submit_form"},
            "max_iterations": 2,
            "progress_assertion": {},
        },
        {"kind": "click_burst", "targets": [{"fill_secret": "sec_123"}]},
    ]
    for plan in bad_plans:
        with pytest.raises(PlanValidationError) as exc:
            validate_plan(plan, cfg, policy)
        assert exc.value.code == "PLAN_SCOPE_VIOLATION"


# T7: Window drift emits pointer_up; repeat_loop stops at max_no_progress
def test_t7_plan_drift_and_no_progress_guard(tmp_path: Path):
    cfg, policy, arbiter, engine = _make_env(tmp_path, max_no_progress=2)
    p = _pid(40)
    sid = arbiter.acquire_surface(
        owner_kind="low_level_mcp",
        owner_id="c1",
        priority=Priority.LOW_LEVEL_MCP,
        app_bundle_id="com.figma.Desktop",
        process_identity=p,
        window_id=4,
    )["surface_id"]

    # Drift test
    events = []
    calls = {"n": 0}

    def get_win():
        calls["n"] += 1
        shift = 20.0 if calls["n"] >= 3 else 0.0
        return {"process_identity": p, "bounds": {"x": 100.0 + shift, "y": 100.0, "w": 400.0, "h": 300.0}}

    res_drift = asyncio.run(
        engine.execute(
            sid,
            {
                "kind": "stroke_batch",
                "canvas_bounds": {"x": 100, "y": 100, "w": 400, "h": 300},
                "strokes": [{"points": [[0.1, 0.1], [0.5, 0.5], [0.9, 0.9]]}],
            },
            get_window_state=get_win,
            emit_event=lambda ev: events.append(ev) or {},
        )
    )
    assert not res_drift.ok and res_drift.abort_reason == "WINDOW_BOUNDS_DRIFTED"
    assert events[-1]["type"] == "pointer_up"

    # No-progress repeat_loop test
    res_loop = asyncio.run(
        engine.execute(
            sid,
            {
                "kind": "repeat_loop",
                "step_action": {"primitive": "scroll", "params": {"dy": 120}},
                "max_iterations": 10,
                "progress_assertion": {"type": "pixel_diff", "min_delta": 0.01},
            },
            get_window_state=lambda: {"process_identity": p, "bounds": {"x": 100, "y": 100, "w": 400, "h": 300}},
            emit_event=lambda ev: {"progressed": False, "diff": {"roi": None}},
        )
    )
    assert not res_loop.ok
    assert res_loop.completed_steps == 2
    assert "MAX_NO_PROGRESS_REACHED" in (res_loop.abort_reason or "")


# T11: Zero-hardcode config mutation test + invalid schema rejection
def test_t11_zero_hardcode_config_mutation_and_schema_validation(tmp_path: Path):
    cfg1, _, arb1, _ = _make_env(tmp_path / "c1", max_surfaces=1)
    assert arb1.max_surfaces == 1
    cfg4, _, arb4, _ = _make_env(tmp_path / "c4", max_surfaces=4)
    assert arb4.max_surfaces == 4

    # Invalid config fails fast with ConfigValidationError
    bad_path = tmp_path / "bad.json"
    bad_data = json.loads((CONFIG_DIR / "runtime_config.default.json").read_text(encoding="utf-8"))
    bad_data["concurrency"]["max_concurrent_surfaces"] = 0
    bad_path.write_text(json.dumps(bad_data), encoding="utf-8")
    with pytest.raises(ConfigValidationError):
        load_runtime_config(bad_path, CONFIG_DIR / "runtime_config.schema.json")

    # Fast path grammar loaded strictly from config
    matcher = FastPathMatcher(cfg1)
    assert matcher.match("scroll down 240")["action"] == "scroll_down"


# T12: Tamper detection fails closed on external disk edits
def test_t12_security_policy_tamper_detection(tmp_path: Path):
    cfg, policy_store, arbiter, engine = _make_env(tmp_path)
    # Tamper outside the app
    raw = json.loads(policy_store.policy_path.read_text(encoding="utf-8"))
    raw["safety_gate_rules"]["risk_threshold"] = 0.01
    policy_store.policy_path.write_text(json.dumps(raw, indent=2), encoding="utf-8")

    with pytest.raises(PolicyTamperError):
        policy_store.require_verified()

    # Speculative safety check also fails closed!
    with pytest.raises(PolicyTamperError):
        asyncio.run(speculative_safety_check("click button", "ui_click", policy_store))


# Bonus: Adaptive settle finishes far faster than legacy 1.5s fixed timeout
def test_adaptive_settle_completes_early(tmp_path: Path):
    cfg, _, _, _ = _make_env(tmp_path)
    detector = AdaptiveSettleDetector(cfg)
    t0 = time.monotonic()

    def tok():
        return (1 if (time.monotonic() - t0) < 0.02 else 2), 0.0

    out = asyncio.run(detector.wait_until_settled(read_change_token=tok))
    assert out.settled is True
    assert out.reason == "quiet_window"
    assert out.elapsed_ms < 400.0
