///|
/// Side-effect classification of an incoming JSON-RPC MCP message so hosts
/// backing `--run-dir` enforce strict read/write separation and never clobber
/// concurrent WAL updates on read-only operations.
#derive(Debug, Eq)
pub(all) enum McpAccessKind {
  StatelessRead
  SessionRead
  LeaseRenew
  SessionMutate
}

///|
/// Classify a raw JSON-RPC 2.0 MCP line into `StatelessRead`, `SessionRead`,
/// `LeaseRenew`, or `SessionMutate`.
pub fn classify_mcp_request(line : String) -> McpAccessKind {
  let trimmed = line.trim().to_owned()
  if trimmed.is_empty() {
    return StatelessRead
  }
  let req = match parse_rpc_request(trimmed) {
    Ok(r) => r
    Err(_) => return StatelessRead
  }
  if req.id is None {
    return StatelessRead
  }
  match req.method_name {
    "initialize" | "ping" | "tools/list" | "resources/list" => StatelessRead
    "resources/read" => SessionRead
    "tools/call" =>
      match req.params {
        Some(Json::Object(p)) =>
          match p.get("name") {
            Some(Json::String(name)) =>
              match name {
                "evalloop_init_session"
                | "evalloop_calibrate_baseline"
                | "evalloop_propose_hypothesis"
                | "evalloop_start_eval"
                | "evalloop_record_eval_failure"
                | "evalloop_evaluate_aba"
                | "evalloop_evaluate_abba"
                | "evalloop_evaluate_holdout"
                | "evalloop_evaluate_multi_objective_holdout"
                | "evalloop_evaluate_paired_binary_session"
                | "evalloop_evaluate_multi_objective"
                | "evalloop_cancel_candidate"
                | "evalloop_recover_wal" => SessionMutate
                "evalloop_heartbeat" => LeaseRenew
                "evalloop_get_status"
                | "evalloop_plan_evaluation"
                | "evalloop_query_kb"
                | "evalloop_generate_report"
                | "evalloop_verify_provenance" => SessionRead
                "evalloop_evaluate_sequential" => StatelessRead
                _ => StatelessRead
              }
            _ => StatelessRead
          }
        _ => StatelessRead
      }
    _ => StatelessRead
  }
}

///|
/// Pure, backend-agnostic Model Context Protocol (MCP) JSON-RPC 2.0 Server
/// hosting EvalLoop sessions, crash-safe WAL state, experience KB, and visual
/// diagnostic reporting.
pub struct EvalLoopMcpServer {
  sessions : Map[String, @engine.ExperimentEngine]
  mut active_session_id : String?
  mut kb : @kb.KnowledgeBase
  mut logical_clock : Int64
}

///|
/// Parse one paired-binary metric JSON object accepting either `counts` or
/// aligned `baseline_items` + `candidate_items` (rejecting duplicate item IDs).
fn parse_pb_metric_json(
  j : Json,
) -> Result[@stat.PairedBinaryMetricMeasurement, String] {
  guard j is Object(obj) else {
    return Err("each paired_binary_measurements entry must be a JSON object")
  }
  let metric_id = match obj.get("metric_id") {
    Some(Json::String(s)) if !@gate.is_blank(s) => s
    _ =>
      return Err(
        "each paired_binary_measurements entry requires non-empty string 'metric_id'",
      )
  }
  let min_cov : Double? = match obj.get("min_coverage") {
    Some(Json::Number(d, ..)) => Some(d)
    _ => None
  }
  match obj.get("counts") {
    Some(cj) => {
      let c : @stat.PairedBinaryCounts = try @json.from_json(cj) catch {
        err => return Err("invalid 'counts' on metric '\{metric_id}': \{err}")
      } noraise {
        x => x
      }
      let union_opt : Int32? = match obj.get("union_items") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let miss_c : Int32? = match obj.get("missing_in_candidate") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let miss_b : Int32? = match obj.get("missing_in_baseline") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      Ok({
        metric_id,
        counts: c,
        union_items: union_opt,
        missing_in_candidate: miss_c,
        missing_in_baseline: miss_b,
        min_coverage: min_cov,
      })
    }
    None => {
      let base_arr : Array[Json] = match obj.get("baseline_items") {
        Some(Json::Array(a)) => a
        _ =>
          return Err(
            "paired_binary_measurements entry '\{metric_id}' requires 'counts' or ('baseline_items' and 'candidate_items')",
          )
      }
      let cand_arr : Array[Json] = match obj.get("candidate_items") {
        Some(Json::Array(a)) => a
        _ =>
          return Err(
            "paired_binary_measurements entry '\{metric_id}' missing 'candidate_items'",
          )
      }
      let base_map : Map[String, Bool] = Map([])
      let cand_map : Map[String, Bool] = Map([])
      for item in base_arr {
        guard item is Object(o) &&
          o.get("id") is Some(Json::String(id)) &&
          o.get("passed") is Some(Json::True | Json::False as p) else {
          return Err(
            "each baseline_items element on '\{metric_id}' must have string 'id' and boolean 'passed'",
          )
        }
        if base_map.contains(id) {
          return Err(
            "duplicate baseline item id '\{id}' on metric '\{metric_id}'",
          )
        }
        base_map[id] = p is True
      }
      for item in cand_arr {
        guard item is Object(o) &&
          o.get("id") is Some(Json::String(id)) &&
          o.get("passed") is Some(Json::True | Json::False as p) else {
          return Err(
            "each candidate_items element on '\{metric_id}' must have string 'id' and boolean 'passed'",
          )
        }
        if cand_map.contains(id) {
          return Err(
            "duplicate candidate item id '\{id}' on metric '\{metric_id}'",
          )
        }
        cand_map[id] = p is True
      }
      let mut n11 = 0
      let mut n10 = 0
      let mut n01 = 0
      let mut n00 = 0
      let mut mc = 0
      let mut mb = 0
      for id, bp in base_map {
        match cand_map.get(id) {
          None => mc += 1
          Some(cp) =>
            match (bp, cp) {
              (true, true) => n11 += 1
              (true, false) => n10 += 1
              (false, true) => n01 += 1
              (false, false) => n00 += 1
            }
        }
      }
      for id, _ in cand_map {
        if !base_map.contains(id) {
          mb += 1
        }
      }
      let union_n = n11 + n10 + n01 + n00 + mc + mb
      Ok({
        metric_id,
        counts: {
          both_pass: n11,
          base_only_pass: n10,
          cand_only_pass: n01,
          both_fail: n00,
        },
        union_items: Some(union_n),
        missing_in_candidate: Some(mc),
        missing_in_baseline: Some(mb),
        min_coverage: min_cov,
      })
    }
  }
}

///|
/// Parse an array of paired-binary metric JSON entries.
fn parse_pb_metric_array(
  j : Json,
) -> Result[Array[@stat.PairedBinaryMetricMeasurement], String] {
  guard j is Array(arr) else {
    return Err("'paired_binary_measurements' must be a JSON array")
  }
  let out : Array[@stat.PairedBinaryMetricMeasurement] = Array(
    capacity=arr.length(),
  )
  for el in arr {
    match parse_pb_metric_json(el) {
      Ok(pm) => out.push(pm)
      Err(msg) => return Err(msg)
    }
  }
  Ok(out)
}

