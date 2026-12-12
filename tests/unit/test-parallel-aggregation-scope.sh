#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: parallel aggregation, summary, dry-run and routing handoff contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   parallel-aggregation-scope
#   parallel-result-summary
#   parallel-dry-run
#   fan-out-dry-run
#   auto-route-parallel-handoff

octo_groups=(parallel-aggregation-scope parallel-result-summary parallel-dry-run fan-out-dry-run auto-route-parallel-handoff)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
parallel-aggregation-scope)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel aggregation task scope"
source "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/error-tracking.sh"
source "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/agent-spec.sh"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace" OCTOPUS_RUN_ID=aggregation-scope
RESULTS_DIR="$WORKSPACE_DIR/results"
mkdir -p "$RESULTS_DIR"
current="$RESULTS_DIR/codex-t1.md"
old="$RESULTS_DIR/codex-old-t1.md"
printf '## Output\nCURRENT_IMPLEMENTATION\n## Status: SUCCESS\n' > "$current"
printf '## Output\nUNRELATED_EARLIER_IMPLEMENTATION\n## Status: SUCCESS\n' > "$old"
write_agent_status codex ok 10 10 '' 1 "$old"
write_agent_status codex ok 10 10 '' 1 "$current" researcher spawn-t1
tasks="$(jq -nc --arg file "$current" '[{id:"t1",output_file:$file}]')"
log() { :; }
guard_output() { :; }
rank_results_by_signals() { printf '%s\n%s\n' "$old" "$current"; }
score_result_file() { echo 80; }
DRY_RUN=false TIMEOUT=1 GREEN='' NC=''
for implementation in parallel heuristics; do
    source "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/parallel.sh"
    [[ "$implementation" == parallel ]] || source "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/heuristics.sh"
    _aggregate_pick_synth_agent() { :; }
    test_case "$implementation aggregation includes only exact current result paths"
    rm -f "$RESULTS_DIR"/aggregate-*.md
    aggregate_results '' '' "$tasks" > /dev/null
    content="$(cat "$RESULTS_DIR"/aggregate-*.md)"
    if [[ "$content" == *CURRENT_IMPLEMENTATION* && "$content" != *UNRELATED_EARLIER* ]]; then
        test_pass
    else
        test_fail "earlier same-provider task entered aggregation: $content"
    fi
    test_case "$implementation empty task scope cannot fall back to earlier outputs"
    rm -f "$RESULTS_DIR"/aggregate-*.md
    aggregate_results '' '' '[]' > /dev/null
    content="$(cat "$RESULTS_DIR"/aggregate-*.md)"
    if [[ "$content" == *'Total Results: 0'* && "$content" != *IMPLEMENTATION* ]]; then
        test_pass
    else
        test_fail "empty current task list included stale results: $content"
    fi
    test_case "$implementation aggregates a scope larger than the per-argument OS limit"
    large_tasks=$(jq -nc --arg file "$current" \
        '[range(0; 3500) | {id:("t" + tostring),output_file:$file}]')
    rm -f "$RESULTS_DIR"/aggregate-*.md
    aggregate_results '' '' "$large_tasks" > "$TEST_TMP_DIR/large-scope.log" 2>&1 && rc=0 || rc=$?
    content="$(cat "$RESULTS_DIR"/aggregate-*.md)"
    if [[ "$rc" == 0 && "$content" == *CURRENT_IMPLEMENTATION* && "$content" != *UNRELATED_EARLIER* ]]; then
        test_pass
    else
        test_fail "large task scope lost current results, exit=$rc"
    fi
    test_case "$implementation reports invalid task scope instead of silently dropping results"
    if (
        log() { printf '%s: %s\n' "$1" "$2" >&2; }
        aggregate_results '' '' '['
    ) > "$TEST_TMP_DIR/invalid-scope.log" 2>&1; then rc=0; else rc=$?; fi
    if [[ "$rc" -gt 1 ]] && grep -q 'Cannot read aggregation task scope' "$TEST_TMP_DIR/invalid-scope.log"; then
        test_pass
    else
        test_fail "invalid scope was silently accepted, exit=$rc"
    fi
    for scope_results in present empty; do
        for invalid_scope in '[' 'null []' '{} []' '{}' '[{}]'; do
            test_case "$implementation rejects $invalid_scope before selecting $scope_results results"
            if (
                RESULTS_DIR="$TEST_TMP_DIR/scope-validation-$implementation-$scope_results"
                mkdir -p "$RESULTS_DIR"
                rank_results_by_signals() { :; }
                if [[ "$scope_results" == present ]]; then
                    cp "$current" "$RESULTS_DIR/current.md"
                fi
                log() { printf '%s: %s\n' "$1" "$2" >&2; }
                aggregate_results '' '' "$invalid_scope"
            ) > "$TEST_TMP_DIR/scope-validation.log" 2>&1; then rc=0; else rc=$?; fi
            if [[ "$rc" -gt 1 ]] &&
               grep -q 'Cannot read aggregation task scope' "$TEST_TMP_DIR/scope-validation.log" &&
               [[ -z "$(find "$TEST_TMP_DIR/scope-validation-$implementation-$scope_results" -name 'aggregate-*.md' -print)" ]]; then
                test_pass
            else
                test_fail "invalid scope reached aggregation with $scope_results results, exit=$rc"
            fi
        done
    done
done

test_case "parallel executor passes attempted task identities even when spawning fails"
source "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/parallel.sh"
AVAILABLE_AGENTS=codex SUPPORTS_DISABLE_CRON_ENV=false MAX_PARALLEL=1
spawn_agent_capture_pid() { return 1; }
aggregate_results() { printf '%s' "${3:-null}" > "$TEST_TMP_DIR/aggregation-tasks.json"; }
printf '{"tasks":[{"id":"t1","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 ]] && jq -e --arg file "$current" \
    '. == [{id:"t1",output_file:$file}]' "$TEST_TMP_DIR/aggregation-tasks.json" > /dev/null; then
    test_pass
else
    test_fail "executor lost attempted task scope, exit=$rc"
fi
test_case "a failed repeated spawn cannot retain an earlier output at the same path"
if [[ ! -e "$current" ]]; then
    test_pass
else
    test_fail "failed spawn retained a previous answer at its current task path"
fi
test_case "legacy Opus fast alias uses the normalized dispatch result path"
AVAILABLE_AGENTS=claude-opus-fast
printf '{"tasks":[{"id":"t2","agent":"claude-opus-fast","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-alias.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 ]] && jq -e --arg file "$RESULTS_DIR/claude-opus-t2.md" \
    '.[0].output_file == $file' "$TEST_TMP_DIR/aggregation-tasks.json" > /dev/null; then
    test_pass
else
    test_fail "aggregation expected a different path than the normalized dispatcher"
fi
test_case "dry-run preserves previous outputs"
AVAILABLE_AGENTS=codex DRY_RUN=true
spawn_agent() { :; }
printf 'preserve previous answer\n' > "$current"
printf '{"tasks":[{"id":"t1","agent":"codex","prompt":"preview"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-preview.log" 2>&1
if [[ "$(cat "$current")" == 'preserve previous answer' ]]; then
    test_pass
else
    test_fail "preview removed an existing result"
fi
test_case "failure to remove an old output fails closed before dispatch"
DRY_RUN=false
mkdir "$RESULTS_DIR/codex-blocked.md"
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/unsafe-spawn"; return 1; }
printf '{"tasks":[{"id":"blocked","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-blocked.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 && ! -e "$TEST_TMP_DIR/unsafe-spawn" ]] && \
    jq -e '. == [{id:"blocked",output_file:""}]' "$TEST_TMP_DIR/aggregation-tasks.json" > /dev/null && \
    jq -e '.agents | any(.reason == "stale-output-removal" and .seat_id == "spawn-blocked" and .output_file == "")' \
        "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "undeletable prior output remained in dispatch or aggregation"
fi
test_case "distinct tasks cannot delete or overwrite a completed task's result"
if (
    trap - EXIT
    AVAILABLE_AGENTS='codex codex-standard claude claude-opus-fast agy'
    for pair in 'codex standard-build codex-standard build' 'claude opus-build claude-opus-fast build'; do
        read -r first_agent first_id second_agent second_id <<< "$pair"
        export OCTOPUS_RUN_ID="collision-terminal-$first_agent"
        saved="$RESULTS_DIR/agy-$second_id.md"
        printf 'earlier completed answer\n' > "$saved"
        write_agent_status agy ok 1 10 '' 0 "$saved" researcher "spawn-$second_id"
        collision_file="$RESULTS_DIR/$first_agent-$first_id.md"
        rm -f "$TEST_TMP_DIR/colliding-spawn"
        spawn_agent_capture_pid() {
            if [[ "$3" == "$first_id" ]]; then
                printf 'completed first task\n' > "$collision_file"
                mkdir -p "$WORKSPACE_DIR/.octo/agents"
                printf '0\n' > "$WORKSPACE_DIR/.octo/agents/$3.done"
                printf '99999999\n'
            else
                touch "$TEST_TMP_DIR/colliding-spawn"
                return 1
            fi
        }
        jq -n --arg a "$first_agent" --arg i "$first_id" \
            --arg b "$second_agent" --arg j "$second_id" \
            '{tasks:[{id:$i,agent:$a,prompt:"first"},{id:$j,agent:$b,prompt:"second"}]}' \
            > "$TEST_TMP_DIR/tasks.json"
        parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-collision.log" 2>&1 && rc=0 || rc=$?
        [[ "$rc" == 0 && ! -e "$TEST_TMP_DIR/colliding-spawn" ]] || exit 1
        [[ "$(cat "$collision_file")" == 'completed first task' ]] || exit 1
        jq -e '.status == "degraded" and .counts.completed == 1 and .counts.failed == 1 and
            .results[1].reason == "output-path-collision"' \
            "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null || exit 1
        jq -e --arg file "$saved" --arg seat "spawn-$second_id" \
            '.agents | any(.seat_id == $seat and .agent == "agy" and .status == "ok" and .output_file == $file)' \
            "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null || exit 1
        agent_status_output_files | grep -Fx -- "$saved" >/dev/null || exit 1
        jq -e 'length == 2' "$TEST_TMP_DIR/aggregation-tasks.json" >/dev/null || exit 1
    done
); then
    test_pass
else
    test_fail "colliding task dispatched, removed completed output, or entered aggregation"
fi

