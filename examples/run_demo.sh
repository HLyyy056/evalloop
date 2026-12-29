#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building EvalLoop native CLI..."
moon build --deny-warn --target native --release cmd/evalloop

BIN="_build/native/release/build/cmd/evalloop/evalloop.exe"
OUT_DIR="$ROOT_DIR/tmp/demo_artifacts"

echo "==> Running end-to-end EvalLoop optimization demo..."
"$BIN" demo --out-dir "$OUT_DIR"

echo "==> Verifying crash-safe WAL recovery via CLI..."
"$BIN" recover --config examples/config_demo.json --wal "$OUT_DIR/session.wal.jsonl" | head -n 25

echo "==> Done! Open $OUT_DIR/report.html in a browser to inspect the SVG dashboard."
