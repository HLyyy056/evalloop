#!/usr/bin/env bash
# Generic CLI / Algorithm Optimization Loop with Hyperfine JSON + EvalLoop --run-dir
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EX_DIR="$ROOT_DIR/examples/cli_hyperfine"
BIN="$ROOT_DIR/_build/native/release/build/cmd/evalloop/evalloop.exe"
RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/evalloop_hyperfine_run.XXXXXX")"

if [[ ! -x "$BIN" ]]; then
  (cd "$ROOT_DIR" && moon build --deny-warn --target native --release cmd/evalloop)
fi

echo "==> 1. Initialize EvalLoop run directory"
"$BIN" init --run-dir "$RUN_DIR" --config "$EX_DIR/config.json" >/dev/null

echo "==> 2. Ingest Hyperfine JSON (A1, B, A2) via pure-MoonBit adapter"
A1_JSON=$("$BIN" ingest --format hyperfine --input "$EX_DIR/hyperfine_aba.json" --command-index 0)
B_JSON=$("$BIN" ingest --format hyperfine --input "$EX_DIR/hyperfine_aba.json" --command-index 1)
A2_JSON=$("$BIN" ingest --format hyperfine --input "$EX_DIR/hyperfine_aba.json" --command-index 2)

python3 - "$A1_JSON" "$B_JSON" "$A2_JSON" "$RUN_DIR" <<'PY'
import json, sys
from pathlib import Path
a1, b, a2 = json.loads(sys.argv[1])["samples"], json.loads(sys.argv[2])["samples"], json.loads(sys.argv[3])["samples"]
run_dir = Path(sys.argv[4])
(run_dir / "baseline_samples.json").write_text(json.dumps({"large_payload": a1}), encoding="utf-8")
(run_dir / "aba_measurements.json").write_text(json.dumps([{
    "case_id": "large_payload",
    "weight": 1.0,
    "role": "Primary",
    "accuracy_passed": True,
    "max_regression_ratio": 0.02,
    "a1": a1, "b": b, "a2": a2,
}]), encoding="utf-8")
PY

echo "==> 3. Calibrate baseline -> Propose -> Start Eval -> Evaluate A-B-A"
"$BIN" calibrate --run-dir "$RUN_DIR" --snapshot base-0 --samples "$RUN_DIR/baseline_samples.json" --bottlenecks execution_time >/dev/null
"$BIN" propose --run-dir "$RUN_DIR" --hypothesis "$EX_DIR/hypothesis.json" >/dev/null
"$BIN" start-eval --run-dir "$RUN_DIR" --job-id job-hf-1 >/dev/null
"$BIN" evaluate --run-dir "$RUN_DIR" --job-id job-hf-1 --measurements "$RUN_DIR/aba_measurements.json" --domain cli-parser --tags hyperfine,swar >/dev/null

echo "==> 4. Generate Markdown & HTML diagnostic reports"
"$BIN" report --run-dir "$RUN_DIR" --format md --out "$RUN_DIR/report.md"
"$BIN" report --run-dir "$RUN_DIR" --format html --out "$RUN_DIR/report.html"
"$BIN" status --run-dir "$RUN_DIR" | head -n 22
