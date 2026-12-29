///|
/// One randomized or counterbalanced paired block (`AB` or `BA`) inside a
/// multi-block interleaved experiment (e.g., `ABBA`, `ABBAABBA`).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct InterleavedBlock {
  block_id : Int32
  order : String
  baseline_value : Double
  candidate_value : Double
}

///|
/// Result of a multi-block paired interleaved evaluation (`AB/BA` counterbalanced
/// design) using exact/asymptotic Wilcoxon Signed-Rank test + block Bootstrap CI.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct InterleavedResult {
  verdict : AbaVerdict
  blocks_count : Int32
  ab_count : Int32
  ba_count : Int32
  baseline_median : Double
  candidate_median : Double
  median_gain : Double
  rel_gain : Double
  order_bias_abs : Double
  wilcoxon_w_pos : Double
  wilcoxon_w_neg : Double
  wilcoxon_p_value : Double
  bootstrap_gain : ConfidenceInterval
  reason : String
}

///|
/// Maximum non-zero, untied paired block count using exact dynamic programming
/// in `wilcoxon_signed_rank` (above this threshold, continuity-corrected
/// asymptotic normal approximation is used). Shared with the sample-size
/// planner so reachability predictions match actual test dispatch exactly.
pub const WILCOXON_EXACT_MAX_N : Int32 = 18

///|
/// Continuity-corrected two-sided asymptotic Wilcoxon signed-rank p-value.
fn wilcoxon_asymptotic_two_sided(
  n : Int32,
  w_pos : Double,
  tie_term : Double,
) -> Double {
  let nd = n.to_double()
  let mu = nd * (nd + 1.0) / 4.0
  let var_w = nd * (nd + 1.0) * (2.0 * nd + 1.0) / 24.0 - tie_term / 48.0
  if var_w <= 0.0 {
    1.0
  } else {
    let z = ((w_pos - mu).abs() - 0.5) / var_w.sqrt()
    let raw_p = 2.0 * normal_sf(if z < 0.0 { 0.0 } else { z })
    if raw_p > 1.0 {
      1.0
    } else {
      raw_p
    }
  }
}

///|
/// Exact two-sided Wilcoxon signed-rank p-value when there are no ties and
/// `n <= WILCOXON_EXACT_MAX_N` via dynamic programming over signed rank sums.
fn wilcoxon_exact_two_sided(n : Int32, w_min : Int32) -> Double {
  let max_sum = n * (n + 1) / 2
  if w_min < 0 {
    return 0.0
  }
  if w_min >= max_sum {
    return 1.0
  }
  let dp : Array[Double] = Array::make(w_min + 1, 0.0)
  dp[0] = 1.0
  for r in 1..<=n {
    let mut s = w_min
    while s >= r {
      dp[s] += dp[s - r]
      s -= 1
    }
  }
  let mut fav = 0.0
  for s in 0..<=w_min {
    fav += dp[s]
  }
  let total = @math.pow(2.0, n.to_double())
  let p = 2.0 * fav / total
  if p > 1.0 {
    1.0
  } else {
    p
  }
}

///|
/// Exact two-sided permutation p-value for Wilcoxon Signed-Rank with arbitrary
/// ties when `n <= WILCOXON_EXACT_MAX_N` (`n <= 18`).
/// Uses exact doubled mid-ranks (`2 * avg_rank = i + 1 + j`, sum <= 342) and
/// matches `scipy.stats.wilcoxon(..., method=PermutationMethod(n_resamples=inf))`.
fn wilcoxon_exact_permutation_two_sided(
  doubled_ranks : Array[Int32],
  obs_min_doubled : Int32,
) -> Double {
  let n = doubled_ranks.length()
  if n <= 0 || obs_min_doubled < 0 {
    return 1.0
  }
  let dp : Array[Double] = Array::make(obs_min_doubled + 1, 0.0)
  dp[0] = 1.0
  for dr in doubled_ranks {
    let mut s = obs_min_doubled
    while s >= dr {
      dp[s] += dp[s - dr]
      s -= 1
    }
  }
  let mut fav = 0.0
  for s in 0..<=obs_min_doubled {
    fav += dp[s]
  }
  let total = @math.pow(2.0, n.to_double())
  let p = 2.0 * fav / total
  if p > 1.0 {
    1.0
  } else if p < 0.0 {
    0.0
  } else {
    p
  }
}

