#!/usr/bin/env bash
# On native Windows shells (Git Bash / MSYS / Cygwin), Claude Code ignores
# commandWindows and invokes hooks/guard.sh directly. Delegate fail-closed to
# runtime/hooks/guard.mjs so PreToolUse safety enforcement runs on both Claude
# Code and Codex (which executes commandWindows directly without Git Bash).
_octo_is_win_shell=0
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) _octo_is_win_shell=1 ;;
    *) [[ -n "${MSYSTEM:-}" ]] && _octo_is_win_shell=1 ;;
esac
if [[ "$_octo_is_win_shell" -eq 1 ]]; then
    _octo_win_src="${BASH_SOURCE[0]}"
    case "$_octo_win_src" in
        */*) _octo_win_dir="$(cd "${_octo_win_src%/*}/." && pwd)" ;;
        *) _octo_win_dir="$(pwd)" ;;
    esac
    _octo_win_guard="${_octo_win_dir}/../runtime/hooks/guard.mjs"
    if [[ ! -f "$_octo_win_guard" ]]; then
        echo "[hook:guard.sh] runtime/hooks/guard.mjs missing; blocking fail-closed" >&2
        exit 2
    fi
    if ! command -v node >/dev/null 2>&1; then
        echo "[hook:guard.sh] Node.js 20+ is required on PATH for Windows PreToolUse safety guard; blocking fail-closed" >&2
        exit 2
    fi
    _octo_win_state_dir=""
    if [[ -r "${_octo_win_dir}/../scripts/lib/session-id.sh" ]]; then
        # shellcheck source=../scripts/lib/session-id.sh disable=SC1091
        source "${_octo_win_dir}/../scripts/lib/session-id.sh" 2>/dev/null || true
    fi
    if declare -f octo_guard_state_dir >/dev/null 2>&1; then
        _octo_win_state_dir="$(octo_guard_state_dir)"
    else
        _octo_win_state_dir="${OCTOPUS_GUARD_STATE_DIR:-${TEMP:-${TMP:-${TMPDIR:-/tmp}}}}"
    fi
    if command -v cygpath >/dev/null 2>&1; then
        _octo_win_guard="$(cygpath -am -- "$_octo_win_guard" 2>/dev/null || printf '%s' "$_octo_win_guard")"
        if [[ -n "$_octo_win_state_dir" ]]; then
            _octo_win_state_dir="$(cygpath -am -- "$_octo_win_state_dir" 2>/dev/null || printf '%s' "$_octo_win_state_dir")"
        fi
        if [[ -z "${OCTOPUS_BASH_HOME:-}" && -n "${HOME:-}" ]]; then
            _octo_win_home="$(cygpath -am -- "$HOME" 2>/dev/null || true)"
            [[ -n "$_octo_win_home" ]] && export OCTOPUS_BASH_HOME="$_octo_win_home"
        fi
    fi
    if [[ -n "$_octo_win_state_dir" ]]; then
        export OCTOPUS_GUARD_STATE_DIR="$_octo_win_state_dir"
    fi
    exec node "$_octo_win_guard"
fi
# Claude Octopus PreToolUse Safety Guard (E3, onFailure: block)
#
# Single isolated failure domain for all blocking PreToolUse safety gates:
#   1. Scheduler security gate (when OCTOPUS_JOB_ID is set) [Bash, Edit, Write, apply_patch, Read]
#   2. Direct provider CLI guard (codex, qwen, gemini) [Bash]
#   3. Freeze mode boundary guard (Edit, Write, apply_patch)
#   4. Careful mode destructive Bash guard [Bash]
#   5. Provider routing validator (orchestrate.sh advisory) [Bash]
#
# Dormant hot paths (ordinary Bash/Edit/Write/Read calls without active safety
# state or matching triggers) avoid spawning python3, jq, grep, sed, or awk,
# and read stdin linearly via timeout+tr so 100KB+ payloads stay <25ms while
# still failing closed on timeouts and raw NUL bytes.
set -euo pipefail
# EXIT trap emits diagnostic stderr only on non-zero exit so Claude Code never
# reports a silent hook failure (issue #313).
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Resolve the directory containing this script using Bash built-ins only.
_octo_guard_src="${BASH_SOURCE[0]}"
case "$_octo_guard_src" in
    */*) _HOOK_DIR="$(cd "${_octo_guard_src%/*}/." && pwd)" ;;
    *) _HOOK_DIR="$(pwd)" ;;
esac

# Read stdin linearly via timeout+tr (mapping raw NUL bytes to SOH \001 so they
# survive command substitution and trigger fail-closed exit 2), with a safe
# Bash built-in fallback when timeout/gtimeout is unavailable.
INPUT=""
if [[ ! -t 0 ]]; then
    _octo_read_timeout=7
    _octo_read_rc=0
    if command -v timeout >/dev/null 2>&1; then
        INPUT=$(LC_ALL=C timeout "$_octo_read_timeout" tr '\0' '\001') || _octo_read_rc=$?
    elif command -v gtimeout >/dev/null 2>&1; then
        INPUT=$(LC_ALL=C gtimeout "$_octo_read_timeout" tr '\0' '\001') || _octo_read_rc=$?
    else
        _octo_read_start="$SECONDS"
        IFS= read -r -t "$_octo_read_timeout" -d '' INPUT || _octo_read_rc=$?
        if [[ "$_octo_read_rc" -eq 0 ]]; then
            echo "[hook:guard.sh] stdin contained a NUL byte; blocking fail-closed" >&2
            exit 2
        elif [[ "$_octo_read_rc" -ne 1 ]]; then
            echo "[hook:guard.sh] stdin read did not reach clean EOF (rc=${_octo_read_rc}); blocking fail-closed" >&2
            exit 2
        elif (( SECONDS - _octo_read_start >= _octo_read_timeout - 1 )); then
            echo "[hook:guard.sh] stdin read timed out after ${_octo_read_timeout}s; blocking fail-closed" >&2
            exit 2
        fi
        _octo_read_rc=0
    fi
    if [[ "$_octo_read_rc" -ne 0 ]]; then
        if [[ "$_octo_read_rc" -eq 124 || "$_octo_read_rc" -eq 137 ]]; then
            echo "[hook:guard.sh] stdin read timed out after ${_octo_read_timeout}s; blocking fail-closed" >&2
        else
            echo "[hook:guard.sh] stdin read failed (rc=${_octo_read_rc}); blocking fail-closed" >&2
        fi
        exit 2
    fi
    if [[ "$INPUT" == *$'\001'* ]]; then
        echo "[hook:guard.sh] stdin contained a NUL byte; blocking fail-closed" >&2
        exit 2
    fi
fi
[[ -z "$INPUT" ]] && INPUT='{}'

# Resolve session ID using the same precedence as scripts/lib/session-id.sh,
# staying in pure Bash on the common path.
_GUARD_SID=""
_octo_guard_resolve_sid() {
    local host="${OCTOPUS_HOST:-}" sid=""
    if [[ -z "$host" ]]; then
        host="claude"
        if [[ -z "${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-${CLAUDE_CODE_SESSION:-}}}" &&
              -n "${CODEX_SESSION_ID:-${CODEX_TASK_ID:-}}" ]]; then
            host="codex"
        fi
    fi

    case "$host" in
        codex)
            sid="${CODEX_SESSION_ID:-${CODEX_TASK_ID:-}}"
            ;;
        *)
            sid="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-${CLAUDE_CODE_SESSION:-}}}"
            ;;
    esac

    if [[ -z "$sid" && ( "$INPUT" == *'"session_id"'* || "$INPUT" == *'\u'* ) ]]; then
        local rest="${INPUT#*'"session_id"'}"
        local slice="${rest:0:128}"
        local pat='^[[:space:]]*:[[:space:]]*"([^"\\]+)"'
        if [[ "$INPUT" != *'\u'* && "$rest" != *'"session_id"'* && "$slice" =~ $pat ]]; then
            sid="${BASH_REMATCH[1]}"
        else
            # Escaped or repeated session_id key: defer to session-id.sh (jq).
            source "$_HOOK_DIR/../scripts/lib/session-id.sh" 2>/dev/null || true
            if declare -f octo_resolve_session_id >/dev/null 2>&1; then
                sid=$(octo_resolve_session_id "$$" "$INPUT" 2>/dev/null || true)
            fi
        fi
    fi

    _GUARD_SID="${sid:-$$}"
}

# Resolve tool_name without spawning external tools on the unambiguous path.
# Uses a 128-byte slice after "tool_name" so large payloads avoid full-buffer regex scans.
# Leaves _GUARD_TOOL empty on malformed JSON or ambiguous payloads so callers
# can disambiguate with jq only when a gate is actually active.
_GUARD_TOOL=""
_GUARD_TOOL_RESOLVED=0
_octo_guard_resolve_tool_fast() {
    if [[ "$INPUT" == *'"tool_name"'* ]]; then
        local rest="${INPUT#*'"tool_name"'}"
        local slice="${rest:0:128}"
        local pat='^[[:space:]]*:[[:space:]]*"([^"\\]+)"'
        if [[ "$INPUT" != *'\u'* && "$rest" != *'"tool_name"'* && "$slice" =~ $pat ]]; then
            _GUARD_TOOL="${BASH_REMATCH[1]}"
            _GUARD_TOOL_RESOLVED=1
        fi
    fi
}

_octo_guard_resolve_tool_jq() {
    [[ "$_GUARD_TOOL_RESOLVED" -eq 1 ]] && return 0
    _GUARD_TOOL_RESOLVED=1
    if command -v jq >/dev/null 2>&1; then
        _GUARD_TOOL=$(printf '%s' "$INPUT" | jq -r 'if type == "object" and (.tool_name | type == "string") then .tool_name else "" end' 2>/dev/null || true)
    fi
}

_GUARD_FAILED_RC=0
_GUARD_FAILED_HOOK=""

_octo_guard_check() {
    local hook_script="$1"
    local out=""
    local rc=0
    out=$(printf '%s' "$INPUT" | "$hook_script") || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        # Record the failure but continue running remaining independent gates
        # so an explicit policy decision (e.g. scheduler deny/block) still runs.
        if [[ "$_GUARD_FAILED_RC" -eq 0 ]]; then
            _GUARD_FAILED_RC="$rc"
            _GUARD_FAILED_HOOK="${hook_script##*/}"
        fi
        return 0
    fi
    if [[ -n "$out" ]]; then
        if [[ "$_GUARD_FAILED_RC" -eq 0 ]]; then
            printf '%s\n' "$out"
            exit 0
        fi
        # Do not downgrade an earlier safety-hook failure to ask or advisory.
        case "$out" in
            *'"permissionDecision":"deny"'*|*'"permissionDecision": "deny"'*|*'"decision":"block"'*|*'"decision": "block"'*)
                printf '%s\n' "$out"
                exit 0
                ;;
        esac
    fi
}

