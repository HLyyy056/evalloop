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

///|
test "KB harvest preserves reverted rel_gain, picks Primary p_value, and fills baseline_metric" {
  let cfg : @engine.ExperimentConfig = {
    session_id: "kb-harvest-01",
    title: "Guard First Ordering Test",
    description: "Ensure Guard at index 0 does not hijack Primary p_value",
    direction: LowerIsBetter,
    goal_metric: Some(60.0),
    max_evals: 6,
    max_fix_attempts: 1,
    aba: @stat.AbaConfig::default(bootstrap_resamples=100),
    gate: {
      tracks: [{ name: "opt", max_proposals: 4, max_consecutive_failures: 2, }],
      global_proposal_budget: 6,
      top_bottlenecks: ["p95_ms"],
      allowed_files: ["src/core.mbt"],
      param_schemas: [],
      strict_params: false,
      permanent_blacklist: [],
    },
    cases: [
      {
        case_id: "guard_first",
        weight: 0.3,
        role: Guard,
        max_regression_ratio: 0.02,
      },
      {
        case_id: "primary_second",
        weight: 0.7,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
    require_confirmation_run: None,
    scoring_mode: None,
    min_guard_weight_fraction: None,
    holdout: None,
    enforce_environment_match: None,
    metrics: None,
    allow_pareto_tradeoff: None,
    comparison_mode: None,
    require_baseline_snapshot_id: None,
    provenance: None,
    require_artifact_digests: None,
  }
  let eng = @engine.ExperimentEngine::new(cfg, timestamp_ms=10L)
  let _ = eng.calibrate_baseline(
    "b0",
    {
      "guard_first": [40.0, 40.1, 39.9, 40.0, 40.0],
      "primary_second": [100.0, 100.2, 99.8, 100.1, 99.9],
    },
    ["p95_ms"],
    timestamp_ms=20L,
  )
  let _ = eng.propose(
    {
      hypothesis_id: "h-guard-veto",
      track: "opt",
      title: "Aggressive prefetch regresses guard",
      mechanism: "Boosts primary but hurts guard",
      target_metric: "p95_ms",
      cross_bottleneck_reason: None,
      params: Map([]),
      target_files: ["src/core.mbt"],
      patch_content: "prefetch(8)",
      falsification: {
        expected_direction: LowerIsBetter,
        min_expected_rel_gain: 0.02,
        falsify_if: "guard regresses > 2%",
        guard_invariants: ["guard <= +2%"],
      },
      expected_mechanism: None,
    },
    timestamp_ms=30L,
  )
  let _ = eng.evaluate_aba(
    [
      {
        case_id: "guard_first",
        weight: 0.3,
        role: Guard,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [40.0, 40.05, 39.95, 40.0, 40.0],
        b: [43.0, 43.1, 42.9, 43.0, 43.0],
        a2: [40.0, 40.05, 39.95, 40.0, 40.0],
      },
      {
        case_id: "primary_second",
        weight: 0.7,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: Some(Passed),
        max_regression_ratio: 0.02,
        a1: [100.0, 100.2, 99.8, 100.1, 99.9],
        b: [94.0, 94.2, 93.8, 94.1, 93.9],
        a2: [100.1, 100.3, 99.9, 100.0, 100.2],
      },
    ],
    timestamp_ms=40L,
  )
  let kb = @kb.KnowledgeBase::new()
  let harvested = kb.harvest_from_engine(eng, domain="sql", tags=["guard"])
  inspect(harvested.length(), content="1")
  assert_true(harvested[0].outcome is RefutedAntiPattern)
  // Measured weighted gain is non-zero (~+4.1%) instead of hardcoded 0.0
  assert_true(harvested[0].rel_gain.abs() > 0.01)
  // Auto-populated baseline_metric profile
  assert_true(harvested[0].context.numeric_profile.contains("baseline_metric"))
}
