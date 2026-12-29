///|
/// Format a finite `Double` with a fixed number of decimal places (`0..=6`)
/// without floating-point representation noise.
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
/// Format a relative ratio (e.g. `0.1245`) as a signed percentage (`"+12.45%"`).
pub fn fmt_signed_pct(ratio : Double) -> String {
  let pct = ratio * 100.0
  let prefix = if pct > 0.0 { "+" } else { "" }
  "\{prefix}\{fmt_fixed(pct, 2)}%"
}

///|
/// Format a nominal confidence level (e.g. `0.95` -> `"95%"`, `0.99` -> `"99%"`,
/// `0.98845` -> `"98.85%"`) without hardcoding `"95%"` under alpha-spending.
pub fn fmt_confidence_pct(confidence : Double) -> String {
  if !confidence.is_finite() {
    return "95%"
  }
  let pct = confidence * 100.0
  let nearest_int = @math.round(pct)
  if (pct - nearest_int).abs() < 0.005 {
    "\{nearest_int.to_int64()}%"
  } else {
    "\{fmt_fixed(pct, 2)}%"
  }
}

///|
/// Escape text for safe embedding inside SVG/HTML text nodes and attributes.
pub fn escape_xml(raw : String) -> String {
  @html.encode(raw)
}
