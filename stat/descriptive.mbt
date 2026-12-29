///|
/// Consistency scale factor converting raw MAD to an unbiased estimator of
/// Gaussian standard deviation: `1.0 / Phi^{-1}(0.75)`.
pub const CONSISTENT_MAD_SCALE : Double = 1.4826022185056018

///|
/// Errors raised by statistical estimators and hypothesis tests.
#derive(Debug, Eq, ToJson)
pub(all) suberror StatError {
  EmptySamples
  InsufficientSamples(min_required~ : Int32, actual~ : Int32)
  NonFiniteValue(index~ : Int32)
  InvalidParameter(String)
  InvalidConfig(String)
}

///|
/// Drop the first `warmup_drop` cold-start observations from `samples`.
///
/// # Example
/// ```mbt check
/// test {
///   debug_inspect(
///     @stat.drop_warmup([999.0, 500.0, 10.0, 11.0, 10.5], 2),
///     content="[10, 11, 10.5]",
///   )
/// }
/// ```
pub fn drop_warmup(
  samples : ArrayView[Double],
  warmup_drop : Int32,
) -> Array[Double] raise StatError {
  if warmup_drop < 0 {
    raise StatError::InvalidParameter("warmup_drop must be >= 0")
  }
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  if warmup_drop >= samples.length() {
    raise StatError::InsufficientSamples(
      min_required=warmup_drop + 1,
      actual=samples.length(),
    )
  }
  samples[warmup_drop:].to_owned()
}

///|
/// Validate that `samples` is non-empty and every value is finite, returning a
/// sorted ascending copy.
fn validated_sorted(
  samples : ArrayView[Double],
) -> Array[Double] raise StatError {
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  let sorted : Array[Double] = Array(capacity=samples.length())
  for i, x in samples {
    if !x.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    sorted.push(x)
  }
  sorted.sort()
  sorted
}

///|
/// Compute a linear-interpolated quantile on an already-sorted non-empty slice
/// (matches NumPy `percentile(..., method="linear")` / R type 7).
fn quantile_sorted(sorted : ArrayView[Double], q : Double) -> Double {
  let n = sorted.length()
  if n == 1 {
    return sorted[0]
  }
  let pos = q * (n - 1).to_double()
  let lo = @math.floor(pos).to_int()
  let hi = @math.ceil(pos).to_int()
  if lo == hi {
    sorted[lo]
  } else {
    let frac = pos - lo.to_double()
    sorted[lo] * (1.0 - frac) + sorted[hi] * frac
  }
}

///|
/// Compute the arithmetic mean of `samples`.
///
/// # Example
/// ```mbt check
/// test {
///   inspect(@stat.mean([1.0, 2.0, 3.0, 4.0]), content="2.5")
/// }
/// ```
pub fn mean(samples : ArrayView[Double]) -> Double raise StatError {
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  let mut sum = 0.0
  for i, x in samples {
    if !x.is_finite() {
      raise StatError::NonFiniteValue(index=i)
    }
    sum += x
  }
  sum / samples.length().to_double()
}

///|
/// Compute the lag-1 sample autocorrelation `r_1` in `[-1.0, 1.0]` of an
/// ordered time-series sample slice (returns `0.0` if `n < 4` or zero variance).
pub fn autocorr_lag1(samples : ArrayView[Double]) -> Double raise StatError {
  if samples.is_empty() {
    raise StatError::EmptySamples
  }
  let n = samples.length()
  let mu = mean(samples)
  if n < 4 {
    return 0.0
  }
  let mut denom = 0.0
  for x in samples {
    let d = x - mu
    denom += d * d
  }
  if denom <= 1.0e-15 {
    return 0.0
  }
  let mut num = 0.0
  for i in 0..<(n - 1) {
    num += (samples[i] - mu) * (samples[i + 1] - mu)
  }
  let r = num / denom
  if r > 1.0 {
    1.0
  } else if r < -1.0 {
    -1.0
  } else {
    r
  }
}

///|
/// Compute the AR(1) effective sample size `n_eff = n * (1 - rho) / (1 + rho)`
/// when positive serial correlation `rho > 0` is present.
pub fn effective_sample_size(n : Int32, rho1 : Double) -> Double {
  let n_d = n.to_double()
  if !rho1.is_finite() || rho1 <= 0.0 || n <= 1 {
    return n_d
  }
  let rho = Double::min(rho1, 0.95)
  Double::max(1.0, n_d * (1.0 - rho) / (1.0 + rho))
}

