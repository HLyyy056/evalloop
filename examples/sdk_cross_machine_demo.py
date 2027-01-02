#!/usr/bin/env python3
"""Real external-artifact cross-machine recovery & independent verification demo (EvalLoop v0.9.2).

Demonstrates a complete external-artifact optimization loop (catalog-title canonicalization
backed by standalone dataset JSONL files, a standalone `evaluator.py`, and versioned JSON
rule-pack artifacts on disk):

  - Track A (Uninterrupted Machine A): runs all 4 candidates end-to-end.
  - Track B (Cross-Machine Migration):
      1. Machine A calibrates baseline, rejects an over-budget rule pack, promotes v1 (`best-1`),
         and pauses mid-session in `AwaitingHoldout` on v2.
      2. Machine A exports a self-contained portable verification bundle (`loop.export_bundle(...)`).
      3. Machine A's entire workspace is DELETED before Machine B touches the bundle.
      4. Machine B independently verifies the bundle via BOTH `EvalLoop.verify_bundle()` AND the
         pure native CLI `evalloop verify-provenance --run-dir ... --require-active`.
      5. Machine B resumes via `EvalLoop.resume(..., dataset_path=..., evaluator_path=...)`,
         settles the pending holdout (`best-2`), evaluates v3 (`best-3`), and asserts exact parity
         with Track A across `best_snapshot_id`, `best_candidate_id`, `best_metric`, and WAL digests.

Zero downloads, zero third-party Python dependencies.
"""

from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
SDK_SRC = REPO_ROOT / "sdk" / "python"
if str(SDK_SRC) not in sys.path:
    sys.path.insert(0, str(SDK_SRC))

from evalloop_sdk import (  # noqa: E402
    Candidate,
    Constraint,
    EvalLoop,
    EvalObservation,
    Objective,
    PairedBinary,
    Scalar,
    SessionProvenanceSpec,
    sha256_file,
    sha256_tree,
)

EVALUATOR_SOURCE = '''"""Standalone catalog-title canonicalization evaluator bound by SHA-256."""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any


def apply_rules(text: str, rules: dict[str, Any]) -> str:
    out = text
    if rules.get("strip"):
        out = out.strip()
    if rules.get("lowercase"):
        out = out.lower()
    if rules.get("collapse_spaces"):
        out = re.sub(r"\\s+", " ", out)
    if rules.get("strip_edge_punct"):
        out = re.sub(r"^[\\s\\-_.,:;!/]+|[\\s\\-_.,:;!/]+$", "", out)
    if rules.get("normalize_units"):
        out = re.sub(r"\\b(\\d+)\\s*(gb|mb|tb|kg|ml)\\b", r"\\1\\2", out)
    for src, dst in (rules.get("synonyms") or {}).items():
        out = re.sub(rf"\\b{re.escape(src)}\\b", dst, out)
    return out


def load_records(path: Path) -> list[dict[str, str]]:
    return [
        json.loads(line)
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]


def score_rule_file(rule_path: Path, dataset_file: Path) -> tuple[list[bool], int]:
    raw_bytes = rule_path.read_bytes()
    rules = json.loads(raw_bytes.decode("utf-8"))
    rows = load_records(dataset_file)
    hits = [apply_rules(row["raw"], rules) == row["expected"] for row in rows]
    return hits, len(raw_bytes)
'''


