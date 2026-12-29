///|
fn make_demo_config(goal? : Double) -> @engine.ExperimentConfig {
  {
    session_id: "sess-demo-01",
    title: "Query Engine Latency Optimization",
    description: "Reduce weighted p95 latency while protecting small-query guard case",
    direction: @stat.MetricDirection::LowerIsBetter,
    goal_metric: goal,
    max_evals: 15,
    max_fix_attempts: 2,
    aba: @stat.AbaConfig::default(
      direction=LowerIsBetter,
      max_drift_ratio=0.05,
      noise_multiplier=2.0,
      min_rel_gain=0.02,
      bootstrap_resamples=200,
    ),
    gate: {
      tracks: [
        { name: "indexing", max_proposals: 5, max_consecutive_failures: 2, },
        { name: "caching", max_proposals: 5, max_consecutive_failures: 2, },
      ],
      global_proposal_budget: 12,
      top_bottlenecks: ["scan_ms", "parse_ms"],
      allowed_files: ["src/planner.mbt", "src/cache.mbt"],
      param_schemas: [
        {
          name: "block_size",
          required: true,
          spec: NumericStep(step=16.0, origin=0.0),
        },
      ],
      strict_params: true,
      permanent_blacklist: [],
    },
    cases: [
      {
        case_id: "hot_join",
        weight: 0.7,
        role: Primary,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "point_lookup",
        weight: 0.3,
        role: Guard,
        max_regression_ratio: 0.02,
      },
    ],
  }
}

///|
fn make_hyp(
  id : String,
  track : String,
  block_size : Double,
  patch : String,
) -> @gate.Hypothesis {
  {
    hypothesis_id: id,
    track,
    title: "Hyp \{id} (\{track}, block=\{block_size})",
    mechanism: "Improves scan locality on hot join path",
    target_metric: "scan_ms",
    cross_bottleneck_reason: None,
    params: { "block_size": Number(block_size) },
    target_files: ["src/planner.mbt"],
    patch_content: patch,
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.03,
      falsify_if: "weighted latency fails to drop > 3% or point_lookup regresses > 2%",
      guard_invariants: ["exact_rows_match"],
    },
  }
}

///|
fn make_aba_cases(
  hot_a : Double,
  hot_b : Double,
  guard_a : Double,
  guard_b : Double,
  acc~ : Bool = true,
  drift_a2~ : Double = 0.0,
) -> Array[@stat.CaseMeasurement] {
  [
    {
      case_id: "hot_join",
      weight: 0.7,
      role: Primary,
      accuracy_passed: acc,
      max_regression_ratio: 0.02,
      a1: [hot_a, hot_a + 0.1, hot_a - 0.1, hot_a + 0.05, hot_a - 0.05],
      b: [hot_b, hot_b + 0.1, hot_b - 0.1, hot_b + 0.05, hot_b - 0.05],
      a2: [
        hot_a + drift_a2,
        hot_a + drift_a2 + 0.1,
        hot_a + drift_a2 - 0.1,
        hot_a + drift_a2 + 0.05,
        hot_a + drift_a2 - 0.05,
      ],
    },
    {
      case_id: "point_lookup",
      weight: 0.3,
      role: Guard,
      accuracy_passed: acc,
      max_regression_ratio: 0.02,
      a1: [
        guard_a,
        guard_a + 0.02,
        guard_a - 0.02,
        guard_a + 0.01,
        guard_a - 0.01,
      ],
      b: [
        guard_b,
        guard_b + 0.02,
        guard_b - 0.02,
        guard_b + 0.01,
        guard_b - 0.01,
      ],
      a2: [
        guard_a,
        guard_a + 0.02,
        guard_a - 0.02,
        guard_a + 0.01,
        guard_a - 0.01,
      ],
    },
  ]
}

