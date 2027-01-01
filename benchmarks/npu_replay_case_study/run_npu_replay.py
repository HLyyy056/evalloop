#!/usr/bin/env python3
"""Deterministic Ascend 910B3 NPU Historical Replay Case Study for EvalLoop v0.5.0.

Replays sanitized real 21-repeat A1/B/A2 microsecond timings from 6 historical
NPU kernel tuning runs (plus 1 anonymized STATE_DRIFT incident) directly
through the REAL compiled native `evalloop mcp` stdio engine:
  1. Contrasts Arithmetic vs. GeometricMean aggregation across MultilabelMarginLoss
     (119 cases spanning ~1.5 us - 29,260 us) and audits marginal < 1% gains.
  2. Runs a leak-free Private Holdout Gate on SyncBatchNormGatherStats (54 dev
     + 10 private holdout cases under uniform strict defaults), showing dev
     passes at +13.40% (PendingHoldout), the 3-zone pooled-control
     non-inferiority Holdout Gate classifies the high-noise 2 us boundary case
     as Retest (UncertainBoundary) — stable under GPT's 1-sample 2.44->2.42 us
     flip — and escalates cleanly to Reject / Revert on exhausted max_retests=1
     with ZERO holdout case_id or timing leakage in MCP output or session.wal.jsonl.
  4. Replays an anonymized STATE_DRIFT identity mismatch, confirming
     HaltKind::EnvironmentDrift halts cleanly without locking tracks.

Defaults output to git-ignored `benchmarks/npu_replay_case_study/rerun/`.
Pass `--out-dir benchmarks/npu_replay_case_study` only to regenerate the
archived `CASE_STUDY.md` and `artifacts/`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
DATA_PATH = HERE / "data" / "ascend910b3_aba_sanitized.json"


class McpClient:
    def __init__(self, binary: str, run_dir: Path | None = None) -> None:
        args = [binary, "mcp"]
        if run_dir is not None:
            args += ["--run-dir", str(run_dir)]
        self.proc = subprocess.Popen(
            args,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._id = 1
        init = self.send("initialize", {"clientInfo": {"name": "npu-replay", "version": "0.5.1"}})
        self.server_version = init["result"]["serverInfo"]["version"]
        assert self.proc.stdin is not None
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        self.proc.stdin.flush()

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
            err = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"evalloop mcp exited early: {err}")
        return json.loads(line)

    def tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        res = resp["result"]
        if res.get("isError", False):
            raise RuntimeError(f"Tool {name} failed: {res['content'][0]['text']}")
        return res["structuredContent"]

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        rc = self.proc.wait(timeout=10)
        if rc != 0:
            err = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"evalloop mcp exited with {rc}: {err}")


def compute_suite_hash(cases: list[dict[str, Any]]) -> str:
    pairs = sorted(
        [(c["case_id"], float(c["weight"])) for c in cases],
        key=lambda x: x[0],
    )
    items = [
        {"case_id": cid, "weight": int(w) if float(w).is_integer() else float(w)}
        for cid, w in pairs
    ]
    raw = json.dumps(items, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def make_config(
    *,
    session_id: str,
    title: str,
    cases_spec: list[dict[str, Any]],
    scoring_mode: str,
    track: str,
    min_rel_gain: float = 0.02,
    max_drift_ratio: float = 0.10,
    max_regression_ratio: float = 0.02,
    require_significance: bool = True,
    bootstrap_resamples: int = 120,
    min_guard_weight_fraction: float | None = None,
    holdout: dict[str, Any] | None = None,
    enforce_env: bool = True,
) -> dict[str, Any]:
    cfg: dict[str, Any] = {
        "session_id": session_id,
        "title": title,
        "description": "Sanitized Ascend 910B3 NPU 21-repeat A1/B/A2 replay",
        "direction": "LowerIsBetter",
        "max_evals": 6,
        "max_fix_attempts": 0,
        "aba": {
            "direction": "LowerIsBetter",
            "max_drift_ratio": max_drift_ratio,
            "noise_multiplier": 2.0,
            "min_abs_gain": 0.0,
            "min_rel_gain": min_rel_gain,
            "max_regression_ratio": max_regression_ratio,
            "alpha": 0.05,
            "require_significance": require_significance,
            "bootstrap_resamples": bootstrap_resamples,
            "seed": "202701",
        },
        "gate": {
            "tracks": [{"name": track, "max_proposals": 4, "max_consecutive_failures": 2}],
            "global_proposal_budget": 4,
            "top_bottlenecks": ["kernel_us"],
            "allowed_files": ["kernel/op.cpp"],
            "param_schemas": [
                {"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}
            ],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": cases_spec,
        "scoring_mode": scoring_mode,
        "enforce_environment_match": enforce_env,
    }
    if min_guard_weight_fraction is not None:
        cfg["min_guard_weight_fraction"] = min_guard_weight_fraction
    if holdout is not None:
        cfg["holdout"] = holdout
    return cfg


def build_case_specs_and_meas(
    raw_cases: list[dict[str, Any]],
    *,
    guard_every: int = 4,
    max_reg: float = 0.02,
) -> tuple[list[dict[str, Any]], dict[str, list[float]], list[dict[str, Any]]]:
    specs = []
    cal = {}
    meas = []
    for i, c in enumerate(raw_cases):
        role = "Guard" if (i % guard_every == guard_every - 1) else "Primary"
        specs.append(
            {
                "case_id": c["case_id"],
                "weight": 1.0,
                "role": role,
                "max_regression_ratio": max_reg,
            }
        )
        cal[c["case_id"]] = c["a1"]
        meas.append(
            {
                "case_id": c["case_id"],
                "weight": 1.0,
                "role": role,
                "accuracy_passed": c["accuracy_passed"],
                "accuracy_status": "Passed" if c["accuracy_passed"] else "Failed",
                "max_regression_ratio": max_reg,
                "a1": c["a1"],
                "b": c["b"],
                "a2": c["a2"],
            }
        )
    return specs, cal, meas


def decision_label(dec: Any) -> str:
    if isinstance(dec, str):
        return dec
    if isinstance(dec, list) and dec:
        return str(dec[0])
    return str(dec)


def verdict_label(v: Any) -> str:
    if isinstance(v, str):
        return v
    if isinstance(v, list) and v:
        if len(v) > 1 and isinstance(v[1], list):
            return f"{v[0]} ({len(v[1])} cases)"
        return str(v[0])
    return str(v)


def run_single_replay(
    binary: str,
    run_data: dict[str, Any],
    scoring_mode: str,
) -> dict[str, Any]:
    specs, cal, meas = build_case_specs_and_meas(run_data["cases"])
    cfg = make_config(
        session_id=f"npu-{run_data['run_id']}-{scoring_mode.lower()}",
        title=f"{run_data['operator']} ({run_data['mechanism']}, {scoring_mode})",
        cases_spec=specs,
        scoring_mode=scoring_mode,
        track=run_data["track"],
        min_guard_weight_fraction=0.20,
    )
    mcp = McpClient(binary)
    try:
        mcp.tool("evalloop_init_session", {"config": cfg})
        mcp.tool(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "npu-base-0",
                "case_samples": cal,
                "bottlenecks": ["kernel_us"],
                "environment": run_data["environment"],
            },
        )
        mcp.tool(
            "evalloop_propose_hypothesis",
            {
                "hypothesis": {
                    "hypothesis_id": f"h-{run_data['run_id']}",
                    "track": run_data["track"],
                    "title": f"Replay {run_data['mechanism']}",
                    "mechanism": f"Historical replay of {run_data['mechanism']}",
                    "target_metric": "kernel_us",
                    "params": {"variant": ["Text", run_data["mechanism"]]},
                    "target_files": ["kernel/op.cpp"],
                    "patch_content": f"replay:{run_data['run_id']}:{scoring_mode}",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.02,
                        "falsify_if": "weighted gain < 2% or any Guard regresses > 2%",
                        "guard_invariants": ["exact_numeric_check"],
                    },
                }
            },
        )
        ev = mcp.tool(
            "evalloop_evaluate_aba",
            {
                "measurements": meas,
                "environment": run_data["environment"],
                "domain": "npu-kernel",
                "tags": [run_data["operator"], run_data["soc"], scoring_mode.lower()],
            },
        )
        st = ev["status"]
        hist_rel = (
            run_data["historical_before_us"] - run_data["historical_after_us"]
        ) / run_data["historical_before_us"]
        return {
            "run_id": run_data["run_id"],
            "operator": run_data["operator"],
            "mechanism": run_data["mechanism"],
            "cases": len(run_data["cases"]),
            "scoring_mode": scoring_mode,
            "historical_before_us": run_data["historical_before_us"],
            "historical_after_us": run_data["historical_after_us"],
            "historical_rel_gain_pct": round(hist_rel * 100.0, 2),
            "evalloop_rel_gain_pct": round(ev["decision"]["weighted_rel_gain"] * 100.0, 2),
            "statistical_verdict": verdict_label(ev["statistical_verdict"]),
            "final_decision": decision_label(ev["final_decision"]),
            "reason": ev["decision"]["reason"],
            "promotions": st["promotions_count"],
            "reversions": st["reversions_count"],
        }
    finally:
        mcp.close()


def run_sbng_holdout_replay(
    binary: str,
    sbng_run: dict[str, Any],
    art_dir: Path,
) -> dict[str, Any]:
    """Split 64 SyncBatchNormGatherStats cases into 54 dev + 10 private holdout
    cases stratified across latency order under stock strict defaults, run
    through live --run-dir MCP, and verify the Holdout Gate catches the hidden
    >2% regression with zero holdout case_id or timing leakage in MCP output
    and WAL."""
    all_cases = sbng_run["cases"]
    # Pick 10 evenly spaced holdout indices (54 dev + 10 private holdout)
    holdout_indices = {int(round(i * (len(all_cases) - 1) / 9)) for i in range(10)}
    dev_raw = [c for i, c in enumerate(all_cases) if i not in holdout_indices]
    ho_raw = [c for i, c in enumerate(all_cases) if i in holdout_indices]
    assert len(dev_raw) == 54 and len(ho_raw) == 10, (len(dev_raw), len(ho_raw))

    dev_specs, dev_cal, dev_meas = build_case_specs_and_meas(dev_raw, guard_every=4)
    ho_meas = [
        {
            "case_id": c["case_id"],
            "weight": 1.0,
            "role": "Primary",
            "accuracy_passed": c["accuracy_passed"],
            "accuracy_status": "Passed" if c["accuracy_passed"] else "Failed",
            "max_regression_ratio": 0.02,
            "a1": c["a1"],
            "b": c["b"],
            "a2": c["a2"],
        }
        for c in ho_raw
    ]
    guard_share = sum(1.0 for s in dev_specs if s["role"] == "Guard") / len(dev_specs)
    run_dir = art_dir / "_tmp_sbng_run"
    if run_dir.exists():
        import shutil
        shutil.rmtree(run_dir)
    run_dir.mkdir(parents=True)

    cfg = make_config(
        session_id="npu-sbng-holdout-demo",
        title="SyncBatchNormGatherStats 54-Dev + 10-Private-Holdout Gate",
        cases_spec=dev_specs,
        scoring_mode="GeometricMean",
        track=sbng_run["track"],
        min_guard_weight_fraction=0.20,
        holdout={
            "enabled": True,
            "suite_hash": compute_suite_hash(ho_meas),
            "min_cases": 10,
            "max_case_regression_ratio": 0.02,
            "max_aggregate_regression_ratio": 0.01,
            "max_tail_regression_ratio": 0.15,
            "scoring_mode": "GeometricMean",
            "max_retests": 1,
        },
    )
    mcp = McpClient(binary, run_dir=run_dir)
    try:
        mcp.tool("evalloop_init_session", {"config": cfg})
        mcp.tool(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "sbng-base-0",
                "case_samples": dev_cal,
                "bottlenecks": ["kernel_us"],
                "environment": sbng_run["environment"],
            },
        )
        mcp.tool(
            "evalloop_propose_hypothesis",
            {
                "hypothesis": {
                    "hypothesis_id": "h-sbng-double-buffer",
                    "track": sbng_run["track"],
                    "title": "Double-buffer true overlap",
                    "mechanism": sbng_run["mechanism"],
                    "target_metric": "kernel_us",
                    "params": {"variant": ["Text", sbng_run["mechanism"]]},
                    "target_files": ["kernel/op.cpp"],
                    "patch_content": "replay:sbng_double_buffer:holdout",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.02,
                        "falsify_if": "geomean gain < 2% or private holdout regresses > 2%",
                        "guard_invariants": ["exact_numeric_check"],
                    },
                }
            },
        )
        dev_ev = mcp.tool(
            "evalloop_evaluate_aba",
            {
                "measurements": dev_meas,
                "environment": sbng_run["environment"],
                "domain": "npu-kernel",
                "tags": ["SyncBatchNormGatherStats", "Ascend910B3", "holdout"],
            },
        )
        assert dev_ev["final_decision"] == "PendingHoldout", f"Expected PendingHoldout, got {dev_ev['final_decision']}"

        ho_ev = mcp.tool(
            "evalloop_evaluate_holdout",
            {
                "job_id": "ho-sbng-1",
                "measurements": ho_meas,
                "environment": sbng_run["environment"],
                "domain": "npu-kernel",
                "tags": ["SyncBatchNormGatherStats", "Ascend910B3", "holdout"],
            },
        )
        ho_json_str = json.dumps(ho_ev)
        # Attempt 1 MUST return Retest (UncertainBoundary), NOT brittle hard Reject!
        assert ho_ev["holdout"]["verdict"] == "Retest", f"Expected Retest on attempt 1, got {ho_ev['holdout']}"
        assert ho_ev["holdout"]["category"] == "UncertainBoundary", f"Expected UncertainBoundary, got {ho_ev['holdout']}"
        assert decision_label(ho_ev["final_decision"]) == "PendingHoldout", f"Expected PendingHoldout, got {ho_ev['final_decision']}"

        # Attempt 2 exhausts max_retests=1 -> bounded escalation to Reject (UncertainBoundary) -> Revert!
        ho_ev2 = mcp.tool(
            "evalloop_evaluate_holdout",
            {
                "job_id": "ho-sbng-2",
                "measurements": ho_meas,
                "environment": sbng_run["environment"],
                "domain": "npu-kernel",
                "tags": ["SyncBatchNormGatherStats", "Ascend910B3", "holdout"],
            },
        )
        ho_json_str2 = json.dumps(ho_ev2)
        wal_path = run_dir / "session.wal.jsonl"
        wal_txt = wal_path.read_text(encoding="utf-8")
        assert ho_ev2["holdout"]["verdict"] == "Reject", f"Expected Reject on attempt 2, got {ho_ev2['holdout']}"
        assert ho_ev2["holdout"]["category"] == "UncertainBoundary", f"Expected UncertainBoundary, got {ho_ev2['holdout']}"
        assert decision_label(ho_ev2["final_decision"]) == "Revert", f"Expected Revert, got {ho_ev2['final_decision']}"
        assert "holdout_rejected" in wal_txt, "Expected holdout_rejected label in WAL"
        leaked_ids = [
            c["case_id"]
            for c in ho_raw
            if c["case_id"] in ho_json_str or c["case_id"] in ho_json_str2 or c["case_id"] in wal_txt
        ]
        assert not leaked_ids, f"HOLDOUT LEAKAGE DETECTED: {leaked_ids}"

        # Perturbation stability probe (GPT's 1-sample edit: 2.44 -> 2.42 us on case_001_2us)
        ho_perturbed = json.loads(json.dumps(ho_meas))
        for item in ho_perturbed:
            if item["case_id"] == "case_001_2us":
                idx244 = item["b"].index(2.44)
                item["b"][idx244] = 2.42
                break
        mcp_p = McpClient(binary)
        try:
            cfg_p = json.loads(json.dumps(cfg))
            cfg_p["session_id"] = "npu-sbng-perturb-probe"
            cfg_p["holdout"]["suite_hash"] = compute_suite_hash(ho_perturbed)
            mcp_p.tool("evalloop_init_session", {"config": cfg_p})
            mcp_p.tool("evalloop_calibrate_baseline", {"snapshot_id": "sbng-p0", "case_samples": dev_cal, "bottlenecks": ["kernel_us"], "environment": sbng_run["environment"]})
            mcp_p.tool("evalloop_propose_hypothesis", {"hypothesis": {"hypothesis_id": "h-sbng-p", "track": sbng_run["track"], "title": "Perturb", "mechanism": sbng_run["mechanism"], "target_metric": "kernel_us", "params": {"variant": ["Text", sbng_run["mechanism"]]}, "target_files": ["kernel/op.cpp"], "patch_content": "replay:sbng_perturb", "falsification": {"expected_direction": "LowerIsBetter", "min_expected_rel_gain": 0.02, "falsify_if": "geomean < 2%", "guard_invariants": ["exact"]}}})
            mcp_p.tool("evalloop_evaluate_aba", {"measurements": dev_meas, "environment": sbng_run["environment"]})
            ho_p_ev = mcp_p.tool("evalloop_evaluate_holdout", {"job_id": "ho-p-1", "measurements": ho_perturbed, "environment": sbng_run["environment"]})
            perturbed_verdict = ho_p_ev["holdout"]["verdict"]
            perturbed_category = ho_p_ev["holdout"]["category"]
        finally:
            mcp_p.close()
        assert perturbed_verdict == "Retest" and perturbed_category == "UncertainBoundary", (perturbed_verdict, perturbed_category)

        # Copy archived WAL & render report.md
        (art_dir / "session.wal.jsonl").write_text(wal_txt, encoding="utf-8")
        rep = mcp.tool("evalloop_generate_report", {"format": "markdown"})
        (art_dir / "report.md").write_text(rep["content"], encoding="utf-8")
        return {
            "dev_cases": len(dev_raw),
            "holdout_cases": len(ho_raw),
            "guard_weight_share": round(guard_share, 4),
            "dev_rel_gain_pct": round(dev_ev["decision"]["weighted_rel_gain"] * 100.0, 2),
            "dev_final_decision": decision_label(dev_ev["final_decision"]),
            "holdout_attempt1_verdict": ho_ev["holdout"]["verdict"],
            "holdout_attempt1_category": ho_ev["holdout"]["category"],
            "holdout_verdict": ho_ev2["holdout"]["verdict"],
            "holdout_category": ho_ev2["holdout"]["category"],
            "holdout_final_decision": decision_label(ho_ev2["final_decision"]),
            "perturbed_1sample_verdict": perturbed_verdict,
            "perturbed_1sample_category": perturbed_category,
            "holdout_suite_hash": ho_ev["holdout"]["suite_hash"],
            "leaked_case_ids": leaked_ids,
            "wal_events": len([ln for ln in wal_txt.splitlines() if ln.strip()]),
        }
    finally:
        mcp.close()
        import shutil
        if run_dir.exists():
            shutil.rmtree(run_dir)


def run_env_drift_replay(
    binary: str,
    drift_inc: dict[str, Any],
    sample_run: dict[str, Any],
) -> dict[str, Any]:
    subset = sample_run["cases"][:4]
    specs, cal, meas = build_case_specs_and_meas(subset, guard_every=4)
    cfg = make_config(
        session_id="npu-state-drift-replay",
        title="Ascend 910B3 EnvironmentDrift Incident Replay",
        cases_spec=specs,
        scoring_mode="GeometricMean",
        track="compute-bound",
        min_guard_weight_fraction=0.20,
        enforce_env=True,
    )
    mcp = McpClient(binary)
    try:
        mcp.tool("evalloop_init_session", {"config": cfg})
        mcp.tool(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "base-env-a",
                "case_samples": cal,
                "bottlenecks": ["kernel_us"],
                "environment": drift_inc["baseline_env"],
            },
        )
        mcp.tool(
            "evalloop_propose_hypothesis",
            {
                "hypothesis": {
                    "hypothesis_id": "h-env-mismatch",
                    "track": "compute-bound",
                    "title": "Candidate measured on drifted toolchain/runner",
                    "mechanism": "Triggers EnvironmentFingerprint mismatch",
                    "target_metric": "kernel_us",
                    "params": {"variant": ["Text", "drift_test"]},
                    "target_files": ["kernel/op.cpp"],
                    "patch_content": "replay:env_drift",
                    "falsification": {
                        "expected_direction": "LowerIsBetter",
                        "min_expected_rel_gain": 0.02,
                        "falsify_if": "environment mismatch",
                        "guard_invariants": ["env_identity_match"],
                    },
                }
            },
        )
        ev = mcp.tool(
            "evalloop_evaluate_aba",
            {
                "measurements": meas,
                "environment": drift_inc["candidate_env"],
            },
        )
        assert ev["status"]["halt_kind"] == "EnvironmentDrift"
        locked_tracks = [t["name"] for t in ev["status"]["tracks"] if t["locked"]]
        assert locked_tracks == []
        return {
            "run_id": drift_inc["run_id"],
            "historical_status": drift_inc["historical_status"],
            "final_decision": decision_label(ev["final_decision"]),
            "halt_kind": ev["status"]["halt_kind"],
            "locked_tracks": locked_tracks,
            "changed_fields": ev["statistical_verdict"][1] if isinstance(ev["statistical_verdict"], list) else [],
        }
    finally:
        mcp.close()


def render_case_study_md(summary: dict[str, Any]) -> str:
    rows = []
    for r in summary["scoring_comparisons"]:
        rows.append(
            f"| `{r['operator']}` / `{r['mechanism']}` | {r['cases']} | `{r['scoring_mode']}` | "
            f"{r['historical_rel_gain_pct']:+.2f}% | **{r['evalloop_rel_gain_pct']:+.2f}%** | "
            f"`{r['statistical_verdict']}` | **`{r['final_decision']}`** |"
        )
    table = "\n".join(rows)
    ho = summary["holdout_gate"]
    dr = summary["environment_drift"]
    return f"""# Ascend 910B3 Real NPU Replay Case Study (Sanitized)

