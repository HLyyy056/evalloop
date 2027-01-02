#!/usr/bin/env python3
"""Real public cross-domain RAG retrieval case study on BEIR NFCorpus (v0.9.1).

Drives EvalLoop's unified multi-protocol multi-objective engine (`evalloop mcp`)
with explicitly pinned per-metric statistical modalities:
  - `hit_at_5`              (HigherIsBetter, Objective, modality=PairedBinary, sample_unit=per_query)
  - `batch_sparse_score_ms` (LowerIsBetter,  HardConstraint Median <= 30 ms, modality=ContinuousAba,
                             sample_unit=batch_sparse_matmul_pass — independent A1/B/A2 timings)
  - `doc_csr_bytes`         (LowerIsBetter,  HardConstraint Max <= pre-committed cap,
                             modality=DeterministicScalar, sample_unit=doc_csr_snapshot)

Demonstrates two separate study protocols and all three real decision outcomes:
  1. Budget-contrast mode (`3,000,000 B` tight vs `10,000,000 B` loose, pre-committed upfront,
     never derived from candidate sizes; lazy `test.tsv` holdout read only after PendingHoldout):
       - Over-budget `h-01-tfidf-fulltext-bigrams` -> Revert (tight) vs Promote (loose)
       - No-gain     `h-02-title-stopwords-noop`   -> Revert
       - Compact     `h-03-bm25-compact`           -> Promote
  2. Pre-registered additional split (`qrels/dev.tsv`, unused in dev/test, 319 text-deduped queries):
       - Fixed candidate (`h-03-bm25-compact`), cap (`3,000,000 B`), SLA (`30 ms`), and rules
         committed before reading `qrels/dev.tsv` -> PendingHoldout -> Retest (`UncertainBoundary`),
         showing EvalLoop refusing premature promotion when the 95% CI does not exclude regression.

Official public dataset:
  BEIR NFCorpus (3,633 PubMed docs, disjoint train/dev/test qrels)
  https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip

No dataset archive, raw document text, or query text is ever written into the repository.
Only sanitized aggregate metrics, SHA-256 manifest digest, configs, and EvalLoop WAL
artifacts are persisted under `benchmarks/real_rag_case_study/artifacts/`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
import time
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Callable

import numpy as np
from scipy import sparse, stats
from sklearn.feature_extraction.text import CountVectorizer, TfidfVectorizer

NFCORPUS_URL = (
    "https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip"
)
DEFAULT_CACHE_ZIP = Path("/tmp/evalloop_beir_cache/nfcorpus.zip")

# Pre-committed index byte budgets (chosen upfront, independent of measured candidate sizes).
DEFAULT_TIGHT_CAP_BYTES = 3_000_000
DEFAULT_LOOSE_CAP_BYTES = 10_000_000
DEFAULT_LATENCY_SLA_MS = 30.0


class McpClient:
    def __init__(self, binary: str, run_dir: Path) -> None:
        self.proc = subprocess.Popen(
            [binary, "mcp", "--run-dir", str(run_dir)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._id = 1
        self.send(
            "initialize", {"clientInfo": {"name": "rag-case-study", "version": "0.9.1"}}
        )

    def send(
        self, method: str, params: dict[str, Any] | None = None
    ) -> dict[str, Any]:
        assert self.proc.stdin is not None and self.proc.stdout is not None
        rid = self._id
        self._id += 1
        msg: dict[str, Any] = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            err = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"MCP closed unexpectedly: {err}")
        return json.loads(line)

    def call(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.send("tools/call", {"name": name, "arguments": arguments})
        res = resp["result"]
        if res.get("isError", False):
            raise RuntimeError(f"{name} failed: {res['content'][0]['text']}")
        return res.get("structuredContent") or json.loads(res["content"][0]["text"])

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        self.proc.wait(timeout=10)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_nfcorpus(zip_path: Path) -> Path:
    if not zip_path.exists():
        zip_path.parent.mkdir(parents=True, exist_ok=True)
        print(f"Downloading BEIR NFCorpus from {NFCORPUS_URL} -> {zip_path}")
        urllib.request.urlretrieve(NFCORPUS_URL, zip_path)
    return zip_path


def load_corpus_and_queries(
    zip_path: Path,
) -> tuple[list[str], list[str], list[str], dict[str, str]]:
    """Load corpus documents and query texts only (no holdout qrels touched here)."""
    doc_ids: list[str] = []
    titles: list[str] = []
    fulltexts: list[str] = []
    queries: dict[str, str] = {}
    with zipfile.ZipFile(zip_path, "r") as zf:
        with zf.open("nfcorpus/corpus.jsonl") as f:
            for raw in f:
                obj = json.loads(raw.decode("utf-8"))
                doc_ids.append(obj["_id"])
                title = (obj.get("title") or "").strip()
                text = (obj.get("text") or "").strip()
                titles.append(title)
                fulltexts.append(f"{title} {text}".strip())
        with zf.open("nfcorpus/queries.jsonl") as f:
            for raw in f:
                obj = json.loads(raw.decode("utf-8"))
                queries[obj["_id"]] = (obj.get("text") or "").strip()
    return doc_ids, titles, fulltexts, queries


def load_qrels_split(zip_path: Path, split_name: str) -> dict[str, set[str]]:
    """Lazily read one official qrels split (`train`, `dev`, or `test`)."""
    qrels: dict[str, set[str]] = {}
    member = f"nfcorpus/qrels/{split_name}.tsv"
    with zipfile.ZipFile(zip_path, "r") as zf:
        with zf.open(member) as f:
            header = f.readline().decode("utf-8").strip().split("\t")
            assert header[:3] == ["query-id", "corpus-id", "score"], header
            for raw in f:
                parts = raw.decode("utf-8").strip().split("\t")
                if len(parts) >= 3 and int(parts[2]) > 0:
                    qrels.setdefault(parts[0], set()).add(parts[1])
    return qrels


def csr_bytes(mat: sparse.csr_matrix) -> int:
    """Exact float32 CSR data + indices + indptr byte footprint (excludes vocab dict & RSS)."""
    return int(mat.data.nbytes + mat.indices.nbytes + mat.indptr.nbytes)


def build_bm25_csr(
    texts: list[str], k1: float = 1.5, b: float = 0.75, min_df: int = 2
) -> tuple[CountVectorizer, sparse.csr_matrix]:
    vec = CountVectorizer(min_df=min_df, stop_words="english", dtype=np.float32)
    tf = vec.fit_transform(texts).tocsr().astype(np.float32)
    n_docs = tf.shape[0]
    df = np.bincount(tf.indices, minlength=tf.shape[1]).astype(np.float32)
    idf = np.log((n_docs - df + 0.5) / (df + 0.5) + 1.0).astype(np.float32)
    dl = np.asarray(tf.sum(axis=1)).ravel().astype(np.float32)
    avgdl = float(dl.mean()) if dl.size else 1.0
    norm = k1 * (1.0 - b + b * dl / max(avgdl, 1e-6))

    tf_csr = tf.tocsr(copy=True)
    row_lengths = np.diff(tf_csr.indptr)
    row_norms = np.repeat(norm, row_lengths)
    data = tf_csr.data
    tf_csr.data = ((data * (k1 + 1.0)) / (data + row_norms)) * idf[tf_csr.indices]
    tf_csr.data = tf_csr.data.astype(np.float32)
    return vec, tf_csr


def time_sparse_matmul_window(
    q_mat: sparse.csr_matrix,
    doc_mat_t: sparse.csr_matrix,
    warmup: int = 2,
    n_windows: int = 8,
) -> list[float]:
    """Measure one independent timing window of batch sparse matrix scoring (`q_mat @ doc_mat.T`)."""
    for _ in range(warmup):
        _ = q_mat @ doc_mat_t
    timings_ms: list[float] = []
    for _ in range(n_windows):
        t0 = time.perf_counter()
        _ = q_mat @ doc_mat_t
        timings_ms.append((time.perf_counter() - t0) * 1000.0)
    return timings_ms


def measure_independent_aba_timings(
    base_q: sparse.csr_matrix,
    base_doc_t: sparse.csr_matrix,
    cand_q: sparse.csr_matrix,
    cand_doc_t: sparse.csr_matrix,
    warmup: int = 2,
    n_windows: int = 8,
) -> tuple[list[float], list[float], list[float]]:
    """Run genuinely separate wall-clock A1 -> B -> A2 windows so drift between A1 and A2 is observable."""
    a1 = time_sparse_matmul_window(base_q, base_doc_t, warmup=warmup, n_windows=n_windows)
    b = time_sparse_matmul_window(cand_q, cand_doc_t, warmup=warmup, n_windows=n_windows)
    a2 = time_sparse_matmul_window(base_q, base_doc_t, warmup=warmup, n_windows=n_windows)
    return a1, b, a2


def score_hits_for_split(
    doc_ids: list[str],
    q_ids: list[str],
    q_texts: list[str],
    qrels: dict[str, set[str]],
    vec: Any,
    doc_mat: sparse.csr_matrix,
    top_k: int = 5,
) -> tuple[dict[str, Any], sparse.csr_matrix, sparse.csr_matrix]:
    """Compute exact deterministic Hit@5 & Recall@5 on one split, returning pre-transformed matrices."""
    q_mat = vec.transform(q_texts).tocsr().astype(np.float32)
    doc_mat_t = doc_mat.T.tocsr()
    scores_all = q_mat @ doc_mat_t
    hit_map: dict[str, bool] = {}
    recalls: list[float] = []
    for i, qid in enumerate(q_ids):
        row = scores_all.getrow(i)
        if row.nnz == 0:
            top_docs: set[str] = set()
        else:
            k = min(top_k, row.nnz)
            # Deterministic tie-breaking by document index for exact reproducibility.
            if row.nnz > k:
                order = np.lexsort((row.indices, -row.data))[:k]
            else:
                order = np.arange(row.nnz)
            top_docs = {doc_ids[int(row.indices[j])] for j in order}
        rel = qrels[qid]
        hit = len(top_docs & rel) > 0
        hit_map[qid] = hit
        recalls.append(len(top_docs & rel) / max(len(rel), 1))
    n_hits = sum(1 for v in hit_map.values() if v)
    info = {
        "n_queries": len(q_ids),
        "n_hits": n_hits,
        "hit_at_5": n_hits / max(len(q_ids), 1),
        "recall_at_5": float(np.mean(recalls)) if recalls else 0.0,
        "hits": hit_map,
    }
    return info, q_mat, doc_mat_t


def paired_counts(
    base_hits: dict[str, bool], cand_hits: dict[str, bool], q_ids: list[str]
) -> dict[str, int]:
    n11 = n10 = n01 = n00 = 0
    for qid in q_ids:
        b = base_hits[qid]
        c = cand_hits[qid]
        if b and c:
            n11 += 1
        elif b and not c:
            n10 += 1
        elif not b and c:
            n01 += 1
        else:
            n00 += 1
    return {
        "both_pass": n11,
        "base_only_pass": n10,
        "cand_only_pass": n01,
        "both_fail": n00,
    }


def make_config(
    session_id: str,
    index_cap_bytes: int,
    manifest_sha: str,
    latency_sla_ms: float = DEFAULT_LATENCY_SLA_MS,
) -> dict[str, Any]:
    return {
        "session_id": session_id,
        "title": f"BEIR NFCorpus RAG Retrieval Study (cap={index_cap_bytes} B)",
        "description": (
            "Maximize per-query Hit@5 (PairedBinary, Exact McNemar) under "
            f"batch_sparse_score_ms <= {latency_sla_ms:.1f} ms (ContinuousAba Median, "
            f"independent A1/B/A2) and doc_csr_bytes <= {index_cap_bytes} B "
            "(DeterministicScalar Max, float32 CSR data+indices+indptr)"
        ),
        "direction": "HigherIsBetter",
        "max_evals": 16,
        "max_fix_attempts": 0,
        "aba": {
            "direction": "HigherIsBetter",
            "max_drift_ratio": 0.35,
            "noise_multiplier": 2.0,
            "min_abs_gain": 0.0,
            "min_rel_gain": 0.01,
            "max_regression_ratio": 0.02,
            "alpha": 0.05,
            "require_significance": True,
            "bootstrap_resamples": 400,
            "seed": "202707",
        },
        "gate": {
            "tracks": [
                {"name": "lexical", "max_proposals": 4, "max_consecutive_failures": 2},
                {"name": "cleanup", "max_proposals": 4, "max_consecutive_failures": 2},
                {"name": "compact", "max_proposals": 4, "max_consecutive_failures": 2},
            ],
            "global_proposal_budget": 12,
            "top_bottlenecks": ["hit_at_5", "doc_csr_bytes"],
            "allowed_files": ["retriever.py", "config/rag.json"],
            "param_schemas": [
                {"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}
            ],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": [
            {"case_id": "hit_at_5", "weight": 0.6, "role": "Primary", "max_regression_ratio": 0.02},
            {"case_id": "batch_sparse_score_ms", "weight": 0.2, "role": "Guard", "max_regression_ratio": 0.15},
            {"case_id": "doc_csr_bytes", "weight": 0.2, "role": "Guard", "max_regression_ratio": 0.0},
        ],
        "scoring_mode": "GeometricMean",
        "holdout": {
            "enabled": True,
            "manifest_sha256": manifest_sha,
            "min_cases": 1,
            "max_case_regression_ratio": 0.02,
            "max_aggregate_regression_ratio": 0.02,
            "max_tail_regression_ratio": 0.20,
            "scoring_mode": "GeometricMean",
            "max_retests": 1,
        },
        "enforce_environment_match": False,
        "metrics": [
            {
                "metric_id": "hit_at_5",
                "unit": "ratio",
                "direction": "HigherIsBetter",
                "role": "Objective",
                "min_abs_gain": 0.01,
                "min_rel_gain": 0.0,
                "modality": "PairedBinary",
                "sample_unit": "per_query",
            },
            {
                "metric_id": "batch_sparse_score_ms",
                "unit": "ms",
                "direction": "LowerIsBetter",
                "role": ["HardConstraint", {"limit": float(latency_sla_ms)}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "constraint_stat": "Median",
                "modality": "ContinuousAba",
                "sample_unit": "batch_sparse_matmul_pass",
            },
            {
                "metric_id": "doc_csr_bytes",
                "unit": "bytes",
                "direction": "LowerIsBetter",
                "role": ["HardConstraint", {"limit": float(index_cap_bytes)}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "constraint_stat": "Max",
                "modality": "DeterministicScalar",
                "sample_unit": "doc_csr_snapshot",
            },
        ],
        "allow_pareto_tradeoff": False,
        "comparison_mode": "ChainedBest",
        "require_baseline_snapshot_id": True,
    }


def run_session(
    binary: str,
    run_dir: Path,
    cfg: dict[str, Any],
    base_dev_info: dict[str, Any],
    base_dev_q: sparse.csr_matrix,
    base_dev_doc_t: sparse.csr_matrix,
    base_bytes: int,
    candidates: list[dict[str, Any]],
    dev_qids: list[str],
    manifest_sha: str,
    lazy_holdout_eval: Callable[[dict[str, Any], dict[str, Any] | None], dict[str, Any]],
    holdout_case_id: str,
) -> dict[str, Any]:
    """Run one EvalLoop session; holdout labels are opened ONLY inside `lazy_holdout_eval` after PendingHoldout."""
    if run_dir.exists():
        shutil.rmtree(run_dir)
    cal_timings = time_sparse_matmul_window(base_dev_q, base_dev_doc_t)
    mc = McpClient(binary, run_dir)
    try:
        mc.call("evalloop_init_session", {"config": cfg})
        cal = mc.call(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "v0-tfidf-title",
                "case_samples": {
                    "hit_at_5": [base_dev_info["hit_at_5"]] * 6,
                    "batch_sparse_score_ms": cal_timings,
                    "doc_csr_bytes": [float(base_bytes)],
                },
                "bottlenecks": ["hit_at_5", "doc_csr_bytes"],
            },
        )
        rounds: list[dict[str, Any]] = []
        # Each accepted winner becomes the reference snapshot for subsequent rounds (ChainedBest).
        reference: dict[str, Any] | None = None
        ref_snapshot_id = "v0-tfidf-title"
        for c in candidates:
            hyp = {
                "hypothesis_id": c["id"],
                "track": c["track"],
                "title": c["title"],
                "mechanism": c["mechanism"],
                "target_metric": "hit_at_5",
                "params": {"variant": ["Text", c["id"]]},
                "target_files": ["retriever.py"],
                "patch_content": c["id"],
                "falsification": {
                    "expected_direction": "HigherIsBetter",
                    "min_expected_rel_gain": 0.02,
                    "falsify_if": "no significant Hit@5 gain or doc_csr_bytes exceeds cap",
                    "guard_invariants": [
                        "batch_sparse_score_ms <= 30 ms",
                        "doc_csr_bytes <= cap",
                    ],
                },
            }
            prop = mc.call("evalloop_propose_hypothesis", {"hypothesis": hyp})
            assert "Admitted" in json.dumps(prop), prop
            dev_cnt = paired_counts(base_dev_info["hits"], c["dev_info"]["hits"], dev_qids)
            dev_a1, dev_b, dev_a2 = measure_independent_aba_timings(
                base_dev_q, base_dev_doc_t, c["dev_q"], c["dev_doc_t"]
            )
            dev_res = mc.call(
                "evalloop_evaluate_multi_objective",
                {
                    "job_id": f"{c['id']}-dev",
                    "baseline_snapshot_id": ref_snapshot_id,
                    "accuracy_status": "Passed",
                    "measurements": [
                        {
                            "metric_id": "batch_sparse_score_ms",
                            "a1": dev_a1,
                            "b": dev_b,
                            "a2": dev_a2,
                        },
                        {
                            "metric_id": "doc_csr_bytes",
                            "a1": [float(base_bytes)],
                            "b": [float(c["bytes"])],
                            "a2": [float(base_bytes)],
                        },
                    ],
                    "paired_binary_measurements": [
                        {"metric_id": "hit_at_5", "counts": dev_cnt}
                    ],
                },
            )
            mo_v = dev_res["decision"]["multi_objective_detail"]["verdict"]
            mo_v_head = mo_v[0] if isinstance(mo_v, list) else mo_v
            final_d = dev_res["final_decision"]
            final_d_head = final_d[0] if isinstance(final_d, list) else final_d
            entry: dict[str, Any] = {
                "id": c["id"],
                "reference_id": reference["id"] if reference else "v0-tfidf-title",
                "reference_snapshot_id": ref_snapshot_id,
                "title": c["title"],
                "doc_csr_bytes": c["bytes"],
                "dev_hit_at_5": round(c["dev_info"]["hit_at_5"], 6),
                "dev_recall_at_5": round(c["dev_info"]["recall_at_5"], 6),
                "dev_aba_ms_medians": {
                    "a1": round(float(np.median(dev_a1)), 4),
                    "b": round(float(np.median(dev_b)), 4),
                    "a2": round(float(np.median(dev_a2)), 4),
                },
                "dev_counts": dev_cnt,
                "dev_mo_verdict": mo_v_head,
                "dev_mo_verdict_full": mo_v,
                "dev_final_decision": final_d_head,
                "holdout_opened": False,
                "holdout": None,
            }
            if final_d_head == "PendingHoldout":
                # Strict blind gating: holdout labels are opened ONLY AFTER PendingHoldout.
                ho_data = lazy_holdout_eval(c, reference)
                entry["holdout_opened"] = True
                ho_res = mc.call(
                    "evalloop_evaluate_multi_objective_holdout",
                    {
                        "job_id": f"{c['id']}-ho",
                        "baseline_snapshot_id": ref_snapshot_id,
                        "manifest_sha256": manifest_sha,
                        "cases": [
                            {
                                "case_id": holdout_case_id,
                                "weight": 1.0,
                                "accuracy_status": "Passed",
                                "measurements": [
                                    {
                                        "metric_id": "batch_sparse_score_ms",
                                        "a1": ho_data["a1_ms"],
                                        "b": ho_data["b_ms"],
                                        "a2": ho_data["a2_ms"],
                                    },
                                    {
                                        "metric_id": "doc_csr_bytes",
                                        "a1": [float(base_bytes)],
                                        "b": [float(c["bytes"])],
                                        "a2": [float(base_bytes)],
                                    },
                                ],
                                "paired_binary_measurements": [
                                    {"metric_id": "hit_at_5", "counts": ho_data["counts"]}
                                ],
                            }
                        ],
                    },
                )
                assert holdout_case_id not in json.dumps(ho_res), (
                    "Holdout leaked private case_id!",
                    ho_res,
                )
                ho_obj = ho_res.get("holdout", ho_res)
                ho_fd = ho_obj.get("final_decision", ho_res.get("final_decision"))
                entry["holdout_queries"] = ho_data["n_queries"]
                entry["holdout_baseline_hit_at_5"] = round(ho_data["base_hit_at_5"], 6)
                entry["holdout_candidate_hit_at_5"] = round(ho_data["cand_hit_at_5"], 6)
                entry["holdout_candidate_recall_at_5"] = round(ho_data["cand_recall_at_5"], 6)
                entry["holdout_counts"] = ho_data["counts"]
                entry["holdout_aba_ms_medians"] = {
                    "a1": round(float(np.median(ho_data["a1_ms"])), 4),
                    "b": round(float(np.median(ho_data["b_ms"])), 4),
                    "a2": round(float(np.median(ho_data["a2_ms"])), 4),
                }
                entry["holdout"] = {
                    "verdict": ho_obj["verdict"],
                    "category": ho_obj["category"],
                    "final_decision": ho_fd[0] if isinstance(ho_fd, list) else ho_fd,
                    "summary": ho_obj["summary"],
                }
                latest_status = ho_res.get("status", {})
            else:
                latest_status = dev_res.get("status", {})
            rounds.append(entry)
            final = entry["holdout"]["final_decision"] if entry["holdout"] else final_d_head
            if final == "Promote":
                reference = c
                ref_snapshot_id = latest_status.get("best_snapshot_id", ref_snapshot_id)
                base_dev_info = c["dev_info"]
                base_dev_q = c["dev_q"]
                base_dev_doc_t = c["dev_doc_t"]
                base_bytes = c["bytes"]
            elif final != "Revert":
                # Pending confirmation / PendingHoldout (Retest) must settle before new proposals.
                break

        wal_text = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
        rec = mc.call("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
        rec_val = rec.get("recovery_outcome", rec.get("outcome", rec.get("recovery", rec)))
        assert rec_val == "Clean", rec
        st_wrap = mc.call("evalloop_get_status", {})
        status = st_wrap["status"]
        report_md = mc.call("evalloop_generate_report", {"format": "markdown"})["content"]
        return {
            "calibrate_baseline_feasible": cal.get("status", {}).get(
                "baseline_feasible", status.get("baseline_feasible")
            ),
            "pinned_metric_modalities": status.get("pinned_metric_modalities"),
            "rounds": rounds,
            "recovery": rec_val,
            "phase": status.get("phase"),
            "promotions_count": status["promotions_count"],
            "reversions_count": status["reversions_count"],
            "best_snapshot_id": status["best_snapshot_id"],
            "wal_entries": status["wal_entries"],
            "wal_integrity_ok": st_wrap.get("diagnostics", {}).get("wal_integrity_ok"),
            "report_md": report_md,
            "wal_jsonl": wal_text,
        }
    finally:
        mc.close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True)
    parser.add_argument("--zip-path", type=Path, default=DEFAULT_CACHE_ZIP)
    parser.add_argument(
        "--out-dir", type=Path, default=Path("benchmarks/real_rag_case_study/artifacts")
    )
    parser.add_argument("--tight-cap-bytes", type=int, default=DEFAULT_TIGHT_CAP_BYTES)
    parser.add_argument("--loose-cap-bytes", type=int, default=DEFAULT_LOOSE_CAP_BYTES)
    parser.add_argument("--write-md", action="store_true")
    args = parser.parse_args()

    zip_path = ensure_nfcorpus(args.zip_path)
    manifest_sha = sha256_file(zip_path)

    # Phase 1: Load corpus, query texts, and DEV split (`qrels/train.tsv`) ONLY.
    # Neither `qrels/test.tsv` nor `qrels/dev.tsv` is read until EvalLoop enters PendingHoldout.
    doc_ids, titles, fulltexts, queries = load_corpus_and_queries(zip_path)
    qrels_dev = load_qrels_split(zip_path, "train")
    dev_qids = sorted(qrels_dev.keys())
    dev_q_texts = [queries[q] for q in dev_qids]
    dev_texts_norm = {" ".join(queries[q].lower().split()) for q in dev_qids}

    # Build real retrieval indices (all float32 CSR for apples-to-apples doc_csr_bytes accounting).
    vec_v0 = TfidfVectorizer(dtype=np.float32)
    mat_v0 = vec_v0.fit_transform(titles).tocsr().astype(np.float32)

    vec_big = TfidfVectorizer(ngram_range=(1, 2), dtype=np.float32)
    mat_big = vec_big.fit_transform(fulltexts).tocsr().astype(np.float32)

    vec_stop = TfidfVectorizer(stop_words="english", dtype=np.float32)
    mat_stop = vec_stop.fit_transform(titles).tocsr().astype(np.float32)

    vec_bm25, mat_bm25 = build_bm25_csr(fulltexts, k1=1.5, b=0.75, min_df=2)

    variants = {
        "v0-tfidf-title": (vec_v0, mat_v0, csr_bytes(mat_v0)),
        "h-01-tfidf-fulltext-bigrams": (vec_big, mat_big, csr_bytes(mat_big)),
        "h-02-title-stopwords-noop": (vec_stop, mat_stop, csr_bytes(mat_stop)),
        "h-03-bm25-compact": (vec_bm25, mat_bm25, csr_bytes(mat_bm25)),
    }
    base_bytes = variants["v0-tfidf-title"][2]
    dev_scored: dict[str, tuple[dict[str, Any], sparse.csr_matrix, sparse.csr_matrix]] = {}
    for k, (vec, mat, nb) in variants.items():
        info, qm, dmt = score_hits_for_split(doc_ids, dev_qids, dev_q_texts, qrels_dev, vec, mat)
        dev_scored[k] = (info, qm, dmt)
        print(
            f"[dev-only] {k}: doc_csr_bytes={nb:,}, dev Hit@5={info['hit_at_5']:.4f} "
            f"(Recall@5={info['recall_at_5']:.4f})"
        )

    base_dev_info, base_dev_q, base_dev_doc_t = dev_scored["v0-tfidf-title"]

    all_candidates = [
        {
            "id": "h-01-tfidf-fulltext-bigrams",
            "track": "lexical",
            "title": "TF-IDF title+text (1,2)-grams",
            "mechanism": "fulltext bigrams",
            "bytes": variants["h-01-tfidf-fulltext-bigrams"][2],
            "vec": vec_big,
            "mat": mat_big,
            "dev_info": dev_scored["h-01-tfidf-fulltext-bigrams"][0],
            "dev_q": dev_scored["h-01-tfidf-fulltext-bigrams"][1],
            "dev_doc_t": dev_scored["h-01-tfidf-fulltext-bigrams"][2],
        },
        {
            "id": "h-02-title-stopwords-noop",
            "track": "cleanup",
            "title": "Title-only English stopwords",
            "mechanism": "stopword filter",
            "bytes": variants["h-02-title-stopwords-noop"][2],
            "vec": vec_stop,
            "mat": mat_stop,
            "dev_info": dev_scored["h-02-title-stopwords-noop"][0],
            "dev_q": dev_scored["h-02-title-stopwords-noop"][1],
            "dev_doc_t": dev_scored["h-02-title-stopwords-noop"][2],
        },
        {
            "id": "h-03-bm25-compact",
            "track": "compact",
            "title": "Compact Okapi BM25 (k1=1.5, b=0.75, min_df=2)",
            "mechanism": "bm25 compact csr",
            "bytes": variants["h-03-bm25-compact"][2],
            "vec": vec_bm25,
            "mat": mat_bm25,
            "dev_info": dev_scored["h-03-bm25-compact"][0],
            "dev_q": dev_scored["h-03-bm25-compact"][1],
            "dev_doc_t": dev_scored["h-03-bm25-compact"][2],
        },
    ]

    # Lazy holdout evaluator factory: opens the named split ONLY when called after PendingHoldout.
    def make_lazy_holdout(split_name: str, exclude_texts_norm: set[str] | None = None):
        state: dict[str, Any] = {}

        def evaluate_after_pending(
            cand: dict[str, Any], reference: dict[str, Any] | None
        ) -> dict[str, Any]:
            if "qids" not in state:
                qrels = load_qrels_split(zip_path, split_name)
                raw_qids = sorted(qrels.keys())
                if exclude_texts_norm is not None:
                    qids = [
                        q
                        for q in raw_qids
                        if " ".join(queries[q].lower().split()) not in exclude_texts_norm
                    ]
                else:
                    qids = raw_qids
                q_texts = [queries[q] for q in qids]
                b_info, b_q, b_doc_t = score_hits_for_split(
                    doc_ids, qids, q_texts, qrels, vec_v0, mat_v0
                )
                state.update(
                    raw_count=len(raw_qids),
                    qrels=qrels,
                    qids=qids,
                    q_texts=q_texts,
                    b_info=b_info,
                    b_q=b_q,
                    b_doc_t=b_doc_t,
                )
            if reference is None:
                ref_info, ref_q, ref_doc_t = state["b_info"], state["b_q"], state["b_doc_t"]
            else:
                ref_info, ref_q, ref_doc_t = score_hits_for_split(
                    doc_ids,
                    state["qids"],
                    state["q_texts"],
                    state["qrels"],
                    reference["vec"],
                    reference["mat"],
                )
            c_info, c_q, c_doc_t = score_hits_for_split(
                doc_ids, state["qids"], state["q_texts"], state["qrels"], cand["vec"], cand["mat"]
            )
            a1_ms, b_ms, a2_ms = measure_independent_aba_timings(
                ref_q, ref_doc_t, c_q, c_doc_t
            )
            cnt = paired_counts(ref_info["hits"], c_info["hits"], state["qids"])
            return {
                "raw_queries": state["raw_count"],
                "n_queries": len(state["qids"]),
                "base_hit_at_5": ref_info["hit_at_5"],
                "cand_hit_at_5": c_info["hit_at_5"],
                "cand_recall_at_5": c_info["recall_at_5"],
                "counts": cnt,
                "a1_ms": a1_ms,
                "b_ms": b_ms,
                "a2_ms": a2_ms,
            }

        return evaluate_after_pending, state

    with tempfile.TemporaryDirectory(prefix="evalloop_rag_study_") as tmp_dir:
        tmp_root = Path(tmp_dir)
        tight_cap = args.tight_cap_bytes
        loose_cap = args.loose_cap_bytes
        tight_cfg = make_config("beir-nfcorpus-tight", tight_cap, manifest_sha)
        loose_cfg = make_config("beir-nfcorpus-loose", loose_cap, manifest_sha)

        # Pre-registered specification committed before opening `qrels/dev.tsv`:
        prereg_spec = {
            "protocol": "preregistered_single_pass_additional_split",
            "baseline_id": "v0-tfidf-title",
            "candidate_id": "h-03-bm25-compact",
            "holdout_split": "nfcorpus/qrels/dev.tsv",
            "dedup_rule": "exclude normalized query texts overlapping train.tsv or test.tsv",
            "doc_csr_bytes_cap": tight_cap,
            "batch_sparse_score_ms_cap": DEFAULT_LATENCY_SLA_MS,
            "max_holdout_case_regression_ratio": 0.02,
            "max_holdout_retests": 1,
            "single_pass_no_retuning": True,
        }
        prereg_sha = hashlib.sha256(
            json.dumps(prereg_spec, sort_keys=True, separators=(",", ":")).encode("utf-8")
        ).hexdigest()
        prereg_cfg = make_config("beir-nfcorpus-prereg-dev", tight_cap, prereg_sha)

        lazy_test_tight, test_state_tight = make_lazy_holdout("test")
        lazy_test_loose, test_state_loose = make_lazy_holdout("test")

        tight_res = run_session(
            args.binary,
            tmp_root / "tight",
            tight_cfg,
            base_dev_info,
            base_dev_q,
            base_dev_doc_t,
            base_bytes,
            all_candidates,
            dev_qids,
            manifest_sha,
            lazy_test_tight,
            "nfcorpus_test_split",
        )
        loose_res = run_session(
            args.binary,
            tmp_root / "loose",
            loose_cfg,
            base_dev_info,
            base_dev_q,
            base_dev_doc_t,
            base_bytes,
            [all_candidates[0]],
            dev_qids,
            manifest_sha,
            lazy_test_loose,
            "nfcorpus_test_split",
        )

        # Strict lazy holdout discipline: NEVER open `qrels/test.tsv` solely to build reports or
        # deduplication filters when neither tight nor loose session entered PendingHoldout.
        test_state_used = (
            test_state_tight
            if "qids" in test_state_tight
            else (test_state_loose if "qids" in test_state_loose else None)
        )
        prereg_dev_state: dict[str, Any] = {}
        if test_state_used is not None:
            test_qids_seen = test_state_used["qids"]
            seen_texts_norm = dev_texts_norm | {
                " ".join(queries[q].lower().split()) for q in test_qids_seen
            }
            lazy_prereg_dev, prereg_dev_state = make_lazy_holdout(
                "dev", exclude_texts_norm=seen_texts_norm
            )
            prereg_res: dict[str, Any] | None = run_session(
                args.binary,
                tmp_root / "prereg_dev",
                prereg_cfg,
                base_dev_info,
                base_dev_q,
                base_dev_doc_t,
                base_bytes,
                [all_candidates[2]],  # Pre-registered: compact BM25 only
                dev_qids,
                prereg_sha,
                lazy_prereg_dev,
                "nfcorpus_prereg_dev_split",
            )
            prereg_skipped_reason: str | None = None
        else:
            prereg_res = None
            prereg_skipped_reason = (
                "Skipped without opening qrels/test.tsv or qrels/dev.tsv because neither tight nor "
                "loose budget sessions admitted any candidate to PendingHoldout."
            )

        # Post-hoc sensitivity audit on test.tsv text overlap (computed only if test.tsv was opened).
        test_qids: list[str] | None = None
        id_overlap: int | None = None
        overlap_qids: set[str] | None = None
        test_qids_dedup: list[str] | None = None
        text_overlap_sensitivity: dict[str, Any] | None = None
        exploratory_bm25_vs_big: dict[str, Any] | None = None
        direct_bm25_vs_big_cnt: dict[str, int] | None = None
        direct_bm25_vs_big_p: float | None = None
        csr_size_ratio = (
            variants["h-01-tfidf-fulltext-bigrams"][2] / variants["h-03-bm25-compact"][2]
        )
        sens_bm25_cnt: dict[str, int] | None = None
        sens_bm25_p: float | None = None
        if test_state_used is not None:
            test_qrels = test_state_used["qrels"]
            test_qids = test_state_used["qids"]
            id_overlap = len(set(dev_qids) & set(test_qids))
            assert id_overlap == 0, f"Unexpected dev/test query-id overlap: {id_overlap}"
            overlap_qids = {
                q for q in test_qids if " ".join(queries[q].lower().split()) in dev_texts_norm
            }
            test_qids_dedup = [q for q in test_qids if q not in overlap_qids]
            bm25_test_info, _, _ = score_hits_for_split(
                doc_ids, test_qids, [queries[q] for q in test_qids], test_qrels, vec_bm25, mat_bm25
            )
            big_test_info, _, _ = score_hits_for_split(
                doc_ids, test_qids, [queries[q] for q in test_qids], test_qrels, vec_big, mat_big
            )
            direct_bm25_vs_big_cnt = paired_counts(
                bm25_test_info["hits"], big_test_info["hits"], test_qids
            )
            direct_bm25_vs_big_p = float(
                stats.binomtest(
                    direct_bm25_vs_big_cnt["cand_only_pass"],
                    direct_bm25_vs_big_cnt["cand_only_pass"]
                    + direct_bm25_vs_big_cnt["base_only_pass"],
                    0.5,
                ).pvalue
            )
            sens_bm25_cnt = paired_counts(
                test_state_used["b_info"]["hits"], bm25_test_info["hits"], test_qids_dedup
            )
            sens_bm25_p = float(
                stats.binomtest(
                    sens_bm25_cnt["cand_only_pass"],
                    sens_bm25_cnt["cand_only_pass"] + sens_bm25_cnt["base_only_pass"],
                    0.5,
                ).pvalue
            )
            text_overlap_sensitivity = {
                "dedup_test_queries": len(test_qids_dedup),
                "bm25_compact_counts": sens_bm25_cnt,
                "bm25_compact_exact_mcnemar_p": sens_bm25_p,
            }
            exploratory_bm25_vs_big = {
                "counts": direct_bm25_vs_big_cnt,
                "exact_mcnemar_p": direct_bm25_vs_big_p,
                "csr_size_ratio": round(csr_size_ratio, 4),
            }

        # Persist sanitized artifacts (zero dataset text or zip files).
        out_dir: Path = args.out_dir
        if out_dir.exists():
            shutil.rmtree(out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)

        (out_dir / "config_tight.json").write_text(
            json.dumps(tight_cfg, indent=2) + "\n", encoding="utf-8"
        )
        (out_dir / "preregistered_dev_spec.json").write_text(
            json.dumps({"spec": prereg_spec, "manifest_sha256": prereg_sha}, indent=2) + "\n",
            encoding="utf-8",
        )
        (out_dir / "tight_session.wal.jsonl").write_text(tight_res["wal_jsonl"], encoding="utf-8")
        (out_dir / "loose_session.wal.jsonl").write_text(loose_res["wal_jsonl"], encoding="utf-8")
        if prereg_res is not None:
            (out_dir / "prereg_dev_session.wal.jsonl").write_text(
                prereg_res["wal_jsonl"], encoding="utf-8"
            )
        (out_dir / "tight_report.md").write_text(tight_res["report_md"], encoding="utf-8")

        summary: dict[str, Any] = {
            "version": "0.9.1",
            "dataset": "BEIR NFCorpus",
            "source_url": NFCORPUS_URL,
            "archive_size_bytes": zip_path.stat().st_size,
            "manifest_sha256": manifest_sha,
            "corpus_docs": len(doc_ids),
            "dev_queries": len(dev_qids),
            "test_queries": len(test_qids) if test_qids is not None else None,
            "prereg_dev_raw_queries": prereg_dev_state.get("raw_count"),
            "prereg_dev_filtered_queries": (
                len(prereg_dev_state["qids"]) if "qids" in prereg_dev_state else None
            ),
            "query_id_overlap": id_overlap,
            "query_text_overlap_count": len(overlap_qids) if overlap_qids is not None else None,
            "baseline": {
                "id": "v0-tfidf-title",
                "doc_csr_bytes": base_bytes,
                "dev_hit_at_5": round(base_dev_info["hit_at_5"], 6),
                "dev_recall_at_5": round(base_dev_info["recall_at_5"], 6),
                "test_hit_at_5": (
                    round(test_state_used["b_info"]["hit_at_5"], 6)
                    if test_state_used is not None
                    else None
                ),
                "prereg_dev_hit_at_5": (
                    round(prereg_dev_state["b_info"]["hit_at_5"], 6)
                    if "b_info" in prereg_dev_state
                    else None
                ),
            },
            "tight_cap_bytes": tight_cap,
            "loose_cap_bytes": loose_cap,
            "tight_session": {
                k: v for k, v in tight_res.items() if k not in ("wal_jsonl", "report_md")
            },
            "loose_session": {
                k: v for k, v in loose_res.items() if k not in ("wal_jsonl", "report_md")
            },
            "prereg_dev_session": (
                {k: v for k, v in prereg_res.items() if k not in ("wal_jsonl", "report_md")}
                if prereg_res is not None
                else None
            ),
            "prereg_dev_skipped_reason": prereg_skipped_reason,
            "text_overlap_sensitivity": text_overlap_sensitivity,
            "exploratory_bm25_vs_bigrams_test": exploratory_bm25_vs_big,
        }
        (out_dir / "summary.json").write_text(
            json.dumps(summary, indent=2) + "\n", encoding="utf-8"
        )

        if args.write_md:
            case_md = out_dir.parent / "CASE_STUDY.md"

            def fmt_overview_row(label: str, r: dict[str, Any], split_name: str, promos: int) -> str:
                ho = r.get("holdout")
                if ho and r.get("holdout_counts"):
                    hc = r["holdout_counts"]
                    split_col = f"`qrels/{split_name}.tsv` ({r['holdout_queries']} q)"
                    hit_col = (
                        f"{r['holdout_baseline_hit_at_5']*100:.2f}% → "
                        f"{r['holdout_candidate_hit_at_5']*100:.2f}%"
                    )
                    fr_col = f"+{hc['cand_only_pass']}/−{hc['base_only_pass']}"
                    if ho["final_decision"] == "Promote":
                        out_col = f"**Promote** (`{ho['category']}`)"
                    elif ho["final_decision"] == "Revert":
                        out_col = f"**Revert** (`{ho['category']}`)"
                    else:
                        out_col = (
                            f"**{ho['verdict']} / PendingHoldout** "
                            f"(`{ho['category']}`, {promos} promotions)"
                        )
                else:
                    split_col = "*(never opened)*"
                    hit_col = "—"
                    fr_col = "—"
                    out_col = f"**{r['dev_final_decision']}** (`{r['dev_mo_verdict']}`)"
                return (
                    f"| {label} | `{r['reference_id']}` → `{r['id']}` | {r['doc_csr_bytes']:,} | "
                    f"{split_col} | {hit_col} | {fr_col} | {out_col} |"
                )

            overview_rows = [
                fmt_overview_row(
                    f"Tight budget (`<= {tight_cap:,} B`)",
                    r,
                    "test",
                    tight_res["promotions_count"],
                )
                for r in tight_res["rounds"]
            ]
            lr = loose_res["rounds"][0]
            overview_rows.append(
                fmt_overview_row(
                    f"Loose budget (`<= {loose_cap:,} B`)",
                    lr,
                    "test",
                    loose_res["promotions_count"],
                )
            )
            if prereg_res is not None:
                overview_rows.append(
                    fmt_overview_row(
                        f"Pre-registered single-pass (`<= {tight_cap:,} B`)",
                        prereg_res["rounds"][0],
                        "dev",
                        prereg_res["promotions_count"],
                    )
                )
            else:
                overview_rows.append(
                    f"| Pre-registered single-pass (`<= {tight_cap:,} B`) | `h-03-bm25-compact` | "
                    f"{variants['h-03-bm25-compact'][2]:,} | *(skipped — never opened)* | — | — | "
                    "**Skipped** (no `test.tsv` holdout triggered) |"
                )

            t_rows = []
            for r in tight_res["rounds"]:
                dc = r["dev_counts"]
                ab = r["dev_aba_ms_medians"]
                ho_str = (
                    f"{r['holdout']['verdict']} (`{r['holdout']['category']}`)"
                    if r["holdout"]
                    else "Not opened (dev rejected)"
                )
                t_rows.append(
                    f"| `{r['reference_id']}` → `{r['id']}` | {r['doc_csr_bytes']:,} | {r['dev_hit_at_5']*100:.2f}% | "
                    f"+{dc['cand_only_pass']}/−{dc['base_only_pass']} | "
                    f"{ab['a1']:.2f} / {ab['b']:.2f} / {ab['a2']:.2f} | "
                    f"`{r['dev_mo_verdict']}` | {ho_str} | `{r['dev_final_decision']}` |"
                )

            ldc = lr["dev_counts"]
            if lr.get("holdout") and lr.get("holdout_counts"):
                lhc = lr["holdout_counts"]
                loose_detail = (
                    f"- `h-01-tfidf-fulltext-bigrams` (`{lr['doc_csr_bytes']:,}` B): "
                    f"Dev +{ldc['cand_only_pass']}/−{ldc['base_only_pass']} → "
                    f"Holdout `test.tsv` +{lhc['cand_only_pass']}/−{lhc['base_only_pass']} → "
                    f"**`{lr['holdout']['verdict']}` (`{lr['holdout']['category']}`)**, "
                    f"WAL recovery `{loose_res['recovery']}` ({loose_res['wal_entries']} entries)."
                )
            else:
                loose_detail = (
                    f"- `h-01-tfidf-fulltext-bigrams` (`{lr['doc_csr_bytes']:,}` B): "
                    f"Dev +{ldc['cand_only_pass']}/−{ldc['base_only_pass']} → "
                    f"**`{lr['dev_final_decision']}` (`{lr['dev_mo_verdict']}`)** "
                    f"(holdout `qrels/test.tsv` never opened), "
                    f"WAL recovery `{loose_res['recovery']}` ({loose_res['wal_entries']} entries)."
                )

            test_split_meta = (
                f"{len(test_qids):,} queries (opened lazily only after `PendingHoldout`)"
                if test_qids is not None
                else "Not opened (no candidate reached `PendingHoldout`)"
            )
            if "qids" in prereg_dev_state:
                raw_n = prereg_dev_state["raw_count"]
                filt_n = len(prereg_dev_state["qids"])
                prereg_split_meta = (
                    f"{filt_n:,} queries ({raw_n} raw minus {raw_n - filt_n} normalized text "
                    "overlaps with train/test; public split, not an external private benchmark)"
                )
            else:
                prereg_split_meta = "Not opened (skipped because no `test.tsv` holdout ran)"

            if prereg_res is not None:
                pr = prereg_res["rounds"][0]
                if pr.get("holdout") and pr.get("holdout_counts"):
                    phc = pr["holdout_counts"]
                    pab = pr["holdout_aba_ms_medians"]
                    prereg_section = f"""## Mode 2 — Pre-Registered Additional Split (`qrels/dev.tsv`, {pr['holdout_queries']} Filtered Queries)

