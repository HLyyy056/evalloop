///|
test "quickcheck: WAL serialize -> parse -> replay is lossless and crash-at-tail-byte safe" {
  let gen_steps = @qc_gen.int_range(1, 10, inclusive=true).flat_map(n => {
    @qc_gen.int_range(10, 500, inclusive=true).array_with_size(n)
  })
  let prop = @qc.forall(gen_steps, metrics => {
    let wal = @ledger.WalLedger::new()
    let _ = wal.append(
      SessionInit(session_id="qc", title="QC", config_json={}),
      timestamp_ms=1L,
    )
    let _ = wal.append(
      BaselineCalibrated(
        snapshot_id="base",
        weighted_metric=metrics[0].to_double(),
        case_medians={ "c0": metrics[0].to_double() },
        bottlenecks=["latency"],
        baseline_feasible=None,
        baseline_constraint_statuses=None,
        artifact_digest=None,
      ),
      timestamp_ms=2L,
    )
    let mut prev = metrics[0].to_double()
    for i in 1..<metrics.length() {
      let cur = metrics[i].to_double()
      let _ = wal.append(
        PromotionApplied(
          hypothesis_id="h-\{i}",
          track="algo",
          snapshot_id="best-\{i}",
          prev_metric=prev,
          new_metric=cur,
          raw_metric=cur,
          rel_gain=(prev - cur) / prev,
          env_shift_ratio=0.0,
          new_bottlenecks=["latency"],
          artifact_digest=None,
        ),
        timestamp_ms=(i + 2).to_int64(),
      )
      prev = cur
    }
    let raw = wal.to_jsonl()
    try {
      let rep = @ledger.parse_jsonl(raw, tolerate_torn_tail=false)
      let s1 = @ledger.replay_entries(wal.entries)
      let s2 = @ledger.replay_entries(rep.entries)
      // Also simulate a torn partial line appended at the end
      let torn = raw + "{\"seq\":999,\"broken\":"
      let rep_torn = @ledger.parse_jsonl(torn, tolerate_torn_tail=true)
      rep.hash_chain_valid &&
      s1 == s2 &&
      rep_torn.entries.length() == wal.length() &&
      rep_torn.truncated_tail_line is Some(_)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=701UL)
}
