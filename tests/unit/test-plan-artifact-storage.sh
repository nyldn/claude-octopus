#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'plan-artifact-storage
        develop-md-file-resolution' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
plan-artifact-storage)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Plan artifact storage"

# These fixtures seed Claude sessions, including when another host launches them.
export OCTOPUS_HOST=claude

RESOLVER="$PROJECT_ROOT/scripts/plan-storage.sh"
HOOK="$PROJECT_ROOT/hooks/plan-mode-interceptor.sh"

case_root="$TEST_TMP_DIR/plan-artifact-storage"
mkdir -p "$case_root"
test_home="$case_root/home"
mkdir -p "$test_home"
test_home="$(cd "$test_home" && pwd -P)"
case_root="$(cd "$case_root" && pwd -P)"

test_case "home-directory plans use octo-owned storage, never global Claude config"
home_plan_dir="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=home-session" \
    "$RESOLVER" create "$test_home")"
if [[ -d "$home_plan_dir" && "$home_plan_dir" == "$test_home/.claude-octopus/"* &&
      "$home_plan_dir" != "$test_home/.claude/"* ]]; then
    test_pass
else
    test_fail "unexpected plan directory: $home_plan_dir"
fi

test_case "sequential plans in one non-project session never overwrite"
home_plan_dir_2="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=home-session" \
    "$RESOLVER" create "$test_home")"
if [[ -d "$home_plan_dir_2" && "$home_plan_dir_2" != "$home_plan_dir" ]]; then
    test_pass
else
    test_fail "resolver reused a run directory: $home_plan_dir_2"
fi

test_case "current returns the latest directory for the same session and workspace"
current_plan_dir="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=home-session" \
    "$RESOLVER" current "$test_home")"
if [[ "$current_plan_dir" == "$home_plan_dir_2" ]]; then
    test_pass
else
    test_fail "expected $home_plan_dir_2, got $current_plan_dir"
fi

test_case "git projects store plans under a project-owned namespace"
project="$case_root/project"
mkdir -p "$project/subdir"
git -C "$project" init -q
project_plan_dir="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=project-session" \
    "$RESOLVER" create "$project/subdir")"
if [[ -d "$project_plan_dir" && "$project_plan_dir" == "$project/.octo/plans/"* ]]; then
    test_pass
else
    test_fail "unexpected project plan directory: $project_plan_dir"
fi

test_case "marker-file projects resolve from nested directories"
marker_project="$case_root/marker-project"
mkdir -p "$marker_project/app/src"
: > "$marker_project/package.json"
marker_plan_dir="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=marker-session" \
    "$RESOLVER" create "$marker_project/app/src")"
if [[ -d "$marker_plan_dir" && "$marker_plan_dir" == "$marker_project/.octo/plans/"* ]]; then
    test_pass
else
    test_fail "unexpected marker plan directory: $marker_plan_dir"
fi

