# EvalLoop v0.4.0 — 1,000-Session Monte Carlo Quantitative Impact Report

> **Reproducibility**: Generated directly by `scripts/benchmark_eval_impact.py` invoking the compiled native MoonBit binary (`evalloop mcp`, zero Python simulation of EvalLoop logic).
> **Total Sessions**: **1,000** (200 sessions × 5 stress regimes) · **Wall Time**: `1.15s` · **Seed**: `202612`.

---

## Executive Comparison Table

| Benchmark Regime (200 Sessions Each) | Key Metric | Naive Mean Greedy | Simple Median Script | **EvalLoop v0.4.0** |
|---|---|---:|---:|---:|
| **1. Pure Null Noise** (0% true gain, 8 rounds/session) | Session False Positive Rate (FPR ↓) | 89.5% | 91.0% | **0.5%** |
| **1. Pure Null Noise** | Avg False Promotions / Session (↓) | 2.11 | 2.35 | **0.005** |
| **2. Thermal / Temporal Drift + AR(1)** (identical sequence, 0% gain) | Drift False Positive Rate (FPR ↓) | 99.5% | 98.5% | **0.0%** (A-B-A, 0/200) / **0.0%** (ABBA, 0/200) |
| **3. Heavy-Tail Outlier Spikes** (8% 6× latency stalls) | Null FPR (↓) / True +10% TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0% / 86.0%** |
| **4. Guard-Case Regression Traps** (+12% Primary, -8% Guard) | Guard Regression Interception Rate (↑) | 0.0% | 0.0% | **100.0%** |
| **5. Full 10-Proposal Agent Loop** (Wins + Dups + Dead Track) | True Positive Detection Rate (TPR ↑) | 100.0% | 100.0% | **95.3%** |
| **5. Full 10-Proposal Agent Loop** | Candidate Build/Eval Rounds Reduced (↑) | 0.0% (2,000 rounds) | 0.0% (2,000 rounds) | **40.0%** (1,200 / 2,000 rounds) |
| **5. Full 10-Proposal Agent Loop** | Total Sample Executions vs Naive (incl. A2 & calibration) | 24,000 (0.0%) | 24,000 (0.0%) | **22,800** (5.0% net; 10.0% excl. cal) |
| **5. Full 10-Proposal Agent Loop** | Net Optimal Speedup Retention (↑) | 100.0% | 100.0% | **95.7%** |
| **5. Full 10-Proposal Agent Loop** | Total False Promotions Across 200 Sessions (↓) | 163 | 186 | **0** (0 observed in 200 runs) |

> **Statistical Note**: Entries showing `0.0%` (`0/200`) report that **no false promotions were observed in this 200-session synthetic run** under seed `202612` — they do not claim absolute zero false-positive risk across arbitrary production noise distributions.

---

## Detailed Regime Analysis

### 1. Multi-Round Multiple-Testing Control (Pure Null Noise)
- **Setup**: Each session evaluates 8 consecutive zero-effect candidates (`N(100, 3²)` ms, 6 samples per window).
- **Finding**: Without sequential multiple-testing control, Naive Mean suffers **89.5%** session-level FPR (2.11 false promotions/session) and Simple Median still suffers **91.0%** FPR. EvalLoop v0.4.0's **2× Consistent MAD noise floor + 3-window conservative Bootstrap CI + session-level geometric Alpha-Spending (`sum(alpha_k) = 0.05`)** reduces session-level FPR to **0.5%**.

### 2. Correlated Temporal Drift & Counterbalanced ABBA Design (Shared AR(1) + Drift Sequence)
- **Setup**: Zero true speedup under monotonic machine cooling (`-0.55` to `-0.75 ms/sample`) combined with lag-1 AR(1) autocorrelation ($\rho = 0.75$). Crucially, Naive, Median, EvalLoop A-B-A (`seq[0:6], seq[6:12], seq[12:18]`), and EvalLoop counterbalanced 8-block ABBA (`(seq[2k], seq[2k+1])` for `k=0..7`) are all evaluated on the **exact same noise realization** for an apples-to-apples comparison.
- **Finding**: Sequential mean/median comparisons are fooled in **99.5%** / **98.5%** of sessions. EvalLoop flagged drift or autocorrelation in **99.5%** of sessions; across these 200 sessions, **no false promotions were observed** for either A-B-A (0/200, 0.0%) or counterbalanced ABBA Wilcoxon with execution-order bias gating (0/200, 0.0%).

### 3. Heavy-Tail GC / Network Outlier Resilience
- **Setup**: 8% probability of `+400..700 ms` tail spikes on every observation; half pure null (`0%`), half true `+10%` speedup.
- **Finding**: Mean-based decisions collapse under heavy tails (FPR **33.0%**, TPR only **62.0%**). EvalLoop v0.4.0 holds FPR at **0.0%** while achieving **86.0%** TPR.

### 4. Adversarial Frozen Guardrail Enforcement
- **Setup**: Primary (`weight=0.8`) accelerates `+12%` while Guard (`weight=0.2`) regresses `-8%` (net weighted latency improves `+8%`); caller even attempts to tamper incoming payload weights (`0.99/0.01`) and relax `max_regression_ratio` to `0.30`.
- **Finding**: Weighted mean and median block **0.0%** of regressions. EvalLoop v0.4.0 injects the frozen `ExperimentConfig.cases` protocol server-side and intercepts **100.0%** of guard regressions (`statistical_verdict=Regress`, `final_decision=Revert`).

### 5. End-to-End Agent Optimization Loop Efficiency (Rounds vs Total Samples)
- **Setup**: 10 proposals per session combining 3 true `-9%` wins, 2 near-duplicate bucket tweaks, 1 exact duplicate patch fingerprint, and 4 proposals on a dead-end track.
- **Finding**:
  - **Candidate Build/Deploy/Eval Rounds**: EvalLoop's `AdmissionGate` (step-16 parameter bucketing + SHA-256 fingerprint dedup + 2-strike `TrackLock`) reduces evaluated candidate rounds by **40.0%** (`1,200` vs `2,000` rounds), directly eliminating 40% of compilation/deployment/harness setup cycles.
  - **Total Sample Executions (Honest Overhead Accounting)**: Because A-B-A runs 3 windows (`18` samples/round) instead of Naive's 2 windows (`12` samples/round) plus `6` initial calibration samples/session, total sample executions are `22,800` vs `24,000` (**5.0%** net sample savings including calibration, or **10.0%** across candidate rounds). In workloads where compilation/container startup dominates runtime, end-to-end wall-clock savings track the **40.0%** round reduction; in pure microbenchmarks with zero build cost, net sample reduction is **5.0%** — while cutting false promotions from **163** down to **0** and retaining **95.7%** of optimal cumulative speedup.

---

## Re-Running This Benchmark

```bash
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/benchmark_eval_impact.py \
  --binary _build/native/release/build/cmd/evalloop/evalloop.exe \
  --sessions-per-scenario 200 \
  --out benchmarks/IMPACT_REPORT.md
```
