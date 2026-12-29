///|
/// Internal helper to halt the session and record `SessionHalted` in the WAL.
fn ExperimentEngine::halt_with(
  self : ExperimentEngine,
  reason : String,
  timestamp_ms : Int64,
) -> Unit {
  let _ = self.wal.append(
    @ledger.LedgerEventKind::SessionHalted(reason~),
    timestamp_ms~,
  )
  self.phase = EnginePhase::Halted(reason~)
  self.active_hypothesis = None
  self.active_bucket_key = None
  self.active_fingerprint = None
  self.inflight_job = None
  self.pending_completed_eval = None
}

///|
/// Internal helper checking stopping criteria (goal metric, eval budget,
/// proposal budget, or track exhaustion) after returning to `Ready`.
fn ExperimentEngine::check_stop_conditions(
  self : ExperimentEngine,
  timestamp_ms : Int64,
) -> Unit {
  if self.best_metric is Some(best) && self.config.goal_reached(best) {
    self.halt_with(
      "goal reached: weighted metric \{@stat.fmt_fixed(best, 3)} satisfied target",
      timestamp_ms,
    )
    return
  }
  if self.evals_used >= self.config.max_evals {
    self.halt_with(
      "evaluation budget exhausted (\{self.evals_used}/\{self.config.max_evals})",
      timestamp_ms,
    )
    return
  }
  if self.gate.is_exhausted() {
    let reason = if self.gate.remaining_global_proposals() <= 0 {
      "global proposal budget exhausted (\{self.gate.used_global_proposals}/\{self.config.gate.global_proposal_budget})"
    } else {
      "all optimization tracks exhausted or locked"
    }
    self.halt_with(reason, timestamp_ms)
    return
  }
  self.phase = EnginePhase::Ready
}

///|
/// Calibrate the baseline snapshot across all configured cases.
/// Must be called once in `Uninitialized` phase.
pub fn ExperimentEngine::calibrate_baseline(
  self : ExperimentEngine,
  snapshot_id : String,
  case_samples : Map[String, Array[Double]],
  bottlenecks : Array[String],
  timestamp_ms~ : Int64 = 0L,
) -> Double raise EngineError {
  guard self.phase is Uninitialized else {
    raise EngineError::InvalidPhase(
      expected="Uninitialized",
      actual=self.phase.label(),
    )
  }
  let medians : Map[String, Double] = Map([])
  let mut weighted_sum = 0.0
  let mut total_weight = 0.0
  let warmup = self.config.aba.effective_warmup_drop()
  for c in self.config.cases {
    match case_samples.get(c.case_id) {
      None =>
        raise EngineError::ConfigMismatch(
          "missing baseline samples for case \{c.case_id}",
        )
      Some(samples) => {
        let trimmed = @stat.drop_warmup(samples, warmup) catch {
          err => raise EngineError::StatFailure(err)
        }
        let summary = @stat.summarize(trimmed) catch {
          err => raise EngineError::StatFailure(err)
        }
        medians[c.case_id] = summary.median
        weighted_sum += c.weight * summary.median
        total_weight += c.weight
      }
    }
  }
  let weighted = weighted_sum / Double::max(total_weight, 1.0e-12)
  self.best_snapshot_id = Some(snapshot_id)
  self.baseline_metric = Some(weighted)
  self.best_metric = Some(weighted)
  for k, v in medians {
    self.best_case_medians[k] = v
  }
  if !bottlenecks.is_empty() {
    self.gate.update_bottlenecks(bottlenecks)
  }
  self.evals_used += 1
  let _ = self.wal.append(
    @ledger.LedgerEventKind::BaselineCalibrated(
      snapshot_id~,
      weighted_metric=weighted,
      case_medians=medians,
      bottlenecks=self.gate.top_bottlenecks.copy(),
    ),
    timestamp_ms~,
  )
  self.check_stop_conditions(timestamp_ms)
  weighted
}