test_case "each Writing Plans skill resolves a real destination before the host saves"
if (
    for tree in .claude/skills skills codex-skills; do
        skill="$PROJECT_ROOT/$tree/skill-writing-plans/SKILL.md"
        recipe=$(awk '
            /^### Plan Storage/ { section = 1 }
            section && /^\x60\x60\x60bash$/ { code = 1; next }
            code && /^\x60\x60\x60$/ { exit }
            code { print }
        ' "$skill")
        fixture=(env "HOME=$test_home")
        if [[ "$tree" == codex-skills ]]; then
            fixture+=("OCTOPUS_HOST=codex" "CLAUDE_PLUGIN_ROOT=" "CODEX_PLUGIN_ROOT=$PROJECT_ROOT"
                "CODEX_SESSION_ID=writing-plans")
        else
            fixture+=("OCTOPUS_HOST=claude" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" "CODEX_PLUGIN_ROOT="
                "CLAUDE_CODE_SESSION_ID=writing-plans")
        fi
        cd "$project/subdir" || exit 1

        custom_root="$case_root/custom writing plans"
        for storage_root in "" "$custom_root"; do
            plan_path=$("${fixture[@]}" "OCTOPUS_SESSION_PLANS=$storage_root" bash -c "$recipe") || exit 1
            current=$("${fixture[@]}" "OCTOPUS_SESSION_PLANS=$storage_root" "$RESOLVER" current "$PWD") || exit 1
            expected_root="${storage_root:-$project/.octo/plans}"
            if [[ "$plan_path" != "$current/session-plan.md" ||
                  "$current" != "$expected_root/"* || -e "$plan_path" ]]; then
                printf '%s returned an unusable destination: %s\n' "$tree" "$plan_path" >&2
                exit 1
            fi
            printf '# Example plan\n' > "$plan_path" || exit 1
            grep -Fxq '# Example plan' "$plan_path" || exit 1
        done
        if "${fixture[@]}" "OCTOPUS_SESSION_PLANS=relative/path" bash -c "$recipe" \
            > "$case_root/writing-plan.out" 2> "$case_root/writing-plan.err"; then
            printf '%s accepted invalid plan storage\n' "$tree" >&2
            exit 1
        fi
        [[ ! -s "$case_root/writing-plan.out" ]] &&
            grep -Fq 'must be an absolute path' "$case_root/writing-plan.err" || exit 1
    done
); then test_pass; else test_fail "Writing Plans did not use the resolver before saving"; fi

test_case "home-directory marker files cannot redirect plans into global Claude config"
: > "$test_home/package.json"
guarded_home_dir="$(env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=guard-session" \
    "$RESOLVER" create "$test_home")"
if [[ "$guarded_home_dir" == "$test_home/.claude-octopus/"* &&
      "$guarded_home_dir" != "$test_home/.claude/"* ]]; then
    test_pass
else
    test_fail "home guard failed: $guarded_home_dir"
fi

test_case "relative configured roots fail closed"
if env "HOME=$test_home" "OCTOPUS_SESSION_PLANS=relative/plans" \
    "CLAUDE_CODE_SESSION_ID=bad-root" "$RESOLVER" create "$case_root" >/dev/null 2>&1; then
    test_fail "relative OCTOPUS_SESSION_PLANS was accepted"
else
    test_pass
fi

test_case "configured roots cannot target the global Claude config directory"
mkdir -p "$test_home/.claude"
if env "HOME=$test_home" "OCTOPUS_SESSION_PLANS=$test_home/.claude/plans" \
    "CLAUDE_CODE_SESSION_ID=bad-global-root" "$RESOLVER" create "$case_root" >/dev/null 2>&1; then
    test_fail "global Claude config storage was accepted"
elif [[ -e "$test_home/.claude/plans" ]]; then
    test_fail "rejected storage still created a directory in global Claude config"
else
    test_pass
fi

test_case "configured roots cannot reach global Claude config through a symlink"
ln -s "$test_home/.claude" "$case_root/global-config-link"
if env "HOME=$test_home" "OCTOPUS_SESSION_PLANS=$case_root/global-config-link/plans" \
    "CLAUDE_CODE_SESSION_ID=bad-symlink-root" "$RESOLVER" create "$case_root" >/dev/null 2>&1; then
    test_fail "symlinked global Claude config storage was accepted"
elif [[ -e "$test_home/.claude/plans" ]]; then
    test_fail "rejected symlink storage still created a global config directory"
else
    test_pass
fi

test_case "configured roots reject redundant separators before directory creation"
if env "HOME=$test_home" "OCTOPUS_SESSION_PLANS=$test_home//.claude/plans" \
    "CLAUDE_CODE_SESSION_ID=bad-empty-component-root" "$RESOLVER" create "$case_root" >/dev/null 2>&1; then
    test_fail "storage root with an empty path component was accepted"
