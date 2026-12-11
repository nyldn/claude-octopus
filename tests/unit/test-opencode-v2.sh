#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "OpenCode CLI compatibility"
test_case "v1/v2 dispatch, discovery, live login and failure contracts"

child_pid=""
pending_signal=""
pending_status=""
forward_interrupt() {
    if [[ -z "$child_pid" ]]; then
        pending_signal="$1"
        pending_status="$2"
        return
    fi
    trap '' INT TERM
    kill -s "$1" "$child_pid" 2>/dev/null || true
    wait "$child_pid" || true
    exit "$2"
}
trap 'forward_interrupt INT 130' INT
trap 'forward_interrupt TERM 143' TERM
python3 "$SCRIPT_DIR/test-opencode-v2.py" &
child_pid=$!
if [[ -n "$pending_signal" ]]; then
    forward_interrupt "$pending_signal" "$pending_status"
fi
if wait "$child_pid"; then test_pass; else test_fail "OpenCode compatibility regression"; fi
test_summary
