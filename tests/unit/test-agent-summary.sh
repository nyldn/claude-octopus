#!/usr/bin/env bash
# Tests for agent run status ledger and summary rendering.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test_suite "Agent summary, predicates, teams bridge, and Claude seat smoke"

# Each group sources different libraries and defines its own mocks. The
# subshell keeps those changes local while the report carries framework counts
# and diagnostics to the single suite summary.
report_group() {
    local status="$1" result
    if [[ $status -ne 0 ]]; then
        if [[ $TESTS_TOTAL -eq $((TESTS_PASSED + TESTS_FAILED + TESTS_SKIPPED)) ]]; then
            test_case "$group completes"
        fi
        test_fail "group exited with status $status"
    fi
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED" > "$group_tmp/counts"
    {
        if [[ ${#FAILED_TESTS[@]} -gt 0 ]]; then
            for result in "${FAILED_TESTS[@]}"; do printf '%s\0' "$result"; done
        fi
    } > "$group_tmp/failures"
    {
        if [[ ${#SKIPPED_TESTS[@]} -gt 0 ]]; then
            for result in "${SKIPPED_TESTS[@]}"; do printf '%s\0' "$result"; done
        fi
    } > "$group_tmp/skips"
}

run_group() {
    local group="$1" group_tmp result
    group_tmp="$TEST_TMP_DIR/$group"
    mkdir -p "$group_tmp"

    set +e
    (
        set -e
        TEST_TMP_DIR="$group_tmp"
        export TMPDIR="$group_tmp"
        TESTS_TOTAL=0 TESTS_PASSED=0 TESTS_FAILED=0 TESTS_SKIPPED=0
        FAILED_TESTS=() SKIPPED_TESTS=()
        trap 'report_group "$?"' EXIT
        "$group"
    )
    local group_status=$?
    set -e
    if [[ $group_status -ne 0 ]]; then
        test_case "$group completes"
        test_fail "group exited with status $group_status"
    fi

    local total=0 passed=0 failed=0 skipped=0
    if [[ -f "$group_tmp/counts" ]]; then
        read -r total passed failed skipped < "$group_tmp/counts"
    fi
    TESTS_TOTAL=$((TESTS_TOTAL + total))
    TESTS_PASSED=$((TESTS_PASSED + passed))
    TESTS_FAILED=$((TESTS_FAILED + failed))
    TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
    if [[ -f "$group_tmp/failures" ]]; then
        while IFS= read -r -d '' result; do FAILED_TESTS+=("$result"); done < "$group_tmp/failures"
    fi
    if [[ -f "$group_tmp/skips" ]]; then
        while IFS= read -r -d '' result; do SKIPPED_TESTS+=("$result"); done < "$group_tmp/skips"
    fi
}


# These fixture variables are read by the sourced libraries.
# shellcheck disable=SC2034
summary_ledger() {
    source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"

    export WORKSPACE_DIR="$TEST_TMP_DIR/agent-summary-workspace"
    export OCTOPUS_RUN_ID="test-run"
    mkdir -p "$WORKSPACE_DIR/results"
    printf 'codex output\n' > "$WORKSPACE_DIR/results/codex.md"
    printf 'agy output\n' > "$WORKSPACE_DIR/results/agy.md"

    test_case "write_agent_status creates jsonl and snapshot"
    write_agent_status "codex" "ok" 100 50 "" 1200 "$WORKSPACE_DIR/results/codex.md" "researcher"
    write_agent_status "agy" "failed" 100 0 "Prompt rejected by provider (oversize)" 900 "$WORKSPACE_DIR/results/agy.md" "researcher"

    if [[ -s "$WORKSPACE_DIR/runs/test-run/agents.jsonl" && -s "$WORKSPACE_DIR/runs/test-run/agents.json" ]]; then
        test_pass
    else
        test_fail "expected agents.jsonl and agents.json snapshot"
    fi

    test_case "legacy status rows retain keys and expose v10 projection fields"
    if jq -e -s '
        .[0] as $row |
        ($row | has("agent") and has("role") and has("status") and
          has("tokens_in") and has("tokens_out") and has("duration_ms") and
          has("reason") and has("output_file") and has("ts")) and
        ($row | has("schema_version") and has("seat_id") and
          has("transition") and has("contribution"))
    ' "$WORKSPACE_DIR/runs/test-run/agents.jsonl" >/dev/null; then
        test_pass
    else
        test_fail "legacy or v10 compatibility projection keys are missing"
    fi

    test_case "agent_status_output_files excludes failed providers"
    files="$(agent_status_output_files)"
    if [[ "$files" == *"codex.md"* && "$files" != *"agy.md"* ]]; then
        test_pass
    else
        test_fail "expected only usable output files, got: ${files:-<empty>}"
    fi

    test_case "render_agent_summary shows provider table"
    summary="$(render_agent_summary)"
    if [[ "$summary" == *"codex"* && "$summary" == *"agy"* && "$summary" == *"failed"* ]]; then
        test_pass
    else
        test_fail "expected provider status table, got: ${summary:-<empty>}"
    fi

    test_case "render_agent_summary reconciles stale running row from output file"
    running_file="$WORKSPACE_DIR/results/copilot-running.md"
    cat > "$running_file" <<'EOF'
# Agent: copilot

## Output
```
Provider produced a complete answer after the status ledger was written.
```

## Status: SUCCESS
EOF
    write_agent_status "copilot" "running" 100 0 "" 0 "$running_file" "researcher"
    summary="$(render_agent_summary)"
    copilot_row="$(printf '%s\n' "$summary" | grep '^copilot[[:space:]]*|' || true)"
    if [[ "$copilot_row" == *" ok"* && "$copilot_row" != *"running"* ]]; then
        test_pass
    else
        test_fail "expected stale running provider to reconcile from result file, got row: ${copilot_row:-<empty>}"
    fi

    test_case "agent_status_output_files includes stale running row with usable output"
    files="$(agent_status_output_files)"
    if [[ "$files" == *"copilot-running.md"* ]]; then
        test_pass
    else
        test_fail "expected usable stale running output to be listed, got: ${files:-<empty>}"
    fi

    test_case "agent_status_output_files excludes timed-out partial output"
    timeout_file="$WORKSPACE_DIR/results/timed-out-partial.md"
    printf '%s\n' 'partial provider output before timeout' > "$timeout_file"
    write_agent_status "timeout-provider" "timeout" 100 20 "Timed out before completion" 5000 "$timeout_file" "researcher"
    files="$(agent_status_output_files)"
    if [[ "$files" != *"timed-out-partial.md"* ]]; then
        test_pass
    else
        test_fail "timed-out partial output was incorrectly eligible for synthesis"
    fi

    test_case "classify_agent_output detects Codex closed stdin tool error"
    codex_empty_output="$WORKSPACE_DIR/results/codex-empty.out"
    codex_stderr="$WORKSPACE_DIR/results/codex-stderr.err"
    : > "$codex_empty_output"
    printf '%s\n' '2026-05-15T10:03:10Z ERROR codex_core::tools::router: error=write_stdin failed: stdin is closed for this session; rerun exec_command with tty=true to keep stdin open' > "$codex_stderr"
    classification="$(classify_agent_output "$codex_empty_output" 0 "codex" "$codex_stderr")"
    if [[ "$classification" == "failed:Codex tool stdin closed"* ]]; then
        test_pass
    else
        test_fail "expected Codex stdin-closed classification, got: ${classification:-<empty>}"
    fi

    test_case "classify_agent_output treats Codex stderr transcript as degraded"
    codex_stderr_transcript="$WORKSPACE_DIR/results/codex-stderr-transcript.err"
    : > "$codex_empty_output"
    cat > "$codex_stderr_transcript" <<'EOF'
OpenAI Codex v0.130.0
--------
assistant
## Worktree Changes
- src/app/page.tsx

## Verification
- npm test
# Completed: Tue May 19 15:06:36 CEST 2026
tokens used
12345
EOF
    classification="$(classify_agent_output "$codex_empty_output" 0 "codex" "$codex_stderr_transcript")"
    if [[ "$classification" == "degraded:Codex response captured on stderr" ]]; then
        test_pass
    else
        test_fail "expected Codex stderr transcript to be degraded, got: ${classification:-<empty>}"
    fi

    test_case "classify_agent_output keeps empty non-Codex output failed"
    classification="$(classify_agent_output "$codex_empty_output" 0 "agy" "$codex_stderr_transcript")"
    if [[ "$classification" == "failed:Empty output" ]]; then
        test_pass
    else
        test_fail "expected non-Codex empty output to fail, got: ${classification:-<empty>}"
    fi

    test_case "OCTOPUS_REQUIRE_ALL fails when any provider failed"
    set +e
    OCTOPUS_REQUIRE_ALL=true render_agent_summary >"$TEST_TMP_DIR/require-all.out" 2>/dev/null
    rc=$?
    set -e
    if [[ $rc -eq 78 ]]; then
        test_pass
    else
        test_fail "expected exit 78 when all providers required, got: $rc"
    fi

    test_case "a stalled seat counts as a failure under both summary policies"
    if (
        export OCTOPUS_RUN_ID=summary-stalled-seat
        write_agent_status codex ok 100 50 '' 1000 '' researcher completed-seat
        write_agent_status claude-sonnet stalled 100 0 'No observable progress' 2000 '' researcher stalled-seat
        for require_all in false true; do
            rc=0
            summary="$(OCTOPUS_REQUIRE_ALL="$require_all" render_agent_summary)" || rc=$?
            [[ "$summary" == *'1 of 2 agents failed'* && "$summary" == *'No observable progress'* ]] || exit 1
            if [[ "$require_all" == true ]]; then
                [[ "$rc" == 78 ]] || exit 1
            else
                [[ "$rc" == 0 ]] || exit 1
            fi
        done
    ); then test_pass; else test_fail "the summary missed a stalled provider"; fi

    seat_statuses() {
        printf '%s\n' "$1" | grep "^$2 " | awk -F '|' '{ gsub(/[^a-z]/, "", $2); print $2 }' | sort | paste -sd, -
    }

    test_case "a later seat of the same provider does not replace an earlier seat's result"
    export OCTOPUS_RUN_ID="multi-seat-run"
    seat_one="$WORKSPACE_DIR/results/claude-sonnet-probe-7-1.md"
    seat_three="$WORKSPACE_DIR/results/claude-sonnet-probe-7-3.md"
    printf 'partial output before timeout\n' > "$seat_one"
    printf 'complete probe answer\n' > "$seat_three"
    write_agent_status "claude-sonnet" "running" 100 0 "" 0 "$seat_one" "researcher"
    write_agent_status "claude-sonnet" "running" 100 0 "" 0 "$seat_three" "researcher" "spawn-probe-7-3"
    write_agent_status "claude-sonnet" "ok" 100 50 "" 557000 "$seat_three" "researcher" "spawn-probe-7-3"
    write_agent_status "claude-sonnet" "timeout" 100 0 "Timed out before completion" 603000 "$seat_one" "researcher"
    summary="$(render_agent_summary)"
    files="$(agent_status_output_files)"
    snapshot_statuses="$(jq -r '[.agents[].status] | sort | join(",")' "$WORKSPACE_DIR/runs/multi-seat-run/agents.json")"
    if [[ "$(seat_statuses "$summary" claude-sonnet)" == "ok,timeout" ]] && \
       [[ "$summary" == *"1 of 2 agents failed or timed out"* ]] && \
       [[ "$files" == "$seat_three" && "$snapshot_statuses" == "ok,timeout" ]]; then
        test_pass
    else
        test_fail "seat results collapsed per provider: rows=[$(seat_statuses "$summary" claude-sonnet)] files=[${files:-<none>}] snapshot=[$snapshot_statuses]"
    fi

    test_case "a filtered summary counts only the seats of that probe"
    write_agent_status "codex" "failed" 100 0 "Exit code 1" 1000 "$WORKSPACE_DIR/results/codex-probe-8-0.md" "researcher"
    write_agent_status "claude-sonnet" "ok" 100 50 "" 1000 "$WORKSPACE_DIR/results/sync-result-8.md" "synthesizer" "sync-probe-claude-sonnet-8"
    summary="$(render_agent_summary "-probe-7-")"
    if [[ "$(seat_statuses "$summary" claude-sonnet)" == "ok,timeout" ]] && \
       [[ "$summary" != *"codex"* && "$summary" == *"1 of 2 agents failed or timed out"* ]] && \
       [[ "$(seat_statuses "$(render_agent_summary)" claude-sonnet)" == "ok,ok,timeout" ]]; then
        test_pass
    else
        test_fail "filtered summary included other seats: $(tr '\n' ' ' <<< "$summary")"
    fi

    test_case "available-output count excludes timed-out partial files"
    summary="$(render_agent_summary "-probe-7-")"
    if [[ "$summary" == *"use 1 available outputs"* ]]; then
        test_pass
    else
        test_fail "expected only the completed seat to count: $summary"
    fi

    test_case "task-group summary retains a rejected prompt without an output file"
    write_agent_status "codex" "failed" 100 0 "Prompt exceeded context budget" 0 "" "researcher" "spawn-summary-budget-subtask-1"
    summary="$(render_agent_summary "summary-budget-subtask-")"
    if [[ "$summary" == *"codex"* && "$summary" == *"1 of 1 agents failed"* ]]; then
        test_pass
    else
        test_fail "output-less task failure disappeared: $summary"
    fi

    test_case "exact task selection excludes earlier same-provider seats"
    tasks="$(jq -nc --arg file "$seat_three" '[{id:"probe-7-3",output_file:$file}]')"
    summary="$(render_agent_summary "" "$tasks")"
    files="$(agent_status_output_files "" "$tasks")"
    if [[ "$(seat_statuses "$summary" claude-sonnet)" == ok && "$summary" != *codex* && "$files" == "$seat_three" ]]; then
        test_pass
    else
        test_fail "unrelated session seats entered exact task selection: $summary / $files"
    fi

    test_case "probe summaries count genuinely usable timeout output"
    partial="$WORKSPACE_DIR/results/codex-probe-partial-1.md"
    printf '## Output\nuseful partial research\n## Status: TIMEOUT\n' > "$partial"
    write_agent_status codex timeout 100 10 "Timed out" 1000 "$partial"
    summary="$(render_agent_summary '-probe-partial-' null probe)"
    if [[ "$summary" == *'use 1 available outputs'* ]]; then
        test_pass
    else
        test_fail "probe synthesis can use partial output that the summary did not count: $summary"
    fi

    test_case "exact task scope does not inherit a legacy failure through a reused path"
    write_agent_status codex failed 1 0 "old task" 0 "$seat_three" researcher
    summary="$(render_agent_summary "" "$tasks")"
    if [[ "$summary" != *codex* ]]; then test_pass; else test_fail "old seat entered current scope: $summary"; fi

    test_case "exact task scope rejects an earlier output for a reused task ID"
    foreign_tasks="$(jq -nc --arg file "$WORKSPACE_DIR/results/agy-probe-7-3.md" '[{id:"probe-7-3",output_file:$file}]')"
    summary="$(render_agent_summary '' "$foreign_tasks")"
    files="$(agent_status_output_files '' "$foreign_tasks")"
    if [[ "$summary" != *claude-sonnet* && -z "$files" ]]; then test_pass
    else test_fail "reused task inherited another provider's result: $summary / $files"; fi

    test_case "an output-less scope cannot inherit an earlier output-bearing row"
    empty_tasks='[{"id":"probe-7-3","output_file":""}]'
    files="$(agent_status_output_files '' "$empty_tasks")"
    if [[ -z "$files" ]]; then test_pass
    else test_fail "output-less scope inherited a saved result: $files"; fi

    test_case "seat-only filters retain the selected seat's usable output"
    files="$(agent_status_output_files 'spawn-probe-7-3')"
    if [[ "$files" == "$seat_three" ]]; then test_pass
    else test_fail "summary and output selector disagree on seat filter: $files"; fi

    test_case "exact output scopes retain genuinely output-less failures"
    empty_tasks='[{"id":"summary-budget-subtask-1","output_file":"/missing-current-output.md"}]'
    summary="$(render_agent_summary '' "$empty_tasks")"
    if [[ "$summary" == *'1 of 1 agents failed'* ]]; then test_pass
    else test_fail "output-less failure disappeared from current scope: $summary"; fi

    test_case "cancelled seats count as failures and enforce require-all"
    export OCTOPUS_RUN_ID=cancelled-summary
    write_agent_status codex cancelled 1 0 'Worker exited' 1 '' researcher spawn-cancelled
    cancelled_rc=0
    summary="$(OCTOPUS_REQUIRE_ALL=true render_agent_summary)" || cancelled_rc=$?
    if [[ "$cancelled_rc" == 78 && "$summary" == *'1 of 1 agents failed, timed out or were cancelled'* && "$summary" == *'⊘ cancelled'* ]]; then
        test_pass
    else test_fail "cancelled seat escaped the summary failure guard: rc=$cancelled_rc $summary"; fi

    test_case "budget helper and caller keep one rejected seat"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    get_provider_context_limit() { echo 1; }
    get_role_budget_proportion() { echo 100; }
    log() { :; }
    export OCTOPUS_RUN_ID=budget-identity OCTOPUS_OVERSIZE_STRATEGY=fail
    budget_rc=0
    enforce_context_budget 'too much context' '' codex probe spawn-budget-1 >/dev/null || budget_rc=$?
    write_agent_status codex failed 4 0 "Prompt exceeded context budget" 0 '' '' spawn-budget-1
    if [[ "$budget_rc" == 78 ]] && jq -e '.agents | length == 1' "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
        test_pass
    else test_fail "one rejection became multiple seats"; fi

    test_case "probe budget failure remains in its filtered summary"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"
    preflight_check() { :; }
    match_routing_rule() { :; }
    classify_task() { :; }
    apply_persona() { printf '%s' 'too much context'; }
    SUPPORTS_AGENT_TYPE_ROUTING=false OCTOPUS_PERSONA_PACKS=off
    RESULTS_DIR="$WORKSPACE_DIR/results" LOGS_DIR="$WORKSPACE_DIR/logs"
    probe_rc=0
    probe_single_agent codex perspective probe-budget-2 original >/dev/null || probe_rc=$?
    summary="$(render_agent_summary '-probe-budget-2')"
    if [[ "$probe_rc" == 78 && "$summary" == *'1 of 1 agents failed'* ]]; then test_pass
    else test_fail "probe rejection disappeared: $summary, rc=$probe_rc"; fi

    test_case "probe status rows use the canonical spawn seat ID"
    eval "$(sed -n '/^octo_spawn_contract_seat_id() {$/,/^}$/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
    export OCTOPUS_RUN_ID=probe-canonical-seat
    probe_rc=0
    probe_single_agent codex perspective 'probe-budget@3' original >/dev/null || probe_rc=$?
    if [[ "$probe_rc" == 78 ]] && jq -e --arg seat "$(octo_spawn_contract_seat_id 'probe-budget@3')" \
        '.agents | length == 1 and .[0].seat_id == $seat and $seat == "spawn-probe-budget_3"' \
        "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
        test_pass
    else
        test_fail "probe wrote a seat ID other than the contract seat, rc=$probe_rc"
    fi

    test_case "a probe environment failure records the canonical spawn seat ID"
    export OCTOPUS_RUN_ID=probe-env-seat
    probe_rc=0
    (
        enforce_context_budget() { printf '%s' "$1"; }
        get_agent_model() { printf '%s' gpt-test; }
        get_agent_command() { printf '%s' 'codex exec'; }
        validate_agent_command() { :; }
        record_agent_call() { :; }
        update_metrics() { :; }
        bridge_register_task() { :; }
        update_agent_status() { :; }
        build_provider_env() { return 1; }
        probe_single_agent codex perspective 'probe-env@4' original >/dev/null 2>&1
    ) || probe_rc=$?
    if [[ "$probe_rc" == 1 ]] && jq -e '.agents | length == 1 and .[0].seat_id == "spawn-probe-env_4" and
        .[0].reason == "Provider environment construction failed"' \
        "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
        test_pass
    else
        test_fail "probe environment failure lost its seat ID, rc=$probe_rc"
    fi

    test_case "a rejected synchronous call records one failed seat"
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    load_earned_skills() { :; }
    build_provider_context() { :; }
    run_contract_transition() { :; }
    octo_with_engineering_methods() { printf '%s' "$2"; }
    CODEX_SUBAGENT_PREAMBLE=''
    export OCTOPUS_RUN_ID=sync-budget-identity
    sync_rc=0
    run_agent_sync codex 'too much context' 1 researcher probe >/dev/null || sync_rc=$?
    summary="$(render_agent_summary)"
    if [[ "$sync_rc" == 78 && "$summary" == *'1 of 1 agents failed'* ]] &&
       jq -e '.agents | length == 1 and all(.seat_id | startswith("sync-"))' \
           "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.json" >/dev/null; then
        test_pass
    else test_fail "synchronous budget rejection counted multiple seats: $summary, rc=$sync_rc"; fi

    test_case "a truncated ledger does not abort a strict-shell summary caller"
    export OCTOPUS_RUN_ID=truncated-ledger
    mkdir -p "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID"
    printf '{"agent":' > "$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.jsonl"
    if bash -euo pipefail -c 'source "$1/scripts/lib/error-tracking.sh"; render_agent_summary >/dev/null; echo continued' \
        _ "$PROJECT_ROOT" > "$TEST_TMP_DIR/truncated-summary.out" 2>/dev/null && \
        [[ "$(cat "$TEST_TMP_DIR/truncated-summary.out")" == continued ]]; then
        test_pass
    else test_fail "summary aborted its caller on a truncated ledger"; fi

    for damaged_ledger in truncated trailing; do
        test_case "require-all rejects a $damaged_ledger ledger"
        export OCTOPUS_RUN_ID="require-all-$damaged_ledger"
        ledger="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.jsonl"
        mkdir -p "$(dirname "$ledger")"
        if [[ "$damaged_ledger" == trailing ]]; then
            write_agent_status codex failed 1 0 'Provider failed' 0 '' researcher spawn-damaged
        fi
        printf '{"agent":' >> "$ledger"
        summary_rc=0
        summary="$(OCTOPUS_REQUIRE_ALL=true render_agent_summary)" || summary_rc=$?
        if [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]]; then
            test_pass
        else
            test_fail "damaged ledger bypassed require-all: rc=$summary_rc $summary"
        fi

        test_case "optional agents continue with a warning for a $damaged_ledger ledger"
        summary_rc=0
        summary="$(OCTOPUS_REQUIRE_ALL=false render_agent_summary)" || summary_rc=$?
        if [[ "$summary_rc" == 0 && "$summary" == *'cannot read agent status ledger'* ]]; then
            test_pass
        else
            test_fail "damaged ledger failed optional continuation or lacked a warning: rc=$summary_rc $summary"
        fi
    done

    test_case "summary CLI separates ledger damage from optional provider failures"
    if (
        export CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/summary-cli-workspace"
        export OCTOPUS_RUN_ID=discover-summary-fixture OCTOPUS_REQUIRE_ALL=false
        WORKSPACE_DIR="$CLAUDE_PLUGIN_DATA"
        mkdir -p "$WORKSPACE_DIR"
        write_agent_status codex failed 1 0 'Provider failed' 0 '' researcher spawn-damaged
        summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary --require-readable)" || exit 1
        [[ "$summary" == *'1 of 1 agents failed'* ]] || exit 1
        ledger="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.jsonl"
        healthy=$(cat "$ledger")
        for row in '{"agent":"codex"}' '{"agent":"","status":"failed"}' '{"agent":"codex","status":9}'; do
            printf '%s\n%s\n' "$healthy" "$row" > "$ledger"
            summary_rc=0
            summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary --require-readable)" || summary_rc=$?
            [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
        done
        printf '%s\n{"agent":' "$healthy" > "$ledger"
        summary_rc=0
        summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary --require-readable)" || summary_rc=$?
        [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
        for summary_alias in agent-summary summary; do
            for leading_flag in --verbose --debug; do
                summary_rc=0
                summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" "$summary_alias" "$leading_flag" --require-readable)" || summary_rc=$?
                [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
                summary_rc=0
                summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" "$summary_alias" --require-readable "$leading_flag")" || summary_rc=$?
                [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
            done
        done
        summary_rc=0
        summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" --dir "$WORKSPACE_DIR" summary --require-readable)" || summary_rc=$?
        [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]]
    ); then test_pass; else test_fail "summary CLI conflated failed seats with a damaged ledger"; fi

    test_case "required summary CLI rejects non-JSON numbers and preserves quoted values"
    if (
        export CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/summary-cli-number-workspace"
        export OCTOPUS_RUN_ID=discover-summary-numbers OCTOPUS_REQUIRE_ALL=false
        dir="$CLAUDE_PLUGIN_DATA/runs/$OCTOPUS_RUN_ID"
        mkdir -p "$dir" || exit 1
        ledger="$dir/agents.jsonl"
        prefix='{"agent":"codex","status":"failed","reason":"NaN \" Infinity \\ 01","tokens_out":'
        suffix=',"duration_ms":1.25e+3}'
        printf '%s%s%s\n' "$prefix" 0 "$suffix" > "$ledger"
        summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary --require-readable)" || exit 1
        [[ "$summary" == *'1 of 1 agents failed'* ]] || exit 1
        for number in NaN nan Infinity -Infinity +Infinity 01 +1 1. .1; do
            printf '%s%s%s\n' "$prefix" "$number" "$suffix" > "$ledger"
            summary_rc=0
            summary="$(bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary --require-readable)" || summary_rc=$?
            [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
        done
        printf '%s\n' '{"agent":"codex","status":"ok","tokens_out":1}' > "$ledger"
        OCTOPUS_REQUIRE_ALL=true bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary || exit 1
        printf '%s\n' '{"agent":"codex","status":"ok","tokens_out":NaN}' > "$ledger"
        summary_rc=0
        summary="$(OCTOPUS_REQUIRE_ALL=true bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary)" || summary_rc=$?
        [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]]
    ); then test_pass; else test_fail "required summary accepted a non-JSON number or rejected a healthy ledger"; fi

    test_case "required ledger readability needs one agent status per JSONL line"
    if (
        export OCTOPUS_RUN_ID=discover-ledger-framing OCTOPUS_REQUIRE_ALL=false
        dir="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID"
        ledger="$dir/agents.jsonl"
        mkdir -p "$dir" || exit 1
        row='{"agent":"codex","status":"ok"}'
        printf '%s\r\n \t\r\n%s' "$row" "$row" > "$ledger"
        render_agent_summary "" null ledger --require-readable || exit 1
        for damaged in "$row $row" $'{"agent":"codex",\n"status":"ok"}'; do
            printf '%s\n' "$damaged" > "$ledger"
            render_agent_summary || exit 1
            summary_rc=0
            summary="$(render_agent_summary "" null ledger --require-readable)" || summary_rc=$?
            [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
        done
    ); then test_pass; else test_fail "required readability accepted a damaged JSONL record boundary"; fi

    test_case "required ledger readability rejects absent, empty and inaccessible data"
    if (
        export OCTOPUS_RUN_ID=discover-ledger-path OCTOPUS_REQUIRE_ALL=false
        dir="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID"
        ledger="$dir/agents.jsonl"
        failed_path_returns_78() {
            summary_rc=0
            summary="$(render_agent_summary "" null ledger --require-readable)" || summary_rc=$?
            [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]]
        }
        render_agent_summary || exit 1
        failed_path_returns_78 || exit 1
        mkdir -p "$dir"
        failed_path_returns_78 || exit 1
        : > "$ledger"
        failed_path_returns_78 || exit 1
        printf ' \n' > "$ledger"
        failed_path_returns_78 || exit 1
        printf '{"agent":"codex","status":"failed"}\n' > "$ledger"
        render_agent_summary "" null ledger --require-readable || exit 1
        chmod 000 "$dir"
        if [[ ! -x "$dir" ]]; then
            rc=0
            failed_path_returns_78 || rc=$?
            chmod 700 "$dir"
            [[ "$rc" == 0 ]] || exit 1
        else
            chmod 700 "$dir"
        fi
        rm -- "$ledger"
        mkdir "$ledger"
        failed_path_returns_78
    ); then test_pass; else test_fail "required readability accepted a ledger it could not inspect"; fi

    test_case "optional Discover summary validates its ledger without jq"
    if (
        export OCTOPUS_RUN_ID=discover-no-jq OCTOPUS_REQUIRE_ALL=false
        command() {
            if [[ "$*" == '-v jq' ]]; then return 1; fi
            builtin command "$@"
        }
        reason=$'ERROR: invalid value "x" in \\path\nNext line\twith a tab'
        output=$'results/a "quoted" \\name\n.md'
        role='research "review"'
        seat='spawn-\partial'
        write_agent_status codex ok 1 1 '' 0 '' researcher spawn-success
        write_agent_status claude failed 1 0 "$reason" 12 "$output" "$role" "$seat"
        ledger="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/agents.jsonl"
        cp "$ledger" "$TEST_TMP_DIR/healthy.jsonl"
        jq -es --arg reason "$reason" --arg output "$output" --arg role "$role" --arg seat "$seat" '
            length == 2 and (.[1] | .reason == $reason and .output_file == $output
                and .role == $role and .seat_id == $seat and .duration_ms == 12)
        ' "$ledger" >/dev/null || exit 1
        summary="$(render_agent_summary "" null ledger --require-readable)" || exit 1
        [[ "$summary" == *"$ledger"* ]] || exit 1

        # A provider diagnostic can end mid-character when truncated in the C locale.
        stderr="$TEST_TMP_DIR/discover-provider.stderr"
        for prefix_length in 238 239; do
            cp "$TEST_TMP_DIR/healthy.jsonl" "$ledger"
            printf 'ERROR: %0*d\303\251\n' "$prefix_length" 0 > "$stderr"
            truncated_reason=$(LC_ALL=C octo_failure_reason 1 '' "$stderr") || exit 1
            LC_ALL=C write_agent_status claude failed 1 0 "$truncated_reason" 0 '' researcher spawn-failure || exit 1
            render_agent_summary "" null ledger --require-readable || exit 1
        done

        row='{"agent":"codex","status":"ok"}'
        printf '%s\r\n \t\r\n%s' "$row" "$row" > "$ledger"
        render_agent_summary "" null ledger --require-readable || exit 1
        printf '%s\r%s\n' "$row" "$row" > "$ledger"
        summary_rc=0
        summary="$(render_agent_summary "" null ledger --require-readable)" || summary_rc=$?
        [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
        cp "$TEST_TMP_DIR/healthy.jsonl" "$ledger"
        for corrupt_row in '{"agent":' '[]' '{"agent":"codex","status":NaN}' $'{"agent":"codex","status":\303}'; do
            printf '%s\n' "$corrupt_row" >> "$ledger"
            summary_rc=0
            summary="$(render_agent_summary "" null ledger --require-readable)" || summary_rc=$?
            [[ "$summary_rc" == 78 && "$summary" == *'cannot read agent status ledger'* ]] || exit 1
            cp "$TEST_TMP_DIR/healthy.jsonl" "$ledger"
        done
        summary_rc=0
        summary="$(OCTOPUS_REQUIRE_ALL=true render_agent_summary "" null ledger --require-readable)" || summary_rc=$?
        [[ "$summary_rc" == 78 ]]
    ); then test_pass; else test_fail "no-jq summary rejected a healthy ledger or accepted damaged data"; fi

    # Exercise the CLI option contract of the installer's minimum jq version.
    # The installed jq evaluates filters; this shim rejects the post-1.5 option.
    test_case "scoped ledger readers work without jq's newer rawfile option"
    if (
        jq() {
            local arg
            for arg in "$@"; do
                [[ "$arg" != --rawfile ]] || return 2
            done
            command jq "$@"
        }
        export OCTOPUS_RUN_ID=jq-minimum-options
        output="$WORKSPACE_DIR/results/minimum-jq.md"
        printf 'complete answer\n' > "$output"
        write_agent_status codex ok 1 1 '' 0 "$output" researcher spawn-minimum
        scope="$(command jq -nc --arg file "$output" '[{id:"minimum",output_file:$file}]')"
        [[ "$(agent_status_output_files '' "$scope")" == "$output" ]] &&
        [[ "$(render_agent_summary '' "$scope")" == *codex* ]]
    ); then test_pass
    else test_fail "supported jq option set lost the scoped seat or its output"; fi

    for invalid_scope in '[' 'null []'; do
        test_case "ledger readers reject an invalid or multi-value task scope: $invalid_scope"
        export OCTOPUS_RUN_ID=jq-minimum-options
        selector_rc=0 summary_rc=0
        agent_status_output_files '' "$invalid_scope" >/dev/null 2>&1 || selector_rc=$?
        OCTOPUS_REQUIRE_ALL=true render_agent_summary '' "$invalid_scope" >/dev/null 2>&1 || summary_rc=$?
        if [[ "$selector_rc" -gt 1 && "$summary_rc" == 78 ]]; then test_pass
        else test_fail "invalid scope accepted: selector=$selector_rc summary=$summary_rc"; fi
    done
}


# These fixture variables are read by the sourced libraries.
# shellcheck disable=SC2034
agent_predicates() {
    ROUTING="$PROJECT_ROOT/scripts/lib/routing.sh"
    AGENT_SYNC="$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    MODEL_RESOLVER="$PROJECT_ROOT/scripts/lib/model-resolver.sh"

    test_case "is_claude_agent_type recognizes every Claude agent variant"
    # shellcheck source=/dev/null
    source "$ROUTING"
    if declare -f is_claude_agent_type >/dev/null 2>&1 && \
       is_claude_agent_type "claude" && \
       is_claude_agent_type "claude-sonnet" && \
       is_claude_agent_type "claude-opus" && \
       is_claude_agent_type "claude-opus-fast" && \
       is_claude_agent_type "claude-opus-legacy"; then
        test_pass
    else
        test_fail "Claude predicate did not accept all supported Claude agent variants"
    fi

    test_case "is_claude_agent_type rejects non-Claude and empty values"
    if ! is_claude_agent_type "" && \
       ! is_claude_agent_type "codex" && \
       ! is_claude_agent_type "gemini" && \
       ! is_claude_agent_type "my-claude-wrapper"; then
        test_pass
    else
        test_fail "Claude predicate accepted a non-Claude agent value"
    fi

    test_case "Agent Teams dispatch uses the shared Claude predicate"
    if awk '
        /should_use_agent_teams\(\)/, /^}/ {
            if ($0 ~ /is_claude_agent_type "\$agent_type"/) found=1
        }
        END { exit(found ? 0 : 1) }
    ' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "should_use_agent_teams does not use is_claude_agent_type"
    fi

    test_case "Claude agent availability uses the shared predicate for fast variants"
    # shellcheck source=/dev/null
    source "$MODEL_RESOLVER"
    # These predicate cases supply provider flags directly; real configuration
    # loading and fallback are covered by test-agy-workflow-routing.sh.
    load_providers_config() { :; }
    PROVIDER_CODEX_INSTALLED=false
    PROVIDER_CLAUDE_INSTALLED=false
    if ! is_agent_available_v2 "claude-opus-fast"; then
        PROVIDER_CLAUDE_INSTALLED=true
        if is_agent_available_v2 "claude-opus-fast"; then
            test_pass
        else
            test_fail "claude-opus-fast was unavailable despite Claude provider being installed"
        fi
    else
        test_fail "claude-opus-fast bypassed Claude provider availability"
    fi

    test_case "is_agent_available_v2 fails closed for a truly unknown agent name (#799)"
    if ! is_agent_available_v2 "some-future-provider-nobody-registered"; then
        test_pass
    else
        test_fail "Unknown agent type was reported available (fail-open regression)"
    fi

    test_case "is_agent_available_v2 grok arm defers to grok_is_available (#799)"
    grok_is_available() { return 0; }
    if is_agent_available_v2 "grok"; then
        grok_is_available() { return 1; }
        if ! is_agent_available_v2 "grok"; then
            test_pass
        else
            test_fail "grok reported available despite grok_is_available returning false"
        fi
    else
        test_fail "grok reported unavailable despite grok_is_available returning true"
    fi
    unset -f grok_is_available

    VIBE_PREDICATE_HOME="$TEST_TMP_DIR/vibe-predicate-home"
    mkdir -p "$VIBE_PREDICATE_HOME/.vibe"

    vibe_fixture_available() (
        vibe() { :; }
        resolve_provider_env() { return 1; }
        HOME="$VIBE_PREDICATE_HOME"
        if [[ "${1:-unset}" == "unset" ]]; then
            unset MISTRAL_API_KEY
        else
            export "MISTRAL_API_KEY=${1}"
        fi
        is_agent_available_v2 "${2:-vibe}"
    )

    test_case "is_agent_available_v2 accepts authenticated Vibe (#799)"
    if vibe_fixture_available "fixture-value" "vibe-research"; then
        test_pass
    else
        test_fail "authenticated Vibe was rejected"
    fi

    test_case "is_agent_available_v2 rejects missing and whitespace-only Vibe environment auth (#799)"
    rm -f "$VIBE_PREDICATE_HOME/.vibe/.env" "$VIBE_PREDICATE_HOME/.vibe/config.toml"
    if ! vibe_fixture_available && ! vibe_fixture_available "   "; then
        test_pass
    else
        test_fail "Vibe accepted missing or whitespace-only environment auth"
    fi

    test_case "is_agent_available_v2 rejects blank Vibe .env assignments (#799)"
    printf 'MISTRAL_API_KEY=\nMISTRAL_API_KEY=""\nMISTRAL_API_KEY="" # intentionally blank\n' > "$VIBE_PREDICATE_HOME/.vibe/.env"
    if ! vibe_fixture_available; then
        test_pass
    else
        test_fail "Vibe accepted a blank .env credential"
    fi
    rm -f "$VIBE_PREDICATE_HOME/.vibe/.env"

    test_case "is_agent_available_v2 rejects blank Vibe TOML assignments and comments (#799)"
    printf 'api_key = ""# intentionally blank\n' > "$VIBE_PREDICATE_HOME/.vibe/config.toml"
    if ! vibe_fixture_available; then
        test_pass
    else
        test_fail "Vibe accepted a quoted-empty TOML credential with an inline comment"
    fi

    test_case "is_agent_available_v2 preserves hash characters inside valid quoted Vibe auth (#799)"
    printf 'api_key = "fixture#value" # valid comment\n' > "$VIBE_PREDICATE_HOME/.vibe/config.toml"
    if vibe_fixture_available; then
        test_pass
    else
        test_fail "Vibe rejected a nonempty quoted credential containing a hash"
    fi

    atlascloud_fixture_available() (
        resolve_provider_env() { return 1; }
        unset ATLASCLOUD_API_KEY ATLASCLOUD_MODEL OCTOPUS_ATLASCLOUD_MODEL OPENAI_COMPAT_MODEL
        octo_fixture_value="fixture-value"
        export "ATLASCLOUD_API_KEY=${octo_fixture_value}"
        [[ "${1:-missing}" == "configured" ]] && export OCTOPUS_ATLASCLOUD_MODEL="vendor/model"
        is_agent_available_v2 "atlascloud"
    )

    test_case "is_agent_available_v2 rejects Atlas Cloud without a model (#799)"
    if ! atlascloud_fixture_available; then
        test_pass
    else
        test_fail "Atlas Cloud was accepted without a dispatchable model"
    fi

    test_case "is_agent_available_v2 accepts Atlas Cloud with API key and model (#799)"
    if atlascloud_fixture_available "configured"; then
        test_pass
    else
        test_fail "Atlas Cloud was rejected despite API key and model"
    fi

    cheaperinference_fixture_available() (
        resolve_provider_env() { return 1; }
        unset CHEAPER_INFERENCE_API_KEY CHEAPER_INFERENCE_MODEL OCTOPUS_CHEAPERINFERENCE_MODEL OPENAI_COMPAT_MODEL
        octo_fixture_value="fixture-value"
        export "CHEAPER_INFERENCE_API_KEY=${octo_fixture_value}"
        [[ "${1:-missing}" == "configured" ]] && export OCTOPUS_CHEAPERINFERENCE_MODEL="gpt-5.4-mini"
        is_agent_available_v2 "cheaperinference"
    )

    test_case "is_agent_available_v2 rejects Cheaper Inference without a model"
    if ! cheaperinference_fixture_available; then
        test_pass
    else
        test_fail "Cheaper Inference was accepted without a dispatchable model"
    fi

    test_case "is_agent_available_v2 accepts Cheaper Inference with API key and model"
    if cheaperinference_fixture_available "configured"; then
        test_pass
    else
        test_fail "Cheaper Inference was rejected despite API key and model"
    fi

    uberllm_fixture_available() (
        resolve_provider_env() { return 1; }
        unset UBERLLM_API_KEY UBERLLM_MODEL OCTOPUS_UBERLLM_MODEL OPENAI_COMPAT_MODEL
        octo_fixture_value="fixture-value"
        export "UBERLLM_API_KEY=${octo_fixture_value}"
        [[ "${1:-missing}" == "configured" ]] && export OCTOPUS_UBERLLM_MODEL="deepseek/deepseek-v4-flash"
        is_agent_available_v2 "uberllm"
    )

    test_case "is_agent_available_v2 rejects UberLLM without a model"
    if ! uberllm_fixture_available; then
        test_pass
    else
        test_fail "UberLLM was accepted without a dispatchable model"
    fi

    test_case "is_agent_available_v2 accepts UberLLM with API key and model"
    if uberllm_fixture_available "configured"; then
        test_pass
    else
        test_fail "UberLLM was rejected despite API key and model"
    fi

    test_case "standalone resolver availability does not invoke an undefined loader"
    octo_fixture_value="fixture-value"
    standalone_rc=0
    standalone_out="$(env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR" \
        "ANTHROPIC_API_KEY=${octo_fixture_value}" bash -e -c '
            source "$1"
            PROVIDER_CODEX_INSTALLED=false
            is_agent_available_v2 anthropic-api
            printf "available\n"
        ' _ "$MODEL_RESOLVER" 2>"$TEST_TMP_DIR/standalone-provider.stderr")" || standalone_rc=$?
    if [[ "$standalone_rc" -eq 0 && "$standalone_out" == "available" && \
          ! -s "$TEST_TMP_DIR/standalone-provider.stderr" ]]; then
        test_pass
    else
        test_fail "standalone resolver failed: rc=$standalone_rc out=[$standalone_out]"
    fi
}


agent_teams_bridge() {
    PLUGIN_DIR="$PROJECT_ROOT"
    BRIDGE="$PLUGIN_DIR/scripts/agent-teams-bridge.sh"
    DOCTOR="$PLUGIN_DIR/scripts/lib/doctor.sh"
    ALL_SRC="$TEST_TMP_DIR/bridge-sources.sh"
    cat "$PLUGIN_DIR/scripts/orchestrate.sh" "$PLUGIN_DIR/scripts/lib/"*.sh "$BRIDGE" > "$ALL_SRC" 2>/dev/null


    pass() { test_case "$1"; test_pass; }
    fail() { test_case "$1"; test_fail "${2:-$1}"; }
    suite() { echo ""; echo "━━━ $1 ━━━"; }

    # ── 1. Enable Gate (static analysis) ─────────────────────────────────────────
    suite "Enable Gate"

    if grep -q 'CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS' "$BRIDGE"; then
      pass "bridge_is_enabled checks CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS"
    else
      fail "bridge_is_enabled checks CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS" "env var not referenced"
    fi

    if grep -q 'SUPPORTS_AGENT_TEAMS_BRIDGE' "$BRIDGE"; then
      pass "bridge_is_enabled checks SUPPORTS_AGENT_TEAMS_BRIDGE"
    else
      fail "bridge_is_enabled checks SUPPORTS_AGENT_TEAMS_BRIDGE" "flag not referenced"
    fi

    # Verify the auto case returns 1 when flag is false
    if grep -A3 'auto)' "$BRIDGE" | grep -q 'return 1\||| return 1'; then
      pass "auto case returns 1 when flag is false"
    else
      fail "auto case returns 1 when flag is false" "missing return 1"
    fi

    # ── 2. Nested Team Guard ─────────────────────────────────────────────────────
    suite "Nested Team Guard"

    if grep -q 'nested team\|nested.*guard\|Cannot create nested' "$BRIDGE"; then
      pass "bridge_init_ledger has nested team guard"
    else
      fail "bridge_init_ledger has nested team guard" "no nested guard found"
    fi

    if grep -A15 '^_bridge_ledger_is_live()' "$BRIDGE" | grep -q 'running'; then
      pass "Guard checks for running status"
    else
      fail "Guard checks for running status" "no running check"
    fi

    # ── 3. Task Dependencies ─────────────────────────────────────────────────────
    suite "Task Dependencies"

    if grep -q 'depends_on' "$BRIDGE"; then
      pass "bridge_register_task has depends_on parameter"
    else
      fail "bridge_register_task has depends_on parameter" "not found"
    fi

    if grep -q 'bridge_is_task_unblocked' "$BRIDGE"; then
      pass "bridge_is_task_unblocked function exists"
    else
      fail "bridge_is_task_unblocked function exists" "not found"
    fi

    # Verify depends_on is split into array in jq
    if grep 'split.*","' "$BRIDGE" | grep -q 'deps'; then
      pass "depends_on parsed as comma-separated into array"
    else
      fail "depends_on parsed as comma-separated into array" "no split found"
    fi

    # Verify unblocked check looks at completed status
    if grep -A15 'bridge_is_task_unblocked' "$BRIDGE" | grep -q '"completed"'; then
      pass "Unblocked check verifies completed status"
    else
      fail "Unblocked check verifies completed status" "no completed check"
    fi

    # ── 4. Shutdown Protocol ─────────────────────────────────────────────────────
    suite "Shutdown Protocol"

    if grep -q 'bridge_shutdown_teammate' "$BRIDGE"; then
      pass "bridge_shutdown_teammate function exists"
    else
      fail "bridge_shutdown_teammate function exists" "not found"
    fi

    if grep -A8 'bridge_shutdown_teammate' "$BRIDGE" | grep -q 'shutting_down'; then
      pass "Shutdown sets status to shutting_down"
    else
      fail "Shutdown sets status to shutting_down" "no status transition"
    fi

    # ── 5. Cleanup Warning ───────────────────────────────────────────────────────
    suite "Cleanup Warning"

    if grep -A15 'bridge_cleanup' "$BRIDGE" | grep -q 'still running'; then
      pass "bridge_cleanup warns about running tasks"
    else
      fail "bridge_cleanup warns about running tasks" "no warning"
    fi

    if grep -A15 'bridge_cleanup' "$BRIDGE" | grep -q 'archive'; then
      pass "bridge_cleanup archives ledger"
    else
      fail "bridge_cleanup archives ledger" "no archive logic"
    fi

    # ── 6. Native Team Discovery ─────────────────────────────────────────────────
    suite "Native Team Discovery"

    if grep -q 'bridge_discover_native_team' "$BRIDGE"; then
      pass "bridge_discover_native_team function exists"
    else
      fail "bridge_discover_native_team function exists" "not found"
    fi

    if grep -A10 'bridge_discover_native_team' "$BRIDGE" | grep -q 'claude/teams'; then
      pass "Discovery reads from ~/.claude/teams/"
    else
      fail "Discovery reads from ~/.claude/teams/" "wrong path"
    fi

    if grep -A10 'bridge_discover_native_team' "$BRIDGE" | grep -q 'config.json'; then
      pass "Discovery reads config.json"
    else
      fail "Discovery reads config.json" "not reading config"
    fi

    # ── 7. Doctor Tips ────────────────────────────────────────────────────────────
    suite "Doctor Tips"

    if grep -q 'CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS' "$DOCTOR"; then
      pass "Doctor checks agent teams env var"
    else
      fail "Doctor checks agent teams env var" "not in doctor.sh"
    fi

    if grep -q 'agent-teams-disabled' "$DOCTOR"; then
      pass "Doctor has agent-teams-disabled tip"
    else
      fail "Doctor has agent-teams-disabled tip" "missing tip ID"
    fi

    # ── 8. Ledger Lifecycle (functional, requires jq) ────────────────────────────
    suite "Ledger Lifecycle (functional)"

    if ! command -v jq &>/dev/null; then
      test_case "Agent Teams ledger lifecycle"
      test_skip "jq not available"
    else
      BRIDGE_TEST_DIR="$TEST_TMP_DIR/bridge-ledger"
      mkdir -p "$BRIDGE_TEST_DIR"
      export SUPPORTS_AGENT_TEAMS_BRIDGE=true
      export OCTOPUS_AGENT_TEAMS_BRIDGE=enabled

      # Need a log function stub before sourcing
      log() { :; }
      export -f log

      # Source the bridge (it's source-safe), then override paths
      # shellcheck source=/dev/null
      source "$BRIDGE"
      _BRIDGE_DIR="$BRIDGE_TEST_DIR"
      _BRIDGE_LEDGER="$BRIDGE_TEST_DIR/task-ledger.json"

      # Test init
      bridge_init_ledger "test-workflow" "test-group"
      if [[ -f "$_BRIDGE_LEDGER" ]] && jq -e '.workflow == "test-workflow"' "$_BRIDGE_LEDGER" >/dev/null 2>&1; then
        pass "bridge_init_ledger creates valid JSON"
      else
        fail "bridge_init_ledger creates valid JSON" "file missing or invalid"
      fi

      # Test nested guard
      if bridge_init_ledger "nested" "nested-group" 2>/dev/null; then
        fail "Nested guard prevents double init" "init succeeded when running ledger exists"
      else
        pass "Nested guard prevents double init"
      fi

      # Test register task with dependencies
      bridge_register_task "task-1" "codex" "probe" "researcher" ""
      bridge_register_task "task-2" "gemini" "probe" "researcher" "task-1"

      if jq -e '.tasks["task-2"].depends_on == ["task-1"]' "$_BRIDGE_LEDGER" >/dev/null 2>&1; then
        pass "Task registered with depends_on array"
      else
        fail "Task registered with depends_on array" "$(jq '.tasks["task-2"].depends_on' "$_BRIDGE_LEDGER" 2>/dev/null)"
      fi

      # Test unblocked check — task-1 is running, task-2 depends on it
      if bridge_is_task_unblocked "task-2"; then
        fail "Blocked task reports as blocked" "task-2 should be blocked (task-1 running)"
      else
        pass "Blocked task reports as blocked"
      fi

      # Complete task-1, check task-2 is now unblocked
      bridge_mark_task_complete "task-1" "completed"
      if bridge_is_task_unblocked "task-2"; then
        pass "Unblocked after dependency completes"
      else
        fail "Unblocked after dependency completes" "task-2 still blocked"
      fi

      # Test shutdown
      bridge_shutdown_teammate "task-2"
      task2_status=""
      task2_status=$(jq -r '.tasks["task-2"].status' "$_BRIDGE_LEDGER" 2>/dev/null)
      if [[ "$task2_status" == "shutting_down" ]]; then
        pass "Shutdown sets status correctly"
      else
        fail "Shutdown sets status correctly" "status=$task2_status"
      fi

      # Test workflow status
      wf_status=""
      wf_status=$(bridge_get_workflow_status 2>/dev/null)
      if echo "$wf_status" | jq -e '.total_tasks == 2' >/dev/null 2>&1; then
        pass "Workflow status reports correct task count"
      else
        fail "Workflow status reports correct task count" "$wf_status"
      fi

      # Test agent ID round-trip
      bridge_store_agent_id "task-1" "agent-abc123"
      retrieved=""
      retrieved=$(bridge_get_agent_id "task-1" 2>/dev/null)
      if [[ "$retrieved" == "agent-abc123" ]]; then
        pass "Agent ID store/get round-trip"
      else
        fail "Agent ID store/get round-trip" "got=$retrieved"
      fi

      # Test cleanup
      bridge_cleanup
      if [[ -d "$BRIDGE_TEST_DIR/history" ]]; then
        pass "Cleanup archives to history/"
      else
        fail "Cleanup archives to history/" "no history dir"
      fi

      rm -rf "$BRIDGE_TEST_DIR"
    fi
}


# These fixture variables are read by the sourced libraries.
# shellcheck disable=SC2034
claude_seat_smoke() {
    log() { :; }

    WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
    HOME="$TEST_TMP_DIR/home"
    FAKE_BIN_DIR="$TEST_TMP_DIR/bin"
    mkdir -p "$WORKSPACE_DIR" "$HOME" "$FAKE_BIN_DIR"
    CLAUDE_CALLS="$TEST_TMP_DIR/claude-calls"
    PREFLIGHT_CACHE_TTL=3600

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/smoke.sh"

    secure_tempfile() { mktemp "$TEST_TMP_DIR/${1:-tmp}.XXXXXX"; }
    run_with_timeout() {
        local timeout="$1" arg
        shift
        for arg in "$@"; do
            if [[ "$arg" == "$FAKE_BIN_DIR/claude" ]]; then
                printf '%s|%s\n' "$timeout" "$arg" >> "$TEST_TMP_DIR/timeout-calls"
            fi
        done
        "$@"
    }
    cache_status() { sed -n '3p' "$SMOKE_TEST_CACHE_FILE" 2>/dev/null; }
    get_agent_model() { echo "claude-test"; }
    get_agent_command() {
        case "$1" in
            claude-sonnet) echo "$FAKE_BIN_DIR/claude --print" ;;
            codex) echo "$FAKE_BIN_DIR/codex exec -" ;;
        esac
    }

    cat > "$FAKE_BIN_DIR/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo ok
EOF
    chmod +x "$FAKE_BIN_DIR/codex"

    write_fake_claude() {
        local body="$1"
        cat > "$FAKE_BIN_DIR/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null
echo called >> "$CLAUDE_CALLS"
$body
EOF
        chmod +x "$FAKE_BIN_DIR/claude"
    }

    run_smoke() {
        rm -f "$SMOKE_TEST_CACHE_FILE"
        run_smoke_with_cache true
    }

    run_smoke_with_cache() {
        rm -f "$CLAUDE_CALLS"
        rm -f "$(octo_quota_dead_file)" 2>/dev/null || true
        smoke_status=0
        smoke_output="$(PATH="$FAKE_BIN_DIR:/usr/bin:/bin" provider_smoke_test "${1:-false}" 2>&1)" || smoke_status=$?
    }

    SKIP_SMOKE_TEST=false
    VERBOSE=false
    RED="" GREEN="" YELLOW="" CYAN="" DIM="" NC=""
    unset OCTO_ALLOWED_PROVIDERS OCTOPUS_CLAUDE_BIN CLAUDE_CODE_REMOTE OCTOPUS_REMOTE_SESSION OCTOPUS_SKIP_PROVIDER_PROBES

    write_fake_claude 'echo "Failed to authenticate: OAuth session expired and could not be refreshed"; exit 1'
    run_smoke

    test_case "a logged-out Claude CLI fails the smoke test even when codex passes"
    if [[ "$smoke_status" -ne 0 ]] && [[ -s "$CLAUDE_CALLS" ]] && [[ "$(cache_status)" == "1" ]]; then
        test_pass
    else
        test_fail "expected a failing smoke test after the Claude CLI call (status=$smoke_status)"
    fi

    test_case "the Claude auth failure names the login fix"
    if [[ "$smoke_output" == *"Claude: Authentication failed"* ]] && [[ "$smoke_output" == *"claude auth login"* ]]; then
        test_pass
    else
        test_fail "smoke output did not report the Claude auth failure: $smoke_output"
    fi

    write_fake_claude 'echo ok'
    OCTOPUS_CLAUDE_SMOKE_TIMEOUT=7
    run_smoke
    unset OCTOPUS_CLAUDE_SMOKE_TIMEOUT

    test_case "the configured Claude smoke timeout reaches its provider subprocess"
    if grep -Fxq "7|$FAKE_BIN_DIR/claude" "$TEST_TMP_DIR/timeout-calls"; then
        test_pass
    else
        test_fail "the configured timeout did not reach Claude"
    fi

    test_case "an authenticated Claude CLI passes alongside codex"
    if [[ "$smoke_status" -eq 0 ]] && [[ -s "$CLAUDE_CALLS" ]] && [[ "$(cache_status)" == "0" ]]; then
        test_pass
    else
        test_fail "expected a passing smoke test (status=$smoke_status): $smoke_output"
    fi

    write_fake_claude 'exit 124'
    run_smoke

    test_case "a Claude CLI timeout stays degraded instead of failing the run"
    if [[ "$smoke_status" -eq 0 ]] && [[ -s "$CLAUDE_CALLS" ]]; then
        test_pass
    else
        test_fail "a Claude timeout aborted the smoke test (status=$smoke_status): $smoke_output"
    fi

    write_fake_claude 'echo "Failed to authenticate"; exit 1'
    OCTO_ALLOWED_PROVIDERS="codex"
    run_smoke
    unset OCTO_ALLOWED_PROVIDERS

    test_case "the Claude CLI is not called when the allowlist excludes Claude"
    if [[ "$smoke_status" -eq 0 ]] && [[ ! -e "$CLAUDE_CALLS" ]]; then
        test_pass
    else
        test_fail "Claude was smoke tested despite OCTO_ALLOWED_PROVIDERS=codex (status=$smoke_status)"
    fi

    rm -f "$SMOKE_TEST_CACHE_FILE"
    OCTO_ALLOWED_PROVIDERS="codex"
    run_smoke_with_cache
    unset OCTO_ALLOWED_PROVIDERS
    cached_without_claude="$(cache_status)"
    run_smoke_with_cache

    test_case "a success cached without Claude does not skip the Claude check once Claude is allowed"
    if [[ "$cached_without_claude" == "0" ]] && [[ "$smoke_status" -ne 0 ]] && [[ -s "$CLAUDE_CALLS" ]]; then
        test_pass
    else
        test_fail "the cached codex-only success was reused for a Claude-enabled run (cached=$cached_without_claude status=$smoke_status)"
    fi

    write_fake_claude 'exit 124'
    mv "$FAKE_BIN_DIR/codex" "$TEST_TMP_DIR/codex.off"
    OCTO_ALLOWED_PROVIDERS="claude"
    run_smoke
    unset OCTO_ALLOWED_PROVIDERS
    mv "$TEST_TMP_DIR/codex.off" "$FAKE_BIN_DIR/codex"

    test_case "a Claude CLI timeout stays degraded when Claude is the only provider"
    if [[ "$smoke_status" -eq 0 ]] && [[ -s "$CLAUDE_CALLS" ]] && [[ "$(cache_status)" == "0" ]]; then
        test_pass
    else
        test_fail "a Claude-only timeout failed the smoke test (status=$smoke_status cache=$(cache_status)): $smoke_output"
    fi
}

run_group summary_ledger
run_group agent_predicates
run_group agent_teams_bridge
run_group claude_seat_smoke

test_summary
