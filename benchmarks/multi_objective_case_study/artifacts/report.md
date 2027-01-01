# EvalLoop Diagnostic Report — Heterogeneous LLM/Agent Multi-Objective Pareto Study

## Executive Summary

| Field | Value |
|---|---|
| Session ID | `mo-llm-agent-study` |
| Phase | `Ready` |
| Baseline Weighted Metric | `0.8000` |
| Current Best Metric | `0.9100` (`best-2`) |
| Cumulative Improvement | **+13.75%** |
| Scoring Mode | `GeometricMean` (scale-invariant across latencies) |
| Session Alpha-Spending (FWER) | `0.0306` spent / `0.0500` budget (next `alpha=0.0042`) |
| Evaluation Budget | `5` used / `11` remaining |
| Proposal Budget | `4` used / `8` remaining |
| Promotions / Gate Rejections / Eval Reversions | `2` promoted / `0` gate-rejected / `2` reverted |
| WAL Integrity | VERIFIED (SHA-256 chain intact) (`21` entries, tip `a1c05ba5aa22`) |

## Track Status & Diagnostics

| Track | Wins | Used / Max | Streak | Status | Recommendation |
|---|---|---|---|---|---|
| `prompt` | 0 | 2/4 | 0/2 | OPEN | Track 'prompt' remains open with remaining proposal budget. |
| `rag` | 1 | 1/4 | 0/2 | OPEN | Track 'rag' produced 1 verified win(s); continue exploring orthogonal buckets. |
| `distill` | 1 | 1/4 | 0/2 | OPEN | Track 'distill' produced 1 verified win(s); continue exploring orthogonal buckets. |

## Trial Ledger

| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |
|---|---|---|---|---|---|---|
| #7 | `h-01-naive-regress` | `prompt` | **regress** | 0.740 | -7.50% | objectives regressed without offsetting improvement: accuracy |
| #11 | `h-02-cost-overrun` | `prompt` | **constraint_violated** | 0.900 | +12.50% | constraints violated: cost_usd |
| #16 | `h-03-heavy-rag` | `rag` | **pareto_tradeoff** | 0.880 | +10.00% | accepted Pareto trade-off snapshot pareto-1 |
| #20 | `h-04-distilled-rag` | `distill` | **promoted** | 0.910 | +13.75% | promoted snapshot best-2 |

## Latest Multi-Objective Breakdown

| Metric | Role | Stat | Baseline | Observed | Rel Gain | CI | Status |
|---|---|---|---|---|---|---|---|
| `accuracy` | Objective | `Median` | 0.8000 | 0.9100 | +13.75% | [13.39%, 14.11%] | **Improved** |
| `cost_usd` | HardConstraint (0.0250) | `Median` | 0.0200 | 0.0200 | 0.00% | [0.0197, 0.0203] | **Satisfied** |
| `p95_latency_ms` | Objective | `Median` | 100.0000 | 86.0000 | +14.00% | [13.59%, 14.30%] | **Improved** |

## Relevant Knowledge Base Guidance

- **[WIN · score 1.00]** `Quantized reranker + cached embeddings` (matched: domain, bottleneck, profile): Promoted best-2 with verified weighted gain +13.75%
- **[ANTI-PATTERN · score 1.00]** `Switch to frontier reasoning model` (matched: domain, bottleneck, profile): [constraint_violated] constraints violated: cost_usd
- **[ANTI-PATTERN · score 1.00]** `Drop few-shot examples` (matched: domain, bottleneck, profile): [regress] objectives regressed without offsetting improvement: accuracy

## Recommended Next Actions

- Available tracks for next hypothesis: prompt, rag, distill.

