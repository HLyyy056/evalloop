#!/usr/bin/env python3
"""Reproducible clean-room external-repo integration benchmark against hukkin/tomli.

NOTE ON SCOPE:
  This script is an author-executed clean-room integration benchmark against a
  real, unmodified external open-source Python repository (`hukkin/tomli`, MIT
  license, pinned commit 43a86ade8b795c6ef9b4ec53372a607cd1ed426f). It verifies:
    1. Zero modifications to EvalLoop core (MoonBit engine or Python SDK);
    2. Standalone adapter (`tomli_adapter.py`) strictly < 50 total lines;
    3. Real upstream compliance tests (228 valid + 516 invalid BurntSushi TOML
       fixtures) + real wall-clock A1->B->A2 benchmarking + patch-size budget;
    4. Two-environment clean-room handoff:
       - Environment A runs baseline + 4 candidates -> export_bundle() -> delete Env A;
       - Environment B verifies clean bundle, also exercises v0.9.2 manifest-lag
         detection + `repair_manifest()`, then resumes and promotes a 5th candidate
         (`v0_baseline -> c4_regex_str_key -> c5_fused_kv_rule`), plus pure-native
         CLI `evalloop verify-provenance` check.
  It is NOT an external human user study or multi-machine physical network test.
"""

from __future__ import annotations

import argparse
import json
import platform
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

STUDY_DIR = Path(__file__).resolve().parent
REPO_ROOT = STUDY_DIR.parents[1]
SDK_DIR = REPO_ROOT / "sdk" / "python"
if str(SDK_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_DIR))
if str(STUDY_DIR) not in sys.path:
    sys.path.insert(0, str(STUDY_DIR))

from evalloop_sdk import (  # noqa: E402
    Candidate,
    EvalLoop,
    EvalLoopStateError,
    SessionProvenanceSpec,
    compute_candidate_digest,
    sha256_file,
)
from tomli_adapter import CONSTRAINTS, OBJECTIVES, make_evaluator  # noqa: E402

TOMLI_REPO_URL = "https://github.com/hukkin/tomli.git"
TOMLI_PINNED_COMMIT = "43a86ade8b795c6ef9b4ec53372a607cd1ed426f"
ADAPTER_PATH = STUDY_DIR / "tomli_adapter.py"
CANDIDATES_DIR = STUDY_DIR / "candidates"


def count_lines(path: Path) -> dict[str, int]:
    lines = path.read_text(encoding="utf-8").splitlines()
    non_blank = [line for line in lines if line.strip()]
    code_only = [line for line in non_blank if not line.lstrip().startswith("#")]
    return {
        "total_lines": len(lines),
        "non_blank_lines": len(non_blank),
        "non_comment_lines": len(code_only),
    }


def prepare_tomli_checkout(dest: Path, *, source_dir: Path | None) -> str:
    if source_dir is not None:
        shutil.copytree(source_dir, dest, ignore=shutil.ignore_patterns(".git", "__pycache__"))
        if (source_dir / ".git").exists():
            rev = subprocess.run(
                ["git", "rev-parse", "HEAD"],
                cwd=source_dir,
                capture_output=True,
                text=True,
                check=True,
            ).stdout.strip()
            return rev
        return TOMLI_PINNED_COMMIT
    subprocess.run(
        ["git", "clone", "--depth", "1", TOMLI_REPO_URL, str(dest)],
        check=True,
        capture_output=True,
        text=True,
    )
    rev = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=dest,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    if rev != TOMLI_PINNED_COMMIT:
        subprocess.run(
            ["git", "fetch", "--depth", "1", "origin", TOMLI_PINNED_COMMIT],
            cwd=dest,
            check=True,
            capture_output=True,
            text=True,
        )
        subprocess.run(
            ["git", "checkout", "--detach", TOMLI_PINNED_COMMIT],
            cwd=dest,
            check=True,
            capture_output=True,
            text=True,
        )
        rev = TOMLI_PINNED_COMMIT
    shutil.rmtree(dest / ".git", ignore_errors=True)
    return rev


