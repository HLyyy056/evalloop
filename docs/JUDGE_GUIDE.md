# EvalLoop — 评委 2 分钟架构、统计口径与不变量导览 (Judge Guide)

> **在线零后端交互工作台**：[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)  
> **mooncakes.io 包主页**：[https://mooncakes.io/docs/HLyyy056/evalloop](https://mooncakes.io/docs/HLyyy056/evalloop)  
> **GitHub 仓库**：[https://github.com/HLyyy056/evalloop](https://github.com/HLyyy056/evalloop)

---

## 1. 一句话定位

**EvalLoop** 是一个 **100% 纯 MoonBit 1.0、零外部运行时依赖、完全领域无关** 的 AI Agent 科学实验闭环引擎。无论 AI Agent 正在优化 **SQL 查询计划、微服务吞吐、CLI/编译器算法、大模型 Prompt/Agent 准确率，还是异构 GPU/NPU 多 Shape 算子**，EvalLoop 都为其提供同一套抗噪声统计裁决、强类型假设门禁、防篡改崩溃恢复账本、经验知识库与标准 MCP Server。

同一套代码同时编译为：
- **1.5 MB 原生 CLI & Stdio MCP 二进制**（`cmd/evalloop`）；
- **浏览器离线交互工作台**（`cmd/web` → `docs/evalloop_web.js` + `docs/index.html`）。

---

## 2. 60 秒现场体验路径（打开网页工作台即看）

1. **Tab 1（闭环剧场）**：切换 **① SQL/后端延迟（6 步）**、**② 大模型 Agent 调优**、**③ CLI 热漂移熔断**、**④ 异构算子多 Shape** 四大跨领域场景，点击 **「▶ 自动演示」**，观察纯 MoonBit SVG 轨迹图、轨道封锁与 A-B-A 分布图随步骤实时演进。
2. **Tab 2（A-B-A 抗噪声裁判台）**：依次点击「高抖动噪声幻觉」与「热降频漂移 +14%」，看 `2×Consistent MAD` 与 `A1↔A2` 漂移熔断如何秒杀假阳性。
3. **Tab 3（WAL 断电与篡改恢复）**：点击 **「⚡ 模拟断电半行写入」**（黄色节点安全截断恢复）与 **「🔴 模拟篡改第 1 条记录」**（红色节点标出 SHA-256 链断裂）。
4. **Tab 5（MCP 插件 & 通用数据解析）**：体验 13 个纯 MoonBit MCP 工具与现场粘贴 `hyperfine` JSON / 大模型评测 JSONL / RFC-4180 CSV 自动提取样本与 Top-2 瓶颈。

---

## 3. 核心架构与 8 包边界

```text
HLyyy056/evalloop
├── stat/     中位数、IQR、一致 MAD (1.4826×MAD)、Mann-Whitney U (含结修正+精确DP)、
│             Hodges-Lehmann、SplitMix64 确定性 Bootstrap CI、A-B-A 漂移熔断、归一化多用例判定
├── gate/     强类型 Hypothesis + 强制证伪契约、参数分桶去重、SHA-256 源码指纹、连败封轨
├── ledger/   追加式 SHA-256 哈希链 JSONL WAL、尾行断电撕裂截断、纯函数事件重放
├── engine/   6 态确定性 FSM、语义化 HaltKind、精细计数 (晋升/门禁拦截/实测回滚)、根因诊断
├── kb/       WAL 自动回收胜招/反例/漂移、多特征加权检索 (Jaccard + 高斯 RBF)、Markdown 导出
├── report/   纯 MoonBit 浅色/深色双主题 SVG (轨迹/A-B-A箱线/轨道预算)、Markdown/HTML 看板
├── ingest/   零依赖多格式基准适配器 (RFC-4180 CSV / hyperfine JSON / LLM JSONL / JSON Path + 薄列预设)
└── mcp/      I/O 解耦 JSON-RPC 2.0 MCP Server (13 工具 + 4 实时资源)
```

---

## 4. 关键统计口径与工程不变量（均有自动化测试守卫）

| 不变量 / 统计口径 | 精确定义 | 自动化验证方式 |
|---|---|---|
| **稳健离散度与噪声门槛** | 高斯一致 `MAD = 1.4826022185056018 × median(\|x_i - med(x)\|)`；单用例噪声门槛 `2 × max(MAD_A1, MAD_B, MAD_A2)` | Python `SciPy` 21 组分布实时对拍（误差 `<= 1e-9`）+ `MAD=0` 边界测试 |
| **A-B-A 漂移熔断与保守基线** | `drift = \|med(A1)-med(A2)\| / max(\|med(A1)\|, \|med(A2)\|)` 超限直接 `DriftHalt`；保守基线取 `min(A1, A2)`（越低越好）或 `max(A1, A2)`（越高越好） | QuickCheck 属性测试 + 单元测试 |
| **非参数显著性与确定性 CI** | 含结修正 Mann-Whitney U（Cody 有理逼近 `erfc` + 小样本无结精确 DP）+ 纯 `UInt64` SplitMix64 Bootstrap CI | 与 `scipy.stats.mannwhitneyu` 精确/渐近双向对拍至 `1e-11`；`wasm-gc`/`js`/`native` 逐比特一致 |
| **多用例权重尺度不变性** | `W_metric = Σ(w_i · m_i) / Σ w_i`，任意正数权重（如 `[6,2,2]`）与 `goal_metric` 量纲一致；支持 `warmup_drop` | QuickCheck 验证权重乘任意常数 `k > 0` 结论完全不变 |
| **实时态 == WAL 恢复态** | 任意含晋升、门禁拦截、回滚、封轨的序列，经 `export_wal_jsonl` → `recover_from_wal` 后 `replayed.status() == live.status()` 逐字段相等 | QuickCheck 80 组随机序列严格 `==` 断言 |
| **晋升清桶保留指纹** | `record_promotion` 清空 `seen_buckets` 以便新基线重新探索参数空间，但永久保留 `seen_fingerprints` 拒绝重复源码 | 单元测试 + WAL 重放同步验证 |
| **防篡改与断电安全** | 每条 WAL 含 `SHA-256(seq \| ts \| prev_hash \| event)`；尾行半截安全截断，前序篡改直接报错；`--run-dir` 采用 `.tmp` + `fsync` + `rename` 原子写盘 | WAL 篡改/撕裂单测 + Native Stdio MCP 重启续接 E2E 测试 |

---

## 5. 一键复现全套验收命令

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
moon build --deny-warn --target native --release cmd/evalloop
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```
