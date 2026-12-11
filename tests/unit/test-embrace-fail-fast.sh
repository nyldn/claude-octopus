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

test_case "resume uses the saved Grasp results root even when observations change"
if (
    # Use the live checkpoint writer and reader. Stop the first process at
    # the completed Grasp checkpoint, before Tangle can write a later one.
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    SESSION_FILE="$TEST_TMP_DIR/embrace-checkpoint.json"
    check_config_reload() { :; }
    init_state() { :; }
    set_current_workflow() { :; }
    CLAUDE_CODE_SESSION=grasp-resume-fixture SUPPORTS_AUTH_CLI=false
    check_resume_session() { return 0; }
    search_observations() { cat "$TEST_TMP_DIR/resume-observations"; }
    memory_available() { printf '%s\n' false; }
    handle_autonomy_checkpoint() {
        if [[ "$1:$2" == grasp:completed && "$RESUME_SESSION" == false ]]; then
            exit 0
        fi
    }
    FEATURE_POLICY_SNAPSHOT="$TEST_TMP_DIR/policy.json"
    original_results="$TEST_TMP_DIR/old session"
    RESULTS_DIR="$original_results"
    mkdir -p "$RESULTS_DIR" "$TEST_TMP_DIR/new session"
    printf '%s\n' 'An earlier observation.' > "$TEST_TMP_DIR/resume-observations"
    (embrace_full_workflow "Implement the requested feature") >/dev/null 2>&1 || exit 1
    jq -e --arg root "$original_results" '
        .phases.grasp.results_root == $root and (.prompt | contains("An earlier observation."))
    ' "$SESSION_FILE" >/dev/null || exit 1
    RESULTS_DIR="$TEST_TMP_DIR/new session"
    printf '%s\n' 'An observation saved during the previous run.' > "$TEST_TMP_DIR/resume-observations"
    RESUME_SESSION=true
    EXPECTED_GRASP_ROOT="$original_results"
    PHASE_CALLS=""
    embrace_full_workflow "Implement the requested feature" >/dev/null 2>&1 &&
        [[ "$PHASE_CALLS" == "tangle ink " ]] &&
        [[ -f "$RESULTS_DIR/delivery-test.md" ]]
); then
    test_pass
else
    test_fail "a change in observations prevented reuse of the saved Grasp results root"
fi

test_case "shared Embrace hook state retains a real completed checkpoint"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    HOME="$TEST_TMP_DIR/shared-checkpoint-home"
    SESSION_FILE="$HOME/.claude-octopus/session.json"
    RESULTS_DIR="$TEST_TMP_DIR/shared-checkpoint-results"
    mkdir -p "$RESULTS_DIR"
    CLAUDE_CODE_SESSION=shared-checkpoint-fixture SUPPORTS_AUTH_CLI=false CI_MODE=false
    check_config_reload() { :; }
    init_state() { :; }
    set_current_workflow() { :; }
    memory_available() { printf '%s\n' false; }
    handle_autonomy_checkpoint() {
        if [[ "$1:$2" == probe:completed ]]; then
            exit 0
        fi
    }
    prompt='Build with a shared session file.'
    (embrace_full_workflow "$prompt") >/dev/null 2>&1 || exit 1
    jq -e '.phase_status == "completed" and .phases.probe.status == "completed"' "$SESSION_FILE" >/dev/null &&
        [[ "$(get_resume_phase "$prompt")" == probe ]]
); then
    test_pass
else
    test_fail "shared hook state discarded the current session's recovery evidence"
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

for dry_run in false true; do
    test_case "Factory prompt data stays out of Embrace logs with dry run set to $dry_run"
    if (
        DRY_RUN="$dry_run"
        log() { printf '%s\n' "$*" >&2; }
        init_session() { printf '%s' "$2" > "$TEST_TMP_DIR/startup-prompt"; }
        preflight_check() { return 1; }
        prompt=$'## Factory Mode: Remediation Pass (1/1)\nFixture holdout evidence.'
        rc=0
        OCTOPUS_FACTORY_MODE=true embrace_full_workflow "$prompt" >/dev/null 2>"$TEST_TMP_DIR/factory-log" || rc=$?
        if [[ "$dry_run" == true ]]; then
            [[ "$rc" == 0 ]] || exit 1
        else
            [[ "$rc" == 1 && "$(<"$TEST_TMP_DIR/startup-prompt")" == "$prompt" ]] || exit 1
        fi
        grep -Fq "Factory prompt" "$TEST_TMP_DIR/factory-log" &&
            ! grep -Fq 'Fixture holdout evidence.' "$TEST_TMP_DIR/factory-log"
    ); then
        test_pass
    else
        test_fail "Factory prompt logging exposed content or changed the workflow input"
    fi