elif [[ -e "$test_home/.claude/plans" ]]; then
    test_fail "rejected storage still created a directory in global Claude config"
else
    test_pass
fi

test_case "configured roots cannot reach global Claude config through dot-dot traversal"
mkdir -p "$test_home/work"
if env "HOME=$test_home" "OCTOPUS_SESSION_PLANS=$test_home/work/../.claude/plans" \
    "CLAUDE_CODE_SESSION_ID=bad-traversal-root" "$RESOLVER" create "$case_root" >/dev/null 2>&1; then
    test_fail "dot-dot traversal into global Claude config was accepted"
elif [[ -e "$test_home/.claude/plans" ]]; then
    test_fail "rejected dot-dot storage still created a global config directory"
else
    test_pass
fi

test_case "pointer metadata cannot reach global Claude config through a symlink"
pointer_attack_home="$case_root/pointer-attack-home"
pointer_attack_project="$case_root/pointer-attack-project"
mkdir -p "$pointer_attack_home/.claude" "$pointer_attack_project"
: > "$pointer_attack_project/package.json"
ln -s "$pointer_attack_home/.claude" "$pointer_attack_home/.claude-octopus"
pointer_failure=""
if env "HOME=$pointer_attack_home" "CLAUDE_CODE_SESSION_ID=pointer-attack" \
    "$RESOLVER" create "$pointer_attack_project" >/dev/null 2>&1; then
    pointer_failure="symlinked pointer storage was accepted"
elif [[ -e "$pointer_attack_home/.claude/state" ]]; then
    pointer_failure="rejected pointer storage still wrote into global Claude config"
fi
pointer_attack_checksum="$(printf '%s' "$pointer_attack_project" | cksum | awk '{print $1}')"
pointer_attack_file="$pointer_attack_home/.claude/state/plan-artifacts/pointer-attack/$pointer_attack_checksum.path"
pointer_attack_plan="$pointer_attack_project/.octo/plans/seeded-current-plan"
mkdir -p "${pointer_attack_file%/*}" "$pointer_attack_plan"
printf '%s\n%s\n' "$pointer_attack_project" "$pointer_attack_plan" > "$pointer_attack_file"
if [[ -n "$pointer_failure" ]]; then
    test_fail "$pointer_failure"
elif env "HOME=$pointer_attack_home" "CLAUDE_CODE_SESSION_ID=pointer-attack" \
    "$RESOLVER" current "$pointer_attack_project" >/dev/null 2>&1; then
    test_fail "current accepted a valid-looking pointer through a symlinked namespace"
else
    test_pass
fi

test_case "interrupted pointer writes remove their temporary file"
interrupt_bin="$case_root/interrupt-bin"
interrupt_home="$case_root/interrupt-home"
interrupt_project="$case_root/interrupt-project"
mkdir -p "$interrupt_bin" "$interrupt_home" "$interrupt_project"
apply_fixture="$interrupt_bin/mv"
printf '%s\n' '#!/bin/sh' 'kill -TERM "$PPID"' 'sleep 1' 'exit 143' > "$apply_fixture"
chmod +x "$apply_fixture"
interrupt_status=0
env "PATH=$interrupt_bin:$PATH" "HOME=$interrupt_home" \
    "CLAUDE_CODE_SESSION_ID=pointer-interrupt" \
    "$RESOLVER" create "$interrupt_project" >/dev/null 2>&1 || interrupt_status=$?
if [[ "$interrupt_status" -eq 143 ]] &&
   [[ -d "$interrupt_home/.claude-octopus/state/plan-artifacts/pointer-interrupt" ]] &&
   [[ -z "$(find "$interrupt_home/.claude-octopus/state/plan-artifacts/pointer-interrupt" \
       -type f -name '*.tmp.*' -print -quit)" ]]; then
    test_pass
else
    test_fail "interrupted write exited $interrupt_status or left temporary pointer metadata"
fi

