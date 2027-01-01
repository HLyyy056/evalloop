# Real Public Cross-Domain RAG Retrieval Case Study (BEIR NFCorpus)

> **Real-workload study (v0.8.0)** driving four genuine Python (`numpy` / `scipy.sparse` / `scikit-learn`) lexical retrieval indices over the official public **BEIR NFCorpus** biomedical retrieval benchmark through compiled native `evalloop mcp` with **explicitly pinned per-metric statistical modalities** (`MetricSpec.modality` + `sample_unit`), **enforced `baseline_snapshot_id` reference binding** (`ChainedBest`), and **independent A1 → B → A2 wall-clock windows**:
> - `hit_at_5` (`Objective`, `HigherIsBetter`, `modality = PairedBinary`, `sample_unit = per_query` — Exact McNemar + Newcombe-Wilson CI)
> - `batch_sparse_score_ms` (`HardConstraint <= 30.0 ms` Median, `modality = ContinuousAba`, `sample_unit = batch_sparse_matmul_pass` — covers `q_mat @ doc_mat.T` batch sparse matrix multiplication only; excludes query vectorization, Top-5 selection, and generation)
> - `doc_csr_bytes` (`HardConstraint Max`, `modality = DeterministicScalar`, `sample_unit = doc_csr_snapshot` — exact `float32` CSR `data + indices + indptr` footprint only; excludes vocabulary dict, transpose copy, and process RSS)

## Dataset Integrity & Lazy Holdout Discipline

| Property | Value |
|---|---|
| Dataset | [BEIR NFCorpus](https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip) |
| Archive size | 2,448,432 bytes |
| `manifest_sha256` | `efe5be03f8c5b86a5870102d0599d227c8c6e2484328e68c6522560385671b0b` |
| Corpus documents | 3,633 PubMed documents |
| Dev split (`qrels/train.tsv`) | 2,590 queries |
| Budget-contrast holdout (`qrels/test.tsv`) | 323 queries (opened lazily only after `PendingHoldout`) |
| Pre-registered additional split (`qrels/dev.tsv`) | 319 queries (324 raw minus 5 normalized text overlaps with train/test; public split, not an external private benchmark) |
| Pre-committed budgets | Tight: `3,000,000` B · Loose: `10,000,000` B (fixed upfront, not derived from candidate sizes) |

No raw corpus text, query text, query IDs, or dataset archive are committed to this repository.

## Decision Outcomes Overview

| Protocol / Session | Candidate | `doc_csr_bytes` | Holdout Split | Holdout Hit@5 (Base → Cand) | Fix / Reg | EvalLoop Outcome |
|---|---|---:|---|---|---:|---|
| Tight budget (`<= 3,000,000 B`) | `v0-tfidf-title` → `h-01-tfidf-fulltext-bigrams` | 9,495,760 | *(never opened)* | — | — | **Revert** (`ConstraintViolated`) |
| Tight budget (`<= 3,000,000 B`) | `v0-tfidf-title` → `h-02-title-stopwords-noop` | 278,600 | *(never opened)* | — | — | **Revert** (`NoGain`) |
| Tight budget (`<= 3,000,000 B`) | `v0-tfidf-title` → `h-03-bm25-compact` | 2,715,312 | `qrels/test.tsv` (323 q) | 50.46% → 60.06% | +47/−16 | **Promote** (`Passed`) |
| Loose budget (`<= 10,000,000 B`) | `v0-tfidf-title` → `h-01-tfidf-fulltext-bigrams` | 9,495,760 | `qrels/test.tsv` (323 q) | 50.46% → 60.99% | +46/−12 | **Promote** (`Passed`) |
| Pre-registered single-pass (`<= 3,000,000 B`) | `v0-tfidf-title` → `h-03-bm25-compact` | 2,715,312 | `qrels/dev.tsv` (319 q) | 49.84% → 52.98% | +31/−21 | **Retest / PendingHoldout** (`UncertainBoundary`, 0 promotions) |