done

test_case "standalone Embrace still logs its prompt"
if (
    DRY_RUN=true
    log() { printf '%s\n' "$*" >&2; }
    OCTOPUS_FACTORY_MODE=false embrace_full_workflow "Standalone prompt." >/dev/null 2>"$TEST_TMP_DIR/standalone-log" &&
        grep -Fq '[DRY-RUN] Would embrace: Standalone prompt.' "$TEST_TMP_DIR/standalone-log"
); then
    test_pass
else
    test_fail "standalone Embrace lost its dry-run prompt"
fi

for layout in separate shared; do
    test_case "Factory stores a large Embrace prompt intact in the $layout session layout"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        DRY_RUN=false
        CLAUDE_CODE_SESSION=large-prompt-fixture
        SUPPORTS_AUTH_CLI=false
        SESSION_FILE="$WORKSPACE_DIR/large-session.json"
        [[ "$layout" != shared ]] || SESSION_FILE="$HOME/.claude-octopus/session.json"
        check_config_reload() { :; }
        init_state() { :; }
        set_current_workflow() { :; }
        check_config_reload() { :; }
        preflight_check() {
            jq -j '.prompt' "$SESSION_FILE" > "$TEST_TMP_DIR/saved-prompt"
            return 1
        }
        printf -v prompt '## Factory Remediation\n%0192000d\nFixture tail with "quotes".\n\n' 0
        rc=0
        OCTOPUS_FACTORY_MODE=true embrace_full_workflow "$prompt" > /dev/null 2> "$TEST_TMP_DIR/large-log" || rc=$?
        [[ "$rc" == 1 ]] &&
            jq -e '.session_id == "embrace-claude-large-prompt-fixture"' "$SESSION_FILE" >/dev/null &&
            printf '%s' "$prompt" | cmp -s - "$TEST_TMP_DIR/saved-prompt"
    ); then
        test_pass
    else
        test_fail "Embrace did not publish the complete prompt before admission"
    fi
done

test_case "Factory stops before admission and preserves previous state when Embrace initialization fails"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    DRY_RUN=false
    CLAUDE_CODE_SESSION=next-attempt
    SUPPORTS_AUTH_CLI=false
    SESSION_FILE="$WORKSPACE_DIR/previous-session.json"
    hook_file="$HOME/.claude-octopus/session.json"
    previous_session='{"session_id":"prior","status":"completed","current_phase":"ink"}'
    previous_hook='{"current_phase":"complete","phase_status":"finished"}'
    printf '%s\n' "$previous_session" > "$SESSION_FILE"
    printf '%s\n' "$previous_hook" > "$hook_file"
    check_config_reload() { :; }
    preflight_check() { touch "$TEST_TMP_DIR/admission-started"; return 1; }
    mktemp() {
        [[ "$1" != "$SESSION_FILE.tmp.XXXXXX" ]] || return 73
        command mktemp "$@"
    }
    ! OCTOPUS_FACTORY_MODE=true embrace_full_workflow 'Factory retry' >/dev/null 2>&1 &&
        [[ ! -e "$TEST_TMP_DIR/admission-started" &&
           "$(< "$SESSION_FILE")" == "$previous_session" &&
           "$(< "$hook_file")" == "$previous_hook" ]]
); then
    test_pass
else
    test_fail "Embrace touched prior state or reached admission after initialization failed"
fi

for layout in separate shared; do
    test_case "Embrace stops before admission when the $layout session path is a directory"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        HOME="$TEST_TMP_DIR/session-directory-$layout"
        SESSION_FILE="$HOME/workspace/session.json"
        [[ "$layout" != shared ]] || SESSION_FILE="$HOME/.claude-octopus/session.json"
        CLAUDE_CODE_SESSION=directory-fixture SUPPORTS_AUTH_CLI=false
        mkdir -p "$SESSION_FILE" || exit 1
        printf '%s\n' 'Keep this file.' > "$SESSION_FILE/keep"
        log() { printf '%s\n' "$*" >&2; }
        check_config_reload() { :; }
        init_state() { :; }
        set_current_workflow() { :; }
        display_workflow_cost_estimate() { touch "$HOME/admission-started"; return 1; }
        if embrace_full_workflow 'Factory retry' > "$HOME/output" 2>&1; then
            exit 1
        fi
        grep -Fq 'Could not initialize Embrace session' "$HOME/output" &&
            [[ ! -e "$HOME/admission-started" && "$(<"$SESSION_FILE/keep")" == 'Keep this file.' ]] &&
            [[ "$(find "$SESSION_FILE" -mindepth 1 -print)" == "$SESSION_FILE/keep" ]]
    ); then
        test_pass
    else
        test_fail "Embrace accepted a directory as its session file or changed its contents"
    fi
