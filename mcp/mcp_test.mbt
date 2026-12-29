///|
test "MCP JSON-RPC 2.0 server handles full experiment lifecycle and resources" {
  let srv = @mcp.EvalLoopMcpServer::new()
  // 1. Initialize handshake
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}",
    )
    is Some(init_resp) else {
    fail("expected initialize response")
  }
  assert_true(init_resp.contains("\"protocolVersion\":\"2024-11-05\""))
  assert_true(init_resp.contains("\"evalloop-mcp\""))
  // 2. Notification produces None
  assert_eq(
    srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
    ),
    None,
  )
  // 3. tools/list returns all 10 tools
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
    )
    is Some(list_resp) else {
    fail("expected tools/list response")
  }
  assert_true(list_resp.contains("evalloop_analyze_samples"))
  assert_true(list_resp.contains("evalloop_evaluate_aba"))
  assert_true(list_resp.contains("evalloop_recover_wal"))
  // 4. Standalone statistical analysis tool
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_analyze_samples\",\"arguments\":{\"a1\":[100,100.2,99.8,100.1,99.9],\"b\":[88,88.1,87.9,88.2,88.0],\"a2\":[100.1,100.0,99.9,100.2,99.8]}}}",
    )
    is Some(stat_resp) else {
    fail("expected stat tool response")
  }
  assert_true(stat_resp.contains("\"Promote\""))
  // 5. Full session init -> calibrate -> propose -> evaluate -> KB query -> report
  let cfg : @engine.ExperimentConfig = {
    session_id: "mcp-s1",
    title: "MCP E2E Session",
    description: "Test session via MCP",
    direction: LowerIsBetter,
    goal_metric: Some(80.0),
    max_evals: 8,
    max_fix_attempts: 1,
    aba: @stat.AbaConfig::default(bootstrap_resamples=100),
    gate: {
      tracks: [{ name: "algo", max_proposals: 4, max_consecutive_failures: 2, }],
      global_proposal_budget: 6,
      top_bottlenecks: ["latency_ms"],
      allowed_files: ["src/core.mbt"],
      param_schemas: [
        {
          name: "chunk",
          required: true,
          spec: NumericStep(step=8.0, origin=0.0),
        },
      ],
      strict_params: true,
      permanent_blacklist: [],
    },
    cases: [
      {
        case_id: "main",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let init_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(4.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_init_session"),
      "arguments": Json::object({ "config": @json.to_json(cfg) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(init_call).unwrap().contains("mcp-s1"))
  let cal_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(5.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_calibrate_baseline"),
      "arguments": Json::object({
        "snapshot_id": Json::string("base-0"),
        "case_samples": Json::object({
          "main": @json.to_json([100.0, 100.2, 99.8, 100.1, 99.9]),
        }),
        "bottlenecks": @json.to_json(["latency_ms"]),
      }),
    }),
  }).stringify()
  assert_true(
    srv.handle_line(cal_call).unwrap().contains("\"weighted_baseline\":100"),
  )
  let hyp : @gate.Hypothesis = {
    hypothesis_id: "h-mcp-1",
    track: "algo",
    title: "Vectorized chunk=32",
    mechanism: "Reduces loop dispatch overhead",
    target_metric: "latency_ms",
    cross_bottleneck_reason: None,
    params: { "chunk": Number(32.0) },
    target_files: ["src/core.mbt"],
    patch_content: "const CHUNK = 32",
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "latency_ms does not drop >= 5%",
      guard_invariants: ["exact_output"],
    },
  }
  let prop_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(6.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_propose_hypothesis"),
      "arguments": Json::object({ "hypothesis": @json.to_json(hyp) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(prop_call).unwrap().contains("Admitted"))
  let eval_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(7.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_aba"),
      "arguments": Json::object({
        "domain": Json::string("compiler"),
        "tags": @json.to_json(["loop", "chunking"]),
        "measurements": @json.to_json([
          (
            {
              case_id: "main",
              weight: 1.0,
              role: @stat.CaseRole::Primary,
              accuracy_passed: true,
              max_regression_ratio: 0.02,
              a1: [100.0, 100.2, 99.8, 100.1, 99.9],
              b: [76.0, 76.2, 75.8, 76.1, 75.9],
              a2: [100.1, 100.0, 99.9, 100.2, 99.8],
            } : @stat.CaseMeasurement),
        ]),
      }),
    }),
  }).stringify()
  let eval_resp = srv.handle_line(eval_call).unwrap()
  assert_true(eval_resp.contains("\"Promote\""))
  assert_true(eval_resp.contains("\"harvested_kb_entries\":1"))
  // 6. Query harvested KB + read report resource
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"resources/read\",\"params\":{\"uri\":\"evalloop://report.md\"}}",
    )
    is Some(res_resp) else {
    fail("expected resource response")
  }
  assert_true(res_resp.contains("EvalLoop Diagnostic Report"))
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_generate_report\",\"arguments\":{\"format\":\"svg_trajectory\"}}}",
    )
    is Some(svg_resp) else {
    fail("expected svg response")
  }
  assert_true(svg_resp.contains("<svg "))
  // 7. Unknown method returns -32601
  guard srv.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"err-1\",\"method\":\"unknown/op\"}",
    )
    is Some(err_resp) else {
    fail("expected error response")
  }
  assert_true(err_resp.contains("-32601"))
}

