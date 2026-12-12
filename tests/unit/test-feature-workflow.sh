#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ "${1:-}" != --fixture-child ]]; then
    exec python3 -S -B "$SCRIPT_DIR/../fixtures/feature_workflow/supervise.py" \
        "$BASH" "$SCRIPT_DIR/test-feature-workflow.sh" --fixture-child
fi

export TEST_TMP_DIR="${TEST_TMP_DIR:?missing suite workspace}/framework"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "feature workflow"
test_case "actual Python helper acceptance"
if python3 -S -B "$SCRIPT_DIR/test-feature-workflow.py" --fixture-child; then
    test_pass
else
    test_fail "Python acceptance failed"
fi
test_summary
