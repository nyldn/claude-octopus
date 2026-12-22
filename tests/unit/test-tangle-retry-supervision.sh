#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'tangle-retry-supervision
        tangle-adaptive-timeout-policy
        tangle-circuit-open-fallback
        tangle-retry-propagation
        tangle-retry-quality-accounting' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-retry-supervision)
# Inert regression fixtures for #1163. A virtual clock bounds every wait so a
# regression fails locally instead of leaving CI blocked on a retry worker.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RETRY_SOURCE_ROOT="${1:-$PROJECT_ROOT}"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Tangle retry supervision (#1163)"

# The fixture stubs spawning but still uses the real provider selector.
# Pin Codex availability so CI and developer hosts exercise the same seat.
unset OCTO_ALLOWED_PROVIDERS
mkdir -p "$TEST_TMP_DIR/bin"
printf '#!/bin/sh\nexit 0\n' > "$TEST_TMP_DIR/bin/codex"
chmod +x "$TEST_TMP_DIR/bin/codex"
export PATH="$TEST_TMP_DIR/bin:$PATH"

cat > "$TEST_TMP_DIR/zombie.py" <<'PYWORKER'
import os
import signal
import sys
import time

child = os.fork()
if child == 0:
    os._exit(0)
# Observe completion without reaping, deterministically retaining the zombie.
os.waitid(os.P_PID, child, os.WEXITED | os.WNOWAIT)

def finish(*_):
    os.waitpid(child, 0)
    sys.exit(0)

signal.signal(signal.SIGTERM, finish)
with open(sys.argv[1], "w") as stream:
    stream.write(str(child))
while True:
    time.sleep(0.1)
PYWORKER

retry_fixture() {
    set -euo pipefail
    local scenario="$1" fixture_dir="$TEST_TMP_DIR/$1"
    mkdir -p "$fixture_dir/results" "$fixture_dir/workspace/.octo/agents"
    {
        PLUGIN_DIR="$RETRY_SOURCE_ROOT"
        log() { printf '%s %s\n' "$1" "$2" >> "$fixture_dir/log"; }
        source "$RETRY_SOURCE_ROOT/scripts/lib/agent-utils.sh"
        source "$RETRY_SOURCE_ROOT/scripts/lib/workflows.sh"
        RESULTS_DIR="$fixture_dir/results"
        WORKSPACE_DIR="$fixture_dir/workspace"
        PID_FILE="$WORKSPACE_DIR/pids"
        : > "$PID_FILE"
        printf '0' > "$fixture_dir/ticks"
        SUPPORTS_CONTINUATION=false
        MAX_QUALITY_RETRIES=1
        CYAN="" YELLOW="" NC=""
        FAILED_SUBTASKS='codex:first retry'
        [[ "$scenario" != deadline ]] || FAILED_SUBTASKS+=$'\ncodex:second retry'
        OCTOPUS_TANGLE_DEADLINE=0
        [[ "$scenario" != deadline ]] || OCTOPUS_TANGLE_DEADLINE=1
        OCTOPUS_TANGLE_MISSING_MARKER_GRACE=0
        is_provider_locked() { return 1; }
        search_similar_errors() { printf '0\n'; }
        should_use_agent_teams() { return 1; }
        date() {
            if [[ "${1:-}" == +%s ]]; then
                printf '%s\n' "$((100 + $(<"$fixture_dir/ticks")))"
            else
                command date "$@"
            fi
        }
        sleep() {
            local ticks
            ticks=$(( $(<"$fixture_dir/ticks") + 1 ))
            printf '%s' "$ticks" > "$fixture_dir/ticks"
            if (( ticks > 6 )); then
                log ERROR 'fixture wait exceeded six polls'
                exit 85
            fi
            command sleep 0.02
        }
        spawn_agent_capture_pid() {
            local task_id="$3" worker_pid result="$RESULTS_DIR/$1-$3.md"
            printf '%s:%s:%s\n' "$task_id" "$4" "$5" >> "$fixture_dir/dispatch"
            printf '# Agent: codex\n# Task ID: %s\n# Role: implementer\n\n## Output\npartial output retained\n' "$task_id" > "$result"
            if [[ "$scenario" == deadline && "$task_id" == *-0 ]]; then
                printf '\n## Status: SUCCESS\n' >> "$result"
                printf '0\n' > "$WORKSPACE_DIR/.octo/agents/$task_id.done"
                printf '2147480000\n'
                return
            fi
            if [[ "$scenario" == zombie ]]; then
                python3 "$TEST_TMP_DIR/zombie.py" "$fixture_dir/zombie.pid" >/dev/null 2>&1 &
                local zombie_parent=$!
                printf '%s\n' "$zombie_parent" >> "$fixture_dir/owned-pids"
                local tries=0
                while [[ ! -s "$fixture_dir/zombie.pid" && "$tries" -lt 200 ]]; do
                    command sleep 0.01
                    tries=$((tries + 1))
                done
                [[ -s "$fixture_dir/zombie.pid" ]] || return 1
                worker_pid=$(<"$fixture_dir/zombie.pid")
                kill -0 "$worker_pid" || return 1
                [[ "$(ps -o stat= -p "$worker_pid")" == *Z* ]] || return 1
                # No marker, but a completed artifact must be preserved/reconciled.
                printf '\n## Status: SUCCESS\n' >> "$result"
            else
                bash -c '
                    trap "" TERM
                    (
                        trap "" TERM
                        while [[ ! -e "$2" ]]; do sleep 0.05; done
                        : > "$3"
                    ) &
                    printf "%s\n" "$!" > "$1"
                    wait
                ' _ "$fixture_dir/child.pid" "$fixture_dir/release" "$fixture_dir/late-write" >/dev/null 2>&1 &
                worker_pid=$!
                printf '%s\n' "$worker_pid" >> "$fixture_dir/owned-pids"
                local tries=0
                while [[ ! -s "$fixture_dir/child.pid" && "$tries" -lt 200 ]]; do
                    command sleep 0.01
                    tries=$((tries + 1))
                done
                [[ -s "$fixture_dir/child.pid" ]] || return 1
                cat "$fixture_dir/child.pid" >> "$fixture_dir/owned-pids"
                octopus_pid_register "$worker_pid" "$1" "$task_id" >/dev/null
                if [[ "$scenario" == spawn-failure ]]; then return 1; fi
                if [[ "$scenario" == signal ]]; then kill -TERM "$$"; fi
            fi
            printf '%s\n' "$worker_pid"
        }
        trap ':' INT
        trap ':' TERM
        local before_int before_term
        before_int=$(trap -p INT)
        before_term=$(trap -p TERM)
        local retry_rc=0
        retry_failed_subtasks retry-fixture 1 || retry_rc=$?
        if [[ "$scenario" == spawn-failure ]]; then
            [[ "$retry_rc" != 0 && -n "$FAILED_SUBTASKS" ]] || exit 89
        else
            [[ "$retry_rc" == 0 && -z "$FAILED_SUBTASKS" ]] || exit 86
        fi
        [[ "$(trap -p INT)" == "$before_int" && "$(trap -p TERM)" == "$before_term" ]] || exit 87
        [[ -z "${OCTOPUS_ACTIVE_TANGLE_TASK_GROUP:-}" ]] || exit 88
        return "$retry_rc"
    } > "$fixture_dir/output" 2>&1
}

