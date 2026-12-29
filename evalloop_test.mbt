///|
test "root facade integrates stat, gate, ledger, engine, kb, report, and mcp" {
  inspect(@evalloop.VERSION, content="0.3.0")
  let aba = @evalloop.evaluate_aba(
    [100.0, 100.2, 99.8, 100.1, 99.9],
    [85.0, 85.2, 84.8, 85.1, 84.9],
    [100.1, 100.0, 99.9, 100.2, 99.8],
  )
  debug_inspect(aba.verdict, content="Promote")
  let srv = @evalloop.EvalLoopMcpServer::new()
  guard srv.handle_line("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
    is Some(pong) else {
    fail("expected pong")
  }
  assert_true(pong.contains("\"result\":{}"))
}
