#!/usr/bin/env python3
"""Regression gate for EvalLoop v0.9.1 Python SDK candidate identity, recovery, confirmation, and interruption safety.

Verifies 23 deterministic end-to-end scenarios against the compiled native `evalloop` binary:
  1-16: All candidate-binding, missing/mistyped/tampered manifest, duplicate-ID overwrite,
        holdout-retest substitution, and `best-N` namespace collision counterexamples.
  17:   Cross-process same-ID payload substitution (`Candidate('A', 300)` replacing `Candidate('A', 700)`).
  18:   In-place mutable payload tampering between dev pass and `retest_holdout()`.
  19:   Manifest downgrade tampering (deleting `candidate_digests` or mutating `mode` in v0.8.1 manifest).
  20:   `require_confirmation=True`: `PendingConfirmation` -> cross-process `resume()` -> reject tampered
        `confirm(X)` -> `confirm()` -> `Promote` (`best-1`, `0.70`) -> round 2 `B` (`0.80`).
  21:   `require_confirmation=True` + `holdout=True`: `resume()` at `AwaitingConfirmation` -> `confirm()` ->
        `PendingHoldout` (`Retest`) -> `resume()` -> `retest_holdout()` -> `Promote`.
  22:   Callback exception (`TimeoutError`) -> `PendingCandidate` -> reject missing/tampered resume ->
        `resume()` -> `resume_pending()` -> `Promote` (`0.70`).
  23:   Callback exception (`TimeoutError`) -> `resume()` -> `cancel_pending()` -> `Ready` -> `evaluate(B)`
        promotes `B` (`0.80`), plus `provenance` & explicit `Candidate.digest` / `fingerprint_fn` verification.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
SDK_DIR = REPO_ROOT / "sdk" / "python"
if str(SDK_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_DIR))

from evalloop_sdk import (  # noqa: E402
    Candidate,
    EvalLoop,
    EvalLoopStateError,
    EvalObservation,
    Objective,
    PairedBinary,
)


def _wal_promotions(run_dir: Path) -> list[dict[str, Any]]:
    events = [
        json.loads(line)["event"]
        for line in (run_dir / "session.wal.jsonl").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    return [ev[1] for ev in events if ev[0] == "PromotionApplied"]


def _snapshot(loop: EvalLoop) -> dict[str, Any]:
    st = loop.status()
    return {
        "phase": loop.phase,
        "best": loop.best_candidate_id,
        "best_object": [loop.best_candidate.id, loop.best_candidate.payload],
        "ref_snapshot": loop.expected_reference_snapshot_id,
        "ref_object": [loop.current_reference.id, loop.current_reference.payload],
        "metric": st["best_metric"],
        "raw": st.get("last_raw_best_metric"),
    }


def _run_probe(test: str, binary: str, run_dir: Path) -> dict[str, Any]:
    base = Candidate("best-1" if test == "fixed_collision" else "base", 500)
    a = Candidate("A", 700)
    b = Candidate("B", 800)
    alt = Candidate("X", 900)
    out: dict[str, Any] = {"calls": []}

    def measure(r: Candidate, c: Candidate, split: str) -> EvalObservation:
        out["calls"].append([split, r.id, r.payload, c.id, c.payload])
        if split == "calibrate":
            return EvalObservation(metrics={"exact": 0.5})
        if split == "holdout" and len(out["calls"]) == 3 and test.startswith("retry"):
            pair = PairedBinary(138, 21, 31, 129)
        elif (
            split == "holdout"
            and test in ("retry_X", "retry_A2", "retry_after_resume", "retry_negative")
            and c.payload == 700
        ):
            pair = PairedBinary(280, 220, 20, 480)
        else:
            pair = PairedBinary.from_outcomes(
                [i < r.payload for i in range(1000)],
                [i < c.payload for i in range(1000)],
            )
        return EvalObservation(metrics={"exact": pair}, accuracy_passed=True)

    def attempt(key: str, fn: Any) -> None:
        try:
            obj = fn()
            out[key] = {
                "decision": obj.decision,
                "candidate": obj.candidate_id,
                "ref": obj.reference_id,
                "snapshot": obj.reference_snapshot_id,
                "metric": obj.best_metric,
            }
        except Exception as exc:
            out[key] = {"error": type(exc).__name__, "detail": str(exc)[:240]}

    with EvalLoop(
        baseline=base,
        evaluate=measure,
        run_dir=run_dir,
        binary=binary,
        objectives=Objective("exact", modality="paired_binary", sample_unit="per_row"),
        mode="fixed_baseline" if test == "fixed_collision" else "chained_best",
        holdout=test.startswith("retry"),
    ) as loop:
        attempt("initial", lambda: loop.evaluate(a))
        out["after_first"] = _snapshot(loop)
        original_manifest = (run_dir / "sdk_manifest.json").read_text(encoding="utf-8")
        if test.startswith("duplicate"):
            attempt(
                "inject",
                lambda: loop.evaluate(
                    Candidate("A", 300, track="bad" if test.endswith("bad_track") else "default")
                ),
            )
        if test.startswith("retry") and test not in (
            "retry_after_resume",
            "retry_missing",
            "retry_corrupt",
            "retry_restored",
        ):
            replacement = {"retry_X": alt, "retry_A2": Candidate("A", 900)}.get(test)
            attempt("inject", lambda: loop.retest_holdout(replacement))
        out["live"] = _snapshot(loop)
        if test.startswith("duplicate") or test == "fixed_collision":
            attempt("next", lambda: loop.evaluate(b))

    out["promotions"] = _wal_promotions(run_dir)
    out["mapping"] = json.loads((run_dir / "sdk_manifest.json").read_text(encoding="utf-8"))[
        "snapshot_to_candidate"
    ]
    supplied: dict[str, Candidate] = {c.id: c for c in [base, a, b, alt]}
    if test in ("missing", "retry_missing"):
        supplied.pop("A")
    if test == "mistyped":
        supplied["A"] = alt
    if test == "same_id_changed_payload":
        supplied["A"] = Candidate("A", 300)
    if test in ("lost_mapping", "wrong_mapping", "retry_corrupt", "strip_digests", "tamper_mode"):
        man = json.loads(original_manifest)
        if test == "retry_corrupt":
            man["pending_candidate_id"] = "X"
        elif test == "wrong_mapping":
            man["snapshot_to_candidate"]["best-1"] = "X"
        elif test == "lost_mapping":
            del man["snapshot_to_candidate"]["best-1"]
        elif test == "strip_digests":
            del man["candidate_digests"]
        elif test == "tamper_mode":
            man["mode"] = "FixedBaseline"
        (run_dir / "sdk_manifest.json").write_text(json.dumps(man), encoding="utf-8")

    try:
        with EvalLoop.resume(
            run_dir, candidates_by_id=supplied, evaluate=measure, binary=binary
        ) as again:
            out["recovery"] = again.recovery_outcome
            out["recovered"] = _snapshot(again)
            if test in ("retry_after_resume", "retry_missing", "retry_corrupt", "retry_restored"):
                attempt(
                    "inject",
                    lambda: again.retest_holdout(alt if test == "retry_after_resume" else None),
                )
                out["live"] = _snapshot(again)
                out["mapping"] = json.loads(
                    (run_dir / "sdk_manifest.json").read_text(encoding="utf-8")
                )["snapshot_to_candidate"]
                out["promotions"] = _wal_promotions(run_dir)
            if test in (
                "missing",
                "mistyped",
                "lost_mapping",
                "control",
                "retry_X",
                "retry_control",
                "same_id_changed_payload",
            ):
                attempt("following", lambda: again.evaluate(b))
    except Exception as exc:
        out["resume_error"] = [type(exc).__name__, str(exc)[:240]]
    out["final_promotions"] = _wal_promotions(run_dir)
    return out


def _check_in_place_payload_mutation(binary: str) -> bool:
    """Case 18: mutating a candidate's mutable payload in-place before retest_holdout() is rejected."""
    base = Candidate("base", [500])
    a = Candidate("A", [700])
    calls: list[tuple[str, int]] = []

    def measure(r: Candidate, c: Candidate, split: str) -> EvalObservation:
        calls.append((split, c.payload[0]))
        if split == "calibrate":
            return EvalObservation(metrics={"exact": 0.5})
        if split == "holdout" and len(calls) == 3:
            return EvalObservation(metrics={"exact": PairedBinary(138, 21, 31, 129)}, accuracy_passed=True)
        pair = PairedBinary.from_outcomes(
            [i < r.payload[0] for i in range(1000)],
            [i < c.payload[0] for i in range(1000)],
        )
        return EvalObservation(metrics={"exact": pair}, accuracy_passed=True)

    with TemporaryDirectory() as td:
        with EvalLoop(
            baseline=base,
            evaluate=measure,
            objectives=Objective("exact", modality="paired_binary", sample_unit="per_row"),
            holdout=True,
            run_dir=Path(td),
            binary=binary,
        ) as loop:
            o1 = loop.evaluate(a)
            assert o1.decision == "PendingHoldout"
            a.payload[0] = 950  # tamper in-place!
            try:
                loop.retest_holdout()
                return False
            except EvalLoopStateError:
                pass
            # Must fail BEFORE calling measure again, and stay in AwaitingHoldout
            assert len(calls) == 3 and loop.phase == "AwaitingHoldout"
            # Restoring exact original content allows genuine retest to proceed
            a.payload[0] = 700
            o2 = loop.retest_holdout()
            assert o2.decision == "Promote" and math.isclose(o2.best_metric or 0.0, 0.7)
    return True


