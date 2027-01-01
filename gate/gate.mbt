///|
/// Configuration for `AdmissionGate`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct GateConfig {
  tracks : Array[TrackPolicy]
  global_proposal_budget : Int32
  top_bottlenecks : Array[String]
  allowed_files : Array[String]
  param_schemas : Array[ParamSchema]
  strict_params : Bool
  permanent_blacklist : Array[String]
}

///|
/// Result of evaluating a hypothesis against the admission gate.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum AdmissionDecision {
  Admitted(
    hypothesis_id~ : String,
    track~ : String,
    bucket_key~ : String,
    source_fingerprint~ : String,
  )
  Rejected(
    hypothesis_id~ : String,
    violations~ : Array[GateViolation],
    bucket_key~ : String?,
    source_fingerprint~ : String,
  )
}

///|
/// Stateful hypothesis admission gate enforcing schema discipline,
/// parameter bucket deduplication, SHA-256 source deduplication,
/// per-track budgets, and consecutive-failure track locking.
#derive(Debug, Eq, ToJson, FromJson)
pub struct AdmissionGate {
  config : GateConfig
  mut top_bottlenecks : Array[String]
  track_states : Map[String, TrackStatus]
  mut used_global_proposals : Int32
  seen_buckets : Map[String, String]
  seen_fingerprints : Map[String, String]
  blacklist : Map[String, Bool]
}

///|
/// Initialize an `AdmissionGate` from `GateConfig`.
pub fn AdmissionGate::new(config : GateConfig) -> AdmissionGate {
  let track_states : Map[String, TrackStatus] = Map([])
  for policy in config.tracks {
    track_states[policy.name] = TrackStatus::from_policy(policy)
  }
  let blacklist : Map[String, Bool] = Map([])
  for k in config.permanent_blacklist {
    blacklist[k] = true
  }
  {
    config,
    top_bottlenecks: config.top_bottlenecks.copy(),
    track_states,
    used_global_proposals: 0,
    seen_buckets: Map([]),
    seen_fingerprints: Map([]),
    blacklist,
  }
}

///|
/// Remaining global proposal budget across all tracks.
pub fn AdmissionGate::remaining_global_proposals(self : AdmissionGate) -> Int32 {
  let rem = self.config.global_proposal_budget - self.used_global_proposals
  if rem < 0 {
    0
  } else {
    rem
  }
}

///|
/// Return names of tracks that are currently unlocked and still have budget.
pub fn AdmissionGate::available_tracks(self : AdmissionGate) -> Array[String] {
  let out : Array[String] = []
  for policy in self.config.tracks {
    match self.track_states.get(policy.name) {
      Some(st) => if st.is_available() { out.push(policy.name) }
      None => ()
    }
  }
  out
}

///|
/// Return true when no track can accept any further proposal or the global
/// proposal budget has been exhausted.
pub fn AdmissionGate::is_exhausted(self : AdmissionGate) -> Bool {
  self.remaining_global_proposals() <= 0 || self.available_tracks().is_empty()
}

///|
/// Look up the current status of a track by name.
pub fn AdmissionGate::track_status(
  self : AdmissionGate,
  track : String,
) -> TrackStatus? {
  self.track_states.get(track)
}

///|
/// Replay a previously admitted proposal from a WAL without re-validating.
pub fn AdmissionGate::replay_admitted(
  self : AdmissionGate,
  hypothesis_id : String,
  track : String,
  bucket_key : String,
  source_fingerprint : String,
) -> Unit {
  if self.used_global_proposals < self.config.global_proposal_budget {
    self.used_global_proposals += 1
  }
  if self.track_states.get(track) is Some(st) {
    st.consume_proposal()
  }
  self.seen_buckets[bucket_key] = hypothesis_id
  self.seen_fingerprints[source_fingerprint] = hypothesis_id
}

///|
/// Replay a previously rejected proposal from a WAL (accounting global budget).
pub fn AdmissionGate::replay_rejected(self : AdmissionGate) -> Unit {
  if self.used_global_proposals < self.config.global_proposal_budget {
    self.used_global_proposals += 1
  }
}

///|
/// Update the active Top-K bottleneck metrics (e.g., after a promotion).
pub fn AdmissionGate::update_bottlenecks(
  self : AdmissionGate,
  bottlenecks : Array[String],
) -> Unit {
  self.top_bottlenecks = bottlenecks.copy()
}

