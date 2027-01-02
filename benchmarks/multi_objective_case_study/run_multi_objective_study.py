#!/usr/bin/env python3
"""Reproducible heterogeneous multi-objective LLM/Agent case study driven
end-to-end by compiled native `evalloop mcp` (`evalloop_evaluate_multi_objective`).

Objectives & Hard Constraints:
  - accuracy       (HigherIsBetter, Objective, min_abs_gain=0.01, min_rel_gain=0.01)
  - p95_latency_ms (LowerIsBetter,  Objective, min_abs_gain=1.0,  min_rel_gain=0.02)
  - cost_usd       (LowerIsBetter,  HardConstraint <= 0.025)

Demonstrates 4 realistic candidate rounds:
  1. h-01-naive-regress:  accuracy drops -> Regress (Revert)
  2. h-02-cost-overrun:   accuracy +12%, latency down, cost $0.031 > $0.025 -> ConstraintViolated (Revert)
  3. h-03-heavy-rag:      accuracy +10%, latency +12ms (cost OK) -> AcceptParetoTradeOff (frontier 1 -> 2)
  4. h-04-distilled-rag:  accuracy +14%, latency -14ms (cost OK) -> PromoteDominant (frontier pruned 2 -> 1)
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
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
        self.send("initialize", {"clientInfo": {"name": "mo-case-study", "version": "0.8.1"}})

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

    def call(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        res = resp["result"]
        if res.get("isError", False):
            raise RuntimeError(f"{name} failed: {res['content'][0]['text']}")
        return res["structuredContent"]

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        self.proc.wait(timeout=10)


def wave(center: float, spread: float) -> list[float]:
    offs = [0.0, 1.0, -1.0, 0.5, -0.5, 0.25, -0.25, 0.0]
    return [round(center + o * spread, 6) for o in offs]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True)
    parser.add_argument("--out-dir", default="benchmarks/multi_objective_case_study/artifacts")
    parser.add_argument("--write-md", action="store_true")
    args = parser.parse_args()

    out_dir = Path(args.out_dir)
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    run_dir = out_dir / "session_run"

    cfg = {
        "session_id": "mo-llm-agent-study",
        "title": "Heterogeneous LLM/Agent Multi-Objective Pareto Study",
        "description": "Maximize accuracy and minimize p95 latency under hard cost_usd <= 0.025 constraint",
        "direction": "HigherIsBetter",
        "max_evals": 16,
        "max_fix_attempts": 0,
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
            "seed": "202706",
        },
        "gate": {
            "tracks": [
                {"name": "prompt", "max_proposals": 4, "max_consecutive_failures": 2},
                {"name": "rag", "max_proposals": 4, "max_consecutive_failures": 2},
                {"name": "distill", "max_proposals": 4, "max_consecutive_failures": 2},
            ],
            "global_proposal_budget": 12,
            "top_bottlenecks": ["accuracy", "p95_latency_ms"],
            "allowed_files": ["config/agent.json", "prompts/system.md"],
            "param_schemas": [{"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": [
            {"case_id": "accuracy", "weight": 0.5, "role": "Primary", "max_regression_ratio": 0.02},
            {"case_id": "p95_latency_ms", "weight": 0.3, "role": "Primary", "max_regression_ratio": 0.02},
            {"case_id": "cost_usd", "weight": 0.2, "role": "Guard", "max_regression_ratio": 0.05},
        ],
        "scoring_mode": "GeometricMean",
        "metrics": [
            {"metric_id": "accuracy", "unit": "ratio", "direction": "HigherIsBetter", "role": "Objective", "min_abs_gain": 0.01, "min_rel_gain": 0.01},
            {"metric_id": "p95_latency_ms", "unit": "ms", "direction": "LowerIsBetter", "role": "Objective", "min_abs_gain": 1.0, "min_rel_gain": 0.02},
            {"metric_id": "cost_usd", "unit": "usd", "direction": "LowerIsBetter", "role": ["HardConstraint", {"limit": 0.025}], "min_abs_gain": 0.0, "min_rel_gain": 0.0},
        ],
        "allow_pareto_tradeoff": True,
    }

    cli = McpClient(args.binary, run_dir)
    summary_rows: list[dict[str, Any]] = []
    try:
        cli.call("evalloop_init_session", {"config": cfg})
        cli.call(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "baseline-0",
                "case_samples": {
                    "accuracy": wave(0.80, 0.004),
                    "p95_latency_ms": wave(100.0, 0.6),
                    "cost_usd": wave(0.020, 0.0004),
                },
                "bottlenecks": ["accuracy", "p95_latency_ms"],
            },
        )
        rounds = [
            ("h-01-naive-regress", "prompt", "Drop few-shot examples", "Shorter prompt drops accuracy without meaningful speedup", 0.74, 100.0, 0.016),
            ("h-02-cost-overrun", "prompt", "Switch to frontier reasoning model", "Stronger model exceeds $0.025 cost cap", 0.90, 96.0, 0.031),
            ("h-03-heavy-rag", "rag", "Add cross-encoder reranker (k=20)", "Higher accuracy with +12ms latency within cost cap", 0.88, 112.0, 0.022),
            ("h-04-distilled-rag", "distill", "Quantized reranker + cached embeddings", "Higher accuracy AND lower latency within cost cap", 0.91, 86.0, 0.020),
        ]
        for idx, (hid, track, title, mech, acc_b, lat_b, cost_b) in enumerate(rounds, 1):
            cli.call(
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": hid,
                        "track": track,
                        "title": title,
                        "mechanism": mech,
                        "target_metric": "accuracy",
                        "params": {"variant": ["Text", hid]},
                        "target_files": ["config/agent.json"],
                        "patch_content": hid,
                        "falsification": {
                            "expected_direction": "HigherIsBetter",
                            "min_expected_rel_gain": 0.02,
                            "falsify_if": "objective gain < 2% or cost exceeds $0.025",
                            "guard_invariants": ["schema_ok"],
                        },
                    }
                },
            )
            out = cli.call(
                "evalloop_evaluate_multi_objective",
                {
                    "job_id": f"mo-study-{idx}",
                    "accuracy_status": "Passed",
                    "measurements": [
                        {"metric_id": "accuracy", "a1": wave(0.80, 0.004), "b": wave(acc_b, 0.004), "a2": wave(0.80, 0.004)},
                        {"metric_id": "p95_latency_ms", "a1": wave(100.0, 0.6), "b": wave(lat_b, 0.6), "a2": wave(100.0, 0.6)},
                        {"metric_id": "cost_usd", "a1": wave(0.020, 0.0004), "b": wave(cost_b, 0.0004), "a2": wave(0.020, 0.0004)},
                    ],
                },
            )
            mo_verdict = out["decision"]["multi_objective_detail"]["verdict"]
            if isinstance(mo_verdict, list):
                mo_verdict = mo_verdict[0]
            final_dec = out["final_decision"]
            if isinstance(final_dec, list):
                final_dec = final_dec[0]
            frontier_len = len(out["status"].get("pareto_frontier") or [])
            summary_rows.append(
                {
                    "round": idx,
                    "hypothesis_id": hid,
                    "track": track,
                    "accuracy": acc_b,
                    "p95_latency_ms": lat_b,
                    "cost_usd": cost_b,
                    "mo_verdict": mo_verdict,
                    "final_decision": final_dec,
                    "frontier_size": frontier_len,
                }
            )
        final_status = cli.call("evalloop_get_status", {})
        wal_text = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
        md_report = cli.call("evalloop_generate_report", {"format": "markdown"})["content"]
    finally:
        cli.close()

    (out_dir / "session.wal.jsonl").write_text(wal_text, encoding="utf-8")
    (out_dir / "report.md").write_text(md_report, encoding="utf-8")
    (out_dir / "config.json").write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
    summary = {
        "rows": summary_rows,
        "wal_integrity_ok": final_status["diagnostics"]["wal_integrity_ok"],
        "final_frontier": final_status["status"]["pareto_frontier"],
    }
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    assert summary["wal_integrity_ok"] is True
    assert summary_rows[0]["mo_verdict"] == "Regress"
    assert summary_rows[1]["mo_verdict"] == "ConstraintViolated"
    assert summary_rows[2]["final_decision"] == "AcceptParetoTradeOff" and summary_rows[2]["frontier_size"] == 2
    assert summary_rows[3]["final_decision"] == "Promote" and summary_rows[3]["frontier_size"] == 1

    if args.write_md:
        case_md = [
            "# Heterogeneous Multi-Objective LLM/Agent Pareto Case Study (Controlled Synthetic Protocol Study)",
            "",
            "> **Provenance**: Controlled synthetic protocol study (distinct from real-workload CPU CSV, `moonbitlang/x` JSON5, BEIR NFCorpus RAG, and Ascend 910B3 NPU replay studies). Executed end-to-end by compiled native **`evalloop 0.8.1`** (`evalloop mcp` + `evalloop_evaluate_multi_objective`) with **Objectives** `accuracy ↑` & `p95_latency_ms ↓` and **HardConstraint** `cost_usd <= $0.025` (unit-invariant anchor baseline calibration `0.80`, Holm-Bonferroni FWER control on objectives, autocorrelation-inflated Bootstrap CI on hard constraint, strict Pareto antichain).",
            "",
            "| Round | Candidate (`track`) | Accuracy ↑ | P95 Latency ↓ | Cost ↓ (`≤ $0.025`) | Multi-Objective Verdict | Final Decision | Pareto Frontier |",
            "|---:|---|---:|---:|---:|---|---|---:|",
        ]
        for r in summary_rows:
            case_md.append(
                f"| {r['round']} | `{r['hypothesis_id']}` (`{r['track']}`) | {r['accuracy']:.2f} | {r['p95_latency_ms']:.1f} ms | ${r['cost_usd']:.3f} | `{r['mo_verdict']}` | **`{r['final_decision']}`** | `{r['frontier_size']}` |"
            )
        case_md.extend(
            [
                "",
                "## Reproducibility",
                "",
                "```bash",
                "bash benchmarks/multi_objective_case_study/run_study.sh",
                "```",
                "",
                "Archived outputs: `artifacts/summary.json`, `artifacts/session.wal.jsonl`, `artifacts/config.json`, `artifacts/report.md`.",
            ]
        )
        Path("benchmarks/multi_objective_case_study/CASE_STUDY.md").write_text("\n".join(case_md) + "\n", encoding="utf-8")

    print("Multi-objective case study PASSED:", json.dumps(summary_rows))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
