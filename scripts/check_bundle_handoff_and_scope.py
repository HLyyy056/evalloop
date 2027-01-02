#!/usr/bin/env python3
"""Adversarial CI contract gate for EvalLoop v0.9.3 bundle handoff consistency
and truthful per-artifact `verification_scope` reporting (25 checks total).

Covers all 21 checks from the independent v0.9.1 review plus 4 extra checks:
  01-09: Bundle export & handoff consistency:
    01: Normal clean handoff bundle (verified=True, sdk_manifest_consistent=True, resume OK)
    02: Open session after ProposalAdmitted ENOSPC lag -> export_bundle() fails closed
    03: Copied bundle with ProposalAdmitted manifest lag -> verify_bundle(strict)=False +
        repair_recommended=True -> repair_manifest() -> verify_bundle=True & resume OK
    04: Copied bundle with PromotionApplied manifest lag -> verify_bundle(strict)=False +
        repair_recommended=True -> repair_manifest() -> verify_bundle=True & resume=best-2
    05: Copied bundle with CandidateReverted manifest lag -> verify_bundle(strict)=False +
        repair_recommended=True -> repair_manifest() -> verify_bundle=True & resume=Ready(A)
    06: Bundle with unparseable sdk_manifest.json -> verify_bundle(strict)=False +
        repair_recommended=True -> repair_manifest() -> verify_bundle=True & resume OK
    07: Bundle missing sdk_manifest.json under default require_sdk_manifest=True -> verified=False
    08: Pure-native WAL+config bundle (no sdk_manifest.json) under require_sdk_manifest=False ->
        verified=True, wal_and_artifacts_verified=True, sdk_manifest_consistent=False
    09: Active AwaitingConfirmation & AwaitingHoldout consistent bundles -> verified=True & resume OK
  10-25: Truthful `verification_scope` & `artifact_verification_origins` across all 3 APIs:
    10-15: `verify_provenance()` (real Path, explicit sha256 string, Candidate(digest=...),
           fingerprint_fn, mixed Path + explicit string, empty {} + require_active_artifacts=False)
    16-22: `verify_bundle()` (bundled files, explicit Path map, explicit sha256 strings,
           Candidate(digest=...), fingerprint_fn, mixed, empty {} + require_active_artifacts=False)
    23-25: `repair_manifest()` (Candidate.from_path live_hashed, Candidate(digest=...) explicit_digest,
           fingerprint_fn custom_fingerprint + mixed Candidate.from_path + Candidate(digest=...))
"""

from __future__ import annotations

import argparse
import errno
import json
import os
import shutil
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
    EvalLoopStateError,
    EvalObservation,
    Objective,
    PairedBinary,
    SessionProvenanceSpec,
    sha256_file,
)
import evalloop_sdk.loop as sdk_loop_mod  # noqa: E402


def _setup_fixture(root: Path) -> dict[str, Any]:
    root.mkdir(parents=True, exist_ok=True)
    ds_file = root / "dataset.json"
    ev_file = root / "evaluator.py"
    art_base = root / "base.json"
    art_a = root / "cand_a.json"
    art_b = root / "cand_b.json"
    art_c = root / "cand_c.json"

    ds_file.write_text('{"split": "v1"}\n', encoding="utf-8")
    ev_file.write_text("EVAL = 1\n", encoding="utf-8")
    art_base.write_text('{"hits": 500}\n', encoding="utf-8")
    art_a.write_text('{"hits": 700}\n', encoding="utf-8")
    art_b.write_text('{"hits": 400}\n', encoding="utf-8")
    art_c.write_text('{"hits": 900}\n', encoding="utf-8")

    arts = {"base": art_base, "A": art_a, "B": art_b, "C": art_c}
    cands = {k: Candidate.from_path(k, p) for k, p in arts.items()}

    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        rh = json.loads(Path(ref.payload).read_text(encoding="utf-8"))["hits"]
        ch = json.loads(Path(cand.payload).read_text(encoding="utf-8"))["hits"]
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

    return {
        "ds_file": ds_file,
        "ev_file": ev_file,
        "arts": arts,
        "cands": cands,
        "evaluate": evaluate,
    }