///|
/// Record a failure (`no-gain` or `regress`) on `track`.
/// Returns `true` if the track transitioned from unlocked to locked.
pub fn AdmissionGate::record_track_failure(
  self : AdmissionGate,
  track : String,
  verdict_label : String,
) -> Bool {
  match self.track_states.get(track) {
    Some(st) => st.record_failure(verdict_label)
    None => false
  }
}

///|
/// Record a verified promotion on `track`: increments track wins, resets all
/// track failure locks (new baseline reshapes the optimization landscape),
/// clears bucket dedup for the new baseline while retaining permanent source
/// fingerprint dedup, and optionally updates active bottlenecks.
pub fn AdmissionGate::record_promotion(
  self : AdmissionGate,
  track : String,
  new_bottlenecks? : Array[String],
) -> Unit {
  for name, st in self.track_states {
    if name == track {
      st.record_promotion()
    } else {
      st.reset_on_new_best()
    }
  }
  self.seen_buckets.clear()
  if new_bottlenecks is Some(bs) {
    self.top_bottlenecks = bs.copy()
  }
}

///|
/// Check whether `path` is allowed by `config.allowed_files`.
fn is_file_allowed(path : String, allowed : ArrayView[String]) -> Bool {
  if allowed.is_empty() {
    return true
  }
  let norm = path.trim().to_owned()
  for a in allowed {
    let a_norm = a.trim().to_owned()
    if norm == a_norm {
      return true
    }
    if a_norm.has_suffix("/") && norm.has_prefix(a_norm) {
      return true
    }
  }
  false
}

