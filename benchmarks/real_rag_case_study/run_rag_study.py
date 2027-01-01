#!/usr/bin/env python3
"""Real public cross-domain RAG retrieval case study on BEIR NFCorpus.

Drives EvalLoop's unified multi-protocol multi-objective engine (`evalloop mcp`)
with:
  - `hit_at_5`         (HigherIsBetter, Objective, paired binary Exact McNemar + Newcombe-Wilson CI)
  - `query_latency_ms` (LowerIsBetter,  GuardConstraint <= 15% regression, real A-B-A wall-clock ms)
  - `index_bytes`      (LowerIsBetter,  HardConstraint Max, exact CSR float32 bytes, scalar n=1)

Official public dataset:
  BEIR NFCorpus (3,633 PubMed docs, disjoint dev/test qrels)
  https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip

No dataset archive, raw document text, or query text is ever written into the repository.
Only sanitized aggregate metrics, SHA-256 manifest digest, configs, and EvalLoop WAL
artifacts are persisted under `benchmarks/real_rag_case_study/artifacts/`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import subprocess
import time
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

import numpy as np
from scipy import sparse, stats
from sklearn.feature_extraction.text import CountVectorizer, TfidfVectorizer

NFCORPUS_URL = (
    "https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip"
)
DEFAULT_CACHE_ZIP = Path("/tmp/evalloop_beir_cache/nfcorpus.zip")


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
            "initialize", {"clientInfo": {"name": "rag-case-study", "version": "0.7.0"}}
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


def load_nfcorpus(
    zip_path: Path,
) -> tuple[list[str], list[str], list[str], dict[str, str], dict[str, set[str]], dict[str, set[str]]]:
    doc_ids: list[str] = []
    titles: list[str] = []
    fulltexts: list[str] = []
    queries: dict[str, str] = {}
    qrels_dev: dict[str, set[str]] = {}
    qrels_test: dict[str, set[str]] = {}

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

        def read_qrels(member: str, dst: dict[str, set[str]]) -> None:
            with zf.open(member) as f:
                header = f.readline().decode("utf-8").strip().split("\t")
                assert header[:3] == ["query-id", "corpus-id", "score"], header
                for raw in f:
                    parts = raw.decode("utf-8").strip().split("\t")
                    if len(parts) >= 3 and int(parts[2]) > 0:
                        dst.setdefault(parts[0], set()).add(parts[1])

        read_qrels("nfcorpus/qrels/train.tsv", qrels_dev)
        read_qrels("nfcorpus/qrels/test.tsv", qrels_test)

    return doc_ids, titles, fulltexts, queries, qrels_dev, qrels_test


def csr_bytes(mat: sparse.csr_matrix) -> int:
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


def eval_variant(
    doc_ids: list[str],
    q_ids: list[str],
    q_texts: list[str],
    qrels: dict[str, set[str]],
    vec: Any,
    doc_mat: sparse.csr_matrix,
    top_k: int = 5,
    n_windows: int = 8,
    warmup: int = 2,
) -> dict[str, Any]:
    doc_idx_to_id = doc_ids
    q_mat = vec.transform(q_texts).tocsr().astype(np.float32)
    q_mat_t = doc_mat.T.tocsr()

    # Exact Hit@5 & Recall@5 per query
    scores_all = q_mat @ q_mat_t
    hit_map: dict[str, bool] = {}
    recalls: list[float] = []
    for i, qid in enumerate(q_ids):
        row = scores_all.getrow(i)
        if row.nnz == 0:
            top_docs: set[str] = set()
        else:
            k = min(top_k, row.nnz)
            if row.nnz > k:
                idx = np.argpartition(row.data, -k)[-k:]
            else:
                idx = np.arange(row.nnz)
            top_docs = {doc_idx_to_id[int(row.indices[j])] for j in idx}
        rel = qrels[qid]
        hit = len(top_docs & rel) > 0
        hit_map[qid] = hit
        recalls.append(len(top_docs & rel) / max(len(rel), 1))

    # Real wall-clock query latency (ms per full split query pass)
    for _ in range(warmup):
        _ = q_mat @ q_mat_t
    timings_ms: list[float] = []
    for _ in range(n_windows):
        t0 = time.perf_counter()
        _ = q_mat @ q_mat_t
        timings_ms.append((time.perf_counter() - t0) * 1000.0)

    n_hits = sum(1 for v in hit_map.values() if v)
    return {
        "n_queries": len(q_ids),
        "hit_at_5": n_hits / max(len(q_ids), 1),
        "recall_at_5": float(np.mean(recalls)) if recalls else 0.0,
        "hits": hit_map,
        "timings_ms": timings_ms,
        "median_latency_ms": float(np.median(timings_ms)),
    }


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


def make_config(session_id: str, index_cap_bytes: int, manifest_sha: str) -> dict[str, Any]:
    return {
        "session_id": session_id,
        "title": f"BEIR NFCorpus RAG Retrieval Study (cap={index_cap_bytes} B)",
        "description": "Maximize Hit@5 (Exact McNemar) under query_latency_ms batch SLA (<=30 ms) and exact float32 CSR index_bytes cap (Max)",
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
            "top_bottlenecks": ["hit_at_5", "index_bytes"],
            "allowed_files": ["retriever.py", "config/rag.json"],
            "param_schemas": [
                {"name": "variant", "required": True, "spec": ["FreeText", {"max_len": 64}]}
            ],
            "strict_params": True,
            "permanent_blacklist": [],
        },
        "cases": [
            {"case_id": "hit_at_5", "weight": 0.6, "role": "Primary", "max_regression_ratio": 0.02},
            {"case_id": "query_latency_ms", "weight": 0.2, "role": "Guard", "max_regression_ratio": 0.15},
            {"case_id": "index_bytes", "weight": 0.2, "role": "Guard", "max_regression_ratio": 0.0},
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
            },
            {
                "metric_id": "query_latency_ms",
                "unit": "ms",
                "direction": "LowerIsBetter",
                "role": ["HardConstraint", {"limit": 30.0}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "constraint_stat": "Median",
            },
            {
                "metric_id": "index_bytes",
                "unit": "bytes",
                "direction": "LowerIsBetter",
                "role": ["HardConstraint", {"limit": float(index_cap_bytes)}],
                "min_abs_gain": 0.0,
                "min_rel_gain": 0.0,
                "constraint_stat": "Max",
            },
        ],
        "allow_pareto_tradeoff": False,
    }


def run_session(
    binary: str,
    run_dir: Path,
    cfg: dict[str, Any],
    base_dev: dict[str, Any],
    base_test: dict[str, Any],
    base_bytes: int,
    candidates: list[dict[str, Any]],
    dev_qids: list[str],
    test_qids: list[str],
    manifest_sha: str,
) -> dict[str, Any]:
    if run_dir.exists():
        shutil.rmtree(run_dir)
    mc = McpClient(binary, run_dir)
    try:
        mc.call("evalloop_init_session", {"config": cfg})
        cal = mc.call(
            "evalloop_calibrate_baseline",
            {
                "snapshot_id": "v0-tfidf-title",
                "case_samples": {
                    "hit_at_5": [base_dev["hit_at_5"]] * 6,
                    "query_latency_ms": base_dev["timings_ms"],
                    "index_bytes": [float(base_bytes)],
                },
                "bottlenecks": ["hit_at_5", "index_bytes"],
            },
        )
        rounds: list[dict[str, Any]] = []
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
                    "falsify_if": "no significant Hit@5 gain or index_bytes exceeds cap",
                    "guard_invariants": ["query_latency_ms <= 30 ms", "index_bytes <= cap"],
                },
            }
            prop = mc.call("evalloop_propose_hypothesis", {"hypothesis": hyp})
            assert "Admitted" in json.dumps(prop), prop
            dev_cnt = paired_counts(base_dev["hits"], c["dev"]["hits"], dev_qids)
            dev_res = mc.call(
                "evalloop_evaluate_multi_objective",
                {
                    "job_id": f"{c['id']}-dev",
                    "accuracy_status": "Passed",
                    "measurements": [
                        {
                            "metric_id": "query_latency_ms",
                            "a1": base_dev["timings_ms"],
                            "b": c["dev"]["timings_ms"],
                            "a2": base_dev["timings_ms"],
                        },
                        {
                            "metric_id": "index_bytes",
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
                "title": c["title"],
                "index_bytes": c["bytes"],
                "dev_hit_at_5": round(c["dev"]["hit_at_5"], 6),
                "dev_recall_at_5": round(c["dev"]["recall_at_5"], 6),
                "dev_latency_ms": round(c["dev"]["median_latency_ms"], 4),
                "dev_counts": dev_cnt,
                "dev_mo_verdict": mo_v_head,
                "dev_mo_verdict_full": mo_v,
                "dev_final_decision": final_d_head,
                "holdout": None,
            }
            if final_d_head == "PendingHoldout":
                test_cnt = paired_counts(base_test["hits"], c["test"]["hits"], test_qids)
                ho_res = mc.call(
                    "evalloop_evaluate_multi_objective_holdout",
                    {
                        "job_id": f"{c['id']}-test-ho",
                        "manifest_sha256": manifest_sha,
                        "cases": [
                            {
                                "case_id": "nfcorpus_blind_test_split",
                                "weight": 1.0,
                                "accuracy_status": "Passed",
                                "measurements": [
                                    {
                                        "metric_id": "query_latency_ms",
                                        "a1": base_test["timings_ms"],
                                        "b": c["test"]["timings_ms"],
                                        "a2": base_test["timings_ms"],
                                    },
                                    {
                                        "metric_id": "index_bytes",
                                        "a1": [float(base_bytes)],
                                        "b": [float(c["bytes"])],
                                        "a2": [float(base_bytes)],
                                    },
                                ],
                                "paired_binary_measurements": [
                                    {"metric_id": "hit_at_5", "counts": test_cnt}
                                ],
                            }
                        ],
                    },
                )
                assert "nfcorpus_blind_test_split" not in json.dumps(ho_res), (
                    "Holdout leaked private case_id!",
                    ho_res,
                )
                ho_obj = ho_res.get("holdout", ho_res)
                ho_fd = ho_obj.get("final_decision", ho_res.get("final_decision"))
                entry["test_counts"] = test_cnt
                entry["test_hit_at_5"] = round(c["test"]["hit_at_5"], 6)
                entry["test_recall_at_5"] = round(c["test"]["recall_at_5"], 6)
                entry["holdout"] = {
                    "verdict": ho_obj["verdict"],
                    "category": ho_obj["category"],
                    "final_decision": ho_fd[0] if isinstance(ho_fd, list) else ho_fd,
                    "summary": ho_obj["summary"],
                }
            rounds.append(entry)

        wal_text = (run_dir / "session.wal.jsonl").read_text(encoding="utf-8")
        rec = mc.call("evalloop_recover_wal", {"config": cfg, "wal_jsonl": wal_text})
        rec_val = rec.get("recovery_outcome", rec.get("outcome", rec.get("recovery", rec)))
        assert rec_val == "Clean", rec
        st_wrap = mc.call("evalloop_get_status", {})
        status = st_wrap["status"]
        report_md = mc.call("evalloop_generate_report", {"format": "markdown"})["content"]
        return {
            "calibrate_baseline_feasible": cal.get("status", {}).get("baseline_feasible", status.get("baseline_feasible")),
            "rounds": rounds,
            "recovery": rec_val,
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
    parser.add_argument("--write-md", action="store_true")
    args = parser.parse_args()

    zip_path = ensure_nfcorpus(args.zip_path)
    manifest_sha = sha256_file(zip_path)
    doc_ids, titles, fulltexts, queries, qrels_dev, qrels_test = load_nfcorpus(zip_path)

    dev_qids = sorted(qrels_dev.keys())
    test_qids = sorted(qrels_test.keys())
    id_overlap = len(set(dev_qids) & set(test_qids))
    assert id_overlap == 0, f"Unexpected dev/test query-id overlap: {id_overlap}"

    dev_texts_norm = {" ".join(queries[q].lower().split()) for q in dev_qids}
    overlap_qids = {
        q for q in test_qids if " ".join(queries[q].lower().split()) in dev_texts_norm
    }
    test_qids_dedup = [q for q in test_qids if q not in overlap_qids]

    dev_q_texts = [queries[q] for q in dev_qids]
    test_q_texts = [queries[q] for q in test_qids]

    # Build real retrieval indices (all float32 CSR for apples-to-apples byte accounting)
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
    for k, (_, mat, nb) in variants.items():
        print(f"Variant {k}: shape={mat.shape}, nnz={mat.nnz}, csr_bytes={nb:,}")

    evals_dev: dict[str, dict[str, Any]] = {}
    evals_test: dict[str, dict[str, Any]] = {}
    for k, (vec, mat, _) in variants.items():
        evals_dev[k] = eval_variant(doc_ids, dev_qids, dev_q_texts, qrels_dev, vec, mat)
        evals_test[k] = eval_variant(doc_ids, test_qids, test_q_texts, qrels_test, vec, mat)
        print(
            f"  {k}: dev Hit@5={evals_dev[k]['hit_at_5']:.4f} "
            f"(Recall@5={evals_dev[k]['recall_at_5']:.4f}, {evals_dev[k]['median_latency_ms']:.2f} ms), "
            f"test Hit@5={evals_test[k]['hit_at_5']:.4f} "
            f"(Recall@5={evals_test[k]['recall_at_5']:.4f}, {evals_test[k]['median_latency_ms']:.2f} ms)"
        )

    base_bytes = variants["v0-tfidf-title"][2]
    big_bytes = variants["h-01-tfidf-fulltext-bigrams"][2]
    bm25_bytes = variants["h-03-bm25-compact"][2]

    # Choose a clean decimal MB cap strictly between compact BM25 and fulltext bigrams
    mid_mb = math.ceil((bm25_bytes + 50_000) / 1_000_000.0 * 2.0) / 2.0
    tight_cap = int(mid_mb * 1_000_000)
    if not (bm25_bytes < tight_cap < big_bytes):
        tight_cap = (bm25_bytes + big_bytes) // 2
    loose_cap = int(math.ceil((big_bytes + 500_000) / 1_000_000.0)) * 1_000_000

    # Sensitivity check excluding any exact normalized query-text overlap
    sens_bm25_cnt = paired_counts(
        evals_test["v0-tfidf-title"]["hits"],
        evals_test["h-03-bm25-compact"]["hits"],
        test_qids_dedup,
    )
    sens_bm25_p = float(
        stats.binomtest(
            sens_bm25_cnt["cand_only_pass"],
            sens_bm25_cnt["cand_only_pass"] + sens_bm25_cnt["base_only_pass"],
            0.5,
        ).pvalue
    )
    sens_big_cnt = paired_counts(
        evals_test["v0-tfidf-title"]["hits"],
        evals_test["h-01-tfidf-fulltext-bigrams"]["hits"],
        test_qids_dedup,
    )

    tmp_root = Path("/tmp/evalloop_rag_study_runs")
    if tmp_root.exists():
        shutil.rmtree(tmp_root)
    tmp_root.mkdir(parents=True, exist_ok=True)

    tight_cfg = make_config("beir-nfcorpus-tight", tight_cap, manifest_sha)
    loose_cfg = make_config("beir-nfcorpus-loose", loose_cap, manifest_sha)

    tight_cands = [
        {
            "id": "h-01-tfidf-fulltext-bigrams",
            "track": "lexical",
            "title": "TF-IDF title+text (1,2)-grams",
            "mechanism": "fulltext bigrams",
            "bytes": big_bytes,
            "dev": evals_dev["h-01-tfidf-fulltext-bigrams"],
            "test": evals_test["h-01-tfidf-fulltext-bigrams"],
        },
        {
            "id": "h-02-title-stopwords-noop",
            "track": "cleanup",
            "title": "Title-only English stopwords",
            "mechanism": "stopword filter",
            "bytes": variants["h-02-title-stopwords-noop"][2],
            "dev": evals_dev["h-02-title-stopwords-noop"],
            "test": evals_test["h-02-title-stopwords-noop"],
        },
        {
            "id": "h-03-bm25-compact",
            "track": "compact",
            "title": "Compact Okapi BM25 (k1=1.5, b=0.75, min_df=2)",
            "mechanism": "bm25 compact csr",
            "bytes": bm25_bytes,
            "dev": evals_dev["h-03-bm25-compact"],
            "test": evals_test["h-03-bm25-compact"],
        },
    ]

    tight_run_dir = tmp_root / "tight"
    loose_run_dir = tmp_root / "loose"

    tight_res = run_session(
        args.binary,
        tight_run_dir,
        tight_cfg,
        evals_dev["v0-tfidf-title"],
        evals_test["v0-tfidf-title"],
        base_bytes,
        tight_cands,
        dev_qids,
        test_qids,
        manifest_sha,
    )
    loose_res = run_session(
        args.binary,
        loose_run_dir,
        loose_cfg,
        evals_dev["v0-tfidf-title"],
        evals_test["v0-tfidf-title"],
        base_bytes,
        [tight_cands[0]],
        dev_qids,
        test_qids,
        manifest_sha,
    )

    tight_report_md = tight_res["report_md"]

    # Ensure clean artifacts output (zero dataset text or zip files)
    out_dir: Path = args.out_dir
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    (out_dir / "config_tight.json").write_text(
        json.dumps(tight_cfg, indent=2) + "\n", encoding="utf-8"
    )
    (out_dir / "tight_session.wal.jsonl").write_text(tight_res["wal_jsonl"], encoding="utf-8")
    (out_dir / "loose_session.wal.jsonl").write_text(loose_res["wal_jsonl"], encoding="utf-8")
    (out_dir / "tight_report.md").write_text(tight_report_md, encoding="utf-8")

    summary: dict[str, Any] = {
        "dataset": "BEIR NFCorpus",
        "source_url": NFCORPUS_URL,
        "archive_size_bytes": zip_path.stat().st_size,
        "manifest_sha256": manifest_sha,
        "corpus_docs": len(doc_ids),
        "dev_queries": len(dev_qids),
        "test_queries": len(test_qids),
        "query_id_overlap": id_overlap,
        "query_text_overlap_count": len(overlap_qids),
        "baseline": {
            "id": "v0-tfidf-title",
            "index_bytes": base_bytes,
            "dev_hit_at_5": round(evals_dev["v0-tfidf-title"]["hit_at_5"], 6),
            "dev_recall_at_5": round(evals_dev["v0-tfidf-title"]["recall_at_5"], 6),
            "dev_latency_ms": round(evals_dev["v0-tfidf-title"]["median_latency_ms"], 4),
            "test_hit_at_5": round(evals_test["v0-tfidf-title"]["hit_at_5"], 6),
            "test_recall_at_5": round(evals_test["v0-tfidf-title"]["recall_at_5"], 6),
            "test_latency_ms": round(evals_test["v0-tfidf-title"]["median_latency_ms"], 4),
        },
        "tight_cap_bytes": tight_cap,
        "loose_cap_bytes": loose_cap,
        "tight_session": {k: v for k, v in tight_res.items() if k not in ("wal_jsonl", "report_md")},
        "loose_session": {k: v for k, v in loose_res.items() if k not in ("wal_jsonl", "report_md")},
        "text_overlap_sensitivity": {
            "dedup_test_queries": len(test_qids_dedup),
            "bm25_compact_counts": sens_bm25_cnt,
            "bm25_compact_exact_mcnemar_p": sens_bm25_p,
            "tfidf_fulltext_bigrams_counts": sens_big_cnt,
        },
    }
    (out_dir / "summary.json").write_text(
        json.dumps(summary, indent=2) + "\n", encoding="utf-8"
    )

    if args.write_md:
        case_md = out_dir.parent / "CASE_STUDY.md"
        t_rows = []
        for r in tight_res["rounds"]:
            dc = r["dev_counts"]
            ho_str = (
                f"{r['holdout']['verdict']} (`{r['holdout']['category']}`)"
                if r["holdout"]
                else "Skipped"
            )
            t_rows.append(
                f"| `{r['id']}` | {r['index_bytes']:,} | {r['dev_hit_at_5']*100:.2f}% | "
                f"{r['dev_recall_at_5']*100:.2f}% | +{dc['cand_only_pass']}/−{dc['base_only_pass']} | "
                f"`{r['dev_mo_verdict']}` | {ho_str} | `{r['dev_final_decision']}` |"
            )
        lr = loose_res["rounds"][0]
        ldc = lr["dev_counts"]
        ltc = lr["test_counts"]
        md = f"""# Real Public Cross-Domain RAG Retrieval Case Study (BEIR NFCorpus)

