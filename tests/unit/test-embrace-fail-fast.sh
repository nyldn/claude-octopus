#!/usr/bin/env bash
# Regression checks for /octo:embrace hardcoded phase fail-fast behavior.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

# This suite intentionally exercises non-zero workflow exits. Keep errexit off
# after loading the shared framework so Bash 5/Linux does not abort before
# assertions run.
set +e

test_suite "embrace phase fail-fast"

# shellcheck source=/dev/null
source "$WORKFLOWS"

TEST_TMP_DIR="/tmp/octopus-tests-$$"
HOME="$TEST_TMP_DIR/home"
RESULTS_DIR="$TEST_TMP_DIR/results"
LOGS_DIR="$TEST_TMP_DIR/logs"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
PLUGIN_DIR="$PROJECT_ROOT"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
_BOX_TOP=""
_BOX_BOT=""
AUTONOMY_MODE="semi-autonomous"
LOOP_UNTIL_APPROVED=false
RESUME_SESSION=false
DRY_RUN=false
OCTOPUS_YAML_RUNTIME=disabled
OCTOPUS_EMBRACE_DEBATE_GATES=none
SUPPORTS_DISABLE_CRON_ENV=false

CASE_NAME=""
PHASE_CALLS=""
CHECKPOINTS=""
EMBRACE_STATUS=0

log() { :; }
cleanup_old_results() { :; }
show_cost_estimate() { :; }
cleanup_expired_checkpoints() { :; }
reset_provider_lockouts() { :; }
search_observations() { :; }
init_session() { :; }
display_workflow_cost_estimate() { return 0; }
preflight_check() { return 0; }
display_phase_metrics() { :; }
update_context() { :; }
handle_autonomy_checkpoint() { :; }
complete_session() { :; }
write_structured_decision() { :; }
earn_skill() { :; }
sleep() { :; }
run_agent_sync() {
    if [[ "$CASE_NAME" == "gate_agents_fail" && "${5:-}" == "embrace-gate" ]]; then
        return 2
    fi
    printf '%s\n' "gate response from ${1:-agent}"
}
save_session_checkpoint() {
    CHECKPOINTS+="${1}:${2}:${3:-}"$'\n'
}

probe_discover() {
    PHASE_CALLS+="probe "
    [[ "$CASE_NAME" == "missing_probe_output" ]] && return 0
    printf '%s\n' "# probe synthesis" > "$RESULTS_DIR/probe-synthesis-test.md"
}

grasp_define() {
    PHASE_CALLS+="grasp "
    printf '%s\n' "# grasp consensus" > "$RESULTS_DIR/grasp-consensus-test.md"
    printf '%s\n' "# unrelated consensus" > "$RESULTS_DIR/grasp-consensus-other.md"
    touch -t 209912310000 "$RESULTS_DIR/grasp-consensus-other.md"
    printf -v "${3:-unused_grasp_output}" '%s' "$RESULTS_DIR/grasp-consensus-test.md"
}

tangle_develop() {
    PHASE_CALLS+="tangle "
    local expected_root="${EXPECTED_GRASP_ROOT:-$RESULTS_DIR}"
    if [[ "$2" != "$expected_root/grasp-consensus-test.md" || "${3:-}" != "$expected_root" ]]; then
        return 9
    fi
    if [[ "$CASE_NAME" == "tangle_fails" ]]; then
        return 7
    fi
    printf '%s\n' "### Quality Gate: PASSED" > "$RESULTS_DIR/tangle-validation-test.md"
}

ink_deliver() {
    PHASE_CALLS+="ink "
    [[ "$CASE_NAME" == "missing_ink_output" ]] && return 0
    printf '%s\n' "# delivery" > "$RESULTS_DIR/delivery-test.md"
}

run_embrace_case() {
    set +e
    CASE_NAME="$1"
    OCTOPUS_EMBRACE_DEBATE_GATES="${2:-none}"
    PHASE_CALLS=""
    CHECKPOINTS=""
    EMBRACE_STATUS=0
    EMBRACE_DEBATE_GATE_OUTPUT=""
    rm -rf "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"
    mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR" "$HOME"

    embrace_full_workflow "Implement the requested feature" >/dev/null 2>&1
    EMBRACE_STATUS=$?

    return 0
}

run_embrace_case "all_ok" "none" || true

