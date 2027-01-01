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
        accuracy_status: None,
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
        accuracy_status: None,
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
        accuracy_status: None,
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
          accuracy_status: None,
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
        accuracy_status: None,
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

///|
test "P0-4: strict multi-case blocks tiny-weight significant + large-weight noisy false promotion" {
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.10,
    noise_multiplier=0.5,
    min_rel_gain=0.01,
    alpha=0.05,
    require_significance=true,
    bootstrap_resamples=400,
    seed=42UL,
  )
  // Case 1 (weight 1): tiny +0.2% rock-solid significant gain
  // Case 2 (weight 99): huge noise, median looks 10% better but overlaps widely (non-significant!)
  let res = @stat.evaluate_multi_case(
    [
      {
        case_id: "tiny_sig",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: None,
        max_regression_ratio: 0.05,
        a1: [100.0, 100.01, 99.99, 100.02, 99.98],
        b: [99.8, 99.81, 99.79, 99.82, 99.78],
        a2: [100.0, 100.01, 99.99, 100.02, 99.98],
      },
      {
        case_id: "huge_noisy",
        weight: 99.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: None,
        max_regression_ratio: 0.15,
        a1: [80.0, 95.0, 100.0, 115.0, 125.0],
        b: [75.0, 82.0, 90.0, 118.0, 130.0],
        a2: [78.0, 96.0, 100.0, 116.0, 128.0],
      },
    ],
    config=cfg,
  )
  // Suite weighted bootstrap CI must cross zero -> MUST NOT Promote!
  assert_true(res.weighted_bootstrap.abs_gain.low <= 0.0)
  debug_inspect(res.verdict, content="NoGain")
}

///|
test "stratified 3-window conservative bootstrap never contradicts conservative verdict" {
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.05,
    min_rel_gain=0.005,
    bootstrap_resamples=300,
  )
  // A1=100, B=99, A2=98 -> conservative baseline = min(100, 98) = 98 < B=99 -> abs_gain = -1.0
  let res = @stat.evaluate_aba(
    [100.0, 100.1, 99.9, 100.2, 99.8],
    [99.0, 99.1, 98.9, 99.2, 98.8],
    [98.0, 98.1, 97.9, 98.2, 97.8],
    config=cfg,
  )
  assert_true(res.abs_gain.is_close(-1.0, absolute_tolerance=1.0e-9))
  assert_true(
    res.bootstrap_diff.abs_gain.point.is_close(
      res.abs_gain,
      absolute_tolerance=1.0e-9,
    ),
  )
  assert_true(res.bootstrap_diff.abs_gain.low < 0.0)
  debug_inspect(res.verdict, content="NoGain")
}

///|
test "mann-whitney exact p-value takes precedence over asymptotic at n1=6, n2=3 boundary" {
  // Pooled A = [100..105] (6), B = [95, 96, 100.5] (3) -> U2 = 1
  // Exact 2-sided p = 2 * 2 / C(9,3) = 4/84 = 0.047619 < 0.05
  // Asymptotic continuity-corrected p = 0.05281 > 0.05
  let res = @stat.mann_whitney_u([100.0, 101.0, 102.0, 103.0, 104.0, 105.0], [
    95.0, 96.0, 100.5,
  ])
  guard res.exact_p_value is Some(ex) else { fail("expected exact p-value") }
  assert_true(ex.is_close(4.0 / 84.0, absolute_tolerance=1.0e-12))
  assert_true(res.p_value > 0.05)
  assert_true(res.effective_p_value < 0.05)
  assert_true(res.effective_p_value.is_close(ex, absolute_tolerance=1.0e-12))
}

///|
test "exact O((n+m)log(n+m)log R) Hodges-Lehmann matches brute force above 20,000 pairs" {
  // 150 x 150 = 22,500 pairs (above legacy 20,000 heuristic threshold)
  // Use strongly right-skewed distributions so median(x) - median(y) != exact HL
  let x : Array[Double] = []
  let y : Array[Double] = []
  for i in 0..<150 {
    let fi = i.to_double()
    x.push(if i < 76 { 10.0 + fi * 0.02 } else { 80.0 + (fi - 76.0) * 1.5 })
    y.push(if i < 120 { 8.0 + fi * 0.02 } else { 20.0 + (fi - 120.0) * 0.3 })
  }
  let fast_hl = @stat.hodges_lehmann_shift(x, y)
  // Brute-force ground truth over all 22,500 pairs
  let diffs : Array[Double] = Array(capacity=22500)
  for xv in x {
    for yv in y {
      diffs.push(xv - yv)
    }
  }
  diffs.sort()
  let exact_hl = 0.5 * (diffs[11249] + diffs[11250])
  assert_true(fast_hl.is_close(exact_hl, absolute_tolerance=1.0e-12))
  // Prove median difference would have been wildly wrong compared to exact HL
  let med_diff = @stat.median(x) - @stat.median(y)
  assert_true((exact_hl - med_diff).abs() > 1.0)
}

///|
test "min_samples_per_window blocks single-point and 2-point false promotions" {
  let cfg = @stat.AbaConfig::default(
    min_rel_gain=0.01,
    require_significance=false,
    bootstrap_resamples=100,
  )
  let one_pt = @stat.evaluate_aba([100.0], [80.0], [100.0], config=cfg)
  debug_inspect(one_pt.verdict, content="InsufficientEvidence")
  let two_pt = @stat.evaluate_aba(
    [100.0, 100.1],
    [80.0, 80.1],
    [100.0, 100.1],
    config=cfg,
  )
  debug_inspect(two_pt.verdict, content="InsufficientEvidence")
}

///|
test "lag-1 autocorrelation flags strongly correlated series and inflates noise floor" {
  // Smooth monotonically rising series has high positive lag-1 autocorrelation
  let smooth = [10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0, 17.0, 18.0, 19.0]
  let r1 = @stat.autocorr_lag1(smooth)
  assert_true(r1 > 0.65)
  let neff = @stat.effective_sample_size(smooth.length(), r1)
  assert_true(neff < 3.0)
  // Same samples shuffled randomly have lower autocorrelation than smooth
  let res = @stat.evaluate_aba(
    smooth,
    smooth.map(v => v - 1.5),
    smooth,
    config=@stat.AbaConfig::default(bootstrap_resamples=100),
  )
  assert_true(res.autocorr_warning)
  assert_true(res.max_autocorr_lag1 > 0.65)
  assert_true(res.effective_n < 3.0)
}

///|
test "counterbalanced ABBA interleaved blocks cancel thermal drift and pass exact Wilcoxon" {
  // Exact Wilcoxon n=6 all positive -> p = 2/64 = 0.03125
  let (wp, wn, p6) = @stat.wilcoxon_signed_rank([1.0, 2.0, 3.0, 4.0, 5.0, 6.0])
  inspect(wp, content="21")
  inspect(wn, content="0")
  assert_true(p6.is_close(2.0 / 64.0, absolute_tolerance=1.0e-12))
  // 8-block ABBAABBA under severe +5ms/block linear thermal drift (100 -> 135ms)
  // True speedup is constant 8ms per block -> paired blocks cancel drift cleanly!
  let blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<8 {
    let drift = i.to_double() * 5.0
    let ord = if i % 4 == 0 || i % 4 == 3 { "AB" } else { "BA" }
    let jitter = (i.to_double() - 3.5) * 0.09
    blocks.push({
      block_id: i + 1,
      order: ord,
      baseline_value: 100.0 + drift + jitter,
      candidate_value: 92.0 + drift - jitter,
    })
  }
  let res = @stat.evaluate_interleaved_blocks(
    blocks,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=300,
  )
  debug_inspect(res.verdict, content="Promote")
  inspect(res.ab_count, content="4")
  inspect(res.ba_count, content="4")
  assert_true(res.wilcoxon_p_value < 0.01)
  assert_true(res.bootstrap_gain.low > 7.0)
}

///|
test "paired binary McNemar exact p-value and Newcombe-Wilson CI" {
  // Exact binomial: base_only=1, cand_only=9 -> 2*(1+10)/1024 = 22/1024
  assert_true(
    @stat.mcnemar_exact_p(1, 9).is_close(
      22.0 / 1024.0,
      absolute_tolerance=1.0e-12,
    ),
  )
  let win = @stat.evaluate_paired_binary_counts(
    { both_pass: 70, base_only_pass: 1, cand_only_pass: 12, both_fail: 17, },
    alpha=0.05,
    min_abs_gain=0.05,
  )
  debug_inspect(win.verdict, content="Promote")
  assert_true(win.mcnemar_exact_p < 0.005)
  assert_true(win.ci_low > 0.03)
  assert_true(win.pass_rate_diff.is_close(0.11, absolute_tolerance=1.0e-12))
  // Noisy flip (4 fixes vs 3 regressions) -> NoGain
  let noise = @stat.evaluate_paired_binary_counts({
    both_pass: 70,
    base_only_pass: 3,
    cand_only_pass: 4,
    both_fail: 23,
  })
  debug_inspect(noise.verdict, content="NoGain")
  assert_true(noise.ci_low < 0.0)
  // Array-based API matches counts API
  let base_b = [
    true, true, false, false, false, false, false, false, false, false,
  ]
  let cand_b = [true, true, true, true, true, true, true, true, true, false]
  let arr_res = @stat.evaluate_paired_binary(base_b, cand_b, alpha=0.05)
  debug_inspect(arr_res.verdict, content="Promote")
  inspect(arr_res.counts.cand_only_pass, content="7")
}

