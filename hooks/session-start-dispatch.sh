#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# SessionStart Dispatcher — Consolidated hook runner (Phase 1 E1)
# Single registered SessionStart entry for Claude Code:
#   1. scripts/helpers/ensure-plugin-root.sh (skipped when stable root already matches)
#   2. hooks/context-reinforcement.sh (only when profile + active workflow can allow it)
#   3. hooks/auto-router-inject.sh (only when opt-in router settings/env present)
#   4. hooks/session-start-memory.sh (skipped on steady-state dormant sessions when
#      install-state.json is already fresh and .setup-complete exists)
#   5. hooks/statusline-auto-repair.sh (only when Octopus statusline is installed/referenced)
#   6. hooks/version-advisory.sh (only after first run when last_seen_version != current)
#   7. hooks/plugin-update-advisory.sh (only after first run)
#   8. hooks/fable5-inject.sh (only when Fable 5 pin or OCTOPUS_FABLE5_MODE=on)
#   9. hooks/discipline-inject.sh (only when discipline.conf sets OCTOPUS_DISCIPLINE=on)
#
# Merges systemMessage and hookSpecificOutput.additionalContext into at most one
# JSON object on stdout. Keeps dormant sessions fast with zero wasted library loads.
#
# Hook event: SessionStart

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Read stdin once linearly (only when stdin is not a terminal).
STDIN_DATA=""
if [[ ! -t 0 ]]; then
    if command -v timeout >/dev/null 2>&1; then
        STDIN_DATA="$(timeout 3 cat 2>/dev/null || true)"
    else
        STDIN_DATA="$(cat 2>/dev/null || true)"
    fi
fi

# Resolve PLUGIN_ROOT in pure Bash when CLAUDE_PLUGIN_ROOT is set.
if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    PLUGIN_ROOT="$CLAUDE_PLUGIN_ROOT"
else
    _ssd_src="${BASH_SOURCE[0]}"
    _ssd_dir="${_ssd_src%/*}"
    [[ "$_ssd_dir" == "$_ssd_src" ]] && _ssd_dir="."
    PLUGIN_ROOT="$(CDPATH='' cd -P -- "$_ssd_dir/.." && pwd -P)"
fi
PLUGIN_ROOT_PHYS="$(CDPATH='' cd -P -- "$PLUGIN_ROOT" 2>/dev/null && pwd -P)" || PLUGIN_ROOT_PHYS="$PLUGIN_ROOT"
HOOKS_DIR="${PLUGIN_ROOT}/hooks"

_ssd_read_file() {
    local _f="$1" _out_var="$2" _buf=""
    [[ -r "$_f" ]] || return 1
    IFS= read -r -d '' _buf < "$_f" || true
    printf -v "$_out_var" '%s' "$_buf"
    return 0
}

_ssd_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

