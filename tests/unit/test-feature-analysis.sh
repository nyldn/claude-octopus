#!/usr/bin/env bash
# Run the actual offline analyser and check that sourcing preserves the caller.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Deterministic feature analysis"
test_case "functional CLI fixtures without provider calls"
if PYTHONDONTWRITEBYTECODE=1 python3 "$SCRIPT_DIR/feature_analysis_fixture.py" \
    "$SCRIPT_DIR/../../scripts/helpers/feature-analysis.py"; then
    test_pass
else
    test_fail "feature analysis fixture failed"
fi
test_case "library is source safe under Bash 3.2"
if /bin/bash -c '
    set +e +u
    before_flags=$-
    before_pwd=$PWD
    before_traps=$(trap -p)
    source "$1"
    source "$1"
    [[ "$before_flags" == "$-" && "$before_pwd" == "$PWD" && "$before_traps" == "$(trap -p)" ]]
    declare -F octo_feature_analyze >/dev/null
' feature-analysis "$SCRIPT_DIR/../../scripts/lib/feature-analysis.sh"; then
    test_pass
else
    test_fail "source changed caller state or helper missing"
fi
test_case "confined root crosses an execute-only ancestor"
# Hosted CI temp dirs are readable, so build the 0711-style ancestor explicitly.
# Without O_PATH (macOS) the helper keeps O_RDONLY, which cannot cross it.
if ! python3 -I -c 'import os; os.O_PATH' 2>/dev/null; then
    test_skip "os.O_PATH is unavailable on this platform"
else
traverse_tmp="$(mktemp -d)"
mkdir -p "$traverse_tmp/outer/project"
chmod 0111 "$traverse_tmp/outer"
if PYTHONDONTWRITEBYTECODE=1 python3 -I - "$SCRIPT_DIR/../../scripts/helpers/feature-analysis.py" \
    "$traverse_tmp/outer/project" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("feature_analysis", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
root = module.ConfinedRoot(sys.argv[2])
os.listdir(root.fd)  # The root itself must still be readable.
root.close()
PY
then
    test_pass
else
    test_fail "ConfinedRoot needs read access to every ancestor"
fi
chmod 0755 "$traverse_tmp/outer"
rm -rf "$traverse_tmp"
fi
test_summary
