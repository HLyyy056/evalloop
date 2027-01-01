///|
/// Null-hypothesis model for sequential paired `AB` / `BA` betting martingales.
///
/// - `ZeroMedianSign` (default): exact **directional** sign-based betting
///   martingales matching the discrete median definition
///   (`P(D > 0) <= 1/2` on the superiority side and `P(D < 0) <= 1/2` on the
///   regression side), valid for **all** zero-median distributions with
///   arbitrary tie mass (`P(D = 0) ∈ [0, 1]`) and arbitrary skewness — no
///   symmetry or no-ties assumption.
///   Note: this tests the zero-**median** null (`P(D > 0) <= 1/2` and
///   `P(D < 0) <= 1/2`), NOT asymmetric zero-mean distributions whose median
///   is strictly non-zero (e.g. `P(D=+1)=0.90, P(D=-9)=0.10`).
/// - `SymmetricDifference` (explicit opt-in): magnitude-aware odd transform
///   `d / (|d| + 0.25 * s_prev)` valid ONLY when paired differences are
///   conditionally symmetric around `0`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum SequentialNullModel {
  ZeroMedianSign
  SymmetricDifference
}

///|
/// Verdict emitted by an always-valid sequential betting martingale test.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum SequentialVerdict {
  Continue
  EarlyStopPromote
  EarlyStopRegress
  EarlyStopFutility
}

///|
/// Single chronological paired binary outcome (e.g. one LLM/RAG question or
/// unit test executed on both baseline and candidate).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PairedBinaryItem {
  item_id : String
  baseline_passed : Bool
  candidate_passed : Bool
}

///|
/// Complete anytime-valid sequential evaluation result backed by Ville's
/// inequality (`P_H0(exists t: E_t >= 2 / alpha) <= alpha / 2` per side,
/// bounding two-sided continuous-peeking Type-I error by `alpha`).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SequentialResult {
  verdict : SequentialVerdict
  null_model : String
  observations : Int32
  informative_observations : Int32
  alpha : Double
  futility_beta : Double
  e_value_superiority : Double
  max_e_value_superiority : Double
  e_value_regression : Double
  e_value_futility : Double
  always_valid_p_superiority : Double
  always_valid_p_regression : Double
  always_valid_p_futility : Double
  point_gain : Double
  point_rel_gain : Double
  e_trajectory : Array[Double]
  diff_autocorr_lag1 : Double?
  dependence_warning : Bool?
  confirmation_recommended : Bool?
  assumption_note : String?
  reason : String
}

///|
/// Compute lag-1 serial autocorrelation diagnostic and explicit applicability
/// note for sequential betting martingale streams.
fn seq_dependence_diagnostics(
  diffs : ArrayView[Double],
) -> (Double, Bool, String) {
  let n = diffs.length()
  let r1 = autocorr_lag1(diffs) catch { _ => 0.0 }
  let thr = if n > 0 {
    Double::max(0.25, 1.96 / n.to_double().sqrt())
  } else {
    1.0
  }
  let warn = n >= 10 && r1 > thr
  let base_note = "Requires conditional zero-median increments (P(D_t > 0 | F_{t-1}) <= 1/2 for superiority, P(D_t < 0 | F_{t-1}) <= 1/2 for regression) — IID independent sampling units suffice; early stops before 10 blocks cannot rule out serial dependence, so pair early stops with require_confirmation_run=true for serially correlated workloads."
  let note = if warn {
    "WARNING: positive lag-1 autocorrelation detected (r1=\{fmt_fixed(r1, 3)} > \{fmt_fixed(thr, 3)}, n=\{n}); conditional independence may be violated and anytime-valid Type-I bounds can inflate — verify with independent samples. \{base_note}"
  } else {
    base_note
  }
  (r1, warn, note)
}

///|
const SEQ_MAX_EXP_LOG : Double = 345.38776394910684

///|
const SEQ_MIN_EXP_LOG : Double = -700.0