# Use C locale for byte-oriented Bash glob/regex screening on large payloads,
# then restore before delegating to child hooks.
_octo_had_lc_all=0
_octo_saved_lc_all=""
if [[ -n "${LC_ALL+x}" ]]; then
    _octo_had_lc_all=1
    _octo_saved_lc_all="$LC_ALL"
fi
LC_ALL=C

_octo_guard_restore_locale() {
    if [[ "$_octo_had_lc_all" -eq 1 ]]; then
        LC_ALL="$_octo_saved_lc_all"
    else
        unset LC_ALL
    fi
}

_octo_guard_resolve_sid

if [[ -n "${OCTOPUS_GUARD_STATE_DIR:-}" ]]; then
    _GUARD_STATE_DIR="$OCTOPUS_GUARD_STATE_DIR"
elif [[ -d /tmp ]]; then
    _GUARD_STATE_DIR="/tmp"
else
    if [[ -r "$_HOOK_DIR/../scripts/lib/session-id.sh" ]]; then
        # shellcheck source=../scripts/lib/session-id.sh disable=SC1091
        source "$_HOOK_DIR/../scripts/lib/session-id.sh" 2>/dev/null || true
    fi
    if declare -f octo_guard_state_dir >/dev/null 2>&1; then
        _GUARD_STATE_DIR="$(octo_guard_state_dir)"
    else
        _GUARD_STATE_DIR="${TMPDIR:-/tmp}"
    fi