_ssd_extract_json_string_after_key() {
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

# Pure-Bash steady-state check for install-state.json so dormant sessions avoid
# sourcing lifecycle.sh (~150ms) when the recorded claude entry already matches.
_ssd_install_state_fresh() {
    local state_file="${OCTOPUS_INSTALL_STATE_FILE:-${HOME}/.claude-octopus/install-state.json}"
    local stable_root="${OCTOPUS_STABLE_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}"
    local manifest="${PLUGIN_ROOT_PHYS}/.claude-plugin/plugin.json"
    [[ -f "$state_file" && ! -L "$state_file" && -r "$state_file" ]] || return 1
    [[ -z "${OCTOPUS_HOST:-}${OCTOPUS_INSTALL_SCOPE:-}${OCTOPUS_CONTEXT_PROFILE:-}${OCTOPUS_HOOK_PROFILE:-}" ]] || return 1
    [[ -z "${CODEX_THREAD_ID:-}${CODEX_SESSION_ID:-}${CODEX_PLUGIN_ROOT:-}${CODEX_SANDBOX:-}${DROID_PLUGIN_ROOT:-}" ]] || return 1
    case "$PLUGIN_ROOT_PHYS" in */.codex/*|*/codex-skills*) return 1 ;; esac
    [[ -n "${CODEX_HOME:-}" && "$PLUGIN_ROOT_PHYS" == "${CODEX_HOME%/}/plugins/cache/"* ]] && return 1
    [[ ! -r "${HOME}/.claude-octopus/user-config.json" ]] || return 1
    [[ -r "$manifest" ]] || return 1

    local manifest_text="" cur_ver="" state_text=""
    _ssd_read_file "$manifest" manifest_text || return 1
    cur_ver="$(_ssd_extract_json_string_after_key "$manifest_text" "version" 2>/dev/null || true)"
    [[ -n "$cur_ver" ]] || return 1

    _ssd_read_file "$state_file" state_text || return 1
    while [[ "$state_text" == *$'\n' ]]; do state_text="${state_text%$'\n'}"; done
    [[ -n "$state_text" && "$state_text" != *$'\n'* ]] || return 1
    [[ "$state_text" == '{'*'}}' && "$state_text" != *'}{'* && "$state_text" != *'} {'* ]] || return 1
    [[ "$state_text" == *'"schema":2'* && "$state_text" == *'"hosts":{'* ]] || return 1

    local ver_esc="" root_esc="" stable_esc="" expected=""
    ver_esc="$(_ssd_json_escape "$cur_ver")"
    root_esc="$(_ssd_json_escape "$PLUGIN_ROOT_PHYS")"
    stable_esc="$(_ssd_json_escape "$stable_root")"
    expected="\"claude\":{\"host\":\"claude\",\"plugin_version\":\"${ver_esc}\",\"plugin_root\":\"${root_esc}\",\"stable_root\":\"${stable_esc}\",\"install_scope\":\"user\",\"context_profile\":\"core\",\"hook_profile\":\"core\",\"recorded_at\":\""
    [[ "$state_text" == *"$expected"* ]]
}

# Snapshot first-run markers BEFORE session-start-memory.sh touches .setup-complete
# so version-advisory.sh and plugin-update-advisory.sh stay silent on first run.
VERSION_STATE_DIR="${OCTOPUS_STATE_DIR:-${HOME}/.claude-octopus}"
UPDATE_STATE_DIR="${OCTOPUS_UPDATE_STATE_DIR:-${OCTOPUS_STATE_DIR:-${HOME}/.claude-octopus}}"
HAD_VERSION_SETUP=false
[[ -f "${VERSION_STATE_DIR}/.setup-complete" ]] && HAD_VERSION_SETUP=true
HAD_UPDATE_SETUP=false
[[ -f "${UPDATE_STATE_DIR}/.setup-complete" ]] && HAD_UPDATE_SETUP=true

# Collect raw outputs from invoked sub-hooks (count tracked separately for Bash 3.2 set -u).
_SSD_OUTPUTS=()
_SSD_COUNT=0
_ssd_record_output() {
    local raw="$1"
    local trimmed="$raw"
    while [[ "$trimmed" == [[:space:]]* ]]; do trimmed="${trimmed#?}"; done
    while [[ "$trimmed" == *[[:space:]] ]]; do trimmed="${trimmed%?}"; done
    if [[ -n "$trimmed" ]]; then
        _SSD_OUTPUTS+=("$trimmed")
        _SSD_COUNT=$((_SSD_COUNT + 1))
    fi
}

_ssd_run_child() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" timeout "$secs" "$@"
        return $?
    elif command -v gtimeout >/dev/null 2>&1; then
        CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" gtimeout "$secs" "$@"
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
    CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "$@"
}

# 1. scripts/helpers/ensure-plugin-root.sh (side-effect only)
STABLE_ROOT="${HOME}/.claude-octopus/plugin"
_ssd_stable_ok=false
if [[ -d "$STABLE_ROOT" && -x "$STABLE_ROOT/scripts/orchestrate.sh" ]]; then
    _ssd_stable_phys="$(CDPATH='' cd -P -- "$STABLE_ROOT" 2>/dev/null && pwd -P || true)"
    [[ -n "$_ssd_stable_phys" && "$_ssd_stable_phys" == "$PLUGIN_ROOT_PHYS" ]] && _ssd_stable_ok=true
