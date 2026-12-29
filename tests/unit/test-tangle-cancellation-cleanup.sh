#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    if [[ $# -gt 0 ]]; then
        export _C4_DEADLINE_SOURCE_ROOT="$1"
    fi
    run_groups 'tangle-cancellation-cleanup
        tangle-deadline-exit-race
        tangle-missing-done-marker
        tangle-late-completion-reconcile' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-cancellation-cleanup)
# Regression coverage for #900: cancelling Tangle must terminate every provider
# descendant, reconcile its runtime ledger, and prevent post-cancel writes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

log() { :; }
octo_provider_identity_from_agent_type() { printf '%s\n' "${1%%-*}"; }
get_agent_model() { printf '%s\n' "fixture-model"; }

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/events.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/review.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
source "$PROJECT_ROOT/scripts/lib/pid-ledger.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/spawn.sh"

test_suite "Tangle cancellation cleanup (#900)"

worker_pid=""
worker_child_pid=""

cleanup_tangle_processes() {
    local pid
    for pid in "$worker_child_pid" "$worker_pid"; do
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
}
after_all cleanup_tangle_processes

process_is_running() {
    local pid="$1" stat
    kill -0 "$pid" 2>/dev/null || return 1
    stat=$(ps -o stat= -p "$pid" 2>/dev/null | tr -d '[:space:]') || return 1
    [[ -n "$stat" && "$stat" != Z* ]]
}

test_case "tangle cancellation helper is available"
if declare -F octopus_tangle_cancel_active >/dev/null 2>&1; then
    test_pass
else
    test_fail "octopus_tangle_cancel_active is missing"
    octopus_tangle_cancel_active() { :; }
fi

test_case "portable child enumeration prefers POSIX ps selection"
if declare -f review_child_pids | grep -Fq 'ps -A -o pid= -o ppid='; then
    test_pass
else
    test_fail "review_child_pids lacks the POSIX ps -A fallback"
fi

test_case "frozen cancellation never signals its own worker group"
self_guard_rc=0
review_kill_process_tree_frozen "$$" 2>/dev/null || self_guard_rc=$?
if [[ "$self_guard_rc" != 0 && "$OCTO_PROCESS_CLEANUP_RESULT" == unverified ]]; then
    test_pass
else
    test_fail "cancellation helper lacks orchestrator PID/group self-protection"
fi

test_case "PID ledger pruning uses the spawn ledger lock"
prune_definition="$(declare -f _octopus_tangle_prune_pid_ledger)"
if grep -Fq 'octopus_pid_prune' <<< "$prune_definition"; then
    test_pass
else
    test_fail "Tangle PID ledger pruning is not serialized with spawn appends"
fi

test_case "PID ledger pruning stops when lock acquisition fails"
PID_FILE="$TEST_TMP_DIR/lock-failure-pids"
printf '%s\n' '101:codex:tangle-lock-failure-0' '202:qwen:other-task' > "$PID_FILE"
saved_prune_impl="$(declare -f octopus_pid_prune)"
octopus_pid_prune() { return 1; }
set +e
_octopus_tangle_prune_pid_ledger 'lock-failure'
lock_failure_rc=$?
set -e
eval "$saved_prune_impl"
if [[ "$lock_failure_rc" -ne 0 ]] \
   && grep -q 'tangle-lock-failure-0' "$PID_FILE" \
   && grep -q 'other-task' "$PID_FILE"; then
    test_pass
else
    test_fail "failed lock returned $lock_failure_rc or allowed PID ledger pruning"
fi

test_case "workflow loader reports missing cancellation helpers and clears its path variable"
loader_lib="$TEST_TMP_DIR/missing-cancellation/lib"
loader_stderr="$TEST_TMP_DIR/missing-cancellation.stderr"
mkdir -p "$loader_lib"
cp "$PROJECT_ROOT/scripts/lib/"*.sh "$loader_lib/"
rm "$loader_lib/review.sh"
if bash -c '
    unset -f review_kill_process_tree_frozen review_kill_descendants_frozen
    source "$1" 2> "$2"
    [[ -z "${_octo_review_lib+x}" ]]
' _ "$loader_lib/workflows.sh" "$loader_stderr" \
   && grep -Fxc "ERROR: missing Tangle cancellation helpers: $loader_lib/review.sh" \
       "$loader_stderr" >/dev/null; then
    test_pass
else
    test_fail "workflow cancellation helper loading can still fail silently"
fi

test_case "Tangle refuses dispatch when cancellation helpers are unavailable"
dispatch_marker="$TEST_TMP_DIR/unexpected-provider-dispatch"
rm -f "$dispatch_marker"
behavioral_guarded=false
if (
    unset -f review_kill_process_tree_frozen review_kill_descendants_frozen
    run_agent_sync() {
        : > "$dispatch_marker"
        return 0
    }
    DRY_RUN=false
    _tangle_develop_in_workspace "guard test"
) >/dev/null 2>&1; then
    behavioral_guarded=false
elif [[ ! -e "$dispatch_marker" ]]; then
    behavioral_guarded=true
fi

