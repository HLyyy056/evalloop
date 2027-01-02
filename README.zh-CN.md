# EvalLoop — 纯 MoonBit 1.0 通用 AI 科学实验与抗噪声决策引擎

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

[English](README.mbt.md) | **简体中文** | [**10 分钟上手指南**](docs/QUICKSTART_10MIN.md) | [**在线交互工作台（GitHub Pages）**](https://hlyyy056.github.io/evalloop/) | [**1,000 场量化收益报告**](benchmarks/IMPACT_REPORT.md) | [**真实 MoonBit 案例**](benchmarks/real_case_study/CASE_STUDY.md) | [**评委 2 分钟导览**](docs/JUDGE_GUIDE.md) | [**mooncakes.io 文档页**](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop**（模块名：`HLyyy056/evalloop`，`v0.9.3`，MIT 协议）是一个基于 **纯 MoonBit 1.0** 从零打造的**完全领域无关**通用 AI Agent 科学实验闭环引擎，提供 **引擎/WAL 级数据集与评测器 `SessionProvenance`、候选制品 `ArtifactDigest` 哈希链强绑定、运行期输入防漂移校验、交接包清单一致性与真实 `verification_scope` / `artifact_verification_origins` 审计、原子清单与 WAL 受控重建 `repair_manifest()` 及跨机便携独立核验（`evalloop verify-provenance` / `evalloop_verify_provenance` / `export_bundle()` + `verify_bundle()`）**，并附带 **零外部依赖的四要素通用 Python SDK**（[sdk/python/README.md](sdk/python/README.md)：`EvalLoop(baseline, evaluate, objectives, constraints)`，10 分钟接入指南见 [docs/QUICKSTART_10MIN.md](docs/QUICKSTART_10MIN.md)）。平等适用于 **Web/微服务性能优化、SQL/数据库调优、CLI/编译器/算法优化、大模型 Prompt/Agent 逐题评测、RAG 检索质量/延迟/索引体积联合优化、超参搜索以及异构 GPU/NPU 算子调优** 等一切可量化迭代场景。

> **工程起源**：EvalLoop 提炼自高强度异构 NPU/GPU 算子自动调优实战——我们在真机闭环中反复踩过“机器热降频制造假提速、单点加速却拖垮边界 Shape、Agent 在死胡同轨道上盲目微调耗尽编译预算”等真实痛点，最终将整套防作弊统计与实验治理体系抽象为纯 MoonBit 1.0 零依赖通用基础设施。开箱即用的 Claude Code / Cursor / Antigravity Agent 指令模板见 [examples/agent_mcp_prompt.md](examples/agent_mcp_prompt.md)。

同一套零外部运行时依赖的纯 MoonBit 源码支持 **双形态运行**：
1. **Native CLI & Stdio MCP Server**：原生可执行文件，内置跨进程锁 + 活租约（`.evalloop.lease.json` 含执行器 `runner_owner` 互斥锁 + 无 WAL 改写主动续租 `evalloop heartbeat`）保护的 `--run-dir` 原子化生命周期、**随时有效序贯早停 e-values（`evalloop sequential`，默认含平局安全的方向性 `zero_median_sign` 与 `confirmation_recommended` 早停确认提示，见 [6,000 场工作特性报告](benchmarks/SEQUENTIAL_OC_REPORT.md)）**、**冻结跨阶段统计协议的统一多模态异构多目标引擎（`evalloop eval-multi-objective`，显式 `MetricSpec.modality` + `sample_unit` 与旧配置 TOFU 绑定、旧无类型 WAL 保护、`DeterministicScalar` 预热豁免，联合二元配对精确 McNemar + 连续 A-B-A + 标量 `n>=1` `Max/Min/Sum` 与置换不变 `neumaier_sorted_sum`，见 [真实 BEIR NFCorpus RAG 三结局案例](benchmarks/real_rag_case_study/CASE_STUDY.md) 与 [受控合成协议案例](benchmarks/multi_objective_case_study/CASE_STUDY.md)）** 与统一异构私有留出验收（`evalloop holdout --multi-objective`）、**原生二元配对状态机（`evalloop eval-paired-binary`）**、**5 套零配置模板（`evalloop init --preset`，含 `rag-eval`）**、**可复用 GitHub Action（`action.yml`，支持 `fail-on-drift`）**、带原始字节 `--check-stdout-match`/`--verify-cmd` 三态正确性校验及 `--env-file`/逐次候选隔离 `--mechanisms` 读取的 **`evalloop exec-aba`**、实验前样本量规划器 **`evalloop plan`**、防泄漏三态非劣效性私有留出验收门禁 **`evalloop holdout`**（详见 [3,200 场留出集工作特性报告](benchmarks/HOLDOUT_OC_REPORT.md)），以及 **24 工具标准 JSON-RPC 2.0 MCP Server**（含只读 `evalloop_verify_provenance` 与原生 CLI `evalloop verify-provenance`）；
2. **中英双语离线交互工作台（GitHub Pages）**：访问 **[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)** 或双击 [docs/index.html](docs/index.html)，即可零后端体验 **5 大场景交互剧场（含[真实 CPU 实测数据回放：纯 MoonBit CSV 解析器](https://hlyyy056.github.io/evalloop/?scenario=moonbit_csv_real)）**、A-B-A / ABBA / McNemar 统计裁判台、WAL 离线哈希链断电/篡改恢复、经验知识库检索与现场基准数据解析。

### 整体性能提升 4.10%，为什么 EvalLoop 仍然回滚？

![EvalLoop v0.9.3 护栏红线回滚工作台](https://raw.githubusercontent.com/HLyyy056/evalloop/main/docs/assets/workbench-guard-veto.png)

> *如[在线工作台 SQL 场景第 5 步](https://hlyyy056.github.io/evalloop/?step=5)所示：主用例 `olap_skew_join` 提速 +5.88%（带动整体加权延迟改善 +4.10%），但护栏用例 `oltp_point_lookup` 退化 -6.50%，直接越过冻结的 `40.80 ms`（2.0%）红线。EvalLoop 当场回滚该候选、保留 `best-1`，并自动封锁连败的 `join_algo` 轨道以引导下一轮换轨。*

---

## 1,000 场蒙特卡洛量化收益证明（真实 Native 二进制实测）

由 `scripts/benchmark_eval_impact.py` 直接驱动编译后的 Native `evalloop` 二进制运行 **1,000 场完整实验会话**（5 大压力场景 × 200 场，A-B-A 与 ABBA 在**完全同一条 AR(1)+漂移噪声序列**上同台实测，固定种子 `202612`，详见 [benchmarks/IMPACT_REPORT.md](benchmarks/IMPACT_REPORT.md)）：

| 压力场景（每场景 200 场） | 核心评估指标 | 朴素均值贪心 Agent | 简单中位数脚本 | **EvalLoop v0.9.3** |
|---|---|---:|---:|---:|
| **1. 纯噪声零收益**（每场 8 轮） | 会话级假阳性误晋升率 (FPR ↓) | 89.5% | 91.0% | **0.5%**（1/200） |
| **2. 机器热漂移 + AR(1) ($\rho=0.75$)**（同一噪声序列） | 漂移诱发误晋升率 (FPR ↓) | 99.5% | 98.5% | **0.0%**（A-B-A 与 ABBA 本次 200 场均未观察到误晋升） |
| **3. 重尾尖刺异常**（8% 概率 6× 尖刺） | 零收益 FPR (↓) / 真 +10% 检出率 TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0%**（0/100 未观察到）/ **86.0%** |
| **4. 护栏用例退化陷阱**（主 +12%、护栏 -8%，含参数篡改攻击） | 护栏退化拦截率 (↑) | 0.0% | 0.0% | **100.0%** |
| **5. 10 轮完整 Agent 闭环**（真提速 + 重复微调 + 死胡同轨道） | 候选构建/评测轮次减少比例 (↑) | 0.0%（2,000 轮） | 0.0%（2,000 轮） | **40.0%**（1,200 / 2,000 轮） |
| **5. 10 轮完整 Agent 闭环** | 总采样执行次数（含 A2 复核与基线标定） | 24,000（0.0%） | 24,000（0.0%） | **22,800**（净省 5.0%；不含标定省 10.0%） |
| **5. 10 轮完整 Agent 闭环** | 总误晋升次数 (↓) / 真提速检出率 TPR (↑) | 163 / 100.0% | 186 / 100.0% | **0（本次 200 场未观察到） / 95.3%** |

> *统计口径说明：表中 `0.0%`（`0/200` 或 `0/100`）仅表示在固定种子 `202612` 的本次 200 场合成实验条件下未观察到误晋升，并不意味着在所有任意生产噪声分布下绝对零风险。*

---

## 一键复现的真实 MoonBit 性能优化案例（`benchmarks/real_case_study/`）

用仓库真实编译的 `evalloop exec-aba --order abba --blocks 10 --check-stdout-match --run-dir ...` 对一个真实纯 MoonBit 240,000 行遥测 CSV 解析热点执行端到端优化（保留实测 WAL [session.wal.jsonl](benchmarks/real_case_study/artifacts/session.wal.jsonl)、报告 [report.md](benchmarks/real_case_study/artifacts/report.md) 与 [CASE_STUDY.md](benchmarks/real_case_study/CASE_STUDY.md)，支持在[在线工作台第 5 剧场直接回放](https://hlyyy056.github.io/evalloop/?scenario=moonbit_csv_real)，执行 `bash benchmarks/real_case_study/run_case_study.sh` 即可本机一键复现；注：`+86.86%` 加速来自零分配单遍扫描算法本身，EvalLoop 负责防错算、拒噪音、封轨引导、证真加速与 WAL 记账）：

| 轮次 | 候选方案（轨道） | 基线 → 候选中位耗时 | ABBA 收益 (`Wilcoxon p`) | Stdout SHA-256 一致性 | 三层统一裁决 (`stat` / `contract` / `final`) |
|---|---|---:|---:|---|---|
| **1** | `h-01-broken-fast` (`quick_hacks`) | 105.44 → 62.25 ms | +40.82% (`0.0020`) | **不匹配**（退出码 0 偷工减料！） | `AccuracyFailed` / `NotApplicable` / **`Revert`** |
| **2** | `h-02-noisy-noop` (`quick_hacks`) | 105.70 → 102.86 ms | +2.51%（未达 3% 门槛） | 完全一致 | `NoGain` / `NotApplicable` / **`Revert`** → **自动封轨** |
| **3** | `h-03-zero-alloc-scan` (`zero_alloc_scanner`) | 107.13 → 14.08 ms | **+86.86%** (`0.0020`) | **完全一致** | `Promote` / `Satisfied` / **`Promote`** → **`GoalReached`** |

### 外部第三方开源实战：优化官方标准库 `moonbitlang/x/json5`（1.70× 加速 · 上游 PR [#438](https://github.com/moonbitlang/x/pull/438)）

直接用已发布的 **`evalloop 0.4.1`**（实时 stdio MCP Server + Native `evalloop exec-aba --check-stdout-match`）驱动多用例（`Primary 70%` + 重度转义/Unicode `Guard 30%`）迭代优化官方 [`moonbitlang/x`](https://github.com/moonbitlang/x)（commit `860c41a`）的 `json5` 解析器，保留完整可复现脚本 `bash benchmarks/external_moonbitlang_x/run_external_study.sh`（固定上游 `860c41a` 现场复跑，结果写入已忽略的 `rerun/`，不覆盖归档）、原始 WAL [session.wal.jsonl](benchmarks/external_moonbitlang_x/artifacts/session.wal.jsonl)、报告 [report.md](benchmarks/external_moonbitlang_x/artifacts/report.md) 与 [CASE_STUDY.md](benchmarks/external_moonbitlang_x/CASE_STUDY.md)，并将最终补丁提交至上游 PR [**`moonbitlang/x#438`**](https://github.com/moonbitlang/x/pull/438)（`wasm`/`wasm-gc`/`js`/`native` 四后端 debug+release 全过 **80/80**，`--deny-warn` 零警告，`pkg.generated.mbti` 零破坏）：

| 阶段 / 对比 | 主用例 (`json5_config_large`, 70%) | 护栏用例 (`json5_escaped_unicode`, 30%) | 精确 `p` / 原始字节 SHA-256 | EvalLoop 裁决 |
|---|---|---|---|---|
| **#1 投机预分配 `StringBuilder(64)`** | 69.05 → 66.36 ms (+3.89%) | 47.58 → 46.11 ms (+3.08%) | 比特一致，未超 2×MAD 噪声门槛 | `NoGain` → **`Revert`** |
| **#2 同桶重试 `sb_capacity=68`** | —（0 次执行） | —（0 次执行） | 命中历史失败桶 `[64, 80)` | **`GateRejected`**（零算力） |
| **#3 代理对守卫 + 懒 `StringBuilder` 直扫** | 66.90 → 48.07 ms (+28.14%) | 47.00 → 36.59 ms (+22.13%) | `p=0.000108` · 比特一致 | **`Promote`** (`best-1`) |
| **#4 ASCII `lex_value` + Clinger 精确浮点 + Map 预扩容** | 45.35 → 38.09 ms (+15.99%) | 35.42 → 32.86 ms (+7.21%) | `p=0.000108` · 比特一致 | **`Promote`** (`best-2` · `GoalReached`) |
| **端到端头对头（上游 `860c41a` → 最终补丁）** | **64.64 → 38.05 ms（+41.13% / 1.70×）** | **45.23 → 33.45 ms（+26.04% / 1.35×）** | `p=0.000108` · 完整 `Json.stringify()` SHA-256 比特一致 | 已提上游 PR [**`moonbitlang/x#438`**](https://github.com/moonbitlang/x/pull/438) |

- **外部开源 Python 仓库洁净室接入基准（[`benchmarks/external_python_onboarding/CASE_STUDY.md`](benchmarks/external_python_onboarding/CASE_STUDY.md)，`hukkin/tomli` MIT，作者执行的洁净室集成基准，非外部人类用户实验）**：零修改 EvalLoop 内核，用 **48 行独立适配代码**（`43` 行非空/非注释，CI 强制 `< 50` 行）接入未修改上游 `hukkin/tomli`（commit `43a86ade...`），明确分离上游 BurntSushi 正确性套件（`228` valid + `516` invalid TOML）、开发计时（`benchmark/data.toml`）与 **独立 6 文件不重叠留出计时语料（`holdout_corpus/*.toml`，开发阶段零打开）**；驱动支持留出 `Retest` 自动预算内复测且先落盘 WAL/报告，WAL 完整绑定上游源码/测试/语料摘要与迭代参数，演练双环境交接与清单修复（`export_bundle()` 同步拦截含已回退候选的制品篡改），并由 12 项确定性 CI 门禁 [`scripts/check_onboarding_and_export_contract.py`](scripts/check_onboarding_and_export_contract.py) 与 25 项交接门禁 [`scripts/check_bundle_handoff_and_scope.py`](scripts/check_bundle_handoff_and_scope.py) 全覆盖。
- **引擎/WAL 级溯源强绑定、运行期输入防漂移与清单受控重建（`ledger/governance.mbt` + `evalloop verify-provenance` + 第 24 工具 `evalloop_verify_provenance` + [check_provenance_contract.py](scripts/check_provenance_contract.py) 15/15 + [check_live_inputs_and_manifest_recovery.py](scripts/check_live_inputs_and_manifest_recovery.py) 26/26 + [check_bundle_handoff_and_scope.py](scripts/check_bundle_handoff_and_scope.py) 25/25 + [sdk_cross_machine_demo.py](examples/sdk_cross_machine_demo.py)）**：在 WAL 创世 `SessionInit` 配置哈希中固化不可变 `SessionProvenance`（数据集与评测器 SHA-256），并在 `BaselineCalibrated`、`ProposalAdmitted`、`PromotionApplied`、`ParetoFrontierUpdated` 事件内嵌候选制品 `ArtifactDigest`；开启 `require_artifact_digests=True`（Python SDK 默认启用）后，每次标定/提案/开发/确认/留出结算均强制校验制品摘要与实时 `dataset_sha256` / `evaluator_sha256`（失败零扣费），彻底杜绝会话中途刷新数据/评测脚本改变胜者或篡改 `sdk_manifest.json` 绕过审计；SDK 内存级保留本地路径（绝不落盘宿主路径）、在所有回调前后自动复核（支持 `input_check_mode="full"|"stat_fast"`）、输出显式 `verification_scope`、使用原子写入保护 `sdk_manifest.json`，并提供严格以 WAL 为唯一权威的 `EvalLoop.repair_manifest()` 受控恢复接口，支持 `Candidate.from_path()`、`SessionProvenanceSpec.from_paths()`、便携验证包 `export_bundle()`/`verify_bundle()` 及纯原生 CLI 独立复验。
- **通用 Python SDK 候选身份强绑定与中断恢复（`sdk/python/evalloop_sdk/` + [check_sdk_identity.py](scripts/check_sdk_identity.py) 23/23 + [sdk_retrieval_demo.py](examples/sdk_retrieval_demo.py) + [sdk_cpu_demo.py](examples/sdk_cpu_demo.py)）**：零第三方依赖直驱原生 `evalloop mcp`，开发者只需提供 `baseline`、`evaluate(ref, cand, split)`、`objectives` 与 `constraints` 四要素；SDK 强制开启 `baseline_snapshot_id` 快照绑定（`ChainedBest` / `FixedBaseline`）、双重校验 `sdk_manifest.json` 与 MoonBit WAL 摘要链杜绝恢复缺胜者回退基线、同名覆写、留出复测换人、原地磁盘篡改及跨进程内容调包，并提供 `verify_provenance()`、`repair_manifest()`、`confirm()`、`retest_holdout()`、`resume_pending()` 与 `cancel_pending()` 完整续跑闭环。
- **真实公开跨领域 RAG 检索实证（`benchmarks/real_rag_case_study/CASE_STUDY.md`，官方 BEIR NFCorpus，v0.9.3 显式模态 + 对照快照强绑定 + 惰性留出 + 独立 A1/B/A2 + 5 档预算含 9.5 MB）**：使用 3,633 篇真实 PubMed 文档、显式 `MetricSpec.modality` + `sample_unit`、`require_baseline_snapshot_id: true`、预承诺预算（`3,000,000` B / `10,000,000` B）、独立 A1→B→A2 批矩阵乘法计时（`batch_sparse_score_ms <= 30 ms`）与精确 `float32` CSR 字节（`doc_csr_bytes`），晋升后自动切换对照快照，彻底消除多轮重复累乘，并列展示全部三类裁决结局：**回退**（紧预算下 `h-01` 超预算 `ConstraintViolated`、`h-02` `NoGain`，留出集未打开）、**晋升**（紧预算 `h-03-bm25-compact` 经惰性 `test.tsv` 留出 `50.46% → 60.06%`、`+47/−16` 晋升；宽预算 `h-01` `60.99%` 晋升；探索性直比 `BM25 → bigrams` 为 `+19/−16`、`p = 0.7359`、索引大 `3.50×`）与**待验收**（事先固定规则的额外公开划分 `qrels/dev.tsv` 319 题：`49.84% → 52.98%`、`+31/−21`，判 `Retest / UncertainBoundary`，0 晋升）。
- **真实 Ascend 910B3 NPU 脱敏回放实证（`benchmarks/npu_replay_case_study/`）**：统一使用未放宽的默认严格门槛回放 6 组真实 21 次重复 A1/B/A2 微秒数据，对比算术/几何平均、复核历史 `< 1%` 边界晋升，在 `SyncBatchNormGatherStats` 上执行 54-dev + 10-private-holdout 三态非劣效性留出验收（高噪 `2 μs` 边界判 `Retest / UncertainBoundary` 且单样本 `2.44 → 2.42 μs` 扰动保持稳定，耗尽 `max_retests=1` 后回滚，零泄漏），并触发 `EnvironmentDrift` 停机。
- **随时有效序贯早停实证（`benchmarks/SEQUENTIAL_OC_REPORT.md`，6,000 场受控合成 Native `evalloop mcp`）**：默认 `null_model=zero_median_sign` 采用方向性符号鞅（优效侧 `d>0 -> +1, else -1`，退化侧 `d<0 -> +1, else -1`），严格对应离散中位数定义（`P(D>0)<=1/2` 且 `P(D<0)<=1/2`），覆盖任意平局与偏态分布；**适用边界**：需满足条件零中位数/独立抽样单位假设（参考 Howard & Ramdas, arXiv:1906.09712），结果内置 `diff_autocorr_lag1`、`dependence_warning`、`confirmation_recommended`（`EarlyStopPromote && (n < 10 || dependence_warning)`）与 `assumption_note`。11 组独立/平局/效能/LLM 基准中高斯零假设 FPR **`0.25%`**、柯西 **`1.00%`**、偏态 `D` **`1.00%`**、镜像 `-D` **`1.75%`**、**`50%` 平局偏态 `1.25%`**（对比朴素 **`91.5%`**）、**`70%` 平局偏态 `0.00%`**，真 +10% 提速 **`100.0%` 检出 / 省 `79.5%` 算力**，无望零收益 **`99.5%` / 省 `80.0%` 算力**，真 +5% 守卫假淘汰率 **`1.75%` / 省 `58.8%` 算力**；新增 4 组 AR(1) 相关性边界基准（`rho=0.00/0.25/0.50/0.80`）：双侧提前判定率 **`1.75%` / `4.25%` / `18.25%` / `54.75%`**（`dependence_warning` 触发率 `2.5%` / `29.0%` / `68.8%` / `64.5%`）。
- **统一多模态异构多目标约束 Pareto、基线硬约束一致性与置换不变 `Sum`（`benchmarks/multi_objective_case_study/CASE_STUDY.md`，受控合成协议研究）**：联合优化 `accuracy ↑` 与 `p95_latency_ms ↓` 并强制约束 `cost_usd <= $0.025`，`HardConstraint` 支持显式 **`constraint_stat`**（`Median` 默认 | `Mean` | `P95` | `P99` | `Max` | `Min` | `Sum`）；基线标定同步执行 `evaluate_hard_constraint`（不可行基线不进入 Pareto 前沿、不触发 `GoalReached`，且回滚/取消/停机绝不伪造可行标志）；`Sum` 使用升序 + Neumaier 补偿求和 `neumaier_sorted_sum` 与 ULP 边界保护（`21×0.01 + 21×0.09 = 2.10` 正反顺序与 `42×0.02 = 0.84` 跨分区一致；严格金额计费建议用整数最小单位 `micro_usd` / `bytes`）；多目标留出验收覆盖 **`1..N` 例**整体非劣效性、拒绝同指标混合连续/二元模态、默认 **TOFU 自动锁定首次 `suite_hash`**（跨 WAL 重载保留）并支持可选 **`manifest_sha256`**；新增第 5 套预设 **`rag-eval`**；`exec-aba --mechanisms` 在 `none`/`error`/`invalid`/`gap` 与 CAS 拒绝路径均原样恢复既有文件。
- **留出集工作特性实证（`benchmarks/HOLDOUT_OC_REPORT.md`，3,200 场真实 Native `evalloop mcp`）**：`0%` 退化 / `σ=1.0%` / `n=21` 与 `σ=2.0%` / `n=101` 通过率均为 **100.0%**（修复 `v0.5.0` 的 `0%` 误拒缺陷），`+5%` 全量或单用例（1/10）退化误通过率均为 **0.0%**（**100.0%** 确认拒绝）。

---

## 8 大高内聚纯 MoonBit 包（v0.9.3 含交接包全量制品复核、复测自适应驱动、WAL 溯源与 24 工具 MCP）

| 包名 | 核心职责 | 关键算法与工程不变量 |
|---|---|---|
| `stat` | 抗噪声稳健统计、多用例与二元配对 | 中位数、`IQR`、一致 `MAD`、Lag-1 自相关与 $n_{\text{eff}}$、精确 $O((n+m)\log(n+m)\log R)$ Hodges-Lehmann、精确 DP 优先 Mann-Whitney U、分层三窗口保守 Bootstrap CI、套件级分层加权 Bootstrap + Holm-Bonferroni（禁止两个各自 `NoGain` 的 Primary 拼凑晋升）、ABBA 配对区组 Wilcoxon（强制 `block_id` 唯一、`|AB - BA| <= 1` 顺序平衡与顺序偏差保护）、**三态 `AccuracyStatus`**（`Passed / Failed / Unverified`）、**精确 McNemar + Newcombe-Wilson CI + `IncompleteDataset` 覆盖率门禁**（Python `SciPy` 全项对拍 `<= 1e-9`） |
| `gate` | 强类型假设门禁与轨道封锁 | `Hypothesis` + 证伪契约 (`min_expected_rel_gain`)、定宽数值/枚举分桶去重、规范化 SHA-256 源码指纹、连败自动封轨（晋升后清空 `seen_buckets` 保留永久指纹去重） |
| `ledger` | 本地崩溃安全 JSONL WAL 账本 | 追加式本地 SHA-256 哈希链（防意外损坏与离线审计完整性校验，非外部加密公证）、绑定 `ExperimentConfig` 指纹、原生 `AbbaEvalCompleted` 与 `ConfirmationRequested` 事件、严格区分尾部撕裂 (`TruncatedTornTail`) 与哈希篡改 (`HashChainBroken`) |
| `engine` | 确定性实验状态机与根因诊断 | **三层统一裁决 `EvaluationDecision`**、**多轮对照快照强绑定（`baseline_snapshot_id` + `ComparisonMode::ChainedBest \| FixedBaseline`）**、**跨阶段冻结指标模态契约（`MetricModality` + `sample_unit` + TOFU 绑定 + 全阶段 `DeterministicScalar` 预热豁免 + 未声明歧义基线 Fail-Closed 拒收 + 旧无类型 WAL 保护）**、**原生 `evaluate_abba` / `evaluate_paired_binary` / 统一多模态 `evaluate_multi_objective` + 留出验收**、**基线 `ConstraintStat` 一致性、`baseline_constraint_statuses` WAL 持久化与不可行基线门控**、**Pareto 前沿支配守卫与 `Clean` WAL 恢复**、**三态非劣效性私有留出验收**、**失败闭环执行路径契约核验**、冻结协议服务端注入 + 会话级 Alpha-Spending；三后端 **128 项测试**含 **30 项 QuickCheck（每后端 2,420 组随机用例）** |
| `kb` | 实测经验知识库 | 自动回收胜招/反例/漂移、多特征加权检索（领域 + 轨道 + 瓶颈 + 标签 Jaccard + 数值高斯 RBF）、Markdown 经验手册导出 |
| `report` | 纯 MoonBit 可视化与诊断报告 | 浅色/深色双主题 SVG（碰撞避让 Goal 胶囊标签轨迹图、A1/B/A2 箱线+MAD 噪声带、ABBA 配对区组图、轨道预算图）与自包含 HTML 看板 |
| `ingest` | 零依赖多格式基准数据适配器 | RFC-4180 CSV、`hyperfine --export-json`、大模型评测 JSONL（**严格拒绝重复题目 ID 与残缺子集**，`min_coverage = 1.0`）、通用 JSON/JSONL Path，附带 `ascend_msprof` / `nvidia_ncu` 薄列映射预设 |
| `mcp` | 标准 JSON-RPC 2.0 MCP Server | 与 I/O 解耦的纯协议核心，暴露 **24 个含嵌套 JSON Schema 的闭环工具**（含只读 `evalloop_verify_provenance`、`evalloop_evaluate_multi_objective_holdout`、`evalloop_evaluate_sequential`、`evalloop_evaluate_multi_objective`、`evalloop_evaluate_paired_binary_session`，保留无状态 `evalloop_evaluate_paired_binary` 向后兼容）+ 4 个实时资源 + **R/W 分类器（`ping`/`verify_provenance` 严格只读不落盘）** + **双 MCP 进程活租约保护（`.evalloop.lease.json`）** |

---

## 安装与多领域快速接入

### 方式一：作为 MoonBit 库引入（已配置 `.moonignore` 精简打包）

`.moonignore` 自动排除 1.9 MB 网页产物、基准报告与脚本，下游引入轻量干净：

```bash
moon add HLyyy056/evalloop
```

### 方式二：一键安装或源码编译 Native CLI 与真实压测闭环

```bash
# 推荐：从 mooncakes.io 一键安装全局 Native CLI（自动安装至 ~/.moon/bin/evalloop）
moon install HLyyy056/evalloop/cmd/evalloop
evalloop version

# 或从源码编译：
# git clone https://github.com/HLyyy056/evalloop.git && cd evalloop
# moon build --deny-warn --target native --release cmd/evalloop
# BIN=_build/native/release/build/cmd/evalloop/evalloop.exe
BIN=evalloop

# 1. 真实交错命令行 ABBA 压测 + SHA-256 Stdout 一致性校验 + 源码指纹
$BIN exec-aba --cmd-a "./bench_base" --cmd-b "./bench_cand" --blocks 10 --order abba --check-stdout-match --source-files src/core.mbt

# 2. 大模型 / Agent 逐题通过率配对检验（精确 McNemar + 默认覆盖率 1.0 完整性门禁）
$BIN paired-binary --base eval_v0.jsonl --cand eval_v1.jsonl

# 3. 通用 --run-dir 闭环（跨进程原子锁 .evalloop.lock + 活租约 .evalloop.lease.json，支持双 MCP 安全并发！）
$BIN init --run-dir ./run --config ./config.json
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN heartbeat --run-dir ./run --job-id job-1 --lease-ttl-ms 60000
$BIN evaluate --run-dir ./run --job-id job-1 --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### 方式三：接入 Claude Code / Cursor / Antigravity MCP Server（24 工具 + 双进程租约安全）

```json
{
  "mcpServers": {
    "evalloop": {
      "command": "/path/to/evalloop.exe",
      "args": ["mcp", "--run-dir", "/path/to/evalloop_run"]
    }
  }
}
```

---

## 工程测试与全量验收

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/benchmark_eval_impact.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_external_study_runner.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 benchmarks/npu_replay_case_study/run_npu_replay.py --evalloop-bin _build/native/release/build/cmd/evalloop/evalloop.exe --out-dir /tmp/evalloop_npu_verify
# 本机硬件现场复跑（耗时非确定性）输出到已 git 忽略的 benchmarks/*/rerun/，不会覆盖仓库内归档的 artifacts/ 与 CASE_STUDY.md
bash benchmarks/real_case_study/run_case_study.sh
bash benchmarks/external_moonbitlang_x/run_external_study.sh
```

---

## 开源协议与第三方许可声明

- **EvalLoop 源码**：[MIT License](LICENSE) © 2026 [HLyyy056](https://github.com/HLyyy056)。
- **随仓分发的网页演示包（`docs/evalloop_web.js`）**：包含经 MoonBit 编译打入的 **MoonBit core 标准库（`moonbitlang/core`，Copyright International Digital Economy Academy）**，遵循 **Apache License 2.0**；完整 Apache 2.0 许可正文已随演示包附于 [`docs/LICENSE-APACHE-2.0`](docs/LICENSE-APACHE-2.0)，完整上游 `NOTICE` 与第三方署名附于 [`docs/NOTICE`](docs/NOTICE)（仓库根目录 [`NOTICE`](NOTICE) 亦同步说明）。
