#!/usr/bin/env python3
"""Deterministic CI contract gate for EvalLoop v0.9.3:
  Part A (4 checks): Deterministic Pass / Retest->Pass / Retest-Exhausted->Revert / Reject
                     via `evaluate_candidate_with_retest` (zero host-CPU timing flakiness).
  Part B (5 checks): `export_bundle()` pre- & post-copy digest verification over ALL bundled
                     artifacts (including reverted candidates), active-only fallback,
                     post-export tamper detection, and reproducible extra metadata.
  Part C (3 checks): `tomli_adapter.py` < 50 LOC, disjoint `holdout_corpus/` never opened
                     before `split == "holdout"`, and archived WAL provenance metadata check.
"""

from __future__ import annotations

import argparse
import json
import sys
import tempfile
import tomllib
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SDK_DIR = REPO_ROOT / "sdk" / "python"
STUDY_DIR = REPO_ROOT / "benchmarks" / "external_python_onboarding"
if str(SDK_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_DIR))
if str(STUDY_DIR) not in sys.path:
    sys.path.insert(0, str(STUDY_DIR))

from evalloop_sdk import (  # noqa: E402
    AbaSamples,
    Candidate,
    Constraint,
    EvalLoop,
    EvalLoopStateError,
    EvalObservation,
    Objective,
    PairedBinary,
    Scalar,
    SessionProvenanceSpec,
)
from run_onboarding_study import (  # noqa: E402
    ADAPTER_PATH,
    count_lines,
    evaluate_candidate_with_retest,
)
from tomli_adapter import HOLDOUT_DIR, make_evaluator  # noqa: E402


def _make_aba(base_med: float, cand_med: float, *, noisy: bool = False) -> AbaSamples:
    if noisy:
        # Wide spread around zero net gain -> straddles [-2%, +inf) -> UncertainBoundary / Retest
        a1 = [base_med + d for d in (-4.0, -3.0, -2.0, -1.0, 0.0, 1.0, 2.0, 3.0, 4.0)]
        b = [cand_med + d for d in (-5.0, -3.5, -2.0, -0.5, 0.0, 0.5, 2.0, 3.5, 5.0)]
        a2 = [base_med + d for d in (-4.0, -3.0, -2.0, -1.0, 0.0, 1.0, 2.0, 3.0, 4.0)]
        return AbaSamples(a1=a1, b=b, a2=a2)
    offsets = (-0.12, -0.09, -0.06, -0.03, 0.0, 0.03, 0.06, 0.09, 0.12)
    return AbaSamples(
        a1=[base_med + d for d in offsets],
        b=[cand_med + d for d in offsets],
        a2=[base_med + d for d in offsets],
    )


def _run_driver_scenario(binary: str, holdout_seq: list[AbaSamples], *, max_retests: int) -> tuple[str, list[dict]]:
    with tempfile.TemporaryDirectory(prefix="evalloop_v093_drv_") as td:
        root = Path(td)
        ds = root / "ds.toml"
        ev = root / "ev.py"
        p0 = root / "v0.py"
        p1 = root / "c1.py"
        ds.write_text("k = 1\n", encoding="utf-8")
        ev.write_text("V = 1\n", encoding="utf-8")
        p0.write_text("x = 0\n", encoding="utf-8")
        p1.write_text("x = 1\n", encoding="utf-8")
        ho_idx = 0

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            nonlocal ho_idx
            if split == "calibrate":
                return EvalObservation(
                    metrics={"parse_ms": _make_aba(100.0, 100.0), "patch_bytes": Scalar(100.0, 100.0)},
                    accuracy_passed=True,
                )
            if split == "dev":
                return EvalObservation(
                    metrics={"parse_ms": _make_aba(100.0, 82.0), "patch_bytes": Scalar(100.0, 200.0)},
                    accuracy_passed=True,
                )
            sample = holdout_seq[min(ho_idx, len(holdout_seq) - 1)]
            ho_idx += 1
            return EvalObservation(
                metrics={"parse_ms": sample, "patch_bytes": Scalar(100.0, 200.0)},
                accuracy_passed=True,
            )

        with EvalLoop(
            baseline=Candidate.from_path("v0", p0),
            evaluate=evaluate,
            objectives=[Objective("parse_ms", direction="lower", modality="continuous_aba", min_rel_gain=0.03)],
            constraints=[Constraint.hard("patch_bytes", max_value=2500.0, stat="max", modality="deterministic_scalar")],
            holdout=True,
            holdout_max_retests=max_retests,
            alpha=0.05,
            seed=42,
            run_dir=root / "run",
            binary=binary,
            session_provenance=SessionProvenanceSpec.from_paths(dataset_path=ds, evaluator_path=ev),
        ) as loop:
            res, attempts = evaluate_candidate_with_retest(
                loop, Candidate.from_path("c1", p1, track="algorithm"), max_retests=max_retests
            )
            return res.decision, attempts


