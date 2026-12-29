///|
/// Alternative hypothesis for two-sample non-parametric tests.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum Alternative {
  TwoSided
  Less
  Greater
}

///|
/// Result of a Mann-Whitney U rank-sum test.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct MannWhitneyResult {
  u1 : Double
  u2 : Double
  z_score : Double
  p_value : Double
  exact_p_value : Double?
  effective_p_value : Double
  rank_biserial : Double
  hodges_lehmann_shift : Double
  has_ties : Bool
  n1 : Int32
  n2 : Int32
}

///|
/// High-precision complementary error function `erfc(x)` using W. J. Cody's
/// rational Chebyshev approximation (accurate to ~1e-15 across IEEE-754 Double).
pub fn erfc(x : Double) -> Double {
  if x.is_nan() {
    return x
  }
  let ax = x.abs()
  if ax > 27.0 {
    return if x > 0.0 { 0.0 } else { 2.0 }
  }
  if ax <= 0.46875 {
    let ysq = ax * ax
    let a0 = 3.16112374387056560e00
    let a1 = 1.13864154151050156e02
    let a2 = 3.77485237685302021e02
    let a3 = 3.20937758913846947e03
    let a4 = 1.85777706184603153e-1
    let b0 = 2.36012909523441209e01
    let b1 = 2.44024637934444173e02
    let b2 = 1.28261652607737228e03
    let b3 = 2.84423683343917062e03
    let num = (((a4 * ysq + a0) * ysq + a1) * ysq + a2) * ysq + a3
    let den = (((ysq + b0) * ysq + b1) * ysq + b2) * ysq + b3
    let erf_val = x * num / den
    return 1.0 - erf_val
  }
  let res = if ax <= 4.0 {
    let c0 = 5.64188496988670089e-1
    let c1 = 8.88314979438837594e00
    let c2 = 6.61191906371416295e01
    let c3 = 2.98635138197400131e02
    let c4 = 8.81952221241769090e02
    let c5 = 1.71204761263407058e03
    let c6 = 2.05107837782607147e03
    let c7 = 1.23033935479799725e03
    let c8 = 2.15311535474403846e-8
    let d0 = 1.57449261107098347e01
    let d1 = 1.17693950891312499e02
    let d2 = 5.37181101862009858e02
    let d3 = 1.62138957456669019e03
    let d4 = 3.29079923573345963e03
    let d5 = 4.36261909014324716e03
    let d6 = 3.43936767414372164e03
    let d7 = 1.23033935480374942e03
    let num = (
        (
          (((((c8 * ax + c0) * ax + c1) * ax + c2) * ax + c3) * ax + c4) * ax +
          c5
        ) *
        ax +
        c6
      ) *
      ax +
      c7
    let den = (
        ((((((ax + d0) * ax + d1) * ax + d2) * ax + d3) * ax + d4) * ax + d5) *
        ax +
        d6
      ) *
      ax +
      d7
    let ysq = @math.floor(ax * 16.0) / 16.0
    let del = (ax - ysq) * (ax + ysq)
    @math.exp(-ysq * ysq) * @math.exp(-del) * (num / den)
  } else {
    let inv = 1.0 / (ax * ax)
    let p0 = 3.05326634961232344e-1
    let p1 = 3.60344899949804439e-1
    let p2 = 1.25781726111229246e-1
    let p3 = 1.60837851487422766e-2
    let p4 = 6.58749161529837803e-4
    let p5 = 1.63153871373020978e-2
    let q0 = 2.56852019228982242e00
    let q1 = 1.87295284992346047e00
    let q2 = 5.27905102951428412e-1
    let q3 = 6.05183413124413191e-2
    let q4 = 2.33520497626869185e-3
    let num = ((((p5 * inv + p0) * inv + p1) * inv + p2) * inv + p3) * inv + p4
    let den = ((((inv + q0) * inv + q1) * inv + q2) * inv + q3) * inv + q4
    let r = 0.56418958354775628695 - inv * num / den
    let ysq = @math.floor(ax * 16.0) / 16.0
    let del = (ax - ysq) * (ax + ysq)
    @math.exp(-ysq * ysq) * @math.exp(-del) * r / ax
  }
  if x < 0.0 {
    2.0 - res
  } else {
    res
  }
}

///|
/// Standard normal survival function `P(Z > z)`.
pub fn normal_sf(z : Double) -> Double {
  0.5 * erfc(z / 2.0.sqrt())
}

///|
/// Standard normal cumulative distribution function `P(Z <= z)`.
pub fn normal_cdf(z : Double) -> Double {
  0.5 * erfc(-z / 2.0.sqrt())
}

