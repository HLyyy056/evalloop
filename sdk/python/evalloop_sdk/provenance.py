"""Portable cryptographic hashing and provenance specs for cross-machine EvalLoop verification."""

from __future__ import annotations

import fnmatch
import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

from .types import _canonicalize

DEFAULT_TREE_IGNORES: tuple[str, ...] = (
    "__pycache__",
    ".git",
    ".DS_Store",
    "*.pyc",
    "*.pyo",
)


def sha256_file(path: str | Path) -> str:
    """Compute a deterministic `sha256:<hex>` digest of a file's raw bytes."""
    p = Path(path)
    if not p.is_file():
        raise FileNotFoundError(f"Expected file for sha256_file, not found: {p}")
    h = hashlib.sha256()
    with p.open("rb") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return "sha256:" + h.hexdigest()


def _is_ignored(rel_parts: tuple[str, ...], patterns: Sequence[str]) -> bool:
    for part in rel_parts:
        for pat in patterns:
            if fnmatch.fnmatch(part, pat):
                return True
    return False


def sha256_tree(
    path: str | Path,
    *,
    ignore: Sequence[str] = DEFAULT_TREE_IGNORES,
) -> str:
    """Compute a portable, host-path-independent `sha256:<hex>` digest of a file or directory tree.

    For directories, entries are sorted lexicographically by POSIX relative path
    and hashed over `(relative_posix_path, byte_size, file_sha256)` — completely
    invariant to absolute mount paths, OS path separators, and timestamps.
    """
    root = Path(path)
    if root.is_file():
        return sha256_file(root)
    if not root.is_dir():
        raise FileNotFoundError(f"Path not found for sha256_tree: {root}")
    records: list[list[Any]] = []
    for item in sorted(root.rglob("*")):
        rel = item.relative_to(root)
        if _is_ignored(rel.parts, ignore):
            continue
        if item.is_file():
            records.append([rel.as_posix(), item.stat().st_size, sha256_file(item)])
    records.sort(key=lambda r: r[0])
    encoded = json.dumps(records, separators=(",", ":")).encode("utf-8")
    return "sha256:" + hashlib.sha256(encoded).hexdigest()


def stat_signature_tree(
    path: str | Path,
    *,
    ignore: Sequence[str] = DEFAULT_TREE_IGNORES,
) -> tuple[tuple[str, int, int, int], ...]:
    """Compute a fast metadata signature `(rel_posix, size, mtime_ns, ino)` for a file or tree."""
    root = Path(path)
    if root.is_file():
        st = root.stat()
        return ((".", int(st.st_size), int(st.st_mtime_ns), int(st.st_ino)),)
    if not root.is_dir():
        raise FileNotFoundError(f"Path not found for stat_signature_tree: {root}")
    sig: list[tuple[str, int, int, int]] = []
    for item in sorted(root.rglob("*")):
        rel = item.relative_to(root)
        if _is_ignored(rel.parts, ignore):
            continue
        if item.is_file():
            st = item.stat()
            sig.append((rel.as_posix(), int(st.st_size), int(st.st_mtime_ns), int(st.st_ino)))
    sig.sort(key=lambda r: r[0])
    return tuple(sig)


def sha256_callable(fn: Callable[..., Any]) -> str:
    """Compute a deterministic `sha256:<hex>` digest of a Python callable's identity & bytecode."""
    encoded = json.dumps(_canonicalize(fn), sort_keys=True, separators=(",", ":")).encode("utf-8")
    return "sha256:" + hashlib.sha256(encoded).hexdigest()


@dataclass(frozen=True)
class SessionProvenanceSpec:
    """Immutable dataset + evaluator provenance bound into the MoonBit WAL at session init."""

    dataset_id: str
    dataset_sha256: str
    evaluator_id: str
    evaluator_sha256: str
    extra: dict[str, str] | None = None
    # Host-local paths for live in-session integrity checks only.
    # NEVER serialized into config.json, WAL, sdk_manifest.json, or portable bundles.
    _dataset_source: Path | None = field(default=None, repr=False, compare=False, kw_only=True)
    _evaluator_source: Path | None = field(default=None, repr=False, compare=False, kw_only=True)

    def __post_init__(self) -> None:
        for field_name in ("dataset_id", "dataset_sha256", "evaluator_id", "evaluator_sha256"):
            val = getattr(self, field_name)
            if not isinstance(val, str) or not val.strip():
                raise ValueError(f"SessionProvenanceSpec.{field_name} must be a non-empty string")

    @classmethod
    def from_paths(
        cls,
        *,
        dataset_path: str | Path,
        evaluator_path: str | Path,
        dataset_id: str | None = None,
        evaluator_id: str | None = None,
        extra: Mapping[str, str] | None = None,
    ) -> "SessionProvenanceSpec":
        """Build a `SessionProvenanceSpec` by hashing real dataset & evaluator files/directories."""
        dp = Path(dataset_path)
        ep = Path(evaluator_path)
        return cls(
            dataset_id=dataset_id or dp.name,
            dataset_sha256=sha256_tree(dp),
            evaluator_id=evaluator_id or ep.name,
            evaluator_sha256=sha256_tree(ep),
            extra={str(k): str(v) for k, v in extra.items()} if extra else None,
            _dataset_source=dp.absolute(),
            _evaluator_source=ep.absolute(),
        )

    def to_engine_json(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "dataset_id": self.dataset_id,
            "dataset_sha256": self.dataset_sha256,
            "evaluator_id": self.evaluator_id,
            "evaluator_sha256": self.evaluator_sha256,
        }
        if self.extra is not None:
            payload["extra"] = {str(k): str(v) for k, v in self.extra.items()}
        return payload

    @classmethod
    def from_engine_json(cls, raw: Mapping[str, Any]) -> "SessionProvenanceSpec":
        ex = raw.get("extra")
        return cls(
            dataset_id=str(raw["dataset_id"]),
            dataset_sha256=str(raw["dataset_sha256"]),
            evaluator_id=str(raw["evaluator_id"]),
            evaluator_sha256=str(raw["evaluator_sha256"]),
            extra={str(k): str(v) for k, v in ex.items()} if isinstance(ex, Mapping) else None,
        )
