///|
/// Immutable runtime environment fingerprint bound at baseline calibration so
/// EvalLoop refuses cross-machine, cross-driver, or cross-toolchain comparisons
/// (`EnvironmentDrift`, preventing silent apples-to-oranges speedups).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct EnvironmentFingerprint {
  hardware : String
  toolchain : String
  os_kernel : String?
  runner_sha256 : String?
  extra : Map[String, String]
}

///|
/// Compute the canonical SHA-256 digest of an `EnvironmentFingerprint`.
/// Serializes `extra` as a lexicographically key-sorted array of `[key, value]`
/// pairs so the digest is 100% invariant to `Map` insertion order.
pub fn EnvironmentFingerprint::digest(self : EnvironmentFingerprint) -> String {
  let keys : Array[String] = []
  for k, _ in self.extra {
    keys.push(k)
  }
  keys.sort_by(String::lexical_compare)
  let sorted_extra : Array[Json] = []
  for k in keys {
    let v = self.extra.get(k).unwrap_or("")
    sorted_extra.push(Json::array([Json::string(k), Json::string(v)]))
  }
  let canonical = Json::object({
    "hardware": Json::string(self.hardware),
    "toolchain": Json::string(self.toolchain),
    "os_kernel": @json.to_json(self.os_kernel),
    "runner_sha256": @json.to_json(self.runner_sha256),
    "extra": Json::array(sorted_extra),
  })
  compute_json_hash(canonical)
}

///|
/// Compare two `EnvironmentFingerprint` values and return human-readable
/// descriptions of every differing field.
pub fn EnvironmentFingerprint::diff_fields(
  baseline : EnvironmentFingerprint,
  current : EnvironmentFingerprint,
) -> Array[String] {
  let diffs : Array[String] = []
  if baseline.hardware != current.hardware {
    diffs.push("hardware: \{baseline.hardware} -> \{current.hardware}")
  }
  if baseline.toolchain != current.toolchain {
    diffs.push("toolchain: \{baseline.toolchain} -> \{current.toolchain}")
  }
  if baseline.os_kernel != current.os_kernel {
    let b = baseline.os_kernel.unwrap_or("<none>")
    let c = current.os_kernel.unwrap_or("<none>")
    diffs.push("os_kernel: \{b} -> \{c}")
  }
  if baseline.runner_sha256 != current.runner_sha256 {
    let b = baseline.runner_sha256.unwrap_or("<none>")
    let c = current.runner_sha256.unwrap_or("<none>")
    diffs.push("runner_sha256: \{b} -> \{c}")
  }
  let all_keys : Map[String, Bool] = Map([])
  for k, _ in baseline.extra {
    all_keys[k] = true
  }
  for k, _ in current.extra {
    all_keys[k] = true
  }
  let sorted_keys : Array[String] = []
  for k, _ in all_keys {
    sorted_keys.push(k)
  }
  sorted_keys.sort_by(String::lexical_compare)
  for k in sorted_keys {
    let bv = baseline.extra.get(k)
    let cv = current.extra.get(k)
    if bv != cv {
      let b = bv.unwrap_or("<unset>")
      let c = cv.unwrap_or("<unset>")
      diffs.push("extra.\{k}: \{b} -> \{c}")
    }
  }
  diffs
}

///|
/// Immutable provenance triple binding the dataset, evaluator, and optional
/// extra metadata into the SHA-256 hash-chained WAL at session initialization.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SessionProvenance {
  dataset_id : String
  dataset_sha256 : String
  evaluator_id : String
  evaluator_sha256 : String
  extra : Map[String, String]?
}

