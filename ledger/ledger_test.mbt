///|
test "WAL hash chaining, JSONL round-trip, and torn-tail crash recovery" {
  let wal = @ledger.WalLedger::new()
  let _ = wal.append(
    SessionInit(session_id="s-1", title="Latency Tuning", config_json={}),
    timestamp_ms=1000L,
  )
  let _ = wal.append(
    BaselineCalibrated(
      snapshot_id="baseline-0",
      weighted_metric=100.0,
      case_medians={ "c1": 100.0 },
      bottlenecks=["p95_latency"],
      baseline_feasible=None,
      baseline_constraint_statuses=None,
    ),
    timestamp_ms=2000L,
  )
  let _ = wal.append(
    EvalStarted(job_id="job-1", hypothesis_id="h-1", track="algo", attempt=1),
    timestamp_ms=3000L,
  )
  let jsonl = wal.to_jsonl()
  let parsed = @ledger.parse_jsonl(jsonl)
  assert_true(parsed.hash_chain_valid)
  assert_eq(parsed.truncated_tail_line, None)
  assert_eq(parsed.entries, wal.entries)
  let snap = @ledger.replay_entries(parsed.entries)
  inspect(snap.calibrated, content="true")
  debug_inspect(snap.best_metric, content="Some(100)")
  assert_true(snap.inflight_job is Some({ job_id: "job-1", .. }))
  // Simulate a torn write on the final line (SIGKILL mid-flush)
  let crashed = jsonl + "{\"seq\":4,\"timestamp_ms\":4000,\"prev_hash\":\"ab"
  let recovered = @ledger.parse_jsonl(crashed, tolerate_torn_tail=true)
  assert_true(recovered.hash_chain_valid)
  assert_eq(recovered.entries.length(), 3)
  assert_true(recovered.truncated_tail_line is Some(_))
  // Tampering with an earlier line must be caught by hash chain validation!
  let tampered = jsonl.replace(old="Latency Tuning", new="Tampered Title")
  try @ledger.parse_jsonl(tampered, tolerate_torn_tail=false) catch {
    @ledger.WalError::HashChainBroken(line=1, ..) => ()
    other => fail("expected HashChainBroken at line 1, got \{Repr(other)}")
  } noraise {
    _ => fail("expected tamper detection failure")
  }
  // Tampering with the FINAL complete JSON entry MUST raise HashChainBroken
  // even when tolerate_torn_tail=true (must NEVER silently truncate tampering!).
  let tampered_last = jsonl.replace(old="job-1", new="job-9")
  try @ledger.parse_jsonl(tampered_last, tolerate_torn_tail=true) catch {
    @ledger.WalError::HashChainBroken(line=3, ..) => ()
    other =>
      fail(
        "expected HashChainBroken at final line 3 under tolerate_torn_tail=true, got \{Repr(other)}",
      )
  } noraise {
    _ => fail("expected final-line tamper detection failure")
  }
}

///|
test "v0.5.1: EnvironmentFingerprint digest is invariant to extra map insertion order and legacy MechanismVerified decodes cleanly" {
  let m1 : Map[String, String] = Map([])
  m1["alpha"] = "1"
  m1["beta"] = "2"
  m1["gamma"] = "3"
  let m2 : Map[String, String] = Map([])
  m2["gamma"] = "3"
  m2["alpha"] = "1"
  m2["beta"] = "2"
  let e1 : @ledger.EnvironmentFingerprint = {
    hardware: "Ascend910B3",
    toolchain: "cann-9.1",
    os_kernel: Some("linux"),
    runner_sha256: Some("abc"),
    extra: m1,
  }
  let e2 : @ledger.EnvironmentFingerprint = { ..e1, extra: m2, }
  assert_eq(e1.digest(), e2.digest())
  // Legacy v0.5.0 MechanismVerified JSON without `missing_telemetry` field decodes cleanly.
  let legacy_json =
    #|["MechanismVerified",{"job_id":"j1","hypothesis_id":"h1","mechanism_tag":"fast_path","passed":true,"misses":[],"leaks":[]}]
  let decoded : @ledger.LedgerEventKind = @json.from_json(
    @json.parse(legacy_json),
  )
  match decoded {
    MechanismVerified(
      job_id="j1",
      hypothesis_id="h1",
      mechanism_tag="fast_path",
      passed=true,
      missing_telemetry=None,
      ..
    ) => ()
    other => fail("unexpected decoded legacy event: \{Repr(other)}")
  }
}

