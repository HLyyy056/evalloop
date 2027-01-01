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
