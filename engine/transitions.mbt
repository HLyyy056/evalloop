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
  self.pending_completed_abba = None
  self.pending_completed_paired_binary = None
  self.pending_completed_multi_objective = None
  self.pending_pareto_entry = None
  self.pending_pareto_sync = None
  self.awaiting_confirmation = false
  self.pending_holdout_promotion = None
  self.pending_holdout_settlement = None
  self.holdout_retests_used = 0
  self.last_mechanism_failure = None
}

///|
/// Internal helper checking stopping criteria (goal metric, normalized goal
/// under host shift, eval budget, proposal budget, or track exhaustion) after
/// returning to `Ready`.
fn ExperimentEngine::check_stop_conditions(
  self : ExperimentEngine,
  timestamp_ms : Int64,
) -> Unit {
  if self.best_snapshot_feasible &&
    self.best_metric is Some(best) &&
    self.config.goal_reached(best) {
    let raw_reached = match self.last_raw_best_metric {
      Some(raw) => self.config.goal_reached(raw)
      None => true
    }
    let shifted = match self.last_env_shift_ratio {
      Some(s) => s.abs() > self.config.aba.max_drift_ratio
      None => false
    }
    if !raw_reached || shifted {
      let raw_v = self.last_raw_best_metric.unwrap_or(best)
      let shift_s = match self.last_env_shift_ratio {
        Some(s) => @stat.fmt_pct(s)
        None => "0.00%"
      }
      self.halt_with(
        "goal reached (normalized): effective metric \{@stat.fmt_fixed(best, 3)} satisfied target under host shift \{shift_s} (raw \{@stat.fmt_fixed(raw_v, 3)}); run confirmation in baseline environment",
        timestamp_ms,
      )
    } else {
      self.halt_with(
        "goal reached: weighted metric \{@stat.fmt_fixed(best, 3)} satisfied target",
        timestamp_ms,
      )
    }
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
  environment? : @ledger.EnvironmentFingerprint,
  artifact_digest? : @ledger.ArtifactDigest,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  timestamp_ms~ : Int64 = 0L,
) -> Double raise EngineError {
  guard self.phase is Uninitialized else {
    raise EngineError::InvalidPhase(
      expected="Uninitialized",
      actual=self.phase.label(),
    )
  }
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  validate_optional_artifact_digest(
    artifact_digest,
    snapshot_id,
    self.config.requires_artifact_digests(),
    "calibrate_baseline",
  )
  let warmup = self.config.aba.effective_warmup_drop()
  // Pre-validate & compute optional multi-objective baseline Pareto entry BEFORE mutating state or WAL.
  // When `config.metrics` is configured, calibrate baseline strictly from the anchor Objective metric
  // (never aggregating across heterogeneous units like ratio, ms, s, usd).
  let (
    weighted,
    medians,
    baseline_pareto_opt,
    base_feasible_opt,
    base_con_vals,
    base_con_statuses,
  ) : (
    Double,
    Map[String, Double],
    @stat.ParetoEntry?,
    Bool?,
    Map[String, Double],
    Map[String, @stat.ConstraintStatus],
  ) = match self.config.metrics {
    Some(ms) => {
      let m_medians : Map[String, Double] = Map([])
      let obj_vals : Map[String, Double] = Map([])
      let con_vals : Map[String, Double] = Map([])
      let con_statuses : Map[String, @stat.ConstraintStatus] = Map([])
      let mut anchor_id : String? = None
      let mut is_feasible = true
      for m in ms {
        match case_samples.get(m.metric_id) {
          None =>
            raise EngineError::ConfigMismatch(
              "missing baseline samples for configured metric '\{m.metric_id}'",
            )
          Some(samples) => {
            let is_scalar_det = match m.role {
              HardConstraint(..) =>
                match m.effective_constraint_stat() {
                  Max | Min | Sum => true
                  _ => false
                }
              _ => false
            }
            match m.role {
              Objective => {
                let trimmed = @stat.drop_warmup(samples, warmup) catch {
                  err => raise EngineError::StatFailure(err)
                }
                let summary = @stat.summarize(trimmed) catch {
                  err => raise EngineError::StatFailure(err)
                }
                if anchor_id is None {
                  anchor_id = Some(m.metric_id)
                }
                obj_vals[m.metric_id] = summary.median
                m_medians[m.metric_id] = summary.median
              }
              HardConstraint(limit~) => {
                let eff_stat = m.effective_constraint_stat()
                let seed = @stat.derive_seed(
                  self.config.aba.seed,
                  "mo-base-hard:" + m.metric_id,
                )
                let confidence = 1.0 - self.config.aba.alpha
                let (c_status, ci) = if m.modality is Some(DeterministicScalar) {
                  // Explicit DeterministicScalar hard constraints bypass warmup_drop across all phases.
                  @stat.evaluate_hard_constraint(
                    samples,
                    m.direction,
                    limit,
                    stat=eff_stat,
                    resamples=self.config.aba.bootstrap_resamples,
                    confidence~,
                    seed~,
                  ) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                } else if m.modality is None && warmup > 0 && is_scalar_det {
                  // Fail closed when an untagged Max|Min|Sum hard constraint produces different
                  // feasibility verdicts with vs without warmup trimming.
                  if samples.length() <= warmup {
                    raise EngineError::ConfigMismatch(
                      "ambiguous baseline calibration for HardConstraint metric '\{m.metric_id}' (\{eff_stat.label()}) under warmup_drop=\{warmup}: only \{samples.length()} sample(s) supplied; declare explicit MetricSpec.modality=DeterministicScalar or set aba.warmup_drop=0",
                    )
                  }
                  let full_res = @stat.evaluate_hard_constraint(
                    samples,
                    m.direction,
                    limit,
                    stat=eff_stat,
                    resamples=self.config.aba.bootstrap_resamples,
                    confidence~,
                    seed~,
                  ) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                  let trimmed = @stat.drop_warmup(samples, warmup) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                  let trim_res = @stat.evaluate_hard_constraint(
                    trimmed,
                    m.direction,
                    limit,
                    stat=eff_stat,
                    resamples=self.config.aba.bootstrap_resamples,
                    confidence~,
                    seed~,
                  ) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                  if full_res.0 != trim_res.0 {
                    let st_label = (st : @stat.ConstraintStatus) => {
                      match st {
                        Satisfied => "Satisfied"
                        Violated => "Violated"
                        Uncertain => "Uncertain"
                        NotApplicable => "NotApplicable"
                      }
                    }
                    raise EngineError::ConfigMismatch(
                      "ambiguous baseline calibration for HardConstraint metric '\{m.metric_id}' (\{eff_stat.label()}) under warmup_drop=\{warmup}: full samples yield \{st_label(full_res.0)} (\{full_res.1.point}) while warmup-trimmed samples yield \{st_label(trim_res.0)} (\{trim_res.1.point}); declare explicit MetricSpec.modality (DeterministicScalar | ContinuousAba) or set aba.warmup_drop=0",
                    )
                  }
                  if samples.length() - warmup <
                    self.config.aba.effective_min_samples() {
                    full_res
                  } else {
                    trim_res
                  }
                } else {
                  let trimmed = @stat.drop_warmup(samples, warmup) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                  @stat.evaluate_hard_constraint(
                    trimmed,
                    m.direction,
                    limit,
                    stat=eff_stat,
                    resamples=self.config.aba.bootstrap_resamples,
                    confidence~,
                    seed~,
                  ) catch {
                    err => raise EngineError::StatFailure(err)
                  }
                }
                con_vals[m.metric_id] = ci.point
                con_statuses[m.metric_id] = c_status
                m_medians[m.metric_id] = ci.point
                if !(c_status is Satisfied) {
                  is_feasible = false
                }
              }
              GuardConstraint(..) => {
                let trimmed = @stat.drop_warmup(samples, warmup) catch {
                  err => raise EngineError::StatFailure(err)
                }
                let summary = @stat.summarize(trimmed) catch {
                  err => raise EngineError::StatFailure(err)
                }
                con_vals[m.metric_id] = summary.median
                m_medians[m.metric_id] = summary.median
              }
            }
          }
        }
      }
      let anchor_val = match anchor_id {
        Some(id) => obj_vals[id]
        None =>
          raise EngineError::ConfigMismatch(
            "ExperimentConfig.metrics requires at least one Objective metric",
          )
      }
      let pareto_opt : @stat.ParetoEntry? = if is_feasible {
        Some({
          snapshot_id,
          hypothesis_id: "baseline",
          track: "baseline",
          objective_values: obj_vals,
          constraint_values: con_vals.copy(),
          added_seq: (self.wal.length() + 1).to_int64(),
        })
      } else {
        None
      }
      (
        anchor_val,
        m_medians,
        pareto_opt,
        Some(is_feasible),
        con_vals,
        con_statuses,
      )
    }
    None => {
      let c_medians : Map[String, Double] = Map([])
      let weight_value_pairs : Array[(Double, Double)] = []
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
            c_medians[c.case_id] = summary.median
            weight_value_pairs.push((c.weight, summary.median))
          }
        }
      }
      let w = @stat.aggregate_weighted(
        weight_value_pairs,
        self.config.effective_scoring_mode(),
      ) catch {
        err => raise EngineError::StatFailure(err)
      }
      (w, c_medians, None, None, Map([]), Map([]))
    }
  }
  if environment is Some(env) {
    if @gate.is_blank(env.hardware) || @gate.is_blank(env.toolchain) {
      raise EngineError::ConfigMismatch(
        "environment fingerprint requires non-blank hardware and toolchain",
      )
    }
    let env_digest = env.digest()
    self.baseline_environment = Some(env)
    let _ = self.wal.append(
      @ledger.LedgerEventKind::EnvironmentBound(
        fingerprint=env,
        digest=env_digest,
      ),
      timestamp_ms~,
    )
  }
  self.initial_baseline_snapshot_id = Some(snapshot_id)
  self.best_snapshot_id = Some(snapshot_id)
  self.snapshot_hypothesis_ids[snapshot_id] = snapshot_id
  if artifact_digest is Some(ad) {
    self.snapshot_artifact_digests[snapshot_id] = ad
  }
  self.baseline_metric = Some(weighted)
  self.best_metric = Some(weighted)
  self.last_raw_best_metric = Some(weighted)
  self.baseline_feasible = base_feasible_opt
  self.best_snapshot_feasible = base_feasible_opt.unwrap_or(true)
  for k, v in base_con_vals {
    self.baseline_constraint_values[k] = v
  }
  for k, st in base_con_statuses {
    self.baseline_constraint_statuses[k] = st
  }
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
      baseline_feasible=base_feasible_opt,
      baseline_constraint_statuses=if self.config.metrics is Some(_) {
        Some(base_con_statuses)
      } else {
        None
      },
      artifact_digest~,
    ),
    timestamp_ms~,
  )
  if baseline_pareto_opt is Some(base_pe) {
    let entry : @stat.ParetoEntry = {
      ..base_pe,
      added_seq: (self.wal.length() + 1).to_int64(),
    }
    self.pareto_frontier = [entry]
    let _ = self.wal.append(
      @ledger.LedgerEventKind::ParetoFrontierUpdated(
        hypothesis_id="baseline",
        track="baseline",
        snapshot_id~,
        entry~,
        pruned_snapshot_ids=[],
        is_tradeoff=false,
        artifact_digest~,
      ),
      timestamp_ms~,
    )
  }
  self.check_stop_conditions(timestamp_ms)
  weighted
}

