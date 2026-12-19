#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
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

_sub_run_child() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" timeout -k 1 "$secs" "$@"
        return $?
    elif command -v gtimeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" gtimeout -k 1 "$secs" "$@"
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
    _tmp_out="$(mktemp "${TMPDIR:-/tmp}/octo-sub-child.XXXXXX" 2>/dev/null || true)"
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
                sleep 1 2>/dev/null || true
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

_sub_session_json_maybe_active() {
    local sf="${WORKSPACE_DIR}/session.json"
    [[ -r "$sf" ]] || return 1
    local content=""
    IFS= read -r -d '' content < "$sf" || true
    [[ -n "$content" ]] || return 1
    if [[ "$content" != *'\u'* ]]; then
        local _active_re='"(status|workflow_status|phase_status)"[[:space:]]*:[[:space:]]*"(in_progress|active|running|started)"'
        [[ "$content" =~ $_active_re ]] || return 1
        local _done_re='"(current_phase|phase)"[[:space:]]*:[[:space:]]*"(complete|completed|finished|done)"'
        [[ "$content" =~ $_done_re ]] && return 1
    fi
    local _mtime="" _now=""
    case "${OSTYPE:-}" in
        darwin*|*bsd*) _mtime="$(stat -f '%m' "$sf" 2>/dev/null || true)" ;;
        *) _mtime="$(stat -c '%Y' -- "$sf" 2>/dev/null || true)" ;;
    esac
    printf -v _now '%(%s)T' -1 2>/dev/null || _now=""
    if [[ ! "$_now" =~ ^[0-9]+$ ]]; then
        _now="$(date +%s 2>/dev/null || true)"
    fi
    if [[ "$_mtime" =~ ^[0-9]+$ && "$_now" =~ ^[0-9]+$ ]]; then
        (( _now - _mtime > 86400 )) && return 1
    fi
    return 0
}

