# EvalLoop v0.9.3 — 评委 2 分钟架构、统计口径与实证结果导览 (Judge Guide)

> **在线零后端交互工作台**：[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)（含[真实 CPU CSV 解析器实测回放剧场](https://hlyyy056.github.io/evalloop/?scenario=moonbit_csv_real)）  
> **1,000 场量化收益报告**：[benchmarks/IMPACT_REPORT.md](../benchmarks/IMPACT_REPORT.md)  
> **真实 MoonBit 性能优化案例**：[benchmarks/real_case_study/CASE_STUDY.md](../benchmarks/real_case_study/CASE_STUDY.md)  
> **mooncakes.io 包主页**：[https://mooncakes.io/docs/HLyyy056/evalloop](https://mooncakes.io/docs/HLyyy056/evalloop)  
> **GitHub 仓库**：[https://github.com/HLyyy056/evalloop](https://github.com/HLyyy056/evalloop)

---

## 1. 一句话定位

**EvalLoop** 是一个 **100% 纯 MoonBit 1.0、零外部运行时依赖、完全领域无关** 的 AI Agent 科学实验闭环引擎。无论 AI Agent 正在优化 **SQL 查询计划、微服务吞吐、CLI/编译器算法、大模型 Prompt/Agent 逐题通过率、RAG 检索质量/延迟/索引体积联合约束，还是异构 GPU/NPU 多 Shape 算子**，EvalLoop 都为其提供同一套经 Python SciPy 验证的抗噪声统计裁决、**随时有效序贯早停 e-values（`evalloop sequential`，含 `confirmation_recommended`，见 [SEQUENTIAL_OC_REPORT.md](../benchmarks/SEQUENTIAL_OC_REPORT.md)）**、**冻结跨阶段统计模态的统一多模态多目标 Pareto 引擎（`MetricModality` + `sample_unit` + TOFU 绑定 + 旧无类型 WAL 保护与迁移提示、全阶段 `DeterministicScalar` 预热豁免与未声明歧义基线 Fail-Closed 拒收、基线 `ConstraintStat` 一致性与 `baseline_constraint_statuses` WAL 持久化、置换不变 `neumaier_sorted_sum`，见 [真实 BEIR NFCorpus RAG 三结局案例](../benchmarks/real_rag_case_study/CASE_STUDY.md) 与 [受控合成协议案例](../benchmarks/multi_objective_case_study/CASE_STUDY.md)）**、**原生二元配对状态机（`evalloop eval-paired-binary`）**、**5 套零配置模板（`evalloop init --preset`，含 `rag-eval`）**、**可复用 GitHub Action（`action.yml`）**、防泄漏三态非劣效性私有留出验收门禁（`evalloop holdout`）、规范化运行环境指纹绑定（`--env-file`）、失败闭环的执行路径契约核验（`--mechanisms`）、**引擎/WAL 级数据集与评测器 `SessionProvenance` + 候选制品 `ArtifactDigest` 哈希链绑定与跨机独立核验（`evalloop verify-provenance` / `evalloop_verify_provenance` / 便携验证包 `export_bundle()` + `verify_bundle()`）** 与 **24 工具标准 MCP Server**。

---

## 2. 1,000 场真实 Native 蒙特卡洛对照实验 + 真实 MoonBit 案例摘要

直接调用编译后的 Native `evalloop` 二进制实跑 **1,000 场会话**（Regime 2 中 A-B-A 与 ABBA 使用完全同一条 AR(1)+漂移噪声序列；Regime 5 同步公开轮次减少与总采样执行次数，详见 [benchmarks/IMPACT_REPORT.md](../benchmarks/IMPACT_REPORT.md)）：

| 压力场景（每场景 200 场） | 核心指标 | 朴素均值贪心 | 简单中位数 | **EvalLoop v0.9.3** |
|---|---|---:|---:|---:|
| **纯噪声零收益（8 轮）** | 会话假阳性率 FPR (↓) | 89.5% | 91.0% | **0.5%**（1/200） |
| **热漂移 + AR(1)（同一序列）** | 漂移假阳性率 FPR (↓) | 99.5% | 98.5% | **0.0%**（A-B-A 与 ABBA 本次 200 场均未观察到误晋升） |
| **重尾尖刺（8% 6× 尖刺）** | 零收益 FPR (↓) / 真 +10% TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0%**（0/100 未观察到）/ **86.0%** |
| **护栏退化陷阱（含篡改攻击）** | 护栏退化拦截率 (↑) | 0.0% | 0.0% | **100.0%** |
| **10 轮完整 Agent 闭环** | 候选评测轮次减少 (↑) / 总采样执行数 | 0.0% / 24,000 | 0.0% / 24,000 | **40.0%** / **22,800**（净省 5.0%） |
| **10 轮完整 Agent 闭环** | 总误晋升次数 (↓) / 真提速检出率 TPR (↑) | 163 / 100.0% | 186 / 100.0% | **0（本次 200 场未观察到） / 95.3%** |

**真实纯 MoonBit 热点优化实证**（`bash benchmarks/real_case_study/run_case_study.sh`，240,000 行 CSV 解析器；亦可在[在线工作台第 5 剧场](https://hlyyy056.github.io/evalloop/?scenario=moonbit_csv_real)实时重算回放）：
- Round 1 `broken_fast`（105.44 → 62.25 ms，退出码 0 但结果错误）→ `--check-stdout-match` 抓获 SHA-256 不一致 → `AccuracyFailed / Revert`；
- Round 2 `noisy_noop`（105.70 → 102.86 ms，+2.51% < 3%）→ `NoGain / Revert` + `TrackLocked`；
- Round 3 `optimized`（本轮实测中位 107.13 → 14.08 ms，**+86.86%**，按初始基线 103.69 ms 链式归一化最佳 **13.62 ms**，`p = 0.0020`，stdout SHA-256 完全一致，抗 Block `#7 234.4ms` 基准异常值）→ 原生 `AbbaEvalCompleted` 入账 `Promote` → `GoalReached`。

**外部第三方开源项目实证（官方 `moonbitlang/x/json5` · 上游 PR [`moonbitlang/x#438`](https://github.com/moonbitlang/x/pull/438)）**（归档记录由 `evalloop 0.4.1` 实时 stdio MCP Server + `exec-aba --check-stdout-match` 实跑生成；现场复跑可用 `bash benchmarks/external_moonbitlang_x/run_external_study.sh`，结果写入已忽略的 `rerun/`）：
- `evalloop_plan_evaluation` 自动拦截 2 用例会话误用 `abba`，引导至 `aba`（`p_min = 0.000108 < α = 0.011550`）；
- Round 1 投机性 `StringBuilder(capacity=64)`（加权 +3.71%；Primary +3.89% / Guard +3.08%）未超 2×MAD 噪声门槛被拒（`NoGain / Revert`），Round 2 同桶重试被零算力门禁拦截（`DuplicateParamBucket`）；
- Round 3（`read_char` 代理对守卫 + 懒 `StringBuilder` + `code_unit_at` 直扫）与 Round 4（直接 ASCII `lex_value` + Clinger IEEE-754 精确快浮点 + `Map` 预扩容）两轮链式晋升达标，端到端头对头实测 **Primary `64.64 → 38.05 ms`（`+41.13% / 1.70×`，`p = 0.000108`）、重度转义/Unicode Guard `45.23 → 33.45 ms`（`+26.04% / 1.35×`）**，完整 `Json.stringify()` stdout 原始字节 SHA-256 比特级一致；归档 WAL 对应初版 78/78 补丁，随后在 PR [`moonbitlang/x#438`](https://github.com/moonbitlang/x/pull/438)（`16cedbc`）补充扩大 UTF-16 代理项上限至 `0xDFFF` 与 2 条回归测试（`03` 补丁已同步至上游四后端 **80/80**）。

**真实公开跨领域 RAG 检索实证（官方 BEIR NFCorpus，v0.9.3 三结局 + 多轮对照强绑定 + 5 档预算含 9.5 MB）**（`benchmarks/real_rag_case_study/`，显式 `MetricSpec.modality` + `sample_unit`、`require_baseline_snapshot_id: true`、预承诺预算 `3,000,000` B / `10,000,000` B、惰性打开留出标签、独立 A1→B→A2 批矩阵乘法计时 `batch_sparse_score_ms <= 30 ms` 与 `doc_csr_bytes`）：晋升后自动更新对照快照杜绝多轮重复累乘；紧预算下 `h-01` 超预算回退（`ConstraintViolated`）、`h-02` 无增益回退（`NoGain`）、`h-03-bm25-compact` 经 `qrels/test.tsv` 留出 `Pass` 晋升（`50.46% → 60.06%`，`+47/−16`）；宽预算下 `h-01` 晋升（`60.99%`；探索性直比 `BM25 → bigrams` 仅 `+19/−16`、`p = 0.7359`、CSR 大 `3.50×`）；事先固定规则的额外公开划分 `qrels/dev.tsv`（319 题）上 `h-03` 实测 `49.84% → 52.98%`（`+31/−21`），引擎保持 **`Retest / PendingHoldout`（`UncertainBoundary`，0 晋升）**。同时配套 10 分钟上手与责任边界指南（[QUICKSTART_10MIN.md](QUICKSTART_10MIN.md)）、零依赖四要素 Python SDK（[sdk/python/README.md](../sdk/python/README.md)，含引擎 WAL 级 `SessionProvenance`/`ArtifactDigest` 强制绑定、运行期输入防漂移校验 `input_check_mode`、真实 `verification_scope` + `artifact_verification_origins`、`export_bundle()` 清单滞后与全量制品（含已回退候选）前后双校验、`verify_bundle(require_sdk_manifest=True|False)` 严宽双模、WAL 受控重建 `repair_manifest()`、类型化 `Candidate.params`、101 项 SDK/溯源/交接/复测门禁 `check_sdk_identity.py` 23 + `check_provenance_contract.py` 15 + `check_live_inputs_and_manifest_recovery.py` 26 + `check_bundle_handoff_and_scope.py` 25 + `check_onboarding_and_export_contract.py` 12）、三领域实跑验收（[sdk_retrieval_demo.py](../examples/sdk_retrieval_demo.py)、[sdk_cpu_demo.py](../examples/sdk_cpu_demo.py)、[sdk_cross_machine_demo.py](../examples/sdk_cross_machine_demo.py)）与 **外部开源 Python 仓库洁净室接入基准（`hukkin/tomli`，48 行独立适配代码、零改动内核、独立不重叠留出语料、复测自适应驱动与完整输入哈希绑定、两环境交接 + 清单修复，见 [benchmarks/external_python_onboarding/CASE_STUDY.md](../benchmarks/external_python_onboarding/CASE_STUDY.md)）**。

> **历史无类型 WAL 迁移说明**：WAL 恢复强制校验原始 `SessionInit` 配置指纹，因此无法通过修改旧配置原地追加新模态评估；若需接续历史无类型会话，请先用原配置执行 `recover` 导出恢复快照/当前最佳状态，再显式声明 `MetricSpec.modality` 开启新会话。

**脱敏 Ascend 910B3 NPU 历史实测回放实证**（`benchmarks/npu_replay_case_study/`，统一使用未放宽的默认严格门槛，将 6 组真实 21 次重复 A1/B/A2 微秒数据与 1 条环境漂移记录经真实 `evalloop mcp` 回放）：展示算术/几何平均差异、32/16/1 用例退化拦截、A1→A2 漂移停机与亚噪声门槛拦截，并在 `SyncBatchNormGatherStats` 上执行 54-dev + 10-private-holdout 三态非劣效性留出验收（高噪 `2 μs` 边界判 `Retest / UncertainBoundary` 且单样本 `2.44 → 2.42 μs` 扰动稳定，耗尽 `max_retests=1` 后回滚，零泄漏）以及触发 `EnvironmentDrift` 停机保护；**3,200 场留出集工作特性基准**见 [HOLDOUT_OC_REPORT.md](../benchmarks/HOLDOUT_OC_REPORT.md)。

---

## 3. 关键统计口径与工程不变量（均有单测、QuickCheck 与 E2E 守卫）

| 不变量 / 统计口径 | 精确定义 | 自动化验证方式 |
|---|---|---|
| **分层三窗口保守 Bootstrap** | 对 `(A1*, B*, A2*)` 分层重采样并计算与裁决完全一致的保守估计量 `signed_gain(conservative(A1*, A2*), B*)` | QuickCheck 验证点估计严格等于 `abs_gain`，消除符号矛盾 |
| **精确 $O((n+m)\log(n+m)\log R)$ Hodges-Lehmann** | 单调 IEEE-754 位序二分 + 双指针计数，跨越 20,000 对无近似切换断层 | QuickCheck + 22,500 对与 NumPy 暴力中位数 `1e-11` 对拍 |
| **套件级分层加权 Bootstrap + Holm-Bonferroni** | 严格显著性同时要求加权套件 Bootstrap 下界 `> 0` 且 Primary 经 Holm-Bonferroni 校正显著 | 对抗单测验证 `w=1` 显著 + `w=99` 高噪必判 `NoGain` |
| **会话级 Alpha-Spending + 自相关修正** | 有限预算几何消耗 $\sum \alpha_k = \alpha_{\text{budget}}$ 控制 FWER；`autocorr_lag1 > 0.35` 自动告警并膨胀噪声门槛 | 单元测试 + 1,000 场蒙特卡洛 FPR 实测（0.5%） |
| **ABBA 交错区组 & 配对二元 McNemar** | `evaluate_interleaved_blocks`（精确/渐近 Wilcoxon，强制 `block_id` 唯一、`|AB - BA| <= 1` 平衡与顺序偏差保护）消除热漂移；`evaluate_paired_binary`（精确 McNemar + Newcombe-Wilson CI）支持 LLM 逐题评测 | `scipy.stats.wilcoxon` & `scipy.stats.binomtest` 精确对拍至 `1e-9` + `9 AB + 1 BA` 失衡反例单测 |
| **冻结协议 + 先校验后扣费 (P0-1 / P0-5)** | 拒绝未知/重复/缺失用例，强制注入冻结的 `weight`/`role`/`max_regression_ratio` 与 `min_expected_rel_gain` 证伪；任何非法输入零扣费、不改状态 | 对抗性单测验证篡改护栏、伪造 `job_id` 与非法样本均零副作用 |
| **跨轮环境漂移链式归一化 (P0-3)** | 累乘局部相对收益 `compounded_gain_factor`，记录 `last_env_shift_ratio`，确保合法晋升后有效 `best_metric` 严格单调变优 | QuickCheck 随机 `[0.7x, 1.8x]` 环境整体偏移属性测试 |
| **统一三层裁决 (`EvaluationDecision`)** | 对外统一返回 `statistical_verdict`、`contract_outcome`（`Satisfied / Falsified / NotApplicable`）与唯一权威 `final_decision`（`Promote / PendingConfirmation / Revert / RetryFix / DriftHalt`） | 单元测试 + MCP/CLI 证伪反例 E2E（承诺 5% 实测 3.4% → `Promote / Falsified / Revert`） |
| **原子任务预留、活租约续租 & 强制 `job_id`** | `.evalloop.lease.json`（含执行器 `runner_owner` 互斥锁）保护在途 `Evaluating` 任务，新接入 MCP/recover 只读观察绝不误杀；`evalloop heartbeat` / `evalloop_heartbeat`（第 17 工具）无 WAL 改写续租且 `ping` 零落盘；`exec-aba --run-dir` 先原子预留并按 `(job_id, hypothesis_id, attempt)` CAS 结算防双跑与跨候选误晋升；结算与 `record_eval_failure` 强制绑定非空 `job_id`，`AwaitingConfirmation` 禁止匿名回传且 `completed_job_ids` 防重放 | 双 MCP 并发、跨候选重叠 CAS、同 `job_id` 并发双跑（0 执行）、匿名确认/缺失 `job_id` 失败回调拒收及短租约保活全套 E2E |
| **原生 ABBA 入账、原始字节 stdout 与三态正确性统一** | `ExperimentEngine::evaluate_abba`（强制单 Primary 防绕过护栏、与 MCP 统一默认 `accuracy_status=Unverified`、同步执行 `min_abs_gain`）与 `AbbaEvalCompleted` 直接入账；`exec-aba --check-stdout-match` 默认对原始 `stdout` 字节流做 SHA-256（捕获前导空格、TSV 末尾 Tab、CRLF/LF 与二进制差异，可选 `--stdout-ignore-whitespace`） | `exec-aba` 原始字节 E2E + 库/MCP 一致性单测 + 240k 行纯 MoonBit CSV 热点真实案例实跑 |
| **实验前样本量与显著性可达规划 (`evalloop plan`)** | 与实测引擎共享精确与渐近检验分支（ABBA Wilcoxon：`n <= 18` 精确 `2 / 2^n`、`n > 18` 连续性校正正态渐近；A-B-A Mann-Whitney：`2*k^2 <= 400` 精确 `2 / C(3k, k)`、其上连续性校正正态渐近，多主用例同步乘以 Holm-Bonferroni 因子 `m`），对照当前轮次 `next_eval_alpha`、冻结 `warmup_drop` 与 `min_samples_per_window` 判定必要下界，分开给出数学最小可达值与完全平衡建议值及预计命令执行次数；暴露 CLI `evalloop plan` 与第 18 工具 `evalloop_plan_evaluation` | 单元测试 + 多主用例 Holm、冻结配置对齐、精确/渐近分界与 MCP/CLI E2E |
| **配对二元完整度 & ID 唯一性 (P0-4)** | 拒绝重复题目 ID 与混合无 ID 行；`coverage = matched / union < min_coverage (1.0)` 返回 `IncompleteDataset` 禁止误晋升；置信区间标签随 `α` 与 Alpha-Spending 动态显示真实置信水平（如 `98.85%` / `99%`） | 100 题缺 90 题反例单测 + 动态 CI 渲染验证 |
| **测试与 QuickCheck 精确口径** | 3 后端（`wasm-gc` / `js` / `native`）各 **128 项测试**，其中含 **30 项 QuickCheck 属性（每后端 2,420 组随机生成用例）** + `scripts/check_mode_contract.py`（6/6）+ `scripts/check_warmup_contract.py`（15/15）+ `scripts/check_reference_contract.py`（3/3）+ `scripts/check_sdk_identity.py`（23/23）+ `scripts/check_provenance_contract.py`（15/15）+ `scripts/check_live_inputs_and_manifest_recovery.py`（26/26）+ `scripts/check_bundle_handoff_and_scope.py`（25/25）+ `scripts/check_onboarding_and_export_contract.py`（12/12）+ Python SDK `unittest`（11/11）及检索/CPU/跨机溯源三领域验收示例 + 外部 `hukkin/tomli` 洁净室接入基准（48 行适配器 + 独立留出语料）+ Python SciPy 精确对拍 + 6,000 场合成序贯 OC 基准 + 3,200 场合成留出集 OC 基准 + 5 档预算 BEIR NFCorpus RAG 实证 + 受控合成多目标协议案例 + 去抖动 CI `action.yml` / 全 5 剧场 / 五端版本一致性门禁 | CI 全量自动化门禁 |

---

## 4. 一键复现全套验收命令

### A. 确定性工程验收与历史归档 WAL 完整性复核（任意机器 100% 确定性通过）

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/benchmark_eval_impact.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

### B. 本机真实 CPU 现场性能实验（非确定性硬件实测）

> 说明：以下两条脚本在本机 CPU 上实时运行压测，受宿主机负载与热波动影响，各轮实测耗时与边缘轮次裁决（如触发 `DriftHalt` 停机保护或单轮 `Revert`）属于真实实验现象；其中 `run_external_study.sh` 固定拉取上游 `860c41a`（传入 `--upstream-dir` 时仅复制到临时目录，不修改本地工作区），并严格按 EvalLoop 真实晋升的 `Best` 输出最终头对头报告。两条脚本默认都把结果写入已 git 忽略的 `benchmarks/*/rerun/`，不会覆盖仓库内的历史归档：

```bash
bash benchmarks/real_case_study/run_case_study.sh
bash benchmarks/external_moonbitlang_x/run_external_study.sh
```
