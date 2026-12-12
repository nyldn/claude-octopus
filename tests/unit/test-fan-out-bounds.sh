#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: bounded fan-out and parallel contract cancellation.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   fan-out-bounds
#   parallel-contract-cancellation

octo_groups=(fan-out-bounds parallel-contract-cancellation)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
fan-out-bounds)
# Unit coverage for bounded parallel execution and structured seat outcomes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Bounded fan-out outcomes"

source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"

export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export OCTOPUS_PARALLEL_REPORT_FILE="$TEST_TMP_DIR/parallel-report.json"
export TMPDIR="$TEST_TMP_DIR/parallel-tmp"
mkdir -p "$WORKSPACE_DIR/state" "$TMPDIR"

AVAILABLE_AGENTS="codex agy openrouter qwen perplexity copilot ollama"
MAX_PARALLEL=2
SUPPORTS_DISABLE_CRON_ENV=false
TASKS_FILE="$TEST_TMP_DIR/tasks.json"

ACTIVE_FILE="$TEST_TMP_DIR/active"
MAX_ACTIVE_FILE="$TEST_TMP_DIR/max-active"
COUNTER_LOCK="$TEST_TMP_DIR/counter.lock"
PID_FILE="$TEST_TMP_DIR/pids"
CIRCUIT_CALLS_FILE="$TEST_TMP_DIR/circuit-calls"
QUOTA_CALLS_FILE="$TEST_TMP_DIR/quota-calls"
CIRCUIT_PROVIDER=openrouter
QUOTA_PROVIDER=qwen
AGGREGATE_RC=0

log() { :; }
render_agent_summary() { :; }
aggregate_results() { return "$AGGREGATE_RC"; }

is_provider_available() {
    printf '%s\n' "$1" >> "$CIRCUIT_CALLS_FILE"
    [[ "$1" != "$CIRCUIT_PROVIDER" ]]
}

octo_quota_is_dead() {
    printf '%s\n' "$1" >> "$QUOTA_CALLS_FILE"
    [[ "$1" == "$QUOTA_PROVIDER" ]]
}

update_active_count() {
    local delta="$1" active max_active
    while ! mkdir "$COUNTER_LOCK" 2>/dev/null; do sleep 0.01; done
    active=$(<"$ACTIVE_FILE")
    active=$((active + delta))
    printf '%s\n' "$active" > "$ACTIVE_FILE"
    max_active=$(<"$MAX_ACTIVE_FILE")
    if (( active > max_active )); then
        printf '%s\n' "$active" > "$MAX_ACTIVE_FILE"
    fi
    rmdir "$COUNTER_LOCK"
}

spawn_agent_capture_pid() {
    local agent="$1" task_id="$3" delay=0.08 exit_code=0 handoff wrapper_pid child_pid
    [[ "$agent" == "perplexity" ]] && return 23
    [[ "$agent" == "codex" ]] && delay=0.30
    [[ "$agent" == "copilot" ]] && exit_code=7

    update_active_count 1
    (
        (
            # Wait for a peer so setup work cannot consume the overlap window.
            if [[ "$agent" == codex ]] && (( MAX_PARALLEL > 1 )); then
                for fixture_wait in {1..250}; do
                    fixture_peak=$(<"$MAX_ACTIVE_FILE")
                    if [[ "$fixture_peak" =~ ^[0-9]+$ ]] && (( fixture_peak >= 2 )); then
                        break
                    fi
                    sleep 0.02
                done
            fi
            sleep "$delay"
            update_active_count -1
            mkdir -p "$WORKSPACE_DIR/.octo/agents"
            printf '%s\n' "$exit_code" > "$WORKSPACE_DIR/.octo/agents/${task_id}.done.tmp"
            mv "$WORKSPACE_DIR/.octo/agents/${task_id}.done.tmp" \
                "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
            exit "$exit_code"
        ) &
        printf '%s\n' "$!" > "$TEST_TMP_DIR/handoff-${task_id}"
    ) &
    wrapper_pid=$!
    wait "$wrapper_pid"
    child_pid=$(<"$TEST_TMP_DIR/handoff-${task_id}")
    rm -f "$TEST_TMP_DIR/handoff-${task_id}"
    printf '%s\t%s\n' "$task_id" "$child_pid" >> "$PID_FILE"
    printf '%s\n' "$child_pid"
}