///|
fn seq_safe_exp(log_val : Double) -> Double {
  if !log_val.is_finite() {
    if log_val > 0.0 {
      1.0e150
    } else {
      0.0
    }
  } else if log_val >= SEQ_MAX_EXP_LOG {
    1.0e150
  } else if log_val <= SEQ_MIN_EXP_LOG {
    0.0
  } else {
    @math.exp(log_val)
  }
}

///|
/// Log of equal-weight mixture `mean_k exp(log_vals[k])` without overflow.
fn seq_log_mixture(log_vals : ArrayView[Double]) -> Double {
  let k = log_vals.length()
  if k == 0 {
    return 0.0
  }
  let mut max_v = log_vals[0]
  for v in log_vals {
    if v > max_v {
      max_v = v
    }
  }
  if !max_v.is_finite() {
    return max_v
  }
  let mut sum_exp = 0.0
  for v in log_vals {
    let diff = v - max_v
    if diff > SEQ_MIN_EXP_LOG {
      sum_exp += @math.exp(diff)
    }
  }
  max_v + @math.ln(sum_exp) - @math.ln(k.to_double())
}

///|
fn seq_always_valid_p(log_e : Double, sides : Double) -> Double {
  let log_sides = @math.ln(sides)
  if log_e <= log_sides {
    1.0
  } else {
    let p = seq_safe_exp(log_sides - log_e)
    if p > 1.0 {
      1.0
    } else if p < 0.0 {
      0.0
    } else {
      p
    }
  }
}

///|
/// Predictable odd, strictly increasing, bounded transform mapping a real
/// difference `x` into `(-1, 1)` using ONLY `|x_j|` from strictly prior steps.
fn seq_predictable_unit(x : Double, prior_abs : Array[Double]) -> Double {
  let u = if prior_abs.is_empty() {
    if x > 0.0 {
      1.0
    } else if x < 0.0 {
      -1.0
    } else {
      0.0
    }
  } else {
    let sorted = prior_abs.copy()
    sorted.sort()
    let s_prev = Double::max(quantile_sorted(sorted, 0.5), 1.0e-12)
    x / (x.abs() + 0.25 * s_prev)
  }
  if x != 0.0 {
    prior_abs.push(x.abs())
  }
  if u >= 1.0 {
    0.999999999999
  } else if u <= -1.0 {
    -0.999999999999
  } else {
    u
  }
}

///|
fn seq_validate_common(
  alpha : Double,
  futility_beta : Double,
  min_abs_gain : Double,
) -> Unit raise StatError {
  if !alpha.is_finite() || alpha <= 0.0 || alpha >= 1.0 {
    raise StatError::InvalidParameter("alpha must lie strictly in (0, 1)")
  }
  if !futility_beta.is_finite() || futility_beta <= 0.0 || futility_beta >= 1.0 {
    raise StatError::InvalidParameter(
      "futility_beta must lie strictly in (0, 1)",
    )
  }
  if !min_abs_gain.is_finite() || min_abs_gain < 0.0 {
    raise StatError::InvalidParameter("min_abs_gain must be finite and >= 0")
  }
}

///|
/// Exact directional sign transform for the `ZeroMedianSign` superiority e-process.
/// Maps `d > 0.0` to `+1.0` and all non-positive outcomes (including ties `d == 0.0`)
/// to `-1.0`, so `E[1 + lam * u_sup | F_{i-1}] = 1 + lam * (2 * P(D_i > 0) - 1) <= 1`
/// under `P(D_i > 0 | F_{i-1}) <= 1/2` for arbitrary tie mass and skewness.
fn seq_sign_sup_unit(x : Double) -> Double {
  if x > 0.0 {
    1.0
  } else {
    -1.0
  }
}

