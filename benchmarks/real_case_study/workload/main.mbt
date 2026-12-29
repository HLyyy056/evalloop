///|
/// Pure-MoonBit 1.0 structured telemetry CSV parsing hotspot used in EvalLoop's
/// reproducible real-world optimization case study (`benchmarks/real_case_study`).
///
/// Four real execution modes operate on the exact same deterministic dataset:
///   - `baseline`    : idiomatic `split("\n")` + `split(",")` + `trim().to_owned()`
///   - `broken_fast` : buggy fast shortcut skipping odd lines (exits 0, wrong stdout!)
///   - `noisy_noop`  : cosmetic refactor keeping heap allocations (no real speedup)
///   - `optimized`   : zero-allocation single-pass `code_unit_at` scanner (exact match)

///|
fn fnv_mix(hash : UInt64, val : Int64) -> UInt64 {
  let mixed = hash ^ val.reinterpret_as_uint64()
  mixed * 1099511628211UL
}

///|
fn build_dataset(rows : Int32) -> String {
  let sb = StringBuilder(capacity=rows * 34)
  let mut state : UInt64 = 0x9E3779B97F4A7C15UL
  let regions = ["us-east", "eu-west", "ap-sg", "us-west"]
  for i in 0..<rows {
    state = state * 6364136223846793005UL + 1442695040888963407UL
    let lat = ((state >> 24) & 0x7FFFFFFFUL).reinterpret_as_int64() % 4500L +
      50L
    let status : Int64 = if ((state >> 16) & 7UL) == 0UL { 503L } else { 200L }
    let bytes = ((state >> 32) & 0x7FFFFFFFUL).reinterpret_as_int64() % 65536L +
      128L
    let reg = regions[i % 4]
    sb.write_string("svc_")
    sb.write_string((i % 32).to_string())
    sb.write_char(',')
    sb.write_string(reg)
    sb.write_char(',')
    sb.write_string(lat.to_string())
    sb.write_char(',')
    sb.write_string(status.to_string())
    sb.write_char(',')
    sb.write_string(bytes.to_string())
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// Baseline: idiomatic split + owned string trimming + `parse_int64`.
fn parse_baseline(data : String) -> (Int64, Int64, Int64, UInt64) {
  let mut ok_count = 0L
  let mut total_lat = 0L
  let mut total_bytes = 0L
  let mut hash : UInt64 = 14695981039346656037UL
  for line_view in data.split("\n") {
    let line = line_view.trim().to_owned()
    if line.is_empty() {
      continue
    }
    let cols : Array[String] = []
    for part in line.split(",") {
      cols.push(part.trim().to_owned())
    }
    if cols.length() >= 5 {
      let lat = @string.parse_int64(cols[2]) catch { _ => 0L }
      let status = @string.parse_int64(cols[3]) catch { _ => 0L }
      let bytes = @string.parse_int64(cols[4]) catch { _ => 0L }
      if status == 200L {
        ok_count += 1L
      }
      total_lat += lat
      total_bytes += bytes
      hash = fnv_mix(fnv_mix(fnv_mix(hash, lat), status), bytes)
    }
  }
  (ok_count, total_lat, total_bytes, hash)
}

///|
/// Candidate 1 (Broken Fast Shortcut): skips odd records to look ~2x faster
/// while still returning exit code 0 -> caught by `--check-stdout-match`!
fn parse_broken_fast(data : String) -> (Int64, Int64, Int64, UInt64) {
  let mut ok_count = 0L
  let mut total_lat = 0L
  let mut total_bytes = 0L
  let mut hash : UInt64 = 14695981039346656037UL
  let mut idx = 0
  for line_view in data.split("\n") {
    let line = line_view.trim().to_owned()
    if line.is_empty() {
      continue
    }
    idx += 1
    if idx % 2 == 1 {
      continue
    }
    let cols : Array[String] = []
    for part in line.split(",") {
      cols.push(part.trim().to_owned())
    }
    if cols.length() >= 5 {
      let lat = @string.parse_int64(cols[2]) catch { _ => 0L }
      let status = @string.parse_int64(cols[3]) catch { _ => 0L }
      let bytes = @string.parse_int64(cols[4]) catch { _ => 0L }
      if status == 200L {
        ok_count += 1L
      }
      total_lat += lat
      total_bytes += bytes
      hash = fnv_mix(fnv_mix(fnv_mix(hash, lat), status), bytes)
    }
  }
  (ok_count, total_lat, total_bytes, hash)
}

///|
/// Candidate 2 (Cosmetic Refactor / No-Op): exact same logic & output with a
/// cosmetic field buffer refactor -> produces identical stdout but ~0% gain,
/// rejected by counterbalanced ABBA Wilcoxon (`NoGain`).
fn parse_noisy_noop(data : String) -> (Int64, Int64, Int64, UInt64) {
  let mut ok_count = 0L
  let mut total_lat = 0L
  let mut total_bytes = 0L
  let mut hash : UInt64 = 14695981039346656037UL
  for line_view in data.split("\n") {
    let line = line_view.trim().to_owned()
    if line.is_empty() {
      continue
    }
    let cols : Array[String] = Array(capacity=5)
    for part in line.split(",") {
      cols.push(part.trim().to_owned())
    }
    if cols.length() == 5 {
      let lat = @string.parse_int64(cols[2]) catch { _ => 0L }
      let status = @string.parse_int64(cols[3]) catch { _ => 0L }
      let bytes = @string.parse_int64(cols[4]) catch { _ => 0L }
      if status == 200L {
        ok_count += 1L
      }
      total_lat += lat
      total_bytes += bytes
      hash = fnv_mix(fnv_mix(fnv_mix(hash, lat), status), bytes)
    }
  }
  (ok_count, total_lat, total_bytes, hash)
}

///|
/// Candidate 3 (Genuine Optimization): zero-allocation single-pass UTF-16
/// code-unit scanner with inline integer accumulation. Produces bit-exact
/// identical output while eliminating all per-line/per-field heap allocations.
fn parse_optimized(data : String) -> (Int64, Int64, Int64, UInt64) {
  let len = data.length()
  let mut ok_count = 0L
  let mut total_lat = 0L
  let mut total_bytes = 0L
  let mut hash : UInt64 = 14695981039346656037UL
  let mut field = 0
  let mut lat = 0L
  let mut status = 0L
  let mut bytes = 0L
  let mut line_non_empty = false
  for i in 0..<len {
    let cu = data.code_unit_at(i).to_int()
    if cu == 10 {
      // '\n'
      if line_non_empty && field >= 4 {
        if status == 200L {
          ok_count += 1L
        }
        total_lat += lat
        total_bytes += bytes
        hash = fnv_mix(fnv_mix(fnv_mix(hash, lat), status), bytes)
      }
      field = 0
      lat = 0L
      status = 0L
      bytes = 0L
      line_non_empty = false
    } else if cu == 44 {
      // ','
      field += 1
      line_non_empty = true
    } else if cu >= 48 && cu <= 57 {
      // '0'..'9'
      let d = (cu - 48).to_int64()
      if field == 2 {
        lat = lat * 10L + d
      } else if field == 3 {
        status = status * 10L + d
      } else if field == 4 {
        bytes = bytes * 10L + d
      }
      line_non_empty = true
    } else if cu != 13 && cu != 32 && cu != 9 {
      line_non_empty = true
    }
  }
  if line_non_empty && field >= 4 {
    if status == 200L {
      ok_count += 1L
    }
    total_lat += lat
    total_bytes += bytes
    hash = fnv_mix(fnv_mix(fnv_mix(hash, lat), status), bytes)
  }
  (ok_count, total_lat, total_bytes, hash)
}

///|
fn main {
  let args = @env.args()
  let mut mode = "baseline"
  let mut rows = 6000
  let mut passes = 40
  for i in 1..<(args.length() - 1) {
    if args[i] == "--mode" {
      mode = args[i + 1]
    } else if args[i] == "--rows" {
      rows = @string.parse_int(args[i + 1]) catch { _ => 6000 }
    } else if args[i] == "--passes" {
      passes = @string.parse_int(args[i + 1]) catch { _ => 40 }
    }
  }
  let data = build_dataset(rows)
  let mut ok_acc = 0L
  let mut lat_acc = 0L
  let mut bytes_acc = 0L
  let mut hash_acc : UInt64 = 14695981039346656037UL
  for _ in 0..<passes {
    let (ok, lat, bytes, h) = match mode {
      "broken_fast" => parse_broken_fast(data)
      "noisy_noop" => parse_noisy_noop(data)
      "optimized" => parse_optimized(data)
      _ => parse_baseline(data)
    }
    ok_acc += ok
    lat_acc += lat
    bytes_acc += bytes
    hash_acc = (hash_acc ^ h) * 1099511628211UL
  }
  println("OK=\{ok_acc} LAT=\{lat_acc} BYTES=\{bytes_acc} CHECKSUM=\{hash_acc}")
}
