///|
/// Session-aware pre-execution feasibility & sample-size plan returned by
/// `ExperimentEngine::plan_evaluation`, `evalloop plan`, and MCP
/// `evalloop_plan_evaluation`.
///
/// Explicitly separates statistical feasibility (`statistically_feasible`) from
/// lifecycle/job-execution state (`can_start_new_job`, `can_settle_active_job`,
/// `budget_available`, `accuracy_verification_configured`) so agents know
/// unambiguously what action to take next.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SessionEvalPlan {
  session_id : String
  phase : String
  evals_used : Int32
  evals_remaining : Int32
  alpha_budget : Double
  alpha_spent : Double
  next_eval_alpha : Double
  require_significance : Bool
  min_abs_gain : Double
  min_rel_gain : Double
  cases_count : Int32
  primary_cases_count : Int32
  abba_compatible : Bool
  statistically_feasible : Bool
  can_start_new_job : Bool
  can_settle_active_job : Bool
  budget_available : Bool
  accuracy_verification_configured : Bool
  estimated_suite_command_runs : Int32
  recommended_suite_command_runs : Int32
  stat_plan : @stat.EvaluationPlan
  ready_to_run : Bool
  warnings : Array[String]
  summary : String
}

///|
/// Authoritative shared resolution of `(planned_raw_units, enforced_min_effective_units, warmup_drop)`
/// for a session and protocol, respecting the frozen `ExperimentConfig`.
/// Shared by `ExperimentEngine::plan_evaluation`, `evalloop plan`, MCP
/// `evalloop_plan_evaluation`, and `evalloop exec-aba --run-dir` so planner and
/// executor always apply identical defaults and frozen minimum floors.
pub fn ExperimentEngine::resolve_eval_units(
  self : ExperimentEngine,
  protocol : String,
  planned_units? : Int32,
  min_required_units? : Int32,
) -> (Int32, Int32, Int32, String?) raise EngineError {
  let proto = protocol.trim().to_lower().to_owned()
  if proto != "abba" && proto != "aba" {
    raise EngineError::ConfigMismatch(
      "resolve_eval_units protocol must be 'abba' or 'aba' (got '\{protocol}')",
    )
  }
  if proto == "abba" {
    let min_req = match min_required_units {
      Some(m) => if m < 2 { 2 } else { m }
      None => 4
    }
    let default_raw = if min_req > 6 { min_req } else { 6 }
    let raw_planned = planned_units.unwrap_or(default_raw)
    (raw_planned, min_req, 0, None)
  } else {
    let warmup_drop = self.config.aba.effective_warmup_drop()
    let frozen_min_eff = self.config.aba.effective_min_samples()
    let (enforced_min_eff, override_warn) = match min_required_units {
      Some(req_min) if req_min < frozen_min_eff =>
        (
          frozen_min_eff,
          Some(
            "requested min_required_units=\{req_min} is below frozen config min_samples_per_window=\{frozen_min_eff}; enforcing frozen minimum \{frozen_min_eff}",
          ),
        )
      Some(req_min) => (req_min, None)
      None => (frozen_min_eff, None)
    }
    let min_raw_needed = enforced_min_eff + warmup_drop
    let default_raw = if min_raw_needed > 6 { min_raw_needed } else { 6 }
    let raw_planned = planned_units.unwrap_or(default_raw)
    (raw_planned, enforced_min_eff, warmup_drop, override_warn)
  }
}