def _check_confirm_flow(binary: str, with_holdout: bool) -> bool:
    """Cases 20 & 21: require_confirmation=True (+ optional holdout), resume, tamper reject, confirm -> Promote."""
    base = Candidate("base", 500)
    a = Candidate("A", 700)
    b = Candidate("B", 800)
    alt = Candidate("X", 900)
    ho_calls = 0

    def measure(r: Candidate, c: Candidate, split: str) -> EvalObservation:
        nonlocal ho_calls
        if split == "calibrate":
            return EvalObservation(metrics={"exact": 0.5})
        if split == "holdout":
            ho_calls += 1
            if with_holdout and ho_calls == 1:
                return EvalObservation(metrics={"exact": PairedBinary(138, 21, 31, 129)}, accuracy_passed=True)
        pair = PairedBinary.from_outcomes(
            [i < r.payload for i in range(1000)],
            [i < c.payload for i in range(1000)],
        )
        return EvalObservation(metrics={"exact": pair}, accuracy_passed=True)

    with TemporaryDirectory() as td:
        rdir = Path(td)
        with EvalLoop(
            baseline=base,
            evaluate=measure,
            objectives=Objective("exact", modality="paired_binary", sample_unit="per_row"),
            require_confirmation=True,
            holdout=with_holdout,
            run_dir=rdir,
            binary=binary,
        ) as loop:
            o1 = loop.evaluate(a)
            assert o1.decision == "PendingConfirmation" and loop.phase == "AwaitingConfirmation"
            try:
                loop.evaluate(b)
                return False
            except EvalLoopStateError:
                pass
            # Substituting wrong candidate at confirm() must fail before evaluation
            try:
                loop.confirm(alt)
                return False
            except EvalLoopStateError:
                pass
            assert loop.phase == "AwaitingConfirmation"

        # Tampered same-ID candidate on resume while AwaitingConfirmation must fail closed
        for bad_map in (
            {"base": base},
            {"base": base, "A": Candidate("A", 300)},
        ):
            try:
                with EvalLoop.resume(rdir, candidates_by_id=bad_map, evaluate=measure, binary=binary):
                    return False
            except EvalLoopStateError:
                pass

        # Clean resume -> confirm()
        with EvalLoop.resume(
            rdir,
            candidates_by_id={"base": base, "A": a, "B": b},
            evaluate=measure,
            binary=binary,
        ) as restored:
            assert restored.recovery_outcome == "Clean" and restored.phase == "AwaitingConfirmation"
            oc = restored.confirm()
            if with_holdout:
                assert oc.decision == "PendingHoldout" and restored.phase == "AwaitingHoldout"
            else:
                assert oc.decision == "Promote" and restored.best_candidate_id == "A"
                assert math.isclose(oc.best_metric or 0.0, 0.7)
                # Follow-up candidate B runs through PendingConfirmation -> confirm() -> 0.80
                ob1 = restored.evaluate(b)
                assert ob1.decision == "PendingConfirmation"
                ob2 = restored.confirm()
                assert ob2.decision == "Promote" and restored.best_candidate_id == "B"
                assert math.isclose(ob2.best_metric or 0.0, 0.8)

        if with_holdout:
            # Resume again at AwaitingHoldout and settle via retest_holdout()
            with EvalLoop.resume(
                rdir,
                candidates_by_id={"base": base, "A": a, "B": b},
                evaluate=measure,
                binary=binary,
            ) as restored2:
                assert restored2.recovery_outcome == "Clean" and restored2.phase == "AwaitingHoldout"
                oh = restored2.retest_holdout()
                assert oh.decision == "Promote" and restored2.best_candidate_id == "A"
                assert math.isclose(oh.best_metric or 0.0, 0.7)
    return True


