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
}

///|
/// Complete weighted multi-case evaluation outcome.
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
  cases : Array[CaseEvaluation]
  reason : String
}

///|
/// Evaluate a weighted multi-case benchmark suite using strict promotion rules:
/// 1. Every case must pass `accuracy_passed`.
/// 2. Every case must stay within the A-B-A drift circuit breaker.
/// 3. No individual case may regress beyond its `max_regression_ratio`.
/// 4. Weighted gain must strictly exceed `max(min_abs_gain, |W_A| * min_rel_gain, W_noise)`.
pub fn evaluate_multi_case(
  cases : ArrayView[CaseMeasurement],
  config~ : AbaConfig = AbaConfig::default(),
) -> MultiCaseResult raise StatError {
  if cases.is_empty() {
    raise StatError::EmptySamples
  }
  let evals : Array[CaseEvaluation] = Array(capacity=cases.length())
  let accuracy_failed : Array[String] = []
  let drifted : Array[String] = []
  let regressed : Array[String] = []
  let mut total_weight = 0.0
  let mut weighted_baseline = 0.0
  let mut weighted_candidate = 0.0
  let mut weighted_noise_floor = 0.0
  for idx, c in cases {
    if !c.weight.is_finite() || c.weight <= 0.0 {
      raise StatError::InvalidParameter(
        "case \{c.case_id} weight must be positive and finite",
      )
    }
    let case_cfg : AbaConfig = {
      ..config,
      max_regression_ratio: c.max_regression_ratio,
      seed: config.seed + idx.to_uint64() * 7919UL,
    }
    let aba = evaluate_aba(c.a1, c.b, c.a2, config=case_cfg)
    if !c.accuracy_passed {
      accuracy_failed.push(c.case_id)
    }
    if aba.drift_exceeded {
      drifted.push(c.case_id)
    }
    let is_regressed = aba.rel_gain < -c.max_regression_ratio
    if is_regressed {
      regressed.push(c.case_id)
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
  let (verdict, reason) = if !accuracy_failed.is_empty() {
    (
      MultiCaseVerdict::AccuracyFailed(accuracy_failed),
      "accuracy check failed on cases: \{accuracy_failed.join(", ")}",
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
    let sig_ok = if config.require_significance {
      let mut any_primary_sig = false
      for ev in evals {
        if ev.role is Primary &&
          ev.aba.mann_whitney.p_value < config.alpha &&
          ev.aba.bootstrap_diff.abs_gain.low > 0.0 {
          any_primary_sig = true
        }
      }
      any_primary_sig
    } else {
      true
    }
    if sig_ok {
      (
        MultiCaseVerdict::Promote,
        "weighted gain \{weighted_abs_gain} (\{weighted_rel_gain * 100.0}%) cleared threshold \{effective_threshold}",
      )
    } else {
      (
        MultiCaseVerdict::NoGain,
        "weighted gain cleared threshold but no primary case reached statistical significance",
      )
    }
  } else {
    (
      MultiCaseVerdict::NoGain,
      "weighted gain \{weighted_abs_gain} did not exceed effective threshold \{effective_threshold}",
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
    cases: evals,
    reason,
  }
}
