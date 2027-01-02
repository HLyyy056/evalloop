"""Unit & native MCP integration tests for the EvalLoop v0.9.3 Python SDK."""

from __future__ import annotations

import json
import shutil
import tempfile
import unittest
from pathlib import Path
from typing import Any

from evalloop_sdk import (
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
    compute_candidate_digest,
    sha256_file,
    sha256_tree,
)


class TestSdkTypes(unittest.TestCase):
    def test_paired_binary_from_outcomes_sequences_and_maps(self) -> None:
        pb_seq = PairedBinary.from_outcomes(
            [True, True, False, False, False],
            [True, False, True, True, False],
        )
        self.assertEqual((pb_seq.both_pass, pb_seq.base_only_pass, pb_seq.cand_only_pass, pb_seq.both_fail), (1, 1, 2, 1))
        self.assertAlmostEqual(pb_seq.baseline_rate, 0.4)
        self.assertAlmostEqual(pb_seq.candidate_rate, 0.6)

        pb_map = PairedBinary.from_outcomes(
            {"q1": True, "q2": False, "q3": True},
            {"q1": True, "q2": True},
        )
        self.assertEqual(pb_map.union_items, 3)
        self.assertEqual(pb_map.missing_in_candidate, 1)
        self.assertEqual(pb_map.missing_in_baseline, 0)

    def test_constraint_defaults(self) -> None:
        hc_max = Constraint.hard("bytes", max_value=3_000_000, stat="max")
        spec = hc_max.to_metric_spec()
        self.assertEqual(spec["modality"], "DeterministicScalar")
        self.assertEqual(spec["constraint_stat"], "Max")
        self.assertEqual(spec["direction"], "LowerIsBetter")

        hc_min = Constraint.hard("throughput", min_value=100.0, stat="min")
        self.assertEqual(hc_min.to_metric_spec()["direction"], "HigherIsBetter")

    def test_candidate_digest_canonical_and_explicit(self) -> None:
        c1 = Candidate("A", payload=("lower", "strip"))
        c2 = Candidate("A", payload=("lower", "strip"))
        c3 = Candidate("A", payload=("strip",))
        self.assertEqual(compute_candidate_digest(c1), compute_candidate_digest(c2))
        self.assertNotEqual(compute_candidate_digest(c1), compute_candidate_digest(c3))

        # Distinct Python types (int vs float vs bool) and custom/explicit hooks stay distinct
        self.assertNotEqual(
            compute_candidate_digest(Candidate("A", payload=1)),
            compute_candidate_digest(Candidate("A", payload=True)),
        )
        c_exp = Candidate("A", payload=object(), digest="git:deadbeef")
        self.assertEqual(compute_candidate_digest(c_exp), "explicit:git:deadbeef")
        self.assertEqual(
            compute_candidate_digest(c1, fingerprint_fn=lambda c: f"fn-{c.id}-{len(c.payload)}"),
            "custom:fn-A-2",
        )
        # Real sha256: digests pass through without double prefixing for native CLI/bundle parity
        with tempfile.TemporaryDirectory() as tmp:
            p_a = Path(tmp) / "host_a" / "rules.json"
            p_b = Path(tmp) / "host_b" / "nested" / "rules.json"
            p_a.parent.mkdir(parents=True)
            p_b.parent.mkdir(parents=True)
            p_a.write_text('{"mode":"strict"}\n', encoding="utf-8")
            p_b.write_text('{"mode":"strict"}\n', encoding="utf-8")
            h_a = sha256_file(p_a)
            self.assertTrue(h_a.startswith("sha256:"))
            self.assertEqual(h_a, sha256_file(p_b))
            self.assertEqual(sha256_tree(p_a.parent), sha256_tree(p_b.parent))
            ca = Candidate.from_path("v0", p_a)
            cb = Candidate.from_path("v0", p_b)
            self.assertEqual(compute_candidate_digest(ca), h_a)
            self.assertEqual(compute_candidate_digest(cb), h_a)
            # Live mutation on disk immediately changes compute_candidate_digest
            p_a.write_text('{"mode":"tampered"}\n', encoding="utf-8")
            self.assertNotEqual(compute_candidate_digest(ca), h_a)


