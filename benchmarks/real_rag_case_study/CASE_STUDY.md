# Real Public Cross-Domain RAG Retrieval Case Study (BEIR NFCorpus)

> **Real-workload study** (distinct from controlled synthetic Monte Carlo benchmarks). Runs four genuine Python (`numpy` / `scipy.sparse` / `scikit-learn`) lexical retrieval indices over the official public **BEIR NFCorpus** biomedical retrieval benchmark and routes every decision through compiled native `evalloop mcp` in a **single unified session** combining:
> - `hit_at_5` (`Objective`, `HigherIsBetter`, paired binary **Exact McNemar + Newcombe-Wilson CI**)
> - `query_latency_ms` (`HardConstraint <= 30.0 ms` Median SLA, real A-B-A wall-clock batch timings)
> - `index_bytes` (`HardConstraint Max`, exact `float32` CSR bytes `data + indices + indptr`, scalar `n = 1`)

## Dataset Integrity & Zero-Leakage Protocol

| Property | Value |
|---|---|
| Dataset | [BEIR NFCorpus](https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/nfcorpus.zip) |
| Archive size | 2,448,432 bytes |
| `manifest_sha256` | `efe5be03f8c5b86a5870102d0599d227c8c6e2484328e68c6522560385671b0b` |
| Corpus documents | 3,633 PubMed documents |
| Dev split queries (`qrels/train.tsv`) | 2,590 |
| Blind Test Holdout queries (`qrels/test.tsv`) | 323 |
| Dev/Test query-ID overlap | 0 |
| Dev/Test normalized query-text overlap | 4 (sensitivity check below) |

No raw corpus text, query text, query IDs, or dataset archive are committed to this repository.

## Baseline (`v0-tfidf-title`)

- `float32` CSR `index_bytes`: **368,608 bytes**
- Dev `Hit@5`: **49.61%** (`Recall@5`: 6.89%, median batch latency: 5.50 ms)
- Blind Test `Hit@5`: **50.46%** (`Recall@5`: 8.13%, median batch latency: 0.75 ms)

## Session A — Tight Index Budget (`index_bytes <= 3,000,000` bytes)

| Candidate | CSR Bytes | Dev Hit@5 | Dev Recall@5 | Dev Fix/Reg | MO Verdict | Blind Test Holdout | Dev Decision |
|---|---:|---:|---:|---:|---|---|---|
| `h-01-tfidf-fulltext-bigrams` | 9,495,760 | 61.27% | 10.35% | +399/−97 | `ConstraintViolated` | Skipped | `Revert` |
| `h-02-title-stopwords-noop` | 278,600 | 50.08% | 7.07% | +38/−26 | `NoGain` | Skipped | `Revert` |
| `h-03-bm25-compact` | 2,715,312 | 59.92% | 9.81% | +385/−118 | `PromoteDominant` | Pass (`Passed`) | `PendingHoldout` |

- **WAL Recovery**: `Clean` (18 entries)
- **Promotions / Reversions**: `1` / `2` (best snapshot: `best-1`)
- **Holdout Privacy Check**: Verified private holdout `case_id` never appears in MCP `SanitizedHoldoutResult`.

## Session B — Loose Index Budget Contrast (`index_bytes <= 10,000,000` bytes, identical measurements)

| Candidate | CSR Bytes | Dev Hit@5 | Dev Fix/Reg | Blind Test Hit@5 | Test Fix/Reg | Holdout |
|---|---:|---:|---:|---:|---:|---|
| `h-01-tfidf-fulltext-bigrams` | 9,495,760 | 61.27% | +399/−97 | 60.99% | +46/−12 | `Pass` (`Passed`) |

- **WAL Recovery**: `Clean` (10 entries)

With identical per-query measurements, `h-01-tfidf-fulltext-bigrams` is **blocked** under the tight 3,000,000-byte memory budget and **promoted** under the loose 10,000,000-byte budget — proving `HardConstraint(Max)` actively governs unified binary+continuous retrieval promotion end to end.

## Query-Text Overlap Sensitivity Check

Excluding 4 test queries with normalized text matching a dev query leaves **319** test queries:
- `h-03-bm25-compact` vs `v0-tfidf-title`: **+47 fixes / −16 regressions**, Exact McNemar `p = 1.171e-04`.

## Reproducing

```bash
python3 benchmarks/real_rag_case_study/run_rag_study.py \
  --binary _build/native/release/build/cmd/evalloop/evalloop.exe \
  --write-md
```
