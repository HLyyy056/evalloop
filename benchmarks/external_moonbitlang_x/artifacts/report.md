# EvalLoop Diagnostic Report — moonbitlang/x json5 Parser Optimization (Real Native CPU)

## Executive Summary

| Field | Value |
|---|---|
| Session ID | `moonbitlang-x-json5-opt` |
| Phase | `GoalReached` |
| Baseline Weighted Metric | `62.1614` |
| Current Best Metric | `39.2543` (`best-2`) |
| Cumulative Improvement | **+36.85%** |
| Session Alpha-Spending (FWER) | `0.0282` spent / `0.0500` budget (next `alpha=0.0059`) |
| Environment Shift Observed | `-6.95%` (normalized via chained gain factor `0.6315`) |
| Evaluation Budget | `4` used / `6` remaining |
| Proposal Budget | `4` used / `8` remaining |
| Promotions / Gate Rejections / Eval Reversions | `2` promoted / `1` gate-rejected / `1` reverted |
| WAL Integrity | VERIFIED (SHA-256 chain intact) (`16` entries, tip `875e80c52d72`) |

## Track Status & Diagnostics

| Track | Wins | Used / Max | Streak | Status | Recommendation |
|---|---|---|---|---|---|
| `string_ident_fastpath` | 1 | 2/5 | 0/2 | OPEN | Session goal reached; track 'string_ident_fastpath' contributed 1 verified win(s). |
| `lexer_dispatch` | 1 | 1/5 | 0/2 | OPEN | Session goal reached; track 'lexer_dispatch' contributed 1 verified win(s). |

## Trial Ledger

| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |
|---|---|---|---|---|---|---|
| #6 | `h-01-sb-prealloc-64` | `string_ident_fastpath` | **no_gain** | 60.286 | +3.71% | weighted gain 2.321 (+3.71%) did not exceed threshold 3.273 |
| #7 | `h-02-sb-prealloc-68-dup` | `string_ident_fastpath` | **gate_rejected** | — | — | gate rejected (1 violation(s)) |
| #11 | `h-03-lazy-sb-fast-scan` | `string_ident_fastpath` | **promoted** | 45.534 | +26.75% | promoted snapshot best-1 |
| #15 | `h-04-ascii-lexer-clinger-map` | `lexer_dispatch` | **promoted** | 39.254 | +13.79% | promoted snapshot best-2 |

## Latest A-B-A Case Breakdown

| Case | Role | Weight | A1 Med | B Med | A2 Med | Drift | Noise Floor | Rel Gain | MWU p | 99.26% Boot CI |
|---|---|---|---|---|---|---|---|---|---|---|
| `json5_config_large` | Primary | 0.70 | 45.348 | 38.095 | 45.806 | 1.00% | 0.890 | +15.99% | 0.0001 | [6.85, 8.33] |
| `json5_escaped_unicode` | Guard | 0.30 | 35.467 | 32.864 | 35.417 | 0.14% | 1.507 | +7.21% | 0.0001 | [1.63, 3.15] |

## Relevant Knowledge Base Guidance

- **[WIN · score 0.58]** `Direct ASCII lex_value + Clinger exact float + Map capacity=8` (matched: domain, profile): Promoted best-2 with verified weighted gain +13.79%
- **[WIN · score 0.58]** `Lazy StringBuilder + UTF-16 surrogate guard + raw code_unit_at scan` (matched: domain, profile): Promoted best-1 with verified weighted gain +26.75%
- **[ANTI-PATTERN · score 0.53]** `Pre-allocate StringBuilder(capacity=64) in lex_string and lex_ident` (matched: domain, profile): [no_gain] weighted gain 2.321 (+3.71%) did not exceed threshold 3.273

## Recommended Next Actions

- Session halted: goal reached: weighted metric 39.254 satisfied target.

