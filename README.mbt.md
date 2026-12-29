# EvalLoop

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

**English** | [简体中文](README.zh-CN.md) | [Interactive Offline Demo (`docs/index.html`)](docs/index.html)

**EvalLoop** (`HLyyy056/evalloop`) is a **pure MoonBit 1.0**, domain-agnostic scientific experimentation, anti-noise A-B-A verification, crash-safe WAL ledger, experience knowledge base, and **JSON-RPC 2.0 MCP Server** engine built for autonomous AI coding and optimization agents.

Whether an AI agent is tuning SQL query plans, LLM system prompts, compiler passes, microservice concurrency pools, ML hyperparameters, or GPU/NPU kernels, EvalLoop enforces statistical rigor, hypothesis discipline, crash resilience, and visual auditability—compiling from one pure MoonBit codebase to a **1.5 MB native CLI/MCP binary** and an **offline browser JS/Wasm Workbench**.

---

## Why EvalLoop?

Autonomous agent optimization loops systematically fail in five predictable ways:

| Agent Failure Mode | EvalLoop Safeguard | Package |
|---|---|---|
| **Chasing Noise / Thermal Drift** | Interleaved **A1 → B → A2** window, drift circuit breaker, conservative baseline (`min(A1, A2)`), Gaussian-consistent `1.4826×MAD` noise floor, tie-corrected **Mann-Whitney U** (+ exact DP p-value), **Hodges-Lehmann** shift, and deterministic **SplitMix64 Bootstrap CI** | `stat` |
| **Hypothesis Thrashing & Loops** | Strongly-typed `Hypothesis` schema with mandatory falsification contracts, fixed-width numeric & enum **parameter bucketing**, canonical **SHA-256 source fingerprinting**, file allowlists, and **consecutive-failure track locking** | `gate` |
| **Crash / SIGKILL Data Loss** | Append-only **SHA-256 hash-chained JSONL WAL** with tamper detection, torn-tail recovery, and deterministic FSM replay that settles completed evals or halts interrupted in-flight jobs without duplicate submission | `ledger`, `engine` |
| **Cross-Run Amnesia** | Evidence-backed **Knowledge Base** automatically harvesting verified wins & refuted anti-patterns, retrieved by context **feature-weighted similarity** (domain, track, bottleneck, Jaccard tags, Gaussian RBF numeric profile) | `kb` |
| **Opaque Decisions & Tool Glue** | Pure-MoonBit **SVG trajectory / A-B-A box-whisker / track budget charts**, Markdown & self-contained HTML reports, plus a **10-tool JSON-RPC 2.0 stdio MCP Server** | `report`, `mcp` |

---

## Architecture

```text
HLyyy056/evalloop (root facade)
├── stat/          Median, consistent MAD, IQR, Mann-Whitney U, SplitMix64 Bootstrap CI, A-B-A & multi-case gate
├── gate/          Hypothesis schema, numeric/enum bucketing, SHA-256 fingerprinting, track budgets & locking
├── ledger/        SHA-256 hash-chained JSONL WAL, torn-tail recovery, deterministic event replay
├── engine/        Deterministic FSM (Uninitialized → Ready → Pending → Evaluating → Fixing → Halted) + forensics
├── kb/            Verified wins & anti-patterns registry, feature-weighted RBF+Jaccard retrieval, Markdown export
├── report/        Pure-MoonBit SVG charts (trajectory, A-B-A box-whisker, tracks), Markdown & HTML dashboards
├── mcp/           Backend-agnostic JSON-RPC 2.0 MCP Server (10 tools + 4 live resources)
├── cmd/evalloop/  Native CLI & stdio MCP Server executable (`moon build --target native --release`)
└── cmd/web/       JS foreign library powering the zero-CDN GitHub Pages Workbench (`docs/index.html`)
```

---

## Executable Quickstart (`mbt check`)

Every MoonBit snippet below is **type-checked and executed** by `moon test`:

### 1. Anti-Noise A-B-A Statistical Verification

```mbt check
///|
test "readme: A-B-A anti-noise verification and drift breaker" {
  // Genuine latency improvement (~10% drop, low MAD, zero drift) -> Promote
  let win = @evalloop.evaluate_aba(
    [100.0, 100.3, 99.8, 100.1, 99.9],
    [90.0, 90.2, 89.8, 90.1, 89.9],
    [100.2, 100.0, 99.9, 100.3, 99.8],
  )
  debug_inspect(win.verdict, content="Promote")
  assert_true(win.mann_whitney.p_value < 0.01)
  assert_true(win.bootstrap_diff.excludes_zero)
  // Machine slowdown (+15% A1 -> A2 drift) trips the Drift Circuit Breaker
  let drifted = @evalloop.evaluate_aba(
    [100.0, 100.2, 99.8, 100.1, 99.9],
    [91.0, 91.1, 90.9, 91.0, 91.2],
    [115.0, 115.2, 114.8, 115.1, 114.9],
  )
  debug_inspect(drifted.verdict, content="DriftHalt")
}
```

### 2. Hypothesis Gate, Engine State Machine & Crash-Safe WAL Recovery

