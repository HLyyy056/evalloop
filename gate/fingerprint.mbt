///|
/// Canonicalize patch or source text by normalizing line endings and stripping
/// trailing spaces per line so cosmetic whitespace diffs cannot bypass
/// deduplication.
pub fn canonicalize_source(raw : String) -> String {
  let sb = StringBuilder()
  let mut first = true
  for line_view in raw.split("\n") {
    let cleaned = line_view.trim_end(chars=" \t\r").to_owned()
    if !first {
      sb.write_char('\n')
    }
    first = false
    sb.write_string(cleaned)
  }
  sb.to_string().trim().to_owned()
}

///|
/// Compute a deterministic SHA-256 hex digest over sorted target file paths
/// and canonicalized patch/source content.
pub fn compute_source_fingerprint(
  patch_content : String,
  target_files : ArrayView[String],
) -> String {
  let sorted_files : Array[String] = Array(capacity=target_files.length())
  for f in target_files {
    sorted_files.push(f.trim().to_owned())
  }
  sorted_files.sort_by(String::lexical_compare)
  let sb = StringBuilder()
  sb.write_string("evalloop.source.v1\nfiles:")
  sb.write_string(sorted_files.join(","))
  sb.write_string("\npatch:\n")
  sb.write_string(canonicalize_source(patch_content))
  let digest = @sha256.sum256(@utf8.encode(sb.to_string()))
  @hex.encode(digest)
}

///|
/// Compute a strict raw-byte SHA-256 hex digest with zero whitespace or
/// newline normalization. Use this (not `compute_source_fingerprint`) for
/// stdout / artifact correctness verification so leading spaces, trailing tabs
/// (e.g., empty TSV fields), CRLF vs LF, trailing newlines, and binary bytes
/// are compared bit-for-bit.
pub fn compute_raw_bytes_sha256(raw : Bytes) -> String {
  @hex.encode(@sha256.sum256(raw))
}

///|
/// Opt-in whitespace-relaxed SHA-256 hex digest for `--stdout-ignore-whitespace`.
/// Normalizes line endings and trims trailing whitespace when valid UTF-8,
/// falling back to strict raw-byte SHA-256 for binary payloads.
pub fn compute_relaxed_output_sha256(raw : Bytes) -> String {
  let text = @utf8.decode(raw) catch {
    _ => return compute_raw_bytes_sha256(raw)
  }
  @hex.encode(@sha256.sum256(@utf8.encode(canonicalize_source(text))))
}

///|
/// Quantize a single parameter value according to its `ParamBucketSpec`.
/// Returns either the canonical bucket token or a `GateViolation`.
pub fn bucket_param_value(
  name : String,
  val : ParamValue,
  spec : ParamBucketSpec,
) -> Result[String, GateViolation] {
  match spec {
    NumericStep(step~, origin~) => {
      if !step.is_finite() || step <= 0.0 || !origin.is_finite() {
        return Err(GateViolation::NonFiniteParam(param=name))
      }
      let num_opt : Double? = match val {
        Number(d) => Some(d)
        Integer(i) => Some(i.to_double())
        _ => None
      }
      match num_opt {
        None =>
          Err(
            GateViolation::ParamTypeMismatch(
              param=name,
              expected="Number|Integer",
            ),
          )
        Some(d) =>
          if !d.is_finite() {
            Err(GateViolation::NonFiniteParam(param=name))
          } else {
            let bucket = @math.floor((d - origin) / step).to_int64()
            Ok("b\{bucket}")
          }
      }
    }
    EnumSet(allowed~) =>
      match val {
        Text(raw) => {
          let norm = raw.trim().to_lower().to_owned()
          let mut matched = false
          for opt in allowed {
            if opt.trim().to_lower() == norm {
              matched = true
              break
            }
          }
          if matched {
            Ok("e:\{norm}")
          } else {
            Err(
              GateViolation::InvalidEnumValue(param=name, value=raw, allowed~),
            )
          }
        }
        _ => Err(GateViolation::ParamTypeMismatch(param=name, expected="Text"))
      }
    BooleanFlag =>
      match val {
        Flag(b) => Ok(if b { "true" } else { "false" })
        _ => Err(GateViolation::ParamTypeMismatch(param=name, expected="Flag"))
      }
    FreeText(max_len~) =>
      match val {
        Text(raw) => {
          let norm = raw.trim().to_owned()
          if norm.is_empty() {
            Err(GateViolation::EmptyField(field="params.\{name}"))
          } else if norm.length() > max_len {
            Err(
              GateViolation::InvalidFalsification(
                "param \{name} exceeds max_len \{max_len}",
              ),
            )
          } else {
            Ok("t:\{norm}")
          }
        }
        _ => Err(GateViolation::ParamTypeMismatch(param=name, expected="Text"))
      }
  }
}

///|
/// Format a fallback canonical representation for an unschematized parameter.
fn raw_param_token(val : ParamValue) -> String {
  match val {
    Number(d) => "n:\{d}"
    Integer(i) => "i:\{i}"
    Text(s) => "s:\{s.trim().to_owned()}"
    Flag(b) => if b { "b:true" } else { "b:false" }
  }
}

///|
/// Compute the canonical parameter bucket key for a hypothesis.
/// Returns `(Some(bucket_key), violations)` when bucketing succeeded without
/// parameter errors, or `(None, violations)` when parameter validation failed.
pub fn compute_param_bucket_key(
  track : String,
  params : Map[String, ParamValue],
  schemas : ArrayView[ParamSchema],
  strict_params~ : Bool = true,
) -> (String?, Array[GateViolation]) {
  let violations : Array[GateViolation] = []
  let schema_map : Map[String, ParamSchema] = Map([])
  for s in schemas {
    schema_map[s.name] = s
  }
  // Check required parameters exist.
  for s in schemas {
    if s.required && !params.contains(s.name) {
      violations.push(GateViolation::MissingRequiredParam(param=s.name))
    }
  }
  // Sort keys deterministically.
  let keys : Array[String] = []
  for k, _ in params {
    keys.push(k)
  }
  keys.sort_by(String::lexical_compare)
  let parts : Array[String] = ["track=\{track.trim().to_owned()}"]
  for k in keys {
    let v = params[k]
    match schema_map.get(k) {
      Some(schema) =>
        match bucket_param_value(k, v, schema.spec) {
          Ok(tok) => parts.push("\{k}=\{tok}")
          Err(err) => violations.push(err)
        }
      None =>
        if strict_params && !schemas.is_empty() {
          violations.push(GateViolation::UnknownParam(param=k))
        } else {
          parts.push("\{k}=\{raw_param_token(v)}")
        }
    }
  }
  if violations.is_empty() {
    (Some(parts.join("|")), violations)
  } else {
    (None, violations)
  }
}