reset_run_state() {
    printf '0\n' > "$ACTIVE_FILE"
    printf '0\n' > "$MAX_ACTIVE_FILE"
    : > "$PID_FILE"
    : > "$CIRCUIT_CALLS_FILE"
    : > "$QUOTA_CALLS_FILE"
    rm -rf "$WORKSPACE_DIR/.octo"
    rm -f "$OCTOPUS_PARALLEL_REPORT_FILE"
}

run_parallel() {
    local tasks_json="$1"
    printf '%s\n' "$tasks_json" > "$TASKS_FILE"
    if parallel_execute "$TASKS_FILE"; then
        PARALLEL_RC=0
    else
        PARALLEL_RC=$?
    fi
}

reset_run_state
run_parallel '{"tasks":[
  {"id":"slow","agent":"codex","prompt":"slow"},
  {"id":"fast","agent":"agy","prompt":"fast"},
  {"id":"unknown","agent":"missing","prompt":"unknown"},
  {"id":"circuit","agent":"openrouter","prompt":"circuit"},
  {"id":"quota","agent":"qwen","prompt":"quota"},
  {"id":"spawn","agent":"perplexity","prompt":"spawn"},
  {"id":"child","agent":"copilot","prompt":"child"},
  {"id":"last","agent":"ollama","prompt":"last"},
  {"agent":"agy","prompt":"missing id"},
  {"id":"missing-agent","prompt":"missing agent"},
  {"id":"missing-prompt","agent":"agy"},
  {"id":"../escape","agent":"agy","prompt":"unsafe id"},
  "not-an-object"
]}'

test_case "mixed execution emits one ordered record per configured seat"
expected_ids='["slow","fast","unknown","circuit","quota","spawn","child","last",null,"missing-agent","missing-prompt","../escape",null]'
if [[ -f "$OCTOPUS_PARALLEL_REPORT_FILE" ]] &&
   jq -e --argjson ids "$expected_ids" '
       .schema_version == 1 and
       ([.results[].id] == $ids) and
       (.results | length == 13)
   ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "parallel report is missing seats or does not preserve configured order"
fi

test_case "skipped and failed seats include explicit terminal reasons"
if [[ -f "$OCTOPUS_PARALLEL_REPORT_FILE" ]] && jq -e '
    (.results[] | select(.id == "unknown")) == {sequence:2,id:"unknown",agent:"missing",status:"skipped",reason:"unknown-agent",exit_code:null} and
    (.results[] | select(.id == "circuit")) == {sequence:3,id:"circuit",agent:"openrouter",status:"skipped",reason:"circuit-open",exit_code:null} and
    (.results[] | select(.id == "quota")) == {sequence:4,id:"quota",agent:"qwen",status:"skipped",reason:"quota-dead",exit_code:null} and
    (.results[] | select(.id == "spawn")) == {sequence:5,id:"spawn",agent:"perplexity",status:"failed",reason:"failed-spawn",exit_code:23} and
    (.results[] | select(.id == "child")) == {sequence:6,id:"child",agent:"copilot",status:"failed",reason:"child-exit",exit_code:7} and
    .results[8] == {sequence:8,id:null,agent:"agy",status:"skipped",reason:"missing-id",exit_code:null} and
    .results[9] == {sequence:9,id:"missing-agent",agent:null,status:"skipped",reason:"missing-agent",exit_code:null} and
    .results[10] == {sequence:10,id:"missing-prompt",agent:"agy",status:"skipped",reason:"missing-prompt",exit_code:null} and
    .results[11] == {sequence:11,id:"../escape",agent:"agy",status:"skipped",reason:"invalid-id",exit_code:null} and
    .results[12] == {sequence:12,id:null,agent:null,status:"skipped",reason:"malformed-task",exit_code:null}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "terminal reasons were absent or ambiguous"
fi

test_case "active children reach but never exceed MAX_PARALLEL"
max_active=$(<"$MAX_ACTIVE_FILE")
if (( max_active == MAX_PARALLEL )); then
    test_pass
else
    test_fail "expected peak concurrency $MAX_PARALLEL, observed $max_active"
fi

