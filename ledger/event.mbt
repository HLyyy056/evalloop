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
    baseline_feasible~ : Bool?,
    baseline_constraint_statuses~ : Map[String, @stat.ConstraintStatus]?,
    artifact_digest~ : ArtifactDigest?,
  )
  ProposalAdmitted(
    hypothesis~ : @gate.Hypothesis,
    bucket_key~ : String,
    source_fingerprint~ : String,
    artifact_digest~ : ArtifactDigest?,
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
    artifact_digest~ : ArtifactDigest?,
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
  EnvironmentBound(fingerprint~ : EnvironmentFingerprint, digest~ : String)
  EnvironmentDriftDetected(
    expected_digest~ : String,
    actual_digest~ : String,
    changed_fields~ : Array[String],
  )
  MechanismVerified(
    job_id~ : String,
    hypothesis_id~ : String,
    mechanism_tag~ : String,
    passed~ : Bool,
    misses~ : Array[String],
    leaks~ : Array[String],
    missing_telemetry~ : Array[String]?,
  )
  HoldoutRequested(
    hypothesis_id~ : String,
    track~ : String,
    initial_rel_gain~ : Double,
    pending_baseline~ : Double,
    pending_candidate~ : Double,
    case_medians~ : Array[(String, Double)],
    new_bottlenecks~ : Array[String],
    reason~ : String,
  )
  HoldoutEvaluated(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    verdict~ : HoldoutVerdict,
    category~ : HoldoutCategory,
    case_count~ : Int32,
    suite_hash~ : String,
  )
  PairedBinaryEvalCompleted(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    case_id~ : String,
    result~ : @stat.PairedBinaryResult,
    new_bottlenecks~ : Array[String],
  )
  MultiObjectiveEvalCompleted(
    job_id~ : String,
    hypothesis_id~ : String,
    track~ : String,
    result~ : @stat.MultiObjectiveResult,
    accuracy_status~ : @stat.AccuracyStatus,
    allow_unverified~ : Bool,
    new_bottlenecks~ : Array[String],
  )
  ParetoFrontierUpdated(
    hypothesis_id~ : String,
    track~ : String,
    snapshot_id~ : String,
    entry~ : @stat.ParetoEntry,
    pruned_snapshot_ids~ : Array[String],
    is_tradeoff~ : Bool,
    artifact_digest~ : ArtifactDigest?,
  )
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
