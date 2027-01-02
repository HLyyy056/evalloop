# EvalLoop Diagnostic Report — BEIR NFCorpus RAG Retrieval Study (cap=3000000 B)

## Executive Summary

| Field | Value |
|---|---|
| Session ID | `beir-nfcorpus-tight` |
| Phase | `Ready` |
| Baseline Weighted Metric | `0.4961` |
| Current Best Metric | `0.5996` (`best-1`) |
| Cumulative Improvement | **+20.86%** |
| Scoring Mode | `GeometricMean` (scale-invariant across latencies) |
| Session Alpha-Spending (FWER) | `0.0253` spent / `0.0500` budget (next `alpha=0.0053`) |
| Evaluation Budget | `4` used / `12` remaining |
| Proposal Budget | `3` used / `9` remaining |
| Promotions / Gate Rejections / Eval Reversions | `1` promoted / `0` gate-rejected / `2` reverted |
| WAL Integrity | VERIFIED (SHA-256 chain intact) (`18` entries, tip `fb710cc920c0`) |

## Track Status & Diagnostics

| Track | Wins | Used / Max | Streak | Status | Recommendation |
|---|---|---|---|---|---|
| `lexical` | 0 | 1/4 | 0/2 | OPEN | Track 'lexical' remains open with remaining proposal budget. |
| `cleanup` | 0 | 1/4 | 0/2 | OPEN | Track 'cleanup' remains open with remaining proposal budget. |
| `compact` | 1 | 1/4 | 0/2 | OPEN | Track 'compact' produced 1 verified win(s); continue exploring orthogonal buckets. |

## Trial Ledger

| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |
|---|---|---|---|---|---|---|
| #7 | `h-01-tfidf-fulltext-bigrams` | `lexical` | **constraint_violated** | 0.612 | +23.42% | constraints violated: doc_csr_bytes |
| #11 | `h-02-title-stopwords-noop` | `cleanup` | **no_gain** | 0.501 | +0.93% | all constraints satisfied, but no objective achieved statistically significant improvement |
| #17 | `h-03-bm25-compact` | `compact` | **promoted** | 0.600 | +20.86% | promoted snapshot best-1 |

## Latest Multi-Objective Breakdown

| Metric | Role | Stat | Baseline | Observed | Rel Gain | CI | Status |
|---|---|---|---|---|---|---|---|
| `batch_sparse_score_ms` | HardConstraint (30.0000) | `Median` | 5.5197 | 4.5557 | +16.78% | [4.5178, 4.6648] | **Satisfied** |
| `doc_csr_bytes` | HardConstraint (3000000.0000) | `Max` | 368608.0000 | 2715312.0000 | -636.64% | [2715312.0000, 2715312.0000] | **Satisfied** |
| `hit_at_5` | Objective | `McNemar (p=0.0000)` | 0.4961 | 0.5996 | +20.86% | [8.05pp, 12.62pp] | **Improved** |

## Relevant Knowledge Base Guidance

- **[WIN · score 1.00]** `Compact Okapi BM25 (k1=1.5, b=0.75, min_df=2)` (matched: domain, bottleneck, profile): Promoted best-1 with verified weighted gain +20.86%
- **[ANTI-PATTERN · score 1.00]** `Title-only English stopwords` (matched: domain, bottleneck, profile): [no_gain] all constraints satisfied, but no objective achieved statistically significant improvement
- **[ANTI-PATTERN · score 1.00]** `TF-IDF title+text (1,2)-grams` (matched: domain, bottleneck, profile): [constraint_violated] constraints violated: doc_csr_bytes

## Recommended Next Actions

- Available tracks for next hypothesis: lexical, cleanup, compact.