export RETRY_SOURCE_ROOT TEST_TMP_DIR
export -f retry_fixture
run_fixture() { bash -c 'retry_fixture "$1"' _ "$1"; }

cleanup_fixture() {
    local fixture_dir="$1" pid
    [[ -f "$fixture_dir/owned-pids" ]] || return 0
    while read -r pid; do
        kill -TERM "$pid" 2>/dev/null || true
    done < "$fixture_dir/owned-pids"
    command sleep 0.1
    while read -r pid; do
        tangle_process_is_active_non_zombie "$pid" && kill -KILL "$pid" 2>/dev/null || true
    done < "$fixture_dir/owned-pids"
    rm -f "$fixture_dir/owned-pids"
}
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
cleanup_retry_fixtures() {
    local scenario
    for scenario in deadline zombie spawn-failure signal; do
        cleanup_fixture "$TEST_TMP_DIR/$scenario"
    done
    cleanup_test_environment
}
trap cleanup_retry_fixtures EXIT


test_case "retry deadline kills the registered worker tree and preserves a successful sibling"
fixture_rc=0
run_fixture deadline || fixture_rc=$?
fixture_dir="$TEST_TMP_DIR/deadline"
: > "$fixture_dir/release"
command sleep 0.15
all_dead=true
[[ -f "$fixture_dir/owned-pids" ]] || : > "$fixture_dir/owned-pids"
while read -r pid; do
    if tangle_process_is_active_non_zombie "$pid"; then all_dead=false; fi
done < "$fixture_dir/owned-pids"
if [[ "$fixture_rc" == 0 && "$all_dead" == true ]] \
   && [[ ! -e "$fixture_dir/late-write" ]] \
   && [[ "$(cat "$fixture_dir/workspace/.octo/agents/tangle-retry-fixture-retry1-1.done" 2>/dev/null || true)" == timeout ]] \
   && [[ "$(cat "$fixture_dir/workspace/.octo/agents/tangle-retry-fixture-retry1-0.done" 2>/dev/null || true)" == 0 ]] \
   && grep -q '## Status: SUCCESS' "$fixture_dir/results/codex-tangle-retry-fixture-retry1-0.md" \
   && grep -q 'partial output retained' "$fixture_dir/results/codex-tangle-retry-fixture-retry1-1.md" \
   && grep -q '^## Status: TIMEOUT - PARTIAL RESULTS' "$fixture_dir/results/codex-tangle-retry-fixture-retry1-1.md" \
   && ! grep -q 'tangle-retry-fixture-retry1-1' "$fixture_dir/workspace/pids"; then
    test_pass
else
    test_fail "bounded cleanup failed: rc=$fixture_rc, dead=$all_dead, output=$(cat "$fixture_dir/output")"
fi
cleanup_fixture "$fixture_dir"

test_case "unreaped zombie completes retry wait without a deadline and keeps its successful result"
if [[ "$(uname -s)" != Linux ]]; then
    test_skip 'deterministic unreaped-zombie fixture uses Linux waitid'
else
    fixture_rc=0
    run_fixture zombie || fixture_rc=$?
    fixture_dir="$TEST_TMP_DIR/zombie"
    if [[ "$fixture_rc" == 0 ]] \
       && kill -0 "$(cat "$fixture_dir/zombie.pid")" 2>/dev/null \
       && [[ "$(ps -o stat= -p "$(cat "$fixture_dir/zombie.pid")")" == *Z* ]] \
       && [[ "$(cat "$fixture_dir/workspace/.octo/agents/tangle-retry-fixture-retry1-0.done" 2>/dev/null || true)" == 0 ]] \
       && grep -q 'Reconciled late successful result' "$fixture_dir/log"; then
        test_pass
    else
        test_fail "zombie retry was not completed/reconciled: rc=$fixture_rc, output=$(cat "$fixture_dir/output")"
    fi
    cleanup_fixture "$fixture_dir"
fi

test_case "retry spawn failure cleans the ledger handoff race and keeps failed tasks for reevaluation"
fixture_rc=0
run_fixture spawn-failure || fixture_rc=$?
fixture_dir="$TEST_TMP_DIR/spawn-failure"
all_dead=true
[[ -f "$fixture_dir/owned-pids" ]] || : > "$fixture_dir/owned-pids"
while read -r pid; do
    if tangle_process_is_active_non_zombie "$pid"; then all_dead=false; fi
done < "$fixture_dir/owned-pids"
if [[ "$fixture_rc" == 1 && "$all_dead" == true ]] \
   && ! grep -q 'tangle-retry-fixture-' "$fixture_dir/workspace/pids"; then
    test_pass
