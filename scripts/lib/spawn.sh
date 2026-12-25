#!/usr/bin/env bash
# spawn_agent — extracted from orchestrate.sh (v9.7.x)
# Agent spawning and lifecycle management

_octopus_spawn_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_octopus_spawn_lib_dir}/engineering-methods.sh"
source "${_octopus_spawn_lib_dir}/provider-failure.sh"
source "${_octopus_spawn_lib_dir}/pid-ledger.sh"
source "${_octopus_spawn_lib_dir}/agent-spec.sh" 2>/dev/null || true
source "${_octopus_spawn_lib_dir}/dispatch-plan.sh" 2>/dev/null || true
if ! type start_quota_watcher >/dev/null 2>&1; then
    source "${_octopus_spawn_lib_dir}/quota-watcher.sh" 2>/dev/null || true
fi
if ! type octopus_agent_teams_can_honor_timeout >/dev/null 2>&1; then
    source "${_octopus_spawn_lib_dir}/agent-sync.sh" 2>/dev/null || true
fi
if ! type run_contract_transition >/dev/null 2>&1; then
    source "${_octopus_spawn_lib_dir}/run-contract.sh" 2>/dev/null || true
fi
if ! type write_agent_result_prompt >/dev/null 2>&1; then
    source "${_octopus_spawn_lib_dir}/result-file.sh" 2>/dev/null || true
fi
if ! type octo_prompt_build_cache_aligned >/dev/null 2>&1; then
    source "${_octopus_spawn_lib_dir}/prompt-prefix.sh" 2>/dev/null || true
fi

quota_watcher_kill_spawn_children() {
    local spawn_pid="$1" worker_identity="${2:-}"
    if [[ -z "$worker_identity" ]]; then
        log "ERROR" "Quota cleanup refused: worker registration identity is missing" 2>/dev/null || true
        return 1
    fi
    # The timeout supervisor already owns its private groups. Deliver TERM by
    # native identity and let its handler finish, even if the provider leader
    # has been reaped or a global process snapshot cannot stabilize.
    if ! _octo_pid_python_run "${_octopus_spawn_lib_dir}/../helpers/process_control.py" \
        "$spawn_pid" --identity "$worker_identity" --supervisor-handoff >/dev/null; then
        log "ERROR" "Quota cleanup refused: owned descendants could not be verified" 2>/dev/null || true
        return 1
    fi
}

# Background execution contract helpers. Native Agent Teams dispatch and the
# supervised subprocess path share this lifecycle, so dispatch evidence can
# never be mistaken for a completed contribution.
octo_spawn_contract_seat_id() {
    local task_id="${1:-unknown}"
    task_id="$(printf '%s' "$task_id" | sed 's/[^A-Za-z0-9_.:-]/_/g')"
    printf 'spawn-%s\n' "$task_id"
}

octo_spawn_contract_plan() {
    local task_id="${1:-}" agent_type="${2:-unknown}" model="${3:-}"
    local effort="${4:-}" phase="${5:-unknown}" role="${6:-none}" seat_id
    local contract_provider contract_model
    local source_root source_sha="" source_dirty="not-a-git-worktree" worktree=""
    contract_provider="$(octo_agent_spec_contract_provider "$agent_type")" || return 74
    contract_model="$(octo_agent_spec_contract_model "$agent_type" "$model")" || return 74
    seat_id="$(octo_spawn_contract_seat_id "$task_id")"
    source_root="${OCTOPUS_PROJECT_DIR:-$PWD}"
    if [[ -n "${_OCTO_WAVE_GIT_SOURCE_ROOT:-}" && "${_OCTO_WAVE_GIT_SOURCE_ROOT}" == "$source_root" ]]; then
        worktree="${_OCTO_WAVE_GIT_WORKTREE:-}"
        source_sha="${_OCTO_WAVE_GIT_SHA:-}"
        case "${_OCTO_WAVE_GIT_DIRTY_STATE:-not-a-git-worktree}" in
            dirty)
                if [[ "${OCTOPUS_ALLOW_DIRTY_SOURCE:-0}" == "1" ]]; then
                    source_dirty="dirty-allowed"
                else
                    source_dirty="dirty-blocked"
                fi
                ;;
            clean) source_dirty="clean" ;;
            *) source_dirty="not-a-git-worktree" ;;
        esac
    else
        worktree="$(git -C "$source_root" rev-parse --show-toplevel 2>/dev/null || true)"
        if [[ -n "$worktree" ]]; then
            source_sha="$(git -C "$worktree" rev-parse HEAD 2>/dev/null || true)"
            if [[ -n "$(git -C "$worktree" status --porcelain 2>/dev/null)" ]]; then
                if [[ "${OCTOPUS_ALLOW_DIRTY_SOURCE:-0}" == "1" ]]; then
                    source_dirty="dirty-allowed"
                else
                    source_dirty="dirty-blocked"
                fi
            else
                source_dirty="clean"
            fi
        fi
    fi

    run_contract_transition "$seat_id" planned \
        "requested_provider=$contract_provider" "requested_model=$contract_model" \
        "requested_effort=$effort" "phase=$phase" "role=$role" \
        "isolation=background" "attempt_id=${seat_id}-attempt-1" \
        "checkpoint=$phase" "source_sha=$source_sha" \
        "source_dirty=$source_dirty" "worktree=$worktree" || return 74
}

octo_spawn_contract_resolve() {
    local seat_id="${1:-}" agent_type="${2:-unknown}" model="${3:-unresolved}"
    local effort="${4:-}" estimated_cost="${5:-}" contract_provider
    contract_provider="$(octo_agent_spec_contract_provider "$agent_type")" || return 74
    run_contract_transition "$seat_id" starting \
        "resolved_provider=$contract_provider" "resolved_model=$model" \
        "resolved_effort=$effort" "estimated_cost_usd=$estimated_cost" || return 74
}

octo_spawn_contract_authenticated() {
    run_contract_transition "${1:-}" authenticated
}

octo_spawn_contract_running() {
    local seat_id="${1:-}" output_file="${2:-}" pid="${3:-}" model="${4:-}"
    local effort="${5:-}" estimated_cost="${6:-}" pgid=""
    local -a transition_fields
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
        pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d '[:space:]' || true)"
    fi
    transition_fields=("output_file=$output_file" "pid=$pid" "pgid=$pgid")
    [[ -n "$model" ]] && transition_fields+=("resolved_model=$model")
    [[ -n "$effort" ]] && transition_fields+=("resolved_effort=$effort")
    [[ -n "$estimated_cost" ]] && transition_fields+=("estimated_cost_usd=$estimated_cost")
    run_contract_transition "$seat_id" running "${transition_fields[@]}"
}

octo_spawn_contract_begin() {
    local task_id="${1:-}" agent_type="${2:-unknown}" model="${3:-unresolved}"
    local effort="${4:-}" phase="${5:-unknown}" role="${6:-none}" seat_id
    seat_id="$(octo_spawn_contract_seat_id "$task_id")"
    octo_spawn_contract_plan "$task_id" "$agent_type" "$model" "$effort" "$phase" "$role" || return 74
    octo_spawn_contract_resolve "$seat_id" "$agent_type" "$model" "$effort" || return 74
    octo_spawn_contract_authenticated "$seat_id" || return 74
    octo_spawn_contract_running "$seat_id" || return 74
}

octo_spawn_contract_finish() {
    octo_run_contract_finish_background "$@"
}

# Capture the current Bash process ID without requiring BASHPID (Bash 4+).
# A directly executed child shell reports this shell as its PPID, including
# inside a background subshell where $$ remains pinned to the top-level Bash.
octo_capture_current_shell_pid() {
    OCTO_CAPTURED_SHELL_PID="${BASHPID:-}"
    [[ "$OCTO_CAPTURED_SHELL_PID" =~ ^[0-9]+$ ]] && return 0

    local pid_file
    pid_file="$(mktemp "${TMPDIR:-/tmp}/octo-current-pid.XXXXXX")" || return 1
    if ! /bin/sh -c 'printf "%s\n" "$PPID" > "$1"' _ "$pid_file" 2>/dev/null; then
        rm -f "$pid_file"
        return 1
    fi
    IFS= read -r OCTO_CAPTURED_SHELL_PID < "$pid_file" || true
    rm -f "$pid_file"
    [[ "$OCTO_CAPTURED_SHELL_PID" =~ ^[0-9]+$ ]]
}


# Emit agent lifecycle events to the Octopus JSONL event stream and, optionally,
# to an external observer hook. The event stream is the primary integration
# surface; OCTOPUS_AGENT_LIFECYCLE_HOOK is a best-effort bridge for local control
# planes that need an immediate callback without tailing OCTO_EVENT_LOG.
_octopus_agent_lifecycle_event() {
    local event="$1"
    local agent_type="$2"
    local task_id="$3"
    local role="${4:-}"
    local phase="${5:-}"
    local normalized_phase="${phase:-unknown}"
    local pid="${6:-}"
    local result_file="${7:-}"
    local exit_code="${8:-}"
    local status="${9:-}"

    local provider
    provider="$(octo_agent_spec_provider "$agent_type")"
    local event_name="agent.${event}"

    if declare -f octo_event_emit >/dev/null 2>&1; then
        octo_event_emit "$event_name" \
            provider="$provider" \
            provider_label_kind="legacy-alias" \
            executor_alias="$agent_type" \
            configured_provider="$(octo_provider_identity_from_agent_type "${agent_type:-${provider:-unknown}}")" \
            configured_model="$(get_agent_model "$agent_type" "$phase" "$role" 2>/dev/null || echo unresolved)" \
            runtime_provider="unknown" \
            runtime_model="unknown" \
            agent_type="$agent_type" \
            task_id="$task_id" \
            role="$role" \
            phase="$normalized_phase" \
            pid="$pid" \
            result_file="$result_file" \
            results_dir="${RESULTS_DIR:-}" \
            workspace_dir="${WORKSPACE_DIR:-}" \
            exit_code="$exit_code" \
            status="$status" \
            root_session_id="${CRABFLEET_ROOT_SESSION_ID:-${OCTOPUS_ROOT_SESSION_ID:-}}" \
            parent_session_id="${CRABFLEET_PARENT_SESSION_ID:-${OCTOPUS_PARENT_SESSION_ID:-}}" || true
    fi

    local hook="${OCTOPUS_AGENT_LIFECYCLE_HOOK:-}"
    [[ -n "$hook" && -x "$hook" ]] || return 0

    local hook_log="${OCTOPUS_AGENT_LIFECYCLE_HOOK_LOG:-/dev/null}"
    (
        export OCTOPUS_AGENT_HOOK_EVENT="$event"
        export OCTOPUS_AGENT_EVENT_NAME="$event_name"
        export OCTOPUS_AGENT_PROVIDER="$provider"
        export OCTOPUS_AGENT_TYPE="$agent_type"
        export OCTOPUS_AGENT_TASK_ID="$task_id"
        export OCTOPUS_AGENT_ROLE="$role"
        export OCTOPUS_AGENT_PHASE="$normalized_phase"
        export OCTOPUS_AGENT_PID="$pid"
        export OCTOPUS_AGENT_RESULT_FILE="$result_file"
        export OCTOPUS_AGENT_RESULTS_DIR="${RESULTS_DIR:-}"
        export OCTOPUS_AGENT_WORKSPACE_DIR="${WORKSPACE_DIR:-}"
        export OCTOPUS_AGENT_EXIT_CODE="$exit_code"
        export OCTOPUS_AGENT_STATUS="$status"
        export OCTOPUS_AGENT_ROOT_SESSION_ID="${CRABFLEET_ROOT_SESSION_ID:-${OCTOPUS_ROOT_SESSION_ID:-}}"
        export OCTOPUS_AGENT_PARENT_SESSION_ID="${CRABFLEET_PARENT_SESSION_ID:-${OCTOPUS_PARENT_SESSION_ID:-}}"
        local hook_timeout="${OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT:-3}"
        if [[ ! "$hook_timeout" =~ ^[0-9]+$ ]]; then
            hook_timeout=3
        else
            hook_timeout=$((10#$hook_timeout))
            [[ "$hook_timeout" -lt 1 ]] && hook_timeout=3
        fi
        if declare -f run_with_timeout >/dev/null 2>&1; then
            run_with_timeout "$hook_timeout" "$hook" "$event"
        elif command -v timeout >/dev/null 2>&1; then
            timeout "$hook_timeout" "$hook" "$event"
        else
            # Built-in timeout fallback: run the hook and an independent sleep
            # watchdog in parallel, then kill the hook group if the watchdog
            # finishes first. This avoids wall-clock deadlines (`SECONDS` can
            # jump with the host clock) and uses only Bash builtins plus the
            # already-required sleep command. See issues #511 and #837.
            #
            # `set -m` puts the backgrounded hook in its own process group
            # (Bash's job-control assigns pgid = pid of the group leader),
            # so `kill -SIG -- -pid` on teardown signals the hook AND any
            # children it forks — no pkill dependency required. See #827.
            set -m
            "$hook" "$event" &
            local _hook_pid=$!
            set +m
            sleep "$hook_timeout" &
            local _hook_watchdog_pid=$!
            while kill -0 "$_hook_pid" 2>/dev/null && kill -0 "$_hook_watchdog_pid" 2>/dev/null; do
                sleep 1
            done
            if kill -0 "$_hook_pid" 2>/dev/null; then
                kill -TERM -- "-$_hook_pid" 2>/dev/null || true
                kill -TERM "$_hook_pid" 2>/dev/null || true
                sleep 1
                kill -KILL -- "-$_hook_pid" 2>/dev/null || true
                kill -KILL "$_hook_pid" 2>/dev/null || true
            fi
            wait "$_hook_pid" 2>/dev/null || true
            kill "$_hook_watchdog_pid" 2>/dev/null || true
            wait "$_hook_watchdog_pid" 2>/dev/null || true
        fi
    ) >>"$hook_log" 2>&1 || true
}

# Default task_id for spawns that don't supply one (#661). An earlier version
# of this used ${BASHPID:-$$}: BASHPID needs bash 4+ (docs/CONTRIBUTING.md's
# floor is 3.2, e.g. macOS's system /bin/bash), and on the $$ fallback path
# two spawn_agent/spawn_agent_capture_pid calls backgrounded with `&` from
# the same shell still collided — $$ stays pinned to the top-level shell's
# PID across every subshell forked from it (bash(1)), confirmed failing in
# CI on macOS. mktemp's file creation is atomic at the OS/filesystem level —
# genuinely collision-free, not just low-probability — and needs no bash
# version at all, so use its generated suffix instead. The reservation file
# is deliberately kept (not rm'd): deleting it would free that exact name
# for reuse by a later mktemp call, turning the "genuinely unique" guarantee
# back into a probabilistic one. Reservations older than seven days can be
# deleted safely because the timestamp component makes their full IDs distinct
# from every current-day allocation.
# Falls back to the old PID/RANDOM combination only if mktemp itself is
# unavailable — that path is not a hard uniqueness guarantee, only a
# best-effort default for environments where mktemp can't run at all.
# Shared by spawn_agent() and spawn_agent_capture_pid() so both default
# paths — and their tests — stay in sync from one definition.
_octopus_prune_task_id_reservations() {
    local reservation_dir="$1" prune_day marker lock_dir
    prune_day=$(date +%Y%m%d 2>/dev/null || printf 'unknown')
    marker="${reservation_dir}/.pruned-${prune_day}"
    [[ -e "$marker" ]] && return 0
    lock_dir="${marker}.lock"
    if mkdir "$lock_dir" 2>/dev/null; then
        find "$reservation_dir" -type f -mtime +7 -delete 2>/dev/null || true
        : > "$marker"
        rmdir "$lock_dir" 2>/dev/null || true
    fi
}

_octopus_next_spawn_task_id() {
    local _reservation_dir="${WORKSPACE_DIR:-${HOME}/.claude-octopus}/.octo/task-ids"
    mkdir -p "$_reservation_dir" 2>/dev/null || true
    _octopus_prune_task_id_reservations "$_reservation_dir"
    local _tmp _uniq
    _tmp=$(mktemp "${_reservation_dir}/XXXXXX" 2>/dev/null) && _uniq="${_tmp##*/}"
    printf '%s-%s\n' "$(date +%s)" "${_uniq:-${BASHPID:-$$}${RANDOM}}"
}

write_agent_result_header() {
    local result_file="$1"
    local agent_type="$2"
    local model="$3"
    local task_id="$4"
    local role="${5:-none}"
    local phase="${6:-none}"
    local dispatch="${7:-legacy}"

    {
        if [[ "$dispatch" == "agent-teams" ]]; then
            echo "# Agent: $agent_type (via Agent Teams)"
        else
            echo "# Agent: $agent_type"
        fi
        echo "# Executor alias: $agent_type"
        echo "# Configured provider: $(octo_provider_identity_from_agent_type "$agent_type")"
        echo "# Configured model: ${model:-unresolved}"
        echo "# Task ID: $task_id"
        echo "# Role: ${role:-none}"
        echo "# Phase: ${phase:-none}"
    } > "$result_file"
}

# Tangle coding is unbounded by default and supervised by observable progress.
# Users can still opt into a fixed wall-clock budget with OCTOPUS_TANGLE_TIMEOUT
# or an explicit CLI --timeout value.
octopus_tangle_stall_window() {
    local role="${1:-implementer}"
    local configured="${OCTOPUS_TANGLE_STALL_WINDOW:-}"
    if [[ -z "$configured" ]]; then
        if [[ "$role" == "implementer-heavy" ]]; then
            configured=1500
        else
            configured=900
        fi
    fi
    if ! [[ "$configured" =~ ^[1-9][0-9]*$ ]]; then
        log "ERROR" "OCTOPUS_TANGLE_STALL_WINDOW='$configured' must be a positive integer for supervised Tangle coding"
        return 2
    fi
    printf '%s\n' "$configured"
}

octopus_tangle_stall_poll_secs() {
    local configured="${OCTOPUS_TANGLE_STALL_POLL_SECS:-30}"
    if ! [[ "$configured" =~ ^[1-9][0-9]*$ ]]; then
        log "ERROR" "OCTOPUS_TANGLE_STALL_POLL_SECS='$configured' must be a positive integer"
        return 2
    fi
    printf '%s\n' "$configured"
}

octopus_effective_agent_timeout() {
    local configured_timeout="${1:-0}"
    local phase="${2:-}"
    local role="${3:-}"

    if [[ "$phase" == "tangle" && ( "$role" == "implementer" || "$role" == "implementer-heavy" ) ]]; then
        if [[ -n "${OCTOPUS_TANGLE_TIMEOUT+x}" ]]; then
            local tangle_timeout_raw="${OCTOPUS_TANGLE_TIMEOUT}" tangle_timeout
            if ! tangle_timeout="$(_octo_timeout_normalize_seconds "$tangle_timeout_raw")"; then
                log "ERROR" "OCTOPUS_TANGLE_TIMEOUT='$tangle_timeout_raw' must be a non-negative integer"
                return 2
            fi
            configured_timeout="$tangle_timeout"
        elif [[ "${OCTOPUS_TIMEOUT_EXPLICIT:-0}" != "1" ]]; then
            configured_timeout=0
        fi
    elif [[ "$phase" == "probe" ]] && declare -F octopus_sync_timeout_override >/dev/null 2>&1; then
        # Probe seats take run_agent_sync's precedence: OCTOPUS_AGENT_TIMEOUT,
        # then the captured --timeout, then TIMEOUT. Nothing copies the
        # variable into TIMEOUT, so a seat stopped at the 600s default while
        # its timeout message said to set the variable that was already set.
        # Probe's progress watchdog reads this value too. Other async
        # workflows still wait for their seats against TIMEOUT.
        local probe_timeout_raw probe_timeout
        if probe_timeout_raw="$(octopus_sync_timeout_override "$configured_timeout" "$phase")"; then
            if ! probe_timeout="$(_octo_timeout_normalize_seconds "$probe_timeout_raw")"; then
                log "ERROR" "Probe timeout '$probe_timeout_raw' must be a non-negative integer of at most 1073741823 seconds"
                return 2
            fi
            configured_timeout="$probe_timeout"
        fi
    fi

    printf '%s\n' "$configured_timeout"
}

# Print the positive number of seconds left before a fixed deadline. Returning
# nonzero at/after the deadline prevents callers from accidentally translating
# an expired budget to run_with_timeout's special unlimited value (0).
octopus_timeout_remaining() {
    local deadline="$1"
    local now="${2:-$(date +%s)}"

    [[ "$deadline" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ ]] || return 1
    [[ "$deadline" -gt "$now" ]] || return 1
    printf '%s\n' "$((deadline - now))"
}

# Tangle providers are untrusted workers. This is a write-integrity boundary,
# not a confidentiality or network sandbox. The worker retains read-only access
# to host paths needed by provider runtimes and authentication. Coding gets a
# writable repository bind, while reasoning gets a read-only bind; both leave
# Git metadata and the parent-owned result channel outside the writable mount.
# There is deliberately no fallback to an unconfined provider when the host
# cannot create this boundary.
octopus_tangle_execution_boundary_probe() {
    case "$(uname -s 2>/dev/null || true)" in
        Linux)
            command -v bwrap >/dev/null 2>&1 || return 1
            bwrap --die-with-parent --new-session \
                --ro-bind / / --tmpfs /tmp --proc /proc --dev /dev -- true \
                >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

octopus_tangle_write_completion_marker() {
    local marker_task_id="$1" marker_exit="${2:-0}"
    local done_dir="${WORKSPACE_DIR:-${HOME}/.claude-octopus}/.octo/agents"
    local done_tmp="${done_dir}/${marker_task_id}.done.tmp.$$"
    local done_file="${done_dir}/${marker_task_id}.done"
    if ! mkdir -p "$done_dir" 2>/dev/null \
        || ! { printf '%s\n' "$marker_exit" > "$done_tmp" && mv -f "$done_tmp" "$done_file"; } 2>/dev/null; then
        log WARN "Failed to write completion marker for $marker_task_id (exit=$marker_exit)"
        rm -f "$done_tmp" 2>/dev/null || true
        return 1
    fi
    return 0
}

octopus_tangle_boundary_paths_are_disjoint() {
    local physical_worktree="$1"
    local physical_results="$2"

    [[ -n "$physical_worktree" && -n "$physical_results" ]] || return 1
    [[ "$physical_worktree" != "/" && "$physical_results" != "/" ]] || return 1

    # Keep the authority channel outside the writable mount. A nested
    # read-only bind is not enough: the worker could rename the mount's
    # parent or exploit an alternate path to the same authority directory.
    case "$physical_results/" in
        "$physical_worktree/"*) return 1 ;;
    esac
    case "$physical_worktree/" in
        "$physical_results/"*) return 1 ;;
    esac
    return 0
}