///|
/// Submit a structured hypothesis through the `AdmissionGate`.
/// Valid only in `Ready` phase.
pub fn ExperimentEngine::propose(
  self : ExperimentEngine,
  hypothesis : @gate.Hypothesis,
  timestamp_ms~ : Int64 = 0L,
) -> @gate.AdmissionDecision raise EngineError {
  guard self.phase is Ready else {
    raise EngineError::InvalidPhase(expected="Ready", actual=self.phase.label())
  }
  let decision = self.gate.submit(hypothesis)
  match decision {
    Admitted(hypothesis_id~, track~, bucket_key~, source_fingerprint~) => {
      let _ = self.wal.append(
        @ledger.LedgerEventKind::ProposalAdmitted(
          hypothesis~,
          bucket_key~,
          source_fingerprint~,
        ),
        timestamp_ms~,
      )
      self.active_hypothesis = Some(hypothesis)
      self.active_bucket_key = Some(bucket_key)
      self.active_fingerprint = Some(source_fingerprint)
      self.fix_attempts = 0
      self.phase = EnginePhase::PendingCandidate(hypothesis_id~, track~)
    }
    Rejected(hypothesis_id~, violations~, bucket_key=_, source_fingerprint~) => {
      self.rejections_count += 1
      let _ = self.wal.append(
        @ledger.LedgerEventKind::ProposalRejected(
          hypothesis_id~,
          track=hypothesis.track,
          violations~,
          source_fingerprint~,
        ),
        timestamp_ms~,
      )
      self.check_stop_conditions(timestamp_ms)
    }
  }
  decision
}

///|
/// Transition an admitted or fixing candidate into the `Evaluating` phase,
/// writing an `EvalStarted` WAL record before launching external benchmarks.
pub fn ExperimentEngine::start_eval(
  self : ExperimentEngine,
  job_id? : String,
  timestamp_ms~ : Int64 = 0L,
) -> String raise EngineError {
  guard self.phase is (PendingCandidate(..) | Fixing(..)) else {
    raise EngineError::InvalidPhase(
      expected="PendingCandidate|Fixing",
      actual=self.phase.label(),
    )
  }
  guard self.active_hypothesis is Some(hyp) else {
    raise EngineError::NoActiveCandidate
  }
  if self.evals_used >= self.config.max_evals {
    raise EngineError::BudgetExhausted("evaluation budget exhausted")
  }
  self.eval_counter += 1
  let jid = match job_id {
    Some(id) if !@gate.is_blank(id) => id
    _ => "job-\{self.eval_counter}"
  }
  let attempt = self.fix_attempts + 1
  self.evals_used += 1
  let job : @ledger.InflightJob = {
    job_id: jid,
    hypothesis_id: hyp.hypothesis_id,
    track: hyp.track,
    attempt,
  }
  self.inflight_job = Some(job)
  let _ = self.wal.append(
    @ledger.LedgerEventKind::EvalStarted(
      job_id=jid,
      hypothesis_id=hyp.hypothesis_id,
      track=hyp.track,
      attempt~,
    ),
    timestamp_ms~,
  )
  self.phase = EnginePhase::Evaluating(
    job_id=jid,
    hypothesis_id=hyp.hypothesis_id,
    track=hyp.track,
  )
  jid
}

///|
/// Record a build/compile or harness runtime failure during evaluation.
/// Allows up to `config.max_fix_attempts` repairs on the same candidate before
/// reverting and counting a failure against the track.
pub fn ExperimentEngine::record_eval_failure(
  self : ExperimentEngine,
  stage : String,
  message : String,
  timestamp_ms~ : Int64 = 0L,
) -> EnginePhase raise EngineError {
  guard self.phase is Evaluating(job_id~, hypothesis_id~, track~) else {
    raise EngineError::InvalidPhase(
      expected="Evaluating",
      actual=self.phase.label(),
    )
  }
  let retryable = self.fix_attempts < self.config.max_fix_attempts &&
    self.evals_used < self.config.max_evals
  let _ = self.wal.append(
    @ledger.LedgerEventKind::EvalFailed(
      job_id~,
      hypothesis_id~,
      track~,
      stage~,
      message~,
      retryable~,
    ),
    timestamp_ms~,
  )
  self.inflight_job = None
  if retryable {
    self.fix_attempts += 1
    self.phase = EnginePhase::Fixing(
      hypothesis_id~,
      track~,
      attempts_used=self.fix_attempts,
    )
  } else {
    self.revert_active_candidate(
      hypothesis_id,
      track,
      "failed:\{stage}",
      message,
      timestamp_ms,
    )
  }
  self.phase
}