else
    test_fail "spawn failure did not clean registered providers: rc=$fixture_rc, dead=$all_dead"
fi
cleanup_fixture "$fixture_dir"

test_case "TERM during retry PID handoff cancels the worker tree and returns 143"
fixture_rc=0
run_fixture signal || fixture_rc=$?
fixture_dir="$TEST_TMP_DIR/signal"
all_dead=true
[[ -f "$fixture_dir/owned-pids" ]] || : > "$fixture_dir/owned-pids"
while read -r pid; do
    if tangle_process_is_active_non_zombie "$pid"; then all_dead=false; fi
done < "$fixture_dir/owned-pids"
if [[ "$fixture_rc" == 143 && "$all_dead" == true ]] \
   && [[ "$(cat "$fixture_dir/workspace/.octo/agents/tangle-retry-fixture-retry1-0.done" 2>/dev/null || true)" == cancelled ]] \
   && ! grep -q 'tangle-retry-fixture-' "$fixture_dir/workspace/pids"; then
    test_pass
else
    test_fail "retry cancellation failed: rc=$fixture_rc, dead=$all_dead, output=$(cat "$fixture_dir/output")"
fi
cleanup_fixture "$fixture_dir"

test_case "CLI retries retain Tangle implementer dispatch for the existing adaptive stall watchdog"
if grep -Fxq 'tangle-retry-fixture-retry1-1:implementer:tangle' "$TEST_TMP_DIR/deadline/dispatch"; then
    test_pass
else
    test_fail "retry dispatch changed the phase/role that selects provider stall supervision"
fi

test_summary
;;

tangle-adaptive-timeout-policy)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
test_suite "Tangle adaptive timeout policy"
cleanup_env() { unset OCTOPUS_TANGLE_TIMEOUT OCTOPUS_TIMEOUT_EXPLICIT OCTOPUS_TANGLE_STALL_WINDOW OCTOPUS_TANGLE_STALL_POLL_SECS; }
cleanup_env

test_case "Tangle implementer is unbounded by default"
[[ "$(octopus_effective_agent_timeout 600 tangle implementer)" == 0 ]] && test_pass || test_fail "default Tangle timeout was not zero"

test_case "explicit CLI timeout remains bounded"
OCTOPUS_TIMEOUT_EXPLICIT=1
[[ "$(octopus_effective_agent_timeout 900 tangle implementer)" == 900 ]] && test_pass || test_fail "explicit timeout was ignored"
unset OCTOPUS_TIMEOUT_EXPLICIT

test_case "Tangle-specific timeout overrides default policy"
OCTOPUS_TANGLE_TIMEOUT=1500
[[ "$(octopus_effective_agent_timeout 600 tangle implementer)" == 1500 ]] && test_pass || test_fail "Tangle timeout override was ignored"
unset OCTOPUS_TANGLE_TIMEOUT

test_case "explicit Tangle timeout zero remains unbounded"
OCTOPUS_TANGLE_TIMEOUT=0
[[ "$(octopus_effective_agent_timeout 600 tangle implementer)" == 0 ]] && test_pass || test_fail "explicit zero timeout was not preserved"
unset OCTOPUS_TANGLE_TIMEOUT

test_case "leading-zero Tangle timeout is normalized as decimal"
OCTOPUS_TANGLE_TIMEOUT=0900
[[ "$(octopus_effective_agent_timeout 600 tangle implementer)" == 900 ]] && test_pass || test_fail "leading-zero timeout was not normalized"
unset OCTOPUS_TANGLE_TIMEOUT

test_case "non-Tangle workflow keeps configured timeout"
[[ "$(octopus_effective_agent_timeout 600 review reviewer)" == 600 ]] && test_pass || test_fail "non-Tangle timeout changed"

test_case "default implementer stall window is 900 seconds"
[[ "$(octopus_tangle_stall_window implementer)" == 900 ]] && test_pass || test_fail "unexpected implementer stall window"

test_case "default heavy implementer stall window is 1500 seconds"
[[ "$(octopus_tangle_stall_window implementer-heavy)" == 1500 ]] && test_pass || test_fail "unexpected heavy stall window"

test_case "stall window remains configurable"
OCTOPUS_TANGLE_STALL_WINDOW=42
[[ "$(octopus_tangle_stall_window implementer)" == 42 ]] && test_pass || test_fail "stall override was ignored"
unset OCTOPUS_TANGLE_STALL_WINDOW

test_case "zero stall window fails closed"
OCTOPUS_TANGLE_STALL_WINDOW=0
if octopus_tangle_stall_window implementer >/dev/null 2>&1; then test_fail "zero stall window was accepted"; else test_pass; fi
unset OCTOPUS_TANGLE_STALL_WINDOW

test_case "stall poll interval remains configurable"
OCTOPUS_TANGLE_STALL_POLL_SECS=7
[[ "$(octopus_tangle_stall_poll_secs)" == 7 ]] && test_pass || test_fail "stall poll override was ignored"
unset OCTOPUS_TANGLE_STALL_POLL_SECS

test_case "invalid Tangle timeout fails closed"
OCTOPUS_TANGLE_TIMEOUT=invalid
if octopus_effective_agent_timeout 600 tangle implementer >/dev/null 2>&1; then test_fail "invalid timeout was accepted"; else test_pass; fi
unset OCTOPUS_TANGLE_TIMEOUT

test_case "spawn fails closed when timeout policy resolution fails"
if grep -q 'if ! _eff_timeout=$(octopus_effective_agent_timeout' "$PROJECT_ROOT/scripts/lib/spawn.sh" \
   && grep -q 'Invalid timeout supervision configuration' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_pass
else
    test_fail "spawn does not fail closed on invalid timeout policy"
fi

test_case "CLI parser marks explicit timeout"
grep -q 'OCTOPUS_TIMEOUT_EXPLICIT=1' "$PROJECT_ROOT/scripts/orchestrate.sh" && test_pass || test_fail "CLI explicit-timeout marker missing"

