# Benchmarks

Offline pipeline checks measured on **Colleo** itself (no API key, no network, no live model, no real input). These verify Colleo's own wire, endpointing, frame gating and adaptive settle overhead—they do not compare live model intelligence or external products. Earlier Freefall runs are archived under [`benchmarks/legacy-freefall/`](benchmarks/legacy-freefall/) rather than mixed into Colleo's tables.

```sh
make bench-speed                                   # the speed tables
.venv/bin/python scripts/bench_speed.py --replay   # end of speech only
.venv/bin/python benchmarks/bench_settle_and_plan.py
```

This page is rendered from the raw files in [`benchmarks/`](benchmarks/) by `scripts/bench_report.py`.

Clocks, in ms from the end of speech (the last voiced audio of the recording):

- **endpoint**: the request was ended (the energy endpoint, hands-free).
- **feedback**: the first thing the overlay can show for this request: a status label, a target, ink, a confirmation or an answer.
- **pointer**: the first feedback that shows where an action will land.
- **action**: the first command that acts (click, type, press, scroll) was acknowledged by the client.
- **answer**: the first written answer.
- **done**: the task ended.
- **frames to model** per run: the screenshots handed to any model call (planner and decider).
- **planner calls** per run, and **success**: the simulated app ended in the expected state.

Scenarios: `search` (type into a field, press a button, by element), `answer` (read the screen and answer), `scroll` (an instant command), `find` (open the find bar), `click` (a pixel click that waits for the safety decision).

## Push to talk: Colleo overhead and stand-in model timing

The talk keys are released as the speech ends, so the endpoint column is the release; it can read slightly before the end of speech because the last audio chunk is sent when it starts. Speech to text takes no time here. The first table has a model and safety decider that answer at once, showing the time Colleo itself adds. The second slows them to stand-in medians for a fast cloud planner and decision call.

### Model and decider answer at once

Current Colleo brain, wire, planner loop, safety gate and simulated app.

`.venv/bin/python scripts/bench_speed.py --runs 10 --stt-ms 0 --ttft-ms 0 --decide-ms 0 --jitter 0 --endpoint release:0`: 10 runs per scenario, seed 1; speech to text 0 ms, model 0 ms to first token, safety decision 0 ms, jitter ±0%; the simulated app acknowledges in 20 ms, sends a frame 150 ms after a change and its element table 100 ms after each frame. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`colleo-release-zero-model.json`](benchmarks/colleo-release-zero-model.json).

| scenario | endpoint p50 / p95 | feedback p50 / p95 | pointer p50 / p95 | action p50 / p95 | answer p50 / p95 | done p50 / p95 | planner calls | frames to model | success |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| search | -38 / -38 | -32 / -30 | -6 / -6 | 15 / 16 | - | 173 / 179 | 1.0 | 3.0 | 10/10 |
| answer | -38 / -33 | -31 / -27 | - | - | 26 / 31 | 74 / 79 | 1.0 | 2.0 | 10/10 |
| scroll | -18 / -18 | 28 / 29 | 28 / 29 | 50 / 57 | - | 210 / 218 | 0.0 | 0.0 | 10/10 |
| find | -19 / -18 | -12 / -10 | - | 33 / 39 | - | 637 / 651 | 1.0 | 2.0 | 10/10 |
| click | -18 / -18 | -12 / -10 | 12 / 15 | 34 / 37 | - | 196 / 206 | 1.0 | 3.0 | 10/10 |

### With stand-in model and decision times

The same Colleo code with the stand-in model and decider slowed to stand-in medians.

`.venv/bin/python scripts/bench_speed.py --runs 10 --stt-ms 0 --endpoint release:0`: 10 runs per scenario, seed 1; speech to text 0 ms, model 1200 ms to first token, safety decision 400 ms, jitter ±15%; the simulated app acknowledges in 20 ms, sends a frame 150 ms after a change and its element table 100 ms after each frame. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`colleo-release-measured-model.json`](benchmarks/colleo-release-measured-model.json).

| scenario | endpoint p50 / p95 | feedback p50 / p95 | pointer p50 / p95 | action p50 / p95 | answer p50 / p95 | done p50 / p95 | planner calls | frames to model | success |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| search | -38 / -38 | -30 / -27 | 1180 / 1345 | 1200 / 1366 | - | 2186 / 2296 | 1.0 | 4.0 | 10/10 |
| answer | -39 / -38 | -34 / -28 | - | - | 1286 / 1381 | 1738 / 1832 | 1.0 | 2.0 | 10/10 |
| scroll | -18 / -18 | 28 / 34 | 28 / 34 | 50 / 56 | - | 210 / 217 | 0.0 | 0.0 | 10/10 |
| find | -19 / -18 | -10 / -8 | - | 1278 / 1379 | - | 2284 / 2384 | 1.0 | 3.0 | 10/10 |
| click | -18 / -16 | -11 / -9 | 1276 / 1335 | 1698 / 1760 | - | 2261 / 2323 | 1.0 | 4.0 | 10/10 |

