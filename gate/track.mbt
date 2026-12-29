///|
/// Static policy for one optimization track.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct TrackPolicy {
  name : String
  max_proposals : Int32
  max_consecutive_failures : Int32
}

///|
/// Mutable runtime state of an optimization track.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct TrackStatus {
  name : String
  max_proposals : Int32
  mut used_proposals : Int32
  mut consecutive_failures : Int32
  max_consecutive_failures : Int32
  mut wins : Int32
  mut locked : Bool
  mut lock_reason : String?
}

///|
/// Create a fresh `TrackStatus` from a `TrackPolicy`.
pub fn TrackStatus::from_policy(policy : TrackPolicy) -> TrackStatus {
  {
    name: policy.name,
    max_proposals: policy.max_proposals,
    used_proposals: 0,
    consecutive_failures: 0,
    max_consecutive_failures: policy.max_consecutive_failures,
    wins: 0,
    locked: false,
    lock_reason: None,
  }
}

///|
/// Number of remaining proposals allowed in this track.
pub fn TrackStatus::remaining_proposals(self : TrackStatus) -> Int32 {
  let rem = self.max_proposals - self.used_proposals
  if rem < 0 {
    0
  } else {
    rem
  }
}

///|
/// Whether this track can currently accept another proposal.
pub fn TrackStatus::is_available(self : TrackStatus) -> Bool {
  !self.locked && self.used_proposals < self.max_proposals
}

///|
/// Consume one proposal from this track's budget.
pub fn TrackStatus::consume_proposal(self : TrackStatus) -> Unit {
  self.used_proposals += 1
}

///|
/// Record an unsuccessful evaluation (`no-gain` or `regress`) on this track.
/// Returns `true` if this failure triggered a new consecutive-failure lock.
pub fn TrackStatus::record_failure(
  self : TrackStatus,
  verdict_label : String,
) -> Bool {
  self.consecutive_failures += 1
  if !self.locked &&
    self.max_consecutive_failures > 0 &&
    self.consecutive_failures >= self.max_consecutive_failures {
    self.locked = true
    self.lock_reason = Some(
      "locked after \{self.consecutive_failures} consecutive failures (latest: \{verdict_label})",
    )
    true
  } else {
    false
  }
}

///|
/// Record a verified promotion on this track, incrementing wins and resetting
/// its consecutive failure streak.
pub fn TrackStatus::record_promotion(self : TrackStatus) -> Unit {
  self.wins += 1
  self.consecutive_failures = 0
  self.locked = false
  self.lock_reason = None
}

///|
/// Reset failure streaks and unlock failure-locked tracks when a new global
/// best is promoted (remaining proposal budgets continue accumulating).
pub fn TrackStatus::reset_on_new_best(self : TrackStatus) -> Unit {
  self.consecutive_failures = 0
  self.locked = false
  self.lock_reason = None
}
