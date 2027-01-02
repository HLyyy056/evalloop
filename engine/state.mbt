///|
/// Explicit finite-state-machine phase of an `ExperimentEngine`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum EnginePhase {
  Uninitialized
  Ready
  PendingCandidate(hypothesis_id~ : String, track~ : String)
  Evaluating(job_id~ : String, hypothesis_id~ : String, track~ : String)
  Fixing(hypothesis_id~ : String, track~ : String, attempts_used~ : Int32)
  AwaitingConfirmation(
    hypothesis_id~ : String,
    track~ : String,
    initial_rel_gain~ : Double,
  )
  AwaitingHoldout(
    hypothesis_id~ : String,
    track~ : String,
    pending_rel_gain~ : Double,
    retests_used~ : Int32,
  )
  Halted(reason~ : String)
}

///|
/// Pure statistical outcome before applying hypothesis falsification contracts
/// or session execution policies.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum StatisticalVerdict {
  Promote
  NoGain
  Regress(Array[String])
  DriftHalt(Array[String])
  AccuracyFailed(Array[String])
  UnverifiedAccuracy(Array[String])
  InsufficientEvidence(Array[String])
}

///|
/// Evaluation of the candidate's declared `Hypothesis.falsification` contract.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ContractOutcome {
  Satisfied
  Falsified(reason~ : String)
  NotApplicable
}

///|
/// Single authoritative execution decision consumed identically by Engine,
/// WAL, CLI, MCP, and Web UI — eliminates any split between statistical gain
/// and engine action.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum FinalDecision {
  Promote
  AcceptParetoTradeOff(snapshot_id~ : String, reason~ : String)
  PendingConfirmation
  PendingHoldout
  Revert(reason~ : String)
  RetryFix(stage~ : String, attempt~ : Int32)
  DriftHalt(reason~ : String)
  EnvironmentDrift(reason~ : String)
}

///|
/// Non-leaking sanitized result emitted by the private Holdout acceptance gate.
/// Contains zero holdout case IDs, per-case measurements, or timing numbers.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SanitizedHoldoutResult {
  holdout_eval_id : String
  verdict : @ledger.HoldoutVerdict
  category : @ledger.HoldoutCategory
  case_count : Int32
  suite_hash : String
  retests_used : Int32
  final_decision : FinalDecision
  summary : String
}

///|
/// Unified three-layer evaluation outcome returned by both `evaluate_aba` and
/// `evaluate_abba`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct EvaluationDecision {
  statistical_verdict : StatisticalVerdict
  contract_outcome : ContractOutcome
  final_decision : FinalDecision
  weighted_baseline : Double
  weighted_candidate : Double
  weighted_rel_gain : Double
  accuracy_status : @stat.AccuracyStatus
  aba_detail : @stat.MultiCaseResult?
  abba_detail : @stat.InterleavedResult?
  paired_binary_detail : @stat.PairedBinaryResult?
  multi_objective_detail : @stat.MultiObjectiveResult?
  reason : String
}

///|
/// Checked error type raised on illegal state transitions or backing failures.
#derive(Debug, Eq, ToJson)
pub(all) suberror EngineError {
  InvalidPhase(expected~ : String, actual~ : String)
  StatFailure(@stat.StatError)
  WalFailure(@ledger.WalError)
  ConfigMismatch(String)
  NoActiveCandidate
  BudgetExhausted(String)
}

///|
/// Result of running WAL crash recovery on an `ExperimentEngine`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum RecoveryOutcome {
  Clean
  TruncatedTornTail(discarded_line~ : String)
  SettledCompletedEval(job_id~ : String, verdict~ : String)
  HaltedInterruptedEval(job_id~ : String, reason~ : String)
}

///|
/// Structured semantic classification for a halted session so UIs and callers
/// can distinguish goal completion from drift halts or budget exhaustion.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum HaltKind {
  GoalReached
  GoalReachedNormalized
  DriftCircuitBreaker
  EnvironmentDrift
  EvalBudgetExhausted
  ProposalBudgetExhausted
  TracksExhausted
  InterruptedInflight
  Other
}

