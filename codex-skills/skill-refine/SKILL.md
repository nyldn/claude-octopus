---
name: skill-refine
description: "Score and improve an artifact with a frozen rubric, independent models, implemented edits, and bounded rescoring"
metadata:
  short-description: "Score and improve an artifact with a frozen rubric, independent models, implemented..."
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-refine` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Rubric-guided refinement

Execute the workflow below when invoked through `$skill-refine` or
`/octo:ladder`. This is a host-managed workflow using real provider calls.
Never role-play other models or invent their scores. The score validator checks
structure and arithmetic; it does not verify the truth of a model's judgments.

Set `OCTO_SKILL_FILE` to the absolute path of this loaded `SKILL.md` supplied by
the host. Resolve its installation before reading resources or running commands.
This works without a stable plugin link or trusted startup hooks. If the host
supplies no skill path, use its explicit plugin root; stop if neither resolves.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-}}}"
if [[ -n "${OCTO_SKILL_FILE:-}" ]]; then
  [[ "$OCTO_SKILL_FILE" == /* && -f "$OCTO_SKILL_FILE" ]] || exit 1
  OCTO_ROOT="$(cd "$(dirname "$OCTO_SKILL_FILE")" && pwd -P)"
  while [[ "$OCTO_ROOT" != / && ! -f "$OCTO_ROOT/.claude-plugin/plugin.json" && ! -f "$OCTO_ROOT/.codex-plugin/plugin.json" ]]; do
    OCTO_ROOT="$(dirname "$OCTO_ROOT")"
  done
fi
[[ -n "$OCTO_ROOT" && -d "$OCTO_ROOT" ]] || {
  printf '%s\n' 'Cannot resolve this installed Octopus skill' >&2
  exit 1
}
for component in scripts/refinement-judge.sh scripts/refinement-pair.py \
  scripts/refinement-score.py scripts/refinement-run.py \
  scripts/helpers/preflight.sh scripts/helpers/refinement-input-boundary.py \
  scripts/helpers/refinement-codex-policy.py codex-skills/skill-refine/SKILL.md; do
  [[ -f "$OCTO_ROOT/$component" ]] || {
    printf 'Missing installed Octopus component: %s\n' "$component" >&2
    exit 1
  }
done
```
Keep this absolute root in the workflow context and include its assignment in
each new shell invocation. Shell variables may not persist between tool calls.
If the judge adapter or score validator is missing at this root, stop and name
the missing component rather than running a command with an empty root.

## 1. Establish scope and budget

Read the supplied artifact and relevant project instructions. Accept text,
files, plans, code, images, or other artifacts the host can actually inspect.
For binary, visual, or remote artifacts, obtain a faithful readable or rendered
snapshot with the appropriate host tools. If you cannot inspect it, stop and
name the missing capability. Do not score an unseen attachment or a URL title.

Before any external provider call, including model-assisted research, inspect
every field selected for the outgoing request for credentials and private tokens.
This includes the candidate, supporting evidence, user-supplied rubric, purpose,
constraints, and guard evidence. Before each judge dispatch, inspect the complete
frozen blind prompt, and repeat the inspection for any new content. Do not
open unrelated credential files, enumerate their keys, or scan the whole project
as part of this check. If a selected input contains a secret, stop before
research or judging and name the affected input without quoting its values.
Do not silently redact inputs or change the frozen candidate to continue.

Judges receive only the complete frozen request in a fresh private directory.
The mandatory adapter confines file reads to that directory, disables ambient
integrations and automatic context, and rejects unsupported clients before
calling a provider. A different working directory alone is not isolation.
Never bypass this adapter or replace its enforcement with prompt instructions.
Host inspection is not an automatic secret scanner. External research must use
an equally constrained adapter; otherwise stop and name that capability gap.

Record the audience, intended outcome, constraints, editable paths, and what
must be preserved. A request to improve a plan authorizes editing the plan,
not executing the project described by it. A scoring or review-only request
produces assessments and proposed revisions without changing the original.
Otherwise invocation authorizes scoped improvements to the supplied artifact.
Ask only for missing information that prevents a useful, bounded run.

Validate all options before work. Defaults are target 95/100, max eight
improvement rounds, max 60 elapsed minutes, max 30 external model calls, and
max three stalled rounds. `--max-rounds` accepts integers 1 through 50;
`--max-stalls` accepts integers 0 through 20 (`0` disables stall-halting until
time, call, round, or target limits); minutes and calls must be positive
integers; target must be finite and between 0 and 100. Preserve explicit budgets.
Retries, research, scoring, and model-assisted edits all consume the call budget.
Baseline is round zero. Check remaining time and calls before every dispatch,
and reserve two scoring calls before starting an improvement. Bound each call
by the remaining elapsed budget. Never reset counters on resume or duplicate a
run directory to evade a limit. When the user explicitly authorizes more time,
calls, rounds, or stall allowance, extend the existing run with
`scripts/refinement-run.py extend` instead of starting a duplicate run. Stop
when the configured stall limit or another budget is reached.