///|
test "multi-case evaluation is strictly invariant to case ordering" {
  let cfg = @stat.AbaConfig::default(
    require_significance=true,
    bootstrap_resamples=250,
    seed=999UL,
  )
  let c1 : @stat.CaseMeasurement = {
    case_id: "alpha",
    weight: 0.6,
    role: Primary,
    accuracy_passed: true,
    accuracy_status: None,
    max_regression_ratio: 0.02,
    a1: [100.0, 100.2, 99.8, 100.1, 99.9],
    b: [88.0, 88.2, 87.8, 88.1, 87.9],
    a2: [100.1, 100.0, 99.9, 100.2, 99.8],
  }
  let c2 : @stat.CaseMeasurement = {
    case_id: "beta",
    weight: 0.4,
    role: Primary,
    accuracy_passed: true,
    accuracy_status: None,
    max_regression_ratio: 0.02,
    a1: [50.0, 50.1, 49.9, 50.2, 49.8],
    b: [46.0, 46.2, 45.8, 46.1, 45.9],
    a2: [50.1, 49.9, 50.0, 50.2, 49.8],
  }
  let r1 = @stat.evaluate_multi_case([c1, c2], config=cfg)
  let r2 = @stat.evaluate_multi_case([c2, c1], config=cfg)
  assert_eq(r1.verdict, r2.verdict)
  assert_eq(r1.weighted_bootstrap, r2.weighted_bootstrap)
  assert_eq(r1.primary_holm_p_values, r2.primary_holm_p_values)
  assert_true(r1.weighted_rel_gain.is_close(r2.weighted_rel_gain))
}

///|
test "v0.4: multi-case blocks two individually NoGain Primaries, tiny weights, and Unverified accuracy" {
  // 1. Two Primary cases that EACH fail their own noise floor (each individually NoGain)
  //    must NOT combine into a suite Promote!
  let cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.10,
    noise_multiplier=2.0,
    min_rel_gain=0.01,
    require_significance=false,
    bootstrap_resamples=200,
  )
  // Case A: median 100 -> 97 (+3.0), MAD ~ 2.96 -> noise_floor ~ 5.93 > 3.0 => NoGain
  // Case B: median 100 -> 97 (+3.0), MAD ~ 2.96 -> noise_floor ~ 5.93 > 3.0 => NoGain
  // Even with noise_multiplier=0.5 where weighted gain > threshold, use require_significance=true
  // so both Primaries fail individually (p > 0.05 -> each aba.verdict is NoGain).
  let strict_cfg = @stat.AbaConfig::default(
    max_drift_ratio=0.10,
    noise_multiplier=0.5,
    min_rel_gain=0.01,
    alpha=0.05,
    require_significance=true,
    bootstrap_resamples=300,
  )
  let two_nogain = @stat.evaluate_multi_case(
    [
      {
        case_id: "p1",
        weight: 0.5,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.05,
        a1: [96.0, 99.0, 100.0, 101.0, 104.0],
        b: [94.0, 96.0, 97.5, 100.5, 102.0],
        a2: [96.5, 99.0, 100.0, 101.0, 103.5],
      },
      {
        case_id: "p2",
        weight: 0.5,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.05,
        a1: [96.0, 99.0, 100.0, 101.0, 104.0],
        b: [94.0, 96.0, 97.5, 100.5, 102.0],
        a2: [96.5, 99.0, 100.0, 101.0, 103.5],
      },
    ],
    config=strict_cfg,
  )
  debug_inspect(two_nogain.cases[0].aba.verdict, content="NoGain")
  debug_inspect(two_nogain.cases[1].aba.verdict, content="NoGain")
  debug_inspect(two_nogain.verdict, content="NoGain")
  // 2. Unverified accuracy is rejected by default (allow_unverified=false)
  let unv = @stat.evaluate_multi_case(
    [
      {
        case_id: "p_unv",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Unverified),
        max_regression_ratio: 0.02,
        a1: [100.0, 100.1, 99.9, 100.0, 100.0],
        b: [80.0, 80.1, 79.9, 80.0, 80.0],
        a2: [100.0, 100.1, 99.9, 100.0, 100.0],
      },
    ],
    config=cfg,
  )
  debug_inspect(unv.verdict, content="UnverifiedAccuracy([\"p_unv\"])")
  // Explicit allow_unverified=true opts in
  let unv_ok = @stat.evaluate_multi_case(
    [
      {
        case_id: "p_unv",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Unverified),
        max_regression_ratio: 0.02,
        a1: [100.0, 100.1, 99.9, 100.0, 100.0],
        b: [80.0, 80.1, 79.9, 80.0, 80.0],
        a2: [100.0, 100.1, 99.9, 100.0, 100.0],
      },
    ],
    config=cfg,
    allow_unverified=true,
  )
  debug_inspect(unv_ok.verdict, content="Promote")
  // 3. Sub-threshold tiny weight (< 1e-6) must be rejected
  try
    @stat.evaluate_multi_case(
      [
        {
          case_id: "tiny_w",
          weight: 1.0e-9,
          role: Primary,
          accuracy_passed: true,
          accuracy_status: Some(Passed),
          max_regression_ratio: 0.02,
          a1: [100.0, 100.0, 100.0],
          b: [90.0, 90.0, 90.0],
          a2: [100.0, 100.0, 100.0],
        },
      ],
      config=cfg,
    )
  catch {
    @stat.StatError::InvalidParameter(_) => ()
    other => fail("expected InvalidParameter, got \{Repr(other)}")
  } noraise {
    _ => fail("expected tiny weight rejection")
  }
}

///|
test "P0-3: ABBA rejects duplicate block_ids, invalid order enum, single-order imbalance, and severe order bias" {
  // 1. Duplicating the same block_id 10 times MUST raise StatError::InvalidConfig
  let dup_blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<10 {
    dup_blocks.push({
      block_id: 1,
      order: if i % 2 == 0 {
        "AB"
      } else {
        "BA"
      },
      baseline_value: 100.0,
      candidate_value: 85.0,
    })
  }
  try
    @stat.evaluate_interleaved_blocks(dup_blocks, bootstrap_resamples=100)
  catch {
    @stat.StatError::InvalidConfig(msg) =>
      assert_true(msg.contains("duplicate"))
    other =>
      fail("expected InvalidConfig for duplicate block_id, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate block_id rejection")
  }
  // 2. Invalid order="bad" MUST raise StatError::InvalidConfig
  let bad_order : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 90.0, },
    { block_id: 2, order: "bad", baseline_value: 100.0, candidate_value: 90.0, },
    { block_id: 3, order: "BA", baseline_value: 100.0, candidate_value: 90.0, },
    { block_id: 4, order: "AB", baseline_value: 100.0, candidate_value: 90.0, },
  ]
  try
    @stat.evaluate_interleaved_blocks(bad_order, bootstrap_resamples=100)
  catch {
    @stat.StatError::InvalidConfig(msg) =>
      assert_true(msg.contains("invalid block order"))
    other =>
      fail("expected InvalidConfig for invalid order, got \{Repr(other)}")
  } noraise {
    _ => fail("expected invalid order rejection")
  }
  // 3. Pure "AB" without any "BA" MUST NOT Promote (returns InsufficientEvidence)
  let only_ab : Array[@stat.InterleavedBlock] = []
  for i in 0..<8 {
    only_ab.push({
      block_id: i + 1,
      order: "AB",
      baseline_value: 100.0 + i.to_double() * 0.1,
      candidate_value: 85.0 + i.to_double() * 0.1,
    })
  }
  let res_ab = @stat.evaluate_interleaved_blocks(
    only_ab,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=200,
  )
  debug_inspect(res_ab.verdict, content="InsufficientEvidence")
  inspect(res_ab.ab_count, content="8")
  inspect(res_ab.ba_count, content="0")
  // 3b. P1-2: Severely imbalanced 9 AB + 1 BA (|AB - BA| = 8 > 1) MUST NOT Promote!
  let imbalanced_9_1 : Array[@stat.InterleavedBlock] = []
  for i in 0..<10 {
    imbalanced_9_1.push({
      block_id: i + 1,
      order: if i == 9 {
        "BA"
      } else {
        "AB"
      },
      baseline_value: 100.0 + i.to_double() * 0.1,
      candidate_value: 85.0 + i.to_double() * 0.1,
    })
  }
  let res_9_1 = @stat.evaluate_interleaved_blocks(
    imbalanced_9_1,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=200,
  )
  debug_inspect(res_9_1.verdict, content="InsufficientEvidence")
  inspect(res_9_1.ab_count, content="9")
  inspect(res_9_1.ba_count, content="1")
  assert_true(res_9_1.reason.contains("|AB - BA| <= 1"))
  // 4. Severe AB vs BA execution-order bias MUST block automatic Promote (returns NoGain)
  // AB gains = +12.0 ms, BA gains = +1.0 ms -> median_gain = +6.5, order_bias_abs = 11.0 > 0.5*6.5 & > 100*0.02
  let biased : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 88.0, },
    { block_id: 2, order: "BA", baseline_value: 100.0, candidate_value: 99.0, },
    { block_id: 3, order: "AB", baseline_value: 100.1, candidate_value: 88.0, },
    { block_id: 4, order: "BA", baseline_value: 100.1, candidate_value: 99.0, },
    { block_id: 5, order: "AB", baseline_value: 100.2, candidate_value: 88.0, },
    { block_id: 6, order: "BA", baseline_value: 100.2, candidate_value: 99.0, },
    { block_id: 7, order: "AB", baseline_value: 100.3, candidate_value: 88.0, },
    { block_id: 8, order: "BA", baseline_value: 100.3, candidate_value: 99.0, },
  ]
  let res_bias = @stat.evaluate_interleaved_blocks(
    biased,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=200,
  )
  debug_inspect(res_bias.verdict, content="NoGain")
  assert_true(res_bias.order_bias_abs > 10.0)
  assert_true(res_bias.reason.contains("order bias"))
}

