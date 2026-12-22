#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# SessionStart Dispatcher — Consolidated hook runner (Phase 1 E1)
# Single registered SessionStart entry for Claude Code:
#   0. hooks/post-compact.sh (folded from PostCompact -> SessionStart(source=compact),
#      runs FIRST before optional children so slow startup work can never starve
#      post-compaction workflow recovery and execution enforcement)
#   1. scripts/helpers/ensure-plugin-root.sh (skipped when stable root already matches)
#   2. hooks/context-reinforcement.sh (only when profile + active workflow can allow it)
#   3. hooks/auto-router-inject.sh (only when opt-in router settings/env present)
#   4. hooks/session-start-memory.sh (skipped on steady-state dormant sessions when
#      install-state.json is already fresh and .setup-complete exists)
#   5. (retired) statusline repair; settings.json changes only via `octopus statusline migrate`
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

# Read stdin once using Bash built-in read (zero timeout/cat spawns, bounded at 3s).
STDIN_DATA=""
if [[ ! -t 0 ]]; then
    IFS= read -r -t 3 -d '' STDIN_DATA || true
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
    if IFS= read -r -d '' _buf < "$_f"; then return 1; fi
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
    if [[ "$s" == *[[:cntrl:]]* ]]; then
        local i byte escape
        for ((i=1; i<32; i++)); do
            printf -v escape '\\u%04x' "$i"
            printf -v byte '\\x%02x' "$i"
            printf -v byte '%b' "$byte"
            s="${s//"$byte"/$escape}"
        done
    fi
    printf '%s' "$s"
}

# Add only validated options explicitly named by the snapshot writer.
_ssd_add_option() {
    local key="$1" var="$2" value
    value="${!var:-}"
    [[ -n "$value" ]] || return 0
    case "$key" in
        autonomy) case "$value" in supervised|semi-autonomous|autonomous) ;; *) return 0 ;; esac ;;
        cost_mode) case "$value" in budget|standard|premium) ;; *) return 0 ;; esac ;;
        hook_profile) case "$value" in core|orchestration|full) ;; *) return 0 ;; esac ;;
        max_cost_usd)
            [[ "$value" =~ ^(0|[1-9][0-9]*)([.][0-9]+)?([eE][+-]?[0-9]+)?$ ]] || return 0 ;;
        telemetry|band_enabled) [[ "$value" == true || "$value" == false ]] || return 0 ;;
    esac
    case "$key" in
        max_cost_usd|telemetry|band_enabled) ;;
        *) value="\"$(_ssd_json_escape "$value")\"" ;;
    esac
    json+=",\"$key\":$value"
}

_ssd_sync_snapshot() {
    local file="$1" json="$2" current="" metadata=""
    local writer="${BASH_SOURCE[0]%/*}/../scripts/helpers/private-atomic-write.py"
    [[ ! -L "${file%/*}" && ! -L "$file" && ( ! -e "$file" || -f "$file" ) ]] || return 1
    if [[ -z "$json" ]]; then
        [[ -f "$file" ]] || return 0
        python3 -I "$writer" --remove "$file"
        return $?
    fi
    if [[ -f "$file" && -O "$file" ]]; then
        # Bash file tests cannot check permission bits or link count.
        case "$OSTYPE" in
            darwin*|*bsd*) metadata="$(stat -f '%Lp:%l' "$file")" || metadata="" ;;
            *) metadata="$(stat -c '%a:%h' -- "$file")" || metadata="" ;;
        esac
        if [[ "$metadata" == 600:1 ]] && _ssd_read_file "$file" current && [[ "$current" == "$json" ]]; then
            return 0
        fi
    fi
    printf '%s' "$json" | python3 -I "$writer" "$file"
}

