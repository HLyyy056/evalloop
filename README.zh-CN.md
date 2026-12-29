# EvalLoop — 纯 MoonBit 1.0 通用 AI 科学实验与抗噪声决策引擎

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

[English](README.mbt.md) | **简体中文** | [**在线交互工作台（GitHub Pages）**](https://hlyyy056.github.io/evalloop/) | [**评委 2 分钟导览**](docs/JUDGE_GUIDE.md) | [**mooncakes.io 文档页**](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop**（模块名：`HLyyy056/evalloop`，`v0.2.0`，MIT 协议）是一个基于 **纯 MoonBit 1.0** 从零打造的**完全领域无关**通用 AI Agent 科学实验闭环引擎。平等适用于 **Web/微服务性能优化、SQL/数据库调优、CLI/编译器/算法优化、大模型 Prompt/Agent 评测、超参搜索以及异构 GPU/NPU 算子调优** 等一切可量化迭代场景。

同一套零外部运行时依赖的纯 MoonBit 源码支持 **双形态运行**：
1. **Native CLI & Stdio MCP Server**：~1.5 MB 原生可执行文件，支持完整的 `--run-dir` 通用原子化生命周期与 **13 工具标准 JSON-RPC 2.0 MCP Server**（启动自动断点续接 WAL）；
2. **中英双语离线交互工作台（支持 GitHub Pages）**：访问 **[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)** 或双击 [docs/index.html](docs/index.html)，即可零后端体验 **4 大跨领域交互剧场**、A-B-A 抗噪声裁判台、SHA-256 哈希链断电/篡改恢复、经验知识库检索、13 工具 MCP 调试与现场基准数据解析。

---

## 8 大高内聚纯 MoonBit 包

| 包名 | 核心职责 | 关键算法与工程不变量 |
|---|---|---|
| `stat` | 抗噪声稳健统计与多用例判定 | 中位数、`IQR`、一致 `MAD (1.4826×MAD)`、含结修正与小样本精确 DP **Mann-Whitney U**、**Hodges-Lehmann 位移**、SplitMix64 确定性 Bootstrap CI、A-B-A 漂移熔断、**`total_weight` 归一化多用例判定 + `warmup_drop`**（Python `SciPy` 21 组对拍误差 `<= 1e-9`） |
| `gate` | 强类型假设门禁与轨道封锁 | `Hypothesis` + 强制证伪契约、定宽数值/枚举分桶去重、规范化 **SHA-256 源码指纹**、连败封轨（晋升后自动清空 `seen_buckets` 以便新基线再探索，同时永久保留源码指纹去重） |
| `ledger` | 崩溃安全 JSONL WAL 账本 | 追加式 **SHA-256 哈希链防篡改**、SIGKILL 半行写入自动截断恢复 (`TruncatedTornTail`)、纯函数事件重放 |
| `engine` | 确定性实验状态机与根因诊断 | 6 态 FSM、区分 `promotions_count` / `rejections_count`（门禁拦截） / `reversions_count`（实测回滚）、语义化停机 `HaltKind`、QuickCheck 严格验证 **实时态 == WAL 恢复态逐字段相等** |
| `kb` | 实测经验知识库 | 自动回收胜招/反例/漂移、多特征加权检索（领域 + 轨道 + 瓶颈 + 标签 Jaccard + 数值高斯 RBF）、Markdown 经验手册导出 |
| `report` | 纯 MoonBit 可视化与诊断报告 | 浅色/深色双主题 SVG（碰撞避让 Goal 胶囊标签轨迹图、A1/B/A2 箱线+MAD 噪声带、轨道预算图）与自包含 HTML 看板 |
| `ingest` | 零依赖多格式基准数据适配器 | **RFC-4180 CSV**、**`hyperfine --export-json`**、**大模型评测 JSONL（自动聚合 Top-2 失败瓶颈）**、**通用 JSON/JSONL Path**（兼容 `pytest-benchmark`/`k6`/`wrk`），并附带 `ascend_msprof` / `nvidia_ncu` 薄列映射预设 |
| `mcp` | 标准 JSON-RPC 2.0 MCP Server | 与 I/O 解耦的纯协议核心，暴露 **13 个闭环工具**与 **4 个实时资源** |

---

## 多领域快速接入

### 1. 安装库或编译 Native 二进制

```bash
moon add HLyyy056/evalloop
moon build --deny-warn --target native --release cmd/evalloop
BIN=_build/native/release/build/cmd/evalloop/evalloop.exe
```

### 2. 通用 `--run-dir` CLI 闭环（任意外部脚本一行接入）

参考开箱即用示例：[examples/cli_hyperfine/run_hyperfine_loop.sh](examples/cli_hyperfine/run_hyperfine_loop.sh) 与 [examples/external_script_loop/run_external_loop.sh](examples/external_script_loop/run_external_loop.sh)：

```bash
$BIN init --run-dir ./run --config ./config.json
$BIN ingest --format hyperfine --input ./bench.json --warmup-drop 1
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN evaluate --run-dir ./run --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### 3. 一键接入 Claude Code / Cursor / Antigravity（自动断点续接）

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
python3 scripts/verify_stat_scipy.py --cli _build/native/release/build/cmd/evalloop/evalloop.exe
python3 scripts/test_mcp_e2e.py --binary _build/native/release/build/cmd/evalloop/evalloop.exe
```

---

## 开源协议

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056)。
