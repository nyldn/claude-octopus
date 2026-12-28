---
name: flow-deliver
description: "Multi-AI validation, scoring, and review using available external providers (Double Diamond Deliver phase)"
metadata:
  short-description: "Review changes and assess readiness for delivery"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$flow-deliver` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


{{PREAMBLE}}

## Pre-Delivery: State Check

If `.octo/STATE.md` exists at the project root, check Develop's status and
mark phase 4 in progress. Stop if either operation fails or the saved phase
is missing, invalid or past phase 4. Projects using only host state can
continue without project Markdown. Projects that enable persistence or have
a roadmap must restore missing project state before continuing.

```bash
project_state_tool="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/octo-state.sh"
project_dir=$("$project_state_tool" project_root) || exit 1
cd -- "$project_dir" || exit 1
if [[ -f ".octo/STATE.md" ]]; then
  develop_status=$("$project_state_tool" get_phase_status 3) || exit 1
  if [[ "$develop_status" != "complete" ]]; then
    echo "⚠️ Warning: Develop phase not marked complete. Consider completing development first."
  fi

  "$project_state_tool" update_state \
    --max-current-phase 4 \
    --phase 4 \
    --position "Delivery" \
    --status "in_progress" || exit 1
elif [[ "${OCTOPUS_PROJECT_PERSISTENCE:-false}" == true ||
        -e ".octo/STATE.md" || -L ".octo/STATE.md" ||
        -e ".octo/ROADMAP.md" || -L ".octo/ROADMAP.md" ]]; then
  printf '%s\n' 'Delivery project state is missing or is not a regular file: .octo/STATE.md' >&2
  exit 1
fi
```


## ⚠️ EXECUTION CONTRACT (MANDATORY - CANNOT SKIP)

This skill uses **ENFORCED execution mode**. You MUST follow this exact sequence.

### STEP 1: Detect Work Context (MANDATORY)

Analyze the user's prompt and project to determine context:

**Knowledge Context Indicators**:
- Document terms: "report", "presentation", "PRD", "proposal", "document", "brief"
- Quality terms: "argument", "evidence", "clarity", "completeness", "narrative"

**Dev Context Indicators**:
- Code terms: "code", "implementation", "API", "endpoint", "function", "module"
- Quality terms: "security", "performance", "tests", "coverage", "bugs"

**Also check**: What is being reviewed? Code files -> Dev, Documents -> Knowledge

**Capture context_type = "Dev" or "Knowledge"**

#### Step 1b: Detect Dev Subtype (if Dev context)

When context_type is Dev, determine the **subtype** to inject domain-appropriate validation criteria into the review prompt. Append the matching validation supplement after the user's prompt when calling orchestrate.sh in Step 4.

| Subtype | Trigger keywords | Validation supplement |
|---------|-----------------|---------------------|
| `frontend-ui` | "page", "widget", "component", "UI", "HTML", "CSS", "form", "dashboard", "layout" | Verify: all referenced files exist (scripts, stylesheets, images). Check ARIA labels and roles, keyboard navigability, touch target sizes (44px min). Flag innerHTML usage. Confirm progressive enhancement (fallbacks for navigator.share, localStorage, etc). Test self-containment: does this work if opened/run with zero setup? |
| `cli-tool` | "CLI", "command-line", "terminal", "script", "flag", "argument" | Verify: --help flag works, exit codes are meaningful (0/1/2), stderr vs stdout used correctly, argument edge cases handled (missing args, invalid input, --unknown-flag). |
| `api-service` | "API", "endpoint", "REST", "GraphQL", "gRPC", "server", "route" | Verify: input validation at every endpoint, consistent error response format, auth on protected routes, rate limiting considered, schema/contract documented. |
| `infra` | "deploy", "terraform", "docker", "CI", "pipeline", "Kubernetes", "helm" | Verify: operations are idempotent, no hardcoded secrets, rollback path exists, health checks included, destroy operations require confirmation. |
| `data` | "ETL", "pipeline", "migration", "schema", "database", "SQL" | Verify: migrations are reversible, data validation at ingestion, backup strategy documented, no data loss on failure. |
| `general` | Default if no subtype matches | No supplement — use standard review criteria. |

**How to apply:** When calling orchestrate.sh in Step 4, append the validation supplement:
```
orchestrate.sh deliver "<user prompt>\n\nDomain-specific validation criteria:\n<supplement text>"
```

**DO NOT PROCEED TO STEP 2 until context determined.** Context type (Dev vs Knowledge) and dev subtype determine which validation supplements to inject — wrong context produces a review that checks irrelevant criteria.


### STEP 2: Display Visual Indicators (MANDATORY - BLOCKING)

**MANDATORY: You MUST use the native shell command tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**

```bash
bash "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/check-providers.sh"
```

**Use the ACTUAL results below. PROHIBITED: Showing only "🔵 Claude: Available ✓" without listing all providers.**

If `OCTO_ALLOWED_PROVIDERS` is set, treat it as the source of truth for which providers may participate. Providers filtered out by that allowlist are intentionally reported as unavailable; do not invoke or recommend them in the workflow.


**Display this banner BEFORE orchestrate.sh execution:**

**For Dev Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider validation mode
✅ [Dev] Deliver Phase: [Brief description of code review]

Provider Availability:
🔴 Codex CLI: [Available ✓ / Not installed ✗] - Code quality analysis
🟡 Antigravity CLI: [Available ✓ / Not installed ✗] - Security and edge cases
🧭 Antigravity CLI: [Available ✓ / Not installed ✗] - Additional external-model challenge
🔵 Claude: Available ✓ - Synthesis and recommendations

💰 Estimated Cost: 0.02-0.08 USD
⏱️  Estimated Time: 3-7 minutes
📋 Session: ${CLAUDE_SESSION_ID}
```

