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
    let dir = engine.config.direction
    let limit_by_id : Map[String, Double] = Map([])
    for sp in engine.config.cases {
      limit_by_id[sp.case_id] = sp.max_regression_ratio
    }
    for c in last_eval.cases {
      dist_sb.write_string("<div class=\"chart-card\">")
      let show_limit = c.role is Guard || c.role is Boundary || c.regressed
      if show_limit {
        let lim = limit_by_id.get(c.case_id).unwrap_or(0.02)
        dist_sb.write_string(
          render_aba_distribution_svg(
            c.case_id,
            c.aba,
            theme~,
            direction=dir,
            max_regression_ratio=lim,
          ),
        )
      } else {
        dist_sb.write_string(
          render_aba_distribution_svg(c.case_id, c.aba, theme~, direction=dir),
        )
      }
      dist_sb.write_string("</div>\n")
    }
  }
  if engine.last_abba_result is Some(abba) {
    let case_id = if engine.config.cases.is_empty() {
      "primary"
    } else {
      engine.config.cases[0].case_id
    }
    let ci = abba.bootstrap_gain
    let verdict_s = match abba.verdict {
      Promote => "Promote"
      NoGain => "NoGain"
      Regress => "Regress"
      DriftHalt => "DriftHalt"
      InsufficientEvidence => "InsufficientEvidence"
    }
    let ci_lbl = fmt_confidence_pct(ci.confidence)
    dist_sb.write_string(
      "<section class=\"panel\"><h2>Latest ABBA Interleaved Breakdown</h2><table><thead><tr><th>Case</th><th>Blocks (AB/BA)</th><th>Baseline Med</th><th>Candidate Med</th><th>Median Gain</th><th>Rel Gain</th><th>Order Bias</th><th>Wilcoxon p</th><th>\{ci_lbl} Block CI</th><th>Verdict</th></tr></thead><tbody>",
    )
    dist_sb.write_string(
      "<tr><td><code>\{escape_xml(case_id)}</code></td><td>\{abba.blocks_count} (\{abba.ab_count}/\{abba.ba_count})</td><td>\{fmt_fixed(abba.baseline_median, 3)}</td><td>\{fmt_fixed(abba.candidate_median, 3)}</td><td>\{fmt_fixed(abba.median_gain, 3)}</td><td>\{fmt_signed_pct(abba.rel_gain)}</td><td>\{fmt_fixed(abba.order_bias_abs, 3)}</td><td>\{fmt_fixed(abba.wilcoxon_p_value, 4)}</td><td>[\{fmt_fixed(ci.low, 2)}, \{fmt_fixed(ci.high, 2)}]</td><td><strong>\{verdict_s}</strong></td></tr>",
    )
    dist_sb.write_string("</tbody></table></section>\n")
  }
  if engine.last_multi_objective_result is Some(mo) {
    dist_sb.write_string(
      "<section class=\"panel\"><h2>Latest Multi-Objective Breakdown</h2><table><thead><tr><th>Metric</th><th>Role</th><th>Stat</th><th>Baseline</th><th>Observed</th><th>Rel Gain</th><th>CI</th><th>Status</th></tr></thead><tbody>",
    )
    for m in mo.metrics {
      let (role_s, stat_s, base_val, obs_val, ci_s, status_s) = match m.role {
        Objective =>
          match m.paired_binary_detail {
            Some(pb) =>
              (
                "Objective",
                "McNemar (p=\{fmt_fixed(pb.mcnemar_exact_p, 4)})",
                m.baseline_median,
                m.candidate_median,
                "[\{fmt_fixed(pb.ci_low * 100.0, 2)}pp, \{fmt_fixed(pb.ci_high * 100.0, 2)}pp]",
                "\{Repr(m.objective_status)}",
              )
            None => {
              let ci_txt = match m.pooled_diff_ci {
                Some(p) =>
                  "[\{fmt_fixed(p.rel_gain.low * 100.0, 2)}%, \{fmt_fixed(p.rel_gain.high * 100.0, 2)}%]"
                None => "—"
              }
              (
                "Objective",
                "Median",
                m.baseline_median,
                m.candidate_median,
                ci_txt,
                "\{Repr(m.objective_status)}",
              )
            }
          }
        HardConstraint(limit~) => {
          let st_lbl = m.constraint_stat.unwrap_or(Median).label()
          let b_obs = m.baseline_constraint_observed.unwrap_or(
            m.baseline_median,
          )
          let obs = m.constraint_observed.unwrap_or(m.candidate_median)
          let ci_txt = match m.candidate_ci {
            Some(c) => "[\{fmt_fixed(c.low, 4)}, \{fmt_fixed(c.high, 4)}]"
            None => "—"
          }
          (
            "HardConstraint (\{fmt_fixed(limit, 4)})",
            st_lbl,
            b_obs,
            obs,
            ci_txt,
            "\{Repr(m.constraint_status)}",
          )
        }
        GuardConstraint(max_regression_ratio~) => {
          let (st_lbl, ci_txt) = match m.paired_binary_detail {
            Some(pb) =>
              (
                "McNemar",
                "[\{fmt_fixed(pb.ci_low * 100.0, 2)}pp, \{fmt_fixed(pb.ci_high * 100.0, 2)}pp]",
              )
            None =>
              (
                "Median",
                match m.pooled_diff_ci {
                  Some(p) =>
                    "[\{fmt_fixed(p.rel_gain.low * 100.0, 2)}%, \{fmt_fixed(p.rel_gain.high * 100.0, 2)}%]"
                  None => "—"
                },
              )
          }
          (
            "Guard (\{fmt_fixed(max_regression_ratio * 100.0, 2)}%)",
            st_lbl,
            m.baseline_median,
            m.candidate_median,
            ci_txt,
            "\{Repr(m.constraint_status)}",
          )
        }
      }
      dist_sb.write_string(
        "<tr><td><code>\{escape_xml(m.metric_id)}</code></td><td>\{escape_xml(role_s)}</td><td><code>\{escape_xml(stat_s)}</code></td><td>\{fmt_fixed(base_val, 4)}</td><td>\{fmt_fixed(obs_val, 4)}</td><td>\{fmt_signed_pct(m.rel_gain)}</td><td>\{escape_xml(ci_s)}</td><td><strong>\{escape_xml(status_s)}</strong></td></tr>",
      )
    }
    dist_sb.write_string("</tbody></table></section>\n")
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
  let prov_sb = StringBuilder()
  if st.provenance is Some(_) || st.snapshot_artifact_digests is Some(_) {
    prov_sb.write_string(
      "<section class=\"panel\"><h2>Provenance &amp; WAL-Bound Artifact Digests</h2>",
    )
    if st.provenance is Some(prov) {
      prov_sb.write_string("<ul>")
      prov_sb.write_string(
        "<li><strong>Dataset:</strong> <code>\{escape_xml(prov.dataset_id)}</code> (<code>\{escape_xml(prov.dataset_sha256)}</code>)</li>",
      )
      prov_sb.write_string(
        "<li><strong>Evaluator:</strong> <code>\{escape_xml(prov.evaluator_id)}</code> (<code>\{escape_xml(prov.evaluator_sha256)}</code>)</li>",
      )
      if st.provenance_digest is Some(pd) {
        prov_sb.write_string(
          "<li><strong>Canonical Provenance Digest:</strong> <code>\{escape_xml(pd)}</code></li>",
        )
      }
      prov_sb.write_string("</ul>")
    }
    if st.snapshot_artifact_digests is Some(digests) {
      let snap_keys : Array[String] = []
      for k, _ in digests {
        snap_keys.push(k)
      }
      snap_keys.sort_by(String::lexical_compare)
      prov_sb.write_string(
        "<table><thead><tr><th>Snapshot</th><th>Artifact ID</th><th>Content SHA-256</th></tr></thead><tbody>",
      )
      for sk in snap_keys {
        if digests.get(sk) is Some(d) {
          prov_sb.write_string(
            "<tr><td><code>\{escape_xml(sk)}</code></td><td><code>\{escape_xml(d.artifact_id)}</code></td><td><code>\{escape_xml(d.content_sha256)}</code></td></tr>",
          )
        }
      }
      prov_sb.write_string("</tbody></table>")
    }
    prov_sb.write_string("</section>\n")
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
    "body{margin:0;padding:28px;background:#0B0E14;color:#E8EDF5;font-family:system-ui,-apple-system,sans-serif;line-height:1.58}main{max-width:1100px;margin:0 auto}h1,h2{color:#E8EDF5;letter-spacing:-0.02em}.meta{color:#94A3B8;font-size:13.5px}.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:14px;margin:20px 0}.kpi{background:#111620;border:1px solid #252D3B;border-radius:12px;padding:16px}.kpi .lbl{font-size:11.5px;color:#94A3B8;text-transform:uppercase;letter-spacing:.05em;font-weight:600}.kpi .val{font-size:24px;font-weight:800;margin-top:6px;color:#E8EDF5;font-family:ui-monospace,monospace}.kpi .val.good{color:#32D5A4}.chart-card{margin:18px 0;overflow-x:auto}.panel{background:#111620;border:1px solid #252D3B;border-radius:12px;padding:20px;margin:18px 0}table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:10px 12px;border-bottom:1px solid #252D3B;text-align:left}th{color:#94A3B8;font-weight:600}code{background:#171D28;padding:2px 6px;border-radius:6px;font-size:12px}.badge{padding:3px 9px;border-radius:6px;font-size:11.5px;font-weight:700;background:#171D28;color:#E8EDF5}.badge-promoted{background:rgba(50,213,164,0.14);color:#32D5A4}.badge-no_gain,.badge-gate_rejected,.badge-insufficient_evidence{background:rgba(245,185,76,0.14);color:#F5B94C}.badge-regress,.badge-accuracy_failed,.badge-falsified,.badge-unverified_accuracy,.badge-holdout_rejected,.badge-mechanism_mismatch{background:rgba(249,112,102,0.14);color:#F97066}.badge-drift_halt,.badge-environment_drift{background:rgba(192,132,252,0.14);color:#C084FC}"
  } else {
    "body{margin:0;padding:28px;background:#f8fafc;color:#0f172a;font-family:system-ui,-apple-system,sans-serif;line-height:1.55}main{max-width:1100px;margin:0 auto}h1,h2{color:#0f172a;letter-spacing:-0.02em}.meta{color:#475569;font-size:13.5px}.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:14px;margin:20px 0}.kpi{background:#ffffff;border:1px solid #e2e8f0;border-radius:14px;padding:16px;box-shadow:0 1px 2px rgba(15,23,42,.04)}.kpi .lbl{font-size:11.5px;color:#64748b;text-transform:uppercase;letter-spacing:.05em;font-weight:600}.kpi .val{font-size:23px;font-weight:800;margin-top:6px;color:#0f172a;font-family:ui-monospace,monospace}.kpi .val.good{color:#059669}.chart-card{margin:18px 0;overflow-x:auto}.panel{background:#ffffff;border:1px solid #e2e8f0;border-radius:14px;padding:20px;margin:18px 0;box-shadow:0 1px 2px rgba(15,23,42,.04)}table{width:100%;border-collapse:collapse;font-size:13px}th,td{padding:10px 12px;border-bottom:1px solid #e2e8f0;text-align:left}th{color:#475569;font-weight:600;background:#f8fafc}code{background:#f1f5f9;color:#0f172a;padding:2px 6px;border-radius:6px;font-size:12px;border:1px solid #e2e8f0}.badge{padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700;background:#f1f5f9;color:#334155}.badge-promoted{background:#d1fae5;color:#047857}.badge-no_gain,.badge-gate_rejected,.badge-insufficient_evidence{background:#fef3c7;color:#b45309}.badge-regress,.badge-accuracy_failed,.badge-falsified,.badge-unverified_accuracy,.badge-holdout_rejected,.badge-mechanism_mismatch{background:#fee2e2;color:#b91c1c}.badge-drift_halt,.badge-environment_drift{background:#f3e8ff;color:#6d28d9}"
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
  sb.write_string(prov_sb.to_string())
  sb.write_string(kb_sb.to_string())
  sb.write_string("</main>\n</body>\n</html>\n")
  sb.to_string()
}
