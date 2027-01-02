#!/usr/bin/env python3
"""Cross-domain SDK acceptance demo #2: Independent CPU Workload Optimization.

Uses the EXACT SAME EvalLoop v0.8.1 four-element Python SDK as the retrieval
demo, applied to an independent pure-CPU telemetry log aggregation workload:
  - Objective: `parse_ms` (LowerIsBetter, ContinuousAba via real wall-clock `AbaSamples.measure()`)
  - HardConstraint: `peak_mem_kb` (LowerIsBetter, Max <= 1024 KB, DeterministicScalar — deterministic
    simulated memory-budget fixture per candidate so gate enforcement is reproducible across hosts)
  - Correctness: exact SHA-256 output digest parity (`accuracy_passed`)

Demonstrates:
  1. Wrong-but-fast shortcut rejected (`accuracy_passed=False` -> `Revert`, holdout never opened)
  2. Over-memory cache rejected (`ConstraintViolated` -> `Revert`, holdout never opened)
  3. Round 1 true speedup (`v0 -> best-1`) promoted after lazy holdout verification
  4. Round 2 consecutive speedup (`best-1 -> best-2`) evaluated against `best-1` and promoted
  5. Crash-safe `EvalLoop.resume()` recovers `Clean` with identical best snapshot & report
"""

from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import sys
import tempfile
from pathlib import Path
from typing import Any

SDK_DIR = Path(__file__).resolve().parents[1] / "sdk" / "python"
if str(SDK_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_DIR))

from evalloop_sdk import (  # noqa: E402
    AbaSamples,
    Candidate,
    Constraint,
    EvalLoop,
    EvalObservation,
    Objective,
    Scalar,
)


def make_telemetry_lines(n_rows: int, seed_offset: int = 0) -> list[str]:
    services = ("auth", "billing", "search", "ingest", "planner", "worker")
    rows: list[str] = []
    for i in range(n_rows):
        svc = services[(i + seed_offset) % len(services)]
        lat = ((i * 37 + seed_offset * 13) % 97) + 1
        err = 1 if (i + seed_offset) % 19 == 0 else 0
        rows.append(f"svc={svc},lat={lat},err={err}")
    return rows


