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
  assert_true(traj.contains("fill=\"#ffffff\""))
  assert_true(traj.contains("Goal 75.0"))
  assert_true(traj.contains("</svg>"))
  let traj_dark = @report.render_trajectory_svg(eng.status(), theme="dark")
  assert_true(traj_dark.contains("fill=\"#0f172a\""))
  let dist = @report.render_aba_distribution_svg("api_hot", res.cases[0].aba)
  assert_true(dist.contains("A-B-A Window Distribution: api_hot"))
  assert_true(dist.contains("PROMOTE"))
  let dist_dark = @report.render_aba_distribution_svg(
    "api_hot",
    res.cases[0].aba,
    theme="dark",
  )
  assert_true(dist_dark.contains("fill=\"#0f172a\""))
  let trks = @report.render_tracks_svg(eng.status().tracks)
  assert_true(trks.contains("pool"))
  let trks_dark = @report.render_tracks_svg(eng.status().tracks, theme="dark")
  assert_true(trks_dark.contains("fill=\"#0f172a\""))
  let md = @report.render_markdown_report(eng)
  assert_true(md.contains("VERIFIED (SHA-256 chain intact)"))
  assert_true(md.contains("h-pool-8"))
  let html = @report.render_html_report(eng)
  assert_true(html.contains("<!DOCTYPE html>"))
  assert_true(html.contains("Optimization Trajectory"))
  assert_true(html.contains("A-B-A Window Distribution"))
  inspect(@report.fmt_fixed(12.3456, 2), content="12.35")
  inspect(@report.fmt_fixed(-0.004, 2), content="0.00")
  inspect(@report.fmt_signed_pct(0.18), content="+18.00%")
}
