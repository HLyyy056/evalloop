///|
/// Build a `ParetoEntry` snapshot from a `MultiObjectiveResult`.
fn build_pareto_entry_from_mo(
  snapshot_id : String,
  hypothesis_id : String,
  track : String,
  result : @stat.MultiObjectiveResult,
  added_seq : Int64,
) -> @stat.ParetoEntry {
  let obj_vals : Map[String, Double] = Map([])
  let con_vals : Map[String, Double] = Map([])
  for m in result.metrics {
    match m.role {
      Objective => obj_vals[m.metric_id] = m.candidate_median
      HardConstraint(..) =>
        con_vals[m.metric_id] = m.constraint_observed.unwrap_or(
          m.candidate_median,
        )
      GuardConstraint(..) => con_vals[m.metric_id] = m.candidate_median
    }
  }
  {
    snapshot_id,
    hypothesis_id,
    track,
    objective_values: obj_vals,
    constraint_values: con_vals,
    added_seq,
  }
}

///|
/// Convert a `MultiObjectiveResult` into a unified `StatisticalVerdict` for
/// branches settled through `settle_unified`.
fn mo_to_stat_verdict(
  res : @stat.MultiObjectiveResult,
) -> (StatisticalVerdict, String) {
  match res.verdict {
    PromoteDominant => (StatisticalVerdict::Promote, res.reason)
    NoGain => (StatisticalVerdict::NoGain, res.reason)
    Regress(xs) => (StatisticalVerdict::Regress(xs), res.reason)
    ConstraintViolated(xs) => (StatisticalVerdict::Regress(xs), res.reason)
    ConstraintUncertain(xs) =>
      (StatisticalVerdict::InsufficientEvidence(xs), res.reason)
    DriftHalt(xs) => (StatisticalVerdict::DriftHalt(xs), res.reason)
    AccuracyFailed => (StatisticalVerdict::AccuracyFailed([]), res.reason)
    UnverifiedAccuracy =>
      (StatisticalVerdict::UnverifiedAccuracy([]), res.reason)
    InsufficientEvidence(xs) =>
      (StatisticalVerdict::InsufficientEvidence(xs), res.reason)
    ParetoTradeOff(..) => (StatisticalVerdict::NoGain, res.reason)
  }
}