///|
/// Submit a structured hypothesis through the `AdmissionGate`.
/// Valid only in `Ready` phase.
pub fn ExperimentEngine::propose(
  self : ExperimentEngine,
  hypothesis : @gate.Hypothesis,
  artifact_digest? : @ledger.ArtifactDigest,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  timestamp_ms~ : Int64 = 0L,
) -> @gate.AdmissionDecision raise EngineError {
  guard self.phase is Ready else {
    raise EngineError::InvalidPhase(expected="Ready", actual=self.phase.label())
  }
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  validate_optional_artifact_digest(
    artifact_digest,
    hypothesis.hypothesis_id,
    self.config.requires_artifact_digests(),
    "propose",
  )
  if artifact_digest is Some(ad) {
    if self.hypothesis_artifact_digests.get(hypothesis.hypothesis_id)
      is Some(prev_d) &&
      prev_d.content_sha256 != ad.content_sha256 {
      raise EngineError::ConfigMismatch(
        "hypothesis '\{hypothesis.hypothesis_id}' already bound to artifact digest '\{prev_d.content_sha256}'; refusing replacement digest '\{ad.content_sha256}'",
      )
    }
  }
  // Enforce declared multi-objective target_metric before mutating gate budgets.
  if self.config.metrics is Some(ms) {
    let mut found = false
    let ids : Array[String] = []
    for m in ms {
      ids.push(m.metric_id)
      if m.metric_id == hypothesis.target_metric {
        found = true
      }
    }
    if !found {
      raise EngineError::ConfigMismatch(
        "multi-objective hypothesis target_metric '\{hypothesis.target_metric}' is not declared in ExperimentConfig.metrics (configured: [\{ids.join(", ")}])",
      )
    }
  }
  // Validate optional expected_mechanism case IDs against frozen suite before mutating gate budgets.
  if hypothesis.expected_mechanism is Some(mc) {
    let known : Map[String, Bool] = Map([])
    for spec in self.config.cases {
      known[spec.case_id] = true
    }
    for cid in mc.hit_cases {
      if !known.contains(cid) {
        raise EngineError::ConfigMismatch(
          "expected_mechanism.hit_cases references unknown case_id '\{cid}'",
        )
      }
    }
    for cid in mc.forbid_cases {
      if !known.contains(cid) {
        raise EngineError::ConfigMismatch(
          "expected_mechanism.forbid_cases references unknown case_id '\{cid}'",
        )
      }
    }
  }
  let decision = self.gate.submit(hypothesis)
  match decision {
    Admitted(hypothesis_id~, track~, bucket_key~, source_fingerprint~) => {
      if artifact_digest is Some(ad) {
        self.hypothesis_artifact_digests[hypothesis_id] = ad
      }
      let _ = self.wal.append(
        @ledger.LedgerEventKind::ProposalAdmitted(
          hypothesis~,
          bucket_key~,
          source_fingerprint~,
          artifact_digest~,
        ),
        timestamp_ms~,
      )
      self.active_hypothesis = Some(hypothesis)
      self.active_bucket_key = Some(bucket_key)
      self.active_fingerprint = Some(source_fingerprint)
      self.fix_attempts = 0
      self.awaiting_confirmation = false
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
/// Transition an admitted, fixing, or confirmation-pending candidate into the
/// `Evaluating` phase, writing an `EvalStarted` WAL record before launching
/// external benchmarks.
pub fn ExperimentEngine::start_eval(
  self : ExperimentEngine,
  job_id? : String,
  timestamp_ms~ : Int64 = 0L,
) -> String raise EngineError {
  guard self.phase
    is (PendingCandidate(..) | Fixing(..) | AwaitingConfirmation(..)) else {
    raise EngineError::InvalidPhase(
      expected="PendingCandidate|Fixing|AwaitingConfirmation",
      actual=self.phase.label(),
    )
  }
  guard self.active_hypothesis is Some(hyp) else {
    raise EngineError::NoActiveCandidate
  }
  if self.evals_used >= self.config.max_evals {
    raise EngineError::BudgetExhausted("evaluation budget exhausted")
  }
  let jid = match job_id {
    Some(id) if !@gate.is_blank(id) => {
      if self.completed_job_ids.contains(id) {
        raise EngineError::ConfigMismatch(
          "job_id '\{id}' has already been settled; independent re-evaluation requires a fresh unique job_id",
        )
      }
      self.eval_counter += 1
      id
    }
    _ => {
      self.eval_counter += 1
      let mut cand = "job-\{self.eval_counter}"
      let mut suffix = 1
      while self.completed_job_ids.contains(cand) {
        cand = "job-\{self.eval_counter}-\{suffix}"
        suffix += 1
      }
      cand
    }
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
  job_id? : String,
  timestamp_ms~ : Int64 = 0L,
) -> EnginePhase raise EngineError {
  guard self.phase is Evaluating(job_id=active_job, hypothesis_id~, track~) else {
    raise EngineError::InvalidPhase(
      expected="Evaluating",
      actual=self.phase.label(),
    )
  }
  match job_id {
    Some(req_job) if !@gate.is_blank(req_job) && req_job == active_job => ()
    Some(req_job) =>
      raise EngineError::ConfigMismatch(
        "job_id mismatch on record_eval_failure: active evaluating job is '\{active_job}', got '\{req_job}'",
      )
    None =>
      raise EngineError::ConfigMismatch(
        "job_id is required on record_eval_failure while in Evaluating phase (active job is '\{active_job}')",
      )
  }
  let retryable = self.fix_attempts < self.config.max_fix_attempts &&
    self.evals_used < self.config.max_evals
  self.completed_job_ids[active_job] = true
  let _ = self.wal.append(
    @ledger.LedgerEventKind::EvalFailed(
      job_id=active_job,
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
  self.pending_completed_abba = None
  self.pending_completed_paired_binary = None
  self.pending_completed_multi_objective = None
  self.pending_pareto_entry = None
  self.pending_pareto_sync = None
  self.fix_attempts = 0
  self.awaiting_confirmation = false
  self.pending_holdout_promotion = None
  self.pending_holdout_settlement = None
  self.holdout_retests_used = 0
  self.last_mechanism_failure = None
  self.check_stop_conditions(timestamp_ms)
}

///|
/// Apply a verified promotion (called immediately from `settle_unified` when
/// Holdout is disabled, or from `evaluate_holdout` upon `HoldoutVerdict::Pass`).
fn ExperimentEngine::apply_promotion(
  self : ExperimentEngine,
  hypothesis_id : String,
  track : String,
  weighted_baseline : Double,
  weighted_candidate : Double,
  weighted_rel_gain : Double,
  case_medians : Array[(String, Double)],
  new_bottlenecks : Array[String],
  timestamp_ms : Int64,
) -> String {
  self.promotions_count += 1
  let snap_id = "best-\{self.promotions_count}"
  let prev_metric = self.best_metric.unwrap_or(weighted_baseline)
  let env_shift_ratio = (weighted_baseline - prev_metric) /
    Double::max(prev_metric.abs(), 1.0e-12)
  let step_factor = match self.config.direction {
    LowerIsBetter => Double::max(0.0, 1.0 - weighted_rel_gain)
    HigherIsBetter => 1.0 + weighted_rel_gain
  }
  match self.config.effective_comparison_mode() {
    ChainedBest => self.compounded_gain_factor *= step_factor
    FixedBaseline => self.compounded_gain_factor = step_factor
  }
  let new_metric = match self.baseline_metric {
    Some(base) if base.abs() > 1.0e-12 => base * self.compounded_gain_factor
    _ => weighted_candidate
  }
  self.best_snapshot_id = Some(snap_id)
  self.best_metric = Some(new_metric)
  self.last_raw_best_metric = Some(weighted_candidate)
  self.last_env_shift_ratio = Some(env_shift_ratio)
  for pair in case_medians {
    self.best_case_medians[pair.0] = pair.1
  }
  if new_bottlenecks.is_empty() {
    self.gate.record_promotion(track)
  } else {
    self.gate.record_promotion(track, new_bottlenecks~)
  }
  let promoted_digest = self.hypothesis_artifact_digests.get(hypothesis_id)
  self.snapshot_hypothesis_ids[snap_id] = hypothesis_id
  if promoted_digest is Some(ad) {
    self.snapshot_artifact_digests[snap_id] = ad
  }
  let _ = self.wal.append(
    @ledger.LedgerEventKind::PromotionApplied(
      hypothesis_id~,
      track~,
      snapshot_id=snap_id,
      prev_metric~,
      new_metric~,
      raw_metric=weighted_candidate,
      rel_gain=weighted_rel_gain,
      env_shift_ratio~,
      new_bottlenecks=self.gate.top_bottlenecks.copy(),
      artifact_digest=promoted_digest,
    ),
    timestamp_ms~,
  )
  if self.config.metrics is Some(specs) && self.pending_pareto_entry is Some(pe) {
    let entry : @stat.ParetoEntry = {
      ..pe,
      snapshot_id: snap_id,
      added_seq: (self.wal.length() + 1).to_int64(),
    }
    let (next_frontier, upd_kind) = @stat.update_pareto_frontier(
      self.pareto_frontier,
      entry,
      specs,
    )
    match upd_kind {
      DominatedByFrontier(_) => ()
      AddedNonDominated | DominatedAndPruned(_) => {
        let pruned : Array[String] = match upd_kind {
          DominatedAndPruned(ids) => ids
          _ => []
        }
        self.pareto_frontier = next_frontier
        let _ = self.wal.append(
          @ledger.LedgerEventKind::ParetoFrontierUpdated(
            hypothesis_id~,
            track~,
            snapshot_id=snap_id,
            entry~,
            pruned_snapshot_ids=pruned,
            is_tradeoff=false,
            artifact_digest=promoted_digest,
          ),
          timestamp_ms~,
        )
      }
    }
  }
  self.best_snapshot_feasible = true
  self.active_hypothesis = None
  self.active_bucket_key = None
  self.active_fingerprint = None
  self.inflight_job = None
  self.pending_completed_eval = None
  self.pending_completed_abba = None
  self.pending_completed_paired_binary = None
  self.pending_completed_multi_objective = None
  self.pending_pareto_entry = None
  self.pending_pareto_sync = None
  self.fix_attempts = 0
  self.awaiting_confirmation = false
  self.pending_holdout_promotion = None
  self.pending_holdout_settlement = None
  self.holdout_retests_used = 0
  self.last_mechanism_failure = None
  self.check_stop_conditions(timestamp_ms)
  snap_id
}

///|
/// Validate optional `baseline_snapshot_id` against the expected reference
/// snapshot (`best_snapshot_id` in `ChainedBest`, `initial_baseline_snapshot_id`
/// in `FixedBaseline`) BEFORE mutating state, WAL, retries, or budget.
fn ExperimentEngine::validate_baseline_snapshot_id(
  self : ExperimentEngine,
  baseline_snapshot_id : String?,
) -> Unit raise EngineError {
  let expected = self.expected_baseline_snapshot_id()
  let mode_lbl = match self.config.effective_comparison_mode() {
    ChainedBest => "ChainedBest"
    FixedBaseline => "FixedBaseline"
  }
  match baseline_snapshot_id {
    Some(provided) => {
      if @gate.is_blank(provided) {
        raise EngineError::ConfigMismatch(
          "baseline_snapshot_id must be non-empty when provided",
        )
      }
      if expected is Some(exp) && provided != exp {
        raise EngineError::ConfigMismatch(
          "stale or mismatched baseline_snapshot_id '\{provided}': session requires '\{exp}' under \{mode_lbl} mode",
        )
      }
    }
    None =>
      if self.config.requires_baseline_snapshot_id() {
        let exp_lbl = expected.unwrap_or("<uncalibrated>")
        raise EngineError::ConfigMismatch(
          "baseline_snapshot_id is required by session config (expected '\{exp_lbl}' under \{mode_lbl} mode)",
        )
      }
  }
}

///|
/// Validate an optional `ArtifactDigest` supplied at calibration or proposal time.
fn validate_optional_artifact_digest(
  artifact_digest : @ledger.ArtifactDigest?,
  expected_id : String,
  required : Bool,
  stage : String,
) -> Unit raise EngineError {
  match artifact_digest {
    Some(ad) => {
      if @gate.is_blank(ad.artifact_id) || @gate.is_blank(ad.content_sha256) {
        raise EngineError::ConfigMismatch(
          "artifact_digest on \{stage} requires non-empty artifact_id and content_sha256",
        )
      }
      if ad.artifact_id != expected_id {
        raise EngineError::ConfigMismatch(
          "artifact_digest.artifact_id '\{ad.artifact_id}' on \{stage} must match '\{expected_id}'",
        )
      }
    }
    None =>
      if required {
        raise EngineError::ConfigMismatch(
          "artifact_digest is required on \{stage} for '\{expected_id}' because config.require_artifact_digests is true",
        )
      }
  }
}

///|
/// Validate optional live `dataset_sha256` and `evaluator_sha256` against the
/// WAL-bound `SessionProvenance` BEFORE mutating state, WAL, or budget.
fn ExperimentEngine::validate_eval_provenance_hashes(
  self : ExperimentEngine,
  dataset_sha256 : String?,
  evaluator_sha256 : String?,
) -> Unit raise EngineError {
  if dataset_sha256 is Some(got) {
    if @gate.is_blank(got) {
      raise EngineError::ConfigMismatch(
        "dataset_sha256 must be non-empty when provided",
      )
    }
    match self.config.provenance {
      Some(p) =>
        if got != p.dataset_sha256 {
          raise EngineError::ConfigMismatch(
            "dataset_sha256 mismatch during live session: WAL binds '\{p.dataset_sha256}' ('\{p.dataset_id}'), got '\{got}'",
          )
        }
      None =>
        raise EngineError::ConfigMismatch(
          "dataset_sha256 supplied, but session config has no bound SessionProvenance",
        )
    }
  }
  if evaluator_sha256 is Some(got) {
    if @gate.is_blank(got) {
      raise EngineError::ConfigMismatch(
        "evaluator_sha256 must be non-empty when provided",
      )
    }
    match self.config.provenance {
      Some(p) =>
        if got != p.evaluator_sha256 {
          raise EngineError::ConfigMismatch(
            "evaluator_sha256 mismatch during live session: WAL binds '\{p.evaluator_sha256}' ('\{p.evaluator_id}'), got '\{got}'",
          )
        }
      None =>
        raise EngineError::ConfigMismatch(
          "evaluator_sha256 supplied, but session config has no bound SessionProvenance",
        )
    }
  }
}

///|
/// Validate optional `baseline_artifact_sha256` and `candidate_artifact_sha256`
/// against WAL-bound artifact digests BEFORE mutating state, WAL, or budget.
fn ExperimentEngine::validate_eval_artifact_digests(
  self : ExperimentEngine,
  hyp_id : String,
  baseline_artifact_sha256 : String?,
  candidate_artifact_sha256 : String?,
) -> Unit raise EngineError {
  let req = self.config.requires_artifact_digests()
  if req || baseline_artifact_sha256 is Some(_) {
    let ref_snap = match self.expected_baseline_snapshot_id() {
      Some(s) => s
      None =>
        raise EngineError::ConfigMismatch(
          "cannot verify baseline_artifact_sha256 before baseline calibration",
        )
    }
    let expected_bd = match self.snapshot_artifact_digests.get(ref_snap) {
      Some(d) => d
      None =>
        raise EngineError::ConfigMismatch(
          "reference snapshot '\{ref_snap}' has no WAL-bound artifact_digest",
        )
    }
    match baseline_artifact_sha256 {
      None =>
        raise EngineError::ConfigMismatch(
          "baseline_artifact_sha256 is required by config.require_artifact_digests (expected '\{expected_bd.content_sha256}' for snapshot '\{ref_snap}')",
        )
      Some(got) => {
        if @gate.is_blank(got) {
          raise EngineError::ConfigMismatch(
            "baseline_artifact_sha256 must be non-empty when provided",
          )
        }
        if got != expected_bd.content_sha256 {
          raise EngineError::ConfigMismatch(
            "baseline_artifact_sha256 mismatch for reference snapshot '\{ref_snap}' ('\{expected_bd.artifact_id}'): expected '\{expected_bd.content_sha256}', got '\{got}'",
          )
        }
      }
    }
  }
  if req || candidate_artifact_sha256 is Some(_) {
    let expected_cd = match self.hypothesis_artifact_digests.get(hyp_id) {
      Some(d) => d
      None =>
        raise EngineError::ConfigMismatch(
          "active candidate '\{hyp_id}' has no WAL-bound artifact_digest",
        )
    }
    match candidate_artifact_sha256 {
      None =>
        raise EngineError::ConfigMismatch(
          "candidate_artifact_sha256 is required by config.require_artifact_digests (expected '\{expected_cd.content_sha256}' for candidate '\{hyp_id}')",
        )
      Some(got) => {
        if @gate.is_blank(got) {
          raise EngineError::ConfigMismatch(
            "candidate_artifact_sha256 must be non-empty when provided",
          )
        }
        if got != expected_cd.content_sha256 {
          raise EngineError::ConfigMismatch(
            "candidate_artifact_sha256 mismatch for active candidate '\{hyp_id}': expected '\{expected_cd.content_sha256}', got '\{got}'",
          )
        }
      }
    }
  }
}

///|
/// Independently audit WAL hash-chain integrity, `SessionProvenance`, and
/// every WAL-bound baseline/promoted/pending `ArtifactDigest` against external
/// hashes supplied on a potentially different host or machine.
pub fn ExperimentEngine::verify_provenance(
  self : ExperimentEngine,
  expected_dataset_sha256? : String,
  expected_evaluator_sha256? : String,
  expected_provenance? : @ledger.SessionProvenance,
  supplied_artifacts~ : Map[String, String] = Map([]),
  require_active_artifacts~ : Bool = false,
) -> @ledger.ProvenanceCheckResult {
  let wal_ok = @ledger.verify_integrity(self.wal.entries)
  let mismatches : Array[String] = []
  let missing_artifacts : Array[String] = []
  let mut provenance_matched = true
  match expected_provenance {
    Some(exp_p) =>
      match self.config.provenance {
        None => {
          provenance_matched = false
          mismatches.push(
            "session WAL has no bound SessionProvenance, but caller expected dataset='\{exp_p.dataset_id}' evaluator='\{exp_p.evaluator_id}'",
          )
        }
        Some(actual_p) => {
          let diffs = @ledger.SessionProvenance::diff_fields(exp_p, actual_p)
          if !diffs.is_empty() {
            provenance_matched = false
            for d in diffs {
              mismatches.push("provenance mismatch: \{d}")
            }
          }
        }
      }
    None => ()
  }
  if expected_dataset_sha256 is Some(exp_ds) {
    match self.config.provenance {
      None => {
        provenance_matched = false
        mismatches.push(
          "session WAL has no bound SessionProvenance for dataset_sha256 check",
        )
      }
      Some(actual_p) =>
        if actual_p.dataset_sha256 != exp_ds {
          provenance_matched = false
          mismatches.push(
            "dataset_sha256 mismatch: WAL has '\{actual_p.dataset_sha256}', caller supplied '\{exp_ds}'",
          )
        }
    }
  }
  if expected_evaluator_sha256 is Some(exp_ev) {
    match self.config.provenance {
      None => {
        provenance_matched = false
        mismatches.push(
          "session WAL has no bound SessionProvenance for evaluator_sha256 check",
        )
      }
      Some(actual_p) =>
        if actual_p.evaluator_sha256 != exp_ev {
          provenance_matched = false
          mismatches.push(
            "evaluator_sha256 mismatch: WAL has '\{actual_p.evaluator_sha256}', caller supplied '\{exp_ev}'",
          )
        }
    }
  }
  // Build lookup by artifact_id across both snapshots and hypotheses
  let digest_by_artifact_id : Map[String, @ledger.ArtifactDigest] = Map([])
  for _, d in self.hypothesis_artifact_digests {
    digest_by_artifact_id[d.artifact_id] = d
  }
  for _, d in self.snapshot_artifact_digests {
    digest_by_artifact_id[d.artifact_id] = d
  }
  // Verify every supplied artifact digest against WAL-bound digests
  let supplied_keys : Array[String] = []
  for k, _ in supplied_artifacts {
    supplied_keys.push(k)
  }
  supplied_keys.sort_by(String::lexical_compare)
  for k in supplied_keys {
    let got_sha = supplied_artifacts.get(k).unwrap_or("")
    match self.snapshot_artifact_digests.get(k) {
      Some(d) =>
        if got_sha != d.content_sha256 {
          mismatches.push(
            "snapshot '\{k}' ('\{d.artifact_id}') content_sha256 mismatch: WAL has '\{d.content_sha256}', supplied '\{got_sha}'",
          )
        }
      None =>
        match digest_by_artifact_id.get(k) {
          Some(d) =>
            if got_sha != d.content_sha256 {
              mismatches.push(
                "artifact '\{k}' content_sha256 mismatch: WAL has '\{d.content_sha256}', supplied '\{got_sha}'",
              )
            }
          None => ()
        }
    }
  }
  let active_cand_digest : @ledger.ArtifactDigest? = match self.phase {
    PendingCandidate(hypothesis_id~, ..)
    | Evaluating(hypothesis_id~, ..)
    | Fixing(hypothesis_id~, ..)
    | AwaitingConfirmation(hypothesis_id~, ..)
    | AwaitingHoldout(hypothesis_id~, ..) =>
      self.hypothesis_artifact_digests.get(hypothesis_id)
    _ => None
  }
  if require_active_artifacts {
    let req_snaps : Array[String] = []
    if self.initial_baseline_snapshot_id is Some(s) {
      req_snaps.push(s)
    }
    if self.best_snapshot_id is Some(s) && !req_snaps.contains(s) {
      req_snaps.push(s)
    }
    if self.expected_baseline_snapshot_id() is Some(s) && !req_snaps.contains(s) {
      req_snaps.push(s)
    }
    for snap_id in req_snaps {
      match self.snapshot_artifact_digests.get(snap_id) {
        None =>
          if self.config.requires_artifact_digests() {
            missing_artifacts.push(
              "snapshot '\{snap_id}' has no WAL-bound artifact_digest",
            )
          }
        Some(d) => {
          let got_opt = match supplied_artifacts.get(snap_id) {
            Some(v) => Some(v)
            None => supplied_artifacts.get(d.artifact_id)
          }
          match got_opt {
            None =>
              missing_artifacts.push(
                "missing active snapshot artifact '\{snap_id}' ('\{d.artifact_id}')",
              )
            Some(got_sha) =>
              if got_sha != d.content_sha256 {
                let msg = "active snapshot '\{snap_id}' ('\{d.artifact_id}') content_sha256 mismatch: WAL has '\{d.content_sha256}', supplied '\{got_sha}'"
                if !mismatches.contains(msg) {
                  mismatches.push(msg)
                }
              }
          }
        }
      }
    }
    match self.phase {
      PendingCandidate(hypothesis_id~, ..)
      | Evaluating(hypothesis_id~, ..)
      | Fixing(hypothesis_id~, ..)
      | AwaitingConfirmation(hypothesis_id~, ..)
      | AwaitingHoldout(hypothesis_id~, ..) =>
        match self.hypothesis_artifact_digests.get(hypothesis_id) {
          None =>
            if self.config.requires_artifact_digests() {
              missing_artifacts.push(
                "active pending candidate '\{hypothesis_id}' has no WAL-bound artifact_digest",
              )
            }
          Some(d) =>
            match supplied_artifacts.get(hypothesis_id) {
              None =>
                missing_artifacts.push(
                  "missing active pending candidate artifact '\{hypothesis_id}'",
                )
              Some(got_sha) =>
                if got_sha != d.content_sha256 {
                  let msg = "active pending candidate '\{hypothesis_id}' content_sha256 mismatch: WAL has '\{d.content_sha256}', supplied '\{got_sha}'"
                  if !mismatches.contains(msg) {
                    mismatches.push(msg)
                  }
                }
            }
        }
      _ => ()
    }
  }
  let verified = wal_ok &&
    provenance_matched &&
    mismatches.is_empty() &&
    missing_artifacts.is_empty()
  {
    verified,
    wal_integrity_ok: wal_ok,
    wal_entries: self.wal.length(),
    wal_tip_hash: self.wal.tip_hash(),
    session_provenance: self.config.provenance,
    session_provenance_digest: match self.config.provenance {
      Some(p) => Some(p.digest())
      None => None
    },
    provenance_matched,
    snapshot_digests: self.snapshot_artifact_digests.copy(),
    active_candidate_digest: active_cand_digest,
    mismatches,
    missing_artifacts,
  }
}

///|
/// Verify runtime environment fingerprint against the bound calibration
/// environment. Returns `Some(drift_decision)` and halts the session on mismatch.
fn ExperimentEngine::check_eval_environment(
  self : ExperimentEngine,
  hypothesis_id : String,
  track : String,
  environment : @ledger.EnvironmentFingerprint?,
  active_job_opt : String?,
  timestamp_ms : Int64,
) -> EvaluationDecision? raise EngineError {
  guard self.baseline_environment is Some(base_env) &&
    self.config.enforces_environment_match() else {
    return None
  }
  match environment {
    None =>
      raise EngineError::ConfigMismatch(
        "environment fingerprint is required because baseline environment is bound (digest=\{base_env.digest()})",
      )
    Some(cur_env) => {
      let base_digest = base_env.digest()
      let cur_digest = cur_env.digest()
      if cur_digest == base_digest {
        return None
      }
      let diffs = @ledger.EnvironmentFingerprint::diff_fields(base_env, cur_env)
      let drift_reason = "environment fingerprint drift: \{diffs.join(", ")}"
      if active_job_opt is Some(jid) {
        self.completed_job_ids[jid] = true
      }
      let _ = self.wal.append(
        @ledger.LedgerEventKind::EnvironmentDriftDetected(
          expected_digest=base_digest,
          actual_digest=cur_digest,
          changed_fields=diffs,
        ),
        timestamp_ms~,
      )
      self.reversions_count += 1
      let _ = self.wal.append(
        @ledger.LedgerEventKind::CandidateReverted(
          hypothesis_id~,
          track~,
          verdict_label="environment_drift",
          reason=drift_reason,
        ),
        timestamp_ms~,
      )
      self.halt_with(drift_reason, timestamp_ms)
      Some({
        statistical_verdict: StatisticalVerdict::DriftHalt(diffs),
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::EnvironmentDrift(reason=drift_reason),
        weighted_baseline: self.best_metric.unwrap_or(0.0),
        weighted_candidate: self.best_metric.unwrap_or(0.0),
        weighted_rel_gain: 0.0,
        accuracy_status: Unverified,
        aba_detail: None,
        abba_detail: None,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: drift_reason,
      })
    }
  }
}

///|
/// Verify an optional `expected_mechanism` execution-path contract against
/// observed path tags and emit `MechanismVerified` to the WAL.
///
/// Fails closed: every case listed in BOTH `hit_cases` and `forbid_cases` must
/// be explicitly present in `observed_mechanisms` (e.g. `"guard": []` proves
/// zero hits on a sampled guard case). Missing keys are recorded in
/// `missing_telemetry` and reject promotion.
fn ExperimentEngine::verify_mechanism_contract(
  self : ExperimentEngine,
  job_id : String,
  hypothesis_id : String,
  observed_mechanisms : Map[String, Array[String]]?,
  timestamp_ms : Int64,
) -> String? {
  guard self.active_hypothesis is Some(hyp) &&
    hyp.expected_mechanism is Some(mc) else {
    self.last_mechanism_failure = None
    return None
  }
  let misses : Array[String] = []
  let leaks : Array[String] = []
  let missing : Array[String] = []
  match observed_mechanisms {
    None => {
      for cid in mc.hit_cases {
        misses.push(cid)
        missing.push(cid)
      }
      for cid in mc.forbid_cases {
        missing.push(cid)
      }
    }
    Some(obs_map) => {
      for cid in mc.hit_cases {
        match obs_map.get(cid) {
          None => {
            misses.push(cid)
            missing.push(cid)
          }
          Some(tags) =>
            if !tags.iter().any(t => t == mc.mechanism_tag) {
              misses.push(cid)
            }
        }
      }
      for cid in mc.forbid_cases {
        match obs_map.get(cid) {
          None => missing.push(cid)
          Some(tags) =>
            if tags.iter().any(t => t == mc.mechanism_tag) {
              leaks.push(cid)
            }
        }
      }
    }
  }
  let passed = misses.is_empty() && leaks.is_empty() && missing.is_empty()
  let missing_opt : Array[String]? = if missing.is_empty() {
    None
  } else {
    Some(missing)
  }
  let _ = self.wal.append(
    @ledger.LedgerEventKind::MechanismVerified(
      job_id~,
      hypothesis_id~,
      mechanism_tag=mc.mechanism_tag,
      passed~,
      misses~,
      leaks~,
      missing_telemetry=missing_opt,
    ),
    timestamp_ms~,
  )
  if passed {
    self.last_mechanism_failure = None
    None
  } else {
    let reason = if observed_mechanisms is None {
      "execution-path contract failed: missing observed_mechanisms telemetry for '\{mc.mechanism_tag}' (missing: [\{missing.join(", ")}])"
    } else {
      "execution-path contract failed for '\{mc.mechanism_tag}' (misses: [\{misses.join(", ")}], leaks: [\{leaks.join(", ")}], missing_telemetry: [\{missing.join(", ")}])"
    }
    self.last_mechanism_failure = Some(reason)
    Some(reason)
  }
}

///|
/// Map a `@stat.MultiCaseVerdict` to a unified `StatisticalVerdict`.
fn multi_to_stat_verdict(v : @stat.MultiCaseVerdict) -> StatisticalVerdict {
  match v {
    Promote => StatisticalVerdict::Promote
    NoGain => StatisticalVerdict::NoGain
    Regress(xs) => StatisticalVerdict::Regress(xs)
    DriftHalt(xs) => StatisticalVerdict::DriftHalt(xs)
    AccuracyFailed(xs) => StatisticalVerdict::AccuracyFailed(xs)
    UnverifiedAccuracy(xs) => StatisticalVerdict::UnverifiedAccuracy(xs)
    InsufficientEvidence(xs) => StatisticalVerdict::InsufficientEvidence(xs)
  }
}

///|
/// Map an `@stat.InterleavedResult` + three-state `AccuracyStatus` to a
/// unified `StatisticalVerdict`.
fn abba_to_stat_verdict(
  case_id : String,
  res : @stat.InterleavedResult,
  accuracy_status : @stat.AccuracyStatus,
  allow_unverified : Bool,
) -> (StatisticalVerdict, String) {
  match accuracy_status {
    Failed =>
      (
        StatisticalVerdict::AccuracyFailed([case_id]),
        "accuracy verification failed on case \{case_id}",
      )
    Unverified if !allow_unverified =>
      (
        StatisticalVerdict::UnverifiedAccuracy([case_id]),
        "accuracy status is Unverified on case \{case_id}; supply --verify-cmd, --check-stdout-match, or explicit allow_unverified",
      )
    _ =>
      match res.verdict {
        Promote => (StatisticalVerdict::Promote, res.reason)
        NoGain => (StatisticalVerdict::NoGain, res.reason)
        Regress => (StatisticalVerdict::Regress([case_id]), res.reason)
        DriftHalt => (StatisticalVerdict::DriftHalt([case_id]), res.reason)
        InsufficientEvidence =>
          (StatisticalVerdict::InsufficientEvidence([case_id]), res.reason)
      }
  }
}

///|
/// Single unified settlement pipeline shared by `evaluate_aba`, `evaluate_abba`,
/// and crash recovery — guarantees `statistical_verdict`, `contract_outcome`,
/// and `final_decision` can never diverge.
fn ExperimentEngine::settle_unified(
  self : ExperimentEngine,
  hypothesis_id : String,
  track : String,
  statistical_verdict : StatisticalVerdict,
  weighted_baseline : Double,
  weighted_candidate : Double,
  weighted_rel_gain : Double,
  case_medians : Array[(String, Double)],
  accuracy_status : @stat.AccuracyStatus,
  aba_detail : @stat.MultiCaseResult?,
  abba_detail : @stat.InterleavedResult?,
  stat_reason : String,
  new_bottlenecks : Array[String],
  timestamp_ms : Int64,
  falsification_gain_override? : Double,
  falsification_expected_direction? : @stat.MetricDirection,
  falsification_metric_label? : String,
) -> EvaluationDecision {
  self.inflight_job = None
  self.pending_completed_eval = None
  self.pending_completed_abba = None
  self.pending_completed_paired_binary = None
  self.pending_completed_multi_objective = None
  self.pending_holdout_settlement = None
  match statistical_verdict {
    Promote => {
      // P0-1: Enforce Hypothesis.falsification contract before promoting.
      if self.active_hypothesis is Some(hyp) {
        let expected_dir = falsification_expected_direction.unwrap_or(
          self.config.direction,
        )
        if hyp.falsification.expected_direction != expected_dir {
          let f_reason = match falsification_metric_label {
            Some(lbl) =>
              "hypothesis falsified: expected_direction conflicts with target metric '\{lbl}' direction"
            None =>
              "hypothesis falsified: expected_direction conflicts with session direction"
          }
          self.revert_active_candidate(
            hypothesis_id, track, "falsified", f_reason, timestamp_ms,
          )
          return {
            statistical_verdict,
            contract_outcome: ContractOutcome::Falsified(reason=f_reason),
            final_decision: FinalDecision::Revert(reason=f_reason),
            weighted_baseline,
            weighted_candidate,
            weighted_rel_gain,
            accuracy_status,
            aba_detail,
            abba_detail,
            paired_binary_detail: None,
            multi_objective_detail: None,
            reason: f_reason,
          }
        }
        let falsification_gain = falsification_gain_override.unwrap_or(
          weighted_rel_gain,
        )
        if falsification_gain < hyp.falsification.min_expected_rel_gain {
          let f_reason = match falsification_metric_label {
            Some(lbl) =>
              "hypothesis falsified: target metric '\{lbl}' gain \{@stat.fmt_pct(falsification_gain)} fell below declared min_expected_rel_gain \{@stat.fmt_pct(hyp.falsification.min_expected_rel_gain)}"
            None =>
              "hypothesis falsified: measured weighted gain \{@stat.fmt_pct(falsification_gain)} fell below declared min_expected_rel_gain \{@stat.fmt_pct(hyp.falsification.min_expected_rel_gain)}"
          }
          self.revert_active_candidate(
            hypothesis_id, track, "falsified", f_reason, timestamp_ms,
          )
          return {
            statistical_verdict,
            contract_outcome: ContractOutcome::Falsified(reason=f_reason),
            final_decision: FinalDecision::Revert(reason=f_reason),
            weighted_baseline,
            weighted_candidate,
            weighted_rel_gain,
            accuracy_status,
            aba_detail,
            abba_detail,
            paired_binary_detail: None,
            multi_objective_detail: None,
            reason: f_reason,
          }
        }
      }
      // Check causal mechanism verification contract before promotion.
      if self.last_mechanism_failure is Some(m_reason) {
        self.revert_active_candidate(
          hypothesis_id, track, "mechanism_mismatch", m_reason, timestamp_ms,
        )
        return {
          statistical_verdict,
          contract_outcome: ContractOutcome::Falsified(reason=m_reason),
          final_decision: FinalDecision::Revert(reason=m_reason),
          weighted_baseline,
          weighted_candidate,
          weighted_rel_gain,
          accuracy_status,
          aba_detail,
          abba_detail,
          paired_binary_detail: None,
          multi_objective_detail: None,
          reason: m_reason,
        }
      }
      // Under FixedBaseline mode, do not compound across candidates and do not
      // advance best_snapshot_id unless the candidate strictly beats current best.
      if self.config.effective_comparison_mode() is FixedBaseline &&
        self.promotions_count > 0 &&
        self.best_snapshot_feasible {
        if (self.baseline_metric, self.best_metric)
          is (Some(base), Some(cur_best)) {
          let step_factor = match self.config.direction {
            LowerIsBetter => Double::max(0.0, 1.0 - weighted_rel_gain)
            HigherIsBetter => 1.0 + weighted_rel_gain
          }
          let cand_fixed = if base.abs() > 1.0e-12 {
            base * step_factor
          } else {
            weighted_candidate
          }
          let beats_best = match self.config.direction {
            LowerIsBetter => cand_fixed < cur_best - 1.0e-12
            HigherIsBetter => cand_fixed > cur_best + 1.0e-12
          }
          if !beats_best {
            let cur_snap = self.best_snapshot_id.unwrap_or("best")
            let s_reason = "fixed-baseline candidate metric (\{@stat.fmt_fixed(cand_fixed, 4)}) did not improve upon current best snapshot '\{cur_snap}' (\{@stat.fmt_fixed(cur_best, 4)})"
            self.revert_active_candidate(
              hypothesis_id, track, "suboptimal_vs_best", s_reason, timestamp_ms,
            )
            return {
              statistical_verdict: StatisticalVerdict::NoGain,
              contract_outcome: ContractOutcome::NotApplicable,
              final_decision: FinalDecision::Revert(reason=s_reason),
              weighted_baseline,
              weighted_candidate,
              weighted_rel_gain,
              accuracy_status,
              aba_detail,
              abba_detail,
              paired_binary_detail: None,
              multi_objective_detail: None,
              reason: s_reason,
            }
          }
        }
      }
      // Two-stage independent confirmation gate (when enabled on ExperimentConfig)
      if self.config.requires_confirmation() && !self.awaiting_confirmation {
        if self.evals_used >= self.config.max_evals {
          let b_reason = "cannot run required independent confirmation: evaluation budget exhausted"
          self.revert_active_candidate(
            hypothesis_id, track, "confirmation_budget_exhausted", b_reason, timestamp_ms,
          )
          return {
            statistical_verdict,
            contract_outcome: ContractOutcome::Satisfied,
            final_decision: FinalDecision::Revert(reason=b_reason),
            weighted_baseline,
            weighted_candidate,
            weighted_rel_gain,
            accuracy_status,
            aba_detail,
            abba_detail,
            paired_binary_detail: None,
            multi_objective_detail: None,
            reason: b_reason,
          }
        }
        let c_reason = "initial pass cleared statistical & falsification checks (\{@stat.fmt_pct(weighted_rel_gain)}); awaiting independent confirmation run"
        let _ = self.wal.append(
          @ledger.LedgerEventKind::ConfirmationRequested(
            hypothesis_id~,
            track~,
            initial_rel_gain=weighted_rel_gain,
            reason=c_reason,
          ),
          timestamp_ms~,
        )
        self.awaiting_confirmation = true
        self.phase = EnginePhase::AwaitingConfirmation(
          hypothesis_id~,
          track~,
          initial_rel_gain=weighted_rel_gain,
        )
        return {
          statistical_verdict,
          contract_outcome: ContractOutcome::Satisfied,
          final_decision: FinalDecision::PendingConfirmation,
          weighted_baseline,
          weighted_candidate,
          weighted_rel_gain,
          accuracy_status,
          aba_detail,
          abba_detail,
          paired_binary_detail: None,
          multi_objective_detail: None,
          reason: c_reason,
        }
      }
      // Isolated private Holdout acceptance gate (when enabled on ExperimentConfig)
      if self.config.requires_holdout() {
        let h_reason = "dev evaluation passed (\{@stat.fmt_pct(weighted_rel_gain)}); awaiting isolated Holdout acceptance gate"
        let _ = self.wal.append(
          @ledger.LedgerEventKind::HoldoutRequested(
            hypothesis_id~,
            track~,
            initial_rel_gain=weighted_rel_gain,
            pending_baseline=weighted_baseline,
            pending_candidate=weighted_candidate,
            case_medians~,
            new_bottlenecks=new_bottlenecks.copy(),
            reason=h_reason,
          ),
          timestamp_ms~,
        )
        self.pending_holdout_promotion = Some(
          (
            hypothesis_id,
            track,
            weighted_baseline,
            weighted_candidate,
            weighted_rel_gain,
            case_medians.copy(),
            new_bottlenecks.copy(),
          ),
        )
        self.holdout_retests_used = 0
        self.phase = EnginePhase::AwaitingHoldout(
          hypothesis_id~,
          track~,
          pending_rel_gain=weighted_rel_gain,
          retests_used=0,
        )
        return {
          statistical_verdict,
          contract_outcome: ContractOutcome::Satisfied,
          final_decision: FinalDecision::PendingHoldout,
          weighted_baseline,
          weighted_candidate,
          weighted_rel_gain,
          accuracy_status,
          aba_detail,
          abba_detail,
          paired_binary_detail: None,
          multi_objective_detail: None,
          reason: h_reason,
        }
      }
      // P0-3: Track chained relative gain factor so global cross-round host
      // shifts never cause a valid promotion to degrade cumulative best_metric.
      let _ = self.apply_promotion(
        hypothesis_id, track, weighted_baseline, weighted_candidate, weighted_rel_gain,
        case_medians, new_bottlenecks, timestamp_ms,
      )
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::Satisfied,
        final_decision: FinalDecision::Promote,
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: stat_reason,
      }
    }
    AccuracyFailed(failed_cases) => {
      let retryable = self.fix_attempts < self.config.max_fix_attempts &&
        self.evals_used < self.config.max_evals
      let msg = "accuracy failed on cases: \{failed_cases.join(", ")}"
      if retryable {
        self.completed_job_ids["acc-retry"] = true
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
        {
          statistical_verdict,
          contract_outcome: ContractOutcome::NotApplicable,
          final_decision: FinalDecision::RetryFix(
            stage="accuracy",
            attempt=self.fix_attempts,
          ),
          weighted_baseline,
          weighted_candidate,
          weighted_rel_gain,
          accuracy_status,
          aba_detail,
          abba_detail,
          paired_binary_detail: None,
          multi_objective_detail: None,
          reason: msg,
        }
      } else {
        self.revert_active_candidate(
          hypothesis_id, track, "accuracy_failed", msg, timestamp_ms,
        )
        {
          statistical_verdict,
          contract_outcome: ContractOutcome::NotApplicable,
          final_decision: FinalDecision::Revert(reason=msg),
          weighted_baseline,
          weighted_candidate,
          weighted_rel_gain,
          accuracy_status,
          aba_detail,
          abba_detail,
          paired_binary_detail: None,
          multi_objective_detail: None,
          reason: msg,
        }
      }
    }
    UnverifiedAccuracy(_) => {
      self.revert_active_candidate(
        hypothesis_id, track, "unverified_accuracy", stat_reason, timestamp_ms,
      )
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=stat_reason),
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: stat_reason,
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
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::DriftHalt(reason~),
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason,
      }
    }
    Regress(_) => {
      self.revert_active_candidate(
        hypothesis_id, track, "regress", stat_reason, timestamp_ms,
      )
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=stat_reason),
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: stat_reason,
      }
    }
    NoGain => {
      self.revert_active_candidate(
        hypothesis_id, track, "no_gain", stat_reason, timestamp_ms,
      )
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=stat_reason),
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: stat_reason,
      }
    }
    InsufficientEvidence(_) => {
      self.revert_active_candidate(
        hypothesis_id, track, "insufficient_evidence", stat_reason, timestamp_ms,
      )
      {
        statistical_verdict,
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=stat_reason),
        weighted_baseline,
        weighted_candidate,
        weighted_rel_gain,
        accuracy_status,
        aba_detail,
        abba_detail,
        paired_binary_detail: None,
        multi_objective_detail: None,
        reason: stat_reason,
      }
    }
  }
}