workspace_definition="$(declare -f _tangle_develop_in_workspace)"
helper_guard_line=$(awk '/declare -F review_kill_process_tree_frozen/ { print NR; exit }' <<< "$workspace_definition")
dispatch_line=$(awk '/run_agent_sync|tangle_run_decomposition_fallbacks/ { print NR; exit }' <<< "$workspace_definition")
trap_line=$(awk "/trap 'octopus_tangle_handle_signal/ { print NR; exit }" <<< "$workspace_definition")
if [[ "$behavioral_guarded" == "true" ]] \
   && [[ "$helper_guard_line" =~ ^[0-9]+$ ]] \
   && [[ "$dispatch_line" =~ ^[0-9]+$ ]] \
   && [[ "$trap_line" =~ ^[0-9]+$ ]] \
   && (( helper_guard_line < dispatch_line )) \
   && (( helper_guard_line < trap_line )) \
   && grep -Fq 'declare -F review_kill_descendants_frozen' <<< "$workspace_definition" \
   && grep -Fq 'refusing to start provider work' <<< "$workspace_definition"; then
    test_pass
else
    test_fail "Tangle does not behaviorally fail closed before provider dispatch and signal-trap installation"
fi

test_case "TERM reaps ledger-only worker tree and prevents late writes"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$WORKSPACE_DIR/results"
PID_FILE="$WORKSPACE_DIR/pids"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"

child_pid_file="$TEST_TMP_DIR/worker-child.pid"
late_write="$TEST_TMP_DIR/late-write"
allow_late_write="$TEST_TMP_DIR/allow-late-write"
gate_timeout="$TEST_TMP_DIR/late-write-gate-timeout"
bash -c '
    trap "" TERM
    (
        # Keep the child alive until cancellation has run, even on a slow host.
        for ((attempt = 0; attempt < 200; attempt++)); do
            if [[ -e "$2" ]]; then
                : > "$3"
                exit
            fi
            sleep 0.05
        done
        : > "$4"
        exit 1
    ) &
    printf "%s\n" "$!" > "$1"
    wait
' _ "$child_pid_file" "$allow_late_write" "$late_write" "$gate_timeout" &
worker_pid=$!

attempt=0
while [[ ! -s "$child_pid_file" && "$attempt" -lt 100 ]]; do
    sleep 0.02
    attempt=$((attempt + 1))
done
worker_child_pid="$(cat "$child_pid_file" 2>/dev/null || true)"

task_group="900001"
task_id="tangle-${task_group}-0"
result_file="$RESULTS_DIR/codex-${task_id}.md"
printf '# Agent: codex\n# Task ID: %s\n\n## Output\npartial output\n' "$task_id" > "$result_file"
octopus_pid_register "$worker_pid" codex "$task_id" >/dev/null

# Exercise the signal handoff window: the worker reached the authoritative PID
# ledger before spawn_agent_capture_pid returned it to the in-memory array.
OCTOPUS_ACTIVE_TANGLE_TASK_GROUP="$task_group"
OCTOPUS_ACTIVE_TANGLE_TMUX="false"
OCTOPUS_ACTIVE_TANGLE_PIDS=()
OCTOPUS_ACTIVE_TANGLE_AGENTS=()
OCTOPUS_ACTIVE_TANGLE_TASK_IDS=()

octopus_tangle_cancel_active TERM
: > "$allow_late_write"
wait "$worker_pid" 2>/dev/null || true

if ! process_is_running "$worker_pid" \
   && ! process_is_running "$worker_child_pid" \
   && [[ ! -e "$late_write" && ! -e "$gate_timeout" ]]; then
    test_pass
else
    test_fail "worker tree survived cancellation, wrote late, or timed out before the test released it"
fi

test_case "cancellation records terminal state and prunes runtime metadata"
done_file="$WORKSPACE_DIR/.octo/agents/${task_id}.done"
if [[ "$(cat "$done_file" 2>/dev/null || true)" == "cancelled" ]] \
   && grep -q '^## Status: CANCELLED - PARTIAL RESULTS' "$result_file" \
   && ! grep -q "$task_id" "$PID_FILE" 2>/dev/null \
   && [[ -z "${OCTOPUS_ACTIVE_TANGLE_TASK_GROUP:-}" ]]; then
    test_pass
else
    test_fail "cancelled Tangle task lacks terminal marker, result status, ledger cleanup, or state reset"
fi

test_case "cancellation reaps provider spawned before PID ledger handoff"
preledger_write="$TEST_TMP_DIR/preledger-late-write"
allow_preledger_write="$TEST_TMP_DIR/allow-preledger-late-write"
bash -c '
    trap "" TERM
    (
        # Write only after cancellation has run, even on a slow host.
        for ((attempt = 0; attempt < 200; attempt++)); do
            [[ -e "$2" ]] && break
            sleep 0.05
        done
        : > "$1"
    ) &
    wait
' _ "$preledger_write" "$allow_preledger_write" &
preledger_pid=$!
OCTOPUS_ACTIVE_TANGLE_TASK_GROUP="900002"
OCTOPUS_ACTIVE_TANGLE_TMUX="false"
OCTOPUS_ACTIVE_TANGLE_PIDS=("")
OCTOPUS_ACTIVE_TANGLE_AGENTS=("codex")
OCTOPUS_ACTIVE_TANGLE_TASK_IDS=("tangle-900002-0")
: > "$PID_FILE"

