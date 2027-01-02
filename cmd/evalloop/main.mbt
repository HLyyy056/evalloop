///|
const CLI_VERSION : String = "0.9.1"

///|
const DEFAULT_LEASE_TTL_MS : Int64 = 300000L

///|
/// Live inflight task lease stored at `<run-dir>/.evalloop.lease.json` so a
/// second MCP/CLI process attaching to the same `--run-dir` observes an active
/// `Evaluating` job instead of misclassifying it as crashed (P0-2), and so at
/// most one `exec-aba` runner executes commands for a given `job_id` (P0-1/P0-2).
#derive(ToJson, FromJson)
priv struct TaskLease {
  owner_id : String
  job_id : String
  heartbeat_ms : Int64
  lease_ttl_ms : Int64
  runner_owner : String?
}

///|
priv struct ExecReservation {
  run_dir : String
  job_id : String
  hypothesis_id : String
  attempt : Int32
  case_id : String
  runner_owner : String
  lease_ttl_ms : Int64
}

///|
let local_nonce_seq : Ref[Int64] = { val: 0L, }

///|
fn next_local_nonce() -> Int64 {
  local_nonce_seq.val += 1L
  local_nonce_seq.val
}

///|
fn usage_text() -> String {
  (
    #|EvalLoop v0.9.1 — Pure MoonBit 1.0 Scientific Experimentation & MCP Engine
    #|
    #|USAGE (Universal --run-dir Lifecycle, Cross-Process Locked + Task Leases):
    #|  evalloop preset <perf-bench|llm-eval|multi-objective|rag-eval|npu-kernel> [--session-id <id>] [--title <t>] [--goal <num>]
    #|  evalloop init --run-dir <dir> (--config <config.json> | --preset <name>) [--session-id <id>] [--title <t>] [--goal <num>]
    #|  evalloop calibrate --run-dir <dir> --snapshot <id> --samples <samples.json> [--bottlenecks a,b] [--env-file <env.json>]
    #|  evalloop propose --run-dir <dir> --hypothesis <hypothesis.json>
    #|  evalloop start-eval --run-dir <dir> [--job-id <id>] [--lease-ttl-ms N]
    #|  evalloop heartbeat --run-dir <dir> --job-id <id> [--lease-ttl-ms N]
    #|  evalloop record-failure --run-dir <dir> --job-id <id> --stage <compile|runtime|accuracy> --message <msg>
    #|  evalloop evaluate --run-dir <dir> --measurements <meas.json> [--job-id <id>] [--allow-unverified] \
    #|                    [--env-file <env.json>] [--mechanisms <mech.json>] \
    #|                    [--domain <d>] [--tags a,b] [--new-bottlenecks a,b]
    #|  evalloop eval-paired-binary --run-dir <dir> --base <base.jsonl> --cand <cand.jsonl> [--job-id <id>] \
    #|                              [--min-coverage 1.0] [--env-file <env.json>] [--mechanisms <mech.json>] \
    #|                              [--domain <d>] [--tags a,b]
    #|  evalloop eval-multi-objective --run-dir <dir> --measurements <meas.json> [--paired-binary <pb.json>] --accuracy-status <Passed|Failed|Unverified> \
    #|                                [--job-id <id>] [--allow-unverified] [--env-file <env.json>] \
    #|                                [--mechanisms <mech.json>] [--domain <d>] [--tags a,b]
    #|  evalloop sequential (--blocks <blocks.json> | --items <items.json>) [--mode paired_abba|paired_binary] \
    #|                      [--direction LowerIsBetter|HigherIsBetter] [--null-model zero_median_sign|symmetric_difference] \
    #|                      [--alpha 0.05] [--futility-beta 0.05] \
    #|                      [--min-abs-gain 0.0] [--min-rel-gain 0.0] [--min-blocks 4] [--min-items 20]
    #|                      (Note: requires conditional zero-median increments / independent sampling units; confirm early stops when r1 warning fires)
    #|  evalloop holdout --run-dir <dir> --job-id <id> --measurements <holdout_meas.json> [--multi-objective] [--env-file <env.json>] \
    #|                   [--manifest-sha256 <hex>] [--allow-unverified] [--private-out <private_audit.json>] [--domain <d>] [--tags a,b]
    #|  evalloop status --run-dir <dir>
    #|  evalloop plan [--run-dir <dir>] [--protocol abba|aba] [--blocks N | --samples N] [--min-blocks N] \
    #|                [--warmup 1] [--warmup-drop 0] [--primary-cases 1] [--alpha 0.05] \
    #|                [--require-significance true|false] [--check-stdout-match] [--verify-cmd <cmd>]
    #|  evalloop recover (--run-dir <dir> [--force-recover] | --config <config.json> --wal <session.wal.jsonl>)
    #|  evalloop verify-provenance (--run-dir <dir> | --config <config.json> --wal <session.wal.jsonl>) \
    #|                             [--dataset-sha256 <hex>] [--evaluator-sha256 <hex>] \
    #|                             [--artifacts-json <map.json>] [--require-active]
    #|  evalloop kb-query --run-dir <dir> --query <query.json> [--markdown]
    #|  evalloop report (--run-dir <dir> | --config <cfg> --wal <wal>) [--format md|html|svg] [--theme light|dark] [--out <file>]
    #|
    #|LIVE INTERLEAVED BENCHMARK RUNNER & PAIRED BINARY EVAL:
    #|  evalloop exec-aba --cmd-a <cmd> --cmd-b <cmd> [--blocks 6] [--order abba|aba] [--warmup 1] \
    #|                    [--verify-cmd <cmd>] [--check-stdout-match] [--stdout-ignore-whitespace] [--allow-unverified] \
    #|                    [--source-files f1,f2] [--env-file <env.json>] [--mechanisms <mech.json>] \
    #|                    [--alpha 0.05] [--min-abs-gain 0.0] [--min-rel-gain 0.01] \
    #|                    [--max-regression 0.02] [--min-blocks 4] [--run-dir <dir>] [--case-id <id>] [--job-id <id>] \
    #|                    [--domain <d>] [--tags a,b] [--new-bottlenecks a,b]
    #|  evalloop paired-binary --base <base.jsonl> --cand <cand.jsonl> [--alpha 0.05] \
    #|                         [--min-abs-gain 0.0] [--max-regression 0.02] [--min-coverage 1.0]
    #|
    #|BENCHMARK INGESTION (Zero-Dep Multi-Format Adapters):
    #|  evalloop ingest --format <csv|hyperfine|llm_jsonl|json|jsonl|ascend_msprof|nvidia_ncu> \
    #|                  --input <file> [--metric-col <col>] [--filter <col=val>] [--path <json.path>] \
    #|                  [--command-index N] [--command-filter <str>] [--llm-metric score|pass|latency_ms] \
    #|                  [--min-pass-rate F] [--target <name>] [--bottleneck-cols a,b] \
    #|                  [--scale F] [--unit U] [--warmup-drop N]
    #|
    #|MCP SERVER & STANDALONE TOOLS:
    #|  evalloop mcp [--run-dir <dir>] [--force-recover] [--lease-ttl-ms N] [--wal <path>] [--kb <path>]
    #|      Start standard JSON-RPC 2.0 stdio MCP Server (24 tools + 4 resources).
    #|      With --run-dir, uses cross-process lock, live task leases, and strict R/W separation.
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
  let tmp = "\{path}.tmp.\{@async.now()}.\{next_local_nonce()}"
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
fn lease_path(run_dir : String) -> String {
  "\{run_dir}/.evalloop.lease.json"
}

///|
async fn write_task_lease(
  run_dir : String,
  owner_id : String,
  job_id : String,
  lease_ttl_ms : Int64,
  runner_owner~ : String? = None,
) -> Unit {
  let lease : TaskLease = {
    owner_id,
    job_id,
    heartbeat_ms: @async.now(),
    lease_ttl_ms,
    runner_owner,
  }
  atomic_write_text(
    lease_path(run_dir),
    @json.to_json(lease).stringify(indent=2) + "\n",
  )
}

///|
async fn clear_task_lease(run_dir : String) -> Unit {
  @fs.remove(lease_path(run_dir), allow_missing=true)
}

///|
/// Read raw `.evalloop.lease.json` if present and syntactically valid.
async fn read_lease_raw(run_dir : String) -> TaskLease? {
  let p = lease_path(run_dir)
  if !@fs.exists(p) {
    return None
  }
  try {
    let raw = @fs.read_text(p)
    let lease : TaskLease = @json.from_json(@json.parse(raw))
    Some(lease)
  } catch {
    _ => None
  }
}

///|
/// Return the active `TaskLease` if `.evalloop.lease.json` exists, matches
/// `job_id`, and has not expired.
async fn read_active_lease(run_dir : String, job_id : String) -> TaskLease? {
  match read_lease_raw(run_dir) {
    Some(lease) =>
      if lease.job_id == job_id &&
        lease.lease_ttl_ms > 0L &&
        @async.now() - lease.heartbeat_ms < lease.lease_ttl_ms {
        Some(lease)
      } else {
        None
      }
    None => None
  }
}

///|
/// Synchronize `.evalloop.lease.json` after a state-mutating operation.
async fn sync_lease_after_mutation(
  run_dir : String,
  owner_id : String,
  eng : @engine.ExperimentEngine,
  lease_ttl_ms : Int64,
) -> Unit {
  match eng.phase {
    Evaluating(job_id~, ..) =>
      write_task_lease(run_dir, owner_id, job_id, lease_ttl_ms)
    _ => clear_task_lease(run_dir)
  }
}

///|
/// Load `run_dir`, honoring active inflight task leases (P0-2) when
/// `recover=true` and `force_recover=false`.
async fn load_run_dir_safe(
  run_dir : String,
  recover~ : Bool = false,
  force_recover~ : Bool = false,
) -> (
  @engine.ExperimentEngine,
  @engine.RecoveryOutcome,
  @kb.KnowledgeBase,
  TaskLease?,
) {
  let cfg_raw = @fs.read_text("\{run_dir}/config.json")
  let cfg : @engine.ExperimentConfig = @json.from_json(@json.parse(cfg_raw))
  let wal_path = "\{run_dir}/session.wal.jsonl"
  let (eng, outcome, active_lease) = if @fs.exists(wal_path) {
    let wal_raw = @fs.read_text(wal_path)
    if !recover {
      (
        @engine.ExperimentEngine::load_from_wal(cfg, wal_raw),
        @engine.RecoveryOutcome::Clean,
        None,
      )
    } else {
      let loaded_res : Result[@engine.ExperimentEngine, Error] = try
        Ok(@engine.ExperimentEngine::load_from_wal(cfg, wal_raw))
      catch {
        err => Err(err)
      } noraise {
        v => v
      }
      match loaded_res {
        Ok(loaded) =>
          match loaded.phase {
            Evaluating(job_id=active_job, ..) if !force_recover =>
              match read_active_lease(run_dir, active_job) {
                // Active lease owned by a live worker -> observer mode ONLY!
                Some(lease) =>
                  (loaded, @engine.RecoveryOutcome::Clean, Some(lease))
                None => {
                  clear_task_lease(run_dir)
                  let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
                    cfg, wal_raw,
                  )
                  (rec_eng, rec_out, None)
                }
              }
            Evaluating(..) => {
              clear_task_lease(run_dir)
              let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
                cfg, wal_raw,
              )
              (rec_eng, rec_out, None)
            }
            _ =>
              if loaded.pending_completed_eval is Some(_) ||
                loaded.pending_completed_abba is Some(_) {
                clear_task_lease(run_dir)
                let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
                  cfg, wal_raw,
                )
                (rec_eng, rec_out, None)
              } else {
                (loaded, @engine.RecoveryOutcome::Clean, None)
              }
          }
        Err(_) => {
          // Torn tail JSON or corrupt WAL -> delegate to recover_from_wal
          // (which truncates torn tail safely and rejects tampered chains).
          let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
            cfg, wal_raw,
          )
          (rec_eng, rec_out, None)
        }
      }
    }
  } else {
    (@engine.ExperimentEngine::new(cfg), @engine.RecoveryOutcome::Clean, None)
  }
  let kb_path = "\{run_dir}/kb.jsonl"
  let knowledge = if @fs.exists(kb_path) {
    @kb.KnowledgeBase::from_jsonl(@fs.read_text(kb_path))
  } else {
    @kb.KnowledgeBase::new()
  }
  (eng, outcome, knowledge, active_lease)
}