```mbt check
///|
test "readme: end-to-end engine promotion and torn-WAL recovery" {
  let cfg : @evalloop.ExperimentConfig = {
    session_id: "quickstart-01",
    title: "Parser Latency Tuning",
    description: "Quickstart demo",
    direction: LowerIsBetter,
    goal_metric: Some(85.0),
    max_evals: 8,
    max_fix_attempts: 1,
    aba: @evalloop.AbaConfig::default(bootstrap_resamples=100),
    gate: {
      tracks: [{ name: "simd", max_proposals: 4, max_consecutive_failures: 2, }],
      global_proposal_budget: 6,
      top_bottlenecks: ["parse_ms"],
      allowed_files: ["src/lexer.mbt"],
      param_schemas: [
        {
          name: "chunk",
          required: true,
          spec: NumericStep(step=16.0, origin=0.0),
        },
      ],
      strict_params: true,
      permanent_blacklist: [],
    },
    cases: [
      {
        case_id: "large_json",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let eng = @evalloop.ExperimentEngine::new(cfg, timestamp_ms=10L)
  let _ = eng.calibrate_baseline(
    "base-0",
    { "large_json": [100.0, 100.2, 99.8, 100.1, 99.9] },
    ["parse_ms"],
    timestamp_ms=20L,
  )
  let dec = eng.propose(
    {
      hypothesis_id: "h-simd-32",
      track: "simd",
      title: "32-byte chunked whitespace scan",
      mechanism: "Amortizes branch checks across 32-byte blocks",
      target_metric: "parse_ms",
      cross_bottleneck_reason: None,
      params: { "chunk": Number(32.0) },
      target_files: ["src/lexer.mbt"],
      patch_content: "const CHUNK = 32",
      falsification: {
        expected_direction: LowerIsBetter,
        min_expected_rel_gain: 0.05,
        falsify_if: "parse_ms does not drop >= 5%",
        guard_invariants: ["utf8_roundtrip_exact"],
      },
    },
    timestamp_ms=30L,
  )
  assert_true(dec is Admitted(..))
  let res = eng.evaluate_aba(
    [
      {
        case_id: "large_json",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        max_regression_ratio: 0.02,
        a1: [100.0, 100.2, 99.8, 100.1, 99.9],
        b: [80.0, 80.2, 79.8, 80.1, 79.9],
        a2: [100.1, 100.0, 99.9, 100.2, 99.8],
      },
    ],
    timestamp_ms=40L,
  )
  debug_inspect(res.verdict, content="Promote")
  // Simulate crash mid-write on WAL tail -> safely recovered!
  let crashed_wal = eng.export_wal_jsonl() + "{\"seq\":999,\"torn\":"
  let (recovered, outcome) = @evalloop.ExperimentEngine::recover_from_wal(
    cfg, crashed_wal,
  )
  assert_true(outcome is TruncatedTornTail(..))
  assert_eq(recovered.status().promotions_count, 1)
  assert_true(
    @evalloop.render_trajectory_svg(recovered.status()).contains("<svg "),
  )
}
```

---

## Dual-Form Execution

### 1. Native CLI & Stdio MCP Server

```bash
# Build release native executable (~1.5 MB, zero runtime dependencies)
moon build --deny-warn --target native --release cmd/evalloop

BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# Run complete end-to-end walkthrough and emit SVG / HTML / Markdown / WAL / KB artifacts
$BIN demo --out-dir ./tmp/demo_out

# Standalone statistical A-B-A evaluation
$BIN stat --json '{"a1":[100,100.2,99.8,100.1,99.9],"b":[88,88.1,87.9,88.2,88.0],"a2":[100.1,100.0,99.9,100.2,99.8]}'

# Launch standard JSON-RPC 2.0 stdio MCP Server for Claude Code / Codex / Cursor / Gemini CLI
$BIN mcp --wal ./session.wal.jsonl --kb ./experience_kb.jsonl
```

**MCP Client Configuration Example** (Claude Desktop / Cursor / Codex / Antigravity):

```json
{
  "mcpServers": {
    "evalloop": {
      "command": "/path/to/evalloop.exe",
      "args": ["mcp", "--wal", "/path/to/session.wal.jsonl", "--kb", "/path/to/kb.jsonl"]
    }
  }
}
```

### 2. Offline Browser Interactive Workbench (GitHub Pages)

```bash
./scripts/build_web.sh
# Open docs/index.html directly in any browser (works 100% offline via file:// or on GitHub Pages!)
```

The Workbench embeds the compiled pure-MoonBit engine (`docs/evalloop_web.js`) and includes 5 interactive labs: Scenario Workbench, Live A-B-A Anti-Noise Lab, Chaos WAL Recovery Lab (SIGKILL torn-tail & SHA-256 tamper injection), Experience KB Retrieval, and MCP JSON-RPC 2.0 Playground.

---

## Verification & Quality Gates

```bash
# Format check + zero-warning multi-target type check
moon fmt --check
moon check --deny-warn --target all

# Unit tests + QuickCheck property tests + SciPy oracle tests + README doctests across 3 backends
moon test --target wasm-gc
moon test --target js
moon test --target native

# Live cross-validation against Python SciPy / NumPy (21 datasets, <= 1e-9 tolerance)
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe

# Live Native Stdio JSON-RPC 2.0 MCP E2E test (10 tools, resources, crash recovery, KB persistence)
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## License

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056).
