///|
/// Strongly-typed event log payload recorded in the append-only JSONL WAL.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum LedgerEventKind {
  SessionInit(session_id~ : String, title~ : String, config_json~ : Json)
  BaselineCalibrated(
    snapshot_id~ : String,
    weighted_metric~ : Double,
    case_medians~ : Map[String, Double],
    bottlenecks~ : Array[String],
  )
  ProposalAdmitted(
    hypothesis~ : @gate.Hypothesis,
    bucket_key~ : String,
    source_fingerprint~ : String,
  )
  ProposalRejected(
    hypothesis_id~ : String,
    track~ : String,
    violations~ : Array[@gate.GateViolation],
    source_fingerprint~ : String,
  )
  EvalStarted(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    attempt~ : Int32,
  )
  EvalCompleted(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    result~ : @stat.MultiCaseResult,
    allow_unverified~ : Bool,
    new_bottlenecks~ : Array[String],
  )
  AbbaEvalCompleted(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    case_id~ : String,
    result~ : @stat.InterleavedResult,
    accuracy_status~ : @stat.AccuracyStatus,
    allow_unverified~ : Bool,
    new_bottlenecks~ : Array[String],
  )
  ConfirmationRequested(
    hypothesis_id~ : String,
    track~ : String,
    initial_rel_gain~ : Double,
    reason~ : String,
  )
  EvalFailed(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    stage~ : String,
    message~ : String,
    retryable~ : Bool,
  )
  PromotionApplied(
    hypothesis_id~ : String,
    track~ : String,
    snapshot_id~ : String,
    prev_metric~ : Double,
    new_metric~ : Double,
    raw_metric~ : Double,
    rel_gain~ : Double,
    env_shift_ratio~ : Double,
    new_bottlenecks~ : Array[String],
  )
  CandidateReverted(
    hypothesis_id~ : String,
    track~ : String,
    verdict_label~ : String,
    reason~ : String,
  )
  CandidateCancelled(hypothesis_id~ : String, track~ : String, reason~ : String)
  TrackLocked(track~ : String, consecutive_failures~ : Int32, reason~ : String)
  SessionHalted(reason~ : String)
  RecoveryApplied(recovered_job_id~ : String?, action~ : String)
}

///|
/// Hash-chained WAL record persisted as one line of JSONL.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct LedgerEntry {
  seq : Int64
  timestamp_ms : Int64
  prev_hash : String
  entry_hash : String
  event : LedgerEventKind
}

///|
/// Initial hash sentinel for the genesis entry (`seq == 1`).
pub const GENESIS_HASH : String = "genesis"
