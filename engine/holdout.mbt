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
  allow_unverified~ : Bool = false,
  environment? : @ledger.EnvironmentFingerprint,
  timestamp_ms~ : Int64 = 0L,
) -> SanitizedHoldoutResult raise EngineError {
  guard self.phase
    is AwaitingHoldout(hypothesis_id~, track~, pending_rel_gain~, retests_used~) else {
    raise EngineError::InvalidPhase(
      expected="AwaitingHoldout",
      actual=self.phase.label(),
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
  let suite_hash_mismatch = match hp.suite_hash {
    Some(expected) if !@gate.is_blank(expected) => expected != suite_hash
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
  } else if suite_hash_mismatch {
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
