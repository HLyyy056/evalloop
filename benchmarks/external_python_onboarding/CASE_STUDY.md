# External Open-Source Python Repo Integration Benchmark — `hukkin/tomli` (`v0.9.3`)

> **Scope & Honesty Disclosure**: This case study is an **author-executed clean-room integration benchmark** run on macOS ARM64 (`Python 3.13.5`) against a real, unmodified external open-source Python repository (**[`hukkin/tomli`](https://github.com/hukkin/tomli)**, MIT license, pinned commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`). It verifies adapter ergonomics (`< 50` lines), zero edits to EvalLoop core, explicit separation of correctness tests vs. dev timing vs. a **disjoint holdout timing corpus**, retest-aware holdout control flow, full WAL-bound reproducibility metadata, and two-environment bundle handoff + manifest-lag recovery. It is **not** an independent external human user study or multi-host physical network test; no upstream `hukkin/tomli` source files are vendored into this repository. Performance deltas below are specific to this host, Python 3.13.5, and the recorded batch sizes (`dev_iters=250`, `holdout_iters=25`, `aba_n=9`); on noisy hosts, the engine may conservatively emit `PendingHoldout / Retest` and invoke `retest_holdout()` within budget rather than forcing single-shot promotion.

---

## Integration Summary & Explicit Three-Way Data Separation

| Role / Check | Concrete Source & Measured Result |
|---|---|
| External target repository | `hukkin/tomli` (MIT, commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`, `src/` SHA-256 `2cca7c1d...`, `tests/` SHA-256 `04ce944f...`) |
| Standalone adapter (`tomli_adapter.py`) | **48 total lines** (`43` non-blank / non-comment LOC; CI-enforced `< 50` lines) |
| Edits to EvalLoop MoonBit engine or SDK | **0** |
| **1. Correctness oracle** (every candidate) | Full upstream `unittest discover -s tests -t .` (`228` valid + `516` invalid BurntSushi TOML compliance fixtures; `11` non-UTF-8 invalid files skipped by upstream test logic) |
| **2. Dev timing workload** (`calibrate` & `dev`) | Upstream `benchmark/data.toml` (`3,893` B × `250` parses/sample, interleaved A1→B→A2, `n=9`, `warmup=1`) |
| **3. Disjoint holdout timing corpus** (`holdout` only) | Original 6-file corpus [`holdout_corpus/*.toml`](holdout_corpus/) (`11,502` B × `25` parses/sample, `sha256:d19a4129...`) — **completely disjoint from upstream `tomli` tests & benchmarks**, never opened during `calibrate` or `dev` (verified in CI by `scripts/check_onboarding_and_export_contract.py`) |
| Deterministic resource budget | `patch_bytes <= 2500` B (`Constraint.hard`, `stat="max"`, `modality="deterministic_scalar"`) |
| Reproducible input pinning | `upstream_repo`, `upstream_commit`, `upstream_src_sha256`, `upstream_tests_sha256`, `holdout_corpus_sha256`, `holdout_corpus_files`, `dev_iters`, `holdout_iters`, `aba_n`, `holdout_max_retests`, `python_version`, and `platform` are all locked inside WAL `SessionProvenance.extra` and `bundle_manifest.json` |
| End-to-end clean-clone runtime (archived run) | **16.41 s** (`Env-A`: `12.14 s`, `Env-B` handoff + continuation: `2.86 s`) |
| Archived chained speedup (`benchmark/data.toml`) | **`73.73 ms → 56.70 ms` (+23.10% chained cumulative)** across 2 promotions (`v0_baseline → c4_regex_str_key → c5_fused_kv_rule`, `holdout_retests_used = 0` on both in this run) |

---

## Round-by-Round Archived Execution Ledger (`artifacts/session.wal.jsonl`)

| Env | Candidate | Reference | Patch Size | `parse_ms` (Ref → Cand) | Rel Gain | Holm `p` | Upstream Tests | Disjoint Holdout (`retests`) | EvalLoop Verdict |
|---|---|---|---:|---:|---:|---:|---|---|---|
| Env-A | `c1_broken_fast` | `v0_baseline` | `856` B | `73.84 → 66.54` ms | `+9.88%` | `4.3e-7` | **FAIL** (missing ASCII control-char check) | not opened | **Revert (`AccuracyFailed`)** |
| Env-A | `c2_bloated_patch` | `v0_baseline` | **`2,959` B** | `73.92 → 66.98` ms | `+9.39%` | `4.3e-7` | PASS | not opened | **Revert (`ConstraintViolated: patch_bytes`)** |
| Env-A | `c3_noop_alias` | `v0_baseline` | `285` B | `74.43 → 75.04` ms | `-0.82%` | `0.403310` | PASS | not opened | **Revert (`InsufficientEvidence`)** |
| Env-A | `c4_regex_str_key` | `v0_baseline` | `882` B | `74.41 → 67.49` ms | **`+9.30%`** | `4.3e-7` | PASS (18/18 suites) | **Pass (`0` retests)** | **Promote (`best-1`)** |
| **Env-B (resumed)** | `c5_fused_kv_rule` | **`c4_regex_str_key`** | `2,479` B | `67.14 → 56.93` ms | **`+15.21%`** | `4.3e-7` | PASS (18/18 suites) | **Pass (`0` retests)** | **Promote (`best-2`, +23.10% cum.)** |

---

## Retest Handling, Artifact Persistence & Two-Environment Handoff

1. **Retest-aware driver (`evaluate_candidate_with_retest`)**: On noisy hosts where the disjoint holdout falls in `UncertainBoundary` (`PendingHoldout / Retest`), `run_onboarding_study.py` automatically invokes `loop.retest_holdout(candidate)` up to `--holdout-max-retests` (default `2`), logs every attempt in `summary.json`, and **always persists `session.wal.jsonl`, `report.md`, and `summary.json` to `--out-dir` before any optional `--require-promote` check**. Deterministic `Pass`, `Retest → Pass`, `Retest → Exhausted → Revert`, and `Reject` control flows are tested unconditionally in CI by `scripts/check_onboarding_and_export_contract.py` (12/12).
2. **Two-environment clean-room handoff**: After Environment A exports `handoff_bundle` (with full pre- & post-copy digest verification over all active and reverted artifacts) and deletes `env_a/`, Environment B:
   - Verifies the clean bundle (`verified=True`, `wal_and_artifacts_verified=True`, `sdk_manifest_consistent=True`, truthful `verification_scope`);
   - Exercises deliberate `sdk_manifest.json` lag (`verify_bundle` flags `sdk_manifest_consistent=False, repair_recommended=True` → `resume()` fails closed → `repair_manifest()` rebuilds from WAL → `verify_bundle()` returns `True`);
   - Resumes cleanly (`Clean`, `best_candidate_id == "c4_regex_str_key"`), evaluates `c5_fused_kv_rule` against `c4_regex_str_key`, and validates the final 29-entry SHA-256 WAL via zero-Python native CLI `evalloop verify-provenance --require-active`.

---

## Reproducibility

```bash
# Build native engine once (or pass --binary ~/.moon/bin/evalloop)
moon build --target native --release cmd/evalloop

# Run clean-clone end-to-end study (clones pinned hukkin/tomli into isolated temp dirs,
# saves WAL/report/summary to benchmarks/external_python_onboarding/rerun/ without mutating artifacts/;
# handles holdout Retest gracefully without forcing single-shot promotion)
python3 -W error::ResourceWarning benchmarks/external_python_onboarding/run_onboarding_study.py

# Deterministic CI contract gate (Pass / Retest->Pass / Retest->Revert / Reject + export_bundle
# full-artifact digest audit + disjoint holdout file-open spy):
python3 -W error::ResourceWarning scripts/check_onboarding_and_export_contract.py
```

Archived outputs in [`artifacts/`](artifacts/):
- [`artifacts/session.wal.jsonl`](artifacts/session.wal.jsonl) — 29-entry SHA-256 hash-chained WAL (`Clean` recovery, tip `459fd6b3aadf`)
- [`artifacts/report.md`](artifacts/report.md) — Engine-generated Markdown diagnostic & provenance audit report
- [`artifacts/summary.json`](artifacts/summary.json) — Structured metrics, adapter LOC, full reproducible input hashes, timings, retest history, and handoff checks

## Upstream Attribution

- Target benchmark repository: [`hukkin/tomli`](https://github.com/hukkin/tomli) — Copyright (c) 2021 Taneli Hukkinen, MIT License (cloned dynamically at runtime at commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`; zero upstream source code is committed in this repository).
- Disjoint holdout timing fixtures in [`holdout_corpus/`](holdout_corpus/) are original MIT-licensed configuration samples authored specifically for EvalLoop.
