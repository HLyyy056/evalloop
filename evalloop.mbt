///|
/// Semantic version of EvalLoop.
pub const VERSION : String = "0.5.1"

///|
pub using @stat {
  type AbaConfig,
  type AbaResult,
  type AbaVerdict,
  type AccuracyStatus,
  type Alternative,
  type CaseMeasurement,
  type CaseRole,
  type ConfidenceInterval,
  type DiffConfidenceInterval,
  type EvaluationPlan,
  type InterleavedBlock,
  type InterleavedResult,
  type MannWhitneyResult,
  type MetricDirection,
  type MultiCaseResult,
  type MultiCaseVerdict,
  type PairedBinaryCounts,
  type PairedBinaryResult,
  type PairedBinaryVerdict,
  type SampleSummary,
  type ScoringMode,
  type StatError,
  MIN_CASE_WEIGHT,
  MWU_EXACT_MAX_PRODUCT,
  WILCOXON_EXACT_MAX_N,
  aggregate_weighted,
  autocorr_lag1,
  bootstrap_aba_conservative_ci,
  bootstrap_diff_ci,
  bootstrap_median_ci,
  bootstrap_pooled_multi_case_ci,
  consistent_mad,
  derive_seed,
  drop_warmup,
  effective_sample_size,
  evaluate_aba,
  evaluate_interleaved_blocks,
  evaluate_multi_case,
  evaluate_paired_binary,
  evaluate_paired_binary_counts,
  fmt_fixed,
  fmt_pct,
  hodges_lehmann_shift,
  holm_bonferroni,
  iqr,
  mann_whitney_min_two_sided_p,
  mann_whitney_u,
  mcnemar_exact_p,
  median,
  plan_statistical_evaluation,
  summarize,
  wilcoxon_min_two_sided_p,
  wilcoxon_signed_rank,
}

///|
pub using @gate {
  type AdmissionDecision,
  type AdmissionGate,
  type FalsificationSpec,
  type GateConfig,
  type GateViolation,
  type Hypothesis,
  type MechanismContract,
  type ParamBucketSpec,
  type ParamSchema,
  type ParamValue,
  type TrackPolicy,
  type TrackStatus,
  compute_raw_bytes_sha256,
  compute_source_fingerprint,
}

///|
pub using @ledger {
  type InflightJob,
  type EnvironmentFingerprint,
  type HoldoutCategory,
  type HoldoutVerdict,
  type LedgerEntry,
  type LedgerEventKind,
  type ReplaySummary,
  type TrialRecord,
  type WalError,
  type WalLedger,
  compute_json_hash,
  parse_jsonl,
  replay_entries,
  verify_integrity,
}

///|
pub using @engine {
  type CaseSpec,
  type ContractOutcome,
  type EngineError,
  type EnginePhase,
  type EngineStatus,
  type EvaluationDecision,
  type ExperimentConfig,
  type ExperimentEngine,
  type FinalDecision,
  type HaltKind,
  type HoldoutPolicy,
  type RecoveryOutcome,
  type SanitizedHoldoutResult,
  type SessionDiagnostics,
  type SessionEvalPlan,
  type StatisticalVerdict,
  alpha_for_test,
  classify_halt_kind,
  compute_holdout_suite_hash,
  diagnose_session,
}

///|
pub using @kb {
  type ContextFeatures,
  type FeatureWeights,
  type KbEntry,
  type KbOutcome,
  type KbQuery,
  type KnowledgeBase,
  type ScoredKbMatch,
}

///|
pub using @report {
  render_aba_distribution_svg,
  render_html_report,
  render_markdown_report,
  render_tracks_svg,
  render_trajectory_svg,
}

///|
pub using @ingest {
  type CsvFilter,
  type CsvIngestOptions,
  type FilterOp,
  type IngestError,
  type IngestResult,
  type LlmMetricField,
  encode_csv,
  extract_json_path,
  ingest_csv_preset,
  ingest_generic_csv,
  ingest_generic_json,
  ingest_generic_jsonl,
  ingest_hyperfine_aba,
  ingest_hyperfine_json,
  ingest_llm_eval_jsonl,
  ingest_llm_paired_jsonl,
  parse_csv,
}

///|
pub using @mcp {
  type EvalLoopMcpServer,
  type McpAccessKind,
  classify_mcp_request,
}
