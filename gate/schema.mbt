///|
/// Strongly-typed parameter values attached to an experiment hypothesis.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ParamValue {
  Number(Double)
  Integer(Int64)
  Text(String)
  Flag(Bool)
}

///|
/// Bucketing and validation rule for a single parameter.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ParamBucketSpec {
  /// Quantize numeric values into fixed-width buckets: `floor((v - origin) / step)`.
  NumericStep(step~ : Double, origin~ : Double)
  /// Restrict text values to a canonicalized finite enumeration.
  EnumSet(allowed~ : Array[String])
  /// Boolean toggle.
  BooleanFlag
  /// Free text bounded by `max_len` characters.
  FreeText(max_len~ : Int32)
}

///|
/// Parameter schema declaration used by `AdmissionGate`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ParamSchema {
  name : String
  required : Bool
  spec : ParamBucketSpec
}

///|
/// Explicit scientific falsification contract required on every hypothesis.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct FalsificationSpec {
  expected_direction : @stat.MetricDirection
  min_expected_rel_gain : Double
  falsify_if : String
  guard_invariants : Array[String]
}

///|
/// Optional execution-path contract declaring which cases must hit the
/// expected optimization path and which must stay off it (telemetry required
/// for both lists; missing keys fail closed).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MechanismContract {
  mechanism_tag : String
  hit_cases : Array[String]
  forbid_cases : Array[String]
}

///|
/// Structured hypothesis submitted by an AI agent before mutating code or config.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct Hypothesis {
  hypothesis_id : String
  track : String
  title : String
  mechanism : String
  target_metric : String
  cross_bottleneck_reason : String?
  params : Map[String, ParamValue]
  target_files : Array[String]
  patch_content : String
  falsification : FalsificationSpec
  expected_mechanism : MechanismContract?
}

///|
/// Structured diagnostic describing why a hypothesis failed admission.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum GateViolation {
  EmptyField(field~ : String)
  UnknownTrack(track~ : String)
  TrackLocked(track~ : String, consecutive_failures~ : Int32)
  TrackBudgetExhausted(track~ : String, max_proposals~ : Int32)
  GlobalProposalBudgetExhausted(max_proposals~ : Int32)
  InvalidTargetMetric(metric~ : String, top_bottlenecks~ : Array[String])
  DisallowedFile(path~ : String)
  MissingRequiredParam(param~ : String)
  UnknownParam(param~ : String)
  ParamTypeMismatch(param~ : String, expected~ : String)
  InvalidEnumValue(param~ : String, value~ : String, allowed~ : Array[String])
  NonFiniteParam(param~ : String)
  InvalidFalsification(String)
  DuplicateParamBucket(bucket_key~ : String, prior_hypothesis_id~ : String)
  DuplicateSourceFingerprint(
    fingerprint~ : String,
    prior_hypothesis_id~ : String,
  )
  BlacklistedPattern(key~ : String)
}

///|
/// Check whether a string is blank (empty or whitespace-only).
pub fn is_blank(s : String) -> Bool {
  s.trim().is_empty()
}