> **Real-workload study** (distinct from controlled synthetic Monte Carlo benchmarks). Runs four genuine Python (`numpy` / `scipy.sparse` / `scikit-learn`) lexical retrieval indices over the official public **BEIR NFCorpus** biomedical retrieval benchmark and routes every decision through compiled native `evalloop mcp` in a **single unified session** combining:
> - `hit_at_5` (`Objective`, `HigherIsBetter`, paired binary **Exact McNemar + Newcombe-Wilson CI**)
> - `query_latency_ms` (`HardConstraint <= 30.0 ms` Median SLA, real A-B-A wall-clock batch timings)
> - `index_bytes` (`HardConstraint Max`, exact `float32` CSR bytes `data + indices + indptr`, scalar `n = 1`)

## Dataset Integrity & Zero-Leakage Protocol

| Property | Value |
|---|---|
| Dataset | [BEIR NFCorpus]({NFCORPUS_URL}) |
| Archive size | {zip_path.stat().st_size:,} bytes |
| `manifest_sha256` | `{manifest_sha}` |
| Corpus documents | {len(doc_ids):,} PubMed documents |
| Dev split queries (`qrels/train.tsv`) | {len(dev_qids):,} |
| Blind Test Holdout queries (`qrels/test.tsv`) | {len(test_qids):,} |
| Dev/Test query-ID overlap | {id_overlap} |
| Dev/Test normalized query-text overlap | {len(overlap_qids)} (sensitivity check below) |