///|
/// Classify a halt reason string into a structured `HaltKind`.
pub fn classify_halt_kind(reason : String) -> HaltKind {
  if reason.has_prefix("goal reached (normalized)") {
    GoalReachedNormalized
  } else if reason.has_prefix("goal reached") {
    GoalReached
  } else if reason.has_prefix("A-B-A drift circuit breaker") {
    DriftCircuitBreaker
  } else if reason.has_prefix("environment fingerprint drift") {
    EnvironmentDrift
  } else if reason.has_prefix("evaluation budget exhausted") {
    EvalBudgetExhausted
  } else if reason.has_prefix("global proposal budget exhausted") {
    ProposalBudgetExhausted
  } else if reason.has_prefix("all optimization tracks exhausted") {
    TracksExhausted
  } else if reason.has_prefix("interrupted inflight evaluation") {
    InterruptedInflight
  } else {
    Other
  }
}

///|
/// Compact status snapshot returned to CLI, MCP, and Web UI callers.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct EngineStatus {
  session_id : String
  title : String
  phase : EnginePhase
  halt_kind : HaltKind?
  best_snapshot_id : String?
  baseline_metric : Double?
  best_metric : Double?
  last_raw_best_metric : Double?
  goal_metric : Double?
  cumulative_rel_gain : Double?
  compounded_gain_factor : Double
  last_env_shift_ratio : Double?
  awaiting_confirmation : Bool
  alpha_budget : Double
  alpha_spent : Double
  next_eval_alpha : Double
  evals_used : Int32
  evals_remaining : Int32
  proposals_used : Int32
  proposals_remaining : Int32
  promotions_count : Int32
  rejections_count : Int32
  reversions_count : Int32
  current_bottlenecks : Array[String]
  tracks : Array[@gate.TrackStatus]
  available_tracks : Array[String]
  wal_entries : Int32
  wal_tip_hash : String
  trials : Array[@ledger.TrialRecord]
  scoring_mode : @stat.ScoringMode?
  awaiting_holdout : Bool?
  pinned_holdout_suite_hash : String?
  pinned_metric_modalities : Map[String, @stat.MetricModality]?
  baseline_environment_digest : String?
  baseline_feasible : Bool?
  best_snapshot_feasible : Bool?
  baseline_constraint_values : Map[String, Double]?
  baseline_constraint_statuses : Map[String, @stat.ConstraintStatus]?
  pareto_frontier : Array[@stat.ParetoEntry]?
  comparison_mode : ComparisonMode?
  initial_baseline_snapshot_id : String?
  expected_baseline_snapshot_id : String?
  provenance : @ledger.SessionProvenance?
  provenance_digest : String?
  require_artifact_digests : Bool?
  snapshot_artifact_digests : Map[String, @ledger.ArtifactDigest]?
  snapshot_hypothesis_ids : Map[String, String]?
  active_candidate_artifact_digest : @ledger.ArtifactDigest?
  expected_baseline_artifact_sha256 : String?
}

///|
/// Deterministic scientific experimentation state machine combining
/// `AdmissionGate`, `WalLedger`, and `@stat` multi-case A-B-A verification.
#derive(Debug, Eq, ToJson, FromJson)
pub struct ExperimentEngine {
  config : ExperimentConfig
  gate : @gate.AdmissionGate
  wal : @ledger.WalLedger
  mut phase : EnginePhase
  mut initial_baseline_snapshot_id : String?
  mut best_snapshot_id : String?
  mut baseline_metric : Double?
  mut best_metric : Double?
  mut last_raw_best_metric : Double?
  mut compounded_gain_factor : Double
  mut last_env_shift_ratio : Double?
  mut awaiting_confirmation : Bool
  best_case_medians : Map[String, Double]
  mut active_hypothesis : @gate.Hypothesis?
  mut active_bucket_key : String?
  mut active_fingerprint : String?
  mut inflight_job : @ledger.InflightJob?
  mut pending_completed_eval : (
    String,
    @stat.MultiCaseResult,
    Bool,
    Array[String],
  )?
  mut pending_completed_abba : (
    String,
    String,
    @stat.InterleavedResult,
    @stat.AccuracyStatus,
    Bool,
    Array[String],
  )?
  mut pending_completed_paired_binary : (
    String,
    String,
    @stat.PairedBinaryResult,
    Array[String],
  )?
  mut pending_completed_multi_objective : (
    String,
    @stat.MultiObjectiveResult,
    @stat.AccuracyStatus,
    Bool,
    Array[String],
  )?
  mut pending_pareto_entry : @stat.ParetoEntry?
  mut pending_pareto_sync : (String, String, String, @stat.ParetoEntry)?
  mut pareto_frontier : Array[@stat.ParetoEntry]
  mut fix_attempts : Int32
  mut evals_used : Int32
  mut stat_tests_conducted : Int32
  mut alpha_spent : Double
  mut promotions_count : Int32
  mut rejections_count : Int32
  mut reversions_count : Int32
  mut last_eval_result : @stat.MultiCaseResult?
  mut last_abba_result : @stat.InterleavedResult?
  mut last_paired_binary_result : @stat.PairedBinaryResult?
  mut last_multi_objective_result : @stat.MultiObjectiveResult?
  completed_job_ids : Map[String, Bool]
  mut eval_counter : Int32
  mut baseline_environment : @ledger.EnvironmentFingerprint?
  mut baseline_feasible : Bool?
  mut best_snapshot_feasible : Bool
  baseline_constraint_values : Map[String, Double]
  baseline_constraint_statuses : Map[String, @stat.ConstraintStatus]
  mut pending_holdout_promotion : (
    String,
    String,
    Double,
    Double,
    Double,
    Array[(String, Double)],
    Array[String],
  )?
  mut pending_holdout_settlement : (
    String,
    String,
    String,
    @ledger.HoldoutVerdict,
    @ledger.HoldoutCategory,
    Int32,
  )?
  mut holdout_retests_used : Int32
  mut pinned_holdout_suite_hash : String?
  pinned_metric_modalities : Map[String, @stat.MetricModality]
  legacy_untyped_mo_metrics : Map[String, Bool]
  mut last_mechanism_failure : String?
  snapshot_artifact_digests : Map[String, @ledger.ArtifactDigest]
  hypothesis_artifact_digests : Map[String, @ledger.ArtifactDigest]
  snapshot_hypothesis_ids : Map[String, String]
}