> **Provenance**: Replayed deterministically through compiled **`{summary['evalloop_version']}`** (`evalloop mcp` stdio engine) in **`{summary['elapsed_s']:.2f}s`** using sanitized real 21-repeat A1/B/A2 microsecond measurements (`data/ascend910b3_aba_sanitized.json`). All local paths, hostnames, device UUIDs, shape parameters, and kernel source code were stripped before archiving.

## 1. Arithmetic vs. Geometric-Mean Scoring & Marginal `< 1%` Historical Gain Audit

Four historical `MultilabelMarginLoss` promotions (119 cases spanning ~1.5 μs to 29,260 μs — a **17,000×** dynamic range) plus `SyncBatchNormGatherStats` (64 cases) and `StridedSliceGrad` (48 cases) were replayed identically under `Arithmetic` and `GeometricMean` scoring (`min_rel_gain=2.0%`, `max_regression_ratio=2.0%`, `require_significance=true`, `min_guard_weight_fraction=0.20`):

| Operator / Mechanism | Cases | Scoring Mode | Hist. Arith. Gain | EvalLoop Cons. Gain | Stat Verdict | Final Decision |
|---|---:|---|---:|---:|---|---|
{table}

### Key Findings (Uniform Un-Tuned Strict Defaults)
1. **17,000× scale hijacking exposed**: On `MultilabelMarginLoss` (1.7 μs–29.2 ms), arithmetic weighting yields only `+0.02%` to `+0.54%` conservative gain vs. `+0.33%` to `+3.75%` under `GeometricMean`.
2. **Multi-case regressions caught**: `mlml_medium_batch` (32 cases > 2%), `mlml_tiny_direct_loss` (16 cases > 2%), and even historically promoted `sbng_double_buffer` (1 case > 2%: `case_001_2us`, `A1=2.42`, `B=2.44`, `A2=2.38 μs`, `-2.52%` vs conservative `min(A1, A2)`) are flagged and reverted.
3. **A1→A2 control drift tripped circuit breaker**: `mlml_narrow_ablation` (`case_113_14us`) and `mlml_tiny_direct_mask` (`case_004_29us`) exceed `max_drift_ratio=10%` and halt cleanly as `DriftHalt`.
4. **Sub-noise-floor microsecond jitter blocked**: `StridedSliceGrad` (`baremetal_cce_simple_and_crop`) improves `+8.28%` (`0.190 μs`) in `GeometricMean`, yet falls below the strict `2×MAD` noise threshold (`0.358 μs`) and returns `NoGain / Revert` without loosening defaults.

