///|
test "descriptive statistics match analytical expectations" {
  let xs = [10.0, 2.0, 4.0, 8.0, 6.0]
  let summary = @stat.summarize(xs)
  inspect(summary.count, content="5")
  inspect(summary.min, content="2")
  inspect(summary.q25, content="4")
  inspect(summary.median, content="6")
  inspect(summary.q75, content="8")
  inspect(summary.max, content="10")
  inspect(summary.mean, content="6")
  inspect(summary.iqr, content="4")
  inspect(summary.raw_mad, content="2")
  assert_true(summary.consistent_mad.is_close(2.0 * 1.4826022185056018))
  inspect(
    @stat.trimmed_mean([1.0, 2.0, 3.0, 4.0, 100.0], proportion_to_cut=0.2),
    content="3",
  )
}

///|
test "descriptive statistics reject empty and non-finite inputs" {
  try @stat.median([]) catch {
    @stat.StatError::EmptySamples => ()
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected EmptySamples")
  }
  try @stat.median([1.0, 0.0 / 0.0, 3.0]) catch {
    @stat.StatError::NonFiniteValue(index=1) => ()
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected NonFiniteValue")
  }
}

///|
test "erfc and normal_cdf accuracy at known checkpoints" {
  assert_true(@stat.erfc(0.0).is_close(1.0, absolute_tolerance=1.0e-12))
  assert_true(@stat.normal_cdf(0.0).is_close(0.5, absolute_tolerance=1.0e-12))
  assert_true(
    @stat.normal_cdf(1.959963984540054).is_close(
      0.975,
      absolute_tolerance=1.0e-12,
    ),
  )
  assert_true(
    @stat.normal_sf(3.0).is_close(
      0.0013498980316300933,
      absolute_tolerance=1.0e-12,
    ),
  )
  assert_true(
    @stat.normal_cdf(-2.0).is_close(
      0.02275013194817921,
      absolute_tolerance=1.0e-12,
    ),
  )
}

///|
test "mann-whitney U separates shifted distributions and handles ties" {
  let base = [100.2, 101.0, 99.8, 100.5, 101.2, 100.1, 99.9, 100.7]
  let fast = [89.5, 90.1, 88.9, 90.4, 89.8, 90.0, 89.2, 90.3]
  let res = @stat.mann_whitney_u(base, fast)
  inspect(res.u1, content="64")
  inspect(res.u2, content="0")
  assert_true(res.p_value < 0.002)
  assert_true(res.rank_biserial.is_close(1.0))
  assert_true(res.hodges_lehmann_shift > 10.0)
  guard res.exact_p_value is Some(ex_p) else { fail("expected exact p-value") }
  assert_true(ex_p < 0.0005)
  // Identical tied samples yield p = 1.0 and z = 0.0
  let tied = @stat.mann_whitney_u([5.0, 5.0, 5.0, 5.0], [5.0, 5.0, 5.0, 5.0])
  inspect(tied.has_ties, content="true")
  inspect(tied.p_value, content="1")
  inspect(tied.z_score, content="0")
}

///|
test "deterministic bootstrap CI is reproducible and detects true shift" {
  let base = [100.0, 101.0, 99.5, 100.2, 100.8, 99.9, 100.4]
  let cand = [91.0, 91.5, 90.8, 91.2, 90.9, 91.4, 91.1]
  let ci1 = @stat.bootstrap_diff_ci(base, cand, resamples=500, seed=12345UL)
  let ci2 = @stat.bootstrap_diff_ci(base, cand, resamples=500, seed=12345UL)
  assert_eq(ci1, ci2)
  assert_true(ci1.excludes_zero)
  assert_true(ci1.abs_gain.low > 7.5)
  assert_true(ci1.abs_gain.high < 10.5)
  assert_true(ci1.rel_gain.point > 0.08)
}