test_case "stall exit bypasses auth retry"
grep -q 'exit_code -ne 76' "$PROJECT_ROOT/scripts/lib/spawn.sh" && test_pass || test_fail "stall exit can consume auth retry"

test_case "spawn result reporting recognizes stalled exit code"
grep -q 'STALLED - PARTIAL RESULTS (exit code: 76)' "$PROJECT_ROOT/scripts/lib/spawn.sh" && test_pass || test_fail "stalled status reporting missing"

test_case "stalled result preserves provider diagnostics"
if grep -A 25 'exit_code -eq 76' "$PROJECT_ROOT/scripts/lib/spawn.sh" | grep -q '## Error Log'; then test_pass; else test_fail "stalled stderr is discarded"; fi

test_case "usage help describes optional unbounded Tangle timeout"
if grep -q 'OCTOPUS_TANGLE_TIMEOUT=<secs>.*unset or 0 is unbounded' "$PROJECT_ROOT/scripts/lib/usage-help.sh"; then test_pass; else test_fail "Tangle timeout help is stale"; fi

test_summary
;;

tangle-circuit-open-fallback)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle re-routes a subtask when its provider dies mid-run"

export OCTOPUS_TANGLE_CODE_REVIEW=false
unset OCTO_ALLOWED_PROVIDERS
mkdir -p "$TEST_TMP_DIR/provider-allowlist"
export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/provider-allowlist"

STUB_BIN="$TEST_TMP_DIR/circuit-fallback-bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/codex"
chmod +x "$STUB_BIN/codex"

missing_codex_candidates() (
    export OCTO_ALLOWED_PROVIDERS="$2"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"
    command() {
        if [[ "$*" == "-v codex" ]]; then
            return 1
        fi
        builtin command "$@"
    }
    tangle_subtask_fallback_agents "$1"
)

for routed_agent in codex codex-standard; do
    test_case "$routed_agent is skipped when the Codex executable disappears"
    if [[ "$(missing_codex_candidates "$routed_agent" 'codex claude')" == "claude-sonnet" ]] &&
       [[ -z "$(missing_codex_candidates "$routed_agent" codex)" ]]; then
        test_pass
    else
        test_fail "the missing Codex executable remained a candidate or the allowlist was ignored"
    fi
done

run_correction() (
    export OCTO_ALLOWED_PROVIDERS="$1"
    PATH="$STUB_BIN:$PATH"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
    source "$PROJECT_ROOT/scripts/provider-router.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"

    RESULTS_DIR="$TEST_TMP_DIR/correction-$2"
    WORKSPACE_DIR="$RESULTS_DIR/workspace"
    _OCTO_QUOTA_RUN_DEAD=" "
    _PROVIDER_STATE_DIR="$RESULTS_DIR/provider-state"
    mkdir -p "$_PROVIDER_STATE_DIR"
    case "$2" in
        circuit) date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown" ;;
        quota|excluded) octo_quota_mark_dead codex ;;
    esac
    printf '%s\n' '{"findings":[{"severity":"normal","title":"Fix the fixture"}]}' > "$RESULTS_DIR/findings.json"
    log() { :; }
    tangle_worktree_fingerprint() { printf '%s\n' fixture; }
    tangle_scope_contamination_summary() { :; }
    get_agent_model() { printf '%s\n' fixture-model; }
    run_agent_sync() {
        printf '%s\n' "$1" > "$RESULTS_DIR/dispatched"
        tangle_subtask_agent_dispatchable "$1"
    }

    local rc=0 dispatched="none"
    tangle_apply_review_corrections "Implement fixture" context "$RESULTS_DIR/findings.json" 1 codex || rc=$?
    [[ ! -f "$RESULTS_DIR/dispatched" ]] || dispatched=$(<"$RESULTS_DIR/dispatched")
    printf '%s %s %s\n' "$rc" "$TANGLE_CORRECTION_STATUS" "$dispatched"
)

