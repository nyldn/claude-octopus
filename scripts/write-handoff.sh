#!/usr/bin/env bash
# write-handoff.sh — Writes session handoff file
# Called by pre-compact.sh and session-end.sh for cross-session resumption.
# Reads: session.json, .octo/STATE.md, progress file

set -euo pipefail

[[ "${OCTOPUS_PROVIDER_CHILD:-false}" == "true" ]] && exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SESSION_FILE="${HOME}/.claude-octopus/session.json"
SESSION_ID="${CLAUDE_SESSION_ID:-unknown}"
WORKSPACE_DIR="${CLAUDE_PLUGIN_DATA:-${OCTOPUS_WORKSPACE:-${HOME}/.claude-octopus}}"
PROGRESS_FILE="${WORKSPACE_DIR}/progress.json"

# Only write if there's session state worth preserving
[[ -f "$SESSION_FILE" ]] || exit 0
command -v jq &>/dev/null || exit 0

PROJECT_ROOT="$(bash "$SCRIPT_DIR/octo-state.sh" project_root)" || exit 0
STATE_FILE="$PROJECT_ROOT/.octo/STATE.md"
WORKFLOW_STATE_FILE="$(env -u CLAUDE_PLUGIN_DATA "OCTOPUS_STATE_PROJECT_ROOT=$PROJECT_ROOT" \
    bash "$SCRIPT_DIR/state-manager.sh" state_path)" || exit 0
[[ -n "$WORKFLOW_STATE_FILE" ]] || exit 0
HANDOFF_FILE="$(dirname "$WORKFLOW_STATE_FILE")/continue.md"

# Extract session fields
PHASE=$(jq -r '.current_phase // .phase // "none"' "$SESSION_FILE" 2>/dev/null) || PHASE="none"
WORKFLOW=$(jq -r '.workflow // "none"' "$SESSION_FILE" 2>/dev/null) || WORKFLOW="none"
AUTONOMY=$(jq -r '.autonomy // "supervised"' "$SESSION_FILE" 2>/dev/null) || AUTONOMY="supervised"
STATUS=$(jq -r '.status // "unknown"' "$SESSION_FILE" 2>/dev/null) || STATUS="unknown"
COMPLETED=$(jq -r '.completed_phases // 0' "$SESSION_FILE" 2>/dev/null) || COMPLETED=0
TOTAL=$(jq -r '.total_phases // 4' "$SESSION_FILE" 2>/dev/null) || TOTAL=4

# Extract decisions array (up to 5)
DECISIONS=$(jq -r '(.decisions // [])[:5][] | "- " + .' "$SESSION_FILE" 2>/dev/null) || DECISIONS=""

# Extract blockers
BLOCKERS=$(jq -r '(.blockers // [])[:3][] | "- " + .' "$SESSION_FILE" 2>/dev/null) || BLOCKERS=""

# Extract pending tasks from STATE.md if available
PENDING=""
if [[ -f "$STATE_FILE" ]]; then
    PENDING=$(LC_ALL=C awk '
        { sub(/\r$/, "") }
        /^##?[[:blank:]]+/ {
            pending = /^##[[:blank:]]+(Pending|Tasks|Remaining)([[:blank:]]|$)/
            next
        }
        pending && /^[[:blank:]]*-[[:blank:]]+[^[:space:]]/ {
            print
            if (++count == 5) exit
        }
    ' "$STATE_FILE" 2>/dev/null) || PENDING=""
fi

# Get active agent name from progress file
ACTIVE_AGENT=""
if [[ -f "$PROGRESS_FILE" ]]; then
    ACTIVE_AGENT=$(jq -r '[.agents[]? | select(.status == "running") | .name] | first // empty' "$PROGRESS_FILE" 2>/dev/null) || ACTIVE_AGENT=""
fi

command -v python3 >/dev/null 2>&1 || exit 0

# Write handoff file
{
    echo "# 🐙 Octopus Session Handoff"
    echo ""
    echo "**Session:** ${SESSION_ID} | **Generated:** $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo ""
    echo "## Current State"
    echo "- **Workflow:** ${WORKFLOW} (phase ${COMPLETED}/${TOTAL} — ${PHASE})"
    echo "- **Status:** ${STATUS} | **Autonomy:** ${AUTONOMY}"
    [[ -n "$ACTIVE_AGENT" ]] && echo "- **Active Agent:** ${ACTIVE_AGENT}"
    echo ""

    if [[ -n "$PENDING" ]]; then
        echo "## Pending Work"
        echo "$PENDING"
        echo ""
    fi

    if [[ -n "$DECISIONS" ]]; then
        echo "## Key Decisions"
        echo "$DECISIONS"
        echo ""
    fi

    if [[ -n "$BLOCKERS" ]]; then
        echo "## Blockers"
        echo "$BLOCKERS"
        echo ""
    fi

    echo "## Resume"
    echo "Run \`/octo:resume\` to continue from the **${PHASE}** phase."
} | python3 "$SCRIPT_DIR/helpers/private-atomic-write.py" "$HANDOFF_FILE" \
    2>/dev/null || exit 0