Create a unique run directory in the user's project under
`.claude-octopus/refine/<run-id>/`, never in the installed plugin. Check the
project's ignore rules before writing sensitive content there. If it is not
ignored, use a private directory outside the repository and report its path.
Keep the original, best candidate, rubric, model responses, score reports, and
an append-only `iterations.jsonl` owned by `scripts/refinement-run.py`. Never
append hand-written iteration decisions. Record hashes, actual model IDs and effort,
calls, elapsed time, available usage/cost data, changes, and reasons for keeping
or rejecting candidates. Unknown monetary cost stays unknown.

Snapshot the exact initial content and existing dirty edits. Work on a candidate
copy. Publish only an accepted candidate into the authorized paths after checking
that the original has not changed since it was read. Preserve concurrent edits
and stop on a conflict. Never use `git reset --hard`, `git clean`, blanket
checkout, `git add -A`, or automatic commits to manage these experiments.

## Phase loading and fixed judging contract

Use the host's native shell, file inspection, and task tools. On Codex, load
`codex-skills/blocks/codex-host-adapter.md` from the resolved plugin root. Do not assume
that a host exposes a provider or subagent until its tools confirm availability.

Before each phase, read its entire resource from the resolved installed plugin
root, using the exact phase paths listed below. These paths work
for both Claude and Codex installations. Stop if a resource is missing. Load only
the next phase, and reload its resource after compaction before resuming it:

1. Scope, secret inspection, candidate preservation, and budgets are above.
2. Load `codex-skills/skill-refine/references/phase-2.md` to select and freeze the rubric.
3. Load `codex-skills/skill-refine/references/phase-3.md` before independent scoring.
4. Load `codex-skills/skill-refine/references/phase-4.md` before edits and rescoring.
5. Load `codex-skills/skill-refine/references/phase-5.md` before delivery and trajectory.

Before external research or judging, inspect every field in the outgoing request
for secrets as required above, including the rubric and guard evidence. Run declared guards before model review.
Choose exactly Claude and Codex with `bash "$OCTO_ROOT/scripts/helpers/preflight.sh" --providers claude,codex --json`,
without changing the council roster. Preserve fixed explicit models and efforts,
record requested and resolved identities, and stop on a required provider failure.
A readiness receipt is selection evidence only. Fresh dispatch auth, quota, and
policy checks remain mandatory, including when credentials change after selection.

Both independent read-only judges must receive the same frozen candidate, blind
rubric, and guard evidence. Hide target, prior scores, author and other judges.
Initialize the managed run through `refinement-run.py` as described in phase 2.
Its `begin`, `prepare`, `record`, and `extend` commands enforce round admission,
guard failures, acceptance, configurable stall limits, and monotonic extensions.
A stopped run cannot be reinitialized or moved to another directory to reset its
limits; use `extend` on the same run directory only with explicit user approval
for soft-limit stops or additional budget (never after `target reached` or a
provider failure). Keep legacy runs read-only
until their evidence has been reconciled; never invent controller state for them.
Always use `refinement-pair.py` through its mandatory single-judge adapter.
Reserve both calls before launch and count failures, cancellation, research,
retries, and resume against the same total budget and absolute deadline. Never
redispatch a reserved pair ID. Raw stdout and one successful seat cannot pass.
For a material rubric correction, follow phase 2's explicit version transition
and rescore the original before the best candidate within the remaining budget.

Bind assessment identities to actual dispatch metadata, exactly one canonical
`claude` and one `codex`, plus rubric and candidate hashes. Run
`scripts/refinement-score.py` on both valid assessments. Distinguish
intermediate acceptance from final target attainment: an intermediate round is
accepted when all guards pass, no already-passing criterion drops below its
minimum, no judge's blocker count increases (count-based per provider), and
either the exact conservative score improves or an equal exact score reduces
total blockers, reduces criterion failures, or achieves strict target
eligibility. Final target
success (`target_met: true`) remains strictly gated on `score >= target`, zero
criterion failures, zero blockers, passing guards, and total-score disagreement
within `max_disagreement` (optional in `rubric.json`, default 10 points). Verify
findings before edits. Never average away failure or weaken the rubric.
Stop on the configured stall limit or any budget, evidence, cancellation, or
provider blocker. Resume only with matching ledger, original, candidate, current
rubric version, fixed panel, models and efforts; never reset counters. Label
target success only when the validator reports `target_met: true` for the
delivered bytes. Preserve concurrent edits and existing approval boundaries
through delivery.
