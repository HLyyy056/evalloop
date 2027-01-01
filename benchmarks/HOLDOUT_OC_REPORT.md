# EvalLoop v0.5.1 — Private Holdout Gate Operating-Characteristic Report

> **Reproducibility**: Generated directly by `scripts/benchmark_holdout_oc.py` invoking the real compiled native **`evalloop mcp`** stdio binary (**zero Python simulation** of EvalLoop logic).
> **Design**: **400** independent sessions per regime (**3,200** total sessions), `K=10` private holdout cases, `max_case_regression_ratio=2.0%`, `max_aggregate_regression_ratio=1.0%`, `max_retests=1`, `scoring_mode=GeometricMean`, `alpha=0.05`, `bootstrap_resamples=200`, fixed seed `20270101` · **Wall Time**: `12.35s`.

---

## Results (3-Zone Pooled-Control Non-Inferiority Bootstrap CI)

| Holdout Regime (True Candidate Change) | Samples / Window | Noise `sigma` | Pass Rate | Confirmed Reject | Retest-Exhausted Reject | Leaked IDs |
|---|---:|---:|---:|---:|---:|---:|
| 0% change (all 10 cases) | 21 | 0.5% | **100.0%** | 0.0% | 0.0% | `0` |
| 0% change (all 10 cases) | 21 | 1.0% | **100.0%** | 0.0% | 0.0% | `0` |
| 0% change (all 10 cases) | 21 | 2.0% | **22.2%** | 0.0% | 77.8% | `0` |
| 0% change (all 10 cases) | 101 | 2.0% | **100.0%** | 0.0% | 0.0% | `0` |
| -5% speedup (all 10 cases) | 21 | 1.0% | **100.0%** | 0.0% | 0.0% | `0` |
| +5% regression (all 10 cases) | 21 | 1.0% | **0.0%** | 100.0% | 0.0% | `0` |
| +5% regression (1 of 10 cases) | 21 | 1.0% | **0.0%** | 100.0% | 0.0% | `0` |
| +3% regression (all 10 cases) | 21 | 1.0% | **0.0%** | 100.0% | 0.0% | `0` |

### Key Takeaways
- **v0.5.0 false-rejection bug fixed**: Under `0%` change and `sigma=1.0%` (`n=21`), v0.5.0's dispersion-based `noise_floor` rejected **100%** of zero-regression candidates (`0%` pass even at `n=101`). With v0.5.1's pooled-control non-inferiority Bootstrap CI, the uncertainty band shrinks at `O(1/sqrt(n))`, raising `0% / sigma=1.0% / n=21` and `0% / sigma=2.0% / n=101` cleanly near **100% Pass** while keeping `0%` leakage.
- **High regression power preserved**: Clear `+5%` regressions (suite-wide and single-case 1-of-10) are rejected cleanly with near-zero false passes.
