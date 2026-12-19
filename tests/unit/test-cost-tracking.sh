#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Cost tracking
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Contract tests for one reconciled usage record per provider call.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "reconciled provider usage lifecycle"

WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
# shellcheck disable=SC2034
DRY_RUN=false
# shellcheck disable=SC2034
SUPPORTS_ACCOUNT_ENV_VARS=false
log() { :; }
get_model_pricing() { printf '%s\n' "1.00:2.00"; }
is_api_based_provider() { [[ "$1" == codex-api ]]; }
init_usage_tracking
: > "${USAGE_FILE}.log"

test_case "reservation and actual completion reconcile to one call"
call_id="$(record_agent_start codex-api gpt-test abc lifecycle)"
record_agent_call codex-api gpt-test abc lifecycle reviewer 0 "$call_id"
record_agent_complete "$call_id" codex-api gpt-test "" lifecycle 300 0 25 100 200
report="$(generate_usage_json)"
if jq -e --arg id "$call_id" '
    .totals.calls == 1 and .totals.tokens == 300 and
    (.calls | length) == 1 and .calls[0].call_id == $id and
    .calls[0].state == "completed" and .calls[0].usage_source == "actual" and
    .calls[0].input_tokens == 100 and .calls[0].output_tokens == 200
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "estimate and actual usage were added instead of reconciled: $report"
fi

test_case "duplicate completion is idempotent"
record_agent_complete "$call_id" codex-api gpt-test "" lifecycle 999 0 99 333 666
report="$(generate_usage_json)"
if jq -e --arg id "$call_id" '
    [.calls[] | select(.call_id == $id)] | length == 1 and
    .[0].total_tokens == 300
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "duplicate completion changed or duplicated terminal usage"
fi

test_case "a provider retry remains one logical call"
if [[ "$(jq -r --arg id "$call_id" '[.calls[] | select(.call_id == $id)] | length' <<<"$report")" == 1 ]]; then
  test_pass
else
  test_fail "retry accounting created more than one logical call"
fi

test_case "completion without native metrics terminalizes with measured estimates"
estimated_id="$(record_agent_start codex-api gpt-test estimate estimated-phase)"
record_agent_call codex-api gpt-test estimate estimated-phase reviewer 0 "$estimated_id"
record_agent_complete "$estimated_id" codex-api gpt-test "provider output" estimated-phase
report="$(generate_usage_json)"
if jq -e --arg id "$estimated_id" '
    .calls[] | select(.call_id == $id) |
    .state == "completed" and .usage_source == "estimated-output" and
    .input_tokens == 2 and .output_tokens == 4 and .total_tokens == 6
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "completion without native usage remained reserved"
fi

test_case "failed call retains one estimated reservation"
failed_id="$(record_agent_start codex-api gpt-test failure failure-phase)"
record_agent_call codex-api gpt-test failure failure-phase implementer 0 "$failed_id"
record_agent_failure "$failed_id" 17 "provider failed"
report="$(generate_usage_json)"
if jq -e --arg id "$failed_id" '
    [.calls[] | select(.call_id == $id)] | length == 1 and
    .[0].state == "failed" and .[0].usage_source == "estimated" and
    .[0].failure_reason == "provider failed"
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "failed call lost or duplicated its reservation: $report"
fi

test_case "completion without role preserves the reserved role"
terminal_log="$TEST_TMP_DIR/completed-role.jsonl"
python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" append \
  --file "$terminal_log" --state reserved --call-id completed-role \
  --agent codex-api --model gpt-test --phase lifecycle --role reviewer \
  --input-tokens 1 --output-tokens 2 --total-tokens 3 \
  --usage-source estimated --cost 0.000005 --cost-status estimated
python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" append \
  --file "$terminal_log" --state completed --call-id completed-role \
  --agent codex-api --model gpt-test --phase lifecycle \
  --input-tokens 10 --output-tokens 20 --total-tokens 30 \
  --usage-source actual --cost 0.25 --cost-status actual
terminal_report="$(python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" report --file "$terminal_log")"
if jq -e '
    .calls[0].state == "completed" and .calls[0].role == "reviewer" and
    .calls[0].total_tokens == 30 and .calls[0].cost_usd == 0.25
  ' <<< "$terminal_report" >/dev/null; then
  test_pass
else
  test_fail "completion erased its reserved role: $terminal_report"
fi