///|
/// Validate and admit or reject a `Hypothesis`.
///
/// Every call consumes 1 unit of global proposal budget (even on rejection,
/// preventing unbounded trial-and-error probing). Track proposal budget and
/// deduplication indices are updated when the hypothesis is admitted.
pub fn AdmissionGate::submit(
  self : AdmissionGate,
  h : Hypothesis,
) -> AdmissionDecision {
  let violations : Array[GateViolation] = []
  let source_fp = compute_source_fingerprint(h.patch_content, h.target_files)
  // 1. Global budget check
  if self.used_global_proposals >= self.config.global_proposal_budget {
    violations.push(
      GateViolation::GlobalProposalBudgetExhausted(
        max_proposals=self.config.global_proposal_budget,
      ),
    )
  }
  // 2. Mandatory textual fields
  if is_blank(h.hypothesis_id) {
    violations.push(GateViolation::EmptyField(field="hypothesis_id"))
  }
  if is_blank(h.title) {
    violations.push(GateViolation::EmptyField(field="title"))
  }
  if is_blank(h.mechanism) {
    violations.push(GateViolation::EmptyField(field="mechanism"))
  }
  if is_blank(h.target_metric) {
    violations.push(GateViolation::EmptyField(field="target_metric"))
  }
  if is_blank(h.patch_content) {
    violations.push(GateViolation::EmptyField(field="patch_content"))
  }
  // 3. Falsification contract
  if !h.falsification.min_expected_rel_gain.is_finite() ||
    h.falsification.min_expected_rel_gain <= 0.0 {
    violations.push(
      GateViolation::InvalidFalsification(
        "min_expected_rel_gain must be finite and > 0",
      ),
    )
  }
  if is_blank(h.falsification.falsify_if) {
    violations.push(
      GateViolation::InvalidFalsification(
        "falsify_if criterion must be non-empty",
      ),
    )
  }
  if h.falsification.guard_invariants.is_empty() {
    violations.push(
      GateViolation::InvalidFalsification(
        "at least one guard_invariant is required",
      ),
    )
  }
  // 3b. Optional execution-path contract validation
  if h.expected_mechanism is Some(mc) {
    if is_blank(mc.mechanism_tag) {
      violations.push(
        GateViolation::InvalidFalsification(
          "expected_mechanism.mechanism_tag must be non-empty",
        ),
      )
    }
    if mc.hit_cases.is_empty() {
      violations.push(
        GateViolation::InvalidFalsification(
          "expected_mechanism.hit_cases must be non-empty",
        ),
      )
    }
    let hit_set : Map[String, Bool] = Map([])
    for cid in mc.hit_cases {
      if is_blank(cid) {
        violations.push(
          GateViolation::InvalidFalsification(
            "expected_mechanism.hit_cases cannot contain blank case IDs",
          ),
        )
      } else if hit_set.contains(cid) {
        violations.push(
          GateViolation::InvalidFalsification(
            "expected_mechanism.hit_cases contains duplicate case_id '\{cid}'",
          ),
        )
      } else {
        hit_set[cid] = true
      }
    }
    let forbid_set : Map[String, Bool] = Map([])
    for cid in mc.forbid_cases {
      if is_blank(cid) {
        violations.push(
          GateViolation::InvalidFalsification(
            "expected_mechanism.forbid_cases cannot contain blank case IDs",
          ),
        )
      } else if forbid_set.contains(cid) {
        violations.push(
          GateViolation::InvalidFalsification(
            "expected_mechanism.forbid_cases contains duplicate case_id '\{cid}'",
          ),
        )
      } else if hit_set.contains(cid) {
        violations.push(
          GateViolation::InvalidFalsification(
            "expected_mechanism case '\{cid}' cannot appear in both hit_cases and forbid_cases",
          ),
        )
      } else {
        forbid_set[cid] = true
      }
    }
  }
  // 4. Track validity, lock state, and track budget
  match self.track_states.get(h.track) {
    None => violations.push(GateViolation::UnknownTrack(track=h.track))
    Some(st) => {
      if st.locked {
        violations.push(
          GateViolation::TrackLocked(
            track=h.track,
            consecutive_failures=st.consecutive_failures,
          ),
        )
      }
      if st.used_proposals >= st.max_proposals {
        violations.push(
          GateViolation::TrackBudgetExhausted(
            track=h.track,
            max_proposals=st.max_proposals,
          ),
        )
      }
    }
  }
  // 5. Target metric must hit one of current top bottlenecks unless cross_bottleneck_reason is given
  if !self.top_bottlenecks.is_empty() && !is_blank(h.target_metric) {
    let mut hits_top = false
    for b in self.top_bottlenecks {
      if b == h.target_metric {
        hits_top = true
        break
      }
    }
    if !hits_top {
      let has_cross_reason = match h.cross_bottleneck_reason {
        Some(r) => !is_blank(r)
        None => false
      }
      if !has_cross_reason {
        violations.push(
          GateViolation::InvalidTargetMetric(
            metric=h.target_metric,
            top_bottlenecks=self.top_bottlenecks.copy(),
          ),
        )
      }
    }
  }
  // 6. Allowed file boundary check
  for f in h.target_files {
    if !is_file_allowed(f, self.config.allowed_files) {
      violations.push(GateViolation::DisallowedFile(path=f))
    }
  }
  // 7. Parameter schema validation & canonical bucketing
  let (bucket_opt, param_violations) = compute_param_bucket_key(
    h.track,
    h.params,
    self.config.param_schemas,
    strict_params=self.config.strict_params,
  )
  for v in param_violations {
    violations.push(v)
  }
  // 8. Blacklist & deduplication checks
  if self.blacklist.contains(source_fp) {
    violations.push(GateViolation::BlacklistedPattern(key=source_fp))
  }
  match self.seen_fingerprints.get(source_fp) {
    Some(prior) =>
      violations.push(
        GateViolation::DuplicateSourceFingerprint(
          fingerprint=source_fp,
          prior_hypothesis_id=prior,
        ),
      )
    None => ()
  }
  if bucket_opt is Some(bk) {
    if self.blacklist.contains(bk) {
      violations.push(GateViolation::BlacklistedPattern(key=bk))
    }
    match self.seen_buckets.get(bk) {
      Some(prior) =>
        violations.push(
          GateViolation::DuplicateParamBucket(
            bucket_key=bk,
            prior_hypothesis_id=prior,
          ),
        )
      None => ()
    }
  }
  // Every submission attempt counts against global proposal budget (if remaining).
  if self.used_global_proposals < self.config.global_proposal_budget {
    self.used_global_proposals += 1
  }
  if violations.is_empty() {
    let bucket_key = match bucket_opt {
      Some(k) => k
      None => "track=\{h.track}"
    }
    if self.track_states.get(h.track) is Some(st) {
      st.consume_proposal()
    }
    self.seen_buckets[bucket_key] = h.hypothesis_id
    self.seen_fingerprints[source_fp] = h.hypothesis_id
    AdmissionDecision::Admitted(
      hypothesis_id=h.hypothesis_id,
      track=h.track,
      bucket_key~,
      source_fingerprint=source_fp,
    )
  } else {
    AdmissionDecision::Rejected(
      hypothesis_id=h.hypothesis_id,
      violations~,
      bucket_key=bucket_opt,
      source_fingerprint=source_fp,
    )
  }
}