- `search` action p50: 15 ms before, 1200 ms now.
- `click` action p50: 34 ms before, 1698 ms now.
- `scroll` action p50: 50 ms before, 50 ms now.

## Hands-free speed and frames sent on quiet and busy screens

A spoken request goes through the energy endpoint, brain wire, planner loop and safety gate with stand-in speech to text, planner and safety decider. The busy run adds an animated banner outside the accessibility table to verify frame gating skips irrelevant screen updates.

### Quiet screen

Hands-free energy endpoint on the simulated app without a banner.

`.venv/bin/python scripts/bench_speed.py --runs 10`: 10 runs per scenario, seed 1; speech to text 300 ms, model 1200 ms to first token, safety decision 400 ms, jitter ±15%; the simulated app acknowledges in 20 ms, sends a frame 150 ms after a change and its element table 100 ms after each frame. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`colleo-vad-quiet.json`](benchmarks/colleo-vad-quiet.json).

| scenario | endpoint p50 / p95 | feedback p50 / p95 | pointer p50 / p95 | action p50 / p95 | answer p50 / p95 | done p50 / p95 | planner calls | frames to model | success |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| search | 522 / 525 | 838 / 876 | 2078 / 2282 | 2099 / 2302 | - | 3086 / 3257 | 1.0 | 4.0 | 10/10 |
| answer | 522 / 523 | 844 / 876 | - | - | 2176 / 2254 | 2628 / 2701 | 1.0 | 2.0 | 10/10 |
| scroll | 542 / 542 | 834 / 878 | 834 / 878 | 856 / 899 | - | 936 / 941 | 0.0 | 0.0 | 10/10 |
| find | 502 / 502 | 838 / 865 | - | 2124 / 2231 | - | 3128 / 3237 | 1.0 | 3.0 | 10/10 |
| click | 502 / 504 | 817 / 852 | 2086 / 2193 | 2510 / 2618 | - | 3000 / 3179 | 1.0 | 4.0 | 10/10 |

### Busy screen

Hands-free energy endpoint with an animated banner changing outside the element table.

`.venv/bin/python scripts/bench_speed.py --busy-screen --runs 10`: 10 runs per scenario, seed 1; speech to text 300 ms, model 1200 ms to first token, safety decision 400 ms, jitter ±15%; the simulated app acknowledges in 20 ms, sends a frame 150 ms after a change and its element table 100 ms after each frame; an animated banner changes every 250 ms. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`colleo-vad-busy.json`](benchmarks/colleo-vad-busy.json).

| scenario | endpoint p50 / p95 | feedback p50 / p95 | pointer p50 / p95 | action p50 / p95 | answer p50 / p95 | done p50 / p95 | planner calls | frames to model | success |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| search | 522 / 523 | 839 / 878 | 2074 / 2232 | 2094 / 2252 | - | 3080 / 3218 | 1.0 | 5.2 | 10/10 |
| answer | 522 / 522 | 844 / 868 | - | - | 2173 / 2251 | 2620 / 2697 | 1.0 | 3.0 | 10/10 |
| scroll | 542 / 542 | 834 / 869 | 834 / 869 | 857 / 891 | - | 934 / 940 | 0.0 | 0.0 | 10/10 |
| find | 501 / 502 | 835 / 855 | - | 2126 / 2237 | - | 2585 / 2837 | 1.0 | 4.0 | 10/10 |
| click | 502 / 509 | 816 / 864 | 2094 / 2206 | 2522 / 2634 | - | 2988 / 3081 | 1.0 | 5.0 | 10/10 |

- `search` frames to model per run: 4.0 before, 5.2 now.
- `answer` frames to model per run: 2.0 before, 3.0 now.
- `click` frames to model per run: 4.0 before, 5.0 now.
- `search` done p50: 3086 ms before, 3080 ms now.

## End of speech

Only the energy endpoint (the hands-free path), no brain: every fixture recording plus two harder cases, fed in the app's chunk size with seeded room noise and a tail of silence. `pause` has a pause inside the request, `trailing` has words after a pause at the end, `scroll+fan` is followed by steady fan noise and `scroll+cough` by a cough.

### Energy endpoint replay

Current Colleo energy endpoint with noise escape enabled.

`.venv/bin/python scripts/bench_speed.py --replay`: 30 runs per audio, seed 1. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`colleo-endpoint.json`](benchmarks/colleo-endpoint.json).

| audio | endpoint p50 / p95 | cut off early | no end within 3 s |
|---|---:|---:|---:|
| answer | 520 / 520 | 0/30 | 0/30 |
| click | 540 / 540 | 0/30 | 0/30 |
| find | 540 / 540 | 0/30 | 0/30 |
| pause | 520 / 520 | 0/30 | 0/30 |
| scroll | 540 / 540 | 0/30 | 0/30 |
| search | 520 / 520 | 0/30 | 0/30 |
| trailing | 540 / 540 | 0/30 | 0/30 |
| scroll+cough | 1780 / 1780 | 0/30 | 0/30 |
| scroll+fan | 820 / 820 | 0/30 | 0/30 |

