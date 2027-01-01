#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

BIN="./_build/native/release/build/cmd/evalloop/evalloop.exe"
if [[ ! -x "$BIN" ]]; then
  moon build --deny-warn --target native --release cmd/evalloop
fi

python3 benchmarks/multi_objective_case_study/run_multi_objective_study.py \
  --binary "$BIN" \
  --out-dir benchmarks/multi_objective_case_study/artifacts \
  --write-md
