///|
let web_mcp_server : Ref[@mcp.EvalLoopMcpServer] = Ref::{
  val: @mcp.EvalLoopMcpServer::new(),
}

///|
let web_kb : Ref[@kb.KnowledgeBase] = Ref::{ val: @kb.KnowledgeBase::new(), }

///|
#export_name("evalloop_version")
pub fn evalloop_version() -> String {
  "0.9.1"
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
    let max_reg : Double? = match obj.get("max_regression_ratio") {
      Some(Json::Number(d, ..)) if d > 0.0 => Some(d)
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
    let svg = match max_reg {
      Some(lim) =>
        @report.render_aba_distribution_svg(
          case_id,
          res,
          theme~,
          direction~,
          max_regression_ratio=lim,
          samples_a1=a1,
          samples_b=b,
          samples_a2=a2,
        )
      None =>
        @report.render_aba_distribution_svg(
          case_id,
          res,
          theme~,
          direction~,
          samples_a1=a1,
          samples_b=b,
          samples_a2=a2,
        )
    }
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
    let min_abs = match obj.get("min_abs_gain") {
      Some(Json::Number(d, ..)) => d
      _ => 0.0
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
      min_abs_gain=min_abs,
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
    let min_cov = match obj.get("min_coverage") {
      Some(Json::Number(d, ..)) => d
      _ => 1.0
    }
    let res = if obj.get("counts") is Some(cj) {
      let counts : @stat.PairedBinaryCounts = @json.from_json(cj)
      @stat.evaluate_paired_binary_counts(
        counts,
        alpha~,
        min_abs_gain=min_abs,
        max_regression=max_reg,
        min_coverage=min_cov,
      )
    } else if obj.get("baseline_jsonl") is Some(Json::String(bj)) &&
      obj.get("candidate_jsonl") is Some(Json::String(cj)) {
      @ingest.ingest_llm_paired_jsonl(
        bj,
        cj,
        alpha~,
        min_abs_gain=min_abs,
        max_regression=max_reg,
        min_coverage=min_cov,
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
    "moonbit_csv_real" =>
      {
        session_id: "moonbit-csv-parser-case-study",
        title: "Pure-MoonBit Telemetry CSV Parser Optimization (Real Native ABBA)",
        description: "End-to-end optimization of a 240k-row pure-MoonBit telemetry parser verified via counterbalanced ABBA + SHA-256 stdout matching",
        direction: LowerIsBetter,
        goal_metric: Some(51.84),
        max_evals: 10,
        max_fix_attempts: 0,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.08,
          noise_multiplier=2.0,
          min_rel_gain=0.03,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
          seed=202612UL,
        ),
        gate: {
          tracks: [
            {
              name: "quick_hacks",
              max_proposals: 4,
              max_consecutive_failures: 2,
            },
            {
              name: "zero_alloc_scanner",
              max_proposals: 4,
              max_consecutive_failures: 2,
            },
          ],
          global_proposal_budget: 8,
          top_bottlenecks: ["heap_alloc_ms", "split_overhead_ms"],
          allowed_files: ["benchmarks/real_case_study/workload/main.mbt"],
          param_schemas: [
            {
              name: "strategy",
              required: true,
              spec: EnumSet(allowed=[
                "skip_odd_shortcut", "prealloc_vec", "single_pass_code_unit",
              ]),
            },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "csv_telemetry_parse",
            weight: 1.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
        ],
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: None,
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
      }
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
          require_significance=true,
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
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: None,
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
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
          require_significance=true,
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
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: None,
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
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
          require_significance=true,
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
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: None,
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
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
          require_significance=true,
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
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: None,
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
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
    accuracy_status: Some(Passed),
    max_regression_ratio: 0.02,
    a1: [
      a - jitter,
      a - jitter * 0.5,
      a - jitter * 0.1,
      a + jitter * 0.1,
      a + jitter * 0.5,
      a + jitter,
    ],
    b: [
      b - jitter,
      b - jitter * 0.5,
      b - jitter * 0.1,
      b + jitter * 0.1,
      b + jitter * 0.5,
      b + jitter,
    ],
    a2: [
      a + drift_a2 - jitter,
      a + drift_a2 - jitter * 0.5,
      a + drift_a2 - jitter * 0.1,
      a + drift_a2 + jitter * 0.1,
      a + drift_a2 + jitter * 0.5,
      a + drift_a2 + jitter,
    ],
  }
}

///|
fn render_all_aba_svgs(
  eng : @engine.ExperimentEngine,
  theme : String,
  raw_meas : Array[@stat.CaseMeasurement],
) -> (String, Int32, Array[Json]) {
  let svgs : Array[Json] = []
  let mut focus_idx = 0
  let mut focus_found = false
  let meas_by_id : Map[String, @stat.CaseMeasurement] = Map([])
  for m in raw_meas {
    meas_by_id[m.case_id] = m
  }
  let spec_by_id : Map[String, @engine.CaseSpec] = Map([])
  for spec in eng.config.cases {
    spec_by_id[spec.case_id] = spec
  }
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
      let max_reg = match spec_by_id.get(c.case_id) {
        Some(sp) => sp.max_regression_ratio
        None => 0.02
      }
      let show_limit = c.role is Guard || c.role is Boundary || c.regressed
      let raw_opt = meas_by_id.get(c.case_id)
      let dir = eng.config.direction
      let s = match (show_limit, raw_opt) {
        (true, Some(m)) =>
          @report.render_aba_distribution_svg(
            c.case_id,
            c.aba,
            theme~,
            direction=dir,
            max_regression_ratio=max_reg,
            samples_a1=m.a1,
            samples_b=m.b,
            samples_a2=m.a2,
            show_title=false,
          )
        (true, None) =>
          @report.render_aba_distribution_svg(
            c.case_id,
            c.aba,
            theme~,
            direction=dir,
            max_regression_ratio=max_reg,
            show_title=false,
          )
        (false, Some(m)) =>
          @report.render_aba_distribution_svg(
            c.case_id,
            c.aba,
            theme~,
            direction=dir,
            samples_a1=m.a1,
            samples_b=m.b,
            samples_a2=m.a2,
            show_title=false,
          )
        (false, None) =>
          @report.render_aba_distribution_svg(
            c.case_id,
            c.aba,
            theme~,
            direction=dir,
            show_title=false,
          )
      }
      let reg_limit_val = match dir {
        LowerIsBetter => c.aba.conservative_baseline * (1.0 + max_reg)
        HigherIsBetter => c.aba.conservative_baseline * (1.0 - max_reg)
      }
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
          "baseline_median": Json::number(c.aba.conservative_baseline),
          "candidate_median": Json::number(c.aba.candidate_median),
          "max_regression_ratio": Json::number(max_reg),
          "regression_limit_value": Json::number(reg_limit_val),
          "rel_gain": Json::number(c.aba.rel_gain),
          "rel_gain_fmt": Json::string(@report.fmt_signed_pct(c.aba.rel_gain)),
          "p_value_fmt": Json::string(
            @report.fmt_fixed(c.aba.mann_whitney.effective_p_value, 4),
          ),
          "ci_low": Json::number(c.aba.bootstrap_diff.abs_gain.low),
          "ci_high": Json::number(c.aba.bootstrap_diff.abs_gain.high),
          "ci_confidence": Json::number(
            c.aba.bootstrap_diff.abs_gain.confidence,
          ),
          "svg": Json::string(s),
        }),
      )
    }
    let focus_svg = if focus_idx < svgs.length() {
      match svgs[focus_idx] {
        Json::Object(m) =>
          match m.get("svg") {
            Some(Json::String(s)) => s
            _ => ""
          }
        _ => ""
      }
    } else {
      ""
    }
    return (focus_svg, focus_idx, svgs)
  }
  ("", -1, svgs)
}

