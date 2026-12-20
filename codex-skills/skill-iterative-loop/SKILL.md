---
name: skill-iterative-loop
description: "Run tasks in a loop until goals are met — use for iterative refinement, polling, or convergence"
metadata:
  short-description: "Repeat implementation and checks toward a defined goal"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-iterative-loop` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Iterative Loop Execution

## Overview

Systematic iterative execution with clear goals, exit conditions, and progress tracking.

**Core principle:** Define goal → Set max iterations → Execute → Evaluate → Loop or complete.


## When to Use

**Use this skill when user wants to:**
- Execute a task multiple times with refinements
- Loop until a condition is met
- Iteratively improve something (code, tests, performance)
- Retry operations with modifications
- Progressive enhancement in rounds

**Do NOT use for:**
- Single execution ("run tests once")
- Manual step-by-step work
- Infinite loops without bounds
- Simple retry logic (use skill-debug)


## The Process

### Phase 1: Loop Setup

#### Step 1: Understand the Intent

```markdown
**Loop Intent:**

Goal: [what should be achieved]
Success criteria: [how do we know we're done]
Max iterations: [safety limit]
Per-iteration tasks: [what to do each loop]
```

#### Step 2: Clarify Parameters

Use AskUserQuestion if unclear:

- **Max iterations:** How many times maximum?
- **Success condition:** What indicates we can stop early?
- **Per-iteration actions:** What exactly to do each round?
- **Failure handling:** What if it never succeeds?

#### Step 3: Safety Checks

```markdown
**Safety Validation:**

- [ ] Max iterations defined (no infinite loops)
- [ ] Success condition is measurable
- [ ] Each iteration makes progress
- [ ] Failure exit strategy exists
- [ ] User aware of potential duration
```

**Never proceed without max iterations defined.**


### Phase 2: Loop Execution

#### Step 1: Initialize Loop

```markdown
**Starting Iterative Loop**

Goal: [description]
Max iterations: [N]
Success criteria: [condition]


### Iteration 1 / [N]
```

#### Step 2: Execute Iteration

For each iteration:

```markdown
**Iteration [current] / [max]**

**Actions:**
1. [Action 1]
   → [result/output]
2. [Action 2]
   → [result/output]
3. [Action 3]
   → [result/output]

**Evaluation:**
- Success criteria met? [Yes/No]
- Progress made? [Yes/No]
- Issues found: [list any issues]

**Status:** [Continue/Success/Need intervention]

```

#### Step 3: Progress Tracking

Use task plan tool to track iterations:

```
Iteration Progress:
✓ Iteration 1 - [what was done]
✓ Iteration 2 - [what was done]
⚙️ Iteration 3 - [in progress]
- Iteration 4 - [pending]
- Iteration 5 - [pending]
```


### Phase 3: Exit Conditions

#### Exit Condition 1: Success

```markdown
🎉 **Success! Loop complete.**

**Goal achieved:** [description]
**Iterations used:** [N] / [max]

**Final state:**
[description of what was achieved]

**Summary of iterations:**
1. Iteration 1: [what happened]
2. Iteration 2: [what happened]
...
N. Iteration N: [what happened] ✓ Success
```

#### Exit Condition 2: Max Iterations Reached

```markdown
⚠️ **Max iterations reached without full success**

**Iterations completed:** [max]
**Goal:** [description]
**Current state:** [how close we got]

**Progress made:**
- [Improvement 1]
- [Improvement 2]
- [Improvement 3]

**Remaining issues:**
- [Issue 1]
- [Issue 2]

**Options:**
1. Accept current state (substantial progress made)
2. Continue with [N] more iterations
3. Change approach (current method may not work)

What would you like to do?
```

#### Exit Condition 3: No Progress Detected

```markdown
🛑 **Stopping early: No progress detected**

**Iteration:** [N] / [max]
**Reason:** Last [M] iterations showed no improvement

**Analysis:**
This suggests the current approach may be fundamentally flawed.

**Recommendation:**
Rather than continue looping, let's:
1. Analyze why no progress is being made
2. Consider alternative approaches
3. Re-evaluate the goal or success criteria

Shall we pause and reassess?
```


## Common Patterns

### Pattern 1: Loop with Testing

```
User: "Loop around 5 times auditing, enhancing, testing, until it's done"

Implementation:

**Loop Goal:** Code passes all quality gates
**Max Iterations:** 5
**Per-iteration:**
1. Audit code for issues
2. Enhance/fix identified issues
3. Run tests
4. Check if all pass

**Success:** All tests pass + no issues found

Execute:
Iteration 1:
- Audit → Found 8 issues
- Fix → Fixed 8 issues
- Test → 2 tests still failing
- Continue

Iteration 2:
- Audit → Found 2 new issues from fixes
- Fix → Fixed 2 issues
- Test → All tests pass ✓
- Success! Stopping early (2/5 iterations used)
```

### Pattern 2: Performance Optimization Loop

```
User: "Keep trying optimizations until we hit < 100ms response time"

Implementation:

**Loop Goal:** Response time < 100ms
**Max Iterations:** 10
**Per-iteration:**
1. Measure current performance
2. Identify bottleneck
3. Apply optimization
4. Re-measure

**Success:** Response time < 100ms

Execute:
Iteration 1: 450ms → Cache database queries → 280ms (Continue)
Iteration 2: 280ms → Add index to frequent query → 150ms (Continue)
Iteration 3: 150ms → Implement response compression → 85ms (Success!)
```

### Pattern 3: Retry with Backoff

```
User: "Try deploying, retry up to 3 times if it fails"

Implementation:

**Loop Goal:** Successful deployment
**Max Iterations:** 3
**Per-iteration:**
1. Attempt deployment
2. Check status
3. If failed, wait before retry

**Success:** Deployment succeeds

Execute:
Iteration 1: Deploy → Failed (API timeout) → Wait 10s
Iteration 2: Deploy → Failed (API timeout) → Wait 20s
Iteration 3: Deploy → Success ✓
```

### Pattern 4: Incremental Refinement

```
User: "Iterate 4 times improving the error messages based on user feedback"

Implementation:

**Loop Goal:** Error messages meet clarity standard
**Max Iterations:** 4
**Per-iteration:**
1. Review current error messages
2. Identify confusing ones
3. Rewrite for clarity
4. Evaluate against criteria

**Success:** All messages rated 8+/10 for clarity

Execute each iteration with progressive improvement
```


## Integration with Other Skills

### With skill-debug

```
Loop for debugging:
"Keep debugging until all tests pass, max 5 tries"

Each iteration:
- Use skill-debug to investigate failure
- Apply fix
- Re-run tests
- Evaluate
```

### With skill-audit

```
Loop for comprehensive checking:
"Loop 3 times auditing different aspects"

Iteration 1: Audit security
Iteration 2: Audit performance
Iteration 3: Audit accessibility
```

### With skill-tdd

```
Loop for TDD cycles:
"Do 5 red-green-refactor cycles"

Each iteration:
- Write failing test (red)
- Make it pass (green)
- Refactor (refactor)
- Evaluate and continue
```


## Best Practices

### 1. Always Define Max Iterations

**Good:**
```
Loop max 5 times trying to fix the issue
```

**Dangerous:**
```
Keep trying until it works
(What if it never works? Infinite loop!)
```

### 2. Measurable Success Criteria

**Good:**
```
Success: All 15 tests pass AND code coverage > 80%
```

**Poor:**
```
Success: Code looks better
(Too subjective)
```

### 3. Make Progress Visible

```
**Progress Tracking:**

Iteration 1: 5/15 tests passing
Iteration 2: 10/15 tests passing
Iteration 3: 13/15 tests passing
Iteration 4: 15/15 tests passing ✓
```

### 4. Early Exit on Success

Don't continue looping if goal is achieved:

```
**Iteration 2/5:** All tests pass!

Stopping early - goal achieved.
No need to continue to iteration 3.
```

### 5. Detect Stalls

```
Iteration 4: 10/15 tests passing
Iteration 5: 10/15 tests passing
Iteration 6: 10/15 tests passing

⚠️ No progress in 3 iterations - stopping to reassess approach
```


## Red Flags - Don't Do This

| Action | Why It's Dangerous |
|--------|-------------------|
| No max iterations | Could loop forever |
| Vague success criteria | Don't know when to stop |
| No progress tracking | Can't tell if making progress |
| Ignoring stalls | Waste time on ineffective approach |
| Same action each loop | If not working, need different approach |


## Strategy Rotation

If the strategy-rotation hook fires, immediately change approach. Do not retry the same approach. Explain what you'll do differently before the next attempt. The hook fires after consecutive failures of the same tool — this is a strong signal that the current approach is fundamentally wrong, not just slightly off.


## Self-Regulation (MANDATORY)

Every iterative loop MUST track a **Self-Regulation Score** and sliding-window state by sourcing `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/scripts/lib/loop-regulation.sh"` (`octo_loop_reg_init`, `octo_loop_reg_record`, `octo_loop_reg_evaluate`, plus the stateless preview helper `octo_loop_reg_score`). This prevents runaway loops where the agent keeps "fixing" things without real progress.

### Sliding-Window Stuck Detection

Maintain a sliding window of the **last 10 iterations** (configurable via `WINDOW_SIZE` in `~/.claude-octopus/loop-config.conf`). After each iteration, record modified files, error signature, and metric value with `octo_loop_reg_record` to check for (only when the latest iteration participates):

- **Single-state repetition:** Latest normalized state fingerprint occurring 2+ times consecutively or 3+ times in the window → **STUCK**
- **Multi-step cycle detection:** Oscillation cycles such as `A→B→A→B` (period-2) or `A→B→C→A→B→C` (period-3) at the tail of the window → **CYCLE DETECTED**

**2-strike decision engine (`octo_loop_reg_evaluate` — authoritative):**
- Whenever sliding-window pattern detection OR cumulative WTF score > 20% (`WTF_THRESHOLD=20`) triggers, `octo_loop_reg_evaluate` is authoritative for threshold decisions:
- **On first detection (Strike 1 -> `diagnostic_retry`):** Announce the detected pattern and WTF score breakdown. Attempt ONE diagnostic retry with an explicit change of strategy/re-diagnosis. If the next iteration evaluates cleanly (`decision=continue`), strikes reset to `0`.
- **On second detection (Strike 2 -> `halt`):** **HALT immediately** with a structured diagnostic report (iteration, hard cap, strikes, score breakdown, detected pattern, recent window summary) and ask the user whether to switch approaches or stop. Re-evaluating without a new record is idempotent and returns the cached decision without incrementing strikes.

### WTF-Likelihood Score

Always compute the cumulative WTF score via `octo_loop_reg_record` + `octo_loop_reg_evaluate` using defaults or overrides from `~/.claude-octopus/loop-config.conf` (copied from `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/config/loop-config.conf.example"`). Note that `octo_loop_reg_score` is only a stateless single-step preview helper (it converts a single file count to at most one wide-fix penalty); always use `octo_loop_reg_record` + `octo_loop_reg_evaluate` for cumulative wide-fix and history scoring. Per-iteration cumulative penalties (`reverts`, `unrelated_files`, `wide_fixes` derived from `files_csv`, and `fix_count`) accumulate across iterations in the state file independently of the sliding window, whereas the `all_low_sev` flag is non-cumulative and applies only to the latest recorded entry:

| Event | Config Key | Default Impact |
|-------|------------|----------------|
| Revert (git revert, undo, roll back) | `WEIGHT_REVERT` | **+15%** |
| Touching files unrelated to the stated goal | `WEIGHT_UNRELATED_FILE` | **+20%** |
| Fix touching >3 files (`WIDE_FIX_FILE_THRESHOLD=3`) | `WEIGHT_WIDE_FIX` | **+5%** |
| After fix 15 (`FIX_CAP_THRESHOLD=15`) | `WEIGHT_OVER_FIX_CAP` | **+1% per additional fix** |
| All remaining issues are Low severity | `WEIGHT_ALL_LOW_SEVERITY` | **+10%** |

**If cumulative WTF score exceeds 20% (`WTF_THRESHOLD=20`):** `octo_loop_reg_evaluate` applies the 2-strike decision engine (**Strike 1 -> `diagnostic_retry`** to change strategy/re-diagnose; **Strike 2 -> `halt`** with score breakdown, work completed, and next-step options). Only the cumulative penalties (`reverts`, `unrelated_files`, `wide_fixes`, `fix_count`) stay permanently elevated in the state file (so once those cumulative penalties alone exceed `20%`, Strike 2 will halt on the next iteration unless weights or state are reset). By contrast, `all_low_sev` applies only to the latest recorded entry: for example, 1 revert (`15%`) + `all_low_sev=1` (`+10%`) = `25%` (**Strike 1**), followed by a clean entry with `all_low_sev=0` drops the score back to `15%`, returns `continue`, and resets strikes to `0`.

**Hard cap (`HARD_CAP=50`):** Independent ceiling of 50 iterations (configurable downward below 50 via `HARD_CAP` in `loop-config.conf`; values above 50 clamp to 50), capped against the larger of `record_count` and caller-passed `iteration`, and always enforced immediately (`reason=hard_cap`) regardless of strikes, score, or progress.

### Configurable Weights

`"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/scripts/lib/loop-regulation.sh"` safely parses numeric `key=value` pairs (bounded `<= 10000`, with `HARD_CAP` clamped to `<= 50`) from `~/.claude-octopus/loop-config.conf` (never sourcing or executing the file) and falls back to defaults if the file does not exist. Copy `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/config/loop-config.conf.example"` to customize:

```conf
WINDOW_SIZE=10
HARD_CAP=50
WTF_THRESHOLD=20
WEIGHT_REVERT=15
WEIGHT_UNRELATED_FILE=20
WEIGHT_WIDE_FIX=5
WIDE_FIX_FILE_THRESHOLD=3
WEIGHT_OVER_FIX_CAP=1
FIX_CAP_THRESHOLD=15
WEIGHT_ALL_LOW_SEVERITY=10
```

### How to Track

After each iteration, record per-iteration cumulative deltas (`reverts`, `unrelated_files`, `fix_count`, plus wide-fix detection from `files_csv` — all accumulated in the state file) and the latest-entry `all_low_sev` flag (non-cumulative; evaluated on the most recent entry only) with `octo_loop_reg_record` and evaluate with `octo_loop_reg_evaluate` (pass `--json` for machine-readable output). Report both the iteration count AND the visible self-regulation score and reasoning in each iteration summary:

```
Iteration 5/20 | Self-regulation: 15% (reverts:+15) | decision=continue
```

### Interaction with Strategy Rotation

The strategy-rotation hook and self-regulation are complementary:
- Strategy rotation fires on consecutive **tool** failures (same tool, same error)
- Self-regulation fires on **outcome** patterns (cycles, reverts, scope creep)
- Both can fire independently. If both fire, **HALT** — the loop is definitely stuck.


## Safety Mechanisms

For metric runs, Metric Verification Mode replaces the general iteration limits
and 30-minute continue prompt below. Its stop budgets cannot be extended by a
checkpoint. Self-regulation revert counters do not apply because metric runs
forbid reverts in the original workspace.

### 1. Iteration Limit

```python
MAX_ITERATIONS = user_specified or 10  # Always have a limit
HARD_CAP = 50  # Absolute maximum regardless of user setting
```

### 2. Self-Regulation Score

```
Track cumulative WTF score across iterations via octo_loop_reg_evaluate (authoritative).
When pattern detection or cumulative WTF > 20% triggers:
  Strike 1 -> diagnostic_retry (re-diagnose and change strategy)
  Strike 2 -> halt and ask user (only cumulative penalties stay permanently elevated; latest-entry all_low_sev=0 can drop score back <= 20% and reset strikes)
Independent HARD_CAP = 50 (may be lowered in config; values > 50 clamp to 50) always halts immediately.
```

### 3. Sliding-Window Detection

```
Track last 10 iterations via octo_loop_reg_record + octo_loop_reg_evaluate.
Strike 1 (pattern or WTF > 20%) -> diagnostic_retry (clean recovery resets strikes).
Strike 2 -> halt and ask user.
```

### 4. Progress Detection

```
If last 3 iterations show same result:
  → Stop and ask user
```

### 5. Time Limit (for long operations)

```
If total time > 30 minutes:
  → Checkpoint progress
  → Ask user if should continue
```

### 6. User Checkpoints

```
Every N iterations:
  → Show progress
  → Ask if should continue or adjust approach
```


## Quick Reference

| Pattern | Max Iterations | Success Criteria | Early Exit |
|---------|---------------|------------------|------------|
| Test until pass | 5-10 | All tests pass | Yes |
| Performance optimization | 10-20 | Metric < target | Yes |
| Retry with backoff | 3-5 | Operation succeeds | Yes |
| Incremental refinement | 3-7 | Quality threshold met | Maybe |
| Comprehensive audit | 3-5 | All areas covered | No |


## Metric Verification Mode

When the user supplies `Metric: <command>`, use mechanical measurement in a
bounded candidate-copy experiment. Without a metric, use the normal loop above.

### Scope and budgets

Freeze the metric, direction, guard, and authorized editable paths before the
baseline. The guard is optional. Without a guard, accept only a measured
improvement and report that no guard ran; do not claim safety validation.
Defaults are five iterations, 30 elapsed minutes, and 14 additional
model calls. `Iterations: N` accepts integers 1 through 20. `Minutes: N` and
`Calls: N` accept positive integers. Explicit choices replace those defaults;
invalid options stop before edits or calls. Stop at the first exhausted budget
or after two rounds without measured improvement. Metric and guard subprocesses
must have deadlines no longer than the remaining elapsed budget. If the host
cannot enforce a subprocess deadline, report the missing capability and stop.
Charge retries, research, and model-assisted edits to the call budget before
dispatch. Never reset elapsed time or consumed calls on resume.

| Parameter | Meaning |
|-----------|---------|
| `Metric: <command>` | Must print one finite number |
| `Direction: higher` or `Direction: lower` | Select the improving direction |
| `Guard: <command>` | Optional. When supplied, must exit zero to accept a candidate |
| `Iterations: N`, `Minutes: N`, `Calls: N` | Override the finite defaults above |

### Preserve the user's workspace

Inspect repository status, including the staged index, dirty tracked files, and
untracked files. Snapshot the exact authorized input bytes and their hashes.
Create a unique private run directory outside the working repository, with
separate original, best, and candidate copies. Never operate on unrelated paths.
If the metric needs the whole repository, create a disposable isolated copy
containing the required authorized baseline, including relevant existing edits.
Do not silently substitute HEAD for a dirty baseline. If the host cannot create
that faithful isolated baseline without exposing unrelated data, stop and name
the limitation. Reject symlinks that would let experiments modify original files.

Do not stage, commit, stash, reset, clean, or revert the user's repository as
part of an experiment. In particular, never use blanket staging. Git history is
not the experiment store. Preserve the original index exactly.

### Execute and record

1. In the isolated baseline, run the metric and any supplied guard with deadlines.
   A baseline failure must be reported; it is not evidence that a later change is safe.
2. Record baseline hashes, metric, guard evidence, start time, budget limits,
   and consumed calls in the run's append-only `iterations.jsonl`.
3. Before each iteration, check remaining time, iterations, and calls. Copy the
   best candidate into a new candidate directory and make one scoped change.
4. Run the same metric and any supplied guard. Keep only a measured improvement
   whose guard passes when supplied. Without a guard, report that no guard ran
   and do not claim safety validation. On equal results, keep the simpler
   candidate only with evidence of reduced complexity. Failed, unverified, or worse candidates are rejected.
5. Reject by discarding only the owned candidate directory; never undo changes
   in the original workspace. Preserve logs for rejected and failed attempts.
6. Stop on budget exhaustion, two stalled rounds, cancellation, or missing
   evidence. Report the best measured result without claiming the target passed
   when required validation is missing.

Before publishing the best candidate, re-read every destination and verify it
still matches the snapshot taken at the start. Also verify the repository HEAD
and index have not changed. On a concurrent edit or index change, stop and
preserve the candidate for review. Publish only the exact authorized files,
then rerun the required checks against delivered bytes. Do not create a commit
unless the user separately requested one.

Example ledger record, with paths and hashes referring only to this run:

```json
{"iteration":1,"timestamp":"2026-11-07T12:00:00Z","metric":72.5,"best":72.5,"status":"kept","description":"One measured change","artifact_sha256":"<candidate hash>","elapsed_seconds":45,"calls_used":1}
```

Use `kept`, `rejected`, or `error` for attempted rounds. Preserve rejected
candidate evidence and failed guard outputs without changing the original.

### Resume and reporting

Resume only from the explicitly selected run directory, never from a shared
per-day log. Verify its artifact hashes, frozen metric and guard, limits,
elapsed start time, consumed calls, best candidate, and publication state.
A changed contract requires a new baseline within the remaining budget.
If elapsed budget expired while interrupted, report that stop without dispatch.
Report baseline and each attempted round, actual checks, accepted/rejected
changes, consumption, delivered hashes, and the stop reason. Unknown monetary
cost stays unknown. These are host-managed steps, not an executable supervisor.

## The Bottom Line

```
Iterative loop → Clear goal + Max iterations + Progress tracking + Exit strategy
Otherwise → Infinite loops + Wasted effort + Unclear when done
```

**Define the goal. Set the limit. Track progress. Know when to stop.**