///|
test "full engine lifecycle: calibrate -> promote -> fix retry -> track lock -> track switch -> goal reached" {
  let cfg = make_demo_config(goal=72.0)
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=100L)
  // 1. Calibrate baseline: 0.7 * 100 + 0.3 * 40 = 82.0
  let base_metric = eng.calibrate_baseline(
    "baseline-0",
    {
      "hot_join": [100.0, 100.2, 99.8, 100.1, 99.9],
      "point_lookup": [40.0, 40.1, 39.9, 40.0, 40.0],
    },
    ["scan_ms", "parse_ms"],
    timestamp_ms=200L,
  )
  assert_true(base_metric.is_close(82.0))
  // 2. Propose h-1 on indexing -> compile failure -> fix retry -> promote!
  assert_true(
    eng.propose(make_hyp("h-1", "indexing", 32.0, "v1"), timestamp_ms=300L)
    is Admitted(..),
  )
  let _ = eng.start_eval(job_id="j-compile-err", timestamp_ms=310L)
  let fix_phase = eng.record_eval_failure(
    "compile",
    "missing semicolon",
    timestamp_ms=320L,
  )
  assert_true(fix_phase is Fixing(attempts_used=1, ..))
  // Retry evaluation succeeds: hot 100 -> 90, guard 40 -> 40 => weighted 75.0
  let r1 = eng.evaluate_aba(
    make_aba_cases(100.0, 90.0, 40.0, 40.0),
    job_id="j-1",
    timestamp_ms=400L,
  )
  debug_inspect(r1.verdict, content="Promote")
  assert_true(eng.status().best_metric.unwrap().is_close(75.0))
  // 3. Two consecutive failures on indexing lock the track
  assert_true(
    eng.propose(make_hyp("h-2", "indexing", 48.0, "v2"), timestamp_ms=500L)
    is Admitted(..),
  )
  let r2 = eng.evaluate_aba(
    make_aba_cases(90.0, 89.8, 40.0, 40.0),
    timestamp_ms=600L,
  )
  debug_inspect(r2.verdict, content="NoGain")
  assert_true(
    eng.propose(make_hyp("h-3", "indexing", 64.0, "v3"), timestamp_ms=700L)
    is Admitted(..),
  )
  let r3 = eng.evaluate_aba(
    make_aba_cases(90.0, 86.0, 40.0, 43.0),
    timestamp_ms=800L,
  )
  debug_inspect(r3.verdict, content="Regress([\"point_lookup\"])")
  // Indexing is now locked! Attempting h-4 on indexing is rejected
  assert_true(
    eng.propose(make_hyp("h-4", "indexing", 80.0, "v4"), timestamp_ms=900L)
    is Rejected(..),
  )
  // 4. Switch to caching track -> big win drops weighted metric to 0.7*80 + 0.3*38 = 67.4 <= 72.0 -> GoalReached!
  assert_true(
    eng.propose(make_hyp("h-5", "caching", 32.0, "v5"), timestamp_ms=1000L)
    is Admitted(..),
  )
  let r5 = eng.evaluate_aba(
    make_aba_cases(90.0, 80.0, 40.0, 38.0),
    timestamp_ms=1100L,
  )
  debug_inspect(r5.verdict, content="Promote")
  let st_live = eng.status()
  assert_true(st_live.phase is Halted(..))
  debug_inspect(st_live.halt_kind, content="Some(GoalReached)")
  inspect(st_live.phase.semantic_label(), content="GoalReached")
  inspect(st_live.promotions_count, content="2")
  inspect(st_live.rejections_count, content="1")
  inspect(st_live.reversions_count, content="2")
  let diag = @engine.diagnose_session(eng)
  assert_true(diag.wal_integrity_ok)
  assert_eq(diag.drift_incidents, 0)
  // Full WAL replay reproduces exact field-for-field EngineStatus
  let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(outcome, content="Clean")
  assert_eq(replayed.status(), st_live)
}

///|
test "crash recovery handles torn WAL tail and interrupted inflight evaluation safely" {
  let cfg = make_demo_config()
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "baseline-0",
    { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng.propose(
      make_hyp("h-crash", "indexing", 32.0, "patch-c"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let _ = eng.start_eval(job_id="job-inflight", timestamp_ms=4L)
  // Simulate crash mid-flush with an extra partial JSON tail line
  let crashed_wal = eng.export_wal_jsonl() + "{\"seq\":99,\"partial\":"
  let (rec_eng, outcome) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    crashed_wal,
    timestamp_ms=5L,
  )
  assert_true(outcome is HaltedInterruptedEval(job_id="job-inflight", ..))
  assert_true(rec_eng.status().phase is Halted(..))
  // Drift circuit breaker immediately halts session
  let eng2 = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng2.calibrate_baseline(
    "baseline-0",
    { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng2.propose(
      make_hyp("h-drift", "indexing", 32.0, "patch-d"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let rd = eng2.evaluate_aba(
    make_aba_cases(100.0, 90.0, 40.0, 40.0, drift_a2=15.0),
    timestamp_ms=4L,
  )
  debug_inspect(rd.verdict, content="DriftHalt([\"hot_join\"])")
  assert_true(eng2.status().phase is Halted(..))
}
