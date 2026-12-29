///|
/// Visual color tokens for dark (precision scientific laboratory) and light
/// (crisp archival paper) SVG chart themes. Every foreground/background pair
/// maintains >= 4.5:1 WCAG AA contrast.
priv struct SvgPalette {
  bg : String
  surface : String
  border : String
  grid : String
  title : String
  subtext : String
  axis : String
  primary : String
  good : String
  good_soft : String
  warn : String
  bad : String
  purple : String
  muted : String
  bar_track : String
  pill_bg : String
  pill_stroke : String
  pill_text : String
  median_line : String
  point_ring : String
}

///|
fn palette_for(theme : String) -> SvgPalette {
  if theme == "dark" {
    {
      bg: "#111620",
      surface: "#171D28",
      border: "#252D3B",
      grid: "#202836",
      title: "#E8EDF5",
      subtext: "#94A3B8",
      axis: "#8A9AB0",
      primary: "#638BFF",
      good: "#32D5A4",
      good_soft: "#32D5A4",
      warn: "#F5B94C",
      bad: "#F97066",
      purple: "#C084FC",
      muted: "#7B8BA1",
      bar_track: "#171D28",
      pill_bg: "#172033",
      pill_stroke: "#638BFF",
      pill_text: "#DCE7FF",
      median_line: "#F8FAFC",
      point_ring: "#111620",
    }
  } else {
    {
      bg: "#FFFFFF",
      surface: "#F5F7FA",
      border: "#DCE3EE",
      grid: "#E6ECF5",
      title: "#0F172A",
      subtext: "#475569",
      axis: "#526075",
      primary: "#2F5CE0",
      good: "#059669",
      good_soft: "#10B981",
      warn: "#B45309",
      bad: "#DC2626",
      purple: "#7C3AED",
      muted: "#64748B",
      bar_track: "#EEF2F7",
      pill_bg: "#EEF3FF",
      pill_stroke: "#93B4FF",
      pill_text: "#1E40AF",
      median_line: "#0F172A",
      point_ring: "#FFFFFF",
    }
  }
}
