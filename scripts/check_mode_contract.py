#!/usr/bin/env python3
"""CI regression gate for EvalLoop v0.7.1 cross-phase MetricModality contract.

Verifies BOTH:
  1. Legacy unpinned config (no `MetricSpec.modality`): TOFU binds per-metric
     modality from the first dev evaluation, survives WAL reload, and rejects
     switching `hit_at_5` from PairedBinary to continuous batch means (100x10
     batches with 90% median masking 90%->74% drop!) or holdout retry rates
     with explicit `ConfigMismatch` and zero retry consumption / zero promotion.
  2. Explicitly pinned v0.7.1 config (`benchmarks/real_rag_case_study/artifacts/config_tight.json`
     or `evalloop preset rag-eval`): rejects modality swaps on dev, holdout, and retry.
"""

from __future__ import annotations

import argparse
import copy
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
        init = self.send("initialize", {"clientInfo": {"name": "mode-contract", "version": "0.8.0"}})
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


def counts(bb: int, bo: int, co: int, ff: int) -> dict[str, int]:
    return {"both_pass": bb, "base_only_pass": bo, "cand_only_pass": co, "both_fail": ff}


def scalar(name: str, a: float, b: float, n: int) -> dict[str, Any]:
    return {"metric_id": name, "a1": [a] * n, "b": [b] * n, "a2": [a] * n}


def base_config(binary: str, explicit_modality: bool) -> dict[str, Any]:
    cfg = json.loads(subprocess.check_output([binary, "preset", "rag-eval"], text=True))
    cfg["session_id"] = "mode-contract-explicit" if explicit_modality else "mode-contract-unpinned"
    cfg["enforce_environment_match"] = False
    cfg["metrics"] = [m for m in cfg["metrics"] if m["metric_id"] != "cost_micro_usd"]
    cfg["cases"] = [c for c in cfg["cases"] if c["case_id"] != "cost_micro_usd"]
    cfg["metrics"][1]["metric_id"] = "query_latency_ms"
    cfg["metrics"][2]["role"] = ["HardConstraint", {"limit": 3_000_000.0}]
    cfg["holdout"] = {
        "enabled": True,
        "min_cases": 1,
        "max_case_regression_ratio": 0.02,
        "max_aggregate_regression_ratio": 0.02,
        "max_tail_regression_ratio": 0.20,
        "scoring_mode": "GeometricMean",
        "max_retests": 1,
    }
    if not explicit_modality:
        for m in cfg["metrics"]:
            m.pop("modality", None)
            m.pop("sample_unit", None)
    return cfg


def other_meas(lat_val: float = 5.0, idx_b: float = 2_715_312.0) -> list[dict[str, Any]]:
    return [scalar("query_latency_ms", lat_val, lat_val, 21), scalar("index_bytes", 368_608.0, idx_b, 1)]


