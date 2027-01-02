///|
test "report generates valid SVG charts, Markdown, and self-contained HTML" {
  let cfg : @engine.ExperimentConfig = {
    session_id: "rep-01",
    title: "API Gateway <P95> Tuning",
    description: "Test XML escaping and full visual rendering",
    direction: LowerIsBetter,
    goal_metric: Some(75.0),
    max_evals: 10,
    max_fix_attempts: 1,
    aba: @stat.AbaConfig::default(bootstrap_resamples=100),
    gate: {
      tracks: [
        { name: "pool", max_proposals: 4, max_consecutive_failures: 2, },
        { name: "parser", max_proposals: 4, max_consecutive_failures: 2, },
      ],
      global_proposal_budget: 8,
      top_bottlenecks: ["p95_ms"],
      allowed_files: ["src/pool.mbt"],
      param_schemas: [
        {
          name: "workers",
          required: true,
          spec: NumericStep(step=4.0, origin=0.0),
        },
      ],
      strict_params: true,
      permanent_blacklist: [],
    },
    cases: [
      {
        case_id: "api_hot",
        weight: 1.0,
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
    "base-0",
    { "api_hot": [100.0, 100.4, 99.7, 100.1, 99.9] },
    ["p95_ms"],
    timestamp_ms=20L,
  )
  let _ = eng.propose(
    {
      hypothesis_id: "h-pool-8",
      track: "pool",
      title: "Bump worker pool to 8",
      mechanism: "Eliminates request queueing delay",
      target_metric: "p95_ms",
      cross_bottleneck_reason: None,
      params: { "workers": Integer(8L) },
      target_files: ["src/pool.mbt"],
      patch_content: "const WORKERS = 8",
      falsification: {
        expected_direction: LowerIsBetter,
        min_expected_rel_gain: 0.05,
        falsify_if: "p95 does not drop >= 5%",
        guard_invariants: ["zero_5xx"],
      },
      expected_mechanism: None,
    },
    timestamp_ms=30L,
  )
  let res = eng.evaluate_aba(
    [
      {
        case_id: "api_hot",
        weight: 1.0,
        role: Primary,
        accuracy_passed: true,
        accuracy_status: None,
        max_regression_ratio: 0.02,
        a1: [100.0, 100.2, 99.8, 100.1, 99.9],
        b: [82.0, 82.3, 81.8, 82.1, 81.9],
        a2: [100.1, 100.3, 99.9, 100.0, 100.2],
      },
    ],
    timestamp_ms=40L,
  )
  let traj = @report.render_trajectory_svg(eng.status())
  assert_true(traj.has_prefix("<svg "))
  assert_true(traj.contains("&lt;P95&gt;"))
  assert_true(traj.contains("fill=\"#FFFFFF\""))
  assert_true(traj.contains("Goal 75.0"))
  assert_true(traj.contains("</svg>"))
  let traj_compact = @report.render_trajectory_svg(
    eng.status(),
    show_title=false,
  )
  assert_true(!traj_compact.contains("&lt;P95&gt;"))
  assert_true(traj_compact.contains("Goal 75.0"))
  let traj_dark = @report.render_trajectory_svg(eng.status(), theme="dark")
  assert_true(traj_dark.contains("fill=\"#111620\""))
  let dist = @report.render_aba_distribution_svg(
    "api_hot",
    res.aba_detail.unwrap().cases[0].aba,
    samples_a1=[100.0, 100.2, 99.8, 100.1, 99.9],
    samples_b=[82.0, 82.3, 81.8, 82.1, 81.9],
    samples_a2=[100.1, 100.3, 99.9, 100.0, 100.2],
  )
  assert_true(dist.contains("api_hot"))
  assert_true(dist.contains("PASS"))
  assert_true(dist.contains("<circle "))
  let dist_compact = @report.render_aba_distribution_svg(
    "api_hot",
    res.aba_detail.unwrap().cases[0].aba,
    show_title=false,
  )
  assert_true(!dist_compact.contains("api_hot"))
  let dist_dark = @report.render_aba_distribution_svg(
    "api_hot",
    res.aba_detail.unwrap().cases[0].aba,
    theme="dark",
  )
  assert_true(dist_dark.contains("fill=\"#111620\""))
  // Regressed guard chart renders red limit line & coral-red candidate B (#F97066)
  let reg_aba = @stat.evaluate_aba(
    [40.0, 40.05, 39.95, 40.0, 40.0, 40.0],
    [42.6, 42.65, 42.55, 42.6, 42.6, 42.6],
    [40.0, 40.05, 39.95, 40.0, 40.0, 40.0],
  )
  let reg_svg = @report.render_aba_distribution_svg(
    "oltp_guard",
    reg_aba,
    theme="dark",
    max_regression_ratio=0.02,
  )
  assert_true(reg_svg.contains("Limit 40.80"))
  assert_true(reg_svg.contains("REGRESSION"))
  assert_true(reg_svg.contains("#F97066"))
  // Insufficient sample chart renders CI N/A instead of zero-width CI
  let low_aba = @stat.evaluate_aba([100.0, 100.1], [85.0, 85.1], [100.0, 100.1])
  let low_svg = @report.render_aba_distribution_svg("low_n", low_aba)
  assert_true(low_svg.contains("CI N/A (n&lt;3)"))
  let trks = @report.render_tracks_svg(eng.status().tracks)
  assert_true(trks.contains("pool"))
  let trks_dark = @report.render_tracks_svg(eng.status().tracks, theme="dark")
  assert_true(trks_dark.contains("fill=\"#111620\""))
  let md = @report.render_markdown_report(eng)
  assert_true(md.contains("VERIFIED (SHA-256 chain intact)"))
  assert_true(md.contains("h-pool-8"))
  let html = @report.render_html_report(eng)
  assert_true(html.contains("<!DOCTYPE html>"))
  assert_true(html.contains("Optimization Trajectory"))
  assert_true(html.contains("api_hot"))
  inspect(@report.fmt_fixed(12.3456, 2), content="12.35")
  inspect(@report.fmt_fixed(-0.004, 2), content="0.00")
  inspect(@report.fmt_signed_pct(0.18), content="+18.00%")
  inspect(@report.fmt_confidence_pct(0.95), content="95%")
  inspect(@report.fmt_confidence_pct(0.99), content="99%")
  inspect(@report.fmt_confidence_pct(0.98845), content="98.85%")
  // ABBA blocks SVG annotates baseline outlier and supports show_footer=false
  let abba_blks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 105.0, candidate_value: 14.0, },
    { block_id: 2, order: "BA", baseline_value: 106.0, candidate_value: 14.1, },
    { block_id: 3, order: "BA", baseline_value: 107.0, candidate_value: 14.0, },
    { block_id: 4, order: "AB", baseline_value: 108.0, candidate_value: 14.2, },
    { block_id: 5, order: "AB", baseline_value: 106.5, candidate_value: 14.1, },
    { block_id: 6, order: "BA", baseline_value: 107.2, candidate_value: 14.0, },
    { block_id: 7, order: "BA", baseline_value: 234.4, candidate_value: 16.9, },
    { block_id: 8, order: "AB", baseline_value: 106.8, candidate_value: 14.2, },
  ]
  let abba_res = @stat.evaluate_interleaved_blocks(abba_blks)
  let abba_svg = @report.render_abba_blocks_svg(
    "csv_parse",
    abba_res,
    abba_blks,
    theme="dark",
    show_title=false,
    show_footer=false,
  )
  assert_true(abba_svg.contains("#7 234.4ms outlier"))
  assert_true(!abba_svg.contains("Wilcoxon p="))
  // ABBA footer signed formatting must never emit "+-" for negative lower CI
  let neg_blks : Array[@stat.InterleavedBlock] = [
    { block_id: 1, order: "AB", baseline_value: 100.0, candidate_value: 103.0, },
    { block_id: 2, order: "BA", baseline_value: 100.0, candidate_value: 102.5, },
    { block_id: 3, order: "BA", baseline_value: 100.0, candidate_value: 104.0, },
    { block_id: 4, order: "AB", baseline_value: 100.0, candidate_value: 101.8, },
  ]
  let neg_res = @stat.evaluate_interleaved_blocks(neg_blks)
  let neg_svg = @report.render_abba_blocks_svg(
    "neg_case",
    neg_res,
    neg_blks,
    show_footer=true,
  )
  assert_true(!neg_svg.contains("+-"))
  // Trajectory clamps non-negative Y-axis at 0.0 and annotates accuracy_failed
  let abba_cfg : @engine.ExperimentConfig = {
    ..cfg,
    session_id: "rep-abba-01",
    goal_metric: Some(50.0),
    max_fix_attempts: 0,
    cases: [
      {
        case_id: "csv_parse",
        weight: 1.0,
        role: Primary,
        max_regression_ratio: 0.02,
      },
    ],
  }
  let aeng = @engine.ExperimentEngine::new(abba_cfg, timestamp_ms=10L)
  let _ = aeng.calibrate_baseline(
    "base-0",
    { "csv_parse": [104.0, 103.8, 104.2, 103.9, 104.1] },
    ["p95_ms"],
    timestamp_ms=20L,
  )
  let _ = aeng.propose(
    {
      hypothesis_id: "h-bug-fast",
      track: "pool",
      title: "Buggy fast shortcut",
      mechanism: "Skips records",
      target_metric: "p95_ms",
      cross_bottleneck_reason: None,
      params: { "workers": Integer(4L) },
      target_files: ["src/pool.mbt"],
      patch_content: "skip_odd()",
      falsification: {
        expected_direction: LowerIsBetter,
        min_expected_rel_gain: 0.05,
        falsify_if: "accuracy fails",
        guard_invariants: ["exact_stdout"],
      },
      expected_mechanism: None,
    },
    timestamp_ms=30L,
  )
  let _ = aeng.evaluate_abba(
    abba_blks,
    case_id="csv_parse",
    accuracy_status=@stat.AccuracyStatus::Failed,
    timestamp_ms=40L,
  )
  let a_traj = @report.render_trajectory_svg(aeng.status())
  assert_true(a_traj.contains("AccFail"))
  assert_true(!a_traj.contains(">-"))
  let a_md = @report.render_markdown_report(aeng)
  assert_true(a_md.contains("## Latest ABBA Interleaved Breakdown"))
  let a_html = @report.render_html_report(aeng)
  assert_true(a_html.contains("Latest ABBA Interleaved Breakdown"))
  assert_true(a_html.contains("badge-accuracy_failed"))
}