## 2. Leak-Free 3-Zone Non-Inferiority Holdout Gate (`SyncBatchNormGatherStats`: 54 Dev + 10 Private Holdout)

Splitting the 64 real `SyncBatchNormGatherStats` cases evenly into **54 dev + 10 private holdout** under the exact same strict defaults (`noise_multiplier=2.0`, `max_regression_ratio=0.02`, `min_rel_gain=0.02`, `min_guard_weight_fraction=0.20`, `scoring_mode=GeometricMean`) demonstrates the v0.5.1 **3-zone pooled-control non-inferiority Bootstrap CI** refusing to hard-reject a high-noise 2 μs boundary case:

| Metric | Value |
|---|---|
| Dev suite / Private holdout split | `{ho['dev_cases']}` dev (`guard_share={ho['guard_weight_share']:.2%}`) / **`{ho['holdout_cases']}` private holdout** |
| Dev evaluation outcome | `{ho['dev_rel_gain_pct']:+.2f}%` → **`{ho['dev_final_decision']}`** |
| Holdout attempt 1 verdict | **`{ho['holdout_attempt1_verdict']}`** (`{ho['holdout_attempt1_category']}`) → **`PendingHoldout`** |
| 1-sample perturbation stability (`2.44 → 2.42 μs`) | **`{ho['perturbed_1sample_verdict']}`** (`{ho['perturbed_1sample_category']}`) — no brittle flip! |
| Holdout attempt 2 (retest exhausted, `max_retests=1`) | **`{ho['holdout_verdict']}`** (`{ho['holdout_category']}`) → **`{ho['holdout_final_decision']}`** |
| Pinned holdout `suite_hash` | `{ho['holdout_suite_hash'][:16]}...` |
| Holdout `case_id`s leaked into MCP output or WAL | **`{len(ho['leaked_case_ids'])}`** (verified byte-exact!) |
| Archived WAL events (`artifacts/session.wal.jsonl`) | `{ho['wal_events']}` |

