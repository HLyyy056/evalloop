///|
/// Pure MoonBit SVG chart rendering the optimization trajectory across trials,
/// featuring generous axis breathing room, collision-free Goal capsule pills,
/// annotated data markers, and selectable `"light"` / `"dark"` visual themes.
pub fn render_trajectory_svg(
  status : @engine.EngineStatus,
  width~ : Int32 = 500,
  height~ : Int32 = 284,
  theme~ : String = "light",
  show_title~ : Bool = true,
) -> String {
  let pal = palette_for(theme)
  let w = if width < 460 { 460 } else { width }
  let raw_h = if !show_title && height == 284 { 252 } else { height }
  let h = if raw_h < 220 { 220 } else { raw_h }
  let pad_l = 64.0
  let pad_r = 26.0
  let pad_t = if show_title { 54.0 } else { 20.0 }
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
  if show_title {
    let raw_title = status.title
    let title_font = if raw_title.length() > 36 {
      "13"
    } else if raw_title.length() > 28 {
      "14.5"
    } else {
      "16.5"
    }
    let clipped_title = if raw_title.length() > 44 {
      raw_title[0:43].to_owned() + "…"
    } else {
      raw_title
    }
    let title_txt = escape_xml(clipped_title)
    sb.write_string(
      "  <text x=\"18\" y=\"31\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,BlinkMacSystemFont,sans-serif\" font-size=\"\{title_font}\" font-weight=\"700\">\{title_txt}</text>\n",
    )
    let gain_badge = match status.cumulative_rel_gain {
      Some(g) => "Net \{fmt_signed_pct(g)}"
      None => "Uncalibrated"
    }
    let badge_w = 132.0
    let badge_x = w.to_double() - badge_w - 14.0
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(badge_x, 1)}\" y=\"12\" width=\"\{fmt_fixed(badge_w, 1)}\" height=\"28\" rx=\"6\" fill=\"\{pal.good_soft}\" fill-opacity=\"0.14\" stroke=\"\{pal.good}\" stroke-opacity=\"0.42\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(badge_x + badge_w / 2.0, 1)}\" y=\"31\" text-anchor=\"middle\" fill=\"\{pal.good}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14\" font-weight=\"700\">\{escape_xml(gain_badge)}</text>\n",
    )
  }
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
  // Optional Goal dashed line (drawn behind curve; collision-free capsule pill drawn after curve!)
  let mut goal_y_opt : Double? = None
  if status.goal_metric is Some(gm) {
    let gy = sy(gm)
    goal_y_opt = Some(gy)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(gy, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(gy, 1)}\" stroke=\"\{pal.primary}\" stroke-dasharray=\"6,4\" stroke-width=\"1.6\"/>\n",
    )
  }
  // Build running-best frontier polyline & subtle area polygon
  let best_poly : Array[String] = []
  let best_coords : Array[(Double, Double)] = []
  let mut running_best = pts[0].1
  for p in pts {
    if p.2 == "promoted" {
      running_best = p.1
    }
    let bx = sx(p.0)
    let by = sy(running_best)
    best_coords.push((bx, by))
    best_poly.push("\{fmt_fixed(bx, 1)},\{fmt_fixed(by, 1)}")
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
  // Collision-aware Goal capsule badge placed where the frontier polyline and points do not pass
  if status.goal_metric is Some(gm) && goal_y_opt is Some(gy) {
    let pill_w = 116.0
    let pill_h = 24.0
    let x_left = pad_l + 10.0
    let x_right = pad_l + plot_w - pill_w - 8.0
    let y_above = gy - pill_h - 5.0
    let y_below = gy + 5.0
    let candidates : Array[(Double, Double)] = [
      (x_left, y_below),
      (x_left, y_above),
      (x_right, y_above),
      (x_right, y_below),
    ]
    let score_slot = (rx : Double, ry : Double) => {
      let mut pen = 0.0
      if ry < pad_t + 2.0 || ry + pill_h > pad_t + plot_h - 2.0 {
        pen += 1000.0
      }
      // Penalize any frontier polyline segment crossing the pill box (sampled along segment)
      for idx in 0..<(best_coords.length() - 1) {
        let (x0, y0) = best_coords[idx]
        let (x1, y1) = best_coords[idx + 1]
        for s in 0..<=16 {
          let t = s.to_double() / 16.0
          let px = x0 + (x1 - x0) * t
          let py = y0 + (y1 - y0) * t
          if px >= rx - 6.0 &&
            px <= rx + pill_w + 6.0 &&
            py >= ry - 6.0 &&
            py <= ry + pill_h + 6.0 {
            pen += 20.0
          }
        }
      }
      // Penalize proximity to plotted data points & their labels
      for p in pts {
        let px = sx(p.0)
        let py = sy(p.1)
        if px >= rx - 22.0 &&
          px <= rx + pill_w + 22.0 &&
          py >= ry - 22.0 &&
          py <= ry + pill_h + 22.0 {
          pen += 60.0
        }
      }
      pen
    }
    let mut best_x = x_left
    let mut best_y = if y_below + pill_h <= pad_t + plot_h - 2.0 {
      y_below
    } else {
      y_above
    }
    let mut best_pen = 1.0e9
    for cand in candidates {
      let sc = score_slot(cand.0, cand.1)
      if sc < best_pen {
        best_pen = sc
        best_x = cand.0
        best_y = cand.1
      }
    }
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(best_x, 1)}\" y=\"\{fmt_fixed(best_y, 1)}\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"\{fmt_fixed(pill_h, 1)}\" rx=\"12\" fill=\"\{pal.pill_bg}\" fill-opacity=\"0.98\" stroke=\"\{pal.pill_stroke}\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(best_x + pill_w / 2.0, 1)}\" y=\"\{fmt_fixed(best_y + 16.5, 1)}\" text-anchor=\"middle\" fill=\"\{pal.pill_text}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"15\" font-weight=\"700\">Goal \{fmt_fixed(gm, 1)}</text>\n",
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
      p.2 == "unverified_accuracy" ||
      p.2 == "holdout_rejected" ||
      p.2 == "mechanism_mismatch" {
      pal.bad
    } else if p.2 == "drift_halt" || p.2 == "environment_drift" {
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
    } else if p.2 == "holdout_rejected" {
      "Holdout"
    } else if p.2 == "mechanism_mismatch" {
      "MechFail"
    } else if p.2 == "environment_drift" {
      "EnvDrift"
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
