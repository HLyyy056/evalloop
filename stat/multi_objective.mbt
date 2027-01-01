///|
/// Role of a heterogeneous metric inside a multi-objective experiment.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum MetricRole {
  Objective
  HardConstraint(limit~ : Double)
  GuardConstraint(max_regression_ratio~ : Double)
}

///|
/// Statistic enforced by a `HardConstraint(limit~)` metric.
/// Defaults to `Median` when omitted on `MetricSpec` for backwards
/// compatibility with `v0.6.0`–`v0.6.2` configs and WAL archives.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ConstraintStat {
  Median
  Mean
  P95
  P99
  Max
  Min
  Sum
}

///|
/// Human-readable label for a `ConstraintStat`.
pub fn ConstraintStat::label(self : ConstraintStat) -> String {
  match self {
    Median => "Median"
    Mean => "Mean"
    P95 => "P95"
    P99 => "P99"
    Max => "Max"
    Min => "Min"
    Sum => "Sum"
  }
}

///|
/// Specification of one heterogeneous metric (e.g. `accuracy ↑`,
/// `p95_latency_ms ↓ <= 120`, `cost_usd ↓ <= 0.025`).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MetricSpec {
  metric_id : String
  unit : String
  direction : MetricDirection
  role : MetricRole
  min_abs_gain : Double
  min_rel_gain : Double
  constraint_stat : ConstraintStat?
}

///|
/// Return the effective statistic enforced for a `HardConstraint` metric
/// (defaults to `Median` when omitted).
pub fn MetricSpec::effective_constraint_stat(
  self : MetricSpec,
) -> ConstraintStat {
  self.constraint_stat.unwrap_or(Median)
}

///|
/// Raw A-B-A sample windows collected for one heterogeneous metric.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MetricMeasurement {
  metric_id : String
  a1 : Array[Double]
  b : Array[Double]
  a2 : Array[Double]
}

///|
/// Satisfaction status for `HardConstraint` and `GuardConstraint` metrics.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ConstraintStatus {
  Satisfied
  Violated
  Uncertain
  NotApplicable
}

///|
/// Statistical dominance status for `Objective` metrics.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ObjectiveStatus {
  Improved
  NonInferior
  Regressed
  Uncertain
  NotApplicable
}

///|
/// Per-metric evaluation inside a constrained multi-objective assessment.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MetricEvaluation {
  metric_id : String
  unit : String
  direction : MetricDirection
  role : MetricRole
  baseline_median : Double
  candidate_median : Double
  abs_gain : Double
  rel_gain : Double
  constraint_status : ConstraintStatus
  objective_status : ObjectiveStatus
  holm_p_value : Double?
  candidate_ci : ConfidenceInterval?
  pooled_diff_ci : DiffConfidenceInterval?
  constraint_stat : ConstraintStat?
  constraint_observed : Double?
  aba : AbaResult
}

///|
/// Authoritative verdict over heterogeneous objectives and constraints.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum MultiObjectiveVerdict {
  PromoteDominant
  ParetoTradeOff(improved~ : Array[String], regressed~ : Array[String])
  NoGain
  Regress(Array[String])
  ConstraintViolated(Array[String])
  ConstraintUncertain(Array[String])
  DriftHalt(Array[String])
  AccuracyFailed
  UnverifiedAccuracy
  InsufficientEvidence(Array[String])
}

///|
/// Complete result of a constrained multi-objective A-B-A evaluation.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MultiObjectiveResult {
  verdict : MultiObjectiveVerdict
  accuracy_status : AccuracyStatus
  anchor_metric_id : String
  anchor_baseline : Double
  anchor_candidate : Double
  anchor_rel_gain : Double
  objective_holm_p_values : Map[String, Double]
  metrics : Array[MetricEvaluation]
  reason : String
}

///|
/// Snapshot archived on the session's non-dominated Pareto frontier.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ParetoEntry {
  snapshot_id : String
  hypothesis_id : String
  track : String
  objective_values : Map[String, Double]
  constraint_values : Map[String, Double]
  added_seq : Int64
}

///|
/// Outcome of attempting to insert a candidate snapshot onto a Pareto frontier.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ParetoUpdateKind {
  DominatedAndPruned(Array[String])
  AddedNonDominated
  DominatedByFrontier(Array[String])
}

///|
const PARETO_EPS : Double = 1.0e-12

