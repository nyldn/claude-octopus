---
name: flow-develop
description: "Multi-AI implementation using available external providers (Double Diamond Develop phase). DO NOT use for simple code edits, reading/reviewing code, built-in commands, or trivial single-file changes."
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `flow-develop`. Code-fenced Claude command examples are reference text, not literal host shell commands.


{{PREAMBLE}}

Load `../blocks/engineering-method-selection.md` (relative to this skill directory)
and apply only the methods relevant to this task. Preserve this entry point's
execution contract and output format. Read referenced skills as instructions;
do not invoke the current command recursively or add provider calls from a seat.

## Portable feature boundary

Before implementation, select the existing feature and run its boundary adapter:

Use a verified Octopus runtime installation containing `scripts/orchestrate.sh`
and `scripts/helpers/feature-workflow.sh` for both execution and validation.
Select the first validated candidate from the preamble order above
(`OCTOPUS_PLUGIN_ROOT` first, then an already-bound valid `OCTO_ROOT`, and never
a scriptless adapter package root or the project directory).

```bash
_octo_fb_canon() {
  local d="${1:-}"
  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)
}
_octo_fb_manifest_ok() {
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
_octo_fb_root_ok() {
  local d="${1:-}" c
  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \
     -f "$d/scripts/octo-state.sh" && -x "$d/scripts/octo-state.sh" && \
     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" && \
     -f "$d/scripts/helpers/workflow-result.sh" && -x "$d/scripts/helpers/workflow-result.sh" ]] || return 1
  _octo_fb_manifest_ok "$d" || return 1
  for c in scripts/helpers/feature-workflow.sh scripts/helpers/feature-workflow.py \
    scripts/helpers/feature-contract.py scripts/helpers/feature-policy.py \
    scripts/helpers/feature-clarifications.py scripts/helpers/feature-tasks.py \
    scripts/helpers/check-providers.sh scripts/helpers/ensure-plugin-root.sh \
    scripts/helpers/workflow-result.sh \
    scripts/metrics-tracker.sh scripts/provider-router.sh \
    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \
    scripts/lib/state-root.sh scripts/lib/lifecycle.sh scripts/lib/providers.sh \
    scripts/lib/install-root.sh scripts/lib/hook-activation.sh \
    scripts/lib/workflows.sh scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \
    scripts/lib/agent-spec.sh scripts/lib/api-route.sh scripts/lib/atlascloud.sh \
    scripts/lib/cheaperinference.sh scripts/lib/command-argv.sh scripts/lib/cost.sh \
    scripts/lib/heartbeat.sh scripts/lib/json-contract.sh scripts/lib/keenable.sh \
    scripts/lib/kimi-model-name.sh scripts/lib/litellm.sh scripts/lib/models.sh \
    scripts/lib/pid-ledger.sh scripts/lib/provider-allowlist.sh scripts/lib/provider-failure.sh \
    scripts/lib/provider-registry.sh scripts/lib/result-file.sh scripts/lib/run-contract.sh \
    scripts/lib/secure.sh scripts/lib/uberllm.sh scripts/lib/usage-help.sh \
    scripts/lib/utils.sh scripts/lib/feature-scheduler.sh scripts/lib/feature-tasks.sh \
    scripts/lib/feature-workflow.sh scripts/lib/feature-contract.sh \
    scripts/lib/feature-policy.sh scripts/lib/preflight.sh \
    scripts/lib/provider-policy.sh scripts/lib/plugin-root.sh \
    scripts/lib/host-runtime.sh; do
    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1
  done
}
_octo_fb_root=""
_octo_fb_fallback=""
_octo_fb_pick() {
  local _p="${1:-}"
  _octo_fb_root_ok "$_p" || return 1
  if [[ -f "$_p/scripts/lib/loop-regulation.sh" && -r "$_p/scripts/lib/loop-regulation.sh" ]]; then
    _octo_fb_root="$_p"; return 0
  fi
  [[ -z "$_octo_fb_fallback" ]] && _octo_fb_fallback="$_p"
  return 1
}
for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _octo_abs="$(_octo_fb_canon "$_octo_cand")" && _octo_fb_pick "$_octo_abs"; then break; fi
done
if [[ -z "$_octo_fb_root" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if _octo_cand="$(_octo_fb_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$_octo_cand" != / ]] && ! { [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_fb_root_ok "$_octo_cand"; }; do _octo_cand="$(dirname -- "$_octo_cand")"; done
    if [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]]; then _octo_fb_pick "$_octo_cand" || true; fi
  fi
fi
if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${CODEX_PLUGIN_ROOT:-}")"; then
  _octo_fb_pick "$_octo_abs" || true
fi
if [[ -z "$_octo_fb_root" ]] && command -v octopus >/dev/null 2>&1; then
  if _octo_cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _octo_abs="$(_octo_fb_canon "$_octo_cand")"; then _octo_fb_pick "$_octo_abs" || true; fi
fi
if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${HOME:-/dev/null}/.claude-octopus/plugin")"; then
  _octo_fb_pick "$_octo_abs" || true
fi
if [[ -z "$_octo_fb_root" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/orchestrate.sh}"
      if _octo_abs="$(_octo_fb_canon "$_d")" && _octo_fb_pick "$_octo_abs"; then break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path '*/nyldn-plugins/octo/*/scripts/orchestrate.sh' -type f 2>/dev/null || true)
  done
fi
OCTO_ROOT="${_octo_fb_root:-$_octo_fb_fallback}"
[[ -n "$OCTO_ROOT" && -f "$OCTO_ROOT/scripts/helpers/feature-workflow.sh" ]] || { echo "Octopus runtime with feature-workflow.sh not found." >&2; exit 1; }
export OCTO_ROOT
bash "$OCTO_ROOT/scripts/helpers/feature-workflow.sh" boundary develop "${OCTOPUS_FEATURE:-}" || exit 1
```

