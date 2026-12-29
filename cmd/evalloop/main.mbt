///|
const CLI_VERSION : String = "0.3.0"

///|
fn usage_text() -> String {
  (
    #|EvalLoop v0.3.0 — Pure MoonBit 1.0 Scientific Experimentation & MCP Engine
    #|
    #|USAGE (Universal --run-dir Lifecycle, Cross-Process Locked):
    #|  evalloop init --run-dir <dir> --config <config.json>
    #|  evalloop calibrate --run-dir <dir> --snapshot <id> --samples <samples.json> [--bottlenecks a,b]
    #|  evalloop propose --run-dir <dir> --hypothesis <hypothesis.json>
    #|  evalloop start-eval --run-dir <dir> [--job-id <id>]
    #|  evalloop record-failure --run-dir <dir> --stage <compile|runtime|accuracy> --message <msg>
    #|  evalloop evaluate --run-dir <dir> --measurements <meas.json> [--job-id <id>] [--domain <d>] [--tags a,b] [--new-bottlenecks a,b]
    #|  evalloop status --run-dir <dir>
    #|  evalloop recover (--run-dir <dir> | --config <config.json> --wal <session.wal.jsonl>)
    #|  evalloop kb-query --run-dir <dir> --query <query.json> [--markdown]
    #|  evalloop report (--run-dir <dir> | --config <cfg> --wal <wal>) [--format md|html|svg] [--theme light|dark] [--out <file>]
    #|
    #|LIVE INTERLEAVED BENCHMARK RUNNER & PAIRED BINARY EVAL:
    #|  evalloop exec-aba --cmd-a <cmd> --cmd-b <cmd> [--blocks 6] [--order abba|aba] [--warmup 1] \
    #|                    [--source-files f1,f2] [--alpha 0.05] [--min-rel-gain 0.01] [--max-regression 0.02] \
    #|                    [--run-dir <dir>] [--case-id <id>]
    #|  evalloop paired-binary --base <base.jsonl> --cand <cand.jsonl> [--alpha 0.05] [--min-abs-gain 0.0] [--max-regression 0.02]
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
    #|      Start standard JSON-RPC 2.0 stdio MCP Server (15 tools + 4 resources).
    #|      With --run-dir, uses cross-process lock + strict R/W separation (read-only ops never clobber WAL).
    #|  evalloop stat (--json <payload> | --file <payload.json>)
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
/// Crash-safe atomic text write: flush unique `.tmp` with `sync=Data`, then
/// atomically rename into place.
async fn atomic_write_text(path : String, content : String) -> Unit {
  let tmp = "\{path}.tmp.\{@async.now()}"
  @fs.write_text(tmp, content, sync=Data)
  @fs.rename(tmp, path, replace=true)
}

///|
/// Acquire a cross-process atomic directory lock (`.evalloop.lock`) inside
/// `run_dir` with bounded backoff retries and stale-lock reclamation (30s TTL).
async fn acquire_run_dir_lock(run_dir : String) -> String {
  @fs.mkdir(run_dir, recursive=true, allow_existing=true)
  let lock_dir = "\{run_dir}/.evalloop.lock"
  let ts_file = "\{lock_dir}/ts"
  for attempt in 0..<200 {
    let acquired = try {
      @fs.mkdir(lock_dir, allow_existing=false)
      true
    } catch {
      _ => false
    }
    if acquired {
      try @fs.write_text(ts_file, @async.now().to_string()) catch {
        _ => ()
      } noraise {
        _ => ()
      }
      return lock_dir
    }
    // Reclaim stale lock left behind by a SIGKILL'd process (> 30s old).
    if attempt > 0 && attempt % 10 == 0 && @fs.exists(ts_file) {
      let stale = try {
        let raw_ts = @fs.read_text(ts_file).trim().to_owned()
        let lock_ts = @string.parse_int64(raw_ts)
        @async.now() - lock_ts > 30000L
      } catch {
        _ => false
      }
      if stale {
        @fs.remove(lock_dir, recursive=true, allow_missing=true)
      }
    }
    let delay = 15 + attempt % 5 * 7
    @async.sleep(delay)
  }
  fail("timed out acquiring cross-process lock \{lock_dir}")
}

///|
/// Execute `action` while holding the cross-process `.evalloop.lock`, always
/// releasing the lock on both normal exit and raised error.
async fn[T] with_run_dir_lock(run_dir : String, action : async () -> T) -> T {
  let lock_dir = acquire_run_dir_lock(run_dir)
  defer @fs.remove(lock_dir, recursive=true, allow_missing=true)
  action()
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
  guard j is Object(obj) else { fail("stat payload must be a JSON object") }
  let mode = match obj.get("mode") {
    Some(Json::String(m)) => m.trim().to_lower().to_owned()
    _ => "aba"
  }
  let direction : @stat.MetricDirection = match obj.get("direction") {
    Some(Json::String("HigherIsBetter")) => HigherIsBetter
    _ => LowerIsBetter
  }
  match mode {
    "interleaved" => {
      let blocks : Array[@stat.InterleavedBlock] = @json.from_json(
        obj.get("blocks").unwrap_or(Json::array([])),
      )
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
      let resamples = match obj.get("bootstrap_resamples") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 1000
      }
      let res = @stat.evaluate_interleaved_blocks(
        blocks,
        direction~,
        min_rel_gain=min_rel,
        max_regression_ratio=max_reg,
        alpha~,
        min_blocks~,
        bootstrap_resamples=resamples,
      )
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
    "paired_binary" => {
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
      } else {
        let bf : Array[Bool] = @json.from_json(
          obj.get("baseline_pass").unwrap_or(Json::array([])),
        )
        let cf : Array[Bool] = @json.from_json(
          obj.get("candidate_pass").unwrap_or(Json::array([])),
        )
        @stat.evaluate_paired_binary(
          bf,
          cf,
          alpha~,
          min_abs_gain=min_abs,
          max_regression=max_reg,
        )
      }
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
    "multi_case" => {
      let cases : Array[@stat.CaseMeasurement] = @json.from_json(
        obj.get("cases").unwrap_or(Json::array([])),
      )
      let cfg : @stat.AbaConfig = match obj.get("config") {
        Some(cj) => @json.from_json(cj)
        None => @stat.AbaConfig::default(direction~)
      }
      let res = @stat.evaluate_multi_case(cases, config=cfg)
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
    _ => {
      let a1 : Array[Double] = @json.from_json(
        obj.get("a1").unwrap_or(Json::array([])),
      )
      let b : Array[Double] = @json.from_json(
        obj.get("b").unwrap_or(Json::array([])),
      )
      let a2 : Array[Double] = @json.from_json(
        obj.get("a2").unwrap_or(Json::array([])),
      )
      let max_drift = match obj.get("max_drift_ratio") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let noise_mult = match obj.get("noise_multiplier") {
        Some(Json::Number(d, ..)) => d
        _ => 2.0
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
      let req_sig = match obj.get("require_significance") {
        Some(Json::True) => true
        _ => false
      }
      let resamples = match obj.get("bootstrap_resamples") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 1000
      }
      let warmup_opt : Int32? = match obj.get("warmup_drop") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let min_samp_opt : Int32? = match obj.get("min_samples_per_window") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let cfg : @stat.AbaConfig = {
        ..@stat.AbaConfig::default(
          direction~,
          max_drift_ratio=max_drift,
          noise_multiplier=noise_mult,
          min_abs_gain=min_abs,
          min_rel_gain=min_rel,
          max_regression_ratio=max_reg,
          alpha~,
          require_significance=req_sig,
          bootstrap_resamples=resamples,
        ),
        warmup_drop: warmup_opt,
        min_samples_per_window: min_samp_opt,
      }
      let res = @stat.evaluate_aba(a1, b, a2, config=cfg)
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
  }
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
/// Synchronize an `EvalLoopMcpServer`'s in-memory engine and KB from `run_dir`
/// whenever the on-disk WAL or KB changed (e.g., due to a concurrent CLI write).
async fn sync_server_from_disk(
  dir : String,
  server : @mcp.EvalLoopMcpServer,
  last_wal_text : Ref[String],
  last_kb_text : Ref[String],
  recover~ : Bool = false,
) -> @engine.RecoveryOutcome {
  let mut outcome = @engine.RecoveryOutcome::Clean
  let cfg_path = "\{dir}/config.json"
  let wal_path = "\{dir}/session.wal.jsonl"
  if @fs.exists(cfg_path) && @fs.exists(wal_path) {
    let wal_raw = @fs.read_text(wal_path)
    if wal_raw != last_wal_text.val || server.active_engine() is None {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(cfg_path)),
      )
      let (eng, out) = if recover {
        @engine.ExperimentEngine::recover_from_wal(cfg, wal_raw)
      } else {
        (
          @engine.ExperimentEngine::load_from_wal(cfg, wal_raw),
          @engine.RecoveryOutcome::Clean,
        )
      }
      server.register_engine(eng)
      last_wal_text.val = eng.export_wal_jsonl()
      outcome = out
    }
  }
  let kb_path = "\{dir}/kb.jsonl"
  if @fs.exists(kb_path) {
    let kb_raw = @fs.read_text(kb_path)
    if kb_raw != last_kb_text.val {
      let knowledge = @kb.KnowledgeBase::from_jsonl(kb_raw)
      server.replace_kb(knowledge)
      last_kb_text.val = kb_raw
    }
  }
  outcome
}

///|
/// Check whether a JSON-RPC MCP response indicates a tool or protocol error.
fn is_mcp_error_response(resp : String) -> Bool {
  resp.contains("\"isError\":true") || resp.contains("\"error\":")
}

///|
/// Check whether an MCP request initializes or replaces the session from scratch.
fn is_session_reset_request(line : String) -> Bool {
  line.contains("\"evalloop_init_session\"") ||
  line.contains("\"evalloop_recover_wal\"")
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
  let last_wal_text : Ref[String] = { val: "", }
  let last_kb_text : Ref[String] = { val: knowledge.to_jsonl(), }
  // Auto-resume existing session from --run-dir under cross-process lock;
  // only write back to disk if crash recovery actually modified the WAL.
  if run_dir is Some(dir) {
    with_run_dir_lock(dir, () => {
      if @fs.exists("\{dir}/config.json") {
        let out = sync_server_from_disk(
          dir,
          server,
          last_wal_text,
          last_kb_text,
          recover=true,
        )
        if !(out is Clean) && server.active_engine() is Some(eng) {
          persist_run_dir(dir, eng, Some(server.kb))
          last_wal_text.val = eng.export_wal_jsonl()
          last_kb_text.val = server.kb.to_jsonl()
        }
      }
    })
  }
  while @stdio.stdin.text.read_line() is Some(line) {
    let access = @mcp.classify_mcp_request(line)
    let resp_opt : String? = match run_dir {
      Some(dir) =>
        match access {
          // P0-2 Strict R/W separation: stateless ops NEVER read or write disk!
          StatelessRead => server.handle_line(line)
          // P0-2 Session reads reload fresh disk state if updated, NEVER write!
          SessionRead => {
            let _ = sync_server_from_disk(
              dir,
              server,
              last_wal_text,
              last_kb_text,
              recover=false,
            )
            server.handle_line(line)
          }
          // P0-2 Mutations hold cross-process lock, reload fresh state first,
          // execute mutation, and persist atomically ONLY if succeeded!
          SessionMutate =>
            with_run_dir_lock(dir, () => {
              if !is_session_reset_request(line) {
                let _ = sync_server_from_disk(
                  dir,
                  server,
                  last_wal_text,
                  last_kb_text,
                  recover=false,
                )
              }
              let r = server.handle_line(line)
              if r is Some(resp) && !is_mcp_error_response(resp) {
                if server.active_engine() is Some(eng) {
                  persist_run_dir(dir, eng, Some(server.kb))
                  last_wal_text.val = eng.export_wal_jsonl()
                  last_kb_text.val = server.kb.to_jsonl()
                } else {
                  atomic_write_text("\{dir}/kb.jsonl", server.kb.to_jsonl())
                  last_kb_text.val = server.kb.to_jsonl()
                }
              }
              r
            })
        }
      None => {
        let r = server.handle_line(line)
        if access is SessionMutate &&
          r is Some(resp) &&
          !is_mcp_error_response(resp) {
          if wal_path is Some(wp) && server.active_engine() is Some(eng) {
            atomic_write_text(wp, eng.export_wal_jsonl())
          }
          if kb_path is Some(kp) {
            atomic_write_text(kp, server.kb.to_jsonl())
          }
        }
        r
      }
    }
    if resp_opt is Some(resp) {
      @stdio.stdout.text.write("\{resp}\n")
    }
  }
}

///|
async fn run_init_cmd(run_dir : String, config_path : String) -> Unit {
  let cfg_raw = @fs.read_text(config_path)
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let st = with_run_dir_lock(run_dir, () => {
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
    persist_run_dir(run_dir, eng, Some(@kb.KnowledgeBase::new()))
    eng.status()
  })
  @stdio.stdout.text.write("\{@json.to_json(st).stringify(indent=2)}\n")
}

///|
async fn run_calibrate_cmd(
  run_dir : String,
  snapshot_id : String,
  samples_path : String,
  bottlenecks : Array[String],
) -> Unit {
  let raw = @fs.read_text(samples_path)
  let samples : Map[String, Array[Double]] = @json.from_json(@json.parse(raw))
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let weighted = eng.calibrate_baseline(
      snapshot_id,
      samples,
      bottlenecks,
      timestamp_ms=next_logical_ts(eng),
    )
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "weighted_baseline": Json::number(weighted),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_propose_cmd(run_dir : String, hyp_path : String) -> Unit {
  let hyp : @gate.Hypothesis = @json.from_json(
    @json.parse(@fs.read_text(hyp_path)),
  )
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let dec = eng.propose(hyp, timestamp_ms=next_logical_ts(eng))
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "decision": @json.to_json(dec),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_start_eval_cmd(run_dir : String, job_id : String?) -> Unit {
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let jid = match job_id {
      Some(id) => eng.start_eval(job_id=id, timestamp_ms=next_logical_ts(eng))
      None => eng.start_eval(timestamp_ms=next_logical_ts(eng))
    }
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "job_id": Json::string(jid),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_record_failure_cmd(
  run_dir : String,
  stage : String,
  message : String,
) -> Unit {
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let phase = eng.record_eval_failure(
      stage,
      message,
      timestamp_ms=next_logical_ts(eng),
    )
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "phase": @json.to_json(phase),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_evaluate_cmd(
  run_dir : String,
  meas_path : String,
  job_id : String?,
  domain : String,
  tags : Array[String],
  new_bottlenecks : Array[String],
) -> Unit {
  let measurements : Array[@stat.CaseMeasurement] = @json.from_json(
    @json.parse(@fs.read_text(meas_path)),
  )
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let res = match job_id {
      Some(jid) =>
        eng.evaluate_aba(
          measurements,
          job_id=jid,
          new_bottlenecks~,
          timestamp_ms=next_logical_ts(eng),
        )
      None =>
        eng.evaluate_aba(
          measurements,
          new_bottlenecks~,
          timestamp_ms=next_logical_ts(eng),
        )
    }
    let harvested = knowledge.harvest_from_engine(eng, domain~, tags~)
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "evaluation": @json.to_json(res),
      "harvested_kb_entries": Json::number(harvested.length().to_double()),
      "status": @json.to_json(eng.status()),
    })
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
    Some(dir) =>
      with_run_dir_lock(dir, () => {
        let (e, o, k) = load_run_dir(dir, recover=true)
        if !(o is Clean) {
          persist_run_dir(dir, e, Some(k))
        }
        (e, o)
      })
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
/// Execute a shell command once via `/bin/sh -c` and return wall-clock
/// duration in milliseconds using MoonBit's monotonic clock.
async fn time_shell_command(cmd : String) -> Double {
  let start = @bench.monotonic_clock_start()
  let res = @process.run(
    "/bin/sh",
    ["-c", cmd],
    stdout=@process.ProcessOutput::Discard,
    stderr=@process.ProcessOutput::Discard,
  )
  let elapsed_us = @bench.monotonic_clock_end(start)
  if res.exit_code != 0 {
    fail("command exited with code \{res.exit_code}: \{cmd}")
  }
  elapsed_us / 1000.0
}

///|
/// Execute real baseline and candidate commands in counterbalanced `ABBA`
/// blocks or sequential `A-B-A` windows, compute real SHA-256 fingerprints of
/// `--source-files`, run non-parametric verification, and optionally record
/// into `--run-dir`.
async fn run_exec_aba_cmd(args : Array[String]) -> Unit {
  let cmd_a = find_flag_value(args, "--cmd-a").unwrap_or("")
  let cmd_b = find_flag_value(args, "--cmd-b").unwrap_or("")
  if cmd_a.is_empty() || cmd_b.is_empty() {
    fail("evalloop exec-aba requires --cmd-a <cmd> --cmd-b <cmd>")
  }
  let blocks_n = match find_flag_value(args, "--blocks") {
    Some(s) => @string.parse_int(s)
    None => 6
  }
  let warmup_n = match find_flag_value(args, "--warmup") {
    Some(s) => @string.parse_int(s)
    None => 1
  }
  let order = find_flag_value(args, "--order")
    .unwrap_or("abba")
    .trim()
    .to_lower()
    .to_owned()
  let alpha = match find_flag_value(args, "--alpha") {
    Some(s) => @string.parse_double(s)
    None => 0.05
  }
  let min_rel = match find_flag_value(args, "--min-rel-gain") {
    Some(s) => @string.parse_double(s)
    None => 0.01
  }
  let max_reg = match find_flag_value(args, "--max-regression") {
    Some(s) => @string.parse_double(s)
    None => 0.02
  }
  let source_files = split_csv_arg(find_flag_value(args, "--source-files"))
  let source_fingerprint : String? = if source_files.is_empty() {
    None
  } else {
    let contents = StringBuilder()
    for path in source_files {
      contents.write_string("FILE:\{path}\n")
      contents.write_string(@fs.read_text(path))
      contents.write_char('\n')
    }
    Some(@gate.compute_source_fingerprint(contents.to_string(), source_files))
  }
  // Unrecorded warmups for both commands
  for _ in 0..<warmup_n {
    let _ = time_shell_command(cmd_a)
    let _ = time_shell_command(cmd_b)
  }
  let a1 : Array[Double] = []
  let b_samples : Array[Double] = []
  let a2 : Array[Double] = []
  let blocks : Array[@stat.InterleavedBlock] = []
  if order == "aba" {
    for _ in 0..<blocks_n {
      a1.push(time_shell_command(cmd_a))
    }
    for _ in 0..<blocks_n {
      b_samples.push(time_shell_command(cmd_b))
    }
    for _ in 0..<blocks_n {
      a2.push(time_shell_command(cmd_a))
    }
  } else {
    // Counterbalanced ABBA order: AB, BA, BA, AB, ...
    let half = (blocks_n + 1) / 2
    for i in 0..<blocks_n {
      let is_ba = i % 4 == 1 || i % 4 == 2
      let (ta, tb, ord) = if is_ba {
        let tb0 = time_shell_command(cmd_b)
        let ta0 = time_shell_command(cmd_a)
        (ta0, tb0, "BA")
      } else {
        let ta0 = time_shell_command(cmd_a)
        let tb0 = time_shell_command(cmd_b)
        (ta0, tb0, "AB")
      }
      blocks.push({
        block_id: i + 1,
        order: ord,
        baseline_value: ta,
        candidate_value: tb,
      })
      if i < half {
        a1.push(ta)
      } else {
        a2.push(ta)
      }
      b_samples.push(tb)
    }
  }
  let obj : Map[String, Json] = {
    "order": Json::string(order),
    "unit": Json::string("ms"),
    "warmup_runs": Json::number(warmup_n.to_double()),
    "a1_ms": @json.to_json(a1),
    "b_ms": @json.to_json(b_samples),
    "a2_ms": @json.to_json(a2),
  }
  if source_fingerprint is Some(fp) {
    obj["source_fingerprint"] = Json::string(fp)
    obj["source_files"] = @json.to_json(source_files)
  }
  if order == "aba" {
    let aba_res = @stat.evaluate_aba(
      a1,
      b_samples,
      a2,
      config=@stat.AbaConfig::default(
        alpha~,
        min_rel_gain=min_rel,
        max_regression_ratio=max_reg,
        require_significance=true,
      ),
    )
    obj["aba_result"] = @json.to_json(aba_res)
  } else {
    let inter_res = @stat.evaluate_interleaved_blocks(
      blocks,
      min_rel_gain=min_rel,
      max_regression_ratio=max_reg,
      alpha~,
    )
    obj["blocks"] = @json.to_json(blocks)
    obj["interleaved_result"] = @json.to_json(inter_res)
  }
  // Optional: record single-case run directly into --run-dir ledger
  if find_flag_value(args, "--run-dir") is Some(run_dir) {
    let recorded = with_run_dir_lock(run_dir, () => {
      let (eng, _, knowledge) = load_run_dir(run_dir)
      let cid = find_flag_value(args, "--case-id").unwrap_or(
        eng.config.cases[0].case_id,
      )
      if eng.config.cases.length() == 1 && !a1.is_empty() && !a2.is_empty() {
        let spec = eng.config.cases[0]
        let meas : Array[@stat.CaseMeasurement] = [
          {
            case_id: cid,
            weight: spec.weight,
            role: spec.role,
            accuracy_passed: true,
            max_regression_ratio: spec.max_regression_ratio,
            a1,
            b: b_samples,
            a2,
          },
        ]
        let ev = eng.evaluate_aba(meas, timestamp_ms=next_logical_ts(eng))
        let _ = knowledge.harvest_from_engine(
          eng,
          domain=find_flag_value(args, "--domain").unwrap_or("exec-aba"),
        )
        persist_run_dir(run_dir, eng, Some(knowledge))
        Json::object({
          "recorded": Json::boolean(true),
          "evaluation": @json.to_json(ev),
          "status": @json.to_json(eng.status()),
        })
      } else {
        Json::object({
          "recorded": Json::boolean(false),
          "note": Json::string(
            "run-dir recording requires a single-case config and non-empty A1/A2 windows",
          ),
        })
      }
    })
    obj["run_dir_sync"] = recorded
  }
  @stdio.stdout.text.write("\{Json::object(obj).stringify(indent=2)}\n")
}

///|
async fn run_paired_binary_cmd(args : Array[String]) -> Unit {
  let base_path = find_flag_value(args, "--base").unwrap_or("")
  let cand_path = find_flag_value(args, "--cand").unwrap_or("")
  if base_path.is_empty() || cand_path.is_empty() {
    fail(
      "evalloop paired-binary requires --base <base.jsonl> --cand <cand.jsonl>",
    )
  }
  let alpha = match find_flag_value(args, "--alpha") {
    Some(s) => @string.parse_double(s)
    None => 0.05
  }
  let min_abs = match find_flag_value(args, "--min-abs-gain") {
    Some(s) => @string.parse_double(s)
    None => 0.0
  }
  let max_reg = match find_flag_value(args, "--max-regression") {
    Some(s) => @string.parse_double(s)
    None => 0.02
  }
  let res = @ingest.ingest_llm_paired_jsonl(
    @fs.read_text(base_path),
    @fs.read_text(cand_path),
    alpha~,
    min_abs_gain=min_abs,
    max_regression=max_reg,
  )
  @stdio.stdout.text.write("\{@json.to_json(res).stringify(indent=2)}\n")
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
        None =>
          match find_flag_value(args, "--file") {
            Some(path) => run_stat_cmd(@fs.read_text(path))
            None =>
              fail(
                "evalloop stat requires --json <payload> or --file <payload.json>",
              )
          }
      }
    "exec-aba" => run_exec_aba_cmd(args)
    "paired-binary" => run_paired_binary_cmd(args)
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
        find_flag_value(args, "--job-id"),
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
