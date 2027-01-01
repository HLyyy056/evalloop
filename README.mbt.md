# EvalLoop

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

**English** | [简体中文](README.zh-CN.md) | [**Live Interactive Workbench (GitHub Pages)**](https://hlyyy056.github.io/evalloop/) | [1,000-Session Impact Benchmark](benchmarks/IMPACT_REPORT.md) | [Real MoonBit Case Study](benchmarks/real_case_study/CASE_STUDY.md) | [Judge Guide (2-Min Tour)](docs/JUDGE_GUIDE.md) | [mooncakes.io](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop** (`HLyyy056/evalloop`, v0.6.1) is a **pure MoonBit 1.0**, domain-agnostic scientific experimentation, anti-noise statistical verification, **always-valid sequential e-value early stopping (`sequential`)**, **heterogeneous constrained multi-objective statistical Pareto optimization (`eval-multi-objective`)**, native **paired binary McNemar sessions (`eval-paired-binary`)**, zero-config presets (`init --preset`), crash-safe WAL ledger, multi-format benchmark ingest, live command runner (`exec-aba`), reusable **GitHub Action (`action.yml`)**, sample-size feasibility planner (`plan`), leak-free 3-zone non-inferiority private holdout gate (`holdout`), runtime environment fingerprint binding, execution-path contract verification, experience knowledge base, and **22-tool JSON-RPC 2.0 MCP Server** engine built for autonomous AI coding and optimization agents.

> **Engineering Origin**: EvalLoop was distilled from real-world heterogeneous NPU/GPU kernel tuning loops where autonomous coding agents repeatedly shipped illusory speedups caused by host thermal drift, regressed boundary tensor shapes while improving aggregate averages, or wasted build budgets endlessly tweaking dead optimization tracks. We abstracted those hard-won safeguards into a zero-runtime-dependency pure MoonBit 1.0 engine that works across any quantitative optimization domain. Ready-to-use `CLAUDE.md` / Agent MCP workflow instructions live in [examples/agent_mcp_prompt.md](examples/agent_mcp_prompt.md).

Whether an AI agent is tuning **Web/microservice latency, SQL query plans, CLI/compiler algorithms, LLM prompts & RAG pass rates, ML hyperparameters, or GPU/NPU kernels**, EvalLoop compiles from a single zero-runtime-dependency MoonBit codebase into both a **native CLI/MCP binary** and an **offline bilingual browser Workbench** ([try it live](https://hlyyy056.github.io/evalloop/) — including the live **Real Native CPU MoonBit CSV Parser** replay scenario).

### Weighted performance improved by +4.10% — why did EvalLoop still revert?

![EvalLoop v0.6.1 Guardrail Red-Line Revert Workbench](https://raw.githubusercontent.com/HLyyy056/evalloop/main/docs/assets/workbench-guard-veto.png)

> *In [Step 5 of the live SQL Planner Workbench](https://hlyyy056.github.io/evalloop/?step=5), primary workload `olap_skew_join` improved +5.88% (lifting aggregate weighted latency by +4.10%), yet guard case `oltp_point_lookup` crossed its frozen `40.80 ms` (2.0%) red line (-6.50%). EvalLoop immediately reverted the candidate, preserved `best-1`, and auto-locked the `join_algo` track to guide the next pivot.*

---

## Quantitative Impact Proof (1,000 Monte Carlo Sessions on Real Native Binary)

Reproduced directly by `scripts/benchmark_eval_impact.py` invoking the compiled native `evalloop` binary across **1,000 sessions** (200 sessions × 5 stress regimes, identical relative measurement noise and **shared AR(1)+drift realizations** across A-B-A and ABBA, seed `202612`; full methodology in [benchmarks/IMPACT_REPORT.md](benchmarks/IMPACT_REPORT.md)):

| Stress Regime (200 Sessions Each) | Metric | Naive Mean Greedy | Simple Median Script | **EvalLoop v0.6.1** |
|---|---|---:|---:|---:|
| **1. Pure Null Noise** (0% gain, 8 rounds/session) | Session False Positive Rate (FPR ↓) | 89.5% | 91.0% | **0.5%** (1/200) |
| **2. Thermal / Temporal Drift + AR(1) ($\rho=0.75$)** (identical sequence) | Drift False Positive Rate (FPR ↓) | 99.5% | 98.5% | **0.0%** (`0/200` observed, A-B-A & ABBA) |
| **3. Heavy-Tail Outlier Spikes** (8% 6× stalls) | Null FPR (↓) / True +10% TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0%** (`0/100` observed) / **86.0%** |
| **4. Guard-Case Regression Traps** (+12% Primary, -8% Guard) | Guard Interception Rate (↑) | 0.0% | 0.0% | **100.0%** |
| **5. Full 10-Proposal Agent Loop** (Wins + Dups + Dead Track) | Candidate Build/Eval Rounds Reduced (↑) | 0.0% (2,000) | 0.0% (2,000) | **40.0%** (1,200 / 2,000 rounds) |
| **5. Full 10-Proposal Agent Loop** | Total Sample Executions vs Naive (incl. A2 & cal) | 24,000 (0.0%) | 24,000 (0.0%) | **22,800** (5.0% net; 10.0% excl. cal) |
| **5. Full 10-Proposal Agent Loop** | Total False Promotions (↓) / TPR (↑) | 163 / 100.0% | 186 / 100.0% | **0 observed / 95.3%** |

> *Note: `0.0%` (`0/200` or `0/100`) indicates that no false promotions were observed across that synthetic 200-session run under seed `202612`, not a claim of absolute zero false-positive risk across arbitrary noise distributions.*

---

## Reproducible Real-World MoonBit Optimization Case Study

Run end-to-end with `bash benchmarks/real_case_study/run_case_study.sh` using compiled `evalloop exec-aba --order abba --blocks 10 --check-stdout-match --run-dir ...` on a real pure-MoonBit 240k-row telemetry CSV parser ([CASE_STUDY.md](benchmarks/real_case_study/CASE_STUDY.md), [session.wal.jsonl](benchmarks/real_case_study/artifacts/session.wal.jsonl), [report.md](benchmarks/real_case_study/artifacts/report.md), or replay directly in the [Live Workbench (`?scenario=moonbit_csv_real`)](https://hlyyy056.github.io/evalloop/?scenario=moonbit_csv_real)):

| Round | Candidate (`track`) | Baseline → Candidate | ABBA Gain (`p-value`) | Stdout SHA-256 | Unified Three-Layer Verdict (`stat` / `contract` / `final`) |
|---|---|---:|---:|---|---|
| **1** | `h-01-broken-fast` (`quick_hacks`) | 105.44 → 62.25 ms | +40.82% (`0.0020`) | **MISMATCH** (exit 0 bug!) | `AccuracyFailed` / `NotApplicable` / **`Revert`** |
| **2** | `h-02-noisy-noop` (`quick_hacks`) | 105.70 → 102.86 ms | +2.51% (`< 3%` gate) | Exact Match | `NoGain` / `NotApplicable` / **`Revert`** → **Track Locked** |
| **3** | `h-03-zero-alloc-scan` (`zero_alloc_scanner`) | 107.13 → 14.08 ms | **+86.86%** (`0.0020`) | **Exact Match** | `Promote` / `Satisfied` / **`Promote`** → **`GoalReached`** |

### External Third-Party Case Study: Official `moonbitlang/x/json5` (`1.70×` Speedup · Upstream PR [#438](https://github.com/moonbitlang/x/pull/438))

Driven end-to-end by released **`evalloop 0.4.1`** (live stdio MCP server + Native `evalloop exec-aba --check-stdout-match`) against official [`moonbitlang/x`](https://github.com/moonbitlang/x) (`860c41a`) with a frozen 2-case protocol (`Primary 70%` large indented JSON5 config + `Guard 30%` heavy escape/Unicode/surrogate-pair payload). Reproducible via `bash benchmarks/external_moonbitlang_x/run_external_study.sh` (live rerun pinned to `860c41a`, written to git-ignored `rerun/` without touching the archive) with archived WAL ([session.wal.jsonl](benchmarks/external_moonbitlang_x/artifacts/session.wal.jsonl)), reports ([report.md](benchmarks/external_moonbitlang_x/artifacts/report.md)), and [CASE_STUDY.md](benchmarks/external_moonbitlang_x/CASE_STUDY.md); final patch submitted upstream in [**`moonbitlang/x#438`**](https://github.com/moonbitlang/x/pull/438) (**80/80 tests** passing across `wasm`/`wasm-gc`/`js`/`native`, 0 warnings, unchanged `.mbti`):

| Round / Comparison | Primary (`json5_config_large`, 70%) | Guard (`json5_escaped_unicode`, 30%) | Exact `p` / Raw-Byte SHA-256 | EvalLoop Verdict |
|---|---|---|---|---|
| **#1 Speculative `StringBuilder(64)`** | 69.05 → 66.36 ms (+3.89%) | 47.58 → 46.11 ms (+3.08%) | Bit-exact, below 2×MAD noise floor | `NoGain` → **`Revert`** |
| **#2 Duplicate bucket `sb_capacity=68`** | — (0 runs) | — (0 runs) | Collides with failed `[64, 80)` bucket | **`GateRejected`** (0 compute) |
| **#3 Surrogate guard + lazy `StringBuilder` scan** | 66.90 → 48.07 ms (+28.14%) | 47.00 → 36.59 ms (+22.13%) | `p=0.000108` · Bit-exact | **`Promote`** (`best-1`) |
| **#4 ASCII `lex_value` + Clinger exact float + Map pre-size** | 45.35 → 38.09 ms (+15.99%) | 35.42 → 32.86 ms (+7.21%) | `p=0.000108` · Bit-exact | **`Promote`** (`best-2` · `GoalReached`) |
| **Head-to-Head (`860c41a` → Final Winner)** | **64.64 → 38.05 ms (+41.13% / 1.70×)** | **45.23 → 33.45 ms (+26.04% / 1.35×)** | `p=0.000108` · Full `Json.stringify()` SHA-256 match | Upstream PR [**`moonbitlang/x#438`**](https://github.com/moonbitlang/x/pull/438) |

---

## What Makes v0.6.1 Production-Grade

- **Always-Valid Sequential e-Value Early Stopping (`stat/sequential.mbt`, `evalloop sequential`, MCP `evalloop_evaluate_sequential`)**: Default **`null_model=zero_median_sign`** exact sign-based betting martingale e-processes bounded by Ville's inequality (`<= alpha` two-sided FPR under arbitrary continuous peeking across **all** zero-median distributions including skewed and heavy-tailed noise; opt-in `symmetric_difference` requires conditional symmetry around `0`). *Scope note: tests the zero-median null (`P(D > 0) = P(D < 0)`), not asymmetric zero-mean distributions with non-zero median.* Across **3,200 synthetic native MCP sessions** ([`benchmarks/SEQUENTIAL_OC_REPORT.md`](benchmarks/SEQUENTIAL_OC_REPORT.md)): Gaussian Null FPR **`0.25%`** (vs **`23.8%`** naive peeking), Cauchy Null FPR **`1.00%`** (vs **`9.5%`**), skewed zero-median `D` FPR **`2.25%`** (vs **`93.0%`** naive), mirror `-D` FPR **`2.25%`** (vs **`92.5%`** naive), `+10%` speedup **`100.0%` TPR / `79.5%` compute saved**, futility **`99.5%` early stop / `80.0%` compute saved** (vs **`26.2%`** naive FPR), true `+5%` guard **`1.75%` false-futility (`<= 5%`) / `58.8%` compute saved**, and 500-question LLM binary stream **`28.0%` API cost saved**.
- **Heterogeneous Constrained Multi-Objective Pareto Engine (`stat/multi_objective.mbt`, `engine/multi_objective.mbt`, `evalloop eval-multi-objective`, MCP `evalloop_evaluate_multi_objective`)**: Evaluates mixed-direction `Objective`, `HardConstraint(limit)`, and `GuardConstraint(max_regression_ratio)` metrics with unit-invariant anchor baseline calibration (`100 ms == 0.1 s`), Holm-Bonferroni FWER control on objectives, autocorrelation-inflated Bootstrap CIs on constraints, strict Pareto antichain tracking, fail-closed `Unverified` accuracy default, target-metric-bound hypothesis falsification, blocking of legacy single-metric evaluators (`evaluate_aba`/`evaluate_abba`/`evaluate_paired_binary`/`exec-aba`), confirmation-run gating on `ParetoTradeOff`, and Holdout fail-closed blocking. See the controlled synthetic protocol study in [`benchmarks/multi_objective_case_study/CASE_STUDY.md`](benchmarks/multi_objective_case_study/CASE_STUDY.md) (distinct from real-workload CPU CSV, `moonbitlang/x` JSON5, and Ascend 910B3 NPU replay studies).
- **Universal Session Protocols, Zero-Config Presets & Reusable GitHub Action (`action.yml`)**: Native paired binary McNemar sessions (`eval-paired-binary` / `evalloop_evaluate_paired_binary_session`, using exact relative gain `diff / base_rate` and enforcing `aba.min_rel_gain`, keeping stateless `evalloop_evaluate_paired_binary` backwards compatible — **22 MCP tools total**), `evalloop init --preset <perf-bench|llm-eval|multi-objective|npu-kernel>`, and a composite GitHub Action PR regression gate (`interleaved_result` & `aba_result`, failing loudly on missing fields, regressions, or stdout mismatch) verified in CI for both `abba` and `aba`.
- **Leak-Free 3-Zone Non-Inferiority Holdout Gate (`evalloop holdout` / `evalloop_evaluate_holdout`)**: Optional `HoldoutPolicy` pauses passing candidates in `AwaitingHoldout` until an isolated private suite is evaluated via **pooled-control (`A1 ++ A2` vs `B`) Bootstrap non-inferiority CIs** (autocorrelation-inflated; shrinks cleanly at `O(1/sqrt(n))`). Confirmed regressions (`reg_low > margin`) hard-`Reject`, confirmed non-inferior candidates (`reg_high <= margin`) `Pass`, and straddling/high-noise boundaries request bounded `Retest` (`max_retests`). Validated across **3,200 real native MCP sessions** ([`benchmarks/HOLDOUT_OC_REPORT.md`](benchmarks/HOLDOUT_OC_REPORT.md)): **`100.0%` Pass** at `0% / σ=1% / n=21` and `0% / σ=2% / n=101` (fixing v0.5.0's `0%` false-rejection bug) and **`0.0%` false Pass** (`100.0%` confirmed reject) at `+5%` suite-wide or single-case (1-of-10) regressions, with **zero holdout `case_id` or timing leakage**.
- **Geometric-Mean Scoring & Guard Minimum Weight Policy**: `ScoringMode::Arithmetic | GeometricMean` with scale-invariant log-space stratified Bootstrap CI (`bootstrap_pooled_multi_case_ci` for Holdout) plus `min_guard_weight_fraction` prevents high-latency cases from dominating weighted suites or starving `Guard` cases.
- **Canonical Runtime Environment Fingerprint Binding & Fail-Closed Execution-Path Contracts**: `EnvironmentFingerprint` (`--env-file` on `calibrate`, `evaluate`, `holdout`, and **`exec-aba` preflight**) hashes sorted `extra` keys canonically, rejects blank `hardware`/`toolchain`, and halts cleanly on mismatch (`EnvironmentDrift`, without locking tracks). `MechanismContract` (`--mechanisms` on `evaluate` and `exec-aba`) verifies declared execution-path routing and **fails closed** when any `hit_cases` **or `forbid_cases`** key is omitted (`missing_telemetry`) or across crash recovery between `EvalCompleted` and `MechanismVerified`. (Note: execution-path hit checks verify route coverage, not full causal ablation.)
- **Sanitized Real Ascend 910B3 NPU Replay (`benchmarks/npu_replay_case_study/`)**: Replays real 21-repeat A1/B/A2 microsecond measurements through compiled `evalloop mcp` under uniform un-tuned strict defaults, contrasting arithmetic vs. geometric mean, auditing marginal `< 1%` historical promotions, running a 54-dev + 10-private-holdout Holdout Gate on `SyncBatchNormGatherStats` (classifying the high-noise 2 μs boundary case as `Retest / UncertainBoundary` — stable under 1-sample `2.44 → 2.42 μs` perturbation — escalating to `Reject / Revert` on exhausted `max_retests=1`, zero leakage), and testing `EnvironmentDrift` halt.

- **Single Authoritative Three-Layer Decision (`EvaluationDecision`)**: Both `evaluate_aba` and native `evaluate_abba` return `statistical_verdict`, `contract_outcome` (`Satisfied` / `Falsified` / `NotApplicable`), and `final_decision` (`Promote` / `PendingConfirmation` / `Revert` / `RetryFix` / `DriftHalt`), uniformly default to `AccuracyStatus::Unverified` across MoonBit library calls, CLI, and MCP, and enforce both `min_abs_gain` and `min_rel_gain` consistently across protocols.
- **Native ABBA Settlement, Raw-Byte `stdout` Verification & Pre-Execution Sample-Size Planner**: `ExperimentEngine::evaluate_abba` enforces single-Primary-case sessions and settles paired ABBA blocks directly into the WAL (`AbbaEvalCompleted`) while `evaluate_interleaved_blocks` enforces unique `block_id`s, counterbalanced `|AB - BA| <= 1` ordering, `min_abs_gain`, and order-bias protection. `evalloop exec-aba --run-dir` performs **atomic task reservation** + CAS settlement, hashes **exact raw `stdout` bytes** via SHA-256 (`--check-stdout-match`, catching leading spaces, trailing TSV tabs, CRLF/LF, and binary diffs; opt-in `--stdout-ignore-whitespace`), and `evalloop plan` / `evalloop_plan_evaluation` (18th MCP tool) checks whether planned blocks/samples can mathematically reach the active `next_eval_alpha` (`2/2^n` Wilcoxon / `2/C(3k,k)` Mann-Whitney) before spending compute.
- **Dual-MCP Concurrency, Active Lease Heartbeat & Strict Confirmation/Failure Binding**: Live task leases (`.evalloop.lease.json` with `runner_owner`) let a second MCP server or `evalloop recover` observe active `Evaluating` jobs without halting them; explicit `evalloop heartbeat` / `evalloop_heartbeat` (`McpAccessKind::LeaseRenew`) renew leases without rewriting the WAL while keeping `ping` strictly read-only. Both settling (`evaluate_aba`/`evaluate_abba`) and failure reporting (`record_eval_failure`, CLI `record-failure --job-id`, MCP `evalloop_record_eval_failure`) strictly require a matching non-empty `job_id`, while `AwaitingConfirmation` forbids anonymous/implicit evaluation until `start_eval()` issues a fresh confirmation `job_id` (with `completed_job_ids` blocking replay).
- **LLM Paired Binary Completeness Guard & Dynamic Confidence Intervals**: `ingest_llm_paired_jsonl` and `stat/paired_binary.mbt` strictly reject duplicate item IDs, enforce `min_coverage = 1.0` (`PairedBinaryVerdict::IncompleteDataset`), and expose exact nominal confidence (`1 - alpha`) dynamically across SVGs, Markdown/HTML reports, and the Workbench.
- **Frozen Server-Side Protocol & Confirmation Gates**: `ExperimentConfig::validate()` enforces `direction == aba.direction` and `weight >= 1e-6`, distinguishes `GoalReachedNormalized` (under cross-round host shift) from raw `GoalReached`, supports optional two-stage independent confirmation (`require_confirmation_run`), enforces Validate-Before-Mutate, requires at least one individually promoting `Primary` case in multi-case suites, and verifies local SHA-256 WAL integrity (offline audit integrity & accidental corruption detection, not an external notary).
- **Verified Multi-Target Test Coverage**: **111 unit & property tests** executed identically on `wasm-gc`, `js`, and `native` (including **27 `moonbitlang/quickcheck` properties totaling 2,180 generated cases per backend**, verifying `ZeroMedianSign` skew-invariance, sequential monotonicity, Pareto antichain invariants, `HardConstraint` monotonicity, ABBA threshold monotonicity, geometric-mean & pooled-holdout scale invariance, and exact tie-aware permutation lower-bound consistency), cross-validated against Python `SciPy` (`<= 1e-9` tolerance, including both `zero_median_sign` and `symmetric_difference` sequential betting martingales, multi-objective Holm-Bonferroni, and `PermutationMethod(n_resamples=inf)` under ties) plus full 22-tool MCP/CLI E2E, 3,200-session synthetic sequential OC benchmark, 3,200-session synthetic Holdout OC benchmark, controlled synthetic multi-objective protocol study, and CI `action.yml` (`abba` + `aba` + negative regression/accuracy gates) + 5-scenario + 5-way version-parity smoke checks.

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
├── mcp/           Backend-agnostic JSON-RPC 2.0 MCP Server (22 tools incl. evaluate_sequential, evaluate_multi_objective, evaluate_paired_binary_session, evaluate_holdout, evaluate_abba, plan_evaluation & heartbeat + 4 resources + R/W classifier)
├── cmd/evalloop/  Native CLI (--run-dir locked + live task leases + heartbeat, preflight exec-aba, paired-binary) & stdio MCP binary
└── cmd/web/       JS foreign library powering the 5-scenario bilingual GitHub Pages Workbench (`docs/index.html`)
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
    require_confirmation_run: None,
    scoring_mode: None,
    min_guard_weight_fraction: None,
    holdout: None,
    enforce_environment_match: None,
    metrics: None,
    allow_pareto_tradeoff: None,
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
      expected_mechanism: None,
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
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [100.0, 100.2, 99.8, 100.1, 99.9],
        b: [80.0, 80.2, 79.8, 80.1, 79.9],
        a2: [100.1, 100.0, 99.9, 100.2, 99.8],
      },
    ],
    timestamp_ms=40L,
  )
  debug_inspect(res.final_decision, content="Promote")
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

### Option B — One-Command Install or Source Build of the Native CLI & Stdio MCP Server

```bash
# Recommended: install global native CLI directly from mooncakes.io (~/.moon/bin/evalloop)
moon install HLyyy056/evalloop/cmd/evalloop
evalloop version

# Or build from source:
# git clone https://github.com/HLyyy056/evalloop.git && cd evalloop
# moon build --deny-warn --target native --release cmd/evalloop
# BIN=_build/native/release/build/cmd/evalloop/evalloop.exe
BIN=evalloop

# 1. Live counterbalanced ABBA command benchmarking with SHA-256 stdout match & source fingerprint
$BIN exec-aba --cmd-a "./bench_base" --cmd-b "./bench_cand" --blocks 10 --order abba --check-stdout-match --source-files src/core.mbt

# 2. Paired binary LLM/Agent JSONL pass-rate evaluation (Exact McNemar + coverage=1.0 completeness gate)
$BIN paired-binary --base eval_v0.jsonl --cand eval_v1.jsonl

# 3. Full cross-process-locked + lease-protected --run-dir lifecycle (safe alongside dual MCP servers!)
$BIN init --run-dir ./run --config ./config.json
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN heartbeat --run-dir ./run --job-id job-1 --lease-ttl-ms 60000
$BIN evaluate --run-dir ./run --job-id job-1 --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### Option C — Auto-Resuming Stdio MCP Server (19 Tools + 4 Resources)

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
python3 scripts/test_external_study_runner.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 benchmarks/npu_replay_case_study/run_npu_replay.py --evalloop-bin _build/native/release/build/cmd/evalloop/evalloop.exe --out-dir /tmp/evalloop_npu_verify
# Live hardware reruns (non-deterministic timings) write to git-ignored benchmarks/*/rerun/;
# the archived artifacts/ and CASE_STUDY.md evidence in the repository is never overwritten.
bash benchmarks/real_case_study/run_case_study.sh
bash benchmarks/external_moonbitlang_x/run_external_study.sh
```

---

## License & Third-Party Notices

- **EvalLoop source code**: [MIT License](LICENSE) © 2026 [HLyyy056](https://github.com/HLyyy056).
- **Pre-built browser demo bundle (`docs/evalloop_web.js`)**: Compiled from MoonBit to JS and includes the MoonBit core library (`moonbitlang/core`, Copyright International Digital Economy Academy) under the **Apache License, Version 2.0**. The full Apache 2.0 license text is bundled alongside the demo in [`docs/LICENSE-APACHE-2.0`](docs/LICENSE-APACHE-2.0), and the complete upstream attribution notice is provided in [`docs/NOTICE`](docs/NOTICE) (referenced from root [`NOTICE`](NOTICE)).

---

## License

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056).
