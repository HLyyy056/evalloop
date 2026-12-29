///|
/// Render a self-contained, zero-CDN responsive HTML diagnostic dashboard
/// embedding pure-MoonBit SVG trajectory, track utilization, and A-B-A
/// distribution charts. Defaults to the crisp `"light"` academic theme.
pub fn render_html_report(
  engine : @engine.ExperimentEngine,
  kb_matches~ : Array[@kb.ScoredKbMatch] = [],
  theme~ : String = "light",
) -> String {
  let st = engine.status()
  let diag = @engine.diagnose_session(engine)
  let traj_svg = render_trajectory_svg(st, theme~)
  let tracks_svg = render_tracks_svg(st.tracks, theme~)
  let dist_sb = StringBuilder()
  if engine.last_eval_result is Some(last_eval) {
    for c in last_eval.cases {
      dist_sb.write_string("<div class=\"chart-card\">")
      dist_sb.write_string(
        render_aba_distribution_svg(c.case_id, c.aba, theme~),
      )
      dist_sb.write_string("</div>\n")
    }
  }
  let base_s = match st.baseline_metric {
    Some(v) => fmt_fixed(v, 3)
    None => "N/A"
  }
  let best_s = match st.best_metric {
    Some(v) => fmt_fixed(v, 3)
    None => "N/A"
  }
  let gain_s = match st.cumulative_rel_gain {
    Some(g) => fmt_signed_pct(g)
    None => "N/A"
  }
  let rows_sb = StringBuilder()
  for tr in st.trials {
    let m_s = match tr.weighted_metric {
      Some(v) => fmt_fixed(v, 3)
      None => "—"
    }
    let g_s = match tr.rel_gain {
      Some(v) => fmt_signed_pct(v)
      None => "—"
    }
    rows_sb.write_string(
      "<tr><td>#\{tr.seq}</td><td><code>\{escape_xml(tr.hypothesis_id)}</code></td><td><code>\{escape_xml(tr.track)}</code></td><td><span class=\"badge badge-\{escape_xml(tr.verdict)}\">\{escape_xml(tr.verdict)}</span></td><td>\{m_s}</td><td>\{g_s}</td><td>\{escape_xml(tr.reason)}</td></tr>\n",
    )
  }
  let kb_sb = StringBuilder()
  if !kb_matches.is_empty() {
    kb_sb.write_string(
      "<section class=\"panel\"><h2>Matched Knowledge Base Guidance</h2><ul>",
    )
    for m in kb_matches {
      kb_sb.write_string(
        "<li><strong>\{escape_xml(m.entry.title)}</strong> (score \{fmt_fixed(m.score, 2)}, \{escape_xml(m.explanation)}) — \{escape_xml(m.entry.lesson)}</li>",
      )
    }
    kb_sb.write_string("</ul></section>")
  }
  let wal_status = if diag.wal_integrity_ok {
    "SHA-256 Chain Verified"
  } else {
    "Integrity Failed"
  }
  let css = if theme == "dark" {
    "body{margin:0;padding:28px;background:#020617;color:#e2e8f0;font-family:system-ui,-apple-system,sans-serif;line-height:1.55}main{max-width:1100px;margin:0 auto}h1,h2{color:#f8fafc;letter-spacing:-0.02em}.meta{color:#94a3b8;font-size:13px}.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:14px;margin:20px 0}.kpi{background:#0f172a;border:1px solid #1e293b;border-radius:14px;padding:16px}.kpi .lbl{font-size:11.5px;color:#94a3b8;text-transform:uppercase;letter-spacing:.05em;font-weight:600}.kpi .val{font-size:23px;font-weight:800;margin-top:6px;color:#f8fafc;font-family:ui-monospace,monospace}.kpi .val.good{color:#34d399}.chart-card{margin:18px 0;overflow-x:auto}.panel{background:#0f172a;border:1px solid #1e293b;border-radius:14px;padding:20px;margin:18px 0}table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:10px 12px;border-bottom:1px solid #1e293b;text-align:left}th{color:#94a3b8;font-weight:600}code{background:#1e293b;padding:2px 6px;border-radius:6px;font-size:12px}.badge{padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700;background:#334155;color:#e2e8f0}.badge-promoted{background:#065f46;color:#6ee7b7}.badge-no_gain{background:#78350f;color:#fcd34d}.badge-regress{background:#7f1d1d;color:#fca5a5}.badge-drift_halt{background:#581c87;color:#d8b4fe}"
  } else {
    "body{margin:0;padding:28px;background:#f8fafc;color:#0f172a;font-family:system-ui,-apple-system,sans-serif;line-height:1.55}main{max-width:1100px;margin:0 auto}h1,h2{color:#0f172a;letter-spacing:-0.02em}.meta{color:#475569;font-size:13.5px}.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:14px;margin:20px 0}.kpi{background:#ffffff;border:1px solid #e2e8f0;border-radius:14px;padding:16px;box-shadow:0 1px 2px rgba(15,23,42,.04)}.kpi .lbl{font-size:11.5px;color:#64748b;text-transform:uppercase;letter-spacing:.05em;font-weight:600}.kpi .val{font-size:23px;font-weight:800;margin-top:6px;color:#0f172a;font-family:ui-monospace,monospace}.kpi .val.good{color:#059669}.chart-card{margin:18px 0;overflow-x:auto}.panel{background:#ffffff;border:1px solid #e2e8f0;border-radius:14px;padding:20px;margin:18px 0;box-shadow:0 1px 2px rgba(15,23,42,.04)}table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:10px 12px;border-bottom:1px solid #e2e8f0;text-align:left}th{color:#475569;font-weight:600;background:#f8fafc}code{background:#f1f5f9;color:#0f172a;padding:2px 6px;border-radius:6px;font-size:12px;border:1px solid #e2e8f0}.badge{padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700;background:#f1f5f9;color:#334155}.badge-promoted{background:#d1fae5;color:#047857}.badge-no_gain{background:#fef3c7;color:#b45309}.badge-regress{background:#fee2e2;color:#b91c1c}.badge-drift_halt{background:#f3e8ff;color:#6d28d9}"
  }
  let sb = StringBuilder()
  sb.write_string("<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n")
  sb.write_string("<meta charset=\"utf-8\"/>\n")
  sb.write_string(
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"/>\n",
  )
  sb.write_string(
    "<title>EvalLoop Report — \{escape_xml(st.title)}</title>\n",
  )
  sb.write_string("<style>\{css}</style>\n")
  sb.write_string("</head>\n<body>\n<main>\n")
  sb.write_string(
    "<h1>EvalLoop Diagnostic Report — \{escape_xml(st.title)}</h1>\n",
  )
  sb.write_string(
    "<p class=\"meta\">Session <code>\{escape_xml(st.session_id)}</code> · Status <code>\{escape_xml(st.phase.semantic_label())}</code> · WAL: <strong>\{wal_status}</strong> (<code>\{st.wal_entries}</code> entries)</p>\n",
  )
  sb.write_string("<div class=\"kpi-grid\">")
  sb.write_string(
    "<div class=\"kpi\"><div class=\"lbl\">Baseline Metric</div><div class=\"val\">\{base_s}</div></div>",
  )
  sb.write_string(
    "<div class=\"kpi\"><div class=\"lbl\">Best Metric</div><div class=\"val good\">\{best_s}</div></div>",
  )
  sb.write_string(
    "<div class=\"kpi\"><div class=\"lbl\">Cumulative Gain</div><div class=\"val good\">\{gain_s}</div></div>",
  )
  sb.write_string(
    "<div class=\"kpi\"><div class=\"lbl\">Promoted / Gate / Revert</div><div class=\"val\">\{st.promotions_count} / \{st.rejections_count} / \{st.reversions_count}</div></div>",
  )
  sb.write_string("</div>\n")
  sb.write_string("<div class=\"chart-card\">\{traj_svg}</div>\n")
  sb.write_string("<div class=\"chart-card\">\{tracks_svg}</div>\n")
  sb.write_string(dist_sb.to_string())
  sb.write_string(
    "<section class=\"panel\"><h2>Trial Audit Ledger</h2><table><thead><tr><th>Seq</th><th>Hypothesis</th><th>Track</th><th>Verdict</th><th>Metric</th><th>Rel Gain</th><th>Reason</th></tr></thead><tbody>\n",
  )
  sb.write_string(rows_sb.to_string())
  sb.write_string("</tbody></table></section>\n")
  sb.write_string(kb_sb.to_string())
  sb.write_string("</main>\n</body>\n</html>\n")
  sb.to_string()
}
