///|
test "quickcheck: KB similarity scores stay within [0, 1] and JSONL round-trips losslessly" {
  let gen_nums = @qc_gen.int_range(1, 5, inclusive=true).flat_map(n => {
    @qc_gen.int_range(1, 500, inclusive=true).array_with_size(n)
  })
  let prop = @qc.forall(gen_nums, vals => {
    let kb = @kb.KnowledgeBase::new()
    for i, v in vals {
      let _ = kb.add({
        entry_id: "e-\{i}",
        session_id: "s",
        hypothesis_id: "h-\{i}",
        track: if i % 2 == 0 {
          "t1"
        } else {
          "t2"
        },
        outcome: if i % 2 == 0 {
          VerifiedWin
        } else {
          RefutedAntiPattern
        },
        title: "Title \{i}",
        mechanism: "Mech \{i}",
        lesson: "Lesson \{i}",
        rel_gain: 0.05,
        p_value: Some(0.01),
        source_fingerprint: "0123456789abcdef0123456789abcdef",
        bucket_key: None,
        context: {
          domain: "generic",
          tags: ["tag-\{i % 3}"],
          numeric_profile: { "latency": v.to_double() },
          bottleneck: "cpu",
        },
        timestamp_ms: i.to_int64(),
      })
    }
    let matches = kb.query({
      domain: "generic",
      track: Some("t1"),
      bottleneck: Some("cpu"),
      tags: ["tag-0"],
      numeric_profile: { "latency": vals[0].to_double() },
      outcome_filter: None,
      top_k: 10,
    })
    let mut ok = true
    for i, m in matches {
      if m.score < 0.0 || m.score > 1.0 {
        ok = false
      }
      if i > 0 && m.score > matches[i - 1].score + 1.0e-12 {
        ok = false
      }
    }
    try {
      let rt = @kb.KnowledgeBase::from_jsonl(kb.to_jsonl())
      ok && rt == kb
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=60, seed=901UL)
}
