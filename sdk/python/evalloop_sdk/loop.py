"""High-level four-element `EvalLoop` orchestrator for external Python projects."""

from __future__ import annotations

import json
import tempfile
import uuid
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

from .client import EvalLoopError, EvalLoopMcpClient, EvalLoopProtocolError, EvalLoopStateError
from .types import (
    AbaSamples,
    Candidate,
    Constraint,
    EvalObservation,
    EvalOutcome,
    MetricValue,
    Objective,
    PairedBinary,
    Scalar,
)

DEFAULT_TRACKS = (
    "default",
    "algorithm",
    "lexical",
    "compact",
    "cleanup",
    "memory",
    "prompt",
    "rerank",
    "kernel",
    "tuning",
)


def _head(val: Any) -> str:
    if isinstance(val, list) and val:
        return str(val[0])
    return str(val)


def _normalize_mode(mode: str) -> str:
    m = mode.strip().lower()
    if m in ("chained_best", "chainedbest", "chained", "iterative"):
        return "ChainedBest"
    if m in ("fixed_baseline", "fixedbaseline", "fixed", "leaderboard"):
        return "FixedBaseline"
    raise ValueError(f"Unsupported mode '{mode}'; expected 'chained_best' or 'fixed_baseline'")


def _encode_params(params: dict[str, Any] | None, fallback_variant: str) -> dict[str, Any]:
    encoded: dict[str, Any] = {"variant": ["Text", fallback_variant]}
    if params:
        for k, v in params.items():
            if isinstance(v, list) and len(v) == 2 and v[0] in ("Text", "Numeric", "Bool"):
                encoded[k] = v
            elif isinstance(v, bool):
                encoded[k] = ["Bool", v]
            elif isinstance(v, (int, float)):
                encoded[k] = ["Numeric", float(v)]
            else:
                encoded[k] = ["Text", str(v)]
    return encoded


