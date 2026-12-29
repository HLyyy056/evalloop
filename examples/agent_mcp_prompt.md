# Autonomous AI Coding Agent Workflow with EvalLoop MCP

Drop this instruction block into your repository's `CLAUDE.md`, `.cursorrules`, or Agent system prompt to turn Claude Code, Cursor, Codex, or Antigravity into a **scientifically governed autonomous optimization agent** backed by EvalLoop's 18-tool MCP server.

---

## 1. Register the MCP Server

```json
{
  "mcpServers": {
    "evalloop": {
      "command": "/path/to/evalloop.exe",
      "args": ["mcp", "--run-dir", "/path/to/evalloop_run"]
    }
  }
}
```

---

## 2. Drop-In Agent Instructions (`CLAUDE.md` / System Prompt)

```markdown
## Performance Optimization Protocol (Governed by EvalLoop MCP)

Whenever optimizing code latency, throughput, or LLM evaluation pass rates,
you MUST treat the `evalloop` MCP server as the sole authority for accepting
or reverting edits:

1. **Inspect session state & prior knowledge first**
   - Call `evalloop_get_status` and `evalloop_query_kb` before proposing edits.
   - Never propose work on a locked track (`tracks[].locked == true`); pivot
     to an open track listed in `available_tracks`.

2. **Submit a falsifiable hypothesis BEFORE editing**
   - Call `evalloop_propose_hypothesis` with:
     - exact `target_files` (must stay inside frozen `allowed_files`),
     - structured `params` (checked against numeric/enum bucket deduplication),
     - `patch_content` (SHA-256 deduplicated against past failed patches),
     - falsification contract (`expected_direction`, `min_expected_rel_gain`,
       `falsify_if`, `guard_invariants`).
   - If the AdmissionGate rejects the proposal (`DuplicateParamBucket`,
     `DuplicateSourceFingerprint`, `TrackLocked`), do NOT compile or benchmark;
     immediately formulate an orthogonal hypothesis.

3. **Plan sample size & run counterbalanced measurements with correctness verification**
   - Before running expensive benchmarks, call `evalloop_plan_evaluation` (or
     `evalloop plan --run-dir /path/to/evalloop_run --protocol abba --blocks 10 --check-stdout-match`)
     to verify that planned blocks/samples can mathematically reach the active
     `next_eval_alpha` threshold.
   - For single-case native workloads, run:
     `evalloop exec-aba --cmd-a "<baseline>" --cmd-b "<candidate>" --blocks 10 --order abba --check-stdout-match --run-dir /path/to/evalloop_run`
     (strict raw-byte SHA-256 stdout verification by default).
   - For multi-case `Primary + Guard` suites, call `evalloop_start_eval` to
     acquire a unique `job_id`, collect `A1 -> B -> A2` samples for EVERY
     frozen case, and settle via `evalloop_evaluate_aba` with that exact `job_id`.
   - For long-running benchmarks (>5 min), periodically call `evalloop_heartbeat`
     with the active `job_id` to renew the live task lease without modifying the WAL.

4. **Obey `final_decision` unconditionally**
   - `Promote`: keep the candidate code as the new active baseline.
   - `PendingConfirmation`: call `evalloop_start_eval` for a fresh confirmation
     `job_id` and re-measure independently before keeping the change.
   - `Revert` / `DriftHalt`: immediately `git checkout` / restore the previous
     best snapshot — even if `statistical_verdict` looked positive (e.g., guard
     regression, SHA-256 accuracy mismatch, or falsified expected gain).

5. **Finish with an auditable report**
   - When `status.phase` reaches `Halted` (`GoalReached` or budget exhausted),
     call `evalloop_generate_report` (`format: "markdown"` and `"html"`) and
     summarize the verified wins, blocked traps, and WAL tip hash.
```

---

## 3. Example Closed-Loop Transcript (Real `moonbit_csv_real` Workload)

```text
Turn 1  Agent -> evalloop_propose_hypothesis(h-01-broken-fast, track="quick_hacks")
        EvalLoop -> Admitted (PendingCandidate)
        Agent -> evalloop exec-aba --order abba --blocks 10 --check-stdout-match --run-dir ./run
        EvalLoop -> statistical_verdict=AccuracyFailed, final_decision=Revert
                    (105.44 -> 62.25 ms [+40.82%], exit 0, BUT stdout SHA-256 mismatch!)
        Agent -> Reverts broken_fast shortcut.

Turn 2  Agent -> evalloop_propose_hypothesis(h-02-noisy-noop, track="quick_hacks")
        EvalLoop -> Admitted -> exec-aba -> statistical_verdict=NoGain (+2.51% < 3%),
                    final_decision=Revert, TrackLocked("quick_hacks")!
        Agent -> Sees quick_hacks locked; pivots to open track "zero_alloc_scanner".

Turn 3  Agent -> evalloop_propose_hypothesis(h-03-zero-alloc-scan, track="zero_alloc_scanner")
        EvalLoop -> Admitted -> exec-aba -> 107.13 -> 14.08 ms (+86.86%, Wilcoxon p=0.0020,
                    stdout SHA-256 exact match) -> final_decision=Promote -> GoalReached!
        Agent -> Calls evalloop_generate_report(format="markdown") & stops cleanly.
```