test_case "plan-mode hook loads the latest intent contract from the shared resolver"
printf '%s\n' "unique intent contract body" > "$home_plan_dir_2/session-intent.md"
hook_output="$(cd "$case_root" && \
    printf '%s' '{"session_id":"home-session","cwd":"'"$test_home"'"}' | \
    env "HOME=$test_home" "CLAUDE_CODE_SESSION_ID=" "CLAUDE_SESSION_ID=" \
    "CLAUDE_CODE_SESSION=" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" \
    "CODEX_SESSION_ID=foreign-codex-session" "$HOOK")"
if [[ "$hook_output" == *"$home_plan_dir_2/session-intent.md"* &&
      "$hook_output" == *"unique intent contract body"* ]]; then
    test_pass
else
    test_fail "hook did not load the current resolved intent contract"
fi

test_case "plan command and review skills use the shared resolver"
if grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/commands/plan.md" >/dev/null &&
   grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/.cursor-plugin/commands/octo-plan.md" >/dev/null &&
   grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/.claude/skills/skill-intent-contract/SKILL.md" >/dev/null &&
   grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/.claude/skills/skill-staged-review/SKILL.md" >/dev/null &&
   grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/skills/skill-intent-contract/SKILL.md" >/dev/null &&
   grep -Fc 'scripts/plan-storage.sh' "$PROJECT_ROOT/skills/skill-staged-review/SKILL.md" >/dev/null; then
    test_pass
else
    test_fail "one or more plan consumers bypass the shared resolver"
fi

test_case "plan commands check degraded plan mode before creating storage"
plan_guard_line="$(awk '/MANDATORY: Detect Plan Mode Write Conflict Before Starting/ { print NR; exit }' \
    "$PROJECT_ROOT/commands/plan.md")"
plan_storage_line="$(awk '/Resolve Plan Storage Location/ { print NR; exit }' \
    "$PROJECT_ROOT/commands/plan.md")"
plan_provider_line="$(awk '/^### Provider preflight$/ { print NR; exit }' \
    "$PROJECT_ROOT/commands/plan.md")"
cursor_guard_line="$(awk '/MANDATORY: Detect Plan Mode Write Conflict Before Starting/ { print NR; exit }' \
    "$PROJECT_ROOT/.cursor-plugin/commands/octo-plan.md")"
cursor_storage_line="$(awk '/Resolve Plan Storage Location/ { print NR; exit }' \
    "$PROJECT_ROOT/.cursor-plugin/commands/octo-plan.md")"
cursor_provider_line="$(awk '/^### Provider preflight$/ { print NR; exit }' \
    "$PROJECT_ROOT/.cursor-plugin/commands/octo-plan.md")"
if [[ -n "$plan_guard_line" && -n "$plan_storage_line" &&
      -n "$plan_provider_line" && -n "$cursor_guard_line" &&
      -n "$cursor_storage_line" && -n "$cursor_provider_line" &&
      "$plan_guard_line" -lt "$plan_storage_line" &&
      "$plan_guard_line" -lt "$plan_provider_line" &&
      "$cursor_guard_line" -lt "$cursor_storage_line" &&
      "$cursor_guard_line" -lt "$cursor_provider_line" ]]; then
    test_pass
else
    test_fail "one or more plan commands perform setup before checking degraded mode"
fi

test_case "plan completion messages use bullets and typed text fences"
completion_contract_failed=false
for plan_command in \
    "$PROJECT_ROOT/commands/plan.md" \
    "$PROJECT_ROOT/.cursor-plugin/commands/octo-plan.md"; do
    completion_block="$(sed -n '/^- \*\*Show completion message/,/^### Step 6:/p' "$plan_command")"
    if ! grep -Fc -- '- **Save plan to `${OCTO_PLAN_DIR}/session-plan.md`:**' "$plan_command" >/dev/null ||
       ! grep -Fc -- '- **Display the plan to the user**' "$plan_command" >/dev/null ||
       [[ "$completion_block" != *'- **Show completion message with the resolved absolute path:**'* ]] ||
       [[ "$completion_block" != *'```text'* ]]; then
        completion_contract_failed=true
        break
    fi