///|
/// Compute the canonical SHA-256 digest of a `SessionProvenance`, invariant to
/// `extra` map insertion order.
pub fn SessionProvenance::digest(self : SessionProvenance) -> String {
  let sorted_extra : Array[Json] = []
  if self.extra is Some(ex) {
    let keys : Array[String] = []
    for k, _ in ex {
      keys.push(k)
    }
    keys.sort_by(String::lexical_compare)
    for k in keys {
      let v = ex.get(k).unwrap_or("")
      sorted_extra.push(Json::array([Json::string(k), Json::string(v)]))
    }
  }
  let canonical = Json::object({
    "dataset_id": Json::string(self.dataset_id),
    "dataset_sha256": Json::string(self.dataset_sha256),
    "evaluator_id": Json::string(self.evaluator_id),
    "evaluator_sha256": Json::string(self.evaluator_sha256),
    "extra": Json::array(sorted_extra),
  })
  compute_json_hash(canonical)
}

///|
/// Compare two `SessionProvenance` values and return human-readable diffs.
pub fn SessionProvenance::diff_fields(
  expected : SessionProvenance,
  actual : SessionProvenance,
) -> Array[String] {
  let diffs : Array[String] = []
  if expected.dataset_id != actual.dataset_id {
    diffs.push("dataset_id: \{expected.dataset_id} -> \{actual.dataset_id}")
  }
  if expected.dataset_sha256 != actual.dataset_sha256 {
    diffs.push(
      "dataset_sha256: \{expected.dataset_sha256} -> \{actual.dataset_sha256}",
    )
  }
  if expected.evaluator_id != actual.evaluator_id {
    diffs.push(
      "evaluator_id: \{expected.evaluator_id} -> \{actual.evaluator_id}",
    )
  }
  if expected.evaluator_sha256 != actual.evaluator_sha256 {
    diffs.push(
      "evaluator_sha256: \{expected.evaluator_sha256} -> \{actual.evaluator_sha256}",
    )
  }
  let all_keys : Map[String, Bool] = Map([])
  if expected.extra is Some(m) {
    for k, _ in m {
      all_keys[k] = true
    }
  }
  if actual.extra is Some(m) {
    for k, _ in m {
      all_keys[k] = true
    }
  }
  let sorted_keys : Array[String] = []
  for k, _ in all_keys {
    sorted_keys.push(k)
  }
  sorted_keys.sort_by(String::lexical_compare)
  for k in sorted_keys {
    let ev = match expected.extra {
      Some(m) => m.get(k)
      None => None
    }
    let av = match actual.extra {
      Some(m) => m.get(k)
      None => None
    }
    if ev != av {
      let e_s = ev.unwrap_or("<unset>")
      let a_s = av.unwrap_or("<unset>")
      diffs.push("extra.\{k}: \{e_s} -> \{a_s}")
    }
  }
  diffs
}

///|
/// Content-addressed artifact identity recorded inside the SHA-256 WAL for
/// baselines, admitted hypotheses, and promoted snapshots.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ArtifactDigest {
  artifact_id : String
  content_sha256 : String
  media_type : String?
}

///|
/// Structured audit output from independent WAL + provenance + artifact
/// digest verification (used for cross-machine recovery & third-party audits).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ProvenanceCheckResult {
  verified : Bool
  wal_integrity_ok : Bool
  wal_entries : Int32
  wal_tip_hash : String
  session_provenance : SessionProvenance?
  session_provenance_digest : String?
  provenance_matched : Bool
  snapshot_digests : Map[String, ArtifactDigest]
  active_candidate_digest : ArtifactDigest?
  mismatches : Array[String]
  missing_artifacts : Array[String]
}

///|
/// Sanitized verdict emitted by the isolated private Holdout acceptance gate.
/// Never leaks individual holdout case identifiers or timing measurements.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum HoldoutVerdict {
  Pass
  Retest
  Reject
}

///|
/// Broad non-leaking category explaining a Holdout gate outcome.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum HoldoutCategory {
  Passed
  DevHoldoutOverlap
  SuiteHashMismatch
  InsufficientHoldoutCases
  AccuracyFailure
  UnverifiedAccuracy
  ControlDrift
  CaseRegression
  AggregateRegression
  TailRegression
  TailSpike
  UncertainBoundary
  EnvironmentDrift
}
