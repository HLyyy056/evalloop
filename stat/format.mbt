///|
/// Format a finite `Double` to a fixed number of decimal places (`0..=6`) to
/// eliminate raw IEEE-754 representation tails in diagnostics and reports.
pub fn fmt_fixed(value : Double, decimals : Int32) -> String {
  if !value.is_finite() {
    return "NaN"
  }
  let d = if decimals < 0 { 0 } else if decimals > 6 { 6 } else { decimals }
  let scale = @math.pow(10.0, d.to_double())
  let scaled = @math.round(value * scale).to_int64()
  let neg = scaled < 0L
  let abs_scaled = if neg { -scaled } else { scaled }
  let scale_i = scale.to_int64()
  let whole = abs_scaled / scale_i
  let frac = abs_scaled % scale_i
  let sign = if neg && abs_scaled != 0L { "-" } else { "" }
  if d == 0 {
    return "\{sign}\{whole}"
  }
  let frac_str = frac.to_string()
  let pad_len = d - frac_str.length()
  let sb = StringBuilder()
  sb.write_string(sign)
  sb.write_string(whole.to_string())
  sb.write_char('.')
  for _ in 0..<pad_len {
    sb.write_char('0')
  }
  sb.write_string(frac_str)
  sb.to_string()
}

///|
/// Format a relative ratio (e.g. `0.139688`) as a clean percentage string
/// (`"+13.97%"` or `"-4.20%"`).
pub fn fmt_pct(ratio : Double, decimals~ : Int32 = 2) -> String {
  let pct = ratio * 100.0
  let prefix = if pct > 0.0 { "+" } else { "" }
  "\{prefix}\{fmt_fixed(pct, decimals)}%"
}
