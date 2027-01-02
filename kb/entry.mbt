///|
/// Empirical classification of a harvested experiment outcome.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum KbOutcome {
  VerifiedWin
  RefutedAntiPattern
  DriftIncident
}

///|
/// Structured workload/environment context attached to a KB experience record.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ContextFeatures {
  domain : String
  tags : Array[String]
  numeric_profile : Map[String, Double]
  bottleneck : String
}

///|
/// Single evidence-backed experience record harvested from verified runs.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct KbEntry {
  entry_id : String
  session_id : String
  hypothesis_id : String
  track : String
  outcome : KbOutcome
  title : String
  mechanism : String
  lesson : String
  rel_gain : Double
  p_value : Double?
  source_fingerprint : String
  bucket_key : String?
  context : ContextFeatures
  timestamp_ms : Int64
}

///|
/// In-memory and JSONL-serializable knowledge base of verified wins and
/// refuted anti-patterns.
#derive(Debug, Eq, ToJson, FromJson)
pub struct KnowledgeBase {
  entries : Array[KbEntry]
}

///|
/// Errors raised when parsing a serialized JSONL knowledge base.
#derive(Debug, Eq, ToJson)
pub(all) suberror KbError {
  ParseFailure(line~ : Int32, detail~ : String)
}

///|
/// Create an empty `KnowledgeBase`.
pub fn KnowledgeBase::new() -> KnowledgeBase {
  { entries: [], }
}

///|
/// Append an entry, deduplicating by `entry_id`. Returns `true` if inserted.
pub fn KnowledgeBase::add(self : KnowledgeBase, entry : KbEntry) -> Bool {
  for existing in self.entries {
    if existing.entry_id == entry.entry_id {
      return false
    }
  }
  self.entries.push(entry)
  true
}

///|
/// Number of entries in the knowledge base.
pub fn KnowledgeBase::length(self : KnowledgeBase) -> Int32 {
  self.entries.length()
}

