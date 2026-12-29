///|
/// Pure MoonBit SVG chart rendering the optimization trajectory across trials,
/// highlighting baseline, running best frontier, optional goal threshold, and
/// color-coded verdict markers.
pub fn render_trajectory_svg(
  status : @engine.EngineStatus,
  width~ : Int32 = 760,
  height~ : Int32 = 320,
) -> String {
  let w = if width < 480 { 480 } else { width }
  let h = if height < 240 { 240 } else { height }
  let pad_l = 72.0
  let pad_r = 28.0
  let pad_t = 52.0
  let pad_b = 54.0
  let plot_w = w.to_double() - pad_l - pad_r
  let plot_h = h.to_double() - pad_t - pad_b
  // Gather evaluated points: index 0 is Baseline, followed by trials that produced a metric.
  let pts : Array[(Int32, Double, String, String)] = []
  if status.baseline_metric is Some(bm) {
    pts.push((0, bm, "baseline", "baseline"))
  }
  let mut step_idx = 0
  for t in status.trials {
    if t.weighted_metric is Some(m) {
      step_idx += 1
      pts.push((step_idx, m, t.verdict, t.hypothesis_id))
    }
  }
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"EvalLoop Optimization Trajectory\">\n",
  )
  sb.write_string(
    "  <rect x=\"0\" y=\"0\" width=\"\{w}\" height=\"\{h}\" rx=\"12\" fill=\"#0f172a\" stroke=\"#1e293b\" stroke-width=\"1.5\"/>\n",
  )
  let title_txt = escape_xml("Optimization Trajectory — \{status.title}")
  sb.write_string(
    "  <text x=\"20\" y=\"30\" fill=\"#f8fafc\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"15\" font-weight=\"700\">\{title_txt}</text>\n",
  )
  let gain_badge = match status.cumulative_rel_gain {
    Some(g) => "Net Gain: \{fmt_signed_pct(g)}"
    None => "Uncalibrated"
  }
  sb.write_string(
    "  <text x=\"\{w - 20}\" y=\"30\" text-anchor=\"end\" fill=\"#34d399\" font-family=\"ui-monospace,monospace\" font-size=\"13\" font-weight=\"600\">\{escape_xml(gain_badge)}</text>\n",
  )
  if pts.is_empty() {
    sb.write_string(
      "  <text x=\"\{w / 2}\" y=\"\{h / 2}\" text-anchor=\"middle\" fill=\"#94a3b8\" font-family=\"system-ui,sans-serif\" font-size=\"14\">No calibrated measurements recorded yet.</text>\n</svg>\n",
    )
    return sb.to_string()
  }
  // Compute Y bounds across points and optional goal metric.
  let mut y_min = pts[0].1
  let mut y_max = pts[0].1
  for p in pts {
    if p.1 < y_min {
      y_min = p.1
    }
    if p.1 > y_max {
      y_max = p.1
    }
  }
  if status.goal_metric is Some(gm) {
    if gm < y_min {
      y_min = gm
    }
    if gm > y_max {
      y_max = gm
    }
  }
  let span = Double::max(y_max - y_min, Double::max(y_max.abs() * 0.1, 1.0))
  let lo = y_min - span * 0.15
  let hi = y_max + span * 0.15
  let max_x = Double::max(pts[pts.length() - 1].0.to_double(), 1.0)
  let sx = (x : Int32) => pad_l + x.to_double() / max_x * plot_w
  let sy = (y : Double) => pad_t + (hi - y) / (hi - lo) * plot_h
  // Horizontal gridlines & Y labels
  for i in 0..<=4 {
    let frac = i.to_double() / 4.0
    let val = hi - frac * (hi - lo)
    let py = pad_t + frac * plot_h
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(py, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(py, 1)}\" stroke=\"#1e293b\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pad_l - 8.0, 1)}\" y=\"\{fmt_fixed(py + 4.0, 1)}\" text-anchor=\"end\" fill=\"#94a3b8\" font-family=\"ui-monospace,monospace\" font-size=\"11\">\{fmt_fixed(val, 2)}</text>\n",
    )
  }
  // Optional Goal line
  if status.goal_metric is Some(gm) {
    let gy = sy(gm)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(gy, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(gy, 1)}\" stroke=\"#38bdf8\" stroke-dasharray=\"6,4\" stroke-width=\"1.5\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pad_l + plot_w - 4.0, 1)}\" y=\"\{fmt_fixed(gy - 5.0, 1)}\" text-anchor=\"end\" fill=\"#38bdf8\" font-family=\"ui-monospace,monospace\" font-size=\"11\">Goal \{fmt_fixed(gm, 2)}</text>\n",
    )
  }
  // Build running-best polyline (tracks promoted updates)
  let best_poly : Array[String] = []
  let mut running_best = pts[0].1
  for p in pts {
    if p.2 == "promoted" {
      running_best = p.1
    }
    best_poly.push("\{fmt_fixed(sx(p.0), 1)},\{fmt_fixed(sy(running_best), 1)}")
  }
  sb.write_string(
    "  <polyline fill=\"none\" stroke=\"#10b981\" stroke-width=\"2.5\" points=\"\{best_poly.join(" ")}\"/>\n",
  )
  // Draw trial points with verdict colors and labels
  for p in pts {
    let px = sx(p.0)
    let py = sy(p.1)
    let color = if p.2 == "baseline" {
      "#38bdf8"
    } else if p.2 == "promoted" {
      "#10b981"
    } else if p.2 == "no_gain" {
      "#f59e0b"
    } else if p.2 == "regress" {
      "#ef4444"
    } else if p.2 == "drift_halt" {
      "#a855f7"
    } else {
      "#94a3b8"
    }
    let r = if p.2 == "promoted" || p.2 == "baseline" { "5.5" } else { "4.5" }
    sb.write_string(
      "  <circle cx=\"\{fmt_fixed(px, 1)}\" cy=\"\{fmt_fixed(py, 1)}\" r=\"\{r}\" fill=\"\{color}\" stroke=\"#0f172a\" stroke-width=\"1.5\"><title>\{escape_xml(p.3)}: \{fmt_fixed(p.1, 3)} (\{escape_xml(p.2)})</title></circle>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(px, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 18.0, 1)}\" text-anchor=\"middle\" fill=\"#64748b\" font-family=\"ui-monospace,monospace\" font-size=\"10\">#\{p.0}</text>\n",
    )
  }
  // Legend footer
  let ly = h - 14
  sb.write_string(
    "  <g font-family=\"system-ui,sans-serif\" font-size=\"11\" fill=\"#cbd5e1\">\n",
  )
  sb.write_string(
    "    <circle cx=\"80\" cy=\"\{ly - 4}\" r=\"4\" fill=\"#38bdf8\"/><text x=\"90\" y=\"\{ly}\">Baseline</text>\n",
  )
  sb.write_string(
    "    <circle cx=\"165\" cy=\"\{ly - 4}\" r=\"4\" fill=\"#10b981\"/><text x=\"175\" y=\"\{ly}\">Promoted</text>\n",
  )
  sb.write_string(
    "    <circle cx=\"255\" cy=\"\{ly - 4}\" r=\"4\" fill=\"#f59e0b\"/><text x=\"265\" y=\"\{ly}\">No Gain</text>\n",
  )
  sb.write_string(
    "    <circle cx=\"338\" cy=\"\{ly - 4}\" r=\"4\" fill=\"#ef4444\"/><text x=\"348\" y=\"\{ly}\">Regress</text>\n",
  )
  sb.write_string(
    "    <circle cx=\"420\" cy=\"\{ly - 4}\" r=\"4\" fill=\"#a855f7\"/><text x=\"430\" y=\"\{ly}\">Drift Halt</text>\n",
  )
  sb.write_string("  </g>\n</svg>\n")
  sb.to_string()
}