done

for resume_case in unfinished stale-output completed different-task different-host different-project; do
    test_case "Embrace resume uses only a completed checkpoint for this run ($resume_case)"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        DRY_RUN=false RESUME_SESSION=true CI_MODE=false
        CLAUDE_CODE_SESSION=resume-fixture SUPPORTS_AUTH_CLI=false
        OCTOPUS_YAML_RUNTIME=auto
        fixture="$TEST_TMP_DIR/resume-$resume_case"
        HOME="$fixture/home" RESULTS_DIR="$fixture/results"
        SESSION_FILE="$HOME/.claude-octopus/session.json"
        mkdir -p "${SESSION_FILE%/*}" "$RESULTS_DIR"
        saved_probe="$RESULTS_DIR/probe-synthesis-saved.md"
        printf '%s\n' 'Saved Probe.' > "$saved_probe"
        printf '%s\n' 'Unrelated Probe.' > "$RESULTS_DIR/probe-synthesis-other.md"
        touch -t 209912310000 "$RESULTS_DIR/probe-synthesis-other.md"
        prompt='Resume this task.'
        cd "$PROJECT_ROOT" || exit 1
        stored_prompt="$prompt" stored_host="$CLAUDE_CODE_SESSION" stored_project="$(pwd -P)"
        case "$resume_case" in
            different-task) stored_prompt='A different task.' ;;
            different-host) stored_host='different-host' ;;
            different-project) stored_project="$fixture/another-project" ;;
        esac
        jq -n --arg prompt "$stored_prompt" --arg host "$stored_host" --arg project "$stored_project" \
            --arg output "$saved_probe" --arg fixture "$resume_case" '
            {session_id: "resume-fixture", host_session_id: $host, project_dir: $project,
             prompt: $prompt, workflow: "embrace", status: "in_progress", current_phase: "probe",
             phase_status: "running", phases: (
                if $fixture == "unfinished" then {}
                elif $fixture == "stale-output" then {probe: {status: "completed", output: ""}}
                else {probe: {status: "completed", output: $output}} end
             )}' > "$SESSION_FILE"
        init_state() { :; }
        set_current_workflow() { :; }
        parse_yaml_workflow() { :; }
        run_yaml_workflow() { touch "$fixture/yaml-started"; }
        grasp_define() {
            printf '%s\n' "$2" > "$fixture/grasp-input"
            return 1
        }
        embrace_full_workflow "$prompt" <<< y >/dev/null 2>&1
        status=$?
        if [[ "$resume_case" == completed ]]; then
            [[ "$status" == 1 && ! -e "$fixture/yaml-started" &&
                "$(<"$fixture/grasp-input")" == "$saved_probe" ]]
        else
            [[ "$status" == 0 && -e "$fixture/yaml-started" && ! -e "$fixture/grasp-input" ]]
        fi
    ); then
        test_pass
    else
        test_fail "Embrace selected the wrong resume boundary for $resume_case"
    fi
done

test_case "Embrace resume follows the selected physical project"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    fixture="$TEST_TMP_DIR/selected-project"
    mkdir -p "$fixture"/{caller-a,caller-b,project-a,project-b}
    ln -s "$fixture/project-a" "$fixture/project-link" || exit 1
    SESSION_FILE="$fixture/session.json"
    CLAUDE_CODE_SESSION=selected-project SUPPORTS_AUTH_CLI=false
    check_config_reload() { :; }
    init_state() { :; }
    set_current_workflow() { :; }
    cd "$fixture/caller-a" || exit 1
    PROJECT_ROOT="$fixture/project-a"
    init_session embrace 'Same request' || exit 1
    save_session_checkpoint probe completed "$fixture/probe.md" || exit 1
    [[ "$(get_resume_phase 'Same request')" == probe ]] || exit 1
    if PROJECT_ROOT="$fixture/project-b" get_resume_phase 'Same request'; then
        exit 1
    fi
    cd "$fixture/caller-b" || exit 1
    [[ "$(PROJECT_ROOT="$fixture/project-link" get_resume_phase 'Same request')" == probe ]]
) >/dev/null 2>&1; then
    test_pass
else
    test_fail "Embrace reused another project's checkpoint or required the original caller directory"
fi