///|
/// Compute two-sided Wilcoxon Signed-Rank test on paired differences `gains`.
/// Drops exact-zero differences per standard Pratt/Wilcoxon convention.
/// Uses exact DP (including exact sign-flip permutation DP under ties) for
/// `n <= WILCOXON_EXACT_MAX_N`, and continuity-corrected normal approximation
/// above that threshold.
pub fn wilcoxon_signed_rank(
  gains : ArrayView[Double],
) -> (Double, Double, Double) raise StatError {
  if gains.is_empty() {
    raise StatError::EmptySamples
  }
  let non_zero : Array[(Double, Double)] = []
  for i, g in gains {
    if !g.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    if g != 0.0 {
      non_zero.push((g.abs(), if g > 0.0 { 1.0 } else { -1.0 }))
    }
  }
  let n = non_zero.length()
  if n == 0 {
    return (0.0, 0.0, 1.0)
  }
  non_zero.sort_by((a, b) => a.0.compare(b.0))
  let collect_exact = n <= WILCOXON_EXACT_MAX_N
  let doubled_ranks : Array[Int32] = if collect_exact {
    Array(capacity=n)
  } else {
    []
  }
  let mut obs_dr_pos = 0
  let mut obs_dr_neg = 0
  let mut w_pos = 0.0
  let mut w_neg = 0.0
  let mut tie_term = 0.0
  let mut has_ties = false
  let mut i = 0
  while i < n {
    let mut j = i + 1
    while j < n && non_zero[j].0 == non_zero[i].0 {
      j += 1
    }
    let cnt = j - i
    if cnt > 1 {
      has_ties = true
      let t = cnt.to_double()
      tie_term += t * t * t - t
    }
    let dr = i + 1 + j
    let avg_rank = dr.to_double() / 2.0
    for k in i..<j {
      if collect_exact {
        doubled_ranks.push(dr)
      }
      if non_zero[k].1 > 0.0 {
        w_pos += avg_rank
        if collect_exact {
          obs_dr_pos += dr
        }
      } else {
        w_neg += avg_rank
        if collect_exact {
          obs_dr_neg += dr
        }
      }
    }
    i = j
  }
  let w_min = Double::min(w_pos, w_neg)
  let p = if collect_exact {
    if !has_ties {
      wilcoxon_exact_two_sided(n, @math.round(w_min).to_int())
    } else {
      let obs_min_dr = if obs_dr_pos <= obs_dr_neg {
        obs_dr_pos
      } else {
        obs_dr_neg
      }
      wilcoxon_exact_permutation_two_sided(doubled_ranks, obs_min_dr)
    }
  } else {
    wilcoxon_asymptotic_two_sided(n, w_pos, tie_term)
  }
  (w_pos, w_neg, p)
}