def check_01_driver_pass(binary: str) -> None:
    dec, attempts = _run_driver_scenario(binary, [_make_aba(100.0, 88.0)], max_retests=2)
    assert dec == "Promote", (dec, attempts)
    assert len(attempts) == 1 and attempts[0]["holdout_verdict"] == "Pass", attempts


def check_02_driver_retest_then_pass(binary: str) -> None:
    # First holdout noisy straddling boundary -> PendingHoldout/Retest; second holdout clear win -> Promote
    dec, attempts = _run_driver_scenario(
        binary,
        [_make_aba(100.0, 100.5, noisy=True), _make_aba(100.0, 88.0)],
        max_retests=2,
    )
    assert dec == "Promote", (dec, attempts)
    assert len(attempts) == 2, attempts
    assert attempts[0]["decision"] == "PendingHoldout" and attempts[0]["holdout_verdict"] == "Retest", attempts
    assert attempts[1]["kind"] == "retest_holdout" and attempts[1]["decision"] == "Promote", attempts


def check_03_driver_retest_exhausted_reverts(binary: str) -> None:
    # All holdout attempts noisy -> budget exhausted -> engine conservatively Reverts (no crash!)
    dec, attempts = _run_driver_scenario(
        binary,
        [_make_aba(100.0, 100.5, noisy=True), _make_aba(100.0, 100.5, noisy=True)],
        max_retests=1,
    )
    assert dec == "Revert", (dec, attempts)
    assert len(attempts) == 2, attempts
    assert attempts[0]["decision"] == "PendingHoldout" and attempts[0]["holdout_verdict"] == "Retest", attempts
    assert attempts[1]["decision"] == "Revert" and attempts[1]["holdout_verdict"] == "Reject", attempts


def check_04_driver_reject(binary: str) -> None:
    # Clear +10% regression on holdout -> immediate Reject/Revert with 0 retests
    dec, attempts = _run_driver_scenario(binary, [_make_aba(100.0, 110.0)], max_retests=2)
    assert dec == "Revert", (dec, attempts)
    assert len(attempts) == 1 and attempts[0]["holdout_verdict"] == "Reject", attempts


def _setup_export_session(root: Path, binary: str):
    ds = root / "ds.json"
    ev = root / "ev.py"
    p0 = root / "v0.json"
    pa = root / "A.json"
    pb = root / "B.json"
    ds.write_text('{"n":1000}\n', encoding="utf-8")
    ev.write_text("VER = 1\n", encoding="utf-8")
    p0.write_text('{"score": 500}\n', encoding="utf-8")
    pa.write_text('{"score": 760}\n', encoding="utf-8")
    pb.write_text('{"score": 450}\n', encoding="utf-8")

    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        r_s = json.loads(Path(ref.artifact_path).read_text(encoding="utf-8"))["score"]
        c_s = json.loads(Path(cand.artifact_path).read_text(encoding="utf-8"))["score"]
        if split == "calibrate":
            return EvalObservation(metrics={"acc": r_s / 1000.0})
        return EvalObservation(
            metrics={"acc": PairedBinary.from_outcomes([i < r_s for i in range(1000)], [i < c_s for i in range(1000)])},
            accuracy_passed=True,
        )

    prov = SessionProvenanceSpec.from_paths(
        dataset_path=ds,
        evaluator_path=ev,
        extra={"upstream_commit": "deadbeef", "aba_n": "9"},
    )
    return ds, ev, p0, pa, pb, evaluate, prov