fi
while [[ "$_GUARD_STATE_DIR" != "/" && "$_GUARD_STATE_DIR" == */ ]]; do
    _GUARD_STATE_DIR="${_GUARD_STATE_DIR%/}"
done
_GUARD_STATE_PREFIX="${_GUARD_STATE_DIR%/}"

_FREEZE_ACTIVE=0
if [[ "${OCTO_FREEZE_MODE:-on}" != "off" && -f "${_GUARD_STATE_PREFIX}/octopus-freeze-${_GUARD_SID}.txt" ]]; then
    _FREEZE_ACTIVE=1
fi

_CAREFUL_ACTIVE=0
if [[ "${OCTO_CAREFUL_MODE:-on}" != "off" && -f "${_GUARD_STATE_PREFIX}/octopus-careful-${_GUARD_SID}.txt" ]]; then
    _CAREFUL_ACTIVE=1
fi

# Pure-Bash dormant fast exit: if no safety mode is active and neither "command"
# nor a JSON unicode escape appears in stdin, no gate can match.
if [[ "$_FREEZE_ACTIVE" -eq 0 && "$_CAREFUL_ACTIVE" -eq 0 && -z "${OCTOPUS_JOB_ID:-}" ]]; then
    if [[ "$INPUT" != *'"command"'* && "$INPUT" != *'\u'* ]]; then
        exit 0
    fi
