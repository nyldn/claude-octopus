#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: heartbeat, timeout fallback and bounded step contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   heartbeat-timeout
#   heartbeat-timeout-fallback
#   grasp-timeout-resilience
#   probe-seat-timeout
#   ci-step-timeout

octo_groups=(heartbeat-timeout heartbeat-timeout-fallback grasp-timeout-resilience probe-seat-timeout ci-step-timeout)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
heartbeat-timeout)
# Group: heartbeat-timeout
# Tests agent heartbeat & dynamic timeout (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Agent Heartbeat & Dynamic Timeout"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_heartbeat_functions_exist() {
    test_case "Heartbeat functions exist"

    if grep -q "start_heartbeat_monitor()" "$ALL_SRC" && \
       grep -q "check_agent_heartbeat()" "$ALL_SRC" && \
       grep -q "cleanup_heartbeat()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "Not all heartbeat functions found"
    fi
}

test_dynamic_timeout_function_exists() {
    test_case "compute_dynamic_timeout function exists"

    if grep -q "compute_dynamic_timeout()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "compute_dynamic_timeout function not found"
    fi
}

test_timeout_env_var_defined() {
    test_case "OCTOPUS_AGENT_TIMEOUT env var defined"

    if grep -q "OCTOPUS_AGENT_TIMEOUT" "$ALL_SRC"; then
        test_pass
    else
        test_fail "OCTOPUS_AGENT_TIMEOUT not defined"
    fi
}

