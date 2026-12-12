#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Fleet dispatch guard
c9_begin_group fleet-dispatch-guard
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group fleet-dispatch-guard || exit 1
set +uo pipefail
# Ensures every parallel spawn_agent call site is wrapped with fleet_dispatch_begin/end.
# Prevents regression of issue #289 / #288: Agent Teams dispatch silently drops results
# when orchestrate.sh runs as a Bash tool subprocess.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Fleet Dispatch Guard"

# Files that contain parallel spawn_agent calls and must have fleet_dispatch_begin/end
FLEET_FILES=(
    "scripts/lib/workflows.sh"
    "scripts/lib/review.sh"
    "scripts/lib/yaml-workflow.sh"
)

test_fleet_guard_present() {
    test_case "fleet_dispatch_begin/end present in all parallel spawn files"
    local failed=0
    for rel in "${FLEET_FILES[@]}"; do
        local f="$PROJECT_ROOT/$rel"
        if ! grep -q "fleet_dispatch_begin" "$f" 2>/dev/null; then
            echo "  MISSING fleet_dispatch_begin in: $rel"
            failed=1
        fi
        if ! grep -q "fleet_dispatch_end" "$f" 2>/dev/null; then
            echo "  MISSING fleet_dispatch_end in: $rel"
            failed=1
        fi
    done
    [[ $failed -eq 0 ]] && test_pass || test_fail "One or more fleet dispatch sites are missing guards"
}

test_no_bare_force_legacy_export() {
    test_case "No raw OCTOPUS_FORCE_LEGACY_DISPATCH exports outside agent-sync.sh"
    local found
    found=$(grep -rn "export OCTOPUS_FORCE_LEGACY_DISPATCH" "$PROJECT_ROOT/scripts" \
        --include="*.sh" | grep -v "scripts/lib/agent-sync.sh" || true)
    if [[ -z "$found" ]]; then
        test_pass
    else
        test_fail "Raw export of OCTOPUS_FORCE_LEGACY_DISPATCH found (use fleet_dispatch_begin instead):
$found"
    fi
}

test_hooks_json_matchers() {
    test_case "Every hook block in hooks/claude-hooks.json has a matcher"
    local hooks_json="$PROJECT_ROOT/hooks/claude-hooks.json"
    if [[ ! -f "$hooks_json" ]]; then
        test_fail "hooks.json not found"
        return 1
    fi
    if ! python3 -m json.tool "$hooks_json" > /dev/null 2>&1; then
        test_fail "hooks.json is not valid JSON"
        return 1
    fi
    # Extract all hook-block objects and check each has "matcher"
    local missing
    missing=$(python3 - "$hooks_json" <<'EOF'
import json, sys
data = json.load(open(sys.argv[1]))
bad = []
for event, blocks in data.items():
    if not isinstance(blocks, list):
        continue
    for i, block in enumerate(blocks):
        if isinstance(block, dict) and "matcher" not in block:
            bad.append(f"{event}[{i}]")
if bad:
    print("Missing matcher in: " + ", ".join(bad))
    sys.exit(1)
EOF
)
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "$missing"
    fi
}

test_provider_pid_capture() {
    test_case "Parallel workflow waits track provider PIDs, not wrapper PIDs"

    local failed=0
    local pid_capture_files=(
        "scripts/lib/workflows.sh"
        "scripts/lib/yaml-workflow.sh"
        "scripts/lib/agent-utils.sh"
        "scripts/lib/parallel.sh"
        "scripts/lib/auto-route.sh"
        "scripts/async-tmux-features.sh"
    )
    local pid_capture_paths=()
    local rel
    for rel in "${pid_capture_files[@]}"; do
        pid_capture_paths+=("$PROJECT_ROOT/$rel")
    done

    if ! grep -q '^spawn_agent_capture_pid()' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
        echo "  MISSING spawn_agent_capture_pid helper in scripts/lib/spawn.sh"
        failed=1
    fi

    if ! sed -n '/^tangle_spawn_subtask()/,/^}/p' "$PROJECT_ROOT/scripts/lib/workflows.sh" | grep -q 'spawn_agent_capture_pid'; then
        echo "  MISSING provider PID capture in tangle_spawn_subtask"
        failed=1
    fi

    for rel in "${pid_capture_files[@]}"; do
        if ! grep -qE 'spawn_agent_capture_pid|tangle_spawn_subtask' "$PROJECT_ROOT/$rel"; then
            echo "  MISSING provider PID capture in: $rel"
            failed=1
        fi
    done

    local wrapper_tracking
    wrapper_tracking=$(
        {
            grep -RnE 'pids[^=]*[+]?=.*\$!' \
                "${pid_capture_paths[@]}" 2>/dev/null || true
            awk '
                /pid=\$!/ { pending=NR; line=$0; next }
                pending && NR <= pending + 5 && /pids/ { print FILENAME ":" pending ":" line " ... " $0; pending=0 }
                pending && NR > pending + 5 { pending=0 }
            ' "${pid_capture_paths[@]}" 2>/dev/null || true
            grep -RnE 'pid=\$\(spawn_agent[[:space:]]' \
                "${pid_capture_paths[@]}" 2>/dev/null || true
        } | sed '/^$/d'
    )
    if [[ -n "$wrapper_tracking" ]]; then
        echo "  Found wrapper PID tracking:"
        echo "$wrapper_tracking"
        failed=1
    fi

    [[ $failed -eq 0 ]] && test_pass || test_fail "Parallel workflow code still risks tracking short-lived spawn_agent wrapper PIDs"
}

test_fleet_guard_present
test_no_bare_force_legacy_export
test_hooks_json_matchers
test_provider_pid_capture

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group fleet-dispatch-guard "$group_pid"
set -e

# Dry run all
c9_begin_group dry-run-all
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group dry-run-all || exit 1
set +uo pipefail
# Tests dry-run mode for all commands

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Dry Run Mode"

test_probe_dry_run() {
    test_case "probe -n executes without errors"

    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test prompt" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "probe dry-run failed with exit code $exit_code"
    fi
}

test_grasp_dry_run() {
    test_case "grasp -n executes without errors"

    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n grasp "test prompt" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "grasp dry-run failed with exit code $exit_code"
    fi
}

test_tangle_dry_run() {
    test_case "tangle -n executes without errors"

    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test prompt" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "tangle dry-run failed with exit code $exit_code"
    fi
}

test_ink_dry_run() {
    test_case "ink -n executes without errors"

    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n ink "test prompt" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "ink dry-run failed with exit code $exit_code"
    fi
}

test_embrace_dry_run() {
    test_case "embrace -n executes without errors"

    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n embrace "test prompt" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "embrace dry-run failed with exit code $exit_code"
    fi
}

test_dry_run_no_api_calls() {
    test_case "Dry run doesn't make actual API calls"

    # Verify -n flag output contains dry-run indicators
    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || exit_code=$?

    if [[ $exit_code -ne 0 ]]; then
        test_fail "probe dry-run failed with exit code $exit_code"
    elif [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
    elif grep -Eqi "dry-run|would" <<< "$output"; then
        test_pass
    else
        test_fail "Dry-run output missing expected indicators"
    fi
}

# Run all tests
test_probe_dry_run
test_grasp_dry_run
test_tangle_dry_run
test_ink_dry_run
test_embrace_dry_run
test_dry_run_no_api_calls

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group dry-run-all "$group_pid"
set -e

(( group_failures == 0 ))