fi

_octo_guard_resolve_tool_fast

# Pure-Bash dormant fast exit for all non-Bash tools when no scheduled job,
# freeze, or careful mode is active (even if stdin happens to contain "command").
if [[ "$_FREEZE_ACTIVE" -eq 0 && "$_CAREFUL_ACTIVE" -eq 0 && -z "${OCTOPUS_JOB_ID:-}" && "$_GUARD_TOOL_RESOLVED" -eq 1 && "$_GUARD_TOOL" != "Bash" ]]; then
    exit 0
fi

# Zero-cost dormant fast exit for Read when no scheduled job is active.
if [[ -z "${OCTOPUS_JOB_ID:-}" && "$_GUARD_TOOL_RESOLVED" -eq 1 && "$_GUARD_TOOL" == "Read" ]]; then
    exit 0
fi

_octo_guard_restore_locale

# Disambiguate tool_name with jq only when needed (repeated tool_name or \u).
if [[ "$_GUARD_TOOL_RESOLVED" -eq 0 ]]; then
    _octo_guard_resolve_tool_jq
fi

_IS_EDIT_TOOL=0
_IS_BASH_OR_UNKNOWN=0
case "$_GUARD_TOOL" in
    Edit|Write|apply_patch) _IS_EDIT_TOOL=1 ;;
    Bash|"") _IS_BASH_OR_UNKNOWN=1 ;;
esac

# Run blocking checks before prompt/advisory checks. Scheduler runs before
# provider checks so a stalling provider delegate cannot starve a scheduled job's
# security policy within the shared hook timeout.

# 1. Scheduler security gate (all tools and malformed JSON whenever OCTOPUS_JOB_ID is set).
if [[ -n "${OCTOPUS_JOB_ID:-}" ]]; then
    _octo_guard_check "$_HOOK_DIR/scheduler-security-gate.sh"
fi

