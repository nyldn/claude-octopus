---
name: skill-resume
description: "Pick up where you left off from a previous session — use after context resets, compaction, or new conversations"
metadata:
  short-description: "Restore recorded project context and continue the next step"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-resume` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Session Restoration

## Overview

Restore context from a previous session and seamlessly continue the workflow where you left off.

**Core principle:** Check state → Load adaptive context → Display restoration summary → Route to appropriate action.


## When to Use

**Use this skill when user says:**
- "Resume" or "continue working"
- "Pick up where I left off"
- "What was I doing?"
- "Restore session"
- "Continue from last time"

**Do NOT use for:**
- Starting new projects (use /octo:embrace)
- Checking current status only (use $skill-status)
- Modifying state directly (use octo-state.sh)


## EXECUTION CONTRACT (MANDATORY)

Read saved context through the steps below. When continuing a selected feature
or explicit agent ID, use the corresponding `agent-resume` recipe. Report any
failed prerequisite or dispatch before claiming continuation.

## The Process

### Continue an explicit Claude agent ID

For an explicit Claude agent ID, skip the project and feature checks below.
Native continuation requires `SendMessage` and cannot enforce a time limit.
Use this recipe when the user has selected `--timeout 0` and the host offers
`SendMessage`. Otherwise, report which requirement prevented continuation.

Set `RESUME_AGENT_ID` to the supplied ID and `RESUME_FOLLOWUP` if the user gave
a follow-up prompt.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
resume_args=(--timeout 0 agent-resume "${RESUME_AGENT_ID:?Supply the Claude agent ID}")
if [[ -n "${RESUME_FOLLOWUP:-}" ]]; then
    resume_args+=("$RESUME_FOLLOWUP")
fi
"$OCTO_ROOT/scripts/orchestrate.sh" "${resume_args[@]}"
```

When the command emits `AGENT_TEAMS_RESUME`, read the corresponding
`agent-teams/<task-id>.json` instruction in the Octopus workspace. Use
`SendMessage` with the instruction's `agent_id` and `prompt`. Report whether
the host accepted the message or returned an error.

### Phase 0: Check Session Handoff File (v9.6.0)

Use the Git checkout root for project files, including when Resume starts in
a subdirectory. Outside Git, use the current project directory. Stop if
the bundled helper cannot resolve the project.

#### Step 0: Check for the session handoff file

Before checking `.octo/`, look for the session handoff beside the checkout's
host workflow state. PreCompact and SessionEnd write it automatically.
If it is missing or unreadable, check for a readable handoff older versions
saved under the current subdirectory's identity. For a legacy
`.octo-continue.md`, check the checkout root first and then the invocation
directory. With a relative host state path, check where the handoff writer
saved it from the invocation directory before looking in the checkout.
If a host state path cannot be resolved, try the next location. If reading
a candidate fails, discard its partial output and continue. Keep existing
handoff files in place.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1

show_handoff() {
    local handoff_path="${1}" handoff_text
    [[ -f "$handoff_path" && -r "$handoff_path" ]] || return 1
    # Retain trailing newlines while buffering the complete read.
    handoff_text=$(cat -- "$handoff_path" && printf '.') || return 1
    printf '%s' "${handoff_text%.}"
}