test_case "aborted terminal events retain reported billed usage"
terminal_log="$TEST_TMP_DIR/aborted-usage.jsonl"
for state in failed cancelled timeout; do
  python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" append \
    --file "$terminal_log" --state reserved --call-id "aborted-$state" \
    --agent codex-api --model gpt-test --phase lifecycle --role reviewer \
    --input-tokens 1 --output-tokens 2 --total-tokens 3 \
    --usage-source estimated --cost 0.000005 --cost-status estimated
  python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" append \
    --file "$terminal_log" --state "$state" --call-id "aborted-$state" \
    --agent codex-api --model gpt-test --phase lifecycle \
    --input-tokens 10 --output-tokens 20 --total-tokens 30 \
    --usage-source actual --cost 0.25 --cost-status actual --duration-ms 50 \
    --failure-reason "$state by provider"
done
terminal_report="$(python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" report --file "$terminal_log")"
if jq -e '
    .totals.tokens == 90 and .totals.cost_usd == 0.75 and
    ([.calls[] | select(
      .role == "reviewer" and .usage_source == "actual" and
      .input_tokens == 10 and .output_tokens == 20 and .total_tokens == 30 and
      .cost_usd == 0.25 and .cost_status == "actual" and .duration_ms == 50
    )] | length) == 3
  ' <<< "$terminal_report" >/dev/null; then
  test_pass
else
  test_fail "aborted calls lost reported billed usage: $terminal_report"
fi

test_case "native cached and reasoning components remain distinct and priced via cache tariff"
cached_id="$(record_agent_start codex-api gpt-test cache cache-phase)"
record_agent_call codex-api gpt-test cache cache-phase reviewer 0 "$cached_id"
record_agent_complete "$cached_id" codex-api gpt-test "" cache-phase \
  190 0 12 100 50 20 10 10
report="$(generate_usage_json)"
if jq -e --arg id "$cached_id" '
    .calls[] | select(.call_id == $id) |
    .input_tokens == 100 and .cached_input_tokens == 20 and
    .cache_write_tokens == 10 and .output_tokens == 50 and
    .reasoning_tokens == 10 and .cost_usd == 0.00024 and
    .cost_status == "actual"
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "cached-token components were flattened or mispriced: $report"
fi

test_case "legacy pipe rows remain readable with malformed fields explicit"
printf '%s\n' '2026-01-01T00:00:00Z|legacy|old-model|old-phase|role|10|20|30|0.25|not-a-number|legacy-id' >> "${USAGE_FILE}.log"
report="$(generate_usage_json)"
if jq -e '
    .calls[] | select(.call_id == "legacy-id") |
    .state == "legacy" and .duration_ms == null and
    .billing_mode == "unknown" and .tariff_version == null
  ' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "legacy compatibility produced invalid or misleading fields: $report"
fi

test_case "JSON export is strict and totals count reconciled calls"
if jq -e '.totals.calls == 5 and (.calls | length) == 5' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "strict JSON export or reconciled total failed: $report"
fi

test_case "concurrent reservations remain valid and distinct"
for index in $(seq 1 20); do
  python3 "$PROJECT_ROOT/scripts/helpers/usage-ledger.py" append \
    --file "${USAGE_FILE}.log" --state reserved --call-id "parallel-$index" \
    --agent codex-api --model gpt-test --phase parallel --role reviewer \
    --input-tokens 1 --output-tokens 2 --total-tokens 3 \
    --usage-source estimated --cost 0.000005 --cost-status estimated \
    --billing-mode api --tariff-version test &
done
wait
report="$(generate_usage_json)"
if jq -e '.totals.calls == 25 and ([.calls[].call_id | select(startswith("parallel-"))] | length) == 20' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "concurrent JSONL appends were lost or interleaved"
fi

test_summary
)
group_status=$?
set -e
record_group cost-tracking "$group_status"

# Cost mode toggle
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Regression coverage for persistent cost-mode selection and quick toggle commands.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Cost mode quick toggles"

# Host configuration must not override the isolated providers.json fixture.
unset OCTOPUS_COST_MODE

MODEL_CONFIG="$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"
MODEL_RESOLVER="$PROJECT_ROOT/scripts/lib/model-resolver.sh"
PLUGIN_MANIFEST="$PROJECT_ROOT/.claude-plugin/plugin.json"
TEST_HOME="$TEST_TMP_DIR/home"
CONFIG_FILE="$TEST_HOME/.claude-octopus/config/providers.json"
mkdir -p "$TEST_HOME"

run_model_config() {
    env "HOME=${TEST_HOME}" "USER=octo-cost-mode-test" \
        "CLAUDE_CODE_SESSION=cost-mode-test" "$MODEL_CONFIG" "$@"
}

run_model_config_with_path() {
    local command_path="$1"
    shift
    env "HOME=${TEST_HOME}" "USER=octo-cost-mode-test" \
        "CLAUDE_CODE_SESSION=cost-mode-test" \
        "PATH=${command_path}" "OCTOPUS_TEST_REAL_JQ=$(command -v jq)" \
        "$MODEL_CONFIG" "$@"
}