test_case "Embrace releases the session lock while detached helpers are still running"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    HOME="$TEST_TMP_DIR/detached-helpers-home"
    SESSION_FILE="$HOME/.claude-octopus/session.json"
    CLAUDE_CODE_SESSION=detached-helpers SUPPORTS_AUTH_CLI=true
    mkdir -p "${SESSION_FILE%/*}" || exit 1
    mkfifo "$HOME/release-helper" "$HOME/helper-ready" || exit 1
    exec 7<> "$HOME/release-helper" 9<> "$HOME/helper-ready" || exit 1
    trap 'printf "done\ndone\n" >&7; wait' EXIT

    check_config_reload() { :; }
    init_state() { :; }
    set_current_workflow() { :; }
    update_metrics() { :; }
    write_state_md() { :; }
    memory_available() { printf '%s\n' true; }
    wait_as_helper() {
        printf '%s\n' "$1" >&9
        IFS= read -r -t 10 -u 7
    }
    claude() { wait_as_helper rename; }
    memory_observe() { wait_as_helper observer; }
    save_and_stop() {
        init_session embrace 'Test detached helpers' || return 1
        save_session_checkpoint probe completed "$HOME/probe.md" || return 1
        return 23
    }

    status=0
    _with_embrace_session_lock save_and_stop || status=$?
    [[ "$status" == 23 ]] || exit 1
    IFS= read -r -t 5 -u 9 first_helper || exit 1
    IFS= read -r -t 5 -u 9 second_helper || exit 1
    case "$first_helper:$second_helper" in
        rename:observer|observer:rename) ;;
        *) exit 1 ;;
    esac
    _with_embrace_session_lock true
) >"$TEST_TMP_DIR/detached-helpers.log" 2>&1; then
    test_pass
else
    cat "$TEST_TMP_DIR/detached-helpers.log"
    test_fail "a detached session helper prevented the next lock acquisition"
fi

test_case "Embrace allows workflow state writes in the shared hook directory"
if (
    HOME="$TEST_TMP_DIR/shared-writer-home"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/.claude-octopus"
    source "$PROJECT_ROOT/scripts/state-manager.sh"
    _with_embrace_session_lock init_state &&
        jq -e '(.version | type == "string" and length > 0)' "$STATE_FILE" >/dev/null
) >"$TEST_TMP_DIR/shared-writer.log" 2>&1; then
    test_pass
else
    cat "$TEST_TMP_DIR/shared-writer.log"
    test_fail "the Embrace lock prevented workflow state initialization"
fi

for layout in shared separate; do
    test_case "Embrace protects accepted recovery from another run ($layout layout)"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        HOME="$TEST_TMP_DIR/resume-lock-$layout/home"
        RESULTS_DIR="$TEST_TMP_DIR/resume-lock-$layout/results"
        SESSION_FILE="$HOME/.claude-octopus/session.json"
        [[ "$layout" == shared ]] || SESSION_FILE="$TEST_TMP_DIR/resume-lock-$layout/session.json"
        mkdir -p "${SESSION_FILE%/*}" "$RESULTS_DIR"
        CLAUDE_CODE_SESSION=resume-lock-fixture SUPPORTS_AUTH_CLI=false CI_MODE=false
        check_config_reload() { :; }
        init_state() { :; }
        set_current_workflow() { :; }
        memory_available() { printf '%s\n' false; }
        handle_autonomy_checkpoint() {
            if [[ "$1:$2" == grasp:completed && "$RESUME_SESSION" == false ]]; then
                exit 0
            fi
        }
        prompt='Resume the original request.'
        (embrace_full_workflow "$prompt") || exit 1
        cp "$SESSION_FILE" "$SESSION_FILE.before-confirmation" || exit 1
        RESUME_SESSION=true
        check_resume_session() {
            # Simulate a second real invocation during the confirmation prompt.
            if (RESUME_SESSION=false; embrace_full_workflow 'Different request.'); then
                return 1
            fi
            # The standalone gate writes to the same checkpoint file.
            log() {
                if [[ "$1" == ERROR && "$2" == "Could not lock Embrace session state."* ]]; then
                    touch "$RESULTS_DIR/standalone-lock-refused"
                fi
            }
            if _with_embrace_session_lock embrace_debate_gate define-develop 'Different request.' \
                    "$RESULTS_DIR/grasp-consensus-test.md"; then
                return 1
            fi
            [[ -f "$RESULTS_DIR/standalone-lock-refused" ]] || return 1
            cmp -s "$SESSION_FILE.before-confirmation" "$SESSION_FILE" || return 1
            touch "$RESULTS_DIR/resume-confirmed"
        }
        PHASE_CALLS=""
        embrace_full_workflow "$prompt" && [[ "$PHASE_CALLS" == "tangle ink " ]] &&
            [[ -f "$RESULTS_DIR/resume-confirmed" ]] &&
            jq -e --arg prompt "$prompt" '.request == $prompt and .status == "completed"' "$SESSION_FILE" &&
            (RESUME_SESSION=false; embrace_full_workflow 'Another request after completion.')
    ) >/dev/null 2>&1; then
        test_pass
    else
        test_fail "another run changed accepted recovery state or the session lock outlasted Embrace"
    fi
