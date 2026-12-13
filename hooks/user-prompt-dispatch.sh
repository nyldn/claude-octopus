#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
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

_upd_run_done=false
if [[ "${OCTO_DONE_CRITERIA:-}" == "on" ]]; then
    _upd_run_done=true
else
    case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
        1|true|on|yes) _upd_run_done=true ;;
        *) [[ -r "${HOME}/.claude-octopus/session.json" ]] && _upd_run_done=true ;;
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
    local raw="$1" trimmed="$1"
    while [[ "$trimmed" == [[:space:]]* ]]; do trimmed="${trimmed#?}"; done
    while [[ "$trimmed" == *[[:space:]] ]]; do trimmed="${trimmed%?}"; done
    if [[ -n "$trimmed" ]]; then
        _UPD_OUTPUTS+=("$trimmed")
        _UPD_COUNT=$((_UPD_COUNT + 1))
    fi
}

if [[ "$_upd_run_router" == true && -x "${HOOKS_DIR}/user-prompt-submit.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "${HOOKS_DIR}/user-prompt-submit.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

if [[ "$_upd_run_done" == true && -x "${HOOKS_DIR}/done-criteria.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "${HOOKS_DIR}/done-criteria.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

if [[ "$_upd_run_gh_queue" == true && -x "${HOOKS_DIR}/github-work-queue-watch.sh" ]]; then
    _out="$(printf '%s' "$STDIN_DATA" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" "${HOOKS_DIR}/github-work-queue-watch.sh" 2>/dev/null || true)"
    _upd_record_output "$_out"
fi

[[ $_UPD_COUNT -eq 0 ]] && exit 0

if [[ $_UPD_COUNT -eq 1 ]]; then
    printf '%s\n' "${_UPD_OUTPUTS[0]}"
    exit 0
fi

# Merge sessionTitle + additionalContext from multiple UserPromptSubmit outputs.
if command -v python3 >/dev/null 2>&1; then
    python3 - "${_UPD_OUTPUTS[@]}" <<'PY'
import json, sys

title = ""
ctx_parts = []
for raw in sys.argv[1:]:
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
PY
    exit 0
elif command -v jq >/dev/null 2>&1; then
    _title=""
    _ctx=""
    for _raw in "${_UPD_OUTPUTS[@]}"; do
        if printf '%s' "$_raw" | jq -e 'type == "object"' >/dev/null 2>&1; then
            _t="$(printf '%s' "$_raw" | jq -r '.hookSpecificOutput.sessionTitle // .sessionTitle // empty' 2>/dev/null || true)"
            _ac="$(printf '%s' "$_raw" | jq -r '.hookSpecificOutput.additionalContext // .additionalContext // empty' 2>/dev/null || true)"
            [[ -z "$_title" && -n "$_t" ]] && _title="$_t"
            [[ -n "$_ac" ]] && _ctx="${_ctx:+${_ctx}$'\n\n'}${_ac}"
        else
            _ctx="${_ctx:+${_ctx}$'\n\n'}${_raw}"
        fi
    done
    jq -cn --arg title "$_title" --arg ac "$_ctx" '
        {hookSpecificOutput: (
            {hookEventName: "UserPromptSubmit"}
            + (if $title != "" then {sessionTitle: $title} else {} end)
            + (if $ac != "" then {additionalContext: $ac} else {} end)
        )}
    '
    exit 0
fi

printf '%s\n' "${_UPD_OUTPUTS[0]}"
exit 0