test_case "spawn and health hooks are exercised for the configured seats"
spawned_ids=$(cut -f1 "$PID_FILE" | jq -Rsc 'split("\n") | map(select(length > 0))')
if [[ "$spawned_ids" == '["slow","fast","child","last"]' ]] &&
   grep -qx 'openrouter' "$CIRCUIT_CALLS_FILE" &&
   grep -qx 'qwen' "$QUOTA_CALLS_FILE"; then
    test_pass
else
    test_fail "report records were not backed by the expected spawn and health checks"
fi

test_case "parallel execution reaps every spawned child"
alive=""
while IFS=$'\t' read -r task_id child_pid; do
    [[ -z "$child_pid" ]] && continue
    if kill -0 "$child_pid" 2>/dev/null; then
        alive+=" $task_id:$child_pid"
    fi
done < "$PID_FILE"
if [[ -z "$alive" ]]; then
    test_pass
else
    test_fail "spawned children remain observable after return:$alive"
fi

test_case "parallel execution consumes production completion markers"
remaining_markers=$(find "$WORKSPACE_DIR/.octo/agents" -type f -name '*.done' 2>/dev/null | wc -l | tr -d '[:space:]')
if [[ "$remaining_markers" -eq 0 ]]; then
    test_pass
else
    test_fail "$remaining_markers completion markers were left stale"
fi

test_case "completed seats use the same exact terminal record schema"
if jq -e '
    .results[0] == {sequence:0,id:"slow",agent:"codex",status:"completed",reason:"completed",exit_code:0} and
    .results[1] == {sequence:1,id:"fast",agent:"agy",status:"completed",reason:"completed",exit_code:0} and
    .results[7] == {sequence:7,id:"last",agent:"ollama",status:"completed",reason:"completed",exit_code:0}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "completed seat records do not match the terminal schema"
fi

test_case "mixed terminal outcomes produce degraded aggregate status"
if [[ "$PARALLEL_RC" -eq 0 ]] && jq -e '
    .status == "degraded" and
    .counts == {total:13,completed:3,skipped:8,failed:2} and
    .aggregation_exit_code == 0
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "mixed run did not report degraded with the expected counts"
fi

reset_run_state
MAX_PARALLEL=1
run_parallel '{"tasks":[
  {"id":"one","agent":"codex","prompt":"one"},
  {"id":"two","agent":"agy","prompt":"two"},
  {"id":"three","agent":"ollama","prompt":"three"}
]}'

test_case "all successful seats produce complete aggregate status"
if [[ "$PARALLEL_RC" -eq 0 ]] && jq -e '
    .status == "complete" and
    .counts == {total:3,completed:3,skipped:0,failed:0}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "successful run did not report complete"
fi

test_case "MAX_PARALLEL=1 serializes the queue"
if [[ "$(<"$MAX_ACTIVE_FILE")" -eq 1 ]]; then
    test_pass
else
    test_fail "serial queue exceeded one active child"
fi

reset_run_state
MAX_PARALLEL=2
run_parallel '{"tasks":[
  {"id":"unknown-only","agent":"missing","prompt":"unknown"},
  {"id":"spawn-only","agent":"perplexity","prompt":"spawn"}
]}'

test_case "a run with no completed seat produces failed aggregate status"
if [[ "$PARALLEL_RC" -ne 0 ]] && jq -e '
    .status == "failed" and
    .counts == {total:2,completed:0,skipped:1,failed:1}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "run with no completed seat did not fail explicitly"
fi

reset_run_state
run_parallel '{"tasks":[
  {"id":"circuit-only","agent":"openrouter","prompt":"circuit"},
  {"id":"quota-only","agent":"qwen","prompt":"quota"}
]}'

test_case "an all-skipped run is failed rather than degraded"
if [[ "$PARALLEL_RC" -ne 0 ]] && jq -e '
    .status == "failed" and
    .counts == {total:2,completed:0,skipped:2,failed:0}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "all-skipped run did not fail explicitly"
fi

reset_run_state
run_parallel '{"tasks":[]}'

test_case "an empty task list is a complete no-op"
if [[ "$PARALLEL_RC" -eq 0 ]] && jq -e '
    .status == "complete" and
    .counts == {total:0,completed:0,skipped:0,failed:0} and
    .results == []
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "empty task list did not report a complete no-op"
fi

reset_run_state
MAX_PARALLEL=1
run_parallel '{"tasks":[
  {"id":"duplicate","agent":"agy","prompt":"first"},
  {"id":"duplicate","agent":"ollama","prompt":"second"}
]}'

