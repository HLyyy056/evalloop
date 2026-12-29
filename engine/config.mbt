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
}

///|
/// Return whether two-stage independent confirmation runs are required before
/// promoting a winning candidate.
pub fn ExperimentConfig::requires_confirmation(self : ExperimentConfig) -> Bool {
  self.require_confirmation_run.unwrap_or(false)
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
  for c in self.cases {
    if !c.weight.is_finite() || c.weight < @stat.MIN_CASE_WEIGHT {
      raise EngineError::ConfigMismatch(
        "case \{c.case_id} weight must be finite and >= \{@stat.MIN_CASE_WEIGHT}",
      )
    }
    total_w += c.weight
  }
  if total_w < @stat.MIN_CASE_WEIGHT {
    raise EngineError::ConfigMismatch(
      "total case weight must be >= \{@stat.MIN_CASE_WEIGHT}",
    )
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
