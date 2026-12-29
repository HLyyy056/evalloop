#!/usr/bin/env python3
"""End-to-end test for the native EvalLoop JSON-RPC 2.0 stdio MCP server."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


class McpClient:
    def __init__(self, binary: str, wal_path: Path, kb_path: Path) -> None:
        self.proc = subprocess.Popen(
            [binary, "mcp", "--wal", str(wal_path), "--kb", str(kb_path)],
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


def run_e2e(binary: str) -> None:
    with tempfile.TemporaryDirectory(prefix="evalloop_mcp_e2e_") as tmp:
        tmp_dir = Path(tmp)
        wal_path = tmp_dir / "session.wal.jsonl"
        kb_path = tmp_dir / "kb.jsonl"

        cfg = {
            "session_id": "e2e-mcp-session",
            "title": "MCP Native Stdio E2E",
            "description": "End-to-end stdio JSON-RPC verification",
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
                    "weight": 0.7,
                    "role": "Primary",
                    "max_regression_ratio": 0.02,
                },
                {
                    "case_id": "guard_case",
                    "weight": 0.3,
                    "role": "Guard",
                    "max_regression_ratio": 0.02,
                },
            ],
        }

        # --- Phase 1: Live session over stdio ---
        client = McpClient(binary, wal_path, kb_path)
        init = client.send("initialize", {"clientInfo": {"name": "e2e-test", "version": "1.0"}})
        assert init["result"]["serverInfo"]["name"] == "evalloop-mcp"
        client.notify("notifications/initialized")

        tools = client.send("tools/list")["result"]["tools"]
        tool_names = {t["name"] for t in tools}
        assert len(tools) == 10
        assert "evalloop_evaluate_aba" in tool_names

        # Standalone stat check
        stat_out = call_tool(
            client,
            "evalloop_analyze_samples",
            {
                "a1": [100.0, 100.2, 99.8, 100.1, 99.9],
                "b": [88.0, 88.1, 87.9, 88.2, 88.0],
                "a2": [100.1, 100.0, 99.9, 100.2, 99.8],
            },
        )
        assert stat_out["verdict"] == "Promote"

        # Init + Calibrate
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

        # Propose + Evaluate -> Promoted & reaches goal <= 80.0 (0.7*85 + 0.3*50 = 74.5)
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

        ev = call_tool(
            client,
            "evalloop_evaluate_aba",
            {
                "domain": "storage",
                "tags": ["vectorized", "tile"],
                "measurements": [
                    {
                        "case_id": "primary_case",
                        "weight": 0.7,
                        "role": "Primary",
                        "accuracy_passed": True,
                        "max_regression_ratio": 0.02,
                        "a1": [100.0, 100.2, 99.8, 100.1, 99.9],
                        "b": [85.0, 85.2, 84.8, 85.1, 84.9],
                        "a2": [100.1, 100.0, 99.9, 100.2, 99.8],
                    },
                    {
                        "case_id": "guard_case",
                        "weight": 0.3,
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
        assert ev["status"]["phase"][0] == "Halted"

        # Generate HTML & SVG reports
        html_rep = call_tool(client, "evalloop_generate_report", {"format": "html"})
        assert "<!DOCTYPE html>" in html_rep["content"]
        assert "<svg " in html_rep["content"]

        # Read MCP resources
        res_wal = client.send("resources/read", {"uri": "evalloop://wal"})["result"]
        wal_content = res_wal["contents"][0]["text"]
        assert len(wal_content.strip().splitlines()) >= 6

        client.close()
        assert wal_path.exists() and kb_path.exists()

        # --- Phase 2: Simulate torn crash write and restart a fresh MCP server to recover! ---
        torn_wal = wal_path.read_text(encoding="utf-8") + '{"seq":999,"corrupted":'
        client2 = McpClient(binary, wal_path, kb_path)
        rec = call_tool(
            client2,
            "evalloop_recover_wal",
            {"config": cfg, "wal_jsonl": torn_wal},
        )
        assert rec["recovery_outcome"][0] == "TruncatedTornTail"
        assert rec["status"]["promotions_count"] == 1

        # Verify persisted KB loaded automatically on restart!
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
        assert len(kb_out["matches"]) == 1
        assert "Tile 32 vectorized scan" in kb_out["markdown"]
        client2.close()

    print("MCP stdio E2E test PASSED (10 tools, resources, WAL crash recovery & KB persistence).")


def main() -> int:
    parser = argparse.ArgumentParser(description="E2E test for EvalLoop native MCP stdio server")
    parser.add_argument("--binary", required=True, help="Path to compiled native evalloop binary")
    args = parser.parse_args()
    run_e2e(args.binary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
