///|
/// Semantic role of an evaluation benchmark case inside a multi-case suite.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum CaseRole {
  Primary
  Boundary
  Guard
}

///|
/// Raw A-B-A measurements and guardrails for one benchmark case.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CaseMeasurement {
  case_id : String
  weight : Double
  role : CaseRole
  accuracy_passed : Bool
  max_regression_ratio : Double
  a1 : Array[Double]
  b : Array[Double]
  a2 : Array[Double]
}

///|
/// Per-case evaluation report inside a multi-case suite.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CaseEvaluation {
  case_id : String
  weight : Double
  role : CaseRole
  accuracy_passed : Bool
  regressed : Bool
  aba : AbaResult
}

///|
/// Aggregate suite-level verdict across multiple weighted cases.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum MultiCaseVerdict {
  Promote
  NoGain
  Regress(Array[String])
  DriftHalt(Array[String])
  AccuracyFailed(Array[String])
  InsufficientEvidence(Array[String])
}

///|
/// Complete weighted multi-case evaluation outcome including stratified
/// suite-level weighted Bootstrap CI and Holm-Bonferroni adjusted p-values.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MultiCaseResult {
  verdict : MultiCaseVerdict
  total_weight : Double
  weighted_baseline : Double
  weighted_candidate : Double
  weighted_abs_gain : Double
  weighted_rel_gain : Double
  weighted_noise_floor : Double
  effective_threshold : Double
  weighted_bootstrap : DiffConfidenceInterval
  primary_holm_p_values : Map[String, Double]
  cases : Array[CaseEvaluation]
  reason : String
}

///|
/// Apply the Holm-Bonferroni step-down multiple-testing correction to an array
/// of `(id, raw_p_value)` pairs, preserving strong FWER control.
pub fn holm_bonferroni(
  p_pairs : ArrayView[(String, Double)],
) -> Map[String, Double] {
  let m = p_pairs.length()
  let out : Map[String, Double] = Map([])
  if m == 0 {
    return out
  }
  let sorted : Array[(String, Double)] = p_pairs.to_owned()
  sorted.sort_by((a, b) => {
    let cmp = a.1.compare(b.1)
    if cmp != 0 {
      cmp
    } else {
      String::lexical_compare(a.0, b.0)
    }
  })
  let mut running_max = 0.0
  for rank, item in sorted {
    let mult = (m - rank).to_double()
    let adj = Double::min(1.0, Double::max(running_max, item.1 * mult))
    running_max = adj
    out[item.0] = adj
  }
  out
}