///|
/// Settle a `MultiObjectiveResult` through the unified engine state machine,
/// enforcing falsification, mechanism contracts, Pareto frontier dominance,
/// optional Holdout fail-closed blocking on trade-offs, and WAL audit records.
fn ExperimentEngine::settle_multi_objective(
  self : ExperimentEngine,
  hyp_id : String,
  hyp_track : String,
  res : @stat.MultiObjectiveResult,
  accuracy_status : @stat.AccuracyStatus,
  new_bottlenecks : Array[String],
  timestamp_ms : Int64,
) -> EvaluationDecision raise EngineError {
  guard self.config.metrics is Some(specs) else {
    raise EngineError::ConfigMismatch(
      "ExperimentConfig.metrics must be configured for multi-objective evaluation",
    )
  }
  self.inflight_job = None
  self.pending_completed_eval = None
  self.pending_completed_abba = None
  self.pending_completed_paired_binary = None
  self.pending_completed_multi_objective = None
  let medians : Array[(String, Double)] = []
  let metric_by_id : Map[String, @stat.MetricEvaluation] = Map([])
  for m in res.metrics {
    medians.push((m.metric_id, m.candidate_median))
    metric_by_id[m.metric_id] = m
  }
  let (f_gain, f_label, f_dir) = match self.active_hypothesis {
    Some(hyp) =>
      match metric_by_id.get(hyp.target_metric) {
        Some(target_eval) =>
          (target_eval.rel_gain, target_eval.metric_id, target_eval.direction)
        None => {
          let f_reason = "hypothesis falsified: declared target_metric '\{hyp.target_metric}' was not measured in multi-objective evaluation"
          self.revert_active_candidate(
            hyp_id, hyp_track, "falsified", f_reason, timestamp_ms,
          )
          return {
            statistical_verdict: StatisticalVerdict::NoGain,
            contract_outcome: ContractOutcome::Falsified(reason=f_reason),
            final_decision: FinalDecision::Revert(reason=f_reason),
            weighted_baseline: res.anchor_baseline,
            weighted_candidate: res.anchor_candidate,
            weighted_rel_gain: res.anchor_rel_gain,
            accuracy_status,
            aba_detail: None,
            abba_detail: None,
            paired_binary_detail: None,
            multi_objective_detail: Some(res),
            reason: f_reason,
          }
        }
      }
    None => (res.anchor_rel_gain, res.anchor_metric_id, self.config.direction)
  }
  match res.verdict {
    ParetoTradeOff(..) => {
      if self.active_hypothesis is Some(hyp) {
        if hyp.falsification.expected_direction != f_dir {
          let f_reason = "hypothesis falsified: expected_direction conflicts with target metric '\{f_label}' direction"
          self.revert_active_candidate(
            hyp_id, hyp_track, "falsified", f_reason, timestamp_ms,
          )
          return {
            statistical_verdict: StatisticalVerdict::Promote,
            contract_outcome: ContractOutcome::Falsified(reason=f_reason),
            final_decision: FinalDecision::Revert(reason=f_reason),
            weighted_baseline: res.anchor_baseline,
            weighted_candidate: res.anchor_candidate,
            weighted_rel_gain: res.anchor_rel_gain,
            accuracy_status,
            aba_detail: None,
            abba_detail: None,
            paired_binary_detail: None,
            multi_objective_detail: Some(res),
            reason: f_reason,
          }
        }
        if hyp.falsification.min_expected_rel_gain > 0.0 &&
          f_gain < hyp.falsification.min_expected_rel_gain {
          let f_reason = "hypothesis falsified: target metric '\{f_label}' gain \{@stat.fmt_pct(f_gain)} fell below declared min_expected_rel_gain \{@stat.fmt_pct(hyp.falsification.min_expected_rel_gain)}"
          self.revert_active_candidate(
            hyp_id, hyp_track, "falsified", f_reason, timestamp_ms,
          )
          return {
            statistical_verdict: StatisticalVerdict::Promote,
            contract_outcome: ContractOutcome::Falsified(reason=f_reason),
            final_decision: FinalDecision::Revert(reason=f_reason),
            weighted_baseline: res.anchor_baseline,
            weighted_candidate: res.anchor_candidate,
            weighted_rel_gain: res.anchor_rel_gain,
            accuracy_status,
            aba_detail: None,
            abba_detail: None,
            paired_binary_detail: None,
            multi_objective_detail: Some(res),
            reason: f_reason,
          }
        }
      }
      if !self.config.allow_pareto_tradeoff.unwrap_or(false) {
        let reason = "Pareto trade-off rejected because allow_pareto_tradeoff is false: \{res.reason}"
        self.revert_active_candidate(
          hyp_id, hyp_track, "pareto_tradeoff_disallowed", reason, timestamp_ms,
        )
        return {
          statistical_verdict: StatisticalVerdict::NoGain,
          contract_outcome: ContractOutcome::NotApplicable,
          final_decision: FinalDecision::Revert(reason~),
          weighted_baseline: res.anchor_baseline,
          weighted_candidate: res.anchor_candidate,
          weighted_rel_gain: res.anchor_rel_gain,
          accuracy_status,
          aba_detail: None,
          abba_detail: None,
          paired_binary_detail: None,
          multi_objective_detail: Some(res),
          reason,
        }
      }
      if self.config.requires_holdout() {
        let reason = "Pareto trade-off blocked by fail-closed Holdout policy; trade-off snapshots cannot bypass private Holdout verification"
        self.revert_active_candidate(
          hyp_id, hyp_track, "pareto_tradeoff_holdout_blocked", reason, timestamp_ms,
        )
        return {
          statistical_verdict: StatisticalVerdict::NoGain,
          contract_outcome: ContractOutcome::NotApplicable,
          final_decision: FinalDecision::Revert(reason~),
          weighted_baseline: res.anchor_baseline,
          weighted_candidate: res.anchor_candidate,
          weighted_rel_gain: res.anchor_rel_gain,
          accuracy_status,
          aba_detail: None,
          abba_detail: None,
          paired_binary_detail: None,
          multi_objective_detail: Some(res),
          reason,
        }
      }
      if self.last_mechanism_failure is Some(m_reason) {
        self.revert_active_candidate(
          hyp_id, hyp_track, "mechanism_mismatch", m_reason, timestamp_ms,
        )
        return {
          statistical_verdict: StatisticalVerdict::NoGain,
          contract_outcome: ContractOutcome::Falsified(reason=m_reason),
          final_decision: FinalDecision::Revert(reason=m_reason),
          weighted_baseline: res.anchor_baseline,
          weighted_candidate: res.anchor_candidate,
          weighted_rel_gain: res.anchor_rel_gain,
          accuracy_status,
          aba_detail: None,
          abba_detail: None,
          paired_binary_detail: None,
          multi_objective_detail: Some(res),
          reason: m_reason,
        }
      }
      let next_snap_num = self.promotions_count + 1
      let snap_id = "pareto-\{next_snap_num}"
      let next_seq = (self.wal.length() + 1).to_int64()
      let cand_entry = build_pareto_entry_from_mo(
        snap_id, hyp_id, hyp_track, res, next_seq,
      )
      let (next_frontier, upd_kind) = @stat.update_pareto_frontier(
        self.pareto_frontier,
        cand_entry,
        specs,
      )
      match upd_kind {
        DominatedByFrontier(dom_ids) => {
          let reason = "candidate is Pareto-dominated by existing frontier snapshot(s): \{dom_ids.join(", ")}"
          self.revert_active_candidate(
            hyp_id, hyp_track, "pareto_dominated", reason, timestamp_ms,
          )
          {
            statistical_verdict: StatisticalVerdict::NoGain,
            contract_outcome: ContractOutcome::NotApplicable,
            final_decision: FinalDecision::Revert(reason~),
            weighted_baseline: res.anchor_baseline,
            weighted_candidate: res.anchor_candidate,
            weighted_rel_gain: res.anchor_rel_gain,
            accuracy_status,
            aba_detail: None,
            abba_detail: None,
            paired_binary_detail: None,
            multi_objective_detail: Some(res),
            reason,
          }
        }
        AddedNonDominated | DominatedAndPruned(_) => {
          if self.config.requires_confirmation() && !self.awaiting_confirmation {
            if self.evals_used >= self.config.max_evals {
              let b_reason = "cannot run required independent confirmation: evaluation budget exhausted"
              self.revert_active_candidate(
                hyp_id, hyp_track, "confirmation_budget_exhausted", b_reason, timestamp_ms,
              )
              return {
                statistical_verdict: StatisticalVerdict::Promote,
                contract_outcome: ContractOutcome::Satisfied,
                final_decision: FinalDecision::Revert(reason=b_reason),
                weighted_baseline: res.anchor_baseline,
                weighted_candidate: res.anchor_candidate,
                weighted_rel_gain: res.anchor_rel_gain,
                accuracy_status,
                aba_detail: None,
                abba_detail: None,
                paired_binary_detail: None,
                multi_objective_detail: Some(res),
                reason: b_reason,
              }
            }
            let c_reason = "initial Pareto trade-off cleared falsification and constraint checks (\{@stat.fmt_pct(f_gain)} on '\{f_label}'); awaiting independent confirmation run"
            let _ = self.wal.append(
              @ledger.LedgerEventKind::ConfirmationRequested(
                hypothesis_id=hyp_id,
                track=hyp_track,
                initial_rel_gain=f_gain,
                reason=c_reason,
              ),
              timestamp_ms~,
            )
            self.awaiting_confirmation = true
            self.phase = EnginePhase::AwaitingConfirmation(
              hypothesis_id=hyp_id,
              track=hyp_track,
              initial_rel_gain=f_gain,
            )
            return {
              statistical_verdict: StatisticalVerdict::Promote,
              contract_outcome: ContractOutcome::Satisfied,
              final_decision: FinalDecision::PendingConfirmation,
              weighted_baseline: res.anchor_baseline,
              weighted_candidate: res.anchor_candidate,
              weighted_rel_gain: res.anchor_rel_gain,
              accuracy_status,
              aba_detail: None,
              abba_detail: None,
              paired_binary_detail: None,
              multi_objective_detail: Some(res),
              reason: c_reason,
            }
          }
          let pruned : Array[String] = match upd_kind {
            DominatedAndPruned(ids) => ids
            _ => []
          }
          let trade_digest = self.hypothesis_artifact_digests.get(hyp_id)
          self.snapshot_hypothesis_ids[snap_id] = hyp_id
          if trade_digest is Some(ad) {
            self.snapshot_artifact_digests[snap_id] = ad
          }
          self.promotions_count += 1
          self.pareto_frontier = next_frontier
          let _ = self.wal.append(
            @ledger.LedgerEventKind::ParetoFrontierUpdated(
              hypothesis_id=hyp_id,
              track=hyp_track,
              snapshot_id=snap_id,
              entry=cand_entry,
              pruned_snapshot_ids=pruned,
              is_tradeoff=true,
              artifact_digest=trade_digest,
            ),
            timestamp_ms~,
          )
          if new_bottlenecks.is_empty() {
            self.gate.record_promotion(hyp_track)
          } else {
            self.gate.record_promotion(hyp_track, new_bottlenecks~)
          }
          self.active_hypothesis = None
          self.active_bucket_key = None
          self.active_fingerprint = None
          self.fix_attempts = 0
          self.awaiting_confirmation = false
          self.pending_holdout_promotion = None
          self.pending_holdout_settlement = None
          self.holdout_retests_used = 0
          self.pending_pareto_entry = None
          self.last_mechanism_failure = None
          self.check_stop_conditions(timestamp_ms)
          {
            statistical_verdict: StatisticalVerdict::Promote,
            contract_outcome: ContractOutcome::Satisfied,
            final_decision: FinalDecision::AcceptParetoTradeOff(
              snapshot_id=snap_id,
              reason=res.reason,
            ),
            weighted_baseline: res.anchor_baseline,
            weighted_candidate: res.anchor_candidate,
            weighted_rel_gain: res.anchor_rel_gain,
            accuracy_status,
            aba_detail: None,
            abba_detail: None,
            paired_binary_detail: None,
            multi_objective_detail: Some(res),
            reason: res.reason,
          }
        }
      }
    }
    ConstraintViolated(ids) => {
      let msg = "constraints violated: \{ids.join(", ")}"
      self.revert_active_candidate(
        hyp_id, hyp_track, "constraint_violated", msg, timestamp_ms,
      )
      {
        statistical_verdict: StatisticalVerdict::Regress(ids),
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=msg),
        weighted_baseline: res.anchor_baseline,
        weighted_candidate: res.anchor_candidate,
        weighted_rel_gain: res.anchor_rel_gain,
        accuracy_status,
        aba_detail: None,
        abba_detail: None,
        paired_binary_detail: None,
        multi_objective_detail: Some(res),
        reason: msg,
      }
    }
    ConstraintUncertain(ids) => {
      let msg = "constraints uncertain under bootstrap CI: \{ids.join(", ")}"
      self.revert_active_candidate(
        hyp_id, hyp_track, "constraint_uncertain", msg, timestamp_ms,
      )
      {
        statistical_verdict: StatisticalVerdict::InsufficientEvidence(ids),
        contract_outcome: ContractOutcome::NotApplicable,
        final_decision: FinalDecision::Revert(reason=msg),
        weighted_baseline: res.anchor_baseline,
        weighted_candidate: res.anchor_candidate,
        weighted_rel_gain: res.anchor_rel_gain,
        accuracy_status,
        aba_detail: None,
        abba_detail: None,
        paired_binary_detail: None,
        multi_objective_detail: Some(res),
        reason: msg,
      }
    }
    _ => {
      if res.verdict is PromoteDominant {
        let cand_entry = build_pareto_entry_from_mo(
          "pending",
          hyp_id,
          hyp_track,
          res,
          (self.wal.length() + 1).to_int64(),
        )
        let all_obj_paired_binary = {
          let mut ok = true
          for m in res.metrics {
            if m.role is Objective && !(m.modality is Some(PairedBinary)) {
              ok = false
            }
          }
          ok
        }
        if self.config.effective_comparison_mode() is FixedBaseline ||
          all_obj_paired_binary {
          let (_, upd_kind) = @stat.update_pareto_frontier(
            self.pareto_frontier,
            cand_entry,
            specs,
          )
          if upd_kind is DominatedByFrontier(dom_ids) {
            let reason = "candidate is Pareto-dominated by existing frontier snapshot(s): \{dom_ids.join(", ")}"
            self.revert_active_candidate(
              hyp_id, hyp_track, "pareto_dominated", reason, timestamp_ms,
            )
            return {
              statistical_verdict: StatisticalVerdict::NoGain,
              contract_outcome: ContractOutcome::NotApplicable,
              final_decision: FinalDecision::Revert(reason~),
              weighted_baseline: res.anchor_baseline,
              weighted_candidate: res.anchor_candidate,
              weighted_rel_gain: res.anchor_rel_gain,
              accuracy_status,
              aba_detail: None,
              abba_detail: None,
              paired_binary_detail: None,
              multi_objective_detail: Some(res),
              reason,
            }
          }
        }
        self.pending_pareto_entry = Some(cand_entry)
      } else {
        self.pending_pareto_entry = None
      }
      let (sv, stat_reason) = mo_to_stat_verdict(res)
      let dec = self.settle_unified(
        hyp_id,
        hyp_track,
        sv,
        res.anchor_baseline,
        res.anchor_candidate,
        res.anchor_rel_gain,
        medians,
        accuracy_status,
        None,
        None,
        stat_reason,
        new_bottlenecks,
        timestamp_ms,
        falsification_gain_override=f_gain,
        falsification_expected_direction=f_dir,
        falsification_metric_label=f_label,
      )
      { ..dec, multi_objective_detail: Some(res), }
    }
  }
}