///|
async fn load_run_dir(
  run_dir : String,
  recover~ : Bool = false,
) -> (@engine.ExperimentEngine, @engine.RecoveryOutcome, @kb.KnowledgeBase) {
  let (eng, outcome, knowledge, _) = load_run_dir_safe(run_dir, recover~)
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
    expected_mechanism: None,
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
      accuracy_status: Some(Passed),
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
      accuracy_status: Some(Passed),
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
    job_id="job-compile-err",
    timestamp_ms=3200L,
  )
  let r1 = eng.evaluate_aba(
    demo_meas(120.0, 102.0, 40.0, 40.0),
    job_id="job-01",
    timestamp_ms=4000L,
  )
  @stdio.stdout.text.write(
    "2. h-01-bloom (after compile fix retry): \{Repr(r1.final_decision)} -> best = \{@report.fmt_fixed(eng.status().best_metric.unwrap(), 2)} ms\n",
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
    "3. h-02-noisy: \{Repr(r2.final_decision)} (noise floor blocked false positive)\n",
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
    "5. h-04-guard-reg: \{Repr(r4.final_decision)} -> track 'join_algo' LOCKED\n",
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
    "6. h-05-lru-cache: \{Repr(r5.final_decision)} -> best = \{@report.fmt_fixed(eng.status().best_metric.unwrap(), 2)} ms, status = \{eng.status().phase.semantic_label()}\n",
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
    "sequential_paired" => {
      let blocks : Array[@stat.InterleavedBlock] = @json.from_json(
        obj.get("blocks").unwrap_or(Json::array([])),
      )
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
      let min_rel = match obj.get("min_rel_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.0
      }
      let null_model : @stat.SequentialNullModel = match obj.get("null_model") {
        None | Some(Json::Null) => ZeroMedianSign
        Some(Json::String(s)) =>
          match s.trim().to_lower() {
            "zero_median_sign" => ZeroMedianSign
            "symmetric_difference" => SymmetricDifference
            other =>
              fail(
                "invalid null_model '\{other}'; expected 'zero_median_sign' or 'symmetric_difference'",
              )
          }
        Some(_) =>
          fail(
            "null_model must be a string ('zero_median_sign' or 'symmetric_difference')",
          )
      }
      let min_blocks = match obj.get("min_blocks") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 4
      }
      let res = @stat.evaluate_sequential_paired(
        blocks,
        direction~,
        null_model~,
        alpha~,
        futility_beta=fut_beta,
        min_abs_gain=min_abs,
        min_rel_gain=min_rel,
        min_blocks~,
      )
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
    "sequential_binary" => {
      let items : Array[@stat.PairedBinaryItem] = @json.from_json(
        obj.get("items").unwrap_or(Json::array([])),
      )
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
      let min_items = match obj.get("min_items") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 20
      }
      let res = @stat.evaluate_sequential_paired_binary(
        items,
        alpha~,
        futility_beta=fut_beta,
        min_abs_gain=min_abs,
        min_items~,
      )
      @stdio.stdout.text.write("\{@json.to_json(res).stringify()}\n")
    }
    "multi_objective" => {
      let specs : Array[@stat.MetricSpec] = @json.from_json(
        obj.get("specs").unwrap_or(Json::array([])),
      )
      let meas : Array[@stat.MetricMeasurement] = @json.from_json(
        obj.get("measurements").unwrap_or(Json::array([])),
      )
      let pb_meas : Array[@stat.PairedBinaryMetricMeasurement] = match
        obj.get("paired_binary_measurements") {
        Some(pbj) => @json.from_json(pbj)
        None => []
      }
      let cfg : @stat.AbaConfig = match obj.get("config") {
        Some(cj) => @json.from_json(cj)
        None => @stat.AbaConfig::default(direction~)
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
        meas,
        paired_binary_measurements=pb_meas,
        base_config=cfg,
        accuracy_status=acc,
        allow_unverified=allow_unv,
        objective_non_inferiority_margin=non_inf,
      )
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
/// Honors active `.evalloop.lease.json` leases during startup recovery so a
/// newly attaching MCP server observes live inflight jobs instead of halting them.
async fn sync_server_from_disk(
  dir : String,
  server : @mcp.EvalLoopMcpServer,
  last_wal_text : Ref[String],
  last_kb_text : Ref[String],
  recover~ : Bool = false,
  force_recover~ : Bool = false,
) -> @engine.RecoveryOutcome {
  let mut outcome = @engine.RecoveryOutcome::Clean
  let cfg_path = "\{dir}/config.json"
  let wal_path = "\{dir}/session.wal.jsonl"
  if @fs.exists(cfg_path) && @fs.exists(wal_path) {
    let wal_raw = @fs.read_text(wal_path)
    if wal_raw != last_wal_text.val || server.active_engine() is None {
      let (eng, out, knowledge, _) = load_run_dir_safe(
        dir,
        recover~,
        force_recover~,
      )
      server.register_engine(eng)
      server.replace_kb(knowledge)
      last_wal_text.val = eng.export_wal_jsonl()
      last_kb_text.val = knowledge.to_jsonl()
      outcome = out
      return outcome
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
/// Extract optional `lease_ttl_ms` argument from a JSON-RPC `evalloop_heartbeat`
/// request line.
fn extract_heartbeat_ttl(line : String) -> Int64? {
  try {
    let parsed = @json.parse(line)
    match parsed {
      Json::Object(root) =>
        match root.get("params") {
          Some(Json::Object(p)) =>
            match p.get("arguments") {
              Some(Json::Object(args)) =>
                match args.get("lease_ttl_ms") {
                  Some(Json::Number(n, ..)) => Some(n.to_int64())
                  _ => None
                }
              _ => None
            }
          _ => None
        }
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
async fn run_mcp_stdio(
  run_dir : String?,
  wal_path : String?,
  kb_path : String?,
  force_recover~ : Bool = false,
  lease_ttl_ms~ : Int64 = DEFAULT_LEASE_TTL_MS,
) -> Unit {
  let owner_id = "mcp-\{@async.now()}"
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
  // live inflight jobs with valid leases are loaded in observer mode without
  // touching disk. Only write back if crash recovery actually modified WAL.
  if run_dir is Some(dir) {
    with_run_dir_lock(dir, () => {
      if @fs.exists("\{dir}/config.json") {
        let out = sync_server_from_disk(
          dir,
          server,
          last_wal_text,
          last_kb_text,
          recover=true,
          force_recover~,
        )
        if !(out is Clean) && server.active_engine() is Some(eng) {
          persist_run_dir(dir, eng, Some(server.kb))
          sync_lease_after_mutation(dir, owner_id, eng, lease_ttl_ms)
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
          // P1-3 Lease renewal: reloads fresh disk state, validates active
          // Evaluating job_id, and refreshes ONLY .evalloop.lease.json (zero WAL writes!).
          LeaseRenew =>
            with_run_dir_lock(dir, () => {
              let _ = sync_server_from_disk(
                dir,
                server,
                last_wal_text,
                last_kb_text,
                recover=false,
              )
              let r = server.handle_line(line)
              if r is Some(resp) && !is_mcp_error_response(resp) {
                if server.active_engine() is Some(eng) &&
                  eng.phase is Evaluating(job_id=active_job, ..) {
                  let prev = read_lease_raw(dir)
                  let effective_ttl = match extract_heartbeat_ttl(line) {
                    Some(t) if t > 0L => t
                    _ =>
                      match prev {
                        Some(l) if l.job_id == active_job && l.lease_ttl_ms > 0L =>
                          l.lease_ttl_ms
                        _ => lease_ttl_ms
                      }
                  }
                  let effective_owner = match prev {
                    Some(l) if l.job_id == active_job => l.owner_id
                    _ => owner_id
                  }
                  let effective_runner = match prev {
                    Some(l) if l.job_id == active_job => l.runner_owner
                    _ => None
                  }
                  write_task_lease(
                    dir,
                    effective_owner,
                    active_job,
                    effective_ttl,
                    runner_owner=effective_runner,
                  )
                }
              }
              r
            })
          // P0-2 Mutations hold cross-process lock, reload fresh state first,
          // execute mutation, update task lease, and persist atomically ONLY if succeeded!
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
                  sync_lease_after_mutation(dir, owner_id, eng, lease_ttl_ms)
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
fn build_preset_config(
  preset : String,
  session_id_opt : String?,
  title_opt : String?,
  goal_opt : Double?,
) -> @engine.ExperimentConfig {
  match preset.trim().to_lower() {
    "llm-eval" =>
      {
        session_id: session_id_opt.unwrap_or("llm-eval-session"),
        title: title_opt.unwrap_or("LLM / RAG Paired Pass-Rate Evaluation"),
        description: "HigherIsBetter exact McNemar + Newcombe-Wilson CI evaluation with frozen budget and WAL",
        direction: HigherIsBetter,
        goal_metric: goal_opt,
        max_evals: 20,
        max_fix_attempts: 1,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          min_abs_gain=0.01,
          min_rel_gain=0.01,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
        ),
        gate: {
          tracks: [
            { name: "prompt", max_proposals: 6, max_consecutive_failures: 2, },
            {
              name: "retrieval",
              max_proposals: 6,
              max_consecutive_failures: 2,
            },
          ],
          global_proposal_budget: 12,
          top_bottlenecks: ["accuracy"],
          allowed_files: ["prompts/system.md", "rag/config.json"],
          param_schemas: [
            { name: "variant", required: true, spec: FreeText(max_len=64), },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "eval_suite",
            weight: 1.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
        ],
        require_confirmation_run: None,
        scoring_mode: None,
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: Some(true),
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
      }
    "multi-objective" =>
      {
        session_id: session_id_opt.unwrap_or("multi-obj-session"),
        title: title_opt.unwrap_or(
          "Multi-Objective Constrained Pareto Optimization",
        ),
        description: "Optimize accuracy while enforcing latency and cost statistical hard constraints",
        direction: HigherIsBetter,
        goal_metric: goal_opt,
        max_evals: 20,
        max_fix_attempts: 1,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.01,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
        ),
        gate: {
          tracks: [
            { name: "model", max_proposals: 6, max_consecutive_failures: 2, },
            { name: "prompt", max_proposals: 6, max_consecutive_failures: 2, },
            { name: "routing", max_proposals: 6, max_consecutive_failures: 2, },
          ],
          global_proposal_budget: 18,
          top_bottlenecks: ["accuracy", "p95_latency_ms", "cost_usd"],
          allowed_files: ["config/agent.json", "prompts/system.md"],
          param_schemas: [
            { name: "variant", required: true, spec: FreeText(max_len=64), },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "accuracy",
            weight: 0.6,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "p95_latency_ms",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
          {
            case_id: "cost_usd",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
        ],
        require_confirmation_run: None,
        scoring_mode: Some(GeometricMean),
        min_guard_weight_fraction: None,
        holdout: None,
        enforce_environment_match: Some(true),
        metrics: Some([
          {
            metric_id: "accuracy",
            unit: "ratio",
            direction: HigherIsBetter,
            role: Objective,
            min_abs_gain: 0.01,
            min_rel_gain: 0.01,
            constraint_stat: None,
            modality: Some(ContinuousAba),
            sample_unit: Some("eval_run"),
          },
          {
            metric_id: "p95_latency_ms",
            unit: "ms",
            direction: LowerIsBetter,
            role: HardConstraint(limit=120.0),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Median),
            modality: Some(ContinuousAba),
            sample_unit: Some("request_batch"),
          },
          {
            metric_id: "cost_usd",
            unit: "usd",
            direction: LowerIsBetter,
            role: HardConstraint(limit=0.025),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Median),
            modality: Some(ContinuousAba),
            sample_unit: Some("eval_batch"),
          },
        ]),
        allow_pareto_tradeoff: Some(true),
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
      }
    "rag-eval" =>
      {
        session_id: session_id_opt.unwrap_or("rag-eval-session"),
        title: title_opt.unwrap_or(
          "Unified RAG Retrieval Quality, Latency & Resource Evaluation",
        ),
        description: "Maximize Hit@5 (Exact McNemar) under query latency guard, exact CSR index byte cap (Max), and cost budget (Sum in integer micro-USD)",
        direction: HigherIsBetter,
        goal_metric: goal_opt,
        max_evals: 24,
        max_fix_attempts: 1,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.01,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
        ),
        gate: {
          tracks: [
            { name: "lexical", max_proposals: 6, max_consecutive_failures: 2, },
            { name: "rerank", max_proposals: 6, max_consecutive_failures: 2, },
            { name: "compact", max_proposals: 6, max_consecutive_failures: 2, },
          ],
          global_proposal_budget: 18,
          top_bottlenecks: ["hit_at_5", "index_bytes"],
          allowed_files: ["retriever.py", "config/rag.json"],
          param_schemas: [
            { name: "variant", required: true, spec: FreeText(max_len=64), },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "hit_at_5",
            weight: 0.5,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "query_latency_ms",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.15,
          },
          {
            case_id: "index_bytes",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.0,
          },
          {
            case_id: "cost_micro_usd",
            weight: 0.1,
            role: Guard,
            max_regression_ratio: 0.0,
          },
        ],
        require_confirmation_run: None,
        scoring_mode: Some(GeometricMean),
        min_guard_weight_fraction: None,
        holdout: Some({
          enabled: true,
          suite_hash: None,
          manifest_sha256: None,
          min_cases: 1,
          max_case_regression_ratio: 0.02,
          max_aggregate_regression_ratio: 0.02,
          max_tail_regression_ratio: 0.20,
          scoring_mode: Some(GeometricMean),
          max_retests: 1,
        }),
        enforce_environment_match: Some(true),
        metrics: Some([
          {
            metric_id: "hit_at_5",
            unit: "ratio",
            direction: HigherIsBetter,
            role: Objective,
            min_abs_gain: 0.01,
            min_rel_gain: 0.0,
            constraint_stat: None,
            modality: Some(PairedBinary),
            sample_unit: Some("per_query"),
          },
          {
            metric_id: "query_latency_ms",
            unit: "ms",
            direction: LowerIsBetter,
            role: GuardConstraint(max_regression_ratio=0.15),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: None,
            modality: Some(ContinuousAba),
            sample_unit: Some("batch_pass"),
          },
          {
            metric_id: "index_bytes",
            unit: "bytes",
            direction: LowerIsBetter,
            role: HardConstraint(limit=4000000.0),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Max),
            modality: Some(DeterministicScalar),
            sample_unit: Some("doc_csr_snapshot"),
          },
          {
            metric_id: "cost_micro_usd",
            unit: "micro_usd",
            direction: LowerIsBetter,
            role: HardConstraint(limit=1000000.0),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Sum),
            modality: Some(DeterministicScalar),
            sample_unit: Some("eval_batch"),
          },
        ]),
        allow_pareto_tradeoff: Some(false),
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
      }
    "npu-kernel" =>
      {
        session_id: session_id_opt.unwrap_or("npu-kernel-session"),
        title: title_opt.unwrap_or(
          "NPU / GPU Kernel Geometric-Mean Optimization",
        ),
        description: "GeometricMean multi-shape tuning with strict guard share and environment binding",
        direction: LowerIsBetter,
        goal_metric: goal_opt,
        max_evals: 24,
        max_fix_attempts: 2,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.10,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
        ),
        gate: {
          tracks: [
            { name: "tiling", max_proposals: 6, max_consecutive_failures: 2, },
            {
              name: "pipelining",
              max_proposals: 6,
              max_consecutive_failures: 2,
            },
            {
              name: "memory_layout",
              max_proposals: 6,
              max_consecutive_failures: 2,
            },
          ],
          global_proposal_budget: 18,
          top_bottlenecks: ["kernel_us", "mte2_stall"],
          allowed_files: ["kernel/op.cpp", "kernel/tiling.h"],
          param_schemas: [
            { name: "variant", required: true, spec: FreeText(max_len=64), },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "shape_primary",
            weight: 1.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "shape_boundary",
            weight: 1.0,
            role: Boundary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "shape_guard",
            weight: 1.0,
            role: Guard,
            max_regression_ratio: 0.02,
          },
        ],
        require_confirmation_run: None,
        scoring_mode: Some(GeometricMean),
        min_guard_weight_fraction: Some(0.20),
        holdout: None,
        enforce_environment_match: Some(true),
        metrics: None,
        allow_pareto_tradeoff: None,
        comparison_mode: None,
        require_baseline_snapshot_id: None,
        provenance: None,
        require_artifact_digests: None,
      }
    _ =>
      {
        session_id: session_id_opt.unwrap_or("perf-bench-session"),
        title: title_opt.unwrap_or("Performance Benchmark Optimization"),
        description: "Single-case anti-noise latency optimization supporting ABBA and sequential early stopping",
        direction: LowerIsBetter,
        goal_metric: goal_opt,
        max_evals: 20,
        max_fix_attempts: 2,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.05,
          noise_multiplier=2.0,
          min_rel_gain=0.01,
          max_regression_ratio=0.02,
          alpha=0.05,
          require_significance=true,
          bootstrap_resamples=1000,
        ),
        gate: {
          tracks: [
            {
              name: "algorithm",
              max_proposals: 6,
              max_consecutive_failures: 2,
            },
            { name: "memory", max_proposals: 6, max_consecutive_failures: 2, },
          ],
          global_proposal_budget: 12,
          top_bottlenecks: ["latency_ms"],
          allowed_files: ["src/main.mbt", "src/lib.mbt"],
          param_schemas: [
            { name: "variant", required: true, spec: FreeText(max_len=64), },
          ],
          strict_params: true,
          permanent_blacklist: [],
        },
        cases: [
          {
            case_id: "main_bench",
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
  }
}

///|
async fn run_init_cmd(run_dir : String, cfg : @engine.ExperimentConfig) -> Unit {
  let st = with_run_dir_lock(run_dir, () => {
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1000L)
    clear_task_lease(run_dir)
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
  env_path : String?,
) -> Unit {
  let raw = @fs.read_text(samples_path)
  let samples : Map[String, Array[Double]] = @json.from_json(@json.parse(raw))
  let env_opt : @ledger.EnvironmentFingerprint? = match env_path {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let weighted = match env_opt {
      Some(env) =>
        eng.calibrate_baseline(
          snapshot_id,
          samples,
          bottlenecks,
          environment=env,
          timestamp_ms=next_logical_ts(eng),
        )
      None =>
        eng.calibrate_baseline(
          snapshot_id,
          samples,
          bottlenecks,
          timestamp_ms=next_logical_ts(eng),
        )
    }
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
async fn run_start_eval_cmd(
  run_dir : String,
  job_id : String?,
  lease_ttl_ms : Int64,
) -> Unit {
  let owner_id = "cli-\{@async.now()}"
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let jid = match job_id {
      Some(id) => eng.start_eval(job_id=id, timestamp_ms=next_logical_ts(eng))
      None => eng.start_eval(timestamp_ms=next_logical_ts(eng))
    }
    persist_run_dir(run_dir, eng, Some(knowledge))
    sync_lease_after_mutation(run_dir, owner_id, eng, lease_ttl_ms)
    Json::object({
      "job_id": Json::string(jid),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_heartbeat_cmd(
  run_dir : String,
  job_id : String,
  lease_ttl_ms : Int64?,
) -> Unit {
  if @gate.is_blank(job_id) {
    fail("evalloop heartbeat requires non-empty --job-id <id>")
  }
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, _) = load_run_dir(run_dir)
    match eng.phase {
      Evaluating(job_id=active_job, hypothesis_id~, track~) => {
        if active_job != job_id {
          fail(
            "heartbeat rejected: active evaluating job is '\{active_job}', got '\{job_id}'",
          )
        }
        let prev = read_lease_raw(run_dir)
        let effective_ttl = match lease_ttl_ms {
          Some(t) if t > 0L => t
          Some(_) => fail("heartbeat --lease-ttl-ms must be > 0")
          None =>
            match prev {
              Some(l) if l.job_id == active_job && l.lease_ttl_ms > 0L =>
                l.lease_ttl_ms
              _ => DEFAULT_LEASE_TTL_MS
            }
        }
        let owner = match prev {
          Some(l) if l.job_id == active_job => l.owner_id
          _ => "cli-\{@async.now()}"
        }
        let existing_runner = match prev {
          Some(l) if l.job_id == active_job => l.runner_owner
          _ => None
        }
        let now = @async.now()
        let lease : TaskLease = {
          owner_id: owner,
          job_id: active_job,
          heartbeat_ms: now,
          lease_ttl_ms: effective_ttl,
          runner_owner: existing_runner,
        }
        atomic_write_text(
          lease_path(run_dir),
          @json.to_json(lease).stringify(indent=2) + "\n",
        )
        Json::object({
          "renewed": Json::boolean(true),
          "job_id": Json::string(active_job),
          "hypothesis_id": Json::string(hypothesis_id),
          "track": Json::string(track),
          "owner_id": Json::string(owner),
          "heartbeat_ms": Json::number(now.to_double()),
          "lease_ttl_ms": Json::number(effective_ttl.to_double()),
        })
      }
      other =>
        fail(
          "heartbeat rejected: session is in phase '\{other.label()}', not Evaluating",
        )
    }
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_record_failure_cmd(
  run_dir : String,
  stage : String,
  message : String,
  job_id : String,
) -> Unit {
  if @gate.is_blank(job_id) {
    fail("evalloop record-failure requires non-empty --job-id <id>")
  }
  let owner_id = "cli-\{@async.now()}"
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let phase = eng.record_eval_failure(
      stage,
      message,
      job_id~,
      timestamp_ms=next_logical_ts(eng),
    )
    persist_run_dir(run_dir, eng, Some(knowledge))
    sync_lease_after_mutation(run_dir, owner_id, eng, DEFAULT_LEASE_TTL_MS)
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
  baseline_snapshot_id : String?,
  allow_unverified : Bool,
  env_path : String?,
  mech_path : String?,
  domain : String,
  tags : Array[String],
  new_bottlenecks : Array[String],
) -> Unit {
  let owner_id = "cli-\{@async.now()}"
  let measurements : Array[@stat.CaseMeasurement] = @json.from_json(
    @json.parse(@fs.read_text(meas_path)),
  )
  let env_opt : @ledger.EnvironmentFingerprint? = match env_path {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let mech_opt : Map[String, Array[String]]? = match mech_path {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let res = eng.evaluate_aba(
      measurements,
      job_id?,
      baseline_snapshot_id?,
      allow_unverified~,
      new_bottlenecks~,
      environment?=env_opt,
      observed_mechanisms?=mech_opt,
      timestamp_ms=next_logical_ts(eng),
    )
    let harvested = knowledge.harvest_from_engine(eng, domain~, tags~)
    persist_run_dir(run_dir, eng, Some(knowledge))
    sync_lease_after_mutation(run_dir, owner_id, eng, DEFAULT_LEASE_TTL_MS)
    Json::object({
      "statistical_verdict": @json.to_json(res.statistical_verdict),
      "contract_outcome": @json.to_json(res.contract_outcome),
      "final_decision": @json.to_json(res.final_decision),
      "decision": @json.to_json(res),
      "harvested_kb_entries": Json::number(harvested.length().to_double()),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_holdout_cmd(
  run_dir : String,
  meas_path : String,
  job_id : String,
  baseline_snapshot_id : String?,
  multi_objective : Bool,
  allow_unverified : Bool,
  env_path : String?,
  manifest_sha256 : String?,
  private_out : String?,
  domain : String,
  tags : Array[String],
) -> Unit {
  if @gate.is_blank(job_id) {
    fail("evalloop holdout requires non-empty --job-id <id>")
  }
  let owner_id = "cli-\{@async.now()}"
  let raw_meas_json = @json.parse(@fs.read_text(meas_path))
  let env_opt : @ledger.EnvironmentFingerprint? = match env_path {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let (res, raw_count) = if multi_objective {
      let mo_cases : Array[@engine.MultiObjectiveHoldoutCase] = @json.from_json(
        raw_meas_json,
      )
      (
        eng.evaluate_multi_objective_holdout(
          mo_cases,
          job_id~,
          baseline_snapshot_id?,
          allow_unverified~,
          environment?=env_opt,
          manifest_sha256?,
          timestamp_ms=next_logical_ts(eng),
        ),
        mo_cases.length(),
      )
    } else {
      let measurements : Array[@stat.CaseMeasurement] = @json.from_json(
        raw_meas_json,
      )
      (
        eng.evaluate_holdout(
          measurements,
          job_id~,
          baseline_snapshot_id?,
          allow_unverified~,
          environment?=env_opt,
          manifest_sha256?,
          timestamp_ms=next_logical_ts(eng),
        ),
        measurements.length(),
      )
    }
    let harvested = knowledge.harvest_from_engine(eng, domain~, tags~)
    persist_run_dir(run_dir, eng, Some(knowledge))
    sync_lease_after_mutation(run_dir, owner_id, eng, DEFAULT_LEASE_TTL_MS)
    if private_out is Some(pout) {
      let priv_doc = Json::object({
        "sanitized": @json.to_json(res),
        "raw_holdout_case_count": Json::number(raw_count.to_double()),
        "raw_holdout_measurements": raw_meas_json,
      })
      atomic_write_text(pout, priv_doc.stringify(indent=2) + "\n")
    }
    Json::object({
      "holdout": @json.to_json(res),
      "final_decision": @json.to_json(res.final_decision),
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
async fn run_verify_provenance_cmd(
  run_dir : String?,
  config_path : String,
  wal_path : String,
  dataset_sha256 : String?,
  evaluator_sha256 : String?,
  artifacts_json_path : String?,
  require_active : Bool,
) -> Unit {
  let eng = match run_dir {
    Some(dir) => {
      if !@fs.exists("\{dir}/session.wal.jsonl") {
        fail("missing session.wal.jsonl in \{dir}")
      }
      let (e, _, _) = load_run_dir(dir)
      e
    }
    None => {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(config_path)),
      )
      @engine.ExperimentEngine::load_from_wal(cfg, @fs.read_text(wal_path))
    }
  }
  let supplied : Map[String, String] = match artifacts_json_path {
    Some(p) => @json.from_json(@json.parse(@fs.read_text(p)))
    None => Map([])
  }
  let res = eng.verify_provenance(
    expected_dataset_sha256?=dataset_sha256,
    expected_evaluator_sha256?=evaluator_sha256,
    supplied_artifacts=supplied,
    require_active_artifacts=require_active,
  )
  @stdio.stdout.text.write("\{@json.to_json(res).stringify(indent=2)}\n")
  if !res.verified {
    fail(
      "provenance verification failed: mismatches=\{res.mismatches.length()}, missing_artifacts=\{res.missing_artifacts.length()}, wal_integrity_ok=\{res.wal_integrity_ok}",
    )
  }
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
  force_recover : Bool,
) -> Unit {
  let (eng, outcome, active_lease) = match run_dir {
    Some(dir) =>
      with_run_dir_lock(dir, () => {
        let (e, o, k, lease) = load_run_dir_safe(
          dir,
          recover=true,
          force_recover~,
        )
        if !(o is Clean) {
          persist_run_dir(dir, e, Some(k))
          clear_task_lease(dir)
        }
        (e, o, lease)
      })
    None => {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(config_path)),
      )
      let (e, o) = @engine.ExperimentEngine::recover_from_wal(
        cfg,
        @fs.read_text(wal_path),
      )
      (e, o, None)
    }
  }
  let obj : Map[String, Json] = {
    "recovery_outcome": @json.to_json(outcome),
    "observer_only": Json::boolean(active_lease is Some(_)),
    "status": @json.to_json(eng.status()),
    "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
  }
  if active_lease is Some(l) {
    obj["active_lease"] = @json.to_json(l)
  }
  @stdio.stdout.text.write("\{Json::object(obj).stringify(indent=2)}\n")
}

///|
/// Execute a shell command once via `/bin/sh -c` and return wall-clock
/// duration in milliseconds along with optional raw stdout bytes.
async fn time_shell_command(
  cmd : String,
  capture_stdout~ : Bool = false,
) -> (Double, Bytes) {
  let start = @bench.monotonic_clock_start()
  let res = @process.run(
    "/bin/sh",
    ["-c", cmd],
    stdout=if capture_stdout {
      @process.ProcessOutput::Collect
    } else {
      @process.ProcessOutput::Discard
    },
    stderr=@process.ProcessOutput::Discard,
  )
  let elapsed_us = @bench.monotonic_clock_end(start)
  if res.exit_code != 0 {
    fail("command exited with code \{res.exit_code}: \{cmd}")
  }
  let out_bytes = if capture_stdout { res.stdout_binary() } else { b"" }
  (elapsed_us / 1000.0, out_bytes)
}

///|
/// Run a verification command without raising on non-zero exit code; returns exit code.
async fn run_verify_command(cmd : String) -> Int32 {
  let res = @process.run(
    "/bin/sh",
    ["-c", cmd],
    stdout=@process.ProcessOutput::Discard,
    stderr=@process.ProcessOutput::Discard,
    accepted_exit_code=fn(_) { true },
  )
  res.exit_code
}

///|
/// Compute unified three-layer decision for standalone `exec-aba` runs so
/// standalone and `--run-dir` modes enforce the exact same accuracy & verdict policy.
fn standalone_exec_decision(
  case_id : String,
  stat_verdict : @engine.StatisticalVerdict,
  stat_reason : String,
  accuracy_status : @stat.AccuracyStatus,
  allow_unverified : Bool,
) -> (
  @engine.StatisticalVerdict,
  @engine.ContractOutcome,
  @engine.FinalDecision,
) {
  let effective_stat : (@engine.StatisticalVerdict, String) = match
    accuracy_status {
    Failed =>
      (
        AccuracyFailed([case_id]),
        "accuracy verification failed (--verify-cmd or --check-stdout-match)",
      )
    Unverified if !allow_unverified =>
      (
        UnverifiedAccuracy([case_id]),
        "accuracy status is Unverified; pass --verify-cmd, --check-stdout-match, or explicit --allow-unverified",
      )
    _ => (stat_verdict, stat_reason)
  }
  let (sv, reason) = effective_stat
  let final_dec : @engine.FinalDecision = match sv {
    Promote => Promote
    DriftHalt(_) => DriftHalt(reason~)
    _ => Revert(reason~)
  }
  (sv, @engine.ContractOutcome::NotApplicable, final_dec)
}

///|
/// Renew ONLY `.evalloop.lease.json` while an `exec-aba` runner is executing
/// blocks, strictly ONLY if the lease on disk still belongs to this exact
/// `(job_id, runner_owner)`. Never modifies WAL and never resurrects a lease
/// cancelled or replaced by another process.
async fn renew_exec_runner_lease(res : ExecReservation) -> Unit {
  try
    with_run_dir_lock(res.run_dir, () => {
      if read_lease_raw(res.run_dir) is Some(l) &&
        l.job_id == res.job_id &&
        l.runner_owner == Some(res.runner_owner) {
        let ttl = if l.lease_ttl_ms > 0L {
          l.lease_ttl_ms
        } else {
          res.lease_ttl_ms
        }
        write_task_lease(
          res.run_dir,
          l.owner_id,
          res.job_id,
          ttl,
          runner_owner=Some(res.runner_owner),
        )
      }
    })
  catch {
    _ => ()
  } noraise {
    _ => ()
  }
}

///|
/// Clear `runner_owner` inside `.evalloop.lease.json` (caller holds lock),
/// ONLY if the lease still points to this exact `(job_id, runner_owner)`.
async fn release_exec_runner_unlocked(res : ExecReservation) -> Unit {
  if read_lease_raw(res.run_dir) is Some(l) &&
    l.job_id == res.job_id &&
    l.runner_owner == Some(res.runner_owner) {
    let lease : TaskLease = {
      owner_id: l.owner_id,
      job_id: l.job_id,
      heartbeat_ms: l.heartbeat_ms,
      lease_ttl_ms: l.lease_ttl_ms,
      runner_owner: None,
    }
    atomic_write_text(
      lease_path(res.run_dir),
      @json.to_json(lease).stringify(indent=2) + "\n",
    )
  }
}

///|
/// Best-effort lock-guarded release of `runner_owner` when external command
/// execution fails before settlement.
async fn release_exec_runner(res : ExecReservation) -> Unit {
  try
    with_run_dir_lock(res.run_dir, () => release_exec_runner_unlocked(res))
  catch {
    _ => ()
  } noraise {
    _ => ()
  }
}

///|
/// Execute real baseline and candidate commands in counterbalanced `ABBA`
/// blocks or sequential `A-B-A` windows, verify correctness via `--verify-cmd`
/// and/or `--check-stdout-match` (three-state `AccuracyStatus`), compute real
/// SHA-256 fingerprints of `--source-files`, and record natively into `--run-dir`
/// (`evaluate_abba` for ABBA, `evaluate_aba` for A-B-A) with atomic task
/// reservation, anti-double-execution locking, and CAS settlement (P0-1/P0-2).
async fn run_exec_aba_cmd(args : Array[String]) -> Unit {
  let cmd_a = find_flag_value(args, "--cmd-a").unwrap_or("")
  let cmd_b = find_flag_value(args, "--cmd-b").unwrap_or("")
  if cmd_a.is_empty() || cmd_b.is_empty() {
    fail("evalloop exec-aba requires --cmd-a <cmd> --cmd-b <cmd>")
  }
  let blocks_flag : Int32? = match find_flag_value(args, "--blocks") {
    Some(s) => Some(@string.parse_int(s))
    None =>
      match find_flag_value(args, "--samples") {
        Some(s) => Some(@string.parse_int(s))
        None => None
      }
  }
  let min_blocks_flag : Int32? = match find_flag_value(args, "--min-blocks") {
    Some(s) => Some(@string.parse_int(s))
    None =>
      match find_flag_value(args, "--min-samples") {
        Some(s) => Some(@string.parse_int(s))
        None => None
      }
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
  if order != "abba" && order != "aba" {
    fail("exec-aba --order must be 'abba' or 'aba' (got '\{order}')")
  }
  if blocks_flag is Some(b) && b <= 0 {
    fail("exec-aba --blocks must be > 0 (got \{b})")
  }
  if min_blocks_flag is Some(m) && m <= 0 {
    fail("exec-aba --min-blocks must be > 0 (got \{m})")
  }
  let mut blocks_n = blocks_flag.unwrap_or(6)
  let mut min_blocks = min_blocks_flag.unwrap_or(
    if order == "aba" {
      3
    } else {
      4
    },
  )
  if order == "abba" && blocks_n < 2 {
    fail(
      "exec-aba --order abba requires at least 2 counterbalanced blocks (got --blocks \{blocks_n})",
    )
  }
  if order == "abba" && blocks_flag is Some(b) && b < min_blocks {
    fail(
      "preflight failed: --blocks \{b} is less than --min-blocks \{min_blocks}; evaluation would deterministically return InsufficientEvidence (0 commands executed)",
    )
  }
  if warmup_n < 0 {
    fail("exec-aba --warmup must be >= 0 (got \{warmup_n})")
  }
  let alpha_flag = find_flag_value(args, "--alpha")
  let alpha = match alpha_flag {
    Some(s) => @string.parse_double(s)
    None => 0.05
  }
  let min_abs_flag = find_flag_value(args, "--min-abs-gain")
  let min_abs = match min_abs_flag {
    Some(s) => @string.parse_double(s)
    None => 0.0
  }
  let min_rel_flag = find_flag_value(args, "--min-rel-gain")
  let min_rel = match min_rel_flag {
    Some(s) => @string.parse_double(s)
    None => 0.01
  }
  let max_reg_flag = find_flag_value(args, "--max-regression")
  let max_reg = match max_reg_flag {
    Some(s) => @string.parse_double(s)
    None => 0.02
  }
  let run_dir_opt = find_flag_value(args, "--run-dir")
  if run_dir_opt is None {
    if order == "abba" && blocks_n < min_blocks {
      fail(
        "preflight failed: --blocks \{blocks_n} is less than --min-blocks \{min_blocks}; evaluation would deterministically return InsufficientEvidence (0 commands executed)",
      )
    }
    if order == "aba" && blocks_n < min_blocks {
      fail(
        "preflight failed: standalone exec-aba --order aba requires at least \{min_blocks} samples per window (got --blocks \{blocks_n}; 0 commands executed)",
      )
    }
  }
  let lease_ttl_override : Int64? = match
    find_flag_value(args, "--lease-ttl-ms") {
    Some(s) => {
      let v = @string.parse_int64(s)
      if v <= 0L {
        fail("exec-aba --lease-ttl-ms must be > 0")
      }
      Some(v)
    }
    None => None
  }
  let check_stdout = has_flag(args, "--check-stdout-match")
  let stdout_ignore_ws = has_flag(args, "--stdout-ignore-whitespace")
  let verify_cmd = find_flag_value(args, "--verify-cmd")
  let allow_unverified = has_flag(args, "--allow-unverified")
  let job_id_opt = find_flag_value(args, "--job-id")
  let env_opt : @ledger.EnvironmentFingerprint? = match
    find_flag_value(args, "--env-file") {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let mech_path_opt = find_flag_value(args, "--mechanisms")
  let new_bottlenecks = split_csv_arg(
    find_flag_value(args, "--new-bottlenecks"),
  )
  let tags = split_csv_arg(find_flag_value(args, "--tags"))
  let source_files = split_csv_arg(find_flag_value(args, "--source-files"))
  // Compute source fingerprint BEFORE acquiring reservation so missing files
  // never leave a dangling EvalStarted in WAL.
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
  // P0-1 & P0-2: Atomic task reservation under short-lived .evalloop.lock
  // BEFORE running any warmup or external shell command!
  let reservation : ExecReservation? = match run_dir_opt {
    None => None
    Some(run_dir) =>
      Some(
        with_run_dir_lock(run_dir, () => {
          let (eng, _, knowledge) = load_run_dir(run_dir)
          if eng.config.metrics is Some(_) {
            fail(
              "preflight failed: session has ExperimentConfig.metrics configured for multi-objective evaluation; use 'evalloop eval-multi-objective' instead of exec-aba (0 commands executed)",
            )
          }
          if eng.config.cases.length() != 1 {
            let mode_lbl = if order == "aba" { "aba" } else { "abba" }
            fail(
              "preflight failed: exec-aba --order \{mode_lbl} --run-dir only supports single-case sessions (configured \{eng.config.cases.length()} cases; use evaluate_aba for multi-case suites)",
            )
          }
          let sole_case = eng.config.cases[0]
          if order != "aba" && !(sole_case.role is Primary) {
            fail(
              "preflight failed: exec-aba --order abba --run-dir requires sole case '\{sole_case.case_id}' to have role Primary",
            )
          }
          if find_flag_value(args, "--case-id") is Some(cid) &&
            !@gate.is_blank(cid) &&
            cid != sole_case.case_id {
            fail(
              "preflight failed: --case-id '\{cid}' does not match sole configured case '\{sole_case.case_id}'",
            )
          }
          // Share authoritative unit & frozen-minimum resolution with `evalloop plan`!
          let (res_blocks, res_min_eff, res_wdrop, _) = match
            (blocks_flag, min_blocks_flag) {
            (Some(b), Some(m)) =>
              eng.resolve_eval_units(
                order,
                planned_units=b,
                min_required_units=m,
              )
            (Some(b), None) => eng.resolve_eval_units(order, planned_units=b)
            (None, Some(m)) =>
              eng.resolve_eval_units(order, min_required_units=m)
            (None, None) => eng.resolve_eval_units(order)
          }
          blocks_n = res_blocks
          min_blocks = res_min_eff
          if order != "aba" && blocks_n < 2 {
            fail(
              "preflight failed: --order abba requires at least 2 counterbalanced blocks (got --blocks \{blocks_n})",
            )
          }
          if order != "aba" && blocks_n < min_blocks {
            fail(
              "preflight failed: --blocks \{blocks_n} is less than --min-blocks \{min_blocks}; evaluation would deterministically return InsufficientEvidence (0 commands executed)",
            )
          }
          // P1-4: Catch deterministic ABA post-warmup sample shortage before spending budget!
          if order == "aba" {
            let eff_s = blocks_n - res_wdrop
            if eff_s < res_min_eff {
              fail(
                "preflight failed: --order aba with --blocks \{blocks_n} and frozen warmup_drop=\{res_wdrop} leaves only \{eff_s} effective samples/window (< frozen min_samples_per_window=\{res_min_eff}); pass --blocks \{res_min_eff + res_wdrop} or higher (0 commands executed)",
              )
            }
          }
          // P1-5: Fail loudly if explicit CLI thresholds conflict with the frozen --run-dir protocol!
          if alpha_flag is Some(_) &&
            (alpha - eng.config.aba.alpha).abs() > 1.0e-12 {
            fail(
              "preflight failed: CLI --alpha \{alpha} conflicts with frozen session config alpha=\{eng.config.aba.alpha} (with --run-dir, frozen ExperimentConfig is authoritative; omit conflicting threshold flags or re-init session)",
            )
          }
          if min_abs_flag is Some(_) &&
            (min_abs - eng.config.aba.min_abs_gain).abs() > 1.0e-12 {
            fail(
              "preflight failed: CLI --min-abs-gain \{min_abs} conflicts with frozen session config min_abs_gain=\{eng.config.aba.min_abs_gain} (with --run-dir, frozen ExperimentConfig is authoritative; omit conflicting threshold flags or re-init session)",
            )
          }
          if min_rel_flag is Some(_) &&
            (min_rel - eng.config.aba.min_rel_gain).abs() > 1.0e-12 {
            fail(
              "preflight failed: CLI --min-rel-gain \{min_rel} conflicts with frozen session config min_rel_gain=\{eng.config.aba.min_rel_gain} (with --run-dir, frozen ExperimentConfig is authoritative; omit conflicting threshold flags or re-init session)",
            )
          }
          if max_reg_flag is Some(_) &&
            (max_reg - sole_case.max_regression_ratio).abs() > 1.0e-12 {
            fail(
              "preflight failed: CLI --max-regression \{max_reg} conflicts with frozen case '\{sole_case.case_id}' max_regression_ratio=\{sole_case.max_regression_ratio} (with --run-dir, frozen ExperimentConfig is authoritative; omit conflicting threshold flags or re-init session)",
            )
          }
          // Verify bound runtime environment fingerprint BEFORE executing any command!
          if eng.baseline_environment is Some(base_env) &&
            eng.config.enforces_environment_match() {
            match env_opt {
              None =>
                fail(
                  "preflight failed: --env-file is required because baseline environment is bound (digest=\{base_env.digest()}; 0 commands executed)",
                )
              Some(cur_env) =>
                if cur_env.digest() != base_env.digest() {
                  let diffs = @ledger.EnvironmentFingerprint::diff_fields(
                    base_env, cur_env,
                  )
                  fail(
                    "preflight failed: environment fingerprint mismatch (\{diffs.join(", ")}; 0 commands executed)",
                  )
                }
            }
          }
          let base_runner_id = "exec-\{@async.now()}-\{next_local_nonce()}"
          match eng.phase {
            PendingCandidate(hypothesis_id~, ..) | Fixing(hypothesis_id~, ..) => {
              if eng.evals_used >= eng.config.max_evals {
                fail(
                  "preflight failed: evaluation budget exhausted (\{eng.evals_used}/\{eng.config.max_evals})",
                )
              }
              if job_id_opt is Some(jid) &&
                !@gate.is_blank(jid) &&
                eng.completed_job_ids.contains(jid) {
                fail(
                  "preflight failed: job_id '\{jid}' has already been settled; provide a fresh unique --job-id",
                )
              }
              let reserved_job_id = match job_id_opt {
                Some(jid) if !@gate.is_blank(jid) =>
                  eng.start_eval(job_id=jid, timestamp_ms=next_logical_ts(eng))
                _ => eng.start_eval(timestamp_ms=next_logical_ts(eng))
              }
              let reserved_attempt = match eng.inflight_job {
                Some(j) => j.attempt
                None => eng.fix_attempts + 1
              }
              let eff_ttl = lease_ttl_override.unwrap_or(DEFAULT_LEASE_TTL_MS)
              persist_run_dir(run_dir, eng, Some(knowledge))
              write_task_lease(
                run_dir,
                base_runner_id,
                reserved_job_id,
                eff_ttl,
                runner_owner=Some(base_runner_id),
              )
              {
                run_dir,
                job_id: reserved_job_id,
                hypothesis_id,
                attempt: reserved_attempt,
                case_id: sole_case.case_id,
                runner_owner: base_runner_id,
                lease_ttl_ms: eff_ttl,
              }
            }
            AwaitingConfirmation(hypothesis_id~, track~, ..) =>
              fail(
                "preflight failed: session is in AwaitingConfirmation for '\{hypothesis_id}' (track '\{track}'); run 'evalloop start-eval --run-dir \{run_dir}' first to issue a fresh confirmation job_id before running exec-aba",
              )
            Evaluating(job_id=active_job, hypothesis_id=active_hyp, ..) => {
              match job_id_opt {
                Some(jid) if !@gate.is_blank(jid) && jid == active_job => ()
                Some(jid) =>
                  fail(
                    "preflight failed: --job-id mismatch (active evaluating job is '\{active_job}', got '\{jid}')",
                  )
                None =>
                  fail(
                    "preflight failed: --job-id is required while session is in Evaluating phase (active job is '\{active_job}')",
                  )
              }
              // P0-2: Reject concurrent double execution if another live runner owns this job!
              if read_active_lease(run_dir, active_job) is Some(active_lease) &&
                active_lease.runner_owner is Some(existing_runner) &&
                !@gate.is_blank(existing_runner) {
                fail(
                  "preflight failed: job '\{active_job}' is already actively executing under runner '\{existing_runner}'; concurrent exec-aba rejected (0 commands executed)",
                )
              }
              let prev_raw = read_lease_raw(run_dir)
              let eff_ttl = match lease_ttl_override {
                Some(t) => t
                None =>
                  match prev_raw {
                    Some(l) if l.job_id == active_job && l.lease_ttl_ms > 0L =>
                      l.lease_ttl_ms
                    _ => DEFAULT_LEASE_TTL_MS
                  }
              }
              let lease_owner = match prev_raw {
                Some(l) if l.job_id == active_job => l.owner_id
                _ => base_runner_id
              }
              let runner_owner = match prev_raw {
                Some(l) if l.runner_owner == Some(base_runner_id) =>
                  "\{base_runner_id}-takeover"
                _ => base_runner_id
              }
              let reserved_attempt = match eng.inflight_job {
                Some(j) => j.attempt
                None => eng.fix_attempts + 1
              }
              // Atomically claim runner_owner in .evalloop.lease.json (zero WAL mutation)
              write_task_lease(
                run_dir,
                lease_owner,
                active_job,
                eff_ttl,
                runner_owner=Some(runner_owner),
              )
              {
                run_dir,
                job_id: active_job,
                hypothesis_id: active_hyp,
                attempt: reserved_attempt,
                case_id: sole_case.case_id,
                runner_owner,
                lease_ttl_ms: eff_ttl,
              }
            }
            other =>
              fail(
                "preflight failed: invalid engine phase '\{other.label()}' (expected PendingCandidate|Fixing|Evaluating)",
              )
          }
        }),
      )
  }
  // Lock is now RELEASED during benchmark execution! Clean up runner_owner if
  // any external command raises an error.
  let a1 : Array[Double] = []
  let b_samples : Array[Double] = []
  let a2 : Array[Double] = []
  let blocks : Array[@stat.InterleavedBlock] = []
  let mut ref_stdout_hash : String? = None
  let mut cand_stdout_hash : String? = None
  let mut stdout_matched = true
  let mut stdout_mismatch_detail : String? = None
  let mut verify_exit_code : Int32? = None
  let mut mech_opt : Map[String, Array[String]]? = None
  let preexisting_mech_text : String? = match mech_path_opt {
    Some(p) if @fs.exists(p) => Some(@fs.read_text(p))
    _ => None
  }
  let cand_mech_runs : Array[Map[String, Array[String]]] = []
  let mut last_valid_mech_text : String? = None
  let mut verify_mech_opt : Map[String, Array[String]]? = None
  let mut mech_provenance : String = "none"
  let restore_mech_file = async fn() {
    if mech_path_opt is Some(p) {
      match preexisting_mech_text {
        Some(orig) => @fs.write_text(p, orig)
        None => @fs.remove(p, allow_missing=true)
      }
    }
  }
  let clear_mech_file = async fn() {
    if mech_path_opt is Some(p) {
      @fs.remove(p, allow_missing=true)
    }
  }
  let capture_cand_mech = async fn() {
    if mech_path_opt is Some(p) && @fs.exists(p) {
      let raw = @fs.read_text(p)
      let parsed : Map[String, Array[String]] = @json.from_json(
        @json.parse(raw),
      )
      cand_mech_runs.push(parsed)
      last_valid_mech_text = Some(raw)
      @fs.remove(p, allow_missing=true)
    }
  }
  let check_out = fn(label : String, raw_out : Bytes) {
    if !check_stdout {
      return
    }
    let h = if stdout_ignore_ws {
      @gate.compute_relaxed_output_sha256(raw_out)
    } else {
      @gate.compute_raw_bytes_sha256(raw_out)
    }
    if label == "A" {
      match ref_stdout_hash {
        None => ref_stdout_hash = Some(h)
        Some(expected) =>
          if h != expected && stdout_matched {
            stdout_matched = false
            stdout_mismatch_detail = Some(
              "non-deterministic baseline stdout hash mismatch: \{expected} vs \{h}",
            )
          }
      }
    } else {
      cand_stdout_hash = Some(h)
      match ref_stdout_hash {
        Some(expected) =>
          if h != expected && stdout_matched {
            stdout_matched = false
            stdout_mismatch_detail = Some(
              "candidate stdout hash \{h} differs from baseline stdout hash \{expected}",
            )
          }
        None => ()
      }
    }
  }
  {
    errdefer @async.protect_from_cancel(() => {
      restore_mech_file()
      if reservation is Some(res) {
        release_exec_runner(res)
      }
    })
    // Unrecorded warmups for both commands
    for _ in 0..<warmup_n {
      let _ = time_shell_command(cmd_a)
      let _ = time_shell_command(cmd_b)
    }
    if order == "aba" {
      for _ in 0..<blocks_n {
        let (t, out) = time_shell_command(cmd_a, capture_stdout=check_stdout)
        check_out("A", out)
        a1.push(t)
      }
      if reservation is Some(res) {
        renew_exec_runner_lease(res)
      }
      for _ in 0..<blocks_n {
        clear_mech_file()
        let (t, out) = time_shell_command(cmd_b, capture_stdout=check_stdout)
        capture_cand_mech()
        check_out("B", out)
        b_samples.push(t)
      }
      if reservation is Some(res) {
        renew_exec_runner_lease(res)
      }
      for _ in 0..<blocks_n {
        let (t, out) = time_shell_command(cmd_a, capture_stdout=check_stdout)
        check_out("A", out)
        a2.push(t)
      }
    } else {
      // Counterbalanced ABBA order: AB, BA, BA, AB, ...
      let half = (blocks_n + 1) / 2
      for i in 0..<blocks_n {
        let is_ba = i % 4 == 1 || i % 4 == 2
        let (ta, tb, ord) = if is_ba {
          clear_mech_file()
          let (tb0, ob0) = time_shell_command(
            cmd_b,
            capture_stdout=check_stdout,
          )
          capture_cand_mech()
          let (ta0, oa0) = time_shell_command(
            cmd_a,
            capture_stdout=check_stdout,
          )
          check_out("A", oa0)
          check_out("B", ob0)
          (ta0, tb0, "BA")
        } else {
          let (ta0, oa0) = time_shell_command(
            cmd_a,
            capture_stdout=check_stdout,
          )
          clear_mech_file()
          let (tb0, ob0) = time_shell_command(
            cmd_b,
            capture_stdout=check_stdout,
          )
          capture_cand_mech()
          check_out("A", oa0)
          check_out("B", ob0)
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
        // Refresh lease heartbeat (no WAL writes) after each block completes
        if reservation is Some(res) {
          renew_exec_runner_lease(res)
        }
      }
    }
    if verify_cmd is Some(vcmd) {
      if cand_mech_runs.is_empty() {
        clear_mech_file()
      }
      verify_exit_code = Some(run_verify_command(vcmd))
      if cand_mech_runs.is_empty() && mech_path_opt is Some(p) && @fs.exists(p) {
        verify_mech_opt = Some(@json.from_json(@json.parse(@fs.read_text(p))))
      }
    }
    // Attribute mechanism telemetry strictly to fresh candidate (or fallback
    // verify_cmd) runs — never pre-existing files or baseline cmd_a writes.
    // On missing/partial/stale observations, unconditionally restore the
    // preexisting file verbatim (or remove scratch file if none existed).
    if mech_path_opt is Some(p) {
      if cand_mech_runs.length() == blocks_n {
        mech_provenance = "candidate_observed"
        if last_valid_mech_text is Some(txt) {
          @fs.write_text(p, txt)
        }
      } else if cand_mech_runs.is_empty() && verify_mech_opt is Some(_) {
        mech_provenance = "verify_cmd_observed"
        mech_opt = verify_mech_opt
      } else {
        mech_provenance = "missing_or_stale"
        mech_opt = None
        restore_mech_file()
      }
    }
  }
  let accuracy_status : @stat.AccuracyStatus = if !check_stdout &&
    verify_cmd is None {
    Unverified
  } else {
    let verify_ok = match verify_exit_code {
      Some(code) => code == 0
      None => true
    }
    if stdout_matched && verify_ok {
      Passed
    } else {
      Failed
    }
  }
  let obj : Map[String, Json] = {
    "order": Json::string(order),
    "unit": Json::string("ms"),
    "warmup_runs": Json::number(warmup_n.to_double()),
    "accuracy_status": @json.to_json(accuracy_status),
    "check_stdout_match": Json::boolean(check_stdout),
    "stdout_compare_mode": Json::string(
      if stdout_ignore_ws {
        "ignore_whitespace"
      } else {
        "raw_bytes"
      },
    ),
    "stdout_matched": Json::boolean(stdout_matched),
    "mechanisms_provenance": Json::string(mech_provenance),
    "mechanisms_observed_runs": Json::number(
      cand_mech_runs.length().to_double(),
    ),
    "a1_ms": @json.to_json(a1),
    "b_ms": @json.to_json(b_samples),
    "a2_ms": @json.to_json(a2),
  }
  if ref_stdout_hash is Some(h) {
    obj["baseline_stdout_hash"] = Json::string(h)
  }
  if cand_stdout_hash is Some(h) {
    obj["candidate_stdout_hash"] = Json::string(h)
  }
  if stdout_mismatch_detail is Some(d) {
    obj["stdout_mismatch"] = Json::string(d)
  }
  if verify_exit_code is Some(code) {
    obj["verify_cmd_exit_code"] = Json::number(code.to_double())
  }
  if source_fingerprint is Some(fp) {
    obj["source_fingerprint"] = Json::string(fp)
    obj["source_files"] = @json.to_json(source_files)
  }
  if order != "aba" {
    obj["blocks"] = @json.to_json(blocks)
  }
  // If --run-dir was reserved, re-acquire .evalloop.lock and perform strict CAS
  // verification on (job_id, hypothesis_id, attempt, runner_owner) before settling!
  if reservation is Some(res) {
    let (ev, st) = with_run_dir_lock(res.run_dir, () => {
      let (eng, _, knowledge) = load_run_dir(res.run_dir)
      let cas_ok = match (eng.phase, eng.inflight_job) {
        (
          Evaluating(job_id=cur_job, hypothesis_id=cur_hyp, ..),
          Some(cur_inflight),
        ) =>
          cur_job == res.job_id &&
          cur_hyp == res.hypothesis_id &&
          cur_inflight.job_id == res.job_id &&
          cur_inflight.hypothesis_id == res.hypothesis_id &&
          cur_inflight.attempt == res.attempt
        _ => false
      }
      let runner_taken_over = match read_lease_raw(res.run_dir) {
        Some(l) if l.job_id == res.job_id =>
          match l.runner_owner {
            Some(other) if other != res.runner_owner => true
            _ => false
          }
        _ => false
      }
      if !cas_ok || runner_taken_over {
        restore_mech_file()
        release_exec_runner_unlocked(res)
        fail(
          "settlement rejected: reserved evaluation (job_id='\{res.job_id}', hypothesis='\{res.hypothesis_id}', attempt=\{res.attempt}) is no longer active or was superseded (current phase='\{eng.phase.label()}'); refusing to apply stale measurements",
        )
      }
      let cid = res.case_id
      // Merge per-run candidate mechanism observations fail-closed:
      // any case missing from any candidate run is omitted (missing_telemetry);
      // hit_cases take tag intersection across all runs; forbid_cases take union
      // so intermittent leaks on any run are caught.
      let settled_mech_opt : Map[String, Array[String]]? = if mech_provenance ==
        "candidate_observed" {
        match eng.active_hypothesis {
          Some(hyp) =>
            match hyp.expected_mechanism {
              Some(mc) => {
                let merged : Map[String, Array[String]] = Map([])
                for hc_id in mc.hit_cases {
                  let mut all_present = true
                  let tag_counts : Map[String, Int32] = Map([])
                  for obs in cand_mech_runs {
                    match obs.get(hc_id) {
                      None => {
                        all_present = false
                        break
                      }
                      Some(tags_list) => {
                        let seen_t : Map[String, Bool] = Map([])
                        for t in tags_list {
                          if !seen_t.contains(t) {
                            seen_t[t] = true
                            tag_counts[t] = tag_counts.get(t).unwrap_or(0) + 1
                          }
                        }
                      }
                    }
                  }
                  if all_present {
                    let inter : Array[String] = []
                    for t, cnt in tag_counts {
                      if cnt == blocks_n {
                        inter.push(t)
                      }
                    }
                    merged[hc_id] = inter
                  }
                }
                for fc_id in mc.forbid_cases {
                  let mut all_present = true
                  let seen_u : Map[String, Bool] = Map([])
                  let uni : Array[String] = []
                  for obs in cand_mech_runs {
                    match obs.get(fc_id) {
                      None => {
                        all_present = false
                        break
                      }
                      Some(tags_list) =>
                        for t in tags_list {
                          if !seen_u.contains(t) {
                            seen_u[t] = true
                            uni.push(t)
                          }
                        }
                    }
                  }
                  if all_present {
                    merged[fc_id] = uni
                  }
                }
                Some(merged)
              }
              None => Some(cand_mech_runs[cand_mech_runs.length() - 1])
            }
          None => Some(cand_mech_runs[cand_mech_runs.length() - 1])
        }
      } else {
        mech_opt
      }
      let decision : @engine.EvaluationDecision = if order == "aba" {
        let spec = eng.config.cases[0]
        let meas : Array[@stat.CaseMeasurement] = [
          {
            case_id: cid,
            weight: spec.weight,
            role: spec.role,
            accuracy_passed: accuracy_status is Passed,
            accuracy_status: Some(accuracy_status),
            max_regression_ratio: spec.max_regression_ratio,
            a1,
            b: b_samples,
            a2,
          },
        ]
        eng.evaluate_aba(
          meas,
          job_id=res.job_id,
          allow_unverified~,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=settled_mech_opt,
          timestamp_ms=next_logical_ts(eng),
        )
      } else {
        eng.evaluate_abba(
          blocks,
          case_id=cid,
          job_id=res.job_id,
          accuracy_status~,
          allow_unverified~,
          min_blocks~,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=settled_mech_opt,
          timestamp_ms=next_logical_ts(eng),
        )
      }
      let _ = knowledge.harvest_from_engine(
        eng,
        domain=find_flag_value(args, "--domain").unwrap_or("exec-aba"),
        tags~,
      )
      persist_run_dir(res.run_dir, eng, Some(knowledge))
      sync_lease_after_mutation(
        res.run_dir,
        res.runner_owner,
        eng,
        res.lease_ttl_ms,
      )
      (decision, eng.status())
    })
    obj["statistical_verdict"] = @json.to_json(ev.statistical_verdict)
    obj["contract_outcome"] = @json.to_json(ev.contract_outcome)
    obj["final_decision"] = @json.to_json(ev.final_decision)
    obj["decision"] = @json.to_json(ev)
    if ev.aba_detail is Some(d) {
      obj["aba_result"] = @json.to_json(d)
    }
    if ev.abba_detail is Some(d) {
      obj["interleaved_result"] = @json.to_json(d)
    }
    obj["run_dir_sync"] = Json::object({
      "recorded": Json::boolean(true),
      "job_id": Json::string(res.job_id),
      "hypothesis_id": Json::string(res.hypothesis_id),
      "attempt": Json::number(res.attempt.to_double()),
      "statistical_verdict": @json.to_json(ev.statistical_verdict),
      "contract_outcome": @json.to_json(ev.contract_outcome),
      "final_decision": @json.to_json(ev.final_decision),
      "decision": @json.to_json(ev),
      "status": @json.to_json(st),
    })
  } else {
    let cid = find_flag_value(args, "--case-id").unwrap_or("cli_case")
    if order == "aba" {
      let aba_res = @stat.evaluate_aba(
        a1,
        b_samples,
        a2,
        config=@stat.AbaConfig::default(
          alpha~,
          min_abs_gain=min_abs,
          min_rel_gain=min_rel,
          max_regression_ratio=max_reg,
          require_significance=true,
        ),
      )
      let raw_sv : @engine.StatisticalVerdict = match aba_res.verdict {
        Promote => Promote
        NoGain => NoGain
        Regress => Regress([cid])
        DriftHalt => DriftHalt([cid])
        InsufficientEvidence => InsufficientEvidence([cid])
      }
      let (sv, co, fd) = standalone_exec_decision(
        cid,
        raw_sv,
        aba_res.reason,
        accuracy_status,
        allow_unverified,
      )
      obj["aba_result"] = @json.to_json(aba_res)
      obj["statistical_verdict"] = @json.to_json(sv)
      obj["contract_outcome"] = @json.to_json(co)
      obj["final_decision"] = @json.to_json(fd)
    } else {
      let inter_res = @stat.evaluate_interleaved_blocks(
        blocks,
        min_abs_gain=min_abs,
        min_rel_gain=min_rel,
        max_regression_ratio=max_reg,
        alpha~,
        min_blocks~,
      )
      let raw_sv : @engine.StatisticalVerdict = match inter_res.verdict {
        Promote => Promote
        NoGain => NoGain
        Regress => Regress([cid])
        DriftHalt => DriftHalt([cid])
        InsufficientEvidence => InsufficientEvidence([cid])
      }
      let (sv, co, fd) = standalone_exec_decision(
        cid,
        raw_sv,
        inter_res.reason,
        accuracy_status,
        allow_unverified,
      )
      obj["interleaved_result"] = @json.to_json(inter_res)
      obj["statistical_verdict"] = @json.to_json(sv)
      obj["contract_outcome"] = @json.to_json(co)
      obj["final_decision"] = @json.to_json(fd)
    }
  }
  @stdio.stdout.text.write("\{Json::object(obj).stringify(indent=2)}\n")
}

///|
/// Pre-execution sample size and statistical feasibility planner (`evalloop plan`).
async fn run_plan_cmd(args : Array[String]) -> Unit {
  let protocol = find_flag_value(args, "--protocol")
    .unwrap_or("abba")
    .trim()
    .to_lower()
    .to_owned()
  let warmup_runs = match find_flag_value(args, "--warmup") {
    Some(s) => @string.parse_int(s)
    None => 1
  }
  let units_opt : Int32? = match find_flag_value(args, "--blocks") {
    Some(s) => Some(@string.parse_int(s))
    None =>
      match find_flag_value(args, "--samples") {
        Some(s) => Some(@string.parse_int(s))
        None => None
      }
  }
  let min_req_opt : Int32? = match find_flag_value(args, "--min-blocks") {
    Some(s) => Some(@string.parse_int(s))
    None =>
      match find_flag_value(args, "--min-samples") {
        Some(s) => Some(@string.parse_int(s))
        None => None
      }
  }
  let acc_cfg = has_flag(args, "--check-stdout-match") ||
    find_flag_value(args, "--verify-cmd") is Some(_)
  match find_flag_value(args, "--run-dir") {
    Some(run_dir) => {
      let (eng, _, _) = load_run_dir(run_dir)
      let plan = match (units_opt, min_req_opt) {
        (Some(u), Some(m)) =>
          eng.plan_evaluation(
            protocol~,
            planned_units=u,
            min_required_units=m,
            warmup_runs~,
            accuracy_configured=acc_cfg,
          )
        (Some(u), None) =>
          eng.plan_evaluation(
            protocol~,
            planned_units=u,
            warmup_runs~,
            accuracy_configured=acc_cfg,
          )
        (None, Some(m)) =>
          eng.plan_evaluation(
            protocol~,
            min_required_units=m,
            warmup_runs~,
            accuracy_configured=acc_cfg,
          )
        (None, None) =>
          eng.plan_evaluation(
            protocol~,
            warmup_runs~,
            accuracy_configured=acc_cfg,
          )
      }
      @stdio.stdout.text.write("\{@json.to_json(plan).stringify(indent=2)}\n")
    }
    None => {
      let alpha = match find_flag_value(args, "--alpha") {
        Some(s) => @string.parse_double(s)
        None => 0.05
      }
      let req_sig = match find_flag_value(args, "--require-significance") {
        Some(s) => s.trim().to_lower() != "false"
        None => true
      }
      let warmup_drop = match find_flag_value(args, "--warmup-drop") {
        Some(s) => @string.parse_int(s)
        None => 0
      }
      let primary_cases = match find_flag_value(args, "--primary-cases") {
        Some(s) => @string.parse_int(s)
        None => 1
      }
      let default_min = if protocol == "aba" { 3 } else { 4 }
      let plan = @stat.plan_statistical_evaluation(
        protocol~,
        alpha~,
        require_significance=req_sig,
        planned_units=units_opt.unwrap_or(6),
        min_required_units=min_req_opt.unwrap_or(default_min),
        warmup_runs~,
        warmup_drop~,
        primary_cases~,
      )
      @stdio.stdout.text.write("\{@json.to_json(plan).stringify(indent=2)}\n")
    }
  }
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
  let min_cov = match find_flag_value(args, "--min-coverage") {
    Some(s) => @string.parse_double(s)
    None => 1.0
  }
  let res = @ingest.ingest_llm_paired_jsonl(
    @fs.read_text(base_path),
    @fs.read_text(cand_path),
    alpha~,
    min_abs_gain=min_abs,
    max_regression=max_reg,
    min_coverage=min_cov,
  )
  @stdio.stdout.text.write("\{@json.to_json(res).stringify(indent=2)}\n")
}

///|
async fn run_sequential_cmd(args : Array[String]) -> Unit {
  let blocks_path = find_flag_value(args, "--blocks")
  let items_path = find_flag_value(args, "--items")
  let mode = match find_flag_value(args, "--mode") {
    Some(s) => s.trim().to_lower().to_owned()
    None => if items_path is Some(_) { "paired_binary" } else { "paired_abba" }
  }
  let alpha = match find_flag_value(args, "--alpha") {
    Some(s) => @string.parse_double(s)
    None => 0.05
  }
  let fut_beta = match find_flag_value(args, "--futility-beta") {
    Some(s) => @string.parse_double(s)
    None => 0.05
  }
  let min_abs = match find_flag_value(args, "--min-abs-gain") {
    Some(s) => @string.parse_double(s)
    None => 0.0
  }
  let res = if mode == "paired_binary" {
    let p = items_path.unwrap_or("")
    if p.is_empty() {
      fail(
        "evalloop sequential --mode paired_binary requires --items <file.json>",
      )
    }
    let items : Array[@stat.PairedBinaryItem] = @json.from_json(
      @json.parse(@fs.read_text(p)),
    )
    let min_items = match find_flag_value(args, "--min-items") {
      Some(s) => @string.parse_int(s)
      None => 20
    }
    @stat.evaluate_sequential_paired_binary(
      items,
      alpha~,
      futility_beta=fut_beta,
      min_abs_gain=min_abs,
      min_items~,
    )
  } else {
    let p = blocks_path.unwrap_or("")
    if p.is_empty() {
      fail(
        "evalloop sequential --mode paired_abba requires --blocks <file.json>",
      )
    }
    let blocks : Array[@stat.InterleavedBlock] = @json.from_json(
      @json.parse(@fs.read_text(p)),
    )
    let direction : @stat.MetricDirection = match
      find_flag_value(args, "--direction") {
      Some("HigherIsBetter") => HigherIsBetter
      _ => LowerIsBetter
    }
    let min_rel = match find_flag_value(args, "--min-rel-gain") {
      Some(s) => @string.parse_double(s)
      None => 0.0
    }
    let null_model : @stat.SequentialNullModel = match
      find_flag_value(args, "--null-model") {
      None => ZeroMedianSign
      Some(s) =>
        match s.trim().to_lower() {
          "zero_median_sign" => ZeroMedianSign
          "symmetric_difference" => SymmetricDifference
          other =>
            fail(
              "invalid --null-model '\{other}'; expected 'zero_median_sign' or 'symmetric_difference'",
            )
        }
    }
    let min_blocks = match find_flag_value(args, "--min-blocks") {
      Some(s) => @string.parse_int(s)
      None => 4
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
  @stdio.stdout.text.write("\{@json.to_json(res).stringify(indent=2)}\n")
}

///|
async fn run_eval_paired_binary_cmd(args : Array[String]) -> Unit {
  let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
  let base_path = find_flag_value(args, "--base").unwrap_or("")
  let cand_path = find_flag_value(args, "--cand").unwrap_or("")
  if run_dir.is_empty() || base_path.is_empty() || cand_path.is_empty() {
    fail(
      "evalloop eval-paired-binary requires --run-dir <dir> --base <base.jsonl> --cand <cand.jsonl>",
    )
  }
  let min_cov = match find_flag_value(args, "--min-coverage") {
    Some(s) => @string.parse_double(s)
    None => 1.0
  }
  let job_id_opt = find_flag_value(args, "--job-id")
  let ref_snap_opt = find_flag_value(args, "--baseline-snapshot-id")
  let env_opt : @ledger.EnvironmentFingerprint? = match
    find_flag_value(args, "--env-file") {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let mech_opt : Map[String, Array[String]]? = match
    find_flag_value(args, "--mechanisms") {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let domain = find_flag_value(args, "--domain").unwrap_or("general")
  let tags = split_csv_arg(find_flag_value(args, "--tags"))
  let parsed = @ingest.ingest_llm_paired_jsonl(
    @fs.read_text(base_path),
    @fs.read_text(cand_path),
    min_coverage=min_cov,
  )
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let ts = next_logical_ts(eng)
    let dec = eng.evaluate_paired_binary(
      parsed.counts,
      job_id?=job_id_opt,
      baseline_snapshot_id?=ref_snap_opt,
      union_items=parsed.union_items,
      missing_in_candidate=parsed.missing_in_candidate,
      missing_in_baseline=parsed.missing_in_baseline,
      min_coverage=min_cov,
      environment?=env_opt,
      observed_mechanisms?=mech_opt,
      timestamp_ms=ts,
    )
    let _ = knowledge.harvest_from_engine(eng, domain~, tags~)
    clear_task_lease(run_dir)
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "final_decision": @json.to_json(dec.final_decision),
      "decision": @json.to_json(dec),
      "status": @json.to_json(eng.status()),
    })
  })
  @stdio.stdout.text.write("\{out.stringify(indent=2)}\n")
}

///|
async fn run_eval_multi_objective_cmd(args : Array[String]) -> Unit {
  let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
  let meas_path = find_flag_value(args, "--measurements").unwrap_or("")
  if run_dir.is_empty() || meas_path.is_empty() {
    fail(
      "evalloop eval-multi-objective requires --run-dir <dir> --measurements <meas.json>",
    )
  }
  let acc : @stat.AccuracyStatus = match
    find_flag_value(args, "--accuracy-status") {
    Some("Passed") => Passed
    Some("Failed") => Failed
    Some("Unverified") | None => Unverified
    Some(other) =>
      fail(
        "invalid --accuracy-status '\{other}'; use Passed, Failed, or Unverified",
      )
  }
  let allow_unv = has_flag(args, "--allow-unverified")
  let job_id_opt = find_flag_value(args, "--job-id")
  let ref_snap_opt = find_flag_value(args, "--baseline-snapshot-id")
  let env_opt : @ledger.EnvironmentFingerprint? = match
    find_flag_value(args, "--env-file") {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let mech_opt : Map[String, Array[String]]? = match
    find_flag_value(args, "--mechanisms") {
    Some(p) => Some(@json.from_json(@json.parse(@fs.read_text(p))))
    None => None
  }
  let domain = find_flag_value(args, "--domain").unwrap_or("general")
  let tags = split_csv_arg(find_flag_value(args, "--tags"))
  let raw_meas_j = @json.parse(@fs.read_text(meas_path))
  let (measurements, embedded_pb) : (
    Array[@stat.MetricMeasurement],
    Array[@stat.PairedBinaryMetricMeasurement],
  ) = match raw_meas_j {
    Object(o) => {
      let ms : Array[@stat.MetricMeasurement] = match o.get("measurements") {
        Some(mj) => @json.from_json(mj)
        None => []
      }
      let pbs : Array[@stat.PairedBinaryMetricMeasurement] = match
        o.get("paired_binary_measurements") {
        Some(pj) => @json.from_json(pj)
        None => []
      }
      (ms, pbs)
    }
    _ => (@json.from_json(raw_meas_j), [])
  }
  let pb_measurements : Array[@stat.PairedBinaryMetricMeasurement] = match
    find_flag_value(args, "--paired-binary") {
    Some(p) => @json.from_json(@json.parse(@fs.read_text(p)))
    None => embedded_pb
  }
  let out = with_run_dir_lock(run_dir, () => {
    let (eng, _, knowledge) = load_run_dir(run_dir)
    let ts = next_logical_ts(eng)
    let dec = eng.evaluate_multi_objective(
      measurements,
      paired_binary_measurements=pb_measurements,
      job_id?=job_id_opt,
      baseline_snapshot_id?=ref_snap_opt,
      accuracy_status=acc,
      allow_unverified=allow_unv,
      environment?=env_opt,
      observed_mechanisms?=mech_opt,
      timestamp_ms=ts,
    )
    let _ = knowledge.harvest_from_engine(eng, domain~, tags~)
    clear_task_lease(run_dir)
    persist_run_dir(run_dir, eng, Some(knowledge))
    Json::object({
      "final_decision": @json.to_json(dec.final_decision),
      "decision": @json.to_json(dec),
      "status": @json.to_json(eng.status()),
    })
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
  let (eng, kb_matches) = match run_dir {
    Some(dir) => {
      let (e, _, knowledge) = load_run_dir(dir)
      let matches = if knowledge.entries.is_empty() {
        []
      } else {
        let st = e.status()
        let first_bn = if st.current_bottlenecks.is_empty() {
          None
        } else {
          Some(st.current_bottlenecks[0])
        }
        let prof : Map[String, Double] = Map([])
        if e.baseline_metric is Some(b) {
          prof["baseline_metric"] = b
        }
        let mut domain = knowledge.entries[knowledge.entries.length() - 1].context.domain
        let mut idx = knowledge.entries.length() - 1
        while idx >= 0 {
          if knowledge.entries[idx].session_id == e.config.session_id {
            domain = knowledge.entries[idx].context.domain
            break
          }
          idx -= 1
        }
        knowledge.query({
          domain,
          track: None,
          bottleneck: first_bn,
          tags: [],
          numeric_profile: prof,
          outcome_filter: None,
          top_k: 5,
        })
      }
      (e, matches)
    }
    None => {
      let cfg : @engine.ExperimentConfig = @json.from_json(
        @json.parse(@fs.read_text(config_path)),
      )
      let (e, _) = @engine.ExperimentEngine::recover_from_wal(
        cfg,
        @fs.read_text(wal_path),
      )
      (e, [])
    }
  }
  let content = match fmt {
    "html" => @report.render_html_report(eng, kb_matches~, theme~)
    "svg" => @report.render_trajectory_svg(eng.status(), theme~)
    _ => @report.render_markdown_report(eng, kb_matches~)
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
    "sequential" => run_sequential_cmd(args)
    "eval-paired-binary" => run_eval_paired_binary_cmd(args)
    "eval-multi-objective" => run_eval_multi_objective_cmd(args)
    "preset" => {
      if args.length() < 3 {
        fail(
          "evalloop preset requires <perf-bench|llm-eval|multi-objective|rag-eval|npu-kernel>",
        )
      }
      let goal_opt : Double? = match find_flag_value(args, "--goal") {
        Some(s) => Some(@string.parse_double(s))
        None => None
      }
      let cfg = build_preset_config(
        args[2],
        find_flag_value(args, "--session-id"),
        find_flag_value(args, "--title"),
        goal_opt,
      )
      @stdio.stdout.text.write("\{@json.to_json(cfg).stringify(indent=2)}\n")
    }
    "ingest" => run_ingest_cmd(args)
    "mcp" => {
      let ttl = match find_flag_value(args, "--lease-ttl-ms") {
        Some(s) => @string.parse_int64(s)
        None => DEFAULT_LEASE_TTL_MS
      }
      run_mcp_stdio(
        find_flag_value(args, "--run-dir"),
        find_flag_value(args, "--wal"),
        find_flag_value(args, "--kb"),
        force_recover=has_flag(args, "--force-recover"),
        lease_ttl_ms=ttl,
      )
    }
    "init" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let cfg_path = find_flag_value(args, "--config").unwrap_or("")
      let preset_opt = find_flag_value(args, "--preset")
      if run_dir.is_empty() || (cfg_path.is_empty() && preset_opt is None) {
        fail(
          "evalloop init requires --run-dir <dir> (--config <config.json> | --preset <perf-bench|llm-eval|multi-objective|rag-eval|npu-kernel>)",
        )
      }
      let cfg : @engine.ExperimentConfig = match preset_opt {
        Some(p) => {
          let goal_opt : Double? = match find_flag_value(args, "--goal") {
            Some(s) => Some(@string.parse_double(s))
            None => None
          }
          build_preset_config(
            p,
            find_flag_value(args, "--session-id"),
            find_flag_value(args, "--title"),
            goal_opt,
          )
        }
        None => @json.from_json(@json.parse(@fs.read_text(cfg_path)))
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
        find_flag_value(args, "--env-file"),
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
      let ttl = match find_flag_value(args, "--lease-ttl-ms") {
        Some(s) => @string.parse_int64(s)
        None => DEFAULT_LEASE_TTL_MS
      }
      run_start_eval_cmd(run_dir, find_flag_value(args, "--job-id"), ttl)
    }
    "heartbeat" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let job_id = find_flag_value(args, "--job-id").unwrap_or("")
      if run_dir.is_empty() || job_id.is_empty() {
        fail(
          "evalloop heartbeat requires --run-dir <dir> --job-id <id> [--lease-ttl-ms N]",
        )
      }
      let ttl_opt : Int64? = match find_flag_value(args, "--lease-ttl-ms") {
        Some(s) => Some(@string.parse_int64(s))
        None => None
      }
      run_heartbeat_cmd(run_dir, job_id, ttl_opt)
    }
    "record-failure" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let job_id = find_flag_value(args, "--job-id").unwrap_or("")
      let stage = find_flag_value(args, "--stage").unwrap_or("")
      let msg = find_flag_value(args, "--message").unwrap_or("")
      if run_dir.is_empty() ||
        @gate.is_blank(job_id) ||
        stage.is_empty() ||
        msg.is_empty() {
        fail(
          "evalloop record-failure requires --run-dir <dir> --job-id <id> --stage <stage> --message <msg>",
        )
      }
      run_record_failure_cmd(run_dir, stage, msg, job_id)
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
        find_flag_value(args, "--baseline-snapshot-id"),
        has_flag(args, "--allow-unverified"),
        find_flag_value(args, "--env-file"),
        find_flag_value(args, "--mechanisms"),
        find_flag_value(args, "--domain").unwrap_or("general"),
        split_csv_arg(find_flag_value(args, "--tags")),
        split_csv_arg(find_flag_value(args, "--new-bottlenecks")),
      )
    }
    "holdout" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      let job_id = find_flag_value(args, "--job-id").unwrap_or("")
      let meas = find_flag_value(args, "--measurements").unwrap_or("")
      if run_dir.is_empty() || job_id.is_empty() || meas.is_empty() {
        fail(
          "evalloop holdout requires --run-dir <dir> --job-id <id> --measurements <holdout_meas.json>",
        )
      }
      run_holdout_cmd(
        run_dir,
        meas,
        job_id,
        find_flag_value(args, "--baseline-snapshot-id"),
        has_flag(args, "--multi-objective"),
        has_flag(args, "--allow-unverified"),
        find_flag_value(args, "--env-file"),
        find_flag_value(args, "--manifest-sha256"),
        find_flag_value(args, "--private-out"),
        find_flag_value(args, "--domain").unwrap_or("general"),
        split_csv_arg(find_flag_value(args, "--tags")),
      )
    }
    "status" => {
      let run_dir = find_flag_value(args, "--run-dir").unwrap_or("")
      if run_dir.is_empty() {
        fail("evalloop status requires --run-dir <dir>")
      }
      run_status_cmd(run_dir)
    }
    "plan" => run_plan_cmd(args)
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
      run_recover_cmd(run_dir, cfg, wal, has_flag(args, "--force-recover"))
    }
    "verify-provenance" => {
      let run_dir = find_flag_value(args, "--run-dir")
      let cfg = find_flag_value(args, "--config").unwrap_or("")
      let wal = find_flag_value(args, "--wal").unwrap_or("")
      if run_dir is None && (cfg.is_empty() || wal.is_empty()) {
        fail(
          "evalloop verify-provenance requires --run-dir <dir> or (--config <f> --wal <f>)",
        )
      }
      run_verify_provenance_cmd(
        run_dir,
        cfg,
        wal,
        find_flag_value(args, "--dataset-sha256"),
        find_flag_value(args, "--evaluator-sha256"),
        find_flag_value(args, "--artifacts-json"),
        has_flag(args, "--require-active"),
      )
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
