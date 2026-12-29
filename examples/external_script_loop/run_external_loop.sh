#!/usr/bin/env bash
# Generic Multi-Case External Script Integration Template (works with Python / Node / Rust / Go / Shell / Kernel runners)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$ROOT_DIR/_build/native/release/build/cmd/evalloop/evalloop.exe"

if [[ ! -x "$BIN" ]]; then
  (cd "$ROOT_DIR" && moon build --deny-warn --target native --release cmd/evalloop)
fi

if [[ -n "${1:-}" ]]; then
  RUN_DIR="$1"
  if [[ -e "$RUN_DIR" && -n "$(ls -A "$RUN_DIR" 2>/dev/null || true)" ]]; then
    echo "Refusing to overwrite non-empty directory: $RUN_DIR" >&2
    echo "Pass a new/empty directory path, or omit the argument to use a fresh temporary directory." >&2
    exit 1
  fi
  mkdir -p "$RUN_DIR"
else
  RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/evalloop_external_run.XXXXXX")"
fi

# 1. Initialize from any ExperimentConfig JSON (uses arbitrary weights [7, 3] normalized automatically!)
cat > "$RUN_DIR/seed_config.json" <<'JSON'
{
  "session_id": "external-script-template",
  "title": "Microservice Worker Pool & Cache Optimization",
  "description": "Template showing how any external script integrates with EvalLoop --run-dir",
  "direction": "LowerIsBetter",
  "goal_metric": 76.0,
  "max_evals": 10,
  "max_fix_attempts": 2,
  "aba": {
    "direction": "LowerIsBetter",
    "max_drift_ratio": 0.05,
    "noise_multiplier": 2.0,
    "min_abs_gain": 0.0,
    "min_rel_gain": 0.02,
    "max_regression_ratio": 0.02,
    "alpha": 0.05,
    "require_significance": false,
    "bootstrap_resamples": 300,
    "seed": "202612"
  },
  "gate": {
    "tracks": [
      { "name": "concurrency", "max_proposals": 4, "max_consecutive_failures": 2 },
      { "name": "caching", "max_proposals": 4, "max_consecutive_failures": 2 }
    ],
    "global_proposal_budget": 8,
    "top_bottlenecks": ["p95_latency_ms"],
    "allowed_files": ["src/worker.go", "src/cache.go"],
    "param_schemas": [
      { "name": "workers", "required": true, "spec": ["NumericStep", { "step": 4.0, "origin": 0.0 }] }
    ],
    "strict_params": true,
    "permanent_blacklist": []
  },
  "cases": [
    { "case_id": "peak_load", "weight": 7.0, "role": "Primary", "max_regression_ratio": 0.02 },
    { "case_id": "tail_guard", "weight": 3.0, "role": "Guard", "max_regression_ratio": 0.02 }
  ]
}
JSON

"$BIN" init --run-dir "$RUN_DIR" --config "$RUN_DIR/seed_config.json" >/dev/null

# 2. Calibrate baseline (replace this JSON with output from your own benchmark runner / evalloop ingest)
cat > "$RUN_DIR/base.json" <<'JSON'
{
  "peak_load": [100.0, 100.3, 99.8, 100.1, 99.9],
  "tail_guard": [45.0, 45.1, 44.9, 45.0, 45.0]
}
JSON
"$BIN" calibrate --run-dir "$RUN_DIR" --snapshot base-0 --samples "$RUN_DIR/base.json" --bottlenecks p95_latency_ms >/dev/null

# 3. Propose hypothesis -> gate check
cat > "$RUN_DIR/hyp1.json" <<'JSON'
{
  "hypothesis_id": "h-workers-16",
  "track": "concurrency",
  "title": "Scale worker pool to 16 with bounded queue",
  "mechanism": "Eliminates burst queueing delay under peak load",
  "target_metric": "p95_latency_ms",
  "params": { "workers": ["Number", 16.0] },
  "target_files": ["src/worker.go"],
  "patch_content": "const Workers = 16",
  "falsification": {
    "expected_direction": "LowerIsBetter",
    "min_expected_rel_gain": 0.04,
    "falsify_if": "p95 fails to drop >= 4% or tail_guard regresses > 2%",
    "guard_invariants": ["zero_5xx_errors"]
  }
}
JSON
"$BIN" propose --run-dir "$RUN_DIR" --hypothesis "$RUN_DIR/hyp1.json" >/dev/null

# 4. Record EvalStarted BEFORE running external benchmark (crash-safe!)
"$BIN" start-eval --run-dir "$RUN_DIR" --job-id ext-job-1 >/dev/null

# 5. Submit A-B-A measurements from external benchmark runner
cat > "$RUN_DIR/meas1.json" <<'JSON'
[
  {
    "case_id": "peak_load", "weight": 7.0, "role": "Primary", "accuracy_passed": true, "max_regression_ratio": 0.02,
    "a1": [100.0, 100.2, 99.8, 100.1, 99.9],
    "b":  [85.0,  85.2,  84.8, 85.1,  84.9],
    "a2": [100.1, 100.0, 99.9, 100.2, 99.8]
  },
  {
    "case_id": "tail_guard", "weight": 3.0, "role": "Guard", "accuracy_passed": true, "max_regression_ratio": 0.02,
    "a1": [45.0, 45.1, 44.9, 45.0, 45.0],
    "b":  [44.5, 44.6, 44.4, 44.5, 44.5],
    "a2": [45.0, 45.1, 44.9, 45.0, 45.0]
  }
]
JSON
"$BIN" evaluate --run-dir "$RUN_DIR" --job-id ext-job-1 --measurements "$RUN_DIR/meas1.json" --domain microservice --tags go,worker-pool >/dev/null
"$BIN" report --run-dir "$RUN_DIR" --format html --out "$RUN_DIR/report.html"
echo "External script template completed cleanly! Artifacts in $RUN_DIR"
