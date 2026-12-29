///|
/// Export the knowledge base as a structured Markdown playbook separating
/// verified wins, refuted anti-patterns, and environment drift incidents.
pub fn KnowledgeBase::export_markdown(
  self : KnowledgeBase,
  title~ : String = "EvalLoop Verified Experience Knowledge Base",
) -> String {
  let wins : Array[KbEntry] = []
  let anti : Array[KbEntry] = []
  let drifts : Array[KbEntry] = []
  for e in self.entries {
    match e.outcome {
      VerifiedWin => wins.push(e)
      RefutedAntiPattern => anti.push(e)
      DriftIncident => drifts.push(e)
    }
  }
  let sb = StringBuilder()
  sb.write_string("# \{title}\n\n")
  sb.write_string(
    "- **Total Entries**: \{self.entries.length()} | **Verified Wins**: \{wins.length()} | **Refuted Anti-Patterns**: \{anti.length()} | **Drift Incidents**: \{drifts.length()}\n\n",
  )
  sb.write_string("## Verified Wins (Playbook)\n\n")
  if wins.is_empty() {
    sb.write_string("_No verified wins recorded yet._\n\n")
  } else {
    sb.write_string(
      "| Entry | Domain | Track | Bottleneck | Gain | Mechanism & Lesson |\n",
    )
    sb.write_string("|---|---|---|---|---|---|\n")
    for w in wins {
      let pct = @math.round(w.rel_gain * 10000.0) / 100.0
      sb.write_string(
        "| `\{w.hypothesis_id}` | \{w.context.domain} | `\{w.track}` | `\{w.context.bottleneck}` | +\{pct}% | **\{w.title}**: \{w.mechanism} — \{w.lesson} |\n",
      )
    }
    sb.write_string("\n")
  }
  sb.write_string("## Refuted Anti-Patterns (Do-Not-Repeat Registry)\n\n")
  if anti.is_empty() {
    sb.write_string("_No refuted anti-patterns recorded yet._\n\n")
  } else {
    sb.write_string(
      "| Entry | Domain | Track | Bucket / Fingerprint | Failure Evidence |\n",
    )
    sb.write_string("|---|---|---|---|---|\n")
    for a in anti {
      let fp_short = a.source_fingerprint[0:12].to_owned()
      let key = match a.bucket_key {
        Some(bk) => "`\{bk}` (`\{fp_short}`)"
        None => "`\{fp_short}`"
      }
      sb.write_string(
        "| `\{a.hypothesis_id}` | \{a.context.domain} | `\{a.track}` | \{key} | **\{a.title}**: \{a.lesson} |\n",
      )
    }
    sb.write_string("\n")
  }
  if !drifts.is_empty() {
    sb.write_string("## Environment Drift Incidents\n\n")
    for d in drifts {
      sb.write_string(
        "- `\{d.hypothesis_id}` (`\{d.context.domain}` / `\{d.track}`): \{d.lesson}\n",
      )
    }
    sb.write_string("\n")
  }
  sb.to_string()
}
