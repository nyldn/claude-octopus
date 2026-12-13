#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# SubagentStop Dispatcher — Consolidated hook runner (Phase 1 E6)
# Single registered SubagentStop entry for Claude Code:
#   1. hooks/subagent-result-capture.sh (skipped when $TEAMS_DIR has no *.json files)
#   2. hooks/subagent-stop-gate.sh (provider attribution, usage logging, optional strict gate)
#
# Hook event: SubagentStop

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Require stdin payload.
[[ -t 0 ]] && exit 0
if command -v timeout >/dev/null 2>&1; then
    STDIN_DATA="$(timeout 3 cat 2>/dev/null || true)"
else
    STDIN_DATA="$(cat 2>/dev/null || true)"
fi
[[ -z "$STDIN_DATA" ]] && exit 0

# Resolve PLUGIN_ROOT in pure Bash when CLAUDE_PLUGIN_ROOT is set.
if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    PLUGIN_ROOT="$CLAUDE_PLUGIN_ROOT"
else
    _ssd_src="${BASH_SOURCE[0]}"
    _ssd_dir="${_ssd_src%/*}"
    [[ "$_ssd_dir" == "$_ssd_src" ]] && _ssd_dir="."
    PLUGIN_ROOT="$(CDPATH='' cd -P -- "$_ssd_dir/.." && pwd -P)"
fi
HOOKS_DIR="${PLUGIN_ROOT}/hooks"

WORKSPACE_DIR="${OCTOPUS_WORKSPACE:-${HOME}/.claude-octopus}"
TEAMS_DIR="${WORKSPACE_DIR}/agent-teams"

# 1. Capture subagent output only when agent-teams instruction JSONs actually exist.
_has_team_json=false
if [[ -d "$TEAMS_DIR" ]]; then
    for _tf in "$TEAMS_DIR"/*.json; do
        if [[ -f "$_tf" ]]; then
            _has_team_json=true
            break
        fi
    done
fi
if [[ "$_has_team_json" == true && -x "${HOOKS_DIR}/subagent-result-capture.sh" ]]; then
    printf '%s' "$STDIN_DATA" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "${HOOKS_DIR}/subagent-result-capture.sh" >/dev/null || true
fi

# 2. Run subagent-stop-gate.sh (usage logging + optional strict block decision).
if [[ -x "${HOOKS_DIR}/subagent-stop-gate.sh" ]]; then
    _gate_rc=0
    printf '%s' "$STDIN_DATA" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "${HOOKS_DIR}/subagent-stop-gate.sh" || _gate_rc=$?
    exit "$_gate_rc"
fi

exit 0