for owner in claim legacy-ledger; do
    test_case "a $owner owner keeps its output when another invocation reuses the task"
    export OCTOPUS_RUN_ID="ownership-$owner"
    owned="$RESULTS_DIR/codex-owned.md"
    printf 'active partial output\n' > "$owned"
    rm -f "$TEST_TMP_DIR/unsafe-spawn"
    mkdir -p "$WORKSPACE_DIR/.octo/agents"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/owned.done"
    if [[ "$owner" == claim ]]; then
        mkdir "$RESULTS_DIR/.codex-owned.claim"
    else
        write_agent_status codex running 1 0 '' 0 "$owned" researcher spawn-owned
    fi
    printf '{"tasks":[{"id":"owned","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
    AVAILABLE_AGENTS=codex
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-owned.log" 2>&1 && rc=0 || rc=$?
    if [[ "$rc" == 1 && ! -e "$TEST_TMP_DIR/unsafe-spawn" && "$(cat "$owned")" == 'active partial output' ]] &&
       jq -e '.results[0].reason == "output-path-owned"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null; then
        test_pass
    else test_fail "another invocation deleted or dispatched into an owned output"; fi
    test_case "a rejected $owner contender preserves the owner's completion marker"
    if [[ -f "$WORKSPACE_DIR/.octo/agents/owned.done" ]] && \
       [[ "$(cat "$WORKSPACE_DIR/.octo/agents/owned.done")" == 0 ]]; then
        test_pass
    else
        test_fail "rejected contender removed a completed owner's marker"
    fi
    [[ "$owner" != claim ]] || rmdir "$RESULTS_DIR/.codex-owned.claim"
done

test_case "a claim stays owned while a process its exited owner started is alive"
export OCTOPUS_RUN_ID=ownership-orphan
orphan_output="$RESULTS_DIR/codex-orphan.md"
orphan_claim="$RESULTS_DIR/.codex-orphan.claim"
orphan_lock="$RESULTS_DIR/.parallel-owner.orphan"
printf 'orphaned partial output\n' > "$orphan_output"
write_agent_status codex running 1 0 '' 0 "$orphan_output" researcher spawn-orphan
python3 "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/helpers/output-claim.py" acquire \
    "$orphan_claim" "$orphan_lock" spawn-orphan "$orphan_output" "$OCTOPUS_RUN_ID" "$WORKSPACE_DIR"
(
    exec 7>"$orphan_lock"
    python3 "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/helpers/output-claim.py" hold 7 </dev/null || exit 1
    : > "$TEST_TMP_DIR/orphan-ready"
    exec sleep 60
) &
orphan_holder=$!
for _ in $(seq 1 50); do [[ -e "$TEST_TMP_DIR/orphan-ready" ]] && break; sleep 0.1; done
rm -f "$TEST_TMP_DIR/orphan-spawn"
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/orphan-spawn"; return 1; }
printf '{"tasks":[{"id":"orphan","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-orphan.log" 2>&1 && rc=0 || rc=$?
if [[ -e "$TEST_TMP_DIR/orphan-ready" && "$rc" == 1 && ! -e "$TEST_TMP_DIR/orphan-spawn" ]] &&
   [[ "$(cat "$orphan_output")" == 'orphaned partial output' ]] &&
   jq -e '.results[0].reason == "output-path-owned"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null; then
    test_pass
else
    test_fail "a claim was taken while its owner's descendant still held the owner lock, exit=$rc"
fi

test_case "a claim is reclaimed and its seat cancelled once every owner process has exited"
kill "$orphan_holder" 2>/dev/null || true
wait "$orphan_holder" 2>/dev/null || true
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-reclaim.log" 2>&1 && rc=0 || rc=$?
leftover_locks="$(find "$RESULTS_DIR" -maxdepth 1 -name '.parallel-owner.*' ! -name '.parallel-owner.orphan' | wc -l | tr -d ' ')"
if [[ "$rc" == 1 && -e "$TEST_TMP_DIR/orphan-spawn" && ! -e "$orphan_output" && ! -e "$orphan_claim" ]] &&
   [[ "$leftover_locks" == 0 ]] &&
   jq -e '.results[0].reason == "failed-spawn"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null &&
   jq -e '.agents | any(.seat_id == "spawn-orphan" and .status == "cancelled" and
       .output_file == "'"$orphan_output"'")' "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "stale claim was not reclaimed, its seat stayed running, or claim state leaked, exit=$rc locks=$leftover_locks"
fi

test_case "a descriptor 7 opened by the caller survives the executor"
caller_fd_file="$TEST_TMP_DIR/caller-fd7.log"
if (
    trap - EXIT
    exec 7>"$caller_fd_file"
    printf '{"tasks":[{"id":"caller-fd","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-caller-fd.log" 2>&1 || true
    printf 'caller still owns fd 7\n' >&7
) && [[ "$(cat "$caller_fd_file")" == 'caller still owns fd 7' ]]; then
    test_pass
else
    test_fail "the executor replaced or closed the caller's descriptor 7"
fi

# Publish the claim of an exited owner that dispatched the last seat, after
# reclaiming in turn from exited owners of each earlier seat.
_stale_claim() {
    local claim="$RESULTS_DIR/$1" output="$2" seat stale_lock
    shift 2
    for seat in "$@"; do
        stale_lock="$RESULTS_DIR/.parallel-owner.stale-$seat"
        : > "$stale_lock"
        python3 "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/helpers/output-claim.py" acquire \
            "$claim" "$stale_lock" "$seat" "$output" "$OCTOPUS_RUN_ID" "$WORKSPACE_DIR" >/dev/null || true
    done
}

test_case "a reclaim cancels the exited owner's seat when another task ID shares its output"
export OCTOPUS_RUN_ID=alias-reclaim
alias_output="$RESULTS_DIR/codex-standard-build.md"
rm -f "$TEST_TMP_DIR/alias-spawn" "$alias_output"
write_agent_status codex running 1 0 '' 0 "$alias_output" researcher spawn-standard-build
_stale_claim .codex-standard-build.claim "$alias_output" spawn-standard-build
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/alias-spawn"; return 1; }
printf '{"tasks":[{"id":"build","agent":"codex-standard","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
AVAILABLE_AGENTS='codex codex-standard'
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-alias.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 && -e "$TEST_TMP_DIR/alias-spawn" && ! -e "$RESULTS_DIR/.codex-standard-build.claim" ]] &&
   jq -e '.results[0].reason == "failed-spawn"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null &&
   jq -e --arg file "$alias_output" '.agents | any(.seat_id == "spawn-standard-build" and
       .status == "cancelled" and .output_file == $file)' \
       "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "the exited owner's seat for a shared output stayed running, exit=$rc"
fi

test_case "a reclaim cancels stale seats inherited by an owner that was killed before reconciling"
export OCTOPUS_RUN_ID=inherited-reclaim
inherited_output="$RESULTS_DIR/codex-carry.md"
rm -f "$TEST_TMP_DIR/carry-spawn"
write_agent_status codex running 1 0 '' 0 "$inherited_output" researcher spawn-original
_stale_claim .codex-carry.claim "$inherited_output" spawn-original spawn-killed-reclaimer
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/carry-spawn"; return 1; }
printf '{"tasks":[{"id":"carry","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
AVAILABLE_AGENTS=codex
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-carry.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 && -e "$TEST_TMP_DIR/carry-spawn" ]] &&
   jq -e '.agents | any(.seat_id == "spawn-original" and .status == "cancelled")' \
       "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "an inherited stale seat stayed running after reclaim, exit=$rc"
fi

test_case "TERM between reclaim and seat reconciliation still cancels the stale seat"
export OCTOPUS_RUN_ID=interrupted-reclaim
termed_output="$RESULTS_DIR/codex-termed.md"
write_agent_status codex running 1 0 '' 0 "$termed_output" researcher spawn-old-termed
_stale_claim .codex-termed.claim "$termed_output" spawn-old-termed
printf '{"tasks":[{"id":"termed","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
(
    trap - EXIT
    log() {
        [[ "${2:-}" != Reclaimed* ]] || kill -TERM "$(sh -c 'printf "%s" "$PPID"')"
    }
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-termed.log" 2>&1
) && rc=0 || rc=$?
if [[ "$rc" == 143 && ! -e "$RESULTS_DIR/.codex-termed.claim" ]] &&
   jq -e '.agents | any(.seat_id == "spawn-old-termed" and .status == "cancelled")' \
       "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "an interrupted reclaim left the stale seat running or kept its claim, exit=$rc"
fi

# Leave the claim a real executor published when SIGKILL ends it right after
# its worker recorded a running seat, as an abandoned owner leaves it.
_killed_owner() {
    local run="$1" directory="$2" results="$3" agent="$4" task="$5"
    {
        (
            trap - EXIT
            cd "$directory"
            export OCTOPUS_RUN_ID="$run"
            RESULTS_DIR="$results" AVAILABLE_AGENTS="$agent"
            spawn_agent_capture_pid() {
                write_agent_status "$1" running 1 0 '' 0 "$RESULTS_DIR/$1-$3.md" researcher "spawn-$3"
                kill -KILL "$(sh -c 'printf "%s\n" "$PPID"')"
            }
            jq -n --arg id "$task" --arg agent "$agent" '{tasks:[{id:$id,agent:$agent,prompt:"inert"}]}' \
                > "$TEST_TMP_DIR/killed-owner.json"
            parallel_execute "$TEST_TMP_DIR/killed-owner.json"
        )
    } >/dev/null 2>&1 || true
}

test_case "a reclaim cancels the exited owner's seat under the result path spelling it recorded"
export OCTOPUS_RUN_ID=spelling-reclaim
mkdir -p "$TEST_TMP_DIR/spelling-results"
rm -f "$TEST_TMP_DIR/spelling-spawn"
_killed_owner spelling-reclaim "$TEST_TMP_DIR" spelling-results codex standard-build
spawn_agent_capture_pid() { printf '%s\n' "$3" >> "$TEST_TMP_DIR/spelling-spawn"; return 1; }
AVAILABLE_AGENTS='codex codex-standard'
printf '{"tasks":[{"id":"build","agent":"codex-standard","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
(trap - EXIT; RESULTS_DIR="$TEST_TMP_DIR/spelling-results"; parallel_execute "$TEST_TMP_DIR/tasks.json") \
    > "$TEST_TMP_DIR/parallel-spelling.log" 2>&1 || true
printf '{"tasks":[{"id":"standard-build","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
(trap - EXIT; cd "$TEST_TMP_DIR" && RESULTS_DIR=spelling-results && parallel_execute "$TEST_TMP_DIR/tasks.json") \
    > "$TEST_TMP_DIR/parallel-spelling-retry.log" 2>&1 || true
