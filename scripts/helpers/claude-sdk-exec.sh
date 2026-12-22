#!/usr/bin/env bash
# Claude Agent SDK stdin shim (v9.50.0). Routes the claude-sdk provider seat
# to the Claude Agent SDK when CLAUDE_SDK_API_KEY is set, unlocking Opus 5
# and the 1M-token context window independent of the host Claude Code session.
#
# octo pipes prompts via stdin (spawn.sh contract). Resolution order:
#   1. `claude-agent` CLI (Claude Agent SDK) if on PATH — preferred
#   2. `claude --print` headless fallback, authenticated with the SDK key
#      (ANTHROPIC_API_KEY set from CLAUDE_SDK_API_KEY, session markers stripped
#      so the inner claude never thinks it is a nested child — see #300 family)
#
# Env:
#   CLAUDE_SDK_API_KEY            required — refuses to run without it
#   OCTOPUS_CLAUDE_SDK_MODEL      default: claude-opus-5
#   OCTOPUS_CLAUDE_SDK_MAX_TOKENS default: 32768
set -euo pipefail

if [[ -z "${CLAUDE_SDK_API_KEY:-}" ]]; then
    # Standalone shim (exec'd by dispatch.sh) — matches grok-exec.sh / vibe-exec.sh
    # which also use raw echo>&2 for startup validation (no shared logger in scope).
    echo "claude-sdk-exec: CLAUDE_SDK_API_KEY is not set" >&2
    exit 78
fi

prompt=""
[[ ! -t 0 ]] && prompt="$(cat)"
if [[ -z "${prompt//[[:space:]]/}" ]]; then
    echo "claude-sdk-exec: no prompt provided on stdin" >&2
    exit 64
fi

model="${OCTOPUS_CLAUDE_SDK_MODEL:-claude-opus-5}"
max_tokens="${OCTOPUS_CLAUDE_SDK_MAX_TOKENS:-32768}"

# Run one dispatch attempt against the given model. Prefers the Agent SDK CLI,
# falls back to headless claude. Returns 69 when neither CLI exists.
# Exports ANTHROPIC_API_KEY inside a subshell before exec so the key never
# appears in any child process argv (/proc/<pid>/cmdline).
_sdk_run() {
    local run_model="$1"
    if command -v claude-agent &>/dev/null; then
        (
            unset CLAUDECODE CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_SESSION_ID \
                  CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH
            export "ANTHROPIC_API_KEY=${CLAUDE_SDK_API_KEY}"
            exec claude-agent --print --model "$run_model" --max-tokens "$max_tokens" <<<"$prompt"
        )
        return $?
    fi
    if command -v claude &>/dev/null; then
        (
            unset CLAUDECODE CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_SESSION_ID \
                  CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH
            export "ANTHROPIC_API_KEY=${CLAUDE_SDK_API_KEY}"
            export "CLAUDE_CODE_MAX_OUTPUT_TOKENS=${max_tokens}"
            exec claude --print --model "$run_model" <<<"$prompt"
        )
        return $?
    fi
    echo "claude-sdk-exec: neither claude-agent (Agent SDK) nor claude CLI found in PATH" >&2
    return 69
}

# v9.51: Fable 5 refusal/empty retry. Fable 5's safety classifiers can return
# a refusal (surfacing here as a non-zero exit or empty output) on prompts that
# the configured fallback handles fine. Retry the identical prompt once on
# Opus 5 by default, or OCTOPUS_FABLE5_FALLBACK_MODEL when set, instead of
# failing the seat. Opt out with OCTOPUS_FABLE5_NO_RETRY=1 or
# OCTOPUS_FABLE5_MODE=off. Mirrors the agy-exec silent-empty replay pattern.
# Same rule as fable5_is_model, which decides whether an exact seat gets the no-retry flag.
_is_fable() {
    case "$1" in
        arn:*.claude-fable-5*) return 0 ;;
        */*) return 1 ;;
        fable|claude-fable-5|claude-fable-5[.-]*|*.claude-fable-5*) return 0 ;;
    esac
    return 1
}
fallback_model="${OCTOPUS_FABLE5_FALLBACK_MODEL:-claude-opus-5}"
if _is_fable "$fallback_model"; then
    ! _is_fable "$model" || echo "claude-sdk-exec: rejecting a Fable model as its own fallback; using claude-opus-5" >&2
    fallback_model="claude-opus-5"
fi
# A retry must stay inside the seat's allowlist.
sdk_allowlist="${OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS:-}"
if _is_fable "$model" && [[ "${OCTOPUS_FABLE5_NO_RETRY:-}" != "1" && "${OCTOPUS_FABLE5_MODE:-auto}" != "off" ]] &&
   { [[ -z "$sdk_allowlist" ]] ||
       { source "$(dirname "${BASH_SOURCE[0]}")/../lib/agent-spec.sh" &&
           octo_model_in_allowlist "$fallback_model" "$sdk_allowlist" claude-sdk; }; }; then
    set +e
    output="$(_sdk_run "$model")"
    rc=$?
    set -e
    if [[ $rc -eq 69 ]]; then
        exit 69
    fi
    if [[ $rc -eq 0 && -n "${output//[[:space:]]/}" ]]; then
        printf '%s\n' "$output"
        exit 0
    fi
    echo "claude-sdk-exec: ${model} dispatch returned rc=${rc}, output_bytes=${#output} — retrying once on ${fallback_model} (OCTOPUS_FABLE5_NO_RETRY=1 to disable)" >&2
    _sdk_run "$fallback_model"
    exit $?
fi

_sdk_run "$model"
exit $?
