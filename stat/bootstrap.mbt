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
/// Compute deterministic percentile bootstrap confidence intervals for the
/// absolute and relative median improvement of `candidate` over `baseline`.
///
/// Positive values indicate improvement in the configured `direction`.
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
    let bm = quantile_sorted(draw_b, 0.5)
    let cm = quantile_sorted(draw_c, 0.5)
    let (ag, rg) = compute_gains(bm, cm)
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
