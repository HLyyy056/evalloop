///|
/// Pure MoonBit SVG horizontal bar chart displaying per-track proposal budgets,
/// verified wins, and consecutive-failure lock badges, supporting `"light"`
/// and `"dark"` themes.
pub fn render_tracks_svg(
  tracks : Array[@gate.TrackStatus],
  width~ : Int32 = 580,
  theme~ : String = "light",
) -> String {
  let pal = palette_for(theme)
  let w = if width < 440 { 440 } else { width }
  let row_h = 44
  let header_h = 50
  let footer_h = 18
  let n = if tracks.is_empty() { 1 } else { tracks.length() }
  let h = header_h + n * row_h + footer_h
  let bar_x = 136.0
  let bar_w = w.to_double() - bar_x - 146.0
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"Track Utilization\">\n",
  )
  sb.write_string(
    "  <rect x=\"0.75\" y=\"0.75\" width=\"\{fmt_fixed(w.to_double() - 1.5, 2)}\" height=\"\{fmt_fixed(h.to_double() - 1.5, 2)}\" rx=\"14\" fill=\"\{pal.bg}\" stroke=\"\{pal.border}\" stroke-width=\"1.5\"/>\n",
  )
  sb.write_string(
    "  <text x=\"20\" y=\"31\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"14.5\" font-weight=\"700\">Optimization Tracks — Budgets, Wins &amp; Locks</text>\n",
  )
  for idx, t in tracks {
    let y = (header_h + idx * row_h).to_double()
    let denom = Double::max(t.max_proposals.to_double(), 1.0)
    let used_ratio = Double::min(t.used_proposals.to_double() / denom, 1.0)
    let win_ratio = Double::min(t.wins.to_double() / denom, used_ratio)
    sb.write_string(
      "  <text x=\"20\" y=\"\{fmt_fixed(y + 20.0, 1)}\" fill=\"\{pal.title}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"12.5\" font-weight=\"600\">\{escape_xml(t.name)}</text>\n",
    )
    // Background bar
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(bar_w, 1)}\" height=\"20\" rx=\"6\" fill=\"\{pal.bar_track}\" stroke=\"\{pal.border}\" stroke-width=\"1\"/>\n",
    )
    // Used bar
    let used_color = if t.locked { pal.bad } else { pal.primary }
    if used_ratio > 0.0 {
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(Double::max(bar_w * used_ratio, 8.0), 1)}\" height=\"20\" rx=\"6\" fill=\"\{used_color}\" fill-opacity=\"0.65\"/>\n",
      )
    }
    // Wins overlay
    if t.wins > 0 {
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(Double::max(bar_w * win_ratio, 8.0), 1)}\" height=\"20\" rx=\"6\" fill=\"\{pal.good}\"/>\n",
      )
    }
    let badge = if t.locked {
      "LOCKED (\{t.used_proposals}/\{t.max_proposals})"
    } else {
      "\{t.wins}W · \{t.used_proposals}/\{t.max_proposals}"
    }
    let badge_col = if t.locked { pal.bad } else { pal.subtext }
    let badge_bg = if t.locked { pal.bad } else { pal.muted }
    let pill_w = 118.0
    let pill_x = w.to_double() - pill_w - 18.0
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(pill_x, 1)}\" y=\"\{fmt_fixed(y + 4.0, 1)}\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"22\" rx=\"6\" fill=\"\{badge_bg}\" fill-opacity=\"0.14\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pill_x + pill_w / 2.0, 1)}\" y=\"\{fmt_fixed(y + 19.5, 1)}\" text-anchor=\"middle\" fill=\"\{badge_col}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"11.5\" font-weight=\"700\">\{escape_xml(badge)}</text>\n",
    )
  }
  sb.write_string("</svg>\n")
  sb.to_string()
}
