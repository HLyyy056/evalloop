///|
const CLI_VERSION : String = "0.1.0"

///|
fn usage_text() -> String {
  (
    #|EvalLoop v0.1.0 — Pure MoonBit 1.0 Scientific Experimentation & MCP Engine
    #|
    #|USAGE:
    #|  evalloop demo [--out-dir <dir>]
    #|      Run a complete end-to-end optimization scenario (calibration, promotion,
    #|      noise rejection, bucket dedup, compile-fix retry, guard regression,
    #|      track lock, track switch, goal reached, WAL recovery & KB harvest).
    #|
    #|  evalloop stat --json <payload>
    #|      Evaluate A-B-A samples from JSON: {"a1":[...],"b":[...],"a2":[...], ...}
    #|
    #|  evalloop mcp [--wal <path>] [--kb <path>]
    #|      Start a JSON-RPC 2.0 Model Context Protocol (MCP) server over stdio.
    #|      Optionally persists active session WAL and Knowledge Base JSONL to disk.
    #|
    #|  evalloop recover --config <config.json> --wal <session.wal.jsonl>
    #|      Replay and crash-recover a persisted JSONL WAL file.
    #|
    #|  evalloop report --config <config.json> --wal <session.wal.jsonl> [--format md|html|svg] [--out <file>]
    #|      Generate a diagnostic report (Markdown, HTML, or SVG) from a WAL file.
    #|
    #|  evalloop version | help
    #|
  )
}

///|
fn find_flag_value(args : Array[String], flag : String) -> String? {
  for i in 0..<(args.length() - 1) {
    if args[i] == flag {
      return Some(args[i + 1])
    }
  }
  None
}

