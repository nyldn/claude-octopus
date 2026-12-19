#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# Claude Octopus — Strategy Rotation Hook
# PostToolUse hook that tracks consecutive tool failures and injects
# a strategy rotation prompt when the same tool keeps failing.
#
# Prevents agents from repeating the same failing approach by forcing
# a fundamentally different strategy after N consecutive failures.
#
# Configuration:
#   OCTO_STRATEGY_ROTATION_THRESHOLD  — failures before rotation (default: 2)
#   OCTO_STRATEGY_ROTATION=off        — disable entirely
#
# State file: /tmp/octopus-failures-${CLAUDE_SESSION_ID}.json
# Hook event: PostToolUse (matcher: Bash|Edit|Write)

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_HOOK_DIR/../scripts/lib/session-id.sh" 2>/dev/null || true

# ── Kill switch ──────────────────────────────────────────────────────
[[ "${OCTO_STRATEGY_ROTATION:-on}" == "off" ]] && exit 0

# ── Read stdin (hook protocol — drain to prevent SIGPIPE) ────────────
INPUT=""
if command -v timeout &>/dev/null; then
    INPUT=$(timeout 3 cat 2>/dev/null) || true
else
    INPUT=$(cat 2>/dev/null) || true
fi
[[ -z "$INPUT" ]] && exit 0

# ── Session identification ───────────────────────────────────────────
if declare -f octo_resolve_session_id >/dev/null 2>&1; then
    SESSION=$(octo_resolve_session_id "$$" "$INPUT")
else
    SESSION="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-$$}}"
fi
STATE_FILE="/tmp/octopus-failures-${SESSION}.json"
THRESHOLD="${OCTO_STRATEGY_ROTATION_THRESHOLD:-2}"

# ── Detect tool name + failure in a single jq pass (or fallback) ─────
TOOL_KEY=""
IS_FAILURE=false
ERROR_SNIPPET=""
HAS_JQ=false
command -v jq &>/dev/null && HAS_JQ=true

