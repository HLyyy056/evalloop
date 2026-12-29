# EvalLoop — 纯 MoonBit 1.0 科学实验与 AI Agent 抗噪声决策引擎

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

[English](README.mbt.md) | **简体中文** | [离线单页交互 Demo (`docs/index.html`)](docs/index.html)

**EvalLoop**（模块名：`HLyyy056/evalloop`，MIT 协议）是一个基于 **纯 MoonBit 1.0** 从零打造的通用 AI Agent 科学实验闭环引擎。它完全与具体硬件/领域解耦，可服务于任意 **AI 编程、SQL 查询计划调优、LLM Prompt 优化、编译器 Pass、微服务性能调优、超参搜索与算子优化** 场景。

同一套纯 MoonBit 源码同时支持 **双形态运行**：
1. **Native CLI & Stdio MCP Server**：零外部运行时依赖的 ~1.5 MB 原生可执行文件，通过标准 JSON-RPC 2.0 MCP 协议直接接入 Claude Code / Codex / Cursor / Gemini CLI / Antigravity；
2. **Wasm/JS 单页离线交互工作台**：编译为浏览器离线包 (`docs/evalloop_web.js`)，直接打开 `docs/index.html` 或部署至 GitHub Pages 即可零后端体验全套统计检验、WAL 故障注入恢复、经验库检索与 MCP 调试。

---

## 核心痛点与架构模块

AI Agent 在执行「假设 → 修改 → 评测 → 晋升/回滚」闭环时，常见五大系统性失效，EvalLoop 通过 7 个高内聚纯 MoonBit 包逐一治理：

| 包名 | 核心职责 | 关键算法与工程不变量 |
|---|---|---|
| `stat` | 抗噪声稳健统计与多用例判定 | 中位数、四分位距 `IQR`、高斯一致 `MAD (1.4826×MAD)`、截尾均值、含结修正与小样本精确 DP 的 **Mann-Whitney U 检验**、**Hodges-Lehmann 位移**、跨后端位级一致的 **SplitMix64 确定性 Bootstrap CI**、**A-B-A 漂移熔断器**与多用例守卫回归门禁（与 Python `SciPy` 精度对拍至 `1e-11`） |
| `gate` | 强类型假设门禁与轨道封锁 | 强类型 `Hypothesis` + 强制证伪契约 `FalsificationSpec`、定宽数值/枚举参数分桶去重、规范化源码 **SHA-256 指纹查重**、允许文件边界校验、多轨道预算与**连败自动封轨**（晋升后重置连败锁但保留累计预算） |
| `ledger` | 崩溃安全 JSONL WAL 账本 | 强类型事件溯源 `LedgerEventKind`、每条记录 **SHA-256 哈希链防篡改**、SIGKILL 半行写入自动截断恢复 (`TruncatedTornTail`)、纯函数重放重建快照 |
| `engine` | 确定性实验状态机与根因诊断 | 显式 6 态有限状态机（`Uninitialized → Ready → PendingCandidate → Evaluating → Fixing → Halted`）、编译/精度失败自动修复重试上限、断点恢复（已完成未落盘自动结算 / 在途中断安全停机防重提）、只读账本根因诊断 |
| `kb` | 实测经验知识库 | 从 WAL 自动回收 `VerifiedWin` / `RefutedAntiPattern` / `DriftIncident`、多特征加权检索（领域 + 轨道 + 瓶颈 + 标签 Jaccard + 数值高斯 RBF 核）、结构化 Markdown 经验手册导出 |
| `report` | 纯 MoonBit 可视化与诊断报告 | 零外部图表库纯 MoonBit 生成 **优化轨迹 SVG**、**A1/B/A2 箱线图 + MAD 噪声带 SVG**、**轨道预算与封锁条形图 SVG**，以及 Markdown / 零外链自包含 HTML 诊断看板 |
| `mcp` | 标准 JSON-RPC 2.0 MCP Server | 与 I/O 解耦的纯协议核心，暴露 **10 个闭环工具**与 **4 个实时资源** (`evalloop://status`, `evalloop://wal`, `evalloop://report.md`, `evalloop://kb.md`) |

---

## 快速上手

### 1. 作为 MoonBit 库引入

```bash
moon add HLyyy056/evalloop
```

### 2. 编译并运行 Native CLI 与 MCP Server

```bash
# 编译发布版 Native 二进制（零警告）
moon build --deny-warn --target native --release cmd/evalloop

BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# 运行完整演练并导出 SVG / HTML / Markdown / WAL / KB 全部产物
$BIN demo --out-dir ./tmp/demo_out

# 独立运行 A-B-A 抗噪声统计分析
$BIN stat --json '{"a1":[100,100.2,99.8,100.1,99.9],"b":[88,88.1,87.9,88.2,88.0],"a2":[100.1,100.0,99.9,100.2,99.8]}'

# 启动标准 stdio MCP Server（自动落盘 WAL 与经验库）
$BIN mcp --wal ./session.wal.jsonl --kb ./experience_kb.jsonl
```

### 3. 构建并体验离线交互 Demo（支持 GitHub Pages）

```bash
./scripts/build_web.sh
# 浏览器直接打开 docs/index.html 即可 100% 离线运行，也可直接开启仓库 GitHub Pages (docs/)
```

---

## 工程测试与验收门禁

```bash
# 1. 格式检查与全后端零警告静态检查
moon fmt --check
moon check --deny-warn --target all

# 2. 多后端单元测试 + moonbitlang/quickcheck 属性测试 + SciPy 真值内嵌对拍 + README 可执行文档测试
moon test --target wasm-gc
moon test --target js
moon test --target native

# 3. Python SciPy/NumPy 实时 CLI 对拍（覆盖 21 组分布，最大容差 1e-9）
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe

# 4. Native Stdio JSON-RPC 2.0 MCP 端到端测试（含断电撕裂 WAL 恢复与 KB 重启持久化）
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源 © 2026 HLyyy056。
