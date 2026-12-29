///|
/// Native adapter for LLM / Prompt / Agent evaluation JSONL logs.
///
/// Each JSONL record represents one evaluated example with optional fields:
/// `score` (number), `pass` (boolean), `latency_ms` (number), `error_type`
/// (string), and `category` (string).
///
/// Automatically aggregates failure counts by `error_type` (falling back to
/// `category` on failed items) and ranks the **Top-2 failure bottlenecks** to
/// guide the agent's next hypothesis.
pub fn ingest_llm_eval_jsonl(
  raw_jsonl : String,
  metric~ : LlmMetricField = Score,
  warmup_drop~ : Int32 = 0,
  min_pass_rate~ : Double = 0.0,
) -> IngestResult raise IngestError {
  if raw_jsonl.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  let samples : Array[Double] = []
  let failure_counts : Map[String, Double] = Map([])
  let mut total_with_pass = 0
  let mut passed_count = 0
  let mut line_no = 0
  for view in raw_jsonl.split("\n") {
    line_no += 1
    let trimmed = view.trim().to_owned()
    if trimmed.is_empty() {
      continue
    }
    let parsed = @json.parse(trimmed) catch {
      err => raise IngestError::MalformedJson("line \{line_no}: \{err}")
    }
    guard parsed is Object(obj) else {
      raise IngestError::MalformedJson("line \{line_no}: expected JSON object")
    }
    let mut item_failed = false
    if obj.get("pass") is Some(p_val) {
      total_with_pass += 1
      match p_val {
        True => passed_count += 1
        False => item_failed = true
        _ => ()
      }
    }
    // Extract requested metric value
    let val_opt : Double? = match metric {
      Score =>
        match obj.get("score") {
          Some(Number(v, ..)) => Some(v)
          _ =>
            match obj.get("pass") {
              Some(True) => Some(1.0)
              Some(False) => Some(0.0)
              _ => None
            }
        }
      PassFlag =>
        match obj.get("pass") {
          Some(True) => Some(1.0)
          Some(False) => Some(0.0)
          _ => None
        }
      LatencyMs =>
        match obj.get("latency_ms") {
          Some(Number(v, ..)) => Some(v)
          _ => None
        }
    }
    if val_opt is Some(v) {
      samples.push(v)
    }
    // Track failure bottlenecks by error_type (preferred) or category on failures
    let err_key_opt : String? = match obj.get("error_type") {
      Some(String(et)) if !et.trim().is_empty() && et != "none" =>
        Some(et.trim().to_owned())
      _ =>
        if item_failed {
          match obj.get("category") {
            Some(String(cat)) if !cat.trim().is_empty() =>
              Some("fail:\{cat.trim().to_owned()}")
            _ => Some("unspecified_failure")
          }
        } else {
          None
        }
    }
    if err_key_opt is Some(ek) {
      let cur = failure_counts.get(ek).unwrap_or(0.0)
      failure_counts[ek] = cur + 1.0
    }
  }
  let top_bns = rank_top_keys(failure_counts, 2)
  let metadata : Map[String, String] = Map([])
  let accuracy_passed : Bool? = if total_with_pass > 0 {
    let rate = passed_count.to_double() / total_with_pass.to_double()
    metadata["pass_rate"] = rate.to_string()
    metadata["passed_items"] = "\{passed_count}/\{total_with_pass}"
    if min_pass_rate > 0.0 {
      Some(rate >= min_pass_rate)
    } else {
      None
    }
  } else {
    None
  }
  let (m_name, unit) = match metric {
    Score => ("score", "pts")
    PassFlag => ("pass_flag", "ratio")
    LatencyMs => ("latency_ms", "ms")
  }
  finalize_ingest(
    "llm_eval_jsonl", m_name, unit, samples, warmup_drop, accuracy_passed, top_bns,
    failure_counts, metadata,
  )
}
