///|
/// Native adapter for `hyperfine --export-json <file>` benchmark output.
///
/// Extracts per-run execution `times` from `results[command_index]` (or the
/// first entry matching `command_filter`), optionally converting seconds to
/// milliseconds (`scale_to_ms=true`) and dropping leading warmup runs.
pub fn ingest_hyperfine_json(
  raw_json : String,
  command_index~ : Int32 = 0,
  command_filter? : String,
  scale_to_ms~ : Bool = true,
  warmup_drop~ : Int32 = 0,
) -> IngestResult raise IngestError {
  if raw_json.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  let root = @json.parse(raw_json) catch {
    err => raise IngestError::MalformedJson(err.to_string())
  }
  guard root is Object(top) else {
    raise IngestError::MalformedJson("hyperfine JSON root must be an object")
  }
  guard top.get("results") is Some(Array(results)) else {
    raise IngestError::PathNotFound("results")
  }
  if results.is_empty() {
    raise IngestError::InsufficientSamples("hyperfine 'results' array is empty")
  }
  let chosen : Map[String, Json] = match command_filter {
    Some(substr) if !substr.trim().is_empty() => {
      let mut found : Map[String, Json]? = None
      for item in results {
        if item is Object(obj) &&
          obj.get("command") is Some(String(cmd)) &&
          cmd.contains(substr) {
          found = Some(obj)
          break
        }
      }
      match found {
        Some(obj) => obj
        None =>
          raise IngestError::PathNotFound(
            "no hyperfine command matching '\{substr}'",
          )
      }
    }
    _ => {
      if command_index < 0 || command_index >= results.length() {
        raise IngestError::PathNotFound(
          "results[\{command_index}] out of bounds (len=\{results.length()})",
        )
      }
      match results[command_index] {
        Object(obj) => obj
        _ =>
          raise IngestError::MalformedJson(
            "hyperfine results[\{command_index}] must be an object",
          )
      }
    }
  }
  let command = match chosen.get("command") {
    Some(String(s)) => s
    _ => "command_\{command_index}"
  }
  guard chosen.get("times") is Some(Array(times_json)) else {
    raise IngestError::PathNotFound("results[\{command_index}].times")
  }
  let scale = if scale_to_ms { 1000.0 } else { 1.0 }
  let unit = if scale_to_ms { "ms" } else { "s" }
  let samples : Array[Double] = Array(capacity=times_json.length())
  for idx, item in times_json {
    match item {
      Number(v, ..) => samples.push(v * scale)
      _ =>
        raise IngestError::InvalidNumber(
          location="times[\{idx}]",
          raw=item.stringify(),
        )
    }
  }
  let metadata : Map[String, String] = { "command": command }
  finalize_ingest(
    "hyperfine_json",
    "execution_time",
    unit,
    samples,
    warmup_drop,
    None,
    [],
    Map([]),
    metadata,
  )
}

///|
/// Extract an A1 -> B -> A2 sample triple from a 3-command `hyperfine` JSON
/// export (e.g., `hyperfine --export-json aba.json ./base ./cand ./base`).
pub fn ingest_hyperfine_aba(
  raw_json : String,
  a1_index~ : Int32 = 0,
  b_index~ : Int32 = 1,
  a2_index~ : Int32 = 2,
  scale_to_ms~ : Bool = true,
  warmup_drop~ : Int32 = 0,
) -> (Array[Double], Array[Double], Array[Double]) raise IngestError {
  let r1 = ingest_hyperfine_json(
    raw_json,
    command_index=a1_index,
    scale_to_ms~,
    warmup_drop~,
  )
  let rb = ingest_hyperfine_json(
    raw_json,
    command_index=b_index,
    scale_to_ms~,
    warmup_drop~,
  )
  let r2 = ingest_hyperfine_json(
    raw_json,
    command_index=a2_index,
    scale_to_ms~,
    warmup_drop~,
  )
  (r1.samples, rb.samples, r2.samples)
}
