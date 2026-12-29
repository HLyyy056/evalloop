///|
/// Errors raised when parsing or extracting benchmark samples from external
/// telemetry formats.
#derive(Debug, Eq, ToJson)
pub(all) suberror IngestError {
  EmptyInput
  MalformedCsv(row~ : Int32, detail~ : String)
  MissingColumn(name~ : String)
  InvalidNumber(location~ : String, raw~ : String)
  MalformedJson(String)
  PathNotFound(String)
  InsufficientSamples(String)
  UnknownPreset(String)
  StatFailure(@stat.StatError)
}

///|
/// Predicate operation used to filter CSV rows by a column value.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum FilterOp {
  Equals
  Contains
  Prefix
}

///|
/// Single column filter applied before extracting metrics from CSV rows.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CsvFilter {
  column : String
  op : FilterOp
  value : String
}

///|
/// Configuration for `ingest_generic_csv`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CsvIngestOptions {
  metric_column : String
  filters : Array[CsvFilter]
  warmup_drop : Int32
  unit : String
  scale : Double
  bottleneck_columns : Array[String]
}

///|
/// Construct default options for `ingest_generic_csv`.
pub fn CsvIngestOptions::default(
  metric_column~ : String,
  filters~ : Array[CsvFilter] = [],
  warmup_drop~ : Int32 = 0,
  unit~ : String = "ms",
  scale~ : Double = 1.0,
  bottleneck_columns~ : Array[String] = [],
) -> CsvIngestOptions {
  { metric_column, filters, warmup_drop, unit, scale, bottleneck_columns, }
}

///|
/// Metric field selector for `ingest_llm_eval_jsonl`.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum LlmMetricField {
  Score
  PassFlag
  LatencyMs
}

///|
/// Normalized output produced by every EvalLoop benchmark ingest adapter.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct IngestResult {
  source_format : String
  metric_name : String
  unit : String
  samples : Array[Double]
  raw_count : Int32
  dropped_warmup : Int32
  summary : @stat.SampleSummary
  accuracy_passed : Bool?
  top_bottlenecks : Array[String]
  bottleneck_breakdown : Map[String, Double]
  metadata : Map[String, String]
}

///|
/// Helper to drop warmup observations, summarize, and build an `IngestResult`.
fn finalize_ingest(
  source_format : String,
  metric_name : String,
  unit : String,
  raw_samples : Array[Double],
  warmup_drop : Int32,
  accuracy_passed : Bool?,
  top_bottlenecks : Array[String],
  bottleneck_breakdown : Map[String, Double],
  metadata : Map[String, String],
) -> IngestResult raise IngestError {
  if raw_samples.is_empty() {
    raise IngestError::InsufficientSamples(
      "no matching numeric samples extracted for metric '\{metric_name}'",
    )
  }
  let clean = @stat.drop_warmup(raw_samples, warmup_drop) catch {
    err => raise IngestError::StatFailure(err)
  }
  let summary = @stat.summarize(clean) catch {
    err => raise IngestError::StatFailure(err)
  }
  {
    source_format,
    metric_name,
    unit,
    samples: clean,
    raw_count: raw_samples.length(),
    dropped_warmup: warmup_drop,
    summary,
    accuracy_passed,
    top_bottlenecks,
    bottleneck_breakdown,
    metadata,
  }
}

///|
/// Rank map entries by descending value and return top `k` keys.
fn rank_top_keys(scores : Map[String, Double], k : Int32) -> Array[String] {
  let pairs : Array[(String, Double)] = []
  for name, val in scores {
    if val.is_finite() && val > 0.0 {
      pairs.push((name, val))
    }
  }
  pairs.sort_by((a, b) => {
    let cmp = b.1.compare(a.1)
    if cmp != 0 {
      cmp
    } else {
      String::lexical_compare(a.0, b.0)
    }
  })
  let limit = if k < pairs.length() { k } else { pairs.length() }
  let out : Array[String] = Array(capacity=limit)
  for i in 0..<limit {
    out.push(pairs[i].0)
  }
  out
}
