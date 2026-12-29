///|
/// Explicit finite-state-machine phase of an `ExperimentEngine`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum EnginePhase {
  Uninitialized
  Ready
  PendingCandidate(hypothesis_id~ : String, track~ : String)
  Evaluating(job_id~ : String, hypothesis_id~ : String, track~ : String)
  Fixing(hypothesis_id~ : String, track~ : String, attempts_used~ : Int32)
  Halted(reason~ : String)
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
  DriftCircuitBreaker
  EvalBudgetExhausted
  ProposalBudgetExhausted
  TracksExhausted
  InterruptedInflight
  Other
}

///|
/// Classify a halt reason string into a structured `HaltKind`.
pub fn classify_halt_kind(reason : String) -> HaltKind {
  if reason.has_prefix("goal reached") {
    GoalReached
  } else if reason.has_prefix("A-B-A drift circuit breaker") {
    DriftCircuitBreaker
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
  goal_metric : Double?
  cumulative_rel_gain : Double?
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
  mut best_snapshot_id : String?
  mut baseline_metric : Double?
  mut best_metric : Double?
  best_case_medians : Map[String, Double]
  mut active_hypothesis : @gate.Hypothesis?
  mut active_bucket_key : String?
  mut active_fingerprint : String?
  mut inflight_job : @ledger.InflightJob?
  mut pending_completed_eval : (String, @stat.MultiCaseResult)?
  mut fix_attempts : Int32
  mut evals_used : Int32
  mut promotions_count : Int32
  mut rejections_count : Int32
  mut reversions_count : Int32
  mut last_eval_result : @stat.MultiCaseResult?
  mut eval_counter : Int32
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
        DriftCircuitBreaker => "DriftHalted"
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
    best_snapshot_id: None,
    baseline_metric: None,
    best_metric: None,
    best_case_medians: Map([]),
    active_hypothesis: None,
    active_bucket_key: None,
    active_fingerprint: None,
    inflight_job: None,
    pending_completed_eval: None,
    fix_attempts: 0,
    evals_used: 0,
    promotions_count: 0,
    rejections_count: 0,
    reversions_count: 0,
    last_eval_result: None,
    eval_counter: 0,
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
    (Some(base), Some(best)) => {
      let gain = @stat.signed_gain(base, best, self.config.direction)
      let denom = Double::max(base.abs(), 1.0e-12)
      Some(gain / denom)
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
    goal_metric: self.config.goal_metric,
    cumulative_rel_gain,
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
  }
}

///|
/// Export the underlying hash-chained JSONL WAL.
pub fn ExperimentEngine::export_wal_jsonl(self : ExperimentEngine) -> String {
  self.wal.to_jsonl()
}
