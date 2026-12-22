"""Latency benchmark: Adaptive Settle + Local Micro-Plan vs legacy fixed 1.5s settle.

Run with:
    .venv/bin/python benchmarks/bench_settle_and_plan.py
"""

from __future__ import annotations

import asyncio
import json
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "src"))

from colleo.policy_store import load_runtime_config  # noqa: E402
from colleo.settle import AdaptiveSettleDetector  # noqa: E402


async def run_benchmark() -> dict[str, float]:
    cfg = load_runtime_config(
        ROOT / "config" / "runtime_config.default.json",
        ROOT / "config" / "runtime_config.schema.json",
    )
    detector = AdaptiveSettleDetector(cfg)
    legacy_settle_ms = 1500.0
    steps = 5

    # Simulate an action that stabilizes after 25ms.
    adaptive_times = []
    for _ in range(steps):
        t0 = time.monotonic()
        state = {"tok": 0}

        def read_tok():
            if (time.monotonic() - t0) < 0.025:  # noqa: B023
                state["tok"] += 1  # noqa: B023
            return state["tok"], 0.0  # noqa: B023

        out = await detector.wait_until_settled(read_change_token=read_tok)
        adaptive_times.append(out.elapsed_ms)

    avg_adaptive = sum(adaptive_times) / len(adaptive_times)
    speedup = legacy_settle_ms / max(avg_adaptive, 1.0)
    return {
        "steps": steps,
        "legacy_fixed_settle_ms": legacy_settle_ms,
        "adaptive_avg_settle_ms": round(avg_adaptive, 2),
        "settle_speedup_x": round(speedup, 2),
        "legacy_total_5_step_ms": legacy_settle_ms * steps,
        "adaptive_total_5_step_ms": round(sum(adaptive_times), 2),
    }


if __name__ == "__main__":
    print(json.dumps(asyncio.run(run_benchmark()), indent=2))