///|
/// Internal helper to revert the active candidate, record track failure/lock,
/// and check stop conditions.
fn ExperimentEngine::revert_active_candidate(
  self : ExperimentEngine,
  hypothesis_id : String,
  track : String,
  verdict_label : String,
  reason : String,
  timestamp_ms : Int64,
) -> Unit {
  self.reversions_count += 1
  let _ = self.wal.append(
    @ledger.LedgerEventKind::CandidateReverted(
      hypothesis_id~,
      track~,
      verdict_label~,
      reason~,
    ),
    timestamp_ms~,
  )
  let newly_locked = self.gate.record_track_failure(track, verdict_label)
  if newly_locked {
    let failures = match self.gate.track_status(track) {
      Some(st) => st.consecutive_failures
      None => 0
    }
    let _ = self.wal.append(
      @ledger.LedgerEventKind::TrackLocked(
        track~,
        consecutive_failures=failures,
        reason="locked after \{failures} consecutive failures (\{verdict_label})",
      ),
      timestamp_ms~,
    )
  }
  self.active_hypothesis = None
  self.active_bucket_key = None
  self.active_fingerprint = None
  self.inflight_job = None
  self.pending_completed_eval = None
  self.fix_attempts = 0
  self.check_stop_conditions(timestamp_ms)
}

///|
/// Apply a completed `@stat.MultiCaseResult` to settle an evaluation (shared by
/// normal evaluation and crash recovery settlement).
fn ExperimentEngine::settle_eval_result(
  self : ExperimentEngine,
  hypothesis_id : String,
  track : String,
  result : @stat.MultiCaseResult,
  new_bottlenecks : Array[String],
  timestamp_ms : Int64,
) -> Unit {
  self.last_eval_result = Some(result)
  self.inflight_job = None
  self.pending_completed_eval = None
  match result.verdict {
    Promote => {
      // P0-1: Enforce Hypothesis.falsification contract before promoting.
      if self.active_hypothesis is Some(hyp) {
        if hyp.falsification.expected_direction != self.config.direction {
          self.revert_active_candidate(
            hypothesis_id, track, "falsified", "hypothesis falsified: expected_direction conflicts with session direction",
            timestamp_ms,
          )
          return
        }
        if result.weighted_rel_gain < hyp.falsification.min_expected_rel_gain {
          self.revert_active_candidate(
            hypothesis_id,
            track,
            "falsified",
            "hypothesis falsified: measured weighted gain \{@stat.fmt_pct(result.weighted_rel_gain)} fell below declared min_expected_rel_gain \{@stat.fmt_pct(hyp.falsification.min_expected_rel_gain)}",
            timestamp_ms,
          )
          return
        }
      }
      // P0-3: Track chained relative gain factor so global cross-round host
      // shifts never cause a valid promotion to degrade cumulative best_metric.
      self.promotions_count += 1
      let snap_id = "best-\{self.promotions_count}"
      let prev_metric = self.best_metric.unwrap_or(result.weighted_baseline)
      let env_shift_ratio = (result.weighted_baseline - prev_metric) /
        Double::max(prev_metric.abs(), 1.0e-12)
      let step_factor = match self.config.direction {
        LowerIsBetter => Double::max(0.0, 1.0 - result.weighted_rel_gain)
        HigherIsBetter => 1.0 + result.weighted_rel_gain
      }
      self.compounded_gain_factor *= step_factor
      let new_metric = match self.baseline_metric {
        Some(base) if base.abs() > 1.0e-12 => base * self.compounded_gain_factor
        _ => result.weighted_candidate
      }
      self.best_snapshot_id = Some(snap_id)
      self.best_metric = Some(new_metric)
      self.last_env_shift_ratio = Some(env_shift_ratio)
      for c in result.cases {
        self.best_case_medians[c.case_id] = c.aba.candidate_median
      }
      if new_bottlenecks.is_empty() {
        self.gate.record_promotion(track)
      } else {
        self.gate.record_promotion(track, new_bottlenecks~)
      }
      let _ = self.wal.append(
        @ledger.LedgerEventKind::PromotionApplied(
          hypothesis_id~,
          track~,
          snapshot_id=snap_id,
          prev_metric~,
          new_metric~,
          rel_gain=result.weighted_rel_gain,
          env_shift_ratio~,
          new_bottlenecks=self.gate.top_bottlenecks.copy(),
        ),
        timestamp_ms~,
      )
      self.active_hypothesis = None
      self.active_bucket_key = None
      self.active_fingerprint = None
      self.fix_attempts = 0
      self.check_stop_conditions(timestamp_ms)
    }
    AccuracyFailed(failed_cases) => {
      let retryable = self.fix_attempts < self.config.max_fix_attempts &&
        self.evals_used < self.config.max_evals
      let msg = "accuracy failed on cases: \{failed_cases.join(", ")}"
      if retryable {
        let _ = self.wal.append(
          @ledger.LedgerEventKind::EvalFailed(
            job_id="acc-retry",
            hypothesis_id~,
            track~,
            stage="accuracy",
            message=msg,
            retryable=true,
          ),
          timestamp_ms~,
        )
        self.fix_attempts += 1
        self.phase = EnginePhase::Fixing(
          hypothesis_id~,
          track~,
          attempts_used=self.fix_attempts,
        )
      } else {
        self.revert_active_candidate(
          hypothesis_id, track, "accuracy_failed", msg, timestamp_ms,
        )
      }
    }
    DriftHalt(drifted_cases) => {
      let reason = "A-B-A drift circuit breaker tripped on: \{drifted_cases.join(", ")}"
      self.reversions_count += 1
      let _ = self.wal.append(
        @ledger.LedgerEventKind::CandidateReverted(
          hypothesis_id~,
          track~,
          verdict_label="drift_halt",
          reason~,
        ),
        timestamp_ms~,
      )
      self.halt_with(reason, timestamp_ms)
    }
    Regress(_) =>
      self.revert_active_candidate(
        hypothesis_id,
        track,
        "regress",
        result.reason,
        timestamp_ms,
      )
    NoGain =>
      self.revert_active_candidate(
        hypothesis_id,
        track,
        "no_gain",
        result.reason,
        timestamp_ms,
      )
    InsufficientEvidence(_) =>
      self.revert_active_candidate(
        hypothesis_id,
        track,
        "insufficient_evidence",
        result.reason,
        timestamp_ms,
      )
  }
}

