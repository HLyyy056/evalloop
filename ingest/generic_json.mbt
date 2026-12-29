///|
/// Navigate a JSON value using a dot/bracket path expression such as
/// `"benchmarks[0].stats.data"`, `"metrics.http_req_duration.values"`,
/// `"runs.0.latencies"`, or `""` for the root node itself.
pub fn extract_json_path(root : Json, path : String) -> Json raise IngestError {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() || trimmed == "." || trimmed == "$" {
    return root
  }
  // Normalize `[idx]` segments into `.idx` so splitting on `.` handles both.
  let normalized = trimmed
    .replace_all(old="[", new=".")
    .replace_all(old="]", new="")
  let mut cur = root
  for seg_view in normalized.split(".") {
    let seg = seg_view.trim().to_owned()
    if seg.is_empty() || seg == "$" {
      continue
    }
    match cur {
      Object(obj) =>
        match obj.get(seg) {
          Some(next) => cur = next
          None =>
            raise IngestError::PathNotFound("\{path} (missing key '\{seg}')")
        }
      Array(arr) => {
        let idx = @string.parse_int(seg) catch {
          _ =>
            raise IngestError::PathNotFound(
              "\{path} (expected array index, got '\{seg}')",
            )
        }
        if idx < 0 || idx >= arr.length() {
          raise IngestError::PathNotFound(
            "\{path} (index \{idx} out of bounds, len=\{arr.length()})",
          )
        }
        cur = arr[idx]
      }
      _ =>
        raise IngestError::PathNotFound(
          "\{path} (cannot traverse primitive at '\{seg}')",
        )
    }
  }
  cur
}

///|
/// Extract a numeric sample array from arbitrary JSON (e.g., `pytest-benchmark`,
/// `k6`, `wrk`, or custom microservice telemetry) by JSON path.
pub fn ingest_generic_json(
  raw_json : String,
  path~ : String = "",
  metric_name~ : String = "metric",
  unit~ : String = "ms",
  scale~ : Double = 1.0,
  warmup_drop~ : Int32 = 0,
) -> IngestResult raise IngestError {
  if raw_json.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  let root = @json.parse(raw_json) catch {
    err => raise IngestError::MalformedJson(err.to_string())
  }
  let node = extract_json_path(root, path)
  guard node is Array(items) else {
    raise IngestError::MalformedJson(
      "value at path '\{path}' must be a JSON array of numbers",
    )
  }
  let samples : Array[Double] = Array(capacity=items.length())
  for idx, item in items {
    match item {
      Number(v, ..) => samples.push(v * scale)
      _ =>
        raise IngestError::InvalidNumber(
          location="\{path}[\{idx}]",
          raw=item.stringify(),
        )
    }
  }
  let metadata : Map[String, String] = { "json_path": path }
  finalize_ingest(
    "generic_json",
    metric_name,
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
/// Extract a numeric field from every object line in a generic JSONL stream.
pub fn ingest_generic_jsonl(
  raw_jsonl : String,
  field_path~ : String,
  unit~ : String = "ms",
  scale~ : Double = 1.0,
  warmup_drop~ : Int32 = 0,
) -> IngestResult raise IngestError {
  if raw_jsonl.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  let samples : Array[Double] = []
  let mut line_no = 0
  for view in raw_jsonl.split("\n") {
    line_no += 1
    let trimmed = view.trim().to_owned()
    if trimmed.is_empty() {
      continue
    }
    let root = @json.parse(trimmed) catch {
      err => raise IngestError::MalformedJson("line \{line_no}: \{err}")
    }
    let node = extract_json_path(root, field_path)
    match node {
      Number(v, ..) => samples.push(v * scale)
      _ =>
        raise IngestError::InvalidNumber(
          location="line \{line_no}.\{field_path}",
          raw=node.stringify(),
        )
    }
  }
  let metadata : Map[String, String] = { "field_path": field_path }
  finalize_ingest(
    "generic_jsonl",
    field_path,
    unit,
    samples,
    warmup_drop,
    None,
    [],
    Map([]),
    metadata,
  )
}