///|
test "v0.4.1 P1-1 & P1-2: ABBA enforces min_abs_gain and sample-size planner checks exact reachability" {
  // P1-1: Baseline 100 ms -> candidate ~90.45 ms (+9.55 ms), min_abs_gain=20.0 -> MUST be NoGain!
  let abs_blocks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 90.40, },
    { block_id: 2, order: "BA", baseline_value: 100.1, candidate_value: 90.50, },
    { block_id: 3, order: "BA", baseline_value: 99.9, candidate_value: 90.35, },
    { block_id: 4, order: "AB", baseline_value: 100.2, candidate_value: 90.60, },
    { block_id: 5, order: "AB", baseline_value: 100.0, candidate_value: 90.45, },
    { block_id: 6, order: "BA", baseline_value: 99.8, candidate_value: 90.30, },
    { block_id: 7, order: "BA", baseline_value: 100.1, candidate_value: 90.55, },
    { block_id: 8, order: "AB", baseline_value: 100.0, candidate_value: 90.42, },
  ]
  let blocked_abs = @stat.evaluate_interleaved_blocks(
    abs_blocks,
    min_abs_gain=20.0,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=300,
  )
  debug_inspect(blocked_abs.verdict, content="NoGain")
  assert_true(blocked_abs.reason.contains("20.000"))
  // Same data with min_abs_gain=5.0 -> Promote!
  let passed_abs = @stat.evaluate_interleaved_blocks(
    abs_blocks,
    min_abs_gain=5.0,
    min_rel_gain=0.02,
    alpha=0.05,
    bootstrap_resamples=300,
  )
  debug_inspect(passed_abs.verdict, content="Promote")
  // P1-2: Exact Wilcoxon p_min = 2 / 2^n & Mann-Whitney p_min = 2 / C(3k, k)
  assert_true(
    @stat.wilcoxon_min_two_sided_p(6).is_close(
      0.03125,
      absolute_tolerance=1.0e-12,
    ),
  )
  assert_true(
    @stat.wilcoxon_min_two_sided_p(8).is_close(
      0.0078125,
      absolute_tolerance=1.0e-12,
    ),
  )
  assert_true(
    @stat.wilcoxon_min_two_sided_p(10).is_close(
      0.001953125,
      absolute_tolerance=1.0e-12,
    ),
  )
  assert_true(
    @stat.mann_whitney_min_two_sided_p(6, 3).is_close(
      2.0 / 84.0,
      absolute_tolerance=1.0e-9,
    ),
  )
  // At alpha=0.007392, 6 ABBA blocks are mathematically UNREACHABLE; exact min is 9 (|AB-BA|=1), balanced rec is 10!
  let p_unreach = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.007392,
    require_significance=true,
    planned_units=6,
    min_required_units=4,
    warmup_runs=1,
  )
  inspect(p_unreach.significance_reachable, content="false")
  inspect(p_unreach.min_reachable_units, content="9")
  inspect(p_unreach.recommended_units, content="10")
  inspect(p_unreach.recommended_command_runs, content="22")
  assert_true(!p_unreach.warnings.is_empty())
  // 9 blocks at alpha=0.007392 IS reachable (p_min=0.00390625) and matches min_reachable_units=9!
  let p_nine = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.007392,
    planned_units=9,
  )
  inspect(p_nine.significance_reachable, content="true")
  inspect(p_nine.min_reachable_units, content="9")
  inspect(p_nine.recommended_units, content="10")
  // At alpha=0.01155, 8 blocks reach p_min=0.0078125 < alpha, with recommended safety margin = 10
  let p_tight = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.01155,
    require_significance=true,
    planned_units=8,
    warmup_runs=0,
  )
  inspect(p_tight.significance_reachable, content="true")
  inspect(p_tight.min_reachable_units, content="8")
  inspect(p_tight.recommended_units, content="10")
  // PairedBinaryResult exposes dynamic confidence = 1 - alpha
  let pb99 = @stat.evaluate_paired_binary_counts(
    { both_pass: 70, base_only_pass: 1, cand_only_pass: 12, both_fail: 17, },
    alpha=0.01,
  )
  assert_true(pb99.confidence.is_close(0.99, absolute_tolerance=1.0e-12))
  // P0 (v0.4.1 audit): Order-bias rejection MUST remain monotonic as min_abs_gain increases!
  // Baseline 100, AB median gain 12.3, BA median gain 6.3 -> overall median 9.3, order_bias 6.0.
  // Raising min_abs_gain across {0, 5, 7, 8, 10} MUST NEVER turn NoGain into Promote!
  let mono_blocks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 87.7, },
    { block_id: 2, order: "BA", baseline_value: 100.0, candidate_value: 93.7, },
    { block_id: 3, order: "BA", baseline_value: 100.0, candidate_value: 93.7, },
    { block_id: 4, order: "AB", baseline_value: 100.0, candidate_value: 87.7, },
    { block_id: 5, order: "AB", baseline_value: 100.0, candidate_value: 87.7, },
    { block_id: 6, order: "BA", baseline_value: 100.0, candidate_value: 93.7, },
    { block_id: 7, order: "BA", baseline_value: 100.0, candidate_value: 93.7, },
    { block_id: 8, order: "AB", baseline_value: 100.0, candidate_value: 87.7, },
    { block_id: 9, order: "AB", baseline_value: 100.0, candidate_value: 87.7, },
    { block_id: 10, order: "BA", baseline_value: 100.0, candidate_value: 93.7, },
  ]
  for thr in [0.0, 5.0, 7.0, 8.0, 10.0] {
    let r = @stat.evaluate_interleaved_blocks(
      mono_blocks,
      min_abs_gain=thr,
      min_rel_gain=0.01,
      alpha=0.05,
      bootstrap_resamples=200,
    )
    debug_inspect(r.verdict, content="NoGain")
  }
  // P1-2: Planner wilcoxon_min_two_sided_p MUST match actual wilcoxon_signed_rank
  // across BOTH exact (n <= 18) and asymptotic (n > 18) regimes!
  for n in 1..<=28 {
    let all_wins : Array[Double] = Array::makei(n, i => (i + 1).to_double())
    let (_, _, actual_p) = @stat.wilcoxon_signed_rank(all_wins)
    let planned_p = @stat.wilcoxon_min_two_sided_p(n)
    assert_true(
      planned_p.is_close(
        actual_p,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      ),
    )
  }
  // At alpha=0.00001: n=18 reachable (exact), n=20 UNREACHABLE (asymptotic CC -> recommends 26), n=26 reachable!
  let p18 = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.00001,
    planned_units=18,
  )
  inspect(p18.significance_reachable, content="true")
  let p20 = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.00001,
    planned_units=20,
  )
  inspect(p20.significance_reachable, content="false")
  inspect(p20.recommended_units, content="26")
  let p26 = @stat.plan_statistical_evaluation(
    protocol="abba",
    alpha=0.00001,
    planned_units=26,
  )
  inspect(p26.significance_reachable, content="true")
  // P1-1: ABA planner subtracts warmup_drop and uses 3*k + 2*w run count!
  let aba_p = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.01155,
    planned_units=4,
    min_required_units=3,
    warmup_runs=1,
    warmup_drop=2,
  )
  inspect(aba_p.effective_units, content="2")
  inspect(aba_p.significance_reachable, content="false")
  inspect(aba_p.estimated_command_runs, content="14")
  inspect(aba_p.min_reachable_units, content="6")
  // Multi-Primary Holm-Bonferroni lower bound (alpha=0.011550248):
  // 1 or 2 Primaries pass at k=4, 3 Primaries FAIL at k=4 (3*0.004040=0.012121 >= 0.01155) and pass at k=5!
  let holm_p1 = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.011550248,
    planned_units=4,
    min_required_units=3,
    primary_cases=1,
  )
  inspect(holm_p1.significance_reachable, content="true")
  let holm_p2 = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.011550248,
    planned_units=4,
    min_required_units=3,
    primary_cases=2,
  )
  inspect(holm_p2.significance_reachable, content="true")
  let holm_p3_4 = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.011550248,
    planned_units=4,
    min_required_units=3,
    primary_cases=3,
  )
  inspect(holm_p3_4.significance_reachable, content="false")
  inspect(holm_p3_4.min_reachable_units, content="5")
  let holm_p3_5 = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.011550248,
    planned_units=5,
    min_required_units=3,
    primary_cases=3,
  )
  inspect(holm_p3_5.significance_reachable, content="true")
  // 0 Primary cases -> no Primary Holm barrier
  let holm_p0 = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.011550248,
    planned_units=3,
    min_required_units=3,
    primary_cases=0,
  )
  inspect(holm_p0.significance_reachable, content="true")
  // ABBA rejects require_significance=false explicitly
  try
    @stat.plan_statistical_evaluation(
      protocol="abba",
      alpha=0.05,
      require_significance=false,
      planned_units=4,
    )
  catch {
    @stat.StatError::InvalidParameter(msg) =>
      assert_true(msg.contains("require_significance=false"))
    other => fail("expected InvalidParameter, got \{Repr(other)}")
  } noraise {
    _ => fail("expected abba + require_significance=false rejection")
  }
  // ABA with require_significance=false never prints false p < alpha inequality
  let aba_nosig = @stat.plan_statistical_evaluation(
    protocol="aba",
    alpha=0.01,
    require_significance=false,
    planned_units=3,
    min_required_units=3,
  )
  inspect(aba_nosig.significance_reachable, content="true")
  assert_true(!aba_nosig.recommendation.contains("< alpha"))
  assert_true(
    aba_nosig.recommendation.contains("significance testing is disabled"),
  )
}