Read the bound project policy, relative source and digest. Ask the returned marker batch once through the available native host question tool. Keep skipped or noninteractive decisions open. Report the open count and defer only tasks whose current contract depends on a named unanswered decision. The runtime repeats these checks before actual task dispatch.

Two or more spec/plan/tasks artifacts trigger deterministic analysis automatically. A clean pass uses no extra model seat. Unresolved findings can trigger at most one independent bounded seat, shared across host and runtime for that artifact revision. Unavailable or failed semantic review warns and proceeds. Analysis reports exact source quotations and never rewrites artifacts.

Use stable task IDs and metadata when present. The parent resolves paths, dependencies and current Git state at every wave. A hint cannot grant concurrency or permit overwriting user changes. Legacy inputs retain their existing planner and execution path.

## Pre-Development: State Check

If the project root has Markdown state, check it before starting development:
1. Read `.octo/STATE.md` to verify Define phase complete
2. Mark phase 3 in progress. Stop if the update fails or the state already
   records a later phase.

```bash
project_state_tool="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/octo-state.sh"
project_dir=$("$project_state_tool" project_root) || exit 1
cd -- "$project_dir" || exit 1
# Verify Define phase is complete
if [[ -f ".octo/STATE.md" ]]; then
  define_status=$("$project_state_tool" get_phase_status 2)
  if [[ "$define_status" != "complete" ]]; then
    echo "⚠️ Warning: Define phase not marked complete. Consider running definition first."
  fi

  "$project_state_tool" update_state \
    --phase 3 \
    --max-current-phase 3 \
    --position "Development" \
    --status "in_progress" || exit 1
fi
```


## ⚠️ EXECUTION CONTRACT (MANDATORY - CANNOT SKIP)

This skill uses **ENFORCED execution mode**. You MUST follow this exact sequence.

### STEP 1: Detect Work Context (MANDATORY)

Analyze the user's prompt and project to determine context:

**Knowledge Context Indicators**:
- Deliverable terms: "PRD", "proposal", "presentation", "report", "strategy document", "business case"
- Business terms: "market entry", "competitive analysis", "stakeholder", "executive summary"