def _copy_raw_handoff_dir(src_run: Path, dst_bundle: Path, fx: dict[str, Any]) -> None:
    """Simulate copying a raw run_dir + assets across hosts (bypassing export_bundle pre-check)."""
    dst_bundle.mkdir(parents=True, exist_ok=True)
    for fname in ("session.wal.jsonl", "config.json", "sdk_manifest.json"):
        p = src_run / fname
        if p.exists():
            shutil.copy2(p, dst_bundle / fname)
    bundled_arts: dict[str, dict[str, str]] = {}
    for cid, ap in fx["arts"].items():
        rel = f"artifacts/{cid}/{ap.name}"
        dst = dst_bundle / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ap, dst)
        bundled_arts[cid] = {"rel_path": rel, "content_sha256": sha256_file(dst)}
    ds_rel = f"dataset/{fx['ds_file'].name}"
    ev_rel = f"evaluator/{fx['ev_file'].name}"
    (dst_bundle / ds_rel).parent.mkdir(parents=True, exist_ok=True)
    (dst_bundle / ev_rel).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(fx["ds_file"], dst_bundle / ds_rel)
    shutil.copy2(fx["ev_file"], dst_bundle / ev_rel)
    bman = {
        "bundle_version": "0.9.3",
        "wal_sha256": sha256_file(dst_bundle / "session.wal.jsonl"),
        "bundled_dataset": {"rel_path": ds_rel, "dataset_sha256": sha256_file(dst_bundle / ds_rel)},
        "bundled_evaluator": {"rel_path": ev_rel, "evaluator_sha256": sha256_file(dst_bundle / ev_rel)},
        "bundled_artifacts": bundled_arts,
    }
    (dst_bundle / "bundle_manifest.json").write_text(json.dumps(bman, indent=2) + "\n", encoding="utf-8")