class EvalLoop:
    """Four-element scientific experiment runner backed by native `evalloop mcp`.

    Developers provide:
      1. `baseline`: initial reference `Candidate`
      2. `evaluate`: callback `(reference, candidate, split) -> EvalObservation`
      3. `objectives`: one or more `Objective` specs
      4. `constraints`: optional `Constraint.hard(...)` / `Constraint.guard(...)` specs

    EvalLoop manages statistical testing, explicit `baseline_snapshot_id` reference
    binding, modality freezing, lazy holdout gating, admission/reversion, and
    crash-safe WAL recovery automatically.
    """

    def __init__(
        self,
        *,
        baseline: Candidate,
        evaluate: Callable[[Candidate, Candidate, str], EvalObservation],
        objectives: Objective | Sequence[Objective],
        constraints: Sequence[Constraint] = (),
        mode: str = "chained_best",
        holdout: bool = False,
        holdout_max_regression: float = 0.02,
        holdout_max_retests: int = 1,
        holdout_manifest_sha256: str | None = None,
        alpha: float = 0.05,
        max_drift_ratio: float = 0.08,
        warmup_drop: int = 0,
        max_evals: int = 40,
        max_fix_attempts: int = 0,
        goal_metric: float | None = None,
        tracks: Sequence[str] | None = None,
        run_dir: str | Path | None = None,
        session_id: str | None = None,
        title: str | None = None,
        binary: str | Path | None = None,
        allow_pareto_tradeoff: bool = False,
        require_confirmation: bool = False,
        bootstrap_resamples: int = 400,
        seed: int = 20270801,
        baseline_observation: EvalObservation | None = None,
        _resume_state: dict[str, Any] | None = None,
    ) -> None:
        self._evaluate_fn = evaluate
        self._temp_dir: tempfile.TemporaryDirectory[str] | None = None
        if run_dir is None:
            self._temp_dir = tempfile.TemporaryDirectory(prefix="evalloop_sdk_")
            self.run_dir = Path(self._temp_dir.name)
        else:
            self.run_dir = Path(run_dir)
            self.run_dir.mkdir(parents=True, exist_ok=True)

        self.mode = _normalize_mode(mode)
        self.baseline = baseline
        self._candidates: dict[str, Candidate] = {baseline.id: baseline}
        self._snapshot_to_candidate: dict[str, str] = {}
        self._pending_candidate: Candidate | None = None
        self._pending_ref_snapshot: str | None = None
        self._round_counter = 0
        self.history: list[EvalOutcome] = []
        self.recovery_outcome: str = "Fresh"
        self.holdout_manifest_sha256 = holdout_manifest_sha256

        if _resume_state is not None:
            self._config: dict[str, Any] = _resume_state["config"]
            self._metric_specs: list[dict[str, Any]] = self._config["metrics"]
            self._spec_by_id: dict[str, dict[str, Any]] = {
                m["metric_id"]: m for m in self._metric_specs
            }
            self._primary_objective_id: str = self._metric_specs[0]["metric_id"]
            self._primary_direction: str = self._config["direction"]
            self._candidates.update(_resume_state["candidates"])
            self._snapshot_to_candidate = dict(_resume_state["snapshot_to_candidate"])
            self._round_counter = int(_resume_state.get("round_counter", 0))
            self.holdout_manifest_sha256 = _resume_state.get("holdout_manifest_sha256")
            self._client = EvalLoopMcpClient(binary, run_dir=self.run_dir)
            wal_text = (self.run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
            rec = self._client.call_tool(
                "evalloop_recover_wal", {"config": self._config, "wal_jsonl": wal_text}
            )
            self.recovery_outcome = _head(rec.get("recovery_outcome", "Unknown"))
            st = rec["status"]
            self._last_status: dict[str, Any] = st
            pending_cid = _resume_state.get("pending_candidate_id")
            if pending_cid and pending_cid in self._candidates and _head(st.get("phase")) == "AwaitingHoldout":
                self._pending_candidate = self._candidates[pending_cid]
                self._pending_ref_snapshot = st.get("expected_baseline_snapshot_id")
            return

        obj_list = [objectives] if isinstance(objectives, Objective) else list(objectives)
        if not obj_list:
            raise ValueError("EvalLoop requires at least one Objective")
        con_list = list(constraints)
        self._metric_specs = [o.to_metric_spec() for o in obj_list] + [
            c.to_metric_spec() for c in con_list
        ]
        self._spec_by_id = {m["metric_id"]: m for m in self._metric_specs}
        self._primary_objective_id = self._metric_specs[0]["metric_id"]
        self._primary_direction = self._metric_specs[0]["direction"]

        track_names = list(dict.fromkeys(list(tracks or DEFAULT_TRACKS) + [baseline.track]))
        self._config = self._build_config(
            session_id=session_id or f"sdk-{uuid.uuid4().hex[:10]}",
            title=title or f"EvalLoop SDK ({self._primary_objective_id})",
            track_names=track_names,
            holdout=holdout,
            holdout_max_regression=holdout_max_regression,
            holdout_max_retests=holdout_max_retests,
            holdout_manifest_sha256=holdout_manifest_sha256,
            alpha=alpha,
            max_drift_ratio=max_drift_ratio,
            warmup_drop=warmup_drop,
            max_evals=max_evals,
            max_fix_attempts=max_fix_attempts,
            goal_metric=goal_metric,
            allow_pareto_tradeoff=allow_pareto_tradeoff,
            require_confirmation=require_confirmation,
            bootstrap_resamples=bootstrap_resamples,
            seed=seed,
        )

        self._client = EvalLoopMcpClient(binary, run_dir=self.run_dir)
        try:
            self._client.call_tool("evalloop_init_session", {"config": self._config})
            cal_obs = baseline_observation or self._evaluate_fn(baseline, baseline, "calibrate")
            cal_samples = self._extract_baseline_samples(cal_obs, warmup_drop=warmup_drop)
            cal_args: dict[str, Any] = {
                "snapshot_id": baseline.id,
                "case_samples": cal_samples,
                "bottlenecks": [m["metric_id"] for m in self._metric_specs[:2]],
            }
            if cal_obs.environment is not None:
                cal_args["environment"] = cal_obs.environment
            cal_res = self._client.call_tool("evalloop_calibrate_baseline", cal_args)
            self._last_status = cal_res["status"]
            self._snapshot_to_candidate[baseline.id] = baseline.id
            self._save_manifest()
        except Exception:
            self.close()
            raise

    def _build_config(
        self,
        *,
        session_id: str,
        title: str,
        track_names: list[str],
        holdout: bool,
        holdout_max_regression: float,
        holdout_max_retests: int,
        holdout_manifest_sha256: str | None,
        alpha: float,
        max_drift_ratio: float,
        warmup_drop: int,
        max_evals: int,
        max_fix_attempts: int,
        goal_metric: float | None,
        allow_pareto_tradeoff: bool,
        require_confirmation: bool,
        bootstrap_resamples: int,
        seed: int,
    ) -> dict[str, Any]:
        n_metrics = len(self._metric_specs)
        cases = []
        for idx, m in enumerate(self._metric_specs):
            role = "Primary" if m["role"] == "Objective" else "Guard"
            w = round(1.0 / n_metrics, 6)
            if idx == 0:
                w = round(1.0 - w * (n_metrics - 1), 6)
            cases.append(
                {
                    "case_id": m["metric_id"],
                    "weight": max(w, 0.01),
                    "role": role,
                    "max_regression_ratio": 0.02,
                }
            )
        cfg: dict[str, Any] = {
            "session_id": session_id,
            "title": title,
            "description": "Managed by EvalLoop Python SDK v0.8.0",
            "direction": self._primary_direction,
            "max_evals": int(max_evals),
            "max_fix_attempts": int(max_fix_attempts),
            "aba": {
                "direction": self._primary_direction,
                "max_drift_ratio": float(max_drift_ratio),
                "noise_multiplier": 2.0,
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.01,
                "max_regression_ratio": 0.02,
                "alpha": float(alpha),
                "require_significance": True,
                "bootstrap_resamples": int(bootstrap_resamples),
                "seed": str(int(seed)),
                "warmup_drop": int(warmup_drop),
                "min_samples_per_window": 3,
            },
            "gate": {
                "tracks": [
                    {
                        "name": t,
                        "max_proposals": max(12, int(max_evals)),
                        "max_consecutive_failures": max(4, int(max_evals)),
                    }
                    for t in track_names
                ],
                "global_proposal_budget": max(24, int(max_evals) * 2),
                "top_bottlenecks": [m["metric_id"] for m in self._metric_specs[:2]],
                "allowed_files": ["candidate"],
                "param_schemas": [
                    {"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 128}]}
                ],
                "strict_params": False,
                "permanent_blacklist": [],
            },
            "cases": cases,
            "require_confirmation_run": bool(require_confirmation),
            "scoring_mode": "GeometricMean",
            "enforce_environment_match": False,
            "metrics": self._metric_specs,
            "allow_pareto_tradeoff": bool(allow_pareto_tradeoff),
            "comparison_mode": self.mode,
            "require_baseline_snapshot_id": True,
        }
        if goal_metric is not None:
            cfg["goal_metric"] = float(goal_metric)
        if holdout:
            ho_cfg: dict[str, Any] = {
                "enabled": True,
                "min_cases": 1,
                "max_case_regression_ratio": float(holdout_max_regression),
                "max_aggregate_regression_ratio": float(holdout_max_regression),
                "max_tail_regression_ratio": 0.25,
                "scoring_mode": "GeometricMean",
                "max_retests": int(holdout_max_retests),
            }
            if holdout_manifest_sha256:
                ho_cfg["manifest_sha256"] = holdout_manifest_sha256
            cfg["holdout"] = ho_cfg
        return cfg

    def _extract_baseline_samples(
        self, obs: EvalObservation, *, warmup_drop: int
    ) -> dict[str, list[float]]:
        samples: dict[str, list[float]] = {}
        min_n = max(6, warmup_drop + 3)
        for spec in self._metric_specs:
            mid = spec["metric_id"]
            if mid not in obs.metrics:
                raise ValueError(f"Baseline observation is missing configured metric '{mid}'")
            val = obs.metrics[mid]
            mod = spec["modality"]
            if isinstance(val, PairedBinary):
                samples[mid] = [float(val.baseline_rate)] * min_n
            elif isinstance(val, AbaSamples):
                samples[mid] = [float(x) for x in val.a1]
            elif isinstance(val, Scalar):
                samples[mid] = val.baseline_samples()
            elif isinstance(val, (list, tuple)):
                xs = [float(x) for x in val]
                if not xs:
                    raise ValueError(f"Baseline observation list for '{mid}' must be non-empty")
                samples[mid] = xs
            elif isinstance(val, (int, float)):
                samples[mid] = [float(val)] if mod == "DeterministicScalar" else [float(val)] * min_n
            else:
                raise TypeError(f"Unsupported metric value for '{mid}': {type(val).__name__}")
        return samples

    def _pack_observation(
        self, obs: EvalObservation
    ) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        measurements: list[dict[str, Any]] = []
        pb_measurements: list[dict[str, Any]] = []
        for spec in self._metric_specs:
            mid = spec["metric_id"]
            if mid not in obs.metrics:
                raise ValueError(f"Evaluation observation is missing configured metric '{mid}'")
            val: MetricValue = obs.metrics[mid]
            if isinstance(val, PairedBinary):
                pb_measurements.append(val.to_mcp_entry(mid))
            elif isinstance(val, AbaSamples):
                measurements.append(val.to_mcp_entry(mid))
            elif isinstance(val, Scalar):
                measurements.append(val.to_mcp_entry(mid))
            elif isinstance(val, (int, float)):
                measurements.append(Scalar(float(val), float(val)).to_mcp_entry(mid))
            else:
                raise TypeError(f"Unsupported metric value for '{mid}': {type(val).__name__}")
        return measurements, pb_measurements

    def _save_manifest(self) -> None:
        manifest = {
            "sdk_version": "0.8.0",
            "mode": self.mode,
            "baseline_id": self.baseline.id,
            "config": self._config,
            "snapshot_to_candidate": self._snapshot_to_candidate,
            "round_counter": self._round_counter,
            "pending_candidate_id": self._pending_candidate.id if self._pending_candidate else None,
            "holdout_manifest_sha256": self.holdout_manifest_sha256,
        }
        (self.run_dir / "sdk_manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )

    @property
    def best_snapshot_id(self) -> str | None:
        return self._last_status.get("best_snapshot_id")

    @property
    def best_candidate_id(self) -> str | None:
        snap = self.best_snapshot_id
        if snap is None:
            return None
        return self._snapshot_to_candidate.get(snap, snap)

    @property
    def best_candidate(self) -> Candidate:
        cid = self.best_candidate_id
        if cid is not None and cid in self._candidates:
            return self._candidates[cid]
        return self.baseline

    @property
    def expected_reference_snapshot_id(self) -> str:
        ref = self._last_status.get("expected_baseline_snapshot_id")
        if not ref:
            raise EvalLoopStateError("Session has no calibrated reference snapshot")
        return str(ref)

    @property
    def current_reference(self) -> Candidate:
        snap = self.expected_reference_snapshot_id
        cid = self._snapshot_to_candidate.get(snap)
        if cid is not None and cid in self._candidates:
            return self._candidates[cid]
        return self.baseline

    @property
    def phase(self) -> str:
        return _head(self._last_status.get("phase", "Unknown"))

    def status(self) -> dict[str, Any]:
        st = self._client.call_tool("evalloop_get_status", {})["status"]
        self._last_status = st
        return st

    def evaluate(self, candidate: Candidate) -> EvalOutcome:
        """Propose, evaluate, holdout-gate (if enabled), and settle one candidate."""
        st = self.status()
        cur_phase = _head(st.get("phase"))
        if cur_phase != "Ready":
            raise EvalLoopStateError(
                f"Cannot evaluate new candidate '{candidate.id}' while session phase is '{cur_phase}'. "
                "Settle pending holdout via retest_holdout() or start a new session if Halted."
            )

        self._candidates[candidate.id] = candidate
        ref_snap = self.expected_reference_snapshot_id
        ref_cand = self.current_reference
        self._round_counter += 1
        r_idx = self._round_counter

        track = candidate.track if candidate.track else "default"
        known_tracks = {t["name"] for t in self._config["gate"]["tracks"]}
        if track not in known_tracks:
            raise ValueError(
                f"Candidate track '{track}' is not in configured tracks {sorted(known_tracks)}; "
                "pass `tracks=[...]` to EvalLoop(...) or use track='default'."
            )

        default_min_gain = float(self._metric_specs[0].get("min_rel_gain", 0.01))
        if default_min_gain <= 0.0:
            default_min_gain = 0.01
        hyp: dict[str, Any] = {
            "hypothesis_id": candidate.id,
            "track": track,
            "title": candidate.title or candidate.id,
            "mechanism": candidate.mechanism or f"candidate {candidate.id}",
            "target_metric": self._primary_objective_id,
            "params": _encode_params(candidate.params, candidate.id),
            "target_files": candidate.target_files or ["candidate"],
            "patch_content": candidate.patch_content if candidate.patch_content is not None else candidate.id,
            "falsification": {
                "expected_direction": self._primary_direction,
                "min_expected_rel_gain": (
                    float(candidate.min_expected_rel_gain)
                    if candidate.min_expected_rel_gain is not None
                    else default_min_gain
                ),
                "falsify_if": "no statistically verified gain or constraint violation",
                "guard_invariants": [m["metric_id"] for m in self._metric_specs],
            },
        }
        prop_res = self._client.call_tool("evalloop_propose_hypothesis", {"hypothesis": hyp})
        self._last_status = prop_res["status"]
        admit = prop_res.get("admission", prop_res.get("decision"))
        if _head(admit) != "Admitted":
            outcome = EvalOutcome(
                candidate_id=candidate.id,
                reference_id=ref_cand.id,
                reference_snapshot_id=ref_snap,
                decision="GateRejected",
                statistical_verdict="GateRejected",
                holdout_verdict=None,
                holdout_category=None,
                best_snapshot_id=self.best_snapshot_id,
                best_candidate_id=self.best_candidate_id,
                best_metric=self._last_status.get("best_metric"),
                explanation=f"Admission gate rejected '{candidate.id}' without spending benchmark compute: {admit}",
                raw_dev=prop_res,
                raw_holdout=None,
                status=self._last_status,
            )
            self.history.append(outcome)
            self._save_manifest()
            return outcome

        obs_dev = self._evaluate_fn(ref_cand, candidate, "dev")
        meas, pbs = self._pack_observation(obs_dev)
        dev_args: dict[str, Any] = {
            "job_id": f"{candidate.id}-r{r_idx}-dev",
            "baseline_snapshot_id": ref_snap,
            "accuracy_status": obs_dev.resolved_accuracy_status,
            "measurements": meas,
            "paired_binary_measurements": pbs,
            "new_bottlenecks": obs_dev.new_bottlenecks,
        }
        if obs_dev.environment is not None:
            dev_args["environment"] = obs_dev.environment
        if obs_dev.observed_mechanisms is not None:
            dev_args["observed_mechanisms"] = obs_dev.observed_mechanisms

        dev_res = self._client.call_tool("evalloop_evaluate_multi_objective", dev_args)
        self._last_status = dev_res["status"]
        dev_decision = _head(dev_res["final_decision"])
        stat_verdict = _head(dev_res["statistical_verdict"])
        explanation = dev_res.get("decision", {}).get("reason", dev_decision)

        ho_res: dict[str, Any] | None = None
        ho_verdict: str | None = None
        ho_category: str | None = None
        final_decision = dev_decision

        if dev_decision == "PendingHoldout":
            self._pending_candidate = candidate
            self._pending_ref_snapshot = ref_snap
            self._save_manifest()
            ho_res, ho_verdict, ho_category, final_decision, explanation = self._run_holdout_step(
                ref_cand=ref_cand,
                candidate=candidate,
                ref_snap=ref_snap,
                job_id=f"{candidate.id}-r{r_idx}-ho1",
            )

        if final_decision == "Promote":
            new_snap = self._last_status.get("best_snapshot_id")
            if new_snap:
                self._snapshot_to_candidate[new_snap] = candidate.id
            self._pending_candidate = None
            self._pending_ref_snapshot = None
        elif final_decision != "PendingHoldout":
            self._pending_candidate = None
            self._pending_ref_snapshot = None

        self._save_manifest()
        outcome = EvalOutcome(
            candidate_id=candidate.id,
            reference_id=ref_cand.id,
            reference_snapshot_id=ref_snap,
            decision=final_decision,
            statistical_verdict=stat_verdict,
            holdout_verdict=ho_verdict,
            holdout_category=ho_category,
            best_snapshot_id=self.best_snapshot_id,
            best_candidate_id=self.best_candidate_id,
            best_metric=self._last_status.get("best_metric"),
            explanation=explanation,
            raw_dev=dev_res,
            raw_holdout=ho_res,
            status=self._last_status,
        )
        self.history.append(outcome)
        return outcome

    def _run_holdout_step(
        self,
        *,
        ref_cand: Candidate,
        candidate: Candidate,
        ref_snap: str,
        job_id: str,
    ) -> tuple[dict[str, Any], str, str, str, str]:
        obs_ho = self._evaluate_fn(ref_cand, candidate, "holdout")
        ho_meas, ho_pbs = self._pack_observation(obs_ho)
        ho_case: dict[str, Any] = {
            "case_id": "sdk_private_holdout",
            "weight": 1.0,
            "accuracy_status": obs_ho.resolved_accuracy_status,
            "measurements": ho_meas,
            "paired_binary_measurements": ho_pbs,
        }
        ho_args: dict[str, Any] = {
            "job_id": job_id,
            "baseline_snapshot_id": ref_snap,
            "cases": [ho_case],
        }
        if self.holdout_manifest_sha256:
            ho_args["manifest_sha256"] = self.holdout_manifest_sha256
        if obs_ho.environment is not None:
            ho_args["environment"] = obs_ho.environment

        ho_res = self._client.call_tool("evalloop_evaluate_multi_objective_holdout", ho_args)
        self._last_status = ho_res["status"]
        ho_obj = ho_res.get("holdout", ho_res)
        ho_verdict = str(ho_obj["verdict"])
        ho_category = str(ho_obj["category"])
        final_decision = _head(ho_obj.get("final_decision", ho_res.get("final_decision")))
        explanation = str(ho_obj.get("summary", final_decision))
        return ho_res, ho_verdict, ho_category, final_decision, explanation

    def retest_holdout(self, candidate: Candidate | None = None) -> EvalOutcome:
        """Re-run private holdout for the candidate currently awaiting Retest."""
        st = self.status()
        if _head(st.get("phase")) != "AwaitingHoldout":
            raise EvalLoopStateError(
                f"retest_holdout() requires phase AwaitingHoldout, got '{_head(st.get('phase'))}'"
            )
        cand = candidate or self._pending_candidate
        if cand is None:
            raise EvalLoopStateError("Pending candidate not registered; pass `candidate=` explicitly.")
        ref_snap = self.expected_reference_snapshot_id
        ref_cand = self.current_reference
        self._round_counter += 1
        ho_res, ho_verdict, ho_category, final_decision, explanation = self._run_holdout_step(
            ref_cand=ref_cand,
            candidate=cand,
            ref_snap=ref_snap,
            job_id=f"{cand.id}-r{self._round_counter}-ho-retest",
        )
        if final_decision == "Promote":
            new_snap = self._last_status.get("best_snapshot_id")
            if new_snap:
                self._snapshot_to_candidate[new_snap] = cand.id
            self._pending_candidate = None
            self._pending_ref_snapshot = None
        elif final_decision != "PendingHoldout":
            self._pending_candidate = None
            self._pending_ref_snapshot = None
        self._save_manifest()
        outcome = EvalOutcome(
            candidate_id=cand.id,
            reference_id=ref_cand.id,
            reference_snapshot_id=ref_snap,
            decision=final_decision,
            statistical_verdict="HoldoutRetest",
            holdout_verdict=ho_verdict,
            holdout_category=ho_category,
            best_snapshot_id=self.best_snapshot_id,
            best_candidate_id=self.best_candidate_id,
            best_metric=self._last_status.get("best_metric"),
            explanation=explanation,
            raw_dev=None,
            raw_holdout=ho_res,
            status=self._last_status,
        )
        self.history.append(outcome)
        return outcome

    def report(self, *, format: str = "markdown") -> str:
        """Generate an auditable Markdown or self-contained HTML session report."""
        res = self._client.call_tool("evalloop_generate_report", {"format": format})
        return str(res["content"])

    @classmethod
    def resume(
        cls,
        run_dir: str | Path,
        *,
        candidates_by_id: Mapping[str, Candidate],
        evaluate: Callable[[Candidate, Candidate, str], EvalObservation],
        binary: str | Path | None = None,
    ) -> "EvalLoop":
        """Resume an existing session from `run_dir`, verifying WAL integrity via `evalloop_recover_wal`."""
        rdir = Path(run_dir)
        manifest_path = rdir / "sdk_manifest.json"
        if not manifest_path.exists():
            raise FileNotFoundError(f"Missing SDK manifest at {manifest_path}")
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        base_id = manifest["baseline_id"]
        if base_id not in candidates_by_id:
            raise KeyError(f"candidates_by_id is missing baseline '{base_id}'")
        return cls(
            baseline=candidates_by_id[base_id],
            evaluate=evaluate,
            objectives=Objective("_resume_placeholder"),
            mode=manifest.get("mode", "ChainedBest"),
            run_dir=rdir,
            binary=binary,
            _resume_state={
                "config": manifest["config"],
                "candidates": dict(candidates_by_id),
                "snapshot_to_candidate": manifest["snapshot_to_candidate"],
                "round_counter": manifest.get("round_counter", 0),
                "pending_candidate_id": manifest.get("pending_candidate_id"),
                "holdout_manifest_sha256": manifest.get("holdout_manifest_sha256"),
            },
        )

    def close(self) -> None:
        if hasattr(self, "_client") and self._client is not None:
            self._client.close()
        if self._temp_dir is not None:
            self._temp_dir.cleanup()
            self._temp_dir = None

    def __enter__(self) -> "EvalLoop":
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()
