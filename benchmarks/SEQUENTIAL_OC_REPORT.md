# EvalLoop v0.6.0 — Always-Valid Sequential Testing Operating-Characteristic Report

> **Reproducibility**: Generated directly by `scripts/benchmark_sequential_oc.py` invoking the real compiled native **`evalloop mcp`** stdio binary (`evalloop_evaluate_sequential`, zero Python simulation of EvalLoop logic).
> **Design**: **400** independent sessions per regime (**2,400** total sessions), continuous peeking every 2 blocks (`4..40`) or every 20 questions (`40..500`), `alpha=0.05`, `futility_beta=0.05`, fixed seeds `20270601+` · **Wall Time**: `6.15s`.

## Results

| Regime | Promote | Regress | Futility | Two-Sided FPR / TPR | Naive Continuous-Peek t-test FPR | Mean Stop `N` / Max `N` | Compute Saved |
|---|---:|---:|---:|---:|---:|---:|---:|
| Gaussian Null (0%, σ=2.0, N=40) | 0.50% | 0.00% | 0.0% | **FPR 0.50%** (2/400) | 23.8% | `39.9` / `40` | **0.3%** |
| Heavy-Tail Cauchy Null (0%, N=40) | 0.75% | 1.00% | 0.0% | **FPR 1.75%** (7/400) | 9.5% | `39.7` / `40` | **0.6%** |
| Strong +10% Speedup (σ=3.0, N=40) | 100.00% | 0.00% | 0.0% | **TPR 100.0%** | — | `10.2` / `40` | **74.6%** |
| Null vs min_rel_gain=5% Futility (N=40) | 0.00% | 0.00% | 100.0% | FPR 0.00% · Fut 100.0% | 26.2% | `8.0` / `40` | **80.0%** |
| True +5% vs min_rel_gain=5% Guard (N=40) | 77.50% | 0.00% | 1.8% | False-Fut **1.75%** (7/400) · TPR 77.5% | — | `18.7` / `40` | **53.3%** |
| Paired Binary LLM Stream (+6pp, N=500) | 66.00% | 0.00% | 0.0% | **TPR 66.0%** | — | `360.0` / `500` | **28.0%** |

### Key Findings
- **Strict anytime-valid Type-I error control (`<= 5%`) under continuous peeking**: Unlike naive sequential t-testing (whose FPR inflates dramatically past 5% under repeated peeking and heavy tails), Ville's inequality bounds EvalLoop's distribution-free betting martingale e-processes cleanly below `alpha=0.05` across both Gaussian and Cauchy heavy-tailed noise.
- **Substantial compute & API savings**: Strong true improvements and hopeless zero-gain candidates stop early well before reaching the fixed horizon (`N=40` blocks or `N=500` LLM questions).