octopus_tangle_cancel_active TERM
: > "$allow_preledger_write"
wait "$preledger_pid" 2>/dev/null || true
sleep 1

if ! process_is_running "$preledger_pid" && [[ ! -e "$preledger_write" ]]; then
    test_pass
else
    kill -KILL "$preledger_pid" 2>/dev/null || true
    test_fail "provider survived cancellation before PID ledger handoff"
fi

test_case "cancellation recognizes both verified workers when a replacement reuses the task ID"
if (
    task_id=tangle-900003-0
    OCTOPUS_ACTIVE_TANGLE_TASK_GROUP=900003
    OCTOPUS_ACTIVE_TANGLE_TMUX=false
    OCTOPUS_ACTIVE_TANGLE_PIDS=(42001)
    OCTOPUS_ACTIVE_TANGLE_AGENTS=(claude-sonnet)
    OCTOPUS_ACTIVE_TANGLE_TASK_IDS=("$task_id")
    octopus_pid_verified_rows() {
        printf '42001:codex:%s:old-identity\n42002:claude-sonnet:%s:new-identity\n' "$task_id" "$task_id"
    }
    review_kill_process_tree_frozen() {
        printf '%s %s\n' "$1" "$2" >> "$TEST_TMP_DIR/replacement-cancelled"
    }
    review_kill_descendants_frozen() { :; }
    : > "$PID_FILE"
    octopus_tangle_cancel_active TERM &&
        [[ "$(cat "$TEST_TMP_DIR/replacement-cancelled")" == $'42001 old-identity\n42002 new-identity' ]]
); then
    test_pass
else
    test_fail "a verified replacement or previous worker was missing from cancellation"
fi

test_case "exited group leader is not authority to signal an orphan group"
group_child_pid_file="$TEST_TMP_DIR/group-child.pid"
group_late_write="$TEST_TMP_DIR/group-late-write"
# Give this fixture its own group to exercise the exited-leader boundary.
python3 -I -B - "$BASH" "$group_child_pid_file" "$group_late_write" <<'PY_ORPHAN' &
import os
import sys

bash, pid_file, late_write = sys.argv[1:]
os.setpgid(0, 0)
os.execv(bash, [bash, "-c", r"""
    (
        trap "" TERM
        sleep 1
        : > "$2"
    ) &
    printf "%s\n" "$!" > "$1"
""", "_", pid_file, late_write])
PY_ORPHAN
group_leader_pid=$!
wait "$group_leader_pid" 2>/dev/null || true
group_child_pid="$(cat "$group_child_pid_file" 2>/dev/null || true)"

review_kill_process_tree_frozen "$group_leader_pid"
orphan_cleanup_result="$OCTO_PROCESS_CLEANUP_RESULT"
sleep 1.1

if [[ -n "$group_child_pid" ]] \
   && ! process_is_running "$group_child_pid" \
   && [[ -e "$group_late_write" && "$orphan_cleanup_result" == already-exited ]]; then
    test_pass
else
    kill -KILL "$group_child_pid" 2>/dev/null || true
    test_fail "cancellation inferred ownership from an exited group leader"
fi

test_case "tangle signal handler maps TERM to exit 143"
if env "HOME=$TEST_TMP_DIR/signal-home" bash -c '
    source "'"$PROJECT_ROOT"'/scripts/lib/workflows.sh"
    OCTOPUS_ACTIVE_TANGLE_TASK_GROUP="signal-term"
    WORKSPACE_DIR="'"$TEST_TMP_DIR"'/signal-workspace"
    RESULTS_DIR="$WORKSPACE_DIR/results"
    PID_FILE="$WORKSPACE_DIR/pids"
    octopus_tangle_handle_signal TERM
' >/dev/null 2>&1; then
    signal_rc=0
else
    signal_rc=$?
fi
if [[ "$signal_rc" -eq 143 ]]; then test_pass; else test_fail "TERM returned $signal_rc instead of 143"; fi

test_case "orchestrator signal traps cancel work and exit"
orchestrator_source="$PROJECT_ROOT/scripts/orchestrate.sh"
if grep -Fq "trap 'octopus_orchestrator_handle_signal TERM' TERM" "$orchestrator_source" \
   && grep -Fq "trap 'octopus_orchestrator_handle_signal INT' INT" "$orchestrator_source" \
   && grep -Fq "trap 'octopus_orchestrator_handle_exit \"\$?\"' EXIT" "$orchestrator_source" \
   && ! grep -Fq "trap 'rm -rf \"\$OCTOPUS_TMP_DIR\"' EXIT INT TERM" "$orchestrator_source"; then
    test_pass
else
    test_fail "top-level orchestrator still swallows INT/TERM without cancellation and exit"
fi

test_case "targeted kill ignores a nonexistent PID"
if declare -F kill_agents >/dev/null 2>&1; then
    unset -f kill_agents
