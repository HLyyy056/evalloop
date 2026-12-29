///|
/// Visual color tokens for light (archival lab paper) and dark (precision
/// scientific instrument) SVG chart themes. Every foreground/background pair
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
      bg: "#0f131a",
      surface: "#141a23",
      border: "#232c3b",
      grid: "#1f2735",
      title: "#f0f4fa",
      subtext: "#b8c4d6",
      axis: "#8d9bb0",
      primary: "#60a5fa",
      good: "#34d399",
      good_soft: "#34d399",
      warn: "#f5b942",
      bad: "#f87171",
      purple: "#c084fc",
      muted: "#7c8aa1",
      bar_track: "#18202c",
      pill_bg: "#15253d",
      pill_stroke: "#3b82f6",
      pill_text: "#dbeafe",
      median_line: "#f8fafc",
      point_ring: "#0f131a",
    }
  } else {
    {
      bg: "#ffffff",
      surface: "#f6f5f0",
      border: "#dedcd3",
      grid: "#e6e4dc",
      title: "#14181f",
      subtext: "#3b4454",
      axis: "#566173",
      primary: "#1d4ed8",
      good: "#047857",
      good_soft: "#10b981",
      warn: "#b45309",
      bad: "#b91c1c",
      purple: "#6d28d9",
      muted: "#64748b",
      bar_track: "#eeece5",
      pill_bg: "#eff6ff",
      pill_stroke: "#93c5fd",
      pill_text: "#1e40af",
      median_line: "#14181f",
      point_ring: "#ffffff",
    }
  }
}