test_timeout_direct_mode() {
    test_case "Direct/lightweight tasks get 60s timeout"

    local func_body
    func_body=$(sed -n '/^compute_dynamic_timeout()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q 'direct\|lightweight' && echo "$func_body" | grep -q '"60"'; then
        test_pass
    else
        test_fail "Direct mode timeout not 60s"
    fi
}

test_timeout_full_mode() {
    test_case "Full/premium tasks get 300s timeout"

    local func_body
    func_body=$(sed -n '/^compute_dynamic_timeout()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q 'full\|premium' && echo "$func_body" | grep -q '300'; then
        test_pass
    else
        test_fail "Full mode timeout not based on 300s"
    fi
}

test_timeout_crossfire_mode() {
    test_case "Crossfire/debate tasks get 180s timeout"

    local func_body
    func_body=$(sed -n '/^compute_dynamic_timeout()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q 'crossfire\|debate' && echo "$func_body" | grep -q '180'; then
        test_pass
    else
        test_fail "Crossfire mode timeout not based on 180s"
    fi
}

test_timeout_security_mode() {
    test_case "Security tasks get 240s timeout"

    local func_body
    func_body=$(sed -n '/^compute_dynamic_timeout()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q 'security\|audit' && echo "$func_body" | grep -q '240'; then
        test_pass
    else
        test_fail "Security mode timeout not based on 240s"
    fi
}

test_timeout_env_override() {
    test_case "OCTOPUS_AGENT_TIMEOUT env var overrides computed timeout"

    local func_body
    func_body=$(sed -n '/^compute_dynamic_timeout()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "OCTOPUS_AGENT_TIMEOUT"; then
        test_pass
    else
        test_fail "Env override not in compute_dynamic_timeout"
    fi
}

test_heartbeat_in_spawn_agent() {
    test_case "Heartbeat monitor started in spawn_agent"

    local spawn_body pid_line heartbeat_line
    spawn_body=$(sed -n '/^spawn_agent()/,/^spawn_agent_capture_pid()/p' \
        "$PROJECT_ROOT/scripts/lib/spawn.sh")
    pid_line=$(printf '%s\n' "$spawn_body" | awk '/local pid=\$!/ && !found {print NR; found=1}')
    heartbeat_line=$(printf '%s\n' "$spawn_body" | \
        awk '/start_heartbeat_monitor "\$pid" "\$task_id"/ && !found {print NR; found=1}')

    if [[ -n "$pid_line" && -n "$heartbeat_line" && "$heartbeat_line" -gt "$pid_line" ]]; then
        test_pass
    else
        test_fail "start_heartbeat_monitor not called after PID assignment"
    fi
}

test_heartbeat_macos_linux_compat() {
    test_case "Heartbeat check has macOS/Linux stat compatibility"

    local func_body
    func_body=$(sed -n '/^check_agent_heartbeat()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "stat -f" && echo "$func_body" | grep -q "stat -c"; then
        test_pass
    else
        test_fail "macOS/Linux stat compatibility not found"
    fi
}

test_dynamic_timeout_in_run_agent_sync() {
    test_case "run_agent_sync uses compute_dynamic_timeout"

    if grep -A 20 "run_agent_sync()" "$ALL_SRC" | grep -q "compute_dynamic_timeout"; then
        test_pass
    else
        test_fail "compute_dynamic_timeout not used in run_agent_sync"
    fi
}

test_dry_run_with_heartbeat() {
    test_case "Dry-run works with heartbeat code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_heartbeat_functions_exist
test_dynamic_timeout_function_exists
test_timeout_env_var_defined
test_timeout_direct_mode
test_timeout_full_mode
test_timeout_crossfire_mode
test_timeout_security_mode
test_timeout_env_override
test_heartbeat_in_spawn_agent
test_heartbeat_macos_linux_compat
test_dynamic_timeout_in_run_agent_sync
test_dry_run_with_heartbeat

rm -f "$ALL_SRC"
test_summary
;;
heartbeat-timeout-fallback)
# Regression coverage for the portable run_with_timeout fallback.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"

test_suite "Heartbeat portable timeout fallback"

_wait_for_nonempty_file() {
    local path="$1" attempt
    for ((attempt=0; attempt<100; attempt++)); do
        [[ -s "$path" ]] && return 0
        sleep 0.05
    done
    return 1
}

_pid_is_live() {
    local pid="$1" process_stat
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    process_stat="$(/bin/ps -o stat= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    [[ -n "$process_stat" && "$process_stat" != Z* ]]
}

test_timeout_signals_root_without_ps() {
    test_case "portable timeout signals and reaps its root when ps blocks"
    local target="$TEST_TMP_DIR/timeout-root.sh"
    local pid_file="$TEST_TMP_DIR/timeout-root.pid"
    local rc=0 elapsed_seconds target_pid="" alive=false

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
exec /bin/sleep 4
EOF
    chmod +x "$target"

    # Force the in-process path and simulate blocked process enumeration. The
    # deadline and provider PGID cleanup must not depend on ps returning.
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    ps() { /bin/sleep 30; }

    SECONDS=0
    run_with_timeout 1 "$target" "$pid_file" >/dev/null 2>&1 || rc=$?
    elapsed_seconds=$SECONDS

    unset -f command ps
    [[ -s "$pid_file" ]] && target_pid="$(< "$pid_file")"
    if [[ -n "$target_pid" ]] && kill -0 "$target_pid" 2>/dev/null; then
        alive=true
        kill -KILL "$target_pid" 2>/dev/null || true
    fi

    if [[ "$rc" -eq 124 && -n "$target_pid" && "$alive" == false && \
          "$elapsed_seconds" -le 8 ]]; then
        test_pass
    else
        test_fail "expected rc=124, a reaped root, and completion within 8s; got rc=$rc pid=${target_pid:-missing} alive=$alive elapsed=${elapsed_seconds}s"
    fi
}

test_supervisor_isolates_provider_group_without_mutating_caller() {
    test_case "portable supervisor isolates the provider PGID without changing caller job control"
    local caller_pgid provider_pgid monitor_before monitor_after

    caller_pgid="$(/bin/ps -o pgid= -p "$$" | tr -d '[:space:]')"
    monitor_before="$(set -o | awk '$1 == "monitor" { print $2 }')"
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }

    provider_pgid="$(run_with_timeout 2 /bin/sh -c '/bin/ps -o pgid= -p $$ | tr -d "[:space:]"')"
    monitor_after="$(set -o | awk '$1 == "monitor" { print $2 }')"
    unset -f command

    if [[ "$provider_pgid" =~ ^[1-9][0-9]*$ && "$provider_pgid" != "$caller_pgid" &&
          "$monitor_before" == "$monitor_after" ]]; then
        test_pass
    else
        test_fail "expected private provider PGID and unchanged monitor state; got caller=$caller_pgid provider=${provider_pgid:-missing} monitor=$monitor_before->$monitor_after"
    fi
}

test_timeout_timer_does_not_depend_on_path_sleep() {
    test_case "portable timeout uses an absolute sleep under a restricted PATH"
    local rc=0 elapsed_seconds
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    SECONDS=0
    PATH=/nonexistent run_with_timeout 2 /bin/sleep 1 >/dev/null 2>&1 || rc=$?
    elapsed_seconds=$SECONDS
    unset -f command
    if [[ "$rc" -eq 0 && "$elapsed_seconds" -ge 1 ]]; then
        test_pass
    else
        test_fail "expected rc=0 after at least 1s; got rc=$rc elapsed=${elapsed_seconds}s"
    fi
}

test_completed_timer_failure_outranks_provider_success() {
    test_case "completed timer failure outranks provider success and contains descendants"
    local original_job_check original_timer target child_file rc=0 child_pid="" child_alive=false
    target="$TEST_TMP_DIR/simultaneous-timer-failure-provider.sh"
    child_file="$TEST_TMP_DIR/simultaneous-timer-failure-child.pid"
    cat > "$target" <<'EOF'
#!/bin/bash
/bin/sh -c 'trap "" TERM; exec /bin/sleep 30' &
printf '%s\n' "$!" > "$1"
exit 0
EOF
    chmod +x "$target"

    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }

    original_job_check="$(declare -f _octo_timeout_job_is_running)"
    eval "${original_job_check/_octo_timeout_job_is_running/_octo_timeout_job_is_running_real}"
    original_timer="$(declare -f _octo_timeout_timer)"
    _octo_timeout_timer() {
        local attempt=0
        while [[ ! -s "$child_file" && "$attempt" -lt 50 ]]; do
            /bin/sleep 0.02
            attempt=$((attempt + 1))
        done
        return 71
    }
    _octo_timeout_job_is_running() {
        if [[ "${_octo_delayed_first_poll:-false}" == false && -n "${timer_pid:-}" ]]; then
            _octo_delayed_first_poll=true
            # Observe timer completion without reaping it. A fixed sleep can
            # leave the timer running when the scheduler is under load.
            local timer_poll=0
            while _octo_timeout_job_is_running_real "$timer_pid" && (( timer_poll < 250 )); do
                /bin/sleep 0.02
                timer_poll=$((timer_poll + 1))
            done
        fi
        _octo_timeout_job_is_running_real "$@"
    }
    run_with_timeout 30 "$target" "$child_file" >/dev/null 2>&1 || rc=$?
    unset -f command _octo_timeout_job_is_running _octo_timeout_job_is_running_real _octo_timeout_timer
    eval "$original_job_check"
    eval "$original_timer"

    [[ -s "$child_file" ]] && child_pid="$(< "$child_file")"
    /bin/sleep 0.2
    _pid_is_live "$child_pid" && child_alive=true
    if [[ "$child_alive" == true ]]; then kill -KILL "$child_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 125 && -n "$child_pid" && "$child_alive" == false ]]; then
        test_pass
    else
        test_fail "expected timer rc=71 to yield rc=125 with no descendant; got rc=$rc child=${child_pid:-missing}/$child_alive"
    fi
}

test_simultaneous_successful_deadline_defers_to_provider_completion() {
    test_case "simultaneous successful deadline defers to provider completion"
    local original_job_check original_timer rc=0
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    original_job_check="$(declare -f _octo_timeout_job_is_running)"
    eval "${original_job_check/_octo_timeout_job_is_running/_octo_timeout_job_is_running_real}"
    original_timer="$(declare -f _octo_timeout_timer)"
    _octo_timeout_timer() { return 0; }
    _octo_timeout_job_is_running() {
        if [[ "${_octo_delayed_first_poll:-false}" == false ]]; then
            _octo_delayed_first_poll=true
            /bin/sleep 0.2
        fi
        _octo_timeout_job_is_running_real "$@"
    }
    run_with_timeout 30 /bin/sh -c 'exit 7' >/dev/null 2>&1 || rc=$?
    unset -f command _octo_timeout_job_is_running _octo_timeout_job_is_running_real _octo_timeout_timer
    eval "$original_job_check"
    eval "$original_timer"
    if [[ "$rc" -eq 7 ]]; then
        test_pass
    else
        test_fail "expected provider completion rc=7 to win the successful deadline tie; got rc=$rc"
    fi
}

test_malformed_timeout_fails_before_provider_launch() {
    test_case "malformed timeout fails closed before launching the provider"
    local marker="$TEST_TMP_DIR/malformed-timeout-provider-ran" rc=0
    run_with_timeout not-a-timeout /bin/sh -c ': > "$1"' _ "$marker" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -eq 2 && ! -e "$marker" ]]; then
        test_pass
    else
        test_fail "expected rc=2 and no provider launch; got rc=$rc marker=$([[ -e "$marker" ]] && echo yes || echo no)"
    fi
}

test_timeout_overflow_fails_before_provider_launch() {
    test_case "portable timeout rejects decimal overflow before provider launch"
    local marker="$TEST_TMP_DIR/overflow-timeout-provider-ran" value rc
    for value in 1073741824 18446744073709551616 999999999999999999999999999999; do
        rc=0
        run_with_timeout "$value" /bin/sh -c ': > "$1"' _ "$marker" >/dev/null 2>&1 || rc=$?
        if [[ "$rc" -ne 2 || -e "$marker" ]]; then
            test_fail "expected rc=2 and no provider launch for $value; got rc=$rc marker=$([[ -e "$marker" ]] && echo yes || echo no)"
            return
        fi
    done
    test_pass
}

test_timeout_decimal_normalization_is_bounded() {
    test_case "timeout normalization strips leading zeros and accepts its maximum"
    local zero one maximum
    zero="$(_octo_timeout_normalize_seconds 0000000000)"
    one="$(_octo_timeout_normalize_seconds 0000000001)"
    maximum="$(_octo_timeout_normalize_seconds 1073741823)"
    if [[ "$zero" == 0 && "$one" == 1 && "$maximum" == 1073741823 ]]; then
        test_pass
    else
        test_fail "unexpected normalized values: zero='$zero' one='$one' maximum='$maximum'"
    fi
}

test_timer_failure_fails_closed_and_reaps_provider() {
    test_case "portable timer failure stops and reaps the provider"
    local target="$TEST_TMP_DIR/timer-failure-provider.sh"
    local pid_file="$TEST_TMP_DIR/timer-failure-provider.pid"
    local original_timer rc=0 elapsed_seconds provider_pid="" provider_alive=false

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
exec /bin/sleep 30
EOF
    chmod +x "$target"

    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    original_timer="$(declare -f _octo_timeout_timer)"
    _octo_timeout_timer() { return 71; }

    SECONDS=0
    run_with_timeout 2 "$target" "$pid_file" >/dev/null 2>&1 || rc=$?
    elapsed_seconds=$SECONDS
    unset -f command _octo_timeout_timer
    eval "$original_timer"

    [[ -s "$pid_file" ]] && provider_pid="$(< "$pid_file")"
    sleep 0.2
    _pid_is_live "$provider_pid" && provider_alive=true
    if [[ "$provider_alive" == true ]]; then kill -KILL "$provider_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 125 && "$provider_alive" == false && "$elapsed_seconds" -lt 2 ]]; then
        test_pass
    else
        test_fail "expected rc=125, dead provider, and immediate failure; got rc=$rc pid=${provider_pid:-missing} alive=$provider_alive elapsed=${elapsed_seconds}s"
    fi
}

test_timer_runtime_failure_fails_closed() {
    test_case "portable timer runtime failure cannot leave a provider unbounded"
    local original_timer rc=0 elapsed_seconds
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    original_timer="$(declare -f _octo_timeout_timer)"
    _octo_timeout_timer() {
        /bin/sleep 0.1
        return 72
    }

    SECONDS=0
    run_with_timeout 30 /bin/sleep 30 >/dev/null 2>&1 || rc=$?
    elapsed_seconds=$SECONDS
    unset -f command _octo_timeout_timer
    eval "$original_timer"

    if [[ "$rc" -eq 125 && "$elapsed_seconds" -lt 2 ]]; then
        test_pass
    else
        test_fail "expected immediate rc=125 after timer runtime failure; got rc=$rc elapsed=${elapsed_seconds}s"
    fi
}

test_timeout_kills_term_resistant_descendant_without_ps() {
    test_case "portable timeout kills a TERM-resistant descendant without ps"
    local target="$TEST_TMP_DIR/timeout-tree.sh"
    local root_file="$TEST_TMP_DIR/timeout-tree-root.pid"
    local child_file="$TEST_TMP_DIR/timeout-tree-child.pid"
    local rc=0 elapsed_seconds root_pid="" child_pid=""
    local root_alive=false child_alive=false

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
/bin/sh -c 'trap "" TERM; exec /bin/sleep 30' &
printf '%s\n' "$!" > "$2"
wait
EOF
    chmod +x "$target"

    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    ps() { return 1; }

    SECONDS=0
    run_with_timeout 1 "$target" "$root_file" "$child_file" >/dev/null 2>&1 || rc=$?
    elapsed_seconds=$SECONDS

    unset -f command ps
    [[ -s "$root_file" ]] && root_pid="$(< "$root_file")"
    [[ -s "$child_file" ]] && child_pid="$(< "$child_file")"
    sleep 0.2
    _pid_is_live "$root_pid" && root_alive=true
    _pid_is_live "$child_pid" && child_alive=true

    if [[ "$root_alive" == true ]]; then kill -KILL "$root_pid" 2>/dev/null || true; fi
    if [[ "$child_alive" == true ]]; then kill -KILL "$child_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 124 && -n "$root_pid" && -n "$child_pid" &&
          "$root_alive" == false && "$child_alive" == false &&
          "$elapsed_seconds" -ge 8 && "$elapsed_seconds" -le 30 ]]; then
        test_pass
    else
        test_fail "expected rc=124, a 10s TERM grace, and dead processes within 30s; got rc=$rc root=${root_pid:-missing}/$root_alive child=${child_pid:-missing}/$child_alive elapsed=${elapsed_seconds}s"
    fi
}

