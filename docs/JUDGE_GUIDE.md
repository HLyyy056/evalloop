# EvalLoop v0.3.0 — 评委 2 分钟架构、统计口径与量化收益导览 (Judge Guide)

> **在线零后端交互工作台**：[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)  
> **1,000 场量化收益报告**：[benchmarks/IMPACT_REPORT.md](../benchmarks/IMPACT_REPORT.md)  
> **mooncakes.io 包主页**：[https://mooncakes.io/docs/HLyyy056/evalloop](https://mooncakes.io/docs/HLyyy056/evalloop)  
> **GitHub 仓库**：[https://github.com/HLyyy056/evalloop](https://github.com/HLyyy056/evalloop)

---

## 1. 一句话定位

**EvalLoop** 是一个 **100% 纯 MoonBit 1.0、零外部运行时依赖、完全领域无关** 的 AI Agent 科学实验闭环引擎。无论 AI Agent 正在优化 **SQL 查询计划、微服务吞吐、CLI/编译器算法、大模型 Prompt/Agent 逐题通过率，还是异构 GPU/NPU 多 Shape 算子**，EvalLoop 都为其提供同一套经 Python SciPy 验证的抗噪声统计裁决、强类型假设门禁、跨进程并发安全的崩溃恢复账本、经验知识库、实时命令行交错压测器（`exec-aba`）与 15 工具标准 MCP Server。

---

## 2. 1,000 场真实 Native 蒙特卡洛对照实验摘要

直接调用编译后的 Native `evalloop` 二进制实跑 **1,000 场会话**（详见 [benchmarks/IMPACT_REPORT.md](../benchmarks/IMPACT_REPORT.md)）：

| 压力场景（每场景 200 场） | 核心指标 | 朴素均值贪心 | 简单中位数 | **EvalLoop v0.3.0** |
|---|---|---:|---:|---:|
| **纯噪声零收益（8 轮）** | 会话假阳性率 FPR (↓) | 89.5% | 91.0% | **0.5%** |
| **热漂移 + AR(1) 自相关** | 漂移假阳性率 FPR (↓) | 98.5% | 98.5% | **0.0%** (A-B-A & ABBA) |
| **重尾尖刺（8% 6× 尖刺）** | 零收益 FPR (↓) / 真 +10% TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0% / 86.0%** |
| **护栏退化陷阱（含篡改攻击）** | 护栏退化拦截率 (↑) | 0.0% | 0.0% | **100.0%** |
| **10 轮完整 Agent 闭环** | 节省预算 (↑) / 总误晋升数 (↓) | 0.0% / 163 | 0.0% / 186 | **40.0% / 0** |

---

## 3. 关键统计口径与工程不变量（均有单测、QuickCheck 与 E2E 守卫）

| 不变量 / 统计口径 | 精确定义 | 自动化验证方式 |
|---|---|---|
| **分层三窗口保守 Bootstrap** | 对 `(A1*, B*, A2*)` 分层重采样并计算与裁决完全一致的保守估计量 `signed_gain(conservative(A1*, A2*), B*)` | QuickCheck 验证点估计严格等于 `abs_gain`，消除符号矛盾 |
| **精确 $O((n+m)\log(n+m)\log R)$ Hodges-Lehmann** | 单调 IEEE-754 位序二分 + 双指针计数，跨越 20,000 对无近似切换断层 | QuickCheck + 22,500 对与 NumPy 暴力中位数 `1e-11` 对拍 |
| **套件级分层加权 Bootstrap + Holm-Bonferroni** | 严格显著性同时要求加权套件 Bootstrap 下界 `> 0` 且 Primary 经 Holm-Bonferroni 校正显著 | 对抗单测验证 `w=1` 显著 + `w=99` 高噪必判 `NoGain` |
| **会话级 Alpha-Spending + 自相关修正** | 有限预算几何消耗 $\sum \alpha_k = \alpha_{\text{budget}}$ 控制 FWER；`autocorr_lag1 > 0.35` 自动告警并膨胀噪声门槛 | 单元测试 + 1,000 场蒙特卡洛 FPR 实测（0.5%） |
| **ABBA 交错区组 & 配对二元 McNemar** | `evaluate_interleaved_blocks`（精确/渐近 Wilcoxon）消除热漂移；`evaluate_paired_binary`（精确 McNemar + Newcombe-Wilson CI）支持 LLM 逐题评测 | `scipy.stats.wilcoxon` & `scipy.stats.binomtest` 精确对拍至 `1e-9` |
| **冻结协议 + 先校验后扣费 (P0-1 / P0-5)** | 拒绝未知/重复/缺失用例，强制注入冻结的 `weight`/`role`/`max_regression_ratio` 与 `min_expected_rel_gain` 证伪；任何非法输入零扣费、不改状态 | 对抗性单测验证篡改护栏、伪造 `job_id` 与非法样本均零副作用 |
| **跨轮环境漂移链式归一化 (P0-3)** | 累乘局部相对收益 `compounded_gain_factor`，记录 `last_env_shift_ratio`，确保合法晋升后有效 `best_metric` 严格单调变优 | QuickCheck 随机 `[0.7x, 1.8x]` 环境整体偏移属性测试 |
| **跨进程并发安全 & 本地 WAL 完整性 (P0-2)** | 原子目录锁 `.evalloop.lock` + 严格读写分离（只读 MCP 绝不重写 WAL）；本地 SHA-256 哈希链与配置指纹校验用于防意外损坏与离线审计完整性（区分尾部撕裂与完整记录哈希断裂） | 多进程并发 E2E（常驻 MCP + 并发 CLI 提案 + `ping`/`get_status` 零丢账） |

---

## 4. 一键复现全套验收命令

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/benchmark_eval_impact.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```
