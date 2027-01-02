///|
/// Compute a canonical SHA-256 suite hash over `(case_id, weight)` pairs sorted
/// lexicographically so the private Holdout manifest can be pinned without
/// storing holdout case names or timings in the public ledger.
pub fn compute_holdout_suite_hash(
  cases : ArrayView[@stat.CaseMeasurement],
) -> String {
  let pairs : Array[(String, Double)] = []
  for c in cases {
    pairs.push((c.case_id, c.weight))
  }
  pairs.sort_by((a, b) => String::lexical_compare(a.0, b.0))
  let items : Array[Json] = []
  for p in pairs {
    items.push(
      Json::object({ "case_id": Json::string(p.0), "weight": Json::number(p.1) }),
    )
  }
  @ledger.compute_json_hash(Json::array(items))
}

///|
fn array_mean(xs : ArrayView[Double]) -> Double {
  if xs.is_empty() {
    return 0.0
  }
  let mut acc = 0.0
  for x in xs {
    acc += x
  }
  acc / xs.length().to_double()
}

///|
fn array_max(xs : ArrayView[Double]) -> Double {
  let mut m = xs[0]
  for x in xs {
    if x > m {
      m = x
    }
  }
  m
}

///|
fn verdict_severity(v : @ledger.HoldoutVerdict) -> Int32 {
  match v {
    Pass => 0
    Retest => 1
    Reject => 2
  }
}