fi
eval "$(sed -n '/^kill_agents() {/,/^}/p' "$orchestrator_source")"
dead_target="2147480000"
printf '%s:%s:%s\n' "$dead_target" "codex" "dead-target" > "$PID_FILE"
targeted_kill_log="$TEST_TMP_DIR/targeted-kill.log"
targeted_kill_invoked="$TEST_TMP_DIR/targeted-kill-invoked"
log() { printf '%s %s\n' "$1" "$2" >> "$targeted_kill_log"; }
original_frozen_kill_definition="$(declare -f review_kill_process_tree_frozen)"
review_kill_process_tree_frozen() { : > "$targeted_kill_invoked"; }
kill_agents "dead-target"
unset -f review_kill_process_tree_frozen
eval "$original_frozen_kill_definition"
log() { :; }
if [[ ! -e "$targeted_kill_invoked" ]] \
   && ! grep -Fq "Killed codex ($dead_target)" "$targeted_kill_log" 2>/dev/null; then
    test_pass
else
    test_fail "targeted kill signaled or reported a dead PID"
fi

test_case "targeted kill rejects PID zero before liveness probing"
: > "$targeted_kill_log"
rm "$targeted_kill_invoked" 2>/dev/null || true
printf '%s:%s:%s\n' "0" "codex" "zero-target" > "$PID_FILE"
log() { printf '%s %s\n' "$1" "$2" >> "$targeted_kill_log"; }
review_kill_process_tree_frozen() { : > "$targeted_kill_invoked"; }
kill_agents "zero-target"
unset -f review_kill_process_tree_frozen
eval "$original_frozen_kill_definition"
log() { :; }
if [[ ! -e "$targeted_kill_invoked" ]] \
   && grep -Fq 'invalid tracked PID: 0' "$targeted_kill_log" \
   && ! grep -Fq 'Killed codex (0)' "$targeted_kill_log"; then
    test_pass
else
    test_fail "targeted kill accepted PID zero"
fi

test_case "unexpected orchestrator exit cancels registered Tangle work"
if declare -F octopus_orchestrator_handle_exit >/dev/null 2>&1; then
    unset -f octopus_orchestrator_handle_exit
fi
eval "$(sed -n '/^octopus_in_orchestrator_process() {/,/^}/p' "$orchestrator_source")"
eval "$(sed -n '/^octopus_orchestrator_handle_exit() {/,/^}/p' "$orchestrator_source")"
exit_cleanup_log="$TEST_TMP_DIR/exit-cleanup.log"
octopus_orchestrator_cancel_active() { printf 'cancel:%s\n' "$1" >> "$exit_cleanup_log"; }
octopus_cleanup_tmp() { printf 'tmp\n' >> "$exit_cleanup_log"; }
if declare -F octopus_orchestrator_handle_exit >/dev/null 2>&1; then
    if ( octo_capture_current_shell_pid && OCTOPUS_ORCHESTRATOR_PID=$OCTO_CAPTURED_SHELL_PID && octopus_orchestrator_handle_exit 37 ); then exit_handler_rc=0; else exit_handler_rc=$?; fi
else
    exit_handler_rc=127
fi
if [[ "$exit_handler_rc" -eq 37 ]] \
   && grep -q '^cancel:TERM$' "$exit_cleanup_log" 2>/dev/null \
   && grep -q '^tmp$' "$exit_cleanup_log" 2>/dev/null; then
    test_pass
else
    test_fail "EXIT handler did not cancel active work, preserve status 37, and clean temp state"
fi

test_case "unknown process ownership never permits orchestrator cleanup"
if (
    unset BASHPID
    OCTOPUS_ORCHESTRATOR_PID=$$
    octo_capture_current_shell_pid() { OCTO_CAPTURED_SHELL_PID=""; return 1; }
    octopus_in_orchestrator_process
); then
    test_fail "unknown PID was allowed to clean up the shared run"
else
    test_pass
fi

test_case "unknown process ownership blocks EXIT cleanup"
unknown_owner_cleanup_log="$TEST_TMP_DIR/unknown-owner-exit-cleanup.log"
: > "$unknown_owner_cleanup_log"
octopus_orchestrator_cancel_active() { printf 'cancel:%s\n' "$1" >> "$unknown_owner_cleanup_log"; }
octopus_cleanup_tmp() { printf 'tmp\n' >> "$unknown_owner_cleanup_log"; }
if (
    unset BASHPID
    OCTOPUS_ORCHESTRATOR_PID=$$
    octo_capture_current_shell_pid() { OCTO_CAPTURED_SHELL_PID=""; return 1; }
    octopus_orchestrator_handle_exit 37
); then
    unknown_owner_exit_rc=0
else
    unknown_owner_exit_rc=$?
fi
if [[ "$unknown_owner_exit_rc" -eq 37 && ! -s "$unknown_owner_cleanup_log" ]]; then
    test_pass
else
    test_fail "EXIT handler cleaned up with unknown process ownership (rc=$unknown_owner_exit_rc, log: $(tr '\n' ' ' < "$unknown_owner_cleanup_log"))"
fi

test_case "the Bash 3.2 PID fallback recognizes the owning shell"
if (
    unset BASHPID
    octo_capture_current_shell_pid || exit 1
    OCTOPUS_ORCHESTRATOR_PID=$OCTO_CAPTURED_SHELL_PID
    octopus_in_orchestrator_process
); then
    test_pass
else
    test_fail "portable PID capture did not recognize its own shell"
fi

test_case "a subshell that re-armed the orchestrator traps leaves the run and its temp state alone"
if declare -F octopus_orchestrator_handle_signal >/dev/null 2>&1; then
    unset -f octopus_orchestrator_handle_signal