///|
/// Submit heterogeneous multi-objective A-B-A measurements (e.g. `accuracy ↑`,
/// `p95_latency_ms ↓ <= 120`, `cost_usd ↓ <= 0.025`) natively into the
/// `ExperimentEngine` with fail-closed default `accuracy_status = Unverified`.
pub fn ExperimentEngine::evaluate_multi_objective(
  self : ExperimentEngine,
  measurements : Array[@stat.MetricMeasurement],
  paired_binary_measurements~ : Array[@stat.PairedBinaryMetricMeasurement] = [],
  job_id? : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  accuracy_status~ : @stat.AccuracyStatus = Unverified,
  allow_unverified~ : Bool = false,
  objective_non_inferiority_margin~ : Double = 0.01,
  new_bottlenecks~ : Array[String] = [],
  environment? : @ledger.EnvironmentFingerprint,
  observed_mechanisms? : Map[String, Array[String]],
  timestamp_ms~ : Int64 = 0L,
) -> EvaluationDecision raise EngineError {
  guard self.config.metrics is Some(specs) else {
    raise EngineError::ConfigMismatch(
      "ExperimentConfig.metrics must be configured before calling evaluate_multi_objective",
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
  // Validate cross-phase metric modality consistency BEFORE environment checks,
  // start_eval, WAL mutation, or budget spending.
  let meas_by_id : Map[String, @stat.MetricMeasurement] = Map([])
  for m in measurements {
    meas_by_id[m.metric_id] = m
  }
  let pb_by_id : Map[String, @stat.PairedBinaryMetricMeasurement] = Map([])
  for pm in paired_binary_measurements {
    pb_by_id[pm.metric_id] = pm
  }
  let warmup_chk = self.config.aba.effective_warmup_drop()
  let min_eff_chk = self.config.aba.effective_min_samples()
  for s in specs {
    if s.modality is None &&
      !self.pinned_metric_modalities.contains(s.metric_id) &&
      self.legacy_untyped_mo_metrics.contains(s.metric_id) {
      raise EngineError::ConfigMismatch(
        "metric '\{s.metric_id}' has historical evaluations in a legacy WAL without recoverable statistical modality; WAL recovery enforces the original SessionInit config fingerprint, so export the recovered snapshot/best state and start a new session with explicit MetricSpec.modality (PairedBinary | ContinuousAba | DeterministicScalar) to run new evaluations",
      )
    }
    let required_mod : @stat.MetricModality? = match s.modality {
      Some(m) => Some(m)
      None => self.pinned_metric_modalities.get(s.metric_id)
    }
    if required_mod is Some(req) {
      if pb_by_id.contains(s.metric_id) {
        if !(req is PairedBinary) {
          raise EngineError::ConfigMismatch(
            "metric modality mismatch for '\{s.metric_id}': session protocol requires \{req.label()}, got PairedBinary",
          )
        }
      } else if meas_by_id.get(s.metric_id) is Some(m) {
        match req {
          PairedBinary =>
            raise EngineError::ConfigMismatch(
              "metric modality mismatch for '\{s.metric_id}': session protocol requires PairedBinary, got continuous measurements",
            )
          ContinuousAba => {
            let is_scalar_det = match s.role {
              HardConstraint(..) =>
                match s.effective_constraint_stat() {
                  Max | Min | Sum => true
                  _ => false
                }
              _ => false
            }
            let has_post = m.a1.length() > warmup_chk &&
              m.b.length() > warmup_chk &&
              m.a2.length() > warmup_chk
            let below = has_post &&
              (
                m.a1.length() - warmup_chk < min_eff_chk ||
                m.b.length() - warmup_chk < min_eff_chk ||
                m.a2.length() - warmup_chk < min_eff_chk
              )
            if is_scalar_det && below {
              raise EngineError::ConfigMismatch(
                "metric modality mismatch for '\{s.metric_id}': session protocol requires ContinuousAba (at least \{min_eff_chk} post-warmup samples per window), got scalar measurement",
              )
            }
          }
          DeterministicScalar => ()
        }
      }
    }
  }
  if self.check_eval_environment(
      hyp_id, hyp_track, environment, active_job_opt, timestamp_ms,
    )
    is Some(env_dec) {
    return env_dec
  }
  let step_alpha = self.next_eval_alpha()
  let effective_cfg : @stat.AbaConfig = if self.config.aba.require_significance {
    { ..self.config.aba, alpha: step_alpha, }
  } else {
    self.config.aba
  }
  let res = @stat.evaluate_multi_objective(
    specs,
    measurements,
    paired_binary_measurements~,
    base_config=effective_cfg,
    accuracy_status~,
    allow_unverified~,
    objective_non_inferiority_margin~,
    expected_modalities=self.pinned_metric_modalities,
  ) catch {
    err => raise EngineError::StatFailure(err)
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
  self.last_multi_objective_result = Some(res)
  self.completed_job_ids[active_job] = true
  for m in res.metrics {
    if !self.pinned_metric_modalities.contains(m.metric_id) {
      if @stat.infer_eval_modality(m) is Some(mod) {
        self.pinned_metric_modalities[m.metric_id] = mod
      }
    }
  }
  let _ = self.wal.append(
    @ledger.LedgerEventKind::MultiObjectiveEvalCompleted(
      job_id=active_job,
      hypothesis_id=hyp_id,
      track=hyp_track,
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
  self.settle_multi_objective(
    hyp_id, hyp_track, res, accuracy_status, new_bottlenecks, timestamp_ms,
  )
}
