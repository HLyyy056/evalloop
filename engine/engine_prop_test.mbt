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
          let prev_promos = eng.status().promotions_count
          let cand_hot = Double::max(10.0, cur_hot - dh.to_double())
          let cand_guard = Double::max(5.0, cur_guard + dg.to_double())
          let _ = eng.evaluate_aba(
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
          if st.promotions_count > prev_promos {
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
      replayed.completed_job_ids == eng.completed_job_ids &&
      @ledger.verify_integrity(replayed.wal.entries)
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=80, seed=801UL)
}

///|
test "quickcheck: P0-3 chained promotions under random global host shifts keep cumulative gain strictly monotonic" {
  // Each round: (host_shift_pct in [70..180], local_speedup_pct in [5..25])
  let gen_rounds = @qc_gen.int_range(2, 5, inclusive=true).flat_map(n => {
    @qc_gen.int_range(70, 180, inclusive=true)
    .flat_map(shift => {
      @qc_gen.int_range(6, 25, inclusive=true).map(gain => (shift, gain))
    })
    .array_with_size(n)
  })
  let prop = @qc.forall(gen_rounds, rounds => {
    let cfg = make_demo_config()
    try {
      let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=1L)
      let mut prev_best = eng.calibrate_baseline(
        "base",
        {
          "hot_join": [100.0, 100.0, 100.0, 100.0, 100.0],
          "point_lookup": [40.0, 40.0, 40.0, 40.0, 40.0],
        },
        ["scan_ms"],
        timestamp_ms=2L,
      )
      let mut prev_gain = 0.0
      for idx, pair in rounds {
        let (shift_pct, gain_pct) = pair
        let scale = shift_pct.to_double() / 100.0
        let factor = 1.0 - gain_pct.to_double() / 100.0
        let hyp = make_hyp(
          "h-shift-\{idx}",
          if idx % 2 == 0 {
            "indexing"
          } else {
            "caching"
          },
          ((idx + 1) * 16).to_double(),
          "patch-shift-\{idx}",
        )
        let dec = eng.propose(hyp, timestamp_ms=(idx * 10 + 10).to_int64())
        if !(dec is Admitted(..)) {
          return false
        }
        let a_hot = 100.0 * scale
        let b_hot = a_hot * factor
        let a_guard = 40.0 * scale
        let b_guard = a_guard * factor
        let _ = eng.evaluate_aba(
          make_aba_cases(a_hot, b_hot, a_guard, b_guard),
          timestamp_ms=(idx * 10 + 15).to_int64(),
        )
        let st = eng.status()
        let cur_best = st.best_metric.unwrap_or(prev_best)
        let cur_gain = st.cumulative_rel_gain.unwrap_or(prev_gain)
        if !(cur_best < prev_best) || !(cur_gain > prev_gain) {
          return false
        }
        prev_best = cur_best
        prev_gain = cur_gain
      }
      let (replayed, outcome) = @engine.ExperimentEngine::recover_from_wal(
        cfg,
        eng.export_wal_jsonl(),
      )
      outcome is Clean &&
      replayed.status() == eng.status() &&
      replayed.completed_job_ids == eng.completed_job_ids
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=802UL)
}
