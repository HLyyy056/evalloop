#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BIN="${EVALLOOP_BIN:-$REPO_ROOT/_build/native/release/build/cmd/evalloop/evalloop.exe}"

if [ ! -x "$BIN" ]; then
  PATH="$HOME/.moon/bin:$PATH" moon build --manifest-path "$REPO_ROOT/moon.mod" --deny-warn --target native --release cmd/evalloop
fi

python3 "$SCRIPT_DIR/run_npu_replay.py" --evalloop-bin "$BIN" "$@"
