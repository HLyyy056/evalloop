#!/usr/bin/env bash
# Reproducible Real MoonBit 1.0 Optimization Case Study
# Runs the real compiled `evalloop exec-aba --order abba --check-stdout-match`
# against a real pure-MoonBit telemetry CSV parser hotspot across 4 modes:
#   baseline -> broken_fast (caught!) -> noisy_noop (NoGain + TrackLock!) -> optimized (Promote!)
set -euo pipefail

export PATH="$HOME/.moon/bin:$PATH"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CS_DIR="$ROOT_DIR/benchmarks/real_case_study"
WL_DIR="$CS_DIR/workload"
# Live reruns write to a git-ignored directory by default so the archived
# artifacts/ and CASE_STUDY.md in the repository are never overwritten.
# Override with: OUT_DIR=<dir> bash run_case_study.sh   (or pass <dir> as $1)
# To deliberately regenerate the archive: OUT_DIR="$CS_DIR" bash run_case_study.sh
OUT_DIR="${1:-${OUT_DIR:-$CS_DIR/rerun}}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
ART_DIR="$OUT_DIR/artifacts"
EV_BIN="$ROOT_DIR/_build/native/release/build/cmd/evalloop/evalloop.exe"
WL_BIN="$WL_DIR/_build/native/release/build/case_study_workload.exe"

echo "==> 1. Building EvalLoop CLI and pure-MoonBit CSV parser workload (native release)"
(cd "$ROOT_DIR" && moon build --deny-warn --target native --release cmd/evalloop >/dev/null)
(cd "$WL_DIR" && moon build --deny-warn --target native --release >/dev/null)

rm -rf "$ART_DIR"
mkdir -p "$ART_DIR"

ROWS=6000
PASSES=40
CMD_BASE="$WL_BIN --mode baseline --rows $ROWS --passes $PASSES"
CMD_BROKEN="$WL_BIN --mode broken_fast --rows $ROWS --passes $PASSES"
CMD_NOOP="$WL_BIN --mode noisy_noop --rows $ROWS --passes $PASSES"
CMD_OPT="$WL_BIN --mode optimized --rows $ROWS --passes $PASSES"

echo "==> 2. Calibrating live baseline wall-clock latency (6 warm runs)"
python3 - "$CMD_BASE" "$ART_DIR" <<'PY'
import json, shlex, statistics, subprocess, sys, time
from pathlib import Path

cmd = shlex.split(sys.argv[1])
art_dir = Path(sys.argv[2])

# 2 unrecorded warmups
for _ in range(2):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)

samples = []
for _ in range(6):
    t0 = time.perf_counter()
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
    samples.append(round((time.perf_counter() - t0) * 1000.0, 3))

med = statistics.median(samples)
goal = round(med * 0.50, 2)  # Target: >= 50% latency reduction

(art_dir / "baseline_samples.json").write_text(
    json.dumps({"csv_telemetry_parse": samples}, indent=2) + "\n", encoding="utf-8"
)
cfg = {
    "session_id": "moonbit-csv-parser-case-study",
    "title": "Pure-MoonBit Telemetry CSV Parser Optimization (Real Native ABBA)",
    "description": "End-to-end optimization of a 240k-row pure-MoonBit telemetry parser verified via counterbalanced ABBA + SHA-256 stdout matching",
    "direction": "LowerIsBetter",
    "goal_metric": goal,
    "max_evals": 10,
    "max_fix_attempts": 0,
    "aba": {
        "direction": "LowerIsBetter",
        "max_drift_ratio": 0.08,
        "noise_multiplier": 2.0,
        "min_abs_gain": 0.0,
        "min_rel_gain": 0.03,
        "max_regression_ratio": 0.02,
        "alpha": 0.05,
        "require_significance": True,
        "bootstrap_resamples": 1000,
        "seed": "202612",
        "min_samples_per_window": 3,
    },
    "gate": {
        "tracks": [
            {"name": "quick_hacks", "max_proposals": 4, "max_consecutive_failures": 2},
            {"name": "zero_alloc_scanner", "max_proposals": 4, "max_consecutive_failures": 2},
        ],
        "global_proposal_budget": 8,
        "top_bottlenecks": ["heap_alloc_ms", "split_overhead_ms"],
        "allowed_files": ["benchmarks/real_case_study/workload/main.mbt"],
        "param_schemas": [
            {
                "name": "strategy",
                "required": True,
                "spec": [
                    "EnumSet",
                    {"allowed": ["skip_odd_shortcut", "prealloc_vec", "single_pass_code_unit"]},
                ],
            }
        ],
        "strict_params": True,
        "permanent_blacklist": [],
    },
    "cases": [
        {
            "case_id": "csv_telemetry_parse",
            "weight": 1.0,
            "role": "Primary",
            "max_regression_ratio": 0.02,
        }
    ],
}
(art_dir / "seed_config.json").write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
print(f"Baseline median={med:.2f} ms, samples={samples}, goal_metric={goal:.2f} ms")
PY

