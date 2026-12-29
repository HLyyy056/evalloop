# EvalLoop

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

**English** | [简体中文](README.zh-CN.md) | [**Live Interactive Workbench (GitHub Pages)**](https://hlyyy056.github.io/evalloop/) | [1,000-Session Impact Benchmark](benchmarks/IMPACT_REPORT.md) | [Judge Guide (2-Min Tour)](docs/JUDGE_GUIDE.md) | [mooncakes.io](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop** (`HLyyy056/evalloop`, v0.3.0) is a **pure MoonBit 1.0**, domain-agnostic scientific experimentation, anti-noise statistical verification, crash-safe WAL ledger, multi-format benchmark ingest, live command runner (`exec-aba`), experience knowledge base, and **15-tool JSON-RPC 2.0 MCP Server** engine built for autonomous AI coding and optimization agents.

Whether an AI agent is tuning **Web/microservice latency, SQL query plans, CLI/compiler algorithms, LLM prompts & RAG pass rates, ML hyperparameters, or GPU/NPU kernels**, EvalLoop compiles from a single zero-runtime-dependency MoonBit codebase into both a **native CLI/MCP binary** and an **offline bilingual browser Workbench** ([try it live](https://hlyyy056.github.io/evalloop/)).

---

## Quantitative Impact Proof (1,000 Monte Carlo Sessions on Real Native Binary)

Reproduced directly by `scripts/benchmark_eval_impact.py` invoking the compiled native `evalloop` binary across **1,000 sessions** (200 sessions × 5 stress regimes, identical relative measurement noise, seed `202612`; full methodology in [benchmarks/IMPACT_REPORT.md](benchmarks/IMPACT_REPORT.md)):

| Stress Regime (200 Sessions Each) | Metric | Naive Mean Greedy | Simple Median Script | **EvalLoop v0.3.0** |
|---|---|---:|---:|---:|
| **1. Pure Null Noise** (0% gain, 8 rounds/session) | Session False Positive Rate (FPR ↓) | 89.5% | 91.0% | **0.5%** |
| **2. Thermal / Temporal Drift + AR(1) ($\rho=0.75$)** | Drift False Positive Rate (FPR ↓) | 98.5% | 98.5% | **0.0%** (A-B-A & ABBA) |
| **3. Heavy-Tail Outlier Spikes** (8% 6× stalls) | Null FPR (↓) / True +10% TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0% / 86.0%** |
| **4. Guard-Case Regression Traps** (+12% Primary, -8% Guard) | Guard Interception Rate (↑) | 0.0% | 0.0% | **100.0%** |
| **5. Full 10-Proposal Agent Loop** (Wins + Dups + Dead Track) | Benchmark Budget Saved (↑) | 0.0% | 0.0% | **40.0%** (800/2,000 skipped) |
| **5. Full 10-Proposal Agent Loop** | Total False Promotions (↓) / TPR (↑) | 163 / 100.0% | 186 / 100.0% | **0 / 95.3%** |

---

## What Makes v0.3.0 Production-Grade

- **Frozen Server-Side Evaluation Protocol**: `evaluate_aba()` rejects unknown, duplicate, or missing `case_id`s, overwrites caller-supplied weights/roles/regression limits from the frozen `ExperimentConfig.cases`, validates inputs **before mutating budget or phase** (Validate-Before-Mutate), enforces strict `job_id` binding, and actively enforces `Hypothesis.falsification.min_expected_rel_gain`.
- **Statistical Rigor Verified Against Python SciPy**:
  - **Stratified 3-Window Conservative Bootstrap CI** `(A1*, B*, A2*)` aligned strictly with the conservative estimator;
  - **Exact $O((n+m)\log(n+m)\log R)$ Hodges-Lehmann Shift** (zero heuristic discontinuity across >20,000 pairs) + **Exact DP Mann-Whitney U** precedence (`effective_p_value`);
  - **Stratified Suite-Level Weighted Bootstrap CI + Holm-Bonferroni** multiple-testing correction across `Primary` cases;
  - **Session-Level Geometric Alpha-Spending** ($\sum \alpha_k = \alpha_{\text{budget}}$) + **Lag-1 Autocorrelation** ($n_{\text{eff}}$ & noise-floor inflation) + `min_samples_per_window` guard;
  - **Counterbalanced Multi-Block `ABBA` Design** (`evaluate_interleaved_blocks`, exact/asymptotic Wilcoxon Signed-Rank) & **Live Shell Executor** (`evalloop exec-aba`);
  - **Paired Binary Per-Item Evaluation** (`stat/paired_binary.mbt`: exact McNemar + Newcombe-Wilson Method 10 CI) for LLM/RAG pass/fail benchmarks;
  - **Chained Environment-Shift Normalization**: Tracks `compounded_gain_factor` and `last_env_shift_ratio` so cross-round host load/thermal shifts never cause a valid promotion to degrade cumulative `best_metric`.
- **Cross-Process Safe Persistence & Offline Audit Integrity**:
  - Atomic directory lock (`.evalloop.lock` with stale-lock reclamation) + **strict read/write separation** so read-only MCP requests (`ping`, `get_status`, `query_kb`) never clobber concurrent CLI mutations;
  - Local SHA-256 hash-chained JSONL WAL with `ExperimentConfig` fingerprint verification for accidental corruption detection and offline audit integrity (not an external cryptographic notary): torn incomplete tail writes are safely truncated (`TruncatedTornTail`), while complete records with mismatched hashes raise `HashChainBroken`.

---

## Architecture (8 Cohesive Pure MoonBit Packages)

```text
HLyyy056/evalloop (root facade)
├── stat/          Median, consistent MAD, IQR, autocorr_lag1, exact O(n log n) Hodges-Lehmann, Mann-Whitney U,
│                  3-window conservative Bootstrap, Holm-Bonferroni, ABBA Wilcoxon, exact McNemar + Newcombe-Wilson CI
├── gate/          Hypothesis schema, falsification contract, numeric/enum bucketing, SHA-256 fingerprinting, track locking
├── ledger/        Local SHA-256 hash-chained JSONL WAL, config-hash binding, torn-tail vs tamper checks, pure event replay
├── engine/        Deterministic FSM, validate-before-mutate, frozen protocol, chained env-shift best, session alpha-spending
├── kb/            Verified wins & anti-patterns registry, feature-weighted RBF+Jaccard retrieval, Markdown export
├── report/        Pure-MoonBit light/dark SVG charts (trajectory, A-B-A box-whisker, tracks), Markdown & HTML reports
├── ingest/        Zero-dep adapters: RFC-4180 CSV, hyperfine JSON, LLM Eval JSONL (+ paired McNemar), JSON Path + thin presets
├── mcp/           Backend-agnostic JSON-RPC 2.0 MCP Server (15 tools with nested JSON Schemas + 4 resources + R/W classifier)
├── cmd/evalloop/  Native CLI (--run-dir cross-process locked lifecycle, exec-aba, paired-binary) & auto-resuming stdio MCP binary
└── cmd/web/       JS foreign library powering the bilingual GitHub Pages Workbench (`docs/index.html`)
```

---

## Executable Quickstart (`mbt check`)

Every MoonBit snippet below is **type-checked and executed** by `moon test`:

### 1. Anti-Noise A-B-A, Paired Binary McNemar & Hyperfine Ingestion

```mbt check
///|
test "readme: hyperfine ingest, A-B-A verification, and paired binary McNemar" {
  let hf =
    #|{"results":[
    #|  {"command":"base","times":[0.150,0.100,0.101,0.099,0.100,0.102]},
    #|  {"command":"cand","times":[0.130,0.088,0.089,0.087,0.088,0.089]},
    #|  {"command":"base2","times":[0.145,0.101,0.100,0.099,0.101,0.100]}
    #|]}
  let (a1, b, a2) = @evalloop.ingest_hyperfine_aba(hf, warmup_drop=1)
  let win = @evalloop.evaluate_aba(a1, b, a2)
  debug_inspect(win.verdict, content="Promote")
  assert_true(win.mann_whitney.effective_p_value < 0.01)
  assert_true(win.bootstrap_diff.excludes_zero)
  // Machine slowdown (+15% A1 -> A2 drift) trips the Drift Circuit Breaker
  let drifted = @evalloop.evaluate_aba(
    [100.0, 100.2, 99.8, 100.1, 99.9],
    [91.0, 91.1, 90.9, 91.0, 91.2],
    [115.0, 115.2, 114.8, 115.1, 114.9],
  )
  debug_inspect(drifted.verdict, content="DriftHalt")
  // Paired binary LLM/Agent pass-rate evaluation (Exact McNemar + Newcombe-Wilson CI)
  let llm = @evalloop.evaluate_paired_binary_counts({
    both_pass: 70,
    base_only_pass: 1,
    cand_only_pass: 12,
    both_fail: 17,
  })
  debug_inspect(llm.verdict, content="Promote")
  assert_true(llm.mcnemar_exact_p < 0.005)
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

## Installation & Multi-Domain Usage

### Option A — Use as a MoonBit Library (Lean Package via `.moonignore`)

Add EvalLoop as a dependency in any MoonBit project (`docs/evalloop_web.js`, `benchmarks/`, and dev scripts are automatically excluded via `.moonignore`):

```bash
moon add HLyyy056/evalloop
```

### Option B — Build & Run the Native CLI & Stdio MCP Server

```bash
git clone https://github.com/HLyyy056/evalloop.git
cd evalloop
moon build --deny-warn --target native --release cmd/evalloop
BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# 1. Live counterbalanced ABBA command benchmarking with real SHA-256 source fingerprint
$BIN exec-aba --cmd-a "./bench_base" --cmd-b "./bench_cand" --blocks 6 --order abba --source-files src/core.mbt

# 2. Paired binary LLM/Agent JSONL pass-rate evaluation (Exact McNemar + Newcombe-Wilson CI)
$BIN paired-binary --base eval_v0.jsonl --cand eval_v1.jsonl

# 3. Full cross-process-locked --run-dir lifecycle (safe alongside a live MCP server!)
$BIN init --run-dir ./run --config ./config.json
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN evaluate --run-dir ./run --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### Option C — Auto-Resuming Stdio MCP Server (15 Tools + 4 Resources)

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

### Option D — Offline Bilingual Browser Workbench (GitHub Pages)

- **Live Online**: [https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)
- **Local Build**: `./scripts/build_web.sh` → open `docs/index.html` directly (100% offline, zero CDN).

---

## Verification & Quality Gates

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/benchmark_eval_impact.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## License

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056).