fi
if [[ "$_ssd_stable_ok" != true && -x "${PLUGIN_ROOT}/scripts/helpers/ensure-plugin-root.sh" ]]; then
    _ssd_run_child 5 "${PLUGIN_ROOT}/scripts/helpers/ensure-plugin-root.sh" >/dev/null || true
fi

# 2. hooks/context-reinforcement.sh (only when profile + workflow can be active)
_ssd_run_ctx_reinf=false
_ssd_workflow_possible=false
case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
    1|true|on|yes) _ssd_workflow_possible=true ;;
    *) [[ -r "${HOME}/.claude-octopus/session.json" ]] && _ssd_workflow_possible=true ;;
esac
if [[ "$_ssd_workflow_possible" == true ]]; then
    if [[ -n "${OCTOPUS_HOOK_PROFILE_CONFIG:-}" ]]; then
        _ssd_run_ctx_reinf=true
    elif [[ -n "${OCTOPUS_HOOK_PROFILE:-}" ]]; then
        case "$OCTOPUS_HOOK_PROFILE" in
            orchestration|workflow|full|all) _ssd_run_ctx_reinf=true ;;
        esac
    elif [[ -n "${OCTOPUS_CONTEXT_PROFILE:-}" ]]; then
        case "$OCTOPUS_CONTEXT_PROFILE" in
            orchestration|workflow|full|all) _ssd_run_ctx_reinf=true ;;
        esac
    elif [[ -r "${HOME}/.claude-octopus/user-config.json" ]]; then
        _ssd_run_ctx_reinf=true
    fi