# Check whether agent-teams instruction JSONs exist (pure Bash glob, zero spawns).
_has_team_json=false
if [[ -d "$TEAMS_DIR" ]]; then
    for _tf in "$TEAMS_DIR"/*.json; do
        if [[ -f "$_tf" ]]; then
            _has_team_json=true
            break
        fi
    done
fi

# Skip spawning python3 in subagent-stop-gate.sh when STRICT=false, MIN_QUALITY=0,
# and not inside an active Octopus workflow.
_run_gate=false
if [[ "${OCTOPUS_SUBAGENT_GATE_STRICT:-false}" == "true" ]]; then
    _run_gate=true
elif [[ -n "${OCTOPUS_SUBAGENT_MIN_QUALITY:-}" && "${OCTOPUS_SUBAGENT_MIN_QUALITY:-0}" != "0" ]]; then
    _run_gate=true
elif [[ "$_has_team_json" == true \
     || -n "${OCTOPUS_WORKFLOW_PHASE:-}" \
     || -n "${OCTOPUS_ACTIVE_SKILL:-}" \
     || -f "${WORKSPACE_DIR}/.octo/pre-compact-snapshot.json" ]]; then
    _run_gate=true
else
    case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
        1|true|on|yes) _run_gate=true ;;
        *) _sub_session_json_maybe_active && _run_gate=true ;;
    esac
fi

# Pure-Bash usage logger for dormant completions (zero python3/jq/grep/sed/awk spawns)
# Keeps /octo:usage subagent-usage.jsonl populated even when strict gate checks are skipped.
_sub_json_escape() {
    local _s="$1"
    _s="${_s//\\/\\\\}"
    _s="${_s//\"/\\\"}"
    _s="${_s//$'\n'/\\n}"
    _s="${_s//$'\r'/\\r}"
    _s="${_s//$'\t'/\\t}"
    printf '%s' "$_s"
}

_sub_json_extract_raw() {
    local _raw="$1" _key="$2"
    local _re="\"${_key}\"[[:space:]]*:[[:space:]]*\"(([^\"\\\\]|\\\\.)*)\""
    if [[ "$_raw" =~ $_re ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    fi
}

_sub_log_usage_fast() {
    local _raw="$1"
    [[ "$_raw" == *"{"* ]] || return 0
    local _agent_id _agent_type _model _msg _chars _est_tokens _provider _ts _skill _phase _usage_dir
    _agent_id="$(_sub_json_extract_raw "$_raw" "agent_id")"
    _agent_type="$(_sub_json_extract_raw "$_raw" "agent_type")"
    _model="$(_sub_json_extract_raw "$_raw" "model")"
    [[ -n "$_model" ]] || _model="$(_sub_json_extract_raw "$_raw" "agent_model")"
    if [[ -z "$_model" ]]; then
        _model="$(_sub_json_escape "${OCTOPUS_RESOLVED_MODEL:-${OCTOPUS_MODEL:-}}")"
    fi
    _msg="$(_sub_json_extract_raw "$_raw" "last_assistant_message")"
    _chars="${#_msg}"
    if (( _chars > 0 )); then
        _est_tokens=$(( _chars / 4 ))
        (( _est_tokens < 1 )) && _est_tokens=1
    else
        _est_tokens=0
    fi
    case "$_agent_type" in
        [Cc][Oo][Dd][Ee][Xx]*) _provider="codex" ;;
        [Gg][Ee][Mm][Ii][Nn][Ii]*|[Aa][Gg][Yy]*|[Aa][Nn][Tt][Ii][Gg][Rr][Aa][Vv][Ii][Tt][Yy]*) _provider="agy" ;;
        [Cc][Ll][Aa][Uu][Dd][Ee]-[Ss][Dd][Kk]*) _provider="claude-sdk" ;;
        [Cc][Ll][Aa][Uu][Dd][Ee]*) _provider="claude" ;;
        [Oo][Pp][Ee][Nn][Rr][Oo][Uu][Tt][Ee][Rr]*) _provider="openrouter" ;;
        [Aa][Tt][Ll][Aa][Ss][Cc][Ll][Oo][Uu][Dd]*) _provider="atlascloud" ;;
        [Cc][Hh][Ee][Aa][Pp][Ee][Rr][Ii][Nn][Ff][Ee][Rr][Ee][Nn][Cc][Ee]*) _provider="cheaperinference" ;;
        [Uu][Bb][Ee][Rr][Ll][Ll][Mm]*) _provider="uberllm" ;;
        [Aa][Pp][Ii]-[Rr][Oo][Uu][Tt][Ee]*) _provider="api-route" ;;
        [Ll][Ii][Tt][Ee][Ll][Ll][Mm]*) _provider="litellm" ;;
        [Oo][Pp][Ee][Nn][Aa][Ii]-*) _provider="openai-compatible-agent" ;;
        [Pp][Ee][Rr][Pp][Ll][Ee][Xx][Ii][Tt][Yy]*) _provider="perplexity" ;;
        [Qq][Ww][Ee][Nn]*) _provider="qwen" ;;
        [Cc][Uu][Rr][Ss][Oo][Rr]-[Aa][Gg][Ee][Nn][Tt]*) _provider="cursor-agent" ;;
        [Gg][Rr][Oo][Kk]*) _provider="grok" ;;
        [Oo][Pp][Ee][Nn][Cc][Oo][Dd][Ee]*) _provider="opencode" ;;
        [Oo][Ll][Ll][Aa][Mm][Aa]*) _provider="ollama" ;;
        [Cc][Oo][Pp][Ii][Ll][Oo][Tt]*) _provider="copilot" ;;
        [Vv][Ii][Bb][Ee]*) _provider="vibe" ;;
        *) _provider="claude" ;;
    esac
    _ts=""
    TZ=UTC printf -v _ts '%(%Y-%m-%dT%H:%M:%SZ)T' -1 2>/dev/null || _ts=""
    [[ -n "$_ts" ]] || _ts="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf '1970-01-01T00:00:00Z')"
    _skill="$(_sub_json_escape "${OCTOPUS_ACTIVE_SKILL:-}")"
    _phase="$(_sub_json_escape "${OCTOPUS_WORKFLOW_PHASE:-}")"
    _usage_dir="${WORKSPACE_DIR}/usage"
    (
        mkdir -p "$_usage_dir" 2>/dev/null || exit 0
        printf '{"ts":"%s","source":"subagent-stop-dispatch","agent_id":"%s","agent_type":"%s","provider":"%s","model":"%s","skill":"%s","phase":"%s","chars_out":%d,"est_tokens_out":%d,"quality":null}\n' \
            "$_ts" "$_agent_id" "$_agent_type" "$_provider" "$_model" "$_skill" "$_phase" "$_chars" "$_est_tokens" \
            >> "${_usage_dir}/subagent-usage.jsonl"
    ) 2>/dev/null || true
}

# 1. Run subagent-stop-gate.sh FIRST so lock contention in capture can never skip
#    strict-mode blocking or usage logging, and flush its output immediately.
#    When optional quality/strict checks are skipped, still record the usage row
#    in pure Bash so /octo:usage sees ordinary completions without spawning python3.
_gate_rc=0
if [[ "$_run_gate" == true && -x "${HOOKS_DIR}/subagent-stop-gate.sh" ]]; then
    printf '%s' "$STDIN_DATA" | _sub_run_child 4 "${HOOKS_DIR}/subagent-stop-gate.sh" || _gate_rc=$?
else
    _sub_log_usage_fast "$STDIN_DATA"
fi

# 2. Capture subagent output only when agent-teams instruction JSONs actually exist,
#    bounded strictly within the remaining SubagentStop hook budget.
if [[ "$_has_team_json" == true && -x "${HOOKS_DIR}/subagent-result-capture.sh" ]]; then
    _cap_lock_wait="${OCTO_LOCK_WAIT_SECS:-2}"
    case "$_cap_lock_wait" in
        ''|*[!0-9]*) _cap_lock_wait=2 ;;
        *) [[ "$_cap_lock_wait" -gt 2 ]] && _cap_lock_wait=2 ;;
    esac
    printf '%s' "$STDIN_DATA" | OCTO_LOCK_WAIT_SECS="$_cap_lock_wait" _sub_run_child 3 "${HOOKS_DIR}/subagent-result-capture.sh" >/dev/null || true
fi

exit "$_gate_rc"
