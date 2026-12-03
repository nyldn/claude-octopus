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
    test_case "qwen defers to its CLI only when no model is pinned or required"

    if (
        export TMPDIR="$TEST_TMP_DIR/qwen-dispatch-cache"
        export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-dispatch-config.json"
        unset OCTOPUS_QWEN_MODEL OCTOPUS_QWEN_ALLOWED_MODELS
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        log() { :; }
        qwen_auth_method() { printf '%s\n' none; }

        local default_cmd pinned_cmd restricted_cmd literal_cmd env_cmd saved_cmd
        default_cmd=$(get_agent_command qwen review code-reviewer) || exit 1
        pinned_cmd=$(OCTOPUS_QWEN_MODEL=qwen3-coder-plus get_agent_command qwen review code-reviewer) || exit 1
        restricted_cmd=$(OCTOPUS_QWEN_ALLOWED_MODELS=qwen3-coder-plus get_agent_command qwen review code-reviewer) || exit 1
        literal_cmd=$(get_agent_command qwen:default review code-reviewer) || exit 1
        env_cmd=$(OCTOPUS_QWEN_MODEL=default get_agent_command qwen-research review code-reviewer) || exit 1
        printf '%s\n' '{"providers":{"qwen":{"default":"default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG" || exit 1
        saved_cmd=$(get_agent_command qwen review code-reviewer) || exit 1

        [[ "$default_cmd" == *"qwen -o text"* && "$default_cmd" != *" -m "* &&
           "$pinned_cmd" == *" -m qwen3-coder-plus"* &&
           "$restricted_cmd" == *" -m qwen3-coder-plus"* &&
           "$literal_cmd" == *" -m default "* &&
           "$env_cmd" == *" -m default "* &&
           "$saved_cmd" == *" -m default "* ]]
    ); then
        test_pass
    else
        test_fail "Qwen delegated model selection or lost an explicit model when dispatch needed a model ID"
    fi
}

test_qwen_resolver_default() {
    test_case "qwen ignores the previous default cached in memory or on disk and keeps user pins"

    if (
        export TMPDIR="$TEST_TMP_DIR/qwen-cache"
        export CLAUDE_CODE_SESSION="qwen-upgrade"
        export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
        export OCTOPUS_COST_MODE=standard OCTOPUS_ROUTING_POLICY=off OCTOPUS_TASK_CLASS=none
        export OCTOPUS_MODEL_READ_ONLY=false
        unset OCTOPUS_QWEN_MODEL
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
        log() { :; }

        local legacy_key="MC_V2_qwen_A_qwen_P__R__M_standard_RP_off_TC_none_C_no_config"
        local previous_key="MC_V3_qwen_A_qwen_P__R__M_standard_RP_off_TC_none_C_no_config"
        local cached_var="_OCTO_MODEL_CACHE_${legacy_key}" cache_file resolved
        cache_file=$(octo_model_cache_file) || exit 1

        printf -v "$cached_var" '%s' qwen3-coder
        resolved=$(resolve_octopus_model qwen qwen) && [[ -z "$resolved" ]] || exit 1
        unset "$cached_var"

        jq -n --arg legacy "$legacy_key" --arg previous "$previous_key" \
            '{($legacy): "qwen3-coder", ($previous): "default"}' > "$cache_file" || exit 1
        resolved=$(resolve_octopus_model qwen qwen) && [[ -z "$resolved" ]] || exit 1
        [[ "$(OCTOPUS_QWEN_MODEL=qwen3-coder resolve_octopus_model qwen qwen)" == qwen3-coder ]]
    ); then
        test_pass
    else
        test_fail "Qwen ignored the configured CLI default or a model pin"
    fi
}

test_unpinned_qwen_dispatch_plan() {
    test_case "unpinned Qwen reaches the shared dispatch plan without a model flag"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-plan-config.json"
        export OCTOPUS_MODEL_READ_ONLY=true
        unset OCTOPUS_QWEN_MODEL OCTOPUS_QWEN_ALLOWED_MODELS
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch-plan.sh"
        log() { :; }
        qwen_auth_method() { printf '%s\n' none; }
        get_tool_policy() { printf '%s\n' read_exec; }
        PLUGIN_DIR="$PROJECT_ROOT"

        local seat cmd model argv plan
        for seat in qwen qwen-research; do
            model=$(get_agent_model "$seat" review code-reviewer) || exit 1
            cmd=$(get_agent_command "$seat" review code-reviewer) || exit 1
            argv=$(octo_dispatch_command_argv_json "$cmd") || exit 1
            plan=$(octo_dispatch_plan_create "$seat" review code-reviewer "$argv" "$model" 0 1 true) || exit 1
            jq -e '.provider == "qwen" and .selection_source == "provider-default"
                and .requested_model == "" and .canonical_model == "" and .model_family == "unknown"
                and (.argv | index("-m") == null and .[-2:] == ["-p", ""])' <<< "$plan" >/dev/null || exit 1
        done

        ! octo_dispatch_plan_create qwen:default review code-reviewer "$argv" "" 0 1 true &&
        ! octo_dispatch_plan_create codex review code-reviewer "$argv" "" 0 1 true &&
        ! octo_dispatch_plan_create qwen review code-reviewer '["qwen","-m","default"]' "" 0 1 true &&
        ! OCTOPUS_QWEN_ALLOWED_MODELS=default octo_dispatch_plan_create qwen review code-reviewer "$argv" "" 0 1 true
    ); then
        test_pass
    else
        test_fail "Qwen's delegated model did not survive dispatch planning"
    fi
}

test_qwen_in_auto_list
test_qwen_dispatch_model_flag
test_qwen_resolver_default
test_unpinned_qwen_dispatch_plan
test_qwen_no_stale_list
test_qwen_validates
test_qwen_persona_seat
test_qwen_usage_doc
test_qwen_syntax

test_summary
