///|
/// Render a comprehensive Markdown handoff & diagnostic report for an
/// `ExperimentEngine` session, including WAL integrity verification, track
/// diagnostics, trial ledger, latest A-B-A breakdown, and matched KB guidance.
pub fn render_markdown_report(
  engine : @engine.ExperimentEngine,
  kb_matches~ : Array[@kb.ScoredKbMatch] = [],
) -> String {
  let st = engine.status()
  let diag = @engine.diagnose_session(engine)
  let sb = StringBuilder()
  sb.write_string("# EvalLoop Diagnostic Report — \{st.title}\n\n")
  sb.write_string("## Executive Summary\n\n")
  sb.write_string("| Field | Value |\n|---|---|\n")
  sb.write_string("| Session ID | `\{st.session_id}` |\n")
  sb.write_string("| Phase | `\{st.phase.semantic_label()}` |\n")
  let base_s = match st.baseline_metric {
    Some(v) => fmt_fixed(v, 4)
    None => "N/A"
  }
  let best_s = match st.best_metric {
    Some(v) => fmt_fixed(v, 4)
    None => "N/A"
  }
  let gain_s = match st.cumulative_rel_gain {
    Some(g) => fmt_signed_pct(g)
    None => "N/A"
  }
  sb.write_string("| Baseline Weighted Metric | `\{base_s}` |\n")
  sb.write_string(
    "| Current Best Metric | `\{best_s}` (`\{st.best_snapshot_id.unwrap_or("none")}`) |\n",
  )
  sb.write_string("| Cumulative Improvement | **\{gain_s}** |\n")
  match st.scoring_mode {
    Some(GeometricMean) =>
      sb.write_string(
        "| Scoring Mode | `GeometricMean` (scale-invariant across latencies) |\n",
      )
    _ => ()
  }
  if st.baseline_environment_digest is Some(env_d) {
    sb.write_string(
      "| Bound Environment Digest | `\{env_d[0:12].to_owned()}` |\n",
    )
  }
  sb.write_string(
    "| Session Alpha-Spending (FWER) | `\{fmt_fixed(st.alpha_spent, 4)}` spent / `\{fmt_fixed(st.alpha_budget, 4)}` budget (next `alpha=\{fmt_fixed(st.next_eval_alpha, 4)}`) |\n",
  )
  if st.last_env_shift_ratio is Some(shift) && shift.abs() > 0.01 {
    sb.write_string(
      "| Environment Shift Observed | `\{fmt_signed_pct(shift)}` (normalized via chained gain factor `\{fmt_fixed(st.compounded_gain_factor, 4)}`) |\n",
    )
  }
  sb.write_string(
    "| Evaluation Budget | `\{st.evals_used}` used / `\{st.evals_remaining}` remaining |\n",
  )
  sb.write_string(
    "| Proposal Budget | `\{st.proposals_used}` used / `\{st.proposals_remaining}` remaining |\n",
  )
  sb.write_string(
    "| Promotions / Gate Rejections / Eval Reversions | `\{st.promotions_count}` promoted / `\{st.rejections_count}` gate-rejected / `\{st.reversions_count}` reverted |\n",
  )
  let wal_badge = if diag.wal_integrity_ok {
    "VERIFIED (SHA-256 chain intact)"
  } else {
    "COMPROMISED"
  }
  sb.write_string(
    "| WAL Integrity | \{wal_badge} (`\{st.wal_entries}` entries, tip `\{st.wal_tip_hash[0:12].to_owned()}`) |\n\n",
  )
  sb.write_string("## Track Status & Diagnostics\n\n")
  sb.write_string(
    "| Track | Wins | Used / Max | Streak | Status | Recommendation |\n",
  )
  sb.write_string("|---|---|---|---|---|---|\n")
  for idx, t in st.tracks {
    let rec = if idx < diag.track_diagnostics.length() {
      diag.track_diagnostics[idx].recommendation
    } else {
      ""
    }
    let state_lbl = if t.locked { "LOCKED" } else { "OPEN" }
    sb.write_string(
      "| `\{t.name}` | \{t.wins} | \{t.used_proposals}/\{t.max_proposals} | \{t.consecutive_failures}/\{t.max_consecutive_failures} | \{state_lbl} | \{rec} |\n",
    )
  }
  sb.write_string("\n## Trial Ledger\n\n")
  if st.trials.is_empty() {
    sb.write_string("_No trials recorded yet._\n\n")
  } else {
    sb.write_string(
      "| Seq | Hypothesis | Track | Verdict | Weighted Metric | Rel Gain | Reason |\n",
    )
    sb.write_string("|---|---|---|---|---|---|---|\n")
    for tr in st.trials {
      let m_s = match tr.weighted_metric {
        Some(v) => fmt_fixed(v, 3)
        None => "—"
      }
      let g_s = match tr.rel_gain {
        Some(v) => fmt_signed_pct(v)
        None => "—"
      }
      sb.write_string(
        "| #\{tr.seq} | `\{tr.hypothesis_id}` | `\{tr.track}` | **\{tr.verdict}** | \{m_s} | \{g_s} | \{tr.reason} |\n",
      )
    }
    sb.write_string("\n")
  }
  if engine.last_eval_result is Some(last_eval) {
    let ci_lbl = if !last_eval.cases.is_empty() {
      fmt_confidence_pct(
        last_eval.cases[0].aba.bootstrap_diff.abs_gain.confidence,
      )
    } else {
      "95%"
    }
    sb.write_string("## Latest A-B-A Case Breakdown\n\n")
    sb.write_string(
      "| Case | Role | Weight | A1 Med | B Med | A2 Med | Drift | Noise Floor | Rel Gain | MWU p | \{ci_lbl} Boot CI |\n",
    )
    sb.write_string("|---|---|---|---|---|---|---|---|---|---|---|\n")
    for c in last_eval.cases {
      let a = c.aba
      let role_s = match c.role {
        Primary => "Primary"
        Boundary => "Boundary"
        Guard => "Guard"
      }
      let ci = a.bootstrap_diff.abs_gain
      sb.write_string(
        "| `\{c.case_id}` | \{role_s} | \{fmt_fixed(c.weight, 2)} | \{fmt_fixed(a.a1.median, 3)} | \{fmt_fixed(a.b.median, 3)} | \{fmt_fixed(a.a2.median, 3)} | \{fmt_fixed(a.drift_ratio * 100.0, 2)}% | \{fmt_fixed(a.noise_floor, 3)} | \{fmt_signed_pct(a.rel_gain)} | \{fmt_fixed(a.mann_whitney.effective_p_value, 4)} | [\{fmt_fixed(ci.low, 2)}, \{fmt_fixed(ci.high, 2)}] |\n",
      )
    }
    sb.write_string("\n")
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
    sb.write_string("## Latest ABBA Interleaved Breakdown\n\n")
    sb.write_string(
      "| Case | Blocks (AB/BA) | Baseline Med | Candidate Med | Median Gain | Rel Gain | Order Bias | Wilcoxon p | \{ci_lbl} Block Boot CI | Verdict |\n",
    )
    sb.write_string("|---|---|---|---|---|---|---|---|---|---|\n")
    sb.write_string(
      "| `\{case_id}` | \{abba.blocks_count} (\{abba.ab_count}/\{abba.ba_count}) | \{fmt_fixed(abba.baseline_median, 3)} | \{fmt_fixed(abba.candidate_median, 3)} | \{fmt_fixed(abba.median_gain, 3)} | \{fmt_signed_pct(abba.rel_gain)} | \{fmt_fixed(abba.order_bias_abs, 3)} | \{fmt_fixed(abba.wilcoxon_p_value, 4)} | [\{fmt_fixed(ci.low, 2)}, \{fmt_fixed(ci.high, 2)}] | **\{verdict_s}** |\n\n",
    )
  }
  if engine.last_multi_objective_result is Some(mo) {
    sb.write_string("## Latest Multi-Objective Breakdown\n\n")
    sb.write_string(
      "| Metric | Role | Stat | Baseline | Observed | Rel Gain | CI | Status |\n",
    )
    sb.write_string("|---|---|---|---|---|---|---|---|\n")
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
      sb.write_string(
        "| `\{m.metric_id}` | \{role_s} | `\{stat_s}` | \{fmt_fixed(base_val, 4)} | \{fmt_fixed(obs_val, 4)} | \{fmt_signed_pct(m.rel_gain)} | \{ci_s} | **\{status_s}** |\n",
      )
    }
    sb.write_string("\n")
  }
  if st.provenance is Some(_) || st.snapshot_artifact_digests is Some(_) {
    sb.write_string("## Provenance & WAL-Bound Artifact Digests\n\n")
    if st.provenance is Some(prov) {
      sb.write_string(
        "- **Dataset**: `\{prov.dataset_id}` (`\{prov.dataset_sha256}`)\n",
      )
      sb.write_string(
        "- **Evaluator**: `\{prov.evaluator_id}` (`\{prov.evaluator_sha256}`)\n",
      )
      if st.provenance_digest is Some(pd) {
        sb.write_string("- **Canonical Provenance Digest**: `\{pd}`\n")
      }
      sb.write_string("\n")
    }
    if st.snapshot_artifact_digests is Some(digests) {
      let snap_keys : Array[String] = []
      for k, _ in digests {
        snap_keys.push(k)
      }
      snap_keys.sort_by(String::lexical_compare)
      sb.write_string("| Snapshot | Artifact ID | Content SHA-256 |\n")
      sb.write_string("|---|---|---|\n")
      for sk in snap_keys {
        if digests.get(sk) is Some(d) {
          sb.write_string(
            "| `\{sk}` | `\{d.artifact_id}` | `\{d.content_sha256}` |\n",
          )
        }
      }
      sb.write_string("\n")
    }
  }
  if !kb_matches.is_empty() {
    sb.write_string("## Relevant Knowledge Base Guidance\n\n")
    for m in kb_matches {
      let kind = match m.entry.outcome {
        VerifiedWin => "WIN"
        RefutedAntiPattern => "ANTI-PATTERN"
        DriftIncident => "DRIFT"
      }
      sb.write_string(
        "- **[\{kind} · score \{fmt_fixed(m.score, 2)}]** `\{m.entry.title}` (\{m.explanation}): \{m.entry.lesson}\n",
      )
    }
    sb.write_string("\n")
  }
  if !diag.next_actions.is_empty() {
    sb.write_string("## Recommended Next Actions\n\n")
    for act in diag.next_actions {
      sb.write_string("- \{act}\n")
    }
    sb.write_string("\n")
  }
  sb.to_string()
}