**Dev Context Indicators**:
- Technical terms: "API", "endpoint", "function", "module", "service", "component"
- Action terms: "implement", "code", "build", "create", "develop" + technical noun

**Also check**: Does project have `package.json`, `Cargo.toml`, etc.? (suggests Dev Context)

**Capture context_type = "Dev" or "Knowledge"**

#### Step 1b: Detect Dev Subtype (if Dev context)

When context_type is Dev, determine the **subtype** to inject domain-appropriate quality guidance into the prompt sent to providers. Append the matching supplement text after the user's prompt.

| Subtype | Trigger keywords | Quality supplement |
|---------|-----------------|-------------------|
| `frontend-ui` | "page", "widget", "component", "UI", "HTML", "CSS", "form", "dashboard", "layout" | See **frontend-ui enrichment** below. |
| `cli-tool` | "CLI", "command-line", "terminal", "script", "flag", "argument" | Help text via --help flag. Meaningful exit codes (0 success, 1 user error, 2 system error). Stdin/stdout/stderr used correctly. Argument validation with clear error messages. |
| `api-service` | "API", "endpoint", "REST", "GraphQL", "gRPC", "server", "route" | Input validation at boundaries. Consistent error response format. Auth/authz on every endpoint. Rate limiting consideration. OpenAPI/schema documentation. |
| `infra` | "deploy", "terraform", "docker", "CI", "pipeline", "Kubernetes", "helm" | Idempotent operations. Secrets never hardcoded. Rollback path documented. Health checks included. |
| `data` | "ETL", "pipeline", "migration", "schema", "database", "SQL" | Idempotent migrations. Backup/rollback strategy. Data validation at ingestion. |
| `general` | Default if no subtype matches | No supplement — use base implementer persona only. |

#### frontend-ui enrichment

When `frontend-ui` subtype is detected, do TWO things:

**A. Inject quality supplement into the prompt:**
Self-contained files preferred. Accessibility: ARIA labels, keyboard nav, 44px touch targets (WCAG 2.5.5). Safe DOM: createElement over innerHTML. Progressive enhancement: feature-detect APIs (navigator.share, localStorage) with fallbacks. Persist user prefs via localStorage.

**B. Pull design intelligence from BM25 (if available):**
```bash
SEARCH_PY="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py"
if [[ -f "$SEARCH_PY" ]]; then
    design_context=""
    style_hit=$(python3 "$SEARCH_PY" "<user's task description>" --domain style --top 1 2>/dev/null || true)
    [[ -n "$style_hit" ]] && design_context+="Design style suggestion: $style_hit\n"
    ux_hit=$(python3 "$SEARCH_PY" "<user's task description>" --domain ux --top 1 2>/dev/null || true)
    [[ -n "$ux_hit" ]] && design_context+="UX pattern: $ux_hit\n"
    [[ -n "$design_context" ]] && prompt="${prompt}\n\nDesign intelligence (from BM25 search):\n${design_context}"
fi
```
Append the quality supplement (and design intelligence when found) to the Step 4 `orchestrate.sh develop` prompt. Do not proceed to Step 2 until context type and dev subtype are determined.


### STEP 2: Display Visual Indicators (MANDATORY - BLOCKING)

**MANDATORY: You MUST use the host shell tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**

```bash
bash "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/helpers/check-providers.sh"
```

**Use the ACTUAL results below. PROHIBITED: Showing only "🔵 Claude: Available ✓" without listing all providers.**

If `OCTO_ALLOWED_PROVIDERS` is set, treat it as the source of truth for which providers may participate. Providers filtered out by that allowlist are intentionally reported as unavailable; do not invoke or recommend them in the workflow.

**Display this banner BEFORE orchestrate.sh execution:**