fi
eval "$(sed -n '/^octopus_orchestrator_handle_signal() {/,/^}/p' "$orchestrator_source")"
subshell_cleanup_log="$TEST_TMP_DIR/subshell-cleanup.log"
term_trap_marker="$TEST_TMP_DIR/subshell-term-trap"
ready_file="$TEST_TMP_DIR/subshell-ready"
: > "$subshell_cleanup_log"
octopus_orchestrator_cancel_active() { printf 'cancel:%s\n' "$1" >> "$subshell_cleanup_log"; }
octopus_cleanup_tmp() { printf 'tmp\n' >> "$subshell_cleanup_log"; }
OCTOPUS_ORCHESTRATOR_PID=$$
# Same shape as the correction stall watchdog: a background worker restores
# the orchestrator's TERM trap from $(trap -p TERM), then receives SIGTERM.
(
    trap 'printf "%s\n" handled > "$term_trap_marker"; octopus_orchestrator_handle_signal TERM' TERM
    trap 'octopus_orchestrator_handle_exit "$?"' EXIT
    saved_term_trap=$(trap -p TERM)
    trap ':' TERM
    eval "$saved_term_trap"
    sleep 30 &
    printf '%s\n' "$!" > "$ready_file"
    wait
) &
worker_pid=$!
ready=false
for ((attempt=0; attempt<100; attempt++)); do
    if [[ -s "$ready_file" ]]; then ready=true; break; fi
    sleep 0.05
done
if [[ "$ready" == true ]]; then
    IFS= read -r worker_child_pid < "$ready_file"
    kill -TERM "$worker_pid" 2>/dev/null || true
    if wait "$worker_pid"; then worker_rc=0; else worker_rc=$?; fi
    if [[ "$worker_rc" -eq 143 && -s "$term_trap_marker" && ! -s "$subshell_cleanup_log" ]]; then
        test_pass
    else
        test_fail "subshell TERM handler was not proved or ran orchestrator cleanup (rc=$worker_rc, log: $(tr '\n' ' ' < "$subshell_cleanup_log"))"
    fi
else
    test_fail "worker did not install its signal traps before the readiness deadline"
fi
cleanup_tangle_processes
worker_pid=""
worker_child_pid=""

test_summary
;;

tangle-deadline-exit-race)
# Deterministic worker exit during deadline ledger inspection, without signaling
# real processes. The production watcher must still reject unverified live PIDs.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCE_ROOT="${1:-${_C4_DEADLINE_SOURCE_ROOT:-$PROJECT_ROOT}}"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Tangle deadline identity exit race"

# A successful liveness probe wins when state inspection is unavailable.
for process_state in empty failing running zombie exiting gone; do
    test_case "process state inspection: $process_state"
    if (
        source "$SOURCE_ROOT/scripts/lib/workflows.sh"
        kill() { [[ "$process_state" != gone && "${1:-}" == -0 ]]; }
        ps() {
            case "$process_state" in
                empty) return 0 ;;
                failing) return 1 ;;
                running) printf 'R+\n' ;;
                zombie) printf 'Z+\n' ;;
                exiting) printf 'X\n' ;;
            esac
        }
        case "$process_state" in
            empty|failing|running) tangle_process_is_active_non_zombie 424242 ;;
            *) ! tangle_process_is_active_non_zombie 424242 ;;
        esac
    ); then
        test_pass
    else
        test_fail "unsafe liveness classification for $process_state"
    fi
done

run_deadline_case() (
    local scenario="$1" fixture="$TEST_TMP_DIR/$1"
    mkdir -p "$fixture/workspace/.octo/agents" "$fixture/results"
    source "$SOURCE_ROOT/scripts/lib/workflows.sh"
    WORKSPACE_DIR="$fixture/workspace"
    RESULTS_DIR="$fixture/results"
    OCTOPUS_TANGLE_DEADLINE=1
    CYAN="" NC=""
    local pids=(424242) task_ids=(deadline-race) clock=100 polls=0
    printf 0 > "$fixture/clock"
    log() { printf '%s %s\n' "$1" "$2" >> "$fixture/log"; }
    date() {
        if [[ "${1:-}" == +%s ]]; then
            clock=$(<"$fixture/clock")
            printf '%s' "$((clock + 2))" > "$fixture/clock"
            printf '%s\n' "$clock"
        else
            command date "$@"
        fi
    }
    # Initialization sets deadline=1; the next virtual reading exceeds it.
    tangle_process_is_active_non_zombie() { [[ ! -e "$fixture/exited" ]]; }
    sleep() {
        polls=$((polls + 1))
        ((polls < 4)) || exit 85
    }
    octopus_pid_verified_rows() {
        case "$scenario" in
            exited|completed) : > "$fixture/exited" ;;
            ledger-failure) : > "$fixture/exited"; return 1 ;;
        esac
        case "$scenario" in
            completed|active-late-marker)
                printf '0\n' > "$WORKSPACE_DIR/.octo/agents/deadline-race.done" ;;
            verified|kill-failure|retire-failure)
                printf '424242:codex:deadline-race:owned-identity\n' ;;
        esac
    }
    review_kill_process_tree_frozen() {
        printf '%s:%s\n' "$1" "$2" >> "$fixture/kills"
        [[ "$scenario" != kill-failure ]] || return 1
        : > "$fixture/exited"
    }
    octopus_pid_retire() {
        printf '%s:%s:%s\n' "$1" "$2" "$3" >> "$fixture/retire"
        [[ "$scenario" != retire-failure ]]
    }
    local rc=0 marker="$WORKSPACE_DIR/.octo/agents/deadline-race.done"
    tangle_wait_for_subtasks deadline-race > "$fixture/output" 2>&1 || rc=$?
    case "$scenario" in
        exited)
            [[ "$rc" == 0 && -f "$marker" && "$(<"$marker")" == timeout &&
               ! -e "$fixture/kills" && ! -e "$fixture/retire" ]] ;;
        completed)
            [[ "$rc" == 0 && "$(<"$marker")" == 0 && ! -e "$fixture/kills" ]] ;;
        verified)
            [[ "$rc" == 0 && "$(<"$marker")" == timeout &&
               "$(<"$fixture/kills")" == '424242:owned-identity' &&
               "$(<"$fixture/retire")" == '424242:deadline-race:owned-identity' ]] ;;
        active-late-marker)
            [[ "$rc" == 1 && "$(<"$marker")" == 0 && ! -e "$fixture/kills" ]] ;;
        active|ledger-failure)
            [[ "$rc" == 1 && ! -e "$marker" && ! -e "$fixture/kills" ]] ;;
        kill-failure)
            [[ "$rc" == 1 && ! -e "$marker" && ! -e "$fixture/retire" ]] ;;
        retire-failure)
            [[ "$rc" == 1 && ! -e "$marker" && -e "$fixture/retire" ]] ;;
    esac
)

