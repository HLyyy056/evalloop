///|
/// Pure MoonBit SVG horizontal bar chart displaying per-track proposal budgets,
/// verified wins, and consecutive-failure lock badges, supporting `"light"`
/// and `"dark"` themes.
pub fn render_tracks_svg(
  tracks : Array[@gate.TrackStatus],
  width~ : Int32 = 480,
  theme~ : String = "light",
) -> String {
  let pal = palette_for(theme)
  let w = if width < 440 { 440 } else { width }
  let row_h = 46
  let header_h = 52
  let footer_h = 18
  let n = if tracks.is_empty() { 1 } else { tracks.length() }
  let h = header_h + n * row_h + footer_h
  let bar_x = 152.0
  let bar_w = w.to_double() - bar_x - 148.0
  let sb = StringBuilder()
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \{w} \{h}\" width=\"\{w}\" height=\"\{h}\" role=\"img\" aria-label=\"Track Utilization\">\n",
  )
  sb.write_string(
    "  <rect x=\"0.5\" y=\"0.5\" width=\"\{fmt_fixed(w.to_double() - 1.0, 1)}\" height=\"\{fmt_fixed(h.to_double() - 1.0, 1)}\" rx=\"12\" fill=\"\{pal.bg}\"/>\n",
  )
  sb.write_string(
    "  <text x=\"18\" y=\"33\" fill=\"\{pal.title}\" font-family=\"system-ui,-apple-system,sans-serif\" font-size=\"16.5\" font-weight=\"700\">Optimization Tracks — Budgets &amp; Locks</text>\n",
  )
  for idx, t in tracks {
    let y = (header_h + idx * row_h).to_double()
    let denom = Double::max(t.max_proposals.to_double(), 1.0)
    let used_ratio = Double::min(t.used_proposals.to_double() / denom, 1.0)
    let win_ratio = Double::min(t.wins.to_double() / denom, used_ratio)
    let clipped_name = if t.name.length() > 14 {
      t.name[0:13].to_owned() + "…"
    } else {
      t.name
    }
    sb.write_string(
      "  <text x=\"18\" y=\"\{fmt_fixed(y + 21.0, 1)}\" fill=\"\{pal.title}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14.5\" font-weight=\"600\">\{escape_xml(clipped_name)}</text>\n",
    )
    // Background bar
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(bar_w, 1)}\" height=\"22\" rx=\"6\" fill=\"\{pal.bar_track}\" stroke=\"\{pal.border}\" stroke-width=\"1\"/>\n",
    )
    // Used bar
    let used_color = if t.locked { pal.bad } else { pal.primary }
    if used_ratio > 0.0 {
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(Double::max(bar_w * used_ratio, 8.0), 1)}\" height=\"22\" rx=\"6\" fill=\"\{used_color}\" fill-opacity=\"0.65\"/>\n",
      )
    }
    // Wins overlay
    if t.wins > 0 {
      sb.write_string(
        "  <rect x=\"\{fmt_fixed(bar_x, 1)}\" y=\"\{fmt_fixed(y + 5.0, 1)}\" width=\"\{fmt_fixed(Double::max(bar_w * win_ratio, 8.0), 1)}\" height=\"22\" rx=\"6\" fill=\"\{pal.good}\"/>\n",
      )
    }
    let badge = if t.locked {
      "LOCKED (\{t.used_proposals}/\{t.max_proposals})"
    } else {
      "\{t.wins}W · \{t.used_proposals}/\{t.max_proposals}"
    }
    let badge_col = if t.locked { pal.bad } else { pal.subtext }
    let badge_bg = if t.locked { pal.bad } else { pal.muted }
    let pill_w = 126.0
    let pill_x = w.to_double() - pill_w - 14.0
    sb.write_string(
      "  <rect x=\"\{fmt_fixed(pill_x, 1)}\" y=\"\{fmt_fixed(y + 4.0, 1)}\" width=\"\{fmt_fixed(pill_w, 1)}\" height=\"24\" rx=\"6\" fill=\"\{badge_bg}\" fill-opacity=\"0.14\"/>\n",
    )
    sb.write_string(
      "  <text x=\"\{fmt_fixed(pill_x + pill_w / 2.0, 1)}\" y=\"\{fmt_fixed(y + 21.0, 1)}\" text-anchor=\"middle\" fill=\"\{badge_col}\" font-family=\"ui-monospace,SFMono-Regular,Menlo,monospace\" font-size=\"14\" font-weight=\"700\">\{escape_xml(badge)}</text>\n",
    )
  }
  sb.write_string("</svg>\n")
  sb.to_string()
}
