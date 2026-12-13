#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${1:-}" != --fixture-child ]]; then
    exec python3 -B "$SCRIPT_DIR/../fixtures/vibe_keyring/supervise.py" \
        "$BASH" "$SCRIPT_DIR/test-vibe-keyring.sh" --fixture-child
fi
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Vibe keyring readiness"
test_case "keyring readiness, isolation and setup regressions"
if python3 "$SCRIPT_DIR/test-vibe-keyring.py"; then
    test_pass
else
    test_fail "Vibe keyring regression suite failed"
fi
test_summary