test_interruption_cleans_timeout_state_and_preserves_default_term() {
    test_case "portable timeout cleans state before preserving default TERM semantics"
    local case_dir="$TEST_TMP_DIR/timeout-interrupt-default"
    local target="$case_dir/target.sh" harness="$case_dir/harness.sh"
    local root_file="$case_dir/root.pid" harness_pid="" root_pid="" rc=0
    local leaks="" root_alive=false
    mkdir -p "$case_dir"

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
exec /bin/sleep 30
EOF
    cat > "$harness" <<'EOF'
#!/bin/bash
set -u
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
log() { :; }
command() {
    if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
        return 1
    fi
    builtin command "$@"
}
ps() { return 1; }
run_with_timeout 30 "$TARGET" "$ROOT_FILE" >/dev/null 2>&1
EOF
    chmod +x "$target" "$harness"

    TMPDIR="$case_dir" PROJECT_ROOT="$PROJECT_ROOT" TARGET="$target" ROOT_FILE="$root_file" \
        /bin/bash "$harness" >/dev/null 2>&1 &
    harness_pid=$!
    if _wait_for_nonempty_file "$root_file"; then
        root_pid="$(< "$root_file")"
        kill -TERM "$harness_pid"
    else
        kill -KILL "$harness_pid" 2>/dev/null || true
    fi
    set +e
    wait "$harness_pid"
    rc=$?
    set -e
    sleep 0.2

    _pid_is_live "$root_pid" && root_alive=true
    leaks="$(find "$case_dir" -maxdepth 1 -name 'octo-timeout.*' -print)"
    if [[ "$root_alive" == true ]]; then kill -KILL "$root_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 143 && -n "$root_pid" && "$root_alive" == false && -z "$leaks" ]]; then
        test_pass
    else
        test_fail "expected TERM rc=143, dead provider, and no marker; got rc=$rc root=${root_pid:-missing}/$root_alive leaks='${leaks:-none}'"
    fi
}