octopus_tangle_execution_boundary_required() {
    [[ "${phase:-}" == "tangle" ]] || return 1
    [[ "${OCTOPUS_TANGLE_EXECUTION_BOUNDARY:-false}" == "true" || \
       "${OCTOPUS_TANGLE_WRITE_SCOPE_MODE:-strict}" == "adaptive" ]]
}

# Print the directories a codex provider writes to while it runs, one per line:
# CODEX_HOME (its state databases, session files and auth refresh, which the
# in-process app server opens at startup) and the TMPDIR that codex's
# config.toml sets for the commands it runs, where codex's own bubblewrap
# sandbox keeps its mount-registry lock. Without that setting codex uses the
# boundary's private /tmp. Reading the setting needs Python 3.11+ (tomllib);
# without it a TMPDIR setting in config.toml refuses dispatch with an error.
# A config without that setting can still print CODEX_HOME safely.
octopus_tangle_codex_state_dirs() {
    local codex_home physical_default_home
    if [[ -n "${CODEX_HOME:-}" ]]; then
        codex_home="$CODEX_HOME"
    else
        [[ -n "${HOME:-}" ]] || return 125
        physical_default_home=$(cd "$HOME" 2>/dev/null && pwd -P) || return 125
        codex_home="$physical_default_home/.codex"
    fi
    local config_toml config_tmpdir="" read_status=0
    case "$codex_home" in
        *[$'\001'-$'\037'$'\177']*)
            log ERROR "Tangle boundary refused: CODEX_HOME contains control delimiters"
            return 125
            ;;
    esac
    printf '%s\n' "$codex_home"
    config_toml="$codex_home/config.toml"
    [[ -f "$config_toml" ]] || return 0
    if command -v python3 >/dev/null 2>&1; then
        config_tmpdir=$(python3 -I -c 'import sys
try:
    import tomllib
except ImportError:
    sys.exit(3)
with open(sys.argv[1], "rb") as handle:
    config = tomllib.load(handle)
policy = config.get("shell_environment_policy")
values = policy.get("set") if isinstance(policy, dict) else None
tmpdir = values.get("TMPDIR") if isinstance(values, dict) else None
if tmpdir is not None and (not isinstance(tmpdir, str) or not tmpdir.startswith("/") or any(ord(c) < 32 or ord(c) == 127 for c in tmpdir)):
    sys.exit(4)
print(tmpdir if isinstance(tmpdir, str) else "")' "$config_toml" 2>/dev/null) || read_status=$?
    else
        read_status=3
    fi
    if [[ "$read_status" -eq 3 ]]; then
        # Stay quiet when the file cannot set TMPDIR at all.
        if grep -c 'TMPDIR' "$config_toml" >/dev/null 2>&1; then
            log ERROR "Tangle boundary refused: cannot inspect configured TMPDIR without Python 3.11+ (tomllib)"
            return 125
        fi
        return 0
    fi
    [[ "$read_status" -eq 0 ]] || return 125
    if [[ "$config_tmpdir" == /* ]]; then
        printf '%s\n' "$config_tmpdir"
    fi
    return 0
}

# Refuse configuration with another writable backing path before starting the
# worker. Metadata-only traversal follows extension links and stops cycles.
octopus_tangle_codex_config_is_safe() {
    python3 -I - "$1" "$2" <<'PYTHON'
import os
import stat
import sys
home, worktree = sys.argv[1:]
auth = os.path.join(home, "auth.json")
root_info = os.stat(home)
visited = {(root_info.st_dev, root_info.st_ino)}
remaining = 100000
def inspect(path, depth=0):
    global remaining
    remaining -= 1
    if remaining < 0 or depth > 64:
        raise ValueError("configuration backing metadata exceeds inspection bounds")
    path = os.path.realpath(path, strict=True)
    if path == worktree or path.startswith(worktree + os.sep) or path == auth:
        raise ValueError("configuration has a writable backing path")
    info = os.stat(path)
    if stat.S_ISREG(info.st_mode):
        if info.st_nlink != 1:
            raise ValueError("configuration file has multiple hard links")
    elif stat.S_ISDIR(info.st_mode):
        identity = (info.st_dev, info.st_ino)
        if identity in visited:
            return
        visited.add(identity)
        for entry in os.scandir(path):
            inspect(entry.path, depth + 1)
    else:
        raise ValueError("configuration entry is not a regular file or directory")
try:
    for entry in os.scandir(home):
        if entry.name != "auth.json":
            inspect(entry.path)
except (OSError, ValueError, RecursionError):
    sys.exit(1)
PYTHON
}

# Project trusted settings read-only and keep executable/runtime caches private.
# File auth refresh writes in place in Codex 0.160.0; only an existing regular
# auth.json gets a writable file mount. No writable parent permits replacement.
# https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/login/src/auth/storage.rs
# SQLite's supported environment override avoids adding flags to provider argv.
# https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/state/src/lib.rs
octopus_tangle_project_codex_home() {
    local codex_home="$1" entry name runtime_dir listing_complete=false
    local -a codex_entries=()
    # Spawn disables globbing. Enumerate privately so caller options and
    # GLOBIGNORE cannot hide entries or change after this helper returns.
    while IFS= read -r -d '' entry; do
        if [[ -z "$entry" ]]; then
            listing_complete=true
            break
        fi
        codex_entries+=("$entry")
    done < <(
        set +f || exit 1
        unset GLOBIGNORE || exit 1
        shopt -s dotglob nullglob || exit 1
        shopt -u failglob || exit 1
        for entry in "$codex_home"/*; do
            printf '%s\0' "$entry" || exit 1
        done
        # Absolute entry paths are nonempty. This final empty frame proves
        # enumeration completed; EOF alone must not grant a partial projection.
        printf '\0'
    )
    [[ "$listing_complete" == true ]] || return 125
    boundary_cmd+=(--tmpfs "$codex_home")
    for entry in ${codex_entries[@]+"${codex_entries[@]}"}; do
        [[ -e "$entry" || -L "$entry" ]] || continue
        name="${entry##*/}"
        case "$name" in
            tmp|.tmp|thread-writer-locks|sessions|archived_sessions|log|shell_snapshots|installation_id) continue ;;
        esac
        if [[ "$name" == auth.json && -f "$entry" && ! -L "$entry" && \
              "$(stat -c %h -- "$entry" 2>/dev/null)" == 1 ]]; then
            boundary_cmd+=(--bind "$entry" "$entry")
        else
            boundary_cmd+=(--ro-bind "$entry" "$entry")
        fi
    done
    # `thread-writer-locks` holds Codex's cross-process thread coordination lock
    # (.coordination.lock, opened read/write before a thread starts) and `.tmp` its
    # plugin-sync lock (.tmp/plugins.sync.lock). Left read-only, `codex exec`
    # fails with "thread-store internal error: Read-only file system" before any API
    # call (checked on Codex 0.155.1, 0.160.0 and 0.161.0). Both are private tmpfs
    # like the other runtime directories, so nothing persists or reaches the host.
    for runtime_dir in tmp .tmp thread-writer-locks sessions archived_sessions log shell_snapshots; do
        boundary_cmd+=(--tmpfs "$codex_home/$runtime_dir")
    done
    # Codex 0.160 opens its installation ID read/write even at initialization.
    # https://github.com/openai/codex/blob/rust-v0.160.0/codex-rs/core/src/installation_id.rs
    boundary_cmd+=(--symlink "$codex_home/tmp/installation_id" "$codex_home/installation_id")
    boundary_cmd+=(--setenv CODEX_SQLITE_HOME "$codex_home/tmp/sqlite"
                   --remount-ro "$codex_home")
}

# Print the physical Git directory and common directory of a worktree, one per
# line. A linked worktree keeps both outside itself, below the main
# repository's .git, where only the read-only root protects them. Prints
# nothing for a directory outside any repository, and fails when the worktree
# has Git metadata that cannot be resolved.
octopus_tangle_worktree_git_dirs() {
    local worktree="$1" git_dir common_dir env_name
    local -a clean_env=()
    # Resolve the worktree's own metadata, not a GIT_DIR the caller inherited.
    while IFS= read -r env_name; do
        [[ -n "$env_name" ]] && clean_env+=(-u "$env_name")
    done < <(git rev-parse --local-env-vars 2>/dev/null)
    if ! git_dir=$(env ${clean_env[@]+"${clean_env[@]}"} git -C "$worktree" rev-parse --absolute-git-dir 2>/dev/null) || \
       ! common_dir=$(env ${clean_env[@]+"${clean_env[@]}"} git -C "$worktree" rev-parse --git-common-dir 2>/dev/null); then
        # Outside any repository there is no Git metadata to protect.
        [[ -e "$worktree/.git" ]] && return 1
        return 0
    fi
    # --git-common-dir can be relative to the worktree.
    git_dir=$(cd "$worktree" 2>/dev/null && cd "$git_dir" 2>/dev/null && pwd -P) || return 1
    common_dir=$(cd "$worktree" 2>/dev/null && cd "$common_dir" 2>/dev/null && pwd -P) || return 1
    printf '%s\n%s\n' "$git_dir" "$common_dir"
}

# Codex runtime writes use private tmpfs directories. Existing configuration and
# extension inputs remain readable through read-only mounts, and the projected
# CODEX_HOME root cannot create or replace entries. Only existing single-link
# regular auth.json permits in-place refresh. The raw canonical path and overlap
# guards also prevent a configured TMPDIR from reopening protected inputs.
# Appends safe Codex state mounts to the caller-local boundary_cmd array.
# Bash dynamic scope keeps mount ordering in one array without namerefs, which
# are unavailable in the supported Bash 3.2 shell.
octopus_tangle_bind_codex_state_dirs() {
    local physical_worktree="$1" physical_results="$2"
    local codex_dir physical_codex_dir physical_home
    local git_dirs git_path refusal codex_dirs git_dirs_known=true state_dir_index=0 accepted_codex_home=""
    physical_home=$(cd "${HOME:-/}" 2>/dev/null && pwd -P) || physical_home="/"
    git_dirs=$(octopus_tangle_worktree_git_dirs "$physical_worktree") || git_dirs_known=false
    codex_dirs=$(octopus_tangle_codex_state_dirs) || return 125
    while IFS= read -r codex_dir; do
        state_dir_index=$((state_dir_index + 1))
        [[ -n "$codex_dir" ]] || continue
        physical_codex_dir=""
        if [[ -d "$codex_dir" ]]; then
            physical_codex_dir=$(cd "$codex_dir" 2>/dev/null && pwd -P) || physical_codex_dir=""
        fi
        if [[ "$physical_codex_dir" == /tmp ]]; then
            if [[ "$state_dir_index" -eq 1 ]]; then
                log ERROR "Tangle boundary refused: CODEX_HOME cannot be the private /tmp root"
                return 125
            fi
            continue
        fi
        refusal=""
        if [[ ! -e "$codex_dir" ]]; then
            refusal="it does not exist, and codex cannot create it inside the boundary"
        elif [[ -z "$physical_codex_dir" ]]; then
            refusal="it is not a directory"
        elif [[ "$state_dir_index" -eq 1 && "$codex_dir" != "$physical_codex_dir" && "$codex_dir" != "$physical_codex_dir/" ]]; then
            refusal="CODEX_HOME must use its canonical absolute directory path (one trailing slash is allowed)"
        elif [[ "$physical_codex_dir" == "/" || "$physical_home/" == "$physical_codex_dir/"* ]]; then
            refusal="it holds HOME"
        elif [[ "$state_dir_index" -gt 1 && "$codex_dir" != "$physical_codex_dir" && "$codex_dir" != "$physical_codex_dir/" ]]; then
            refusal="configured TMPDIR must use its canonical absolute directory path"
        elif [[ "$state_dir_index" -gt 1 && -n "$accepted_codex_home" && \
                "$physical_codex_dir/" == "$accepted_codex_home/tmp/"* ]]; then
            # This subtree is already private. Never replace a protected entry
            # with a later writable mount, even when config names it as TMPDIR.
            continue
        elif [[ "$state_dir_index" -gt 1 && \
                ( "$physical_codex_dir/" == "$physical_home/"* || \
                  ( -n "$accepted_codex_home" && \
                    ( "$accepted_codex_home/" == "$physical_codex_dir/"* || \
                      "$physical_codex_dir/" == "$accepted_codex_home/"* ) ) ) ]]; then
            refusal="configured TMPDIR overlaps HOME or the protected CODEX_HOME projection"
        elif ! octopus_tangle_boundary_paths_are_disjoint "$physical_worktree" "$physical_codex_dir"; then
            refusal="it overlaps the worktree"
        elif ! octopus_tangle_boundary_paths_are_disjoint "$physical_results" "$physical_codex_dir"; then
            refusal="it overlaps the result channel"
        elif [[ "$git_dirs_known" != "true" ]]; then
            refusal="the worktree's Git metadata cannot be resolved"
        else
            while IFS= read -r git_path; do
                if [[ -n "$git_path" ]] && \
                   ! octopus_tangle_boundary_paths_are_disjoint "$git_path" "$physical_codex_dir"; then
                    refusal="it overlaps the Git metadata in $git_path"
                    break
                fi
            done <<< "$git_dirs"
        fi
        if [[ -n "$refusal" ]]; then
            log ERROR "Tangle boundary refused: unsafe Codex state path: $refusal"
            return 125
        fi
        if [[ "$state_dir_index" -eq 1 ]]; then
            if ! octopus_tangle_codex_config_is_safe "$physical_codex_dir" "$physical_worktree"; then
                log ERROR "Tangle boundary refused: Codex configuration has unsafe backing paths or cannot be inspected"
                return 125
            fi
            octopus_tangle_project_codex_home "$physical_codex_dir" || return 125
            accepted_codex_home="$physical_codex_dir"
        else
            # Temporary files never persist executable code or config edits
            # through aliases to the host's original TMPDIR backing tree.
            boundary_cmd+=(--tmpfs "$physical_codex_dir")
        fi
    done <<< "$codex_dirs"
}