///|
test "MCP v0.2.0 exposes 13 tools including start_eval, record_eval_failure, and ingest_benchmark" {
  let srv = @mcp.EvalLoopMcpServer::new()
  let list_raw = srv
    .handle_line("{\"jsonrpc\":\"2.0\",\"id\":100,\"method\":\"tools/list\"}")
    .unwrap()
  assert_true(list_raw.contains("evalloop_start_eval"))
  assert_true(list_raw.contains("evalloop_record_eval_failure"))
  assert_true(list_raw.contains("evalloop_ingest_benchmark"))
  // Test evalloop_ingest_benchmark with hyperfine JSON
  let hf_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(101.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_ingest_benchmark"),
      "arguments": Json::object({
        "format": Json::string("hyperfine_json"),
        "content": Json::string(
          "{\"results\":[{\"command\":\"./app\",\"times\":[0.050,0.048,0.049,0.051]}]}",
        ),
        "warmup_drop": Json::number(1.0),
      }),
    }),
  }).stringify()
  let hf_resp = srv.handle_line(hf_call).unwrap()
  assert_true(hf_resp.contains("\"isError\":false"))
  assert_true(hf_resp.contains("\"median\":49"))
  // Test evalloop_ingest_benchmark with llm_eval_jsonl
  let llm_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(102.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_ingest_benchmark"),
      "arguments": Json::object({
        "format": Json::string("llm_eval_jsonl"),
        "content": Json::string(
          "{\"pass\":true,\"score\":1.0}\n{\"pass\":false,\"score\":0.0,\"error_type\":\"json_parse\"}\n{\"pass\":false,\"score\":0.0,\"error_type\":\"json_parse\"}",
        ),
      }),
    }),
  }).stringify()
  let llm_resp = srv.handle_line(llm_call).unwrap()
  assert_true(llm_resp.contains("json_parse"))
}

///|
test "MCP v0.3.0 exposes 15 tools, paired binary, interleaved ABBA, and R/W request classification" {
  let srv = @mcp.EvalLoopMcpServer::new()
  let list_raw = srv
    .handle_line("{\"jsonrpc\":\"2.0\",\"id\":200,\"method\":\"tools/list\"}")
    .unwrap()
  assert_true(list_raw.contains("evalloop_evaluate_interleaved"))
  assert_true(list_raw.contains("evalloop_evaluate_paired_binary"))
  // R/W access classification (P0-2)
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}",
    ),
    content="StatelessRead",
  )
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_get_status\",\"arguments\":{}}}",
    ),
    content="SessionRead",
  )
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_propose_hypothesis\",\"arguments\":{}}}",
    ),
    content="SessionMutate",
  )
  // Interleaved ABBA MCP tool
  let abba_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(201.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_interleaved"),
      "arguments": Json::object({
        "blocks": @json.to_json([
          (
            {
              block_id: 1,
              order: "AB",
              baseline_value: 100.0,
              candidate_value: 90.0,
            } : @stat.InterleavedBlock),
          {
            block_id: 2,
            order: "BA",
            baseline_value: 105.1,
            candidate_value: 95.0,
          },
          {
            block_id: 3,
            order: "BA",
            baseline_value: 110.2,
            candidate_value: 100.0,
          },
          {
            block_id: 4,
            order: "AB",
            baseline_value: 115.3,
            candidate_value: 105.0,
          },
          {
            block_id: 5,
            order: "AB",
            baseline_value: 120.4,
            candidate_value: 110.0,
          },
          {
            block_id: 6,
            order: "BA",
            baseline_value: 125.5,
            candidate_value: 115.0,
          },
        ]),
      }),
    }),
  }).stringify()
  let abba_resp = srv.handle_line(abba_call).unwrap()
  assert_true(abba_resp.contains("\"Promote\""))
  // Paired binary MCP tool with LLM JSONL alignment
  let pb_call = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(202.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_paired_binary"),
      "arguments": Json::object({
        "counts": Json::object({
          "both_pass": Json::number(60.0),
          "base_only_pass": Json::number(1.0),
          "cand_only_pass": Json::number(11.0),
          "both_fail": Json::number(28.0),
        }),
      }),
    }),
  }).stringify()
  let pb_resp = srv.handle_line(pb_call).unwrap()
  assert_true(pb_resp.contains("\"Promote\""))
}
