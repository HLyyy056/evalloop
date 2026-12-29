# EvalLoop Diagnostic Report — Pure-MoonBit Telemetry CSV Parser Optimization (Real Native ABBA)

## Executive Summary

| Field | Value |
|---|---|
| Session ID | `moonbit-csv-parser-case-study` |
| Phase | `GoalReached` |
| Baseline Weighted Metric | `103.6860` |
| Current Best Metric | `13.6247` (`best-1`) |
| Cumulative Improvement | **+86.86%** |
| Session Alpha-Spending (FWER) | `0.0282` spent / `0.0500` budget (next `alpha=0.0059`) |
| Environment Shift Observed | `+3.32%` (normalized via chained gain factor `0.1314`) |
| Evaluation Budget | `4` used / `6` remaining |
| Proposal Budget | `3` used / `5` remaining |
| Promotions / Gate Rejections / Eval Reversions | `1` promoted / `0` gate-rejected / `2` reverted |
| WAL Integrity | VERIFIED (SHA-256 chain intact) (`16` entries, tip `e4ddf9f300ea`) |

## Track Status & Diagnostics

| Track | Wins | Used / Max | Streak | Status | Recommendation |
|---|---|---|---|---|---|
| `quick_hacks` | 0 | 2/4 | 0/2 | OPEN | Session goal already reached; no further exploration required on 'quick_hacks'. |
| `zero_alloc_scanner` | 1 | 1/4 | 0/2 | OPEN | Session goal reached; track 'zero_alloc_scanner' contributed 1 verified win(s). |

## Trial Ledger

| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |
|---|---|---|---|---|---|---|
| #6 | `h-01-broken-fast` | `quick_hacks` | **accuracy_failed** | 62.250 | +40.82% | accuracy failed on cases: csv_telemetry_parse |
| #10 | `h-02-noisy-noop` | `quick_hacks` | **no_gain** | 102.858 | +2.51% | interleaved 10-block median gain 2.655 (+2.51%) did not pass threshold/significance (Wilcoxon p=0.0020 vs alpha=0.0092, Boot CI_low=1.459) |
| #15 | `h-03-zero-alloc-scan` | `zero_alloc_scanner` | **promoted** | 13.625 | +86.86% | promoted snapshot best-1 |

## Latest ABBA Interleaved Breakdown

| Case | Blocks (AB/BA) | Baseline Med | Candidate Med | Median Gain | Rel Gain | Order Bias | Wilcoxon p | 99.26% Block Boot CI | Verdict |
|---|---|---|---|---|---|---|---|---|---|
| `csv_telemetry_parse` | 10 (5/5) | 107.129 | 14.082 | 93.052 | +86.86% | 0.889 | 0.0020 | [91.92, 97.28] | **Promote** |

## Relevant Knowledge Base Guidance

- **[WIN · score 0.58]** `Zero-allocation single-pass UTF-16 code-unit scanner` (matched: domain, bottleneck): Promoted best-1 with verified weighted gain +86.86%
- **[ANTI-PATTERN · score 0.53]** `Cosmetic Array(capacity=5) wrapper (retains split allocations)` (matched: domain, bottleneck): [no_gain] interleaved 10-block median gain 2.655 (+2.51%) did not pass threshold/significance (Wilcoxon p=0.0020 vs alpha=0.0092, Boot CI_low=1.459)
- **[ANTI-PATTERN · score 0.53]** `Skip odd rows shortcut (buggy fast candidate)` (matched: domain, bottleneck): [accuracy_failed] accuracy failed on cases: csv_telemetry_parse

## Recommended Next Actions

- Session halted: goal reached: weighted metric 13.625 satisfied target.

