# EvalLoop

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

**English** | [简体中文](README.zh-CN.md) | [**Live Interactive Workbench (GitHub Pages)**](https://hlyyy056.github.io/evalloop/) | [Judge Guide (2-Min Tour)](docs/JUDGE_GUIDE.md) | [mooncakes.io](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop** (`HLyyy056/evalloop`, v0.2.0) is a **pure MoonBit 1.0**, domain-agnostic scientific experimentation, anti-noise A-B-A verification, crash-safe WAL ledger, multi-format benchmark ingest, experience knowledge base, and **13-tool JSON-RPC 2.0 MCP Server** engine built for autonomous AI coding and optimization agents.

Whether an AI agent is tuning **Web/microservice latency, SQL query plans, CLI/compiler algorithms, LLM prompts & RAG agents, ML hyperparameters, or GPU/NPU kernels**, EvalLoop compiles from a single zero-runtime-dependency MoonBit codebase into both a **1.5 MB native CLI/MCP binary** and an **offline bilingual browser Workbench** ([try it live](https://hlyyy056.github.io/evalloop/)).

---

## The 6-Step Closed-Loop Workflow

Explore **4 balanced cross-domain scenarios** (SQL/Backend, LLM Prompt/Agent, CLI Thermal Drift, Multi-Shape Kernel) interactively in the [Story Player on GitHub Pages](https://hlyyy056.github.io/evalloop/):

1. **Baseline Calibration** — Freezes normalized multi-case weighted metrics (supporting arbitrary positive weights & `warmup_drop`) and Top-K bottlenecks into a SHA-256 hash-chained WAL.
2. **Verified Promotion** — Interleaved `A1 → B → A2` window passes drift check, `2×Consistent MAD` noise floor, guard tolerances, Mann-Whitney U, and deterministic Bootstrap CI; promotion clears old-baseline parameter buckets while keeping permanent source fingerprint dedup.
3. **Noise-Illusion Rejection** — High-jitter apparent gains masked by `2×Consistent MAD` are reverted instead of polluting the best snapshot.
4. **Zero-Cost Gate Deduplication** — Near-duplicate parameter tweaks (same step bucket) or whitespace-identical patches (SHA-256) are blocked before spending benchmark budget.
5. **Guard Veto & Auto Track Lock** — Any guard-case regression vetoes the patch; consecutive failures automatically `LOCK` the dead-end track so the agent pivots.
6. **Track Switch & Goal Reached** — Switching tracks crosses the goal threshold, halting cleanly as `HaltKind::GoalReached` and harvesting verified wins & anti-patterns into the Knowledge Base.

---

## Architecture (8 Cohesive Pure MoonBit Packages)

```text
HLyyy056/evalloop (root facade)
├── stat/          Median, consistent MAD, IQR, Mann-Whitney U, SplitMix64 Bootstrap CI, A-B-A, normalized multi-case & warmup_drop
├── gate/          Hypothesis schema, numeric/enum bucketing, SHA-256 fingerprinting, track budgets & locking
├── ledger/        SHA-256 hash-chained JSONL WAL, torn-tail recovery, deterministic event replay
├── engine/        Deterministic FSM, HaltKind semantics, live==replay invariant & session forensics
├── kb/            Verified wins & anti-patterns registry, feature-weighted RBF+Jaccard retrieval, Markdown export
├── report/        Pure-MoonBit light/dark SVG charts (trajectory, A-B-A box-whisker, tracks), Markdown & HTML reports
├── ingest/        Zero-dep multi-format adapters: RFC-4180 CSV, hyperfine JSON, LLM Eval JSONL, JSON Path + thin CSV presets
├── mcp/           Backend-agnostic JSON-RPC 2.0 MCP Server (13 tools + 4 live resources)
├── cmd/evalloop/  Native CLI (--run-dir atomic lifecycle) & auto-resuming stdio MCP Server binary
└── cmd/web/       JS foreign library powering the bilingual GitHub Pages Workbench (`docs/index.html`)
```

---

## Executable Quickstart (`mbt check`)

Every MoonBit snippet below is **type-checked and executed** by `moon test`:

### 1. Anti-Noise A-B-A Verification & Hyperfine Ingestion

```mbt check
///|
test "readme: hyperfine ingest and A-B-A anti-noise verification" {
  let hf =
    #|{"results":[
    #|  {"command":"base","times":[0.150,0.100,0.101,0.099,0.100,0.102]},
    #|  {"command":"cand","times":[0.130,0.088,0.089,0.087,0.088,0.089]},
    #|  {"command":"base2","times":[0.145,0.101,0.100,0.099,0.101,0.100]}
    #|]}
  let (a1, b, a2) = @evalloop.ingest_hyperfine_aba(hf, warmup_drop=1)
  let win = @evalloop.evaluate_aba(a1, b, a2)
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
        weight: 7.0,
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
        weight: 7.0,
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
  debug_inspect(eng.status().halt_kind, content="Some(GoalReached)")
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

## Multi-Domain Integration Guide

### 1. Native CLI (`--run-dir` Universal Lifecycle)

```bash
moon add HLyyy056/evalloop
moon build --deny-warn --target native --release cmd/evalloop
BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# Universal lifecycle (see examples/cli_hyperfine/ & examples/external_script_loop/)
$BIN init --run-dir ./run --config ./config.json
$BIN ingest --format hyperfine --input ./bench.json --warmup-drop 1
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN evaluate --run-dir ./run --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### 2. Auto-Resuming Stdio MCP Server (13 Tools + 4 Resources)

```json
{
  "mcpServers": {
    "evalloop": {
      "command": "/path/to/evalloop.exe",
      "args": ["mcp", "--run-dir", "/path/to/evalloop_run"]
    }
  }
}
```

### 3. Offline Bilingual Browser Workbench (GitHub Pages)

- **Live Online**: [https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)
- **Local Build**: `./scripts/build_web.sh` → open `docs/index.html` directly (100% offline, zero CDN).

---

## Verification & Quality Gates

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## License

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056).