done
if [[ "$completion_contract_failed" == "false" ]]; then
    test_pass
else
    test_fail "one or more plan completion sections regressed its Markdown structure"
fi

test_case "plan examples do not advertise the obsolete project .claude path"
if grep -c '/path/to/project/.claude/session-plan.md' "$PROJECT_ROOT/commands/plan.md" >/dev/null; then
    test_fail "plan example still reports the obsolete project .claude path"
else
    test_pass
fi

test_summary
;;

develop-md-file-resolution)
# Static regression checks for /octo:develop Markdown plan reference handling.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "develop Markdown plan resolution"

# These tests exercise tangle dispatch/validation behavior, not contextual review.
export OCTOPUS_TANGLE_CODE_REVIEW=false
source "$PROJECT_ROOT/scripts/lib/testing.sh"

assert_has() {
    local pattern="$1"
    local label="$2"
    test_case "$label"
    if grep -qE "$pattern" "$WORKFLOWS"; then
        test_pass
    else
        test_fail "pattern not found: $pattern"
    fi
}

assert_lacks() {
    local pattern="$1"
    local label="$2"
    test_case "$label"
    if grep -qE "$pattern" "$WORKFLOWS"; then
        test_fail "unexpected pattern found: $pattern"
    else
        test_pass
    fi
}

assert_lacks 'grep -oE .*\.\.md.*head -1|grep -oE .*\\.md.*head -1' \
    "plan reference scan avoids grep|head pipeline"

assert_has 'trimmed_prompt=' \
    "plan reference handling detects file-only prompts"

assert_has 'resolved_prompt="\$\{prompt\}' \
    "plan reference handling preserves surrounding user instructions"

assert_has 'build_tangle_subtask_prompt "\$resolved_prompt"' \
    "direct fallback receives resolved prompt"

# shellcheck source=/dev/null
source "$WORKFLOWS"

CAPTURED_DECOMPOSE_PROMPT=""
CAPTURED_VALIDATE_PROMPT=""
CYAN=""
MAGENTA=""
NC=""
TMUX_MODE=false
DRY_RUN=false
SUPPORTS_PARALLEL_FILE_SAFETY=false
RESULTS_DIR="$TEST_TMP_DIR/develop-md-resolution"
LOGS_DIR="$RESULTS_DIR/logs"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
mkdir -p "$WORKSPACE_DIR/.octo/agents"
DECOMPOSE_CAPTURE_FILE="$RESULTS_DIR/decompose.prompt"

test_case "default Tangle run IDs stay unique within the same second"
date() {
    if [[ "${1:-}" == "+%s" ]]; then
        printf '%s\n' "1234567890"
        return 0
    fi
    command date "$@"
}
first_run_id=$(tangle_next_run_id)
second_run_id=$(tangle_next_run_id)
unset -f date
if [[ "$first_run_id" != "$second_run_id" ]] && \
   [[ "$first_run_id" == 1234567890-* ]] && \
   [[ "$second_run_id" == 1234567890-* ]]; then
    test_pass
else
    test_fail "same-second Tangle run IDs collided: $first_run_id"
fi

test_case "direct Tangle ID allocation prunes expired reservations"
tangle_reservation_dir="$WORKSPACE_DIR/.octo/task-ids"
expired_tangle_reservation="$tangle_reservation_dir/expired-tangle-reservation"
find "$tangle_reservation_dir" -type f -name '.pruned-*' -delete 2>/dev/null || true
: > "$expired_tangle_reservation"
touch -t 202001010000 "$expired_tangle_reservation"
tangle_next_run_id >/dev/null
if [[ ! -e "$expired_tangle_reservation" ]]; then
    test_pass