def agg_v0_naive(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Baseline: repeated string splitting + dict lookups + redundant sorting."""
    totals: dict[str, list[int]] = {}
    for line in lines:
        fields = dict(part.split("=", 1) for part in line.strip().split(","))
        svc = fields["svc"]
        lat = int(fields["lat"])
        err = int(fields["err"])
        if svc not in totals:
            totals[svc] = [0, 0, 0]
        totals[svc][0] += 1
        totals[svc][1] += lat
        totals[svc][2] += err
        # Extra avoidable per-row normalization overhead in naive baseline
        _ = sorted(fields.keys())
    return {k: (v[0], v[1], v[2]) for k, v in sorted(totals.items())}, 256


def agg_wrong_fast(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Buggy fast path: skips error rows silently -> wrong output digest!"""
    return {"auth": (len(lines), 0, 0)}, 64


def agg_bloated_cache(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Fast implementation with a simulated 2048 KB memory-budget fixture (> 1024 KB cap)."""
    out, _ = agg_v2_counter_dedup(lines)
    return out, 2048


def agg_v1_no_sort(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Optimization 1: eliminate dict allocation & per-row sorting."""
    counts: dict[str, int] = {}
    lats: dict[str, int] = {}
    errs: dict[str, int] = {}
    for line in lines:
        p0, p1, p2 = line.split(",")
        svc = p0[4:]
        lat = int(p1[4:])
        err = int(p2[4:])
        counts[svc] = counts.get(svc, 0) + 1
        lats[svc] = lats.get(svc, 0) + lat
        errs[svc] = errs.get(svc, 0) + err
    return {k: (counts[k], lats[k], errs[k]) for k in sorted(counts)}, 320


def agg_v2_counter_dedup(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Optimization 2: C-level Counter pre-aggregation before parsing unique telemetry rows."""
    counts: dict[str, int] = {}
    lats: dict[str, int] = {}
    errs: dict[str, int] = {}
    for line, mult in Counter(lines).items():
        p0, p1, p2 = line.split(",")
        svc = p0[4:]
        lat = int(p1[4:])
        err = int(p2[4:])
        counts[svc] = counts.get(svc, 0) + mult
        lats[svc] = lats.get(svc, 0) + lat * mult
        errs[svc] = errs.get(svc, 0) + err * mult
    return {k: (counts[k], lats[k], errs[k]) for k in sorted(counts)}, 224


def output_sha256(result: dict[str, tuple[int, int, int]]) -> str:
    return hashlib.sha256(json.dumps(result, sort_keys=True).encode("utf-8")).hexdigest()


def run_demo(binary: str | None = None) -> dict[str, Any]:
    dev_lines = make_telemetry_lines(18_000, seed_offset=0)
    holdout_lines = make_telemetry_lines(14_000, seed_offset=7)
    ref_dev_digest = output_sha256(agg_v0_naive(dev_lines)[0])
    ref_ho_digest = output_sha256(agg_v0_naive(holdout_lines)[0])

    candidates = {
        "v0-naive": Candidate(id="v0-naive", payload=agg_v0_naive, track="algorithm"),
        "h1-wrong-fast": Candidate(id="h1-wrong-fast", payload=agg_wrong_fast, track="algorithm"),
        "h2-bloated-cache": Candidate(id="h2-bloated-cache", payload=agg_bloated_cache, track="memory"),
        "h3-no-sort-split": Candidate(id="h3-no-sort-split", payload=agg_v1_no_sort, track="algorithm"),
        "h4-counter-dedup": Candidate(id="h4-counter-dedup", payload=agg_v2_counter_dedup, track="algorithm"),
    }
    holdout_opened_for: list[str] = []

    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        ref_fn = ref.payload
        cand_fn = cand.payload
        if split == "calibrate":
            _, mem_kb = ref_fn(dev_lines)
            aba = AbaSamples.measure(
                lambda: ref_fn(dev_lines),
                lambda: ref_fn(dev_lines),
                n=7,
                warmup=2,
            )
            return EvalObservation(
                metrics={"parse_ms": aba, "peak_mem_kb": Scalar(mem_kb, mem_kb)},
                accuracy_passed=True,
            )
        lines = dev_lines if split == "dev" else holdout_lines
        expected_sha = ref_dev_digest if split == "dev" else ref_ho_digest
        if split == "holdout":
            holdout_opened_for.append(cand.id)
        _, ref_mem = ref_fn(lines)
        cand_out, cand_mem = cand_fn(lines)
        acc_ok = output_sha256(cand_out) == expected_sha
        aba = AbaSamples.measure(
            lambda: ref_fn(lines),
            lambda: cand_fn(lines),
            n=9,
            warmup=2,
        )
        return EvalObservation(
            metrics={"parse_ms": aba, "peak_mem_kb": Scalar(ref_mem, cand_mem)},
            accuracy_passed=acc_ok,
        )

    outcomes_summary: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="evalloop_sdk_cpu_") as tmp:
        rdir = Path(tmp) / "cpu_run"
        with EvalLoop(
            baseline=candidates["v0-naive"],
            evaluate=evaluate,
            objectives=Objective(
                "parse_ms",
                direction="lower",
                modality="continuous_aba",
                unit="ms",
                sample_unit="batch_parse_pass",
                min_rel_gain=0.05,
            ),
            constraints=[
                Constraint.hard("peak_mem_kb", max_value=1024.0, stat="max", modality="deterministic_scalar", unit="KB"),
            ],
            mode="chained_best",
            holdout=True,
            max_drift_ratio=0.35,
            run_dir=rdir,
            title="SDK Independent CPU Acceptance Demo",
            binary=binary,
        ) as loop:
            for cid in [
                "h1-wrong-fast",
                "h2-bloated-cache",
                "h3-no-sort-split",
                "h4-counter-dedup",
            ]:
                out = loop.evaluate(candidates[cid])
                outcomes_summary.append(
                    {
                        "reference_id": out.reference_id,
                        "reference_snapshot_id": out.reference_snapshot_id,
                        "candidate_id": out.candidate_id,
                        "decision": out.decision,
                        "holdout_verdict": out.holdout_verdict,
                        "best_candidate_id": out.best_candidate_id,
                        "best_metric": out.best_metric,
                        "explanation": out.explanation,
                    }
                )
            live_best_snap = loop.best_snapshot_id
            live_best_cand = loop.best_candidate_id
            live_best_metric = loop.status().get("best_metric")

        with EvalLoop.resume(rdir, candidates_by_id=candidates, evaluate=evaluate, binary=binary) as restored:
            assert restored.recovery_outcome == "Clean", restored.recovery_outcome
            assert restored.best_snapshot_id == live_best_snap
            assert restored.best_candidate_id == live_best_cand
            assert restored.status().get("best_metric") == live_best_metric
            report_md = restored.report(format="markdown")

    assert outcomes_summary[0]["decision"] == "Revert", outcomes_summary[0]
    assert "h1-wrong-fast" not in holdout_opened_for
    assert outcomes_summary[1]["decision"] == "Revert", outcomes_summary[1]
    assert "h2-bloated-cache" not in holdout_opened_for
    assert outcomes_summary[2]["decision"] == "Promote", outcomes_summary[2]
    assert outcomes_summary[2]["reference_id"] == "v0-naive"
    assert outcomes_summary[3]["reference_id"] == "h3-no-sort-split", outcomes_summary[3]
    assert outcomes_summary[3]["reference_snapshot_id"] == "best-1", outcomes_summary[3]
    assert outcomes_summary[3]["decision"] == "Promote", outcomes_summary[3]
    assert live_best_snap == "best-2" and live_best_cand == "h4-counter-dedup"

    return {
        "best_snapshot_id": live_best_snap,
        "best_candidate_id": live_best_cand,
        "best_metric_ms": live_best_metric,
        "holdout_opened_for": holdout_opened_for,
        "rounds": outcomes_summary,
        "report_lines": len(report_md.splitlines()),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="EvalLoop v0.8.1 SDK CPU Acceptance Demo")
    parser.add_argument("--binary", default=None)
    args = parser.parse_args()
    res = run_demo(binary=args.binary)
    print("SDK Independent CPU Demo PASSED:")
    for r in res["rounds"]:
        print(
            f"  {r['reference_id']} ({r['reference_snapshot_id']}) -> {r['candidate_id']}: "
            f"{r['decision']} (holdout={r['holdout_verdict']}, best={r['best_candidate_id']})"
        )
    print(
        f"  WAL recovery: Clean | best={res['best_candidate_id']} ({res['best_snapshot_id']}, "
        f"normalized={res['best_metric_ms']:.2f} ms) | report={res['report_lines']} lines"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
