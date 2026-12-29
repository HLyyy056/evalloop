///|
test "quickcheck: engine best metric improves monotonically and budgets never go negative" {
  let gen_deltas = @qc_gen.int_range(1, 6, inclusive=true).flat_map(n => {
    @qc_gen.int_range(-10, 20, inclusive=true).array_with_size(n)
  })
  let prop = @qc.forall(gen_deltas, deltas => {
    let cfg = make_demo_config()
    try {
      let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
      let mut best = eng.calibrate_baseline(
        "base",
        {
          "hot_join": [100.0, 100.1, 99.9, 100.0, 100.0],
          "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
        },
        ["scan_ms"],
        timestamp_ms=2L,
      )
      let mut cur_hot = 100.0
      for idx, d in deltas {
        if eng.status().phase is Halted(..) {
          break
        }
        let avail = eng.status().available_tracks
        if avail.is_empty() {
          break
        }
        let track = avail[idx % avail.length()]
        let hyp = make_hyp(
          "h-\{idx}",
          track,
          ((idx + 1) * 16).to_double(),
          "patch-\{idx}-\{d}",
        )
        let dec = eng.propose(hyp, timestamp_ms=(idx * 10 + 10).to_int64())
        if dec is Admitted(..) {
          let cand_hot = Double::max(10.0, cur_hot - d.to_double())
          let res = eng.evaluate_aba(
            make_aba_cases(cur_hot, cand_hot, 40.0, 40.0),
            timestamp_ms=(idx * 10 + 15).to_int64(),
          )
          let st = eng.status()
          if st.evals_remaining < 0 || st.proposals_remaining < 0 {
            return false
          }
          let new_best = st.best_metric.unwrap_or(best)
          if new_best > best + 1.0e-9 {
            return false
          }
          if res.verdict is Promote {
            cur_hot = cand_hot
            best = new_best
          }
        }
      }
      // Recovering from exported WAL must reproduce identical best_metric & WAL integrity
      let wal_str = eng.export_wal_jsonl()
      let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
        cfg, wal_str,
      )
      outcome is Clean &&
      replayed.status().best_snapshot_id == eng.status().best_snapshot_id &&
      replayed.status().promotions_count == eng.status().promotions_count &&
      @ledger.verify_integrity(replayed.wal.entries)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=50, seed=801UL)
}