///|
/// Initialize `pinned_metric_modalities` strictly from explicit
/// `MetricSpec.modality` declarations in `config.metrics` (never inferred from
/// baseline calibration summaries).
fn initial_pinned_metric_modalities(
  config : ExperimentConfig,
) -> Map[String, @stat.MetricModality] {
  let pinned : Map[String, @stat.MetricModality] = Map([])
  if config.metrics is Some(ms) {
    for m in ms {
      if m.modality is Some(mod) {
        pinned[m.metric_id] = mod
      }
    }
  }
  pinned
}

///|
/// Exact non-negative integer power helper for deterministic alpha-spending
/// across all MoonBit compilation targets.
fn pow_int(base : Double, exp : Int32) -> Double {
  let mut acc = 1.0
  let mut b = base
  let mut e = exp
  while e > 0 {
    if e % 2 == 1 {
      acc *= b
    }
    b *= b
    e = e / 2
  }
  acc
}

///|
/// Compute the per-test alpha allocation for 0-based `test_index` under a
/// finite-horizon geometric alpha-spending schedule whose sum over
/// `max(1, max_evals - 1)` tests equals `alpha_budget`, bounding session FWER.
pub fn alpha_for_test(
  alpha_budget : Double,
  max_evals : Int32,
  test_index : Int32,
) -> Double {
  let planned = if max_evals > 1 { max_evals - 1 } else { 1 }
  let gamma = 0.20
  let one_minus = 1.0 - gamma
  if test_index < planned {
    let denom = 1.0 - pow_int(one_minus, planned)
    alpha_budget * gamma * pow_int(one_minus, test_index) / denom
  } else {
    let over = test_index - planned + 1
    alpha_budget * 0.01 * pow_int(0.5, over)
  }
}

///|
/// Return the alpha allocation that will be used for the next evaluation test.
pub fn ExperimentEngine::next_eval_alpha(self : ExperimentEngine) -> Double {
  alpha_for_test(
    self.config.aba.alpha,
    self.config.max_evals,
    self.stat_tests_conducted,
  )
}

///|
/// Human-readable phase tag for error messages.
pub fn EnginePhase::label(self : EnginePhase) -> String {
  match self {
    Uninitialized => "Uninitialized"
    Ready => "Ready"
    PendingCandidate(..) => "PendingCandidate"
    Evaluating(..) => "Evaluating"
    Fixing(..) => "Fixing"
    AwaitingConfirmation(..) => "AwaitingConfirmation"
    AwaitingHoldout(..) => "AwaitingHoldout"
    Halted(..) => "Halted"
  }
}

