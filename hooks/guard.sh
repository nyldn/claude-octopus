#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus PreToolUse Safety Guard (E3, onFailure: block)
#
# Single isolated failure domain for all blocking PreToolUse safety gates:
#   1. Direct provider CLI guard (codex, qwen, gemini)
#   2. Freeze mode boundary guard (Edit, Write, apply_patch)
#   3. Scheduler security gate (when OCTOPUS_JOB_ID is set)
#   4. Careful mode destructive Bash guard
#   5. Provider routing validator (orchestrate.sh advisory)
#
# On dormant hot paths (ordinary Bash/Edit/Write calls without active safety
# state or matching triggers), this script uses pure Bash built-ins and exits 0
# without spawning python3, jq, grep, sed, awk, timeout, or cat.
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

# Read stdin once using Bash built-in read (zero external spawns).
INPUT=""
if [[ ! -t 0 ]]; then
    IFS= read -r -t 3 -d '' INPUT || true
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
        local pat='"session_id"[[:space:]]*:[[:space:]]*"([^"\\]+)"'
        local rest="${INPUT#*'"session_id"'}"
        if [[ "$INPUT" != *'\u'* && "$rest" != *'"session_id"'* && "$INPUT" =~ $pat ]]; then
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

_octo_guard_check() {
    local hook_script="$1"
    local out=""
    local rc=0
    out=$(printf '%s' "$INPUT" | "$hook_script") || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        [[ -n "$out" ]] && printf '%s\n' "$out"
        exit "$rc"
    fi
    if [[ -n "$out" ]]; then
        printf '%s\n' "$out"
        exit 0
    fi
}

_octo_guard_resolve_sid

_FREEZE_ACTIVE=0
if [[ "${OCTO_FREEZE_MODE:-on}" != "off" && -f "/tmp/octopus-freeze-${_GUARD_SID}.txt" ]]; then
    _FREEZE_ACTIVE=1
fi

_CAREFUL_ACTIVE=0
if [[ "${OCTO_CAREFUL_MODE:-on}" != "off" && -f "/tmp/octopus-careful-${_GUARD_SID}.txt" ]]; then
    _CAREFUL_ACTIVE=1
fi

# Run checks in descending severity order (deny > block > ask > advisory allow)
# so a higher-severity gate always wins over a lower-severity prompt or warning.

# 1. Direct provider CLI guard (always deny when triggered).
_octo_bs='\'
_octo_sq="'"
_octo_dq='"'
_octo_stripped="${INPUT//"$_octo_bs"/}"
_octo_stripped="${_octo_stripped//"$_octo_sq"/}"
_octo_stripped="${_octo_stripped//"$_octo_dq"/}"
case "$_octo_stripped" in
    *codex*|*qwen*|*gemini*)
        if [[ "$INPUT" == *'"command"'* || "$INPUT" == *'\u'* ]]; then
            _octo_guard_check "$_HOOK_DIR/codex-exec-guard.sh"
        fi
        ;;
    *)
        if [[ "$INPUT" == *'\u'* ]]; then
            _octo_guard_check "$_HOOK_DIR/codex-exec-guard.sh"
        fi
        ;;
esac

# 2. Freeze mode boundary guard (always deny when triggered).
if [[ "$_FREEZE_ACTIVE" -eq 1 ]]; then
    _octo_guard_check "$_HOOK_DIR/freeze-check.sh"
fi

# 3. Scheduler security gate (deny or block when OCTOPUS_JOB_ID is set).
if [[ -n "${OCTOPUS_JOB_ID:-}" ]]; then
    _octo_guard_check "$_HOOK_DIR/scheduler-security-gate.sh"
fi

# 4. Careful mode destructive Bash guard (ask under Claude, deny under Codex or invalid JSON).
if [[ "$_CAREFUL_ACTIVE" -eq 1 ]]; then
    _octo_guard_check "$_HOOK_DIR/careful-check.sh"
fi

# 5. Provider routing validator (advisory stdout for orchestrate.sh invocations).
if [[ "$_octo_stripped" == *orchestrate.sh* || "$INPUT" == *'\u'* ]]; then
    if [[ "$INPUT" == *'"command"'* || "$INPUT" == *'\u'* ]]; then
        printf '%s' "$INPUT" | "$_HOOK_DIR/provider-routing-validator.sh"
    fi
fi

exit 0