done

for layout in shared separate; do
    test_case "Embrace discards old downstream checkpoints when Grasp reruns ($layout layout)"
    if (
        source "$PROJECT_ROOT/scripts/lib/session.sh"
        HOME="$TEST_TMP_DIR/grasp-restart-$layout/home"
        RESULTS_DIR="$TEST_TMP_DIR/grasp-restart-$layout/results"
        SESSION_FILE="$HOME/.claude-octopus/session.json"
        [[ "$layout" == shared ]] || SESSION_FILE="$TEST_TMP_DIR/grasp-restart-$layout/session.json"
        mkdir -p "${SESSION_FILE%/*}" "$RESULTS_DIR"
        CLAUDE_CODE_SESSION=grasp-restart-fixture SUPPORTS_AUTH_CLI=false
        check_config_reload() { :; }
        init_state() { :; }
        set_current_workflow() { :; }
        memory_available() { printf '%s\n' false; }
        check_resume_session() { return 0; }
        handle_autonomy_checkpoint() {
            if [[ "$1:$2" == "$STOP_AT" ]]; then
                exit 0
            fi
        }
        prompt='Recover the selected implementation.'
        STOP_AT=tangle:completed
        (embrace_full_workflow "$prompt") || exit 1
        [[ "$(get_resume_phase "$prompt")" == tangle ]] || exit 1

        rm -- "$RESULTS_DIR/grasp-consensus-test.md" || exit 1
        RESUME_SESSION=true
        if (embrace_full_workflow "$prompt"); then
            exit 1
        fi
        [[ "$(get_resume_phase "$prompt")" == probe ]] || exit 1

        STOP_AT=grasp:completed
        (embrace_full_workflow "$prompt") || exit 1
        [[ "$(get_resume_phase "$prompt")" == grasp ]] || exit 1
        jq -e '.phases | has("tangle") | not' "$SESSION_FILE" >/dev/null || exit 1

        STOP_AT=never
        PHASE_CALLS=""
        embrace_full_workflow "$prompt" && [[ "$PHASE_CALLS" == "tangle ink " ]]
    ) >"$TEST_TMP_DIR/grasp-restart-$layout.log" 2>&1; then
        test_pass
    else
        cat "$TEST_TMP_DIR/grasp-restart-$layout.log"
        test_fail "resuming after a Grasp restart selected the old Tangle result"
    fi
done

test_case "a failed shared Embrace phase remains resumable with dormant hooks"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    source "$PROJECT_ROOT/scripts/lib/hook-activation.sh"
    HOME="$TEST_TMP_DIR/failed-hook-home"
    SESSION_FILE="$HOME/.claude-octopus/session.json"
    RESULTS_DIR="$TEST_TMP_DIR/failed-hook-results"
    mkdir -p "$RESULTS_DIR"
    CLAUDE_CODE_SESSION=failed-hook-fixture CLAUDE_CODE_SESSION_ID=failed-hook-fixture
    SUPPORTS_AUTH_CLI=false OCTOPUS_ACTIVE_WORKFLOW=false
    check_config_reload() { :; }
    init_state() { :; }
    set_current_workflow() { :; }
    memory_available() { printf '%s\n' false; }
    handle_autonomy_checkpoint() {
        if [[ "$1:$2" == grasp:completed ]]; then
            octo_hook_workflow_active '' "$SESSION_FILE" || exit 1
        fi
    }
    CASE_NAME=tangle_fails
    prompt='Fail after preparing the implementation.'
    if embrace_full_workflow "$prompt"; then
        exit 1
    fi
    jq -e '.status == "in_progress" and .phase_status == "failed"' "$SESSION_FILE" >/dev/null &&
        [[ "$(get_resume_phase "$prompt")" == grasp ]] &&
        ! octo_hook_workflow_active '' "$SESSION_FILE"
) >"$TEST_TMP_DIR/failed-hook.log" 2>&1; then
    test_pass
else
    cat "$TEST_TMP_DIR/failed-hook.log"
    test_fail "a failed shared phase kept hooks active or lost resume state"
fi

test_summary