test_case "duplicate task IDs are rejected before a second spawn"
if [[ "$PARALLEL_RC" -eq 0 ]] && jq -e '
    .status == "degraded" and
    .counts == {total:2,completed:1,skipped:1,failed:0} and
    .results[0].status == "completed" and
    .results[1] == {sequence:1,id:"duplicate",agent:"ollama",status:"skipped",reason:"duplicate-id",exit_code:null}
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null 2>&1 &&
   [[ "$(cut -f1 "$PID_FILE" | grep -c '^duplicate$' || true)" -eq 1 ]]; then
    test_pass
else
    test_fail "duplicate IDs spawned more than once or shared a completion marker"
fi

test_case "parallel temp resources are cleaned before normal return"
if find "$TMPDIR" -maxdepth 1 \( -name 'octo-parallel-outcomes.*' -o -name 'octo-parallel-spawn.*' \) \
    -print | grep -c . >/dev/null 2>&1; then
    test_fail "parallel execution left normal-exit temp resources"
else
    test_pass
fi

test_case "fallback group signalling requires the provider PID to own its process group"
if awk '
    /pgid=.*ps -o pgid=/ { saw_lookup = 1 }
    /\[\[ "\$pgid" == "\$pid" \]\] && kill -STOP -- "-\$pid"/ { saw_guard = 1 }
    /kill -KILL -- "-\$pid"/ { saw_group_kill = 1 }
    END { exit !(saw_lookup && saw_guard && saw_group_kill) }
' "$PROJECT_ROOT/scripts/lib/parallel.sh"; then
    test_pass
else
    test_fail "negative-PID signals are not guarded by a matching process-group lookup"
fi

test_case "TERM cleanup preserves the caller trap and removes parallel temp resources"
interrupt_runner="$TEST_TMP_DIR/parallel-interrupt-runner.sh"
interrupt_tasks="$TEST_TMP_DIR/interrupt-tasks.json"
interrupt_marker="$TEST_TMP_DIR/previous-term-handler"
interrupt_child="$TEST_TMP_DIR/interrupt-child"
interrupt_ready="$TEST_TMP_DIR/interrupt-ready"
cat > "$interrupt_tasks" <<'JSON'
{"tasks":[{"id":"interrupt","agent":"agy","prompt":"wait"}]}
JSON
cat > "$interrupt_runner" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
export OCTOPUS_RUN_ID=parallel-interrupt
log() { :; }
render_agent_summary() { :; }
aggregate_results() { :; }
is_provider_available() { return 0; }
octo_quota_is_dead() { return 1; }
spawn_agent_capture_pid() {
    write_agent_status agy running 1 0 '' 0 "$RESULTS_DIR/agy-interrupt.md" researcher spawn-interrupt
    write_agent_status codex running 1 0 '' 0 "$RESULTS_DIR/codex-unrelated.md" researcher spawn-unrelated
    write_agent_status agy ok 1 1 '' 0 "$RESULTS_DIR/agy-complete.md" researcher spawn-complete
    (
        sleep 30 &
        printf '%s\n' "$!" > "$INTERRUPT_CHILD"
        wait
    ) &
    wrapper_pid=$!
    if [[ "${OCTOPUS_SPAWN_PID_HANDOFF_FD:-}" == "9" ]]; then
        printf 'wrapper:%s\n' "$wrapper_pid" >&9
    fi
    printf ready > "$INTERRUPT_READY"
    while :; do sleep 0.05; done
}
trap 'printf previous > "$INTERRUPT_MARKER"; exit 143' TERM
AVAILABLE_AGENTS=agy
MAX_PARALLEL=1
SUPPORTS_DISABLE_CRON_ENV=false
RESULTS_DIR="$WORKSPACE_DIR/results"
parallel_execute "$INTERRUPT_TASKS"
RUNNER
chmod +x "$interrupt_runner"
PROJECT_ROOT="$PROJECT_ROOT" INTERRUPT_MARKER="$interrupt_marker" \
INTERRUPT_CHILD="$interrupt_child" INTERRUPT_READY="$interrupt_ready" \
INTERRUPT_TASKS="$interrupt_tasks" \
WORKSPACE_DIR="$WORKSPACE_DIR" OCTOPUS_PARALLEL_REPORT_FILE="$OCTOPUS_PARALLEL_REPORT_FILE" \
TMPDIR="$TMPDIR" "$interrupt_runner" &
interrupt_pid=$!
for _ in $(seq 1 100); do
    [[ -f "$interrupt_ready" && -f "$interrupt_child" ]] && break
    sleep 0.05