///|
/// Parse an array of `MultiObjectiveHoldoutCase` JSON objects supporting either
/// `counts` or (`baseline_items`, `candidate_items`) inside `paired_binary_measurements`.
fn parse_mo_holdout_cases_json(
  j : Json,
) -> Result[Array[@engine.MultiObjectiveHoldoutCase], String] {
  guard j is Array(arr) else {
    return Err("holdout 'cases' must be a JSON array")
  }
  let out : Array[@engine.MultiObjectiveHoldoutCase] = Array(
    capacity=arr.length(),
  )
  for cj in arr {
    guard cj is Object(obj) else {
      return Err("each holdout case must be a JSON object")
    }
    let case_id = match obj.get("case_id") {
      Some(Json::String(s)) => s
      _ => return Err("each holdout case requires string 'case_id'")
    }
    let weight = match obj.get("weight") {
      Some(Json::Number(d, ..)) => d
      _ => return Err("each holdout case requires numeric 'weight'")
    }
    let acc_opt : @stat.AccuracyStatus? = match obj.get("accuracy_status") {
      Some(Json::Null) | None => None
      Some(aj) =>
        try Some(@json.from_json(aj)) catch {
          err => return Err("invalid 'accuracy_status': \{err}")
        } noraise {
          a => a
        }
    }
    let meas : Array[@stat.MetricMeasurement] = match obj.get("measurements") {
      Some(mj) =>
        try @json.from_json(mj) catch {
          err => return Err("invalid 'measurements': \{err}")
        } noraise {
          ms => ms
        }
      None => []
    }
    let pbs : Array[@stat.PairedBinaryMetricMeasurement]? = match
      obj.get("paired_binary_measurements") {
      Some(Json::Null) | None => None
      Some(pj) =>
        match parse_pb_metric_array(pj) {
          Ok(xs) => Some(xs)
          Err(msg) => return Err(msg)
        }
    }
    out.push({
      case_id,
      weight,
      accuracy_status: acc_opt,
      measurements: meas,
      paired_binary_measurements: pbs,
    })
  }
  Ok(out)
}

///|
/// Create a new `EvalLoopMcpServer` instance.
pub fn EvalLoopMcpServer::new(kb? : @kb.KnowledgeBase) -> EvalLoopMcpServer {
  {
    sessions: Map([]),
    active_session_id: None,
    kb: match kb {
      Some(k) => k
      None => @kb.KnowledgeBase::new()
    },
    logical_clock: 1000L,
  }
}

///|
/// Return the currently active session engine, if any.
pub fn EvalLoopMcpServer::active_engine(
  self : EvalLoopMcpServer,
) -> @engine.ExperimentEngine? {
  match self.active_session_id {
    Some(sid) => self.sessions.get(sid)
    None => None
  }
}

///|
/// Replace the server's in-memory `KnowledgeBase` (used when syncing fresh
/// state from a shared `--run-dir` across concurrent processes).
pub fn EvalLoopMcpServer::replace_kb(
  self : EvalLoopMcpServer,
  kb : @kb.KnowledgeBase,
) -> Unit {
  self.kb = kb
}

///|
/// Register or replace an engine session and make it active.
pub fn EvalLoopMcpServer::register_engine(
  self : EvalLoopMcpServer,
  eng : @engine.ExperimentEngine,
) -> Unit {
  let sid = eng.config.session_id
  self.sessions[sid] = eng
  self.active_session_id = Some(sid)
}

///|
fn EvalLoopMcpServer::next_ts(
  self : EvalLoopMcpServer,
  args : Map[String, Json],
) -> Int64 {
  match args.get("timestamp_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => {
      self.logical_clock += 1000L
      self.logical_clock
    }
  }
}

///|
fn EvalLoopMcpServer::resolve_engine(
  self : EvalLoopMcpServer,
  args : Map[String, Json],
) -> Result[@engine.ExperimentEngine, String] {
  let sid_opt : String? = match args.get("session_id") {
    Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
    _ => self.active_session_id
  }
  match sid_opt {
    None =>
      Err(
        "no active session; call evalloop_init_session or evalloop_recover_wal first",
      )
    Some(sid) =>
      match self.sessions.get(sid) {
        Some(eng) => Ok(eng)
        None => Err("unknown session_id: \{sid}")
      }
  }
}

///|
fn tool_ok(text : String, structured : Json) -> Json {
  Json::object({
    "content": Json::array([
      Json::object({ "type": Json::string("text"), "text": Json::string(text) }),
    ]),
    "structuredContent": structured,
    "isError": Json::boolean(false),
  })
}

///|
fn tool_err(message : String) -> Json {
  Json::object({
    "content": Json::array([
      Json::object({
        "type": Json::string("text"),
        "text": Json::string(message),
      }),
    ]),
    "isError": Json::boolean(true),
  })
}

///|
fn extract_double_array(
  args : Map[String, Json],
  key : String,
) -> Result[Array[Double], String] {
  match args.get(key) {
    Some(j) =>
      try @json.from_json(j) catch {
        err => Err("invalid '\{key}': \{err}")
      } noraise {
        arr => Ok(arr)
      }
    None => Err("missing required parameter '\{key}'")
  }
}