def _check_timeout_recovery(binary: str, cancel: bool) -> bool:
    """Cases 22 & 23: callback TimeoutError -> resume() -> resume_pending() OR cancel_pending() + provenance."""
    base = Candidate("base", 500, digest="art-base-v1")
    a = Candidate("A", 700, digest="art-a-v1")
    b = Candidate("B", 800, digest="art-b-v1")
    fail_once = True

    def measure(r: Candidate, c: Candidate, split: str) -> EvalObservation:
        nonlocal fail_once
        if split == "calibrate":
            return EvalObservation(metrics={"exact": 0.5})
        if split == "dev" and c.id == "A" and fail_once:
            fail_once = False
            raise TimeoutError("simulated worker timeout")
        pair = PairedBinary.from_outcomes(
            [i < r.payload for i in range(1000)],
            [i < c.payload for i in range(1000)],
        )
        return EvalObservation(metrics={"exact": pair}, accuracy_passed=True)

    prov = {"dataset": "synthetic-1000/v1", "evaluator": "exact-match/v1"}
    with TemporaryDirectory() as td:
        rdir = Path(td)
        with EvalLoop(
            baseline=base,
            evaluate=measure,
            objectives=Objective("exact", modality="paired_binary", sample_unit="per_row"),
            provenance=prov,
            run_dir=rdir,
            binary=binary,
        ) as loop:
            try:
                loop.evaluate(a)
                return False
            except TimeoutError:
                pass
            assert loop.phase == "PendingCandidate"
            try:
                loop.evaluate(b)
                return False
            except EvalLoopStateError:
                pass

        # Resume with missing A, tampered explicit digest, or mismatched provenance MUST fail closed
        for bad_cands, bad_prov in (
            ({"base": base}, prov),
            ({"base": base, "A": Candidate("A", 700, digest="art-a-TAMPERED")}, prov),
            ({"base": base, "A": a}, {"dataset": "synthetic-1000/v2", "evaluator": "exact-match/v1"}),
        ):
            try:
                with EvalLoop.resume(
                    rdir,
                    candidates_by_id=bad_cands,
                    evaluate=measure,
                    binary=binary,
                    provenance=bad_prov,
                ):
                    return False
            except EvalLoopStateError:
                pass

        with EvalLoop.resume(
            rdir,
            candidates_by_id={"base": base, "A": a, "B": b},
            evaluate=measure,
            binary=binary,
            provenance=prov,
        ) as restored:
            assert restored.recovery_outcome == "Clean" and restored.phase == "PendingCandidate"
            assert restored.provenance == prov
            if cancel:
                st = restored.cancel_pending("timed out in worker")
                assert restored.phase == "Ready" and st["phase"] == "Ready"
                ob = restored.evaluate(b)
                assert ob.decision == "Promote" and restored.best_candidate_id == "B"
                assert math.isclose(ob.best_metric or 0.0, 0.8)
            else:
                try:
                    restored.resume_pending(b)
                    return False
                except EvalLoopStateError:
                    pass
                oa = restored.resume_pending()
                assert oa.decision == "Promote" and restored.best_candidate_id == "A"
                assert math.isclose(oa.best_metric or 0.0, 0.7)
                ob = restored.evaluate(b)
                assert ob.decision == "Promote" and restored.best_candidate_id == "B"
                assert math.isclose(ob.best_metric or 0.0, 0.8)
    return True


