# External Third-Party Case Study: Optimizing Official `moonbitlang/x/json5` with EvalLoop

> **Target Upstream Repository**: [`moonbitlang/x`](https://github.com/moonbitlang/x) (Official MoonBit experimental standard library, Apache-2.0)  
> **Upstream Pull Request**: [`moonbitlang/x#438`](https://github.com/moonbitlang/x/pull/438)  
> **Pinned Upstream Commit**: `860c41ad21f173c0411b0dfe978e157e19d3b508` (`v0.5.10`)  
> **Archived Session Engine**: `evalloop 0.4.1` (Live Stdio JSON-RPC 2.0 MCP Server + Native `evalloop exec-aba --check-stdout-match`)  
> **Reproduce Live Run**: `bash benchmarks/external_moonbitlang_x/run_external_study.sh` (writes to git-ignored `rerun/`; this archive is never overwritten)

> **Historical Archive vs. Final Upstream PR `#438` Revision Note**:
> - The archived [`artifacts/session.wal.jsonl`](artifacts/session.wal.jsonl) and measurements in Sections 2–4 below were recorded verbatim during the initial live `evalloop 0.4.1` optimization session (`78/78` upstream tests passing on `wasm-gc` / `js` / `native`).
> - Following PR review hardening in [`moonbitlang/x#438`](https://github.com/moonbitlang/x/pull/438) (commit `16cedbc`), [`patches/03_full_ascii_lexer_clinger_map.patch`](patches/03_full_ascii_lexer_clinger_map.patch) was updated to widen the UTF-16 surrogate guard upper bound (`0xDBFF -> 0xDFFF` in `json5/lex_main.mbt` and `json5/lex_misc.mbt`) and add 2 regression tests in `json5/parse_test.mbt` (**`80/80` tests** passing across `wasm`/`wasm-gc`/`js`/`native`, byte-identical to PR `#438`'s `json5/` tree).
> - Re-running `run_external_study.sh` performs a **live, non-deterministic Native CPU benchmark** pinned to `860c41a` inside a temporary workspace; depending on host CPU load or thermal jitter, EvalLoop may legitimately trigger `DriftHalt` or alter marginal Round 1 / Round 4 verdicts, and the runner faithfully reports whichever candidate EvalLoop actually promotes (never mislabeling a reverted patch as a winner).

---

## 1. Why This External Benchmark Matters

Unlike synthetic microbenchmarks, **`moonbitlang/x/json5`** is an independent, actively maintained official MoonBit standard-library package with **78 upstream unit & error-position tests** (`parse_test.mbt` + `parse_error_test.mbt`).

Every optimization round below is governed by a live **`evalloop mcp`** session with:
- **Frozen 2-Case Protocol**:
  - **Primary (`json5_config_large`, weight `70%`)**: 300-service indented JSON5 configuration document (comments, unquoted identifier keys, ASCII strings, ints/floats/hex, booleans, nulls, trailing commas), parsed 80× per process (`65,546` bytes canonical JSON stdout).
  - **Guard (`json5_escaped_unicode`, weight `30%`, max regression `5%`)**: 300-entry escape-heavy & Unicode/surrogate-pair JSON5 payload (`\n`, `\t`, `\xXX`, `\uXXXX`, multiline continuations, emojis `🌙🚀`, Unicode & escaped property names), parsed 100× per process (`42,474` bytes canonical JSON stdout).
- **Dual Correctness Verification**:
  1. Upstream `moon test json5` (`78/78` tests; final winner verified on all 3 targets: `wasm-gc`, `js`, and `native` with `--deny-warn`).
  2. `evalloop exec-aba --check-stdout-match`: raw-byte SHA-256 comparison of the full canonical `Json.stringify()` AST emitted to stdout on every round.

---

## 2. Pre-Execution Planning (`evalloop_plan_evaluation` via MCP)

Before running a single benchmark command, the agent queried EvalLoop's pre-execution planner:

| Planned Protocol | Compatible? | Statistically Feasible? | Details |
|---|---:|---:|---|
| `abba` (10 blocks) | ❌ `False` | ❌ | Multi-case (`Primary + Guard`) session rejected for ABBA; planner directed agent to `aba` |
| `aba` (`6` samples/window, `3` warmups) | ✅ | ✅ `True` | `p_min = 0.000108 < α = 0.011550` · `48` total suite runs |

---

## 3. Real Native CPU Iterative Optimization Log (Chained EvalLoop MCP Session)

| Round | Hypothesis | Patch | Primary (`json5_config_large`, vs prev best) | Guard (`json5_escaped_unicode`, vs prev best) | EvalLoop Final Decision |
|---|---|---|---|---|---|
| #1 | `h-01-sb-prealloc-64` | `01_speculative_sb_prealloc.patch` | 69.05 → 66.36 ms (+3.89%, `p=0.000215`) | 47.58 → 46.11 ms (+3.08%, `Passed`) | **Revert** (`stat=NoGain`) |
| #2 | `h-02-sb-prealloc-68-dup` | `(gate-rejected: 0 runs)` | — (0 runs) | — (0 runs) | **GateRejected** (`DuplicateParamBucket`) |
| #3 | `h-03-lazy-sb-fast-scan` | `02_lazy_sb_and_fast_scan.patch` | 66.90 → 48.07 ms (+28.14%, `p=0.000108`) | 47.00 → 36.59 ms (+22.13%, `Passed`) | **Promote** (`stat=Promote`) |
| #4 | `h-04-ascii-lexer-clinger-map` | `03_full_ascii_lexer_clinger_map.patch` | 45.35 → 38.09 ms (+15.99%, `p=0.000108`) | 35.42 → 32.86 ms (+7.21%, `Passed`) | **Promote** (`stat=Promote`) |

**Final Session State (`evalloop status`)**:
- Phase: **`Halted`** (`halt_kind = GoalReached`)
- Promotions / Gate Rejections / Reversions: **`2 / 1 / 1`**
- Normalized Chained Best: **`39.25 ms`** (from weighted baseline `62.16 ms`, cumulative **`+36.85%`**)
- WAL Integrity: **`16` SHA-256 chained entries**, `evalloop recover` verified `Clean` (`0` torn/corrupted lines).

---

## 4. Direct Head-to-Head Verification: Upstream `860c41a` vs Final Promoted Winner

Measured directly via `evalloop exec-aba --order aba --blocks 6 --warmup 3 --check-stdout-match`:

| Workload | Role | Upstream `moonbitlang/x` | Final Optimized (`03_full_ascii_lexer_clinger_map.patch`) | Latency Reduction | Speedup | Exact Mann-Whitney `p` | Raw-Byte Stdout SHA-256 |
|---|---|---:|---:|---:|---:|---:|---|
| `json5_config_large` | Primary (70%) | `64.64 ms` | **`38.05 ms`** | **`+41.13%`** | **`1.70×`** | `0.000108` | ✅ `1b8b3b36cc51cf60` (`Passed`) |
| `json5_escaped_unicode` | Guard (30%) | `45.23 ms` | **`33.45 ms`** | **`+26.04%`** | **`1.35×`** | `0.000108` | ✅ `8fcc80aab62d21bf` (`Passed`) |

### Upstream Multi-Target Test Verification (Final Patch)
- `moon check --deny-warn --target all json5`: **0 warnings, 0 errors**
- `moon test --target wasm-gc json5`: **Total tests: 78, passed: 78, failed: 0.**
- `moon test --target js json5`: **Total tests: 78, passed: 78, failed: 0.**
- `moon test --target native json5`: **Total tests: 78, passed: 78, failed: 0.**

> **Honest Attribution**: The **`1.70×`** (`+41.13%`) Primary speedup and **`1.35×`** (`+26.04%`) Guard speedup come from the algorithmic optimizations themselves (surrogate-guarded `read_char`, lazy `StringBuilder`, raw `code_unit_at` scanning, direct ASCII token dispatch, Clinger's IEEE-754 exact fast float path, and `Map` pre-sizing). **EvalLoop** provided pre-execution protocol planning, zero-compute duplicate-bucket gating, anti-drift A-B-A statistical rejection of the speculative `StringBuilder(capacity=64)` micro-optimization, raw-byte stdout AST verification, multi-case Guard protection, automatic KB lesson harvesting, and a tamper-evident SHA-256 WAL audit trail.

---

## 5. Archived Reproducible Artifacts

- [`patches/01_speculative_sb_prealloc.patch`](patches/01_speculative_sb_prealloc.patch) — Speculative `StringBuilder(capacity=64)` (rejected by EvalLoop)
- [`patches/02_lazy_sb_and_fast_scan.patch`](patches/02_lazy_sb_and_fast_scan.patch) — Lazy `StringBuilder` + `read_char` surrogate guard + raw `code_unit_at` scan (`best-1`)
- [`patches/03_full_ascii_lexer_clinger_map.patch`](patches/03_full_ascii_lexer_clinger_map.patch) — Full upstream PR [`moonbitlang/x#438`](https://github.com/moonbitlang/x/pull/438) patch (updated post-WAL with `0xDFFF` surrogate bound + 2 regression tests: 0 warnings, `80/80` across `wasm`/`wasm-gc`/`js`/`native`)
- [`artifacts/session.wal.jsonl`](artifacts/session.wal.jsonl) — Authentic SHA-256 chained Write-Ahead Log from the live MCP session
- [`artifacts/kb.jsonl`](artifacts/kb.jsonl) — Harvested structured experience entries
- [`artifacts/report.md`](artifacts/report.md) & [`artifacts/report.html`](artifacts/report.html) — Auto-generated EvalLoop reports
- [`artifacts/trajectory.svg`](artifacts/trajectory.svg) — Pure-MoonBit SVG optimization trajectory
- [`artifacts/session_trace.json`](artifacts/session_trace.json) — Complete raw MCP JSON-RPC responses & A-B-A timing samples