else
    test_fail "expired direct Tangle reservation was not pruned"
fi

log() { :; }
octopus_phase_banner() { :; }
design_review_ceremony() { :; }
display_workflow_cost_estimate() { return 0; }
reset_provider_lockouts() { :; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'REASONS: fixture decomposition is adequate' 'SCOPE_REVIEW: NONE'
        return 0
    fi
    printf '%s' "$2" > "$DECOMPOSE_CAPTURE_FILE"
    printf '%s\n' "1. [CODING] Validate resolved plan context. Files: scripts/lib/workflows.sh — Task: validate the resolved plan context"
}
validate_tangle_results() {
    CAPTURED_VALIDATE_PROMPT="$2"
}
spawn_agent_capture_pid() {
    local task_id="$3"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
    printf '12345\n'
}

run_tangle_case() {
    CAPTURED_DECOMPOSE_PROMPT=""
    CAPTURED_VALIDATE_PROMPT=""
    rm -f "$DECOMPOSE_CAPTURE_FILE"
    tangle_develop "$1" >/dev/null || return 1
    [[ -f "$DECOMPOSE_CAPTURE_FILE" ]] && CAPTURED_DECOMPOSE_PROMPT=$(<"$DECOMPOSE_CAPTURE_FILE")
}

test_case "plan file references inject content while preserving prompt text"
plan_file="$RESULTS_DIR/session-plan.md"
printf '%s\n' "Update scripts/lib/workflows.sh with the regression fix." > "$plan_file"
run_tangle_case "please implement $plan_file carefully"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"please implement"* ]] && \
   [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"Update scripts/lib/workflows.sh with the regression fix."* ]]; then
    test_pass
else
    test_fail "resolved prompt did not preserve instructions and plan content"
fi

test_case "validation receives resolved plan content"
if [[ "$CAPTURED_VALIDATE_PROMPT" == *"Update scripts/lib/workflows.sh with the regression fix."* ]]; then
    test_pass
else
    test_fail "validate_tangle_results received raw prompt instead of resolved content"
fi

test_case "plan-prefixed Markdown references inject even without a plan-like filename"
notes_file="$RESULTS_DIR/implementation-notes.md"
printf '%s\n' "Fix scripts/lib/testing.sh fallback behavior." > "$notes_file"
run_tangle_case "implement plan:$notes_file next"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"implement plan:$notes_file next"* ]] && \
   [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"Fix scripts/lib/testing.sh fallback behavior."* ]]; then
    test_pass
else
    test_fail "explicit plan: reference did not inject non-plan Markdown content"
fi

test_case "bare plan.md references inject content"
bare_plan_dir="$RESULTS_DIR/bare-plan"
mkdir -p "$bare_plan_dir"
bare_plan_file="$bare_plan_dir/plan.md"
printf '%s\n' "Apply the bare plan.md workflow fix." > "$bare_plan_file"
run_tangle_case "implement $bare_plan_file"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"Apply the bare plan.md workflow fix."* ]]; then
    test_pass
else
    test_fail "bare plan.md was not treated as an eligible plan file"
fi

test_case "bare SPEC.md references inject content case-insensitively"
spec_file="$RESULTS_DIR/SPEC.md"
printf '%s\n' "Apply the explicit specification safely." > "$spec_file"
run_tangle_case "implement $spec_file"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"Apply the explicit specification safely."* ]]; then
    test_pass
else
    test_fail "bare SPEC.md was not treated as an eligible context file"
fi

test_case "bare BRIEF.md references inject content case-insensitively"
brief_file="$RESULTS_DIR/BRIEF.md"
printf '%s\n' "Apply the explicit brief safely." > "$brief_file"
run_tangle_case "implement $brief_file"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"Apply the explicit brief safely."* ]]; then
    test_pass
else
    test_fail "bare BRIEF.md was not treated as an eligible context file"
fi

