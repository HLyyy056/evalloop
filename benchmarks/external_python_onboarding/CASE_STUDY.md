# External Open-Source Python Repo Integration Benchmark — `hukkin/tomli` (`v0.9.2`)

> **Scope & Honesty Disclosure**: This case study is an **author-executed clean-room integration benchmark** run on macOS ARM64 (`Python 3.13.5`) against a real, unmodified external open-source Python repository (**[`hukkin/tomli`](https://github.com/hukkin/tomli)**, MIT license, pinned commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`). It verifies onboarding ergonomics (< 50-line standalone adapter, zero edits to EvalLoop core, real upstream tests & benchmarks, and two-environment bundle handoff + manifest-lag recovery). It is **not** an independent external human user study or multi-host physical network test; no upstream `hukkin/tomli` source files are vendored into this repository.

---

## Integration Summary

| Check | Measured Result |
|---|---|
| External target repository | `hukkin/tomli` (MIT, commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`) |
| Standalone adapter (`tomli_adapter.py`) | **49 total lines** (`44` non-blank / non-comment LOC; strictly `< 50`) |
| Edits to EvalLoop MoonBit engine or SDK | **0** |
| Upstream correctness oracle | Full upstream `unittest discover -s tests -t .` (`228` valid + `516` invalid BurntSushi TOML compliance fixtures) |
| Dev workload (`benchmark/data.toml`) | Upstream `benchmark/data.toml` (`3,893` bytes × `250` parses/sample, interleaved A1→B→A2, `n=9`, `warmup=1`) |
| Lazy holdout corpus | Upstream `tests/data/valid/**/*.toml` (`228` files × `8` parses/sample; only loaded after `PendingHoldout`) |
| Deterministic resource budget | `patch_bytes <= 2500` B (`Constraint.hard`, `stat="max"`, `modality="deterministic_scalar"`) |
| End-to-end clean-clone runtime | **16.97 s** (`Env-A`: `12.33 s`, `Env-B` handoff + continuation: `2.94 s`) |
| Cumulative verified speedup | **`76.87 ms → 57.91 ms` (+24.66%)** across 2 chained promotions (`v0_baseline → c4_regex_str_key → c5_fused_kv_rule`) |

> **Dogfooding Bonus**: Writing this real external integration immediately uncovered a real SDK parameter-encoding bug (`sdk/python/evalloop_sdk/loop.py` previously encoded Python `int`/`float`/`bool` `Candidate.params` as `["Numeric", ...]` / `["Bool", ...]` instead of MoonBit `ParamValue`'s `["Number", ...]` / `["Flag", ...]`), which was fixed and regression-tested in `v0.9.2`.

---

## Round-by-Round Real Execution Ledger (`artifacts/session.wal.jsonl`)

| Env | Candidate | Reference | Patch Size | `parse_ms` (Ref → Cand) | Rel Gain | Holm `p` | Upstream Tests | Holdout | EvalLoop Verdict |
|---|---|---|---:|---:|---:|---:|---|---|---|
| Env-A | `c1_broken_fast` | `v0_baseline` | `856` B | `76.06 → 68.65` ms | `+9.75%` | `4.3e-7` | **FAIL** (missing ASCII control-char check) | not opened | **Revert (`AccuracyFailed`)** |
| Env-A | `c2_bloated_patch` | `v0_baseline` | **`2,959` B** | `76.43 → 68.89` ms | `+9.87%` | `4.3e-7` | PASS | not opened | **Revert (`ConstraintViolated: patch_bytes`)** |
| Env-A | `c3_noop_alias` | `v0_baseline` | `285` B | `76.56 → 77.57` ms | `-1.31%` | `2.06e-4` | PASS | not opened | **Revert (`Regress`)** |
| Env-A | `c4_regex_str_key` | `v0_baseline` | `882` B | `76.77 → 69.24` ms | **`+9.82%`** | `4.3e-7` | PASS (18/18 suites) | **Pass** | **Promote (`best-1`)** |
| **Env-B (resumed)** | `c5_fused_kv_rule` | **`c4_regex_str_key`** | `2,479` B | `69.21 → 57.82` ms | **`+16.46%`** | `4.3e-7` | PASS (18/18 suites) | **Pass** | **Promote (`best-2`, +24.66% cum.)** |

---

## Two-Environment Clean-Room Handoff & `v0.9.2` Safeguards

After Environment A promoted `c4_regex_str_key` and called `export_bundle()`, **Environment A's entire working directory was deleted (`shutil.rmtree`)**. Environment B started from a fresh checkout of `hukkin/tomli@43a86ade...`, `tomli_adapter.py`, and the portable bundle:

1. **Clean bundle verification (`EvalLoop.verify_bundle`)**: `verified = true`, `wal_and_artifacts_verified = true`, `sdk_manifest_consistent = true`, `repair_recommended = false`, truthful `verification_scope = {"dataset": "live_path_hashed", "evaluator": "live_path_hashed", "artifacts": "live_hashed"}`.
2. **Deliberate manifest-lag recovery drill (`v0.9.2` P2-1)**: On a separate bundle copy with `sdk_manifest.json` rolled back to `v0_baseline`:
   - `EvalLoop.verify_bundle()` returned `verified = false`, `wal_and_artifacts_verified = true`, `sdk_manifest_consistent = false`, `repair_recommended = true`.
   - `EvalLoop.resume()` failed closed (`EvalLoopStateError`).
   - `EvalLoop.repair_manifest()` rebuilt `sdk_manifest.json` authoritatively from `session.wal.jsonl` (reporting truthful `verification_scope`).
   - Re-running `EvalLoop.verify_bundle()` returned `verified = true` and `sdk_manifest_consistent = true`.
3. **Chained continuation on Environment B**: `EvalLoop.resume()` recovered `Clean` (`best_candidate_id == "c4_regex_str_key"`), evaluated `c5_fused_kv_rule` directly against `c4_regex_str_key`, verified holdout, and promoted `best-2`.
4. **Zero-Python native CLI verification**: `evalloop verify-provenance --run-dir <bundle_dir> --dataset-sha256 ... --evaluator-sha256 ... --artifacts-json ... --require-active` returned `verified: true` against the `29`-entry SHA-256 hash-chained WAL (`tip: 0ae2780a73a9`).

---

## Reproducibility

```bash
# Build native engine once (or pass --binary ~/.moon/bin/evalloop)
moon build --target native --release cmd/evalloop

# Run clean-clone end-to-end study (clones pinned hukkin/tomli into isolated temp dirs,
# writes outputs to benchmarks/external_python_onboarding/rerun/ without mutating artifacts/)
python3 -W error::ResourceWarning benchmarks/external_python_onboarding/run_onboarding_study.py

# Or pass an existing local checkout of hukkin/tomli:
python3 -W error::ResourceWarning benchmarks/external_python_onboarding/run_onboarding_study.py --tomli-dir /path/to/tomli
```

Archived outputs in [`artifacts/`](artifacts/):
- [`artifacts/session.wal.jsonl`](artifacts/session.wal.jsonl) — 29-entry SHA-256 hash-chained WAL (`Clean` recovery)
- [`artifacts/report.md`](artifacts/report.md) — Engine-generated Markdown diagnostic & provenance audit report
- [`artifacts/summary.json`](artifacts/summary.json) — Structured metrics, adapter LOC, timings, and handoff checks

## Upstream Attribution

- Target benchmark repository: [`hukkin/tomli`](https://github.com/hukkin/tomli) — Copyright (c) 2021 Taneli Hukkinen, MIT License (cloned dynamically at runtime at commit `43a86ade8b795c6ef9b4ec53372a607cd1ed426f`; zero upstream source code is committed in this repository).