///|
fn mo_autocorr_inflation(aba : AbaResult) -> Double {
  if aba.autocorr_warning {
    let rho = Double::min(aba.max_autocorr_lag1, 0.8)
    Double::min(((1.0 + rho) / (1.0 - rho)).sqrt(), 3.0)
  } else {
    1.0
  }
}

///|
fn mo_validate_specs(
  specs : ArrayView[MetricSpec],
  non_inf_margin : Double,
) -> String raise StatError {
  if specs.is_empty() {
    raise StatError::InvalidConfig("at least one MetricSpec is required")
  }
  if !non_inf_margin.is_finite() || non_inf_margin < 0.0 {
    raise StatError::InvalidParameter(
      "objective_non_inferiority_margin must be finite and >= 0",
    )
  }
  let seen : Map[String, Bool] = Map([])
  let mut anchor_id : String? = None
  for s in specs {
    if s.metric_id.trim().is_empty() {
      raise StatError::InvalidConfig("MetricSpec.metric_id must be non-empty")
    }
    if seen.contains(s.metric_id) {
      raise StatError::InvalidConfig("duplicate metric_id '\{s.metric_id}'")
    }
    seen[s.metric_id] = true
    if !s.min_abs_gain.is_finite() || s.min_abs_gain < 0.0 {
      raise StatError::InvalidConfig(
        "metric '\{s.metric_id}' min_abs_gain must be finite and >= 0",
      )
    }
    if !s.min_rel_gain.is_finite() || s.min_rel_gain < 0.0 {
      raise StatError::InvalidConfig(
        "metric '\{s.metric_id}' min_rel_gain must be finite and >= 0",
      )
    }
    match s.role {
      Objective => {
        if s.constraint_stat is Some(_) {
          raise StatError::InvalidConfig(
            "metric '\{s.metric_id}' constraint_stat is only valid on HardConstraint metrics",
          )
        }
        if anchor_id is None {
          anchor_id = Some(s.metric_id)
        }
      }
      HardConstraint(limit~) =>
        if !limit.is_finite() {
          raise StatError::InvalidConfig(
            "metric '\{s.metric_id}' HardConstraint limit must be finite",
          )
        }
      GuardConstraint(max_regression_ratio~) => {
        if s.constraint_stat is Some(_) {
          raise StatError::InvalidConfig(
            "metric '\{s.metric_id}' constraint_stat is only valid on HardConstraint metrics",
          )
        }
        if !max_regression_ratio.is_finite() || max_regression_ratio < 0.0 {
          raise StatError::InvalidConfig(
            "metric '\{s.metric_id}' GuardConstraint max_regression_ratio must be finite and >= 0",
          )
        }
      }
    }
  }
  match anchor_id {
    Some(id) => id
    None =>
      raise StatError::InvalidConfig(
        "at least one Objective MetricSpec is required",
      )
  }
}

