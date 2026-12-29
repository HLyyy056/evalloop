# EvalLoop — 纯 MoonBit 1.0 科学实验与 AI Agent 抗噪声决策引擎

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

[English](README.mbt.md) | **简体中文** | [**在线交互工作台（GitHub Pages）**](https://hlyyy056.github.io/evalloop/) | [**mooncakes.io 文档页**](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop**（模块名：`HLyyy056/evalloop`，`v0.2.0`，MIT 协议）是一个基于 **纯 MoonBit 1.0** 从零打造的通用 AI Agent 科学实验闭环引擎。它完全与具体硬件/领域解耦，可服务于任意 **AI 编程、SQL 查询计划调优、LLM Prompt 优化、编译器 Pass、微服务性能调优、超参搜索与算子优化** 场景。

同一套纯 MoonBit 源码同时支持 **双形态运行**：
1. **Native CLI & Stdio MCP Server**：零外部运行时依赖的 ~1.5 MB 原生可执行文件，通过标准 JSON-RPC 2.0 MCP 协议直接接入 Claude Code / Codex / Cursor / Antigravity；
2. **中英双语离线交互工作台（支持 GitHub Pages）**：编译为浏览器包 ([docs/evalloop_web.js](docs/evalloop_web.js))，访问 **[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)** 或直接双击打开 [docs/index.html](docs/index.html) 即可零后端体验 **6 步交互式闭环推演器**、实时 A-B-A 抗噪声裁判台、SHA-256 哈希链断电/篡改恢复演练、经验知识库检索与 MCP 调试台。

---

## 6 步科学实验闭环（在线交互推演）

在 [在线交互工作台](https://hlyyy056.github.io/evalloop/) 中点击 **「▶ 自动演示 6 步闭环」**，可逐步观察 EvalLoop 如何护航 AI Agent 从基线收敛至目标：

1. **① 基线标定**：冻结多用例加权基线与初始 Top-K 瓶颈并写入 SHA-256 哈希链 WAL；
2. **② 真提速晋升**：候选改动通过 `A1 → B → A2` 漂移检查、`2×一致 MAD` 噪声底线、守卫用例红线、Mann-Whitney U 与 Bootstrap CI，正式晋升 `best-1`；
3. **③ 重复微调被门禁秒拦**：同一参数分桶（或仅空白差异的 SHA-256 同指纹代码）在编译评测前零成本拦截，不浪费一次实测预算；
4. **④ 高抖动假提速被 A-B-A 识破**：表观均值看似变快但未越过 `2×Consistent MAD` 噪声门槛，果断回滚拒绝污染最优快照；
5. **⑤ 守卫用例退化回滚 + 连败自动封轨**：主用例提速但守卫用例退化超 2% 被一票否决，同轨道连败 2 次自动触发 `LOCKED` 封轨；
6. **⑥ 换轨破局达标收官**：AI 切换轨道提出正交方案并击穿目标线，触发语义化 **「已达标停机 (`GoalReached`)」**，同时自动沉淀胜招与反例至经验知识库。

---

## 7 大高内聚纯 MoonBit 包

| 包名 | 核心职责 | 关键算法与工程不变量 |
|---|---|---|
| `stat` | 抗噪声稳健统计与多用例判定 | 中位数、四分位距 `IQR`、高斯一致 `MAD (1.4826×MAD)`、截尾均值、含结修正与小样本精确 DP 的 **Mann-Whitney U 检验**、**Hodges-Lehmann 位移**、跨后端位级一致的 **SplitMix64 确定性 Bootstrap CI**、**A-B-A 漂移熔断器**与多用例守卫回归门禁（与 Python `SciPy` 精度对拍至 `1e-11`） |
| `gate` | 强类型假设门禁与轨道封锁 | 强类型 `Hypothesis` + 强制证伪契约 `FalsificationSpec`、定宽数值/枚举参数分桶去重、规范化源码 **SHA-256 指纹查重**、允许文件边界校验、多轨道预算与**连败自动封轨** |
| `ledger` | 崩溃安全 JSONL WAL 账本 | 强类型事件溯源 `LedgerEventKind`、每条记录 **SHA-256 哈希链防篡改**、SIGKILL 半行写入自动截断恢复 (`TruncatedTornTail`)、纯函数重放重建快照 |
| `engine` | 确定性实验状态机与根因诊断 | 显式 6 态有限状态机、精细化计数（`promotions_count` / `rejections_count` 门禁拦截 / `reversions_count` 实测回滚）、语义化停机分类 `HaltKind`、QuickCheck 严格验证 **实时态 == WAL 恢复态逐字段一致** |
| `kb` | 实测经验知识库 | 从 WAL 自动回收 `VerifiedWin` / `RefutedAntiPattern` / `DriftIncident`、多特征加权检索（领域 + 轨道 + 瓶颈 + 标签 Jaccard + 数值高斯 RBF 核）、结构化 Markdown 经验手册导出 |
| `report` | 纯 MoonBit 可视化与诊断报告 | 零外部图表库纯 MoonBit 生成 **浅色/深色双主题 SVG**（目标线防遮挡优化轨迹图、A1/B/A2 箱线图 + MAD 噪声带、多轨道预算图），以及 Markdown / 自包含 HTML 诊断看板 |
| `mcp` | 标准 JSON-RPC 2.0 MCP Server | 与 I/O 解耦的纯协议核心，暴露 **10 个闭环工具**与 **4 个实时资源** |

---

## 快速上手

### 1. 作为 MoonBit 包引入

```bash
moon add HLyyy056/evalloop
```

### 2. 编译并运行 Native CLI 与 MCP Server

```bash
# 编译发布版 Native 二进制（零警告）
moon build --deny-warn --target native --release cmd/evalloop

BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# 运行完整 6 步演练并导出 SVG / HTML / Markdown / WAL / KB 产物
$BIN demo --out-dir ./tmp/demo_out

# 独立运行 A-B-A 抗噪声统计分析
$BIN stat --json '{"a1":[100,100.2,99.8,100.1,99.9],"b":[88,88.1,87.9,88.2,88.0],"a2":[100.1,100.0,99.9,100.2,99.8]}'

# 启动标准 stdio MCP Server（自动落盘 WAL 与经验库）
$BIN mcp --wal ./session.wal.jsonl --kb ./experience_kb.jsonl
```

### 3. 在线或离线体验交互工作台

- 在线访问：**[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)**
- 本地构建：`./scripts/build_web.sh`，浏览器直接打开 `docs/index.html` 即可 100% 离线运行。

---

## 工程测试与验收门禁

```bash
moon fmt --check
moon check --deny-warn --target all
moon test --target wasm-gc && moon test --target js && moon test --target native
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源 © 2026 [HLyyy056](https://github.com/HLyyy056)。
