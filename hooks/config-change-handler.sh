#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus ConfigChange Hook Handler
# Triggered when Claude Code configuration changes (v2.1.49+)
# Detects Octopus setting changes and writes reload signal for orchestrate.sh
# v8.29.0: Expanded from fast-mode-only to full Octopus settings hot-reload

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


CONFIG_CHANGE_DATA=""
if [[ ! -t 0 ]]; then
    if command -v timeout >/dev/null 2>&1; then
        CONFIG_CHANGE_DATA="$(timeout 3 cat 2>/dev/null || true)"
    elif command -v gtimeout >/dev/null 2>&1; then
        CONFIG_CHANGE_DATA="$(gtimeout 3 cat 2>/dev/null || true)"
    else
        IFS= read -r -t 3 -d '' CONFIG_CHANGE_DATA || true
    fi
fi

SESSION_ID="${CLAUDE_SESSION_ID:-}"
WORKFLOW_PHASE="${OCTOPUS_WORKFLOW_PHASE:-unknown}"
SIGNAL_DIR="${HOME}/.claude-octopus"

# Log the change for debugging
if [[ "${VERBOSE:-false}" == "true" ]]; then
    echo "[ConfigChange] Session: $SESSION_ID, Phase: $WORKFLOW_PHASE" >&2
    if [[ -n "$CONFIG_CHANGE_DATA" ]]; then
        echo "[ConfigChange] Data: $CONFIG_CHANGE_DATA" >&2
    fi
fi

if [[ -n "$CONFIG_CHANGE_DATA" ]]; then
    # Detect fast mode toggle (pure Bash; zero external spawns)
    case "$CONFIG_CHANGE_DATA" in
        *'"fast"'*)
            if [[ "${VERBOSE:-false}" == "true" ]]; then
                echo "[ConfigChange] Fast mode setting changed" >&2
            fi
            ;;
    esac

    # Detect Octopus-specific setting changes (pure Bash; zero external spawns)
    NEEDS_RELOAD=false
    for setting in OCTOPUS_ROUTING_MODE OCTOPUS_AUTONOMY OCTOPUS_OPUS_MODE \
                   OCTOPUS_MAX_COST_USD OCTOPUS_MAX_PARALLEL_AGENTS \
                   OCTOPUS_QUALITY_GATE_THRESHOLD OCTOPUS_WORKTREE_ISOLATION \
                   OCTOPUS_WEBHOOK_URL OCTOPUS_AGY_SANDBOX OCTOPUS_CODEX_SANDBOX \
                   OCTOPUS_MEMORY_INJECTION OCTOPUS_PERSONA_PACKS OCTOPUS_COST_WARNINGS \
                   OCTOPUS_TOOL_POLICIES; do
        case "$CONFIG_CHANGE_DATA" in
            *"\"$setting\""*)
                NEEDS_RELOAD=true
                if [[ "${VERBOSE:-false}" == "true" ]]; then
                    echo "[ConfigChange] Octopus setting changed: $setting" >&2
                fi
                ;;
        esac
    done

    # Write reload signal for orchestrate.sh to pick up on next invocation
    if [[ "$NEEDS_RELOAD" == "true" ]]; then
        mkdir -p "$SIGNAL_DIR"
        echo "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$SIGNAL_DIR/.config-reload-signal" 2>/dev/null || true
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            echo "[ConfigChange] Wrote reload signal for orchestrate.sh" >&2
        fi
    fi
fi

: # pass-through — current hook schema treats silence as continue
exit 0
