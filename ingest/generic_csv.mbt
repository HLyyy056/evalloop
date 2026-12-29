///|
/// Parse an RFC-4180 CSV document into rows of cell strings.
///
/// Handles UTF-8 BOM stripping, quoted fields containing commas or newlines,
/// doubled-quote escapes (`""`), and CRLF (`\r\n`) / LF (`\n`) line endings.
pub fn parse_csv(raw : String) -> Array[Array[String]] raise IngestError {
  if raw.trim().is_empty() {
    raise IngestError::EmptyInput
  }
  // Convert to Char array for clean lookahead across Unicode & surrogate pairs.
  let chars : Array[Char] = []
  let mut first = true
  for ch in raw {
    // Strip leading UTF-8 BOM (U+FEFF) if present.
    if first && ch == '\uFEFF' {
      first = false
      continue
    }
    first = false
    chars.push(ch)
  }
  let rows : Array[Array[String]] = []
  let mut current_row : Array[String] = []
  let mut field = StringBuilder()
  let mut in_quotes = false
  let mut field_started = false
  let mut i = 0
  let n = chars.length()
  let mut row_num = 1
  while i < n {
    let ch = chars[i]
    if in_quotes {
      if ch == '"' {
        if i + 1 < n && chars[i + 1] == '"' {
          field.write_char('"')
          i += 2
        } else {
          in_quotes = false
          i += 1
        }
      } else {
        field.write_char(ch)
        i += 1
      }
    } else if ch == '"' && !field_started {
      in_quotes = true
      field_started = true
      i += 1
    } else if ch == ',' {
      current_row.push(field.to_string())
      field = StringBuilder()
      field_started = false
      i += 1
    } else if ch == '\r' || ch == '\n' {
      current_row.push(field.to_string())
      field = StringBuilder()
      field_started = false
      if !(current_row.length() == 1 && current_row[0].trim().is_empty()) {
        rows.push(current_row)
      }
      current_row = []
      row_num += 1
      if ch == '\r' && i + 1 < n && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
    } else {
      field.write_char(ch)
      field_started = true
      i += 1
    }
  }
  if in_quotes {
    raise IngestError::MalformedCsv(
      row=row_num,
      detail="unterminated quoted field",
    )
  }
  if field_started || !current_row.is_empty() {
    current_row.push(field.to_string())
    if !(current_row.length() == 1 && current_row[0].trim().is_empty()) {
      rows.push(current_row)
    }
  }
  if rows.is_empty() {
    raise IngestError::EmptyInput
  }
  rows
}

///|
/// Format rows back to RFC-4180 CSV (useful for testing and data export).
pub fn encode_csv(rows : ArrayView[Array[String]]) -> String {
  let sb = StringBuilder()
  for r_idx, row in rows {
    if r_idx > 0 {
      sb.write_char('\n')
    }
    for c_idx, cell in row {
      if c_idx > 0 {
        sb.write_char(',')
      }
      let needs_quote = cell.contains(",") ||
        cell.contains("\"") ||
        cell.contains("\n") ||
        cell.contains("\r")
      if needs_quote {
        sb.write_char('"')
        for ch in cell {
          if ch == '"' {
            sb.write_string("\"\"")
          } else {
            sb.write_char(ch)
          }
        }
        sb.write_char('"')
      } else {
        sb.write_string(cell)
      }
    }
  }
  sb.to_string()
}

///|
fn match_filter(cell : String, filter : CsvFilter) -> Bool {
  let val = cell.trim().to_owned()
  let target = filter.value.trim().to_owned()
  match filter.op {
    Equals => val == target
    Contains => val.contains(target)
    Prefix => val.has_prefix(target)
  }
}

///|
/// Parse a numeric CSV cell, stripping optional trailing `%` or whitespace.
fn parse_csv_double(raw : String, loc : String) -> Double raise IngestError {
  let trimmed = raw.trim().to_owned()
  let cleaned = if trimmed.has_suffix("%") {
    trimmed[0:trimmed.length() - 1].trim().to_owned()
  } else {
    trimmed
  }
  @string.parse_double(cleaned) catch {
    _ => raise IngestError::InvalidNumber(location=loc, raw~)
  }
}

///|
/// Extract benchmark samples and optional Top-2 bottleneck counters from any
/// RFC-4180 CSV table using declarative column filters and metric selection.
pub fn ingest_generic_csv(
  raw_csv : String,
  options~ : CsvIngestOptions,
) -> IngestResult raise IngestError {
  let rows = parse_csv(raw_csv)
  if rows.length() < 2 {
    raise IngestError::InsufficientSamples(
      "CSV must contain header and >= 1 data row",
    )
  }
  let header = rows[0]
  let col_idx : Map[String, Int32] = Map([])
  for idx, name in header {
    col_idx[name.trim().to_owned()] = idx
  }
  guard col_idx.get(options.metric_column.trim().to_owned()) is Some(metric_col) else {
    raise IngestError::MissingColumn(name=options.metric_column)
  }
  // Resolve filter column indices upfront.
  let resolved_filters : Array[(Int32, CsvFilter)] = []
  for f in options.filters {
    match col_idx.get(f.column.trim().to_owned()) {
      Some(idx) => resolved_filters.push((idx, f))
      None => raise IngestError::MissingColumn(name=f.column)
    }
  }
  // Resolve optional bottleneck counter columns (ignore absent optional cols).
  let bn_cols : Array[(String, Int32)] = []
  let bn_buckets : Map[String, Array[Double]] = Map([])
  for bn in options.bottleneck_columns {
    let key = bn.trim().to_owned()
    if col_idx.get(key) is Some(idx) {
      bn_cols.push((key, idx))
      bn_buckets[key] = []
    }
  }
  let samples : Array[Double] = []
  let mut matched_rows = 0
  for r_idx in 1..<rows.length() {
    let row = rows[r_idx]
    let mut keep = true
    for pair in resolved_filters {
      let (ci, filt) = pair
      let cell = if ci < row.length() { row[ci] } else { "" }
      if !match_filter(cell, filt) {
        keep = false
        break
      }
    }
    if !keep {
      continue
    }
    matched_rows += 1
    let raw_val = if metric_col < row.length() { row[metric_col] } else { "" }
    let v = parse_csv_double(
      raw_val,
      "row \{r_idx + 1}, col \{options.metric_column}",
    )
    samples.push(v * options.scale)
    for bn in bn_cols {
      let (bn_name, ci) = bn
      if ci < row.length() {
        let cell = row[ci].trim().to_owned()
        if !cell.is_empty() && cell != "N/A" && cell != "-" {
          let parsed = try Some(parse_csv_double(cell, bn_name)) catch {
            _ => None
          } noraise {
            x => x
          }
          if parsed is Some(bv) && bn_buckets.get(bn_name) is Some(arr) {
            arr.push(bv)
          }
        }
      }
    }
  }
  let breakdown : Map[String, Double] = Map([])
  for bn_name, arr in bn_buckets {
    if !arr.is_empty() {
      let med = @stat.median(arr) catch { _ => 0.0 }
      breakdown[bn_name] = med
    }
  }
  let top_bns = rank_top_keys(breakdown, 2)
  let metadata : Map[String, String] = {
    "total_rows": (rows.length() - 1).to_string(),
    "matched_rows": matched_rows.to_string(),
  }
  finalize_ingest(
    "generic_csv",
    options.metric_column,
    options.unit,
    samples,
    options.warmup_drop,
    None,
    top_bns,
    breakdown,
    metadata,
  )
}