///|
/// Submit raw A-B-A multi-case measurements for an active evaluation.
/// Enforces Validate-Before-Mutate (P0-5), strict `job_id` binding, frozen
/// protocol injection from `self.config.cases` (P0-1), and session-level
/// alpha-spending when `require_significance` is enabled.
pub fn ExperimentEngine::evaluate_aba(
  self : ExperimentEngine,
  measurements : Array[@stat.CaseMeasurement],
  job_id? : String,
  new_bottlenecks~ : Array[String] = [],
  timestamp_ms~ : Int64 = 0L,
) -> @stat.MultiCaseResult raise EngineError {
  // 1. Validate phase, strict job_id binding, and budget BEFORE any mutation!
  let (needs_start_eval, active_job_opt, hyp_id, hyp_track) : (
    Bool,
    String?,
    String,
    String,
  ) = match self.phase {
    PendingCandidate(hypothesis_id~, track~)
    | Fixing(hypothesis_id~, track~, ..) => {
      guard self.active_hypothesis is Some(_) else {
        raise EngineError::NoActiveCandidate
      }
      if self.evals_used >= self.config.max_evals {
        raise EngineError::BudgetExhausted("evaluation budget exhausted")
      }
      (true, None, hypothesis_id, track)
    }
    Evaluating(job_id=active_job, hypothesis_id~, track~) => {
      match job_id {
        Some(req_job) if !@gate.is_blank(req_job) && req_job != active_job =>
          raise EngineError::ConfigMismatch(
            "job_id mismatch: active evaluating job is '\{active_job}', got '\{req_job}'",
          )
        _ => ()
      }
      (false, Some(active_job), hypothesis_id, track)
    }
    _ =>
      raise EngineError::InvalidPhase(
        expected="PendingCandidate|Fixing|Evaluating",
        actual=self.phase.label(),
      )
  }
  // 2. P0-1: Strictly validate case IDs and inject frozen protocol fields
  //    (weight, role, max_regression_ratio) from self.config.cases.
  let spec_by_id : Map[String, CaseSpec] = Map([])
  for spec in self.config.cases {
    spec_by_id[spec.case_id] = spec
  }
  let seen : Map[String, Bool] = Map([])
  let sanitized : Array[@stat.CaseMeasurement] = Array(
    capacity=measurements.length(),
  )
  for m in measurements {
    guard spec_by_id.get(m.case_id) is Some(spec) else {
      raise EngineError::ConfigMismatch(
        "unknown case_id '\{m.case_id}' not in frozen experiment config",
      )
    }
    if seen.contains(m.case_id) {
      raise EngineError::ConfigMismatch(
        "duplicate evaluation measurements for case_id '\{m.case_id}'",
      )
    }
    seen[m.case_id] = true
    sanitized.push({
      case_id: m.case_id,
      weight: spec.weight,
      role: spec.role,
      accuracy_passed: m.accuracy_passed,
      max_regression_ratio: spec.max_regression_ratio,
      a1: m.a1,
      b: m.b,
      a2: m.a2,
    })
  }
  for spec in self.config.cases {
    if !seen.contains(spec.case_id) {
      raise EngineError::ConfigMismatch(
        "missing evaluation measurements for configured case \{spec.case_id}",
      )
    }
  }
  // 3. Pre-run multi-case statistical evaluation BEFORE mutating state or WAL.
  let step_alpha = self.next_eval_alpha()
  let effective_aba_cfg : @stat.AbaConfig = if self.config.aba.require_significance {
    { ..self.config.aba, alpha: step_alpha, }
  } else {
    self.config.aba
  }
  let result = @stat.evaluate_multi_case(sanitized, config=effective_aba_cfg) catch {
    err => raise EngineError::StatFailure(err)
  }
  // 4. All validation and statistical checks succeeded -> now commit mutations!
  let active_job = if needs_start_eval {
    match job_id {
      Some(id) => self.start_eval(job_id=id, timestamp_ms~)
      None => self.start_eval(timestamp_ms~)
    }
  } else {
    active_job_opt.unwrap()
  }
  self.alpha_spent += step_alpha
  self.stat_tests_conducted += 1
  let _ = self.wal.append(
    @ledger.LedgerEventKind::EvalCompleted(
      job_id=active_job,
      hypothesis_id=hyp_id,
      track=hyp_track,
      result~,
      new_bottlenecks=new_bottlenecks.copy(),
    ),
    timestamp_ms~,
  )
  self.settle_eval_result(
    hyp_id, hyp_track, result, new_bottlenecks, timestamp_ms,
  )
  result
}