**For Knowledge Context:**
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Multi-provider validation mode
✅ [Knowledge] Deliver Phase: [Brief description of document review]

Provider Availability:
🔴 Codex CLI: [Available ✓ / Not installed ✗] - Structure and logic analysis
🟡 Antigravity CLI: [Available ✓ / Not installed ✗] - Content quality and completeness
🧭 Antigravity CLI: [Available ✓ / Not installed ✗] - Additional external-model challenge
🔵 Claude: Available ✓ - Synthesis and recommendations

💰 Estimated Cost: 0.02-0.08 USD
⏱️  Estimated Time: 3-7 minutes
📋 Session: ${CLAUDE_SESSION_ID}
```

**DO NOT PROCEED TO STEP 3 until banner displayed.** The banner shows users which providers will run and what costs they'll incur — starting API calls without this visibility violates cost transparency.


### STEP 3: Read Prior State (MANDATORY - State Management)

**Before executing the workflow, read full project context:**

```bash
# Initialize state if needed
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" init_state || exit 1

# Set current workflow
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" set_current_workflow "flow-deliver" "deliver" || exit 1

# Get all prior decisions (critical for validation)
prior_decisions=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" get_decisions "all") || exit 1

# Get context from all prior phases
discover_context=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" get_context "discover") || exit 1
define_context=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" get_context "define") || exit 1
develop_context=$("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/state-manager.sh" get_context "develop") || exit 1

# Display what you found (validation needs full context)
echo "📋 Validation Context Summary:"

if [[ "$discover_context" != "null" ]]; then
  echo "  Discovery: $discover_context"
fi

if [[ "$define_context" != "null" ]]; then
  echo "  Definition: $define_context"
fi

if [[ "$develop_context" != "null" ]]; then
  echo "  Development: $develop_context"
fi

if [[ "$prior_decisions" != "[]" && "$prior_decisions" != "null" ]]; then
  echo "  Decisions to validate against:"
  echo "$prior_decisions" | jq -r '.[] | "    - \(.decision) (\(.phase))"'