for scenario in healthy circuit quota excluded; do
    test_case "correction dispatch selects an allowed, healthy implementer ($scenario)"
    allowlist='codex claude'
    case "$scenario" in
        healthy) expected='0 completed codex' ;;
        circuit|quota) expected='0 completed claude-sonnet' ;;
        excluded) allowlist=codex; expected='1 provider-unavailable none' ;;
    esac
    got=$(run_correction "$allowlist" "$scenario")
    if [[ "$got" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected '$expected', got '$got'"
    fi
done

run_scenario() (
    local name="$1"
    SCENARIO="$2"
    local allowlist="${3:-}"
    local dir="$TEST_TMP_DIR/circuit-fallback-$name"
    rm -rf "$dir"
    mkdir -p "$dir"
    export HOME="$dir/home"
    mkdir -p "$HOME"
    if [[ -n "$allowlist" ]]; then
        export OCTO_ALLOWED_PROVIDERS="$allowlist"
    fi
    PATH="$STUB_BIN:$PATH"

    source "$PROJECT_ROOT/scripts/lib/testing.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
    source "$PROJECT_ROOT/scripts/provider-router.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"

    CYAN="" GREEN="" MAGENTA="" NC=""
    TMUX_MODE=false
    DRY_RUN=false
    SUPPORTS_PARALLEL_FILE_SAFETY=false
    RESULTS_DIR="$dir/results"
    LOGS_DIR="$RESULTS_DIR/logs"
    WORKSPACE_DIR="$dir/workspace"
    _PROVIDER_STATE_DIR="$dir/provider-state"
    CAPTURE="$dir/capture"
    mkdir -p "$WORKSPACE_DIR/.octo/agents" "$LOGS_DIR" "$_PROVIDER_STATE_DIR"
    : > "$CAPTURE"

    log() { :; }
    octopus_phase_banner() { :; }
    display_workflow_cost_estimate() { return 0; }
    reset_provider_lockouts() { :; }
    design_review_ceremony() { :; }
    fleet_dispatch_begin() { :; }
    fleet_dispatch_end() { :; }
    validate_tangle_results() { :; }
    octopus_tangle_cancel_active() { :; }

    run_agent_sync() {
        if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
            printf '%s\n' 'VERDICT: PASS' 'REASONS: fixture decomposition is adequate' 'SCOPE_REVIEW: NONE'
            return 0
        fi
        cat <<'EOF'
<external-cli-output provider="codex" trust="untrusted">
1. [CODING] Declare scopes — Files: src/scopes.ts — Task: Add the two org scopes.
2. [CODING] Add storage primitives — Files: src/storage.ts — Task: Add the outbox helpers.
</external-cli-output>
EOF
    }

    codex_dies() {
        case "$SCENARIO" in
            circuit-*) date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown" ;;
            quota-*) octo_quota_mark_dead codex ;;
        esac
    }

    spawn_agent_capture_pid() {
        local agent="$1" task_id="$3" role="$4" provider attempts
        cat >/dev/null || true
        printf 'attempt %s %s\n' "$task_id" "$agent" >> "$CAPTURE"
        attempts=$(grep -c '^attempt ' "$CAPTURE")
        if [[ "$attempts" -eq 2 && "$SCENARIO" == *-during-spawn ]]; then
            codex_dies
            # A lost PID handoff is ambiguous even if provider health changed.
            [[ "$SCENARIO" != circuit-lost-handoff-during-spawn ]] || return 1
        fi
        provider="$(octo_agent_spec_provider "$agent")"
        is_provider_available "$provider" || return 75
        octo_quota_is_dead "$provider" && return 75
        if [[ "$attempts" -eq 2 && "$SCENARIO" == refused ]]; then
            return 1
        fi
        printf 'spawned %s %s|%s\n' "$task_id" "$agent" "$role" >> "$CAPTURE"
        printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        if [[ "$attempts" -eq 1 && "$SCENARIO" == *-after-first ]]; then
            codex_dies
        fi
        printf '12345\n'
    }

    local rc=0
    tangle_develop "Implement the two-part plan." >/dev/null 2>&1 || rc=$?
    printf 'rc=%s\n' "$rc"
    sed -E 's/tangle-[^ ]*-([0-9]+) /task\1 /' "$CAPTURE"
)

