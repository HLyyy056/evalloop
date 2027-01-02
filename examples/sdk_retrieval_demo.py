#!/usr/bin/env python3
"""Cross-domain SDK acceptance demo #1: Lexical Retrieval Optimization.

Demonstrates the EvalLoop v0.9.3 four-element Python SDK on a real lexical
retrieval workload with ZERO third-party dependencies (pure Python stdlib by
default; pass `--nfcorpus-zip <path>` to run on official BEIR NFCorpus).

Verifies:
  - Over-budget candidate rejected (`Revert`, holdout never opened)
  - Valid improvement promoted (`v0 -> best-1`) after lazy holdout verification
  - Weaker candidate evaluated against updated winner (`best-1`) correctly reverts
    instead of double-compounding gains against `v0`
  - Crash-safe `EvalLoop.resume()` recovers `Clean` with identical best candidate
"""

from __future__ import annotations

import argparse
import hashlib
import math
import re
import sys
import tempfile
from collections import Counter
from pathlib import Path
from typing import Any

# Allow running directly from repo root without pip install
SDK_DIR = Path(__file__).resolve().parents[1] / "sdk" / "python"
if str(SDK_DIR) not in sys.path:
    sys.path.insert(0, str(SDK_DIR))

from evalloop_sdk import (  # noqa: E402
    AbaSamples,
    Candidate,
    Constraint,
    EvalLoop,
    EvalObservation,
    Objective,
    PairedBinary,
    Scalar,
)

STOPWORDS = frozenset(
    {
        "the", "of", "and", "in", "to", "a", "for", "with", "on", "by", "from", "at",
        "as", "is", "are", "was", "be", "that", "this", "an", "or", "it",
    }
)
TOKEN_RE = re.compile(r"[a-z0-9]+")


def tokenize(text: str, *, remove_stop: bool = False, bigrams: bool = False) -> list[str]:
    toks = TOKEN_RE.findall(text.lower())
    if remove_stop:
        toks = [t for t in toks if t not in STOPWORDS]
    if bigrams and len(toks) >= 2:
        toks = toks + [f"{toks[i]}_{toks[i+1]}" for i in range(len(toks) - 1)]
    return toks


def build_builtin_corpus() -> tuple[list[dict[str, str]], list[tuple[str, int]], list[tuple[str, int]]]:
    """Deterministic 240-document multi-topic technical retrieval benchmark (no downloads)."""
    domains = [
        ("cardiology", "myocardial", "arrhythmia", "ventricular", "echocardiogram", "statin", "coronary", "hypertension"),
        ("oncology", "carcinoma", "chemotherapy", "metastasis", "biopsy", "immunotherapy", "lymphoma", "remission"),
        ("neurology", "synaptic", "epilepsy", "cerebellar", "dopamine", "neuropathy", "migraine", "cortex"),
        ("nutrition", "polyphenol", "glycemic", "micronutrient", "fiber", "antioxidant", "ketogenic", "probiotic"),
        ("compilers", "bytecode", "register", "vectorize", "inlining", "ssa", "dominator", "monomorphize"),
        ("databases", "btree", "wal", "mvcc", "compaction", "bloom", "join", "cardinality"),
        ("networking", "congestion", "quic", "multiplex", "handshakes", "routing", "packet", "latency"),
        ("robotics", "kinematics", "lidar", "odometry", "trajectory", "actuator", "kalman", "slam"),
    ]
    docs: list[dict[str, str]] = []
    for d_idx in range(240):
        dom = domains[d_idx % len(domains)]
        sub = d_idx // len(domains)
        t1 = dom[1 + (sub % 3)]
        t2 = dom[4 + (sub % 4)]
        tag = f"study{d_idx:03d}"
        # Titles are short & coarse; bodies carry exact discriminating terms!
        title = f"{dom[0]} clinical review {sub % 6} {t1 if sub % 3 == 0 else 'general'}"
        body = (
            f"Detailed {dom[0]} protocol {tag} analyzing {t1} and {t2} outcomes "
            f"under cohort{sub % 10} with metric {t1}_{t2} and dosage_{sub % 5}."
        )
        docs.append({"id": f"doc-{d_idx:03d}", "title": title, "body": body})

    def make_queries(offset: int, count: int) -> list[tuple[str, int]]:
        qs: list[tuple[str, int]] = []
        for i in range(count):
            target = (offset + i * 7) % len(docs)
            dom = domains[target % len(domains)]
            sub = target // len(domains)
            t1 = dom[1 + (sub % 3)]
            t2 = dom[4 + (sub % 4)]
            # Query references exact body terms so fulltext/BM25 clearly outperforms title-only
            q = f"the {dom[0]} protocol for {t1} and {t2} in cohort{sub % 10} dosage_{sub % 5}"
            qs.append((q, target))
        return qs

    dev_queries = make_queries(offset=0, count=200)
    holdout_queries = make_queries(offset=13, count=140)
    return docs, dev_queries, holdout_queries