"$EV_BIN" init --run-dir "$ART_DIR" --config "$ART_DIR/seed_config.json" >/dev/null
"$EV_BIN" calibrate --run-dir "$ART_DIR" --snapshot base-0 --samples "$ART_DIR/baseline_samples.json" --bottlenecks heap_alloc_ms,split_overhead_ms >/dev/null

echo "==> 3. Candidate 1 (broken_fast): ~2x faster exit-0 bug -> caught by --check-stdout-match"
cat > "$ART_DIR/hyp1.json" <<'JSON'
{
  "hypothesis_id": "h-01-broken-fast",
  "track": "quick_hacks",
  "title": "Skip odd rows shortcut (buggy fast candidate)",
  "mechanism": "Skips half the input records while exiting with status 0",
  "target_metric": "heap_alloc_ms",
  "params": { "strategy": ["Text", "skip_odd_shortcut"] },
  "target_files": ["benchmarks/real_case_study/workload/main.mbt"],
  "patch_content": "fn parse_broken_fast(data) { if idx % 2 == 1 { continue } }",
  "falsification": {
    "expected_direction": "LowerIsBetter",
    "min_expected_rel_gain": 0.10,
    "falsify_if": "stdout checksum diverges or gain < 10%",
    "guard_invariants": ["bit_exact_stdout_checksum"]
  }
}
JSON
"$EV_BIN" propose --run-dir "$ART_DIR" --hypothesis "$ART_DIR/hyp1.json" >/dev/null
"$EV_BIN" start-eval --run-dir "$ART_DIR" --job-id job-broken-fast >/dev/null
"$EV_BIN" exec-aba \
  --cmd-a "$CMD_BASE" \
  --cmd-b "$CMD_BROKEN" \
  --blocks 10 \
  --warmup 2 \
  --order abba \
  --check-stdout-match \
  --source-files "$WL_DIR/main.mbt" \
  --run-dir "$ART_DIR" \
  --case-id csv_telemetry_parse \
  --job-id job-broken-fast \
  --domain moonbit-parser \
  --tags csv,correctness-guard > "$ART_DIR/exec_01_broken_fast.json"

echo "==> 4. Candidate 2 (noisy_noop): cosmetic pre-sized array -> ABBA NoGain + TrackLock"
cat > "$ART_DIR/hyp2.json" <<'JSON'
{
  "hypothesis_id": "h-02-noisy-noop",
  "track": "quick_hacks",
  "title": "Cosmetic Array(capacity=5) wrapper (retains split allocations)",
  "mechanism": "Pre-sizes line column array while keeping split/trim string allocations",
  "target_metric": "heap_alloc_ms",
  "params": { "strategy": ["Text", "prealloc_vec"] },
  "target_files": ["benchmarks/real_case_study/workload/main.mbt"],
  "patch_content": "fn parse_noisy_noop(data) { Array(capacity=5) }",
  "falsification": {
    "expected_direction": "LowerIsBetter",
    "min_expected_rel_gain": 0.05,
    "falsify_if": "ABBA Wilcoxon shows < 5% gain or p >= alpha",
    "guard_invariants": ["bit_exact_stdout_checksum"]
  }
}
JSON
"$EV_BIN" propose --run-dir "$ART_DIR" --hypothesis "$ART_DIR/hyp2.json" >/dev/null
"$EV_BIN" start-eval --run-dir "$ART_DIR" --job-id job-noisy-noop >/dev/null
"$EV_BIN" exec-aba \
  --cmd-a "$CMD_BASE" \
  --cmd-b "$CMD_NOOP" \
  --blocks 10 \
  --warmup 2 \
  --order abba \
  --check-stdout-match \
  --source-files "$WL_DIR/main.mbt" \
  --run-dir "$ART_DIR" \
  --case-id csv_telemetry_parse \
  --job-id job-noisy-noop \
  --domain moonbit-parser \
  --tags csv,no-op > "$ART_DIR/exec_02_noisy_noop.json"

