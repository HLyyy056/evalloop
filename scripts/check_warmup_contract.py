#!/usr/bin/env python3
"""CI regression gate for EvalLoop v0.7.2 warmup & DeterministicScalar budget contract.

Verifies 15 end-to-end native MCP cases:
  - Explicit DeterministicScalar single-snapshot (n=1) succeeds under warmup_drop=2.
  - Explicit Max / Min / Sum violating baselines match warmup_drop=0 vs 2 (baseline_feasible=false,
    phase=Ready, empty Pareto frontier) and preserve baseline_constraint_statuses across WAL recovery.
  - Baseline + candidate parity for Max / Sum when both supply identical violating arrays.
  - Untagged first-vs-repeat parity and no-holdout Revert (0 promotions) for Max / Sum.
  - Ambiguous untagged Max / Min / Sum baselines fail closed with ConfigMismatch under warmup_drop=2
    (zero premature GoalReached, phase remains Uninitialized, empty frontier).
"""

from __future__ import annotations

import argparse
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
            "initialize", {"clientInfo": {"name": "warmup-contract", "version": "0.9.3"}}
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


M = "doc_csr_bytes"
L = "batch_sparse_score_ms"
Q = "hit_at_5"
BASE_CONFIG = Path("benchmarks/real_rag_case_study/artifacts/config_tight.json")


def status(c: McpClient) -> dict[str, Any]:
    st = c.tool("evalloop_get_status", {})["status"]
    keys = [
        "phase",
        "baseline_feasible",
        "best_snapshot_feasible",
        "baseline_constraint_values",
        "baseline_constraint_statuses",
        "pinned_metric_modalities",
        "evals_used",
        "promotions_count",
        "reversions_count",
        "wal_entries",
        "expected_baseline_snapshot_id",
    ]
    return {**{k: st.get(k) for k in keys}, "frontier_size": len(st.get("pareto_frontier") or [])}


def trial(
    binary: str,
    base: list[float],
    warmup: int = 2,
    stat: str = "Max",
    goal: bool = True,
    explicit: bool = True,
    candidate: list[float] | None = None,
    holdout: bool = True,
) -> dict[str, Any]:
    cfg = json.loads(BASE_CONFIG.read_text(encoding="utf-8"))
    cfg["aba"]["warmup_drop"] = warmup
    m = cfg["metrics"][2]
    m["constraint_stat"] = stat
    if stat == "Min":
        m["direction"] = "HigherIsBetter"
    if goal:
        cfg["goal_metric"] = 0.5
    if not explicit:
        m.pop("modality", None)
    if not holdout:
        cfg.pop("holdout", None)
    out: dict[str, Any] = {}

    def propose(c: McpClient, idx: int) -> None:
        h = {
            "hypothesis_id": f"h-{idx}",
            "track": "lexical",
            "title": f"candidate {idx}",
            "mechanism": "change lexical ranker",
            "target_metric": Q,
            "params": {"variant": ["Text", f"option-{idx}"]},
            "target_files": ["retriever.py"],
            "patch_content": f"version{idx}",
            "falsification": {
                "expected_direction": "HigherIsBetter",
                "min_expected_rel_gain": 0.02,
                "falsify_if": "no gain",
                "guard_invariants": ["bound"],
            },
        }
        c.tool("evalloop_propose_hypothesis", {"hypothesis": h})

    def metrics(v: list[float]) -> dict[str, Any]:
        return {
            "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": L, "a1": [5.0] * 21, "b": [5.0] * 21, "a2": [5.0] * 21},
                {"metric_id": M, "a1": base, "b": v, "a2": base},
            ],
            "paired_binary_measurements": [
                {
                    "metric_id": Q,
                    "counts": {
                        "both_pass": 490,
                        "base_only_pass": 10,
                        "cand_only_pass": 110,
                        "both_fail": 390,
                    },
                }
            ],
        }

    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        c = McpClient(binary, d)
        try:
            c.tool("evalloop_init_session", {"config": cfg})
            try:
                c.tool(
                    "evalloop_calibrate_baseline",
                    {
                        "snapshot_id": "base",
                        "case_samples": {Q: [0.5] * 6, L: [5.0] * 21, M: base},
                        "bottlenecks": [Q, M],
                    },
                )
            except RuntimeError as e:
                out["calibration_error"] = str(e)
            out["live"] = status(c)
            c.close()
            c = McpClient(binary, d)
            out["recovered"] = status(c)
            if candidate is not None and out["recovered"]["phase"] == "Ready":
                for i in range(2 if not explicit else 1):
                    cur_ref = status(c)["expected_baseline_snapshot_id"]
                    propose(c, i)
                    de = c.tool(
                        "evalloop_evaluate_multi_objective",
                        {
                            "job_id": f"j{i}",
                            "baseline_snapshot_id": cur_ref,
                            **metrics(candidate),
                        },
                    )
                    detail = de["decision"]["multi_objective_detail"]
                    metric = next(me for me in detail["metrics"] if me["metric_id"] == M)
                    x: dict[str, Any] = {
                        "observed": metric.get("constraint_observed"),
                        "modality": metric.get("modality"),
                        "status": metric.get("constraint_status"),
                        "final": de["final_decision"],
                        "verdict": detail.get("verdict"),
                    }
                    if x["final"] == "PendingHoldout":
                        hc = {"case_id": "example", "weight": 1.0, **metrics(candidate)}
                        h = c.tool(
                            "evalloop_evaluate_multi_objective_holdout",
                            {
                                "job_id": f"test{i}",
                                "baseline_snapshot_id": cur_ref,
                                "manifest_sha256": cfg["holdout"]["manifest_sha256"],
                                "cases": [hc],
                            },
                        )["holdout"]
                        x.update(holdout=h["category"], ho_final=h["final_decision"])
                    out[f"step_{i}"] = x
                    c.close()
                    c = McpClient(binary, d)
                    x["recovered"] = status(c)
                    if x["recovered"]["phase"] != "Ready":
                        break
            return out
        finally:
            c.close()


