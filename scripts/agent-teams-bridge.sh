#!/usr/bin/env bash
# Agent Teams Bridge for Claude Octopus v8.7.0
# Unified task-ledger that bridges orchestrate.sh's bash-spawned agents
# with Claude Code's native Agent Teams task management
#
# Feature gate: SUPPORTS_AGENT_TEAMS_BRIDGE (Claude Code v2.1.38+)
# Config: OCTOPUS_AGENT_TEAMS_BRIDGE=auto|enabled|disabled (default: auto)

OCTOPUS_AGENT_TEAMS_BRIDGE="${OCTOPUS_AGENT_TEAMS_BRIDGE:-auto}"

# Bridge state directory
_BRIDGE_DIR="${HOME}/.claude-octopus/bridge"
# Not task-ledger.json: older versions write that without checking who owns it.
_BRIDGE_LEDGER="${_BRIDGE_DIR}/run-ledger.json"
_BRIDGE_RUN_TOKEN=""  # set once this shell has claimed the ledger

if ! declare -f _octo_event_lock >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lib/events.sh" || { echo "bridge: failed to load events.sh" >&2; return 1 2>/dev/null || exit 1; }
fi

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Feature gate check
# ═══════════════════════════════════════════════════════════════════════════════
bridge_is_enabled() {
    case "$OCTOPUS_AGENT_TEAMS_BRIDGE" in
        enabled) return 0 ;;
        disabled) return 1 ;;
        auto)
            [[ "${SUPPORTS_AGENT_TEAMS_BRIDGE:-false}" == "true" ]] || return 1
            # Log if CC native agent teams feature is not enabled
            if [[ "${CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS:-0}" != "1" ]]; then
                log "DEBUG" "BRIDGE: CC native agent teams not enabled (set CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 in settings.json env)" 2>/dev/null || true
            fi
            return 0
            ;;
        *) return 1 ;;
    esac
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Lockfile-based atomic ledger updates
# ═══════════════════════════════════════════════════════════════════════════════
_bridge_lock() {
    _octo_event_lock "$1" && return 0
    log "WARN" "BRIDGE: Failed to lock $1"
    return 1
}

# Args: file, then jq options and expression. The caller holds the lock.
_bridge_jq_replace() {
    local file="$1" tmp="$1.tmp.$$"
    shift
    jq "$@" "$file" > "$tmp" 2>/dev/null && mv "$tmp" "$file" && return 0
    rm -f "$tmp"
    return 1
}

