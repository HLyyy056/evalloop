///|
test "generic_csv parses RFC-4180 quotes, filters rows, drops warmup, and ranks bottlenecks" {
  let csv =
    #|service,endpoint,latency_ms,db_wait_ms,json_parse_ms,gc_pause_ms
    #|"api,v1","/users/""me""",450.0,12.0,3.0,1.0
    #|"api,v1","/users/""me""",100.0,62.0,21.0,4.0
    #|"api,v1","/users/""me""",102.0,64.0,19.0,5.0
    #|"api,v1","/users/""me""",98.0,60.0,20.0,3.5
    #|worker,/bg,888.0,1.0,1.0,1.0
  let res = @ingest.ingest_generic_csv(
    csv,
    options=@ingest.CsvIngestOptions::default(
      metric_column="latency_ms",
      filters=[
        { column: "service", op: Equals, value: "api,v1", },
        { column: "endpoint", op: Contains, value: "\"me\"", },
      ],
      warmup_drop=1,
      unit="ms",
      bottleneck_columns=["db_wait_ms", "json_parse_ms", "gc_pause_ms"],
    ),
  )
  inspect(res.source_format, content="generic_csv")
  inspect(res.raw_count, content="4")
  inspect(res.dropped_warmup, content="1")
  inspect(res.samples.length(), content="3")
  assert_true(res.summary.median.is_close(100.0))
  debug_inspect(
    res.top_bottlenecks,
    content="[\"db_wait_ms\", \"json_parse_ms\"]",
  )
}

///|
test "hyperfine_json parses single command and A-B-A 3-command export" {
  let hf =
    #|{
    #|  "results": [
    #|    { "command": "./bin_base", "times": [0.100, 0.102, 0.099, 0.101, 0.100] },
    #|    { "command": "./bin_cand", "times": [0.085, 0.086, 0.084, 0.085, 0.085] },
    #|    { "command": "./bin_base_post", "times": [0.101, 0.100, 0.099, 0.102, 0.100] }
    #|  ]
    #|}
  let single = @ingest.ingest_hyperfine_json(
    hf,
    command_filter="bin_cand",
    scale_to_ms=true,
    warmup_drop=1,
  )
  inspect(single.unit, content="ms")
  inspect(single.samples.length(), content="4")
  assert_true(single.summary.median.is_close(85.0))
  let (a1, b, a2) = @ingest.ingest_hyperfine_aba(hf, scale_to_ms=true)
  let aba = @stat.evaluate_aba(a1, b, a2)
  debug_inspect(aba.verdict, content="Promote")
}

///|
test "llm_eval_jsonl extracts scores/latency, pass rate, and Top-2 failure bottlenecks" {
  let jsonl =
    #|{"id":"q1","pass":true,"score":1.0,"latency_ms":420,"category":"sql"}
    #|{"id":"q2","pass":false,"score":0.0,"latency_ms":890,"error_type":"schema_mismatch","category":"tool"}
    #|{"id":"q3","pass":false,"score":0.2,"latency_ms":760,"error_type":"schema_mismatch","category":"tool"}
    #|{"id":"q4","pass":false,"score":0.1,"latency_ms":650,"error_type":"schema_mismatch","category":"tool"}
    #|{"id":"q5","pass":false,"score":0.0,"latency_ms":910,"error_type":"hallucinated_arg","category":"tool"}
    #|{"id":"q6","pass":false,"score":0.0,"latency_ms":880,"error_type":"hallucinated_arg","category":"tool"}
    #|{"id":"q7","pass":false,"score":0.0,"latency_ms":700,"error_type":"timeout","category":"rag"}
    #|{"id":"q8","pass":true,"score":0.95,"latency_ms":410,"category":"sql"}
  let res = @ingest.ingest_llm_eval_jsonl(
    jsonl,
    metric=Score,
    min_pass_rate=0.5,
  )
  inspect(res.samples.length(), content="8")
  debug_inspect(res.accuracy_passed, content="Some(false)")
  debug_inspect(
    res.top_bottlenecks,
    content="[\"schema_mismatch\", \"hallucinated_arg\"]",
  )
  let lat = @ingest.ingest_llm_eval_jsonl(jsonl, metric=LatencyMs)
  assert_true(lat.summary.median > 700.0)
}

///|
test "generic_json and generic_jsonl extract nested pytest-benchmark / k6 paths" {
  let pytest_bench =
    #|{
    #|  "benchmarks": [
    #|    { "name": "test_parse", "stats": { "data": [0.012, 0.011, 0.013, 0.012, 0.011] } }
    #|  ]
    #|}
  let res = @ingest.ingest_generic_json(
    pytest_bench,
    path="benchmarks[0].stats.data",
    metric_name="test_parse",
    unit="ms",
    scale=1000.0,
  )
  inspect(res.samples.length(), content="5")
  assert_true(res.summary.median.is_close(12.0))
  let stream =
    #|{"req":{"dur_ms":14.2}}
    #|{"req":{"dur_ms":13.8}}
    #|{"req":{"dur_ms":14.0}}
  let res_l = @ingest.ingest_generic_jsonl(stream, field_path="req.dur_ms")
  assert_true(res_l.summary.median.is_close(14.0))
}

