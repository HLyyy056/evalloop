"""High-level four-element `EvalLoop` orchestrator for external Python projects."""

from __future__ import annotations

import json
import re
import shutil
import tempfile
import uuid
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

from .client import EvalLoopError, EvalLoopMcpClient, EvalLoopProtocolError, EvalLoopStateError
from .provenance import SessionProvenanceSpec, sha256_file, sha256_tree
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
    compute_candidate_digest,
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

_GENERATED_SNAPSHOT_RE = re.compile(r"best-[1-9][0-9]*")
_ACTIVE_PENDING_PHASES = (
    "PendingCandidate",
    "AwaitingConfirmation",
    "AwaitingHoldout",
    "Fixing",
    "Evaluating",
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


def _extract_promoted_snapshot_id(
    final_decision_raw: Any,
    status: dict[str, Any],
) -> str | None:
    if isinstance(final_decision_raw, list) and len(final_decision_raw) >= 2:
        payload = final_decision_raw[1]
        if isinstance(payload, dict) and payload.get("snapshot_id"):
            return str(payload["snapshot_id"])
    snap = status.get("best_snapshot_id")
    return str(snap) if snap else None


def _copy_portable_path(src: Path, dst: Path) -> None:
    if src.is_dir():
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(
            src,
            dst,
            ignore=shutil.ignore_patterns("__pycache__", ".git", ".DS_Store", "*.pyc", "*.pyo"),
        )
    elif src.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
    else:
        raise FileNotFoundError(f"Artifact/provenance path not found: {src}")


class EvalLoop:
    """Four-element scientific experiment runner backed by native `evalloop mcp`.

    Developers provide:
      1. `baseline`: initial reference `Candidate`
      2. `evaluate`: callback `(reference, candidate, split) -> EvalObservation`
      3. `objectives`: one or more `Objective` specs
      4. `constraints`: optional `Constraint.hard(...)` / `Constraint.guard(...)` specs

    EvalLoop manages statistical testing, explicit `baseline_snapshot_id` reference
    binding, WAL-chained `SessionProvenance` & `ArtifactDigest` verification,
    modality freezing, independent confirmation runs (`confirm()`), lazy holdout
    gating (`retest_holdout()`), exception recovery (`resume_pending()` /
    `cancel_pending()`), portable cross-machine verification bundles
    (`export_bundle()` / `verify_bundle()`), and crash-safe WAL recovery.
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
        fingerprint_fn: Callable[[Candidate], str] | None = None,
        provenance: Mapping[str, str] | None = None,
        session_provenance: SessionProvenanceSpec | None = None,
        require_artifact_digests: bool = True,
        _resume_state: dict[str, Any] | None = None,
    ) -> None:
        if _GENERATED_SNAPSHOT_RE.fullmatch(baseline.id):
            raise ValueError(
                f"Baseline id {baseline.id!r} collides with the engine's generated 'best-N' snapshot namespace"
            )
        self._evaluate_fn = evaluate
        self._fingerprint_fn = fingerprint_fn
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
        self._candidate_digests: dict[str, str] = {}
        self._snapshot_to_candidate: dict[str, str] = {}
        self._pending_candidate: Candidate | None = None
        self._pending_ref_snapshot: str | None = None
        self._pending_phase: str | None = None
        self._round_counter = 0
        self.history: list[EvalOutcome] = []
        self.recovery_outcome: str = "Fresh"
        self.holdout_manifest_sha256 = holdout_manifest_sha256
        self._provenance: dict[str, str] = {
            str(k): str(v) for k, v in (provenance or {}).items()
        }
        self._session_provenance: SessionProvenanceSpec | None = session_provenance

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
            self._candidate_digests = dict(_resume_state.get("candidate_digests") or {})
            self._round_counter = int(_resume_state.get("round_counter", 0))
            self.holdout_manifest_sha256 = _resume_state.get("holdout_manifest_sha256")
            self._provenance = {
                str(k): str(v) for k, v in (_resume_state.get("provenance") or {}).items()
            }
            if isinstance(self._config.get("provenance"), Mapping):
                self._session_provenance = SessionProvenanceSpec.from_engine_json(
                    self._config["provenance"]
                )
            wal_text = (self.run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
            self._client = EvalLoopMcpClient(binary, run_dir=self.run_dir)
            try:
                rec = self._client.call_tool(
                    "evalloop_recover_wal", {"config": self._config, "wal_jsonl": wal_text}
                )
                self.recovery_outcome = _head(rec.get("recovery_outcome", "Unknown"))
                self._last_status: dict[str, Any] = rec["status"]
                self._validate_restored_bindings(
                    wal_text=wal_text,
                    pending_id=_resume_state.get("pending_candidate_id"),
                    pending_ref=_resume_state.get("pending_ref_snapshot"),
                    has_digest_manifest=bool(_resume_state.get("has_digest_manifest", False)),
                    expected_provenance=_resume_state.get("expected_provenance"),
                    expected_session_provenance=_resume_state.get("expected_session_provenance"),
                    expected_dataset_sha256=_resume_state.get("expected_dataset_sha256"),
                    expected_evaluator_sha256=_resume_state.get("expected_evaluator_sha256"),
                )
            except BaseException:
                self.close()
                raise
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
            session_provenance=session_provenance,
            require_artifact_digests=require_artifact_digests,
        )

        baseline_digest = self._digest_of(baseline)
        self._client = EvalLoopMcpClient(binary, run_dir=self.run_dir)
        try:
            self._client.call_tool("evalloop_init_session", {"config": self._config})
            cal_obs = baseline_observation or self._evaluate_fn(baseline, baseline, "calibrate")
            cal_samples = self._extract_baseline_samples(cal_obs, warmup_drop=warmup_drop)
            cal_args: dict[str, Any] = {
                "snapshot_id": baseline.id,
                "case_samples": cal_samples,
                "bottlenecks": [m["metric_id"] for m in self._metric_specs[:2]],
                "artifact_digest": {
                    "artifact_id": baseline.id,
                    "content_sha256": baseline_digest,
                },
            }
            if cal_obs.environment is not None:
                cal_args["environment"] = cal_obs.environment
            cal_res = self._client.call_tool("evalloop_calibrate_baseline", cal_args)
            self._last_status = cal_res["status"]
            self._snapshot_to_candidate[baseline.id] = baseline.id
            self._candidate_digests[baseline.id] = baseline_digest
            self._save_manifest()
        except BaseException:
            self.close()
            raise

    def _uses_wal_artifact_digests(self) -> bool:
        return bool(
            self._config.get("require_artifact_digests")
            or self._last_status.get("snapshot_artifact_digests")
        )

    def _digest_of(self, candidate: Candidate) -> str:
        return compute_candidate_digest(candidate, fingerprint_fn=self._fingerprint_fn)

    def _verify_candidate_digest(
        self,
        candidate: Candidate,
        *,
        require_recorded: bool = False,
    ) -> None:
        expected = self._candidate_digests.get(candidate.id)
        if expected is None:
            if require_recorded:
                raise EvalLoopStateError(
                    f"Missing persisted content digest for candidate {candidate.id!r}"
                )
            return
        actual = self._digest_of(candidate)
        if actual != expected:
            raise EvalLoopStateError(
                f"Candidate {candidate.id!r} content digest disagrees with persisted session manifest "
                f"(expected {expected[:24]}..., got {actual[:24]}...); refusing to substitute candidate content."
            )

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
        session_provenance: SessionProvenanceSpec | None,
        require_artifact_digests: bool,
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
            "description": "Managed by EvalLoop Python SDK v0.9.0",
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
            "require_artifact_digests": bool(require_artifact_digests),
        }
        if session_provenance is not None:
            cfg["provenance"] = session_provenance.to_engine_json()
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
            "sdk_version": "0.9.0",
            "mode": self.mode,
            "baseline_id": self.baseline.id,
            "config": self._config,
            "snapshot_to_candidate": self._snapshot_to_candidate,
            "candidate_digests": self._candidate_digests,
            "round_counter": self._round_counter,
            "pending_candidate_id": self._pending_candidate.id if self._pending_candidate else None,
            "pending_ref_snapshot": self._pending_ref_snapshot,
            "pending_phase": self._pending_phase,
            "holdout_manifest_sha256": self.holdout_manifest_sha256,
            "provenance": self._provenance,
            "session_provenance": (
                self._session_provenance.to_engine_json()
                if self._session_provenance is not None
                else None
            ),
        }
        (self.run_dir / "sdk_manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )

    def _bound_candidate(
        self,
        snapshot_id: str,
        *,
        require_recorded_digest: bool = False,
    ) -> Candidate:
        cid = self._snapshot_to_candidate.get(snapshot_id)
        if cid is None or cid not in self._candidates or self._candidates[cid].id != cid:
            raise EvalLoopStateError(
                f"Cannot resolve registered candidate for snapshot {snapshot_id!r} (mapped id={cid!r}). "
                "Provide all active snapshot candidates in `candidates_by_id` when resuming."
            )
        cand = self._candidates[cid]
        self._verify_candidate_digest(cand, require_recorded=require_recorded_digest)
        return cand

    def _validate_restored_bindings(
        self,
        *,
        wal_text: str,
        pending_id: str | None,
        pending_ref: str | None,
        has_digest_manifest: bool,
        expected_provenance: Mapping[str, str] | None,
        expected_session_provenance: SessionProvenanceSpec | None,
        expected_dataset_sha256: str | None = None,
        expected_evaluator_sha256: str | None = None,
    ) -> None:
        st = self._last_status
        if st.get("initial_baseline_snapshot_id") != self.baseline.id:
            raise EvalLoopStateError(
                f"Baseline {self.baseline.id!r} disagrees with recovered engine baseline "
                f"{st.get('initial_baseline_snapshot_id')!r}"
            )
        if st.get("comparison_mode") and st.get("comparison_mode") != self.mode:
            raise EvalLoopStateError(
                f"Manifest mode {self.mode!r} disagrees with recovered engine comparison_mode "
                f"{st.get('comparison_mode')!r}"
            )
        if expected_provenance is not None:
            norm_exp = {str(k): str(v) for k, v in expected_provenance.items()}
            if norm_exp != self._provenance:
                raise EvalLoopStateError(
                    f"Session provenance mismatch: manifest has {self._provenance!r}, caller expected {norm_exp!r}"
                )

        # Reconstruct authoritative snapshot -> hypothesis_id bindings from WAL
        bindings: dict[str, str] = {self.baseline.id: self.baseline.id}
        for line in wal_text.splitlines():
            if not line.strip():
                continue
            event = json.loads(line)["event"]
            if event[0] == "PromotionApplied":
                entry = event[1]
                bindings[entry["snapshot_id"]] = entry["hypothesis_id"]
            elif event[0] == "ParetoFrontierUpdated":
                entry = event[1]
                if entry.get("is_tradeoff") and entry.get("snapshot_id") and entry.get("hypothesis_id"):
                    bindings[entry["snapshot_id"]] = entry["hypothesis_id"]

        if bindings != self._snapshot_to_candidate:
            raise EvalLoopStateError(
                "SDK snapshot bindings in sdk_manifest.json disagree with the WAL promotion log"
            )

        # Cross-check manifest digests directly against WAL-chained ArtifactDigests
        # so even forging sdk_manifest.json cannot bypass the MoonBit WAL!
        wal_snap_digests = st.get("snapshot_artifact_digests") or {}
        for snap_id, art in wal_snap_digests.items():
            art_id = art["artifact_id"]
            wal_sha = art["content_sha256"]
            man_sha = self._candidate_digests.get(art_id)
            if man_sha is not None and man_sha != wal_sha:
                raise EvalLoopStateError(
                    f"sdk_manifest.json digest for {art_id!r} ({man_sha[:24]}...) disagrees with "
                    f"WAL-chained ArtifactDigest for snapshot {snap_id!r} ({wal_sha[:24]}...)"
                )
        wal_active_art = st.get("active_candidate_artifact_digest")
        if isinstance(wal_active_art, dict):
            a_id = wal_active_art["artifact_id"]
            wal_sha = wal_active_art["content_sha256"]
            man_sha = self._candidate_digests.get(a_id)
            if man_sha is not None and man_sha != wal_sha:
                raise EvalLoopStateError(
                    f"sdk_manifest.json digest for active candidate {a_id!r} disagrees with WAL-chained ArtifactDigest"
                )

        # Run authoritative engine-level evalloop_verify_provenance against supplied candidates
        supplied_hashes: dict[str, str] = {}
        for cid, cand in self._candidates.items():
            if cand.id != cid:
                raise EvalLoopStateError(
                    f"Candidate dictionary key {cid!r} disagrees with Candidate.id {cand.id!r}"
                )
            supplied_hashes[cid] = self._digest_of(cand)
        verify_args: dict[str, Any] = {
            "supplied_artifacts": supplied_hashes,
            "require_active_artifacts": bool(self._uses_wal_artifact_digests()),
        }
        if expected_session_provenance is not None:
            verify_args["expected_provenance"] = expected_session_provenance.to_engine_json()
        if expected_dataset_sha256 is not None:
            verify_args["expected_dataset_sha256"] = expected_dataset_sha256
        if expected_evaluator_sha256 is not None:
            verify_args["expected_evaluator_sha256"] = expected_evaluator_sha256
        prov_check = self._client.call_tool("evalloop_verify_provenance", verify_args)
        if not prov_check.get("verified", False):
            details = "; ".join(
                list(prov_check.get("mismatches") or [])
                + list(prov_check.get("missing_artifacts") or [])
            )
            raise EvalLoopStateError(
                f"WAL provenance/artifact verification failed on resume: {details or prov_check}"
            )

        # Verify manifest-recorded digests for baseline and every supplied candidate
        self._verify_candidate_digest(self.baseline, require_recorded=has_digest_manifest)
        for cid, cand in self._candidates.items():
            if cid in self._candidate_digests:
                self._verify_candidate_digest(cand, require_recorded=True)

        # Require active best & reference snapshots to resolve cleanly (with digest check)
        for snapshot_id in (self.best_snapshot_id, self.expected_reference_snapshot_id):
            if snapshot_id is not None:
                self._bound_candidate(snapshot_id, require_recorded_digest=has_digest_manifest)

        # Reconcile pending candidate state against recovered engine phase
        cur_phase = _head(st.get("phase"))
        if cur_phase in _ACTIVE_PENDING_PHASES:
            phase_payload = st["phase"][1] if isinstance(st.get("phase"), list) and len(st["phase"]) >= 2 else {}
            eng_hyp_id = phase_payload.get("hypothesis_id") if isinstance(phase_payload, dict) else None
            if not pending_id or pending_id != eng_hyp_id:
                raise EvalLoopStateError(
                    f"Pending candidate in SDK manifest ({pending_id!r}) disagrees with recovered engine "
                    f"phase {cur_phase} ({eng_hyp_id!r})"
                )
            if pending_id not in self._candidates or self._candidates[pending_id].id != pending_id:
                raise EvalLoopStateError(
                    f"Pending candidate {pending_id!r} required for phase {cur_phase} is missing from candidates_by_id"
                )
            pending_cand = self._candidates[pending_id]
            self._verify_candidate_digest(pending_cand, require_recorded=has_digest_manifest)
            exp_ref = self.expected_reference_snapshot_id
            if pending_ref is not None and pending_ref != exp_ref:
                raise EvalLoopStateError(
                    f"Pending reference snapshot {pending_ref!r} disagrees with recovered engine reference {exp_ref!r}"
                )
            self._pending_candidate = pending_cand
            self._pending_ref_snapshot = exp_ref
            self._pending_phase = cur_phase
        elif pending_id is not None:
            raise EvalLoopStateError(
                f"Unexpected pending candidate {pending_id!r} in SDK manifest while recovered phase is {cur_phase!r}"
            )

    @property
    def provenance(self) -> dict[str, str]:
        return dict(self._provenance)

    @property
    def session_provenance(self) -> SessionProvenanceSpec | None:
        return self._session_provenance

    @property
    def best_snapshot_id(self) -> str | None:
        return self._last_status.get("best_snapshot_id")

    @property
    def best_candidate_id(self) -> str | None:
        snap = self.best_snapshot_id
        if snap is None:
            return None
        return self._bound_candidate(snap).id

    @property
    def best_candidate(self) -> Candidate:
        snap = self.best_snapshot_id
        if snap is None:
            raise EvalLoopStateError("Session has no calibrated best snapshot")
        return self._bound_candidate(snap)

    @property
    def expected_reference_snapshot_id(self) -> str:
        ref = self._last_status.get("expected_baseline_snapshot_id")
        if not ref:
            raise EvalLoopStateError("Session has no calibrated reference snapshot")
        return str(ref)

    @property
    def current_reference(self) -> Candidate:
        return self._bound_candidate(self.expected_reference_snapshot_id)

    @property
    def pending_candidate(self) -> Candidate | None:
        return self._pending_candidate

    @property
    def phase(self) -> str:
        return _head(self._last_status.get("phase", "Unknown"))

    def status(self) -> dict[str, Any]:
        st = self._client.call_tool("evalloop_get_status", {})["status"]
        self._last_status = st
        return st

    def verify_provenance(
        self,
        *,
        dataset_path: str | Path | None = None,
        evaluator_path: str | Path | None = None,
        expected_dataset_sha256: str | None = None,
        expected_evaluator_sha256: str | None = None,
        expected_session_provenance: SessionProvenanceSpec | None = None,
        supplied_artifacts: Mapping[str, str | Path | Candidate] | None = None,
        require_active_artifacts: bool = True,
    ) -> dict[str, Any]:
        """Run read-only engine `evalloop_verify_provenance` on the current session."""
        args: dict[str, Any] = {"require_active_artifacts": bool(require_active_artifacts)}
        if dataset_path is not None:
            args["expected_dataset_sha256"] = sha256_tree(dataset_path)
        elif expected_dataset_sha256 is not None:
            args["expected_dataset_sha256"] = expected_dataset_sha256
        if evaluator_path is not None:
            args["expected_evaluator_sha256"] = sha256_tree(evaluator_path)
        elif expected_evaluator_sha256 is not None:
            args["expected_evaluator_sha256"] = expected_evaluator_sha256
        if expected_session_provenance is not None:
            args["expected_provenance"] = expected_session_provenance.to_engine_json()

        resolved: dict[str, str] = {}
        if supplied_artifacts is None:
            for cid, cand in self._candidates.items():
                resolved[cid] = self._digest_of(cand)
        else:
            for key, val in supplied_artifacts.items():
                if isinstance(val, Candidate):
                    resolved[key] = self._digest_of(val)
                elif isinstance(val, Path):
                    resolved[key] = sha256_tree(val)
                elif isinstance(val, str):
                    p = Path(val)
                    if not val.startswith(("sha256:", "explicit:", "custom:")) and p.exists():
                        resolved[key] = sha256_tree(p)
                    else:
                        resolved[key] = val
                else:
                    raise TypeError(f"Unsupported artifact value for {key!r}: {type(val).__name__}")
        args["supplied_artifacts"] = resolved
        return self._client.call_tool("evalloop_verify_provenance", args)

    def _clear_pending(self) -> None:
        self._pending_candidate = None
        self._pending_ref_snapshot = None
        self._pending_phase = None

    def _resolve_pending(
        self,
        expected_phases: tuple[str, ...],
        candidate: Candidate | None,
        action_name: str,
    ) -> tuple[str, str, Candidate, Candidate]:
        st = self.status()
        cur_phase = _head(st.get("phase"))
        if cur_phase not in expected_phases:
            expected_s = " or ".join(expected_phases)
            raise EvalLoopStateError(
                f"{action_name} requires phase {expected_s}, got '{cur_phase}'"
            )
        phase_payload = st["phase"][1] if isinstance(st.get("phase"), list) and len(st["phase"]) >= 2 else {}
        eng_hyp_id = phase_payload.get("hypothesis_id") if isinstance(phase_payload, dict) else None
        cand = self._pending_candidate
        if cand is None or cand.id != eng_hyp_id:
            raise EvalLoopStateError(
                f"Pending candidate identity is missing or disagrees with engine phase {cur_phase} ({eng_hyp_id!r})"
            )
        if candidate is not None and candidate is not cand:
            raise EvalLoopStateError(
                f"{action_name} requires the exact registered pending candidate {cand.id!r}; "
                "omit the `candidate` argument or pass the registered object."
            )
        self._verify_candidate_digest(cand, require_recorded=cand.id in self._candidate_digests)
        ref_snap = self.expected_reference_snapshot_id
        if self._pending_ref_snapshot is not None and self._pending_ref_snapshot != ref_snap:
            raise EvalLoopStateError(
                f"Pending reference snapshot changed ({self._pending_ref_snapshot!r} != {ref_snap!r})"
            )
        ref_cand = self.current_reference
        return cur_phase, ref_snap, ref_cand, cand

    def _execute_dev_and_settle(
        self,
        *,
        ref_cand: Candidate,
        candidate: Candidate,
        ref_snap: str,
        is_confirmation: bool,
    ) -> EvalOutcome:
        self._round_counter += 1
        r_idx = self._round_counter
        job_suffix = "confirm" if is_confirmation else "dev"
        job_id = f"{candidate.id}-r{r_idx}-{job_suffix}"

        obs_dev = self._evaluate_fn(ref_cand, candidate, "dev")
        meas, pbs = self._pack_observation(obs_dev)

        if is_confirmation:
            start_res = self._client.call_tool("evalloop_start_eval", {"job_id": job_id})
            self._last_status = start_res["status"]

        dev_args: dict[str, Any] = {
            "job_id": job_id,
            "baseline_snapshot_id": ref_snap,
            "accuracy_status": obs_dev.resolved_accuracy_status,
            "measurements": meas,
            "paired_binary_measurements": pbs,
            "new_bottlenecks": obs_dev.new_bottlenecks,
        }
        if self._uses_wal_artifact_digests():
            dev_args["baseline_artifact_sha256"] = self._digest_of(ref_cand)
            dev_args["candidate_artifact_sha256"] = self._digest_of(candidate)
        if obs_dev.environment is not None:
            dev_args["environment"] = obs_dev.environment
        if obs_dev.observed_mechanisms is not None:
            dev_args["observed_mechanisms"] = obs_dev.observed_mechanisms

        dev_res = self._client.call_tool("evalloop_evaluate_multi_objective", dev_args)
        self._last_status = dev_res["status"]
        dev_decision_raw = dev_res["final_decision"]
        dev_decision = _head(dev_decision_raw)
        stat_verdict = _head(dev_res["statistical_verdict"])
        explanation = dev_res.get("decision", {}).get("reason", dev_decision)

        ho_res: dict[str, Any] | None = None
        ho_verdict: str | None = None
        ho_category: str | None = None
        final_decision = dev_decision
        final_decision_raw = dev_decision_raw

        if dev_decision == "PendingConfirmation":
            self._pending_candidate = candidate
            self._pending_ref_snapshot = ref_snap
            self._pending_phase = "AwaitingConfirmation"
            self._save_manifest()
        elif dev_decision == "PendingHoldout":
            self._pending_candidate = candidate
            self._pending_ref_snapshot = ref_snap
            self._pending_phase = "AwaitingHoldout"
            self._save_manifest()
            ho_res, ho_verdict, ho_category, final_decision, explanation = self._run_holdout_step(
                ref_cand=ref_cand,
                candidate=candidate,
                ref_snap=ref_snap,
                job_id=f"{candidate.id}-r{r_idx}-ho1",
            )
            ho_obj = ho_res.get("holdout", ho_res)
            final_decision_raw = ho_obj.get("final_decision", ho_res.get("final_decision"))

        if final_decision in ("Promote", "AcceptParetoTradeOff"):
            new_snap = _extract_promoted_snapshot_id(final_decision_raw, self._last_status)
            if new_snap:
                self._snapshot_to_candidate[new_snap] = candidate.id
            self._clear_pending()
        elif final_decision not in ("PendingHoldout", "PendingConfirmation"):
            self._clear_pending()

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

    def evaluate(self, candidate: Candidate) -> EvalOutcome:
        """Propose, evaluate, holdout-gate (if enabled), and settle one candidate."""
        st = self.status()
        cur_phase = _head(st.get("phase"))
        if cur_phase != "Ready":
            hint = {
                "AwaitingHoldout": "Settle pending holdout via retest_holdout() or abandon via cancel_pending().",
                "AwaitingConfirmation": "Run independent confirmation via confirm() or abandon via cancel_pending().",
                "PendingCandidate": "Resume the interrupted candidate via resume_pending() or abandon via cancel_pending().",
            }.get(cur_phase, "Start a new session if Halted.")
            raise EvalLoopStateError(
                f"Cannot evaluate new candidate '{candidate.id}' while session phase is '{cur_phase}'. {hint}"
            )

        if _GENERATED_SNAPSHOT_RE.fullmatch(candidate.id):
            raise ValueError(
                f"Candidate id {candidate.id!r} collides with the engine's generated 'best-N' snapshot namespace"
            )
        if candidate.id in self._snapshot_to_candidate.values():
            raise EvalLoopStateError(
                f"Candidate id {candidate.id!r} is already bound to a snapshot and cannot be reused or replaced"
            )

        track = candidate.track if candidate.track else "default"
        known_tracks = {t["name"] for t in self._config["gate"]["tracks"]}
        if track not in known_tracks:
            raise ValueError(
                f"Candidate track '{track}' is not in configured tracks {sorted(known_tracks)}; "
                "pass `tracks=[...]` to EvalLoop(...) or use track='default'."
            )

        ref_snap = self.expected_reference_snapshot_id
        ref_cand = self.current_reference
        cand_digest = self._digest_of(candidate)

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
        prop_args: dict[str, Any] = {"hypothesis": hyp}
        if self._uses_wal_artifact_digests():
            prop_args["artifact_digest"] = {
                "artifact_id": candidate.id,
                "content_sha256": cand_digest,
            }
        prop_res = self._client.call_tool("evalloop_propose_hypothesis", prop_args)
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

        # Register candidate & persist pending state BEFORE invoking user callback
        # so callback exceptions or process crashes remain cleanly resumable.
        self._candidates[candidate.id] = candidate
        self._candidate_digests[candidate.id] = cand_digest
        self._pending_candidate = candidate
        self._pending_ref_snapshot = ref_snap
        self._pending_phase = "PendingCandidate"
        self._save_manifest()

        return self._execute_dev_and_settle(
            ref_cand=ref_cand,
            candidate=candidate,
            ref_snap=ref_snap,
            is_confirmation=False,
        )

    def confirm(self, candidate: Candidate | None = None) -> EvalOutcome:
        """Run the required independent confirmation pass for a candidate in `AwaitingConfirmation`."""
        _, ref_snap, ref_cand, cand = self._resolve_pending(
            ("AwaitingConfirmation",), candidate, "confirm()"
        )
        return self._execute_dev_and_settle(
            ref_cand=ref_cand,
            candidate=cand,
            ref_snap=ref_snap,
            is_confirmation=True,
        )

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
        if self._uses_wal_artifact_digests():
            ho_args["baseline_artifact_sha256"] = self._digest_of(ref_cand)
            ho_args["candidate_artifact_sha256"] = self._digest_of(candidate)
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
        """Re-run private holdout for the registered candidate currently awaiting Retest."""
        _, ref_snap, ref_cand, cand = self._resolve_pending(
            ("AwaitingHoldout",), candidate, "retest_holdout()"
        )
        self._round_counter += 1
        ho_res, ho_verdict, ho_category, final_decision, explanation = self._run_holdout_step(
            ref_cand=ref_cand,
            candidate=cand,
            ref_snap=ref_snap,
            job_id=f"{cand.id}-r{self._round_counter}-ho-retest",
        )
        ho_obj = ho_res.get("holdout", ho_res)
        final_decision_raw = ho_obj.get("final_decision", ho_res.get("final_decision"))
        if final_decision in ("Promote", "AcceptParetoTradeOff"):
            new_snap = _extract_promoted_snapshot_id(final_decision_raw, self._last_status)
            if new_snap:
                self._snapshot_to_candidate[new_snap] = cand.id
            self._clear_pending()
        elif final_decision != "PendingHoldout":
            self._clear_pending()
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

    def resume_pending(self, candidate: Candidate | None = None) -> EvalOutcome:
        """Resume an interrupted `PendingCandidate`, `AwaitingConfirmation`, or `AwaitingHoldout` step."""
        cur_phase = _head(self.status().get("phase"))
        if cur_phase == "AwaitingConfirmation":
            return self.confirm(candidate)
        if cur_phase == "AwaitingHoldout":
            return self.retest_holdout(candidate)
        _, ref_snap, ref_cand, cand = self._resolve_pending(
            ("PendingCandidate",), candidate, "resume_pending()"
        )
        return self._execute_dev_and_settle(
            ref_cand=ref_cand,
            candidate=cand,
            ref_snap=ref_snap,
            is_confirmation=False,
        )

    def cancel_pending(self, reason: str = "cancelled by caller") -> dict[str, Any]:
        """Abandon an interrupted or pending candidate and cleanly return the session to `Ready`."""
        st = self.status()
        cur_phase = _head(st.get("phase"))
        if cur_phase in ("PendingCandidate", "AwaitingConfirmation", "AwaitingHoldout", "Fixing"):
            res = self._client.call_tool("evalloop_cancel_candidate", {"reason": reason})
            new_st = res["status"] if isinstance(res, dict) and "status" in res else res
            self._last_status = new_st
            self._clear_pending()
            self._save_manifest()
            return new_st
        if cur_phase == "Evaluating":
            phase_payload = st["phase"][1] if isinstance(st.get("phase"), list) and len(st["phase"]) >= 2 else {}
            active_job = phase_payload.get("job_id") if isinstance(phase_payload, dict) else None
            fail_args: dict[str, Any] = {"stage": "sdk_cancel", "message": reason}
            if active_job:
                fail_args["job_id"] = active_job
            fail_res = self._client.call_tool("evalloop_record_eval_failure", fail_args)
            new_st = fail_res["status"] if isinstance(fail_res, dict) and "status" in fail_res else fail_res
            self._last_status = new_st
            if _head(new_st.get("phase")) == "Fixing":
                res = self._client.call_tool("evalloop_cancel_candidate", {"reason": reason})
                new_st = res["status"] if isinstance(res, dict) and "status" in res else res
                self._last_status = new_st
            self._clear_pending()
            self._save_manifest()
            return new_st
        raise EvalLoopStateError(
            f"No pending candidate to cancel while session phase is '{cur_phase}'"
        )

    def report(self, *, format: str = "markdown") -> str:
        """Generate an auditable Markdown or self-contained HTML session report."""
        res = self._client.call_tool("evalloop_generate_report", {"format": format})
        return str(res["content"])

    def export_bundle(
        self,
        bundle_dir: str | Path,
        *,
        artifacts_by_id: Mapping[str, str | Path] | None = None,
        dataset_path: str | Path | None = None,
        evaluator_path: str | Path | None = None,
    ) -> Path:
        """Export a self-contained, host-path-free portable verification & resume bundle.

        Contains `session.wal.jsonl`, `config.json`, `sdk_manifest.json`, `report.md`,
        `bundle_manifest.json`, and optional relative copies of dataset/evaluator/artifacts
        ready to transfer to another host for independent verification or `EvalLoop.resume()`.
        """
        st = self.status()
        out = Path(bundle_dir)
        out.mkdir(parents=True, exist_ok=True)
        shutil.copy2(self.run_dir / "session.wal.jsonl", out / "session.wal.jsonl")
        shutil.copy2(self.run_dir / "sdk_manifest.json", out / "sdk_manifest.json")
        (out / "config.json").write_text(
            json.dumps(self._config, indent=2) + "\n", encoding="utf-8"
        )
        (out / "report.md").write_text(self.report(format="markdown"), encoding="utf-8")

        bundled_artifacts: dict[str, dict[str, str]] = {}
        if artifacts_by_id:
            for cid, raw_path in artifacts_by_id.items():
                src = Path(raw_path)
                rel_name = f"artifacts/{cid}/{src.name}"
                dst = out / rel_name
                _copy_portable_path(src, dst)
                bundled_artifacts[cid] = {
                    "rel_path": rel_name,
                    "content_sha256": sha256_tree(dst),
                }

        bundled_dataset: dict[str, str] | None = None
        if dataset_path is not None:
            dp = Path(dataset_path)
            rel_ds = f"dataset/{dp.name}"
            dst_ds = out / rel_ds
            _copy_portable_path(dp, dst_ds)
            bundled_dataset = {"rel_path": rel_ds, "dataset_sha256": sha256_tree(dst_ds)}

        bundled_evaluator: dict[str, str] | None = None
        if evaluator_path is not None:
            ep = Path(evaluator_path)
            rel_ev = f"evaluator/{ep.name}"
            dst_ev = out / rel_ev
            _copy_portable_path(ep, dst_ev)
            bundled_evaluator = {"rel_path": rel_ev, "evaluator_sha256": sha256_tree(dst_ev)}

        bundle_manifest = {
            "bundle_version": "0.9.0",
            "session_id": st["session_id"],
            "phase": _head(st.get("phase")),
            "best_snapshot_id": st.get("best_snapshot_id"),
            "best_metric": st.get("best_metric"),
            "last_raw_best_metric": st.get("last_raw_best_metric"),
            "wal_entries": st.get("wal_entries"),
            "wal_tip_hash": st.get("wal_tip_hash"),
            "wal_sha256": sha256_file(out / "session.wal.jsonl"),
            "provenance": st.get("provenance"),
            "provenance_digest": st.get("provenance_digest"),
            "snapshot_artifact_digests": st.get("snapshot_artifact_digests") or {},
            "active_candidate_artifact_digest": st.get("active_candidate_artifact_digest"),
            "bundled_dataset": bundled_dataset,
            "bundled_evaluator": bundled_evaluator,
            "bundled_artifacts": bundled_artifacts,
        }
        (out / "bundle_manifest.json").write_text(
            json.dumps(bundle_manifest, indent=2) + "\n", encoding="utf-8"
        )
        return out

    @classmethod
    def verify_bundle(
        cls,
        bundle_dir: str | Path,
        *,
        binary: str | Path | None = None,
        dataset_path: str | Path | None = None,
        evaluator_path: str | Path | None = None,
        artifacts_by_id: Mapping[str, str | Path | Candidate] | None = None,
        require_active_artifacts: bool = True,
        require_provenance_match: bool = True,
        fingerprint_fn: Callable[[Candidate], str] | None = None,
    ) -> dict[str, Any]:
        """Independently verify a portable bundle (WAL chain, dataset/evaluator SHA-256, & artifacts) without mutating it."""
        bdir = Path(bundle_dir)
        bdir_resolved = bdir.resolve()
        wal_path = bdir / "session.wal.jsonl"
        cfg_path = bdir / "config.json"
        if not wal_path.exists():
            raise FileNotFoundError(f"Missing session.wal.jsonl in bundle {bdir}")
        if cfg_path.exists():
            cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        else:
            man_path = bdir / "sdk_manifest.json"
            if not man_path.exists():
                raise FileNotFoundError(f"Missing config.json and sdk_manifest.json in bundle {bdir}")
            cfg = json.loads(man_path.read_text(encoding="utf-8"))["config"]

        bman: dict[str, Any] = {}
        bman_path = bdir / "bundle_manifest.json"
        if bman_path.exists():
            bman = json.loads(bman_path.read_text(encoding="utf-8"))

        def _safe_bundle_subpath(rel_path: str) -> Path:
            candidate_path = (bdir / rel_path).resolve()
            if not candidate_path.is_relative_to(bdir_resolved):
                raise EvalLoopStateError(
                    f"Unsafe bundle relative path escapes bundle directory: {rel_path!r}"
                )
            return candidate_path

        extra_mismatches: list[str] = []
        if isinstance(bman.get("wal_sha256"), str):
            actual_wal_sha = sha256_file(wal_path)
            if actual_wal_sha != bman["wal_sha256"]:
                extra_mismatches.append(
                    f"bundle_manifest wal_sha256 mismatch: manifest has {bman['wal_sha256']}, actual is {actual_wal_sha}"
                )

        verify_args: dict[str, Any] = {"require_active_artifacts": bool(require_active_artifacts)}
        has_ds_check = False
        if dataset_path is not None:
            verify_args["expected_dataset_sha256"] = sha256_tree(dataset_path)
            has_ds_check = True
        elif isinstance(bman.get("bundled_dataset"), dict) and bman["bundled_dataset"].get("rel_path"):
            ds_rel = _safe_bundle_subpath(str(bman["bundled_dataset"]["rel_path"]))
            verify_args["expected_dataset_sha256"] = sha256_tree(ds_rel)
            has_ds_check = True

        has_ev_check = False
        if evaluator_path is not None:
            verify_args["expected_evaluator_sha256"] = sha256_tree(evaluator_path)
            has_ev_check = True
        elif isinstance(bman.get("bundled_evaluator"), dict) and bman["bundled_evaluator"].get("rel_path"):
            ev_rel = _safe_bundle_subpath(str(bman["bundled_evaluator"]["rel_path"]))
            verify_args["expected_evaluator_sha256"] = sha256_tree(ev_rel)
            has_ev_check = True

        if require_provenance_match and isinstance(cfg.get("provenance"), Mapping):
            if not has_ds_check:
                extra_mismatches.append(
                    "session WAL binds dataset_sha256, but neither dataset_path nor bundled_dataset was supplied"
                )
            if not has_ev_check:
                extra_mismatches.append(
                    "session WAL binds evaluator_sha256, but neither evaluator_path nor bundled_evaluator was supplied"
                )

        supplied: dict[str, str] = {}
        if artifacts_by_id is not None:
            for key, val in artifacts_by_id.items():
                if isinstance(val, Candidate):
                    supplied[key] = compute_candidate_digest(val, fingerprint_fn=fingerprint_fn)
                elif isinstance(val, Path):
                    supplied[key] = sha256_tree(val)
                elif isinstance(val, str):
                    p = Path(val)
                    if not val.startswith(("sha256:", "explicit:", "custom:")) and p.exists():
                        supplied[key] = sha256_tree(p)
                    else:
                        supplied[key] = val
                else:
                    raise TypeError(f"Unsupported artifact value for {key!r}: {type(val).__name__}")
        elif isinstance(bman.get("bundled_artifacts"), dict):
            for cid, meta in bman["bundled_artifacts"].items():
                supplied[cid] = sha256_tree(_safe_bundle_subpath(str(meta["rel_path"])))
        verify_args["supplied_artifacts"] = supplied

        wal_text = wal_path.read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory(prefix="evalloop_verify_") as td:
            with EvalLoopMcpClient(binary, run_dir=Path(td)) as cli:
                rec = cli.call_tool("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
                res = cli.call_tool("evalloop_verify_provenance", verify_args)
                st = rec["status"]
                rec_outcome = _head(rec.get("recovery_outcome", "Unknown"))
                if rec_outcome != "Clean":
                    extra_mismatches.append(
                        f"bundle WAL recovery_outcome is '{rec_outcome}' (expected 'Clean')"
                    )
                if extra_mismatches:
                    res["mismatches"] = list(res.get("mismatches") or []) + extra_mismatches
                    res["verified"] = False
                    if any("dataset_sha256" in m or "evaluator_sha256" in m for m in extra_mismatches):
                        res["provenance_matched"] = False
                res["recovery_outcome"] = rec_outcome
                res["phase"] = _head(st.get("phase", "Unknown"))
                res["best_snapshot_id"] = st.get("best_snapshot_id")
                res["best_metric"] = st.get("best_metric")
                res["last_raw_best_metric"] = st.get("last_raw_best_metric")
                return res

    @classmethod
    def resume(
        cls,
        run_dir: str | Path,
        *,
        candidates_by_id: Mapping[str, Candidate],
        evaluate: Callable[[Candidate, Candidate, str], EvalObservation],
        binary: str | Path | None = None,
        fingerprint_fn: Callable[[Candidate], str] | None = None,
        provenance: Mapping[str, str] | None = None,
        session_provenance: SessionProvenanceSpec | None = None,
        dataset_path: str | Path | None = None,
        evaluator_path: str | Path | None = None,
    ) -> "EvalLoop":
        """Resume an existing session from `run_dir`, verifying WAL, snapshot bindings, provenance, and content digests."""
        rdir = Path(run_dir)
        manifest_path = rdir / "sdk_manifest.json"
        if not manifest_path.exists():
            raise FileNotFoundError(f"Missing SDK manifest at {manifest_path}")
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for key, obj in candidates_by_id.items():
            if not isinstance(obj, Candidate) or key != obj.id:
                actual_id = obj.id if isinstance(obj, Candidate) else type(obj).__name__
                raise EvalLoopStateError(
                    f"candidates_by_id key {key!r} disagrees with Candidate.id {actual_id!r}"
                )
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
            fingerprint_fn=fingerprint_fn,
            _resume_state={
                "config": manifest["config"],
                "candidates": dict(candidates_by_id),
                "snapshot_to_candidate": manifest["snapshot_to_candidate"],
                "candidate_digests": manifest.get("candidate_digests"),
                "has_digest_manifest": (
                    "candidate_digests" in manifest
                    or str(manifest.get("sdk_version", "0.8.0")) != "0.8.0"
                ),
                "round_counter": manifest.get("round_counter", 0),
                "pending_candidate_id": manifest.get("pending_candidate_id"),
                "pending_ref_snapshot": manifest.get("pending_ref_snapshot"),
                "holdout_manifest_sha256": manifest.get("holdout_manifest_sha256"),
                "provenance": manifest.get("provenance") or {},
                "expected_provenance": provenance,
                "expected_session_provenance": session_provenance,
                "expected_dataset_sha256": sha256_tree(dataset_path) if dataset_path is not None else None,
                "expected_evaluator_sha256": sha256_tree(evaluator_path) if evaluator_path is not None else None,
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
