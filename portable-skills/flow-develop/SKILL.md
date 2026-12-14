---
name: flow-develop
description: "Multi-AI implementation using available external providers (Double Diamond Develop phase). DO NOT use for simple code edits, reading/reviewing code, built-in commands, or trivial single-file changes."
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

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
for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _octo_abs="$(_octo_fb_canon "$_octo_cand")" && _octo_fb_root_ok "$_octo_abs"; then _octo_fb_root="$_octo_abs"; break; fi
done
if [[ -z "$_octo_fb_root" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if _octo_cand="$(_octo_fb_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$_octo_cand" != / ]] && ! { [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_fb_root_ok "$_octo_cand"; }; do _octo_cand="$(dirname -- "$_octo_cand")"; done
    if [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_fb_root_ok "$_octo_cand"; then _octo_fb_root="$_octo_cand"; fi
  fi
fi
if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${CODEX_PLUGIN_ROOT:-}")" && _octo_fb_root_ok "$_octo_abs"; then
  _octo_fb_root="$_octo_abs"
fi
if [[ -z "$_octo_fb_root" ]] && command -v octopus >/dev/null 2>&1; then
  if _octo_cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _octo_abs="$(_octo_fb_canon "$_octo_cand")" && _octo_fb_root_ok "$_octo_abs"; then _octo_fb_root="$_octo_abs"; fi
fi
if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_fb_root_ok "$_octo_abs"; then
  _octo_fb_root="$_octo_abs"
fi
if [[ -z "$_octo_fb_root" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/orchestrate.sh}"
      if _octo_abs="$(_octo_fb_canon "$_d")" && _octo_fb_root_ok "$_octo_abs"; then _octo_fb_root="$_octo_abs"; break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path '*/nyldn-plugins/octo/*/scripts/orchestrate.sh' -type f 2>/dev/null || true)
  done
fi
OCTO_ROOT="$_octo_fb_root"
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

Before calling orchestrate.sh, check if the design intelligence engine exists and query it for relevant design context:

```bash
SEARCH_PY="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py"
if [[ -f "$SEARCH_PY" ]]; then
    # Detect relevant domains from the prompt
    design_context=""
    # Style query — what visual style fits this task?
    style_hit=$(python3 "$SEARCH_PY" "<user's task description>" --domain style --top 1 2>/dev/null || true)
    [[ -n "$style_hit" ]] && design_context+="Design style suggestion: $style_hit\n"
    # UX query — relevant UX patterns
    ux_hit=$(python3 "$SEARCH_PY" "<user's task description>" --domain ux --top 1 2>/dev/null || true)
    [[ -n "$ux_hit" ]] && design_context+="UX pattern: $ux_hit\n"
    # Append to prompt if hits found
    if [[ -n "$design_context" ]]; then
        # Append design intelligence to the orchestrate.sh prompt
        prompt="${prompt}\n\nDesign intelligence (from BM25 search):\n${design_context}"
    fi
fi
```

This gives providers concrete design guidance (style direction, UX patterns) without requiring the user to run `octopus-ui-ux-design` separately. If the search engine isn't installed, implementation proceeds with the quality supplement only.

**How to apply:** When calling orchestrate.sh in Step 4, append the quality supplement (and design intelligence if available) to the prompt:
```
orchestrate.sh develop "<user prompt>\n\nQuality requirements for this deliverable:\n<supplement text>\n<design intelligence if found>"
```

**DO NOT PROCEED TO STEP 2 until context determined.** Context type (Dev vs Knowledge) and dev subtype determine which quality supplements and design intelligence to inject — wrong context wastes provider credits on irrelevant analysis.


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
```

**DO NOT PROCEED TO STEP 3 until banner displayed.** The banner shows users which providers will run and what costs they'll incur — starting API calls without this visibility violates cost transparency.


### STEP 3: Read Prior State (MANDATORY - State Management)

**Before executing the workflow, read any prior context:**

```bash
# Initialize state if needed
"${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" init_state

# Set current workflow
"${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" set_current_workflow "flow-develop" "develop"

# Get prior decisions (critical for implementation)
prior_decisions=$("${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" get_decisions "all")

# Get context from discover and define phases
discover_context=$("${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" get_context "discover") || exit 1
define_context=$("${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/state-manager.sh" get_context "define") || exit 1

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
# Extract key implementation decisions from synthesis
implementation_approach=$(head -50 "$SYNTHESIS_FILE" | grep -A 3 "## Implementation\|## Approach" | tail -3 | tr '\n' ' ')

# Record implementation decisions
decision_made=$(echo "$implementation_approach" | grep -o "implemented\|using [A-Za-z0-9 ]*\|chose to\|pattern:" | head -1)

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


# Develop Workflow - Develop Phase 🛠️

## ⚠️ MANDATORY: Context Detection & Visual Indicators

**BEFORE executing ANY workflow actions, you MUST:**

### Step 1: Detect Work Context

Analyze the user's prompt and project to determine context:

**Knowledge Context Indicators** (in prompt):
- Deliverable terms: "PRD", "proposal", "presentation", "report", "strategy document", "business case"
- Business terms: "market entry", "competitive analysis", "stakeholder", "executive summary"

**Dev Context Indicators** (in prompt):
- Technical terms: "API", "endpoint", "function", "module", "service", "component"
- Action terms: "implement", "code", "build", "create", "develop" + technical noun

**Also check**: Does the project have `package.json`, `Cargo.toml`, etc.? (suggests Dev Context)

**Step 1b: Detect Dev Subtype** — see EXECUTION CONTRACT Step 1b above for subtype table and quality supplements. Append the matching supplement to the prompt before calling orchestrate.sh.

### Step 2: Output Context-Aware Banner

**For Dev Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ [Dev] Develop Phase: [Brief description of what you're building]
📋 Session: ${CLAUDE_SESSION_ID}

Providers:
🔴 Codex CLI - Code generation and patterns
🟡 Antigravity CLI - Alternative approaches
🔵 Claude - Integration and quality gates
```

**For Knowledge Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ [Knowledge] Develop Phase: [Brief description of deliverable]
📋 Session: ${CLAUDE_SESSION_ID}

Providers:
🔴 Codex CLI - Structure and framework application
🟡 Antigravity CLI - Content and narrative development
🔵 Claude - Integration and quality review
```

{{VISUAL_INDICATORS}}


**Part of Double Diamond: DEVELOP** (divergent thinking)

```
       DEVELOP (tangle)

        \         /
         \   *   /
          \ * * /
           \   /
            \ /

       Diverge with
        solutions
```

## What This Workflow Does

The **develop** phase generates multiple implementation approaches using external CLI providers:

1. **🔴 Codex CLI** - Implementation-focused, code generation, technical patterns
2. **🟡 Antigravity CLI** - Alternative approaches, edge cases, best practices
3. **🔵 Claude (You)** - Integration, refinement, and final implementation

This is the **divergent** phase for solutions - we explore different implementation paths before converging on the best approach.


## When to Use Develop

Use develop when you need:

### Dev Context Examples
- **Feature Implementation**: "Build a user authentication system"
- **Code Generation**: "Create an API endpoint for user registration"
- **Complex Builds**: "Implement a caching layer with Redis"
- **Architecture Implementation**: "Create a microservice for payment processing"
- **Integration Work**: "Integrate Stripe payment processing"

### Knowledge Context Examples
- **PRD Creation**: "Build a PRD for the mobile onboarding feature"
- **Strategy Documents**: "Create a market entry strategy for APAC"
- **Business Cases**: "Build a business case for migrating to cloud"
- **Presentations**: "Create an executive presentation on Q2 results"
- **Research Reports**: "Build a competitive analysis report"

**Don't use develop for:**
- Simple one-line code changes (use Edit tool)
- Bug fixes (use debugging skills)
- Code review tasks (use deliver-workflow or review skills)
- Reading or exploring code (use Read tool)
- Simple document edits (use Write tool)


## Visual Indicators

Before execution, you'll see:

```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation
🛠️ Develop Phase: Building and developing solutions

Providers:
🔴 Codex CLI - Code generation and patterns
🟡 Antigravity CLI - Alternative approaches
🔵 Claude - Integration and refinement
```


## How It Works

### Step 1: Invoke Tangle Phase

```bash
"${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/orchestrate.sh" develop "<user's implementation request>"
```

### Step 2: Multi-Provider Implementation

The orchestrate.sh script will:
1. Call **Codex CLI** with the implementation task
2. Call **Antigravity CLI** with the implementation task
3. You (the host model) contribute implementation analysis
4. Synthesize approaches and recommend best path

### Step 3: Review Quality Gates

The tangle phase includes automatic quality validation:
- Code quality checks
- Security scanning
- Best practice validation
- Implementation completeness

### Step 3b: Handle Agent Continuation (v9.5 / CC v2.1.77+)

When orchestrate.sh output contains `AGENT_TEAMS_RESUME:${agent_id}:${task_id}:${role}:${phase}`:

1. Send a message to the existing agent using `SendMessage({to: "${agent_id}", message: "<iteration prompt>"})` — this auto-resumes a stopped agent automatically (CC v2.1.77+)
2. Read the iteration prompt from the resume instruction JSON at `~/.claude-octopus/agent-teams/${task_id}.json`
3. If SendMessage returns an error (agent GC'd or not found), fall back to creating a new agent with the full prompt from the instruction file
4. After the agent responds, store its agentId via: `bridge_store_agent_id(task_id, agent_id)` in the bridge ledger

Note: The `Agent(resume: ...)` parameter was removed in CC v2.1.77. Always use `SendMessage` for agent continuation.

### Step 4: Read Results

Results are saved to:
```
~/.claude-octopus/results/${SESSION_ID}/tangle-validation-<timestamp>.md
```

### Step 5: Implement Solution

After reviewing all perspectives, implement the final solution using Write/Edit tools.


## Implementation Instructions

When this skill is invoked, follow the EXECUTION CONTRACT above exactly. The contract includes:

1. **Blocking Step 1**: Detect work context (Dev vs Knowledge)
2. **Blocking Step 2**: Check providers, display visual indicators
3. **Blocking Step 3**: Execute orchestrate.sh develop via host shell tool
4. **Blocking Step 4**: Verify synthesis file exists
5. **Step 5**: Present implementation plan, get user confirmation
6. **After confirmation**: Implement the solution using Write/Edit tools

Each step is **mandatory and blocking** - you cannot proceed to the next step until the current one completes successfully.

### Task Management Integration

Create tasks to track execution progress:

```javascript
// At start of skill execution
TaskCreate({
  subject: "Execute develop workflow with multi-AI providers",
  description: "Run orchestrate.sh develop for implementation",
  activeForm: "Running multi-AI develop workflow"
})

// Mark in_progress when calling orchestrate.sh
TaskUpdate({taskId: "...", status: "in_progress"})

// Mark completed ONLY after implementation finished
TaskUpdate({taskId: "...", status: "completed"})
```

### Error Handling

If any step fails:
- **Step 1 (Context)**: Default to Dev Context if ambiguous
- **Step 2 (Providers)**: If all external providers are unavailable, suggest `sys-configure` and STOP
- **Step 3 (orchestrate.sh)**: Show bash error, check logs, report to user
- **Step 4 (Validation)**: If synthesis missing, show orchestrate.sh logs, DO NOT substitute with direct implementation

Never fall back to direct implementation if orchestrate.sh execution fails. Report the failure and let the user decide how to proceed.

### Implementation Plan Format

After successful execution, present implementation plan with:
   ```
   # Implementation Plan: <task>

   ## Recommended Approach
   [Your strategic recommendation based on all perspectives]

   ## Implementation Steps
   1. [Step-by-step implementation plan]
   2. ...

   ## Code Overview

   ### Codex Approach
   [Key implementation details from Codex]

   ### Antigravity Approach
   [Alternative considerations from Antigravity]

   ### Final Implementation
   [Your integrated solution]

   ## Quality Gates
   - [ ] Security validation: PASSED/FAILED
   - [ ] Best practices: PASSED/FAILED
   - [ ] Code quality: PASSED/FAILED

   Would you like me to proceed with implementation?
   ```

6. **Implement the solution**
   After user confirms, use Write/Edit tools to create the implementation:
   - Create necessary files
   - Write code based on synthesized approach
   - Add tests if applicable
   - Document the implementation


## Example Usage

### Example 1: Build Authentication System

```
User: Build a user authentication system with JWT

Claude:
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ Develop Phase: Building authentication system

[Executes: "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/orchestrate.sh" develop "Build a user authentication system with JWT"]

[After completion, reads synthesis and presents:]

# Implementation Plan: User Authentication System

## Recommended Approach

Based on multi-provider analysis, I recommend a layered approach:
1. Auth middleware for JWT validation
2. Login/register endpoints
3. Token refresh mechanism
4. Secure password hashing (bcrypt)

## Implementation Steps

1. Create `src/auth/middleware.ts` - JWT validation middleware
2. Create `src/auth/controller.ts` - Login/register endpoints
3. Create `src/auth/service.ts` - Business logic
4. Create `src/auth/utils.ts` - Token generation/validation
5. Update `src/routes.ts` - Register auth routes

## Code Overview

### Codex Approach
- Modern TypeScript with strict types
- Express middleware pattern
- Redis for token blacklisting
- Comprehensive error handling

### Antigravity Approach
- Passport.js integration suggestion
- Rate limiting on auth endpoints
- Multi-factor auth consideration
- Session management alternatives

### Final Implementation
- Hybrid: Modern TypeScript + Express patterns
- JWT with refresh tokens
- bcrypt password hashing
- Rate limiting included
- Optional MFA hooks for future

## Quality Gates
- ✅ Security validation: PASSED (bcrypt, secure tokens)
- ✅ Best practices: PASSED (TypeScript, error handling)
- ⚠️  Code quality: WARNING (consider adding request validation)

Would you like me to proceed with implementation?

[User: Yes, proceed]

[Claude creates files and implements the solution]
```

### Example 2: Create API Endpoint

```
User: Create an API endpoint for fetching user notifications

Claude:
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider implementation mode
🛠️ Develop Phase: Creating API endpoint

[Executes tangle workflow]

[Presents implementation plan with multi-provider perspectives]
[Implements the endpoint after user confirmation]
```


## Quality Gates Integration

The tangle phase automatically runs quality checks via `.claude/hooks/quality-gate.sh`:

```bash
# Triggered after tangle execution (PostToolUse hook)
./hooks/quality-gate.sh
```

{{QUALITY_GATES}}


## Integration with Other Workflows

Tangle is the **third phase** of the Double Diamond:

```
PROBE (Discover) → GRASP (Define) → TANGLE (Develop) → INK (Deliver)
```

After tangle completes, you may continue to:
- **Ink**: Validate and deliver the implementation

Or use standalone for implementation tasks.


## Before Implementation Checklist

Before writing code, ensure:

- [ ] All providers responded with implementation approaches
- [ ] Quality gates evaluated (security, best practices, code quality)
- [ ] User confirmed the implementation plan
- [ ] File structure and architecture are clear
- [ ] Dependencies identified and available
- [ ] Tests planned (if applicable)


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


## Cost Awareness

**External API Usage:**
- 🔴 Codex CLI uses your OPENAI_API_KEY (costs apply)
- 🟡 Antigravity CLI uses your AGY_AUTH_TOKEN (costs apply)
- 🔵 Claude analysis included with Claude Code

Tangle workflows typically cost 0.02-0.10 USD per task depending on complexity and code length.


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
