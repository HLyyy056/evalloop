///|
fn sample_gate_config() -> @gate.GateConfig {
  {
    tracks: [
      { name: "algorithm", max_proposals: 4, max_consecutive_failures: 2, },
      { name: "caching", max_proposals: 4, max_consecutive_failures: 2, },
    ],
    global_proposal_budget: 10,
    top_bottlenecks: ["p95_latency_ms", "cpu_parse_pct"],
    allowed_files: ["src/planner.mbt", "src/cache/"],
    param_schemas: [
      {
        name: "batch_size",
        required: true,
        spec: NumericStep(step=16.0, origin=0.0),
      },
      {
        name: "strategy",
        required: true,
        spec: EnumSet(allowed=["lru", "lfu", "fifo"]),
      },
    ],
    strict_params: true,
    permanent_blacklist: [],
  }
}

///|
fn sample_hypothesis(
  id~ : String = "h-001",
  track~ : String = "algorithm",
  batch_size~ : Double = 32.0,
  strategy~ : String = "lru",
  patch~ : String = "let batch = 32",
  target_metric~ : String = "p95_latency_ms",
  cross_reason? : String,
  target_files~ : Array[String] = ["src/planner.mbt"],
) -> @gate.Hypothesis {
  {
    hypothesis_id: id,
    track,
    title: "Tune batch size to \{batch_size}",
    mechanism: "Larger batches amortize per-call scheduling overhead",
    target_metric,
    cross_bottleneck_reason: cross_reason,
    params: { "batch_size": Number(batch_size), "strategy": Text(strategy) },
    target_files,
    patch_content: patch,
    falsification: {
      expected_direction: @stat.MetricDirection::LowerIsBetter,
      min_expected_rel_gain: 0.03,
      falsify_if: "p95 latency fails to drop by >= 3% or guard cases regress",
      guard_invariants: ["exact_output_match", "memory_under_512mb"],
    },
    expected_mechanism: None,
  }
}

///|
test "gate admits valid hypothesis and deduplicates same numeric bucket and whitespace-identical source" {
  let g = @gate.AdmissionGate::new(sample_gate_config())
  // 1. First valid proposal admitted
  let d1 = g.submit(
    sample_hypothesis(id="h-1", batch_size=32.0, patch="let x = 1\n"),
  )
  guard d1 is Admitted(bucket_key=bk1, source_fingerprint=fp1, ..) else {
    fail("expected admission, got \{Repr(d1)}")
  }
  inspect(bk1, content="track=algorithm|batch_size=b2|strategy=e:lru")
  inspect(fp1.length(), content="64")
  // 2. Different value 39.0 falls into same bucket [32, 48) -> DuplicateParamBucket
  let d2 = g.submit(
    sample_hypothesis(id="h-2", batch_size=39.0, patch="let x = 2\n"),
  )
  guard d2 is Rejected(violations~, ..) else {
    fail("expected bucket rejection")
  }
  assert_true(
    violations
    .iter()
    .any(v => v is DuplicateParamBucket(prior_hypothesis_id="h-1", ..)),
  )
  // 3. Different bucket 64.0, but whitespace-only diff of h-1 -> DuplicateSourceFingerprint
  let d3 = g.submit(
    sample_hypothesis(id="h-3", batch_size=64.0, patch="  let x = 1   \r\n"),
  )
  guard d3 is Rejected(violations=v3, ..) else {
    fail("expected fingerprint rejection")
  }
  assert_true(
    v3
    .iter()
    .any(v => v is DuplicateSourceFingerprint(prior_hypothesis_id="h-1", ..)),
  )
}

///|
test "gate enforces bottlenecks, cross_reason, allowed_files, and enum schema" {
  let g = @gate.AdmissionGate::new(sample_gate_config())
  // Off-bottleneck without cross_reason, disallowed file, invalid enum
  let bad = sample_hypothesis(
    id="h-bad",
    batch_size=16.0,
    strategy="random_evict",
    target_metric="disk_io_mb",
    target_files=["infra/deploy.sh"],
  )
  let d = g.submit(bad)
  guard d is Rejected(violations~, ..) else { fail("expected rejection") }
  assert_true(violations.iter().any(v => v is InvalidTargetMetric(..)))
  assert_true(
    violations.iter().any(v => v is DisallowedFile(path="infra/deploy.sh")),
  )
  assert_true(
    violations.iter().any(v => v is InvalidEnumValue(param="strategy", ..)),
  )
  // With cross_reason and directory prefix allowed_files ("src/cache/") -> Admitted
  let ok = sample_hypothesis(
    id="h-ok",
    batch_size=16.0,
    strategy="LFU",
    target_metric="disk_io_mb",
    cross_reason="Cache eviction indirectly eliminates p95 parse stalls",
    target_files=["src/cache/lfu.mbt"],
    patch="use lfu cache",
  )
  assert_true(g.submit(ok) is Admitted(..))
}

