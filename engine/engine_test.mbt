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
    expected_mechanism: None,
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
      accuracy_status: None,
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
      accuracy_status: None,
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
    job_id="j-compile-err",
    timestamp_ms=320L,
  )
  assert_true(fix_phase is Fixing(attempts_used=1, ..))
  // Retry evaluation succeeds: hot 100 -> 90, guard 40 -> 40 => weighted 75.0
  let r1 = eng.evaluate_aba(
    make_aba_cases(100.0, 90.0, 40.0, 40.0),
    job_id="j-1",
    timestamp_ms=400L,
  )
  debug_inspect(r1.statistical_verdict, content="Promote")
  debug_inspect(r1.contract_outcome, content="Satisfied")
  debug_inspect(r1.final_decision, content="Promote")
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
  debug_inspect(r2.statistical_verdict, content="NoGain")
  assert_true(r2.final_decision is Revert(..))
  assert_true(
    eng.propose(make_hyp("h-3", "indexing", 64.0, "v3"), timestamp_ms=700L)
    is Admitted(..),
  )
  let r3 = eng.evaluate_aba(
    make_aba_cases(90.0, 86.0, 40.0, 43.0),
    timestamp_ms=800L,
  )
  debug_inspect(r3.statistical_verdict, content="Regress([\"point_lookup\"])")
  assert_true(r3.final_decision is Revert(..))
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
  debug_inspect(r5.final_decision, content="Promote")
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
  debug_inspect(rd.statistical_verdict, content="DriftHalt([\"hot_join\"])")
  assert_true(rd.final_decision is DriftHalt(..))
  assert_true(eng2.status().phase is Halted(..))
}

///|
test "P0-1 & P0-5: frozen protocol injection, falsification enforcement, and validate-before-mutate" {
  let cfg = make_demo_config()
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.0, 100.0, 100.0, 100.0],
      "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng.propose(make_hyp("h-adv", "indexing", 32.0, "p1"), timestamp_ms=3L)
    is Admitted(..),
  )
  let evals_before = eng.status().evals_used
  // P0-5: Unknown case rejected BEFORE mutating phase or deducting budget!
  try
    eng.evaluate_aba(
      [
        {
          case_id: "spoofed_case",
          weight: 1.0,
          role: Primary,
          accuracy_passed: true,
          accuracy_status: None,
          max_regression_ratio: 0.9,
          a1: [100.0, 100.0, 100.0],
          b: [50.0, 50.0, 50.0],
          a2: [100.0, 100.0, 100.0],
        },
      ],
      timestamp_ms=4L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected unknown case rejection")
  }
  assert_eq(eng.status().evals_used, evals_before)
  assert_true(eng.status().phase is PendingCandidate(..))
  // P0-5: Duplicate case rejected with ZERO budget deduction!
  let dup_cases = make_aba_cases(100.0, 90.0, 40.0, 40.0)
  dup_cases.push(dup_cases[0])
  try eng.evaluate_aba(dup_cases, timestamp_ms=5L) catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected duplicate ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate case rejection")
  }
  assert_eq(eng.status().evals_used, evals_before)
  assert_true(eng.status().phase is PendingCandidate(..))
  // P0-5: NaN sample fails stat validation BEFORE deducting budget!
  let bad_nan = make_aba_cases(100.0, 90.0, 40.0, 40.0)
  bad_nan[0].b[0] = 0.0 / 0.0
  try eng.evaluate_aba(bad_nan, timestamp_ms=6L) catch {
    @engine.EngineError::StatFailure(_) => ()
    other => fail("expected StatFailure, got \{Repr(other)}")
  } noraise {
    _ => fail("expected NaN rejection")
  }
  assert_eq(eng.status().evals_used, evals_before)
  assert_true(eng.status().phase is PendingCandidate(..))
  // P0-5: Strict job_id binding when already in Evaluating
  let _ = eng.start_eval(job_id="job-real", timestamp_ms=7L)
  let evals_started = eng.status().evals_used
  try
    eng.evaluate_aba(
      make_aba_cases(100.0, 90.0, 40.0, 40.0),
      job_id="job-spoofed",
      timestamp_ms=8L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected job_id ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected mismatched job_id rejection")
  }
  assert_eq(eng.status().evals_used, evals_started)
  assert_true(eng.status().phase is Evaluating(job_id="job-real", ..))
  // P0-2: Omitting job_id while already in Evaluating MUST be rejected!
  try
    eng.evaluate_aba(make_aba_cases(100.0, 90.0, 40.0, 40.0), timestamp_ms=8L)
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("job_id is required"))
    other => fail("expected missing job_id ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected missing job_id rejection in Evaluating")
  }
  assert_eq(eng.status().evals_used, evals_started)
  assert_true(eng.status().phase is Evaluating(job_id="job-real", ..))
  // P0-1: Guard regresses 20% (40 -> 48), agent tries to tamper max_regression_ratio=0.30
  // Engine MUST inject frozen 0.02 guard limit and return Regress + Revert!
  let tampered_guard = make_aba_cases(100.0, 80.0, 40.0, 48.0)
  let tampered_meas : Array[@stat.CaseMeasurement] = [
    { ..tampered_guard[0], weight: 99.0, },
    {
      ..tampered_guard[1],
      weight: 0.001,
      role: Boundary,
      max_regression_ratio: 0.30,
    },
  ]
  let r_tamper = eng.evaluate_aba(
    tampered_meas,
    job_id="job-real",
    timestamp_ms=9L,
  )
  debug_inspect(
    r_tamper.statistical_verdict,
    content="Regress([\"point_lookup\"])",
  )
  assert_true(r_tamper.final_decision is Revert(..))
  inspect(eng.status().promotions_count, content="0")
  inspect(eng.status().reversions_count, content="1")
  // P0-1: Unified three-layer verdict on falsification contract:
  // Hypothesis declares min_expected_rel_gain = 0.05 (+5%), measured gain is ~+3.4%
  // -> statistical_verdict = Promote, contract_outcome = Falsified, final_decision = Revert!
  let ambitious : @gate.Hypothesis = {
    ..make_hyp("h-falsify", "caching", 48.0, "p-falsify"),
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "gain < 5%",
      guard_invariants: ["exact_rows_match"],
    },
  }
  assert_true(eng.propose(ambitious, timestamp_ms=10L) is Admitted(..))
  let r_small = eng.evaluate_aba(
    make_aba_cases(100.0, 96.0, 40.0, 40.0),
    timestamp_ms=11L,
  )
  debug_inspect(r_small.statistical_verdict, content="Promote")
  assert_true(r_small.contract_outcome is Falsified(..))
  assert_true(r_small.final_decision is Revert(..))
  inspect(eng.status().promotions_count, content="0")
  inspect(eng.status().reversions_count, content="2")
  assert_eq(eng.status().trials[1].verdict, "falsified")
  // Verify WAL replay matches live status identically
  let (rep, out) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(out, content="Clean")
  assert_eq(rep.status(), eng.status())
}

///|
test "P0-3: cross-round global environment shift preserves strictly monotonic best_metric" {
  let cfg = make_demo_config()
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.0, 100.0, 100.0, 100.0],
      "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  // Round 1: 82 -> 75 (+8.54%)
  assert_true(
    eng.propose(make_hyp("h-r1", "indexing", 32.0, "v1"), timestamp_ms=3L)
    is Admitted(..),
  )
  let r1 = eng.evaluate_aba(
    make_aba_cases(100.0, 90.0, 40.0, 40.0),
    timestamp_ms=4L,
  )
  debug_inspect(r1.final_decision, content="Promote")
  let best1 = eng.status().best_metric.unwrap()
  let gain1 = eng.status().cumulative_rel_gain.unwrap()
  assert_true(best1.is_close(75.0))
  // Round 2: Host slows down globally by +35% between rounds!
  // Control A is now 121.5 / 54.0 (weighted 101.25 vs previous 75.0),
  // Candidate B is 108.0 / 54.0 (weighted 91.8 -> +9.33% local gain!).
  assert_true(
    eng.propose(make_hyp("h-r2", "caching", 48.0, "v2"), timestamp_ms=5L)
    is Admitted(..),
  )
  let r2 = eng.evaluate_aba(
    make_aba_cases(121.5, 108.0, 54.0, 54.0),
    timestamp_ms=6L,
  )
  debug_inspect(r2.final_decision, content="Promote")
  let st2 = eng.status()
  let best2 = st2.best_metric.unwrap()
  let gain2 = st2.cumulative_rel_gain.unwrap()
  // Effective best MUST strictly drop below 75.0 (75.0 * (91.8 / 101.25) = 68.0)!
  assert_true(best2 < best1)
  assert_true(best2.is_close(68.0, absolute_tolerance=1.0e-6))
  assert_true(gain2 > gain1)
  assert_true(st2.last_env_shift_ratio.unwrap() > 0.30)
  // WAL replay must preserve exact normalized best_metric and shift ratio
  let (rep, out) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(out, content="Clean")
  assert_eq(rep.status(), st2)
}

///|
test "WAL rejects mismatched config and preserves new_bottlenecks on unsettled EvalCompleted recovery" {
  let cfg = make_demo_config()
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.0, 100.0, 100.0, 100.0],
      "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  // Tampered config with relaxed guard limit MUST be rejected against WAL!
  let bad_cfg : @engine.ExperimentConfig = { ..cfg, max_evals: 99, }
  try
    @engine.ExperimentEngine::load_from_wal(bad_cfg, eng.export_wal_jsonl())
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected WAL config fingerprint mismatch")
  }
  // Alpha-spending schedule sums to exact alpha_budget over max_evals - 1 tests
  let mut total_a = 0.0
  for k in 0..<14 {
    total_a += @engine.alpha_for_test(0.05, 15, k)
  }
  assert_true(total_a.is_close(0.05, absolute_tolerance=1.0e-12))
  // Crash between EvalCompleted and PromotionApplied preserves new_bottlenecks!
  assert_true(
    eng.propose(make_hyp("h-bn", "indexing", 32.0, "v-bn"), timestamp_ms=3L)
    is Admitted(..),
  )
  let _ = eng.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    new_bottlenecks=["mem_bw", "l2_miss"],
    timestamp_ms=4L,
  )
  // Drop the final PromotionApplied line from WAL to simulate crash right after EvalCompleted
  let lines : Array[String] = []
  for v in eng.export_wal_jsonl().split("\n") {
    let s = v.trim().to_owned()
    if !s.is_empty() {
      lines.push(s)
    }
  }
  let truncated_sb = StringBuilder()
  for i in 0..<(lines.length() - 1) {
    truncated_sb.write_string(lines[i])
    truncated_sb.write_char('\n')
  }
  let (rec, out) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    truncated_sb.to_string(),
    timestamp_ms=5L,
  )
  debug_inspect(
    out,
    content="SettledCompletedEval(job_id=\"job-1\", verdict=\"promoted\")",
  )
  assert_eq(rec.status().current_bottlenecks, ["mem_bw", "l2_miss"])
}

///|
test "v0.4: direction consistency, GoalReachedNormalized, two-stage confirmation & native evaluate_abba" {
  // 1. Mismatched direction between ExperimentConfig and AbaConfig MUST fail validation!
  let bad_dir_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    direction: HigherIsBetter,
  }
  try @engine.ExperimentEngine::new(bad_dir_cfg) catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("direction must match"))
    other => fail("expected direction ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected direction mismatch rejection")
  }
  // 2. GoalReachedNormalized when normalized effective metric crosses goal while raw metric did not!
  let norm_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(goal=95.0),
    cases: [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let eng_n = @engine.ExperimentEngine::new(norm_cfg, timestamp_ms=1L)
  let _ = eng_n.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_n.propose(make_hyp("h-norm", "indexing", 32.0, "pn"), timestamp_ms=3L)
    is Admitted(..),
  )
  // Host drifted +20% (120 -> 110): local gain 8.33%, effective best = 91.67 <= 95, raw = 110 > 95!
  let rn = eng_n.evaluate_aba(
    [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [120.0, 120.1, 119.9, 120.0, 120.0],
        b: [110.0, 110.1, 109.9, 110.0, 110.0],
        a2: [120.0, 120.1, 119.9, 120.0, 120.0],
      },
    ],
    timestamp_ms=4L,
  )
  debug_inspect(rn.final_decision, content="Promote")
  debug_inspect(eng_n.status().halt_kind, content="Some(GoalReachedNormalized)")
  inspect(
    eng_n.status().phase.semantic_label(),
    content="GoalReachedNormalized",
  )
  // 3. Two-stage independent confirmation (require_confirmation_run = Some(true))
  let conf_cfg : @engine.ExperimentConfig = {
    ..norm_cfg,
    goal_metric: None,
    require_confirmation_run: Some(true),
  }
  let eng_c = @engine.ExperimentEngine::new(conf_cfg, timestamp_ms=1L)
  let _ = eng_c.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_c.propose(make_hyp("h-conf", "indexing", 32.0, "pc"), timestamp_ms=3L)
    is Admitted(..),
  )
  let blocks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 90.0, },
    { block_id: 2, order: "BA", baseline_value: 101.1, candidate_value: 91.0, },
    { block_id: 3, order: "BA", baseline_value: 102.2, candidate_value: 92.0, },
    { block_id: 4, order: "AB", baseline_value: 103.3, candidate_value: 93.0, },
    { block_id: 5, order: "AB", baseline_value: 104.4, candidate_value: 94.0, },
    { block_id: 6, order: "BA", baseline_value: 105.5, candidate_value: 95.0, },
  ]
  // Pass 1 -> PendingConfirmation (not promoted yet!)
  let c1 = eng_c.evaluate_abba(blocks, accuracy_status=Passed, timestamp_ms=4L)
  debug_inspect(c1.final_decision, content="PendingConfirmation")
  assert_true(eng_c.status().phase is AwaitingConfirmation(..))
  inspect(eng_c.status().promotions_count, content="0")
  let (rep_mid, out_mid) = @engine.ExperimentEngine::recover_from_wal(
    conf_cfg,
    eng_c.export_wal_jsonl(),
  )
  debug_inspect(out_mid, content="Clean")
  assert_eq(rep_mid.status(), eng_c.status())
  // P0-3: Anonymous re-submission in AwaitingConfirmation MUST be rejected!
  try
    eng_c.evaluate_abba(blocks, accuracy_status=Passed, timestamp_ms=5L)
  catch {
    @engine.EngineError::InvalidPhase(..) => ()
    other =>
      fail(
        "expected InvalidPhase on anonymous confirmation resubmit, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected anonymous confirmation re-submission to be rejected")
  }
  inspect(eng_c.status().promotions_count, content="0")
  // Pass 2 -> explicit start_eval() issues fresh confirmation job_id -> Promoted!
  let conf_jid = eng_c.start_eval(timestamp_ms=5L)
  let c2 = eng_c.evaluate_abba(
    blocks,
    job_id=conf_jid,
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  debug_inspect(c2.final_decision, content="Promote")
  inspect(eng_c.status().promotions_count, content="1")
  let (rep_done, out_done) = @engine.ExperimentEngine::recover_from_wal(
    conf_cfg,
    eng_c.export_wal_jsonl(),
  )
  debug_inspect(out_done, content="Clean")
  assert_eq(rep_done.status(), eng_c.status())
  // 4. Native ABBA blocks Unverified accuracy by default (allow_unverified=false)
  assert_true(
    eng_c.propose(make_hyp("h-unv", "caching", 48.0, "pu"), timestamp_ms=7L)
    is Admitted(..),
  )
  let c_unv = eng_c.evaluate_abba(
    blocks,
    accuracy_status=Unverified,
    timestamp_ms=8L,
  )
  debug_inspect(
    c_unv.statistical_verdict,
    content="UnverifiedAccuracy([\"main\"])",
  )
  assert_true(c_unv.final_decision is Revert(..))
  inspect(eng_c.status().promotions_count, content="1")
}

