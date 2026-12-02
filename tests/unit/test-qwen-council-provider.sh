#!/bin/bash
# tests/unit/test-qwen-council-provider.sh
# Tests that Qwen is a seatable council provider org:
#   - present in the council auto/allowed provider lists
#   - representable by a persona so council diversity/scoring can seat it
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Qwen council provider"

COUNCIL="$PROJECT_ROOT/scripts/lib/council.sh"
CONFIG="$PROJECT_ROOT/agents/config.yaml"
USAGE="$PROJECT_ROOT/scripts/lib/usage-help.sh"

test_qwen_in_auto_list() {
    test_case "council auto provider list includes qwen"

    if ( source "$COUNCIL" && [[ ",$COUNCIL_DEFAULT_PROVIDERS," == *",qwen,"* ]] ); then
        test_pass
    else
        test_fail "Council default provider policy should include qwen"
    fi
}

test_qwen_no_stale_list() {
    test_case "no stale qwen-less provider list remains in council.sh"

    if grep -q 'claude,codex,gemini,opencode,openrouter' "$COUNCIL"; then
        test_fail "council.sh still contains a provider list without qwen"
    else
        test_pass
    fi
}

test_qwen_validates() {
    test_case "council_validate_provider_list accepts an explicit qwen request"

    # council.sh is source-safe (function definitions only); validate is pure.
    if ( source "$COUNCIL" && council_validate_provider_list "claude,codex,qwen" >/dev/null 2>&1 ); then
        test_pass
    else
        test_fail "--providers claude,codex,qwen should be accepted"
    fi
}

test_qwen_persona_seat() {
    test_case "config.yaml gives the qwen org a council persona with codex fallback"

    local block
    block="$(awk '/^  python-pro:/{f=1} f{print} f&&/^  [a-z].*:/&&!/^  python-pro:/{exit}' "$CONFIG")"
    if [[ "$block" == *"cli: qwen"* ]] && [[ "$block" == *"fallback_cli: codex"* ]]; then
        test_pass
    else
        test_fail "a persona should default to cli: qwen with fallback_cli: codex"
    fi
}

test_qwen_usage_doc() {
    test_case "usage help lists qwen as a --providers option"

    local rendered
    rendered=$(bash -c 'source "'$USAGE'"; usage_command council' 2>/dev/null || true)
    if [[ "$rendered" == *"qwen"* ]]; then
        test_pass
    else
        test_fail "rendered Council usage should document qwen"
    fi
}

test_qwen_syntax() {
    test_case "council.sh and usage-help.sh remain valid bash"

    if bash -n "$COUNCIL" && bash -n "$USAGE"; then
        test_pass
    else
        test_fail "edited scripts have syntax errors"
    fi
}

test_qwen_dispatch_model_flag() {
    test_case "qwen omits -m for its own default and passes an explicit pin"

    local default_cmd pinned_cmd
    default_cmd=$(
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        get_agent_model() { echo default; }
        get_agent_command qwen review code-reviewer 2>/dev/null
    )
    pinned_cmd=$(
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        get_agent_model() { echo qwen3-coder-plus; }
        get_agent_command qwen review code-reviewer 2>/dev/null
    )
    if [[ "$default_cmd" == *"qwen -o text"* && "$default_cmd" != *" -m "* &&
          "$pinned_cmd" == *" -m qwen3-coder-plus"* ]]; then
        test_pass
    else
        test_fail "default: '$default_cmd' pinned: '$pinned_cmd'"
    fi
}

test_qwen_resolver_default() {
    test_case "qwen falls back to the CLI's configured default, not a bare model name"

    if grep -q 'qwen\*) *resolved_model="default"' "$PROJECT_ROOT/scripts/lib/model-resolver.sh"; then
        test_pass
    else
        test_fail "model-resolver.sh should resolve qwen to default"
    fi
}

test_qwen_in_auto_list
test_qwen_dispatch_model_flag
test_qwen_resolver_default
test_qwen_no_stale_list
test_qwen_validates
test_qwen_persona_seat
test_qwen_usage_doc
test_qwen_syntax

test_summary
