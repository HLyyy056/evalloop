///|
/// Optimization objective direction for performance metrics.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum MetricDirection {
  LowerIsBetter
  HigherIsBetter
}

///|
/// Percentile bootstrap confidence interval for a scalar statistic.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ConfidenceInterval {
  point : Double
  low : Double
  high : Double
  confidence : Double
  resamples : Int32
  seed : UInt64
}

///|
/// Percentile bootstrap confidence intervals for improvement of a candidate
/// over a baseline.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct DiffConfidenceInterval {
  direction : MetricDirection
  abs_gain : ConfidenceInterval
  rel_gain : ConfidenceInterval
  excludes_zero : Bool
}

///|
/// Deterministic SplitMix64 PRNG so bootstrap intervals are bit-identical
/// across native, Wasm, Wasm-GC, and JavaScript backends.
priv struct SplitMix64 {
  mut state : UInt64
}

///|
fn SplitMix64::new(seed : UInt64) -> SplitMix64 {
  { state: seed, }
}

///|
fn SplitMix64::next_u64(self : SplitMix64) -> UInt64 {
  self.state = self.state + 0x9e3779b97f4a7c15UL
  let mut z = self.state
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
fn SplitMix64::next_index(self : SplitMix64, bound : Int32) -> Int32 {
  (self.next_u64() % bound.to_uint64()).to_int()
}

///|
/// Deterministically derive a case-specific 64-bit seed from `(base_seed, label)`
/// using FNV-1a mixing so results are invariant to input array ordering.
pub fn derive_seed(base_seed : UInt64, label : String) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL ^ base_seed
  for ch in label {
    h = h ^ ch.to_int().to_uint64()
    h = h * 0x100000001b3UL
  }
  let rng = SplitMix64::new(h)
  rng.next_u64()
}

///|
/// Validate bootstrap hyperparameters.
fn validate_bootstrap_params(
  resamples : Int32,
  confidence : Double,
) -> Unit raise StatError {
  if resamples < 10 {
    raise StatError::InvalidParameter("resamples must be >= 10")
  }
  if !confidence.is_finite() || confidence <= 0.0 || confidence >= 1.0 {
    raise StatError::InvalidParameter("confidence must lie strictly in (0, 1)")
  }
}