done
kill -TERM "$interrupt_pid" 2>/dev/null || true
if wait "$interrupt_pid"; then interrupt_rc=0; else interrupt_rc=$?; fi
interrupt_child_dead=false
if [[ -f "$interrupt_child" ]]; then
    child_pid="$(<"$interrupt_child")"
    for _ in $(seq 1 100); do
        kill -0 "$child_pid" 2>/dev/null || break
        sleep 0.05
    done
    if ! kill -0 "$child_pid" 2>/dev/null; then
        interrupt_child_dead=true
    fi
fi
leftovers="$(find "$TMPDIR" -maxdepth 1 \( -name 'octo-parallel-outcomes.*' -o -name 'octo-parallel-spawn.*' -o -name 'octo-parallel-pid.*' \) -print)"
if [[ "$interrupt_rc" -eq 143 && -f "$interrupt_marker" && \
      "$interrupt_child_dead" == "true" && -z "$leftovers" ]]; then
    test_pass
else
    test_fail "TERM cleanup rc=$interrupt_rc prior_handler=$([[ -f "$interrupt_marker" ]] && echo yes || echo no) child_dead=$interrupt_child_dead leftovers=$leftovers"
fi

test_case "TERM records cancellation with the interrupted seat's exact identity and path"
if jq -e --arg file "$WORKSPACE_DIR/results/agy-interrupt.md" '
    .agents | any(.seat_id == "spawn-interrupt" and .status == "cancelled" and
        .transition == "cancelled" and .output_file == $file and .role == "researcher")
    ' "$WORKSPACE_DIR/runs/parallel-interrupt/agents.json" >/dev/null; then
    test_pass
else
    test_fail "interrupted seat retained its running ledger row"
fi

test_case "TERM leaves unrelated running and completed seats unchanged"
if jq -e '.agents | any(.seat_id == "spawn-unrelated" and .status == "running") and
    any(.seat_id == "spawn-complete" and .status == "ok")' \
    "$WORKSPACE_DIR/runs/parallel-interrupt/agents.json" >/dev/null; then
    test_pass
else
    test_fail "cleanup changed a seat it did not interrupt"
fi

test_case "an interrupted task can be admitted again in the same run"
rm -f "$TEST_TMP_DIR/interrupted-retry-admitted"
if (
    trap - EXIT
    source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
    export OCTOPUS_RUN_ID=parallel-interrupt
    RESULTS_DIR="$WORKSPACE_DIR/results"
    spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/interrupted-retry-admitted"; return 1; }
    parallel_execute "$interrupt_tasks" >/dev/null 2>&1 || true
    [[ -f "$TEST_TMP_DIR/interrupted-retry-admitted" ]]
); then
    test_pass
else
    test_fail "the cancelled task's stale running status still blocks its retry"
fi

test_case "TERM before the first tracked PID is set-u safe"
early_runner="$TEST_TMP_DIR/parallel-early-interrupt-runner.sh"
early_marker="$TEST_TMP_DIR/early-previous-term-handler"
early_ready="$TEST_TMP_DIR/early-spawn-entered"
cat > "$early_runner" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
log() { :; }
render_agent_summary() { :; }
aggregate_results() { :; }
is_provider_available() { return 0; }
octo_quota_is_dead() { return 1; }
spawn_agent_capture_pid() {
    printf ready > "$EARLY_READY"
    while :; do sleep 0.05; done
}
trap 'printf previous > "$EARLY_MARKER"; exit 143' TERM
AVAILABLE_AGENTS=agy
MAX_PARALLEL=1
SUPPORTS_DISABLE_CRON_ENV=false
parallel_execute "$INTERRUPT_TASKS"
RUNNER
chmod +x "$early_runner"
PROJECT_ROOT="$PROJECT_ROOT" EARLY_MARKER="$early_marker" EARLY_READY="$early_ready" \
INTERRUPT_TASKS="$interrupt_tasks" WORKSPACE_DIR="$WORKSPACE_DIR" \
OCTOPUS_PARALLEL_REPORT_FILE="$OCTOPUS_PARALLEL_REPORT_FILE" TMPDIR="$TMPDIR" \
"$early_runner" &
early_pid=$!
for _ in $(seq 1 100); do
    [[ -f "$early_ready" ]] && break
    sleep 0.05