fi
if [[ "$_ssd_run_ctx_reinf" == true && -x "${HOOKS_DIR}/context-reinforcement.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | _ssd_run_child 10 "${HOOKS_DIR}/context-reinforcement.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
fi

# 3. hooks/auto-router-inject.sh (only when opt-in router env or settings exist)
if [[ "${OCTOPUS_PROVIDER_CHILD:-false}" != "true" && -x "${HOOKS_DIR}/auto-router-inject.sh" ]]; then
    _ssd_run_router=false
    if [[ -n "${OCTOPUS_AUTO_ROUTER_MODE:-}${OCTOPUS_AUTO_INVOKE:-}" ]]; then
        _ssd_run_router=true
    else
        for _rf in \
            "${PLUGIN_ROOT}/settings.json" \
            "${PLUGIN_ROOT}/.claude-plugin/settings.json" \
            "${HOME}/.claude-octopus/preferences.json"
        do
            _rtext=""
            if _ssd_read_file "$_rf" _rtext; then
                case "$_rtext" in
                    *'"OCTOPUS_AUTO_ROUTER_MODE"'*|*'"OCTOPUS_AUTO_INVOKE"'*|*'"auto_router_mode"'*|*'"auto_invoke"'*)
                        _ssd_run_router=true
                        break
                        ;;
                esac
            fi
        done
    fi
    if [[ "$_ssd_run_router" == true ]]; then
        _out="$(printf '%s' "$STDIN_DATA" | _ssd_run_child 3 "${HOOKS_DIR}/auto-router-inject.sh" 2>/dev/null || true)"
        _ssd_record_output "$_out"
    fi
fi

# 4. hooks/session-start-memory.sh
_ssd_run_memory=false
if [[ ! -f "${HOME}/.claude-octopus/.setup-complete" \
      || "${OCTOPUS_REMOTE_SESSION:-false}" == "true" \
      || "${OCTOPUS_SESSION_MEMORY:-off}" == "on" \
      || "$_ssd_workflow_possible" == true ]]; then
    _ssd_run_memory=true
elif ! _ssd_install_state_fresh; then
    _ssd_run_memory=true
fi
if [[ "$_ssd_run_memory" == true && -x "${HOOKS_DIR}/session-start-memory.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | _ssd_run_child 10 "${HOOKS_DIR}/session-start-memory.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
fi

# 5. hooks/statusline-auto-repair.sh (side-effect only)
if [[ -x "${HOOKS_DIR}/statusline-auto-repair.sh" ]]; then
    _ssd_run_sl=false
    if [[ -f "${HOME}/.claude-octopus/statusline.sh" ]]; then
        _ssd_run_sl=true
    else
        _sl_text=""
        if _ssd_read_file "${HOME}/.claude/settings.json" _sl_text; then
            case "$_sl_text" in
                *claude-octopus/statusline.sh*|*plugins/cache/nyldn-plugins/octo/*)
                    _ssd_run_sl=true
                    ;;
            esac
        fi
    fi
    if [[ "$_ssd_run_sl" == true ]]; then
        _ssd_run_child 5 "${HOOKS_DIR}/statusline-auto-repair.sh" >/dev/null || true
    fi
fi

# 6. hooks/version-advisory.sh (only after first run when version may have changed)
if [[ "$HAD_VERSION_SETUP" == true && -f "${PLUGIN_ROOT}/.claude-plugin/plugin.json" && -x "${HOOKS_DIR}/version-advisory.sh" ]]; then
    _ssd_run_ver=true
    _v_manifest="" _v_state="" _v_cur="" _v_last=""
    if _ssd_read_file "${PLUGIN_ROOT}/.claude-plugin/plugin.json" _v_manifest \
        && _ssd_read_file "${VERSION_STATE_DIR}/state.json" _v_state; then
        _v_cur="$(_ssd_extract_json_string_after_key "$_v_manifest" "version" 2>/dev/null || true)"
        _v_last="$(_ssd_extract_json_string_after_key "$_v_state" "last_seen_version" 2>/dev/null || true)"
        if [[ -n "$_v_cur" && -n "$_v_last" && "$_v_cur" == "$_v_last" ]]; then
            _ssd_run_ver=false
        fi
    fi
    if [[ "$_ssd_run_ver" == true ]]; then
        _out="$(_ssd_run_child 5 "${HOOKS_DIR}/version-advisory.sh" 2>/dev/null || true)"
        _ssd_record_output "$_out"
    fi
fi

# 7. hooks/plugin-update-advisory.sh (only after first run)
if [[ "$HAD_UPDATE_SETUP" == true && -x "${HOOKS_DIR}/plugin-update-advisory.sh" ]]; then
    _out="$(_ssd_run_child 5 "${HOOKS_DIR}/plugin-update-advisory.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
fi

# 8. hooks/fable5-inject.sh (pure-Bash env gate)
_ssd_run_fable=false
case "${OCTOPUS_FABLE5_MODE:-auto}" in
    off) _ssd_run_fable=false ;;
    on)  _ssd_run_fable=true ;;
    *)
        for _fm in "${OCTOPUS_OPUS_MODEL:-}" "${OCTOPUS_CLAUDE_SDK_MODEL:-}" \
            "${OCTOPUS_CLAUDE_MODEL:-}" "${CLAUDE_MODEL:-}"; do
            case "$_fm" in
                claude-fable-5|claude-fable-5-1|claude-fable-5-2) _ssd_run_fable=true; break ;;
            esac
        done
        ;;
esac
if [[ "$_ssd_run_fable" == true && -x "${HOOKS_DIR}/fable5-inject.sh" ]]; then
    _out="$(_ssd_run_child 3 "${HOOKS_DIR}/fable5-inject.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
fi

# 9. hooks/discipline-inject.sh (pure-Bash file gate)
_disc_conf="${HOME}/.claude-octopus/config/discipline.conf"
_disc_text=""
if _ssd_read_file "$_disc_conf" _disc_text && [[ "$_disc_text" == *OCTOPUS_DISCIPLINE=on* ]] && [[ -x "${HOOKS_DIR}/discipline-inject.sh" ]]; then
    _out="$(_ssd_run_child 3 "${HOOKS_DIR}/discipline-inject.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
fi

# Emit nothing if no sub-hook produced output.
[[ $_SSD_COUNT -eq 0 ]] && exit 0

# Single output fast path: preserve byte-for-byte output without spawning a merger.
if [[ $_SSD_COUNT -eq 1 ]]; then
    printf '%s\n' "${_SSD_OUTPUTS[0]}"
    exit 0
fi

# Merge multiple SessionStart outputs into one valid Claude Code JSON object.
if command -v python3 >/dev/null 2>&1; then
    printf '%s\0' "${_SSD_OUTPUTS[@]}" | python3 -c '
import json, sys

sys_msgs = []
ctx_parts = []
for raw in sys.stdin.read().split("\0"):
    raw = raw.strip()
    if not raw:
        continue
    try:
        obj = json.loads(raw)
    except Exception:
        # Plain-text SessionStart stdout is injected into Claude model context.
        ctx_parts.append(raw)
        continue
    if not isinstance(obj, dict):
        ctx_parts.append(raw)
        continue
    sm = obj.get("systemMessage")
    if isinstance(sm, str) and sm:
        sys_msgs.append(sm)
    hso = obj.get("hookSpecificOutput")
    ac = None
    if isinstance(hso, dict) and isinstance(hso.get("additionalContext"), str) and hso["additionalContext"]:
        ac = hso["additionalContext"]
    elif isinstance(obj.get("additionalContext"), str) and obj["additionalContext"]:
        ac = obj["additionalContext"]
    if ac:
        ctx_parts.append(ac)

out = {}
if sys_msgs:
    out["systemMessage"] = "\n\n".join(sys_msgs)
if ctx_parts:
    out["hookSpecificOutput"] = {
        "hookEventName": "SessionStart",
        "additionalContext": "\n\n".join(ctx_parts),
    }
if out:
    print(json.dumps(out))
'
    exit 0
elif command -v jq >/dev/null 2>&1; then
    _sys_joined=""
    _ctx_joined=""
    for _raw in "${_SSD_OUTPUTS[@]}"; do
        if printf '%s' "$_raw" | jq -e 'type == "object"' >/dev/null 2>&1; then
            _sm="$(printf '%s' "$_raw" | jq -r '.systemMessage // empty' 2>/dev/null || true)"
            _ac="$(printf '%s' "$_raw" | jq -r '.hookSpecificOutput.additionalContext // .additionalContext // empty' 2>/dev/null || true)"
            [[ -n "$_sm" ]] && _sys_joined="${_sys_joined:+${_sys_joined}$'\n\n'}${_sm}"
            [[ -n "$_ac" ]] && _ctx_joined="${_ctx_joined:+${_ctx_joined}$'\n\n'}${_ac}"
        else
            # Plain-text SessionStart stdout belongs in model-facing additionalContext.
            _ctx_joined="${_ctx_joined:+${_ctx_joined}$'\n\n'}${_raw}"
        fi
    done
    if [[ -n "$_sys_joined" || -n "$_ctx_joined" ]]; then
        jq -cn --arg sm "$_sys_joined" --arg ac "$_ctx_joined" '
            (if $sm != "" then {systemMessage: $sm} else {} end) +
            (if $ac != "" then {hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ac}} else {} end)
        '
    fi
    exit 0
fi

# Pure-Bash parser-less merger: combine every output into one valid JSON object.
_sys_esc=""
_ctx_esc=""
for _raw in "${_SSD_OUTPUTS[@]}"; do
    if [[ "$_raw" == '{'*'}' ]]; then
        _matched=false
        _sm_raw="$(_ssd_extract_json_string_after_key "$_raw" "systemMessage" 2>/dev/null || true)"
        _ac_raw="$(_ssd_extract_json_string_after_key "$_raw" "additionalContext" 2>/dev/null || true)"
        if [[ -n "$_sm_raw" ]]; then
            _sys_esc="${_sys_esc:+${_sys_esc}\\n\\n}${_sm_raw}"
            _matched=true
        fi
        if [[ -n "$_ac_raw" ]]; then
            _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_ac_raw}"
            _matched=true
        fi
        if [[ "$_matched" != true && "$_raw" != "{}" ]]; then
            _plain_esc="$(_ssd_json_escape "$_raw")"
            _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_plain_esc}"
        fi
    else
        _plain_esc="$(_ssd_json_escape "$_raw")"
        _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_plain_esc}"
    fi
done
if [[ -n "$_sys_esc" && -n "$_ctx_esc" ]]; then
    printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$_sys_esc" "$_ctx_esc"
elif [[ -n "$_sys_esc" ]]; then
    printf '{"systemMessage":"%s"}\n' "$_sys_esc"
elif [[ -n "$_ctx_esc" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$_ctx_esc"
fi
exit 0
