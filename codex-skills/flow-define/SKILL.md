---
name: flow-define
description: "Multi-AI requirements scoping using available external providers (Double Diamond Define phase). Priority triggers: octo define, octo scope, co-define, co-scope. DO NOT use for implementation, research, review/validation, or built-in commands."
metadata:
  short-description: "Turn research findings into agreed requirements"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$flow-define` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


{{PREAMBLE}}

Load `codex-skills/blocks/engineering-method-selection.md` from the installed plugin
and apply only the methods relevant to this task. Preserve this entry point's
execution contract and output format. Read referenced skills as instructions;
do not invoke the current command recursively or add provider calls from a seat.

## Shared definitions

Load the project's existing glossary and decisions when they apply. If none
exists, use `codex-skills/blocks/domain-modeling.md` and add a short definitions section
to the current design artifact. Do not create a parallel context or memory file.
Keep installation, authentication, entitlement, readiness, billing, quota, seat,
contribution, and vote distinct.

## Pre-Definition: State Check

Before starting definition:
1. Read `.octo/STATE.md` to verify Discover phase complete
2. Update STATE.md:
   - current_phase: 2
   - phase_position: "Definition"
   - status: "in_progress"

```bash
# Verify Discover phase is complete
if [[ -f ".octo/STATE.md" ]]; then
  discover_status=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/octo-state.sh" get_phase_status 1)
  if [[ "$discover_status" != "complete" ]]; then
    echo "⚠️ Warning: Discover phase not marked complete. Consider running discovery first."
  fi
fi

# Update state for Definition phase
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/octo-state.sh" update_state \
  --phase 2 \
  --position "Definition" \
  --status "in_progress"
```


## Execution Contract

This skill uses **ENFORCED execution mode**. You MUST follow this exact sequence.

### STEP 1: Display Visual Indicators

**MANDATORY: You MUST use the native shell command tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**

```bash
# Runs under bash even when the host shell is zsh.
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
provider_check_output=$(bash "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/check-providers.sh")
provider_status_lines=$(printf '%s\n' "$provider_check_output" | awk '
  /^PROVIDER_CHECK_START$/ { capture=1; next }
  /^PROVIDER_CHECK_END$/ { capture=0 }
  capture && /^[a-z0-9-]+:(available|missing|degraded)$/ { print }
')

if [[ -z "$provider_status_lines" ]]; then
  echo "Provider availability check returned no usable status lines."
  exit 1
fi

# Exclude providers intentionally disabled by environment, session, or global
# allowlist policy; show every allowed provider, including missing/degraded.
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/provider-allowlist.sh"
provider_availability=""
available_provider_count=0
while IFS=: read -r provider status; do
  octo_provider_allowed "$provider" || continue
  case "$status" in
    available)
      provider_availability="${provider_availability}🟢 ${provider}: Available ✓"$'\n'
      available_provider_count=$((available_provider_count + 1))
      ;;
    degraded)
      provider_availability="${provider_availability}🟠 ${provider}: Degraded ⚠"$'\n'
      ;;
    missing)
      provider_availability="${provider_availability}🔴 ${provider}: Missing/unavailable ✗"$'\n'
      ;;
  esac
done <<< "$provider_status_lines"

if [[ "$available_provider_count" -eq 0 ]]; then
  printf '%s' "$provider_availability"
  echo "No external provider is available. Run /octo:setup and retry."
  exit 1
fi