test_interruption_restores_returning_caller_trap() {
    test_case "portable timeout restores a returning caller TERM trap"
    local case_dir="$TEST_TMP_DIR/timeout-interrupt-trap"
    local target="$case_dir/target.sh" harness="$case_dir/harness.sh"
    local root_file="$case_dir/root.pid" trap_hits="$case_dir/trap-hits"
    local before="$case_dir/trap-before" after="$case_dir/trap-after"
    local harness_pid="" root_pid="" rc=0 hit_count=0 root_alive=false
    mkdir -p "$case_dir"

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
exec /bin/sleep 30
EOF
    cat > "$harness" <<'EOF'
#!/bin/bash
set -u
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
log() { :; }
command() {
    if [[ "${1:-}" == "-v" && ( "${2:-}" == "gtimeout" || "${2:-}" == "timeout" ) ]]; then
        return 1
    fi
    builtin command "$@"
}
ps() { return 1; }
trap 'printf "TERM\n" >> "$TRAP_HITS"' TERM
trap -p TERM > "$TRAP_BEFORE"
set +e
run_with_timeout 30 "$TARGET" "$ROOT_FILE" >/dev/null 2>&1
rc=$?
set -e
trap -p TERM > "$TRAP_AFTER"
kill -TERM "$$"
exit "$rc"
EOF
    chmod +x "$target" "$harness"

    TMPDIR="$case_dir" PROJECT_ROOT="$PROJECT_ROOT" TARGET="$target" ROOT_FILE="$root_file" \
        TRAP_HITS="$trap_hits" TRAP_BEFORE="$before" TRAP_AFTER="$after" /bin/bash "$harness" &
    harness_pid=$!
    if _wait_for_nonempty_file "$root_file"; then
        root_pid="$(< "$root_file")"
        kill -TERM "$harness_pid"
    else
        kill -KILL "$harness_pid" 2>/dev/null || true
    fi
    set +e
    wait "$harness_pid"
    rc=$?
    set -e
    [[ -f "$trap_hits" ]] && hit_count="$(wc -l < "$trap_hits" | tr -d ' ')"
    sleep 0.2
    _pid_is_live "$root_pid" && root_alive=true
    if [[ "$root_alive" == true ]]; then kill -KILL "$root_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 143 && "$hit_count" -eq 2 && -s "$before" &&
          -s "$after" ]] && cmp -s "$before" "$after" && [[ "$root_alive" == false ]]; then
        test_pass
    else
        test_fail "expected rc=143, restored trap invoked twice, and dead provider; got rc=$rc hits=$hit_count root=${root_pid:-missing}/$root_alive"
    fi
}

test_unbounded_interruption_while_waiting_for_status() {
    test_case "timeout-zero supervisor handles TERM while blocked on status FIFO"
    local case_dir="$TEST_TMP_DIR/unbounded-timeout-interrupt"
    local target="$case_dir/target.sh" harness="$case_dir/harness.sh"
    local root_file="$case_dir/root.pid" harness_pid="" root_pid="" rc=0
    local root_alive=false leaks=""
    mkdir -p "$case_dir"

    cat > "$target" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
trap '' TERM
exec /bin/sleep 30
EOF
    cat > "$harness" <<'EOF'
#!/bin/bash
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
log() { :; }
OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
    run_with_timeout --portable-supervisor 0 "$TARGET" "$ROOT_FILE"
EOF
    chmod +x "$target" "$harness"

    TMPDIR="$case_dir" PROJECT_ROOT="$PROJECT_ROOT" TARGET="$target" ROOT_FILE="$root_file" \
        /bin/bash "$harness" >/dev/null 2>&1 &
    harness_pid=$!
    if _wait_for_nonempty_file "$root_file"; then
        root_pid="$(< "$root_file")"
        kill -TERM "$harness_pid"
    else
        kill -KILL "$harness_pid" 2>/dev/null || true
    fi
    set +e
    wait "$harness_pid"
    rc=$?
    set -e
    sleep 0.2

    _pid_is_live "$root_pid" && root_alive=true
    leaks="$(find "$case_dir" -maxdepth 1 -name 'octo-timeout-status.*' -print)"
    if [[ "$root_alive" == true ]]; then kill -KILL "$root_pid" 2>/dev/null || true; fi

    if [[ "$rc" -eq 143 && -n "$root_pid" && "$root_alive" == false && -z "$leaks" ]]; then
        test_pass
    else
        test_fail "expected TERM rc=143, dead provider, and no timeout state; got rc=$rc root=${root_pid:-missing}/$root_alive leaks='${leaks:-none}'"
    fi
}