fi
```

**This provides full context for validation:**
- Requirements and scope (from define phase)
- Implementation decisions (from develop phase)
- Research findings (from discover phase)
- All architectural decisions to validate against
- If **claude-mem** is installed, its MCP tools (`search`, `timeline`, `get_observations`) are available — use them to check for past delivery issues or quality patterns

If a state operation fails, report the error and stop before Step 4. Retry
the state read after resolving the error.


### STEP 4: Execute orchestrate.sh deliver (MANDATORY - Use Bash Tool)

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
VALIDATION_PLUGIN_ROOT=$(cd -- "$OCTO_ROOT" && pwd -P) || exit 1
OCTO_ROOT=$VALIDATION_PLUGIN_ROOT
bash "$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh" || exit 1
RUN_MARKER=$(mktemp) || exit 1
RUN_STATUS=0
OCTOPUS_WORKFLOW_INVOCATION_ID="${RUN_MARKER##*/}" "$OCTO_ROOT/scripts/orchestrate.sh" deliver "<user's validation request>" || RUN_STATUS=$?
REPORT_STATUS=0
REPORT_IDENTITY=$("$OCTO_ROOT/scripts/helpers/workflow-result.sh" deliver "$RUN_MARKER" "$RUN_STATUS" --identity) || REPORT_STATUS=$?
rm -f "$RUN_MARKER"
[[ "$REPORT_STATUS" == 0 ]] || exit "$REPORT_STATUS"
VALIDATION_SHA256=${REPORT_IDENTITY%%$'\n'*}
VALIDATION_FILE=${REPORT_IDENTITY#*$'\n'}
"$OCTO_ROOT/scripts/helpers/workflow-result.sh" --read-verified "$VALIDATION_FILE" "$VALIDATION_SHA256" --preview || exit 1
printf '\nVALIDATION PASSED: %s\nVALIDATION_SHA256=%s\nVALIDATION_PLUGIN_ROOT=%s\n' \
  "$VALIDATION_FILE" "$VALIDATION_SHA256" "$VALIDATION_PLUGIN_ROOT"
```

For large reports the command displays a verified preview. Use the printed
report path and digest to read additional sections if needed.

**CRITICAL: You are PROHIBITED from:**
- ❌ Reviewing directly without calling orchestrate.sh — adversarial multi-AI review catches blind spots that a single reviewer misses; Codex finds code quality issues while Antigravity catches security and edge cases
- ❌ Doing single-perspective analysis instead of multi-provider
- ❌ Claiming you're "simulating" the workflow
- ❌ Proceeding to Step 4 without running this command

**You MUST use the native shell command tool to invoke orchestrate.sh.**

#### What Users See During Execution (v7.16.0+)

If running in Claude Code v2.1.16+, users will see **real-time progress indicators** in the task spinner:

**Phase 1 - External Provider Execution (Parallel):**
- 🔴 Analyzing code quality and patterns (Codex)...
- 🟡 Validating security and edge cases (Antigravity)...

**Phase 2 - Synthesis (Sequential):**
- 🔵 Synthesizing validation results...

These spinner verb updates happen automatically - orchestrate.sh calls `update_task_progress()` before each agent execution. Users see exactly which provider is working and what it's doing.

**If NOT running in Claude Code v2.1.16+:** Progress indicators are silently skipped, no errors shown.


### STEP 5: Verify Execution (MANDATORY - Validation Gate)

**After orchestrate.sh completes, verify it succeeded:**

Step 4 checks the workflow exit status and validates a fresh
`delivery-*.md` report in this host's current session results directory.
It rejects missing reports and failed or unknown completion states. The validator
honors `CLAUDE_PLUGIN_DATA` and `CLAUDE_OCTOPUS_WORKSPACE`.

Keep the report path, SHA-256, and installation root printed by Step 4. In a
new shell, restore them as `VALIDATION_FILE`, `VALIDATION_SHA256`, and
`VALIDATION_PLUGIN_ROOT`. If a value is missing, the installation is unavailable,
or the report has changed, stop and report the failed validation handoff.

**If validation fails:**
1. Report error to user
2. Show logs from `~/.claude-octopus/logs/`
3. DO NOT proceed with presenting results
4. DO NOT substitute with direct review — fallback to single-model review defeats the adversarial multi-provider validation that catches blind spots


### STEP 6: Update State (MANDATORY - Post-Execution)

**After validation is complete, record final metrics:**

