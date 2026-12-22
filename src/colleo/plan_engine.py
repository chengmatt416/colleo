"""Restricted local micro-plan validator & tick-driven executor (Section 5).

Permitted kinds ONLY:
- `stroke_batch` (bounded canvas_bounds, normalized [0..1, 0..1] polylines)
- `click_burst` (window-relative coordinates or AX element IDs)
- `repeat_loop` (single whitelisted primitive + mandatory progress_assertion)

Hard safety invariants:
- Rejects navigation, form submit, file delete, shell, window switching,
  vault/secret entry, and branching logic BEFORE tick 0.
- Anchors coordinates to leased window bounds; aborts with guaranteed
  `pointer_up` if ProcessIdentity changes or bounds drift > `max_bounds_drift_px`.
- Preempts cleanly between ticks on Pause / Takeover / Killswitch / Cancel.
- Stops `repeat_loop` immediately when `no_progress_count >= max_no_progress`.
"""

from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass, field
from typing import Any, Callable

from .arbiter import ProcessIdentity, SurfaceArbiter, SurfaceState
from .policy_store import RuntimeConfig, SecurityPolicyStore

PERMITTED_KINDS = frozenset({"stroke_batch", "click_burst", "repeat_loop"})
PERMITTED_LOOP_PRIMITIVES = frozenset({"click", "scroll", "press_key", "ax_action"})


