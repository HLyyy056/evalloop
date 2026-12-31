# Real-World MoonBit Optimization Case Study (End-to-End `exec-aba --order abba`)

> **Workload**: Pure-MoonBit 1.0 structured telemetry CSV parser (`benchmarks/real_case_study/workload/main.mbt`, 6,000 rows × 40 passes = **240,000 parsed records** per run).
> **Harness**: Real compiled native `evalloop exec-aba --order abba --blocks 10 --warmup 2 --check-stdout-match --run-dir ...` (10 counterbalanced `AB/BA` blocks so exact Wilcoxon `p_min = 2/2^10 = 0.00195` clears FWER alpha-spending across consecutive trials; zero simulated metrics).
> **Host**: `Darwin arm64` · **WAL Integrity**: `True` (`16` hash-chained entries, tip `e4ddf9f300eae230…`).

---

## Measured Experiment Ledger

| Round | Candidate (`track`) | Baseline Median | Candidate Median | ABBA Rel Gain (Block Gain CI) | Wilcoxon p-value | Stdout SHA-256 Match | Three-Layer Verdict (`stat` / `contract` / `final`) |
|---|---|---:|---:|---:|---:|---|---|
| **1** | `h-01-broken-fast` (`quick_hacks`) | 105.44 ms | 62.25 ms | +40.82% ([+42.61, +43.73] ms) | 0.0020 | **MISMATCH** (`bbc8b588c2e88418` ≠ `2dc317bc12e3fa5a`) | `AccuracyFailed` / `NotApplicable` / **`Revert`** |
| **2** | `h-02-noisy-noop` (`quick_hacks`) | 105.70 ms | 102.86 ms | +2.51% ([+1.46, +3.57] ms) | 0.0020 | Match (`bbc8b588c2e88418`) | `NoGain` / `NotApplicable` / **`Revert`** → **Track Locked** |
| **3** | `h-03-zero-alloc-scan` (`zero_alloc_scanner`) | 107.13 ms | 14.08 ms | **+86.86%** ([+91.92, +97.28] ms) | **0.0020** | **Exact Match** (`bbc8b588c2e88418`) | `Promote` / `Satisfied` / **`Promote`** → **`GoalReached`** |

---

## Key Safeguards Demonstrated on Live CPU Execution

1. **Silent Correctness Bug Caught Despite Exit Code 0 (`h-01-broken-fast`)**:
   Skipping odd rows made the binary ~2× faster while still returning exit code `0`. Because `exec-aba --check-stdout-match` hashes every measured run's stdout via SHA-256, it marked `accuracy_status = Failed` and emitted `final_decision = Revert`, preventing a corrupted fast path from ever promoting.
2. **Cosmetic Refactor Rejected + Automatic Track Lock (`h-02-noisy-noop`)**:
   Pre-sizing the temporary array preserved bit-exact output (`Passed`) across 10 counterbalanced `AB/BA` blocks but its `+2.51%` shift fell below the configured `min_rel_gain = 3%` threshold (`NoGain`). EvalLoop reverted the candidate and wrote `TrackLocked` into the WAL after 2 consecutive failures on `quick_hacks`, forcing the next proposal onto a fresh track (`zero_alloc_scanner`; locks subsequently reset once `best-1` promotes).
3. **Genuine Zero-Allocation Speedup Verified & Recorded Natively (`h-03-zero-alloc-scan`)**:
   Replacing `split()` / `trim().to_owned()` heap allocations with an inline single-pass `code_unit_at` scanner cut median runtime from **107.13 ms** down to **14.08 ms** (**+86.86%** latency reduction, exact Wilcoxon `p = 0.0020`) with a bit-identical FNV-1a checksum (`bbc8b588c2e88418…`). Settled natively into `artifacts/session.wal.jsonl` as an `AbbaEvalCompleted` record with zero A-B-A/ABBA verdict split.

---

## Preserved Artifacts & One-Command Reproduction

- Real hash-chained WAL: [`artifacts/session.wal.jsonl`](artifacts/session.wal.jsonl)
- Real EvalLoop Markdown diagnostic report: [`artifacts/report.md`](artifacts/report.md)
- Real EvalLoop self-contained HTML report: [`artifacts/report.html`](artifacts/report.html)
- Real pure-MoonBit SVG trajectory chart: [`artifacts/trajectory.svg`](artifacts/trajectory.svg)
- Reproduce end-to-end on your own machine (live timings are non-deterministic; output goes to git-ignored `benchmarks/real_case_study/rerun/`, leaving this archive untouched):

```bash
bash benchmarks/real_case_study/run_case_study.sh
```
