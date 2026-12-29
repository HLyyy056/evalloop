# EvalLoop — 纯 MoonBit 1.0 通用 AI 科学实验与抗噪声决策引擎

[![MoonBit 1.0](https://img.shields.io/badge/MoonBit-1.0-6366f1.svg)](https://www.moonbitlang.com/)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-HLyyy056%2Fevalloop-0284c7.svg)](https://mooncakes.io/docs/HLyyy056/evalloop)
[![License: MIT](https://img.shields.io/badge/License-MIT-10b981.svg)](LICENSE)
[![CI](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml/badge.svg)](https://github.com/HLyyy056/evalloop/actions/workflows/ci.yml)

[English](README.mbt.md) | **简体中文** | [**在线交互工作台（GitHub Pages）**](https://hlyyy056.github.io/evalloop/) | [**1,000 场量化收益报告**](benchmarks/IMPACT_REPORT.md) | [**评委 2 分钟导览**](docs/JUDGE_GUIDE.md) | [**mooncakes.io 文档页**](https://mooncakes.io/docs/HLyyy056/evalloop)

**EvalLoop**（模块名：`HLyyy056/evalloop`，`v0.3.0`，MIT 协议）是一个基于 **纯 MoonBit 1.0** 从零打造的**完全领域无关**通用 AI Agent 科学实验闭环引擎。平等适用于 **Web/微服务性能优化、SQL/数据库调优、CLI/编译器/算法优化、大模型 Prompt/Agent 逐题评测、超参搜索以及异构 GPU/NPU 算子调优** 等一切可量化迭代场景。

同一套零外部运行时依赖的纯 MoonBit 源码支持 **双形态运行**：
1. **Native CLI & Stdio MCP Server**：原生可执行文件，内置跨进程锁保护的 `--run-dir` 原子化生命周期、真实交错命令行压测器 **`evalloop exec-aba`**、逐题二元统计 **`evalloop paired-binary`**，以及 **15 工具标准 JSON-RPC 2.0 MCP Server**（严格读写分离、启动自动断点续接 WAL）；
2. **中英双语离线交互工作台（GitHub Pages）**：访问 **[https://hlyyy056.github.io/evalloop/](https://hlyyy056.github.io/evalloop/)** 或双击 [docs/index.html](docs/index.html)，即可零后端体验 4 大跨领域交互剧场、A-B-A 抗噪声裁判台、WAL 离线哈希链断电/篡改恢复、经验知识库检索与现场基准数据解析。

---

## 1,000 场蒙特卡洛量化收益证明（真实 Native 二进制实测）

由 `scripts/benchmark_eval_impact.py` 直接驱动编译后的 Native `evalloop` 二进制运行 **1,000 场完整实验会话**（5 大压力场景 × 200 场，三种策略接受完全一致的相对测量噪声，固定种子 `202612`，详见 [benchmarks/IMPACT_REPORT.md](benchmarks/IMPACT_REPORT.md)）：

| 压力场景（每场景 200 场） | 核心评估指标 | 朴素均值贪心 Agent | 简单中位数脚本 | **EvalLoop v0.3.0** |
|---|---|---:|---:|---:|
| **1. 纯噪声零收益**（每场 8 轮） | 会话级假阳性误晋升率 (FPR ↓) | 89.5% | 91.0% | **0.5%** |
| **2. 机器热漂移 + AR(1) 自相关 ($\rho=0.75$)** | 漂移诱发误晋升率 (FPR ↓) | 98.5% | 98.5% | **0.0%**（A-B-A 与 ABBA） |
| **3. 重尾尖刺异常**（8% 概率 6× 尖刺） | 零收益 FPR (↓) / 真 +10% 检出率 TPR (↑) | 33.0% / 62.0% | 13.0% / 100.0% | **0.0% / 86.0%** |
| **4. 护栏用例退化陷阱**（主 +12%、护栏 -8%，含参数篡改攻击） | 护栏退化拦截率 (↑) | 0.0% | 0.0% | **100.0%** |
| **5. 10 轮完整 Agent 闭环**（真提速 + 重复微调 + 死胡同轨道） | 门禁与封轨节省评测预算 (↑) | 0.0% | 0.0% | **40.0%**（省去 800/2,000 次实测） |
| **5. 10 轮完整 Agent 闭环** | 总误晋升次数 (↓) / 真提速检出率 TPR (↑) | 163 / 100.0% | 186 / 100.0% | **0 / 95.3%** |

---

## 8 大高内聚纯 MoonBit 包（v0.3.0 工业级加固）

| 包名 | 核心职责 | 关键算法与工程不变量 |
|---|---|---|
| `stat` | 抗噪声稳健统计、多用例与二元配对 | 中位数、`IQR`、一致 `MAD`、**Lag-1 自相关与有效样本量 $n_{\text{eff}}$**、**精确 $O((n+m)\log(n+m)\log R)$ Hodges-Lehmann**（跨越 20,000 对无断层）、精确 DP 优先 **Mann-Whitney U**、**分层三窗口保守 Bootstrap CI**、**套件级分层加权 Bootstrap + Holm-Bonferroni 校正**、**ABBA 配对区组 Wilcoxon**、**精确 McNemar + Newcombe-Wilson 配对二元 CI**（Python `SciPy` 全项对拍误差 `<= 1e-9`） |
| `gate` | 强类型假设门禁与轨道封锁 | `Hypothesis` + **强制执行证伪契约 (`min_expected_rel_gain`)**、定宽数值/枚举分桶去重、规范化 SHA-256 源码指纹、连败自动封轨（晋升后清空 `seen_buckets` 保留永久指纹去重） |
| `ledger` | 本地崩溃安全 JSONL WAL 账本 | 追加式 **本地 SHA-256 哈希链**（用于防意外损坏与离线审计完整性校验，非外部加密公证）、绑定 `ExperimentConfig` 指纹、严格区分尾部半行撕裂 (`TruncatedTornTail`) 与完整记录哈希不匹配 (`HashChainBroken`) |
| `engine` | 确定性实验状态机与根因诊断 | **冻结评价协议服务端注入**（防回传数据篡改权重/护栏）、**先校验后扣费 (Validate-Before-Mutate)** + 严格 `job_id` 校验、**跨轮环境漂移链式归一化 (`compounded_gain_factor`)**、**会话级几何 Alpha-Spending (FWER 预算追踪)**、QuickCheck 严格验证 **实时态 == WAL 恢复态逐字段相等** |
| `kb` | 实测经验知识库 | 自动回收胜招/反例/漂移、多特征加权检索（领域 + 轨道 + 瓶颈 + 标签 Jaccard + 数值高斯 RBF）、Markdown 经验手册导出 |
| `report` | 纯 MoonBit 可视化与诊断报告 | 浅色/深色双主题 SVG（碰撞避让 Goal 胶囊标签轨迹图、A1/B/A2 箱线+MAD 噪声带、轨道预算图）与自包含 HTML 看板 |
| `ingest` | 零依赖多格式基准数据适配器 | RFC-4180 CSV、`hyperfine --export-json`、大模型评测 JSONL（含 **配对 `id` 对齐精确 McNemar 比较** 与 Top-2 失败瓶颈聚合）、通用 JSON/JSONL Path，附带 `ascend_msprof` / `nvidia_ncu` 薄列映射预设 |
| `mcp` | 标准 JSON-RPC 2.0 MCP Server | 与 I/O 解耦的纯协议核心，暴露 **15 个含完整嵌套 JSON Schema 的闭环工具** + 4 个实时资源 + **R/W 请求分类器** |

---

## 安装与多领域快速接入

### 方式一：作为 MoonBit 库引入（已配置 `.moonignore` 精简打包）

`.moonignore` 自动排除 1.9 MB 网页产物、基准报告与脚本，下游引入轻量干净：

```bash
moon add HLyyy056/evalloop
```

### 方式二：编译并运行 Native CLI 与真实压测闭环

```bash
git clone https://github.com/HLyyy056/evalloop.git
cd evalloop
moon build --deny-warn --target native --release cmd/evalloop
BIN=_build/native/release/build/cmd/evalloop/evalloop.exe

# 1. 真实交错命令行 ABBA 压测 + 源码 SHA-256 指纹
$BIN exec-aba --cmd-a "./bench_base" --cmd-b "./bench_cand" --blocks 6 --order abba --source-files src/core.mbt

# 2. 大模型 / Agent 逐题通过率配对检验（精确 McNemar + Newcombe-Wilson CI）
$BIN paired-binary --base eval_v0.jsonl --cand eval_v1.jsonl

# 3. 通用 --run-dir 闭环（含跨进程原子锁 .evalloop.lock，可与常驻 MCP Server 安全并发操作！）
$BIN init --run-dir ./run --config ./config.json
$BIN calibrate --run-dir ./run --snapshot base-0 --samples ./base.json --bottlenecks latency_ms
$BIN propose --run-dir ./run --hypothesis ./hyp.json
$BIN start-eval --run-dir ./run --job-id job-1
$BIN evaluate --run-dir ./run --measurements ./meas.json --domain web-api --tags cache
$BIN report --run-dir ./run --format html --theme light --out ./run/report.html
```

### 方式三：接入 Claude Code / Cursor / Antigravity MCP Server（15 工具 + 并发读写安全）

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
```

---

## 开源协议

MIT License © 2026 [HLyyy056](https://github.com/HLyyy056)。