///|
/// Evaluate one `HardConstraint(limit~)` statistic on post-warmup candidate
/// observations with deterministic autocorrelation-inflated uncertainty bounds.
///
/// - `Median`, `Mean`: 3-zone percentile Bootstrap CI (`Violated`/`Satisfied`/`Uncertain`).
/// - `P95` (requires `n >= 20` to certify `Satisfied`), `P99` (requires `n >= 100`
///   to certify `Satisfied`): fail-closed tail quantile Bootstrap CI.
/// - `Max`, `Min`, `Sum`: exact deterministic observed-batch bound (`resamples = 0`).
pub fn evaluate_hard_constraint(
  samples : ArrayView[Double],
  direction : MetricDirection,
  limit : Double,
  stat~ : ConstraintStat = Median,
  autocorr_inflation~ : Double = 1.0,
  resamples~ : Int32 = 2000,
  confidence~ : Double = 0.95,
  seed~ : UInt64 = 202612UL,
) -> (ConstraintStatus, ConfidenceInterval) raise StatError {
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  if !limit.is_finite() {
    raise StatError::InvalidParameter("limit must be finite")
  }
  let infl = if autocorr_inflation.is_finite() && autocorr_inflation >= 1.0 {
    autocorr_inflation
  } else {
    1.0
  }
  let check_ci = (raw_ci : ConfidenceInterval, min_tail_n : Int32) => {
    let low_inf = raw_ci.point -
      Double::max(0.0, raw_ci.point - raw_ci.low) * infl
    let high_inf = raw_ci.point +
      Double::max(0.0, raw_ci.high - raw_ci.point) * infl
    let ci : ConfidenceInterval = { ..raw_ci, low: low_inf, high: high_inf, }
    let status : ConstraintStatus = match direction {
      LowerIsBetter =>
        if low_inf > limit {
          Violated
        } else if high_inf <= limit {
          if samples.length() < min_tail_n {
            Uncertain
          } else {
            Satisfied
          }
        } else {
          Uncertain
        }
      HigherIsBetter =>
        if high_inf < limit {
          Violated
        } else if low_inf >= limit {
          if samples.length() < min_tail_n {
            Uncertain
          } else {
            Satisfied
          }
        } else {
          Uncertain
        }
    }
    (status, ci)
  }
  match stat {
    Median => {
      let raw_ci = bootstrap_median_ci(samples, resamples~, confidence~, seed~)
      check_ci(raw_ci, 1)
    }
    Mean => {
      let raw_ci = bootstrap_mean_ci(samples, resamples~, confidence~, seed~)
      check_ci(raw_ci, 1)
    }
    P95 => {
      let raw_ci = bootstrap_quantile_ci(
        samples,
        0.95,
        resamples~,
        confidence~,
        seed~,
      )
      check_ci(raw_ci, 20)
    }
    P99 => {
      let raw_ci = bootstrap_quantile_ci(
        samples,
        0.99,
        resamples~,
        confidence~,
        seed~,
      )
      check_ci(raw_ci, 100)
    }
    Max | Min | Sum => {
      for i, x in samples {
        if !x.is_finite() {
          raise StatError::NonFiniteValue(index=i)
        }
      }
      let v = match stat {
        Max => {
          let mut m = samples[0]
          for x in samples {
            if x > m {
              m = x
            }
          }
          m
        }
        Min => {
          let mut m = samples[0]
          for x in samples {
            if x < m {
              m = x
            }
          }
          m
        }
        _ => {
          let mut s = 0.0
          for x in samples {
            s += x
          }
          s
        }
      }
      let ci : ConfidenceInterval = {
        point: v,
        low: v,
        high: v,
        confidence,
        resamples: 0,
        seed,
      }
      let status : ConstraintStatus = match direction {
        LowerIsBetter => if v > limit { Violated } else { Satisfied }
        HigherIsBetter => if v < limit { Violated } else { Satisfied }
      }
      (status, ci)
    }
  }
}