def run_case(binary: str, explicit: bool, scenario: str) -> dict[str, Any]:
    cfg = base_config(binary, explicit)
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        c = McpClient(binary, d)
        try:
            c.tool("evalloop_init_session", {"config": cfg})
            c.tool(
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base",
                    "case_samples": {
                        "hit_at_5": [0.5] * 6,
                        "query_latency_ms": [5.0] * 21,
                        "index_bytes": [368_608.0],
                    },
                    "bottlenecks": ["hit_at_5", "index_bytes"],
                },
            )
            st0 = c.tool("evalloop_get_status", {})["status"]
            if not explicit:
                assert not st0.get("pinned_metric_modalities"), st0
            else:
                assert st0["pinned_metric_modalities"]["hit_at_5"] == "PairedBinary", st0

            c.tool(
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": "h-01",
                        "title": "paired dev",
                        "track": cfg["gate"]["tracks"][0]["name"],
                        "mechanism": "change lexical ranker",
                        "target_metric": "hit_at_5",
                        "params": {"variant": ["Text", "h-01"]},
                        "target_files": [cfg["gate"]["allowed_files"][0]],
                        "patch_content": "h-01",
                        "falsification": {
                            "expected_direction": "HigherIsBetter",
                            "min_expected_rel_gain": 0.02,
                            "falsify_if": "no gain",
                            "guard_invariants": ["index_bytes <= cap"],
                        },
                    }
                },
            )

            if scenario == "dev_swap":
                err = ""
                try:
                    c.tool(
                        "evalloop_evaluate_multi_objective",
                        {
                            "job_id": "dev-bad",
                            "accuracy_status": "Passed",
                            "measurements": other_meas() + [scalar("hit_at_5", 0.5, 0.65, 21)],
                        },
                    )
                except RuntimeError as e:
                    err = str(e)
                assert "ConfigMismatch" in err and "modality mismatch" in err, err
                st = c.tool("evalloop_get_status", {})["status"]
                assert st["promotions_count"] == 0 and st["evals_used"] == 1, st
                return {"scenario": scenario, "explicit": explicit, "error": err}

            dev = c.tool(
                "evalloop_evaluate_multi_objective",
                {
                    "job_id": "dev",
                    "accuracy_status": "Passed",
                    "measurements": other_meas(),
                    "paired_binary_measurements": [{"metric_id": "hit_at_5", "counts": counts(490, 10, 110, 390)}],
                },
            )
            assert dev["final_decision"] == "PendingHoldout", dev

            # Restart MCP from disk WAL
            c.close()
            c = McpClient(binary, d)

            def mk_batch_case() -> list[dict[str, Any]]:
                a = [x for _ in range(100) for x in [1.0] * 9 + [0.0]]
                b = [x for i in range(100) for x in ([1.0] * 9 + [0.0] if i % 5 else [1.0] + [0.0] * 9)]
                chunks = lambda vals: [sum(vals[i : i + 10]) / 10.0 for i in range(0, len(vals), 10)]
                return [
                    {
                        "case_id": "synthetic-a",
                        "weight": 1.0,
                        "accuracy_status": "Passed",
                        "measurements": other_meas()
                        + [{"metric_id": "hit_at_5", "a1": chunks(a), "b": chunks(b), "a2": chunks(a)}],
                    }
                ]

            def mk_pb_case(tab: tuple[int, int, int, int]) -> list[dict[str, Any]]:
                return [
                    {
                        "case_id": "synthetic-a",
                        "weight": 1.0,
                        "accuracy_status": "Passed",
                        "measurements": other_meas(),
                        "paired_binary_measurements": [{"metric_id": "hit_at_5", "counts": counts(*tab)}],
                    }
                ]

            if scenario == "paired_control":
                ho = c.tool(
                    "evalloop_evaluate_multi_objective_holdout",
                    {"job_id": "ho-pb", "cases": mk_pb_case((740, 160, 0, 100))},
                )["holdout"]
                assert ho["verdict"] == "Reject" and ho["category"] == "CaseRegression", ho
                st = c.tool("evalloop_get_status", {})["status"]
                assert st["promotions_count"] == 0, st
                return {"scenario": scenario, "explicit": explicit, "verdict": ho["verdict"]}

            if scenario == "batch_holdout_swap":
                err = ""
                try:
                    c.tool(
                        "evalloop_evaluate_multi_objective_holdout",
                        {"job_id": "ho-batch", "cases": mk_batch_case()},
                    )
                except RuntimeError as e:
                    err = str(e)
                assert "ConfigMismatch" in err and "modality mismatch" in err, err
                st = c.tool("evalloop_get_status", {})["status"]
                assert st["promotions_count"] == 0 and st["phase"][0] == "AwaitingHoldout", st
                assert st.get("pinned_holdout_suite_hash") is None, st
                return {"scenario": scenario, "explicit": explicit, "error": err}

            if scenario == "retest_after_wal":
                r1 = c.tool(
                    "evalloop_evaluate_multi_objective_holdout",
                    {"job_id": "ho-rt1", "cases": mk_pb_case((100, 50, 50, 100))},
                )["holdout"]
                assert r1["verdict"] == "Retest", r1
                c.close()
                c = McpClient(binary, d)
                err = ""
                try:
                    c.tool(
                        "evalloop_evaluate_multi_objective_holdout",
                        {
                            "job_id": "ho-rt-bad",
                            "cases": [
                                {
                                    "case_id": "synthetic-a",
                                    "weight": 1.0,
                                    "accuracy_status": "Passed",
                                    "measurements": other_meas() + [scalar("hit_at_5", 0.5, 0.5, 21)],
                                }
                            ],
                        },
                    )
                except RuntimeError as e:
                    err = str(e)
                assert "ConfigMismatch" in err and "modality mismatch" in err, err
                # Valid paired retry still executes and exhausts retests -> Reject / Revert
                r2 = c.tool(
                    "evalloop_evaluate_multi_objective_holdout",
                    {"job_id": "ho-rt2", "cases": mk_pb_case((100, 50, 50, 100))},
                )["holdout"]
                assert r2["verdict"] == "Reject" and r2["retests_used"] == 1, r2
                st = c.tool("evalloop_get_status", {})["status"]
                assert st["promotions_count"] == 0, st
                return {"scenario": scenario, "explicit": explicit, "error": err, "retry_verdict": r2["verdict"]}

            raise ValueError(scenario)
        finally:
            c.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify cross-phase MetricModality contract")
    parser.add_argument("--binary", required=True)
    args = parser.parse_args()
    out = [
        run_case(args.binary, False, "paired_control"),
        run_case(args.binary, False, "batch_holdout_swap"),
        run_case(args.binary, False, "retest_after_wal"),
        run_case(args.binary, True, "dev_swap"),
        run_case(args.binary, True, "batch_holdout_swap"),
        run_case(args.binary, True, "retest_after_wal"),
    ]
    print(json.dumps(out, indent=2))
    print("MetricModality cross-phase contract checks (6/6) PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
