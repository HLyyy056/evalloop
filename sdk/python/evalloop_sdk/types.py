"""Typed data structures and canonical content fingerprinting for the EvalLoop v0.9.1 Python SDK."""

from __future__ import annotations

import dataclasses
from dataclasses import dataclass, field
import hashlib
import inspect
import json
import math
import re
import time
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

_ADDR_RE = re.compile(r" at 0x[0-9a-fA-F]+>")


def _normalize_direction(direction: str) -> str:
    d = direction.strip().lower()
    if d in ("higher", "higherisbetter", "higher_is_better", "max", "maximize", "up"):
        return "HigherIsBetter"
    if d in ("lower", "lowerisbetter", "lower_is_better", "min", "minimize", "down"):
        return "LowerIsBetter"
    raise ValueError(f"Unsupported direction '{direction}'; expected 'higher' or 'lower'")


def _normalize_modality(modality: str) -> str:
    m = modality.strip().lower()
    mapping = {
        "paired_binary": "PairedBinary",
        "pairedbinary": "PairedBinary",
        "continuous_aba": "ContinuousAba",
        "continuousaba": "ContinuousAba",
        "aba": "ContinuousAba",
        "deterministic_scalar": "DeterministicScalar",
        "deterministicscalar": "DeterministicScalar",
        "scalar": "DeterministicScalar",
    }
    if m not in mapping:
        raise ValueError(
            f"Unsupported modality '{modality}'; expected 'paired_binary', 'continuous_aba', or 'deterministic_scalar'"
        )
    return mapping[m]


def _normalize_stat(stat: str) -> str:
    s = stat.strip().lower()
    mapping = {
        "median": "Median",
        "mean": "Mean",
        "p95": "P95",
        "p99": "P99",
        "max": "Max",
        "min": "Min",
        "sum": "Sum",
    }
    if s not in mapping:
        raise ValueError(
            f"Unsupported constraint stat '{stat}'; expected one of {sorted(mapping)}"
        )
    return mapping[s]


def _canonicalize(obj: Any, seen: set[int] | None = None) -> Any:
    """Convert an arbitrary Python value into a deterministic JSON-compatible structure."""
    if obj is None:
        return ["none"]
    if isinstance(obj, bool):
        return ["bool", obj]
    if isinstance(obj, int):
        return ["int", obj]
    if isinstance(obj, float):
        if math.isnan(obj):
            return ["float", "nan"]
        if math.isinf(obj):
            return ["float", "+inf" if obj > 0 else "-inf"]
        return ["float", repr(obj)]
    if isinstance(obj, str):
        return ["str", obj]
    if isinstance(obj, (bytes, bytearray, memoryview)):
        return ["bytes", hashlib.sha256(bytes(obj)).hexdigest()]
    if isinstance(obj, Path):
        if obj.is_file():
            return ["path_file", obj.name, hashlib.sha256(obj.read_bytes()).hexdigest()]
        if obj.is_dir():
            from .provenance import sha256_tree

            return ["path_dir", obj.name, sha256_tree(obj)]
        return ["path", str(obj)]
    if isinstance(obj, type):
        return ["type", obj.__module__, obj.__qualname__]
    if inspect.ismodule(obj):
        return ["module", obj.__name__]

    if seen is None:
        seen = set()
    oid = id(obj)
    if oid in seen:
        return ["cycle", type(obj).__module__, type(obj).__qualname__]

    seen.add(oid)
    try:
        if isinstance(obj, tuple):
            return ["tuple", [_canonicalize(x, seen) for x in obj]]
        if isinstance(obj, list):
            return ["list", [_canonicalize(x, seen) for x in obj]]
        if isinstance(obj, (set, frozenset)):
            items = [
                json.dumps(_canonicalize(x, seen), sort_keys=True, separators=(",", ":"))
                for x in obj
            ]
            items.sort()
            return ["set", items]
        if isinstance(obj, Mapping):
            pairs = [
                [
                    json.dumps(_canonicalize(k, seen), sort_keys=True, separators=(",", ":")),
                    _canonicalize(v, seen),
                ]
                for k, v in obj.items()
            ]
            pairs.sort(key=lambda kv: kv[0])
            return ["dict", pairs]
        if inspect.ismethod(obj):
            return [
                "method",
                _canonicalize(obj.__func__, seen),
                _canonicalize(obj.__self__, seen),
            ]
        if inspect.isfunction(obj):
            code = obj.__code__
            closure_vals: list[Any] = []
            if obj.__closure__:
                for cell in obj.__closure__:
                    try:
                        closure_vals.append(_canonicalize(cell.cell_contents, seen))
                    except ValueError:
                        closure_vals.append(["empty_cell"])
            return [
                "function",
                obj.__module__,
                obj.__qualname__,
                hashlib.sha256(code.co_code).hexdigest(),
                _canonicalize(code.co_consts, seen),
                list(code.co_names),
                list(code.co_varnames),
                list(code.co_freevars),
                closure_vals,
                _canonicalize(obj.__defaults__, seen),
                _canonicalize(obj.__kwdefaults__, seen),
            ]
        if dataclasses.is_dataclass(obj) and not isinstance(obj, type):
            return [
                "dataclass",
                type(obj).__module__,
                type(obj).__qualname__,
                [
                    [f.name, _canonicalize(getattr(obj, f.name), seen)]
                    for f in dataclasses.fields(obj)
                ],
            ]
        if hasattr(obj, "tobytes") and hasattr(obj, "shape") and hasattr(obj, "dtype"):
            try:
                raw_bytes = obj.tobytes()
                if isinstance(raw_bytes, (bytes, bytearray, memoryview)):
                    return [
                        "ndarray",
                        str(obj.dtype),
                        list(obj.shape),
                        hashlib.sha256(bytes(raw_bytes)).hexdigest(),
                    ]
            except Exception:
                pass
        if hasattr(obj, "__dict__"):
            return [
                "object",
                type(obj).__module__,
                type(obj).__qualname__,
                _canonicalize(vars(obj), seen),
            ]
        slots = getattr(type(obj), "__slots__", None)
        if slots:
            slot_names = [slots] if isinstance(slots, str) else list(slots)
            slot_map = {
                s: getattr(obj, s) for s in slot_names if hasattr(obj, s)
            }
            return [
                "slotted",
                type(obj).__module__,
                type(obj).__qualname__,
                _canonicalize(slot_map, seen),
            ]
        return [
            "repr",
            type(obj).__module__,
            type(obj).__qualname__,
            _ADDR_RE.sub(" at <addr>>", repr(obj)),
        ]
    finally:
        seen.remove(oid)


