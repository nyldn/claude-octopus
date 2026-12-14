---
name: skill-refine
description: "Score and improve an artifact with a frozen rubric, independent models, implemented edits, and bounded rescoring"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-refine`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Rubric-guided refinement

Execute the workflow below when invoked through `skill-refine` or
`/octo:ladder`. This is a host-managed workflow using real provider calls.
Never role-play other models or invent their scores. The score validator checks
structure and arithmetic; it does not verify the truth of a model's judgments.

Set `OCTO_SKILL_FILE` to the absolute path of this loaded `SKILL.md` supplied by
the host. Resolve its installation before reading resources or running commands.
This works without a stable plugin link or trusted startup hooks. If the host
supplies no skill path, use its explicit plugin root; stop if neither resolves.

```bash
_octo_refine_canon() {
  local d="${1:-}"
  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)
}
_octo_refine_manifest_ok() {
  local m="$1/.claude-plugin/plugin.json"
  [[ -f "$m" && -r "$m" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -se 'length == 1 and (.[0] | type == "object" and .name == "octo")' "$m" >/dev/null 2>&1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)' "$m" >/dev/null 2>&1
  else
    return 1
  fi
}
_octo_refine_root_ok() {
  local d="${1:-}" c
  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \
     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" && \
     -f "$d/scripts/helpers/codex-run.sh" && -x "$d/scripts/helpers/codex-run.sh" && \
     -f "$d/scripts/refinement-judge.sh" && -x "$d/scripts/refinement-judge.sh" ]] || return 1
  _octo_refine_manifest_ok "$d" || return 1
  for c in scripts/state-manager.sh scripts/refinement-pair.py scripts/refinement-score.py scripts/refinement-run.py \
    scripts/helpers/preflight.sh scripts/helpers/ollama-pull-guard.lib.sh scripts/helpers/refinement-admission.sh \
    scripts/helpers/refinement-input-boundary.py scripts/helpers/refinement-codex-policy.py \
    scripts/lib/json-contract.sh scripts/lib/dispatch.sh \
    scripts/lib/preflight.sh scripts/lib/provider-policy.sh \
    scripts/lib/provider-registry.sh scripts/lib/atlascloud.sh \
    scripts/lib/cheaperinference.sh scripts/lib/uberllm.sh \
    scripts/lib/api-route.sh scripts/lib/litellm.sh \
    scripts/lib/claude-native.sh scripts/lib/models.sh \
    scripts/lib/provider-versions.sh scripts/lib/command-argv.sh \
    scripts/lib/bounded-probe.sh scripts/lib/host-runtime.sh \
    scripts/metrics-tracker.sh scripts/provider-router.sh \
    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \
    scripts/lib/state-root.sh scripts/lib/lifecycle.sh scripts/lib/providers.sh \
    scripts/lib/install-root.sh scripts/lib/plugin-root.sh scripts/lib/hook-activation.sh \
    scripts/lib/workflows.sh scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \
    scripts/lib/agent-spec.sh scripts/lib/cost.sh scripts/lib/heartbeat.sh \
    scripts/lib/keenable.sh scripts/lib/kimi-model-name.sh scripts/lib/pid-ledger.sh \
    scripts/lib/provider-allowlist.sh scripts/lib/provider-failure.sh scripts/lib/result-file.sh \
    scripts/lib/run-contract.sh scripts/lib/secure.sh scripts/lib/usage-help.sh \
    scripts/lib/utils.sh scripts/lib/feature-scheduler.sh scripts/lib/feature-tasks.sh \
    docs/REFINEMENT.md config/refinement-rubrics.md portable-skills/skill-refine/SKILL.md \
    portable-skills/skill-refine/references/phase-2.md \
    portable-skills/skill-refine/references/phase-3.md \
    portable-skills/skill-refine/references/phase-4.md \
    portable-skills/skill-refine/references/phase-5.md; do
    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1
  done
}
OCTO_ROOT_PICK=""
for cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break; fi
done
if [[ -z "$OCTO_ROOT_PICK" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if cand="$(_octo_refine_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$cand" != / ]] && ! { [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_refine_root_ok "$cand"; }; do cand="$(dirname -- "$cand")"; done
    if [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_refine_root_ok "$cand"; then OCTO_ROOT_PICK="$cand"; fi
  fi
fi
cand="${CODEX_PLUGIN_ROOT:-}"
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && command -v octopus >/dev/null 2>&1; then
  if cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; fi
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_refine_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_refine_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/refinement-judge.sh}"
      if _abs="$(_octo_refine_canon "$_d")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/refinement-judge.sh" -type f 2>/dev/null || true)
  done
fi
OCTO_ROOT="$OCTO_ROOT_PICK"
[[ -n "$OCTO_ROOT" && -d "$OCTO_ROOT" ]] || {
  printf '%s\n' 'Cannot resolve this installed Octopus skill' >&2
  exit 1
}
for component in scripts/refinement-judge.sh scripts/refinement-pair.py \
  scripts/refinement-score.py scripts/refinement-run.py \
  scripts/helpers/preflight.sh scripts/helpers/refinement-input-boundary.py \
  scripts/helpers/refinement-codex-policy.py portable-skills/skill-refine/SKILL.md; do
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

Validate all options before work. Defaults are target 95/100, max five
improvement rounds, max 30 elapsed minutes, and max 14 external model calls.
`--max-rounds` accepts integers 1 through 10; minutes and calls must be positive
integers; target must be finite and between 0 and 100. Preserve explicit budgets.
Retries, research, scoring, and model-assisted edits all consume the call budget.
Baseline is round zero. Check remaining time and calls before every dispatch,
and reserve two scoring calls before starting an improvement. Bound each call
by the remaining elapsed budget. Never reset counters on resume or restart a
run to evade a limit. Stop after two rounds without verified improvement.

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
`../blocks/portable-host-adapter.md` (relative to this skill directory). Do not assume
that a host exposes a provider or subagent until its tools confirm availability.

Before each phase, read its entire resource from the resolved installed plugin
root, using the exact phase paths listed below. These paths work
for both Claude and Codex installations. Stop if a resource is missing. Load only
the next phase, and reload its resource after compaction before resuming it:

1. Scope, secret inspection, candidate preservation, and budgets are above.
2. Load `portable-skills/skill-refine/references/phase-2.md` to select and freeze the rubric.
3. Load `portable-skills/skill-refine/references/phase-3.md` before independent scoring.
4. Load `portable-skills/skill-refine/references/phase-4.md` before edits and rescoring.
5. Load `portable-skills/skill-refine/references/phase-5.md` before delivery and trajectory.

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
Its `begin`, `prepare`, and `record` commands enforce round admission, guard
failures, acceptance and two-round stalls. A stopped run cannot be reinitialized
or moved to another directory to reset its limits. Keep legacy runs read-only
until their evidence has been reconciled; never invent controller state for them.
Always use `refinement-pair.py` through its mandatory single-judge adapter.
Reserve both calls before launch and count failures, cancellation, research,
retries, and resume against the same total budget and absolute deadline. Never
redispatch a reserved pair ID. Raw stdout and one successful seat cannot pass.
For a material rubric correction, follow phase 2's explicit version transition
and rescore the original before the best candidate within the remaining budget.

Bind assessment identities to actual dispatch metadata, exactly one canonical
`claude` and one `codex`, plus rubric and candidate hashes. Run
`scripts/refinement-score.py` on both valid assessments. Its conservative lower
score, criterion minima, no blockers, passing guards and disagreement limit of
10 points control acceptance. Verify findings before edits. Never average away
failure or weaken the rubric. Accept only verified improvement with no regression.
Stop after two stalled rounds or any budget, evidence, cancellation or provider
blocker. Resume only with matching ledger, original, candidate, current rubric version, fixed
panel, models and efforts; never reset counters. Label target success only when
the validator reports `target_met: true` for the delivered bytes. Preserve
concurrent edits and existing approval boundaries through delivery.