///|
/// Execute the isolated, leak-free Holdout acceptance gate on a candidate
/// waiting in `AwaitingHoldout`.
///
/// Guarantees:
/// - **Zero information leakage**: neither `SanitizedHoldoutResult`, the WAL
///   (`HoldoutEvaluated`), nor `CandidateReverted.reason` ever includes any
///   holdout `case_id`, sample measurement, or per-case regression ratio.
/// - **Non-regression focus**: checks accuracy, dev/holdout non-overlap,
///   optional pinned `suite_hash`, runtime `EnvironmentFingerprint`, per-case
///   regression, aggregate (default `GeometricMean`) non-regression, upper-tail
///   mean regression, upper-tail single-sample spikes, and control-window drift.
/// - **Bounded retests**: `Retest` escalates to `Reject` once `max_retests` is
///   consumed.
pub fn ExperimentEngine::evaluate_holdout(
  self : ExperimentEngine,
  holdout_cases : Array[@stat.CaseMeasurement],
  job_id~ : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  allow_unverified~ : Bool = false,
  environment? : @ledger.EnvironmentFingerprint,
  manifest_sha256? : String,
  timestamp_ms~ : Int64 = 0L,
) -> SanitizedHoldoutResult raise EngineError {
  guard self.phase
    is AwaitingHoldout(hypothesis_id~, track~, pending_rel_gain~, retests_used~) else {
    raise EngineError::InvalidPhase(
      expected="AwaitingHoldout",
      actual=self.phase.label(),
    )
  }
  self.validate_baseline_snapshot_id(baseline_snapshot_id)
  self.validate_eval_artifact_digests(
    hypothesis_id, baseline_artifact_sha256, candidate_artifact_sha256,
  )
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  if self.config.metrics is Some(_) {
    raise EngineError::ConfigMismatch(
      "session has ExperimentConfig.metrics configured for heterogeneous multi-objective evaluation; legacy single-direction evaluate_holdout cannot enforce per-metric directions or HardConstraint limits — use evaluate_multi_objective_holdout",
    )
  }
  guard self.pending_holdout_promotion is Some(pending) else {
    raise EngineError::NoActiveCandidate
  }
  if self.pending_holdout_settlement is Some((prev_job, _, _, _, _, _)) {
    raise EngineError::InvalidPhase(
      expected="RecoverHoldoutSettlement(job_id='\{prev_job}')",
      actual="AwaitingHoldout(unsettled HoldoutEvaluated)",
    )
  }
  guard self.config.holdout is Some(hp) && hp.enabled else {
    raise EngineError::ConfigMismatch("holdout policy is not enabled")
  }
  if @gate.is_blank(job_id) {
    raise EngineError::ConfigMismatch(
      "job_id must be non-empty on evaluate_holdout",
    )
  }
  if self.completed_job_ids.contains(job_id) {
    raise EngineError::ConfigMismatch(
      "job_id '\{job_id}' has already been settled; holdout re-evaluation requires a fresh unique job_id",
    )
  }
  if holdout_cases.is_empty() {
    raise EngineError::ConfigMismatch("holdout_cases must be non-empty")
  }
  // Validate duplicate case IDs & weights BEFORE mutating state or WAL.
  let seen_ids : Map[String, Bool] = Map([])
  for hc in holdout_cases {
    if seen_ids.contains(hc.case_id) {
      raise EngineError::ConfigMismatch(
        "duplicate case_id inside holdout suite",
      )
    }
    seen_ids[hc.case_id] = true
    if !hc.weight.is_finite() || hc.weight < @stat.MIN_CASE_WEIGHT {
      raise EngineError::ConfigMismatch(
        "holdout case weights must be finite and >= \{@stat.MIN_CASE_WEIGHT}",
      )
    }
  }
  // Environment fingerprint check BEFORE evaluating holdout samples.
  if self.baseline_environment is Some(base_env) &&
    self.config.enforces_environment_match() {
    match environment {
      None =>
        raise EngineError::ConfigMismatch(
          "environment fingerprint is required because baseline environment is bound (digest=\{base_env.digest()})",
        )
      Some(cur_env) => {
        let base_digest = base_env.digest()
        let cur_digest = cur_env.digest()
        if cur_digest != base_digest {
          let diffs = @ledger.EnvironmentFingerprint::diff_fields(
            base_env, cur_env,
          )
          let suite_hash = compute_holdout_suite_hash(holdout_cases)
          let drift_reason = "environment fingerprint drift: \{diffs.join(", ")}"
          let _ = self.wal.append(
            @ledger.LedgerEventKind::EnvironmentDriftDetected(
              expected_digest=base_digest,
              actual_digest=cur_digest,
              changed_fields=diffs,
            ),
            timestamp_ms~,
          )
          self.completed_job_ids[job_id] = true
          let _ = self.wal.append(
            @ledger.LedgerEventKind::HoldoutEvaluated(
              job_id~,
              hypothesis_id~,
              track~,
              verdict=Reject,
              category=EnvironmentDrift,
              case_count=holdout_cases.length(),
              suite_hash~,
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
          return {
            holdout_eval_id: job_id,
            verdict: Reject,
            category: EnvironmentDrift,
            case_count: holdout_cases.length(),
            suite_hash,
            retests_used,
            final_decision: FinalDecision::EnvironmentDrift(reason=drift_reason),
            summary: "Holdout rejected: EnvironmentDrift (\{holdout_cases.length()} private cases).",
          }
        }
      }
    }
  }
  let suite_hash = compute_holdout_suite_hash(holdout_cases)
  let dev_ids : Map[String, Bool] = Map([])
  for c in self.config.cases {
    dev_ids[c.case_id] = true
  }
  let mut has_overlap = false
  for hc in holdout_cases {
    if dev_ids.contains(hc.case_id) {
      has_overlap = true
      break
    }
  }
  let expected_suite_hash = match hp.suite_hash {
    Some(expected) if !@gate.is_blank(expected) => Some(expected)
    _ => self.pinned_holdout_suite_hash
  }
  let suite_hash_mismatch = match expected_suite_hash {
    Some(expected) => expected != suite_hash
    None => false
  }
  let manifest_mismatch = match hp.manifest_sha256 {
    Some(expected_m) if !@gate.is_blank(expected_m) =>
      match manifest_sha256 {
        Some(actual_m) if !@gate.is_blank(actual_m) => actual_m != expected_m
        _ => true
      }
    _ => false
  }
  let mut verdict : @ledger.HoldoutVerdict = Pass
  let mut category : @ledger.HoldoutCategory = Passed
  if has_overlap {
    verdict = Reject
    category = DevHoldoutOverlap
  } else if holdout_cases.length() < hp.min_cases {
    verdict = Reject
    category = InsufficientHoldoutCases
  } else if suite_hash_mismatch || manifest_mismatch {
    verdict = Reject
    category = SuiteHashMismatch
  } else {
    let mut has_acc_fail = false
    let mut has_unverified = false
    let mut has_case_regress = false
    let mut has_tail_regress = false
    let mut has_drift = false
    let mut has_insufficient = false
    let mut has_tail_spike = false
    let mut has_uncertain = false
    let mut w_sq_sum = 0.0
    let mut w_infl_sq_sum = 0.0
    let warmup = self.config.aba.effective_warmup_drop()
    for hc in holdout_cases {
      let acc = hc.effective_accuracy()
      match acc {
        Failed => has_acc_fail = true
        Unverified => if !allow_unverified { has_unverified = true }
        Passed => ()
      }
      let case_cfg : @stat.AbaConfig = {
        ..self.config.aba,
        require_significance: false,
        max_regression_ratio: hp.max_case_regression_ratio,
        seed: @stat.derive_seed(self.config.aba.seed, "holdout:" + hc.case_id),
      }
      let aba = @stat.evaluate_aba(hc.a1, hc.b, hc.a2, config=case_cfg) catch {
        err => raise EngineError::StatFailure(err)
      }
      if aba.verdict is InsufficientEvidence {
        has_insufficient = true
      } else if aba.drift_exceeded {
        has_drift = true
      } else {
        let t1 = @stat.drop_warmup(hc.a1, warmup) catch {
          err => raise EngineError::StatFailure(err)
        }
        let tb = @stat.drop_warmup(hc.b, warmup) catch {
          err => raise EngineError::StatFailure(err)
        }
        let t2 = @stat.drop_warmup(hc.a2, warmup) catch {
          err => raise EngineError::StatFailure(err)
        }
        let pooled_a : Array[Double] = Array(capacity=t1.length() + t2.length())
        for v in t1 {
          pooled_a.push(v)
        }
        for v in t2 {
          pooled_a.push(v)
        }
        // 3-zone pooled-control non-inferiority Bootstrap CI (shrinks with n!)
        let ci_pool = @stat.bootstrap_diff_ci(
          pooled_a,
          tb,
          direction=self.config.direction,
          resamples=self.config.aba.bootstrap_resamples,
          confidence=1.0 - self.config.aba.alpha,
          seed=@stat.derive_seed(
            self.config.aba.seed,
            "holdout-ni:" + hc.case_id,
          ),
        ) catch {
          err => raise EngineError::StatFailure(err)
        }
        let infl = if aba.autocorr_warning {
          let rho = Double::min(aba.max_autocorr_lag1, 0.8)
          Double::min(((1.0 + rho) / (1.0 - rho)).sqrt(), 3.0)
        } else {
          1.0
        }
        w_sq_sum += hc.weight * hc.weight
        w_infl_sq_sum += hc.weight * hc.weight * infl * infl
        // Positive values denote regression for both LowerIsBetter & HigherIsBetter.
        let reg_point = -ci_pool.rel_gain.point
        let reg_low = reg_point -
          Double::max(0.0, ci_pool.rel_gain.high - ci_pool.rel_gain.point) *
          infl
        let reg_high = reg_point +
          Double::max(0.0, ci_pool.rel_gain.point - ci_pool.rel_gain.low) * infl
        if reg_low > hp.max_case_regression_ratio {
          has_case_regress = true
        } else if reg_high > hp.max_case_regression_ratio {
          has_uncertain = true
        }
        // Upper-tail mean & single-sample spike protection
        let m1 = array_mean(t1)
        let mb = array_mean(tb)
        let m2 = array_mean(t2)
        match self.config.direction {
          LowerIsBetter => {
            let ctrl_mean = Double::max(m1, m2)
            if ctrl_mean > 0.0 &&
              mb > ctrl_mean * (1.0 + hp.max_tail_regression_ratio) {
              has_tail_regress = true
            }
            let max1 = array_max(t1)
            let maxb = array_max(tb)
            let max2 = array_max(t2)
            let ctrl_max = Double::max(max1, max2)
            let ctrl_spike = Double::max(
              max1 / Double::max(aba.a1.median, 1.0e-9),
              max2 / Double::max(aba.a2.median, 1.0e-9),
            )
            let b_spike = maxb / Double::max(aba.b.median, 1.0e-9)
            let max_gate = Double::max(0.25, hp.max_tail_regression_ratio)
            if ctrl_max > 0.0 &&
              maxb > ctrl_max * (1.0 + max_gate) &&
              b_spike > Double::max(1.35, ctrl_spike * 1.25) {
              has_tail_spike = true
            }
          }
          HigherIsBetter => {
            let ctrl_mean = Double::min(m1, m2)
            if ctrl_mean > 0.0 &&
              mb < ctrl_mean * (1.0 - hp.max_tail_regression_ratio) {
              has_tail_regress = true
            }
          }
        }
      }
    }
    let mut has_agg_regress = false
    if !has_insufficient && !has_drift {
      let agg_mode = hp.scoring_mode.unwrap_or(@stat.ScoringMode::GeometricMean)
      let agg_ci = @stat.bootstrap_pooled_multi_case_ci(
        holdout_cases,
        direction=self.config.direction,
        scoring_mode=agg_mode,
        warmup_drop=warmup,
        resamples=self.config.aba.bootstrap_resamples,
        confidence=1.0 - self.config.aba.alpha,
        seed=@stat.derive_seed(self.config.aba.seed, "holdout-agg"),
      ) catch {
        err => raise EngineError::StatFailure(err)
      }
      let agg_infl = if w_sq_sum > 0.0 {
        (w_infl_sq_sum / w_sq_sum).sqrt()
      } else {
        1.0
      }
      let agg_reg_point = -agg_ci.rel_gain.point
      let agg_reg_low = agg_reg_point -
        Double::max(0.0, agg_ci.rel_gain.high - agg_ci.rel_gain.point) *
        agg_infl
      let agg_reg_high = agg_reg_point +
        Double::max(0.0, agg_ci.rel_gain.point - agg_ci.rel_gain.low) * agg_infl
      if agg_reg_low > hp.max_aggregate_regression_ratio {
        has_agg_regress = true
      } else if agg_reg_high > hp.max_aggregate_regression_ratio {
        has_uncertain = true
      }
    }
    // Priority order (never leak case IDs or numeric values!)
    if has_acc_fail {
      verdict = Reject
      category = AccuracyFailure
    } else if has_unverified {
      verdict = Reject
      category = UnverifiedAccuracy
    } else if has_case_regress {
      verdict = Reject
      category = CaseRegression
    } else if has_agg_regress {
      verdict = Reject
      category = AggregateRegression
    } else if has_tail_regress {
      verdict = Reject
      category = TailRegression
    } else if has_drift {
      verdict = Retest
      category = ControlDrift
    } else if has_tail_spike {
      verdict = Retest
      category = TailSpike
    } else if has_insufficient || has_uncertain {
      verdict = Retest
      category = UncertainBoundary
    } else {
      verdict = Pass
      category = Passed
    }
  }
  // Bound retests: escalate Retest -> Reject once max_retests is exhausted.
  if verdict is Retest && retests_used >= hp.max_retests {
    verdict = Reject
  }
  let _ = verdict_severity(verdict)
  if self.pinned_holdout_suite_hash is None &&
    !(category is DevHoldoutOverlap) &&
    !(category is InsufficientHoldoutCases) &&
    !(category is SuiteHashMismatch) &&
    !(category is EnvironmentDrift) {
    self.pinned_holdout_suite_hash = Some(suite_hash)
  }
  self.completed_job_ids[job_id] = true
  self.pending_holdout_settlement = None
  let _ = self.wal.append(
    @ledger.LedgerEventKind::HoldoutEvaluated(
      job_id~,
      hypothesis_id~,
      track~,
      verdict~,
      category~,
      case_count=holdout_cases.length(),
      suite_hash~,
    ),
    timestamp_ms~,
  )
  match verdict {
    Pass => {
      let (p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn) = pending
      let _ = self.apply_promotion(
        p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn, timestamp_ms,
      )
      {
        holdout_eval_id: job_id,
        verdict: Pass,
        category: Passed,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used,
        final_decision: FinalDecision::Promote,
        summary: "Holdout passed (\{holdout_cases.length()} private cases); candidate promoted.",
      }
    }
    Retest => {
      let next_retests = retests_used + 1
      self.holdout_retests_used = next_retests
      self.phase = EnginePhase::AwaitingHoldout(
        hypothesis_id~,
        track~,
        pending_rel_gain~,
        retests_used=next_retests,
      )
      {
        holdout_eval_id: job_id,
        verdict: Retest,
        category,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used: next_retests,
        final_decision: FinalDecision::PendingHoldout,
        summary: "Holdout requested retest (\{Repr(category)}, \{holdout_cases.length()} private cases, retest \{next_retests}/\{hp.max_retests}).",
      }
    }
    Reject => {
      let reason = "Holdout rejected (\{Repr(category)}, \{holdout_cases.length()} private cases, retests=\{retests_used})."
      self.revert_active_candidate(
        hypothesis_id, track, "holdout_rejected", reason, timestamp_ms,
      )
      {
        holdout_eval_id: job_id,
        verdict: Reject,
        category,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used,
        final_decision: FinalDecision::Revert(reason~),
        summary: reason,
      }
    }
  }
}

///|
/// One private holdout case carrying heterogeneous per-metric A-B-A sample
/// windows mapped to the frozen `ExperimentConfig.metrics` specification.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MultiObjectiveHoldoutCase {
  case_id : String
  weight : Double
  accuracy_status : @stat.AccuracyStatus?
  measurements : Array[@stat.MetricMeasurement]
  paired_binary_measurements : Array[@stat.PairedBinaryMetricMeasurement]?
}

///|
/// Compute a canonical SHA-256 suite hash over sorted `(case_id, weight)` pairs
/// for a heterogeneous multi-objective private holdout suite.
pub fn compute_mo_holdout_suite_hash(
  cases : ArrayView[MultiObjectiveHoldoutCase],
) -> String {
  let pairs : Array[(String, Double)] = []
  for c in cases {
    pairs.push((c.case_id, c.weight))
  }
  pairs.sort_by((a, b) => String::lexical_compare(a.0, b.0))
  let items : Array[Json] = []
  for p in pairs {
    items.push(
      Json::object({ "case_id": Json::string(p.0), "weight": Json::number(p.1) }),
    )
  }
  @ledger.compute_json_hash(Json::array(items))
}

///|
/// Execute the isolated, leak-free heterogeneous multi-objective Holdout
/// acceptance gate using the frozen `ExperimentConfig.metrics` directions,
/// `HardConstraint` limits, `GuardConstraint` margins, and per-objective
/// aggregate non-inferiority across private cases (never mixing units or
/// leaking private case IDs / numbers into MCP output or the WAL).
pub fn ExperimentEngine::evaluate_multi_objective_holdout(
  self : ExperimentEngine,
  holdout_cases : Array[MultiObjectiveHoldoutCase],
  job_id~ : String,
  baseline_snapshot_id? : String,
  baseline_artifact_sha256? : String,
  candidate_artifact_sha256? : String,
  dataset_sha256? : String,
  evaluator_sha256? : String,
  allow_unverified~ : Bool = false,
  environment? : @ledger.EnvironmentFingerprint,
  manifest_sha256? : String,
  timestamp_ms~ : Int64 = 0L,
) -> SanitizedHoldoutResult raise EngineError {
  guard self.config.metrics is Some(specs) else {
    raise EngineError::ConfigMismatch(
      "ExperimentConfig.metrics must be configured for evaluate_multi_objective_holdout; use evaluate_holdout for single-direction suites",
    )
  }
  guard self.phase
    is AwaitingHoldout(hypothesis_id~, track~, pending_rel_gain~, retests_used~) else {
    raise EngineError::InvalidPhase(
      expected="AwaitingHoldout",
      actual=self.phase.label(),
    )
  }
  self.validate_baseline_snapshot_id(baseline_snapshot_id)
  self.validate_eval_artifact_digests(
    hypothesis_id, baseline_artifact_sha256, candidate_artifact_sha256,
  )
  self.validate_eval_provenance_hashes(dataset_sha256, evaluator_sha256)
  guard self.pending_holdout_promotion is Some(pending) else {
    raise EngineError::NoActiveCandidate
  }
  if self.pending_holdout_settlement is Some((prev_job, _, _, _, _, _)) {
    raise EngineError::InvalidPhase(
      expected="RecoverHoldoutSettlement(job_id='\{prev_job}')",
      actual="AwaitingHoldout(unsettled HoldoutEvaluated)",
    )
  }
  guard self.config.holdout is Some(hp) && hp.enabled else {
    raise EngineError::ConfigMismatch("holdout policy is not enabled")
  }
  if @gate.is_blank(job_id) {
    raise EngineError::ConfigMismatch(
      "job_id must be non-empty on evaluate_multi_objective_holdout",
    )
  }
  if self.completed_job_ids.contains(job_id) {
    raise EngineError::ConfigMismatch(
      "job_id '\{job_id}' has already been settled; holdout re-evaluation requires a fresh unique job_id",
    )
  }
  if holdout_cases.is_empty() {
    raise EngineError::ConfigMismatch("holdout_cases must be non-empty")
  }
  // Validate duplicate case IDs, weights, and exact MetricSpec coverage BEFORE mutating state or WAL.
  let spec_ids : Map[String, Bool] = Map([])
  for s in specs {
    spec_ids[s.metric_id] = true
  }
  let seen_cases : Map[String, Bool] = Map([])
  let case_meas_maps : Array[Map[String, @stat.MetricMeasurement]] = Array(
    capacity=holdout_cases.length(),
  )
  let case_pb_maps : Array[Map[String, @stat.PairedBinaryMetricMeasurement]] = Array(
    capacity=holdout_cases.length(),
  )
  let spec_by_id : Map[String, @stat.MetricSpec] = Map([])
  for s in specs {
    spec_by_id[s.metric_id] = s
  }
  for hc in holdout_cases {
    if @gate.is_blank(hc.case_id) {
      raise EngineError::ConfigMismatch("holdout case_id must be non-empty")
    }
    if seen_cases.contains(hc.case_id) {
      raise EngineError::ConfigMismatch(
        "duplicate case_id inside holdout suite",
      )
    }
    seen_cases[hc.case_id] = true
    if !hc.weight.is_finite() || hc.weight < @stat.MIN_CASE_WEIGHT {
      raise EngineError::ConfigMismatch(
        "holdout case weights must be finite and >= \{@stat.MIN_CASE_WEIGHT}",
      )
    }
    let mmap : Map[String, @stat.MetricMeasurement] = Map([])
    for m in hc.measurements {
      if !spec_ids.contains(m.metric_id) {
        raise EngineError::ConfigMismatch(
          "holdout case references unknown metric_id '\{m.metric_id}' not in frozen ExperimentConfig.metrics",
        )
      }
      if mmap.contains(m.metric_id) {
        raise EngineError::ConfigMismatch(
          "holdout case contains duplicate measurements for metric_id '\{m.metric_id}'",
        )
      }
      mmap[m.metric_id] = m
    }
    let pmap : Map[String, @stat.PairedBinaryMetricMeasurement] = Map([])
    for pm in hc.paired_binary_measurements.unwrap_or([]) {
      guard spec_by_id.get(pm.metric_id) is Some(sp) else {
        raise EngineError::ConfigMismatch(
          "holdout case references unknown paired binary metric_id '\{pm.metric_id}' not in frozen ExperimentConfig.metrics",
        )
      }
      if mmap.contains(pm.metric_id) || pmap.contains(pm.metric_id) {
        raise EngineError::ConfigMismatch(
          "holdout case contains duplicate measurements for metric_id '\{pm.metric_id}'",
        )
      }
      if !(sp.direction is HigherIsBetter) {
        raise EngineError::ConfigMismatch(
          "paired binary holdout metric '\{pm.metric_id}' requires direction=HigherIsBetter",
        )
      }
      if sp.role is HardConstraint(..) {
        match sp.constraint_stat {
          None | Some(Median) | Some(Mean) => ()
          Some(other) =>
            raise EngineError::ConfigMismatch(
              "paired binary holdout HardConstraint metric '\{pm.metric_id}' does not support constraint_stat=\{other.label()}",
            )
        }
      }
      pmap[pm.metric_id] = pm
    }
    for s in specs {
      if !mmap.contains(s.metric_id) && !pmap.contains(s.metric_id) {
        raise EngineError::ConfigMismatch(
          "holdout case is missing measurements for configured metric_id '\{s.metric_id}'",
        )
      }
    }
    case_meas_maps.push(mmap)
    case_pb_maps.push(pmap)
  }
  // Reject mixing continuous and paired-binary modalities for the same metric across holdout cases.
  for s in specs {
    let mut saw_cont = false
    let mut saw_pb = false
    for i in 0..<holdout_cases.length() {
      if case_meas_maps[i].contains(s.metric_id) {
        saw_cont = true
      }
      if case_pb_maps[i].contains(s.metric_id) {
        saw_pb = true
      }
    }
    if saw_cont && saw_pb {
      raise EngineError::ConfigMismatch(
        "holdout cases mix continuous and paired binary measurements for metric_id '\{s.metric_id}'",
      )
    }
  }
  // Enforce cross-phase statistical modality protocol BEFORE mutating state,
  // WAL, suite_hash pin, or consuming holdout retry budget.
  let ho_warmup_chk = self.config.aba.effective_warmup_drop()
  let ho_min_eff_chk = self.config.aba.effective_min_samples()
  let resolved_modalities : Map[String, @stat.MetricModality] = Map([])
  for s in specs {
    let expected_mod : @stat.MetricModality = match s.modality {
      Some(m) => m
      None =>
        match self.pinned_metric_modalities.get(s.metric_id) {
          Some(m) => m
          None =>
            raise EngineError::ConfigMismatch(
              "metric '\{s.metric_id}' has no bound statistical modality in this legacy WAL; WAL recovery enforces the original SessionInit config fingerprint, so export the recovered snapshot/best state and start a new session with explicit MetricSpec.modality (PairedBinary | ContinuousAba | DeterministicScalar) to run new holdout evaluations",
            )
        }
    }
    resolved_modalities[s.metric_id] = expected_mod
    for i in 0..<holdout_cases.length() {
      if case_pb_maps[i].contains(s.metric_id) {
        if !(expected_mod is PairedBinary) {
          raise EngineError::ConfigMismatch(
            "holdout metric modality mismatch for '\{s.metric_id}': session protocol requires \{expected_mod.label()}, got PairedBinary",
          )
        }
      } else {
        let m = case_meas_maps[i][s.metric_id]
        match expected_mod {
          PairedBinary =>
            raise EngineError::ConfigMismatch(
              "holdout metric modality mismatch for '\{s.metric_id}': session protocol requires PairedBinary, got continuous measurements",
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
            let has_post = m.a1.length() > ho_warmup_chk &&
              m.b.length() > ho_warmup_chk &&
              m.a2.length() > ho_warmup_chk
            let below = has_post &&
              (
                m.a1.length() - ho_warmup_chk < ho_min_eff_chk ||
                m.b.length() - ho_warmup_chk < ho_min_eff_chk ||
                m.a2.length() - ho_warmup_chk < ho_min_eff_chk
              )
            if is_scalar_det && below {
              raise EngineError::ConfigMismatch(
                "holdout metric modality mismatch for '\{s.metric_id}': session protocol requires ContinuousAba (at least \{ho_min_eff_chk} post-warmup samples per window), got scalar measurement",
              )
            }
          }
          DeterministicScalar => {
            let is_scalar_det = match s.role {
              HardConstraint(..) =>
                match s.effective_constraint_stat() {
                  Max | Min | Sum => true
                  _ => false
                }
              _ => false
            }
            if !is_scalar_det {
              raise EngineError::ConfigMismatch(
                "holdout metric '\{s.metric_id}' with modality=DeterministicScalar requires HardConstraint(Max|Min|Sum)",
              )
            }
          }
        }
      }
    }
  }
  let suite_hash = compute_mo_holdout_suite_hash(holdout_cases)
  // Environment fingerprint check BEFORE evaluating holdout samples.
  if self.baseline_environment is Some(base_env) &&
    self.config.enforces_environment_match() {
    match environment {
      None =>
        raise EngineError::ConfigMismatch(
          "environment fingerprint is required because baseline environment is bound (digest=\{base_env.digest()})",
        )
      Some(cur_env) => {
        let base_digest = base_env.digest()
        let cur_digest = cur_env.digest()
        if cur_digest != base_digest {
          let diffs = @ledger.EnvironmentFingerprint::diff_fields(
            base_env, cur_env,
          )
          let drift_reason = "environment fingerprint drift: \{diffs.join(", ")}"
          let _ = self.wal.append(
            @ledger.LedgerEventKind::EnvironmentDriftDetected(
              expected_digest=base_digest,
              actual_digest=cur_digest,
              changed_fields=diffs,
            ),
            timestamp_ms~,
          )
          self.completed_job_ids[job_id] = true
          let _ = self.wal.append(
            @ledger.LedgerEventKind::HoldoutEvaluated(
              job_id~,
              hypothesis_id~,
              track~,
              verdict=Reject,
              category=EnvironmentDrift,
              case_count=holdout_cases.length(),
              suite_hash~,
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
          return {
            holdout_eval_id: job_id,
            verdict: Reject,
            category: EnvironmentDrift,
            case_count: holdout_cases.length(),
            suite_hash,
            retests_used,
            final_decision: FinalDecision::EnvironmentDrift(reason=drift_reason),
            summary: "Holdout rejected: EnvironmentDrift (\{holdout_cases.length()} private cases).",
          }
        }
      }
    }
  }
  let dev_ids : Map[String, Bool] = Map([])
  for c in self.config.cases {
    dev_ids[c.case_id] = true
  }
  for s in specs {
    dev_ids[s.metric_id] = true
  }
  let mut has_overlap = false
  for hc in holdout_cases {
    if dev_ids.contains(hc.case_id) {
      has_overlap = true
      break
    }
  }
  let expected_suite_hash = match hp.suite_hash {
    Some(expected) if !@gate.is_blank(expected) => Some(expected)
    _ => self.pinned_holdout_suite_hash
  }
  let suite_hash_mismatch = match expected_suite_hash {
    Some(expected) => expected != suite_hash
    None => false
  }
  let manifest_mismatch = match hp.manifest_sha256 {
    Some(expected_m) if !@gate.is_blank(expected_m) =>
      match manifest_sha256 {
        Some(actual_m) if !@gate.is_blank(actual_m) => actual_m != expected_m
        _ => true
      }
    _ => false
  }
  let mut verdict : @ledger.HoldoutVerdict = Pass
  let mut category : @ledger.HoldoutCategory = Passed
  if has_overlap {
    verdict = Reject
    category = DevHoldoutOverlap
  } else if holdout_cases.length() < hp.min_cases {
    verdict = Reject
    category = InsufficientHoldoutCases
  } else if suite_hash_mismatch || manifest_mismatch {
    verdict = Reject
    category = SuiteHashMismatch
  } else {
    let mut has_acc_fail = false
    let mut has_unverified = false
    let mut has_case_regress = false
    let mut has_agg_regress = false
    let mut has_tail_regress = false
    let mut has_drift = false
    let mut has_insufficient = false
    let mut has_tail_spike = false
    let mut has_uncertain = false
    let warmup = self.config.aba.effective_warmup_drop()
    let confidence = 1.0 - self.config.aba.alpha
    let min_eff = self.config.aba.effective_min_samples()
    let obj_w_sq : Map[String, Double] = Map([])
    let obj_w_infl_sq : Map[String, Double] = Map([])
    let sum_samples_by_metric : Map[String, Array[Double]] = Map([])
    let pb_pooled_by_metric : Map[
      String,
      (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Double),
    ] = Map([])
    // Canonical lexicographical case order for 100% order-invariant Sum & pooling.
    let order_idx : Array[Int32] = Array(capacity=holdout_cases.length())
    for i in 0..<holdout_cases.length() {
      order_idx.push(i)
    }
    order_idx.sort_by((a, b) => {
      String::lexical_compare(
        holdout_cases[a].case_id,
        holdout_cases[b].case_id,
      )
    })
    for i in order_idx {
      let hc = holdout_cases[i]
      let acc = hc.accuracy_status.unwrap_or(Unverified)
      match acc {
        Failed => has_acc_fail = true
        Unverified => if !allow_unverified { has_unverified = true }
        Passed => ()
      }
      let mmap = case_meas_maps[i]
      let pmap = case_pb_maps[i]
      for s in specs {
        if pmap.get(s.metric_id) is Some(pm) {
          let pb_max_reg = match s.role {
            GuardConstraint(max_regression_ratio~) => max_regression_ratio
            _ => hp.max_case_regression_ratio
          }
          let pb_res = match pm.union_items {
            Some(u) =>
              @stat.evaluate_paired_binary_counts(
                pm.counts,
                alpha=self.config.aba.alpha,
                min_abs_gain=s.min_abs_gain,
                max_regression=pb_max_reg,
                union_items=u,
                missing_in_candidate=pm.missing_in_candidate.unwrap_or(0),
                missing_in_baseline=pm.missing_in_baseline.unwrap_or(0),
                min_coverage=pm.min_coverage.unwrap_or(1.0),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
            None =>
              @stat.evaluate_paired_binary_counts(
                pm.counts,
                alpha=self.config.aba.alpha,
                min_abs_gain=s.min_abs_gain,
                max_regression=pb_max_reg,
                missing_in_candidate=pm.missing_in_candidate.unwrap_or(0),
                missing_in_baseline=pm.missing_in_baseline.unwrap_or(0),
                min_coverage=pm.min_coverage.unwrap_or(1.0),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
          }
          if pb_res.verdict is InsufficientEvidence ||
            pb_res.verdict is IncompleteDataset {
            has_insufficient = true
          } else {
            let base_denom = Double::max(pb_res.baseline_pass_rate, 1.0e-12)
            let reg_low = -pb_res.ci_high / base_denom
            let reg_high = -pb_res.ci_low / base_denom
            match s.role {
              HardConstraint(limit~) => {
                let cand_pass = pb_res.counts.both_pass +
                  pb_res.counts.cand_only_pass
                let ci = @stat.wilson_proportion_ci(
                  cand_pass,
                  pb_res.total,
                  confidence~,
                ) catch {
                  err => raise EngineError::StatFailure(err)
                }
                if ci.high < limit {
                  has_case_regress = true
                } else if ci.low < limit {
                  has_uncertain = true
                }
              }
              GuardConstraint(max_regression_ratio~) =>
                if reg_low > max_regression_ratio {
                  has_case_regress = true
                } else if reg_high > max_regression_ratio {
                  has_uncertain = true
                }
              Objective => {
                if reg_low > hp.max_case_regression_ratio {
                  has_case_regress = true
                } else if reg_high > hp.max_case_regression_ratio {
                  has_uncertain = true
                }
                let prev = pb_pooled_by_metric
                  .get(s.metric_id)
                  .unwrap_or((0, 0, 0, 0, 0, 0, 0, 1.0))
                let cov_min = Double::min(
                  prev.7,
                  pm.min_coverage.unwrap_or(1.0),
                )
                pb_pooled_by_metric[s.metric_id] = (
                  prev.0 + pm.counts.both_pass,
                  prev.1 + pm.counts.base_only_pass,
                  prev.2 + pm.counts.cand_only_pass,
                  prev.3 + pm.counts.both_fail,
                  prev.4 + pb_res.union_items,
                  prev.5 + pb_res.missing_in_candidate,
                  prev.6 + pb_res.missing_in_baseline,
                  cov_min,
                )
              }
            }
          }
          continue
        }
        let m = mmap[s.metric_id]
        let expected_mod = resolved_modalities[s.metric_id]
        let use_scalar = expected_mod is DeterministicScalar &&
          !m.a1.is_empty() &&
          !m.b.is_empty() &&
          !m.a2.is_empty()
        let _ = min_eff
        if use_scalar {
          let t1 = m.a1
          let tb = m.b
          let t2 = m.a2
          let m1 = @stat.median(t1) catch {
            err => raise EngineError::StatFailure(err)
          }
          let m2 = @stat.median(t2) catch {
            err => raise EngineError::StatFailure(err)
          }
          let denom = Double::max(m1.abs(), 1.0e-12)
          if (m2 - m1).abs() / denom > self.config.aba.max_drift_ratio {
            has_drift = true
          } else {
            guard s.role is HardConstraint(limit~) else { continue }
            let eff_stat = s.effective_constraint_stat()
            if eff_stat is Sum {
              let bucket = match sum_samples_by_metric.get(s.metric_id) {
                Some(xs) => xs
                None => {
                  let xs : Array[Double] = []
                  sum_samples_by_metric[s.metric_id] = xs
                  xs
                }
              }
              for v in tb {
                bucket.push(v)
              }
            } else {
              let (st, _) = @stat.evaluate_hard_constraint(
                tb,
                s.direction,
                limit,
                stat=eff_stat,
                confidence~,
                seed=@stat.derive_seed(
                  self.config.aba.seed,
                  "mo-ho-hard-scalar:\{hc.case_id}:\{s.metric_id}",
                ),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
              match st {
                Violated => has_case_regress = true
                Uncertain => has_uncertain = true
                _ => ()
              }
            }
          }
          continue
        }
        let m_cfg : @stat.AbaConfig = {
          ..self.config.aba,
          direction: s.direction,
          require_significance: false,
          max_regression_ratio: hp.max_case_regression_ratio,
          seed: @stat.derive_seed(
            self.config.aba.seed,
            "mo-holdout:\{hc.case_id}:\{s.metric_id}",
          ),
        }
        let aba = @stat.evaluate_aba(m.a1, m.b, m.a2, config=m_cfg) catch {
          err => raise EngineError::StatFailure(err)
        }
        if aba.verdict is InsufficientEvidence {
          has_insufficient = true
        } else if aba.drift_exceeded {
          has_drift = true
        } else {
          let t1 = @stat.drop_warmup(m.a1, warmup) catch {
            err => raise EngineError::StatFailure(err)
          }
          let tb = @stat.drop_warmup(m.b, warmup) catch {
            err => raise EngineError::StatFailure(err)
          }
          let t2 = @stat.drop_warmup(m.a2, warmup) catch {
            err => raise EngineError::StatFailure(err)
          }
          let infl = if aba.autocorr_warning {
            let rho = Double::min(aba.max_autocorr_lag1, 0.8)
            Double::min(((1.0 + rho) / (1.0 - rho)).sqrt(), 3.0)
          } else {
            1.0
          }
          match s.role {
            HardConstraint(limit~) => {
              let eff_stat = s.effective_constraint_stat()
              if eff_stat is Sum {
                let bucket = match sum_samples_by_metric.get(s.metric_id) {
                  Some(xs) => xs
                  None => {
                    let xs : Array[Double] = []
                    sum_samples_by_metric[s.metric_id] = xs
                    xs
                  }
                }
                for v in tb {
                  bucket.push(v)
                }
              } else {
                let (st, _) = @stat.evaluate_hard_constraint(
                  tb,
                  s.direction,
                  limit,
                  stat=eff_stat,
                  autocorr_inflation=infl,
                  resamples=self.config.aba.bootstrap_resamples,
                  confidence~,
                  seed=@stat.derive_seed(
                    self.config.aba.seed,
                    "mo-ho-hard:\{hc.case_id}:\{s.metric_id}",
                  ),
                ) catch {
                  err => raise EngineError::StatFailure(err)
                }
                match st {
                  Violated => has_case_regress = true
                  Uncertain => has_uncertain = true
                  _ => ()
                }
              }
            }
            GuardConstraint(max_regression_ratio~) => {
              let pooled_a : Array[Double] = Array(
                capacity=t1.length() + t2.length(),
              )
              for v in t1 {
                pooled_a.push(v)
              }
              for v in t2 {
                pooled_a.push(v)
              }
              let ci_pool = @stat.bootstrap_diff_ci(
                pooled_a,
                tb,
                direction=s.direction,
                resamples=self.config.aba.bootstrap_resamples,
                confidence~,
                seed=@stat.derive_seed(
                  self.config.aba.seed,
                  "mo-ho-guard:\{hc.case_id}:\{s.metric_id}",
                ),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
              let reg_point = -ci_pool.rel_gain.point
              let reg_low = reg_point -
                Double::max(0.0, ci_pool.rel_gain.high - ci_pool.rel_gain.point) *
                infl
              let reg_high = reg_point +
                Double::max(0.0, ci_pool.rel_gain.point - ci_pool.rel_gain.low) *
                infl
              if reg_low > max_regression_ratio {
                has_case_regress = true
              } else if reg_high > max_regression_ratio {
                has_uncertain = true
              }
            }
            Objective => {
              let pooled_a : Array[Double] = Array(
                capacity=t1.length() + t2.length(),
              )
              for v in t1 {
                pooled_a.push(v)
              }
              for v in t2 {
                pooled_a.push(v)
              }
              let ci_pool = @stat.bootstrap_diff_ci(
                pooled_a,
                tb,
                direction=s.direction,
                resamples=self.config.aba.bootstrap_resamples,
                confidence~,
                seed=@stat.derive_seed(
                  self.config.aba.seed,
                  "mo-ho-obj:\{hc.case_id}:\{s.metric_id}",
                ),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
              let prev_w = obj_w_sq.get(s.metric_id).unwrap_or(0.0)
              let prev_wi = obj_w_infl_sq.get(s.metric_id).unwrap_or(0.0)
              obj_w_sq[s.metric_id] = prev_w + hc.weight * hc.weight
              obj_w_infl_sq[s.metric_id] = prev_wi +
                hc.weight * hc.weight * infl * infl
              let reg_point = -ci_pool.rel_gain.point
              let reg_low = reg_point -
                Double::max(0.0, ci_pool.rel_gain.high - ci_pool.rel_gain.point) *
                infl
              let reg_high = reg_point +
                Double::max(0.0, ci_pool.rel_gain.point - ci_pool.rel_gain.low) *
                infl
              if reg_low > hp.max_case_regression_ratio {
                has_case_regress = true
              } else if reg_high > hp.max_case_regression_ratio {
                has_uncertain = true
              }
              let m1 = array_mean(t1)
              let mb = array_mean(tb)
              let m2 = array_mean(t2)
              match s.direction {
                LowerIsBetter => {
                  let ctrl_mean = Double::max(m1, m2)
                  if ctrl_mean > 0.0 &&
                    mb > ctrl_mean * (1.0 + hp.max_tail_regression_ratio) {
                    has_tail_regress = true
                  }
                  let max1 = array_max(t1)
                  let maxb = array_max(tb)
                  let max2 = array_max(t2)
                  let ctrl_max = Double::max(max1, max2)
                  let ctrl_spike = Double::max(
                    max1 / Double::max(aba.a1.median, 1.0e-9),
                    max2 / Double::max(aba.a2.median, 1.0e-9),
                  )
                  let b_spike = maxb / Double::max(aba.b.median, 1.0e-9)
                  let max_gate = Double::max(0.25, hp.max_tail_regression_ratio)
                  if ctrl_max > 0.0 &&
                    maxb > ctrl_max * (1.0 + max_gate) &&
                    b_spike > Double::max(1.35, ctrl_spike * 1.25) {
                    has_tail_spike = true
                  }
                }
                HigherIsBetter => {
                  let ctrl_mean = Double::min(m1, m2)
                  if ctrl_mean > 0.0 &&
                    mb < ctrl_mean * (1.0 - hp.max_tail_regression_ratio) {
                    has_tail_regress = true
                  }
                }
              }
            }
          }
        }
      }
    }
    // Suite-wide Sum HardConstraint checks (partition-invariant across 1x42 vs 3x14).
    if !has_insufficient && !has_drift {
      for s in specs {
        if s.role is HardConstraint(limit~) &&
          s.effective_constraint_stat() is Sum {
          match sum_samples_by_metric.get(s.metric_id) {
            Some(all_tb) if !all_tb.is_empty() => {
              let (st, _) = @stat.evaluate_hard_constraint(
                all_tb,
                s.direction,
                limit,
                stat=Sum,
                confidence~,
                seed=@stat.derive_seed(
                  self.config.aba.seed,
                  "mo-ho-hard-sum:\{s.metric_id}",
                ),
              ) catch {
                err => raise EngineError::StatFailure(err)
              }
              match st {
                Violated => has_case_regress = true
                Uncertain => has_uncertain = true
                _ => ()
              }
            }
            _ => ()
          }
        }
      }
    }
    // Per-objective aggregate non-inferiority (runs for 1..N cases; never mixes units across metrics!)
    if !has_insufficient && !has_drift {
      let agg_mode = hp.scoring_mode.unwrap_or(@stat.ScoringMode::GeometricMean)
      for s in specs {
        if !(s.role is Objective) {
          continue
        }
        if pb_pooled_by_metric.get(s.metric_id)
          is Some((n11, n10, n01, n00, u_tot, miss_c, miss_b, cov_min)) {
          let pooled_pb = @stat.evaluate_paired_binary_counts(
            {
              both_pass: n11,
              base_only_pass: n10,
              cand_only_pass: n01,
              both_fail: n00,
            },
            alpha=self.config.aba.alpha,
            min_abs_gain=s.min_abs_gain,
            max_regression=hp.max_aggregate_regression_ratio,
            union_items=u_tot,
            missing_in_candidate=miss_c,
            missing_in_baseline=miss_b,
            min_coverage=cov_min,
          ) catch {
            err => raise EngineError::StatFailure(err)
          }
          if pooled_pb.verdict is InsufficientEvidence ||
            pooled_pb.verdict is IncompleteDataset {
            has_insufficient = true
          } else {
            let base_denom = Double::max(pooled_pb.baseline_pass_rate, 1.0e-12)
            let agg_reg_low = -pooled_pb.ci_high / base_denom
            let agg_reg_high = -pooled_pb.ci_low / base_denom
            if agg_reg_low > hp.max_aggregate_regression_ratio {
              has_agg_regress = true
            } else if agg_reg_high > hp.max_aggregate_regression_ratio {
              has_uncertain = true
            }
          }
          continue
        }
        let obj_cases : Array[@stat.CaseMeasurement] = Array(
          capacity=holdout_cases.length(),
        )
        for i in order_idx {
          let hc = holdout_cases[i]
          let m = case_meas_maps[i][s.metric_id]
          obj_cases.push({
            case_id: hc.case_id,
            weight: hc.weight,
            role: Primary,
            accuracy_passed: true,
            accuracy_status: Some(Passed),
            max_regression_ratio: hp.max_case_regression_ratio,
            a1: m.a1,
            b: m.b,
            a2: m.a2,
          })
        }
        let agg_ci = @stat.bootstrap_pooled_multi_case_ci(
          obj_cases,
          direction=s.direction,
          scoring_mode=agg_mode,
          warmup_drop=warmup,
          resamples=self.config.aba.bootstrap_resamples,
          confidence~,
          seed=@stat.derive_seed(
            self.config.aba.seed,
            "mo-holdout-agg:\{s.metric_id}",
          ),
        ) catch {
          err => raise EngineError::StatFailure(err)
        }
        let w_sq = obj_w_sq.get(s.metric_id).unwrap_or(0.0)
        let wi_sq = obj_w_infl_sq.get(s.metric_id).unwrap_or(0.0)
        let agg_infl = if w_sq > 0.0 { (wi_sq / w_sq).sqrt() } else { 1.0 }
        let agg_reg_point = -agg_ci.rel_gain.point
        let agg_reg_low = agg_reg_point -
          Double::max(0.0, agg_ci.rel_gain.high - agg_ci.rel_gain.point) *
          agg_infl
        let agg_reg_high = agg_reg_point +
          Double::max(0.0, agg_ci.rel_gain.point - agg_ci.rel_gain.low) *
          agg_infl
        if agg_reg_low > hp.max_aggregate_regression_ratio {
          has_agg_regress = true
        } else if agg_reg_high > hp.max_aggregate_regression_ratio {
          has_uncertain = true
        }
      }
    }
    // Priority order (never leak private case IDs, metric IDs, or values!)
    if has_acc_fail {
      verdict = Reject
      category = AccuracyFailure
    } else if has_unverified {
      verdict = Reject
      category = UnverifiedAccuracy
    } else if has_case_regress {
      verdict = Reject
      category = CaseRegression
    } else if has_agg_regress {
      verdict = Reject
      category = AggregateRegression
    } else if has_tail_regress {
      verdict = Reject
      category = TailRegression
    } else if has_drift {
      verdict = Retest
      category = ControlDrift
    } else if has_tail_spike {
      verdict = Retest
      category = TailSpike
    } else if has_insufficient || has_uncertain {
      verdict = Retest
      category = UncertainBoundary
    } else {
      verdict = Pass
      category = Passed
    }
  }
  if verdict is Retest && retests_used >= hp.max_retests {
    verdict = Reject
  }
  let _ = verdict_severity(verdict)
  if self.pinned_holdout_suite_hash is None &&
    !(category is DevHoldoutOverlap) &&
    !(category is InsufficientHoldoutCases) &&
    !(category is SuiteHashMismatch) &&
    !(category is EnvironmentDrift) {
    self.pinned_holdout_suite_hash = Some(suite_hash)
  }
  self.completed_job_ids[job_id] = true
  self.pending_holdout_settlement = None
  let _ = self.wal.append(
    @ledger.LedgerEventKind::HoldoutEvaluated(
      job_id~,
      hypothesis_id~,
      track~,
      verdict~,
      category~,
      case_count=holdout_cases.length(),
      suite_hash~,
    ),
    timestamp_ms~,
  )
  match verdict {
    Pass => {
      let (p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn) = pending
      let _ = self.apply_promotion(
        p_hyp, p_track, p_base, p_cand, p_rel, p_medians, p_bn, timestamp_ms,
      )
      {
        holdout_eval_id: job_id,
        verdict: Pass,
        category: Passed,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used,
        final_decision: FinalDecision::Promote,
        summary: "Multi-objective Holdout passed (\{holdout_cases.length()} private cases); candidate promoted.",
      }
    }
    Retest => {
      let next_retests = retests_used + 1
      self.holdout_retests_used = next_retests
      self.phase = EnginePhase::AwaitingHoldout(
        hypothesis_id~,
        track~,
        pending_rel_gain~,
        retests_used=next_retests,
      )
      {
        holdout_eval_id: job_id,
        verdict: Retest,
        category,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used: next_retests,
        final_decision: FinalDecision::PendingHoldout,
        summary: "Multi-objective Holdout requested retest (\{Repr(category)}, \{holdout_cases.length()} private cases, retest \{next_retests}/\{hp.max_retests}).",
      }
    }
    Reject => {
      let reason = "Multi-objective Holdout rejected (\{Repr(category)}, \{holdout_cases.length()} private cases, retests=\{retests_used})."
      self.revert_active_candidate(
        hypothesis_id, track, "holdout_rejected", reason, timestamp_ms,
      )
      {
        holdout_eval_id: job_id,
        verdict: Reject,
        category,
        case_count: holdout_cases.length(),
        suite_hash,
        retests_used,
        final_decision: FinalDecision::Revert(reason~),
        summary: reason,
      }
    }
  }
}
