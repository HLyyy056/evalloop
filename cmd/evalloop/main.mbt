///|
const CLI_VERSION : String = "0.2.0"

///|
fn usage_text() -> String {
  (
    #|EvalLoop v0.2.0 — Pure MoonBit 1.0 Scientific Experimentation & MCP Engine
    #|
    #|USAGE (Universal --run-dir Lifecycle):
    #|  evalloop init --run-dir <dir> --config <config.json>
    #|  evalloop calibrate --run-dir <dir> --snapshot <id> --samples <samples.json> [--bottlenecks a,b]
    #|  evalloop propose --run-dir <dir> --hypothesis <hypothesis.json>
    #|  evalloop start-eval --run-dir <dir> [--job-id <id>]
    #|  evalloop record-failure --run-dir <dir> --stage <compile|runtime|accuracy> --message <msg>
    #|  evalloop evaluate --run-dir <dir> --measurements <meas.json> [--domain <d>] [--tags a,b] [--new-bottlenecks a,b]
    #|  evalloop status --run-dir <dir>
    #|  evalloop recover (--run-dir <dir> | --config <config.json> --wal <session.wal.jsonl>)
    #|  evalloop kb-query --run-dir <dir> --query <query.json> [--markdown]
    #|  evalloop report (--run-dir <dir> | --config <cfg> --wal <wal>) [--format md|html|svg] [--theme light|dark] [--out <file>]
    #|
    #|BENCHMARK INGESTION (Zero-Dep Multi-Format Adapters):
    #|  evalloop ingest --format <csv|hyperfine|llm_jsonl|json|jsonl|ascend_msprof|nvidia_ncu> \
    #|                  --input <file> [--metric-col <col>] [--filter <col=val>] [--path <json.path>] \
    #|                  [--command-index N] [--command-filter <str>] [--llm-metric score|pass|latency_ms] \
    #|                  [--min-pass-rate F] [--target <name>] [--bottleneck-cols a,b] \
    #|                  [--scale F] [--unit U] [--warmup-drop N]
    #|
    #|MCP SERVER & STANDALONE TOOLS:
    #|  evalloop mcp [--run-dir <dir>] [--wal <path>] [--kb <path>]
    #|      Start standard JSON-RPC 2.0 stdio MCP Server (13 tools + 4 resources).
    #|      With --run-dir, auto-recovers existing WAL & KB on startup and writes atomically.
    #|  evalloop stat --json <payload>
    #|  evalloop demo [--out-dir <dir>]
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
fn find_all_flag_values(args : Array[String], flag : String) -> Array[String] {
  let out : Array[String] = []
  for i in 0..<(args.length() - 1) {
    if args[i] == flag {
      out.push(args[i + 1])
    }
  }
  out
}

///|
fn has_flag(args : Array[String], flag : String) -> Bool {
  for a in args {
    if a == flag {
      return true
    }
  }
  false
}

///|
fn split_csv_arg(raw : String?) -> Array[String] {
  let out : Array[String] = []
  if raw is Some(s) {
    for part in s.split(",") {
      let t = part.trim().to_owned()
      if !t.is_empty() {
        out.push(t)
      }
    }
  }
  out
}

///|
/// Crash-safe atomic text write: flush `.tmp` with `sync=Data`, then rename.
async fn atomic_write_text(path : String, content : String) -> Unit {
  let tmp = "\{path}.tmp"
  @fs.write_text(tmp, content)
  @fs.rename(tmp, path, replace=true)
}

///|
/// Persist `config.json`, `session.wal.jsonl`, `state.json`, and `kb.jsonl`
/// atomically into `run_dir`.
async fn persist_run_dir(
  run_dir : String,
  eng : @engine.ExperimentEngine,
  knowledge : @kb.KnowledgeBase?,
) -> Unit {
  @fs.mkdir(run_dir, recursive=true, allow_existing=true)
  atomic_write_text(
    "\{run_dir}/config.json",
    @json.to_json(eng.config).stringify(indent=2) + "\n",
  )
  atomic_write_text("\{run_dir}/session.wal.jsonl", eng.export_wal_jsonl())
  atomic_write_text(
    "\{run_dir}/state.json",
    @json.to_json(eng.status()).stringify(indent=2) + "\n",
  )
  if knowledge is Some(k) {
    atomic_write_text("\{run_dir}/kb.jsonl", k.to_jsonl())
  }
}

///|
async fn load_run_dir(
  run_dir : String,
  recover~ : Bool = false,
) -> (@engine.ExperimentEngine, @engine.RecoveryOutcome, @kb.KnowledgeBase) {
  let cfg_raw = @fs.read_text("\{run_dir}/config.json")
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let wal_path = "\{run_dir}/session.wal.jsonl"
  let (eng, outcome) = if @fs.exists(wal_path) {
    let wal_raw = @fs.read_text(wal_path)
    if recover {
      @engine.ExperimentEngine::recover_from_wal(cfg, wal_raw)
    } else {
      (
        @engine.ExperimentEngine::load_from_wal(cfg, wal_raw),
        @engine.RecoveryOutcome::Clean,
      )
    }
  } else {
    (@engine.ExperimentEngine::new(cfg), @engine.RecoveryOutcome::Clean)
  }
  let kb_path = "\{run_dir}/kb.jsonl"
  let knowledge = if @fs.exists(kb_path) {
    @kb.KnowledgeBase::from_jsonl(@fs.read_text(kb_path))
  } else {
    @kb.KnowledgeBase::new()
  }
  (eng, outcome, knowledge)
}

///|
fn next_logical_ts(eng : @engine.ExperimentEngine) -> Int64 {
  (eng.wal.length() + 1).to_int64() * 1000L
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
  let _ = eng.propose(
    demo_hyp(
      "h-02-noisy", "join_algo", "Robin-Hood probe width=64", "Reduces probe variance under load",
      64.0, "robin_hood", "src/planner.mbt", "use_robin_hood(width=64)",
    ),
    timestamp_ms=5000L,
  )
  let r2 = eng.evaluate_aba(
    demo_meas(102.0, 99.5, 40.0, 40.0, hot_jitter=4.5),
    job_id="job-02",
    timestamp_ms=6000L,
  )
  @stdio.stdout.text.write(
    "3. h-02-noisy: \{Repr(r2.verdict)} (noise floor blocked false positive)\n",
  )
  let d_dup = eng.propose(
    demo_hyp(
      "h-03-dup-bucket", "join_algo", "Minor tweak width=71", "Tests slight width adjustment in same failed bucket b4",
      71.0, "robin_hood", "src/planner.mbt", "use_robin_hood(width=71)",
    ),
    timestamp_ms=7000L,
  )
  @stdio.stdout.text.write(
    "4. h-03-dup-bucket: \{Repr(d_dup is Rejected(..))} (blocked by param bucketing on best-1)\n",
  )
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
    "6. h-05-lru-cache: \{Repr(r5.verdict)} -> best = \{@report.fmt_fixed(eng.status().best_metric.unwrap(), 2)} ms, status = \{eng.status().phase.semantic_label()}\n",
  )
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
    persist_run_dir(dir, eng, Some(knowledge))
    atomic_write_text("\{dir}/kb.md", knowledge.export_markdown())
    atomic_write_text(
      "\{dir}/report.md",
      @report.render_markdown_report(eng, kb_matches=kb_hits),
    )
    atomic_write_text(
      "\{dir}/report.html",
      @report.render_html_report(eng, kb_matches=kb_hits),
    )
    atomic_write_text(
      "\{dir}/trajectory.svg",
      @report.render_trajectory_svg(eng.status()),
    )
    if eng.last_eval_result is Some(last) && !last.cases.is_empty() {
      atomic_write_text(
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
  let warmup_opt : Int32? = match obj.get("warmup_drop") {
    Some(Json::Number(d, ..)) => Some(d.to_int())
    _ => None
  }
  let cfg = match warmup_opt {
    Some(w) =>
      @stat.AbaConfig::default(
        direction~,
        max_drift_ratio=max_drift,
        min_rel_gain=min_rel,
        warmup_drop=w,
      )
    None =>
      @stat.AbaConfig::default(
        direction~,
        max_drift_ratio=max_drift,
        min_rel_gain=min_rel,
      )
  }
  let res = @stat.evaluate_aba(a1, b, a2, config=cfg)
  @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
}

///|
async fn run_ingest_cmd(args : Array[String]) -> Unit {
  let fmt = find_flag_value(args, "--format")
    .unwrap_or("")
    .trim()
    .to_lower()
    .to_owned()
  let input_path = find_flag_value(args, "--input").unwrap_or("")
  if fmt.is_empty() || input_path.is_empty() {
    fail("evalloop ingest requires --format <fmt> --input <file>")
  }
  let raw = @fs.read_text(input_path)
  let warmup_drop = match find_flag_value(args, "--warmup-drop") {
    Some(s) => @string.parse_int(s)
    None => 0
  }
  let scale = match find_flag_value(args, "--scale") {
    Some(s) => @string.parse_double(s)
    None => 1.0
  }
  let unit = find_flag_value(args, "--unit").unwrap_or("ms")
  let res = match fmt {
    "csv" | "generic_csv" => {
      let metric_col = find_flag_value(args, "--metric-col").unwrap_or("")
      if metric_col.is_empty() {
        fail("csv ingest requires --metric-col <column>")
      }
      let filters : Array[@ingest.CsvFilter] = []
      for f_raw in find_all_flag_values(args, "--filter") {
        let parts : Array[String] = []
        for p in f_raw.split("=") {
          parts.push(p.to_owned())
        }
        if parts.length() >= 2 {
          filters.push({
            column: parts[0],
            op: Equals,
            value: parts[1:].to_owned().join("="),
          })
        }
      }
      let bn_cols = split_csv_arg(find_flag_value(args, "--bottleneck-cols"))
      @ingest.ingest_generic_csv(
        raw,
        options=@ingest.CsvIngestOptions::default(
          metric_column=metric_col,
          filters~,
          warmup_drop~,
          unit~,
          scale~,
          bottleneck_columns=bn_cols,
        ),
      )
    }
    "hyperfine" | "hyperfine_json" => {
      let cmd_idx = match find_flag_value(args, "--command-index") {
        Some(s) => @string.parse_int(s)
        None => 0
      }
      let scale_ms = unit != "s"
      match find_flag_value(args, "--command-filter") {
        Some(cf) =>
          @ingest.ingest_hyperfine_json(
            raw,
            command_index=cmd_idx,
            command_filter=cf,
            scale_to_ms=scale_ms,
            warmup_drop~,
          )
        None =>
          @ingest.ingest_hyperfine_json(
            raw,
            command_index=cmd_idx,
            scale_to_ms=scale_ms,
            warmup_drop~,
          )
      }
    }
    "llm_jsonl" | "llm_eval_jsonl" => {
      let m_field : @ingest.LlmMetricField = match
        find_flag_value(args, "--llm-metric").unwrap_or("score") {
        "pass" | "PassFlag" => PassFlag
        "latency_ms" | "LatencyMs" => LatencyMs
        _ => Score
      }
      let min_pass = match find_flag_value(args, "--min-pass-rate") {
        Some(s) => @string.parse_double(s)
        None => 0.0
      }
      @ingest.ingest_llm_eval_jsonl(
        raw,
        metric=m_field,
        warmup_drop~,
        min_pass_rate=min_pass,
      )
    }
    "json" | "generic_json" => {
      let path = find_flag_value(args, "--path").unwrap_or("")
      let mname = find_flag_value(args, "--metric-col").unwrap_or(
        if path.is_empty() {
          "metric"
        } else {
          path
        },
      )
      @ingest.ingest_generic_json(
        raw,
        path~,
        metric_name=mname,
        unit~,
        scale~,
        warmup_drop~,
      )
    }
    "jsonl" | "generic_jsonl" => {
      let path = find_flag_value(args, "--path").unwrap_or("")
      if path.is_empty() {
        fail("jsonl ingest requires --path <field.path>")
      }
      @ingest.ingest_generic_jsonl(
        raw,
        field_path=path,
        unit~,
        scale~,
        warmup_drop~,
      )
    }
    "ascend_msprof" | "nvidia_ncu" => {
      let target = find_flag_value(args, "--target").unwrap_or("")
      @ingest.ingest_csv_preset(raw, fmt, target_name=target, warmup_drop~)
    }
    other => fail("unsupported ingest format: \{other}")
  }
  @stdio.stdout.text.write("\{@json.to_json(res).stringify(indent=2)}\n")
}

///|
async fn run_mcp_stdio(
  run_dir : String?,
  wal_path : String?,
  kb_path : String?,
) -> Unit {
  let knowledge = match run_dir {
    Some(dir) => {
      let kp = "\{dir}/kb.jsonl"
      if @fs.exists(kp) {
        @kb.KnowledgeBase::from_jsonl(@fs.read_text(kp))
      } else {
        @kb.KnowledgeBase::new()
      }
    }
    None =>
      match kb_path {
        Some(p) if @fs.exists(p) =>
          @kb.KnowledgeBase::from_jsonl(@fs.read_text(p))
        _ => @kb.KnowledgeBase::new()
      }
  }
  let server = @mcp.EvalLoopMcpServer::new(kb=knowledge)
  // Auto-resume active session from --run-dir on startup!
  if run_dir is Some(dir) {
    @fs.mkdir(dir, recursive=true, allow_existing=true)
    if @fs.exists("\{dir}/config.json") {
      let (eng, _, _) = load_run_dir(dir, recover=true)
      server.register_engine(eng)
    }
  }
  while @stdio.stdin.text.read_line() is Some(line) {
    if server.handle_line(line) is Some(resp) {
      if run_dir is Some(dir) {
        if server.active_engine() is Some(eng) {
          persist_run_dir(dir, eng, Some(server.kb))
        } else {
          atomic_write_text("\{dir}/kb.jsonl", server.kb.to_jsonl())
        }
      } else {
        if wal_path is Some(wp) && server.active_engine() is Some(eng) {
          atomic_write_text(wp, eng.export_wal_jsonl())
        }
        if kb_path is Some(kp) {
          atomic_write_text(kp, server.kb.to_jsonl())
        }
      }
      @stdio.stdout.text.write("\{resp}\n")
    }
  }
}

///|
async fn run_init_cmd(run_dir : String, config_path : String) -> Unit {
  let cfg_raw = @fs.read_text(config_path)
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
  persist_run_dir(run_dir, eng, Some(@kb.KnowledgeBase::new()))
  @stdio.stdout.text.write(
    "\{@json.to_json(eng.status()).stringify(indent=2)}\n",
  )
}

///|
async fn run_calibrate_cmd(
  run_dir : String,
  snapshot_id : String,
  samples_path : String,
  bottlenecks : Array[String],
) -> Unit {
  let (eng, _, knowledge) = load_run_dir(run_dir)
  let raw = @fs.read_text(samples_path)
  let samples : Map[String, Array[Double]] = @json.from_json(@json.parse(raw))
  let weighted = eng.calibrate_baseline(
    snapshot_id,
    samples,
    bottlenecks,
    timestamp_ms=next_logical_ts(eng),
  )
  persist_run_dir(run_dir, eng, Some(knowledge))
  let out = Json::object({
    "weighted_baseline": Json::number(weighted),
    "status": @json.to_json(eng.status()),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_propose_cmd(run_dir : String, hyp_path : String) -> Unit {
  let (eng, _, knowledge) = load_run_dir(run_dir)
  let hyp : @gate.Hypothesis = @json.from_json(
    @json.parse(@fs.read_text(hyp_path)),
  )
  let dec = eng.propose(hyp, timestamp_ms=next_logical_ts(eng))
  persist_run_dir(run_dir, eng, Some(knowledge))
  let out = Json::object({
    "decision": @json.to_json(dec),
    "status": @json.to_json(eng.status()),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_start_eval_cmd(run_dir : String, job_id : String?) -> Unit {
  let (eng, _, knowledge) = load_run_dir(run_dir)
  let jid = match job_id {
    Some(id) => eng.start_eval(job_id=id, timestamp_ms=next_logical_ts(eng))
    None => eng.start_eval(timestamp_ms=next_logical_ts(eng))
  }
  persist_run_dir(run_dir, eng, Some(knowledge))
  let out = Json::object({
    "job_id": Json::string(jid),
    "status": @json.to_json(eng.status()),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_record_failure_cmd(
  run_dir : String,
  stage : String,
  message : String,
) -> Unit {
  let (eng, _, knowledge) = load_run_dir(run_dir)
  let phase = eng.record_eval_failure(
    stage,
    message,
    timestamp_ms=next_logical_ts(eng),
  )
  persist_run_dir(run_dir, eng, Some(knowledge))
  let out = Json::object({
    "phase": @json.to_json(phase),
    "status": @json.to_json(eng.status()),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_evaluate_cmd(
  run_dir : String,
  meas_path : String,
  domain : String,
  tags : Array[String],
  new_bottlenecks : Array[String],
) -> Unit {
  let (eng, _, knowledge) = load_run_dir(run_dir)
  let measurements : Array[@stat.CaseMeasurement] = @json.from_json(
    @json.parse(@fs.read_text(meas_path)),
  )
  let res = eng.evaluate_aba(
    measurements,
    new_bottlenecks~,
    timestamp_ms=next_logical_ts(eng),
  )
  let harvested = knowledge.harvest_from_engine(eng, domain~, tags~)
  persist_run_dir(run_dir, eng, Some(knowledge))
  let out = Json::object({
    "evaluation": @json.to_json(res),
    "harvested_kb_entries": Json::number(harvested.length().to_double()),
    "status": @json.to_json(eng.status()),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_status_cmd(run_dir : String) -> Unit {
  let (eng, _, _) = load_run_dir(run_dir)
  let out = Json::object({
    "status": @json.to_json(eng.status()),
    "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_kb_query_cmd(
  run_dir : String,
  query_path : String,
  want_md : Bool,
) -> Unit {
  let (_, _, knowledge) = load_run_dir(run_dir)
  let q : @kb.KbQuery = @json.from_json(@json.parse(@fs.read_text(query_path)))
  let matches = knowledge.query(q)
  let obj : Map[String, Json] = {
    "matches": @json.to_json(matches),
    "total_kb_entries": Json::number(knowledge.length().to_double()),
  }
  if want_md {
    obj["markdown"] = Json::string(knowledge.export_markdown())
  }
  @stdio.stdout.text.write("\{Json::object(obj).stringify(indent=2)}\n")
}

///|
async fn run_recover_cmd(
  run_dir : String?,
  config_path : String,
  wal_path : String,
) -> Unit {
  let (eng, outcome) = match run_dir {
    Some(dir) => {
      let (e, o, k) = load_run_dir(dir, recover=true)
      persist_run_dir(dir, e, Some(k))
      (e, o)
    }
    None => {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(config_path)),
      )
      @engine.ExperimentEngine::recover_from_wal(cfg, @fs.read_text(wal_path))
    }
  }
  let out = Json::object({
    "recovery_outcome": @json.to_json(outcome),
    "status": @json.to_json(eng.status()),
    "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_report_cmd(
  run_dir : String?,
  config_path : String,
  wal_path : String,
  fmt : String,
  theme : String,
  out_path : String?,
) -> Unit {
  let eng = match run_dir {
    Some(dir) => {
      let (e, _, _) = load_run_dir(dir)
      e
    }
    None => {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(config_path)),
      )
      let (e, _) = @engine.ExperimentEngine::recover_from_wal(
        cfg,
        @fs.read_text(wal_path),
      )
      e
    }
  }
  let content = match fmt {
    "html" => @report.render_html_report(eng, theme~)
    "svg" => @report.render_trajectory_svg(eng.status(), theme~)
    _ => @report.render_markdown_report(eng)
  }
  match out_path {
    Some(p) => {
      atomic_write_text(p, content)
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
    "demo" => run_demo(find_flag_value(args, "--out-dir"))
    "stat" =>
      match find_flag_value(args, "--json") {
        Some(payload) => run_stat_cmd(payload)
        None => fail("evalloop stat requires --json <payload>")
      }
    "ingest" => run_ingest_cmd(args)
    "mcp" =>
      run_mcp_stdio(
        find_flag_value(args, "--run-dir"),
        find_flag_value(args, "--wal"),
        find_flag_value(args, "--kb"),
      )
    "init" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      if run_dir.is_empty() || cfg.is_empty() {
        fail("evalloop init requires --run-dir <dir> --config <config.json>")
      }
      run_init_cmd(run_dir, cfg)
    }
    "calibrate" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let snap = find_flag_value(args, "--snapshot").unwrap_or("baseline-0")
      let samples = find_flag_value(args, "--samples").unwrap_or("")
      if run_dir.is_empty() || samples.is_empty() {
        fail(
          "evalloop calibrate requires --run-dir <dir> --samples <samples.json>",
        )
      }
      run_calibrate_cmd(
        run_dir,
        snap,
        samples,
        split_csv_arg(find_flag_value(args, "--bottlenecks")),
      )
    }
    "propose" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let hyp = find_flag_value(args, "--hypothesis").unwrap_or("")
      if run_dir.is_empty() || hyp.is_empty() {
        fail(
          "evalloop propose requires --run-dir <dir> --hypothesis <hyp.json>",
        )
      }
      run_propose_cmd(run_dir, hyp)
    }
    "start-eval" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      if run_dir.is_empty() {
        fail("evalloop start-eval requires --run-dir <dir>")
      }
      run_start_eval_cmd(run_dir, find_flag_value(args, "--job-id"))
    }
    "record-failure" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let stage = find_flag_value(args, "--stage").unwrap_or("")
      let msg = find_flag_value(args, "--message").unwrap_or("")
      if run_dir.is_empty() || stage.is_empty() || msg.is_empty() {
        fail(
          "evalloop record-failure requires --run-dir <dir> --stage <stage> --message <msg>",
        )
      }
      run_record_failure_cmd(run_dir, stage, msg)
    }
    "evaluate" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let meas = find_flag_value(args, "--measurements").unwrap_or("")
      if run_dir.is_empty() || meas.is_empty() {
        fail(
          "evalloop evaluate requires --run-dir <dir> --measurements <meas.json>",
        )
      }
      run_evaluate_cmd(
        run_dir,
        meas,
        find_flag_value(args, "--domain").unwrap_or("general"),
        split_csv_arg(find_flag_value(args, "--tags")),
        split_csv_arg(find_flag_value(args, "--new-bottlenecks")),
      )
    }
    "status" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      if run_dir.is_empty() {
        fail("evalloop status requires --run-dir <dir>")
      }
      run_status_cmd(run_dir)
    }
    "kb-query" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let q = find_flag_value(args, "--query").unwrap_or("")
      if run_dir.is_empty() || q.is_empty() {
        fail("evalloop kb-query requires --run-dir <dir> --query <query.json>")
      }
      run_kb_query_cmd(run_dir, q, has_flag(args, "--markdown"))
    }
    "recover" => {
      let run_dir = find_flag_value(args, "--run-dir")
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      let wal = find_flag_value(args, "--wal").unwrap_or("")
      if run_dir is None && (cfg.is_empty() || wal.is_empty()) {
        fail(
          "evalloop recover requires --run-dir <dir> or (--config <f> --wal <f>)",
        )
      }
      run_recover_cmd(run_dir, cfg, wal)
    }
    "report" => {
      let run_dir = find_flag_value(args, "--run-dir")
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      let wal = find_flag_value(args, "--wal").unwrap_or("")
      if run_dir is None && (cfg.is_empty() || wal.is_empty()) {
        fail(
          "evalloop report requires --run-dir <dir> or (--config <f> --wal <f>)",
        )
      }
      run_report_cmd(
        run_dir,
        cfg,
        wal,
        find_flag_value(args, "--format").unwrap_or("md"),
        find_flag_value(args, "--theme").unwrap_or("light"),
        find_flag_value(args, "--out"),
      )
    }
    other => {
      @stdio.stderr.text.write("Unknown command: \{other}\n")
      @stdio.stderr.text.write(usage_text())
    }
  }
}
