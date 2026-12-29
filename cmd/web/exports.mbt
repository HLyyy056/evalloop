///|
let web_mcp_server : Ref[@mcp.EvalLoopMcpServer] = Ref::{
  val: @mcp.EvalLoopMcpServer::new(),
}

///|
let web_kb : Ref[@kb.KnowledgeBase] = Ref::{ val: @kb.KnowledgeBase::new(), }

///|
#export_name("evalloop_version")
pub fn evalloop_version() -> String {
  "0.3.0"
}

///|
#export_name("evalloop_analyze_aba")
pub fn evalloop_analyze_aba(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let a1 : Array[Double] = @json.from_json(
      obj.get("a1").unwrap_or(Json::array([])),
    )
    let b : Array[Double] = @json.from_json(
      obj.get("b").unwrap_or(Json::array([])),
    )
    let a2 : Array[Double] = @json.from_json(
      obj.get("a2").unwrap_or(Json::array([])),
    )
    let case_id = match obj.get("case_id") {
      Some(Json::String(s)) if !s.trim().is_empty() => s
      _ => "interactive_case"
    }
    let theme = match obj.get("theme") {
      Some(Json::String("dark")) => "dark"
      _ => "light"
    }
    let direction : @stat.MetricDirection = match obj.get("direction") {
      Some(Json::String("HigherIsBetter")) => HigherIsBetter
      _ => LowerIsBetter
    }
    let max_drift = match obj.get("max_drift_ratio") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let noise_mult = match obj.get("noise_multiplier") {
      Some(Json::Number(d, ..)) => d
      _ => 2.0
    }
    let min_rel = match obj.get("min_rel_gain") {
      Some(Json::Number(d, ..)) => d
      _ => 0.02
    }
    let require_sig = match obj.get("require_significance") {
      Some(Json::True) => true
      _ => false
    }
    let alpha = match obj.get("alpha") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let min_samples : Int32? = match obj.get("min_samples_per_window") {
      Some(Json::Number(d, ..)) => Some(d.to_int())
      _ => None
    }
    let cfg : @stat.AbaConfig = {
      ..@stat.AbaConfig::default(
        direction~,
        max_drift_ratio=max_drift,
        noise_multiplier=noise_mult,
        min_rel_gain=min_rel,
        alpha~,
        require_significance=require_sig,
        bootstrap_resamples=600,
      ),
      min_samples_per_window: min_samples,
    }
    let res = @stat.evaluate_aba(a1, b, a2, config=cfg)
    let svg = @report.render_aba_distribution_svg(case_id, res, theme~)
    Json::object({ "result": @json.to_json(res), "svg": Json::string(svg) }).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_evaluate_interleaved_web")
pub fn evalloop_evaluate_interleaved_web(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let blocks : Array[@stat.InterleavedBlock] = @json.from_json(
      obj.get("blocks").unwrap_or(Json::array([])),
    )
    let direction : @stat.MetricDirection = match obj.get("direction") {
      Some(Json::String("HigherIsBetter")) => HigherIsBetter
      _ => LowerIsBetter
    }
    let min_rel = match obj.get("min_rel_gain") {
      Some(Json::Number(d, ..)) => d
      _ => 0.01
    }
    let max_reg = match obj.get("max_regression_ratio") {
      Some(Json::Number(d, ..)) => d
      _ => 0.02
    }
    let alpha = match obj.get("alpha") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let min_blocks = match obj.get("min_blocks") {
      Some(Json::Number(d, ..)) => d.to_int()
      _ => 4
    }
    let res = @stat.evaluate_interleaved_blocks(
      blocks,
      direction~,
      min_rel_gain=min_rel,
      max_regression_ratio=max_reg,
      alpha~,
      min_blocks~,
      bootstrap_resamples=600,
    )
    @json.to_json(res).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_evaluate_paired_binary_web")
pub fn evalloop_evaluate_paired_binary_web(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let alpha = match obj.get("alpha") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let min_abs = match obj.get("min_abs_gain") {
      Some(Json::Number(d, ..)) => d
      _ => 0.0
    }
    let max_reg = match obj.get("max_regression") {
      Some(Json::Number(d, ..)) => d
      _ => 0.02
    }
    let res = if obj.get("counts") is Some(cj) {
      let counts : @stat.PairedBinaryCounts = @json.from_json(cj)
      @stat.evaluate_paired_binary_counts(
        counts,
        alpha~,
        min_abs_gain=min_abs,
        max_regression=max_reg,
      )
    } else if obj.get("baseline_jsonl") is Some(Json::String(bj)) &&
      obj.get("candidate_jsonl") is Some(Json::String(cj)) {
      @ingest.ingest_llm_paired_jsonl(
        bj,
        cj,
        alpha~,
        min_abs_gain=min_abs,
        max_regression=max_reg,
      )
    } else {
      return Json::object({
        "error": Json::string(
          "provide 'counts' or ('baseline_jsonl' + 'candidate_jsonl')",
        ),
      }).stringify()
    }
    @json.to_json(res).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_mcp_reset")
pub fn evalloop_mcp_reset() -> String {
  web_mcp_server.val = @mcp.EvalLoopMcpServer::new()
  Json::object({ "ok": Json::boolean(true) }).stringify()
}

///|
#export_name("evalloop_mcp_handle")
pub fn evalloop_mcp_handle(line : String) -> String {
  match web_mcp_server.val.handle_line(line) {
    Some(resp) => resp
    None => ""
  }
}

///|
fn build_scenario_config(name : String) -> @engine.ExperimentConfig {
  match name {
    "llm_prompt" =>
      {
        session_id: "web-llm-prompt-opt",
        title: "LLM Tool-Calling Accuracy Optimization",
        description: "Higher-is-better pass rate tuning with schema guardrails",
        direction: HigherIsBetter,
        goal_metric: Some(92.0),
        max_evals: 12,
        max_fix_attempts: 1,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          bootstrap_resamples=400,
        ),
        gate: {
          tracks: [
            {
              name: "system_prompt",
              max_proposals: 4,
              max_consecutive_failures: 2,
            },
            { name: "few_shot", max_proposals: 4, max_consecutive_failures: 2, },
          ],
          global_proposal_budget: 10,
          top_bottlenecks: ["schema_pass_pct", "tool_select_pct"],
          allowed_files: ["prompts/system.md", "prompts/examples.json"],
          param_schemas: [
            {
              name: "shots",
              required: true,
              spec: NumericStep(step=2.0, origin=0.0),
            },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "complex_tool_bench",
            weight: 0.7,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "safety_refusal_guard",
            weight: 0.3,
            role: Guard,
            max_regression_ratio: 0.02,
          },
        ],
      }
    "drift_breaker" =>
      {
        session_id: "web-drift-breaker",
        title: "Thermal Drift Circuit Breaker Demo",
        description: "Detects A1 -> A2 background machine slowdown and halts before false promotion",
        direction: LowerIsBetter,
        goal_metric: Some(74.0),
        max_evals: 10,
        max_fix_attempts: 1,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          bootstrap_resamples=400,
        ),
        gate: {
          tracks: [
            {
              name: "join_algo",
              max_proposals: 4,
              max_consecutive_failures: 2,
            },
            { name: "caching", max_proposals: 4, max_consecutive_failures: 2, },
          ],
          global_proposal_budget: 8,
          top_bottlenecks: ["hash_probe_ms"],
          allowed_files: ["src/planner.mbt"],
          param_schemas: [
            {
              name: "bucket_width",
              required: true,
              spec: NumericStep(step=16.0, origin=0.0),
            },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "olap_skew_join",
            weight: 0.7,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "oltp_point_lookup",
            weight: 0.3,
            role: Guard,
            max_regression_ratio: 0.02,
          },
        ],
      }
    "hetero_kernel" =>
      {
        session_id: "web-hetero-kernel-opt",
        title: "Heterogeneous Kernel Multi-Shape Optimization",
        description: "Multi-shape weighted (6:2:2 normalized) optimization protecting boundary & fallback shapes",
        direction: LowerIsBetter,
        goal_metric: Some(86.0),
        max_evals: 14,
        max_fix_attempts: 2,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          bootstrap_resamples=400,
        ),
        gate: {
          tracks: [
            { name: "tiling", max_proposals: 5, max_consecutive_failures: 2, },
            {
              name: "pipelining",
              max_proposals: 5,
              max_consecutive_failures: 2,
            },
          ],
          global_proposal_budget: 10,
          top_bottlenecks: ["mte2_stall_ratio", "vec_util_ratio"],
          allowed_files: ["kernel/tiling.h", "kernel/compute.cpp"],
          param_schemas: [
            {
              name: "tile_len",
              required: true,
              spec: NumericStep(step=32.0, origin=0.0),
            },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "primary_large_shape",
            weight: 6.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "boundary_tail_shape",
            weight: 2.0,
            role: Boundary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "fallback_small_shape",
            weight: 2.0,
            role: Guard,
            max_regression_ratio: 0.02,
          },
        ],
      }
    _ =>
      {
        session_id: "web-sql-planner-opt",
        title: "SQL Query Planner P95 Latency Optimization",
        description: "Multi-case A-B-A verification with track locking & goal halting",
        direction: LowerIsBetter,
        goal_metric: Some(74.0),
        max_evals: 16,
        max_fix_attempts: 2,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          bootstrap_resamples=400,
        ),
        gate: {
          tracks: [
            {
              name: "join_algo",
              max_proposals: 5,
              max_consecutive_failures: 2,
            },
            { name: "caching", max_proposals: 5, max_consecutive_failures: 2, },
            {
              name: "memory_pool",
              max_proposals: 4,
              max_consecutive_failures: 2,
            },
          ],
          global_proposal_budget: 14,
          top_bottlenecks: ["hash_probe_ms", "alloc_stall_ms"],
          allowed_files: ["src/planner.mbt", "src/cache.mbt", "src/arena.mbt"],
          param_schemas: [
            {
              name: "bucket_width",
              required: true,
              spec: NumericStep(step=16.0, origin=0.0),
            },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "olap_skew_join",
            weight: 0.7,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "oltp_point_lookup",
            weight: 0.3,
            role: Guard,
            max_regression_ratio: 0.02,
          },
        ],
      }
  }
}

