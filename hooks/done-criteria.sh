#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus — DONE Criteria Injection Hook
# UserPromptSubmit hook that detects compound tasks and injects
# completion criteria requirements to prevent partial execution.
#
# Compound task detection uses heuristics (numbered lists, bullet lists,
# multiple action verbs with conjunctions) — no LLM calls.
#
# Opt in with OCTO_DONE_CRITERIA=on. An active, session-affine Octopus workflow
# also enables it automatically.
#
# Hook event: UserPromptSubmit
# ═══════════════════════════════════════════════════════════════════════════════

set -euo pipefail

# Provider subprocesses must not receive user-session completion routing.
[[ "${OCTOPUS_PROVIDER_CHILD:-false}" == "true" ]] && exit 0
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


# Default-off fast path: avoid reading/parsing every ordinary user prompt.
if [[ "${OCTO_DONE_CRITERIA:-}" != "on" ]]; then
    _activation_lib="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}/scripts/lib/hook-activation.sh"
    [[ -r "$_activation_lib" ]] || exit 0
fi

# Read input with timeout guard
if [ -t 0 ]; then exit 0; fi
if command -v timeout &>/dev/null; then
    input=$(timeout 3 cat 2>/dev/null || true)
else
    input=$(cat 2>/dev/null || true)
fi
[[ -z "$input" ]] && exit 0

# Require an explicit preference or a session-affine active workflow.
if [[ "${OCTO_DONE_CRITERIA:-}" != "on" ]]; then
    # shellcheck source=../scripts/lib/hook-activation.sh
    source "$_activation_lib" 2>/dev/null || exit 0
    octo_hook_workflow_active "$input" || exit 0
fi

# Extract user prompt text from JSON
prompt=""
if command -v python3 &>/dev/null; then
    prompt=$(printf '%s' "$input" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d.get('prompt', d.get('message', d.get('content', ''))))" 2>/dev/null) || true
fi
if [[ -z "$prompt" ]]; then
    # Match complete strings so escaped quotes do not truncate the prompt.
    prompt_pattern='"(prompt|message|content)"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
    if [[ "$input" =~ $prompt_pattern ]]; then
        # Decode escapes in one pass, keeping literal backslashes distinct
        # from JSON newlines. The C locale makes character offsets byte-based.
        prompt=$(printf '%s\n' "${BASH_REMATCH[2]}" | LC_ALL=C awk '
            {
                size = length($0)
                for (i = 1; i <= size; i++) {
                    ch = substr($0, i, 1)
                    if (ch == "\\") {
                        ch = substr($0, ++i, 1)
                        if (ch == "n") ch = "\n"
                        else if (ch == "r") ch = "\r"
                        else if (ch == "t") ch = "\t"
                        else if (ch != "\\" && ch != "\"") ch = "\\" ch
                    }
                    printf "%s", ch
                }
            }
        ')
    fi
fi
[[ -z "$prompt" ]] && exit 0

# Skip short prompts (< 30 chars unlikely to be compound)
[[ ${#prompt} -lt 30 ]] && exit 0

# ── Compound task detection (heuristic, not LLM) ────────────────────────────

compound=false

# Pattern 1: Numbered lists (1. foo 2. bar  OR  1) foo 2) bar), inline or one
# item per line. grep matches line by line, so count line-start items separately.
if grep -qE '(^|[[:space:]])[0-9]+[.)][[:space:]].*[0-9]+[.)][[:space:]]' <<< "$prompt"; then
    compound=true
fi
numbered_count=$(grep -cE '^[[:space:]]*[0-9]+[.)][[:space:]]' <<< "$prompt" 2>/dev/null) || numbered_count=0
if [[ "$numbered_count" -ge 2 ]]; then
    compound=true
fi

# Pattern 2: Multiple action verbs connected by conjunctions
verb_pattern='(add|create|fix|update|implement|remove|delete|change|modify|refactor|write|build|test|deploy|configure|setup|install|move|rename|merge|split|extract|convert)'
if grep -qiE "${verb_pattern}.*(and|then|also|plus|additionally|furthermore|next|after that|finally).*${verb_pattern}" <<< "$prompt"; then
    compound=true
fi

# Pattern 3: Bullet lists (- or * at start of line, 2+ bullets)
bullet_count=$(printf '%s' "$prompt" | grep -cE '(^|\\n)[[:space:]]*[-*][[:space:]]' 2>/dev/null) || bullet_count=0
if [[ "$bullet_count" -ge 2 ]]; then
    compound=true
fi

# ── Emit additional context if compound task detected ────────────────────────

if $compound; then
    CONTEXT="[🐙 Octopus] Compound task detected — multiple distinct actions. Before executing: (1) List specific, verifiable completion criteria for EACH part. (2) Execute each part methodically. (3) Before declaring done, verify EACH criterion is met. Do not skip any part. A task is not done until every criterion is verified."
    echo "{\"hookSpecificOutput\":{\"hookEventName\":\"UserPromptSubmit\",\"additionalContext\":\"${CONTEXT}\"}}"
fi
