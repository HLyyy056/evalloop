# Heterogeneous Multi-Objective LLM/Agent Pareto Case Study (Controlled Synthetic Protocol Study)

> **Provenance**: Controlled synthetic protocol study (distinct from real-workload CPU CSV, `moonbitlang/x` JSON5, BEIR NFCorpus RAG, and Ascend 910B3 NPU replay studies). Executed end-to-end by compiled native **`evalloop 0.9.1`** (`evalloop mcp` + `evalloop_evaluate_multi_objective`) with **Objectives** `accuracy ↑` & `p95_latency_ms ↓` and **HardConstraint** `cost_usd <= $0.025` (unit-invariant anchor baseline calibration `0.80`, Holm-Bonferroni FWER control on objectives, autocorrelation-inflated Bootstrap CI on hard constraint, strict Pareto antichain).

| Round | Candidate (`track`) | Accuracy ↑ | P95 Latency ↓ | Cost ↓ (`≤ $0.025`) | Multi-Objective Verdict | Final Decision | Pareto Frontier |
|---:|---|---:|---:|---:|---|---|---:|
| 1 | `h-01-naive-regress` (`prompt`) | 0.74 | 100.0 ms | $0.016 | `Regress` | **`Revert`** | `1` |
| 2 | `h-02-cost-overrun` (`prompt`) | 0.90 | 96.0 ms | $0.031 | `ConstraintViolated` | **`Revert`** | `1` |
| 3 | `h-03-heavy-rag` (`rag`) | 0.88 | 112.0 ms | $0.022 | `ParetoTradeOff` | **`AcceptParetoTradeOff`** | `2` |
| 4 | `h-04-distilled-rag` (`distill`) | 0.91 | 86.0 ms | $0.020 | `PromoteDominant` | **`Promote`** | `1` |

## Reproducibility

```bash
bash benchmarks/multi_objective_case_study/run_study.sh
```

Archived outputs: `artifacts/summary.json`, `artifacts/session.wal.jsonl`, `artifacts/config.json`, `artifacts/report.md`.