///|
/// Shared pre-evaluation phase and mandatory `job_id` validation (P0-2 & P0-5).
fn ExperimentEngine::validate_eval_phase(
  self : ExperimentEngine,
  job_id : String?,
) -> (Bool, String?, String, String) raise EngineError {
  match self.phase {
    PendingCandidate(hypothesis_id~, track~)
    | Fixing(hypothesis_id~, track~, ..) => {
      guard self.active_hypothesis is Some(_) else {
        raise EngineError::NoActiveCandidate
      }
      if self.evals_used >= self.config.max_evals {
        raise EngineError::BudgetExhausted("evaluation budget exhausted")
      }
      if job_id is Some(req_job) &&
        !@gate.is_blank(req_job) &&
        self.completed_job_ids.contains(req_job) {
        raise EngineError::ConfigMismatch(
          "job_id '\{req_job}' has already been settled; independent re-evaluation requires a fresh unique job_id",
        )
      }
      (true, None, hypothesis_id, track)
    }
    AwaitingConfirmation(hypothesis_id~, track~, ..) =>
      raise EngineError::InvalidPhase(
        expected="Evaluating (call start_eval() first to issue a fresh confirmation job_id before submitting confirmation measurements for '\{hypothesis_id}' on track '\{track}')",
        actual="AwaitingConfirmation",
      )
    Evaluating(job_id=active_job, hypothesis_id~, track~) => {
      // P0-2: Mandatory non-empty matching job_id when already in Evaluating!
      match job_id {
        Some(req_job) if !@gate.is_blank(req_job) && req_job == active_job => ()
        Some(req_job) =>
          raise EngineError::ConfigMismatch(
            "job_id mismatch: active evaluating job is '\{active_job}', got '\{req_job}'",
          )
        None =>
          raise EngineError::ConfigMismatch(
            "job_id is required while in Evaluating phase (active job is '\{active_job}')",
          )
      }
      if self.completed_job_ids.contains(active_job) {
        raise EngineError::ConfigMismatch(
          "job_id '\{active_job}' has already been settled",
        )
      }
      (false, Some(active_job), hypothesis_id, track)
    }
    _ =>
      raise EngineError::InvalidPhase(
        expected="PendingCandidate|Fixing|AwaitingConfirmation|Evaluating",
        actual=self.phase.label(),
      )
  }
}