resolve_codex_model() {
    local env_mode="${1:-}"
    env "HOME=${TEST_HOME}" "USER=octo-cost-mode-test" \
        "CLAUDE_CODE_SESSION=cost-mode-test-${RANDOM}" \
        "OCTOPUS_COST_MODE=${env_mode}" bash -c '
            if [[ -z "$OCTOPUS_COST_MODE" ]]; then
                unset OCTOPUS_COST_MODE
            fi
            log() { :; }
            source "$1"
            resolve_octopus_model codex codex
        ' _ "$MODEL_RESOLVER"
}

test_case "retired quick mode commands are removed and replaced by model-config"
missing=""
for mode in budget standard premium; do
    command_file="$PROJECT_ROOT/commands/${mode}-mode.md"
    cursor_file="$PROJECT_ROOT/.cursor-plugin/commands/octo-${mode}-mode.md"
    [[ ! -f "$command_file" ]] || missing+="retired $command_file still exists"$'\n'
    [[ ! -f "$cursor_file" ]] || missing+="retired $cursor_file still exists"$'\n'
    if jq -e --arg path "./commands/${mode}-mode.md" '.commands | index($path) != null' \
        "$PLUGIN_MANIFEST" >/dev/null 2>&1; then
        missing+="manifest still includes retired ${mode}-mode"$'\n'
    fi
done
if [[ ! -f "$PROJECT_ROOT/commands/model-config.md" ]] ||
   ! grep -q "octo-model-config.sh" "$PROJECT_ROOT/commands/model-config.md"; then
    missing+="model-config command missing shared helper reference"$'\n'
fi
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "$missing"
fi

test_case "command compatibility registry advertises v12 migration for retired cost-mode commands"
missing_notice=""
compat_file="$PROJECT_ROOT/config/command-compatibility.json"
for mode in budget standard premium; do
    if ! jq -e --arg cmd "${mode}-mode" '.removed_in_v12[$cmd].replacement | length > 0' \
        "$compat_file" >/dev/null 2>&1; then
        missing_notice+="missing v12 migration notice for /octo:${mode}-mode in command-compatibility.json"$'\n'
    fi
done
if [[ -z "$missing_notice" ]]; then
    test_pass
else
    test_fail "$missing_notice"
fi

test_case "cost-mode persists budget selection in providers.json"
if run_model_config cost-mode budget >/dev/null &&
   [[ "$(jq -r '.cost_mode' "$CONFIG_FILE")" == "budget" ]]; then
    test_pass
else
    test_fail "cost-mode budget did not persist .cost_mode=budget"
fi

test_case "cost-mode status reports the persisted source"
status_output="$(run_model_config cost-mode status 2>&1 || true)"
if [[ "$status_output" == *"budget"* && "$status_output" == *"providers.json"* ]]; then
    test_pass
else
    test_fail "status did not report persisted budget mode and source: $status_output"
fi

test_case "invalid cost mode fails without changing the saved selection"
before="$(jq -r '.cost_mode // "missing"' "$CONFIG_FILE" 2>/dev/null || printf 'missing\n')"
if run_model_config cost-mode unlimited >/dev/null 2>&1; then
    test_fail "invalid mode unexpectedly succeeded"
elif [[ "$(jq -r '.cost_mode // "missing"' "$CONFIG_FILE" 2>/dev/null || printf 'missing\n')" != "$before" ]]; then
    test_fail "invalid mode changed the persisted selection"
else
    test_pass
fi

test_case "tier command configures a provider target for a named mode"
if run_model_config tier budget codex gpt-5.6-luna >/dev/null &&
   [[ "$(jq -r '.tiers.budget.codex' "$CONFIG_FILE")" == "gpt-5.6-luna" ]]; then
    test_pass
else
    test_fail "tier budget codex did not persist the configured model"
fi

test_case "resolver uses the persisted budget mode when no env override exists"
if [[ "$(resolve_codex_model)" == "gpt-5.6-luna" ]]; then
    test_pass
else
    test_fail "resolver ignored persisted budget mode"
fi

test_case "standard mode applies the configurable standard tier"
if run_model_config tier standard codex gpt-5.6-terra >/dev/null &&
   run_model_config cost-mode standard >/dev/null &&
   [[ "$(resolve_codex_model)" == "gpt-5.6-terra" ]]; then
    test_pass
else
    test_fail "standard mode bypassed the configured standard tier"
fi

