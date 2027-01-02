# EvalLoop 10-Minute External Developer Quickstart (`v0.9.3`)

Integrate **EvalLoop** into an existing Python project with **< 50 lines of adapter code**, zero edits to EvalLoop's MoonBit engine, and zero third-party Python dependencies.

---

## Responsibility Boundaries (What You Own vs. What EvalLoop Owns)

Before integrating, keep the boundary between your host project and EvalLoop explicit:

| Responsibility | Owner | Concrete Artifacts |
|---|---|---|
| **Candidate generation** | Host project / AI Agent | Versioned patch/variant files on disk (`Candidate.from_path(id, path)`) |
| **Correctness oracle** | Host project | Your existing unit/compliance test suite (`accuracy_passed=run_project_tests(...)`) |
| **Dev vs. disjoint holdout timing corpora** | Host project | Dev workload (`benchmark/data.toml`) + a **disjoint** holdout corpus (`holdout_corpus/*.toml`, never opened before `split == "holdout"`) |
| **Workload parameters & runtime pinning** | Host project (recorded into WAL) | Pinned upstream commit, `dev_iters`, `holdout_iters`, `aba_n`, Python/OS versions passed via `SessionProvenanceSpec(..., extra={...})` & `export_bundle(..., extra_metadata={...})` |
| **Statistical verdicts & anti-noise gates** | **EvalLoop** | Interleaved A-B-A/ABBA drift checks, exact tie-aware Mann-Whitney/Wilcoxon/McNemar, stratified Bootstrap, Holm-Bonferroni FWER, 3-zone holdout gating (`Pass` / `Retest` / `Reject`) |
| **State machine, WAL integrity & handoff verification** | **EvalLoop** | Frozen protocols, reference-snapshot binding, SHA-256 hash-chained `session.wal.jsonl` (tamper-evident plaintext JSONL, not content encryption), live input drift checks, full-artifact `export_bundle()` digest audit, `verify_bundle()` & `repair_manifest()` |

---

## Step 1 · Install Native Engine & Python SDK (~2 min)

### Option A — Install published MoonBit engine from `mooncakes.io`

```bash
moon install HLyyy056/evalloop/cmd/evalloop
evalloop version   # -> evalloop 0.9.3
```

### Option B — Build from a local clone

```bash
git clone https://github.com/HLyyy056/evalloop.git
cd evalloop
moon build --target native --release cmd/evalloop
```

### Install the zero-dependency Python SDK (Python 3.10+)

```bash
pip install -e sdk/python
# Or run directly without pip:
# PYTHONPATH=sdk/python python3 your_adapter.py
```

---

## Step 2 · Write a < 50-Line Adapter Around Your Existing Project (~4 min)

You supply **four elements**:
1. **`baseline`**: your initial `Candidate.from_path("v0", path)` (file or directory on disk)
2. **`evaluate(reference, candidate, split)`**: runs your existing correctness suite & workload (`split` is `"calibrate"`, `"dev"`, or lazily `"holdout"`)
3. **`objectives`**: what to optimize (`Objective`)
4. **`constraints`**: hard budgets or non-regression guardrails (`Constraint.hard` / `Constraint.guard`)

```python
from pathlib import Path
from evalloop_sdk import (
    AbaSamples,
    Candidate,
    Constraint,
    EvalLoop,
    EvalObservation,
    Objective,
    Scalar,
    SessionProvenanceSpec,
    sha256_tree,
)

HOLDOUT_DIR = Path("holdout_corpus")  # Disjoint from dev data & unit tests!

def evaluate(reference: Candidate, candidate: Candidate, split: str) -> EvalObservation:
    # 1. Measure real wall-clock latency with interleaved A1 -> B -> A2 drift cancellation
    #    Only load HOLDOUT_DIR when split == "holdout" (after PendingHoldout)
    aba = AbaSamples.measure(
        lambda: run_workload(reference.artifact_path, split, holdout_dir=HOLDOUT_DIR),
        lambda: run_workload(candidate.artifact_path, split, holdout_dir=HOLDOUT_DIR),
        n=9,
        warmup=1,
    )
    # 2. Track deterministic resource/size budget (exempt from warmup discarding)
    size = Scalar(
        baseline=float(reference.artifact_path.stat().st_size),
        candidate=float(candidate.artifact_path.stat().st_size),
    )
    # 3. Gate every candidate with your project's real unit/compliance tests
    return EvalObservation(
        metrics={"latency_ms": aba, "artifact_bytes": size},
        accuracy_passed=run_project_tests(candidate.artifact_path),
    )

baseline = Candidate.from_path("v0", Path("variants/v0.py"))
cand1 = Candidate.from_path("v1", Path("variants/v1.py"), track="algorithm")
repro_extra = {"holdout_corpus_sha256": sha256_tree(HOLDOUT_DIR), "aba_n": "9"}

with EvalLoop(
    baseline=baseline,
    evaluate=evaluate,
    objectives=[
        Objective("latency_ms", direction="lower", modality="continuous_aba", sample_unit="per_batch", min_rel_gain=0.03),
    ],
    constraints=[
        Constraint.hard("artifact_bytes", max_value=4096.0, stat="max", modality="deterministic_scalar"),
    ],
    mode="chained_best",  # winner becomes next round's reference; or "fixed_baseline"
    holdout=True,         # split="holdout" is ONLY invoked after dev passes -> PendingHoldout
    holdout_max_retests=2,
    run_dir="./evalloop_run",
    session_provenance=SessionProvenanceSpec.from_paths(
        dataset_path=Path("data/benchmark_input.toml"),
        evaluator_path=Path(__file__),
        extra=repro_extra,
    ),
    input_check_mode="full",  # or "stat_fast" for large local datasets
) as loop:
    outcome = loop.evaluate(cand1)
    # Handle conservative holdout Retest cleanly within budget:
    retests = 0
    while outcome.decision == "PendingHoldout" and retests < 2:
        retests += 1
        outcome = loop.retest_holdout(cand1)
    print(outcome.reference_id, "->", outcome.candidate_id, outcome.decision, outcome.explanation)
    print(loop.verify_provenance()["verification_scope"])
```