## Mode 1 — Budget-Contrast Sessions (`qrels/test.tsv`, Lazy Holdout)

### Session A — Tight Cap (`doc_csr_bytes <= 3,000,000` B)

| Candidate | `doc_csr_bytes` | Dev Hit@5 | Dev Fix/Reg | Dev A1 / B / A2 (ms) | MO Verdict | Holdout (`test.tsv`) | Dev Decision |
|---|---:|---:|---:|---:|---|---|---|
| `v0-tfidf-title` → `h-01-tfidf-fulltext-bigrams` | 9,495,760 | 61.24% | +398/−97 | 5.44 / 20.30 / 5.45 | `ConstraintViolated` | Not opened (dev rejected) | `Revert` |
| `v0-tfidf-title` → `h-02-title-stopwords-noop` | 278,600 | 50.08% | +37/−25 | 5.46 / 1.01 / 5.46 | `NoGain` | Not opened (dev rejected) | `Revert` |
| `v0-tfidf-title` → `h-03-bm25-compact` | 2,715,312 | 59.96% | +385/−117 | 5.43 / 4.53 / 5.46 | `PromoteDominant` | Pass (`Passed`) | `PendingHoldout` |

- **Pinned Modalities**: `{'hit_at_5': 'PairedBinary', 'batch_sparse_score_ms': 'ContinuousAba', 'doc_csr_bytes': 'DeterministicScalar'}`
- **WAL Recovery**: `Clean` (18 entries, integrity `True`)
- **Promotions / Reversions**: `1` / `2` (best: `best-1`)

### Session B — Loose Cap (`doc_csr_bytes <= 10,000,000` B)

- `h-01-tfidf-fulltext-bigrams` (`9,495,760` B): Dev +398/−97 → Holdout `test.tsv` +46/−12 → **`Pass` (`Passed`)**, WAL recovery `Clean` (10 entries).

## Mode 2 — Pre-Registered Additional Split (`qrels/dev.tsv`, 319 Filtered Queries)

Before opening `qrels/dev.tsv`, candidate `h-03-bm25-compact`, budget `3,000,000` B, SLA `30.0` ms, dedup rule, and single-pass acceptance were frozen under manifest digest `c5a7cd2388e8bb9c...`.

- **Holdout Hit@5**: 49.84% → 52.98% (+31 fixes / −21 regressions across 319 queries)
- **Holdout Independent A1 / B / A2 (`batch_sparse_score_ms`)**: 0.70 / 0.56 / 0.70 ms
- **EvalLoop Decision**: **`Retest` (`UncertainBoundary`)** — `0` promotion(s) (`WAL recovery: Clean`, 8 entries). When the 95% Newcombe-Wilson CI lower bound does not rule out a >2% relative regression, EvalLoop remains in `PendingHoldout` rather than promoting prematurely.

## Exploratory Direct Comparison (`h-03-bm25-compact` → `h-01-tfidf-fulltext-bigrams`, `test.tsv`)

On the 323 `test.tsv` queries, `h-01-tfidf-fulltext-bigrams` hits **+19** / **−16** (net +3 queries) versus `h-03-bm25-compact` (two-sided Exact McNemar `p = 0.7359`), while requiring **3.50×** more `doc_csr_bytes`. A loose cap admitting both candidates therefore does not prove the larger bigram index outperforms compact BM25.

## Query-Text Overlap Sensitivity Check (`test.tsv`)

Excluding 4 `test.tsv` queries with normalized text matching `train.tsv` leaves **319** queries:
- `h-03-bm25-compact` vs `v0-tfidf-title`: **+47 fixes / −16 regressions**, Exact McNemar `p = 1.171e-04`.

## Reproducing

```bash
python3 benchmarks/real_rag_case_study/run_rag_study.py \
  --binary _build/native/release/build/cmd/evalloop/evalloop.exe \
  --write-md
```
