///|
/// Statistical feasibility and sample-size plan computed BEFORE executing an
/// expensive benchmark run (e.g. GPU/NPU kernels, CI microbenchmarks, LLM evals).
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct EvaluationPlan {
  protocol : String
  test_method : String
  effective_alpha : Double
  require_significance : Bool
  primary_cases : Int32
  planned_units : Int32
  warmup_drop : Int32
  effective_units : Int32
  min_required_units : Int32
  warmup_runs : Int32
  min_possible_p : Double
  min_possible_holm_p : Double
  significance_reachable : Bool
  min_reachable_units : Int32
  recommended_units : Int32
  estimated_command_runs : Int32
  recommended_command_runs : Int32
  warnings : Array[String]
  recommendation : String
}

///|
/// Minimum achievable two-sided Wilcoxon signed-rank p-value for `blocks`
/// non-zero, untied paired differences, using the **exact same** exact-DP vs.
/// continuity-corrected asymptotic dispatch as `wilcoxon_signed_rank`
/// (`blocks <= WILCOXON_EXACT_MAX_N` uses exact `2 / 2^blocks`; larger counts
/// use the continuity-corrected normal approximation).
pub fn wilcoxon_min_two_sided_p(blocks : Int32) -> Double {
  if blocks <= 0 {
    return 1.0
  }
  if blocks <= WILCOXON_EXACT_MAX_N {
    wilcoxon_exact_two_sided(blocks, 0)
  } else {
    let nd = blocks.to_double()
    let max_w = nd * (nd + 1.0) / 2.0
    wilcoxon_asymptotic_two_sided(blocks, max_w, 0.0)
  }
}

///|
/// Minimum achievable two-sided Mann-Whitney U p-value for `n_control` pooled
/// control samples vs `n_candidate` candidate samples with no ties, using the
/// **exact same** exact-DP vs. continuity-corrected asymptotic dispatch as
/// `mann_whitney_u` (`n_control * n_candidate <= MWU_EXACT_MAX_PRODUCT` uses
/// exact `2 / C(m + n, n)`; larger products use continuity-corrected normal).
pub fn mann_whitney_min_two_sided_p(
  n_control : Int32,
  n_candidate : Int32,
) -> Double {
  if n_control <= 0 || n_candidate <= 0 {
    return 1.0
  }
  let m = n_control.to_double()
  let n = n_candidate.to_double()
  if n_control * n_candidate <= MWU_EXACT_MAX_PRODUCT {
    let ln_comb = lgamma(m + n + 1.0) - lgamma(m + 1.0) - lgamma(n + 1.0)
    let p = 2.0 * @math.exp(-ln_comb)
    if p > 1.0 {
      1.0
    } else if p < 0.0 {
      0.0
    } else {
      p
    }
  } else {
    let total = m + n
    let mu = m * n / 2.0
    let variance = m * n * (total + 1.0) / 12.0
    if variance <= 0.0 {
      1.0
    } else {
      let z_eff = (m * n - mu - 0.5) / variance.sqrt()
      let raw_p = 2.0 * normal_sf(if z_eff < 0.0 { 0.0 } else { z_eff })
      if raw_p > 1.0 {
        1.0
      } else if raw_p < 0.0 {
        0.0
      } else {
        raw_p
      }
    }
  }
}