test_case "environment mode remains higher priority than persisted mode"
if run_model_config tier premium codex gpt-5.5 >/dev/null &&
   run_model_config cost-mode budget >/dev/null &&
   [[ "$(resolve_codex_model premium)" == "gpt-5.5" ]]; then
    test_pass
else
    test_fail "OCTOPUS_COST_MODE did not override the persisted mode"
fi

test_case "changing cost mode in one process cannot reuse a stale model cache entry"
cache_results="$(
    env "HOME=${TEST_HOME}" "USER=octo-cost-mode-test" \
        "CLAUDE_CODE_SESSION=cost-mode-cache-test" bash -c '
            log() { :; }
            source "$1"
            OCTOPUS_COST_MODE=budget
            budget_model="$(resolve_octopus_model codex codex)"
            OCTOPUS_COST_MODE=premium
            premium_model="$(resolve_octopus_model codex codex)"
            printf "%s|%s\n" "$budget_model" "$premium_model"
        ' _ "$MODEL_RESOLVER"
)"
if [[ "$cache_results" == "gpt-5.6-luna|gpt-5.5" ]]; then
    test_pass
else
    test_fail "cost-mode cache key reused the wrong model: $cache_results"
fi

test_case "resetting a provider removes stale mappings from every cost tier"
if run_model_config reset codex >/dev/null; then
    stale_tiers="$(jq -r '[.tiers | to_entries[] | select(.value.codex != null) | .key] | join(",")' "$CONFIG_FILE")"
    reset_failures=""
    for mode in budget standard premium; do
        resolved="$(resolve_codex_model "$mode")"
        case "$resolved" in
            gpt-5.6-luna|gpt-5.6-terra|gpt-5.5)
                reset_failures+="${mode} resolved stale model ${resolved}"$'\n'
                ;;
            "")
                reset_failures+="${mode} did not fall through to a default model"$'\n'
                ;;
        esac
    done
    if [[ -z "$stale_tiers" && -z "$reset_failures" ]]; then
        test_pass
    else
        test_fail "stale tiers=${stale_tiers:-none}${reset_failures:+; ${reset_failures}}"
    fi
else
    test_fail "reset codex failed"
fi

test_case "provider reset propagates a failed configuration rewrite"
fake_bin="$TEST_TMP_DIR/failing-jq-bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/jq" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--arg" && "${2:-}" == "p" ]]; then
    exit 42
fi
exec "$OCTOPUS_TEST_REAL_JQ" "$@"
EOF
chmod +x "$fake_bin/jq"
set +e
reset_output="$(run_model_config_with_path "$fake_bin:$PATH" reset codex 2>&1)"
reset_rc=$?
set -e
if (( reset_rc == 0 )); then
    test_fail "reset reported success after jq failed"
elif [[ "$reset_output" == *"Failed to rewrite configuration while resetting provider: codex"* ]]; then
    test_pass
else
    test_fail "reset failed outside the intended rewrite path: $reset_output"
fi

test_case "model configuration helper remains valid Bash"
if bash -n "$MODEL_CONFIG" "$MODEL_RESOLVER"; then
    test_pass
else
    test_fail "cost-mode implementation contains a Bash syntax error"
fi

test_summary
)
group_status=$?
set -e
record_group cost-mode-toggle "$group_status"

# Progress cost attribution
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Regression checks for #872: progress costs reflect API usage, not seat fiction.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKSPACE_DIR="$TEST_TMP_DIR"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "progress cost attribution"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/cost.sh"

# shellcheck disable=SC2034
DRY_RUN=false
get_model_pricing() { printf '%s\n' "1.00:2.00"; }
is_api_based_provider() { [[ "$1" == "codex-api" ]]; }

test_case "API-backed calls receive a positive estimated cost"
if ! declare -F estimate_agent_call_cost >/dev/null 2>&1; then
    test_fail "estimate_agent_call_cost is missing"
elif cost=$(estimate_agent_call_cost "codex-api" "gpt-test" "A prompt long enough to have tokens") &&
   awk -v cost="$cost" 'BEGIN { exit !(cost + 0 > 0) }'; then
    test_pass
else
    test_fail "API-backed call was recorded as zero cost"
fi

test_case "subscription-backed calls remain zero rather than fabricating spend"
if declare -F estimate_agent_call_cost >/dev/null 2>&1 &&
   cost=$(estimate_agent_call_cost "claude" "claude-test" "A prompt") &&
   awk -v cost="$cost" 'BEGIN { exit !(cost + 0 == 0) }'; then
    test_pass
else
    test_fail "subscription call received a fabricated per-call cost"
fi

