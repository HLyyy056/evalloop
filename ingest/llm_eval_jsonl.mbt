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

///|
/// Parse `(optional_id, pass_bool)` rows from an LLM evaluation JSONL stream.
fn parse_llm_pass_rows(
  raw_jsonl : String,
) -> Array[(String?, Bool)] raise IngestError {
  if raw_jsonl.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  let rows : Array[(String?, Bool)] = []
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
    let id_opt : String? = match obj.get("id") {
      Some(String(s)) if !s.trim().is_empty() => Some(s.trim().to_owned())
      Some(Number(n, ..)) => Some(n.to_string())
      _ => None
    }
    let pass_flag : Bool = match obj.get("pass") {
      Some(True) => true
      Some(False) => false
      _ =>
        match obj.get("score") {
          Some(Number(v, ..)) => v > 0.5
          _ =>
            raise IngestError::MalformedJson(
              "line \{line_no}: missing boolean 'pass' (or numeric 'score') field",
            )
        }
    }
    rows.push((id_opt, pass_flag))
  }
  if rows.is_empty() {
    raise IngestError::EmptyInput
  }
  rows
}

///|
/// Compare two aligned LLM/Agent per-item evaluation JSONL logs (baseline vs
/// candidate) using **Exact McNemar Test** and **Newcombe-Wilson Method 10 CI**.
///
/// P0-4 Dataset Integrity Guards:
/// - Strictly rejects duplicate item `id`s within either stream.
/// - Strictly rejects mixed ID/ID-less rows within a stream.
/// - Computes `coverage = matched_ids / union_ids` and enforces `min_coverage`
///   (default `1.0`), returning `IncompleteDataset` (never `Promote`) when
///   items are missing from either baseline or candidate logs!
pub fn ingest_llm_paired_jsonl(
  baseline_jsonl : String,
  candidate_jsonl : String,
  alpha~ : Double = 0.05,
  min_abs_gain~ : Double = 0.0,
  max_regression~ : Double = 0.02,
  min_coverage~ : Double = 1.0,
) -> @stat.PairedBinaryResult raise IngestError {
  let base_rows = parse_llm_pass_rows(baseline_jsonl)
  let cand_rows = parse_llm_pass_rows(candidate_jsonl)
  let mut base_id_count = 0
  let mut cand_id_count = 0
  for r in base_rows {
    if r.0 is Some(_) {
      base_id_count += 1
    }
  }
  for r in cand_rows {
    if r.0 is Some(_) {
      cand_id_count += 1
    }
  }
  if base_id_count > 0 && base_id_count < base_rows.length() {
    raise IngestError::MalformedJson(
      "baseline JSONL mixes rows with and without 'id' field",
    )
  }
  if cand_id_count > 0 && cand_id_count < cand_rows.length() {
    raise IngestError::MalformedJson(
      "candidate JSONL mixes rows with and without 'id' field",
    )
  }
  let all_have_ids = base_id_count == base_rows.length() &&
    cand_id_count == cand_rows.length()
  let base_flags : Array[Bool] = []
  let cand_flags : Array[Bool] = []
  let mut union_items = 0
  let mut missing_in_candidate = 0
  let mut missing_in_baseline = 0
  if all_have_ids {
    let base_by_id : Map[String, Bool] = Map([])
    for r in base_rows {
      if r.0 is Some(k) {
        if base_by_id.contains(k) {
          raise IngestError::MalformedJson(
            "duplicate item id '\{k}' in baseline JSONL",
          )
        }
        base_by_id[k] = r.1
      }
    }
    let cand_by_id : Map[String, Bool] = Map([])
    for r in cand_rows {
      if r.0 is Some(k) {
        if cand_by_id.contains(k) {
          raise IngestError::MalformedJson(
            "duplicate item id '\{k}' in candidate JSONL",
          )
        }
        cand_by_id[k] = r.1
      }
    }
    for r in base_rows {
      if r.0 is Some(k) {
        match cand_by_id.get(k) {
          Some(cf) => {
            base_flags.push(r.1)
            cand_flags.push(cf)
          }
          None => missing_in_candidate += 1
        }
      }
    }
    for r in cand_rows {
      if r.0 is Some(k) && !base_by_id.contains(k) {
        missing_in_baseline += 1
      }
    }
    union_items = base_by_id.length() + missing_in_baseline
    if base_flags.is_empty() {
      raise IngestError::InsufficientSamples(
        "no overlapping item 'id' values between baseline and candidate JSONL (union=\{union_items})",
      )
    }
  } else {
    if base_id_count != 0 || cand_id_count != 0 {
      raise IngestError::MalformedJson(
        "cannot pair one ID-keyed JSONL stream with an ID-less JSONL stream",
      )
    }
    if base_rows.length() != cand_rows.length() {
      raise IngestError::InsufficientSamples(
        "positional paired comparison requires equal item counts (\{base_rows.length()} vs \{cand_rows.length()}); include 'id' fields to align",
      )
    }
    for i in 0..<base_rows.length() {
      base_flags.push(base_rows[i].1)
      cand_flags.push(cand_rows[i].1)
    }
    union_items = base_rows.length()
  }
  @stat.evaluate_paired_binary(
    base_flags,
    cand_flags,
    alpha~,
    min_abs_gain~,
    max_regression~,
    union_items~,
    missing_in_candidate~,
    missing_in_baseline~,
    min_coverage~,
  ) catch {
    err => raise IngestError::StatFailure(err)
  }
}
