///|
/// Build a JSON Schema descriptor for one MCP tool.
fn tool_descriptor(
  name : String,
  description : String,
  properties : Map[String, Json],
  required : Array[String],
) -> Json {
  let req_arr : Array[Json] = required.map(Json::string)
  Json::object({
    "name": Json::string(name),
    "description": Json::string(description),
    "inputSchema": Json::object({
      "type": Json::string("object"),
      "properties": Json::object(properties),
      "required": Json::array(req_arr),
    }),
  })
}

///|
fn schema_prop(typ : String, desc : String) -> Json {
  Json::object({ "type": Json::string(typ), "description": Json::string(desc) })
}

///|
/// Return the static MCP `tools/list` catalog exposed by EvalLoop.
pub fn mcp_tools_catalog() -> Json {
  let tools : Array[Json] = [
    tool_descriptor(
      "evalloop_analyze_samples",
      "Run standalone A-B-A anti-noise statistical analysis (median, consistent MAD, IQR, Mann-Whitney U, deterministic Bootstrap CI, and drift circuit breaker).",
      {
        "a1": schema_prop("array", "Pre-candidate baseline samples (numbers)."),
        "b": schema_prop("array", "Candidate benchmark samples (numbers)."),
        "a2": schema_prop("array", "Post-candidate control samples (numbers)."),
        "direction": schema_prop(
          "string", "Optional: LowerIsBetter (default) or HigherIsBetter.",
        ),
        "max_drift_ratio": schema_prop(
          "number", "Optional: max relative drift between A1 and A2 (default 0.05).",
        ),
        "min_rel_gain": schema_prop(
          "number", "Optional: minimum relative improvement threshold (default 0.01).",
        ),
      },
      ["a1", "b", "a2"],
    ),
    tool_descriptor(
      "evalloop_init_session",
      "Initialize a new EvalLoop deterministic experimentation session with hash-chained WAL.",
      {
        "config": schema_prop(
          "object", "Full ExperimentConfig JSON matching @engine.ExperimentConfig.",
        ),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["config"],
    ),
    tool_descriptor(
      "evalloop_calibrate_baseline",
      "Calibrate baseline weighted metric across configured benchmark cases.",
      {
        "session_id": schema_prop(
          "string", "Optional session_id (defaults to active session).",
        ),
        "snapshot_id": schema_prop(
          "string", "Baseline snapshot identifier (e.g., baseline-0).",
        ),
        "case_samples": schema_prop(
          "object", "Map from case_id to array of numeric baseline samples.",
        ),
        "bottlenecks": schema_prop(
          "array", "Initial Top-K bottleneck metric names (strings).",
        ),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["snapshot_id", "case_samples"],
    ),
    tool_descriptor(
      "evalloop_propose_hypothesis",
      "Validate and admit or reject a structured Hypothesis through the AdmissionGate (schema, bucketing, SHA-256 source fingerprint, track locks).",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "hypothesis": schema_prop("object", "Structured @gate.Hypothesis JSON."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["hypothesis"],
    ),
    tool_descriptor(
      "evalloop_start_eval",
      "Persist an EvalStarted record in the hash-chained WAL before launching an external benchmark runner (prevents duplicate execution after crashes).",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Optional custom evaluation job identifier.",
        ),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      [],
    ),
    tool_descriptor(
      "evalloop_record_eval_failure",
      "Record a compile, runtime, or harness failure on the active evaluation. Transitions to Fixing for retries up to max_fix_attempts or reverts and updates track lock.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "stage": schema_prop(
          "string", "Failure stage such as compile, runtime, or accuracy.",
        ),
        "message": schema_prop("string", "Diagnostic failure message."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["stage", "message"],
    ),
    tool_descriptor(
      "evalloop_ingest_benchmark",
      "Parse raw benchmark telemetry into normalized samples, summary stats, and Top-2 bottlenecks. Supports generic_csv, hyperfine_json, llm_eval_jsonl, generic_json, generic_jsonl, ascend_msprof, and nvidia_ncu.",
      {
        "format": schema_prop(
          "string", "One of: generic_csv, hyperfine_json, llm_eval_jsonl, generic_json, generic_jsonl, ascend_msprof, nvidia_ncu.",
        ),
        "content": schema_prop("string", "Raw CSV, JSON, or JSONL payload."),
        "metric_column": schema_prop(
          "string", "CSV metric column name (for generic_csv).",
        ),
        "filters": schema_prop(
          "array", "Optional array of {column, op, value} CSV filters.",
        ),
        "bottleneck_columns": schema_prop(
          "array", "Optional numeric counter column names to rank Top-2 bottlenecks.",
        ),
        "path": schema_prop(
          "string", "Dot/bracket JSON path (for generic_json / generic_jsonl).",
        ),
        "command_index": schema_prop(
          "integer", "Hyperfine results index (default 0).",
        ),
        "command_filter": schema_prop(
          "string", "Hyperfine command substring selector.",
        ),
        "llm_metric": schema_prop(
          "string", "For llm_eval_jsonl: Score (default), PassFlag, or LatencyMs.",
        ),
        "min_pass_rate": schema_prop(
          "number", "Optional accuracy pass-rate threshold for llm_eval_jsonl.",
        ),
        "target_name": schema_prop(
          "string", "Optional op/kernel filter for CSV presets.",
        ),
        "scale": schema_prop(
          "number", "Optional numeric scale multiplier (default 1.0).",
        ),
        "unit": schema_prop(
          "string", "Optional metric unit string (default ms).",
        ),
        "warmup_drop": schema_prop(
          "integer", "Leading warmup samples to discard (default 0).",
        ),
      },
      ["format", "content"],
    ),
    tool_descriptor(
      "evalloop_evaluate_aba",
      "Submit multi-case A-B-A benchmark measurements for the active candidate, settle promotion/revert/track-lock/drift-halt, and harvest lessons to KB.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "measurements": schema_prop(
          "array", "Array of @stat.CaseMeasurement objects.",
        ),
        "new_bottlenecks": schema_prop(
          "array", "Optional refreshed Top-K bottlenecks if promoted.",
        ),
        "domain": schema_prop(
          "string", "Optional KB domain label for automatic experience harvesting.",
        ),
        "tags": schema_prop("array", "Optional KB context tags."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["measurements"],
    ),
    tool_descriptor(
      "evalloop_cancel_candidate",
      "Cancel the current pending or fixing candidate without running another benchmark.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "reason": schema_prop("string", "Reason for abandoning candidate."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["reason"],
    ),
    tool_descriptor(
      "evalloop_recover_wal",
      "Recover and replay an experiment session from a JSONL WAL string, handling torn tail writes and interrupted inflight evaluations safely.",
      {
        "config": schema_prop("object", "ExperimentConfig JSON."),
        "wal_jsonl": schema_prop("string", "Raw JSONL WAL content."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["config", "wal_jsonl"],
    ),
    tool_descriptor(
      "evalloop_get_status",
      "Return the active session's EngineStatus, forensic diagnostics, and WAL hash integrity.",
      { "session_id": schema_prop("string", "Optional session_id.") },
      [],
    ),
    tool_descriptor(
      "evalloop_query_kb",
      "Retrieve top-K verified wins and refuted anti-patterns using context feature-weighted similarity scoring.",
      {
        "query": schema_prop("object", "Structured @kb.KbQuery JSON."),
        "export_markdown": schema_prop(
          "boolean", "Optional: if true, also return full Markdown handbook.",
        ),
      },
      ["query"],
    ),
    tool_descriptor(
      "evalloop_generate_report",
      "Generate diagnostic artifacts: markdown, html, svg_trajectory, svg_tracks, svg_aba, or wal_jsonl.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "format": schema_prop(
          "string", "One of: markdown, html, svg_trajectory, svg_tracks, svg_aba, wal_jsonl.",
        ),
      },
      ["format"],
    ),
  ]
  Json::object({ "tools": Json::array(tools) })
}

///|
/// Return the static MCP `resources/list` catalog.
pub fn mcp_resources_catalog() -> Json {
  Json::object({
    "resources": Json::array([
      Json::object({
        "uri": Json::string("evalloop://status"),
        "name": Json::string("Active Session Status"),
        "description": Json::string(
          "JSON status and forensic diagnostics for the active EvalLoop session.",
        ),
        "mimeType": Json::string("application/json"),
      }),
      Json::object({
        "uri": Json::string("evalloop://wal"),
        "name": Json::string("Hash-Chained WAL Ledger"),
        "description": Json::string(
          "Append-only JSONL Write-Ahead Log of the active session.",
        ),
        "mimeType": Json::string("application/x-ndjson"),
      }),
      Json::object({
        "uri": Json::string("evalloop://report.md"),
        "name": Json::string("Markdown Diagnostic Report"),
        "description": Json::string(
          "Human- and agent-readable Markdown handoff report.",
        ),
        "mimeType": Json::string("text/markdown"),
      }),
      Json::object({
        "uri": Json::string("evalloop://kb.md"),
        "name": Json::string("Experience Knowledge Base Handbook"),
        "description": Json::string(
          "Verified wins and refuted anti-patterns exported as Markdown.",
        ),
        "mimeType": Json::string("text/markdown"),
      }),
    ]),
  })
}
