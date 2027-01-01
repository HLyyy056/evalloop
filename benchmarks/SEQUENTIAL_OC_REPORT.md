# EvalLoop v0.7.2 — Always-Valid Sequential Testing Operating-Characteristic Report

> **Reproducibility**: Generated directly by `scripts/benchmark_sequential_oc.py` invoking the real compiled native **`evalloop mcp`** stdio binary (`evalloop_evaluate_sequential`, default `null_model=zero_median_sign`, zero Python simulation of EvalLoop logic).
> **Design**: **400** independent synthetic sessions per regime (**6,000** total sessions), continuous peeking every 2 blocks (`4..40`) or every 20 questions (`40..500`), `alpha=0.05`, `futility_beta=0.05`, fixed seeds `20270601+` / `20281601+` · **Wall Time**: `12.13s`.

## Results

| Regime | Promote | Regress | Futility | Two-Sided FPR / TPR | Naive Continuous-Peek t-test FPR | Mean Stop `N` / Max `N` | Compute Saved |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gaussian Null (0%, σ=2.0, N=40) | 0.25% | 0.00% | 0.0% | **FPR 0.25%** (1/400) | 23.8% | `39.9` / `40` | **0.2%** |
| Heavy-Tail Cauchy Null (0%, N=40) | 0.50% | 0.50% | 0.0% | **FPR 1.00%** (4/400) | 9.5% | `39.8` / `40` | **0.6%** |
| Skewed Zero-Median Null `D` (E[D]=0, Med=0, N=40) | 0.25% | 0.75% | 0.0% | **FPR 1.00%** (4/400) | 93.0% | `39.7` / `40` | **0.7%** |
| Skewed Zero-Median Mirror `-D` (N=40) | 0.75% | 1.00% | 0.0% | **FPR 1.75%** (7/400) | 92.5% | `39.5` / `40` | **1.3%** |
| Skewed Heavy-Tie Null (50% ties: +1/0/-49, N=40) | 1.25% | 0.00% | 0.0% | **FPR 1.25%** (5/400) | 91.5% | `39.8` / `40` | **0.5%** |
| Skewed Heavy-Tie Mirror (50% ties, N=40) | 0.00% | 0.50% | 0.0% | **FPR 0.50%** (2/400) | 90.0% | `39.9` / `40` | **0.3%** |
| Skewed Very-Heavy-Tie Null (70% ties: +1/0/-29, N=40) | 0.00% | 0.00% | 0.0% | **FPR 0.00%** (0/400) | 85.5% | `40.0` / `40` | **0.0%** |
| Strong +10% Speedup (σ=3.0, N=40) | 100.00% | 0.00% | 0.0% | **TPR 100.0%** | — | `8.2` / `40` | **79.5%** |
| Null vs min_rel_gain=5% Futility (N=40) | 0.00% | 0.00% | 99.5% | FPR 0.00% · Fut 99.5% | 26.2% | `8.0` / `40` | **80.0%** |
| True +5% vs min_rel_gain=5% Guard (N=40) | 80.00% | 0.00% | 1.8% | False-Fut **1.75%** (7/400) · TPR 80.0% | — | `16.5` / `40` | **58.8%** |
| Paired Binary LLM Stream (+6pp, N=500) | 66.00% | 0.00% | 0.0% | **TPR 66.0%** | — | `360.0` / `500` | **28.0%** |

## Serial-Dependence Applicability Boundary (Stationary Gaussian AR(1) Null, Marginal N(0, 1))

When adjacent blocks are positively correlated (`d_t = rho * d_{t-1} + sqrt(1 - rho^2) * e_t`), the conditional zero-median assumption `P(D_t > 0 | F_{t-1}) <= 1/2` is violated even though every marginal distribution has median `0`. The table below documents early-stop trigger inflation alongside `dependence_warning` (`n >= 10 && r1 > max(0.25, 1.96 / sqrt(n))`):

| AR(1) `rho` | Promote | Regress | Two-Sided Early-Stop | `dependence_warning` (any checkpoint) | Flagged at Stop |
|---:|---:|---:|---:|---:|---:|
| `0.00` | 1.25% | 0.50% | 1.75% (7/400) | 2.5% (10/400) | 0.0% |
| `0.25` | 1.25% | 3.00% | 4.25% (17/400) | 29.0% (116/400) | 5.9% |
| `0.50` | 8.75% | 9.50% | 18.25% (73/400) | 68.8% (275/400) | 16.4% |
| `0.80` | 28.00% | 26.75% | 54.75% (219/400) | 64.5% (258/400) | 35.2% |

### Scope & Key Findings
- **Strict anytime-valid Type-I error control (`<= 5%`) across ALL discrete & continuous zero-median distributions (including 50%–70% ties)**: Default `null_model=zero_median_sign` uses separate **directional** sign martingales (`d > 0 -> +1, else -1` for superiority; `d < 0 -> +1, else -1` for regression), matching the exact discrete median definition (`P(D > 0) <= 1/2` and `P(D < 0) <= 1/2`). Both skewed 2%-tie `D`/`-D` and heavy-tie 50%/70% distributions stay strictly below `alpha=0.05` (whereas `v0.6.1` mapped ties to `0`, reaching `99.9%` early-promotion trigger rate on the 50%-tie skewed synthetic distribution).
- **Conditional independence & serial-dependence boundary**: Per Howard & Ramdas (arXiv:1906.09712), the martingale guarantee requires `P(D_t > 0 | F_{t-1}) <= 1/2` (and analogously for regression); IID independent sampling units suffice. Under strong positive AR(1) correlation (e.g., shared cache, batch, or sustained thermal/load drift), the table above shows early-stop rates inflating past `alpha=0.05` (not a counterexample when assumptions hold, but a concrete usage boundary). EvalLoop emits `diff_autocorr_lag1`, `dependence_warning`, and `assumption_note` so callers know to pair early stops with an independent confirmation run.
- **Explicit assumption boundary**: `zero_median_sign` tests the directional **zero-median** null (`P(D > 0) <= 1/2` and `P(D < 0) <= 1/2`), NOT asymmetric zero-mean distributions whose median is strictly non-zero (e.g. `P(+1)=0.90, P(-9)=0.10`). Opt-in `null_model=symmetric_difference` is valid only for conditionally symmetric paired differences around `0`.
- **Evidence class**: These operating-characteristic curves are controlled synthetic Monte Carlo simulations validating statistical guarantees and applicability boundaries (trigger rates on synthetic distributions must not be conflated with production false-promotion rates); real-workload evidence lives in `benchmarks/real_case_study/`, `benchmarks/external_moonbitlang_x/`, and `benchmarks/npu_replay_case_study/`.
