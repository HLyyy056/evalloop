///|
/// Active in-flight evaluation job tracked in the WAL for crash recovery.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct InflightJob {
  job_id : String
  hypothesis_id : String
  track : String
  attempt : Int32
}

///|
/// Compact summary of one completed, rejected, or cancelled trial derived by
/// replaying the WAL.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct TrialRecord {
  seq : Int64
  hypothesis_id : String
  track : String
  title : String
  verdict : String
  weighted_metric : Double?
  rel_gain : Double?
  bucket_key : String?
  source_fingerprint : String
  reason : String
}

///|
/// Deterministic state snapshot reconstructed purely by folding WAL entries.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ReplaySummary {
  session_id : String
  title : String
  calibrated : Bool
  best_snapshot_id : String?
  baseline_metric : Double?
  best_metric : Double?
  best_case_medians : Map[String, Double]
  current_bottlenecks : Array[String]
  active_hypothesis : @gate.Hypothesis?
  active_bucket_key : String?
  active_fingerprint : String?
  inflight_job : InflightJob?
  pending_completed_eval : (String, @stat.MultiCaseResult, Array[String])?
  fix_attempts : Int32
  evals_used : Int32
  proposals_used : Int32
  promotions_count : Int32
  rejections_count : Int32
  reversions_count : Int32
  halted : Bool
  halt_reason : String?
  trials : Array[TrialRecord]
}

