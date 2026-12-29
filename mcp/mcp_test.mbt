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
    require_confirmation_run: None,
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
              accuracy_status: None,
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

///|
test "MCP v0.4.1 exposes 18 tools, unified three-layer falsification, native evaluate_abba, plan_evaluation, LeaseRenew heartbeat, and P0-4 coverage gate" {
  let srv = @mcp.EvalLoopMcpServer::new()
  let list_raw = srv
    .handle_line("{\"jsonrpc\":\"2.0\",\"id\":300,\"method\":\"tools/list\"}")
    .unwrap()
  assert_true(list_raw.contains("evalloop_evaluate_abba"))
  assert_true(list_raw.contains("evalloop_heartbeat"))
  assert_true(list_raw.contains("evalloop_plan_evaluation"))
  let parsed_list = @json.parse(list_raw)
  guard parsed_list
    is Json::Object(
      { "result": Json::Object({ "tools": Json::Array(tools), .. }), .. },
    ) else {
    fail("expected tools/list array")
  }
  inspect(tools.length(), content="18")
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":41,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_plan_evaluation\",\"arguments\":{}}}",
    ),
    content="SessionRead",
  )
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_evaluate_abba\",\"arguments\":{}}}",
    ),
    content="SessionMutate",
  )
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_heartbeat\",\"arguments\":{\"job_id\":\"j1\"}}}",
    ),
    content="LeaseRenew",
  )
  debug_inspect(
    @mcp.classify_mcp_request(
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}",
    ),
    content="StatelessRead",
  )
  // P0-1: Promised 5% gain, measured ~3.4% -> statistical_verdict=Promote, contract_outcome=Falsified, final_decision=Revert
  let cfg : @engine.ExperimentConfig = {
    session_id: "mcp-v04",
    title: "MCP v0.4 Consistency",
    description: "Verify unified decision and native ABBA",
    direction: LowerIsBetter,
    goal_metric: None,
    max_evals: 8,
    max_fix_attempts: 0,
    aba: @stat.AbaConfig::default(min_rel_gain=0.02, bootstrap_resamples=100),
    gate: {
      tracks: [{ name: "algo", max_proposals: 5, max_consecutive_failures: 3, }],
      global_proposal_budget: 5,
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
    require_confirmation_run: None,
  }
  let init_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(301.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_init_session"),
      "arguments": Json::object({ "config": @json.to_json(cfg) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(init_req).unwrap().contains("\"isError\":false"))
  let cal_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(302.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_calibrate_baseline"),
      "arguments": Json::object({
        "snapshot_id": Json::string("base-0"),
        "case_samples": Json::object({
          "main": @json.to_json([100.0, 100.1, 99.9, 100.2, 99.8]),
        }),
        "bottlenecks": @json.to_json(["latency_ms"]),
      }),
    }),
  }).stringify()
  assert_true(srv.handle_line(cal_req).unwrap().contains("\"isError\":false"))
  let hyp_falsified : @gate.Hypothesis = {
    hypothesis_id: "h-falsify",
    track: "algo",
    title: "Over-promised 5% tweak",
    mechanism: "Small adjustment",
    target_metric: "latency_ms",
    cross_bottleneck_reason: None,
    params: { "chunk": Number(16.0) },
    target_files: ["src/core.mbt"],
    patch_content: "chunk=16",
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "gain < 5%",
      guard_invariants: ["exact"],
    },
  }
  let prop_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(303.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_propose_hypothesis"),
      "arguments": Json::object({ "hypothesis": @json.to_json(hyp_falsified) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(prop_req).unwrap().contains("Admitted"))
  let eval_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(304.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_aba"),
      "arguments": Json::object({
        "measurements": @json.to_json([
          (
            {
              case_id: "main",
              weight: 1.0,
              role: Primary,
              accuracy_passed: true,
              accuracy_status: Some(Passed),
              max_regression_ratio: 0.02,
              a1: [100.0, 100.1, 99.9, 100.2, 99.8],
              b: [96.6, 96.7, 96.5, 96.8, 96.4],
              a2: [100.0, 100.1, 99.9, 100.2, 99.8],
            } : @stat.CaseMeasurement),
        ]),
      }),
    }),
  }).stringify()
  let eval_resp = srv.handle_line(eval_req).unwrap()
  assert_true(eval_resp.contains("\"statistical_verdict\":\"Promote\""))
  assert_true(eval_resp.contains("\"contract_outcome\":[\"Falsified\""))
  assert_true(eval_resp.contains("\"final_decision\":[\"Revert\""))
  assert_true(eval_resp.contains("\"promotions_count\":0"))
  // Native evalloop_evaluate_abba tool (default Unverified blocks, Passed promotes)
  let hyp_abba : @gate.Hypothesis = {
    hypothesis_id: "h-abba",
    track: "algo",
    title: "Native ABBA speed-up",
    mechanism: "Single pass scan",
    target_metric: "latency_ms",
    cross_bottleneck_reason: None,
    params: { "chunk": Number(32.0) },
    target_files: ["src/core.mbt"],
    patch_content: "chunk=32",
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "gain < 5%",
      guard_invariants: ["exact"],
    },
  }
  let prop2_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(305.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_propose_hypothesis"),
      "arguments": Json::object({ "hypothesis": @json.to_json(hyp_abba) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(prop2_req).unwrap().contains("Admitted"))
  let abba_req = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(306.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_abba"),
      "arguments": Json::object({
        "accuracy_status": Json::string("Passed"),
        "blocks": @json.to_json([
          (
            {
              block_id: 1,
              order: "AB",
              baseline_value: 100.0,
              candidate_value: 85.0,
            } : @stat.InterleavedBlock),
          {
            block_id: 2,
            order: "BA",
            baseline_value: 102.0,
            candidate_value: 87.0,
          },
          {
            block_id: 3,
            order: "BA",
            baseline_value: 104.0,
            candidate_value: 88.5,
          },
          {
            block_id: 4,
            order: "AB",
            baseline_value: 106.0,
            candidate_value: 90.0,
          },
          {
            block_id: 5,
            order: "AB",
            baseline_value: 108.0,
            candidate_value: 91.5,
          },
          {
            block_id: 6,
            order: "BA",
            baseline_value: 110.0,
            candidate_value: 93.0,
          },
        ]),
      }),
    }),
  }).stringify()
  let abba_resp = srv.handle_line(abba_req).unwrap()
  assert_true(abba_resp.contains("\"final_decision\":\"Promote\""))
  assert_true(abba_resp.contains("\"promotions_count\":1"))
  // P0-4: Incomplete 1/4 subset JSONL rejected as IncompleteDataset over MCP
  let pb_incomplete = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(307.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_evaluate_paired_binary"),
      "arguments": Json::object({
        "baseline_jsonl": Json::string(
          "{\"id\":\"q1\",\"pass\":false}\n{\"id\":\"q2\",\"pass\":true}\n{\"id\":\"q3\",\"pass\":true}\n{\"id\":\"q4\",\"pass\":true}\n",
        ),
        "candidate_jsonl": Json::string("{\"id\":\"q1\",\"pass\":true}\n"),
      }),
    }),
  }).stringify()
  let pb_resp = srv.handle_line(pb_incomplete).unwrap()
  assert_true(pb_resp.contains("\"IncompleteDataset\""))
  // P1-1 & P1-3: heartbeat & record_eval_failure job_id binding over MCP
  let hyp_hb : @gate.Hypothesis = {
    hypothesis_id: "h-hb-1",
    track: "algo",
    title: "Heartbeat & stale failure test",
    mechanism: "Checks job_id binding",
    target_metric: "latency_ms",
    cross_bottleneck_reason: None,
    params: { "chunk": Number(48.0) },
    target_files: ["src/core.mbt"],
    patch_content: "chunk=48",
    falsification: {
      expected_direction: LowerIsBetter,
      min_expected_rel_gain: 0.05,
      falsify_if: "gain < 5%",
      guard_invariants: ["exact"],
    },
  }
  let prop_hb = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(308.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_propose_hypothesis"),
      "arguments": Json::object({ "hypothesis": @json.to_json(hyp_hb) }),
    }),
  }).stringify()
  assert_true(srv.handle_line(prop_hb).unwrap().contains("Admitted"))
  let start_hb = Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(309.0),
    "method": Json::string("tools/call"),
    "params": Json::object({
      "name": Json::string("evalloop_start_eval"),
      "arguments": Json::object({ "job_id": Json::string("job-hb-1") }),
    }),
  }).stringify()
  assert_true(srv.handle_line(start_hb).unwrap().contains("\"job-hb-1\""))
  // Wrong job_id heartbeat rejected
  let hb_bad = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":310,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_heartbeat\",\"arguments\":{\"job_id\":\"wrong-id\"}}}",
    )
    .unwrap()
  assert_true(hb_bad.contains("\"isError\":true"))
  // Matching job_id heartbeat accepted
  let hb_ok = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":311,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_heartbeat\",\"arguments\":{\"job_id\":\"job-hb-1\",\"lease_ttl_ms\":60000}}}",
    )
    .unwrap()
  assert_true(hb_ok.contains("\"renewed\":true"))
  // Omitted job_id on record_eval_failure rejected without mutating phase (P1-1)
  let fail_missing = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3111,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_record_eval_failure\",\"arguments\":{\"stage\":\"compile\",\"message\":\"anon\"}}}",
    )
    .unwrap()
  assert_true(fail_missing.contains("\"isError\":true"))
  // Stale job_id on record_eval_failure rejected without mutating phase
  let fail_stale = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":312,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_record_eval_failure\",\"arguments\":{\"job_id\":\"stale-id\",\"stage\":\"compile\",\"message\":\"old\"}}}",
    )
    .unwrap()
  assert_true(fail_stale.contains("\"isError\":true"))
  // Matching job_id on record_eval_failure succeeds
  let fail_ok = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":313,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_record_eval_failure\",\"arguments\":{\"job_id\":\"job-hb-1\",\"stage\":\"compile\",\"message\":\"real\"}}}",
    )
    .unwrap()
  assert_true(fail_ok.contains("\"isError\":false"))
  // P1-2: evalloop_plan_evaluation reports exact Wilcoxon reachability & recommended blocks
  // Active session (alpha=0.05): 4 ABBA blocks -> p_min=0.125 >= 0.05 -> unreachable!
  let plan_resp = srv
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":314,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_plan_evaluation\",\"arguments\":{\"protocol\":\"abba\",\"planned_units\":4,\"accuracy_configured\":true}}}",
    )
    .unwrap()
  assert_true(plan_resp.contains("\"isError\":false"))
  assert_true(plan_resp.contains("\"min_possible_p\":0.125"))
  assert_true(plan_resp.contains("\"significance_reachable\":false"))
  // Standalone server at strict alpha=0.007392: 6 ABBA blocks -> p_min=0.03125 -> recommends 10 blocks!
  let standalone = @mcp.EvalLoopMcpServer::new()
  let plan_strict = standalone
    .handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":315,\"method\":\"tools/call\",\"params\":{\"name\":\"evalloop_plan_evaluation\",\"arguments\":{\"protocol\":\"abba\",\"planned_units\":6,\"alpha\":0.007392,\"warmup_runs\":1}}}",
    )
    .unwrap()
  assert_true(plan_strict.contains("\"isError\":false"))
  assert_true(plan_strict.contains("\"min_possible_p\":0.03125"))
  assert_true(plan_strict.contains("\"significance_reachable\":false"))
  assert_true(plan_strict.contains("\"recommended_units\":10"))
}
