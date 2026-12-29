#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

moon build --deny-warn --target js --release cmd/web
mkdir -p docs
cp _build/js/release/build/cmd/web/web.js docs/evalloop_web.js
echo "Built docs/evalloop_web.js ($(du -h docs/evalloop_web.js | cut -f1))"