_ssd_mirror=""
source "${BASH_SOURCE[0]%"${BASH_SOURCE[0]##*/}"}../scripts/lib/plugin-config-path.sh"
octo_plugin_config_mirror_path _ssd_mirror
_ssd_snapshot="$_ssd_mirror"
if [[ -n "${CLAUDE_PLUGIN_DATA:-}" ]]; then
    _ssd_snapshot="${CLAUDE_PLUGIN_DATA%/}/user-config.json"
fi

_ssd_sync_plugin_user_config() {
    local json='{"schema_version":1' rc=0
    _ssd_add_option autonomy CLAUDE_PLUGIN_OPTION_AUTONOMY
    _ssd_add_option cost_mode CLAUDE_PLUGIN_OPTION_COST_MODE
    _ssd_add_option providers CLAUDE_PLUGIN_OPTION_PROVIDERS
    _ssd_add_option max_cost_usd CLAUDE_PLUGIN_OPTION_MAX_COST_USD
    _ssd_add_option hook_profile CLAUDE_PLUGIN_OPTION_HOOK_PROFILE
    _ssd_add_option telemetry CLAUDE_PLUGIN_OPTION_TELEMETRY
    _ssd_add_option webhook_url CLAUDE_PLUGIN_OPTION_WEBHOOK_URL
    _ssd_add_option band_enabled CLAUDE_PLUGIN_OPTION_BAND_ENABLED

    if [[ "$json" == '{"schema_version":1' ]]; then
        json=''
    else
        json+='}'$'\n'
    fi
    _ssd_sync_snapshot "$_ssd_mirror" "$json" || rc=1
    # A plugin data directory pointing at the setup directory shares the legacy filename.
    if [[ -n "${CLAUDE_PLUGIN_DATA:-}" && ! "${_ssd_snapshot%/*}" -ef "${_ssd_mirror%/*}" ]]; then
        _ssd_sync_snapshot "$_ssd_snapshot" "$json" || rc=1
    fi
    return "$rc"
}

_ssd_sync_plugin_user_config || printf 'Octopus could not sync the plugin settings.\n' >&2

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
    [[ -z "${OCTOPUS_HOST:-}${OCTOPUS_INSTALL_SCOPE:-}" ]] || return 1
    [[ -z "${CODEX_THREAD_ID:-}${CODEX_SESSION_ID:-}${CODEX_PLUGIN_ROOT:-}${CODEX_SANDBOX:-}${DROID_PLUGIN_ROOT:-}" ]] || return 1
    [[ "${OCTOPUS_HOOK_PROFILE:-core}" == core && "${OCTOPUS_CONTEXT_PROFILE:-core}" == core ]] || return 1
    [[ "${CLAUDE_PLUGIN_OPTION_HOOK_PROFILE:-core}" == core ]] || return 1
    if [[ -f "$_ssd_snapshot" || -f "${HOME}/.claude-octopus/user-config.json" ]]; then
        source "${BASH_SOURCE[0]%/*}/../scripts/lib/user-config.sh" || return 1
        _octo_config_profiles_core || return 1
    fi
    local _cand_root=""
    for _cand_root in "${CLAUDE_PLUGIN_ROOT:-}" "$PLUGIN_ROOT" "$PLUGIN_ROOT_PHYS"; do
        [[ -n "$_cand_root" ]] || continue
        case "$_cand_root" in */.codex/*|*/codex-skills*) return 1 ;; esac
        [[ -n "${CODEX_HOME:-}" && "$_cand_root" == "${CODEX_HOME%/}/plugins/cache/"* ]] && return 1
    done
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

# Keep total serial child runtime inside the 30s SessionStart hook budget
# (leaving >=3s for merging and emitting collected outputs).
_SSD_SOFT_DEADLINE=27
_ssd_run_child() {
    local secs="$1"
    shift
    local _rem=$(( _SSD_SOFT_DEADLINE - SECONDS ))
    if [[ "$_rem" -le 0 ]]; then
        return 124
    fi
    if [[ "$secs" -gt "$_rem" ]]; then
        secs="$_rem"
    fi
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
    # Pure-POSIX fallback when neither timeout, gtimeout, nor python3 is available.
    local _tmp_out=""
    _tmp_out="$(mktemp "${TMPDIR:-/tmp}/octo-ssd-child.XXXXXX" 2>/dev/null || true)"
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

# 0. hooks/post-compact.sh (folded from PostCompact -> SessionStart(source=compact))
# Run before optional startup children so slow memory/advisory hooks cannot exhaust
# the shared SessionStart deadline and starve post-compaction workflow recovery.
if [[ -f "${HOME}/.claude-octopus/.octo/pre-compact-snapshot.json" && -x "${HOOKS_DIR}/post-compact.sh" ]]; then
    _ssd_is_compact=false
    case "$STDIN_DATA" in
        *'"source"'*'"compact"'*)
            if command -v python3 >/dev/null 2>&1; then
                if printf '%s' "$STDIN_DATA" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if isinstance(d,dict) and d.get("source")=="compact" else 1)' 2>/dev/null; then
                    _ssd_is_compact=true
                fi
            elif command -v jq >/dev/null 2>&1; then
                if printf '%s' "$STDIN_DATA" | jq -e 'type == "object" and .source == "compact"' >/dev/null 2>&1; then
                    _ssd_is_compact=true
                fi
            fi
            ;;
    esac
    if [[ "$_ssd_is_compact" == true ]]; then
        _out="$(printf '%s' "$STDIN_DATA" | _ssd_run_child 5 "${HOOKS_DIR}/post-compact.sh" 2>/dev/null || true)"
        _ssd_record_output "$_out"
    fi