///|
test "P0-1: evaluate_abba strictly rejects multi-case and non-Primary suites with zero budget charge" {
  // Multi-case Primary(70%) + Guard(30%) session (baseline weighted=82.0, goal=70.0)
  let cfg = make_demo_config(goal=70.0)
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.0, 100.0, 100.0, 100.0],
      "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng.propose(make_hyp("h-bypass", "indexing", 32.0, "p1"), timestamp_ms=3L)
    is Admitted(..),
  )
  let blocks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 70.0, },
    { block_id: 2, order: "BA", baseline_value: 100.1, candidate_value: 70.0, },
    { block_id: 3, order: "BA", baseline_value: 100.2, candidate_value: 70.0, },
    { block_id: 4, order: "AB", baseline_value: 100.3, candidate_value: 70.0, },
    { block_id: 5, order: "AB", baseline_value: 100.4, candidate_value: 70.0, },
    { block_id: 6, order: "BA", baseline_value: 100.5, candidate_value: 70.0, },
  ]
  let evals_before = eng.status().evals_used
  let wal_before = eng.status().wal_entries
  // Passing only Primary case_id must fail with ConfigMismatch and zero cost
  try
    eng.evaluate_abba(
      blocks,
      case_id="hot_join",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("evaluate_aba"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected multi-case Primary-only evaluate_abba rejection")
  }
  inspect(eng.status().evals_used, content="\{evals_before}")
  inspect(eng.status().wal_entries, content="\{wal_before}")
  // Passing only Guard case_id must also fail with ConfigMismatch and zero cost
  try
    eng.evaluate_abba(
      blocks,
      case_id="point_lookup",
      accuracy_status=Passed,
      timestamp_ms=5L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("evaluate_aba"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected multi-case Guard-only evaluate_abba rejection")
  }
  inspect(eng.status().evals_used, content="\{evals_before}")
  inspect(eng.status().wal_entries, content="\{wal_before}")
  // Single non-Primary (Guard-only) session must also be rejected
  let guard_only_cfg : @engine.ExperimentConfig = {
    ..cfg,
    goal_metric: None,
    cases: [
      {
        case_id: "guard_only",
        weight: 1.0,
        role: Guard,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let eng_g = @engine.ExperimentEngine::new(guard_only_cfg, timestamp_ms=1L)
  let _ = eng_g.calibrate_baseline(
    "base-0",
    { "guard_only": [40.0, 40.0, 40.0, 40.0, 40.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_g.propose(make_hyp("h-g", "indexing", 32.0, "pg"), timestamp_ms=3L)
    is Admitted(..),
  )
  try
    eng_g.evaluate_abba(blocks, accuracy_status=Passed, timestamp_ms=4L)
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("Primary"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected non-Primary evaluate_abba rejection")
  }
  inspect(eng_g.status().evals_used, content="1")
}

///|
test "P0-2 & P1-1: confirmation run rejects replayed job_id, promotes with fresh job_id, and record_eval_failure binds job_id" {
  let base_cfg = make_demo_config()
  let conf_cfg : @engine.ExperimentConfig = {
    ..base_cfg,
    cases: [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
    require_confirmation_run: Some(true),
  }
  let eng = @engine.ExperimentEngine::new(conf_cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng.propose(make_hyp("h-replay", "indexing", 32.0, "pr"), timestamp_ms=3L)
    is Admitted(..),
  )
  let blocks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 88.0, },
    { block_id: 2, order: "BA", baseline_value: 100.5, candidate_value: 88.5, },
    { block_id: 3, order: "BA", baseline_value: 101.0, candidate_value: 89.0, },
    { block_id: 4, order: "AB", baseline_value: 101.5, candidate_value: 89.5, },
    { block_id: 5, order: "AB", baseline_value: 102.0, candidate_value: 90.0, },
    { block_id: 6, order: "BA", baseline_value: 102.5, candidate_value: 90.5, },
  ]
  // Pass 1 with job_id="trial1" -> PendingConfirmation
  let d1 = eng.evaluate_abba(
    blocks,
    job_id="trial1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(d1.final_decision, content="PendingConfirmation")
  assert_true(eng.completed_job_ids.contains("trial1"))
  let evals_after_1 = eng.status().evals_used
  // P0-3: Omitting job_id OR calling evaluate_abba directly in AwaitingConfirmation
  // without explicit start_eval() MUST be rejected with zero budget charge!
  try eng.evaluate_abba(blocks, accuracy_status=Passed, timestamp_ms=5L) catch {
    @engine.EngineError::InvalidPhase(..) => ()
    other =>
      fail(
        "expected InvalidPhase on omitted-job_id confirmation resubmit, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected omitted-job_id confirmation rejection")
  }
  // Replay Pass 2 with SAME job_id="trial1" -> MUST also be rejected!
  try
    eng.evaluate_abba(
      blocks,
      job_id="trial1",
      accuracy_status=Passed,
      timestamp_ms=5L,
    )
  catch {
    @engine.EngineError::InvalidPhase(..)
    | @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail(
        "expected InvalidPhase/ConfigMismatch on replayed job_id, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected replayed job_id='trial1' rejection")
  }
  try eng.start_eval(job_id="trial1", timestamp_ms=5L) catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("trial1"))
    other =>
      fail("expected ConfigMismatch on start_eval replay, got \{Repr(other)}")
  } noraise {
    _ => fail("expected start_eval replayed job_id='trial1' rejection")
  }
  inspect(eng.status().evals_used, content="\{evals_after_1}")
  inspect(eng.status().promotions_count, content="0")
  // Explicit start_eval with fresh job_id="trial2" -> evaluate_abba with job_id="trial2" -> Promoted!
  let conf_id = eng.start_eval(job_id="trial2", timestamp_ms=5L)
  inspect(conf_id, content="trial2")
  let d2 = eng.evaluate_abba(
    blocks,
    job_id="trial2",
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  debug_inspect(d2.final_decision, content="Promote")
  inspect(eng.status().promotions_count, content="1")
  assert_true(eng.completed_job_ids.contains("trial2"))
  // Verify WAL replay reconstructs completed_job_ids identically
  let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
    conf_cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(outcome, content="Clean")
  assert_eq(replayed.status(), eng.status())
  assert_eq(replayed.completed_job_ids, eng.completed_job_ids)
  // P1-1: record_eval_failure rejects omitted AND stale/mismatched job_id without hurting active job
  assert_true(
    eng.propose(make_hyp("h-failbind", "caching", 48.0, "pf"), timestamp_ms=7L)
    is Admitted(..),
  )
  let active = eng.start_eval(job_id="live-job-3", timestamp_ms=8L)
  inspect(active, content="live-job-3")
  try eng.record_eval_failure("compile", "missing id", timestamp_ms=9L) catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("job_id is required"))
    other =>
      fail(
        "expected ConfigMismatch when job_id omitted on record_eval_failure, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected omitted job_id rejection on record_eval_failure")
  }
  try
    eng.record_eval_failure(
      "compile",
      "stale error",
      job_id="stale-job-0",
      timestamp_ms=9L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("live-job-3"))
    other =>
      fail(
        "expected ConfigMismatch on stale failure job_id, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected stale record_eval_failure rejection")
  }
  assert_true(eng.status().phase is Evaluating(job_id="live-job-3", ..))
  // Matching job_id succeeds and marks live-job-3 as completed (cannot be reused!)
  let ph = eng.record_eval_failure(
    "compile",
    "real compile err",
    job_id="live-job-3",
    timestamp_ms=10L,
  )
  assert_true(ph is Fixing(..))
  assert_true(eng.completed_job_ids.contains("live-job-3"))
  try eng.start_eval(job_id="live-job-3", timestamp_ms=11L) catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail("expected reuse rejection after EvalFailed, got \{Repr(other)}")
  } noraise {
    _ => fail("expected failed job_id reuse rejection")
  }
  let (rep2, out2) = @engine.ExperimentEngine::recover_from_wal(
    conf_cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(out2, content="Clean")
  assert_eq(rep2.completed_job_ids, eng.completed_job_ids)
}

///|
test "v0.4.1 P0-2, P1-1 & P1-2: evaluate_abba defaults to Unverified, enforces min_abs_gain, and plan_evaluation flags unreachable blocks" {
  let base_cfg = make_demo_config(goal=70.0)
  let single_cfg : @engine.ExperimentConfig = {
    ..base_cfg,
    session_id: "v041-abba-parity",
    max_evals: 10,
    max_fix_attempts: 0,
    aba: @stat.AbaConfig::default(
      min_abs_gain=20.0,
      min_rel_gain=0.02,
      alpha=0.05,
      require_significance=true,
      bootstrap_resamples=200,
    ),
    cases: [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let eng = @engine.ExperimentEngine::new(single_cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.1, 99.9, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  // P1-3: In Ready phase (no active candidate yet), statistically_feasible can be true
  // but can_start_new_job=false & ready_to_run=false!
  let plan_ready_phase = eng.plan_evaluation(
    protocol="abba",
    planned_units=10,
    accuracy_configured=true,
  )
  inspect(plan_ready_phase.statistically_feasible, content="true")
  inspect(plan_ready_phase.can_start_new_job, content="false")
  inspect(plan_ready_phase.can_settle_active_job, content="false")
  inspect(plan_ready_phase.ready_to_run, content="false")
  // P0-2: Omitting accuracy_status in direct MoonBit library call MUST default to Unverified -> Revert (matching MCP)!
  assert_true(
    eng.propose(
      make_hyp("h-omit-acc", "indexing", 32.0, "p_omit"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  // P1-2: Now in PendingCandidate, max_evals=10 & alpha=0.05 -> alpha_1 ~ 0.01155 -> 6 blocks UNREACHABLE, 10 blocks ready!
  let plan6 = eng.plan_evaluation(protocol="abba", planned_units=6)
  inspect(plan6.statistically_feasible, content="false")
  inspect(plan6.ready_to_run, content="false")
  inspect(plan6.stat_plan.significance_reachable, content="false")
  inspect(plan6.stat_plan.min_reachable_units, content="8")
  inspect(plan6.stat_plan.recommended_units, content="10")
  let plan10 = eng.plan_evaluation(
    protocol="abba",
    planned_units=10,
    accuracy_configured=true,
  )
  inspect(plan10.statistically_feasible, content="true")
  inspect(plan10.can_start_new_job, content="true")
  inspect(plan10.ready_to_run, content="true")
  inspect(plan10.stat_plan.significance_reachable, content="true")
  let big_blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<10 {
    big_blocks.push({
      block_id: i + 1,
      order: if i % 4 == 1 || i % 4 == 2 {
        "BA"
      } else {
        "AB"
      },
      baseline_value: 100.0 + i.to_double() * 0.05,
      candidate_value: 60.0 + i.to_double() * 0.05,
    })
  }
  let d_omit = eng.evaluate_abba(big_blocks, timestamp_ms=4L)
  debug_inspect(d_omit.accuracy_status, content="Unverified")
  debug_inspect(
    d_omit.statistical_verdict,
    content="UnverifiedAccuracy([\"main\"])",
  )
  assert_true(d_omit.final_decision is Revert(..))
  inspect(eng.status().promotions_count, content="0")
  // P1-1: Explicit accuracy_status=Passed with +9.55 ms gain (< min_abs_gain=20.0) MUST be NoGain -> Revert!
  assert_true(
    eng.propose(
      make_hyp("h-small-abs", "caching", 48.0, "p_abs"),
      timestamp_ms=5L,
    )
    is Admitted(..),
  )
  let small_abs_blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<10 {
    small_abs_blocks.push({
      block_id: i + 1,
      order: if i % 4 == 1 || i % 4 == 2 {
        "BA"
      } else {
        "AB"
      },
      baseline_value: 100.0 + i.to_double() * 0.05,
      candidate_value: 90.45 + i.to_double() * 0.05,
    })
  }
  let d_abs = eng.evaluate_abba(
    small_abs_blocks,
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  debug_inspect(d_abs.statistical_verdict, content="NoGain")
  assert_true(d_abs.final_decision is Revert(..))
  inspect(eng.status().promotions_count, content="0")
  // P1-1 & P1-3: Session with warmup_drop=2 and max_evals=2 (1 cal + 1 last reserved job)
  let tight_cfg : @engine.ExperimentConfig = {
    ..single_cfg,
    session_id: "v041-last-slot",
    max_evals: 2,
    aba: {
      ..@stat.AbaConfig::default(
        min_rel_gain=0.02,
        alpha=0.05,
        require_significance=true,
        bootstrap_resamples=100,
      ),
      warmup_drop: Some(2),
      min_samples_per_window: Some(3),
    },
  }
  let eng_t = @engine.ExperimentEngine::new(tight_cfg, timestamp_ms=1L)
  let _ = eng_t.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_t.propose(
      make_hyp("h-last", "indexing", 32.0, "p_last"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  // P1-1: 4 raw samples with warmup_drop=2 leaves only 2 effective (< 3) -> NOT feasible!
  let p_drop = eng_t.plan_evaluation(
    protocol="aba",
    planned_units=4,
    warmup_runs=1,
    accuracy_configured=true,
  )
  inspect(p_drop.stat_plan.effective_units, content="2")
  inspect(p_drop.stat_plan.estimated_command_runs, content="14")
  inspect(p_drop.statistically_feasible, content="false")
  inspect(p_drop.ready_to_run, content="false")
  // Reserve the final evaluation slot (evals_remaining becomes 0!) -> can_settle_active_job=true!
  let _ = eng_t.start_eval(job_id="final-job", timestamp_ms=4L)
  inspect(eng_t.status().evals_remaining, content="0")
  let p_active = eng_t.plan_evaluation(
    protocol="aba",
    planned_units=6,
    warmup_runs=1,
    accuracy_configured=true,
  )
  inspect(p_active.can_start_new_job, content="false")
  inspect(p_active.can_settle_active_job, content="true")
  inspect(p_active.budget_available, content="true")
  inspect(p_active.statistically_feasible, content="true")
  inspect(p_active.ready_to_run, content="true")
  // Multi-Primary Holm-Bonferroni & frozen min_samples_per_window=7 enforcement
  let ppp_cfg : @engine.ExperimentConfig = {
    ..single_cfg,
    session_id: "v041-ppp-holm",
    max_evals: 10,
    aba: @stat.AbaConfig::default(
      min_rel_gain=0.02,
      alpha=0.05,
      require_significance=true,
      bootstrap_resamples=100,
    ),
    cases: [
      { case_id: "p1", weight: 1.0, role: Primary, max_regression_ratio: 0.02, },
      { case_id: "p2", weight: 1.0, role: Primary, max_regression_ratio: 0.02, },
      { case_id: "p3", weight: 1.0, role: Primary, max_regression_ratio: 0.02, },
    ],
  }
  let eng_ppp = @engine.ExperimentEngine::new(ppp_cfg, timestamp_ms=1L)
  let _ = eng_ppp.calibrate_baseline(
    "base-0",
    {
      "p1": [100.0, 100.0, 100.0, 100.0],
      "p2": [100.0, 100.0, 100.0, 100.0],
      "p3": [100.0, 100.0, 100.0, 100.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_ppp.propose(
      make_hyp("h-ppp", "indexing", 32.0, "p_ppp"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let plan_ppp4 = eng_ppp.plan_evaluation(protocol="aba", planned_units=4)
  inspect(plan_ppp4.primary_cases_count, content="3")
  inspect(plan_ppp4.statistically_feasible, content="false")
  inspect(plan_ppp4.stat_plan.min_reachable_units, content="5")
  let plan_ppp5 = eng_ppp.plan_evaluation(protocol="aba", planned_units=5)
  inspect(plan_ppp5.statistically_feasible, content="true")
  // Frozen min_samples_per_window=7 cannot be relaxed by caller min_required_units=3
  let frz_cfg : @engine.ExperimentConfig = {
    ..single_cfg,
    session_id: "v041-frozen-min7",
    aba: {
      ..@stat.AbaConfig::default(
        min_rel_gain=0.02,
        alpha=0.05,
        require_significance=true,
        bootstrap_resamples=100,
      ),
      min_samples_per_window: Some(7),
    },
  }
  let eng_frz = @engine.ExperimentEngine::new(frz_cfg, timestamp_ms=1L)
  let _ = eng_frz.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0, 100.0, 100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_frz.propose(
      make_hyp("h-frz", "indexing", 32.0, "p_frz"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let p_frz_def = eng_frz.plan_evaluation(protocol="aba")
  inspect(p_frz_def.stat_plan.planned_units, content="7")
  inspect(p_frz_def.stat_plan.min_required_units, content="7")
  inspect(p_frz_def.ready_to_run, content="true")
  let p_frz_exp = eng_frz.plan_evaluation(
    protocol="aba",
    planned_units=6,
    min_required_units=3,
  )
  inspect(p_frz_exp.stat_plan.min_required_units, content="7")
  inspect(p_frz_exp.statistically_feasible, content="false")
  inspect(p_frz_exp.ready_to_run, content="false")
  // Exact tie-aware permutation DP closes coarse-timer planner/engine mismatch:
  // P3-tied (1 Primary, k=3) and PPP4-tied (3 Primaries, k=4) MUST Revert;
  // PPP5-tied (3 Primaries, k=5) MUST Promote!
  let tied_p3 = @engine.ExperimentEngine::new(
    {
      ..single_cfg,
      session_id: "v041-p3-tied",
      max_evals: 10,
      aba: @stat.AbaConfig::default(
        min_rel_gain=0.02,
        alpha=0.05,
        require_significance=true,
        bootstrap_resamples=100,
      ),
    },
    timestamp_ms=1L,
  )
  let _ = tied_p3.calibrate_baseline(
    "base-0",
    { "main": [100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    tied_p3.propose(
      make_hyp("h-p3-tied", "indexing", 32.0, "p3_tied"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  inspect(
    tied_p3.plan_evaluation(protocol="aba", planned_units=3).statistically_feasible,
    content="false",
  )
  let d_p3 = tied_p3.evaluate_aba(
    [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        a1: [100.0, 100.0, 100.0],
        b: [80.0, 80.0, 80.0],
        a2: [100.0, 100.0, 100.0],
        max_regression_ratio: 0.02,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
      },
    ],
    new_bottlenecks=["scan_ms"],
    timestamp_ms=4L,
  )
  assert_true(d_p3.final_decision is Revert(..))
  // PPP4-tied -> Revert (Holm 3 * 2/495 = 0.012121 >= 0.011550)
  let tied_ppp4 = @engine.ExperimentEngine::new(
    { ..ppp_cfg, session_id: "v041-ppp4-tied", },
    timestamp_ms=1L,
  )
  let _ = tied_ppp4.calibrate_baseline(
    "base-0",
    {
      "p1": [100.0, 100.0, 100.0, 100.0],
      "p2": [100.0, 100.0, 100.0, 100.0],
      "p3": [100.0, 100.0, 100.0, 100.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    tied_ppp4.propose(
      make_hyp("h-ppp4-tied", "indexing", 32.0, "ppp4_tied"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let mk_tied_cases = (k : Int32) => {
    ["p1", "p2", "p3"].map(cid => @stat.CaseMeasurement::{
      case_id: cid,
      weight: 1.0,
      role: Primary,
      a1: Array::make(k, 100.0),
      b: Array::make(k, 80.0),
      a2: Array::make(k, 100.0),
      max_regression_ratio: 0.02,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
    })
  }
  let d_ppp4 = tied_ppp4.evaluate_aba(
    mk_tied_cases(4),
    new_bottlenecks=["scan_ms"],
    timestamp_ms=4L,
  )
  assert_true(d_ppp4.final_decision is Revert(..))
  // PPP5-tied -> Promote (Holm 3 * 2/3003 = 0.001998 < 0.011550)
  let tied_ppp5 = @engine.ExperimentEngine::new(
    { ..ppp_cfg, session_id: "v041-ppp5-tied", },
    timestamp_ms=1L,
  )
  let _ = tied_ppp5.calibrate_baseline(
    "base-0",
    {
      "p1": [100.0, 100.0, 100.0, 100.0, 100.0],
      "p2": [100.0, 100.0, 100.0, 100.0, 100.0],
      "p3": [100.0, 100.0, 100.0, 100.0, 100.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    tied_ppp5.propose(
      make_hyp("h-ppp5-tied", "indexing", 32.0, "ppp5_tied"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let d_ppp5 = tied_ppp5.evaluate_aba(
    mk_tied_cases(5),
    new_bottlenecks=["scan_ms"],
    timestamp_ms=4L,
  )
  assert_true(d_ppp5.final_decision is Promote)
}

///|
test "v0.5.0: min_guard_weight_fraction rejects starved Guard suites" {
  let bad_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v05-guard-starved",
    min_guard_weight_fraction: Some(0.4),
  }
  // Demo config has Guard share 0.3 / 1.0 = 0.3 < 0.4
  try @engine.ExperimentEngine::new(bad_cfg) catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("min_guard_weight_fraction"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected starved Guard rejection")
  }
  let ok_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v05-guard-ok",
    min_guard_weight_fraction: Some(0.3),
  }
  let eng = @engine.ExperimentEngine::new(ok_cfg)
  inspect(eng.status().promotions_count, content="0")
}

///|
test "v0.5.0: leak-free Holdout Gate lifecycle, zero leakage, bounded retests, and WAL parity" {
  let mk_holdout_case = (
    cid : String,
    a : Double,
    b : Double,
    drift_a2 : Double,
    acc : @stat.AccuracyStatus,
  ) => {
    (
      {
        case_id: cid,
        weight: 1.0,
        role: Primary,
        accuracy_passed: acc is @stat.AccuracyStatus::Passed,
        accuracy_status: Some(acc),
        max_regression_ratio: 0.02,
        a1: [a, a + 0.05, a - 0.05, a, a + 0.02],
        b: [b, b + 0.05, b - 0.05, b, b + 0.02],
        a2: [
          a + drift_a2,
          a + drift_a2 + 0.05,
          a + drift_a2 - 0.05,
          a + drift_a2,
          a + drift_a2 + 0.02,
        ],
      } : @stat.CaseMeasurement)
  }
  let secret_suite = [
    mk_holdout_case(
      "TOP_SECRET_SHAPE_9991",
      40.0,
      36.0,
      0.0,
      @stat.AccuracyStatus::Passed,
    ),
    mk_holdout_case(
      "TOP_SECRET_SHAPE_9992",
      55.0,
      50.0,
      0.0,
      @stat.AccuracyStatus::Passed,
    ),
  ]
  let expected_hash = @engine.compute_holdout_suite_hash(secret_suite)
  let base_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v05-holdout-pass",
    scoring_mode: Some(GeometricMean),
    holdout: Some({
      enabled: true,
      suite_hash: Some(expected_hash),
      manifest_sha256: None,
      min_cases: 2,
      max_case_regression_ratio: 0.02,
      max_aggregate_regression_ratio: 0.01,
      max_tail_regression_ratio: 0.08,
      scoring_mode: Some(GeometricMean),
      max_retests: 1,
    }),
  }
  // 1. Happy path: Dev passes -> AwaitingHoldout -> Holdout Pass -> Promote + zero leakage + WAL parity
  let eng = @engine.ExperimentEngine::new(base_cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
      "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng.propose(make_hyp("h-ho-1", "indexing", 16.0, "ho1"), timestamp_ms=3L)
    is Admitted(..),
  )
  let dev_res = eng.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    timestamp_ms=4L,
  )
  debug_inspect(dev_res.final_decision, content="PendingHoldout")
  assert_eq(eng.status().awaiting_holdout, Some(true))
  inspect(eng.status().promotions_count, content="0")
  let ho_pass = eng.evaluate_holdout(
    secret_suite,
    job_id="ho-job-1",
    timestamp_ms=5L,
  )
  debug_inspect(ho_pass.verdict, content="Pass")
  debug_inspect(ho_pass.final_decision, content="Promote")
  inspect(eng.status().promotions_count, content="1")
  assert_eq(eng.status().awaiting_holdout, None)
  // Replayed job_id rejected cleanly
  assert_true(
    @json.to_json(ho_pass).stringify().contains("TOP_SECRET_SHAPE_9991") ==
    false,
  )
  let wal = eng.export_wal_jsonl()
  assert_true(!wal.contains("TOP_SECRET_SHAPE_9991"))
  assert_true(!wal.contains("TOP_SECRET_SHAPE_9992"))
  assert_true(!wal.contains("55.0"))
  let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
    base_cfg, wal,
  )
  debug_inspect(outcome, content="Clean")
  assert_eq(replayed.status(), eng.status())
  // 2. Retest escalation -> Reject after max_retests=1, plus zero leakage on rejection
  let eng_rt = @engine.ExperimentEngine::new(
    { ..base_cfg, session_id: "v05-holdout-retest", },
    timestamp_ms=1L,
  )
  let _ = eng_rt.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
      "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_rt.propose(
      make_hyp("h-ho-rt", "indexing", 32.0, "hort"),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let _ = eng_rt.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    timestamp_ms=4L,
  )
  let drifted_secret = [
    mk_holdout_case(
      "TOP_SECRET_SHAPE_9991",
      40.0,
      36.0,
      10.0,
      @stat.AccuracyStatus::Passed,
    ),
    mk_holdout_case(
      "TOP_SECRET_SHAPE_9992",
      55.0,
      50.0,
      0.0,
      @stat.AccuracyStatus::Passed,
    ),
  ]
  let rt1 = eng_rt.evaluate_holdout(
    drifted_secret,
    job_id="ho-rt-1",
    timestamp_ms=5L,
  )
  debug_inspect(rt1.verdict, content="Retest")
  debug_inspect(rt1.category, content="ControlDrift")
  inspect(rt1.retests_used, content="1")
  // Re-using settled ho-rt-1 must raise ConfigMismatch
  try
    eng_rt.evaluate_holdout(drifted_secret, job_id="ho-rt-1", timestamp_ms=6L)
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("already been settled"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate holdout job_id rejection")
  }
  let rt2 = eng_rt.evaluate_holdout(
    drifted_secret,
    job_id="ho-rt-2",
    timestamp_ms=7L,
  )
  debug_inspect(rt2.verdict, content="Reject")
  debug_inspect(
    rt2.final_decision,
    content="Revert(reason=\"Holdout rejected (ControlDrift, 2 private cases, retests=1).\")",
  )
  assert_true(!eng_rt.export_wal_jsonl().contains("TOP_SECRET_SHAPE_9991"))
  let (rep_rt, _) = @engine.ExperimentEngine::recover_from_wal(
    { ..base_cfg, session_id: "v05-holdout-retest", },
    eng_rt.export_wal_jsonl(),
  )
  assert_eq(rep_rt.status(), eng_rt.status())
  // 3. Dev/Holdout overlap, SuiteHashMismatch, CaseRegression, TailRegression, AggregateRegression
  let check_reject_cat = (
    sid : String,
    hp : @engine.HoldoutPolicy,
    hcases : Array[@stat.CaseMeasurement],
    want : @ledger.HoldoutCategory,
  ) => {
    let c : @engine.ExperimentConfig = {
      ..base_cfg,
      session_id: sid,
      holdout: Some(hp),
    }
    let e = @engine.ExperimentEngine::new(c, timestamp_ms=1L)
    let _ = e.calibrate_baseline(
      "base-0",
      {
        "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
        "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
      },
      ["scan_ms"],
      timestamp_ms=2L,
    )
    assert_true(
      e.propose(make_hyp("h-\{sid}", "indexing", 48.0, sid), timestamp_ms=3L)
      is Admitted(..),
    )
    let _ = e.evaluate_aba(
      make_aba_cases(100.0, 88.0, 40.0, 40.0),
      timestamp_ms=4L,
    )
    let r = e.evaluate_holdout(hcases, job_id="j-\{sid}", timestamp_ms=5L)
    debug_inspect(r.verdict, content="Reject")
    assert_eq(r.category, want)
    assert_true(!e.export_wal_jsonl().contains("SECRET_BAD"))
  }
  let base_hp = base_cfg.holdout.unwrap()
  check_reject_cat(
    "ov",
    { ..base_hp, suite_hash: None, },
    [
      mk_holdout_case("hot_join", 40.0, 36.0, 0.0, @stat.AccuracyStatus::Passed),
      mk_holdout_case(
        "SECRET_BAD",
        50.0,
        45.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
    ],
    DevHoldoutOverlap,
  )
  check_reject_cat(
    "sh",
    { ..base_hp, suite_hash: Some("0000deadbeef"), },
    [
      mk_holdout_case(
        "SECRET_BAD",
        40.0,
        36.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
      mk_holdout_case(
        "SECRET_BAD_2",
        50.0,
        45.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
    ],
    SuiteHashMismatch,
  )
  check_reject_cat(
    "cr",
    { ..base_hp, suite_hash: None, },
    [
      mk_holdout_case(
        "SECRET_BAD",
        40.0,
        45.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
      mk_holdout_case(
        "SECRET_BAD_2",
        50.0,
        40.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
    ],
    CaseRegression,
  )
  check_reject_cat(
    "ag",
    {
      ..base_hp,
      suite_hash: None,
      max_case_regression_ratio: 0.05,
      max_aggregate_regression_ratio: 0.01,
    },
    [
      mk_holdout_case(
        "SECRET_BAD",
        100.0,
        103.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
      mk_holdout_case(
        "SECRET_BAD_2",
        100.0,
        103.0,
        0.0,
        @stat.AccuracyStatus::Passed,
      ),
    ],
    AggregateRegression,
  )
  // TailRegression: median passes (40.0 -> 39.8), but one huge element raises mean above +8%
  let tail_bad : Array[@stat.CaseMeasurement] = [
    {
      case_id: "SECRET_BAD",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: [40.0, 40.0, 40.0, 40.0, 40.0],
      b: [39.8, 39.8, 39.8, 39.8, 90.0],
      a2: [40.0, 40.0, 40.0, 40.0, 40.0],
    },
    mk_holdout_case(
      "SECRET_BAD_2",
      50.0,
      45.0,
      0.0,
      @stat.AccuracyStatus::Passed,
    ),
  ]
  check_reject_cat(
    "tr",
    { ..base_hp, suite_hash: None, },
    tail_bad,
    TailRegression,
  )
}

///|
test "v0.5.0: EnvironmentFingerprint binding, missing rejection, drift halt without track lock, and WAL parity" {
  let env_a : @ledger.EnvironmentFingerprint = {
    hardware: "Ascend910B3-mock-A",
    toolchain: "cann-8.0.0",
    os_kernel: Some("5.15.0"),
    runner_sha256: Some("abc123"),
    extra: { "freq": "1800MHz" },
  }
  let env_b : @ledger.EnvironmentFingerprint = {
    ..env_a,
    toolchain: "cann-8.1.0",
    extra: { "freq": "1650MHz" },
  }
  let cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v05-env-drift",
    enforce_environment_match: Some(true),
  }
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
      "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
    },
    ["scan_ms"],
    environment=env_a,
    timestamp_ms=2L,
  )
  assert_eq(eng.status().baseline_environment_digest, Some(env_a.digest()))
  assert_true(
    eng.propose(make_hyp("h-env-1", "indexing", 16.0, "env1"), timestamp_ms=3L)
    is Admitted(..),
  )
  // Missing environment on bound session MUST raise ConfigMismatch with ZERO mutation!
  let evals_before = eng.status().evals_used
  try
    eng.evaluate_aba(make_aba_cases(100.0, 88.0, 40.0, 40.0), timestamp_ms=4L)
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("environment fingerprint is required"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected missing environment rejection")
  }
  assert_eq(eng.status().evals_used, evals_before)
  // Mismatched environment halts with HaltKind::EnvironmentDrift WITHOUT locking track!
  let res = eng.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    environment=env_b,
    timestamp_ms=5L,
  )
  assert_true(res.final_decision is EnvironmentDrift(..))
  debug_inspect(eng.status().halt_kind, content="Some(EnvironmentDrift)")
  assert_true(!eng.status().tracks.iter().any(t => t.locked))
  let (rep, outcome) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(outcome, content="Clean")
  assert_eq(rep.status(), eng.status())
}

///|
test "v0.5.0: MechanismContract validates case IDs, falsifies miss/leak/omission, and promotes on exact match" {
  let cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v05-mechanism",
  }
  let make_mech_hyp = (
    id : String,
    block : Double,
    patch : String,
    hit : Array[String],
    forbid : Array[String],
  ) => {
    ..make_hyp(id, "indexing", block, patch),
    expected_mechanism: Some({
      mechanism_tag: "fast_path",
      hit_cases: hit,
      forbid_cases: forbid,
    }),
  }
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
      "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  // 1. Unknown case_id rejected before mutating gate budgets
  try
    eng.propose(
      make_mech_hyp("h-m-bad", 16.0, "mbad", ["nonexistent_case"], []),
      timestamp_ms=3L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("unknown case_id"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected unknown case_id rejection")
  }
  assert_eq(eng.status().proposals_used, 0)
  // 2. Omitted observed_mechanisms falsifies statistically promoting candidate
  assert_true(
    eng.propose(
      make_mech_hyp("h-m-omit", 16.0, "momit", ["hot_join"], ["point_lookup"]),
      timestamp_ms=4L,
    )
    is Admitted(..),
  )
  let r_omit = eng.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    timestamp_ms=5L,
  )
  debug_inspect(r_omit.statistical_verdict, content="Promote")
  assert_true(r_omit.contract_outcome is Falsified(..))
  assert_true(r_omit.final_decision is Revert(..))
  assert_true(eng.export_wal_jsonl().contains("mechanism_mismatch"))
  // 3. Leak onto forbidden case falsifies promotion
  assert_true(
    eng.propose(
      make_mech_hyp("h-m-leak", 32.0, "mleak", ["hot_join"], ["point_lookup"]),
      timestamp_ms=6L,
    )
    is Admitted(..),
  )
  let r_leak = eng.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    observed_mechanisms={
      "hot_join": ["fast_path"],
      "point_lookup": ["fast_path"],
    },
    timestamp_ms=7L,
  )
  assert_true(r_leak.final_decision is Revert(..))
  inspect(eng.status().promotions_count, content="0")
  // 4. Exact match promotes cleanly and matches WAL replay
  let eng2 = @engine.ExperimentEngine::new(
    { ..cfg, session_id: "v05-mechanism-ok", },
    timestamp_ms=1L,
  )
  let _ = eng2.calibrate_baseline(
    "base-0",
    {
      "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
      "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
    },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    eng2.propose(
      make_mech_hyp("h-m-ok", 48.0, "mok", ["hot_join"], ["point_lookup"]),
      timestamp_ms=3L,
    )
    is Admitted(..),
  )
  let r_ok = eng2.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    observed_mechanisms={ "hot_join": ["fast_path"], "point_lookup": [] },
    timestamp_ms=4L,
  )
  debug_inspect(r_ok.final_decision, content="Promote")
  inspect(eng2.status().promotions_count, content="1")
  let (rep2, out2) = @engine.ExperimentEngine::recover_from_wal(
    { ..cfg, session_id: "v05-mechanism-ok", },
    eng2.export_wal_jsonl(),
  )
  debug_inspect(out2, content="Clean")
  assert_eq(rep2.status(), eng2.status())
}

///|
test "v0.5.1: 3-zone pooled non-inferiority Holdout Gate resolves sigma=1% false rejects, confirms +5% regressions, tolerates 1-sample flip on noisy case, supports HigherIsBetter, and is monotonic in margin" {
  let mk_win_seq = (mean : Double, rel_sd : Double) => {
    // Interleaved deterministic 21-sample i.i.d.-like profile (mean=0, std~=rel_sd, |r1|<0.2).
    let offs = [
      0.5, -1.1, 0.9, -0.4, 1.4, -0.9, 0.2, -1.8, 0.7, -0.2, 1.8, -0.7, 0.1, -1.4,
      1.1, -0.5, 0.3, -0.3, 0.4, -0.1, 0.0,
    ]
    offs.map(o => mean * (1.0 + o * rel_sd))
  }
  let mk_cfg = (sid : String, dir : @stat.MetricDirection, margin : Double) => {
    let base = make_demo_config()
    (
      {
        ..base,
        session_id: sid,
        direction: dir,
        aba: @stat.AbaConfig::default(
          direction=dir,
          max_drift_ratio=0.10,
          noise_multiplier=2.0,
          min_rel_gain=0.02,
          alpha=0.05,
          bootstrap_resamples=200,
        ),
        holdout: Some({
          enabled: true,
          suite_hash: None,
          manifest_sha256: None,
          min_cases: 2,
          max_case_regression_ratio: margin,
          max_aggregate_regression_ratio: 0.01,
          max_tail_regression_ratio: 0.15,
          scoring_mode: Some(GeometricMean),
          max_retests: 1,
        }),
      } : @engine.ExperimentConfig)
  }
  let run_holdout_case = (
    sid : String,
    dir : @stat.MetricDirection,
    margin : Double,
    hcases : Array[@stat.CaseMeasurement],
  ) => {
    let c = mk_cfg(sid, dir, margin)
    let e = @engine.ExperimentEngine::new(c, timestamp_ms=1L)
    let (h_a, h_b, g_a, g_b) = match dir {
      LowerIsBetter => (100.0, 88.0, 40.0, 40.0)
      HigherIsBetter => (100.0, 114.0, 40.0, 40.0)
    }
    let _ = e.calibrate_baseline(
      "base-0",
      {
        "hot_join": [h_a, h_a + 0.1, h_a - 0.1, h_a, h_a],
        "point_lookup": [g_a, g_a + 0.05, g_a - 0.05, g_a, g_a],
      },
      ["scan_ms"],
      timestamp_ms=2L,
    )
    let hyp : @gate.Hypothesis = {
      ..make_hyp("h-\{sid}", "indexing", 16.0, sid),
      falsification: {
        expected_direction: dir,
        min_expected_rel_gain: 0.03,
        falsify_if: "gain < 3%",
        guard_invariants: ["exact"],
      },
    }
    assert_true(e.propose(hyp, timestamp_ms=3L) is Admitted(..))
    let dev_cases : Array[@stat.CaseMeasurement] = [
      {
        case_id: "hot_join",
        weight: 0.7,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [h_a, h_a + 0.1, h_a - 0.1, h_a, h_a],
        b: [h_b, h_b + 0.1, h_b - 0.1, h_b, h_b],
        a2: [h_a, h_a + 0.1, h_a - 0.1, h_a, h_a],
      },
      {
        case_id: "point_lookup",
        weight: 0.3,
        role: Guard,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [g_a, g_a + 0.05, g_a - 0.05, g_a, g_a],
        b: [g_b, g_b + 0.05, g_b - 0.05, g_b, g_b],
        a2: [g_a, g_a + 0.05, g_a - 0.05, g_a, g_a],
      },
    ]
    let dev_r = e.evaluate_aba(dev_cases, timestamp_ms=4L)
    debug_inspect(dev_r.final_decision, content="PendingHoldout")
    let ho_r = e.evaluate_holdout(hcases, job_id="ho-\{sid}", timestamp_ms=5L)
    (e, ho_r)
  }
  // 1. Zero-regression with sigma=1.0%, n=21, margin=2.0% -> MUST Pass!
  let zero_reg_cases : Array[@stat.CaseMeasurement] = [
    {
      case_id: "PRIV_Z1",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(100.0, 0.01),
      b: mk_win_seq(100.0, 0.01),
      a2: mk_win_seq(100.0, 0.01),
    },
    {
      case_id: "PRIV_Z2",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(50.0, 0.01),
      b: mk_win_seq(50.0, 0.01),
      a2: mk_win_seq(50.0, 0.01),
    },
  ]
  let (_, r_zero) = run_holdout_case(
    "ni-zero",
    LowerIsBetter,
    0.02,
    zero_reg_cases,
  )
  debug_inspect(r_zero.verdict, content="Pass")
  debug_inspect(r_zero.final_decision, content="Promote")
  // 2. Confirmed +5% regression with sigma=1.0%, n=21 -> MUST hard Reject (CaseRegression)!
  let bad_reg_cases : Array[@stat.CaseMeasurement] = [
    {
      case_id: "PRIV_B1",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(100.0, 0.01),
      b: mk_win_seq(105.0, 0.01),
      a2: mk_win_seq(100.0, 0.01),
    },
    zero_reg_cases[1],
  ]
  let (e_bad, r_bad) = run_holdout_case(
    "ni-bad5",
    LowerIsBetter,
    0.02,
    bad_reg_cases,
  )
  debug_inspect(r_bad.verdict, content="Reject")
  debug_inspect(r_bad.category, content="CaseRegression")
  let diag_bad = @engine.diagnose_session(e_bad)
  assert_eq(
    diag_bad.track_diagnostics[0].dominant_failure,
    Some(@engine.FailureCategory::HoldoutRejection),
  )
  // 3. Noisy bimodal boundary case -> Retest (UncertainBoundary), NOT brittle hard Reject!
  let noisy_cases : Array[@stat.CaseMeasurement] = [
    {
      case_id: "PRIV_N1",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(2.40, 0.25),
      b: mk_win_seq(2.46, 0.25),
      a2: mk_win_seq(2.38, 0.25),
    },
    zero_reg_cases[1],
  ]
  let (_, r_noisy) = run_holdout_case(
    "ni-noisy",
    LowerIsBetter,
    0.02,
    noisy_cases,
  )
  debug_inspect(r_noisy.verdict, content="Retest")
  debug_inspect(r_noisy.category, content="UncertainBoundary")
  // 4. HigherIsBetter Pass & confirmed Reject
  let hi_pass_cases : Array[@stat.CaseMeasurement] = [
    {
      case_id: "PRIV_H1",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(100.0, 0.01),
      b: mk_win_seq(104.0, 0.01),
      a2: mk_win_seq(100.0, 0.01),
    },
    {
      case_id: "PRIV_H2",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.02,
      a1: mk_win_seq(80.0, 0.01),
      b: mk_win_seq(80.0, 0.01),
      a2: mk_win_seq(80.0, 0.01),
    },
  ]
  let (_, r_hi_ok) = run_holdout_case(
    "ni-hi-ok",
    HigherIsBetter,
    0.02,
    hi_pass_cases,
  )
  debug_inspect(r_hi_ok.verdict, content="Pass")
  let hi_bad_cases : Array[@stat.CaseMeasurement] = [
    { ..hi_pass_cases[0], b: mk_win_seq(93.0, 0.01), },
    hi_pass_cases[1],
  ]
  let (_, r_hi_bad) = run_holdout_case(
    "ni-hi-bad",
    HigherIsBetter,
    0.02,
    hi_bad_cases,
  )
  debug_inspect(r_hi_bad.verdict, content="Reject")
  debug_inspect(r_hi_bad.category, content="CaseRegression")
  // 5. Monotonicity across margins: raising max_case_regression_ratio never turns Pass into Retest/Reject
  //    (with agg_margin=0.04 so +2.47% geomean clears aggregate non-inferiority once per-case margin opens).
  let mono_res : Array[@ledger.HoldoutVerdict] = []
  for m in [0.005, 0.015, 0.03, 0.05, 0.08] {
    let base_mc = mk_cfg("ni-m-\{m}", LowerIsBetter, m)
    let hp_mc = base_mc.holdout.unwrap()
    let c_mc : @engine.ExperimentConfig = {
      ..base_mc,
      holdout: Some({ ..hp_mc, max_aggregate_regression_ratio: 0.04, }),
    }
    let e_mc = @engine.ExperimentEngine::new(c_mc, timestamp_ms=1L)
    let _ = e_mc.calibrate_baseline(
      "base-0",
      {
        "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
        "point_lookup": [40.0, 40.05, 39.95, 40.0, 40.0],
      },
      ["scan_ms"],
      timestamp_ms=2L,
    )
    assert_true(
      e_mc.propose(
        make_hyp("h-m-\{m}", "indexing", 16.0, "m-\{m}"),
        timestamp_ms=3L,
      )
      is Admitted(..),
    )
    let _ = e_mc.evaluate_aba(
      make_aba_cases(100.0, 88.0, 40.0, 40.0),
      timestamp_ms=4L,
    )
    let rm = e_mc.evaluate_holdout(
      bad_reg_cases,
      job_id="ho-m-\{m}",
      timestamp_ms=5L,
    )
    mono_res.push(rm.verdict)
  }
  let mut seen_pass = false
  for v in mono_res {
    if seen_pass {
      assert_true(v is Pass)
    }
    if v is Pass {
      seen_pass = true
    }
  }
  assert_true(seen_pass)
}

///|
test "v0.5.1: fail-closed forbid_cases telemetry, duplicate gate rejection, crash-recovery fail-closed, env extra order invariance, and blank env rejection" {
  let base_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v051-fail-closed",
  }
  let mech_hyp : @gate.Hypothesis = {
    ..make_hyp("h-fc-1", "indexing", 16.0, "fc1"),
    expected_mechanism: Some({
      mechanism_tag: "fast_path",
      hit_cases: ["hot_join"],
      forbid_cases: ["point_lookup"],
    }),
  }
  // 1. Blank hardware/toolchain rejected in calibrate_baseline
  let e_blank = @engine.ExperimentEngine::new(base_cfg, timestamp_ms=1L)
  try
    e_blank.calibrate_baseline(
      "b0",
      { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
      ["scan_ms"],
      environment={
        hardware: "   ",
        toolchain: "cann-9.1",
        os_kernel: None,
        runner_sha256: None,
        extra: {},
      },
      timestamp_ms=2L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("non-blank hardware and toolchain"))
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected blank hardware rejection")
  }
  // 2. Duplicate case IDs in hit_cases rejected by AdmissionGate
  let e_dup = @engine.ExperimentEngine::new(
    { ..base_cfg, session_id: "v051-dup-hit", },
    timestamp_ms=1L,
  )
  let _ = e_dup.calibrate_baseline(
    "b0",
    { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  let dup_dec = e_dup.propose(
    {
      ..mech_hyp,
      expected_mechanism: Some({
        mechanism_tag: "fast_path",
        hit_cases: ["hot_join", "hot_join"],
        forbid_cases: ["point_lookup"],
      }),
    },
    timestamp_ms=3L,
  )
  assert_true(dup_dec is Rejected(..))
  // 3. Missing forbid_cases key MUST fail closed (Revert / mechanism_mismatch + missing_telemetry)!
  let e_fc = @engine.ExperimentEngine::new(base_cfg, timestamp_ms=1L)
  let m1 : Map[String, String] = Map([])
  m1["a"] = "1"
  m1["b"] = "2"
  let m2 : Map[String, String] = Map([])
  m2["b"] = "2"
  m2["a"] = "1"
  let _ = e_fc.calibrate_baseline(
    "b0",
    { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
    ["scan_ms"],
    environment={
      hardware: "Ascend910B3",
      toolchain: "cann-9.1",
      os_kernel: Some("linux"),
      runner_sha256: None,
      extra: m1,
    },
    timestamp_ms=2L,
  )
  assert_true(e_fc.propose(mech_hyp, timestamp_ms=3L) is Admitted(..))
  let r_miss_forbid = e_fc.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    environment={
      hardware: "Ascend910B3",
      toolchain: "cann-9.1",
      os_kernel: Some("linux"),
      runner_sha256: None,
      extra: m2,
    },
    observed_mechanisms={ "hot_join": ["fast_path"] },
    timestamp_ms=4L,
  )
  debug_inspect(r_miss_forbid.statistical_verdict, content="Promote")
  assert_true(r_miss_forbid.contract_outcome is Falsified(..))
  assert_true(r_miss_forbid.final_decision is Revert(..))
  assert_true(e_fc.export_wal_jsonl().contains("missing_telemetry"))
  let diag_mech = @engine.diagnose_session(e_fc)
  assert_eq(
    diag_mech.track_diagnostics[0].dominant_failure,
    Some(@engine.FailureCategory::MechanismMismatch),
  )
  // 4. Crash recovery after EvalCompleted WITHOUT MechanismVerified fails closed!
  let e_cr = @engine.ExperimentEngine::new(
    { ..base_cfg, session_id: "v051-crash-mech", },
    timestamp_ms=1L,
  )
  let _ = e_cr.calibrate_baseline(
    "b0",
    { "hot_join": [100.0, 100.0, 100.0], "point_lookup": [40.0, 40.0, 40.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(e_cr.propose(mech_hyp, timestamp_ms=3L) is Admitted(..))
  let _ = e_cr.evaluate_aba(
    make_aba_cases(100.0, 88.0, 40.0, 40.0),
    observed_mechanisms={ "hot_join": ["fast_path"], "point_lookup": [] },
    timestamp_ms=4L,
  )
  let lines : Array[String] = []
  for ln in e_cr.export_wal_jsonl().split("\n") {
    let s = ln.to_owned()
    if !s.is_empty() {
      lines.push(s)
      if s.contains("\"EvalCompleted\"") {
        break
      }
    }
  }
  let truncated_wal = lines.join("\n") + "\n"
  let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
    { ..base_cfg, session_id: "v051-crash-mech", },
    truncated_wal,
    timestamp_ms=99L,
  )
  debug_inspect(
    rec_out,
    content="SettledCompletedEval(job_id=\"job-1\", verdict=\"reverted\")",
  )
  inspect(rec_eng.status().promotions_count, content="0")
  inspect(rec_eng.status().reversions_count, content="1")
}

///|
test "v0.6.0: evaluate_paired_binary integrates into ExperimentEngine with WAL replay, crash recovery, and protocol guards" {
  let cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v060-paired-binary",
    direction: HigherIsBetter,
    aba: @stat.AbaConfig::default(
      direction=HigherIsBetter,
      min_abs_gain=0.01,
      require_significance=true,
      bootstrap_resamples=80,
    ),
    cases: [
      {
        case_id: "eval_suite",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "b0",
    { "eval_suite": [0.70, 0.70, 0.70] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  let h : @gate.Hypothesis = {
    ..make_hyp("h-pb-1", "indexing", 16.0, "prompt-v2"),
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "pass rate fails to rise >= 5%",
      guard_invariants: ["schema_valid"],
    },
  }
  assert_true(eng.propose(h, timestamp_ms=3L) is Admitted(..))
  let dec = eng.evaluate_paired_binary(
    { both_pass: 70, base_only_pass: 1, cand_only_pass: 12, both_fail: 17, },
    job_id="pb-job-1",
    timestamp_ms=4L,
  )
  debug_inspect(dec.final_decision, content="Promote")
  assert_true(dec.paired_binary_detail is Some(_))
  // Replay parity
  let (replayed, rec) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(rec, content="Clean")
  assert_eq(replayed.status().promotions_count, 1)
  assert_eq(replayed.status().best_metric, eng.status().best_metric)
  // Crash recovery between PairedBinaryEvalCompleted and settlement
  let lines : Array[String] = []
  for ln in eng.export_wal_jsonl().split("\n") {
    let s = ln.to_owned()
    if !s.is_empty() {
      lines.push(s)
      if s.contains("\"PairedBinaryEvalCompleted\"") {
        break
      }
    }
  }
  let (cr_eng, cr_out) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    lines.join("\n") + "\n",
    timestamp_ms=99L,
  )
  debug_inspect(
    cr_out,
    content="SettledCompletedEval(job_id=\"pb-job-1\", verdict=\"promoted\")",
  )
  inspect(cr_eng.status().promotions_count, content="1")
  // LowerIsBetter rejected cleanly
  let bad_cfg : @engine.ExperimentConfig = {
    ..cfg,
    session_id: "v060-pb-bad",
    direction: LowerIsBetter,
    aba: @stat.AbaConfig::default(direction=LowerIsBetter),
  }
  let bad_eng = @engine.ExperimentEngine::new(bad_cfg, timestamp_ms=1L)
  let _ = bad_eng.calibrate_baseline(
    "b0",
    { "eval_suite": [100.0, 100.0, 100.0] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    bad_eng.propose(make_hyp("h-bad", "indexing", 16.0, "x"), timestamp_ms=3L)
    is Admitted(..),
  )
  try
    bad_eng.evaluate_paired_binary({
      both_pass: 10,
      base_only_pass: 0,
      cand_only_pass: 5,
      both_fail: 5,
    })
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected LowerIsBetter rejection")
  }
}

///|
test "v0.6.0: MultiObjective engine enforces Validate-Before-Mutate, falsification on trade-off, Holdout block, frontier pruning, and crash recovery" {
  let specs : Array[@stat.MetricSpec] = [
    {
      metric_id: "accuracy",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.01,
      min_rel_gain: 0.01,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "latency_ms",
      unit: "ms",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 1.0,
      min_rel_gain: 0.02,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "cost_usd",
      unit: "usd",
      direction: LowerIsBetter,
      role: HardConstraint(limit=0.025),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
  ]
  let mk = (v : Double, s : Double) => {
    [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v + s * 0.2, v - s * 0.2, v]
  }
  let base_cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v060-mo",
    direction: HigherIsBetter,
    max_evals: 20,
    aba: @stat.AbaConfig::default(
      direction=HigherIsBetter,
      require_significance=true,
      bootstrap_resamples=100,
    ),
    cases: [
      {
        case_id: "accuracy",
        weight: 0.6,
        role: Primary,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "latency_ms",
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
    metrics: Some(specs),
    allow_pareto_tradeoff: Some(true),
  }
  let eng = @engine.ExperimentEngine::new(base_cfg, timestamp_ms=1L)
  // Missing metric baseline MUST leave WAL and state untouched (Validate-Before-Mutate)
  try
    eng.calibrate_baseline(
      "b0",
      { "accuracy": mk(0.8, 0.01), "latency_ms": mk(100.0, 1.0) },
      ["accuracy"],
      timestamp_ms=2L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected missing metric baseline error")
  }
  inspect(eng.wal.length(), content="1")
  debug_inspect(eng.phase, content="Uninitialized")
  // Now calibrate cleanly
  let _ = eng.calibrate_baseline(
    "b0",
    {
      "accuracy": mk(0.8, 0.005),
      "latency_ms": mk(100.0, 0.5),
      "cost_usd": mk(0.02, 0.0005),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  inspect(eng.status().pareto_frontier.unwrap().length(), content="1")
  let mk_mo_hyp = (id : String, track : String, bs : Double, min_g : Double) => {
    (
      {
        ..make_hyp(id, track, bs, id),
        target_metric: "accuracy",
        falsification: {
          expected_direction: HigherIsBetter,
          min_expected_rel_gain: min_g,
          falsify_if: "gain below contract",
          guard_invariants: ["schema_valid"],
        },
      } : @gate.Hypothesis)
  }
  // 1. Constraint violated -> Revert
  assert_true(
    eng.propose(mk_mo_hyp("h-vio", "indexing", 16.0, 0.01), timestamp_ms=3L)
    is Admitted(..),
  )
  let r_vio = eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.8, 0.005),
        b: mk(0.88, 0.005),
        a2: mk(0.8, 0.005),
      },
      {
        metric_id: "latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(85.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.02, 0.0005),
        b: mk(0.03, 0.0005),
        a2: mk(0.02, 0.0005),
      },
    ],
    job_id="mo-1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  assert_true(r_vio.final_decision is Revert(..))
  // 2. Trade-off falsified when best improved objective gain < min_expected_rel_gain
  assert_true(
    eng.propose(mk_mo_hyp("h-fals", "caching", 32.0, 0.25), timestamp_ms=5L)
    is Admitted(..),
  )
  let r_fals = eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.8, 0.005),
        b: mk(0.88, 0.005),
        a2: mk(0.8, 0.005),
      },
      {
        metric_id: "latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(112.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.02, 0.0005),
        b: mk(0.022, 0.0005),
        a2: mk(0.02, 0.0005),
      },
    ],
    job_id="mo-2",
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  assert_true(r_fals.contract_outcome is Falsified(..))
  assert_true(r_fals.final_decision is Revert(..))
  // 3. Accepted Pareto trade-off grows frontier from 1 -> 2
  assert_true(
    eng.propose(mk_mo_hyp("h-trd", "caching", 48.0, 0.05), timestamp_ms=7L)
    is Admitted(..),
  )
  let r_trd = eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.8, 0.005),
        b: mk(0.88, 0.005),
        a2: mk(0.8, 0.005),
      },
      {
        metric_id: "latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(112.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.02, 0.0005),
        b: mk(0.022, 0.0005),
        a2: mk(0.02, 0.0005),
      },
    ],
    job_id="mo-3",
    accuracy_status=Passed,
    timestamp_ms=8L,
  )
  assert_true(r_trd.final_decision is AcceptParetoTradeOff(..))
  inspect(eng.status().pareto_frontier.unwrap().length(), content="2")
  // 4. Dominant candidate prunes frontier from 2 -> 1
  assert_true(
    eng.propose(mk_mo_hyp("h-dom", "caching", 64.0, 0.05), timestamp_ms=9L)
    is Admitted(..),
  )
  let r_dom = eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.8, 0.005),
        b: mk(0.91, 0.005),
        a2: mk(0.8, 0.005),
      },
      {
        metric_id: "latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(86.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.02, 0.0005),
        b: mk(0.020, 0.0005),
        a2: mk(0.02, 0.0005),
      },
    ],
    job_id="mo-4",
    accuracy_status=Passed,
    timestamp_ms=10L,
  )
  debug_inspect(r_dom.final_decision, content="Promote")
  inspect(eng.status().pareto_frontier.unwrap().length(), content="1")
  // Replay parity check
  let (rep_eng, rep_out) = @engine.ExperimentEngine::recover_from_wal(
    base_cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(rep_out, content="Clean")
  assert_eq(rep_eng.status().pareto_frontier, eng.status().pareto_frontier)
  assert_eq(rep_eng.status().promotions_count, eng.status().promotions_count)
  // 5. Holdout fail-closed blocks ParetoTradeOff
  let ho_cfg : @engine.ExperimentConfig = {
    ..base_cfg,
    session_id: "v060-mo-holdout",
    holdout: Some({
      enabled: true,
      suite_hash: None,
      manifest_sha256: None,
      min_cases: 1,
      max_case_regression_ratio: 0.02,
      max_aggregate_regression_ratio: 0.01,
      max_tail_regression_ratio: 0.10,
      scoring_mode: Some(GeometricMean),
      max_retests: 1,
    }),
  }
  let ho_eng = @engine.ExperimentEngine::new(ho_cfg, timestamp_ms=1L)
  let _ = ho_eng.calibrate_baseline(
    "b0",
    {
      "accuracy": mk(0.8, 0.005),
      "latency_ms": mk(100.0, 0.5),
      "cost_usd": mk(0.02, 0.0005),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  assert_true(
    ho_eng.propose(mk_mo_hyp("h-ho", "caching", 16.0, 0.05), timestamp_ms=3L)
    is Admitted(..),
  )
  let r_ho_blk = ho_eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.8, 0.005),
        b: mk(0.88, 0.005),
        a2: mk(0.8, 0.005),
      },
      {
        metric_id: "latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(112.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.02, 0.0005),
        b: mk(0.022, 0.0005),
        a2: mk(0.02, 0.0005),
      },
    ],
    job_id="mo-ho-1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  assert_true(r_ho_blk.final_decision is Revert(..))
  assert_true(r_ho_blk.reason.contains("Holdout"))
}

///|
test "v0.6.1: multi-objective blocks legacy evaluators, calibrates unit-invariantly, binds target_metric falsification, and requires confirmation on trade-offs" {
  let mk = (v : Double, s : Double) => {
    [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v + s * 0.2, v - s * 0.2, v]
  }
  let make_mo_cfg = (
    lat_id : String,
    unit : String,
    lat_min_abs : Double,
    goal : Double?,
    req_conf : Bool,
  ) => {
    let specs : Array[@stat.MetricSpec] = [
      {
        metric_id: "accuracy",
        unit: "ratio",
        direction: HigherIsBetter,
        role: Objective,
        min_abs_gain: 0.01,
        min_rel_gain: 0.01,
        constraint_stat: None,
        modality: None,
        sample_unit: None,
      },
      {
        metric_id: lat_id,
        unit,
        direction: LowerIsBetter,
        role: Objective,
        min_abs_gain: lat_min_abs,
        min_rel_gain: 0.02,
        constraint_stat: None,
        modality: None,
        sample_unit: None,
      },
      {
        metric_id: "cost_usd",
        unit: "usd",
        direction: LowerIsBetter,
        role: HardConstraint(limit=0.025),
        min_abs_gain: 0.0,
        min_rel_gain: 0.0,
        constraint_stat: None,
        modality: None,
        sample_unit: None,
      },
    ]
    (
      {
        ..make_demo_config(),
        session_id: "v061-mo-\{unit}",
        direction: HigherIsBetter,
        goal_metric: goal,
        max_evals: 20,
        require_confirmation_run: Some(req_conf),
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "accuracy",
            weight: 0.5,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: lat_id,
            weight: 0.3,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "cost_usd",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
        ],
        metrics: Some(specs),
        allow_pareto_tradeoff: Some(true),
      } : @engine.ExperimentConfig)
  }
  // 1. Unit invariance: 100 ms vs 0.1 s yields identical anchor baseline 0.80 & Ready phase!
  let cfg_ms = make_mo_cfg("p95_latency_ms", "ms", 1.0, Some(0.90), false)
  let cfg_s = make_mo_cfg("p95_latency_s", "s", 0.001, Some(0.90), false)
  let eng_ms = @engine.ExperimentEngine::new(cfg_ms, timestamp_ms=1L)
  let eng_s = @engine.ExperimentEngine::new(cfg_s, timestamp_ms=1L)
  let b_ms = eng_ms.calibrate_baseline(
    "b0",
    {
      "accuracy": mk(0.80, 0.004),
      "p95_latency_ms": mk(100.0, 0.6),
      "cost_usd": mk(0.020, 0.0004),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  let b_s = eng_s.calibrate_baseline(
    "b0",
    {
      "accuracy": mk(0.80, 0.004),
      "p95_latency_s": mk(0.100, 0.0006),
      "cost_usd": mk(0.020, 0.0004),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  assert_eq(b_ms, b_s)
  assert_true((b_ms - 0.80).abs() < 1.0e-9)
  debug_inspect(eng_ms.phase, content="Ready")
  debug_inspect(eng_s.phase, content="Ready")
  // 2. Legacy evaluate_aba / evaluate_abba / evaluate_paired_binary blocked with zero mutation
  let h_blk : @gate.Hypothesis = {
    ..make_hyp("h-blk", "indexing", 16.0, "blk"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "gain < 2%",
      guard_invariants: ["exact"],
    },
  }
  assert_true(eng_ms.propose(h_blk, timestamp_ms=3L) is Admitted(..))
  let evals_before = eng_ms.status().evals_used
  let wal_before = eng_ms.wal.length()
  try
    eng_ms.evaluate_aba(
      [
        {
          case_id: "accuracy",
          weight: 0.5,
          role: Primary,
          accuracy_passed: true,
          accuracy_status: Some(Passed),
          max_regression_ratio: 0.02,
          a1: mk(0.80, 0.004),
          b: mk(0.90, 0.004),
          a2: mk(0.80, 0.004),
        },
        {
          case_id: "p95_latency_ms",
          weight: 0.3,
          role: Primary,
          accuracy_passed: true,
          accuracy_status: Some(Passed),
          max_regression_ratio: 0.02,
          a1: mk(100.0, 0.6),
          b: mk(100.0, 0.6),
          a2: mk(100.0, 0.6),
        },
        {
          case_id: "cost_usd",
          weight: 0.2,
          role: Guard,
          accuracy_passed: true,
          accuracy_status: Some(Passed),
          max_regression_ratio: 0.05,
          a1: mk(0.020, 0.0004),
          b: mk(0.031, 0.0004),
          a2: mk(0.020, 0.0004),
        },
      ],
      job_id="legacy-bypass",
      timestamp_ms=4L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected legacy evaluate_aba rejection")
  }
  try
    eng_ms.evaluate_abba([
      {
        block_id: 1,
        order: "AB",
        baseline_value: 100.0,
        candidate_value: 90.0,
      },
    ])
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected legacy evaluate_abba rejection")
  }
  try
    eng_ms.evaluate_paired_binary({
      both_pass: 10,
      base_only_pass: 0,
      cand_only_pass: 5,
      both_fail: 5,
    })
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected legacy evaluate_paired_binary rejection")
  }
  assert_eq(eng_ms.status().evals_used, evals_before)
  assert_eq(eng_ms.wal.length(), wal_before)
  // 3. Target-metric falsification: targeting accuracy (+0%) must falsify even if latency improved (+20%)
  let h_tgt : @gate.Hypothesis = {
    ..make_hyp("h-tgt", "caching", 32.0, "tgt"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.10,
      falsify_if: "accuracy gain < 10%",
      guard_invariants: ["exact"],
    },
  }
  eng_ms.cancel_candidate("switch to target check", timestamp_ms=5L)
  assert_true(eng_ms.propose(h_tgt, timestamp_ms=6L) is Admitted(..))
  let r_tgt = eng_ms.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.004),
        b: mk(0.80, 0.004),
        a2: mk(0.80, 0.004),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.6),
        b: mk(80.0, 0.6),
        a2: mk(100.0, 0.6),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0004),
        b: mk(0.020, 0.0004),
        a2: mk(0.020, 0.0004),
      },
    ],
    job_id="tgt-1",
    accuracy_status=Passed,
    timestamp_ms=7L,
  )
  assert_true(r_tgt.contract_outcome is Falsified(..))
  assert_true(r_tgt.final_decision is Revert(..))
  // 4. ParetoTradeOff obeys require_confirmation_run=true
  let cfg_conf = make_mo_cfg("p95_latency_ms", "ms", 1.0, None, true)
  let eng_conf = @engine.ExperimentEngine::new(cfg_conf, timestamp_ms=1L)
  let _ = eng_conf.calibrate_baseline(
    "b0",
    {
      "accuracy": mk(0.80, 0.004),
      "p95_latency_ms": mk(100.0, 0.6),
      "cost_usd": mk(0.020, 0.0004),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  let h_trd : @gate.Hypothesis = {
    ..make_hyp("h-trd-c", "caching", 16.0, "trd-c"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "gain < 2%",
      guard_invariants: ["exact"],
    },
  }
  assert_true(eng_conf.propose(h_trd, timestamp_ms=3L) is Admitted(..))
  let meas_trd : Array[@stat.MetricMeasurement] = [
    {
      metric_id: "accuracy",
      a1: mk(0.80, 0.004),
      b: mk(0.88, 0.004),
      a2: mk(0.80, 0.004),
    },
    {
      metric_id: "p95_latency_ms",
      a1: mk(100.0, 0.6),
      b: mk(112.0, 0.6),
      a2: mk(100.0, 0.6),
    },
    {
      metric_id: "cost_usd",
      a1: mk(0.020, 0.0004),
      b: mk(0.022, 0.0004),
      a2: mk(0.020, 0.0004),
    },
  ]
  let c1 = eng_conf.evaluate_multi_objective(
    meas_trd,
    job_id="trd-c-1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(c1.final_decision, content="PendingConfirmation")
  inspect(eng_conf.status().pareto_frontier.unwrap().length(), content="1")
  let conf_job = eng_conf.start_eval(job_id="trd-c-2", timestamp_ms=5L)
  let c2 = eng_conf.evaluate_multi_objective(
    meas_trd,
    job_id=conf_job,
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  assert_true(c2.final_decision is AcceptParetoTradeOff(..))
  inspect(eng_conf.status().pareto_frontier.unwrap().length(), content="2")
}

///|
test "v0.6.1: paired binary uses true relative gain and enforces aba.min_rel_gain" {
  let make_pb_cfg = (min_rel : Double, goal : Double?) => {
    (
      {
        ..make_demo_config(),
        session_id: "v061-pb-\{min_rel}",
        direction: HigherIsBetter,
        goal_metric: goal,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          min_abs_gain=0.01,
          min_rel_gain=min_rel,
          require_significance=true,
          bootstrap_resamples=80,
        ),
        cases: [
          {
            case_id: "eval_suite",
            weight: 1.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
        ],
      } : @engine.ExperimentConfig)
  }
  // 0.70 -> 0.73 = +3pp absolute, +4.286% relative; reaches goal 0.725 and passes 4% falsification
  let cfg = make_pb_cfg(0.01, Some(0.725))
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng.calibrate_baseline(
    "b0",
    { "eval_suite": [0.70, 0.70, 0.70] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  let h : @gate.Hypothesis = {
    ..make_hyp("h-pb", "indexing", 16.0, "pb"),
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.04,
      falsify_if: "rel gain < 4%",
      guard_invariants: ["exact"],
    },
  }
  assert_true(eng.propose(h, timestamp_ms=3L) is Admitted(..))
  let dec = eng.evaluate_paired_binary(
    { both_pass: 695, base_only_pass: 5, cand_only_pass: 35, both_fail: 265, },
    job_id="pb-rel-1",
    timestamp_ms=4L,
  )
  debug_inspect(dec.final_decision, content="Promote")
  assert_true((dec.weighted_rel_gain - 0.03 / 0.70).abs() < 1.0e-9)
  assert_true((eng.status().best_metric.unwrap() - 0.73).abs() < 1.0e-9)
  debug_inspect(eng.phase.semantic_label(), content="\"GoalReached\"")
  // Enforces aba.min_rel_gain = 0.10 (requires +7pp on 0.70 baseline -> rejects +3pp)
  let strict_cfg = make_pb_cfg(0.10, None)
  let strict_eng = @engine.ExperimentEngine::new(strict_cfg, timestamp_ms=1L)
  let _ = strict_eng.calibrate_baseline(
    "b0",
    { "eval_suite": [0.70, 0.70, 0.70] },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(strict_eng.propose(h, timestamp_ms=3L) is Admitted(..))
  let d_strict = strict_eng.evaluate_paired_binary(
    { both_pass: 695, base_only_pass: 5, cand_only_pass: 35, both_fail: 265, },
    job_id="pb-rel-strict",
    timestamp_ms=4L,
  )
  assert_true(d_strict.final_decision is Revert(..))
}

///|
test "v0.6.1: holdout drift-vs-aggregate symmetry and crash recovery after HoldoutEvaluated" {
  let mk_case = (id : String, a1 : Double, b : Double, a2 : Double) => {
    (
      {
        case_id: id,
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: Array::make(21, a1),
        b: Array::make(21, b),
        a2: Array::make(21, a2),
      } : @stat.CaseMeasurement)
  }
  let make_ho_cfg = (sid : String) => {
    (
      {
        ..make_demo_config(),
        session_id: sid,
        aba: @stat.AbaConfig::default(
          direction=LowerIsBetter,
          max_drift_ratio=0.10,
          bootstrap_resamples=120,
        ),
        cases: [
          {
            case_id: "main",
            weight: 1.0,
            role: Primary,
            max_regression_ratio: 0.02,
          },
        ],
        holdout: Some({
          enabled: true,
          suite_hash: None,
          manifest_sha256: None,
          min_cases: 2,
          max_case_regression_ratio: 0.02,
          max_aggregate_regression_ratio: 0.01,
          max_tail_regression_ratio: 0.15,
          scoring_mode: Some(GeometricMean),
          max_retests: 1,
        }),
      } : @engine.ExperimentConfig)
  }
  // Symmetric control drift: A2=80 and A2=120 MUST both emit Retest / ControlDrift
  for a2_val in [80.0, 120.0] {
    let eng = @engine.ExperimentEngine::new(
      make_ho_cfg("ho-drift-\{a2_val}"),
      timestamp_ms=1L,
    )
    let _ = eng.calibrate_baseline(
      "b0",
      { "main": Array::make(21, 100.0) },
      ["scan_ms"],
      timestamp_ms=2L,
    )
    assert_true(
      eng.propose(make_hyp("h-d", "indexing", 16.0, "d"), timestamp_ms=3L)
      is Admitted(..),
    )
    let dev = eng.evaluate_aba(
      [mk_case("main", 100.0, 90.0, 100.0)],
      job_id="dev-d",
      timestamp_ms=4L,
    )
    debug_inspect(dev.final_decision, content="PendingHoldout")
    let ho = eng.evaluate_holdout(
      [mk_case("p1", 100.0, 100.0, a2_val), mk_case("p2", 100.0, 100.0, a2_val)],
      job_id="ho-d",
      timestamp_ms=5L,
    )
    debug_inspect(ho.verdict, content="Retest")
    debug_inspect(ho.category, content="ControlDrift")
  }
  // Crash recovery idempotency right after HoldoutEvaluated(Reject)
  let r_cfg = make_ho_cfg("ho-rec-rej")
  let r_eng = @engine.ExperimentEngine::new(r_cfg, timestamp_ms=1L)
  let _ = r_eng.calibrate_baseline(
    "b0",
    { "main": Array::make(21, 100.0) },
    ["scan_ms"],
    timestamp_ms=2L,
  )
  assert_true(
    r_eng.propose(make_hyp("h-r", "indexing", 16.0, "r"), timestamp_ms=3L)
    is Admitted(..),
  )
  let _ = r_eng.evaluate_aba(
    [mk_case("main", 100.0, 90.0, 100.0)],
    job_id="dev-r",
    timestamp_ms=4L,
  )
  let _ = r_eng.evaluate_holdout(
    [mk_case("p1", 100.0, 106.0, 100.0), mk_case("p2", 100.0, 106.0, 100.0)],
    job_id="ho-r1",
    timestamp_ms=5L,
  )
  let wal_lines : Array[String] = []
  for ln in r_eng.export_wal_jsonl().split("\n") {
    let s = ln.to_owned()
    if !s.is_empty() {
      wal_lines.push(s)
      if s.contains("\"HoldoutEvaluated\"") {
        break
      }
    }
  }
  let (rec_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
    r_cfg,
    wal_lines.join("\n") + "\n",
    timestamp_ms=99L,
  )
  debug_inspect(
    rec_out,
    content="SettledCompletedEval(job_id=\"ho-r1\", verdict=\"reverted\")",
  )
  debug_inspect(rec_eng.phase, content="Ready")
  inspect(rec_eng.status().reversions_count, content="1")
  try
    rec_eng.evaluate_holdout(
      [mk_case("p1", 100.0, 95.0, 100.0), mk_case("p2", 100.0, 95.0, 100.0)],
      job_id="ho-r2",
      timestamp_ms=100L,
    )
  catch {
    @engine.EngineError::InvalidPhase(..) => ()
    other => fail("expected InvalidPhase, got \{Repr(other)}")
  } noraise {
    _ => fail("expected evaluate_holdout rejection after recovery")
  }
}

///|
test "v0.6.2: multi-objective holdout enforces per-metric directions and HardConstraint, rejects legacy holdout & unknown target_metric, and recovers Pareto frontier prefixes" {
  let mk = (v : Double, s : Double) => {
    [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v + s * 0.2, v - s * 0.2, v]
  }
  let specs : Array[@stat.MetricSpec] = [
    {
      metric_id: "accuracy",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.01,
      min_rel_gain: 0.01,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "p95_latency_ms",
      unit: "ms",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 1.0,
      min_rel_gain: 0.02,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "cost_usd",
      unit: "usd",
      direction: LowerIsBetter,
      role: HardConstraint(limit=0.025),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
  ]
  let cfg : @engine.ExperimentConfig = {
    ..make_demo_config(),
    session_id: "v062-mo-holdout",
    direction: HigherIsBetter,
    max_evals: 20,
    aba: @stat.AbaConfig::default(
      direction=HigherIsBetter,
      require_significance=true,
      bootstrap_resamples=100,
    ),
    cases: [
      {
        case_id: "accuracy",
        weight: 0.5,
        role: Primary,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "p95_latency_ms",
        weight: 0.3,
        role: Primary,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "cost_usd",
        weight: 0.2,
        role: Guard,
        max_regression_ratio: 0.05,
      },
    ],
    holdout: Some({
      enabled: true,
      suite_hash: None,
      manifest_sha256: None,
      min_cases: 1,
      max_case_regression_ratio: 0.02,
      max_aggregate_regression_ratio: 0.01,
      max_tail_regression_ratio: 0.15,
      scoring_mode: Some(GeometricMean),
      max_retests: 1,
    }),
    metrics: Some(specs),
    allow_pareto_tradeoff: Some(false),
  }
  // 1. Unknown target_metric rejected cleanly with zero proposal budget mutation
  let eng_unk = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  let _ = eng_unk.calibrate_baseline(
    "base-0",
    {
      "accuracy": mk(0.80, 0.004),
      "p95_latency_ms": mk(100.0, 0.6),
      "cost_usd": mk(0.020, 0.0004),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  let h_unk : @gate.Hypothesis = {
    ..make_hyp("h-unk", "indexing", 16.0, "unk"),
    target_metric: "recall_at_10",
    cross_bottleneck_reason: Some("secondary domain metric"),
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "no gain",
      guard_invariants: ["exact"],
    },
  }
  let props_before = eng_unk.status().proposals_used
  try eng_unk.propose(h_unk, timestamp_ms=3L) catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other => fail("expected ConfigMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected unknown target_metric rejection")
  }
  assert_eq(eng_unk.status().proposals_used, props_before)
  // 2. All 4 GPT table rows on heterogeneous multi-objective holdout + legacy block
  let cases_info : Array[(String, Double, Double, Double, Bool)] = [
    ("equal", 0.80, 100.0, 0.020, true),
    ("cost_over", 0.80, 100.0, 0.031, false),
    ("lat_and_cost_bad", 0.91, 160.0, 0.031, false),
    ("all_good", 0.91, 86.0, 0.018, true),
  ]
  for idx, row in cases_info {
    let (label, h_acc, h_lat, h_cost, expect_pass) = row
    let eng = @engine.ExperimentEngine::new(
      { ..cfg, session_id: "v062-mo-ho-\{label}", },
      timestamp_ms=1L,
    )
    let _ = eng.calibrate_baseline(
      "base-0",
      {
        "accuracy": mk(0.80, 0.004),
        "p95_latency_ms": mk(100.0, 0.6),
        "cost_usd": mk(0.020, 0.0004),
      },
      ["accuracy"],
      timestamp_ms=2L,
    )
    let h_ok : @gate.Hypothesis = {
      ..make_hyp("h-\{idx}", "indexing", 16.0, label),
      target_metric: "accuracy",
      falsification: {
        expected_direction: HigherIsBetter,
        min_expected_rel_gain: 0.05,
        falsify_if: "no gain",
        guard_invariants: ["exact"],
      },
    }
    assert_true(eng.propose(h_ok, timestamp_ms=3L) is Admitted(..))
    let dev = eng.evaluate_multi_objective(
      [
        {
          metric_id: "accuracy",
          a1: mk(0.80, 0.004),
          b: mk(0.91, 0.004),
          a2: mk(0.80, 0.004),
        },
        {
          metric_id: "p95_latency_ms",
          a1: mk(100.0, 0.6),
          b: mk(86.0, 0.6),
          a2: mk(100.0, 0.6),
        },
        {
          metric_id: "cost_usd",
          a1: mk(0.020, 0.0004),
          b: mk(0.020, 0.0004),
          a2: mk(0.020, 0.0004),
        },
      ],
      job_id="dev-\{idx}",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    debug_inspect(dev.final_decision, content="PendingHoldout")
    // Legacy single-direction holdout must be rejected
    try
      eng.evaluate_holdout(
        [
          {
            case_id: "priv_leak_name",
            weight: 1.0,
            role: Primary,
            accuracy_passed: true,
            accuracy_status: Some(Passed),
            max_regression_ratio: 0.02,
            a1: Array::make(21, 0.8),
            b: Array::make(21, 0.9),
            a2: Array::make(21, 0.8),
          },
        ],
        job_id="legacy-ho-\{idx}",
        timestamp_ms=5L,
      )
    catch {
      @engine.EngineError::ConfigMismatch(_) => ()
      other => fail("expected ConfigMismatch, got \{Repr(other)}")
    } noraise {
      _ => fail("expected legacy holdout rejection on MO session")
    }
    let ho_res = eng.evaluate_multi_objective_holdout(
      [
        {
          case_id: "secret_tenant_suite",
          weight: 1.0,
          accuracy_status: Some(Passed),
          paired_binary_measurements: None,
          measurements: [
            {
              metric_id: "accuracy",
              a1: Array::make(21, 0.80),
              b: Array::make(21, h_acc),
              a2: Array::make(21, 0.80),
            },
            {
              metric_id: "p95_latency_ms",
              a1: Array::make(21, 100.0),
              b: Array::make(21, h_lat),
              a2: Array::make(21, 100.0),
            },
            {
              metric_id: "cost_usd",
              a1: Array::make(21, 0.020),
              b: Array::make(21, h_cost),
              a2: Array::make(21, 0.020),
            },
          ],
        },
      ],
      job_id="mo-ho-\{idx}",
      timestamp_ms=6L,
    )
    assert_true(!ho_res.summary.contains("secret_tenant_suite"))
    assert_true(!eng.export_wal_jsonl().contains("secret_tenant_suite"))
    if expect_pass {
      debug_inspect(ho_res.verdict, content="Pass")
      debug_inspect(ho_res.final_decision, content="Promote")
    } else {
      debug_inspect(ho_res.verdict, content="Reject")
      assert_true(ho_res.final_decision is Revert(..))
    }
  }
  // 3. WAL Pareto frontier prefix recovery at BaselineCalibrated and PromotionApplied
  let no_ho_cfg : @engine.ExperimentConfig = {
    ..cfg,
    session_id: "v062-mo-frontier-rec",
    holdout: None,
  }
  let f_eng = @engine.ExperimentEngine::new(no_ho_cfg, timestamp_ms=1L)
  let _ = f_eng.calibrate_baseline(
    "base-0",
    {
      "accuracy": mk(0.80, 0.004),
      "p95_latency_ms": mk(100.0, 0.6),
      "cost_usd": mk(0.020, 0.0004),
    },
    ["accuracy"],
    timestamp_ms=2L,
  )
  let h_dom : @gate.Hypothesis = {
    ..make_hyp("h-dom", "indexing", 16.0, "dom"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "no gain",
      guard_invariants: ["exact"],
    },
  }
  assert_true(f_eng.propose(h_dom, timestamp_ms=3L) is Admitted(..))
  let _ = f_eng.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.004),
        b: mk(0.91, 0.004),
        a2: mk(0.80, 0.004),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.6),
        b: mk(86.0, 0.6),
        a2: mk(100.0, 0.6),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0004),
        b: mk(0.020, 0.0004),
        a2: mk(0.020, 0.0004),
      },
    ],
    job_id="dom-1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  let all_lines : Array[String] = []
  for ln in f_eng.export_wal_jsonl().split("\n") {
    let s = ln.to_owned()
    if !s.is_empty() {
      all_lines.push(s)
    }
  }
  // Truncate right after BaselineCalibrated (2 entries)
  let (r2, out2) = @engine.ExperimentEngine::recover_from_wal(
    no_ho_cfg,
    all_lines[:2].to_owned().join("\n") + "\n",
    timestamp_ms=50L,
  )
  debug_inspect(
    out2,
    content=(
      #|SettledCompletedEval(
      #|  job_id="base-0",
      #|  verdict="pareto_frontier_synced",
      #|)
    ),
  )
  inspect(r2.status().pareto_frontier.unwrap().length(), content="1")
  assert_eq(r2.status().pareto_frontier.unwrap()[0].snapshot_id, "base-0")
  // Truncate right after PromotionApplied (len - 1 entries, before ParetoFrontierUpdated)
  let (rp, outp) = @engine.ExperimentEngine::recover_from_wal(
    no_ho_cfg,
    all_lines[:all_lines.length() - 1].to_owned().join("\n") + "\n",
    timestamp_ms=51L,
  )
  debug_inspect(
    outp,
    content=(
      #|SettledCompletedEval(
      #|  job_id="best-1",
      #|  verdict="pareto_frontier_synced",
      #|)
    ),
  )
  assert_eq(rp.status().best_snapshot_id, Some("best-1"))
  inspect(rp.status().pareto_frontier.unwrap().length(), content="1")
  assert_eq(rp.status().pareto_frontier.unwrap()[0].snapshot_id, "best-1")
}

///|
test "v0.6.3: single-case MO holdout enforces aggregate gate, TOFU pins suite_hash across WAL reload, manifest_sha256 enforced, and ConstraintStat Max/Mean/Sum work in MO holdout" {
  let mk = (v : Double, s : Double) => {
    [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v + s * 0.2, v - s * 0.2, v]
  }
  let mk_specs = (cost_stat : @stat.ConstraintStat, cost_limit : Double) => {
    (
      [
        {
          metric_id: "accuracy",
          unit: "ratio",
          direction: HigherIsBetter,
          role: Objective,
          min_abs_gain: 0.01,
          min_rel_gain: 0.01,
          constraint_stat: None,
          modality: None,
          sample_unit: None,
        },
        {
          metric_id: "p95_latency_ms",
          unit: "ms",
          direction: LowerIsBetter,
          role: Objective,
          min_abs_gain: 1.0,
          min_rel_gain: 0.02,
          constraint_stat: None,
          modality: None,
          sample_unit: None,
        },
        {
          metric_id: "cost_usd",
          unit: "usd",
          direction: LowerIsBetter,
          role: HardConstraint(limit=cost_limit),
          min_abs_gain: 0.0,
          min_rel_gain: 0.0,
          constraint_stat: Some(cost_stat),
          modality: None,
          sample_unit: None,
        },
      ] : Array[@stat.MetricSpec])
  }
  let mk_mo_cfg = (
    sid : String,
    cost_stat : @stat.ConstraintStat,
    cost_limit : Double,
    manifest_opt : String?,
  ) => {
    let specs = mk_specs(cost_stat, cost_limit)
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        max_evals: 20,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "accuracy",
            weight: 0.5,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "p95_latency_ms",
            weight: 0.3,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "cost_usd",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
        ],
        holdout: Some({
          enabled: true,
          suite_hash: None,
          manifest_sha256: manifest_opt,
          min_cases: 1,
          max_case_regression_ratio: 0.02,
          max_aggregate_regression_ratio: 0.01,
          max_tail_regression_ratio: 0.15,
          scoring_mode: Some(GeometricMean),
          max_retests: 1,
        }),
        metrics: Some(specs),
        allow_pareto_tradeoff: Some(false),
      } : @engine.ExperimentConfig)
  }
  let setup_pending_mo = (cfg : @engine.ExperimentConfig) => {
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
    let _ = eng.calibrate_baseline(
      "base-0",
      {
        "accuracy": mk(0.80, 0.004),
        "p95_latency_ms": mk(100.0, 0.6),
        "cost_usd": mk(0.020, 0.0004),
      },
      ["accuracy"],
      timestamp_ms=2L,
    )
    let hyp : @gate.Hypothesis = {
      ..make_hyp("h-mo", "indexing", 16.0, "mo"),
      target_metric: "accuracy",
      falsification: {
        expected_direction: HigherIsBetter,
        min_expected_rel_gain: 0.02,
        falsify_if: "no gain",
        guard_invariants: ["ok"],
      },
    }
    assert_true(eng.propose(hyp, timestamp_ms=3L) is Admitted(..))
    let dev = eng.evaluate_multi_objective(
      [
        {
          metric_id: "accuracy",
          a1: mk(0.80, 0.004),
          b: mk(0.91, 0.004),
          a2: mk(0.80, 0.004),
        },
        {
          metric_id: "p95_latency_ms",
          a1: mk(100.0, 0.6),
          b: mk(86.0, 0.6),
          a2: mk(100.0, 0.6),
        },
        {
          metric_id: "cost_usd",
          a1: mk(0.020, 0.0004),
          b: mk(0.020, 0.0004),
          a2: mk(0.020, 0.0004),
        },
      ],
      job_id="dev-mo",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    debug_inspect(dev.final_decision, content="PendingHoldout")
    eng
  }
  let mk_cases = (
    n : Int32,
    prefix : String,
    acc_b : Double,
    cost_b_arr : Array[Double],
    lat_a2 : Double,
  ) => {
    let per = 42 / n
    let xs : Array[@engine.MultiObjectiveHoldoutCase] = []
    for i in 0..<n {
      let cb = if i == n - 1 { cost_b_arr } else { Array::make(per, 0.020) }
      xs.push({
        case_id: "\{prefix}\{i}",
        weight: 1.0,
        accuracy_status: Some(Passed),
        paired_binary_measurements: None,
        measurements: [
          {
            metric_id: "accuracy",
            a1: Array::make(per, 0.800),
            b: Array::make(per, acc_b),
            a2: Array::make(per, 0.800),
          },
          {
            metric_id: "p95_latency_ms",
            a1: Array::make(per, 100.0),
            b: Array::make(per, 100.0),
            a2: Array::make(per, lat_a2),
          },
          {
            metric_id: "cost_usd",
            a1: Array::make(cb.length(), 0.020),
            b: cb,
            a2: Array::make(cb.length(), 0.020),
          },
        ],
      })
    }
    xs
  }
  // 1. P1-1 partition invariance: 1x42, 2x21, 3x14 MUST all Reject with AggregateRegression
  for n in [1, 2, 3] {
    let eng = setup_pending_mo(mk_mo_cfg("v063-part-\{n}", Median, 0.025, None))
    let cs = mk_cases(n, "HO_p_", 0.788, Array::make(42 / n, 0.020), 100.0)
    let res = eng.evaluate_multi_objective_holdout(
      cs,
      job_id="ho-p-\{n}",
      timestamp_ms=5L,
    )
    debug_inspect(res.verdict, content="Reject")
    debug_inspect(res.category, content="AggregateRegression")
  }
  // 2. TOFU default suite_hash auto-pinning persists across WAL reload
  let tofu_cfg = mk_mo_cfg("v063-tofu", Median, 0.025, None)
  let tofu_eng = setup_pending_mo(tofu_cfg)
  let first_cs = mk_cases(2, "HO_orig_", 0.800, Array::make(21, 0.020), 135.0)
  let r_drift = tofu_eng.evaluate_multi_objective_holdout(
    first_cs,
    job_id="ho-t1",
    timestamp_ms=5L,
  )
  debug_inspect(r_drift.verdict, content="Retest")
  debug_inspect(r_drift.category, content="ControlDrift")
  assert_eq(
    tofu_eng.status().pinned_holdout_suite_hash,
    Some(@engine.compute_mo_holdout_suite_hash(first_cs)),
  )
  let reloaded = @engine.ExperimentEngine::load_from_wal(
    tofu_cfg,
    tofu_eng.export_wal_jsonl(),
  )
  assert_eq(
    reloaded.status().pinned_holdout_suite_hash,
    Some(@engine.compute_mo_holdout_suite_hash(first_cs)),
  )
  let swap_cs = mk_cases(2, "HO_swap_", 0.800, Array::make(21, 0.020), 100.0)
  let r_swap = reloaded.evaluate_multi_objective_holdout(
    swap_cs,
    job_id="ho-t2",
    timestamp_ms=6L,
  )
  debug_inspect(r_swap.verdict, content="Reject")
  debug_inspect(r_swap.category, content="SuiteHashMismatch")
  // 3. Optional manifest_sha256 rejects missing/mismatched manifest and accepts matching manifest
  let m_cfg = mk_mo_cfg("v063-manifest", Median, 0.025, Some("deadbeef-v1"))
  let m_eng1 = setup_pending_mo(m_cfg)
  let m_cs = mk_cases(2, "HO_m_", 0.800, Array::make(21, 0.020), 100.0)
  let r_no_m = m_eng1.evaluate_multi_objective_holdout(
    m_cs,
    job_id="ho-m1",
    timestamp_ms=5L,
  )
  debug_inspect(r_no_m.verdict, content="Reject")
  debug_inspect(r_no_m.category, content="SuiteHashMismatch")
  let m_eng2 = setup_pending_mo(m_cfg)
  let r_ok_m = m_eng2.evaluate_multi_objective_holdout(
    m_cs,
    job_id="ho-m2",
    manifest_sha256="deadbeef-v1",
    timestamp_ms=5L,
  )
  debug_inspect(r_ok_m.verdict, content="Pass")
  // 4. ConstraintStat Max rejects single $0.75 spike, Mean rejects spike, Sum is partition-invariant (1x42 & 3x14 both Reject)
  let spike_arr = Array::make(21, 0.020)
  spike_arr[20] = 0.750
  let max_eng = setup_pending_mo(mk_mo_cfg("v063-max", Max, 0.025, None))
  let r_max = max_eng.evaluate_multi_objective_holdout(
    mk_cases(2, "HO_sp_", 0.800, spike_arr, 100.0),
    job_id="ho-max",
    timestamp_ms=5L,
  )
  debug_inspect(r_max.verdict, content="Reject")
  debug_inspect(r_max.category, content="CaseRegression")
  for n in [1, 3] {
    let sum_eng = setup_pending_mo(mk_mo_cfg("v063-sum-\{n}", Sum, 0.80, None))
    let r_sum = sum_eng.evaluate_multi_objective_holdout(
      mk_cases(n, "HO_sum_", 0.800, Array::make(42 / n, 0.020), 100.0),
      job_id="ho-sum-\{n}",
      timestamp_ms=5L,
    )
    // 42 * 0.020 = 0.840 > 0.80 regardless of 1x42 vs 3x14 partition
    debug_inspect(r_sum.verdict, content="Reject")
    debug_inspect(r_sum.category, content="CaseRegression")
  }
}

///|
test "v0.7.0: baseline ConstraintStat parity, infeasible baseline gating, order-invariant Sum holdout, and unified paired-binary+continuous Dev/Holdout/WAL" {
  let mk = (v : Double, s : Double) => {
    [v, v + s, v - s, v + s * 0.5, v - s * 0.5, v + s * 0.2, v - s * 0.2, v]
  }
  let mk_specs = (cost_stat : @stat.ConstraintStat, cost_limit : Double) => {
    (
      [
        {
          metric_id: "accuracy",
          unit: "ratio",
          direction: HigherIsBetter,
          role: Objective,
          min_abs_gain: 0.01,
          min_rel_gain: 0.01,
          constraint_stat: None,
          modality: None,
          sample_unit: None,
        },
        {
          metric_id: "p95_latency_ms",
          unit: "ms",
          direction: LowerIsBetter,
          role: Objective,
          min_abs_gain: 1.0,
          min_rel_gain: 0.02,
          constraint_stat: None,
          modality: None,
          sample_unit: None,
        },
        {
          metric_id: "cost_usd",
          unit: "usd",
          direction: LowerIsBetter,
          role: HardConstraint(limit=cost_limit),
          min_abs_gain: 0.0,
          min_rel_gain: 0.0,
          constraint_stat: Some(cost_stat),
          modality: None,
          sample_unit: None,
        },
      ] : Array[@stat.MetricSpec])
  }
  let mk_cfg = (
    sid : String,
    cost_stat : @stat.ConstraintStat,
    cost_limit : Double,
    goal : Double?,
    ho : Bool,
  ) => {
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        goal_metric: goal,
        max_evals: 20,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "accuracy",
            weight: 0.5,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "p95_latency_ms",
            weight: 0.3,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "cost_usd",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
        ],
        holdout: if ho {
          Some({
            enabled: true,
            suite_hash: None,
            manifest_sha256: None,
            min_cases: 1,
            max_case_regression_ratio: 0.02,
            max_aggregate_regression_ratio: 0.01,
            max_tail_regression_ratio: 0.15,
            scoring_mode: Some(GeometricMean),
            max_retests: 1,
          })
        } else {
          None
        },
        metrics: Some(mk_specs(cost_stat, cost_limit)),
        allow_pareto_tradeoff: Some(true),
      } : @engine.ExperimentConfig)
  }

  // 1. Baseline vs candidate ConstraintStat parity (Max 0.750 & Sum 0.420) + line-2 WAL prefix recovery
  let spike21 = Array::make(21, 0.020)
  spike21[20] = 0.750
  let max_cfg = mk_cfg("v070-max-parity", Max, 0.025, None, false)
  let max_eng = @engine.ExperimentEngine::new(max_cfg, timestamp_ms=1L)
  let _ = max_eng.calibrate_baseline(
    "b0",
    {
      "accuracy": Array::make(21, 0.80),
      "p95_latency_ms": Array::make(21, 100.0),
      "cost_usd": spike21,
    },
    ["cost_usd"],
    timestamp_ms=2L,
  )
  assert_eq(max_eng.status().baseline_feasible, Some(false))
  assert_eq(max_eng.status().best_snapshot_feasible, Some(false))
  assert_eq(
    max_eng.status().baseline_constraint_values.unwrap()["cost_usd"],
    0.750,
  )
  assert_eq(max_eng.status().pareto_frontier.unwrap_or([]).length(), 0)
  let wal_lines = max_eng
    .export_wal_jsonl()
    .split("\n")
    .map(v => v.to_owned())
    .collect()
  let prefix2 = wal_lines[0] + "\n" + wal_lines[1] + "\n"
  let rec2 = @engine.ExperimentEngine::load_from_wal(max_cfg, prefix2)
  assert_eq(rec2.status().baseline_feasible, Some(false))
  assert_eq(rec2.status().pareto_frontier.unwrap_or([]).length(), 0)
  assert_eq(
    rec2.status().baseline_constraint_values.unwrap()["cost_usd"],
    0.750,
  )

  let sum_cfg = mk_cfg("v070-sum-parity", Sum, 0.025, None, false)
  let sum_eng = @engine.ExperimentEngine::new(sum_cfg, timestamp_ms=1L)
  let _ = sum_eng.calibrate_baseline(
    "b0",
    {
      "accuracy": Array::make(21, 0.80),
      "p95_latency_ms": Array::make(21, 100.0),
      "cost_usd": Array::make(21, 0.020),
    },
    ["cost_usd"],
    timestamp_ms=2L,
  )
  assert_eq(sum_eng.status().baseline_feasible, Some(false))
  assert_true(
    (sum_eng.status().baseline_constraint_values.unwrap()["cost_usd"] - 0.420).abs() <
    1.0e-12,
  )

  // 2. Infeasible baseline with max_base_goal stays Ready, then halts GoalReached only after feasible candidate promotes
  let goal_cfg = mk_cfg("v070-max-base-goal", Max, 0.025, Some(0.75), false)
  let goal_eng = @engine.ExperimentEngine::new(goal_cfg, timestamp_ms=1L)
  let _ = goal_eng.calibrate_baseline(
    "b0",
    {
      "accuracy": Array::make(21, 0.80),
      "p95_latency_ms": Array::make(21, 100.0),
      "cost_usd": spike21,
    },
    ["accuracy", "cost_usd"],
    timestamp_ms=2L,
  )
  debug_inspect(goal_eng.status().phase, content="Ready")
  assert_eq(goal_eng.status().baseline_feasible, Some(false))
  assert_eq(goal_eng.status().pareto_frontier.unwrap_or([]).length(), 0)
  let goal_reloaded = @engine.ExperimentEngine::load_from_wal(
    goal_cfg,
    goal_eng.export_wal_jsonl(),
  )
  debug_inspect(goal_reloaded.status().phase, content="Ready")
  // (a) Propose and cancel a candidate -> stays Ready with best_snapshot_feasible == Some(false)
  let h_cancel : @gate.Hypothesis = {
    ..make_hyp("h-cancel", "caching", 32.0, "cancel after infeasible base"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["ok"],
    },
  }
  assert_true(goal_reloaded.propose(h_cancel, timestamp_ms=3L) is Admitted(..))
  goal_reloaded.cancel_candidate("abort test", timestamp_ms=4L)
  debug_inspect(goal_reloaded.status().phase, content="Ready")
  assert_eq(goal_reloaded.status().best_snapshot_feasible, Some(false))
  // (b) Propose an infeasible candidate that reverts -> stays Ready (must NOT halt GoalReached)
  let h_infeas : @gate.Hypothesis = {
    ..make_hyp("h-infeas", "caching", 48.0, "still has cost spike"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["ok"],
    },
  }
  assert_true(goal_reloaded.propose(h_infeas, timestamp_ms=5L) is Admitted(..))
  let infeas_dev = goal_reloaded.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: Array::make(21, 0.80),
        b: Array::make(21, 0.90),
        a2: Array::make(21, 0.80),
      },
      {
        metric_id: "p95_latency_ms",
        a1: Array::make(21, 100.0),
        b: Array::make(21, 86.0),
        a2: Array::make(21, 100.0),
      },
      {
        metric_id: "cost_usd",
        a1: Array::make(21, 0.020),
        b: spike21,
        a2: Array::make(21, 0.020),
      },
    ],
    job_id="infeas-1",
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  assert_true(infeas_dev.final_decision is Revert(..))
  debug_inspect(goal_reloaded.status().phase, content="Ready")
  assert_eq(goal_reloaded.status().best_snapshot_feasible, Some(false))
  // (c) Propose feasible candidate -> promotes -> best_snapshot_feasible == Some(true) & GoalReached
  let h_fix : @gate.Hypothesis = {
    ..make_hyp("h-fix-cost", "indexing", 16.0, "fix cost spike"),
    target_metric: "accuracy",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["ok"],
    },
  }
  assert_true(goal_reloaded.propose(h_fix, timestamp_ms=7L) is Admitted(..))
  let fix_dev = goal_reloaded.evaluate_multi_objective(
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.004),
        b: mk(0.90, 0.004),
        a2: mk(0.80, 0.004),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.6),
        b: mk(86.0, 0.6),
        a2: mk(100.0, 0.6),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0004),
        b: mk(0.020, 0.0004),
        a2: mk(0.020, 0.0004),
      },
    ],
    job_id="fix-1",
    accuracy_status=Passed,
    timestamp_ms=8L,
  )
  debug_inspect(fix_dev.final_decision, content="Promote")
  assert_eq(goal_reloaded.status().best_snapshot_feasible, Some(true))
  debug_inspect(goal_reloaded.status().halt_kind, content="Some(GoalReached)")

  // 3. Order-invariant Sum MO holdout: 21*0.01 + 21*0.09 vs 2.10 passes both orders; 42*0.02 passes 0.84 across 1x42/2x21/3x14 and rejects 0.83/0.839999
  let mk_pending = (cfg : @engine.ExperimentConfig) => {
    let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
    let _ = eng.calibrate_baseline(
      "b0",
      {
        "accuracy": mk(0.80, 0.004),
        "p95_latency_ms": mk(100.0, 0.6),
        "cost_usd": mk(0.020, 0.0004),
      },
      ["accuracy"],
      timestamp_ms=2L,
    )
    let hyp : @gate.Hypothesis = {
      ..make_hyp("h-sum", "indexing", 16.0, "sum check"),
      target_metric: "accuracy",
      falsification: {
        expected_direction: HigherIsBetter,
        min_expected_rel_gain: 0.02,
        falsify_if: "no gain",
        guard_invariants: ["ok"],
      },
    }
    assert_true(eng.propose(hyp, timestamp_ms=3L) is Admitted(..))
    let d = eng.evaluate_multi_objective(
      [
        {
          metric_id: "accuracy",
          a1: mk(0.80, 0.004),
          b: mk(0.91, 0.004),
          a2: mk(0.80, 0.004),
        },
        {
          metric_id: "p95_latency_ms",
          a1: mk(100.0, 0.6),
          b: mk(86.0, 0.6),
          a2: mk(100.0, 0.6),
        },
        {
          metric_id: "cost_usd",
          a1: mk(0.020, 0.0004),
          b: mk(0.020, 0.0004),
          a2: mk(0.020, 0.0004),
        },
      ],
      job_id="d-sum",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    debug_inspect(d.final_decision, content="PendingHoldout")
    eng
  }
  for rev in [false, true] {
    let eng = mk_pending(mk_cfg("v070-sum-rev-\{rev}", Sum, 2.10, None, true))
    let c1 : @engine.MultiObjectiveHoldoutCase = {
      case_id: "case_A",
      weight: 1.0,
      accuracy_status: Some(Passed),
      paired_binary_measurements: None,
      measurements: [
        {
          metric_id: "accuracy",
          a1: Array::make(21, 0.80),
          b: Array::make(21, 0.80),
          a2: Array::make(21, 0.80),
        },
        {
          metric_id: "p95_latency_ms",
          a1: Array::make(21, 100.0),
          b: Array::make(21, 100.0),
          a2: Array::make(21, 100.0),
        },
        {
          metric_id: "cost_usd",
          a1: Array::make(21, 0.01),
          b: Array::make(21, 0.01),
          a2: Array::make(21, 0.01),
        },
      ],
    }
    let c2 : @engine.MultiObjectiveHoldoutCase = {
      case_id: "case_B",
      weight: 1.0,
      accuracy_status: Some(Passed),
      paired_binary_measurements: None,
      measurements: [
        {
          metric_id: "accuracy",
          a1: Array::make(21, 0.80),
          b: Array::make(21, 0.80),
          a2: Array::make(21, 0.80),
        },
        {
          metric_id: "p95_latency_ms",
          a1: Array::make(21, 100.0),
          b: Array::make(21, 100.0),
          a2: Array::make(21, 100.0),
        },
        {
          metric_id: "cost_usd",
          a1: Array::make(21, 0.09),
          b: Array::make(21, 0.09),
          a2: Array::make(21, 0.09),
        },
      ],
    }
    let res = eng.evaluate_multi_objective_holdout(
      if rev {
        [c2, c1]
      } else {
        [c1, c2]
      },
      job_id="ho-rev-\{rev}",
      timestamp_ms=5L,
    )
    debug_inspect(res.verdict, content="Pass")
  }
  for lim in [0.83, 0.839999, 0.84] {
    for n in [1, 2, 3] {
      let eng = mk_pending(mk_cfg("v070-s-\{lim}-\{n}", Sum, lim, None, true))
      let per = 42 / n
      let cs : Array[@engine.MultiObjectiveHoldoutCase] = []
      for i in 0..<n {
        cs.push({
          case_id: "p_\{i}",
          weight: 1.0,
          accuracy_status: Some(Passed),
          paired_binary_measurements: None,
          measurements: [
            {
              metric_id: "accuracy",
              a1: Array::make(per, 0.80),
              b: Array::make(per, 0.80),
              a2: Array::make(per, 0.80),
            },
            {
              metric_id: "p95_latency_ms",
              a1: Array::make(per, 100.0),
              b: Array::make(per, 100.0),
              a2: Array::make(per, 100.0),
            },
            {
              metric_id: "cost_usd",
              a1: Array::make(per, 0.02),
              b: Array::make(per, 0.02),
              a2: Array::make(per, 0.02),
            },
          ],
        })
      }
      let r = eng.evaluate_multi_objective_holdout(
        cs,
        job_id="ho-s-\{lim}-\{n}",
        timestamp_ms=5L,
      )
      if lim >= 0.84 {
        debug_inspect(r.verdict, content="Pass")
      } else {
        debug_inspect(r.verdict, content="Reject")
      }
    }
  }

  // 4. Unified paired-binary + continuous + scalar Max Dev + Private Holdout + WAL recovery
  let mk_uni_cfg = (sid : String, cap : Double) => {
    let specs : Array[@stat.MetricSpec] = [
      {
        metric_id: "hit_at_5",
        unit: "ratio",
        direction: HigherIsBetter,
        role: Objective,
        min_abs_gain: 0.01,
        min_rel_gain: 0.01,
        constraint_stat: None,
        modality: None,
        sample_unit: None,
      },
      {
        metric_id: "query_latency_ms",
        unit: "ms",
        direction: LowerIsBetter,
        role: GuardConstraint(max_regression_ratio=0.10),
        min_abs_gain: 0.0,
        min_rel_gain: 0.0,
        constraint_stat: None,
        modality: None,
        sample_unit: None,
      },
      {
        metric_id: "index_bytes",
        unit: "bytes",
        direction: LowerIsBetter,
        role: HardConstraint(limit=cap),
        min_abs_gain: 0.0,
        min_rel_gain: 0.0,
        constraint_stat: Some(Max),
        modality: None,
        sample_unit: None,
      },
    ]
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        max_evals: 20,
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=80,
        ),
        cases: [
          {
            case_id: "hit_at_5",
            weight: 0.6,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "query_latency_ms",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.10,
          },
          {
            case_id: "index_bytes",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.05,
          },
        ],
        holdout: Some({
          enabled: true,
          suite_hash: None,
          manifest_sha256: None,
          min_cases: 1,
          max_case_regression_ratio: 0.02,
          max_aggregate_regression_ratio: 0.01,
          max_tail_regression_ratio: 0.15,
          scoring_mode: Some(GeometricMean),
          max_retests: 1,
        }),
        metrics: Some(specs),
        allow_pareto_tradeoff: Some(false),
      } : @engine.ExperimentConfig)
  }
  for row in [(2_000_000.0, false), (8_000_000.0, true)] {
    let (cap, should_pass) = row
    let ucfg = mk_uni_cfg("v070-uni-\{cap}", cap)
    let ueng = @engine.ExperimentEngine::new(ucfg, timestamp_ms=1L)
    let _ = ueng.calibrate_baseline(
      "b0",
      {
        "hit_at_5": Array::make(6, 0.49),
        "query_latency_ms": Array::make(6, 10.0),
        "index_bytes": [800_000.0],
      },
      ["hit_at_5"],
      timestamp_ms=2L,
    )
    let uhyp : @gate.Hypothesis = {
      ..make_hyp("h-uni", "indexing", 16.0, "bm25"),
      target_metric: "hit_at_5",
      falsification: {
        expected_direction: HigherIsBetter,
        min_expected_rel_gain: 0.02,
        falsify_if: "no gain",
        guard_invariants: ["exact"],
      },
    }
    assert_true(ueng.propose(uhyp, timestamp_ms=3L) is Admitted(..))
    let udev = ueng.evaluate_multi_objective(
      [
        {
          metric_id: "query_latency_ms",
          a1: Array::make(8, 10.0),
          b: Array::make(8, 10.1),
          a2: Array::make(8, 10.0),
        },
        {
          metric_id: "index_bytes",
          a1: [800_000.0],
          b: [5_000_000.0],
          a2: [800_000.0],
        },
      ],
      paired_binary_measurements=[
        {
          metric_id: "hit_at_5",
          counts: {
            both_pass: 120,
            base_only_pass: 8,
            cand_only_pass: 62,
            both_fail: 90,
          },
          union_items: None,
          missing_in_candidate: None,
          missing_in_baseline: None,
          min_coverage: None,
        },
      ],
      job_id="u-dev",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    if !should_pass {
      assert_true(udev.final_decision is Revert(..))
    } else {
      debug_inspect(udev.final_decision, content="PendingHoldout")
      let uho = ueng.evaluate_multi_objective_holdout(
        [
          {
            case_id: "secret_rag_split",
            weight: 1.0,
            accuracy_status: Some(Passed),
            measurements: [
              {
                metric_id: "query_latency_ms",
                a1: Array::make(8, 10.0),
                b: Array::make(8, 10.0),
                a2: Array::make(8, 10.0),
              },
              {
                metric_id: "index_bytes",
                a1: [800_000.0],
                b: [5_000_000.0],
                a2: [800_000.0],
              },
            ],
            paired_binary_measurements: Some([
              {
                metric_id: "hit_at_5",
                counts: {
                  both_pass: 129,
                  base_only_pass: 11,
                  cand_only_pass: 73,
                  both_fail: 87,
                },
                union_items: None,
                missing_in_candidate: None,
                missing_in_baseline: None,
                min_coverage: None,
              },
            ]),
          },
        ],
        job_id="u-ho",
        timestamp_ms=5L,
      )
      debug_inspect(uho.verdict, content="Pass")
      assert_true(!uho.summary.contains("secret_rag_split"))
      let ure = @engine.ExperimentEngine::load_from_wal(
        ucfg,
        ueng.export_wal_jsonl(),
      )
      assert_eq(ure.status().promotions_count, 1)
    }
  }
  // Paired-binary pooled AggregateRegression across 2 private cases (100->98, 2% > 1% aggregate cap? wait: 2% case cap, 1% agg cap -> 1.5% drops!)
  let reg_cfg = mk_uni_cfg("v070-uni-agg-reg", 8_000_000.0)
  let reg_eng = @engine.ExperimentEngine::new(reg_cfg, timestamp_ms=1L)
  let _ = reg_eng.calibrate_baseline(
    "b0",
    {
      "hit_at_5": Array::make(6, 0.49),
      "query_latency_ms": Array::make(6, 10.0),
      "index_bytes": [800_000.0],
    },
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  let rhyp : @gate.Hypothesis = {
    ..make_hyp("h-reg", "indexing", 16.0, "agg reg"),
    target_metric: "hit_at_5",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["exact"],
    },
  }
  assert_true(reg_eng.propose(rhyp, timestamp_ms=3L) is Admitted(..))
  let rdev = reg_eng.evaluate_multi_objective(
    [
      {
        metric_id: "query_latency_ms",
        a1: Array::make(8, 10.0),
        b: Array::make(8, 10.0),
        a2: Array::make(8, 10.0),
      },
      {
        metric_id: "index_bytes",
        a1: [800_000.0],
        b: [5_000_000.0],
        a2: [800_000.0],
      },
    ],
    paired_binary_measurements=[
      {
        metric_id: "hit_at_5",
        counts: {
          both_pass: 120,
          base_only_pass: 8,
          cand_only_pass: 62,
          both_fail: 90,
        },
        union_items: None,
        missing_in_candidate: None,
        missing_in_baseline: None,
        min_coverage: None,
      },
    ],
    job_id="r-dev",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(rdev.final_decision, content="PendingHoldout")
  let r_ho = reg_eng.evaluate_multi_objective_holdout(
    [
      {
        case_id: "priv_pb_1",
        weight: 1.0,
        accuracy_status: Some(Passed),
        measurements: [
          {
            metric_id: "query_latency_ms",
            a1: Array::make(8, 10.0),
            b: Array::make(8, 10.0),
            a2: Array::make(8, 10.0),
          },
          {
            metric_id: "index_bytes",
            a1: [800_000.0],
            b: [5_000_000.0],
            a2: [800_000.0],
          },
        ],
        paired_binary_measurements: Some([
          {
            metric_id: "hit_at_5",
            counts: {
              both_pass: 7880,
              base_only_pass: 120,
              cand_only_pass: 0,
              both_fail: 2000,
            },
            union_items: None,
            missing_in_candidate: None,
            missing_in_baseline: None,
            min_coverage: None,
          },
        ]),
      },
    ],
    job_id="r-ho",
    timestamp_ms=5L,
  )
  debug_inspect(r_ho.verdict, content="Reject")
  debug_inspect(r_ho.category, content="AggregateRegression")
}

///|
test "v0.7.1: cross-phase MetricModality contract (calibration non-pin, explicit reject, TOFU confirm/holdout/retry after WAL reload, legacy untyped WAL)" {
  let mk_specs = (explicit : Bool) => {
    (
      [
        {
          metric_id: "hit_at_5",
          unit: "ratio",
          direction: HigherIsBetter,
          role: Objective,
          min_abs_gain: 0.01,
          min_rel_gain: 0.0,
          constraint_stat: None,
          modality: if explicit {
            Some(PairedBinary)
          } else {
            None
          },
          sample_unit: if explicit {
            Some("per_query")
          } else {
            None
          },
        },
        {
          metric_id: "query_latency_ms",
          unit: "ms",
          direction: LowerIsBetter,
          role: HardConstraint(limit=30.0),
          min_abs_gain: 0.0,
          min_rel_gain: 0.0,
          constraint_stat: Some(Median),
          modality: if explicit {
            Some(ContinuousAba)
          } else {
            None
          },
          sample_unit: if explicit {
            Some("batch_pass")
          } else {
            None
          },
        },
        {
          metric_id: "index_bytes",
          unit: "bytes",
          direction: LowerIsBetter,
          role: HardConstraint(limit=3_000_000.0),
          min_abs_gain: 0.0,
          min_rel_gain: 0.0,
          constraint_stat: Some(Max),
          modality: if explicit {
            Some(DeterministicScalar)
          } else {
            None
          },
          sample_unit: if explicit {
            Some("doc_csr_snapshot")
          } else {
            None
          },
        },
      ] : Array[@stat.MetricSpec])
  }
  let mk_cfg = (
    sid : String,
    explicit : Bool,
    confirm : Bool,
    holdout_on : Bool,
  ) => {
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        max_evals: 20,
        require_confirmation_run: Some(confirm),
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "hit_at_5",
            weight: 0.6,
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
        ],
        holdout: if holdout_on {
          Some({
            enabled: true,
            suite_hash: None,
            manifest_sha256: None,
            min_cases: 1,
            max_case_regression_ratio: 0.02,
            max_aggregate_regression_ratio: 0.02,
            max_tail_regression_ratio: 0.20,
            scoring_mode: Some(GeometricMean),
            max_retests: 1,
          })
        } else {
          None
        },
        metrics: Some(mk_specs(explicit)),
        allow_pareto_tradeoff: Some(false),
      } : @engine.ExperimentConfig)
  }
  let cal_map : Map[String, Array[Double]] = {
    "hit_at_5": Array::make(6, 0.5),
    "query_latency_ms": Array::make(10, 5.0),
    "index_bytes": [368_608.0],
  }
  let mk_hyp = (id : String, bs : Double) => {
    (
      {
        ..make_hyp(id, "indexing", bs, id),
        target_metric: "hit_at_5",
        falsification: {
          expected_direction: HigherIsBetter,
          min_expected_rel_gain: 0.02,
          falsify_if: "no gain",
          guard_invariants: ["ok"],
        },
      } : @gate.Hypothesis)
  }
  let dev_cont_ok : Array[@stat.MetricMeasurement] = [
    {
      metric_id: "query_latency_ms",
      a1: Array::make(10, 5.0),
      b: Array::make(10, 5.0),
      a2: Array::make(10, 5.0),
    },
    {
      metric_id: "index_bytes",
      a1: [368_608.0],
      b: [2_715_312.0],
      a2: [368_608.0],
    },
  ]
  let dev_pb_win : Array[@stat.PairedBinaryMetricMeasurement] = [
    {
      metric_id: "hit_at_5",
      counts: {
        both_pass: 490,
        base_only_pass: 10,
        cand_only_pass: 110,
        both_fail: 390,
      },
      union_items: None,
      missing_in_candidate: None,
      missing_in_baseline: None,
      min_coverage: None,
    },
  ]

  // (a) Calibration with repeated summary values never infers/pins modalities
  let cfg_unp = mk_cfg("v071-unp-cal", false, false, true)
  let eng_unp = @engine.ExperimentEngine::new(cfg_unp, timestamp_ms=1L)
  let _ = eng_unp.calibrate_baseline(
    "b0",
    cal_map,
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_eq(eng_unp.status().pinned_metric_modalities, None)

  // (b) Explicit MetricSpec.modality rejects wrong modality on first dev eval with zero eval budget spent
  let cfg_exp = mk_cfg("v071-exp", true, false, false)
  let eng_exp = @engine.ExperimentEngine::new(cfg_exp, timestamp_ms=1L)
  let _ = eng_exp.calibrate_baseline(
    "b0",
    cal_map,
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_eq(
    eng_exp.status().pinned_metric_modalities.unwrap()["hit_at_5"],
    @stat.MetricModality::PairedBinary,
  )
  assert_true(
    eng_exp.propose(mk_hyp("h-bad", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let evals_before = eng_exp.status().evals_used
  try {
    let _ = eng_exp.evaluate_multi_objective(
      [
        {
          metric_id: "hit_at_5",
          a1: Array::make(10, 0.5),
          b: Array::make(10, 0.65),
          a2: Array::make(10, 0.5),
        },
        dev_cont_ok[0],
        dev_cont_ok[1],
      ],
      job_id="bad-dev",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    fail("expected ConfigMismatch on explicit modality mismatch")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  assert_eq(eng_exp.status().evals_used, evals_before)

  // (c1) Unpinned config TOFU-binds modality from first dev eval and rejects swap on confirmation run
  let cfg_conf = mk_cfg("v071-conf", false, true, false)
  let eng_conf = @engine.ExperimentEngine::new(cfg_conf, timestamp_ms=1L)
  let _ = eng_conf.calibrate_baseline(
    "b0",
    cal_map,
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_conf.propose(mk_hyp("h-c", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let d_conf = eng_conf.evaluate_multi_objective(
    dev_cont_ok,
    paired_binary_measurements=dev_pb_win,
    job_id="c-dev",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(d_conf.final_decision, content="PendingConfirmation")
  let eng_conf_re = @engine.ExperimentEngine::load_from_wal(
    cfg_conf,
    eng_conf.export_wal_jsonl(),
  )
  assert_eq(
    eng_conf_re.status().pinned_metric_modalities.unwrap()["hit_at_5"],
    @stat.MetricModality::PairedBinary,
  )
  let c_job = eng_conf_re.start_eval(job_id="c-bad", timestamp_ms=5L)
  try {
    let _ = eng_conf_re.evaluate_multi_objective(
      [
        {
          metric_id: "hit_at_5",
          a1: Array::make(10, 0.5),
          b: Array::make(10, 0.65),
          a2: Array::make(10, 0.5),
        },
        dev_cont_ok[0],
        dev_cont_ok[1],
      ],
      job_id=c_job,
      accuracy_status=Passed,
      timestamp_ms=6L,
    )
    fail("expected ConfigMismatch on confirmation modality switch")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  assert_eq(eng_conf_re.status().promotions_count, 0)

  // (c2) Unpinned TOFU rejects 100x10 batch-mean switch on holdout (where median stays 0.90!)
  assert_true(
    eng_unp.propose(mk_hyp("h-ho", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let d_ho = eng_unp.evaluate_multi_objective(
    dev_cont_ok,
    paired_binary_measurements=dev_pb_win,
    job_id="ho-dev",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(d_ho.final_decision, content="PendingHoldout")
  let eng_ho_re = @engine.ExperimentEngine::load_from_wal(
    cfg_unp,
    eng_unp.export_wal_jsonl(),
  )
  let batch_a = Array::make(100, 0.9)
  let batch_b = Array::make(100, 0.9)
  for i in 0..<20 {
    batch_b[i * 5] = 0.1
  }
  try {
    let _ = eng_ho_re.evaluate_multi_objective_holdout(
      [
        {
          case_id: "synthetic-a",
          weight: 1.0,
          accuracy_status: Some(Passed),
          paired_binary_measurements: None,
          measurements: [
            { metric_id: "hit_at_5", a1: batch_a, b: batch_b, a2: batch_a, },
            dev_cont_ok[0],
            dev_cont_ok[1],
          ],
        },
      ],
      job_id="ho-batch-bad",
      timestamp_ms=5L,
    )
    fail("expected ConfigMismatch on batch-mean holdout switch")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  assert_eq(eng_ho_re.status().promotions_count, 0)
  assert_eq(eng_ho_re.status().pinned_holdout_suite_hash, None)

  // (c3) Holdout retry after WAL reload rejects continuous rates without burning retry quota
  let cfg_rt = mk_cfg("v071-retry", false, false, true)
  let eng_rt = @engine.ExperimentEngine::new(cfg_rt, timestamp_ms=1L)
  let _ = eng_rt.calibrate_baseline(
    "b0",
    cal_map,
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_true(
    eng_rt.propose(mk_hyp("h-rt", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let _ = eng_rt.evaluate_multi_objective(
    dev_cont_ok,
    paired_binary_measurements=dev_pb_win,
    job_id="rt-dev",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  let pb_tie_case : @engine.MultiObjectiveHoldoutCase = {
    case_id: "synthetic-a",
    weight: 1.0,
    accuracy_status: Some(Passed),
    measurements: dev_cont_ok,
    paired_binary_measurements: Some([
      {
        metric_id: "hit_at_5",
        counts: {
          both_pass: 100,
          base_only_pass: 50,
          cand_only_pass: 50,
          both_fail: 100,
        },
        union_items: None,
        missing_in_candidate: None,
        missing_in_baseline: None,
        min_coverage: None,
      },
    ]),
  }
  let rt1 = eng_rt.evaluate_multi_objective_holdout(
    [pb_tie_case],
    job_id="rt-1",
    timestamp_ms=5L,
  )
  debug_inspect(rt1.verdict, content="Retest")
  let eng_rt_re = @engine.ExperimentEngine::load_from_wal(
    cfg_rt,
    eng_rt.export_wal_jsonl(),
  )
  try {
    let _ = eng_rt_re.evaluate_multi_objective_holdout(
      [
        {
          case_id: "synthetic-a",
          weight: 1.0,
          accuracy_status: Some(Passed),
          paired_binary_measurements: None,
          measurements: [
            {
              metric_id: "hit_at_5",
              a1: Array::make(21, 0.5),
              b: Array::make(21, 0.5),
              a2: Array::make(21, 0.5),
            },
            dev_cont_ok[0],
            dev_cont_ok[1],
          ],
        },
      ],
      job_id="rt-bad-rates",
      timestamp_ms=6L,
    )
    fail("expected ConfigMismatch on retry rates switch")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  // Valid paired retry still executes and exhausts retests -> Reject / Revert
  let rt2 = eng_rt_re.evaluate_multi_objective_holdout(
    [pb_tie_case],
    job_id="rt-2",
    timestamp_ms=7L,
  )
  debug_inspect(rt2.verdict, content="Reject")
  assert_eq(eng_rt_re.status().promotions_count, 0)

  // (d) Legacy WAL with untyped MetricEvaluation replays Clean yet rejects new dev eval
  let leg_cfg = mk_cfg("v071-legacy-untyped", false, false, false)
  let leg_wal = @ledger.WalLedger::new()
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::SessionInit(
      session_id=leg_cfg.session_id,
      title=leg_cfg.title,
      config_json=@json.to_json(leg_cfg),
    ),
    timestamp_ms=1L,
  )
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::BaselineCalibrated(
      snapshot_id="b0",
      weighted_metric=0.5,
      case_medians={
        "hit_at_5": 0.5,
        "query_latency_ms": 5.0,
        "index_bytes": 368_608.0,
      },
      bottlenecks=["hit_at_5"],
      baseline_feasible=Some(true),
      baseline_constraint_statuses=None,
      artifact_digest=None,
    ),
    timestamp_ms=2L,
  )
  let h_leg = mk_hyp("h-leg", 16.0)
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::ProposalAdmitted(
      hypothesis=h_leg,
      bucket_key="track=indexing|block_size=b1",
      source_fingerprint="deadbeef",
      artifact_digest=None,
    ),
    timestamp_ms=3L,
  )
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::EvalStarted(
      job_id="leg-1",
      hypothesis_id="h-leg",
      track="indexing",
      attempt=1,
    ),
    timestamp_ms=4L,
  )
  let untyped_eval : @stat.MultiObjectiveResult = {
    verdict: NoGain,
    accuracy_status: Passed,
    anchor_metric_id: "hit_at_5",
    anchor_baseline: 0.5,
    anchor_candidate: 0.5,
    anchor_rel_gain: 0.0,
    objective_holm_p_values: {},
    metrics: [
      {
        metric_id: "hit_at_5",
        unit: "ratio",
        direction: HigherIsBetter,
        role: Objective,
        baseline_median: 0.5,
        candidate_median: 0.5,
        abs_gain: 0.0,
        rel_gain: 0.0,
        constraint_status: NotApplicable,
        objective_status: NonInferior,
        holm_p_value: None,
        candidate_ci: None,
        pooled_diff_ci: None,
        constraint_stat: None,
        constraint_observed: None,
        baseline_constraint_observed: None,
        modality: None,
        paired_binary_detail: None,
        aba: None,
      },
    ],
    reason: "legacy",
  }
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::MultiObjectiveEvalCompleted(
      job_id="leg-1",
      hypothesis_id="h-leg",
      track="indexing",
      result=untyped_eval,
      accuracy_status=Passed,
      allow_unverified=false,
      new_bottlenecks=[],
    ),
    timestamp_ms=5L,
  )
  let _ = leg_wal.append(
    @ledger.LedgerEventKind::CandidateReverted(
      hypothesis_id="h-leg",
      track="indexing",
      verdict_label="no_gain",
      reason="legacy",
    ),
    timestamp_ms=6L,
  )
  let leg_eng = @engine.ExperimentEngine::load_from_wal(
    leg_cfg,
    leg_wal.to_jsonl(),
  )
  debug_inspect(leg_eng.status().phase, content="Ready")
  assert_true(
    leg_eng.propose(mk_hyp("h-leg-2", 32.0), timestamp_ms=7L) is Admitted(..),
  )
  try {
    let _ = leg_eng.evaluate_multi_objective(
      dev_cont_ok,
      paired_binary_measurements=dev_pb_win,
      job_id="leg-2",
      accuracy_status=Passed,
      timestamp_ms=8L,
    )
    fail("expected ConfigMismatch prompting explicit modality on legacy WAL")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) => {
      assert_true(msg.contains("legacy WAL"))
      assert_true(msg.contains("new session"))
    }
    other => fail("unexpected error: \{Repr(other)}")
  }
}

///|
test "v0.7.2: warmup_drop=2 preserves DeterministicScalar budgets, rejects ambiguous untagged baselines, and persists baseline_constraint_statuses" {
  let mk_wcfg = (
    sid : String,
    explicit : Bool,
    cstat : @stat.ConstraintStat,
    goal : Double?,
    holdout_on : Bool,
  ) => {
    let dir : @stat.MetricDirection = match cstat {
      Min => HigherIsBetter
      _ => LowerIsBetter
    }
    let lim = 3_000_000.0
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        goal_metric: goal,
        max_evals: 20,
        require_confirmation_run: Some(false),
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          warmup_drop=2,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "hit_at_5",
            weight: 0.6,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "batch_sparse_score_ms",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.15,
          },
          {
            case_id: "doc_csr_bytes",
            weight: 0.2,
            role: Guard,
            max_regression_ratio: 0.0,
          },
        ],
        holdout: if holdout_on {
          Some({
            enabled: true,
            suite_hash: None,
            manifest_sha256: None,
            min_cases: 1,
            max_case_regression_ratio: 0.02,
            max_aggregate_regression_ratio: 0.02,
            max_tail_regression_ratio: 0.20,
            scoring_mode: Some(GeometricMean),
            max_retests: 1,
          })
        } else {
          None
        },
        metrics: Some([
          {
            metric_id: "hit_at_5",
            unit: "ratio",
            direction: HigherIsBetter,
            role: Objective,
            min_abs_gain: 0.0,
            min_rel_gain: 0.02,
            constraint_stat: None,
            modality: Some(PairedBinary),
            sample_unit: Some("per_query"),
          },
          {
            metric_id: "batch_sparse_score_ms",
            unit: "ms",
            direction: LowerIsBetter,
            role: HardConstraint(limit=30.0),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Median),
            modality: Some(ContinuousAba),
            sample_unit: Some("batch_sparse_matmul_pass"),
          },
          {
            metric_id: "doc_csr_bytes",
            unit: "bytes",
            direction: dir,
            role: HardConstraint(limit=lim),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(cstat),
            modality: if explicit {
              Some(DeterministicScalar)
            } else {
              None
            },
            sample_unit: if explicit {
              Some("doc_csr_snapshot")
            } else {
              None
            },
          },
        ]),
        allow_pareto_tradeoff: Some(false),
      } : @engine.ExperimentConfig)
  }
  let mk_hyp = (id : String, bs : Double) => {
    (
      {
        ..make_hyp(id, "indexing", bs, id),
        target_metric: "hit_at_5",
        falsification: {
          expected_direction: HigherIsBetter,
          min_expected_rel_gain: 0.02,
          falsify_if: "no gain",
          guard_invariants: ["ok"],
        },
      } : @gate.Hypothesis)
  }
  let pb_win : Array[@stat.PairedBinaryMetricMeasurement] = [
    {
      metric_id: "hit_at_5",
      counts: {
        both_pass: 490,
        base_only_pass: 10,
        cand_only_pass: 110,
        both_fail: 390,
      },
      union_items: None,
      missing_in_candidate: None,
      missing_in_baseline: None,
      min_coverage: None,
    },
  ]

  // 1. Explicit DeterministicScalar single-snapshot (n=1) succeeds under warmup_drop=2.
  let cfg_one = mk_wcfg("v072-one", true, Max, None, false)
  let eng_one = @engine.ExperimentEngine::new(cfg_one, timestamp_ms=1L)
  let _ = eng_one.calibrate_baseline(
    "b0",
    {
      "hit_at_5": Array::make(6, 0.5),
      "batch_sparse_score_ms": Array::make(10, 5.0),
      "doc_csr_bytes": [368_608.0],
    },
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  debug_inspect(eng_one.status().phase, content="Ready")
  assert_eq(
    eng_one.status().baseline_constraint_statuses.unwrap()["doc_csr_bytes"],
    @stat.ConstraintStatus::Satisfied,
  )

  // 2. Explicit Max/Sum/Min violating baselines remain infeasible (Ready, empty frontier)
  //    AND baseline_constraint_statuses survives WAL recovery!
  let bad_cases : Array[(@stat.ConstraintStat, Array[Double])] = [
    (Max, [4_000_000.0, 1_000_000.0, 1_000_000.0]),
    (Sum, [1_200_000.0, 1_200_000.0, 1_200_000.0]),
    (Min, [1_000_000.0, 4_000_000.0, 4_000_000.0]),
  ]
  for item in bad_cases {
    let (cstat, vals) = item
    let c = mk_wcfg("v072-exp-\{cstat.label()}", true, cstat, Some(0.5), false)
    let e = @engine.ExperimentEngine::new(c, timestamp_ms=1L)
    let _ = e.calibrate_baseline(
      "b0",
      {
        "hit_at_5": Array::make(6, 0.5),
        "batch_sparse_score_ms": Array::make(10, 5.0),
        "doc_csr_bytes": vals,
      },
      ["hit_at_5", "doc_csr_bytes"],
      timestamp_ms=2L,
    )
    debug_inspect(e.status().phase, content="Ready")
    debug_inspect(e.status().baseline_feasible, content="Some(false)")
    assert_eq(e.status().pareto_frontier.unwrap_or([]).length(), 0)
    assert_eq(
      e.status().baseline_constraint_statuses.unwrap()["doc_csr_bytes"],
      @stat.ConstraintStatus::Violated,
    )
    let re = @engine.ExperimentEngine::load_from_wal(c, e.export_wal_jsonl())
    debug_inspect(re.status().phase, content="Ready")
    debug_inspect(re.status().baseline_feasible, content="Some(false)")
    assert_eq(re.status().pareto_frontier.unwrap_or([]).length(), 0)
    assert_eq(
      re.status().baseline_constraint_statuses.unwrap()["doc_csr_bytes"],
      @stat.ConstraintStatus::Violated,
    )
  }

  // 3. Untagged ambiguous Max/Sum/Min baselines fail closed with ConfigMismatch under warmup_drop=2.
  for item in bad_cases {
    let (cstat, vals) = item
    let c = mk_wcfg("v072-unp-\{cstat.label()}", false, cstat, Some(0.5), false)
    let e = @engine.ExperimentEngine::new(c, timestamp_ms=1L)
    try {
      let _ = e.calibrate_baseline(
        "b0",
        {
          "hit_at_5": Array::make(6, 0.5),
          "batch_sparse_score_ms": Array::make(10, 5.0),
          "doc_csr_bytes": vals,
        },
        ["hit_at_5", "doc_csr_bytes"],
        timestamp_ms=2L,
      )
      fail(
        "expected ConfigMismatch on ambiguous untagged baseline \{cstat.label()}",
      )
    } catch {
      @engine.EngineError::ConfigMismatch(msg) =>
        assert_true(msg.contains("ambiguous baseline calibration"))
      other => fail("unexpected error: \{Repr(other)}")
    }
    debug_inspect(e.status().phase, content="Uninitialized")
    assert_eq(e.status().pareto_frontier.unwrap_or([]).length(), 0)
  }

  // 4. Untagged safe baseline + first over-budget candidate (no holdout) reverts cleanly!
  let safe_cases : Array[(@stat.ConstraintStat, Array[Double])] = [
    (Max, [4_000_000.0, 1_000_000.0, 1_000_000.0]),
    (Sum, [1_200_000.0, 1_200_000.0, 1_200_000.0]),
  ]
  for item in safe_cases {
    let (cstat, cand_vals) = item
    let c = mk_wcfg("v072-first-\{cstat.label()}", false, cstat, None, false)
    let e = @engine.ExperimentEngine::new(c, timestamp_ms=1L)
    let _ = e.calibrate_baseline(
      "b0",
      {
        "hit_at_5": Array::make(6, 0.5),
        "batch_sparse_score_ms": Array::make(10, 5.0),
        "doc_csr_bytes": Array::make(3, 368_608.0),
      },
      ["hit_at_5"],
      timestamp_ms=2L,
    )
    assert_true(e.propose(mk_hyp("h-1", 16.0), timestamp_ms=3L) is Admitted(..))
    let d = e.evaluate_multi_objective(
      [
        {
          metric_id: "batch_sparse_score_ms",
          a1: Array::make(10, 5.0),
          b: Array::make(10, 5.0),
          a2: Array::make(10, 5.0),
        },
        {
          metric_id: "doc_csr_bytes",
          a1: Array::make(3, 368_608.0),
          b: cand_vals,
          a2: Array::make(3, 368_608.0),
        },
      ],
      paired_binary_measurements=pb_win,
      job_id="j-1",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    debug_inspect(
      d.final_decision,
      content="Revert(reason=\"constraints violated: doc_csr_bytes\")",
    )
    assert_eq(e.status().promotions_count, 0)
    let re = @engine.ExperimentEngine::load_from_wal(c, e.export_wal_jsonl())
    assert_eq(re.status().promotions_count, 0)
  }
}

///|
test "v0.8.0: baseline_snapshot_id binding, ChainedBest vs FixedBaseline non-compounding, and dominated-frontier Clean WAL recovery" {
  let mk_rcfg = (
    sid : String,
    mode : @engine.ComparisonMode,
    req_ref : Bool,
    holdout_on : Bool,
  ) => {
    (
      {
        ..make_demo_config(),
        session_id: sid,
        direction: HigherIsBetter,
        goal_metric: Some(0.70),
        max_evals: 30,
        require_confirmation_run: Some(false),
        aba: @stat.AbaConfig::default(
          direction=HigherIsBetter,
          require_significance=true,
          bootstrap_resamples=100,
        ),
        cases: [
          {
            case_id: "hit_at_5",
            weight: 0.7,
            role: Primary,
            max_regression_ratio: 0.02,
          },
          {
            case_id: "doc_csr_bytes",
            weight: 0.3,
            role: Guard,
            max_regression_ratio: 0.0,
          },
        ],
        holdout: if holdout_on {
          Some({
            enabled: true,
            suite_hash: None,
            manifest_sha256: None,
            min_cases: 1,
            max_case_regression_ratio: 0.02,
            max_aggregate_regression_ratio: 0.02,
            max_tail_regression_ratio: 0.20,
            scoring_mode: Some(GeometricMean),
            max_retests: 1,
          })
        } else {
          None
        },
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
            metric_id: "doc_csr_bytes",
            unit: "bytes",
            direction: LowerIsBetter,
            role: HardConstraint(limit=10_000_000.0),
            min_abs_gain: 0.0,
            min_rel_gain: 0.0,
            constraint_stat: Some(Max),
            modality: Some(DeterministicScalar),
            sample_unit: Some("doc_csr_snapshot"),
          },
        ]),
        allow_pareto_tradeoff: Some(false),
        comparison_mode: Some(mode),
        require_baseline_snapshot_id: Some(req_ref),
        provenance: None,
        require_artifact_digests: None,
      } : @engine.ExperimentConfig)
  }
  let mk_hyp = (id : String, bs : Double) => {
    (
      {
        ..make_hyp(id, "indexing", bs, id),
        target_metric: "hit_at_5",
        falsification: {
          expected_direction: HigherIsBetter,
          min_expected_rel_gain: 0.02,
          falsify_if: "no gain",
          guard_invariants: ["ok"],
        },
      } : @gate.Hypothesis)
  }
  let pb = (bp : Int32, bo : Int32, co : Int32, bf : Int32) => {
    (
      [
        {
          metric_id: "hit_at_5",
          counts: {
            both_pass: bp,
            base_only_pass: bo,
            cand_only_pass: co,
            both_fail: bf,
          },
          union_items: None,
          missing_in_candidate: None,
          missing_in_baseline: None,
          min_coverage: None,
        },
      ] : Array[@stat.PairedBinaryMetricMeasurement])
  }
  let csr = (a : Double, b : Double) => {
    (
      [{ metric_id: "doc_csr_bytes", a1: [a], b: [b], a2: [a], }] :
      Array[@stat.MetricMeasurement])
  }

  // (1) ChainedBest + require_baseline_snapshot_id=true: rejects missing & stale refs; allows 2-step promotion with holdout
  let c_chain = mk_rcfg("v080-chain", ChainedBest, true, true)
  let e_chain = @engine.ExperimentEngine::new(c_chain, timestamp_ms=1L)
  let _ = e_chain.calibrate_baseline(
    "v0",
    { "hit_at_5": Array::make(6, 0.5), "doc_csr_bytes": [368_608.0] },
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_eq(e_chain.status().initial_baseline_snapshot_id, Some("v0"))
  assert_eq(e_chain.status().expected_baseline_snapshot_id, Some("v0"))
  assert_true(
    e_chain.propose(mk_hyp("h-1", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  // Missing baseline_snapshot_id rejected without spending evals
  let used0 = e_chain.status().evals_used
  try {
    let _ = e_chain.evaluate_multi_objective(
      csr(368_608.0, 2_000_000.0),
      paired_binary_measurements=pb(490, 10, 110, 390),
      job_id="j-miss",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
    fail("expected ConfigMismatch on missing baseline_snapshot_id")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("baseline_snapshot_id is required"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  assert_eq(e_chain.status().evals_used, used0)
  // Valid dev + holdout against "v0" -> Promote to "best-1" (60%)
  let d1 = e_chain.evaluate_multi_objective(
    csr(368_608.0, 2_000_000.0),
    paired_binary_measurements=pb(490, 10, 110, 390),
    job_id="j-1",
    baseline_snapshot_id="v0",
    accuracy_status=Passed,
    timestamp_ms=5L,
  )
  debug_inspect(d1.final_decision, content="PendingHoldout")
  // Wrong ref on holdout rejected before mutating holdout state
  try {
    let _ = e_chain.evaluate_multi_objective_holdout(
      [
        {
          case_id: "ho1",
          weight: 1.0,
          accuracy_status: Some(Passed),
          measurements: csr(368_608.0, 2_000_000.0),
          paired_binary_measurements: Some(pb(160, 5, 45, 113)),
        },
      ],
      job_id="ho-bad",
      baseline_snapshot_id="best-1",
      timestamp_ms=6L,
    )
    fail("expected ConfigMismatch on mismatched holdout baseline_snapshot_id")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("stale or mismatched baseline_snapshot_id"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  let ho1 = e_chain.evaluate_multi_objective_holdout(
    [
      {
        case_id: "ho1",
        weight: 1.0,
        accuracy_status: Some(Passed),
        measurements: csr(368_608.0, 2_000_000.0),
        paired_binary_measurements: Some(pb(160, 5, 45, 113)),
      },
    ],
    job_id="ho-1",
    baseline_snapshot_id="v0",
    timestamp_ms=7L,
  )
  debug_inspect(ho1.verdict, content="Pass")
  assert_eq(e_chain.status().best_snapshot_id, Some("best-1"))
  assert_eq(e_chain.status().expected_baseline_snapshot_id, Some("best-1"))

  // Round 2: passing stale "v0" must be rejected with ConfigMismatch!
  assert_true(
    e_chain.propose(mk_hyp("h-2", 32.0), timestamp_ms=8L) is Admitted(..),
  )
  try {
    let _ = e_chain.evaluate_multi_objective(
      csr(368_608.0, 2_700_000.0),
      paired_binary_measurements=pb(490, 10, 100, 400),
      job_id="j-stale",
      baseline_snapshot_id="v0",
      accuracy_status=Passed,
      timestamp_ms=9L,
    )
    fail("expected ConfigMismatch on stale 'v0' after 'best-1' promoted")
  } catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("session requires 'best-1'"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  // Round 2 with updated "best-1" (60% -> 66%) clears dev + holdout -> "best-2"
  let d2 = e_chain.evaluate_multi_objective(
    csr(2_000_000.0, 2_700_000.0),
    paired_binary_measurements=pb(590, 10, 70, 330),
    job_id="j-2",
    baseline_snapshot_id="best-1",
    accuracy_status=Passed,
    timestamp_ms=10L,
  )
  debug_inspect(d2.final_decision, content="PendingHoldout")
  let ho2 = e_chain.evaluate_multi_objective_holdout(
    [
      {
        case_id: "ho1",
        weight: 1.0,
        accuracy_status: Some(Passed),
        measurements: csr(2_000_000.0, 2_700_000.0),
        paired_binary_measurements: Some(pb(195, 5, 25, 98)),
      },
    ],
    job_id="ho-2",
    baseline_snapshot_id="best-1",
    timestamp_ms=11L,
  )
  debug_inspect(ho2.verdict, content="Pass")
  assert_eq(e_chain.status().best_snapshot_id, Some("best-2"))
  assert_eq(e_chain.status().promotions_count, 2)
  assert_true((e_chain.status().best_metric.unwrap() - 0.66).abs() < 1.0e-6)
  let (re_chain, out_chain) = @engine.ExperimentEngine::recover_from_wal(
    c_chain,
    e_chain.export_wal_jsonl(),
  )
  debug_inspect(out_chain, content="Clean")
  assert_eq(re_chain.status().best_snapshot_id, Some("best-2"))
  assert_eq(re_chain.status().expected_baseline_snapshot_id, Some("best-2"))

  // (2) FixedBaseline: never compounds across candidates; weaker winner reverts; stronger replaces without compounding
  let c_fix = mk_rcfg("v080-fixed", FixedBaseline, true, false)
  let e_fix = @engine.ExperimentEngine::new(c_fix, timestamp_ms=1L)
  let _ = e_fix.calibrate_baseline(
    "v0",
    { "hit_at_5": Array::make(6, 0.5), "doc_csr_bytes": [368_608.0] },
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_true(
    e_fix.propose(mk_hyp("hf-1", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let df1 = e_fix.evaluate_multi_objective(
    csr(368_608.0, 9_400_000.0),
    paired_binary_measurements=pb(490, 10, 120, 380),
    job_id="jf-1",
    baseline_snapshot_id="v0",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  debug_inspect(df1.final_decision, content="Promote")
  assert_eq(e_fix.status().best_snapshot_id, Some("best-1"))
  // Under FixedBaseline, expected reference stays "v0" (NOT "best-1")!
  assert_eq(e_fix.status().expected_baseline_snapshot_id, Some("v0"))
  assert_true((e_fix.status().best_metric.unwrap() - 0.61).abs() < 1.0e-6)
  // Round 2: candidate beats v0 (50% -> 59%) but is weaker than best-1 (61%) -> MUST Revert!
  assert_true(
    e_fix.propose(mk_hyp("hf-2", 32.0), timestamp_ms=5L) is Admitted(..),
  )
  let df2 = e_fix.evaluate_multi_objective(
    csr(368_608.0, 2_700_000.0),
    paired_binary_measurements=pb(490, 10, 100, 400),
    job_id="jf-2",
    baseline_snapshot_id="v0",
    accuracy_status=Passed,
    timestamp_ms=6L,
  )
  assert_true(df2.final_decision is Revert(..))
  assert_eq(e_fix.status().best_snapshot_id, Some("best-1"))
  assert_eq(e_fix.status().promotions_count, 1)
  assert_true((e_fix.status().best_metric.unwrap() - 0.61).abs() < 1.0e-6)
  // Round 3: candidate beats both v0 and best-1 (50% -> 65%) -> Promotes to best-2 with EXACT 0.65 (no compounding!)
  assert_true(
    e_fix.propose(mk_hyp("hf-3", 48.0), timestamp_ms=7L) is Admitted(..),
  )
  let df3 = e_fix.evaluate_multi_objective(
    csr(368_608.0, 2_500_000.0),
    paired_binary_measurements=pb(490, 10, 160, 340),
    job_id="jf-3",
    baseline_snapshot_id="v0",
    accuracy_status=Passed,
    timestamp_ms=8L,
  )
  debug_inspect(df3.final_decision, content="Promote")
  assert_eq(e_fix.status().best_snapshot_id, Some("best-2"))
  assert_true((e_fix.status().best_metric.unwrap() - 0.65).abs() < 1.0e-6)
  let (re_fix, out_fix) = @engine.ExperimentEngine::recover_from_wal(
    c_fix,
    e_fix.export_wal_jsonl(),
  )
  debug_inspect(out_fix, content="Clean")
  assert_true((re_fix.status().best_metric.unwrap() - 0.65).abs() < 1.0e-6)
  assert_eq(re_fix.status().expected_baseline_snapshot_id, Some("v0"))

  // (3) Synthetic historical WAL with frontier-dominated PromotionApplied (no trailing ParetoFrontierUpdated) recovers Clean!
  let c_dom = mk_rcfg("v080-dom-wal", ChainedBest, false, false)
  let e_dom = @engine.ExperimentEngine::new(c_dom, timestamp_ms=1L)
  let _ = e_dom.calibrate_baseline(
    "v0",
    { "hit_at_5": Array::make(6, 0.5), "doc_csr_bytes": [368_608.0] },
    ["hit_at_5"],
    timestamp_ms=2L,
  )
  assert_true(
    e_dom.propose(mk_hyp("hd-1", 16.0), timestamp_ms=3L) is Admitted(..),
  )
  let _ = e_dom.evaluate_multi_objective(
    csr(368_608.0, 9_400_000.0),
    paired_binary_measurements=pb(490, 10, 120, 380),
    job_id="jd-1",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  // Manually append a historical-style dominated PromotionApplied without ParetoFrontierUpdated
  let hist_wal = @ledger.parse_jsonl(e_dom.export_wal_jsonl()).entries
  let w = @ledger.WalLedger::from_entries(hist_wal)
  let h2 = mk_hyp("hd-2", 32.0)
  let _ = w.append(
    ProposalAdmitted(
      hypothesis=h2,
      bucket_key="track=indexing|block_size=b2",
      source_fingerprint="f2",
      artifact_digest=None,
    ),
    timestamp_ms=5L,
  )
  let _ = w.append(
    EvalStarted(
      job_id="jd-2",
      hypothesis_id="hd-2",
      track="indexing",
      attempt=1,
    ),
    timestamp_ms=6L,
  )
  let dom_mo = @stat.evaluate_multi_objective(
    c_dom.metrics.unwrap(),
    csr(368_608.0, 2_700_000.0),
    paired_binary_measurements=pb(490, 10, 100, 400),
    base_config=c_dom.aba,
    accuracy_status=Passed,
  )
  let _ = w.append(
    MultiObjectiveEvalCompleted(
      job_id="jd-2",
      hypothesis_id="hd-2",
      track="indexing",
      result=dom_mo,
      accuracy_status=Passed,
      allow_unverified=false,
      new_bottlenecks=[],
    ),
    timestamp_ms=7L,
  )
  let _ = w.append(
    PromotionApplied(
      hypothesis_id="hd-2",
      track="indexing",
      snapshot_id="best-2",
      prev_metric=0.61,
      new_metric=0.72,
      raw_metric=0.59,
      rel_gain=0.18,
      env_shift_ratio=-0.18,
      new_bottlenecks=[],
      artifact_digest=None,
    ),
    timestamp_ms=8L,
  )
  let (re_dom, out_dom) = @engine.ExperimentEngine::recover_from_wal(
    c_dom,
    w.to_jsonl(),
  )
  debug_inspect(out_dom, content="Clean")
  assert_eq(re_dom.status().wal_entries, w.length())
}

///|
test "v0.9.0: SessionProvenance, WAL-bound ArtifactDigest enforcement, holdout digest checks, WAL replay, and verify_provenance" {
  let base_cfg = make_demo_config()
  let prov : @ledger.SessionProvenance = {
    dataset_id: "entity-norm-v1",
    dataset_sha256: "ds-sha-111",
    evaluator_id: "exact-norm-eval-v1",
    evaluator_sha256: "ev-sha-222",
    extra: Some({ "split": "dev+holdout" }),
  }
  let mo_metrics : Array[@stat.MetricSpec] = [
    {
      metric_id: "hit_at_5",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.02,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: Some(PairedBinary),
      sample_unit: Some("per_item"),
    },
    {
      metric_id: "rule_bytes",
      unit: "bytes",
      direction: LowerIsBetter,
      role: HardConstraint(limit=1024.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Max),
      modality: Some(DeterministicScalar),
      sample_unit: Some("snapshot"),
    },
  ]
  let pb = fn(
    bp : Int32,
    bo : Int32,
    co : Int32,
    bf : Int32,
  ) -> Array[@stat.PairedBinaryMetricMeasurement] {
    [
      {
        metric_id: "hit_at_5",
        counts: {
          both_pass: bp,
          base_only_pass: bo,
          cand_only_pass: co,
          both_fail: bf,
        },
        union_items: None,
        missing_in_candidate: None,
        missing_in_baseline: None,
        min_coverage: None,
      },
    ]
  }
  // 1. Blank provenance field fails config validation
  let bad_prov_cfg : @engine.ExperimentConfig = {
    ..base_cfg,
    direction: HigherIsBetter,
    aba: { ..base_cfg.aba, direction: HigherIsBetter, },
    provenance: Some({ ..prov, dataset_sha256: "   ", }),
  }
  try @engine.ExperimentEngine::new(bad_prov_cfg) catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail("expected ConfigMismatch on blank provenance, got \{Repr(other)}")
  } noraise {
    _ => fail("expected blank provenance rejection")
  }

  let cfg : @engine.ExperimentConfig = {
    ..base_cfg,
    session_id: "v090-prov-test",
    direction: HigherIsBetter,
    goal_metric: None,
    aba: { ..base_cfg.aba, direction: HigherIsBetter, warmup_drop: Some(0), },
    gate: { ..base_cfg.gate, top_bottlenecks: ["hit_at_5", "rule_bytes"], },
    cases: [
      {
        case_id: "hit_at_5",
        weight: 0.7,
        role: Primary,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "rule_bytes",
        weight: 0.3,
        role: Guard,
        max_regression_ratio: 0.0,
      },
    ],
    holdout: Some({
      enabled: true,
      suite_hash: None,
      manifest_sha256: None,
      min_cases: 1,
      max_case_regression_ratio: 0.02,
      max_aggregate_regression_ratio: 0.02,
      max_tail_regression_ratio: 0.25,
      scoring_mode: Some(GeometricMean),
      max_retests: 1,
    }),
    metrics: Some(mo_metrics),
    comparison_mode: Some(ChainedBest),
    require_baseline_snapshot_id: Some(true),
    provenance: Some(prov),
    require_artifact_digests: Some(true),
  }
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
  // 2. Missing baseline artifact_digest rejected before mutation
  try
    eng.calibrate_baseline(
      "v0",
      { "hit_at_5": [0.5, 0.5, 0.5, 0.5, 0.5, 0.5], "rule_bytes": [32.0] },
      ["hit_at_5"],
      timestamp_ms=2L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail(
        "expected ConfigMismatch on missing baseline digest, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected missing baseline digest rejection")
  }
  assert_eq(eng.status().wal_entries, 1)

  let d_base : @ledger.ArtifactDigest = {
    artifact_id: "v0",
    content_sha256: "sha256:base-000",
    media_type: Some("application/json"),
  }
  let _ = eng.calibrate_baseline(
    "v0",
    { "hit_at_5": [0.5, 0.5, 0.5, 0.5, 0.5, 0.5], "rule_bytes": [32.0] },
    ["hit_at_5"],
    artifact_digest=d_base,
    timestamp_ms=2L,
  )
  assert_eq(
    eng.status().expected_baseline_artifact_sha256,
    Some("sha256:base-000"),
  )

  let h1 : @gate.Hypothesis = {
    hypothesis_id: "cand-1",
    track: "indexing",
    title: "Lowercase + trim rules",
    mechanism: "normalize",
    target_metric: "hit_at_5",
    cross_bottleneck_reason: None,
    params: { "block_size": Number(32.0) },
    target_files: ["src/planner.mbt"],
    patch_content: "cand-1-rules",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["rule_bytes"],
    },
    expected_mechanism: None,
  }
  // 3. Mismatched artifact_id on propose rejected before gate mutation
  try
    eng.propose(
      h1,
      artifact_digest={
        artifact_id: "wrong-id",
        content_sha256: "sha256:cand-111",
        media_type: None,
      },
      timestamp_ms=3L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail("expected ConfigMismatch on wrong artifact_id, got \{Repr(other)}")
  } noraise {
    _ => fail("expected wrong artifact_id rejection")
  }
  let d_c1 : @ledger.ArtifactDigest = {
    artifact_id: "cand-1",
    content_sha256: "sha256:cand-111",
    media_type: Some("application/json"),
  }
  let adm = eng.propose(h1, artifact_digest=d_c1, timestamp_ms=3L)
  assert_true(adm is Admitted(..))
  assert_eq(eng.status().active_candidate_artifact_digest, Some(d_c1))

  // 4. Wrong candidate_artifact_sha256 on dev eval rejected before mutation
  let wal_before = eng.status().wal_entries
  try
    eng.evaluate_multi_objective(
      [{ metric_id: "rule_bytes", a1: [32.0], b: [64.0], a2: [32.0], }],
      paired_binary_measurements=pb(495, 5, 205, 295),
      job_id="j-bad",
      baseline_snapshot_id="v0",
      baseline_artifact_sha256="sha256:base-000",
      candidate_artifact_sha256="sha256:TAMPERED",
      accuracy_status=Passed,
      timestamp_ms=4L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail(
        "expected ConfigMismatch on tampered candidate sha, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected tampered candidate sha rejection")
  }
  assert_eq(eng.status().wal_entries, wal_before)

  // Genuine dev eval -> PendingHoldout
  let d_dev = eng.evaluate_multi_objective(
    [{ metric_id: "rule_bytes", a1: [32.0], b: [64.0], a2: [32.0], }],
    paired_binary_measurements=pb(495, 5, 205, 295),
    job_id="j-dev-1",
    baseline_snapshot_id="v0",
    baseline_artifact_sha256="sha256:base-000",
    candidate_artifact_sha256="sha256:cand-111",
    accuracy_status=Passed,
    timestamp_ms=4L,
  )
  assert_true(d_dev.final_decision is PendingHoldout)

  // 5. Wrong candidate_artifact_sha256 on holdout rejected BEFORE burning retests
  let wal_pre_ho = eng.status().wal_entries
  try
    eng.evaluate_multi_objective_holdout(
      [
        {
          case_id: "ho-1",
          weight: 1.0,
          accuracy_status: Some(Passed),
          measurements: [
            { metric_id: "rule_bytes", a1: [32.0], b: [64.0], a2: [32.0], },
          ],
          paired_binary_measurements: Some(pb(150, 5, 65, 80)),
        },
      ],
      job_id="j-ho-bad",
      baseline_snapshot_id="v0",
      baseline_artifact_sha256="sha256:base-000",
      candidate_artifact_sha256="sha256:SUBSTITUTED-X",
      timestamp_ms=5L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(_) => ()
    other =>
      fail(
        "expected ConfigMismatch on substituted holdout sha, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected substituted holdout sha rejection")
  }
  assert_eq(eng.status().wal_entries, wal_pre_ho)

  // Genuine holdout passes -> Promote best-1 bound to sha256:cand-111
  let ho_ok = eng.evaluate_multi_objective_holdout(
    [
      {
        case_id: "ho-1",
        weight: 1.0,
        accuracy_status: Some(Passed),
        measurements: [
          { metric_id: "rule_bytes", a1: [32.0], b: [64.0], a2: [32.0], },
        ],
        paired_binary_measurements: Some(pb(150, 5, 65, 80)),
      },
    ],
    job_id="j-ho-1",
    baseline_snapshot_id="v0",
    baseline_artifact_sha256="sha256:base-000",
    candidate_artifact_sha256="sha256:cand-111",
    timestamp_ms=6L,
  )
  debug_inspect(ho_ok.verdict, content="Pass")
  assert_eq(eng.status().expected_baseline_snapshot_id, Some("best-1"))
  assert_eq(
    eng.status().expected_baseline_artifact_sha256,
    Some("sha256:cand-111"),
  )

  // 6. Recover from WAL on a fresh engine & run verify_provenance (positive + negative)
  let (re_eng, rec_out) = @engine.ExperimentEngine::recover_from_wal(
    cfg,
    eng.export_wal_jsonl(),
  )
  debug_inspect(rec_out, content="Clean")
  assert_eq(re_eng.status().provenance_digest, Some(prov.digest()))
  assert_eq(
    re_eng.status().expected_baseline_artifact_sha256,
    Some("sha256:cand-111"),
  )
  let audit_ok = re_eng.verify_provenance(
    expected_dataset_sha256="ds-sha-111",
    expected_evaluator_sha256="ev-sha-222",
    supplied_artifacts={ "v0": "sha256:base-000", "cand-1": "sha256:cand-111" },
    require_active_artifacts=true,
  )
  assert_true(audit_ok.verified)
  assert_true(audit_ok.wal_integrity_ok)
  assert_true(audit_ok.provenance_matched)
  assert_eq(audit_ok.mismatches, [])
  assert_eq(audit_ok.missing_artifacts, [])

  let audit_tamper = re_eng.verify_provenance(
    expected_dataset_sha256="ds-sha-WRONG",
    supplied_artifacts={ "v0": "sha256:base-000", "cand-1": "sha256:FAKE" },
    require_active_artifacts=true,
  )
  assert_false(audit_tamper.verified)
  assert_false(audit_tamper.provenance_matched)
  assert_true(audit_tamper.mismatches.length() >= 2)

  let audit_missing = re_eng.verify_provenance(
    supplied_artifacts={ "v0": "sha256:base-000" },
    require_active_artifacts=true,
  )
  assert_false(audit_missing.verified)
  assert_eq(audit_missing.missing_artifacts.length(), 1)

  // 7. v0.9.1: Live dataset_sha256 / evaluator_sha256 drift rejected at propose with zero budget spent
  let wal_before_drift = re_eng.status().wal_entries
  let hyp2 : @gate.Hypothesis = {
    hypothesis_id: "cand-2",
    track: "indexing",
    title: "cand-2 live drift check",
    mechanism: "check live input drift rejection",
    target_metric: "hit_at_5",
    params: { "block_size": Number(64.0) },
    target_files: ["src/planner.mbt"],
    patch_content: "cand-2-patch",
    falsification: {
      expected_direction: HigherIsBetter,
      min_expected_rel_gain: 0.02,
      falsify_if: "no gain",
      guard_invariants: ["hit_at_5"],
    },
    cross_bottleneck_reason: None,
    expected_mechanism: None,
  }
  try
    re_eng.propose(
      hyp2,
      artifact_digest={
        artifact_id: "cand-2",
        content_sha256: "sha256:cand-222",
        media_type: None,
      },
      dataset_sha256="ds-sha-MUTATED",
      evaluator_sha256="ev-sha-222",
      timestamp_ms=10L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("dataset_sha256 mismatch"))
    other =>
      fail("expected ConfigMismatch on live dataset drift, got \{Repr(other)}")
  } noraise {
    _ => fail("expected live dataset_sha256 drift rejection")
  }
  assert_eq(re_eng.status().wal_entries, wal_before_drift)
  // Valid live hashes admit cleanly, then drifted evaluator_sha256 on evaluate_multi_objective fails with zero cost
  let adm2 = re_eng.propose(
    hyp2,
    artifact_digest={
      artifact_id: "cand-2",
      content_sha256: "sha256:cand-222",
      media_type: None,
    },
    dataset_sha256="ds-sha-111",
    evaluator_sha256="ev-sha-222",
    timestamp_ms=11L,
  )
  assert_true(adm2 is Admitted(..))
  let evals_before_ev_drift = re_eng.status().evals_used
  let wal_before_ev_drift = re_eng.status().wal_entries
  try
    re_eng.evaluate_multi_objective(
      [{ metric_id: "rule_bytes", a1: [128.0], b: [128.0], a2: [128.0], }],
      paired_binary_measurements=pb(500, 0, 400, 100),
      job_id="j-drift-ev",
      baseline_snapshot_id="best-1",
      baseline_artifact_sha256="sha256:cand-111",
      candidate_artifact_sha256="sha256:cand-222",
      dataset_sha256="ds-sha-111",
      evaluator_sha256="ev-sha-MUTATED",
      accuracy_status=Passed,
      timestamp_ms=12L,
    )
  catch {
    @engine.EngineError::ConfigMismatch(msg) =>
      assert_true(msg.contains("evaluator_sha256 mismatch"))
    other =>
      fail(
        "expected ConfigMismatch on live evaluator drift, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected live evaluator_sha256 drift rejection")
  }
  assert_eq(re_eng.status().evals_used, evals_before_ev_drift)
  assert_eq(re_eng.status().wal_entries, wal_before_ev_drift)
}