///|
/// Abandon a pending or fixing candidate without running another evaluation.
pub fn ExperimentEngine::cancel_candidate(
  self : ExperimentEngine,
  reason : String,
  timestamp_ms~ : Int64 = 0L,
) -> Unit raise EngineError {
  guard self.phase
    is (PendingCandidate(hypothesis_id~, track~)
    | Fixing(hypothesis_id~, track~, ..)) else {
    raise EngineError::InvalidPhase(
      expected="PendingCandidate|Fixing",
      actual=self.phase.label(),
    )
  }
  let _ = self.wal.append(
    @ledger.LedgerEventKind::CandidateCancelled(hypothesis_id~, track~, reason~),
    timestamp_ms~,
  )
  self.active_hypothesis = None
  self.active_bucket_key = None
  self.active_fingerprint = None
  self.fix_attempts = 0
  self.check_stop_conditions(timestamp_ms)
}

///|
/// Verify that the WAL's genesis `SessionInit` record matches the supplied
/// `ExperimentConfig` identity and canonical JSON hash.
fn verify_wal_config(
  config : ExperimentConfig,
  entries : Array[@ledger.LedgerEntry],
) -> Unit raise EngineError {
  if entries.is_empty() {
    raise EngineError::ConfigMismatch("WAL is empty: missing SessionInit entry")
  }
  match entries[0].event {
    SessionInit(session_id~, title=_, config_json~) => {
      let expected_hash = @ledger.compute_json_hash(@json.to_json(config))
      let actual_hash = @ledger.compute_json_hash(config_json)
      if session_id != config.session_id || expected_hash != actual_hash {
        raise EngineError::ConfigMismatch(
          "WAL SessionInit config fingerprint mismatch (WAL session '\{session_id}' vs config '\{config.session_id}')",
        )
      }
    }
    _ =>
      raise EngineError::ConfigMismatch("WAL genesis entry must be SessionInit")
  }
}

