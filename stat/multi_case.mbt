///|
/// Explicit three-state correctness verification status so unverified runs
/// can never silently masquerade as verified passes.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum AccuracyStatus {
  Passed
  Failed
  Unverified
}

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
/// `accuracy_status` (when supplied) takes precedence over legacy boolean
/// `accuracy_passed`, enabling explicit `Unverified` rejection.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CaseMeasurement {
  case_id : String
  weight : Double
  role : CaseRole
  accuracy_passed : Bool
  accuracy_status : AccuracyStatus?
  max_regression_ratio : Double
  a1 : Array[Double]
  b : Array[Double]
  a2 : Array[Double]
}

///|
/// Resolve the effective three-state `AccuracyStatus` of a measurement.
pub fn CaseMeasurement::effective_accuracy(
  self : CaseMeasurement,
) -> AccuracyStatus {
  match self.accuracy_status {
    Some(st) => st
    None => if self.accuracy_passed { Passed } else { Failed }
  }
}

///|
/// Per-case evaluation report inside a multi-case suite.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CaseEvaluation {
  case_id : String
  weight : Double
  role : CaseRole
  accuracy_passed : Bool
  accuracy_status : AccuracyStatus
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
  UnverifiedAccuracy(Array[String])
  InsufficientEvidence(Array[String])
}

///|
/// Aggregation scoring mode across weighted multi-case suites.
/// - `Arithmetic`: classical weighted mean (sensitive to large-latency cases).
/// - `GeometricMean`: baseline-normalized weighted geometric mean (gives small
///   and large latency cases equal relative weight; requires strictly positive values).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ScoringMode {
  Arithmetic
  GeometricMean
}

///|
/// Compute the weighted aggregate latency/score over `(weight, value)` pairs.
pub fn aggregate_weighted(
  values : ArrayView[(Double, Double)],
  mode : ScoringMode,
) -> Double raise StatError {
  if values.is_empty() {
    raise StatError::EmptySamples
  }
  let mut total_w = 0.0
  match mode {
    Arithmetic => {
      let mut acc = 0.0
      for item in values {
        let (w, v) = item
        if !w.is_finite() || w < MIN_CASE_WEIGHT {
          raise StatError::InvalidParameter(
            "case weight must be finite and >= \{MIN_CASE_WEIGHT}",
          )
        }
        if !v.is_finite() {
          raise StatError::InvalidParameter(
            "metric values must be finite for weighted aggregation",
          )
        }
        total_w += w
        acc += w * v
      }
      if total_w < MIN_CASE_WEIGHT {
        raise StatError::InvalidParameter(
          "total_weight must be >= \{MIN_CASE_WEIGHT}",
        )
      }
      acc / total_w
    }
    GeometricMean => {
      let mut log_acc = 0.0
      for item in values {
        let (w, v) = item
        if !w.is_finite() || w < MIN_CASE_WEIGHT {
          raise StatError::InvalidParameter(
            "case weight must be finite and >= \{MIN_CASE_WEIGHT}",
          )
        }
        if !v.is_finite() || v <= 0.0 {
          raise StatError::InvalidParameter(
            "geometric mean scoring requires strictly positive values",
          )
        }
        total_w += w
        log_acc += w * @math.ln(v)
      }
      if total_w < MIN_CASE_WEIGHT {
        raise StatError::InvalidParameter(
          "total_weight must be >= \{MIN_CASE_WEIGHT}",
        )
      }
      @math.exp(log_acc / total_w)
    }
  }
}

///|
/// Aggregate per-case noise floors consistently with the selected scoring mode.
/// Each tuple is `(weight, case_noise, case_base_median)`.
fn aggregate_noise_floor(
  items : ArrayView[(Double, Double, Double)],
  baseline_agg : Double,
  mode : ScoringMode,
) -> Double {
  let mut total_w = 0.0
  for it in items {
    total_w += it.0
  }
  let denom = Double::max(total_w, MIN_CASE_WEIGHT)
  match mode {
    Arithmetic => {
      let mut acc = 0.0
      for it in items {
        acc += it.0 * it.1
      }
      acc / denom
    }
    GeometricMean => {
      let mut rel_acc = 0.0
      for it in items {
        let base_abs = Double::max(it.2.abs(), 1.0e-12)
        rel_acc += it.0 * (it.1 / base_abs)
      }
      baseline_agg * (rel_acc / denom)
    }
  }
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
  scoring_mode : ScoringMode?
}

