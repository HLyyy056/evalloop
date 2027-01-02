#!/usr/bin/env python3
"""Adversarial CI contract gate for EvalLoop v0.9.0 WAL-chained provenance,
ArtifactDigest enforcement, CLI/MCP `verify-provenance`, and cross-machine
portable verification bundles."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
SDK_SRC = REPO_ROOT / "sdk" / "python"
EXAMPLES_DIR = REPO_ROOT / "examples"
for p in (SDK_SRC, EXAMPLES_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from evalloop_sdk import (  # noqa: E402
    Candidate,
    Constraint,
    EvalLoop,
    EvalLoopMcpClient,
    EvalLoopProtocolError,
    EvalLoopStateError,
    Objective,
    PairedBinary,
    SessionProvenanceSpec,
    sha256_file,
    sha256_tree,
)
import sdk_cross_machine_demo as xdemo  # noqa: E402


def _make_native_config(
    *,
    session_id: str,
    dataset_sha: str,
    evaluator_sha: str,
    require_digests: bool = True,
    holdout: bool = True,
) -> dict[str, Any]:
    cfg: dict[str, Any] = {
        "session_id": session_id,
        "title": "Native Provenance Contract",
        "description": "v0.9.0 provenance enforcement contract test",
        "direction": "HigherIsBetter",
        "max_evals": 10,
        "max_fix_attempts": 0,
        "aba": {
            "direction": "HigherIsBetter",
            "max_drift_ratio": 0.08,
            "noise_multiplier": 2.0,
            "min_abs_gain": 0.0,
            "min_rel_gain": 0.02,
            "max_regression_ratio": 0.02,
            "alpha": 0.05,
            "require_significance": True,
            "bootstrap_resamples": 200,
            "seed": "20270901",
            "warmup_drop": 0,
            "min_samples_per_window": 3,
        },
        "gate": {
            "tracks": [{"name": "algo", "max_proposals": 10, "max_consecutive_failures": 5}],
            "global_proposal_budget": 10,
            "top_bottlenecks": ["hit"],
            "allowed_files": ["candidate"],
            "param_schemas": [{"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}],
            "strict_params": False,
            "permanent_blacklist": [],
        },
        "cases": [{"case_id": "hit", "weight": 1.0, "role": "Primary", "max_regression_ratio": 0.02}],
        "metrics": [
            {
                "metric_id": "hit",
                "unit": "ratio",
                "direction": "HigherIsBetter",
                "role": "Objective",
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.02,
                "modality": "PairedBinary",
                "sample_unit": "per_row",
            }
        ],
        "comparison_mode": "ChainedBest",
        "require_baseline_snapshot_id": True,
        "provenance": {
            "dataset_id": "prov-ds",
            "dataset_sha256": dataset_sha,
            "evaluator_id": "prov-eval",
            "evaluator_sha256": evaluator_sha,
        },
        "require_artifact_digests": require_digests,
    }
    if holdout:
        cfg["holdout"] = {
            "enabled": True,
            "min_cases": 1,
            "max_case_regression_ratio": 0.02,
            "max_aggregate_regression_ratio": 0.02,
            "max_tail_regression_ratio": 0.25,
            "scoring_mode": "GeometricMean",
            "max_retests": 1,
        }
    return cfg


def _make_hyp(hid: str) -> dict[str, Any]:
    return {
        "hypothesis_id": hid,
        "track": "algo",
        "title": hid,
        "mechanism": "provenance gate test",
        "target_metric": "hit",
        "params": {"variant": ["Text", hid]},
        "target_files": ["candidate"],
        "patch_content": hid,
        "falsification": {
            "expected_direction": "HigherIsBetter",
            "min_expected_rel_gain": 0.02,
            "falsify_if": "no gain",
            "guard_invariants": ["hit"],
        },
    }


def run_gate(binary: str) -> None:
    passed: list[str] = []

    def ok(name: str) -> None:
        passed.append(name)
        print(f"  {name}: PASS")

    with tempfile.TemporaryDirectory(prefix="evalloop_prov_gate_") as tmp:
        root = Path(tmp)

        # === PART 1: Native Engine / MCP / CLI Provenance & ArtifactDigest Enforcement ===
        rdir = root / "native_mcp"
        ds_sha = "sha256:" + "1" * 64
        ev_sha = "sha256:" + "2" * 64
        v0_sha = "sha256:" + "a" * 64
        c1_sha = "sha256:" + "b" * 64
        fake_sha = "sha256:" + "f" * 64

        with EvalLoopMcpClient(binary, run_dir=rdir) as cli:
            cli.call_tool(
                "evalloop_init_session",
                {
                    "config": _make_native_config(
                        session_id="native-prov-1",
                        dataset_sha=ds_sha,
                        evaluator_sha=ev_sha,
                    )
                },
            )

            # 01: Missing artifact_digest on calibrate_baseline rejected
            try:
                cli.call_tool(
                    "evalloop_calibrate_baseline",
                    {"snapshot_id": "v0", "case_samples": {"hit": [0.5] * 6}, "bottlenecks": ["hit"]},
                )
                raise AssertionError("Expected missing baseline artifact_digest to fail")
            except EvalLoopProtocolError:
                pass
            ok("01_native_require_baseline_digest")

            cli.call_tool(
                "evalloop_calibrate_baseline",
                {
                    "snapshot_id": "v0",
                    "case_samples": {"hit": [0.5] * 6},
                    "bottlenecks": ["hit"],
                    "artifact_digest": {"artifact_id": "v0", "content_sha256": v0_sha},
                },
            )

            # 02: Missing artifact_digest on propose_hypothesis rejected
            try:
                cli.call_tool("evalloop_propose_hypothesis", {"hypothesis": _make_hyp("c1")})
                raise AssertionError("Expected missing candidate artifact_digest to fail")
            except EvalLoopProtocolError:
                pass
            ok("02_native_require_proposal_digest")

            cli.call_tool(
                "evalloop_propose_hypothesis",
                {
                    "hypothesis": _make_hyp("c1"),
                    "artifact_digest": {"artifact_id": "c1", "content_sha256": c1_sha},
                },
            )

            pb_win = [
                {
                    "metric_id": "hit",
                    "counts": {"both_pass": 490, "base_only_pass": 10, "cand_only_pass": 220, "both_fail": 280},
                    "min_coverage": 1.0,
                }
            ]

            st_before = cli.call_tool("evalloop_get_status", {})["status"]
            evals_before = st_before["evals_used"]
            wal_before = st_before["wal_entries"]

            # 03: Wrong baseline_artifact_sha256 rejected with 0 evals consumed & 0 WAL entries appended
            try:
                cli.call_tool(
                    "evalloop_evaluate_multi_objective",
                    {
                        "job_id": "j-bad-base",
                        "baseline_snapshot_id": "v0",
                        "baseline_artifact_sha256": fake_sha,
                        "candidate_artifact_sha256": c1_sha,
                        "accuracy_status": "Passed",
                        "measurements": [],
                        "paired_binary_measurements": pb_win,
                    },
                )
                raise AssertionError("Expected wrong baseline_artifact_sha256 to fail")
            except EvalLoopProtocolError:
                pass
            st_after_03 = cli.call_tool("evalloop_get_status", {})["status"]
            assert st_after_03["evals_used"] == evals_before
            assert st_after_03["wal_entries"] == wal_before
            ok("03_native_reject_wrong_baseline_digest_zero_cost")

            # 04: Wrong candidate_artifact_sha256 rejected with 0 evals consumed & 0 WAL entries appended
            try:
                cli.call_tool(
                    "evalloop_evaluate_multi_objective",
                    {
                        "job_id": "j-bad-cand",
                        "baseline_snapshot_id": "v0",
                        "baseline_artifact_sha256": v0_sha,
                        "candidate_artifact_sha256": fake_sha,
                        "accuracy_status": "Passed",
                        "measurements": [],
                        "paired_binary_measurements": pb_win,
                    },
                )
                raise AssertionError("Expected wrong candidate_artifact_sha256 to fail")
            except EvalLoopProtocolError:
                pass
            st_after_04 = cli.call_tool("evalloop_get_status", {})["status"]
            assert st_after_04["evals_used"] == evals_before
            assert st_after_04["wal_entries"] == wal_before
            ok("04_native_reject_wrong_candidate_digest_zero_cost")

            # Valid dev evaluation enters AwaitingHoldout
            dev_ok = cli.call_tool(
                "evalloop_evaluate_multi_objective",
                {
                    "job_id": "j-dev-1",
                    "baseline_snapshot_id": "v0",
                    "baseline_artifact_sha256": v0_sha,
                    "candidate_artifact_sha256": c1_sha,
                    "accuracy_status": "Passed",
                    "measurements": [],
                    "paired_binary_measurements": pb_win,
                },
            )
            assert dev_ok["final_decision"] == "PendingHoldout"

            # 05: Wrong candidate_artifact_sha256 on holdout settlement rejected; stays AwaitingHoldout
            ho_cases = [
                {
                    "case_id": "priv_ho",
                    "weight": 1.0,
                    "accuracy_status": "Passed",
                    "measurements": [],
                    "paired_binary_measurements": pb_win,
                }
            ]
            try:
                cli.call_tool(
                    "evalloop_evaluate_multi_objective_holdout",
                    {
                        "job_id": "j-ho-bad",
                        "baseline_snapshot_id": "v0",
                        "baseline_artifact_sha256": v0_sha,
                        "candidate_artifact_sha256": fake_sha,
                        "cases": ho_cases,
                    },
                )
                raise AssertionError("Expected wrong candidate_artifact_sha256 on holdout to fail")
            except EvalLoopProtocolError:
                pass
            assert cli.call_tool("evalloop_get_status", {})["status"]["phase"][0] == "AwaitingHoldout"
            ok("05_native_reject_wrong_holdout_candidate_digest")

            # 06: Read-only evalloop_verify_provenance positive & negative checks (before & after promotion)
            vp_ok = cli.call_tool(
                "evalloop_verify_provenance",
                {
                    "expected_dataset_sha256": ds_sha,
                    "expected_evaluator_sha256": ev_sha,
                    "supplied_artifacts": {"v0": v0_sha, "c1": c1_sha},
                    "require_active_artifacts": True,
                },
            )
            assert vp_ok["verified"] is True, vp_ok
            vp_miss = cli.call_tool(
                "evalloop_verify_provenance",
                {
                    "expected_dataset_sha256": ds_sha,
                    "expected_evaluator_sha256": ev_sha,
                    "supplied_artifacts": {"v0": v0_sha},
                    "require_active_artifacts": True,
                },
            )
            assert vp_miss["verified"] is False and vp_miss["missing_artifacts"]
            vp_bad_ds = cli.call_tool(
                "evalloop_verify_provenance",
                {
                    "expected_dataset_sha256": fake_sha,
                    "expected_evaluator_sha256": ev_sha,
                    "supplied_artifacts": {"v0": v0_sha, "c1": c1_sha},
                    "require_active_artifacts": True,
                },
            )
            assert vp_bad_ds["verified"] is False and vp_bad_ds["provenance_matched"] is False
            ok("06_native_mcp_verify_provenance_pos_neg")

            # Settle holdout cleanly -> promotes best-1 with c1's ArtifactDigest in WAL
            ho_ok = cli.call_tool(
                "evalloop_evaluate_multi_objective_holdout",
                {
                    "job_id": "j-ho-1",
                    "baseline_snapshot_id": "v0",
                    "baseline_artifact_sha256": v0_sha,
                    "candidate_artifact_sha256": c1_sha,
                    "cases": ho_cases,
                },
            )
            assert ho_ok["holdout"]["final_decision"] == "Promote"
            assert ho_ok["status"]["snapshot_artifact_digests"]["best-1"]["content_sha256"] == c1_sha

        # 07: Native CLI `evalloop verify-provenance` positive & negative exit codes
        arts_json = root / "native_arts.json"
        arts_json.write_text(json.dumps({"v0": v0_sha, "best-1": c1_sha}), encoding="utf-8")
        p_ok = subprocess.run(
            [
                binary,
                "verify-provenance",
                "--run-dir",
                str(rdir),
                "--dataset-sha256",
                ds_sha,
                "--evaluator-sha256",
                ev_sha,
                "--artifacts-json",
                str(arts_json),
                "--require-active",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        assert json.loads(p_ok.stdout)["verified"] is True

        p_ok_files = subprocess.run(
            [
                binary,
                "verify-provenance",
                "--config",
                str(rdir / "config.json"),
                "--wal",
                str(rdir / "session.wal.jsonl"),
                "--dataset-sha256",
                ds_sha,
                "--evaluator-sha256",
                ev_sha,
                "--artifacts-json",
                str(arts_json),
                "--require-active",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        assert json.loads(p_ok_files.stdout)["verified"] is True

        p_bad_ev = subprocess.run(
            [
                binary,
                "verify-provenance",
                "--run-dir",
                str(rdir),
                "--dataset-sha256",
                ds_sha,
                "--evaluator-sha256",
                fake_sha,
                "--artifacts-json",
                str(arts_json),
                "--require-active",
            ],
            capture_output=True,
            text=True,
        )
        assert p_bad_ev.returncode != 0

        # Missing session.wal.jsonl must fail
        no_wal = root / "no_wal_dir"
        no_wal.mkdir()
        shutil.copy2(rdir / "config.json", no_wal / "config.json")
        p_nowal = subprocess.run(
            [binary, "verify-provenance", "--run-dir", str(no_wal)],
            capture_output=True,
            text=True,
        )
        assert p_nowal.returncode != 0

        # Torn/corrupted WAL must fail strictly
        torn_dir = root / "torn_wal_dir"
        shutil.copytree(rdir, torn_dir)
        wal_f = torn_dir / "session.wal.jsonl"
        wal_f.write_text(wal_f.read_text(encoding="utf-8") + '{"seq":99,"broken":', encoding="utf-8")
        p_torn = subprocess.run(
            [binary, "verify-provenance", "--run-dir", str(torn_dir)],
            capture_output=True,
            text=True,
        )
        assert p_torn.returncode != 0
        ok("07_native_cli_verify_provenance_exit_codes_and_torn_wal")

        # === PART 2: Real External-Artifact Cross-Machine Parity + 9 Tamper Attacks ===
        # Build Track A (uninterrupted) and Track B (exported mid-session in AwaitingHoldout)
        host_a = root / "x_track_a"
        ds_a, ev_a, arts_a = xdemo.write_workspace_assets(host_a)
        cands_a = xdemo.make_candidates(arts_a)
        eval_a, _ = xdemo.make_evaluate_callback(ds_a, ev_a, force_c3_retest_once=False)
        prov_a = SessionProvenanceSpec.from_paths(
            dataset_path=ds_a,
            evaluator_path=ev_a,
            dataset_id="catalog-norm-v1",
            evaluator_id="catalog-eval-v1",
        )
        with EvalLoop(
            baseline=cands_a["v0_raw"],
            evaluate=eval_a,
            objectives=Objective("exact_match", direction="higher", modality="paired_binary", min_rel_gain=0.05),
            constraints=[Constraint.hard("rule_bytes", max_value=2048.0, stat="max", modality="deterministic_scalar")],
            mode="chained_best",
            holdout=True,
            session_provenance=prov_a,
            require_artifact_digests=True,
            run_dir=host_a / "run",
            session_id="gate-track-a",
            binary=binary,
        ) as loop_a:
            for cid in ("c1_bloated_lookup", "c2_case_trim", "c3_space_punct", "c4_units_synonyms"):
                loop_a.evaluate(cands_a[cid])
            st_a = loop_a.status()
            md_a = loop_a.report(format="markdown")
            html_a = loop_a.report(format="html")
        assert "Provenance & WAL-Bound Artifact Digests" in md_a
        assert "Provenance &amp; WAL-Bound Artifact Digests" in html_a

        host_b_src = root / "x_machine_a_deleted"
        ds_b1, ev_b1, arts_b1 = xdemo.write_workspace_assets(host_b_src)
        cands_b1 = xdemo.make_candidates(arts_b1)
        eval_b1, _ = xdemo.make_evaluate_callback(ds_b1, ev_b1, force_c3_retest_once=True)
        prov_b1 = SessionProvenanceSpec.from_paths(
            dataset_path=ds_b1,
            evaluator_path=ev_b1,
            dataset_id="catalog-norm-v1",
            evaluator_id="catalog-eval-v1",
        )
        golden_bundle = root / "golden_bundle"
        with EvalLoop(
            baseline=cands_b1["v0_raw"],
            evaluate=eval_b1,
            objectives=Objective("exact_match", direction="higher", modality="paired_binary", min_rel_gain=0.05),
            constraints=[Constraint.hard("rule_bytes", max_value=2048.0, stat="max", modality="deterministic_scalar")],
            mode="chained_best",
            holdout=True,
            holdout_max_retests=1,
            session_provenance=prov_b1,
            require_artifact_digests=True,
            run_dir=host_b_src / "run",
            session_id="gate-track-b",
            binary=binary,
        ) as loop_b1:
            assert loop_b1.evaluate(cands_b1["c1_bloated_lookup"]).decision == "Revert"
            assert loop_b1.evaluate(cands_b1["c2_case_trim"]).decision == "Promote"
            assert loop_b1.evaluate(cands_b1["c3_space_punct"]).decision == "PendingHoldout"
            loop_b1.export_bundle(
                golden_bundle,
                artifacts_by_id={
                    "v0_raw": arts_b1["v0_raw"],
                    "c2_case_trim": arts_b1["c2_case_trim"],
                    "c3_space_punct": arts_b1["c3_space_punct"],
                    "c4_units_synonyms": arts_b1["c4_units_synonyms"],
                },
                dataset_path=ds_b1,
                evaluator_path=ev_b1,
            )

        # Completely delete Machine A workspace before any Machine B checks!
        shutil.rmtree(host_b_src)

        def clone_bundle(tag: str) -> tuple[Path, Path, Path, dict[str, Path]]:
            dst = root / f"machine_b_{tag}"
            shutil.copytree(golden_bundle, dst)
            b_ds = dst / "dataset" / "dataset"
            b_ev = dst / "evaluator" / "evaluator.py"
            b_arts = {
                cid: dst / "artifacts" / cid / f"{cid}.json"
                for cid in ("v0_raw", "c2_case_trim", "c3_space_punct", "c4_units_synonyms")
            }
            return dst, b_ds, b_ev, b_arts

        # 08: Tamper 1 — Missing previous winner artifact (`c2_case_trim` / `best-1`)
        b_dir, b_ds, b_ev, b_arts = clone_bundle("missing_winner")
        eval_cb, trace = xdemo.make_evaluate_callback(b_ds, b_ev)
        cands_miss = xdemo.make_candidates({k: v for k, v in b_arts.items() if k != "c2_case_trim"})
        try:
            EvalLoop.resume(b_dir, candidates_by_id=cands_miss, evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected missing winner artifact to fail resume")
        except EvalLoopStateError:
            pass
        assert trace == []
        ok("08_xmachine_missing_winner_blocked")

        # 09: Tamper 2 — 1-byte edit to winner artifact file
        b_dir, b_ds, b_ev, b_arts = clone_bundle("tamper_winner")
        b_arts["c2_case_trim"].write_text(b_arts["c2_case_trim"].read_text(encoding="utf-8") + " ", encoding="utf-8")
        assert EvalLoop.verify_bundle(b_dir, binary=binary)["verified"] is False
        eval_cb, trace = xdemo.make_evaluate_callback(b_ds, b_ev)
        try:
            EvalLoop.resume(b_dir, candidates_by_id=xdemo.make_candidates(b_arts), evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected 1-byte edited winner artifact to fail resume")
        except EvalLoopStateError:
            pass
        assert trace == []
        ok("09_xmachine_tampered_winner_file_blocked")

        # 10: Tamper 3 — Forged sdk_manifest.json candidate_digests matching tampered file -> WAL STILL catches it!
        man_p = b_dir / "sdk_manifest.json"
        man = json.loads(man_p.read_text(encoding="utf-8"))
        man["candidate_digests"]["c2_case_trim"] = sha256_file(b_arts["c2_case_trim"])
        man_p.write_text(json.dumps(man, indent=2), encoding="utf-8")
        try:
            EvalLoop.resume(b_dir, candidates_by_id=xdemo.make_candidates(b_arts), evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected forged sdk_manifest.json candidate_digests to be rejected by MoonBit WAL")
        except EvalLoopStateError:
            pass
        assert trace == []
        ok("10_xmachine_forged_sdk_manifest_digests_caught_by_wal")

        # 11: Tamper 4 — Tampered dataset/dev.jsonl AND forged sdk_manifest.json config.provenance -> SessionInit WAL catches it!
        b_dir, b_ds, b_ev, b_arts = clone_bundle("tamper_dataset")
        dev_f = b_ds / "dev.jsonl"
        dev_f.write_text(dev_f.read_text(encoding="utf-8") + "\n", encoding="utf-8")
        assert EvalLoop.verify_bundle(b_dir, binary=binary)["verified"] is False
        eval_cb, trace = xdemo.make_evaluate_callback(b_ds, b_ev)
        try:
            EvalLoop.resume(b_dir, candidates_by_id=xdemo.make_candidates(b_arts), evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected tampered dataset to fail resume")
        except EvalLoopStateError:
            pass
        # Now forge sdk_manifest.json config.provenance to match tampered dataset
        man_p = b_dir / "sdk_manifest.json"
        man = json.loads(man_p.read_text(encoding="utf-8"))
        man["config"]["provenance"]["dataset_sha256"] = sha256_tree(b_ds)
        man_p.write_text(json.dumps(man, indent=2), encoding="utf-8")
        try:
            EvalLoop.resume(b_dir, candidates_by_id=xdemo.make_candidates(b_arts), evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected forged sdk_manifest.json config.provenance to fail SessionInit WAL hash")
        except (EvalLoopStateError, EvalLoopProtocolError):
            pass
        assert trace == []
        ok("11_xmachine_tampered_dataset_and_forged_config_caught_by_wal")

        # 12: Tamper 5 — 1-line edit to evaluator.py
        b_dir, b_ds, b_ev, b_arts = clone_bundle("tamper_evaluator")
        b_ev.write_text(b_ev.read_text(encoding="utf-8") + "\n# tampered\n", encoding="utf-8")
        assert EvalLoop.verify_bundle(b_dir, binary=binary)["verified"] is False
        eval_cb, trace = xdemo.make_evaluate_callback(b_ds, b_ev)
        try:
            EvalLoop.resume(b_dir, candidates_by_id=xdemo.make_candidates(b_arts), evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary)
            raise AssertionError("Expected tampered evaluator.py to fail resume")
        except EvalLoopStateError:
            pass
        assert trace == []
        ok("12_xmachine_tampered_evaluator_blocked")

        # 13: Tamper 6 — Stripped bundle_manifest provenance & path traversal rel_path
        b_dir, _, _, _ = clone_bundle("strip_bman")
        bman_p = b_dir / "bundle_manifest.json"
        bman = json.loads(bman_p.read_text(encoding="utf-8"))
        bman["bundled_evaluator"] = None
        bman_p.write_text(json.dumps(bman, indent=2), encoding="utf-8")
        assert EvalLoop.verify_bundle(b_dir, binary=binary)["verified"] is False

        bman["bundled_evaluator"] = {"rel_path": "../../etc/hosts"}
        bman_p.write_text(json.dumps(bman, indent=2), encoding="utf-8")
        try:
            EvalLoop.verify_bundle(b_dir, binary=binary)
            raise AssertionError("Expected path traversal rel_path in bundle_manifest.json to fail")
        except EvalLoopStateError:
            pass
        ok("13_xmachine_bundle_manifest_strip_and_path_traversal_blocked")

        # 14: Tamper 7 — Live in-place disk edit to pending candidate AFTER resume, BEFORE retest_holdout()
        b_dir, b_ds, b_ev, b_arts = clone_bundle("live_disk_mutate")
        eval_cb, trace = xdemo.make_evaluate_callback(b_ds, b_ev)
        cands_live = xdemo.make_candidates(b_arts)
        with EvalLoop.resume(b_dir, candidates_by_id=cands_live, evaluate=eval_cb, dataset_path=b_ds, evaluator_path=b_ev, binary=binary) as loop_live:
            # Tamper Attack 8: wrong candidate object passed to retest_holdout()
            try:
                loop_live.retest_holdout(cands_live["c4_units_synonyms"])
                raise AssertionError("Expected wrong candidate on retest_holdout to fail")
            except EvalLoopStateError:
                pass
            assert trace == []

            # Mutate c3_space_punct.json on disk AFTER resume -> live hash catches it BEFORE evaluate!
            b_arts["c3_space_punct"].write_text(
                b_arts["c3_space_punct"].read_text(encoding="utf-8") + " ",
                encoding="utf-8",
            )
            try:
                loop_live.retest_holdout()
                raise AssertionError("Expected in-place disk mutation of pending candidate to fail")
            except EvalLoopStateError:
                pass
            assert trace == []
        ok("14_xmachine_wrong_holdout_cand_and_live_disk_mutation_blocked")

        # 15: Genuine Machine B independent verification (SDK + CLI) + full resume parity with Track A
        b_dir, b_ds, b_ev, b_arts = clone_bundle("clean_parity")
        vb = EvalLoop.verify_bundle(b_dir, binary=binary)
        assert vb["verified"] is True and vb["recovery_outcome"] == "Clean" and vb["phase"] == "AwaitingHoldout"

        cli_map = root / "clean_b_arts.json"
        cli_map.write_text(json.dumps({k: sha256_file(v) for k, v in b_arts.items()}), encoding="utf-8")
        cli_res = subprocess.run(
            [
                binary,
                "verify-provenance",
                "--run-dir",
                str(b_dir),
                "--dataset-sha256",
                sha256_tree(b_ds),
                "--evaluator-sha256",
                sha256_file(b_ev),
                "--artifacts-json",
                str(cli_map),
                "--require-active",
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        assert json.loads(cli_res.stdout)["verified"] is True

        eval_b2, _ = xdemo.make_evaluate_callback(b_ds, b_ev)
        cands_b2 = xdemo.make_candidates(b_arts)
        with EvalLoop.resume(b_dir, candidates_by_id=cands_b2, evaluate=eval_b2, dataset_path=b_ds, evaluator_path=b_ev, binary=binary) as loop_b2:
            assert loop_b2.recovery_outcome == "Clean"
            o3 = loop_b2.retest_holdout()
            o4 = loop_b2.evaluate(cands_b2["c4_units_synonyms"])
            assert o3.decision == "Promote" and o4.decision == "Promote"
            st_b = loop_b2.status()
            md_b = loop_b2.report(format="markdown")

        assert st_b["best_snapshot_id"] == st_a["best_snapshot_id"] == "best-3"
        assert abs(st_b["best_metric"] - st_a["best_metric"]) < 1e-9
        assert abs(st_b["last_raw_best_metric"] - st_a["last_raw_best_metric"]) < 1e-9
        assert st_b["snapshot_artifact_digests"] == st_a["snapshot_artifact_digests"]
        assert "Provenance & WAL-Bound Artifact Digests" in md_b
        ok("15_xmachine_clean_verify_resume_and_exact_parity")

    print(f"Provenance & cross-machine verification contract gate ({len(passed)}/{len(passed)}) PASSED!")


def main() -> None:
    parser = argparse.ArgumentParser(description="Run EvalLoop v0.9.0 provenance & cross-machine contract gate.")
    parser.add_argument(
        "--binary",
        default=os.environ.get(
            "EVALLOOP_BIN",
            str(REPO_ROOT / "_build" / "native" / "release" / "build" / "cmd" / "evalloop" / "evalloop.exe"),
        ),
        help="Path to compiled native evalloop binary",
    )
    args = parser.parse_args()
    run_gate(args.binary)


if __name__ == "__main__":
    main()
