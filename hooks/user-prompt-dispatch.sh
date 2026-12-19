#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# UserPromptSubmit Dispatcher — Consolidated hook runner (Phase 1 E2)
# Single registered UserPromptSubmit entry for Claude Code:
#   1. hooks/user-prompt-submit.sh (explicit /octo:* aliases, auto-titling, opt-in router)
#   2. hooks/done-criteria.sh (opt-in or active-workflow compound task guard)
#   3. hooks/github-work-queue-watch.sh (opt-in maintainer queue watch)
#
# Dormant ordinary prompts exit early in pure Bash with zero external tool spawns.
# When multiple sub-hooks emit output, sessionTitle and additionalContext are
# merged into a single UserPromptSubmit JSON response.
#
# Hook event: UserPromptSubmit

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Provider subprocesses are internal dispatches, never new user prompts.
[[ "${OCTOPUS_PROVIDER_CHILD:-false}" == "true" ]] && exit 0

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
    _upd_src="${BASH_SOURCE[0]}"
    _upd_dir="${_upd_src%/*}"
    [[ "$_upd_dir" == "$_upd_src" ]] && _upd_dir="."
    PLUGIN_ROOT="$(CDPATH='' cd -P -- "$_upd_dir/.." && pwd -P)"
fi
HOOKS_DIR="${PLUGIN_ROOT}/hooks"

_upd_read_file() {
    local _f="$1" _out_var="$2" _buf=""
    [[ -r "$_f" ]] || return 1
    IFS= read -r -d '' _buf < "$_f" || true
    printf -v "$_out_var" '%s' "$_buf"
    return 0
}

# Pure-Bash screening for all 3 sub-hooks before spawning any subprocess.
_upd_run_router=false
if [[ -n "${OCTOPUS_AUTO_ROUTER_MODE:-}${OCTOPUS_AUTO_INVOKE:-}" ]]; then
    _upd_run_router=true
else
    case "$STDIN_DATA" in
        *[Oo][Cc][Tt][Oo]:*)
            _upd_run_router=true
            ;;
    esac
fi
if [[ "$_upd_run_router" != true ]]; then
    for _rf in \
        "${PLUGIN_ROOT}/settings.json" \
        "${PLUGIN_ROOT}/.claude-plugin/settings.json" \
        "${HOME}/.claude-octopus/preferences.json"
    do
        _rtext=""
        if _upd_read_file "$_rf" _rtext; then
            case "$_rtext" in
                *'"OCTOPUS_AUTO_ROUTER_MODE"'*|*'"OCTOPUS_AUTO_INVOKE"'*|*'"auto_router_mode"'*|*'"auto_invoke"'*)
                    _upd_run_router=true
                    break
                    ;;
            esac
        fi
    done
fi

_upd_session_json_maybe_active() {
    local sf="${HOME}/.claude-octopus/session.json"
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

_upd_run_done=false
if [[ "${OCTO_DONE_CRITERIA:-}" == "on" ]]; then
    _upd_run_done=true
else
    case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
        1|true|on|yes) _upd_run_done=true ;;
        *) _upd_session_json_maybe_active && _upd_run_done=true ;;
    esac
fi

_upd_run_gh_queue=false
[[ "${OCTOPUS_GITHUB_WORK_QUEUE:-off}" == "on" ]] && _upd_run_gh_queue=true

# Fast exit on dormant ordinary prompts (zero python3/jq/grep/sed/awk spawns).
if [[ "$_upd_run_router" != true && "$_upd_run_done" != true && "$_upd_run_gh_queue" != true ]]; then
    exit 0
fi

_UPD_OUTPUTS=()
_UPD_COUNT=0
_upd_record_output() {
    local trimmed="$1"
    while [[ "$trimmed" == [[:space:]]* ]]; do trimmed="${trimmed#?}"; done
    while [[ "$trimmed" == *[[:space:]] ]]; do trimmed="${trimmed%?}"; done
    if [[ -n "$trimmed" ]]; then
        _UPD_OUTPUTS+=("$trimmed")
        _UPD_COUNT=$((_UPD_COUNT + 1))
    fi
}