Stop on a failed state write or summary read. Preserve earlier successful writes
for inspection; do not present completion or proceed to shipping. After repairing
the failure, resume at the failed operation. Do not repeat successful context or
metrics writes: `phases_completed` is incremented, so replaying the whole block
would count this phase twice. If only the summary failed, rerun `show_summary`.

```bash
# Update deliver phase context with validation summary
# In a fresh shell, restore the report and installation values printed by Step 4.
validation_excerpt=$("${VALIDATION_PLUGIN_ROOT:?Restore the installation root printed by Step 4 for the validated report.}/scripts/helpers/workflow-result.sh" --read-verified \
  "${VALIDATION_FILE:-}" "${VALIDATION_SHA256:-}" 30) || exit 1
validation_summary=$(
  set -o pipefail
  # A complete report may have no matching summary lines.
  printf '%s\n' "$validation_excerpt" |
    { grep -A 2 -E '## Summary|Pass|Fail' || [[ $? -eq 1 ]]; } |
    tail -n 2 | tr '\n' ' '
) || exit 1

"$VALIDATION_PLUGIN_ROOT/scripts/state-manager.sh" update_context \
  "deliver" \
  "$validation_summary" || exit 1

# Update final metrics (completion of full workflow)
"$VALIDATION_PLUGIN_ROOT/scripts/state-manager.sh" update_metrics "phases_completed" "1" || exit 1

# Display final state summary
echo ""
echo "📊 Final Session Metrics:"
"${VALIDATION_PLUGIN_ROOT:?}/scripts/state-manager.sh" show_summary || exit 1
```

**DO NOT PROCEED TO STEP 7 until state updated.**


### STEP 7: Present Validation Report & Post to PR (Only After Steps 1-6 Complete)

If the report or installation cannot be verified here, report that completion
was saved but the PR comment was blocked. Restore the original report bytes
and validating installation to retry only Step 7. If they cannot be recovered,
leave the run recorded as completed and report that its PR comment could not
be published.

Use the verified report displayed in Step 4 and present:
- Overall status (✅ PASSED / ⚠️ PASSED WITH WARNINGS / ❌ FAILED)
- Quality score (XX/100)
- Summary
- Critical issues (must fix)
- Warnings (should fix)
- Recommendations (nice to have)
- Validation details from all providers
- Quality gates results
- Next steps

**Include attribution:**
```
*Multi-AI Validation powered by Claude Octopus*
*Providers: available external providers + 🔵 Claude*
*Full validation report: $VALIDATION_FILE*
```

#### Post to PR (v8.44.0)

After presenting the report, check if the current branch has an open PR and post the validation summary as a PR comment:

```bash
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
PR_NUM=""

if [[ -n "$CURRENT_BRANCH" && "$CURRENT_BRANCH" != "main" && "$CURRENT_BRANCH" != "master" ]]; then
    if command -v gh &>/dev/null; then
        PR_NUM=$(gh pr list --head "$CURRENT_BRANCH" --json number --jq '.[0].number' 2>/dev/null || echo "")
    fi
fi

if [[ -n "$PR_NUM" ]]; then
    # In a fresh shell, restore the report and installation values printed by Step 4.
    REVIEW_SUMMARY=$("${VALIDATION_PLUGIN_ROOT:?Restore the installation root printed by Step 4 for the validated report.}/scripts/helpers/workflow-result.sh" --read-verified \
      "${VALIDATION_FILE:-}" "${VALIDATION_SHA256:-}" 60) || exit 1

    REPO_SLUG=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
    COMMENT_BODY="## Deliver Phase — Validation Report

${REVIEW_SUMMARY}

___
*Multi-AI validation by Claude Octopus (/octo:deliver)*
*Providers: available external providers + 🔵 Claude*"
    if ! "$VALIDATION_PLUGIN_ROOT/scripts/safe-gh-comment.sh" \
            --repo "$REPO_SLUG" pr-comment "$PR_NUM" - <<< "$COMMENT_BODY"; then
        echo "GitHub write state is unknown; check for the validation report before retrying:" >&2
        gh pr view "$PR_NUM" --repo "$REPO_SLUG" --comments || true
        return 1 2>/dev/null || exit 1
    fi

    echo "Validation report posted to PR #${PR_NUM}"

    # Update agent registry
    REGISTRY="$VALIDATION_PLUGIN_ROOT/scripts/agent-registry.sh"
    if [[ -x "$REGISTRY" ]]; then
        AGENT_ID="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
        "$REGISTRY" update "$AGENT_ID" --pr "$PR_NUM" 2>/dev/null || true
    fi
fi
```

