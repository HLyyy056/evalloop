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
    // Compute erf(x) directly, then 1 - erf(x).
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
  // dp[k][s] = number of ways to pick k elements from {0..n2} with sum s
  let rows = n1 + 1
  let cols = u_int + 1
  let dp : Array[Array[Double]] = Array::makei(rows, _ => Array::make(cols, 0.0))
  dp[0][0] = 1.0
  // Standard Mann-Whitney / Gaussian binomial recurrence:
  // add n1+n2 items one by one, choosing n1 of them; choosing item contributes
  // current count of unchosen items (i - k) to U.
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
  // Compute binomial(n1 + n2, n1) in Double.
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
/// Compute the Hodges-Lehmann location shift estimator:
/// `median_{i, j}(x_i - y_j)`.
pub fn hodges_lehmann_shift(
  x : ArrayView[Double],
  y : ArrayView[Double],
) -> Double raise StatError {
  let sx = validated_sorted(x)
  let sy = validated_sorted(y)
  let n1 = sx.length()
  let n2 = sy.length()
  if n1.to_int64() * n2.to_int64() <= 20000L {
    let diffs : Array[Double] = Array(capacity=n1 * n2)
    for xi in sx {
      for yj in sy {
        diffs.push(xi - yj)
      }
    }
    diffs.sort()
    return quantile_sorted(diffs, 0.5)
  }
  // Fallback for very large sample pairs: difference of medians.
  quantile_sorted(sx, 0.5) - quantile_sorted(sy, 0.5)
}

///|
/// Run the two-sample Mann-Whitney U test comparing `x` against `y`.
///
/// Asymptotic `p_value` uses tie-corrected normal variance and optional
/// continuity correction (`continuity=true`), matching
/// `scipy.stats.mannwhitneyu(x, y, alternative=..., use_continuity=..., method='asymptotic')`.
/// When there are no ties and `n1 * n2 <= 400`, `exact_p_value` is also computed.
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
    // 1-indexed midrank for positions [i .. j-1]
    let avg_rank = (i + 1 + j).to_double() / 2.0
    for k in i..<j {
      if combined[k].1 == 0 {
        rank_sum_x += avg_rank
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
        let p = normal_sf(z_eff)
        (z_eff, p)
      }
      Less => {
        let z_eff = (u1 - mu + cc) / sigma
        let p = normal_cdf(z_eff)
        (z_eff, p)
      }
    }
  }
  let exact_p_value : Double? = if !has_ties && n1 * n2 <= 400 {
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
    None
  }
  let rank_biserial = (u1 - u2) / (n1_d * n2_d)
  let shift = hodges_lehmann_shift(x, y)
  {
    u1,
    u2,
    z_score,
    p_value,
    exact_p_value,
    rank_biserial,
    hodges_lehmann_shift: shift,
    has_ties,
    n1,
    n2,
  }
}