def run_checks(binary: str) -> dict[str, bool]:
    checks: dict[str, bool] = {}

    one_2 = trial(binary, [368_608.0], warmup=2, goal=False, candidate=[2_715_312.0])
    checks["one_snapshot"] = one_2.get("step_0", {}).get("holdout") == "Passed"

    for stat, vals in [
        ("Max", [4_000_000.0, 1_000_000.0, 1_000_000.0]),
        ("Sum", [1_200_000.0] * 3),
        ("Min", [1_000_000.0, 4_000_000.0, 4_000_000.0]),
    ]:
        a = trial(binary, vals, warmup=0, stat=stat)
        b = trial(binary, vals, warmup=2, stat=stat)
        checks[f"baseline_{stat}"] = all(
            b[ph]["baseline_feasible"] is False
            and b[ph]["phase"] == "Ready"
            and b[ph]["frontier_size"] == 0
            and b[ph]["baseline_constraint_statuses"].get(M) == "Violated"
            and a[ph]["baseline_constraint_values"] == b[ph]["baseline_constraint_values"]
            for ph in ("live", "recovered")
        )
        amb = trial(binary, vals, warmup=2, stat=stat, explicit=False)
        checks[f"untagged_ambiguous_baseline_{stat}"] = (
            "ambiguous baseline calibration" in amb.get("calibration_error", "")
            and amb["live"]["phase"] == "Uninitialized"
            and amb["live"]["frontier_size"] == 0
            and amb["recovered"]["phase"] == "Uninitialized"
            and amb["recovered"]["frontier_size"] == 0
        )

    for stat, vals in [
        ("Max", [4_000_000.0, 1_000_000.0, 1_000_000.0]),
        ("Sum", [1_200_000.0] * 3),
    ]:
        same = trial(binary, vals, stat=stat, goal=False, candidate=vals)
        checks[f"same_{stat}"] = (
            same["live"]["baseline_constraint_values"][M] == same["step_0"]["observed"]
            and same["step_0"]["status"] == "Violated"
            and same["recovered"]["baseline_constraint_statuses"].get(M) == "Violated"
        )
        first = trial(binary, [368_608.0] * 3, stat=stat, goal=False, explicit=False, candidate=vals)
        checks[f"first_vs_repeat_{stat}"] = (
            first["step_0"]["observed"] == first["step_1"]["observed"]
            and first["step_0"]["status"] == "Violated"
        )
        for explicit in (True, False):
            no_ho = trial(
                binary,
                [368_608.0] * 3,
                stat=stat,
                goal=False,
                explicit=explicit,
                candidate=vals,
                holdout=False,
            )
            checks[f"no_holdout_explicit_{explicit}_{stat}"] = (
                no_ho["step_0"]["recovered"]["promotions_count"] == 0
                and no_ho["step_0"]["status"] == "Violated"
            )
    return checks


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True)
    args = parser.parse_args()
    results = run_checks(args.binary)
    for k, v in results.items():
        print(f"{k}: {'PASS' if v else 'FAIL'}")
    passed = sum(results.values())
    print(f"Warmup contract gate: {passed}/{len(results)} passed")
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
