///|
/// Pure MoonBit SVG horizontal bar chart displaying per-track proposal budgets,
/// verified wins, and consecutive-failure lock badges.
pub fn render_tracks_svg(
  tracks : Array[@gate.TrackStatus],
  width~ : Int32 = 680,
) -> String {
  let w = if width < 460 { 460 } else { width }
  let row_h = 40
  let header_h = 46
  let footer_h = 20
  let n = if tracks.is_empty() { 1 } else { tracks.length() }
  let h = header_h + n * row_h + footer_h
  let bar_x = 148.0
  let bar_w = w.to_double() - bar_x - 140.0
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"Track Utilization\">\n",
  )
  sb.write_string(
    "  <rect x=\"0\" y=\"0\" width=\"\{w}\" height=\"\{h}\" rx=\"12\" fill=\"#0f172a\" stroke=\"#1e293b\" stroke-width=\"1.5\"/>\n",
  )
  sb.write_string(
    "  <text x=\"20\" y=\"28\" fill=\"#f8fafc\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"14\" font-weight=\"700\">Optimization Tracks — Budgets, Wins &amp; Locks</text>\n",
  )
  for idx, t in tracks {
    let y = (header_h + idx * row_h).to_double()
    let denom = Double::max(t.max_proposals.to_double(), 1.0)
    let used_ratio = Double::min(t.used_proposals.to_double() / denom, 1.0)
    let win_ratio = Double::min(t.wins.to_double() / denom, used_ratio)
    sb.write_string(
      "  <text x=\"20\" y=\"\{fmt_fixed(y + 18.0, 1)}\" fill=\"#e2e8f0\" font-family=\"ui-monospace,monospace\" font-size=\"12\" font-weight=\"600\">\{escape_xml(t.name)}</text>\n",
    )
    // Background bar
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(bar_w, 1)}\" height=\"18\" rx=\"5\" fill=\"#1e293b\"/>\n",
    )
    // Used bar
    let used_color = if t.locked { "#ef4444" } else { "#3b82f6" }
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(bar_w * used_ratio, 1)}\" height=\"18\" rx=\"5\" fill=\"\{used_color}\" fill-opacity=\"0.7\"/>\n",
    )
    // Wins overlay
    if t.wins > 0 {
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(bar_w * win_ratio, 1)}\" height=\"18\" rx=\"5\" fill=\"#10b981\"/>\n",
      )
    }
    let badge = if t.locked {
      "LOCKED (\{t.used_proposals}/\{t.max_proposals})"
    } else {
      "\{t.wins}W · \{t.used_proposals}/\{t.max_proposals}"
    }
    let badge_col = if t.locked { "#f87171" } else { "#94a3b8" }
    sb.write_string(
      "  <text x=\"\{w - 20}\" y=\"\{fmt_fixed(y + 18.0, 1)}\" text-anchor=\"end\" fill=\"\{badge_col}\" font-family=\"ui-monospace,monospace\" font-size=\"11\" font-weight=\"600\">\{escape_xml(badge)}</text>\n",
    )
  }
  sb.write_string("</svg>\n")
  sb.to_string()
}