///|
fn EvalLoopMcpServer::call_tool(
  self : EvalLoopMcpServer,
  name : String,
  args : Map[String, Json],
) -> Json {
  match name {
    "evalloop_analyze_samples" => {
      let a1 = match extract_double_array(args, "a1") {
        Ok(v) => v
        Err(m) => return tool_err(m)
      }
      let b = match extract_double_array(args, "b") {
        Ok(v) => v
        Err(m) => return tool_err(m)
      }
      let a2 = match extract_double_array(args, "a2") {
        Ok(v) => v
        Err(m) => return tool_err(m)
      }
      let direction : @stat.MetricDirection = match args.get("direction") {
        Some(Json::String("HigherIsBetter")) => HigherIsBetter
        _ => LowerIsBetter
      }
      let max_drift = match args.get("max_drift_ratio") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let min_rel = match args.get("min_rel_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.01
      }
      let alpha = match args.get("alpha") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let req_sig = match args.get("require_significance") {
        Some(Json::True) => true
        _ => false
      }
      let warmup_drop : Int32? = match args.get("warmup_drop") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let min_samples : Int32? = match args.get("min_samples_per_window") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let cfg : @stat.AbaConfig = {
        ..@stat.AbaConfig::default(
          direction~,
          max_drift_ratio=max_drift,
          min_rel_gain=min_rel,
          alpha~,
          require_significance=req_sig,
        ),
        warmup_drop,
        min_samples_per_window: min_samples,
      }
      try @stat.evaluate_aba(a1, b, a2, config=cfg) catch {
        err => tool_err("stat error: \{Repr(err)}")
      } noraise {
        res => {
          let j = @json.to_json(res)
          tool_ok(j.stringify(indent=2), j)
        }
      }
    }
    "evalloop_evaluate_interleaved" => {
      let blocks_json = match args.get("blocks") {
        Some(j) => j
        None => return tool_err("missing required array 'blocks'")
      }
      let blocks : Array[@stat.InterleavedBlock] = try
        @json.from_json(blocks_json)
      catch {
        err => return tool_err("invalid 'blocks': \{err}")
      } noraise {
        b => b
      }
      let direction : @stat.MetricDirection = match args.get("direction") {
        Some(Json::String("HigherIsBetter")) => HigherIsBetter
        _ => LowerIsBetter
      }
      let min_abs = match args.get("min_abs_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.0
      }
      let min_rel = match args.get("min_rel_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.01
      }
      let max_reg = match args.get("max_regression_ratio") {
        Some(Json::Number(d, ..)) => d
        _ => 0.02
      }
      let alpha = match args.get("alpha") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let min_blocks = match args.get("min_blocks") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 4
      }
      try
        @stat.evaluate_interleaved_blocks(
          blocks,
          direction~,
          min_abs_gain=min_abs,
          min_rel_gain=min_rel,
          max_regression_ratio=max_reg,
          alpha~,
          min_blocks~,
        )
      catch {
        err => tool_err("interleaved stat error: \{Repr(err)}")
      } noraise {
        res => {
          let j = @json.to_json(res)
          tool_ok(j.stringify(indent=2), j)
        }
      }
    }
    "evalloop_evaluate_paired_binary" => {
      let alpha = match args.get("alpha") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let min_abs = match args.get("min_abs_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.0
      }
      let max_reg = match args.get("max_regression") {
        Some(Json::Number(d, ..)) => d
        _ => 0.02
      }
      let min_cov = match args.get("min_coverage") {
        Some(Json::Number(d, ..)) => d
        _ => 1.0
      }
      let res : Result[@stat.PairedBinaryResult, String] = if args.get("counts")
        is Some(cj) {
        try {
          let counts : @stat.PairedBinaryCounts = @json.from_json(cj)
          Ok(
            @stat.evaluate_paired_binary_counts(
              counts,
              alpha~,
              min_abs_gain=min_abs,
              max_regression=max_reg,
              min_coverage=min_cov,
            ),
          )
        } catch {
          err => Err("paired binary counts error: \{err}")
        }
      } else if args.get("baseline_jsonl") is Some(Json::String(bj)) &&
        args.get("candidate_jsonl") is Some(Json::String(cj)) {
        Ok(
          @ingest.ingest_llm_paired_jsonl(
            bj,
            cj,
            alpha~,
            min_abs_gain=min_abs,
            max_regression=max_reg,
            min_coverage=min_cov,
          ),
        ) catch {
          err => Err("paired binary JSONL error: \{Repr(err)}")
        }
      } else if args.get("baseline_pass") is Some(bj) &&
        args.get("candidate_pass") is Some(cj) {
        try {
          let bf : Array[Bool] = @json.from_json(bj)
          let cf : Array[Bool] = @json.from_json(cj)
          Ok(
            @stat.evaluate_paired_binary(
              bf,
              cf,
              alpha~,
              min_abs_gain=min_abs,
              max_regression=max_reg,
              min_coverage=min_cov,
            ),
          )
        } catch {
          err => Err("paired binary array error: \{err}")
        }
      } else {
        Err(
          "provide 'counts', ('baseline_pass' + 'candidate_pass'), or ('baseline_jsonl' + 'candidate_jsonl')",
        )
      }
      match res {
        Err(m) => tool_err(m)
        Ok(r) => {
          let j = @json.to_json(r)
          tool_ok(j.stringify(indent=2), j)
        }
      }
    }
    "evalloop_init_session" => {
      let cfg_json = match args.get("config") {
        Some(j) => j
        None => return tool_err("missing required parameter 'config'")
      }
      let cfg : @engine.ExperimentConfig = try @json.from_json(cfg_json) catch {
        err => return tool_err("invalid ExperimentConfig: \{err}")
      } noraise {
        c => c
      }
      let ts = self.next_ts(args)
      try @engine.ExperimentEngine::new(cfg, timestamp_ms=ts) catch {
        err => tool_err("init error: \{Repr(err)}")
      } noraise {
        eng => {
          self.register_engine(eng)
          let j = @json.to_json(eng.status())
          tool_ok(
            "Initialized session \{cfg.session_id}.\n\{j.stringify(indent=2)}",
            j,
          )
        }
      }
    }
    "evalloop_calibrate_baseline" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let snapshot_id = match args.get("snapshot_id") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'snapshot_id'")
      }
      let case_samples : Map[String, Array[Double]] = match
        args.get("case_samples") {
        Some(j) =>
          try @json.from_json(j) catch {
            err => return tool_err("invalid 'case_samples': \{err}")
          } noraise {
            m => m
          }
        None => return tool_err("missing required object 'case_samples'")
      }
      let bottlenecks : Array[String] = match args.get("bottlenecks") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            bs => bs
          }
        None => []
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let art_opt : @ledger.ArtifactDigest? = match
        args.get("artifact_digest") {
        Some(Json::Null) | None => None
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'artifact_digest': \{err}")
          } noraise {
            a => a
          }
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let cal_res = Ok(
        eng.calibrate_baseline(
          snapshot_id,
          case_samples,
          bottlenecks,
          environment?=env_opt,
          artifact_digest?=art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("calibration error: \{Repr(err)}")
      }
      match cal_res {
        Err(msg) => tool_err(msg)
        Ok(weighted) => {
          let payload = Json::object({
            "weighted_baseline": Json::number(weighted),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_propose_hypothesis" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let hyp_json = match args.get("hypothesis") {
        Some(j) => j
        None => return tool_err("missing required object 'hypothesis'")
      }
      let hyp : @gate.Hypothesis = try @json.from_json(hyp_json) catch {
        err => return tool_err("invalid Hypothesis schema: \{err}")
      } noraise {
        h => h
      }
      let art_opt : @ledger.ArtifactDigest? = match
        args.get("artifact_digest") {
        Some(Json::Null) | None => None
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'artifact_digest': \{err}")
          } noraise {
            a => a
          }
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      try
        eng.propose(
          hyp,
          artifact_digest?=art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          timestamp_ms=ts,
        )
      catch {
        err => tool_err("propose error: \{Repr(err)}")
      } noraise {
        dec => {
          let payload = Json::object({
            "decision": @json.to_json(dec),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_start_eval" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let ts = self.next_ts(args)
      let res = match args.get("job_id") {
        Some(Json::String(jid)) if !@gate.is_blank(jid) =>
          try Ok(eng.start_eval(job_id=jid, timestamp_ms=ts)) catch {
            err => Err("start_eval error: \{Repr(err)}")
          } noraise {
            x => x
          }
        _ =>
          try Ok(eng.start_eval(timestamp_ms=ts)) catch {
            err => Err("start_eval error: \{Repr(err)}")
          } noraise {
            x => x
          }
      }
      match res {
        Err(msg) => tool_err(msg)
        Ok(job_id) => {
          let payload = Json::object({
            "job_id": Json::string(job_id),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_record_eval_failure" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let stage = match args.get("stage") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'stage'")
      }
      let message = match args.get("message") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'message'")
      }
      let job_id = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        Some(_) =>
          return tool_err("required 'job_id' must be a non-empty string")
        None => return tool_err("missing required non-empty string 'job_id'")
      }
      let ts = self.next_ts(args)
      let res = try
        Ok(eng.record_eval_failure(stage, message, job_id~, timestamp_ms=ts))
      catch {
        err => Err("record_eval_failure error: \{Repr(err)}")
      } noraise {
        x => x
      }
      match res {
        Err(msg) => tool_err(msg)
        Ok(phase) => {
          let payload = Json::object({
            "phase": @json.to_json(phase),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_heartbeat" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let req_job = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => return tool_err("missing required non-empty string 'job_id'")
      }
      let ttl_opt : Int64? = match args.get("lease_ttl_ms") {
        Some(Json::Number(n, ..)) => {
          let v = n.to_int64()
          if v <= 0L {
            return tool_err("lease_ttl_ms must be > 0")
          }
          Some(v)
        }
        Some(_) => return tool_err("lease_ttl_ms must be a positive integer")
        None => None
      }
      match eng.phase {
        Evaluating(job_id=active_job, hypothesis_id~, track~) =>
          if req_job != active_job {
            tool_err(
              "heartbeat rejected: active evaluating job is '\{active_job}', got '\{req_job}'",
            )
          } else {
            let obj : Map[String, Json] = {
              "renewed": Json::boolean(true),
              "job_id": Json::string(active_job),
              "hypothesis_id": Json::string(hypothesis_id),
              "track": Json::string(track),
            }
            if ttl_opt is Some(ttl) {
              obj["lease_ttl_ms"] = Json::number(ttl.to_double())
            }
            let payload = Json::object(obj)
            tool_ok(payload.stringify(indent=2), payload)
          }
        other =>
          tool_err(
            "heartbeat rejected: session is in phase '\{other.label()}', not Evaluating",
          )
      }
    }
    "evalloop_ingest_benchmark" => {
      let fmt = match args.get("format") {
        Some(Json::String(s)) => s.trim().to_lower().to_owned()
        _ => return tool_err("missing required string 'format'")
      }
      let content = match args.get("content") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'content'")
      }
      let warmup_drop = match args.get("warmup_drop") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 0
      }
      let scale = match args.get("scale") {
        Some(Json::Number(d, ..)) => d
        _ => 1.0
      }
      let unit = match args.get("unit") {
        Some(Json::String(s)) if !s.trim().is_empty() => s
        _ => "ms"
      }
      let res : Result[@ingest.IngestResult, String] = try {
        match fmt {
          "generic_csv" | "csv" => {
            let metric_col = match args.get("metric_column") {
              Some(Json::String(s)) => s
              _ => return tool_err("generic_csv requires 'metric_column'")
            }
            let filters : Array[@ingest.CsvFilter] = match args.get("filters") {
              Some(j) => @json.from_json(j) catch { _ => [] }
              None => []
            }
            let bn_cols : Array[String] = match args.get("bottleneck_columns") {
              Some(j) => @json.from_json(j) catch { _ => [] }
              None => []
            }
            Ok(
              @ingest.ingest_generic_csv(
                content,
                options=@ingest.CsvIngestOptions::default(
                  metric_column=metric_col,
                  filters~,
                  warmup_drop~,
                  unit~,
                  scale~,
                  bottleneck_columns=bn_cols,
                ),
              ),
            )
          }
          "hyperfine_json" | "hyperfine" => {
            let cmd_idx = match args.get("command_index") {
              Some(Json::Number(d, ..)) => d.to_int()
              _ => 0
            }
            let scale_ms = match args.get("unit") {
              Some(Json::String("s")) => false
              _ => true
            }
            match args.get("command_filter") {
              Some(Json::String(cf)) if !cf.trim().is_empty() =>
                Ok(
                  @ingest.ingest_hyperfine_json(
                    content,
                    command_index=cmd_idx,
                    command_filter=cf,
                    scale_to_ms=scale_ms,
                    warmup_drop~,
                  ),
                )
              _ =>
                Ok(
                  @ingest.ingest_hyperfine_json(
                    content,
                    command_index=cmd_idx,
                    scale_to_ms=scale_ms,
                    warmup_drop~,
                  ),
                )
            }
          }
          "llm_eval_jsonl" | "llm_jsonl" => {
            let llm_m : @ingest.LlmMetricField = match args.get("llm_metric") {
              Some(Json::String("PassFlag")) | Some(Json::String("pass")) =>
                PassFlag
              Some(Json::String("LatencyMs"))
              | Some(Json::String("latency_ms")) => LatencyMs
              _ => Score
            }
            let min_pass = match args.get("min_pass_rate") {
              Some(Json::Number(d, ..)) => d
              _ => 0.0
            }
            Ok(
              @ingest.ingest_llm_eval_jsonl(
                content,
                metric=llm_m,
                warmup_drop~,
                min_pass_rate=min_pass,
              ),
            )
          }
          "generic_json" | "json" => {
            let path = match args.get("path") {
              Some(Json::String(s)) => s
              _ => ""
            }
            let mname = match args.get("metric_column") {
              Some(Json::String(s)) if !s.trim().is_empty() => s
              _ => if path.is_empty() { "metric" } else { path }
            }
            Ok(
              @ingest.ingest_generic_json(
                content,
                path~,
                metric_name=mname,
                unit~,
                scale~,
                warmup_drop~,
              ),
            )
          }
          "generic_jsonl" | "jsonl" => {
            let path = match args.get("path") {
              Some(Json::String(s)) => s
              _ => return tool_err("generic_jsonl requires 'path'")
            }
            Ok(
              @ingest.ingest_generic_jsonl(
                content,
                field_path=path,
                unit~,
                scale~,
                warmup_drop~,
              ),
            )
          }
          "ascend_msprof" | "nvidia_ncu" => {
            let target = match args.get("target_name") {
              Some(Json::String(s)) => s
              _ => ""
            }
            Ok(
              @ingest.ingest_csv_preset(
                content,
                fmt,
                target_name=target,
                warmup_drop~,
              ),
            )
          }
          other => Err("unsupported ingest format '\{other}'")
        }
      } catch {
        err => Err("ingest error: \{Repr(err)}")
      }
      match res {
        Err(msg) => tool_err(msg)
        Ok(ing) => {
          let j = @json.to_json(ing)
          tool_ok(j.stringify(indent=2), j)
        }
      }
    }
    "evalloop_evaluate_aba" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let meas_json = match args.get("measurements") {
        Some(j) => j
        None => return tool_err("missing required array 'measurements'")
      }
      let measurements : Array[@stat.CaseMeasurement] = try
        @json.from_json(meas_json)
      catch {
        err => return tool_err("invalid CaseMeasurement array: \{err}")
      } noraise {
        m => m
      }
      let new_bottlenecks : Array[String] = match args.get("new_bottlenecks") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            bs => bs
          }
        None => []
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let allow_unverified = match args.get("allow_unverified") {
        Some(Json::True) => true
        _ => false
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let mech_opt : Map[String, Array[String]]? = match
        args.get("observed_mechanisms") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'observed_mechanisms': \{err}")
          } noraise {
            m => m
          }
        None => None
      }
      let job_id_opt : String? = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let eval_res = Ok(
        eng.evaluate_aba(
          measurements,
          job_id?=job_id_opt,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          allow_unverified~,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=mech_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("evaluation error: \{Repr(err)}")
      }
      match eval_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "statistical_verdict": @json.to_json(res.statistical_verdict),
            "contract_outcome": @json.to_json(res.contract_outcome),
            "final_decision": @json.to_json(res.final_decision),
            "decision": @json.to_json(res),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_abba" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let blocks_json = match args.get("blocks") {
        Some(j) => j
        None => return tool_err("missing required array 'blocks'")
      }
      let blocks : Array[@stat.InterleavedBlock] = try
        @json.from_json(blocks_json)
      catch {
        err => return tool_err("invalid InterleavedBlock array: \{err}")
      } noraise {
        b => b
      }
      let accuracy_status : @stat.AccuracyStatus = match
        args.get("accuracy_status") {
        Some(Json::String("Passed")) => Passed
        Some(Json::String("Failed")) => Failed
        Some(Json::String("Unverified")) | None => Unverified
        Some(other) =>
          return tool_err(
            "invalid accuracy_status '\{other.stringify()}'; use Passed, Failed, or Unverified",
          )
      }
      let allow_unverified = match args.get("allow_unverified") {
        Some(Json::True) => true
        _ => false
      }
      let min_blocks = match args.get("min_blocks") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 4
      }
      let new_bottlenecks : Array[String] = match args.get("new_bottlenecks") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            bs => bs
          }
        None => []
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let case_id_opt : String? = match args.get("case_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let job_id_opt : String? = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let mech_opt : Map[String, Array[String]]? = match
        args.get("observed_mechanisms") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'observed_mechanisms': \{err}")
          } noraise {
            m => m
          }
        None => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let eval_res = Ok(
        eng.evaluate_abba(
          blocks,
          case_id?=case_id_opt,
          job_id?=job_id_opt,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          accuracy_status~,
          allow_unverified~,
          min_blocks~,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=mech_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("abba evaluation error: \{Repr(err)}")
      }
      match eval_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "statistical_verdict": @json.to_json(res.statistical_verdict),
            "contract_outcome": @json.to_json(res.contract_outcome),
            "final_decision": @json.to_json(res.final_decision),
            "decision": @json.to_json(res),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_holdout" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let job_id = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => return tool_err("missing required non-empty string 'job_id'")
      }
      let meas_json = match args.get("measurements") {
        Some(j) => j
        None => return tool_err("missing required array 'measurements'")
      }
      let measurements : Array[@stat.CaseMeasurement] = try
        @json.from_json(meas_json)
      catch {
        err => return tool_err("invalid holdout CaseMeasurement array: \{err}")
      } noraise {
        m => m
      }
      let allow_unverified = match args.get("allow_unverified") {
        Some(Json::True) => true
        _ => false
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let manifest_opt : String? = match args.get("manifest_sha256") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let hold_res = Ok(
        eng.evaluate_holdout(
          measurements,
          job_id~,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          allow_unverified~,
          environment?=env_opt,
          manifest_sha256?=manifest_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("holdout evaluation error: \{Repr(err)}")
      }
      match hold_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "holdout": @json.to_json(res),
            "final_decision": @json.to_json(res.final_decision),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_multi_objective_holdout" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let job_id = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => return tool_err("missing required non-empty string 'job_id'")
      }
      let cases_json = match args.get("cases") {
        Some(j) => j
        None => return tool_err("missing required array 'cases'")
      }
      let holdout_cases : Array[@engine.MultiObjectiveHoldoutCase] = match
        parse_mo_holdout_cases_json(cases_json) {
        Ok(xs) => xs
        Err(msg) =>
          return tool_err("invalid MultiObjectiveHoldoutCase array: \{msg}")
      }
      let allow_unverified = match args.get("allow_unverified") {
        Some(Json::True) => true
        _ => false
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let manifest_opt : String? = match args.get("manifest_sha256") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let hold_res = Ok(
        eng.evaluate_multi_objective_holdout(
          holdout_cases,
          job_id~,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          allow_unverified~,
          environment?=env_opt,
          manifest_sha256?=manifest_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("multi-objective holdout evaluation error: \{Repr(err)}")
      }
      match hold_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "holdout": @json.to_json(res),
            "final_decision": @json.to_json(res.final_decision),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_paired_binary_session" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let (counts, union_opt, miss_c, miss_b) : (
        @stat.PairedBinaryCounts,
        Int32?,
        Int32,
        Int32,
      ) = match args.get("counts") {
        Some(cj) => {
          let c : @stat.PairedBinaryCounts = try @json.from_json(cj) catch {
            err => return tool_err("invalid 'counts': \{err}")
          } noraise {
            x => x
          }
          (c, None, 0, 0)
        }
        None => {
          let base_arr : Array[Json] = match args.get("baseline_items") {
            Some(Json::Array(a)) => a
            _ =>
              return tool_err(
                "provide either 'counts' or ('baseline_items' and 'candidate_items')",
              )
          }
          let cand_arr : Array[Json] = match args.get("candidate_items") {
            Some(Json::Array(a)) => a
            _ =>
              return tool_err(
                "missing required 'candidate_items' array when 'counts' is omitted",
              )
          }
          let base_map : Map[String, Bool] = Map([])
          let cand_map : Map[String, Bool] = Map([])
          for j in base_arr {
            guard j is Object(o) &&
              o.get("id") is Some(Json::String(id)) &&
              o.get("passed") is Some(Json::True | Json::False as p) else {
              return tool_err(
                "each baseline_items element must have string 'id' and boolean 'passed'",
              )
            }
            if base_map.contains(id) {
              return tool_err("duplicate baseline item id '\{id}'")
            }
            base_map[id] = p is True
          }
          for j in cand_arr {
            guard j is Object(o) &&
              o.get("id") is Some(Json::String(id)) &&
              o.get("passed") is Some(Json::True | Json::False as p) else {
              return tool_err(
                "each candidate_items element must have string 'id' and boolean 'passed'",
              )
            }
            if cand_map.contains(id) {
              return tool_err("duplicate candidate item id '\{id}'")
            }
            cand_map[id] = p is True
          }
          let mut n11 = 0
          let mut n10 = 0
          let mut n01 = 0
          let mut n00 = 0
          let mut mc = 0
          let mut mb = 0
          for id, bp in base_map {
            match cand_map.get(id) {
              None => mc += 1
              Some(cp) =>
                match (bp, cp) {
                  (true, true) => n11 += 1
                  (true, false) => n10 += 1
                  (false, true) => n01 += 1
                  (false, false) => n00 += 1
                }
            }
          }
          for id, _ in cand_map {
            if !base_map.contains(id) {
              mb += 1
            }
          }
          let union_n = n11 + n10 + n01 + n00 + mc + mb
          (
            {
              both_pass: n11,
              base_only_pass: n10,
              cand_only_pass: n01,
              both_fail: n00,
            },
            Some(union_n),
            mc,
            mb,
          )
        }
      }
      let min_cov = match args.get("min_coverage") {
        Some(Json::Number(d, ..)) => d
        _ => 1.0
      }
      let case_id_opt : String? = match args.get("case_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let job_id_opt : String? = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let new_bottlenecks : Array[String] = match args.get("new_bottlenecks") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            bs => bs
          }
        None => []
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let mech_opt : Map[String, Array[String]]? = match
        args.get("observed_mechanisms") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'observed_mechanisms': \{err}")
          } noraise {
            m => m
          }
        None => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let eval_res = Ok(
        eng.evaluate_paired_binary(
          counts,
          case_id?=case_id_opt,
          job_id?=job_id_opt,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          union_items?=union_opt,
          missing_in_candidate=miss_c,
          missing_in_baseline=miss_b,
          min_coverage=min_cov,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=mech_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("paired binary evaluation error: \{Repr(err)}")
      }
      match eval_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "statistical_verdict": @json.to_json(res.statistical_verdict),
            "contract_outcome": @json.to_json(res.contract_outcome),
            "final_decision": @json.to_json(res.final_decision),
            "decision": @json.to_json(res),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_multi_objective" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let measurements : Array[@stat.MetricMeasurement] = match
        args.get("measurements") {
        Some(j) =>
          try @json.from_json(j) catch {
            err => return tool_err("invalid MetricMeasurement array: \{err}")
          } noraise {
            m => m
          }
        None => []
      }
      let pb_measurements : Array[@stat.PairedBinaryMetricMeasurement] = match
        args.get("paired_binary_measurements") {
        Some(Json::Null) | None => []
        Some(pj) =>
          match parse_pb_metric_array(pj) {
            Ok(xs) => xs
            Err(msg) => return tool_err(msg)
          }
      }
      let accuracy_status : @stat.AccuracyStatus = match
        args.get("accuracy_status") {
        Some(Json::String("Passed")) => Passed
        Some(Json::String("Failed")) => Failed
        Some(Json::String("Unverified")) | None => Unverified
        Some(other) =>
          return tool_err(
            "invalid accuracy_status '\{other.stringify()}'; use Passed, Failed, or Unverified",
          )
      }
      let allow_unverified = match args.get("allow_unverified") {
        Some(Json::True) => true
        _ => false
      }
      let obj_margin = match args.get("objective_non_inferiority_margin") {
        Some(Json::Number(d, ..)) => d
        _ => 0.01
      }
      let job_id_opt : String? = match args.get("job_id") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let new_bottlenecks : Array[String] = match args.get("new_bottlenecks") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            bs => bs
          }
        None => []
      }
      let domain = match args.get("domain") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "general"
      }
      let tags : Array[String] = match args.get("tags") {
        Some(j) =>
          try @json.from_json(j) catch {
            _ => []
          } noraise {
            t => t
          }
        None => []
      }
      let env_opt : @ledger.EnvironmentFingerprint? = match
        args.get("environment") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'environment': \{err}")
          } noraise {
            e => e
          }
        None => None
      }
      let mech_opt : Map[String, Array[String]]? = match
        args.get("observed_mechanisms") {
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'observed_mechanisms': \{err}")
          } noraise {
            m => m
          }
        None => None
      }
      let ref_opt : String? = match args.get("baseline_snapshot_id") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let base_art_opt : String? = match args.get("baseline_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let cand_art_opt : String? = match args.get("candidate_artifact_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ds_sha_opt : String? = match args.get("dataset_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ev_sha_opt : String? = match args.get("evaluator_sha256") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let ts = self.next_ts(args)
      let eval_res = Ok(
        eng.evaluate_multi_objective(
          measurements,
          paired_binary_measurements=pb_measurements,
          job_id?=job_id_opt,
          baseline_snapshot_id?=ref_opt,
          baseline_artifact_sha256?=base_art_opt,
          candidate_artifact_sha256?=cand_art_opt,
          dataset_sha256?=ds_sha_opt,
          evaluator_sha256?=ev_sha_opt,
          accuracy_status~,
          allow_unverified~,
          objective_non_inferiority_margin=obj_margin,
          new_bottlenecks~,
          environment?=env_opt,
          observed_mechanisms?=mech_opt,
          timestamp_ms=ts,
        ),
      ) catch {
        err => Err("multi-objective evaluation error: \{Repr(err)}")
      }
      match eval_res {
        Err(msg) => tool_err(msg)
        Ok(res) => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "statistical_verdict": @json.to_json(res.statistical_verdict),
            "contract_outcome": @json.to_json(res.contract_outcome),
            "final_decision": @json.to_json(res.final_decision),
            "decision": @json.to_json(res),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_evaluate_sequential" => {
      let mode = match args.get("mode") {
        Some(Json::String(s)) => s.trim().to_lower().to_owned()
        _ => "paired_abba"
      }
      let alpha = match args.get("alpha") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let fut_beta = match args.get("futility_beta") {
        Some(Json::Number(d, ..)) => d
        _ => 0.05
      }
      let min_abs = match args.get("min_abs_gain") {
        Some(Json::Number(d, ..)) => d
        _ => 0.0
      }
      if mode == "paired_binary" {
        let items_json = match args.get("items") {
          Some(j) => j
          None =>
            return tool_err(
              "missing required array 'items' for mode='paired_binary'",
            )
        }
        let items : Array[@stat.PairedBinaryItem] = try
          @json.from_json(items_json)
        catch {
          err => return tool_err("invalid PairedBinaryItem array: \{err}")
        } noraise {
          xs => xs
        }
        let min_items = match args.get("min_items") {
          Some(Json::Number(d, ..)) => d.to_int()
          _ => 20
        }
        try
          @stat.evaluate_sequential_paired_binary(
            items,
            alpha~,
            futility_beta=fut_beta,
            min_abs_gain=min_abs,
            min_items~,
          )
        catch {
          err => tool_err("sequential binary error: \{Repr(err)}")
        } noraise {
          res => {
            let j = @json.to_json(res)
            tool_ok(j.stringify(indent=2), j)
          }
        }
      } else {
        let blocks_json = match args.get("blocks") {
          Some(j) => j
          None =>
            return tool_err(
              "missing required array 'blocks' for mode='paired_abba'",
            )
        }
        let blocks : Array[@stat.InterleavedBlock] = try
          @json.from_json(blocks_json)
        catch {
          err => return tool_err("invalid InterleavedBlock array: \{err}")
        } noraise {
          xs => xs
        }
        let direction : @stat.MetricDirection = match args.get("direction") {
          Some(Json::String("HigherIsBetter")) => HigherIsBetter
          _ => LowerIsBetter
        }
        let null_model : @stat.SequentialNullModel = match
          args.get("null_model") {
          None | Some(Json::Null) => ZeroMedianSign
          Some(Json::String(s)) =>
            match s.trim().to_lower() {
              "zero_median_sign" => ZeroMedianSign
              "symmetric_difference" => SymmetricDifference
              other =>
                return tool_err(
                  "invalid null_model '\{other}'; expected 'zero_median_sign' or 'symmetric_difference'",
                )
            }
          Some(_) =>
            return tool_err(
              "null_model must be a string ('zero_median_sign' or 'symmetric_difference')",
            )
        }
        let min_rel = match args.get("min_rel_gain") {
          Some(Json::Number(d, ..)) => d
          _ => 0.0
        }
        let min_blocks = match args.get("min_blocks") {
          Some(Json::Number(d, ..)) => d.to_int()
          _ => 4
        }
        try
          @stat.evaluate_sequential_paired(
            blocks,
            direction~,
            null_model~,
            alpha~,
            futility_beta=fut_beta,
            min_abs_gain=min_abs,
            min_rel_gain=min_rel,
            min_blocks~,
          )
        catch {
          err => tool_err("sequential paired error: \{Repr(err)}")
        } noraise {
          res => {
            let j = @json.to_json(res)
            tool_ok(j.stringify(indent=2), j)
          }
        }
      }
    }
    "evalloop_cancel_candidate" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let reason = match args.get("reason") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'reason'")
      }
      let ts = self.next_ts(args)
      try eng.cancel_candidate(reason, timestamp_ms=ts) catch {
        err => tool_err("cancel error: \{Repr(err)}")
      } noraise {
        _ => {
          let j = @json.to_json(eng.status())
          tool_ok(j.stringify(indent=2), j)
        }
      }
    }
    "evalloop_recover_wal" => {
      let cfg_json = match args.get("config") {
        Some(j) => j
        None => return tool_err("missing required object 'config'")
      }
      let wal_jsonl = match args.get("wal_jsonl") {
        Some(Json::String(s)) => s
        _ => return tool_err("missing required string 'wal_jsonl'")
      }
      let cfg : @engine.ExperimentConfig = try @json.from_json(cfg_json) catch {
        err => return tool_err("invalid ExperimentConfig: \{err}")
      } noraise {
        c => c
      }
      let ts = self.next_ts(args)
      try
        @engine.ExperimentEngine::recover_from_wal(
          cfg,
          wal_jsonl,
          timestamp_ms=ts,
        )
      catch {
        err => tool_err("recovery error: \{Repr(err)}")
      } noraise {
        (eng, outcome) => {
          self.register_engine(eng)
          let payload = Json::object({
            "recovery_outcome": @json.to_json(outcome),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
        }
      }
    }
    "evalloop_get_status" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let payload = Json::object({
        "status": @json.to_json(eng.status()),
        "diagnostics": @json.to_json(@engine.diagnose_session(eng)),
      })
      tool_ok(payload.stringify(indent=2), payload)
    }
    "evalloop_plan_evaluation" => {
      let protocol = match args.get("protocol") {
        Some(Json::String(s)) if !@gate.is_blank(s) => s
        _ => "abba"
      }
      let planned_opt : Int32? = match args.get("planned_units") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let min_req_opt : Int32? = match args.get("min_required_units") {
        Some(Json::Number(d, ..)) => Some(d.to_int())
        _ => None
      }
      let warmup_runs = match args.get("warmup_runs") {
        Some(Json::Number(d, ..)) => d.to_int()
        _ => 1
      }
      let accuracy_configured = match args.get("accuracy_configured") {
        Some(Json::True) => true
        _ => false
      }
      match self.resolve_engine(args) {
        Ok(eng) => {
          let res = match (planned_opt, min_req_opt) {
            (Some(u), Some(m)) =>
              Ok(
                eng.plan_evaluation(
                  protocol~,
                  planned_units=u,
                  min_required_units=m,
                  warmup_runs~,
                  accuracy_configured~,
                ),
              ) catch {
                err => Err("plan error: \{Repr(err)}")
              }
            (Some(u), None) =>
              Ok(
                eng.plan_evaluation(
                  protocol~,
                  planned_units=u,
                  warmup_runs~,
                  accuracy_configured~,
                ),
              ) catch {
                err => Err("plan error: \{Repr(err)}")
              }
            (None, Some(m)) =>
              Ok(
                eng.plan_evaluation(
                  protocol~,
                  min_required_units=m,
                  warmup_runs~,
                  accuracy_configured~,
                ),
              ) catch {
                err => Err("plan error: \{Repr(err)}")
              }
            (None, None) =>
              Ok(
                eng.plan_evaluation(
                  protocol~,
                  warmup_runs~,
                  accuracy_configured~,
                ),
              ) catch {
                err => Err("plan error: \{Repr(err)}")
              }
          }
          match res {
            Err(m) => tool_err(m)
            Ok(plan) => {
              let j = @json.to_json(plan)
              tool_ok(j.stringify(indent=2), j)
            }
          }
        }
        Err(err_msg) =>
          if args.get("session_id") is Some(Json::String(sid)) &&
            !@gate.is_blank(sid) {
            tool_err(err_msg)
          } else {
            let alpha = match args.get("alpha") {
              Some(Json::Number(d, ..)) => d
              _ => 0.05
            }
            let req_sig = match args.get("require_significance") {
              Some(Json::False) => false
              _ => true
            }
            let warmup_drop = match args.get("warmup_drop") {
              Some(Json::Number(d, ..)) => d.to_int()
              _ => 0
            }
            let primary_cases = match args.get("primary_cases") {
              Some(Json::Number(d, ..)) => d.to_int()
              _ => 1
            }
            let def_min = if protocol.trim().to_lower() == "aba" {
              3
            } else {
              4
            }
            try
              @stat.plan_statistical_evaluation(
                protocol~,
                alpha~,
                require_significance=req_sig,
                planned_units=planned_opt.unwrap_or(6),
                min_required_units=min_req_opt.unwrap_or(def_min),
                warmup_runs~,
                warmup_drop~,
                primary_cases~,
              )
            catch {
              err => tool_err("plan error: \{Repr(err)}")
            } noraise {
              plan => {
                let j = @json.to_json(plan)
                tool_ok(j.stringify(indent=2), j)
              }
            }
          }
      }
    }
    "evalloop_query_kb" => {
      let q_json = match args.get("query") {
        Some(j) => j
        None => return tool_err("missing required object 'query'")
      }
      let q : @kb.KbQuery = try @json.from_json(q_json) catch {
        err => return tool_err("invalid KbQuery: \{err}")
      } noraise {
        x => x
      }
      let matches = self.kb.query(q)
      let want_md = match args.get("export_markdown") {
        Some(Json::True) => true
        _ => false
      }
      let obj : Map[String, Json] = {
        "matches": @json.to_json(matches),
        "total_kb_entries": Json::number(self.kb.length().to_double()),
      }
      if want_md {
        obj["markdown"] = Json::string(self.kb.export_markdown())
      }
      let payload = Json::object(obj)
      tool_ok(payload.stringify(indent=2), payload)
    }
    "evalloop_verify_provenance" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let ds_opt : String? = match args.get("expected_dataset_sha256") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let ev_opt : String? = match args.get("expected_evaluator_sha256") {
        Some(Json::String(s)) if !@gate.is_blank(s) => Some(s)
        _ => None
      }
      let prov_opt : @ledger.SessionProvenance? = match
        args.get("expected_provenance") {
        Some(Json::Null) | None => None
        Some(j) =>
          try Some(@json.from_json(j)) catch {
            err => return tool_err("invalid 'expected_provenance': \{err}")
          } noraise {
            p => p
          }
      }
      let supplied : Map[String, String] = match
        args.get("supplied_artifacts") {
        Some(Json::Null) | None => Map([])
        Some(j) =>
          try @json.from_json(j) catch {
            err => return tool_err("invalid 'supplied_artifacts': \{err}")
          } noraise {
            m => m
          }
      }
      let require_active = match args.get("require_active_artifacts") {
        Some(Json::True) => true
        _ => false
      }
      let res = eng.verify_provenance(
        expected_dataset_sha256?=ds_opt,
        expected_evaluator_sha256?=ev_opt,
        expected_provenance?=prov_opt,
        supplied_artifacts=supplied,
        require_active_artifacts=require_active,
      )
      let payload = @json.to_json(res)
      tool_ok(payload.stringify(indent=2), payload)
    }
    "evalloop_generate_report" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let fmt = match args.get("format") {
        Some(Json::String(s)) => s
        _ => "markdown"
      }
      let theme = match args.get("theme") {
        Some(Json::String("dark")) => "dark"
        _ => "light"
      }
      let kb_matches = if self.kb.entries.is_empty() {
        []
      } else {
        let st = eng.status()
        let first_bn = if st.current_bottlenecks.is_empty() {
          None
        } else {
          Some(st.current_bottlenecks[0])
        }
        let prof : Map[String, Double] = Map([])
        if eng.baseline_metric is Some(b) {
          prof["baseline_metric"] = b
        }
        let mut domain = self.kb.entries[self.kb.entries.length() - 1].context.domain
        let mut idx = self.kb.entries.length() - 1
        while idx >= 0 {
          if self.kb.entries[idx].session_id == eng.config.session_id {
            domain = self.kb.entries[idx].context.domain
            break
          }
          idx -= 1
        }
        self.kb.query({
          domain,
          track: None,
          bottleneck: first_bn,
          tags: [],
          numeric_profile: prof,
          outcome_filter: None,
          top_k: 5,
        })
      }
      let output : String = match fmt {
        "markdown" => @report.render_markdown_report(eng, kb_matches~)
        "html" => @report.render_html_report(eng, kb_matches~, theme~)
        "svg_trajectory" => @report.render_trajectory_svg(eng.status(), theme~)
        "svg_tracks" => @report.render_tracks_svg(eng.status().tracks, theme~)
        "svg_aba" =>
          match eng.last_eval_result {
            Some(last) if !last.cases.is_empty() =>
              @report.render_aba_distribution_svg(
                last.cases[0].case_id,
                last.cases[0].aba,
                theme~,
              )
            _ => return tool_err("no completed A-B-A evaluation available yet")
          }
        "wal_jsonl" => eng.export_wal_jsonl()
        other =>
          return tool_err(
            "unsupported format '\{other}'; use markdown, html, svg_trajectory, svg_tracks, svg_aba, or wal_jsonl",
          )
      }
      let payload = Json::object({
        "format": Json::string(fmt),
        "content": Json::string(output),
      })
      tool_ok(output, payload)
    }
    _ => tool_err("unknown tool: \{name}")
  }
}