///|
/// Internal helper replaying parsed WAL entries into a fresh `ExperimentEngine`
/// without triggering crash-recovery settlement or halting.
fn replay_engine_from_entries(
  config : ExperimentConfig,
  entries : Array[@ledger.LedgerEntry],
) -> ExperimentEngine {
  let gate = @gate.AdmissionGate::new(config.gate)
  let wal = @ledger.WalLedger::from_entries(entries)
  let engine : ExperimentEngine = {
    config,
    gate,
    wal,
    phase: Uninitialized,
    best_snapshot_id: None,
    baseline_metric: None,
    best_metric: None,
    compounded_gain_factor: 1.0,
    last_env_shift_ratio: None,
    best_case_medians: Map([]),
    active_hypothesis: None,
    active_bucket_key: None,
    active_fingerprint: None,
    inflight_job: None,
    pending_completed_eval: None,
    fix_attempts: 0,
    evals_used: 0,
    stat_tests_conducted: 0,
    alpha_spent: 0.0,
    promotions_count: 0,
    rejections_count: 0,
    reversions_count: 0,
    last_eval_result: None,
    eval_counter: 0,
  }
  for e in entries {
    match e.event {
      SessionInit(..) => ()
      BaselineCalibrated(
        snapshot_id~,
        weighted_metric~,
        case_medians~,
        bottlenecks~,
      ) => {
        engine.best_snapshot_id = Some(snapshot_id)
        engine.baseline_metric = Some(weighted_metric)
        engine.best_metric = Some(weighted_metric)
        for k, v in case_medians {
          engine.best_case_medians[k] = v
        }
        if !bottlenecks.is_empty() {
          engine.gate.update_bottlenecks(bottlenecks)
        }
        engine.evals_used += 1
        engine.phase = Ready
      }
      ProposalAdmitted(hypothesis~, bucket_key~, source_fingerprint~) => {
        engine.gate.replay_admitted(
          hypothesis.hypothesis_id,
          hypothesis.track,
          bucket_key,
          source_fingerprint,
        )
        engine.active_hypothesis = Some(hypothesis)
        engine.active_bucket_key = Some(bucket_key)
        engine.active_fingerprint = Some(source_fingerprint)
        engine.fix_attempts = 0
        engine.phase = PendingCandidate(
          hypothesis_id=hypothesis.hypothesis_id,
          track=hypothesis.track,
        )
      }
      ProposalRejected(..) => {
        engine.gate.replay_rejected()
        engine.rejections_count += 1
      }
      EvalStarted(job_id~, hypothesis_id~, track~, attempt~) => {
        engine.eval_counter += 1
        engine.evals_used += 1
        engine.inflight_job = Some({ job_id, hypothesis_id, track, attempt, })
        engine.pending_completed_eval = None
        engine.phase = Evaluating(job_id~, hypothesis_id~, track~)
      }
      EvalCompleted(
        job_id~,
        hypothesis_id=_,
        track=_,
        result~,
        new_bottlenecks~,
      ) => {
        let step_alpha = engine.next_eval_alpha()
        engine.alpha_spent += step_alpha
        engine.stat_tests_conducted += 1
        engine.last_eval_result = Some(result)
        engine.inflight_job = None
        engine.pending_completed_eval = Some(
          (job_id, result, new_bottlenecks.copy()),
        )
      }
      EvalFailed(
        job_id=_,
        hypothesis_id~,
        track~,
        stage=_,
        message=_,
        retryable~,
      ) => {
        engine.inflight_job = None
        engine.pending_completed_eval = None
        if retryable {
          engine.fix_attempts += 1
          engine.phase = Fixing(
            hypothesis_id~,
            track~,
            attempts_used=engine.fix_attempts,
          )
        }
      }
      PromotionApplied(
        hypothesis_id=_,
        track~,
        snapshot_id~,
        prev_metric=_,
        new_metric~,
        rel_gain~,
        env_shift_ratio~,
        new_bottlenecks~,
      ) => {
        let step_factor = match engine.config.direction {
          LowerIsBetter => Double::max(0.0, 1.0 - rel_gain)
          HigherIsBetter => 1.0 + rel_gain
        }
        engine.compounded_gain_factor *= step_factor
        engine.promotions_count += 1
        engine.best_snapshot_id = Some(snapshot_id)
        engine.best_metric = Some(new_metric)
        engine.last_env_shift_ratio = Some(env_shift_ratio)
        if engine.last_eval_result is Some(res) {
          for c in res.cases {
            engine.best_case_medians[c.case_id] = c.aba.candidate_median
          }
        }
        if new_bottlenecks.is_empty() {
          engine.gate.record_promotion(track)
        } else {
          engine.gate.record_promotion(track, new_bottlenecks~)
        }
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.fix_attempts = 0
        engine.phase = Ready
      }
      CandidateReverted(hypothesis_id=_, track~, verdict_label~, reason=_) => {
        engine.reversions_count += 1
        if verdict_label != "drift_halt" {
          let _ = engine.gate.record_track_failure(track, verdict_label)
        }
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.fix_attempts = 0
        engine.phase = Ready
      }
      CandidateCancelled(..) => {
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.fix_attempts = 0
        engine.phase = Ready
      }
      TrackLocked(..) => ()
      SessionHalted(reason~) => {
        engine.phase = Halted(reason~)
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.inflight_job = None
        engine.pending_completed_eval = None
      }
      RecoveryApplied(..) => {
        engine.inflight_job = None
        engine.pending_completed_eval = None
      }
    }
  }
  engine
}