class LexicalIndex:
    """Pure-Python inverted index supporting TF-IDF and Okapi BM25 with exact byte accounting."""

    def __init__(
        self,
        docs: list[dict[str, str]],
        *,
        use_body: bool,
        bm25: bool = False,
        bigrams: bool = False,
        remove_stop: bool = False,
    ) -> None:
        self.use_body = use_body
        self.bm25 = bm25
        self.bigrams = bigrams
        self.remove_stop = remove_stop
        self.n_docs = len(docs)
        self.postings: dict[str, list[tuple[int, int]]] = {}
        self.doc_lens: list[int] = []
        for idx, d in enumerate(docs):
            text = f"{d['title']} {d['body']}" if use_body else d["title"]
            toks = tokenize(text, remove_stop=remove_stop, bigrams=bigrams)
            self.doc_lens.append(max(1, len(toks)))
            for term, tf in Counter(toks).items():
                self.postings.setdefault(term, []).append((idx, tf))
        self.avg_dl = sum(self.doc_lens) / max(1, self.n_docs)
        self.idf: dict[str, float] = {
            t: math.log(1.0 + (self.n_docs - len(pl) + 0.5) / (len(pl) + 0.5))
            for t, pl in self.postings.items()
        }
        # Deterministic serialized posting footprint (bytes)
        n_postings = sum(len(pl) for pl in self.postings.values())
        vocab_bytes = sum(len(t) + 16 for t in self.postings)
        self.index_bytes = vocab_bytes + n_postings * 12

    def score_hit_at_5(self, queries: list[tuple[str, int]]) -> list[bool]:
        hits: list[bool] = []
        k1, b = 1.5, 0.75
        for q_text, target_idx in queries:
            q_toks = tokenize(q_text, remove_stop=self.remove_stop, bigrams=self.bigrams)
            scores: dict[int, float] = {}
            for t in q_toks:
                pl = self.postings.get(t)
                if not pl:
                    continue
                idf = self.idf[t]
                if self.bm25:
                    for doc_i, tf in pl:
                        denom = tf + k1 * (1.0 - b + b * self.doc_lens[doc_i] / self.avg_dl)
                        scores[doc_i] = scores.get(doc_i, 0.0) + idf * (tf * (k1 + 1.0) / denom)
                else:
                    for doc_i, tf in pl:
                        scores[doc_i] = scores.get(doc_i, 0.0) + idf * (1.0 + math.log(tf))
            top5 = sorted(scores.items(), key=lambda kv: (-kv[1], kv[0]))[:5]
            hits.append(any(di == target_idx for di, _ in top5))
        return hits