test_case "malformed API pricing degrades to zero cost"
get_model_pricing() { printf '%s\n' "1); exit 7; #:2); exit 8; #"; }
set +e
cost=$(estimate_agent_call_cost "codex-api" "gpt-test" "A prompt")
cost_rc=$?
set -e
if [[ "$cost_rc" -eq 0 ]] && awk -v cost="$cost" 'BEGIN { exit !(cost + 0 == 0) }'; then
    test_pass
else
    test_fail "malformed pricing produced a nonnumeric or nonzero estimate: $cost"
fi

test_summary
)
group_status=$?
set -e
record_group progress-cost-attribution "$group_status"

# Progress tracking consistency
set +e
(
prepare_group 4 || exit 1
set +uo pipefail
# Regression checks for #872: progress.json is a task-keyed workflow ledger.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "progress tracking consistency"

WORKSPACE_DIR="$TEST_TMP_DIR/progress-workspace"
PROGRESS_FILE="$WORKSPACE_DIR/progress.json"
RESULTS_DIR="$WORKSPACE_DIR/results"
LOGS_DIR="$WORKSPACE_DIR/logs"
mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR" "$LOGS_DIR"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/validation.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/session.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/agents.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/cost.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"

# shellcheck disable=SC2034
PROGRESS_TRACKING_ENABLED=true
# shellcheck disable=SC2034
CLAUDE_CODE_SESSION="progress-test"
# shellcheck disable=SC2034
TIMEOUT=600

log() { :; }

test_case "planned phase width does not shrink while the first tasks register"
init_progress_tracking "discover" 3
update_agent_status "codex" "running" 0 0 600 "planned-task-1" "discover"
if jq -e '.total_agents == 3 and (.agents | length) == 1' "$PROGRESS_FILE" >/dev/null; then
    test_pass
else
    test_fail "the first task registration replaced the planned phase width"
fi

test_case "malformed elapsed time and cost normalize to safe numeric defaults"
init_progress_tracking "develop" 1
update_agent_status "legacy" "completed" "invalid" "null" 600 "legacy-bad-numbers" "develop"
if jq -e '
    .completed_agents == 1 and
    .total_time_ms == 0 and
    .total_cost == 0 and
    .agents[0].elapsed_ms == 0 and
    .agents[0].cost == 0
' "$PROGRESS_FILE" >/dev/null; then
    test_pass
else
    test_fail "malformed numeric inputs prevented or corrupted the ledger update"
fi

test_case "phase transitions preserve task totals and terminal rows are counted once"
init_progress_tracking "discover" 0
if ! declare -F begin_progress_phase >/dev/null 2>&1; then
    test_fail "begin_progress_phase is missing"
else
    begin_progress_phase "define"
    update_agent_status "codex" "running" 0 0.25 600 "task-1" "define"
    update_agent_status "codex" "completed" 1000 0.25 600 "task-1" "define"
    update_agent_status "codex" "completed" 1000 0.25 600 "task-1" "define"
    update_agent_status "codex" "running" 0 0.50 1200 "task-2" "develop"
    update_agent_status "codex" "timeout" 2000 0.50 1200 "task-2" "develop"
    # A late terminal event from an earlier phase must not move the workflow
    # summary backward from develop to probe.
    update_agent_status "codex" "completed" 1000 0.25 600 "task-1" "probe"

    if jq -e '
        .phase == "develop" and
        .total_agents == 2 and
        .completed_agents == 2 and
        .successful_agents == 1 and
        .timeout_agents == 1 and
        .failed_agents == 0 and
        .total_time_ms == 3000 and
        .total_cost == 0.75 and
        (.agents | length) == 2 and
        ([.agents[] | select(.status == "running")] | length) == 0 and
        ([.agents[].task_id] | sort) == ["task-1", "task-2"]
    ' "$PROGRESS_FILE" >/dev/null; then
        test_pass
    else
        test_fail "progress ledger reset, duplicated a task, or miscounted terminal totals"
    fi
fi

test_case "all workflow phases advance the canonical progress ledger"
if grep -q 'begin_progress_phase "define"' <<< "$(sed -n '/^grasp_define()/,/^}/p' "$PROJECT_ROOT/scripts/lib/workflows.sh")" &&
   grep -q 'begin_progress_phase "develop"' <<< "$(sed -n '/^_tangle_develop_in_workspace()/,/^}/p' "$PROJECT_ROOT/scripts/lib/workflows.sh")" &&
   grep -q 'begin_progress_phase "deliver"' <<< "$(sed -n '/^ink_deliver()/,/^}/p' "$PROJECT_ROOT/scripts/lib/workflows.sh")"; then
    test_pass
else
    test_fail "define, develop, and deliver do not all advance progress tracking"
fi

test_case "source-safe workflow phases tolerate progress tracking not being loaded"
guard_count=$(grep -c 'declare -F begin_progress_phase' "$PROJECT_ROOT/scripts/lib/workflows.sh" || true)
if [[ "$guard_count" -eq 3 ]]; then
    test_pass
else
    test_fail "workflow phase calls are not guarded for standalone source-safe harnesses"
fi

test_case "sync dispatch records task identity and positive API cost"
FAKE_PROVIDER="$TEST_TMP_DIR/fake-api-provider.sh"
cat > "$FAKE_PROVIDER" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "provider completed"
EOF
chmod +x "$FAKE_PROVIDER"
# shellcheck disable=SC2034
OCTOPUS_PERSONA_PACKS=off
# shellcheck disable=SC2034
OCTOPUS_PERSISTENCE_AVAILABLE=true
# shellcheck disable=SC2034
DRY_RUN=false
PROVIDER_ENV_ARRAY=()
apply_persona() { printf '%s\n' "$2"; }
load_earned_skills() { :; }
build_provider_context() { :; }
enforce_context_budget() { printf '%s\n' "$1"; }
get_agent_model() { printf '%s\n' "api-test-model"; }
get_agent_command() { printf '%s\n' "$FAKE_PROVIDER"; }
# shellcheck disable=SC2034
build_provider_env() { PROVIDER_ENV_ARRAY=(); }
run_with_timeout() { shift; "$@"; }
record_agent_call() { :; }
record_agent_start() { :; }
write_agent_status() { :; }
stop_quota_watcher() { :; }
octo_estimate_tokens_for_file() { printf '%s\n' 1; }
get_model_pricing() { printf '%s\n' "1.00:2.00"; }
is_api_based_provider() { [[ "$1" == "fake-api" ]]; }
classify_agent_output() { printf '%s\n' "ok:Output accepted"; }
init_progress_tracking "develop" 1
run_agent_sync "fake-api" "Behavioral progress dispatch" 10 "implementer" "develop" >/dev/null
if jq -e '
    .completed_agents == 1 and
    .agents[0].status == "ok" and
    (.agents[0].task_id | type == "string" and length > 0) and
    .agents[0].cost > 0
' "$PROGRESS_FILE" >/dev/null; then
    test_pass
else
    test_fail "sync dispatch wrote an anonymous or zero-cost API progress row"
fi

test_case "oversize rejection is skipped without attributing provider cost"
classify_agent_output() { printf '%s\n' "failed:Prompt rejected by provider (oversize)"; }
init_progress_tracking "develop" 1
run_agent_sync "fake-api" "Oversize behavioral dispatch" 10 "implementer" "develop" >/dev/null
if jq -e '
    .completed_agents == 1 and
    .skipped_agents == 1 and
    .agents[0].status == "skipped" and
    .agents[0].cost == 0
' "$PROGRESS_FILE" >/dev/null; then
    test_pass
else
    test_fail "a provider-rejected prompt retained estimated spend"
fi

test_summary
)
group_status=$?
set -e
record_group progress-tracking-consistency "$group_status"