///|
/// Maximum sample-size product `n1 * n2` for exact DP Mann-Whitney U p-values
/// (both untied partition DP and tie-aware exact permutation DP; above this
/// threshold, continuity-corrected normal approximation is used). Shared with
/// the sample-size planner.
pub const MWU_EXACT_MAX_PRODUCT : Int32 = 400

///|
/// Exact cumulative distribution `P(U <= u)` under the null hypothesis with no
/// ties, computed via dynamic programming on partition counts.
fn mann_whitney_exact_cdf(n1 : Int32, n2 : Int32, u_int : Int32) -> Double {
  let max_u = n1 * n2
  if u_int < 0 {
    return 0.0
  }
  if u_int >= max_u {
    return 1.0
  }
  let rows = n1 + 1
  let cols = u_int + 1
  let dp : Array[Array[Double]] = Array::makei(rows, _ => Array::make(cols, 0.0))
  dp[0][0] = 1.0
  let total_n = n1 + n2
  for i in 1..<=total_n {
    let k_hi = if i < n1 { i } else { n1 }
    let mut k = k_hi
    while k >= 1 {
      let unchosen = i - k
      if unchosen <= n2 {
        let mut s = u_int
        while s >= unchosen {
          dp[k][s] += dp[k - 1][s - unchosen]
          s -= 1
        }
      }
      k -= 1
    }
  }
  let k_min = if n1 < n2 { n1 } else { n2 }
  let mut denom = 1.0
  for i in 1..<=k_min {
    denom = denom * (total_n - k_min + i).to_double() / i.to_double()
  }
  let mut favorable = 0.0
  for s in 0..<=u_int {
    favorable += dp[n1][s]
  }
  let p = favorable / denom
  if p > 1.0 {
    1.0
  } else if p < 0.0 {
    0.0
  } else {
    p
  }
}

///|
/// Exact permutation p-value for Mann-Whitney U with arbitrary ties when
/// `n1 * n2 <= MWU_EXACT_MAX_PRODUCT`.
///
/// Uses exact doubled mid-ranks (`2 * avg_rank = i + 1 + j`, always an integer)
/// and runs subset-sum DP over the smaller group `m = min(n1, n2)` with
/// shifted non-negative weights `w[k] = doubled_ranks[k] - r_min`.
/// Since `m <= 20` and `max_s <= m * (2 * n_large + m - 1) <= 1200`, the DP
/// table stays compact (`<= 25,221` cells) and all combination counts are exact
/// in IEEE-754 `Double` (`<= C(40, 20) < 2^53`).
/// Matches `scipy.stats.mannwhitneyu(..., method=PermutationMethod(n_resamples=inf))`.
fn mann_whitney_exact_permutation_p(
  doubled_ranks : Array[Int32],
  n1 : Int32,
  n2 : Int32,
  obs_dr1 : Int32,
  alternative : Alternative,
) -> Double {
  let total = doubled_ranks.length()
  if total == 0 || n1 <= 0 || n2 <= 0 {
    return 1.0
  }
  let r_min = doubled_ranks[0]
  let w : Array[Int32] = Array::makei(total, i => doubled_ranks[i] - r_min)
  let flip = n2 < n1
  let m = if flip { n2 } else { n1 }
  let total_dr = total * (total + 1)
  let obs_dr_target = if flip { total_dr - obs_dr1 } else { obs_dr1 }
  let obs_s = obs_dr_target - m * r_min
  let mut max_s = 0
  for i in (total - m)..<total {
    max_s += w[i]
  }
  if max_s <= 0 {
    return 1.0
  }
  let dp : Array[Array[Double]] = Array::makei(m + 1, _ => {
    Array::make(max_s + 1, 0.0)
  })
  dp[0][0] = 1.0
  let mut cur_max = 0
  for idx in 0..<total {
    let wi = w[idx]
    let next_max = cur_max + wi
    let cap_s = if next_max < max_s { next_max } else { max_s }
    let k_hi = if idx + 1 < m { idx + 1 } else { m }
    let mut k = k_hi
    while k >= 1 {
      let prev = dp[k - 1]
      let cur = dp[k]
      let mut s = cap_s
      while s >= wi {
        let v = prev[s - wi]
        if v != 0.0 {
          cur[s] += v
        }
        s -= 1
      }
      k -= 1
    }
    cur_max = cap_s
  }
  let row = dp[m]
  let mut total_comb = 0.0
  let mut fav_le = 0.0
  let mut fav_ge = 0.0
  for s in 0..<=max_s {
    let c = row[s]
    total_comb += c
    if s <= obs_s {
      fav_le += c
    }
    if s >= obs_s {
      fav_ge += c
    }
  }
  if total_comb <= 0.0 {
    return 1.0
  }
  let p_le_target = fav_le / total_comb
  let p_ge_target = fav_ge / total_comb
  let p_less = if flip { p_ge_target } else { p_le_target }
  let p_greater = if flip { p_le_target } else { p_ge_target }
  let raw_p = match alternative {
    Less => p_less
    Greater => p_greater
    TwoSided => 2.0 * Double::min(p_less, p_greater)
  }
  if raw_p > 1.0 {
    1.0
  } else if raw_p < 0.0 {
    0.0
  } else {
    raw_p
  }
}