expect_scenario() {
    local title="$1" expected="$2"
    shift 2
    test_case "$title"
    local got
    got="$(run_scenario "$@")"
    if [[ "$got" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected:
$expected
got:
$got"
    fi
}

expect_scenario "codex circuit opens while subtask 1 runs: subtask 2 moves to claude-sonnet" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 claude-sonnet
spawned task1 claude-sonnet|implementer" \
    circuit-after-first circuit-after-first

expect_scenario "codex circuit opens during subtask 2's own spawn: it retries on claude-sonnet" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
attempt task1 claude-sonnet
spawned task1 claude-sonnet|implementer" \
    circuit-during-spawn circuit-during-spawn

expect_scenario "a lost PID handoff does not permit another worker despite the open circuit" \
"rc=1
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex" \
    lost-handoff circuit-lost-handoff-during-spawn

expect_scenario "codex marked quota-dead while subtask 1 runs: subtask 2 moves to claude-sonnet" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 claude-sonnet
spawned task1 claude-sonnet|implementer" \
    quota-after-first quota-after-first

expect_scenario "allowlist 'codex claude' still admits claude-sonnet as the replacement" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 claude-sonnet
spawned task1 claude-sonnet|implementer" \
    allowlist-codex-claude circuit-after-first "codex claude"

expect_scenario "allowlist 'codex' has no replacement, so the run still aborts" \
"rc=1
attempt task0 codex
spawned task0 codex|implementer" \
    allowlist-codex-only circuit-after-first "codex"

expect_scenario "a refusal with codex still healthy is a real failure and still aborts" \
"rc=1
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex" \
    refused refused

test_summary
;;

tangle-retry-propagation)
# Compose the real validator/recovery functions in the workflow's OR-list.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Tangle retry failure propagation"

retry_propagation_fixture() (
    local scenario="$1"
    source "$PROJECT_ROOT/scripts/lib/testing.sh" || return 1
    source "$PROJECT_ROOT/scripts/lib/workflows.sh" || return 1
    RESULTS_DIR="$TEST_TMP_DIR/retry-propagation-$scenario"
    mkdir -p "$RESULTS_DIR" || return 1
    local events="$RESULTS_DIR/events" logs="$RESULTS_DIR/log"
    : > "$events"
    : > "$logs"
    local fixture_result_file="$RESULTS_DIR/codex-tangle-propagation-0.md"
    local before="$RESULTS_DIR/before" state="$RESULTS_DIR/state"
    printf 'before\n' > "$before"
    printf 'before\n' > "$state"
    local retry_behavior=fatal review_round=initial
    local expected_rc=75 expected_decisions=1 expected_sleeps=0
    local expected_reviews=0 expected_corrections=0 expected_delivery=0 expected_snapshots=0
    local validation_rc=0 rc=0 decision=none
    RED="" GREEN="" YELLOW="" NC="" DIM="" _BOX_TOP="" _BOX_BOT=""
    LOOP_UNTIL_APPROVED=true CI_MODE=true MAX_QUALITY_RETRIES=1
    OCTOPUS_ANTISYCOPHANCY=false OCTOPUS_FILE_VALIDATION=false
    OCTOPUS_TANGLE_CODE_REVIEW=true OCTOPUS_TANGLE_INK=true
    OCTOPUS_TANGLE_REVIEW_CORRECTION_MODE=bounded OCTOPUS_TANGLE_REVIEW_CORRECTION_ROUNDS=1
    OCTOPUS_TANGLE_CORRECTION_HARD_CAP=2
    unset TANGLE_WORKTREE_BEFORE_STATE_DIGEST OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE
    unset OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED

    event() { printf '%s\n' "$1" >> "$events"; }
    count() { awk -v key="$1" '$0 == key { n++ } END { print n+0 }' "$events"; }
    log() { printf '%s %s\n' "$1" "$2" >> "$logs"; }
    sleep() { event sleep; }
    record_task_metric() { :; }
    write_structured_decision() { event decision; }
    get_gate_threshold() { echo 75; }
    lock_provider() { :; }
    check_explicit_file_coverage() { :; }
    check_tangle_worktree_changes() { printf 'src/fixture.txt\n'; }
    tangle_authorized_write_scopes() { printf 'src/fixture.txt\n'; }
    tangle_authorized_read_scopes() { :; }
    tangle_changed_paths_outside_write_scopes() { :; }
    snapshot_tangle_worktree_state() { event snapshot; printf 'after\n'; }
    ink_deliver() { event delivery; }
    run_agent_sync() { event unexpected-provider; return 91; }
    evaluate_quality_branch() {
        if [[ "$1" -ge 75 ]]; then echo proceed
        elif [[ "$2" -eq 0 ]]; then echo retry
        else echo abort; fi
    }
    write_result() {
        printf '# Agent: codex\n# Task ID: tangle-propagation-0\n# Role: implementer\n# Prompt: fixture\n\n## Output\nfixture result\n\n## Status: %s\n' "$1" > "$fixture_result_file"
    }
    retry_failed_subtasks() {
        event retry
        if [[ "$retry_behavior" == completed-failure ]]; then return 0; fi
        # A late success artifact must not erase a supervision/cleanup error.
        write_result SUCCESS
        [[ "$retry_behavior" != fatal ]]
    }
    tangle_build_develop_review_context() { printf '%s/context.md\n' "$RESULTS_DIR"; }
    tangle_run_context_code_review() {
        event review
        review_round="$3"
        TANGLE_REVIEW_FINDINGS_FILE="$RESULTS_DIR/findings.json"
        printf '{"findings":[]}\n' > "$TANGLE_REVIEW_FINDINGS_FILE"
    }
    tangle_review_findings_valid() { [[ -f "$1" ]]; }
    tangle_ensure_scope_contract_finding() { :; }
    tangle_review_blocking_count() {
        if [[ "$scenario" == correction-fatal || "$scenario" == quality-recovery ]] \
            && [[ "$review_round" == initial ]]; then echo 1; else echo 0; fi
    }
    tangle_findings_signature() { printf '%s\n' "$review_round"; }
    tangle_normal_finding_keys() { printf '%s\n' "$review_round"; }
    tangle_validation_signature() { printf '%s\n' "$review_round"; }
    tangle_resolved_finding_count() { echo 1; }
    tangle_apply_review_corrections() {
        event correction
        TANGLE_CORRECTION_STATUS=success TANGLE_CORRECTION_CHANGED=1
        TANGLE_CORRECTION_CONTAMINATION="" TANGLE_CORRECTION_FILE=""
        [[ "$scenario" != quality-recovery ]] || write_result SUCCESS
        return 0
    }
    write_result FAILED

    case "$scenario" in
        direct-fatal|retry-success)
            if [[ "$scenario" == retry-success ]]; then
                retry_behavior=success expected_rc=0 expected_decisions=2 expected_sleeps=1 expected_delivery=1
            fi
            validate_tangle_results propagation "Analyze fixture outputs" || validation_rc=$?
            rc="$validation_rc"
            [[ "$rc" -ne 0 ]] || ink_deliver fixture
            ;;
        changed-worktree|completed-failure)
            if [[ "$scenario" == completed-failure ]]; then
                retry_behavior=completed-failure expected_rc=1 expected_decisions=2
                expected_sleeps=1 expected_reviews=1 expected_snapshots=1
            fi
            # This is the same real wrapper -> recovery -> review chain as
            # tangle_develop, including the OR-list that disables errexit.
            tangle_validate_results_with_scope_contract propagation "Analyze fixture outputs" \
                "$before" "1. [CODING] fixture" "" "" "$state" || validation_rc=$?
            if tangle_should_attempt_contextual_review "$validation_rc" "$state"; then
                decision=allow
                tangle_contextual_review_gate propagation prompt ctx subtasks \
                    "$RESULTS_DIR/tangle-validation-propagation.md" "$before" "$validation_rc" codex \
                    "" "" "$state" || rc=$?
            else
                decision=deny
                rc="$validation_rc"
            fi
            ;;
        entry-fatal)
            expected_decisions=0
            tangle_contextual_review_gate propagation prompt ctx subtasks \
                "$RESULTS_DIR/validation.md" "$before" 75 codex || rc=$?
            ;;
        correction-fatal|quality-recovery)
            expected_reviews=1 expected_corrections=1
            local initial_rc=0
            if [[ "$scenario" == quality-recovery ]]; then
                initial_rc=1 expected_rc=0 expected_reviews=2 expected_delivery=1
            fi
            tangle_contextual_review_gate propagation prompt ctx subtasks \
                "$RESULTS_DIR/validation.md" "$before" "$initial_rc" codex \
                "" "" "$state" || rc=$?
            ;;
    esac

    printf 'scenario=%s rc=%s decisions=%s sleeps=%s reviews=%s corrections=%s delivery=%s snapshots=%s recovery=%s\n' \
        "$scenario" "$rc" "$(count decision)" "$(count sleep)" "$(count review)" \
        "$(count correction)" "$(count delivery)" "$(count snapshot)" "$decision"
    [[ "$rc" -eq "$expected_rc" && "$(count decision)" -eq "$expected_decisions" \
        && "$(count sleep)" -eq "$expected_sleeps" && "$(count review)" -eq "$expected_reviews" \
        && "$(count correction)" -eq "$expected_corrections" && "$(count delivery)" -eq "$expected_delivery" \
        && "$(count snapshot)" -eq "$expected_snapshots" && "$(count unexpected-provider)" -eq 0 ]] || return 1
    if [[ "$scenario" == changed-worktree ]]; then [[ "$decision" == deny ]] || return 1; fi
    if [[ "$scenario" == completed-failure ]]; then [[ "$decision" == allow ]] || return 1; fi
    if [[ "$scenario" != entry-fatal && "$expected_rc" -eq 75 ]]; then
        [[ -n "$FAILED_SUBTASKS" ]] && grep -c '^ERROR ' "$logs" > /dev/null || return 1
    fi
)