Before opening `qrels/dev.tsv`, candidate `h-03-bm25-compact`, budget `{tight_cap:,}` B, SLA `{DEFAULT_LATENCY_SLA_MS:.1f}` ms, dedup rule, and single-pass acceptance were frozen under manifest digest `{prereg_sha[:16]}...`.

- **Holdout Hit@5**: {pr['holdout_baseline_hit_at_5']*100:.2f}% → {pr['holdout_candidate_hit_at_5']*100:.2f}% (+{phc['cand_only_pass']} fixes / −{phc['base_only_pass']} regressions across {pr['holdout_queries']} queries)
- **Holdout Independent A1 / B / A2 (`batch_sparse_score_ms`)**: {pab['a1']:.2f} / {pab['b']:.2f} / {pab['a2']:.2f} ms
- **EvalLoop Decision**: **`{pr['holdout']['verdict']}` (`{pr['holdout']['category']}`)** — `{prereg_res['promotions_count']}` promotion(s) (`WAL recovery: {prereg_res['recovery']}`, {prereg_res['wal_entries']} entries). When the 95% Newcombe-Wilson CI lower bound does not rule out a >2% relative regression, EvalLoop remains in `PendingHoldout` rather than promoting prematurely."""
                else:
                    prereg_section = f"""## Mode 2 — Pre-Registered Additional Split (`qrels/dev.tsv`)