test_elapsed_measurement_is_single_shell_portable() {
    test_case "elapsed bounds use Bash SECONDS rather than separate Python clocks"
    local source bad_clock
    source="$(< "$SCRIPT_DIR/test-heartbeat-timeout.sh")"
    bad_clock='python3 -c'
    if ! grep -q "$bad_clock.*time.monotonic" <<< "$source" && \
       [[ "$source" == *'SECONDS=0'* ]] && [[ "$source" == *'elapsed_seconds=$SECONDS'* ]]; then
        test_pass
    else
        test_fail "timeout elapsed checks must use one Bash 3.2-portable clock"
    fi
}

test_timeout_signals_root_without_ps
test_supervisor_isolates_provider_group_without_mutating_caller
test_timeout_timer_does_not_depend_on_path_sleep
test_completed_timer_failure_outranks_provider_success
test_simultaneous_successful_deadline_defers_to_provider_completion
test_malformed_timeout_fails_before_provider_launch
test_timeout_overflow_fails_before_provider_launch
test_timeout_decimal_normalization_is_bounded
test_timer_failure_fails_closed_and_reaps_provider
test_timer_runtime_failure_fails_closed
test_timeout_kills_term_resistant_descendant_without_ps
test_interruption_cleans_timeout_state_and_preserves_default_term
test_interruption_restores_returning_caller_trap
test_unbounded_interruption_while_waiting_for_status
test_elapsed_measurement_is_single_shell_portable

test_summary
;;
grasp-timeout-resilience)
# Regression checks for grasp runs where every seat hit a hardcoded 300s cap:
# --timeout must reach run_agent_sync, one failed seat must not abort the phase,
# and a quota-dead agy must not be re-dispatched for each seat.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "grasp timeout resilience"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

test_case "explicit --timeout replaces caller-hardcoded sync timeouts"
unset OCTOPUS_AGENT_TIMEOUT OCTOPUS_TIMEOUT_EXPLICIT OCTOPUS_TIMEOUT_EXPLICIT_SECS
if ! OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 300 >/dev/null && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 300)" == "900" ]] && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 120)" == "900" ]] && \
   ! OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 0 >/dev/null && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 OCTOPUS_AGENT_TIMEOUT=1200 octopus_sync_timeout_override 300)" == "1200" ]] && \
   ! OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=abc octopus_sync_timeout_override 300 >/dev/null && \
   ! OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=0 octopus_sync_timeout_override 300 >/dev/null && \
   ! OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=000 octopus_sync_timeout_override 300 >/dev/null && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=0600 octopus_sync_timeout_override 300)" == "600" ]]; then
    test_pass
else
    test_fail "sync timeout precedence is not OCTOPUS_AGENT_TIMEOUT > --timeout > caller, with 0 kept unbounded"
fi

test_case "council seats keep their own budget under an explicit --timeout"
# council_seat_timeout also keys the seat reaper; overriding it here would turn
# clean 124 timeouts into watchdog kills and beat per-provider council config.
if ! OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 120 council >/dev/null && \
   ! OCTOPUS_AGENT_TIMEOUT=600 octopus_sync_timeout_override 60 council >/dev/null && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 300 grasp)" == "900" ]]; then
    test_pass
else
    test_fail "explicit --timeout overrides council's resolved per-seat timeout"
fi

test_case "internal TIMEOUT rewrites do not change the explicit sync budget"
# review.sh sets TIMEOUT=0 for progress supervision; quality.sh resets it to
# 600 in nested processes. Neither may replace the user's --timeout value.
if [[ "$(TIMEOUT=0 OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 120)" == "900" ]] && \
   [[ "$(TIMEOUT=600 OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_sync_timeout_override 300)" == "900" ]]; then
    test_pass
else
    test_fail "the sync override reads the mutable TIMEOUT global instead of the captured --timeout value"
fi

test_case "--timeout parsing exports the captured value"
orchestrate_source="$(cat "$PROJECT_ROOT/scripts/orchestrate.sh")"
if [[ "$orchestrate_source" == *'OCTOPUS_TIMEOUT_EXPLICIT_SECS="$2"; export OCTOPUS_TIMEOUT_EXPLICIT OCTOPUS_TIMEOUT_EXPLICIT_SECS'* ]]; then
    test_pass
else
    test_fail "--timeout does not export OCTOPUS_TIMEOUT_EXPLICIT_SECS"
fi

test_case "run_agent_sync resolves its timeout through the override helper"
agent_sync_source="$(cat "$PROJECT_ROOT/scripts/lib/agent-sync.sh")"
if [[ "$agent_sync_source" == *'_timeout_override="$(octopus_sync_timeout_override "$timeout_secs" "$phase")"'* ]]; then
    test_pass
else
    test_fail "run_agent_sync bypasses octopus_sync_timeout_override"
fi

RESULTS_DIR="$TEST_TMP_DIR/results"
LOGS_DIR="$TEST_TMP_DIR/logs"
CALLS_FILE="$TEST_TMP_DIR/calls"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
DRY_RUN=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
octo_provider_allowed() { return 0; }
agy() { :; }

