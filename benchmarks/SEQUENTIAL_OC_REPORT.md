# EvalLoop v0.6.1 — Always-Valid Sequential Testing Operating-Characteristic Report

> **Reproducibility**: Generated directly by `scripts/benchmark_sequential_oc.py` invoking the real compiled native **`evalloop mcp`** stdio binary (`evalloop_evaluate_sequential`, default `null_model=zero_median_sign`, zero Python simulation of EvalLoop logic).
> **Design**: **400** independent synthetic sessions per regime (**3,200** total sessions), continuous peeking every 2 blocks (`4..40`) or every 20 questions (`40..500`), `alpha=0.05`, `futility_beta=0.05`, fixed seeds `20270601+` · **Wall Time**: `7.43s`.

## Results

| Regime | Promote | Regress | Futility | Two-Sided FPR / TPR | Naive Continuous-Peek t-test FPR | Mean Stop `N` / Max `N` | Compute Saved |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gaussian Null (0%, σ=2.0, N=40) | 0.25% | 0.00% | 0.0% | **FPR 0.25%** (1/400) | 23.8% | `39.9` / `40` | **0.2%** |
| Heavy-Tail Cauchy Null (0%, N=40) | 0.50% | 0.50% | 0.0% | **FPR 1.00%** (4/400) | 9.5% | `39.8` / `40` | **0.6%** |
| Skewed Zero-Median Null `D` (E[D]=0, Med=0, N=40) | 1.00% | 1.25% | 0.0% | **FPR 2.25%** (9/400) | 93.0% | `39.5` / `40` | **1.3%** |
| Skewed Zero-Median Mirror `-D` (N=40) | 0.75% | 1.50% | 0.0% | **FPR 2.25%** (9/400) | 92.5% | `39.4` / `40` | **1.4%** |
| Strong +10% Speedup (σ=3.0, N=40) | 100.00% | 0.00% | 0.0% | **TPR 100.0%** | — | `8.2` / `40` | **79.5%** |
| Null vs min_rel_gain=5% Futility (N=40) | 0.00% | 0.00% | 99.5% | FPR 0.00% · Fut 99.5% | 26.2% | `8.0` / `40` | **80.0%** |
| True +5% vs min_rel_gain=5% Guard (N=40) | 80.00% | 0.00% | 1.8% | False-Fut **1.75%** (7/400) · TPR 80.0% | — | `16.5` / `40` | **58.8%** |
| Paired Binary LLM Stream (+6pp, N=500) | 66.00% | 0.00% | 0.0% | **TPR 66.0%** | — | `360.0` / `500` | **28.0%** |

### Scope & Key Findings
- **Strict anytime-valid Type-I error control (`<= 5%`) across ALL zero-median distributions**: Default `null_model=zero_median_sign` uses exact sign betting (`sign(d_i)`), eliminating the symmetry assumption required by magnitude-compressed martingales. Both skewed zero-median `D` (`49% +1, 2% 0, 48% -0.01, 1% -48.52`) and its mirror `-D` stay strictly below `alpha=0.05` (whereas v0.6.0's `symmetric_difference` transform reached ~51% false early stopping on `D`/`-D`).
- **Explicit assumption boundary**: `zero_median_sign` tests the **zero-median** null (`P(D > 0) = P(D < 0)`), NOT asymmetric zero-mean distributions whose median is strictly non-zero (e.g. `P(+1)=0.90, P(-9)=0.10`). Opt-in `null_model=symmetric_difference` is valid only for conditionally symmetric paired differences around `0`.
- **Evidence class**: These operating-characteristic curves are controlled synthetic Monte Carlo simulations validating statistical guarantees; real-workload evidence lives in `benchmarks/real_case_study/`, `benchmarks/external_moonbitlang_x/`, and `benchmarks/npu_replay_case_study/`.