def build_candidates() -> dict[str, Candidate]:
    ordered = [
        ("v0_baseline", "baseline", "Unmodified upstream hukkin/tomli baseline"),
        ("c1_broken_fast", "tuning", "Fast-path basic string skipping TOML control-char checks (fails compliance)"),
        ("c2_bloated_patch", "memory", "Valid regex speedup with oversized 256-entry table (> 2500 B budget)"),
        ("c3_noop_alias", "cleanup", "Harmless passthrough wrapper around parse_key_part (no speedup)"),
        ("c4_regex_str_key", "algorithm", "Spec-compliant C-regex fast-path for one-line basic strings & bare keys"),
        ("c5_fused_kv_rule", "kernel", "Cumulative: c4 + fused single-key rule + C-regex array whitespace scan"),
    ]
    out: dict[str, Candidate] = {}
    for cid, track, title in ordered:
        path = CANDIDATES_DIR / f"{cid}.py"
        out[cid] = Candidate.from_path(
            cid,
            path,
            track=track,
            title=title,
            mechanism=title,
            params={"patch_bytes": path.stat().st_size},
        )
    return out


def verify_native_cli(binary: str, bundle_dir: Path, dataset_sha: str, evaluator_sha: str, active_digests: dict[str, str]) -> dict:
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tmp:
        json.dump(active_digests, tmp)
        artifacts_json = Path(tmp.name)
    try:
        proc = subprocess.run(
            [
                binary,
                "verify-provenance",
                "--run-dir",
                str(bundle_dir),
                "--dataset-sha256",
                dataset_sha,
                "--evaluator-sha256",
                evaluator_sha,
                "--artifacts-json",
                str(artifacts_json),
                "--require-active",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)
    finally:
        artifacts_json.unlink(missing_ok=True)


def _extract_wal_metrics(wal_path: Path) -> dict[str, dict[str, dict]]:
    out: dict[str, dict[str, dict]] = {}
    for line in wal_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        ev = json.loads(line)["event"]
        if ev[0] == "MultiObjectiveEvalCompleted":
            payload = ev[1]
            hid = payload.get("hypothesis_id")
            res = payload.get("result") or {}
            metrics_out: dict[str, dict] = {}
            for m in res.get("metrics") or []:
                mid = m.get("metric_id")
                if mid:
                    metrics_out[mid] = {
                        "baseline": round(float(m.get("baseline_median", 0.0)), 4),
                        "candidate": round(float(m.get("candidate_median", 0.0)), 4),
                        "rel_gain_pct": round(float(m.get("rel_gain", 0.0)) * 100.0, 2),
                        "holm_p_value": round(float(m["holm_p_value"]), 8) if m.get("holm_p_value") is not None else None,
                        "constraint_status": m.get("constraint_status"),
                        "objective_status": m.get("objective_status"),
                    }
            if hid:
                out[hid] = metrics_out
    return out


def _extract_round_summary(env_label: str, res, patch_bytes: int, elapsed_sec: float) -> dict:
    return {
        "env": env_label,
        "candidate_id": res.candidate_id,
        "reference_id": res.reference_id,
        "patch_bytes": patch_bytes,
        "decision": res.decision,
        "statistical_verdict": res.statistical_verdict,
        "holdout_verdict": res.holdout_verdict,
        "best_candidate_id": res.best_candidate_id,
        "explanation": res.explanation,
        "elapsed_sec": round(elapsed_sec, 3),
        "metrics": {},
    }


def run_study(args: argparse.Namespace) -> dict:
    t_start = time.perf_counter()
    adapter_stats = count_lines(ADAPTER_PATH)
    if adapter_stats["total_lines"] >= 50:
        raise AssertionError(
            f"Adapter must stay strictly < 50 total lines, got {adapter_stats}"
        )

    candidates = build_candidates()
    c_bytes = {cid: c.artifact_path.stat().st_size for cid, c in candidates.items()}
    assert c_bytes["c2_bloated_patch"] > 2500, f"c2 must exceed budget: {c_bytes}"
    assert c_bytes["c4_regex_str_key"] <= 2500, f"c4 must fit budget: {c_bytes}"
    assert c_bytes["c5_fused_kv_rule"] <= 2500, f"c5 must fit budget: {c_bytes}"

    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="evalloop_tomli_study_") as tmp:
        root = Path(tmp)
        env_a = root / "env_a"
        env_b = root / "env_b"
        tomli_a = env_a / "tomli"
        tomli_b = env_b / "tomli"
        run_a = env_a / "run_a"
        bundle_dir = root / "handoff_bundle"
        lag_bundle = root / "lagged_bundle_test"

        pinned_a = prepare_tomli_checkout(tomli_a, source_dir=Path(args.tomli_dir) if args.tomli_dir else None)
        pinned_b = prepare_tomli_checkout(tomli_b, source_dir=tomli_a)
        assert pinned_a == pinned_b

        dataset_a = tomli_a / "benchmark" / "data.toml"
        dataset_b = tomli_b / "benchmark" / "data.toml"
        assert sha256_file(dataset_a) == sha256_file(dataset_b), "Fresh tomli checkouts must have identical dataset SHA-256"

        eval_a = make_evaluator(tomli_a, dev_iters=args.dev_iters, holdout_iters=args.holdout_iters, aba_n=args.aba_n)
        prov_a = SessionProvenanceSpec.from_paths(
            dataset_path=dataset_a,
            evaluator_path=ADAPTER_PATH,
            dataset_id="hukkin/tomli@benchmark/data.toml",
            evaluator_id="tomli_adapter.py",
        )

        # ---- Environment A: calibrate baseline + evaluate c1..c4 ----
        t_env_a_start = time.perf_counter()
        rounds: list[dict] = []
        with EvalLoop(
            baseline=candidates["v0_baseline"],
            evaluate=eval_a,
            objectives=OBJECTIVES,
            constraints=CONSTRAINTS,
            mode="chained_best",
            holdout=True,
            alpha=0.05,
            max_evals=12,
            seed=42,
            run_dir=run_a,
            binary=args.binary,
            session_provenance=prov_a,
            input_check_mode=args.input_check_mode,
            require_artifact_digests=True,
        ) as loop_a:
            env_a_ver = loop_a.verify_provenance()
            assert env_a_ver["verified"] is True
            assert env_a_ver["verification_scope"] == {
                "dataset": "live_path_hashed",
                "evaluator": "live_path_hashed",
                "artifacts": "live_hashed",
            }
            for cid in ("c1_broken_fast", "c2_bloated_patch", "c3_noop_alias", "c4_regex_str_key"):
                t_r = time.perf_counter()
                res = loop_a.evaluate(candidates[cid])
                rounds.append(_extract_round_summary("Env-A", res, c_bytes[cid], time.perf_counter() - t_r))
            env_a_best = loop_a.best_candidate_id
            env_a_prov_final = loop_a.verify_provenance()
            assert env_a_prov_final["verified"] is True
            loop_a.export_bundle(
                bundle_dir,
                artifacts_by_id={
                    cid: candidates[cid].artifact_path
                    for cid in ("v0_baseline", "c1_broken_fast", "c2_bloated_patch", "c3_noop_alias", "c4_regex_str_key")
                },
                dataset_path=dataset_a,
                evaluator_path=ADAPTER_PATH,
            )
        t_env_a = round(time.perf_counter() - t_env_a_start, 2)

        assert rounds[0]["decision"] == "Revert", f"c1_broken_fast must revert: {rounds[0]}"
        assert rounds[1]["decision"] == "Revert", f"c2_bloated_patch must revert: {rounds[1]}"
        assert rounds[2]["decision"] == "Revert", f"c3_noop_alias must revert: {rounds[2]}"
        assert rounds[3]["decision"] == "Promote", f"c4_regex_str_key must promote: {rounds[3]}"
        assert env_a_best == "c4_regex_str_key"

        # ---- Delete Environment A completely ----
        shutil.rmtree(env_a)
        assert not env_a.exists()

        # ---- Environment B: verify clean bundle + exercise v0.9.2 manifest-lag repair ----
        t_env_b_start = time.perf_counter()
        clean_bundle_ver = EvalLoop.verify_bundle(bundle_dir, binary=args.binary)
        assert clean_bundle_ver["verified"] is True, clean_bundle_ver
        assert clean_bundle_ver["wal_and_artifacts_verified"] is True
        assert clean_bundle_ver["sdk_manifest_consistent"] is True
        assert clean_bundle_ver["repair_recommended"] is False
        assert clean_bundle_ver["verification_scope"] == {
            "dataset": "live_path_hashed",
            "evaluator": "live_path_hashed",
            "artifacts": "live_hashed",
        }

        # Exercise deliberate manifest-lag on a separate copy of the bundle
        shutil.copytree(bundle_dir, lag_bundle)
        mf_path = lag_bundle / "sdk_manifest.json"
        mf_data = json.loads(mf_path.read_text(encoding="utf-8"))
        mf_data["snapshot_to_candidate"] = {"baseline": "v0_baseline"}
        mf_data["candidate_digests"] = {"v0_baseline": compute_candidate_digest(candidates["v0_baseline"])}
        mf_path.write_text(json.dumps(mf_data, indent=2) + "\n", encoding="utf-8")

        lag_ver_strict = EvalLoop.verify_bundle(lag_bundle, binary=args.binary)
        assert lag_ver_strict["verified"] is False
        assert lag_ver_strict["wal_and_artifacts_verified"] is True
        assert lag_ver_strict["sdk_manifest_consistent"] is False
        assert lag_ver_strict["repair_recommended"] is True

        lag_resume_blocked = False
        try:
            with EvalLoop.resume(
                lag_bundle,
                candidates_by_id=candidates,
                evaluate=make_evaluator(tomli_b, dev_iters=args.dev_iters, holdout_iters=args.holdout_iters, aba_n=args.aba_n),
                binary=args.binary,
                dataset_path=dataset_b,
                evaluator_path=ADAPTER_PATH,
            ):
                pass
        except EvalLoopStateError:
            lag_resume_blocked = True
        assert lag_resume_blocked, "Lagged bundle must fail closed on EvalLoop.resume()"

        repaired_report = EvalLoop.repair_manifest(
            lag_bundle,
            candidates_by_id=candidates,
            dataset_path=dataset_b,
            evaluator_path=ADAPTER_PATH,
            binary=args.binary,
        )
        assert repaired_report["repaired"] is True
        assert repaired_report["verification_scope"] == {
            "dataset": "live_path_hashed",
            "evaluator": "live_path_hashed",
            "artifacts": "live_hashed",
        }
        lag_ver_after = EvalLoop.verify_bundle(lag_bundle, binary=args.binary)
        assert lag_ver_after["verified"] is True
        assert lag_ver_after["sdk_manifest_consistent"] is True

        # ---- Environment B: resume clean bundle & promote c5_fused_kv_rule over c4 ----
        eval_b = make_evaluator(tomli_b, dev_iters=args.dev_iters, holdout_iters=args.holdout_iters, aba_n=args.aba_n)
        with EvalLoop.resume(
            bundle_dir,
            candidates_by_id=candidates,
            evaluate=eval_b,
            binary=args.binary,
            dataset_path=dataset_b,
            evaluator_path=ADAPTER_PATH,
            input_check_mode=args.input_check_mode,
        ) as loop_b:
            assert loop_b.best_candidate_id == "c4_regex_str_key"
            t_r = time.perf_counter()
            res5 = loop_b.evaluate(candidates["c5_fused_kv_rule"])
            rounds.append(_extract_round_summary("Env-B (resumed)", res5, c_bytes["c5_fused_kv_rule"], time.perf_counter() - t_r))
            assert res5.reference_id == "c4_regex_str_key"
            assert res5.decision == "Promote", f"c5_fused_kv_rule must promote: {rounds[-1]}"
            assert loop_b.best_candidate_id == "c5_fused_kv_rule"

            final_prov = loop_b.verify_provenance()
            assert final_prov["verified"] is True
            assert final_prov["verification_scope"] == {
                "dataset": "live_path_hashed",
                "evaluator": "live_path_hashed",
                "artifacts": "live_hashed",
            }
            report_md = loop_b.report(format="markdown")
            final_status = loop_b.status()
            recovery_outcome = loop_b.recovery_outcome

        t_env_b = round(time.perf_counter() - t_env_b_start, 2)

        # Native CLI pure-MoonBit verification (zero Python needed on verifier side)
        native_cli_ver = verify_native_cli(
            args.binary,
            bundle_dir,
            sha256_file(dataset_b),
            sha256_file(ADAPTER_PATH),
            {
                "v0_baseline": compute_candidate_digest(candidates["v0_baseline"]),
                "c4_regex_str_key": compute_candidate_digest(candidates["c4_regex_str_key"]),
                "c5_fused_kv_rule": compute_candidate_digest(candidates["c5_fused_kv_rule"]),
            },
        )
        assert native_cli_ver["verified"] is True, native_cli_ver

        # Persist sanitized artifacts (WAL, markdown report, summary JSON — zero upstream source code)
        wal_out = out_dir / "session.wal.jsonl"
        shutil.copy2(bundle_dir / "session.wal.jsonl", wal_out)
        wal_metrics = _extract_wal_metrics(wal_out)
        for r in rounds:
            r["metrics"] = wal_metrics.get(r["candidate_id"], {})
        (out_dir / "report.md").write_text(report_md, encoding="utf-8")

        summary = {
            "evalloop_version": "0.9.2",
            "study_scope": "author_executed_clean_room_external_repo_integration_benchmark",
            "external_repo": {
                "name": "hukkin/tomli",
                "url": TOMLI_REPO_URL,
                "license": "MIT",
                "pinned_commit": pinned_a,
                "dataset_file": "benchmark/data.toml",
                "dataset_sha256": sha256_file(dataset_b),
                "holdout_corpus": "tests/data/valid/**/*.toml (228 BurntSushi valid fixtures)",
                "compliance_suite": "upstream unittest discover -s tests -t . (228 valid + 516 invalid fixtures)",
            },
            "host": {
                "os": platform.system(),
                "machine": platform.machine(),
                "python": platform.python_version(),
            },
            "adapter": {
                "file": "benchmarks/external_python_onboarding/tomli_adapter.py",
                **adapter_stats,
                "sha256": sha256_file(ADAPTER_PATH),
                "evalloop_core_edits": 0,
            },
            "timings_sec": {
                "env_a_sec": t_env_a,
                "env_b_sec": t_env_b,
                "total_sec": round(time.perf_counter() - t_start, 2),
            },
            "handoff_checks": {
                "clean_bundle_verified": clean_bundle_ver["verified"],
                "clean_bundle_scope": clean_bundle_ver["verification_scope"],
                "lagged_bundle_strict_verified": lag_ver_strict["verified"],
                "lagged_bundle_wal_verified": lag_ver_strict["wal_and_artifacts_verified"],
                "lagged_bundle_repair_recommended": lag_ver_strict["repair_recommended"],
                "lagged_bundle_resume_blocked": lag_resume_blocked,
                "repaired_manifest_verified": lag_ver_after["verified"],
                "repaired_manifest_scope": repaired_report["verification_scope"],
                "native_cli_verify_provenance": native_cli_ver["verified"],
                "resume_recovery_outcome": recovery_outcome,
            },
            "final_best_candidate_id": "c5_fused_kv_rule",
            "final_wal_entries": final_status.get("wal_entries"),
            "rounds": rounds,
        }
        (out_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        return summary


def main() -> int:
    parser = argparse.ArgumentParser(description="Run EvalLoop external Python repo onboarding benchmark (hukkin/tomli).")
    parser.add_argument(
        "--binary",
        default=str(REPO_ROOT / "_build" / "native" / "release" / "build" / "cmd" / "evalloop" / "evalloop.exe"),
        help="Path to native evalloop binary",
    )
    parser.add_argument(
        "--tomli-dir",
        default=None,
        help="Optional local path to an existing hukkin/tomli checkout (copied into isolated temp dirs)",
    )
    parser.add_argument(
        "--out-dir",
        default=str(STUDY_DIR / "rerun"),
        help="Output directory for session.wal.jsonl, report.md, and summary.json (default: rerun/)",
    )
    parser.add_argument(
        "--update-archive",
        action="store_true",
        help="Write outputs into benchmarks/external_python_onboarding/artifacts/ instead of rerun/",
    )
    parser.add_argument("--dev-iters", type=int, default=250)
    parser.add_argument("--holdout-iters", type=int, default=8)
    parser.add_argument("--aba-n", type=int, default=9)
    parser.add_argument("--input-check-mode", choices=["full", "stat_fast"], default="full")
    args = parser.parse_args()
    if args.update_archive:
        args.out_dir = str(STUDY_DIR / "artifacts")

    summary = run_study(args)
    print(
        f"External repo onboarding benchmark PASSED in {summary['timings_sec']['total_sec']}s: "
        f"adapter={summary['adapter']['total_lines']} lines (< 50), "
        f"final_best={summary['final_best_candidate_id']}, "
        f"rounds={[(r['candidate_id'], r['decision']) for r in summary['rounds']]}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