///|
/// Deterministically fold an event stream into a `ReplaySummary`.
pub fn replay_entries(entries : ArrayView[LedgerEntry]) -> ReplaySummary {
  let mut session_id = ""
  let mut title = ""
  let mut calibrated = false
  let mut best_snapshot_id : String? = None
  let mut baseline_metric : Double? = None
  let mut best_metric : Double? = None
  let mut best_case_medians : Map[String, Double] = Map([])
  let mut current_bottlenecks : Array[String] = []
  let mut active_hypothesis : @gate.Hypothesis? = None
  let mut active_bucket_key : String? = None
  let mut active_fingerprint : String? = None
  let mut inflight_job : InflightJob? = None
  let mut pending_completed_eval : (
    String,
    @stat.MultiCaseResult,
    Array[String],
  )? = None
  let mut fix_attempts = 0
  let mut evals_used = 0
  let mut proposals_used = 0
  let mut promotions_count = 0
  let mut rejections_count = 0
  let mut reversions_count = 0
  let mut halted = false
  let mut halt_reason : String? = None
  let trials : Array[TrialRecord] = []
  let last_eval_by_hyp : Map[String, (Double, Double)] = Map([])
  let last_case_medians_by_hyp : Map[String, Array[(String, Double)]] = Map([])
  for e in entries {
    match e.event {
      SessionInit(session_id=sid, title=t, config_json=_) => {
        session_id = sid
        title = t
      }
      BaselineCalibrated(
        snapshot_id~,
        weighted_metric~,
        case_medians~,
        bottlenecks~,
        baseline_feasible=_,
        baseline_constraint_statuses=_,
        artifact_digest=_,
      ) => {
        calibrated = true
        best_snapshot_id = Some(snapshot_id)
        baseline_metric = Some(weighted_metric)
        best_metric = Some(weighted_metric)
        best_case_medians = case_medians.copy()
        current_bottlenecks = bottlenecks.copy()
        evals_used += 1
      }
      ProposalAdmitted(
        hypothesis~,
        bucket_key~,
        source_fingerprint~,
        artifact_digest=_,
      ) => {
        proposals_used += 1
        active_hypothesis = Some(hypothesis)
        active_bucket_key = Some(bucket_key)
        active_fingerprint = Some(source_fingerprint)
        fix_attempts = 0
        pending_completed_eval = None
      }
      ProposalRejected(hypothesis_id~, track~, violations~, source_fingerprint~) => {
        proposals_used += 1
        rejections_count += 1
        let reason = "gate rejected (\{violations.length()} violation(s))"
        trials.push({
          seq: e.seq,
          hypothesis_id,
          track,
          title: hypothesis_id,
          verdict: "gate_rejected",
          weighted_metric: None,
          rel_gain: None,
          bucket_key: None,
          source_fingerprint,
          reason,
        })
      }
      EvalStarted(job_id~, hypothesis_id~, track~, attempt~) => {
        evals_used += 1
        inflight_job = Some({ job_id, hypothesis_id, track, attempt, })
        pending_completed_eval = None
      }
      EvalCompleted(
        job_id~,
        hypothesis_id~,
        track=_,
        result~,
        allow_unverified=_,
        new_bottlenecks~,
      ) => {
        last_eval_by_hyp[hypothesis_id] = (
          result.weighted_candidate,
          result.weighted_rel_gain,
        )
        let cm : Array[(String, Double)] = []
        for c in result.cases {
          cm.push((c.case_id, c.aba.candidate_median))
        }
        last_case_medians_by_hyp[hypothesis_id] = cm
        pending_completed_eval = Some((job_id, result, new_bottlenecks.copy()))
        if inflight_job is Some(job) && job.job_id == job_id {
          inflight_job = None
        }
      }
      AbbaEvalCompleted(
        job_id~,
        hypothesis_id~,
        track=_,
        case_id~,
        result~,
        accuracy_status=_,
        allow_unverified=_,
        new_bottlenecks=_,
      ) => {
        last_eval_by_hyp[hypothesis_id] = (
          result.candidate_median,
          result.rel_gain,
        )
        last_case_medians_by_hyp[hypothesis_id] = [
          (case_id, result.candidate_median),
        ]
        if inflight_job is Some(job) && job.job_id == job_id {
          inflight_job = None
        }
      }
      PairedBinaryEvalCompleted(
        job_id~,
        hypothesis_id~,
        track=_,
        case_id~,
        result~,
        new_bottlenecks=_,
      ) => {
        last_eval_by_hyp[hypothesis_id] = (
          result.candidate_pass_rate,
          result.pass_rate_diff,
        )
        last_case_medians_by_hyp[hypothesis_id] = [
          (case_id, result.candidate_pass_rate),
        ]
        if inflight_job is Some(job) && job.job_id == job_id {
          inflight_job = None
        }
      }
      MultiObjectiveEvalCompleted(
        job_id~,
        hypothesis_id~,
        track=_,
        result~,
        accuracy_status=_,
        allow_unverified=_,
        new_bottlenecks=_,
      ) => {
        last_eval_by_hyp[hypothesis_id] = (
          result.anchor_candidate,
          result.anchor_rel_gain,
        )
        let cm : Array[(String, Double)] = []
        for m in result.metrics {
          cm.push((m.metric_id, m.candidate_median))
        }
        last_case_medians_by_hyp[hypothesis_id] = cm
        if inflight_job is Some(job) && job.job_id == job_id {
          inflight_job = None
        }
      }
      ParetoFrontierUpdated(
        hypothesis_id~,
        track~,
        snapshot_id~,
        entry~,
        pruned_snapshot_ids=_,
        is_tradeoff~,
        artifact_digest=_,
      ) =>
        if is_tradeoff {
          promotions_count += 1
          let h_title = match active_hypothesis {
            Some(h) => h.title
            None => hypothesis_id
          }
          let fp = active_fingerprint.unwrap_or("")
          let (metric_opt, gain_opt) = match
            last_eval_by_hyp.get(hypothesis_id) {
            Some((cand, rg)) => (Some(cand), Some(rg))
            None => (None, None)
          }
          let _ = entry
          trials.push({
            seq: e.seq,
            hypothesis_id,
            track,
            title: h_title,
            verdict: "pareto_tradeoff",
            weighted_metric: metric_opt,
            rel_gain: gain_opt,
            bucket_key: active_bucket_key,
            source_fingerprint: fp,
            reason: "accepted Pareto trade-off snapshot \{snapshot_id}",
          })
          active_hypothesis = None
          active_bucket_key = None
          active_fingerprint = None
          inflight_job = None
          pending_completed_eval = None
          fix_attempts = 0
        }
      ConfirmationRequested(..) => {
        inflight_job = None
        pending_completed_eval = None
      }
      EvalFailed(
        job_id=_,
        hypothesis_id=_,
        track=_,
        stage=_,
        message=_,
        retryable~,
      ) => {
        inflight_job = None
        pending_completed_eval = None
        if retryable {
          fix_attempts += 1
        }
      }
      PromotionApplied(
        hypothesis_id~,
        track~,
        snapshot_id~,
        prev_metric=_,
        new_metric~,
        raw_metric=_,
        rel_gain~,
        env_shift_ratio=_,
        new_bottlenecks~,
        artifact_digest=_,
      ) => {
        promotions_count += 1
        best_snapshot_id = Some(snapshot_id)
        best_metric = Some(new_metric)
        if !new_bottlenecks.is_empty() {
          current_bottlenecks = new_bottlenecks.copy()
        }
        if last_case_medians_by_hyp.get(hypothesis_id) is Some(cms) {
          for pair in cms {
            best_case_medians[pair.0] = pair.1
          }
        }
        let h_title = match active_hypothesis {
          Some(h) => h.title
          None => hypothesis_id
        }
        let fp = active_fingerprint.unwrap_or("")
        trials.push({
          seq: e.seq,
          hypothesis_id,
          track,
          title: h_title,
          verdict: "promoted",
          weighted_metric: Some(new_metric),
          rel_gain: Some(rel_gain),
          bucket_key: active_bucket_key,
          source_fingerprint: fp,
          reason: "promoted snapshot \{snapshot_id}",
        })
        active_hypothesis = None
        active_bucket_key = None
        active_fingerprint = None
        inflight_job = None
        pending_completed_eval = None
        fix_attempts = 0
      }
      CandidateReverted(hypothesis_id~, track~, verdict_label~, reason~) => {
        reversions_count += 1
        let h_title = match active_hypothesis {
          Some(h) => h.title
          None => hypothesis_id
        }
        let fp = active_fingerprint.unwrap_or("")
        let (metric_opt, gain_opt) = match last_eval_by_hyp.get(hypothesis_id) {
          Some((cand, rg)) => (Some(cand), Some(rg))
          None => (None, None)
        }
        trials.push({
          seq: e.seq,
          hypothesis_id,
          track,
          title: h_title,
          verdict: verdict_label,
          weighted_metric: metric_opt,
          rel_gain: gain_opt,
          bucket_key: active_bucket_key,
          source_fingerprint: fp,
          reason,
        })
        active_hypothesis = None
        active_bucket_key = None
        active_fingerprint = None
        inflight_job = None
        pending_completed_eval = None
        fix_attempts = 0
      }
      CandidateCancelled(hypothesis_id~, track~, reason~) => {
        let h_title = match active_hypothesis {
          Some(h) => h.title
          None => hypothesis_id
        }
        let fp = active_fingerprint.unwrap_or("")
        trials.push({
          seq: e.seq,
          hypothesis_id,
          track,
          title: h_title,
          verdict: "cancelled",
          weighted_metric: None,
          rel_gain: None,
          bucket_key: active_bucket_key,
          source_fingerprint: fp,
          reason,
        })
        active_hypothesis = None
        active_bucket_key = None
        active_fingerprint = None
        inflight_job = None
        pending_completed_eval = None
        fix_attempts = 0
      }
      TrackLocked(..) => ()
      SessionHalted(reason~) => {
        halted = true
        halt_reason = Some(reason)
      }
      RecoveryApplied(..) => {
        inflight_job = None
        pending_completed_eval = None
      }
      EnvironmentBound(..)
      | EnvironmentDriftDetected(..)
      | MechanismVerified(..)
      | HoldoutRequested(..)
      | HoldoutEvaluated(..) => ()
    }
  }
  {
    session_id,
    title,
    calibrated,
    best_snapshot_id,
    baseline_metric,
    best_metric,
    best_case_medians,
    current_bottlenecks,
    active_hypothesis,
    active_bucket_key,
    active_fingerprint,
    inflight_job,
    pending_completed_eval,
    fix_attempts,
    evals_used,
    proposals_used,
    promotions_count,
    rejections_count,
    reversions_count,
    halted,
    halt_reason,
    trials,
  }
}