class PlanValidationError(ValueError):
    """Raised pre-tick-0 when a micro-plan violates scope or config limits."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass
class PlanResult:
    ok: bool
    kind: str
    completed_steps: int
    abort_reason: str | None = None
    last_state_diff: dict[str, Any] = field(default_factory=dict)
    emitted_events: list[dict[str, Any]] = field(default_factory=list)
    pointer_released: bool = True


def _contains_disallowed_verb(obj: Any, disallowed: set[str]) -> str | None:
    if isinstance(obj, dict):
        for k, v in obj.items():
            kl = str(k).lower()
            if kl in disallowed:
                return kl
            if kl in {"kind", "action", "primitive", "verb", "op", "step_action"} and isinstance(v, str):
                vl = v.lower()
                if vl in disallowed:
                    return vl
            if kl in {"url", "navigate_to", "shell_cmd", "secret_handle", "branch", "if", "else"}:
                return kl
            found = _contains_disallowed_verb(v, disallowed)
            if found:
                return found
    elif isinstance(obj, list):
        for item in obj:
            found = _contains_disallowed_verb(item, disallowed)
            if found:
                return found
    return None


def validate_plan(plan: dict[str, Any], config: RuntimeConfig, policy_store: SecurityPolicyStore) -> None:
    """Validate a micro-plan atomically against schema, scope exclusions, and config limits."""
    if not isinstance(plan, dict):
        raise PlanValidationError("INVALID_PLAN", "Plan must be a JSON object.")

    policy = policy_store.require_verified()
    disallowed = {v.lower() for v in policy["safety_gate_rules"]["disallowed_plan_verbs"]}
    bad = _contains_disallowed_verb(plan, disallowed)
    if bad is not None:
        raise PlanValidationError("PLAN_SCOPE_VIOLATION", f"Disallowed operation {bad!r} in restricted plan.")

    kind = plan.get("kind")
    if kind not in PERMITTED_KINDS:
        raise PlanValidationError(
            "UNSUPPORTED_PLAN_KIND",
            f"Plan kind {kind!r} not allowed. Must be one of {sorted(PERMITTED_KINDS)}.",
        )

    limits = config.plan_limits
    max_duration = int(limits["max_plan_duration_ms"])
    if "max_duration_ms" in plan and int(plan["max_duration_ms"]) > max_duration:
        raise PlanValidationError(
            "PLAN_LIMIT_EXCEEDED",
            f"max_duration_ms {plan['max_duration_ms']} exceeds config limit {max_duration}.",
        )

    if kind == "stroke_batch":
        bounds = plan.get("canvas_bounds")
        if not isinstance(bounds, dict) or not all(k in bounds for k in ("x", "y", "w", "h")):
            raise PlanValidationError("INVALID_BOUNDS", "stroke_batch requires canvas_bounds {x, y, w, h}.")
        strokes = plan.get("strokes")
        if not isinstance(strokes, list) or not strokes:
            raise PlanValidationError("INVALID_STROKES", "stroke_batch requires non-empty strokes[].")
        if len(strokes) > int(limits["max_strokes_per_plan"]):
            raise PlanValidationError(
                "PLAN_LIMIT_EXCEEDED",
                f"{len(strokes)} strokes exceed max_strokes_per_plan ({limits['max_strokes_per_plan']}).",
            )
        for i, stroke in enumerate(strokes):
            pts = stroke.get("points") if isinstance(stroke, dict) else None
            if not isinstance(pts, list) or len(pts) < 2:
                raise PlanValidationError("INVALID_STROKE", f"stroke[{i}] requires at least 2 points.")
            if len(pts) > int(limits["max_points_per_stroke"]):
                raise PlanValidationError(
                    "PLAN_LIMIT_EXCEEDED",
                    f"stroke[{i}] has {len(pts)} points > max_points_per_stroke ({limits['max_points_per_stroke']}).",
                )
            for p in pts:
                if not isinstance(p, (list, tuple)) or len(p) != 2:
                    raise PlanValidationError("INVALID_POINT", f"stroke[{i}] point must be [x, y].")
                if not (0.0 <= float(p[0]) <= 1.0 and 0.0 <= float(p[1]) <= 1.0):
                    raise PlanValidationError("POINT_OUT_OF_BOUNDS", f"stroke[{i}] point {p} outside [0..1, 0..1].")

    elif kind == "click_burst":
        targets = plan.get("targets")
        if not isinstance(targets, list) or not targets:
            raise PlanValidationError("INVALID_TARGETS", "click_burst requires non-empty targets[].")
        if len(targets) > int(limits["max_clicks_per_burst"]):
            raise PlanValidationError(
                "PLAN_LIMIT_EXCEEDED",
                f"{len(targets)} clicks exceed max_clicks_per_burst ({limits['max_clicks_per_burst']}).",
            )
        delay = int(plan.get("inter_click_delay_ms", limits["plan_tick_interval_ms"]))
        if delay < 0 or delay > int(limits["max_inter_click_delay_ms"]):
            raise PlanValidationError("PLAN_LIMIT_EXCEEDED", f"inter_click_delay_ms {delay} out of allowed bounds.")

    elif kind == "repeat_loop":
        step = plan.get("step_action")
        if not isinstance(step, dict) or step.get("primitive") not in PERMITTED_LOOP_PRIMITIVES:
            raise PlanValidationError(
                "INVALID_STEP_ACTION",
                f"repeat_loop step_action.primitive must be one of {sorted(PERMITTED_LOOP_PRIMITIVES)}.",
            )
        max_iter = plan.get("max_iterations")
        if not isinstance(max_iter, int) or max_iter < 1 or max_iter > int(limits["max_loop_iterations"]):
            raise PlanValidationError(
                "PLAN_LIMIT_EXCEEDED",
                f"max_iterations {max_iter!r} exceeds max_loop_iterations ({limits['max_loop_iterations']}).",
            )
        if not isinstance(plan.get("progress_assertion"), dict):
            raise PlanValidationError(
                "MISSING_PROGRESS_ASSERTION",
                "repeat_loop MUST specify a local progress_assertion.",
            )


class PlanEngine:
    """Tick-driven micro-plan executor enforcing drift, preemption, and progress guards."""

    def __init__(self, arbiter: SurfaceArbiter, config: RuntimeConfig, policy_store: SecurityPolicyStore) -> None:
        self.arbiter = arbiter
        self.config = config
        self.policy_store = policy_store

    def _bounds_drifted(self, initial: dict[str, float], current: dict[str, float]) -> bool:
        limit = float(self.config.plan_limits["max_bounds_drift_px"])
        for k in ("x", "y", "w", "h"):
            if abs(float(current.get(k, 0.0)) - float(initial.get(k, 0.0))) > limit:
                return True
        return False

    async def execute(
        self,
        surface_id: str,
        plan: dict[str, Any],
        *,
        get_window_state: Callable[[], dict[str, Any]],
        emit_event: Callable[[dict[str, Any]], dict[str, Any] | None],
        is_cancelled: Callable[[], bool] | None = None,
    ) -> PlanResult:
        """Validate atomically and execute tick-by-tick against the leased surface."""
        validate_plan(plan, self.config, self.policy_store)
        rec = self.arbiter.validate_lease(surface_id)
        if not self.arbiter.can_emit_synthetic_input(surface_id):
            return PlanResult(ok=False, kind=plan["kind"], completed_steps=0, abort_reason="INPUT_BLOCKED_BY_DIALOG")

        limits = self.config.plan_limits
        tick_s = int(limits["plan_tick_interval_ms"]) / 1000.0
        max_duration_s = (
            min(
                int(plan.get("max_duration_ms", limits["max_plan_duration_ms"])),
                int(limits["max_plan_duration_ms"]),
            )
            / 1000.0
        )
        started = time.monotonic()

        initial_state = get_window_state()
        initial_bounds = dict(initial_state.get("bounds", {"x": 0, "y": 0, "w": 0, "h": 0}))
        initial_pid: ProcessIdentity = initial_state["process_identity"]

        rec.transition(SurfaceState.PLAN_EXECUTING)
        emitted: list[dict[str, Any]] = []
        completed = 0
        pointer_down = False
        last_diff: dict[str, Any] = {}
        abort_reason: str | None = None

        def check_guard() -> str | None:
            if is_cancelled and is_cancelled():
                return "CANCELLED"
            if not self.arbiter.can_emit_synthetic_input(surface_id):
                return "PREEMPTED"
            if (time.monotonic() - started) > max_duration_s:
                return "PLAN_DURATION_EXCEEDED"
            cur = get_window_state()
            if cur["process_identity"] != initial_pid:
                return "PROCESS_IDENTITY_CHANGED"
            cur_bounds = cur.get("bounds", initial_bounds)
            if self._bounds_drifted(initial_bounds, cur_bounds):
                return "WINDOW_BOUNDS_DRIFTED"
            return None

        try:
            kind = plan["kind"]
            if kind == "stroke_batch":
                cb = plan["canvas_bounds"]
                for stroke in plan["strokes"]:
                    pts = stroke["points"]
                    for idx, pt in enumerate(pts):
                        if why := check_guard():
                            abort_reason = why
                            break
                        x = cb["x"] + float(pt[0]) * cb["w"]
                        y = cb["y"] + float(pt[1]) * cb["h"]
                        ev_type = "pointer_down" if idx == 0 else "pointer_move"
                        ev = {"type": ev_type, "x": round(x, 2), "y": round(y, 2)}
                        emit_event(ev)
                        emitted.append(ev)
                        rec.events_emitted += 1
                        if idx == 0:
                            pointer_down = True
                        await asyncio.sleep(tick_s)
                    if pointer_down:
                        up_ev = {"type": "pointer_up"}
                        emit_event(up_ev)
                        emitted.append(up_ev)
                        pointer_down = False
                    if abort_reason:
                        break
                    completed += 1

            elif kind == "click_burst":
                delay_s = int(plan.get("inter_click_delay_ms", limits["plan_tick_interval_ms"])) / 1000.0
                for target in plan["targets"]:
                    if why := check_guard():
                        abort_reason = why
                        break
                    ev = {"type": "click", "target": target}
                    res = emit_event(ev)
                    if res and res.get("missing") and plan.get("abort_on_target_missing", True):
                        abort_reason = "TARGET_MISSING"
                        break
                    emitted.append(ev)
                    rec.events_emitted += 1
                    completed += 1
                    if delay_s > 0:
                        await asyncio.sleep(delay_s)

            elif kind == "repeat_loop":
                max_iter = int(plan["max_iterations"])
                max_no_progress = int(limits["max_no_progress"])
                no_progress_count = 0
                step = plan["step_action"]
                stop_cond = plan.get("stop_condition") or {}
                for _ in range(max_iter):
                    if why := check_guard():
                        abort_reason = why
                        break
                    ev = {"type": step["primitive"], "params": step.get("params", {})}
                    res = emit_event(ev) or {}
                    emitted.append(ev)
                    rec.events_emitted += 1
                    completed += 1
                    last_diff = res.get("diff", {})
                    if stop_cond and res.get("stop_matched"):
                        break
                    if res.get("progressed", False):
                        no_progress_count = 0
                    else:
                        no_progress_count += 1
                        if no_progress_count >= max_no_progress:
                            abort_reason = f"MAX_NO_PROGRESS_REACHED ({no_progress_count})"
                            break
                    await asyncio.sleep(tick_s)
        finally:
            if pointer_down:
                up_ev = {"type": "pointer_up", "forced_release": True}
                emit_event(up_ev)
                emitted.append(up_ev)
            if rec.state == SurfaceState.PLAN_EXECUTING:
                rec.transition(SurfaceState.RUNNING_BG)

        return PlanResult(
            ok=abort_reason is None,
            kind=plan["kind"],
            completed_steps=completed,
            abort_reason=abort_reason,
            last_state_diff=last_diff,
            emitted_events=emitted,
            pointer_released=True,
        )
