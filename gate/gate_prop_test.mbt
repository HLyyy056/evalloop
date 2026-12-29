///|
test "quickcheck: source fingerprint is invariant to trailing spaces and CRLF" {
  let gen_lines = @qc_gen.int_range(1, 8, inclusive=true).flat_map(n => {
    @qc_gen.elements(["alpha", "beta", "let x = 1", "return ok", "tile=64"]).array_with_size(
      n,
    )
  })
  let prop = @qc.forall(gen_lines, lines => {
    let lf = lines.join("\n")
    let crlf_ws = lines.map(l => l + "   \t").join("\r\n") + "\r\n"
    let fp1 = @gate.compute_source_fingerprint(lf, ["b.mbt", "a.mbt"])
    let fp2 = @gate.compute_source_fingerprint(crlf_ws, ["a.mbt", "b.mbt"])
    fp1 == fp2 && fp1.length() == 64
  })
  @qc.quick_check(prop, max_success=100, seed=601UL)
}

///|
test "quickcheck: numeric bucketing maps any two points inside same step interval identically" {
  let gen_case = @qc_gen.int_range(1, 50, inclusive=true).flat_map(step_i => {
    @qc_gen.int_range(-100, 100, inclusive=true).flat_map(bucket_i => {
      @qc_gen.int_range(0, 99, inclusive=true).flat_map(frac1 => {
        @qc_gen.int_range(0, 99, inclusive=true).map(frac2 => {
          (
            step_i.to_double(),
            bucket_i.to_double(),
            frac1.to_double() / 100.0,
            frac2.to_double() / 100.0,
          )
        })
      })
    })
  })
  let prop = @qc.forall(gen_case, tuple => {
    let (step, bucket, f1, f2) = tuple
    let origin = 0.0
    let v1 = bucket * step + f1 * step
    let v2 = bucket * step + f2 * step
    let spec = @gate.ParamBucketSpec::NumericStep(step~, origin~)
    let r1 = @gate.bucket_param_value("p", Number(v1), spec)
    let r2 = @gate.bucket_param_value("p", Number(v2), spec)
    r1 == r2
  })
  @qc.quick_check(prop, max_success=100, seed=602UL)
}

///|
test "quickcheck: track locks at exactly max_consecutive_failures" {
  let gen_limit = @qc_gen.int_range(1, 6, inclusive=true)
  let prop = @qc.forall(gen_limit, limit => {
    let st = @gate.TrackStatus::from_policy({
      name: "t",
      max_proposals: 20,
      max_consecutive_failures: limit,
    })
    let mut locked_at = -1
    for i in 1..<=limit {
      let triggered = st.record_failure("no-gain")
      if triggered {
        locked_at = i
      }
    }
    locked_at == limit && st.locked && !st.is_available()
  })
  @qc.quick_check(prop, max_success=50, seed=603UL)
}