done
kill -TERM "$early_pid" 2>/dev/null || true
if wait "$early_pid"; then early_rc=0; else early_rc=$?; fi
early_leftovers="$(find "$TMPDIR" -maxdepth 1 \( -name 'octo-parallel-outcomes.*' -o -name 'octo-parallel-spawn.*' -o -name 'octo-parallel-pid.*' \) -print)"
if [[ "$early_rc" -eq 143 && -f "$early_marker" && -z "$early_leftovers" ]]; then
    test_pass
else
    test_fail "early TERM cleanup rc=$early_rc prior_handler=$([[ -f "$early_marker" ]] && echo yes || echo no) leftovers=$early_leftovers"
fi

test_case "TERM harvests a capture-window provider PID and kills its process group"
capture_runner="$TEST_TMP_DIR/parallel-capture-interrupt-runner.sh"
capture_marker="$TEST_TMP_DIR/capture-previous-term-handler"
capture_ready="$TEST_TMP_DIR/capture-provider-ready"
capture_provider_file="$TEST_TMP_DIR/capture-provider-pid"
capture_child_file="$TEST_TMP_DIR/capture-provider-child-pid"
capture_path_file="$TEST_TMP_DIR/capture-temp-path"
cat > "$capture_runner" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
log() { :; }
render_agent_summary() { :; }
aggregate_results() { :; }
is_provider_available() { return 0; }
octo_quota_is_dead() { return 1; }
spawn_agent_capture_pid() {
    capture_file=$(mktemp "${TMPDIR:-/tmp}/octo-spawn-pid.XXXXXX")
    printf '%s\n' "$capture_file" > "$CAPTURE_PATH_FILE"
    set -m
    (
        sleep 30 &
        printf '%s\n' "$!" > "$CAPTURE_CHILD_FILE"
        wait
    ) &
    provider_pid=$!
    set +m
    printf '%s\n' "$provider_pid" > "$CAPTURE_PROVIDER_FILE"
    printf '%s\n' "$provider_pid" > "$capture_file"
    printf 'capture-file:%s\n' "$capture_file" >&9
    printf ready > "$CAPTURE_READY"
    while :; do sleep 0.05; done
}
trap 'printf previous > "$CAPTURE_MARKER"; exit 143' TERM
AVAILABLE_AGENTS=agy
MAX_PARALLEL=1
SUPPORTS_DISABLE_CRON_ENV=false
parallel_execute "$INTERRUPT_TASKS"
RUNNER
chmod +x "$capture_runner"
PROJECT_ROOT="$PROJECT_ROOT" CAPTURE_MARKER="$capture_marker" \
CAPTURE_READY="$capture_ready" CAPTURE_PROVIDER_FILE="$capture_provider_file" \
CAPTURE_CHILD_FILE="$capture_child_file" CAPTURE_PATH_FILE="$capture_path_file" \
INTERRUPT_TASKS="$interrupt_tasks" WORKSPACE_DIR="$WORKSPACE_DIR" \
OCTOPUS_PARALLEL_REPORT_FILE="$OCTOPUS_PARALLEL_REPORT_FILE" TMPDIR="$TMPDIR" \
"$capture_runner" &
capture_runner_pid=$!
for _ in $(seq 1 100); do
    [[ -f "$capture_ready" && -f "$capture_child_file" ]] && break
    sleep 0.05
done
kill -TERM "$capture_runner_pid" 2>/dev/null || true
if wait "$capture_runner_pid"; then capture_rc=0; else capture_rc=$?; fi
capture_provider_pid="$(<"$capture_provider_file")"
capture_child_pid="$(<"$capture_child_file")"
for _ in $(seq 1 100); do
    if ! kill -0 "$capture_provider_pid" 2>/dev/null && \
       ! kill -0 "$capture_child_pid" 2>/dev/null; then
        break
    fi
    sleep 0.05
done
capture_processes_dead=false
if ! kill -0 "$capture_provider_pid" 2>/dev/null && \
   ! kill -0 "$capture_child_pid" 2>/dev/null; then
    capture_processes_dead=true
