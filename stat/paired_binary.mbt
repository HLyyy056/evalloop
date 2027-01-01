///|
/// 2x2 contingency table for paired binary per-item outcomes (ideal for LLM,
/// RAG, unit-test, and classification pass/fail evaluations).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PairedBinaryCounts {
  /// Both baseline and candidate passed (`n11`).
  both_pass : Int32
  /// Baseline passed, candidate failed (`n10`, regressions).
  base_only_pass : Int32
  /// Baseline failed, candidate passed (`n01`, fixes/improvements).
  cand_only_pass : Int32
  /// Both baseline and candidate failed (`n00`).
  both_fail : Int32
}

///|
/// Verdict for paired per-item binary pass/fail evaluations, including explicit
/// dataset completeness guard (`IncompleteDataset`).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum PairedBinaryVerdict {
  Promote
  NoGain
  Regress
  InsufficientEvidence
  IncompleteDataset
}

///|
/// Exact McNemar & Newcombe-Wilson paired binomial evaluation result.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PairedBinaryResult {
  verdict : PairedBinaryVerdict
  counts : PairedBinaryCounts
  total : Int32
  matched_items : Int32
  union_items : Int32
  missing_in_candidate : Int32
  missing_in_baseline : Int32
  coverage : Double
  baseline_pass_rate : Double
  candidate_pass_rate : Double
  pass_rate_diff : Double
  confidence : Double
  ci_low : Double
  ci_high : Double
  mcnemar_exact_p : Double
  mcnemar_chi2_p : Double
  reason : String
}

///|
/// Lanczos log-gamma approximation for numerically stable exact binomial
/// probabilities even at large discordant counts (`b + c > 1000`).
fn lgamma(x : Double) -> Double {
  let coeffs : Array[Double] = [
    76.18009172947146, -86.50532032941677, 24.01409824083091, -1.231739572450155,
    0.1208650973866179e-2, -0.5395239384953e-5,
  ]
  let mut y = x
  let mut tmp = x + 5.5
  tmp -= (x + 0.5) * @math.ln(tmp)
  let mut ser = 1.000000000190015
  for c in coeffs {
    y += 1.0
    ser += c / y
  }
  -tmp + @math.ln(2.5066282746310005 * ser / x)
}

///|
/// Exact two-sided McNemar binomial p-value:
/// `2 * sum_{k=0}^{min(b, c)} C(b + c, k) * 0.5^(b + c)`.
pub fn mcnemar_exact_p(base_only : Int32, cand_only : Int32) -> Double {
  let n = base_only + cand_only
  if n <= 0 {
    return 1.0
  }
  let k_min = if base_only < cand_only { base_only } else { cand_only }
  let n_d = n.to_double()
  let ln_n_fact = lgamma(n_d + 1.0)
  let ln_half_n = n_d * @math.ln(0.5)
  let mut tail = 0.0
  for k in 0..<=k_min {
    let kd = k.to_double()
    let ln_prob = ln_n_fact -
      lgamma(kd + 1.0) -
      lgamma(n_d - kd + 1.0) +
      ln_half_n
    tail += @math.exp(ln_prob)
  }
  let p = 2.0 * tail
  if p > 1.0 {
    1.0
  } else if p < 0.0 {
    0.0
  } else {
    p
  }
}

///|
/// Wilson score interval `(low, high)` for a single binomial proportion `k / n`.
fn wilson_interval(k : Int32, n : Int32, z : Double) -> (Double, Double) {
  let nd = n.to_double()
  let p = k.to_double() / nd
  let z2 = z * z
  let denom = 1.0 + z2 / nd
  let center = (p + z2 / (2.0 * nd)) / denom
  let half = z * (p * (1.0 - p) / nd + z2 / (4.0 * nd * nd)).sqrt() / denom
  (Double::max(0.0, center - half), Double::min(1.0, center + half))
}

