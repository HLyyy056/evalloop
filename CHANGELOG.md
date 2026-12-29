# Changelog

All notable changes to `HLyyy056/evalloop` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-12-29

### Fixed (5 Adversarial Audit P0 Vulnerabilities)
- **P0-1 (`engine`)**: Hardened `evaluate_aba()` to reject unknown, duplicate, or missing `case_id`s, overwrite incoming `weight`, `role`, and `max_regression_ratio` from frozen `ExperimentConfig.cases`, and actively enforce `Hypothesis.falsification` (`expected_direction` and `min_expected_rel_gain`, reverting under-performing gains as `"falsified"`).
- **P0-2 (`cmd/evalloop`, `mcp`, `ledger`, `engine`)**: Eliminated multi-process `--run-dir` WAL clobbering via cross-process atomic directory lock (`.evalloop.lock` with backoff & 30s stale-lock reclamation) and strict read/write separation (`McpAccessKind`: `StatelessRead` / `SessionRead` / `SessionMutate`). Added `SessionInit` config fingerprint verification, ensured complete JSON entries with bad SHA-256 hashes always raise `HashChainBroken` even on the last line under `tolerate_torn_tail=true`, and preserved `new_bottlenecks` across unsettled `EvalCompleted` crash recovery.
- **P0-3 (`engine`, `ledger`)**: Tracked `compounded_gain_factor` and `last_env_shift_ratio` across promotions so global cross-round host slowdowns/speedups never degrade cumulative `best_metric` or invert cumulative gain monotonicity.
- **P0-4 (`stat`)**: Fixed multi-case strict significance so tiny-weight significant cases + large-weight noisy cases can no longer combine into false promotions, by computing a **stratified suite-level weighted Bootstrap CI** alongside **Holm-Bonferroni** adjusted Primary p-values.
- **P0-5 (`engine`)**: Implemented strict **Validate-Before-Mutate** and `job_id` binding in `evaluate_aba()` so invalid requests never deduct `evals_used` or leave the engine stuck in `Evaluating`.

### Added
- **`stat`**: Stratified 3-window conservative Bootstrap CI `(A1*, B*, A2*)`; exact `effective_p_value` precedence; exact $O((n+m)\log(n+m)\log R)$ bit-ordered Hodges-Lehmann shift (removing the 20,000-pair fallback discontinuity); `min_samples_per_window` guard (`InsufficientEvidence`); lag-1 autocorrelation (`autocorr_lag1`, `effective_sample_size`, noise-floor inflation); counterbalanced multi-block `ABBA` design (`stat/interleaved.mbt`, exact/asymptotic Wilcoxon Signed-Rank); paired binary per-item statistics (`stat/paired_binary.mbt`, exact McNemar + Newcombe-Wilson Method 10 CI); clean fixed-precision formatting across all verdicts, KB lessons, and reports; order-invariant `case_id`-derived PRNG seeds.
- **`engine`**: Session-level finite-horizon geometric **Alpha-Spending** (`alpha_for_test`, `alpha_budget`, `alpha_spent`, `next_eval_alpha`) bounding session FWER.
- **`ingest`, `mcp`, `cmd/evalloop`**: Added `ingest_llm_paired_jsonl`, expanded MCP Server to **15 tools** with structured nested JSON Schemas (`evalloop_evaluate_interleaved`, `evalloop_evaluate_paired_binary`), added live interleaved command runner `evalloop exec-aba` (monotonic clock timing + real SHA-256 `--source-files` fingerprinting) and `evalloop paired-binary`.
- **`benchmarks/` & `scripts/`**: Added reproducible 1,000-session Monte Carlo benchmark (`scripts/benchmark_eval_impact.py` → `benchmarks/IMPACT_REPORT.md`) comparing Naive Mean, Simple Median, and real compiled EvalLoop v0.3.0; expanded `verify_stat_scipy.py` (22,500-pair HL, exact McNemar, exact Wilcoxon) and `test_mcp_e2e.py` (multi-process MCP+CLI concurrency & `exec-aba`).
- **Packaging & Safety**: Added `.moonignore` to exclude `docs/evalloop_web.js`, `benchmarks/`, and `scripts/` from `mooncakes.io` archives; replaced unsafe `rm -rf` in `examples/` shell templates with `mktemp -d` and non-empty directory guards; synced `cmd/web/exports.mbt` multi-case `aba_svgs` and `evaluated: false` on gate-rejected steps.

## [0.2.0] - 2026-12-29

### Fixed
- **`engine`**: Fixed live vs. WAL-replay state divergence in `ExperimentEngine::propose()` where `rejections_count` was not incremented on live gate rejections. Added strict `moonbitlang/quickcheck` invariant asserting field-for-field equality (`replayed.status() == eng.status()`). Separated `load_from_wal` (for multi-process CLI lifecycle) from `recover_from_wal` (for explicit crash recovery).
- **`gate`**: Fixed `AdmissionGate::record_promotion()` to clear `seen_buckets` so agents can re-explore parameter buckets on top of a newly promoted best while keeping permanent `seen_fingerprints` source deduplication intact.
- **`stat` & `engine`**: Normalized multi-case `weighted_baseline`, `weighted_candidate`, and `weighted_noise_floor` by `total_weight` in both `calibrate_baseline` and `evaluate_multi_case` (QuickCheck-verified weight scale invariance), and added `warmup_drop` cold-start trimming + `MAD = 0` boundary tests.

### Added
- **`ingest`**: New zero-dependency pure-MoonBit multi-format benchmark adapter package:
  - RFC-4180 `generic_csv` parser with filtering, `warmup_drop`, and bottleneck ranking;
  - `hyperfine_json` (`ingest_hyperfine_json` & `ingest_hyperfine_aba`);
  - `llm_eval_jsonl` (extracts `score`/`pass`/`latency_ms`, pass rate, and Top-2 failure bottlenecks by `error_type`/`category`);
  - `generic_json` & `generic_jsonl` dot/bracket path extractors (`pytest-benchmark`, `k6`, `wrk`);
  - Lightweight decoupled CSV presets (`ascend_msprof`, `nvidia_ncu`).
- **`mcp` & `cmd/evalloop`**: Expanded MCP Server to **13 tools** (`evalloop_start_eval`, `evalloop_record_eval_failure`, `evalloop_ingest_benchmark`); added complete `--run-dir` universal CLI lifecycle (`init`, `calibrate`, `propose`, `start-eval`, `record-failure`, `evaluate`, `status`, `ingest`, `kb-query`, `report`, `recover`) with atomic `.tmp` + `rename` persistence and automatic MCP WAL resume on startup.
- **`examples/`**: Added cross-domain integration templates (`examples/cli_hyperfine/` & `examples/external_script_loop/`).
- **`report`, `cmd/web` & `docs/`**: Added `"light"` / `"dark"` SVG & HTML themes with collision-free Goal capsule pills, redesigned bilingual Chinese/English Workbench (`docs/index.html`) with 4 cross-domain Story Player scenarios (SQL/Backend, LLM Agent, CLI Drift, Multi-Shape Kernel), visual SHA-256 WAL blockchain inspector, card-based KB retrieval, live browser Ingest playground, and `docs/JUDGE_GUIDE.md`.

## [0.1.0] - 2026-12-29

### Added
- Initial release of pure MoonBit 1.0 `HLyyy056/evalloop` (`stat`, `gate`, `ledger`, `engine`, `kb`, `report`, `mcp`, native CLI, and offline JS Workbench).