///|
test "v0.4.1 P0: exact tie-aware Mann-Whitney and Wilcoxon permutation DP prevent coarse-timer false promotions" {
  // 1. P3-tied: A1=[100,100,100], B=[80,80,80], A2=[100,100,100] -> n1=6, n2=3, C(9,3)=84
  // Asymptotic normal gives 0.007556 (< 0.01155), but exact permutation is 2/84 = 0.023810 (>= 0.01155)!
  let mw_p3 = @stat.mann_whitney_u([100.0, 100.0, 100.0, 100.0, 100.0, 100.0], [
    80.0, 80.0, 80.0,
  ])
  inspect(mw_p3.has_ties, content="true")
  guard mw_p3.exact_p_value is Some(ex_p3) else {
    fail("expected exact permutation p-value for small tied sample")
  }
  assert_true(ex_p3.is_close(2.0 / 84.0, absolute_tolerance=1.0e-12))
  assert_true(
    mw_p3.effective_p_value.is_close(2.0 / 84.0, absolute_tolerance=1.0e-12),
  )
  assert_true(mw_p3.p_value < 0.01) // asymptotic preserved separately
  // One-sided directions with asymmetric ties (n1=6 > n2=3, flipped internal DP)
  let mw_p3_gt = @stat.mann_whitney_u(
    [100.0, 100.0, 100.0, 100.0, 100.0, 100.0],
    [80.0, 80.0, 80.0],
    alternative=Greater,
  )
  let mw_p3_lt = @stat.mann_whitney_u(
    [100.0, 100.0, 100.0, 100.0, 100.0, 100.0],
    [80.0, 80.0, 80.0],
    alternative=Less,
  )
  guard mw_p3_gt.exact_p_value is Some(ex_gt) else { fail("expected exact gt") }
  guard mw_p3_lt.exact_p_value is Some(ex_lt) else { fail("expected exact lt") }
  assert_true(ex_gt.is_close(1.0 / 84.0, absolute_tolerance=1.0e-12))
  assert_true(ex_lt.is_close(1.0, absolute_tolerance=1.0e-12))
  // 2. PPP4-tied (n1=8, n2=4 -> 2/495) and PPP5-tied (n1=10, n2=5 -> 2/3003)
  let mw_p4 = @stat.mann_whitney_u(Array::make(8, 100.0), Array::make(4, 80.0))
  assert_true(
    mw_p4.effective_p_value.is_close(2.0 / 495.0, absolute_tolerance=1.0e-12),
  )
  let mw_p5 = @stat.mann_whitney_u(Array::make(10, 100.0), Array::make(5, 80.0))
  assert_true(
    mw_p5.effective_p_value.is_close(2.0 / 3003.0, absolute_tolerance=1.0e-12),
  )
  // 3. Partial ties verified against SciPy PermutationMethod(n_resamples=inf)
  let mw_partial = @stat.mann_whitney_u([1.0, 2.0, 2.0, 3.0], [
    2.0, 3.0, 3.0, 4.0,
  ])
  guard mw_partial.exact_p_value is Some(ex_part) else {
    fail("expected exact partial tie p")
  }
  // Exact 2 * 10 / C(8,4) = 20/70 = 2/7 = 0.2857142857142857
  assert_true(ex_part.is_close(20.0 / 70.0, absolute_tolerance=1.0e-12))
  // 4. All-equal degenerate ties -> p = 1.0
  let mw_eq = @stat.mann_whitney_u([5.0, 5.0, 5.0, 5.0], [5.0, 5.0, 5.0])
  assert_true(mw_eq.effective_p_value.is_close(1.0, absolute_tolerance=1.0e-12))
  // 5. Coarse-timer A-B-A at alpha=0.01155 with k=3 MUST NOT Promote (matches planner!)
  let aba_tied = @stat.evaluate_aba(
    [100.0, 100.0, 100.0],
    [80.0, 80.0, 80.0],
    [100.0, 100.0, 100.0],
    config=@stat.AbaConfig::default(
      min_rel_gain=0.02,
      alpha=0.01155,
      require_significance=true,
      bootstrap_resamples=200,
    ),
  )
  debug_inspect(aba_tied.verdict, content="NoGain")
  // 6. Wilcoxon tied exact permutation DP: 8 identical gains -> 2 / 2^8 = 0.0078125 (NOT asymptotic 0.00596!)
  let (_, _, wp6) = @stat.wilcoxon_signed_rank(Array::make(6, 20.0))
  assert_true(wp6.is_close(0.03125, absolute_tolerance=1.0e-12))
  let (_, _, wp8) = @stat.wilcoxon_signed_rank(Array::make(8, 20.0))
  assert_true(wp8.is_close(0.0078125, absolute_tolerance=1.0e-12))
  // At alpha=0.007392, 8 tied ABBA blocks MUST be NoGain (matching planner's min_reachable_units=9)!
  let tied_abba8 : Array[@stat.InterleavedBlock] = Array::makei(8, i => {
    block_id: i + 1,
    order: if i % 2 == 0 {
      "AB"
    } else {
      "BA"
    },
    baseline_value: 100.0,
    candidate_value: 80.0,
  })
  let abba8_res = @stat.evaluate_interleaved_blocks(
    tied_abba8,
    min_rel_gain=0.02,
    alpha=0.007392,
    bootstrap_resamples=200,
  )
  debug_inspect(abba8_res.verdict, content="NoGain")
  assert_true(
    abba8_res.wilcoxon_p_value.is_close(0.0078125, absolute_tolerance=1.0e-12),
  )
}

///|
test "v0.5.0: geometric-mean scoring resists large-case hijacking and rejects non-positive values" {
  // Large case (1000 -> 1000, 0% gain), tiny case (1 -> 0.5, 50% gain), equal weight 1.0 each
  let cases : Array[@stat.CaseMeasurement] = [
    {
      case_id: "huge_ms",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.05,
      a1: [1000.0, 1000.1, 999.9, 1000.0, 1000.0],
      b: [1000.0, 1000.1, 999.9, 1000.0, 1000.0],
      a2: [1000.0, 1000.1, 999.9, 1000.0, 1000.0],
    },
    {
      case_id: "tiny_us",
      weight: 1.0,
      role: Primary,
      accuracy_passed: true,
      accuracy_status: Some(Passed),
      max_regression_ratio: 0.05,
      a1: [1.0, 1.001, 0.999, 1.0, 1.0],
      b: [0.5, 0.501, 0.499, 0.5, 0.5],
      a2: [1.0, 1.001, 0.999, 1.0, 1.0],
    },
  ]
  let cfg = @stat.AbaConfig::default(
    min_rel_gain=0.05,
    require_significance=false,
    bootstrap_resamples=120,
  )
  // Arithmetic weighted mean barely moves: ~0.05% gain
  let arith = @stat.evaluate_multi_case(cases, config=cfg)
  assert_eq(arith.effective_scoring_mode(), @stat.ScoringMode::Arithmetic)
  assert_true(arith.weighted_rel_gain < 0.01)
  // Geometric mean gives equal relative weight: 1 - sqrt(1 * 0.5) ~= 29.29%!
  let geo = @stat.evaluate_multi_case(
    cases,
    config=cfg,
    scoring_mode=GeometricMean,
  )
  assert_eq(geo.effective_scoring_mode(), @stat.ScoringMode::GeometricMean)
  assert_true(
    geo.weighted_rel_gain.is_close(
      1.0 - (0.5 : Double).sqrt(),
      relative_tolerance=1.0e-3,
    ),
  )
  // Direct aggregate_weighted rejects 0 and negative values under GeometricMean
  try @stat.aggregate_weighted([(1.0, 10.0), (1.0, 0.0)], GeometricMean) catch {
    @stat.StatError::InvalidParameter(msg) =>
      assert_true(msg.contains("strictly positive"))
    other => fail("expected InvalidParameter, got \{Repr(other)}")
  } noraise {
    _ => fail("expected non-positive geometric mean rejection")
  }
  try
    @stat.aggregate_weighted([(1.0, 10.0), (1.0, -2.0)], GeometricMean)
  catch {
    @stat.StatError::InvalidParameter(_) => ()
    other => fail("expected InvalidParameter, got \{Repr(other)}")
  } noraise {
    _ => fail("expected negative geometric mean rejection")
  }
}