///|
/// Load an `ExperimentEngine` from a clean JSONL WAL across CLI process
/// boundaries without treating an intentionally active `Evaluating` phase as
/// an interrupted crash.
pub fn ExperimentEngine::load_from_wal(
  config : ExperimentConfig,
  raw_jsonl : String,
) -> ExperimentEngine raise EngineError {
  config.validate()
  let report = @ledger.parse_jsonl(raw_jsonl, tolerate_torn_tail=false) catch {
    err => raise EngineError::WalFailure(err)
  }
  verify_wal_config(config, report.entries)
  replay_engine_from_entries(config, report.entries)
}

///|
/// Reconstruct an `ExperimentEngine` from a JSONL WAL string (tolerating a torn
/// final line from an abrupt crash) and automatically apply crash recovery.
pub fn ExperimentEngine::recover_from_wal(
  config : ExperimentConfig,
  raw_jsonl : String,
  timestamp_ms~ : Int64 = 0L,
) -> (ExperimentEngine, RecoveryOutcome) raise EngineError {
  config.validate()
  let report = @ledger.parse_jsonl(raw_jsonl, tolerate_torn_tail=true) catch {
    err => raise EngineError::WalFailure(err)
  }
  verify_wal_config(config, report.entries)
  let engine = replay_engine_from_entries(config, report.entries)
  // Resolve crash boundary states cleanly:
  // Case 1: EvalCompleted was persisted, but process crashed before Promotion/Revert settled.
  if engine.pending_completed_eval is Some((job_id, result, pending_bn)) &&
    engine.active_hypothesis is Some(hyp) {
    let prev_promos = engine.promotions_count
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted EvalCompleted without re-running benchmark",
      ),
      timestamp_ms~,
    )
    engine.settle_eval_result(
      hyp.hypothesis_id,
      hyp.track,
      result,
      pending_bn,
      timestamp_ms,
    )
    let verdict_s = match result.verdict {
      Promote =>
        if engine.promotions_count > prev_promos {
          "promoted"
        } else {
          "falsified"
        }
      NoGain => "no_gain"
      Regress(_) => "regress"
      DriftHalt(_) => "drift_halt"
      AccuracyFailed(_) => "accuracy_failed"
      InsufficientEvidence(_) => "insufficient_evidence"
    }
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(job_id~, verdict=verdict_s),
    )
  }
  // Case 2: EvalStarted had no EvalCompleted -> interrupted inflight job; halt safely to avoid duplicate submission.
  if engine.inflight_job is Some(job) {
    let reason = "interrupted inflight evaluation \{job.job_id} (\{job.hypothesis_id}); halted to prevent duplicate benchmark execution"
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job.job_id),
        action="halted interrupted inflight job",
      ),
      timestamp_ms~,
    )
    engine.halt_with(reason, timestamp_ms)
    return (
      engine,
      RecoveryOutcome::HaltedInterruptedEval(job_id=job.job_id, reason~),
    )
  }
  // Case 3: Torn partial JSON line at EOF was safely discarded.
  if report.truncated_tail_line is Some(discarded) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=None,
        action="discarded torn tail WAL record",
      ),
      timestamp_ms~,
    )
    return (
      engine,
      RecoveryOutcome::TruncatedTornTail(discarded_line=discarded),
    )
  }
  (engine, RecoveryOutcome::Clean)
}