///|
test "lightweight CSV presets parse ascend_msprof and nvidia_ncu cleanly" {
  let msprof =
    #|OP Name,Task Duration(us),aic_vec_ratio,aic_mte2_ratio,aic_scalar_ratio
    #|TargetKernel,52.0,0.22,0.78,0.12
    #|TargetKernel,48.5,0.25,0.81,0.11
    #|TargetKernel,49.0,0.24,0.80,0.10
    #|OtherOp,999.0,0.99,0.99,0.99
  let r_asc = @ingest.ingest_csv_preset(
    msprof,
    "ascend_msprof",
    target_name="TargetKernel",
    warmup_drop=1,
  )
  inspect(r_asc.source_format, content="preset:ascend_msprof")
  inspect(r_asc.samples.length(), content="2")
  assert_true(r_asc.summary.median.is_close(48.75))
  debug_inspect(
    r_asc.top_bottlenecks,
    content="[\"aic_mte2_ratio\", \"aic_vec_ratio\"]",
  )
  let ncu =
    #|Kernel Name,Duration,sm__throughput.avg.pct_of_peak_sustained_elapsed,dram__throughput.avg.pct_of_peak_sustained_elapsed
    #|gemm_fp16_v2,120.4,42.5%,86.2%
    #|gemm_fp16_v2,119.8,43.0%,85.8%
    #|gemm_fp16_v2,120.1,42.8%,86.0%
  let r_nv = @ingest.ingest_csv_preset(
    ncu,
    "nvidia_ncu",
    target_name="gemm_fp16",
  )
  inspect(r_nv.source_format, content="preset:nvidia_ncu")
  assert_true(r_nv.summary.median.is_close(120.1))
  debug_inspect(
    r_nv.top_bottlenecks,
    content=(
      #|[
      #|  "dram__throughput.avg.pct_of_peak_sustained_elapsed",
      #|  "sm__throughput.avg.pct_of_peak_sustained_elapsed",
      #|]
    ),
  )
}

///|
test "ingest_llm_paired_jsonl aligns items by id and runs exact McNemar + Newcombe-Wilson CI" {
  // Out-of-order IDs in candidate JSONL must still align properly by id!
  let base_sb = StringBuilder()
  let cand_sb = StringBuilder()
  for i in 0..<20 {
    let b_pass = i < 10
    base_sb.write_string("{\"id\":\"item-\{i}\",\"pass\":\{b_pass}}\n")
    let rev = 19 - i
    // Candidate keeps all 10 passes and fixes 8 of the 10 failures!
    let c_rev = rev < 18
    cand_sb.write_string("{\"id\":\"item-\{rev}\",\"pass\":\{c_rev}}\n")
  }
  let res = @ingest.ingest_llm_paired_jsonl(
    base_sb.to_string(),
    cand_sb.to_string(),
    alpha=0.05,
    min_abs_gain=0.10,
  )
  debug_inspect(res.verdict, content="Promote")
  inspect(res.counts.both_pass, content="10")
  inspect(res.counts.cand_only_pass, content="8")
  inspect(res.counts.base_only_pass, content="0")
  assert_true(res.mcnemar_exact_p < 0.01)
  assert_true(res.ci_low > 0.13 && res.ci_low < 0.16)
  assert_true(res.coverage.is_close(1.0))
  inspect(res.matched_items, content="20")
  inspect(res.union_items, content="20")
}

///|
test "P0-4: paired LLM JSONL rejects duplicate IDs and blocks incomplete 10/100 subset from Promote" {
  // 1. 100-item baseline vs 10-item candidate (cherry-picked 10 fixes, 90 missing!)
  //    Default min_coverage=1.0 MUST return IncompleteDataset, NEVER Promote!
  let base_sb = StringBuilder()
  let cand_sb = StringBuilder()
  for i in 0..<100 {
    base_sb.write_string("{\"id\":\"q-\{i}\",\"pass\":false}\n")
    if i < 10 {
      cand_sb.write_string("{\"id\":\"q-\{i}\",\"pass\":true}\n")
    }
  }
  let partial = @ingest.ingest_llm_paired_jsonl(
    base_sb.to_string(),
    cand_sb.to_string(),
  )
  debug_inspect(partial.verdict, content="IncompleteDataset")
  inspect(partial.matched_items, content="10")
  inspect(partial.union_items, content="100")
  inspect(partial.missing_in_candidate, content="90")
  assert_true(partial.coverage.is_close(0.10))
  // 2. Duplicate ID within candidate JSONL MUST fail with MalformedJson!
  let dup_base = "{\"id\":\"q1\",\"pass\":false}\n{\"id\":\"q2\",\"pass\":false}\n"
  let dup_cand = "{\"id\":\"q1\",\"pass\":true}\n{\"id\":\"q1\",\"pass\":true}\n"
  try @ingest.ingest_llm_paired_jsonl(dup_base, dup_cand) catch {
    @ingest.IngestError::MalformedJson(msg) =>
      assert_true(msg.contains("duplicate item id"))
    other => fail("expected MalformedJson for duplicate id, got \{Repr(other)}")
  } noraise {
    _ => fail("expected duplicate id rejection")
  }
}