///|
fn demo_config() -> @engine.ExperimentConfig {
  {
    session_id: "demo-query-opt-2026",
    title: "SQL Query Planner P95 Latency Optimization",
    description: "Generic multi-case latency optimization protecting guard queries with A-B-A verification",
    direction: LowerIsBetter,
    goal_metric: Some(74.0),
    max_evals: 16,
    max_fix_attempts: 2,
    aba: @stat.AbaConfig::default(
      direction=LowerIsBetter,
      max_drift_ratio=0.05,
      noise_multiplier=2.0,
      min_rel_gain=0.02,
      bootstrap_resamples=500,
    ),
    gate: {
      tracks: [
        { name: "join_algo", max_proposals: 5, max_consecutive_failures: 2, },
        { name: "caching", max_proposals: 5, max_consecutive_failures: 2, },
        { name: "memory_pool", max_proposals: 4, max_consecutive_failures: 2, },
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
        {
          name: "policy",
          required: true,
          spec: EnumSet(allowed=["bloom", "robin_hood", "lru", "arena"]),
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

///|
fn demo_hyp(
  id : String,
  track : String,
  title : String,
  mechanism : String,
  bucket_width : Double,
  policy : String,
  file : String,
  patch : String,
) -> @gate.Hypothesis {
  {
    hypothesis_id: id,
    track,
    title,
    mechanism,
    target_metric: "hash_probe_ms",
    cross_bottleneck_reason: None,
    params: { "bucket_width": Number(bucket_width), "policy": Text(policy) },
    target_files: [file],
    patch_content: patch,
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.03,
      falsify_if: "weighted latency fails to drop >= 3% or guard case regresses > 2%",
      guard_invariants: ["exact_row_checksum", "rss_under_1gb"],
    },
  }
}

///|
fn demo_meas(
  hot_a : Double,
  hot_b : Double,
  guard_a : Double,
  guard_b : Double,
  hot_jitter~ : Double = 0.25,
) -> Array[@stat.CaseMeasurement] {
  [
    {
      case_id: "olap_skew_join",
      weight: 0.7,
      role: Primary,
      accuracy_passed: true,
      max_regression_ratio: 0.02,
      a1: [
        hot_a,
        hot_a + hot_jitter,
        hot_a - hot_jitter,
        hot_a + hot_jitter * 0.5,
        hot_a - hot_jitter * 0.5,
        hot_a + hot_jitter * 0.2,
      ],
      b: [
        hot_b,
        hot_b + hot_jitter,
        hot_b - hot_jitter,
        hot_b + hot_jitter * 0.5,
        hot_b - hot_jitter * 0.5,
        hot_b + hot_jitter * 0.2,
      ],
      a2: [
        hot_a + 0.1,
        hot_a + hot_jitter + 0.1,
        hot_a - hot_jitter + 0.1,
        hot_a + hot_jitter * 0.5 + 0.1,
        hot_a - hot_jitter * 0.5 + 0.1,
        hot_a + 0.1,
      ],
    },
    {
      case_id: "oltp_point_lookup",
      weight: 0.3,
      role: Guard,
      accuracy_passed: true,
      max_regression_ratio: 0.02,
      a1: [
        guard_a,
        guard_a + 0.05,
        guard_a - 0.05,
        guard_a + 0.02,
        guard_a - 0.02,
      ],
      b: [
        guard_b,
        guard_b + 0.05,
        guard_b - 0.05,
        guard_b + 0.02,
        guard_b - 0.02,
      ],
      a2: [
        guard_a,
        guard_a + 0.05,
        guard_a - 0.05,
        guard_a + 0.02,
        guard_a - 0.02,
      ],
    },
  ]
}

///|
async fn run_demo(out_dir : String?) -> Unit {
  let cfg = demo_config()
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
  let base = eng.calibrate_baseline(
    "baseline-0",
    {
      "olap_skew_join": [120.0, 120.4, 119.6, 120.2, 119.8, 120.1],
      "oltp_point_lookup": [40.0, 40.05, 39.95, 40.02, 39.98],
    },
    ["hash_probe_ms", "alloc_stall_ms"],
    timestamp_ms=2000L,
  )
  @stdio.stdout.text.write(
    "1. Calibrated baseline-0: weighted metric = \{@report.fmt_fixed(base, 2)} ms\n",
  )
  // Step 2: Verified promotion after one compile-fix retry
  let _ = eng.propose(
    demo_hyp(
      "h-01-bloom", "join_algo", "Add Bloom pre-filter before probe", "Eliminates 65% of skewed probe cache misses",
      32.0, "bloom", "src/planner.mbt", "enable_bloom_prefilter(width=32)",
    ),
    timestamp_ms=3000L,
  )
  let _ = eng.start_eval(job_id="job-compile-err", timestamp_ms=3100L)
  let _ = eng.record_eval_failure(
    "compile",
    "type mismatch in bitmask width",
    timestamp_ms=3200L,
  )
  let r1 = eng.evaluate_aba(
    demo_meas(120.0, 102.0, 40.0, 40.0),
    job_id="job-01",
    timestamp_ms=4000L,
  )
  @stdio.stdout.text.write(
    "2. h-01-bloom (after compile fix retry): \{Repr(r1.verdict)} -> best = \{@report.fmt_fixed(eng.status().best_metric.unwrap(), 2)} ms\n",
  )
  // Step 3: Duplicate parameter bucket rejected by Gate (width 39 maps to same bucket [32,48))
  let d_dup = eng.propose(
    demo_hyp(
      "h-02-dup-bucket", "join_algo", "Minor tweak width=39", "Tests slight width adjustment",
      39.0, "bloom", "src/planner.mbt", "enable_bloom_prefilter(width=39)",
    ),
    timestamp_ms=5000L,
  )
  @stdio.stdout.text.write(
    "3. h-02-dup-bucket: \{Repr(d_dup is Rejected(..))} (blocked by param bucketing)\n",
  )
  // Step 4: Noisy no-gain on join_algo (failure #1)
  let _ = eng.propose(
    demo_hyp(
      "h-03-noisy", "join_algo", "Robin-Hood probe width=64", "Reduces probe variance under load",
      64.0, "robin_hood", "src/planner.mbt", "use_robin_hood(width=64)",
    ),
    timestamp_ms=6000L,
  )
  let r3 = eng.evaluate_aba(
    demo_meas(102.0, 99.5, 40.0, 40.0, hot_jitter=4.5),
    job_id="job-03",
    timestamp_ms=7000L,
  )
  @stdio.stdout.text.write(
    "4. h-03-noisy: \{Repr(r3.verdict)} (noise floor blocked false positive)\n",
  )
  // Step 5: Guard regression on join_algo (failure #2 -> locks join_algo!)
  let _ = eng.propose(
    demo_hyp(
      "h-04-guard-reg", "join_algo", "Aggressive prefetch width=96", "Prefetches 4 buckets ahead",
      96.0, "robin_hood", "src/planner.mbt", "use_prefetch_4x(width=96)",
    ),
    timestamp_ms=8000L,
  )
  let r4 = eng.evaluate_aba(
    demo_meas(102.0, 96.0, 40.0, 42.5),
    job_id="job-04",
    timestamp_ms=9000L,
  )
  @stdio.stdout.text.write(
    "5. h-04-guard-reg: \{Repr(r4.verdict)} -> track 'join_algo' LOCKED\n",
  )
  // Step 6: Pivot to caching track -> big win reaches goal <= 74.0!
  let _ = eng.propose(
    demo_hyp(
      "h-05-lru-cache", "caching", "Hot partition LRU plan cache", "Caches probe hash partitions for recurring skew keys",
      32.0, "lru", "src/cache.mbt", "enable_partition_lru(width=32)",
    ),
    timestamp_ms=10000L,
  )
  let r5 = eng.evaluate_aba(
    demo_meas(102.0, 86.0, 40.0, 38.5),
    job_id="job-05",
    timestamp_ms=11000L,
  )
  @stdio.stdout.text.write(
    "6. h-05-lru-cache: \{Repr(r5.verdict)} -> best = \{@report.fmt_fixed(eng.status().best_metric.unwrap(), 2)} ms, phase = \{eng.status().phase.label()}\n",
  )
  // Step 7: Harvest KB and verify WAL recovery
  let knowledge = @kb.KnowledgeBase::new()
  let harvested = knowledge.harvest_from_engine(
    eng,
    domain="sql-engine",
    tags=["olap", "skew-join", "p95"],
    numeric_profile={ "baseline_ms": base },
  )
  let wal_text = eng.export_wal_jsonl()
  let (_, rec_out) = @engine.ExperimentEngine::recover_from_wal(cfg, wal_text)
  @stdio.stdout.text.write(
    "7. Harvested \{harvested.length()} KB entries; WAL recovery verified: \{Repr(rec_out)}\n",
  )
  if out_dir is Some(dir) {
    @fs.mkdir(dir, recursive=true, allow_existing=true)
    let kb_hits = knowledge.query({
      domain: "sql-engine",
      track: None,
      bottleneck: Some("hash_probe_ms"),
      tags: ["olap", "skew-join"],
      numeric_profile: { "baseline_ms": base },
      outcome_filter: None,
      top_k: 5,
    })
    @fs.write_text("\{dir}/session.wal.jsonl", wal_text)
    @fs.write_text("\{dir}/kb.jsonl", knowledge.to_jsonl())
    @fs.write_text("\{dir}/kb.md", knowledge.export_markdown())
    @fs.write_text(
      "\{dir}/report.md",
      @report.render_markdown_report(eng, kb_matches=kb_hits),
    )
    @fs.write_text(
      "\{dir}/report.html",
      @report.render_html_report(eng, kb_matches=kb_hits),
    )
    @fs.write_text(
      "\{dir}/trajectory.svg",
      @report.render_trajectory_svg(eng.status()),
    )
    if eng.last_eval_result is Some(last) && !last.cases.is_empty() {
      @fs.write_text(
        "\{dir}/aba_distribution.svg",
        @report.render_aba_distribution_svg(
          last.cases[0].case_id,
          last.cases[0].aba,
        ),
      )
    }
    @stdio.stdout.text.write("Artifacts written to \{dir}/\n")
  }
}

///|
async fn run_stat_cmd(json_payload : String) -> Unit {
  let j = @json.parse(json_payload)
  guard j is Object(obj) else {
    fail("stat payload must be a JSON object with keys a1, b, a2")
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
  let direction : @stat.MetricDirection = match obj.get("direction") {
    Some(Json::String("HigherIsBetter")) => HigherIsBetter
    _ => LowerIsBetter
  }
  let max_drift = match obj.get("max_drift_ratio") {
    Some(Json::Number(d, ..)) => d
    _ => 0.05
  }
  let min_rel = match obj.get("min_rel_gain") {
    Some(Json::Number(d, ..)) => d
    _ => 0.01
  }
  let cfg = @stat.AbaConfig::default(
    direction~,
    max_drift_ratio=max_drift,
    min_rel_gain=min_rel,
  )
  let res = @stat.evaluate_aba(a1, b, a2, config=cfg)
  @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
}

///|
async fn run_mcp_stdio(wal_path : String?, kb_path : String?) -> Unit {
  let knowledge = match kb_path {
    Some(p) =>
      if @fs.exists(p) {
        let raw = @fs.read_text(p)
        @kb.KnowledgeBase::from_jsonl(raw)
      } else {
        @kb.KnowledgeBase::new()
      }
    None => @kb.KnowledgeBase::new()
  }
  let server = @mcp.EvalLoopMcpServer::new(kb=knowledge)
  while @stdio.stdin.text.read_line() is Some(line) {
    if server.handle_line(line) is Some(resp) {
      // Persist WAL and KB atomically when paths are configured.
      if wal_path is Some(wp) && server.active_engine() is Some(eng) {
        @fs.write_text(wp, eng.export_wal_jsonl())
      }
      if kb_path is Some(kp) {
        @fs.write_text(kp, server.kb.to_jsonl())
      }
      @stdio.stdout.text.write("\{resp}\n")
    }
  }
}

///|
async fn run_recover_cmd(config_path : String, wal_path : String) -> Unit {
  let cfg_raw = @fs.read_text(config_path)
  let wal_raw = @fs.read_text(wal_path)
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let (eng, outcome) = @engine.ExperimentEngine::recover_from_wal(cfg, wal_raw)
  let out = Json::object({
    "recovery_outcome": @json.to_json(outcome),
    "status": @json.to_json(eng.status()),
    "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_report_cmd(
  config_path : String,
  wal_path : String,
  fmt : String,
  out_path : String?,
) -> Unit {
  let cfg_raw = @fs.read_text(config_path)
  let wal_raw = @fs.read_text(wal_path)
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let (eng, _) = @engine.ExperimentEngine::recover_from_wal(cfg, wal_raw)
  let content = match fmt {
    "html" => @report.render_html_report(eng)
    "svg" => @report.render_trajectory_svg(eng.status())
    _ => @report.render_markdown_report(eng)
  }
  match out_path {
    Some(p) => {
      @fs.write_text(p, content)
      @stdio.stdout.text.write("Report written to \{p}\n")
    }
    None => @stdio.stdout.text.write(content)
  }
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    @stdio.stdout.text.write(usage_text())
    return
  }
  match args[1] {
    "version" | "--version" | "-v" =>
      @stdio.stdout.text.write("evalloop \{CLI_VERSION}\n")
    "help" | "--help" | "-h" => @stdio.stdout.text.write(usage_text())
    "demo" => {
      let out_dir = find_flag_value(args, "--out-dir")
      run_demo(out_dir)
    }
    "stat" =>
      match find_flag_value(args, "--json") {
        Some(payload) => run_stat_cmd(payload)
        None => fail("evalloop stat requires --json <payload>")
      }
    "mcp" => {
      let wal_path = find_flag_value(args, "--wal")
      let kb_path = find_flag_value(args, "--kb")
      run_mcp_stdio(wal_path, kb_path)
    }
    "recover" => {
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      let wal = find_flag_value(args, "--wal").unwrap_or("")
      if cfg.is_empty() || wal.is_empty() {
        fail("evalloop recover requires --config <file> --wal <file>")
      }
      run_recover_cmd(cfg, wal)
    }
    "report" => {
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      let wal = find_flag_value(args, "--wal").unwrap_or("")
      let fmt = find_flag_value(args, "--format").unwrap_or("md")
      let out = find_flag_value(args, "--out")
      if cfg.is_empty() || wal.is_empty() {
        fail("evalloop report requires --config <file> --wal <file>")
      }
      run_report_cmd(cfg, wal, fmt, out)
    }
    other => {
      @stdio.stderr.text.write("Unknown command: \{other}\n")
      @stdio.stderr.text.write(usage_text())
    }
  }
}