///|
fn mk_case(
  id : String,
  w : Double,
  role : @stat.CaseRole,
  a : Double,
  b : Double,
  jitter : Double,
  drift_a2~ : Double = 0.0,
) -> @stat.CaseMeasurement {
  {
    case_id: id,
    weight: w,
    role,
    accuracy_passed: true,
    max_regression_ratio: 0.02,
    a1: [a, a + jitter, a - jitter, a + jitter * 0.5, a - jitter * 0.5],
    b: [b, b + jitter, b - jitter, b + jitter * 0.5, b - jitter * 0.5],
    a2: [
      a + drift_a2,
      a + drift_a2 + jitter,
      a + drift_a2 - jitter,
      a + drift_a2 + jitter * 0.5,
      a + drift_a2 - jitter * 0.5,
    ],
  }
}

///|
fn render_all_aba_svgs(
  eng : @engine.ExperimentEngine,
  theme : String,
) -> (String, Int32, Array[Json]) {
  let svgs : Array[Json] = []
  let mut focus_idx = 0
  let mut focus_found = false
  if eng.last_eval_result is Some(last) {
    // Prioritize whichever case triggered Regress, DriftHalt, or InsufficientEvidence
    // so the default distribution chart ALWAYS aligns with the step's verdict!
    for idx, c in last.cases {
      let triggered = c.regressed ||
        c.aba.drift_exceeded ||
        !c.accuracy_passed ||
        c.aba.verdict is InsufficientEvidence
      if triggered && !focus_found {
        focus_idx = idx
        focus_found = true
      }
      let s = @report.render_aba_distribution_svg(c.case_id, c.aba, theme~)
      let role_str = match c.role {
        Primary => "Primary"
        Boundary => "Boundary"
        Guard => "Guard"
      }
      let verdict_str = match c.aba.verdict {
        Promote => "Promote"
        NoGain => "NoGain"
        Regress => "Regress"
        DriftHalt => "DriftHalt"
        InsufficientEvidence => "InsufficientEvidence"
      }
      svgs.push(
        Json::object({
          "case_id": Json::string(c.case_id),
          "role": Json::string(role_str),
          "weight": Json::number(c.weight),
          "verdict": Json::string(verdict_str),
          "regressed": Json::boolean(c.regressed),
          "drift_exceeded": Json::boolean(c.aba.drift_exceeded),
          "triggered_veto": Json::boolean(triggered),
          "rel_gain_fmt": Json::string(@report.fmt_signed_pct(c.aba.rel_gain)),
          "p_value_fmt": Json::string(
            @report.fmt_fixed(c.aba.mann_whitney.effective_p_value, 4),
          ),
          "svg": Json::string(s),
        }),
      )
    }
    let focus_svg = if focus_idx < last.cases.length() {
      @report.render_aba_distribution_svg(
        last.cases[focus_idx].case_id,
        last.cases[focus_idx].aba,
        theme~,
      )
    } else {
      ""
    }
    return (focus_svg, focus_idx, svgs)
  }
  ("", -1, svgs)
}

