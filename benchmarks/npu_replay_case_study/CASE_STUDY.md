# Ascend 910B3 Real NPU Replay Case Study (Sanitized)

> **Provenance**: Replayed deterministically through compiled **`evalloop 0.5.1`** (`evalloop mcp` stdio engine) in **`0.97s`** using sanitized real 21-repeat A1/B/A2 microsecond measurements (`data/ascend910b3_aba_sanitized.json`). All local paths, hostnames, device UUIDs, shape parameters, and kernel source code were stripped before archiving.

## 1. Arithmetic vs. Geometric-Mean Scoring & Marginal `< 1%` Historical Gain Audit

Four historical `MultilabelMarginLoss` promotions (119 cases spanning ~1.5 μs to 29,260 μs — a **17,000×** dynamic range) plus `SyncBatchNormGatherStats` (64 cases) and `StridedSliceGrad` (48 cases) were replayed identically under `Arithmetic` and `GeometricMean` scoring (`min_rel_gain=2.0%`, `max_regression_ratio=2.0%`, `require_significance=true`, `min_guard_weight_fraction=0.20`):

| Operator / Mechanism | Cases | Scoring Mode | Hist. Arith. Gain | EvalLoop Cons. Gain | Stat Verdict | Final Decision |
|---|---:|---|---:|---:|---|---|
| `MultilabelMarginLoss` / `medium_cross_row_batch` | 119 | `Arithmetic` | +0.21% | **+0.16%** | `Regress (32 cases)` | **`Revert`** |
| `MultilabelMarginLoss` / `medium_cross_row_batch` | 119 | `GeometricMean` | +0.21% | **+3.56%** | `Regress (32 cases)` | **`Revert`** |
| `MultilabelMarginLoss` / `narrow_sentinel_ablation` | 119 | `Arithmetic` | +0.08% | **+0.02%** | `DriftHalt (1 cases)` | **`DriftHalt`** |
| `MultilabelMarginLoss` / `narrow_sentinel_ablation` | 119 | `GeometricMean` | +0.08% | **+2.70%** | `DriftHalt (1 cases)` | **`DriftHalt`** |
| `MultilabelMarginLoss` / `tiny_gm_direct_loss` | 119 | `Arithmetic` | +0.13% | **+0.10%** | `Regress (16 cases)` | **`Revert`** |
| `MultilabelMarginLoss` / `tiny_gm_direct_loss` | 119 | `GeometricMean` | +0.13% | **+0.33%** | `Regress (16 cases)` | **`Revert`** |
| `MultilabelMarginLoss` / `tiny_gm_direct_mask` | 119 | `Arithmetic` | +0.77% | **+0.54%** | `DriftHalt (1 cases)` | **`DriftHalt`** |
| `MultilabelMarginLoss` / `tiny_gm_direct_mask` | 119 | `GeometricMean` | +0.77% | **+3.75%** | `DriftHalt (1 cases)` | **`DriftHalt`** |
| `SyncBatchNormGatherStats` / `double_buffer_true_overlap` | 64 | `Arithmetic` | +16.05% | **+15.70%** | `Regress (1 cases)` | **`Revert`** |
| `SyncBatchNormGatherStats` / `double_buffer_true_overlap` | 64 | `GeometricMean` | +16.05% | **+13.10%** | `Regress (1 cases)` | **`Revert`** |
| `StridedSliceGrad` / `baremetal_cce_simple_and_crop` | 48 | `Arithmetic` | +8.05% | **+7.56%** | `NoGain` | **`Revert`** |
| `StridedSliceGrad` / `baremetal_cce_simple_and_crop` | 48 | `GeometricMean` | +8.05% | **+8.28%** | `NoGain` | **`Revert`** |

### Key Findings (Uniform Un-Tuned Strict Defaults)
1. **17,000× scale hijacking exposed**: On `MultilabelMarginLoss` (1.7 μs–29.2 ms), arithmetic weighting yields only `+0.02%` to `+0.54%` conservative gain vs. `+0.33%` to `+3.75%` under `GeometricMean`.
2. **Multi-case regressions caught**: `mlml_medium_batch` (32 cases > 2%), `mlml_tiny_direct_loss` (16 cases > 2%), and even historically promoted `sbng_double_buffer` (1 case > 2%: `case_001_2us`, `A1=2.42`, `B=2.44`, `A2=2.38 μs`, `-2.52%` vs conservative `min(A1, A2)`) are flagged and reverted.
3. **A1→A2 control drift tripped circuit breaker**: `mlml_narrow_ablation` (`case_113_14us`) and `mlml_tiny_direct_mask` (`case_004_29us`) exceed `max_drift_ratio=10%` and halt cleanly as `DriftHalt`.
4. **Sub-noise-floor microsecond jitter blocked**: `StridedSliceGrad` (`baremetal_cce_simple_and_crop`) improves `+8.28%` (`0.190 μs`) in `GeometricMean`, yet falls below the strict `2×MAD` noise threshold (`0.358 μs`) and returns `NoGain / Revert` without loosening defaults.

## 2. Leak-Free 3-Zone Non-Inferiority Holdout Gate (`SyncBatchNormGatherStats`: 54 Dev + 10 Private Holdout)

Splitting the 64 real `SyncBatchNormGatherStats` cases evenly into **54 dev + 10 private holdout** under the exact same strict defaults (`noise_multiplier=2.0`, `max_regression_ratio=0.02`, `min_rel_gain=0.02`, `min_guard_weight_fraction=0.20`, `scoring_mode=GeometricMean`) demonstrates the v0.5.1 **3-zone pooled-control non-inferiority Bootstrap CI** refusing to hard-reject a high-noise 2 μs boundary case:

| Metric | Value |
|---|---|
| Dev suite / Private holdout split | `54` dev (`guard_share=24.07%`) / **`10` private holdout** |
| Dev evaluation outcome | `+13.40%` → **`PendingHoldout`** |
| Holdout attempt 1 verdict | **`Retest`** (`UncertainBoundary`) → **`PendingHoldout`** |
| 1-sample perturbation stability (`2.44 → 2.42 μs`) | **`Retest`** (`UncertainBoundary`) — no brittle flip! |
| Holdout attempt 2 (retest exhausted, `max_retests=1`) | **`Reject`** (`UncertainBoundary`) → **`Revert`** |
| Pinned holdout `suite_hash` | `35a7bb763cf9f31d...` |
| Holdout `case_id`s leaked into MCP output or WAL | **`0`** (verified byte-exact!) |
| Archived WAL events (`artifacts/session.wal.jsonl`) | `10` |

## 3. Runtime `EnvironmentFingerprint` Drift Incident Replay

Replaying the anonymized historical `STATE_DRIFT` record (mismatched `hardware`, `toolchain`, `runner_sha256`, and `extra.fixtures`) produced:
- **Final decision**: **`EnvironmentDrift`**
- **Session halt kind**: **`EnvironmentDrift`**
- **Locked tracks**: **`[]`** (tracks remain unlocked because the fault is environmental, not algorithmic!)
- **Changed fields**: `hardware: Ascend910B3-node-a-slot1 -> Ascend910B3-node-a-slot2, toolchain: clang-15.0.5/cann-redacted-v1 -> clang-15.0.5/cann-redacted-v2, runner_sha256: sanitized-runner-profile-a -> sanitized-runner-profile-b, extra.fixtures: rev-a -> rev-b`

## Reproducibility

```bash
bash benchmarks/npu_replay_case_study/run_npu_replay.sh
```

Archived outputs: `artifacts/summary.json`, `artifacts/session.wal.jsonl`, `artifacts/report.md`.