@dataclass(frozen=True)
class Candidate:
    """A baseline or candidate artifact evaluated by EvalLoop."""

    id: str
    payload: Any = None
    track: str = "default"
    title: str = ""
    mechanism: str = ""
    params: dict[str, Any] | None = None
    target_files: list[str] | None = None
    patch_content: str | None = None
    min_expected_rel_gain: float | None = None
    digest: str | None = None
    artifact_path: str | Path | None = None

    def __post_init__(self) -> None:
        if not self.id or not self.id.strip():
            raise ValueError("Candidate.id must be a non-empty string")
        if self.digest is not None and not self.digest.strip():
            raise ValueError("Candidate.digest, when provided, must be a non-empty string")

    @classmethod
    def from_path(
        cls,
        id: str,
        path: str | Path,
        *,
        track: str = "default",
        title: str = "",
        mechanism: str = "",
        params: dict[str, Any] | None = None,
        target_files: list[str] | None = None,
        patch_content: str | None = None,
        min_expected_rel_gain: float | None = None,
    ) -> "Candidate":
        """Create a `Candidate` backed by a real file or directory artifact on disk.

        Its content digest is computed live via portable `sha256_tree(path)` (`sha256:<hex>`),
        matching `shasum -a 256`, `EvalLoop.verify_bundle()`, and `evalloop verify-provenance`.
        """
        p = Path(path)
        if not p.exists():
            raise FileNotFoundError(f"Candidate artifact path not found: {p}")
        return cls(
            id=id,
            payload=p,
            track=track,
            title=title or id,
            mechanism=mechanism,
            params=params,
            target_files=target_files,
            patch_content=patch_content,
            min_expected_rel_gain=min_expected_rel_gain,
            artifact_path=p,
        )