///|
/// Compute the quantile `q` in `[0.0, 1.0]` using linear interpolation.
///
/// # Example
/// ```mbt check
/// test {
///   inspect(@stat.quantile([10.0, 20.0, 30.0, 40.0], 0.25), content="17.5")
/// }
/// ```
pub fn quantile(
  samples : ArrayView[Double],
  q : Double,
) -> Double raise StatError {
  if !q.is_finite() || q < 0.0 || q > 1.0 {
    raise StatError::InvalidParameter("quantile q must lie in [0.0, 1.0]")
  }
  let sorted = validated_sorted(samples)
  quantile_sorted(sorted, q)
}

///|
/// Compute the sample median.
///
/// # Example
/// ```mbt check
/// test {
///   inspect(@stat.median([5.0, 1.0, 3.0]), content="3")
///   inspect(@stat.median([1.0, 2.0, 3.0, 4.0]), content="2.5")
/// }
/// ```
pub fn median(samples : ArrayView[Double]) -> Double raise StatError {
  let sorted = validated_sorted(samples)
  quantile_sorted(sorted, 0.5)
}

///|
/// Compute the interquartile range `Q75 - Q25`.
///
/// # Example
/// ```mbt check
/// test {
///   inspect(@stat.iqr([1.0, 2.0, 3.0, 4.0, 5.0]), content="2")
/// }
/// ```
pub fn iqr(samples : ArrayView[Double]) -> Double raise StatError {
  let sorted = validated_sorted(samples)
  quantile_sorted(sorted, 0.75) - quantile_sorted(sorted, 0.25)
}

///|
/// Compute the raw Median Absolute Deviation: `median(|x_i - median(x)|)`.
pub fn raw_mad(samples : ArrayView[Double]) -> Double raise StatError {
  let sorted = validated_sorted(samples)
  let med = quantile_sorted(sorted, 0.5)
  let devs : Array[Double] = Array(capacity=sorted.length())
  for x in sorted {
    devs.push((x - med).abs())
  }
  devs.sort()
  quantile_sorted(devs, 0.5)
}

///|
/// Compute the Gaussian-consistent Median Absolute Deviation:
/// `1.4826022185056018 * median(|x_i - median(x)|)`.
///
/// Matches `scipy.stats.median_abs_deviation(x, scale='normal')`.
pub fn consistent_mad(samples : ArrayView[Double]) -> Double raise StatError {
  CONSISTENT_MAD_SCALE * raw_mad(samples)
}

///|
/// Compute the symmetric trimmed mean cutting `proportion_to_cut` from each
/// tail (`0.0 <= proportion_to_cut < 0.5`), matching `scipy.stats.trim_mean`.
pub fn trimmed_mean(
  samples : ArrayView[Double],
  proportion_to_cut~ : Double = 0.1,
) -> Double raise StatError {
  if !proportion_to_cut.is_finite() ||
    proportion_to_cut < 0.0 ||
    proportion_to_cut >= 0.5 {
    raise StatError::InvalidParameter(
      "proportion_to_cut must lie in [0.0, 0.5)",
    )
  }
  let sorted = validated_sorted(samples)
  let n = sorted.length()
  let k = @math.floor(n.to_double() * proportion_to_cut).to_int()
  let lower = k
  let upper = n - k
  if lower >= upper {
    raise StatError::InvalidParameter("proportion_to_cut trims all elements")
  }
  let mut sum = 0.0
  for i in lower..<upper {
    sum += sorted[i]
  }
  sum / (upper - lower).to_double()
}

///|
/// Robust descriptive summary of a sample distribution.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SampleSummary {
  count : Int32
  min : Double
  q25 : Double
  median : Double
  q75 : Double
  max : Double
  mean : Double
  iqr : Double
  raw_mad : Double
  consistent_mad : Double
}

///|
/// Compute a complete robust `SampleSummary` in a single sorted pass.
pub fn summarize(samples : ArrayView[Double]) -> SampleSummary raise StatError {
  let sorted = validated_sorted(samples)
  let n = sorted.length()
  let mut sum = 0.0
  for x in sorted {
    sum += x
  }
  let q25 = quantile_sorted(sorted, 0.25)
  let med = quantile_sorted(sorted, 0.5)
  let q75 = quantile_sorted(sorted, 0.75)
  let devs : Array[Double] = Array(capacity=n)
  for x in sorted {
    devs.push((x - med).abs())
  }
  devs.sort()
  let r_mad = quantile_sorted(devs, 0.5)
  {
    count: n,
    min: sorted[0],
    q25,
    median: med,
    q75,
    max: sorted[n - 1],
    mean: sum / n.to_double(),
    iqr: q75 - q25,
    raw_mad: r_mad,
    consistent_mad: CONSISTENT_MAD_SCALE * r_mad,
  }
}