fi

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
    elif [[ -n "${OCTOPUS_HOOK_PROFILE:-${OCTOPUS_CONTEXT_PROFILE:-${CLAUDE_PLUGIN_OPTION_HOOK_PROFILE:-}}}" ]]; then
        case "${OCTOPUS_HOOK_PROFILE:-${OCTOPUS_CONTEXT_PROFILE:-$CLAUDE_PLUGIN_OPTION_HOOK_PROFILE}}" in
            orchestration|workflow|full|all) _ssd_run_ctx_reinf=true ;;
        esac
    elif [[ -r "${HOME}/.claude-octopus/user-config.json" ||
            ( -f "$_ssd_snapshot" && ! -L "$_ssd_snapshot" && ! -L "${_ssd_snapshot%/*}" ) ]]; then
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
    # Honor configured AgentMemory backend timeouts (e.g., AGENTMEMORY_TIMEOUT=20)
    # within the SessionStart soft deadline rather than cutting off valid recalls at 10s.
    _ssd_mem_timeout=10
    if [[ "${OCTOPUS_SESSION_MEMORY:-off}" == "on" || -n "${AGENTMEMORY_TIMEOUT:-}" ]]; then
        _ssd_mem_timeout=22
        case "${AGENTMEMORY_TIMEOUT:-}" in
            ''|*[!0-9]*) ;;
            *)
                if [[ "$AGENTMEMORY_TIMEOUT" -gt 10 ]]; then
                    _ssd_mem_timeout=$(( AGENTMEMORY_TIMEOUT + 2 ))
                    [[ "$_ssd_mem_timeout" -gt 24 ]] && _ssd_mem_timeout=24
                fi
                ;;
        esac
    fi
    _out="$(printf '%s' "$STDIN_DATA" | _ssd_run_child "$_ssd_mem_timeout" "${HOOKS_DIR}/session-start-memory.sh" 2>/dev/null || true)"
    _ssd_record_output "$_out"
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