///|
/// Semantic status label that distinguishes goal completion from drift halts
/// and budget exhaustion.
pub fn EnginePhase::semantic_label(self : EnginePhase) -> String {
  match self {
    Halted(reason~) =>
      match classify_halt_kind(reason) {
        GoalReached => "GoalReached"
        GoalReachedNormalized => "GoalReachedNormalized"
        DriftCircuitBreaker => "DriftHalted"
        EnvironmentDrift => "EnvironmentDrift"
        EvalBudgetExhausted => "EvalBudgetExhausted"
        ProposalBudgetExhausted => "ProposalBudgetExhausted"
        TracksExhausted => "TracksExhausted"
        InterruptedInflight => "InterruptedInflight"
        Other => "Halted"
      }
    other => other.label()
  }
}

///|
/// Create a brand-new `ExperimentEngine` and write its genesis `SessionInit`
/// record to the WAL.
pub fn ExperimentEngine::new(
  config : ExperimentConfig,
  timestamp_ms~ : Int64 = 0L,
) -> ExperimentEngine raise EngineError {
  config.validate()
  let wal = @ledger.WalLedger::new()
  let _ = wal.append(
    @ledger.LedgerEventKind::SessionInit(
      session_id=config.session_id,
      title=config.title,
      config_json=@json.to_json(config),
    ),
    timestamp_ms~,
  )
  {
    config,
    gate: @gate.AdmissionGate::new(config.gate),
    wal,
    phase: Uninitialized,
    initial_baseline_snapshot_id: None,
    best_snapshot_id: None,
    baseline_metric: None,
    best_metric: None,
    last_raw_best_metric: None,
    compounded_gain_factor: 1.0,
    last_env_shift_ratio: None,
    awaiting_confirmation: false,
    best_case_medians: Map([]),
    active_hypothesis: None,
    active_bucket_key: None,
    active_fingerprint: None,
    inflight_job: None,
    pending_completed_eval: None,
    pending_completed_abba: None,
    pending_completed_paired_binary: None,
    pending_completed_multi_objective: None,
    pending_pareto_entry: None,
    pending_pareto_sync: None,
    pareto_frontier: [],
    fix_attempts: 0,
    evals_used: 0,
    stat_tests_conducted: 0,
    alpha_spent: 0.0,
    promotions_count: 0,
    rejections_count: 0,
    reversions_count: 0,
    last_eval_result: None,
    last_abba_result: None,
    last_paired_binary_result: None,
    last_multi_objective_result: None,
    completed_job_ids: Map([]),
    eval_counter: 0,
    baseline_environment: None,
    baseline_feasible: None,
    best_snapshot_feasible: true,
    baseline_constraint_values: Map([]),
    baseline_constraint_statuses: Map([]),
    pending_holdout_promotion: None,
    pending_holdout_settlement: None,
    holdout_retests_used: 0,
    pinned_holdout_suite_hash: match config.holdout {
      Some(hp) =>
        match hp.suite_hash {
          Some(s) if !@gate.is_blank(s) => Some(s)
          _ => None
        }
      None => None
    },
    pinned_metric_modalities: initial_pinned_metric_modalities(config),
    legacy_untyped_mo_metrics: Map([]),
    last_mechanism_failure: None,
    snapshot_artifact_digests: Map([]),
    hypothesis_artifact_digests: Map([]),
    snapshot_hypothesis_ids: Map([]),
  }
}

///|
/// Return the reference snapshot ID expected for the next evaluation or
/// holdout submission under the session's `ComparisonMode`.
pub fn ExperimentEngine::expected_baseline_snapshot_id(
  self : ExperimentEngine,
) -> String? {
  match self.config.effective_comparison_mode() {
    ChainedBest => self.best_snapshot_id
    FixedBaseline => self.initial_baseline_snapshot_id
  }
}