**For Dev Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ [Dev] Develop Phase: [Brief description of what you're building]

Provider Availability:
🔴 Codex CLI: ${codex_status} - Code generation and patterns
🟡 Antigravity CLI: ${agy_status} - Alternative approaches
🧭 Antigravity CLI: ${agy_status} - Additional external-model challenge
🔵 Claude: Available ✓ - Integration and quality gates

💰 Estimated Cost: 0.02-0.10 USD
⏱️  Estimated Time: 3-7 minutes
📋 Session: ${CLAUDE_SESSION_ID}
```

**For Knowledge Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ [Knowledge] Develop Phase: [Brief description of deliverable]

Provider Availability:
🔴 Codex CLI: ${codex_status} - Structure and framework application
🟡 Antigravity CLI: ${agy_status} - Content and narrative development
🧭 Antigravity CLI: ${agy_status} - Additional external-model challenge
🔵 Claude: Available ✓ - Integration and quality review

💰 Estimated Cost: 0.02-0.10 USD
⏱️  Estimated Time: 3-7 minutes
📋 Session: ${CLAUDE_SESSION_ID}
```

**DO NOT PROCEED TO STEP 3 until banner displayed.** The banner shows users which providers will run and what costs they'll incur — starting API calls without this visibility violates cost transparency.


### STEP 3: Read Prior State (MANDATORY - State Management)

Read prior workflow state before starting development. If a state operation
fails, report the error and stop before dispatch.

```bash
state_manager="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh"

# Initialize state if needed
"$state_manager" init_state || exit 1

# Set current workflow
"$state_manager" set_current_workflow "flow-develop" "develop" || exit 1

# Get prior decisions (critical for implementation)
prior_decisions=$("$state_manager" get_decisions "all") || exit 1

# Get context from discover and define phases
discover_context=$("$state_manager" get_context "discover") || exit 1
define_context=$("$state_manager" get_context "define") || exit 1

# Display what you found (if any)
if [[ "$discover_context" != "null" ]]; then
  echo "📋 Discovery phase findings:"
  echo "  $discover_context"
fi

if [[ "$define_context" != "null" ]]; then
  echo "📋 Definition phase scope:"
  echo "  $define_context"
fi

if [[ "$prior_decisions" != "[]" && "$prior_decisions" != "null" ]]; then
  echo "📋 Implementing with decisions:"
  echo "$prior_decisions" | jq -r '.[] | "  - \(.decision) (\(.phase)): \(.rationale)"'
fi
```

**This provides critical context for implementation:**
- Technology stack and patterns decided
- Scope and requirements defined
- Research findings to inform implementation
- If **claude-mem** is installed, its MCP tools (`search`, `timeline`, `get_observations`) are available — use them to check for related past implementation patterns

**DO NOT PROCEED TO STEP 4 until state read.**


### STEP 4: Execute orchestrate.sh develop (MANDATORY - Use Bash Tool)

**You MUST execute this command via the host shell tool:**

```bash
# Keep execution and report validation in the same shell invocation.
OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"
bash "$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh" || exit 1
RUN_MARKER=$(mktemp) || exit 1
RUN_STATUS=0
OCTOPUS_WORKFLOW_INVOCATION_ID="${RUN_MARKER##*/}" "$OCTO_ROOT/scripts/orchestrate.sh" develop "<user's implementation request>" || RUN_STATUS=$?
REPORT_STATUS=0
SYNTHESIS_FILE=$("$OCTO_ROOT/scripts/helpers/workflow-result.sh" develop "$RUN_MARKER" "$RUN_STATUS") || REPORT_STATUS=$?
rm -f "$RUN_MARKER"
[[ "$REPORT_STATUS" == 0 ]] || exit "$REPORT_STATUS"
echo "VALIDATION PASSED: $SYNTHESIS_FILE"
cat "$SYNTHESIS_FILE"
```

**CRITICAL: You are PROHIBITED from:**
- ❌ Implementing directly without calling orchestrate.sh — single-model implementation misses alternative approaches and edge cases that external providers surface through independent analysis
- ❌ Writing code without multi-provider perspectives
- ❌ Claiming you're "simulating" the workflow
- ❌ Proceeding to Step 4 without running this command

**You MUST use the host shell tool to invoke orchestrate.sh.**

#### What Users See During Execution (v7.16.0+)

If running in Claude Code v2.1.16+, users will see **real-time progress indicators** in the task spinner:

**Phase 1 - External Provider Execution (Parallel):**
- 🔴 Generating code and patterns (Codex)...
- 🟡 Exploring alternative approaches (Antigravity)...

**Phase 2 - Synthesis (Sequential):**
- 🔵 Integrating and applying quality gates...

These spinner verb updates happen automatically - orchestrate.sh calls `update_task_progress()` before each agent execution. Users see exactly which provider is working and what it's doing.

**If NOT running in Claude Code v2.1.16+:** Progress indicators are silently skipped, no errors shown.


### STEP 5: Verify Execution (MANDATORY - Validation Gate)

**After orchestrate.sh completes, verify it succeeded:**

Step 4 checks the workflow exit status and validates a fresh
`tangle-validation-*.md` report in this host's current session results directory.
It rejects missing reports and failed or unknown completion states. The validator
honors `CLAUDE_PLUGIN_DATA` and `CLAUDE_OCTOPUS_WORKSPACE`.

Use the validated path printed by Step 4. If a later tool call starts a new shell,
set `SYNTHESIS_FILE` to that exact path. Do not search for a different report
or rerun the workflow to recover a shell variable.

**If validation fails:**
1. Report error to user
2. Show logs from `~/.claude-octopus/logs/`
3. DO NOT proceed with presenting results
4. DO NOT substitute with direct implementation — fallback to single-model implementation skips the multi-provider synthesis that catches design flaws early


### STEP 6: Update State (MANDATORY - Post-Execution)

**After synthesis is verified, record implementation details in state:**

Stop on the first failed write. Preserve prior successful writes for inspection
before retrying; do not present completion while implementation state is incomplete.

```bash
# Use the report path validated in Step 4, including in a fresh shell.
synthesis_file=${SYNTHESIS_FILE:-}
if [[ ! -f "$synthesis_file" || ! -r "$synthesis_file" ]]; then
  printf '%s\n' 'Cannot update Develop state without the readable synthesis from Step 4.' >&2
  exit 1
fi

# Retain the last three approach lines from the first 50 report lines.
implementation_approach=$(awk '
  NR > 50 { exit }
  /## (Implementation|Approach)/ { through = NR + 3 }
  NR <= through {
    oldest = previous
    previous = latest
    latest = $(0) " "
  }
  END { printf "%s%s%s", oldest, previous, latest }
' < "$synthesis_file") || exit 1

# A readable report may have no approach heading or decision phrase.
decision_made=
decision_pattern='implemented|using [A-Za-z0-9 ]*|chose to|pattern:'
if [[ "$implementation_approach" =~ $decision_pattern ]]; then
  decision_made="${BASH_REMATCH[0]}"
fi

if [[ -n "$decision_made" ]]; then
  "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" write_decision \
    "develop" \
    "$decision_made" \
    "Multi-AI implementation consensus" || exit 1
fi

# Update develop phase context
"${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" update_context \
  "develop" \
  "$implementation_approach" || exit 1

# Update metrics
"${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" update_metrics "phases_completed" "1" || exit 1
```

**DO NOT PROCEED TO STEP 7 until state updated.**


### STEP 7: Present Implementation Plan (Only After Steps 1-6 Complete)

Read the synthesis file and present:
- Recommended approach
- Implementation steps
- Code overview from all available perspectives
- Quality gates results
- Request user confirmation before implementing

**After user confirms: Implement the solution using Write/Edit tools**

**Include attribution:**
```
*Multi-AI Implementation powered by Claude Octopus*
*Providers: available external providers + 🔵 Claude*
*Full implementation plan: $SYNTHESIS_FILE*
```


**Agent Teams continuation (CC v2.1.77+):** When `orchestrate.sh` emits `AGENT_TEAMS_RESUME:${agent_id}:${task_id}:${role}:${phase}`, resume the existing agent with `SendMessage({to: "${agent_id}", message: "<iteration prompt>"})` (never `Agent(resume: ...)`), falling back to a new agent if GC'd, and record the agent via `bridge_store_agent_id(task_id, agent_id)`.

## Loop Self-Regulation

When implementation enters iterative fix/retry rounds, record the validated absolute `OCTO_ROOT` selected by the Portable feature boundary step above, verify `[[ -r "$OCTO_ROOT/scripts/lib/loop-regulation.sh" ]]`, and source `"$OCTO_ROOT/scripts/lib/loop-regulation.sh"` (configured via `~/.claude-octopus/loop-config.conf`, template in `"$OCTO_ROOT/config/loop-config.conf.example"`):
- Initialize a dedicated per-loop state file once before retrying (e.g., `LOOP_STATE="${HOME}/.claude-octopus/loop-state-<task-id>.tsv"; octo_loop_reg_init "$LOOP_STATE"`); never reinitialize it on later attempts.
- In each fresh shell that records or evaluates an attempt, restore that saved absolute `OCTO_ROOT` path (re-running the Portable feature boundary root-resolution step only if no saved root is available), verify `[[ -r "$OCTO_ROOT/scripts/lib/loop-regulation.sh" ]]`, re-source `"$OCTO_ROOT/scripts/lib/loop-regulation.sh"`, and set `LOOP_STATE` to that same path before running `octo_loop_reg_record "$LOOP_STATE" <iteration> <files_csv> <error_sig> <metric_val> [reverts] [unrelated_files] [fix_count] [all_low_sev]` and `octo_loop_reg_evaluate "$LOOP_STATE"` (`--json` for structured output).

Treat `octo_loop_reg_evaluate` as authoritative for threshold decisions: sliding-window tracking catches repeated states and `A->B->A->B` / `A->B->C->A->B->C` cycles, and cumulative WTF-likelihood penalties (`reverts`, `unrelated_files`, `wide_fixes`, `fix_count`) accumulate across iterations (+15% revert, +20% unrelated file, >20% threshold) while `all_low_sev` is a latest-entry flag only. When pattern detection or WTF score > 20% triggers, Strike 1 -> `diagnostic_retry` (change strategy/re-diagnose; clean recovery resets strikes — only cumulative penalties stay permanently elevated once they exceed 20%, whereas `all_low_sev` applies only to the latest recorded entry, so 1 revert `15%` + `all_low_sev=1` `+10%` = `25%` Strike 1 followed by a clean entry with `all_low_sev=0` drops to `15%`, returns `continue`, and resets strikes to `0`) and Strike 2 -> `halt`; the independent `HARD_CAP=50` ceiling (may be lowered below 50; values above 50 clamp to 50) always halts immediately with a structured report.

## Reference & Templates

See [`references/reference.md`](references/reference.md) for context-aware banners, How It Works, Implementation Plan Format template, worked examples, workflow integration, pre-implementation checklist, and cost awareness.


## After Implementation: Auto Code Review & E2E Verification (MANDATORY)

**After implementation completes and before presenting results to the user, you MUST launch two verification agents in parallel.** Do NOT skip this step or ask the user whether to run it — it is automatic.

### Launch both agents simultaneously:

**Agent 1 — Code Review (Sonnet):**
```
Agent(
  model: "sonnet",
  subagent_type: "octo-code-reviewer",
  run_in_background: true,
  description: "Code review: post-develop",
  prompt: "Review the code changes from this development session. Focus on:
1. Bugs, logic errors, security vulnerabilities
2. Hidden dependencies or coupling issues
3. Whether error handling covers failure modes
4. Adherence to project conventions (check CLAUDE.md)

Check git diff for the changed files. Report only high-confidence issues."
)
```

**Agent 2 — E2E Verification (Sonnet):**
```
Agent(
  model: "sonnet",
  run_in_background: true,
  description: "E2E test: post-develop",
  prompt: "Run end-to-end verification of the development changes:
1. Run the project's test suite (detect from package.json scripts, Makefile, or pyproject.toml)
2. Verify no regressions in existing tests
3. Check that new files are properly integrated (imported, registered, sourced)
4. Verify the implementation matches the original task requirements

Report: tests passed/failed, any integration issues found."
)
```

**After both agents complete:**
- Present their findings to the user as part of the results
- If the code reviewer found HIGH-confidence issues, flag them prominently
- If tests failed, flag before the "what next?" prompt
- Do NOT block on the review — present findings alongside results

WHY: The user should never have to manually request a code review after development work. Fresh-eyes review from a different model (Sonnet vs Opus) catches issues the implementer is blind to. Running tests automatically catches regressions before the user discovers them.


## After Implementation Checklist

After writing code, ensure:

- [ ] All files created/updated
- [ ] Code follows recommended patterns from synthesis
- [ ] Code follows the project's existing commenting conventions (do not add comments unless asked or required by project style)
- [ ] Security concerns addressed
- [ ] Error handling implemented
- [ ] Tests written (if applicable)
- [ ] Lint/typecheck commands run (detect from package.json, pyproject.toml, Cargo.toml, Makefile; if not found, ask the user)
- [ ] If lint/test commands were discovered and not documented in CLAUDE.md, suggest adding them
- [ ] **Auto code review completed** (Sonnet agent)
- [ ] **E2E verification completed** (Sonnet agent)
- [ ] User notified of completion with review findings
- [ ] Suggest running ink-workflow for validation


## Post-Development: Checkpoint

After development completes:
1. Run fresh targeted tests for the changed behavior through
   `skill-verification-gate`; stop if they fail.
2. Create checkpoint: `git tag octo-checkpoint-post-develop-$(date +%Y%m%d-%H%M%S)`
3. If project persistence is enabled or its state or roadmap already exists,
   record phase 3 completion and the modified files in `.octo/STATE.md`.

Stop before creating the checkpoint if required project state is missing, its
saved phase is invalid, or it already records a later phase. The state update
checks the phase again while holding the writer lock. If it fails after tagging,
preserve the checkpoint and inspect the project state before retrying.

```bash
# Enter this block only after fresh targeted tests pass.
project_state_tool="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/octo-state.sh"
project_dir=$("$project_state_tool" project_root) || exit 1
cd -- "$project_dir" || exit 1
project_state_required=false
if [[ "${OCTOPUS_PROJECT_PERSISTENCE:-false}" == true ||
      -e ".octo/STATE.md" || -L ".octo/STATE.md" ||
      -e ".octo/ROADMAP.md" || -L ".octo/ROADMAP.md" ]]; then
  if [[ ! -f ".octo/STATE.md" ]]; then
    printf '%s\n' 'Develop project state is missing or is not a regular file: .octo/STATE.md' >&2
    exit 1
  fi
  "$project_state_tool" check_current_phase 3 || exit 1
  project_state_required=true
fi

checkpoint_tag="octo-checkpoint-post-develop-$(date +%Y%m%d-%H%M%S)"
git tag "$checkpoint_tag" -m "Post-develop checkpoint from embrace workflow" || exit 1
echo "📌 Created checkpoint: $checkpoint_tag"

if [[ "$project_state_required" == true ]]; then
  modified_files=$(git diff --name-only HEAD~1 2>/dev/null || echo "See git log")
  "$project_state_tool" update_state \
    --phase 3 \
    --max-current-phase 3 \
    --position "Development" \
    --status "complete" \
    --history "$(printf 'Develop phase completed\nFiles modified: %s' "$modified_files")" || exit 1
fi
```


## Terminal State

The Develop phase is complete ONLY when the implementation exists, the post-develop
checkpoint tag is created, targeted tests pass fresh (see `skill-verification-gate`),
and any required Markdown state update succeeds.
Then invoke `flow-deliver` for validation. Do NOT declare the work done from here —
completion claims belong to the Deliver phase after review.

**Ready to build!** This skill is used after explicit invocation when users request implementation or building features.
