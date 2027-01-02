#!/usr/bin/env python3
"""Adversarial CI contract gate for EvalLoop v0.9.1 live input consistency,
`verification_scope`, `stat_fast` mode, native MCP live provenance guards,
atomic `sdk_manifest.json` writes, and WAL-authoritative `EvalLoop.repair_manifest()`.

Covers all 18 live-input checks from the independent v0.9.0 review plus 8 additional
native/stat_fast/manifest-crash-recovery checks (26 checks total):
  01-02: Stable dataset & evaluator controls (fresh + resumed -> B reverts, A wins at 70%)
  03-04: Pre-resume dataset & evaluator mutations (blocked at resume, 0 callbacks)
  05-06: Omitted dataset_path / evaluator_path on provenance-bound resume (blocked fail-closed)
  07-10: Between-round dataset & evaluator mutations (fresh & after-resume; B would jump 40%->90%
         but is blocked, unargumented verify_provenance() returns False, export_bundle() blocked)
  11-18: Mid-callback dataset & evaluator mutations during calibrate, dev, confirm, and holdout
         (all 8 blocked before WAL settlement!)
  19:    `input_check_mode="stat_fast"` passes on unchanged inputs & catches mid-session edit
  20:    `verification_scope` explicitly distinguishes live_path_hashed vs explicit_digest vs missing
  21:    Native MCP `dataset_sha256` / `evaluator_sha256` mismatch rejected with 0 evals & 0 WAL writes
  22:    Manifest write failure (ENOSPC) right after `ProposalAdmitted` -> resume fails closed ->
         `repair_manifest()` recovers from WAL -> resume + `resume_pending()` finishes cleanly
  23:    Manifest write failure (ENOSPC) right after `PromotionApplied` -> resume fails closed ->
         `repair_manifest()` rebuilds `best-2` from WAL -> resume recovers Clean at `best-2`
  24:    Complete `sdk_manifest.json` deletion -> `repair_manifest()` reconstructs full session from WAL
  25:    `repair_manifest()` refuses tampered artifact or tampered dataset (cannot launder tampering)
  26:    Atomic `_save_manifest()` preserves prior valid `sdk_manifest.json` on mid-write `OSError`
"""

from __future__ import annotations

import argparse
import errno
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parents[1]
SDK_SRC = REPO_ROOT / "sdk" / "python"
if str(SDK_SRC) not in sys.path:
    sys.path.insert(0, str(SDK_SRC))

from evalloop_sdk import (  # noqa: E402
    Candidate,
    EvalLoop,
    EvalLoopMcpClient,
    EvalLoopProtocolError,
    EvalLoopStateError,
    EvalObservation,
    Objective,
    PairedBinary,
    SessionProvenanceSpec,
    sha256_file,
)
import evalloop_sdk.loop as sdk_loop_mod  # noqa: E402