show_host_handoff() (
    local invocation_dir="$PWD" workflow_state_file handoff_dir
    cd -- "${1}" || return 1
    workflow_state_file="$(env -u CLAUDE_PLUGIN_DATA "$OCTO_ROOT/bin/octopus" state-path)" || return 1
    [[ -n "$workflow_state_file" ]] || return 1
    handoff_dir="$(dirname -- "$workflow_state_file")" || return 1
    # The handoff writer resolves relative paths from its invocation directory.
    if [[ "$handoff_dir" != /* && ! "$invocation_dir" -ef "$PWD" ]]; then
        show_handoff "$invocation_dir/$handoff_dir/continue.md" && return 0
    fi
    show_handoff "$handoff_dir/continue.md"
)

show_host_handoff "$PROJECT_ROOT" && exit 0
if [[ ! "$PWD" -ef "$PROJECT_ROOT" ]]; then
    show_host_handoff "$PWD" && exit 0
fi
show_handoff "$PROJECT_ROOT/.octo-continue.md" && exit 0
if [[ ! "$PWD" -ef "$PROJECT_ROOT" ]]; then
    show_handoff "$PWD/.octo-continue.md" && exit 0
fi
exit 0
```

**If a handoff was read successfully**, display its contents to the user as context and record
that a handoff is available. Continue to Phase 1 to check for a portable feature
or saved project state. If the legacy `.octo-continue.md` was shown, tell the user
that file is no longer updated.

### Phase 1: Check Project Initialization

## Repository feature recovery

Before looking for a transcript or machine-local `.octo` state, inspect portable feature artifacts:

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
python3 "$OCTO_ROOT/scripts/helpers/feature-contract.py" resume \
    --root "$PROJECT_ROOT" --explicit "<feature directory or spec path, empty when omitted>" || exit 1
```

An unambiguous feature recovers intent, decisions, open markers and stable completed/pending task IDs from the repository. Historical completion is context and needs fresh verification. Missing raw runtime files are expected. If several unrelated features exist, ask the user to select one; never choose by recency. Explicit Claude agent IDs retain transcript continuation.

Use a project-relative or physical absolute path to look up a feature.
Use `.project_root` and `.artifacts.spec.path` from the response to resume the
saved spec. If an explicit lookup fails or returns no readable spec, report the
failure and stop.

A feature with a spec only resumes planning. A feature with plan/tasks resumes pending implementation through the same policy, clarification, analysis and wave-validation gates. Run the returned decision batch once through the host's native question tool before the next plan/develop boundary. Keep skipped decisions open.

For a feature, set `RESUME_PROJECT_ROOT` and `RESUME_SPEC_PATH` in this shell
from the recovery response. Set `RESUME_FOLLOWUP` if the user gave a follow-up
prompt.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
resume_args=(agent-resume "${RESUME_PROJECT_ROOT:?Resolve the project root first}/${RESUME_SPEC_PATH:?Resolve the spec path first}")
if [[ -n "${RESUME_FOLLOWUP:-}" ]]; then
    resume_args+=("$RESUME_FOLLOWUP")
fi
(cd -- "${RESUME_PROJECT_ROOT:?Resolve the project root first}" &&
    OCTOPUS_PROJECT_DIR="$RESUME_PROJECT_ROOT" "$OCTO_ROOT/scripts/orchestrate.sh" "${resume_args[@]}")
```

#### Step 1: Verify saved project state

Run this check after the portable feature path, if that path did not restore a
feature or request a selection.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
if [[ -f "$PROJECT_ROOT/.octo/STATE.md" && -r "$PROJECT_ROOT/.octo/STATE.md" ]]; then
    printf '%s\n' "Project state available"
else
    printf '%s\n' "Project state unavailable"
fi
```

- **Project state available.** Continue to Phase 2 to load the saved state.
- **Project state unavailable and Step 0 found a handoff.** Offer to start a new
  session using the handoff as context. Stop before Phase 2.

If project state is unavailable and Step 0 found no handoff, display the
following message and stop before Phase 2.

```markdown
## Session Restoration Failed

**No project state found.**

No readable `.octo/STATE.md`, portable feature, or session handoff was found.

### Get Started

Run `/octo:embrace [your project description]` to start a new project.

**Example:**
```
/octo:embrace build a REST API with user authentication
```

This will:
1. Initialize .octo/ directory with STATE.md, PROJECT.md, ROADMAP.md
2. Begin the Double Diamond workflow
3. Create session state you can resume later
```


### Phase 2: Read Current State

#### Step 1: Execute octo-state.sh read_state

Run the bundled helper from the project directory so it reads that project's
`.octo/STATE.md`. If neither plugin-root variable is set and the plugin is
installed elsewhere, replace the fallback with the installed plugin root.
Resolve the root in each shell call. If a state or context read fails, report
the error before attempting to restore the session.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
(cd -- "$PROJECT_ROOT" && bash "$OCTO_ROOT/scripts/octo-state.sh" read_state)
```

**Expected output format:**
```
schema=2.0
last_updated=2026-02-02T10:30:00Z
current_phase=2
current_position=define-requirements
status=in_progress
```

#### Step 2: Parse State Variables

Extract these key values:
- `current_phase` - Phase number (1-4)
- `current_position` - Description of current position within phase
- `status` - Workflow status (in_progress, blocked, complete, paused, etc.)
- `last_updated` - Timestamp of last state modification


### Phase 3: Load Adaptive Context

#### Step 1: Get Context Tier (Auto Mode)

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
(cd -- "$PROJECT_ROOT" && bash "$OCTO_ROOT/scripts/octo-state.sh" get_context_tier auto)
```

This automatically selects the appropriate context tier based on current status:

| Status | Tier Selected | Context Loaded |
|--------|---------------|----------------|
| ready, planned, planning, complete, shipped | planning | STATE.md + PROJECT.md + ROADMAP.md |
| building, in_progress | execution | + phase plans + recent summaries |
| blocked, paused | execution | + phase plans + recent summaries |

#### Step 2: Store Context for Reference

The context returned includes:
- Current state details
- Project vision and requirements
- Phase-specific plans and summaries
- Codebase analysis (if brownfield project)


### Phase 4: Extract History and Blockers

Read the three most recent history entries, current blockers and the project title
from the same project.

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
awk '
    { sub(/\r$/, "") }
    /^## / { section = $(0); next }
    section == "## History" && /^- / { count++ }
    section == "## History" && count >= 1 && count <= 3 && NF { history = history $(0) "\n" }
    section == "## Blockers" && NF { blockers = blockers $(0) "\n" }
    END {
        print "History:"
        printf "%s", history
        print "Blockers:"
        printf "%s", (blockers != "" ? blockers : "(none)\n")
    }
' "$PROJECT_ROOT/.octo/STATE.md" || exit 1
if [[ -r "$PROJECT_ROOT/.octo/PROJECT.md" ]]; then
    awk '/^# / { print "Project: " substr($(0), 3); exit } NR == 5 { exit }' "$PROJECT_ROOT/.octo/PROJECT.md"
fi
```


### Phase 5: Display Restoration Summary

#### Step 1: Build and Display Summary

```markdown
## Session Restored

**Project:** {project_title from PROJECT.md}
**Last Active:** {last_updated from STATE.md}
**Phase:** {current_phase} - {phase_name}
**Position:** {current_position}
**Status:** {status}

### Where You Left Off

{Last 3 entries from STATE.md history}

### Current Blockers

{Blockers from STATE.md or "None"}

### Ready to Continue

{Intelligent suggestion based on status - see routing table below}
```

#### Step 2: Map Phase Number to Name

| Phase | Name |
|-------|------|
| 1 | Discover |
| 2 | Define |
| 3 | Develop |
| 4 | Deliver |


### Phase 6: Intelligent Routing

#### Step 1: Route Based on Status

| Status | Action | Message |
|--------|--------|---------|
| `in_progress` | Continue current phase | "Continue with current phase. Context loaded." |
| `blocked` | Review blockers | "Review blockers first: `$skill-issues`" |
| `complete` | Ready for next phase | "Phase complete. Ready for `$skill-ship`" |
| `paused` | Resume project | "Project paused. Resume with `/octo:embrace`" |
| `ready` | Begin workflow | "Ready to begin. Run `/octo:embrace` to start." |
| `planning` | Continue planning | "Continue planning. Use `$flow-define` to refine." |
| `building` | Continue building | "Continue implementation. Use `$flow-develop`." |
| `shipped` | Project delivered | "Project delivered! Review lessons in LESSONS.md." |
| `complete_with_gaps` | Review gaps | "Phase complete with gaps. Review ISSUES.md before proceeding." |

#### Step 2: Phase-Specific Guidance (for in_progress status)

**Phase 1 (Discover):**
```
Continue research and exploration.
- Use `$octopus-research [topic]` for multi-AI research
- Use `$skill-debate [question]` for decision support
- Check `.octo/phases/phase1/` for research notes
```

**Phase 2 (Define):**
```
Continue requirements clarification.
- Use `$skill-prd` to write product requirements
- Use `$flow-define` to refine scope
- Check `.octo/phases/phase2/` for requirements docs
```

**Phase 3 (Develop):**
```
Continue implementation.
- Use `$flow-develop` to build features
- Use `$skill-tdd` for test-driven development
- Check `.octo/phases/phase3/` for implementation plan
```

**Phase 4 (Deliver):**
```
Continue validation and delivery.
- Use `$flow-deliver` for final review
- Use `$octopus-security-audit` for security audit
- Use `$skill-ship` to finalize delivery
```


## Example Outputs

### Example 1: No Project State Found

```markdown
## Session Restoration Failed

**No project state found.**

There is no machine-local `.octo/` directory. Check the portable feature artifacts before treating this as a fresh project.

### Get Started

Run `/octo:embrace [your project description]` to start a new project.
```


### Example 2: Successful Restoration (In Progress)

```markdown
## Session Restored

**Project:** User Authentication System
**Last Active:** 2026-02-02T10:30:00Z
**Phase:** 2 - Define
**Position:** define-requirements
**Status:** in_progress

### Where You Left Off

- [2026-02-02T10:30:00Z] Phase 2: Started requirements review (in_progress)
- [2026-02-01T16:45:00Z] Phase 1: Completed discovery (complete)
- [2026-02-01T14:20:00Z] Phase 1: Research synthesis complete (in_progress)

### Current Blockers

None

### Ready to Continue

Continue with current phase. Context loaded.

Continue requirements clarification.
- Use `$skill-prd` to write product requirements
- Use `$flow-define` to refine scope
- Check `.octo/phases/phase2/` for requirements docs
```


### Example 3: Blocked Project Restoration

```markdown
## Session Restored

**Project:** E-commerce Platform
**Last Active:** 2026-02-01T18:00:00Z
**Phase:** 3 - Develop
**Position:** implement-payment-gateway
**Status:** blocked

### Where You Left Off

- [2026-02-01T18:00:00Z] Phase 3: Payment integration blocked (blocked)
- [2026-02-01T15:30:00Z] Phase 3: Started payment gateway integration (in_progress)
- [2026-02-01T12:00:00Z] Phase 3: Completed user auth implementation (complete)

### Current Blockers

- Missing Stripe API credentials
- Payment webhook endpoint not configured
- SSL certificate pending for payment domain

### Ready to Continue

Review blockers first: `$skill-issues`

**To unblock:**
1. Configure Stripe API credentials in environment
2. Set up webhook endpoint at /api/webhooks/stripe
3. Complete SSL certificate setup for payments subdomain
```


### Example 4: Paused Project Restoration

```markdown
## Session Restored

**Project:** Data Analytics Dashboard
**Last Active:** 2026-01-28T09:00:00Z
**Phase:** 2 - Define
**Position:** requirements-gathering
**Status:** paused

### Where You Left Off

- [2026-01-28T09:00:00Z] Phase 2: Project paused by user (paused)
- [2026-01-27T16:00:00Z] Phase 2: Stakeholder feedback pending (in_progress)
- [2026-01-27T10:00:00Z] Phase 1: Discovery complete (complete)

### Current Blockers

- Waiting for stakeholder availability

### Ready to Continue

Project paused. Resume with `/octo:embrace`

When ready to continue:
1. Review `.octo/PROJECT.md` for project context
2. Check `.octo/STATE.md` for pause reason
3. Run `/octo:embrace` to resume workflow
```


## Best Practices

### 1. Always Use octo-state.sh for State Reading

**Good:**
```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
(cd -- "$PROJECT_ROOT" &&
    bash "$OCTO_ROOT/scripts/octo-state.sh" read_state &&
    bash "$OCTO_ROOT/scripts/octo-state.sh" get_context_tier auto)
```

**Poor:**
```bash
# Parse STATE.md manually
grep "Current Phase" .octo/STATE.md
```

### 2. Provide Full Context Restoration

**Good:**
- Load adaptive context tier
- Show last 3 history entries
- Display any blockers
- Give phase-specific guidance

**Poor:**
- Only show current phase
- Ignore history
- No next steps

### 3. Route Intelligently Based on Status

**Good:**
```
Status: blocked → "Review blockers first: $skill-issues"
```

**Poor:**
```
Status: blocked → "Continue working"
```


## Red Flags - Don't Do This

| Action | Why It's Wrong |
|--------|----------------|
| Skip .octo/ existence check | Will fail with confusing errors |
| Ignore blockers on resume | User won't know why they stopped |
| Restart from beginning | Loses all previous context and progress |
| Skip history display | User loses continuity of what was done |
| Use hardcoded context tier | Should adapt based on current status |


## Integration with Other Skills

### With $skill-status

```
$skill-resume → Full restoration with context
$skill-status → Quick dashboard without restoration
```

### With /octo:embrace

```
No .octo/ exists → $skill-resume suggests /octo:embrace
.octo/ exists but paused → $skill-resume suggests resuming with /octo:embrace
```

### With flow-* skills

```
User runs $skill-resume
→ Context restored
→ User continues with $flow-develop (or appropriate phase skill)
```


## Quick Reference

| User Input | Action Required |
|------------|-----------------|
| "resume" | Resolve state with `octopus state-path` → Load context → Display summary → Route |
| "continue" | Same as resume |
| "pick up where I left off" | Same as resume |
| "what was I doing" | Same as resume, emphasize history |
| "restore session" | Same as resume |


## The Bottom Line

```
Run `octopus state-path` → Read state → Load adaptive context → Show history + blockers → Route intelligently
Otherwise → User loses previous context and wastes time re-discovering where they were
```

**Never restart from beginning if state exists. Restore context, show history, route intelligently.**


## Context Recovery After Compaction

When context is cleared (compaction, plan mode exit, new session), detect and reload automatically:

```bash
# Auto-detect context loss without writing into the project checkout.
# The plugin executable resolves its own installation root on every host.
if ! WORKFLOW_STATE_FILE="$(octopus state-path)" || [[ -z "$WORKFLOW_STATE_FILE" ]]; then
    echo "Unable to resolve persistent workflow state; refusing an incomplete resume." >&2
    exit 1
fi
if [[ -f "$WORKFLOW_STATE_FILE" ]] && [[ -z "${WORKFLOW_CONTEXT_LOADED}" ]]; then
    echo "⚠️  Context was cleared — reloading from persistent state..."
    NEEDS_RESUME=true
fi
```

**What survives context clearing:**
- Host-workspace project state (decisions, context, metrics; resolve with `octopus state-path`)
- `context/*.md` beside the path returned by `octopus state-path` (phase outputs)
- Native tasks (TaskList still works)
- Git commits and WIP checkpoints
- Multi-AI synthesis files in `~/.claude-octopus/results/`

After resume completes, set `export WORKFLOW_CONTEXT_LOADED=true` to prevent duplicate reloads.

**State persists in files. Context clearing is not a problem. Files outlive memory.**
