"""Speed & Latency Engine: Adaptive Settle, Delta Snapshots, Speculative Safety & Fast Path.

Replaces the legacy fixed 1.5 s `app_response_timeout_s` wait with event-driven
stabilization capped strictly by `runtime_config.settle_and_timing`.
"""

from __future__ import annotations

import asyncio
import re
import time
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from .policy_store import RuntimeConfig, SecurityPolicyStore


@dataclass
class SettleOutcome:
    settled: bool
    elapsed_ms: float
    reason: str  # "quiet_window" | "max_wait"
    change_events: int


class AdaptiveSettleDetector:
    """Watches AX notifications and frame-region diffs until quiet for `settle_quiet_window_ms`."""

    def __init__(self, config: RuntimeConfig) -> None:
        self.config = config

    async def wait_until_settled(
        self,
        *,
        read_change_token: Callable[[], tuple[int, float]],
    ) -> SettleOutcome:
        timing = self.config.settle_and_timing
        quiet_s = int(timing["settle_quiet_window_ms"]) / 1000.0
        max_wait_s = int(timing["settle_max_wait_ms"]) / 1000.0
        poll_s = int(timing["settle_poll_interval_ms"]) / 1000.0

        start = time.monotonic()
        last_token, last_diff = read_change_token()
        last_change_t = start
        threshold = float(timing["frame_diff_threshold"])
        changes = 0

        while True:
            now = time.monotonic()
            elapsed = now - start
            token, diff = read_change_token()
            if token != last_token or diff >= threshold:
                last_token = token
                last_change_t = now
                changes += 1
            if (now - last_change_t) >= quiet_s:
                return SettleOutcome(
                    settled=True,
                    elapsed_ms=round(elapsed * 1000.0, 2),
                    reason="quiet_window",
                    change_events=changes,
                )
            if elapsed >= max_wait_s:
                return SettleOutcome(
                    settled=False,
                    elapsed_ms=round(elapsed * 1000.0, 2),
                    reason="max_wait",
                    change_events=changes,
                )
            await asyncio.sleep(poll_s)


def compute_ax_delta(before: dict[str, Any], after: dict[str, Any]) -> dict[str, Any]:
    """Return compact post-action AX + ROI delta to eliminate re-snapshot round-trips."""
    changed_keys = []
    for k in set(before.keys()) | set(after.keys()):
        if before.get(k) != after.get(k):
            changed_keys.append(k)
    return {
        "changed_fields": sorted(changed_keys),
        "before_count": len(before),
        "after_count": len(after),
        "changed_roi": after.get("changed_roi"),
    }


class FastPathMatcher:
    """Zero-model deterministic command grammar loaded strictly from RuntimeConfig."""

    def __init__(self, config: RuntimeConfig) -> None:
        self.enabled = bool(config.fast_path_grammar["enabled"])
        self._compiled = [
            (entry["name"], re.compile(entry["pattern"], re.IGNORECASE), entry["action"])
            for entry in config.fast_path_grammar["patterns"]
        ]

    def match(self, text: str) -> dict[str, Any] | None:
        if not self.enabled:
            return None
        cleaned = text.strip()
        for name, rx, action in self._compiled:
            m = rx.match(cleaned)
            if m:
                return {"name": name, "action": action, "groups": list(m.groups())}
        return None


@dataclass
class SafetyCheckResult:
    outcome: str  # "allow" | "confirm" | "deny"
    risk: float
    reason: str
    fast_path: bool


async def speculative_safety_check(
    action_text: str,
    action_class: str,
    policy_store: SecurityPolicyStore,
    async_risk_scorer: Callable[[str], Awaitable[float]] | None = None,
) -> SafetyCheckResult:
    """Run deterministic hard-deny/confirm rules synchronously (<5ms), score risk in parallel."""
    policy = policy_store.require_verified()
    rules = policy["safety_gate_rules"]
    for pattern in rules["hard_deny_patterns"]:
        if re.search(pattern, action_text, re.IGNORECASE):
            return SafetyCheckResult("deny", 1.0, f"Matched hard-deny rule: {pattern}", fast_path=True)
    if action_class in rules["always_confirm_classes"]:
        return SafetyCheckResult(
            "confirm", 0.95, f"Action class {action_class} requires Boss confirmation.", fast_path=True
        )
    if async_risk_scorer is None:
        return SafetyCheckResult("allow", 0.0, "Passed deterministic policy checks.", fast_path=True)
    risk = float(await async_risk_scorer(action_text))
    threshold = float(rules["risk_threshold"])
    if risk >= threshold:
        return SafetyCheckResult(
            "confirm", risk, f"Risk score {risk:.2f} >= threshold {threshold:.2f}.", fast_path=False
        )
    return SafetyCheckResult("allow", risk, f"Risk score {risk:.2f} < threshold {threshold:.2f}.", fast_path=False)