///|
fn EvalLoopMcpServer::read_resource(
  self : EvalLoopMcpServer,
  uri : String,
) -> Result[Json, String] {
  match uri {
    "evalloop://kb.md" =>
      Ok(
        Json::object({
          "contents": Json::array([
            Json::object({
              "uri": Json::string(uri),
              "mimeType": Json::string("text/markdown"),
              "text": Json::string(self.kb.export_markdown()),
            }),
          ]),
        }),
      )
    "evalloop://status" | "evalloop://wal" | "evalloop://report.md" =>
      match self.active_engine() {
        None => Err("no active session")
        Some(eng) => {
          let (mime, text) = match uri {
            "evalloop://status" =>
              (
                "application/json",
                @json.to_json(eng.status()).stringify(indent=2),
              )
            "evalloop://wal" => ("application/x-ndjson", eng.export_wal_jsonl())
            _ => ("text/markdown", @report.render_markdown_report(eng))
          }
          Ok(
            Json::object({
              "contents": Json::array([
                Json::object({
                  "uri": Json::string(uri),
                  "mimeType": Json::string(mime),
                  "text": Json::string(text),
                }),
              ]),
            }),
          )
        }
      }
    _ => Err("unknown resource URI: \{uri}")
  }
}

///|
/// Handle a single newline-delimited JSON-RPC 2.0 MCP message.
/// Returns `Some(response_line)` for requests, or `None` for notifications.
pub fn EvalLoopMcpServer::handle_line(
  self : EvalLoopMcpServer,
  line : String,
) -> String? {
  let trimmed = line.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let req = match parse_rpc_request(trimmed) {
    Ok(r) => r
    Err(err_json) => return Some(err_json)
  }
  // JSON-RPC notifications (no `id`) receive no response.
  guard req.id is Some(id) else { return None }
  match req.method_name {
    "initialize" => {
      let result = Json::object({
        "protocolVersion": Json::string("2024-11-05"),
        "capabilities": Json::object({
          "tools": Json::object({ "listChanged": Json::boolean(false) }),
          "resources": Json::object({ "listChanged": Json::boolean(false) }),
        }),
        "serverInfo": Json::object({
          "name": Json::string("evalloop-mcp"),
          "version": Json::string("0.9.1"),
        }),
      })
      Some(encode_result(id, result))
    }
    "ping" => Some(encode_result(id, Json::empty_object()))
    "tools/list" => Some(encode_result(id, mcp_tools_catalog()))
    "resources/list" => Some(encode_result(id, mcp_resources_catalog()))
    "resources/read" =>
      match req.params {
        Some(Json::Object(p)) =>
          match p.get("uri") {
            Some(Json::String(uri)) =>
              match self.read_resource(uri) {
                Ok(res) => Some(encode_result(id, res))
                Err(msg) => Some(encode_error(id, ERR_INVALID_PARAMS, msg))
              }
            _ =>
              Some(
                encode_error(
                  id,
                  ERR_INVALID_PARAMS,
                  "resources/read requires string param 'uri'",
                ),
              )
          }
        _ =>
          Some(
            encode_error(
              id,
              ERR_INVALID_PARAMS,
              "resources/read requires object params",
            ),
          )
      }
    "tools/call" =>
      match req.params {
        Some(Json::Object(p)) =>
          match p.get("name") {
            Some(Json::String(tool_name)) => {
              let args : Map[String, Json] = match p.get("arguments") {
                Some(Json::Object(m)) => m
                _ => Map([])
              }
              let res = self.call_tool(tool_name, args)
              Some(encode_result(id, res))
            }
            _ =>
              Some(
                encode_error(
                  id,
                  ERR_INVALID_PARAMS,
                  "tools/call requires string param 'name'",
                ),
              )
          }
        _ =>
          Some(
            encode_error(
              id,
              ERR_INVALID_PARAMS,
              "tools/call requires object params",
            ),
          )
      }
    other =>
      Some(encode_error(id, ERR_METHOD_NOT_FOUND, "Method not found: \{other}"))
  }
}
