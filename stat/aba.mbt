///|
/// Outcome of an A-B-A interleaved measurement window.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum AbaVerdict {
  Promote
  NoGain
  Regress
  DriftHalt
}

///|
/// Configuration for A-B-A drift detection and promotion thresholds.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct AbaConfig {
  direction : MetricDirection
  max_drift_ratio : Double
  noise_multiplier : Double
  min_abs_gain : Double
  min_rel_gain : Double
  max_regression_ratio : Double
  alpha : Double
  require_significance : Bool
  bootstrap_resamples : Int32
  seed : UInt64
  warmup_drop : Int32?
}

///|
/// Construct a sensible default `AbaConfig`.
pub fn AbaConfig::default(
  direction~ : MetricDirection = LowerIsBetter,
  max_drift_ratio~ : Double = 0.05,
  noise_multiplier~ : Double = 2.0,
  min_abs_gain~ : Double = 0.0,
  min_rel_gain~ : Double = 0.01,
  max_regression_ratio~ : Double = 0.02,
  alpha~ : Double = 0.05,
  require_significance~ : Bool = false,
  bootstrap_resamples~ : Int32 = 1000,
  seed~ : UInt64 = 202612UL,
  warmup_drop? : Int32,
) -> AbaConfig {
  {
    direction,
    max_drift_ratio,
    noise_multiplier,
    min_abs_gain,
    min_rel_gain,
    max_regression_ratio,
    alpha,
    require_significance,
    bootstrap_resamples,
    seed,
    warmup_drop,
  }
}

///|
/// Return the effective non-negative number of leading warmup observations to
/// drop before summarizing or comparing samples.
pub fn AbaConfig::effective_warmup_drop(self : AbaConfig) -> Int32 {
  self.warmup_drop.unwrap_or(0)
}

///|
/// Complete statistical evidence produced by an A-B-A evaluation window.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct AbaResult {
  verdict : AbaVerdict
  a1 : SampleSummary
  b : SampleSummary
  a2 : SampleSummary
  drift_abs : Double
  drift_ratio : Double
  drift_exceeded : Bool
  conservative_baseline : Double
  candidate_median : Double
  abs_gain : Double
  rel_gain : Double
  noise_floor : Double
  effective_threshold : Double
  mann_whitney : MannWhitneyResult
  bootstrap_diff : DiffConfidenceInterval
  reason : String
}

///|
/// Compute the signed improvement of `candidate` over `baseline` according to
/// `direction`. Positive values always mean improvement.
pub fn signed_gain(
  baseline : Double,
  candidate : Double,
  direction : MetricDirection,
) -> Double {
  match direction {
    LowerIsBetter => baseline - candidate
    HigherIsBetter => candidate - baseline
  }
}