echo "==> 5. Candidate 3 (optimized): zero-alloc single-pass code_unit_at scanner -> Promote!"
cat > "$ART_DIR/hyp3.json" <<'JSON'
{
  "hypothesis_id": "h-03-zero-alloc-scan",
  "track": "zero_alloc_scanner",
  "title": "Zero-allocation single-pass UTF-16 code-unit scanner",
  "mechanism": "Eliminates split/trim/Array heap allocations via inline ASCII digit scanning",
  "target_metric": "heap_alloc_ms",
  "params": { "strategy": ["Text", "single_pass_code_unit"] },
  "target_files": ["benchmarks/real_case_study/workload/main.mbt"],
  "patch_content": "fn parse_optimized(data) { code_unit_at single-pass inline parser }",
  "falsification": {
    "expected_direction": "LowerIsBetter",
    "min_expected_rel_gain": 0.25,
    "falsify_if": "stdout checksum diverges or ABBA speedup < 25%",
    "guard_invariants": ["bit_exact_stdout_checksum"]
  }
}
JSON
"$EV_BIN" propose --run-dir "$ART_DIR" --hypothesis "$ART_DIR/hyp3.json" >/dev/null
"$EV_BIN" start-eval --run-dir "$ART_DIR" --job-id job-zero-alloc >/dev/null
"$EV_BIN" exec-aba \
  --cmd-a "$CMD_BASE" \
  --cmd-b "$CMD_OPT" \
  --blocks 10 \
  --warmup 2 \
  --order abba \
  --check-stdout-match \
  --source-files "$WL_DIR/main.mbt" \
  --run-dir "$ART_DIR" \
  --case-id csv_telemetry_parse \
  --job-id job-zero-alloc \
  --domain moonbit-parser \
  --tags csv,zero-alloc,moonbit > "$ART_DIR/exec_03_optimized.json"

echo "==> 6. Exporting real Markdown/HTML/SVG diagnostic reports & CASE_STUDY.md"
"$EV_BIN" report --run-dir "$ART_DIR" --format md --out "$ART_DIR/report.md" >/dev/null
"$EV_BIN" report --run-dir "$ART_DIR" --format html --out "$ART_DIR/report.html" >/dev/null
"$EV_BIN" report --run-dir "$ART_DIR" --format svg --theme light --out "$ART_DIR/trajectory.svg" >/dev/null
"$EV_BIN" status --run-dir "$ART_DIR" > "$ART_DIR/final_status.json"

python3 - "$ART_DIR" "$OUT_DIR/CASE_STUDY.md" <<'PY'
import json, platform, sys
from pathlib import Path

art = Path(sys.argv[1])
out_md = Path(sys.argv[2])

e1 = json.loads((art / "exec_01_broken_fast.json").read_text(encoding="utf-8"))
e2 = json.loads((art / "exec_02_noisy_noop.json").read_text(encoding="utf-8"))
e3 = json.loads((art / "exec_03_optimized.json").read_text(encoding="utf-8"))
st_wrap = json.loads((art / "final_status.json").read_text(encoding="utf-8"))
st = st_wrap["status"]
diag = st_wrap["diagnostics"]

def fmt_dec(d):
    return d if isinstance(d, str) else f"{d[0]}"

def fmt_stat(s):
    return s if isinstance(s, str) else f"{s[0]}"

def row_info(e):
    ir = e["interleaved_result"]
    bg = ir["bootstrap_gain"]
    return {
        "base_med": ir["baseline_median"],
        "cand_med": ir["candidate_median"],
        "rel_gain": ir["rel_gain"] * 100.0,
        "p_val": ir["wilcoxon_p_value"],
        "ci_lo": bg["low"],
        "ci_hi": bg["high"],
        "acc": e["accuracy_status"],
        "stdout_ok": e["stdout_matched"],
        "stat_v": fmt_stat(e["statistical_verdict"]),
        "contract": fmt_dec(e["contract_outcome"]),
        "final": fmt_dec(e["final_decision"]),
        "base_hash": e.get("baseline_stdout_hash", "")[:16],
        "cand_hash": e.get("candidate_stdout_hash", "")[:16],
    }

r1, r2, r3 = row_info(e1), row_info(e2), row_info(e3)

assert r1["acc"] == "Failed" and r1["final"] == "Revert", f"Expected broken_fast caught: {r1}"
assert r2["acc"] == "Passed" and r2["final"] == "Revert", f"Expected noisy_noop reverted: {r2}"
assert r3["acc"] == "Passed" and r3["final"] == "Promote", f"Expected optimized promoted: {r3}"
assert st["promotions_count"] == 1 and st["reversions_count"] == 2
assert diag["wal_integrity_ok"] is True

