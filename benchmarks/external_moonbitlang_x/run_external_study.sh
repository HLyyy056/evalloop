#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EVALLOOP_BIN="${EVALLOOP_BIN:-$HOME/.moon/bin/evalloop}"

if [[ ! -x "$EVALLOOP_BIN" ]]; then
  echo "Building evalloop CLI..."
  (cd "$SCRIPT_DIR/../.." && PATH="$HOME/.moon/bin:$PATH" moon build --target native --release cmd/evalloop)
  EVALLOOP_BIN="$SCRIPT_DIR/../../_build/native/release/build/cmd/evalloop/evalloop.exe"
fi

exec python3 "$SCRIPT_DIR/run_external_study.py" --evalloop-bin "$EVALLOOP_BIN" "$@"