if [[ "$(cat "$TEST_TMP_DIR/spelling-spawn" 2>/dev/null)" == $'build\nstandard-build' ]] &&
   jq -e '.agents | any(.seat_id == "spawn-standard-build" and .status == "cancelled" and
       .output_file == "spelling-results/codex-standard-build.md")' \
       "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else
    test_fail "a different spelling of the results directory left the exited owner's seat running"
fi

test_case "a reclaim leaves another run's live seat on the same result path alone"
crossrun_output="$RESULTS_DIR/codex-crossrun.md"
rm -f "$TEST_TMP_DIR/crossrun-spawn"
_killed_owner crossrun-exited "$TEST_TMP_DIR" "$RESULTS_DIR" codex crossrun
export OCTOPUS_RUN_ID=crossrun-live
run_contract_transition spawn-crossrun planned requested_provider=codex
run_contract_transition spawn-crossrun starting resolved_provider=codex resolved_model=fixture
run_contract_transition spawn-crossrun authenticated
run_contract_transition spawn-crossrun running "output_file=$crossrun_output"
write_agent_status codex running 1 0 '' 0 "$crossrun_output" researcher spawn-crossrun
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/crossrun-spawn"; return 1; }
AVAILABLE_AGENTS=codex
printf '{"tasks":[{"id":"crossrun","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-crossrun.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 && ! -e "$TEST_TMP_DIR/crossrun-spawn" ]] &&
   [[ "$(run_contract_latest_transition spawn-crossrun)" == running ]] &&
   jq -e '.results[0].reason == "output-path-owned"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null &&
   jq -e '.agents | any(.seat_id == "spawn-crossrun" and .status == "running")' \
       "$WORKSPACE_DIR/runs/crossrun-live/agents.json" >/dev/null &&
   jq -e '.agents | any(.seat_id == "spawn-crossrun" and .status == "cancelled")' \
       "$WORKSPACE_DIR/runs/crossrun-exited/agents.json" >/dev/null; then
    test_pass
else
    test_fail "reclaiming another run's claim finalized the current run's live seat, exit=$rc"
fi

test_case "an abnormal controller exit stops live workers before releasing their claims"
export OCTOPUS_RUN_ID=abnormal-exit
rm -f "$TEST_TMP_DIR/exit-worker.pid"
printf '{"tasks":[{"id":"exit-worker","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
(
    trap - EXIT
    log() { [[ "${2:-}" != Progress:* ]] || exit 3; }
    spawn_agent_capture_pid() {
        sleep 30 &
        printf '%s\n' "$!" > "$TEST_TMP_DIR/exit-worker.pid"
        printf '%s\n' "$!"
    }
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-exit.log" 2>&1
) && rc=0 || rc=$?
exit_worker="$(cat "$TEST_TMP_DIR/exit-worker.pid" 2>/dev/null || true)"
worker_alive=false
[[ -n "$exit_worker" ]] && kill -0 "$exit_worker" 2>/dev/null && worker_alive=true
if [[ "$rc" == 3 && -n "$exit_worker" && "$worker_alive" == false && ! -e "$RESULTS_DIR/.codex-exit-worker.claim" ]]; then
    test_pass
else
    test_fail "abnormal exit released a claim while its worker ran, exit=$rc worker_alive=$worker_alive"
fi
[[ "$worker_alive" == false ]] || kill "$exit_worker" 2>/dev/null || true

test_case "an admitted retry clears its old marker before dispatch"
mkdir -p "$WORKSPACE_DIR/.octo/agents"
printf '0\n' > "$WORKSPACE_DIR/.octo/agents/retry.done"
spawn_agent_capture_pid() {
    [[ ! -e "$WORKSPACE_DIR/.octo/agents/retry.done" ]] && touch "$TEST_TMP_DIR/retry-cleared"
    return 1
}
printf '{"tasks":[{"id":"retry","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/parallel-retry.log" 2>&1 && rc=0 || rc=$?
if [[ "$rc" == 1 && -f "$TEST_TMP_DIR/retry-cleared" ]]; then test_pass
else test_fail "retry dispatched with its previous completion marker"; fi

for checkpoint in before-record after-record; do
    test_case "SIGKILL $checkpoint cannot publish an ownerless output claim"
    if python3 - "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}/scripts/helpers/output-claim.py" "$TEST_TMP_DIR" "$checkpoint" <<'PY'
import pathlib
import signal
import subprocess
import sys

helper, root, checkpoint = sys.argv[1:]
root = pathlib.Path(root)
claim = root / (".interrupted-" + checkpoint + ".claim")
owner = root / (".parallel-owner." + checkpoint)
owner.touch()
code = """
import importlib.util, os, signal, sys
spec = importlib.util.spec_from_file_location('claim', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
original = module.record_owner
def interrupted(*args):
    if sys.argv[4] == 'after-record':
        original(*args)
    os.kill(os.getpid(), signal.SIGKILL)
module.record_owner = interrupted
module.acquire(sys.argv[2], sys.argv[3])
"""
killed = subprocess.run([sys.executable, "-c", code, helper, str(claim), str(owner), checkpoint], timeout=5)
assert killed.returncode == -signal.SIGKILL, killed.returncode
assert not claim.exists(), "interrupted preparation published a claim"
retry = subprocess.run([sys.executable, helper, "acquire", str(claim), str(owner)], timeout=5)
assert retry.returncode == 0, retry.returncode
assert (claim / "owner").read_text().strip() == str(owner)
PY
    then test_pass
    else test_fail "interrupted claim preparation blocked a retry"; fi
done

for concurrency in 1 2; do
    test_case "failed worker clears its running seat at concurrency $concurrency"
    export OCTOPUS_RUN_ID="worker-exit-$concurrency"
    MAX_PARALLEL=$concurrency AVAILABLE_AGENTS='codex claude-opus-fast'
    spawn_agent_capture_pid() {
        local slug="$1"
        [[ "$slug" != claude-opus-fast ]] || slug=claude-opus
        write_agent_status "$1" running 1 0 '' 0 "$RESULTS_DIR/$slug-$3.md" researcher "spawn-$3"
        (exit 74) &
        printf '%s\n' "$!"
    }
    printf '{"tasks":[{"id":"exit-a","agent":"codex","prompt":"first"},{"id":"exit-b","agent":"claude-opus-fast","prompt":"second"}]}' > "$TEST_TMP_DIR/tasks.json"
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/worker-exit-$concurrency.log" 2>&1 && rc=0 || rc=$?
    if [[ "$rc" == 1 ]] && jq -e '.agents | length == 2 and all(.status == "cancelled" and .role == "researcher")' \
        "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
        test_pass
    else test_fail "dead worker left a running seat at concurrency $concurrency"; fi

    test_case "failed workers can retry in the same run at concurrency $concurrency"
    rm -f "$TEST_TMP_DIR/worker-retry"
    spawn_agent_capture_pid() { printf '%s\n' "$3" >> "$TEST_TMP_DIR/worker-retry"; return 1; }
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/worker-retry-$concurrency.log" 2>&1 || true
    if [[ -f "$TEST_TMP_DIR/worker-retry" && "$(wc -l < "$TEST_TMP_DIR/worker-retry")" -eq 2 ]]; then
        test_pass
    else test_fail "dead workers blocked same-run retries"; fi
done

for path_form in absolute relative dotted; do
test_case "TERM after $path_form claim publication cannot strand an unregistered claim"
if (
    trap - EXIT
    export OCTOPUS_RUN_ID="claim-publication-$path_form"
    if [[ "$path_form" != absolute ]]; then
        cd "$TEST_TMP_DIR"
        RESULTS_DIR=relative-results
        mkdir -p "$RESULTS_DIR"
        if [[ "$path_form" == dotted ]]; then RESULTS_DIR=relative-results/../relative-results; fi
    fi
    rm -f "$TEST_TMP_DIR/interrupted-spawn" "$TEST_TMP_DIR/publication-retry"
claim_python="$TEST_TMP_DIR/claim-python"
cat > "$claim_python" <<'SHIM'
#!/usr/bin/env python3
import os
import runpy
import signal
import sys
if len(sys.argv) > 2 and sys.argv[2] == "acquire":
    original = os.rename
    def interrupt_after_publish(*args):
        original(*args)
        os.kill(os.getppid(), signal.SIGTERM)
    os.rename = interrupt_after_publish
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
SHIM
chmod +x "$claim_python"
export claim_python
printf '{"tasks":[{"id":"publish-interrupt","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
if (
    trap - EXIT
    trap 'exit 143' TERM
    octopus_pid_python_resolve() { printf '%s\n' "$claim_python"; }
    spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/interrupted-spawn"; return 1; }
    parallel_execute "$TEST_TMP_DIR/tasks.json" >/dev/null 2>&1
); then rc=0; else rc=$?; fi
spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/publication-retry"; return 1; }
AVAILABLE_AGENTS=codex
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/publication-retry.log" 2>&1 || true
[[ "$rc" == 143 && ! -e "$TEST_TMP_DIR/interrupted-spawn" && -e "$TEST_TMP_DIR/publication-retry" ]] &&
   [[ ! -e "$RESULTS_DIR/.codex-publish-interrupt.claim" ]]
); then test_pass
else test_fail "interrupted publication blocked retry for $path_form results"; fi
done

for damaged_ledger in truncated trailing; do
    test_case "a $damaged_ledger ownership ledger preserves output and blocks dispatch"
    export OCTOPUS_RUN_ID="ownership-damaged-$damaged_ledger"
    ledger="$(octo_run_dir)/agents.jsonl"
    mkdir -p "$(dirname "$ledger")" "$WORKSPACE_DIR/.octo/agents"
    owned="$RESULTS_DIR/codex-damaged.md"
    printf 'active partial output\n' > "$owned"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/damaged.done"
    if [[ "$damaged_ledger" == trailing ]]; then
        write_agent_status codex running 1 0 '' 0 "$owned" researcher spawn-damaged
    fi
    printf '{"agent":' >> "$ledger"
    rm -f "$TEST_TMP_DIR/damaged-spawn"
    spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/damaged-spawn"; return 1; }
    printf '{"tasks":[{"id":"damaged","agent":"codex","prompt":"implement"}]}' > "$TEST_TMP_DIR/tasks.json"
    AVAILABLE_AGENTS=codex
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/damaged-$damaged_ledger.log" 2>&1 && rc=0 || rc=$?
    if [[ "$rc" == 1 && ! -e "$TEST_TMP_DIR/damaged-spawn" && "$(cat "$owned")" == 'active partial output' ]] &&
       [[ "$(cat "$WORKSPACE_DIR/.octo/agents/damaged.done")" == 0 ]] &&
       jq -e '.results[0].reason == "output-path-owned"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null; then
        test_pass
    else test_fail "damaged ownership ledger permitted dispatch or removed active artifacts"; fi
