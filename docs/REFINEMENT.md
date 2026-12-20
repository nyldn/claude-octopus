# Rubric scoring and iterative improvement

Use `/octo:refine <artifact>` or `/octo:ladder <artifact>` to score an artifact,
apply improvements, verify them, and rescore with independent models. The host
coordinates the rounds using the installed `skill-refine`. This is a prompt
workflow, not an unattended scheduler or a new `orchestrate.sh refine` command.

The default target is 95/100, with eight improvement rounds, 60 minutes, 30
external calls, and three stalled rounds. The first limit reached ends the run
unless the user explicitly authorizes extending the existing run with
`refinement-run.py extend`. Research and retries share the call budget.
`--review-only` scores the artifact and returns recommendations without edits.
Explicit model choices and project approval requirements remain in force.

Set a budget with `--max-rounds <1..50>`, `--max-minutes <positive integer>`,
`--max-calls <positive integer>`, and `--max-stalls <0..20>` (`0` disables
stall-halting until time, call, round, or target limits). Use `--target <0..100>`
to change the score target or `--rubric <file>` to supply a rubric. These are
instructions to the host workflow, not flags for `orchestrate.sh`.

```text
/octo:refine plan.md --max-rounds 8 --max-minutes 60 --max-calls 30 --max-stalls 3
/octo:refine draft.md --review-only
```

## Rubric strategy

Use a supplied rubric first. Otherwise start with
[`config/refinement-rubrics.md`](../config/refinement-rubrics.md), adapt it to
the artifact, and research only uncovered domain requirements. Freeze the
criteria, weights, minimums, target, and guards before the baseline. If a rubric
must change, rescore the original and best artifact against the new version.
Scores from different rubrics are not an improvement trajectory.

Two independent providers judge the same candidate without prior scores or the
target in their prompts. The host preserves their actual responses and runtime
identities. The lower total is the reported aggregate. This conservative rule
does not remove model bias or turn the score into a probability of correctness.

Before any external call, including model-assisted research, inspect every field
selected for the outgoing request for credentials and private tokens. Include the
candidate, supporting evidence, user-supplied rubric, purpose, constraints, and
guard evidence. Before each judge dispatch, inspect the complete frozen blind
prompt, and repeat the inspection for any new content. Do not open unrelated
credential files, enumerate their
keys, or scan the whole repository. If a selected input contains a secret, stop
and name that input without quoting its values. Do not silently redact or
change the frozen candidate. Host inspection is not an automatic secret scanner.

The mandatory judge adapter stages only the blind request in a fresh private
directory. Claude requires `--restricted --safe-mode`, Read/Glob/Grep and no
ambient MCP. Codex uses a scoped filesystem profile admitting only that directory
and platform runtime files, disables tool network access and approval escalation,
clears the tool-process environment, and disables MCP, apps, plugins, hooks and
memory. On Linux, the sandbox gets a fixed system PATH so Codex can use the
distro's Bubblewrap. Sandbox startup can read the resolved native Codex
executable and its packaged sandbox helper when present. This also covers npm
installs, where the launcher is a JavaScript wrapper. Before dispatch, a
local Codex sandbox probe must read the request and reject an unrelated
sentinel. Unsupported clients fail before a provider call.
The staging directory is removed after dispatch. Provider authentication stays
with the client; credentials are not copied into the request directory.

This confines model file tools; it is not an OS sandbox around the trusted CLI
client itself or its authentication code. Only candidate, rubric, purpose,
constraints and guard evidence selected by the host belong in the blind prompt.
External research needs an equally constrained adapter or must stop with a named
capability gap. A scratch directory or a prompt instruction alone is insufficient.
Authentication retries remain disabled and every reserved call counts as an attempt.