- Candidate `h-03-bm25-compact` was decided on dev as **`{pr['dev_final_decision']}` (`{pr['dev_mo_verdict']}`)** under cap `{tight_cap:,}` B; `qrels/dev.tsv` was never opened (`WAL recovery: {prereg_res['recovery']}`, {prereg_res['wal_entries']} entries)."""
            else:
                prereg_section = f"""## Mode 2 — Pre-Registered Additional Split (`qrels/dev.tsv`)

- {prereg_skipped_reason}"""

            if (
                test_qids is not None
                and direct_bm25_vs_big_cnt is not None
                and direct_bm25_vs_big_p is not None
                and overlap_qids is not None
                and test_qids_dedup is not None
                and sens_bm25_cnt is not None
                and sens_bm25_p is not None
            ):
                posthoc_section = f"""## Exploratory Direct Comparison (`h-03-bm25-compact` → `h-01-tfidf-fulltext-bigrams`, `test.tsv`)

On the {len(test_qids)} `test.tsv` queries, `h-01-tfidf-fulltext-bigrams` hits **+{direct_bm25_vs_big_cnt['cand_only_pass']}** / **−{direct_bm25_vs_big_cnt['base_only_pass']}** (net +{direct_bm25_vs_big_cnt['cand_only_pass'] - direct_bm25_vs_big_cnt['base_only_pass']} queries) versus `h-03-bm25-compact` (two-sided Exact McNemar `p = {direct_bm25_vs_big_p:.4f}`), while requiring **{csr_size_ratio:.2f}×** more `doc_csr_bytes`. A loose cap admitting both candidates therefore does not prove the larger bigram index outperforms compact BM25.

