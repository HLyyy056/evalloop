# Changelog

All notable changes to `HLyyy056/evalloop` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
