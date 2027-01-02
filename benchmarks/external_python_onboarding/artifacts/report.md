# EvalLoop Diagnostic Report — EvalLoop SDK (parse_ms)

## Executive Summary

| Field | Value |
|---|---|
| Session ID | `sdk-06a43c2263` |
| Phase | `Ready` |
| Baseline Weighted Metric | `76.8743` |
| Current Best Metric | `57.9136` (`best-2`) |
| Cumulative Improvement | **+24.66%** |
| Scoring Mode | `GeometricMean` (scale-invariant across latencies) |
| Session Alpha-Spending (FWER) | `0.0368` spent / `0.0500` budget (next `alpha=0.0036`) |
| Evaluation Budget | `6` used / `6` remaining |
| Proposal Budget | `5` used / `19` remaining |
| Promotions / Gate Rejections / Eval Reversions | `2` promoted / `0` gate-rejected / `3` reverted |
| WAL Integrity | VERIFIED (SHA-256 chain intact) (`29` entries, tip `0ae2780a73a9`) |

## Track Status & Diagnostics

| Track | Wins | Used / Max | Streak | Status | Recommendation |
|---|---|---|---|---|---|
| `default` | 0 | 0/12 | 0/12 | OPEN | Track 'default' remains open with remaining proposal budget. |
| `algorithm` | 1 | 1/12 | 0/12 | OPEN | Track 'algorithm' produced 1 verified win(s); continue exploring orthogonal buckets. |
| `lexical` | 0 | 0/12 | 0/12 | OPEN | Track 'lexical' remains open with remaining proposal budget. |
| `compact` | 0 | 0/12 | 0/12 | OPEN | Track 'compact' remains open with remaining proposal budget. |
| `cleanup` | 0 | 1/12 | 0/12 | OPEN | Track 'cleanup' remains open with remaining proposal budget. |
| `memory` | 0 | 1/12 | 0/12 | OPEN | Track 'memory' remains open with remaining proposal budget. |
| `prompt` | 0 | 0/12 | 0/12 | OPEN | Track 'prompt' remains open with remaining proposal budget. |
| `rerank` | 0 | 0/12 | 0/12 | OPEN | Track 'rerank' remains open with remaining proposal budget. |
| `kernel` | 1 | 1/12 | 0/12 | OPEN | Track 'kernel' produced 1 verified win(s); continue exploring orthogonal buckets. |
| `tuning` | 0 | 1/12 | 0/12 | OPEN | Track 'tuning' remains open with remaining proposal budget. |
| `baseline` | 0 | 0/12 | 0/12 | OPEN | Track 'baseline' remains open with remaining proposal budget. |

## Trial Ledger

| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |
|---|---|---|---|---|---|---|
| #7 | `c1_broken_fast` | `tuning` | **accuracy_failed** | 68.648 | +9.75% | accuracy failed on cases:  |
| #11 | `c2_bloated_patch` | `memory` | **constraint_violated** | 68.891 | +9.87% | constraints violated: patch_bytes |
| #15 | `c3_noop_alias` | `cleanup` | **regress** | 77.569 | -1.31% | objectives regressed without offsetting improvement: parse_ms |
| #21 | `c4_regex_str_key` | `algorithm` | **promoted** | 69.325 | +9.82% | promoted snapshot best-1 |
| #28 | `c5_fused_kv_rule` | `kernel` | **promoted** | 57.914 | +16.46% | promoted snapshot best-2 |

## Latest Multi-Objective Breakdown

| Metric | Role | Stat | Baseline | Observed | Rel Gain | CI | Status |
|---|---|---|---|---|---|---|---|
| `parse_ms` | Objective | `Median` | 69.2090 | 57.8164 | +16.46% | [16.26%, 16.91%] | **Improved** |
| `patch_bytes` | HardConstraint (2500.0000) | `Max` | 882.0000 | 2479.0000 | -181.07% | [2479.0000, 2479.0000] | **Satisfied** |

## Provenance & WAL-Bound Artifact Digests

- **Dataset**: `hukkin/tomli@benchmark/data.toml` (`sha256:7433d85da4a3c7a9d927cd809901200a82e736be28d2fa6eea273a1da1f5ed08`)
- **Evaluator**: `tomli_adapter.py` (`sha256:ca40d2ff75828dcbf0e008c12d0cac5df494362b7dbd8a1be67229c6251addf5`)
- **Canonical Provenance Digest**: `b5746807b65d00e82e3a901b06ef7159997ceb8dcc5a1dbb71be86b5bbff8980`

| Snapshot | Artifact ID | Content SHA-256 |
|---|---|---|
| `best-1` | `c4_regex_str_key` | `sha256:b40d2e8417b6b2881cbd4a93fe1de0f03fb24c83608ee5fd15c164430c740a70` |
| `best-2` | `c5_fused_kv_rule` | `sha256:b01c7d8574ee0926326b3daf150d0a10e22294cba43c02bfed6bf475db8cf3dc` |
| `v0_baseline` | `v0_baseline` | `sha256:5321141ddea01857af989cfc6762544106d4e52431384f63323f32ddeaee9e6d` |

## Relevant Knowledge Base Guidance

- **[WIN · score 1.00]** `Spec-compliant C-regex fast-path for one-line basic strings & bare keys` (matched: domain, bottleneck, profile): Promoted best-1 with verified weighted gain +9.82%
- **[ANTI-PATTERN · score 1.00]** `Harmless passthrough wrapper around parse_key_part (no speedup)` (matched: domain, bottleneck, profile): [regress] objectives regressed without offsetting improvement: parse_ms
- **[ANTI-PATTERN · score 1.00]** `Valid regex speedup with oversized 256-entry table (> 2500 B budget)` (matched: domain, bottleneck, profile): [constraint_violated] constraints violated: patch_bytes
- **[ANTI-PATTERN · score 1.00]** `Fast-path basic string skipping TOML control-char checks (fails compliance)` (matched: domain, bottleneck, profile): [accuracy_failed] accuracy failed on cases: 
- **[WIN · score 1.00]** `Cumulative: c4 + fused single-key rule + C-regex array whitespace scan` (matched: domain, bottleneck, profile): Promoted best-2 with verified weighted gain +16.46%

## Recommended Next Actions

- Available tracks for next hypothesis: default, algorithm, lexical, compact, cleanup, memory, prompt, rerank, kernel, tuning, baseline.