# Task status for the banner's Tasks line, if the session has one.
task_status=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" get-task-status 2>/dev/null || echo "")
printf 'Provider Availability:\n%s' "$provider_availability"
printf 'Tasks: %s\n' "$task_status"
OCTO_BASH
```

List every provider the check reports, not only Claude. A banner showing one seat when several ran misrepresents what the user is paying for.

If `OCTO_ALLOWED_PROVIDERS` is set, treat it as the source of truth for which providers may participate. Providers filtered out by that allowlist are intentionally reported as unavailable; do not invoke or recommend them in the workflow.


**Display this banner BEFORE orchestrate.sh execution:**

```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider definition mode
🎯 Define Phase: [Brief description of what you're defining/scoping]
📋 Session: ${CLAUDE_SESSION_ID}
📝 Tasks: ${task_status}

Provider Availability:
${provider_availability}

💰 Estimated Cost: 0.01-0.05 USD
⏱️  Estimated Time: 2-5 minutes
```

**DO NOT PROCEED TO STEP 2 until banner displayed.** The banner shows users which providers will run and what costs they'll incur — starting API calls without this visibility violates cost transparency.


### STEP 2: Read Prior State

**Before executing the workflow, read any prior context:**

```bash
define_plugin_root="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
state_manager="$define_plugin_root/scripts/state-manager.sh"
if ! "$state_manager" init_state ||
   ! "$state_manager" set_current_workflow flow-define define ||
   ! prior_decisions=$("$state_manager" get_decisions all) ||
   ! discover_context=$("$state_manager" get_context discover); then
  printf '%s\n' 'Define workflow stopped: could not load prior workflow state or record the Define phase.' >&2
  exit 1
fi

if ! decision_summary=$(jq -ers '
    if length != 1 then error("Expected one saved decision value") else .[0] end
    | if . == null then []
      elif type == "array" then .
      else error("Expected a saved decision array")
      end
    | if any(.[]; type != "object") then error("Expected a saved decision object") else . end
    | map("  - \(.decision) (\(.phase)): \(.rationale)") | join("\n")
  ' <<< "$prior_decisions"); then
  printf '%s\n' 'Define workflow stopped: could not read prior decisions.' >&2
  exit 1
fi

if [[ "$discover_context" != "null" ]]; then
  printf '%s\n' '📋 Building on discovery findings:' "  $discover_context"
fi

if [[ -n "$decision_summary" ]]; then
  printf '%s\n' '📋 Respecting prior decisions:' "$decision_summary"
fi
```

**This provides context from:**
- Discovery phase research (if completed)
- Prior architectural decisions
- User vision captured earlier
- If **claude-mem** is installed, its MCP tools (`search`, `timeline`, `get_observations`) are available — use them to find past decisions on similar topics

**DO NOT PROCEED TO STEP 3 until state read.**


### STEP 3: Phase Discussion — Capture User Vision

**Before executing expensive multi-AI orchestration, capture the user's vision to scope the work effectively.**

**Ask clarifying questions using AskUserQuestion:**
1. **User Flow** (`API-first`, `UI-first`, `Both simultaneously`, `Not applicable`)
2. **Approach** (`Fastest to market`, `Most maintainable`, `Best performance`, or `Multi-LLM debate (Claude + available providers)`)
3. **Out of Scope** (multiSelect: `Testing and QA`, `Performance optimization`, `Edge cases`, `Nothing excluded`)

**If user selected "Multi-LLM debate (Claude + available providers)" for approach:**
Run `$skill-debate --rounds 2 --debate-style collaborative "What is the best technical approach for [feature]? Consider: speed to market, maintainability, performance, and the existing codebase patterns."` before calling `orchestrate.sh` and feed the debate synthesis into context.

**After gathering answers, create context file:**

Export the request and answers before the heredoc as single-quoted shell
literals. Escape every embedded single quote as `'\''`, or generate each complete value with Python's
`shlex.quote`. Keep dollar signs, backticks and newlines literal. Do not put
untrusted values inside double quotes in shell source. Keep user values outside
the fixed heredoc so their lines cannot terminate it.

```bash
# Runs under bash even when the host shell is zsh.
export USER_REQUEST='[Original user feature request]'
export user_flow='[Answer from question 1]'
export approach='[Answer from question 2]'
export out_of_scope='[Answer from question 3]'
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
# Source context manager
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/context-manager.sh"

# Create context file with user vision
create_templated_context \
  "define" \
  "$(echo "$USER_REQUEST" | head -c 50)..." \
  "User wants: $user_flow approach with $approach priority" \
  "$approach" \
  "Implementation of requested feature" \
  "$out_of_scope"

echo "📋 Context captured and saved to .claude-octopus/context/define-context.md"
OCTO_BASH
```

**This context will be used to:**
- Scope the multi-AI research (discover phase)
- Focus the requirements definition (define phase)
- Guide implementation decisions (develop phase)
- Validate against user expectations (deliver phase)

**DO NOT PROCEED TO STEP 4 until context captured.** User vision (UX approach, priorities, out-of-scope items) scopes the multi-AI research — without it, providers research too broadly and the definition misses the user's actual intent.


### STEP 4: Execute orchestrate.sh define

**You MUST execute this command via the native shell command tool:**

Use the installation that loaded this skill for both execution and validation.
If `CLAUDE_PLUGIN_ROOT` is absent, replace the `OCTO_ROOT` fallback below with
the absolute plugin root derived from this loaded skill's path. Do not infer it
from the project directory or an existing stable link. The root helper refreshes
installed copies while preserving another session's working root when called
from an inferred development checkout.

```bash
# Keep execution and report validation in the same shell invocation.
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
DEFINE_PLUGIN_ROOT=$(cd -- "$OCTO_ROOT" && pwd -P) || exit 1
OCTO_ROOT=$DEFINE_PLUGIN_ROOT
bash "$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh" || exit 1
# Keep verified research in a private snapshot through dispatch and cost review.
DEFINE_RUN_DIR=$(mktemp -d) || exit 1
RUN_MARKER=""
trap 'rm -f "$DEFINE_RUN_DIR/research.md" "$RUN_MARKER"; rmdir "$DEFINE_RUN_DIR" 2>/dev/null || true' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
WORKFLOW_STATE_FILE=$("$OCTO_ROOT/scripts/state-manager.sh" handoff_path) || exit 1
DISCOVERY_RESULTS_FILE=$(python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" snapshot "$WORKFLOW_STATE_FILE" "$DEFINE_RUN_DIR") || {
  echo "Define stopped. Restore the saved research, or explicitly discard its binding using the recovery command below before retrying." >&2
  exit 1
}
RUN_MARKER=$(mktemp "$DEFINE_RUN_DIR/invocation.XXXXXX") || exit 1
RUN_STATUS=0
OCTOPUS_WORKFLOW_INVOCATION_ID="${RUN_MARKER##*/}" "$OCTO_ROOT/scripts/orchestrate.sh" define "<user's clarification request>" "$DISCOVERY_RESULTS_FILE" || RUN_STATUS=$?
REPORT_STATUS=0
REPORT_IDENTITY=$("$OCTO_ROOT/scripts/helpers/workflow-result.sh" define "$RUN_MARKER" "$RUN_STATUS" --identity) || REPORT_STATUS=$?
rm -f "$RUN_MARKER"
[[ "$REPORT_STATUS" == 0 ]] || exit "$REPORT_STATUS"
SYNTHESIS_SHA256=${REPORT_IDENTITY%%$'\n'*}
SYNTHESIS_FILE=${REPORT_IDENTITY#*$'\n'}
"$DEFINE_PLUGIN_ROOT/scripts/helpers/workflow-result.sh" --read-verified "$SYNTHESIS_FILE" "$SYNTHESIS_SHA256" || exit 1
printf '\nVALIDATION PASSED: %s\nSYNTHESIS_SHA256=%s\nDEFINE_PLUGIN_ROOT=%s\n' \
  "$SYNTHESIS_FILE" "$SYNTHESIS_SHA256" "$DEFINE_PLUGIN_ROOT"
```

The project-scoped host state identifies the current full research artifact,
including after restart or compaction. Define verifies its run and content hash
and rejects symlinks. An unbound `.octo` summary is never selected. Without a
current binding, the optional research input stays empty.

If the saved artifact is missing or invalid, stop by default. Offer to restore
it or discard its binding. Only after the user explicitly chooses to discard
it, run this command and retry Define, including standalone requests:

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
WORKFLOW_STATE_FILE=$("$OCTO_ROOT/scripts/state-manager.sh" handoff_path) || exit 1
python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" discard "$WORKFLOW_STATE_FILE"
```

Discarding clears only the handoff record. It preserves research files,
project documents, decisions and provider settings.


**CRITICAL: You are PROHIBITED from:**
- ❌ Defining requirements directly without calling orchestrate.sh — single-model analysis misses the technical, business, and external-model perspective split that provider fanout supplies, producing requirements with blind spots
- ❌ Using direct analysis instead of orchestrate.sh
- ❌ Claiming you're "simulating" the workflow
- ❌ Proceeding to Step 5 without running this command

**You MUST use the native shell command tool to invoke orchestrate.sh.**

#### What Users See During Execution (v7.16.0+)

If running in Claude Code v2.1.16+, users will see **real-time progress indicators** in the task spinner:

**Phase 1 - External Provider Execution (Parallel):**
- 🔴 Analyzing technical requirements (Codex)...
- 🟡 Clarifying user needs and context (Antigravity)...

**Phase 2 - Synthesis (Sequential):**
- 🔵 Building consensus on problem definition...

These spinner verb updates happen automatically - orchestrate.sh calls `update_task_progress()` before each agent execution. Users see exactly which provider is working and what it's doing.

**If NOT running in Claude Code v2.1.16+:** Progress indicators are silently skipped, no errors shown.


### STEP 5: Verify Execution

**After orchestrate.sh completes, verify it succeeded:**

Step 4 checks the workflow exit status and validates a fresh
`grasp-consensus-*.md` report in this host's current session results directory.
It rejects missing reports and failed or unknown completion states. The validator
honors `CLAUDE_PLUGIN_DATA` and `CLAUDE_OCTOPUS_WORKSPACE`.

Keep the report path, SHA-256, and installation root printed by Step 4. In a
new shell, restore them as `SYNTHESIS_FILE`, `SYNTHESIS_SHA256`, and
`DEFINE_PLUGIN_ROOT`. If the handoff is missing or the report has changed,
stop and report the failed handoff.

**If validation fails:**
1. Report error to user
2. Show logs from `~/.claude-octopus/logs/`
3. DO NOT proceed with presenting results
4. DO NOT substitute with direct analysis — fallback to single-model analysis defeats the purpose of multi-provider consensus and produces narrower requirements


### STEP 6: Update State

**After synthesis is verified, record findings and decisions in state:**

```bash
# Extract the definition from the verified bytes of this invocation.
report_excerpt=$("${DEFINE_PLUGIN_ROOT:?Restore the installation root printed by Step 4}/scripts/helpers/workflow-result.sh" --read-verified \
  "${SYNTHESIS_FILE:-}" "${SYNTHESIS_SHA256:-}" 50) || exit 1
key_definition=$(printf '%s\n' "$report_excerpt" |
  { grep -E -A 3 '## Problem Definition|## Summary' || [[ $? == 1 ]]; } |
  tail -n 3 | tr '\n' ' ') || exit 1

# Record any architectural decisions made
# (You should identify these from the synthesis - e.g., tech stack, approach, patterns)
decision_pattern='decided to|chose to|selected|using [A-Za-z0-9 ]*'
if [[ "$key_definition" =~ $decision_pattern ]]; then
  "$DEFINE_PLUGIN_ROOT/scripts/state-manager.sh" write_decision \
    "define" \
    "${BASH_REMATCH[0]}" \
    "Consensus from multi-AI definition phase" || exit 1
fi

# Update define phase context
"$DEFINE_PLUGIN_ROOT/scripts/state-manager.sh" update_context \
  "define" \
  "$key_definition" || exit 1

# Update metrics
"$DEFINE_PLUGIN_ROOT/scripts/state-manager.sh" update_metrics "phases_completed" "1" || exit 1
```

**DO NOT PROCEED TO STEP 7 until state updated.**

If a required write fails, report the failure and resume at that operation after
repairing the cause. Do not repeat successful decision or context writes. An
oversized context may need shortening before retrying. Do not increment completion
or present the definition as saved while a required write is still failing.


### STEP 7: Present Problem Definition (Only After Steps 1-6 Complete)

Use the verified synthesis printed by Step 4. To read it again, use the same
`--read-verified` command with the restored report identity. Present:
- Core requirements (must have, should have, nice to have)
- Technical constraints
- User needs
- Edge cases to handle
- Out of scope items
- Perspectives supported by this run’s evidence
- Requirements checklist
- Next steps (usually tangle phase for implementation)

**Include attribution:** Use the `synthesizer:` value in the validated report's
final consensus footer. The provider that wrote the consensus can differ from
the host presenting it. Credit a provider for a perspective only when the run evidence identifies its contribution.

```
*Multi-AI Problem Definition powered by Claude Octopus*
*Consensus source: <provider recorded in the report>*
*Full problem definition: $SYNTHESIS_FILE*
```


### Problem Definition Format

Organize the definition into Core Requirements, Technical Constraints, User Needs, Edge Cases, Out of Scope, and Perspectives. Use subject headings for perspectives without a known provider.
```markdown
### Consensus Synthesis
[Integrated problem definition]
```
Full template in [`references/reference.md`](references/reference.md).

## Example Usage

### Example 1: Define Auth Requirements

Run `orchestrate.sh define` and present the validated consensus:
```markdown
### Consensus Synthesis
[Integrated requirements summary — full worked example in references/reference.md]
```

### Example 2: Clarify Feature Scope

See [`references/reference.md`](references/reference.md) for additional examples, How It Works, Task Management Integration, Error Handling, Quality Checklist, and Cost Awareness.


## Post-Definition: State Update

After definition completes:
1. Restore the report path, SHA-256, and installation root from Step 4 if this is a fresh shell.
2. Populate `.octo/ROADMAP.md` with defined phases and success criteria.
3. Record completion in `.octo/STATE.md` after the roadmap saves.

```bash
(
  : "${DEFINE_PLUGIN_ROOT:?Restore the installation root printed by Step 4}"
  synthesis_dir=$(mktemp -d) || exit 1
  trap 'rm -f -- "$synthesis_dir/synthesis.md"; rmdir -- "$synthesis_dir"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  # Pass the verified bytes to the roadmap writer through a private file.
  "$DEFINE_PLUGIN_ROOT/scripts/helpers/workflow-result.sh" --read-verified \
    "${SYNTHESIS_FILE:-}" "${SYNTHESIS_SHA256:-}" > "$synthesis_dir/synthesis.md" || exit 1

  "$DEFINE_PLUGIN_ROOT/scripts/octo-state.sh" update_roadmap \
    --from-synthesis "$synthesis_dir/synthesis.md" || exit 1

  "$DEFINE_PLUGIN_ROOT/scripts/octo-state.sh" update_state \
    --status "complete" \
    --history "Define phase completed" || exit 1
) || exit 1
```


## Terminal State

The Define phase is complete ONLY when requirements are synthesized and the user has
approved the scope. After approval, invoke `flow-develop` if implementation is requested.
Otherwise, deliver the requirements document and stop. Do NOT begin
implementation from here without an approved scope.

**Ready to define!** This skill is used after explicit invocation when users request requirement clarification or problem definition.