///|
/// Resolve the effective scoring mode recorded on a `MultiCaseResult`.
pub fn MultiCaseResult::effective_scoring_mode(
  self : MultiCaseResult,
) -> ScoringMode {
  self.scoring_mode.unwrap_or(Arithmetic)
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
  scoring_mode : ScoringMode,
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
  let mut point_base_acc = 0.0
  let mut point_cand_acc = 0.0
  for c in ordered {
    let s1 = validated_sorted(drop_warmup(c.a1, warmup))
    let sb = validated_sorted(drop_warmup(c.b, warmup))
    let s2 = validated_sorted(drop_warmup(c.a2, warmup))
    if scoring_mode is GeometricMean {
      if s1[0] <= 0.0 || sb[0] <= 0.0 || s2[0] <= 0.0 {
        raise StatError::InvalidParameter(
          "geometric mean scoring requires strictly positive values",
        )
      }
    }
    let norm_w = c.weight / total_weight
    let m1 = quantile_sorted(s1, 0.5)
    let mb = quantile_sorted(sb, 0.5)
    let m2 = quantile_sorted(s2, 0.5)
    let cons_a = match config.direction {
      LowerIsBetter => Double::min(m1, m2)
      HigherIsBetter => Double::max(m1, m2)
    }
    match scoring_mode {
      Arithmetic => {
        point_base_acc += norm_w * cons_a
        point_cand_acc += norm_w * mb
      }
      GeometricMean => {
        point_base_acc += norm_w * @math.ln(cons_a)
        point_cand_acc += norm_w * @math.ln(mb)
      }
    }
    let rng = SplitMix64::new(derive_seed(config.seed, "suite:" + c.case_id))
    prepared.push((norm_w, s1, sb, s2, rng))
  }
  let point_base = match scoring_mode {
    Arithmetic => point_base_acc
    GeometricMean => @math.exp(point_base_acc)
  }
  let point_cand = match scoring_mode {
    Arithmetic => point_cand_acc
    GeometricMean => @math.exp(point_cand_acc)
  }
  let point_abs = signed_gain(point_base, point_cand, config.direction)
  let point_rel = point_abs / Double::max(point_base.abs(), 1.0e-12)
  let boot_abs : Array[Double] = Array(capacity=resamples)
  let boot_rel : Array[Double] = Array(capacity=resamples)
  for _ in 0..<resamples {
    let mut wb_acc = 0.0
    let mut wc_acc = 0.0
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
      match scoring_mode {
        Arithmetic => {
          wb_acc += norm_w * cons_a
          wc_acc += norm_w * mb
        }
        GeometricMean => {
          wb_acc += norm_w * @math.ln(cons_a)
          wc_acc += norm_w * @math.ln(mb)
        }
      }
    }
    let wb = match scoring_mode {
      Arithmetic => wb_acc
      GeometricMean => @math.exp(wb_acc)
    }
    let wc = match scoring_mode {
      Arithmetic => wc_acc
      GeometricMean => @math.exp(wc_acc)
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
/// Stratified multi-case pooled-control (`A1 ++ A2` vs `B`) Bootstrap CI used
/// by the Holdout non-inferiority acceptance gate. Unlike the dev-side
/// conservative `min(A1, A2)` / `max(A1, A2)` estimator, pooling post-drift-check
/// control windows keeps the interval centered around zero under no change so
/// zero-regression suites converge cleanly to `Pass` as sample count grows.
pub fn bootstrap_pooled_multi_case_ci(
  cases : ArrayView[CaseMeasurement],
  direction~ : MetricDirection = LowerIsBetter,
  scoring_mode~ : ScoringMode = GeometricMean,
  warmup_drop~ : Int32 = 0,
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> DiffConfidenceInterval raise StatError {
  if cases.is_empty() {
    raise StatError::EmptySamples
  }
  validate_bootstrap_params(resamples, confidence)
  let ordered : Array[CaseMeasurement] = cases.to_owned()
  ordered.sort_by((a, b) => String::lexical_compare(a.case_id, b.case_id))
  let mut total_weight = 0.0
  for c in ordered {
    if !c.weight.is_finite() || c.weight < MIN_CASE_WEIGHT {
      raise StatError::InvalidParameter(
        "case \{c.case_id} weight must be finite and >= \{MIN_CASE_WEIGHT}",
      )
    }
    total_weight += c.weight
  }
  if total_weight < MIN_CASE_WEIGHT {
    raise StatError::InvalidParameter(
      "total_weight must be >= \{MIN_CASE_WEIGHT}",
    )
  }
  let prepared : Array[(Double, Array[Double], Array[Double], SplitMix64)] = Array(
    capacity=ordered.length(),
  )
  let mut point_base_acc = 0.0
  let mut point_cand_acc = 0.0
  for c in ordered {
    let s1 = drop_warmup(c.a1, warmup_drop)
    let sb_raw = drop_warmup(c.b, warmup_drop)
    let s2 = drop_warmup(c.a2, warmup_drop)
    let pooled : Array[Double] = Array(capacity=s1.length() + s2.length())
    for v in s1 {
      pooled.push(v)
    }
    for v in s2 {
      pooled.push(v)
    }
    let s_pool = validated_sorted(pooled)
    let sb = validated_sorted(sb_raw)
    if scoring_mode is GeometricMean {
      if s_pool[0] <= 0.0 || sb[0] <= 0.0 {
        raise StatError::InvalidParameter(
          "geometric mean scoring requires strictly positive values",
        )
      }
    }
    let norm_w = c.weight / total_weight
    let mp = quantile_sorted(s_pool, 0.5)
    let mb = quantile_sorted(sb, 0.5)
    match scoring_mode {
      Arithmetic => {
        point_base_acc += norm_w * mp
        point_cand_acc += norm_w * mb
      }
      GeometricMean => {
        point_base_acc += norm_w * @math.ln(mp)
        point_cand_acc += norm_w * @math.ln(mb)
      }
    }
    let rng = SplitMix64::new(derive_seed(seed, "holdout-suite:" + c.case_id))
    prepared.push((norm_w, s_pool, sb, rng))
  }
  let point_base = match scoring_mode {
    Arithmetic => point_base_acc
    GeometricMean => @math.exp(point_base_acc)
  }
  let point_cand = match scoring_mode {
    Arithmetic => point_cand_acc
    GeometricMean => @math.exp(point_cand_acc)
  }
  let point_abs = signed_gain(point_base, point_cand, direction)
  let point_rel = point_abs / Double::max(point_base.abs(), 1.0e-12)
  let boot_abs : Array[Double] = Array(capacity=resamples)
  let boot_rel : Array[Double] = Array(capacity=resamples)
  for _ in 0..<resamples {
    let mut wb_acc = 0.0
    let mut wc_acc = 0.0
    for item in prepared {
      let (norm_w, s_pool, sb, rng) = item
      let np = s_pool.length()
      let nb = sb.length()
      let dp : Array[Double] = Array::make(np, 0.0)
      let db : Array[Double] = Array::make(nb, 0.0)
      for j in 0..<np {
        dp[j] = s_pool[rng.next_index(np)]
      }
      for j in 0..<nb {
        db[j] = sb[rng.next_index(nb)]
      }
      dp.sort()
      db.sort()
      let mp = quantile_sorted(dp, 0.5)
      let mb = quantile_sorted(db, 0.5)
      match scoring_mode {
        Arithmetic => {
          wb_acc += norm_w * mp
          wc_acc += norm_w * mb
        }
        GeometricMean => {
          wb_acc += norm_w * @math.ln(mp)
          wc_acc += norm_w * @math.ln(mb)
        }
      }
    }
    let wb = match scoring_mode {
      Arithmetic => wb_acc
      GeometricMean => @math.exp(wb_acc)
    }
    let wc = match scoring_mode {
      Arithmetic => wc_acc
      GeometricMean => @math.exp(wc_acc)
    }
    let ag = signed_gain(wb, wc, direction)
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
    direction,
    abs_gain: {
      point: point_abs,
      low: abs_low,
      high: abs_high,
      confidence,
      resamples,
      seed,
    },
    rel_gain: {
      point: point_rel,
      low: rel_low,
      high: rel_high,
      confidence,
      resamples,
      seed,
    },
    excludes_zero: abs_low > 0.0 || abs_high < 0.0,
  }
}

///|
/// Minimum positive case weight accepted to avoid degenerate normalization.
pub const MIN_CASE_WEIGHT : Double = 1.0e-6

///|
/// Evaluate a weighted multi-case benchmark suite using strict promotion rules:
/// 1. Every case must pass `AccuracyStatus::Passed` (unless `allow_unverified=true`
///    for `Unverified`; `Failed` always blocks).
/// 2. Every case must have `>= min_samples_per_window` post-warmup samples.
/// 3. Every case must stay within the A-B-A drift circuit breaker.
/// 4. No individual case may regress beyond its `max_regression_ratio`.
/// 5. Normalized weighted gain must strictly exceed `max(min_abs_gain, |W_A| * min_rel_gain, W_noise)`.
/// 6. If Primary cases exist, at least one Primary case must individually pass
///    `AbaVerdict::Promote` (preventing multiple individually `NoGain` Primaries
///    from combining into a false promotion).
/// 7. When `config.require_significance` is enabled, BOTH the stratified
///    suite-level weighted Bootstrap CI lower bound must be `> 0` AND at least
///    one individually promoted Primary case must pass Holm-Bonferroni correction.
pub fn evaluate_multi_case(
  cases : ArrayView[CaseMeasurement],
  config~ : AbaConfig = AbaConfig::default(),
  allow_unverified~ : Bool = false,
  scoring_mode~ : ScoringMode = Arithmetic,
) -> MultiCaseResult raise StatError {
  if cases.is_empty() {
    raise StatError::EmptySamples
  }
  let evals : Array[CaseEvaluation] = Array(capacity=cases.length())
  let accuracy_failed : Array[String] = []
  let accuracy_unverified : Array[String] = []
  let insufficient : Array[String] = []
  let drifted : Array[String] = []
  let regressed : Array[String] = []
  let primary_p_pairs : Array[(String, Double)] = []
  let base_pairs : Array[(Double, Double)] = Array(capacity=cases.length())
  let cand_pairs : Array[(Double, Double)] = Array(capacity=cases.length())
  let noise_triples : Array[(Double, Double, Double)] = Array(
    capacity=cases.length(),
  )
  let mut has_primary = false
  let mut total_weight = 0.0
  for c in cases {
    if !c.weight.is_finite() || c.weight < MIN_CASE_WEIGHT {
      raise StatError::InvalidParameter(
        "case \{c.case_id} weight must be finite and >= \{MIN_CASE_WEIGHT}",
      )
    }
    let case_cfg : AbaConfig = {
      ..config,
      max_regression_ratio: c.max_regression_ratio,
      // Order-invariant per-case seed derived from case_id hash!
      seed: derive_seed(config.seed, c.case_id),
    }
    let aba = evaluate_aba(c.a1, c.b, c.a2, config=case_cfg)
    let acc_status = c.effective_accuracy()
    match acc_status {
      Failed => accuracy_failed.push(c.case_id)
      Unverified => if !allow_unverified { accuracy_unverified.push(c.case_id) }
      Passed => ()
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
      has_primary = true
      primary_p_pairs.push((c.case_id, aba.mann_whitney.effective_p_value))
    }
    total_weight += c.weight
    base_pairs.push((c.weight, aba.conservative_baseline))
    cand_pairs.push((c.weight, aba.candidate_median))
    noise_triples.push((c.weight, aba.noise_floor, aba.conservative_baseline))
    evals.push({
      case_id: c.case_id,
      weight: c.weight,
      role: c.role,
      accuracy_passed: acc_status is Passed,
      accuracy_status: acc_status,
      regressed: is_regressed,
      aba,
    })
  }
  if total_weight < MIN_CASE_WEIGHT {
    raise StatError::InvalidParameter(
      "total_weight must be >= \{MIN_CASE_WEIGHT}",
    )
  }
  let norm = total_weight
  let weighted_baseline = aggregate_weighted(base_pairs, scoring_mode)
  let weighted_candidate = aggregate_weighted(cand_pairs, scoring_mode)
  let weighted_noise_floor = aggregate_noise_floor(
    noise_triples, weighted_baseline, scoring_mode,
  )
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
  let weighted_bootstrap = stratified_weighted_bootstrap(
    cases, norm, config, scoring_mode,
  )
  let (verdict, reason) = if !accuracy_failed.is_empty() {
    (
      MultiCaseVerdict::AccuracyFailed(accuracy_failed),
      "accuracy check failed on cases: \{accuracy_failed.join(", ")}",
    )
  } else if !accuracy_unverified.is_empty() {
    (
      MultiCaseVerdict::UnverifiedAccuracy(accuracy_unverified),
      "accuracy is Unverified on cases: \{accuracy_unverified.join(", ")} (pass verification or explicit allow_unverified)",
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
    let mut any_primary_promoted = !has_primary
    let mut any_primary_holm_promoted = !has_primary
    for ev in evals {
      if ev.role is Primary && ev.aba.verdict is Promote {
        any_primary_promoted = true
        let p_adj = primary_holm_p_values.get(ev.case_id).unwrap_or(1.0)
        if p_adj < config.alpha {
          any_primary_holm_promoted = true
        }
      }
    }
    if !any_primary_promoted {
      (
        MultiCaseVerdict::NoGain,
        "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) rejected: no Primary case individually cleared promotion criteria",
      )
    } else if config.require_significance {
      let suite_ci_ok = weighted_bootstrap.abs_gain.low > 0.0
      if suite_ci_ok && any_primary_holm_promoted {
        (
          MultiCaseVerdict::Promote,
          "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)} with suite Boot CI_low=\{fmt_fixed(weighted_bootstrap.abs_gain.low, 3)} & Holm-Bonferroni significance",
        )
      } else {
        (
          MultiCaseVerdict::NoGain,
          "weighted gain \{fmt_fixed(weighted_abs_gain, 3)} (\{fmt_pct(weighted_rel_gain)}) failed strict significance (suite Boot CI_low=\{fmt_fixed(weighted_bootstrap.abs_gain.low, 3)}, holm_primary_promoted=\{any_primary_holm_promoted})",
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
    scoring_mode: match scoring_mode {
      Arithmetic => None
      GeometricMean => Some(GeometricMean)
    },
  }
}
