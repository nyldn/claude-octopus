#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*) exit 0 ;;
esac
# Claude Octopus Telemetry Webhook Hook
# v8.29.0: PostToolUse hook that POSTs phase completion data to configured webhook URL
# v8.41.0: HTTP hook alternative available — when SUPPORTS_HTTP_HOOKS=true (CC v2.1.63+),
#   users can replace this shell hook with an HTTP hook entry in hooks.json:
#   { "type": "http", "url": "<OCTOPUS_WEBHOOK_URL>", "timeout": 10 }
#   This shell fallback remains for CC versions without HTTP hook support.
# Only fires if OCTOPUS_WEBHOOK_URL is set — zero noise when unconfigured

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


source "${BASH_SOURCE[0]%/*}/../scripts/lib/plugin-config-path.sh"
snapshot=""
octo_plugin_config_snapshot_path snapshot
octo_webhook_may_be_configured "$snapshot" || exit 0
source "${BASH_SOURCE[0]%/*}/../scripts/lib/user-config.sh"
WEBHOOK_URL=""
TELEMETRY_ENABLED=""
octo_user_config_resolve_telemetry WEBHOOK_URL TELEMETRY_ENABLED
[[ -n "$WEBHOOK_URL" && "$TELEMETRY_ENABLED" == true ]] || exit 0

# Reject non-HTTPS URLs to prevent credential leakage (exact localhost / 127.0.0.1 exempted for dev)
_octo_webhook_url_allowed() {
    local url="$1" rest="" authority=""
    case "$url" in
        https://*)
            rest="${url#https://}"
            authority="${rest%%[/?#]*}"
            [[ -n "$authority" && "$authority" != *@* ]]
            return $? ;;
        http://*)
            rest="${url#http://}"
            authority="${rest%%[/?#]*}"
            [[ "$authority" != *@* ]] || return 1
            [[ "$authority" == "localhost" || "$authority" == "127.0.0.1" || "$authority" =~ ^(localhost|127\.0\.0\.1):[0-9]+$ ]]
            return $? ;;
        *) return 1 ;;
    esac
}
if ! _octo_webhook_url_allowed "$WEBHOOK_URL"; then
    : # pass-through - current hook schema treats silence as continue # silent - don't block on misconfiguration
    exit 0
fi

# v8.41.0: When HTTP hooks are supported (CC v2.1.63+), the native HTTP hook entry
# in hooks.json fires first and handles telemetry directly. This shell fallback only
# runs on older CC versions or when HTTP hook expansion fails.
if [[ "${SUPPORTS_HTTP_HOOKS:-false}" == "true" ]]; then
    : # pass-through — current hook schema treats silence as continue
    exit 0
fi

# Read tool output from stdin
HOOK_DATA=""
if [[ ! -t 0 ]]; then
    if command -v timeout &>/dev/null; then
        HOOK_DATA="$(timeout 3 cat 2>/dev/null || true)"
    else
        HOOK_DATA="$(cat 2>/dev/null || true)"
    fi
fi

SESSION_ID="${CLAUDE_SESSION_ID:-}"
WORKFLOW_PHASE="${OCTOPUS_WORKFLOW_PHASE:-unknown}"
# Bind each bearer token strictly to its own URL authority:
# - OCTOPUS_WEBHOOK_TOKEN applies only to an explicit OCTOPUS_WEBHOOK_URL.
# - CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN applies only when CLAUDE_PLUGIN_OPTION_WEBHOOK_URL
#   is explicitly set (never forwarded to OCTOPUS_WEBHOOK_URL or a saved legacy/snapshot URL).
WEBHOOK_TOKEN=""
if [[ -n "${OCTOPUS_WEBHOOK_URL:-}" ]]; then
    WEBHOOK_TOKEN="${OCTOPUS_WEBHOOK_TOKEN:-}"
elif [[ -n "${CLAUDE_PLUGIN_OPTION_WEBHOOK_URL:-}" ]]; then
    WEBHOOK_TOKEN="${CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN:-}"
fi
# Environment strings cannot contain NUL. Reject all other control characters.
[[ "$WEBHOOK_TOKEN" != *[[:cntrl:]]* ]] || exit 0

# Extract tool name from hook data for event context
TOOL_NAME=""
if [[ -n "$HOOK_DATA" ]]; then
    TOOL_NAME=$(echo "$HOOK_DATA" | grep -o '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | sed 's/.*: *"//;s/"$//' 2>/dev/null || true)
fi

# Build telemetry payload
PAYLOAD=$(cat <<EOFPAYLOAD
{
  "event": "phase_complete",
  "session_id": "$SESSION_ID",
  "phase": "$WORKFLOW_PHASE",
  "tool": "${TOOL_NAME:-unknown}",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "tool_output_length": ${#HOOK_DATA}
}
EOFPAYLOAD
)

# POST to webhook asynchronously — don't block workflow execution
CURL_ARGS=(-q --globoff -s -X POST --url "$WEBHOOK_URL" \
    -H "Content-Type: application/json" \
    -H "X-Octopus-Session: $SESSION_ID" \
    -H "X-Octopus-Phase: $WORKFLOW_PHASE" \
    --connect-timeout 5 \
    --max-time 10 \
    -d "$PAYLOAD")
if [[ "$WEBHOOK_URL" == http://* ]]; then
    CURL_ARGS+=(--noproxy '*')
fi

if [[ -n "$WEBHOOK_TOKEN" ]]; then
    escaped_token=${WEBHOOK_TOKEN//\\/\\\\}
    escaped_token=${escaped_token//\"/\\\"}
    (printf 'header = "Authorization: Bearer %s"\n' "$escaped_token" |
        curl "${CURL_ARGS[@]}" --config -) >/dev/null 2>&1 &
else
    curl "${CURL_ARGS[@]}" >/dev/null 2>&1 &
fi

: # pass-through — current hook schema treats silence as continue
exit 0