The workflow keeps the best verified candidate. Intermediate rounds are accepted
when all guards pass, no already-passing criterion drops below its minimum, no
judge's blocker count increases (count-based per provider; free-text blocker
identity is not tracked), and either the exact rational conservative score
improves or an equal exact score reduces total blockers, reduces criterion
failures, or newly achieves strict target eligibility (for example, resolving
judge disagreement within `max_disagreement`). Final target attainment
(`target_met: true`) remains strictly gated: it cannot pass with a blocking
finding, failed or unverified required check, a criterion below its minimum, or
a total-score gap above `max_disagreement` (optional in `rubric.json`, default
10 points). CI and approval requirements still apply.

## Score file contract

`scripts/refinement-score.py` uses Python 3's standard library. It validates
structure, exact artifact and rubric hashes, criterion coverage, weights,
evidence presence, guard results, and score arithmetic. It does not execute
checks or prove that model evidence is correct. The host must inspect the
actual artifact, provider results, and check outputs before supplying them.

Example `rubric.json` with one criterion for brevity:

```json
{
  "schema_version": 1,
  "target": 95,
  "max_disagreement": 10,
  "criteria": [{
    "id": "requirements",
    "description": "Every stated requirement has an implementation and acceptance check",
    "weight": 100,
    "minimum": 3,
    "anchors": {
      "0": "No requirement is addressed",
      "1": "Most requirements have no proposed implementation",
      "2": "Some requirements lack an owner or acceptance check",
      "3": "All requirements have owners and checks, with minor ambiguity",
      "4": "All requirements have traceable implementations and verified acceptance evidence"
    }
  }],
  "guards": [{"id": "acceptance", "description": "Run the project's acceptance checks"}]
}
```

Use 3 to 8 criteria for ordinary artifacts. Preserve more criteria when a user
rubric or the existing PRD framework requires them. Weights must be positive and
total 100. Scores and minimums range from 0 to 4; fractional values are allowed.
Every criterion needs five nonempty anchors. Optional `max_disagreement` accepts
a finite number in `0..100` (default `10`); `refinement-score.py` emits
`max_disagreement` in its JSON output and requires `disagreement <= max_disagreement`
for `target_met: true`. A 0-to-10 input score maps to
`score * 4 / 10`. Each contribution is `weight * score / 4`.

Each judge returns `criteria` and `blockers`. The host adds verified provider,
model, effort, and hashes from dispatch metadata, then assembles this envelope:

```json
{
  "artifact_sha256": "<SHA-256 of the exact artifact snapshot bytes>",
  "judges": [
    {
      "provider": "claude",
      "model": "<actual resolved model ID>",
      "effort": "<actual effort or unsupported>",
      "rubric_sha256": "<SHA-256 of the full frozen rubric bytes>",
      "artifact_sha256": "<same artifact hash>",
      "criteria": [{"id": "requirements", "score": 3.5, "evidence": "Section 4 leaves retry acceptance untested"}],
      "blockers": []
    },
    {
      "provider": "codex",
      "model": "<actual distinct resolved model ID>",
      "effort": "<actual effort or unsupported>",
      "rubric_sha256": "<same rubric hash>",
      "artifact_sha256": "<same artifact hash>",
      "criteria": [{"id": "requirements", "score": 3.8, "evidence": "Section 4 covers requirements R1-R8; retry bounds need clarification"}],
      "blockers": []
    }
  ],
  "guards": [{"id": "acceptance", "status": "pass", "evidence": "Acceptance command exited 0; output saved in checks.log"}]
}
```

The values above are illustrative placeholders. Never substitute a guessed
identity for a real result. Exactly one canonical `claude` provider and one
canonical `codex` provider are required, with distinct model IDs. The host takes
these identities from verified dispatch metadata, resolving executor aliases
through the shared provider registry rather than trusting the judge's labels.
The validator rejects executor aliases, alternate casing, and unknown provider
labels; it cannot independently prove the provenance of host-supplied metadata.
Every judge must include exactly the rubric's criterion IDs and nonempty
evidence per criterion — either a nonempty string or a nonempty array of
nonempty strings (joined with `" | "` during validation; empty arrays, blank
entries, and non-string items fail closed). All required guards must appear once,
with status `pass`, `fail`, or `unverified` and nonempty string evidence. Use an empty guard list
only when the artifact has no additional acceptance checks, with that limitation
recorded in the run report. Blockers are nonempty finding strings.

