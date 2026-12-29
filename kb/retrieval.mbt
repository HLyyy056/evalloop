///|
/// Feature weights governing context-aware similarity retrieval.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct FeatureWeights {
  domain_weight : Double
  track_weight : Double
  bottleneck_weight : Double
  tags_weight : Double
  numeric_weight : Double
  numeric_scales : Map[String, Double]
  win_priority_bonus : Double
}

///|
/// Sensible default feature weights summing to 1.0.
pub fn FeatureWeights::default() -> FeatureWeights {
  {
    domain_weight: 0.25,
    track_weight: 0.15,
    bottleneck_weight: 0.20,
    tags_weight: 0.20,
    numeric_weight: 0.20,
    numeric_scales: Map([]),
    win_priority_bonus: 0.05,
  }
}

///|
/// Structured context query against a `KnowledgeBase`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct KbQuery {
  domain : String
  track : String?
  bottleneck : String?
  tags : Array[String]
  numeric_profile : Map[String, Double]
  outcome_filter : KbOutcome?
  top_k : Int32
}

///|
/// Ranked retrieval result with normalized score in `[0.0, 1.0]`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ScoredKbMatch {
  entry : KbEntry
  score : Double
  matched_tags : Array[String]
  explanation : String
}

///|
fn norm_lower(s : String) -> String {
  s.trim().to_lower().to_owned()
}

///|
/// Compute Jaccard overlap between two tag lists plus the matched tag names.
fn tag_jaccard(
  a : ArrayView[String],
  b : ArrayView[String],
) -> (Double, Array[String]) {
  if a.is_empty() && b.is_empty() {
    return (1.0, [])
  }
  let set_a : Map[String, Bool] = Map([])
  for t in a {
    let n = norm_lower(t)
    if !n.is_empty() {
      set_a[n] = true
    }
  }
  let set_b : Map[String, Bool] = Map([])
  for t in b {
    let n = norm_lower(t)
    if !n.is_empty() {
      set_b[n] = true
    }
  }
  if set_a.is_empty() && set_b.is_empty() {
    return (1.0, [])
  }
  let matched : Array[String] = []
  let union_map : Map[String, Bool] = Map([])
  for k, _ in set_a {
    union_map[k] = true
    if set_b.contains(k) {
      matched.push(k)
    }
  }
  for k, _ in set_b {
    union_map[k] = true
  }
  matched.sort_by(String::lexical_compare)
  let denom = union_map.length()
  let jaccard = if denom == 0 {
    0.0
  } else {
    matched.length().to_double() / denom.to_double()
  }
  (jaccard, matched)
}

///|
/// Compute mean Gaussian RBF similarity over shared numeric profile keys.
fn numeric_rbf_similarity(
  q_prof : Map[String, Double],
  e_prof : Map[String, Double],
  scales : Map[String, Double],
) -> Double {
  let mut count = 0
  let mut total = 0.0
  for k, qv in q_prof {
    if e_prof.get(k) is Some(ev) && qv.is_finite() && ev.is_finite() {
      let scale = match scales.get(k) {
        Some(s) if s.is_finite() && s > 1.0e-12 => s
        _ => Double::max(Double::max(qv.abs(), ev.abs()) * 0.5, 1.0)
      }
      let diff = (qv - ev) / scale
      total += @math.exp(-(diff * diff))
      count += 1
    }
  }
  if count == 0 {
    0.0
  } else {
    total / count.to_double()
  }
}

///|
/// Score a single `KbEntry` against `query` under `weights`, returning a score
/// strictly clamped to `[0.0, 1.0]`.
pub fn score_entry(
  entry : KbEntry,
  query : KbQuery,
  weights~ : FeatureWeights = FeatureWeights::default(),
) -> ScoredKbMatch {
  let mut num = 0.0
  let mut den = 0.0
  let notes : Array[String] = []
  // 1. Domain similarity
  if weights.domain_weight > 0.0 && !query.domain.trim().is_empty() {
    den += weights.domain_weight
    if norm_lower(entry.context.domain) == norm_lower(query.domain) {
      num += weights.domain_weight
      notes.push("domain")
    }
  }
  // 2. Track similarity
  if weights.track_weight > 0.0 && query.track is Some(qt) {
    den += weights.track_weight
    if norm_lower(entry.track) == norm_lower(qt) {
      num += weights.track_weight
      notes.push("track")
    }
  }
  // 3. Bottleneck similarity
  if weights.bottleneck_weight > 0.0 && query.bottleneck is Some(qb) {
    den += weights.bottleneck_weight
    if norm_lower(entry.context.bottleneck) == norm_lower(qb) {
      num += weights.bottleneck_weight
      notes.push("bottleneck")
    }
  }
  // 4. Tag Jaccard overlap
  let (tag_sim, matched_tags) = tag_jaccard(query.tags, entry.context.tags)
  if weights.tags_weight > 0.0 &&
    (!query.tags.is_empty() || !entry.context.tags.is_empty()) {
    den += weights.tags_weight
    num += weights.tags_weight * tag_sim
    if !matched_tags.is_empty() {
      notes.push("tags(\{matched_tags.length()})")
    }
  }
  // 5. Numeric profile RBF similarity
  if weights.numeric_weight > 0.0 && !query.numeric_profile.is_empty() {
    den += weights.numeric_weight
    let nsim = numeric_rbf_similarity(
      query.numeric_profile,
      entry.context.numeric_profile,
      weights.numeric_scales,
    )
    num += weights.numeric_weight * nsim
    if nsim > 0.5 {
      notes.push("profile")
    }
  }
  let base_score = if den <= 1.0e-12 { 0.0 } else { num / den }
  let bonus = match entry.outcome {
    VerifiedWin => weights.win_priority_bonus
    _ => 0.0
  }
  let raw = base_score + bonus
  let score = if raw < 0.0 { 0.0 } else if raw > 1.0 { 1.0 } else { raw }
  let explanation = if notes.is_empty() {
    "weak context overlap"
  } else {
    "matched: \{notes.join(", ")}"
  }
  { entry, score, matched_tags, explanation, }
}

///|
/// Retrieve top-`query.top_k` context-matched entries sorted deterministically
/// by descending `(score, timestamp_ms)` and ascending `entry_id`.
pub fn KnowledgeBase::query(
  self : KnowledgeBase,
  query : KbQuery,
  weights~ : FeatureWeights = FeatureWeights::default(),
) -> Array[ScoredKbMatch] {
  let scored : Array[ScoredKbMatch] = []
  for entry in self.entries {
    if query.outcome_filter is Some(wanted) && entry.outcome != wanted {
      continue
    }
    scored.push(score_entry(entry, query, weights~))
  }
  scored.sort_by((a, b) => {
    let sc = b.score.compare(a.score)
    if sc != 0 {
      sc
    } else {
      let tc = b.entry.timestamp_ms.compare(a.entry.timestamp_ms)
      if tc != 0 {
        tc
      } else {
        String::lexical_compare(a.entry.entry_id, b.entry.entry_id)
      }
    }
  })
  let k = if query.top_k <= 0 {
    0
  } else if query.top_k < scored.length() {
    query.top_k
  } else {
    scored.length()
  }
  scored[0:k].to_owned()
}