if [[ "$HAS_JQ" == true ]]; then
    # Single jq invocation extracts tracked tool key, failure flag, and error snippet
    _jq_parsed=$(printf '%s' "$INPUT" | jq -r '
        if type == "object" then
            ((.tool_name // .tool // "") | tostring | ascii_downcase) as $t
            | if ($t == "bash" or $t == "edit" or $t == "write") then
                ((.exit_code // .exitCode) as $ec
                 | if ($ec != null and ($ec | tostring) != "" and ($ec | tostring) != "0") then
                     [$t, "true", ("exit code " + ($ec | tostring))]
                   else
                     ((.result // .output // .error // "") | tostring) as $res
                     | if ($res != "" and ($res | test("(^|\n)(error:|FAIL:)|failed to |command not found|permission denied|no such file|syntax error"; "i"))) then
                         [$t, "true", ($res[0:200] | gsub("[\r\n\t]"; " "))]
                       elif (.error != null and .error != false and .error != "") then
                         [$t, "true", ((.error | tostring)[0:200] | gsub("[\r\n\t]"; " "))]
                       else
                         [$t, "false", ""]
                       end
                   end)
                | join("\t")
              else
                empty
              end
        else
            empty
        end
    ' 2>/dev/null) || _jq_parsed=""

    if [[ -n "$_jq_parsed" ]]; then
        IFS=$'\t' read -r TOOL_KEY IS_FAILURE ERROR_SNIPPET <<< "$_jq_parsed"
    fi
fi

# Fallback detection if jq is absent or input was not valid JSON
if [[ -z "$TOOL_KEY" ]]; then
    if [[ "$HAS_JQ" == true ]] && printf '%s' "$INPUT" | jq -e 'type == "object"' >/dev/null 2>&1; then
        # Valid JSON object, but not a tracked tool (bash/edit/write)
        exit 0
    fi
    if printf '%s' "$INPUT" | grep -qiE '"(tool_name|tool)"[[:space:]]*:[[:space:]]*"bash"' 2>/dev/null; then
        TOOL_KEY="bash"
    elif printf '%s' "$INPUT" | grep -qiE '"(tool_name|tool)"[[:space:]]*:[[:space:]]*"edit"' 2>/dev/null; then
        TOOL_KEY="edit"
    elif printf '%s' "$INPUT" | grep -qiE '"(tool_name|tool)"[[:space:]]*:[[:space:]]*"write"' 2>/dev/null; then
        TOOL_KEY="write"
    else
        exit 0
    fi
    if printf '%s' "$INPUT" | grep -qiE '"exit_code"[[:space:]]*:[[:space:]]*[1-9]' 2>/dev/null; then
        IS_FAILURE=true
        ERROR_SNIPPET="non-zero exit code"
    elif printf '%s' "$INPUT" | grep -qiE '"error"[[:space:]]*:' 2>/dev/null; then
        IS_FAILURE=true
        ERROR_SNIPPET="error in result"
    fi
fi

# ── Load, update, write state and read consecutive count in 1 jq call ─
CONSECUTIVE=0
if [[ "$HAS_JQ" == true ]]; then
    _state_in="{}"
    [[ -f "$STATE_FILE" ]] && _state_in=$(cat "$STATE_FILE" 2>/dev/null || echo "{}")
    [[ -z "$_state_in" ]] && _state_in="{}"

    _jq_state_out=$(printf '%s' "$_state_in" | jq -r -R -s \
        --arg key "$TOOL_KEY" \
        --arg is_fail "$IS_FAILURE" \
        --arg err "$ERROR_SNIPPET" '
        (try fromjson catch {}) | (if type == "object" then . else {} end)
        | if $is_fail == "true" then
            ((.[$key].consecutive // 0) | if type == "number" then . + 1 else 1 end) as $next
            | .[$key] = {"consecutive": $next, "last_error": $err}
          else
            .[$key] = {"consecutive": 0, "last_error": ""}
          end
        | ((.[$key].consecutive | tostring) + "\n" + tojson)
    ' 2>/dev/null) || _jq_state_out=""

    if [[ -n "$_jq_state_out" ]]; then
        CONSECUTIVE="${_jq_state_out%%$'\n'*}"
        STATE="${_jq_state_out#*$'\n'}"
        [[ "$CONSECUTIVE" =~ ^[0-9]+$ ]] || CONSECUTIVE=0
        [[ -n "$STATE" ]] && printf '%s' "$STATE" > "$STATE_FILE" 2>/dev/null || true
    fi
else
    # Without jq, use a simpler counter file per tool
    COUNTER_FILE="/tmp/octopus-failures-${SESSION}-${TOOL_KEY}.count"
    if [[ "$IS_FAILURE" == "true" ]]; then
        CURRENT=0
        [[ -f "$COUNTER_FILE" ]] && CURRENT=$(cat "$COUNTER_FILE" 2>/dev/null) || CURRENT=0
        [[ "$CURRENT" =~ ^[0-9]+$ ]] || CURRENT=0
        CONSECUTIVE=$((CURRENT + 1))
        printf '%s' "$CONSECUTIVE" > "$COUNTER_FILE" 2>/dev/null || true
    else
        printf '0' > "$COUNTER_FILE" 2>/dev/null || true
        exit 0
    fi
fi

# Only emit rotation guidance when threshold is met
if [[ "$CONSECUTIVE" -ge "$THRESHOLD" ]]; then
    # Map tool key to display name (avoid ${^} for macOS bash 3 compat)
    TOOL_DISPLAY="$TOOL_KEY"
    [[ "$TOOL_KEY" == "bash" ]] && TOOL_DISPLAY="Bash"
    [[ "$TOOL_KEY" == "edit" ]] && TOOL_DISPLAY="Edit"
    [[ "$TOOL_KEY" == "write" ]] && TOOL_DISPLAY="Write"

    ROTATION_MSG="STRATEGY ROTATION NEEDED: The ${TOOL_DISPLAY} tool has failed ${CONSECUTIVE} consecutive times. This approach is not working. You MUST try a fundamentally different approach:\\n- If you've been running the same command with variations, try a completely different command\\n- If you've been editing the same file, consider the problem is elsewhere\\n- If you've been retrying after the same error, step back and investigate the root cause\\n- State what you'll do differently BEFORE attempting it"

    cat <<EOF
{"additionalContext":"[🐙 Octopus] ${ROTATION_MSG}"}
EOF
fi
