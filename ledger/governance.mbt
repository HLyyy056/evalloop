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