# 2. Direct provider CLI guard (Bash or malformed JSON only; always deny when triggered).
# Avoid quadratic Bash parameter substitutions on non-Bash tools or large
# payloads (>8 KB); delegate large Bash payloads directly to codex-exec-guard.sh
# (which uses a fast single-pass linear scanner on large commands).
# Strip JSON double-backslash pairs (\\) BEFORE \n/\r so shell-escaped letters
# like qwe\n (JSON qwe\\n) or gemi\ni (JSON gemi\\ni) keep their letters while
# backslash-newline continuations (JSON \\\n) still join cleanly.
_octo_stripped=""
_octo_stripped_ready=0
if [[ "$_IS_BASH_OR_UNKNOWN" -eq 1 ]]; then
    if [[ "$INPUT" == *'"command"'* || "$INPUT" == *'\u'* ]]; then
        if [[ "${#INPUT}" -gt 8192 || "$INPUT" == *'\u'* ]]; then
            _octo_guard_check "$_HOOK_DIR/codex-exec-guard.sh"
        else
            _octo_nl='\n'
            _octo_cr='\r'
            _octo_bs='\'
            _octo_sq="'"
            _octo_dq='"'
            _octo_stripped="${INPUT//"$_octo_bs$_octo_bs"/}"
            _octo_stripped="${_octo_stripped//"$_octo_nl"/}"
            _octo_stripped="${_octo_stripped//"$_octo_cr"/}"
            _octo_stripped="${_octo_stripped//"$_octo_bs"/}"
            _octo_stripped="${_octo_stripped//"$_octo_sq"/}"
            _octo_stripped="${_octo_stripped//"$_octo_dq"/}"
            _octo_stripped_ready=1
            case "$_octo_stripped" in
                *codex*|*qwen*|*gemini*)
                    _octo_guard_check "$_HOOK_DIR/codex-exec-guard.sh"
                    ;;
            esac
        fi
    fi
fi

# 3. Freeze mode boundary guard (Edit/Write/apply_patch or malformed JSON; never
# blocks Bash, Read, or non-edit tools so /octo:unfreeze recovery and inspection stay reachable).
if [[ "$_FREEZE_ACTIVE" -eq 1 && ( "$_IS_EDIT_TOOL" -eq 1 || -z "$_GUARD_TOOL" ) ]]; then
    _octo_guard_check "$_HOOK_DIR/freeze-check.sh"
fi

# 4. Careful mode destructive Bash guard (Bash or malformed JSON; never blocks
# non-Bash tools if Python is unavailable).
if [[ "$_CAREFUL_ACTIVE" -eq 1 && "$_IS_BASH_OR_UNKNOWN" -eq 1 ]]; then
    _octo_guard_check "$_HOOK_DIR/careful-check.sh"
fi

# If any delegated blocking gate failed and no later gate emitted an explicit
# deny/block decision, block fail-closed with exit 2 (enforced on all Claude
# Code versions, both pre- and post-onFailure support).
if [[ "$_GUARD_FAILED_RC" -ne 0 ]]; then
    printf '[hook:guard.sh] delegated safety hook %s failed (exit %s); blocking fail-closed\n' \
        "$_GUARD_FAILED_HOOK" "$_GUARD_FAILED_RC" >&2
    exit 2
fi

# 5. Provider routing validator (Bash advisory stdout for orchestrate.sh).
if [[ "$_IS_BASH_OR_UNKNOWN" -eq 1 ]]; then
    if [[ "$INPUT" == *'"command"'* || "$INPUT" == *'\u'* ]]; then
        _octo_run_routing=0
        if [[ "$_octo_stripped_ready" -eq 1 ]]; then
            [[ "$_octo_stripped" == *orchestrate.sh* ]] && _octo_run_routing=1
        elif [[ "$INPUT" == *orchestrate.sh* || "$INPUT" == *'\u'* ]]; then
            _octo_run_routing=1
        fi
        if [[ "$_octo_run_routing" -eq 1 ]]; then
            if ! printf '%s' "$INPUT" | "$_HOOK_DIR/provider-routing-validator.sh"; then
                echo "[hook:guard.sh] provider-routing-validator.sh failed; blocking fail-closed" >&2
                exit 2
            fi
        fi
    fi
fi

exit 0