octopus_tangle_bind_pnpm_store_dirs() {
    local physical_worktree="$1" physical_results="$2" store real_root config layout devices
    [[ -f "$physical_worktree/pnpm-lock.yaml" ]] || return 0
    command -v pnpm >/dev/null 2>&1 || return 0
    [[ -z "${npm_config_store_dir:-}${NPM_CONFIG_STORE_DIR:-}${pnpm_config_store_dir:-}${PNPM_CONFIG_STORE_DIR:-}" ]] || return 0
    [[ -z "${npm_config_userconfig:-}${NPM_CONFIG_USERCONFIG:-}${pnpm_config_userconfig:-}${PNPM_CONFIG_USERCONFIG:-}" ]] || return 0
    [[ -z "${npm_config_globalconfig:-}${NPM_CONFIG_GLOBALCONFIG:-}${pnpm_config_globalconfig:-}${PNPM_CONFIG_GLOBALCONFIG:-}" ]] || return 0
    [[ -z "${npm_config_prefix:-}${NPM_CONFIG_PREFIX:-}${pnpm_config_prefix:-}${PNPM_CONFIG_PREFIX:-}${PREFIX:-}${DESTDIR:-}" ]] || return 0

    # pnpm 10 can read npm's global config relative to either the selected
    # Node path or its real executable. Never run Node or pnpm to inspect it.
    local node_path resolved_node node_prefix resolved_prefix
    node_path="$(type -P node)" && [[ "$node_path" == /*/* ]] || return 0
    resolved_node="$(command -p readlink -f "$node_path" 2>/dev/null)" && [[ "$resolved_node" == /*/* ]] || return 0
    node_prefix="${node_path%/*}"; node_prefix="${node_prefix%/*}"
    resolved_prefix="${resolved_node%/*}"; resolved_prefix="${resolved_prefix%/*}"
    for config in "$physical_worktree/.npmrc" "$physical_worktree/pnpm-workspace.yaml" \
        "${HOME:-}/.npmrc" /etc/npmrc "$node_prefix/etc/npmrc" "$resolved_prefix/etc/npmrc" \
        "$node_prefix/lib/node_modules/npm/npmrc" "$resolved_prefix/lib/node_modules/npm/npmrc" \
        /usr/share/nodejs/npm/npmrc \
        "${XDG_CONFIG_HOME:-${HOME:-}/.config}/pnpm/rc" \
        "${XDG_CONFIG_HOME:-${HOME:-}/.config}/pnpm/config.yaml"; do
        [[ "$config" == /* && ! -L "$config" ]] || return 0
        [[ -e "$config" ]] || continue
        [[ -f "$config" && -r "$config" ]] || return 0
        # A redirect or config dependency makes the effective store uncertain.
        if command -p grep -Eiq "^[[:space:]]*[\"']?(store-dir|storeDir|globalconfig|npm-globalconfig|userconfig|prefix|config-dependencies|configDependencies)[\"']?[[:space:]]*[:=]" -- "$config"; then
            return 0
        elif [[ "$?" -ne 1 ]]; then
            return 0
        fi
    done

    # Derive pnpm 10's standard Linux store without executing pnpm or its
    # configuration hooks in the launcher.
    if [[ -n "${PNPM_HOME:-}" ]]; then
        store="${PNPM_HOME%/}/store"
    elif [[ -n "${XDG_DATA_HOME:-}" ]]; then
        store="${XDG_DATA_HOME%/}/pnpm/store"
    elif [[ -n "${HOME:-}" ]]; then
        store="${HOME%/}/.local/share/pnpm/store"
    else
        return 0
    fi
    [[ "$store" == /* ]] || return 0
    real_root="$(cd "$store" 2>/dev/null && pwd -P)" || return 0
    [[ "$real_root" == "$store" ]] || return 0
    case "$real_root" in /|/tmp|/tmp/*) return 0 ;; esac
    octopus_tangle_boundary_paths_are_disjoint "$physical_worktree" "$real_root" || return 0
    octopus_tangle_boundary_paths_are_disjoint "$physical_results" "$real_root" || return 0
    # pnpm may select a filesystem-local store when the home store is on
    # another device. Leave store selection alone in that case.
    devices="$(command -p stat -c %d -- "$physical_worktree" "$real_root" 2>/dev/null ||
        command -p stat -f %d -- "$physical_worktree" "$real_root" 2>/dev/null)" || return 0
    [[ "${devices%%$'\n'*}" == "${devices#*$'\n'}" && "$devices" == *$'\n'* ]] || return 0
    layout="$real_root/v10"
    [[ -d "$layout" && ! -L "$layout" ]] || return 0
    [[ -d "$layout/projects" && ! -L "$layout/projects" ]] || return 0
    [[ -d "$layout/tmp" && ! -L "$layout/tmp" ]] || return 0
    # Bubblewrap makes the usual hardlink probe fail. Keep pnpm on the
    # same cache whose writable bookkeeping directories we overlay.
    boundary_cmd+=(--tmpfs "$layout/projects" --tmpfs "$layout/tmp")
    local provider_at=0 env_option assignment_at prompt_at
    if [[ "${cmd_array[0]:-}" == env ]]; then
        # Provider routing may prepend one or more `-u NAME` options.
        env_option=1
        while [[ "${cmd_array[env_option]:-}" == -u ]]; do
            env_option=$((env_option + 2))
        done
        provider_at="$env_option"
        if [[ "${cmd_array[env_option]:-}" == -i ]]; then
            assignment_at=$((env_option + 1))
            cmd_array=("${cmd_array[@]:0:assignment_at}" "npm_config_store_dir=$real_root"
                       "${cmd_array[@]:assignment_at}")
            provider_at="$assignment_at"
        else
            boundary_cmd+=(--setenv npm_config_store_dir "$real_root")
        fi
        while [[ "${cmd_array[provider_at]:-}" == *=* ]]; do
            provider_at=$((provider_at + 1))
        done
    else
        boundary_cmd+=(--setenv npm_config_store_dir "$real_root")
    fi

    # Keep the Codex inner sandbox enabled. Its workspace-write policy needs
    # the two outer tmpfs directories as additional roots for pnpm bookkeeping.
    if [[ "${cmd_array[provider_at]:-}" == */scripts/helpers/codex-run.sh ]]; then
        provider_at=$((provider_at + 1))
    fi
    prompt_at=$((${#cmd_array[@]} - 1))
    if [[ "${cmd_array[provider_at]:-}" == codex && "${cmd_array[provider_at+1]:-}" == exec &&
          "$prompt_at" -ge $((provider_at + 4)) &&
          "${cmd_array[prompt_at-2]}" == --sandbox && "${cmd_array[prompt_at-1]}" == workspace-write &&
          "${cmd_array[prompt_at]}" == - ]]; then
        cmd_array=("${cmd_array[@]:0:prompt_at}" --add-dir "$layout/projects" --add-dir "$layout/tmp" -)
    fi
}

octopus_tangle_apply_execution_boundary() {
    # Adaptive scope expansion is never allowed to rely on the caller's
    # opt-in flag. Enforce the boundary at the provider dispatch point too,
    # because this function is also callable outside tangle_develop().
    octopus_tangle_execution_boundary_required || return 0

    local worktree="${OCTOPUS_TANGLE_WORKTREE:-${PROJECT_ROOT:-$PWD}}"
    local physical_worktree results_dir physical_results git_metadata
    physical_worktree=$(cd "$worktree" 2>/dev/null && pwd -P) || {
        log ERROR "Tangle boundary refused: worktree cannot be resolved"
        return 125
    }
    [[ -d "$physical_worktree" && "$physical_worktree" != "/" && ! -L "$worktree" ]] || {
        log ERROR "Tangle boundary refused: unsafe worktree path"
        return 125
    }
    octopus_tangle_execution_boundary_probe || {
        case "$(uname -s 2>/dev/null || true)" in
            Darwin) log ERROR "Tangle boundary refused: bounded Tangle execution is unsupported on macOS; use a Linux host with bubblewrap" ;;
            Linux) log ERROR "Tangle boundary refused: bwrap is unavailable or user namespaces are disabled" ;;
            *) log ERROR "Tangle boundary refused: bounded Tangle execution is unsupported on this host platform" ;;
        esac
        return 125
    }
    # Publish the boundary state only after the capability probe succeeds.
    # A rejected adaptive dispatch must not leave a stale success flag in the
    # caller's environment.
    if [[ "${OCTOPUS_TANGLE_WRITE_SCOPE_MODE:-strict}" == "adaptive" ]]; then
        export OCTOPUS_TANGLE_EXECUTION_BOUNDARY=true
    fi

    local -a boundary_cmd
    # Keep the host root read-only so provider executables and credentials
    # remain available. This boundary prevents writes outside the selected
    # worktree and, for codex, private runtime directories and auth refresh; it does
    # not hide readable host files or block network access.
    # Mount the isolated /tmp before re-binding a worktree that may itself live
    # below /tmp. Reversing these mounts hides the worktree behind the tmpfs and
    # makes the boundary depend on mount-order quirks.
    boundary_cmd=(
        bwrap --die-with-parent --new-session
        --ro-bind / /
        --tmpfs /tmp --proc /proc --dev /dev
    )
    if [[ "${role:-}" == "implementer" ]]; then
        boundary_cmd+=(--bind "$physical_worktree" "$physical_worktree")
    else
        boundary_cmd+=(--ro-bind "$physical_worktree" "$physical_worktree")
    fi

    git_metadata="$physical_worktree/.git"
    if [[ -e "$git_metadata" ]]; then
        [[ ! -L "$git_metadata" ]] || {
            log ERROR "Tangle boundary refused: Git metadata is a symlink"
            return 125
        }
        boundary_cmd+=(--ro-bind "$git_metadata" "$git_metadata")
    fi

    results_dir="${OCTOPUS_TANGLE_RESULTS_DIR:-${RESULTS_DIR:-}}"
    if [[ -z "$results_dir" ]]; then
        log ERROR "Tangle boundary refused: parent-owned result channel is unset"
        return 125
    fi
    if [[ -n "$results_dir" ]]; then
        [[ -d "$results_dir" && ! -L "$results_dir" ]] || {
            log ERROR "Tangle boundary refused: result channel is not a real directory"
            return 125
        }
        # Reject the lexical path before resolving it as well. This closes the
        # case where a worker-controlled symlink inside the worktree points to
        # an otherwise unrelated directory that the parent later trusts.
        local results_path="$results_dir"
        if [[ "$results_path" != /* ]]; then
            results_path="$(pwd -P)/$results_path"
        fi
        case "$results_path" in
            "$physical_worktree"|"$physical_worktree"/*)
                log ERROR "Tangle boundary refused: result channel path traverses the writable worktree"
                return 125
                ;;
        esac
        physical_results=$(cd "$results_dir" 2>/dev/null && pwd -P) || {
            log ERROR "Tangle boundary refused: parent-owned result channel cannot be resolved"
            return 125
        }
        if ! octopus_tangle_boundary_paths_are_disjoint "$physical_worktree" "$physical_results"; then
            log ERROR "Tangle boundary refused: parent-owned results overlap the writable worktree"
            return 125
        fi
        # Seal the result channel explicitly even when it is on a mount that
        # is not covered by the root read-only bind. Provider stdout/stderr
        # still reaches the parent through already-open descriptors; the
        # provider cannot forge result artifacts by pathname.
        boundary_cmd+=(--ro-bind "$physical_results" "$physical_results")
    fi

    if [[ "${role:-}" == "implementer" ]]; then
        octopus_tangle_bind_pnpm_store_dirs "$physical_worktree" "$physical_results"
    fi

    case "${agent_type:-}" in
        codex|codex-*|codex:*)
            octopus_tangle_bind_codex_state_dirs "$physical_worktree" "$physical_results" || return $?
            ;;
    esac

    boundary_cmd+=(--)
    cmd_array=("${boundary_cmd[@]}" "${cmd_array[@]}")
}

# Resolve the agent's role and start it through its configured execution path.
# Arguments: agent type, prompt, optional task ID, role, phase, and fork flag.
# Direct refinement spawns use the underlying task type for roles and rules.
# Subprocess launches print their PID after worker registration; dry runs only
# log the proposed command. Rejected launches return a nonzero status.
spawn_agent() {
    local agent_type="$1"
    if [[ "$agent_type" == "claude-opus-fast" ]]; then
        agent_type="claude-opus"
        log "WARN" "Legacy claude-opus-fast executor normalized to supported standard Claude dispatch"
    fi
    local prompt="$2"
    local task_id="${3:-$(_octopus_next_spawn_task_id)}"
    local agent_slug
    agent_slug="$(octo_agent_spec_slug "$agent_type")"
    local role="${4:-}"         # Optional role override
    local phase="${5:-}"        # Optional phase context
    local use_fork="${6:-false}" # Optional fork context (v2.1.12+)
    local contract_task_id="${7:-$task_id}" # Retry identity for the execution contract only
    local report_prelaunch_refusal="${8:-false}" # Internal PID capture protocol

    # v7.25.0: Debug logging
    log "DEBUG" "spawn_agent: agent=$agent_type, task_id=$task_id, role=${role:-auto}, phase=${phase:-none}, fork=$use_fork"
    log "DEBUG" "spawn_agent: prompt_length=${#prompt} chars"

    # Fork context support (v2.1.12+)
    if [[ "$use_fork" == "true" ]] && [[ "$SUPPORTS_FORK_CONTEXT" == "true" ]]; then
        log "INFO" "Spawning $agent_type in fork context for isolation"

        # Create fork marker for tracking
        local fork_marker="${WORKSPACE_DIR}/forks/${task_id}.fork"
        mkdir -p "$(dirname "$fork_marker")"
        echo "$agent_type|$phase" > "$fork_marker"

        # Note: Actual fork context execution happens in Claude Code context
        # This marker allows orchestrate.sh to track fork-based agents
    elif [[ "$use_fork" == "true" ]] && [[ "$SUPPORTS_FORK_CONTEXT" != "true" ]]; then
        log "WARN" "Fork context requested but not supported, using standard execution"
        use_fork="false"
    fi

    # v8.34.0: Propagate Octopus env vars to worktree agents (G8)
    if [[ "$SUPPORTS_WORKTREE_HOOKS" == "true" ]]; then
        log "DEBUG" "Worktree hooks available — Octopus env vars will propagate via WorktreeCreate"
    fi

    # Native refinement is an auto handoff. Direct spawns still need the
    # underlying coding/design/etc. type for persona and task-type rules.
    local task_type role_task_type
    task_type=$(classify_task "$prompt")
    role_task_type="$task_type"
    if [[ "$task_type" == native-refine ]]; then
        role_task_type=$(classify_task "$prompt" --skip-refine)
    fi

    # Determine role if not provided
    if [[ -z "$role" ]]; then
        role=$(get_role_for_context "$agent_type" "$role_task_type" "$phase")
    fi

    # v8.19.0: Check routing rules for role override. A consultative advisor
    # seat keeps its role, and its prompt gets no curated agent persona or
    # skill context: the launcher's prompt is the seat's whole contract.
    local routed_role="" curated_routing="${SUPPORTS_AGENT_TYPE_ROUTING:-false}"
    if [[ "$role" == advisor ]]; then
        curated_routing=false
    else
        routed_role=$(match_routing_rule "$task_type" "$prompt" "$role_task_type" 2>/dev/null) || true
    fi
    if [[ -n "$routed_role" ]]; then
        log DEBUG "Routing rules override: $role -> $routed_role"
        role="$routed_role"
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        # Validate and render the real command without consuming stateful
        # routing decisions such as the run's one Fable escalation seat.
        local preview_cmd
        if ! preview_cmd=$(OCTOPUS_DISPATCH_PREVIEW=true \
            get_agent_command "$agent_type" "${phase:-}" "${role:-}" "${#prompt}"); then
            log ERROR "Unknown agent type: $agent_type"
            log INFO "Available agents: $AVAILABLE_AGENTS"
            return 1
        fi
        log INFO "[DRY-RUN] Would execute: $preview_cmd with role=${role:-none}"
        if [[ "$agent_type" == opencode* ]]; then
            log INFO "[DRY-RUN] OpenCode server mode and bounded Tangle availability are unchecked."
        fi
        return 0
    fi

    local _contract_seat_id
    _contract_seat_id="$(octo_spawn_contract_seat_id "$contract_task_id")"
    if ! octo_spawn_contract_plan "$contract_task_id" "$agent_type" \
        "${OCTOPUS_REQUESTED_MODEL:-}" "${OCTOPUS_REQUESTED_EFFORT:-}" \
        "${phase:-unknown}" "${role:-none}"; then
        log ERROR "Unable to persist planned execution contract for background task $task_id"
        return 74
    fi

    # v8.19.0: Check for checkpoint (crash-recovery)
    local checkpoint_ctx=""
    local checkpoint_data=""
    if [[ "${OCTOPUS_TANGLE_REUSE_CHECKPOINT:-true}" == true ]]; then
        checkpoint_data=$(load_agent_checkpoint "$task_id" 2>/dev/null) || true
    fi
    if [[ -n "$checkpoint_data" ]]; then
        local partial_output
        if command -v jq &>/dev/null; then
            partial_output=$(echo "$checkpoint_data" | jq -r '.partial_output // ""' 2>/dev/null)
        else
            partial_output=$(echo "$checkpoint_data" | grep -o '"partial_output":"[^"]*"' | sed 's/"partial_output":"//;s/"$//')
        fi
        if [[ -n "$partial_output" ]]; then
            checkpoint_ctx="${partial_output:0:1500}"
            log INFO "Loaded checkpoint for task $task_id (${#checkpoint_ctx} chars)"
        fi
    fi

    # v8.34.0: Fast bash — skip login shell in spawned agents (G9)
    if [[ "$SUPPORTS_FAST_BASH" == "true" ]]; then
        export CLAUDE_BASH_NO_LOGIN=true
    fi

    # v8.53.0: Pre-compute curated_name before apply_persona so readonly flag is available
    local curated_name_early=""
    if [[ "$curated_routing" == "true" ]]; then
        curated_name_early=$(select_curated_agent "$prompt" "$phase") || true
    fi

    # ═══════════════════════════════════════════════════════════════════════════
    # Cache-aligned prompt structure: stable prefix first, variable suffix last
    # This enables Claude's cached-token discount on repeated prefix content
    #
    # STABLE PREFIX (identical across calls for same agent/role, strictly BEFORE **Task:**):
    #   1. Engineering methods (prepended at top of prefix via octo_with_engineering_methods)
    #   2. Persona pack override (if any) + Tool policy + Persona definition
    #   3. Agent skill context (deterministic per agent type)
    #   4. Earned project skills (stable within a project session, session-stable nonce)
    #   5. Search spiral guard (static text, researcher role only)
    #
    # VARIABLE TASK & SUFFIX (changes per call):
    #   6. **Task:** $prompt
    #   7. Checkpoint context (crash-recovery, ephemeral)
    #   8. Memory context (session-specific warm start)
    #   9. Provider history (per-provider learning, changes each run)
    #  10. Heuristic context (past-run file patterns)
    # ═══════════════════════════════════════════════════════════════════════════

    # ── STABLE PREFIX ─────────────────────────────────────────────────────────
    local _static_prefix_extra=""
    local -a _static_prefix_sections=()

    # v8.2.0: Load agent skill context if available (STABLE — deterministic per agent type)
    # Reuse curated_name_early instead of re-invoking select_curated_agent.
    # NOTE: enforce_context_budget() moved AFTER all injections (v8.10.0 Issue #25)
    if [[ "$curated_routing" == "true" && -n "$curated_name_early" ]]; then
        local skill_context
        skill_context=$(build_skill_context "$curated_name_early")
        if [[ -n "$skill_context" ]]; then
            # v9.15: Skill context in stable prefix strictly before **Task:** for prompt cache alignment
            _static_prefix_sections+=("## Agent Skill Context=${skill_context}")
            log "DEBUG" "Injected skill context for agent: $curated_name_early"
        fi
    fi

    # v8.18.0: Inject earned skills context (STABLE — changes rarely within a project)
    local earned_skills_ctx
    earned_skills_ctx=$(load_earned_skills 2>/dev/null)
    if [[ -n "$earned_skills_ctx" ]]; then
        # Truncate to 1500 chars
        if [[ ${#earned_skills_ctx} -gt 1500 ]]; then
            earned_skills_ctx="${earned_skills_ctx:0:1500}..."
        fi
        # v8.41.0: Wrap file-sourced earned skills in session-stable anti-injection nonce
        if declare -f octo_ensure_earned_skills_nonce >/dev/null 2>&1; then
            octo_ensure_earned_skills_nonce >/dev/null
        fi
        earned_skills_ctx=$(sanitize_external_content "$earned_skills_ctx" "earned-skills")
        _static_prefix_sections+=("## Earned Project Skills=${earned_skills_ctx}")
        log "DEBUG" "Injected earned skills context (${#earned_skills_ctx} chars)"
    fi

    # v9.3.0: Search spiral guard for researcher role (STABLE — static boilerplate)
    if [[ "$role" == "researcher" ]]; then
        local _spiral_guard="IMPORTANT: If you find yourself searching or grepping more than 3 times in a row without reading files or writing analysis, STOP searching. Consolidate what you've found so far and write your analysis. More searching rarely improves the output — synthesis does."
        _static_prefix_sections+=("## Search Guidelines=${_spiral_guard}")
    fi

    if [[ ${#_static_prefix_sections[@]} -gt 0 ]]; then
        _static_prefix_extra="$(octo_prompt_sort_sections "${_static_prefix_sections[@]}")"
    fi

    # Build static prefix via apply_persona with empty task so static prefix and
    # dynamic task stay strictly separated without fragile marker re-detection.
    local _static_prefix
    _static_prefix=$(apply_persona "$role" "" "false" "${curated_name_early:-}" "$_static_prefix_extra")
    _static_prefix="$(octo_prompt_strip_trailing_task_marker "$_static_prefix")"

    # v8.21.0: Check for persona pack override
    if [[ "$role" != advisor ]] && type get_persona_override_content &>/dev/null 2>&1 && [[ "${OCTOPUS_PERSONA_PACKS:-auto}" != "off" ]]; then
        local pack_persona
        pack_persona=$(get_persona_override_content "${curated_name_early:-$agent_type}" 2>/dev/null)
        if [[ -n "$pack_persona" ]]; then
            if [[ -n "$_static_prefix" ]]; then
                _static_prefix="${pack_persona}

---

${_static_prefix}"
            else
                _static_prefix="${pack_persona}"
            fi
            log "INFO" "Applied persona pack override for: $agent_type"
        fi
    fi

    # ── VARIABLE SUFFIX ───────────────────────────────────────────────────────
    # Everything below changes per invocation (timestamps, session state, etc.)
    local -a _dynamic_suffix_sections=()

    # v8.19.0: Inject checkpoint context if available (VARIABLE — ephemeral crash-recovery)
    if [[ -n "$checkpoint_ctx" ]]; then
        _dynamic_suffix_sections+=("## Previous Attempt Context (crash-recovery)=${checkpoint_ctx}")
    fi

    # v8.2.0: Log enhanced agent fields + v8.5: Inject memory context (VARIABLE)
    # Reuse curated_name_early instead of calling select_curated_agent a 3rd time.
    if [[ "$curated_routing" == "true" && -n "$curated_name_early" ]]; then
        local curated_name="$curated_name_early"
        # v8.6.0: Export persona name for domain-specific gate scripts
        export OCTOPUS_AGENT_PERSONA="${curated_name}"

        local agent_mem agent_perm
        agent_mem=$(get_agent_memory "$curated_name")
        agent_perm=$(get_agent_permission_mode "$curated_name")
        log "DEBUG" "Agent fields: memory=$agent_mem, permissionMode=$agent_perm"

        # v8.5: Cross-memory warm start - inject memory context into prompt
        # v8.26: Skip when native auto-memory handles project/user scope (v2.1.59+)
        local _skip_mem=false
        if [[ "$SUPPORTS_NATIVE_AUTO_MEMORY" == "true" && "$agent_mem" != "local" && "$agent_mem" != "none" ]]; then
            _skip_mem=true
            log "DEBUG" "Skipping Octopus memory injection for $curated_name (scope=$agent_mem, native auto-memory active)"
        fi
        if [[ "$_skip_mem" != "true" && -n "$agent_mem" && "$agent_mem" != "none" ]]; then
            local memory_context
            memory_context=$(build_memory_context "$agent_mem")
            if [[ -n "$memory_context" ]]; then
                # v8.41.0: Wrap file-sourced memory in anti-injection nonce
                memory_context=$(sanitize_external_content "$memory_context" "memory")
                _dynamic_suffix_sections+=("## Previous Context (from ${agent_mem} memory)=${memory_context}")
                log "INFO" "Injected ${agent_mem} memory context (${#memory_context} chars) for agent: $curated_name"
            fi
        fi
    fi

    # v8.18.0: Inject per-provider history context (VARIABLE — changes each run)
    local provider_ctx
    provider_ctx=$(build_provider_context "$agent_type")
    if [[ -n "$provider_ctx" ]]; then
        # v8.41.0: Wrap file-sourced provider history in anti-injection nonce
        provider_ctx=$(sanitize_external_content "$provider_ctx" "provider-history")
        _dynamic_suffix_sections+=("_raw=${provider_ctx}")
        log "DEBUG" "Injected provider history context (${#provider_ctx} chars) for $agent_type"
    fi

    # v9.3.0: Inject heuristic context from past successful runs (VARIABLE)
    if [[ "${OCTOPUS_HEURISTIC_LEARNING:-on}" != "off" ]] && type build_heuristic_context &>/dev/null 2>&1; then
        local heuristic_ctx
        heuristic_ctx=$(build_heuristic_context "$prompt" 2>/dev/null) || true
        if [[ -n "$heuristic_ctx" ]]; then
            heuristic_ctx=$(sanitize_external_content "$heuristic_ctx" "heuristics")
            _dynamic_suffix_sections+=("## File Heuristics=${heuristic_ctx}")
            log "DEBUG" "Injected heuristic context (${#heuristic_ctx} chars)"
        fi
    fi

    # Build final cache-aligned prompt explicitly from static prefix and dynamic task/context:
    # - Never injects static AVAILABLE_AGENTS list as live provider availability.
    # - Omits session ID from external provider prompts unless OCTOPUS_PROMPT_INCLUDE_SESSION_ID=true.
    local _spawn_ts _spawn_sess="" _spawn_run
    _spawn_ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)"
    if [[ "${OCTOPUS_PROMPT_INCLUDE_SESSION_ID:-false}" == "true" ]]; then
        _spawn_sess="${OCTOPUS_SESSION_ID:-${CLAUDE_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}}"
    fi
    _spawn_run="${OCTOPUS_RUN_ID:-}"
    local -a _prompt_build_args=()
    [[ -n "$_static_prefix" ]] && _prompt_build_args+=(--prefix "$_static_prefix")
    [[ -n "$prompt" ]] && _prompt_build_args+=(--task "$prompt")
    [[ -n "$_spawn_ts" ]] && _prompt_build_args+=(--timestamp "$_spawn_ts")
    [[ -n "$_spawn_sess" ]] && _prompt_build_args+=(--session-id "$_spawn_sess")
    [[ -n "$_spawn_run" ]] && _prompt_build_args+=(--run-id "$_spawn_run")
    local _dyn_sec
    for _dyn_sec in ${_dynamic_suffix_sections[@]+"${_dynamic_suffix_sections[@]}"}; do
        [[ -n "$_dyn_sec" ]] && _prompt_build_args+=(--dynamic-section "$_dyn_sec")
    done
    local enhanced_prompt
    enhanced_prompt="$(octo_prompt_build_cache_aligned ${_prompt_build_args[@]+"${_prompt_build_args[@]}"})"

    if ! enhanced_prompt=$(octo_with_engineering_methods "${phase:-}" "$enhanced_prompt"); then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "method-reference-unavailable" 1 "" >/dev/null 2>&1 || true
        return 1
    fi

    # v8.10.0/v9.37.0: Enforce context budget AFTER all injections and after
    # the Codex subagent preamble. Previously the Codex preamble was appended in
    # the subprocess after budgeting, so Codex prompts could still exceed limits.
    if [[ "$agent_type" == codex* && "$agent_type" != "codex-review" ]]; then
        enhanced_prompt="${CODEX_SUBAGENT_PREAMBLE}${enhanced_prompt}"
    fi
    local tokens_in _budget_original_chars _budget_final_chars _budget_compression
    _budget_original_chars=${#enhanced_prompt}
    tokens_in=$(( _budget_original_chars / 4 ))
    enhanced_prompt=$(enforce_context_budget "$enhanced_prompt" "${role:-}" "$agent_type" "${phase:-}" "$_contract_seat_id")
    local _budget_rc=$?
    if [[ $_budget_rc -ne 0 ]]; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Prompt exceeded context budget" "$_budget_rc" "" >/dev/null 2>&1 || true
        type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" 0 "Prompt exceeded context budget" 0 "" "${role:-}" "$_contract_seat_id" || true
        return "$_budget_rc"
    fi
    _budget_final_chars=${#enhanced_prompt}
    _budget_compression=none
    [[ "$_budget_final_chars" -lt "$_budget_original_chars" ]] && _budget_compression=applied

    if declare -f octo_routing_policy >/dev/null 2>&1 &&
       [[ "$(octo_routing_policy 2>/dev/null || printf '%s' off)" == "eval" ]] &&
       declare -f octo_route_task_class >/dev/null 2>&1; then
        local OCTOPUS_TASK_CLASS
        # Classify the assigned task, not the method menu's unrelated keywords.
        OCTOPUS_TASK_CLASS="$(octo_route_task_class "$prompt" "${role:-}" "${phase:-}")"
        export OCTOPUS_TASK_CLASS
    fi

    # Auto-route claude-opus to fast mode when appropriate.
    # Current Opus fast is 2x standard ($10/$50 vs $5/$25 per MTok); legacy 4.6
    # fast remains 6x standard.
    # Only used for interactive single-shot tasks, never for multi-phase workflows
    if [[ "$agent_type" == "claude-opus" ]] && [[ "$SUPPORTS_FAST_OPUS" == "true" ]]; then
        local opus_tier
        opus_tier=$(get_agent_config "${curated_agent:-}" "tier" 2>/dev/null) || opus_tier="premium"
        local session_autonomy
        session_autonomy=$(jq -r '.autonomy // "supervised"' "${HOME}/.claude-octopus/session.json" 2>/dev/null) || session_autonomy="supervised"
        local opus_mode
        opus_mode=$(select_opus_mode "$phase" "$opus_tier" "$session_autonomy")
        if [[ "$opus_mode" == "fast" ]]; then
            log "INFO" "Opus Fast was selected for this context; using supported standard subprocess dispatch"
            log_opus_fast_pricing_warning "$phase" "${role:-}"
        fi
    fi

    # v9.13: Circuit breaker check — skip provider if circuit is open
    local provider_prefix
    provider_prefix="$(octo_agent_spec_provider "$agent_type")"  # codex-standard → codex; provider:model → provider
    if type is_provider_available &>/dev/null && ! is_provider_available "$provider_prefix"; then
        log "WARN" "Circuit open for $provider_prefix — skipping $agent_type (use fallback)"
        record_outcome "$provider_prefix" "$agent_type" "skipped" "${phase:-unknown}" "circuit_open" "0" 2>/dev/null || true
        if ! octo_spawn_contract_finish "$_contract_seat_id" skipped "" "" \
            "Provider circuit is open" 1 "" >/dev/null 2>&1; then
            log ERROR "Unable to persist skipped execution contract for background task $task_id"
        elif [[ "$report_prelaunch_refusal" == true ]]; then
            printf '%s\n' 'octopus: refused before worker launch'
        fi
        return 1
    fi

    # Terminal auth errors do not open the transient circuit breaker. Honor
    # the watcher's shared marker on direct spawns as well as workflow routes.
    local quota_provider
    quota_provider="$(octo_provider_canonical "$provider_prefix" 2>/dev/null || printf '%s' "$provider_prefix")"
    if declare -f octo_quota_is_dead >/dev/null 2>&1 && octo_quota_is_dead "$quota_provider"; then
        local skip_kind="quota_dead" skip_reason="Provider is quota or auth dead"
        if declare -f octo_quota_failed_this_run >/dev/null 2>&1 && octo_quota_failed_this_run "$quota_provider"; then
            skip_kind="health-failed"
            skip_reason="Provider failed this run's smoke test"
        fi
        log "WARN" "$skip_reason: $quota_provider; skipping $agent_type"
        record_outcome "$provider_prefix" "$agent_type" "skipped" "${phase:-unknown}" "$skip_kind" "0" 2>/dev/null || true
        if ! octo_spawn_contract_finish "$_contract_seat_id" skipped "" "" \
            "$skip_reason" 1 "" >/dev/null 2>&1; then
            log ERROR "Unable to persist skipped execution contract for background task $task_id"
        elif [[ "$report_prelaunch_refusal" == true ]]; then
            printf '%s\n' 'octopus: refused before worker launch'
        fi
        return 1
    fi

    # oco-aek: provider selected for dispatch (circuit closed). Opt-in event.
    declare -f octo_event_emit >/dev/null 2>&1 && octo_event_emit "provider.selected" provider="$provider_prefix" provider_label_kind="legacy-alias" executor_alias="$agent_type" configured_provider="$(octo_provider_identity_from_agent_type "${agent_type:-unknown}")" configured_model="$(get_agent_model "$agent_type" "${phase:-}" "${role:-}" 2>/dev/null || echo unresolved)" runtime_provider="unknown" runtime_model="unknown" agent_type="$agent_type" role="${role:-none}" phase="${phase:-unknown}" || true

    local model
    if ! model=$(get_agent_model "$agent_type" "${phase:-}" "${role:-}"); then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Model resolution failed" 1 "" >/dev/null 2>&1 || true
        return 1
    fi

    # Resolve one effective wall-clock budget before selecting a persistence
    # path. The degraded synchronous fallback must enforce the same phase floor
    # as the normal subprocess, while TIMEOUT=0 remains unlimited.
    local _eff_timeout
    if ! _eff_timeout=$(octopus_effective_agent_timeout "${TIMEOUT:-0}" "$phase" "$role"); then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Invalid timeout supervision configuration" 2 "" >/dev/null 2>&1 || true
        return 2
    fi

    # shellcheck disable=SC2034
    local log_file="${LOGS_DIR}/${agent_slug}-${task_id}.log"
    local result_file="${RESULTS_DIR}/${agent_slug}-${task_id}.md"

    # v8.52: Warn if spawning Claude agent on enterprise without subagent model fix (CC < v2.1.73)
    # Prior to v2.1.73, model: opus/sonnet/haiku in agent frontmatter was silently downgraded on Bedrock/Vertex/Foundry
    # v8.56: CC v2.1.74+ also accepts full model IDs (claude-opus-4-6) in agent model: field
    if [[ "$agent_type" == "claude"* ]] && [[ "$OCTOPUS_BACKEND" != "api" ]] && [[ "$SUPPORTS_SUBAGENT_MODEL_FIX" != "true" ]]; then
        log "WARN" "Enterprise backend ($OCTOPUS_BACKEND) + CC < v2.1.73: agent model frontmatter may be silently downgraded. Upgrade to CC v2.1.73+ to fix."
    elif [[ "$SUPPORTS_FULL_MODEL_IDS" == "true" ]]; then
        log "DEBUG" "CC v2.1.74+: full model IDs (e.g. claude-opus-4-6) supported in agent frontmatter"
    fi

    # v8.57: CC v2.1.76+ preserves partial results when background agents are killed
    # Multi-agentic workflows (/octo:research, /octo:parallel) can safely time out agents
    if [[ "$SUPPORTS_BG_PARTIAL_RESULTS" == "true" ]]; then
        log "DEBUG" "CC v2.1.76+: background agent partial results preserved on kill"
    fi

    log INFO "Spawning $agent_type agent (task: $task_id, role: ${role:-none})"
    log DEBUG "Phase: ${phase:-none}, Role: ${role:-none}"

    # v8.35.0: Adaptive reasoning effort per phase
    # get_effort_level() maps phase+complexity to low/medium/high effort
    # Only active when SUPPORTS_OPUS_MEDIUM_EFFORT=true (Claude Code v2.1.68+)
    local effort_level=""
    if [[ "$SUPPORTS_OPUS_MEDIUM_EFFORT" == "true" ]]; then
        effort_level=$(get_effort_level "${phase:-unknown}")
        if [[ -n "$effort_level" ]]; then
            export OCTOPUS_EFFORT_LEVEL="$effort_level"
            log "DEBUG" "Effort level: $effort_level (phase=${phase:-unknown})"
            # v8.40.0: Display effort level in agent spawn output when supported
            if [[ "$SUPPORTS_EFFORT_CALLOUT" == "true" ]]; then
                # v8.48.0: Use v2.1.72 effort symbols when available
                local effort_symbol=""
                if [[ "$SUPPORTS_EFFORT_REDESIGN" == "true" ]]; then
                    case "$effort_level" in
                        low) effort_symbol="○" ;;
                        medium) effort_symbol="◐" ;;
                        high) effort_symbol="●" ;;
                    esac
                    log "USER" "  Effort: ${effort_symbol} ${effort_level}"
                else
                    log "USER" "  Effort: $effort_level"
                fi
            fi
        fi
    fi

    local _estimated_cost="0.000000"
    if type estimate_agent_call_cost >/dev/null 2>&1; then
        _estimated_cost=$(estimate_agent_call_cost "$agent_type" "$model" "$enhanced_prompt" "${role:-none}")
    fi
    if ! octo_spawn_contract_resolve "$_contract_seat_id" "$agent_type" "$model" \
        "${effort_level:-${OCTOPUS_RESOLVED_EFFORT:-${OCTOPUS_REQUESTED_EFFORT:-}}}" \
        "$_estimated_cost"; then
        log ERROR "Unable to persist resolved execution contract for background task $task_id"
        return 74
    fi

    local _provider_for_health="" _dispatch_workdir="$PWD"
    case "$agent_type" in
        codex*) _provider_for_health="codex" ;;
        gemini*|agy*|antigravity) _provider_for_health="agy" ;;
        anthropic-api*) _provider_for_health="anthropic-api" ;;
        claude-sdk*) _provider_for_health="claude-sdk" ;;
        claude*) _provider_for_health="claude" ;;
        openrouter*) _provider_for_health="openrouter" ;;
        opencode*)
            _provider_for_health="opencode"
            _dispatch_workdir="${PROJECT_ROOT:-$PWD}"
            ;;
        perplexity*) _provider_for_health="perplexity" ;;
        cursor-agent*) _provider_for_health="cursor-agent" ;;
        kimi*) _provider_for_health="kimi" ;;
    esac
    if [[ -n "$_provider_for_health" ]] && declare -F check_provider_health >/dev/null 2>&1; then
        local _health_diag _health_rc=0
        _health_diag=$(cd "$_dispatch_workdir" && check_provider_health "$_provider_for_health" "$model" 2>&1) || _health_rc=$?
        if [[ "$_health_rc" -ne 0 ]]; then
            local _health_recorded=true
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Provider unavailable: $_health_diag" "$_health_rc" "" >/dev/null 2>&1 || _health_recorded=false
            log WARN "Provider '$_provider_for_health' health check failed: $_health_diag"
            if [[ "$report_prelaunch_refusal" == true ]]; then
                if [[ "$_health_recorded" != true ]]; then
                    log ERROR "Unable to persist failed health check for background task $task_id"
                    return 74
                fi
                printf '%s\n' 'octopus: refused before worker launch'
                return 1
            fi
            return "$_health_rc"
        fi
    fi

    if ! octo_spawn_contract_authenticated "$_contract_seat_id"; then
        log ERROR "Unable to persist authenticated execution contract for background task $task_id"
        return 74
    fi
    if [[ "${OCTOPUS_PERSISTENCE_AVAILABLE:-true}" == "false" ]]; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Persistence unavailable" 74 "" >/dev/null 2>&1 || true
        log ERROR "Persistence unavailable; refusing untracked background dispatch for $agent_type"
        return 74
    fi

    # Command construction occurs only after health and persistence pass because
    # an eligible Fable command atomically claims the run's premium seat.
    local cmd _prompt_bytes
    if ! _prompt_bytes=$(octo_prompt_byte_length "$enhanced_prompt"); then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Prompt byte measurement failed" 1 "" >/dev/null 2>&1 || true
        return 1
    fi
    # OpenCode's version-dependent server flags must describe the executable
    # the worker will find after cd, including relative PATH entries and shims.
    local OCTO_RESOLVED_COMMAND="" OCTO_COMMAND_DIAGNOSTIC="" _command_rc=0 _command_reason
    octo_resolve_agent_command "$_dispatch_workdir" "$agent_type" "${phase:-}" "${role:-}" "$_prompt_bytes" || _command_rc=$?
    if [[ "$_command_rc" -ne 0 ]]; then
        _command_reason="Provider command unavailable"
        if [[ "$_command_rc" -eq 125 ]]; then
            _command_reason="${OCTO_COMMAND_DIAGNOSTIC:-Provider command refused}"
            log WARN "Provider command refused for $agent_type"
        else
            log ERROR "Unknown agent type: $agent_type"
            log INFO "Available agents: $AVAILABLE_AGENTS"
        fi
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "$_command_reason" "$_command_rc" "" >/dev/null 2>&1 || true
        return "$_command_rc"
    fi
    cmd="$OCTO_RESOLVED_COMMAND"
    if declare -f octo_dispatch_command_model >/dev/null 2>&1; then
        model="$(octo_dispatch_command_model "$cmd" "$model")"
        # Dispatch can switch to another model, which has its own price.
        if type estimate_agent_call_cost >/dev/null 2>&1; then
            _estimated_cost=$(estimate_agent_call_cost "$agent_type" "$model" "$enhanced_prompt" "${role:-none}")
        fi
    fi
    if ! validate_agent_command "$cmd"; then
        log ERROR "Invalid agent command returned: $cmd"
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Provider command failed validation" 1 "" >/dev/null 2>&1 || true
        return 1
    fi
    if [[ "$agent_type" == cursor-agent* ]] && ! cursor_agent_is_available; then
        log ERROR "Cursor Agent is not available or authenticated"
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Cursor Agent is unavailable or unauthenticated" 1 "" >/dev/null 2>&1 || true
        return 1
    fi
    local dispatch_plan dispatch_argv_json _plan_deadline=0 _plan_append_empty_prompt=false
    if [[ "$_eff_timeout" =~ ^[0-9]+$ && "$_eff_timeout" -gt 0 ]]; then
        _plan_deadline=$(( $(date +%s) + _eff_timeout ))
    fi
    case "$agent_type" in
        cursor-agent*|copilot*|qwen*) _plan_append_empty_prompt=true ;;
    esac
    if ! build_provider_env "$agent_type" "$model" "${role:-}"; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Provider environment construction failed" 74 "" >/dev/null 2>&1 || true
        return 74
    fi
    octo_dispatch_plan_bind_model_env "$agent_type" "$model"
    local _plan_failure=""
    if ! dispatch_argv_json="$(octo_dispatch_command_argv_json "$cmd")"; then
        _plan_failure="argv serialization"
    elif ! dispatch_plan="$(octo_dispatch_plan_create "$agent_type" "${phase:-}" "${role:-}" \
        "$dispatch_argv_json" "$model" "$_plan_deadline" "$_prompt_bytes" "$_plan_append_empty_prompt")"; then
        _plan_failure="construction"
    elif ! octo_dispatch_plan_load_argv "$dispatch_plan"; then
        _plan_failure="argv loading"
    elif ! octo_dispatch_plan_record "$dispatch_plan"; then
        _plan_failure="persistence"
    fi
    if [[ -n "$_plan_failure" ]]; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Dispatch plan $_plan_failure failed" 74 "" >/dev/null 2>&1 || true
        return 74
    fi
    log DEBUG "Command: $cmd"
    log "DEBUG" "Model selected: $model (from agent_type=$agent_type, phase=${phase:-none})"
    # v8.14.0: Track provider usage in persistent state. provider_prefix is the
    # canonical provider identity used by circuit-breaker/history/accounting; do
    # not split metrics by model-qualified agent_spec.
    local provider_name="$provider_prefix"
    update_metrics "provider" "$provider_name" 2>/dev/null || true

    # v8.7.0: Register task in bridge ledger (non-fatal if ledger missing)
    bridge_register_task "$task_id" "$agent_type" "${phase:-unknown}" "${role:-none}" || true

    # Allocate one usage identity before dispatch. The background worker keeps
    # this ID and writes exactly one terminal event.
    local metrics_id=""
    if command -v record_agent_start &> /dev/null; then
        metrics_id=$(record_agent_start "$agent_type" "$model" "$enhanced_prompt" "${phase:-unknown}") || true
    fi
    record_agent_call "$agent_type" "$model" "$enhanced_prompt" "${phase:-unknown}" "${role:-none}" "0" "$metrics_id"

    # Store metrics mapping for batch completion recording (after DRY_RUN gate)
    if [[ -n "$metrics_id" ]]; then
        local metrics_base="${WORKSPACE_DIR:-${HOME}/.claude-octopus}"
        local metrics_map="${metrics_base}/.metrics-map"
        echo "${task_group:-${task_id}}:${metrics_id}:${agent_type}:${model}" >> "$metrics_map"
    fi

    if ! mkdir -p "$RESULTS_DIR" "$LOGS_DIR" || ! touch "$PID_FILE"; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Background state directory is not writable" 74 "" >/dev/null 2>&1 || true
        [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
            "Background state directory is not writable" failed 2>/dev/null || true
        return 74
    fi

    # v8.5: Agent Teams dispatch for Claude agents. Native teammates have no
    # plugin-accessible cancellation handle, so positive bounded work must stay
    # on the supervised subprocess path where the timeout is enforceable.
    local _use_agent_teams=false
    if should_use_agent_teams "$agent_type" "$phase" "$role"; then
        if octopus_agent_teams_can_honor_timeout "$_eff_timeout" "$phase" "$role"; then
            _use_agent_teams=true
        else
            log "INFO" "Bounded dispatch (${_eff_timeout}s) uses the supervised provider subprocess; native Agent Teams cannot enforce a wall-clock timeout"
        fi
    fi
    if octopus_tangle_execution_boundary_required; then
        # Native Agent Teams cannot inherit the sealed filesystem mounts used
        # by the supervised subprocess path. This applies to reasoning agents
        # too: they must not get an unconfined write-capable working directory.
        _use_agent_teams=false
    fi
    if [[ "$_use_agent_teams" == "true" ]]; then
        log "INFO" "Dispatching via Agent Teams: $agent_type (task: $task_id)"

        # Write structured agent instruction for Claude Code's native team dispatch
        # The agent instruction file is picked up by teammate-idle-dispatch.sh
        local teams_dir="${WORKSPACE_DIR}/agent-teams"
        if ! mkdir -p "$teams_dir"; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Agent Teams state directory is not writable" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Agent Teams state directory is not writable" failed 2>/dev/null || true
            return 74
        fi

        local agent_instruction_file="${teams_dir}/${task_id}.json"
        if ! command -v jq &>/dev/null || ! jq -n \
                --arg agent_type "$agent_type" \
                --arg task_id "$task_id" \
                --arg run_id "$(octo_run_contract_id)" \
                --arg seat_id "$_contract_seat_id" \
                --arg role "${role:-none}" \
                --arg phase "${phase:-none}" \
                --arg model "$model" \
                --arg call_id "$metrics_id" \
                --arg prompt "$enhanced_prompt" \
                --arg result_file "$result_file" \
                --arg effort "${effort_level:-medium}" \
                --arg model_override "$SUPPORTS_AGENT_MODEL_OVERRIDE" \
                --argjson timeout_seconds "$_eff_timeout" \
                '{agent_type: $agent_type, task_id: $task_id,
                  run_id: $run_id, seat_id: $seat_id, role: $role,
                  phase: $phase, model: $model, prompt: $prompt,
                  call_id: $call_id,
                  result_file: $result_file, dispatch_method: "agent_teams",
                  effort: $effort,
                  timeout_seconds: $timeout_seconds,
                  model_override_supported: ($model_override == "true"),
                  agent_id: "", dispatched_at: now | todate}' \
                > "$agent_instruction_file" 2>/dev/null; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Failed to persist Agent Teams dispatch instruction" 74 "" >/dev/null 2>&1 || true
            log ERROR "Failed to persist Agent Teams instruction: $agent_instruction_file"
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Failed to persist Agent Teams dispatch instruction" failed 2>/dev/null || true
            return 74
        fi

        # v8.30: Write task_id mapping for agent_id correlation (continuation support)
        if [[ "$SUPPORTS_CONTINUATION" == "true" ]]; then
            local task_map_file="${teams_dir}/.task-agent-map"
            echo "${task_id}:" >> "$task_map_file"
            log "DEBUG" "Registered task $task_id for agent_id correlation"
        fi

        # Output structured instruction for Claude Code to pick up
        echo "AGENT_TEAMS_DISPATCH:${agent_type}:${task_id}:${role:-none}:${phase:-none}"

        # Write initial result file header
        if ! write_agent_result_header "$result_file" "$agent_type" "${model:-unresolved}" "$task_id" "${role:-none}" "${phase:-none}" "agent-teams"; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Failed to persist Agent Teams result header" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Failed to persist Agent Teams result header" failed 2>/dev/null || true
            return 74
        fi
        printf '# Prompt metadata: original_chars=%s final_chars=%s compression=%s\n' \
            "$_budget_original_chars" "$_budget_final_chars" "$_budget_compression" >> "$result_file"
        if ! write_agent_result_prompt "$result_file" "$enhanced_prompt"; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Failed to persist Agent Teams dispatched prompt" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Failed to persist Agent Teams dispatched prompt" failed 2>/dev/null || true
            return 74
        fi
        echo "# Started: $(date)" >> "$result_file"
        echo "# Dispatch: Agent Teams (native)" >> "$result_file"
        if [[ "$SUPPORTS_HOOK_LAST_MESSAGE" == "true" ]]; then
            echo "# Result-capture: SubagentStop hook" >> "$result_file"
        fi
        echo "" >> "$result_file"
        if ! octo_spawn_contract_running "$_contract_seat_id" "$result_file" "" \
            "$model" "${effort_level:-}" "$_estimated_cost"; then
            log ERROR "Unable to persist running execution contract for Agent Teams task $task_id"
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Unable to persist running Agent Teams state" failed 2>/dev/null || true
            return 74
        fi
        type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "running" "$tokens_in" 0 "Dispatched via Agent Teams" "$_eff_timeout" "$result_file" "${role:-none}" "$_contract_seat_id" running none || true
        update_agent_status "$agent_type" "running" 0 "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"

        log "DEBUG" "Agent Teams instruction written to: $agent_instruction_file"
        if [[ "$SUPPORTS_HOOK_LAST_MESSAGE" == "true" ]]; then
            log "DEBUG" "Result capture via SubagentStop hook (last_assistant_message)"
        fi
        _octopus_agent_lifecycle_event "spawned" "$agent_type" "$task_id" "$role" "$phase" "" "$result_file" "" "running"
        return 0
    fi

    # ═══════════════════════════════════════════════════════════════════════════
    # LEGACY PATH: Execute an external agent in a Bash subprocess when teams are unavailable.
    # ═══════════════════════════════════════════════════════════════════════════

    # Execute each worker in a dedicated process group. The recorded PID is also
    # its PGID, allowing cancellation to atomically stop every provider
    # descendant even if the Bash group leader exits during teardown (#900).
    # Preserve a caller that already enabled monitor mode rather than forcing it
    # off after the spawn.
    local _spawn_monitor_was_enabled=false
    local _spawn_ready_file
    if ! octopus_pid_python_resolve >/dev/null; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Native process cancellation is unavailable" 74 "" >/dev/null 2>&1 || true
        [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
            "Native process cancellation is unavailable" failed 2>/dev/null || true
        log ERROR "Worker registration failed: no Python interpreter can provide native process cancellation"
        return 74
    fi
    if ! _spawn_ready_file="$(mktemp "${RESULTS_DIR}/.spawn-ready.XXXXXX")"; then
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Worker readiness file allocation failed" 74 "" >/dev/null 2>&1 || true
        [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
            "Worker readiness file allocation failed" failed 2>/dev/null || true
        return 74
    fi
    [[ "$-" == *m* ]] && _spawn_monitor_was_enabled=true
    set -m
    (
        cd "$PROJECT_ROOT" || exit 1
        set -f  # Disable glob expansion
        set -o pipefail  # v9.15.1: Pipeline exit code = first failure
        octo_capture_current_shell_pid || exit 74
        local _worker_identity _worker_exit_trap _worker_pid="$OCTO_CAPTURED_SHELL_PID"
        _worker_identity="$(octopus_pid_register "$_worker_pid" "$agent_slug" "$task_id")" || exit 74
        # EXIT may run after the function's local scope unwinds on Bash 3.2.
        printf -v _worker_exit_trap 'octopus_pid_retire %q %q %q >/dev/null 2>&1 || true' "$_worker_pid" "$task_id" "$_worker_identity"
        # Expand the quoted snapshot now; Bash 3.2 may discard locals before EXIT.
        # shellcheck disable=SC2064
        trap "$_worker_exit_trap" EXIT
        printf '%s\n' "$_worker_identity" > "$_spawn_ready_file" || exit 74

        if ! write_agent_result_header "$result_file" "$agent_type" "${model:-unresolved}" "$task_id" "${role:-none}" "${phase:-none}" "legacy"; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Failed to persist background result header" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Failed to persist background result header" failed 2>/dev/null || true
            exit 74
        fi
        printf '# Prompt metadata: original_chars=%s final_chars=%s compression=%s\n' \
            "$_budget_original_chars" "$_budget_final_chars" "$_budget_compression" >> "$result_file"
        if ! write_agent_result_prompt "$result_file" "$enhanced_prompt"; then
            octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
                "Failed to persist background dispatched prompt" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Failed to persist background dispatched prompt" failed 2>/dev/null || true
            exit 74
        fi
        echo "# Started: $(date)" >> "$result_file"
        echo "" >> "$result_file"
        local _untrusted_nonce _nonce_pattern='^[0-9a-f]{32}$'
        _untrusted_nonce=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n') || _untrusted_nonce=""
        if [[ ! "$_untrusted_nonce" =~ $_nonce_pattern ]]; then
            printf '## Output\n```\n(no provider launched)\n```\n## Status: FAILED (Unable to generate result nonce)\n' >> "$result_file"
            octo_spawn_contract_finish "$_contract_seat_id" failed "$result_file" "" \
                "Unable to generate result nonce" 74 "" >/dev/null 2>&1 || true
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Unable to generate result nonce" failed 2>/dev/null || true
            exit 74
        fi
        echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
        echo "## Output" >> "$result_file"
        echo '```' >> "$result_file"

        # SECURITY: Use array-based execution to prevent word-splitting vulnerabilities
        # v8.32.0: Per-provider credential isolation — each agent only sees its own API key
        local -a cmd_array
        if [[ ${#PROVIDER_ENV_ARRAY[@]} -gt 0 ]]; then
            cmd_array=("${PROVIDER_ENV_ARRAY[@]}" "${OCTO_DISPATCH_PLAN_ARGV[@]}")
            log "DEBUG" "Credential isolation active for $agent_type"
        else
            cmd_array=("${OCTO_DISPATCH_PLAN_ARGV[@]}")
        fi

        # IMPROVED: Use temp files for reliable output capture (v7.13.2 - Issue #10)
        # v7.19.0 P0.1: Real-time output streaming to result file
        local temp_output="${RESULTS_DIR}/.tmp-${task_id}.out"
        local temp_errors="${RESULTS_DIR}/.tmp-${task_id}.err"
        local temp_input="${RESULTS_DIR}/.tmp-${task_id}.in"
        local raw_output="${RESULTS_DIR}/.raw-${task_id}.out"  # Backup of unfiltered output
        local quota_fired_file="${RESULTS_DIR}/.tmp-${task_id}.quota"
        local _quota_fast_fail_line=""

        # Update task progress with context-aware spinner verb (v7.16.0 Feature 1)
        if [[ -n "$CLAUDE_TASK_ID" ]]; then
            local active_verb
            active_verb=$(get_active_form_verb "$phase" "$agent_type" "$prompt")
            update_task_progress "$CLAUDE_TASK_ID" "$active_verb"
        fi

        # Mark agent as running and capture start time (v7.16.0 Feature 2)
        local start_time_secs start_time_ms _timeout_deadline=0
        # Use seconds instead of milliseconds for compatibility (macOS date doesn't support %N)
        start_time_secs=$(date +%s)
        start_time_ms=$((start_time_secs * 1000))
        if [[ "$_eff_timeout" =~ ^[0-9]+$ ]] && [[ "$_eff_timeout" -gt 0 ]]; then
            _timeout_deadline=$((start_time_secs + _eff_timeout))
        fi
        update_agent_status "$agent_type" "running" 0 "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
        type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "running" "$tokens_in" 0 "" 0 "$result_file" "${role:-none}" "$_contract_seat_id" || true

        # v7.19.0 P0.1: Use tee to stream output to both temp file and raw backup
        # v8.16: Auth-aware retry for enterprise backends
        local max_auth_retries=0
        if [[ "$OCTOPUS_BACKEND" != "api" ]]; then
            max_auth_retries="${OCTOPUS_AUTH_RETRIES:-2}"
        fi
        # On stable auth (v2.1.44+), reduce retry aggressiveness
        if [[ "$SUPPORTS_STABLE_AUTH" == "true" ]]; then
            max_auth_retries=$((max_auth_retries > 1 ? 1 : max_auth_retries))
        fi

        # Append headless flag (-p "") for CLI providers that read prompt from stdin
        # Provider-specific headless argv is already part of the immutable plan.

        local auth_attempt=0
        local exit_code=0
        local boundary_refused=false
        # True when the failure happened before the provider ran.
        OCTO_CAPTURE_LOCAL_FAILURE=false
        if ! octopus_tangle_apply_execution_boundary; then
            boundary_refused=true
            OCTO_CAPTURE_LOCAL_FAILURE=true
            exit_code=125
            printf '%s\n' "Provider dispatch refused: no enforceable Tangle filesystem boundary." > "$temp_output"
            printf '%s\n' "Tangle coding dispatch has no enforceable filesystem boundary" > "$temp_errors"
        fi

        if [[ "$boundary_refused" != "true" ]] && \
           ! octo_spawn_contract_running "$_contract_seat_id" "$result_file" \
            "$OCTO_CAPTURED_SHELL_PID" "$model" "${effort_level:-}" "$_estimated_cost"; then
            log ERROR "Unable to persist provider launch for background task $task_id"
            [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
                "Unable to persist running background state" failed 2>/dev/null || true
            exit 74
        fi
        while [[ "$boundary_refused" != "true" ]]; do
            exit_code=0
            local _attempt_timeout="$_eff_timeout"
            if [[ "$_timeout_deadline" -gt 0 ]] && \
               ! _attempt_timeout=$(octopus_timeout_remaining "$_timeout_deadline"); then
                exit_code=124
                [[ "$auth_attempt" -gt 0 ]] || OCTO_CAPTURE_LOCAL_FAILURE=true
                break
            fi

            # oco-48z: quota/terminal-error fast-fail watcher for ALL providers (was
            # provider-specific). Greps temp files every 2s; on match it kills the provider
            # early and marks it quota-dead for the session (oco-cbb), so preflight and
            # is_agent_available skip it instead of re-dispatching into the same failure.
            local _quota_watcher_pid=""
            local _spawn_pid="$OCTO_CAPTURED_SHELL_PID"
            local _provider_prefix
            _provider_prefix="$(octo_agent_spec_provider "$agent_type")"
            _provider_prefix="$(octo_provider_canonical "$_provider_prefix" 2>/dev/null || printf '%s' "$_provider_prefix")"
            _quota_watcher_pid=$(start_quota_watcher \
                "$_spawn_pid" \
                "$temp_errors" \
                "$raw_output" \
                quota_watcher_kill_spawn_children \
                "[$agent_type] Quota/terminal error detected - fast-failing (saves ~${_eff_timeout}s wait)" \
                "$_provider_prefix" \
                "$quota_fired_file" "$_worker_identity")

            # v9.2.2: All agents use stdin-based prompt delivery to avoid ARG_MAX
            # limits. File-backed capture avoids waiting for EOF from a provider
            # descendant that inherited stdout (#892).
            local _capture_stall_window=0 _capture_stall_poll=30 _capture_stall_worktree=""
            if [[ "$phase" == "tangle" && ( "$role" == "implementer" || "$role" == "implementer-heavy" ) ]]; then
                if ! _capture_stall_window=$(octopus_tangle_stall_window "$role") || \
                   ! _capture_stall_poll=$(octopus_tangle_stall_poll_secs); then
                    OCTO_CAPTURE_LOCAL_FAILURE=true
                    exit_code=2
                else
                    _capture_stall_worktree="${OCTOPUS_TANGLE_WORKTREE:-${PROJECT_ROOT:-}}"
                    if OCTOPUS_PROVIDER_STALL_WINDOW="$_capture_stall_window" \
                       OCTOPUS_PROVIDER_STALL_POLL_SECS="$_capture_stall_poll" \
                       OCTOPUS_PROVIDER_STALL_WORKTREE="$_capture_stall_worktree" \
                       octopus_capture_provider_output \
                           "$enhanced_prompt" "$_attempt_timeout" "$temp_input" \
                           "$raw_output" "$temp_errors" "${cmd_array[@]}"; then
                        exit_code=0
                    else
                        exit_code=$?
                    fi
                fi
            elif octopus_capture_provider_output \
                "$enhanced_prompt" "$_attempt_timeout" "$temp_input" \
                "$raw_output" "$temp_errors" "${cmd_array[@]}"; then
                exit_code=0
            else
                exit_code=$?
            fi
            cp "$raw_output" "$temp_output" 2>/dev/null || : > "$temp_output"

            stop_quota_watcher "$_quota_watcher_pid"
            if [[ $exit_code -ne 0 && -f "$quota_fired_file" && -s "$quota_fired_file" ]]; then
                _quota_fast_fail_line="$(<"$quota_fired_file")"
                exit_code=75
            elif [[ $exit_code -eq 143 && -f "${quota_fired_file}.stop" ]]; then
                # Only this attempt's watcher can attribute a stop when optional
                # diagnostics cannot be persisted. A peer's dead marker cannot.
                # Without attempt-local evidence, preserve external SIGTERM.
                _quota_fast_fail_line="$(quota_watcher_match_line "$temp_errors" "$raw_output")" || _quota_fast_fail_line=""
                [[ -z "$_quota_fast_fail_line" ]] || exit_code=75
            elif [[ $exit_code -ne 0 && $exit_code -ne 124 && $exit_code -ne 143 && $exit_code -ne 76 ]]; then
                # A provider can exit before the polling watcher observes its
                # terminal error. Use the same matcher before considering retry.
                _quota_fast_fail_line="$(quota_watcher_match_line "$temp_errors" "$raw_output")" || _quota_fast_fail_line=""
                if [[ -n "$_quota_fast_fail_line" ]]; then
                    octo_quota_mark_diagnostic "$_provider_prefix" "$_quota_fast_fail_line" || true
                    exit_code=75
                fi
            fi

            # v8.16: Check if failure is auth-related and retryable
            if [[ $exit_code -ne 0 ]] && [[ -z "$_quota_fast_fail_line" ]] && [[ $exit_code -ne 76 ]] && [[ $exit_code -ne 124 ]] && [[ $exit_code -ne 143 ]] && \
               [[ $auth_attempt -lt $max_auth_retries ]]; then
                local stderr_content=""
                [[ -s "$temp_errors" ]] && stderr_content=$(<"$temp_errors")
                if octopus_provider_failure_retryable "$agent_type" "$stderr_content"; then
                    ((auth_attempt++)) || true
                    local backoff=$((auth_attempt * 5))
                    if [[ "$_timeout_deadline" -gt 0 ]]; then
                        local _retry_remaining
                        if ! _retry_remaining=$(octopus_timeout_remaining "$_timeout_deadline") || \
                           [[ "$_retry_remaining" -le "$backoff" ]]; then
                            log "WARN" "Auth retry skipped: agent wall-clock budget exhausted"
                            exit_code=124
                            break
                        fi
                    fi
                    log "WARN" "Auth failure detected (attempt $auth_attempt/$max_auth_retries), retrying in ${backoff}s..."
                    sleep "$backoff"
                    # Clear temp files for retry
                    : > "$temp_output"
                    : > "$temp_errors"
                    : > "$raw_output"
                    continue
                fi
            fi
            break
        done

        [[ "$boundary_refused" == "true" ]] || \
            quota_watcher_mark_after_exit "$exit_code" "$temp_errors" "$raw_output" "${_provider_prefix:-}" || true

        if [[ $exit_code -ne 0 && -s "$temp_errors" ]]; then
            local stderr_excerpt=""
            stderr_excerpt=$(grep -m5 '[^[:space:]]' "$temp_errors" 2>/dev/null | tr '\n' ' ' | head -c 600 || true)
            if [[ -n "$stderr_excerpt" ]]; then
                log "ERROR" "[$agent_type] provider stderr: $stderr_excerpt"
            fi
        fi

        # v8.16: Log auth retry metrics if retries occurred
        if [[ $auth_attempt -gt 0 ]]; then
            log "INFO" "Auth retries used: $auth_attempt/$max_auth_retries (backend=$OCTOPUS_BACKEND, exit=$exit_code)"
        fi

        local _octo_success_status="ok"
        local _octo_success_reason=""
        local _octo_tokens_out=0

        # v7.19.0 P0.1: Process output regardless of exit code (preserves partial results)
        # Agent Teams hooks own native instruction files. This supervised CLI
        # owns its Output and terminal status even if the prompt quotes a hook.
        if [[ $exit_code -eq 0 ]]; then
            # Filter out CLI header noise and extract actual response
            # v9.3.1: Check for CLI header separator before filtering — codex exec
            # sends clean response on stdout (no header), banner on stderr.
            if [[ $(grep -c '^--------$' "$temp_output" 2>/dev/null || true) -gt 0 ]]; then
                # CLI-wrapped output: strip banner and extract response
                awk '
                    BEGIN { in_response = 0; header_done = 0; }
                    /^--------$/ { header_done = 1; next; }
                    !header_done { next; }
                    /^(codex|gemini|assistant)$/ { in_response = 1; next; }
                    /^thinking$/ { next; }
                    /^tokens used$/ { next; }
                    /^[0-9,]+$/ && in_response { next; }
                    in_response { print; }
                ' "$temp_output" >> "$result_file"
            else
                # Clean stdout (e.g. codex exec) — pass through with noise filtering
                # Filter known external-CLI status noise from stdout.
                grep -v \
                    -e '^MCP issues detected' \
                    -e '^Loading extension:' \
                    -e '^YOLO mode is enabled' \
                    -e '^Keychain initialization' \
                    -e '^Using FileKeychain' \
                    -e '^Loaded cached credentials' \
                    -e '^Run /mcp' \
                    "$temp_output" >> "$result_file" 2>/dev/null || {
                    local _filter_status=$?
                    # grep returns 1 when every line was intentionally removed.
                    if [[ "$_filter_status" -gt 1 ]]; then
                        cat "$temp_output" >> "$result_file"
                    fi
                }
            fi
            if [[ "$agent_type" == codex* ]] \
                && ! grep -q '[[:alnum:]]' "$temp_output" 2>/dev/null \
                && type octo_file_has_codex_recoverable_stderr >/dev/null 2>&1 \
                && octo_file_has_codex_recoverable_stderr "$temp_errors"; then
                echo "(Codex response was emitted on stderr; see Warnings/Errors transcript below.)" >> "$result_file"
            fi

            # v8.7.0: Add trust marker for external CLI output
            # v9.22.1: Also wrap the Output block in nonce boundaries so downstream
            # synthesis prompts can identify provider-authored text as untrusted.
            case "$agent_type" in codex*|gemini*|perplexity*|cursor-agent*|kimi*)
                if [[ "${OCTOPUS_SECURITY_V870:-true}" == "true" ]]; then
                    sed -i.bak '1s/^/<!-- trust=untrusted provider='"$agent_type"' -->\n/' "$result_file" 2>/dev/null || true
                    rm -f "${result_file}.bak"
                fi
                # Close the Output fence and its launcher-written nonce boundary.
                echo '```' >> "$result_file"
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
                ;;
            *)
                echo '```' >> "$result_file"
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
                ;;
            esac

            echo "" >> "$result_file"
            local _classification
            _classification=$(classify_agent_output "$temp_output" "$exit_code" "$agent_type" "$temp_errors" 2>/dev/null || echo "ok:")
            _octo_success_status="${_classification%%:*}"
            _octo_success_reason="${_classification#*:}"
            _octo_tokens_out=$(octo_estimate_tokens_for_file "$temp_output" 2>/dev/null || echo 0)

            # v8.6.0: Preserve native metrics block for batch completion
            if [[ -s "$raw_output" ]]; then
                local usage_block
                usage_block=$(sed -n '/<usage>/,/<\/usage>/p' "$raw_output" 2>/dev/null || true)
                if [[ -n "$usage_block" ]]; then
                    echo "" >> "$result_file"
                    echo "## Native Metrics" >> "$result_file"
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=metrics:nonce=${_untrusted_nonce} -->" >> "$result_file"
                    echo "$usage_block" >> "$result_file"
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=metrics:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
            fi

            # Append stderr if it contains useful content (not just warnings).
            # Codex echoes every file it reads on stderr; a large transcript
            # beside a real stdout answer goes to <result>.stderr.log with only
            # its tail inline, so the result holds the review (sail-cruisey
            # #3245: 294 KB of echoed files around a 2 KB review). A stdout-less
            # run keeps it inline: its answer was recovered from stderr.
            if [[ -s "$temp_errors" ]] && ! grep -q "^mcp startup:" "$temp_errors"; then
                local _stderr_bytes _stderr_sidecar=""
                _stderr_bytes="$(wc -c < "$temp_errors" | tr -d '[:space:]')"
                if [[ "${_stderr_bytes:-0}" -gt 16384 ]] &&
                   grep -q '[[:alnum:]]' "$temp_output" 2>/dev/null &&
                   octo_result_framed_sections "$result_file" output | grep '[[:alnum:]]' >/dev/null; then
                    _stderr_sidecar="${result_file%.md}.stderr.log"
                    # Reuse the path-safe writer. Refused paths or transcripts
                    # above its 1 MiB input limit retain the full inline copy.
                    if ! python3 "${_octopus_spawn_lib_dir}/../helpers/private-atomic-write.py" \
                        "$_stderr_sidecar" < "$temp_errors" 2>/dev/null; then
                        _stderr_sidecar=""
                    fi
                fi
                echo "" >> "$result_file"
                echo "## Warnings/Errors" >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                if [[ -n "$_stderr_sidecar" ]]; then
                    tail -c 16384 "$temp_errors" | tail -n 40 | python3 -c '
import sys
sys.stdout.buffer.write(sys.stdin.buffer.read().decode("utf-8", errors="ignore").encode("utf-8"))
' >> "$result_file"
                    printf '\n' >> "$result_file"
                else
                    cat "$temp_errors" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                if [[ -n "$_stderr_sidecar" ]]; then
                    echo "(Last 40 lines, at most 16 KB shown. Full stderr transcript, ${_stderr_bytes} bytes: ${_stderr_sidecar})" >> "$result_file"
                fi
            fi

            octo_append_runtime_identity "$result_file" "$agent_type" "${model:-unresolved}" "$raw_output"

            local end_time_ms elapsed_ms
            end_time_ms=$(( $(date +%s) * 1000 ))
            elapsed_ms=$((end_time_ms - start_time_ms))

            if [[ "$_octo_success_status" != "failed" ]]; then
                local _contract_outcome="success"
                [[ "$_octo_success_status" == "degraded" ]] && _contract_outcome="degraded"
                if ! octo_spawn_contract_finish "$_contract_seat_id" "$_contract_outcome" \
                    "$result_file" "$temp_errors" "$_octo_success_reason" "$exit_code" "$elapsed_ms" "" "$temp_output"; then
                    _octo_success_status="failed"
                    _octo_success_reason="Execution contract persistence failed"
                    exit_code=74
                fi
            fi

            case "$_octo_success_status" in
                failed)
                    echo "## Status: FAILED (${_octo_success_reason:-unusable output})" >> "$result_file"
                    ;;
                degraded)
                    echo "## Status: SUCCESS (DEGRADED: ${_octo_success_reason:-partial output})" >> "$result_file"
                    ;;
                *)
                    echo "## Status: SUCCESS" >> "$result_file"
                    ;;
            esac

            # Mark agent as completed (v7.16.0 Feature 2)
            if [[ "$_octo_success_status" == "failed" ]]; then
                update_agent_status "$agent_type" "failed" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
                record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "fail" "$elapsed_ms" 2>/dev/null || true
                type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" "$_octo_tokens_out" "${_octo_success_reason:-unusable output}" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
                octo_spawn_contract_finish "$_contract_seat_id" failed "$result_file" "$temp_errors" \
                    "${_octo_success_reason:-Provider returned unusable output}" "$exit_code" "$elapsed_ms" >/dev/null 2>&1 || true
            else
                update_agent_status "$agent_type" "$_octo_success_status" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
                # v8.18.0: Record provider learning
                local result_summary
                result_summary=$(head -c 200 "$result_file" 2>/dev/null | tr '\n' ' ')
                append_provider_history "$provider_prefix" "${phase:-unknown}" "${enhanced_prompt:0:100}" "$result_summary" 2>/dev/null || true
                # v8.20.0: Record outcome for provider intelligence
                record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "success" "$elapsed_ms" 2>/dev/null || true
                # v9.13: Reset circuit breaker on success
                type record_provider_success &>/dev/null && record_provider_success "$provider_prefix" 2>/dev/null || true
                # v9.3.0: Record file co-occurrence pattern for heuristic learning
                record_run_pattern "$agent_type" "${enhanced_prompt:-$prompt}" "$result_file" 2>/dev/null || true
                # v8.20.1: Record task duration metric
                record_task_metric "task_duration_ms" "$elapsed_ms" 2>/dev/null || true
                type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "$_octo_success_status" "$tokens_in" "$_octo_tokens_out" "$_octo_success_reason" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
                # v8.21.0: Anti-drift checkpoint (non-blocking)
                if type run_drift_check &>/dev/null 2>&1; then
                    run_drift_check "${enhanced_prompt:-$prompt}" "$(cat "$result_file" 2>/dev/null)" "$agent_type" "${phase:-unknown}" 2>/dev/null || true
                fi
            fi
        elif [[ $exit_code -eq 76 ]]; then
            if [[ -s "$temp_output" ]]; then
                cat "$temp_output" >> "$result_file"
            elif [[ -s "$raw_output" ]]; then
                cat "$raw_output" >> "$result_file"
            else
                echo "(no output captured before stall detection)" >> "$result_file"
            fi
            echo '```' >> "$result_file"
            if [[ -n "$_untrusted_nonce" ]]; then
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
            fi
            echo "" >> "$result_file"
            echo "## Status: STALLED - PARTIAL RESULTS (exit code: 76)" >> "$result_file"
            echo "" >> "$result_file"
            echo "Provider process remained alive but showed no observable output or worktree progress within the configured stall window." >> "$result_file"
            if [[ -s "$temp_errors" ]]; then
                printf '\n## Error Log\n' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                cat "$temp_errors" >> "$result_file"
                echo '```' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
            fi

            local end_time_ms elapsed_ms tokens_out
            end_time_ms=$(( $(date +%s) * 1000 ))
            elapsed_ms=$((end_time_ms - start_time_ms))
            tokens_out=$(octo_estimate_tokens_for_file "$raw_output" 2>/dev/null || echo 0)
            update_agent_status "$agent_type" "stalled" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
            type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "stalled" "$tokens_in" "$tokens_out" "No observable progress within stall window" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
            if ! octo_spawn_contract_finish "$_contract_seat_id" failed "$result_file" "$temp_errors" \
                "Provider stalled without observable progress" "$exit_code" "$elapsed_ms" >/dev/null 2>&1; then
                exit_code=74
                update_agent_status "$agent_type" "failed" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
                type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" "$tokens_out" "Execution contract persistence failed" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
                echo "## Contract Status: FAILED (persistence error)" >> "$result_file"
            fi
            record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "stalled" "$elapsed_ms" 2>/dev/null || true
            type record_provider_failure &>/dev/null && record_provider_failure "$provider_prefix" 124 >/dev/null 2>&1 || true
        elif [[ $exit_code -eq 75 && -n "$_quota_fast_fail_line" ]]; then
            if [[ -s "$temp_output" ]]; then
                cat "$temp_output" >> "$result_file"
            elif [[ -s "$raw_output" ]]; then
                cat "$raw_output" >> "$result_file"
            else
                echo "(no output captured before the provider's quota or auth error)" >> "$result_file"
            fi
            echo '```' >> "$result_file"
            if [[ -n "$_untrusted_nonce" ]]; then
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
            fi

            local end_time_ms elapsed_ms tokens_out _quota_reset _quota_reason
            end_time_ms=$(( $(date +%s) * 1000 ))
            elapsed_ms=$((end_time_ms - start_time_ms))
            _quota_reset="$(octo_quota_reset_hint "$_quota_fast_fail_line")"
            # Status reasons enter synthesis without provider trust framing.
            # Keep raw diagnostics in the untrusted result/error frames above.
            _quota_reason="Provider reported a terminal quota or auth error"
            echo "" >> "$result_file"
            echo "## Status: FAILED - QUOTA OR AUTH ERROR (exit code: 75)" >> "$result_file"
            echo "" >> "$result_file"
            echo "Stopped after $((elapsed_ms / 1000))s: the provider reported a terminal quota or auth error." >> "$result_file"
            echo "" >> "$result_file"
            echo "**Recommendations**:" >> "$result_file"
            echo "- Retry after the provider's quota resets, or route this task to another provider" >> "$result_file"
            echo "- If the provider reported an auth failure, check its login and plan" >> "$result_file"
            if [[ -s "$temp_errors" || -n "$_quota_reset" ]]; then
                echo "" >> "$result_file"
                echo "## Error Log" >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                [[ ! -s "$temp_errors" ]] || cat "$temp_errors" >> "$result_file"
                # Reset hints are provider text, including when sanitized for
                # display. Keep them within the nonce-bound untrusted frame.
                if [[ -n "$_quota_reset" ]]; then
                    printf '\nThe provider reports its quota resets %s.\n' "$_quota_reset" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
            fi

            record_error "$agent_type" "$prompt" "$_quota_reason" "75" "spawn_agent quota fast-fail" 2>/dev/null || true
            local quota_partial=""
            [[ -s "$temp_output" ]] && quota_partial=$(<"$temp_output")
            [[ -z "$quota_partial" && -s "$raw_output" ]] && quota_partial=$(<"$raw_output")
            save_agent_checkpoint "$task_id" "$agent_type" "${phase:-unknown}" "$quota_partial" 2>/dev/null || true

            tokens_out=$(octo_estimate_tokens_for_file "$raw_output" 2>/dev/null || echo 0)
            update_agent_status "$agent_type" "failed" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
            type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" "$tokens_out" "$_quota_reason" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
            if ! octo_spawn_contract_finish "$_contract_seat_id" failed "$result_file" "$temp_errors" \
                "$_quota_reason" "$exit_code" "$elapsed_ms" >/dev/null 2>&1; then
                exit_code=74
                echo "## Contract Status: FAILED (persistence error)" >> "$result_file"
            fi
            record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "fail" "$elapsed_ms" 2>/dev/null || true
            type record_provider_failure &>/dev/null && record_provider_failure "$provider_prefix" "$exit_code" "$_quota_fast_fail_line" >/dev/null 2>&1 || true
        elif [[ $exit_code -eq 124 ]]; then
            # v7.19.0 P0.2: TIMEOUT - Preserve partial output
            # Process whatever output exists (may be significant partial work)
            if [[ -s "$temp_output" ]]; then
                if [[ $(grep -c '^--------$' "$temp_output" 2>/dev/null || true) -gt 0 ]]; then
                    awk '
                        BEGIN { in_response = 0; header_done = 0; }
                        /^--------$/ { header_done = 1; next; }
                        !header_done { next; }
                        /^(codex|gemini|assistant)$/ { in_response = 1; next; }
                        /^thinking$/ { next; }
                        /^tokens used$/ { next; }
                        /^[0-9,]+$/ && in_response { next; }
                        in_response { print; }
                    ' "$temp_output" >> "$result_file"
                else
                    cat "$temp_output" >> "$result_file"
                fi
            elif [[ -s "$raw_output" ]]; then
                # Fallback: use raw output if filtered output is empty
                cat "$raw_output" >> "$result_file"
            else
                echo "(no output captured before timeout)" >> "$result_file"
            fi
            echo '```' >> "$result_file"
            if [[ -n "$_untrusted_nonce" ]]; then
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
            fi
            echo "" >> "$result_file"
            echo "## Status: TIMEOUT - PARTIAL RESULTS (exit code: $exit_code)" >> "$result_file"
            echo "" >> "$result_file"
            echo "⚠️  **Warning**: Agent timed out after ${_eff_timeout}s but partial output preserved above." >> "$result_file"
            echo "" >> "$result_file"
            echo "**Recommendations**:" >> "$result_file"
            echo "- Partial results may still be valuable" >> "$result_file"
            if [[ "$_eff_timeout" =~ ^[0-9]+$ && "$_eff_timeout" -gt 0 && \
                  "$phase" == "probe" && -n "${OCTOPUS_AGENT_TIMEOUT:-}" ]]; then
                echo "- Consider increasing timeout: \`OCTOPUS_AGENT_TIMEOUT=$((_eff_timeout * 2))\` (overrides \`--timeout\`)" >> "$result_file"
            elif [[ "$_eff_timeout" =~ ^[0-9]+$ && "$_eff_timeout" -gt 0 ]]; then
                echo "- Consider increasing timeout: \`--timeout $((_eff_timeout * 2))\`" >> "$result_file"
            else
                echo "- Consider setting an explicit timeout only if this task needs a wall-clock cap" >> "$result_file"
            fi
            echo "- Simplify prompt to reduce complexity" >> "$result_file"

            # Append error details
            if [[ -s "$temp_errors" ]]; then
                echo "" >> "$result_file"
                echo "## Error Log" >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                cat "$temp_errors" >> "$result_file"
                echo '```' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
            fi

            # v8.19.0: Record timeout error and save checkpoint
            record_error "$agent_type" "$prompt" "Agent timed out" "124" "spawn_agent timeout" 2>/dev/null || true
            local timeout_partial=""
            [[ -s "$temp_output" ]] && timeout_partial=$(<"$temp_output")
            [[ -z "$timeout_partial" && -s "$raw_output" ]] && timeout_partial=$(<"$raw_output")
            save_agent_checkpoint "$task_id" "$agent_type" "${phase:-unknown}" "$timeout_partial" 2>/dev/null || true

            # Mark agent as timeout (partial success) (v7.19.0)
            local end_time_ms elapsed_ms
            end_time_ms=$(( $(date +%s) * 1000 ))
            elapsed_ms=$((end_time_ms - start_time_ms))
            update_agent_status "$agent_type" "timeout" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
            # #869: tokens_out must be estimated from whichever file actually holds
            # more of the salvaged content — otherwise a timeout whose real output
            # only reached raw_output (or whose result_file gets a later raw_output
            # append below, when it's under 1KB) gets reported as tokens_out=0 or an
            # undercount next to a result_file full of preserved output, making
            # completed work look discarded.
            local _tokens_out_source="$temp_output"
            local _tos_size=0 _ros_size=0
            [[ -s "$temp_output" ]] && _tos_size=$(wc -c < "$temp_output" 2>/dev/null || echo 0)
            [[ -s "$raw_output" ]] && _ros_size=$(wc -c < "$raw_output" 2>/dev/null || echo 0)
            [[ "$_ros_size" -gt "$_tos_size" ]] && _tokens_out_source="$raw_output"
            local tokens_out
            tokens_out=$(octo_estimate_tokens_for_file "$_tokens_out_source" 2>/dev/null || echo 0)
            type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "timeout" "$tokens_in" "$tokens_out" "Timed out before completion" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
            if ! octo_spawn_contract_finish "$_contract_seat_id" timeout "$result_file" "$temp_errors" \
                "Timed out before completion" "$exit_code" "$elapsed_ms" >/dev/null 2>&1; then
                exit_code=74
                update_agent_status "$agent_type" "failed" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
                type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" "$tokens_out" "Execution contract persistence failed" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
                echo "## Contract Status: FAILED (persistence error)" >> "$result_file"
            fi
            # v8.20.0: Record timeout for provider intelligence
            record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "timeout" "$elapsed_ms" 2>/dev/null || true
            # v9.13: Record timeout as transient failure for circuit breaker
            [[ "$OCTO_CAPTURE_LOCAL_FAILURE" != true ]] && type record_provider_failure &>/dev/null && record_provider_failure "$provider_prefix" 124 >/dev/null 2>&1 || true
        else
            # v7.19.0 P0.2: Other failures - still try to preserve output
            if [[ -s "$temp_output" ]]; then
                cat "$temp_output" >> "$result_file"
            elif [[ -s "$raw_output" ]]; then
                cat "$raw_output" >> "$result_file"
            else
                echo "(no output captured — ${agent_type} produced no stdout; check provider auth/config with 'orchestrate.sh doctor')" >> "$result_file"
            fi
            echo '```' >> "$result_file"
            if [[ -n "$_untrusted_nonce" ]]; then
                echo "<!-- END-UNTRUSTED:provider=${agent_type}:nonce=${_untrusted_nonce} -->" >> "$result_file"
            fi
            echo "" >> "$result_file"
            echo "## Status: FAILED (exit code: $exit_code)" >> "$result_file"

            # Append error details
            if [[ -s "$temp_errors" ]]; then
                echo "" >> "$result_file"
                echo "## Error Log" >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
                echo '```' >> "$result_file"
                cat "$temp_errors" >> "$result_file"
                echo '```' >> "$result_file"
                if [[ -n "$_untrusted_nonce" ]]; then
                    echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=stderr:nonce=${_untrusted_nonce} -->" >> "$result_file"
                fi
            fi

            # v8.19.0: Record error for learning loop
            local error_detail=""
            [[ -s "$temp_errors" ]] && error_detail=$(head -5 "$temp_errors")
            record_error "$agent_type" "$prompt" "${error_detail:-Unknown error}" "$exit_code" "spawn_agent failure" 2>/dev/null || true

            # v8.19.0: Save checkpoint for crash-recovery
            local partial_for_checkpoint=""
            [[ -s "$temp_output" ]] && partial_for_checkpoint=$(<"$temp_output")
            [[ -z "$partial_for_checkpoint" && -s "$raw_output" ]] && partial_for_checkpoint=$(<"$raw_output")
            save_agent_checkpoint "$task_id" "$agent_type" "${phase:-unknown}" "$partial_for_checkpoint" 2>/dev/null || true

            # Mark agent as failed (v7.16.0 Feature 2)
            local end_time_ms elapsed_ms
            end_time_ms=$(( $(date +%s) * 1000 ))
            elapsed_ms=$((end_time_ms - start_time_ms))
            update_agent_status "$agent_type" "failed" "$elapsed_ms" "$_estimated_cost" "$_eff_timeout" "$task_id" "${phase:-unknown}" "$result_file"
            local tokens_out _failure_reason="Exit code $exit_code"
            tokens_out=$(octo_estimate_tokens_for_file "$temp_output" 2>/dev/null || echo 0)
            if [[ "$exit_code" -eq 143 ]]; then
                # Termination diagnostics remain untrusted provider text. This
                # path formerly used fixed timeout metadata before preserving 143.
                _failure_reason="Provider terminated by SIGTERM"
            elif declare -F octo_failure_reason >/dev/null 2>&1; then
                _failure_reason=$(octo_failure_reason "$exit_code" "$enhanced_prompt" "$temp_errors" "$raw_output")
            fi
            type write_agent_status >/dev/null 2>&1 && write_agent_status "$agent_type" "failed" "$tokens_in" "$tokens_out" "$_failure_reason" "$elapsed_ms" "$result_file" "${role:-none}" "$_contract_seat_id" || true
            if ! octo_spawn_contract_finish "$_contract_seat_id" failed "$result_file" "$temp_errors" \
                "$_failure_reason" "$exit_code" "$elapsed_ms" >/dev/null 2>&1; then
                exit_code=74
                echo "## Contract Status: FAILED (persistence error)" >> "$result_file"
            fi
            # v8.20.0: Record failure for provider intelligence
            record_outcome "$agent_type" "$agent_type" "${task_type:-unknown}" "${phase:-unknown}" "fail" "$elapsed_ms" 2>/dev/null || true
            # v9.13: Record failure for circuit breaker. Failures before launch, local
            # persistence errors (74) and cancellation signals say nothing about
            # provider health.
            case "$OCTO_CAPTURE_LOCAL_FAILURE:$exit_code" in
                true:*|*:74|*:129|*:130|*:137|*:143) ;;
                *) type record_provider_failure &>/dev/null && record_provider_failure "$provider_prefix" "$exit_code" "$({ head -c 2048 "$temp_errors"; echo; tail -c 2048 "$temp_errors"; } 2>/dev/null)" >/dev/null 2>&1 || true ;;
            esac
        fi

        if [[ -n "$metrics_id" ]]; then
            if [[ "$exit_code" -eq 0 && "$_octo_success_status" != "failed" ]]; then
                local _usage_output=""
                [[ -s "$raw_output" ]] && _usage_output="$(cat "$raw_output")"
                [[ -n "$_usage_output" ]] || _usage_output="$(cat "$result_file" 2>/dev/null || true)"
                parse_task_metrics "$_usage_output"
                record_agent_complete "$metrics_id" "$agent_type" "$model" "$_usage_output" "${phase:-unknown}" \
                    "$_PARSED_TOKENS" "$_PARSED_TOOL_USES" "$_PARSED_DURATION_MS" \
                    "$_PARSED_INPUT_TOKENS" "$_PARSED_OUTPUT_TOKENS" \
                    "$_PARSED_CACHED_INPUT_TOKENS" "$_PARSED_CACHE_WRITE_TOKENS" \
                    "$_PARSED_REASONING_TOKENS" 2>/dev/null || true
            else
                local _usage_failure_state=failed
                [[ "$exit_code" -eq 124 ]] && _usage_failure_state=timeout
                record_agent_failure "$metrics_id" "${elapsed_ms:-0}" \
                    "${_octo_success_reason:-Provider exited with code $exit_code}" \
                    "$_usage_failure_state" 2>/dev/null || true
            fi
        fi

        # v7.19.0 P0.1: Verify result file has meaningful content
        local result_size
        result_size=$(wc -c < "$result_file" 2>/dev/null || echo "0")
        if [[ $result_size -lt 1024 ]] && [[ -s "$raw_output" ]]; then
            # Result file is suspiciously small but raw output exists - append raw output
            echo "" >> "$result_file"
            echo "## Raw Output (filter may have removed valid content)" >> "$result_file"
            echo "<!-- BEGIN-UNTRUSTED:provider=${agent_type}:stream=raw:nonce=${_untrusted_nonce} -->" >> "$result_file"
            echo '```' >> "$result_file"
            cat "$raw_output" >> "$result_file"
            echo '```' >> "$result_file"
            echo "<!-- END-UNTRUSTED:provider=${agent_type}:stream=raw:nonce=${_untrusted_nonce} -->" >> "$result_file"
        fi

        # Cleanup temp files (keep raw_output for debugging if result is empty)
        rm -f "$temp_input" "$temp_output" "$temp_errors"
        # Optional diagnostic persistence must not prevent worker completion.
        rm -f "$quota_fired_file" "${quota_fired_file}.stop" 2>/dev/null || true
        if [[ $result_size -ge 1024 ]]; then
            rm -f "$raw_output"  # Clean up if result looks good
        fi

        echo "# Completed: $(date)" >> "$result_file"

        # v8.7.0: Record result hash for integrity verification
        record_result_hash "$result_file"

        # Ensure file is fully written before background process exits
        sync

        # Write completion marker — used by tangle_develop to detect thread end
        # without relying on kill -0 (which tracks wrapper PID, not provider PID)
        local _spawn_exit="${exit_code:-0}"
        octopus_tangle_write_completion_marker "$task_id" "$_spawn_exit" || true

        local _hook_final_status="failed"
        if [[ "${_spawn_exit:-0}" -eq 0 ]]; then
            if [[ "${_octo_success_status:-ok}" == "failed" ]]; then
                _hook_final_status="failed"
            else
                _hook_final_status="completed"
            fi
        elif [[ "${_spawn_exit:-0}" -eq 124 ]]; then
            _hook_final_status="timeout"
        fi
        _octopus_agent_lifecycle_event "completed" "$agent_type" "$task_id" "$role" "$phase" "$OCTO_CAPTURED_SHELL_PID" "$result_file" "$_spawn_exit" "$_hook_final_status"

        # v8.19.0: Cleanup heartbeat (self-terminating monitor handles this too)
        cleanup_heartbeat "$OCTO_CAPTURED_SHELL_PID" 2>/dev/null || true
        exit "$_spawn_exit"
    ) &

    local pid=$!
    [[ "$_spawn_monitor_was_enabled" == "true" ]] || set +m

    # Do not hand a PID to callers until cancellation can find its registration.
    # A ready file also preserves acknowledgement when a fast worker has exited.
    local _ready_attempt=0
    while [[ ! -s "$_spawn_ready_file" && "$_ready_attempt" -lt 100 ]]; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.05
        _ready_attempt=$((_ready_attempt + 1))
    done
    if [[ ! -s "$_spawn_ready_file" ]]; then
        if _octopus_spawn_job_is_running "$pid"; then
            review_kill_process_tree_frozen "$pid" || true
        fi
        wait "$pid" 2>/dev/null || true
        if [[ -n "${OCTOPUS_SPAWN_IDENTITY_FILE:-}" && ! -L "$OCTOPUS_SPAWN_IDENTITY_FILE" && -s "$_spawn_ready_file" ]]; then cp "$_spawn_ready_file" "$OCTOPUS_SPAWN_IDENTITY_FILE" 2>/dev/null || true; fi
    rm -f "$_spawn_ready_file"
        octo_spawn_contract_finish "$_contract_seat_id" failed "" "" \
            "Worker registration failed or timed out" 74 "" >/dev/null 2>&1 || true
        [[ -n "$metrics_id" ]] && record_agent_failure "$metrics_id" 0 \
            "Worker registration failed or timed out" failed 2>/dev/null || true
        log ERROR "Worker registration failed for $task_id"
        return 74
    fi
    if [[ -n "${OCTOPUS_SPAWN_IDENTITY_FILE:-}" && ! -L "$OCTOPUS_SPAWN_IDENTITY_FILE" && -s "$_spawn_ready_file" ]]; then cp "$_spawn_ready_file" "$OCTOPUS_SPAWN_IDENTITY_FILE" 2>/dev/null || true; fi
    rm -f "$_spawn_ready_file"

    _octopus_agent_lifecycle_event "spawned" "$agent_type" "$task_id" "$role" "$phase" "$pid" "$result_file" "" "running"

    # v8.19.0: Start heartbeat monitor for agent process
    start_heartbeat_monitor "$pid" "$task_id"

    # The worker registers itself before dispatch and retires its exact entry
    # on exit. Parent-side registration can race with a fast worker's exit.

    log INFO "Agent spawned with PID: $pid"
    echo "$pid"
}

# #947: spawn_agent (below) can legitimately block for a while before it ever
# prints a provider PID, because it runs enforce_context_budget ->
# summarize_then_dispatch synchronously on an oversized prompt. Each configured
# summarizer candidate is bounded by compute_dynamic_timeout — which
# OCTOPUS_AGENT_TIMEOUT overrides directly (lib/heartbeat.sh). A fixed 120s
# wait window (the old 1200-attempt default) could be shorter than a single
# candidate's own budget, so a wrapper that was still legitimately working had
# its seat discarded by spawn_agent_capture_pid below. Derive the default window
# from the same per-candidate budget and the configured candidate count, so
# raising OCTOPUS_AGENT_TIMEOUT to help a slow provider can no longer cause its
# own spawn to be abandoned instead. Fall back to the historical five-seat
# estimate when dispatch.sh is not sourced, e.g. a test harness loading only
# this function. Split out from spawn_agent_capture_pid so the pure derivation
# is unit-testable without driving the real polling loop.
_octopus_spawn_summarizer_candidate_count() {
    local fallback_candidates=5 candidate_count candidates
    if ! declare -F octo_summarizer_candidates >/dev/null 2>&1; then
        printf '%s\n' "$fallback_candidates"
        return 0
    fi

    if ! candidates="$(octo_summarizer_candidates 2>/dev/null)"; then
        printf '%s\n' "$fallback_candidates"
        return 0
    fi
    candidate_count="$(printf '%s\n' "$candidates" | awk 'NF { count++ } END { print count + 0 }')"
    [[ "$candidate_count" =~ ^[1-9][0-9]*$ ]] || candidate_count=1
    printf '%s\n' "$candidate_count"
}

_octopus_spawn_pid_wait_default_attempts() {
    local preflight_candidates
    preflight_candidates="$(_octopus_spawn_summarizer_candidate_count)" || preflight_candidates=5
    local preflight_secs=360
    if declare -F compute_dynamic_timeout >/dev/null 2>&1; then
        preflight_secs=$(compute_dynamic_timeout complex 2>/dev/null) || preflight_secs=360
    fi
    [[ "$preflight_secs" =~ ^[0-9]+$ ]] || preflight_secs=360
    # compute_dynamic_timeout echoes OCTOPUS_AGENT_TIMEOUT verbatim when it's
    # set as an override, so a value like "0900" reaches here unmodified;
    # 10# forces base-10 so bash arithmetic doesn't misread a leading zero
    # as an octal prefix (which either errors out or silently truncates).
    local attempts=$(( (10#$preflight_secs * preflight_candidates + 60) * 10 ))
    (( attempts < 1200 )) && attempts=1200
    echo "$attempts"
}

_octopus_spawn_job_is_running() {
    # Consume the list so pipefail cannot turn a match into a SIGPIPE failure.
    jobs -pr | grep -Fx "$1" >/dev/null
}

# Launch spawn_agent in the background and return the inner provider PID that
# spawn_agent prints, not the short-lived wrapper PID from `$!`.
spawn_agent_capture_pid() {
    local agent_type="$1"
    local prompt="$2"
    local task_id="${3:-$(_octopus_next_spawn_task_id)}"
    local role="${4:-}"
    local phase="${5:-}"
    local use_fork="${6:-false}"
    local contract_task_id="${7:-$task_id}"
    local deadline="${8:-0}" deadline_reached=false
    if [[ "$deadline" -gt 0 ]] && (( $(date +%s) >= deadline )); then
        # This invocation has not started preparation or launched a worker.
        return 75
    fi
    local pid_file err_file id_file _cap_trap=""
    if ! pid_file=$(mktemp "${TMPDIR:-/tmp}/octo-spawn-pid.XXXXXX"); then
        return 1
    fi
    if ! err_file=$(mktemp "${TMPDIR:-/tmp}/octo-spawn-stderr.XXXXXX"); then
        rm -f "$pid_file" 2>/dev/null || true
        return 1
    fi
    if ! id_file=$(mktemp "${TMPDIR:-/tmp}/octo-spawn-identity.XXXXXX"); then
        rm -f "$pid_file" "$err_file" 2>/dev/null || true
        return 1
    fi
    if [[ "${OCTOPUS_SPAWN_PID_HANDOFF_FD:-}" == "9" ]]; then
        printf 'capture-file:%s\nidentity-file:%s\nstderr-file:%s\n' "$pid_file" "$id_file" "$err_file" >&9
    fi

    # Initialize session-stable earned-skills nonce in the parent shell BEFORE
    # backgrounding spawn_agent so sibling workers inherit identical prefix bytes.
    if declare -f octo_ensure_earned_skills_nonce >/dev/null 2>&1; then
        octo_ensure_earned_skills_nonce >/dev/null
    fi

    local report_prelaunch_refusal=false
    [[ "$phase" != tangle ]] || report_prelaunch_refusal=true
    OCTOPUS_SPAWN_IDENTITY_FILE="$id_file" \
        spawn_agent "$agent_type" "$prompt" "$task_id" "$role" "$phase" "$use_fork" "$contract_task_id" "$report_prelaunch_refusal" \
        8>&- >"$pid_file" 2>"$err_file" &
    local wrapper_pid=$!
    if [[ "${OCTOPUS_SPAWN_PID_HANDOFF_FD:-}" == "9" ]]; then
        printf 'wrapper:%s\n' "$wrapper_pid" >&9
    fi
    # Register EXIT trap AFTER forking spawn_agent so Bash 3.2 background subshells
    # cannot inherit it and delete $pid_file/$id_file when the wrapper exits.
    if [[ "${OCTOPUS_SPAWN_PID_HANDOFF_FD:-}" != "9" && "${BASH_SUBSHELL:-0}" -gt 0 ]]; then
        printf -v _cap_trap '[[ "${BASH_SUBSHELL:-0}" -eq %d ]] && rm -f %q %q %q 2>/dev/null || true' "$BASH_SUBSHELL" "$pid_file" "$err_file" "$id_file"
        # shellcheck disable=SC2064
        trap "$_cap_trap" EXIT
    fi

    local pid="" wrapper_status=0
    local attempts=0
    local default_max_attempts=1200
    if declare -F _octopus_spawn_pid_wait_default_attempts >/dev/null 2>&1; then
        default_max_attempts=$(_octopus_spawn_pid_wait_default_attempts) || default_max_attempts=1200
    fi

    local "max_attempts=${OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS:-$default_max_attempts}"
    if ! [[ "$max_attempts" =~ ^[1-9][0-9]*$ ]]; then
        log "WARN" "invalid OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS='$max_attempts'; using default $default_max_attempts" >&2
        max_attempts=$default_max_attempts
    fi
    while [[ $attempts -lt $max_attempts ]]; do
        if [[ "$deadline" -gt 0 ]] && (( $(date +%s) >= deadline )); then
            deadline_reached=true
            break
        fi
        pid=$(awk '/^[1-9][0-9]*$/ { value=$1 } END { print value }' "$pid_file" 2>/dev/null || true)
        [[ -n "$pid" ]] && break
        if ! kill -0 "$wrapper_pid" 2>/dev/null; then
            wait "$wrapper_pid" 2>/dev/null || wrapper_status=$?
            pid=$(awk '/^[1-9][0-9]*$/ { value=$1 } END { print value }' "$pid_file" 2>/dev/null || true)
            break
        fi
        sleep 0.1
        ((attempts++)) || true
    done

    # Reconcile pid_file right after polling: hand off a late PID unless deadline expired.
    if [[ "$deadline_reached" != true && "$deadline" -gt 0 ]] && (( $(date +%s) >= deadline )); then deadline_reached=true; pid=""; fi
    if [[ -z "$pid" && "$deadline_reached" != true && -s "$pid_file" ]]; then
        pid=$(awk '/^[1-9][0-9]*$/ { value=$1 } END { print value }' "$pid_file" 2>/dev/null || true)
    fi

    if [[ -z "$pid" ]]; then
        # Only the launcher's explicit, finished refusal permits replacement.
        if [[ "$phase" == tangle && "$wrapper_status" -eq 1 ]] &&
           grep -Fxq 'octopus: refused before worker launch' "$pid_file"; then
            cat "$err_file" >&2 2>/dev/null || true
            rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT
            return 75
        fi
        local _unverified_stop_rc=75 _term_rc=0 late_pid="" late_id=""
        [[ "$phase" == tangle ]] && _unverified_stop_rc=1
        # #736: reap the whole wrapper process tree (and any late worker PID on deadline).
        if [[ "$deadline_reached" == true ]] && declare -F review_kill_process_tree_frozen >/dev/null 2>&1; then
            if _octopus_spawn_job_is_running "$wrapper_pid"; then
                OCTO_PROCESS_CLEANUP_RESULT=""; _term_rc=0
                review_kill_process_tree_frozen "$wrapper_pid" || _term_rc=$?
                if [[ "$_term_rc" -ne 0 || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "survived" || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "unverified" ]]; then
                    cat "$err_file" >&2 2>/dev/null || true; log ERROR "Could not verify cleanup after the spawn deadline for $task_id" >&2
                    rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT; return "$_unverified_stop_rc"
                fi
            fi
        elif declare -F review_terminate_process_tree >/dev/null 2>&1; then
            OCTO_PROCESS_CLEANUP_RESULT=""; _term_rc=0
            review_terminate_process_tree "$wrapper_pid" 5 || _term_rc=$?
            if [[ "$_term_rc" -ne 0 || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "survived" || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "unverified" ]]; then
                cat "$err_file" >&2 2>/dev/null || true; log ERROR "Could not verify cleanup after failed spawn for $task_id (${OCTO_PROCESS_CLEANUP_RESULT:-unverified})" >&2
                rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT; return "$_unverified_stop_rc"
            fi
        else
            kill "$wrapper_pid" 2>/dev/null || true
        fi
        wait "$wrapper_pid" 2>/dev/null || true

        # Re-read pid_file after wrapper exit to catch a late registered worker PID.
        if [[ "$deadline_reached" != true && "$deadline" -gt 0 ]] && (( $(date +%s) >= deadline )); then deadline_reached=true; pid=""; fi
        [[ -s "$pid_file" ]] && late_pid=$(awk '/^[1-9][0-9]*$/ { value=$1 } END { print value }' "$pid_file" 2>/dev/null || true)
        if [[ -n "$late_pid" ]]; then
            if [[ "$deadline_reached" != true ]]; then
                pid="$late_pid"
            else
                [[ -s "$id_file" ]] && late_id=$(head -n 1 "$id_file" 2>/dev/null || true)
                OCTO_PROCESS_CLEANUP_RESULT="unverified"; _term_rc=1
                if [[ -n "$late_id" ]]; then
                    if declare -F review_kill_process_tree_frozen >/dev/null 2>&1; then
                        OCTO_PROCESS_CLEANUP_RESULT=""; _term_rc=0; review_kill_process_tree_frozen "$late_pid" "$late_id" || _term_rc=$?
                    elif declare -F review_terminate_process_tree >/dev/null 2>&1; then
                        OCTO_PROCESS_CLEANUP_RESULT=""; _term_rc=0; review_terminate_process_tree "$late_pid" 5 "$late_id" || _term_rc=$?
                    fi
                fi
                if [[ "$_term_rc" -ne 0 || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "survived" || "${OCTO_PROCESS_CLEANUP_RESULT:-}" == "unverified" ]]; then
                    cat "$err_file" >&2 2>/dev/null || true; log ERROR "Could not verify cleanup of late worker $late_pid after the spawn deadline for $task_id (${OCTO_PROCESS_CLEANUP_RESULT:-unverified})" >&2
                    rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT; return "$_unverified_stop_rc"
                fi
            fi
        fi

        if [[ -z "$pid" ]]; then
            cat "$err_file" >&2 2>/dev/null || true
            log "ERROR" "spawn_agent produced no provider PID for $task_id; refusing to track wrapper PID $wrapper_pid" >&2
            [[ -s "$pid_file" ]] && { tail -20 "$pid_file" >&2 || true; }
            rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT; return 1
        fi
    fi

    # parallel_execute opens fd 9 to an internal handoff file so its signal
    # handler can see the provider PID before this function returns. Keep the
    # channel opt-in so other capture callers retain their existing stdout-only
    # contract.
    if [[ "${OCTOPUS_SPAWN_PID_HANDOFF_FD:-}" == "9" ]]; then
        printf 'provider:%s\n' "$pid" >&9
    fi
    wait "$wrapper_pid" 2>/dev/null || true
    cat "$err_file" >&2 2>/dev/null || true
    if [[ -n "${OCTOPUS_CAPTURE_IDENTITY_FILE:-}" && ! -L "$OCTOPUS_CAPTURE_IDENTITY_FILE" && -s "$id_file" ]]; then cp "$id_file" "$OCTOPUS_CAPTURE_IDENTITY_FILE" 2>/dev/null || true; fi
    rm -f "$pid_file" "$err_file" "$id_file"; [[ -z "$_cap_trap" ]] || trap - EXIT
    echo "$pid"
}