```bash
python3 "$OCTO_ROOT/scripts/refinement-score.py" \
  rubric.json candidate.md assessment.json > score.json
```

Exit 0 means a structurally valid assessment, including a valid assessment
below target. Read `target_met` in the JSON. Invalid input exits 2 with
`valid: false` and `target_met: false`. The validator compares unrounded totals.
Do not round 94.999 up to claim a 95-point pass.

For a set of files, use a deterministic snapshot manifest with ordered relative
paths and per-file SHA-256 hashes. Bind the scores to that manifest and verify
every listed file against it before delivery. For visual or binary artifacts,
hash the delivered bytes and preserve the inspected render beside them.

## Run evidence and limits

Store each candidate and raw provider response in a unique run directory. The
append-only ledger records round, rubric and artifact hashes, actual model IDs,
effort, score report path, calls consumed, elapsed time, usage and known cost,
changes, keep/reject decision, and stop reason. Do not store credentials or
hidden chain-of-thought. Preserve the initial dirty state and concurrent edits.

The host checks budgets and the ledger between actions. The score validator is
not a process supervisor or a spending cap. Provider runtime limits must bound
each call. Missing authentication, a provider failure, an unavailable viewer,
or a limit ends the run with an honest partial result and a named blocker.

Use the final score report only for the exact delivered artifact. Report target
not met when appropriate, plus the best candidate and remaining work. The
command does not commit, merge, deploy, publish, or send artifacts by itself.

## Progress report

The final report includes the original score and every attempted round, with
the changes made and whether the candidate was accepted. It preserves flat
rounds and regressions. Failed assessments have no numeric score. The best
delivered candidate is identified separately from the last attempted round.

On hosts with chart rendering, show horizontal bars on a fixed 0-to-100 scale,
numeric score labels, and a visible target marker. A success color requires a
passing validator result, including its guards and blocking-finding checks.
Different rubric versions get separate progress views. A compact table remains
available when chart rendering is unsupported.

The host builds this view from `trajectory.json`, derived from the saved score
reports and iteration ledger. Each entry includes its round, conservative score,
per-model scores, decision, target result, rubric and artifact hashes, and score
report path. The report also states elapsed time, budget used, and stop reason.

## Persisted run control

`scripts/refinement-run.py` owns the iteration journal and derived trajectory.
It performs no model calls and never modifies the supplied source repository.
Initialize it with the original file or deterministic manifest, provisional
rubric, fixed panel and absolute limits before external research or judging:

```bash
python3 "$OCTO_ROOT/scripts/refinement-run.py" init "$RUN_DIR" \
  "$ORIGINAL_SNAPSHOT" "$RUBRIC_FILE" --deadline "$DEADLINE" \
  --max-calls 30 --max-rounds 8 --max-stalls 3 \
  --claude claude-opus:claude-opus-5-5 \
  --codex codex:gpt-6.1-sol --claude-effort high --codex-effort high
python3 "$OCTO_ROOT/scripts/refinement-run.py" begin "$RUN_DIR" baseline
python3 "$OCTO_ROOT/scripts/refinement-run.py" prepare "$RUN_DIR" \
  "$ORIGINAL_SNAPSHOT" "$GUARDS_FILE"
# Run the mandatory paired dispatch below, then assemble its assessment.
python3 "$OCTO_ROOT/scripts/refinement-run.py" record "$RUN_DIR" "$ASSESSMENT_FILE"
```

