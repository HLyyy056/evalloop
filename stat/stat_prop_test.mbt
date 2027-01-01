///|
/// Generator producing non-empty finite sample arrays scaled to realistic
/// benchmark measurements.
fn gen_samples(
  min_len : Int32,
  max_len : Int32,
) -> @qc_gen.Generator[Array[Double]] {
  @qc_gen.int_range(min_len, max_len, inclusive=true).flat_map(len => {
    @qc_gen.int_range(-5000, 5000, inclusive=true)
    .map(n => n.to_double() / 10.0)
    .array_with_size(len)
  })
}

///|
test "quickcheck: quantile monotonicity and summary bounds" {
  let prop = @qc.forall(gen_samples(1, 40), xs => {
    try {
      let s = @stat.summarize(xs)
      s.min <= s.q25 &&
      s.q25 <= s.median &&
      s.median <= s.q75 &&
      s.q75 <= s.max &&
      s.iqr >= -1.0e-12 &&
      s.raw_mad >= 0.0 &&
      s.consistent_mad >= s.raw_mad - 1.0e-12
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=101UL)
}

///|
test "quickcheck: median and MAD affine equivariance" {
  let gen_input = gen_samples(3, 30).flat_map(xs => {
    @qc_gen.int_range(1, 50, inclusive=true).flat_map(scale_i => {
      @qc_gen.int_range(-200, 200, inclusive=true).map(shift_i => {
        (xs, scale_i.to_double() / 10.0, shift_i.to_double())
      })
    })
  })
  let prop = @qc.forall(gen_input, pair => {
    let (xs, scale, shift) = pair
    let transformed = xs.map(x => scale * x + shift)
    try {
      let m1 = @stat.median(xs)
      let m2 = @stat.median(transformed)
      let mad1 = @stat.consistent_mad(xs)
      let mad2 = @stat.consistent_mad(transformed)
      m2.is_close(
        scale * m1 + shift,
        relative_tolerance=1.0e-9,
        absolute_tolerance=1.0e-9,
      ) &&
      mad2.is_close(
        scale * mad1,
        relative_tolerance=1.0e-9,
        absolute_tolerance=1.0e-9,
      )
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=202UL)
}

///|
test "quickcheck: mann-whitney U invariants (sum, symmetry, p in [0,1], effect in [-1,1])" {
  let gen_pair = gen_samples(2, 20).flat_map(x => {
    gen_samples(2, 20).map(y => (x, y))
  })
  let prop = @qc.forall(gen_pair, pair => {
    let (x, y) = pair
    try {
      let r1 = @stat.mann_whitney_u(x, y)
      let r2 = @stat.mann_whitney_u(y, x)
      let prod = (x.length() * y.length()).to_double()
      (r1.u1 + r1.u2).is_close(prod, absolute_tolerance=1.0e-9) &&
      r1.u1.is_close(r2.u2, absolute_tolerance=1.0e-9) &&
      r1.p_value >= 0.0 &&
      r1.p_value <= 1.0 &&
      r1.p_value.is_close(r2.p_value, absolute_tolerance=1.0e-12) &&
      r1.rank_biserial >= -1.0 - 1.0e-12 &&
      r1.rank_biserial <= 1.0 + 1.0e-12 &&
      r1.rank_biserial.is_close(-r2.rank_biserial, absolute_tolerance=1.0e-12)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=303UL)
}

///|
test "quickcheck: bootstrap CI ordering and determinism" {
  let prop = @qc.forall(gen_samples(3, 25), xs => {
    try {
      let ci1 = @stat.bootstrap_median_ci(xs, resamples=80, seed=777UL)
      let ci2 = @stat.bootstrap_median_ci(xs, resamples=80, seed=777UL)
      ci1 == ci2 && ci1.low <= ci1.high
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=404UL)
}

///|
test "quickcheck: A-B-A conservative baseline is always min(A1, A2) for LowerIsBetter" {
  let gen_aba = gen_samples(3, 15).flat_map(a1 => {
    gen_samples(3, 15).flat_map(b => {
      gen_samples(3, 15).map(a2 => {
        (
          a1.map(v => v.abs() + 10.0),
          b.map(v => v.abs() + 10.0),
          a2.map(v => v.abs() + 10.0),
        )
      })
    })
  })
  let prop = @qc.forall(gen_aba, triple => {
    let (a1, b, a2) = triple
    try {
      let res = @stat.evaluate_aba(
        a1,
        b,
        a2,
        config=@stat.AbaConfig::default(bootstrap_resamples=40),
      )
      res.conservative_baseline.is_close(
        Double::min(res.a1.median, res.a2.median),
        absolute_tolerance=1.0e-12,
      ) &&
      res.drift_ratio >= 0.0 &&
      res.noise_floor >= 0.0 &&
      res.effective_threshold >= res.noise_floor - 1.0e-12
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=50, seed=505UL)
}

///|
test "quickcheck: multi-case evaluation is invariant to positive scaling of weights" {
  let gen_scale = @qc_gen.int_range(1, 50, inclusive=true).flat_map(w1 => {
    @qc_gen.int_range(1, 50, inclusive=true).flat_map(w2 => {
      @qc_gen.int_range(2, 100, inclusive=true).map(k => {
        (w1.to_double(), w2.to_double(), k.to_double())
      })
    })
  })
  let prop = @qc.forall(gen_scale, triple => {
    let (w1, w2, k) = triple
    let cfg = @stat.AbaConfig::default(bootstrap_resamples=40)
    let build = (a : Double, b : Double) => {
      [
        (
          {
            case_id: "p",
            weight: a,
            role: Primary,
            accuracy_passed: true,
            accuracy_status: None,
            max_regression_ratio: 0.02,
            a1: [100.0, 100.2, 99.8, 100.1, 99.9],
            b: [88.0, 88.2, 87.8, 88.1, 87.9],
            a2: [100.1, 100.0, 99.9, 100.2, 99.8],
          } : @stat.CaseMeasurement),
        {
          case_id: "g",
          weight: b,
          role: Guard,
          accuracy_passed: true,
          accuracy_status: None,
          max_regression_ratio: 0.02,
          a1: [50.0, 50.1, 49.9, 50.0, 50.0],
          b: [50.0, 50.1, 49.9, 50.0, 50.0],
          a2: [50.0, 50.1, 49.9, 50.0, 50.0],
        },
      ]
    }
    try {
      let r1 = @stat.evaluate_multi_case(build(w1, w2), config=cfg)
      let r2 = @stat.evaluate_multi_case(build(w1 * k, w2 * k), config=cfg)
      r1.verdict == r2.verdict &&
      r1.weighted_baseline.is_close(
        r2.weighted_baseline,
        relative_tolerance=1.0e-12,
      ) &&
      r1.weighted_candidate.is_close(
        r2.weighted_candidate,
        relative_tolerance=1.0e-12,
      ) &&
      r1.weighted_noise_floor.is_close(
        r2.weighted_noise_floor,
        relative_tolerance=1.0e-12,
      )
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=506UL)
}

///|
test "quickcheck: O((n+m)log(n+m)log R) Hodges-Lehmann matches brute-force exact median" {
  let gen_pair = gen_samples(1, 25).flat_map(x => {
    gen_samples(1, 25).map(y => (x, y))
  })
  let prop = @qc.forall(gen_pair, pair => {
    let (x, y) = pair
    try {
      let fast = @stat.hodges_lehmann_shift(x, y)
      let diffs : Array[Double] = Array(capacity=x.length() * y.length())
      for xv in x {
        for yv in y {
          diffs.push(xv - yv)
        }
      }
      diffs.sort()
      let n = diffs.length()
      let brute = if n % 2 == 1 {
        diffs[n / 2]
      } else {
        0.5 * (diffs[n / 2 - 1] + diffs[n / 2])
      }
      fast.is_close(brute, absolute_tolerance=1.0e-12)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=606UL)
}

///|
test "quickcheck: 3-window conservative bootstrap point estimate always matches abs_gain" {
  let gen_aba = gen_samples(3, 12).flat_map(a1 => {
    gen_samples(3, 12).flat_map(b => {
      gen_samples(3, 12).map(a2 => {
        (
          a1.map(v => v.abs() + 10.0),
          b.map(v => v.abs() + 10.0),
          a2.map(v => v.abs() + 10.0),
        )
      })
    })
  })
  let prop = @qc.forall(gen_aba, triple => {
    let (a1, b, a2) = triple
    try {
      let res = @stat.evaluate_aba(
        a1,
        b,
        a2,
        config=@stat.AbaConfig::default(bootstrap_resamples=40),
      )
      res.bootstrap_diff.abs_gain.point.is_close(
        res.abs_gain,
        absolute_tolerance=1.0e-9,
      ) &&
      res.bootstrap_diff.abs_gain.low <= res.bootstrap_diff.abs_gain.high
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=707UL)
}

///|
test "quickcheck: Holm-Bonferroni adjusted p-values bound raw p-values in [p, 1]" {
  let gen_ps = @qc_gen.int_range(1, 10, inclusive=true).flat_map(n => {
    @qc_gen.int_range(0, 1000, inclusive=true)
    .map(v => v.to_double() / 1000.0)
    .array_with_size(n)
  })
  let prop = @qc.forall(gen_ps, ps => {
    let pairs : Array[(String, Double)] = []
    for i, p in ps {
      pairs.push(("c\{i}", p))
    }
    let adj = @stat.holm_bonferroni(pairs)
    let mut ok = true
    for item in pairs {
      let a = adj.get(item.0).unwrap_or(-1.0)
      if a < item.1 - 1.0e-12 || a > 1.0 + 1.0e-12 {
        ok = false
      }
    }
    ok
  })
  @qc.quick_check(prop, max_success=80, seed=808UL)
}

///|
test "quickcheck: ABBA promotion verdict is strictly monotonic in min_abs_gain and min_rel_gain" {
  let gen_abba_mono = @qc_gen.int_range(4, 10, inclusive=true).flat_map(half => {
    let n = half * 2
    @qc_gen.int_range(-50, 250, inclusive=true)
    .array_with_size(n)
    .flat_map(deltas => {
      @qc_gen.int_range(0, 150, inclusive=true).flat_map(a1 => {
        @qc_gen.int_range(0, 150, inclusive=true).flat_map(a2 => {
          @qc_gen.int_range(0, 200, inclusive=true).flat_map(r1 => {
            @qc_gen.int_range(0, 200, inclusive=true).map(r2 => {
              let blocks : Array[@stat.InterleavedBlock] = Array(capacity=n)
              for i in 0..<n {
                let ord = if i % 4 == 1 || i % 4 == 2 { "BA" } else { "AB" }
                let base = 100.0 + i.to_double() * 0.1
                let cand = base - deltas[i].to_double() / 10.0
                blocks.push({
                  block_id: i + 1,
                  order: ord,
                  baseline_value: base,
                  candidate_value: cand,
                })
              }
              let lo_abs = Int32::min(a1, a2).to_double() / 10.0
              let hi_abs = Int32::max(a1, a2).to_double() / 10.0
              let lo_rel = Int32::min(r1, r2).to_double() / 1000.0
              let hi_rel = Int32::max(r1, r2).to_double() / 1000.0
              (blocks, lo_abs, hi_abs, lo_rel, hi_rel)
            })
          })
        })
      })
    })
  })
  let prop = @qc.forall(gen_abba_mono, item => {
    let (blocks, lo_abs, hi_abs, lo_rel, hi_rel) = item
    try {
      let r_lo = @stat.evaluate_interleaved_blocks(
        blocks,
        min_abs_gain=lo_abs,
        min_rel_gain=lo_rel,
        bootstrap_resamples=60,
        seed=909UL,
      )
      let r_hi = @stat.evaluate_interleaved_blocks(
        blocks,
        min_abs_gain=hi_abs,
        min_rel_gain=hi_rel,
        bootstrap_resamples=60,
        seed=909UL,
      )
      // Stricter thresholds can NEVER flip a non-Promote into Promote!
      !(r_hi.verdict is Promote) || r_lo.verdict is Promote
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=909UL)
}

///|
test "quickcheck: exact tie-aware Mann-Whitney and Wilcoxon never undercut planner p_min" {
  let gen_tied_pair = @qc_gen.int_range(2, 10, inclusive=true).flat_map(n1 => {
    @qc_gen.int_range(2, 8, inclusive=true).flat_map(n2 => {
      // Small discrete domain [0..3] forces frequent ties across both samples
      @qc_gen.int_range(0, 3, inclusive=true)
      .array_with_size(n1)
      .flat_map(xs => {
        @qc_gen.int_range(0, 3, inclusive=true)
        .array_with_size(n2)
        .map(ys => (xs.map(v => v.to_double()), ys.map(v => v.to_double())))
      })
    })
  })
  let prop_mwu = @qc.forall(gen_tied_pair, pair => {
    let (xs, ys) = pair
    try {
      let res = @stat.mann_whitney_u(xs, ys, alternative=TwoSided)
      let bound = @stat.mann_whitney_min_two_sided_p(xs.length(), ys.length())
      match res.exact_p_value {
        Some(ex_p) =>
          ex_p >= bound - 1.0e-12 &&
          ex_p <= 1.0 + 1.0e-12 &&
          res.effective_p_value == ex_p
        None => false
      }
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop_mwu, max_success=100, seed=1010UL)
  let gen_tied_gains = @qc_gen.int_range(2, 14, inclusive=true).flat_map(n => {
    @qc_gen.int_range(-2, 2, inclusive=true)
    .array_with_size(n)
    .map(gs => gs.map(v => v.to_double()))
  })
  let prop_wx = @qc.forall(gen_tied_gains, gs => {
    try {
      let (_, _, p) = @stat.wilcoxon_signed_rank(gs)
      let mut nz = 0
      for g in gs {
        if g != 0.0 {
          nz += 1
        }
      }
      let bound = @stat.wilcoxon_min_two_sided_p(nz)
      p >= bound - 1.0e-12 && p <= 1.0 + 1.0e-12
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop_wx, max_success=100, seed=1111UL)
}

///|
test "quickcheck: geometric-mean multi-case relative gain is scale-invariant per case" {
  let gen_scale = @qc_gen.int_range(1, 5000, inclusive=true).flat_map(s1 => {
    @qc_gen.int_range(1, 5000, inclusive=true).map(s2 => {
      (s1.to_double() / 10.0, s2.to_double() / 10.0)
    })
  })
  let prop = @qc.forall(gen_scale, scales => {
    let (s1, s2) = scales
    let cfg = @stat.AbaConfig::default(
      min_rel_gain=0.02,
      require_significance=false,
      bootstrap_resamples=60,
      seed=1212UL,
    )
    let build = (k1 : Double, k2 : Double) => {
      [
        (
          {
            case_id: "c1",
            weight: 1.0,
            role: Primary,
            accuracy_passed: true,
            accuracy_status: Some(Passed),
            max_regression_ratio: 0.05,
            a1: [10.0 * k1, 10.1 * k1, 9.9 * k1, 10.0 * k1, 10.0 * k1],
            b: [8.5 * k1, 8.6 * k1, 8.4 * k1, 8.5 * k1, 8.5 * k1],
            a2: [10.0 * k1, 10.1 * k1, 9.9 * k1, 10.0 * k1, 10.0 * k1],
          } : @stat.CaseMeasurement),
        {
          case_id: "c2",
          weight: 2.0,
          role: Guard,
          accuracy_passed: true,
          accuracy_status: Some(Passed),
          max_regression_ratio: 0.05,
          a1: [20.0 * k2, 20.1 * k2, 19.9 * k2, 20.0 * k2, 20.0 * k2],
          b: [19.0 * k2, 19.1 * k2, 18.9 * k2, 19.0 * k2, 19.0 * k2],
          a2: [20.0 * k2, 20.1 * k2, 19.9 * k2, 20.0 * k2, 20.0 * k2],
        },
      ]
    }
    try {
      let r1 = @stat.evaluate_multi_case(
        build(1.0, 1.0),
        config=cfg,
        scoring_mode=GeometricMean,
      )
      let r2 = @stat.evaluate_multi_case(
        build(s1, s2),
        config=cfg,
        scoring_mode=GeometricMean,
      )
      r1.weighted_rel_gain.is_close(
        r2.weighted_rel_gain,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      ) &&
      r1.weighted_bootstrap.rel_gain.low.is_close(
        r2.weighted_bootstrap.rel_gain.low,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      ) &&
      r1.verdict == r2.verdict
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1212UL)
}

///|
test "quickcheck: bootstrap_pooled_multi_case_ci is invariant to per-case scaling and case order" {
  let gen_scale = @qc_gen.int_range(1, 3000, inclusive=true).flat_map(s1 => {
    @qc_gen.int_range(1, 3000, inclusive=true).map(s2 => {
      (s1.to_double() / 10.0, s2.to_double() / 10.0)
    })
  })
  let prop = @qc.forall(gen_scale, scales => {
    let (s1, s2) = scales
    let mk = (k1 : Double, k2 : Double) => {
      let c1 : @stat.CaseMeasurement = {
        case_id: "c1",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [10.0 * k1, 10.1 * k1, 9.9 * k1, 10.0 * k1, 10.05 * k1],
        b: [9.8 * k1, 9.9 * k1, 9.7 * k1, 9.8 * k1, 9.85 * k1],
        a2: [10.0 * k1, 9.95 * k1, 10.05 * k1, 10.0 * k1, 10.0 * k1],
      }
      let c2 : @stat.CaseMeasurement = {
        case_id: "c2",
        weight: 3.0,
        role: Guard,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [25.0 * k2, 25.2 * k2, 24.8 * k2, 25.1 * k2, 24.9 * k2],
        b: [25.0 * k2, 25.1 * k2, 24.9 * k2, 25.0 * k2, 25.0 * k2],
        a2: [25.0 * k2, 24.9 * k2, 25.1 * k2, 25.0 * k2, 25.0 * k2],
      }
      (c1, c2)
    }
    try {
      let (a1, b1) = mk(1.0, 1.0)
      let (a2, b2) = mk(s1, s2)
      let r1 = @stat.bootstrap_pooled_multi_case_ci(
        [a1, b1],
        scoring_mode=GeometricMean,
        resamples=80,
        seed=1313UL,
      )
      let r2 = @stat.bootstrap_pooled_multi_case_ci(
        [b2, a2],
        scoring_mode=GeometricMean,
        resamples=80,
        seed=1313UL,
      )
      r1.rel_gain.point.is_close(
        r2.rel_gain.point,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      ) &&
      r1.rel_gain.low.is_close(
        r2.rel_gain.low,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      ) &&
      r1.rel_gain.high.is_close(
        r2.rel_gain.high,
        relative_tolerance=1.0e-12,
        absolute_tolerance=1.0e-12,
      )
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1313UL)
}

///|
test "quickcheck: sequential paired e-values are strictly positive finite, always_valid_p in (0, 1], and monotonic in min_abs_gain" {
  let gen_shift = @qc_gen.int_range(-20, 40, inclusive=true).flat_map(sh => {
    @qc_gen.int_range(0, 25, inclusive=true).map(thr => (sh, thr))
  })
  let prop = @qc.forall(gen_shift, pair => {
    let (sh, thr_int) = pair
    let d = sh.to_double() * 0.5
    let low_thr = thr_int.to_double() * 0.5
    let high_thr = low_thr + 2.0
    let blocks : Array[@stat.InterleavedBlock] = []
    for i in 0..<10 {
      let jitter = if i % 2 == 0 { 0.4 } else { -0.4 }
      blocks.push({
        block_id: i + 1,
        order: if i % 2 == 0 {
          "AB"
        } else {
          "BA"
        },
        baseline_value: 100.0,
        candidate_value: 100.0 - d + jitter,
      })
    }
    try {
      let r_lo = @stat.evaluate_sequential_paired(blocks, min_abs_gain=low_thr)
      let r_hi = @stat.evaluate_sequential_paired(blocks, min_abs_gain=high_thr)
      let r_sym_lo = @stat.evaluate_sequential_paired(
        blocks,
        null_model=SymmetricDifference,
        min_abs_gain=low_thr,
      )
      let r_sym_hi = @stat.evaluate_sequential_paired(
        blocks,
        null_model=SymmetricDifference,
        min_abs_gain=high_thr,
      )
      let ok_nums = r_lo.e_value_superiority.is_finite() &&
        r_lo.e_value_superiority > 0.0 &&
        r_lo.e_value_regression.is_finite() &&
        r_lo.e_value_regression > 0.0 &&
        r_lo.e_value_futility.is_finite() &&
        r_lo.e_value_futility > 0.0 &&
        r_lo.always_valid_p_superiority > 0.0 &&
        r_lo.always_valid_p_superiority <= 1.0 &&
        r_lo.always_valid_p_regression > 0.0 &&
        r_lo.always_valid_p_regression <= 1.0 &&
        r_lo.always_valid_p_futility > 0.0 &&
        r_lo.always_valid_p_futility <= 1.0
      let mono_ok = if !(r_lo.verdict is EarlyStopPromote) {
        !(r_hi.verdict is EarlyStopPromote)
      } else {
        true
      }
      let sym_mono_ok = if !(r_sym_lo.verdict is EarlyStopPromote) {
        !(r_sym_hi.verdict is EarlyStopPromote)
      } else {
        true
      }
      ok_nums && mono_ok && sym_mono_ok
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1414UL)
}

///|
test "quickcheck: ZeroMedianSign sequential e-values are strictly skew-invariant" {
  let gen = @qc_gen.int_range(1, 20, inclusive=true).flat_map(k_pos => {
    @qc_gen.int_range(1, 50, inclusive=true).map(k_neg => (k_pos, k_neg))
  })
  let prop = @qc.forall(gen, pair => {
    let (k_pos, k_neg) = pair
    let base_diffs : Array[Double] = [
      1.0, -1.0, 0.0, 1.0, -1.0, 1.0, -1.0, 1.0, 0.0, -1.0,
    ]
    let b1 : Array[@stat.InterleavedBlock] = []
    let b2 : Array[@stat.InterleavedBlock] = []
    for i, d in base_diffs {
      let scaled = if d > 0.0 {
        d * k_pos.to_double()
      } else if d < 0.0 {
        d * k_neg.to_double()
      } else {
        0.0
      }
      let ord = if i % 2 == 0 { "AB" } else { "BA" }
      b1.push({
        block_id: i + 1,
        order: ord,
        baseline_value: 200.0,
        candidate_value: 200.0 - d,
      })
      b2.push({
        block_id: i + 1,
        order: ord,
        baseline_value: 200.0,
        candidate_value: 200.0 - scaled,
      })
    }
    try {
      let r1 = @stat.evaluate_sequential_paired(b1)
      let r2 = @stat.evaluate_sequential_paired(b2)
      r1.e_value_superiority == r2.e_value_superiority &&
      r1.e_value_regression == r2.e_value_regression &&
      r1.verdict == r2.verdict
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1415UL)
}

///|
test "quickcheck: ZeroMedianSign never emits EarlyStopPromote when sample median <= 0" {
  let gen = @qc_gen.int_range(0, 5, inclusive=true).flat_map(wins => {
    @qc_gen.int_range(0, 5, inclusive=true).map(losses => (wins, losses))
  })
  let prop = @qc.forall(gen, pair => {
    let (wins, losses) = pair
    let blocks : Array[@stat.InterleavedBlock] = []
    for i in 0..<10 {
      let d = if i < wins {
        1.0
      } else if i < wins + losses {
        -10.0
      } else {
        0.0
      }
      blocks.push({
        block_id: i + 1,
        order: if i % 2 == 0 {
          "AB"
        } else {
          "BA"
        },
        baseline_value: 200.0,
        candidate_value: 200.0 - d,
      })
    }
    try {
      let res = @stat.evaluate_sequential_paired(blocks)
      !(res.verdict is EarlyStopPromote) &&
      (if wins <= 4 { res.point_gain <= 0.0 } else { true })
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=1416UL)
}

///|
test "quickcheck: sequential paired binary threshold monotonicity" {
  let gen = @qc_gen.int_range(0, 20, inclusive=true).flat_map(fixes => {
    @qc_gen.int_range(0, 25, inclusive=true).map(thr => (fixes, thr))
  })
  let prop = @qc.forall(gen, pair => {
    let (fixes, thr_i) = pair
    let lo = thr_i.to_double() * 0.01
    let hi = Double::min(0.95, lo + 0.08)
    let items : Array[@stat.PairedBinaryItem] = []
    for i in 0..<40 {
      items.push({
        item_id: "q\{i}",
        baseline_passed: false,
        candidate_passed: i < fixes,
      })
    }
    try {
      let r1 = @stat.evaluate_sequential_paired_binary(
        items,
        min_abs_gain=lo,
        min_items=10,
      )
      let r2 = @stat.evaluate_sequential_paired_binary(
        items,
        min_abs_gain=hi,
        min_items=10,
      )
      let ok = r1.always_valid_p_superiority > 0.0 &&
        r1.always_valid_p_superiority <= 1.0
      let mono = if !(r1.verdict is EarlyStopPromote) {
        !(r2.verdict is EarlyStopPromote)
      } else {
        true
      }
      ok && mono
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1515UL)
}

///|
test "quickcheck: update_pareto_frontier always maintains a strict antichain" {
  let specs : Array[@stat.MetricSpec] = [
    {
      metric_id: "acc",
      unit: "ratio",
      direction: HigherIsBetter,
      role: Objective,
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
    {
      metric_id: "lat",
      unit: "ms",
      direction: LowerIsBetter,
      role: Objective,
      min_abs_gain: 0.0,
      min_rel_gain: 0.0,
      constraint_stat: None,
      modality: None,
      sample_unit: None,
    },
  ]
  let gen_pts = @qc_gen.int_range(1, 20, inclusive=true).flat_map(a => {
    @qc_gen.int_range(1, 20, inclusive=true).flat_map(b => {
      @qc_gen.int_range(1, 20, inclusive=true).flat_map(c => {
        @qc_gen.int_range(1, 20, inclusive=true).map(d => (a, b, c, d))
      })
    })
  })
  let prop = @qc.forall(gen_pts, t => {
    let (a1, l1, a2, l2) = t
    let mk_e = (id : String, acc : Int32, lat : Int32, seq : Int64) => {
      (
        {
          snapshot_id: id,
          hypothesis_id: id,
          track: "t",
          objective_values: {
            "acc": acc.to_double() / 20.0,
            "lat": lat.to_double() * 5.0,
          },
          constraint_values: {},
          added_seq: seq,
        } : @stat.ParetoEntry)
    }
    let (f1, _) = @stat.update_pareto_frontier(
      [],
      mk_e("s1", a1, l1, 1L),
      specs,
    )
    let (f2, _) = @stat.update_pareto_frontier(
      f1,
      mk_e("s2", a2, l2, 2L),
      specs,
    )
    let mut antichain = true
    for i in 0..<f2.length() {
      for j in 0..<f2.length() {
        if i != j && @stat.pareto_dominates(f2[i], f2[j], specs) {
          antichain = false
        }
      }
    }
    antichain && !f2.is_empty()
  })
  @qc.quick_check(prop, max_success=80, seed=1616UL)
}

///|
test "quickcheck: tightening HardConstraint limit never turns Violated or Uncertain into Promote" {
  let gen = @qc_gen.int_range(80, 140, inclusive=true).flat_map(lim_i => {
    @qc_gen.int_range(95, 115, inclusive=true).map(val_i => (lim_i, val_i))
  })
  let prop = @qc.forall(gen, pair => {
    let (lim_i, val_i) = pair
    let loose = lim_i.to_double()
    let tight = loose - 10.0
    let v = val_i.to_double()
    let mk_specs = (lim : Double) => {
      [
        (
          {
            metric_id: "acc",
            unit: "ratio",
            direction: HigherIsBetter,
            role: Objective,
            min_abs_gain: 0.01,
            min_rel_gain: 0.01,
            constraint_stat: None,
            modality: None,
            sample_unit: None,
          } : @stat.MetricSpec),
        {
          metric_id: "lat",
          unit: "ms",
          direction: LowerIsBetter,
          role: HardConstraint(limit=lim),
          min_abs_gain: 0.0,
          min_rel_gain: 0.0,
          constraint_stat: None,
          modality: None,
          sample_unit: None,
        },
      ]
    }
    let meas : Array[@stat.MetricMeasurement] = [
      {
        metric_id: "acc",
        a1: [0.80, 0.801, 0.799, 0.80, 0.801, 0.799],
        b: [0.88, 0.881, 0.879, 0.88, 0.881, 0.879],
        a2: [0.80, 0.801, 0.799, 0.80, 0.801, 0.799],
      },
      {
        metric_id: "lat",
        a1: [95.0, 96.0, 94.0, 95.5, 94.5, 95.0],
        b: [v, v + 1.0, v - 1.0, v + 0.5, v - 0.5, v],
        a2: [95.0, 96.0, 94.0, 95.5, 94.5, 95.0],
      },
    ]
    let cfg = @stat.AbaConfig::default(
      require_significance=false,
      bootstrap_resamples=60,
      seed=1717UL,
    )
    try {
      let r_loose = @stat.evaluate_multi_objective(
        mk_specs(loose),
        meas,
        base_config=cfg,
        accuracy_status=Passed,
      )
      let r_tight = @stat.evaluate_multi_objective(
        mk_specs(tight),
        meas,
        base_config=cfg,
        accuracy_status=Passed,
      )
      let loose_blocked = r_loose.verdict is ConstraintViolated(_) ||
        r_loose.verdict is ConstraintUncertain(_)
      let tight_passed = r_tight.verdict is PromoteDominant ||
        r_tight.verdict is ParetoTradeOff(..)
      !(loose_blocked && tight_passed)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=1717UL)
}

///|
test "quickcheck: tightening limit across all 7 ConstraintStat modes never turns Violated or Uncertain into Satisfied" {
  let stats : Array[@stat.ConstraintStat] = [
    Median,
    Mean,
    P95,
    P99,
    Max,
    Min,
    Sum,
  ]
  let gen = @qc_gen.int_range(0, 6, inclusive=true).flat_map(si => {
    @qc_gen.int_range(10, 80, inclusive=true).flat_map(lim_i => {
      @qc_gen.int_range(1, 5, inclusive=true).map(step => (si, lim_i, step))
    })
  })
  let prop = @qc.forall(gen, triple => {
    let (si, lim_i, step) = triple
    let st_kind = stats[si]
    let loose = if st_kind is Sum {
      lim_i.to_double() * 20.0
    } else {
      lim_i.to_double()
    }
    let tight = loose - step.to_double()
    let samples : Array[Double] = []
    for j in 0..<22 {
      samples.push(if j == 21 { 90.0 } else { 30.0 + (j % 5).to_double() })
    }
    try {
      let (s_loose, _) = @stat.evaluate_hard_constraint(
        samples,
        LowerIsBetter,
        loose,
        stat=st_kind,
        resamples=40,
        seed=1818UL,
      )
      let (s_tight, _) = @stat.evaluate_hard_constraint(
        samples,
        LowerIsBetter,
        tight,
        stat=st_kind,
        resamples=40,
        seed=1818UL,
      )
      let loose_blocked = s_loose is Violated || s_loose is Uncertain
      !(loose_blocked && s_tight is Satisfied)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=1818UL)
}

///|
test "quickcheck: neumaier_sorted_sum and ConstraintStat::Sum are permutation-invariant" {
  let gen_vals = @qc_gen.int_range(1, 30, inclusive=true).flat_map(len => {
    @qc_gen.int_range(1, 200, inclusive=true)
    .map(cents => cents.to_double() / 100.0)
    .array_with_size(len)
  })
  let prop = @qc.forall(gen_vals, xs => {
    let rev : Array[Double] = []
    for i = xs.length() - 1; i >= 0; i = i - 1 {
      rev.push(xs[i])
    }
    let rot : Array[Double] = []
    let shift = xs.length() / 2
    for i in 0..<xs.length() {
      rot.push(xs[(i + shift) % xs.length()])
    }
    try {
      let (s1, a1) = @stat.neumaier_sorted_sum(xs)
      let (s2, a2) = @stat.neumaier_sorted_sum(rev)
      let (s3, a3) = @stat.neumaier_sorted_sum(rot)
      let (st1, _) = @stat.evaluate_hard_constraint(
        xs,
        LowerIsBetter,
        s1,
        stat=Sum,
      )
      let (st2, _) = @stat.evaluate_hard_constraint(
        rev,
        LowerIsBetter,
        s1,
        stat=Sum,
      )
      let (st3, _) = @stat.evaluate_hard_constraint(
        rot,
        LowerIsBetter,
        s1,
        stat=Sum,
      )
      s1 == s2 &&
      s1 == s3 &&
      a1 == a2 &&
      a1 == a3 &&
      st1 is Satisfied &&
      st2 is Satisfied &&
      st3 is Satisfied
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=1919UL)
}