done

test_case "a valid terminal ownership ledger permits a new dispatch"
export OCTOPUS_RUN_ID=ownership-terminal
write_agent_status codex failed 1 0 '' 0 "$RESULTS_DIR/codex-damaged.md" researcher spawn-damaged
rm -f "$TEST_TMP_DIR/damaged-spawn"
parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/terminal-ledger.log" 2>&1 || true
if [[ -e "$TEST_TMP_DIR/damaged-spawn" ]]; then
    test_pass
else test_fail "valid terminal ownership was rejected"; fi

test_case "a spawn that records running then fails cancels only its own seat and permits retry"
export OCTOPUS_RUN_ID=spawn-admission-failure
write_agent_status codex running 1 0 '' 0 "$RESULTS_DIR/codex-other.md" researcher spawn-other
spawn_agent_capture_pid() {
    write_agent_status "$1" running 1 0 '' 0 "$RESULTS_DIR/$1-$3.md" researcher "spawn-$3"
    printf '%s\n' "$3" >> "$TEST_TMP_DIR/spawn-attempts"
    return 74
}
printf '{"tasks":[{"id":"admission-failed","agent":"codex","prompt":"inert"}]}' > "$TEST_TMP_DIR/tasks.json"
for _ in 1 2; do
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/admission-failure.log" 2>&1 || true
done
if [[ -f "$TEST_TMP_DIR/spawn-attempts" && "$(wc -l < "$TEST_TMP_DIR/spawn-attempts")" -eq 2 ]] &&
   jq -e '.agents | any(.seat_id == "spawn-admission-failed" and .status == "cancelled") and
       any(.seat_id == "spawn-other" and .status == "running")' \
       "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
    test_pass
else test_fail "failed admission left its seat running or cancelled an unrelated seat"; fi

test_case "fallback and Python claim publication cannot admit two owners"
if OCTO_PROJECT_ROOT="$PROJECT_ROOT" python3 -I - <<'OCTO_INLINE_PY'
#!/usr/bin/env python3
"""Exercise both claim publication interleavings with the actual executor."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(os.environ["OCTO_PROJECT_ROOT"]).resolve()
SPEC = importlib.util.spec_from_file_location("claims", ROOT / "scripts/helpers/output-claim.py")
claims = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(claims)

RUNNER = r'''
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
log() { :; }
aggregate_results() { :; }
mkdir() {
    command mkdir "$@" || return
    if [[ "$PAUSE_FALLBACK" == 1 && "${!#}" == "$RESULTS_DIR/.codex-race.claim" ]]; then
        : > "$READY"
        while [[ ! -e "$RESUME" ]]; do sleep 0.01; done
    fi
}
spawn_agent_capture_pid() {
    printf 'active fallback answer\n' > "$RESULTS_DIR/codex-race.md"
    : > "$DISPATCHED"
    : > "$READY"
    sleep 30 >/dev/null 2>&1 &
    printf '%s\n' "$!"
}
AVAILABLE_AGENTS=codex MAX_PARALLEL=1 SUPPORTS_DISABLE_CRON_ENV=false DRY_RUN=false
TIMEOUT=1 GREEN='' NC=''
exec 7>"$WORKSPACE_DIR/caller-fd"
parallel_execute "$TASKS"
'''


class StaleClaimRetirement(unittest.TestCase):
    """Retiring an exited owner's claim must preserve future retry admission."""

    def stale_claim(self, root):
        """Publish a claim whose owner has exited after dispatching spawn-old."""
        claim, output = root / ".answer.claim", root / "answer.md"
        old_owner = root / ".parallel-owner.old"
        old_owner.touch()
        self.assertEqual(claims.acquire(str(claim), str(old_owner), "spawn-old", str(output)),
                         claims.ACQUIRED)
        return claim, output

    def reclaim_by_retry(self, root, claim, output):
        """Reclaim with the real helper and return the exited seats it reports."""
        retry_owner = root / ".parallel-owner.retry"
        retry_owner.touch()
        retry = subprocess.run(["python3", str(ROOT / "scripts/helpers/output-claim.py"), "acquire",
                                str(claim), str(retry_owner), "spawn-retry", str(output)],
                               capture_output=True, text=True, timeout=5)
        self.assertEqual(retry.returncode, claims.RECLAIMED, retry.stderr)
        return retry.stdout

    def test_killed_reclamation_preserves_stale_seat_provenance(self):
        """A crash at any reclamation step still lets the next owner cancel spawn-old."""
        code = r'''
import importlib.util, os, signal, sys
spec = importlib.util.spec_from_file_location("claims", sys.argv[1])
claims = importlib.util.module_from_spec(spec)
spec.loader.exec_module(claims)
operation, timing = sys.argv[5], sys.argv[6]
original = getattr(os, operation)
def interrupt(*args, **kwargs):
    if timing == "before":
        os.kill(os.getpid(), signal.SIGKILL)
    result = original(*args, **kwargs)
    os.kill(os.getpid(), signal.SIGKILL)
    return result
setattr(claims.os, operation, interrupt)
claims.acquire(sys.argv[2], sys.argv[3], "spawn-new", sys.argv[4])
'''
        for operation in ("rename", "rmdir"):
            for timing in ("before", "after"):
                with self.subTest(operation=operation, timing=timing), \
                        tempfile.TemporaryDirectory(prefix="claim-retirement-") as directory:
                    root = Path(directory)
                    claim, output = self.stale_claim(root)
                    new_owner = root / ".parallel-owner.new"
                    new_owner.touch()
                    interrupted = subprocess.run(["python3", "-c", code, str(ROOT / "scripts/helpers/output-claim.py"),
                                                  str(claim), str(new_owner), str(output), operation, timing],
                                                 timeout=5)
                    self.assertEqual(interrupted.returncode, -signal.SIGKILL)
                    self.assertIn("spawn-old", self.reclaim_by_retry(root, claim, output))

    def test_failed_publication_preserves_owner_and_retry(self):
        """A failed publication rename leaves the old record available for retry."""
        with tempfile.TemporaryDirectory(prefix="claim-removal-") as directory:
            root = Path(directory)
            claim, output = self.stale_claim(root)
            old_record = (claim / "owner").read_text()
            new_owner = root / ".parallel-owner.new"
            new_owner.touch()
            with patch.object(claims.os, "rename", side_effect=OSError("injected publication failure")) as publish:
                self.assertEqual(claims.acquire(str(claim), str(new_owner), "spawn-new", str(output)),
                                 claims.OWNED)
                publish.assert_called_once()
                self.assertEqual((claim / "owner").read_text(), old_record)
            self.assertIn("spawn-old", self.reclaim_by_retry(root, claim, output))

    def test_cleanup_error_after_publication_keeps_reclaimed_claim(self):
        """Failing to remove reclamation scratch state does not unpublish the claim."""
        with tempfile.TemporaryDirectory(prefix="claim-cleanup-") as directory:
            root = Path(directory)
            claim, output = self.stale_claim(root)
            new_owner = root / ".parallel-owner.new"
            new_owner.touch()
            reported = io.StringIO()
            with patch.object(claims.os, "rmdir", side_effect=OSError("injected cleanup failure")), \
                    contextlib.redirect_stdout(reported):
                self.assertEqual(claims.acquire(str(claim), str(new_owner), "spawn-new", str(output)),
                                 claims.RECLAIMED)
            self.assertIn("spawn-old", reported.getvalue())
            self.assertEqual((claim / "owner").read_text().splitlines()[0], str(new_owner))
            self.assertIn("spawn-old", self.reclaim_by_retry(root, claim, output))


class ClaimRaces(unittest.TestCase):
    """Interleave Python publication with the actual executor's shell fallback."""

    def exercise(self, pause_fallback):
        """Pause before or after fallback publication and verify the sole owner."""
        with tempfile.TemporaryDirectory(prefix="claim-race-") as directory:
            root = Path(directory)
            workspace, results = root / "workspace", root / "results"
            workspace.mkdir()
            results.mkdir()
            claim = results / ".codex-race.claim"
            owner = results / ".parallel-owner.publisher"
            owner.touch()
            output = results / "codex-race.md"
            output.write_text("saved answer\n")
            tasks = root / "tasks.json"
            tasks.write_text(json.dumps({"tasks": [{"id": "race", "agent": "codex", "prompt": "inert"}]}))
            ready, resume, dispatched = (root / name for name in ("ready", "resume", "dispatched"))
            env = dict(os.environ, PROJECT_ROOT=str(ROOT), WORKSPACE_DIR=str(workspace),
                       RESULTS_DIR=str(results), TASKS=str(tasks), READY=str(ready),
                       RESUME=str(resume), DISPATCHED=str(dispatched),
                       OCTOPUS_RUN_ID="claim-race", OCTOPUS_SKIP_PROVIDER_PROBES="true",
                       PAUSE_FALLBACK="1" if pause_fallback else "0")
            process = None
            rename = os.rename

            def publish_after_fallback(*args):
                """Publish Python's record at the controlled fallback boundary."""
                nonlocal process
                process = subprocess.Popen(["bash", "-c", RUNNER], env=env,
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                           start_new_session=True)
                deadline = time.monotonic() + 5
                while not ready.exists():
                    self.assertIsNone(process.poll(), "fallback exited before the controlled interleaving")
                    self.assertLess(time.monotonic(), deadline, "fallback did not reach publication boundary")
                    time.sleep(0.01)
                rename(*args)
                resume.touch()

            try:
                with patch.object(claims.os, "rename", publish_after_fallback):
                    if pause_fallback:
                        self.assertEqual(claims.acquire(str(claim), str(owner)), claims.ACQUIRED)
                    else:
                        with self.assertRaises(OSError):
                            claims.acquire(str(claim), str(owner))
                if pause_fallback:
                    self.assertIsNotNone(process)
                    deadline = time.monotonic() + 5
                    while process.poll() is None and not dispatched.exists():
                        self.assertLess(time.monotonic(), deadline, "fallback did not finish admission")
                        time.sleep(0.01)
                    self.assertFalse(dispatched.exists(), "fallback dispatched into the Python owner's output")
                    self.assertEqual(output.read_text(), "saved answer\n")
                    self.assertEqual((claim / "owner").read_text().strip(), str(owner))
                else:
                    self.assertTrue(dispatched.exists())
                    self.assertEqual(output.read_text(), "active fallback answer\n")
                    self.assertEqual((claim / "owner").read_text().strip(), "fallback")
            finally:
                if process is not None:
                    try:
                        os.killpg(process.pid, signal.SIGTERM)
                    except ProcessLookupError:
                        process.wait(timeout=5)
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait(timeout=5)

    def test_live_fallback_prevents_python_publication(self):
        """A dispatched shell worker retains its output and nonempty claim."""
        self.exercise(False)

    def test_python_publication_prevents_late_fallback_admission(self):
        """A late fallback cannot dispatch after Python publishes its record."""
        self.exercise(True)