///|
/// Exact directional sign transform for the `ZeroMedianSign` regression e-process.
/// Maps `d < 0.0` to `+1.0` and all non-negative outcomes (including ties `d == 0.0`)
/// to `-1.0`, so `E[1 + lam * u_reg | F_{i-1}] = 1 + lam * (2 * P(D_i < 0) - 1) <= 1`
/// under `P(D_i < 0 | F_{i-1}) <= 1/2` for arbitrary tie mass and skewness.
fn seq_sign_reg_unit(x : Double) -> Double {
  if x < 0.0 {
    1.0
  } else {
    -1.0
  }
}

///|
/// Exact conservative sign transform for `ZeroMedianSign` futility tests.
/// Maps `gap <= 0.0` (`d >= target`) to `-1.0` so discrete point mass at
/// `d == target` still preserves `E[1 + lam * u] <= 1` under `P(d >= target) >= 0.5`.
fn seq_sign_futility_unit(gap : Double) -> Double {
  if gap > 0.0 {
    1.0
  } else {
    -1.0
  }
}

///|
/// Evaluate a chronological stream of paired `AB` / `BA` blocks using
/// always-valid betting martingale e-processes.
///
/// Safe under arbitrary continuous peeking (Ville's inequality guarantees
/// two-sided false promotion + false regression probability `<= alpha`).
/// Default `null_model = ZeroMedianSign` is distribution-free for **all**
/// zero-median distributions (including skewed and heavy-tailed differences).
/// Opting into `SymmetricDifference` requires conditionally symmetric paired
/// differences around `0`.
/// Includes independent order-balance and order-bias guardrails so raising
/// `min_abs_gain` or `min_rel_gain` never turns a non-promoted candidate into
/// `EarlyStopPromote`.
pub fn evaluate_sequential_paired(
  blocks : ArrayView[InterleavedBlock],
  direction~ : MetricDirection = LowerIsBetter,
  null_model~ : SequentialNullModel = ZeroMedianSign,
  alpha~ : Double = 0.05,
  futility_beta~ : Double = 0.05,
  min_abs_gain~ : Double = 0.0,
  min_rel_gain~ : Double = 0.0,
  min_blocks~ : Int32 = 4,
) -> SequentialResult raise StatError {
  if blocks.is_empty() {
    raise StatError::EmptySamples
  }
  seq_validate_common(alpha, futility_beta, min_abs_gain)
  if !min_rel_gain.is_finite() ||
    min_rel_gain < 0.0 ||
    (direction is LowerIsBetter && min_rel_gain >= 1.0) {
    raise StatError::InvalidParameter(
      "min_rel_gain must be finite, >= 0, and < 1 for LowerIsBetter",
    )
  }
  if min_blocks < 2 {
    raise StatError::InvalidParameter("min_blocks must be >= 2")
  }
  let lambdas : Array[Double] = [0.15, 0.35, 0.55, 0.75, 0.88]
  let k_len = lambdas.length()
  let log_sup : Array[Double] = Array::make(k_len, 0.0)
  let log_reg : Array[Double] = Array::make(k_len, 0.0)
  let log_fut_abs : Array[Double] = Array::make(k_len, 0.0)
  let log_fut_rel : Array[Double] = Array::make(k_len, 0.0)
  let prior_abs : Array[Double] = []
  let prior_fut_abs : Array[Double] = []
  let prior_fut_rel : Array[Double] = []
  let seen_ids : Map[Int32, Bool] = Map([])
  let baselines : Array[Double] = Array(capacity=blocks.length())
  let gains : Array[Double] = Array(capacity=blocks.length())
  let ab_gains : Array[Double] = []
  let ba_gains : Array[Double] = []
  let e_trajectory : Array[Double] = Array(capacity=blocks.length())
  let mut ab_count = 0
  let mut ba_count = 0
  let mut informative = 0
  let mut max_log_sup = 0.0
  let mut rel_active = min_rel_gain > 0.0
  let abs_active = min_abs_gain > 0.0
  for i, b in blocks {
    if seen_ids.contains(b.block_id) {
      raise StatError::InvalidConfig(
        "duplicate block_id \{b.block_id} in sequential paired evaluation",
      )
    }
    seen_ids[b.block_id] = true
    if !b.baseline_value.is_finite() || !b.candidate_value.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    let ord = b.order.trim().to_upper()
    if ord != "AB" && ord != "BA" {
      raise StatError::InvalidConfig(
        "invalid block order '\{b.order}' at block_id \{b.block_id}; expected 'AB' or 'BA'",
      )
    }
    let d_i = signed_gain(b.baseline_value, b.candidate_value, direction)
    baselines.push(b.baseline_value)
    gains.push(d_i)
    if ord == "AB" {
      ab_count += 1
      ab_gains.push(d_i)
    } else {
      ba_count += 1
      ba_gains.push(d_i)
    }
    if d_i != 0.0 {
      informative += 1
    }
    match null_model {
      ZeroMedianSign => {
        let u_sup = seq_sign_sup_unit(d_i)
        let u_reg = seq_sign_reg_unit(d_i)
        for k in 0..<k_len {
          let lam = lambdas[k]
          log_sup[k] += @math.ln(1.0 + lam * u_sup)
          log_reg[k] += @math.ln(1.0 + lam * u_reg)
        }
      }
      SymmetricDifference => {
        let u_i = seq_predictable_unit(d_i, prior_abs)
        for k in 0..<k_len {
          let lam = lambdas[k]
          log_sup[k] += @math.ln(1.0 + lam * u_i)
          log_reg[k] += @math.ln(1.0 - lam * u_i)
        }
      }
    }
    if abs_active {
      let gap_abs = min_abs_gain - d_i
      let u_fa = match null_model {
        ZeroMedianSign => seq_sign_futility_unit(gap_abs)
        SymmetricDifference => seq_predictable_unit(gap_abs, prior_fut_abs)
      }
      for k in 0..<k_len {
        log_fut_abs[k] += @math.ln(1.0 + lambdas[k] * u_fa)
      }
    }
    if rel_active {
      if b.baseline_value <= 0.0 {
        rel_active = false
      } else {
        let gap_rel = match direction {
          LowerIsBetter =>
            b.candidate_value - (1.0 - min_rel_gain) * b.baseline_value
          HigherIsBetter =>
            (1.0 + min_rel_gain) * b.baseline_value - b.candidate_value
        }
        let u_fr = match null_model {
          ZeroMedianSign => seq_sign_futility_unit(gap_rel)
          SymmetricDifference => seq_predictable_unit(gap_rel, prior_fut_rel)
        }
        for k in 0..<k_len {
          log_fut_rel[k] += @math.ln(1.0 + lambdas[k] * u_fr)
        }
      }
    }
    let cur_log_sup = seq_log_mixture(log_sup)
    if cur_log_sup > max_log_sup {
      max_log_sup = cur_log_sup
    }
    e_trajectory.push(seq_safe_exp(cur_log_sup))
  }
  let log_e_sup = seq_log_mixture(log_sup)
  let log_e_reg = seq_log_mixture(log_reg)
  let futility_active = abs_active || rel_active
  let log_e_fut = if abs_active && rel_active {
    Double::max(seq_log_mixture(log_fut_abs), seq_log_mixture(log_fut_rel)) -
    @math.ln(2.0)
  } else if abs_active {
    seq_log_mixture(log_fut_abs)
  } else if rel_active {
    seq_log_mixture(log_fut_rel)
  } else {
    0.0
  }
  let base_med = median(baselines)
  let median_gain = median(gains)
  let rel_gain = median_gain / Double::max(base_med.abs(), 1.0e-12)
  let n = blocks.length()
  let min_ord = if ab_count < ba_count { ab_count } else { ba_count }
  let max_ord = if ab_count > ba_count { ab_count } else { ba_count }
  let imbalanced = n >= 4 && min_ord * 3 < max_ord
  let e_sup = seq_safe_exp(log_e_sup)
  let max_e_sup = seq_safe_exp(max_log_sup)
  let e_reg = seq_safe_exp(log_e_reg)
  let e_fut = if futility_active { seq_safe_exp(log_e_fut) } else { 1.0 }
  let p_sup = seq_always_valid_p(log_e_sup, 2.0)
  let p_reg = seq_always_valid_p(log_e_reg, 2.0)
  let p_fut = if futility_active {
    seq_always_valid_p(log_e_fut, 1.0)
  } else {
    1.0
  }
  let log_eff_thr = @math.ln(2.0 / alpha)
  let log_fut_thr = @math.ln(1.0 / futility_beta)
  let min_effect = Double::max(min_abs_gain, base_med.abs() * min_rel_gain)
  let (verdict, reason) = if n < min_blocks {
    (
      SequentialVerdict::Continue,
      "collected \{n} blocks (< min_blocks=\{min_blocks}); continue sampling",
    )
  } else if ab_count == 0 || ba_count == 0 {
    (
      SequentialVerdict::Continue,
      "requires both AB and BA block orders before stopping (AB=\{ab_count}, BA=\{ba_count})",
    )
  } else if imbalanced {
    (
      SequentialVerdict::Continue,
      "block orders heavily imbalanced (AB=\{ab_count}, BA=\{ba_count}); collect counterbalanced blocks",
    )
  } else {
    let ab_med = median(ab_gains)
    let ba_med = median(ba_gains)
    let order_bias_abs = (ab_med - ba_med).abs()
    // Independent order-bias guardrail (not coupled to min_abs_gain/min_rel_gain)
    // to preserve strict threshold monotonicity.
    let has_order_bias = order_bias_abs > median_gain.abs() * 0.5 &&
      order_bias_abs > base_med.abs() * 0.01
    if log_e_reg >= log_eff_thr && median_gain < 0.0 {
      (
        SequentialVerdict::EarlyStopRegress,
        "always-valid regression e-value \{fmt_fixed(e_reg, 2)} crossed 2/alpha (p_av=\{fmt_fixed(p_reg, 5)}); median gain \{fmt_pct(rel_gain)}",
      )
    } else if log_e_sup >= log_eff_thr &&
      !has_order_bias &&
      median_gain > 0.0 &&
      median_gain >= min_effect {
      (
        SequentialVerdict::EarlyStopPromote,
        "always-valid superiority e-value \{fmt_fixed(e_sup, 2)} crossed 2/alpha (p_av=\{fmt_fixed(p_sup, 5)}); median gain \{fmt_pct(rel_gain)}",
      )
    } else if futility_active &&
      log_e_fut >= log_fut_thr &&
      median_gain < min_effect {
      (
        SequentialVerdict::EarlyStopFutility,
        "always-valid futility e-value \{fmt_fixed(e_fut, 2)} crossed 1/beta (p_fut=\{fmt_fixed(p_fut, 5)}); median gain \{fmt_pct(rel_gain)} below minimum target",
      )
    } else if log_e_sup >= log_eff_thr && has_order_bias {
      (
        SequentialVerdict::Continue,
        "superiority e-value \{fmt_fixed(e_sup, 2)} crossed threshold but AB/BA order bias (\{fmt_fixed(order_bias_abs, 4)}) is significant; continue collecting balanced blocks",
      )
    } else {
      (
        SequentialVerdict::Continue,
        "evidence still accumulating (E_sup=\{fmt_fixed(e_sup, 2)}, E_reg=\{fmt_fixed(e_reg, 2)}, E_fut=\{fmt_fixed(e_fut, 2)}, gain=\{fmt_pct(rel_gain)})",
      )
    }
  }
  let null_model_label = match null_model {
    ZeroMedianSign => "zero_median_sign"
    SymmetricDifference => "symmetric_difference"
  }
  let (diff_r1, dep_warn, dep_note) = seq_dependence_diagnostics(gains)
  let confirm_rec = verdict is EarlyStopPromote && (n < 10 || dep_warn)
  {
    verdict,
    null_model: null_model_label,
    observations: n,
    informative_observations: informative,
    alpha,
    futility_beta,
    e_value_superiority: e_sup,
    max_e_value_superiority: max_e_sup,
    e_value_regression: e_reg,
    e_value_futility: e_fut,
    always_valid_p_superiority: p_sup,
    always_valid_p_regression: p_reg,
    always_valid_p_futility: p_fut,
    point_gain: median_gain,
    point_rel_gain: rel_gain,
    e_trajectory,
    diff_autocorr_lag1: Some(diff_r1),
    dependence_warning: Some(dep_warn),
    confirmation_recommended: Some(confirm_rec),
    assumption_note: Some(dep_note),
    reason,
  }
}