test_case "no debate gates by default"
if [[ "$EMBRACE_STATUS" -eq 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" != *"debate-"* ]] && \
   ! ls "$RESULTS_DIR"/embrace-gate-*.md >/dev/null 2>&1; then
    test_pass
else
    test_fail "embrace ran debate gates even though none were requested"
fi

run_embrace_case "all_ok" "both" || true

test_case "requested debate gates run before develop and deliver"
if [[ "$EMBRACE_STATUS" -eq 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" == *"debate-define-develop:completed:"* ]] && \
   [[ "$CHECKPOINTS" == *"debate-develop-deliver:completed:"* ]] && \
   ls "$RESULTS_DIR"/embrace-gate-define-develop-*.md >/dev/null 2>&1 && \
   ls "$RESULTS_DIR"/embrace-gate-develop-deliver-*.md >/dev/null 2>&1; then
    test_pass
else
    test_fail "embrace did not run both requested debate gates"
fi

run_embrace_case "gate_agents_fail" "define" || true

test_case "requested debate gate failure stops before tangle"
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp " ]] && \
   [[ "$CHECKPOINTS" == *"debate-define-develop:failed:"* ]]; then
    test_pass
else
    test_fail "embrace continued after requested debate gate failure"
fi

run_embrace_case "missing_probe_output" || true

test_case "missing probe synthesis stops before grasp"
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe " ]] && \
   [[ "$CHECKPOINTS" == *"probe:failed:"* ]]; then
    test_pass
else
    test_fail "embrace did not stop cleanly when probe produced no synthesis artifact"
fi

run_embrace_case "tangle_fails" || true

test_case "tangle failure stops before ink"
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle " ]] && \
   [[ "$CHECKPOINTS" == *"tangle:failed:"* ]]; then
    test_pass
else
    test_fail "embrace did not stop cleanly when tangle returned non-zero"
fi

run_embrace_case "missing_ink_output" || true

test_case "missing delivery artifact fails after ink"
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" == *"ink:failed:"* ]]; then
    test_pass
else
    test_fail "embrace did not fail when ink produced no delivery artifact"
fi

RESUME_SESSION=true
check_resume_session() { return 0; }
get_resume_phase() { printf '%s\n' grasp; }
get_phase_output() { printf '%s\n' "$RESULTS_DIR/probe-synthesis-test.md"; }
get_phase_checkpoint() { jq -nc --arg output "$SAVED_GRASP" '{output:$output}'; }
OCTOPUS_EMBRACE_DEBATE_GATES=none
CASE_NAME=resume
SAVED_GRASP="$RESULTS_DIR/grasp-consensus-test.md"
PHASE_CALLS=""
embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1
EMBRACE_STATUS=$?

test_case "same-session resume supports older Grasp checkpoints without a results root"
if [[ "$EMBRACE_STATUS" -eq 0 && "$PHASE_CALLS" == "tangle ink " ]]; then
    test_pass
else
    test_fail "resume did not pass the saved Grasp artifact and its results root"
fi

SAVED_GRASP=""
PHASE_CALLS=""
CHECKPOINTS=""
embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1
EMBRACE_STATUS=$?

test_case "resume refuses a missing Grasp checkpoint even with another result present"
if [[ "$EMBRACE_STATUS" -ne 0 && -z "$PHASE_CALLS" && "$CHECKPOINTS" == *"grasp:failed:"* ]]; then
    test_pass
else
    test_fail "resume substituted an unrelated Grasp artifact for the missing checkpoint"
fi
RESUME_SESSION=false

test_case "resume uses the results root recorded with Grasp in the prior session"
if (
    # Use the live checkpoint writer and reader. Stop the first process at
    # the completed Grasp checkpoint, before Tangle can write a later one.
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    SESSION_FILE="$TEST_TMP_DIR/embrace-checkpoint.json"
    init_session() { printf '%s\n' '{"status":"in_progress","phases":{}}' > "$SESSION_FILE"; }
    check_resume_session() { return 0; }
    memory_available() { printf '%s\n' false; }
    handle_autonomy_checkpoint() {
        if [[ "$1:$2" == grasp:completed ]]; then
            exit 0
        fi
    }
    FEATURE_POLICY_SNAPSHOT="$TEST_TMP_DIR/policy.json"
    original_results="$TEST_TMP_DIR/old session"
    RESULTS_DIR="$original_results"
    mkdir -p "$RESULTS_DIR" "$TEST_TMP_DIR/new session"
    (embrace_full_workflow "Implement the requested feature") >/dev/null 2>&1 || exit 1
    jq -e --arg root "$original_results" '.phases.grasp.results_root == $root' "$SESSION_FILE" >/dev/null || exit 1
    RESULTS_DIR="$TEST_TMP_DIR/new session"
    RESUME_SESSION=true
    EXPECTED_GRASP_ROOT="$original_results"
    PHASE_CALLS=""
    embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1 &&
        [[ "$PHASE_CALLS" == "tangle ink " ]] &&
        [[ -f "$RESULTS_DIR/delivery-test.md" ]]
); then
    test_pass
else
    test_fail "resume did not pass the original results root to Tangle"
fi

test_case "debate gate without a context file reads only the session results directory"
CASE_NAME="context_free_gate"
EMBRACE_DEBATE_GATE_OUTPUT=""
rm -rf "$RESULTS_DIR" "$LOGS_DIR" "$HOME/.claude-octopus"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$HOME/.claude-octopus/results"
printf '%s\n' "# session consensus" > "$RESULTS_DIR/grasp-consensus-session.md"
touch -t 202001010000 "$RESULTS_DIR/grasp-consensus-session.md"
printf '%s\n' "# other session consensus" > "$HOME/.claude-octopus/results/grasp-consensus-other.md"
embrace_debate_gate "define-develop" "Implement the requested feature" >/dev/null 2>&1
gate_status=$?
if [[ "$gate_status" -eq 0 ]] && \
   grep -Fq "**Context Artifact:** $RESULTS_DIR/grasp-consensus-session.md" "$EMBRACE_DEBATE_GATE_OUTPUT" 2>/dev/null; then
    test_pass
else
    test_fail "context-free debate gate did not use the session consensus (status $gate_status)"
fi

test_case "YAML Embrace keeps the original prompt available separately from observations"
if (
    OCTOPUS_YAML_RUNTIME=enabled
    search_observations() { printf '%s\n' 'Earlier session observation'; }
    run_yaml_workflow() {
        [[ "$2" == *"Earlier session observation"* && "${4:-}" == "Factory specification" ]]
    }
    embrace_full_workflow "Factory specification" > /dev/null 2>&1
); then
    test_pass
else
    test_fail "YAML Embrace did not preserve the original input"
fi

test_case "a failed Factory YAML implementation warns that checkout changes may remain"
if (
    OCTOPUS_YAML_RUNTIME=enabled OCTOPUS_FACTORY_MODE=true
    run_yaml_workflow() {
        printf '%s\n' '{"current_phase":"tangle"}' > "$HOME/.claude-octopus/session.json"
        return 1
    }
    rc=0
    embrace_full_workflow "Factory specification" > "$TEST_TMP_DIR/partial-factory" 2>&1 || rc=$?
    [[ "$rc" == 1 ]] && grep -Fq 'Inspect the checkout and saved results before retrying' "$TEST_TMP_DIR/partial-factory"
); then
    test_pass
else
    test_fail "a failed Factory implementation did not report possible partial work"
fi

for session_layout in separate shared; do
    test_case "a failed session initialization leaves the checkpoint unchanged and dispatches nothing ($session_layout)"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        HOME="$TEST_TMP_DIR/init-home-$session_layout"
        hook_file="$HOME/.claude-octopus/session.json"
        SESSION_FILE="$TEST_TMP_DIR/init-session.json"
        [[ "$session_layout" != shared ]] || SESSION_FILE="$hook_file"
        mkdir -p "${hook_file%/*}" || exit 1
        CLAUDE_CODE_SESSION="" SUPPORTS_AUTH_CLI=false
        OCTOPUS_YAML_RUNTIME=enabled OCTOPUS_FACTORY_MODE=true
        check_config_reload() { :; }
        printf '%s\n' '{"status":"completed","prompt":"previous run","phases":{}}' > "$SESSION_FILE" || exit 1
        cp "$SESSION_FILE" "$TEST_TMP_DIR/init-session-before.json" || exit 1
        if [[ "$session_layout" == separate ]]; then
            cp "$SESSION_FILE" "$hook_file" || exit 1
        fi
        mktemp() {
            [[ "${1:-}" != "$SESSION_FILE.tmp."* ]] || return 1
            command mktemp "$@"
        }
        run_yaml_workflow() {
            touch "$TEST_TMP_DIR/init-dispatched-$session_layout"
            return 1
        }
        embrace_full_workflow 'New Factory run' > /dev/null 2>&1 && exit 1
        [[ ! -e "$TEST_TMP_DIR/init-dispatched-$session_layout" ]] &&
            cmp -s "$SESSION_FILE" "$TEST_TMP_DIR/init-session-before.json" &&
            cmp -s "$hook_file" "$TEST_TMP_DIR/init-session-before.json"
    ); then
        test_pass
    else
        test_fail "Embrace changed state or began YAML dispatch after session initialization failed"
    fi
done

for session_layout in separate shared; do
    test_case "Factory restarts before dispatch and preserves failed or interrupted YAML checkpoints ($session_layout)"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        source "$PROJECT_ROOT/scripts/lib/yaml-workflow.sh"
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        source "$PROJECT_ROOT/scripts/lib/json-contract.sh"
        HOME="$TEST_TMP_DIR/home-$session_layout"
        SESSION_FILE="$TEST_TMP_DIR/factory-retry-session.json"
        if [[ "$session_layout" == shared ]]; then
            WORKSPACE_DIR="$HOME/.claude-octopus"
            SESSION_FILE="$WORKSPACE_DIR/session.json"
        fi
        mkdir -p "$HOME" || exit 1
        OCTOPUS_YAML_RUNTIME=auto OCTOPUS_FACTORY_MODE=true CI_MODE=false
        CLAUDE_CODE_SESSION="" SUPPORTS_AUTH_CLI=false
        phase_log="$TEST_TMP_DIR/factory-retry-phases-$session_layout"
        check_config_reload() { :; }
        memory_available() { printf '%s\n' false; }
        bridge_init_ledger() { :; }
        execute_workflow_phase() {
            printf '%s\n' "$2" >> "$phase_log"
            if [[ "$2" == tangle && "${inspect_phase_start:-false}" == true ]]; then
                jq -e '.current_phase == "tangle" and .phase_status == "running" and
                    .phase_runtime == "yaml" and .completed_phases == 2' "$SESSION_FILE" > "$observed_start"
            fi
            [[ "$2" != "${fail_phase:-}" ]] || return 1
            printf '%s\n' "$RESULTS_DIR/$2-synthesis.md"
        }
        invalid_input=$(octo_protect_json_contract 'Inert evidence') || exit 1
        embrace_full_workflow "$invalid_input" > "$TEST_TMP_DIR/factory-refused" 2>&1 && exit 1
        jq -e '.phases.init.status == "failed"' "$SESSION_FILE" >/dev/null || exit 1
        [[ ! -e "$phase_log" ]] || exit 1

        RESUME_SESSION=true
        embrace_full_workflow 'Corrected specification' > "$TEST_TMP_DIR/factory-retry" 2>&1 <<< y || exit 1
        [[ "$(cat "$phase_log")" == $'probe\ngrasp\ntangle\nink' ]] &&
            jq -e '.status == "completed" and .prompt == "Corrected specification" and .phases == {}' "$SESSION_FILE" >/dev/null &&
            grep -Fq 'Runtime: YAML' "$TEST_TMP_DIR/factory-retry" || exit 1

        RESUME_SESSION=false fail_phase=tangle
        PHASE_CALLS=""
        embrace_full_workflow 'Factory with a failed Tangle' > "$TEST_TMP_DIR/factory-tangle-failed" 2>&1 && exit 1
        jq -e '.status == "in_progress" and .phases.tangle.status == "failed" and
            .phases.tangle.runtime == "yaml"' "$SESSION_FILE" >/dev/null || exit 1
        rm "$phase_log" || exit 1
        RESUME_SESSION=true
        for reply in y n; do
            embrace_full_workflow 'Factory with a failed Tangle' > "$TEST_TMP_DIR/factory-tangle-resume" 2>&1 <<< "$reply" && exit 1
            [[ ! -e "$phase_log" ]] || exit 1
            grep -Fq 'inspect the checkout and rerun /octo:factory --spec' "$TEST_TMP_DIR/factory-tangle-resume" || exit 1
            jq -e '.status == "in_progress" and .phases.tangle.runtime == "yaml"' "$SESSION_FILE" >/dev/null || exit 1
        done
        jq -e '.current_phase == "tangle" and .phase_status == "failed"' "$HOME/.claude-octopus/session.json" >/dev/null || exit 1
        # Stop before Embrace writes its final failure checkpoint, leaving only
        # phase state from the YAML runner. The prior Grasp checkpoint stays intact.
        init_session embrace 'Interrupted Factory run' || exit 1
        save_session_checkpoint grasp completed "$RESULTS_DIR/grasp-synthesis.md" || exit 1
        inspect_phase_start=true
        observed_start="$TEST_TMP_DIR/phase-start-$session_layout"
        run_yaml_workflow embrace 'Interrupted Factory run' interrupted-yaml >/dev/null 2>&1 && exit 1
        [[ -s "$observed_start" ]] && jq -e '. == true' "$observed_start" >/dev/null || exit 1
        jq -e '.current_phase == "tangle" and .phase_runtime == "yaml" and
            .phase_status == "failed" and .phases.grasp.status == "completed"' \
            "$SESSION_FILE" >/dev/null || exit 1
        rm "$phase_log" || exit 1
        embrace_full_workflow 'Interrupted Factory run' > "$TEST_TMP_DIR/factory-interrupted-resume" 2>&1 <<< y && exit 1
        [[ ! -e "$phase_log" ]] &&
            grep -Fq 'inspect the checkout and rerun /octo:factory --spec' "$TEST_TMP_DIR/factory-interrupted-resume" &&
            jq -e '.current_phase == "tangle" and .phase_runtime == "yaml" and
                .phase_status == "failed" and .phases.grasp.status == "completed"' \
                "$SESSION_FILE" >/dev/null || exit 1
        [[ -z "$PHASE_CALLS" ]] || exit 1

        # A transient phase-start write failure must not mark Grasp failed.
        RESUME_SESSION=false fail_phase='' inspect_phase_start=false
        log() { printf '%s\n' "$*" >&2; }
        blocked_write="$TEST_TMP_DIR/block-yaml-start-$session_layout"
        handle_autonomy_checkpoint() {
            if [[ "$1:$2" == grasp:completed ]]; then
                save_session_checkpoint grasp completed "$RESULTS_DIR/grasp-synthesis.md" &&
                    touch "$blocked_write"
            fi
        }
        mktemp() {
            if [[ "${1:-}" == "$SESSION_FILE.tmp."* && -f "$blocked_write" ]]; then
                rm -- "$blocked_write"
                return 1
            fi
            command mktemp "$@"
        }
        embrace_full_workflow 'Factory with an unwritable next checkpoint' > "$phase_log.err" 2>&1 && exit 1
        [[ "$(cat "$phase_log")" == $'probe\ngrasp' && ! -e "$blocked_write" ]] &&
            jq -e '.current_phase == "grasp" and .phase_status == "completed" and
                .phases.grasp.status == "completed"' "$SESSION_FILE" >/dev/null &&
            grep -Fq 'Could not record tangle as running' "$phase_log.err" || exit 1
        rm -- "$phase_log" || exit 1

        # Once a configured checkpoint is lost, the next phase cannot start.
        init_session embrace 'Factory with a lost checkpoint' || exit 1
        handle_autonomy_checkpoint() {
            if [[ "$1:$2" == grasp:completed ]]; then
                mv "$SESSION_FILE" "$SESSION_FILE.saved" || return 1
                if [[ "$session_layout" == shared ]]; then
                    mkdir "$SESSION_FILE" || return 1
                fi
            fi
        }
        run_yaml_workflow embrace 'Factory with a lost checkpoint' lost-checkpoint \
            > /dev/null 2> "$phase_log.err" && exit 1
        [[ "$(cat "$phase_log")" == $'probe\ngrasp' ]] &&
            jq -e '.current_phase == "grasp" and .phase_status == "completed"' "$SESSION_FILE.saved" >/dev/null &&
            grep -Fq 'Could not record tangle as running' "$phase_log.err"
    ); then
        test_pass
    else
        test_fail "Factory did not respect the YAML checkpoint before dispatch"
    fi
done

test_summary