class ControllerClaimRetirement(unittest.TestCase):
    """Keep both controller cleanup paths recoverable across interruptions."""

    def exercise(self, unregistered, failure):
        """Interrupt the real cleanup path, then reclaim without a running seat."""
        with tempfile.TemporaryDirectory(prefix="controller-retirement-") as directory:
            root = Path(directory)
            workspace, results = root / "workspace", root / "results"
            workspace.mkdir()
            results.mkdir()
            tasks = root / "tasks.json"
            tasks.write_text(json.dumps({"tasks": [{"id": "race", "agent": "codex", "prompt": "inert"}]}))
            wrapper = root / "python-wrapper"
            wrapper.write_text(r'''#!/usr/bin/env python3
import os, runpy, signal, sys
from pathlib import Path
controller = int(os.environ["CONTROLLER_PID"])
operation = sys.argv[2]
original_rename, original_unlink = os.rename, os.unlink
def rename(source, destination, *args, **kwargs):
    if operation == "release" and os.environ["FAILURE"] == "rename":
        Path(os.environ["INJECTED"]).touch()
        raise OSError("injected retirement failure")
    result = original_rename(source, destination, *args, **kwargs)
    if operation == "acquire" and os.environ["UNREGISTERED"] == "1" and str(source).split("/")[-1].startswith(".output-claim."):
        os.kill(controller, signal.SIGTERM)
    return result
def unlink(path, *args, **kwargs):
    result = original_unlink(path, *args, **kwargs)
    if operation == "release" and os.path.basename(path) == "owner" and os.environ["FAILURE"] == "kill":
        Path(os.environ["INJECTED"]).touch()
        os.kill(controller, signal.SIGKILL)
    return result
os.rename, os.unlink = rename, unlink
sys.argv = sys.argv[1:]
try:
    runpy.run_path(sys.argv[0], run_name="__main__")
finally:
    if operation == "release":
        Path(os.environ["HELPER_FINISHED"]).touch()
''')
            wrapper.chmod(0o755)
            runner = r'''
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
# The runner is a top-level bash -c shell; $$ remains available on Bash 3.2.
unset BASHPID
export CONTROLLER_PID=$$
octopus_pid_python_resolve() { printf '%s\n' "$PYTHON_WRAPPER"; }
log() { :; }
aggregate_results() { :; }
spawn_agent_capture_pid() { return 1; }
rm() {
    command rm "$@" || return
    if [[ "$*" == *'.codex-race.claim/owner'* ]]; then
        touch "$INJECTED"
        [[ "$FAILURE" != kill ]] || kill -KILL "$CONTROLLER_PID"
    fi
}
rmdir() {
    if [[ "$FAILURE" == rename && "$*" == *'.codex-race.claim'* ]]; then return 1; fi
    command rmdir "$@"
}
AVAILABLE_AGENTS=codex MAX_PARALLEL=1 SUPPORTS_DISABLE_CRON_ENV=false DRY_RUN=false
TIMEOUT=1 GREEN='' NC=''
parallel_execute "$TASKS"
'''
            injected, finished = root / "injected", root / "finished"
            env = dict(os.environ, PROJECT_ROOT=str(ROOT), WORKSPACE_DIR=str(workspace),
                       RESULTS_DIR=str(results), TASKS=str(tasks), PYTHON_WRAPPER=str(wrapper),
                       INJECTED=str(injected), HELPER_FINISHED=str(finished), FAILURE=failure,
                       UNREGISTERED="1" if unregistered else "0", OCTOPUS_RUN_ID="retirement")
            process = subprocess.run(["bash", "-c", runner], env=env,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
            self.assertTrue(injected.exists(), process.stderr.decode())
            if failure == "kill":
                self.assertEqual(process.returncode, -signal.SIGKILL, process.stderr.decode())
            claim = results / ".codex-race.claim"
            if failure == "rename":
                self.assertTrue((claim / "owner").is_file(), "failed retirement destroyed the owner record")
                self.assertTrue(Path((claim / "owner").read_text().splitlines()[0]).is_file(), "failed release unlinked the owner lock")
            else:
                deadline = time.monotonic() + 5
                while not finished.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
            new_owner = results / ".parallel-owner.retry"
            new_owner.touch()
            self.assertIn(claims.acquire(str(claim), str(new_owner)), (claims.ACQUIRED, claims.RECLAIMED))

    def test_registered_cleanup_survives_kill(self):
        """A killed release cannot leave an ownerless registered public claim."""
        self.exercise(False, "kill")

    def test_unregistered_cleanup_survives_kill(self):
        """Signal reconciliation must retire an unregistered claim atomically."""
        self.exercise(True, "kill")

    def test_registered_cleanup_preserves_failed_retirement(self):
        """A failed registered release retains its owner record and lock."""
        self.exercise(False, "rename")

    def test_unregistered_cleanup_preserves_failed_retirement(self):
        """A failed unregistered release retains enough state for reclamation."""
        self.exercise(True, "rename")

    def test_symlinked_parent_with_dotdot_resolves_physically(self):
        """A link followed by .. addresses the directory the shell writes to."""
        with tempfile.TemporaryDirectory(prefix="claim-physical-") as directory:
            root = Path(directory)
            (root / "physical" / "nested").mkdir(parents=True)
            results = root / "physical" / "results"
            results.mkdir()
            (root / "link").symlink_to(root / "physical" / "nested")
            owner = results / ".parallel-owner.physical"
            owner.touch()
            claim = f"{root}/link/../results/.answer.claim"
            self.assertEqual(claims.acquire(claim, str(owner)), claims.ACQUIRED)
            self.assertTrue((results / ".answer.claim" / "owner").is_file())
            self.assertEqual(claims.release(claim, str(owner)), claims.ACQUIRED)
            self.assertFalse((results / ".answer.claim").exists())

    def test_release_cannot_retire_another_owner(self):
        """An old controller must not delete a replacement owner's claim."""
        with tempfile.TemporaryDirectory(prefix="claim-owner-check-") as directory:
            root = Path(directory)
            claim = root / ".answer.claim"
            owner = root / ".parallel-owner.current"
            previous = root / ".parallel-owner.previous"
            owner.touch()
            previous.touch()
            self.assertEqual(claims.acquire(str(claim), str(owner)), claims.ACQUIRED)
            self.assertEqual(claims.release(str(claim), str(previous)), claims.OWNED)
            self.assertEqual((claim / "owner").read_text().strip(), str(owner))
            self.assertEqual(claims.release(str(claim), str(owner)), claims.ACQUIRED)
            self.assertFalse(claim.exists())


class TransientOwnerSetup(unittest.TestCase):
    """A fallback claim must survive a later successful owner-lock setup."""

    def exercise(self, failure):
        """Fail the first owner setup and inspect the next task's live lock."""
        with tempfile.TemporaryDirectory(prefix="claim-owner-setup-") as directory:
            root = Path(directory)
            workspace, results = root / "workspace", root / "results"
            workspace.mkdir()
            results.mkdir()
            tasks = root / "tasks.json"
            tasks.write_text(json.dumps({"tasks": [
                {"id": name, "agent": "codex", "prompt": "inert"}
                for name in ("first", "second")]}))
            runner = r'''
set -euo pipefail
source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
log() { :; }
aggregate_results() { :; }
octopus_pid_python_resolve() { command -v python3; }
mktemp() {
    if [[ "$FAILURE" == mktemp && "$1" == "$RESULTS_DIR/.parallel-owner.XXXXXX" && ! -e "$WORKSPACE_DIR/injected" ]]; then
        touch "$WORKSPACE_DIR/injected"
        return 1
    fi
    command mktemp "$@"
}
pwd() {
    if [[ "$FAILURE" == normalize && "${1:-}" == -P && "$PWD" == "$RESULTS_DIR" && ! -e "$WORKSPACE_DIR/injected" ]]; then
        touch "$WORKSPACE_DIR/injected"
        return 1
    fi
    command pwd "$@"
}
spawn_agent_capture_pid() {
    printf '%s\n' "$3" >> "$WORKSPACE_DIR/attempts"
    if [[ "$3" == second ]]; then
        python3 - "$PROJECT_ROOT/scripts/helpers/output-claim.py" "$RESULTS_DIR/.codex-second.claim" "$WORKSPACE_DIR/lock-state" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("claims", sys.argv[1])
claims = importlib.util.module_from_spec(spec)
spec.loader.exec_module(claims)
owner = claims.recorded_owner_lock(sys.argv[2])
pathlib.Path(sys.argv[3]).write_text("held" if owner and not claims.owner_has_exited(owner) else "unlocked")
PY
    fi
    return 1
}
AVAILABLE_AGENTS=codex MAX_PARALLEL=1 SUPPORTS_DISABLE_CRON_ENV=false DRY_RUN=false
parallel_execute "$TASKS"
'''
            env = dict(os.environ, PROJECT_ROOT=str(ROOT), WORKSPACE_DIR=str(workspace),
                       RESULTS_DIR=str(results), TASKS=str(tasks), FAILURE=failure,
                       OCTOPUS_RUN_ID="owner-setup", OCTOPUS_SKIP_PROVIDER_PROBES="true")
            completed = subprocess.run(["bash", "-c", runner], env=env, capture_output=True,
                                       text=True, timeout=15)
            self.assertEqual(completed.returncode, 1, completed.stderr)
            self.assertTrue((workspace / "injected").exists())
            self.assertEqual((workspace / "attempts").read_text().splitlines(), ["first", "second"])
            self.assertEqual((workspace / "lock-state").read_text(), "held")
            self.assertEqual(list(results.glob(".*.claim")), [], "cleanup stranded a fallback claim")
            self.assertEqual(list(results.glob(".parallel-owner.*")), [], "cleanup leaked an owner lock")

    def test_transient_mktemp_failure_releases_mixed_claims(self):
        """Retire a shell fallback after a later task acquires a Python lock."""
        self.exercise("mktemp")

    def test_transient_normalization_failure_retries_lock_setup(self):
        """A failed canonicalization must not admit a claim with no held lock."""
        self.exercise("normalize")


if __name__ == "__main__":
    unittest.main()
OCTO_INLINE_PY
then test_pass
else test_fail "controlled claim publication interleavings admitted two owners"; fi

parent_fixture="$TEST_TMP_DIR/parent-admission-fixture"
printf 'parent-owned fixture\n' > "$parent_fixture"

test_case "real spawn admission rejects a reused durable seat without deleting its artifacts"
if (
    trap - EXIT
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"
    export OCTOPUS_RUN_ID=durable-retry-artifacts
    SUPPORTS_WORKTREE_HOOKS=false SUPPORTS_FORK_CONTEXT=false
    classify_task() { echo implementation; }
    get_role_for_context() { echo implementer; }
    match_routing_rule() { :; }
    # Exercise the actual capture/spawn/contract path. Replanning must fail
    # before any provider command is constructed, on both old and fixed code.
    get_agent_command() { touch "$TEST_TMP_DIR/unexpected-provider"; return 1; }
    octo_spawn_contract_plan durable-retry codex '' '' parallel implementer
    run_contract_transition spawn-durable-retry failed reason=inert-fixture
    saved="$RESULTS_DIR/codex-durable-retry.md"
    marker="$WORKSPACE_DIR/.octo/agents/durable-retry.done"
    mkdir -p "$(dirname "$marker")"
    printf 'saved answer\n' > "$saved"
    printf '74\n' > "$marker"
    write_agent_status codex failed 1 0 fixture 0 "$saved" implementer spawn-durable-retry
    printf '{"tasks":[{"id":"durable-retry","agent":"codex","prompt":"inert"}]}' > "$TEST_TMP_DIR/tasks.json"
    rm -f "$TEST_TMP_DIR/unexpected-provider"
    # First prove the real spawn admission rejects this exact seat.
    spawn_agent_capture_pid codex inert durable-retry implementer parallel >/dev/null 2>&1 && exit 1
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/durable-retry.log" 2>&1 && exit 1
    [[ "$(cat "$saved")" == 'saved answer' && "$(cat "$marker")" == 74 &&
       ! -e "$TEST_TMP_DIR/unexpected-provider" ]] &&
    jq -e '.results[0].reason == "contract-seat-unavailable"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null
); then test_pass
else test_fail "rejected durable retry deleted saved artifacts or dispatched a provider"; fi

test_case "concurrent dispatchers of one durable seat retire artifacts only after winning admission"
if (
    trap - EXIT
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"
    export OCTOPUS_RUN_ID=concurrent-admission
    AVAILABLE_AGENTS='codex claude'
    mkdir -p "$RESULTS_DIR"
    for agent in codex claude; do
        printf 'saved %s answer\n' "$agent" > "$RESULTS_DIR/$agent-shared.md"
        printf '{"tasks":[{"id":"shared","agent":"%s","prompt":"inert"}]}' "$agent" > "$TEST_TMP_DIR/$agent-shared.json"
    done
    # Hold the first dispatcher where it retires its saved answer, so the
    # second checks admission before either has planned the shared seat.
    rm() {
        if [[ "${PAUSE_RETIREMENT:-}" == 1 && " $* " == *" $RESULTS_DIR/claude-shared.md "* ]]; then
            : > "$TEST_TMP_DIR/retirement-paused"
            while [[ ! -e "$TEST_TMP_DIR/retirement-resume" ]]; do sleep 0.05; done
        fi
        command rm "$@"
    }
    spawn_agent_capture_pid() {
        octo_spawn_contract_plan "$3" "$1" '' '' parallel implementer || return 74
        : > "$TEST_TMP_DIR/admitted-$1"
        return 74
    }
    (
        trap - EXIT
        PAUSE_RETIREMENT=1
        parallel_execute "$TEST_TMP_DIR/claude-shared.json"
    ) > "$TEST_TMP_DIR/first-admission.log" 2>&1 &
    first=$!
    for _ in $(seq 1 200); do [[ -e "$TEST_TMP_DIR/retirement-paused" ]] && break; sleep 0.05; done
    paused=false
    [[ -e "$TEST_TMP_DIR/retirement-paused" ]] && paused=true
    parallel_execute "$TEST_TMP_DIR/codex-shared.json" > "$TEST_TMP_DIR/second-admission.log" 2>&1 || true
    : > "$TEST_TMP_DIR/retirement-resume"
    wait "$first" || true
    admitted=0 lost=""
    for agent in codex claude; do
        if [[ -e "$TEST_TMP_DIR/admitted-$agent" ]]; then
            admitted=$((admitted + 1))
        elif [[ "$(cat "$RESULTS_DIR/$agent-shared.md" 2>/dev/null)" != "saved $agent answer" ]]; then
            lost="$lost $agent"
        fi
    done
    [[ "$paused" == true && "$admitted" == 1 && -z "$lost" ]] || {
        echo "paused=$paused admitted=$admitted lost=${lost:-none}" >&2
        exit 1
    }
); then test_pass
else test_fail "a concurrent dispatcher deleted its saved answer before its seat was rejected"; fi

test_case "parallel admission recovers an interrupted first contract append"
if (
    trap - EXIT
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"
    export OCTOPUS_RUN_ID=recovery-admission
    ledger="$(octo_run_contract_ledger_path)"
    mkdir -p "$(dirname "$ledger")"
    backup="${ledger}.rollback.fixture"
    : > "$backup"
    printf 'false\t%s\n' "$backup" > "${ledger}.recovery"
    printf '{"seat_id":' > "$ledger"
    mkdir -p "$RESULTS_DIR"
    saved="$RESULTS_DIR/codex-fresh.md"
    printf 'stale answer\n' > "$saved"
    rm -f "$TEST_TMP_DIR/recovered-spawn"
    spawn_agent_capture_pid() {
        # The real contract writer must see the same recovered state.
        octo_spawn_contract_plan "$3" "$1" '' '' parallel implementer || return 74
        touch "$TEST_TMP_DIR/recovered-spawn"
        return 74
    }
    AVAILABLE_AGENTS=codex
    printf '{"tasks":[{"id":"fresh","agent":"codex","prompt":"inert"}]}' > "$TEST_TMP_DIR/tasks.json"
    parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/recovery-admission.log" 2>&1 && exit 1
    [[ -e "$TEST_TMP_DIR/recovered-spawn" && ! -e "${ledger}.recovery" && ! -e "$saved" ]] &&
    jq -e '.results[0].reason == "failed-spawn"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null &&
    jq -e '.seat_id == "spawn-fresh" and .transition == "planned"' "$ledger" >/dev/null
); then test_pass
else test_fail "recoverable contract append blocked fresh admission"; fi

for recovery_case in existing missing-backup malformed; do
    test_case "contract admission preserves artifacts for $recovery_case state"
    if (
        trap - EXIT
        source "$PROJECT_ROOT/scripts/lib/spawn.sh"
        export OCTOPUS_RUN_ID="recovery-preserve-$recovery_case"
        ledger="$(octo_run_contract_ledger_path)"
        mkdir -p "$(dirname "$ledger")" "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"
        saved="$RESULTS_DIR/codex-recover.md"
        marker="$WORKSPACE_DIR/.octo/agents/recover.done"
        printf 'saved answer\n' > "$saved"
        printf '74\n' > "$marker"
        case "$recovery_case" in
            existing)
                octo_spawn_contract_plan recover codex '' '' parallel implementer || exit 1
                backup="${ledger}.rollback.fixture"
                cp "$ledger" "$backup"
                printf 'true\t%s\n' "$backup" > "${ledger}.recovery"
                printf '{"seat_id":' >> "$ledger"
                ;;
            missing-backup)
                printf 'true\t%s\n' "${ledger}.rollback.missing" > "${ledger}.recovery"
                ;;
            malformed) printf '{"seat_id":' > "$ledger" ;;
        esac
        rm -f "$TEST_TMP_DIR/unsafe-recovery-spawn"
        spawn_agent_capture_pid() { touch "$TEST_TMP_DIR/unsafe-recovery-spawn"; return 74; }
        AVAILABLE_AGENTS=codex
        printf '{"tasks":[{"id":"recover","agent":"codex","prompt":"inert"}]}' > "$TEST_TMP_DIR/tasks.json"
        parallel_execute "$TEST_TMP_DIR/tasks.json" > "$TEST_TMP_DIR/preserve-$recovery_case.log" 2>&1 && exit 1
        [[ ! -e "$TEST_TMP_DIR/unsafe-recovery-spawn" && "$(cat "$saved")" == 'saved answer' &&
           "$(cat "$marker")" == 74 ]] &&
        jq -e '.results[0].reason == "contract-seat-unavailable"' "$WORKSPACE_DIR/state/parallel-report.json" >/dev/null
    ); then test_pass
    else test_fail "contract admission lost artifacts or dispatched for $recovery_case"; fi