///|
/// Build a structured `EngineStatus` view of the current engine state.
pub fn ExperimentEngine::status(self : ExperimentEngine) -> EngineStatus {
  let tracks : Array[@gate.TrackStatus] = []
  for policy in self.config.gate.tracks {
    if self.gate.track_status(policy.name) is Some(st) {
      tracks.push(st)
    }
  }
  let cumulative_rel_gain : Double? = match
    (self.baseline_metric, self.best_metric) {
    (Some(_), Some(_)) =>
      if self.promotions_count == 0 {
        Some(0.0)
      } else {
        match self.config.direction {
          LowerIsBetter => Some(1.0 - self.compounded_gain_factor)
          HigherIsBetter => Some(self.compounded_gain_factor - 1.0)
        }
      }
    _ => None
  }
  let evals_rem = self.config.max_evals - self.evals_used
  let summary = @ledger.replay_entries(self.wal.entries)
  let halt_kind : HaltKind? = match self.phase {
    Halted(reason~) => Some(classify_halt_kind(reason))
    _ => None
  }
  {
    session_id: self.config.session_id,
    title: self.config.title,
    phase: self.phase,
    halt_kind,
    best_snapshot_id: self.best_snapshot_id,
    baseline_metric: self.baseline_metric,
    best_metric: self.best_metric,
    last_raw_best_metric: self.last_raw_best_metric,
    goal_metric: self.config.goal_metric,
    cumulative_rel_gain,
    compounded_gain_factor: self.compounded_gain_factor,
    last_env_shift_ratio: self.last_env_shift_ratio,
    awaiting_confirmation: self.awaiting_confirmation,
    alpha_budget: self.config.aba.alpha,
    alpha_spent: self.alpha_spent,
    next_eval_alpha: self.next_eval_alpha(),
    evals_used: self.evals_used,
    evals_remaining: if evals_rem < 0 {
      0
    } else {
      evals_rem
    },
    proposals_used: self.gate.used_global_proposals,
    proposals_remaining: self.gate.remaining_global_proposals(),
    promotions_count: self.promotions_count,
    rejections_count: self.rejections_count,
    reversions_count: self.reversions_count,
    current_bottlenecks: self.gate.top_bottlenecks.copy(),
    tracks,
    available_tracks: self.gate.available_tracks(),
    wal_entries: self.wal.length(),
    wal_tip_hash: self.wal.tip_hash(),
    trials: summary.trials,
    scoring_mode: match self.config.scoring_mode {
      Some(m) => Some(m)
      None => None
    },
    awaiting_holdout: if self.pending_holdout_promotion is Some(_) {
      Some(true)
    } else {
      None
    },
    pinned_holdout_suite_hash: self.pinned_holdout_suite_hash,
    pinned_metric_modalities: if self.pinned_metric_modalities.is_empty() {
      None
    } else {
      Some(self.pinned_metric_modalities.copy())
    },
    baseline_environment_digest: match self.baseline_environment {
      Some(env) => Some(env.digest())
      None => None
    },
    baseline_feasible: self.baseline_feasible,
    best_snapshot_feasible: if self.config.metrics is Some(_) {
      Some(self.best_snapshot_feasible)
    } else {
      None
    },
    baseline_constraint_values: if self.baseline_constraint_values.is_empty() {
      None
    } else {
      Some(self.baseline_constraint_values.copy())
    },
    baseline_constraint_statuses: if self.baseline_constraint_statuses.is_empty() {
      None
    } else {
      Some(self.baseline_constraint_statuses.copy())
    },
    pareto_frontier: if self.pareto_frontier.is_empty() {
      None
    } else {
      Some(self.pareto_frontier.copy())
    },
    comparison_mode: self.config.comparison_mode,
    initial_baseline_snapshot_id: self.initial_baseline_snapshot_id,
    expected_baseline_snapshot_id: self.expected_baseline_snapshot_id(),
    provenance: self.config.provenance,
    provenance_digest: match self.config.provenance {
      Some(p) => Some(p.digest())
      None => None
    },
    require_artifact_digests: self.config.require_artifact_digests,
    snapshot_artifact_digests: if self.snapshot_artifact_digests.is_empty() {
      None
    } else {
      Some(self.snapshot_artifact_digests.copy())
    },
    snapshot_hypothesis_ids: if self.snapshot_hypothesis_ids.is_empty() {
      None
    } else {
      Some(self.snapshot_hypothesis_ids.copy())
    },
    active_candidate_artifact_digest: match self.phase {
      PendingCandidate(hypothesis_id~, ..)
      | Evaluating(hypothesis_id~, ..)
      | Fixing(hypothesis_id~, ..)
      | AwaitingConfirmation(hypothesis_id~, ..)
      | AwaitingHoldout(hypothesis_id~, ..) =>
        self.hypothesis_artifact_digests.get(hypothesis_id)
      _ => None
    },
    expected_baseline_artifact_sha256: match
      self.expected_baseline_snapshot_id() {
      Some(ref_snap) =>
        match self.snapshot_artifact_digests.get(ref_snap) {
          Some(d) => Some(d.content_sha256)
          None => None
        }
      None => None
    },
  }
}

///|
/// Export the underlying hash-chained JSONL WAL.
pub fn ExperimentEngine::export_wal_jsonl(self : ExperimentEngine) -> String {
  self.wal.to_jsonl()
}
