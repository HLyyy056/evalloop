///|
/// Pure MoonBit SVG box-whisker + consistent-MAD band + raw sample strip-dot
/// chart comparing A1, B, and A2 windows from an `@stat.AbaResult`.
///
/// Features:
/// - Candidate B color reflects actual verdict (`Promote` green, `Regress`
///   coral red, `NoGain`/`InsufficientEvidence` amber, `DriftHalt` violet).
/// - Optional `max_regression_ratio` renders a prominent red dashed guardrail
///   limit line so regressions breaching the limit are unmistakable.
/// - Optional raw sample arrays (`samples_a1/b/a2`) overlay deterministic
///   strip dots so low-variance windows never collapse visually into flat lines.
/// - `InsufficientEvidence` displays `CI: N/A (n < 3)` instead of a zero-width CI.
pub fn render_aba_distribution_svg(
  case_id : String,
  aba : @stat.AbaResult,
  width~ : Int32 = 460,
  height~ : Int32 = 286,
  theme~ : String = "light",
  direction~ : @stat.MetricDirection = LowerIsBetter,
  max_regression_ratio? : Double,
  samples_a1? : Array[Double],
  samples_b? : Array[Double],
  samples_a2? : Array[Double],
  show_title~ : Bool = true,
) -> String {
  let pal = palette_for(theme)
  let w = if width < 440 { 440 } else { width }
  let raw_h = if !show_title && height == 286 { 236 } else { height }
  let h = if raw_h < 220 { 220 } else { raw_h }
  let pad_l = 64.0
  let pad_r = 18.0
  let pad_t = if show_title { 54.0 } else { 14.0 }
  let pad_b = 74.0
  let plot_w = w.to_double() - pad_l - pad_r
  let plot_h = h.to_double() - pad_t - pad_b
  let b_color = match aba.verdict {
    Promote => pal.good
    Regress => pal.bad
    DriftHalt => pal.purple
    NoGain | InsufficientEvidence => pal.warn
  }
  let groups : Array[(String, @stat.SampleSummary, String, Array[Double]?)] = [
    ("A1 Control", aba.a1, pal.primary, samples_a1),
    ("B Candidate", aba.b, b_color, samples_b),
    ("A2 Control", aba.a2, pal.purple, samples_a2),
  ]
  let mut y_min = Double::min(Double::min(aba.a1.min, aba.b.min), aba.a2.min)
  let mut y_max = Double::max(Double::max(aba.a1.max, aba.b.max), aba.a2.max)
  for g in groups {
    let s = g.1
    y_min = Double::min(y_min, s.median - s.consistent_mad)
    y_max = Double::max(y_max, s.median + s.consistent_mad)
  }
  // Optional regression threshold line (e.g., 40.80 ms for +2.0% Guard limit)
  let reg_thresh_opt : (Double, Double)? = match max_regression_ratio {
    Some(lim) if lim > 0.0 => {
      let thr = match direction {
        LowerIsBetter => aba.conservative_baseline * (1.0 + lim)
        HigherIsBetter => aba.conservative_baseline * (1.0 - lim)
      }
      y_min = Double::min(y_min, thr)
      y_max = Double::max(y_max, thr)
      Some((thr, lim))
    }
    _ => None
  }
  let span = Double::max(y_max - y_min, Double::max(y_max.abs() * 0.06, 0.8))
  let lo = if y_min >= 0.0 {
    Double::max(0.0, y_min - span * 0.24)
  } else {
    y_min - span * 0.24
  }
  let hi = y_max + span * 0.24
  let sy = (y : Double) => pad_t + (hi - y) / (hi - lo) * plot_h
  let verdict_txt = match aba.verdict {
    Promote => "PASS"
    NoGain => "NO GAIN"
    Regress => "REGRESSION"
    DriftHalt => "DRIFT"
    InsufficientEvidence => "LOW N"
  }
  let verdict_color = b_color
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"A-B-A Distribution\">\n",
  )
  sb.write_string(
    "  <rect x=\"0.5\" y=\"0.5\" width=\"\{fmt_fixed(w.to_double() - 1.0, 1)}\" height=\"\{fmt_fixed(h.to_double() - 1.0, 1)}\" rx=\"12\" fill=\"\{pal.bg}\"/>\n",
  )
  if show_title {
    let clipped_id = if case_id.length() > 20 {
      case_id[0:19].to_owned() + "…"
    } else {
      case_id
    }
    sb.write_string(
      "  <text x=\"16\" y=\"33\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"16.5\" font-weight=\"700\">\{escape_xml(clipped_id)}</text>\n",
    )
    let pill_lbl = "\{verdict_txt} \{fmt_signed_pct(aba.rel_gain)}"
    let pill_w = 184.0
    let pill_x = w.to_double() - pill_w - 14.0
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(pill_x, 1)}\" y=\"12\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"28\" rx=\"6\" fill=\"\{verdict_color}\" fill-opacity=\"0.14\" stroke=\"\{verdict_color}\" stroke-opacity=\"0.45\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pill_x + pill_w / 2.0, 1)}\" y=\"31\" text-anchor=\"middle\" fill=\"\{verdict_color}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14.5\" font-weight=\"700\">\{escape_xml(pill_lbl)}</text>\n",
    )
  }
  sb.write_string(
    "  <rect x=\"\{fmt_fixed(pad_l, 1)}\" y=\"\{fmt_fixed(pad_t, 1)}\" width=\"\{fmt_fixed(plot_w, 1)}\" height=\"\{fmt_fixed(plot_h, 1)}\" rx=\"8\" fill=\"\{pal.surface}\" fill-opacity=\"0.7\"/>\n",
  )
  // Gridlines & Y ticks
  for i in 0..<=4 {
    let frac = i.to_double() / 4.0
    let val = hi - frac * (hi - lo)
    let py = pad_t + frac * plot_h
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(py, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(py, 1)}\" stroke=\"\{pal.grid}\" stroke-width=\"1\" stroke-dasharray=\"\{if i == 4 { "" } else { "3,4" }}\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pad_l - 8.0, 1)}\" y=\"\{fmt_fixed(py + 5.0, 1)}\" text-anchor=\"end\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"15\">\{fmt_fixed(val, 1)}</text>\n",
    )
  }
  // Conservative baseline dashed reference line
  let base_y = sy(aba.conservative_baseline)
  sb.write_string(
    "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(base_y, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(base_y, 1)}\" stroke=\"\{pal.axis}\" stroke-opacity=\"0.65\" stroke-dasharray=\"4,4\" stroke-width=\"1.2\"/>\n",
  )
  // Optional Guard/Boundary red regression threshold dashed line
  if reg_thresh_opt is Some((thr, lim)) {
    let ty = sy(thr)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(ty, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(ty, 1)}\" stroke=\"\{pal.bad}\" stroke-dasharray=\"6,4\" stroke-width=\"1.9\"/>\n",
    )
    let thr_lbl = "Limit \{fmt_fixed(thr, 2)} (\{fmt_fixed(lim * 100.0, 1)}%)"
    let tw = 176.0
    let tx = pad_l + plot_w - tw - 6.0
    let b_med_y = sy(aba.b.median)
    // Avoid overlapping candidate B's median callout
    let place_below = (b_med_y - ty).abs() < 28.0 && b_med_y < ty
    let ty_pill = if place_below {
      Double::min(ty + 4.0, pad_t + plot_h - 26.0)
    } else if ty - 26.0 >= pad_t + 2.0 {
      ty - 26.0
    } else {
      ty + 4.0
    }
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(tx, 1)}\" y=\"\{fmt_fixed(ty_pill, 1)}\" width=\"\{fmt_fixed(tw, 1)}\" height=\"24\" rx=\"5\" fill=\"\{pal.bg}\" fill-opacity=\"0.94\" stroke=\"\{pal.bad}\" stroke-opacity=\"0.78\" stroke-width=\"1.2\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(tx + tw / 2.0, 1)}\" y=\"\{fmt_fixed(ty_pill + 16.5, 1)}\" text-anchor=\"middle\" fill=\"\{pal.bad}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14.5\" font-weight=\"700\">\{escape_xml(thr_lbl)}</text>\n",
    )
  }
  // Draw 3 box-whisker plots with MAD translucent bands + strip dots
  let slot_w = plot_w / 3.0
  let box_w = 54.0
  for idx, g in groups {
    let (label, s, col, raw_opt) = g
    let cx = pad_l + (idx.to_double() + 0.5) * slot_w
    let y_mad_hi = sy(s.median + s.consistent_mad)
    let y_mad_lo = sy(s.median - s.consistent_mad)
    let mad_h = Double::max(y_mad_lo - y_mad_hi, 4.0)
    // Consistent MAD translucent band
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(cx - box_w * 0.72, 1)}\" y=\"\{fmt_fixed(y_mad_hi, 1)}\" width=\"\{fmt_fixed(box_w * 1.44, 1)}\" height=\"\{fmt_fixed(mad_h, 1)}\" fill=\"\{col}\" fill-opacity=\"0.12\" rx=\"6\"/>\n",
    )
    // Min-Max whisker stem & caps
    let y_min_p = sy(s.min)
    let y_max_p = sy(s.max)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx, 1)}\" y1=\"\{fmt_fixed(y_max_p, 1)}\" x2=\"\{fmt_fixed(cx, 1)}\" y2=\"\{fmt_fixed(y_min_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - 13.0, 1)}\" y1=\"\{fmt_fixed(y_max_p, 1)}\" x2=\"\{fmt_fixed(cx + 13.0, 1)}\" y2=\"\{fmt_fixed(y_max_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - 13.0, 1)}\" y1=\"\{fmt_fixed(y_min_p, 1)}\" x2=\"\{fmt_fixed(cx + 13.0, 1)}\" y2=\"\{fmt_fixed(y_min_p, 1)}\" stroke=\"\{col}\" stroke-width=\"1.8\"/>\n",
    )
    // IQR Box (minimum 9px visual height so low-variance windows stay clear)
    let y_q75 = sy(s.q75)
    let y_q25 = sy(s.q25)
    let raw_iqr_h = y_q25 - y_q75
    let (box_y, box_h) = if raw_iqr_h < 9.0 {
      (sy(s.median) - 4.5, 9.0)
    } else {
      (y_q75, raw_iqr_h)
    }
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(cx - box_w / 2.0, 1)}\" y=\"\{fmt_fixed(box_y, 1)}\" width=\"\{fmt_fixed(box_w, 1)}\" height=\"\{fmt_fixed(box_h, 1)}\" fill=\"\{col}\" fill-opacity=\"0.24\" stroke=\"\{col}\" stroke-width=\"2\" rx=\"5\"/>\n",
    )
    // Median bold line
    let y_med = sy(s.median)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx - box_w / 2.0, 1)}\" y1=\"\{fmt_fixed(y_med, 1)}\" x2=\"\{fmt_fixed(cx + box_w / 2.0, 1)}\" y2=\"\{fmt_fixed(y_med, 1)}\" stroke=\"\{pal.median_line}\" stroke-width=\"2.6\"/>\n",
    )
    // Raw sample strip dots (deterministically fanned horizontally)
    if raw_opt is Some(arr) && !arr.is_empty() {
      let n_dots = arr.length()
      for k, v in arr {
        let frac_x = if n_dots == 1 {
          0.0
        } else {
          k.to_double() / (n_dots - 1).to_double() - 0.5
        }
        let dx = cx + frac_x * (box_w * 0.72)
        let dy = sy(v)
        sb.write_string(
          "  <circle cx=\"\{fmt_fixed(dx, 1)}\" cy=\"\{fmt_fixed(dy, 1)}\" r=\"3.4\" fill=\"\{col}\" stroke=\"\{pal.point_ring}\" stroke-width=\"1.2\"><title>\{escape_xml(label)} #\{k + 1}: \{fmt_fixed(v, 3)}</title></circle>\n",
        )
      }
    }
    // Axis label & median readout (readable >= 11px on 390px mobile)
    sb.write_string(
      "  <text x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 23.0, 1)}\" text-anchor=\"middle\" fill=\"\{pal.title}\" font-family=\"system-ui,sans-serif\" font-size=\"15\" font-weight=\"600\">\{escape_xml(label)}</text>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 43.0, 1)}\" text-anchor=\"middle\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14.5\">\{fmt_fixed(s.median, 1)} ±\{fmt_fixed(s.consistent_mad, 2)}</text>\n",
    )
  }
  // Statistical telemetry footer (explicitly prints N/A CI when n < 3!)
  let ci_lbl = fmt_confidence_pct(aba.bootstrap_diff.abs_gain.confidence)
  let ci_part = if aba.verdict is InsufficientEvidence {
    "CI N/A (n<3)"
  } else {
    "\{ci_lbl} CI [\{fmt_fixed(aba.bootstrap_diff.abs_gain.low, 2)}, \{fmt_fixed(aba.bootstrap_diff.abs_gain.high, 2)}]"
  }
  let footer = "Drift \{fmt_fixed(aba.drift_ratio * 100.0, 1)}% · p=\{fmt_fixed(aba.mann_whitney.effective_p_value, 4)} · \{ci_part}"
  sb.write_string(
    "  <text x=\"\{w / 2}\" y=\"\{h - 9}\" text-anchor=\"middle\" fill=\"\{pal.subtext}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14.5\">\{escape_xml(footer)}</text>\n",
  )
  sb.write_string("</svg>\n")
  sb.to_string()
}