///|
test "A-B-A evaluation promotes genuine gain, rejects noise, and trips drift breaker" {
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.05,
    noise_multiplier=2.0,
    min_rel_gain=0.02,
    bootstrap_resamples=300,
  )
  // 1. Clear promotion
  let win = @stat.evaluate_aba(
    [100.0, 100.5, 99.8, 100.2, 100.1],
    [90.0, 90.3, 89.8, 90.1, 90.2],
    [100.2, 100.4, 99.9, 100.0, 100.3],
    config=cfg,
  )
  debug_inspect(win.verdict, content="Promote")
  assert_true(win.abs_gain > 9.5)
  // 2. Noise-masked gain (high MAD -> noise_floor blocks false win)
  let noisy = @stat.evaluate_aba(
    [100.0, 92.0, 108.0, 94.0, 106.0],
    [96.0, 88.0, 104.0, 90.0, 102.0],
    [100.0, 93.0, 107.0, 95.0, 105.0],
    config=cfg,
  )
  debug_inspect(noisy.verdict, content="NoGain")
  // 3. Drift circuit breaker trips when A2 drifts +15% from A1
  let drifted = @stat.evaluate_aba(
    [100.0, 100.2, 99.8, 100.1, 99.9],
    [92.0, 92.1, 91.9, 92.0, 92.2],
    [115.0, 115.3, 114.8, 115.1, 115.2],
    config=cfg,
  )
  debug_inspect(drifted.verdict, content="DriftHalt")
  assert_true(drifted.drift_exceeded)
  // 4. HigherIsBetter (throughput) works symmetrically
  let thr_cfg = @stat.AbaConfig::default(
    direction=HigherIsBetter,
    min_rel_gain=0.05,
    bootstrap_resamples=300,
  )
  let thr_win = @stat.evaluate_aba(
    [1000.0, 1005.0, 998.0, 1002.0, 1001.0],
    [1120.0, 1125.0, 1118.0, 1122.0, 1121.0],
    [1004.0, 1002.0, 999.0, 1003.0, 1001.0],
    config=thr_cfg,
  )
  debug_inspect(thr_win.verdict, content="Promote")
  assert_true(thr_win.conservative_baseline.is_close(1002.0))
}

///|
test "multi-case evaluation enforces accuracy, drift, and guard regression" {
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.05,
    min_rel_gain=0.02,
    bootstrap_resamples=200,
  )
  // Primary improves 15%, Guard regresses 8% (> 2% limit) => must Regress
  let guard_violated = @stat.evaluate_multi_case(
    [
      {
        case_id: "primary_hot",
        weight: 0.8,
        role: Primary,
        accuracy_passed: true,
        max_regression_ratio: 0.02,
        a1: [100.0, 100.2, 99.8, 100.1, 99.9],
        b: [85.0, 85.2, 84.8, 85.1, 84.9],
        a2: [100.1, 100.0, 99.9, 100.2, 99.8],
      },
      {
        case_id: "fallback_small",
        weight: 0.2,
        role: Guard,
        accuracy_passed: true,
        max_regression_ratio: 0.02,
        a1: [50.0, 50.1, 49.9, 50.0, 50.2],
        b: [54.0, 54.2, 53.9, 54.1, 54.0],
        a2: [50.1, 50.0, 49.9, 50.2, 50.0],
      },
    ],
    config=cfg,
  )
  debug_inspect(guard_violated.verdict, content="Regress([\"fallback_small\"])")
  // Accuracy failure blocks promotion even with huge speedup
  let acc_fail = @stat.evaluate_multi_case(
    [
      {
        case_id: "primary_hot",
        weight: 1.0,
        role: Primary,
        accuracy_passed: false,
        max_regression_ratio: 0.02,
        a1: [100.0, 100.0, 100.0],
        b: [50.0, 50.0, 50.0],
        a2: [100.0, 100.0, 100.0],
      },
    ],
    config=cfg,
  )
  debug_inspect(acc_fail.verdict, content="AccuracyFailed([\"primary_hot\"])")
}