# 7. hooks/plugin-update-advisory.sh (only after first run; skip when cached advisory is fresh and plugin version matches)
if [[ "$HAD_UPDATE_SETUP" == true && -x "${HOOKS_DIR}/plugin-update-advisory.sh" ]]; then
    _ssd_run_update_adv=true
    _ua_file="${UPDATE_STATE_DIR}/update-advisory.json"
    _ua_text=""
    if [[ -r "$_ua_file" ]] && _ssd_read_file "$_ua_file" _ua_text; then
        _ua_cur="${_v_cur:-}"
        if [[ -z "$_ua_cur" && -r "${PLUGIN_ROOT}/.claude-plugin/plugin.json" ]]; then
            _ua_manifest=""
            if _ssd_read_file "${PLUGIN_ROOT}/.claude-plugin/plugin.json" _ua_manifest; then
                _ua_cur="$(_ssd_extract_json_string_after_key "$_ua_manifest" "version" 2>/dev/null || true)"
            fi
        fi
        _ua_fp="$(_ssd_extract_json_string_after_key "$_ua_text" "fingerprint" 2>/dev/null || true)"
        _ua_loaded="${_ua_fp%%|*}"
        _ua_notified=""
        _ua_notified_re='"notified_at"[[:space:]]*:[[:space:]]*([0-9]+)'
        if [[ "$_ua_text" =~ $_ua_notified_re ]]; then
            _ua_notified="${BASH_REMATCH[1]}"
        fi
        _ua_cooldown="${OCTOPUS_UPDATE_ADVISORY_COOLDOWN:-2592000}"
        [[ "$_ua_cooldown" =~ ^[0-9]+$ ]] || _ua_cooldown=2592000
        _ua_now="${OCTOPUS_UPDATE_NOW:-}"
        if [[ -z "$_ua_now" ]]; then
            printf -v _ua_now '%(%s)T' -1 2>/dev/null || _ua_now=""
            if [[ ! "$_ua_now" =~ ^[0-9]+$ ]]; then
                _ua_now="$(date +%s 2>/dev/null || true)"
            fi
        fi
        if [[ -n "$_ua_cur" && -n "$_ua_loaded" && "$_ua_loaded" == "$_ua_cur" \
              && "$_ua_notified" =~ ^[0-9]+$ && "$_ua_now" =~ ^[0-9]+$ \
              && $(( _ua_now - _ua_notified )) -ge 0 \
              && $(( _ua_now - _ua_notified )) -lt "$_ua_cooldown" ]]; then
            _ua_claude_dir="${OCTOPUS_CLAUDE_DIR:-${HOME}/.claude}"
            if [[ ! "${_ua_claude_dir}/plugins/installed_plugins.json" -nt "$_ua_file" \
                  && ! "${_ua_claude_dir}/plugins/known_marketplaces.json" -nt "$_ua_file" \
                  && ! "${_ua_claude_dir}/plugins/marketplaces/nyldn-plugins/.claude-plugin/marketplace.json" -nt "$_ua_file" ]]; then
                _ssd_run_update_adv=false
            fi
        fi
    fi
    if [[ "$_ssd_run_update_adv" == true ]]; then
        _out="$(_ssd_run_child 5 "${HOOKS_DIR}/plugin-update-advisory.sh" 2>/dev/null || true)"
        _ssd_record_output "$_out"
    fi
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
                fable|claude-fable-5|claude-fable-5[.-]*|*.claude-fable-5*) _ssd_run_fable=true; break ;;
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
    # Stream outputs over NUL-delimited stdin to avoid OS MAX_ARG_STRLEN limits.
    printf '%s\0' "${_SSD_OUTPUTS[@]}" | jq -Rsc '
        split("\u0000")
        | map(select(length > 0))
        | reduce .[] as $raw ({sys: [], ctx: []};
            ($raw | try fromjson catch null) as $obj
            | if ($obj | type) == "object" then
                (if ($obj.systemMessage | type) == "string" and ($obj.systemMessage | length) > 0
                 then .sys += [$obj.systemMessage] else . end)
                | ((if ($obj.hookSpecificOutput | type) == "object"
                       and ($obj.hookSpecificOutput.additionalContext | type) == "string"
                       and ($obj.hookSpecificOutput.additionalContext | length) > 0
                    then $obj.hookSpecificOutput.additionalContext
                    elif ($obj.additionalContext | type) == "string"
                         and ($obj.additionalContext | length) > 0
                    then $obj.additionalContext
                    else null end) as $ac
                   | if $ac != null then .ctx += [$ac] else . end)
              else
                .ctx += [$raw]
              end)
        | (if (.sys | length) > 0 then {systemMessage: (.sys | join("\n\n"))} else {} end)
          + (if (.ctx | length) > 0 then {hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: (.ctx | join("\n\n"))}} else {} end)
        | if length > 0 then . else empty end
    '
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
        if [[ "$_matched" != true ]]; then
            _compact="${_raw//[[:space:]]/}"
            case "$_compact" in
                '{}'|'{"continue":true}'|'{"continue":false}'|'{"suppressOutput":true}'|'{"suppressOutput":false}')
                    ;;
                *)
                    _plain_esc="$(_ssd_json_escape "$_raw")"
                    _ctx_esc="${_ctx_esc:+${_ctx_esc}\\n\\n}${_plain_esc}"
                    ;;
            esac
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