## Query-Text Overlap Sensitivity Check (`test.tsv`)

Excluding {len(overlap_qids)} `test.tsv` queries with normalized text matching `train.tsv` leaves **{len(test_qids_dedup)}** queries:
- `h-03-bm25-compact` vs `v0-tfidf-title`: **+{sens_bm25_cnt['cand_only_pass']} fixes / −{sens_bm25_cnt['base_only_pass']} regressions**, Exact McNemar `p = {sens_bm25_p:.3e}`."""
            else:
                posthoc_section = """## Exploratory Direct Comparison & Text-Overlap Sensitivity (`test.tsv`)

Not executed because no candidate entered `PendingHoldout` and `qrels/test.tsv` was intentionally left unopened."""

            md = f"""# Real Public Cross-Domain RAG Retrieval Case Study (BEIR NFCorpus)

> **Real-workload study (v0.9.1)** driving four genuine Python (`numpy` / `scipy.sparse` / `scikit-learn`) lexical retrieval indices over the official public **BEIR NFCorpus** biomedical retrieval benchmark through compiled native `evalloop mcp` with **explicitly pinned per-metric statistical modalities** (`MetricSpec.modality` + `sample_unit`), **enforced `baseline_snapshot_id` reference binding** (`ChainedBest`), and **independent A1 → B → A2 wall-clock windows**:
> - `hit_at_5` (`Objective`, `HigherIsBetter`, `modality = PairedBinary`, `sample_unit = per_query` — Exact McNemar + Newcombe-Wilson CI)
> - `batch_sparse_score_ms` (`HardConstraint <= {DEFAULT_LATENCY_SLA_MS:.1f} ms` Median, `modality = ContinuousAba`, `sample_unit = batch_sparse_matmul_pass` — covers `q_mat @ doc_mat.T` batch sparse matrix multiplication only; excludes query vectorization, Top-5 selection, and generation)
> - `doc_csr_bytes` (`HardConstraint Max`, `modality = DeterministicScalar`, `sample_unit = doc_csr_snapshot` — exact `float32` CSR `data + indices + indptr` footprint only; excludes vocabulary dict, transpose copy, and process RSS)