///|
/// Evaluate a single interleaved A1 -> B -> A2 benchmark window.
///
/// 1. Trips the **drift circuit breaker** (`DriftHalt`) if `A1` and `A2`
///    medians diverge by more than `config.max_drift_ratio`.
/// 2. Selects the **conservative baseline** (`min(A1, A2)` for `LowerIsBetter`,
///    `max(A1, A2)` for `HigherIsBetter`) so candidate gains cannot exploit a
///    slowed-down control run.
/// 3. Computes the triple-threshold gate:
///    `max(min_abs_gain, |conservative_A| * min_rel_gain, noise_multiplier * max(MAD_A1, MAD_B, MAD_A2))`.
/// 4. Corroborates with Mann-Whitney U and deterministic Bootstrap CI.
pub fn evaluate_aba(
  a1_samples : ArrayView[Double],
  b_samples : ArrayView[Double],
  a2_samples : ArrayView[Double],
  config~ : AbaConfig = AbaConfig::default(),
) -> AbaResult raise StatError {
  if config.max_drift_ratio < 0.0 ||
    config.noise_multiplier < 0.0 ||
    config.min_abs_gain < 0.0 ||
    config.min_rel_gain < 0.0 ||
    config.max_regression_ratio < 0.0 {
    raise StatError::InvalidParameter(
      "AbaConfig thresholds must be non-negative",
    )
  }
  let warmup = config.effective_warmup_drop()
  let a1_clean = drop_warmup(a1_samples, warmup)
  let b_clean = drop_warmup(b_samples, warmup)
  let a2_clean = drop_warmup(a2_samples, warmup)
  let a1 = summarize(a1_clean)
  let b = summarize(b_clean)
  let a2 = summarize(a2_clean)
  let drift_abs = (a1.median - a2.median).abs()
  let drift_scale = Double::max(
    Double::max(a1.median.abs(), a2.median.abs()),
    1.0e-12,
  )
  let drift_ratio = drift_abs / drift_scale
  let drift_exceeded = drift_ratio > config.max_drift_ratio
  let conservative_baseline = match config.direction {
    LowerIsBetter => Double::min(a1.median, a2.median)
    HigherIsBetter => Double::max(a1.median, a2.median)
  }
  let candidate_median = b.median
  let abs_gain = signed_gain(
    conservative_baseline,
    candidate_median,
    config.direction,
  )
  let base_scale = Double::max(conservative_baseline.abs(), 1.0e-12)
  let rel_gain = abs_gain / base_scale
  let max_mad = Double::max(
    Double::max(a1.consistent_mad, b.consistent_mad),
    a2.consistent_mad,
  )
  let noise_floor = config.noise_multiplier * max_mad
  let rel_threshold = conservative_baseline.abs() * config.min_rel_gain
  let effective_threshold = Double::max(
    Double::max(config.min_abs_gain, rel_threshold),
    noise_floor,
  )
  // Pool A1 and A2 as control group for Mann-Whitney U and Bootstrap CI.
  let pooled_a : Array[Double] = Array(
    capacity=a1_clean.length() + a2_clean.length(),
  )
  for v in a1_clean {
    pooled_a.push(v)
  }
  for v in a2_clean {
    pooled_a.push(v)
  }
  let mann_whitney = mann_whitney_u(pooled_a, b_clean, alternative=TwoSided)
  let bootstrap_diff = bootstrap_diff_ci(
    pooled_a,
    b_clean,
    direction=config.direction,
    resamples=config.bootstrap_resamples,
    confidence=1.0 - config.alpha,
    seed=config.seed,
  )
  let (verdict, reason) : (AbaVerdict, String) = if drift_exceeded {
    (
      AbaVerdict::DriftHalt,
      "A-B-A drift ratio \{drift_ratio} exceeded limit \{config.max_drift_ratio}",
    )
  } else if rel_gain < -config.max_regression_ratio {
    (
      AbaVerdict::Regress,
      "candidate regressed by \{-rel_gain * 100.0}% (limit \{config.max_regression_ratio * 100.0}%)",
    )
  } else if abs_gain > effective_threshold {
    if config.require_significance &&
      (
        mann_whitney.p_value >= config.alpha ||
        bootstrap_diff.abs_gain.low <= 0.0
      ) {
      (
        AbaVerdict::NoGain,
        "gain \{abs_gain} cleared threshold \{effective_threshold} but lacked statistical significance (p=\{mann_whitney.p_value})",
      )
    } else {
      (
        AbaVerdict::Promote,
        "gain \{abs_gain} (\{rel_gain * 100.0}%) cleared effective threshold \{effective_threshold}",
      )
    }
  } else {
    (
      AbaVerdict::NoGain,
      "gain \{abs_gain} did not exceed effective threshold \{effective_threshold} (noise_floor=\{noise_floor})",
    )
  }
  {
    verdict,
    a1,
    b,
    a2,
    drift_abs,
    drift_ratio,
    drift_exceeded,
    conservative_baseline,
    candidate_median,
    abs_gain,
    rel_gain,
    noise_floor,
    effective_threshold,
    mann_whitney,
    bootstrap_diff,
    reason,
  }
}