///|
/// Inspect the active `ExperimentEngine`'s remaining budget, current
/// alpha-spending step, frozen `warmup_drop` & `min_samples_per_window`,
/// Primary case Holm-Bonferroni multiplicity, protocol compatibility, lifecycle
/// phase readiness, accuracy-check readiness, and exact/asymptotic minimum
/// achievable p-value BEFORE spending compute on a benchmark run.
pub fn ExperimentEngine::plan_evaluation(
  self : ExperimentEngine,
  protocol~ : String = "abba",
  planned_units? : Int32,
  min_required_units? : Int32,
  warmup_runs~ : Int32 = 1,
  accuracy_configured~ : Bool = false,
) -> SessionEvalPlan raise EngineError {
  let proto = protocol.trim().to_lower().to_owned()
  if proto != "abba" && proto != "aba" {
    raise EngineError::ConfigMismatch(
      "plan_evaluation protocol must be 'abba' or 'aba' (got '\{protocol}')",
    )
  }
  let (units, min_req, warmup_drop, min_override_warn) = match
    (planned_units, min_required_units) {
    (Some(u), Some(m)) =>
      self.resolve_eval_units(proto, planned_units=u, min_required_units=m)
    (Some(u), None) => self.resolve_eval_units(proto, planned_units=u)
    (None, Some(m)) => self.resolve_eval_units(proto, min_required_units=m)
    (None, None) => self.resolve_eval_units(proto)
  }
  let next_alpha = self.next_eval_alpha()
  let eff_alpha = if self.config.aba.require_significance {
    next_alpha
  } else {
    self.config.aba.alpha
  }
  let mut primary_count = 0
  for c in self.config.cases {
    if c.role is Primary {
      primary_count += 1
    }
  }
  let effective_req_sig = if proto == "abba" {
    true
  } else {
    self.config.aba.require_significance
  }
  let stat_plan = @stat.plan_statistical_evaluation(
    protocol=proto,
    alpha=eff_alpha,
    require_significance=effective_req_sig,
    planned_units=units,
    min_required_units=min_req,
    warmup_runs~,
    warmup_drop~,
    primary_cases=if proto == "abba" { 1 } else { primary_count },
  ) catch {
    err => raise EngineError::StatFailure(err)
  }
  let abba_ok = self.config.cases.length() == 1 &&
    self.config.cases[0].role is Primary
  let evals_rem = if self.config.max_evals > self.evals_used {
    self.config.max_evals - self.evals_used
  } else {
    0
  }
  let can_settle_active = self.phase is Evaluating(..)
  let phase_allows_start = match self.phase {
    PendingCandidate(..) | Fixing(..) | AwaitingConfirmation(..) => true
    _ => false
  }
  let budget_available = evals_rem > 0 || can_settle_active
  let can_start_new = phase_allows_start && evals_rem > 0
  let statistically_feasible = stat_plan.significance_reachable &&
    (proto != "abba" || abba_ok)
  let warnings : Array[String] = []
  if min_override_warn is Some(w) {
    warnings.push(w)
  }
  for w in stat_plan.warnings {
    warnings.push(w)
  }
  if proto == "abba" && !abba_ok {
    warnings.push(
      "ABBA single-case runner is incompatible with this session (\{self.config.cases.length()} cases configured); use protocol='aba' (evaluate_aba) instead",
    )
  }
  match self.phase {
    Uninitialized =>
      warnings.push(
        "session is Uninitialized; call calibrate_baseline() and propose() before running an evaluation",
      )
    Ready =>
      warnings.push(
        "session is in Ready phase with no active candidate; call propose() before running an evaluation",
      )
    AwaitingConfirmation(hypothesis_id~, ..) =>
      warnings.push(
        "session is in AwaitingConfirmation for '\{hypothesis_id}'; call start_eval() first to claim a fresh confirmation job_id before submitting measurements",
      )
    AwaitingHoldout(hypothesis_id~, ..) =>
      warnings.push(
        "session is in AwaitingHoldout for '\{hypothesis_id}'; run private holdout evaluation (evaluate_holdout / evalloop holdout) instead of starting a new dev evaluation",
      )
    Evaluating(job_id~, ..) =>
      if evals_rem == 0 {
        warnings.push(
          "final evaluation slot is already reserved by active job '\{job_id}'; settle this job with --job-id \{job_id} (no additional new jobs remain)",
        )
      }
    Halted(reason~) => warnings.push("session is already Halted: \{reason}")
    PendingCandidate(..) | Fixing(..) =>
      if evals_rem <= 0 {
        warnings.push(
          "evaluation budget exhausted (\{self.evals_used}/\{self.config.max_evals}); cannot start a new evaluation job",
        )
      }
  }
  if !accuracy_configured {
    warnings.push(
      "accuracy verification is not marked configured; default accuracy_status=Unverified blocks promotion unless --check-stdout-match, --verify-cmd, or explicit accuracy_status=Passed is supplied",
    )
  }
  let cases_n = self.config.cases.length()
  let est_suite_runs = stat_plan.estimated_command_runs * cases_n
  let rec_suite_runs = stat_plan.recommended_command_runs * cases_n
  let ready = statistically_feasible && (can_start_new || can_settle_active)
  let p_disp = if proto == "aba" && primary_count > 1 {
    "holm_p_min=\{@stat.fmt_fixed(stat_plan.min_possible_holm_p, 6)} (\{primary_count} Primary)"
  } else {
    "p_min=\{@stat.fmt_fixed(stat_plan.min_possible_p, 6)}"
  }
  let run_disp = if cases_n > 1 {
    "est_runs=\{stat_plan.estimated_command_runs}/case (\{est_suite_runs} suite total)"
  } else {
    "est_runs=\{stat_plan.estimated_command_runs}"
  }
  let summary = if ready {
    let mode_lbl = if can_settle_active {
      "settle active job"
    } else {
      "start job"
    }
    "Ready to \{mode_lbl} (\{proto}): alpha=\{@stat.fmt_fixed(eff_alpha, 6)}, raw=\{units}, effective=\{stat_plan.effective_units}, \{p_disp}, \{run_disp}"
  } else {
    "Action required (\{proto}, phase=\{self.phase.semantic_label()}): alpha=\{@stat.fmt_fixed(eff_alpha, 6)}, raw=\{units}, effective=\{stat_plan.effective_units}, \{p_disp}, min_reachable=\{stat_plan.min_reachable_units}, recommended=\{stat_plan.recommended_units} (\{rec_suite_runs} suite runs)"
  }
  {
    session_id: self.config.session_id,
    phase: self.phase.semantic_label(),
    evals_used: self.evals_used,
    evals_remaining: evals_rem,
    alpha_budget: self.config.aba.alpha,
    alpha_spent: self.alpha_spent,
    next_eval_alpha: next_alpha,
    require_significance: self.config.aba.require_significance,
    min_abs_gain: self.config.aba.min_abs_gain,
    min_rel_gain: self.config.aba.min_rel_gain,
    cases_count: cases_n,
    primary_cases_count: primary_count,
    abba_compatible: abba_ok,
    statistically_feasible,
    can_start_new_job: can_start_new,
    can_settle_active_job: can_settle_active,
    budget_available,
    accuracy_verification_configured: accuracy_configured,
    estimated_suite_command_runs: est_suite_runs,
    recommended_suite_command_runs: rec_suite_runs,
    stat_plan,
    ready_to_run: ready,
    warnings,
    summary,
  }
}