///|
/// Pure MoonBit SVG chart visualizing counterbalanced paired `ABBA` blocks
/// (e.g., 10 live Native CPU blocks from `exec-aba --order abba`).
/// Renders each block's paired Baseline vs Candidate reading, `AB`/`BA` order
/// tags, median lines, Wilcoxon p-value, and accuracy/SHA-256 status.
pub fn render_abba_blocks_svg(
  case_id : String,
  abba : @stat.InterleavedResult,
  blocks : Array[@stat.InterleavedBlock],
  accuracy_passed~ : Bool = true,
  width~ : Int32 = 580,
  height~ : Int32 = 228,
  theme~ : String = "light",
  show_title~ : Bool = true,
  show_footer~ : Bool = true,
) -> String {
  let pal = palette_for(theme)
  let w = if width < 480 { 480 } else { width }
  let raw_h = if !show_title && !show_footer && height == 228 {
    196
  } else if !show_title && height == 228 {
    200
  } else {
    height
  }
  let h = if raw_h < 186 { 186 } else { raw_h }
  let pad_l = 64.0
  let pad_r = 20.0
  let pad_t = if show_title { 50.0 } else { 14.0 }
  let pad_b = if show_footer { 64.0 } else { 44.0 }
  let plot_w = w.to_double() - pad_l - pad_r
  let plot_h = h.to_double() - pad_t - pad_b
  let cand_col = if !accuracy_passed {
    pal.bad
  } else {
    match abba.verdict {
      Promote => pal.good
      Regress => pal.bad
      DriftHalt => pal.purple
      NoGain | InsufficientEvidence => pal.warn
    }
  }
  let mut y_min = Double::min(abba.baseline_median, abba.candidate_median)
  let mut y_max = Double::max(abba.baseline_median, abba.candidate_median)
  for blk in blocks {
    y_min = Double::min(
      y_min,
      Double::min(blk.baseline_value, blk.candidate_value),
    )
    y_max = Double::max(
      y_max,
      Double::max(blk.baseline_value, blk.candidate_value),
    )
  }
  let span = Double::max(y_max - y_min, Double::max(y_max.abs() * 0.12, 2.0))
  let lo = Double::max(0.0, y_min - span * 0.18)
  let hi = y_max + span * 0.22
  let sy = (y : Double) => {
    pad_t + (hi - y) / Double::max(hi - lo, 1.0e-9) * plot_h
  }
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"ABBA Paired Blocks\">\n",
  )
  sb.write_string(
    "  <rect x=\"0.5\" y=\"0.5\" width=\"\{fmt_fixed(w.to_double() - 1.0, 1)}\" height=\"\{fmt_fixed(h.to_double() - 1.0, 1)}\" rx=\"12\" fill=\"\{pal.bg}\"/>\n",
  )
  if show_title {
    let badge_lbl = if !accuracy_passed {
      "SHA-256 FAIL"
    } else {
      match abba.verdict {
        Promote => "PASS \{fmt_signed_pct(abba.rel_gain)}"
        NoGain => "NO GAIN \{fmt_signed_pct(abba.rel_gain)}"
        Regress => "REGRESSION"
        DriftHalt => "DRIFT"
        InsufficientEvidence => "LOW N"
      }
    }
    sb.write_string(
      "  <text x=\"16\" y=\"32\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"16\" font-weight=\"700\">\{escape_xml(case_id)}</text>\n",
    )
    let pw = 176.0
    let px = w.to_double() - pw - 14.0
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(px, 1)}\" y=\"11\" width=\"\{fmt_fixed(pw, 1)}\" height=\"26\" rx=\"6\" fill=\"\{cand_col}\" fill-opacity=\"0.14\" stroke=\"\{cand_col}\" stroke-opacity=\"0.45\" stroke-width=\"1\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(px + pw / 2.0, 1)}\" y=\"29\" text-anchor=\"middle\" fill=\"\{cand_col}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14\" font-weight=\"700\">\{escape_xml(badge_lbl)}</text>\n",
    )
  }
  sb.write_string(
    "  <rect x=\"\{fmt_fixed(pad_l, 1)}\" y=\"\{fmt_fixed(pad_t, 1)}\" width=\"\{fmt_fixed(plot_w, 1)}\" height=\"\{fmt_fixed(plot_h, 1)}\" rx=\"8\" fill=\"\{pal.surface}\" fill-opacity=\"0.7\"/>\n",
  )
  for i in 0..<=4 {
    let frac = i.to_double() / 4.0
    let val = hi - frac * (hi - lo)
    let py = pad_t + frac * plot_h
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(py, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(py, 1)}\" stroke=\"\{pal.grid}\" stroke-width=\"1\" stroke-dasharray=\"\{if i == 4 { "" } else { "3,4" }}\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pad_l - 8.0, 1)}\" y=\"\{fmt_fixed(py + 5.5, 1)}\" text-anchor=\"end\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"16.5\">\{fmt_fixed(val, 0)}</text>\n",
    )
  }
  // Baseline & candidate median horizontal reference lines
  let y_bmed = sy(abba.baseline_median)
  let y_cmed = sy(abba.candidate_median)
  sb.write_string(
    "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(y_bmed, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(y_bmed, 1)}\" stroke=\"\{pal.primary}\" stroke-opacity=\"0.55\" stroke-dasharray=\"4,4\" stroke-width=\"1.4\"/>\n",
  )
  sb.write_string(
    "  <line x1=\"\{fmt_fixed(pad_l, 1)}\" y1=\"\{fmt_fixed(y_cmed, 1)}\" x2=\"\{fmt_fixed(pad_l + plot_w, 1)}\" y2=\"\{fmt_fixed(y_cmed, 1)}\" stroke=\"\{cand_col}\" stroke-opacity=\"0.65\" stroke-dasharray=\"5,3\" stroke-width=\"1.6\"/>\n",
  )
  let n = if blocks.is_empty() { 1 } else { blocks.length() }
  let step_x = plot_w / n.to_double()
  let mut outlier_annotated = false
  for idx, blk in blocks {
    let cx = pad_l + (idx.to_double() + 0.5) * step_x
    let yb = sy(blk.baseline_value)
    let yc = sy(blk.candidate_value)
    sb.write_string(
      "  <line x1=\"\{fmt_fixed(cx, 1)}\" y1=\"\{fmt_fixed(yb, 1)}\" x2=\"\{fmt_fixed(cx, 1)}\" y2=\"\{fmt_fixed(yc, 1)}\" stroke=\"\{cand_col}\" stroke-opacity=\"0.42\" stroke-width=\"2\"/>\n",
    )
    sb.write_string(
      "  <circle cx=\"\{fmt_fixed(cx, 1)}\" cy=\"\{fmt_fixed(yb, 1)}\" r=\"4.8\" fill=\"\{pal.primary}\" stroke=\"\{pal.point_ring}\" stroke-width=\"1.4\"><title>Block #\{blk.block_id} (\{blk.order}) Baseline: \{fmt_fixed(blk.baseline_value, 2)} ms</title></circle>\n",
    )
    sb.write_string(
      "  <circle cx=\"\{fmt_fixed(cx, 1)}\" cy=\"\{fmt_fixed(yc, 1)}\" r=\"5.0\" fill=\"\{cand_col}\" stroke=\"\{pal.point_ring}\" stroke-width=\"1.4\"><title>Block #\{blk.block_id} (\{blk.order}) Candidate: \{fmt_fixed(blk.candidate_value, 2)} ms</title></circle>\n",
    )
    // Annotate extreme baseline outliers (e.g., #7 234.4ms outlier) without clipping
    if !outlier_annotated &&
      abba.baseline_median > 0.0 &&
      blk.baseline_value > abba.baseline_median * 1.75 &&
      blk.baseline_value > abba.baseline_median + 30.0 {
      outlier_annotated = true
      let tag_txt = "#\{blk.block_id} \{fmt_fixed(blk.baseline_value, 1)}ms outlier"
      let pill_w = 166.0
      let pill_h = 27.0
      let place_left = cx > pad_l + plot_w * 0.45
      let px = if place_left {
        Double::max(pad_l + 6.0, cx - pill_w - 12.0)
      } else {
        Double::min(pad_l + plot_w - pill_w - 6.0, cx + 12.0)
      }
      let py_top = Double::max(
        pad_t + 4.0,
        Double::min(pad_t + plot_h - pill_h - 4.0, yb - pill_h / 2.0),
      )
      let py_mid = py_top + pill_h / 2.0
      let lx = if place_left { px + pill_w } else { px }
      sb.write_string(
        "  <line x1=\"\{fmt_fixed(lx, 1)}\" y1=\"\{fmt_fixed(py_mid, 1)}\" x2=\"\{fmt_fixed(cx, 1)}\" y2=\"\{fmt_fixed(yb, 1)}\" stroke=\"\{pal.warn}\" stroke-width=\"1.3\" stroke-dasharray=\"2,2\"/>\n",
      )
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(px, 1)}\" y=\"\{fmt_fixed(py_top, 1)}\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"\{fmt_fixed(pill_h, 1)}\" rx=\"6\" fill=\"\{pal.pill_bg}\" fill-opacity=\"0.94\" stroke=\"\{pal.warn}\" stroke-opacity=\"0.75\" stroke-width=\"1.1\"/>\n",
      )
      sb.write_string(
        "  <text x=\"\{fmt_fixed(px + pill_w / 2.0, 1)}\" y=\"\{fmt_fixed(py_top + 18.5, 1)}\" text-anchor=\"middle\" fill=\"\{pal.warn}\" font-family=\"system-ui,-apple-system,BlinkMacSystemFont,sans-serif\" font-size=\"15\" font-weight=\"700\">\{escape_xml(tag_txt)}</text>\n",
      )
    }
    sb.write_string(
      "  <text x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 21.0, 1)}\" text-anchor=\"middle\" fill=\"\{pal.title}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"16.5\" font-weight=\"600\">#\{blk.block_id}</text>\n",
    )
    sb.write_string(
      "  <text class=\"abba-order-lbl\" x=\"\{fmt_fixed(cx, 1)}\" y=\"\{fmt_fixed(pad_t + plot_h + 39.0, 1)}\" text-anchor=\"middle\" fill=\"\{pal.axis}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14\">\{escape_xml(blk.order)}</text>\n",
    )
  }
  if show_footer {
    let fmt_signed_val = (v : Double) => {
      let s = fmt_fixed(v, 2)
      if v > 0.0 && s != "0.00" {
        "+\{s}"
      } else {
        s
      }
    }
    let ci_lbl = fmt_confidence_pct(abba.bootstrap_gain.confidence)
    let footer = if !accuracy_passed {
      "\{abba.blocks_count} Blocks (\{abba.ab_count} AB / \{abba.ba_count} BA) · Wilcoxon p=\{fmt_fixed(abba.wilcoxon_p_value, 4)} · SHA-256 MISMATCH (Revert)"
    } else {
      "\{abba.blocks_count} Blocks (\{abba.ab_count} AB / \{abba.ba_count} BA) · Wilcoxon p=\{fmt_fixed(abba.wilcoxon_p_value, 4)} · \{ci_lbl} CI [\{fmt_signed_val(abba.bootstrap_gain.low)}, \{fmt_signed_val(abba.bootstrap_gain.high)}] ms"
    }
    sb.write_string(
      "  <text x=\"\{w / 2}\" y=\"\{h - 9}\" text-anchor=\"middle\" fill=\"\{if !accuracy_passed { pal.bad } else { pal.subtext }}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"13.5\" font-weight=\"\{if !accuracy_passed { "700" } else { "500" }}\">\{escape_xml(footer)}</text>\n",
    )
  }
  sb.write_string("</svg>\n")
  sb.to_string()
}
