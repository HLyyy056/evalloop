///|
let web_mcp_server : Ref[@mcp.EvalLoopMcpServer] = Ref::{
  val: @mcp.EvalLoopMcpServer::new(),
}

///|
let web_kb : Ref[@kb.KnowledgeBase] = Ref::{ val: @kb.KnowledgeBase::new(), }

///|
#export_name("evalloop_version")
pub fn evalloop_version() -> String {
  "0.1.0"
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
    let cfg = @stat.AbaConfig::default(
      direction~,
      max_drift_ratio=max_drift,
      noise_multiplier=noise_mult,
      min_rel_gain=min_rel,
      require_significance=require_sig,
      bootstrap_resamples=600,
    )
    let res = @stat.evaluate_aba(a1, b, a2, config=cfg)
    let svg = @report.render_aba_distribution_svg(case_id, res)
    Json::object({ "result": @json.to_json(res), "svg": Json::string(svg) }).stringify()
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
#export_name("evalloop_run_scenario")
pub fn evalloop_run_scenario(name : String) -> String {
  try {
    let cfg = build_scenario_config(name)
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
    let kb = @kb.KnowledgeBase::new()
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
      let _ = kb.harvest_from_engine(
        eng,
        domain="sql-engine",
        tags=["drift", "thermal-throttle"],
        numeric_profile={ "baseline_ms": 96.0 },
      )
    } else {
      // Full SQL planner scenario: promote -> bucket dedup -> noise no-gain -> guard regress (track lock) -> track switch -> goal reached!
      let _ = eng.calibrate_baseline(
        "baseline-0",
        {
          "olap_skew_join": [120.0, 120.3, 119.7, 120.1, 119.9],
          "oltp_point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
        },
        ["hash_probe_ms", "alloc_stall_ms"],
        timestamp_ms=2000L,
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
      // Bucket duplicate rejected
      let _ = eng.propose(
        {
          hypothesis_id: "h-02-dup",
          track: "join_algo",
          title: "Duplicate bucket width=39",
          mechanism: "Same 16-wide bucket as 32",
          target_metric: "hash_probe_ms",
          cross_bottleneck_reason: None,
          params: { "bucket_width": Number(39.0) },
          target_files: ["src/planner.mbt"],
          patch_content: "bloom_prefilter(39)",
          falsification: {
            expected_direction: LowerIsBetter,
            min_expected_rel_gain: 0.03,
            falsify_if: "gain < 3%",
            guard_invariants: ["exact_rows"],
          },
        },
        timestamp_ms=5000L,
      )
      // Noise-masked no-gain (failure #1)
      let _ = eng.propose(
        {
          hypothesis_id: "h-03-noisy",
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
        timestamp_ms=6000L,
      )
      let _ = eng.evaluate_aba(
        [
          mk_case("olap_skew_join", 0.7, Primary, 102.0, 99.5, 4.5),
          mk_case("oltp_point_lookup", 0.3, Guard, 40.0, 40.0, 0.05),
        ],
        timestamp_ms=7000L,
      )
      // Guard regression (failure #2 -> locks join_algo)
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
      // Pivot to caching track -> goal reached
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
      let _ = kb.harvest_from_engine(
        eng,
        domain="sql-engine",
        tags=["olap", "skew-join", "p95"],
        numeric_profile={ "baseline_ms": 96.0 },
      )
    }
    web_kb.val = kb
    let st = eng.status()
    let aba_svg = match eng.last_eval_result {
      Some(last) if !last.cases.is_empty() =>
        @report.render_aba_distribution_svg(
          last.cases[0].case_id,
          last.cases[0].aba,
        )
      _ => ""
    }
    Json::object({
      "config": @json.to_json(cfg),
      "status": @json.to_json(st),
      "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
      "wal_jsonl": Json::string(eng.export_wal_jsonl()),
      "trajectory_svg": Json::string(@report.render_trajectory_svg(st)),
      "tracks_svg": Json::string(@report.render_tracks_svg(st.tracks)),
      "aba_svg": Json::string(aba_svg),
      "markdown_report": Json::string(@report.render_markdown_report(eng)),
      "kb_markdown": Json::string(kb.export_markdown()),
      "kb_entries": @json.to_json(kb.entries),
    }).stringify()
  } catch {
    err => Json::object({ "error": Json::string("\{Repr(err)}") }).stringify()
  }
}

///|
#export_name("evalloop_recover_wal")
pub fn evalloop_recover_wal(config_json : String, wal_jsonl : String) -> String {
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
    }).stringify()
  } catch {
    err =>
      Json::object({
        "ok": Json::boolean(false),
        "error": Json::string("\{Repr(err)}"),
      }).stringify()
  }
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