///|
/// Evaluate a chronological stream of paired binary outcomes (e.g. LLM/RAG
/// question pass/fail) using exact anytime-valid betting martingales.
pub fn evaluate_sequential_paired_binary(
  items : ArrayView[PairedBinaryItem],
  alpha~ : Double = 0.05,
  futility_beta~ : Double = 0.05,
  min_abs_gain~ : Double = 0.0,
  min_items~ : Int32 = 20,
) -> SequentialResult raise StatError {
  if items.is_empty() {
    raise StatError::EmptySamples
  }
  seq_validate_common(alpha, futility_beta, min_abs_gain)
  if min_abs_gain >= 1.0 {
    raise StatError::InvalidParameter("min_abs_gain must be < 1.0")
  }
  if min_items < 4 {
    raise StatError::InvalidParameter("min_items must be >= 4")
  }
  let lambdas : Array[Double] = [0.15, 0.35, 0.55, 0.75, 0.88]
  let fut_lambdas : Array[Double] = [0.05, 0.15, 0.30, 0.50, 0.75]
  let k_len = lambdas.length()
  let f_len = fut_lambdas.length()
  let log_sup : Array[Double] = Array::make(k_len, 0.0)
  let log_reg : Array[Double] = Array::make(k_len, 0.0)
  let log_fut : Array[Double] = Array::make(f_len, 0.0)
  let seen_ids : Map[String, Bool] = Map([])
  let e_trajectory : Array[Double] = Array(capacity=items.length())
  let ys : Array[Double] = Array(capacity=items.length())
  let mut base_pass = 0
  let mut cand_pass = 0
  let mut informative = 0
  let mut max_log_sup = 0.0
  let fut_active = min_abs_gain > 0.0
  let fut_scale = if fut_active { 1.0 / (1.0 - min_abs_gain) } else { 0.0 }
  for item in items {
    if item.item_id.trim().is_empty() {
      raise StatError::InvalidConfig("item_id must be non-empty")
    }
    if seen_ids.contains(item.item_id) {
      raise StatError::InvalidConfig(
        "duplicate item_id '\{item.item_id}' in sequential paired binary evaluation",
      )
    }
    seen_ids[item.item_id] = true
    let bv = if item.baseline_passed { 1.0 } else { 0.0 }
    let cv = if item.candidate_passed { 1.0 } else { 0.0 }
    if item.baseline_passed {
      base_pass += 1
    }
    if item.candidate_passed {
      cand_pass += 1
    }
    let y_i = cv - bv
    ys.push(y_i)
    if y_i != 0.0 {
      informative += 1
      for k in 0..<k_len {
        let lam = lambdas[k]
        log_sup[k] += @math.ln(1.0 + lam * y_i)
        log_reg[k] += @math.ln(1.0 - lam * y_i)
      }
    }
    if fut_active {
      let gap = min_abs_gain - y_i
      for k in 0..<f_len {
        let mu_k = fut_lambdas[k] * fut_scale
        log_fut[k] += @math.ln(1.0 + mu_k * gap)
      }
    }
    let cur_log_sup = seq_log_mixture(log_sup)
    if cur_log_sup > max_log_sup {
      max_log_sup = cur_log_sup
    }
    e_trajectory.push(seq_safe_exp(cur_log_sup))
  }
  let n = items.length()
  let nd = n.to_double()
  let base_rate = base_pass.to_double() / nd
  let cand_rate = cand_pass.to_double() / nd
  let diff = cand_rate - base_rate
  let rel_gain = if base_rate > 1.0e-12 { diff / base_rate } else { 0.0 }
  let log_e_sup = seq_log_mixture(log_sup)
  let log_e_reg = seq_log_mixture(log_reg)
  let log_e_fut = if fut_active { seq_log_mixture(log_fut) } else { 0.0 }
  let e_sup = seq_safe_exp(log_e_sup)
  let max_e_sup = seq_safe_exp(max_log_sup)
  let e_reg = seq_safe_exp(log_e_reg)
  let e_fut = if fut_active { seq_safe_exp(log_e_fut) } else { 1.0 }
  let p_sup = seq_always_valid_p(log_e_sup, 2.0)
  let p_reg = seq_always_valid_p(log_e_reg, 2.0)
  let p_fut = if fut_active { seq_always_valid_p(log_e_fut, 1.0) } else { 1.0 }
  let log_eff_thr = @math.ln(2.0 / alpha)
  let log_fut_thr = @math.ln(1.0 / futility_beta)
  let (verdict, reason) = if n < min_items {
    (
      SequentialVerdict::Continue,
      "collected \{n} items (< min_items=\{min_items}); continue evaluating",
    )
  } else if log_e_reg >= log_eff_thr && diff < 0.0 {
    (
      SequentialVerdict::EarlyStopRegress,
      "always-valid regression e-value \{fmt_fixed(e_reg, 2)} crossed 2/alpha (p_av=\{fmt_fixed(p_reg, 5)}); pass-rate diff \{fmt_pct(diff)}",
    )
  } else if log_e_sup >= log_eff_thr && diff >= min_abs_gain {
    (
      SequentialVerdict::EarlyStopPromote,
      "always-valid superiority e-value \{fmt_fixed(e_sup, 2)} crossed 2/alpha (p_av=\{fmt_fixed(p_sup, 5)}); pass-rate diff \{fmt_pct(diff)}",
    )
  } else if fut_active && log_e_fut >= log_fut_thr && diff < min_abs_gain {
    (
      SequentialVerdict::EarlyStopFutility,
      "always-valid futility e-value \{fmt_fixed(e_fut, 2)} crossed 1/beta (p_fut=\{fmt_fixed(p_fut, 5)}); pass-rate diff \{fmt_pct(diff)} below min_abs_gain",
    )
  } else {
    (
      SequentialVerdict::Continue,
      "evidence still accumulating (E_sup=\{fmt_fixed(e_sup, 2)}, E_reg=\{fmt_fixed(e_reg, 2)}, E_fut=\{fmt_fixed(e_fut, 2)}, diff=\{fmt_pct(diff)})",
    )
  }
  let (diff_r1, dep_warn, dep_note) = seq_dependence_diagnostics(ys)
  let confirm_rec = verdict is EarlyStopPromote && (n < 10 || dep_warn)
  {
    verdict,
    null_model: "paired_binary_zero_diff",
    observations: n,
    informative_observations: informative,
    alpha,
    futility_beta,
    e_value_superiority: e_sup,
    max_e_value_superiority: max_e_sup,
    e_value_regression: e_reg,
    e_value_futility: e_fut,
    always_valid_p_superiority: p_sup,
    always_valid_p_regression: p_reg,
    always_valid_p_futility: p_fut,
    point_gain: diff,
    point_rel_gain: rel_gain,
    e_trajectory,
    diff_autocorr_lag1: Some(diff_r1),
    dependence_warning: Some(dep_warn),
    confirmation_recommended: Some(confirm_rec),
    assumption_note: Some(dep_note),
    reason,
  }
}
