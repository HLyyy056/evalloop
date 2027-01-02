"""Unit & native MCP integration tests for the EvalLoop v0.8.1 Python SDK."""

from __future__ import annotations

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
    compute_candidate_digest,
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


if __name__ == "__main__":
    unittest.main()