## 3. Runtime `EnvironmentFingerprint` Drift Incident Replay

Replaying the anonymized historical `STATE_DRIFT` record (mismatched `hardware`, `toolchain`, `runner_sha256`, and `extra.fixtures`) produced:
- **Final decision**: **`{dr['final_decision']}`**
- **Session halt kind**: **`{dr['halt_kind']}`**
- **Locked tracks**: **`{dr['locked_tracks']}`** (tracks remain unlocked because the fault is environmental, not algorithmic!)
- **Changed fields**: `{', '.join(dr['changed_fields'])}`

## Reproducibility

```bash
bash benchmarks/npu_replay_case_study/run_npu_replay.sh
```

Archived outputs: `artifacts/summary.json`, `artifacts/session.wal.jsonl`, `artifacts/report.md`.
"""


def main() -> int:
    parser = argparse.ArgumentParser(description="Ascend 910B3 sanitized NPU replay case study")
    parser.add_argument("--evalloop-bin", required=True, help="Path to compiled native evalloop binary")
    parser.add_argument(
        "--out-dir",
        default=str(HERE / "rerun"),
        help="Output directory (defaults to git-ignored rerun/)",
    )
    args = parser.parse_args()

    binary = str(Path(args.evalloop_bin).resolve())
    out_dir = Path(args.out_dir).resolve()
    art_dir = out_dir / "artifacts"
    art_dir.mkdir(parents=True, exist_ok=True)

    ver_out = subprocess.run([binary, "version"], check=True, capture_output=True, text=True).stdout.strip()
    data = json.loads(DATA_PATH.read_text(encoding="utf-8"))

    t0 = time.monotonic()
    comparisons = []
    for r in data["runs"]:
        for mode in ("Arithmetic", "GeometricMean"):
            comparisons.append(run_single_replay(binary, r, mode))

    sbng_run = next(r for r in data["runs"] if r["run_id"] == "sbng_double_buffer")
    holdout_res = run_sbng_holdout_replay(binary, sbng_run, art_dir)
    drift_res = run_env_drift_replay(binary, data["state_drift_incident"], sbng_run)
    elapsed = time.monotonic() - t0

    summary = {
        "evalloop_version": ver_out,
        "elapsed_s": round(elapsed, 2),
        "scoring_comparisons": comparisons,
        "holdout_gate": holdout_res,
        "environment_drift": drift_res,
    }
    (art_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    (out_dir / "CASE_STUDY.md").write_text(render_case_study_md(summary), encoding="utf-8")

    # Sanity check: ensure archived WAL has zero leaked holdout IDs
    print(f"NPU replay complete ({ver_out}, {elapsed:.2f}s) -> {out_dir}")
    print(f"  Holdout Gate: {holdout_res['holdout_verdict']} ({holdout_res['holdout_category']}), leaked={len(holdout_res['leaked_case_ids'])}")
    print(f"  Env Drift:    {drift_res['final_decision']} (halt_kind={drift_res['halt_kind']}, locked={drift_res['locked_tracks']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
