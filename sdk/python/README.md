# EvalLoop Python SDK (`evalloop-sdk`, v0.9.3)

Zero-dependency Python wrapper around the compiled native **EvalLoop** MoonBit engine (`evalloop mcp`). You provide four things:

1. **`baseline`** — your initial reference `Candidate` (or `Candidate.from_path("v0", artifact_file)` for real disk artifacts)
2. **`evaluate(reference, candidate, split)`** — how to run and measure a pair (`split` is `"calibrate"`, `"dev"`, or lazily `"holdout"`)
3. **`objectives`** — what to improve (`Objective`)
4. **`constraints`** — hard budgets or non-regression guardrails (`Constraint.hard` / `Constraint.guard`)

EvalLoop handles anti-noise statistics (Exact McNemar, Mann-Whitney U, stratified Bootstrap, Holm-Bonferroni), explicit `baseline_snapshot_id` reference binding, WAL-chained `SessionProvenance` (dataset + evaluator SHA-256) and `ArtifactDigest` enforcement (`require_artifact_digests=True`), independent confirmation passes (`confirm()`), cross-phase modality freezing, lazy holdout gating (`retest_holdout()`), exception interruption recovery (`resume_pending()` / `cancel_pending()`), portable cross-machine verification bundles (`export_bundle()` / `verify_bundle()`), automatic reversion, and crash-safe WAL recovery.

## 10-Minute Quickstart

> For a full step-by-step onboarding walkthrough (including responsibility boundaries, bundle handoff, manifest repair, and a **48-line** integration against unmodified upstream `hukkin/tomli` with a disjoint holdout corpus), see [`docs/QUICKSTART_10MIN.md`](../../docs/QUICKSTART_10MIN.md).

### 1. Install or build the native `evalloop` binary

```bash
moon install HLyyy056/evalloop/cmd/evalloop
# Or from a repo checkout:
# moon build --target native --release cmd/evalloop
```

### 2. Install the Python SDK (zero third-party dependencies, Python 3.10+)

```bash
pip install -e sdk/python
# Or run directly with PYTHONPATH=sdk/python
```

### 3. Run multi-round optimization in ~30 lines

```python
from evalloop_sdk import (
    AbaSamples,
    Candidate,
    Constraint,
    EvalLoop,
    EvalObservation,
    Objective,
    PairedBinary,
    Scalar,
)

def evaluate(reference: Candidate, candidate: Candidate, split: str) -> EvalObservation:
    ref_hits, cand_hits = score_queries(reference.payload, candidate.payload, split)
    aba = AbaSamples.measure(
        lambda: run_batch(reference.payload, split),
        lambda: run_batch(candidate.payload, split),
        n=9,
        warmup=1,
    )
    return EvalObservation(
        metrics={
            "hit_at_5": PairedBinary.from_outcomes(ref_hits, cand_hits),
            "latency_ms": aba,
            "index_bytes": Scalar(baseline=index_size(reference), candidate=index_size(candidate)),
        },
        accuracy_passed=True,
    )

with EvalLoop(
    baseline=Candidate(id="v0-title", payload=base_index),
    evaluate=evaluate,
    objectives=[
        Objective("hit_at_5", direction="higher", modality="paired_binary", sample_unit="per_query", min_rel_gain=0.02),
    ],
    constraints=[
        Constraint.hard("index_bytes", max_value=3_000_000, stat="max", modality="deterministic_scalar"),
        Constraint.hard("latency_ms", max_value=30.0, stat="median", modality="continuous_aba"),
    ],
    mode="chained_best",   # or "fixed_baseline"
    holdout=True,          # split="holdout" is ONLY called after PendingHoldout
    run_dir="./evalloop_run",
) as loop:
    for cand in candidates:
        res = loop.evaluate(cand)
        print(res.reference_id, "->", res.candidate_id, res.decision, res.explanation)

# Crash-safe recovery & audit report
with EvalLoop.resume("./evalloop_run", candidates_by_id=all_by_id, evaluate=evaluate) as restored:
    print("Recovered:", restored.recovery_outcome, "best:", restored.best_candidate_id)
    print(restored.report(format="markdown"))
```

## Cryptographic Provenance, Bundle Handoff & Truthful Audit Scope (v0.9.3)

