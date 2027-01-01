///|
/// Root-cause failure category produced by read-only ledger forensics.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum FailureCategory {
  WithinNoise
  GuardRegression
  AccuracyFailure
  DriftIncident
  EnvironmentDrift
  HoldoutRejection
  MechanismMismatch
  GateRejection
  BuildOrRuntimeFailure
}

///|
/// Per-track diagnostic rollup computed from the WAL.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct TrackDiagnostic {
  track : String
  wins : Int32
  no_gain_count : Int32
  regress_count : Int32
  accuracy_fail_count : Int32
  gate_reject_count : Int32
  locked : Bool
  dominant_failure : FailureCategory?
  recommendation : String
}

///|
/// Complete read-only forensic report of an experiment session.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SessionDiagnostics {
  session_id : String
  wal_integrity_ok : Bool
  total_trials : Int32
  drift_incidents : Int32
  track_diagnostics : Array[TrackDiagnostic]
  next_actions : Array[String]
}

///|
/// Replay the engine's WAL to diagnose why tracks failed or locked and generate
/// actionable guidance for the AI agent or human operator.
pub fn diagnose_session(engine : ExperimentEngine) -> SessionDiagnostics {
  let summary = @ledger.replay_entries(engine.wal.entries)
  let wal_ok = @ledger.verify_integrity(engine.wal.entries)
  let mut drift_incidents = 0
  let mut env_drift_incidents = 0
  let track_diags : Array[TrackDiagnostic] = []
  let next_actions : Array[String] = []
  for policy in engine.config.gate.tracks {
    let mut wins = 0
    let mut no_gain = 0
    let mut regress = 0
    let mut holdout_rej = 0
    let mut mech_mismatch = 0
    let mut acc_fail = 0
    let mut gate_rej = 0
    let mut build_fail = 0
    for t in summary.trials {
      if t.track == policy.name {
        if t.verdict == "promoted" || t.verdict == "pareto_tradeoff" {
          wins += 1
        } else if t.verdict == "no_gain" ||
          t.verdict == "falsified" ||
          t.verdict == "insufficient_evidence" ||
          t.verdict == "pareto_tradeoff_disallowed" ||
          t.verdict == "pareto_tradeoff_holdout_blocked" ||
          t.verdict == "pareto_dominated" {
          no_gain += 1
        } else if t.verdict == "regress" ||
          t.verdict == "constraint_violated" ||
          t.verdict == "constraint_uncertain" {
          regress += 1
        } else if t.verdict == "accuracy_failed" ||
          t.verdict == "unverified_accuracy" {
          acc_fail += 1
        } else if t.verdict == "gate_rejected" {
          gate_rej += 1
        } else if t.verdict == "drift_halt" {
          drift_incidents += 1
        } else if t.verdict == "environment_drift" {
          env_drift_incidents += 1
        } else if t.verdict == "holdout_rejected" {
          holdout_rej += 1
        } else if t.verdict == "mechanism_mismatch" {
          mech_mismatch += 1
        } else if t.verdict.has_prefix("failed:") {
          build_fail += 1
        }
      }
    }
    let track_st = engine.gate.track_status(policy.name)
    let locked = match track_st {
      Some(st) => st.locked
      None => false
    }
    let budget_exhausted = match track_st {
      Some(st) => st.used_proposals >= st.max_proposals
      None => false
    }
    let goal_done = match engine.phase {
      Halted(reason~) =>
        match classify_halt_kind(reason) {
          GoalReached | GoalReachedNormalized => true
          _ => false
        }
      _ => false
    }
    let dominant : FailureCategory? = if holdout_rej > 0 &&
      holdout_rej >= regress &&
      holdout_rej >= mech_mismatch &&
      holdout_rej >= no_gain {
      Some(HoldoutRejection)
    } else if mech_mismatch > 0 &&
      mech_mismatch >= regress &&
      mech_mismatch >= no_gain {
      Some(MechanismMismatch)
    } else if regress >= no_gain && regress > 0 {
      Some(GuardRegression)
    } else if no_gain > 0 {
      Some(WithinNoise)
    } else if acc_fail > 0 {
      Some(AccuracyFailure)
    } else if build_fail > 0 {
      Some(BuildOrRuntimeFailure)
    } else if gate_rej > 0 {
      Some(GateRejection)
    } else {
      None
    }
    let rec = if locked {
      match dominant {
        Some(HoldoutRejection) =>
          "Track '\{policy.name}' locked due to private holdout rejections; reduce dev-set overfitting or switch tracks."
        Some(MechanismMismatch) =>
          "Track '\{policy.name}' locked due to execution-path contract mismatches; verify routing telemetry and path predicates."
        Some(GuardRegression) =>
          "Track '\{policy.name}' locked due to guard regressions; isolate fast-path predicates or switch tracks."
        Some(WithinNoise) =>
          "Track '\{policy.name}' gains stayed within measurement noise floor; increase effect size or pivot to another bottleneck."
        Some(AccuracyFailure) =>
          "Track '\{policy.name}' repeatedly broke correctness invariants; add unit tests before retrying."
        _ =>
          "Track '\{policy.name}' is locked after consecutive failures; pivot to an available track."
      }
    } else if budget_exhausted {
      "Track '\{policy.name}' exhausted its proposal budget (\{policy.max_proposals}/\{policy.max_proposals})."
    } else if goal_done {
      if wins > 0 {
        "Session goal reached; track '\{policy.name}' contributed \{wins} verified win(s)."
      } else {
        "Session goal already reached; no further exploration required on '\{policy.name}'."
      }
    } else if wins > 0 {
      "Track '\{policy.name}' produced \{wins} verified win(s); continue exploring orthogonal buckets."
    } else {
      "Track '\{policy.name}' remains open with remaining proposal budget."
    }
    track_diags.push({
      track: policy.name,
      wins,
      no_gain_count: no_gain + mech_mismatch,
      regress_count: regress + holdout_rej,
      accuracy_fail_count: acc_fail,
      gate_reject_count: gate_rej,
      locked,
      dominant_failure: dominant,
      recommendation: rec,
    })
  }
  if env_drift_incidents > 0 {
    next_actions.push(
      "Runtime environment fingerprint mismatch halted the session \{env_drift_incidents} time(s); recalibrate baseline on the target hardware/toolchain before resuming.",
    )
  }
  if drift_incidents > 0 {
    next_actions.push(
      "Machine drift circuit breaker tripped \{drift_incidents} time(s); stabilize host load/thermals before resuming.",
    )
  }
  if engine.last_env_shift_ratio is Some(shift) &&
    shift.abs() > engine.config.aba.max_drift_ratio {
    next_actions.push(
      "Cross-round host environment shift of \{@stat.fmt_pct(shift)} detected between rounds; effective best metric was normalized via chained local gains.",
    )
  }
  let avail = engine.gate.available_tracks()
  if !avail.is_empty() && !(engine.phase is Halted(..)) {
    next_actions.push(
      "Available tracks for next hypothesis: \{avail.join(", ")}.",
    )
  }
  if engine.phase is Halted(reason~) {
    next_actions.push("Session halted: \{reason}.")
  }
  {
    session_id: engine.config.session_id,
    wal_integrity_ok: wal_ok,
    total_trials: summary.trials.length(),
    drift_incidents: drift_incidents + env_drift_incidents,
    track_diagnostics: track_diags,
    next_actions,
  }
}
