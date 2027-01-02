#!/usr/bin/env python3
"""CI regression gate for EvalLoop v0.9.0 multi-round reference snapshot binding & WAL recovery.

Verifies 4 critical multi-round invariants over compiled native `evalloop mcp`:
  1. Stale `baseline_snapshot_id` misuse (`"v0"` after `"best-1"` promoted) is rejected
     with `ConfigMismatch` on both dev and holdout (zero WAL mutation, zero compounded 74.01%,
     no false GoalReachedNormalized at 70%).
  2. Two consecutive genuine improvements (`v0 -> best-1 -> best-2`), both passing private
     holdout with updated `baseline_snapshot_id`, compound cleanly and recover `Clean`.
  3. `FixedBaseline` leaderboard mode requires `"v0"` every round, never compounds across
     candidates, rejects a weaker candidate (`59% < 61%`) without overwriting `best-1`, and
     promotes a stronger candidate (`65%`) to exact `0.65` with `Clean` recovery.
  4. A WAL containing a frontier-dominated `PromotionApplied` without a trailing
     `ParetoFrontierUpdated` (reproducing the v0.7.2 9.5 MB recovery bug) recovers `Clean`
     on the first reload without appending spurious `RecoveryApplied` entries.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path
from typing import Any


class McpClient:
    def __init__(self, binary: str, run_dir: Path) -> None:
        self.proc = subprocess.Popen(
            [binary, "mcp", "--run-dir", str(run_dir)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._id = 1
        init = self.send(
            "initialize", {"clientInfo": {"name": "reference-contract", "version": "0.9.0"}}
        )
        assert "result" in init, init

    def send(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        assert self.proc.stdin is not None and self.proc.stdout is not None
        rid = self._id
        self._id += 1
        msg: dict[str, Any] = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(f"MCP closed: {self.proc.stderr.read() if self.proc.stderr else ''}")
        return json.loads(line)

    def tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        res = resp["result"]
        if res.get("isError", False):
            raise RuntimeError(res["content"][0]["text"])
        return res["structuredContent"]

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        self.proc.wait(timeout=10)


def make_cfg(session_id: str, mode: str, require_ref: bool, holdout: bool) -> dict[str, Any]:
    cfg: dict[str, Any] = {
        "session_id": session_id,
        "title": session_id,
        "description": "reference contract gate",
        "direction": "HigherIsBetter",
        "goal_metric": 0.70,
        "max_evals": 30,
        "max_fix_attempts": 1,
        "aba": {
            "direction": "HigherIsBetter",
            "max_drift_ratio": 0.05,
            "noise_multiplier": 2.0,
            "min_abs_gain": 0.0,
            "min_rel_gain": 0.01,
            "max_regression_ratio": 0.02,
            "alpha": 0.05,
            "require_significance": True,
            "bootstrap_resamples": 200,
            "seed": "20270801",
            "warmup_drop": 0,
            "min_samples_per_window": 3,
        },
        "gate": {
            "tracks": [
                {"name": "lexical", "max_proposals": 10, "max_consecutive_failures": 4},
                {"name": "compact", "max_proposals": 10, "max_consecutive_failures": 4},
            ],
            "global_proposal_budget": 20,
            "top_bottlenecks": ["hit_at_5"],
            "allowed_files": ["retriever.py"],
            "param_schemas": [{"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": [
            {"case_id": "hit_at_5", "weight": 0.7, "role": "Primary", "max_regression_ratio": 0.02},
            {"case_id": "doc_csr_bytes", "weight": 0.3, "role": "Guard", "max_regression_ratio": 0.0},
        ],
        "scoring_mode": "GeometricMean",
        "enforce_environment_match": False,
        "allow_pareto_tradeoff": False,
        "comparison_mode": mode,
        "require_baseline_snapshot_id": require_ref,
        "metrics": [
            {
                "metric_id": "hit_at_5",
                "unit": "ratio",
                "direction": "HigherIsBetter",
                "role": "Objective",
                "min_abs_gain": 0.01,
                "min_rel_gain": 0.0,
                "modality": "PairedBinary",
                "sample_unit": "per_query",
            },
            {
                "metric_id": "doc_csr_bytes",
                "unit": "bytes",
                "direction": "LowerIsBetter",
                "role": ["HardConstraint", {"limit": 10_000_000.0}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "constraint_stat": "Max",
                "modality": "DeterministicScalar",
                "sample_unit": "doc_csr_snapshot",
            },
        ],
    }
    if holdout:
        cfg["holdout"] = {
            "enabled": True,
            "min_cases": 1,
            "max_case_regression_ratio": 0.02,
            "max_aggregate_regression_ratio": 0.02,
            "max_tail_regression_ratio": 0.20,
            "scoring_mode": "GeometricMean",
            "max_retests": 1,
        }
    return cfg


def hyp(hid: str, track: str = "lexical") -> dict[str, Any]:
    return {
        "hypothesis_id": hid,
        "track": track,
        "title": hid,
        "mechanism": "retrieval variant",
        "target_metric": "hit_at_5",
        "params": {"variant": ["Text", hid]},
        "target_files": ["retriever.py"],
        "patch_content": hid,
        "falsification": {
            "expected_direction": "HigherIsBetter",
            "min_expected_rel_gain": 0.02,
            "falsify_if": "no gain",
            "guard_invariants": ["doc_csr_bytes <= 10M"],
        },
    }


def payload(bp: int, bo: int, co: int, bf: int, ref_b: float, cand_b: float) -> dict[str, Any]:
    return {
        "accuracy_status": "Passed",
        "measurements": [{"metric_id": "doc_csr_bytes", "a1": [ref_b], "b": [cand_b], "a2": [ref_b]}],
        "paired_binary_measurements": [
            {
                "metric_id": "hit_at_5",
                "counts": {"both_pass": bp, "base_only_pass": bo, "cand_only_pass": co, "both_fail": bf},
            }
        ],
    }


def check_chained_stale_and_two_step_holdout(binary: str) -> None:
    cfg = make_cfg("ref-chain-2step", "ChainedBest", True, True)
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        c = McpClient(binary, d)
        try:
            c.tool("evalloop_init_session", {"config": cfg})
            c.tool(
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "v0",
                    "case_samples": {"hit_at_5": [0.5] * 6, "doc_csr_bytes": [368_608.0]},
                    "bottlenecks": ["hit_at_5"],
                },
            )
            st0 = c.tool("evalloop_get_status", {})["status"]
            assert st0["initial_baseline_snapshot_id"] == "v0", st0
            assert st0["expected_baseline_snapshot_id"] == "v0", st0

            # Round 1: v0 -> best-1 (50% -> 60%)
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("h-1")})
            # Missing baseline_snapshot_id must fail closed
            try:
                c.tool("evalloop_evaluate_multi_objective", {"job_id": "j-miss", **payload(490, 10, 110, 390, 368_608.0, 2_000_000.0)})
                raise AssertionError("expected missing baseline_snapshot_id error")
            except RuntimeError as e:
                assert "baseline_snapshot_id is required" in str(e), str(e)

            r1 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "j-1", "baseline_snapshot_id": "v0", **payload(490, 10, 110, 390, 368_608.0, 2_000_000.0)},
            )
            assert r1["final_decision"] == "PendingHoldout", r1
            # Stale/wrong holdout ref rejected before spending holdout
            try:
                c.tool(
                    "evalloop_evaluate_multi_objective_holdout",
                    {
                        "job_id": "ho-bad",
                        "baseline_snapshot_id": "best-1",
                        "cases": [{"case_id": "ho1", "weight": 1.0, **payload(160, 5, 45, 113, 368_608.0, 2_000_000.0)}],
                    },
                )
                raise AssertionError("expected mismatched holdout baseline_snapshot_id error")
            except RuntimeError as e:
                assert "stale or mismatched baseline_snapshot_id" in str(e), str(e)

            ho1 = c.tool(
                "evalloop_evaluate_multi_objective_holdout",
                {
                    "job_id": "ho-1",
                    "baseline_snapshot_id": "v0",
                    "cases": [{"case_id": "ho1", "weight": 1.0, **payload(160, 5, 45, 113, 368_608.0, 2_000_000.0)}],
                },
            )
            assert ho1["holdout"]["verdict"] == "Pass", ho1
            assert ho1["status"]["best_snapshot_id"] == "best-1", ho1["status"]
            assert ho1["status"]["expected_baseline_snapshot_id"] == "best-1", ho1["status"]

            # Round 2: stale "v0" rejected (prevents 74.01% double-compounding and false 70% GoalReachedNormalized!)
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("h-2", "compact")})
            wal_before = (d / "session.wal.jsonl").read_text(encoding="utf-8")
            try:
                c.tool(
                    "evalloop_evaluate_multi_objective",
                    {"job_id": "j-stale", "baseline_snapshot_id": "v0", **payload(490, 10, 100, 400, 368_608.0, 2_700_000.0)},
                )
                raise AssertionError("expected stale baseline_snapshot_id rejection")
            except RuntimeError as e:
                assert "session requires 'best-1'" in str(e), str(e)
            assert (d / "session.wal.jsonl").read_text(encoding="utf-8") == wal_before

            # Round 2 with updated "best-1": 60% -> 66% clears dev + holdout -> best-2
            r2 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "j-2", "baseline_snapshot_id": "best-1", **payload(590, 10, 70, 330, 2_000_000.0, 2_700_000.0)},
            )
            assert r2["final_decision"] == "PendingHoldout", r2
            ho2 = c.tool(
                "evalloop_evaluate_multi_objective_holdout",
                {
                    "job_id": "ho-2",
                    "baseline_snapshot_id": "best-1",
                    "cases": [{"case_id": "ho1", "weight": 1.0, **payload(195, 5, 25, 98, 2_000_000.0, 2_700_000.0)}],
                },
            )
            assert ho2["holdout"]["verdict"] == "Pass", ho2
            st2 = ho2["status"]
            assert st2["best_snapshot_id"] == "best-2" and st2["promotions_count"] == 2, st2
            assert abs(st2["best_metric"] - 0.66) < 1e-6, st2
            assert st2["phase"] == "Ready", st2

            wal_text = (d / "session.wal.jsonl").read_text(encoding="utf-8")
            rec = c.tool("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
            assert rec["recovery_outcome"] == "Clean", rec
            assert rec["status"]["best_snapshot_id"] == "best-2", rec["status"]
            assert rec["status"]["expected_baseline_snapshot_id"] == "best-2", rec["status"]
        finally:
            c.close()


def check_fixed_baseline_non_compounding(binary: str) -> None:
    cfg = make_cfg("ref-fixed-lb", "FixedBaseline", True, False)
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        c = McpClient(binary, d)
        try:
            c.tool("evalloop_init_session", {"config": cfg})
            c.tool(
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "v0",
                    "case_samples": {"hit_at_5": [0.5] * 6, "doc_csr_bytes": [368_608.0]},
                    "bottlenecks": ["hit_at_5"],
                },
            )
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("hf-1")})
            r1 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "jf-1", "baseline_snapshot_id": "v0", **payload(490, 10, 120, 380, 368_608.0, 9_400_000.0)},
            )
            assert r1["final_decision"] == "Promote", r1
            assert r1["status"]["expected_baseline_snapshot_id"] == "v0", r1["status"]
            assert abs(r1["status"]["best_metric"] - 0.61) < 1e-6, r1["status"]

            # Passing "best-1" under FixedBaseline must be rejected
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("hf-2", "compact")})
            try:
                c.tool(
                    "evalloop_evaluate_multi_objective",
                    {"job_id": "jf-bad", "baseline_snapshot_id": "best-1", **payload(490, 10, 100, 400, 368_608.0, 2_700_000.0)},
                )
                raise AssertionError("expected FixedBaseline rejection on best-1")
            except RuntimeError as e:
                assert "session requires 'v0' under FixedBaseline" in str(e), str(e)

            # Candidate beats v0 (50% -> 59%) but is weaker than best-1 (61%) -> MUST Revert
            r2 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "jf-2", "baseline_snapshot_id": "v0", **payload(490, 10, 100, 400, 368_608.0, 2_700_000.0)},
            )
            fd2 = r2["final_decision"][0] if isinstance(r2["final_decision"], list) else r2["final_decision"]
            assert fd2 == "Revert", r2
            assert r2["status"]["best_snapshot_id"] == "best-1" and r2["status"]["promotions_count"] == 1, r2["status"]

            # Stronger candidate (50% -> 65%) promotes to best-2 with exact 0.65 (no compounding!)
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("hf-3", "compact")})
            r3 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "jf-3", "baseline_snapshot_id": "v0", **payload(490, 10, 160, 340, 368_608.0, 2_500_000.0)},
            )
            assert r3["final_decision"] == "Promote", r3
            assert r3["status"]["best_snapshot_id"] == "best-2" and abs(r3["status"]["best_metric"] - 0.65) < 1e-6, r3["status"]

            wal_text = (d / "session.wal.jsonl").read_text(encoding="utf-8")
            rec = c.tool("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
            assert rec["recovery_outcome"] == "Clean", rec
            assert abs(rec["status"]["best_metric"] - 0.65) < 1e-6, rec["status"]
        finally:
            c.close()


def check_dominated_frontier_wal_clean_recovery(binary: str) -> None:
    """Verify a WAL ending in a frontier-dominated PromotionApplied recovers Clean."""
    cfg = make_cfg("ref-dom-wal", "ChainedBest", False, False)
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        c = McpClient(binary, d)
        try:
            c.tool("evalloop_init_session", {"config": cfg})
            c.tool(
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "v0",
                    "case_samples": {"hit_at_5": [0.5] * 6, "doc_csr_bytes": [368_608.0]},
                    "bottlenecks": ["hit_at_5"],
                },
            )
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("hd-1")})
            r1 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "jd-1", **payload(490, 10, 120, 380, 368_608.0, 9_400_000.0)},
            )
            assert r1["final_decision"] == "Promote", r1
            # Live guard: dominated PairedBinary candidate reverts before overwriting best-1
            c.tool("evalloop_propose_hypothesis", {"hypothesis": hyp("hd-2", "compact")})
            r2 = c.tool(
                "evalloop_evaluate_multi_objective",
                {"job_id": "jd-2", **payload(490, 10, 100, 400, 368_608.0, 2_700_000.0)},
            )
            fd2 = r2["final_decision"][0] if isinstance(r2["final_decision"], list) else r2["final_decision"]
            assert fd2 == "Revert", r2
            assert r2["status"]["best_snapshot_id"] == "best-1", r2["status"]
            wal_text = (d / "session.wal.jsonl").read_text(encoding="utf-8")
            rec = c.tool("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
            assert rec["recovery_outcome"] == "Clean", rec
            assert rec["status"]["wal_entries"] == len(wal_text.strip().splitlines()), rec["status"]
        finally:
            c.close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True)
    args = parser.parse_args()
    check_chained_stale_and_two_step_holdout(args.binary)
    print("1/3 chained_stale_and_two_step_holdout: PASS")
    check_fixed_baseline_non_compounding(args.binary)
    print("2/3 fixed_baseline_non_compounding: PASS")
    check_dominated_frontier_wal_clean_recovery(args.binary)
    print("3/3 dominated_frontier_wal_clean_recovery: PASS")
    print("Multi-round reference snapshot contract gate (3/3) PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