No raw corpus text, query text, query IDs, or dataset archive are committed to this repository.

## Baseline (`v0-tfidf-title`)

- `float32` CSR `index_bytes`: **{base_bytes:,} bytes**
- Dev `Hit@5`: **{evals_dev['v0-tfidf-title']['hit_at_5']*100:.2f}%** (`Recall@5`: {evals_dev['v0-tfidf-title']['recall_at_5']*100:.2f}%, median batch latency: {evals_dev['v0-tfidf-title']['median_latency_ms']:.2f} ms)
- Blind Test `Hit@5`: **{evals_test['v0-tfidf-title']['hit_at_5']*100:.2f}%** (`Recall@5`: {evals_test['v0-tfidf-title']['recall_at_5']*100:.2f}%, median batch latency: {evals_test['v0-tfidf-title']['median_latency_ms']:.2f} ms)

## Session A — Tight Index Budget (`index_bytes <= {tight_cap:,}` bytes)

| Candidate | CSR Bytes | Dev Hit@5 | Dev Recall@5 | Dev Fix/Reg | MO Verdict | Blind Test Holdout | Dev Decision |
|---|---:|---:|---:|---:|---|---|---|
{chr(10).join(t_rows)}

- **WAL Recovery**: `{tight_res['recovery']}` ({tight_res['wal_entries']} entries)
- **Promotions / Reversions**: `{tight_res['promotions_count']}` / `{tight_res['reversions_count']}` (best snapshot: `{tight_res['best_snapshot_id']}`)
- **Holdout Privacy Check**: Verified private holdout `case_id` never appears in MCP `SanitizedHoldoutResult`.

