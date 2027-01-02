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
fn schema_enum(values : Array[String], desc : String) -> Json {
  Json::object({
    "type": Json::string("string"),
    "enum": Json::array(values.map(Json::string)),
    "description": Json::string(desc),
  })
}

///|
fn schema_array(items : Json, desc : String) -> Json {
  Json::object({
    "type": Json::string("array"),
    "items": items,
    "description": Json::string(desc),
  })
}

///|
fn schema_object(
  properties : Map[String, Json],
  required : Array[String],
  desc : String,
) -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object(properties),
    "required": Json::array(required.map(Json::string)),
    "description": Json::string(desc),
  })
}

///|
/// Return the static MCP `tools/list` catalog exposed by EvalLoop (22 tools)
/// with structured nested JSON Schema definitions for strict client validation.
pub fn mcp_tools_catalog() -> Json {
  let num_arr = (desc : String) => {
    schema_array(Json::object({ "type": Json::string("number") }), desc)
  }
  let str_arr = (desc : String) => {
    schema_array(Json::object({ "type": Json::string("string") }), desc)
  }
  let bool_arr = (desc : String) => {
    schema_array(Json::object({ "type": Json::string("boolean") }), desc)
  }
  let case_spec_schema = schema_object(
    {
      "case_id": schema_prop("string", "Unique benchmark case identifier."),
      "weight": schema_prop(
        "number", "Positive case weight (normalized by total_weight).",
      ),
      "role": schema_enum(
        ["Primary", "Boundary", "Guard"],
        "Role in promotion and guard-regression checks.",
      ),
      "max_regression_ratio": schema_prop(
        "number", "Maximum tolerated relative regression ratio (e.g. 0.02).",
      ),
    },
    ["case_id", "weight", "role", "max_regression_ratio"],
    "Frozen benchmark case specification.",
  )
  let config_schema = schema_object(
    {
      "session_id": schema_prop("string", "Unique session identifier."),
      "title": schema_prop("string", "Human-readable experiment title."),
      "description": schema_prop("string", "Experiment goal description."),
      "direction": schema_enum(
        ["LowerIsBetter", "HigherIsBetter"],
        "Optimization direction.",
      ),
      "goal_metric": schema_prop(
        "number", "Optional target weighted metric that triggers GoalReached.",
      ),
      "max_evals": schema_prop(
        "integer", "Total evaluation budget including calibration.",
      ),
      "max_fix_attempts": schema_prop(
        "integer", "Maximum compile/runtime/accuracy repair retries per candidate.",
      ),
      "aba": schema_prop(
        "object", "A-B-A statistical configuration (@stat.AbaConfig).",
      ),
      "gate": schema_prop(
        "object", "Admission gate tracks, schema, and budgets (@gate.GateConfig).",
      ),
      "cases": schema_array(
        case_spec_schema, "Frozen multi-case suite weights and guardrails.",
      ),
      "require_confirmation_run": schema_prop(
        "boolean", "Optional: require an independent confirmation evaluation before promoting a passing candidate.",
      ),
      "scoring_mode": schema_enum(
        ["Arithmetic", "GeometricMean"],
        "Optional suite aggregation mode (default Arithmetic; GeometricMean gives small and large cases equal relative weight).",
      ),
      "min_guard_weight_fraction": schema_prop(
        "number", "Optional minimum Guard case weight fraction in (0, 1] enforced at config validation (e.g. 0.25).",
      ),
      "holdout": schema_object(
        {
          "enabled": schema_prop(
            "boolean", "Enable leak-free private Holdout acceptance gate before promotions.",
          ),
          "suite_hash": schema_prop(
            "string", "Optional pinned canonical SHA-256 hash over (case_id, weight) pairs. When omitted, EvalLoop automatically pins the first non-overlapping valid holdout submission's suite_hash (TOFU) for subsequent retests.",
          ),
          "manifest_sha256": schema_prop(
            "string", "Optional content/version manifest SHA-256 required on holdout submissions to guard against unchanged IDs with modified underlying data.",
          ),
          "min_cases": schema_prop(
            "integer", "Minimum number of private holdout cases required.",
          ),
          "max_case_regression_ratio": schema_prop(
            "number", "Maximum tolerated relative regression per holdout case.",
          ),
          "max_aggregate_regression_ratio": schema_prop(
            "number", "Maximum tolerated aggregate regression across holdout suite.",
          ),
          "max_tail_regression_ratio": schema_prop(
            "number", "Maximum tolerated upper-tail mean regression per holdout case.",
          ),
          "scoring_mode": schema_enum(
            ["Arithmetic", "GeometricMean"],
            "Holdout aggregation mode (default GeometricMean).",
          ),
          "max_retests": schema_prop(
            "integer", "Maximum bounded Retest retries before escalating to Reject.",
          ),
        },
        [
          "enabled", "min_cases", "max_case_regression_ratio", "max_aggregate_regression_ratio",
          "max_tail_regression_ratio", "max_retests",
        ],
        "Optional isolated Holdout acceptance gate policy.",
      ),
      "enforce_environment_match": schema_prop(
        "boolean", "Optional: require runtime EnvironmentFingerprint to match calibration binding (default true).",
      ),
    },
    [
      "session_id", "title", "description", "direction", "max_evals", "max_fix_attempts",
      "aba", "gate", "cases",
    ],
    "Full frozen ExperimentConfig JSON matching @engine.ExperimentConfig.",
  )
  let hypothesis_schema = schema_object(
    {
      "hypothesis_id": schema_prop("string", "Unique hypothesis identifier."),
      "track": schema_prop("string", "Configured optimization track name."),
      "title": schema_prop("string", "Concise hypothesis title."),
      "mechanism": schema_prop(
        "string", "Causal mechanism explaining expected improvement.",
      ),
      "target_metric": schema_prop(
        "string", "Target bottleneck metric name from top_bottlenecks.",
      ),
      "cross_bottleneck_reason": schema_prop(
        "string", "Required justification when targeting a non-top bottleneck.",
      ),
      "params": schema_prop(
        "object", "Typed parameter map matching GateConfig.param_schemas.",
      ),
      "target_files": str_arr("Workspace-relative files modified by candidate."),
      "patch_content": schema_prop(
        "string", "Source patch or canonical diff hashed via SHA-256.",
      ),
      "falsification": schema_object(
        {
          "expected_direction": schema_enum(
            ["LowerIsBetter", "HigherIsBetter"],
            "Expected improvement direction.",
          ),
          "min_expected_rel_gain": schema_prop(
            "number", "Minimum relative gain required; below this falsifies the hypothesis.",
          ),
          "falsify_if": schema_prop(
            "string", "Explicit falsification criterion.",
          ),
          "guard_invariants": str_arr("Correctness invariants that must hold."),
        },
        [
          "expected_direction", "min_expected_rel_gain", "falsify_if", "guard_invariants",
        ],
        "Enforced falsification contract.",
      ),
      "expected_mechanism": schema_object(
        {
          "mechanism_tag": schema_prop(
            "string", "Expected execution path or optimization mechanism tag.",
          ),
          "hit_cases": str_arr(
            "Cases that MUST observe mechanism_tag during evaluation.",
          ),
          "forbid_cases": str_arr(
            "Cases that MUST NOT trigger mechanism_tag (leak guard).",
          ),
        },
        ["mechanism_tag", "hit_cases", "forbid_cases"],
        "Optional execution-path contract (both hit_cases and forbid_cases must be explicitly reported in observed_mechanisms; missing keys fail closed).",
      ),
    },
    [
      "hypothesis_id", "track", "title", "mechanism", "target_metric", "params",
      "target_files", "patch_content", "falsification",
    ],
    "Structured @gate.Hypothesis JSON.",
  )
  let measurement_schema = schema_object(
    {
      "case_id": schema_prop(
        "string", "Must match a frozen case_id from ExperimentConfig.cases.",
      ),
      "weight": schema_prop(
        "number", "Ignored on server (overwritten from frozen config.cases).",
      ),
      "role": schema_enum(
        ["Primary", "Boundary", "Guard"],
        "Ignored on server (overwritten from frozen config.cases).",
      ),
      "accuracy_passed": schema_prop(
        "boolean", "Whether correctness invariants passed on this case (fallback when accuracy_status is omitted).",
      ),
      "accuracy_status": schema_enum(
        ["Passed", "Failed", "Unverified"],
        "Optional explicit three-state correctness verification status.",
      ),
      "max_regression_ratio": schema_prop(
        "number", "Ignored on server (overwritten from frozen config.cases).",
      ),
      "a1": num_arr("Pre-candidate control window samples."),
      "b": num_arr("Candidate window samples."),
      "a2": num_arr("Post-candidate control window samples."),
    },
    ["case_id", "accuracy_passed", "a1", "b", "a2"],
    "One benchmark case A-B-A measurement payload.",
  )
  let tools : Array[Json] = [
    tool_descriptor(
      "evalloop_analyze_samples",
      "Run standalone A-B-A anti-noise statistical analysis (median, consistent MAD, IQR, lag-1 autocorrelation, exact/asymptotic Mann-Whitney U, exact O((n+m)log(n+m)log R) Hodges-Lehmann, 3-window conservative Bootstrap CI, and drift circuit breaker).",
      {
        "a1": num_arr("Pre-candidate baseline samples."),
        "b": num_arr("Candidate benchmark samples."),
        "a2": num_arr("Post-candidate control samples."),
        "direction": schema_enum(
          ["LowerIsBetter", "HigherIsBetter"],
          "Optional optimization direction (default LowerIsBetter).",
        ),
        "max_drift_ratio": schema_prop(
          "number", "Optional max relative drift between A1 and A2 (default 0.05).",
        ),
        "min_rel_gain": schema_prop(
          "number", "Optional minimum relative improvement threshold (default 0.01).",
        ),
        "alpha": schema_prop(
          "number", "Optional significance level (default 0.05).",
        ),
        "require_significance": schema_prop(
          "boolean", "Require exact/asymptotic MWU p < alpha and conservative Bootstrap CI > 0.",
        ),
        "warmup_drop": schema_prop(
          "integer", "Leading warmup samples dropped per window (default 0).",
        ),
        "min_samples_per_window": schema_prop(
          "integer", "Minimum post-warmup samples per window (default 3).",
        ),
      },
      ["a1", "b", "a2"],
    ),
    tool_descriptor(
      "evalloop_evaluate_interleaved",
      "Run counterbalanced multi-block interleaved AB/BA evaluation (e.g. ABBA) using exact/asymptotic Wilcoxon Signed-Rank test and block Bootstrap CI to cancel linear thermal drift and detect order bias.",
      {
        "blocks": schema_array(
          schema_object(
            {
              "block_id": schema_prop("integer", "1-based block index."),
              "order": schema_enum(
                ["AB", "BA"],
                "Execution order within block.",
              ),
              "baseline_value": schema_prop(
                "number", "Baseline measurement in this block.",
              ),
              "candidate_value": schema_prop(
                "number", "Candidate measurement in this block.",
              ),
            },
            ["block_id", "order", "baseline_value", "candidate_value"],
            "Counterbalanced paired block measurement.",
          ),
          "Array of AB/BA interleaved blocks.",
        ),
        "direction": schema_enum(
          ["LowerIsBetter", "HigherIsBetter"],
          "Optional optimization direction (default LowerIsBetter).",
        ),
        "min_abs_gain": schema_prop(
          "number", "Minimum absolute median improvement (default 0.0).",
        ),
        "min_rel_gain": schema_prop(
          "number", "Minimum relative median gain (default 0.01).",
        ),
        "max_regression_ratio": schema_prop(
          "number", "Maximum tolerated relative regression (default 0.02).",
        ),
        "alpha": schema_prop("number", "Significance level (default 0.05)."),
        "min_blocks": schema_prop(
          "integer", "Minimum required paired blocks (default 4).",
        ),
      },
      ["blocks"],
    ),
    tool_descriptor(
      "evalloop_evaluate_paired_binary",
      "Run exact McNemar test and Newcombe-Wilson Method 10 paired difference CI for per-item binary pass/fail evaluations (ideal for LLM, RAG, and unit-test benchmarks). Provide either `counts`, (`baseline_pass` + `candidate_pass`), or (`baseline_jsonl` + `candidate_jsonl`).",
      {
        "counts": schema_object(
          {
            "both_pass": schema_prop("integer", "Items passing both (n11)."),
            "base_only_pass": schema_prop(
              "integer", "Regressions: baseline passed, candidate failed (n10).",
            ),
            "cand_only_pass": schema_prop(
              "integer", "Fixes: baseline failed, candidate passed (n01).",
            ),
            "both_fail": schema_prop("integer", "Items failing both (n00)."),
          },
          ["both_pass", "base_only_pass", "cand_only_pass", "both_fail"],
          "2x2 paired contingency counts.",
        ),
        "baseline_pass": bool_arr("Aligned per-item baseline pass flags."),
        "candidate_pass": bool_arr("Aligned per-item candidate pass flags."),
        "baseline_jsonl": schema_prop(
          "string", "Baseline LLM eval JSONL payload (aligned by id or index).",
        ),
        "candidate_jsonl": schema_prop(
          "string", "Candidate LLM eval JSONL payload (aligned by id or index).",
        ),
        "alpha": schema_prop("number", "Significance level (default 0.05)."),
        "min_abs_gain": schema_prop(
          "number", "Minimum absolute pass-rate improvement (default 0.0).",
        ),
        "max_regression": schema_prop(
          "number", "Maximum tolerated pass-rate drop (default 0.02).",
        ),
        "min_coverage": schema_prop(
          "number", "Minimum matched/union item coverage required for Promote (default 1.0).",
        ),
      },
      [],
    ),
    tool_descriptor(
      "evalloop_init_session",
      "Initialize a new EvalLoop deterministic experimentation session with hash-chained WAL.",
      {
        "config": config_schema,
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["config"],
    ),
    tool_descriptor(
      "evalloop_calibrate_baseline",
      "Calibrate baseline weighted metric across configured benchmark cases, optionally binding an immutable runtime EnvironmentFingerprint.",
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
        "bottlenecks": str_arr("Initial Top-K bottleneck metric names."),
        "environment": schema_object(
          {
            "hardware": schema_prop("string", "Hardware/SoC/CPU identifier."),
            "toolchain": schema_prop(
              "string", "Compiler/runtime/driver version string.",
            ),
            "os_kernel": schema_prop("string", "Optional OS/kernel version."),
            "runner_sha256": schema_prop(
              "string", "Optional benchmark harness SHA-256.",
            ),
            "extra": schema_prop(
              "object", "Optional key-value metadata strings.",
            ),
          },
          ["hardware", "toolchain", "extra"],
          "Optional runtime EnvironmentFingerprint bound at calibration.",
        ),
        "artifact_digest": schema_object(
          {
            "artifact_id": schema_prop(
              "string", "Baseline artifact ID (must match snapshot_id).",
            ),
            "content_sha256": schema_prop(
              "string", "Immutable content SHA-256 of the baseline artifact.",
            ),
            "media_type": schema_prop("string", "Optional artifact media type."),
          },
          ["artifact_id", "content_sha256"],
          "Optional WAL-chained baseline ArtifactDigest (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before calibration.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before calibration.",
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
        "hypothesis": hypothesis_schema,
        "artifact_digest": schema_object(
          {
            "artifact_id": schema_prop(
              "string", "Candidate artifact ID (must match hypothesis.hypothesis_id).",
            ),
            "content_sha256": schema_prop(
              "string", "Immutable content SHA-256 of the candidate artifact.",
            ),
            "media_type": schema_prop("string", "Optional artifact media type."),
          },
          ["artifact_id", "content_sha256"],
          "Optional WAL-chained candidate ArtifactDigest (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before admission.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before admission.",
        ),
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
      "Record a compile, runtime, or harness failure on the active Evaluating job. Requires matching job_id to reject stale or anonymous callbacks. Transitions to Fixing for retries up to max_fix_attempts or reverts and updates track lock.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Required non-empty job_id matching the active Evaluating job_id (prevents stale or anonymous callbacks from harming active jobs).",
        ),
        "stage": schema_prop(
          "string", "Failure stage such as compile, runtime, or accuracy.",
        ),
        "message": schema_prop("string", "Diagnostic failure message."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["job_id", "stage", "message"],
    ),
    tool_descriptor(
      "evalloop_heartbeat",
      "Renew the live task lease (.evalloop.lease.json) for an active Evaluating job without rewriting the WAL or session state. Keeps long-running benchmarks alive while keeping JSON-RPC ping strictly read-only.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Required active Evaluating job_id whose lease should be renewed.",
        ),
        "lease_ttl_ms": schema_prop(
          "integer", "Optional positive lease TTL override in milliseconds.",
        ),
      },
      ["job_id"],
    ),
    tool_descriptor(
      "evalloop_ingest_benchmark",
      "Parse raw benchmark telemetry into normalized samples, summary stats, and Top-2 bottlenecks. Supports generic_csv, hyperfine_json, llm_eval_jsonl, generic_json, generic_jsonl, ascend_msprof, and nvidia_ncu.",
      {
        "format": schema_enum(
          [
            "generic_csv", "hyperfine_json", "llm_eval_jsonl", "generic_json", "generic_jsonl",
            "ascend_msprof", "nvidia_ncu",
          ],
          "Input telemetry format.",
        ),
        "content": schema_prop("string", "Raw CSV, JSON, or JSONL payload."),
        "metric_column": schema_prop(
          "string", "CSV metric column name (for generic_csv).",
        ),
        "filters": schema_array(
          schema_object(
            {
              "column": schema_prop("string", "Column name."),
              "op": schema_enum(
                ["Equals", "Contains", "Prefix"],
                "Filter operator.",
              ),
              "value": schema_prop("string", "Target match value."),
            },
            ["column", "op", "value"],
            "Row filter predicate.",
          ),
          "Optional CSV row filters.",
        ),
        "bottleneck_columns": str_arr(
          "Optional numeric counter column names to rank Top-2 bottlenecks.",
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
        "llm_metric": schema_enum(
          ["Score", "PassFlag", "LatencyMs"],
          "For llm_eval_jsonl: Score (default), PassFlag, or LatencyMs.",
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
      "Submit multi-case A-B-A benchmark measurements for the active candidate. Returns unified three-layer decision (statistical_verdict, contract_outcome, final_decision) while enforcing frozen weights/guardrails, three-state AccuracyStatus, hypothesis falsification, session alpha-spending, chained env-shift normalization, and KB harvesting.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Required and must match active job_id when already in Evaluating phase.",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "measurements": schema_array(
          measurement_schema, "Complete array of measurements covering every frozen case_id.",
        ),
        "allow_unverified": schema_prop(
          "boolean", "Optional: allow Unverified accuracy status to promote (default false).",
        ),
        "new_bottlenecks": str_arr(
          "Optional refreshed Top-K bottlenecks if promoted.",
        ),
        "environment": schema_prop(
          "object", "Optional current runtime EnvironmentFingerprint (required when baseline bound an environment).",
        ),
        "observed_mechanisms": schema_prop(
          "object", "Optional map of case_id -> array of observed path tags (every case in hit_cases and forbid_cases must appear explicitly; missing keys fail closed).",
        ),
        "domain": schema_prop(
          "string", "Optional KB domain label for automatic experience harvesting.",
        ),
        "tags": str_arr("Optional KB context tags."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["measurements"],
    ),
    tool_descriptor(
      "evalloop_evaluate_abba",
      "Submit counterbalanced multi-block interleaved ABBA measurements natively into the active EvalLoop session. Returns unified three-layer decision (statistical_verdict, contract_outcome, final_decision), enforces three-state AccuracyStatus, falsification contracts, alpha-spending, and persists AbbaEvalCompleted into the hash-chained WAL.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "case_id": schema_prop(
          "string", "Optional configured case_id (defaults to sole case in single-case sessions).",
        ),
        "job_id": schema_prop(
          "string", "Required and must match active job_id when already in Evaluating phase.",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "blocks": schema_array(
          schema_object(
            {
              "block_id": schema_prop("integer", "1-based block index."),
              "order": schema_enum(
                ["AB", "BA"],
                "Execution order within block.",
              ),
              "baseline_value": schema_prop(
                "number", "Baseline measurement in this block.",
              ),
              "candidate_value": schema_prop(
                "number", "Candidate measurement in this block.",
              ),
            },
            ["block_id", "order", "baseline_value", "candidate_value"],
            "Counterbalanced paired block measurement.",
          ),
          "Array of AB/BA interleaved blocks.",
        ),
        "accuracy_status": schema_enum(
          ["Passed", "Failed", "Unverified"],
          "Three-state correctness verification status (default Unverified; pass Passed after running verification).",
        ),
        "allow_unverified": schema_prop(
          "boolean", "Optional: allow Unverified accuracy status to promote (default false).",
        ),
        "min_blocks": schema_prop(
          "integer", "Minimum required paired blocks (default 4).",
        ),
        "new_bottlenecks": str_arr(
          "Optional refreshed Top-K bottlenecks if promoted.",
        ),
        "environment": schema_prop(
          "object", "Optional current runtime EnvironmentFingerprint.",
        ),
        "observed_mechanisms": schema_prop(
          "object", "Optional map of case_id -> array of observed mechanism tags.",
        ),
        "domain": schema_prop(
          "string", "Optional KB domain label for automatic experience harvesting.",
        ),
        "tags": str_arr("Optional KB context tags."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["blocks"],
    ),
    tool_descriptor(
      "evalloop_evaluate_holdout",
      "Run the isolated, leak-free private Holdout acceptance gate while the session is in AwaitingHoldout. Returns ONLY sanitized verdict/category/case_count (never leaks holdout case IDs, timings, or per-case numbers into MCP output or the WAL). Auto-pins the first valid submission's suite_hash (TOFU) when holdout.suite_hash is omitted.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Required fresh unique job_id for this holdout evaluation.",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "measurements": schema_array(
          measurement_schema, "Private holdout suite CaseMeasurement[] (must not overlap dev cases).",
        ),
        "allow_unverified": schema_prop(
          "boolean", "Optional: allow Unverified accuracy status on holdout cases (default false).",
        ),
        "environment": schema_prop(
          "object", "Optional current runtime EnvironmentFingerprint (required when baseline bound an environment).",
        ),
        "manifest_sha256": schema_prop(
          "string", "Optional holdout dataset content/version manifest SHA-256 (required when holdout.manifest_sha256 is configured).",
        ),
        "domain": schema_prop(
          "string", "Optional KB domain label for automatic experience harvesting.",
        ),
        "tags": str_arr("Optional KB context tags."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["job_id", "measurements"],
    ),
    tool_descriptor(
      "evalloop_evaluate_multi_objective_holdout",
      "Run the isolated, leak-free heterogeneous multi-objective private Holdout acceptance gate while the session is in AwaitingHoldout. Enforces each frozen MetricSpec's direction, statistical modality (explicit MetricSpec.modality or TOFU-bound from the first dev evaluation, surviving WAL replay and rejecting cross-phase/retry modality switches with ConfigMismatch before mutating state or burning retries), HardConstraint limit & constraint_stat (Median|Mean|P95|P99|Max|Min|Sum; defaults to Median; Sum uses permutation-invariant neumaier_sorted_sum with ULP boundary guard — use integer minor units for strict decimal accounting), GuardConstraint margin, scalar deterministic resource checks (n >= 1 for Max|Min|Sum), per-item paired binary metrics (Exact McNemar / Newcombe-Wilson CI / Wilson proportion HardConstraint), and per-objective aggregate non-inferiority across 1..N private cases without leaking private case IDs, metric values, or timings. Auto-pins the first valid submission's suite_hash (TOFU) when holdout.suite_hash is omitted.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "job_id": schema_prop(
          "string", "Required fresh unique job_id for this multi-objective holdout evaluation.",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "cases": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Private MultiObjectiveHoldoutCase[] ({case_id, weight, accuracy_status?, measurements: MetricMeasurement[], paired_binary_measurements?: [{metric_id, counts | (baseline_items, candidate_items), min_coverage?}]}).",
        ),
        "allow_unverified": schema_prop(
          "boolean", "Optional: allow Unverified accuracy status on holdout cases (default false).",
        ),
        "environment": schema_prop(
          "object", "Optional current runtime EnvironmentFingerprint (required when baseline bound an environment).",
        ),
        "manifest_sha256": schema_prop(
          "string", "Optional holdout dataset content/version manifest SHA-256 (required when holdout.manifest_sha256 is configured).",
        ),
        "domain": schema_prop(
          "string", "Optional KB domain label for automatic experience harvesting.",
        ),
        "tags": str_arr("Optional KB context tags."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["job_id", "cases"],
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
      "Recover and replay an experiment session from a JSONL WAL string, verifying config fingerprint and SHA-256 hash chain while safely handling torn tail writes and interrupted inflight evaluations.",
      {
        "config": config_schema,
        "wal_jsonl": schema_prop("string", "Raw JSONL WAL content."),
        "timestamp_ms": schema_prop(
          "integer", "Optional logical timestamp in ms.",
        ),
      },
      ["config", "wal_jsonl"],
    ),
    tool_descriptor(
      "evalloop_get_status",
      "Return the active session's EngineStatus (including alpha-spending and env-shift metrics), forensic diagnostics, and WAL hash integrity.",
      { "session_id": schema_prop("string", "Optional session_id.") },
      [],
    ),
    tool_descriptor(
      "evalloop_plan_evaluation",
      "Pre-execution sample-size and statistical feasibility planner. Mirrors the live engine's exact vs. asymptotic test dispatch (Wilcoxon exact 2/2^n for n<=18, continuity-corrected normal for n>18; Mann-Whitney exact 2/C(3k,k) for 2*k^2<=400, continuity-corrected normal above) plus Holm-Bonferroni scaling across Primary cases against the active session's next alpha-spending threshold (or standalone alpha), enforces frozen min_samples_per_window & warmup_drop, verifies lifecycle phase and accuracy readiness, and separates exact minimum reachable units from balanced recommendations before spending compute.",
      {
        "session_id": schema_prop(
          "string", "Optional session_id (if omitted with an active session, uses active session; if no session exists, computes standalone plan).",
        ),
        "protocol": schema_enum(
          ["abba", "aba"],
          "Evaluation protocol: 'abba' (default) or 'aba'.",
        ),
        "planned_units": schema_prop(
          "integer", "Planned ABBA block count or A-B-A samples per window (default 6).",
        ),
        "min_required_units": schema_prop(
          "integer", "Minimum required blocks (ABBA default 4) or samples/window (ABA default 3).",
        ),
        "warmup_runs": schema_prop(
          "integer", "Unrecorded warmup iterations per side (default 1).",
        ),
        "warmup_drop": schema_prop(
          "integer", "Standalone post-capture leading samples dropped per window for 'aba' (ignored when active session supplies frozen aba.warmup_drop).",
        ),
        "primary_cases": schema_prop(
          "integer", "Standalone Primary case count for Holm-Bonferroni adjustment on 'aba' (ignored when active session supplies frozen cases).",
        ),
        "alpha": schema_prop(
          "number", "Standalone significance threshold (ignored when active session supplies alpha-spending).",
        ),
        "require_significance": schema_prop(
          "boolean", "Standalone strict significance flag (default true).",
        ),
        "accuracy_configured": schema_prop(
          "boolean", "Whether stdout/verify-cmd correctness checking is configured (default false).",
        ),
      },
      [],
    ),
    tool_descriptor(
      "evalloop_query_kb",
      "Retrieve top-K verified wins and refuted anti-patterns using context feature-weighted similarity scoring.",
      {
        "query": schema_object(
          {
            "domain": schema_prop("string", "Target workload domain."),
            "track": schema_prop("string", "Optional preferred track."),
            "bottleneck": schema_prop("string", "Optional target bottleneck."),
            "tags": str_arr("Context tags for Jaccard similarity."),
            "numeric_profile": schema_prop(
              "object", "Numeric feature map for RBF similarity.",
            ),
            "top_k": schema_prop("integer", "Maximum matches to return."),
          },
          ["domain", "tags", "numeric_profile", "top_k"],
          "Structured @kb.KbQuery JSON.",
        ),
        "export_markdown": schema_prop(
          "boolean", "Optional: if true, also return full Markdown handbook.",
        ),
      },
      ["query"],
    ),
    tool_descriptor(
      "evalloop_evaluate_paired_binary_session",
      "Submit paired binary pass/fail contingency counts (or aligned baseline/candidate item arrays) natively into the active HigherIsBetter single-Primary session using exact McNemar + Newcombe-Wilson CI, alpha-spending, falsification, and crash-safe WAL.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "counts": schema_object(
          {
            "both_pass": schema_prop("integer", "n11"),
            "base_only_pass": schema_prop("integer", "n10 regressions"),
            "cand_only_pass": schema_prop("integer", "n01 improvements"),
            "both_fail": schema_prop("integer", "n00"),
          },
          ["both_pass", "base_only_pass", "cand_only_pass", "both_fail"],
          "Optional 2x2 paired contingency table.",
        ),
        "baseline_items": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Optional array of {id, passed} baseline outcomes.",
        ),
        "candidate_items": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Optional array of {id, passed} candidate outcomes.",
        ),
        "case_id": schema_prop("string", "Optional case_id check."),
        "job_id": schema_prop(
          "string", "Unique job_id (required when phase is Evaluating).",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "min_coverage": schema_prop(
          "number", "Minimum matched-item coverage ratio (default 1.0).",
        ),
        "new_bottlenecks": str_arr("Optional updated bottlenecks."),
        "environment": schema_prop(
          "object", "Optional EnvironmentFingerprint JSON.",
        ),
        "observed_mechanisms": schema_prop(
          "object", "Optional execution-path telemetry map.",
        ),
        "domain": schema_prop("string", "Optional KB domain."),
        "tags": str_arr("Optional KB tags."),
      },
      [],
    ),
    tool_descriptor(
      "evalloop_evaluate_multi_objective",
      "Submit heterogeneous multi-objective measurements combining continuous A-B-A / scalar deterministic resource metrics (HardConstraint with optional constraint_stat Median|Mean|P95|P99|Max|Min|Sum defaulting to Median; Sum uses permutation-invariant neumaier_sorted_sum with ULP boundary guard — use integer minor units for strict decimal accounting; Max|Min|Sum accept n >= 1) AND per-item paired binary metrics (Exact McNemar / Newcombe-Wilson CI / Wilson proportion HardConstraint) in a single session with frozen per-metric modality (explicit MetricSpec.modality = PairedBinary|ContinuousAba|DeterministicScalar + optional sample_unit, or TOFU-bound from the first dev evaluation and enforced across confirmation, holdout, retry, and WAL recovery), shared Holm-Bonferroni FWER control, baseline-feasible Pareto frontier antichain tracking, and fail-closed default Unverified accuracy.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "measurements": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Array of MetricMeasurement objects ({metric_id, a1, b, a2}). May be [] when all metrics are supplied via paired_binary_measurements.",
        ),
        "paired_binary_measurements": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Optional array of paired-binary metric entries ({metric_id, counts | (baseline_items, candidate_items), union_items?, missing_in_candidate?, missing_in_baseline?, min_coverage?}).",
        ),
        "accuracy_status": schema_enum(
          ["Passed", "Failed", "Unverified"],
          "Explicit three-state correctness verification status (defaults to Unverified / fail-closed).",
        ),
        "allow_unverified": schema_prop(
          "boolean", "Allow Unverified accuracy to proceed (default false).",
        ),
        "objective_non_inferiority_margin": schema_prop(
          "number", "Relative margin for non-inferiority of secondary objectives (default 0.01).",
        ),
        "job_id": schema_prop(
          "string", "Unique job_id (required when phase is Evaluating).",
        ),
        "baseline_snapshot_id": schema_prop(
          "string", "Optional reference snapshot ID being compared against (must match expected_baseline_snapshot_id; required when config.require_baseline_snapshot_id is true).",
        ),
        "baseline_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound baseline artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "candidate_artifact_sha256": schema_prop(
          "string", "Optional WAL-bound candidate artifact content_sha256 (required when config.require_artifact_digests is true).",
        ),
        "dataset_sha256": schema_prop(
          "string", "Optional live dataset SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "evaluator_sha256": schema_prop(
          "string", "Optional live evaluator SHA-256 verified against WAL SessionProvenance before settlement.",
        ),
        "new_bottlenecks": str_arr("Optional updated bottlenecks."),
        "environment": schema_prop(
          "object", "Optional EnvironmentFingerprint JSON.",
        ),
        "observed_mechanisms": schema_prop(
          "object", "Optional execution-path telemetry map.",
        ),
        "domain": schema_prop("string", "Optional KB domain."),
        "tags": str_arr("Optional KB tags."),
      },
      ["measurements"],
    ),
    tool_descriptor(
      "evalloop_evaluate_sequential",
      "Stateless always-valid sequential betting martingale e-process check (Ville's inequality Type-I error <= alpha under continuous peeking) supporting paired AB/BA blocks or paired binary pass/fail streams. Requires conditional zero-median increments (independent sampling units suffice); emits diff_autocorr_lag1, dependence_warning, confirmation_recommended (true for EarlyStopPromote before 10 blocks or under autocorrelation warning), and assumption_note.",
      {
        "mode": schema_enum(
          ["paired_abba", "paired_binary"],
          "Stream mode: 'paired_abba' (default) or 'paired_binary'.",
        ),
        "blocks": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Chronological InterleavedBlock array for mode='paired_abba'.",
        ),
        "items": schema_array(
          Json::object({ "type": Json::string("object") }),
          "Chronological PairedBinaryItem array for mode='paired_binary'.",
        ),
        "direction": schema_enum(
          ["LowerIsBetter", "HigherIsBetter"],
          "Optimization direction for mode='paired_abba'.",
        ),
        "null_model": schema_enum(
          ["zero_median_sign", "symmetric_difference"],
          "Null-hypothesis model for paired_abba: 'zero_median_sign' (default, valid for all zero-median distributions including skewed noise) or 'symmetric_difference' (opt-in, requires conditionally symmetric paired differences around 0).",
        ),
        "alpha": schema_prop(
          "number", "Two-sided always-valid Type-I error budget (default 0.05).",
        ),
        "futility_beta": schema_prop(
          "number", "Futility stopping error bound (default 0.05).",
        ),
        "min_abs_gain": schema_prop(
          "number", "Minimum absolute gain target (default 0.0).",
        ),
        "min_rel_gain": schema_prop(
          "number", "Minimum relative gain target for paired_abba (default 0.0).",
        ),
        "min_blocks": schema_prop(
          "integer", "Minimum AB/BA blocks before stopping (default 4).",
        ),
        "min_items": schema_prop(
          "integer", "Minimum binary items before stopping (default 20).",
        ),
      },
      [],
    ),
    tool_descriptor(
      "evalloop_generate_report",
      "Generate diagnostic artifacts: markdown, html, svg_trajectory, svg_tracks, svg_aba, or wal_jsonl.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "format": schema_enum(
          [
            "markdown", "html", "svg_trajectory", "svg_tracks", "svg_aba", "wal_jsonl",
          ],
          "Artifact output format.",
        ),
        "theme": schema_enum(["light", "dark"], "SVG/HTML visual theme."),
      },
      ["format"],
    ),
    tool_descriptor(
      "evalloop_verify_provenance",
      "Read-only independent audit verifying WAL SHA-256 hash-chain integrity, bound SessionProvenance (dataset & evaluator SHA-256), and all WAL-recorded baseline/promoted/pending ArtifactDigests against externally supplied hashes for cross-machine recovery and independent verification.",
      {
        "session_id": schema_prop("string", "Optional session_id."),
        "expected_dataset_sha256": schema_prop(
          "string", "Optional expected dataset SHA-256 to verify against WAL SessionProvenance.",
        ),
        "expected_evaluator_sha256": schema_prop(
          "string", "Optional expected evaluator SHA-256 to verify against WAL SessionProvenance.",
        ),
        "expected_provenance": schema_prop(
          "object", "Optional full SessionProvenance JSON object to compare against WAL.",
        ),
        "supplied_artifacts": schema_prop(
          "object", "Optional map of snapshot_id or artifact_id -> content_sha256 computed on the verifying host.",
        ),
        "require_active_artifacts": schema_prop(
          "boolean", "If true, require baseline, best, reference, and active pending candidate digests to be supplied and match WAL (default false).",
        ),
      },
      [],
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
