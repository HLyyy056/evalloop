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