///|
/// Plan an `"abba"` (counterbalanced interleaved Wilcoxon) or `"aba"`
/// (3-window A1-B-A2 Mann-Whitney U) evaluation before spending compute.
///
/// - Uses the exact same exact-DP vs. asymptotic normal dispatch as the live
///   statistical engine (`WILCOXON_EXACT_MAX_N = 18`, `MWU_EXACT_MAX_PRODUCT = 400`).
/// - For `"aba"` with multiple `Primary` cases (`primary_cases >= 1`), accounts
///   for the first Holm-Bonferroni gate (`min(1, primary_cases * p_min) < alpha`)
///   assuming equal per-window sample counts across Primary cases.
/// - For `"abba"`, rejects `require_significance=false` because interleaved ABBA
///   always enforces Wilcoxon significance, and separates exact mathematical
///   `min_reachable_units` (allowing `|AB - BA| <= 1`, e.g. 9) from fully
///   balanced even `recommended_units` (e.g. 10).
/// - Explicitly separates raw captured units (`planned_units`), post-capture
///   `warmup_drop`, effective units (`effective_units`), and pre-run warmups
///   (`2*k + 2*w` ABBA, `3*k + 2*w` A-B-A per case). Reachability is a necessary
///   lower bound under untied all-win assumptions and does not guarantee promotion.
pub fn plan_statistical_evaluation(
  protocol~ : String = "abba",
  alpha~ : Double = 0.05,
  require_significance~ : Bool = true,
  planned_units~ : Int32 = 6,
  min_required_units~ : Int32 = 4,
  warmup_runs~ : Int32 = 1,
  warmup_drop~ : Int32 = 0,
  primary_cases~ : Int32 = 1,
) -> EvaluationPlan raise StatError {
  let proto = protocol.trim().to_lower().to_owned()
  if proto != "abba" && proto != "aba" {
    raise StatError::InvalidParameter(
      "protocol must be 'abba' or 'aba' (got '\{protocol}')",
    )
  }
  if !alpha.is_finite() || alpha <= 0.0 || alpha >= 1.0 {
    raise StatError::InvalidParameter("alpha must lie strictly in (0, 1)")
  }
  if planned_units <= 0 {
    raise StatError::InvalidParameter("planned_units must be > 0")
  }
  if min_required_units <= 0 {
    raise StatError::InvalidParameter("min_required_units must be > 0")
  }
  if warmup_runs < 0 {
    raise StatError::InvalidParameter("warmup_runs must be >= 0")
  }
  if warmup_drop < 0 {
    raise StatError::InvalidParameter("warmup_drop must be >= 0")
  }
  if primary_cases < 0 {
    raise StatError::InvalidParameter("primary_cases must be >= 0")
  }
  if proto == "abba" && !require_significance {
    raise StatError::InvalidParameter(
      "protocol 'abba' always enforces Wilcoxon significance testing and does not support require_significance=false; use protocol='aba' for threshold-only planning",
    )
  }
  let warnings : Array[String] = []
  if proto == "abba" {
    let eff_units = planned_units
    let min_p = wilcoxon_min_two_sided_p(eff_units)
    let test_method = if eff_units <= WILCOXON_EXACT_MAX_N {
      "wilcoxon_exact_dp (n<=\{WILCOXON_EXACT_MAX_N}, exact permutation incl. ties)"
    } else {
      "wilcoxon_asymptotic_cc (n>\{WILCOXON_EXACT_MAX_N}, assumes non-zero untied blocks)"
    }
    // Mathematical minimum reachable block count (allowing |AB - BA| <= 1, incl. odd counts like 9)
    let base_floor = if min_required_units < 2 { 2 } else { min_required_units }
    let mut min_reach = base_floor
    while min_reach < 200 && wilcoxon_min_two_sided_p(min_reach) >= alpha {
      min_reach += 1
    }
    // Fully balanced even recommendation (guaranteed reachable under the same engine dispatch)
    let next_even_reachable = (start : Int32) => {
      let mut cand = if start % 2 == 1 { start + 1 } else { start }
      while cand < 200 && wilcoxon_min_two_sided_p(cand) >= alpha {
        cand += 2
      }
      cand
    }
    let mut rec_units = next_even_reachable(min_reach)
    if planned_units > WILCOXON_EXACT_MAX_N && min_p >= alpha {
      rec_units = next_even_reachable(planned_units)
    } else if wilcoxon_min_two_sided_p(rec_units) > alpha * 0.5 {
      let wider = next_even_reachable(rec_units + 2)
      if wilcoxon_min_two_sided_p(wider) < alpha {
        rec_units = wider
      }
    }
    let sig_ok = eff_units >= min_required_units &&
      eff_units >= 2 &&
      min_p < alpha
    let est_runs = 2 * planned_units + 2 * warmup_runs
    let rec_runs = 2 * rec_units + 2 * warmup_runs
    if eff_units < min_required_units {
      warnings.push(
        "planned blocks (\{planned_units}) is below min_blocks (\{min_required_units}); evaluation will return InsufficientEvidence",
      )
    }
    if planned_units % 2 == 1 {
      warnings.push(
        "odd block count (\{planned_units}) is allowed (|AB - BA| = 1) but has slight AB/BA imbalance; prefer an even block count (\{rec_units}) for full counterbalance",
      )
    }
    if min_p >= alpha {
      if eff_units > WILCOXON_EXACT_MAX_N {
        warnings.push(
          "estimated insufficient ABBA blocks under non-zero, untied differences (\{planned_units} blocks at alpha=\{fmt_fixed(alpha, 6)}): asymptotic p_min=\{fmt_fixed(min_p, 6)} >= alpha (n>\{WILCOXON_EXACT_MAX_N} uses continuity-corrected asymptotic Wilcoxon; zero diffs or ties may shift the branch/variance; min reachable: \{min_reach}; balanced recommendation: \{rec_units} blocks / \{rec_runs} runs)",
        )
      } else {
        warnings.push(
          "significance is UNREACHABLE with \{planned_units} ABBA blocks at alpha=\{fmt_fixed(alpha, 6)}: exact p_min=\{fmt_fixed(min_p, 6)} >= alpha (min reachable: \{min_reach}; balanced recommendation: \{rec_units} blocks / \{rec_runs} runs)",
        )
      }
    }
    let recommendation = if !sig_ok {
      "Use --blocks \{rec_units} for a fully balanced run (mathematical minimum reachable: \{min_reach}) so Wilcoxon p_min=\{fmt_fixed(wilcoxon_min_two_sided_p(rec_units), 6)} < alpha=\{fmt_fixed(alpha, 6)} (estimated \{rec_runs} command runs incl. warmup; reachability is a necessary bound and does not guarantee promotion)."
    } else if planned_units % 2 == 1 ||
      (min_p > alpha * 0.5 && rec_units != planned_units) {
      "Reachable (p_min=\{fmt_fixed(min_p, 6)} < alpha=\{fmt_fixed(alpha, 6)}, min reachable: \{min_reach}), consider \{rec_units} balanced blocks (\{rec_runs} runs) for even AB/BA symmetry and tie/outlier margin."
    } else {
      "Plan is statistically feasible (\{test_method}): \{planned_units} ABBA blocks achieve p_min=\{fmt_fixed(min_p, 6)} < alpha=\{fmt_fixed(alpha, 6)} (min reachable: \{min_reach}; estimated \{est_runs} command runs incl. warmup; reachability does not guarantee promotion)."
    }
    {
      protocol: proto,
      test_method,
      effective_alpha: alpha,
      require_significance: true,
      primary_cases: 1,
      planned_units,
      warmup_drop: 0,
      effective_units: eff_units,
      min_required_units,
      warmup_runs,
      min_possible_p: min_p,
      min_possible_holm_p: min_p,
      significance_reachable: sig_ok,
      min_reachable_units: min_reach,
      recommended_units: rec_units,
      estimated_command_runs: est_runs,
      recommended_command_runs: rec_runs,
      warnings,
      recommendation,
    }
  } else {
    let eff_units = if planned_units > warmup_drop {
      planned_units - warmup_drop
    } else {
      0
    }
    let holm_mult = if primary_cases > 1 {
      primary_cases.to_double()
    } else {
      1.0
    }
    let min_p = if eff_units > 0 {
      mann_whitney_min_two_sided_p(2 * eff_units, eff_units)
    } else {
      1.0
    }
    let holm_min_p = if primary_cases >= 1 {
      Double::min(1.0, min_p * holm_mult)
    } else {
      min_p
    }
    let holm_p_for = (k : Int32) => {
      let raw = mann_whitney_min_two_sided_p(2 * k, k)
      if primary_cases >= 1 {
        Double::min(1.0, raw * holm_mult)
      } else {
        raw
      }
    }
    let holm_tag = if primary_cases > 1 {
      ", Holm-Bonferroni x\{primary_cases} Primary cases"
    } else if primary_cases == 0 {
      ", 0 Primary cases (no Primary Holm gate)"
    } else {
      ""
    }
    let test_method = if !require_significance {
      "threshold_only (require_significance=false; MAD noise floor & gain thresholds only)"
    } else if eff_units > 0 &&
      2 * eff_units * eff_units <= MWU_EXACT_MAX_PRODUCT {
      "mann_whitney_exact_dp (2*k^2<=\{MWU_EXACT_MAX_PRODUCT}, exact permutation incl. ties\{holm_tag})"
    } else {
      "mann_whitney_asymptotic_cc (2*k^2>\{MWU_EXACT_MAX_PRODUCT}, assumes untied windows\{holm_tag})"
    }
    let enforce_mwu = require_significance && primary_cases >= 1
    let mut min_eff = if min_required_units < 1 {
      1
    } else {
      min_required_units
    }
    if enforce_mwu {
      while min_eff < 200 && holm_p_for(min_eff) >= alpha {
        min_eff += 1
      }
    }
    let mut rec_eff = min_eff
    if enforce_mwu && holm_p_for(min_eff) > alpha * 0.5 {
      let mut cand = min_eff + 1
      while cand < 200 && holm_p_for(cand) >= alpha {
        cand += 1
      }
      if holm_p_for(cand) < alpha {
        rec_eff = cand
      }
    }
    let min_reach_raw = min_eff + warmup_drop
    let rec_raw = rec_eff + warmup_drop
    let sig_ok = eff_units >= min_required_units &&
      (!enforce_mwu || holm_min_p < alpha)
    // Matches exec-aba --order aba: 2*warmup_runs (A & B pre-warm) + 3*planned_units (A1, B, A2) per case
    let est_runs = 3 * planned_units + 2 * warmup_runs
    let rec_runs = 3 * rec_raw + 2 * warmup_runs
    if eff_units < min_required_units {
      warnings.push(
        "effective samples/window after warmup_drop=\{warmup_drop} is \{eff_units} (< min_samples_per_window=\{min_required_units}); evaluation will return InsufficientEvidence (need >= \{min_reach_raw} raw samples/window)",
      )
    }
    if enforce_mwu && eff_units >= min_required_units && holm_min_p >= alpha {
      let is_asymp = 2 * eff_units * eff_units > MWU_EXACT_MAX_PRODUCT
      let prefix = if is_asymp {
        "estimated insufficient samples under untied windows"
      } else {
        "significance is UNREACHABLE"
      }
      if primary_cases > 1 && min_p < alpha {
        warnings.push(
          "\{prefix} after Holm-Bonferroni across \{primary_cases} Primary cases with \{eff_units} effective samples/window (raw=\{planned_units}, warmup_drop=\{warmup_drop}) at alpha=\{fmt_fixed(alpha, 6)}: single-case p_min=\{fmt_fixed(min_p, 6)} but Holm-adjusted min p=\{fmt_fixed(holm_min_p, 6)} >= alpha (need >= \{min_reach_raw} raw/window; recommend \{rec_raw}/window / \{rec_runs} runs per case)",
        )
      } else {
        warnings.push(
          "\{prefix} with \{eff_units} effective samples/window (raw=\{planned_units}, warmup_drop=\{warmup_drop}) at alpha=\{fmt_fixed(alpha, 6)}: Mann-Whitney Holm p_min=\{fmt_fixed(holm_min_p, 6)} >= alpha (need >= \{min_reach_raw} raw/window; recommend \{rec_raw}/window / \{rec_runs} runs per case)",
        )
      }
    }
    let recommendation = if !sig_ok {
      if !require_significance {
        "Increase raw samples/window from \{planned_units} to \{min_reach_raw} (effective \{min_eff} after warmup_drop=\{warmup_drop}) to meet min_samples_per_window=\{min_required_units} (require_significance=false; estimated \{rec_runs} command runs per case incl. 2*warmup)."
      } else {
        "Increase raw samples/window from \{planned_units} to \{rec_raw} (effective \{rec_eff} after warmup_drop=\{warmup_drop}; minimum raw: \{min_reach_raw}) so Mann-Whitney Holm p_min=\{fmt_fixed(holm_p_for(rec_eff), 6)} < alpha=\{fmt_fixed(alpha, 6)} (estimated \{rec_runs} command runs per case incl. 2*warmup; reachability does not guarantee promotion)."
      }
    } else if !require_significance {
      "Plan meets minimum sample floor (require_significance=false; significance testing is disabled and only MAD noise floor & gain thresholds apply): \{planned_units} raw samples/window (\{eff_units} effective after warmup_drop=\{warmup_drop}, estimated \{est_runs} command runs per case incl. 2*warmup; informational single-case p_min=\{fmt_fixed(min_p, 6)})."
    } else if primary_cases == 0 {
      "Plan meets minimum sample floor with 0 Primary cases (no Primary Holm-Bonferroni p-value gate applies; suite-level Bootstrap CI still required under require_significance=true): \{planned_units} raw samples/window (\{eff_units} effective, estimated \{est_runs} command runs per case incl. 2*warmup)."
    } else {
      "Plan is statistically feasible (\{test_method}): \{planned_units} raw samples/window (\{eff_units} effective after warmup_drop=\{warmup_drop}) achieve Holm p_min=\{fmt_fixed(holm_min_p, 6)} < alpha=\{fmt_fixed(alpha, 6)} (estimated \{est_runs} command runs per case incl. 2*warmup; reachability does not guarantee promotion)."
    }
    {
      protocol: proto,
      test_method,
      effective_alpha: alpha,
      require_significance,
      primary_cases,
      planned_units,
      warmup_drop,
      effective_units: eff_units,
      min_required_units,
      warmup_runs,
      min_possible_p: min_p,
      min_possible_holm_p: holm_min_p,
      significance_reachable: sig_ok,
      min_reachable_units: min_reach_raw,
      recommended_units: rec_raw,
      estimated_command_runs: est_runs,
      recommended_command_runs: rec_runs,
      warnings,
      recommendation,
    }
  }
}