///|
/// Evaluate heterogeneous objectives and statistical constraints together using
/// Holm-Bonferroni FWER control on objectives and autocorrelation-inflated
/// Bootstrap CIs for hard/guard constraints and objective non-inferiority.
pub fn evaluate_multi_objective(
  specs : ArrayView[MetricSpec],
  measurements : ArrayView[MetricMeasurement],
  base_config~ : AbaConfig = AbaConfig::default(),
  accuracy_status~ : AccuracyStatus = Unverified,
  allow_unverified~ : Bool = false,
  objective_non_inferiority_margin~ : Double = 0.01,
) -> MultiObjectiveResult raise StatError {
  let anchor_metric_id = mo_validate_specs(
    specs, objective_non_inferiority_margin,
  )
  let meas_map : Map[String, MetricMeasurement] = Map([])
  for m in measurements {
    if meas_map.contains(m.metric_id) {
      raise StatError::InvalidConfig(
        "duplicate measurement for metric_id '\{m.metric_id}'",
      )
    }
    meas_map[m.metric_id] = m
  }
  let spec_ids : Map[String, Bool] = Map([])
  for s in specs {
    spec_ids[s.metric_id] = true
    if !meas_map.contains(s.metric_id) {
      raise StatError::InvalidConfig(
        "missing measurement for metric_id '\{s.metric_id}'",
      )
    }
  }
  for m in measurements {
    if !spec_ids.contains(m.metric_id) {
      raise StatError::InvalidConfig(
        "unknown measurement metric_id '\{m.metric_id}'",
      )
    }
  }
  // Sort lexicographically for 100% input-order invariance.
  let ordered_specs : Array[MetricSpec] = specs.to_owned()
  ordered_specs.sort_by((a, b) => {
    String::lexical_compare(a.metric_id, b.metric_id)
  })
  let warmup = base_config.effective_warmup_drop()
  let confidence = 1.0 - base_config.alpha
  let abas : Map[String, AbaResult] = Map([])
  let obj_p_pairs : Array[(String, Double)] = []
  let insufficient : Array[String] = []
  let drifted : Array[String] = []
  for s in ordered_specs {
    let m = meas_map[s.metric_id]
    let m_cfg : AbaConfig = {
      ..base_config,
      direction: s.direction,
      min_abs_gain: s.min_abs_gain,
      min_rel_gain: s.min_rel_gain,
      seed: derive_seed(base_config.seed, "mo:" + s.metric_id),
    }
    let aba = evaluate_aba(m.a1, m.b, m.a2, config=m_cfg)
    abas[s.metric_id] = aba
    if aba.verdict is InsufficientEvidence {
      insufficient.push(s.metric_id)
    }
    if aba.drift_exceeded {
      drifted.push(s.metric_id)
    }
    if s.role is Objective {
      obj_p_pairs.push((s.metric_id, aba.mann_whitney.effective_p_value))
    }
  }
  let objective_holm_p_values = holm_bonferroni(obj_p_pairs)
  let evals : Array[MetricEvaluation] = Array(capacity=ordered_specs.length())
  let violated_constraints : Array[String] = []
  let uncertain_constraints : Array[String] = []
  let violated_details : Array[String] = []
  let uncertain_details : Array[String] = []
  let improved_objs : Array[String] = []
  let regressed_objs : Array[String] = []
  let uncertain_objs : Array[String] = []
  let mut anchor_baseline = 0.0
  let mut anchor_candidate = 0.0
  let mut anchor_rel_gain = 0.0
  for s in ordered_specs {
    let m = meas_map[s.metric_id]
    let aba = abas[s.metric_id]
    let infl = mo_autocorr_inflation(aba)
    let mut c_status : ConstraintStatus = NotApplicable
    let mut o_status : ObjectiveStatus = NotApplicable
    let mut cand_ci_opt : ConfidenceInterval? = None
    let mut pooled_ci_opt : DiffConfidenceInterval? = None
    let mut holm_p_opt : Double? = None
    let mut c_stat_opt : ConstraintStat? = None
    let mut c_obs_opt : Double? = None
    if !(aba.verdict is InsufficientEvidence) {
      let t1 = drop_warmup(m.a1, warmup)
      let tb = drop_warmup(m.b, warmup)
      let t2 = drop_warmup(m.a2, warmup)
      match s.role {
        HardConstraint(limit~) => {
          let eff_stat = s.effective_constraint_stat()
          let (st, ci) = evaluate_hard_constraint(
            tb,
            s.direction,
            limit,
            stat=eff_stat,
            autocorr_inflation=infl,
            resamples=base_config.bootstrap_resamples,
            confidence~,
            seed=derive_seed(base_config.seed, "mo-hard:" + s.metric_id),
          )
          cand_ci_opt = Some(ci)
          c_stat_opt = Some(eff_stat)
          c_obs_opt = Some(ci.point)
          c_status = st
          let op = match s.direction {
            LowerIsBetter => ">"
            HigherIsBetter => "<"
          }
          match c_status {
            Violated => {
              violated_constraints.push(s.metric_id)
              violated_details.push(
                "\{s.metric_id}[\{eff_stat.label()}=\{fmt_fixed(ci.point, 4)} \{op} \{fmt_fixed(limit, 4)}]",
              )
            }
            Uncertain => {
              uncertain_constraints.push(s.metric_id)
              uncertain_details.push(
                "\{s.metric_id}[\{eff_stat.label()}=\{fmt_fixed(ci.point, 4)}, CI=[\{fmt_fixed(ci.low, 4)}, \{fmt_fixed(ci.high, 4)}], limit=\{fmt_fixed(limit, 4)}]",
              )
            }
            _ => ()
          }
        }
        GuardConstraint(max_regression_ratio~) => {
          let pooled_a : Array[Double] = Array(
            capacity=t1.length() + t2.length(),
          )
          for v in t1 {
            pooled_a.push(v)
          }
          for v in t2 {
            pooled_a.push(v)
          }
          let ci_pool = bootstrap_diff_ci(
            pooled_a,
            tb,
            direction=s.direction,
            resamples=base_config.bootstrap_resamples,
            confidence~,
            seed=derive_seed(base_config.seed, "mo-guard:" + s.metric_id),
          )
          pooled_ci_opt = Some(ci_pool)
          let reg_point = -ci_pool.rel_gain.point
          let reg_low = reg_point -
            Double::max(0.0, ci_pool.rel_gain.high - ci_pool.rel_gain.point) *
            infl
          let reg_high = reg_point +
            Double::max(0.0, ci_pool.rel_gain.point - ci_pool.rel_gain.low) *
            infl
          c_status = if reg_low > max_regression_ratio {
            Violated
          } else if reg_high <= max_regression_ratio {
            Satisfied
          } else {
            Uncertain
          }
          match c_status {
            Violated => {
              violated_constraints.push(s.metric_id)
              violated_details.push(s.metric_id)
            }
            Uncertain => {
              uncertain_constraints.push(s.metric_id)
              uncertain_details.push(s.metric_id)
            }
            _ => ()
          }
        }
        Objective => {
          let pooled_a : Array[Double] = Array(
            capacity=t1.length() + t2.length(),
          )
          for v in t1 {
            pooled_a.push(v)
          }
          for v in t2 {
            pooled_a.push(v)
          }
          let ci_pool = bootstrap_diff_ci(
            pooled_a,
            tb,
            direction=s.direction,
            resamples=base_config.bootstrap_resamples,
            confidence~,
            seed=derive_seed(base_config.seed, "mo-obj:" + s.metric_id),
          )
          pooled_ci_opt = Some(ci_pool)
          let hp = objective_holm_p_values.get(s.metric_id).unwrap_or(1.0)
          holm_p_opt = Some(hp)
          let reg_point = -ci_pool.rel_gain.point
          let reg_low = reg_point -
            Double::max(0.0, ci_pool.rel_gain.high - ci_pool.rel_gain.point) *
            infl
          let reg_high = reg_point +
            Double::max(0.0, ci_pool.rel_gain.point - ci_pool.rel_gain.low) *
            infl
          let is_improved = aba.verdict is Promote &&
            (
              !base_config.require_significance ||
              (hp < base_config.alpha && aba.bootstrap_diff.abs_gain.low > 0.0)
            )
          let is_regressed = reg_low > 0.0 || aba.verdict is Regress
          if is_improved {
            o_status = Improved
            improved_objs.push(s.metric_id)
          } else if is_regressed {
            o_status = Regressed
            regressed_objs.push(s.metric_id)
          } else if reg_high <= objective_non_inferiority_margin {
            o_status = NonInferior
          } else {
            o_status = Uncertain
            uncertain_objs.push(s.metric_id)
          }
        }
      }
    }
    if s.metric_id == anchor_metric_id {
      anchor_baseline = aba.conservative_baseline
      anchor_candidate = aba.candidate_median
      anchor_rel_gain = aba.rel_gain
    }
    evals.push({
      metric_id: s.metric_id,
      unit: s.unit,
      direction: s.direction,
      role: s.role,
      baseline_median: aba.conservative_baseline,
      candidate_median: aba.candidate_median,
      abs_gain: aba.abs_gain,
      rel_gain: aba.rel_gain,
      constraint_status: c_status,
      objective_status: o_status,
      holm_p_value: holm_p_opt,
      candidate_ci: cand_ci_opt,
      pooled_diff_ci: pooled_ci_opt,
      constraint_stat: c_stat_opt,
      constraint_observed: c_obs_opt,
      aba,
    })
  }
  let (verdict, reason) = match accuracy_status {
    Failed =>
      (
        MultiObjectiveVerdict::AccuracyFailed,
        "accuracy verification failed; multi-objective evaluation rejected",
      )
    Unverified if !allow_unverified =>
      (
        MultiObjectiveVerdict::UnverifiedAccuracy,
        "accuracy status is Unverified; pass explicit verification or allow_unverified",
      )
    _ =>
      if !insufficient.is_empty() {
        (
          MultiObjectiveVerdict::InsufficientEvidence(insufficient),
          "insufficient samples on metrics: \{insufficient.join(", ")}",
        )
      } else if !drifted.is_empty() {
        (
          MultiObjectiveVerdict::DriftHalt(drifted),
          "A-B-A drift circuit breaker tripped on metrics: \{drifted.join(", ")}",
        )
      } else if !violated_constraints.is_empty() {
        (
          MultiObjectiveVerdict::ConstraintViolated(violated_constraints),
          "constraints violated: \{violated_details.join(", ")}",
        )
      } else if !uncertain_constraints.is_empty() {
        (
          MultiObjectiveVerdict::ConstraintUncertain(uncertain_constraints),
          "constraints uncertain: \{uncertain_details.join(", ")}",
        )
      } else if !improved_objs.is_empty() &&
        regressed_objs.is_empty() &&
        uncertain_objs.is_empty() {
        (
          MultiObjectiveVerdict::PromoteDominant,
          "all constraints satisfied and objectives strictly improved: \{improved_objs.join(", ")}",
        )
      } else if !improved_objs.is_empty() && !regressed_objs.is_empty() {
        (
          MultiObjectiveVerdict::ParetoTradeOff(
            improved=improved_objs,
            regressed=regressed_objs,
          ),
          "all constraints satisfied; Pareto trade-off (improved: [\{improved_objs.join(", ")}], regressed: [\{regressed_objs.join(", ")}])",
        )
      } else if improved_objs.is_empty() && !regressed_objs.is_empty() {
        (
          MultiObjectiveVerdict::Regress(regressed_objs),
          "objectives regressed without offsetting improvement: \{regressed_objs.join(", ")}",
        )
      } else if !uncertain_objs.is_empty() {
        (
          MultiObjectiveVerdict::InsufficientEvidence(uncertain_objs),
          "objective non-inferiority uncertain on: \{uncertain_objs.join(", ")}",
        )
      } else {
        (
          MultiObjectiveVerdict::NoGain,
          "all constraints satisfied, but no objective achieved statistically significant improvement",
        )
      }
  }
  {
    verdict,
    accuracy_status,
    anchor_metric_id,
    anchor_baseline,
    anchor_candidate,
    anchor_rel_gain,
    objective_holm_p_values,
    metrics: evals,
    reason,
  }
}

