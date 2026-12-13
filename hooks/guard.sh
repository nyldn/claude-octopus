#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus PreToolUse Safety Guard (E3, onFailure: block)
#
# Single isolated failure domain for all blocking PreToolUse safety gates:
#   1. Scheduler security gate (when OCTOPUS_JOB_ID is set) [Bash]
#   2. Direct provider CLI guard (codex, qwen, gemini) [Bash]
#   3. Freeze mode boundary guard (Edit, Write, apply_patch)
#   4. Careful mode destructive Bash guard [Bash]
#   5. Provider routing validator (orchestrate.sh advisory) [Bash]
#
# Beyond the shared uname -s Windows-inert header above, dormant hot paths
# (ordinary Bash/Edit/Write calls without active safety state or matching
# triggers) use pure Bash built-ins and avoid spawning python3, jq, grep, sed,
# awk, timeout, or cat. On pipes, built-in read -d '' reads byte-by-byte with a
# 7s fail-closed cap (suitable for typical <1.5 MB hook payloads; Phase 4 ports
# this hook to Node ESM).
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
# With -d '', clean EOF returns 1; status 0 means a raw NUL byte stopped
# reading early. On Bash 4+, a timeout returns >128; on Bash 3.2 (macOS
# /bin/bash), a timed-out read also returns 1 and discards partial input, so we
# check elapsed SECONDS as well. Fail closed with exit 2 on any non-EOF read.
INPUT=""
if [[ ! -t 0 ]]; then
    _octo_read_timeout=7
    _octo_read_start="$SECONDS"
    _octo_read_rc=0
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

# Resolve tool_name without spawning external tools on the unambiguous path.
# Leaves _GUARD_TOOL empty on malformed JSON or ambiguous payloads so callers
# can disambiguate with jq only when a gate is actually active.
_GUARD_TOOL=""
_GUARD_TOOL_RESOLVED=0
_octo_guard_resolve_tool_fast() {
    if [[ "$INPUT" == *'"tool_name"'* ]]; then
        local rest="${INPUT#*'"tool_name"'}"
        local pat='"tool_name"[[:space:]]*:[[:space:]]*"([^"\\]+)"'
        if [[ "$INPUT" != *'\u'* && "$rest" != *'"tool_name"'* && "$INPUT" =~ $pat ]]; then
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

_octo_guard_resolve_sid
_octo_guard_resolve_tool_fast

_FREEZE_ACTIVE=0
if [[ "${OCTO_FREEZE_MODE:-on}" != "off" && -f "/tmp/octopus-freeze-${_GUARD_SID}.txt" ]]; then
    _FREEZE_ACTIVE=1
fi

_CAREFUL_ACTIVE=0
if [[ "${OCTO_CAREFUL_MODE:-on}" != "off" && -f "/tmp/octopus-careful-${_GUARD_SID}.txt" ]]; then
    _CAREFUL_ACTIVE=1
fi

# Pure-Bash dormant fast exit: if no safety mode is active and neither "command"
# nor a JSON unicode escape appears in stdin, no gate can match.
if [[ "$_FREEZE_ACTIVE" -eq 0 && "$_CAREFUL_ACTIVE" -eq 0 && -z "${OCTOPUS_JOB_ID:-}" ]]; then
    if [[ "$INPUT" != *'"command"'* && "$INPUT" != *'\u'* ]]; then
        exit 0
    fi
fi

# Disambiguate tool_name with jq only when needed (repeated tool_name or \u).
if [[ "$_GUARD_TOOL_RESOLVED" -eq 0 ]]; then
    _octo_guard_resolve_tool_jq
fi

_IS_EDIT_TOOL=0
case "$_GUARD_TOOL" in
    Edit|Write|apply_patch) _IS_EDIT_TOOL=1 ;;
esac

# Run blocking checks before prompt/advisory checks. Scheduler runs before
# provider checks so a stalling provider delegate cannot starve a scheduled job's
# security policy within the shared hook timeout.

# 1. Scheduler security gate (Bash or malformed JSON when OCTOPUS_JOB_ID is set,
# preserving origin/main scope).
if [[ -n "${OCTOPUS_JOB_ID:-}" && "$_IS_EDIT_TOOL" -eq 0 ]]; then
    _octo_guard_check "$_HOOK_DIR/scheduler-security-gate.sh"
fi

# 2. Direct provider CLI guard (Bash only; always deny when triggered).
# Avoid quadratic Bash parameter substitutions on non-Bash tools or large
# payloads (>8 KB); delegate large Bash payloads directly to jq-backed guard.
# Strip JSON double-backslash pairs (\\) BEFORE \n/\r so shell-escaped letters
# like qwe\n (JSON qwe\\n) or gemi\ni (JSON gemi\\ni) keep their letters while
# backslash-newline continuations (JSON \\\n) still join cleanly.
_octo_stripped=""
_octo_stripped_ready=0
if [[ "$_IS_EDIT_TOOL" -eq 0 ]]; then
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
# blocks Bash so /octo:unfreeze recovery stays reachable if Python is unavailable).
if [[ "$_FREEZE_ACTIVE" -eq 1 && "$_GUARD_TOOL" != "Bash" ]]; then
    _octo_guard_check "$_HOOK_DIR/freeze-check.sh"
fi

# 4. Careful mode destructive Bash guard (Bash or malformed JSON; never blocks
# Edit/Write if Python is unavailable).
if [[ "$_CAREFUL_ACTIVE" -eq 1 && "$_IS_EDIT_TOOL" -eq 0 ]]; then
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
if [[ "$_IS_EDIT_TOOL" -eq 0 ]]; then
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