///|
/// Serialize the knowledge base as newline-delimited JSON (JSONL).
pub fn KnowledgeBase::to_jsonl(self : KnowledgeBase) -> String {
  if self.entries.is_empty() {
    return ""
  }
  let sb = StringBuilder()
  for e in self.entries {
    sb.write_string(@json.to_json(e).stringify())
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// Parse a JSONL string into a `KnowledgeBase`.
pub fn KnowledgeBase::from_jsonl(raw : String) -> KnowledgeBase raise KbError {
  let kb = KnowledgeBase::new()
  let mut line_no = 0
  for view in raw.split("\n") {
    line_no += 1
    let trimmed = view.trim().to_owned()
    if trimmed.is_empty() {
      continue
    }
    let j = @json.parse(trimmed) catch {
      err => raise KbError::ParseFailure(line=line_no, detail=err.to_string())
    }
    let entry : KbEntry = @json.from_json(j) catch {
      err => raise KbError::ParseFailure(line=line_no, detail=err.to_string())
    }
    let _ = kb.add(entry)
  }
  kb
}

///|
/// Automatically harvest verified wins, refuted anti-patterns, and drift
/// incidents from an `ExperimentEngine`'s WAL ledger into this knowledge base.
pub fn KnowledgeBase::harvest_from_engine(
  self : KnowledgeBase,
  engine : @engine.ExperimentEngine,
  domain~ : String,
  tags~ : Array[String] = [],
  numeric_profile~ : Map[String, Double] = Map([]),
) -> Array[KbEntry] {
  let harvested : Array[KbEntry] = []
  let eff_profile = numeric_profile.copy()
  if eff_profile.is_empty() && engine.baseline_metric is Some(base_m) {
    eff_profile["baseline_metric"] = base_m
  }
  let hyp_by_id : Map[String, (@gate.Hypothesis, String?, String)] = Map([])
  let pval_by_hyp : Map[String, Double] = Map([])
  let gain_by_hyp : Map[String, Double] = Map([])
  for e in engine.wal.entries {
    match e.event {
      @ledger.LedgerEventKind::ProposalAdmitted(
        hypothesis~,
        bucket_key~,
        source_fingerprint~,
        artifact_digest=_,
      ) =>
        hyp_by_id[hypothesis.hypothesis_id] = (
          hypothesis,
          Some(bucket_key),
          source_fingerprint,
        )
      @ledger.LedgerEventKind::EvalCompleted(hypothesis_id~, result~, ..) => {
        gain_by_hyp[hypothesis_id] = result.weighted_rel_gain
        if !result.cases.is_empty() {
          let mut chosen_p : Double? = None
          for c in result.cases {
            if c.role is Primary {
              let p = c.aba.mann_whitney.effective_p_value
              chosen_p = match chosen_p {
                Some(prev) => Some(Double::min(prev, p))
                None => Some(p)
              }
            }
          }
          pval_by_hyp[hypothesis_id] = chosen_p.unwrap_or(
            result.cases[0].aba.mann_whitney.effective_p_value,
          )
        }
      }
      @ledger.LedgerEventKind::AbbaEvalCompleted(hypothesis_id~, result~, ..) => {
        pval_by_hyp[hypothesis_id] = result.wilcoxon_p_value
        gain_by_hyp[hypothesis_id] = result.rel_gain
      }
      @ledger.LedgerEventKind::PromotionApplied(
        hypothesis_id~,
        track~,
        snapshot_id~,
        rel_gain~,
        ..
      ) => {
        let (title, mechanism, bottleneck, bucket_key, fp) = match
          hyp_by_id.get(hypothesis_id) {
          Some((h, bk, fp)) => (h.title, h.mechanism, h.target_metric, bk, fp)
          None => (hypothesis_id, "", "", None, "")
        }
        let entry : KbEntry = {
          entry_id: "\{engine.config.session_id}:\{hypothesis_id}:win:\{e.seq}",
          session_id: engine.config.session_id,
          hypothesis_id,
          track,
          outcome: VerifiedWin,
          title,
          mechanism,
          lesson: "Promoted \{snapshot_id} with verified weighted gain \{@stat.fmt_pct(rel_gain)}",
          rel_gain,
          p_value: pval_by_hyp.get(hypothesis_id),
          source_fingerprint: fp,
          bucket_key,
          context: {
            domain,
            tags: tags.copy(),
            numeric_profile: eff_profile.copy(),
            bottleneck,
          },
          timestamp_ms: e.timestamp_ms,
        }
        if self.add(entry) {
          harvested.push(entry)
        }
      }
      @ledger.LedgerEventKind::CandidateReverted(
        hypothesis_id~,
        track~,
        verdict_label~,
        reason~,
      ) => {
        let outcome = if verdict_label == "drift_halt" ||
          verdict_label == "environment_drift" {
          KbOutcome::DriftIncident
        } else {
          KbOutcome::RefutedAntiPattern
        }
        let (title, mechanism, bottleneck, bucket_key, fp) = match
          hyp_by_id.get(hypothesis_id) {
          Some((h, bk, fp)) => (h.title, h.mechanism, h.target_metric, bk, fp)
          None => (hypothesis_id, "", "", None, "")
        }
        let entry : KbEntry = {
          entry_id: "\{engine.config.session_id}:\{hypothesis_id}:\{verdict_label}:\{e.seq}",
          session_id: engine.config.session_id,
          hypothesis_id,
          track,
          outcome,
          title,
          mechanism,
          lesson: "[\{verdict_label}] \{reason}",
          rel_gain: gain_by_hyp.get(hypothesis_id).unwrap_or(0.0),
          p_value: pval_by_hyp.get(hypothesis_id),
          source_fingerprint: fp,
          bucket_key,
          context: {
            domain,
            tags: tags.copy(),
            numeric_profile: eff_profile.copy(),
            bottleneck,
          },
          timestamp_ms: e.timestamp_ms,
        }
        if self.add(entry) {
          harvested.push(entry)
        }
      }
      _ => ()
    }
  }
  harvested
}
