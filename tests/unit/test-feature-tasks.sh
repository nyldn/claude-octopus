#!/usr/bin/env bash
set -euo pipefail
child_pid=""
ready_file=""
forward_interrupt() {
    trap '' INT TERM HUP
    if [[ -n "$child_pid" ]]; then
        local forward_signal="$1"
        # Bash backgrounds Python with SIGINT ignored until its handler is
        # installed. TERM is safe until Python publishes readiness.
        if [[ "$forward_signal" == INT && ! -f "$ready_file" ]]; then
            forward_signal=TERM
        fi
        kill -s "$forward_signal" "$child_pid" 2>/dev/null || true
        wait "$child_pid" || true
    fi
    exit "$2"
}
trap 'forward_interrupt INT 130' INT
trap 'forward_interrupt TERM 143' TERM
trap 'forward_interrupt HUP 129' HUP
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "portable task identities and validated waves"
source "$PROJECT_ROOT/scripts/lib/feature-tasks.sh"

test_case "actual Python helper covers identities, dependencies, authority and Git state"
mkdir -p "$TEST_TMP_DIR"
ready_file="$TEST_TMP_DIR/feature-tasks-ready"
# Defer an interrupt across the one command that starts the background child,
# so its PID is available even if the trap fires before the assignment.
pending_signal=""
pending_status=""
trap 'pending_signal=INT pending_status=130' INT
trap 'pending_signal=TERM pending_status=143' TERM
trap 'pending_signal=HUP pending_status=129' HUP
if [[ -z "$pending_signal" ]]; then
    TMPDIR="$TEST_TMP_DIR" OCTO_FEATURE_TASKS_READY="$ready_file" \
        python3 "$SCRIPT_DIR/feature-tasks-cases.py" &
    child_pid=$!
fi
trap 'forward_interrupt INT 130' INT
trap 'forward_interrupt TERM 143' TERM
trap 'forward_interrupt HUP 129' HUP
if [[ -n "$pending_signal" ]]; then
    forward_interrupt "$pending_signal" "$pending_status"
fi
child_rc=0
wait "$child_pid" || child_rc=$?
child_pid=""
if [[ "$child_rc" -eq 0 ]]; then
    test_pass
else
    test_fail "task helper behavioral fixture failed"
fi

test_case "source-safe Bash adapter returns legacy metadata without dispatch"
printf '# Tasks\nNo structured task metadata.\n' > "$TEST_TMP_DIR/tasks.md"
if octopus_feature_tasks_parse --tasks "$TEST_TMP_DIR/tasks.md" --feature-id cb796828-bdc3-4a2a-aea4-bf5f74722f61 > "$TEST_TMP_DIR/parsed.json" &&
   python3 -c 'import json,sys; value=json.load(open(sys.argv[1])); sys.exit(not (value["legacy"] is True and value["tasks"] == []))' "$TEST_TMP_DIR/parsed.json"; then
    test_pass
else
    test_fail "legacy input did not retain safe planning fallback"
fi
test_summary