_upd_run_child() {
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
    _tmp_out="$(mktemp "${TMPDIR:-/tmp}/octo-upd-child.XXXXXX" 2>/dev/null || true)"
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

if [[ "$_upd_run_router" == true && -x "${HOOKS_DIR}/user-prompt-submit.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | _upd_run_child 4 "${HOOKS_DIR}/user-prompt-submit.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

if [[ "$_upd_run_done" == true && -x "${HOOKS_DIR}/done-criteria.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | _upd_run_child 2 "${HOOKS_DIR}/done-criteria.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

if [[ "$_upd_run_gh_queue" == true && -x "${HOOKS_DIR}/github-work-queue-watch.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | _upd_run_child 3 "${HOOKS_DIR}/github-work-queue-watch.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

[[ $_UPD_COUNT -eq 0 ]] && exit 0

if [[ $_UPD_COUNT -eq 1 ]]; then
    printf '%s\n' "${_UPD_OUTPUTS[0]}"
    exit 0
fi

# Merge sessionTitle + additionalContext from multiple UserPromptSubmit outputs.
# Stream payloads over NUL-delimited stdin to avoid OS MAX_ARG_STRLEN limits on large prompts.
if command -v python3 >/dev/null 2>&1; then
    printf '%s\0' "${_UPD_OUTPUTS[@]}" | python3 -c '
import json, sys

title = ""
ctx_parts = []
for raw in sys.stdin.read().split("\0"):
    raw = raw.strip()
    if not raw:
        continue
    try:
        obj = json.loads(raw)
    except Exception:
        ctx_parts.append(raw)
        continue
    if not isinstance(obj, dict):
        ctx_parts.append(raw)
        continue
    hso = obj.get("hookSpecificOutput") if isinstance(obj.get("hookSpecificOutput"), dict) else {}
    t = hso.get("sessionTitle") or obj.get("sessionTitle")
    if not title and isinstance(t, str) and t:
        title = t
    ac = hso.get("additionalContext") or obj.get("additionalContext")
    if isinstance(ac, str) and ac:
        ctx_parts.append(ac)

hso_out = {"hookEventName": "UserPromptSubmit"}
if title:
    hso_out["sessionTitle"] = title
if ctx_parts:
    hso_out["additionalContext"] = "\n\n".join(ctx_parts)
if len(hso_out) > 1:
    print(json.dumps({"hookSpecificOutput": hso_out}))
'
    exit 0
elif command -v jq >/dev/null 2>&1; then
    # Stream outputs over NUL-delimited stdin to avoid OS MAX_ARG_STRLEN limits.
    printf '%s\0' "${_UPD_OUTPUTS[@]}" | jq -Rsc '
        split("\u0000")
        | map(select(length > 0))
        | reduce .[] as $raw ({title: "", ctx: []};
            ($raw | try fromjson catch null) as $obj
            | if ($obj | type) == "object" then
                ((if ($obj.hookSpecificOutput | type) == "object" then $obj.hookSpecificOutput else {} end) as $hso
                 | (($hso.sessionTitle // $obj.sessionTitle) as $t
                    | if .title == "" and ($t | type) == "string" and ($t | length) > 0 then .title = $t else . end)
                 | (($hso.additionalContext // $obj.additionalContext) as $ac
                    | if ($ac | type) == "string" and ($ac | length) > 0 then .ctx += [$ac] else . end))
              else
                .ctx += [$raw]
              end)
        | ({hookEventName: "UserPromptSubmit"}
           + (if .title != "" then {sessionTitle: .title} else {} end)
           + (if (.ctx | length) > 0 then {additionalContext: (.ctx | join("\n\n"))} else {} end))
        | if length > 1 then {hookSpecificOutput: .} else empty end
    '
    exit 0
fi

# Pure-Bash parser-less merger: combine sessionTitle + additionalContext across all outputs.
_upd_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

_upd_extract_json_string_after_key() {
    local key="$2" search="$1" rest="" tail="" bs='\' masked="" prefix=""
    while [[ "$search" == *"\"${key}\""* ]]; do
        rest="${search#*\"${key}\"}"
        search="$rest"
        while [[ "$rest" == [[:space:]]* ]]; do rest="${rest#?}"; done
        [[ "$rest" == :* ]] || continue
        rest="${rest#:}"
        while [[ "$rest" == [[:space:]]* ]]; do rest="${rest#?}"; done
        [[ "$rest" == '"'* ]] || continue
        tail="${rest#\"}"
        masked="${tail//"$bs$bs"/__}"
        masked="${masked//"$bs"\"/__}"
        [[ "$masked" == *'"'* ]] || return 1
        prefix="${masked%%\"*}"
        printf '%s' "${tail:0:${#prefix}}"
        return 0
    done
    return 1
}

_title_esc=""
_ctx_esc=""
for _raw in "${_UPD_OUTPUTS[@]}"; do
    if [[ "$_raw" == '{'*'}' ]]; then
        _matched=false
        _t_raw="$(_upd_extract_json_string_after_key "$_raw" "sessionTitle" 2>/dev/null || true)"
        _ac_raw="$(_upd_extract_json_string_after_key "$_raw" "additionalContext" 2>/dev/null || true)"
        if [[ -n "$_t_raw" ]]; then
            [[ -z "$_title_esc" ]] && _title_esc="$_t_raw"
            _matched=true
        fi
        if [[ -n "$_ac_raw" ]]; then
            _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_ac_raw}"
            _matched=true
        fi
        if [[ "$_matched" != true ]]; then
            _compact="${_raw//[[:space:]]/}"
            case "$_compact" in
                '{}'|'{"continue":true}'|'{"continue":false}'|'{"suppressOutput":true}'|'{"suppressOutput":false}')
                    ;;
                *)
                    _plain_esc="$(_upd_json_escape "$_raw")"
                    _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_plain_esc}"
                    ;;
            esac
        fi
    else
        _plain_esc="$(_upd_json_escape "$_raw")"
        _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_plain_esc}"
    fi
done
if [[ -n "$_title_esc" && -n "$_ctx_esc" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s","additionalContext":"%s"}}\n' "$_title_esc" "$_ctx_esc"
elif [[ -n "$_title_esc" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s"}}\n' "$_title_esc"
elif [[ -n "$_ctx_esc" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"%s"}}\n' "$_ctx_esc"
fi
exit 0