done

test_case "admission subshells preserve the parent test workspace"
if [[ -f "$parent_fixture" ]]; then
    test_pass
else
    test_fail "an admission subshell removed the parent-owned fixture"
    mkdir -p "$TEST_TMP_DIR"
fi

holder_root="$(mktemp -d "$TEST_TMP_DIR/holder.XXXXXX")"
printf '{"tasks":[{"id":"holder","agent":"codex","prompt":"inert"}]}' > "$holder_root/holder-tasks.json"
for nesting in direct subshell; do
    test_case "a seat reservation names the $nesting dispatcher's process"
    rm -f "$holder_root/holder-recorded" "$holder_root/holder-expected"
    bash -c '
        lib_root="$1" tmp="$2" nesting="$3"
        source "$lib_root/scripts/lib/agent-spec.sh"
        source "$lib_root/scripts/lib/error-tracking.sh"
        source "$lib_root/scripts/lib/parallel.sh"
        source "$lib_root/scripts/lib/run-contract.sh"
        log() { :; }
        aggregate_results() { :; }
        run_contract_reserve_seat() { printf "%s\n" "$2" > "$tmp/holder-recorded"; return 1; }
        export OCTOPUS_RUN_ID="holder-$nesting" WORKSPACE_DIR="$tmp/workspace"
        RESULTS_DIR="$tmp/results" AVAILABLE_AGENTS=codex MAX_PARALLEL=1
        SUPPORTS_DISABLE_CRON_ENV=false DRY_RUN=false TIMEOUT=1 GREEN="" NC=""
        if [[ "$nesting" == subshell ]]; then
            ( parallel_execute "$tmp/holder-tasks.json" ) &
            printf "%s\n" "$!" > "$tmp/holder-expected"
            wait "$!"
        else
            parallel_execute "$tmp/holder-tasks.json"
        fi
    ' _ "${AGGREGATION_LIB_ROOT:-$PROJECT_ROOT}" "$holder_root" "$nesting" \
        > "$holder_root/holder-$nesting.log" 2>&1 &
    dispatcher=$!
    [[ "$nesting" == subshell ]] || printf '%s\n' "$dispatcher" > "$holder_root/holder-expected"
    wait "$dispatcher" || true
    if [[ -s "$holder_root/holder-recorded" &&
          "$(cat "$holder_root/holder-recorded")" == "$(cat "$holder_root/holder-expected")" ]]; then
        test_pass
    else
        test_fail "holder $(cat "$holder_root/holder-recorded" 2>/dev/null) is not dispatcher $(cat "$holder_root/holder-expected")"
    fi
