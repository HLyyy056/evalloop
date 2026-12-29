///|
/// Outcome of an A-B-A interleaved measurement window.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum AbaVerdict {
  Promote
  NoGain
  Regress
  DriftHalt
  InsufficientEvidence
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
  min_samples_per_window : Int32?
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
  min_samples_per_window? : Int32,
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
    min_samples_per_window,
  }
}

///|
/// Return the effective non-negative number of leading warmup observations to
/// drop before summarizing or comparing samples.
pub fn AbaConfig::effective_warmup_drop(self : AbaConfig) -> Int32 {
  self.warmup_drop.unwrap_or(0)
}

///|
/// Return the effective minimum samples required per window (`default = 3`).
pub fn AbaConfig::effective_min_samples(self : AbaConfig) -> Int32 {
  let v = self.min_samples_per_window.unwrap_or(3)
  if v < 1 {
    1
  } else {
    v
  }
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
  max_autocorr_lag1 : Double
  effective_n : Double
  autocorr_warning : Bool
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
/// 1. Enforces `min_samples_per_window` (default 3) so tiny/degenerate inputs
///    cannot produce zero-width CIs or false promotions (`InsufficientEvidence`).
/// 2. Trips the **drift circuit breaker** (`DriftHalt`) if `A1` and `A2`
///    medians diverge by more than `config.max_drift_ratio`.
/// 3. Computes lag-1 autocorrelation across each window; when positive serial
///    correlation `rho1 > 0.35`, computes `n_eff` and inflates the noise floor
///    by `sqrt((1 + rho) / (1 - rho))` (capped at 3x) with an explicit warning.
/// 4. Uses a **stratified 3-window conservative Bootstrap CI** aligned with the
///    exact conservative estimator and prefers `mann_whitney.effective_p_value`
///    (exact DP p-value when available).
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
  // Lag-1 autocorrelation diagnostic & effective sample size adjustment
  let r_a1 = autocorr_lag1(a1_clean)
  let r_b = autocorr_lag1(b_clean)
  let r_a2 = autocorr_lag1(a2_clean)
  let max_autocorr_lag1 = Double::max(Double::max(r_a1, r_b), r_a2)
  let min_n_raw = if a1.count <= b.count && a1.count <= a2.count {
    a1.count
  } else if b.count <= a2.count {
    b.count
  } else {
    a2.count
  }
  let effective_n = effective_sample_size(min_n_raw, max_autocorr_lag1)
  let autocorr_warning = max_autocorr_lag1 > 0.35
  let autocorr_inflation = if autocorr_warning {
    let rho = Double::min(max_autocorr_lag1, 0.8)
    Double::min(((1.0 + rho) / (1.0 - rho)).sqrt(), 3.0)
  } else {
    1.0
  }
  let max_mad = Double::max(
    Double::max(a1.consistent_mad, b.consistent_mad),
    a2.consistent_mad,
  )
  let noise_floor = config.noise_multiplier * max_mad * autocorr_inflation
  let rel_threshold = conservative_baseline.abs() * config.min_rel_gain
  let effective_threshold = Double::max(
    Double::max(config.min_abs_gain, rel_threshold),
    noise_floor,
  )
  // Pool A1 and A2 as control group for Mann-Whitney U.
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
  // Stratified 3-window conservative Bootstrap CI (aligned with conservative_baseline!)
  let bootstrap_diff = bootstrap_aba_conservative_ci(
    a1_clean,
    b_clean,
    a2_clean,
    direction=config.direction,
    resamples=config.bootstrap_resamples,
    confidence=1.0 - config.alpha,
    seed=config.seed,
  )
  let min_req = config.effective_min_samples()
  let ac_note = if autocorr_warning {
    " [autocorr r1=\{fmt_fixed(max_autocorr_lag1, 2)}, n_eff=\{fmt_fixed(effective_n, 1)}]"
  } else {
    ""
  }
  let (verdict, reason) : (AbaVerdict, String) = if min_n_raw < min_req {
    (
      AbaVerdict::InsufficientEvidence,
      "insufficient samples per window: min=\{min_n_raw} < required \{min_req} (A1=\{a1.count}, B=\{b.count}, A2=\{a2.count})",
    )
  } else if drift_exceeded {
    (
      AbaVerdict::DriftHalt,
      "A-B-A drift \{fmt_pct(drift_ratio)} exceeded limit \{fmt_pct(config.max_drift_ratio)}",
    )
  } else if rel_gain < -config.max_regression_ratio {
    (
      AbaVerdict::Regress,
      "candidate regressed by \{fmt_pct(-rel_gain)} (limit \{fmt_pct(config.max_regression_ratio)})\{ac_note}",
    )
  } else if abs_gain > effective_threshold {
    let eff_p = mann_whitney.effective_p_value
    if config.require_significance &&
      (eff_p >= config.alpha || bootstrap_diff.abs_gain.low <= 0.0) {
      (
        AbaVerdict::NoGain,
        "gain \{fmt_fixed(abs_gain, 3)} (\{fmt_pct(rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)} but lacked significance (p=\{fmt_fixed(eff_p, 4)}, CI_low=\{fmt_fixed(bootstrap_diff.abs_gain.low, 3)})\{ac_note}",
      )
    } else {
      (
        AbaVerdict::Promote,
        "gain \{fmt_fixed(abs_gain, 3)} (\{fmt_pct(rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)} (p=\{fmt_fixed(eff_p, 4)})\{ac_note}",
      )
    }
  } else {
    (
      AbaVerdict::NoGain,
      "gain \{fmt_fixed(abs_gain, 3)} (\{fmt_pct(rel_gain)}) did not exceed threshold \{fmt_fixed(effective_threshold, 3)} (noise_floor=\{fmt_fixed(noise_floor, 3)})\{ac_note}",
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
    max_autocorr_lag1,
    effective_n,
    autocorr_warning,
    mann_whitney,
    bootstrap_diff,
    reason,
  }
}