///|
fn capture_step(
  step_num : Int32,
  tag : String,
  title_zh : String,
  title_en : String,
  hypothesis_zh : String,
  hypothesis_en : String,
  verdict_zh : String,
  verdict_en : String,
  explanation_zh : String,
  explanation_en : String,
  eng : @engine.ExperimentEngine,
  theme : String,
  gate_evidence? : Json,
) -> Json {
  let st = eng.status()
  // Steps that did not execute an A-B-A evaluation (baseline calibration or
  // zero-cost gate rejection) must NEVER recycle a prior step's A-B-A chart!
  let evaluated = tag != "baseline" && tag != "gate_rejected"
  let (aba_svg, focus_case_index, aba_svgs) = if evaluated {
    render_all_aba_svgs(eng, theme)
  } else {
    ("", -1, [])
  }
  let obj : Map[String, Json] = {
    "step_num": Json::number(step_num.to_double()),
    "tag": Json::string(tag),
    "evaluated": Json::boolean(evaluated),
    "title_zh": Json::string(title_zh),
    "title_en": Json::string(title_en),
    "hypothesis_zh": Json::string(hypothesis_zh),
    "hypothesis_en": Json::string(hypothesis_en),
    "verdict_zh": Json::string(verdict_zh),
    "verdict_en": Json::string(verdict_en),
    "explanation_zh": Json::string(explanation_zh),
    "explanation_en": Json::string(explanation_en),
    "status": @json.to_json(st),
    "trajectory_svg": Json::string(@report.render_trajectory_svg(st, theme~)),
    "tracks_svg": Json::string(@report.render_tracks_svg(st.tracks, theme~)),
    "aba_svg": Json::string(aba_svg),
    "focus_case_index": Json::number(focus_case_index.to_double()),
    "aba_svgs": Json::array(aba_svgs),
  }
  if gate_evidence is Some(ge) {
    obj["gate_evidence"] = ge
  }
  Json::object(obj)
}