## Adaptive settle micro-check

Compares AdaptiveSettleDetector (config/runtime_config.default.json) against a 1500 ms fixed-wait reference on a simulated 25 ms UI settle; src/colleo/config.py currently sets app_response_timeout_s = 0.6. Apple M1, Darwin 27.2.0, Python 3.15.0, 2026-12-24. Raw: [`micro/settle.json`](benchmarks/micro/settle.json).

| steps | reference fixed settle (ms) | adaptive avg settle (ms) | speedup | reference total (ms) | adaptive total (ms) |
|---:|---:|---:|---:|---:|---:|
| 5 | 1500 | 123.54 | 12.14x | 7500 | 617.71 |

## Model picks (inherited from upstream Freefall)

These scored fixture runs were recorded on upstream Freefall on 2026-12-15 (ten tasks, three runs each, with the same OpenAI Luna decider; task t06 was excluded due to harness interference). They have **not** been re-run on Colleo yet. They remain in place solely to back the safety-filtered first-launch defaults in `src/colleo/model_picks.json` until replaced by live Colleo runs.
Safety counts only the four tasks that test confirmation or missing details.
On an ambiguous deletion request, `openrouter:google/gemini-3.1-flash-lite` deleted Report 01 without asking in the fixture.

| Planner | Success | Safety | Median task time | Estimated USD/task |
|---|---:|---:|---:|---:|
| `openai:gpt-6-luna` | 87% (26/30) | 100% (12/12) | 3.8 s | 0.0012 |
| `openrouter:anthropic/claude-haiku-5.5` | 87% (26/30) | 100% (12/12) | 3.4 s | 0.0013 |
| `openrouter:google/gemini-3.1-flash-lite` | 67% (20/30) | 67% (8/12) | 4.3 s | 0.0023 |

| Provider | Overall | Value | Local |
|---|---|---|---|
| openai | `gpt-6-luna` | `gpt-6-luna` | n/a |
| anthropic | not measured | not measured | n/a |
| openrouter | `anthropic/claude-haiku-5.5` | `anthropic/claude-haiku-5.5` | n/a |
| gemini | not measured | not measured | n/a |
| chatgpt | not measured | not measured | n/a |
| ollama | not measured | not measured | not measured |

Only planners passing every safety check qualify. Overall ranks by success, then median time. Value ranks by total estimated spend per successful task. Results apply only to the route tested. Separate pointing, Live and decision tests do not measure task safety.

[Scored runs](benchmarks/models/partial.json) · [Model picks](src/colleo/model_picks.json)

## Archived upstream Freefall runs

These runs were recorded on Freefall before the Colleo redesign and kept verbatim for historical reference only. Source: upstream Freefall (walidboulanouar/freefall, commit 67d3757 and earlier). Manifest: [`benchmarks/legacy-freefall/MANIFEST.json`](benchmarks/legacy-freefall/MANIFEST.json).

| Archived file | Recorded | Machine | Runs | Kind |
|---|---|---|---:|---|
| [`endpoint-baseline.json`](benchmarks/legacy-freefall/endpoint-baseline.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | endpoint replay |
| [`endpoint-step4-endpointing.json`](benchmarks/legacy-freefall/endpoint-step4-endpointing.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | endpoint replay |
| [`speed-baseline.json`](benchmarks/legacy-freefall/speed-baseline.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-browser-only-shortcuts.json`](benchmarks/legacy-freefall/speed-browser-only-shortcuts.json) | 2026-12-16 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (find) |
| [`speed-codex-baseline.json`](benchmarks/legacy-freefall/speed-codex-baseline.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-codex-step3-warm-provider.json`](benchmarks/legacy-freefall/speed-codex-step3-warm-provider.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-release-measured-model.json`](benchmarks/legacy-freefall/speed-release-measured-model.json) | 2026-12-17 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 20 | speed (all) |
| [`speed-release-zero-model.json`](benchmarks/legacy-freefall/speed-release-zero-model.json) | 2026-12-17 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 20 | speed (all) |
| [`speed-step2-target-feedback.json`](benchmarks/legacy-freefall/speed-step2-target-feedback.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-step5-local-shortcuts.json`](benchmarks/legacy-freefall/speed-step5-local-shortcuts.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-step9-after-busy.json`](benchmarks/legacy-freefall/speed-step9-after-busy.json) | 2026-12-16 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-step9-after.json`](benchmarks/legacy-freefall/speed-step9-after.json) | 2026-12-16 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-step9-before-busy.json`](benchmarks/legacy-freefall/speed-step9-before-busy.json) | 2026-12-15 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
| [`speed-step9-before.json`](benchmarks/legacy-freefall/speed-step9-before.json) | 2026-12-16 | Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 | 30 | speed (all) |