**Behavior:**
- Auto-posts when running inside `/octo:embrace` or `$skill-factory`
- When running standalone via `$flow-deliver`, asks user first:
  ```
  "PR #N found. Post validation report as a PR comment?"
  Options: "Yes, post to PR", "No, terminal only"
  ```
- If no PR or `gh` CLI unavailable, skips silently


## Reference, Report Format & Quality Gates

- **Project lint/typecheck (v8.49.0+):** Before conceptual quality scoring, detect and run the project's actual lint/typecheck commands (`package.json`, `pyproject.toml`, `Cargo.toml`, `Makefile`).
- **Full reference:** See [`references/reference.md`](references/reference.md) for context-aware banners, Validation Report Format template, worked examples, quality checklists, workflow integration, and cost awareness.


## Post-Validation: Documentation Sync

After validation passes (go decision), run documentation synchronization to keep project docs current with shipped code. This step is **automatic** when running as part of `/octo:embrace` and **offered** when running standalone.

**Load the doc-sync source after delivery has been explicitly requested:**
```
Read ${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/codex-skills/skill-doc-sync/SKILL.md and execute it for "sync docs for the changes on this branch"
```

The doc-sync skill will:
1. Read all `.md` files (max depth 2, cap 30 files)
2. Cross-reference each against `git diff` to find stale content
3. Auto-update factual corrections (paths, counts, version numbers)
4. Ask about risky/narrative changes before editing
5. Check cross-doc consistency and discoverability
6. Commit doc changes to the branch

**Skip conditions:** Skip doc-sync if:
- No `.md` files exist in the project
- The validation result was "no-go" (fix code first)
- User explicitly requests to skip (`--no-docs` or declines when asked)


## Post-Delivery: Route to Ship

After delivery validation and doc-sync complete, route according to the user's explicit
request:

- **Ship requested:** mark the recorded Deliver phase complete in `.octo/STATE.md`, then read and follow
  `codex-skills/skill-ship/SKILL.md` from the stable plugin root.
- **Branch wrap-up requested:** read and follow
  `codex-skills/skill-finish-branch/SKILL.md` from the stable plugin root.
- **Review only:** deliver the synthesized findings and stop. Do not update the project
  to a ready-to-ship state or display a shipping instruction.

```bash
# Run this block only when the user explicitly requested shipping.
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/octo-state.sh" update_state \
  --require-current-phase 4 \
  --status "complete" \
  --history "All phases complete, ready to ship" || exit 1

# Display completion message with next steps
echo ""
echo "🎉 **EMBRACE WORKFLOW COMPLETE**"
echo ""
echo "All four phases have been completed:"
echo "  ✅ Discover - Research and exploration"
echo "  ✅ Define - Requirements and scope"
echo "  ✅ Develop - Implementation"
echo "  ✅ Deliver - Validation and quality"
echo ""
echo "📦 **Project ready! Run \`/octo:ship\` to finalize and archive.**"
```

After that block succeeds, perform the requested finalization immediately:

```text
Read ${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/codex-skills/skill-ship/SKILL.md and execute it for "finalize and archive the validated project"
```

Do not stop after displaying the command. The ship-requested branch is incomplete until
the explicit ship workflow has actually been executed.


## Terminal State

The Deliver phase is complete ONLY when validation findings are synthesized and
must-fix items are resolved or explicitly accepted by the user. If the user asked to
ship or wrap the branch, then read and execute `skill-ship` (or `skill-finish-branch` for tests,
PR, and merge). For review-only requests, deliver the findings and stop; do NOT expand
the request into shipping work without user authorization.

**Ready to validate!** This skill runs only after explicit invocation.