///|
fn render_abba_step_svgs(
  eng : @engine.ExperimentEngine,
  theme : String,
  blocks : Array[@stat.InterleavedBlock],
  accuracy_passed : Bool,
  stdout_note_zh : String,
  stdout_note_en : String,
) -> (String, Int32, Array[Json]) {
  if eng.last_abba_result is Some(abba) && !eng.config.cases.is_empty() {
    let spec = eng.config.cases[0]
    let svg = @report.render_abba_blocks_svg(
      spec.case_id,
      abba,
      blocks,
      accuracy_passed~,
      theme~,
      show_title=false,
      show_footer=false,
    )
    let verdict_str = if !accuracy_passed {
      "AccuracyFailed"
    } else {
      match abba.verdict {
        Promote => "Promote"
        NoGain => "NoGain"
        Regress => "Regress"
        DriftHalt => "DriftHalt"
        InsufficientEvidence => "InsufficientEvidence"
      }
    }
    let item = Json::object({
      "case_id": Json::string(spec.case_id),
      "role": Json::string("Primary"),
      "weight": Json::number(spec.weight),
      "mode": Json::string("abba"),
      "verdict": Json::string(verdict_str),
      "accuracy_passed": Json::boolean(accuracy_passed),
      "stdout_note_zh": Json::string(stdout_note_zh),
      "stdout_note_en": Json::string(stdout_note_en),
      "regressed": Json::boolean(abba.verdict is Regress),
      "drift_exceeded": Json::boolean(false),
      "triggered_veto": Json::boolean(!accuracy_passed),
      "baseline_median": Json::number(abba.baseline_median),
      "candidate_median": Json::number(abba.candidate_median),
      "max_regression_ratio": Json::number(spec.max_regression_ratio),
      "regression_limit_value": Json::number(
        abba.baseline_median * (1.0 + spec.max_regression_ratio),
      ),
      "rel_gain": Json::number(abba.rel_gain),
      "rel_gain_fmt": Json::string(@report.fmt_signed_pct(abba.rel_gain)),
      "p_value_fmt": Json::string(@report.fmt_fixed(abba.wilcoxon_p_value, 4)),
      "ci_low": Json::number(abba.bootstrap_gain.low),
      "ci_high": Json::number(abba.bootstrap_gain.high),
      "ci_confidence": Json::number(abba.bootstrap_gain.confidence),
      "blocks_count": Json::number(abba.blocks_count.to_double()),
      "ab_count": Json::number(abba.ab_count.to_double()),
      "ba_count": Json::number(abba.ba_count.to_double()),
      "svg": Json::string(svg),
    })
    return (svg, 0, [item])
  }
  ("", -1, [])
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
  intent_zh~ : String = "",
  intent_en~ : String = "",
  intent_sub_zh~ : String = "",
  intent_sub_en~ : String = "",
  raw_meas~ : Array[@stat.CaseMeasurement] = [],
  abba_blocks~ : Array[@stat.InterleavedBlock] = [],
  abba_accuracy_passed~ : Bool = true,
  abba_stdout_zh~ : String = "",
  abba_stdout_en~ : String = "",
  gate_evidence? : Json,
  next_preview_zh? : String,
  next_preview_en? : String,
  case_baselines? : Json,
) -> Json {
  let st = eng.status()
  // Steps that did not execute an evaluation (baseline calibration or
  // zero-cost gate rejection) must NEVER recycle a prior step's chart!
  let evaluated = tag != "baseline" && tag != "gate_rejected"
  let (aba_svg, focus_case_index, aba_svgs) = if evaluated {
    if !abba_blocks.is_empty() {
      render_abba_step_svgs(
        eng, theme, abba_blocks, abba_accuracy_passed, abba_stdout_zh, abba_stdout_en,
      )
    } else {
      render_all_aba_svgs(eng, theme, raw_meas)
    }
  } else {
    ("", -1, [])
  }
  let eff_intent_zh = if intent_zh.is_empty() { title_zh } else { intent_zh }
  let eff_intent_en = if intent_en.is_empty() { title_en } else { intent_en }
  let eff_sub_zh = if intent_sub_zh.is_empty() {
    "点击查看该步实验"
  } else {
    intent_sub_zh
  }
  let eff_sub_en = if intent_sub_en.is_empty() {
    "Click to inspect step"
  } else {
    intent_sub_en
  }
  let obj : Map[String, Json] = {
    "step_num": Json::number(step_num.to_double()),
    "tag": Json::string(tag),
    "evaluated": Json::boolean(evaluated),
    "title_zh": Json::string(title_zh),
    "title_en": Json::string(title_en),
    "intent_zh": Json::string(eff_intent_zh),
    "intent_en": Json::string(eff_intent_en),
    "intent_sub_zh": Json::string(eff_sub_zh),
    "intent_sub_en": Json::string(eff_sub_en),
    "hypothesis_zh": Json::string(hypothesis_zh),
    "hypothesis_en": Json::string(hypothesis_en),
    "verdict_zh": Json::string(verdict_zh),
    "verdict_en": Json::string(verdict_en),
    "explanation_zh": Json::string(explanation_zh),
    "explanation_en": Json::string(explanation_en),
    "status": @json.to_json(st),
    "wal_jsonl": Json::string(eng.export_wal_jsonl()),
    "trajectory_svg": Json::string(
      @report.render_trajectory_svg(st, theme~, show_title=false),
    ),
    "tracks_svg": Json::string(@report.render_tracks_svg(st.tracks, theme~)),
    "aba_svg": Json::string(aba_svg),
    "focus_case_index": Json::number(focus_case_index.to_double()),
    "aba_svgs": Json::array(aba_svgs),
  }
  if evaluated {
    if !abba_blocks.is_empty() && eng.last_abba_result is Some(abba) {
      obj["eval_weighted_baseline"] = Json::number(abba.baseline_median)
      obj["eval_weighted_candidate"] = Json::number(abba.candidate_median)
      obj["eval_weighted_rel_gain"] = Json::number(abba.rel_gain)
    } else if eng.last_eval_result is Some(last) {
      obj["eval_weighted_baseline"] = Json::number(last.weighted_baseline)
      obj["eval_weighted_candidate"] = Json::number(last.weighted_candidate)
      obj["eval_weighted_rel_gain"] = Json::number(last.weighted_rel_gain)
    }
  }
  if gate_evidence is Some(ge) {
    obj["gate_evidence"] = ge
  }
  if next_preview_zh is Some(np_zh) {
    obj["next_preview_zh"] = Json::string(np_zh)
  }
  if next_preview_en is Some(np_en) {
    obj["next_preview_en"] = Json::string(np_en)
  }
  if case_baselines is Some(cb) {
    obj["case_baselines"] = cb
  }
  Json::object(obj)
}

