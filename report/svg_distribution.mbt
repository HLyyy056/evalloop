///|
/// Pure MoonBit SVG box-whisker + consistent-MAD band chart comparing A1, B,
/// and A2 windows from an `@stat.AbaResult`.
pub fn render_aba_distribution_svg(
  case_id : String,
  aba : @stat.AbaResult,
  width~ : Int32 = 680,
  height~ : Int32 = 280,
) -> String {
  let w = if width < 460 { 460 } else { width }
  let h = if height < 220 { 220 } else { height }
  let pad_l = 74.0
  let pad_r = 26.0
  let pad_t = 50.0
  let pad_b = 58.0
  let plot_w = w.to_double() - pad_l - pad_r
  let plot_h = h.to_double() - pad_t - pad_b
  let groups : Array[(String, @stat.SampleSummary, String)] = [
    ("A1 (Pre Control)", aba.a1, "#38bdf8"),
    ("B (Candidate)", aba.b, "#10b981"),
    ("A2 (Post Control)", aba.a2, "#818cf8"),
  ]
  let mut y_min = Double::min(Double::min(aba.a1.min, aba.b.min), aba.a2.min)
  let mut y_max = Double::max(Double::max(aba.a1.max, aba.b.max), aba.a2.max)
  for g in groups {
    let s = g.1
    y_min = Double::min(y_min, s.median - s.consistent_mad)
    y_max = Double::max(y_max, s.median + s.consistent_mad)
  }
  let span = Double::max(y_max - y_min, Double::max(y_max.abs() * 0.08, 1.0))
  let lo = y_min - span * 0.15
  let hi = y_max + span * 0.15
  let sy = (y : Double) => pad_t + (hi - y) / (hi - lo) * plot_h
  let verdict_txt = match aba.verdict {
    Promote => "PROMOTE"
    NoGain => "NO GAIN"
    Regress => "REGRESS"
    DriftHalt => "DRIFT HALT"
  }
  let verdict_color = match aba.verdict {
    Promote => "#10b981"
    NoGain => "#f59e0b"
    Regress => "#ef4444"
    DriftHalt => "#a855f7"
  }
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"A-B-A Distribution\">\n",
  )
  sb.write_string(
    "  <rect x=\"0\" y=\"0\" width=\"\{w}\" height=\"\{h}\" rx=\"12\" fill=\"#0f172a\" stroke=\"#1e293b\" stroke-width=\"1.5\"/>\n",
  )
  sb.write_string(
    "  <text x=\"20\" y=\"29\" fill=\"#f8fafc\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"14\" font-weight=\"700\">A-B-A Window Distribution: \{escape_xml(case_id)}</text>\n",
  )
  sb.write_string(
    "  <text x=\"\{w - 20}\" y=\"29\" text-anchor=\"end\" fill=\"\{verdict_color}\" font-family=\"ui-monospace,monospace\" font-size=\"12\" font-weight=\"700\">\{verdict_txt} (\{fmt_signed_pct(aba.rel_gain)})</text>\n",
  )
  // Gridlines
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
  // Conservative baseline dashed reference line
  let base_y = sy(aba.conservative_baseline)
  sb.write_string(
    "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(base_y, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(base_y, 1)}\" stroke=\"#94a3b8\" stroke-dasharray=\"5,4\" stroke-width=\"1.2\"/>\n",
  )
  // Draw 3 box-whisker plots with MAD translucent bands
  let slot_w = plot_w / 3.0
  let box_w = 54.0
  for idx, g in groups {
    let (label, s, col) = g
    let cx = pad_l + (idx.to_double() + 0.5) * slot_w
    let y_mad_hi = sy(s.median + s.consistent_mad)
    let y_mad_lo = sy(s.median - s.consistent_mad)
    let mad_h = Double::max(y_mad_lo - y_mad_hi, 2.0)
    // MAD band
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(cx - box_w * 0.72, 1)}\" y=\"\{fmt_fixed(y_mad_hi, 1)}\" width=\"\{fmt_fixed(box_w * 1.44, 1)}\" height=\"\{fmt_fixed(mad_h, 1)}\" fill=\"\{col}\" fill-opacity=\"0.14\" rx=\"4\"/>\n",
    )
    // Min-Max whisker stem & caps
    let y_min_p = sy(s.min)
    let y_max_p = sy(s.max)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx, 1)}\" y1=\"\{fmt_fixed(y_max_p, 1)}\" x2=\"\{fmt_fixed(cx, 1)}\" y2=\"\{fmt_fixed(y_min_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - 14.0, 1)}\" y1=\"\{fmt_fixed(y_max_p, 1)}\" x2=\"\{fmt_fixed(cx + 14.0, 1)}\" y2=\"\{fmt_fixed(y_max_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - 14.0, 1)}\" y1=\"\{fmt_fixed(y_min_p, 1)}\" x2=\"\{fmt_fixed(cx + 14.0, 1)}\" y2=\"\{fmt_fixed(y_min_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    // IQR Box
    let y_q75 = sy(s.q75)
    let y_q25 = sy(s.q25)
    let iqr_h = Double::max(y_q25 - y_q75, 4.0)
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(cx - box_w / 2.0, 1)}\" y=\"\{fmt_fixed(y_q75, 1)}\" width=\"\{fmt_fixed(box_w, 1)}\" height=\"\{fmt_fixed(iqr_h, 1)}\" fill=\"\{col}\" fill-opacity=\"0.35\" stroke=\"\{col}\" stroke-width=\"2\" rx=\"4\"/>\n",
    )
    // Median bold line
    let y_med = sy(s.median)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - box_w / 2.0, 1)}\" y1=\"\{fmt_fixed(y_med, 1)}\" x2=\"\{fmt_fixed(cx + box_w / 2.0, 1)}\" y2=\"\{fmt_fixed(y_med, 1)}\" stroke=\"#f8fafc\" stroke-width=\"2.6\"/>\n",
    )
    // Axis label & median readout
    sb.write_string(
      "  <text x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 18.0, 1)}\" text-anchor=\"middle\" fill=\"#e2e8f0\" font-family=\"system-ui,sans-serif\" font-size=\"11\" font-weight=\"600\">\{escape_xml(label)}</text>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 33.0, 1)}\" text-anchor=\"middle\" fill=\"#94a3b8\" font-family=\"ui-monospace,monospace\" font-size=\"10\">med=\{fmt_fixed(s.median, 2)} MAD=\{fmt_fixed(s.consistent_mad, 2)}</text>\n",
    )
  }
  // Statistical telemetry footer
  let footer = "Drift: \{fmt_fixed(aba.drift_ratio * 100.0, 2)}% | Noise Floor: \{fmt_fixed(aba.noise_floor, 3)} | MWU p=\{fmt_fixed(aba.mann_whitney.p_value, 4)} | 95% CI [\{fmt_fixed(aba.bootstrap_diff.abs_gain.low, 2)}, \{fmt_fixed(aba.bootstrap_diff.abs_gain.high, 2)}]"
  sb.write_string(
    "  <text x=\"\{w / 2}\" y=\"\{h - 10}\" text-anchor=\"middle\" fill=\"#94a3b8\" font-family=\"ui-monospace,monospace\" font-size=\"10.5\">\{escape_xml(footer)}</text>\n",
  )
  sb.write_string("</svg>\n")
  sb.to_string()
}