fi
capture_temp_path="$(<"$capture_path_file")"
capture_leftovers="$(find "$TMPDIR" -maxdepth 1 \( -name 'octo-parallel-outcomes.*' -o -name 'octo-parallel-spawn.*' -o -name 'octo-parallel-pid.*' \) -print)"
if [[ "$capture_rc" -eq 143 && -f "$capture_marker" && \
      "$capture_processes_dead" == "true" && ! -e "$capture_temp_path" && \
      -z "$capture_leftovers" ]]; then
    test_pass
else
    test_fail "capture TERM rc=$capture_rc prior_handler=$([[ -f "$capture_marker" ]] && echo yes || echo no) processes_dead=$capture_processes_dead capture_temp=$capture_temp_path leftovers=$capture_leftovers"
fi

reset_run_state
AGGREGATE_RC=9
run_parallel '{"tasks":[{"id":"aggregate","agent":"agy","prompt":"aggregate"}]}'

test_case "aggregation failure overrides successful seat status"
if [[ "$PARALLEL_RC" -eq 9 ]] && jq -e '
    .status == "failed" and
    .counts == {total:1,completed:1,skipped:0,failed:0} and
    .aggregation_exit_code == 9
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null; then
    test_pass
else
    test_fail "aggregation failure was not preserved in report and return code"
fi

test_case "set -e does not bypass report writing after aggregation failure"
set_e_runner="$TEST_TMP_DIR/set-e-runner.sh"
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -eo pipefail'
    printf 'source %q\n' "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    printf 'source %q\n' "$PROJECT_ROOT/scripts/lib/parallel.sh"
    declare -f log render_agent_summary update_active_count spawn_agent_capture_pid is_provider_available octo_quota_is_dead
    printf '%s\n' 'aggregate_results() { return 9; }'
    printf 'AVAILABLE_AGENTS=%q\n' "$AVAILABLE_AGENTS"
    printf '%s\n' 'MAX_PARALLEL=1' 'SUPPORTS_DISABLE_CRON_ENV=false'
    printf 'WORKSPACE_DIR=%q\n' "$WORKSPACE_DIR"
    printf 'TEST_TMP_DIR=%q\n' "$TEST_TMP_DIR"
    printf 'ACTIVE_FILE=%q\n' "$ACTIVE_FILE"
    printf 'MAX_ACTIVE_FILE=%q\n' "$MAX_ACTIVE_FILE"
    printf 'COUNTER_LOCK=%q\n' "$COUNTER_LOCK"
    printf 'PID_FILE=%q\n' "$PID_FILE"
    printf 'CIRCUIT_CALLS_FILE=%q\n' "$CIRCUIT_CALLS_FILE"
    printf 'QUOTA_CALLS_FILE=%q\n' "$QUOTA_CALLS_FILE"
    printf 'CIRCUIT_PROVIDER=%q\n' "$CIRCUIT_PROVIDER"
    printf 'QUOTA_PROVIDER=%q\n' "$QUOTA_PROVIDER"
    printf 'OCTOPUS_PARALLEL_REPORT_FILE=%q\n' "$OCTOPUS_PARALLEL_REPORT_FILE"
    printf 'parallel_execute %q\n' "$TASKS_FILE"
} > "$set_e_runner"
chmod +x "$set_e_runner"

reset_run_state
printf '%s\n' '{"tasks":[{"id":"set-e","agent":"agy","prompt":"set-e"}]}' > "$TASKS_FILE"
if "$set_e_runner"; then
    set_e_rc=0
else
    set_e_rc=$?
fi
if [[ "$set_e_rc" -eq 9 ]] && jq -e '
    .status == "failed" and .aggregation_exit_code == 9 and .counts.completed == 1
  ' "$OCTOPUS_PARALLEL_REPORT_FILE" >/dev/null 2>&1; then
    test_pass
else
    test_fail "set -e returned $set_e_rc before writing the failed aggregation report"
fi

test_summary
;;
parallel-contract-cancellation)
# Cleanup must agree with durable execution state without cancelling native seats.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel contract cancellation"
source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
source "$PROJECT_ROOT/scripts/lib/run-contract.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$WORKSPACE_DIR/results"
mkdir -p "$RESULTS_DIR"
AVAILABLE_AGENTS=codex MAX_PARALLEL=1 SUPPORTS_DISABLE_CRON_ENV=false DRY_RUN=false
# jq 1.5 supports slurpfile, but rejects rawfile. Retain real filter execution.
jq() {
    local arg
    for arg in "$@"; do
        [[ "$arg" != --rawfile ]] || return 2
    done
    command jq "$@"
}
log() { :; }
aggregate_results() { :; }
render_agent_summary() { :; }
is_provider_available() { return 0; }
octo_quota_is_dead() { return 1; }

