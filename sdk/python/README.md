# EvalLoop Python SDK (`evalloop-sdk`, v0.8.0)

Zero-dependency Python wrapper around the compiled native **EvalLoop** MoonBit engine (`evalloop mcp`). You provide four things:

1. **`baseline`** — your initial reference `Candidate`
2. **`evaluate(reference, candidate, split)`** — how to run and measure a pair (`split` is `"calibrate"`, `"dev"`, or lazily `"holdout"`)
3. **`objectives`** — what to improve (`Objective`)
4. **`constraints`** — hard budgets or non-regression guardrails (`Constraint.hard` / `Constraint.guard`)

EvalLoop handles anti-noise statistics (Exact McNemar, Mann-Whitney U, stratified Bootstrap, Holm-Bonferroni), explicit `baseline_snapshot_id` reference binding, cross-phase modality freezing, lazy holdout gating, automatic reversion, and crash-safe WAL recovery.

## 10-Minute Quickstart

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

## Runnable Cross-Domain Acceptance Examples

- **Retrieval workload** (`examples/sdk_retrieval_demo.py`): real lexical retrieval over a built-in corpus (or `--nfcorpus-zip` for official BEIR NFCorpus), demonstrating over-budget revert, multi-round winner tracking (`v0 → best-1`), weaker candidate rejection against the updated winner, lazy holdout, and `EvalLoop.resume()` parity.
- **Independent CPU workload** (`examples/sdk_cpu_demo.py`): the exact same SDK driving a real CPU log-aggregation workload with `AbaSamples.measure()`, SHA-256 output correctness verification, peak-memory `DeterministicScalar` constraint, wrong-fast rejection, consecutive 2-round speedup promotion (`v0 → best-1 → best-2`), and WAL recovery.