done
rm -rf "$holder_root"

test_summary
;;
parallel-result-summary)
# Run aggregation in a fresh shell, independent of the launch shell's locals.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel result summary"
test_case "aggregation reads package IDs from the saved work breakdown"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-parallel/SKILL.md').read_text()
    section = text.split('### STEP 7: Aggregate & Present', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for mode in ('fresh', 'stale', 'missing-exit', 'invalid-json', 'wrong-type', 'missing-wbs',
                 'missing-done', 'missing-all-done', 'all-success', 'sparse'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            output = project / '.octo/parallel'
            output.mkdir(parents=True)
            wbs = output / 'wbs.json'
            wbs.write_text(json.dumps({'work_packages': [{'id': 'WP-1'}, {'id': 'WP-2'}]}))
            for number, code in ((1, '0'), (2, '7')):
                worker = output / f'WP-{number}'
                worker.mkdir()
                (worker / 'output.md').write_text(f'worker {number} evidence\n')
                (worker / 'exit-code').write_text('0' if mode == 'all-success' else code)
                (worker / '.done').touch()
            if mode == 'sparse':
                wbs.write_text(json.dumps({'work_packages': [{'id': 'WP-4'}, {'id': 'WP-1'}]}))
                (output / 'WP-2').rename(output / 'WP-4')
                # This successful worker belongs to another WBS and must be ignored.
                (output / 'WP-2').mkdir()
                (output / 'WP-2/.done').touch()
                (output / 'WP-2/exit-code').write_text('0')
            if mode in ('missing-done', 'missing-all-done'):
                (output / 'WP-1/.done').unlink()
                if mode == 'missing-all-done':
                    (output / 'WP-2/.done').unlink()
            elif mode == 'missing-exit':
                (output / 'WP-2/exit-code').unlink()
            elif mode == 'invalid-json':
                wbs.write_text('{')
            elif mode == 'wrong-type':
                wbs.write_text('{"work_packages": {"WP-1": {}}}')
            elif mode == 'missing-wbs':
                wbs.unlink()
            env = dict(os.environ)
            env.pop('WP_COUNT', None)
            if mode == 'stale':
                env['WP_COUNT'] = '99'
            before = {str(p): p.read_bytes() for p in output.rglob('*') if p.is_file()}
            result = subprocess.run(['/bin/bash', '-eu', '-c', recipe], cwd=project,
                                    env=env, capture_output=True, text=True, timeout=5)
            if mode in ('missing-done', 'missing-all-done', 'all-success'):
                assert result.returncode == 0, (tree, mode, result.stderr)
                expected = ('Total: 2 | Succeeded: 2 | Failed: 0' if mode == 'all-success'
                            else 'Total: 2 | Succeeded: 0 | Failed: 2')
                assert expected in result.stdout, (tree, mode, result.stdout)
                if mode != 'all-success':
                    assert 'WP-1: FAILED (exit code: N/A (not completed))' in result.stdout, result.stdout
                assert 'WP-3:' not in result.stdout, result.stdout
            elif mode == 'sparse':
                assert result.returncode == 0, (tree, mode, result.stderr)
                assert 'WP-4: FAILED (exit code: 7)' in result.stdout, result.stdout
                assert 'WP-1: SUCCESS' in result.stdout, result.stdout
                assert 'WP-2:' not in result.stdout, result.stdout
                assert 'Total: 2 | Succeeded: 1 | Failed: 1' in result.stdout, result.stdout
            elif mode in ('fresh', 'stale', 'missing-exit'):
                assert result.returncode == 0, (tree, mode, result.stderr)
                assert 'WP-1: SUCCESS' in result.stdout, (tree, mode, result.stdout)
                assert 'WP-2: FAILED' in result.stdout, (tree, mode, result.stdout)
                assert 'Total: 2 | Succeeded: 1 | Failed: 1' in result.stdout, result.stdout
                assert 'WP-3:' not in result.stdout, result.stdout
            else:
                assert result.returncode != 0, (tree, mode, result.stdout)
                assert '=== SUMMARY ===' not in result.stdout, (tree, mode, result.stdout)
            assert before == {str(p): p.read_bytes() for p in output.rglob('*') if p.is_file()}
            checks += 1
print(f'{checks} executable parallel aggregation scenarios passed')
PY
then test_pass; else test_fail "parallel aggregation lost worker results or accepted an invalid WBS"; fi
test_summary
;;
parallel-dry-run)
# Regression coverage for `orchestrate.sh --dry-run parallel <tasks.json>`.
# spawn_agent's dry-run branch prints a command preview and never a provider
# PID, so routing each task through spawn_agent_capture_pid reported every
# valid task as a failed spawn, then aggregated and reported the failures.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "parallel dry-run"
# The GPT-6.2 Sol default needs Codex CLI 0.171.0+; don't depend on an installed one.
use_stub_codex_version 0.171.0

# An isolated HOME keeps a developer's workspace out of the run. The workspace
# and report overrides are cleared too, because they take precedence over HOME
# and would send run state to the real workspace.
parallel_home="$TEST_TMP_DIR/parallel-dry-run-home"
parallel_project="$TEST_TMP_DIR/parallel-dry-run-project"
workspace="$parallel_home/.claude-octopus"
mkdir -p "$workspace/.octo/agents"
printf '0\n' > "$workspace/.octo/agents/t1.done"
git init -q "$parallel_project"
cat > "$parallel_project/tasks.json" <<'JSON'
{"tasks":[
  {"id":"t1","agent":"codex","prompt":"first task"},
  "not-an-object",
  {"id":"t2","agent":"missing-agent","prompt":"unknown agent"},
  {"id":"t1","agent":"codex","prompt":"duplicate id"},
  {"id":"t3","agent":"claude-sonnet","prompt":"last task"}
]}
JSON

out="$(cd "$parallel_project" && env -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
    -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT -u OCTOPUS_PARALLEL_REPORT_FILE \
    "HOME=$parallel_home" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n parallel "$parallel_project/tasks.json" </dev/null 2>&1)" \
    && rc=0 || rc=$?
previews="$(grep -c '\[DRY-RUN\] Would execute:' <<< "$out" || true)"

test_case "dry-run parallel exits cleanly when a task is valid"
if [[ "$rc" -eq 0 ]]; then
    test_pass
else
    test_fail "expected exit 0; got exit=$rc, output: $out"
fi

test_case "dry-run parallel previews each valid task once"
if [[ "$previews" -eq 2 ]]; then
    test_pass
else
    test_fail "expected 2 previews; got $previews, output: $out"
fi

test_case "dry-run parallel reports invalid tasks as a real run does"
if [[ "$out" == *"Skipping malformed task at sequence 1"* \
    && "$out" == *"Skipping task t2: unknown agent 'missing-agent'"* \
    && "$out" == *"Skipping duplicate task id 't1'"* ]]; then
    test_pass
else
    test_fail "expected a skip warning per invalid task; output: $out"
fi

test_case "dry-run parallel summarizes what a real run would dispatch"
if [[ "$out" == *"[DRY-RUN] Would dispatch 2 of 5 tasks (3 skipped, 0 failed)"* ]]; then
    test_pass
else
    test_fail "expected a dry-run dispatch summary; output: $out"
fi

test_case "dry-run parallel reports no failed spawn"
if [[ "$out" != *"produced no provider PID"* && "$out" != *"failed to spawn agent"* ]]; then
    test_pass
else
    test_fail "dry-run reported spawn failures: $out"
fi

test_case "dry-run parallel writes no aggregate or execution report"
aggregates="$(find "$workspace" -name 'aggregate-*.md' | wc -l | tr -d ' ')"
if [[ "$out" != *"Aggregating results"* && "$aggregates" -eq 0 \
    && ! -e "$workspace/state/parallel-report.json" ]]; then
    test_pass
else
    test_fail "dry-run aggregated or reported; aggregates=$aggregates, output: $out"
fi

test_case "dry-run parallel keeps existing completion markers"
if [[ -f "$workspace/.octo/agents/t1.done" ]]; then
    test_pass
else
    test_fail "dry-run removed $workspace/.octo/agents/t1.done"
fi

# A fresh bash process mirrors orchestrate.sh's `set -eo pipefail`; a call
# inside this suite's `&& ... || ...` capture would silently ignore errexit.
# The spawn_agent stub drains stdin, which is the task stream in production.
harness="$TEST_TMP_DIR/parallel-dry-run-harness.sh"
cat > "$harness" <<'HARNESS'
set -eo pipefail
tasks_file="$2"
calls_log="$3"
failing_agent="$4"
DRY_RUN=true
AVAILABLE_AGENTS="codex claude-sonnet"
SUPPORTS_DISABLE_CRON_ENV=false
log() { printf '%s: %s\n' "$1" "$2"; }
source "$1"
aggregate_results() { printf 'aggregate\n' >> "$calls_log"; }
spawn_agent() {
    cat > /dev/null
    printf 'preview:%s:%s\n' "$1" "$3" >> "$calls_log"
    [[ "$1" != "$failing_agent" ]]
}
spawn_agent_capture_pid() { printf 'capture:%s\n' "$1" >> "$calls_log"; return 1; }
trap ': caller' INT
trap ': caller' TERM
trap ': caller' EXIT
traps_before="$(trap -p INT; trap -p TERM; trap -p EXIT)"
parallel_execute "$tasks_file"
[[ "$(trap -p INT; trap -p TERM; trap -p EXIT)" == "$traps_before" ]] && echo "caller traps restored"
echo "parallel_execute returned"
HARNESS

run_harness() {
    local name="$1" tasks_json="$2" failing_agent="${3:-}"
    local home="$TEST_TMP_DIR/$name-home" tmp="$TEST_TMP_DIR/$name-tmp"
    local tasks_file="$TEST_TMP_DIR/$name-tasks.json" calls_log="$TEST_TMP_DIR/$name-calls"
    mkdir -p "$home" "$tmp"
    : > "$calls_log"
    printf '%s\n' "$tasks_json" > "$tasks_file"
    harness_out="$(env -u OCTOPUS_PARALLEL_REPORT_FILE -u WORKSPACE_DIR "HOME=$home" "TMPDIR=$tmp" \
        bash "$harness" "$PROJECT_ROOT/scripts/lib/parallel.sh" "$tasks_file" "$calls_log" \
        "$failing_agent" </dev/null 2>&1)" && harness_rc=0 || harness_rc=$?
    harness_calls="$(<"$calls_log")"
    harness_leftovers="$(find "$tmp" -mindepth 1 | wc -l | tr -d ' ')"
    harness_report="$home/.claude-octopus/state/parallel-report.json"
}

