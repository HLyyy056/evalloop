///|
test "KB retrieval ranks exact context match highest and exports Markdown handbook" {
  let kb = @kb.KnowledgeBase::new()
  let _ = kb.add({
    entry_id: "e-win-sql",
    session_id: "s1",
    hypothesis_id: "h-1",
    track: "indexing",
    outcome: VerifiedWin,
    title: "Bloom pre-filter before hash join",
    mechanism: "Skips 70% probe misses on skewed keys",
    lesson: "Promoted with +14.2% weighted gain",
    rel_gain: 0.142,
    p_value: Some(0.002),
    source_fingerprint: "abcdef0123456789abcdef0123456789",
    bucket_key: Some("track=indexing|block_size=b2"),
    context: {
      domain: "sql-engine",
      tags: ["skewed-join", "memory-bound", "olap"],
      numeric_profile: { "p95_ms": 100.0, "rows_m": 10.0 },
      bottleneck: "scan_ms",
    },
    timestamp_ms: 1000L,
  })
  let _ = kb.add({
    entry_id: "e-anti-sql",
    session_id: "s1",
    hypothesis_id: "h-2",
    track: "indexing",
    outcome: RefutedAntiPattern,
    title: "Oversized prefetch window",
    mechanism: "Aggressive prefetch evicts L2 lookup tables",
    lesson: "[regress] guard point_lookup regressed by 6%",
    rel_gain: 0.0,
    p_value: Some(0.01),
    source_fingerprint: "99999999999999999999999999999999",
    bucket_key: Some("track=indexing|block_size=b8"),
    context: {
      domain: "sql-engine",
      tags: ["skewed-join", "olap"],
      numeric_profile: { "p95_ms": 105.0, "rows_m": 10.0 },
      bottleneck: "scan_ms",
    },
    timestamp_ms: 2000L,
  })
  let _ = kb.add({
    entry_id: "e-other-llm",
    session_id: "s2",
    hypothesis_id: "h-9",
    track: "prompting",
    outcome: VerifiedWin,
    title: "Few-shot JSON schema grounding",
    mechanism: "Reduces tool call parse retries",
    lesson: "Promoted with +8.0% pass rate",
    rel_gain: 0.08,
    p_value: Some(0.004),
    source_fingerprint: "11111111111111111111111111111111",
    bucket_key: None,
    context: {
      domain: "llm-agent",
      tags: ["json-tool", "prompt"],
      numeric_profile: { "tokens": 2400.0 },
      bottleneck: "parse_error_rate",
    },
    timestamp_ms: 3000L,
  })
  let hits = kb.query({
    domain: "sql-engine",
    track: Some("indexing"),
    bottleneck: Some("scan_ms"),
    tags: ["skewed-join", "memory-bound"],
    numeric_profile: { "p95_ms": 98.0, "rows_m": 10.0 },
    outcome_filter: None,
    top_k: 2,
  })
  inspect(hits.length(), content="2")
  inspect(hits[0].entry.entry_id, content="e-win-sql")
  assert_true(hits[0].score > hits[1].score)
  assert_true(hits[0].score <= 1.0 && hits[1].score >= 0.0)
  // Round-trip JSONL
  let restored = @kb.KnowledgeBase::from_jsonl(kb.to_jsonl())
  assert_eq(restored, kb)
  // Markdown handbook contains both sections
  let md = kb.export_markdown()
  assert_true(md.contains("## Verified Wins (Playbook)"))
  assert_true(md.contains("## Refuted Anti-Patterns (Do-Not-Repeat Registry)"))
  assert_true(md.contains("Bloom pre-filter before hash join"))
}