///|
test "gate locks track after consecutive failures and unlocks on promotion on another track" {
  let g = @gate.AdmissionGate::new(sample_gate_config())
  assert_true(
    g.submit(sample_hypothesis(id="h-1", batch_size=16.0, patch="p1"))
    is Admitted(..),
  )
  assert_false(g.record_track_failure("algorithm", "no-gain"))
  assert_true(
    g.submit(sample_hypothesis(id="h-2", batch_size=32.0, patch="p2"))
    is Admitted(..),
  )
  assert_true(g.record_track_failure("algorithm", "regress"))
  // Algorithm track is now locked
  let locked_attempt = g.submit(
    sample_hypothesis(id="h-3", batch_size=48.0, patch="p3"),
  )
  guard locked_attempt is Rejected(violations~, ..) else {
    fail("expected TrackLocked")
  }
  assert_true(
    violations.iter().any(v => v is TrackLocked(track="algorithm", ..)),
  )
  // Switch to caching track and achieve a verified promotion
  assert_true(
    g.submit(
      sample_hypothesis(id="h-4", track="caching", batch_size=16.0, patch="p4"),
    )
    is Admitted(..),
  )
  g.record_promotion("caching")
  // Algorithm track is unlocked for the new baseline, while its used_proposals stays accumulated
  guard g.track_status("algorithm") is Some(alg) else { fail("missing track") }
  inspect(alg.locked, content="false")
  inspect(alg.consecutive_failures, content="0")
  inspect(alg.used_proposals, content="2")
}

///|
test "record_promotion clears seen_buckets for new baseline while retaining source fingerprint dedup" {
  let g = @gate.AdmissionGate::new(sample_gate_config())
  assert_true(
    g.submit(sample_hypothesis(id="h-p1", batch_size=32.0, patch="impl v1"))
    is Admitted(..),
  )
  g.record_promotion("algorithm")
  // Same bucket (32.0 -> b2) with a genuinely NEW patch MUST be admitted on top of the new best!
  assert_true(
    g.submit(sample_hypothesis(id="h-p2", batch_size=32.0, patch="impl v2"))
    is Admitted(..),
  )
  // Exact same patch ("impl v1") MUST STILL be rejected by permanent SHA-256 fingerprint dedup!
  let dup_src = g.submit(
    sample_hypothesis(id="h-p3", batch_size=64.0, patch="impl v1"),
  )
  guard dup_src is Rejected(violations~, ..) else {
    fail("expected DuplicateSourceFingerprint")
  }
  assert_true(
    violations
    .iter()
    .any(v => v is DuplicateSourceFingerprint(prior_hypothesis_id="h-p1", ..)),
  )
}

///|
test "P0-1: compute_raw_bytes_sha256 strictly distinguishes leading space, trailing tab, CRLF, trailing newline, and binary bytes" {
  // Leading space vs trimmed
  assert_not_eq(
    @gate.compute_raw_bytes_sha256(@utf8.encode(" A")),
    @gate.compute_raw_bytes_sha256(@utf8.encode("A")),
  )
  // Trailing tab (empty TSV column) vs dropped column
  assert_not_eq(
    @gate.compute_raw_bytes_sha256(@utf8.encode("id\t")),
    @gate.compute_raw_bytes_sha256(@utf8.encode("id")),
  )
  // CRLF vs LF
  assert_not_eq(
    @gate.compute_raw_bytes_sha256(@utf8.encode("row1\r\n")),
    @gate.compute_raw_bytes_sha256(@utf8.encode("row1\n")),
  )
  // Trailing newline vs no newline
  assert_not_eq(
    @gate.compute_raw_bytes_sha256(@utf8.encode("row1\n")),
    @gate.compute_raw_bytes_sha256(@utf8.encode("row1")),
  )
  // Arbitrary non-UTF-8 binary payload
  let bin_a : Bytes = b"\x00\xff\x01\x02"
  let bin_b : Bytes = b"\x00\xff\x01\x03"
  assert_not_eq(
    @gate.compute_raw_bytes_sha256(bin_a),
    @gate.compute_raw_bytes_sha256(bin_b),
  )
  // Standard SHA-256 of empty bytes matches NIST test vector e3b0c442...
  inspect(
    @gate.compute_raw_bytes_sha256(b""),
    content="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}