def compute_candidate_digest(
    candidate: Candidate,
    *,
    fingerprint_fn: Callable[[Candidate], str] | None = None,
) -> str:
    """Compute a deterministic content digest for a `Candidate`.

    Resolution priority:
      1. Caller-provided `fingerprint_fn(candidate)` -> bare `"sha256:..."` or `"custom:<digest>"`
      2. Explicit `candidate.digest` -> bare `"sha256:..."` or `"explicit:<digest>"`
      3. Disk-backed `candidate.artifact_path` -> live `sha256_tree(artifact_path)` (`"sha256:..."`)
      4. Canonical SHA-256 over candidate metadata + deterministic payload serialization
    """
    if fingerprint_fn is not None:
        raw = fingerprint_fn(candidate)
        if not isinstance(raw, str) or not raw.strip():
            raise ValueError("fingerprint_fn(candidate) must return a non-empty string")
        cleaned = raw.strip()
        return cleaned if cleaned.startswith("sha256:") else f"custom:{cleaned}"
    if candidate.digest is not None:
        cleaned = candidate.digest.strip()
        return cleaned if cleaned.startswith("sha256:") else f"explicit:{cleaned}"
    if candidate.artifact_path is not None:
        from .provenance import sha256_tree

        return sha256_tree(candidate.artifact_path)
    canonical = {
        "id": candidate.id,
        "track": candidate.track,
        "title": candidate.title,
        "mechanism": candidate.mechanism,
        "params": _canonicalize(candidate.params),
        "target_files": _canonicalize(candidate.target_files),
        "patch_content": candidate.patch_content,
        "min_expected_rel_gain": _canonicalize(candidate.min_expected_rel_gain),
        "payload": _canonicalize(candidate.payload),
    }
    encoded = json.dumps(canonical, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return "sha256:" + hashlib.sha256(encoded).hexdigest()


@dataclass(frozen=True)
class Objective:
    """An optimization objective metric tracked by EvalLoop."""

    metric_id: str
    direction: str = "higher"
    modality: str = "continuous_aba"
    unit: str = ""
    sample_unit: str = ""
    min_abs_gain: float = 0.0
    min_rel_gain: float = 0.01

    def to_metric_spec(self) -> dict[str, Any]:
        mod = _normalize_modality(self.modality)
        if mod == "DeterministicScalar":
            raise ValueError("Objective metrics cannot use modality='deterministic_scalar'")
        unit = self.unit or ("ratio" if mod == "PairedBinary" else "value")
        sample_unit = self.sample_unit or ("per_item" if mod == "PairedBinary" else "measurement_run")
        return {
            "metric_id": self.metric_id,
            "unit": unit,
            "direction": _normalize_direction(self.direction),
            "role": "Objective",
            "min_abs_gain": float(self.min_abs_gain),
            "min_rel_gain": float(self.min_rel_gain),
            "modality": mod,
            "sample_unit": sample_unit,
        }


@dataclass(frozen=True)
class Constraint:
    """A hard budget/SLA constraint or non-regression guard constraint."""

    metric_id: str
    kind: str  # "hard" or "guard"
    direction: str
    limit: float | None = None
    max_regression: float | None = None
    stat: str | None = None
    modality: str = "continuous_aba"
    unit: str = ""
    sample_unit: str = ""

    @classmethod
    def hard(
        cls,
        metric_id: str,
        *,
        max_value: float | None = None,
        min_value: float | None = None,
        stat: str = "median",
        modality: str | None = None,
        unit: str = "",
        sample_unit: str = "",
    ) -> "Constraint":
        if (max_value is None) == (min_value is None):
            raise ValueError("Constraint.hard requires exactly one of max_value or min_value")
        direction = "lower" if max_value is not None else "higher"
        limit = float(max_value if max_value is not None else min_value)  # type: ignore[arg-type]
        norm_stat = _normalize_stat(stat)
        if modality is None:
            modality = (
                "deterministic_scalar"
                if norm_stat in ("Max", "Min", "Sum")
                else "continuous_aba"
            )
        return cls(
            metric_id=metric_id,
            kind="hard",
            direction=direction,
            limit=limit,
            stat=norm_stat,
            modality=modality,
            unit=unit,
            sample_unit=sample_unit,
        )

    @classmethod
    def guard(
        cls,
        metric_id: str,
        *,
        direction: str = "lower",
        max_regression: float = 0.02,
        modality: str = "continuous_aba",
        unit: str = "",
        sample_unit: str = "",
    ) -> "Constraint":
        return cls(
            metric_id=metric_id,
            kind="guard",
            direction=direction,
            max_regression=float(max_regression),
            modality=modality,
            unit=unit,
            sample_unit=sample_unit,
        )

    def to_metric_spec(self) -> dict[str, Any]:
        mod = _normalize_modality(self.modality)
        unit = self.unit or ("ratio" if mod == "PairedBinary" else "value")
        sample_unit = self.sample_unit or (
            "snapshot"
            if mod == "DeterministicScalar"
            else ("per_item" if mod == "PairedBinary" else "measurement_run")
        )
        if self.kind == "hard":
            assert self.limit is not None
            spec: dict[str, Any] = {
                "metric_id": self.metric_id,
                "unit": unit,
                "direction": _normalize_direction(self.direction),
                "role": ["HardConstraint", {"limit": float(self.limit)}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "modality": mod,
                "sample_unit": sample_unit,
            }
            if self.stat is not None:
                spec["constraint_stat"] = _normalize_stat(self.stat)
            return spec
        if self.kind == "guard":
            assert self.max_regression is not None
            return {
                "metric_id": self.metric_id,
                "unit": unit,
                "direction": _normalize_direction(self.direction),
                "role": ["GuardConstraint", {"max_regression_ratio": float(self.max_regression)}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "modality": mod,
                "sample_unit": sample_unit,
            }
        raise ValueError(f"Unknown constraint kind '{self.kind}'")


@dataclass(frozen=True)
class PairedBinary:
    """Per-item paired binary pass/fail contingency counts (Exact McNemar)."""

    both_pass: int
    base_only_pass: int
    cand_only_pass: int
    both_fail: int
    union_items: int | None = None
    missing_in_candidate: int = 0
    missing_in_baseline: int = 0
    min_coverage: float = 1.0

    @property
    def total(self) -> int:
        return self.both_pass + self.base_only_pass + self.cand_only_pass + self.both_fail

    @property
    def baseline_rate(self) -> float:
        t = self.total
        return (self.both_pass + self.base_only_pass) / t if t > 0 else 0.0

    @property
    def candidate_rate(self) -> float:
        t = self.total
        return (self.both_pass + self.cand_only_pass) / t if t > 0 else 0.0

    @classmethod
    def from_outcomes(
        cls,
        reference: Sequence[bool] | Mapping[str, bool],
        candidate: Sequence[bool] | Mapping[str, bool],
        *,
        min_coverage: float = 1.0,
    ) -> "PairedBinary":
        """Build 2x2 paired counts from aligned boolean sequences or ID-keyed maps."""
        if isinstance(reference, Mapping) and isinstance(candidate, Mapping):
            ref_keys = set(reference.keys())
            cand_keys = set(candidate.keys())
            union_keys = ref_keys | cand_keys
            common = sorted(ref_keys & cand_keys)
            miss_c = len(ref_keys - cand_keys)
            miss_b = len(cand_keys - ref_keys)
            bp = bo = co = bf = 0
            for k in common:
                r = bool(reference[k])
                c = bool(candidate[k])
                if r and c:
                    bp += 1
                elif r and not c:
                    bo += 1
                elif not r and c:
                    co += 1
                else:
                    bf += 1
            return cls(
                both_pass=bp,
                base_only_pass=bo,
                cand_only_pass=co,
                both_fail=bf,
                union_items=len(union_keys),
                missing_in_candidate=miss_c,
                missing_in_baseline=miss_b,
                min_coverage=min_coverage,
            )
        if isinstance(reference, Mapping) or isinstance(candidate, Mapping):
            raise TypeError("reference and candidate must both be sequences or both be mappings")
        if len(reference) != len(candidate):
            raise ValueError(
                f"Paired sequence length mismatch: reference={len(reference)} vs candidate={len(candidate)}"
            )
        bp = bo = co = bf = 0
        for r_raw, c_raw in zip(reference, candidate):
            r = bool(r_raw)
            c = bool(c_raw)
            if r and c:
                bp += 1
            elif r and not c:
                bo += 1
            elif not r and c:
                co += 1
            else:
                bf += 1
        return cls(
            both_pass=bp,
            base_only_pass=bo,
            cand_only_pass=co,
            both_fail=bf,
            min_coverage=min_coverage,
        )

    def to_mcp_entry(self, metric_id: str) -> dict[str, Any]:
        entry: dict[str, Any] = {
            "metric_id": metric_id,
            "counts": {
                "both_pass": int(self.both_pass),
                "base_only_pass": int(self.base_only_pass),
                "cand_only_pass": int(self.cand_only_pass),
                "both_fail": int(self.both_fail),
            },
            "min_coverage": float(self.min_coverage),
        }
        if self.union_items is not None:
            entry["union_items"] = int(self.union_items)
            entry["missing_in_candidate"] = int(self.missing_in_candidate)
            entry["missing_in_baseline"] = int(self.missing_in_baseline)
        return entry


@dataclass(frozen=True)
class AbaSamples:
    """Three-window anti-drift A1 -> B -> A2 continuous sample arrays."""

    a1: list[float]
    b: list[float]
    a2: list[float]

    @classmethod
    def measure(
        cls,
        run_reference: Callable[[], Any],
        run_candidate: Callable[[], Any],
        *,
        n: int = 9,
        warmup: int = 1,
        unit: str = "ms",
    ) -> "AbaSamples":
        """Run unrecorded warmups followed by independent A1 -> B -> A2 wall-clock windows."""
        if n < 3:
            raise ValueError("AbaSamples.measure requires n >= 3 samples per window")
        if warmup < 0:
            raise ValueError("warmup must be >= 0")
        scale = {"s": 1.0, "ms": 1_000.0, "us": 1_000_000.0}.get(unit)
        if scale is None:
            raise ValueError(f"Unsupported unit '{unit}'; expected 's', 'ms', or 'us'")
        for _ in range(warmup):
            run_reference()
            run_candidate()

        def _time_window(fn: Callable[[], Any]) -> list[float]:
            xs: list[float] = []
            for _ in range(n):
                t0 = time.perf_counter()
                fn()
                xs.append((time.perf_counter() - t0) * scale)
            return xs

        a1 = _time_window(run_reference)
        b = _time_window(run_candidate)
        a2 = _time_window(run_reference)
        return cls(a1=a1, b=b, a2=a2)

    def to_mcp_entry(self, metric_id: str) -> dict[str, Any]:
        return {
            "metric_id": metric_id,
            "a1": [float(x) for x in self.a1],
            "b": [float(x) for x in self.b],
            "a2": [float(x) for x in self.a2],
        }


@dataclass(frozen=True)
class Scalar:
    """Deterministic resource/cost measurement (e.g. index bytes, peak memory, token sum)."""

    baseline: float | Sequence[float]
    candidate: float | Sequence[float]

    def _as_list(self, v: float | Sequence[float]) -> list[float]:
        if isinstance(v, (int, float)):
            return [float(v)]
        xs = [float(x) for x in v]
        if not xs:
            raise ValueError("Scalar measurement sequence must be non-empty")
        return xs

    def baseline_samples(self) -> list[float]:
        return self._as_list(self.baseline)

    def to_mcp_entry(self, metric_id: str) -> dict[str, Any]:
        b_ref = self._as_list(self.baseline)
        c_val = self._as_list(self.candidate)
        return {"metric_id": metric_id, "a1": b_ref, "b": c_val, "a2": list(b_ref)}


MetricValue = PairedBinary | AbaSamples | Scalar | float | int


@dataclass
class EvalObservation:
    """Structured result returned by the user's `evaluate(reference, candidate, split)` callback."""

    metrics: dict[str, MetricValue]
    accuracy_passed: bool = True
    accuracy_status: str | None = None
    observed_mechanisms: dict[str, list[str]] | None = None
    environment: dict[str, Any] | None = None
    new_bottlenecks: list[str] = field(default_factory=list)

    @property
    def resolved_accuracy_status(self) -> str:
        if self.accuracy_status is not None:
            return self.accuracy_status
        return "Passed" if self.accuracy_passed else "Failed"


@dataclass
class EvalOutcome:
    """Human-readable and machine-auditable outcome of evaluating one candidate."""

    candidate_id: str
    reference_id: str
    reference_snapshot_id: str
    decision: str
    statistical_verdict: str
    holdout_verdict: str | None
    holdout_category: str | None
    best_snapshot_id: str | None
    best_candidate_id: str | None
    best_metric: float | None
    explanation: str
    raw_dev: dict[str, Any] | None = None
    raw_holdout: dict[str, Any] | None = None
    status: dict[str, Any] = field(default_factory=dict)