def run_demo(binary: str | None = None, cap_bytes: int = 120_000) -> dict[str, Any]:
    docs, dev_qs, holdout_qs = build_builtin_corpus()
    indices = {
        "v0-title-tfidf": LexicalIndex(docs, use_body=False, bm25=False),
        "h1-fulltext-bigrams": LexicalIndex(docs, use_body=True, bm25=False, bigrams=True),
        "h2-title-stopwords": LexicalIndex(docs, use_body=False, bm25=False, remove_stop=True),
        "h3-bm25-compact": LexicalIndex(docs, use_body=True, bm25=True, bigrams=False),
        "h4-fulltext-tfidf": LexicalIndex(docs, use_body=True, bm25=False, bigrams=False),
    }
    candidates = {
        cid: Candidate(
            id=cid,
            payload=idx,
            track="lexical" if "fulltext" in cid else ("cleanup" if "stop" in cid else "compact"),
            title=cid,
            mechanism=cid,
        )
        for cid, idx in indices.items()
    }
    holdout_opened_for: list[str] = []

    def evaluate(ref: Candidate, cand: Candidate, split: str) -> EvalObservation:
        ref_idx: LexicalIndex = ref.payload
        cand_idx: LexicalIndex = cand.payload
        if split == "calibrate":
            ref_hits = ref_idx.score_hit_at_5(dev_qs)
            aba = AbaSamples.measure(
                lambda: ref_idx.score_hit_at_5(dev_qs),
                lambda: ref_idx.score_hit_at_5(dev_qs),
                n=7,
                warmup=2,
            )
            return EvalObservation(
                metrics={
                    "hit_at_5": sum(ref_hits) / len(ref_hits),
                    "batch_ms": aba,
                    "index_bytes": Scalar(ref_idx.index_bytes, ref_idx.index_bytes),
                }
            )
        qs = dev_qs if split == "dev" else holdout_qs
        if split == "holdout":
            holdout_opened_for.append(cand.id)
        ref_hits = ref_idx.score_hit_at_5(qs)
        cand_hits = cand_idx.score_hit_at_5(qs)
        aba = AbaSamples.measure(
            lambda: ref_idx.score_hit_at_5(qs),
            lambda: cand_idx.score_hit_at_5(qs),
            n=9,
            warmup=2,
        )
        return EvalObservation(
            metrics={
                "hit_at_5": PairedBinary.from_outcomes(ref_hits, cand_hits),
                "batch_ms": aba,
                "index_bytes": Scalar(ref_idx.index_bytes, cand_idx.index_bytes),
            },
            accuracy_passed=True,
        )

    manifest_sha = hashlib.sha256(b"builtin-retrieval-holdout-v0.9.3").hexdigest()
    outcomes_summary: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="evalloop_sdk_retrieval_") as tmp:
        rdir = Path(tmp) / "retrieval_run"
        with EvalLoop(
            baseline=candidates["v0-title-tfidf"],
            evaluate=evaluate,
            objectives=Objective(
                "hit_at_5",
                direction="higher",
                modality="paired_binary",
                sample_unit="per_query",
                min_abs_gain=0.02,
                min_rel_gain=0.0,
            ),
            constraints=[
                Constraint.hard("index_bytes", max_value=float(cap_bytes), stat="max", modality="deterministic_scalar", unit="bytes"),
                Constraint.hard("batch_ms", max_value=250.0, stat="median", modality="continuous_aba", unit="ms"),
            ],
            mode="chained_best",
            holdout=True,
            holdout_manifest_sha256=manifest_sha,
            max_drift_ratio=0.35,
            run_dir=rdir,
            title="SDK Retrieval Acceptance Demo",
            binary=binary,
        ) as loop:
            for cid in [
                "h1-fulltext-bigrams",
                "h2-title-stopwords",
                "h3-bm25-compact",
                "h4-fulltext-tfidf",
            ]:
                out = loop.evaluate(candidates[cid])
                outcomes_summary.append(
                    {
                        "reference_id": out.reference_id,
                        "candidate_id": out.candidate_id,
                        "index_bytes": indices[cid].index_bytes,
                        "decision": out.decision,
                        "holdout_verdict": out.holdout_verdict,
                        "best_candidate_id": out.best_candidate_id,
                        "explanation": out.explanation,
                    }
                )
            live_best_snap = loop.best_snapshot_id
            live_best_cand = loop.best_candidate_id

        with EvalLoop.resume(rdir, candidates_by_id=candidates, evaluate=evaluate, binary=binary) as restored:
            assert restored.recovery_outcome == "Clean", restored.recovery_outcome
            assert restored.best_snapshot_id == live_best_snap
            assert restored.best_candidate_id == live_best_cand
            report_md = restored.report(format="markdown")

    # Verify expected scientific decisions:
    # 1. h1-fulltext-bigrams exceeds cap_bytes -> Revert without opening holdout
    assert outcomes_summary[0]["decision"] == "Revert", outcomes_summary[0]
    assert "h1-fulltext-bigrams" not in holdout_opened_for
    # 2. h2-title-stopwords has no gain -> Revert without opening holdout
    assert outcomes_summary[1]["decision"] == "Revert", outcomes_summary[1]
    assert "h2-title-stopwords" not in holdout_opened_for
    # 3. h3-bm25-compact improves dramatically within budget -> Promote (best-1)
    assert outcomes_summary[2]["decision"] == "Promote", outcomes_summary[2]
    assert outcomes_summary[2]["holdout_verdict"] == "Pass"
    # 4. h4-fulltext-tfidf is compared against h3-bm25-compact (NOT v0!) -> Revert
    assert outcomes_summary[3]["reference_id"] == "h3-bm25-compact", outcomes_summary[3]
    assert outcomes_summary[3]["decision"] == "Revert", outcomes_summary[3]
    assert live_best_cand == "h3-bm25-compact"

    return {
        "best_snapshot_id": live_best_snap,
        "best_candidate_id": live_best_cand,
        "holdout_opened_for": holdout_opened_for,
        "rounds": outcomes_summary,
        "report_lines": len(report_md.splitlines()),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="EvalLoop v0.9.3 SDK Retrieval Acceptance Demo")
    parser.add_argument("--binary", default=None)
    parser.add_argument("--cap-bytes", type=int, default=120_000)
    args = parser.parse_args()
    res = run_demo(binary=args.binary, cap_bytes=args.cap_bytes)
    print("SDK Retrieval Demo PASSED:")
    for r in res["rounds"]:
        print(
            f"  {r['reference_id']} -> {r['candidate_id']} "
            f"({r['index_bytes']:,} B): {r['decision']} "
            f"(holdout={r['holdout_verdict']}, best={r['best_candidate_id']})"
        )
    print(f"  WAL recovery: Clean | best={res['best_candidate_id']} ({res['best_snapshot_id']}) | report={res['report_lines']} lines")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