for scenario in direct-fatal changed-worktree entry-fatal correction-fatal retry-success completed-failure quality-recovery; do
    test_case "$scenario preserves the retry supervision contract"
    if retry_propagation_fixture "$scenario" > "$TEST_TMP_DIR/$scenario.log" 2>&1; then
        test_pass
    else
        cat "$TEST_TMP_DIR/$scenario.log"
        test_fail "retry propagation control failed; see $TEST_TMP_DIR/$scenario.log"
    fi
done
test_summary
;;

tangle-retry-quality-accounting)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TESTING="$PROJECT_ROOT/scripts/lib/testing.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck source=/dev/null
source "$TESTING"

test_suite "tangle retry quality accounting"

RED=""
GREEN=""
YELLOW=""
NC=""
DIM=""
_BOX_TOP=""
_BOX_BOT=""
LOOP_UNTIL_APPROVED=false
CI_MODE=true
OCTOPUS_ANTISYCOPHANCY=false
OCTOPUS_FILE_VALIDATION=false
MAX_QUALITY_RETRIES=0
FAILED_SUBTASKS=""

log() { :; }
record_task_metric() { :; }
STRUCTURED_DECISION_CONTEXT=""
write_structured_decision() {
    STRUCTURED_DECISION_CONTEXT="$6"
}
retry_failed_subtasks() { :; }
get_gate_threshold() { echo 75; }
evaluate_quality_branch() {
    if [[ "$1" -ge 75 ]]; then echo proceed; else echo abort; fi
}

RESULTS_DIR="$TEST_TMP_DIR/tangle-retry-quality-accounting"
mkdir -p "$RESULTS_DIR"

write_result() {
    local file="$1"
    local task_id="$2"
    local role="$3"
    local status="$4"
    cat > "$file" <<EOF_RESULT
# Agent: commandcode
# Task ID: $task_id
# Role: $role
# Phase: tangle
# Prompt: retry accounting fixture

## Output
fixture output for $task_id

## Status: $status
EOF_RESULT
}

# Three tasks succeed initially; two coding tasks fail.
write_result "$RESULTS_DIR/commandcode-tangle-accounting-1.md" "tangle-accounting-1" implementer FAILED
write_result "$RESULTS_DIR/commandcode-tangle-accounting-2.md" "tangle-accounting-2" implementer FAILED
write_result "$RESULTS_DIR/commandcode-tangle-accounting-3.md" "tangle-accounting-3" researcher SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-accounting-4.md" "tangle-accounting-4" researcher SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-accounting-5.md" "tangle-accounting-5" researcher SUCCESS

# Retry 1 supersedes tasks 1 and 2: task 1 recovers, task 2 is still failing.
write_result "$RESULTS_DIR/commandcode-tangle-accounting-retry1-1.md" "tangle-accounting-retry1-1" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-accounting-retry1-2.md" "tangle-accounting-retry1-2" implementer FAILED

test_case "latest retry supersedes historical result in quality percentage"
if validate_tangle_results "accounting" "Assess retry quality accounting" >/dev/null 2>&1 &&
   [[ "$TANGLE_VALIDATION_FILE" == "$RESULTS_DIR/tangle-validation-accounting.md" && -f "$TANGLE_VALIDATION_FILE" ]]; then
    report=$(cat "$RESULTS_DIR/tangle-validation-accounting.md")
    if [[ "$report" == *"Success Rate: 80%"* ]] && \
       [[ "$report" == *"Successful: 4/5 result files"* ]] && \
       [[ "$report" == *"Failed: 1/5 result files"* ]]; then
        test_pass
    else
        test_fail "quality report did not use only the latest result per logical task"
    fi
else
    test_fail "quality gate failed because superseded historical failures were still counted"
fi

test_case "effective result set excludes superseded originals"
effective=$(tangle_effective_result_files "accounting")
if [[ "$effective" == *"retry1-1.md"* ]] && \
   [[ "$effective" == *"retry1-2.md"* ]] && \
   [[ "$effective" != *"accounting-1.md"* ]] && \
   [[ "$effective" != *"accounting-2.md"* ]]; then
    test_pass
else
    test_fail "effective result set retained superseded original task results"
fi


test_case "successful correction overlay drives quality decision with effective rate"
CORRECTION_GROUP="correction-overlay"
write_result "$RESULTS_DIR/commandcode-tangle-${CORRECTION_GROUP}-1.md" "tangle-${CORRECTION_GROUP}-1" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${CORRECTION_GROUP}-2.md" "tangle-${CORRECTION_GROUP}-2" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${CORRECTION_GROUP}-3.md" "tangle-${CORRECTION_GROUP}-3" implementer FAILED
CORRECTION_FILE="$RESULTS_DIR/correction-${CORRECTION_GROUP}.md"
cat > "$CORRECTION_FILE" <<'EOF_CORRECTION'
# Agent: commandcode
# Role: implementer
# Phase: tangle-correction

## Output
Correction round repaired the validated worktree.

## Status: SUCCESS
EOF_CORRECTION

if OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE="$CORRECTION_FILE" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS="success" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED=1 \
   validate_tangle_results "$CORRECTION_GROUP" "Assess correction overlay quality accounting" >/dev/null 2>&1; then
    report=$(cat "$RESULTS_DIR/tangle-validation-${CORRECTION_GROUP}.md")
    if [[ "$report" == *"Static Subtask Rate Before Correction Overlay: 66%"* ]] && \
       [[ "$report" == *"Effective Rate After Correction Overlay: 100%"* ]] && \
       [[ "$report" == *"Decision Branch: proceed"* ]] && \
       [[ "$STRUCTURED_DECISION_CONTEXT" == "Success: 3/3, failures: 0, threshold: 75%" ]]; then
        test_pass
    else
        test_fail "quality decision did not use effective post-correction rate and counts"
    fi
