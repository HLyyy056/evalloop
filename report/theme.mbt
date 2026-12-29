///|
/// Visual color tokens for light and dark SVG chart themes.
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
      bg: "#0f172a",
      surface: "#111c33",
      border: "#1e293b",
      grid: "#1e293b",
      title: "#f8fafc",
      subtext: "#cbd5e1",
      axis: "#94a3b8",
      primary: "#38bdf8",
      good: "#10b981",
      good_soft: "#10b981",
      warn: "#f59e0b",
      bad: "#f87171",
      purple: "#c084fc",
      muted: "#64748b",
      bar_track: "#1e293b",
      pill_bg: "#0c4a6e",
      pill_stroke: "#0284c7",
      pill_text: "#e0f2fe",
      median_line: "#f8fafc",
      point_ring: "#0f172a",
    }
  } else {
    {
      bg: "#ffffff",
      surface: "#f8fafc",
      border: "#e2e8f0",
      grid: "#e2e8f0",
      title: "#0f172a",
      subtext: "#334155",
      axis: "#64748b",
      primary: "#0284c7",
      good: "#059669",
      good_soft: "#10b981",
      warn: "#d97706",
      bad: "#dc2626",
      purple: "#7c3aed",
      muted: "#94a3b8",
      bar_track: "#f1f5f9",
      pill_bg: "#f0f9ff",
      pill_stroke: "#7dd3fc",
      pill_text: "#0369a1",
      median_line: "#0f172a",
      point_ring: "#ffffff",
    }
  }
}
