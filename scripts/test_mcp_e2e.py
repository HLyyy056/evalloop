#!/usr/bin/env python3
"""End-to-end test for EvalLoop native JSON-RPC 2.0 stdio MCP server (13 tools)
and full `--run-dir` stateful CLI lifecycle."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


class McpClient:
    def __init__(self, binary: str, extra_args: list[str]) -> None:
        self.proc = subprocess.Popen(
            [binary, "mcp", *extra_args],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._next_id = 1

    def send(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        assert self.proc.stdin is not None and self.proc.stdout is not None
        req_id = self._next_id
        self._next_id += 1
        msg: dict[str, Any] = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            msg["params"] = params
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            stderr = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"MCP server closed stdout unexpectedly. stderr={stderr}")
        resp = json.loads(line)
        assert resp["id"] == req_id, f"ID mismatch: {resp}"
        return resp

    def notify(self, method: str, params: dict[str, Any] | None = None) -> None:
        assert self.proc.stdin is not None
        msg: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        rc = self.proc.wait(timeout=5)
        if rc != 0:
            stderr = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"MCP server exited with code {rc}: {stderr}")


def call_tool(client: McpClient, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
    resp = client.send("tools/call", {"name": name, "arguments": arguments})
    assert "result" in resp, f"Expected result in {resp}"
    result = resp["result"]
    assert not result.get("isError", False), f"Tool {name} errored: {result}"
    return result["structuredContent"]


def make_config() -> dict[str, Any]:
    return {
        "session_id": "e2e-mcp-session",
        "title": "MCP Native Stdio E2E",
        "description": "End-to-end stdio JSON-RPC & --run-dir verification",
        "direction": "LowerIsBetter",
        "goal_metric": 80.0,
        "max_evals": 10,
        "max_fix_attempts": 1,
        "aba": {
            "direction": "LowerIsBetter",
            "max_drift_ratio": 0.05,
            "noise_multiplier": 2.0,
            "min_abs_gain": 0.0,
            "min_rel_gain": 0.02,
            "max_regression_ratio": 0.02,
            "alpha": 0.05,
            "require_significance": False,
            "bootstrap_resamples": 200,
            "seed": "202612",
        },
        "gate": {
            "tracks": [
                {"name": "algo", "max_proposals": 5, "max_consecutive_failures": 2},
                {"name": "cache", "max_proposals": 5, "max_consecutive_failures": 2},
            ],
            "global_proposal_budget": 10,
            "top_bottlenecks": ["latency_ms"],
            "allowed_files": ["src/core.mbt"],
            "param_schemas": [
                {
                    "name": "tile",
                    "required": True,
                    "spec": ["NumericStep", {"step": 16.0, "origin": 0.0}],
                }
            ],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": [
            {
                "case_id": "primary_case",
                "weight": 7.0,
                "role": "Primary",
                "max_regression_ratio": 0.02,
            },
            {
                "case_id": "guard_case",
                "weight": 3.0,
                "role": "Guard",
                "max_regression_ratio": 0.02,
            },
        ],
    }


def run_cli_lifecycle_e2e(binary: str) -> None:
    """Verify full --run-dir CLI lifecycle + ingest subcommands."""
    with tempfile.TemporaryDirectory(prefix="evalloop_cli_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "run"
        cfg_path = d / "config.json"
        cfg_path.write_text(json.dumps(make_config()), encoding="utf-8")

        def run_ev(*args: str) -> dict[str, Any]:
            proc = subprocess.run(
                [binary, *args], check=True, capture_output=True, text=True
            )
            return json.loads(proc.stdout)

        # 1. init
        st_init = run_ev("init", "--run-dir", str(run_dir), "--config", str(cfg_path))
        assert st_init["phase"] == "Uninitialized"

        # 2. ingest hyperfine JSON via CLI
        hf_file = d / "bench.json"
        hf_file.write_text(
            json.dumps(
                {
                    "results": [
                        {"command": "base", "times": [0.100, 0.101, 0.099, 0.100, 0.102]}
                    ]
                }
            ),
            encoding="utf-8",
        )
        ing = run_ev("ingest", "--format", "hyperfine", "--input", str(hf_file))
        assert abs(ing["summary"]["median"] - 100.0) < 1e-6

        # 3. calibrate (weights 7.0 + 3.0 = 10.0 normalize cleanly to 85.0!)
        samples_path = d / "baseline.json"
        samples_path.write_text(
            json.dumps(
                {
                    "primary_case": ing["samples"],
                    "guard_case": [50.0, 50.1, 49.9, 50.0, 50.0],
                }
            ),
            encoding="utf-8",
        )
        cal = run_ev(
            "calibrate",
            "--run-dir",
            str(run_dir),
            "--snapshot",
            "base-0",
            "--samples",
            str(samples_path),
            "--bottlenecks",
            "latency_ms",
        )
        assert abs(cal["weighted_baseline"] - 85.0) < 1e-6

        # 4. propose -> start-eval -> record-failure (compile retry) -> evaluate -> GoalReached
        hyp_path = d / "hyp.json"
        hyp_path.write_text(
            json.dumps(
                {
                    "hypothesis_id": "h-cli-1",
                    "track": "algo",
                    "title": "Vectorized scan",
                    "mechanism": "Reduces cache misses",
                    "target_metric": "latency_ms",
                    "params": {"tile": ["Number", 32.0]},
                    "target_files": ["src/core.mbt"],
                    "patch_content": "const TILE = 32",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.04,
                        "falsify_if": "gain < 4%",
                        "guard_invariants": ["exact_match"],
                    },
                }
            ),
            encoding="utf-8",
        )
        prop = run_ev("propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_path))
        assert prop["decision"][0] == "Admitted"

        started = run_ev("start-eval", "--run-dir", str(run_dir), "--job-id", "job-cli-1")
        assert started["job_id"] == "job-cli-1"

        failed = run_ev(
            "record-failure",
            "--run-dir",
            str(run_dir),
            "--stage",
            "compile",
            "--message",
            "syntax error",
        )
        assert failed["phase"][0] == "Fixing"

        meas_path = d / "meas.json"
        meas_path.write_text(
            json.dumps(
                [
                    {
                        "case_id": "primary_case",
                        "weight": 7.0,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "max_regression_ratio": 0.02,
                        "a1": [100.0, 100.2, 99.8, 100.1, 99.9],
                        "b": [85.0, 85.2, 84.8, 85.1, 84.9],
                        "a2": [100.1, 100.0, 99.9, 100.2, 99.8],
                    },
                    {
                        "case_id": "guard_case",
                        "weight": 3.0,
                        "role": "Guard",
                        "accuracy_passed": True,
                        "max_regression_ratio": 0.02,
                        "a1": [50.0, 50.1, 49.9, 50.0, 50.0],
                        "b": [50.0, 50.1, 49.9, 50.0, 50.0],
                        "a2": [50.0, 50.1, 49.9, 50.0, 50.0],
                    },
                ]
            ),
            encoding="utf-8",
        )
        ev = run_ev(
            "evaluate",
            "--run-dir",
            str(run_dir),
            "--measurements",
            str(meas_path),
            "--domain",
            "cli-tool",
            "--tags",
            "hyperfine,vectorized",
        )
        assert ev["evaluation"]["verdict"] == "Promote"
        assert ev["status"]["halt_kind"] == "GoalReached"

        # 5. status, kb-query, report, recover
        st = run_ev("status", "--run-dir", str(run_dir))
        assert st["status"]["promotions_count"] == 1
        assert st["diagnostics"]["wal_integrity_ok"] is True

        q_path = d / "query.json"
        q_path.write_text(
            json.dumps(
                {
                    "domain": "cli-tool",
                    "track": "algo",
                    "bottleneck": "latency_ms",
                    "tags": ["hyperfine"],
                    "numeric_profile": {},
                    "top_k": 3,
                }
            ),
            encoding="utf-8",
        )
        kb_res = run_ev("kb-query", "--run-dir", str(run_dir), "--query", str(q_path), "--markdown")
        assert kb_res["total_kb_entries"] == 1

        rep_out = d / "report.html"
        subprocess.run(
            [binary, "report", "--run-dir", str(run_dir), "--format", "html", "--out", str(rep_out)],
            check=True,
            capture_output=True,
            text=True,
        )
        assert "<!DOCTYPE html>" in rep_out.read_text(encoding="utf-8")

        rec = run_ev("recover", "--run-dir", str(run_dir))
        assert rec["recovery_outcome"] == "Clean"


def run_e2e(binary: str) -> None:
    cfg = make_config()
    with tempfile.TemporaryDirectory(prefix="evalloop_mcp_e2e_") as tmp:
        run_dir = Path(tmp) / "mcp_run"

        # --- Phase 1: Live session over stdio with --run-dir atomic persistence ---
        client = McpClient(binary, ["--run-dir", str(run_dir)])
        init = client.send("initialize", {"clientInfo": {"name": "e2e-test", "version": "0.2.0"}})
        assert init["result"]["serverInfo"]["name"] == "evalloop-mcp"
        client.notify("notifications/initialized")

        tools = client.send("tools/list")["result"]["tools"]
        tool_names = {t["name"] for t in tools}
        assert len(tools) == 13, f"Expected 13 tools, got {len(tools)}: {tool_names}"
        assert {
            "evalloop_start_eval",
            "evalloop_record_eval_failure",
            "evalloop_ingest_benchmark",
        }.issubset(tool_names)

        # Ingest tool test (LLM eval JSONL + hyperfine)
        ing_llm = call_tool(
            client,
            "evalloop_ingest_benchmark",
            {
                "format": "llm_eval_jsonl",
                "content": '{"pass":true,"score":1.0}\n{"pass":false,"score":0.0,"error_type":"schema_err"}\n{"pass":false,"score":0.0,"error_type":"schema_err"}\n',
            },
        )
        assert ing_llm["top_bottlenecks"] == ["schema_err"]

        # Init + Calibrate (weights [7.0, 3.0] normalize to 85.0!)
        call_tool(client, "evalloop_init_session", {"config": cfg})
        cal = call_tool(
            client,
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "base-0",
                "case_samples": {
                    "primary_case": [100.0, 100.1, 99.9, 100.2, 99.8],
                    "guard_case": [50.0, 50.1, 49.9, 50.0, 50.0],
                },
                "bottlenecks": ["latency_ms"],
            },
        )
        assert abs(cal["weighted_baseline"] - 85.0) < 1e-9

        # Propose -> start_eval -> record_eval_failure (compile retry) -> evaluate -> GoalReached
        prop = call_tool(
            client,
            "evalloop_propose_hypothesis",
            {
                "hypothesis": {
                    "hypothesis_id": "h-e2e-1",
                    "track": "algo",
                    "title": "Tile 32 vectorized scan",
                    "mechanism": "Reduces L1 misses",
                    "target_metric": "latency_ms",
                    "params": {"tile": ["Number", 32.0]},
                    "target_files": ["src/core.mbt"],
                    "patch_content": "const TILE = 32",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.04,
                        "falsify_if": "weighted latency fails to drop >= 4%",
                        "guard_invariants": ["exact_match"],
                    },
                }
            },
        )
        assert prop["decision"][0] == "Admitted"

        st_start = call_tool(client, "evalloop_start_eval", {"job_id": "job-mcp-1"})
        assert st_start["job_id"] == "job-mcp-1"

        st_fail = call_tool(
            client,
            "evalloop_record_eval_failure",
            {"stage": "compile", "message": "missing import"},
        )
        assert st_fail["phase"][0] == "Fixing"

        ev = call_tool(
            client,
            "evalloop_evaluate_aba",
            {
                "domain": "storage",
                "tags": ["vectorized", "tile"],
                "measurements": [
                    {
                        "case_id": "primary_case",
                        "weight": 7.0,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "max_regression_ratio": 0.02,
                        "a1": [100.0, 100.2, 99.8, 100.1, 99.9],
                        "b": [85.0, 85.2, 84.8, 85.1, 84.9],
                        "a2": [100.1, 100.0, 99.9, 100.2, 99.8],
                    },
                    {
                        "case_id": "guard_case",
                        "weight": 3.0,
                        "role": "Guard",
                        "accuracy_passed": True,
                        "max_regression_ratio": 0.02,
                        "a1": [50.0, 50.1, 49.9, 50.0, 50.0],
                        "b": [50.0, 50.1, 49.9, 50.0, 50.0],
                        "a2": [50.0, 50.1, 49.9, 50.0, 50.0],
                    },
                ],
            },
        )
        assert ev["evaluation"]["verdict"] == "Promote"
        assert ev["harvested_kb_entries"] == 1
        assert ev["status"]["halt_kind"] == "GoalReached"
        client.close()

        # --- Phase 2: Restart fresh MCP server pointing at same --run-dir -> auto-resumes! ---
        wal_path = run_dir / "session.wal.jsonl"
        assert wal_path.exists() and (run_dir / "state.json").exists()
        # Append torn crash line to simulate abrupt SIGKILL before restart!
        wal_path.write_text(
            wal_path.read_text(encoding="utf-8") + '{"seq":999,"corrupted":',
            encoding="utf-8",
        )
        client2 = McpClient(binary, ["--run-dir", str(run_dir)])
        # Immediately call evalloop_get_status WITHOUT init_session -> auto-recovered!
        resumed = call_tool(client2, "evalloop_get_status", {})
        assert resumed["status"]["promotions_count"] == 1
        assert resumed["status"]["halt_kind"] == "GoalReached"
        assert resumed["diagnostics"]["wal_integrity_ok"] is True

        kb_out = call_tool(
            client2,
            "evalloop_query_kb",
            {
                "query": {
                    "domain": "storage",
                    "track": "algo",
                    "bottleneck": "latency_ms",
                    "tags": ["vectorized"],
                    "numeric_profile": {},
                    "top_k": 3,
                },
                "export_markdown": True,
            },
        )
        assert kb_out["total_kb_entries"] == 1
        assert "Tile 32 vectorized scan" in kb_out["markdown"]
        client2.close()

    run_cli_lifecycle_e2e(binary)
    print(
        "MCP stdio (13 tools, --run-dir auto-resume) & full --run-dir CLI E2E PASSED!"
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="E2E test for EvalLoop native MCP stdio server & --run-dir CLI"
    )
    parser.add_argument(
        "--binary", required=True, help="Path to compiled native evalloop binary"
    )
    args = parser.parse_args()
    run_e2e(args.binary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