else
    test_fail "quality gate still rejected a successful correction overlay because it used the static 66% rate"
fi


test_case "failed final correction status cannot apply a stale success overlay"
STALE_SUCCESS_GROUP="correction-stale-success"
write_result "$RESULTS_DIR/commandcode-tangle-${STALE_SUCCESS_GROUP}-1.md" "tangle-${STALE_SUCCESS_GROUP}-1" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${STALE_SUCCESS_GROUP}-2.md" "tangle-${STALE_SUCCESS_GROUP}-2" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${STALE_SUCCESS_GROUP}-3.md" "tangle-${STALE_SUCCESS_GROUP}-3" implementer FAILED
STALE_SUCCESS_CORRECTION_FILE="$RESULTS_DIR/correction-${STALE_SUCCESS_GROUP}.md"
cat > "$STALE_SUCCESS_CORRECTION_FILE" <<'EOF_STALE_SUCCESS_CORRECTION'
# Agent: commandcode
# Role: implementer
# Phase: tangle-correction

## Output
Correction round returned a failed final status without blocker output.

## Status: SUCCESS

## Status: FAILED
EOF_STALE_SUCCESS_CORRECTION

if OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE="$STALE_SUCCESS_CORRECTION_FILE" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS="failed" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED=1 \
   validate_tangle_results "$STALE_SUCCESS_GROUP" "Assess failed correction overlay" >/dev/null 2>&1; then
    test_fail "failed final correction status was treated as an effective success"
else
    report=$(cat "$RESULTS_DIR/tangle-validation-${STALE_SUCCESS_GROUP}.md")
    if [[ "$report" == *"Success Rate: 66%"* ]] && \
       [[ "$report" != *"Effective Rate After Correction Overlay: 100%"* ]] && \
       [[ "$report" == *"Decision Branch: abort"* ]]; then
        test_pass
    else
        test_fail "stale correction success bypassed the quality gate"
    fi
fi


test_case "blocker output cannot apply a successful correction overlay"
BLOCKER_GROUP="correction-blocker"
write_result "$RESULTS_DIR/commandcode-tangle-${BLOCKER_GROUP}-1.md" "tangle-${BLOCKER_GROUP}-1" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${BLOCKER_GROUP}-2.md" "tangle-${BLOCKER_GROUP}-2" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${BLOCKER_GROUP}-3.md" "tangle-${BLOCKER_GROUP}-3" implementer FAILED
BLOCKER_CORRECTION_FILE="$RESULTS_DIR/correction-${BLOCKER_GROUP}.md"
cat > "$BLOCKER_CORRECTION_FILE" <<'EOF_BLOCKER_CORRECTION'
# Agent: commandcode
# Role: implementer
# Phase: tangle-correction

## Output
Correction round could not complete because the sandbox is blocking file writes.
This is a blocker report, not a successful correction.

## Status: SUCCESS
EOF_BLOCKER_CORRECTION

if OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE="$BLOCKER_CORRECTION_FILE" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS="success" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED=1 \
   validate_tangle_results "$BLOCKER_GROUP" "Assess blocked correction overlay" >/dev/null 2>&1; then
    test_fail "blocker output was treated as an effective success"
else
    report=$(cat "$RESULTS_DIR/tangle-validation-${BLOCKER_GROUP}.md")
    if [[ "$report" == *"Success Rate: 66%"* ]] && \
       [[ "$report" != *"Effective Rate After Correction Overlay: 100%"* ]] && \
       [[ "$report" == *"Decision Branch: abort"* ]]; then
        test_pass
    else
        test_fail "blocker output bypassed the correction overlay quality gate"
    fi
fi


test_case "correction overlay does not bypass explicit file coverage hard gate"
HARD_GATE_GROUP="correction-hard-gate"
write_result "$RESULTS_DIR/commandcode-tangle-${HARD_GATE_GROUP}-1.md" "tangle-${HARD_GATE_GROUP}-1" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${HARD_GATE_GROUP}-2.md" "tangle-${HARD_GATE_GROUP}-2" implementer SUCCESS
write_result "$RESULTS_DIR/commandcode-tangle-${HARD_GATE_GROUP}-3.md" "tangle-${HARD_GATE_GROUP}-3" implementer FAILED
HARD_GATE_CORRECTION_FILE="$RESULTS_DIR/correction-${HARD_GATE_GROUP}.md"
cat > "$HARD_GATE_CORRECTION_FILE" <<'EOF_HARD_GATE_CORRECTION'
# Agent: commandcode
# Role: implementer
# Phase: tangle-correction

## Output
Correction round repaired unrelated implementation details.

## Status: SUCCESS
EOF_HARD_GATE_CORRECTION

if OCTOPUS_TANGLE_VALIDATION_CORRECTION_FILE="$HARD_GATE_CORRECTION_FILE" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_STATUS="success" \
   OCTOPUS_TANGLE_VALIDATION_CORRECTION_CHANGED=1 \
   validate_tangle_results "$HARD_GATE_GROUP" "Implement required file src/required-output.js" >/dev/null 2>&1; then
    test_fail "correction overlay bypassed missing explicit file coverage"
else
    report=$(cat "$RESULTS_DIR/tangle-validation-${HARD_GATE_GROUP}.md")
    if [[ "$report" == *"Effective Rate After Correction Overlay: 100%"* ]] && \
       [[ "$report" == *"Missing Explicit File Coverage"* ]] && \
       [[ "$report" == *"Decision Branch: abort"* ]]; then
        test_pass
    else
        test_fail "hard gate did not remain fail-closed after correction overlay"
    fi
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