# Bash 3.2 has no BASHPID. Exercise that contract on newer shells too.
unset BASHPID

# Exercise real contract persistence; only provider dispatch is inert.
spawn_agent_capture_pid() {
    local seat="spawn-$3" output="$RESULTS_DIR/$1-$3.md"
    run_contract_transition "$seat" planned requested_provider=codex
    run_contract_transition "$seat" starting resolved_provider=codex resolved_model=fixture
    run_contract_transition "$seat" authenticated
    run_contract_transition "$seat" running "output_file=$output"
    case "$OCTOPUS_RUN_ID" in
        terminal) run_contract_transition "$seat" failed reason=original-failure ;;
        native)
            write_agent_status "$1" running 1 0 "Dispatched via Agent Teams" 0 "$output" researcher "$seat"
            return 1 ;;
        committed)
            # The worker commits its answer, then dies before its status row.
            printf '## Output\ncommitted answer\n## Status: SUCCESS\n' > "$output"
            octo_run_contract_finish_background "$seat" success "$output" "" "" 0 1 "" ;;
        recovery)
            # The worker is stopped mid-append, leaving a valid recovery marker.
            local ledger
            ledger="$(octo_run_contract_ledger_path)"
            cp "$ledger" "$ledger.rollback.fixture"
            printf 'true\t%s\n' "$ledger.rollback.fixture" > "$(octo_run_contract_recovery_path)"
            printf '{"seat_id":' >> "$ledger" ;;
    esac
    write_agent_status "$1" running 1 0 '' 0 "$output" researcher "$seat"
    if [[ "$OCTOPUS_RUN_ID" == signal ]]; then
        # Signal during PID handoff, after the durable running record exists.
        kill -TERM "$(sh -c 'printf "%s\n" "$PPID"')"
    fi
    (exit 74) &
    printf '%s\n' "$!"
}
printf '{"tasks":[{"id":"stopped","agent":"codex","prompt":"inert"}]}' > "$TEST_TMP_DIR/tasks.json"

for scenario in worker signal terminal native committed recovery; do
    test_case "$scenario cleanup preserves durable execution truth"
    export OCTOPUS_RUN_ID="$scenario"
    if (trap - EXIT; parallel_execute "$TEST_TMP_DIR/tasks.json") > "$TEST_TMP_DIR/$scenario.log" 2>&1; then rc=0; else rc=$?; fi
    # Read after a locked operation recovers any interrupted append.
    run_contract_snapshot >/dev/null 2>&1 || true
    transition="$(run_contract_latest_transition spawn-stopped)" || transition=unreadable
    status="$(jq -r '.agents[0].status' "$WORKSPACE_DIR/runs/$scenario/agents.json")"
    case "$scenario" in
        worker) expected=cancelled; expected_status=cancelled; expected_rc=1 ;;
        signal) expected=cancelled; expected_status=cancelled; expected_rc=143 ;;
        terminal) expected=failed; expected_status=failed; expected_rc=1 ;;
        native) expected=running; expected_status=running; expected_rc=1 ;;
        committed) expected=contributed; expected_status=ok; expected_rc=1 ;;
        recovery) expected=cancelled; expected_status=cancelled; expected_rc=1 ;;
    esac
    # Only a committed contribution remains an output offered to synthesis.
    offered="$(agent_status_output_files '' "$(jq -nc --arg file "$RESULTS_DIR/codex-stopped.md" \
        '[{id:"stopped",output_file:$file}]')")"
    expected_offered=""
    [[ "$scenario" != committed ]] || expected_offered="$RESULTS_DIR/codex-stopped.md"
    if [[ "$transition" == "$expected" && "$status" == "$expected_status" && "$rc" == "$expected_rc" &&
          "$offered" == "$expected_offered" ]]; then
        test_pass
    else
        test_fail "durable=$transition summary=$status exit=$rc offered=${offered:-none}; expected $expected/$expected_status/$expected_rc"
    fi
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