md = f"""# Real-World MoonBit Optimization Case Study (End-to-End `exec-aba --order abba`)

> **Workload**: Pure-MoonBit 1.0 structured telemetry CSV parser (`benchmarks/real_case_study/workload/main.mbt`, 6,000 rows × 40 passes = **240,000 parsed records** per run).
> **Harness**: Real compiled native `evalloop exec-aba --order abba --blocks 10 --warmup 2 --check-stdout-match --run-dir ...` (10 counterbalanced `AB/BA` blocks so exact Wilcoxon `p_min = 2/2^10 = 0.00195` clears FWER alpha-spending across consecutive trials; zero simulated metrics).
> **Host**: `{platform.system()} {platform.machine()}` · **WAL Integrity**: `{diag['wal_integrity_ok']}` (`{st['wal_entries']}` hash-chained entries, tip `{st['wal_tip_hash'][:16]}…`).

---

## Measured Experiment Ledger

| Round | Candidate (`track`) | Baseline Median | Candidate Median | ABBA Rel Gain (Block Gain CI) | Wilcoxon p-value | Stdout SHA-256 Match | Three-Layer Verdict (`stat` / `contract` / `final`) |
|---|---|---:|---:|---:|---:|---|---|
| **1** | `h-01-broken-fast` (`quick_hacks`) | {r1['base_med']:.2f} ms | {r1['cand_med']:.2f} ms | {r1['rel_gain']:+.2f}% ([{r1['ci_lo']:+.2f}, {r1['ci_hi']:+.2f}] ms) | {r1['p_val']:.4f} | **MISMATCH** (`{r1['base_hash']}` ≠ `{r1['cand_hash']}`) | `{r1['stat_v']}` / `{r1['contract']}` / **`{r1['final']}`** |
| **2** | `h-02-noisy-noop` (`quick_hacks`) | {r2['base_med']:.2f} ms | {r2['cand_med']:.2f} ms | {r2['rel_gain']:+.2f}% ([{r2['ci_lo']:+.2f}, {r2['ci_hi']:+.2f}] ms) | {r2['p_val']:.4f} | Match (`{r2['cand_hash']}`) | `{r2['stat_v']}` / `{r2['contract']}` / **`{r2['final']}`** → **Track Locked** |
| **3** | `h-03-zero-alloc-scan` (`zero_alloc_scanner`) | {r3['base_med']:.2f} ms | {r3['cand_med']:.2f} ms | **{r3['rel_gain']:+.2f}%** ([{r3['ci_lo']:+.2f}, {r3['ci_hi']:+.2f}] ms) | **{r3['p_val']:.4f}** | **Exact Match** (`{r3['cand_hash']}`) | `{r3['stat_v']}` / `{r3['contract']}` / **`{r3['final']}`** → **`{st['halt_kind']}`** |

---

## Key Safeguards Demonstrated on Live CPU Execution

1. **Silent Correctness Bug Caught Despite Exit Code 0 (`h-01-broken-fast`)**:
   Skipping odd rows made the binary ~2× faster while still returning exit code `0`. Because `exec-aba --check-stdout-match` hashes every measured run's stdout via SHA-256, it marked `accuracy_status = Failed` and emitted `final_decision = Revert`, preventing a corrupted fast path from ever promoting.
2. **Cosmetic Refactor Rejected + Automatic Track Lock (`h-02-noisy-noop`)**:
   Pre-sizing the temporary array preserved bit-exact output (`Passed`) across 10 counterbalanced `AB/BA` blocks but its `{r2['rel_gain']:+.2f}%` shift fell below the configured `min_rel_gain = 3%` threshold (`NoGain`). EvalLoop reverted the candidate and wrote `TrackLocked` into the WAL after 2 consecutive failures on `quick_hacks`, forcing the next proposal onto a fresh track (`zero_alloc_scanner`; locks subsequently reset once `best-1` promotes).
3. **Genuine Zero-Allocation Speedup Verified & Recorded Natively (`h-03-zero-alloc-scan`)**:
   Replacing `split()` / `trim().to_owned()` heap allocations with an inline single-pass `code_unit_at` scanner cut median runtime from **{r3['base_med']:.2f} ms** down to **{r3['cand_med']:.2f} ms** (**{r3['rel_gain']:+.2f}%** latency reduction, exact Wilcoxon `p = {r3['p_val']:.4f}`) with a bit-identical FNV-1a checksum (`{r3['cand_hash']}…`). Settled natively into `artifacts/session.wal.jsonl` as an `AbbaEvalCompleted` record with zero A-B-A/ABBA verdict split.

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
"""
out_md.write_text(md, encoding="utf-8")
print(f"Case study PASSED! Wrote {out_md}")
print(f"  Round 1 (broken_fast): {r1['base_med']:.2f} -> {r1['cand_med']:.2f} ms | acc={r1['acc']} | final={r1['final']}")
print(f"  Round 2 (noisy_noop) : {r2['base_med']:.2f} -> {r2['cand_med']:.2f} ms | acc={r2['acc']} | final={r2['final']}")
print(f"  Round 3 (optimized)  : {r3['base_med']:.2f} -> {r3['cand_med']:.2f} ms | acc={r3['acc']} | final={r3['final']} ({r3['rel_gain']:+.2f}%)")
PY