## Dataset Integrity & Lazy Holdout Discipline

| Property | Value |
|---|---|
| Dataset | [BEIR NFCorpus]({NFCORPUS_URL}) |
| Archive size | {zip_path.stat().st_size:,} bytes |
| `manifest_sha256` | `{manifest_sha}` |
| Corpus documents | {len(doc_ids):,} PubMed documents |
| Dev split (`qrels/train.tsv`) | {len(dev_qids):,} queries |
| Budget-contrast holdout (`qrels/test.tsv`) | {test_split_meta} |
| Pre-registered additional split (`qrels/dev.tsv`) | {prereg_split_meta} |
| Pre-committed budgets | Tight: `{tight_cap:,}` B · Loose: `{loose_cap:,}` B (fixed upfront, not derived from candidate sizes) |

No raw corpus text, query text, query IDs, or dataset archive are committed to this repository.

## Decision Outcomes Overview

| Protocol / Session | Candidate | `doc_csr_bytes` | Holdout Split | Holdout Hit@5 (Base → Cand) | Fix / Reg | EvalLoop Outcome |
|---|---|---:|---|---|---:|---|
{chr(10).join(overview_rows)}

## Mode 1 — Budget-Contrast Sessions (`qrels/test.tsv`, Lazy Holdout)

### Session A — Tight Cap (`doc_csr_bytes <= {tight_cap:,}` B)