# Usage report
set +e
(
prepare_group 5 || exit 1
set +uo pipefail
# Tests for the usage-report helper (/octo:usage backend).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Usage report"

HELPER="$PROJECT_ROOT/scripts/helpers/usage-report.sh"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/usage" "$TMP_DIR/results/run1"

cat > "$TMP_DIR/usage/subagent-usage.jsonl" <<'EOF'
{"provider":"codex","model":"gpt-5.6-sol","skill":"flow-discover","est_tokens_in":10000,"est_tokens_out":2000,"quality":80}
{"provider":"codex","model":"gpt-5.6-terra","skill":"flow-develop","est_tokens_in":5000,"est_tokens_out":1000,"quality":70}
{"provider":"claude","model":"claude-sonnet-5","skill":"flow-discover","mcp_server":"perplexity-mcp","est_tokens_in":20000,"est_tokens_out":4000,"quality":90}
{"provider":"agy","skill":"flow-discover","est_tokens_in":8000,"est_tokens_out":3000,"quality":60}
{"provider":"cursor-agent","model":"composer-2.5","skill":"flow-review","est_tokens_in":1000000,"est_tokens_out":0,"quality":75}
{"provider":"cursor-agent-preview","model":"gpt-5.4","skill":"flow-review","est_tokens_in":1000000,"est_tokens_out":0,"quality":75}
{"provider":"grok","model":"default","skill":"flow-review","est_tokens_in":1000000,"est_tokens_out":0,"quality":75}
{"provider":"copilot","model":"gpt-5.4","skill":"flow-review","est_tokens_in":1000000,"est_tokens_out":0,"quality":75}
{"provider":"codex-astra","model":"gpt-6-astra","skill":"frontier-eval","est_tokens_in":300000,"est_tokens_out":100000,"quality":95}
EOF

cat > "$TMP_DIR/results/run1/summary.json" <<'EOF'
{"workflow":"council","roster":[{"provider":"codex","model":"gpt-5.5"},{"provider":"agy","model":"gemini-3-pro"}]}
EOF

report() {
    bash "$HELPER" --format json --usage-dir "$TMP_DIR/usage" --results-dir "$TMP_DIR/results"
}

cost_report() {
    bash "$HELPER" --view costs --format json --usage-dir "$TMP_DIR/usage" --results-dir "$TMP_DIR/results"
}

test_case "json output matches claude-code/usage-v1 schema shape"
out="$(report)"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
assert d['schema'] == 'claude-code/usage-v1'
assert set(['totals','byProvider','bySkill','byMcpServer']) <= set(d)
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "schema shape mismatch: $out"
fi

test_case "aggregates per provider including results-dir roster queries"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
prov = {p['name']: p for p in d['byProvider']}
assert prov['codex']['queries'] == 3, prov['codex']       # 2 jsonl + 1 roster
assert prov['codex']['tokens_in'] == 15000
assert prov['codex']['tokens_out'] == 3000
assert prov['agy']['queries'] == 2                        # 1 jsonl + 1 roster
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "per-provider aggregation wrong: $out"
fi

test_case "computes nonzero cost for billed providers and zero for included"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
prov = {p['name']: p for p in d['byProvider']}
assert prov['codex']['est_cost_usd'] == 0.132, prov['codex']
assert prov['claude']['est_cost_usd'] == 0.08, prov['claude']
assert prov['agy']['est_cost_usd'] == 0
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "cost computation wrong: $out"
fi

test_case "distinguishes subscription Cursor Grok from standalone metered Grok"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
prov = {p['name']: p for p in d['byProvider']}
assert prov['cursor-agent']['est_cost_usd'] == 0, prov['cursor-agent']
assert prov['cursor-agent-preview']['est_cost_usd'] == 0, prov['cursor-agent-preview']
assert prov['grok']['est_cost_usd'] == 3.0, prov['grok']
assert prov['copilot']['est_cost_usd'] == 0, prov['copilot']
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "provider-aware Grok pricing wrong: $out"
fi

test_case "applies Astra long-context pricing to the complete request"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
prov = {p['name']: p for p in d['byProvider']}
assert prov['codex-astra']['est_cost_usd'] == 13.5, prov['codex-astra']
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "Astra long-context usage cost is wrong: $out"
fi

test_case "groups by skill and by mcp server"
if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
skills = {s['name'] for s in d['bySkill']}
assert 'flow-discover' in skills and 'flow-develop' in skills
mcps = {m['name']: m for m in d['byMcpServer']}
assert mcps['perplexity-mcp']['queries'] == 1
" "$out" 2>/dev/null; then
    test_pass
else
    test_fail "skill/mcp grouping wrong: $out"
fi

test_case "costs view uses the same deterministic totals"
cost_out="$(cost_report)"
if python3 -c "
import json, sys
usage = json.loads(sys.argv[1])
costs = json.loads(sys.argv[2])
assert costs['view'] == 'costs'
assert usage['totals'] == costs['totals']
assert usage['byProvider'] == costs['byProvider']
" "$out" "$cost_out" 2>/dev/null; then
    test_pass
else
    test_fail "costs view diverged from usage calculator: $cost_out"
fi

test_case "table format prints provider rows"
table_out="$(bash "$HELPER" --format table --usage-dir "$TMP_DIR/usage" --results-dir "$TMP_DIR/results")"
if [[ "$table_out" == *"Provider Usage Breakdown"* && "$table_out" == *"codex"* && "$table_out" == *"TOTAL:"* ]]; then
    test_pass
else
    test_fail "table output missing expected rows: $table_out"
fi

test_case "costs table uses cost-focused headings"
cost_table_out="$(bash "$HELPER" --view costs --format table --usage-dir "$TMP_DIR/usage" --results-dir "$TMP_DIR/results")"
if [[ "$cost_table_out" == *"Provider Cost Breakdown"* && "$cost_table_out" == *"Workflow Cost Breakdown"* ]]; then
    test_pass
else
    test_fail "costs view headings are missing: $cost_table_out"
fi

test_case "csv export comes from the shared report"
csv_out="$(bash "$HELPER" --view costs --format csv --usage-dir "$TMP_DIR/usage" --results-dir "$TMP_DIR/results")"
if [[ "$csv_out" == group,name,queries,tokens_in,tokens_out,est_cost_usd$'\n'* ]] &&
   [[ "$csv_out" == *$'\ntotal,'* ]]; then
    test_pass
else
    test_fail "csv output is missing its shared schema or total row: $csv_out"
fi

test_case "empty usage dir reports no records instead of fabricating"
empty_dir="$TMP_DIR/empty"
mkdir -p "$empty_dir/usage" "$empty_dir/results"
out2="$(bash "$HELPER" --format table --usage-dir "$empty_dir/usage" --results-dir "$empty_dir/results")"
if [[ "$out2" == *"No usage records found"* ]]; then
    test_pass
else
    test_fail "expected empty-data notice, got: $out2"
fi

test_case "rejects unknown format"
if bash "$HELPER" --format xml --usage-dir "$TMP_DIR/usage" 2>/dev/null; then
    test_fail "expected nonzero exit for --format xml"
else
    test_pass
fi

test_case "rejects unknown view"
if bash "$HELPER" --view forecast --usage-dir "$TMP_DIR/usage" 2>/dev/null; then
    test_fail "expected nonzero exit for --view forecast"
else
    test_pass
fi

test_case "shell cost help routes to the deterministic helper"
if grep -Fq 'usage-report.sh' "$PROJECT_ROOT/scripts/lib/usage-help.sh" &&
   grep -Fq -- '--view costs' "$PROJECT_ROOT/scripts/lib/usage-help.sh"; then
    test_pass
else
    test_fail "shell cost reporting must delegate to usage-report.sh --view costs"
fi

test_case "qualified catalog models keep request tariffs and unknown IDs keep fallback pricing"
if python3 - "$HELPER" "$TMP_DIR" <<'PYTEST'
import json
from pathlib import Path
import subprocess
import sys

helper, temporary = sys.argv[1:]
usage = Path(temporary) / 'qualified-usage'
usage.mkdir()
expected = {}
records = []
models = [('gpt-5.6', 5, 30), ('gpt-5.6-sol', 5, 30),
          ('gpt-5.6-terra', 2, 12), ('gpt-5.6-luna', .2, 1.2),
          ('gpt-5.5', 5, 30), ('gpt-5.4', 2.5, 15), ('gpt-5.4-pro', 30, 180)]
for model, input_rate, output_rate in models:
    for qualified in (model, 'openai/' + model, 'codex:' + model,
                      'openrouter:openai/' + model, 'openai/' + model + ':nitro',
                      'openai/' + model + ':floor'):
        for tin in (271999, 272000, 272001):
            name = f'{qualified}-{tin}'
            records.append(dict(provider='codex', model=qualified, skill=name,
                                tokens_in=tin, tokens_out=1000))
            expected[name] = round((tin * input_rate * (2 if tin > 272000 else 1)
                                   + 1000 * output_rate * (1.5 if tin > 272000 else 1)) / 1e6, 4)
# Unknown routing suffixes and custom IDs must retain the existing provider rate.
for model in ('vendor/custom-model', 'openai/gpt-5.5:custom'):
    records.append(dict(provider='codex', model=model, skill=model,
                        tokens_in=300000, tokens_out=1000))
    expected[model] = 1.22  # codex provider fallback: $4/$20 per MTok, no request rule
records.append(dict(provider='cursor-agent', model='openai/gpt-5.5', skill='included',
                    tokens_in=300000, tokens_out=1000))
expected['included'] = 0
for provider in ('grok', 'grok-agent', 'copilot', 'cursor-agent-preview'):
    for model in ('gpt-5.5', 'openai/gpt-5.5'):
        for tin in (272000, 300000):
            name = f'{provider}-{model}-{tin}'
            records.append(dict(provider=provider, model=model, skill=name,
                                tokens_in=tin, tokens_out=1000))
            expected[name] = round((tin * 3 + 1000 * 15) / 1e6, 4) if provider.startswith('grok') else 0
(usage / 'records.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in records))
report = json.loads(subprocess.check_output([
    'bash', helper, '--format', 'json', '--usage-dir', str(usage),
    '--results-dir', str(Path(temporary) / 'no-results'),
], text=True))
actual = {row['name']: row['est_cost_usd'] for row in report['bySkill']}
failures = [(name, value, actual.get(name)) for name, value in expected.items()
            if actual.get(name) != value]
assert not failures, failures
print(f'{len(expected)} production usage-report pricing controls passed')
PYTEST
then
    test_pass
else
    test_fail "qualified pricing diverges or custom/subscription accounting changed"
fi

test_summary
)
group_status=$?
set -e
record_group usage-report "$group_status"

(( group_failures == 0 ))