# Mock seats: FAIL_SEATS lists "provider:role" pairs that time out (exit 124).
run_agent_sync() {
    local provider="$1" role="${4:-}"
    printf '%s:%s\n' "$provider" "$role" >> "$CALLS_FILE"
    if [[ " ${FAIL_SEATS:-} " == *" ${provider}:${role} "* ]]; then
        # The real health gate prints a placeholder before failing.
        printf '[Provider %s unavailable: fixture]\n' "$provider"
        return 124
    fi
    printf 'Perspective from %s as %s\n' "$provider" "$role"
}

latest_consensus() {
    ls -t "$RESULTS_DIR"/grasp-consensus-*.md 2>/dev/null | head -1
}

reset_run() {
    rm -f "$RESULTS_DIR"/grasp-consensus-*.md "$CALLS_FILE"
    : > "$CALLS_FILE"
}

test_case "a timed-out constraints seat does not abort grasp under errexit"
reset_run
octo_quota_is_dead() { return 1; }
FAIL_SEATS="claude-sonnet:researcher"
# Run in a subshell with errexit on, matching standalone orchestrate.sh grasp.
# The subshell must be a plain statement: bash ignores set -e inside anything
# that is part of an if/&&/|| condition, which would make this test vacuous.
set +e
(set -e; grasp_define "Define the feature" >/dev/null 2>&1)
grasp_rc=$?
set -e
if [[ "$grasp_rc" -eq 0 && -n "$(latest_consensus)" ]]; then
    test_pass
else
    test_fail "one failed seat discarded the gathered perspectives and wrote no consensus"
fi

test_case "grasp fails loudly when every perspective fails"
reset_run
FAIL_SEATS="codex:backend-architect claude-sonnet:backend-architect agy:researcher claude-sonnet:researcher"
set +e
(set -e; grasp_define "Define the feature" >/dev/null 2>&1)
grasp_rc=$?
set -e
if [[ "$grasp_rc" -eq 1 && -z "$(latest_consensus)" ]]; then
    test_pass
else
    test_fail "grasp wrote a consensus with no perspectives or returned success"
fi

test_case "quota-dead agy is skipped for every grasp seat and Claude synthesizes"
reset_run
FAIL_SEATS=""
octo_quota_is_dead() { [[ "$1" == "agy" ]]; }
if grasp_define "Define the feature" >/dev/null 2>&1 && \
   ! grep -q '^agy:' "$CALLS_FILE" && \
   grep -qx 'claude-sonnet:synthesizer' "$CALLS_FILE" && \
   grep -q 'synthesizer: claude-sonnet' "$(latest_consensus)"; then
    test_pass
else
    test_fail "grasp dispatched a quota-dead agy or skipped Claude consensus: $(tr '\n' ' ' < "$CALLS_FILE")"
fi

test_case "agy is still used when it is not quota-dead"
reset_run
octo_quota_is_dead() { return 1; }
if grasp_define "Define the feature" >/dev/null 2>&1 && \
   grep -qx 'agy:researcher' "$CALLS_FILE" && \
   grep -qx 'agy:synthesizer' "$CALLS_FILE" && \
   grep -q 'synthesizer: agy' "$(latest_consensus)"; then
    test_pass
else
    test_fail "healthy agy was not dispatched: $(tr '\n' ' ' < "$CALLS_FILE")"
fi

test_case "failed agy consensus falls back to Claude synthesis"
reset_run
FAIL_SEATS="agy:synthesizer"
if grasp_define "Define the feature" >/dev/null 2>&1 && \
   grep -qx 'claude-sonnet:synthesizer' "$CALLS_FILE" && \
   grep -q 'synthesizer: claude-sonnet' "$(latest_consensus)"; then
    test_pass
else
    test_fail "agy consensus failure did not fall back to Claude"
fi

test_case "timeout hint names the control that applies"
heartbeat_source="$(cat "$PROJECT_ROOT/scripts/lib/heartbeat.sh")"
if [[ "$heartbeat_source" == *'OCTOPUS_AGENT_TIMEOUT=${recommended_timeout} (${recommended_mins}m; overrides --timeout)'* ]]; then
    test_pass
else
    test_fail "timeout hint still recommends --timeout when OCTOPUS_AGENT_TIMEOUT outranks it"
fi

test_summary
;;
probe-seat-timeout)
# Regression checks for probe seats killed at the 600s TIMEOUT default while
# OCTOPUS_AGENT_TIMEOUT asked for more: the probe seat budget, the probe-single
# runner and the probe progress watchdog must resolve one budget with the
# precedence run_agent_sync uses. test-spawn-run-contract.sh covers the
# spawn_agent seat itself.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "probe seat timeout"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/session.sh"
log() { :; }

unset OCTOPUS_AGENT_TIMEOUT OCTOPUS_TIMEOUT_EXPLICIT OCTOPUS_TIMEOUT_EXPLICIT_SECS OCTOPUS_TANGLE_TIMEOUT

test_case "probe seats resolve OCTOPUS_AGENT_TIMEOUT, then --timeout, then TIMEOUT"
if [[ "$(octopus_effective_agent_timeout 600 probe researcher)" == "600" ]] && \
   [[ "$(OCTOPUS_AGENT_TIMEOUT=1200 octopus_effective_agent_timeout 600 probe researcher)" == "1200" ]] && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 octopus_effective_agent_timeout 600 probe researcher)" == "900" ]] && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 OCTOPUS_TIMEOUT_EXPLICIT_SECS=900 OCTOPUS_AGENT_TIMEOUT=1200 octopus_effective_agent_timeout 600 probe researcher)" == "1200" ]] && \
   [[ "$(OCTOPUS_AGENT_TIMEOUT=01200 octopus_effective_agent_timeout 600 probe researcher)" == "1200" ]] && \
   [[ "$(OCTOPUS_AGENT_TIMEOUT=abc octopus_effective_agent_timeout 600 probe researcher)" == "600" ]] && \
   ! OCTOPUS_AGENT_TIMEOUT=99999999999 octopus_effective_agent_timeout 600 probe researcher >/dev/null 2>&1; then
    test_pass
else
    test_fail "probe seat budget is not OCTOPUS_AGENT_TIMEOUT > --timeout > TIMEOUT"