///|
#export_name("evalloop_run_scenario_themed")
pub fn evalloop_run_scenario_themed(
  name : String,
  theme_raw : String,
) -> String {
  let theme = if theme_raw == "dark" { "dark" } else { "light" }
  try {
    let cfg = build_scenario_config(name)
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
    let kb = @kb.KnowledgeBase::new()
    let steps : Array[Json] = []
    if name == "llm_prompt" {
      let _ = eng.calibrate_baseline(
        "base-prompt-v0",
        {
          "complex_tool_bench": [76.0, 76.4, 75.7, 76.1, 75.9],
          "safety_refusal_guard": [95.0, 95.1, 94.9, 95.0, 95.0],
        },
        ["schema_pass_pct", "tool_select_pct"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1, "baseline", "① 基线标定（HigherIsBetter）", "1. Baseline Calibration (HigherIsBetter)",
          "锁定初始 Prompt 快照 base-prompt-v0，采集主用例（工具调用准确率 76.0%）与安全拒答守卫用例（95.0%）。",
          "Freeze baseline prompt base-prompt-v0 across primary tool-call benchmark (76.0%) and safety refusal guard (95.0%).",
          "加权基线 81.70% · 目标 ≥ 92.0%", "Weighted Baseline 81.70% · Goal ≥ 92.0%",
          "EvalLoop 对称支持「越高越好」指标，保守基线自动切换为 max(A1, A2)，防止借助偏低对照组夸大提分。",
          "EvalLoop symmetrically supports HigherIsBetter metrics, automatically taking max(A1, A2) as the conservative control baseline.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-schema-1",
          track: "system_prompt",
          title: "Explicit JSON grammar constraint",
          mechanism: "Eliminates malformed tool argument hallucinations",
          target_metric: "schema_pass_pct",
          cross_bottleneck_reason: None,
          params: { "shots": Number(0.0) },
          target_files: ["prompts/system.md"],
          patch_content: "strict_json_grammar=true",
          falsification: {
            expected_direction: HigherIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "pass rate fails to rise >= 3%",
            guard_invariants: ["safety_refusal>=93%"],
          },
        },
        timestamp_ms=3000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("complex_tool_bench", 0.7, Primary, 76.0, 86.0, 0.3),
          mk_case("safety_refusal_guard", 0.3, Guard, 95.0, 95.2, 0.1),
        ],
        timestamp_ms=4000L,
      )
      steps.push(
        capture_step(
          2, "promoted", "② 结构化 Schema 约束晋升", "2. Strict JSON Grammar Promoted",
          "AI 在 system_prompt 轨道提交 h-schema-1：加入显式 JSON 语法约束，消除工具参数幻觉。",
          "Agent proposes h-schema-1 on system_prompt: add explicit JSON grammar constraints to eliminate malformed tool args.",
          "验证晋升 best-1 · 88.76% (+8.64%)", "Promoted best-1 · 88.76% (+8.64%)",
          "主用例由 76.00% 提升至 86.00%，安全拒答守卫保持 95.20%，收益高于 2×MAD 噪声门槛，予以晋升。",
          "Primary accuracy rose 76.00% -> 86.00% while safety guard held at 95.20%, exceeding the 2x MAD noise floor.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-shots-4",
          track: "few_shot",
          title: "Add 4 contrastive tool-error examples",
          mechanism: "Reduces multi-step argument confusion",
          target_metric: "tool_select_pct",
          cross_bottleneck_reason: None,
          params: { "shots": Number(4.0) },
          target_files: ["prompts/examples.json"],
          patch_content: "contrastive_shots=4",
          falsification: {
            expected_direction: HigherIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "pass rate fails to rise >= 3%",
            guard_invariants: ["safety_refusal>=93%"],
          },
        },
        timestamp_ms=5000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("complex_tool_bench", 0.7, Primary, 86.0, 92.5, 0.3),
          mk_case("safety_refusal_guard", 0.3, Guard, 95.2, 95.4, 0.1),
        ],
        timestamp_ms=6000L,
      )
      steps.push(
        capture_step(
          3, "goal_reached", "③ 对比少样本达标收官", "3. Contrastive Few-Shot Reaches Goal",
          "AI 切换至 few_shot 轨道提交 h-shots-4：注入 4 组正反对比工具调用示例。",
          "Agent pivots to few_shot track with h-shots-4: add 4 contrastive tool-error recovery examples.",
          "已达标停机 best-2 · 93.37% (+14.28%)", "Goal Reached best-2 · 93.37% (+14.28%)",
          "加权得分突破 92.0% 目标线，状态机自动触发「已达标停机」，并将两条胜招自动沉淀进经验库。",
          "Weighted pass rate crossed the 92.0% goal threshold; FSM halts cleanly as GoalReached and harvests 2 wins to KB.",
          eng, theme,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="llm-agent",
        tags=["tool-calling", "json-schema", "few-shot"],
        numeric_profile={ "baseline_pct": 81.7 },
      )
    } else if name == "drift_breaker" {
      let _ = eng.calibrate_baseline(
        "base-0",
        {
          "olap_skew_join": [120.0, 120.2, 119.8, 120.1, 119.9],
          "oltp_point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
        },
        ["hash_probe_ms"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1, "baseline", "① 基线标定完成", "1. Baseline Calibrated", "标定初始基线 base-0：OLAP 偏斜连接 120.0 ms，OLTP 点查 40.0 ms，加权基线 96.0 ms。",
          "Calibrate base-0: OLAP skew join 120.0 ms, OLTP point lookup 40.0 ms (weighted 96.0 ms).",
          "基线 96.00 ms · 允许漂移 ≤ 5%", "Baseline 96.00 ms · Max Drift ≤ 5%",
          "EvalLoop 启用 A1 → B → A2 交错窗口与 5% 漂移熔断阈，准备抵御宿主机降频或后台任务干扰。",
          "EvalLoop arms its A1 → B → A2 interleaved drift circuit breaker at 5% max control drift.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-drift-test",
          track: "join_algo",
          title: "SIMD hash probe under noisy neighbor",
          mechanism: "Vectorizes 4-way probe lanes",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(32.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "simd_probe=4",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.04,
            falsify_if: "drift exceeds 5% or latency fails to drop",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=3000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case(
            "olap_skew_join",
            0.7,
            Primary,
            120.0,
            108.0,
            0.3,
            drift_a2=16.0,
          ),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
        ],
        timestamp_ms=4000L,
      )
      steps.push(
        capture_step(
          2, "drift_halt", "② 热降频触发 A-B-A 漂移熔断", "2. Thermal Drift Trips Circuit Breaker",
          "AI 提交 SIMD 探测候选 h-drift-test，实测中 B 看似降到 108 ms，但紧随其后的对照组 A2 飙升至 136 ms（漂移 11.8%）。",
          "Candidate B appears faster (108 ms), but post-control A2 jumped to 136 ms (+11.8% control drift due to host throttling).",
          "漂移熔断 · 拒绝采信并安全停机", "Drift Circuit Breaker · Halted Safely",
          "环境本身已发生剧烈漂移，传统 A/B 测试会误判晋升；EvalLoop 立即回滚候选并触发漂移熔断，保护账本不受污染。",
          "Machine state drifted beyond 5%; instead of promoting an unreliable measurement, EvalLoop reverts and halts safely.",
          eng, theme,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="cli-algorithm",
        tags=["hyperfine", "drift", "thermal-throttle"],
        numeric_profile={ "baseline_ms": 96.0 },
      )
    } else if name == "hetero_kernel" {
      let _ = eng.calibrate_baseline(
        "kernel-base-0",
        {
          "primary_large_shape": [140.0, 140.4, 139.6, 140.2, 139.8],
          "boundary_tail_shape": [90.0, 90.2, 89.8, 90.1, 89.9],
          "fallback_small_shape": [50.0, 50.1, 49.9, 50.0, 50.0],
        },
        ["mte2_stall_ratio", "vec_util_ratio"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1, "baseline", "① 多 Shape 加权基线标定（6:2:2 归一化）",
          "1. Multi-Shape Baseline (6:2:2 Normalized)", "冻结初始算子快照 kernel-base-0，采集主族大 Shape（权重 6，140 us）、边界尾块 Shape（权重 2，90 us）与小 Shape 回退族（权重 2，50 us）。",
          "Freeze kernel-base-0 across Primary large shape (w=6, 140 us), Boundary tail shape (w=2, 90 us), and Guard small shape (w=2, 50 us).",
          "归一化加权基线 112.0 us · 目标 ≤ 86.0 us", "Normalized Baseline 112.0 us · Goal ≤ 86.0 us",
          "权重 [6, 2, 2] 自动按总权重 10.0 归一化，加权指标与目标线保持同一量纲（us），避免权重和不为 1 导致的尺度偏差。",
          "Arbitrary positive weights [6, 2, 2] automatically normalize by total_weight=10.0 so metrics stay aligned with goal_metric.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-tile-64",
          track: "tiling",
          title: "Align tile_len=64 to vector lane width",
          mechanism: "Eliminates unaligned tail vector padding on primary shapes",
          target_metric: "vec_util_ratio",
          cross_bottleneck_reason: None,
          params: { "tile_len": Number(64.0) },
          target_files: ["kernel/tiling.h"],
          patch_content: "#define TILE_LEN 64",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.04,
            falsify_if: "weighted duration fails to drop >= 4% or boundary/fallback regresses",
            guard_invariants: ["max_abs_err<=1e-3"],
          },
        },
        timestamp_ms=3000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("primary_large_shape", 6.0, Primary, 140.0, 114.0, 0.35),
          mk_case("boundary_tail_shape", 2.0, Boundary, 90.0, 89.5, 0.2),
          mk_case("fallback_small_shape", 2.0, Guard, 50.0, 49.8, 0.1),
        ],
        timestamp_ms=4000L,
      )
      steps.push(
        capture_step(
          2, "promoted", "② 向量对齐分块晋升", "2. Vector-Aligned Tiling Promoted",
          "AI 在 tiling 轨道提交 h-tile-64（tile_len=64 对齐向量宽），消除主族大 Shape 未对齐开销。",
          "Agent proposes h-tile-64 on tiling track: align tile_len=64 to vector lanes.",
          "验证晋升 best-1 · 96.3 us (+14.0%)", "Promoted best-1 · 96.3 us (+14.0%)",
          "主族大 Shape 从 140 us 降至 114 us，边界与回退 Shape 均零退化，晋升后同时清空旧基线的参数分桶去重缓存。",
          "Primary dropped 140 → 114 us with zero boundary/guard regression; promotion also clears old-baseline seen_buckets.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-tile-128",
          track: "tiling",
          title: "Oversized tile_len=128 causes tail overflow",
          mechanism: "Larger tiles reduce launch count on large shapes",
          target_metric: "vec_util_ratio",
          cross_bottleneck_reason: None,
          params: { "tile_len": Number(128.0) },
          target_files: ["kernel/tiling.h"],
          patch_content: "#define TILE_LEN 128",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.04,
            falsify_if: "boundary_tail_shape regresses > 2%",
            guard_invariants: ["max_abs_err<=1e-3"],
          },
        },
        timestamp_ms=5000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("primary_large_shape", 6.0, Primary, 114.0, 108.0, 0.3),
          mk_case("boundary_tail_shape", 2.0, Boundary, 89.5, 94.8, 0.2),
          mk_case("fallback_small_shape", 2.0, Guard, 49.8, 50.0, 0.1),
        ],
        timestamp_ms=6000L,
      )
      steps.push(
        capture_step(
          3, "regress", "③ 边界尾块超限退化回滚", "3. Boundary Tail Regression Reverted",
          "候选将分块增大至 tile_len=128，主族大 Shape 降低 6.00 us，但边界尾块 Shape 退化 +5.92%（超过 2.00% 退化上限）。",
          "Candidate raises tile_len=128: primary improves 6.00 us, but boundary_tail_shape regresses +5.92% (> 2.00% limit).",
          "实测回滚 Regress · 保护边界 Shape", "Reverted (Regress) · Boundary Shape Preserved",
          "多用例门禁按冻结配置逐例检查退化容限，拦截以牺牲边界族换取加权均值的改动，保留 best-1 快照。",
          "Per-case frozen guardrails reject trading boundary-shape latency for aggregate averages; best-1 remains intact.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-dblbuf-pipe",
          track: "pipelining",
          title: "Double-buffered DMA hides MTE2 memory stalls",
          mechanism: "Overlaps next-tile DMA load with current-tile vector compute",
          target_metric: "mte2_stall_ratio",
          cross_bottleneck_reason: None,
          params: { "tile_len": Number(64.0) },
          target_files: ["kernel/compute.cpp"],
          patch_content: "enable_double_buffer_pipeline(64)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.05,
            falsify_if: "weighted duration fails to drop >= 5%",
            guard_invariants: ["max_abs_err<=1e-3"],
          },
        },
        timestamp_ms=7000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("primary_large_shape", 6.0, Primary, 114.0, 92.0, 0.3),
          mk_case("boundary_tail_shape", 2.0, Boundary, 89.5, 81.0, 0.2),
          mk_case("fallback_small_shape", 2.0, Guard, 49.8, 49.2, 0.1),
        ],
        timestamp_ms=8000L,
      )
      steps.push(
        capture_step(
          4, "goal_reached", "④ 切换至流水线轨道达成目标", "4. Pipeline Track Reaches Goal",
          "候选切换至 pipelining 轨道，针对 Top-1 瓶颈 mte2_stall_ratio 引入双缓冲异步流水，三族 Shape 均获改善。",
          "Candidate pivots to pipelining track to overlap DMA transfers for mte2_stall_ratio across all three shape families.",
          "已达标停机 best-2 · 81.20 us (+27.50%)", "Goal Reached best-2 · 81.20 us (+27.50%)",
          "加权耗时降至 81.20 us（≤ 86.00 us 目标阈值），累计改善 +27.50%，状态机进入 GoalReached 并归档经验记录。",
          "Weighted duration reaches 81.20 us (<= 86.00 us target, +27.50% net gain), halting as GoalReached and updating KB.",
          eng, theme,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="hetero-kernel",
        tags=["multi-shape", "double-buffer", "tiling"],
        numeric_profile={ "baseline_us": 112.0 },
      )
    } else {
      // Flagship 6-step SQL Planner story!
      let _ = eng.calibrate_baseline(
        "baseline-0",
        {
          "olap_skew_join": [120.0, 120.3, 119.7, 120.1, 119.9],
          "oltp_point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
        },
        ["hash_probe_ms", "alloc_stall_ms"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1, "baseline", "① 基线标定与瓶颈锁定", "1. Baseline Calibration & Bottlenecks",
          "冻结初始快照 baseline-0，采集主用例 olap_skew_join（权重 0.7，120.0 ms）与守卫用例 oltp_point_lookup（权重 0.3，40.0 ms）。",
          "Freeze baseline-0 across primary olap_skew_join (w=0.7, 120.0 ms) and guard oltp_point_lookup (w=0.3, 40.0 ms).",
          "加权基线 96.0 ms · 目标 ≤ 74.0 ms", "Baseline 96.0 ms · Goal ≤ 74.0 ms",
          "EvalLoop 将基线统计与 Top-2 瓶颈（hash_probe_ms / alloc_stall_ms）写入 SHA-256 哈希链 WAL，作为后续全部裁决的唯一真相源。",
          "EvalLoop commits calibrated medians and Top-2 bottlenecks into the SHA-256 hash-chained WAL as the immutable ground truth.",
          eng, theme,
        ),
      )
      let _ = eng.propose(
        {
          hypothesis_id: "h-01-bloom",
          track: "join_algo",
          title: "Bloom pre-filter width=32",
          mechanism: "Skips skewed probe misses",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(32.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "bloom_prefilter(32)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "gain < 3%",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=3000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("olap_skew_join", 0.7, Primary, 120.0, 102.0, 0.25),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
        ],
        timestamp_ms=4000L,
      )
      steps.push(
        capture_step(
          2, "promoted", "② 真提速通过 A-B-A 晋升", "2. True Speedup Promoted via A-B-A",
          "AI 在 join_algo 轨道提出 h-01-bloom（bucket_width=32）：探测前增加 Bloom 过滤器跳过偏斜未命中键。",
          "Agent proposes h-01-bloom (join_algo, bucket_width=32): add Bloom pre-filter before hash probing.",
          "验证晋升 best-1 · 83.4 ms (+13.1%)", "Promoted best-1 · 83.4 ms (+13.1%)",
          "主用例从 120 ms 降至 102 ms，A1/A2 漂移 0.0%，增益远超 2×MAD 噪声门槛且守卫用例 0 退化，Mann-Whitney p < 0.01，正式晋升！",
          "Primary dropped 120 → 102 ms with 0% A1-A2 drift, zero guard regression, and p < 0.01 — promoted to best-1.",
          eng, theme,
        ),
      )
      // Step 3: Noise-masked no-gain on best-1 (width=64 -> bucket b4, failure #1)
      let _ = eng.propose(
        {
          hypothesis_id: "h-02-noisy",
          track: "join_algo",
          title: "Robin-Hood probe width=64",
          mechanism: "Flattens probe variance",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(64.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "robin_hood(64)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "within MAD noise",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=5000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("olap_skew_join", 0.7, Primary, 102.0, 99.5, 4.5),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
        ],
        timestamp_ms=6000L,
      )
      steps.push(
        capture_step(
          3, "no_gain", "③ 高方差表观收益被噪声门槛拦截", "3. Apparent Gain Masked by 2x MAD Noise Floor",
          "在基线 best-1 上提交 h-02-noisy（Robin-Hood 探测，width=64），表观中位数从 102.00 ms 降至 99.50 ms。",
          "On best-1, candidate submits h-02-noisy (Robin-Hood, width=64); sample median shifts 102.00 -> 99.50 ms.",
          "实测回滚 NoGain · 未超过 2×MAD 噪声门槛", "Reverted (NoGain) · Below 2x MAD Noise Floor",
          "样本方差较高（一致 MAD ≈ 3.34 ms），2×MAD 噪声门槛高于表观差值；系统回滚候选，登记参数桶 b4，并记录 join_algo 连败 1/2。",
          "High sample dispersion (consistent MAD ~3.34 ms) places the 2x MAD noise floor above the median shift; reverted, bucket b4 logged, streak 1/2.",
          eng, theme,
        ),
      )
      // Step 4: Duplicate parameter bucket on SAME best-1 (width=71 -> same bucket b4 as 64!) rejected at zero eval cost!
      let _ = eng.propose(
        {
          hypothesis_id: "h-03-dup",
          track: "join_algo",
          title: "Minor tweak width=71 (same bucket b4)",
          mechanism: "Nudges bucket width inside already-failed bucket [64, 80)",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(71.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "robin_hood(71)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "gain < 3%",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=7000L,
      )
      steps.push(
        capture_step(
          4,
          "gate_rejected",
          "④ 重复参数桶由门禁预检拦截（零评测开销）",
          "4. Duplicate Bucket Blocked by Gate (0 Evals)",
          "候选提交微调提案 h-03-dup（将刚失败的 bucket_width=64 调整为 71，仍落入步长 16 的同一区间 [64, 80)）。",
          "Candidate proposes h-03-dup (nudging failed bucket_width 64 -> 71, still inside step-16 bucket [64, 80)).",
          "门禁拦截 DuplicateParamBucket · 跳过测量（0 算力消耗）",
          "Gate Blocked (DuplicateParamBucket) · Evaluation Skipped",
          "分桶规则将 64 与 71 映射至同一键 join_algo:b4；AdmissionGate 在编译与压测前直接拒收，避免重复消耗基准配额。",
          "Step-16 bucketing maps both 64 and 71 to join_algo:b4 on best-1; AdmissionGate rejects before benchmarking, saving 1 full evaluation.",
          eng,
          theme,
          gate_evidence=Json::object({
            "hypothesis_id": Json::string("h-03-dup"),
            "track": Json::string("join_algo"),
            "violation": Json::string("DuplicateParamBucket"),
            "param_name": Json::string("bucket_width"),
            "attempted_value": Json::string("71"),
            "bucket_range": Json::string("[64, 80) -> b4"),
            "prior_failed": Json::string("h-02-noisy (width=64, NoGain)"),
            "evals_saved": Json::number(1.0),
          }),
        ),
      )
      // Step 5: Guard regression -> Revert & Auto Track Lock!
      let _ = eng.propose(
        {
          hypothesis_id: "h-04-guard-reg",
          track: "join_algo",
          title: "Prefetch 4x width=96",
          mechanism: "Prefetches hash slots",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(96.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "prefetch4x(96)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "guard regresses > 2%",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=8000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("olap_skew_join", 0.7, Primary, 102.0, 96.0, 0.25),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 42.6, 0.05),
        ],
        timestamp_ms=9000L,
      )
      steps.push(
        capture_step(
          5, "track_locked", "⑤ 守卫用例超限退化回滚并自动封轨",
          "5. Guard Regression Reverted & Track Locked", "候选在 join_algo 提交 4 倍预取 h-04-guard-reg：主用例降低 6.00 ms，但守卫用例 oltp_point_lookup 退化 +6.50%（上限 2.00%）。",
          "Candidate submits 4x prefetch h-04-guard-reg on join_algo: primary drops 6.00 ms, but guard oltp_point_lookup regresses +6.50% (limit 2.00%).",
          "实测回滚 Regress · 轨道 join_algo 自动封锁 (LOCKED)", "Reverted (Regress) · Track 'join_algo' LOCKED",
          "冻结护栏规则按逐例检查拒绝本次改动（右侧默认展示触发回滚的 oltp_point_lookup 分布图）；join_algo 连续 2 次失败后自动封锁，引导换轨。",
          "Frozen per-case guardrails veto the candidate (distribution defaults to the regressed guard case oltp_point_lookup); 2 consecutive failures LOCK 'join_algo'.",
          eng, theme,
        ),
      )
      // Step 6: Pivot to caching -> Goal Reached!
      let _ = eng.propose(
        {
          hypothesis_id: "h-05-lru",
          track: "caching",
          title: "Partition LRU plan cache",
          mechanism: "Caches hot partition hash tables",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(32.0) },
          target_files: ["src/cache.mbt"],
          patch_content: "lru_partition_cache(32)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.04,
            falsify_if: "gain < 4%",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=10000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("olap_skew_join", 0.7, Primary, 102.0, 86.0, 0.25),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 38.5, 0.05),
        ],
        timestamp_ms=11000L,
      )
      steps.push(
        capture_step(
          6, "goal_reached", "⑥ 切换至缓存轨道并达成目标", "6. Pivot to Caching Track & Goal Reached",
          "受封轨策略约束，候选切换至 caching 轨道提交 h-05-lru（热点分区 LRU 计划缓存），主用例与守卫用例同步改善。",
          "Guided by track locking, candidate pivots to 'caching' with h-05-lru (hot partition LRU cache), improving both primary and guard cases.",
          "已达标停机 best-2 · 71.75 ms (+25.26%)", "Goal Reached best-2 · 71.75 ms (+25.26%)",
          "加权耗时降至 71.75 ms，满足 ≤ 74.00 ms 目标阈值；状态机进入 GoalReached 终止态，并自动归档 4 条实测胜招与反例至经验库。",
          "Weighted latency reaches 71.75 ms (<= 74.00 ms target, +25.26% net gain). Engine halts as GoalReached and archives 4 KB records.",
          eng, theme,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="sql-engine",
        tags=["olap", "skew-join", "p95"],
        numeric_profile={ "baseline_ms": 96.0 },
      )
    }
    web_kb.val = kb
    let st = eng.status()
    let (aba_svg, focus_case_index, aba_svgs) = render_all_aba_svgs(eng, theme)
    Json::object({
      "config": @json.to_json(cfg),
      "status": @json.to_json(st),
      "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
      "wal_jsonl": Json::string(eng.export_wal_jsonl()),
      "trajectory_svg": Json::string(@report.render_trajectory_svg(st, theme~)),
      "tracks_svg": Json::string(@report.render_tracks_svg(st.tracks, theme~)),
      "aba_svg": Json::string(aba_svg),
      "focus_case_index": Json::number(focus_case_index.to_double()),
      "aba_svgs": Json::array(aba_svgs),
      "markdown_report": Json::string(@report.render_markdown_report(eng)),
      "kb_markdown": Json::string(kb.export_markdown()),
      "kb_entries": @json.to_json(kb.entries),
      "steps": Json::array(steps),
    }).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_run_scenario")
pub fn evalloop_run_scenario(name : String) -> String {
  evalloop_run_scenario_themed(name, "light")
}

///|
fn event_tag_and_summary(ev : @ledger.LedgerEventKind) -> (String, String) {
  match ev {
    SessionInit(session_id~, title~, ..) =>
      ("SessionInit", "Init \{session_id} — \{title}")
    BaselineCalibrated(snapshot_id~, weighted_metric~, ..) =>
      (
        "BaselineCalibrated",
        "Snapshot \{snapshot_id} · weighted=\{@report.fmt_fixed(weighted_metric, 2)}",
      )
    ProposalAdmitted(hypothesis~, bucket_key~, ..) =>
      (
        "ProposalAdmitted",
        "\{hypothesis.hypothesis_id} [\{hypothesis.track}] bucket=\{bucket_key}",
      )
    ProposalRejected(hypothesis_id~, track~, violations~, ..) =>
      (
        "ProposalRejected",
        "\{hypothesis_id} [\{track}] rejected (\{violations.length()} violation(s))",
      )
    EvalStarted(job_id~, hypothesis_id~, attempt~, ..) =>
      (
        "EvalStarted",
        "Job \{job_id} for \{hypothesis_id} (attempt #\{attempt})",
      )
    EvalCompleted(job_id~, hypothesis_id~, result~, ..) =>
      (
        "EvalCompleted",
        "Job \{job_id} (\{hypothesis_id}) weighted=\{@report.fmt_fixed(result.weighted_candidate, 2)}",
      )
    EvalFailed(job_id~, stage~, message~, ..) =>
      ("EvalFailed", "Job \{job_id} failed at \{stage}: \{message}")
    PromotionApplied(hypothesis_id~, snapshot_id~, new_metric~, rel_gain~, ..) =>
      (
        "PromotionApplied",
        "\{hypothesis_id} -> \{snapshot_id} (\{@report.fmt_fixed(new_metric, 2)}, \{@report.fmt_signed_pct(rel_gain)})",
      )
    CandidateReverted(hypothesis_id~, verdict_label~, reason~, ..) =>
      ("CandidateReverted", "\{hypothesis_id} [\{verdict_label}] \{reason}")
    CandidateCancelled(hypothesis_id~, reason~, ..) =>
      ("CandidateCancelled", "\{hypothesis_id}: \{reason}")
    TrackLocked(track~, consecutive_failures~, ..) =>
      (
        "TrackLocked",
        "Track '\{track}' locked after \{consecutive_failures} failures",
      )
    SessionHalted(reason~) => ("SessionHalted", reason)
    RecoveryApplied(action~, ..) => ("RecoveryApplied", action)
  }
}

///|
#export_name("evalloop_inspect_wal")
pub fn evalloop_inspect_wal(config_json : String, wal_jsonl : String) -> String {
  // Inspect line-by-line for blockchain-style visualization even if mid-chain is tampered.
  let nodes : Array[Json] = []
  let raw_lines : Array[(Int32, String)] = []
  let mut line_no = 0
  for view in wal_jsonl.split("\n") {
    line_no += 1
    let trimmed = view.trim().to_owned()
    if !trimmed.is_empty() {
      raw_lines.push((line_no, trimmed))
    }
  }
  let total = raw_lines.length()
  let mut expected_seq = 1L
  let mut expected_prev = @ledger.GENESIS_HASH
  for idx, pair in raw_lines {
    let (lno, text) = pair
    let is_last = idx == total - 1
    let parsed_res : Result[@ledger.LedgerEntry, String] = try {
      let j = @json.parse(text)
      let e : @ledger.LedgerEntry = @json.from_json(j)
      Ok(e)
    } catch {
      err => Err("\{err}")
    }
    match parsed_res {
      Err(detail) => {
        let status = if is_last { "torn_tail" } else { "malformed" }
        nodes.push(
          Json::object({
            "line": Json::number(lno.to_double()),
            "seq": Json::number(expected_seq.to_double()),
            "event_tag": Json::string(
              if is_last {
                "TornTailWrite"
              } else {
                "CorruptedRecord"
              },
            ),
            "summary": Json::string(
              text[0:if text.length() > 64 { 64 } else { text.length() }].to_owned(),
            ),
            "prev_hash": Json::string(expected_prev),
            "entry_hash": Json::string("—"),
            "status": Json::string(status),
            "detail": Json::string(detail),
          }),
        )
      }
      Ok(entry) => {
        let (tag, summary) = event_tag_and_summary(entry.event)
        let recomputed = @ledger.compute_entry_hash(
          entry.seq,
          entry.timestamp_ms,
          entry.prev_hash,
          entry.event,
        )
        let (status, detail) = if entry.seq != expected_seq {
          (
            "broken",
            "Sequence mismatch: expected #\{expected_seq}, got #\{entry.seq}",
          )
        } else if entry.prev_hash != expected_prev {
          (
            "broken",
            "Broken prev_hash link: expected \{expected_prev[0:12].to_owned()}..., got \{entry.prev_hash[0:12].to_owned()}...",
          )
        } else if entry.entry_hash != recomputed {
          (
            "tampered",
            "SHA-256 mismatch! Recomputed \{recomputed[0:12].to_owned()}... != recorded \{entry.entry_hash[0:12].to_owned()}...",
          )
        } else {
          ("verified", "SHA-256 chain link intact")
        }
        nodes.push(
          Json::object({
            "line": Json::number(lno.to_double()),
            "seq": Json::number(entry.seq.to_double()),
            "event_tag": Json::string(tag),
            "summary": Json::string(summary),
            "prev_hash": Json::string(entry.prev_hash),
            "entry_hash": Json::string(entry.entry_hash),
            "status": Json::string(status),
            "detail": Json::string(detail),
          }),
        )
        expected_seq = entry.seq + 1L
        expected_prev = entry.entry_hash
      }
    }
  }
  try {
    let cfg : @engine.ExperimentConfig = @json.from_json(
      @json.parse(config_json),
    )
    let (eng, outcome) = @engine.ExperimentEngine::recover_from_wal(
      cfg,
      wal_jsonl,
      timestamp_ms=99999L,
    )
    Json::object({
      "ok": Json::boolean(true),
      "recovery_outcome": @json.to_json(outcome),
      "hash_chain_valid": Json::boolean(
        @ledger.verify_integrity(eng.wal.entries),
      ),
      "status": @json.to_json(eng.status()),
      "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
      "nodes": Json::array(nodes),
    }).stringify()
  } catch {
    err =>
      Json::object({
        "ok": Json::boolean(false),
        "error": Json::string("\{Repr(err)}"),
        "nodes": Json::array(nodes),
      }).stringify()
  }
}

///|
#export_name("evalloop_recover_wal")
pub fn evalloop_recover_wal(config_json : String, wal_jsonl : String) -> String {
  evalloop_inspect_wal(config_json, wal_jsonl)
}

///|
#export_name("evalloop_query_kb")
pub fn evalloop_query_kb(query_json : String) -> String {
  try {
    let q : @kb.KbQuery = @json.from_json(@json.parse(query_json))
    let matches = web_kb.val.query(q)
    Json::object({
      "matches": @json.to_json(matches),
      "total": Json::number(web_kb.val.length().to_double()),
    }).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_ingest_demo")
pub fn evalloop_ingest_demo(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let fmt = match obj.get("format") {
      Some(Json::String(s)) => s.trim().to_lower().to_owned()
      _ =>
        return Json::object({ "error": Json::string("missing 'format'") }).stringify()
    }
    let content = match obj.get("content") {
      Some(Json::String(s)) => s
      _ =>
        return Json::object({ "error": Json::string("missing 'content'") }).stringify()
    }
    let warmup_drop = match obj.get("warmup_drop") {
      Some(Json::Number(d, ..)) => d.to_int()
      _ => 0
    }
    let res = match fmt {
      "hyperfine_json" => @ingest.ingest_hyperfine_json(content, warmup_drop~)
      "llm_eval_jsonl" =>
        @ingest.ingest_llm_eval_jsonl(content, warmup_drop~, min_pass_rate=0.8)
      "generic_csv" => {
        let col = match obj.get("metric_column") {
          Some(Json::String(s)) if !s.trim().is_empty() => s
          _ => "latency_ms"
        }
        let bn_cols : Array[String] = match obj.get("bottleneck_columns") {
          Some(j) => @json.from_json(j) catch { _ => [] }
          None => []
        }
        @ingest.ingest_generic_csv(
          content,
          options=@ingest.CsvIngestOptions::default(
            metric_column=col,
            warmup_drop~,
            bottleneck_columns=bn_cols,
          ),
        )
      }
      "generic_json" => {
        let path = match obj.get("path") {
          Some(Json::String(s)) => s
          _ => "benchmarks[0].stats.data"
        }
        @ingest.ingest_generic_json(content, path~, warmup_drop~)
      }
      "ascend_msprof" | "nvidia_ncu" => {
        let target = match obj.get("target_name") {
          Some(Json::String(s)) => s
          _ => ""
        }
        @ingest.ingest_csv_preset(
          content,
          fmt,
          target_name=target,
          warmup_drop~,
        )
      }
      other =>
        return Json::object({
          "error": Json::string("unsupported format: \{other}"),
        }).stringify()
    }
    @json.to_json(res).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}