///|
test "v0.6.0: PairedBinaryEvalCompleted, MultiObjectiveEvalCompleted, and ParetoFrontierUpdated round-trip through WAL hash chain and replay" {
  let wal = @ledger.WalLedger::new()
  let _ = wal.append(
    @ledger.LedgerEventKind::SessionInit(
      session_id="s6",
      title="v0.6",
      config_json=Json::object({}),
    ),
    timestamp_ms=1L,
  )
  let pb = @stat.evaluate_paired_binary_counts({
    both_pass: 50,
    base_only_pass: 1,
    cand_only_pass: 12,
    both_fail: 17,
  })
  let _ = wal.append(
    @ledger.LedgerEventKind::PairedBinaryEvalCompleted(
      job_id="j-pb",
      hypothesis_id="h1",
      track="prompt",
      case_id="eval_suite",
      result=pb,
      new_bottlenecks=[],
    ),
    timestamp_ms=2L,
  )
  let pe : @stat.ParetoEntry = {
    snapshot_id: "pareto-1",
    hypothesis_id: "h2",
    track: "model",
    objective_values: { "acc": 0.88, "lat": 95.0 },
    constraint_values: { "cost": 0.02 },
    added_seq: 3L,
  }
  let _ = wal.append(
    @ledger.LedgerEventKind::ParetoFrontierUpdated(
      hypothesis_id="h2",
      track="model",
      snapshot_id="pareto-1",
      entry=pe,
      pruned_snapshot_ids=["base"],
      is_tradeoff=true,
    ),
    timestamp_ms=3L,
  )
  let jsonl = wal.to_jsonl()
  let rep = @ledger.parse_jsonl(jsonl)
  assert_true(rep.hash_chain_valid)
  assert_true(@ledger.verify_integrity(rep.entries))
  let sum = @ledger.replay_entries(rep.entries)
  inspect(sum.promotions_count, content="1")
  assert_eq(sum.trials.length(), 1)
  inspect(sum.trials[0].verdict, content="pareto_tradeoff")
}

///|
test "legacy BaselineCalibrated JSON without baseline_feasible or baseline_constraint_statuses decodes cleanly to None" {
  let legacy_v06_json = @json.parse(
    "[\"BaselineCalibrated\",{\"snapshot_id\":\"b0\",\"weighted_metric\":100.0,\"case_medians\":{\"c1\":100.0},\"bottlenecks\":[]}]",
  )
  let ev06 : @ledger.LedgerEventKind = @json.from_json(legacy_v06_json)
  match ev06 {
    BaselineCalibrated(
      baseline_feasible=None,
      baseline_constraint_statuses=None,
      snapshot_id="b0",
      ..
    ) => ()
    other =>
      fail(
        "expected BaselineCalibrated(baseline_feasible=None, baseline_constraint_statuses=None), got \{Repr(other)}",
      )
  }
  let legacy_v071_json = @json.parse(
    "[\"BaselineCalibrated\",{\"snapshot_id\":\"b1\",\"weighted_metric\":0.5,\"case_medians\":{\"doc_csr_bytes\":4000000.0},\"bottlenecks\":[],\"baseline_feasible\":false}]",
  )
  let ev071 : @ledger.LedgerEventKind = @json.from_json(legacy_v071_json)
  match ev071 {
    BaselineCalibrated(
      baseline_feasible=Some(false),
      baseline_constraint_statuses=None,
      snapshot_id="b1",
      ..
    ) => ()
    other =>
      fail(
        "expected BaselineCalibrated(baseline_feasible=Some(false), baseline_constraint_statuses=None), got \{Repr(other)}",
      )
  }
  // v0.7.2 round-trip preserves explicit baseline_constraint_statuses.
  let v072_ev : @ledger.LedgerEventKind = BaselineCalibrated(
    snapshot_id="b2",
    weighted_metric=0.5,
    case_medians={ "doc_csr_bytes": 4_000_000.0 },
    bottlenecks=[],
    baseline_feasible=Some(false),
    baseline_constraint_statuses=Some({ "doc_csr_bytes": Violated }),
  )
  let round_trip : @ledger.LedgerEventKind = @json.from_json(
    @json.parse(@json.to_json(v072_ev).stringify()),
  )
  assert_eq(round_trip, v072_ev)
}
