#!/usr/bin/env python3
"""Adversarial control-flow tests for benchmarks/external_moonbitlang_x/run_external_study.py
against the compiled native `evalloop mcp` server."""

from __future__ import annotations

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "benchmarks" / "external_moonbitlang_x"))
import run_external_study as ext  # noqa: E402


def make_exec_aba(a1, b, a2, p_val=0.000108, acc="Passed"):
    base = sorted(a1 + a2)[len(a1 + a2) // 2]
    cand = sorted(b)[len(b) // 2]
    rel = (base - cand) / base
    return {
        "a1_ms": a1,
        "b_ms": b,
        "a2_ms": a2,
        "accuracy_status": acc,
        "candidate_stdout_hash": "deadbeef1234567890abcdef",
        "aba_result": {
            "conservative_baseline": base,
            "candidate_median": cand,
            "rel_gain": rel,
            "mann_whitney": {"effective_p_value": p_val},
        },
    }


def make_specs(tmp: Path, builder_called: list[bool]):
    b1 = tmp / "cand1.exe"
    b2 = tmp / "cand2.exe"
    b3 = tmp / "cand3.exe"
    b1_68 = tmp / "cand1_68.exe"
    for p in (b1, b2, b3, b1_68):
        p.write_text("stub", encoding="utf-8")

    def build_r2():
        builder_called.append(True)
        return b1_68

    return [
        {
            "hyp": {
                "hypothesis_id": "h-01-sb-prealloc-64",
                "track": "string_ident_fastpath",
                "title": "R1",
                "mechanism": "m1",
                "target_metric": "eager_string_builder_alloc",
                "params": {"sb_capacity": ["Number", 64.0]},
                "target_files": ["json5/lex_string.mbt"],
                "patch_content": "patch-1-unique",
                "falsification": {
                    "expected_direction": "LowerIsBetter",
                    "min_expected_rel_gain": 0.03,
                    "falsify_if": "gain < 3%",
                    "guard_invariants": ["tests"],
                },
            },
            "job_id": "job-1",
            "cand_bin": b1,
            "patch_name": "01_speculative_sb_prealloc.patch",
            "test_key": "cand1",
            "new_bottlenecks": [
                "utf16_read_char_overhead",
                "eager_string_builder_alloc",
                "lexscan_dfa_dispatch",
            ],
            "tags": ["r1"],
        },
        {
            "hyp": {
                "hypothesis_id": "h-02-sb-prealloc-68-dup",
                "track": "string_ident_fastpath",
                "title": "R2",
                "mechanism": "m2",
                "target_metric": "eager_string_builder_alloc",
                "params": {"sb_capacity": ["Number", 68.0]},
                "target_files": ["json5/lex_string.mbt"],
                "patch_content": "patch-2-unique",
                "falsification": {
                    "expected_direction": "LowerIsBetter",
                    "min_expected_rel_gain": 0.03,
                    "falsify_if": "gain < 3%",
                    "guard_invariants": ["tests"],
                },
            },
            "job_id": "job-2",
            "cand_bin": None,
            "cand_builder": build_r2,
            "patch_name": "01_speculative_sb_prealloc.patch (capacity=68)",
            "test_key": "cand1_68",
            "new_bottlenecks": ["utf16_read_char_overhead"],
            "tags": ["r2"],
        },
        {
            "hyp": {
                "hypothesis_id": "h-03-lazy-sb-fast-scan",
                "track": "string_ident_fastpath",
                "title": "R3",
                "mechanism": "m3",
                "target_metric": "utf16_read_char_overhead",
                "params": {"sb_capacity": ["Number", 0.0]},
                "target_files": ["json5/lex_misc.mbt"],
                "patch_content": "patch-3-unique",
                "falsification": {
                    "expected_direction": "LowerIsBetter",
                    "min_expected_rel_gain": 0.10,
                    "falsify_if": "gain < 10%",
                    "guard_invariants": ["tests"],
                },
            },
            "job_id": "job-3",
            "cand_bin": b2,
            "patch_name": "02_lazy_sb_and_fast_scan.patch",
            "test_key": "cand2",
            "new_bottlenecks": ["lexscan_dfa_dispatch"],
            "tags": ["r3"],
        },
        {
            "hyp": {
                "hypothesis_id": "h-04-ascii-lexer-clinger-map",
                "track": "lexer_dispatch",
                "title": "R4",
                "mechanism": "m4",
                "target_metric": "lexscan_dfa_dispatch",
                "params": {"map_capacity": ["Number", 8.0]},
                "target_files": ["json5/lex_main.mbt"],
                "patch_content": "patch-4-unique",
                "falsification": {
                    "expected_direction": "LowerIsBetter",
                    "min_expected_rel_gain": 0.05,
                    "falsify_if": "gain < 5%",
                    "guard_invariants": ["tests"],
                },
            },
            "job_id": "job-4",
            "cand_bin": b3,
            "patch_name": "03_full_ascii_lexer_clinger_map.patch",
            "test_key": "cand3",
            "new_bottlenecks": ["json_ast_allocation"],
            "tags": ["r4"],
        },
    ], (b1, b1_68, b2, b3)


def make_base_trace():
    return {
        "evalloop_version": "evalloop 0.5.0",
        "upstream_repo": "https://github.com/moonbitlang/x",
        "upstream_sha": "860c41ad21f173c0411b0dfe978e157e19d3b508",
        "samples_per_window": 6,
        "warmup_runs": 3,
        "weighted_baseline_ms": 60.0,
        "goal_metric_ms": 38.4,
        "upstream_tests": {
            "baseline": {"native": "Total tests: 78, passed: 78, failed: 0."},
            "cand1": {"native": "Total tests: 78, passed: 78, failed: 0."},
            "cand1_68": {"native": "Total tests: 78, passed: 78, failed: 0."},
            "cand2": {"native": "Total tests: 78, passed: 78, failed: 0."},
            "cand3": {
                "wasm-gc": "Total tests: 80, passed: 80, failed: 0.",
                "js": "Total tests: 80, passed: 80, failed: 0.",
                "native": "Total tests: 80, passed: 80, failed: 0.",
            },
        },
        "rounds": [],
    }


def run_scenario(binary: str, name: str, measure_factory):
    with tempfile.TemporaryDirectory(prefix=f"adv_{name}_") as td:
        tmp = Path(td)
        run_dir = tmp / "run"
        run_dir.mkdir()
        base_bin = tmp / "base.exe"
        base_bin.write_text("base", encoding="utf-8")
        builder_called: list[bool] = []
        specs, bins = make_specs(tmp, builder_called)
        trace = make_base_trace()
        h2h_calls: list[tuple[str, str]] = []

        measure_fn = measure_factory(base_bin, bins, h2h_calls)
        cal = {
            "json5_config_large": [65.0, 65.1, 64.9, 65.0, 65.2, 64.8],
            "json5_escaped_unicode": [45.0, 45.1, 44.9, 45.0, 45.2, 44.8],
        }
        mcp = ext.McpClient(binary, run_dir, client_version="0.5.0")
        try:
            best = ext.execute_experiment_loop(
                mcp=mcp,
                evalloop_bin=binary,
                base_bin=base_bin,
                actual_sha=trace["upstream_sha"],
                cal_samples=cal,
                w_base=59.0,
                goal_metric=37.76,
                samples=6,
                warmup=3,
                round_specs=specs,
                measure_fn=measure_fn,
                trace=trace,
            )
            st = mcp.tool("evalloop_get_status", {})["status"]
        finally:
            mcp.close()

        trace["final_status"] = st
        trace["wal_recovery_check"] = {"recovery_outcome": "Clean"}
        md_path = tmp / "CASE_STUDY.md"
        ext.write_case_study_md(trace, md_path)
        return best, trace, md_path.read_text(encoding="utf-8"), builder_called, h2h_calls


def test_drift_halt(binary: str) -> None:
    def factory(base_bin, bins, h2h_calls):
        b1, b1_68, b2, b3 = bins

        def measure(cur_base, cand, case):
            if cand == b1:
                return (
                    make_exec_aba([65.0] * 6, [64.5] * 6, [65.0] * 6)
                    if case["cli_case"] == "config"
                    else make_exec_aba([45.0] * 6, [44.8] * 6, [45.0] * 6)
                )
            if cand == b2:
                return (
                    make_exec_aba([65.0] * 6, [50.0] * 6, [95.0] * 6)
                    if case["cli_case"] == "config"
                    else make_exec_aba([45.0] * 6, [35.0] * 6, [70.0] * 6)
                )
            raise AssertionError(f"Unexpected measurement on {cand}")

        return measure

    best, trace, md, _, _ = run_scenario(binary, "drift_halt", factory)
    assert not best["promoted"], f"Expected no promotion on DriftHalt, got {best}"
    assert ext.decision_tag(trace["rounds"][2]["evaluation"]["final_decision"]) == "DriftHalt"
    assert trace["rounds"][3]["skipped"] is True, f"R4 must be skipped after DriftHalt: {trace['rounds'][3]}"
    assert "No Candidate Promoted in This Run" in md
    assert "Actual Promoted Winner" not in md


def test_r1_promote_admits_r2(binary: str) -> None:
    def factory(base_bin, bins, h2h_calls):
        b1, b1_68, b2, b3 = bins

        def measure(cur_base, cand, case):
            if cand == b1:
                return (
                    make_exec_aba([65.0, 65.1, 65.2, 65.3, 65.4, 65.5], [58.0, 58.1, 58.2, 58.3, 58.4, 58.5], [65.0, 65.1, 65.2, 65.3, 65.4, 65.5])
                    if case["cli_case"] == "config"
                    else make_exec_aba([45.0, 45.1, 45.2, 45.3, 45.4, 45.5], [41.0, 41.1, 41.2, 41.3, 41.4, 41.5], [45.0, 45.1, 45.2, 45.3, 45.4, 45.5])
                )
            if cand == b1_68:
                return (
                    make_exec_aba([58.0] * 6, [57.9] * 6, [58.0] * 6)
                    if case["cli_case"] == "config"
                    else make_exec_aba([41.0] * 6, [41.0] * 6, [41.0] * 6)
                )
            if cand == b2:
                return (
                    make_exec_aba([58.0, 58.1, 58.2, 58.3, 58.4, 58.5], [46.0, 46.1, 46.2, 46.3, 46.4, 46.5], [58.0, 58.1, 58.2, 58.3, 58.4, 58.5])
                    if case["cli_case"] == "config"
                    else make_exec_aba([41.0, 41.1, 41.2, 41.3, 41.4, 41.5], [34.0, 34.1, 34.2, 34.3, 34.4, 34.5], [41.0, 41.1, 41.2, 41.3, 41.4, 41.5])
                )
            if cand == b3:
                return (
                    make_exec_aba([46.0, 46.1, 46.2, 46.3, 46.4, 46.5], [37.0, 37.1, 37.2, 37.3, 37.4, 37.5], [46.0, 46.1, 46.2, 46.3, 46.4, 46.5])
                    if case["cli_case"] == "config"
                    else make_exec_aba([34.0, 34.1, 34.2, 34.3, 34.4, 34.5], [30.0, 30.1, 30.2, 30.3, 30.4, 30.5], [34.0, 34.1, 34.2, 34.3, 34.4, 34.5])
                )
            raise AssertionError(f"Unexpected cand {cand}")

        return measure

    best, trace, _, builder_called, _ = run_scenario(binary, "r1_promote", factory)
    assert builder_called == [True], "R2 lazy builder MUST run when R1 promotes!"
    assert trace["rounds"][0]["evaluation"]["final_decision"] == "Promote"
    assert trace["rounds"][1]["admitted"] is True
    assert best["promoted"] is True


def test_r4_revert_keeps_best1(binary: str) -> None:
    def factory(base_bin, bins, h2h_calls):
        b1, b1_68, b2, b3 = bins

        def measure(cur_base, cand, case):
            if cur_base == base_bin and cand in (b2, b3):
                h2h_calls.append((cur_base.name, cand.name))
            if cand == b1:
                return (
                    make_exec_aba([65.0] * 6, [64.8] * 6, [65.0] * 6)
                    if case["cli_case"] == "config"
                    else make_exec_aba([45.0] * 6, [44.9] * 6, [45.0] * 6)
                )
            if cand == b2:
                return (
                    make_exec_aba([65.0, 65.1, 65.2, 65.3, 65.4, 65.5], [48.0, 48.1, 48.2, 48.3, 48.4, 48.5], [65.0, 65.1, 65.2, 65.3, 65.4, 65.5])
                    if case["cli_case"] == "config"
                    else make_exec_aba([45.0, 45.1, 45.2, 45.3, 45.4, 45.5], [37.0, 37.1, 37.2, 37.3, 37.4, 37.5], [45.0, 45.1, 45.2, 45.3, 45.4, 45.5])
                )
            if cand == b3:
                return (
                    make_exec_aba([48.0] * 6, [47.8] * 6, [48.0] * 6)
                    if case["cli_case"] == "config"
                    else make_exec_aba([37.0] * 6, [37.0] * 6, [37.0] * 6)
                )
            raise AssertionError(f"Unexpected cand {cand}")

        return measure

    best, trace, md, _, h2h_calls = run_scenario(binary, "r4_revert", factory)
    assert trace["rounds"][2]["evaluation"]["final_decision"] == "Promote"
    assert ext.decision_tag(trace["rounds"][3]["evaluation"]["final_decision"]) == "Revert"
    assert best["patch"] == "02_lazy_sb_and_fast_scan.patch", f"Expected best-1, got {best}"
    assert all(c == "cand2.exe" for _, c in h2h_calls), f"H2H measured reverted candidate! {h2h_calls}"
    assert "Actual Promoted Winner (`02_lazy_sb_and_fast_scan.patch`)" in md
    assert "Winner Integrity Note" in md


def test_upstream_dir_never_mutated() -> None:
    with tempfile.TemporaryDirectory(prefix="adv_dirty_upstream_") as td:
        src = Path(td) / "caller_repo"
        src.mkdir()
        subprocess.run(["git", "init"], cwd=src, check=True, capture_output=True)
        subprocess.run(["git", "config", "user.email", "t@example.com"], cwd=src, check=True, capture_output=True)
        subprocess.run(["git", "config", "user.name", "Test"], cwd=src, check=True, capture_output=True)
        (src / "json5").mkdir()
        (src / "json5/a.mbt").write_text("orig\n", encoding="utf-8")
        subprocess.run(["git", "add", "."], cwd=src, check=True, capture_output=True)
        subprocess.run(["git", "commit", "-m", "init"], cwd=src, check=True, capture_output=True)
        (src / "json5/a.mbt").write_text("UNCOMMITTED_USER_WORK\n", encoding="utf-8")
        (src / "wip.txt").write_text("KEEP_ME\n", encoding="utf-8")

        work = Path(td) / "temp_root"
        work.mkdir()
        iso_dir, _ = ext.prepare_upstream_workspace(work, src, "nonexistent_ref")
        assert iso_dir != src
        assert (src / "json5/a.mbt").read_text(encoding="utf-8") == "UNCOMMITTED_USER_WORK\n"
        assert (src / "wip.txt").read_text(encoding="utf-8") == "KEEP_ME\n"
        assert (iso_dir / "json5/a.mbt").read_text(encoding="utf-8") == "orig\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="Adversarial control-flow tests for run_external_study.py")
    parser.add_argument("--binary", required=True, help="Path to compiled native evalloop binary")
    args = parser.parse_args()
    test_drift_halt(args.binary)
    test_r1_promote_admits_r2(args.binary)
    test_r4_revert_keeps_best1(args.binary)
    test_upstream_dir_never_mutated()
    print("External study runner adversarial control-flow tests (4/4) PASSED!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