///|
/// Seed realistic cross-track historical KB entries alongside scenario-harvested
/// records so feature-weighted similarity retrieval displays a clear score
/// gradient (domain + track + bottleneck + Jaccard tags + RBF baseline profile).
fn seed_differentiated_kb(kb : @kb.KnowledgeBase, scenario : String) -> Unit {
  if scenario == "llm_prompt" {
    let _ = kb.add({
      entry_id: "hist:llm:cot-overhead",
      session_id: "hist-llm-01",
      hypothesis_id: "h-cot-verbose",
      track: "system_prompt",
      outcome: RefutedAntiPattern,
      title: "Unbounded 8-step CoT prefix inflated latency without pass gain",
      mechanism: "Long reasoning prefixes triggered token truncation on complex schemas",
      lesson: "Refuted: +1.1% noise gain failed 2x MAD floor while pushing p95 latency +64%; prefer compact JSON grammar constraints.",
      rel_gain: 0.011,
      p_value: Some(0.31),
      source_fingerprint: "hist-fp-llm-1",
      bucket_key: Some("system_prompt:b2"),
      context: {
        domain: "llm-agent",
        tags: ["json-schema", "latency"],
        numeric_profile: { "baseline_pct": 74.0 },
        bottleneck: "schema_pass_pct",
      },
      timestamp_ms: 500L,
    })
    let _ = kb.add({
      entry_id: "hist:rag:rerank-top5",
      session_id: "hist-rag-02",
      hypothesis_id: "h-rerank-5",
      track: "retrieval",
      outcome: VerifiedWin,
      title: "Cross-encoder rerank top-5 chunks before tool dispatch",
      mechanism: "Removes distractor tool docs from context window",
      lesson: "Promoted on RAG routing benchmark (+7.20%, p=0.0012); high precision when bottleneck is tool_select_pct.",
      rel_gain: 0.072,
      p_value: Some(0.0012),
      source_fingerprint: "hist-fp-rag-1",
      bucket_key: Some("retrieval:b1"),
      context: {
        domain: "rag-pipeline",
        tags: ["tool-calling", "rerank"],
        numeric_profile: { "baseline_pct": 68.0 },
        bottleneck: "tool_select_pct",
      },
      timestamp_ms: 600L,
    })
  } else {
    let _ = kb.add({
      entry_id: "hist:sql:arena-slab",
      session_id: "hist-sql-09",
      hypothesis_id: "h-arena-64k",
      track: "memory_pool",
      outcome: VerifiedWin,
      title: "64KB Slab Arena for transient probe hash nodes",
      mechanism: "Eliminates per-tuple allocator contention under skewed joins",
      lesson: "Promoted (+9.40%, p=0.0004) when alloc_stall_ms is Top-1 bottleneck; zero OLTP point-lookup regression.",
      rel_gain: 0.094,
      p_value: Some(0.0004),
      source_fingerprint: "hist-fp-sql-arena",
      bucket_key: Some("memory_pool:b4"),
      context: {
        domain: "sql-engine",
        tags: ["olap", "arena", "allocator"],
        numeric_profile: { "baseline_ms": 132.0 },
        bottleneck: "alloc_stall_ms",
      },
      timestamp_ms: 450L,
    })
    let _ = kb.add({
      entry_id: "hist:sql:unbounded-prefetch",
      session_id: "hist-sql-11",
      hypothesis_id: "h-prefetch-8x",
      track: "join_algo",
      outcome: RefutedAntiPattern,
      title: "8x software prefetch thrashing L1 cache on small lookups",
      mechanism: "Over-prefetches cold cache lines during narrow index scans",
      lesson: "Refuted anti-pattern: degraded OLTP guard latency by -7.80% (> 2% limit); avoid aggressive prefetch when guard workloads share L1.",
      rel_gain: -0.078,
      p_value: Some(0.0008),
      source_fingerprint: "hist-fp-sql-pref8",
      bucket_key: Some("join_algo:b8"),
      context: {
        domain: "sql-engine",
        tags: ["oltp", "prefetch"],
        numeric_profile: { "baseline_ms": 58.0 },
        bottleneck: "l1_miss_ratio",
      },
      timestamp_ms: 520L,
    })
    if scenario == "moonbit_csv_real" {
      let _ = kb.add({
        entry_id: "hist:cli:regex-line-split",
        session_id: "hist-cli-02",
        hypothesis_id: "h-regex-split",
        track: "parsing",
        outcome: RefutedAntiPattern,
        title: "Regex CSV field splitter with intermediate array allocation",
        mechanism: "Compiles regex state transitions per row and copies field slices",
        lesson: "Refuted anti-pattern (-18.40%, Wilcoxon p=0.0020): heap pressure worsened P95 latency; prefer single-pass byte scanning.",
        rel_gain: -0.184,
        p_value: Some(0.002),
        source_fingerprint: "hist-fp-cli-regex",
        bucket_key: Some("parsing:b1"),
        context: {
          domain: "cli-parser",
          tags: ["csv", "heap-alloc", "moonbit"],
          numeric_profile: { "baseline_ms": 103.7 },
          bottleneck: "heap_alloc_ms",
        },
        timestamp_ms: 610L,
      })
    } else {
      let _ = kb.add({
        entry_id: "hist:cli:swar-scanner",
        session_id: "hist-cli-04",
        hypothesis_id: "h-swar-scan",
        track: "parsing",
        outcome: VerifiedWin,
        title: "Zero-allocation single-pass UTF-16 byte scanner",
        mechanism: "Removes per-line split() and owned String copies",
        lesson: "Verified in real MoonBit case study (+86.86%, Wilcoxon p=0.0020) with bit-identical SHA-256 stdout verification.",
        rel_gain: 0.8686,
        p_value: Some(0.002),
        source_fingerprint: "hist-fp-cli-swar",
        bucket_key: Some("parsing:b2"),
        context: {
          domain: "cli-parser",
          tags: ["zero-alloc", "p95"],
          numeric_profile: { "baseline_ms": 107.1 },
          bottleneck: "heap_alloc_ms",
        },
        timestamp_ms: 610L,
      })
    }
  }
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
    let mut last_raw_meas : Array[@stat.CaseMeasurement] = []
    let mut last_abba_blocks : Array[@stat.InterleavedBlock] = []
    let mut last_abba_acc = true
    let mut is_real_cpu_data = false
    if name == "moonbit_csv_real" {
      // Exact Native CPU measurements captured from benchmarks/real_case_study/
      // (240,000-row pure-MoonBit telemetry CSV parser, 10 AB/BA blocks per round).
      is_real_cpu_data = true
      let _ = eng.calibrate_baseline(
        "base-0",
        {
          "csv_telemetry_parse": [
            103.978, 104.047, 103.951, 103.421, 103.179, 103.115,
          ],
        },
        ["heap_alloc_ms", "split_overhead_ms"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1,
          "baseline",
          "真实 Native CPU 基线标定",
          "Real Native CPU Baseline Calibration",
          "编译并实测纯 MoonBit 240,000 行 CSV 解析器（benchmarks/real_case_study/workload/main.mbt），记录 6 次预热后真实耗时并锁定 50% 提速目标。",
          "Benchmark compiled native pure-MoonBit 240,000-row CSV parser across 6 warmed runs and freeze the 50% latency target.",
          "真实基线 103.69 ms → 目标 ≤ 51.84 ms（真实 CPU 实测数据回放）",
          "Recorded Baseline 103.69 ms -> Goal <= 51.84 ms (Real CPU Data Replay)",
          "浏览器基于仓库 Native 实测的 30 组 ABBA 数据实时重算全部统计裁决与 SHA-256 WAL（本机一键复现：bash benchmarks/real_case_study/run_case_study.sh）。开启原生 10 组 AB/BA 交错测量 + stdout SHA-256 比特级正确性核验与 FWER α-spending。",
          "The browser replays 30 recorded Native CPU ABBA blocks from `benchmarks/real_case_study/` and recomputes every Wilcoxon/Bootstrap verdict & SHA-256 WAL live in pure MoonBit (reproduce locally via `bash benchmarks/real_case_study/run_case_study.sh`).",
          eng,
          theme,
          intent_zh="真实基线标定",
          intent_en="Live CPU Baseline",
          intent_sub_zh="24万行实测基准",
          intent_sub_en="240k-row calibration",
          next_preview_zh="下一轮待验证：h-01-broken-fast（quick_hacks · 跳过奇数行快路径，实测性能与 SHA-256 输出一致性）",
          next_preview_en="Queued next: h-01-broken-fast (quick_hacks · skip-odd-rows shortcut, verifying speed & SHA-256 stdout)",
          case_baselines=Json::object({
            "csv_telemetry_parse": Json::number(103.686),
          }),
        ),
      )
      // Round 1: h-01-broken-fast (real 10-block ABBA: 105.44 -> 62.25 ms, exit 0, SHA-256 MISMATCH!)
      let _ = eng.propose(
        {
          hypothesis_id: "h-01-broken-fast",
          track: "quick_hacks",
          title: "Skip odd rows shortcut (buggy fast candidate)",
          mechanism: "Skips half the input records while exiting with status 0",
          target_metric: "heap_alloc_ms",
          cross_bottleneck_reason: None,
          expected_mechanism: None,
          params: { "strategy": Text("skip_odd_shortcut") },
          target_files: ["benchmarks/real_case_study/workload/main.mbt"],
          patch_content: "fn parse_broken_fast(data) { if idx % 2 == 1 { continue } }",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.1,
            falsify_if: "stdout checksum diverges or gain < 10%",
            guard_invariants: ["bit_exact_stdout_checksum"],
          },
        },
        timestamp_ms=3000L,
      )
      let real_b1 : Array[@stat.InterleavedBlock] = [
        {
          block_id: 1,
          order: "AB",
          baseline_value: 105.481,
          candidate_value: 61.535,
        },
        {
          block_id: 2,
          order: "BA",
          baseline_value: 104.416,
          candidate_value: 62.048,
        },
        {
          block_id: 3,
          order: "BA",
          baseline_value: 105.461,
          candidate_value: 62.372,
        },
        {
          block_id: 4,
          order: "AB",
          baseline_value: 105.167,
          candidate_value: 61.266,
        },
        {
          block_id: 5,
          order: "AB",
          baseline_value: 105.515,
          candidate_value: 62.522,
        },
        {
          block_id: 6,
          order: "BA",
          baseline_value: 105.428,
          candidate_value: 62.489,
        },
        {
          block_id: 7,
          order: "BA",
          baseline_value: 105.589,
          candidate_value: 62.024,
        },
        {
          block_id: 8,
          order: "AB",
          baseline_value: 105.350,
          candidate_value: 63.989,
        },
        {
          block_id: 9,
          order: "AB",
          baseline_value: 105.866,
          candidate_value: 62.600,
        },
        {
          block_id: 10,
          order: "BA",
          baseline_value: 104.978,
          candidate_value: 62.128,
        },
      ]
      let _ = eng.evaluate_abba(
        real_b1,
        job_id="job-broken-fast",
        accuracy_status=Failed,
        timestamp_ms=5000L,
      )
      last_abba_blocks = real_b1
      last_abba_acc = false
      steps.push(
        capture_step(
          2,
          "accuracy_failed",
          "退出码 0 错算快路径被 SHA-256 抓包回滚",
          "Exit-0 Broken Fast Path Caught via SHA-256",
          "候选 h-01-broken-fast 跳过奇数行，进程正常返回退出码 0 且 10 组 ABBA 中位耗时从 105.44 ms 骤降至 62.25 ms（+40.82%，Wilcoxon p=0.0020）。",
          "Candidate h-01-broken-fast skips odd rows, exits 0, and cuts median time 105.44 -> 62.25 ms (+40.82%, Wilcoxon p=0.0020).",
          "本轮回滚 · 看似提速 40.82%，但 stdout SHA-256 校验不匹配（抓获错算）",
          "Reverted · +40.82% faster, but stdout SHA-256 MISMATCH caught silent bug",
          "基准输出哈希 bbc8b588c2e88418 ≠ 候选哈希 2dc317bc12e3fa5a。EvalLoop 三态正确性校验强制将 accuracy_status 判为 Failed，以 AccuracyFailed / Revert 拦下虚假加速，保护基线不被破坏。",
          "Baseline stdout SHA-256 bbc8b588c2e88418 != candidate 2dc317bc12e3fa5a. Three-state accuracy checking enforces AccuracyFailed / Revert despite exit code 0.",
          eng,
          theme,
          intent_zh="跳过奇数行快路径",
          intent_en="Skip-Odd Shortcut",
          intent_sub_zh="校验输出与提速",
          intent_sub_en="Verify output & speed",
          abba_blocks=real_b1,
          abba_accuracy_passed=false,
          abba_stdout_zh="SHA-256 不匹配：bbc8b588 ≠ 2dc317bc",
          abba_stdout_en="SHA-256 Mismatch: bbc8b588 != 2dc317bc",
        ),
      )
      // Round 2: h-02-noisy-noop (real 10-block ABBA: 105.70 -> 102.86 ms, +2.51% < 3%, TrackLocked!)
      let _ = eng.propose(
        {
          hypothesis_id: "h-02-noisy-noop",
          track: "quick_hacks",
          title: "Cosmetic Array(capacity=5) wrapper (retains split allocations)",
          mechanism: "Pre-sizes line column array while keeping split/trim string allocations",
          target_metric: "heap_alloc_ms",
          cross_bottleneck_reason: None,
          expected_mechanism: None,
          params: { "strategy": Text("prealloc_vec") },
          target_files: ["benchmarks/real_case_study/workload/main.mbt"],
          patch_content: "fn parse_noisy_noop(data) { Array(capacity=5) }",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.05,
            falsify_if: "ABBA Wilcoxon shows < 5% gain or p >= alpha",
            guard_invariants: ["bit_exact_stdout_checksum"],
          },
        },
        timestamp_ms=7000L,
      )
      let real_b2 : Array[@stat.InterleavedBlock] = [
        {
          block_id: 1,
          order: "AB",
          baseline_value: 105.467,
          candidate_value: 104.016,
        },
        {
          block_id: 2,
          order: "BA",
          baseline_value: 105.390,
          candidate_value: 102.756,
        },
        {
          block_id: 3,
          order: "BA",
          baseline_value: 105.572,
          candidate_value: 101.950,
        },
        {
          block_id: 4,
          order: "AB",
          baseline_value: 105.873,
          candidate_value: 102.212,
        },
        {
          block_id: 5,
          order: "AB",
          baseline_value: 105.697,
          candidate_value: 103.020,
        },
        {
          block_id: 6,
          order: "BA",
          baseline_value: 105.703,
          candidate_value: 102.920,
        },
        {
          block_id: 7,
          order: "BA",
          baseline_value: 106.088,
          candidate_value: 102.580,
        },
        {
          block_id: 8,
          order: "AB",
          baseline_value: 105.359,
          candidate_value: 102.797,
        },
        {
          block_id: 9,
          order: "AB",
          baseline_value: 105.936,
          candidate_value: 104.460,
        },
        {
          block_id: 10,
          order: "BA",
          baseline_value: 106.171,
          candidate_value: 105.900,
        },
      ]
      let _ = eng.evaluate_abba(
        real_b2,
        job_id="job-noisy-noop",
        accuracy_status=Passed,
        timestamp_ms=9000L,
      )
      last_abba_blocks = real_b2
      last_abba_acc = true
      steps.push(
        capture_step(
          3,
          "track_locked",
          "表面重构未达门槛被拒并自动封轨",
          "Cosmetic Refactor Rejected & Track Locked",
          "候选 h-02-noisy-noop 仅预分配列数组但保留 split/trim 堆分配，stdout 哈希完全一致，中位耗时 105.70 → 102.86 ms（+2.51%）。",
          "Candidate h-02-noisy-noop pre-sizes the column array while retaining split/trim allocations: bit-exact output, 105.70 -> 102.86 ms (+2.51%).",
          "本轮回滚 NoGain · +2.51% 低于 3% 门槛，quick_hacks 连续 2 败自动封锁",
          "Reverted (NoGain) · +2.51% < 3% gate; quick_hacks LOCKED after 2 failures",
          "尽管 10 组 ABBA 输出比特级一致且 Wilcoxon p=0.0020，但 +2.51% 未达到 3.00% 最小收益门槛。EvalLoop 判定 NoGain / Revert 并写入 TrackLocked，强制下一轮切往新轨道。",
          "Output matched bit-for-bit, but +2.51% fell short of the 3.00% minimum gain threshold. EvalLoop reverts as NoGain and emits TrackLocked on quick_hacks, forcing a track pivot.",
          eng,
          theme,
          intent_zh="数组预分配微调",
          intent_en="Array Pre-Alloc",
          intent_sub_zh="检验微弱收益",
          intent_sub_en="Test minor refactor",
          abba_blocks=real_b2,
          abba_accuracy_passed=true,
          abba_stdout_zh="SHA-256 比特一致：bbc8b588c2e88418",
          abba_stdout_en="SHA-256 Bit-Exact: bbc8b588c2e88418",
        ),
      )
      // Round 3: h-03-zero-alloc-scan (real 10-block ABBA: 107.13 -> 14.08 ms, +86.86%, Wilcoxon p=0.0020 -> GoalReached!)
      let _ = eng.propose(
        {
          hypothesis_id: "h-03-zero-alloc-scan",
          track: "zero_alloc_scanner",
          title: "Zero-allocation single-pass UTF-16 code-unit scanner",
          mechanism: "Eliminates split/trim/Array heap allocations via inline ASCII digit scanning",
          target_metric: "heap_alloc_ms",
          cross_bottleneck_reason: None,
          expected_mechanism: None,
          params: { "strategy": Text("single_pass_code_unit") },
          target_files: ["benchmarks/real_case_study/workload/main.mbt"],
          patch_content: "fn parse_optimized(data) { code_unit_at single-pass inline parser }",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.25,
            falsify_if: "stdout checksum diverges or ABBA speedup < 25%",
            guard_invariants: ["bit_exact_stdout_checksum"],
          },
        },
        timestamp_ms=12000L,
      )
      let real_b3 : Array[@stat.InterleavedBlock] = [
        {
          block_id: 1,
          order: "AB",
          baseline_value: 104.959,
          candidate_value: 13.600,
        },
        {
          block_id: 2,
          order: "BA",
          baseline_value: 105.352,
          candidate_value: 13.430,
        },
        {
          block_id: 3,
          order: "BA",
          baseline_value: 107.499,
          candidate_value: 14.003,
        },
        {
          block_id: 4,
          order: "AB",
          baseline_value: 113.040,
          candidate_value: 15.324,
        },
        {
          block_id: 5,
          order: "AB",
          baseline_value: 106.726,
          candidate_value: 14.387,
        },
        {
          block_id: 6,
          order: "BA",
          baseline_value: 110.307,
          candidate_value: 14.013,
        },
        {
          block_id: 7,
          order: "BA",
          baseline_value: 234.394,
          candidate_value: 16.923,
        },
        {
          block_id: 8,
          order: "AB",
          baseline_value: 111.239,
          candidate_value: 14.395,
        },
        {
          block_id: 9,
          order: "AB",
          baseline_value: 106.758,
          candidate_value: 14.151,
        },
        {
          block_id: 10,
          order: "BA",
          baseline_value: 106.012,
          candidate_value: 13.462,
        },
      ]
      let _ = eng.evaluate_abba(
        real_b3,
        job_id="job-zero-alloc",
        accuracy_status=Passed,
        timestamp_ms=14000L,
      )
      last_abba_blocks = real_b3
      last_abba_acc = true
      steps.push(
        capture_step(
          4,
          "goal_reached",
          "零分配单遍扫描器原生 ABBA 达标收官",
          "Zero-Alloc Scanner Verified via Native ABBA",
          "受封轨引导切换至 zero_alloc_scanner 轨道，采用内联 code_unit_at 零分配扫描器，10 组真实 ABBA 实测 107.13 → 14.08 ms。",
          "Pivoting to zero_alloc_scanner, an inline code_unit_at scanner drops 10-block live ABBA runtime from 107.13 -> 14.08 ms.",
          "已达标停机 best-1 · 实测 14.08 ms (+86.86%)",
          "Goal Reached best-1 · Measured 14.08 ms (+86.86%)",
          "归因说明：+86.86% 加速来自零分配单遍扫描算法本身；本轮 10 组配对实测中位耗时 14.08 ms（对比本轮基线 107.13 ms），按初始标定基线 103.69 ms 链式折算后归一化最佳值为 13.62 ms。EvalLoop 负责前两轮拦截错算、拒绝噪音、自动封轨，以及本轮比特级 SHA-256 核验、抗 Block #7（234.4 ms 基准异常值）的原生 ABBA 证真与 WAL 记账。",
          "Attribution: the +86.86% speedup comes from the zero-allocation scanner itself; measured round median is 14.08 ms (vs 107.13 ms round baseline), yielding a chained normalized best of 13.62 ms against the initial 103.69 ms calibration. EvalLoop caught the exit-0 bug, rejected noise, locked the dead track, verified SHA-256 stdout, resisted Block #7's 234.4 ms baseline outlier, and audited the win in WAL.",
          eng,
          theme,
          intent_zh="零分配单遍扫描",
          intent_en="Zero-Alloc Scan",
          intent_sub_zh="跨轨道原生 ABBA",
          intent_sub_en="Native ABBA verification",
          abba_blocks=real_b3,
          abba_accuracy_passed=true,
          abba_stdout_zh="SHA-256 比特一致：bbc8b588c2e88418",
          abba_stdout_en="SHA-256 Bit-Exact: bbc8b588c2e88418",
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="cli-parser",
        tags=["csv", "zero-alloc", "moonbit", "real-cpu"],
        numeric_profile={ "baseline_ms": 103.69 },
      )
    } else if name == "llm_prompt" {
      let _ = eng.calibrate_baseline(
        "base-prompt-v0",
        {
          "complex_tool_bench": [76.0, 76.4, 75.7, 76.1, 75.9, 76.0],
          "safety_refusal_guard": [95.0, 95.1, 94.9, 95.0, 95.0, 95.0],
        },
        ["schema_pass_pct", "tool_select_pct"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1,
          "baseline",
          "基线标定（HigherIsBetter）",
          "Baseline Calibration (HigherIsBetter)",
          "锁定初始 Prompt 快照 base-prompt-v0，采集主用例（工具调用准确率 76.0%）与安全拒答守卫用例（95.0%）。",
          "Freeze baseline prompt base-prompt-v0 across primary tool-call benchmark (76.0%) and safety refusal guard (95.0%).",
          "加权基线 81.70% · 目标 ≥ 92.0%",
          "Weighted Baseline 81.70% · Goal ≥ 92.0%",
          "EvalLoop 对称支持「越高越好」指标，保守基线自动切换为 max(A1, A2)，开启 FWER α-spending 严格显著性检验。",
          "EvalLoop symmetrically supports HigherIsBetter metrics, taking max(A1, A2) as conservative baseline with strict FWER alpha-spending.",
          eng,
          theme,
          intent_zh="准确率基线标定",
          intent_en="Accuracy Baseline",
          intent_sub_zh="锁定初始 Prompt",
          intent_sub_en="Freeze prompt v0",
          next_preview_zh="下一轮待验证：h-schema-1（system_prompt · 显式 JSON 语法约束，预期提升 ≥ 3%）",
          next_preview_en="Queued next: h-schema-1 (system_prompt · explicit JSON grammar constraint, expected >= +3%)",
          case_baselines=Json::object({
            "complex_tool_bench": Json::number(76.0),
            "safety_refusal_guard": Json::number(95.0),
          }),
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
          expected_mechanism: None,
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
      let m_llm_1 = [
        mk_case("complex_tool_bench", 0.7, Primary, 76.0, 86.0, 0.3),
        mk_case("safety_refusal_guard", 0.3, Guard, 95.0, 95.2, 0.1),
      ]
      let _ = eng.evaluate_aba(m_llm_1, timestamp_ms=4000L)
      last_raw_meas = m_llm_1
      steps.push(
        capture_step(
          2,
          "promoted",
          "结构化 Schema 约束晋升",
          "Strict JSON Grammar Promoted",
          "AI 在 system_prompt 轨道提交 h-schema-1：加入显式 JSON 语法约束，消除工具参数幻觉。",
          "Agent proposes h-schema-1 on system_prompt: add explicit JSON grammar constraints to eliminate malformed tool args.",
          "本轮晋升 best-1 · 准确率提升至 88.76% (+8.64%)",
          "Promoted best-1 · Accuracy 88.76% (+8.64%)",
          "主用例由 76.00% 提升至 86.00%，安全拒答守卫保持 95.20%，通过 FWER 严格显著性检验（p < α₁）与 2×MAD 噪声门槛，予以晋升。",
          "Primary rose 76.00% -> 86.00% while safety guard held at 95.20%, clearing strict FWER significance (p < alpha_1) and 2x MAD floor.",
          eng,
          theme,
          intent_zh="显式 JSON 语法",
          intent_en="JSON Grammar",
          intent_sub_zh="验证结构化约束",
          intent_sub_en="Test schema prompt",
          raw_meas=m_llm_1,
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
          expected_mechanism: None,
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
      let m_llm_2 = [
        mk_case("complex_tool_bench", 0.7, Primary, 86.0, 92.5, 0.3),
        mk_case("safety_refusal_guard", 0.3, Guard, 95.2, 95.4, 0.1),
      ]
      let _ = eng.evaluate_aba(m_llm_2, timestamp_ms=6000L)
      last_raw_meas = m_llm_2
      steps.push(
        capture_step(
          3,
          "goal_reached",
          "对比少样本达标收官",
          "Contrastive Few-Shot Reaches Goal",
          "AI 切换至 few_shot 轨道提交 h-shots-4：注入 4 组正反对比工具调用示例。",
          "Agent pivots to few_shot track with h-shots-4: add 4 contrastive tool-error recovery examples.",
          "已达标停机 best-2 · 93.37% (+14.28%)",
          "Goal Reached best-2 · 93.37% (+14.28%)",
          "加权得分突破 92.0% 目标线且满足严格显著性检验，状态机触发「已达标停机」，并将胜招自动沉淀进经验库。",
          "Weighted pass rate crossed the 92.0% target with strict significance; FSM halts cleanly as GoalReached and harvests wins to KB.",
          eng,
          theme,
          intent_zh="对比少样本示例",
          intent_en="Contrastive Shots",
          intent_sub_zh="切换少样本轨道",
          intent_sub_en="Explore few-shot track",
          raw_meas=m_llm_2,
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
          "olap_skew_join": [120.0, 120.2, 119.8, 120.1, 119.9, 120.0],
          "oltp_point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0, 40.0],
        },
        ["hash_probe_ms"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1,
          "baseline",
          "基线标定完成",
          "Baseline Calibrated",
          "标定初始基线 base-0：OLAP 偏斜连接 120.0 ms，OLTP 点查 40.0 ms，加权基线 96.0 ms。",
          "Calibrate base-0: OLAP skew join 120.0 ms, OLTP point lookup 40.0 ms (weighted 96.0 ms).",
          "基线 96.00 ms · 允许漂移 ≤ 5%",
          "Baseline 96.00 ms · Max Drift ≤ 5%",
          "EvalLoop 启用 A1 → B → A2 交错窗口与 5% 漂移熔断阈，准备抵御宿主机降频或后台任务干扰。",
          "EvalLoop arms its A1 -> B -> A2 interleaved drift circuit breaker at 5% max control drift.",
          eng,
          theme,
          intent_zh="基线与漂移阈",
          intent_en="Baseline & Drift Gate",
          intent_sub_zh="标定 5% 熔断线",
          intent_sub_en="Arm 5% drift limit",
          next_preview_zh="下一轮待验证：h-drift-test（SIMD 探测，将在宿主机热降频干扰下实测）",
          next_preview_en="Queued next: h-drift-test (SIMD probe under host thermal throttling)",
          case_baselines=Json::object({
            "olap_skew_join": Json::number(120.0),
            "oltp_point_lookup": Json::number(40.0),
          }),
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
          expected_mechanism: None,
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
      let m_drift = [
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
      ]
      let _ = eng.evaluate_aba(m_drift, timestamp_ms=4000L)
      last_raw_meas = m_drift
      steps.push(
        capture_step(
          2,
          "drift_halt",
          "热降频触发 A-B-A 漂移熔断",
          "Thermal Drift Trips Circuit Breaker",
          "AI 提交 SIMD 探测候选 h-drift-test，实测中 B 看似降到 108 ms，但紧随其后的对照组 A2 飙升至 136 ms（漂移 11.8%）。",
          "Candidate B appears faster (108 ms), but post-control A2 jumped to 136 ms (+11.8% control drift due to host throttling).",
          "漂移熔断 · A1→A2 漂移 11.8%（超 5% 上限），拒绝采信并安全停机",
          "Drift Circuit Breaker · 11.8% Drift (> 5%), Halted Safely",
          "环境本身已发生剧烈漂移，传统 A/B 测试会误判晋升；EvalLoop 立即回滚候选并触发漂移熔断，保护账本不受污染。",
          "Machine state drifted beyond 5%; instead of promoting an unreliable measurement, EvalLoop reverts and halts safely.",
          eng,
          theme,
          intent_zh="SIMD 向量探测",
          intent_en="SIMD Hash Probe",
          intent_sub_zh="干扰环境 A-B-A 实测",
          intent_sub_en="Test under host load",
          raw_meas=m_drift,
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
          "primary_large_shape": [140.0, 140.4, 139.6, 140.2, 139.8, 140.0],
          "boundary_tail_shape": [90.0, 90.2, 89.8, 90.1, 89.9, 90.0],
          "fallback_small_shape": [50.0, 50.1, 49.9, 50.0, 50.0, 50.0],
        },
        ["mte2_stall_ratio", "vec_util_ratio"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1,
          "baseline",
          "多 Shape 加权基线标定（6:2:2 归一化）",
          "Multi-Shape Baseline (6:2:2 Normalized)",
          "冻结初始算子快照 kernel-base-0，采集主族大 Shape（权重 6，140 us）、边界尾块 Shape（权重 2，90 us）与小 Shape 回退族（权重 2，50 us）。",
          "Freeze kernel-base-0 across Primary large shape (w=6, 140 us), Boundary tail shape (w=2, 90 us), and Guard small shape (w=2, 50 us).",
          "归一化加权基线 112.0 us · 目标 ≤ 86.0 us",
          "Normalized Baseline 112.0 us · Goal ≤ 86.0 us",
          "权重 [6, 2, 2] 自动按总权重 10.0 归一化，加权指标与目标线保持同一量纲（us），避免权重和不为 1 导致的尺度偏差。",
          "Arbitrary positive weights [6, 2, 2] automatically normalize by total_weight=10.0 so metrics stay aligned with goal_metric.",
          eng,
          theme,
          intent_zh="多 Shape 基线",
          intent_en="Multi-Shape Base",
          intent_sub_zh="6:2:2 权重标定",
          intent_sub_en="6:2:2 calibration",
          next_preview_zh="下一轮待验证：h-tile-64（tiling · 对齐向量宽 tile_len=64，预期提升 ≥ 4%）",
          next_preview_en="Queued next: h-tile-64 (tiling · align tile_len=64 to vector lanes, expected >= 4%)",
          case_baselines=Json::object({
            "primary_large_shape": Json::number(140.0),
            "boundary_tail_shape": Json::number(90.0),
            "fallback_small_shape": Json::number(50.0),
          }),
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
          expected_mechanism: None,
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
      let m_k1 = [
        mk_case("primary_large_shape", 6.0, Primary, 140.0, 114.0, 0.35),
        mk_case("boundary_tail_shape", 2.0, Boundary, 90.0, 89.5, 0.2),
        mk_case("fallback_small_shape", 2.0, Guard, 50.0, 49.8, 0.1),
      ]
      let _ = eng.evaluate_aba(m_k1, timestamp_ms=4000L)
      last_raw_meas = m_k1
      steps.push(
        capture_step(
          2,
          "promoted",
          "向量对齐分块晋升",
          "Vector-Aligned Tiling Promoted",
          "AI 在 tiling 轨道提交 h-tile-64（tile_len=64 对齐向量宽），消除主族大 Shape 未对齐开销。",
          "Agent proposes h-tile-64 on tiling track: align tile_len=64 to vector lanes.",
          "本轮晋升 best-1 · 加权耗时降至 96.3 us (+14.0%)",
          "Promoted best-1 · 96.3 us (+14.0%)",
          "主族大 Shape 从 140 us 降至 114 us，边界与回退 Shape 均零退化，通过 FWER 严格显著性检验；晋升后同时清空旧基线的参数分桶去重缓存。",
          "Primary dropped 140 -> 114 us with zero boundary/guard regression under strict FWER significance; promotion clears old seen_buckets.",
          eng,
          theme,
          intent_zh="向量分块 tile=64",
          intent_en="Tile=64 Align",
          intent_sub_zh="验证主族对齐",
          intent_sub_en="Test lane alignment",
          raw_meas=m_k1,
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
          expected_mechanism: None,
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
      let m_k2 = [
        mk_case("primary_large_shape", 6.0, Primary, 114.0, 108.0, 0.3),
        mk_case("boundary_tail_shape", 2.0, Boundary, 89.5, 94.8, 0.2),
        mk_case("fallback_small_shape", 2.0, Guard, 49.8, 50.0, 0.1),
      ]
      let _ = eng.evaluate_aba(m_k2, timestamp_ms=6000L)
      last_raw_meas = m_k2
      steps.push(
        capture_step(
          3,
          "regress",
          "边界尾块超限退化回滚",
          "Boundary Tail Regression Reverted",
          "候选将分块增大至 tile_len=128，主族大 Shape 降低 6.00 us，但边界尾块 Shape 退化 5.92%（超过 2.00% 退化上限）。",
          "Candidate raises tile_len=128: primary improves 6.00 us, but boundary_tail_shape regresses 5.92% (> 2.00% limit).",
          "本轮回滚 · 主族提升 5.26%，但边界尾块退化 5.92%（超过 2.00% 上限）",
          "Reverted · Primary +5.26%, but boundary regressed -5.92% (> 2.00% limit)",
          "多用例门禁按冻结配置逐例检查退化容限，拦截以牺牲边界族换取加权均值的改动，保留 best-1 快照。",
          "Per-case frozen guardrails reject trading boundary-shape latency for aggregate averages; best-1 remains intact.",
          eng,
          theme,
          intent_zh="扩大分块 tile=128",
          intent_en="Tile=128 Sizing",
          intent_sub_zh="检查三族表现",
          intent_sub_en="Check all 3 shapes",
          raw_meas=m_k2,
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
          expected_mechanism: None,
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
      let m_k3 = [
        mk_case("primary_large_shape", 6.0, Primary, 114.0, 92.0, 0.3),
        mk_case("boundary_tail_shape", 2.0, Boundary, 89.5, 81.0, 0.2),
        mk_case("fallback_small_shape", 2.0, Guard, 49.8, 49.2, 0.1),
      ]
      let _ = eng.evaluate_aba(m_k3, timestamp_ms=8000L)
      last_raw_meas = m_k3
      steps.push(
        capture_step(
          4,
          "goal_reached",
          "切换至流水线轨道达成目标",
          "Pipeline Track Reaches Goal",
          "候选切换至 pipelining 轨道，针对 Top-1 瓶颈 mte2_stall_ratio 引入双缓冲异步流水，三族 Shape 均获改善。",
          "Candidate pivots to pipelining track to overlap DMA transfers for mte2_stall_ratio across all three shape families.",
          "已达标停机 best-2 · 81.20 us (+27.50%)",
          "Goal Reached best-2 · 81.20 us (+27.50%)",
          "加权耗时降至 81.20 us（≤ 86.00 us 目标阈值），累计改善 +27.50%，状态机进入 GoalReached 并归档经验记录。",
          "Weighted duration reaches 81.20 us (<= 86.00 us target, +27.50% net gain), halting as GoalReached and updating KB.",
          eng,
          theme,
          intent_zh="双缓冲异步流水",
          intent_en="Double-Buffer Pipe",
          intent_sub_zh="切换流水线轨道",
          intent_sub_en="Explore pipeline track",
          raw_meas=m_k3,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="hetero-kernel",
        tags=["multi-shape", "double-buffer", "tiling"],
        numeric_profile={ "baseline_us": 112.0 },
      )
    } else {
      // Flagship 6-step SQL Planner story (with real require_significance=true)!
      let _ = eng.calibrate_baseline(
        "baseline-0",
        {
          "olap_skew_join": [120.0, 120.3, 119.7, 120.1, 119.9, 120.0],
          "oltp_point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0, 40.0],
        },
        ["hash_probe_ms", "alloc_stall_ms"],
        timestamp_ms=2000L,
      )
      steps.push(
        capture_step(
          1,
          "baseline",
          "基线标定与瓶颈锁定",
          "Baseline Calibration & Bottlenecks",
          "冻结初始快照 baseline-0，采集主用例 olap_skew_join（权重 70%，120.0 ms）与护栏用例 oltp_point_lookup（权重 30%，40.0 ms）。",
          "Freeze baseline-0 across primary olap_skew_join (70%, 120.0 ms) and guard oltp_point_lookup (30%, 40.0 ms).",
          "加权基线 96.0 ms → 目标 ≤ 74.0 ms（需降低 22.9%）",
          "Baseline 96.0 ms -> Goal <= 74.0 ms (-22.9% needed)",
          "EvalLoop 将基线统计、冻结权重、2.0% 护栏退化上限与 Top-2 瓶颈写入本地 SHA-256 哈希链 WAL，并启用 FWER α-spending 显著性控制。",
          "EvalLoop commits medians, frozen weights, 2.0% guard limits, and Top-2 bottlenecks into the local SHA-256 WAL with FWER alpha-spending armed.",
          eng,
          theme,
          intent_zh="基线标定",
          intent_en="Baseline",
          intent_sub_zh="锁定初始基准",
          intent_sub_en="Calibrate suite",
          next_preview_zh="即将验证第 1 条假设：h-01-bloom（join_algo 轨道 · 探测前增加 Bloom 预过滤，bucket_width=32，预期降耗 ≥ 3%）",
          next_preview_en="Queued first hypothesis: h-01-bloom (join_algo · Bloom pre-filter bucket_width=32, expected >= 3% drop)",
          case_baselines=Json::object({
            "olap_skew_join": Json::number(120.0),
            "oltp_point_lookup": Json::number(40.0),
          }),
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
          expected_mechanism: None,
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
      let m_sql_1 = [
        mk_case("olap_skew_join", 0.7, Primary, 120.0, 102.0, 0.25),
        mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
      ]
      let _ = eng.evaluate_aba(m_sql_1, timestamp_ms=4000L)
      last_raw_meas = m_sql_1
      steps.push(
        capture_step(
          2,
          "promoted",
          "真提速通过 A-B-A 晋升",
          "True Speedup Promoted via A-B-A",
          "AI 在 join_algo 轨道提出 h-01-bloom（bucket_width=32）：探测前增加 Bloom 过滤器跳过偏斜未命中键。",
          "Agent proposes h-01-bloom (join_algo, bucket_width=32): add Bloom pre-filter before hash probing.",
          "本轮晋升 best-1 · 加权延迟降至 83.40 ms (+13.13%)",
          "Promoted best-1 · Latency 83.40 ms (+13.13%)",
          "主用例从 120.0 ms 降至 102.0 ms（+15.00%），A1/A2 漂移 0.0%，守卫用例 0 退化，精确 Mann-Whitney p=0.0001 < α₁，正式晋升。",
          "Primary dropped 120.0 -> 102.0 ms (+15.00%), 0% control drift, zero guard regression, exact MWU p=0.0001 < alpha_1 — promoted to best-1.",
          eng,
          theme,
          intent_zh="Bloom 预过滤",
          intent_en="Bloom Pre-Filter",
          intent_sub_zh="验证首次优化",
          intent_sub_en="Test initial speedup",
          raw_meas=m_sql_1,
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
          expected_mechanism: None,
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
      let m_sql_2 = [
        mk_case("olap_skew_join", 0.7, Primary, 102.0, 99.5, 4.5),
        mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
      ]
      let _ = eng.evaluate_aba(m_sql_2, timestamp_ms=6000L)
      last_raw_meas = m_sql_2
      steps.push(
        capture_step(
          3,
          "no_gain",
          "高方差表观收益被噪声门槛拦截",
          "Apparent Gain Masked by 2x MAD Noise Floor",
          "在基线 best-1 上提交 h-02-noisy（Robin-Hood 探测，width=64），表观中位数从 102.00 ms 降至 99.50 ms。",
          "On best-1, candidate submits h-02-noisy (Robin-Hood, width=64); sample median shifts 102.00 -> 99.50 ms.",
          "本轮回滚 NoGain · 表观提速被 2×MAD 高方差噪声掩盖",
          "Reverted (NoGain) · Shift Masked by 2x MAD Noise Floor",
          "样本离散度过高，2×一致 MAD 噪声门槛与严格显著性检验均未通过；系统保留 best-1，登记参数桶 b4，并记录 join_algo 连败 1/2。",
          "High sample dispersion places the 2x consistent MAD noise floor above the shift and fails significance; best-1 kept, bucket b4 logged, streak 1/2.",
          eng,
          theme,
          intent_zh="Robin-Hood 探测",
          intent_en="Robin-Hood Probe",
          intent_sub_zh="检验高方差波动",
          intent_sub_en="Check variance floor",
          raw_meas=m_sql_2,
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
          expected_mechanism: None,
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
          "重复参数桶由门禁预检拦截（0 算力）",
          "Duplicate Bucket Blocked by Gate (0 Evals)",
          "候选提交微调提案 h-03-dup（将刚失败的 bucket_width=64 调整为 71，仍落入步长 16 的同一区间 [64, 80)）。",
          "Candidate proposes h-03-dup (nudging failed bucket_width 64 -> 71, still inside step-16 bucket [64, 80)).",
          "门禁直接拦截 · 重复参数桶 [64, 80) → b4，跳过测量（0 算力消耗）",
          "Gate Blocked · Duplicate Bucket [64, 80) -> b4, Evaluation Skipped (0 Evals)",
          "分桶规则将 64 与 71 映射至同一键 join_algo:b4；AdmissionGate 在编译与压测前直接拒收，避免重复消耗基准配额与 α 预算。",
          "Step-16 bucketing maps both 64 and 71 to join_algo:b4 on best-1; AdmissionGate rejects before benchmarking, saving 1 evaluation and alpha budget.",
          eng,
          theme,
          intent_zh="宽度微调 width=71",
          intent_en="Width=71 Tweak",
          intent_sub_zh="门禁去重预检",
          intent_sub_en="Gate bucket check",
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
      // Step 5: Guard regression -> Revert & Auto Track Lock (Flagship Showcase!)
      let _ = eng.propose(
        {
          hypothesis_id: "h-04-guard-reg",
          track: "join_algo",
          title: "Prefetch 4x width=96",
          mechanism: "Prefetches hash slots",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          expected_mechanism: None,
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
      let m_sql_3 = [
        mk_case("olap_skew_join", 0.7, Primary, 102.0, 96.0, 0.25),
        mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 42.6, 0.05),
      ]
      let _ = eng.evaluate_aba(m_sql_3, timestamp_ms=9000L)
      last_raw_meas = m_sql_3
      steps.push(
        capture_step(
          5,
          "track_locked",
          "护栏用例退化回滚并自动封轨",
          "Guard Regression Reverted & Track Locked",
          "候选在 join_algo 提交 4 倍预取 h-04-guard-reg：主用例从 102.0 降至 96.0 ms（+5.88%），但护栏用例 oltp_point_lookup 从 40.0 恶化至 42.6 ms（-6.50%，突破 40.80 ms 红线）。",
          "Candidate submits 4x prefetch h-04-guard-reg on join_algo: primary improves 102.0 -> 96.0 ms (+5.88%), but guard degrades 40.0 -> 42.6 ms (-6.50%, exceeding 40.80 ms limit).",
          "本轮回滚 · 整体性能提升 4.10%，但护栏用例退化 6.50%（超过 2.00% 上限）",
          "Reverted · Overall +4.10%, but guard regressed -6.50% (exceeds 2.00% limit)",
          "保留当前最佳 best-1（83.40 ms）。冻结护栏规则按逐例检查拦截了“以牺牲点查换均值”的危险提交；同时 join_algo 连续 2 次失败触发自动封锁（LOCKED），下轮强制引导换轨。",
          "Preserved best-1 (83.40 ms). Frozen per-case guardrails vetoed trading OLTP latency for aggregate gains; 2 consecutive failures automatically LOCKED 'join_algo', forcing a track pivot.",
          eng,
          theme,
          intent_zh="预取策略 4x",
          intent_en="4x Prefetch",
          intent_sub_zh="检查多用例表现",
          intent_sub_en="Check multi-case impact",
          raw_meas=m_sql_3,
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
          expected_mechanism: None,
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
      let m_sql_4 = [
        mk_case("olap_skew_join", 0.7, Primary, 102.0, 86.0, 0.25),
        mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 38.5, 0.05),
      ]
      let _ = eng.evaluate_aba(m_sql_4, timestamp_ms=11000L)
      last_raw_meas = m_sql_4
      steps.push(
        capture_step(
          6,
          "goal_reached",
          "切换至缓存轨道并达成目标",
          "Pivot to Caching Track & Goal Reached",
          "受封轨策略引导，候选切换至 caching 轨道提交 h-05-lru（热点分区 LRU 计划缓存），主用例与护栏用例同步提速。",
          "Guided by track locking, candidate pivots to 'caching' with h-05-lru (hot partition LRU cache), accelerating both primary and guard workloads.",
          "已达标停机 best-2 · 加权延迟降至 71.75 ms (+25.26%)",
          "Goal Reached best-2 · Latency 71.75 ms (+25.26%)",
          "加权耗时降至 71.75 ms（满足 ≤ 74.00 ms 目标线），通过 FWER 严格显著性检验；状态机进入 GoalReached 终止态，并将全部实测胜招与反例归档至经验库。",
          "Weighted latency reaches 71.75 ms (<= 74.00 ms target, +25.26% net gain) under strict FWER significance; engine halts as GoalReached and updates KB.",
          eng,
          theme,
          intent_zh="分区 LRU 缓存",
          intent_en="Partition LRU",
          intent_sub_zh="跨轨道探索",
          intent_sub_en="Cross-track exploration",
          raw_meas=m_sql_4,
        ),
      )
      let _ = kb.harvest_from_engine(
        eng,
        domain="sql-engine",
        tags=["olap", "skew-join", "p95"],
        numeric_profile={ "baseline_ms": 96.0 },
      )
    }
    seed_differentiated_kb(kb, name)
    web_kb.val = kb
    let st = eng.status()
    let (aba_svg, focus_case_index, aba_svgs) = if !last_abba_blocks.is_empty() {
      render_abba_step_svgs(eng, theme, last_abba_blocks, last_abba_acc, "", "")
    } else {
      render_all_aba_svgs(eng, theme, last_raw_meas)
    }
    Json::object({
      "is_real_cpu_data": Json::boolean(is_real_cpu_data),
      "reproduce_cmd": Json::string(
        if is_real_cpu_data {
          "bash benchmarks/real_case_study/run_case_study.sh"
        } else {
          ""
        },
      ),
      "config": @json.to_json(cfg),
      "status": @json.to_json(st),
      "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
      "wal_jsonl": Json::string(eng.export_wal_jsonl()),
      "trajectory_svg": Json::string(
        @report.render_trajectory_svg(st, theme~, show_title=false),
      ),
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
    AbbaEvalCompleted(job_id~, hypothesis_id~, result~, ..) =>
      (
        "AbbaEvalCompleted",
        "Job \{job_id} (\{hypothesis_id}) ABBA median=\{@report.fmt_fixed(result.candidate_median, 2)}",
      )
    ConfirmationRequested(hypothesis_id~, initial_rel_gain~, ..) =>
      (
        "ConfirmationRequested",
        "\{hypothesis_id} pending independent confirmation (\{@report.fmt_signed_pct(initial_rel_gain)})",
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
    EnvironmentBound(digest~, ..) =>
      ("EnvironmentBound", "Bound env digest=\{digest[0:12].to_owned()}")
    EnvironmentDriftDetected(expected_digest~, actual_digest~, changed_fields~) =>
      (
        "EnvironmentDrift",
        "Expected \{expected_digest[0:8].to_owned()} got \{actual_digest[0:8].to_owned()} (\{changed_fields.join(", ")})",
      )
    MechanismVerified(hypothesis_id~, mechanism_tag~, passed~, ..) =>
      (
        "MechanismVerified",
        "\{hypothesis_id} path=\{mechanism_tag} passed=\{passed}",
      )
    HoldoutRequested(hypothesis_id~, initial_rel_gain~, ..) =>
      (
        "HoldoutRequested",
        "\{hypothesis_id} awaiting private Holdout gate (\{@report.fmt_signed_pct(initial_rel_gain)})",
      )
    HoldoutEvaluated(job_id~, verdict~, category~, case_count~, ..) =>
      (
        "HoldoutEvaluated",
        "Job \{job_id}: \{Repr(verdict)} / \{Repr(category)} (\{case_count} private cases)",
      )
    PairedBinaryEvalCompleted(job_id~, hypothesis_id~, result~, ..) =>
      (
        "PairedBinaryEvalCompleted",
        "Job \{job_id} (\{hypothesis_id}) pass_rate=\{@report.fmt_fixed(result.candidate_pass_rate * 100.0, 2)}%",
      )
    MultiObjectiveEvalCompleted(job_id~, hypothesis_id~, result~, ..) =>
      (
        "MultiObjectiveEvalCompleted",
        "Job \{job_id} (\{hypothesis_id}) verdict=\{Repr(result.verdict)} anchor=\{@report.fmt_fixed(result.anchor_candidate, 4)}",
      )
    ParetoFrontierUpdated(snapshot_id~, pruned_snapshot_ids~, is_tradeoff~, ..) =>
      (
        "ParetoFrontierUpdated",
        "Snapshot \{snapshot_id} tradeoff=\{is_tradeoff} pruned=\{pruned_snapshot_ids.length()}",
      )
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

///|
#export_name("evalloop_evaluate_sequential_web")
pub fn evalloop_evaluate_sequential_web(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let mode = match obj.get("mode") {
      Some(Json::String(s)) => s.trim().to_lower().to_owned()
      _ => "paired_abba"
    }
    let alpha = match obj.get("alpha") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let fut_beta = match obj.get("futility_beta") {
      Some(Json::Number(d, ..)) => d
      _ => 0.05
    }
    let min_abs = match obj.get("min_abs_gain") {
      Some(Json::Number(d, ..)) => d
      _ => 0.0
    }
    let res = if mode == "paired_binary" {
      let items : Array[@stat.PairedBinaryItem] = @json.from_json(
        obj.get("items").unwrap_or(Json::array([])),
      )
      let min_items = match obj.get("min_items") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 20
      }
      @stat.evaluate_sequential_paired_binary(
        items,
        alpha~,
        futility_beta=fut_beta,
        min_abs_gain=min_abs,
        min_items~,
      )
    } else {
      let blocks : Array[@stat.InterleavedBlock] = @json.from_json(
        obj.get("blocks").unwrap_or(Json::array([])),
      )
      let direction : @stat.MetricDirection = match obj.get("direction") {
        Some(Json::String("HigherIsBetter")) => HigherIsBetter
        _ => LowerIsBetter
      }
      let null_model : @stat.SequentialNullModel = match obj.get("null_model") {
        None | Some(Json::Null) => ZeroMedianSign
        Some(Json::String(s)) =>
          match s.trim().to_lower() {
            "zero_median_sign" => ZeroMedianSign
            "symmetric_difference" => SymmetricDifference
            other =>
              return Json::object({
                "error": Json::string(
                  "invalid null_model '\{other}'; expected 'zero_median_sign' or 'symmetric_difference'",
                ),
              }).stringify()
          }
        Some(_) =>
          return Json::object({
            "error": Json::string(
              "null_model must be a string ('zero_median_sign' or 'symmetric_difference')",
            ),
          }).stringify()
      }
      let min_rel = match obj.get("min_rel_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.0
      }
      let min_blocks = match obj.get("min_blocks") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 4
      }
      @stat.evaluate_sequential_paired(
        blocks,
        direction~,
        null_model~,
        alpha~,
        futility_beta=fut_beta,
        min_abs_gain=min_abs,
        min_rel_gain=min_rel,
        min_blocks~,
      )
    }
    @json.to_json(res).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_evaluate_multi_objective_web")
pub fn evalloop_evaluate_multi_objective_web(req_json : String) -> String {
  try {
    let parsed = @json.parse(req_json)
    guard parsed is Object(obj) else {
      return Json::object({
        "error": Json::string("request must be JSON object"),
      }).stringify()
    }
    let specs : Array[@stat.MetricSpec] = @json.from_json(
      obj.get("specs").unwrap_or(Json::array([])),
    )
    let measurements : Array[@stat.MetricMeasurement] = @json.from_json(
      obj.get("measurements").unwrap_or(Json::array([])),
    )
    let pb_measurements : Array[@stat.PairedBinaryMetricMeasurement] = match
      obj.get("paired_binary_measurements") {
      Some(pbj) => @json.from_json(pbj)
      None => []
    }
    let base_cfg : @stat.AbaConfig = match obj.get("config") {
      Some(cj) => @json.from_json(cj)
      None => @stat.AbaConfig::default(require_significance=true)
    }
    let acc : @stat.AccuracyStatus = match obj.get("accuracy_status") {
      Some(Json::String("Passed")) => Passed
      Some(Json::String("Failed")) => Failed
      _ => Unverified
    }
    let allow_unv = match obj.get("allow_unverified") {
      Some(Json::True) => true
      _ => false
    }
    let non_inf = match obj.get("objective_non_inferiority_margin") {
      Some(Json::Number(d, ..)) => d
      _ => 0.01
    }
    let res = @stat.evaluate_multi_objective(
      specs,
      measurements,
      paired_binary_measurements=pb_measurements,
      base_config=base_cfg,
      accuracy_status=acc,
      allow_unverified=allow_unv,
      objective_non_inferiority_margin=non_inf,
    )
    @json.to_json(res).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}
