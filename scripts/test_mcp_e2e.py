#!/usr/bin/env python3
"""End-to-end test for EvalLoop v0.5.1 native JSON-RPC 2.0 stdio MCP server
(19 tools), 3-zone non-inferiority Holdout Gate, fail-closed execution-path
telemetry, runtime EnvironmentFingerprint binding (canonical digest + exec-aba
preflight), GeometricMean scoring, dual-MCP live task leases + heartbeat renewal,
preflight exec-aba, raw-byte stdout SHA-256 verification, sample-size feasibility
planner, native ABBA verification, P0-1 three-layer falsification, P0-4 coverage
checks, and full `--run-dir` CLI."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
import time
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
            "--job-id",
            "job-cli-1",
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
        assert ev["statistical_verdict"] == "Promote"
        assert ev["contract_outcome"] == "Satisfied"
        assert ev["final_decision"] == "Promote"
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
        init = client.send("initialize", {"clientInfo": {"name": "e2e-test", "version": "0.9.2"}})
        assert init["result"]["serverInfo"]["name"] == "evalloop-mcp"
        assert init["result"]["serverInfo"]["version"] == "0.9.2"
        client.notify("notifications/initialized")

        tools = client.send("tools/list")["result"]["tools"]
        tool_names = {t["name"] for t in tools}
        assert len(tools) == 24, f"Expected 24 tools, got {len(tools)}: {tool_names}"
        assert "evalloop_verify_provenance" in tool_names
        assert "evalloop_evaluate_multi_objective_holdout" in tool_names
        assert {
            "evalloop_start_eval",
            "evalloop_record_eval_failure",
            "evalloop_heartbeat",
            "evalloop_plan_evaluation",
            "evalloop_ingest_benchmark",
            "evalloop_evaluate_interleaved",
            "evalloop_evaluate_paired_binary",
            "evalloop_evaluate_paired_binary_session",
            "evalloop_evaluate_multi_objective",
            "evalloop_evaluate_sequential",
            "evalloop_evaluate_abba",
            "evalloop_evaluate_holdout",
        }.issubset(tool_names)

        # P1-2: Standalone sample-size planner over MCP
        plan_out = call_tool(
            client,
            "evalloop_plan_evaluation",
            {
                "protocol": "abba",
                "planned_units": 6,
                "alpha": 0.007392,
                "warmup_runs": 1,
            },
        )
        assert plan_out["significance_reachable"] is False
        assert plan_out["min_reachable_units"] == 9
        assert plan_out["recommended_units"] == 10

        # Interleaved ABBA and Paired Binary MCP tools
        pb_out = call_tool(
            client,
            "evalloop_evaluate_paired_binary",
            {
                "counts": {
                    "both_pass": 65,
                    "base_only_pass": 1,
                    "cand_only_pass": 11,
                    "both_fail": 23,
                }
            },
        )
        assert pb_out["verdict"] == "Promote"
        assert pb_out["mcnemar_exact_p"] < 0.01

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
            {"job_id": "job-mcp-1", "stage": "compile", "message": "missing import"},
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
        assert ev["statistical_verdict"] == "Promote"
        assert ev["contract_outcome"] == "Satisfied"
        assert ev["final_decision"] == "Promote"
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
    run_concurrent_mcp_cli_e2e(binary)
    run_dual_mcp_lease_and_job_id_e2e(binary)
    run_p01_falsification_e2e(binary)
    run_exec_aba_and_paired_binary_e2e(binary)
    run_p1_preflight_stale_failure_and_heartbeat_e2e(binary)
    run_concurrency_reservation_and_confirmation_e2e(binary)
    run_v041_raw_stdout_and_plan_e2e(binary)
    run_v050_governance_e2e(binary)
    print(
        "MCP stdio (24 tools incl. verify_provenance, MultiObjective Holdout, PairedBinary/MultiObjective Pareto/Sequential e-values, preset CLI, leak-free Holdout Gate, EnvironmentFingerprint, MechanismContract, GeometricMean, atomic exec-aba reservation/CAS, raw-byte stdout check & sample-size planner) & full CLI E2E PASSED!"
    )


def run_concurrent_mcp_cli_e2e(binary: str) -> None:
    """P0-2 E2E: Persistent MCP server + concurrent CLI mutation on same --run-dir.
    Read-only MCP ops (ping, get_status) MUST NEVER clobber external CLI commits."""
    cfg = make_config()
    with tempfile.TemporaryDirectory(prefix="evalloop_p02_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "shared_run"
        client = McpClient(binary, ["--run-dir", str(run_dir)])
        try:
            client.send("initialize", {"clientInfo": {"name": "p02-test", "version": "0.3.0"}})
            call_tool(client, "evalloop_init_session", {"config": cfg})
            call_tool(
                client,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {
                        "primary_case": [100.0, 100.1, 99.9, 100.0, 100.0],
                        "guard_case": [50.0, 50.0, 50.0, 50.0, 50.0],
                    },
                    "bottlenecks": ["latency_ms"],
                },
            )
            # External CLI process submits a hypothesis to the SAME --run-dir while MCP is alive!
            hyp_path = d / "cli_hyp.json"
            hyp_path.write_text(
                json.dumps(
                    {
                        "hypothesis_id": "h-from-cli",
                        "track": "algo",
                        "title": "External CLI proposal",
                        "mechanism": "Concurrent process safety test",
                        "target_metric": "latency_ms",
                        "params": {"tile": ["Number", 64.0]},
                        "target_files": ["src/core.mbt"],
                        "patch_content": "const TILE = 64",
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
            cli_prop = subprocess.run(
                [binary, "propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_path)],
                check=True,
                capture_output=True,
                text=True,
            )
            prop_data = json.loads(cli_prop.stdout)
            assert prop_data["decision"][0] == "Admitted"
            wal_after_cli = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")

            # Send read-only ping + tools/list to persistent MCP -> MUST NOT overwrite WAL!
            ping_resp = client.send("ping")
            assert "result" in ping_resp
            assert (run_dir / "session.wal.jsonl").read_text(encoding="utf-8") == wal_after_cli

            # Send evalloop_get_status -> MCP reloads fresh WAL and sees CLI proposal!
            st = call_tool(client, "evalloop_get_status", {})
            assert st["status"]["proposals_used"] == 1
            assert st["status"]["phase"][0] == "PendingCandidate"
            assert st["status"]["phase"][1]["hypothesis_id"] == "h-from-cli"

            # MCP can now directly evaluate the CLI-proposed candidate without losing state!
            ev = call_tool(
                client,
                "evalloop_evaluate_aba",
                {
                    "measurements": [
                        {
                            "case_id": "primary_case",
                            "weight": 7.0,
                            "role": "Primary",
                            "accuracy_passed": True,
                            "max_regression_ratio": 0.02,
                            "a1": [100.0, 100.1, 99.9, 100.0, 100.0],
                            "b": [85.0, 85.1, 84.9, 85.0, 85.0],
                            "a2": [100.0, 100.1, 99.9, 100.0, 100.0],
                        },
                        {
                            "case_id": "guard_case",
                            "weight": 3.0,
                            "role": "Guard",
                            "accuracy_passed": True,
                            "max_regression_ratio": 0.02,
                            "a1": [50.0, 50.0, 50.0, 50.0, 50.0],
                            "b": [50.0, 50.0, 50.0, 50.0, 50.0],
                            "a2": [50.0, 50.0, 50.0, 50.0, 50.0],
                        },
                    ]
                },
            )
            assert ev["final_decision"] == "Promote"
            assert ev["status"]["promotions_count"] == 1
        finally:
            client.close()


def run_p01_falsification_e2e(binary: str) -> None:
    """P0-1 E2E: Promised 5% gain, measured 3.4% (> 2% threshold) ->
    statistical_verdict=Promote, contract_outcome=Falsified, final_decision=Revert."""
    cfg = make_config()
    cfg["max_fix_attempts"] = 0
    with tempfile.TemporaryDirectory(prefix="evalloop_p01_e2e_") as tmp:
        run_dir = Path(tmp) / "run"
        client = McpClient(binary, ["--run-dir", str(run_dir)])
        try:
            client.send("initialize", {"clientInfo": {"name": "p01-test", "version": "0.4.0"}})
            call_tool(client, "evalloop_init_session", {"config": cfg})
            call_tool(
                client,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {
                        "primary_case": [100.0, 100.1, 99.9, 100.0, 100.0],
                        "guard_case": [50.0, 50.0, 50.0, 50.0, 50.0],
                    },
                    "bottlenecks": ["latency_ms"],
                },
            )
            prop = call_tool(
                client,
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": "h-overpromise",
                        "track": "algo",
                        "title": "Over-promised 5% tweak",
                        "mechanism": "Only delivers 3.4%",
                        "target_metric": "latency_ms",
                        "params": {"tile": ["Number", 32.0]},
                        "target_files": ["src/core.mbt"],
                        "patch_content": "const TILE = 32",
                        "falsification": {
                            "expected_direction": "LowerIsBetter",
                            "min_expected_rel_gain": 0.05,
                            "falsify_if": "gain < 5%",
                            "guard_invariants": ["exact"],
                        },
                    }
                },
            )
            assert prop["decision"][0] == "Admitted"
            ev = call_tool(
                client,
                "evalloop_evaluate_aba",
                {
                    "measurements": [
                        {
                            "case_id": "primary_case",
                            "weight": 7.0,
                            "role": "Primary",
                            "accuracy_passed": True,
                            "accuracy_status": "Passed",
                            "max_regression_ratio": 0.02,
                            "a1": [100.0, 100.1, 99.9, 100.0, 100.0],
                            "b": [96.0, 96.1, 95.9, 96.0, 96.0],
                            "a2": [100.0, 100.1, 99.9, 100.0, 100.0],
                        },
                        {
                            "case_id": "guard_case",
                            "weight": 3.0,
                            "role": "Guard",
                            "accuracy_passed": True,
                            "accuracy_status": "Passed",
                            "max_regression_ratio": 0.02,
                            "a1": [50.0, 50.0, 50.0, 50.0, 50.0],
                            "b": [50.0, 50.0, 50.0, 50.0, 50.0],
                            "a2": [50.0, 50.0, 50.0, 50.0, 50.0],
                        },
                    ]
                },
            )
            assert ev["statistical_verdict"] == "Promote"
            assert isinstance(ev["contract_outcome"], list) and ev["contract_outcome"][0] == "Falsified"
            assert isinstance(ev["final_decision"], list) and ev["final_decision"][0] == "Revert"
            assert ev["status"]["promotions_count"] == 0
            assert ev["status"]["reversions_count"] == 1
        finally:
            client.close()


def run_dual_mcp_lease_and_job_id_e2e(binary: str) -> None:
    """P0-2 E2E: Dual MCP servers sharing --run-dir with live task leases.
    MCP A starts job `live1` -> MCP B connects to same --run-dir -> B MUST NOT
    halt `live1` -> A omits job_id (must fail) -> A settles with `live1` -> B sees promotion."""
    cfg = make_config()
    with tempfile.TemporaryDirectory(prefix="evalloop_dual_mcp_") as tmp:
        run_dir = Path(tmp) / "shared"
        mcp_a = McpClient(binary, ["--run-dir", str(run_dir), "--lease-ttl-ms", "30000"])
        mcp_b: McpClient | None = None
        try:
            mcp_a.send("initialize", {"clientInfo": {"name": "mcp-a", "version": "0.4.0"}})
            call_tool(mcp_a, "evalloop_init_session", {"config": cfg})
            call_tool(
                mcp_a,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {
                        "primary_case": [100.0, 100.1, 99.9, 100.0, 100.0],
                        "guard_case": [50.0, 50.0, 50.0, 50.0, 50.0],
                    },
                    "bottlenecks": ["latency_ms"],
                },
            )
            call_tool(
                mcp_a,
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": "h-live",
                        "track": "algo",
                        "title": "Live inflight test",
                        "mechanism": "Test lease preservation",
                        "target_metric": "latency_ms",
                        "params": {"tile": ["Number", 32.0]},
                        "target_files": ["src/core.mbt"],
                        "patch_content": "const TILE = 32",
                        "falsification": {
                            "expected_direction": "LowerIsBetter",
                            "min_expected_rel_gain": 0.04,
                            "falsify_if": "gain < 4%",
                            "guard_invariants": ["exact"],
                        },
                    }
                },
            )
            st_start = call_tool(mcp_a, "evalloop_start_eval", {"job_id": "live1"})
            assert st_start["job_id"] == "live1"
            assert (run_dir / ".evalloop.lease.json").exists()

            # Launch MCP B on the SAME --run-dir while `live1` is actively evaluating!
            mcp_b = McpClient(binary, ["--run-dir", str(run_dir)])
            mcp_b.send("initialize", {"clientInfo": {"name": "mcp-b", "version": "0.4.0"}})
            st_b = call_tool(mcp_b, "evalloop_get_status", {})
            assert st_b["status"]["phase"][0] == "Evaluating", f"MCP B killed live session! {st_b}"
            assert st_b["status"]["phase"][1]["job_id"] == "live1"

            # `evalloop recover` without --force-recover must also respect the live lease!
            rec_obs = json.loads(
                subprocess.run(
                    [binary, "recover", "--run-dir", str(run_dir)],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout
            )
            assert rec_obs["observer_only"] is True
            assert rec_obs["recovery_outcome"] == "Clean"
            assert rec_obs["status"]["phase"][0] == "Evaluating"

            # MCP A tries to evaluate WITHOUT job_id while in Evaluating -> MUST FAIL!
            meas_payload = [
                {
                    "case_id": "primary_case",
                    "weight": 7.0,
                    "role": "Primary",
                    "accuracy_passed": True,
                    "accuracy_status": "Passed",
                    "max_regression_ratio": 0.02,
                    "a1": [100.0, 100.1, 99.9, 100.0, 100.0],
                    "b": [85.0, 85.1, 84.9, 85.0, 85.0],
                    "a2": [100.0, 100.1, 99.9, 100.0, 100.0],
                },
                {
                    "case_id": "guard_case",
                    "weight": 3.0,
                    "role": "Guard",
                    "accuracy_passed": True,
                    "accuracy_status": "Passed",
                    "max_regression_ratio": 0.02,
                    "a1": [50.0, 50.0, 50.0, 50.0, 50.0],
                    "b": [50.0, 50.0, 50.0, 50.0, 50.0],
                    "a2": [50.0, 50.0, 50.0, 50.0, 50.0],
                },
            ]
            err_resp = mcp_a.send(
                "tools/call",
                {"name": "evalloop_evaluate_aba", "arguments": {"measurements": meas_payload}},
            )
            assert err_resp["result"]["isError"] is True
            assert "job_id is required" in err_resp["result"]["content"][0]["text"]

            # MCP A settles with matching job_id="live1" -> succeeds & clears lease!
            ev = call_tool(
                mcp_a,
                "evalloop_evaluate_aba",
                {"job_id": "live1", "measurements": meas_payload},
            )
            assert ev["final_decision"] == "Promote"
            assert ev["status"]["promotions_count"] == 1
            assert not (run_dir / ".evalloop.lease.json").exists()

            # MCP B reloads and sees the promotion!
            st_b2 = call_tool(mcp_b, "evalloop_get_status", {})
            assert st_b2["status"]["promotions_count"] == 1
        finally:
            if mcp_b is not None:
                mcp_b.close()
            mcp_a.close()

        # Expired lease recovery verification (short 100ms lease -> sleep 0.2s -> recovers as HaltedInterruptedEval)
        run_dir2 = Path(tmp) / "expired_lease"
        mcp_c = McpClient(binary, ["--run-dir", str(run_dir2), "--lease-ttl-ms", "100"])
        try:
            mcp_c.send("initialize", {"clientInfo": {"name": "mcp-c", "version": "0.4.0"}})
            call_tool(mcp_c, "evalloop_init_session", {"config": cfg})
            call_tool(
                mcp_c,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {
                        "primary_case": [100.0, 100.1, 99.9, 100.0, 100.0],
                        "guard_case": [50.0, 50.0, 50.0, 50.0, 50.0],
                    },
                    "bottlenecks": ["latency_ms"],
                },
            )
            call_tool(
                mcp_c,
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": "h-crash",
                        "track": "algo",
                        "title": "Crash sim",
                        "mechanism": "Test expired lease",
                        "target_metric": "latency_ms",
                        "params": {"tile": ["Number", 32.0]},
                        "target_files": ["src/core.mbt"],
                        "patch_content": "const TILE = 32",
                        "falsification": {
                            "expected_direction": "LowerIsBetter",
                            "min_expected_rel_gain": 0.04,
                            "falsify_if": "gain < 4%",
                            "guard_invariants": ["exact"],
                        },
                    }
                },
            )
            call_tool(mcp_c, "evalloop_start_eval", {"job_id": "dead-job"})
        finally:
            mcp_c.close()

        time.sleep(0.20)
        rec_exp = json.loads(
            subprocess.run(
                [binary, "recover", "--run-dir", str(run_dir2)],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert rec_exp["observer_only"] is False
        assert rec_exp["recovery_outcome"][0] == "HaltedInterruptedEval"


def run_exec_aba_and_paired_binary_e2e(binary: str) -> None:
    """Verify P0-3 live `exec-aba` three-state accuracy & native ABBA ledger
    recording, plus P0-4 incomplete-dataset & duplicate-ID paired-binary guards."""
    with tempfile.TemporaryDirectory(prefix="evalloop_exec_e2e_") as tmp:
        d = Path(tmp)
        src_file = d / "algo.txt"
        src_file.write_text("v1 optimized implementation\n", encoding="utf-8")

        # 1. Without --check-stdout-match / --verify-cmd / --allow-unverified -> Unverified blocks Promote!
        out_unv = json.loads(
            subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    "python3 -c 'import time; time.sleep(0.030); print(\"SUM=100\")'",
                    "--cmd-b",
                    "python3 -c 'import time; time.sleep(0.005); print(\"SUM=100\")'",
                    "--blocks",
                    "6",
                    "--warmup",
                    "1",
                    "--order",
                    "abba",
                    "--source-files",
                    str(src_file),
                ],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert out_unv["accuracy_status"] == "Unverified"
        assert isinstance(out_unv["final_decision"], list) and out_unv["final_decision"][0] == "Revert"
        assert len(out_unv["source_fingerprint"]) == 64

        # 2. Fast broken candidate exiting 0 with WRONG stdout -> caught by --check-stdout-match!
        out_bad = json.loads(
            subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    "python3 -c 'import time; time.sleep(0.030); print(\"SUM=100\")'",
                    "--cmd-b",
                    "python3 -c 'import time; time.sleep(0.005); print(\"SUM=WRONG\")'",
                    "--blocks",
                    "6",
                    "--warmup",
                    "1",
                    "--order",
                    "abba",
                    "--check-stdout-match",
                ],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert out_bad["accuracy_status"] == "Failed"
        assert out_bad["stdout_matched"] is False
        assert isinstance(out_bad["final_decision"], list) and out_bad["final_decision"][0] == "Revert"

        # 3. Failing --verify-cmd (exit 1) -> accuracy_status=Failed, Revert!
        out_vfail = json.loads(
            subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    "python3 -c 'import time; time.sleep(0.030)'",
                    "--cmd-b",
                    "python3 -c 'import time; time.sleep(0.005)'",
                    "--blocks",
                    "6",
                    "--warmup",
                    "1",
                    "--order",
                    "abba",
                    "--verify-cmd",
                    "exit 1",
                ],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert out_vfail["accuracy_status"] == "Failed"
        assert out_vfail["verify_cmd_exit_code"] == 1
        assert isinstance(out_vfail["final_decision"], list) and out_vfail["final_decision"][0] == "Revert"

        # 4. Native ABBA recording into --run-dir with --check-stdout-match -> AbbaEvalCompleted + Promote!
        run_dir = d / "abba_run"
        cfg = make_config()
        cfg["cases"] = [
            {"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}
        ]
        cfg.pop("goal_metric", None)
        cfg_path = d / "abba_cfg.json"
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        subprocess.run([binary, "init", "--run-dir", str(run_dir), "--config", str(cfg_path)], check=True, capture_output=True)
        cal_path = d / "abba_cal.json"
        cal_path.write_text(json.dumps({"primary_case": [35.0, 35.2, 34.8, 35.1, 34.9]}), encoding="utf-8")
        subprocess.run(
            [binary, "calibrate", "--run-dir", str(run_dir), "--snapshot", "base-0", "--samples", str(cal_path), "--bottlenecks", "latency_ms"],
            check=True,
            capture_output=True,
        )
        hyp_path = d / "abba_hyp.json"
        hyp_path.write_text(
            json.dumps(
                {
                    "hypothesis_id": "h-abba-native",
                    "track": "algo",
                    "title": "Native ABBA exec",
                    "mechanism": "Direct block recording",
                    "target_metric": "latency_ms",
                    "params": {"tile": ["Number", 32.0]},
                    "target_files": ["src/core.mbt"],
                    "patch_content": "native_abba=1",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.10,
                        "falsify_if": "gain < 10%",
                        "guard_invariants": ["stdout_checksum"],
                    },
                }
            ),
            encoding="utf-8",
        )
        subprocess.run([binary, "propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_path)], check=True, capture_output=True)
        out_ok = json.loads(
            subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    "python3 -c 'import time; time.sleep(0.032); print(\"SUM=100\")'",
                    "--cmd-b",
                    "python3 -c 'import time; time.sleep(0.005); print(\"SUM=100\")'",
                    "--blocks",
                    "6",
                    "--warmup",
                    "1",
                    "--order",
                    "abba",
                    "--check-stdout-match",
                    "--run-dir",
                    str(run_dir),
                ],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert out_ok["accuracy_status"] == "Passed"
        assert out_ok["stdout_matched"] is True
        assert out_ok["final_decision"] == "Promote"
        assert out_ok["run_dir_sync"]["final_decision"] == "Promote"
        assert out_ok["run_dir_sync"]["status"]["promotions_count"] == 1
        assert "AbbaEvalCompleted" in (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")

        # 5. Paired binary CLI: complete 30/30 dataset -> Promote
        base_j = d / "base.jsonl"
        cand_j = d / "cand.jsonl"
        base_j.write_text(
            "\n".join(json.dumps({"id": f"q{i}", "pass": i < 12}) for i in range(30)) + "\n",
            encoding="utf-8",
        )
        cand_j.write_text(
            "\n".join(json.dumps({"id": f"q{i}", "pass": i < 24}) for i in range(30)) + "\n",
            encoding="utf-8",
        )
        pb_out = json.loads(
            subprocess.run(
                [binary, "paired-binary", "--base", str(base_j), "--cand", str(cand_j)],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert pb_out["verdict"] == "Promote"
        assert pb_out["counts"]["cand_only_pass"] == 12
        assert abs(pb_out["coverage"] - 1.0) < 1e-9

        # 6. P0-4: 100-item baseline vs 10-item cherry-picked candidate -> IncompleteDataset!
        base_100 = d / "base100.jsonl"
        cand_10 = d / "cand10.jsonl"
        base_100.write_text(
            "\n".join(json.dumps({"id": f"q{i}", "pass": i >= 10}) for i in range(100)) + "\n",
            encoding="utf-8",
        )
        cand_10.write_text(
            "\n".join(json.dumps({"id": f"q{i}", "pass": True}) for i in range(10)) + "\n",
            encoding="utf-8",
        )
        pb_inc = json.loads(
            subprocess.run(
                [binary, "paired-binary", "--base", str(base_100), "--cand", str(cand_10)],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert pb_inc["verdict"] == "IncompleteDataset"
        assert pb_inc["matched_items"] == 10
        assert pb_inc["union_items"] == 100
        assert abs(pb_inc["coverage"] - 0.1) < 1e-9

        # 7. P0-4: Duplicate IDs in candidate JSONL -> rejected!
        dup_cand = d / "dup_cand.jsonl"
        dup_cand.write_text('{"id":"q0","pass":true}\n{"id":"q0","pass":true}\n', encoding="utf-8")
        dup_proc = subprocess.run(
            [binary, "paired-binary", "--base", str(base_100), "--cand", str(dup_cand)],
            capture_output=True,
            text=True,
        )
        assert dup_proc.returncode != 0


def run_p1_preflight_stale_failure_and_heartbeat_e2e(binary: str) -> None:
    """P1-1, P1-2, P1-3 E2E:
    1) Stale job_id on evalloop_record_eval_failure & CLI record-failure is rejected.
    2) exec-aba --run-dir with wrong job_id fails preflight WITHOUT running --cmd-a/--cmd-b.
    3) Short lease (250ms) stays alive past 400ms via evalloop_heartbeat & CLI heartbeat
       without modifying WAL, while JSON-RPC ping stays strictly read-only."""
    cfg = make_config()
    cfg["cases"] = [
        {"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}
    ]
    cfg.pop("goal_metric", None)
    with tempfile.TemporaryDirectory(prefix="evalloop_p1_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "run"
        sentinel = d / "should_never_exist.txt"

        mcp_a = McpClient(binary, ["--run-dir", str(run_dir), "--lease-ttl-ms", "280"])
        mcp_b: McpClient | None = None
        try:
            mcp_a.send("initialize", {"clientInfo": {"name": "p1-a", "version": "0.4.0"}})
            call_tool(mcp_a, "evalloop_init_session", {"config": cfg})
            call_tool(
                mcp_a,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {"primary_case": [100.0, 100.1, 99.9, 100.0, 100.0]},
                    "bottlenecks": ["latency_ms"],
                },
            )
            call_tool(
                mcp_a,
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": {
                        "hypothesis_id": "h-p1-1",
                        "track": "algo",
                        "title": "Long running job",
                        "mechanism": "Tests heartbeat and preflight",
                        "target_metric": "latency_ms",
                        "params": {"tile": ["Number", 32.0]},
                        "target_files": ["src/core.mbt"],
                        "patch_content": "const TILE = 32",
                        "falsification": {
                            "expected_direction": "LowerIsBetter",
                            "min_expected_rel_gain": 0.04,
                            "falsify_if": "gain < 4%",
                            "guard_invariants": ["exact"],
                        },
                    }
                },
            )
            call_tool(mcp_a, "evalloop_start_eval", {"job_id": "active-long-1"})
            wal_before_hb = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
            lease_path = run_dir / ".evalloop.lease.json"
            lease_0 = json.loads(lease_path.read_text(encoding="utf-8"))

            # P1-1: Stale job_id on record_eval_failure (MCP & CLI) MUST be rejected!
            stale_mcp = mcp_a.send(
                "tools/call",
                {
                    "name": "evalloop_record_eval_failure",
                    "arguments": {
                        "job_id": "stale-old-job",
                        "stage": "compile",
                        "message": "late callback",
                    },
                },
            )
            assert stale_mcp["result"]["isError"] is True
            stale_cli = subprocess.run(
                [
                    binary,
                    "record-failure",
                    "--run-dir",
                    str(run_dir),
                    "--job-id",
                    "stale-old-job",
                    "--stage",
                    "compile",
                    "--message",
                    "late cli callback",
                ],
                capture_output=True,
                text=True,
            )
            assert stale_cli.returncode != 0

            # P1-2: exec-aba --run-dir with wrong --job-id MUST fail preflight with ZERO shell executions!
            pre_fail = subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    f"echo RAN > {sentinel}",
                    "--cmd-b",
                    f"echo RAN > {sentinel}",
                    "--blocks",
                    "4",
                    "--warmup",
                    "1",
                    "--order",
                    "abba",
                    "--run-dir",
                    str(run_dir),
                    "--job-id",
                    "wrong-job-id",
                ],
                capture_output=True,
                text=True,
            )
            assert pre_fail.returncode != 0, "Expected preflight failure on mismatched --job-id"
            assert not sentinel.exists(), "Preflight MUST NOT execute --cmd-a/--cmd-b!"

            # P1-3: Keep short 280ms lease alive past 420ms via explicit evalloop_heartbeat + CLI heartbeat!
            for _ in range(3):
                time.sleep(0.11)
                hb_res = call_tool(mcp_a, "evalloop_heartbeat", {"job_id": "active-long-1"})
                assert hb_res["renewed"] is True
            cli_hb = json.loads(
                subprocess.run(
                    [
                        binary,
                        "heartbeat",
                        "--run-dir",
                        str(run_dir),
                        "--job-id",
                        "active-long-1",
                        "--lease-ttl-ms",
                        "400",
                    ],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout
            )
            assert cli_hb["renewed"] is True
            lease_1 = json.loads(lease_path.read_text(encoding="utf-8"))
            assert lease_1["heartbeat_ms"] > lease_0["heartbeat_ms"]
            # WAL must remain byte-for-byte untouched by heartbeat renewals!
            assert (run_dir / "session.wal.jsonl").read_text(encoding="utf-8") == wal_before_hb

            # Verify JSON-RPC ping is strictly read-only and does NOT modify lease or WAL
            lease_raw_before_ping = lease_path.read_text(encoding="utf-8")
            ping_resp = mcp_a.send("ping")
            assert "result" in ping_resp
            assert lease_path.read_text(encoding="utf-8") == lease_raw_before_ping
            assert (run_dir / "session.wal.jsonl").read_text(encoding="utf-8") == wal_before_hb

            # Second MCP attaching now sees active lease -> observer mode (Evaluating, NOT Halted!)
            mcp_b = McpClient(binary, ["--run-dir", str(run_dir)])
            mcp_b.send("initialize", {"clientInfo": {"name": "p1-b", "version": "0.4.0"}})
            st_b = call_tool(mcp_b, "evalloop_get_status", {})
            assert st_b["status"]["phase"][0] == "Evaluating"
            assert st_b["status"]["phase"][1]["job_id"] == "active-long-1"
        finally:
            if mcp_b is not None:
                mcp_b.close()
            mcp_a.close()


def run_concurrency_reservation_and_confirmation_e2e(binary: str) -> None:
    """Adversarial v0.4.0 final concurrency & confirmation E2E:
    1) P0-1 Cross-candidate overlapping execution NEVER mistakenly promotes candidate B.
    2) P0-2 Two concurrent exec-aba processes on the same job_id: ONLY ONE executes commands.
    3) P0-3 & P1-1 Anonymous confirmation resubmit rejected (promotions_count==0),
       implicit exec-aba in AwaitingConfirmation rejected (0 commands), AND
       record_eval_failure / record-failure without job_id rejected."""
    cfg = make_config()
    cfg["cases"] = [
        {"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}
    ]
    cfg.pop("goal_metric", None)
    cfg["aba"]["min_rel_gain"] = 0.02

    def make_single_hyp(hid: str, tile: float, patch: str) -> dict[str, Any]:
        return {
            "hypothesis_id": hid,
            "track": "algo",
            "title": f"Candidate {hid}",
            "mechanism": "Concurrency CAS test",
            "target_metric": "latency_ms",
            "params": {"tile": ["Number", tile]},
            "target_files": ["src/core.mbt"],
            "patch_content": patch,
            "falsification": {
                "expected_direction": "LowerIsBetter",
                "min_expected_rel_gain": 0.02,
                "falsify_if": "gain < 2%",
                "guard_invariants": ["exact"],
            },
        }

    # --- Test 1: P0-1 Cross-candidate overlapping execution must NOT promote B ---
    with tempfile.TemporaryDirectory(prefix="evalloop_cas_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "run"
        cfg_path = d / "cfg.json"
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        samples_path = d / "samples.json"
        samples_path.write_text(
            json.dumps({"primary_case": [100.0, 100.1, 99.9, 100.0, 100.0]}),
            encoding="utf-8",
        )
        hyp_a = d / "hyp_a.json"
        hyp_a.write_text(json.dumps(make_single_hyp("h-cand-a", 16.0, "patch-A")), encoding="utf-8")
        hyp_b = d / "hyp_b.json"
        hyp_b.write_text(json.dumps(make_single_hyp("h-cand-b", 48.0, "patch-B")), encoding="utf-8")

        subprocess.run([binary, "init", "--run-dir", str(run_dir), "--config", str(cfg_path)], check=True, capture_output=True)
        subprocess.run(
            [binary, "calibrate", "--run-dir", str(run_dir), "--snapshot", "base-0", "--samples", str(samples_path), "--bottlenecks", "latency_ms"],
            check=True,
            capture_output=True,
        )
        subprocess.run([binary, "propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_a)], check=True, capture_output=True)

        started_flag = d / "runner_a_started.flag"
        # Slow exec-aba reserves PendingCandidate h-cand-a atomically as job-cand-a, then sleeps!
        proc_a = subprocess.Popen(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                f"touch {started_flag} && sleep 0.14 && echo OK",
                "--cmd-b",
                "sleep 0.01 && echo OK",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
                "--run-dir",
                str(run_dir),
                "--job-id",
                "job-cand-a",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        # Wait until runner A has reserved job-cand-a and entered command execution
        deadline = time.monotonic() + 8.0
        while not started_flag.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert started_flag.exists(), "Slow exec-aba A never started executing commands"

        # While A is mid-flight, external controller fails job-cand-a, cancels h-cand-a,
        # proposes h-cand-b, and starts job-cand-b!
        mcp_ctrl = McpClient(binary, ["--run-dir", str(run_dir)])
        try:
            mcp_ctrl.send("initialize", {"clientInfo": {"name": "cas-ctrl", "version": "0.4.0"}})
            call_tool(
                mcp_ctrl,
                "evalloop_record_eval_failure",
                {"job_id": "job-cand-a", "stage": "runtime", "message": "superseded"},
            )
            call_tool(mcp_ctrl, "evalloop_cancel_candidate", {"reason": "replaced by B"})
            call_tool(mcp_ctrl, "evalloop_propose_hypothesis", {"hypothesis": make_single_hyp("h-cand-b", 48.0, "patch-B")})
            call_tool(mcp_ctrl, "evalloop_start_eval", {"job_id": "job-cand-b"})
        finally:
            mcp_ctrl.close()

        out_a, err_a = proc_a.communicate(timeout=15)
        assert proc_a.returncode != 0, f"Stale exec-aba A MUST fail CAS settlement! stdout={out_a} stderr={err_a}"
        assert "settlement rejected" in (out_a + err_a)

        # Verify Candidate B was NOT promoted and remains active Evaluating(job-cand-b)!
        st_after = json.loads(
            subprocess.run([binary, "status", "--run-dir", str(run_dir)], check=True, capture_output=True, text=True).stdout
        )
        assert st_after["status"]["promotions_count"] == 0
        assert st_after["status"]["phase"][0] == "Evaluating"
        assert st_after["status"]["phase"][1]["job_id"] == "job-cand-b"
        assert st_after["status"]["phase"][1]["hypothesis_id"] == "h-cand-b"

    # --- Test 2: P0-2 Two concurrent exec-aba on SAME job_id -> ONLY ONE runs commands ---
    with tempfile.TemporaryDirectory(prefix="evalloop_dblrun_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "run"
        cfg_path = d / "cfg.json"
        cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
        samples_path = d / "samples.json"
        samples_path.write_text(
            json.dumps({"primary_case": [100.0, 100.1, 99.9, 100.0, 100.0]}),
            encoding="utf-8",
        )
        hyp_path = d / "hyp.json"
        hyp_path.write_text(json.dumps(make_single_hyp("h-dbl", 32.0, "patch-dbl")), encoding="utf-8")

        subprocess.run([binary, "init", "--run-dir", str(run_dir), "--config", str(cfg_path)], check=True, capture_output=True)
        subprocess.run(
            [binary, "calibrate", "--run-dir", str(run_dir), "--snapshot", "base-0", "--samples", str(samples_path), "--bottlenecks", "latency_ms"],
            check=True,
            capture_output=True,
        )
        subprocess.run([binary, "propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_path)], check=True, capture_output=True)
        subprocess.run([binary, "start-eval", "--run-dir", str(run_dir), "--job-id", "job-dbl-1"], check=True, capture_output=True)

        p1_flag = d / "p1_ran.flag"
        p2_flag = d / "p2_should_never_run.flag"
        proc_1 = subprocess.Popen(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                f"touch {p1_flag} && sleep 0.08 && echo OK",
                "--cmd-b",
                "sleep 0.01 && echo OK",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
                "--run-dir",
                str(run_dir),
                "--job-id",
                "job-dbl-1",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        deadline = time.monotonic() + 8.0
        while not p1_flag.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert p1_flag.exists(), "First exec-aba never started"

        # Second exec-aba targeting the SAME job-dbl-1 MUST fail immediately with 0 commands!
        proc_2 = subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                f"touch {p2_flag} && echo OK",
                "--cmd-b",
                f"touch {p2_flag} && echo OK",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
                "--run-dir",
                str(run_dir),
                "--job-id",
                "job-dbl-1",
            ],
            capture_output=True,
            text=True,
        )
        assert proc_2.returncode != 0, f"Concurrent second exec-aba MUST fail! stdout={proc_2.stdout} stderr={proc_2.stderr}"
        assert not p2_flag.exists(), "Second concurrent exec-aba MUST execute 0 commands!"

        out_1, err_1 = proc_1.communicate(timeout=15)
        assert proc_1.returncode == 0, f"First exec-aba should succeed cleanly: {err_1}"
        res_1 = json.loads(out_1)
        assert res_1["run_dir_sync"]["recorded"] is True
        assert res_1["run_dir_sync"]["job_id"] == "job-dbl-1"

    # --- Test 3: P0-3 Anonymous Confirmation Rejected & P1-1 Missing job_id Failure Rejected ---
    conf_cfg = json.loads(json.dumps(cfg))
    conf_cfg["require_confirmation_run"] = True
    with tempfile.TemporaryDirectory(prefix="evalloop_conf_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "run"
        sentinel = d / "conf_exec_should_not_run.flag"
        mcp = McpClient(binary, ["--run-dir", str(run_dir)])
        try:
            mcp.send("initialize", {"clientInfo": {"name": "conf-test", "version": "0.4.0"}})
            call_tool(mcp, "evalloop_init_session", {"config": conf_cfg})
            call_tool(
                mcp,
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "base-0",
                    "case_samples": {"primary_case": [100.0, 100.1, 99.9, 100.0, 100.0]},
                    "bottlenecks": ["latency_ms"],
                },
            )
            call_tool(
                mcp,
                "evalloop_propose_hypothesis",
                {"hypothesis": make_single_hyp("h-conf-1", 32.0, "patch-conf")},
            )
            call_tool(mcp, "evalloop_start_eval", {"job_id": "job-conf-fail-check"})

            # P1-1: Omitting job_id on evalloop_record_eval_failure (MCP) & CLI record-failure MUST fail!
            no_jid_mcp = mcp.send(
                "tools/call",
                {
                    "name": "evalloop_record_eval_failure",
                    "arguments": {"stage": "compile", "message": "anonymous failure"},
                },
            )
            assert no_jid_mcp["result"]["isError"] is True
            no_jid_cli = subprocess.run(
                [binary, "record-failure", "--run-dir", str(run_dir), "--stage", "compile", "--message", "anon"],
                capture_output=True,
                text=True,
            )
            assert no_jid_cli.returncode != 0

            # Pass 1 with matching job_id -> PendingConfirmation (AwaitingConfirmation)
            win_meas = [
                {
                    "case_id": "primary_case",
                    "weight": 1.0,
                    "role": "Primary",
                    "accuracy_passed": True,
                    "max_regression_ratio": 0.02,
                    "a1": [100.0, 100.2, 99.8, 100.1, 99.9, 100.0],
                    "b": [85.0, 85.2, 84.8, 85.1, 84.9, 85.0],
                    "a2": [100.1, 100.0, 99.9, 100.2, 99.8, 100.0],
                }
            ]
            ev1 = call_tool(
                mcp,
                "evalloop_evaluate_aba",
                {"job_id": "job-conf-fail-check", "measurements": win_meas},
            )
            assert ev1["final_decision"] == "PendingConfirmation"
            assert ev1["status"]["phase"][0] == "AwaitingConfirmation"
            assert ev1["status"]["promotions_count"] == 0

            # P0-3: Anonymous re-submission in AwaitingConfirmation MUST be rejected!
            anon_resub = mcp.send(
                "tools/call",
                {
                    "name": "evalloop_evaluate_aba",
                    "arguments": {"measurements": win_meas},
                },
            )
            assert anon_resub["result"]["isError"] is True

            # Implicit exec-aba in AwaitingConfirmation MUST also fail with 0 commands executed!
            conf_exec = subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    f"touch {sentinel} && echo OK",
                    "--cmd-b",
                    f"touch {sentinel} && echo OK",
                    "--blocks",
                    "4",
                    "--warmup",
                    "0",
                    "--order",
                    "abba",
                    "--check-stdout-match",
                    "--run-dir",
                    str(run_dir),
                ],
                capture_output=True,
                text=True,
            )
            assert conf_exec.returncode != 0
            assert not sentinel.exists(), "exec-aba MUST NOT run commands in AwaitingConfirmation!"

            st_mid = call_tool(mcp, "evalloop_get_status", {})
            assert st_mid["status"]["promotions_count"] == 0
            assert st_mid["status"]["phase"][0] == "AwaitingConfirmation"

            # Explicit start_eval -> fresh confirmation job_id -> Promote!
            st_c2 = call_tool(mcp, "evalloop_start_eval", {"job_id": "job-conf-2"})
            assert st_c2["job_id"] == "job-conf-2"
            ev2 = call_tool(
                mcp,
                "evalloop_evaluate_aba",
                {"job_id": "job-conf-2", "measurements": win_meas},
            )
            assert ev2["final_decision"] == "Promote"
            assert ev2["status"]["promotions_count"] == 1
        finally:
            mcp.close()


def run_v041_raw_stdout_and_plan_e2e(binary: str) -> None:
    """Verify v0.4.1 P0-1 raw-byte stdout verification (leading space, trailing tab,
    CRLF vs LF, binary bytes, opt-in --stdout-ignore-whitespace) and P1-2 `evalloop plan`."""
    # 1. Trailing tab mismatch ("id\t" vs "id") MUST fail default --check-stdout-match!
    out_tab = json.loads(
        subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                "python3 -c 'import sys, time; time.sleep(0.015); sys.stdout.write(\"id\\t\")'",
                "--cmd-b",
                "python3 -c 'import sys, time; time.sleep(0.002); sys.stdout.write(\"id\")'",
                "--blocks",
                "6",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert out_tab["stdout_compare_mode"] == "raw_bytes"
    assert out_tab["stdout_matched"] is False
    assert out_tab["accuracy_status"] == "Failed"
    assert isinstance(out_tab["final_decision"], list) and out_tab["final_decision"][0] == "Revert"

    # 2. Leading space mismatch (" A" vs "A") MUST fail default --check-stdout-match!
    out_sp = json.loads(
        subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                "python3 -c 'import sys; sys.stdout.write(\" A\")'",
                "--cmd-b",
                "python3 -c 'import sys; sys.stdout.write(\"A\")'",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert out_sp["stdout_matched"] is False
    assert out_sp["accuracy_status"] == "Failed"

    # 3. CRLF vs LF mismatch MUST fail default --check-stdout-match!
    out_crlf = json.loads(
        subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                "python3 -c 'import sys; sys.stdout.buffer.write(b\"a\\r\\n\")'",
                "--cmd-b",
                "python3 -c 'import sys; sys.stdout.buffer.write(b\"a\\n\")'",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert out_crlf["stdout_matched"] is False
    assert out_crlf["accuracy_status"] == "Failed"

    # 4. Raw non-UTF-8 binary mismatch MUST fail default --check-stdout-match!
    out_bin = json.loads(
        subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                "python3 -c 'import sys; sys.stdout.buffer.write(b\"\\x00\\xff\\x01\")'",
                "--cmd-b",
                "python3 -c 'import sys; sys.stdout.buffer.write(b\"\\x00\\xff\\x02\")'",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert out_bin["stdout_matched"] is False
    assert out_bin["accuracy_status"] == "Failed"

    # 5. Explicit opt-in --stdout-ignore-whitespace allows "id\t" vs "id"
    out_ws = json.loads(
        subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                "python3 -c 'import sys; sys.stdout.write(\"id\\t\")'",
                "--cmd-b",
                "python3 -c 'import sys; sys.stdout.write(\"id\")'",
                "--blocks",
                "4",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--check-stdout-match",
                "--stdout-ignore-whitespace",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert out_ws["stdout_compare_mode"] == "ignore_whitespace"
    assert out_ws["stdout_matched"] is True
    assert out_ws["accuracy_status"] == "Passed"

    # 6. CLI `evalloop plan` standalone + --warmup-drop + --run-dir phase & conflict preflight checks
    plan_cli = json.loads(
        subprocess.run(
            [
                binary,
                "plan",
                "--protocol",
                "abba",
                "--blocks",
                "6",
                "--alpha",
                "0.007392",
                "--warmup",
                "1",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert plan_cli["significance_reachable"] is False
    assert plan_cli["min_reachable_units"] == 9
    assert plan_cli["recommended_units"] == 10

    # ABBA plan with --require-significance false MUST be rejected!
    bad_abba_nosig = subprocess.run(
        [
            binary,
            "plan",
            "--protocol",
            "abba",
            "--blocks",
            "4",
            "--require-significance",
            "false",
        ],
        capture_output=True,
        text=True,
    )
    assert bad_abba_nosig.returncode != 0

    # P1-1: standalone ABA plan with warmup_drop=2 -> effective=2, est_runs=3*4+2*1=14!
    plan_aba = json.loads(
        subprocess.run(
            [
                binary,
                "plan",
                "--protocol",
                "aba",
                "--samples",
                "4",
                "--warmup",
                "1",
                "--warmup-drop",
                "2",
                "--alpha",
                "0.01155",
            ],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    assert plan_aba["effective_units"] == 2
    assert plan_aba["estimated_command_runs"] == 14
    assert plan_aba["significance_reachable"] is False
    assert plan_aba["min_reachable_units"] == 6

    # P1-4 & P1-5: Contradictory --blocks < --min-blocks AND conflicting --min-abs-gain with --run-dir
    # MUST fail preflight with ZERO shell commands executed and ZERO budget charged!
    with tempfile.TemporaryDirectory(prefix="evalloop_v041_preflight_") as tmp:
        d = Path(tmp)
        sentinel = d / "should_not_run.flag"
        bad_blk = subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                f"touch {sentinel} && echo A",
                "--cmd-b",
                f"touch {sentinel} && echo A",
                "--blocks",
                "4",
                "--min-blocks",
                "5",
                "--warmup",
                "0",
                "--order",
                "abba",
            ],
            capture_output=True,
            text=True,
        )
        assert bad_blk.returncode != 0
        assert not sentinel.exists(), "--blocks < --min-blocks MUST execute 0 commands!"

        run_dir = d / "conflict_run"
        cfg = make_config()
        cfg["cases"] = [
            {"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}
        ]
        cfg["max_evals"] = 2
        cfg.pop("goal_metric", None)
        cfg_p = d / "cfg.json"
        cfg_p.write_text(json.dumps(cfg), encoding="utf-8")
        subprocess.run([binary, "init", "--run-dir", str(run_dir), "--config", str(cfg_p)], check=True, capture_output=True)
        cal_p = d / "cal.json"
        cal_p.write_text(json.dumps({"primary_case": [100.0, 100.1, 99.9, 100.0, 100.0]}), encoding="utf-8")
        subprocess.run(
            [binary, "calibrate", "--run-dir", str(run_dir), "--snapshot", "base-0", "--samples", str(cal_p), "--bottlenecks", "latency_ms"],
            check=True,
            capture_output=True,
        )
        # Ready phase: planner MUST report can_start_new_job=False, ready_to_run=False
        p_ready = json.loads(
            subprocess.run(
                [binary, "plan", "--run-dir", str(run_dir), "--protocol", "abba", "--blocks", "10", "--check-stdout-match"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert p_ready["statistically_feasible"] is True
        assert p_ready["can_start_new_job"] is False
        assert p_ready["ready_to_run"] is False

        hyp_p = d / "hyp.json"
        hyp_p.write_text(
            json.dumps(
                {
                    "hypothesis_id": "h-conf-cli",
                    "track": "algo",
                    "title": "CLI conflict check",
                    "mechanism": "Test",
                    "target_metric": "latency_ms",
                    "params": {"tile": ["Number", 32.0]},
                    "target_files": ["src/core.mbt"],
                    "patch_content": "const T = 32",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.02,
                        "falsify_if": "gain < 2%",
                        "guard_invariants": ["exact"],
                    },
                }
            ),
            encoding="utf-8",
        )
        subprocess.run([binary, "propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp_p)], check=True, capture_output=True)
        # Conflicting --min-abs-gain 1000000 vs frozen 0.0 MUST fail preflight with 0 commands!
        conflict = subprocess.run(
            [
                binary,
                "exec-aba",
                "--cmd-a",
                f"touch {sentinel} && echo OK",
                "--cmd-b",
                f"touch {sentinel} && echo OK",
                "--blocks",
                "6",
                "--warmup",
                "0",
                "--order",
                "abba",
                "--min-abs-gain",
                "1000000",
                "--check-stdout-match",
                "--run-dir",
                str(run_dir),
            ],
            capture_output=True,
            text=True,
        )
        assert conflict.returncode != 0
        assert "conflicts with frozen session config" in (conflict.stderr + conflict.stdout)
        assert not sentinel.exists(), "Conflicting --min-abs-gain MUST execute 0 commands!"

        # Reserve the LAST evaluation slot -> evals_remaining == 0, yet planner reports can_settle_active_job=True!
        subprocess.run([binary, "start-eval", "--run-dir", str(run_dir), "--job-id", "last-slot-job"], check=True, capture_output=True)
        p_active = json.loads(
            subprocess.run(
                [binary, "plan", "--run-dir", str(run_dir), "--protocol", "abba", "--blocks", "10", "--check-stdout-match"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert p_active["evals_remaining"] == 0
        assert p_active["can_settle_active_job"] is True
        assert p_active["budget_available"] is True
        assert p_active["ready_to_run"] is True

        # Frozen min_samples_per_window=7 alignment between `plan` and `exec-aba --order aba`
        frz_dir = d / "frozen_min7_run"
        frz_cfg = make_config()
        frz_cfg["cases"] = [
            {"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}
        ]
        frz_cfg["aba"]["min_samples_per_window"] = 7
        frz_cfg.pop("goal_metric", None)
        frz_cfg_p = d / "frz_cfg.json"
        frz_cfg_p.write_text(json.dumps(frz_cfg), encoding="utf-8")
        subprocess.run([binary, "init", "--run-dir", str(frz_dir), "--config", str(frz_cfg_p)], check=True, capture_output=True)
        frz_cal_p = d / "frz_cal.json"
        frz_cal_p.write_text(json.dumps({"primary_case": [100.0] * 7}), encoding="utf-8")
        subprocess.run(
            [binary, "calibrate", "--run-dir", str(frz_dir), "--snapshot", "base-0", "--samples", str(frz_cal_p), "--bottlenecks", "latency_ms"],
            check=True,
            capture_output=True,
        )
        subprocess.run([binary, "propose", "--run-dir", str(frz_dir), "--hypothesis", str(hyp_p)], check=True, capture_output=True)
        # Explicit relaxation (--samples 6 --min-samples 3) MUST be rejected by BOTH plan and exec-aba!
        p_frz_bad = json.loads(
            subprocess.run(
                [binary, "plan", "--run-dir", str(frz_dir), "--protocol", "aba", "--samples", "6", "--min-samples", "3"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert p_frz_bad["stat_plan"]["min_required_units"] == 7
        assert p_frz_bad["ready_to_run"] is False
        # Default omitted --blocks on BOTH plan and exec-aba resolves identically to 7!
        p_frz_def = json.loads(
            subprocess.run(
                [binary, "plan", "--run-dir", str(frz_dir), "--protocol", "aba"],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert p_frz_def["stat_plan"]["planned_units"] == 7
        assert p_frz_def["ready_to_run"] is True
        exec_frz_def = json.loads(
            subprocess.run(
                [
                    binary,
                    "exec-aba",
                    "--cmd-a",
                    "python3 -c 'import sys; sys.stdout.write(\"OK\")'",
                    "--cmd-b",
                    "python3 -c 'import sys; sys.stdout.write(\"OK\")'",
                    "--order",
                    "aba",
                    "--warmup",
                    "0",
                    "--check-stdout-match",
                    "--run-dir",
                    str(frz_dir),
                ],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
        )
        assert len(exec_frz_def["a1_ms"]) == 7 and len(exec_frz_def["b_ms"]) == 7 and len(exec_frz_def["a2_ms"]) == 7


def run_v050_governance_e2e(binary: str) -> None:
    """Verify v0.5.0 CLI & MCP: GeometricMean scoring, min_guard_weight_fraction,
    EnvironmentFingerprint binding/drift halt, MechanismContract verification,
    and leak-free Holdout Gate (zero leakage in WAL/stdout + --private-out)."""
    env_a = {
        "hardware": "e2e-hw-v1",
        "toolchain": "moonc-1.0",
        "os_kernel": "darwin",
        "extra": {"cpu": "arm64"},
    }
    env_b = {
        "hardware": "e2e-hw-v2",
        "toolchain": "moonc-1.0",
        "os_kernel": "darwin",
        "extra": {"cpu": "arm64"},
    }
    cfg = make_config()
    cfg["session_id"] = "e2e-v050-gov"
    cfg["scoring_mode"] = "GeometricMean"
    cfg["min_guard_weight_fraction"] = 0.25
    cfg["enforce_environment_match"] = True
    cfg["holdout"] = {
        "enabled": True,
        "min_cases": 2,
        "max_case_regression_ratio": 0.02,
        "max_aggregate_regression_ratio": 0.01,
        "max_tail_regression_ratio": 0.08,
        "scoring_mode": "GeometricMean",
        "max_retests": 1,
    }
    cfg.pop("goal_metric", None)
    with tempfile.TemporaryDirectory(prefix="evalloop_v050_e2e_") as tmp:
        d = Path(tmp)
        run_dir = d / "gov_run"
        cfg_p = d / "cfg.json"
        cfg_p.write_text(json.dumps(cfg), encoding="utf-8")
        env_a_p = d / "env_a.json"
        env_a_p.write_text(json.dumps(env_a), encoding="utf-8")
        env_b_p = d / "env_b.json"
        env_b_p.write_text(json.dumps(env_b), encoding="utf-8")

        def run_ev(*args: str) -> subprocess.CompletedProcess[str]:
            return subprocess.run([binary, *args], capture_output=True, text=True)

        assert run_ev("init", "--run-dir", str(run_dir), "--config", str(cfg_p)).returncode == 0
        cal_p = d / "cal.json"
        cal_p.write_text(
            json.dumps(
                {
                    "primary_case": [100.0, 100.1, 99.9, 100.0, 100.0],
                    "guard_case": [50.0, 50.0, 50.0, 50.0, 50.0],
                }
            ),
            encoding="utf-8",
        )
        assert (
            run_ev(
                "calibrate",
                "--run-dir",
                str(run_dir),
                "--snapshot",
                "base-0",
                "--samples",
                str(cal_p),
                "--bottlenecks",
                "latency_ms",
                "--env-file",
                str(env_a_p),
            ).returncode
            == 0
        )

        # Hypothesis 1: mechanism fails (leak onto guard_case) -> Revert (mechanism_mismatch)
        hyp1_p = d / "hyp1.json"
        hyp1_p.write_text(
            json.dumps(
                {
                    "hypothesis_id": "h-mech-fail",
                    "track": "algo",
                    "title": "Claimed primary-only path",
                    "mechanism": "Triggers fast_path on primary_case only",
                    "target_metric": "latency_ms",
                    "params": {"tile": ["Number", 16.0]},
                    "target_files": ["src/core.mbt"],
                    "patch_content": "tile=16",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.03,
                        "falsify_if": "gain < 3%",
                        "guard_invariants": ["exact"],
                    },
                    "expected_mechanism": {
                        "mechanism_tag": "fast_path",
                        "hit_cases": ["primary_case"],
                        "forbid_cases": ["guard_case"],
                    },
                }
            ),
            encoding="utf-8",
        )
        assert run_ev("propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp1_p)).returncode == 0
        dev_meas_p = d / "dev_meas.json"
        dev_meas_p.write_text(
            json.dumps(
                [
                    {
                        "case_id": "primary_case",
                        "weight": 7.0,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "accuracy_status": "Passed",
                        "max_regression_ratio": 0.02,
                        "a1": [100.0, 100.1, 99.9, 100.0, 100.0],
                        "b": [85.0, 85.1, 84.9, 85.0, 85.0],
                        "a2": [100.0, 100.1, 99.9, 100.0, 100.0],
                    },
                    {
                        "case_id": "guard_case",
                        "weight": 3.0,
                        "role": "Guard",
                        "accuracy_passed": True,
                        "accuracy_status": "Passed",
                        "max_regression_ratio": 0.02,
                        "a1": [50.0, 50.0, 50.0, 50.0, 50.0],
                        "b": [50.0, 50.0, 50.0, 50.0, 50.0],
                        "a2": [50.0, 50.0, 50.0, 50.0, 50.0],
                    },
                ]
            ),
            encoding="utf-8",
        )
        bad_mech_p = d / "mech_bad.json"
        bad_mech_p.write_text(
            json.dumps({"primary_case": ["fast_path"], "guard_case": ["fast_path"]}),
            encoding="utf-8",
        )
        r1 = run_ev(
            "evaluate",
            "--run-dir",
            str(run_dir),
            "--measurements",
            str(dev_meas_p),
            "--env-file",
            str(env_a_p),
            "--mechanisms",
            str(bad_mech_p),
        )
        assert r1.returncode == 0, r1.stderr
        r1_j = json.loads(r1.stdout)
        assert r1_j["statistical_verdict"] == "Promote"
        assert r1_j["final_decision"][0] == "Revert"
        assert "mechanism_mismatch" in (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")

        # Hypothesis 2: mechanism matches -> PendingHoldout -> Holdout Pass with ZERO leakage + --private-out
        hyp2_p = d / "hyp2.json"
        hyp2_data = json.loads(hyp1_p.read_text(encoding="utf-8"))
        hyp2_data["hypothesis_id"] = "h-mech-ok"
        hyp2_data["params"] = {"tile": ["Number", 32.0]}
        hyp2_data["patch_content"] = "tile=32"
        hyp2_p.write_text(json.dumps(hyp2_data), encoding="utf-8")
        assert run_ev("propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp2_p)).returncode == 0
        ok_mech_p = d / "mech_ok.json"
        ok_mech_p.write_text(
            json.dumps({"primary_case": ["fast_path"], "guard_case": []}),
            encoding="utf-8",
        )
        r2 = run_ev(
            "evaluate",
            "--run-dir",
            str(run_dir),
            "--measurements",
            str(dev_meas_p),
            "--env-file",
            str(env_a_p),
            "--mechanisms",
            str(ok_mech_p),
        )
        assert r2.returncode == 0, r2.stderr
        assert json.loads(r2.stdout)["final_decision"] == "PendingHoldout"

        secret_p = d / "secret_holdout.json"
        secret_p.write_text(
            json.dumps(
                [
                    {
                        "case_id": "SECRET_HOLDOUT_CASE_01",
                        "weight": 1.0,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "accuracy_status": "Passed",
                        "max_regression_ratio": 0.02,
                        "a1": [77.7, 77.8, 77.6, 77.7, 77.7],
                        "b": [70.0, 70.1, 69.9, 70.0, 70.0],
                        "a2": [77.7, 77.8, 77.6, 77.7, 77.7],
                    },
                    {
                        "case_id": "SECRET_HOLDOUT_CASE_02",
                        "weight": 1.0,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "accuracy_status": "Passed",
                        "max_regression_ratio": 0.02,
                        "a1": [66.6, 66.7, 66.5, 66.6, 66.6],
                        "b": [60.0, 60.1, 59.9, 60.0, 60.0],
                        "a2": [66.6, 66.7, 66.5, 66.6, 66.6],
                    },
                ]
            ),
            encoding="utf-8",
        )
        priv_out = d / "private_audit.json"
        rh = run_ev(
            "holdout",
            "--run-dir",
            str(run_dir),
            "--job-id",
            "ho-cli-1",
            "--measurements",
            str(secret_p),
            "--env-file",
            str(env_a_p),
            "--private-out",
            str(priv_out),
        )
        assert rh.returncode == 0, rh.stderr
        rh_j = json.loads(rh.stdout)
        assert rh_j["holdout"]["verdict"] == "Pass"
        assert rh_j["final_decision"] == "Promote"
        assert rh_j["status"]["promotions_count"] == 1
        assert "SECRET_HOLDOUT_CASE_01" not in rh.stdout
        assert "77.7" not in rh.stdout
        wal_txt = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
        assert "SECRET_HOLDOUT_CASE_01" not in wal_txt
        assert "77.7" not in wal_txt
        assert priv_out.exists() and "SECRET_HOLDOUT_CASE_01" in priv_out.read_text(encoding="utf-8")

        # Hypothesis 3: mismatched environment halts session with EnvironmentDrift
        hyp3_p = d / "hyp3.json"
        hyp3_data = json.loads(hyp1_p.read_text(encoding="utf-8"))
        hyp3_data["hypothesis_id"] = "h-env-drift"
        hyp3_data["params"] = {"tile": ["Number", 48.0]}
        hyp3_data["patch_content"] = "tile=48"
        hyp3_p.write_text(json.dumps(hyp3_data), encoding="utf-8")
        assert run_ev("propose", "--run-dir", str(run_dir), "--hypothesis", str(hyp3_p)).returncode == 0
        r3 = run_ev(
            "evaluate",
            "--run-dir",
            str(run_dir),
            "--measurements",
            str(dev_meas_p),
            "--env-file",
            str(env_b_p),
        )
        assert r3.returncode == 0, r3.stderr
        r3_j = json.loads(r3.stdout)
        assert r3_j["final_decision"][0] == "EnvironmentDrift"
        assert r3_j["status"]["halt_kind"] == "EnvironmentDrift"
        assert [t["name"] for t in r3_j["status"]["tracks"] if t["locked"]] == []

    # --- v0.5.1 E2E: missing forbid_cases key fails closed, reordered extra env matches,
    #     zero-regression sigma=1% Holdout passes, and exec-aba --env-file preflight ---
    with tempfile.TemporaryDirectory(prefix="evalloop_v051_e2e_") as tmp2:
        d2 = Path(tmp2)
        run2 = d2 / "v051_run"
        cfg2 = json.loads(json.dumps(cfg))
        cfg2["session_id"] = "e2e-v051-failclosed"
        cfg2["aba"]["alpha"] = 0.05
        cfg2_p = d2 / "cfg2.json"
        cfg2_p.write_text(json.dumps(cfg2), encoding="utf-8")
        env_ord1 = {
            "hardware": "hw-canon",
            "toolchain": "tc-canon",
            "os_kernel": "darwin",
            "extra": {"alpha": "1", "zeta": "9"},
        }
        env_ord2 = {
            "hardware": "hw-canon",
            "toolchain": "tc-canon",
            "os_kernel": "darwin",
            "extra": {"zeta": "9", "alpha": "1"},
        }
        e1_p = d2 / "env1.json"
        e2_p = d2 / "env2.json"
        e1_p.write_text(json.dumps(env_ord1), encoding="utf-8")
        e2_p.write_text(json.dumps(env_ord2), encoding="utf-8")
        cal2_p = d2 / "cal2.json"
        cal2_p.write_text(json.dumps({"primary_case": [100.0] * 5, "guard_case": [50.0] * 5}), encoding="utf-8")

        def ev2(*args: str) -> subprocess.CompletedProcess[str]:
            return subprocess.run([binary, *args], capture_output=True, text=True)

        assert ev2("init", "--run-dir", str(run2), "--config", str(cfg2_p)).returncode == 0
        assert ev2("calibrate", "--run-dir", str(run2), "--snapshot", "b0", "--samples", str(cal2_p), "--env-file", str(e1_p)).returncode == 0
        hyp_fc = {
            "hypothesis_id": "h-fc",
            "track": "algo",
            "title": "Fail-closed check",
            "mechanism": "Primary only",
            "target_metric": "latency_ms",
            "params": {"tile": ["Number", 16.0]},
            "target_files": ["src/core.mbt"],
            "patch_content": "tile=fc",
            "falsification": {
                "expected_direction": "LowerIsBetter",
                "min_expected_rel_gain": 0.03,
                "falsify_if": "gain < 3%",
                "guard_invariants": ["exact"],
            },
            "expected_mechanism": {
                "mechanism_tag": "fast_path",
                "hit_cases": ["primary_case"],
                "forbid_cases": ["guard_case"],
            },
        }
        hfc_p = d2 / "hfc.json"
        hfc_p.write_text(json.dumps(hyp_fc), encoding="utf-8")
        assert ev2("propose", "--run-dir", str(run2), "--hypothesis", str(hfc_p)).returncode == 0
        dm_p = d2 / "dm.json"
        dm_p.write_text(
            json.dumps([
                {"case_id": "primary_case", "weight": 7.0, "role": "Primary", "accuracy_passed": True, "accuracy_status": "Passed", "max_regression_ratio": 0.02, "a1": [100.0]*5, "b": [85.0]*5, "a2": [100.0]*5},
                {"case_id": "guard_case", "weight": 3.0, "role": "Guard", "accuracy_passed": True, "accuracy_status": "Passed", "max_regression_ratio": 0.02, "a1": [50.0]*5, "b": [50.0]*5, "a2": [50.0]*5},
            ]),
            encoding="utf-8",
        )
        # Missing forbid_cases key `guard_case` MUST fail closed (Revert + missing_telemetry)!
        miss_mech_p = d2 / "miss_mech.json"
        miss_mech_p.write_text(json.dumps({"primary_case": ["fast_path"]}), encoding="utf-8")
        rmiss = ev2("evaluate", "--run-dir", str(run2), "--measurements", str(dm_p), "--env-file", str(e2_p), "--mechanisms", str(miss_mech_p))
        assert rmiss.returncode == 0, rmiss.stderr
        rmiss_j = json.loads(rmiss.stdout)
        assert rmiss_j["statistical_verdict"] == "Promote"
        assert rmiss_j["contract_outcome"][0] == "Falsified"
        assert rmiss_j["final_decision"][0] == "Revert"
        assert "missing_telemetry" in (run2 / "session.wal.jsonl").read_text(encoding="utf-8")

        # Zero-regression sigma=1% n=21 Holdout passes cleanly with explicit reordered env!
        hfc2 = json.loads(json.dumps(hyp_fc))
        hfc2["hypothesis_id"] = "h-fc-ok"
        hfc2["params"] = {"tile": ["Number", 32.0]}
        hfc2["patch_content"] = "tile=fc-ok"
        hfc2_p = d2 / "hfc2.json"
        hfc2_p.write_text(json.dumps(hfc2), encoding="utf-8")
        assert ev2("propose", "--run-dir", str(run2), "--hypothesis", str(hfc2_p)).returncode == 0
        ok_m_p = d2 / "okm.json"
        ok_m_p.write_text(json.dumps({"primary_case": ["fast_path"], "guard_case": []}), encoding="utf-8")
        rok = ev2("evaluate", "--run-dir", str(run2), "--measurements", str(dm_p), "--env-file", str(e2_p), "--mechanisms", str(ok_m_p))
        assert rok.returncode == 0 and json.loads(rok.stdout)["final_decision"] == "PendingHoldout"
        offs = [0.5,-1.1,0.9,-0.4,1.4,-0.9,0.2,-1.8,0.7,-0.2,1.8,-0.7,0.1,-1.4,1.1,-0.5,0.3,-0.3,0.4,-0.1,0.0]
        zseq = lambda m: [m * (1.0 + o * 0.01) for o in offs]
        ho_z_p = d2 / "ho_z.json"
        ho_z_p.write_text(json.dumps([
            {"case_id": "Z_PRIV_1", "weight": 1.0, "role": "Primary", "accuracy_passed": True, "accuracy_status": "Passed", "max_regression_ratio": 0.02, "a1": zseq(100.0), "b": zseq(100.0), "a2": zseq(100.0)},
            {"case_id": "Z_PRIV_2", "weight": 1.0, "role": "Primary", "accuracy_passed": True, "accuracy_status": "Passed", "max_regression_ratio": 0.02, "a1": zseq(50.0), "b": zseq(50.0), "a2": zseq(50.0)},
        ]), encoding="utf-8")
        rho = ev2("holdout", "--run-dir", str(run2), "--job-id", "ho-z-1", "--measurements", str(ho_z_p), "--env-file", str(e2_p))
        assert rho.returncode == 0, rho.stderr
        assert json.loads(rho.stdout)["holdout"]["verdict"] == "Pass"
        assert "Z_PRIV_1" not in rho.stdout

        # Single-case exec-aba --run-dir env-file preflight (missing & mismatched execute 0 commands)
        run3 = d2 / "exec_env_run"
        cfg3 = make_config()
        cfg3["session_id"] = "e2e-v051-exec-env"
        cfg3["cases"] = [{"case_id": "primary_case", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}]
        cfg3["enforce_environment_match"] = True
        cfg3.pop("goal_metric", None)
        cfg3_p = d2 / "cfg3.json"
        cfg3_p.write_text(json.dumps(cfg3), encoding="utf-8")
        cal3_p = d2 / "cal3.json"
        cal3_p.write_text(json.dumps({"primary_case": [20.0] * 5}), encoding="utf-8")
        assert ev2("init", "--run-dir", str(run3), "--config", str(cfg3_p)).returncode == 0
        assert ev2("calibrate", "--run-dir", str(run3), "--snapshot", "b0", "--samples", str(cal3_p), "--env-file", str(e1_p)).returncode == 0
        hyp3 = json.loads(json.dumps(hyp_fc))
        hyp3.pop("expected_mechanism")
        hyp3["hypothesis_id"] = "h-exec-env"
        hyp3["patch_content"] = "exec-env"
        h3_p = d2 / "h3.json"
        h3_p.write_text(json.dumps(hyp3), encoding="utf-8")
        assert ev2("propose", "--run-dir", str(run3), "--hypothesis", str(h3_p)).returncode == 0
        sentinel = d2 / "should_not_exist_env.flag"
        # Omitted --env-file -> preflight error, 0 commands executed
        p_miss = ev2("exec-aba", "--cmd-a", f"touch {sentinel} && echo OK", "--cmd-b", f"touch {sentinel} && echo OK", "--blocks", "4", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--run-dir", str(run3))
        assert p_miss.returncode != 0 and "--env-file is required" in (p_miss.stderr + p_miss.stdout)
        assert not sentinel.exists()
        # Mismatched --env-file -> preflight error, 0 commands executed
        bad_e_p = d2 / "bad_env.json"
        bad_e_p.write_text(json.dumps({"hardware": "other-hw", "toolchain": "tc-canon", "os_kernel": "darwin", "extra": {}}), encoding="utf-8")
        p_bad = ev2("exec-aba", "--cmd-a", f"touch {sentinel} && echo OK", "--cmd-b", f"touch {sentinel} && echo OK", "--blocks", "4", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--run-dir", str(run3), "--env-file", str(bad_e_p))
        assert p_bad.returncode != 0 and "environment fingerprint mismatch" in (p_bad.stderr + p_bad.stdout)
        assert not sentinel.exists()
        # Matching reordered --env-file succeeds cleanly!
        p_ok = ev2("exec-aba", "--cmd-a", "python3 -c 'import sys; sys.stdout.write(\"OK\")'", "--cmd-b", "python3 -c 'import sys; sys.stdout.write(\"OK\")'", "--blocks", "4", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--run-dir", str(run3), "--env-file", str(e2_p))
        assert p_ok.returncode == 0, p_ok.stderr

        # --- v0.6.0 E2E: preset CLI, init --preset, sequential CLI/MCP, paired_binary_session & multi_objective MCP ---
        pr = ev2("preset", "multi-objective", "--session-id", "e2e-v060-preset")
        assert pr.returncode == 0 and json.loads(pr.stdout)["session_id"] == "e2e-v060-preset"
        run_mo = d2 / "mo_run"
        assert ev2("init", "--run-dir", str(run_mo), "--preset", "multi-objective", "--session-id", "e2e-v060-mo").returncode == 0
        seq_file = d2 / "seq_blocks.json"
        seq_file.write_text(json.dumps([
            {"block_id": i + 1, "order": "AB" if i % 2 == 0 else "BA", "baseline_value": 100.0, "candidate_value": 88.0}
            for i in range(10)
        ]), encoding="utf-8")
        r_seq = ev2("sequential", "--blocks", str(seq_file), "--min-rel-gain", "0.05")
        assert r_seq.returncode == 0 and json.loads(r_seq.stdout)["verdict"] == "EarlyStopPromote"
        # Multi-objective MCP round-trip
        mc_mo = McpClient(binary, ["--run-dir", str(run_mo)])
        mc_mo.send("initialize", {"clientInfo": {"name": "e2e-v060", "version": "0.9.2"}})
        mc_mo.notify("notifications/initialized")
        mk = lambda v, s: [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v]
        call_tool(mc_mo, "evalloop_calibrate_baseline", {
            "snapshot_id": "b0",
            "case_samples": {"accuracy": mk(0.80, 0.005), "p95_latency_ms": mk(100.0, 0.5), "cost_usd": mk(0.020, 0.0005)},
            "bottlenecks": ["accuracy"],
        })
        call_tool(mc_mo, "evalloop_propose_hypothesis", {
            "hypothesis": {
                "hypothesis_id": "h-mo-1", "track": "model", "title": "Better model",
                "mechanism": "Higher accuracy within latency and cost budgets", "target_metric": "accuracy",
                "params": {"variant": ["Text", "m2"]}, "target_files": ["config/agent.json"], "patch_content": "m2",
                "falsification": {"expected_direction": "HigherIsBetter", "min_expected_rel_gain": 0.02, "falsify_if": "gain < 2%", "guard_invariants": ["schema_ok"]},
            }
        })
        mo_res = call_tool(mc_mo, "evalloop_evaluate_multi_objective", {
            "job_id": "mo-e2e-1",
            "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "accuracy", "a1": mk(0.80, 0.005), "b": mk(0.88, 0.005), "a2": mk(0.80, 0.005)},
                {"metric_id": "p95_latency_ms", "a1": mk(100.0, 0.5), "b": mk(95.0, 0.5), "a2": mk(100.0, 0.5)},
                {"metric_id": "cost_usd", "a1": mk(0.020, 0.0005), "b": mk(0.021, 0.0005), "a2": mk(0.020, 0.0005)},
            ],
        })
        assert mo_res["final_decision"] == "Promote", mo_res
        mc_mo.close()
        # Paired binary session via init --preset llm-eval + MCP
        run_pb = d2 / "pb_run"
        assert ev2("init", "--run-dir", str(run_pb), "--preset", "llm-eval", "--session-id", "e2e-v060-pb").returncode == 0
        mc_pb = McpClient(binary, ["--run-dir", str(run_pb)])
        mc_pb.send("initialize", {"clientInfo": {"name": "e2e-v060-pb", "version": "0.9.2"}})
        mc_pb.notify("notifications/initialized")
        call_tool(mc_pb, "evalloop_calibrate_baseline", {
            "snapshot_id": "b0", "case_samples": {"eval_suite": [0.70, 0.70, 0.70]}, "bottlenecks": ["accuracy"],
        })
        call_tool(mc_pb, "evalloop_propose_hypothesis", {
            "hypothesis": {
                "hypothesis_id": "h-pb-1", "track": "prompt", "title": "Chain of thought",
                "mechanism": "Reduces arithmetic errors", "target_metric": "accuracy",
                "params": {"variant": ["Text", "cot"]}, "target_files": ["prompts/system.md"], "patch_content": "cot",
                "falsification": {"expected_direction": "HigherIsBetter", "min_expected_rel_gain": 0.02, "falsify_if": "no gain", "guard_invariants": ["schema_ok"]},
            }
        })
        pb_sess_res = call_tool(mc_pb, "evalloop_evaluate_paired_binary_session", {
            "job_id": "pb-e2e-1",
            "baseline_items": [{"id": f"q{i}", "passed": i < 50} for i in range(80)],
            "candidate_items": [{"id": f"q{i}", "passed": i < 65} for i in range(80)],
        })
        assert pb_sess_res["final_decision"] == "Promote", pb_sess_res
        mc_pb.close()

        # --- v0.6.1 E2E: exec-aba post-execution --mechanisms, skewed sequential default, MO legacy block, paired binary rel gain ---
        run_mech = d2 / "mech_run"
        cfg_mech = {
            "session_id": "e2e-v061-mech", "title": "Mechanism post-read", "description": "test",
            "direction": "LowerIsBetter", "max_evals": 10, "max_fix_attempts": 0,
            "aba": {"direction": "LowerIsBetter", "max_drift_ratio": 0.1, "noise_multiplier": 2.0, "min_abs_gain": 0.0, "min_rel_gain": 0.01, "max_regression_ratio": 0.02, "alpha": 0.05, "require_significance": False, "bootstrap_resamples": 100, "seed": "1"},
            "gate": {"tracks": [{"name": "opt", "max_proposals": 4, "max_consecutive_failures": 2}], "global_proposal_budget": 4, "top_bottlenecks": ["lat"], "allowed_files": ["a.c"], "param_schemas": [{"name": "w", "required": True, "spec": ["NumericStep", {"step": 16.0, "origin": 0.0}]}], "strict_params": True, "permanent_blacklist": []},
            "cases": [{"case_id": "main", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}],
        }
        (d2 / "cfg_mech.json").write_text(json.dumps(cfg_mech), encoding="utf-8")
        (d2 / "cal_mech.json").write_text(json.dumps({"main": [100.0] * 6}), encoding="utf-8")
        assert ev2("init", "--run-dir", str(run_mech), "--config", str(d2 / "cfg_mech.json")).returncode == 0
        assert ev2("calibrate", "--run-dir", str(run_mech), "--snapshot", "b0", "--samples", str(d2 / "cal_mech.json"), "--bottlenecks", "lat").returncode == 0
        for label, before_m, after_m, exp_fd in [("stale_pos", {"main": ["fast"]}, {"main": []}, "Revert"), ("stale_neg", {"main": []}, {"main": ["fast"]}, "Promote")]:
            hp = d2 / f"hyp_{label}.json"
            hp.write_text(json.dumps({
                "hypothesis_id": f"h-{label}", "track": "opt", "title": label, "mechanism": "m", "target_metric": "lat",
                "params": {"w": ["Number", 16.0 if label == "stale_pos" else 32.0]}, "target_files": ["a.c"], "patch_content": label,
                "falsification": {"expected_direction": "LowerIsBetter", "min_expected_rel_gain": 0.01, "falsify_if": "no gain", "guard_invariants": ["exact"]},
                "expected_mechanism": {"mechanism_tag": "fast", "hit_cases": ["main"], "forbid_cases": []},
            }), encoding="utf-8")
            assert ev2("propose", "--run-dir", str(run_mech), "--hypothesis", str(hp)).returncode == 0
            mp = d2 / f"paths_{label}.json"
            mp.write_text(json.dumps(before_m), encoding="utf-8")
            sa = d2 / f"A_{label}.sh"
            sb = d2 / f"B_{label}.sh"
            sa.write_text("sleep 0.05\necho OK\n", encoding="utf-8")
            sb.write_text(f"echo '{json.dumps(after_m)}' > '{mp}'\necho OK\n", encoding="utf-8")
            rm = ev2("exec-aba", "--cmd-a", f"sh {sa}", "--cmd-b", f"sh {sb}", "--blocks", "6", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--mechanisms", str(mp), "--run-dir", str(run_mech))
            assert rm.returncode == 0, rm.stderr
            fd = json.loads(rm.stdout)["final_decision"]
            fd_head = fd[0] if isinstance(fd, list) else fd
            assert fd_head == exp_fd, (label, fd)
        # Skewed zero-median default null_model check via CLI
        sk_file = d2 / "skew.json"
        sk_file.write_text(json.dumps([
            {"block_id": i + 1, "order": "AB" if i % 2 == 0 else "BA", "baseline_value": 200.0, "candidate_value": 200.0 - g}
            for i, g in enumerate([1.0, 1.0, -0.01, -48.52, 1.0, -0.01, 1.0, -0.01, 1.0, -0.01])
        ]), encoding="utf-8")
        r_sk = ev2("sequential", "--blocks", str(sk_file))
        assert r_sk.returncode == 0 and json.loads(r_sk.stdout)["null_model"] == "zero_median_sign" and json.loads(r_sk.stdout)["verdict"] == "Continue", r_sk.stdout
        r_sk_bad = ev2("sequential", "--blocks", str(sk_file), "--null-model", "bogus")
        assert r_sk_bad.returncode != 0
        # Multi-objective session blocks exec-aba with 0 commands executed
        run_mo_blk = d2 / "mo_blk"
        assert ev2("init", "--run-dir", str(run_mo_blk), "--preset", "multi-objective", "--session-id", "e2e-v061-moblk").returncode == 0
        sent_mo = d2 / "mo_sentinel"
        p_mo_blk = ev2("exec-aba", "--cmd-a", f"touch {sent_mo}", "--cmd-b", f"touch {sent_mo}", "--blocks", "4", "--warmup", "0", "--run-dir", str(run_mo_blk))
        assert p_mo_blk.returncode != 0 and not sent_mo.exists()
        # Paired binary 0.70 -> 0.73 gives relative gain 0.03/0.70 and reaches goal 0.725
        run_pb2 = d2 / "pb2_run"
        assert ev2("init", "--run-dir", str(run_pb2), "--preset", "llm-eval", "--session-id", "e2e-v061-pb2", "--goal", "0.725").returncode == 0
        mc_pb2 = McpClient(binary, ["--run-dir", str(run_pb2)])
        mc_pb2.send("initialize", {"clientInfo": {"name": "e2e-v061-pb2", "version": "0.9.2"}})
        mc_pb2.notify("notifications/initialized")
        call_tool(mc_pb2, "evalloop_calibrate_baseline", {"snapshot_id": "b0", "case_samples": {"eval_suite": [0.70] * 6}, "bottlenecks": ["accuracy"]})
        call_tool(mc_pb2, "evalloop_propose_hypothesis", {
            "hypothesis": {
                "hypothesis_id": "h-pb2", "track": "prompt", "title": "v2", "mechanism": "m", "target_metric": "accuracy",
                "params": {"variant": ["Text", "v2"]}, "target_files": ["prompts/system.md"], "patch_content": "v2",
                "falsification": {"expected_direction": "HigherIsBetter", "min_expected_rel_gain": 0.04, "falsify_if": "gain < 4%", "guard_invariants": ["exact"]},
            }
        })
        a_items = [{"id": str(i), "passed": i < 700} for i in range(1000)]
        b_items = [{"id": str(i), "passed": (i < 695 or 700 <= i < 735)} for i in range(1000)]
        r_pb2 = call_tool(mc_pb2, "evalloop_evaluate_paired_binary_session", {"job_id": "pb2-1", "baseline_items": a_items, "candidate_items": b_items})
        assert r_pb2["final_decision"] == "Promote" and abs(r_pb2["status"]["best_metric"] - 0.73) < 1e-9, r_pb2
        assert r_pb2["status"]["phase"][0] == "Halted", r_pb2["status"]["phase"]
        mc_pb2.close()

        # --- v0.6.2 E2E: heavy-tie sequential, MO holdout CLI/MCP, exec-aba old_only/both_write isolation ---
        tie_file = d2 / "ties_demo.json"
        tie_deltas = [1.0, 1.0, 0.0, 0.0] * 5 + [0.0, 0.0, 0.0, 0.0]
        tie_file.write_text(json.dumps([
            {"block_id": i + 1, "order": "AB" if i % 2 == 0 else "BA", "baseline_value": 200.0, "candidate_value": 200.0 - g}
            for i, g in enumerate(tie_deltas)
        ]), encoding="utf-8")
        r_tie = ev2("sequential", "--blocks", str(tie_file))
        tie_out = json.loads(r_tie.stdout)
        assert r_tie.returncode == 0 and tie_out["verdict"] == "Continue" and tie_out["point_gain"] == 0.0 and tie_out["e_value_superiority"] < 1.0, tie_out
        # exec-aba mechanism isolation: old_only and both_write (A writes hit, B writes miss) must Revert
        for label, mode in [("old_only", "old_only"), ("both_write", "both_write")]:
            hp = d2 / f"hyp_{label}.json"
            hp.write_text(json.dumps({
                "hypothesis_id": f"h-{label}", "track": "opt", "title": label, "mechanism": "m", "target_metric": "lat",
                "params": {"w": ["Number", 64.0 if label == "old_only" else 80.0]}, "target_files": ["a.c"], "patch_content": label,
                "falsification": {"expected_direction": "LowerIsBetter", "min_expected_rel_gain": 0.01, "falsify_if": "no gain", "guard_invariants": ["exact"]},
                "expected_mechanism": {"mechanism_tag": "fast", "hit_cases": ["main"], "forbid_cases": []},
            }), encoding="utf-8")
            assert ev2("propose", "--run-dir", str(run_mech), "--hypothesis", str(hp)).returncode == 0
            mp = d2 / f"paths_{label}.json"
            if mode == "old_only":
                mp.write_text(json.dumps({"main": ["fast"]}), encoding="utf-8")
            sa = d2 / f"A_{label}.sh"
            sb = d2 / f"B_{label}.sh"
            sa.write_text("sleep 0.05\n" + (f"echo '{{\"main\":[\"fast\"]}}' > '{mp}'\n" if mode == "both_write" else "") + "echo OK\n", encoding="utf-8")
            sb.write_text((f"echo '{{\"main\":[]}}' > '{mp}'\n" if mode == "both_write" else "") + "echo OK\n", encoding="utf-8")
            rm = ev2("exec-aba", "--cmd-a", f"sh {sa}", "--cmd-b", f"sh {sb}", "--blocks", "6", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--mechanisms", str(mp), "--run-dir", str(run_mech))
            assert rm.returncode == 0, rm.stderr
            rj = json.loads(rm.stdout)
            fd_head = rj["final_decision"][0] if isinstance(rj["final_decision"], list) else rj["final_decision"]
            assert fd_head == "Revert", (label, rj["final_decision"], rj.get("mechanisms_provenance"))
        # MO holdout CLI (--multi-objective) rejects over-budget cost and passes good suite
        run_moho = d2 / "moho_run"
        mo_cfg_raw = json.loads(ev2("preset", "multi-objective", "--session-id", "e2e-v062-moho").stdout)
        mo_cfg_raw["holdout"] = {"enabled": True, "min_cases": 1, "max_case_regression_ratio": 0.02, "max_aggregate_regression_ratio": 0.01, "max_tail_regression_ratio": 0.15, "scoring_mode": "GeometricMean", "max_retests": 1}
        (d2 / "moho_cfg.json").write_text(json.dumps(mo_cfg_raw), encoding="utf-8")
        assert ev2("init", "--run-dir", str(run_moho), "--config", str(d2 / "moho_cfg.json")).returncode == 0
        mk_m = lambda v, s: [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v]
        (d2 / "moho_cal.json").write_text(json.dumps({"accuracy": mk_m(0.80, 0.004), "p95_latency_ms": mk_m(100.0, 0.6), "cost_usd": mk_m(0.020, 0.0004)}), encoding="utf-8")
        assert ev2("calibrate", "--run-dir", str(run_moho), "--snapshot", "b0", "--samples", str(d2 / "moho_cal.json"), "--bottlenecks", "accuracy").returncode == 0
        (d2 / "moho_hyp.json").write_text(json.dumps({
            "hypothesis_id": "h-moho-1", "track": "model", "title": "opt", "mechanism": "m", "target_metric": "accuracy",
            "params": {"variant": ["Text", "opt1"]}, "target_files": ["config/agent.json"], "patch_content": "opt1",
            "falsification": {"expected_direction": "HigherIsBetter", "min_expected_rel_gain": 0.05, "falsify_if": "low", "guard_invariants": ["exact"]},
        }), encoding="utf-8")
        assert ev2("propose", "--run-dir", str(run_moho), "--hypothesis", str(d2 / "moho_hyp.json")).returncode == 0
        (d2 / "moho_dev.json").write_text(json.dumps([
            {"metric_id": "accuracy", "a1": mk_m(0.80, 0.004), "b": mk_m(0.91, 0.004), "a2": mk_m(0.80, 0.004)},
            {"metric_id": "p95_latency_ms", "a1": mk_m(100.0, 0.6), "b": mk_m(86.0, 0.6), "a2": mk_m(100.0, 0.6)},
            {"metric_id": "cost_usd", "a1": mk_m(0.020, 0.0004), "b": mk_m(0.020, 0.0004), "a2": mk_m(0.020, 0.0004)},
        ]), encoding="utf-8")
        dev_mo = ev2("eval-multi-objective", "--run-dir", str(run_moho), "--measurements", str(d2 / "moho_dev.json"), "--accuracy-status", "Passed")
        assert dev_mo.returncode == 0 and json.loads(dev_mo.stdout)["final_decision"] == "PendingHoldout", dev_mo.stdout
        (d2 / "moho_priv_bad.json").write_text(json.dumps([{
            "case_id": "priv_secret_case", "weight": 1.0, "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "accuracy", "a1": [0.80] * 21, "b": [0.91] * 21, "a2": [0.80] * 21},
                {"metric_id": "p95_latency_ms", "a1": [100.0] * 21, "b": [160.0] * 21, "a2": [100.0] * 21},
                {"metric_id": "cost_usd", "a1": [0.020] * 21, "b": [0.031] * 21, "a2": [0.020] * 21},
            ],
        }]), encoding="utf-8")
        ho_bad = ev2("holdout", "--run-dir", str(run_moho), "--job-id", "mo-ho-bad", "--measurements", str(d2 / "moho_priv_bad.json"), "--multi-objective")
        assert ho_bad.returncode == 0 and json.loads(ho_bad.stdout)["holdout"]["verdict"] == "Reject" and "priv_secret_case" not in ho_bad.stdout, ho_bad.stdout

        # --- v0.6.3 E2E: exec-aba --mechanisms restore on error/invalid/gap/none, 1x42 AggregateRegression, TOFU swap reject, ConstraintStat Max & seq r1 warning ---
        for idx_r, rmode in enumerate(["none", "error", "invalid", "gap"], 1):
            run_rest = d2 / f"rest_run_{rmode}"
            rest_cfg = json.loads(ev2("preset", "perf-bench", "--session-id", f"e2e-v063-rest-{rmode}").stdout)
            rest_cfg["aba"]["require_significance"] = False
            rest_cfg["gate"]["allowed_files"] = ["a.c"]
            rest_cfg["gate"]["param_schemas"] = [{"name": "w", "required": True, "spec": ["NumericStep", {"step": 8.0, "origin": 0.0}]}]
            rest_cfg["cases"] = [{"case_id": "main", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}]
            (d2 / f"rest_cfg_{rmode}.json").write_text(json.dumps(rest_cfg), encoding="utf-8")
            assert ev2("init", "--run-dir", str(run_rest), "--config", str(d2 / f"rest_cfg_{rmode}.json")).returncode == 0
            (d2 / f"rest_cal_{rmode}.json").write_text(json.dumps({"main": [100.0] * 10}), encoding="utf-8")
            assert ev2("calibrate", "--run-dir", str(run_rest), "--snapshot", "b0", "--samples", str(d2 / f"rest_cal_{rmode}.json"), "--bottlenecks", "latency_ms").returncode == 0
            hp = d2 / f"hyp_r_{rmode}.json"
            hp.write_text(json.dumps({
                "hypothesis_id": f"h-r-{rmode}", "track": rest_cfg["gate"]["tracks"][0]["name"], "title": rmode, "mechanism": "m", "target_metric": "latency_ms",
                "params": {"w": ["Number", float(16 * idx_r)]}, "target_files": ["a.c"], "patch_content": rmode,
                "falsification": {"expected_direction": "LowerIsBetter", "min_expected_rel_gain": 0.01, "falsify_if": "no gain", "guard_invariants": ["exact"]},
                "expected_mechanism": {"mechanism_tag": "fast", "hit_cases": ["main"], "forbid_cases": []},
            }), encoding="utf-8")
            pr_res = ev2("propose", "--run-dir", str(run_rest), "--hypothesis", str(hp))
            assert pr_res.returncode == 0 and "Admitted" in pr_res.stdout, (pr_res.stdout, pr_res.stderr)
            mp = d2 / f"orig_{rmode}.json"
            orig_txt = json.dumps({"main": ["previous_run_tag"]})
            mp.write_text(orig_txt, encoding="utf-8")
            cnt_f = d2 / f"cnt_{rmode}"
            if cnt_f.exists():
                cnt_f.unlink()
            body = {
                "none": "true",
                "error": "exit 7",
                "invalid": f"echo not-json > '{mp}'",
                "gap": f"if [ \"$i\" -ne 3 ]; then echo '{{\"main\":[\"fast\"]}}' > '{mp}'; fi",
            }[rmode]
            sa = d2 / f"Ar_{rmode}.sh"
            sb = d2 / f"Br_{rmode}.sh"
            sa.write_text("sleep 0.01\necho OK\n", encoding="utf-8")
            sb.write_text(f"echo 1 >> '{cnt_f}'\ni=$(wc -l < '{cnt_f}')\n{body}\necho OK\n", encoding="utf-8")
            rr = ev2("exec-aba", "--cmd-a", f"sh {sa}", "--cmd-b", f"sh {sb}", "--blocks", "4", "--warmup", "0", "--order", "abba", "--check-stdout-match", "--mechanisms", str(mp), "--run-dir", str(run_rest))
            assert mp.exists() and mp.read_text(encoding="utf-8") == orig_txt, (rmode, mp.exists())
            if rmode in ("error", "invalid"):
                assert rr.returncode != 0, rmode
            else:
                assert rr.returncode == 0, rr.stderr
                fd_r = json.loads(rr.stdout)["final_decision"]
                fd_r_head = fd_r[0] if isinstance(fd_r, list) else fd_r
                assert fd_r_head == "Revert", (rmode, fd_r)
        # MO holdout 1x42 AggregateRegression & ConstraintStat::Max
        run_v063 = d2 / "v063_mo_run"
        v063_cfg = json.loads(ev2("preset", "multi-objective", "--session-id", "e2e-v063-mo").stdout)
        v063_cfg["metrics"][2]["constraint_stat"] = "Max"
        v063_cfg["holdout"] = {"enabled": True, "min_cases": 1, "max_case_regression_ratio": 0.02, "max_aggregate_regression_ratio": 0.01, "max_tail_regression_ratio": 0.15, "scoring_mode": "GeometricMean", "max_retests": 1}
        (d2 / "v063_cfg.json").write_text(json.dumps(v063_cfg), encoding="utf-8")
        assert ev2("init", "--run-dir", str(run_v063), "--config", str(d2 / "v063_cfg.json")).returncode == 0
        assert ev2("calibrate", "--run-dir", str(run_v063), "--snapshot", "b0", "--samples", str(d2 / "moho_cal.json"), "--bottlenecks", "accuracy").returncode == 0
        assert ev2("propose", "--run-dir", str(run_v063), "--hypothesis", str(d2 / "moho_hyp.json")).returncode == 0
        dev_v063 = ev2("eval-multi-objective", "--run-dir", str(run_v063), "--measurements", str(d2 / "moho_dev.json"), "--accuracy-status", "Passed")
        assert dev_v063.returncode == 0 and json.loads(dev_v063.stdout)["final_decision"] == "PendingHoldout", dev_v063.stdout
        (d2 / "v063_single_agg.json").write_text(json.dumps([{
            "case_id": "priv_only_one", "weight": 1.0, "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "accuracy", "a1": [0.80] * 42, "b": [0.788] * 42, "a2": [0.80] * 42},
                {"metric_id": "p95_latency_ms", "a1": [100.0] * 42, "b": [100.0] * 42, "a2": [100.0] * 42},
                {"metric_id": "cost_usd", "a1": [0.020] * 42, "b": [0.020] * 42, "a2": [0.020] * 42},
            ],
        }]), encoding="utf-8")
        ho_agg = ev2("holdout", "--run-dir", str(run_v063), "--job-id", "v063-agg1", "--measurements", str(d2 / "v063_single_agg.json"), "--multi-objective")
        ho_agg_j = json.loads(ho_agg.stdout)
        assert ho_agg.returncode == 0 and ho_agg_j["holdout"]["verdict"] == "Reject" and ho_agg_j["holdout"]["category"] == "AggregateRegression", ho_agg.stdout
        # TOFU unpinned swap rejection across CLI calls
        run_tofu = d2 / "v063_tofu_run"
        assert ev2("init", "--run-dir", str(run_tofu), "--config", str(d2 / "v063_cfg.json")).returncode == 0
        assert ev2("calibrate", "--run-dir", str(run_tofu), "--snapshot", "b0", "--samples", str(d2 / "moho_cal.json"), "--bottlenecks", "accuracy").returncode == 0
        assert ev2("propose", "--run-dir", str(run_tofu), "--hypothesis", str(d2 / "moho_hyp.json")).returncode == 0
        assert ev2("eval-multi-objective", "--run-dir", str(run_tofu), "--measurements", str(d2 / "moho_dev.json"), "--accuracy-status", "Passed").returncode == 0
        (d2 / "tofu_first.json").write_text(json.dumps([{
            "case_id": "priv_orig_1", "weight": 1.0, "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "accuracy", "a1": [0.80] * 21, "b": [0.80] * 21, "a2": [0.80] * 21},
                {"metric_id": "p95_latency_ms", "a1": [100.0] * 21, "b": [100.0] * 21, "a2": [135.0] * 21},
                {"metric_id": "cost_usd", "a1": [0.020] * 21, "b": [0.020] * 21, "a2": [0.020] * 21},
            ],
        }]), encoding="utf-8")
        ho_t1 = json.loads(ev2("holdout", "--run-dir", str(run_tofu), "--job-id", "t1", "--measurements", str(d2 / "tofu_first.json"), "--multi-objective").stdout)
        assert ho_t1["holdout"]["verdict"] == "Retest" and ho_t1["holdout"]["category"] == "ControlDrift", ho_t1
        (d2 / "tofu_swap.json").write_text(json.dumps([{
            "case_id": "priv_swapped_2", "weight": 1.0, "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "accuracy", "a1": [0.80] * 21, "b": [0.80] * 21, "a2": [0.80] * 21},
                {"metric_id": "p95_latency_ms", "a1": [100.0] * 21, "b": [100.0] * 21, "a2": [100.0] * 21},
                {"metric_id": "cost_usd", "a1": [0.020] * 21, "b": [0.020] * 21, "a2": [0.020] * 21},
            ],
        }]), encoding="utf-8")
        ho_t2 = json.loads(ev2("holdout", "--run-dir", str(run_tofu), "--job-id", "t2", "--measurements", str(d2 / "tofu_swap.json"), "--multi-objective").stdout)
        assert ho_t2["holdout"]["verdict"] == "Reject" and ho_t2["holdout"]["category"] == "SuiteHashMismatch", ho_t2
        # Sequential lag-1 autocorrelation diagnostic exposed over CLI
        seq_ar = d2 / "seq_ar.json"
        seq_ar.write_text(json.dumps([
            {"block_id": i + 1, "order": "AB" if i % 2 == 0 else "BA", "baseline_value": 100.0, "candidate_value": 98.0 if i < 12 else 102.0}
            for i in range(24)
        ]), encoding="utf-8")
        r_seq_ar = ev2("sequential", "--blocks", str(seq_ar))
        seq_ar_j = json.loads(r_seq_ar.stdout)
        assert r_seq_ar.returncode == 0 and seq_ar_j["dependence_warning"] is True and seq_ar_j["diff_autocorr_lag1"] > 0.8 and "WARNING" in seq_ar_j["assumption_note"], seq_ar_j

        # --- v0.7.0 E2E: rag-eval preset, infeasible baseline stays Ready, Sum order-invariance at 2.10, unified binary+continuous Dev + Holdout + WAL recovery ---
        rag_p = ev2("preset", "rag-eval", "--session-id", "e2e-v070-rag")
        assert rag_p.returncode == 0, rag_p.stderr
        rag_cfg = json.loads(rag_p.stdout)
        assert rag_cfg["direction"] == "HigherIsBetter" and len(rag_cfg["metrics"]) == 4, rag_cfg

        # Infeasible baseline with max_base_goal stays Ready & frontier empty
        run_ib = d2 / "v070_infeas_base"
        ib_cfg = json.loads(ev2("preset", "multi-objective", "--session-id", "e2e-v070-ib").stdout)
        ib_cfg["goal_metric"] = 0.75
        ib_cfg["metrics"][2]["constraint_stat"] = "Max"
        (d2 / "v070_ib_cfg.json").write_text(json.dumps(ib_cfg), encoding="utf-8")
        assert ev2("init", "--run-dir", str(run_ib), "--config", str(d2 / "v070_ib_cfg.json")).returncode == 0
        (d2 / "v070_ib_cal.json").write_text(json.dumps({
            "accuracy": [0.80] * 10,
            "p95_latency_ms": [100.0] * 10,
            "cost_usd": [0.020] * 9 + [0.750],
        }), encoding="utf-8")
        ib_cal = ev2("calibrate", "--run-dir", str(run_ib), "--snapshot", "b0", "--samples", str(d2 / "v070_ib_cal.json"), "--bottlenecks", "cost_usd")
        assert ib_cal.returncode == 0, ib_cal.stderr
        ib_st = json.loads(ev2("status", "--run-dir", str(run_ib)).stdout)["status"]
        assert ib_st["phase"] == "Ready" and ib_st.get("baseline_feasible") is False and (ib_st.get("pareto_frontier") or []) == [], ib_st

        # Sum order-invariance at exact limit 2.10 (21*0.01 + 21*0.09)
        for tag, vals in [("ab", [0.01] * 21 + [0.09] * 21), ("ba", [0.09] * 21 + [0.01] * 21)]:
            run_sum = d2 / f"v070_sum_{tag}"
            sc = json.loads(ev2("preset", "multi-objective", "--session-id", f"e2e-v070-sum-{tag}").stdout)
            sc["metrics"][2]["constraint_stat"] = "Sum"
            sc["metrics"][2]["role"] = ["HardConstraint", {"limit": 2.10}]
            sc["holdout"] = {"enabled": True, "min_cases": 1, "max_case_regression_ratio": 0.02, "max_aggregate_regression_ratio": 0.01, "max_tail_regression_ratio": 0.15, "scoring_mode": "GeometricMean", "max_retests": 1}
            (d2 / f"v070_sc_{tag}.json").write_text(json.dumps(sc), encoding="utf-8")
            assert ev2("init", "--run-dir", str(run_sum), "--config", str(d2 / f"v070_sc_{tag}.json")).returncode == 0
            assert ev2("calibrate", "--run-dir", str(run_sum), "--snapshot", "b0", "--samples", str(d2 / "moho_cal.json"), "--bottlenecks", "accuracy").returncode == 0
            assert ev2("propose", "--run-dir", str(run_sum), "--hypothesis", str(d2 / "moho_hyp.json")).returncode == 0
            dv = ev2("eval-multi-objective", "--run-dir", str(run_sum), "--measurements", str(d2 / "moho_dev.json"), "--accuracy-status", "Passed")
            assert dv.returncode == 0 and json.loads(dv.stdout)["final_decision"] == "PendingHoldout", dv.stdout
            (d2 / f"v070_sho_{tag}.json").write_text(json.dumps([{
                "case_id": "priv_sum_1", "weight": 1.0, "accuracy_status": "Passed",
                "measurements": [
                    {"metric_id": "accuracy", "a1": [0.80] * 42, "b": [0.80] * 42, "a2": [0.80] * 42},
                    {"metric_id": "p95_latency_ms", "a1": [100.0] * 42, "b": [100.0] * 42, "a2": [100.0] * 42},
                    {"metric_id": "cost_usd", "a1": [0.02] * 42, "b": vals, "a2": [0.02] * 42},
                ],
            }]), encoding="utf-8")
            hr = json.loads(ev2("holdout", "--run-dir", str(run_sum), "--job-id", f"s-{tag}", "--measurements", str(d2 / f"v070_sho_{tag}.json"), "--multi-objective").stdout)
            assert hr["holdout"]["verdict"] == "Pass", (tag, hr)

        # Unified paired-binary + continuous + scalar Max + integer Sum Dev + Holdout + WAL recovery over MCP
        rag_dir = d2 / "v070_rag_mcp"
        mc_rag = McpClient(binary, ["--run-dir", str(rag_dir)])
        mc_rag.send("initialize", {"clientInfo": {"name": "e2e-v092-rag", "version": "0.9.2"}})
        rag_cfg["enforce_environment_match"] = False
        assert call_tool(mc_rag, "evalloop_init_session", {"config": rag_cfg}) is not None
        assert call_tool(mc_rag, "evalloop_calibrate_baseline", {
            "snapshot_id": "v0",
            "case_samples": {"hit_at_5": [0.49] * 6, "query_latency_ms": [10.0] * 6, "index_bytes": [800000.0], "cost_micro_usd": [100000.0]},
            "bottlenecks": ["hit_at_5"],
        }) is not None
        rag_hyp = {
            "hypothesis_id": "h-rag-1", "track": rag_cfg["gate"]["tracks"][0]["name"], "title": "bm25", "mechanism": "bm25",
            "target_metric": "hit_at_5", "params": {"variant": ["Text", "bm25"]},
            "target_files": rag_cfg["gate"]["allowed_files"][:1], "patch_content": "bm25",
            "falsification": {"expected_direction": "HigherIsBetter", "min_expected_rel_gain": 0.02, "falsify_if": "no gain", "guard_invariants": ["exact"]},
        }
        prop_r = call_tool(mc_rag, "evalloop_propose_hypothesis", {"hypothesis": rag_hyp})
        assert "Admitted" in json.dumps(prop_r), prop_r
        dev_j = call_tool(mc_rag, "evalloop_evaluate_multi_objective", {
            "job_id": "rag-dev-1",
            "accuracy_status": "Passed",
            "measurements": [
                {"metric_id": "query_latency_ms", "a1": [10.0] * 8, "b": [10.1] * 8, "a2": [10.0] * 8},
                {"metric_id": "index_bytes", "a1": [800000.0], "b": [2500000.0], "a2": [800000.0]},
                {"metric_id": "cost_micro_usd", "a1": [100000.0], "b": [250000.0], "a2": [100000.0]},
            ],
            "paired_binary_measurements": [
                {"metric_id": "hit_at_5", "counts": {"both_pass": 120, "base_only_pass": 8, "cand_only_pass": 62, "both_fail": 90}},
            ],
        })
        assert dev_j["final_decision"] == "PendingHoldout", dev_j
        ho_j = call_tool(mc_rag, "evalloop_evaluate_multi_objective_holdout", {
            "job_id": "rag-ho-1",
            "cases": [{
                "case_id": "secret_pubmed_split", "weight": 1.0, "accuracy_status": "Passed",
                "measurements": [
                    {"metric_id": "query_latency_ms", "a1": [10.0] * 8, "b": [10.0] * 8, "a2": [10.0] * 8},
                    {"metric_id": "index_bytes", "a1": [800000.0], "b": [2500000.0], "a2": [800000.0]},
                    {"metric_id": "cost_micro_usd", "a1": [100000.0], "b": [250000.0], "a2": [100000.0]},
                ],
                "paired_binary_measurements": [
                    {"metric_id": "hit_at_5", "counts": {"both_pass": 129, "base_only_pass": 11, "cand_only_pass": 73, "both_fail": 87}},
                ],
            }],
        })
        ho_txt = json.dumps(ho_j)
        ho_obj = ho_j.get("holdout", ho_j)
        assert ho_obj["verdict"] == "Pass" and "secret_pubmed_split" not in ho_txt, ho_txt
        rag_wal = (rag_dir / "session.wal.jsonl").read_text(encoding="utf-8")
        rec_j = call_tool(mc_rag, "evalloop_recover_wal", {"config": rag_cfg, "wal_jsonl": rag_wal})
        assert rec_j.get("recovery_outcome") == "Clean", rec_j
        assert rec_j["status"]["pinned_metric_modalities"]["hit_at_5"] == "PairedBinary", rec_j["status"]
        assert rec_j["status"]["baseline_constraint_statuses"]["index_bytes"] == "Satisfied", rec_j["status"]
        assert rec_j["status"]["initial_baseline_snapshot_id"] == "v0", rec_j["status"]
        assert rec_j["status"]["expected_baseline_snapshot_id"] == "best-1", rec_j["status"]
        mc_rag.close()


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