///|
test "v0.5.1: bootstrap_pooled_multi_case_ci checks Arithmetic, GeometricMean, order invariance, HigherIsBetter, and non-positive rejection" {
  let c1 : @stat.CaseMeasurement = {
    case_id: "alpha",
    weight: 1.0,
    role: Primary,
    accuracy_passed: true,
    accuracy_status: Some(Passed),
    max_regression_ratio: 0.02,
    a1: [100.0, 100.2, 99.8, 100.1, 99.9],
    b: [95.0, 95.2, 94.8, 95.1, 94.9],
    a2: [100.0, 99.9, 100.1, 100.0, 100.0],
  }
  let c2 : @stat.CaseMeasurement = {
    case_id: "beta",
    weight: 2.0,
    role: Guard,
    accuracy_passed: true,
    accuracy_status: Some(Passed),
    max_regression_ratio: 0.02,
    a1: [50.0, 50.1, 49.9, 50.0, 50.0],
    b: [50.0, 50.1, 49.9, 50.0, 50.0],
    a2: [50.0, 50.0, 50.0, 50.1, 49.9],
  }
  let gm1 = @stat.bootstrap_pooled_multi_case_ci(
    [c1, c2],
    scoring_mode=GeometricMean,
    resamples=120,
    seed=202701UL,
  )
  let gm2 = @stat.bootstrap_pooled_multi_case_ci(
    [c2, c1],
    scoring_mode=GeometricMean,
    resamples=120,
    seed=202701UL,
  )
  assert_eq(gm1, gm2)
  assert_true(gm1.rel_gain.point > 0.01)
  assert_true(gm1.rel_gain.low > 0.0)
  let ar = @stat.bootstrap_pooled_multi_case_ci(
    [c1, c2],
    scoring_mode=Arithmetic,
    resamples=120,
    seed=202701UL,
  )
  // Arithmetic: (1*100 + 2*50)/3 = 66.667 -> (1*95 + 2*50)/3 = 65.0 => +2.5%
  assert_true(ar.rel_gain.point.is_close(0.025, relative_tolerance=1.0e-3))
  // HigherIsBetter reverses gain sign cleanly
  let hi = @stat.bootstrap_pooled_multi_case_ci(
    [c1, c2],
    direction=HigherIsBetter,
    scoring_mode=Arithmetic,
    resamples=120,
    seed=202701UL,
  )
  assert_true(hi.rel_gain.point.is_close(-0.025, relative_tolerance=1.0e-3))
  // Non-positive value rejected under GeometricMean
  let bad : @stat.CaseMeasurement = { ..c1, b: [0.0, 1.0, 2.0, 3.0, 4.0], }
  try
    @stat.bootstrap_pooled_multi_case_ci(
      [bad],
      scoring_mode=GeometricMean,
      resamples=40,
    )
  catch {
    @stat.StatError::InvalidParameter(msg) =>
      assert_true(msg.contains("strictly positive"))
    other => fail("expected InvalidParameter, got \{Repr(other)}")
  } noraise {
    _ => fail("expected non-positive rejection")
  }
}

///|
test "v0.6.0: evaluate_sequential_paired covers early promote, regress, futility, order guardrails, and validation errors" {
  let mk_blocks = (deltas : Array[Double], ord_fn : (Int32) -> String) => {
    let out : Array[@stat.InterleavedBlock] = []
    for i, d in deltas {
      out.push({
        block_id: i + 1,
        order: ord_fn(i),
        baseline_value: 100.0 + (i % 3).to_double() * 0.2,
        candidate_value: 100.0 + (i % 3).to_double() * 0.2 - d,
      })
    }
    out
  }
  let alt_ord = (i : Int32) => if i % 2 == 0 { "AB" } else { "BA" }
  // 1. Clean winner stops early for superiority
  let win = @stat.evaluate_sequential_paired(
    mk_blocks(
      [12.0, 11.5, 12.2, 11.8, 12.4, 11.9, 12.1, 11.7, 12.0, 12.3],
      alt_ord,
    ),
    min_rel_gain=0.05,
  )
  debug_inspect(win.verdict, content="EarlyStopPromote")
  debug_inspect(win.null_model, content="\"zero_median_sign\"")
  assert_true(win.e_value_superiority >= 40.0)
  assert_true(win.always_valid_p_superiority <= 0.05)
  assert_eq(win.e_trajectory.length(), 10)
  // 1b. ZeroMedianSign is strictly invariant to positive magnitude rescaling on
  //     either side of zero (skew-safe for asymmetric zero-median noise).
  let skewed_a = mk_blocks(
    [1.0, 1.0, -0.01, -48.52, 1.0, -0.01, 1.0, -0.01, 1.0, -0.01],
    alt_ord,
  )
  let skewed_b = mk_blocks(
    [1.0, 1.0, -1.0, -1.0, 1.0, -1.0, 1.0, -1.0, 1.0, -1.0],
    alt_ord,
  )
  let r_skew_a = @stat.evaluate_sequential_paired(skewed_a)
  let r_skew_b = @stat.evaluate_sequential_paired(skewed_b)
  assert_eq(r_skew_a.e_value_superiority, r_skew_b.e_value_superiority)
  assert_eq(r_skew_a.e_value_regression, r_skew_b.e_value_regression)
  assert_eq(r_skew_a.verdict, r_skew_b.verdict)
  // 1c. Explicit SymmetricDifference opt-in still runs and labels null_model.
  let sym_res = @stat.evaluate_sequential_paired(
    mk_blocks(
      [12.0, 11.5, 12.2, 11.8, 12.4, 11.9, 12.1, 11.7, 12.0, 12.3],
      alt_ord,
    ),
    null_model=SymmetricDifference,
    min_rel_gain=0.05,
  )
  debug_inspect(sym_res.null_model, content="\"symmetric_difference\"")
  debug_inspect(sym_res.verdict, content="EarlyStopPromote")
  // 1d. Futility stays conservative when discrete gains sit exactly on target (gap == 0).
  let exact_target = mk_blocks(
    [5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0],
    alt_ord,
  )
  let r_tgt = @stat.evaluate_sequential_paired(
    exact_target,
    alpha=0.001,
    min_abs_gain=5.0,
  )
  assert_true(r_tgt.e_value_futility < 1.0)
  debug_inspect(r_tgt.verdict, content="Continue")
  // 1e. Tie-safe directional ZeroMedianSign: 10 wins, 14 ties, 0 losses -> median=0, e_sup < 1, Continue
  let tied_deltas : Array[Double] = [
    1.0, 1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0,
    1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
  ]
  let r_tied = @stat.evaluate_sequential_paired(mk_blocks(tied_deltas, alt_ord))
  debug_inspect(r_tied.verdict, content="Continue")
  assert_eq(r_tied.point_gain, 0.0)
  assert_true(r_tied.e_value_superiority < 1.0)
  // 1f. Heavy-tie skewed stream (+1:49%, 0:50%, -49:1% realization) does not falsely stop when ties dominate
  let skew_ties : Array[Double] = [
    1.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0, -49.0, 1.0, 0.0, 1.0, 0.0, 0.0,
    1.0, 0.0, 1.0, 0.0, 0.0,
  ]
  let r_st = @stat.evaluate_sequential_paired(mk_blocks(skew_ties, alt_ord))
  debug_inspect(r_st.verdict, content="Continue")
  // 2. Regression stops early for regression
  let reg = @stat.evaluate_sequential_paired(
    mk_blocks(
      [-10.0, -9.5, -10.5, -9.8, -10.2, -9.9, -10.1, -9.7, -10.4, -9.6],
      alt_ord,
    ),
  )
  debug_inspect(reg.verdict, content="EarlyStopRegress")
  assert_true(reg.e_value_regression >= 40.0)
  // 3. Zero-gain stream against min_rel_gain=0.05 stops for futility
  let fut = @stat.evaluate_sequential_paired(
    mk_blocks(
      [0.2, -0.1, 0.3, 0.0, 0.1, -0.2, 0.2, 0.1, -0.1, 0.0, 0.3, -0.1],
      alt_ord,
    ),
    min_rel_gain=0.05,
  )
  debug_inspect(fut.verdict, content="EarlyStopFutility")
  assert_true(fut.e_value_futility >= 20.0)
  // 4. Too few blocks (< min_blocks) stays Continue
  let few = @stat.evaluate_sequential_paired(
    mk_blocks([12.0, 12.0, 12.0], alt_ord),
    min_blocks=4,
  )
  debug_inspect(few.verdict, content="Continue")
  // 5. Pure AB order or 9:1 imbalanced order stays Continue
  let pure_ab = @stat.evaluate_sequential_paired(
    mk_blocks([12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0], _ => {
      "AB"
    }),
  )
  debug_inspect(pure_ab.verdict, content="Continue")
  let imbal = @stat.evaluate_sequential_paired(
    mk_blocks([12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0], i => {
      if i == 9 {
        "BA"
      } else {
        "AB"
      }
    }),
  )
  debug_inspect(imbal.verdict, content="Continue")
  // 6. Duplicate block_id and invalid order raise InvalidConfig
  try
    @stat.evaluate_sequential_paired([
      {
        block_id: 1,
        order: "AB",
        baseline_value: 100.0,
        candidate_value: 90.0,
      },
      {
        block_id: 1,
        order: "BA",
        baseline_value: 100.0,
        candidate_value: 90.0,
      },
    ])
  catch {
    @stat.StatError::InvalidConfig(_) => ()
    other => fail("expected InvalidConfig, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate block_id error")
  }
  try
    @stat.evaluate_sequential_paired([
      {
        block_id: 1,
        order: "XY",
        baseline_value: 100.0,
        candidate_value: 90.0,
      },
    ])
  catch {
    @stat.StatError::InvalidConfig(_) => ()
    other => fail("expected InvalidConfig, got \{Repr(other)}")
  } noraise {
    _ => fail("expected invalid order error")
  }
}

