#!/bin/bash
# Claude Octopus Budget Gate Hook (v8.7.0)
# PreToolUse hook that enforces session cost budget
# Reads OCTOPUS_MAX_COST_USD and compares against metrics-session.json
# Returns JSON decision: {"decision": "continue|block", "reason": "..."}
set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


config_lib="${BASH_SOURCE[0]%/*}/../scripts/lib/user-config.sh"
source "$config_lib"
budget="$(octo_user_config_resolve max_cost_usd)"
[[ "$budget" == .* ]] && budget="0$budget"
[[ "$budget" =~ ^[0-9]+([.][0-9]+)?([eE][+-]?[0-9]+)?$ ]] || exit 0
[[ "$budget" =~ ^0+([.]0+)?([eE][+-]?[0-9]+)?$ ]] && exit 0

# Read tool input from stdin (not used for budget check but required by hook protocol)
if command -v timeout &>/dev/null; then
    timeout 3 cat > /dev/null 2>&1 || true
else
    cat > /dev/null 2>&1 || true
fi

# Locate metrics file
metrics_dir="${WORKSPACE_DIR:-${HOME}/.claude-octopus}"
metrics_file="${metrics_dir}/metrics-session.json"

if [[ ! -f "$metrics_file" ]]; then
    : # pass-through — current hook schema treats silence as continue
    exit 0
fi

# Requires jq for JSON parsing
if ! command -v jq &>/dev/null; then
    : # pass-through — current hook schema treats silence as continue
    exit 0
fi

# Sum estimated_cost_usd from session metrics
current_cost=$(jq -r '.totals.estimated_cost_usd // 0' "$metrics_file" 2>/dev/null || echo "0")

# Compare using awk (portable float comparison)
budget_status=$(awk -v current="$current_cost" -v budget="$budget" '
BEGIN {
    if (current + 0 >= budget + 0) {
        print "over"
    } else if (current + 0 >= (budget + 0) * 0.8) {
        print "warning"
    } else {
        print "ok"
    }
}')

case "$budget_status" in
    over)
        echo "{\"decision\": \"block\", \"reason\": \"Session cost \$${current_cost} exceeds budget \$${budget}. Set OCTOPUS_MAX_COST_USD to increase limit.\"}"
        ;;
    warning)
        echo "{\"decision\": \"continue\", \"reason\": \"Budget warning: \$${current_cost} of \$${budget} used (80%+ threshold)\"}"
        ;;
    *)
        : # pass-through — current hook schema treats silence as continue
        ;;
esac

exit 0