def run_all(binary: str) -> dict[str, bool]:
    probe_names = [
        "control",
        "missing",
        "mistyped",
        "lost_mapping",
        "wrong_mapping",
        "duplicate",
        "duplicate_bad_track",
        "retry_control",
        "retry_negative",
        "retry_X",
        "retry_A2",
        "retry_after_resume",
        "retry_missing",
        "retry_corrupt",
        "retry_restored",
        "fixed_collision",
        "same_id_changed_payload",
        "strip_digests",
        "tamper_mode",
    ]
    raw: dict[str, dict[str, Any]] = {}
    for name in probe_names:
        with TemporaryDirectory() as td:
            try:
                raw[name] = _run_probe(name, binary, Path(td))
            except (ValueError, EvalLoopStateError) as exc:
                if name != "fixed_collision":
                    raise
                raw[name] = {"early_error": [type(exc).__name__, str(exc)]}

    results: dict[str, bool] = {}
    v = raw["control"]
    results["01_complete_resume"] = (
        v.get("recovery") == "Clean"
        and v.get("following", {}).get("ref") == "A"
        and math.isclose(v.get("following", {}).get("metric", 0.0), 0.8)
    )
    for idx, key in ((2, "retry_control"), (3, "retry_restored")):
        a = raw[key]
        results[f"{idx:02d}_{key}"] = (
            a.get("inject", {}).get("decision") == "Promote"
            and len(a.get("promotions", [])) == 1
            and a["promotions"][0]["hypothesis_id"] == a["mapping"].get("best-1") == "A"
        )
    results["04_negative_retest"] = (
        raw["retry_negative"].get("inject", {}).get("decision") == "Revert"
        and not raw["retry_negative"].get("promotions")
    )
    for idx, key in enumerate(
        ("missing", "mistyped", "lost_mapping", "wrong_mapping", "retry_missing", "retry_corrupt"),
        start=5,
    ):
        a = raw[key]
        expected_calls = 3 if key.startswith("retry") else 2
        results[f"{idx:02d}_{key}"] = (
            a.get("resume_error", [""])[0] in ("EvalLoopStateError", "KeyError", "ValueError")
            and len(a.get("calls", [])) == expected_calls
        )
    for idx, key in ((11, "duplicate"), (12, "duplicate_bad_track")):
        a = raw[key]
        results[f"{idx:02d}_{key}"] = (
            a.get("live", {}).get("ref_object") == ["A", 700]
            and a.get("next", {}).get("decision") == "Promote"
            and math.isclose(a.get("next", {}).get("metric", 0.0), 0.8)
        )
    for idx, key in ((13, "retry_X"), (14, "retry_A2"), (15, "retry_after_resume")):
        a = raw[key]
        results[f"{idx:02d}_{key}"] = (
            "error" in a.get("inject", {})
            and not a.get("final_promotions")
            and len(a.get("calls", [])) == 3
            and a.get("live", {}).get("phase") == "AwaitingHoldout"
        )
    results["16_fixed_collision"] = raw["fixed_collision"].get("early_error", [""])[0] in (
        "ValueError",
        "EvalLoopStateError",
    )
    # New v0.8.1 tamper, confirmation, timeout-recovery & provenance checks
    results["17_same_id_changed_payload"] = (
        raw["same_id_changed_payload"].get("resume_error", [""])[0] == "EvalLoopStateError"
        and len(raw["same_id_changed_payload"].get("calls", [])) == 2
        and len(raw["same_id_changed_payload"].get("final_promotions", [])) == 1
    )
    results["18_in_place_payload_mutation"] = _check_in_place_payload_mutation(binary)
    results["19_manifest_downgrade_tamper"] = (
        raw["strip_digests"].get("resume_error", [""])[0] == "EvalLoopStateError"
        and raw["tamper_mode"].get("resume_error", [""])[0] == "EvalLoopStateError"
    )
    results["20_confirm_resume_and_tamper"] = _check_confirm_flow(binary, with_holdout=False)
    results["21_confirm_plus_holdout_resume"] = _check_confirm_flow(binary, with_holdout=True)
    results["22_timeout_resume_pending"] = _check_timeout_recovery(binary, cancel=False)
    results["23_timeout_cancel_and_provenance"] = _check_timeout_recovery(binary, cancel=True)
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="EvalLoop v0.9.1 Python SDK identity & recovery regression gate")
    parser.add_argument(
        "--binary",
        default=str(REPO_ROOT / "_build/native/release/build/cmd/evalloop/evalloop.exe"),
    )
    args = parser.parse_args()
    results = run_all(args.binary)
    passed = sum(1 for ok in results.values() if ok)
    total = len(results)
    for name, ok in results.items():
        print(f"  {name}: {'PASS' if ok else 'FAIL'}")
    print(f"Python SDK identity & recovery contract gate ({passed}/{total}) {'PASSED!' if passed == total else 'FAILED!'}")
    return 0 if passed == total else 1


if __name__ == "__main__":
    raise SystemExit(main())