for scenario in exited completed active active-late-marker verified ledger-failure kill-failure retire-failure; do
    test_case "deadline inspection: $scenario"
    if run_deadline_case "$scenario"; then
        test_pass
    else
        test_fail "deadline state contract failed for $scenario"
    fi
done
test_summary
;;

tangle-missing-done-marker)
# Regression checks for tangle wait loop recovery when a wrapper exits without a .done marker.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle missing done marker recovery"

# These tests exercise tangle dispatch/validation behavior, not contextual review.
export OCTOPUS_TANGLE_CODE_REVIEW=false
export OCTOPUS_TANGLE_RUN_WORKTREE=false

WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

source "$PROJECT_ROOT/scripts/lib/testing.sh"
# shellcheck source=/dev/null
source "$WORKFLOWS"

# The write-scope gate inspects PROJECT_ROOT. Use a private repository so files
# written by suites running in parallel cannot fail it.
PROJECT_ROOT="$TEST_TMP_DIR/repo"
mkdir -p "$PROJECT_ROOT/scripts/lib"
: > "$PROJECT_ROOT/scripts/lib/workflows.sh"
git -C "$PROJECT_ROOT" init -q
git -C "$PROJECT_ROOT" add .
git -C "$PROJECT_ROOT" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
    commit -q --no-verify -m fixture
cd "$PROJECT_ROOT"

CYAN=""
MAGENTA=""
GREEN=""
YELLOW=""
RED=""
NC=""
TMUX_MODE=false
OCTOPUS_TANGLE_MISSING_MARKER_GRACE=0
DRY_RUN=false
SUPPORTS_PARALLEL_FILE_SAFETY=false
RESULTS_DIR="$TEST_TMP_DIR/results"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
PID_FILE="$WORKSPACE_DIR/pids"
LOG_CAPTURE_FILE="$TEST_TMP_DIR/tangle.log"
DATE_COUNTER_FILE="$TEST_TMP_DIR/date-counter"
SLEEP_COUNTER_FILE="$TEST_TMP_DIR/sleep-counter"
ACTIVE_ROOT_PID_FILE="$TEST_TMP_DIR/active-root.pid"
ACTIVE_ROOT_RELEASE_FILE="$TEST_TMP_DIR/active-root.release"
ACTIVE_ROOT_COMPLETED_FILE="$TEST_TMP_DIR/active-root.completed"
FIXTURE_MODE="dead"
DATE_MODE="constant"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"