See a complete, runnable **48-line** adapter against unmodified upstream [`hukkin/tomli`](https://github.com/hukkin/tomli) with a disjoint 6-file holdout corpus in [`benchmarks/external_python_onboarding/tomli_adapter.py`](../benchmarks/external_python_onboarding/tomli_adapter.py).

---

## Step 3 · Export a Portable Verification Bundle & Hand Off (~2 min)

On Machine/Environment A, export a self-contained bundle (zero host-specific paths). `export_bundle()` fails fast at export time if `sdk_manifest.json` lags behind `session.wal.jsonl` **or if any supplied artifact (including reverted historical candidates) disagrees with its WAL-recorded digest**, cleaning up any partial output on error:

```python
loop.export_bundle(
    "./handoff_bundle",
    artifacts_by_id={"v0": baseline.artifact_path, "v1": cand1.artifact_path},
    dataset_path=Path("data/benchmark_input.toml"),
    evaluator_path=Path(__file__),
    extra_metadata=repro_extra,
)
```

---

## Step 4 · Independent Verification, Manifest Repair & Continuation (~2 min)

On Machine/Environment B (after transferring `./handoff_bundle` — even after Environment A is deleted):

### 4a. Read-only verification in Python (or zero-Python native CLI)

```python
ver = EvalLoop.verify_bundle("./handoff_bundle")
assert ver["verified"] is True
assert ver["wal_and_artifacts_verified"] is True
assert ver["sdk_manifest_consistent"] is True
print(ver["verification_scope"])            # {'dataset': 'live_path_hashed', 'evaluator': 'live_path_hashed', 'artifacts': 'live_hashed'}
print(ver["artifact_verification_origins"]) # {'v0': 'live_hashed', 'v1': 'live_hashed'}
```

Or verify purely with the native MoonBit CLI (zero Python required):

```bash
evalloop verify-provenance \
  --run-dir ./handoff_bundle \
  --dataset-sha256 "sha256:<dataset-hex>" \
  --evaluator-sha256 "sha256:<evaluator-hex>" \
  --artifacts-json artifacts.json \
  --require-active
```

### 4b. If a crash left `sdk_manifest.json` lagging behind the WAL

`EvalLoop.verify_bundle("./handoff_bundle")` distinguishes WAL cryptographic integrity from SDK resumability:

- `wal_and_artifacts_verified == True`, `sdk_manifest_consistent == False`, `repair_recommended == True` → `verified == False` (strict default `require_sdk_manifest=True` guarantees that `verified=True` is directly resumable).
- Pure-native WAL+config bundles (with no `sdk_manifest.json`) can be verified explicitly with `EvalLoop.verify_bundle(bundle_dir, require_sdk_manifest=False)`.
- To rebuild `sdk_manifest.json` authoritatively from the SHA-256 WAL hash chain before resuming:

```python
EvalLoop.repair_manifest(
    "./handoff_bundle",
    candidates_by_id={"v0": baseline, "v1": cand1},
    dataset_path=Path("data/benchmark_input.toml"),
    evaluator_path=Path(__file__),
)
```

### 4c. Resume & continue optimizing

```python
cand2 = Candidate.from_path("v2", Path("variants/v2.py"), track="kernel")
with EvalLoop.resume(
    "./handoff_bundle",
    candidates_by_id={"v0": baseline, "v1": cand1, "v2": cand2},
    evaluate=evaluate,
    dataset_path=Path("data/benchmark_input.toml"),
    evaluator_path=Path(__file__),
) as resumed:
    outcome2 = resumed.evaluate(cand2)   # automatically compares against Env A's winner ("v1")
    while outcome2.decision == "PendingHoldout":
        outcome2 = resumed.retest_holdout(cand2)
    print("Best:", resumed.best_candidate_id)
    print(resumed.report(format="markdown"))
```

---

## Where to Go Next

- **Real external Python repo integration study (`hukkin/tomli`, 48-line adapter, disjoint holdout corpus)**: [`benchmarks/external_python_onboarding/CASE_STUDY.md`](../benchmarks/external_python_onboarding/CASE_STUDY.md)
- **Python SDK reference & runnable demos**: [`sdk/python/README.md`](../sdk/python/README.md) (`examples/sdk_cross_machine_demo.py`, `examples/sdk_retrieval_demo.py`, `examples/sdk_cpu_demo.py`)
- **Official BEIR NFCorpus RAG multi-objective study**: [`benchmarks/real_rag_case_study/CASE_STUDY.md`](../benchmarks/real_rag_case_study/CASE_STUDY.md)
- **Browser interactive workbench (zero-backend MoonBit JS)**: <https://hlyyy056.github.io/evalloop/>