# Args: jq options and expression. Fails when the ledger was not updated.
# Only the run that claimed the ledger may write to it.
bridge_atomic_ledger_update() {
    bridge_is_enabled || return 0
    [[ -n "$_BRIDGE_RUN_TOKEN" && -f "$_BRIDGE_LEDGER" ]] || return 1
    command -v jq &>/dev/null || return 1
    _bridge_lock "$_BRIDGE_LEDGER" || return 1

    local rc=0
    if [[ "$(jq -r '.run_token // empty' "$_BRIDGE_LEDGER" 2>/dev/null)" != "$_BRIDGE_RUN_TOKEN" ]] \
        || ! _bridge_jq_replace "$_BRIDGE_LEDGER" "$@"; then
        rc=1
    fi
    _octo_event_unlock "$_BRIDGE_LEDGER"
    return "$rc"
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Ledger initialization
# ═══════════════════════════════════════════════════════════════════════════════
# Start time of a process, to tell an owner from a later process with its PID.
# Linux ticks since boot do not move when the clock is adjusted, unlike ps.
_bridge_process_start() {
    local stat
    if { IFS= read -r stat < "/proc/$1/stat"; } 2>/dev/null; then
        # Field 22, counted after the command name, which may contain spaces.
        # shellcheck disable=SC2086
        set -- ${stat##*) }
        echo "${20:-}"
    else
        LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null || true
    fi
}

# Running means a live owner. An unreadable start time counts as a match.
_bridge_ledger_is_live() {
    local status pid recorded current
    [[ -f "$_BRIDGE_LEDGER" ]] || return 1
    status=$(jq -r '.status // "unknown"' "$_BRIDGE_LEDGER" 2>/dev/null) || return 1
    [[ "$status" == "running" ]] || return 1
    pid=$(jq -r '.owner_pid // empty' "$_BRIDGE_LEDGER" 2>/dev/null) || pid=""
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null || return 1
    recorded=$(jq -r '.owner_start // empty' "$_BRIDGE_LEDGER" 2>/dev/null) || recorded=""
    current=$(_bridge_process_start "$pid")
    [[ -z "$recorded" || -z "$current" || "$recorded" == "$current" ]]
}

bridge_init_ledger() {
    local workflow_name="${1:-embrace}"
    local task_group="${2:-$(date +%s)}"

    bridge_is_enabled || return 0
    command -v jq &>/dev/null || return 1

    mkdir -p "$_BRIDGE_DIR" || return 1
    _bridge_lock "$_BRIDGE_LEDGER" || return 1
    _octo_event_shell_pid
    local tmp rc=0 token="${_OCTO_EVENT_PID}-$(date +%s)-${RANDOM}${RANDOM}"

    # Nested team guard: refuse to init if a running workflow already exists
    if _bridge_ledger_is_live; then
        _octo_event_unlock "$_BRIDGE_LEDGER"
        log "WARN" "BRIDGE: Cannot create nested team — active workflow already running" 2>/dev/null || true
        return 1
    fi

    tmp="${_BRIDGE_LEDGER}.tmp.$$"
    if ! jq -n \
        --arg workflow "$workflow_name" \
        --arg group "$task_group" \
        --arg started "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --argjson pid "$_OCTO_EVENT_PID" \
        --arg owner_start "$(_bridge_process_start "$_OCTO_EVENT_PID")" \
        --arg token "$token" \
        '{
            workflow: $workflow,
            owner_pid: $pid,
            owner_start: $owner_start,
            run_token: $token,
            task_group: $group,
            started_at: $started,
            status: "running",
            current_phase: null,
            phases: {},
            tasks: {},
            gate_results: {},
            cross_provider_queue: [],
            memory: {
                warm_start: {},
                phase_summaries: {}
            }
        }' > "$tmp" || ! mv "$tmp" "$_BRIDGE_LEDGER"; then
        rm -f "$tmp"
        rc=1
    fi
    _octo_event_unlock "$_BRIDGE_LEDGER"
    [[ "$rc" -eq 0 ]] || return 1

    _BRIDGE_RUN_TOKEN="$token"
    log "INFO" "BRIDGE: Initialized task ledger for workflow=$workflow_name group=$task_group"
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Task registration and lifecycle
# ═══════════════════════════════════════════════════════════════════════════════
bridge_register_task() {
    local task_id="$1"
    local agent_type="$2"
    local phase="$3"
    local role="${4:-none}"
    local depends_on="${5:-}"  # comma-separated task IDs (empty = no dependencies)

    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg id "$task_id" \
        --arg agent "$agent_type" \
        --arg phase "$phase" \
        --arg role "$role" \
        --arg deps "$depends_on" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.tasks[$id] = {
            agent_type: $agent,
            phase: $phase,
            role: $role,
            status: "running",
            depends_on: ($deps | split(",") | map(select(. != ""))),
            registered_at: $ts,
            completed_at: null
        } | .phases[$phase].total_tasks = ((.phases[$phase].total_tasks // 0) + 1)'
}

# Check if all dependencies for a task are completed
# Returns 0 if unblocked, 1 if blocked
bridge_is_task_unblocked() {
    local task_id="$1"

    bridge_is_enabled || return 0
    [[ ! -f "$_BRIDGE_LEDGER" ]] && return 0
    command -v jq &>/dev/null || return 0

    local blocked
    blocked=$(jq -r --arg id "$task_id" '
        (.tasks[$id].depends_on // []) as $deps |
        if ($deps | length) == 0 then "no"
        else
            [.tasks | to_entries[] | select(.key as $k | $deps | index($k)) | select(.value.status != "completed")] |
            if length > 0 then "yes" else "no" end
        end
    ' "$_BRIDGE_LEDGER" 2>/dev/null)

    [[ "$blocked" != "yes" ]]
}

bridge_mark_task_complete() {
    local task_id="$1"
    local status="${2:-completed}"

    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg id "$task_id" \
        --arg status "$status" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.tasks[$id].status = $status |
         .tasks[$id].completed_at = $ts |
         .phases[.tasks[$id].phase].completed_tasks = ((.phases[.tasks[$id].phase].completed_tasks // 0) + 1)'
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Quality gate injection and evaluation
# ═══════════════════════════════════════════════════════════════════════════════
bridge_inject_gate_task() {
    local phase="$1"
    local gate_type="${2:-quality}"
    local threshold="${3:-0.75}"

    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg phase "$phase" \
        --arg type "$gate_type" \
        --argjson threshold "$threshold" \
        '.phases[$phase].gate = {
            type: $type,
            threshold: $threshold,
            status: "pending",
            result: null
        }'
}

bridge_evaluate_gate() {
    local phase="$1"

    bridge_is_enabled || return 0
    [[ ! -f "$_BRIDGE_LEDGER" ]] && return 1
    command -v jq &>/dev/null || return 1

    local gate_type threshold
    gate_type=$(jq -r ".phases.\"$phase\".gate.type // \"quality\"" "$_BRIDGE_LEDGER" 2>/dev/null)
    threshold=$(jq -r ".phases.\"$phase\".gate.threshold // 0.75" "$_BRIDGE_LEDGER" 2>/dev/null)

    # Count completed vs total tasks
    local total completed
    total=$(jq -r ".phases.\"$phase\".total_tasks // 0" "$_BRIDGE_LEDGER" 2>/dev/null)
    completed=$(jq -r ".phases.\"$phase\".completed_tasks // 0" "$_BRIDGE_LEDGER" 2>/dev/null)

    local completion_ratio="0"
    if [[ "$total" -gt 0 ]]; then
        completion_ratio=$(awk -v c="$completed" -v t="$total" 'BEGIN { printf "%.2f", c / t }')
    fi

    local passed="false"
    if awk -v r="$completion_ratio" -v t="$threshold" 'BEGIN { exit !(r >= t) }'; then
        passed="true"
    fi

    bridge_atomic_ledger_update \
        --arg phase "$phase" \
        --arg passed "$passed" \
        --arg ratio "$completion_ratio" \
        '.phases[$phase].gate.status = "evaluated" |
         .phases[$phase].gate.result = {passed: ($passed == "true"), completion_ratio: ($ratio | tonumber)}'

    [[ "$passed" == "true" ]]
}

_bridge_registry_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_bridge_registry_dir}/lib/provider-registry.sh" || { echo "bridge: failed to load provider-registry.sh" >&2; return 1 2>/dev/null || exit 1; }

bridge_generate_phase_summary() {
    local phase="$1"
    local synthesis_file="$2"

    bridge_is_enabled || return 0
    [[ ! -f "$synthesis_file" ]] && return 1

    # Extract first 2000 chars as summary
    local summary
    summary=$(head -c 2000 "$synthesis_file" 2>/dev/null || true)

    bridge_atomic_ledger_update \
        --arg phase "$phase" \
        --arg summary "$summary" \
        --arg file "$synthesis_file" \
        '.memory.phase_summaries[$phase] = {
            summary: $summary,
            synthesis_file: $file,
            generated_at: (now | todate)
        }'
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Ledger query utilities
# ═══════════════════════════════════════════════════════════════════════════════

bridge_get_workflow_status() {
    bridge_is_enabled || return 1
    [[ ! -f "$_BRIDGE_LEDGER" ]] && return 1
    command -v jq &>/dev/null || return 1

    jq -r '{
        workflow: .workflow,
        status: .status,
        current_phase: .current_phase,
        total_tasks: (.tasks | length),
        completed_tasks: ([.tasks | to_entries[] | select(.value.status == "completed")] | length),
        pending_cross_provider: ([.cross_provider_queue[] | select(.status == "pending")] | length)
    }' "$_BRIDGE_LEDGER" 2>/dev/null
}

bridge_update_current_phase() {
    local phase="$1"

    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg phase "$phase" \
        '.current_phase = $phase'
}

# Closes only the ledger this run initialized; fails when it was not closed.
bridge_mark_workflow_complete() {
    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg status "${1:-completed}" \
        '.status = $status | .completed_at = $ts'
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Agent ID storage for continuation/resume (v8.30)
# ═══════════════════════════════════════════════════════════════════════════════

# Store Claude Code's agentId for a given task_id.
# Called by the flow skill after Agent tool returns an agentId. IDs live outside
# the ledger: they outlast the run that owns it, and a late reply must not land
# in the next run's ledger. Kept for 30 days, as long as Claude Code keeps the
# transcripts they resume.
bridge_store_agent_id() {
    local task_id="$1"
    local agent_id="$2"
    local ids="${_BRIDGE_DIR}/agent-ids.json" rc=0

    bridge_is_enabled || return 0
    [[ -z "$task_id" || -z "$agent_id" ]] && return 1
    command -v jq &>/dev/null || return 1

    mkdir -p "$_BRIDGE_DIR" || return 1
    _bridge_lock "$ids" || return 1
    [[ -s "$ids" ]] || echo '{}' > "$ids"
    _bridge_jq_replace "$ids" --arg id "$task_id" --arg agent_id "$agent_id" \
        'with_entries(select(.value.stored_at > now - 2592000)) | .[$id] = {agent_id: $agent_id, stored_at: now}' || rc=1
    _octo_event_unlock "$ids"
    [[ "$rc" -eq 0 ]] || return 1

    log "DEBUG" "BRIDGE: Stored agent_id=$agent_id for task=$task_id"
}

# Retrieve stored agentId for a given task_id
# Returns the agent_id string or empty if not found. A run sets _BRIDGE_IDS_SINCE
# to its start time, which hides IDs stored by an earlier run with the same ID.
bridge_get_agent_id() {
    local task_id="$1"

    bridge_is_enabled || return 1
    command -v jq &>/dev/null || return 1

    local agent_id
    agent_id=$(jq -r --arg id "$task_id" --argjson since "${_BRIDGE_IDS_SINCE:-0}" \
        '.[$id] | select(.stored_at >= $since) | .agent_id // empty' "${_BRIDGE_DIR}/agent-ids.json" 2>/dev/null) || agent_id=""
    # Older versions stored IDs in their ledger, so never for the current run.
    [[ -n "$agent_id" || -n "${_BRIDGE_IDS_SINCE:-}" ]] \
        || agent_id=$(jq -r --arg id "$task_id" '.tasks[$id].agent_id // empty' "${_BRIDGE_DIR}/task-ledger.json" 2>/dev/null) || agent_id=""

    if [[ -n "$agent_id" ]]; then
        echo "$agent_id"
        return 0
    fi
    return 1
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Teammate shutdown protocol
# ═══════════════════════════════════════════════════════════════════════════════

# Mark a task as shutting down (state transition before actual CC shutdown)
# The actual shutdown is handled by CC's native SendMessage/Agent tooling
bridge_shutdown_teammate() {
    local task_id="$1"

    bridge_is_enabled || return 0

    bridge_atomic_ledger_update \
        --arg id "$task_id" \
        --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.tasks[$id].status = "shutting_down" | .tasks[$id].shutdown_requested_at = $ts'
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Native team discovery
# ═══════════════════════════════════════════════════════════════════════════════

# Read CC's official team config from ~/.claude/teams/ (CC v2.1.83+)
# Returns tab-separated: name\tagent_id\tagent_type per line
bridge_discover_native_team() {
    local teams_dir="$HOME/.claude/teams"
    [[ -d "$teams_dir" ]] || return 1
    command -v jq &>/dev/null || return 1

    # Find most recent team config
    local latest
    latest=$(ls -t "$teams_dir"/*/config.json 2>/dev/null | head -1)
    [[ -n "$latest" ]] || return 1

    jq -r '.members[]? | "\(.name)\t\(.agent_id)\t\(.agent_type)"' "$latest" 2>/dev/null
}

# ═══════════════════════════════════════════════════════════════════════════════
# BRIDGE: Cleanup
# ═══════════════════════════════════════════════════════════════════════════════
bridge_cleanup() {
    bridge_is_enabled || return 0

    # Warn about running tasks before cleanup
    if [[ -f "$_BRIDGE_LEDGER" ]] && command -v jq &>/dev/null; then
        local running
        running=$(jq '[.tasks | to_entries[] | select(.value.status == "running")] | length' "$_BRIDGE_LEDGER" 2>/dev/null || echo 0)
        if [[ "${running:-0}" -gt 0 ]]; then
            log "WARN" "BRIDGE: $running task(s) still running during cleanup" 2>/dev/null || true
        fi
    fi

    # Archive current ledger
    if [[ -f "$_BRIDGE_LEDGER" ]]; then
        local archive_dir="${_BRIDGE_DIR}/history"
        mkdir -p "$archive_dir"
        local ts
        ts=$(date +%Y%m%d-%H%M%S)
        cp "$_BRIDGE_LEDGER" "${archive_dir}/ledger-${ts}.json" 2>/dev/null || true
    fi
}