///|
test "v0.6.0: evaluate_sequential_paired_binary handles promote, regress, futility, min_items, and duplicates" {
  let win_items : Array[@stat.PairedBinaryItem] = []
  let reg_items : Array[@stat.PairedBinaryItem] = []
  let fut_items : Array[@stat.PairedBinaryItem] = []
  for i in 0..<40 {
    win_items.push({
      item_id: "w\{i}",
      baseline_passed: i < 20,
      candidate_passed: i < 32,
    })
    reg_items.push({
      item_id: "r\{i}",
      baseline_passed: i < 32,
      candidate_passed: i < 20,
    })
  }
  for i in 0..<60 {
    fut_items.push({
      item_id: "f\{i}",
      baseline_passed: i % 2 == 0,
      candidate_passed: i % 2 == 0,
    })
  }
  let rw = @stat.evaluate_sequential_paired_binary(
    win_items,
    min_abs_gain=0.05,
    min_items=10,
  )
  debug_inspect(rw.verdict, content="EarlyStopPromote")
  let rr = @stat.evaluate_sequential_paired_binary(reg_items, min_items=10)
  debug_inspect(rr.verdict, content="EarlyStopRegress")
  let rf = @stat.evaluate_sequential_paired_binary(
    fut_items,
    min_abs_gain=0.10,
    min_items=10,
  )
  debug_inspect(rf.verdict, content="EarlyStopFutility")
  try
    @stat.evaluate_sequential_paired_binary([
      { item_id: "dup", baseline_passed: true, candidate_passed: true, },
      { item_id: "dup", baseline_passed: false, candidate_passed: true, },
    ])
  catch {
    @stat.StatError::InvalidConfig(_) => ()
    other => fail("expected InvalidConfig, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate item_id rejection")
  }
}

///|
test "v0.6.0: evaluate_multi_objective and Pareto frontier handle constraints, trade-offs, dominance, and fail-closed accuracy" {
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
  let mk = (v : Double, spread : Double) => {
    [
      v,
      v + spread,
      v - spread,
      v + spread * 0.5,
      v - spread * 0.5,
      v + spread * 0.2,
      v - spread * 0.2,
      v,
    ]
  }
  let cfg = @stat.AbaConfig::default(
    require_significance=true,
    bootstrap_resamples=120,
    seed=202702UL,
  )
  // Unverified accuracy fails closed by default
  let unv = @stat.evaluate_multi_objective(
    specs,
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.005),
        b: mk(0.86, 0.005),
        a2: mk(0.80, 0.005),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(85.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0005),
        b: mk(0.021, 0.0005),
        a2: mk(0.020, 0.0005),
      },
    ],
    base_config=cfg,
  )
  debug_inspect(unv.verdict, content="UnverifiedAccuracy")
  // Dominant promotion
  let dom = @stat.evaluate_multi_objective(
    specs,
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.005),
        b: mk(0.86, 0.005),
        a2: mk(0.80, 0.005),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(85.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0005),
        b: mk(0.021, 0.0005),
        a2: mk(0.020, 0.0005),
      },
    ],
    base_config=cfg,
    accuracy_status=Passed,
  )
  debug_inspect(dom.verdict, content="PromoteDominant")
  // Pareto trade-off: accuracy up, latency slower (but cost OK)
  let trd = @stat.evaluate_multi_objective(
    specs,
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.005),
        b: mk(0.88, 0.005),
        a2: mk(0.80, 0.005),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(112.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0005),
        b: mk(0.022, 0.0005),
        a2: mk(0.020, 0.0005),
      },
    ],
    base_config=cfg,
    accuracy_status=Passed,
  )
  assert_true(trd.verdict is ParetoTradeOff(..))
  // Hard constraint violated
  let vio = @stat.evaluate_multi_objective(
    specs,
    [
      {
        metric_id: "accuracy",
        a1: mk(0.80, 0.005),
        b: mk(0.90, 0.005),
        a2: mk(0.80, 0.005),
      },
      {
        metric_id: "p95_latency_ms",
        a1: mk(100.0, 0.5),
        b: mk(80.0, 0.5),
        a2: mk(100.0, 0.5),
      },
      {
        metric_id: "cost_usd",
        a1: mk(0.020, 0.0005),
        b: mk(0.030, 0.0005),
        a2: mk(0.020, 0.0005),
      },
    ],
    base_config=cfg,
    accuracy_status=Passed,
  )
  debug_inspect(vio.verdict, content="ConstraintViolated([\"cost_usd\"])")
  // Pareto frontier antichain update & pruning
  let e0 : @stat.ParetoEntry = {
    snapshot_id: "b0",
    hypothesis_id: "base",
    track: "base",
    objective_values: { "accuracy": 0.80, "p95_latency_ms": 100.0 },
    constraint_values: { "cost_usd": 0.020 },
    added_seq: 1L,
  }
  let e1 : @stat.ParetoEntry = {
    snapshot_id: "p1",
    hypothesis_id: "h1",
    track: "t1",
    objective_values: { "accuracy": 0.88, "p95_latency_ms": 112.0 },
    constraint_values: { "cost_usd": 0.022 },
    added_seq: 2L,
  }
  let (f1, k1) = @stat.update_pareto_frontier([e0], e1, specs)
  debug_inspect(k1, content="AddedNonDominated")
  inspect(f1.length(), content="2")
  let e2 : @stat.ParetoEntry = {
    snapshot_id: "p2",
    hypothesis_id: "h2",
    track: "t2",
    objective_values: { "accuracy": 0.90, "p95_latency_ms": 95.0 },
    constraint_values: { "cost_usd": 0.021 },
    added_seq: 3L,
  }
  let (f2, k2) = @stat.update_pareto_frontier(f1, e2, specs)
  debug_inspect(k2, content="DominatedAndPruned([\"b0\", \"p1\"])")
  inspect(f2.length(), content="1")
}