test_case "wildcard-looking Markdown tokens are not glob-expanded"
glob_dir="$RESULTS_DIR/glob-case"
mkdir -p "$glob_dir"
printf '%s\n' "This file should not be injected from a wildcard prompt." > "$glob_dir/noise.md"
(
    cd "$glob_dir"
    run_tangle_case "review *.md"
)
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"This file should not be injected"* ]]; then
    test_fail "wildcard token was expanded and injected as a plan file"
else
    test_pass
fi

test_case "plain Markdown filenames ending in plan.md are not treated as plans unless deliberate"
false_positive_file="$RESULTS_DIR/floorplan.md"
printf '%s\n' "This floorplan note must not be injected automatically." > "$false_positive_file"
run_tangle_case "review $false_positive_file for context"
if [[ "$CAPTURED_DECOMPOSE_PROMPT" == *"This floorplan note must not be injected automatically."* ]]; then
    test_fail "non-deliberate floorplan.md content was injected as a plan"
else
    test_pass
fi

test_case "deadline override marks stalled subtasks as timed out"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
mkdir -p "$WORKSPACE_DIR/.octo/agents"
LOG_CAPTURE_FILE="$RESULTS_DIR/tangle-deadline.log"
DATE_COUNTER_FILE="$RESULTS_DIR/date-counter"
SLEEP_COUNTER_FILE="$RESULTS_DIR/sleep-counter"
EXPECTED_DONE_FILE="$WORKSPACE_DIR/.octo/agents/tangle-100-0.done"
printf '0' > "$DATE_COUNTER_FILE"
printf '0' > "$SLEEP_COUNTER_FILE"
rm -f "$EXPECTED_DONE_FILE" "$LOG_CAPTURE_FILE"

log() {
    printf '%s %s\n' "${1:-}" "${2:-}" >> "$LOG_CAPTURE_FILE"
}
run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'REASONS: stalled fixture decomposition is adequate' 'SCOPE_REVIEW: NONE'
        return 0
    fi
    printf '%s\n' "1. [CODING] stalled implementation. Files: scripts/lib/workflows.sh — Task: implement the requested change"
}
spawn_agent_capture_pid() {
    printf '%s\n' "999999"
}
sleep() {
    local count
    count=$(<"$SLEEP_COUNTER_FILE")
    count=$((count + 1))
    printf '%s' "$count" > "$SLEEP_COUNTER_FILE"

    # On the pre-override implementation this prevents the test from looping
    # forever while still failing the behavioral assertion below.
    if [[ $count -ge 2 && ! -f "$EXPECTED_DONE_FILE" ]]; then
        printf '%s\n' "0" > "$EXPECTED_DONE_FILE"
    fi
}
date() {
    if [[ "${1:-}" == "+%s" ]]; then
        local count
        count=$(<"$DATE_COUNTER_FILE")
        count=$((count + 1))
        printf '%s' "$count" > "$DATE_COUNTER_FILE"
        if [[ $count -le 2 ]]; then
            printf '%s\n' "100"
        else
            printf '%s\n' "102"
        fi
        return 0
    fi
    command date "$@"
}

CAPTURED_VALIDATE_PROMPT=""
deadline_override_ok=false
if OCTOPUS_TANGLE_RUN_ID=100 OCTOPUS_TANGLE_DEADLINE=1 \
   tangle_develop "deadline override task" >/dev/null 2>&1 && \
   grep -q "deadline exceeded" "$LOG_CAPTURE_FILE" && \
   grep -q "finished with status: timeout" "$LOG_CAPTURE_FILE" && \
   [[ "$CAPTURED_VALIDATE_PROMPT" == "deadline override task" ]]; then
    deadline_override_ok=true
fi
unset -f date
unset -f sleep

if [[ "$deadline_override_ok" == "true" ]]; then
    test_pass
else
    test_fail "OCTOPUS_TANGLE_DEADLINE did not force a stalled subtask timeout"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