def _setup_winner_flip_fixture(root: Path) -> dict[str, Any]:
    """Build the exact GPT v0.9.0 winner-flip scenario:
    - Original data/evaluator: base=50%, A=70%, B=40% (A wins, B reverts)
    - Mutated data OR mutated evaluator: base=50%, A=70%, B=90% (B would steal win if unchecked!)
    """
    root.mkdir(parents=True, exist_ok=True)
    ds_file = root / "dataset.json"
    ev_file = root / "evaluator.py"
    art_base = root / "base.json"
    art_a = root / "cand_a.json"
    art_b = root / "cand_b.json"
    art_c = root / "cand_c.json"

    ds_orig = json.dumps({"version": "v1", "b_bonus": 0}, sort_keys=True) + "\n"
    ds_mut = json.dumps({"version": "v2-refreshed", "b_bonus": 500}, sort_keys=True) + "\n"
    ev_orig = "B_SHIFT = 0\n"
    ev_mut = "B_SHIFT = 500\n"

    ds_file.write_text(ds_orig, encoding="utf-8")
    ev_file.write_text(ev_orig, encoding="utf-8")
    art_base.write_text('{"id": "base", "base_hits": 500}\n', encoding="utf-8")
    art_a.write_text('{"id": "A", "base_hits": 700}\n', encoding="utf-8")
    art_b.write_text('{"id": "B", "base_hits": 400}\n', encoding="utf-8")
    art_c.write_text('{"id": "C", "base_hits": 900}\n', encoding="utf-8")

    cands = {
        "base": Candidate.from_path("base", art_base),
        "A": Candidate.from_path("A", art_a),
        "B": Candidate.from_path("B", art_b),
        "C": Candidate.from_path("C", art_c),
    }

    def read_hits(cand: Candidate) -> int:
        obj = json.loads(Path(cand.payload).read_text(encoding="utf-8"))
        hits = int(obj["base_hits"])
        if obj["id"] == "B":
            ds_obj = json.loads(ds_file.read_text(encoding="utf-8"))
            hits += int(ds_obj["b_bonus"])
            ev_txt = ev_file.read_text(encoding="utf-8")
            if "B_SHIFT = 500" in ev_txt:
                hits += 500
        return min(hits, 1000)

    def make_eval(on_call: Any = None) -> tuple[Any, list[tuple[str, str, str]]]:
        trace: list[tuple[str, str, str]] = []

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            trace.append((split, ref.id, cand.id))
            if on_call is not None:
                on_call(split, ref.id, cand.id)
            rh = read_hits(ref)
            ch = read_hits(cand)
            if split == "calibrate":
                return EvalObservation(metrics={"exact": rh / 1000.0})
            return EvalObservation(
                metrics={
                    "exact": PairedBinary.from_outcomes(
                        [i < rh for i in range(1000)],
                        [i < ch for i in range(1000)],
                    )
                },
                accuracy_passed=True,
            )

        return evaluate, trace

    return {
        "ds_file": ds_file,
        "ev_file": ev_file,
        "ds_orig": ds_orig,
        "ds_mut": ds_mut,
        "ev_orig": ev_orig,
        "ev_mut": ev_mut,
        "cands": cands,
        "make_eval": make_eval,
        "art_paths": {"base": art_base, "A": art_a, "B": art_b, "C": art_c},
    }


