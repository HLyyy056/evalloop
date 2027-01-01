///|
test "root facade integrates stat, gate, ledger, engine, kb, report, and mcp" {
  inspect(@evalloop.VERSION, content="0.6.0")
  let aba = @evalloop.evaluate_aba(
    [100.0, 100.2, 99.8, 100.1, 99.9],
    [85.0, 85.2, 84.8, 85.1, 84.9],
    [100.1, 100.0, 99.9, 100.2, 99.8],
  )
  debug_inspect(aba.verdict, content="Promote")
  let seq_blocks : Array[@evalloop.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 88.0, },
    { block_id: 2, order: "BA", baseline_value: 100.5, candidate_value: 88.5, },
    { block_id: 3, order: "AB", baseline_value: 99.8, candidate_value: 87.9, },
    { block_id: 4, order: "BA", baseline_value: 100.2, candidate_value: 88.1, },
    { block_id: 5, order: "AB", baseline_value: 100.4, candidate_value: 88.3, },
    { block_id: 6, order: "BA", baseline_value: 99.9, candidate_value: 87.8, },
    { block_id: 7, order: "AB", baseline_value: 100.1, candidate_value: 88.0, },
    { block_id: 8, order: "BA", baseline_value: 100.3, candidate_value: 88.2, },
    { block_id: 9, order: "AB", baseline_value: 100.0, candidate_value: 88.1, },
    { block_id: 10, order: "BA", baseline_value: 100.2, candidate_value: 88.0, },
  ]
  let seq_res = @evalloop.evaluate_sequential_paired(seq_blocks)
  debug_inspect(seq_res.verdict, content="EarlyStopPromote")
  let srv = @evalloop.EvalLoopMcpServer::new()
  guard srv.handle_line("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
    is Some(pong) else {
    fail("expected pong")
  }
  assert_true(pong.contains("\"result\":{}"))
}