///|
/// Summarize suite-wide three-state `AccuracyStatus` across evaluated cases.
fn aggregate_accuracy_status(
  cases : ArrayView[@stat.CaseEvaluation],
) -> @stat.AccuracyStatus {
  let mut any_unverified = false
  for c in cases {
    match c.accuracy_status {
      Failed => return Failed
      Unverified => any_unverified = true
      Passed => ()
    }
  }
  if any_unverified {
    Unverified
  } else {
    Passed
  }
}

///|
/// Submit raw A-B-A multi-case measurements for an active evaluation.
/// Enforces Validate-Before-Mutate (P0-5), mandatory `job_id` in `Evaluating`
/// (P0-2), frozen protocol injection (P0-1), session alpha-spending, and
/// returns the unified three-layer `EvaluationDecision`.
pub fn ExperimentEngine::evaluate_aba(
  self : ExperimentEngine,
  measurements : Array[@stat.CaseMeasurement],
  job_id? : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  allow_unverified~ : Bool = false,
  new_bottlenecks~ : Array[String] = [],
  environment? : @ledger.EnvironmentFingerprint,
  observed_mechanisms? : Map[String, Array[String]],
  timestamp_ms~ : Int64 = 0L,
) -> EvaluationDecision raise EngineError {
  if self.config.metrics is Some(_) {
    raise EngineError::ConfigMismatch(
      "session has ExperimentConfig.metrics configured for multi-objective evaluation; use evaluate_multi_objective",
    )
  }
  // 1. Validate phase, strict job_id binding, reference snapshot, and budget BEFORE any mutation!
  let (needs_start_eval, active_job_opt, hyp_id, hyp_track) = self.validate_eval_phase(
    job_id,
  )
  self.validate_baseline_snapshot_id(baseline_snapshot_id)
  self.validate_eval_artifact_digests(
    hyp_id, baseline_artifact_sha256, candidate_artifact_sha256,
  )
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  // 1b. Enforce bound runtime environment fingerprint before stat evaluation.
  if self.check_eval_environment(
      hyp_id, hyp_track, environment, active_job_opt, timestamp_ms,
    )
    is Some(env_dec) {
    return env_dec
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
      accuracy_status: m.accuracy_status,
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
  let result = @stat.evaluate_multi_case(
    sanitized,
    config=effective_aba_cfg,
    allow_unverified~,
    scoring_mode=self.config.effective_scoring_mode(),
  ) catch {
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
  self.last_eval_result = Some(result)
  self.completed_job_ids[active_job] = true
  let _ = self.wal.append(
    @ledger.LedgerEventKind::EvalCompleted(
      job_id=active_job,
      hypothesis_id=hyp_id,
      track=hyp_track,
      result~,
      allow_unverified~,
      new_bottlenecks=new_bottlenecks.copy(),
    ),
    timestamp_ms~,
  )
  let _ = self.verify_mechanism_contract(
    active_job, hyp_id, observed_mechanisms, timestamp_ms,
  )
  let medians : Array[(String, Double)] = []
  for c in result.cases {
    medians.push((c.case_id, c.aba.candidate_median))
  }
  self.settle_unified(
    hyp_id,
    hyp_track,
    multi_to_stat_verdict(result.verdict),
    result.weighted_baseline,
    result.weighted_candidate,
    result.weighted_rel_gain,
    medians,
    aggregate_accuracy_status(result.cases),
    Some(result),
    None,
    result.reason,
    new_bottlenecks,
    timestamp_ms,
  )
}

///|
/// Submit counterbalanced multi-block interleaved `ABBA` measurements natively
/// into the `ExperimentEngine` (P0-3), using the exact same unified three-layer
/// verdict, falsification contract, three-state accuracy check, alpha-spending,
/// and crash-safe WAL persistence as `evaluate_aba`.
pub fn ExperimentEngine::evaluate_abba(
  self : ExperimentEngine,
  blocks : Array[@stat.InterleavedBlock],
  case_id? : String,
  job_id? : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  accuracy_status~ : @stat.AccuracyStatus = Unverified,
  allow_unverified~ : Bool = false,
  min_blocks~ : Int32 = 4,
  new_bottlenecks~ : Array[String] = [],
  environment? : @ledger.EnvironmentFingerprint,
  observed_mechanisms? : Map[String, Array[String]],
  timestamp_ms~ : Int64 = 0L,
) -> EvaluationDecision raise EngineError {
  if self.config.metrics is Some(_) {
    raise EngineError::ConfigMismatch(
      "session has ExperimentConfig.metrics configured for multi-objective evaluation; use evaluate_multi_objective",
    )
  }
  // 1. Validate phase, strict job_id binding, reference snapshot, and budget BEFORE any mutation!
  let (needs_start_eval, active_job_opt, hyp_id, hyp_track) = self.validate_eval_phase(
    job_id,
  )
  self.validate_baseline_snapshot_id(baseline_snapshot_id)
  self.validate_eval_artifact_digests(
    hyp_id, baseline_artifact_sha256, candidate_artifact_sha256,
  )
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  // 1b. Enforce bound runtime environment fingerprint before stat evaluation.
  if self.check_eval_environment(
      hyp_id, hyp_track, environment, active_job_opt, timestamp_ms,
    )
    is Some(env_dec) {
    return env_dec
  }
  // 2. P0-1: Strictly enforce single Primary case (never allow single-case ABBA
  //    to bypass multi-case Guard/Boundary frozen suites).
  if self.config.cases.length() != 1 {
    raise EngineError::ConfigMismatch(
      "evaluate_abba only supports single-Primary-case sessions (configured \{self.config.cases.length()} cases); 多用例套件请使用 evaluate_aba (use evaluate_aba for multi-case suites)",
    )
  }
  let spec = self.config.cases[0]
  if !(spec.role is Primary) {
    raise EngineError::ConfigMismatch(
      "evaluate_abba requires the sole configured case '\{spec.case_id}' to have role Primary; 多用例套件请使用 evaluate_aba",
    )
  }
  if case_id is Some(cid) && !@gate.is_blank(cid) && cid != spec.case_id {
    raise EngineError::ConfigMismatch(
      "unknown case_id '\{cid}' not matching sole configured Primary case '\{spec.case_id}'",
    )
  }
  // 3. Pre-run interleaved ABBA Wilcoxon + block Bootstrap BEFORE mutation!
  let step_alpha = self.next_eval_alpha()
  let eff_alpha = if self.config.aba.require_significance {
    step_alpha
  } else {
    self.config.aba.alpha
  }
  let res = @stat.evaluate_interleaved_blocks(
    blocks,
    direction=self.config.direction,
    min_abs_gain=self.config.aba.min_abs_gain,
    min_rel_gain=self.config.aba.min_rel_gain,
    max_regression_ratio=spec.max_regression_ratio,
    alpha=eff_alpha,
    min_blocks~,
    bootstrap_resamples=self.config.aba.bootstrap_resamples,
    seed=@stat.derive_seed(self.config.aba.seed, "abba:" + spec.case_id),
  ) catch {
    err => raise EngineError::StatFailure(err)
  }
  // 4. Commit mutations atomically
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
  self.last_abba_result = Some(res)
  self.completed_job_ids[active_job] = true
  let _ = self.wal.append(
    @ledger.LedgerEventKind::AbbaEvalCompleted(
      job_id=active_job,
      hypothesis_id=hyp_id,
      track=hyp_track,
      case_id=spec.case_id,
      result=res,
      accuracy_status~,
      allow_unverified~,
      new_bottlenecks=new_bottlenecks.copy(),
    ),
    timestamp_ms~,
  )
  let _ = self.verify_mechanism_contract(
    active_job, hyp_id, observed_mechanisms, timestamp_ms,
  )
  let (sv, stat_reason) = abba_to_stat_verdict(
    spec.case_id,
    res,
    accuracy_status,
    allow_unverified,
  )
  self.settle_unified(
    hyp_id,
    hyp_track,
    sv,
    res.baseline_median,
    res.candidate_median,
    res.rel_gain,
    [(spec.case_id, res.candidate_median)],
    accuracy_status,
    None,
    Some(res),
    stat_reason,
    new_bottlenecks,
    timestamp_ms,
  )
}

///|
/// Map a `@stat.PairedBinaryResult` to a unified `StatisticalVerdict`.
fn paired_binary_to_stat_verdict(
  case_id : String,
  res : @stat.PairedBinaryResult,
) -> (StatisticalVerdict, String) {
  match res.verdict {
    Promote => (StatisticalVerdict::Promote, res.reason)
    NoGain => (StatisticalVerdict::NoGain, res.reason)
    Regress => (StatisticalVerdict::Regress([case_id]), res.reason)
    InsufficientEvidence | IncompleteDataset =>
      (StatisticalVerdict::InsufficientEvidence([case_id]), res.reason)
  }
}

///|
/// Compute relative pass-rate improvement for paired binary evaluations
/// (`(cand - base) / base`, e.g. `0.70 -> 0.73` is `+4.286%`, not `+3%`).
fn paired_binary_rel_gain(res : @stat.PairedBinaryResult) -> Double {
  if res.baseline_pass_rate > 1.0e-12 {
    res.pass_rate_diff / res.baseline_pass_rate
  } else {
    res.pass_rate_diff
  }
}

///|
/// Submit paired binary pass/fail contingency counts (LLM/RAG/unit-test items)
/// natively into `ExperimentEngine` using exact McNemar + Newcombe-Wilson CI,
/// alpha-spending, falsification, mechanism contracts, and crash-safe WAL.
pub fn ExperimentEngine::evaluate_paired_binary(
  self : ExperimentEngine,
  counts : @stat.PairedBinaryCounts,
  case_id? : String,
  job_id? : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  union_items? : Int32,
  missing_in_candidate~ : Int32 = 0,
  missing_in_baseline~ : Int32 = 0,
  min_coverage~ : Double = 1.0,
  new_bottlenecks~ : Array[String] = [],
  environment? : @ledger.EnvironmentFingerprint,
  observed_mechanisms? : Map[String, Array[String]],
  timestamp_ms~ : Int64 = 0L,
) -> EvaluationDecision raise EngineError {
  if self.config.metrics is Some(_) {
    raise EngineError::ConfigMismatch(
      "session has ExperimentConfig.metrics configured for multi-objective evaluation; use evaluate_multi_objective",
    )
  }
  let (needs_start_eval, active_job_opt, hyp_id, hyp_track) = self.validate_eval_phase(
    job_id,
  )
  self.validate_baseline_snapshot_id(baseline_snapshot_id)
  self.validate_eval_artifact_digests(
    hyp_id, baseline_artifact_sha256, candidate_artifact_sha256,
  )
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  if self.check_eval_environment(
      hyp_id, hyp_track, environment, active_job_opt, timestamp_ms,
    )
    is Some(env_dec) {
    return env_dec
  }
  if self.config.cases.length() != 1 {
    raise EngineError::ConfigMismatch(
      "evaluate_paired_binary only supports single-Primary-case sessions (configured \{self.config.cases.length()} cases)",
    )
  }
  let spec = self.config.cases[0]
  if !(spec.role is Primary) {
    raise EngineError::ConfigMismatch(
      "evaluate_paired_binary requires the sole configured case '\{spec.case_id}' to have role Primary",
    )
  }
  if !(self.config.direction is HigherIsBetter) {
    raise EngineError::ConfigMismatch(
      "evaluate_paired_binary requires ExperimentConfig.direction == HigherIsBetter",
    )
  }
  if case_id is Some(cid) && !@gate.is_blank(cid) && cid != spec.case_id {
    raise EngineError::ConfigMismatch(
      "unknown case_id '\{cid}' not matching sole configured Primary case '\{spec.case_id}'",
    )
  }
  let step_alpha = self.next_eval_alpha()
  let eff_alpha = if self.config.aba.require_significance {
    step_alpha
  } else {
    self.config.aba.alpha
  }
  let total_n = counts.both_pass +
    counts.base_only_pass +
    counts.cand_only_pass +
    counts.both_fail
  let base_rate_est = if total_n > 0 {
    (counts.both_pass + counts.base_only_pass).to_double() / total_n.to_double()
  } else {
    0.0
  }
  let eff_min_abs = Double::max(
    self.config.aba.min_abs_gain,
    base_rate_est * self.config.aba.min_rel_gain,
  )
  let res = match union_items {
    Some(u) =>
      @stat.evaluate_paired_binary_counts(
        counts,
        alpha=eff_alpha,
        min_abs_gain=eff_min_abs,
        max_regression=spec.max_regression_ratio,
        union_items=u,
        missing_in_candidate~,
        missing_in_baseline~,
        min_coverage~,
      ) catch {
        err => raise EngineError::StatFailure(err)
      }
    None =>
      @stat.evaluate_paired_binary_counts(
        counts,
        alpha=eff_alpha,
        min_abs_gain=eff_min_abs,
        max_regression=spec.max_regression_ratio,
        missing_in_candidate~,
        missing_in_baseline~,
        min_coverage~,
      ) catch {
        err => raise EngineError::StatFailure(err)
      }
  }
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
  self.last_paired_binary_result = Some(res)
  self.completed_job_ids[active_job] = true
  let _ = self.wal.append(
    @ledger.LedgerEventKind::PairedBinaryEvalCompleted(
      job_id=active_job,
      hypothesis_id=hyp_id,
      track=hyp_track,
      case_id=spec.case_id,
      result=res,
      new_bottlenecks=new_bottlenecks.copy(),
    ),
    timestamp_ms~,
  )
  let _ = self.verify_mechanism_contract(
    active_job, hyp_id, observed_mechanisms, timestamp_ms,
  )
  let (sv, stat_reason) = paired_binary_to_stat_verdict(spec.case_id, res)
  let dec = self.settle_unified(
    hyp_id,
    hyp_track,
    sv,
    res.baseline_pass_rate,
    res.candidate_pass_rate,
    paired_binary_rel_gain(res),
    [(spec.case_id, res.candidate_pass_rate)],
    Passed,
    None,
    None,
    stat_reason,
    new_bottlenecks,
    timestamp_ms,
  )
  { ..dec, paired_binary_detail: Some(res), }
}

///|
/// Abandon a pending, fixing, or confirmation-pending candidate without running
/// another evaluation.
pub fn ExperimentEngine::cancel_candidate(
  self : ExperimentEngine,
  reason : String,
  timestamp_ms~ : Int64 = 0L,
) -> Unit raise EngineError {
  guard self.phase
    is (PendingCandidate(hypothesis_id~, track~)
    | Fixing(hypothesis_id~, track~, ..)
    | AwaitingConfirmation(hypothesis_id~, track~, ..)
    | AwaitingHoldout(hypothesis_id~, track~, ..)) else {
    raise EngineError::InvalidPhase(
      expected="PendingCandidate|Fixing|AwaitingConfirmation|AwaitingHoldout",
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
  self.awaiting_confirmation = false
  self.pending_holdout_promotion = None
  self.pending_holdout_settlement = None
  self.holdout_retests_used = 0
  self.pending_pareto_entry = None
  self.pending_pareto_sync = None
  self.last_mechanism_failure = None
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
  let mut last_case_medians : Array[(String, Double)] = []
  let mut last_mo_bottlenecks : Array[String] = []
  for e in entries {
    match e.event {
      SessionInit(..) => ()
      BaselineCalibrated(
        snapshot_id~,
        weighted_metric~,
        case_medians~,
        bottlenecks~,
        baseline_feasible~,
        baseline_constraint_statuses~,
        artifact_digest~,
      ) => {
        let is_feas = baseline_feasible.unwrap_or(true)
        engine.initial_baseline_snapshot_id = Some(snapshot_id)
        engine.best_snapshot_id = Some(snapshot_id)
        engine.snapshot_hypothesis_ids[snapshot_id] = snapshot_id
        if artifact_digest is Some(ad) {
          engine.snapshot_artifact_digests[snapshot_id] = ad
        }
        engine.baseline_metric = Some(weighted_metric)
        engine.best_metric = Some(weighted_metric)
        engine.last_raw_best_metric = Some(weighted_metric)
        engine.baseline_feasible = baseline_feasible
        engine.best_snapshot_feasible = is_feas
        if baseline_constraint_statuses is Some(statuses) {
          for k, st in statuses {
            engine.baseline_constraint_statuses[k] = st
          }
        }
        for k, v in case_medians {
          engine.best_case_medians[k] = v
        }
        if engine.config.metrics is Some(specs) {
          let obj_vals : Map[String, Double] = Map([])
          let con_vals : Map[String, Double] = Map([])
          let mut all_present = true
          for m in specs {
            match case_medians.get(m.metric_id) {
              Some(v) =>
                match m.role {
                  Objective => obj_vals[m.metric_id] = v
                  HardConstraint(..) | GuardConstraint(..) => {
                    con_vals[m.metric_id] = v
                    engine.baseline_constraint_values[m.metric_id] = v
                  }
                }
              None => all_present = false
            }
          }
          if is_feas && all_present {
            engine.pending_pareto_sync = Some(
              (
                "baseline",
                "baseline",
                snapshot_id,
                {
                  snapshot_id,
                  hypothesis_id: "baseline",
                  track: "baseline",
                  objective_values: obj_vals,
                  constraint_values: con_vals,
                  added_seq: e.seq + 1L,
                },
              ),
            )
          }
        }
        if !bottlenecks.is_empty() {
          engine.gate.update_bottlenecks(bottlenecks)
        }
        engine.evals_used += 1
        engine.phase = Ready
      }
      ProposalAdmitted(
        hypothesis~,
        bucket_key~,
        source_fingerprint~,
        artifact_digest~,
      ) => {
        if artifact_digest is Some(ad) {
          engine.hypothesis_artifact_digests[hypothesis.hypothesis_id] = ad
        }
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
        engine.awaiting_confirmation = false
        engine.pending_pareto_entry = None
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
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.phase = Evaluating(job_id~, hypothesis_id~, track~)
      }
      EvalCompleted(
        job_id~,
        hypothesis_id=_,
        track=_,
        result~,
        allow_unverified~,
        new_bottlenecks~,
      ) => {
        let step_alpha = engine.next_eval_alpha()
        engine.alpha_spent += step_alpha
        engine.stat_tests_conducted += 1
        engine.last_eval_result = Some(result)
        engine.completed_job_ids[job_id] = true
        last_case_medians = []
        for c in result.cases {
          last_case_medians.push((c.case_id, c.aba.candidate_median))
        }
        engine.inflight_job = None
        engine.pending_completed_eval = Some(
          (job_id, result, allow_unverified, new_bottlenecks.copy()),
        )
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        // Fail closed across crash between EvalCompleted and MechanismVerified.
        engine.last_mechanism_failure = match engine.active_hypothesis {
          Some(hyp) =>
            match hyp.expected_mechanism {
              Some(mc) =>
                Some(
                  "execution-path telemetry missing across crash recovery for '\{mc.mechanism_tag}'",
                )
              None => None
            }
          None => None
        }
      }
      AbbaEvalCompleted(
        job_id~,
        hypothesis_id=_,
        track=_,
        case_id~,
        result~,
        accuracy_status~,
        allow_unverified~,
        new_bottlenecks~,
      ) => {
        let step_alpha = engine.next_eval_alpha()
        engine.alpha_spent += step_alpha
        engine.stat_tests_conducted += 1
        engine.last_abba_result = Some(result)
        engine.completed_job_ids[job_id] = true
        last_case_medians = [(case_id, result.candidate_median)]
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = Some(
          (
            job_id,
            case_id,
            result,
            accuracy_status,
            allow_unverified,
            new_bottlenecks.copy(),
          ),
        )
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.last_mechanism_failure = match engine.active_hypothesis {
          Some(hyp) =>
            match hyp.expected_mechanism {
              Some(mc) =>
                Some(
                  "execution-path telemetry missing across crash recovery for '\{mc.mechanism_tag}'",
                )
              None => None
            }
          None => None
        }
      }
      PairedBinaryEvalCompleted(
        job_id~,
        hypothesis_id=_,
        track=_,
        case_id~,
        result~,
        new_bottlenecks~,
      ) => {
        let step_alpha = engine.next_eval_alpha()
        engine.alpha_spent += step_alpha
        engine.stat_tests_conducted += 1
        engine.last_paired_binary_result = Some(result)
        engine.completed_job_ids[job_id] = true
        last_case_medians = [(case_id, result.candidate_pass_rate)]
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = Some(
          (job_id, case_id, result, new_bottlenecks.copy()),
        )
        engine.pending_completed_multi_objective = None
        engine.last_mechanism_failure = match engine.active_hypothesis {
          Some(hyp) =>
            match hyp.expected_mechanism {
              Some(mc) =>
                Some(
                  "execution-path telemetry missing across crash recovery for '\{mc.mechanism_tag}'",
                )
              None => None
            }
          None => None
        }
      }
      MultiObjectiveEvalCompleted(
        job_id~,
        hypothesis_id~,
        track~,
        result~,
        accuracy_status~,
        allow_unverified~,
        new_bottlenecks~,
      ) => {
        let step_alpha = engine.next_eval_alpha()
        engine.alpha_spent += step_alpha
        engine.stat_tests_conducted += 1
        engine.last_multi_objective_result = Some(result)
        engine.completed_job_ids[job_id] = true
        last_case_medians = []
        for m in result.metrics {
          last_case_medians.push((m.metric_id, m.candidate_median))
          if !engine.pinned_metric_modalities.contains(m.metric_id) {
            match @stat.infer_eval_modality(m) {
              Some(mod) => engine.pinned_metric_modalities[m.metric_id] = mod
              None => engine.legacy_untyped_mo_metrics[m.metric_id] = true
            }
          }
        }
        last_mo_bottlenecks = new_bottlenecks.copy()
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = Some(
          (
            job_id,
            result,
            accuracy_status,
            allow_unverified,
            new_bottlenecks.copy(),
          ),
        )
        engine.pending_pareto_entry = if result.verdict is PromoteDominant {
          Some(
            build_pareto_entry_from_mo(
              "pending",
              hypothesis_id,
              track,
              result,
              e.seq,
            ),
          )
        } else {
          None
        }
        engine.last_mechanism_failure = match engine.active_hypothesis {
          Some(hyp) =>
            match hyp.expected_mechanism {
              Some(mc) =>
                Some(
                  "execution-path telemetry missing across crash recovery for '\{mc.mechanism_tag}'",
                )
              None => None
            }
          None => None
        }
      }
      ParetoFrontierUpdated(
        hypothesis_id~,
        track~,
        snapshot_id~,
        entry~,
        pruned_snapshot_ids=_,
        is_tradeoff~,
        artifact_digest~,
      ) => {
        if is_tradeoff {
          engine.snapshot_hypothesis_ids[snapshot_id] = hypothesis_id
          match artifact_digest {
            Some(ad) => engine.snapshot_artifact_digests[snapshot_id] = ad
            None =>
              if engine.hypothesis_artifact_digests.get(hypothesis_id)
                is Some(hd) {
                engine.snapshot_artifact_digests[snapshot_id] = hd
              }
          }
        }
        if engine.config.metrics is Some(specs) {
          let (next_frontier, upd_kind) = @stat.update_pareto_frontier(
            engine.pareto_frontier,
            entry,
            specs,
          )
          match upd_kind {
            DominatedByFrontier(_) => ()
            _ => engine.pareto_frontier = next_frontier
          }
        } else {
          engine.pareto_frontier.push(entry)
        }
        engine.pending_pareto_sync = None
        if is_tradeoff {
          engine.promotions_count += 1
          if last_mo_bottlenecks.is_empty() {
            engine.gate.record_promotion(track)
          } else {
            engine.gate.record_promotion(
              track,
              new_bottlenecks=last_mo_bottlenecks.copy(),
            )
          }
          last_mo_bottlenecks = []
          engine.active_hypothesis = None
          engine.active_bucket_key = None
          engine.active_fingerprint = None
          engine.inflight_job = None
          engine.pending_completed_eval = None
          engine.pending_completed_abba = None
          engine.pending_completed_paired_binary = None
          engine.pending_completed_multi_objective = None
          engine.pending_pareto_entry = None
          engine.fix_attempts = 0
          engine.awaiting_confirmation = false
          engine.pending_holdout_promotion = None
          engine.pending_holdout_settlement = None
          engine.holdout_retests_used = 0
          engine.last_mechanism_failure = None
          engine.phase = Ready
        }
      }
      ConfirmationRequested(hypothesis_id~, track~, initial_rel_gain~, reason=_) => {
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.awaiting_confirmation = true
        engine.phase = AwaitingConfirmation(
          hypothesis_id~,
          track~,
          initial_rel_gain~,
        )
      }
      EvalFailed(
        job_id~,
        hypothesis_id~,
        track~,
        stage=_,
        message=_,
        retryable~,
      ) => {
        engine.completed_job_ids[job_id] = true
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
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
        hypothesis_id~,
        track~,
        snapshot_id~,
        prev_metric=_,
        new_metric~,
        raw_metric~,
        rel_gain~,
        env_shift_ratio~,
        new_bottlenecks~,
        artifact_digest~,
      ) => {
        engine.snapshot_hypothesis_ids[snapshot_id] = hypothesis_id
        match artifact_digest {
          Some(ad) => engine.snapshot_artifact_digests[snapshot_id] = ad
          None =>
            if engine.hypothesis_artifact_digests.get(hypothesis_id) is Some(hd) {
              engine.snapshot_artifact_digests[snapshot_id] = hd
            }
        }
        let step_factor = match engine.config.direction {
          LowerIsBetter => Double::max(0.0, 1.0 - rel_gain)
          HigherIsBetter => 1.0 + rel_gain
        }
        match engine.config.effective_comparison_mode() {
          ChainedBest => engine.compounded_gain_factor *= step_factor
          FixedBaseline => engine.compounded_gain_factor = step_factor
        }
        engine.promotions_count += 1
        engine.best_snapshot_id = Some(snapshot_id)
        engine.best_snapshot_feasible = true
        engine.best_metric = Some(new_metric)
        engine.last_raw_best_metric = Some(raw_metric)
        engine.last_env_shift_ratio = Some(env_shift_ratio)
        for pair in last_case_medians {
          engine.best_case_medians[pair.0] = pair.1
        }
        if new_bottlenecks.is_empty() {
          engine.gate.record_promotion(track)
        } else {
          engine.gate.record_promotion(track, new_bottlenecks~)
        }
        engine.pending_pareto_sync = match
          (engine.config.metrics, engine.pending_pareto_entry) {
          (Some(specs), Some(pe)) => {
            let cand_entry : @stat.ParetoEntry = {
              ..pe,
              snapshot_id,
              added_seq: e.seq + 1L,
            }
            let (_, upd_kind) = @stat.update_pareto_frontier(
              engine.pareto_frontier,
              cand_entry,
              specs,
            )
            match upd_kind {
              DominatedByFrontier(_) => None
              AddedNonDominated | DominatedAndPruned(_) =>
                Some((hypothesis_id, track, snapshot_id, cand_entry))
            }
          }
          _ => None
        }
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.pending_pareto_entry = None
        engine.fix_attempts = 0
        engine.awaiting_confirmation = false
        engine.pending_holdout_promotion = None
        engine.pending_holdout_settlement = None
        engine.holdout_retests_used = 0
        engine.last_mechanism_failure = None
        engine.phase = Ready
      }
      CandidateReverted(hypothesis_id=_, track~, verdict_label~, reason=_) => {
        engine.reversions_count += 1
        if verdict_label != "drift_halt" && verdict_label != "environment_drift" {
          let _ = engine.gate.record_track_failure(track, verdict_label)
        }
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.pending_pareto_entry = None
        engine.pending_pareto_sync = None
        engine.fix_attempts = 0
        engine.awaiting_confirmation = false
        engine.pending_holdout_promotion = None
        engine.pending_holdout_settlement = None
        engine.holdout_retests_used = 0
        engine.last_mechanism_failure = None
        engine.phase = Ready
      }
      CandidateCancelled(..) => {
        engine.active_hypothesis = None
        engine.active_bucket_key = None
        engine.active_fingerprint = None
        engine.fix_attempts = 0
        engine.awaiting_confirmation = false
        engine.pending_holdout_promotion = None
        engine.pending_holdout_settlement = None
        engine.holdout_retests_used = 0
        engine.pending_pareto_entry = None
        engine.pending_pareto_sync = None
        engine.last_mechanism_failure = None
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
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        engine.pending_pareto_entry = None
        engine.pending_pareto_sync = None
        engine.awaiting_confirmation = false
        engine.pending_holdout_promotion = None
        engine.pending_holdout_settlement = None
        engine.holdout_retests_used = 0
        engine.last_mechanism_failure = None
      }
      RecoveryApplied(..) => {
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
      }
      EnvironmentBound(fingerprint~, digest=_) =>
        engine.baseline_environment = Some(fingerprint)
      EnvironmentDriftDetected(..) => ()
      MechanismVerified(
        job_id=_,
        hypothesis_id=_,
        mechanism_tag~,
        passed~,
        misses~,
        leaks~,
        missing_telemetry~,
      ) =>
        if passed {
          engine.last_mechanism_failure = None
        } else {
          let miss_tel = missing_telemetry.unwrap_or([])
          engine.last_mechanism_failure = Some(
            "execution-path contract failed for '\{mechanism_tag}' (misses: [\{misses.join(", ")}], leaks: [\{leaks.join(", ")}], missing_telemetry: [\{miss_tel.join(", ")}])",
          )
        }
      HoldoutRequested(
        hypothesis_id~,
        track~,
        initial_rel_gain~,
        pending_baseline~,
        pending_candidate~,
        case_medians~,
        new_bottlenecks~,
        reason=_,
      ) => {
        engine.inflight_job = None
        engine.pending_completed_eval = None
        engine.pending_completed_abba = None
        engine.pending_completed_paired_binary = None
        engine.pending_completed_multi_objective = None
        last_case_medians = case_medians.copy()
        engine.pending_holdout_promotion = Some(
          (
            hypothesis_id,
            track,
            pending_baseline,
            pending_candidate,
            initial_rel_gain,
            case_medians.copy(),
            new_bottlenecks.copy(),
          ),
        )
        engine.pending_holdout_settlement = None
        engine.holdout_retests_used = 0
        engine.phase = AwaitingHoldout(
          hypothesis_id~,
          track~,
          pending_rel_gain=initial_rel_gain,
          retests_used=0,
        )
      }
      HoldoutEvaluated(
        job_id~,
        hypothesis_id~,
        track~,
        verdict~,
        category~,
        case_count~,
        suite_hash~,
      ) => {
        engine.completed_job_ids[job_id] = true
        if engine.pinned_holdout_suite_hash is None &&
          !@gate.is_blank(suite_hash) &&
          !(category is DevHoldoutOverlap) &&
          !(category is InsufficientHoldoutCases) &&
          !(category is SuiteHashMismatch) &&
          !(category is EnvironmentDrift) {
          engine.pinned_holdout_suite_hash = Some(suite_hash)
        }
        match verdict {
          Retest => {
            engine.pending_holdout_settlement = None
            engine.holdout_retests_used += 1
            let pending_rel = match engine.pending_holdout_promotion {
              Some(p) => p.4
              None => 0.0
            }
            engine.phase = AwaitingHoldout(
              hypothesis_id~,
              track~,
              pending_rel_gain=pending_rel,
              retests_used=engine.holdout_retests_used,
            )
          }
          Pass | Reject =>
            engine.pending_holdout_settlement = Some(
              (job_id, hypothesis_id, track, verdict, category, case_count),
            )
        }
      }
    }
  }
  engine
}

///|
/// Load an `ExperimentEngine` from a clean JSONL WAL across CLI/MCP process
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
fn final_decision_label(d : FinalDecision) -> String {
  match d {
    Promote => "promoted"
    AcceptParetoTradeOff(..) => "pareto_tradeoff"
    PendingConfirmation => "pending_confirmation"
    PendingHoldout => "pending_holdout"
    Revert(..) => "reverted"
    RetryFix(..) => "retry_fix"
    DriftHalt(..) => "drift_halt"
    EnvironmentDrift(..) => "environment_drift"
  }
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
  // Case 1a: EvalCompleted was persisted, but process crashed before settlement.
  if engine.pending_completed_eval
    is Some((job_id, result, _allow_unv, pending_bn)) &&
    engine.active_hypothesis is Some(hyp) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted EvalCompleted without re-running benchmark",
      ),
      timestamp_ms~,
    )
    let medians : Array[(String, Double)] = []
    for c in result.cases {
      medians.push((c.case_id, c.aba.candidate_median))
    }
    let dec = engine.settle_unified(
      hyp.hypothesis_id,
      hyp.track,
      multi_to_stat_verdict(result.verdict),
      result.weighted_baseline,
      result.weighted_candidate,
      result.weighted_rel_gain,
      medians,
      aggregate_accuracy_status(result.cases),
      Some(result),
      None,
      result.reason,
      pending_bn,
      timestamp_ms,
    )
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(
        job_id~,
        verdict=final_decision_label(dec.final_decision),
      ),
    )
  }
  // Case 1b: AbbaEvalCompleted was persisted, but process crashed before settlement.
  if engine.pending_completed_abba
    is Some((job_id, cid, res, acc_st, allow_unv, pending_bn)) &&
    engine.active_hypothesis is Some(hyp) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted AbbaEvalCompleted without re-running benchmark",
      ),
      timestamp_ms~,
    )
    let (sv, stat_reason) = abba_to_stat_verdict(cid, res, acc_st, allow_unv)
    let dec = engine.settle_unified(
      hyp.hypothesis_id,
      hyp.track,
      sv,
      res.baseline_median,
      res.candidate_median,
      res.rel_gain,
      [(cid, res.candidate_median)],
      acc_st,
      None,
      Some(res),
      stat_reason,
      pending_bn,
      timestamp_ms,
    )
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(
        job_id~,
        verdict=final_decision_label(dec.final_decision),
      ),
    )
  }
  // Case 1c: PairedBinaryEvalCompleted was persisted, but process crashed before settlement.
  if engine.pending_completed_paired_binary
    is Some((job_id, cid, res, pending_bn)) &&
    engine.active_hypothesis is Some(hyp) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted PairedBinaryEvalCompleted without re-running benchmark",
      ),
      timestamp_ms~,
    )
    let (sv, stat_reason) = paired_binary_to_stat_verdict(cid, res)
    let dec = engine.settle_unified(
      hyp.hypothesis_id,
      hyp.track,
      sv,
      res.baseline_pass_rate,
      res.candidate_pass_rate,
      paired_binary_rel_gain(res),
      [(cid, res.candidate_pass_rate)],
      Passed,
      None,
      None,
      stat_reason,
      pending_bn,
      timestamp_ms,
    )
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(
        job_id~,
        verdict=final_decision_label(dec.final_decision),
      ),
    )
  }
  // Case 1d: MultiObjectiveEvalCompleted was persisted, but process crashed before settlement.
  if engine.pending_completed_multi_objective
    is Some((job_id, res, acc_st, _allow_unv, pending_bn)) &&
    engine.active_hypothesis is Some(hyp) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted MultiObjectiveEvalCompleted without re-running benchmark",
      ),
      timestamp_ms~,
    )
    let dec = engine.settle_multi_objective(
      hyp.hypothesis_id,
      hyp.track,
      res,
      acc_st,
      pending_bn,
      timestamp_ms,
    )
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(
        job_id~,
        verdict=final_decision_label(dec.final_decision),
      ),
    )
  }
  // Case 1e: HoldoutEvaluated(Pass|Reject) was persisted, but process crashed before settlement.
  if engine.pending_holdout_settlement
    is Some((job_id, hyp_id, track, verdict, category, case_count)) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(job_id),
        action="settled persisted HoldoutEvaluated without re-running private holdout",
      ),
      timestamp_ms~,
    )
    engine.pending_holdout_settlement = None
    match verdict {
      Pass =>
        match engine.pending_holdout_promotion {
          Some((p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn)) => {
            let _ = engine.apply_promotion(
              p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn, timestamp_ms,
            )
            return (
              engine,
              RecoveryOutcome::SettledCompletedEval(job_id~, verdict="promoted"),
            )
          }
          None => {
            let r_msg = "Holdout pass settlement missing pending promotion payload; reverted safely."
            engine.revert_active_candidate(
              hyp_id, track, "holdout_rejected", r_msg, timestamp_ms,
            )
            return (
              engine,
              RecoveryOutcome::SettledCompletedEval(job_id~, verdict="reverted"),
            )
          }
        }
      Reject =>
        if category is EnvironmentDrift {
          let drift_reason = "environment fingerprint drift during private holdout (\{case_count} private cases)"
          engine.reversions_count += 1
          let _ = engine.wal.append(
            @ledger.LedgerEventKind::CandidateReverted(
              hypothesis_id=hyp_id,
              track~,
              verdict_label="environment_drift",
              reason=drift_reason,
            ),
            timestamp_ms~,
          )
          engine.halt_with(drift_reason, timestamp_ms)
          return (
            engine,
            RecoveryOutcome::SettledCompletedEval(
              job_id~,
              verdict="environment_drift",
            ),
          )
        } else {
          let r_msg = "Holdout rejected (\{Repr(category)}, \{case_count} private cases, retests=\{engine.holdout_retests_used})."
          engine.revert_active_candidate(
            hyp_id, track, "holdout_rejected", r_msg, timestamp_ms,
          )
          return (
            engine,
            RecoveryOutcome::SettledCompletedEval(job_id~, verdict="reverted"),
          )
        }
      Retest => ()
    }
  }
  // Case 1f: BaselineCalibrated or PromotionApplied persisted in a multi-objective
  // session without its trailing ParetoFrontierUpdated event.
  if engine.pending_pareto_sync is Some((hyp_id, track, snap_id, raw_entry)) &&
    engine.config.metrics is Some(specs) {
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::RecoveryApplied(
        recovered_job_id=Some(snap_id),
        action="completed missing ParetoFrontierUpdated for persisted snapshot",
      ),
      timestamp_ms~,
    )
    let entry : @stat.ParetoEntry = {
      ..raw_entry,
      added_seq: (engine.wal.length() + 1).to_int64(),
    }
    let (next_frontier, upd_kind) = @stat.update_pareto_frontier(
      engine.pareto_frontier,
      entry,
      specs,
    )
    let pruned : Array[String] = match upd_kind {
      DominatedAndPruned(ids) => ids
      _ => []
    }
    match upd_kind {
      DominatedByFrontier(_) => ()
      _ => engine.pareto_frontier = next_frontier
    }
    let _ = engine.wal.append(
      @ledger.LedgerEventKind::ParetoFrontierUpdated(
        hypothesis_id=hyp_id,
        track~,
        snapshot_id=snap_id,
        entry~,
        pruned_snapshot_ids=pruned,
        is_tradeoff=false,
        artifact_digest=engine.snapshot_artifact_digests.get(snap_id),
      ),
      timestamp_ms~,
    )
    engine.pending_pareto_sync = None
    return (
      engine,
      RecoveryOutcome::SettledCompletedEval(
        job_id=snap_id,
        verdict="pareto_frontier_synced",
      ),
    )
  }
  // Case 2: EvalStarted had no EvalCompleted -> interrupted inflight job; halt safely.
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