def run_gate(binary: str) -> None:
    passed: list[str] = []

    def ok(name: str) -> None:
        passed.append(name)
        print(f"  {name}: PASS")

    with tempfile.TemporaryDirectory(prefix="evalloop_v091_gate_") as tmp:
        root = Path(tmp)

        # === 01-02: Stable controls (fresh & resumed -> B reverts, A stays winner at 70%) ===
        for idx, tag in enumerate(("01_stable_fresh_control", "02_stable_resumed_control")):
            fx = _setup_winner_flip_fixture(root / tag)
            ev_cb, _ = fx["make_eval"]()
            prov = SessionProvenanceSpec.from_paths(dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
            rdir = root / tag / "run"
            with EvalLoop(
                baseline=fx["cands"]["base"],
                evaluate=ev_cb,
                objectives=Objective("exact", modality="paired_binary"),
                holdout=True,
                session_provenance=prov,
                run_dir=rdir,
                binary=binary,
            ) as loop:
                assert loop.evaluate(fx["cands"]["A"]).decision == "Promote"
                if idx == 0:
                    assert loop.evaluate(fx["cands"]["B"]).decision == "Revert"
                    assert loop.best_candidate_id == "A"
            if idx == 1:
                with EvalLoop.resume(
                    rdir,
                    candidates_by_id=fx["cands"],
                    evaluate=ev_cb,
                    dataset_path=fx["ds_file"],
                    evaluator_path=fx["ev_file"],
                    binary=binary,
                ) as restored:
                    assert restored.recovery_outcome == "Clean"
                    assert restored.evaluate(fx["cands"]["B"]).decision == "Revert"
                    assert restored.best_candidate_id == "A"
            ok(tag)

        # === 03-04: Pre-resume dataset & evaluator mutations blocked at resume ===
        for tag, which in (("03_pre_resume_dataset_mutated", "ds"), ("04_pre_resume_evaluator_mutated", "ev")):
            fx = _setup_winner_flip_fixture(root / tag)
            ev_cb, _ = fx["make_eval"]()
            prov = SessionProvenanceSpec.from_paths(dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
            rdir = root / tag / "run"
            with EvalLoop(
                baseline=fx["cands"]["base"],
                evaluate=ev_cb,
                objectives=Objective("exact", modality="paired_binary"),
                holdout=True,
                session_provenance=prov,
                run_dir=rdir,
                binary=binary,
            ) as loop:
                assert loop.evaluate(fx["cands"]["A"]).decision == "Promote"
            if which == "ds":
                fx["ds_file"].write_text(fx["ds_mut"], encoding="utf-8")
            else:
                fx["ev_file"].write_text(fx["ev_mut"], encoding="utf-8")
            ev_cb2, trace2 = fx["make_eval"]()
            try:
                EvalLoop.resume(
                    rdir,
                    candidates_by_id=fx["cands"],
                    evaluate=ev_cb2,
                    dataset_path=fx["ds_file"],
                    evaluator_path=fx["ev_file"],
                    binary=binary,
                )
                raise AssertionError(f"Expected pre-resume {which} mutation to fail")
            except EvalLoopStateError:
                pass
            assert trace2 == []
            ok(tag)

        # === 05-06: Omitted dataset_path / evaluator_path on provenance-bound resume ===
        for tag, pass_ds, pass_ev in (
            ("05_resume_omitted_both_paths_blocked", False, False),
            ("06_resume_omitted_one_path_blocked", True, False),
        ):
            fx = _setup_winner_flip_fixture(root / tag)
            ev_cb, _ = fx["make_eval"]()
            prov = SessionProvenanceSpec.from_paths(dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
            rdir = root / tag / "run"
            with EvalLoop(
                baseline=fx["cands"]["base"],
                evaluate=ev_cb,
                objectives=Objective("exact", modality="paired_binary"),
                session_provenance=prov,
                run_dir=rdir,
                binary=binary,
            ) as loop:
                assert loop.evaluate(fx["cands"]["A"]).decision == "Promote"
            fx["ds_file"].write_text(fx["ds_mut"], encoding="utf-8")
            try:
                EvalLoop.resume(
                    rdir,
                    candidates_by_id=fx["cands"],
                    evaluate=ev_cb,
                    dataset_path=fx["ds_file"] if pass_ds else None,
                    evaluator_path=fx["ev_file"] if pass_ev else None,
                    binary=binary,
                )
                raise AssertionError("Expected omitted provenance path on resume to fail closed")
            except EvalLoopStateError:
                pass
            ok(tag)

        # === 07-10: Between-round mutations (fresh & resumed, dataset & evaluator) ===
        for tag, after_resume, which in (
            ("07_between_round_fresh_dataset_flip_blocked", False, "ds"),
            ("08_between_round_fresh_evaluator_flip_blocked", False, "ev"),
            ("09_between_round_resumed_dataset_flip_blocked", True, "ds"),
            ("10_between_round_resumed_evaluator_flip_blocked", True, "ev"),
        ):
            fx = _setup_winner_flip_fixture(root / tag)
            ev_cb, _ = fx["make_eval"]()
            prov = SessionProvenanceSpec.from_paths(dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
            rdir = root / tag / "run"
            with EvalLoop(
                baseline=fx["cands"]["base"],
                evaluate=ev_cb,
                objectives=Objective("exact", modality="paired_binary"),
                holdout=True,
                session_provenance=prov,
                run_dir=rdir,
                binary=binary,
            ) as loop:
                assert loop.evaluate(fx["cands"]["A"]).decision == "Promote"
                if not after_resume:
                    if which == "ds":
                        fx["ds_file"].write_text(fx["ds_mut"], encoding="utf-8")
                    else:
                        fx["ev_file"].write_text(fx["ev_mut"], encoding="utf-8")
                    # Unargumented verify_provenance MUST immediately report verified=False
                    vp = loop.verify_provenance()
                    assert vp["verified"] is False and vp["provenance_matched"] is False
                    # Evaluating B (which would now score 90%!) MUST be blocked before calling evaluate
                    try:
                        loop.evaluate(fx["cands"]["B"])
                        raise AssertionError("Expected evaluate(B) after mid-session mutation to fail")
                    except EvalLoopStateError:
                        pass
                    # export_bundle MUST also refuse mutated inputs
                    try:
                        loop.export_bundle(root / tag / "bundle", dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
                        raise AssertionError("Expected export_bundle() after mid-session mutation to fail")
                    except EvalLoopStateError:
                        pass
                    assert loop.best_candidate_id == "A"
            if after_resume:
                ev_cb2, trace2 = fx["make_eval"]()
                with EvalLoop.resume(
                    rdir,
                    candidates_by_id=fx["cands"],
                    evaluate=ev_cb2,
                    dataset_path=fx["ds_file"],
                    evaluator_path=fx["ev_file"],
                    binary=binary,
                ) as restored:
                    if which == "ds":
                        fx["ds_file"].write_text(fx["ds_mut"], encoding="utf-8")
                    else:
                        fx["ev_file"].write_text(fx["ev_mut"], encoding="utf-8")
                    vp = restored.verify_provenance()
                    assert vp["verified"] is False and vp["provenance_matched"] is False
                    try:
                        restored.evaluate(fx["cands"]["B"])
                        raise AssertionError("Expected evaluate(B) after post-resume mutation to fail")
                    except EvalLoopStateError:
                        pass
                    assert trace2 == []
                    assert restored.best_candidate_id == "A"
            ok(tag)

        # === 11-18: Mid-callback mutations during calibrate, dev, confirm, holdout (dataset & evaluator) ===
        mid_cases = [
            ("11_mid_calibrate_dataset_blocked", "calibrate", "ds"),
            ("12_mid_calibrate_evaluator_blocked", "calibrate", "ev"),
            ("13_mid_dev_dataset_blocked", "dev", "ds"),
            ("14_mid_dev_evaluator_blocked", "dev", "ev"),
            ("15_mid_confirm_dataset_blocked", "confirm", "ds"),
            ("16_mid_confirm_evaluator_blocked", "confirm", "ev"),
            ("17_mid_holdout_dataset_blocked", "holdout", "ds"),
            ("18_mid_holdout_evaluator_blocked", "holdout", "ev"),
        ]
        for tag, stage, which in mid_cases:
            fx = _setup_winner_flip_fixture(root / tag)
            dev_calls = {"n": 0}

            def mutate_now() -> None:
                if which == "ds":
                    fx["ds_file"].write_text(fx["ds_mut"], encoding="utf-8")
                else:
                    fx["ev_file"].write_text(fx["ev_mut"], encoding="utf-8")

            def hook(split: str, _ref: str, cand: str) -> None:
                if stage == "calibrate" and split == "calibrate":
                    mutate_now()
                elif stage == "dev" and split == "dev" and cand == "C":
                    mutate_now()
                elif stage == "confirm" and split == "dev" and cand == "C":
                    dev_calls["n"] += 1
                    if dev_calls["n"] == 2:
                        mutate_now()
                elif stage == "holdout" and split == "holdout" and cand == "C":
                    mutate_now()

            ev_cb, _ = fx["make_eval"](on_call=hook)
            prov = SessionProvenanceSpec.from_paths(dataset_path=fx["ds_file"], evaluator_path=fx["ev_file"])
            rdir = root / tag / "run"

            if stage == "calibrate":
                try:
                    EvalLoop(
                        baseline=fx["cands"]["base"],
                        evaluate=ev_cb,
                        objectives=Objective("exact", modality="paired_binary"),
                        session_provenance=prov,
                        run_dir=rdir,
                        binary=binary,
                    )
                    raise AssertionError("Expected mid-calibrate mutation to block calibration")
                except EvalLoopStateError:
                    pass
            else:
                with EvalLoop(
                    baseline=fx["cands"]["base"],
                    evaluate=ev_cb,
                    objectives=Objective("exact", modality="paired_binary"),
                    require_confirmation=(stage == "confirm"),
                    holdout=(stage == "holdout"),
                    session_provenance=prov,
                    run_dir=rdir,
                    binary=binary,
                ) as loop:
                    if stage == "confirm":
                        o_dev = loop.evaluate(fx["cands"]["C"])
                        assert o_dev.decision == "PendingConfirmation"
                        try:
                            loop.confirm()
                            raise AssertionError("Expected mid-confirm mutation to block settlement")
                        except EvalLoopStateError:
                            pass
                    else:
                        try:
                            loop.evaluate(fx["cands"]["C"])
                            raise AssertionError(f"Expected mid-{stage} mutation to block settlement")
                        except EvalLoopStateError:
                            pass
                    assert loop.best_candidate_id == "base"
                    assert loop.status()["promotions_count"] == 0
            ok(tag)

        # === 19: `input_check_mode="stat_fast"` passes unchanged & blocks modified ===
        fx19 = _setup_winner_flip_fixture(root / "19_stat_fast")
        ev19, _ = fx19["make_eval"]()
        prov19 = SessionProvenanceSpec.from_paths(dataset_path=fx19["ds_file"], evaluator_path=fx19["ev_file"])
        with EvalLoop(
            baseline=fx19["cands"]["base"],
            evaluate=ev19,
            objectives=Objective("exact", modality="paired_binary"),
            session_provenance=prov19,
            input_check_mode="stat_fast",
            run_dir=root / "19_stat_fast" / "run",
            binary=binary,
        ) as loop19:
            assert loop19.evaluate(fx19["cands"]["A"]).decision == "Promote"
            fx19["ds_file"].write_text(fx19["ds_mut"], encoding="utf-8")
            try:
                loop19.evaluate(fx19["cands"]["B"])
                raise AssertionError("Expected stat_fast mode to detect dataset edit")
            except EvalLoopStateError:
                pass
        ok("19_input_check_mode_stat_fast")

        # === 20: `verification_scope` transparency ===
        fx20 = _setup_winner_flip_fixture(root / "20_scope")
        ev20, _ = fx20["make_eval"]()
        prov20 = SessionProvenanceSpec.from_paths(dataset_path=fx20["ds_file"], evaluator_path=fx20["ev_file"])
        with EvalLoop(
            baseline=fx20["cands"]["base"],
            evaluate=ev20,
            objectives=Objective("exact", modality="paired_binary"),
            session_provenance=prov20,
            run_dir=root / "20_scope" / "run",
            binary=binary,
        ) as loop20:
            vp_live = loop20.verify_provenance()
            assert vp_live["verification_scope"] == {
                "dataset": "live_path_hashed",
                "evaluator": "live_path_hashed",
                "artifacts": "live_hashed",
            }
            vp_exp = loop20.verify_provenance(
                expected_dataset_sha256=prov20.dataset_sha256,
                expected_evaluator_sha256=prov20.evaluator_sha256,
            )
            assert vp_exp["verification_scope"] == {
                "dataset": "explicit_digest",
                "evaluator": "explicit_digest",
                "artifacts": "live_hashed",
            }
            # Deleting bound dataset file makes unargumented verify_provenance return verified=False safely
            fx20["ds_file"].unlink()
            vp_del = loop20.verify_provenance()
            assert vp_del["verified"] is False
            assert vp_del["verification_scope"]["dataset"] == "live_path_missing"
        ok("20_verification_scope_live_explicit_and_missing")

        # === 21: Native MCP live dataset_sha256 / evaluator_sha256 mismatch rejected zero-cost ===
        rdir21 = root / "21_native_mcp_live"
        ds_sha = "sha256:" + "1" * 64
        ev_sha = "sha256:" + "2" * 64
        bad_sha = "sha256:" + "9" * 64
        v0_sha = "sha256:" + "a" * 64
        c1_sha = "sha256:" + "b" * 64
        cfg21 = {
            "session_id": "v091-native-live",
            "title": "Native Live Input Guard",
            "description": "v0.9.1 native live input guard",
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
            "metrics": [{
                "metric_id": "hit",
                "unit": "ratio",
                "direction": "HigherIsBetter",
                "role": "Objective",
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.02,
                "modality": "PairedBinary",
                "sample_unit": "per_row",
            }],
            "comparison_mode": "ChainedBest",
            "require_baseline_snapshot_id": True,
            "provenance": {
                "dataset_id": "ds",
                "dataset_sha256": ds_sha,
                "evaluator_id": "ev",
                "evaluator_sha256": ev_sha,
            },
            "require_artifact_digests": True,
        }
        with EvalLoopMcpClient(binary, run_dir=rdir21) as cli:
            cli.call_tool("evalloop_init_session", {"config": cfg21})
            # Bad dataset_sha256 on calibrate rejected
            try:
                cli.call_tool("evalloop_calibrate_baseline", {
                    "snapshot_id": "v0",
                    "case_samples": {"hit": [0.5] * 6},
                    "bottlenecks": ["hit"],
                    "artifact_digest": {"artifact_id": "v0", "content_sha256": v0_sha},
                    "dataset_sha256": bad_sha,
                    "evaluator_sha256": ev_sha,
                })
                raise AssertionError("Expected bad dataset_sha256 on calibrate to fail")
            except EvalLoopProtocolError:
                pass
            cli.call_tool("evalloop_calibrate_baseline", {
                "snapshot_id": "v0",
                "case_samples": {"hit": [0.5] * 6},
                "bottlenecks": ["hit"],
                "artifact_digest": {"artifact_id": "v0", "content_sha256": v0_sha},
                "dataset_sha256": ds_sha,
                "evaluator_sha256": ev_sha,
            })
            hyp = {
                "hypothesis_id": "c1",
                "track": "algo",
                "title": "c1",
                "mechanism": "test",
                "target_metric": "hit",
                "params": {"variant": ["Text", "c1"]},
                "target_files": ["candidate"],
                "patch_content": "c1",
                "falsification": {
                    "expected_direction": "HigherIsBetter",
                    "min_expected_rel_gain": 0.02,
                    "falsify_if": "no gain",
                    "guard_invariants": ["hit"],
                },
            }
            cli.call_tool("evalloop_propose_hypothesis", {
                "hypothesis": hyp,
                "artifact_digest": {"artifact_id": "c1", "content_sha256": c1_sha},
                "dataset_sha256": ds_sha,
                "evaluator_sha256": ev_sha,
            })
            st0 = cli.call_tool("evalloop_get_status", {})["status"]
            try:
                cli.call_tool("evalloop_evaluate_multi_objective", {
                    "job_id": "j1",
                    "baseline_snapshot_id": "v0",
                    "baseline_artifact_sha256": v0_sha,
                    "candidate_artifact_sha256": c1_sha,
                    "dataset_sha256": ds_sha,
                    "evaluator_sha256": bad_sha,
                    "accuracy_status": "Passed",
                    "measurements": [],
                    "paired_binary_measurements": [{
                        "metric_id": "hit",
                        "counts": {"both_pass": 490, "base_only_pass": 10, "cand_only_pass": 220, "both_fail": 280},
                    }],
                })
                raise AssertionError("Expected bad evaluator_sha256 on evaluate to fail")
            except EvalLoopProtocolError:
                pass
            st1 = cli.call_tool("evalloop_get_status", {})["status"]
            assert st1["evals_used"] == st0["evals_used"]
            assert st1["wal_entries"] == st0["wal_entries"]
        ok("21_native_mcp_live_provenance_zero_cost")

        # === 22: Manifest write failure (ENOSPC) right after ProposalAdmitted -> repair_manifest -> resume_pending ===
        fx22 = _setup_winner_flip_fixture(root / "22_manifest_lag_admit")
        ev22, _ = fx22["make_eval"]()
        prov22 = SessionProvenanceSpec.from_paths(dataset_path=fx22["ds_file"], evaluator_path=fx22["ev_file"])
        rdir22 = root / "22_manifest_lag_admit" / "run"
        orig_atomic = sdk_loop_mod._atomic_write_json
        with EvalLoop(
            baseline=fx22["cands"]["base"],
            evaluate=ev22,
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov22,
            run_dir=rdir22,
            binary=binary,
        ) as loop22:
            assert loop22.evaluate(fx22["cands"]["A"]).decision == "Promote"
            # Simulate ENOSPC on the next _save_manifest right after ProposalAdmitted for C!
            with patch.object(sdk_loop_mod, "_atomic_write_json", side_effect=OSError(errno.ENOSPC, "No space left")):
                try:
                    loop22.evaluate(fx22["cands"]["C"])
                    raise AssertionError("Expected ENOSPC on manifest write")
                except OSError as exc:
                    assert exc.errno == errno.ENOSPC
        # Resume MUST fail closed because sdk_manifest.json lags behind WAL (WAL has PendingCandidate C)
        try:
            EvalLoop.resume(
                rdir22,
                candidates_by_id=fx22["cands"],
                evaluate=ev22,
                dataset_path=fx22["ds_file"],
                evaluator_path=fx22["ev_file"],
                binary=binary,
            )
            raise AssertionError("Expected resume to fail closed on lagging manifest after ProposalAdmitted")
        except EvalLoopStateError:
            pass
        # Controlled repair_manifest rebuilds manifest strictly from WAL & verified artifacts
        rep22 = EvalLoop.repair_manifest(
            rdir22,
            candidates_by_id=fx22["cands"],
            dataset_path=fx22["ds_file"],
            evaluator_path=fx22["ev_file"],
            binary=binary,
        )
        assert rep22["repaired"] is True and rep22["pending_candidate_id"] == "C" and rep22["pending_phase"] == "PendingCandidate"
        with EvalLoop.resume(
            rdir22,
            candidates_by_id=fx22["cands"],
            evaluate=ev22,
            dataset_path=fx22["ds_file"],
            evaluator_path=fx22["ev_file"],
            binary=binary,
        ) as restored22:
            assert restored22.recovery_outcome == "Clean"
            assert restored22.phase == "PendingCandidate"
            out_c = restored22.resume_pending()
            assert out_c.decision == "Promote"
            assert restored22.best_snapshot_id == "best-2"
            assert restored22.best_candidate_id == "C"
            assert abs((restored22.status()["best_metric"] or 0.0) - 0.90) < 1e-6
        ok("22_manifest_lag_after_proposal_admitted_repair_and_resume")

        # === 23: Manifest write failure (ENOSPC) right after PromotionApplied -> repair_manifest -> Clean best-2 ===
        fx23 = _setup_winner_flip_fixture(root / "23_manifest_lag_promote")
        ev23, _ = fx23["make_eval"]()
        prov23 = SessionProvenanceSpec.from_paths(dataset_path=fx23["ds_file"], evaluator_path=fx23["ev_file"])
        rdir23 = root / "23_manifest_lag_promote" / "run"
        save_calls = {"n": 0}

        def fail_on_final_promotion_save(path: Path, payload: Any) -> None:
            save_calls["n"] += 1
            if payload.get("snapshot_to_candidate", {}).get("best-2") == "C":
                raise OSError(errno.ENOSPC, "No space left after PromotionApplied")
            orig_atomic(path, payload)

        with EvalLoop(
            baseline=fx23["cands"]["base"],
            evaluate=ev23,
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov23,
            run_dir=rdir23,
            binary=binary,
        ) as loop23:
            assert loop23.evaluate(fx23["cands"]["A"]).decision == "Promote"
            with patch.object(sdk_loop_mod, "_atomic_write_json", side_effect=fail_on_final_promotion_save):
                try:
                    loop23.evaluate(fx23["cands"]["C"])
                    raise AssertionError("Expected ENOSPC after PromotionApplied")
                except OSError as exc:
                    assert exc.errno == errno.ENOSPC
        # Resume MUST fail closed because sdk_manifest.json lacks best-2
        try:
            EvalLoop.resume(
                rdir23,
                candidates_by_id=fx23["cands"],
                evaluate=ev23,
                dataset_path=fx23["ds_file"],
                evaluator_path=fx23["ev_file"],
                binary=binary,
            )
            raise AssertionError("Expected resume to fail closed on lagging manifest after PromotionApplied")
        except EvalLoopStateError:
            pass
        rep23 = EvalLoop.repair_manifest(
            rdir23,
            candidates_by_id=fx23["cands"],
            dataset_path=fx23["ds_file"],
            evaluator_path=fx23["ev_file"],
            binary=binary,
        )
        assert rep23["repaired"] is True and rep23["best_snapshot_id"] == "best-2" and rep23["pending_candidate_id"] is None
        with EvalLoop.resume(
            rdir23,
            candidates_by_id=fx23["cands"],
            evaluate=ev23,
            dataset_path=fx23["ds_file"],
            evaluator_path=fx23["ev_file"],
            binary=binary,
        ) as restored23:
            assert restored23.recovery_outcome == "Clean"
            assert restored23.best_snapshot_id == "best-2"
            assert restored23.best_candidate_id == "C"
            assert abs((restored23.status()["best_metric"] or 0.0) - 0.90) < 1e-6
        ok("23_manifest_lag_after_promotion_applied_repair_and_resume")

        # === 24: Complete deletion of sdk_manifest.json -> repair_manifest rebuilds from WAL ===
        (rdir23 / "sdk_manifest.json").unlink()
        rep24 = EvalLoop.repair_manifest(
            rdir23,
            candidates_by_id=fx23["cands"],
            dataset_path=fx23["ds_file"],
            evaluator_path=fx23["ev_file"],
            binary=binary,
        )
        assert rep24["repaired"] is True and rep24["best_snapshot_id"] == "best-2"
        with EvalLoop.resume(
            rdir23,
            candidates_by_id=fx23["cands"],
            evaluate=ev23,
            dataset_path=fx23["ds_file"],
            evaluator_path=fx23["ev_file"],
            binary=binary,
        ) as restored24:
            assert restored24.recovery_outcome == "Clean" and restored24.best_candidate_id == "C"
        ok("24_deleted_manifest_rebuilt_from_wal")

        # === 25: repair_manifest refuses tampered artifact or tampered dataset ===
        tampered_c_path = root / "23_manifest_lag_promote" / "tampered_c.json"
        tampered_c_path.write_text('{"id": "C", "base_hits": 100}\n', encoding="utf-8")
        bad_cands = dict(fx23["cands"])
        bad_cands["C"] = Candidate.from_path("C", tampered_c_path)
        try:
            EvalLoop.repair_manifest(
                rdir23,
                candidates_by_id=bad_cands,
                dataset_path=fx23["ds_file"],
                evaluator_path=fx23["ev_file"],
                binary=binary,
            )
            raise AssertionError("Expected repair_manifest to reject tampered artifact C")
        except EvalLoopStateError:
            pass
        fx23["ds_file"].write_text(fx23["ds_mut"], encoding="utf-8")
        try:
            EvalLoop.repair_manifest(
                rdir23,
                candidates_by_id=fx23["cands"],
                dataset_path=fx23["ds_file"],
                evaluator_path=fx23["ev_file"],
                binary=binary,
            )
            raise AssertionError("Expected repair_manifest to reject tampered dataset")
        except EvalLoopStateError:
            pass
        ok("25_repair_manifest_rejects_tampered_artifact_and_dataset")

        # === 26: Atomic _atomic_write_json preserves prior file on mid-write os.replace failure ===
        target_json = root / "atomic_test.json"
        orig_atomic(target_json, {"ok": True, "v": 1})
        before_sha = sha256_file(target_json)
        with patch("os.replace", side_effect=OSError(errno.ENOSPC, "replace failed")):
            try:
                orig_atomic(target_json, {"ok": False, "v": 2})
                raise AssertionError("Expected os.replace failure")
            except OSError:
                pass
        assert sha256_file(target_json) == before_sha
        assert json.loads(target_json.read_text(encoding="utf-8")) == {"ok": True, "v": 1}
        leftover_tmps = list(root.glob(".atomic_test.json.*.tmp"))
        assert leftover_tmps == []
        ok("26_atomic_manifest_preserves_prior_file_and_cleans_tmp")

    print(f"Live input consistency & manifest recovery contract gate ({len(passed)}/{len(passed)}) PASSED!")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Run EvalLoop v0.9.1 live input consistency & manifest recovery CI contract gate."
    )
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