fi

test_case "workflows that wait on TIMEOUT keep it"
# Their collectors stop seats at TIMEOUT, so a larger seat budget would only
# move the kill from the provider watchdog to the collector.
if [[ "$(OCTOPUS_AGENT_TIMEOUT=1200 octopus_effective_agent_timeout 600 review reviewer)" == "600" ]] && \
   [[ "$(OCTOPUS_AGENT_TIMEOUT=1200 octopus_effective_agent_timeout 600 tangle implementer)" == "0" ]] && \
   [[ "$(OCTOPUS_AGENT_TIMEOUT=1200 octopus_effective_agent_timeout 600 tangle reviewer)" == "600" ]]; then
    test_pass
else
    test_fail "OCTOPUS_AGENT_TIMEOUT leaked into a workflow whose collector waits on TIMEOUT"
fi

probe_single_budget_fixture() (
    local fixture_root="$TEST_TMP_DIR/probe-single-budget"
    RESULTS_DIR="$fixture_root/results"; LOGS_DIR="$fixture_root/logs"
    mkdir -p "$fixture_root/project" "$RESULTS_DIR" "$LOGS_DIR"
    PROJECT_ROOT="$fixture_root/project"
    budgets="$fixture_root/budgets"; : > "$budgets"
    SUPPORTS_AGENT_TYPE_ROUTING=false; SUPPORTS_STABLE_AUTH=true
    OCTOPUS_PERSONA_PACKS=off; OCTOPUS_BACKEND=api
    PROVIDER_ENV_ARRAY=()
    preflight_check() { return 0; }
    classify_task() { printf 'research'; }; match_routing_rule() { return 1; }
    apply_persona() { printf '%s' "$2"; }
    enforce_context_budget() { printf '%s' "$1"; }
    octo_routing_policy() { printf 'off'; }
    get_agent_model() { printf 'fixture-model'; }
    get_agent_command() { printf '/bin/true'; }
    validate_agent_command() { return 0; }; record_agent_call() { :; }
    update_metrics() { :; }; bridge_register_task() { :; }
    write_agent_status() { :; }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    octo_prompt_byte_length() { printf '1'; }
    record_outcome() { :; }; record_run_pattern() { :; }
    octo_estimate_tokens_for_file() { printf '1'; }
    classify_agent_output() { printf 'ok:'; }
    update_agent_status() { printf 'status:%s:%s\n' "$2" "$5" >> "$budgets"; }
    octopus_capture_provider_output() {
        printf 'provider:%s\n' "$2" >> "$budgets"
        printf 'fixture output\n' > "$4"
        : > "$5"
    }
    probe_single_agent claude-sonnet 'Probe fixture' budget original >/dev/null || return 1
    cat "$budgets"
)

test_case "probe-single gives the provider and its status rows the resolved budget"
budget_rows="$(TIMEOUT=600 OCTOPUS_AGENT_TIMEOUT=1200 probe_single_budget_fixture 2>/dev/null || true)"
if [[ "$budget_rows" == $'status:running:1200\nprovider:1200\nstatus:completed:1200' ]]; then
    test_pass
else
    test_fail "probe-single used another budget: $(tr '\n' ' ' <<< "${budget_rows:-<none>}")"
fi

test_case "the probe progress watchdog waits for the seat budget"
CYAN=""; GREEN=""; YELLOW=""; RED=""; MAGENTA=""; NC=""
_BOX_TOP=""; _BOX_BOT=""; _DASH=""
RESULTS_DIR="$TEST_TMP_DIR/watchdog-results"
mkdir -p "$RESULTS_DIR"
sleep 30 &
straggler_pid=$!
watchdog_started=$(date +%s)
watchdog_output="$(TIMEOUT=1 OCTOPUS_PROGRESS_GRACE=0 OCTOPUS_AGENT_TIMEOUT=3 \
    display_rich_progress watchdog 1 "$watchdog_started" "$straggler_pid" 2>&1)"
watchdog_elapsed=$(( $(date +%s) - watchdog_started ))
kill "$straggler_pid" 2>/dev/null || true
wait "$straggler_pid" 2>/dev/null || true
if [[ "$watchdog_output" == *"after 3s (timeout 3s + grace)"* && "$watchdog_elapsed" -ge 3 ]]; then
    test_pass
else
    test_fail "watchdog stopped after ${watchdog_elapsed}s instead of the 3s seat budget"
fi

test_summary
;;
ci-step-timeout)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Bounded CI step"

# Every fixture uses the real helper and has an independent outer deadline.
check_ci_step() {
    python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" "$1" <<'PY'
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import time

root, tmp, case = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
helper = root / "tests/helpers/run-ci-step.py"
work = tmp / case
work.mkdir(mode=0o700)
log = work / "logs" / "output.log"
base = [sys.executable, str(helper), "--timeout", "3", "--log", str(log), "--"]

def run(code, *args, prefix=None):
    """Execute an inert command with an independent outer deadline."""
    return subprocess.run((prefix or base) + [sys.executable, "-c", code, *map(str, args)],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=12)

def stopped(pid):
    """Treat absent or zombie fixture processes as terminated."""
    result = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)],
                            stdout=subprocess.PIPE, text=True, timeout=2)
    return not result.stdout.strip() or result.stdout.strip().startswith("Z")

def assert_stopped(pids):
    """Wait for owned fixtures, then clean up any survivors."""
    try:
        for _ in range(50):
            if all(stopped(pid) for pid in pids):
                return
            time.sleep(.02)
        raise AssertionError(f"owned children survived: {pids}")
    finally:
        for pid in pids:
            if not stopped(pid):
                os.kill(pid, signal.SIGKILL)

if case == "success":
    result = run("print('success-output')")
    assert result.returncode == 0, result.stdout
    assert result.stdout == log.read_bytes() == b"success-output\n"
    assert stat.S_IMODE(log.stat().st_mode) == 0o600
    assert stat.S_IMODE(log.parent.stat().st_mode) == 0o700