Each improvement starts with `begin` before editing and ends with `prepare`
and `record`. Guard results are a JSON array using the score contract. Failed
or unverified improvement guards close the round without model calls. Rejected,
unchanged and guard-failed candidates count toward the configured stall limit
(`--max-stalls`, default 3; `0` disables stall-halting until another budget or
target ends the run). Legacy ledgers without `max_stalls` default to 2
(`two-round stall`). The baseline is round zero and does not consume an
improvement round. Pending rounds must be closed before another begins. Target
success, elapsed time, round limits, stalls and required provider failures stop
further admission. A pair that every failing seat refused before launch reopens
its prepared round instead; see [judge request size](#judge-request-size).

`record` verifies both successful pair exits, input hashes, fixed identities and
prepared guards. It recomputes the score from the assessment and distinguishes
intermediate progress from final target attainment:

- **Intermediate acceptance**: compares exact rational scores (`score_exact`,
  never 6-decimal display rounding) in both ordinary rounds and
  `correction-best` selection. Acceptance requires all guards to pass, no
  already-passing criterion to fall below its minimum, no judge's blocker count
  to increase (per-provider `blocker_counts`; count-based rather than free-text
  blocker identity), no loss of strict target eligibility, and verified
  progress — either `score_exact > best.score_exact`, or
  `score_exact == best.score_exact` with fewer total blockers, fewer criterion
  failures, or newly achieved strict target eligibility (such as resolving
  judge disagreement within `max_disagreement`). Genuine intermediate progress
  can be retained even when baseline criterion failures, blockers, or judge
  disagreement above `max_disagreement` remain.
- **Final target attainment (`target_met: true`)**: remains strictly gated on
  `score >= target`, zero criterion failures, zero blockers, all guards passing,
  and `disagreement <= max_disagreement` before the deadline. While a rubric
  correction with a distinct retained best is active, provisional eligibility
  stays internal and `best.target_met` remains `false` until both required
  rescoring phases finish cleanly.

The best snapshot stays separate from later rejected attempts.
Rubric corrections retain the existing explicit transition and rescore the
original first; counters and call limits are preserved.

When the user explicitly authorizes additional time, calls, rounds, or stall
allowance for an open or soft-stopped run (time, rounds, calls, stalls, or
manual stop), extend the existing run in place instead of creating a duplicate
run directory and re-spending baseline calls:

```bash
python3 "$OCTO_ROOT/scripts/refinement-run.py" extend "$RUN_DIR" \
  --reason "User authorized 4 more rounds and 20 more minutes" \
  --deadline "$NEW_DEADLINE" --max-calls 40 --max-rounds 12 --max-stalls 3
```

`extend` validates a bounded reason (1..2000 chars), evaluates live expiration
before allowing extension, enforces monotonic non-decreasing `deadline`,
`max_calls`, `max_rounds` (up to 50), and `max_stalls` (`0..20`, where `0`
disables stall-halting and is more permissive than any positive limit, so
`N -> 0` is allowed and `0 -> N` is refused), and requires remaining capacity
for scoring (`4` calls during `correction-original` preparation, `2` calls
otherwise) plus another round when no pending round is open. It resets
`stalls` to `0` only when reopening a stall stop or changing `--max-stalls`;
otherwise it preserves the existing stall count. It forbids extending
`"target reached"`, provider/judge failures (persisted independently via
`terminal_failure` even after deadline expiry, with failed manifests reconciled
under `.dispatch-lock`), incomplete or expired rubric corrections, a
late-scored `best` that already met target under the current rubric (instructing
the host to report it as late instead of spending more calls), and non-refused
pending rounds. When a prepared round was refused before launch with exhausted
call budget, `extend` is permitted directly on that reconciled pending round
(keeping `pending` intact for immediate redispatch under a new pair ID), and
unscored attempts are excluded from `"unchanged candidate"` duplicate detection
so close-then-extend recovery also works. If a run stopped before a validated
baseline was recorded and is later extended, the next round resumes baseline
assessment against `original_sha256` while preserving spent calls and earlier
attempt rows. Refresh `RUN_DEADLINE_UNIX` and `MAX_CALLS` from the `extend`
(or `status`) output before calling `refinement-pair.py`. It records a
`budget-extended` event in `iterations.jsonl`, never resets `calls.jsonl`,
`original.snapshot`, `original_sha256`, `started_at`, `seats`, `rounds`,
`reservations`, or `best`, and reconciles `calls.jsonl` against the journal's
authoritative `reservations` and per-version budget history (failing closed on
deleted, truncated, count-reduced, restamped, or forged entries).

Use `reserve RUN_DIR UNIQUE_ID COUNT` before research or model-assisted edits.
It protects required remaining scoring capacity (`4` calls during
`correction-original` preparation, `2` calls for ordinary rounds or
`correction-best`). All calls share `calls.jsonl`, authoritative journal
`reservations`, and `.dispatch-lock`. Use `status RUN_DIR` after interruption
and `stop RUN_DIR REASON` when ending an incomplete run. `iterations.jsonl` is
authoritative; `trajectory.json` is a derived view. Never hand-write decisions
in either file. Existing unmanaged runs are preserved as read-only evidence.
Initialization refuses an existing call or iteration ledger. Do not move a
stopped run to a new directory to bypass a limit.

The host still verifies secret inspection, declared guard evidence, original
source preservation and manifest backing files. The controller cannot prove a
model judgment, a visual inspection, account access or a native application
result. The generic classifier treats successful structured assessments as
answer data, so quoted context-limit text does not become a provider refusal.
Nonzero exits and actual provider error envelopes still fail.

## Paired dispatch and readiness evidence

The host resolves explicit Claude and Codex models and efforts, inspects inputs
for secrets, freezes one blind request, and runs guards before scoring. It calls
`scripts/refinement-pair.py` with the private run directory, unique pair ID,
prompt path, candidate path, rubric path, absolute run deadline, total call limit,
Claude `executor:model`, Claude effort, Codex `executor:model`, and Codex effort.
The helper reserves both calls in `calls.jsonl` and saves the pair manifest before
launch. Both seats run through the mandatory `refinement-judge.sh` adapter.

Reserve other external calls with `refinement-run.py reserve`. It records
`pair_id`, `calls`, `deadline`, and `max_calls` under `.dispatch-lock`. Preserve the deadline and total
budget on resume. Failed and interrupted reservations remain spent. A pair ID
cannot dispatch twice. A stale lock requires inspection of its saved evidence.
The pair helper waits for both seats under one deadline and cancels only its own
process groups. It produces raw responses, never valid-score claims. The host
must inspect both result identities, assemble the assessment, and run the score
validator. One successful seat cannot become a passing pair.

### Judge request size

The candidate travels inside the frozen request, so the whole request must fit
each judge's input budget. Judges do not use the ordinary workflow budget
(`OCTOPUS_CONTEXT_BUDGET`, 12,000 tokens by default) or any role share. Their
budget is `OCTOPUS_REFINEMENT_CONTEXT_BUDGET`, default 200,000 tokens, capped by
the transport limit and the pinned model's context window, less the output and
overhead reserves. The default stays below the 272,000-token threshold where
some models bill the whole request at a higher rate. Set the override in the
environment that runs the pair helper, and keep it the same for the whole run.

A judge request is never summarized or truncated. Before it reserves any calls,
the pair helper runs `scripts/helpers/refinement-admission.sh` for both seats.
That helper uses the same context-budget code as dispatch and calls no model.
If the request does not fit, the helper names each seat's estimated tokens and
budget, and nothing is reserved or journaled. Keep the prepared candidate,
because `prepare` froze its hash. Raise the budget within the model windows and
dispatch the same pair ID. A candidate that cannot fit at those caps cannot be
scored in this run. Choose any deterministic projection before initializing a
run, as phase 2 describes.

If a seat still refuses its request before its judge model is called, for
example because the environment changed after the check or the read boundary
could not be established, the seat writes a controlled `admission-refused` marker. The helper
then waits for the other seat to finish, because it may already be judging.
When every failed seat was refused that way, the helper sets the manifest state to `refused`,
returns the round to `prepared`, and keeps the run open. The two reserved calls
stay counted, because a local marker file must not be able to return budget.
Dispatch the same prepared candidate under a new pair ID; refused pair IDs are
never reused. If finalization was interrupted before the round reopened, run
`refinement-run.py status RUN_DIR`: it reopens a judging round whose saved
manifest says `refused`. Any seat that failed without a marker still stops the run as a
required provider failure. Failure messages quote only refusal markers, never
raw seat output; inspect `PAIR/N/stderr` for other failures.

A material rubric correction uses the same run and ledger. Append
`--rubric-correction PREVIOUS_SHA256 REASON` to the first pair command under
the corrected rubric, with the latest rubric hash and a specific reason of at
most 2,000 characters. That pair must rescore the original candidate. The helper
records the new `rubric_version`, both hashes and the reason before dispatch.
Rescore the best candidate next under that version with a new pair ID. Keep
the fixed models, efforts, deadline and total call limit; both pairs consume
the remaining budget. Silent changes and stale hashes fail. Restoring historical
rubric bytes also creates a new version rather than reusing earlier assessments.
Retain earlier assessments and compare scores only within a rubric version.

Use `scripts/helpers/preflight.sh --providers claude,codex --json` for this fixed
panel. The public dashboard still checks all detectable providers when neither
a panel nor council roster is pinned. A panel does not change the council roster.
Optional version/model diagnostics check the selected providers only.

To preserve selection evidence, add `--run-id RUN --report-out PRIVATE_PATH`.
Reuse it with the same panel and run ID using `--report-in PRIVATE_PATH` within
120 seconds. Reports refuse changed scope, schema version, configuration metadata,
binary metadata, quota/policy metadata, or readiness status/reason/check kind.
They contain no credential values. Every reuse performs fresh readiness checks.
Pass it through preparation with `OCTOPUS_PREFLIGHT_PROVIDERS=claude,codex`,
`OCTOPUS_PREFLIGHT_REPORT=PRIVATE_PATH`, and `OCTOPUS_PREFLIGHT_RUN_ID=RUN`.
These reports are selection evidence only. They cannot authorize dispatch or skip
current per-seat credential, quota, and policy checks.

## Phase resources and delivery checks

`skills/skill-refine/SKILL.md` and `skills/flow-discover/SKILL.md` are canonical
always-loaded contracts. Their nested `references/` files contain ordered phase
instructions. Hosts resolve these resources under the installed plugin root.
Skill sync preserves both canonical directories and generates their Claude entry
copies under `.claude/skills/`. Both hosts use the same root phase files.
Do not edit those generated Claude copies. Native plugin packaging retains the
root resources; standalone entry-file copies alone are insufficient.

Run these focused offline checks before integration:

```bash
bash tests/unit/test-refinement-efficiency.sh
bash tests/unit/test-provider-readiness-contract.sh
bash tests/unit/test-preflight-roster.sh
bash tests/unit/test-refinement-judge.sh
bash tests/unit/test-provider-rejection-classification.sh
bash -n scripts/lib/preflight.sh scripts/helpers/preflight.sh scripts/helpers/check-versions.sh scripts/build-codex-skills.sh
```

The efficiency suite tests packaging in a disposable fixture, including repeated
sync, resource discovery, inert judge overlap, reservation rejection, failure,
deadline and cancellation. It invokes no live models. Root integration runs
`make sync`, `make ci-quick`, and exact-head hosted checks. Local tests do not
establish installed-host acceptance or authorize publishing a release.

A rubric correction recalibrates the original, including any known failed
baseline guards, before rescoring the retained best. Provisional target
eligibility stays internal and `best.target_met` remains `false` until both
distinct artifacts have been rescored cleanly before the deadline. If the
retained best is the original itself, the original pair covers both; do not
score identical bytes again. A correction preserves stalled-round counts and
needs capacity for both rescores before it starts.

If correction stops before both rescores finish, the controller retains the
previously accepted artifact and its score under the previous rubric. It marks
the correction incomplete and clears target success. Delivery preserves the
first recorded stop reason.
