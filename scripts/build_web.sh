#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

moon build --deny-warn --target js --release cmd/web
mkdir -p docs

if [[ ! -f docs/LICENSE-APACHE-2.0 && -f "$HOME/.moon/lib/core/LICENSE" ]]; then
  cp "$HOME/.moon/lib/core/LICENSE" docs/LICENSE-APACHE-2.0
fi

{
  cat <<'EOF'
/*!
 * EvalLoop Web Runtime Bundle (docs/evalloop_web.js)
 * Copyright (c) 2026 HLyyy056 (EvalLoop) — MIT License (https://github.com/HLyyy056/evalloop/blob/main/LICENSE)
 *
 * Includes compiled code from the MoonBit core library (moonbitlang/core),
 * Copyright International Digital Economy Academy (https://www.idea.edu.cn/),
 * licensed under the Apache License, Version 2.0.
 * Full Apache License 2.0 text: ./LICENSE-APACHE-2.0
 * Complete upstream NOTICE & third-party attributions: ./NOTICE
 */
EOF
  cat _build/js/release/build/cmd/web/web.js
} > docs/evalloop_web.js

echo "Built docs/evalloop_web.js ($(du -h docs/evalloop_web.js | cut -f1))"