///|
/// Stratified multi-case weighted Bootstrap CI over the aggregate weighted
/// conservative gain (order-invariant across cases via case_id-sorted order
/// and per-case derived PRNGs).
fn stratified_weighted_bootstrap(
  cases : ArrayView[CaseMeasurement],
  total_weight : Double,
  config : AbaConfig,
) -> DiffConfidenceInterval raise StatError {
  let warmup = config.effective_warmup_drop()
  let resamples = config.bootstrap_resamples
  let confidence = 1.0 - config.alpha
  validate_bootstrap_params(resamples, confidence)
  // Sort cases by case_id so the bootstrap stream is 100% invariant to input order!
  let ordered : Array[CaseMeasurement] = cases.to_owned()
  ordered.sort_by((a, b) => String::lexical_compare(a.case_id, b.case_id))
  let prepared : Array[
    (Double, Array[Double], Array[Double], Array[Double], SplitMix64),
  ] = Array(capacity=ordered.length())
  let mut point_base = 0.0
  let mut point_cand = 0.0
  for c in ordered {
    let s1 = validated_sorted(drop_warmup(c.a1, warmup))
    let sb = validated_sorted(drop_warmup(c.b, warmup))
    let s2 = validated_sorted(drop_warmup(c.a2, warmup))
    let norm_w = c.weight / total_weight
    let m1 = quantile_sorted(s1, 0.5)
    let mb = quantile_sorted(sb, 0.5)
    let m2 = quantile_sorted(s2, 0.5)
    let cons_a = match config.direction {
      LowerIsBetter => Double::min(m1, m2)
      HigherIsBetter => Double::max(m1, m2)
    }
    point_base += norm_w * cons_a
    point_cand += norm_w * mb
    let rng = SplitMix64::new(derive_seed(config.seed, "suite:" + c.case_id))
    prepared.push((norm_w, s1, sb, s2, rng))
  }
  let point_abs = signed_gain(point_base, point_cand, config.direction)
  let point_rel = point_abs / Double::max(point_base.abs(), 1.0e-12)
  let boot_abs : Array[Double] = Array(capacity=resamples)
  let boot_rel : Array[Double] = Array(capacity=resamples)
  for _ in 0..<resamples {
    let mut wb = 0.0
    let mut wc = 0.0
    for item in prepared {
      let (norm_w, s1, sb, s2, rng) = item
      let n1 = s1.length()
      let nb = sb.length()
      let n2 = s2.length()
      let d1 : Array[Double] = Array::make(n1, 0.0)
      let db : Array[Double] = Array::make(nb, 0.0)
      let d2 : Array[Double] = Array::make(n2, 0.0)
      for j in 0..<n1 {
        d1[j] = s1[rng.next_index(n1)]
      }
      for j in 0..<nb {
        db[j] = sb[rng.next_index(nb)]
      }
      for j in 0..<n2 {
        d2[j] = s2[rng.next_index(n2)]
      }
      d1.sort()
      db.sort()
      d2.sort()
      let m1 = quantile_sorted(d1, 0.5)
      let mb = quantile_sorted(db, 0.5)
      let m2 = quantile_sorted(d2, 0.5)
      let cons_a = match config.direction {
        LowerIsBetter => Double::min(m1, m2)
        HigherIsBetter => Double::max(m1, m2)
      }
      wb += norm_w * cons_a
      wc += norm_w * mb
    }
    let ag = signed_gain(wb, wc, config.direction)
    let rg = ag / Double::max(wb.abs(), 1.0e-12)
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
  {
    direction: config.direction,
    abs_gain: {
      point: point_abs,
      low: abs_low,
      high: abs_high,
      confidence,
      resamples,
      seed: config.seed,
    },
    rel_gain: {
      point: point_rel,
      low: rel_low,
      high: rel_high,
      confidence,
      resamples,
      seed: config.seed,
    },
    excludes_zero: abs_low > 0.0 || abs_high < 0.0,
  }
}

///|
/// Evaluate a weighted multi-case benchmark suite using strict promotion rules:
/// 1. Every case must pass `accuracy_passed`.
/// 2. Every case must have `>= min_samples_per_window` post-warmup samples.
/// 3. Every case must stay within the A-B-A drift circuit breaker.
/// 4. No individual case may regress beyond its `max_regression_ratio`.
/// 5. Normalized weighted gain must strictly exceed `max(min_abs_gain, |W_A| * min_rel_gain, W_noise)`.
/// 6. When `config.require_significance` is enabled, BOTH the stratified
///    suite-level weighted Bootstrap CI lower bound must be `> 0` AND at least
///    one positive-gain Primary case must be significant after Holm-Bonferroni
///    correction across Primary cases.
pub fn evaluate_multi_case(
  cases : ArrayView[CaseMeasurement],
  config~ : AbaConfig = AbaConfig::default(),
) -> MultiCaseResult raise StatError {
  if cases.is_empty() {
    raise StatError::EmptySamples
  }
  let evals : Array[CaseEvaluation] = Array(capacity=cases.length())
  let accuracy_failed : Array[String] = []
  let insufficient : Array[String] = []
  let drifted : Array[String] = []
  let regressed : Array[String] = []
  let primary_p_pairs : Array[(String, Double)] = []
  let mut total_weight = 0.0
  let mut weighted_baseline = 0.0
  let mut weighted_candidate = 0.0
  let mut weighted_noise_floor = 0.0
  for c in cases {
    if !c.weight.is_finite() || c.weight <= 0.0 {
      raise StatError::InvalidParameter(
        "case \{c.case_id} weight must be positive and finite",
      )
    }
    let case_cfg : AbaConfig = {
      ..config,
      max_regression_ratio: c.max_regression_ratio,
      // Order-invariant per-case seed derived from case_id hash!
      seed: derive_seed(config.seed, c.case_id),
    }
    let aba = evaluate_aba(c.a1, c.b, c.a2, config=case_cfg)
    if !c.accuracy_passed {
      accuracy_failed.push(c.case_id)
    }
    if aba.verdict is InsufficientEvidence {
      insufficient.push(c.case_id)
    }
    if aba.drift_exceeded {
      drifted.push(c.case_id)
    }
    let is_regressed = !(aba.verdict is InsufficientEvidence) &&
      aba.rel_gain < -c.max_regression_ratio
    if is_regressed {
      regressed.push(c.case_id)
    }
    if c.role is Primary {
      primary_p_pairs.push((c.case_id, aba.mann_whitney.effective_p_value))
    }
    total_weight += c.weight
    weighted_baseline += c.weight * aba.conservative_baseline
    weighted_candidate += c.weight * aba.candidate_median
    weighted_noise_floor += c.weight * aba.noise_floor
    evals.push({
      case_id: c.case_id,
      weight: c.weight,
      role: c.role,
      accuracy_passed: c.accuracy_passed,
      regressed: is_regressed,
      aba,
    })
  }
  let norm = Double::max(total_weight, 1.0e-12)
  let weighted_baseline = weighted_baseline / norm
  let weighted_candidate = weighted_candidate / norm
  let weighted_noise_floor = weighted_noise_floor / norm
  let weighted_abs_gain = signed_gain(
    weighted_baseline,
    weighted_candidate,
    config.direction,
  )
  let weighted_rel_gain = weighted_abs_gain /
    Double::max(weighted_baseline.abs(), 1.0e-12)
  let rel_threshold = weighted_baseline.abs() * config.min_rel_gain
  let effective_threshold = Double::max(
    Double::max(config.min_abs_gain, rel_threshold),
    weighted_noise_floor,
  )
  let primary_holm_p_values = holm_bonferroni(primary_p_pairs)
  let weighted_bootstrap = stratified_weighted_bootstrap(cases, norm, config)
  let (verdict, reason) = if !accuracy_failed.is_empty() {
    (
      MultiCaseVerdict::AccuracyFailed(accuracy_failed),
      "accuracy check failed on cases: \{accuracy_failed.join(", ")}",
    )
  } else if !insufficient.is_empty() {
    (
      MultiCaseVerdict::InsufficientEvidence(insufficient),
      "insufficient samples (< \{config.effective_min_samples()}/window) on cases: \{insufficient.join(", ")}",
    )
  } else if !drifted.is_empty() {
    (
      MultiCaseVerdict::DriftHalt(drifted),
      "A-B-A drift circuit breaker tripped on cases: \{drifted.join(", ")}",
    )
  } else if !regressed.is_empty() {
    (
      MultiCaseVerdict::Regress(regressed),
      "per-case regression guard violated on cases: \{regressed.join(", ")}",
    )
  } else if weighted_abs_gain > effective_threshold {
    if config.require_significance {
      let suite_ci_ok = weighted_bootstrap.abs_gain.low > 0.0
      let mut any_primary_holm_sig = false
      for ev in evals {
        if ev.role is Primary && ev.aba.abs_gain > 0.0 {
          let p_adj = primary_holm_p_values.get(ev.case_id).unwrap_or(1.0)
          if p_adj < config.alpha {
            any_primary_holm_sig = true
          }
        }
      }
      if suite_ci_ok && any_primary_holm_sig {
        (
          MultiCaseVerdict::Promote,
          "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)} with suite Boot CI_low=\{fmt_fixed(weighted_bootstrap.abs_gain.low, 3)} & Holm-Bonferroni significance",
        )
      } else {
        (
          MultiCaseVerdict::NoGain,
          "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) failed strict significance (suite Boot CI_low=\{fmt_fixed(weighted_bootstrap.abs_gain.low, 3)}, holm_primary_ok=\{any_primary_holm_sig})",
        )
      }
    } else {
      (
        MultiCaseVerdict::Promote,
        "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)}",
      )
    }
  } else {
    (
      MultiCaseVerdict::NoGain,
      "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) did not exceed threshold \{fmt_fixed(effective_threshold, 3)}",
    )
  }
  {
    verdict,
    total_weight,
    weighted_baseline,
    weighted_candidate,
    weighted_abs_gain,
    weighted_rel_gain,
    weighted_noise_floor,
    effective_threshold,
    weighted_bootstrap,
    primary_holm_p_values,
    cases: evals,
    reason,
  }
}
