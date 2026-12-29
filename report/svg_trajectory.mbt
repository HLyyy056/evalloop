///|
/// Pure MoonBit SVG chart rendering the optimization trajectory across trials,
/// featuring generous axis breathing room, collision-free Goal capsule pills,
/// annotated data markers, and selectable `"light"` / `"dark"` visual themes.
pub fn render_trajectory_svg(
  status : @engine.EngineStatus,
  width~ : Int32 = 500,
  height~ : Int32 = 284,
  theme~ : String = "light",
) -> String {
  let pal = palette_for(theme)
  let w = if width < 460 { 460 } else { width }
  let h = if height < 250 { 250 } else { height }
  let pad_l = 64.0
  let pad_r = 26.0
  let pad_t = 54.0
  let pad_b = 66.0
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
    "  <rect x=\"0.5\" y=\"0.5\" width=\"\{fmt_fixed(w.to_double() - 1.0, 1)}\" height=\"\{fmt_fixed(h.to_double() - 1.0, 1)}\" rx=\"12\" fill=\"\{pal.bg}\"/>\n",
  )
  let raw_title = status.title
  let clipped_title = if raw_title.length() > 30 {
    raw_title[0:29].to_owned() + "…"
  } else {
    raw_title
  }
  let title_txt = escape_xml(clipped_title)
  sb.write_string(
    "  <text x=\"18\" y=\"33\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,BlinkMacSystemFont,sans-serif\" font-size=\"17\" font-weight=\"700\">\{title_txt}</text>\n",
  )
  let gain_badge = match status.cumulative_rel_gain {
    Some(g) => "Net \{fmt_signed_pct(g)}"
    None => "Uncalibrated"
  }
  let badge_w = 148.0
  let badge_x = w.to_double() - badge_w - 14.0
  sb.write_string(
    "  <rect x=\"\{fmt_fixed(badge_x, 1)}\" y=\"12\" width=\"\{fmt_fixed(badge_w, 1)}\" height=\"28\" rx=\"6\" fill=\"\{pal.good_soft}\" fill-opacity=\"0.14\" stroke=\"\{pal.good}\" stroke-opacity=\"0.42\" stroke-width=\"1\"/>\n",
  )
  sb.write_string(
    "  <text x=\"\{fmt_fixed(badge_x + badge_w / 2.0, 1)}\" y=\"31\" text-anchor=\"middle\" fill=\"\{pal.good}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"15\" font-weight=\"700\">\{escape_xml(gain_badge)}</text>\n",
  )
  if pts.is_empty() {
    sb.write_string(
      "  <text x=\"\{w / 2}\" y=\"\{h / 2}\" text-anchor=\"middle\" fill=\"\{pal.axis}\" font-family=\"system-ui,sans-serif\" font-size=\"13.5\">No calibrated measurements recorded yet.</text>\n</svg>\n",
    )
    return sb.to_string()
  }
  // Compute Y bounds with generous 24% vertical breathing room so points never clip.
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
  let span = Double::max(y_max - y_min, Double::max(y_max.abs() * 0.12, 2.0))
  let lo = if y_min >= 0.0 {
    Double::max(0.0, y_min - span * 0.24)
  } else {
    y_min - span * 0.24
  }
  let hi = y_max + span * 0.24
  let x_inset = 24.0
  let inner_w = Double::max(plot_w - x_inset * 2.0, 40.0)
  let max_x = Double::max(pts[pts.length() - 1].0.to_double(), 1.0)
  let sx = (x : Int32) => {
    if pts.length() == 1 {
      pad_l + plot_w / 2.0
    } else {
      pad_l + x_inset + x.to_double() / max_x * inner_w
    }
  }
  let sy = (y : Double) => pad_t + (hi - y) / (hi - lo) * plot_h
  // Plot surface backdrop
  sb.write_string(
    "  <rect x=\"\{fmt_fixed(pad_l, 1)}\" y=\"\{fmt_fixed(pad_t, 1)}\" width=\"\{fmt_fixed(plot_w, 1)}\" height=\"\{fmt_fixed(plot_h, 1)}\" rx=\"8\" fill=\"\{pal.surface}\" fill-opacity=\"0.6\"/>\n",
  )
  // Horizontal gridlines & Y labels
  for i in 0..<=4 {
    let frac = i.to_double() / 4.0
    let val = hi - frac * (hi - lo)
    let py = pad_t + frac * plot_h
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(py, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(py, 1)}\" stroke=\"\{pal.grid}\" stroke-width=\"1\" stroke-dasharray=\"\{if i == 4 { "" } else { "3,4" }}\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pad_l - 8.0, 1)}\" y=\"\{fmt_fixed(py + 5.0, 1)}\" text-anchor=\"end\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"16\">\{fmt_fixed(val, 1)}</text>\n",
    )
  }
  // Optional Goal line with collision-aware capsule badge
  let mut goal_y_opt : Double? = None
  if status.goal_metric is Some(gm) {
    let gy = sy(gm)
    goal_y_opt = Some(gy)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(gy, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(gy, 1)}\" stroke=\"\{pal.primary}\" stroke-dasharray=\"6,4\" stroke-width=\"1.6\"/>\n",
    )
    let last_pt = pts[pts.length() - 1]
    let last_py = sy(last_pt.1)
    let pill_w = 116.0
    let pill_h = 24.0
    // Place Goal pill on the left side whenever the rightmost data point or its
    // callout sits within 48px of the Goal line, preventing any label overlap.
    let near_right = (last_py - gy).abs() < 48.0
    let pill_x = if near_right {
      pad_l + 10.0
    } else {
      pad_l + plot_w - pill_w - 8.0
    }
    let pill_y = if gy - pill_h - 4.0 >= pad_t + 2.0 {
      gy - pill_h - 4.0
    } else {
      gy + 5.0
    }
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(pill_x, 1)}\" y=\"\{fmt_fixed(pill_y, 1)}\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"\{fmt_fixed(pill_h, 1)}\" rx=\"12\" fill=\"\{pal.pill_bg}\" fill-opacity=\"0.94\" stroke=\"\{pal.pill_stroke}\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pill_x + pill_w / 2.0, 1)}\" y=\"\{fmt_fixed(pill_y + 16.5, 1)}\" text-anchor=\"middle\" fill=\"\{pal.pill_text}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"15\" font-weight=\"700\">Goal \{fmt_fixed(gm, 1)}</text>\n",
    )
  }
  // Build running-best frontier polyline & subtle area polygon
  let best_poly : Array[String] = []
  let mut running_best = pts[0].1
  for p in pts {
    if p.2 == "promoted" {
      running_best = p.1
    }
    best_poly.push("\{fmt_fixed(sx(p.0), 1)},\{fmt_fixed(sy(running_best), 1)}")
  }
  if pts.length() > 1 {
    let area_pts = best_poly.copy()
    let last_x = sx(pts[pts.length() - 1].0)
    let first_x = sx(pts[0].0)
    let base_y = pad_t + plot_h
    area_pts.push("\{fmt_fixed(last_x, 1)},\{fmt_fixed(base_y, 1)}")
    area_pts.push("\{fmt_fixed(first_x, 1)},\{fmt_fixed(base_y, 1)}")
    sb.write_string(
      "  <polygon fill=\"\{pal.good_soft}\" fill-opacity=\"0.09\" points=\"\{area_pts.join(" ")}\"/>\n",
    )
    sb.write_string(
      "  <polyline fill=\"none\" stroke=\"\{pal.good}\" stroke-width=\"2.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\" points=\"\{best_poly.join(" ")}\"/>\n",
    )
  }
  // Draw trial points with clean, non-overlapping annotations
  let mut running_ref = pts[0].1
  for p in pts {
    let px = sx(p.0)
    let py = sy(p.1)
    if p.2 == "promoted" {
      running_ref = p.1
    }
    let color = if p.2 == "baseline" {
      pal.primary
    } else if p.2 == "promoted" {
      pal.good
    } else if p.2 == "no_gain" || p.2 == "insufficient_evidence" {
      pal.warn
    } else if p.2 == "regress" ||
      p.2 == "accuracy_failed" ||
      p.2 == "falsified" ||
      p.2 == "unverified_accuracy" {
      pal.bad
    } else if p.2 == "drift_halt" {
      pal.purple
    } else {
      pal.muted
    }
    let r = if p.2 == "promoted" || p.2 == "baseline" { "6" } else { "5" }
    // Dashed connector to running best for reverted points so variance is visually obvious
    if p.2 != "baseline" && p.2 != "promoted" {
      let ry = sy(running_ref)
      if (ry - py).abs() > 8.0 {
        sb.write_string(
          "  <line x1=\"\{fmt_fixed(px, 1)}\" y1=\"\{fmt_fixed(py, 1)}\" x2=\"\{fmt_fixed(px, 1)}\" y2=\"\{fmt_fixed(ry, 1)}\" stroke=\"\{color}\" stroke-opacity=\"0.4\" stroke-dasharray=\"2,3\" stroke-width=\"1.2\"/>\n",
        )
      }
    }
    sb.write_string(
      "  <circle cx=\"\{fmt_fixed(px, 1)}\" cy=\"\{fmt_fixed(py, 1)}\" r=\"\{r}\" fill=\"\{color}\" stroke=\"\{pal.point_ring}\" stroke-width=\"2\"><title>\{escape_xml(p.3)}: \{fmt_fixed(p.1, 3)} (\{escape_xml(p.2)})</title></circle>\n",
    )
    // Short readable value/verdict callout above or below dot (avoiding Goal line & top/bottom bounds)
    let short_lbl = if p.2 == "baseline" || p.2 == "promoted" {
      fmt_fixed(p.1, 1)
    } else if p.2 == "no_gain" {
      "NoGain"
    } else if p.2 == "regress" {
      "Regress"
    } else if p.2 == "accuracy_failed" {
      "AccFail"
    } else if p.2 == "falsified" {
      "Falsified"
    } else if p.2 == "unverified_accuracy" {
      "Unverified"
    } else if p.2 == "drift_halt" {
      "Drift"
    } else {
      ""
    }
    if !short_lbl.is_empty() {
      let mut place_above = p.2 == "baseline" || p.2 == "promoted"
      if place_above && py - 14.0 < pad_t + 10.0 {
        place_above = false
      }
      if !place_above && py + 20.0 > pad_t + plot_h - 4.0 {
        place_above = true
      }
      if goal_y_opt is Some(gy) {
        let cand_y = if place_above { py - 12.0 } else { py + 17.0 }
        if (cand_y - gy).abs() < 11.0 {
          place_above = !place_above
        }
      }
      let lbl_y = if place_above { py - 11.5 } else { py + 18.0 }
      sb.write_string(
        "  <text x=\"\{fmt_fixed(px, 1)}\" y=\"\{fmt_fixed(lbl_y, 1)}\" text-anchor=\"middle\" fill=\"\{color}\" paint-order=\"stroke\" stroke=\"\{pal.bg}\" stroke-width=\"3.5\" stroke-linejoin=\"round\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"16\" font-weight=\"700\">\{short_lbl}</text>\n",
      )
    }
    let x_lbl = if p.0 == 0 { "Base" } else { "#\{p.0}" }
    sb.write_string(
      "  <text x=\"\{fmt_fixed(px, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 23.0, 1)}\" text-anchor=\"middle\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"16\">\{x_lbl}</text>\n",
    )
  }
  // Centered Legend footer
  let ly = h - 10
  sb.write_string(
    "  <g font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"15.5\" fill=\"\{pal.subtext}\">\n",
  )
  let items : Array[(String, String)] = [
    (pal.primary, "Base"),
    (pal.good, "Win"),
    (pal.warn, "NoGain"),
    (pal.bad, "Regress"),
    (pal.purple, "Drift"),
  ]
  let spacing = (w - 44) / 5
  let start_x = 30
  for i, it in items {
    let lx = start_x + i * spacing
    sb.write_string(
      "    <circle cx=\"\{lx}\" cy=\"\{ly - 4}\" r=\"4.5\" fill=\"\{it.0}\"/><text x=\"\{lx + 10}\" y=\"\{ly}\">\{it.1}</text>\n",
    )
  }
  sb.write_string("  </g>\n</svg>\n")
  sb.to_string()
}