- **Engine/WAL-level provenance & artifact digests**: Pass `session_provenance=SessionProvenanceSpec.from_paths(dataset_path=..., evaluator_path=...)` and `Candidate.from_path(id, path)` (or `Candidate(digest=...)` / `fingerprint_fn=...`). With `require_artifact_digests=True` (default), the MoonBit engine hashes `SessionProvenance` into the genesis `SessionInit` WAL entry and embeds every baseline, proposal, promotion, and Pareto `ArtifactDigest` directly inside the SHA-256 hash-chained `session.wal.jsonl`. Every `calibrate`, `propose`, `dev`, `confirm`, and `holdout` settlement verifies both artifact digests and live `dataset_sha256` / `evaluator_sha256` against the WAL with zero budget spent on mismatch.
- **Live in-session input consistency**: `SessionProvenanceSpec.from_paths()` retains host-local paths in memory only (never serialized into config, WAL, manifest, or bundles). The SDK automatically re-verifies bound dataset & evaluator files before `propose`, before and after every `calibrate`/`dev`/`confirm`/`holdout` callback, inside unargumented `loop.verify_provenance()`, and before/after `export_bundle()`. Use default `input_check_mode="full"` (strict SHA-256) or opt-in `input_check_mode="stat_fast"` (metadata fast-path between callbacks with automatic full SHA-256 fallback on change, plus full SHA-256 on init/resume/verify/export).
- **Bundle handoff consistency, full-artifact export audit & WAL-authoritative `repair_manifest()` (v0.9.2–v0.9.3)**:
  - `export_bundle()` validates `sdk_manifest.json` against `session.wal.jsonl` **and verifies every supplied artifact (active snapshots AND reverted historical candidates) both pre- and post-copy** before finalizing `bundle_manifest.json`, failing fast with the offending candidate ID and cleaning up any partial output on mismatch; accepts optional `extra_metadata` for reproducible input pinning.
  - `EvalLoop.verify_bundle(bundle_dir, require_sdk_manifest=True)` separates WAL cryptographic integrity (`wal_and_artifacts_verified`) from SDK resumability (`sdk_manifest_consistent`, `sdk_manifest_issues`, `repair_recommended`). Under strict default `require_sdk_manifest=True`, `verified=True` guarantees direct `EvalLoop.resume()` succeeds; pass `require_sdk_manifest=False` for read-only pure-native WAL+config bundles without `sdk_manifest.json`.
  - Call `EvalLoop.repair_manifest(run_dir, candidates_by_id=..., dataset_path=..., evaluator_path=...)` to reconstruct a lagging or corrupted `sdk_manifest.json` directly from the SHA-256 WAL hash chain after verifying all active artifacts and provenance.
- **Truthful `verification_scope` & `artifact_verification_origins` (v0.9.2)**: `verify_provenance()`, `verify_bundle()`, and `repair_manifest()` never hardcode `"live_hashed"`. Instead, `verification_scope["artifacts"]` honestly reports `"live_hashed"`, `"explicit_digest"`, `"custom_fingerprint"`, `"mixed"`, or `"not_checked"`, alongside per-artifact `"artifact_verification_origins": {artifact_id: origin}`.
- **Typed `Candidate.params` encoding (v0.9.2)**: Native Python `int`/`float`, `bool`, and `str` entries in `Candidate(params=...)` serialize directly to MoonBit `ParamValue` constructors (`Number`, `Flag`, `Text`).
- **Portable cross-machine verification bundles**: Call `loop.export_bundle(bundle_dir, artifacts_by_id=..., dataset_path=..., evaluator_path=...)` to package `session.wal.jsonl`, `config.json`, `sdk_manifest.json`, `report.md`, `bundle_manifest.json`, and relative artifact/dataset/evaluator copies with zero host-specific paths. On any other machine:
  - Python: `EvalLoop.verify_bundle(bundle_dir)` (read-only) and `EvalLoop.resume(bundle_dir, ...)`
  - Pure native CLI (zero Python required): `evalloop verify-provenance --run-dir <bundle_dir> --dataset-sha256 sha256:... --evaluator-sha256 sha256:... --artifacts-json artifacts.json --require-active`
- **No holdout substitution & interruption recovery**: `retest_holdout()`, `confirm()`, `resume_pending()`, and `cancel_pending()` validate the exact registered pending candidate, live content digest, and reference snapshot before running your callback.

## Runnable Cross-Domain Acceptance Examples

- **Real external Python repo onboarding benchmark (`hukkin/tomli`, 48-line adapter, disjoint holdout corpus)** (`benchmarks/external_python_onboarding/run_onboarding_study.py`): unmodified upstream `hukkin/tomli` (MIT, pinned commit `43a86ade...`), zero edits to EvalLoop core, explicit separation of upstream BurntSushi compliance tests (`228` valid + `516` invalid TOML fixtures), dev timing (`benchmark/data.toml`), and a disjoint 6-file `holdout_corpus/*.toml`, retest-aware `evaluate_candidate_with_retest`, full WAL-bound input hashes, `patch_bytes <= 2500` budget, and two-environment bundle handoff with manifest-lag detection & `repair_manifest()`.
- **Cross-machine external-artifact provenance demo** (`examples/sdk_cross_machine_demo.py`): real standalone files on disk (`dataset/`, `evaluator.py`, versioned rule artifact `.json` files), proving exact parity between an uninterrupted Machine A run and a crash → `export_bundle()` → delete Machine A → independent verification & `EvalLoop.resume()` on Machine B.
- **Retrieval workload** (`examples/sdk_retrieval_demo.py`): real lexical retrieval over a zero-download built-in 240-document corpus, demonstrating over-budget revert, multi-round winner tracking (`v0 → best-1`), weaker candidate rejection against the updated winner, lazy holdout, and `EvalLoop.resume()` parity. (For the full official BEIR NFCorpus study with `--zip-path`, see `benchmarks/real_rag_case_study/run_rag_study.py`.)
- **Independent CPU workload** (`examples/sdk_cpu_demo.py`): the exact same SDK driving a real CPU log-aggregation workload with wall-clock `AbaSamples.measure()`, exact SHA-256 output correctness verification, a deterministic simulated memory-budget `DeterministicScalar` constraint (`peak_mem_kb`), wrong-fast rejection, consecutive 2-round speedup promotion (`v0 → best-1 → best-2`), and WAL recovery.
