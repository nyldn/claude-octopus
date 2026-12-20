## 4. Improve, verify, and rescore

Review-only mode stops after the baseline, with suggested changes. Otherwise
choose the highest-impact verified deficits. Before editing, run
`refinement-run.py begin RUN_DIR UNIQUE_PAIR_ID`. A refusal ends the run; do
not bypass it with a direct pair call or a fresh directory. Revise a new candidate
copy so the retained best snapshot and its supporting files remain unchanged. Apply the
improvements before rescoring. For code, use the repository's deterministic
checks; for plans, check dependencies, ownership, estimates, and acceptance
evidence; for factual prose, verify claims and citations; for visual work,
inspect the rendered result. Do not replace execution evidence with a promise.

Run guards before requesting new scores. Run
`refinement-run.py prepare RUN_DIR CANDIDATE_SNAPSHOT GUARDS_FILE` with their
complete results. Dispatch only if `pending.phase` is `prepared`. Record the
completed assessment with `refinement-run.py record RUN_DIR ASSESSMENT_FILE`.
The controller recomputes acceptance; do not copy a judge's total or manually
mark an improvement accepted. A failed guard consumes a round and
cannot produce an accepted candidate. Do not repeatedly rescore identical
bytes hoping for a higher number. A genuine change starts the next round with
two fresh independent judge calls under the frozen rubric and fixed panel.

Keep an intermediate candidate only when all guards pass, no already-passing
criterion falls below its minimum, the blocker count does not increase, and
verified progress occurs: either a higher conservative score, or an equal
conservative score with fewer blockers or fewer criterion failures. A candidate
below target — including one with remaining baseline blockers, criterion
failures, or judge disagreement above `max_disagreement` — can still be
retained as the best valid improvement so far, while `target_met` remains
`false`. Final target success (`target_met: true`) still requires
`score >= target`, zero criterion failures, zero blockers, passing guards, and
`disagreement <= max_disagreement`. Keep the original if no candidate meets the
intermediate acceptance rules. Reject score gains caused by unverifiable claims,
lost constraints, or rubric drift. Record flat rounds without deficit reduction
and rejected candidates as stalls. On material judge disagreement, inspect the
conflicting evidence; do not recruit extra judges until someone passes it.
An unresolved disagreement above `max_disagreement` still prevents target
success.

After each round, report the score trajectory, accepted changes, remaining
deficits, and budget used. Stop on target success, round/call/time limit,
configured stall limit (`--max-stalls`, default 3; `0` disables stall-halting
until another budget is reached), user cancellation, missing evidence, or a
provider failure. Preserve artifacts and counters on interruption. Resume only
after checking the rubric, candidate, provider panel, and original hashes
against the ledger.

Use `refinement-run.py status RUN_DIR` after interruption. It checks the saved
original and limits without launching anything. Resume the pending result
or remaining edit work; never redispatch a reserved pair. When a run needs more
budget or stops on a soft limit (time, rounds, calls, or stalls) and the user
explicitly authorizes continuing, extend the existing run in place instead of
creating a duplicate run directory and re-spending baseline calls:

```bash
python3 "$OCTO_ROOT/scripts/refinement-run.py" extend "$RUN_DIR" \
  --reason "$EXTENSION_REASON" [--deadline "$NEW_DEADLINE_UNIX"] \
  [--max-calls "$NEW_MAX_CALLS"] [--max-rounds "$NEW_MAX_ROUNDS"] \
  [--max-stalls "$NEW_MAX_STALLS"]
```

`extend` records a `budget-extended` event, preserves `calls.jsonl`,
`original.snapshot`, `rounds`, and `best`, enforces monotonic non-decreasing
time/call/round limits, and refuses pending rounds, `target reached`, or
provider-failure stops. On cancellation or missing evidence, run
`refinement-run.py stop RUN_DIR REASON`. Keep the same journal and panel. A
provider failure stops the managed run.