class TestSdkEndToEnd(unittest.TestCase):
    def test_chained_best_two_step_promotion_holdout_and_resume(self) -> None:
        """Verify 4-element SDK: over-budget revert, 2-step promotion v0->best-1->best-2 with lazy holdout, and Clean WAL resume."""
        scores = {
            "v0": {"dev_rate": 0.50, "bytes": 400_000},
            "c_over_budget": {"dev_rate": 0.62, "bytes": 5_000_000},
            "c_step1": {"dev_rate": 0.60, "bytes": 1_800_000},
            "c_weaker": {"dev_rate": 0.58, "bytes": 1_500_000},
            "c_step2": {"dev_rate": 0.68, "bytes": 2_200_000},
        }
        splits_seen: list[tuple[str, str, str]] = []

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            splits_seen.append((split, ref.id, cand.id))
            r_rate = scores[ref.id]["dev_rate"]
            c_rate = scores[cand.id]["dev_rate"]
            r_bytes = scores[ref.id]["bytes"]
            c_bytes = scores[cand.id]["bytes"]
            if split == "calibrate":
                return EvalObservation(
                    metrics={
                        "hit_at_5": r_rate,
                        "latency_ms": [5.0] * 9,
                        "index_bytes": Scalar(r_bytes, r_bytes),
                    }
                )
            n = 1000 if split == "dev" else 300
            r_pass = int(round(r_rate * n))
            c_pass = int(round(c_rate * n))
            if c_pass >= r_pass:
                bo = 5
                bp = r_pass - bo
                co = c_pass - bp
                bf = n - bp - bo - co
            else:
                co = 5
                bp = c_pass - co
                bo = r_pass - bp
                bf = n - bp - bo - co
            return EvalObservation(
                metrics={
                    "hit_at_5": PairedBinary(bp, bo, co, bf),
                    "latency_ms": AbaSamples([5.0] * 9, [5.0] * 9, [5.0] * 9),
                    "index_bytes": Scalar(r_bytes, c_bytes),
                },
                accuracy_passed=True,
            )

        cands = {
            cid: Candidate(id=cid, payload=scores[cid], track="lexical")
            for cid in scores
        }
        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "run"
            with EvalLoop(
                baseline=cands["v0"],
                evaluate=evaluate,
                objectives=Objective("hit_at_5", direction="higher", modality="paired_binary", sample_unit="per_query", min_rel_gain=0.02),
                constraints=[
                    Constraint.hard("index_bytes", max_value=3_000_000, stat="max", modality="deterministic_scalar"),
                    Constraint.hard("latency_ms", max_value=30.0, stat="median", modality="continuous_aba"),
                ],
                mode="chained_best",
                holdout=True,
                run_dir=rdir,
            ) as loop:
                # 1. Over-budget candidate reverts without opening holdout
                o1 = loop.evaluate(cands["c_over_budget"])
                self.assertEqual(o1.decision, "Revert")
                self.assertEqual(o1.reference_id, "v0")
                self.assertIsNone(o1.holdout_verdict)
                self.assertEqual(loop.best_candidate_id, "v0")

                # 2. First valid improvement promotes v0 -> best-1 (c_step1)
                o2 = loop.evaluate(cands["c_step1"])
                self.assertEqual(o2.decision, "Promote")
                self.assertEqual(o2.reference_id, "v0")
                self.assertEqual(o2.holdout_verdict, "Pass")
                self.assertEqual(loop.best_snapshot_id, "best-1")
                self.assertEqual(loop.best_candidate_id, "c_step1")
                self.assertEqual(loop.current_reference.id, "c_step1")

                # 3. Candidate beating v0 (0.58 > 0.50) but worse than best-1 (0.58 < 0.60) MUST Revert!
                o3 = loop.evaluate(cands["c_weaker"])
                self.assertEqual(o3.decision, "Revert")
                self.assertEqual(o3.reference_id, "c_step1")
                self.assertEqual(o3.reference_snapshot_id, "best-1")
                self.assertIsNone(o3.holdout_verdict)

                # 4. Second valid improvement against best-1 promotes best-1 -> best-2 (c_step2)
                o4 = loop.evaluate(cands["c_step2"])
                self.assertEqual(o4.decision, "Promote")
                self.assertEqual(o4.reference_id, "c_step1")
                self.assertEqual(o4.reference_snapshot_id, "best-1")
                self.assertEqual(o4.holdout_verdict, "Pass")
                self.assertEqual(loop.best_snapshot_id, "best-2")
                self.assertEqual(loop.best_candidate_id, "c_step2")
                self.assertAlmostEqual(o4.best_metric or 0.0, 0.68, places=3)

                # Verify holdout was NEVER called for over-budget or weaker candidates
                ho_cands = [cand for split, _, cand in splits_seen if split == "holdout"]
                self.assertEqual(ho_cands, ["c_step1", "c_step2"])

            # Resume from disk & verify Clean recovery + identical best + Markdown report
            with EvalLoop.resume(rdir, candidates_by_id=cands, evaluate=evaluate) as restored:
                self.assertEqual(restored.recovery_outcome, "Clean")
                self.assertEqual(restored.best_snapshot_id, "best-2")
                self.assertEqual(restored.best_candidate_id, "c_step2")
                self.assertEqual(restored.expected_reference_snapshot_id, "best-2")
                md = restored.report(format="markdown")
                self.assertIn("best-2", md)

    def test_fixed_baseline_non_compounding_and_accuracy_gate(self) -> None:
        rates = {"v0": 0.50, "c_strong": 0.62, "c_mid": 0.59, "c_wrong": 0.80, "c_best": 0.66}

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            self.assertEqual(ref.id, "v0")
            if split == "calibrate":
                return EvalObservation(metrics={"acc": rates["v0"]})
            n = 1000
            r_p = int(rates["v0"] * n)
            c_p = int(rates[cand.id] * n)
            bo = 5
            bp = r_p - bo
            co = c_p - bp
            bf = n - bp - bo - co
            return EvalObservation(
                metrics={"acc": PairedBinary(bp, bo, co, bf)},
                accuracy_passed=(cand.id != "c_wrong"),
            )

        cands = {k: Candidate(id=k, track="prompt") for k in rates}
        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "fixed"
            with EvalLoop(
                baseline=cands["v0"],
                evaluate=evaluate,
                objectives=Objective("acc", direction="higher", modality="paired_binary", sample_unit="per_query"),
                mode="fixed_baseline",
                holdout=False,
                run_dir=rdir,
            ) as loop:
                o1 = loop.evaluate(cands["c_strong"])
                self.assertEqual(o1.decision, "Promote")
                self.assertAlmostEqual(o1.best_metric or 0.0, 0.62, places=3)

                # Weaker than current best (0.59 < 0.62) reverts under FixedBaseline without compounding
                o2 = loop.evaluate(cands["c_mid"])
                self.assertEqual(o2.decision, "Revert")
                self.assertEqual(loop.best_candidate_id, "c_strong")

                # Accuracy failure rejected immediately
                o3 = loop.evaluate(cands["c_wrong"])
                self.assertEqual(o3.decision, "Revert")
                self.assertEqual(loop.best_candidate_id, "c_strong")

                # Stronger candidate promotes to exact 0.66 (NOT 0.50 * 1.24 * 1.32 = 0.818!)
                o4 = loop.evaluate(cands["c_best"])
                self.assertEqual(o4.decision, "Promote")
                self.assertAlmostEqual(o4.best_metric or 0.0, 0.66, places=3)
                self.assertEqual(loop.expected_reference_snapshot_id, "v0")

    def test_pending_holdout_retest_blocks_new_proposals_until_settled(self) -> None:
        holdout_calls = 0

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            nonlocal holdout_calls
            if split == "calibrate":
                return EvalObservation(metrics={"hit": 0.50})
            if split == "dev":
                return EvalObservation(metrics={"hit": PairedBinary(490, 10, 110, 390)})
            holdout_calls += 1
            if holdout_calls == 1:
                # Uncertain boundary (~+3pp with wide CI -> Retest)
                return EvalObservation(metrics={"hit": PairedBinary(138, 21, 31, 129)})
            # Second pass provides strong confirmation -> Pass
            return EvalObservation(metrics={"hit": PairedBinary(160, 5, 50, 105)})

        c0 = Candidate(id="v0")
        c1 = Candidate(id="c1")
        c2 = Candidate(id="c2")
        with EvalLoop(
            baseline=c0,
            evaluate=evaluate,
            objectives=Objective("hit", direction="higher", modality="paired_binary"),
            holdout=True,
            holdout_max_retests=1,
        ) as loop:
            o1 = loop.evaluate(c1)
            self.assertEqual(o1.decision, "PendingHoldout")
            self.assertEqual(o1.holdout_verdict, "Retest")
            with self.assertRaises(EvalLoopStateError):
                loop.evaluate(c2)
            o1_re = loop.retest_holdout()
            self.assertEqual(o1_re.decision, "Promote")
            self.assertEqual(o1_re.holdout_verdict, "Pass")
            self.assertEqual(loop.best_candidate_id, "c1")

    def test_identity_digest_confirm_and_timeout_recovery(self) -> None:
        """Verify baseline namespace guard, digest binding on resume, confirm(), resume_pending(), and cancel_pending()."""
        with self.assertRaises(ValueError):
            EvalLoop(
                baseline=Candidate("best-1", 500),
                evaluate=lambda r, c, s: EvalObservation(metrics={"exact": 0.5}),
                objectives=Objective("exact", modality="paired_binary"),
            )

        base = Candidate("v0", 500)
        c1 = Candidate("c1", 700)
        c2 = Candidate("c2", 800)
        should_timeout = True

        def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
            nonlocal should_timeout
            if split == "calibrate":
                return EvalObservation(metrics={"exact": 0.5})
            if split == "dev" and cand.id == "c1" and should_timeout:
                should_timeout = False
                raise TimeoutError("simulated timeout")
            pair = PairedBinary.from_outcomes(
                [i < ref.payload for i in range(1000)],
                [i < cand.payload for i in range(1000)],
            )
            return EvalObservation(metrics={"exact": pair}, accuracy_passed=True)

        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "confirm_timeout"
            with EvalLoop(
                baseline=base,
                evaluate=evaluate,
                objectives=Objective("exact", modality="paired_binary"),
                require_confirmation=True,
                provenance={"dataset": "unit-v1"},
                run_dir=rdir,
            ) as loop:
                with self.assertRaises(TimeoutError):
                    loop.evaluate(c1)
                self.assertEqual(loop.phase, "PendingCandidate")
                # Resume interrupted candidate -> enters AwaitingConfirmation
                o_dev = loop.resume_pending()
                self.assertEqual(o_dev.decision, "PendingConfirmation")
                self.assertEqual(loop.phase, "AwaitingConfirmation")

            # Tampering with c1's payload across resume MUST fail closed
            with self.assertRaises(EvalLoopStateError):
                EvalLoop.resume(
                    rdir,
                    candidates_by_id={"v0": base, "c1": Candidate("c1", 300)},
                    evaluate=evaluate,
                )

            with EvalLoop.resume(
                rdir,
                candidates_by_id={"v0": base, "c1": c1, "c2": c2},
                evaluate=evaluate,
                provenance={"dataset": "unit-v1"},
            ) as restored:
                self.assertEqual(restored.recovery_outcome, "Clean")
                self.assertEqual(restored.phase, "AwaitingConfirmation")
                o_conf = restored.confirm()
                self.assertEqual(o_conf.decision, "Promote")
                self.assertAlmostEqual(o_conf.best_metric or 0.0, 0.7, places=3)
                # Abandon a second candidate at AwaitingConfirmation via cancel_pending()
                o2 = restored.evaluate(c2)
                self.assertEqual(o2.decision, "PendingConfirmation")
                restored.cancel_pending("discarding c2")
                self.assertEqual(restored.phase, "Ready")
                self.assertEqual(restored.best_candidate_id, "c1")

    def test_v090_wal_provenance_manifest_forgery_and_portable_bundle(self) -> None:
        """Verify WAL-bound SessionProvenance + ArtifactDigest, manifest forgery defense, and cross-host bundle verification."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            host_a = root / "machine_a"
            ds_dir = host_a / "dataset"
            ds_dir.mkdir(parents=True)
            (ds_dir / "dev.jsonl").write_text('{"id":"1","y":1}\n{"id":"2","y":0}\n', encoding="utf-8")
            eval_script = host_a / "evaluator.py"
            eval_script.write_text("EVAL_VERSION = 1\n", encoding="utf-8")
            art_v0 = host_a / "v0.json"
            art_v1 = host_a / "v1.json"
            art_v0.write_text('{"score": 500}\n', encoding="utf-8")
            art_v1.write_text('{"score": 720}\n', encoding="utf-8")

            prov = SessionProvenanceSpec.from_paths(
                dataset_path=ds_dir,
                evaluator_path=eval_script,
                dataset_id="toy-ds-v1",
                evaluator_id="toy-eval-v1",
            )

            def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
                r_s = json.loads(Path(ref.payload).read_text(encoding="utf-8"))["score"]
                c_s = json.loads(Path(cand.payload).read_text(encoding="utf-8"))["score"]
                if split == "calibrate":
                    return EvalObservation(metrics={"exact": r_s / 1000.0})
                return EvalObservation(
                    metrics={
                        "exact": PairedBinary.from_outcomes(
                            [i < r_s for i in range(1000)],
                            [i < c_s for i in range(1000)],
                        )
                    },
                    accuracy_passed=True,
                )

            c_v0 = Candidate.from_path("v0", art_v0)
            c_v1 = Candidate.from_path("v1", art_v1)
            run_a = host_a / "run"
            bundle_dir = root / "portable_bundle"
            with EvalLoop(
                baseline=c_v0,
                evaluate=evaluate,
                objectives=Objective("exact", modality="paired_binary"),
                session_provenance=prov,
                require_artifact_digests=True,
                run_dir=run_a,
            ) as loop:
                out = loop.evaluate(c_v1)
                self.assertEqual(out.decision, "Promote")
                vp = loop.verify_provenance(dataset_path=ds_dir, evaluator_path=eval_script)
                self.assertTrue(vp["verified"])
                self.assertEqual(vp["snapshot_digests"]["v0"]["content_sha256"], sha256_file(art_v0))
                self.assertEqual(vp["snapshot_digests"]["best-1"]["content_sha256"], sha256_file(art_v1))
                md = loop.report(format="markdown")
                self.assertIn("Provenance & WAL-Bound Artifact Digests", md)
                self.assertIn("toy-ds-v1", md)
                loop.export_bundle(
                    bundle_dir,
                    artifacts_by_id={"v0": art_v0, "v1": art_v1},
                    dataset_path=ds_dir,
                    evaluator_path=eval_script,
                )

            # Delete Machine A completely before verifying & resuming on Machine B!
            shutil.rmtree(host_a)
            host_b = root / "machine_b" / "copied_bundle"
            shutil.copytree(bundle_dir, host_b)

            # Clean portable verification passes on Machine B
            vb_ok = EvalLoop.verify_bundle(host_b)
            self.assertTrue(vb_ok["verified"], vb_ok)
            self.assertEqual(vb_ok["recovery_outcome"], "Clean")
            self.assertEqual(vb_ok["best_snapshot_id"], "best-1")

            # Tamper artifact v1 AND forge sdk_manifest.json -> STILL rejected by MoonBit WAL!
            tampered_b = root / "machine_b" / "tampered_bundle"
            shutil.copytree(host_b, tampered_b)
            b_v1 = tampered_b / "artifacts" / "v1" / "v1.json"
            b_v1.write_text('{"score": 999}\n', encoding="utf-8")
            vb_bad = EvalLoop.verify_bundle(tampered_b)
            self.assertFalse(vb_bad["verified"])
            self.assertTrue(vb_bad["mismatches"])

            man_p = tampered_b / "sdk_manifest.json"
            man_data = json.loads(man_p.read_text(encoding="utf-8"))
            man_data["candidate_digests"]["v1"] = sha256_file(b_v1)
            man_p.write_text(json.dumps(man_data, indent=2), encoding="utf-8")
            with self.assertRaises(EvalLoopStateError):
                EvalLoop.resume(
                    tampered_b,
                    candidates_by_id={
                        "v0": Candidate.from_path("v0", tampered_b / "artifacts" / "v0" / "v0.json"),
                        "v1": Candidate.from_path("v1", b_v1),
                    },
                    evaluate=evaluate,
                    dataset_path=tampered_b / "dataset" / "dataset",
                    evaluator_path=tampered_b / "evaluator" / "evaluator.py",
                )

            # Stripping bundled_dataset from bundle_manifest.json fails closed when WAL binds provenance
            stripped_b = root / "machine_b" / "stripped_bundle"
            shutil.copytree(host_b, stripped_b)
            bman_p = stripped_b / "bundle_manifest.json"
            bman_data = json.loads(bman_p.read_text(encoding="utf-8"))
            bman_data["bundled_dataset"] = None
            bman_p.write_text(json.dumps(bman_data, indent=2), encoding="utf-8")
            vb_strip = EvalLoop.verify_bundle(stripped_b)
            self.assertFalse(vb_strip["verified"])
            self.assertFalse(vb_strip["provenance_matched"])

            # Genuine Machine B resume succeeds cleanly
            with EvalLoop.resume(
                host_b,
                candidates_by_id={
                    "v0": Candidate.from_path("v0", host_b / "artifacts" / "v0" / "v0.json"),
                    "v1": Candidate.from_path("v1", host_b / "artifacts" / "v1" / "v1.json"),
                },
                evaluate=evaluate,
                dataset_path=host_b / "dataset" / "dataset",
                evaluator_path=host_b / "evaluator" / "evaluator.py",
            ) as restored_b:
                self.assertEqual(restored_b.recovery_outcome, "Clean")
                self.assertEqual(restored_b.best_candidate_id, "v1")

    def test_v091_live_input_drift_verification_scope_and_repair_manifest(self) -> None:
        """Verify live dataset/evaluator drift blocks winner changes, default verify_provenance hashes local files, and repair_manifest recovers lagging manifests."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ds_file = root / "data.json"
            ev_file = root / "eval.py"
            art_base = root / "base.json"
            art_a = root / "cand_a.json"
            art_b = root / "cand_b.json"

            ds_file.write_text('{"mode": "orig"}\n', encoding="utf-8")
            ev_file.write_text("SCALE = 1\n", encoding="utf-8")
            art_base.write_text('{"name": "base"}\n', encoding="utf-8")
            art_a.write_text('{"name": "A"}\n', encoding="utf-8")
            art_b.write_text('{"name": "B"}\n', encoding="utf-8")

            def score_for(name: str) -> int:
                mode = json.loads(ds_file.read_text(encoding="utf-8"))["mode"]
                if name == "base":
                    return 500
                if name == "A":
                    return 700
                return 400 if mode == "orig" else 900

            def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
                rn = json.loads(Path(ref.payload).read_text(encoding="utf-8"))["name"]
                cn = json.loads(Path(cand.payload).read_text(encoding="utf-8"))["name"]
                rs, cs = score_for(rn), score_for(cn)
                if split == "calibrate":
                    return EvalObservation(metrics={"exact": rs / 1000.0})
                return EvalObservation(
                    metrics={
                        "exact": PairedBinary.from_outcomes(
                            [i < rs for i in range(1000)],
                            [i < cs for i in range(1000)],
                        )
                    },
                    accuracy_passed=True,
                )

            c_base = Candidate.from_path("base", art_base)
            c_a = Candidate.from_path("A", art_a)
            c_b = Candidate.from_path("B", art_b)
            prov = SessionProvenanceSpec.from_paths(dataset_path=ds_file, evaluator_path=ev_file)
            run_dir = root / "run"

            with EvalLoop(
                baseline=c_base,
                evaluate=evaluate,
                objectives=Objective("exact", modality="paired_binary"),
                session_provenance=prov,
                run_dir=run_dir,
            ) as loop:
                self.assertEqual(loop.evaluate(c_a).decision, "Promote")
                vp_ok = loop.verify_provenance()
                self.assertTrue(vp_ok["verified"])
                self.assertEqual(
                    vp_ok["verification_scope"],
                    {"dataset": "live_path_hashed", "evaluator": "live_path_hashed", "artifacts": "live_hashed"},
                )

                # Mutate dataset mid-session so B would jump 40% -> 90%
                ds_file.write_text('{"mode": "refreshed"}\n', encoding="utf-8")
                vp_bad = loop.verify_provenance()
                self.assertFalse(vp_bad["verified"])
                self.assertFalse(vp_bad["provenance_matched"])
                with self.assertRaises(EvalLoopStateError):
                    loop.evaluate(c_b)
                with self.assertRaises(EvalLoopStateError):
                    loop.export_bundle(root / "bad_bundle", dataset_path=ds_file, evaluator_path=ev_file)
                self.assertEqual(loop.best_candidate_id, "A")

            # Restore original dataset, delete sdk_manifest.json, verify resume fails closed then repair_manifest recovers Clean
            ds_file.write_text('{"mode": "orig"}\n', encoding="utf-8")
            (run_dir / "sdk_manifest.json").unlink()
            with self.assertRaises(FileNotFoundError):
                EvalLoop.resume(
                    run_dir,
                    candidates_by_id={"base": c_base, "A": c_a, "B": c_b},
                    evaluate=evaluate,
                    dataset_path=ds_file,
                    evaluator_path=ev_file,
                )
            rep = EvalLoop.repair_manifest(
                run_dir,
                candidates_by_id={"base": c_base, "A": c_a, "B": c_b},
                dataset_path=ds_file,
                evaluator_path=ev_file,
            )
            self.assertTrue(rep["repaired"])
            self.assertEqual(rep["best_snapshot_id"], "best-1")

            # Omitting dataset_path/evaluator_path on provenance-bound resume fails closed
            with self.assertRaises(EvalLoopStateError):
                EvalLoop.resume(
                    run_dir,
                    candidates_by_id={"base": c_base, "A": c_a, "B": c_b},
                    evaluate=evaluate,
                )

            with EvalLoop.resume(
                run_dir,
                candidates_by_id={"base": c_base, "A": c_a, "B": c_b},
                evaluate=evaluate,
                dataset_path=ds_file,
                evaluator_path=ev_file,
                input_check_mode="stat_fast",
            ) as restored:
                self.assertEqual(restored.recovery_outcome, "Clean")
                self.assertEqual(restored.best_candidate_id, "A")
                self.assertEqual(restored.evaluate(c_b).decision, "Revert")
                self.assertEqual(restored.best_candidate_id, "A")

    def test_v092_bundle_handoff_consistency_and_truthful_verification_scope(self) -> None:
        """Verify export_bundle pre-check, dual-mode verify_bundle (require_sdk_manifest), and truthful per-artifact verification_scope."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ds_file = root / "ds.json"
            ev_file = root / "ev.py"
            art_v0 = root / "v0.json"
            art_v1 = root / "v1.json"
            ds_file.write_text('{"k":1}\n', encoding="utf-8")
            ev_file.write_text("V=1\n", encoding="utf-8")
            art_v0.write_text('{"s":500}\n', encoding="utf-8")
            art_v1.write_text('{"s":750}\n', encoding="utf-8")

            def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
                rs = json.loads(Path(ref.payload).read_text(encoding="utf-8"))["s"]
                cs = json.loads(Path(cand.payload).read_text(encoding="utf-8"))["s"]
                if split == "calibrate":
                    return EvalObservation(metrics={"acc": rs / 1000.0})
                return EvalObservation(
                    metrics={"acc": PairedBinary.from_outcomes([i < rs for i in range(1000)], [i < cs for i in range(1000)])},
                    accuracy_passed=True,
                )

            c_v0 = Candidate.from_path("v0", art_v0)
            c_v1 = Candidate.from_path("v1", art_v1)
            prov = SessionProvenanceSpec.from_paths(dataset_path=ds_file, evaluator_path=ev_file)
            rdir = root / "run"
            bdir = root / "bundle"
            with EvalLoop(
                baseline=c_v0,
                evaluate=evaluate,
                objectives=Objective("acc", modality="paired_binary"),
                session_provenance=prov,
                run_dir=rdir,
            ) as loop:
                self.assertEqual(loop.evaluate(c_v1).decision, "Promote")
                # Truthful verification_scope: explicit_digest, mixed, not_checked
                vp_exp = loop.verify_provenance(
                    supplied_artifacts={"v0": sha256_file(art_v0), "v1": sha256_file(art_v1)}
                )
                self.assertTrue(vp_exp["verified"])
                self.assertEqual(vp_exp["verification_scope"]["artifacts"], "explicit_digest")
                self.assertEqual(
                    vp_exp["artifact_verification_origins"],
                    {"v0": "explicit_digest", "v1": "explicit_digest"},
                )
                vp_mix = loop.verify_provenance(
                    supplied_artifacts={"v0": art_v0, "v1": sha256_file(art_v1)}
                )
                self.assertTrue(vp_mix["verified"])
                self.assertEqual(vp_mix["verification_scope"]["artifacts"], "mixed")
                self.assertEqual(
                    vp_mix["artifact_verification_origins"],
                    {"v0": "live_hashed", "v1": "explicit_digest"},
                )
                vp_none = loop.verify_provenance(supplied_artifacts={}, require_active_artifacts=False)
                self.assertTrue(vp_none["verified"])
                self.assertEqual(vp_none["verification_scope"]["artifacts"], "not_checked")

                loop.export_bundle(
                    bdir,
                    artifacts_by_id={"v0": art_v0, "v1": art_v1},
                    dataset_path=ds_file,
                    evaluator_path=ev_file,
                )

            # Corrupt sdk_manifest.json in exported bundle -> verify_bundle flags sdk_manifest_consistent=False & repair_recommended=True
            (bdir / "sdk_manifest.json").write_text("{corrupt", encoding="utf-8")
            vb_strict = EvalLoop.verify_bundle(bdir)
            self.assertFalse(vb_strict["verified"])
            self.assertTrue(vb_strict["wal_and_artifacts_verified"])
            self.assertFalse(vb_strict["sdk_manifest_consistent"])
            self.assertTrue(vb_strict["repair_recommended"])

            # Pure-native audit mode (require_sdk_manifest=False) succeeds while still surfacing sdk_manifest_consistent=False
            vb_native = EvalLoop.verify_bundle(bdir, require_sdk_manifest=False)
            self.assertTrue(vb_native["verified"])
            self.assertTrue(vb_native["wal_and_artifacts_verified"])
            self.assertFalse(vb_native["sdk_manifest_consistent"])
            self.assertTrue(vb_native["repair_recommended"])

            # Repair and re-verify -> verified=True, sdk_manifest_consistent=True
            b_v0 = bdir / "artifacts" / "v0" / "v0.json"
            b_v1 = bdir / "artifacts" / "v1" / "v1.json"
            b_ds = bdir / "dataset" / "ds.json"
            b_ev = bdir / "evaluator" / "ev.py"
            rep = EvalLoop.repair_manifest(
                bdir,
                candidates_by_id={"v0": Candidate.from_path("v0", b_v0), "v1": Candidate.from_path("v1", b_v1)},
                dataset_path=b_ds,
                evaluator_path=b_ev,
            )
            self.assertTrue(rep["repaired"])
            self.assertEqual(rep["verification_scope"]["artifacts"], "live_hashed")
            vb_after = EvalLoop.verify_bundle(bdir)
            self.assertTrue(vb_after["verified"])
            self.assertTrue(vb_after["sdk_manifest_consistent"])
            self.assertFalse(vb_after["repair_recommended"])

            # Verify Candidate.params supports native Python int/float/bool/str -> MoonBit ParamValue (Number/Flag/Text)
            with EvalLoop.resume(
                bdir,
                candidates_by_id={
                    "v0": Candidate.from_path("v0", b_v0),
                    "v1": Candidate.from_path("v1", b_v1),
                },
                evaluate=evaluate,
                dataset_path=b_ds,
                evaluator_path=b_ev,
            ) as resumed:
                c_params = Candidate.from_path(
                    "v2",
                    b_v1,
                    params={"patch_bytes": 1280, "ratio": 0.95, "strict": True, "tag": "ok"},
                )
                out_p = resumed.evaluate(c_params)
                self.assertIn(out_p.decision, ("Revert", "Promote"))

    def test_v093_export_bundle_rejects_mutated_reverted_artifact(self) -> None:
        """Verify export_bundle() fails closed with candidate ID if even a reverted artifact was mutated on disk."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ds_file = root / "ds.json"
            ev_file = root / "ev.py"
            art_v0 = root / "v0.json"
            art_win = root / "win.json"
            art_rev = root / "rev.json"
            ds_file.write_text('{"n":1000}\n', encoding="utf-8")
            ev_file.write_text("VER=1\n", encoding="utf-8")
            art_v0.write_text('{"score": 500}\n', encoding="utf-8")
            art_win.write_text('{"score": 760}\n', encoding="utf-8")
            art_rev.write_text('{"score": 450}\n', encoding="utf-8")

            def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
                r_s = json.loads(Path(ref.artifact_path).read_text(encoding="utf-8"))["score"]
                c_s = json.loads(Path(cand.artifact_path).read_text(encoding="utf-8"))["score"]
                if split == "calibrate":
                    return EvalObservation(metrics={"acc": r_s / 1000.0})
                return EvalObservation(
                    metrics={"acc": PairedBinary.from_outcomes([i < r_s for i in range(1000)], [i < c_s for i in range(1000)])},
                    accuracy_passed=True,
                )

            prov = SessionProvenanceSpec.from_paths(dataset_path=ds_file, evaluator_path=ev_file)
            c0 = Candidate.from_path("v0", art_v0)
            c_win = Candidate.from_path("c_win", art_win, track="algorithm")
            c_rev = Candidate.from_path("c_rev", art_rev, track="tuning")

            with EvalLoop(
                baseline=c0,
                evaluate=evaluate,
                objectives=Objective("acc", modality="paired_binary"),
                session_provenance=prov,
                run_dir=root / "run",
            ) as loop:
                self.assertEqual(loop.evaluate(c_win).decision, "Promote")
                self.assertEqual(loop.evaluate(c_rev).decision, "Revert")

                # Mutate the reverted artifact B on disk -> exporting all artifacts must fail fast naming 'c_rev'
                art_rev.write_text('{"score": 999}\n', encoding="utf-8")
                bad_bundle = root / "bad_bundle"
                with self.assertRaises(EvalLoopStateError) as ctx:
                    loop.export_bundle(
                        bad_bundle,
                        artifacts_by_id={"v0": art_v0, "c_win": art_win, "c_rev": art_rev},
                        dataset_path=ds_file,
                        evaluator_path=ev_file,
                    )
                self.assertIn("c_rev", str(ctx.exception))
                self.assertFalse(bad_bundle.exists())

                # Exporting only active untampered artifacts still succeeds and passes verify_bundle()
                ok_bundle = root / "ok_bundle"
                loop.export_bundle(
                    ok_bundle,
                    artifacts_by_id={"v0": art_v0, "c_win": art_win},
                    dataset_path=ds_file,
                    evaluator_path=ev_file,
                    extra_metadata={"runner_note": "v0.9.3-unit"},
                )
            vb = EvalLoop.verify_bundle(ok_bundle)
            self.assertTrue(vb["verified"], vb)
            bman = json.loads((ok_bundle / "bundle_manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(bman.get("metadata", {}).get("runner_note"), "v0.9.3-unit")


if __name__ == "__main__":
    unittest.main()
