"""Standalone EvalLoop adapter (< 50 total lines) for unmodified hukkin/tomli."""
from __future__ import annotations
import importlib.util, itertools, subprocess, sys, types
from pathlib import Path
from evalloop_sdk import AbaSamples, Candidate, Constraint, EvalObservation, Objective, Scalar

_SEQ, HOLDOUT_DIR = itertools.count(), Path(__file__).resolve().parent / "holdout_corpus"
OBJECTIVES = [Objective("parse_ms", direction="lower", modality="continuous_aba", sample_unit="per_batch", min_rel_gain=0.03)]
CONSTRAINTS = [Constraint.hard("patch_bytes", max_value=2500.0, stat="max", modality="deterministic_scalar")]

def _load_mod(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod

def load_parser(repo: Path, patch: Path):
    src, tag = repo / "src" / "tomli", f"_tomli_iso_{next(_SEQ)}"
    pkg = types.ModuleType(tag); pkg.__path__, sys.modules[tag] = [str(src)], pkg
    for name in ("_types", "_re", "_parser"):
        mod = _load_mod(f"{tag}.{name}", src / f"{name}.py")
    _load_mod(f"{tag}._ov", patch).apply(mod)
    return mod

def check_upstream_tests(repo: Path, patch: Path) -> bool:
    code = (
        "import importlib.util,sys,unittest;sys.path.insert(0,'src');import tomli._parser as p;"
        "s=importlib.util.spec_from_file_location('ov',sys.argv[1]);m=importlib.util.module_from_spec(s);"
        "s.loader.exec_module(m);m.apply(p);r=unittest.TextTestRunner(verbosity=0).run("
        "unittest.defaultTestLoader.discover('tests',top_level_dir='.'));sys.exit(0 if r.wasSuccessful() else 1)"
    )
    return subprocess.run([sys.executable, "-c", code, str(patch.resolve())], cwd=repo, capture_output=True).returncode == 0

def make_evaluator(repo: Path, *, holdout_dir: Path = HOLDOUT_DIR, dev_iters: int = 250, holdout_iters: int = 25, aba_n: int = 9):
    dev_doc, holdout_docs = (repo / "benchmark" / "data.toml").read_text(encoding="utf-8"), None
    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        nonlocal holdout_docs
        ref_p, cand_p = load_parser(repo, ref.artifact_path), load_parser(repo, cand.artifact_path)
        if split == "holdout":
            holdout_docs = holdout_docs or [f.read_text(encoding="utf-8") for f in sorted(holdout_dir.glob("*.toml"))]
            run = lambda fn: [fn(d) for _ in range(holdout_iters) for d in holdout_docs]
        else:
            run = lambda fn: [fn(dev_doc) for _ in range(dev_iters)]
        aba = AbaSamples.measure(lambda: run(ref_p.loads), lambda: run(cand_p.loads), n=aba_n, warmup=1)
        size = Scalar(baseline=float(ref.artifact_path.stat().st_size), candidate=float(cand.artifact_path.stat().st_size))
        return EvalObservation(metrics={"parse_ms": aba, "patch_bytes": size}, accuracy_passed=check_upstream_tests(repo, cand.artifact_path))
    return evaluate