///|
test "v0.6.3: bootstrap_mean_ci, bootstrap_quantile_ci, all 7 ConstraintStat modes, tail min_n, validation, and sequential lag-1 diagnostics" {
  // Exact spike example: 20x 0.020 + 1x 0.750 (median=0.020, mean=0.05476, max=0.750, sum=1.150)
  let spike = Array::make(21, 0.020)
  spike[20] = 0.750
  let mean_ci = @stat.bootstrap_mean_ci(
    spike,
    resamples=400,
    confidence=0.95,
    seed=202612UL,
  )
  assert_true((mean_ci.point - (20.0 * 0.020 + 0.750) / 21.0).abs() < 1.0e-12)
  let p95_ci = @stat.bootstrap_quantile_ci(
    spike,
    0.95,
    resamples=400,
    confidence=0.95,
    seed=202612UL,
  )
  assert_true((p95_ci.point - 0.020).abs() < 1.0e-12)

  // Median passes (0.020 <= 0.025), Mean/P95/P99 fail-closed or uncertain, Max/Sum violated
  let (st_med, _) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.025,
    stat=Median,
    resamples=400,
  )
  debug_inspect(st_med, content="Satisfied")
  let (st_mean, _) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.025,
    stat=Mean,
    resamples=400,
  )
  assert_true(st_mean is Violated || st_mean is Uncertain)
  let (st_p95, _) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.025,
    stat=P95,
    resamples=400,
  )
  debug_inspect(st_p95, content="Uncertain")
  let (st_p99, _) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.025,
    stat=P99,
    resamples=400,
  )
  debug_inspect(st_p99, content="Uncertain")
  let (st_max, ci_max) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.025,
    stat=Max,
  )
  debug_inspect(st_max, content="Violated")
  inspect(ci_max.point, content="0.75")
  inspect(ci_max.resamples, content="0")
  let (st_sum, ci_sum) = @stat.evaluate_hard_constraint(
    spike,
    LowerIsBetter,
    0.525,
    stat=Sum,
  )
  debug_inspect(st_sum, content="Violated")
  assert_true((ci_sum.point - 1.150).abs() < 1.0e-12)
  let (st_min, ci_min) = @stat.evaluate_hard_constraint(
    [0.82, 0.85, 0.90],
    HigherIsBetter,
    0.84,
    stat=Min,
  )
  debug_inspect(st_min, content="Violated")
  inspect(ci_min.point, content="0.82")

  // P95 n<20 and P99 n<100 cannot certify Satisfied even on clean constant data
  let (st_p95_small, _) = @stat.evaluate_hard_constraint(
    Array::make(19, 0.010),
    LowerIsBetter,
    0.025,
    stat=P95,
    resamples=100,
  )
  debug_inspect(st_p95_small, content="Uncertain")
  let (st_p95_ok, _) = @stat.evaluate_hard_constraint(
    Array::make(20, 0.010),
    LowerIsBetter,
    0.025,
    stat=P95,
    resamples=100,
  )
  debug_inspect(st_p95_ok, content="Satisfied")
  let (st_p99_small, _) = @stat.evaluate_hard_constraint(
    Array::make(99, 0.010),
    LowerIsBetter,
    0.025,
    stat=P99,
    resamples=100,
  )
  debug_inspect(st_p99_small, content="Uncertain")
  let (st_p99_ok, _) = @stat.evaluate_hard_constraint(
    Array::make(100, 0.010),
    LowerIsBetter,
    0.025,
    stat=P99,
    resamples=100,
  )
  debug_inspect(st_p99_ok, content="Satisfied")

  // Reject constraint_stat on Objective or GuardConstraint
  let bad_specs : Array[@stat.MetricSpec] = [
    {
      metric_id: "accuracy",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.01,
      min_rel_gain: 0.01,
      constraint_stat: Some(Mean),
      modality: None,
      sample_unit: None,
    },
  ]
  try {
    let _ = @stat.evaluate_multi_objective(
      bad_specs,
      [
        {
          metric_id: "accuracy",
          a1: Array::make(6, 0.8),
          b: Array::make(6, 0.9),
          a2: Array::make(6, 0.8),
        },
      ],
      accuracy_status=Passed,
    )
    fail("expected InvalidConfig for constraint_stat on Objective")
  } catch {
    @stat.StatError::InvalidConfig(msg) =>
      assert_true(msg.contains("HardConstraint"))
    other => fail("unexpected error: \{Repr(other)}")
  }

  // Sequential lag-1 autocorrelation diagnostic: alternating vs persistent trend
  let alt_blocks : Array[@stat.InterleavedBlock] = []
  let dep_blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<24 {
    let ord = if i % 4 == 1 || i % 4 == 2 { "BA" } else { "AB" }
    let d_alt = if i % 2 == 0 { 1.0 } else { -1.0 }
    let d_dep = if i < 12 { 2.0 } else { -2.0 }
    alt_blocks.push({
      block_id: i + 1,
      order: ord,
      baseline_value: 100.0,
      candidate_value: 100.0 - d_alt,
    })
    dep_blocks.push({
      block_id: i + 1,
      order: ord,
      baseline_value: 100.0,
      candidate_value: 100.0 - d_dep,
    })
  }
  let res_alt = @stat.evaluate_sequential_paired(alt_blocks)
  debug_inspect(res_alt.dependence_warning, content="Some(false)")
  assert_true(res_alt.diff_autocorr_lag1.unwrap_or(1.0) < 0.0)
  assert_true(res_alt.assumption_note.unwrap_or("").contains("conditional"))
  let res_dep = @stat.evaluate_sequential_paired(dep_blocks)
  debug_inspect(res_dep.dependence_warning, content="Some(true)")
  assert_true(res_dep.diff_autocorr_lag1.unwrap_or(0.0) > 0.8)
  assert_true(res_dep.assumption_note.unwrap_or("").contains("WARNING"))
}

///|
test "v0.7.0: neumaier_sorted_sum order invariance, exact Sum boundaries, wilson CI, unified MO, and sequential confirmation_recommended" {
  // 1. Permutation-invariant Neumaier sorted sum
  let c42 = Array::make(42, 0.02)
  let (s42, sa42) = @stat.neumaier_sorted_sum(c42)
  assert_true((s42 - 0.84).abs() < 1.0e-12)
  assert_true((sa42 - 0.84).abs() < 1.0e-12)

  let ab : Array[Double] = []
  let ba : Array[Double] = []
  for _ in 0..<21 {
    ab.push(0.01)
  }
  for _ in 0..<21 {
    ab.push(0.09)
  }
  for _ in 0..<21 {
    ba.push(0.09)
  }
  for _ in 0..<21 {
    ba.push(0.01)
  }
  let (s_ab, _) = @stat.neumaier_sorted_sum(ab)
  let (s_ba, _) = @stat.neumaier_sorted_sum(ba)
  assert_eq(s_ab, s_ba)
  assert_true((s_ab - 2.10).abs() < 1.0e-12)

  // Exact Sum boundary checks
  for
    row in [
      (0.83, "Violated"),
      (0.839999, "Violated"),
      (0.84, "Satisfied"),
      (0.85, "Satisfied"),
    ] {
    let (lim, exp) = row
    let (st, _) = @stat.evaluate_hard_constraint(
      c42,
      LowerIsBetter,
      lim,
      stat=Sum,
    )
    debug_inspect(st, content=exp)
  }
  let (st_ab_ok, _) = @stat.evaluate_hard_constraint(
    ab,
    LowerIsBetter,
    2.10,
    stat=Sum,
  )
  let (st_ba_ok, _) = @stat.evaluate_hard_constraint(
    ba,
    LowerIsBetter,
    2.10,
    stat=Sum,
  )
  let (st_ab_bad, _) = @stat.evaluate_hard_constraint(
    ab,
    LowerIsBetter,
    2.099999,
    stat=Sum,
  )
  let (st_ba_bad, _) = @stat.evaluate_hard_constraint(
    ba,
    LowerIsBetter,
    2.099999,
    stat=Sum,
  )
  debug_inspect(st_ab_ok, content="Satisfied")
  debug_inspect(st_ba_ok, content="Satisfied")
  debug_inspect(st_ab_bad, content="Violated")
  debug_inspect(st_ba_bad, content="Violated")

  // 2. Wilson proportion CI
  let wci = @stat.wilson_proportion_ci(68, 100, confidence=0.95)
  assert_true((wci.point - 0.68).abs() < 1.0e-12)
  assert_true(wci.low > 0.57 && wci.low < 0.60)
  assert_true(wci.high > 0.76 && wci.high < 0.77)

  // 3. Unified paired-binary + continuous guard + scalar deterministic n=1 HardConstraint
  let mk_specs = (cap : Double) => {
    (
      [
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
      ] : Array[@stat.MetricSpec])
  }
  let cont_meas : Array[@stat.MetricMeasurement] = [
    {
      metric_id: "query_latency_ms",
      a1: Array::make(10, 10.0),
      b: Array::make(10, 10.1),
      a2: Array::make(10, 10.0),
    },
    {
      metric_id: "index_bytes",
      a1: [800_000.0],
      b: [5_000_000.0],
      a2: [800_000.0],
    },
  ]
  let pb_meas : Array[@stat.PairedBinaryMetricMeasurement] = [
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
  ]
  let mo_tight = @stat.evaluate_multi_objective(
    mk_specs(2_000_000.0),
    cont_meas,
    paired_binary_measurements=pb_meas,
    accuracy_status=Passed,
  )
  debug_inspect(
    mo_tight.verdict,
    content="ConstraintViolated([\"index_bytes\"])",
  )
  let mo_loose = @stat.evaluate_multi_objective(
    mk_specs(8_000_000.0),
    cont_meas,
    paired_binary_measurements=pb_meas,
    accuracy_status=Passed,
  )
  debug_inspect(mo_loose.verdict, content="PromoteDominant")
  assert_true(mo_loose.objective_holm_p_values.contains("hit_at_5"))
  assert_eq(mo_loose.metrics[0].metric_id, "hit_at_5")
  assert_true(mo_loose.metrics[0].paired_binary_detail is Some(_))
  assert_true(mo_loose.metrics[0].aba is None)
  assert_eq(mo_loose.metrics[1].metric_id, "index_bytes")
  assert_true(mo_loose.metrics[1].aba is None)
  assert_eq(mo_loose.metrics[1].constraint_observed, Some(5_000_000.0))
  assert_eq(mo_loose.metrics[2].metric_id, "query_latency_ms")
  assert_true(mo_loose.metrics[2].aba is Some(_))

  // 4. Sequential confirmation_recommended on early stop with n < 10
  let fast_blocks : Array[@stat.InterleavedBlock] = []
  for i in 0..<8 {
    fast_blocks.push({
      block_id: i + 1,
      order: if i % 4 == 1 || i % 4 == 2 {
        "BA"
      } else {
        "AB"
      },
      baseline_value: 100.0,
      candidate_value: 90.0,
    })
  }
  let res_fast = @stat.evaluate_sequential_paired(
    fast_blocks,
    min_blocks=5,
    alpha=0.10,
  )
  debug_inspect(res_fast.verdict, content="EarlyStopPromote")
  debug_inspect(res_fast.confirmation_recommended, content="Some(true)")
}