log() {
    printf '%s %s\n' "${1:-}" "${2:-}" >> "$LOG_CAPTURE_FILE"
}
octopus_phase_banner() { :; }
design_review_ceremony() { :; }
display_workflow_cost_estimate() { return 0; }
reset_provider_lockouts() { :; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
validate_tangle_results() { :; }
run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'SCOPE_REVIEW: NONE' 'REASONS: fixture decomposition is adequate'
        return 0
    fi
    printf '%s\n' "1. [CODING] failed marker task. Files: scripts/lib/workflows.sh — Task: recover a missing completion marker"
}
spawn_agent_capture_pid() {
    local task_id="$3"
    if [[ "$FIXTURE_MODE" == "spoofed-success" ]]; then
        local result_file="$RESULTS_DIR/codex-${task_id}.md"
        printf '%s\n' '# Agent: codex' > "$result_file"
        write_agent_result_prompt "$result_file" 'failed task'
        printf '%s\n' '# Started: test' '<!-- BEGIN-UNTRUSTED:provider=codex:nonce=0123456789abcdef0123456789abcdef -->' '## Output' 'partial output' '<!-- END-UNTRUSTED:provider=codex:nonce=0123456789abcdef0123456789abcdef -->' '## Status: FAILED (exit code: 1)' '## Raw Output (filter may have removed valid content)' '<!-- BEGIN-UNTRUSTED:provider=codex:stream=raw:nonce=0123456789abcdef0123456789abcdef -->' '```' '## Status: SUCCESS' '```' '<!-- END-UNTRUSTED:provider=codex:stream=raw:nonce=0123456789abcdef0123456789abcdef -->' >> "$result_file"
        printf '1\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        printf '%s\n' "2147480000"
        return 0
    fi
    cat > "$RESULTS_DIR/codex-${task_id}.md" <<EOF
# Agent: codex
# Task ID: $task_id
# Role: implementer
# Prompt: failed marker task
# Started: test

## Output
EOF
    if [[ "$FIXTURE_MODE" == "active-root" ]]; then
        bash -c '
            while [[ ! -e "$1" ]]; do :; done
            printf "0\n" > "$2"
            : > "$3"
        ' _ "$ACTIVE_ROOT_RELEASE_FILE" "$WORKSPACE_DIR/.octo/agents/${task_id}.done" \
            "$ACTIVE_ROOT_COMPLETED_FILE" \
            >/dev/null 2>&1 &
        local active_root_pid="$!"
        printf '%s\n' "$active_root_pid" > "$ACTIVE_ROOT_PID_FILE"
        octopus_pid_register "$active_root_pid" codex "$task_id" >/dev/null
        printf '%s\n' "$active_root_pid"
        return 0
    fi
    # Use a numeric PID outside the platform range. A real reaped PID can be
    # recycled immediately by the test's own ps/date helpers, making a dead
    # worker look live and turning cleanup into a signal against the fixture.
    printf '%s\n' "2147480000"
}
sleep() {
    local count
    mkdir -p "$(dirname "$SLEEP_COUNTER_FILE")"
    [[ -f "$SLEEP_COUNTER_FILE" ]] || printf '0' > "$SLEEP_COUNTER_FILE"
    count=$(<"$SLEEP_COUNTER_FILE")
    count=$((count + 1))
    printf '%s' "$count" > "$SLEEP_COUNTER_FILE"
    if [[ "$FIXTURE_MODE" == "active-root" && $count -eq 1 ]]; then
        : > "$ACTIVE_ROOT_RELEASE_FILE"
        command sleep 0.1
    fi
    if [[ $count -gt 5 ]]; then
        # Do not let a regression hang CI forever. Force a completion marker so
        # tangle_develop can return; the assertions below fail via the counter.
        rm -f "$WORKSPACE_DIR/.octo/agents" 2>/dev/null || true
        mkdir -p "$WORKSPACE_DIR/.octo/agents"
        printf '0' > "$WORKSPACE_DIR/.octo/agents/tangle-100-0.done"
        if [[ -s "$ACTIVE_ROOT_PID_FILE" ]]; then
            kill -KILL "$(cat "$ACTIVE_ROOT_PID_FILE")" 2>/dev/null || true
        fi
    fi
}
date() {
    if [[ "${1:-}" == "+%s" ]]; then
        local count
        mkdir -p "$(dirname "$DATE_COUNTER_FILE")"
        [[ -f "$DATE_COUNTER_FILE" ]] || printf '0' > "$DATE_COUNTER_FILE"
        count=$(<"$DATE_COUNTER_FILE")
        count=$((count + 1))
        printf '%s' "$count" > "$DATE_COUNTER_FILE"
        if [[ "$DATE_MODE" == "advancing" ]]; then
            printf '%s\n' "$((100 + count))"
        else
            printf '%s\n' "100"
        fi
        return 0
    fi
    command date "$@"
}

reset_fixture() {
    rm -rf "$RESULTS_DIR" "$WORKSPACE_DIR" "$LOG_CAPTURE_FILE"
    mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"
    printf '0' > "$DATE_COUNTER_FILE"
    printf '0' > "$SLEEP_COUNTER_FILE"
    : > "$ACTIVE_ROOT_PID_FILE"
    rm -f "$ACTIVE_ROOT_RELEASE_FILE"
    rm -f "$ACTIVE_ROOT_COMPLETED_FILE"
    : > "$PID_FILE"
    FIXTURE_MODE="dead"
    DATE_MODE="constant"
}

test_case "dead wrapper writes missing-done-marker and failed status before deadline"
reset_fixture
missing_marker_output="$TEST_TMP_DIR/missing-marker.out"
if tangle_develop "missing marker task" >"$missing_marker_output" 2>&1; then
    result_file=$(find "$RESULTS_DIR" -maxdepth 1 -type f -name 'codex-tangle-*.md' 2>/dev/null | head -1 || true)
    if [[ "$(grep -c 'finished with status: missing-done-marker' "$LOG_CAPTURE_FILE" || true)" -eq 1 ]] && \
       [[ -n "$result_file" ]] && [[ "$(grep -c '^## Status: FAILED (Missing completion marker)' "$result_file" || true)" -eq 1 ]]; then
        test_pass
    else
        test_fail "dead wrapper did not produce missing-done marker log and failed result status"
    fi