elif case == "nonzero":
    result = run("import sys; print('failed-output'); sys.exit(7)")
    assert result.returncode == 7, result.stdout
    assert result.stdout == log.read_bytes() == b"failed-output\n"
elif case == "timeout":
    result = run("import time; print('partial-output', flush=True); time.sleep(30)")
    assert result.returncode == 124, result.stdout
    assert b"partial-output" in result.stdout and b"timed out after 3s" in result.stdout
    assert b"time.sleep(30)" in result.stdout
    assert result.stdout == log.read_bytes()
elif case == "selfsignal":
    caller_group = os.getpgrp()
    result = run("import os,signal; print('before-group-signal', flush=True); os.killpg(os.getpgrp(), signal.SIGTERM)")
    assert result.returncode == 143, result.stdout
    assert result.stdout == log.read_bytes() == b"before-group-signal\n"
    assert os.getpgrp() == caller_group
    os.killpg(caller_group, 0)
elif case in ("tree", "interrupt", "cleanup-interrupt"):
    pidfile = work / "pids"
    output_ready = work / "output-ready"
    cleanup_marker = work / "cleanup-started"
    cleanup_release = work / "cleanup-release"
    fixture = """import os,signal,subprocess,sys,time
from pathlib import Path
signal.signal(signal.SIGTERM, signal.SIG_IGN)
child = subprocess.Popen([sys.executable, '-c', 'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)'])
Path(sys.argv[1]).write_text(f'{os.getpid()} {child.pid}')
print('tree-started', flush=True)
if sys.argv[2] != 'tree':
    # Exceed both pipe capacity and the retained-output limit before signalling.
    print('x' * (17 * 1024 * 1024), flush=True)
Path(sys.argv[3]).touch()
time.sleep(30)
"""
    caller_group = os.getpgrp()
    command = base.copy()
    if case == "interrupt":
        command[command.index("--timeout") + 1] = "5"
    elif case == "cleanup-interrupt":
        launcher = r'''
import importlib.util
from pathlib import Path
import sys

helper, marker, release = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("ci_cleanup_interrupt", helper)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
original_load = module.load_supervisor

def synchronized_load():
    """Pause the real terminator at its first cleanup wait."""
    run = original_load()
    original_terminate = run.__globals__["_terminate_process_tree"]
    clock = run.__globals__["time"]
    original_sleep = clock.sleep
    cleaning = False

    def terminate(*args):
        """Track the real cleanup call without replacing its signals or waits."""
        nonlocal cleaning
        cleaning = True
        try:
            return original_terminate(*args)
        finally:
            cleaning = False

    def cleanup_sleep(seconds):
        """Let the harness deliver its first signal during the cleanup wait."""
        if cleaning and not Path(marker).exists():
            Path(marker).touch()
            while not Path(release).exists():
                original_sleep(.01)
        original_sleep(seconds)

    run.__globals__["_terminate_process_tree"] = terminate
    clock.sleep = cleanup_sleep
    return run

module.load_supervisor = synchronized_load
sys.argv = [helper, *sys.argv[4:]]
raise SystemExit(module.main())
'''
        command = [sys.executable, "-c", launcher, str(helper), str(cleanup_marker),
                   str(cleanup_release), *base[2:]]
    process = subprocess.Popen(command + [sys.executable, "-c", fixture, str(pidfile), case, str(output_ready)],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 5
        while not output_ready.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(.01)
        assert pidfile.exists() and output_ready.exists(), "fixture did not finish emitting before timeout"
        if case == "cleanup-interrupt":
            deadline = time.monotonic() + 5
            while not cleanup_marker.exists() and process.poll() is None and time.monotonic() < deadline:
                time.sleep(.01)
            assert cleanup_marker.exists(), "fixture did not enter its cleanup wait"
        if case != "tree":
            process.send_signal(signal.SIGTERM)
            cleanup_release.touch()
        output, _ = process.communicate(timeout=8)
        assert process.returncode == (124 if case == "tree" else 143), output
        if case != "tree":
            emitted, separator, diagnostic = output.partition(b"\nCI step interrupted by signal 15: ")
            assert separator and emitted.startswith(b"x" * 1024), "interruption dropped captured output"
            assert emitted == b"x" * len(emitted), "retained output is not the emitted tail"
            assert output == log.read_bytes()
            assert len(output) == 16 * 1024 * 1024
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=2)
        if pidfile.exists():
            assert_stopped(list(map(int, pidfile.read_text().split())))
    assert os.getpgrp() == caller_group
    os.killpg(caller_group, 0)
elif case == "invalid":
    marker = work / "should-not-exist"
    fixture = "from pathlib import Path; import sys; Path(sys.argv[1]).touch()"
    for invalid in ("0", "-1", "nan", "inf", "bad"):
        prefix = base.copy()
        prefix[prefix.index("--timeout") + 1] = invalid
        assert run(fixture, marker, prefix=prefix).returncode != 0
        assert not marker.exists()
    public = work / "public"
    public.mkdir()
    public.chmod(0o755)
    prefix = base.copy()
    prefix[prefix.index(str(log))] = str(public / "output.log")
    assert run(fixture, marker, prefix=prefix).returncode == 125
    assert not marker.exists()
    log.parent.mkdir(mode=0o700)
    log.symlink_to(marker)
    assert run(fixture, marker).returncode == 125
    assert not marker.exists()
elif case == "tail":
    limit = 16 * 1024 * 1024
    prefix = base.copy()
    prefix[prefix.index("--timeout") + 1] = "5"
    result = run("import sys; sys.stdout.write('x' * (17 * 1024 * 1024)); print('TAIL-END')", prefix=prefix)
    assert result.returncode == 0
    assert len(log.read_bytes()) == limit
    assert result.stdout == log.read_bytes()
    assert result.stdout.endswith(b"TAIL-END\n")
else:
    raise AssertionError(case)
PY
}

for scenario in success nonzero timeout selfsignal tree interrupt cleanup-interrupt invalid tail; do
    test_case "CI step $scenario"
    if check_ci_step "$scenario"; then test_pass; else test_fail "$scenario contract failed"; fi
done
test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