///|
/// Evaluate a counterbalanced multi-block interleaved experiment (e.g., `ABBA`,
/// `ABBAABBA`). Pairing within each short time block cancels monotonic thermal
/// drift and exposes `AB` vs `BA` execution-order bias directly.
pub fn evaluate_interleaved_blocks(
  blocks : ArrayView[InterleavedBlock],
  direction~ : MetricDirection = LowerIsBetter,
  min_abs_gain~ : Double = 0.0,
  min_rel_gain~ : Double = 0.01,
  max_regression_ratio~ : Double = 0.02,
  alpha~ : Double = 0.05,
  min_blocks~ : Int32 = 4,
  bootstrap_resamples~ : Int32 = 1000,
  seed~ : UInt64 = 202612UL,
) -> InterleavedResult raise StatError {
  if blocks.is_empty() {
    raise StatError::EmptySamples
  }
  if !min_abs_gain.is_finite() ||
    min_abs_gain < 0.0 ||
    !min_rel_gain.is_finite() ||
    min_rel_gain < 0.0 ||
    !max_regression_ratio.is_finite() ||
    max_regression_ratio < 0.0 {
    raise StatError::InvalidParameter(
      "interleaved thresholds (min_abs_gain, min_rel_gain, max_regression_ratio) must be finite and non-negative",
    )
  }
  let base_vals : Array[Double] = Array(capacity=blocks.length())
  let cand_vals : Array[Double] = Array(capacity=blocks.length())
  let gains : Array[Double] = Array(capacity=blocks.length())
  let ab_gains : Array[Double] = []
  let ba_gains : Array[Double] = []
  let seen_block_ids : Map[Int32, Bool] = Map([])
  for idx, blk in blocks {
    if seen_block_ids.contains(blk.block_id) {
      raise StatError::InvalidConfig(
        "duplicate block_id \{blk.block_id} in interleaved ABBA blocks",
      )
    }
    seen_block_ids[blk.block_id] = true
    if !blk.baseline_value.is_finite() || !blk.candidate_value.is_finite() {
      raise StatError::NonFiniteValue(index=idx)
    }
    base_vals.push(blk.baseline_value)
    cand_vals.push(blk.candidate_value)
    let g = signed_gain(blk.baseline_value, blk.candidate_value, direction)
    gains.push(g)
    let ord = blk.order.trim().to_upper().to_owned()
    if ord == "AB" {
      ab_gains.push(g)
    } else if ord == "BA" {
      ba_gains.push(g)
    } else {
      raise StatError::InvalidConfig(
        "invalid block order '\{blk.order}' at block_id=\{blk.block_id}; expected 'AB' or 'BA'",
      )
    }
  }
  let baseline_median = median(base_vals)
  let candidate_median = median(cand_vals)
  let median_gain = median(gains)
  let rel_gain = median_gain / Double::max(baseline_median.abs(), 1.0e-12)
  let rel_threshold = baseline_median.abs() * min_rel_gain
  let effective_threshold = Double::max(min_abs_gain, rel_threshold)
  let order_bias_abs = if !ab_gains.is_empty() && !ba_gains.is_empty() {
    (median(ab_gains) - median(ba_gains)).abs()
  } else {
    0.0
  }
  let (w_pos, w_neg, p_val) = wilcoxon_signed_rank(gains)
  let boot = bootstrap_median_ci(
    gains,
    resamples=bootstrap_resamples,
    confidence=1.0 - alpha,
    seed~,
  )
  // Independent order-bias floor (strictly decoupled from min_abs_gain and
  // min_rel_gain so raising business gain requirements can NEVER turn a
  // rejected/order-biased candidate into Promote!).
  let order_bias_floor = Double::max(baseline_median.abs() * 0.01, 1.0e-9)
  let significant_order_bias = order_bias_abs > median_gain.abs() * 0.5 &&
    order_bias_abs > order_bias_floor
  let (verdict, reason) : (AbaVerdict, String) = if blocks.length() < min_blocks {
    (
      AbaVerdict::InsufficientEvidence,
      "only \{blocks.length()} interleaved blocks (< min_blocks=\{min_blocks})",
    )
  } else if ab_gains.is_empty() ||
    ba_gains.is_empty() ||
    (ab_gains.length() - ba_gains.length()).abs() > 1 {
    (
      AbaVerdict::InsufficientEvidence,
      "unbalanced interleaved blocks: requires both AB and BA orders with |AB - BA| <= 1 (got \{ab_gains.length()} AB / \{ba_gains.length()} BA)",
    )
  } else if rel_gain < -max_regression_ratio {
    (
      AbaVerdict::Regress,
      "paired block median regressed by \{fmt_pct(-rel_gain)} (Wilcoxon p=\{fmt_fixed(p_val, 4)})",
    )
  } else if significant_order_bias {
    (
      AbaVerdict::NoGain,
      "significant AB/BA execution-order bias detected (order_bias_abs=\{fmt_fixed(order_bias_abs, 3)} exceeds 50% of |median_gain|=\{fmt_fixed(median_gain.abs(), 3)} and order_bias_floor=\{fmt_fixed(order_bias_floor, 3)}); auto-promotion blocked",
    )
  } else if median_gain > effective_threshold && p_val < alpha && boot.low > 0.0 {
    (
      AbaVerdict::Promote,
      "interleaved \{blocks.length()}-block median gain \{fmt_fixed(median_gain, 3)} (\{fmt_pct(rel_gain)}) cleared threshold \{fmt_fixed(effective_threshold, 3)} and significance (Wilcoxon p=\{fmt_fixed(p_val, 4)} < alpha=\{fmt_fixed(alpha, 4)}, Boot CI [\{fmt_fixed(boot.low, 3)}, \{fmt_fixed(boot.high, 3)}])",
    )
  } else {
    (
      AbaVerdict::NoGain,
      "interleaved \{blocks.length()}-block median gain \{fmt_fixed(median_gain, 3)} (\{fmt_pct(rel_gain)}) did not pass threshold \{fmt_fixed(effective_threshold, 3)} or significance (Wilcoxon p=\{fmt_fixed(p_val, 4)} vs alpha=\{fmt_fixed(alpha, 4)}, Boot CI_low=\{fmt_fixed(boot.low, 3)})",
    )
  }
  {
    verdict,
    blocks_count: blocks.length(),
    ab_count: ab_gains.length(),
    ba_count: ba_gains.length(),
    baseline_median,
    candidate_median,
    median_gain,
    rel_gain,
    order_bias_abs,
    wilcoxon_w_pos: w_pos,
    wilcoxon_w_neg: w_neg,
    wilcoxon_p_value: p_val,
    bootstrap_gain: boot,
    reason,
  }
}