///|
/// Inverse normal quantile approximation for common confidence levels (`alpha`),
/// using Acklam's rational approximation accurate to ~1e-9.
fn normal_quantile(p : Double) -> Double {
  if p <= 0.0 {
    return -38.0
  }
  if p >= 1.0 {
    return 38.0
  }
  let a1 = -3.969683028665376e+01
  let a2 = 2.209460984245205e+02
  let a3 = -2.759285104469687e+02
  let a4 = 1.383577518672690e+02
  let a5 = -3.066479806614716e+01
  let a6 = 2.506628277459239e+00
  let b1 = -5.447609879822406e+01
  let b2 = 1.615858368580409e+02
  let b3 = -1.556989798598866e+02
  let b4 = 6.680131188771972e+01
  let b5 = -1.328068155288572e+01
  let c1 = -7.784894002430293e-03
  let c2 = -3.223964580411365e-01
  let c3 = -2.400758277161838e+00
  let c4 = -2.549732539343734e+00
  let c5 = 4.374664141464968e+00
  let c6 = 2.938163982698783e+00
  let d1 = 7.784695709041462e-03
  let d2 = 3.224671290700398e-01
  let d3 = 2.445134137142996e+00
  let d4 = 3.754408661907416e+00
  let p_low = 0.02425
  let p_high = 1.0 - p_low
  if p < p_low {
    let q = (-2.0 * @math.ln(p)).sqrt()
    (((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6) /
    ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
  } else if p <= p_high {
    let q = p - 0.5
    let r = q * q
    (((((a1 * r + a2) * r + a3) * r + a4) * r + a5) * r + a6) *
    q /
    (((((b1 * r + b2) * r + b3) * r + b4) * r + b5) * r + 1.0)
  } else {
    let q = (-2.0 * @math.ln(1.0 - p)).sqrt()
    -(((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6) /
    ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
  }
}

///|
/// Compute a deterministic Wilson score confidence interval for a single
/// binomial proportion `k / n` (used for paired-binary `HardConstraint` checks).
pub fn wilson_proportion_ci(
  k : Int32,
  n : Int32,
  confidence~ : Double = 0.95,
) -> ConfidenceInterval raise StatError {
  if n <= 0 {
    raise StatError::InvalidParameter("binomial sample size n must be > 0")
  }
  if k < 0 || k > n {
    raise StatError::InvalidParameter("binomial successes k must lie in [0, n]")
  }
  if !confidence.is_finite() || confidence <= 0.0 || confidence >= 1.0 {
    raise StatError::InvalidParameter("confidence must lie strictly in (0, 1)")
  }
  let alpha = 1.0 - confidence
  let z = normal_quantile(1.0 - alpha / 2.0)
  let (low, high) = wilson_interval(k, n, z)
  let point = k.to_double() / n.to_double()
  { point, low, high, confidence, resamples: 0, seed: 0UL, }
}

///|
/// Evaluate paired 2x2 binary counts using **Exact McNemar Test** and
/// **Newcombe-Wilson Method 10 Paired Difference CI**, enforcing optional
/// dataset coverage (`min_coverage`, default `1.0`).
pub fn evaluate_paired_binary_counts(
  counts : PairedBinaryCounts,
  alpha~ : Double = 0.05,
  min_abs_gain~ : Double = 0.0,
  max_regression~ : Double = 0.02,
  union_items? : Int32,
  missing_in_candidate~ : Int32 = 0,
  missing_in_baseline~ : Int32 = 0,
  min_coverage~ : Double = 1.0,
) -> PairedBinaryResult raise StatError {
  if counts.both_pass < 0 ||
    counts.base_only_pass < 0 ||
    counts.cand_only_pass < 0 ||
    counts.both_fail < 0 {
    raise StatError::InvalidParameter("paired binary counts must be >= 0")
  }
  let n = counts.both_pass +
    counts.base_only_pass +
    counts.cand_only_pass +
    counts.both_fail
  if n <= 0 {
    raise StatError::EmptySamples
  }
  if !alpha.is_finite() || alpha <= 0.0 || alpha >= 1.0 {
    raise StatError::InvalidParameter("alpha must lie strictly in (0, 1)")
  }
  if !min_coverage.is_finite() || min_coverage <= 0.0 || min_coverage > 1.0 {
    raise StatError::InvalidParameter("min_coverage must lie in (0, 1]")
  }
  let u_items = match union_items {
    Some(u) if u >= n => u
    _ => n + missing_in_candidate + missing_in_baseline
  }
  let coverage = if u_items <= 0 {
    0.0
  } else {
    n.to_double() / u_items.to_double()
  }
  let nd = n.to_double()
  let base_pass = counts.both_pass + counts.base_only_pass
  let cand_pass = counts.both_pass + counts.cand_only_pass
  let p_base = base_pass.to_double() / nd
  let p_cand = cand_pass.to_double() / nd
  let diff = p_cand - p_base
  let exact_p = mcnemar_exact_p(counts.base_only_pass, counts.cand_only_pass)
  let disc = counts.base_only_pass + counts.cand_only_pass
  let chi2_p = if disc == 0 {
    1.0
  } else {
    let num = Double::max(
      0.0,
      (counts.cand_only_pass - counts.base_only_pass).to_double().abs() - 1.0,
    )
    let z = num / disc.to_double().sqrt()
    Double::min(1.0, 2.0 * normal_sf(z))
  }
  // Newcombe (1998) Method 10 paired Wilson score interval for (p_cand - p_base)
  let z = normal_quantile(1.0 - alpha / 2.0)
  let (l_base, u_base) = wilson_interval(base_pass, n, z)
  let (l_cand, u_cand) = wilson_interval(cand_pass, n, z)
  let phi_denom = (base_pass.to_double() *
  (n - base_pass).to_double() *
  cand_pass.to_double() *
  (n - cand_pass).to_double()).sqrt()
  let phi = if phi_denom <= 1.0e-12 {
    0.0
  } else {
    let cross = counts.both_pass.to_double() * counts.both_fail.to_double() -
      counts.base_only_pass.to_double() * counts.cand_only_pass.to_double()
    let corr = if cross > nd / 2.0 {
      cross - nd / 2.0
    } else if cross < -nd / 2.0 {
      cross + nd / 2.0
    } else {
      0.0
    }
    let raw = corr / phi_denom
    if raw > 1.0 {
      1.0
    } else if raw < -1.0 {
      -1.0
    } else {
      raw
    }
  }
  let dl_c = p_cand - l_cand
  let du_b = u_base - p_base
  let du_c = u_cand - p_cand
  let dl_b = p_base - l_base
  let delta_low = Double::max(
    0.0,
    dl_c * dl_c - 2.0 * phi * dl_c * du_b + du_b * du_b,
  ).sqrt()
  let delta_high = Double::max(
    0.0,
    du_c * du_c - 2.0 * phi * du_c * dl_b + dl_b * dl_b,
  ).sqrt()
  let ci_low = Double::max(-1.0, diff - delta_low)
  let ci_high = Double::min(1.0, diff + delta_high)
  let (verdict, reason) : (PairedBinaryVerdict, String) = if coverage <
    min_coverage - 1.0e-12 {
    (
      PairedBinaryVerdict::IncompleteDataset,
      "incomplete paired dataset: matched \{n}/\{u_items} items (coverage \{fmt_pct(coverage)} < required \{fmt_pct(min_coverage)}; missing_in_cand=\{missing_in_candidate}, missing_in_base=\{missing_in_baseline})",
    )
  } else if n < 5 {
    (
      PairedBinaryVerdict::InsufficientEvidence,
      "paired binary evaluation has only \{n} items (< 5 minimum)",
    )
  } else if diff < -max_regression {
    (
      PairedBinaryVerdict::Regress,
      "pass rate regressed by \{fmt_pct(-diff)} (\{fmt_pct(p_base)} -> \{fmt_pct(p_cand)}, exact McNemar p=\{fmt_fixed(exact_p, 4)})",
    )
  } else if diff > min_abs_gain && exact_p < alpha && ci_low > 0.0 {
    (
      PairedBinaryVerdict::Promote,
      "pass rate improved \{fmt_pct(p_base)} -> \{fmt_pct(p_cand)} (\{fmt_pct(diff)}, fixes=\{counts.cand_only_pass}, regressions=\{counts.base_only_pass}, exact McNemar p=\{fmt_fixed(exact_p, 4)}, CI [\{fmt_pct(ci_low)}, \{fmt_pct(ci_high)}])",
    )
  } else if exact_p < alpha && ci_low > 0.0 && diff <= min_abs_gain {
    (
      PairedBinaryVerdict::NoGain,
      "pass rate delta \{fmt_pct(diff)} (fixes=\{counts.cand_only_pass}, regressions=\{counts.base_only_pass}) below required min_abs_gain \{fmt_pct(min_abs_gain)} (exact McNemar p=\{fmt_fixed(exact_p, 4)}, CI [\{fmt_pct(ci_low)}, \{fmt_pct(ci_high)}])",
    )
  } else {
    (
      PairedBinaryVerdict::NoGain,
      "pass rate delta \{fmt_pct(diff)} (fixes=\{counts.cand_only_pass}, regressions=\{counts.base_only_pass}) not statistically significant (exact McNemar p=\{fmt_fixed(exact_p, 4)}, CI [\{fmt_pct(ci_low)}, \{fmt_pct(ci_high)}])",
    )
  }
  {
    verdict,
    counts,
    total: n,
    matched_items: n,
    union_items: u_items,
    missing_in_candidate,
    missing_in_baseline,
    coverage,
    baseline_pass_rate: p_base,
    candidate_pass_rate: p_cand,
    pass_rate_diff: diff,
    confidence: 1.0 - alpha,
    ci_low,
    ci_high,
    mcnemar_exact_p: exact_p,
    mcnemar_chi2_p: chi2_p,
    reason,
  }
}

///|
/// Evaluate aligned per-item pass/fail arrays `(baseline_pass[i], candidate_pass[i])`
/// using exact McNemar test and Newcombe-Wilson paired difference CI.
pub fn evaluate_paired_binary(
  baseline_pass : ArrayView[Bool],
  candidate_pass : ArrayView[Bool],
  alpha~ : Double = 0.05,
  min_abs_gain~ : Double = 0.0,
  max_regression~ : Double = 0.02,
  union_items? : Int32,
  missing_in_candidate~ : Int32 = 0,
  missing_in_baseline~ : Int32 = 0,
  min_coverage~ : Double = 1.0,
) -> PairedBinaryResult raise StatError {
  if baseline_pass.length() != candidate_pass.length() {
    raise StatError::InvalidParameter(
      "paired binary arrays must have identical length (\{baseline_pass.length()} != \{candidate_pass.length()})",
    )
  }
  let mut n11 = 0
  let mut n10 = 0
  let mut n01 = 0
  let mut n00 = 0
  for i in 0..<baseline_pass.length() {
    match (baseline_pass[i], candidate_pass[i]) {
      (true, true) => n11 += 1
      (true, false) => n10 += 1
      (false, true) => n01 += 1
      (false, false) => n00 += 1
    }
  }
  let counts : PairedBinaryCounts = {
    both_pass: n11,
    base_only_pass: n10,
    cand_only_pass: n01,
    both_fail: n00,
  }
  match union_items {
    Some(u) =>
      evaluate_paired_binary_counts(
        counts,
        alpha~,
        min_abs_gain~,
        max_regression~,
        union_items=u,
        missing_in_candidate~,
        missing_in_baseline~,
        min_coverage~,
      )
    None =>
      evaluate_paired_binary_counts(
        counts,
        alpha~,
        min_abs_gain~,
        max_regression~,
        missing_in_candidate~,
        missing_in_baseline~,
        min_coverage~,
      )
  }
}
