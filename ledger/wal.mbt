///|
/// Errors raised when parsing or validating a JSONL WAL stream.
#derive(Debug, Eq, ToJson)
pub(all) suberror WalError {
  MalformedJson(line~ : Int32, detail~ : String)
  DecodeFailed(line~ : Int32, detail~ : String)
  SequenceMismatch(line~ : Int32, expected~ : Int64, actual~ : Int64)
  HashChainBroken(line~ : Int32, expected~ : String, actual~ : String)
}

///|
/// Structured result of parsing a JSONL WAL with optional torn-tail recovery.
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct WalParseReport {
  entries : Array[LedgerEntry]
  truncated_tail_line : String?
  hash_chain_valid : Bool
}

///|
/// Compute a deterministic SHA-256 hex digest of any JSON value's canonical
/// serialized form (used to bind `ExperimentConfig` identity to a WAL).
pub fn compute_json_hash(j : Json) -> String {
  let digest = @sha256.sum256(@utf8.encode(j.stringify()))
  @hex.encode(digest)
}

///|
/// Compute the deterministic SHA-256 chain hash for a WAL entry.
pub fn compute_entry_hash(
  seq : Int64,
  timestamp_ms : Int64,
  prev_hash : String,
  event : LedgerEventKind,
) -> String {
  let payload = "\{seq}|\{timestamp_ms}|\{prev_hash}|\{@json.to_json(event).stringify()}"
  let digest = @sha256.sum256(@utf8.encode(payload))
  @hex.encode(digest)
}

///|
/// Verify sequential numbering and SHA-256 hash chaining across `entries`.
pub fn verify_integrity(entries : ArrayView[LedgerEntry]) -> Bool {
  let mut expected_seq = 1L
  let mut expected_prev = GENESIS_HASH
  for e in entries {
    if e.seq != expected_seq || e.prev_hash != expected_prev {
      return false
    }
    let computed = compute_entry_hash(
      e.seq,
      e.timestamp_ms,
      e.prev_hash,
      e.event,
    )
    if e.entry_hash != computed {
      return false
    }
    expected_seq += 1L
    expected_prev = e.entry_hash
  }
  true
}

///|
/// Serialize a single `LedgerEntry` to a compact single-line JSONL record
/// (without trailing newline).
pub fn format_entry_line(entry : LedgerEntry) -> String {
  @json.to_json(entry).stringify()
}

///|
/// Append-only, hash-chained Write-Ahead Log (WAL) ledger.
#derive(Debug, Eq, ToJson, FromJson)
pub struct WalLedger {
  entries : Array[LedgerEntry]
}

///|
/// Create an empty `WalLedger`.
pub fn WalLedger::new() -> WalLedger {
  { entries: [], }
}

///|
/// Construct a `WalLedger` from already-validated entries.
pub fn WalLedger::from_entries(entries : Array[LedgerEntry]) -> WalLedger {
  { entries: entries.copy(), }
}

///|
/// Number of committed entries in the WAL.
pub fn WalLedger::length(self : WalLedger) -> Int32 {
  self.entries.length()
}

///|
/// Return the latest hash in the chain, or `GENESIS_HASH` when empty.
pub fn WalLedger::tip_hash(self : WalLedger) -> String {
  let n = self.entries.length()
  if n == 0 {
    GENESIS_HASH
  } else {
    self.entries[n - 1].entry_hash
  }
}

///|
/// Append a new `LedgerEventKind` to the WAL, returning the hash-chained entry.
pub fn WalLedger::append(
  self : WalLedger,
  event : LedgerEventKind,
  timestamp_ms~ : Int64 = 0L,
) -> LedgerEntry {
  let seq = (self.entries.length() + 1).to_int64()
  let prev_hash = self.tip_hash()
  let entry_hash = compute_entry_hash(seq, timestamp_ms, prev_hash, event)
  let entry : LedgerEntry = { seq, timestamp_ms, prev_hash, entry_hash, event, }
  self.entries.push(entry)
  entry
}

///|
/// Serialize the entire WAL to newline-delimited JSON (JSONL).
pub fn WalLedger::to_jsonl(self : WalLedger) -> String {
  if self.entries.is_empty() {
    return ""
  }
  let sb = StringBuilder()
  for e in self.entries {
    sb.write_string(format_entry_line(e))
    sb.write_char('\n')
  }
  sb.to_string()
}

///|
/// Parse a JSONL WAL string, validating sequence numbers and SHA-256 hash
/// chaining. When `tolerate_torn_tail` is `true`, an incomplete/corrupted
/// final non-empty line (typical of a power loss or SIGKILL mid-write) is
/// safely isolated into `truncated_tail_line` instead of raising an error.
pub fn parse_jsonl(
  raw : String,
  tolerate_torn_tail~ : Bool = true,
) -> WalParseReport raise WalError {
  // Collect non-empty lines with their 1-indexed line numbers.
  let lines : Array[(Int32, String)] = []
  let mut line_no = 0
  for view in raw.split("\n") {
    line_no += 1
    let trimmed = view.trim().to_owned()
    if !trimmed.is_empty() {
      lines.push((line_no, trimmed))
    }
  }
  let entries : Array[LedgerEntry] = Array(capacity=lines.length())
  let mut truncated_tail : String? = None
  let mut expected_seq = 1L
  let mut expected_prev = GENESIS_HASH
  let total = lines.length()
  for idx, pair in lines {
    let (lno, text) = pair
    let is_last = idx == total - 1
    let parsed_json : Json = try @json.parse(text) catch {
      err =>
        if is_last && tolerate_torn_tail {
          truncated_tail = Some(text)
          break
        } else {
          raise WalError::MalformedJson(line=lno, detail=err.to_string())
        }
    } noraise {
      j => j
    }
    let entry : LedgerEntry = try @json.from_json(parsed_json) catch {
      err =>
        if is_last && tolerate_torn_tail {
          truncated_tail = Some(text)
          break
        } else {
          raise WalError::DecodeFailed(line=lno, detail=err.to_string())
        }
    } noraise {
      e => e
    }
    if entry.seq != expected_seq {
      raise WalError::SequenceMismatch(
        line=lno,
        expected=expected_seq,
        actual=entry.seq,
      )
    }
    if entry.prev_hash != expected_prev {
      raise WalError::HashChainBroken(
        line=lno,
        expected=expected_prev,
        actual=entry.prev_hash,
      )
    }
    let recomputed = compute_entry_hash(
      entry.seq,
      entry.timestamp_ms,
      entry.prev_hash,
      entry.event,
    )
    // A syntactically complete LedgerEntry whose SHA-256 hash does not match
    // is tampering or bit-rot (never a torn partial tail write), so always fail.
    if entry.entry_hash != recomputed {
      raise WalError::HashChainBroken(
        line=lno,
        expected=recomputed,
        actual=entry.entry_hash,
      )
    }
    entries.push(entry)
    expected_seq += 1L
    expected_prev = entry.entry_hash
  }
  {
    entries,
    truncated_tail_line: truncated_tail,
    hash_chain_valid: verify_integrity(entries),
  }
}
