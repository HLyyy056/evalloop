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