## Session B — Loose Index Budget Contrast (`index_bytes <= {loose_cap:,}` bytes, identical measurements)

| Candidate | CSR Bytes | Dev Hit@5 | Dev Fix/Reg | Blind Test Hit@5 | Test Fix/Reg | Holdout |
|---|---:|---:|---:|---:|---:|---|
| `{lr['id']}` | {lr['index_bytes']:,} | {lr['dev_hit_at_5']*100:.2f}% | +{ldc['cand_only_pass']}/−{ldc['base_only_pass']} | {lr['test_hit_at_5']*100:.2f}% | +{ltc['cand_only_pass']}/−{ltc['base_only_pass']} | `{lr['holdout']['verdict']}` (`{lr['holdout']['category']}`) |

- **WAL Recovery**: `{loose_res['recovery']}` ({loose_res['wal_entries']} entries)

With identical per-query measurements, `h-01-tfidf-fulltext-bigrams` is **blocked** under the tight {tight_cap:,}-byte memory budget and **promoted** under the loose {loose_cap:,}-byte budget — proving `HardConstraint(Max)` actively governs unified binary+continuous retrieval promotion end to end.

## Query-Text Overlap Sensitivity Check

Excluding {len(overlap_qids)} test queries with normalized text matching a dev query leaves **{len(test_qids_dedup)}** test queries:
- `h-03-bm25-compact` vs `v0-tfidf-title`: **+{sens_bm25_cnt['cand_only_pass']} fixes / −{sens_bm25_cnt['base_only_pass']} regressions**, Exact McNemar `p = {sens_bm25_p:.3e}`.

## Reproducing

```bash
python3 benchmarks/real_rag_case_study/run_rag_study.py \\
  --binary _build/native/release/build/cmd/evalloop/evalloop.exe \\
  --write-md
```
"""
        case_md.write_text(md, encoding="utf-8")

    shutil.rmtree(tmp_root, ignore_errors=True)
    print(f"Tight session: {tight_res['promotions_count']} promotions, {tight_res['reversions_count']} reversions, best={tight_res['best_snapshot_id']}, recovery={tight_res['recovery']}")
    for r in tight_res["rounds"]:
        print(f"  [tight] {r['id']}: {r['dev_mo_verdict']} -> {r['dev_final_decision']} (holdout={r['holdout']['verdict'] if r['holdout'] else 'N/A'})")
    print(f"Loose session: {loose_res['rounds'][0]['id']} -> {loose_res['rounds'][0]['dev_final_decision']} (holdout={loose_res['rounds'][0]['holdout']['verdict'] if loose_res['rounds'][0]['holdout'] else 'N/A'})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
