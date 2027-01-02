///|
/// Specification of one benchmark case in an experiment suite.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CaseSpec {
  case_id : String
  weight : Double
  role : @stat.CaseRole
  max_regression_ratio : Double
}

///|
/// Policy governing the isolated, leak-free Holdout acceptance gate executed
/// between a passing dev evaluation and final promotion.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct HoldoutPolicy {
  enabled : Bool
  suite_hash : String?
  manifest_sha256 : String?
  min_cases : Int32
  max_case_regression_ratio : Double
  max_aggregate_regression_ratio : Double
  max_tail_regression_ratio : Double
  scoring_mode : @stat.ScoringMode?
  max_retests : Int32
}

///|
/// Controls how multi-round candidates are compared and how cumulative gains
/// are tracked across promotions.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ComparisonMode {
  /// Default iterative optimization: each round compares candidate against the
  /// current best snapshot (`best_snapshot_id`) and chains relative gains.
  ChainedBest
  /// Fixed-reference leaderboard: each round compares candidate against the
  /// initial baseline snapshot (`initial_baseline_snapshot_id`); gains are
  /// never compounded across candidates and `best_snapshot_id` only advances
  /// when a candidate beats the current best.
  FixedBaseline
}

///|
/// Top-level configuration for a deterministic EvalLoop experiment session.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ExperimentConfig {
  session_id : String
  title : String
  description : String
  direction : @stat.MetricDirection
  goal_metric : Double?
  max_evals : Int32
  max_fix_attempts : Int32
  aba : @stat.AbaConfig
  gate : @gate.GateConfig
  cases : Array[CaseSpec]
  require_confirmation_run : Bool?
  scoring_mode : @stat.ScoringMode?
  min_guard_weight_fraction : Double?
  holdout : HoldoutPolicy?
  enforce_environment_match : Bool?
  metrics : Array[@stat.MetricSpec]?
  allow_pareto_tradeoff : Bool?
  comparison_mode : ComparisonMode?
  require_baseline_snapshot_id : Bool?
  provenance : @ledger.SessionProvenance?
  require_artifact_digests : Bool?
}

///|
/// Return whether callers must bind and pass content-addressed `ArtifactDigest`
/// hashes on baseline calibration, proposal admission, evaluation, and holdout
/// calls (default `false` for backwards compatibility).
pub fn ExperimentConfig::requires_artifact_digests(
  self : ExperimentConfig,
) -> Bool {
  self.require_artifact_digests.unwrap_or(false)
}

///|
/// Return the effective multi-round comparison mode (default `ChainedBest`).
pub fn ExperimentConfig::effective_comparison_mode(
  self : ExperimentConfig,
) -> ComparisonMode {
  self.comparison_mode.unwrap_or(ChainedBest)
}

///|
/// Return whether callers must supply explicit `baseline_snapshot_id` on every
/// evaluation and holdout call (default `false` for backwards compatibility).
pub fn ExperimentConfig::requires_baseline_snapshot_id(
  self : ExperimentConfig,
) -> Bool {
  self.require_baseline_snapshot_id.unwrap_or(false)
}

///|
/// Return whether two-stage independent confirmation runs are required before
/// promoting a winning candidate.
pub fn ExperimentConfig::requires_confirmation(self : ExperimentConfig) -> Bool {
  self.require_confirmation_run.unwrap_or(false)
}

///|
/// Return the effective suite aggregation mode (default `Arithmetic` for
/// full backwards compatibility with v0.4.x sessions).
pub fn ExperimentConfig::effective_scoring_mode(
  self : ExperimentConfig,
) -> @stat.ScoringMode {
  self.scoring_mode.unwrap_or(Arithmetic)
}

///|
/// Return whether promotions require passing the isolated private Holdout gate.
pub fn ExperimentConfig::requires_holdout(self : ExperimentConfig) -> Bool {
  match self.holdout {
    Some(hp) => hp.enabled
    None => false
  }
}

///|
/// Return whether bound runtime environment fingerprints must match on every
/// subsequent evaluation (default `true` when an environment is bound).
pub fn ExperimentConfig::enforces_environment_match(
  self : ExperimentConfig,
) -> Bool {
  self.enforce_environment_match.unwrap_or(true)
}