///|
/// Map a finite IEEE-754 `Double` bijectively into a monotonically ordered
/// `UInt64` so unsigned integer bisection reaches exact 1-ULP precision in at
/// most 64 iterations across any scale (`1e-300` to `1e+300`).
fn double_to_ordered_u64(x : Double) -> UInt64 {
  let bits = x.reinterpret_as_uint64()
  if (bits & 0x8000000000000000UL) != 0UL {
    bits ^ 0xFFFFFFFFFFFFFFFFUL
  } else {
    bits ^ 0x8000000000000000UL
  }
}

///|
/// Inverse of `double_to_ordered_u64`.
fn ordered_u64_to_double(u : UInt64) -> Double {
  let bits = if (u & 0x8000000000000000UL) != 0UL {
    u ^ 0x8000000000000000UL
  } else {
    u ^ 0xFFFFFFFFFFFFFFFFUL
  }
  bits.reinterpret_as_double()
}

///|
/// Count how many pairs `(i, j)` satisfy `sx[i] - sy[j] <= threshold` in
/// `O(n1 + n2)` using two pointers on ascending sorted arrays.
fn count_pair_diffs_le(
  sx : ArrayView[Double],
  sy : ArrayView[Double],
  threshold : Double,
) -> Int64 {
  let n1 = sx.length()
  let n2 = sy.length()
  let mut count = 0L
  let mut j = 0
  for i in 0..<n1 {
    while j < n2 && sx[i] - sy[j] > threshold {
      j += 1
    }
    count += (n2 - j).to_int64()
  }
  count
}

///|
/// Find the bit-exact 0-indexed `target_rank`-th smallest pairwise difference
/// `sx[i] - sy[j]` via `O((n1 + n2) * 64)` monotonic IEEE-754 bit-order
/// bisection with zero heuristic fallback.
fn kth_pair_diff(
  sx : ArrayView[Double],
  sy : ArrayView[Double],
  target_rank : Int64,
) -> Double {
  let n1 = sx.length()
  let n2 = sy.length()
  let lo_d = sx[0] - sy[n2 - 1]
  let hi_d = sx[n1 - 1] - sy[0]
  let need = target_rank + 1L
  if lo_d == hi_d || count_pair_diffs_le(sx, sy, lo_d) >= need {
    return if lo_d == 0.0 { 0.0 } else { lo_d }
  }
  let mut lo_u = double_to_ordered_u64(lo_d)
  let mut hi_u = double_to_ordered_u64(hi_d)
  while lo_u + 1UL < hi_u {
    let mid_u = lo_u + (hi_u - lo_u) / 2UL
    let mid_d = ordered_u64_to_double(mid_u)
    if count_pair_diffs_le(sx, sy, mid_d) >= need {
      hi_u = mid_u
    } else {
      lo_u = mid_u
    }
  }
  let ans = ordered_u64_to_double(hi_u)
  if ans == 0.0 {
    0.0
  } else {
    ans
  }
}

///|
/// Compute the exact Hodges-Lehmann location shift estimator:
/// `median_{i, j}(x_i - y_j)` in `O((n + m) log(n + m) log R)` time for ALL
/// sample sizes with zero heuristic fallback discontinuity.
pub fn hodges_lehmann_shift(
  x : ArrayView[Double],
  y : ArrayView[Double],
) -> Double raise StatError {
  let sx = validated_sorted(x)
  let sy = validated_sorted(y)
  let total = sx.length().to_int64() * sy.length().to_int64()
  let r1 = (total - 1L) / 2L
  let r2 = total / 2L
  if r1 == r2 {
    kth_pair_diff(sx, sy, r1)
  } else {
    0.5 * (kth_pair_diff(sx, sy, r1) + kth_pair_diff(sx, sy, r2))
  }
}