| Candidate | `doc_csr_bytes` | Dev Hit@5 | Dev Fix/Reg | Dev A1 / B / A2 (ms) | MO Verdict | Holdout (`test.tsv`) | Dev Decision |
|---|---:|---:|---:|---:|---|---|---|
{chr(10).join(t_rows)}

- **Pinned Modalities**: `{tight_res['pinned_metric_modalities']}`
- **WAL Recovery**: `{tight_res['recovery']}` ({tight_res['wal_entries']} entries, integrity `{tight_res['wal_integrity_ok']}`)
- **Promotions / Reversions**: `{tight_res['promotions_count']}` / `{tight_res['reversions_count']}` (best: `{tight_res['best_snapshot_id']}`)

### Session B — Loose Cap (`doc_csr_bytes <= {loose_cap:,}` B)

{loose_detail}

{prereg_section}

{posthoc_section}

## Reproducing

```bash
python3 benchmarks/real_rag_case_study/run_rag_study.py \\
  --binary _build/native/release/build/cmd/evalloop/evalloop.exe \\
  --write-md
```
"""
            case_md.write_text(md, encoding="utf-8")

        print(
            f"Tight: promotions={tight_res['promotions_count']}, reversions={tight_res['reversions_count']}, "
            f"best={tight_res['best_snapshot_id']}, recovery={tight_res['recovery']}"
        )
        print(
            f"Loose: promotions={loose_res['promotions_count']}, best={loose_res['best_snapshot_id']}, "
            f"recovery={loose_res['recovery']}"
        )
        if prereg_res is not None:
            print(
                f"Prereg dev.tsv: promotions={prereg_res['promotions_count']}, "
                f"holdout={prereg_res['rounds'][0]['holdout']}, recovery={prereg_res['recovery']}"
            )
        else:
            print(f"Prereg dev.tsv: skipped ({prereg_skipped_reason})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
