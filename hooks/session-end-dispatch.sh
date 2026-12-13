#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# SessionEnd Dispatcher — Consolidated hook runner (Phase 1 E7)
# Single registered SessionEnd entry for Claude Code:
#   1. hooks/workflow-verification.sh (read-only check BEFORE snapshot cleanup)
#   2. hooks/session-end.sh (metrics, auto-memory, learnings, handoff, cleanup)
#
# Dormant sessions with no session state, snapshot, reload signal, session dirs,
# or session title sentinels exit immediately with zero external spawns.
#
# Hook event: SessionEnd

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

STATE_ROOT="${HOME}/.claude-octopus"
[[ -d "$STATE_ROOT" ]] || exit 0

SESSION_FILE="${STATE_ROOT}/session.json"
SNAPSHOT_FILE="${STATE_ROOT}/.octo/pre-compact-snapshot.json"
RELOAD_FILE="${STATE_ROOT}/.reload-signal"
SESSIONS_DIR="${STATE_ROOT}/sessions"

_has_session_or_snap=false
[[ -f "$SESSION_FILE" || -f "$SNAPSHOT_FILE" ]] && _has_session_or_snap=true

_has_cleanup_work=false
if [[ "$_has_session_or_snap" == true || -e "$RELOAD_FILE" || -d "$SESSIONS_DIR" ]]; then
    _has_cleanup_work=true
else
    for _tf in "${STATE_ROOT}"/.session-titled-*; do
        if [[ -f "$_tf" ]]; then
            _has_cleanup_work=true
            break
        fi
    done
fi

# Fast exit on dormant sessions with nothing to verify or clean up.
if [[ "$_has_session_or_snap" != true && "$_has_cleanup_work" != true ]]; then
    exit 0
fi

# Resolve PLUGIN_ROOT in pure Bash when CLAUDE_PLUGIN_ROOT is set.
if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    PLUGIN_ROOT="$CLAUDE_PLUGIN_ROOT"
else
    _sed_src="${BASH_SOURCE[0]}"
    _sed_dir="${_sed_src%/*}"
    [[ "$_sed_dir" == "$_sed_src" ]] && _sed_dir="."
    PLUGIN_ROOT="$(CDPATH='' cd -P -- "$_sed_dir/.." && pwd -P)"
fi
HOOKS_DIR="${PLUGIN_ROOT}/hooks"

_sed_run_child() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" timeout -k 0.2 "$secs" "$@"
        return $?
    elif command -v gtimeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" gtimeout -k 0.2 "$secs" "$@"
        return $?
    elif command -v python3 >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" python3 -c '
import os, signal, subprocess, sys
secs = float(sys.argv[1])
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=secs))
except subprocess.TimeoutExpired:
    try:
        os.killpg(p.pid, signal.SIGTERM)
    except OSError:
        pass
    try:
        p.wait(timeout=0.2)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
    sys.exit(124)
' "$secs" "$@"
        return $?
    fi
    local _tmp_out=""
    _tmp_out="$(mktemp "${TMPDIR:-/tmp}/octo-sed-child.XXXXXX" 2>/dev/null || true)"
    if [[ -n "$_tmp_out" ]]; then
        local _rc=0
        (
            set -m
            CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "$@" <&3 3<&- >"$_tmp_out" &
            _pid=$!
            set +m
            (
                exec 3<&- </dev/null >/dev/null 2>&1
                sleep "$secs" &
                _spid=$!
                trap 'kill "$_spid" 2>/dev/null || true; exit 0' TERM INT
                wait "$_spid" 2>/dev/null || exit 0
                kill -TERM -- "-$_pid" 2>/dev/null || kill -TERM "$_pid" 2>/dev/null || true
                sleep 0.2 2>/dev/null || sleep 1 2>/dev/null || true
                kill -KILL -- "-$_pid" 2>/dev/null || kill -KILL "$_pid" 2>/dev/null || true
            ) &
            _wd=$!
            wait "$_pid" 2>/dev/null || _rc=$?
            kill -TERM "$_wd" 2>/dev/null || true
            wait "$_wd" 2>/dev/null || true
            exit "$_rc"
        ) 3<&0 || _rc=$?
        cat "$_tmp_out" 2>/dev/null || true
        rm -f "$_tmp_out" 2>/dev/null || true
        return "$_rc"
    fi
    CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "$@"
}

# 1. Verify multi-LLM workflow execution BEFORE session-end.sh removes pre-compact-snapshot.json,
#    bounded to 0.6s (+0.2s kill grace = 0.8s max) so verification + finalization (1.6s + 0.2s)
#    fit strictly inside the 3s SessionEnd host cap (2.6s worst-case serial budget).
if [[ "$_has_session_or_snap" == true && -x "${HOOKS_DIR}/workflow-verification.sh" ]]; then
    _sed_run_child 0.6 "${HOOKS_DIR}/workflow-verification.sh" || true
fi

# 2. Finalize metrics, persist auto-memory/learnings, write handoff, and clean artifacts.
if [[ "$_has_cleanup_work" == true && -x "${HOOKS_DIR}/session-end.sh" ]]; then
    _sed_run_child 1.6 "${HOOKS_DIR}/session-end.sh" || true
fi

exit 0