else
    missing_marker_rc=$?
    test_fail "tangle_develop failed while handling dead wrapper (rc=$missing_marker_rc): $(tail -n 8 "$LOG_CAPTURE_FILE" 2>&1; tail -n 8 "$missing_marker_output" 2>&1)"
fi

test_case "wait loop records terminal task even when marker write fails"
reset_fixture
rm -rf "$WORKSPACE_DIR/.octo/agents"
printf 'not a directory' > "$WORKSPACE_DIR/.octo/agents"
# tangle_develop is expected to return non-zero when the marker path is unwritable.
# Keep the safety-cap assertion aligned with the sleep() mock above, which
# forces a fallback completion marker after count > 5 to avoid CI hangs.
tangle_develop "unwritable marker task" >/dev/null 2>&1 || true
if [[ "$(<"$SLEEP_COUNTER_FILE")" -le 6 ]] && \
   [[ "$(grep -c "Failed to write missing-done marker" "$LOG_CAPTURE_FILE" || true)" -ge 1 ]]; then
    test_pass
else
    test_fail "wait loop did not terminate when marker write failed"
fi

test_case "live descendant-free provider root can finish without being killed"
reset_fixture
FIXTURE_MODE="active-root"
active_output="$TEST_TMP_DIR/active-root.out"
tangle_develop "active root task" > "$active_output" 2>&1 || true
active_root_pid=$(cat "$ACTIVE_ROOT_PID_FILE" 2>/dev/null || true)
[[ -n "$active_root_pid" ]] && wait "$active_root_pid" 2>/dev/null || true
if [[ -f "$ACTIVE_ROOT_COMPLETED_FILE" ]] \
   && ! grep -q 'stalled-worker' "$LOG_CAPTURE_FILE"; then
    test_pass
else
    kill -KILL "$active_root_pid" 2>/dev/null || true
    test_fail "descendant-free provider root was killed or marked stalled before completion"
fi

test_case "redirected progress prints only when the count changes"
progress_count=$(grep -o 'Progress:' "$active_output" 2>/dev/null | wc -l | tr -d ' ')
if [[ "${progress_count:-0}" -eq 2 ]]; then
    test_pass
else
    test_fail "expected exactly 2 redirected progress lines, found $progress_count"
fi

unset -f date
unset -f sleep

test_case "raw provider SUCCESS cannot reconcile failed done marker to zero"
reset_fixture
FIXTURE_MODE="spoofed-success"
if tangle_develop "failed task with echoed status" >/dev/null 2>&1 &&
   grep -q 'finished with status: 1' "$LOG_CAPTURE_FILE" &&
   ! grep -q 'Reconciled late successful result' "$LOG_CAPTURE_FILE"; then
    test_pass
else
    test_fail "provider raw status rewrote a failed completion marker: $(tail -8 "$LOG_CAPTURE_FILE")"
fi

test_summary
;;

tangle-late-completion-reconcile)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle late completion reconciliation"

test_case "latest tangle result status wins over earlier missing-marker failure"
mkdir -p "$TEST_TMP_DIR"
result="$TEST_TMP_DIR/agy-tangle-123-2.md"
cat > "$result" <<'EOF'
# Agent: agy
# Task ID: tangle-123-2

## Output
partial

## Status: FAILED (Missing completion marker)
# Completed: earlier

## Output
final

## Status: SUCCESS
# Completed: later
EOF
source "$PROJECT_ROOT/scripts/lib/testing.sh"
if [[ "$(tangle_result_latest_status "$result")" == "success" ]]; then
    test_pass
else
    test_fail "latest SUCCESS status should override an earlier missing-marker failure"
fi

test_case "latest terminal failure is still counted as failed"
cat > "$result" <<'EOF'
# Agent: agy
# Task ID: tangle-123-2

## Status: SUCCESS
# Completed: earlier

## Status: FAILED (Missing completion marker)
# Completed: later
EOF
if [[ "$(tangle_result_latest_status "$result")" == "failed" ]]; then
    test_pass
else
    test_fail "latest FAILED status should not be hidden by an earlier success"
fi

test_case "stalled result is counted as terminal failure"
cat > "$result" <<'EOF'
# Agent: codex
# Task ID: tangle-123-2

## Status: STALLED - PARTIAL RESULTS (exit code: 76)
EOF
if [[ "$(tangle_result_latest_status "$result")" == "failed" ]]; then
    test_pass
else
    test_fail "STALLED status should be counted as failed by the quality gate"
fi

test_case "workflow waits before converting missing marker into terminal failure"
if grep -q 'OCTOPUS_TANGLE_MISSING_MARKER_GRACE' "$PROJECT_ROOT/scripts/lib/workflows.sh" \
   && grep -q 'wrapper exited without completion marker' "$PROJECT_ROOT/scripts/lib/workflows.sh" \
   && grep -q 'still lacks completion marker after' "$PROJECT_ROOT/scripts/lib/workflows.sh"; then
    test_pass
else
    test_fail "missing marker grace period is not wired into tangle watcher"
fi

test_case "workflow reconciles late successful result before quality gate"
if grep -q 'Reconciled late successful result' "$PROJECT_ROOT/scripts/lib/workflows.sh" \
   && grep -q 'before quality gate' "$PROJECT_ROOT/scripts/lib/workflows.sh"; then
    test_pass
else
    test_fail "late success reconciliation is missing before quality gate"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