test_case "dry-run parallel previews every task without draining the task stream or capturing a PID"
run_harness stream '{"tasks":[
  {"id":"t1","agent":"codex","prompt":"one"},
  {"id":"t2","agent":"claude-sonnet","prompt":"two"},
  {"id":"t3","agent":"codex","prompt":"three"}
]}'
if [[ "$harness_rc" -eq 0 && "$harness_out" == *"parallel_execute returned"* \
    && "$harness_calls" == $'preview:codex:t1\npreview:claude-sonnet:t2\npreview:codex:t3' \
    && "$harness_leftovers" -eq 0 && ! -e "$harness_report" ]]; then
    test_pass
else
    test_fail "expected three previews, no capture, aggregate or leftovers; got exit=$harness_rc, calls: $harness_calls, leftovers=$harness_leftovers, output: $harness_out"
fi

test_case "dry-run parallel restores the caller's traps"
if [[ "$harness_out" == *"caller traps restored"* ]]; then
    test_pass
else
    test_fail "expected the caller's INT, TERM and EXIT traps after the dry run; output: $harness_out"
fi

test_case "dry-run parallel accepts an empty task list, as a real run does"
run_harness empty '{"tasks":[]}'
if [[ "$harness_rc" -eq 0 && "$harness_out" == *"parallel_execute returned"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 0 of 0 tasks (0 skipped, 0 failed)"* \
    && -z "$harness_calls" && "$harness_leftovers" -eq 0 && ! -e "$harness_report" ]]; then
    test_pass
else
    test_fail "expected exit 0 with nothing to preview; got exit=$harness_rc, calls: $harness_calls, leftovers=$harness_leftovers, output: $harness_out"
fi

test_case "dry-run parallel warns on a failed preview and still previews the remaining tasks"
run_harness partial '{"tasks":[
  {"id":"t1","agent":"codex","prompt":"one"},
  {"id":"t2","agent":"claude-sonnet","prompt":"two"}
]}' codex
if [[ "$harness_rc" -eq 0 \
    && "$harness_out" == *"WARN: Skipping task t1: could not render a command preview for agent 'codex'"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 1 of 2 tasks (0 skipped, 1 failed)"* \
    && "$harness_calls" == $'preview:codex:t1\npreview:claude-sonnet:t2' ]]; then
    test_pass
else
    test_fail "expected a warning and both previews; got exit=$harness_rc, calls: $harness_calls, output: $harness_out"
fi

test_case "dry-run parallel fails when no task would be dispatched"
run_harness none '{"tasks":[
  {"id":"t1","agent":"missing-agent","prompt":"one"},
  {"id":"t2","agent":"codex","prompt":"two"}
]}' codex
if [[ "$harness_rc" -eq 1 && "$harness_out" != *"parallel_execute returned"* \
    && "$harness_out" == *"[DRY-RUN] Would dispatch 0 of 2 tasks (1 skipped, 1 failed)"* \
    && "$harness_calls" == "preview:codex:t2" \
    && "$harness_leftovers" -eq 0 && ! -e "$harness_report" ]]; then
    test_pass
else
    test_fail "expected exit 1 after one skip and one failed preview; got exit=$harness_rc, calls: $harness_calls, leftovers=$harness_leftovers, output: $harness_out"
fi

test_summary
;;
fan-out-dry-run)
# Regression coverage for `orchestrate.sh --dry-run fan-out`. spawn_agent's
# dry-run branch prints a command preview and never a provider PID, so routing
# it through spawn_agent_capture_pid reported every agent as a failed spawn.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "fan-out dry-run"
# The GPT-6.2 Sol default needs Codex CLI 0.171.0+; don't depend on an installed one.
use_stub_codex_version 0.171.0

# An isolated HOME keeps a developer's providers.json from changing the fan-out
# participants. The workspace overrides are cleared too, because they take
# precedence over HOME and would send run state to the real workspace.
fanout_home="$TEST_TMP_DIR/fan-out-dry-run-home"
fanout_project="$TEST_TMP_DIR/fan-out-dry-run-project"
mkdir -p "$fanout_home"
git init -q "$fanout_project"

out="$(cd "$fanout_project" && env -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
    -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT "HOME=$fanout_home" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n fan-out "test prompt" </dev/null 2>&1)" && rc=0 || rc=$?
announced="$(sed -n 's/.*Fan-out: Sending prompt to \([0-9][0-9]*\) agents.*/\1/p' <<< "$out")"
previews="$(grep -c '\[DRY-RUN\] Would execute:' <<< "$out" || true)"

test_case "dry-run fan-out exits cleanly"
if [[ "$rc" -eq 0 ]]; then
    test_pass
else
    test_fail "expected exit 0; got exit=$rc, output: $out"
fi

test_case "dry-run fan-out previews every announced agent"
if [[ "$announced" =~ ^[1-9][0-9]*$ && "$previews" -eq "$announced" ]]; then
    test_pass
else
    test_fail "expected one preview per announced agent; announced=${announced:-none}, previews=$previews, output: $out"
fi

test_case "dry-run fan-out reports no failed spawn"
if [[ "$out" != *"produced no provider PID"* && "$out" != *"Fan-out: failed to spawn"* ]]; then
    test_pass
else
    test_fail "dry-run reported spawn failures: $out"
fi

test_case "dry-run fan-out does not claim agents were spawned"
if [[ "$out" != *"All agents spawned"* ]]; then
    test_pass
else
    test_fail "dry-run claimed spawned agents: $out"
fi

# A fresh bash process mirrors orchestrate.sh's `set -eo pipefail`; a subshell
# inside this `&& ... || ...` capture would silently ignore errexit.
test_case "dry-run fan-out warns on a failed preview and still previews the remaining agents"
harness="$TEST_TMP_DIR/fan-out-dry-run-harness.sh"
harness_home="$TEST_TMP_DIR/fan-out-dry-run-harness-home"
calls_log="$TEST_TMP_DIR/fan-out-dry-run-calls"
mkdir -p "$harness_home"
: > "$calls_log"
cat > "$harness" <<'HARNESS'
set -eo pipefail
calls_log="$2"
DRY_RUN=true
log() { printf '%s: %s\n' "$1" "$2"; }
source "$1"
_parallel_google_seat() { echo claude-sonnet; }
spawn_agent() { printf 'preview:%s\n' "$1" >> "$calls_log"; [[ "$1" != "codex" ]]; }
spawn_agent_capture_pid() { printf 'capture:%s\n' "$1" >> "$calls_log"; echo 1; }
fan_out "test prompt"
echo "fan_out returned"
HARNESS
harness_out="$(HOME="$harness_home" bash "$harness" "$PROJECT_ROOT/scripts/lib/parallel.sh" "$calls_log" 2>&1)" \
    && harness_rc=0 || harness_rc=$?
calls="$(<"$calls_log")"
if [[ "$harness_rc" -eq 0 \
    && "$harness_out" == *"WARN: Fan-out: failed to spawn codex"* \
    && "$harness_out" == *"fan_out returned"* \
    && "$calls" == $'preview:codex\npreview:claude-sonnet' ]]; then
    test_pass
else
    test_fail "expected a warning, both previews and no PID capture; got exit=$harness_rc, calls: $calls, output: $harness_out"
fi

test_summary
;;
auto-route-parallel-handoff)
# /octo:auto parallel intent hands off to the /octo:parallel command.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Automatic routing hands parallel work to /octo:parallel"

PARALLEL_PROMPT="decompose the auth refactor into parallel work packages"
PARALLEL_HANDOFF="Native workflow requested: /octo:parallel. No external provider was started."

WORK_DIR="$TEST_TMP_DIR/work"
mkdir -p "$WORK_DIR"
git -C "$WORK_DIR" init -q

# env -i drops ambient Octopus settings and the workspace overrides that take
# precedence over HOME, so routing and run state stay inside this test.
run_auto() {
    (
        cd "$WORK_DIR" &&
            env -i "HOME=$TEST_TMP_DIR/home" "PATH=$PATH" "OCTOPUS_SKIP_PROVIDER_PROBES=true" \
                bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n auto "$@" </dev/null 2>&1
    )
}

handoff_lines() {
    grep -F -A1 'Native workflow requested:' <<< "$1" || true
}

test_case "a classified parallel request hands off instead of reading the prompt as a tasks file"
classified_rc=0
classified_output="$(run_auto "$PARALLEL_PROMPT")" || classified_rc=$?
if [[ "$classified_rc" -eq 0 ]] &&
   grep -Fq "$PARALLEL_HANDOFF" <<< "$classified_output" &&
   ! grep -Fq 'Tasks file not found' <<< "$classified_output"; then
    test_pass
else
    test_fail "expected the /octo:parallel handoff and exit 0 (rc=$classified_rc): $(tail -n 3 <<< "$classified_output")"
fi

test_case "the classified route matches a confirmed --workflow parallel choice"
confirmed_rc=0
confirmed_output="$(run_auto --workflow parallel "$PARALLEL_PROMPT")" || confirmed_rc=$?
confirmed_handoff="$(handoff_lines "$confirmed_output")"
if [[ "$confirmed_rc" -eq 0 && -n "$confirmed_handoff" &&
      "$(handoff_lines "$classified_output")" == "$confirmed_handoff" ]]; then
    test_pass
else
    test_fail "classified and confirmed parallel routes diverged (rc=$confirmed_rc)"
fi

test_case "an explicit refinement request hands off to the existing bounded workflow"
refine_rc=0
refine_output="$(run_auto 'improve this plan using a rubric')" || refine_rc=$?
if [[ "$refine_rc" -eq 0 ]] &&
   grep -Fq 'Native workflow requested: /octo:refine. No external provider was started.' <<< "$refine_output"; then
    test_pass
else
    test_fail "expected refinement handoff (rc=$refine_rc): $(tail -n 3 <<< "$refine_output")"
fi

test_case "a confirmed refine workflow uses the same handoff"
refine_confirmed_rc=0
refine_confirmed="$(run_auto --workflow refine 'improve this plan')" || refine_confirmed_rc=$?
if [[ "$refine_confirmed_rc" -eq 0 && "$(handoff_lines "$refine_output")" == "$(handoff_lines "$refine_confirmed")" ]]; then
    test_pass
else
    test_fail 'refinement routes diverged'
fi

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
