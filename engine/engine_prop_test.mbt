///|
test "quickcheck: live engine status equals WAL replay status across promotions, gate rejections, reversions, and track locks" {
  // Each action tuple: (track_idx, bucket_slot, delta_hot, delta_guard)
  // Using small bucket_slot domain (1..4) intentionally triggers duplicate bucket rejections!
  let gen_actions = @qc_gen.int_range(1, 8, inclusive=true).flat_map(n => {
    @qc_gen.int_range(0, 1, inclusive=true)
    .flat_map(tr => {
      @qc_gen.int_range(1, 4, inclusive=true).flat_map(bk => {
        @qc_gen.int_range(-8, 18, inclusive=true).flat_map(dh => {
          @qc_gen.int_range(-2, 4, inclusive=true).map(dg => (tr, bk, dh, dg))
        })
      })
    })
    .array_with_size(n)
  })
  let prop = @qc.forall(gen_actions, actions => {
    let cfg = make_demo_config(goal=65.0)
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
      let mut cur_guard = 40.0
      let tracks = ["indexing", "caching"]
      for idx, act in actions {
        let (tr_idx, bk_slot, dh, dg) = act
        if eng.status().phase is Halted(..) {
          break
        }
        let track = tracks[tr_idx]
        // Same bucket slot repeats intentionally trigger Gate Rejections,
        // and submitting to a locked track also triggers TrackLocked rejections.
        let hyp = make_hyp(
          "h-\{idx}",
          track,
          (bk_slot * 16 + idx % 5).to_double(),
          "patch-\{idx}-\{dh}-\{dg}",
        )
        let dec = eng.propose(hyp, timestamp_ms=(idx * 10 + 10).to_int64())
        if dec is Admitted(..) {
          let cand_hot = Double::max(10.0, cur_hot - dh.to_double())
          let cand_guard = Double::max(5.0, cur_guard + dg.to_double())
          let res = eng.evaluate_aba(
            make_aba_cases(cur_hot, cand_hot, cur_guard, cand_guard),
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
            cur_guard = cand_guard
            best = new_best
          }
        }
      }
      // Strict invariant: live EngineStatus MUST equal WAL-reconstructed EngineStatus field-for-field!
      let wal_str = eng.export_wal_jsonl()
      let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
        cfg, wal_str,
      )
      outcome is Clean &&
      replayed.status() == eng.status() &&
      @ledger.verify_integrity(replayed.wal.entries)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=801UL)
}