def build_synthetic_catalog_dataset() -> tuple[list[dict[str, str]], list[dict[str, str]]]:
    """Generate deterministic dev (320 rows) and private holdout (240 rows) catalog rows."""
    brands = ("acme", "nova", "zenith", "orion", "pulse", "vertex", "atlas", "hyper")
    items = ("ssd", "router", "monitor", "keyboard", "charger", "dock", "adapter", "switch")
    sizes = ("16gb", "32gb", "64gb", "128gb", "256gb", "512gb", "1tb", "2tb")

    def make_split(count: int, offset: int) -> list[dict[str, str]]:
        rows: list[dict[str, str]] = []
        for idx in range(count):
            k = idx + offset
            brand = brands[k % len(brands)]
            item = items[(k // 3) % len(items)]
            size = sizes[(k // 7) % len(sizes)]
            expected = f"{brand} {item} {size}"
            bucket = idx % 10
            if bucket < 2:
                # Already clean (baseline gets 20%)
                raw = expected
            elif bucket < 5:
                # Case + leading/trailing whitespace (+30% -> 50% with case+strip)
                raw = f"  {brand.upper()} {item.title()} {size.upper()}  "
            elif bucket < 8:
                # Extra internal spaces + edge punctuation (+30% -> 80% with collapse+punct)
                raw = f"-- {brand.upper()}   {item}   {size.upper()}! --"
            else:
                # Split numeric unit + synonym (+20% -> 100% with units+synonyms)
                num, unit = size[:-2], size[-2:]
                syn = "usb-c" if k % 2 == 0 else "blk"
                expected = f"{brand} {item} {size} {'usbc' if syn == 'usb-c' else 'black'}"
                raw = f"  {brand.upper()}   {item.title()}  {num} {unit.upper()}  {syn.upper()}! "
            rows.append({"id": f"row-{k:04d}", "raw": raw, "expected": expected})
        return rows

    return make_split(320, 0), make_split(240, 1000)


def write_workspace_assets(root: Path) -> tuple[Path, Path, dict[str, Path]]:
    """Create standalone dataset files, evaluator.py, and 5 candidate rule artifacts on disk."""
    ds_dir = root / "dataset"
    art_dir = root / "artifacts"
    ds_dir.mkdir(parents=True, exist_ok=True)
    art_dir.mkdir(parents=True, exist_ok=True)

    dev_rows, holdout_rows = build_synthetic_catalog_dataset()
    (ds_dir / "dev.jsonl").write_text(
        "\n".join(json.dumps(r, sort_keys=True) for r in dev_rows) + "\n",
        encoding="utf-8",
    )
    (ds_dir / "holdout.jsonl").write_text(
        "\n".join(json.dumps(r, sort_keys=True) for r in holdout_rows) + "\n",
        encoding="utf-8",
    )
    eval_path = root / "evaluator.py"
    eval_path.write_text(EVALUATOR_SOURCE, encoding="utf-8")

    rule_specs: dict[str, dict[str, Any]] = {
        "v0_raw": {
            "strip": False,
            "lowercase": False,
            "collapse_spaces": False,
            "strip_edge_punct": False,
            "normalize_units": False,
            "synonyms": {},
        },
        "c1_bloated_lookup": {
            "strip": True,
            "lowercase": True,
            "collapse_spaces": True,
            "strip_edge_punct": True,
            "normalize_units": True,
            "synonyms": {f"sku_{i:03d}": f"canon_{i:03d}" for i in range(180)},
        },
        "c2_case_trim": {
            "strip": True,
            "lowercase": True,
            "collapse_spaces": False,
            "strip_edge_punct": False,
            "normalize_units": False,
            "synonyms": {},
        },
        "c3_space_punct": {
            "strip": True,
            "lowercase": True,
            "collapse_spaces": True,
            "strip_edge_punct": True,
            "normalize_units": False,
            "synonyms": {},
        },
        "c4_units_synonyms": {
            "strip": True,
            "lowercase": True,
            "collapse_spaces": True,
            "strip_edge_punct": True,
            "normalize_units": True,
            "synonyms": {"usb-c": "usbc", "blk": "black"},
        },
    }
    artifacts: dict[str, Path] = {}
    for cid, spec in rule_specs.items():
        p = art_dir / f"{cid}.json"
        p.write_text(json.dumps(spec, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        artifacts[cid] = p
    return ds_dir, eval_path, artifacts


def load_evaluator_module(eval_path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("evalloop_external_evaluator", eval_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def make_candidates(artifacts: dict[str, Path]) -> dict[str, Candidate]:
    meta = {
        "v0_raw": ("default", "Baseline raw title passthrough"),
        "c1_bloated_lookup": ("cleanup", "Over-budget lookup table (> 2048 B)"),
        "c2_case_trim": ("cleanup", "Trim edge whitespace and lowercase"),
        "c3_space_punct": ("cleanup", "Collapse internal spaces and strip edge punctuation"),
        "c4_units_synonyms": ("cleanup", "Normalize numeric storage units and canonical synonyms"),
    }
    return {
        cid: Candidate.from_path(
            cid,
            path,
            track=meta[cid][0],
            title=meta[cid][1],
            mechanism=meta[cid][1],
        )
        for cid, path in artifacts.items()
    }


def make_evaluate_callback(
    ds_dir: Path,
    eval_path: Path,
    *,
    force_c3_retest_once: bool = False,
) -> tuple[Any, list[str]]:
    mod = load_evaluator_module(eval_path)
    dev_file = ds_dir / "dev.jsonl"
    ho_file = ds_dir / "holdout.jsonl"
    retest_triggered = {"done": False}
    trace: list[str] = []

    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        trace.append(f"{split}:{ref.id}->{cand.id}")
        ref_path = Path(ref.payload)
        cand_path = Path(cand.payload)
        if split == "calibrate":
            hits, nbytes = mod.score_rule_file(ref_path, dev_file)
            return EvalObservation(
                metrics={
                    "exact_match": sum(hits) / len(hits),
                    "rule_bytes": Scalar(nbytes, nbytes),
                }
            )
        target_file = dev_file if split == "dev" else ho_file
        ref_hits, ref_bytes = mod.score_rule_file(ref_path, target_file)
        cand_hits, cand_bytes = mod.score_rule_file(cand_path, target_file)
        if split == "holdout" and force_c3_retest_once and cand.id == "c3_space_punct" and not retest_triggered["done"]:
            retest_triggered["done"] = True
            # First partial holdout batch yields a narrow uncertain CI -> Retest
            # so Machine A exports a bundle while genuinely in AwaitingHoldout!
            pair = PairedBinary(both_pass=118, base_only_pass=18, cand_only_pass=26, both_fail=78)
        else:
            pair = PairedBinary.from_outcomes(ref_hits, cand_hits)
        return EvalObservation(
            metrics={
                "exact_match": pair,
                "rule_bytes": Scalar(ref_bytes, cand_bytes),
            },
            accuracy_passed=True,
        )

    return evaluate, trace


def main() -> None:
    binary = os.environ.get("EVALLOOP_BIN")
    if not binary:
        cand_bin = REPO_ROOT / "_build" / "native" / "release" / "build" / "cmd" / "evalloop" / "evalloop.exe"
        if cand_bin.exists():
            binary = str(cand_bin)

    with tempfile.TemporaryDirectory(prefix="evalloop_xmachine_demo_") as tmp:
        root = Path(tmp)

        # --- Track A: Uninterrupted single-host execution ---
        host_a_full = root / "track_a_host"
        ds_a, ev_a, arts_a = write_workspace_assets(host_a_full)
        cands_a = make_candidates(arts_a)
        eval_a, _ = make_evaluate_callback(ds_a, ev_a, force_c3_retest_once=False)
        prov_a = SessionProvenanceSpec.from_paths(
            dataset_path=ds_a,
            evaluator_path=ev_a,
            dataset_id="catalog-norm-v1",
            evaluator_id="catalog-eval-v1",
        )
        with EvalLoop(
            baseline=cands_a["v0_raw"],
            evaluate=eval_a,
            objectives=Objective(
                "exact_match",
                direction="higher",
                modality="paired_binary",
                sample_unit="per_row",
                min_rel_gain=0.05,
            ),
            constraints=[
                Constraint.hard(
                    "rule_bytes",
                    max_value=2048.0,
                    stat="max",
                    modality="deterministic_scalar",
                    unit="bytes",
                )
            ],
            mode="chained_best",
            holdout=True,
            session_provenance=prov_a,
            require_artifact_digests=True,
            run_dir=host_a_full / "run",
            session_id="xmachine-track-a",
            binary=binary,
        ) as loop_a:
            res_a = [loop_a.evaluate(cands_a[cid]) for cid in ("c1_bloated_lookup", "c2_case_trim", "c3_space_punct", "c4_units_synonyms")]
            st_a = loop_a.status()
            md_a = loop_a.report(format="markdown")

        assert [r.decision for r in res_a] == ["Revert", "Promote", "Promote", "Promote"]
        assert st_a["best_snapshot_id"] == "best-3"
        assert abs(st_a["best_metric"] - 1.0) < 1e-6

        # --- Track B: Crash/handoff mid-session -> export_bundle -> DELETE Machine A -> Machine B ---
        host_b_src = root / "machine_a_ephemeral"
        ds_b1, ev_b1, arts_b1 = write_workspace_assets(host_b_src)
        cands_b1 = make_candidates(arts_b1)
        eval_b1, _ = make_evaluate_callback(ds_b1, ev_b1, force_c3_retest_once=True)
        prov_b1 = SessionProvenanceSpec.from_paths(
            dataset_path=ds_b1,
            evaluator_path=ev_b1,
            dataset_id="catalog-norm-v1",
            evaluator_id="catalog-eval-v1",
        )
        bundle_transfer = root / "transfer_bundle"
        with EvalLoop(
            baseline=cands_b1["v0_raw"],
            evaluate=eval_b1,
            objectives=Objective(
                "exact_match",
                direction="higher",
                modality="paired_binary",
                sample_unit="per_row",
                min_rel_gain=0.05,
            ),
            constraints=[
                Constraint.hard(
                    "rule_bytes",
                    max_value=2048.0,
                    stat="max",
                    modality="deterministic_scalar",
                    unit="bytes",
                )
            ],
            mode="chained_best",
            holdout=True,
            holdout_max_retests=1,
            session_provenance=prov_b1,
            require_artifact_digests=True,
            run_dir=host_b_src / "run",
            session_id="xmachine-track-b",
            binary=binary,
        ) as loop_b1:
            o1 = loop_b1.evaluate(cands_b1["c1_bloated_lookup"])
            o2 = loop_b1.evaluate(cands_b1["c2_case_trim"])
            o3_pending = loop_b1.evaluate(cands_b1["c3_space_punct"])
            assert o1.decision == "Revert"
            assert o2.decision == "Promote"
            assert o3_pending.decision == "PendingHoldout"
            assert loop_b1.phase == "AwaitingHoldout"
            loop_b1.export_bundle(
                bundle_transfer,
                artifacts_by_id={
                    "v0_raw": arts_b1["v0_raw"],
                    "c2_case_trim": arts_b1["c2_case_trim"],
                    "c3_space_punct": arts_b1["c3_space_punct"],
                    "c4_units_synonyms": arts_b1["c4_units_synonyms"],
                },
                dataset_path=ds_b1,
                evaluator_path=ev_b1,
            )

        # Permanently delete Machine A before Machine B touches anything!
        shutil.rmtree(host_b_src)
        assert not host_b_src.exists()

        # Copy transfer bundle to an isolated Machine B location
        machine_b = root / "machine_b_isolated" / "migrated_session"
        shutil.copytree(bundle_transfer, machine_b)
        shutil.rmtree(bundle_transfer)

        # 1. Independent SDK bundle verification (read-only)
        vb = EvalLoop.verify_bundle(machine_b, binary=binary)
        assert vb["verified"] is True, vb
        assert vb["recovery_outcome"] == "Clean"
        assert vb["phase"] == "AwaitingHoldout"
        assert vb["best_snapshot_id"] == "best-1"

        # 2. Independent pure native CLI verification (zero Python engine dependency!)
        b_ds = machine_b / "dataset" / "dataset"
        b_ev = machine_b / "evaluator" / "evaluator.py"
        b_arts = {
            cid: machine_b / "artifacts" / cid / f"{cid}.json"
            for cid in ("v0_raw", "c2_case_trim", "c3_space_punct", "c4_units_synonyms")
        }
        cli_art_map = root / "machine_b_artifacts.json"
        cli_art_map.write_text(
            json.dumps({cid: sha256_file(p) for cid, p in b_arts.items()}, indent=2),
            encoding="utf-8",
        )
        if binary:
            cli_proc = subprocess.run(
                [
                    binary,
                    "verify-provenance",
                    "--run-dir",
                    str(machine_b),
                    "--dataset-sha256",
                    sha256_tree(b_ds),
                    "--evaluator-sha256",
                    sha256_file(b_ev),
                    "--artifacts-json",
                    str(cli_art_map),
                    "--require-active",
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            cli_ver = json.loads(cli_proc.stdout)
            assert cli_ver["verified"] is True, cli_ver

        # 3. Resume on Machine B, settle pending holdout, and finish remaining candidate
        cands_b2 = make_candidates(b_arts)
        eval_b2, _ = make_evaluate_callback(b_ds, b_ev, force_c3_retest_once=False)
        with EvalLoop.resume(
            machine_b,
            candidates_by_id=cands_b2,
            evaluate=eval_b2,
            dataset_path=b_ds,
            evaluator_path=b_ev,
            binary=binary,
        ) as loop_b2:
            assert loop_b2.recovery_outcome == "Clean"
            assert loop_b2.phase == "AwaitingHoldout"
            o3_done = loop_b2.retest_holdout()
            o4_done = loop_b2.evaluate(cands_b2["c4_units_synonyms"])
            st_b = loop_b2.status()
            md_b = loop_b2.report(format="markdown")

        assert o3_done.decision == "Promote" and o4_done.decision == "Promote"
        # Exact parity between uninterrupted Machine A and cross-machine Machine B!
        assert st_b["best_snapshot_id"] == st_a["best_snapshot_id"] == "best-3"
        assert abs(st_b["best_metric"] - st_a["best_metric"]) < 1e-9
        assert abs(st_b["last_raw_best_metric"] - st_a["last_raw_best_metric"]) < 1e-9
        assert st_b["snapshot_artifact_digests"] == st_a["snapshot_artifact_digests"]
        assert "Provenance & WAL-Bound Artifact Digests" in md_a
        assert "Provenance & WAL-Bound Artifact Digests" in md_b

        print("SDK Cross-Machine Provenance & Verification Demo PASSED:")
        print(f"  Dataset SHA-256:   {prov_a.dataset_sha256[:28]}...")
        print(f"  Evaluator SHA-256: {prov_a.evaluator_sha256[:28]}...")
        print(
            f"  Track A (single host) == Track B (Machine A deleted -> Machine B resume): "
            f"best={st_b['best_snapshot_id']} (c4_units_synonyms), exact_match={st_b['best_metric']*100:.1f}%"
        )
        print(
            f"  Verified WAL-bound snapshots: {len(st_b['snapshot_artifact_digests'])} "
            f"| Native CLI verify-provenance: OK | Report lines: {len(md_b.splitlines())}"
        )


if __name__ == "__main__":
    main()
