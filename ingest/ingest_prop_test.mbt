///|
test "quickcheck: RFC-4180 CSV encode -> parse round-trip preserves commas, quotes, and newlines" {
  let gen_cell = @qc_gen.elements([
    "alpha", "beta,gamma", "say \"hi\"", "line1\nline2", "42.5", "ok",
  ])
  let gen_rows = @qc_gen.int_range(1, 6, inclusive=true).flat_map(r => {
    @qc_gen.int_range(2, 4, inclusive=true).flat_map(c => {
      gen_cell.array_with_size(c).array_with_size(r)
    })
  })
  let prop = @qc.forall(gen_rows, rows => {
    try {
      let encoded = @ingest.encode_csv(rows)
      let decoded = @ingest.parse_csv(encoded)
      decoded == rows
    } catch {
      _ => false
    }
  })
  @qc.quick_check(prop, max_success=100, seed=951UL)
}
