# Changelog

All notable changes to `HLyyy056/evalloop` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - 2026-12-29

### Fixed
- **`engine`**: Fixed live vs. WAL-replay state divergence in `ExperimentEngine::propose()` where `rejections_count` was not incremented on live gate rejections. Added strict `moonbitlang/quickcheck` invariant asserting field-for-field equality (`replayed.status() == eng.status()`) across randomized sequences with promotions, duplicate-bucket rejections, locked-track rejections, reversions, and track switches.

### Added
- **`engine` & `ledger`**: Added `reversions_count` to `EngineStatus` and `ReplaySummary` to clearly separate gate rejections (`rejections_count`) from evaluated rollbacks (`reversions_count`), and introduced structured `HaltKind` (`GoalReached`, `DriftCircuitBreaker`, `EvalBudgetExhausted`, `ProposalBudgetExhausted`, `TracksExhausted`, `InterruptedInflight`, `Other`) + `EnginePhase::semantic_label()`.
- **`report`**: Added `"light"` (default modern academic palette) and `"dark"` theme support across `render_trajectory_svg`, `render_aba_distribution_svg`, `render_tracks_svg`, and `render_html_report`; increased axis breathing room (24% Y-padding), added collision-avoiding Goal capsule pills, and annotated key baseline/promoted/reverted markers.
- **`cmd/web` & `docs/`**: Exported `evalloop_run_scenario_themed` (with 6-step interactive snapshots) and `evalloop_inspect_wal` (per-line SHA-256 chain status). Completely redesigned `docs/index.html` with default Simplified Chinese + `中文 / EN` toggle, light/dark theme toggle, 6-Step Interactive Story Player, plain-language A-B-A referee cards, visual SHA-256 WAL blockchain node recovery lab, card-based KB retrieval, and 1-click MCP client setup cards.

## [0.1.0] - 2026-12-29

### Added
- **`stat`**: Robust descriptive statistics (`median`, `quantile`, `iqr`, `raw_mad`, `consistent_mad`, `trimmed_mean`, `summarize`), tie-corrected & exact small-sample `mann_whitney_u` with Cody's rational `erfc`, `hodges_lehmann_shift`, cross-backend deterministic SplitMix64 `bootstrap_median_ci` / `bootstrap_diff_ci`, interleaved `evaluate_aba` drift circuit breaker, and weighted `evaluate_multi_case` regression gate. Cross-validated against Python SciPy / NumPy to `1e-11` accuracy.
- **`gate`**: Strongly-typed `Hypothesis` & `FalsificationSpec` schema, numeric-step & enum parameter bucketing, canonical SHA-256 source fingerprinting, file allowlists, track budgets, and consecutive-failure track locking.
- **`ledger`**: Append-only SHA-256 hash-chained JSONL WAL (`WalLedger`), tamper detection, torn-tail crash recovery (`parse_jsonl`), and pure event-sourcing replay (`replay_entries`).
- **`engine`**: Deterministic 6-phase experimentation FSM (`ExperimentEngine`), build/accuracy fix retries, crash-safe WAL recovery (`recover_from_wal`), and read-only session forensics (`diagnose_session`).
- **`kb`**: Evidence-backed `KnowledgeBase` with automatic WAL harvesting (`VerifiedWin`, `RefutedAntiPattern`, `DriftIncident`), weighted Jaccard + Gaussian RBF context retrieval, JSONL persistence, and Markdown playbook export.
- **`report`**: Pure MoonBit SVG chart generators (`render_trajectory_svg`, `render_aba_distribution_svg`, `render_tracks_svg`), Markdown diagnostic reports, and zero-CDN self-contained HTML dashboards.
- **`mcp`**: Backend-agnostic JSON-RPC 2.0 Model Context Protocol server exposing 10 structured experiment tools and 4 live resources.
- **`cmd/evalloop`**: Native CLI & stdio MCP server executable (`demo`, `stat`, `mcp`, `recover`, `report`, `version`).
- **`cmd/web` & `docs/`**: Compiled JS foreign library and offline single-page GitHub Pages Workbench (`docs/index.html`).
- **Verification & CI**: `moonbitlang/quickcheck` property suites across core packages, Python `scipy` automated cross-validation, Native stdio MCP E2E test suite, executable `README.mbt.md`, and multi-backend GitHub Actions CI.