///|
/// Validate static invariants of an `ExperimentConfig`.
pub fn ExperimentConfig::validate(
  self : ExperimentConfig,
) -> Unit raise EngineError {
  if @gate.is_blank(self.session_id) {
    raise EngineError::ConfigMismatch("session_id must be non-empty")
  }
  if self.direction != self.aba.direction {
    raise EngineError::ConfigMismatch(
      "ExperimentConfig.direction must match aba.direction",
    )
  }
  if self.max_evals <= 0 {
    raise EngineError::ConfigMismatch("max_evals must be > 0")
  }
  if self.max_fix_attempts < 0 {
    raise EngineError::ConfigMismatch("max_fix_attempts must be >= 0")
  }
  if self.cases.is_empty() {
    raise EngineError::ConfigMismatch("at least one benchmark case is required")
  }
  if self.gate.tracks.is_empty() {
    raise EngineError::ConfigMismatch(
      "at least one optimization track is required",
    )
  }
  let mut total_w = 0.0
  let mut guard_w = 0.0
  for c in self.cases {
    if !c.weight.is_finite() || c.weight < @stat.MIN_CASE_WEIGHT {
      raise EngineError::ConfigMismatch(
        "case \{c.case_id} weight must be finite and >= \{@stat.MIN_CASE_WEIGHT}",
      )
    }
    total_w += c.weight
    if c.role is Guard {
      guard_w += c.weight
    }
  }
  if total_w < @stat.MIN_CASE_WEIGHT {
    raise EngineError::ConfigMismatch(
      "total case weight must be >= \{@stat.MIN_CASE_WEIGHT}",
    )
  }
  if self.min_guard_weight_fraction is Some(frac) {
    if !frac.is_finite() || frac <= 0.0 || frac > 1.0 {
      raise EngineError::ConfigMismatch(
        "min_guard_weight_fraction must be finite and in (0, 1]",
      )
    }
    let share = guard_w / total_w
    if share + 1.0e-9 < frac {
      raise EngineError::ConfigMismatch(
        "Guard case weight share (\{@stat.fmt_fixed(share, 4)}) is below required min_guard_weight_fraction (\{@stat.fmt_fixed(frac, 4)})",
      )
    }
  }
  if self.holdout is Some(hp) && hp.enabled {
    if hp.min_cases < 1 {
      raise EngineError::ConfigMismatch("holdout.min_cases must be >= 1")
    }
    if !hp.max_case_regression_ratio.is_finite() ||
      hp.max_case_regression_ratio < 0.0 {
      raise EngineError::ConfigMismatch(
        "holdout.max_case_regression_ratio must be finite and >= 0",
      )
    }
    if !hp.max_aggregate_regression_ratio.is_finite() ||
      hp.max_aggregate_regression_ratio < 0.0 {
      raise EngineError::ConfigMismatch(
        "holdout.max_aggregate_regression_ratio must be finite and >= 0",
      )
    }
    if !hp.max_tail_regression_ratio.is_finite() ||
      hp.max_tail_regression_ratio < 0.0 {
      raise EngineError::ConfigMismatch(
        "holdout.max_tail_regression_ratio must be finite and >= 0",
      )
    }
    if hp.max_retests < 0 {
      raise EngineError::ConfigMismatch("holdout.max_retests must be >= 0")
    }
  }
  if self.provenance is Some(prov) {
    if @gate.is_blank(prov.dataset_id) ||
      @gate.is_blank(prov.dataset_sha256) ||
      @gate.is_blank(prov.evaluator_id) ||
      @gate.is_blank(prov.evaluator_sha256) {
      raise EngineError::ConfigMismatch(
        "SessionProvenance requires non-empty dataset_id, dataset_sha256, evaluator_id, and evaluator_sha256",
      )
    }
  }
  if self.metrics is Some(ms) {
    if ms.is_empty() {
      raise EngineError::ConfigMismatch(
        "metrics must be non-empty when configured",
      )
    }
    let seen_m : Map[String, Bool] = Map([])
    let mut first_obj_dir : @stat.MetricDirection? = None
    for m in ms {
      if @gate.is_blank(m.metric_id) {
        raise EngineError::ConfigMismatch("metric_id must be non-empty")
      }
      if seen_m.contains(m.metric_id) {
        raise EngineError::ConfigMismatch(
          "duplicate metric_id '\{m.metric_id}' in ExperimentConfig.metrics",
        )
      }
      seen_m[m.metric_id] = true
      if !m.min_abs_gain.is_finite() || m.min_abs_gain < 0.0 {
        raise EngineError::ConfigMismatch(
          "metric '\{m.metric_id}' min_abs_gain must be finite and >= 0",
        )
      }
      if !m.min_rel_gain.is_finite() || m.min_rel_gain < 0.0 {
        raise EngineError::ConfigMismatch(
          "metric '\{m.metric_id}' min_rel_gain must be finite and >= 0",
        )
      }
      match m.role {
        Objective => {
          if m.constraint_stat is Some(_) {
            raise EngineError::ConfigMismatch(
              "metric '\{m.metric_id}' constraint_stat is only valid on HardConstraint metrics",
            )
          }
          if first_obj_dir is None {
            first_obj_dir = Some(m.direction)
          }
        }
        HardConstraint(limit~) =>
          if !limit.is_finite() {
            raise EngineError::ConfigMismatch(
              "metric '\{m.metric_id}' HardConstraint limit must be finite",
            )
          }
        GuardConstraint(max_regression_ratio~) => {
          if m.constraint_stat is Some(_) {
            raise EngineError::ConfigMismatch(
              "metric '\{m.metric_id}' constraint_stat is only valid on HardConstraint metrics",
            )
          }
          if !max_regression_ratio.is_finite() || max_regression_ratio < 0.0 {
            raise EngineError::ConfigMismatch(
              "metric '\{m.metric_id}' GuardConstraint max_regression_ratio must be finite and >= 0",
            )
          }
        }
      }
      m.validate_modality() catch {
        @stat.StatError::InvalidConfig(msg) =>
          raise EngineError::ConfigMismatch(msg)
        err => raise EngineError::StatFailure(err)
      }
    }
    match first_obj_dir {
      None =>
        raise EngineError::ConfigMismatch(
          "ExperimentConfig.metrics requires at least one Objective metric",
        )
      Some(d) =>
        if d != self.direction {
          raise EngineError::ConfigMismatch(
            "ExperimentConfig.direction must match the first Objective metric's direction",
          )
        }
    }
  }
}

///|
/// Check whether `metric` satisfies the optional configured `goal_metric`.
pub fn ExperimentConfig::goal_reached(
  self : ExperimentConfig,
  metric : Double,
) -> Bool {
  match self.goal_metric {
    None => false
    Some(goal) =>
      match self.direction {
        LowerIsBetter => metric <= goal
        HigherIsBetter => metric >= goal
      }
  }
}
