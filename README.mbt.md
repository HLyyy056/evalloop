# EvalLoop

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

**English** | [简体中文](README.zh-CN.md) | [**10-Min Quickstart**](docs/QUICKSTART_10MIN.md) | [**Live Interactive Workbench (GitHub Pages)**](https://hlyyy056.github.io/evalloop/) | [1,000-Session Impact Benchmark](benchmarks/IMPACT_REPORT.md) | [Real MoonBit Case Study](benchmarks/real_case_study/CASE_STUDY.md) | [Judge Guide (2-Min Tour)](docs/JUDGE_GUIDE.md) | [mooncakes.io](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop** (`HLyyy056/evalloop`, v0.9.3) is a **pure MoonBit 1.0**, domain-agnostic scientific experimentation, anti-noise statistical verification, **WAL-chained cryptographic provenance, live in-session input consistency, bundle handoff consistency & truthful audit scope (`SessionProvenance`, inline `ArtifactDigest`, live `dataset_sha256`/`evaluator_sha256` guards, `require_artifact_digests`, `evalloop verify-provenance`, MCP tool #24 `evalloop_verify_provenance`, and portable bundles with strict/native `verify_bundle` + per-artifact `artifact_verification_origins`)**, **zero-dependency four-element Python SDK (`sdk/python/evalloop_sdk/`: `EvalLoop(baseline, evaluate, objectives, constraints)`, `Candidate.from_path()`, `SessionProvenanceSpec.from_paths()`, live `input_check_mode`, truthful `verification_scope`, `verify_provenance()`, `export_bundle()`, `verify_bundle()`, WAL-backed `repair_manifest()`, `confirm()`, `resume_pending()`, and `cancel_pending()`)**, **always-valid sequential e-value early stopping (`sequential`, with lag-1 autocorrelation diagnostics & `confirmation_recommended` advisory)**, **unified multi-protocol heterogeneous constrained multi-objective statistical Pareto optimization (`eval-multi-objective`, with explicit `baseline_snapshot_id` reference binding, `ComparisonMode::ChainedBest | FixedBaseline` non-compounding, frozen cross-phase per-metric `MetricModality` + `sample_unit` contracts, unified full-phase `DeterministicScalar` warmup exemption & ambiguous untagged baseline fail-closed guard, combined paired-binary Exact McNemar + continuous A-B-A + scalar `n>=1` deterministic `Max|Min|Sum`, configurable `ConstraintStat`: `Median|Mean|P95|P99|Max|Min|Sum`, permutation-invariant `neumaier_sorted_sum`, baseline `ConstraintStat` parity, WAL-persisted `baseline_constraint_statuses` & infeasible baseline gating)** + **unified heterogeneous private holdout gate (`evaluate_multi_objective_holdout`, default TOFU `suite_hash` pinning + optional `manifest_sha256`)**, native **paired binary McNemar sessions (`eval-paired-binary`)**, **5 zero-config presets (`init --preset`, incl. `rag-eval`)**, crash-safe WAL ledger, multi-format benchmark ingest, live command runner (`exec-aba`, exception-safe `--mechanisms` preservation), reusable **GitHub Action (`action.yml`)**, sample-size feasibility planner (`plan`), leak-free 3-zone non-inferiority private holdout gate (`holdout`), runtime environment fingerprint binding, execution-path contract verification, experience knowledge base, and **24-tool JSON-RPC 2.0 MCP Server** engine built for autonomous AI coding and optimization agents.

> **Engineering Origin**: EvalLoop was distilled from real-world heterogeneous NPU/GPU kernel tuning loops where autonomous coding agents repeatedly shipped illusory speedups caused by host thermal drift, regressed boundary tensor shapes while improving aggregate averages, or wasted build budgets endlessly tweaking dead optimization tracks. We abstracted those hard-won safeguards into a zero-runtime-dependency pure MoonBit 1.0 engine that works across any quantitative optimization domain. Ready-to-use `CLAUDE.md` / Agent MCP workflow instructions live in [examples/agent_mcp_prompt.md](examples/agent_mcp_prompt.md).

Whether an AI agent is tuning **Web/microservice latency, SQL query plans, CLI/compiler algorithms, LLM prompts & RAG pass rates, ML hyperparameters, or GPU/NPU kernels**, EvalLoop compiles from a single zero-runtime-dependency MoonBit codebase into both a **native CLI/MCP binary** and an **offline bilingual browser Workbench** ([try it live](https://hlyyy056.github.io/evalloop/) — including the live **Real Native CPU MoonBit CSV Parser** replay scenario).

### Weighted performance improved by +4.10% — why did EvalLoop still revert?

![EvalLoop v0.9.3 Guardrail Red-Line Revert Workbench](https://raw.githubusercontent.com/HLyyy056/evalloop/main/docs/assets/workbench-guard-veto.png)

> *In [Step 5 of the live SQL Planner Workbench](https://hlyyy056.github.io/evalloop/?step=5), primary workload `olap_skew_join` improved +5.88% (lifting aggregate weighted latency by +4.10%), yet guard case `oltp_point_lookup` crossed its frozen `40.80 ms` (2.0%) red line (-6.50%). EvalLoop immediately reverted the candidate, preserved `best-1`, and auto-locked the `join_algo` track to guide the next pivot.*

---

## Quantitative Impact Proof (1,000 Monte Carlo Sessions on Real Native Binary)

Reproduced directly by `scripts/benchmark_eval_impact.py` invoking the compiled native `evalloop` binary across **1,000 sessions** (200 sessions × 5 stress regimes, identical relative measurement noise and **shared AR(1)+drift realizations** across A-B-A and ABBA, seed `202612`; full methodology in [benchmarks/IMPACT_REPORT.md](benchmarks/IMPACT_REPORT.md)):

| Stress Regime (200 Sessions Each) | Metric | Naive Mean Greedy | Simple Median Script | **EvalLoop v0.9.3** |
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

## What Makes v0.9.3 Production-Grade

- **Bundle Handoff Consistency, Full-Artifact Export Audit, Truthful `verification_scope` & External Python Repo Onboarding (`sdk/python/evalloop_sdk/loop.py`, `scripts/check_bundle_handoff_and_scope.py`, `scripts/check_onboarding_and_export_contract.py`, `docs/QUICKSTART_10MIN.md`, `benchmarks/external_python_onboarding/CASE_STUDY.md`)**: `export_bundle()` refuses to package a session if `sdk_manifest.json` lags behind `session.wal.jsonl` **or if any supplied artifact (active snapshots AND reverted historical candidates) disagrees with its WAL-recorded digest** (cleaning up partial output on error); `EvalLoop.verify_bundle(..., require_sdk_manifest=True)` separates WAL integrity (`wal_and_artifacts_verified`) from SDK resumability (`sdk_manifest_consistent`, `sdk_manifest_issues`, `repair_recommended`), while opt-in `require_sdk_manifest=False` supports pure-native WAL+config bundles. `verify_provenance()`, `verify_bundle()`, and `repair_manifest()` report truthful `verification_scope["artifacts"]` (`live_hashed | explicit_digest | custom_fingerprint | mixed | not_checked`) plus per-artifact `artifact_verification_origins`. Validated via `scripts/check_bundle_handoff_and_scope.py` (25/25), `scripts/check_onboarding_and_export_contract.py` (12/12, deterministic `Pass`/`Retest`/`Reject` + full-artifact export audit + disjoint holdout file-open spy), and a clean-room external Python repo integration benchmark against unmodified upstream `hukkin/tomli` (MIT, pinned commit `43a86ade...`, **48-line** standalone adapter `< 50` lines, 0 EvalLoop core edits, explicit separation of upstream BurntSushi compliance tests vs. `benchmark/data.toml` dev timing vs. a **disjoint 6-file `holdout_corpus/*.toml`**, retest-aware driver persisting artifacts before checks, full WAL-bound input hashes, Env-A → delete → Env-B bundle handoff + manifest-lag repair).

- **WAL-Chained Cryptographic Provenance, Live Input Consistency, Atomic Manifest Recovery & Cross-Machine Verification (`ledger/governance.mbt`, `engine/`, `mcp/`, `cmd/evalloop/`, `report/`, `sdk/python/evalloop_sdk/provenance.py`, `scripts/check_provenance_contract.py`, `scripts/check_live_inputs_and_manifest_recovery.py`)**: Binds immutable dataset & evaluator SHA-256 provenance (`SessionProvenance`) inside the WAL genesis `SessionInit` config hash and embeds every baseline, proposal, promotion, and Pareto `ArtifactDigest` directly inside the SHA-256 hash-chained `session.wal.jsonl`. With `require_artifact_digests: true` (default in Python SDK), every `calibrate`, `propose`, `dev`, `confirm`, and `holdout` settlement verifies both artifact digests and live `dataset_sha256` / `evaluator_sha256` against the WAL with zero cost on rejection — preventing mid-session dataset/evaluator refreshes from altering the winner or attributing new scores to old provenance, and defeating even direct `sdk_manifest.json` forgery. The SDK retains local input paths in memory only (never serialized), re-verifies before/after every callback (`input_check_mode="full"` default or `"stat_fast"`), reports explicit `verification_scope` on `verify_provenance()`/`verify_bundle()`, writes `sdk_manifest.json` atomically (`temp + fsync + os.replace`), and provides WAL-authoritative `EvalLoop.repair_manifest()` for controlled recovery when a disk-full error or crash leaves `sdk_manifest.json` lagging behind `session.wal.jsonl`. Exposes read-only MCP tool #24 (`evalloop_verify_provenance`), native CLI `evalloop verify-provenance --run-dir ... --require-active`, Markdown/HTML provenance report tables, portable `sha256_file` / `sha256_tree` / `Candidate.from_path` / `SessionProvenanceSpec.from_paths`, and host-path-free cross-machine bundles (`loop.export_bundle()` / `EvalLoop.verify_bundle()`). Enforced in CI via `scripts/check_provenance_contract.py` (15/15), `scripts/check_live_inputs_and_manifest_recovery.py` (26/26), and [`examples/sdk_cross_machine_demo.py`](examples/sdk_cross_machine_demo.py).
- **Universal Python SDK with Content-Digest Identity Binding, Confirmation & Crash Recovery (`sdk/python/evalloop_sdk/`, `engine/config.mbt`, `engine/transitions.mbt`, `scripts/check_reference_contract.py`, `scripts/check_sdk_identity.py`)**: Zero-dependency Python SDK exposing four core elements (`EvalLoop(baseline, evaluate, objectives, constraints)` + `loop.evaluate(candidate)` + `loop.confirm()` + `loop.retest_holdout()` + `loop.resume_pending()` + `loop.cancel_pending()` + `EvalLoop.resume()`), driving compiled native `evalloop mcp` with built-in `PairedBinary.from_outcomes`, `AbaSamples.measure`, `Scalar`, `Candidate.from_path`, and `compute_candidate_digest` helpers. Prevents silent baseline fallback on incomplete resume, blocks overwriting snapshot-bound candidate IDs or colliding with the engine's `best-N` snapshot namespace, validates exact registered pending candidates before holdout/confirmation callbacks, and cross-checks both `sdk_manifest.json` and the MoonBit WAL SHA-256 chain to fail closed on cross-process same-ID payload substitution, live in-place disk mutation, or manifest forgery. Backed by engine-level `ComparisonMode` (`ChainedBest` vs non-compounding `FixedBaseline`), explicit `baseline_snapshot_id` validation (`require_baseline_snapshot_id: true`), Pareto dominance protection, and `Clean` WAL recovery. Verified via `scripts/check_reference_contract.py` (3/3), `scripts/check_sdk_identity.py` (23/23), `scripts/check_provenance_contract.py` (15/15), Python SDK `unittest` (8/8), and three independent cross-domain demos ([`examples/sdk_retrieval_demo.py`](examples/sdk_retrieval_demo.py), [`examples/sdk_cpu_demo.py`](examples/sdk_cpu_demo.py), and [`examples/sdk_cross_machine_demo.py`](examples/sdk_cross_machine_demo.py)).

- **Frozen Cross-Phase `MetricModality` Contract & Unified Warmup Exemption (`stat/multi_objective.mbt`, `engine/transitions.mbt`, `engine/multi_objective.mbt`, `engine/holdout.mbt`, `ledger/event.mbt`)**: Pins each metric's observation modality (`PairedBinary | ContinuousAba | DeterministicScalar`) and optional `sample_unit` explicitly in `MetricSpec` (or TOFU-binds from the first dev evaluation for legacy unpinned configs; never inferred from baseline calibration summaries). Rejects modality switches (such as replacing per-query `PairedBinary` outcomes with 100×10 batch means whose median masks a `90% → 74%` regression, or retry `rates`) across dev, confirmation, holdout, retry, and WAL reload with `ConfigMismatch` before mutating state or burning retries; protects legacy untyped WALs with `legacy_untyped_mo_metrics` (export recovered state into a new session with explicit `MetricSpec.modality`, since WAL recovery enforces the original `SessionInit` config hash); **exempts `DeterministicScalar` (`Max`/`Min`/`Sum`, `n = 1`) from `warmup_drop` across baseline calibration, first untagged scalar evaluation, holdout, and retry**; **fails closed** on ambiguous untagged `Max`/`Min`/`Sum` baselines under `warmup_drop > 0`; and **persists `baseline_constraint_statuses` in `BaselineCalibrated`**. Enforced in CI via `scripts/check_mode_contract.py` (6/6) and `scripts/check_warmup_contract.py` (15/15).
- **Real Public Cross-Domain RAG Retrieval Case Study ([`benchmarks/real_rag_case_study/CASE_STUDY.md`](benchmarks/real_rag_case_study/CASE_STUDY.md))**: Evaluates 4 real Python (`numpy`/`scipy.sparse`/`scikit-learn`) lexical retrieval indices on official public **BEIR NFCorpus** (`3,633` PubMed docs, `2,590` `qrels/train.tsv` dev queries, `323` lazy `qrels/test.tsv` holdout queries, plus a pre-registered `319`-query `qrels/dev.tsv` additional split; zero raw text or dataset archive committed) with explicit `MetricSpec.modality` + `sample_unit`, pre-committed budgets (`3,000,000` B / `10,000,000` B), independent A1 → B → A2 timings (`batch_sparse_score_ms <= 30 ms`, matmul pass only), and `doc_csr_bytes` (`float32` CSR footprint only). Demonstrates all three real outcomes side-by-side: **Revert** (`h-01` over tight cap `ConstraintViolated`, `h-02` `NoGain`), **Promote** (`h-03-bm25-compact` tight `test.tsv` `50.46% → 60.06%`, `+47/−16`; `h-01` loose `test.tsv` `60.99%`; exploratory `BM25 → bigrams` `+19/−16`, `p = 0.7359`, `3.50×` CSR bytes), and **Retest / PendingHoldout** (pre-registered `qrels/dev.tsv`, `49.84% → 52.98%`, `+31/−21`, `UncertainBoundary`, 0 promotions).
- **Baseline `ConstraintStat` Parity, Infeasible Baseline Gating & Order-Invariant `Sum` (`engine/transitions.mbt`, `stat/multi_objective.mbt`, `engine/holdout.mbt`)**: `calibrate_baseline` evaluates `HardConstraint` metrics via `@stat.evaluate_hard_constraint` (matching candidate semantics for `Max`/`Sum`/`P95`/`P99`/`Mean`/`Min`/`Median`), records `baseline_feasible` / `best_snapshot_feasible`, excludes infeasible baselines from the feasible Pareto frontier and premature `GoalReached` halts, and never resets feasibility on revert/cancel/halt. `ConstraintStat::Sum` uses permutation-invariant `neumaier_sorted_sum` with an explicit ULP boundary guard (`256 * 2^-52 * max(1, |sum_abs|, |limit|)`) and lexicographical holdout case ordering so `21×0.01 + 21×0.09 = 2.10` passes identically in both `A→B` and `B→A` orders and `42×0.02 = 0.84` passes across `1×42`/`2×21`/`3×14` (integer minor units such as `micro_usd` / `bytes` recommended for exact decimal accounting).
- **Tie-Safe Always-Valid Sequential e-Value Early Stopping & `confirmation_recommended` Advisory (`stat/sequential.mbt`, `evalloop sequential`, MCP `evalloop_evaluate_sequential`)**: Default **`null_model=zero_median_sign`** uses separate **directional** sign martingales (`d > 0 -> +1, else -1` for superiority; `d < 0 -> +1, else -1` for regression) matching the exact discrete median definition (`P(D > 0) <= 1/2` and `P(D < 0) <= 1/2`) across **all** zero-median distributions including heavy ties (`50%`–`70%`) and arbitrary skewness (opt-in `symmetric_difference` requires conditional symmetry around `0`). *Applicability boundary*: requires conditional zero-median increments (`P(D_t > 0 | F_{t-1}) <= 1/2`; independent sampling units suffice), not asymmetric zero-mean distributions with non-zero median or strongly correlated streams — every result emits `diff_autocorr_lag1`, `dependence_warning`, **`confirmation_recommended`** (`EarlyStopPromote && (n < 10 || dependence_warning)`), and `assumption_note` (per Howard & Ramdas, arXiv:1906.09712). Across **6,000 synthetic native MCP sessions** ([`benchmarks/SEQUENTIAL_OC_REPORT.md`](benchmarks/SEQUENTIAL_OC_REPORT.md): 11 IID/heavy-tie/power/LLM + 4 AR(1) boundary regimes): Gaussian Null FPR **`0.25%`** (vs **`23.8%`** naive), Cauchy **`1.00%`**, skewed `D` **`1.00%`**, mirror `-D` **`1.75%`**, **`50%`-tie skewed `1.25%`** (vs **`91.5%`** naive; `99.9%` in `v0.6.1`), **`70%`-tie skewed `0.00%`** (vs **`85.5%`** naive), `+10%` speedup **`100.0%` TPR / `79.5%` compute saved**, futility **`99.5%` / `80.0%` saved**, true `+5%` guard **`1.75%` false-futility / `58.8%` saved**, and 500-question LLM binary stream **`28.0%` API cost saved**; AR(1) `rho=0.00/0.25/0.50/0.80` two-sided early-stop rates **`1.75%` / `4.25%` / `18.25%` / `54.75%`** with `dependence_warning` firing on `2.5%` / `29.0%` / `68.8%` / `64.5%`.
- **Unified Multi-Protocol Heterogeneous Pareto & Private Holdout Engine (`stat/multi_objective.mbt`, `engine/multi_objective.mbt`, `engine/holdout.mbt`, `evalloop eval-multi-objective`, `evalloop holdout --multi-objective`, MCP `evalloop_evaluate_multi_objective_holdout`)**: Unifies paired binary (`Exact McNemar`, Wilson `HardConstraint`, Newcombe-Wilson `GuardConstraint`, pooled `1..N` `AggregateRegression`), continuous A-B-A, and scalar `n >= 1` deterministic (`Max`/`Min`/`Sum`) metrics inside a single session with shared Holm-Bonferroni FWER control, mixed-modality holdout protection, configurable **`constraint_stat`** (`Median` default | `Mean` | `P95` | `P99` | `Max` | `Min` | `Sum`, fail-closed `Uncertain` for `P95` `n < 20` / `P99` `n < 100`), unit-invariant anchor baseline calibration (`100 ms == 0.1 s`), strict Pareto antichain tracking + WAL prefix recovery (Case 1f), target-metric declaration enforcement in `propose()`, blocking of legacy single-metric/single-direction evaluators & holdouts, confirmation-run gating on `ParetoTradeOff`, **1..N case aggregate non-inferiority**, **default TOFU `suite_hash` auto-pinning** (surviving WAL replay) plus optional **`manifest_sha256`**, and **Latest Multi-Objective Breakdown** tables in Markdown/HTML reports.
- **Universal Session Protocols, 5 Zero-Config Presets & Reusable GitHub Action (`action.yml`)**: Native paired binary McNemar sessions (`eval-paired-binary` / `evalloop_evaluate_paired_binary_session`, using exact relative gain `diff / base_rate` and enforcing `aba.min_rel_gain` — **23 MCP tools total**), `evalloop init --preset <perf-bench|llm-eval|multi-objective|npu-kernel|rag-eval>`, exception-safe isolated per-candidate-run `--mechanisms` capture (pre-existing files restored verbatim on `none`, `error`, `invalid`, `gap`, and CAS reject), and a composite GitHub Action PR regression gate (`interleaved_result` & `aba_result`, optional `fail-on-drift`, deterministic parser + live negative CI tests).
- **Leak-Free 3-Zone Non-Inferiority Holdout Gate (`evalloop holdout` / `evalloop_evaluate_holdout`)**: Optional `HoldoutPolicy` pauses passing candidates in `AwaitingHoldout` until an isolated private suite is evaluated via **pooled-control (`A1 ++ A2` vs `B`) Bootstrap non-inferiority CIs** (autocorrelation-inflated; shrinks cleanly at `O(1/sqrt(n))`). Confirmed regressions (`reg_low > margin`) hard-`Reject`, confirmed non-inferior candidates (`reg_high <= margin`) `Pass`, and straddling/high-noise boundaries request bounded `Retest` (`max_retests`). Validated across **3,200 real native MCP sessions** ([`benchmarks/HOLDOUT_OC_REPORT.md`](benchmarks/HOLDOUT_OC_REPORT.md)): **`100.0%` Pass** at `0% / σ=1% / n=21` and `0% / σ=2% / n=101` (fixing v0.5.0's `0%` false-rejection bug) and **`0.0%` false Pass** (`100.0%` confirmed reject) at `+5%` suite-wide or single-case (1-of-10) regressions, with **zero holdout `case_id` or timing leakage**.
- **Geometric-Mean Scoring & Guard Minimum Weight Policy**: `ScoringMode::Arithmetic | GeometricMean` with scale-invariant log-space stratified Bootstrap CI (`bootstrap_pooled_multi_case_ci` for Holdout) plus `min_guard_weight_fraction` prevents high-latency cases from dominating weighted suites or starving `Guard` cases.
- **Canonical Runtime Environment Fingerprint Binding & Fail-Closed Execution-Path Contracts**: `EnvironmentFingerprint` (`--env-file` on `calibrate`, `evaluate`, `holdout`, and **`exec-aba` preflight**) hashes sorted `extra` keys canonically, rejects blank `hardware`/`toolchain`, and halts cleanly on mismatch (`EnvironmentDrift`, without locking tracks). `MechanismContract` (`--mechanisms` on `evaluate` and `exec-aba`) verifies declared execution-path routing and **fails closed** when any `hit_cases` **or `forbid_cases`** key is omitted (`missing_telemetry`) or across crash recovery between `EvalCompleted` and `MechanismVerified`. (Note: execution-path hit checks verify route coverage, not full causal ablation.)
- **Sanitized Real Ascend 910B3 NPU Replay (`benchmarks/npu_replay_case_study/`)**: Replays real 21-repeat A1/B/A2 microsecond measurements through compiled `evalloop mcp` under uniform un-tuned strict defaults, contrasting arithmetic vs. geometric mean, auditing marginal `< 1%` historical promotions, running a 54-dev + 10-private-holdout Holdout Gate on `SyncBatchNormGatherStats` (classifying the high-noise 2 μs boundary case as `Retest / UncertainBoundary` — stable under 1-sample `2.44 → 2.42 μs` perturbation — escalating to `Reject / Revert` on exhausted `max_retests=1`, zero leakage), and testing `EnvironmentDrift` halt.

- **Single Authoritative Three-Layer Decision (`EvaluationDecision`)**: Both `evaluate_aba` and native `evaluate_abba` return `statistical_verdict`, `contract_outcome` (`Satisfied` / `Falsified` / `NotApplicable`), and `final_decision` (`Promote` / `PendingConfirmation` / `Revert` / `RetryFix` / `DriftHalt`), uniformly default to `AccuracyStatus::Unverified` across MoonBit library calls, CLI, and MCP, and enforce both `min_abs_gain` and `min_rel_gain` consistently across protocols.
- **Native ABBA Settlement, Raw-Byte `stdout` Verification & Pre-Execution Sample-Size Planner**: `ExperimentEngine::evaluate_abba` enforces single-Primary-case sessions and settles paired ABBA blocks directly into the WAL (`AbbaEvalCompleted`) while `evaluate_interleaved_blocks` enforces unique `block_id`s, counterbalanced `|AB - BA| <= 1` ordering, `min_abs_gain`, and order-bias protection. `evalloop exec-aba --run-dir` performs **atomic task reservation** + CAS settlement, hashes **exact raw `stdout` bytes** via SHA-256 (`--check-stdout-match`, catching leading spaces, trailing TSV tabs, CRLF/LF, and binary diffs; opt-in `--stdout-ignore-whitespace`), and `evalloop plan` / `evalloop_plan_evaluation` (18th MCP tool) checks whether planned blocks/samples can mathematically reach the active `next_eval_alpha` (`2/2^n` Wilcoxon / `2/C(3k,k)` Mann-Whitney) before spending compute.
- **Dual-MCP Concurrency, Active Lease Heartbeat & Strict Confirmation/Failure Binding**: Live task leases (`.evalloop.lease.json` with `runner_owner`) let a second MCP server or `evalloop recover` observe active `Evaluating` jobs without halting them; explicit `evalloop heartbeat` / `evalloop_heartbeat` (`McpAccessKind::LeaseRenew`) renew leases without rewriting the WAL while keeping `ping` strictly read-only. Both settling (`evaluate_aba`/`evaluate_abba`) and failure reporting (`record_eval_failure`, CLI `record-failure --job-id`, MCP `evalloop_record_eval_failure`) strictly require a matching non-empty `job_id`, while `AwaitingConfirmation` forbids anonymous/implicit evaluation until `start_eval()` issues a fresh confirmation `job_id` (with `completed_job_ids` blocking replay).
- **LLM Paired Binary Completeness Guard & Dynamic Confidence Intervals**: `ingest_llm_paired_jsonl` and `stat/paired_binary.mbt` strictly reject duplicate item IDs, enforce `min_coverage = 1.0` (`PairedBinaryVerdict::IncompleteDataset`), and expose exact nominal confidence (`1 - alpha`) dynamically across SVGs, Markdown/HTML reports, and the Workbench.
- **Frozen Server-Side Protocol & Confirmation Gates**: `ExperimentConfig::validate()` enforces `direction == aba.direction` and `weight >= 1e-6`, distinguishes `GoalReachedNormalized` (under cross-round host shift) from raw `GoalReached`, supports optional two-stage independent confirmation (`require_confirmation_run`), enforces Validate-Before-Mutate, requires at least one individually promoting `Primary` case in multi-case suites, and verifies local SHA-256 WAL integrity (offline audit integrity & accidental corruption detection, not an external notary).
- **Verified Multi-Target Test Coverage**: **128 unit & property tests** executed identically on `wasm-gc`, `js`, and `native` (including **30 `moonbitlang/quickcheck` properties totaling 2,420 generated cases per backend**, plus `v0.7.1`–`v0.9.3` cross-phase `MetricModality`, warmup-budget, `baseline_snapshot_id` / `ComparisonMode`, WAL `SessionProvenance` + `ArtifactDigest` + live input-drift enforcement, legacy untyped WAL, and `Clean` frontier-dominated WAL recovery suites), cross-validated against Python `SciPy` (`<= 1e-9` tolerance), `scripts/check_mode_contract.py` (6/6), `scripts/check_warmup_contract.py` (15/15), `scripts/check_reference_contract.py` (3/3), `scripts/check_sdk_identity.py` (23/23), `scripts/check_provenance_contract.py` (15/15), `scripts/check_live_inputs_and_manifest_recovery.py` (26/26), `scripts/check_bundle_handoff_and_scope.py` (25/25), `scripts/check_onboarding_and_export_contract.py` (12/12), Python SDK `unittest` (11/11) + retrieval, CPU & cross-machine acceptance demos + clean-room `hukkin/tomli` external onboarding benchmark (48-line adapter, disjoint holdout corpus), full 24-tool MCP/CLI E2E, 6,000-session synthetic sequential OC benchmark, 3,200-session synthetic Holdout OC benchmark, 5-budget BEIR NFCorpus RAG case study, controlled synthetic multi-objective protocol study, and zero-flake CI `action.yml` (`abba` + `aba` + deterministic parser + live positive/negative regression/accuracy gates) + 5-scenario + 5-way version-parity smoke checks.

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
├── mcp/           Backend-agnostic JSON-RPC 2.0 MCP Server (24 tools incl. verify_provenance, evaluate_sequential, evaluate_multi_objective, evaluate_multi_objective_holdout, evaluate_paired_binary_session, evaluate_holdout, evaluate_abba, plan_evaluation & heartbeat + 4 resources + R/W classifier)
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
    comparison_mode: None,
    require_baseline_snapshot_id: None,
    provenance: None,
    require_artifact_digests: None,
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

### Option C — Auto-Resuming Stdio MCP Server (24 Tools + 4 Resources)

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
