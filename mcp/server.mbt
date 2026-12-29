///|
/// Pure, backend-agnostic Model Context Protocol (MCP) JSON-RPC 2.0 Server
/// hosting EvalLoop sessions, crash-safe WAL state, experience KB, and visual
/// diagnostic reporting.
pub struct EvalLoopMcpServer {
  sessions : Map[String, @engine.ExperimentEngine]
  mut active_session_id : String?
  kb : @kb.KnowledgeBase
  mut logical_clock : Int64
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
      let cfg = @stat.AbaConfig::default(
        direction~,
        max_drift_ratio=max_drift,
        min_rel_gain=min_rel,
      )
      try @stat.evaluate_aba(a1, b, a2, config=cfg) catch {
        err => tool_err("stat error: \{Repr(err)}")
      } noraise {
        res => {
          let j = @json.to_json(res)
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
      let ts = self.next_ts(args)
      try
        eng.calibrate_baseline(
          snapshot_id,
          case_samples,
          bottlenecks,
          timestamp_ms=ts,
        )
      catch {
        err => tool_err("calibration error: \{Repr(err)}")
      } noraise {
        weighted => {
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
      let ts = self.next_ts(args)
      try eng.propose(hyp, timestamp_ms=ts) catch {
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
      let ts = self.next_ts(args)
      try
        eng.evaluate_aba(measurements, new_bottlenecks~, timestamp_ms=ts)
      catch {
        err => tool_err("evaluation error: \{Repr(err)}")
      } noraise {
        res => {
          let harvested = self.kb.harvest_from_engine(eng, domain~, tags~)
          let payload = Json::object({
            "evaluation": @json.to_json(res),
            "harvested_kb_entries": Json::number(harvested.length().to_double()),
            "status": @json.to_json(eng.status()),
          })
          tool_ok(payload.stringify(indent=2), payload)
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
    "evalloop_generate_report" => {
      let eng = match self.resolve_engine(args) {
        Ok(e) => e
        Err(m) => return tool_err(m)
      }
      let fmt = match args.get("format") {
        Some(Json::String(s)) => s
        _ => "markdown"
      }
      let output : String = match fmt {
        "markdown" => @report.render_markdown_report(eng)
        "html" => @report.render_html_report(eng)
        "svg_trajectory" => @report.render_trajectory_svg(eng.status())
        "svg_tracks" => @report.render_tracks_svg(eng.status().tracks)
        "svg_aba" =>
          match eng.last_eval_result {
            Some(last) if !last.cases.is_empty() =>
              @report.render_aba_distribution_svg(
                last.cases[0].case_id,
                last.cases[0].aba,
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
          "version": Json::string("0.1.0"),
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
