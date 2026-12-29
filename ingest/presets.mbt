///|
/// Lightweight thin column-mapping presets layered on top of `ingest_generic_csv`.
/// Keeps all hardware/profiler column names strictly isolated in the adapter layer
/// so `stat`, `gate`, `ledger`, `engine`, and `kb` stay 100% domain-agnostic.

///|
/// Build `CsvIngestOptions` for Ascend `msprof` `op_summary` CSV files.
pub fn preset_ascend_msprof(
  target_op_name~ : String = "",
  warmup_drop~ : Int32 = 0,
) -> CsvIngestOptions {
  let filters : Array[CsvFilter] = if target_op_name.trim().is_empty() {
    []
  } else {
    [{ column: "OP Name", op: Equals, value: target_op_name, }]
  }
  {
    metric_column: "Task Duration(us)",
    filters,
    warmup_drop,
    unit: "us",
    scale: 1.0,
    bottleneck_columns: [
      "aic_vec_ratio", "aic_mac_ratio", "aic_mte1_ratio", "aic_mte2_ratio", "aic_mte3_ratio",
      "aic_scalar_ratio", "aiv_vec_ratio", "aiv_mte2_ratio", "aiv_mte3_ratio", "aiv_scalar_ratio",
    ],
  }
}

///|
/// Build `CsvIngestOptions` for NVIDIA Nsight Compute (`ncu --csv`) CSV exports.
pub fn preset_nvidia_ncu(
  target_kernel_name~ : String = "",
  metric_column~ : String = "gpu__time_duration.sum",
  warmup_drop~ : Int32 = 0,
) -> CsvIngestOptions {
  let filters : Array[CsvFilter] = if target_kernel_name.trim().is_empty() {
    []
  } else {
    [{ column: "Kernel Name", op: Contains, value: target_kernel_name, }]
  }
  {
    metric_column,
    filters,
    warmup_drop,
    unit: "us",
    scale: 1.0,
    bottleneck_columns: [
      "sm__throughput.avg.pct_of_peak_sustained_elapsed", "dram__throughput.avg.pct_of_peak_sustained_elapsed",
      "lts__t_sector_hit_rate.pct",
    ],
  }
}

///|
/// Ingest a CSV file using a named lightweight preset (`"ascend_msprof"` or
/// `"nvidia_ncu"`).
pub fn ingest_csv_preset(
  raw_csv : String,
  preset_name : String,
  target_name~ : String = "",
  warmup_drop~ : Int32 = 0,
) -> IngestResult raise IngestError {
  let norm = preset_name.trim().to_lower().to_owned()
  let opts = match norm {
    "ascend_msprof" =>
      preset_ascend_msprof(target_op_name=target_name, warmup_drop~)
    "nvidia_ncu" => {
      // Auto-select Duration column if gpu__time_duration.sum is absent.
      let rows = parse_csv(raw_csv)
      let header = rows[0]
      let mut metric_col = "gpu__time_duration.sum"
      let mut has_gpu_dur = false
      let mut has_dur = false
      for h in header {
        let t = h.trim().to_owned()
        if t == "gpu__time_duration.sum" {
          has_gpu_dur = true
        } else if t == "Duration" {
          has_dur = true
        }
      }
      if !has_gpu_dur && has_dur {
        metric_col = "Duration"
      }
      preset_nvidia_ncu(
        target_kernel_name=target_name,
        metric_column=metric_col,
        warmup_drop~,
      )
    }
    _ => raise IngestError::UnknownPreset(preset_name)
  }
  let res = ingest_generic_csv(raw_csv, options=opts)
  { ..res, source_format: "preset:\{norm}", }
}
