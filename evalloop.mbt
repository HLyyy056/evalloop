///|
/// Semantic version of EvalLoop.
pub const VERSION : String = "0.2.0"

///|
pub using @stat {
  type AbaConfig,
  type AbaResult,
  type AbaVerdict,
  type Alternative,
  type CaseMeasurement,
  type CaseRole,
  type ConfidenceInterval,
  type DiffConfidenceInterval,
  type MannWhitneyResult,
  type MetricDirection,
  type MultiCaseResult,
  type MultiCaseVerdict,
  type SampleSummary,
  type StatError,
  bootstrap_diff_ci,
  bootstrap_median_ci,
  consistent_mad,
  drop_warmup,
  evaluate_aba,
  evaluate_multi_case,
  iqr,
  mann_whitney_u,
  median,
  summarize,
}

///|
pub using @gate {
  type AdmissionDecision,
  type AdmissionGate,
  type FalsificationSpec,
  type GateConfig,
  type GateViolation,
  type Hypothesis,
  type ParamBucketSpec,
  type ParamSchema,
  type ParamValue,
  type TrackPolicy,
  type TrackStatus,
  compute_source_fingerprint,
}

///|
pub using @ledger {
  type InflightJob,
  type LedgerEntry,
  type LedgerEventKind,
  type ReplaySummary,
  type TrialRecord,
  type WalError,
  type WalLedger,
  parse_jsonl,
  replay_entries,
  verify_integrity,
}

///|
pub using @engine {
  type CaseSpec,
  type EngineError,
  type EnginePhase,
  type EngineStatus,
  type ExperimentConfig,
  type ExperimentEngine,
  type HaltKind,
  type RecoveryOutcome,
  type SessionDiagnostics,
  classify_halt_kind,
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
pub using @mcp {type EvalLoopMcpServer}