///|
test "warmup_drop strips cold-start spikes and multi-case normalizes arbitrary weights" {
  let cfg_warm = @stat.AbaConfig::default(
    max_drift_ratio=0.05,
    min_rel_gain=0.05,
    bootstrap_resamples=200,
    warmup_drop=2,
  )
  // Leading cold-start spikes (999.0, 888.0) are dropped before summary/drift/MWU
  let res = @stat.evaluate_aba(
    [999.0, 888.0, 100.0, 100.1, 99.9, 100.0, 100.2],
    [950.0, 777.0, 85.0, 85.2, 84.8, 85.1, 84.9],
    [910.0, 820.0, 100.1, 99.9, 100.0, 100.2, 99.8],
    config=cfg_warm,
  )
  debug_inspect(res.verdict, content="Promote")
  inspect(res.a1.count, content="5")
  assert_true(res.a1.median.is_close(100.0))
  // Weights [70.0, 30.0] must normalize identically to [0.7, 0.3]
  let mk = (w1 : Double, w2 : Double) => {
    [
      (
        {
          case_id: "c1",
          weight: w1,
          role: @stat.CaseRole::Primary,
          accuracy_passed: true,
          max_regression_ratio: 0.02,
          a1: [100.0, 100.1, 99.9, 100.0, 100.2],
          b: [85.0, 85.1, 84.9, 85.0, 85.2],
          a2: [100.0, 100.2, 99.8, 100.1, 99.9],
        } : @stat.CaseMeasurement),
      {
        case_id: "c2",
        weight: w2,
        role: Guard,
        accuracy_passed: true,
        max_regression_ratio: 0.02,
        a1: [40.0, 40.0, 40.0, 40.0, 40.0],
        b: [40.0, 40.0, 40.0, 40.0, 40.0],
        a2: [40.0, 40.0, 40.0, 40.0, 40.0],
      },
    ]
  }
  let cfg = @stat.AbaConfig::default(bootstrap_resamples=150)
  let r_unit = @stat.evaluate_multi_case(mk(0.7, 0.3), config=cfg)
  let r_scaled = @stat.evaluate_multi_case(mk(70.0, 30.0), config=cfg)
  assert_true(r_unit.weighted_baseline.is_close(82.0))
  assert_true(r_scaled.weighted_baseline.is_close(82.0))
  assert_true(r_unit.weighted_candidate.is_close(r_scaled.weighted_candidate))
  assert_true(
    r_unit.weighted_noise_floor.is_close(r_scaled.weighted_noise_floor),
  )
  assert_eq(r_unit.verdict, r_scaled.verdict)
}

///|
test "MAD=0 constant-sample boundary avoids division by zero and respects rel/abs thresholds" {
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.05,
    noise_multiplier=2.0,
    min_abs_gain=0.5,
    min_rel_gain=0.02,
    bootstrap_resamples=150,
  )
  // Constant samples: MAD = 0.0 -> noise_floor = 0.0, effective_threshold falls back to max(min_abs, rel)
  let zero_mad_win = @stat.evaluate_aba(
    [100.0, 100.0, 100.0, 100.0, 100.0],
    [95.0, 95.0, 95.0, 95.0, 95.0],
    [100.0, 100.0, 100.0, 100.0, 100.0],
    config=cfg,
  )
  inspect(zero_mad_win.a1.consistent_mad, content="0")
  inspect(zero_mad_win.noise_floor, content="0")
  assert_true(zero_mad_win.effective_threshold.is_close(2.0))
  debug_inspect(zero_mad_win.verdict, content="Promote")
  // Constant samples with tiny 1% drop (< min_rel_gain 2%) -> NoGain (never divides by 0)
  let zero_mad_small = @stat.evaluate_aba(
    [100.0, 100.0, 100.0, 100.0],
    [99.0, 99.0, 99.0, 99.0],
    [100.0, 100.0, 100.0, 100.0],
    config=cfg,
  )
  debug_inspect(zero_mad_small.verdict, content="NoGain")
  // Identical constant samples A1 == B == A2 -> p_value == 1.0, NoGain
  let zero_mad_eq = @stat.evaluate_aba(
    [50.0, 50.0, 50.0, 50.0],
    [50.0, 50.0, 50.0, 50.0],
    [50.0, 50.0, 50.0, 50.0],
    config=cfg,
  )
  inspect(zero_mad_eq.mann_whitney.p_value, content="1")
  debug_inspect(zero_mad_eq.verdict, content="NoGain")
}