///|
/// Compute a deterministic percentile bootstrap confidence interval for the
/// sample median.
pub fn bootstrap_median_ci(
  samples : ArrayView[Double],
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> ConfidenceInterval raise StatError {
  validate_bootstrap_params(resamples, confidence)
  let clean = validated_sorted(samples)
  let n = clean.length()
  let point = quantile_sorted(clean, 0.5)
  let rng = SplitMix64::new(seed)
  let boot : Array[Double] = Array(capacity=resamples)
  let draw : Array[Double] = Array::make(n, 0.0)
  for _ in 0..<resamples {
    for j in 0..<n {
      draw[j] = clean[rng.next_index(n)]
    }
    draw.sort()
    boot.push(quantile_sorted(draw, 0.5))
  }
  boot.sort()
  let alpha = 1.0 - confidence
  let low = quantile_sorted(boot, alpha / 2.0)
  let high = quantile_sorted(boot, 1.0 - alpha / 2.0)
  { point, low, high, confidence, resamples, seed, }
}

///|
/// Compute a deterministic percentile bootstrap confidence interval for the
/// sample arithmetic mean.
pub fn bootstrap_mean_ci(
  samples : ArrayView[Double],
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> ConfidenceInterval raise StatError {
  validate_bootstrap_params(resamples, confidence)
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  let clean : Array[Double] = Array(capacity=samples.length())
  let mut total = 0.0
  for i, x in samples {
    if !x.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    clean.push(x)
    total += x
  }
  let n = clean.length()
  let nd = n.to_double()
  let point = total / nd
  let rng = SplitMix64::new(seed)
  let boot : Array[Double] = Array(capacity=resamples)
  for _ in 0..<resamples {
    let mut sum = 0.0
    for _ in 0..<n {
      sum += clean[rng.next_index(n)]
    }
    boot.push(sum / nd)
  }
  boot.sort()
  let alpha = 1.0 - confidence
  let low = quantile_sorted(boot, alpha / 2.0)
  let high = quantile_sorted(boot, 1.0 - alpha / 2.0)
  { point, low, high, confidence, resamples, seed, }
}

///|
/// Compute a deterministic percentile bootstrap confidence interval for an
/// arbitrary linear-interpolated quantile `q` in `[0.0, 1.0]` (matching
/// `numpy.quantile(..., method="linear")` / R type 7).
pub fn bootstrap_quantile_ci(
  samples : ArrayView[Double],
  q : Double,
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> ConfidenceInterval raise StatError {
  if !q.is_finite() || q < 0.0 || q > 1.0 {
    raise StatError::InvalidParameter("quantile q must lie in [0.0, 1.0]")
  }
  validate_bootstrap_params(resamples, confidence)
  let clean = validated_sorted(samples)
  let n = clean.length()
  let point = quantile_sorted(clean, q)
  let rng = SplitMix64::new(seed)
  let boot : Array[Double] = Array(capacity=resamples)
  let draw : Array[Double] = Array::make(n, 0.0)
  for _ in 0..<resamples {
    for j in 0..<n {
      draw[j] = clean[rng.next_index(n)]
    }
    draw.sort()
    boot.push(quantile_sorted(draw, q))
  }
  boot.sort()
  let alpha = 1.0 - confidence
  let low = quantile_sorted(boot, alpha / 2.0)
  let high = quantile_sorted(boot, 1.0 - alpha / 2.0)
  { point, low, high, confidence, resamples, seed, }
}

///|
/// Compute deterministic percentile bootstrap confidence intervals for the
/// absolute and relative median improvement of `candidate` over `baseline`.
pub fn bootstrap_diff_ci(
  baseline : ArrayView[Double],
  candidate : ArrayView[Double],
  direction~ : MetricDirection = LowerIsBetter,
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> DiffConfidenceInterval raise StatError {
  validate_bootstrap_params(resamples, confidence)
  let base_clean = validated_sorted(baseline)
  let cand_clean = validated_sorted(candidate)
  let n_base = base_clean.length()
  let n_cand = cand_clean.length()
  let base_med = quantile_sorted(base_clean, 0.5)
  let cand_med = quantile_sorted(cand_clean, 0.5)
  let compute_gains = (b_m : Double, c_m : Double) => {
    let abs_g = match direction {
      LowerIsBetter => b_m - c_m
      HigherIsBetter => c_m - b_m
    }
    let denom = b_m.abs()
    let rel_g = if denom > 1.0e-12 { abs_g / denom } else { 0.0 }
    (abs_g, rel_g)
  }
  let (point_abs, point_rel) = compute_gains(base_med, cand_med)
  let rng = SplitMix64::new(seed)
  let boot_abs : Array[Double] = Array(capacity=resamples)
  let boot_rel : Array[Double] = Array(capacity=resamples)
  let draw_b : Array[Double] = Array::make(n_base, 0.0)
  let draw_c : Array[Double] = Array::make(n_cand, 0.0)
  for _ in 0..<resamples {
    for j in 0..<n_base {
      draw_b[j] = base_clean[rng.next_index(n_base)]
    }
    for j in 0..<n_cand {
      draw_c[j] = cand_clean[rng.next_index(n_cand)]
    }
    draw_b.sort()
    draw_c.sort()
    let (ag, rg) = compute_gains(
      quantile_sorted(draw_b, 0.5),
      quantile_sorted(draw_c, 0.5),
    )
    boot_abs.push(ag)
    boot_rel.push(rg)
  }
  boot_abs.sort()
  boot_rel.sort()
  let alpha = 1.0 - confidence
  let abs_low = quantile_sorted(boot_abs, alpha / 2.0)
  let abs_high = quantile_sorted(boot_abs, 1.0 - alpha / 2.0)
  let rel_low = quantile_sorted(boot_rel, alpha / 2.0)
  let rel_high = quantile_sorted(boot_rel, 1.0 - alpha / 2.0)
  let abs_ci : ConfidenceInterval = {
    point: point_abs,
    low: abs_low,
    high: abs_high,
    confidence,
    resamples,
    seed,
  }
  let rel_ci : ConfidenceInterval = {
    point: point_rel,
    low: rel_low,
    high: rel_high,
    confidence,
    resamples,
    seed,
  }
  let excludes_zero = abs_low > 0.0 || abs_high < 0.0
  { direction, abs_gain: abs_ci, rel_gain: rel_ci, excludes_zero, }
}

///|
/// Compute a **stratified 3-window conservative Bootstrap CI** over `(a1, b, a2)`.
///
/// Every resample independently draws `(A1*, B*, A2*)` and evaluates the EXACT
/// conservative estimator `signed_gain(conservative(med(A1*), med(A2*)), med(B*))`
/// used in A-B-A gating, eliminating any sign mismatch between point verdict
/// and bootstrap CI.
pub fn bootstrap_aba_conservative_ci(
  a1 : ArrayView[Double],
  b : ArrayView[Double],
  a2 : ArrayView[Double],
  direction~ : MetricDirection = LowerIsBetter,
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> DiffConfidenceInterval raise StatError {
  validate_bootstrap_params(resamples, confidence)
  let s_a1 = validated_sorted(a1)
  let s_b = validated_sorted(b)
  let s_a2 = validated_sorted(a2)
  let n1 = s_a1.length()
  let nb = s_b.length()
  let n2 = s_a2.length()
  let eval_cons = (m1 : Double, mb : Double, m2 : Double) => {
    let cons_a = match direction {
      LowerIsBetter => Double::min(m1, m2)
      HigherIsBetter => Double::max(m1, m2)
    }
    let abs_g = match direction {
      LowerIsBetter => cons_a - mb
      HigherIsBetter => mb - cons_a
    }
    let denom = Double::max(cons_a.abs(), 1.0e-12)
    (abs_g, abs_g / denom)
  }
  let (point_abs, point_rel) = eval_cons(
    quantile_sorted(s_a1, 0.5),
    quantile_sorted(s_b, 0.5),
    quantile_sorted(s_a2, 0.5),
  )
  let rng = SplitMix64::new(seed)
  let boot_abs : Array[Double] = Array(capacity=resamples)
  let boot_rel : Array[Double] = Array(capacity=resamples)
  let d1 : Array[Double] = Array::make(n1, 0.0)
  let db : Array[Double] = Array::make(nb, 0.0)
  let d2 : Array[Double] = Array::make(n2, 0.0)
  for _ in 0..<resamples {
    for j in 0..<n1 {
      d1[j] = s_a1[rng.next_index(n1)]
    }
    for j in 0..<nb {
      db[j] = s_b[rng.next_index(nb)]
    }
    for j in 0..<n2 {
      d2[j] = s_a2[rng.next_index(n2)]
    }
    d1.sort()
    db.sort()
    d2.sort()
    let (ag, rg) = eval_cons(
      quantile_sorted(d1, 0.5),
      quantile_sorted(db, 0.5),
      quantile_sorted(d2, 0.5),
    )
    boot_abs.push(ag)
    boot_rel.push(rg)
  }
  boot_abs.sort()
  boot_rel.sort()
  let alpha = 1.0 - confidence
  let abs_low = quantile_sorted(boot_abs, alpha / 2.0)
  let abs_high = quantile_sorted(boot_abs, 1.0 - alpha / 2.0)
  let rel_low = quantile_sorted(boot_rel, alpha / 2.0)
  let rel_high = quantile_sorted(boot_rel, 1.0 - alpha / 2.0)
  let abs_ci : ConfidenceInterval = {
    point: point_abs,
    low: abs_low,
    high: abs_high,
    confidence,
    resamples,
    seed,
  }
  let rel_ci : ConfidenceInterval = {
    point: point_rel,
    low: rel_low,
    high: rel_high,
    confidence,
    resamples,
    seed,
  }
  let excludes_zero = abs_low > 0.0 || abs_high < 0.0
  { direction, abs_gain: abs_ci, rel_gain: rel_ci, excludes_zero, }
}