def check_05_06_07_08_09_export_bundle_all_artifacts(binary: str) -> list[str]:
    results: list[str] = []
    with tempfile.TemporaryDirectory(prefix="evalloop_v093_exp_") as td:
        root = Path(td)
        ds, ev, p0, pa, pb, evaluate, prov = _setup_export_session(root, binary)
        c0 = Candidate.from_path("v0", p0)
        ca = Candidate.from_path("A", pa, track="algorithm")
        cb = Candidate.from_path("B", pb, track="tuning")

        with EvalLoop(
            baseline=c0,
            evaluate=evaluate,
            objectives=Objective("acc", modality="paired_binary"),
            session_provenance=prov,
            run_dir=root / "run",
            binary=binary,
        ) as loop:
            assert loop.evaluate(ca).decision == "Promote"
            assert loop.evaluate(cb).decision == "Revert"

            # 08 & 09 first while B is still pristine: clean export of ALL artifacts + extra_metadata
            clean_all = root / "clean_all_bundle"
            loop.export_bundle(
                clean_all,
                artifacts_by_id={"v0": p0, "A": pa, "B": pb},
                dataset_path=ds,
                evaluator_path=ev,
                extra_metadata={"dev_iters": 250, "holdout_iters": 25},
            )
            vb_ok = EvalLoop.verify_bundle(clean_all, binary=binary)
            assert vb_ok["verified"] is True, vb_ok
            bman = json.loads((clean_all / "bundle_manifest.json").read_text(encoding="utf-8"))
            assert bman["metadata"] == {"dev_iters": 250, "holdout_iters": 25}
            assert bman["provenance"]["extra"]["upstream_commit"] == "deadbeef"
            results.append("09_export_bundle_persists_extra_metadata_and_provenance_extra")

            # 08: Tamper reverted artifact B inside exported bundle -> verify_bundle catches and names B
            (clean_all / "artifacts" / "B" / "B.json").write_text('{"score": 999}\n', encoding="utf-8")
            vb_tampered = EvalLoop.verify_bundle(clean_all, binary=binary)
            assert vb_tampered["verified"] is False
            assert any("B" in m for m in (vb_tampered.get("mismatches") or [])), vb_tampered
            results.append("08_verify_bundle_catches_post_export_tamper_of_reverted_artifact_b")

            # 05: Mutate reverted artifact B on disk -> export_bundle(v0, A, B) MUST fail fast naming 'B' & leave no bundle!
            pb.write_text('{"score": 999}\n', encoding="utf-8")
            bad_b_bundle = root / "bad_reverted_b_bundle"
            try:
                loop.export_bundle(
                    bad_b_bundle,
                    artifacts_by_id={"v0": p0, "A": pa, "B": pb},
                    dataset_path=ds,
                    evaluator_path=ev,
                )
                raise AssertionError("export_bundle must reject mutated reverted artifact B")
            except EvalLoopStateError as exc:
                assert "B" in str(exc), str(exc)
            assert not bad_b_bundle.exists(), "Failed export_bundle must not leave partial bundle_dir"
            results.append("05_export_bundle_rejects_mutated_reverted_artifact_b")

            # 06: Active-only export {v0, A} still succeeds & verifies cleanly even when reverted B was mutated
            active_only = root / "active_only_bundle"
            loop.export_bundle(
                active_only,
                artifacts_by_id={"v0": p0, "A": pa},
                dataset_path=ds,
                evaluator_path=ev,
            )
            vb_act = EvalLoop.verify_bundle(active_only, binary=binary)
            assert vb_act["verified"] is True, vb_act
            results.append("06_export_bundle_active_only_succeeds_after_b_mutated")

            # 07: Mutate active winner A on disk -> export_bundle fails fast naming 'A'
            pa.write_text('{"score": 111}\n', encoding="utf-8")
            bad_a_bundle = root / "bad_active_a_bundle"
            try:
                loop.export_bundle(
                    bad_a_bundle,
                    artifacts_by_id={"v0": p0, "A": pa},
                    dataset_path=ds,
                    evaluator_path=ev,
                )
                raise AssertionError("export_bundle must reject mutated active winner A")
            except EvalLoopStateError as exc:
                assert "A" in str(exc), str(exc)
            assert not bad_a_bundle.exists()
            results.append("07_export_bundle_rejects_mutated_active_winner_a")
    return results


def check_10_adapter_loc() -> None:
    stats = count_lines(ADAPTER_PATH)
    assert stats["total_lines"] < 50, stats