///|
/// Return `true` iff `a` strictly Pareto-dominates `b` across all `Objective`
/// metrics in `specs` (`>=` on every objective, `>` on at least one).
pub fn pareto_dominates(
  a : ParetoEntry,
  b : ParetoEntry,
  specs : ArrayView[MetricSpec],
) -> Bool {
  let mut strictly_better = false
  let mut has_obj = false
  for s in specs {
    if s.role is Objective {
      has_obj = true
      guard a.objective_values.get(s.metric_id) is Some(av) &&
        b.objective_values.get(s.metric_id) is Some(bv) else {
        return false
      }
      if !av.is_finite() || !bv.is_finite() {
        return false
      }
      let diff = match s.direction {
        LowerIsBetter => bv - av
        HigherIsBetter => av - bv
      }
      if diff < -PARETO_EPS {
        return false
      }
      if diff > PARETO_EPS {
        strictly_better = true
      }
    }
  }
  has_obj && strictly_better
}

///|
fn pareto_objectives_equal(
  a : ParetoEntry,
  b : ParetoEntry,
  specs : ArrayView[MetricSpec],
) -> Bool {
  let mut has_obj = false
  for s in specs {
    if s.role is Objective {
      has_obj = true
      guard a.objective_values.get(s.metric_id) is Some(av) &&
        b.objective_values.get(s.metric_id) is Some(bv) else {
        return false
      }
      if (av - bv).abs() > PARETO_EPS {
        return false
      }
    }
  }
  has_obj
}

///|
/// Insert `candidate` into a strict non-dominated Pareto frontier antichain.
pub fn update_pareto_frontier(
  frontier : ArrayView[ParetoEntry],
  candidate : ParetoEntry,
  specs : ArrayView[MetricSpec],
) -> (Array[ParetoEntry], ParetoUpdateKind) {
  let dominators : Array[String] = []
  for entry in frontier {
    if pareto_dominates(entry, candidate, specs) ||
      pareto_objectives_equal(entry, candidate, specs) {
      dominators.push(entry.snapshot_id)
    }
  }
  if !dominators.is_empty() {
    return (
      frontier.to_owned(),
      ParetoUpdateKind::DominatedByFrontier(dominators),
    )
  }
  let next_frontier : Array[ParetoEntry] = []
  let pruned : Array[String] = []
  for entry in frontier {
    if pareto_dominates(candidate, entry, specs) {
      pruned.push(entry.snapshot_id)
    } else {
      next_frontier.push(entry)
    }
  }
  next_frontier.push(candidate)
  let kind = if pruned.is_empty() {
    ParetoUpdateKind::AddedNonDominated
  } else {
    ParetoUpdateKind::DominatedAndPruned(pruned)
  }
  (next_frontier, kind)
}