///|
/// Run the two-sample Mann-Whitney U test comparing `x` against `y`.
///
/// Asymptotic `p_value` uses tie-corrected normal variance and optional
/// continuity correction (`continuity=true`), matching
/// `scipy.stats.mannwhitneyu(..., method='asymptotic')`.
/// Whenever `n1 * n2 <= 400`, `exact_p_value` is also computed (via exact
/// partition DP when untied, or exact tie-aware permutation DP when ties are
/// present) and promoted into `effective_p_value`.
pub fn mann_whitney_u(
  x : ArrayView[Double],
  y : ArrayView[Double],
  alternative~ : Alternative = TwoSided,
  continuity~ : Bool = true,
) -> MannWhitneyResult raise StatError {
  if x.is_empty() || y.is_empty() {
    raise StatError::EmptySamples
  }
  let n1 = x.length()
  let n2 = y.length()
  let combined : Array[(Double, Int32)] = Array(capacity=n1 + n2)
  for i, v in x {
    if !v.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    combined.push((v, 0))
  }
  for i, v in y {
    if !v.is_finite() {
      raise StatError::NonFiniteValue(index=n1 + i)
    }
    combined.push((v, 1))
  }
  combined.sort_by((a, b) => a.0.compare(b.0))
  let total = n1 + n2
  let collect_exact = n1 * n2 <= MWU_EXACT_MAX_PRODUCT
  let doubled_ranks : Array[Int32] = if collect_exact {
    Array(capacity=total)
  } else {
    []
  }
  let mut obs_dr1 = 0
  let mut rank_sum_x = 0.0
  let mut tie_term = 0.0
  let mut has_ties = false
  let mut i = 0
  while i < total {
    let mut j = i + 1
    while j < total && combined[j].0 == combined[i].0 {
      j += 1
    }
    let count = j - i
    if count > 1 {
      has_ties = true
      let t = count.to_double()
      tie_term += t * t * t - t
    }
    let dr = i + 1 + j
    let avg_rank = dr.to_double() / 2.0
    for k in i..<j {
      if collect_exact {
        doubled_ranks.push(dr)
      }
      if combined[k].1 == 0 {
        rank_sum_x += avg_rank
        if collect_exact {
          obs_dr1 += dr
        }
      }
    }
    i = j
  }
  let n1_d = n1.to_double()
  let n2_d = n2.to_double()
  let total_d = total.to_double()
  let u1 = rank_sum_x - n1_d * (n1_d + 1.0) / 2.0
  let u2 = n1_d * n2_d - u1
  let mu = n1_d * n2_d / 2.0
  let variance = if total <= 1 {
    0.0
  } else {
    n1_d *
    n2_d /
    12.0 *
    (total_d + 1.0 - tie_term / (total_d * (total_d - 1.0)))
  }
  let cc = if continuity { 0.5 } else { 0.0 }
  let (z_score, p_value) = if variance <= 0.0 {
    (0.0, 1.0)
  } else {
    let sigma = variance.sqrt()
    match alternative {
      TwoSided => {
        let f = if u1 >= u2 { u1 } else { u2 }
        let z_eff = (f - mu - cc) / sigma
        let raw_p = 2.0 * normal_sf(z_eff)
        let p = if raw_p > 1.0 {
          1.0
        } else if raw_p < 0.0 {
          0.0
        } else {
          raw_p
        }
        ((u1 - mu) / sigma, p)
      }
      Greater => {
        let z_eff = (u1 - mu - cc) / sigma
        (z_eff, normal_sf(z_eff))
      }
      Less => {
        let z_eff = (u1 - mu + cc) / sigma
        (z_eff, normal_cdf(z_eff))
      }
    }
  }
  let exact_p_value : Double? = if collect_exact {
    if !has_ties {
      let u1_i = @math.round(u1).to_int()
      let u2_i = @math.round(u2).to_int()
      let p_ex = match alternative {
        Less => mann_whitney_exact_cdf(n1, n2, u1_i)
        Greater => mann_whitney_exact_cdf(n1, n2, u2_i)
        TwoSided => {
          let u_min = if u1_i <= u2_i { u1_i } else { u2_i }
          let p2 = 2.0 * mann_whitney_exact_cdf(n1, n2, u_min)
          if p2 > 1.0 {
            1.0
          } else {
            p2
          }
        }
      }
      Some(p_ex)
    } else {
      Some(
        mann_whitney_exact_permutation_p(
          doubled_ranks, n1, n2, obs_dr1, alternative,
        ),
      )
    }
  } else {
    None
  }
  let effective_p_value = exact_p_value.unwrap_or(p_value)
  let rank_biserial = (u1 - u2) / (n1_d * n2_d)
  let shift = hodges_lehmann_shift(x, y)
  {
    u1,
    u2,
    z_score,
    p_value,
    exact_p_value,
    effective_p_value,
    rank_biserial,
    hodges_lehmann_shift: shift,
    has_ties,
    n1,
    n2,
  }
}