def check_11_disjoint_holdout_never_opened_before_holdout() -> None:
    # 1. Verify all 6 holdout_corpus/*.toml files parse cleanly
    ho_files = sorted(HOLDOUT_DIR.glob("*.toml"))
    assert len(ho_files) >= 6, f"Expected >= 6 disjoint holdout TOML files, got {len(ho_files)}"
    for f in ho_files:
        parsed = tomllib.loads(f.read_text(encoding="utf-8"))
        assert isinstance(parsed, dict) and parsed

    # 2. Create a minimal synthetic tomli-layout repo and trace Path.read_text calls during calibrate & dev vs holdout
    with tempfile.TemporaryDirectory(prefix="evalloop_ho_iso_") as td:
        repo = Path(td) / "mini_tomli"
        (repo / "src" / "tomli").mkdir(parents=True)
        (repo / "benchmark").mkdir(parents=True)
        (repo / "tests").mkdir(parents=True)
        (repo / "src" / "tomli" / "__init__.py").write_text("from ._parser import loads\n", encoding="utf-8")
        (repo / "src" / "tomli" / "_types.py").write_text("", encoding="utf-8")
        (repo / "src" / "tomli" / "_re.py").write_text("", encoding="utf-8")
        (repo / "src" / "tomli" / "_parser.py").write_text(
            "import tomllib\ndef loads(s):\n    return tomllib.loads(s)\n", encoding="utf-8"
        )
        (repo / "benchmark" / "data.toml").write_text('title = "dev"\nvalue = 42\n', encoding="utf-8")
        (repo / "tests" / "test_smoke.py").write_text(
            "import unittest, tomli\nclass T(unittest.TestCase):\n"
            "    def test_ok(self):\n        self.assertEqual(tomli.loads('a = 1'), {'a': 1})\n",
            encoding="utf-8",
        )
        v0 = Path(td) / "v0.py"
        v0.write_text("def apply(p):\n    return None\n", encoding="utf-8")
        c0 = Candidate.from_path("v0", v0)

        opened_holdout: list[str] = []
        orig_read_text = Path.read_text
        ho_root = HOLDOUT_DIR.resolve()

        def spy_read_text(self: Path, *args, **kwargs):
            try:
                rp = self.resolve()
                if ho_root in rp.parents:
                    opened_holdout.append(rp.name)
            except OSError:
                pass
            return orig_read_text(self, *args, **kwargs)

        with mock.patch.object(Path, "read_text", spy_read_text):
            ev_fn = make_evaluator(repo, holdout_dir=HOLDOUT_DIR, dev_iters=2, holdout_iters=1, aba_n=3)
            ev_fn(c0, c0, "calibrate")
            ev_fn(c0, c0, "dev")
            assert opened_holdout == [], f"Disjoint holdout opened prematurely during calibrate/dev: {opened_holdout}"
            ev_fn(c0, c0, "holdout")
            assert sorted(opened_holdout) == sorted(f.name for f in ho_files), opened_holdout


def check_12_archived_onboarding_wal_and_metadata(binary: str) -> None:
    wal_p = STUDY_DIR / "artifacts" / "session.wal.jsonl"
    sum_p = STUDY_DIR / "artifacts" / "summary.json"
    assert wal_p.exists() and sum_p.exists()
    first = json.loads(wal_p.read_text(encoding="utf-8").splitlines()[0])
    cfg = first["event"][1]["config_json"]
    prov_extra = cfg["provenance"]["extra"]
    for key in (
        "upstream_repo",
        "upstream_commit",
        "upstream_src_sha256",
        "upstream_tests_sha256",
        "holdout_corpus_sha256",
        "holdout_corpus_files",
        "dev_iters",
        "holdout_iters",
        "aba_n",
    ):
        assert prov_extra.get(key), f"Archived WAL SessionProvenance.extra missing {key}"
    # Verify WAL recovers Clean via compiled binary
    with tempfile.TemporaryDirectory(prefix="evalloop_wal_chk_") as td:
        p = Path(td)
        (p / "config.json").write_text(json.dumps(cfg), encoding="utf-8")
        (p / "session.wal.jsonl").write_text(wal_p.read_text(encoding="utf-8"), encoding="utf-8")
        import subprocess

        proc = subprocess.run([binary, "recover", "--run-dir", str(p)], capture_output=True, text=True, check=True)
        out = json.loads(proc.stdout)
        rec = out["recovery_outcome"]
        assert (rec[0] if isinstance(rec, list) else rec) == "Clean", out


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run EvalLoop v0.9.3 deterministic Retest, export-audit & disjoint-holdout CI contract gate."
    )
    parser.add_argument(
        "--binary",
        default=str(REPO_ROOT / "_build" / "native" / "release" / "build" / "cmd" / "evalloop" / "evalloop.exe"),
    )
    args = parser.parse_args()

    checks = [
        ("01_driver_deterministic_holdout_pass", lambda: check_01_driver_pass(args.binary)),
        ("02_driver_deterministic_retest_then_pass", lambda: check_02_driver_retest_then_pass(args.binary)),
        ("03_driver_deterministic_retest_exhausted_reverts", lambda: check_03_driver_retest_exhausted_reverts(args.binary)),
        ("04_driver_deterministic_holdout_reject", lambda: check_04_driver_reject(args.binary)),
    ]
    passed = 0
    for name, fn in checks:
        fn()
        print(f"  {name}: PASS")
        passed += 1

    for name in sorted(check_05_06_07_08_09_export_bundle_all_artifacts(args.binary)):
        print(f"  {name}: PASS")
        passed += 1

    for name, fn in [
        ("10_tomli_adapter_strictly_under_50_lines", check_10_adapter_loc),
        ("11_disjoint_holdout_corpus_valid_and_never_opened_during_calibrate_or_dev", check_11_disjoint_holdout_never_opened_before_holdout),
        ("12_archived_onboarding_wal_clean_and_has_reproducible_metadata", lambda: check_12_archived_onboarding_wal_and_metadata(args.binary)),
    ]:
        fn()
        print(f"  {name}: PASS")
        passed += 1

    print(f"Onboarding Retest, export-audit & disjoint-holdout contract gate ({passed}/{passed}) PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