///|
test "v0.7.1: MetricModality validation, DeterministicScalar warmup immunity, and expected_modalities enforcement" {
  // 1. Reject invalid MetricSpec.modality / sample_unit combinations
  let bad_specs : Array[@stat.MetricSpec] = [
    {
      metric_id: "m_pb_low",
      unit: "ratio",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: Some(PairedBinary),
      sample_unit: Some("per_query"),
    },
    {
      metric_id: "m_pb_max",
      unit: "ratio",
      direction: HigherIsBetter,
      role: HardConstraint(limit=0.5),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Max),
      modality: Some(PairedBinary),
      sample_unit: Some("per_query"),
    },
    {
      metric_id: "m_sc_obj",
      unit: "bytes",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: Some(DeterministicScalar),
      sample_unit: Some("snapshot"),
    },
    {
      metric_id: "m_sc_med",
      unit: "bytes",
      direction: LowerIsBetter,
      role: HardConstraint(limit=100.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Median),
      modality: Some(DeterministicScalar),
      sample_unit: Some("snapshot"),
    },
    {
      metric_id: "m_blank_unit",
      unit: "ms",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: Some(ContinuousAba),
      sample_unit: Some("   "),
    },
  ]
  for bs in bad_specs {
    try {
      bs.validate_modality()
      fail("expected InvalidConfig for \{bs.metric_id}")
    } catch {
      @stat.StatError::InvalidConfig(_) => ()
      other => fail("unexpected error for \{bs.metric_id}: \{Repr(other)}")
    }
  }

  // 2. DeterministicScalar n=1 is immune to aba.warmup_drop=2
  let specs : Array[@stat.MetricSpec] = [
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
      metric_id: "latency_ms",
      unit: "ms",
      direction: LowerIsBetter,
      role: HardConstraint(limit=30.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Median),
      modality: Some(ContinuousAba),
      sample_unit: Some("batch_pass"),
    },
    {
      metric_id: "csr_bytes",
      unit: "bytes",
      direction: LowerIsBetter,
      role: HardConstraint(limit=3_000_000.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Max),
      modality: Some(DeterministicScalar),
      sample_unit: Some("doc_csr_snapshot"),
    },
  ]
  let w_cfg = @stat.AbaConfig::default(
    direction=HigherIsBetter,
    warmup_drop=2,
    bootstrap_resamples=80,
  )
  let ok = @stat.evaluate_multi_objective(
    specs,
    [
      {
        metric_id: "latency_ms",
        a1: [9.0, 8.0, 5.0, 5.1, 4.9, 5.0],
        b: [9.0, 8.0, 4.5, 4.6, 4.4, 4.5],
        a2: [9.0, 8.0, 5.0, 5.1, 4.9, 5.0],
      },
      {
        metric_id: "csr_bytes",
        a1: [368_608.0],
        b: [2_715_312.0],
        a2: [368_608.0],
      },
    ],
    paired_binary_measurements=[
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
    ],
    base_config=w_cfg,
    accuracy_status=Passed,
  )
  debug_inspect(ok.verdict, content="PromoteDominant")
  assert_eq(
    ok.metrics[0].modality,
    Some(@stat.MetricModality::DeterministicScalar),
  )
  assert_eq(ok.metrics[0].constraint_observed, Some(2_715_312.0))
  assert_eq(ok.metrics[1].modality, Some(@stat.MetricModality::PairedBinary))
  assert_eq(ok.metrics[2].modality, Some(@stat.MetricModality::ContinuousAba))

  // 3. expected_modalities rejects PairedBinary <-> ContinuousAba and ContinuousAba -> scalar n=1
  let unpinned : Array[@stat.MetricSpec] = [
    {
      metric_id: "hit_at_5",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.01,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "cost_usd",
      unit: "usd",
      direction: LowerIsBetter,
      role: HardConstraint(limit=1.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Sum),
      modality: None,
      sample_unit: None,
    },
  ]
  try {
    let _ = @stat.evaluate_multi_objective(
      unpinned,
      [
        {
          metric_id: "hit_at_5",
          a1: Array::make(10, 0.9),
          b: Array::make(10, 0.9),
          a2: Array::make(10, 0.9),
        },
        { metric_id: "cost_usd", a1: [0.5], b: [0.5], a2: [0.5], },
      ],
      expected_modalities={
        "hit_at_5": PairedBinary,
        "cost_usd": ContinuousAba,
      },
      accuracy_status=Passed,
    )
    fail("expected InvalidConfig for PairedBinary -> continuous switch")
  } catch {
    @stat.StatError::InvalidConfig(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
  try {
    let _ = @stat.evaluate_multi_objective(
      unpinned,
      [{ metric_id: "cost_usd", a1: [0.5], b: [0.5], a2: [0.5], }],
      paired_binary_measurements=[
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
      ],
      expected_modalities={
        "hit_at_5": PairedBinary,
        "cost_usd": ContinuousAba,
      },
      accuracy_status=Passed,
    )
    fail("expected InvalidConfig for ContinuousAba -> scalar switch")
  } catch {
    @stat.StatError::InvalidConfig(msg) =>
      assert_true(msg.contains("modality mismatch"))
    other => fail("unexpected error: \{Repr(other)}")
  }
}

///|
test "v0.7.2: unpinned Max/Sum HardConstraint classified as DeterministicScalar preserves full samples under warmup_drop=2" {
  let base_cfg : @stat.AbaConfig = {
    ..@stat.AbaConfig::default(),
    warmup_drop: Some(2),
  }
  let max_specs : Array[@stat.MetricSpec] = [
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
      metric_id: "doc_csr_bytes",
      unit: "bytes",
      direction: LowerIsBetter,
      role: HardConstraint(limit=3_000_000.0),
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: Some(Max),
      modality: None,
      sample_unit: None,
    },
  ]
  let res_max = @stat.evaluate_multi_objective(
    max_specs,
    [
      {
        metric_id: "doc_csr_bytes",
        a1: [368_608.0, 368_608.0, 368_608.0],
        b: [4_000_000.0, 1_000_000.0, 1_000_000.0],
        a2: [368_608.0, 368_608.0, 368_608.0],
      },
    ],
    paired_binary_measurements=[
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
    ],
    base_config=base_cfg,
    accuracy_status=Passed,
  )
  debug_inspect(
    res_max.verdict,
    content="ConstraintViolated([\"doc_csr_bytes\"])",
  )
  let csr_eval = res_max.metrics.filter(m => m.metric_id == "doc_csr_bytes")[0]
  debug_inspect(csr_eval.modality, content="Some(DeterministicScalar)")
  debug_inspect(csr_eval.constraint_stat, content="Some(Max)")
  debug_inspect(csr_eval.constraint_observed, content="Some(4000000)")
  debug_inspect(csr_eval.constraint_status, content="Violated")

  let sum_specs : Array[@stat.MetricSpec] = [
    max_specs[0],
    { ..max_specs[1], constraint_stat: Some(Sum), },
  ]
  let res_sum = @stat.evaluate_multi_objective(
    sum_specs,
    [
      {
        metric_id: "doc_csr_bytes",
        a1: [368_608.0, 368_608.0, 368_608.0],
        b: [1_200_000.0, 1_200_000.0, 1_200_000.0],
        a2: [368_608.0, 368_608.0, 368_608.0],
      },
    ],
    paired_binary_measurements=[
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
    ],
    base_config=base_cfg,
    accuracy_status=Passed,
  )
  debug_inspect(
    res_sum.verdict,
    content="ConstraintViolated([\"doc_csr_bytes\"])",
  )
  let sum_eval = res_sum.metrics.filter(m => m.metric_id == "doc_csr_bytes")[0]
  debug_inspect(sum_eval.modality, content="Some(DeterministicScalar)")
  debug_inspect(sum_eval.constraint_observed, content="Some(3600000)")
  debug_inspect(sum_eval.constraint_status, content="Violated")
}