def run_gate(binary: str) -> None:
    passed: list[str] = []
    orig_atomic = sdk_loop_mod._atomic_write_json

    def ok(name: str) -> None:
        passed.append(name)
        print(f"  {name}: PASS")

    with tempfile.TemporaryDirectory(prefix="evalloop_v092_gate_") as tmp:
        root = Path(tmp)

        # === 01: Clean normal handoff bundle ===
        fx1 = _setup_fixture(root / "01_clean")
        prov1 = SessionProvenanceSpec.from_paths(dataset_path=fx1["ds_file"], evaluator_path=fx1["ev_file"])
        r1 = root / "01_clean" / "run"
        b1 = root / "01_clean" / "bundle"
        with EvalLoop(
            baseline=fx1["cands"]["base"],
            evaluate=fx1["evaluate"],
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov1,
            run_dir=r1,
            binary=binary,
        ) as loop1:
            assert loop1.evaluate(fx1["cands"]["A"]).decision == "Promote"
            loop1.export_bundle(b1, artifacts_by_id=fx1["arts"], dataset_path=fx1["ds_file"], evaluator_path=fx1["ev_file"])
        vb1 = EvalLoop.verify_bundle(b1, binary=binary)
        assert vb1["verified"] is True
        assert vb1["wal_and_artifacts_verified"] is True
        assert vb1["sdk_manifest_consistent"] is True
        assert vb1["sdk_manifest_issues"] == []
        assert vb1["repair_recommended"] is False
        with EvalLoop.resume(
            b1,
            candidates_by_id=fx1["cands"],
            evaluate=fx1["evaluate"],
            dataset_path=b1 / "dataset" / "dataset.json",
            evaluator_path=b1 / "evaluator" / "evaluator.py",
            binary=binary,
        ) as res1:
            assert res1.recovery_outcome == "Clean" and res1.best_candidate_id == "A"
        ok("01_clean_bundle_export_verify_and_resume")

        # === 02 & 03: ProposalAdmitted ENOSPC lag blocks export_bundle & flagged by verify_bundle ===
        fx2 = _setup_fixture(root / "02_admit_lag")
        prov2 = SessionProvenanceSpec.from_paths(dataset_path=fx2["ds_file"], evaluator_path=fx2["ev_file"])
        r2 = root / "02_admit_lag" / "run"
        with EvalLoop(
            baseline=fx2["cands"]["base"],
            evaluate=fx2["evaluate"],
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov2,
            run_dir=r2,
            binary=binary,
        ) as loop2:
            assert loop2.evaluate(fx2["cands"]["A"]).decision == "Promote"
            with patch.object(sdk_loop_mod, "_atomic_write_json", side_effect=OSError(errno.ENOSPC, "disk full")):
                try:
                    loop2.evaluate(fx2["cands"]["C"])
                    raise AssertionError("Expected ENOSPC")
                except OSError:
                    pass
            # 02: export_bundle() refuses to emit broken handoff bundle while manifest lags WAL
            try:
                loop2.export_bundle(
                    root / "02_admit_lag" / "blocked_bundle",
                    artifacts_by_id=fx2["arts"],
                    dataset_path=fx2["ds_file"],
                    evaluator_path=fx2["ev_file"],
                )
                raise AssertionError("Expected export_bundle() to fail closed on lagging sdk_manifest.json")
            except EvalLoopStateError:
                pass
        ok("02_export_bundle_blocks_lagging_manifest_at_source")

        # 03: Raw-copied handoff bundle with ProposalAdmitted lag -> verify_bundle flags repair_recommended
        b3 = root / "02_admit_lag" / "raw_copied_bundle"
        _copy_raw_handoff_dir(r2, b3, fx2)
        vb3 = EvalLoop.verify_bundle(b3, binary=binary)
        assert vb3["verified"] is False
        assert vb3["wal_and_artifacts_verified"] is True
        assert vb3["sdk_manifest_consistent"] is False
        assert vb3["repair_recommended"] is True
        rep3 = EvalLoop.repair_manifest(
            b3,
            candidates_by_id=fx2["cands"],
            dataset_path=b3 / "dataset" / "dataset.json",
            evaluator_path=b3 / "evaluator" / "evaluator.py",
            binary=binary,
        )
        assert rep3["repaired"] is True and rep3["pending_candidate_id"] == "C"
        vb3_ok = EvalLoop.verify_bundle(b3, binary=binary)
        assert vb3_ok["verified"] is True and vb3_ok["sdk_manifest_consistent"] is True and vb3_ok["repair_recommended"] is False
        with EvalLoop.resume(
            b3,
            candidates_by_id=fx2["cands"],
            evaluate=fx2["evaluate"],
            dataset_path=b3 / "dataset" / "dataset.json",
            evaluator_path=b3 / "evaluator" / "evaluator.py",
            binary=binary,
        ) as res3:
            assert res3.resume_pending().decision == "Promote"
            assert res3.best_candidate_id == "C"
        ok("03_verify_bundle_detects_proposal_admitted_lag_and_repairs")

        # === 04: PromotionApplied manifest lag ===
        fx4 = _setup_fixture(root / "04_promote_lag")
        prov4 = SessionProvenanceSpec.from_paths(dataset_path=fx4["ds_file"], evaluator_path=fx4["ev_file"])
        r4 = root / "04_promote_lag" / "run"

        def fail_promote(path: Path, payload: Any) -> None:
            if payload.get("snapshot_to_candidate", {}).get("best-2") == "C":
                raise OSError(errno.ENOSPC, "disk full on promote")
            orig_atomic(path, payload)

        with EvalLoop(
            baseline=fx4["cands"]["base"],
            evaluate=fx4["evaluate"],
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov4,
            run_dir=r4,
            binary=binary,
        ) as loop4:
            assert loop4.evaluate(fx4["cands"]["A"]).decision == "Promote"
            with patch.object(sdk_loop_mod, "_atomic_write_json", side_effect=fail_promote):
                try:
                    loop4.evaluate(fx4["cands"]["C"])
                    raise AssertionError("Expected ENOSPC on promote")
                except OSError:
                    pass
        b4 = root / "04_promote_lag" / "bundle"
        _copy_raw_handoff_dir(r4, b4, fx4)
        vb4 = EvalLoop.verify_bundle(b4, binary=binary)
        assert vb4["verified"] is False and vb4["wal_and_artifacts_verified"] is True and vb4["sdk_manifest_consistent"] is False and vb4["repair_recommended"] is True
        EvalLoop.repair_manifest(
            b4,
            candidates_by_id=fx4["cands"],
            dataset_path=b4 / "dataset" / "dataset.json",
            evaluator_path=b4 / "evaluator" / "evaluator.py",
            binary=binary,
        )
        assert EvalLoop.verify_bundle(b4, binary=binary)["verified"] is True
        with EvalLoop.resume(
            b4,
            candidates_by_id=fx4["cands"],
            evaluate=fx4["evaluate"],
            dataset_path=b4 / "dataset" / "dataset.json",
            evaluator_path=b4 / "evaluator" / "evaluator.py",
            binary=binary,
        ) as res4:
            assert res4.best_snapshot_id == "best-2" and res4.best_candidate_id == "C"
        ok("04_verify_bundle_detects_promotion_applied_lag_and_repairs")

        # === 05: CandidateReverted manifest lag (manifest still records pending B) ===
        fx5 = _setup_fixture(root / "05_revert_lag")
        prov5 = SessionProvenanceSpec.from_paths(dataset_path=fx5["ds_file"], evaluator_path=fx5["ev_file"])
        r5 = root / "05_revert_lag" / "run"

        def fail_after_b_revert(path: Path, payload: Any) -> None:
            if payload.get("pending_candidate_id") is None and "B" in (payload.get("candidate_digests") or {}):
                raise OSError(errno.ENOSPC, "disk full on B revert")
            orig_atomic(path, payload)

        with EvalLoop(
            baseline=fx5["cands"]["base"],
            evaluate=fx5["evaluate"],
            objectives=Objective("exact", modality="paired_binary"),
            holdout=True,
            session_provenance=prov5,
            run_dir=r5,
            binary=binary,
        ) as loop5:
            assert loop5.evaluate(fx5["cands"]["A"]).decision == "Promote"
            with patch.object(sdk_loop_mod, "_atomic_write_json", side_effect=fail_after_b_revert):
                try:
                    loop5.evaluate(fx5["cands"]["B"])
                    raise AssertionError("Expected ENOSPC on B revert")
                except OSError:
                    pass
        b5 = root / "05_revert_lag" / "bundle"
        _copy_raw_handoff_dir(r5, b5, fx5)
        vb5 = EvalLoop.verify_bundle(b5, binary=binary)
        assert vb5["verified"] is False and vb5["wal_and_artifacts_verified"] is True and vb5["sdk_manifest_consistent"] is False and vb5["repair_recommended"] is True
        EvalLoop.repair_manifest(
            b5,
            candidates_by_id=fx5["cands"],
            dataset_path=b5 / "dataset" / "dataset.json",
            evaluator_path=b5 / "evaluator" / "evaluator.py",
            binary=binary,
        )
        assert EvalLoop.verify_bundle(b5, binary=binary)["verified"] is True
        with EvalLoop.resume(
            b5,
            candidates_by_id=fx5["cands"],
            evaluate=fx5["evaluate"],
            dataset_path=b5 / "dataset" / "dataset.json",
            evaluator_path=b5 / "evaluator" / "evaluator.py",
            binary=binary,
        ) as res5:
            assert res5.phase == "Ready" and res5.best_candidate_id == "A"
        ok("05_verify_bundle_detects_candidate_reverted_lag_and_repairs")

        # === 06: Unparseable sdk_manifest.json ===
        b6 = root / "06_corrupt_manifest"
        shutil.copytree(b1, b6)
        (b6 / "sdk_manifest.json").write_text("{not valid json", encoding="utf-8")
        vb6 = EvalLoop.verify_bundle(b6, binary=binary)
        assert vb6["verified"] is False and vb6["wal_and_artifacts_verified"] is True and vb6["sdk_manifest_consistent"] is False and vb6["repair_recommended"] is True
        EvalLoop.repair_manifest(
            b6,
            candidates_by_id=fx1["cands"],
            dataset_path=b6 / "dataset" / "dataset.json",
            evaluator_path=b6 / "evaluator" / "evaluator.py",
            binary=binary,
        )
        assert EvalLoop.verify_bundle(b6, binary=binary)["verified"] is True
        ok("06_unparseable_manifest_detected_and_repaired")

        # === 07 & 08: Missing sdk_manifest.json (strict SDK default vs pure-native require_sdk_manifest=False) ===
        b7 = root / "07_pure_native_bundle"
        shutil.copytree(b1, b7)
        (b7 / "sdk_manifest.json").unlink()
        vb7_strict = EvalLoop.verify_bundle(b7, binary=binary)
        assert vb7_strict["verified"] is False
        assert vb7_strict["wal_and_artifacts_verified"] is True
        assert vb7_strict["sdk_manifest_consistent"] is False
        assert vb7_strict["repair_recommended"] is True
        ok("07_missing_sdk_manifest_rejected_under_default_strict_mode")

        vb8_native = EvalLoop.verify_bundle(b7, require_sdk_manifest=False, binary=binary)
        assert vb8_native["verified"] is True
        assert vb8_native["wal_and_artifacts_verified"] is True
        assert vb8_native["sdk_manifest_consistent"] is False
        assert vb8_native["repair_recommended"] is True
        ok("08_pure_native_bundle_allowed_under_require_sdk_manifest_false")

        # === 09: Active AwaitingConfirmation & AwaitingHoldout consistent bundles ===
        for sub, mode_kind in (("confirm", "AwaitingConfirmation"), ("holdout", "AwaitingHoldout")):
            fx9 = _setup_fixture(root / f"09_{sub}")
            prov9 = SessionProvenanceSpec.from_paths(dataset_path=fx9["ds_file"], evaluator_path=fx9["ev_file"])
            r9 = root / f"09_{sub}" / "run"
            b9 = root / f"09_{sub}" / "bundle"
            ho_first = {"done": False}

            def ev9(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
                if sub == "holdout" and split == "holdout" and not ho_first["done"]:
                    ho_first["done"] = True
                    return EvalObservation(metrics={"exact": PairedBinary(118, 18, 26, 78)}, accuracy_passed=True)
                return fx9["evaluate"](ref, cand, split)

            with EvalLoop(
                baseline=fx9["cands"]["base"],
                evaluate=ev9,
                objectives=Objective("exact", modality="paired_binary"),
                require_confirmation=(sub == "confirm"),
                holdout=(sub == "holdout"),
                holdout_max_retests=1,
                session_provenance=prov9,
                run_dir=r9,
                binary=binary,
            ) as loop9:
                loop9.evaluate(fx9["cands"]["C"])
                assert loop9.phase == mode_kind
                loop9.export_bundle(b9, artifacts_by_id=fx9["arts"], dataset_path=fx9["ds_file"], evaluator_path=fx9["ev_file"])
            vb9 = EvalLoop.verify_bundle(b9, binary=binary)
            assert vb9["verified"] is True and vb9["sdk_manifest_consistent"] is True and vb9["phase"] == mode_kind
            with EvalLoop.resume(
                b9,
                candidates_by_id=fx9["cands"],
                evaluate=fx9["evaluate"],
                dataset_path=b9 / "dataset" / "dataset.json",
                evaluator_path=b9 / "evaluator" / "evaluator.py",
                binary=binary,
            ) as res9:
                assert res9.phase == mode_kind
        ok("09_active_confirm_and_holdout_bundles_consistent_and_resumable")

        # === 10-25: Truthful verification_scope & artifact_verification_origins across all 3 APIs ===
        fx_s = _setup_fixture(root / "scope_tests")
        prov_s = SessionProvenanceSpec.from_paths(dataset_path=fx_s["ds_file"], evaluator_path=fx_s["ev_file"])
        rs = root / "scope_tests" / "run"
        bs = root / "scope_tests" / "bundle"
        h_base = sha256_file(fx_s["arts"]["base"])
        h_a = sha256_file(fx_s["arts"]["A"])
        c_base_exp = Candidate("base", digest=h_base)
        c_a_exp = Candidate("A", digest=h_a)
        custom_fn = lambda c: sha256_file(fx_s["arts"][c.id])  # noqa: E731

        with EvalLoop(
            baseline=fx_s["cands"]["base"],
            evaluate=fx_s["evaluate"],
            objectives=Objective("exact", modality="paired_binary"),
            session_provenance=prov_s,
            run_dir=rs,
            binary=binary,
        ) as ls:
            assert ls.evaluate(fx_s["cands"]["A"]).decision == "Promote"

            # 10: verify_provenance default (real Candidate.from_path) -> live_hashed
            v10 = ls.verify_provenance()
            assert v10["verified"] is True and v10["verification_scope"]["artifacts"] == "live_hashed"
            assert v10["artifact_verification_origins"] == {"base": "live_hashed", "A": "live_hashed"}
            ok("10_verify_provenance_live_path_scope")

            # 11: verify_provenance explicit sha256 strings -> explicit_digest
            v11 = ls.verify_provenance(supplied_artifacts={"base": h_base, "A": h_a})
            assert v11["verified"] is True and v11["verification_scope"]["artifacts"] == "explicit_digest"
            assert v11["artifact_verification_origins"] == {"base": "explicit_digest", "A": "explicit_digest"}
            ok("11_verify_provenance_explicit_sha_strings_scope")

            # 12: verify_provenance Candidate(digest=...) -> explicit_digest
            v12 = ls.verify_provenance(supplied_artifacts={"base": c_base_exp, "A": c_a_exp})
            assert v12["verified"] is True and v12["verification_scope"]["artifacts"] == "explicit_digest"
            ok("12_verify_provenance_candidate_digest_scope")

            # 13: verify_provenance mixed Path + explicit string -> mixed + per-item origins
            v13 = ls.verify_provenance(supplied_artifacts={"base": fx_s["arts"]["base"], "A": h_a})
            assert v13["verified"] is True and v13["verification_scope"]["artifacts"] == "mixed"
            assert v13["artifact_verification_origins"] == {"base": "live_hashed", "A": "explicit_digest"}
            ok("13_verify_provenance_mixed_scope_and_origins")

            # 14: verify_provenance empty {} + require_active_artifacts=False -> not_checked
            v14 = ls.verify_provenance(supplied_artifacts={}, require_active_artifacts=False)
            assert v14["verified"] is True and v14["verification_scope"]["artifacts"] == "not_checked"
            assert v14["artifact_verification_origins"] == {}
            ok("14_verify_provenance_not_checked_scope")

            ls.export_bundle(
                bs,
                artifacts_by_id={"base": fx_s["arts"]["base"], "A": fx_s["arts"]["A"]},
                dataset_path=fx_s["ds_file"],
                evaluator_path=fx_s["ev_file"],
            )

        # 15: verify_provenance with custom fingerprint_fn session -> custom_fingerprint
        rs_fn = root / "scope_tests" / "run_custom_fn"
        with EvalLoop(
            baseline=Candidate("base", payload="opaque"),
            evaluate=lambda r, c, s: fx_s["evaluate"](fx_s["cands"][r.id], fx_s["cands"][c.id], s),
            objectives=Objective("exact", modality="paired_binary"),
            fingerprint_fn=custom_fn,
            session_provenance=prov_s,
            run_dir=rs_fn,
            binary=binary,
        ) as ls_fn:
            assert ls_fn.evaluate(Candidate("A", payload="opaque")).decision == "Promote"
            v15 = ls_fn.verify_provenance()
            assert v15["verified"] is True and v15["verification_scope"]["artifacts"] == "custom_fingerprint"
            assert v15["artifact_verification_origins"] == {"base": "custom_fingerprint", "A": "custom_fingerprint"}
        ok("15_verify_provenance_custom_fingerprint_scope")

        # 16-22: verify_bundle scopes
        v16 = EvalLoop.verify_bundle(bs, binary=binary)
        assert v16["verified"] is True and v16["verification_scope"]["artifacts"] == "live_hashed"
        ok("16_verify_bundle_bundled_files_live_hashed")

        v17 = EvalLoop.verify_bundle(bs, artifacts_by_id={"base": fx_s["arts"]["base"], "A": fx_s["arts"]["A"]}, binary=binary)
        assert v17["verified"] is True and v17["verification_scope"]["artifacts"] == "live_hashed"
        ok("17_verify_bundle_explicit_paths_live_hashed")

        v18 = EvalLoop.verify_bundle(bs, artifacts_by_id={"base": h_base, "A": h_a}, binary=binary)
        assert v18["verified"] is True and v18["verification_scope"]["artifacts"] == "explicit_digest"
        ok("18_verify_bundle_explicit_sha_strings_scope")

        v19 = EvalLoop.verify_bundle(bs, artifacts_by_id={"base": c_base_exp, "A": c_a_exp}, binary=binary)
        assert v19["verified"] is True and v19["verification_scope"]["artifacts"] == "explicit_digest"
        ok("19_verify_bundle_candidate_digest_scope")

        v20 = EvalLoop.verify_bundle(
            bs,
            artifacts_by_id={"base": Candidate("base"), "A": Candidate("A")},
            fingerprint_fn=custom_fn,
            binary=binary,
        )
        assert v20["verified"] is True and v20["verification_scope"]["artifacts"] == "custom_fingerprint"
        ok("20_verify_bundle_custom_fingerprint_scope")

        v21 = EvalLoop.verify_bundle(bs, artifacts_by_id={"base": fx_s["arts"]["base"], "A": h_a}, binary=binary)
        assert v21["verified"] is True and v21["verification_scope"]["artifacts"] == "mixed"
        assert v21["artifact_verification_origins"] == {"base": "live_hashed", "A": "explicit_digest"}
        ok("21_verify_bundle_mixed_scope_and_origins")

        v22 = EvalLoop.verify_bundle(bs, artifacts_by_id={}, require_active_artifacts=False, binary=binary)
        assert v22["verified"] is True and v22["verification_scope"]["artifacts"] == "not_checked"
        assert v22["artifact_verification_origins"] == {}
        ok("22_verify_bundle_not_checked_scope")

        # 23-25: repair_manifest scopes
        r23 = EvalLoop.repair_manifest(
            bs,
            candidates_by_id={"base": fx_s["cands"]["base"], "A": fx_s["cands"]["A"]},
            dataset_path=fx_s["ds_file"],
            evaluator_path=fx_s["ev_file"],
            binary=binary,
        )
        assert r23["repaired"] is True and r23["verification_scope"]["artifacts"] == "live_hashed"
        ok("23_repair_manifest_live_hashed_scope")

        r24 = EvalLoop.repair_manifest(
            bs,
            candidates_by_id={"base": c_base_exp, "A": c_a_exp},
            dataset_path=fx_s["ds_file"],
            evaluator_path=fx_s["ev_file"],
            binary=binary,
        )
        assert r24["repaired"] is True and r24["verification_scope"]["artifacts"] == "explicit_digest"
        ok("24_repair_manifest_explicit_digest_scope")

        r25_fn = EvalLoop.repair_manifest(
            bs,
            candidates_by_id={"base": Candidate("base"), "A": Candidate("A")},
            fingerprint_fn=custom_fn,
            dataset_path=fx_s["ds_file"],
            evaluator_path=fx_s["ev_file"],
            binary=binary,
        )
        assert r25_fn["repaired"] is True and r25_fn["verification_scope"]["artifacts"] == "custom_fingerprint"
        r25_mix = EvalLoop.repair_manifest(
            bs,
            candidates_by_id={"base": fx_s["cands"]["base"], "A": c_a_exp},
            dataset_path=fx_s["ds_file"],
            evaluator_path=fx_s["ev_file"],
            binary=binary,
        )
        assert r25_mix["repaired"] is True and r25_mix["verification_scope"]["artifacts"] == "mixed"
        assert r25_mix["artifact_verification_origins"] == {"base": "live_hashed", "A": "explicit_digest"}
        ok("25_repair_manifest_custom_fingerprint_and_mixed_scope")

    print(f"Bundle handoff consistency & verification scope contract gate ({len(passed)}/{len(passed)}) PASSED!")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Run EvalLoop v0.9.3 bundle handoff consistency & truthful verification scope CI gate."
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
