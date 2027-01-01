#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
unset OCTO_ALLOWED_PROVIDERS OCTOPUS_PROVIDERS_CONFIG OCTOPUS_FACTORY_AGENT \
    OCTOPUS_FACTORY_QUALITY_AGENT OCTOPUS_FACTORY_SCENARIOS_AGENT \
    OCTOPUS_FACTORY_HOLDOUT_AGENT OCTOPUS_FACTORY_SATISFACTION_AGENT \
    OCTOPUS_QUALITY_AGENT OCTOPUS_SCENARIOS_AGENT OCTOPUS_HOLDOUT_AGENT OCTOPUS_SATISFACTION_AGENT
export HOME="$TEST_TMP_DIR/home"
export OCTOPUS_CONFIG_DIR="$HOME/.claude-octopus/config"
export XDG_CACHE_HOME="$TEST_TMP_DIR/cache"
mkdir -p "$OCTOPUS_CONFIG_DIR" "$XDG_CACHE_HOME"
source "$PROJECT_ROOT/scripts/lib/factory.sh"
source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
test_suite "Factory holdout evidence"

log() { printf '%s\n' "$*" >&2; }
stub_initialized_session() {
    local target="$1" run_dir="$2"
    printf '%s\n' '{}' > "$run_dir/session.json" || return 1
    printf '%s\n' "$target" '{}'
}
stub_passing_nqs() {
    local scorecard='{"composite":100,"verdict":"PASS"}'
    printf '%s\n' "$scorecard" > "$2/nqs-scores.json" || return 1
    printf '100|PASS\n'
    if [[ "${4:-}" == --include-scorecard ]]; then
        printf '%s\n' "$scorecard"
    fi
}
run_agent_sync() {
    touch "$case_dir/provider-called"
    printf '%s\n' "$2" | awk '/^### Scenario [0-9]+:/ { print; print "**Verdict:** PASS" }'
    echo 'Score: 1.00'
}

test_case "Factory routes each operation and skips excluded providers even without health checks"
if (
    run_dir="$TEST_TMP_DIR/routing"
    mkdir -p "$run_dir"
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    PLUGIN_DIR="$PROJECT_ROOT"
    OCTOPUS_PROVIDERS_CONFIG="$run_dir/providers.json"
    printf 'Check the invoice total.\n' > "$run_dir/spec.md"
    printf '### Scenario 1: total\nCheck the sum.\n' > "$run_dir/scenarios-holdout.md"
    cat > "$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{"routing":{"roles":{"spec-quality-analyst":{"provider":"openrouter","model":"openai/gpt-5.3"}},
            "phases":{"factory":"commandcode:research"},
            "fallbackChains":{"factory":[{"provider":"openai-compatible","model":"fixture-model"},
                                         {"provider":"codex"}]}},
 "providers":{"commandcode":{"research":"deepseek/deepseek-v4-pro"}}}
JSON
    run_agent_sync() {
        printf '%s %s\n' "$4" "$1" >> "$run_dir/calls"
        case "$4" in
            spec-quality-analyst) echo '{"completeness":1,"clarity":1,"testability":1,"feasibility":1,"specificity":1,"structure":1,"consistency":1,"behavioral_coverage":1,"constraint_clarity":1,"dependency_completeness":1,"acceptance_criteria":1,"complexity_match":1}' ;;
            qa-engineer) printf '### Scenario 1: invoice\nCheck the total.\n' ;;
            qa-reviewer) printf '### Scenario 1: total\n**Verdict:** PASS\nScore: 1.00\n' ;;
            evaluator) printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n' ;;
        esac
    }
    OCTOPUS_OPENROUTER_MODEL=openai/gpt-5.4 score_nlspec_quality "$run_dir/spec.md" "$run_dir" || exit 1
    generate_factory_scenarios "$run_dir/spec.md" "$run_dir" || exit 1
    OCTOPUS_FACTORY_AGENT=agy
    OCTOPUS_FACTORY_QUALITY_AGENT=codex score_nlspec_quality "$run_dir/spec.md" "$run_dir" || exit 1
    OCTOPUS_FACTORY_SCENARIOS_AGENT=codex generate_factory_scenarios "$run_dir/spec.md" "$run_dir" || exit 1
    OCTO_ALLOWED_PROVIDERS=codex,agy
    run_holdout_tests "$run_dir" || exit 1
    OCTOPUS_FACTORY_HOLDOUT_AGENT=openai-tools:fixture-model run_holdout_tests "$run_dir" || exit 1
    OCTOPUS_FACTORY_SATISFACTION_AGENT=openai-compatible-agent:fixture-model score_satisfaction "$run_dir" 0.9 1 || exit 1
    diff -u - "$run_dir/calls" <<'EXPECTED'
spec-quality-analyst openrouter:openai/gpt-5.4
qa-engineer commandcode:deepseek/deepseek-v4-pro
spec-quality-analyst codex
qa-engineer codex
qa-reviewer agy
qa-reviewer codex
evaluator codex
EXPECTED
); then test_pass
else test_fail "Unexpected Factory provider or model"; fi

test_case "Factory preserves the historical executor for model-only routes"
if (
    unset OCTO_ALLOWED_PROVIDERS OCTOPUS_FACTORY_AGENT OCTOPUS_FACTORY_QUALITY_AGENT \
        OCTOPUS_CLAUDE_MODEL CLAUDE_MODEL OCTOPUS_CLAUDE_ALLOWED_MODELS
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    PLUGIN_DIR="$PROJECT_ROOT"
    _BARE_OPT=""
    OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/model-only-routes.json"
    for route in '"claude-sonnet-5-6"' '{"model":"claude-sonnet-5-6"}'; do
        jq -n --argjson route "$route" '{routing:{roles:{"spec-quality-analyst":$route}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        factory_agents=()
        _factory_routes quality spec-quality-analyst claude-sonnet agy || exit 1
        [[ "${factory_agents[0]}" == claude-sonnet:claude-sonnet-5-6 ]] || exit 1
        get_agent_command "${factory_agents[0]}" factory spec-quality-analyst >/dev/null || exit 1
    done
); then test_pass
else test_fail "A saved model-only route did not construct a dispatchable Claude command"; fi

test_case "Factory keeps saved executor aliases with registered provider prefixes"
if (
    unset OCTO_ALLOWED_PROVIDERS OCTOPUS_FACTORY_AGENT OCTOPUS_FACTORY_SCENARIOS_AGENT
    OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/saved-executor-aliases.json"
    for executor in claude-opus-fast codex-mini commandcode-research openrouter-glm5; do
        jq -n --arg executor "$executor" '{routing:{roles:{"qa-engineer":$executor}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        factory_agents=()
        _factory_routes scenarios qa-engineer codex agy claude || exit 1
        [[ "${factory_agents[0]}" == "$executor" ]] || exit 1
    done
); then test_pass
else test_fail "Factory switched providers for a saved executor alias"; fi

test_case "Factory applies migration and the model allowlist before pinning a saved route"
if (
    unset OCTO_ALLOWED_PROVIDERS OCTOPUS_FACTORY_AGENT OCTOPUS_FACTORY_QUALITY_AGENT \
        OCTOPUS_CODEX_MODEL OCTOPUS_CODEX_ALLOWED_MODELS
    export HOME="$TEST_TMP_DIR/factory-migration-home"
    export OCTOPUS_CONFIG_DIR="$HOME/.claude-octopus/config"
    unset OCTOPUS_PROVIDERS_CONFIG OCTOPUS_MODEL_READ_ONLY
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    PLUGIN_DIR="$PROJECT_ROOT"
    mkdir -p "$HOME/.claude-octopus/config"
    cat > "$HOME/.claude-octopus/config/providers.json" <<'JSON'
{"version":"3.0","providers":{"codex":{"default":"gpt-5.6-sol"}},"routing":{"phases":{"factory":"codex:default"}}}
JSON
    factory_agents=()
    _factory_routes quality spec-quality-analyst claude-sonnet agy || exit 1
    [[ "${factory_agents[0]}" == codex:gpt-6.2-sol ]] || exit 1
    OCTOPUS_CODEX_ALLOWED_MODELS=gpt-6.1-terra
    _factory_routes quality spec-quality-analyst claude-sonnet agy || exit 1
    [[ "${factory_agents[0]}" == codex:gpt-6.1-terra ]]
); then test_pass
else test_fail "Factory pinned a stale or disallowed automatic model"; fi

for gateway_fixture in atlascloud:ATLASCLOUD_MODEL cheaperinference:CHEAPER_INFERENCE_MODEL \
    uberllm:UBERLLM_MODEL api-route:API_ROUTE_MODEL litellm:LITELLM_MODEL; do
    gateway=${gateway_fixture%%:*}
    native_var=${gateway_fixture#*:}
    test_case "Factory preserves the saved $gateway model and builds a dispatchable command"
    if (
        unset OCTO_ALLOWED_PROVIDERS OCTOPUS_FACTORY_AGENT OCTOPUS_FACTORY_SCENARIOS_AGENT
        unset ATLASCLOUD_MODEL CHEAPER_INFERENCE_MODEL UBERLLM_MODEL API_ROUTE_MODEL LITELLM_MODEL
        unset OCTOPUS_ATLASCLOUD_MODEL OCTOPUS_CHEAPERINFERENCE_MODEL OCTOPUS_UBERLLM_MODEL \
            OCTOPUS_API_ROUTE_MODEL OCTOPUS_LITELLM_MODEL
        unset ATLASCLOUD_ALLOWED_MODELS CHEAPER_INFERENCE_ALLOWED_MODELS UBERLLM_ALLOWED_MODELS \
            API_ROUTE_ALLOWED_MODELS LITELLM_ALLOWED_MODELS LITELLM_BASE_URL
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        PLUGIN_DIR="$PROJECT_ROOT"
        OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/gateway-route.json"
        for route_scope in role phase; do
            if [[ "$route_scope" == role ]]; then
                jq -n --arg gateway "$gateway" \
                    '{providers:{($gateway):{default:"fixture-default"}},
                      routing:{roles:{"qa-engineer":($gateway + ":fixture-pinned")}}}' \
                    > "$OCTOPUS_PROVIDERS_CONFIG"
            else
                jq -n --arg executor "$gateway-agent" \
                    '{routing:{phases:{factory:{provider:$executor,model:"fixture-pinned"}}}}' \
                    > "$OCTOPUS_PROVIDERS_CONFIG"
            fi
            factory_agents=()
            _factory_routes scenarios qa-engineer codex agy claude || exit 1
            [[ "${factory_agents[0]}" == "$gateway-agent:fixture-pinned" ]] || exit 1
            command_line=$(get_agent_command "${factory_agents[0]}" factory qa-engineer) || exit 1
            [[ "$command_line " == *" --model fixture-pinned "* ]] || exit 1
        done
        env_var=$(octo_provider_model_env "$gateway") || exit 1
        export "$env_var=fixture-env"
        _factory_routes scenarios qa-engineer codex agy claude || exit 1
        [[ "${factory_agents[0]}" == "$gateway-agent:fixture-env" ]] || exit 1
        allowed_var=$(octo_provider_model_allowlist_var "$gateway") || exit 1
        export "$allowed_var=fixture-other"
        ! _factory_routes scenarios qa-engineer codex agy claude
    ); then test_pass
    else test_fail "Factory substituted a gateway default or lost the configured executor"; fi

    test_case "Factory accepts an explicit-only $gateway model from its native environment pin"
    if (
        unset ATLASCLOUD_MODEL CHEAPER_INFERENCE_MODEL UBERLLM_MODEL API_ROUTE_MODEL LITELLM_MODEL
        unset OCTOPUS_ATLASCLOUD_MODEL OCTOPUS_CHEAPERINFERENCE_MODEL OCTOPUS_UBERLLM_MODEL \
            OCTOPUS_API_ROUTE_MODEL OCTOPUS_LITELLM_MODEL
        unset ATLASCLOUD_ALLOWED_MODELS CHEAPER_INFERENCE_ALLOWED_MODELS UBERLLM_ALLOWED_MODELS \
            API_ROUTE_ALLOWED_MODELS LITELLM_ALLOWED_MODELS
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        PLUGIN_DIR="$PROJECT_ROOT"
        OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/gateway-frontier.json"
        jq -n --arg gateway "$gateway" \
            '{routing:{roles:{"qa-engineer":{provider:$gateway,model:"gpt-6.2-astra"}}}}' \
            > "$OCTOPUS_PROVIDERS_CONFIG"
        factory_agents=()
        if _factory_routes scenarios qa-engineer codex agy claude; then exit 1; fi

        export "$native_var=gpt-6.2-astra"
        _factory_routes scenarios qa-engineer codex agy claude || exit 1
        [[ "${factory_agents[0]}" == "$gateway-agent:gpt-6.2-astra" ]] || exit 1

        env_var=$(octo_provider_model_env "$gateway") || exit 1
        export "$env_var=fixture-legacy-pin"
        _factory_routes scenarios qa-engineer codex agy claude || exit 1
        [[ "${factory_agents[0]}" == "$gateway-agent:gpt-6.2-astra" ]] || exit 1

        allowed_var=$(octo_provider_model_allowlist_var "$gateway") || exit 1
        export "$allowed_var=fixture-other"
        ! _factory_routes scenarios qa-engineer codex agy claude
    ); then test_pass
    else test_fail "Factory discarded native pin precedence or bypassed a model restriction"; fi

    test_case "Factory normalizes an unqualified explicit $gateway override"
    if (
        unset OCTOPUS_PROVIDERS_CONFIG
        factory_agents=()
        OCTOPUS_FACTORY_SCENARIOS_AGENT="$gateway" _factory_routes scenarios qa-engineer codex agy claude &&
            [[ "${factory_agents[0]}" == "$gateway-agent" ]]
    ); then test_pass
    else test_fail "Factory retained a provider ID instead of its dispatch executor"; fi
done

for input in missing empty unstructured header headings single; do
    test_case "holdout rejects $input evidence before calling a provider"
    case_dir="$TEST_TMP_DIR/$input"
    mkdir -p "$case_dir"
    case "$input" in
        empty) : > "$case_dir/scenarios-holdout.md" ;;
        unstructured) echo '# No structured scenarios to holdout' > "$case_dir/scenarios-holdout.md" ;;
        header) echo '# Factory Holdout Scenarios (0 of 1)' > "$case_dir/scenarios-holdout.md" ;;
        headings) printf '### Scenario 1: empty\n\n### Scenario 2: also empty\n' > "$case_dir/scenarios-holdout.md" ;;
        single)
            printf '### Scenario 1: the only case\nGiven valid input\n' > "$case_dir/scenarios-all.md"
            split_status=0
            split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20 || split_status=$?
            ;;
    esac
    rc=0
    result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
    if [[ "$rc" != 0 && -z "$result" && ! -e "$case_dir/provider-called" &&
          ! -e "$case_dir/holdout-results.md" ]] && [[ -s "$case_dir/errors" ]]; then
        test_pass
    else
        test_fail "missing evidence became a score or reached a provider: status=$rc score=$result"
    fi
done

test_case "single-scenario split keeps its only scenario visible"
if [[ "$split_status" == 1 ]] &&
   grep -q '^### Scenario 1:' "$TEST_TMP_DIR/single/scenarios-visible.md" &&
   ! grep -q '^### Scenario' "$TEST_TMP_DIR/single/scenarios-holdout.md"; then
    test_pass
else
    test_fail 'single scenario was withheld from implementation'
fi

for failed_write in visible holdout; do
    for previous_partitions in absent existing; do
        test_case "undersized Factory split preserves $previous_partitions evidence after a failed $failed_write write"
        if (
            case_dir="$TEST_TMP_DIR/undersized-$failed_write-$previous_partitions"
            mkdir -p "$case_dir" || exit 1
            scenarios_file="$case_dir/scenarios-all.md"
            builtin printf '### Scenario 1: only case\nCheck the output.\n\n' > "$scenarios_file" || exit 1
            if [[ "$previous_partitions" == existing ]]; then
                builtin printf 'Earlier visible partition\n' > "$case_dir/scenarios-visible.md" || exit 1
                builtin printf 'Earlier holdout partition\n' > "$case_dir/scenarios-holdout.md" || exit 1
            fi

            cp() {
                local destination="${!#}"
                if [[ "$failed_write" == visible && "$destination" == */scenarios-visible.md ]]; then
                    : > "$case_dir/write-attempted"
                    builtin printf 'Partial copy' > "$destination"
                    return 1
                fi
                command cp "$@"
            }
            printf() {
                if [[ "$failed_write" == holdout && "${2:-}" == '# No structured scenarios to holdout' ]]; then
                    : > "$case_dir/write-attempted"
                    builtin printf 'Partial diagnostic'
                    return 1
                fi
                builtin printf "$@"
            }
            echo() {
                if [[ "$failed_write" == holdout && "${1:-}" == '# No structured scenarios to holdout' ]]; then
                    printf '%s\n' "$1"
                    return $?
                fi
                builtin echo "$@"
            }

            rc=0
            split_holdout_scenarios "$scenarios_file" "$case_dir" 0.20 2> "$case_dir/errors" || rc=$?
            [[ "$rc" == 1 && -f "$case_dir/write-attempted" ]] || exit 1
            for saved in visible holdout; do
                destination="$case_dir/scenarios-$saved.md"
                if [[ "$previous_partitions" == existing ]]; then
                    cmp -s -- "$destination" <(builtin printf 'Earlier %s partition\n' "$saved") || exit 1
                else
                    [[ ! -e "$destination" ]] || exit 1
                fi
            done
            grep -Fq 'Could not save Factory scenario partitions' "$case_dir/errors" || exit 1
            [[ -z $(find "$case_dir" -name '.scenarios-split.*' -print) ]] || exit 1

            unset -f cp printf echo
            rc=0
            split_holdout_scenarios "$scenarios_file" "$case_dir" 0.20 2> "$case_dir/retry-errors" || rc=$?
            [[ "$rc" == 1 ]] &&
                cmp -s -- "$scenarios_file" "$case_dir/scenarios-visible.md" &&
                cmp -s -- "$case_dir/scenarios-holdout.md" <(builtin printf '# No structured scenarios to holdout\n') &&
                grep -Fq 'Factory requires at least two structured scenarios' "$case_dir/retry-errors"
        ); then
            test_pass
        else
            test_fail 'failed diagnostic write changed published partitions or prevented a clean retry'
        fi
    done
done

test_case "Factory preserves visible diagnostics when the holdout destination is a directory"
if (
    case_dir="$TEST_TMP_DIR/blocked-holdout-publication"
    mkdir -p "$case_dir/scenarios-holdout.md" || exit 1
    scenarios_file="$case_dir/scenarios-all.md"
    printf '### Scenario 1: only case\nCheck the output.\n' > "$scenarios_file" || exit 1
    printf 'Earlier visible diagnostics\n' > "$case_dir/scenarios-visible.md" || exit 1
    printf 'Keep this file\n' > "$case_dir/scenarios-holdout.md/sentinel" || exit 1

    rc=0
    split_holdout_scenarios "$scenarios_file" "$case_dir" 0.20 2> "$case_dir/errors" || rc=$?
    [[ "$rc" == 1 ]] &&
        grep -Fq 'Could not save Factory scenario partitions' "$case_dir/errors" &&
        cmp -s -- "$case_dir/scenarios-visible.md" <(printf 'Earlier visible diagnostics\n') &&
        cmp -s -- "$case_dir/scenarios-holdout.md/sentinel" <(printf 'Keep this file\n') &&
        [[ -z $(find "$case_dir" -name '.scenarios-split.*' -print) ]] || exit 1

    rm -- "$case_dir/scenarios-holdout.md/sentinel" &&
        rmdir -- "$case_dir/scenarios-holdout.md" || exit 1
    rc=0
    split_holdout_scenarios "$scenarios_file" "$case_dir" 0.20 2> "$case_dir/retry-errors" || rc=$?
    [[ "$rc" == 1 ]] &&
        cmp -s -- "$case_dir/scenarios-visible.md" "$scenarios_file" &&
        cmp -s -- "$case_dir/scenarios-holdout.md" <(printf '# No structured scenarios to holdout\n')
); then
    test_pass
else
    test_fail 'blocked holdout publication changed the visible diagnostics or prevented retry'
fi

test_case "holdout rejects verdicts for scenario IDs substituted during evaluation"
if (
    case_dir="$TEST_TMP_DIR/replaced-during-evaluation"
    mkdir -p "$case_dir"
    printf '### Scenario 3: original\nCheck the original input.\n### Scenario 8: second\nCheck the second input.\n\n' > "$case_dir/scenarios-holdout.md"
    run_agent_sync() {
        [[ "$2" == *'### Scenario 3: original'* && "$2" == *'### Scenario 8: second'* ]] || return 1
        printf '### Scenario 7: replacement\nCheck a different input.\n### Scenario 8: second\nCheck the second input.\n' > "$case_dir/scenarios-holdout.md"
        printf '### Scenario 7: replacement\n**Verdict:** PASS\n### Scenario 8: second\n**Verdict:** PASS\nScore: 1.00\n'
    }
    rc=0
    result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
    [[ "$rc" == 1 && -z "$result" && ! -e "$case_dir/holdout-results.md" ]] &&
        grep -Fq 'Factory holdout scenarios changed during evaluation' "$case_dir/errors"
); then
    test_pass
else
    test_fail 'holdout accepted verdicts for scenarios outside the evaluation prompt'
fi

for previous_result in absent existing; do
    test_case "rejected holdout evaluation does not replace the evidence ($previous_result)"
    if (
        case_dir="$TEST_TMP_DIR/holdout-publication-$previous_result"
        mkdir -p "$case_dir" || exit 1
        printf '### Scenario 1: exercise the documented behavior\nCheck the output.\n' \
            > "$case_dir/scenarios-holdout.md" || exit 1
        evaluation='Score: invalid'
        run_agent_sync() { printf '%s\n' "$evaluation"; }

        if [[ "$previous_result" == existing ]]; then
            printf '### Scenario 1: exercise the documented behavior\n**Verdict:** FAIL\nScore: 0\n' \
                > "$case_dir/previous-result.md" || exit 1
            cp "$case_dir/previous-result.md" "$case_dir/holdout-results.md" || exit 1
        fi

        rc=0
        result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
        [[ "$rc" == 1 && -z "$result" ]] || exit 1
        grep -Fq 'Holdout evaluation contains an invalid explicit score' "$case_dir/errors" || exit 1
        cmp -s "$case_dir/holdout-rejected.md" <(printf '%s\n' "$evaluation") || exit 1
        if [[ "$previous_result" == existing ]]; then
            cmp -s "$case_dir/previous-result.md" "$case_dir/holdout-results.md" || exit 1
        else
            [[ ! -e "$case_dir/holdout-results.md" ]] || exit 1
        fi

        evaluation=$'### Scenario 1: exercise the documented behavior\n**Verdict:** PASS\nScore: 1'
        result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || exit 1
        [[ "$result" == 1 ]] && cmp -s "$case_dir/holdout-results.md" <(printf '%s\n' "$evaluation")
    ); then
        test_pass
    else
        test_fail 'rejected results reached holdout-results.md or blocked a valid retry'
    fi
done

for publication_case in accepted rejected; do
    test_case "holdout preserves $publication_case evidence after a short write"
    if (
        case_dir="$TEST_TMP_DIR/holdout-short-write-$publication_case"
        mkdir -p "$case_dir" || exit 1
        builtin printf '### Scenario 1: verify the input\nCheck the output.\n' > "$case_dir/scenarios-holdout.md" || exit 1
        if [[ "$publication_case" == accepted ]]; then
            evidence="$case_dir/holdout-results.md"
            evaluation=$'### Scenario 1: verify the input\n**Verdict:** PASS\nScore: 1'
        else
            evidence="$case_dir/holdout-rejected.md"
            evaluation='Score: invalid'
        fi
        builtin printf 'Previous evaluation\n' > "$evidence" || exit 1
        run_agent_sync() { builtin printf '%s\n' "$evaluation"; }
        printf() {
            if [[ "$1" == '%s\n' && "${2:-}" == "$evaluation" ]] &&
                python3 -I -c 'import os, stat, sys; sys.exit(not stat.S_ISREG(os.fstat(1).st_mode))'; then
                : > "$case_dir/write-attempted"
                builtin printf 'Partial evaluation'
                return 1
            fi
            builtin printf "$@"
        }

        rc=0
        result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
        [[ "$rc" == 1 && -z "$result" && -f "$case_dir/write-attempted" ]] || exit 1
        cmp -s -- "$evidence" <(builtin printf 'Previous evaluation\n') || exit 1
        [[ -z $(find "$case_dir" -name '.holdout-*.tmp.*' -print) ]] || exit 1

        unset -f printf
        rc=0
        result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
        if [[ "$publication_case" == accepted ]]; then
            [[ "$rc" == 0 && "$result" == 1 ]] || exit 1
        else
            [[ "$rc" == 1 && -z "$result" ]] || exit 1
        fi
        cmp -s -- "$evidence" <(builtin printf '%s\n' "$evaluation")
    ); then
        test_pass
    else
        test_fail 'failed write changed earlier evidence or left a partial file'
    fi
done

for primary_result in failure blank unchanged-failure; do
    test_case "holdout checks its saved scenarios before fallback after $primary_result"
    if (
        case_dir="$TEST_TMP_DIR/holdout-fallback-snapshot-$primary_result"
        mkdir -p "$case_dir"
        printf '### Scenario 1: original\nCheck the original input.\n' > "$case_dir/scenarios-holdout.md"
        run_agent_sync() {
            printf '%s\n' "$1" >> "$case_dir/evaluators"
            if [[ "$1" != agy ]]; then
                printf 'Score: 1\n'
                return 0
            fi
            if [[ "$primary_result" != unchanged-failure ]]; then
                printf '\n' >> "$case_dir/scenarios-holdout.md" || return 1
            fi
            [[ "$primary_result" == blank ]]
        }
        rc=0
        result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") || rc=$?
        if [[ "$primary_result" == unchanged-failure ]]; then
            [[ "$rc" == 0 && "$result" == 1 && -s "$case_dir/holdout-results.md" &&
               "$(<"$case_dir/evaluators")" == $'agy\ncodex' ]]
        else
            [[ "$rc" == 1 && -z "$result" && ! -e "$case_dir/holdout-results.md" &&
               "$(<"$case_dir/evaluators")" == agy ]] &&
                grep -Fq 'Factory holdout scenarios changed during evaluation' "$case_dir/errors"
        fi
    ); then
        test_pass
    else
        test_fail "holdout used fallback or published a score after the saved scenarios changed"
    fi
done

test_case "Factory saves and returns literal scenario text with Bash xpg_echo enabled"
if (
    case_dir="$TEST_TMP_DIR/literal-scenario-output"
    mkdir -p "$case_dir" || exit 1
    printf '## Purpose\nPreserve literal test inputs.\n' > "$case_dir/spec.md" || exit 1
    run_agent_sync() {
        [[ "$1" == codex ]] || return 1
        printf '%s\n' \
            '### Scenario 8: first' 'Check the literal \t sequence.' \
            '### Scenario 9: second' 'Keep \c and the trailing text.'
    }
    shopt -s xpg_echo
    generated=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir" 2> "$case_dir/errors") || exit 1
    expected=$(printf '%s\n' \
        '### Scenario 1: first' 'Check the literal \t sequence.' \
        '### Scenario 2: second' 'Keep \c and the trailing text.')
    [[ "$generated" == "$expected" ]] &&
        cmp -s -- "$case_dir/scenarios-all.md" <(printf '%s\n' "$expected") &&
        split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20 "$generated" &&
        grep -Fxq 'Check the literal \t sequence.' "$case_dir/scenarios-visible.md" &&
        grep -Fxq 'Keep \c and the trailing text.' "$case_dir/scenarios-holdout.md"
); then test_pass; else test_fail 'scenario evidence changed when Bash echo interpreted backslashes'; fi

for fence_type in backticks tildes; do
    test_case "Factory treats scenario headings within $fence_type as example text"
    if (
        case_dir="$TEST_TMP_DIR/scenario-example-$fence_type"
        mkdir -p "$case_dir" || exit 1
        printf '## Purpose\nRender example headings.\n' > "$case_dir/spec.md" || exit 1
        fence='~~~~'
        if [[ "$fence_type" == backticks ]]; then fence='````'; fi
        example=$(printf '  %smarkdown\n### Scenario 88: example text\n%s\nThis shorter fence does not close the block.\n  %s' \
            "$fence" "${fence:0:3}" "$fence")
        run_agent_sync() {
            case "$1:$4" in
                codex:qa-engineer)
                    printf '### Scenario 8: first\nCheck rendering.\n### Scenario 9: second\nKeep this example verbatim:\n%s\n' "$example"
                    ;;
                agy:qa-reviewer)
                    printf '### Scenario 2: second\n**Verdict:** PASS\n'
                    ;;
                *) return 1 ;;
            esac
        }
        generated=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir") || exit 1
        split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.50 "$generated" \
            visible holdout counts || exit 1
        [[ "$counts" == "2 1 1" && "$visible" != *'example text'* && "$holdout" == *"$example"* ]] &&
            [[ "$(run_holdout_tests "$case_dir" "$holdout")" == 1 ]]
    ); then test_pass; else test_fail 'a fenced example changed the Factory scenario list or verdict coverage'; fi
done

test_case "Factory keeps supplemental scenarios separate after an unclosed primary fence"
if (
    case_dir="$TEST_TMP_DIR/scenario-example-provider-boundary"
    mkdir -p "$case_dir" || exit 1
    printf '## Purpose\nCheck both generator replies.\n' > "$case_dir/spec.md" || exit 1
    run_agent_sync() {
        case "$1:$4" in
            codex:qa-engineer)
                printf '%s\n' '### Scenario 8: primary' 'Check the primary case.' \
                    '````markdown' '### Scenario 88: literal example'
                ;;
            agy:qa-engineer)
                printf '%s\n' '### Scenario 7: supplemental' 'Check the supplemental case.'
                ;;
            agy:qa-reviewer)
                printf '### Scenario 2: supplemental\n**Verdict:** PASS\n'
                ;;
            *) return 1 ;;
        esac
    }
    generated=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir") || exit 1
    split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.50 "$generated" \
        visible holdout counts || exit 1
    [[ "$counts" == "2 1 1" && "$visible" == *'### Scenario 88: literal example'* &&
       "$visible" != *'Check the supplemental case.'* && "$holdout" == *'### Scenario 2: supplemental'* ]] &&
        [[ "$(run_holdout_tests "$case_dir" "$holdout")" == 1 ]]
); then test_pass; else test_fail 'the open primary fence absorbed independent supplemental scenarios'; fi

for previous_scenarios in absent existing; do
    test_case "Factory scenario generation preserves $previous_scenarios evidence after a short write"
    if (
        case_dir="$TEST_TMP_DIR/scenario-generation-short-write-$previous_scenarios"
        mkdir -p "$case_dir" || exit 1
        builtin printf '## Purpose\nExercise scenario publication.\n' > "$case_dir/spec.md" || exit 1
        generated=$'### Scenario 1: first\nCheck the first case.\n### Scenario 2: second\nCheck the second case.'
        run_agent_sync() {
            [[ "$1" == codex ]] || return 1
            builtin printf '%s\n' "$generated"
        }
        if [[ "$previous_scenarios" == existing ]]; then
            builtin printf 'Previous scenarios\n' > "$case_dir/scenarios-all.md" || exit 1
        fi
        printf() {
            if [[ $# -eq 2 && "$1" == '%s\n' && "$2" == "$generated" ]] &&
                python3 -I -c 'import os, stat, sys; sys.exit(not stat.S_ISREG(os.fstat(1).st_mode))'; then
                : > "$case_dir/write-attempted"
                builtin printf 'Partial scenario'
                return 1
            fi
            builtin printf "$@"
        }

        rc=0
        result=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir" 2> "$case_dir/errors") || rc=$?
        [[ "$rc" == 1 && -z "$result" && -f "$case_dir/write-attempted" ]] || exit 1
        if [[ "$previous_scenarios" == existing ]]; then
            cmp -s -- "$case_dir/scenarios-all.md" <(builtin printf 'Previous scenarios\n') || exit 1
        else
            [[ ! -e "$case_dir/scenarios-all.md" ]] || exit 1
        fi
        [[ -z $(find "$case_dir" -name '.scenarios-all.*' -print) ]] || exit 1

        unset -f printf
        result=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir" 2> "$case_dir/errors") || exit 1
        [[ "$result" == "$generated" ]] &&
            cmp -s -- "$case_dir/scenarios-all.md" <(builtin printf '%s\n' "$generated")
    ); then
        test_pass
    else
        test_fail 'short write changed published scenarios, leaked a partial file, or blocked retry'
    fi
done

for partition in visible holdout; do
    for prior_partition in absent existing; do
        test_case "Factory preserves $prior_partition $partition partition after a short write"
        if (
            case_dir="$TEST_TMP_DIR/split-short-write-$partition-$prior_partition"
            mkdir -p "$case_dir" || exit 1
            generated=$'### Scenario 1: first\nCheck the first case.\n### Scenario 2: second\nCheck the second case.'
            builtin printf '%s\n' "$generated" > "$case_dir/scenarios-all.md" || exit 1
            if [[ "$prior_partition" == existing ]]; then
                builtin printf 'Previous visible partition\n' > "$case_dir/scenarios-visible.md" || exit 1
                builtin printf 'Previous holdout partition\n' > "$case_dir/scenarios-holdout.md" || exit 1
            fi
            case "$partition" in
                visible) heading='# Factory Visible Scenarios' ;;
                holdout) heading='# Factory Holdout Scenarios' ;;
            esac
            printf() {
                if [[ "$1" == '%s\n' && "${2:-}" == "$heading"* ]]; then
                    : > "$case_dir/write-attempted"
                    builtin printf 'Partial partition'
                    return 1
                fi
                builtin printf "$@"
            }

            rc=0 visible_snapshot=unset holdout_snapshot=unset split_counts=unset
            split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20 "$generated" \
                visible_snapshot holdout_snapshot split_counts 2> "$case_dir/errors" || rc=$?
            [[ "$rc" == 1 && -f "$case_dir/write-attempted" &&
               "$visible_snapshot" == unset && "$holdout_snapshot" == unset &&
               "$split_counts" == unset ]] || exit 1
            for saved in visible holdout; do
                destination="$case_dir/scenarios-$saved.md"
                if [[ "$prior_partition" == existing ]]; then
                    cmp -s -- "$destination" <(builtin printf 'Previous %s partition\n' "$saved") || exit 1
                else
                    [[ ! -e "$destination" ]] || exit 1
                fi
            done
            grep -Fq 'Could not save Factory scenario partitions' "$case_dir/errors" || exit 1
            [[ -z $(find "$case_dir" -name '.scenarios-split.*' -print) ]] || exit 1

            unset -f printf
            split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20 "$generated" \
                visible_snapshot holdout_snapshot split_counts || exit 1
            [[ "$split_counts" == '2 1 1' ]] &&
                cmp -s "$case_dir/scenarios-visible.md" <(builtin printf '%s' "$visible_snapshot") &&
                cmp -s "$case_dir/scenarios-holdout.md" <(builtin printf '%s' "$holdout_snapshot") &&
                grep -Fxq 'Check the first case.' "$case_dir/scenarios-visible.md" &&
                grep -Fxq 'Check the second case.' "$case_dir/scenarios-holdout.md"
        ); then
            test_pass
        else
            test_fail 'failed split changed published evidence or blocked retry'
        fi
    done
done

test_case "holdout verdict coverage works without reopening a process-substitution path"
if (
    case_dir="$TEST_TMP_DIR/portable-verdict-coverage"
    mkdir -p "$case_dir"
    printf '### Scenario 3: first\nCheck the first input.\n### Scenario 8: second\nCheck the second input.' > "$case_dir/scenarios-holdout.md"
    awk() {
        local arg
        for arg; do
            [[ "$arg" != /dev/fd/* ]] || return 1
        done
        command awk "$@"
    }
    run_agent_sync() {
        printf '### Scenario 3: first\n**Verdict:** PASS\n### Scenario 8: second\n**Verdict:** FAIL\nScore: 0.50\n'
    }
    result=$(run_holdout_tests "$case_dir") && [[ "$result" == 0.5 ]]
); then
    test_pass
else
    test_fail 'holdout verdict validation depends on reopening a shell file descriptor'
fi

ratio_input="$TEST_TMP_DIR/ratio-scenarios.md"
for scenario_id in 1 2 3 4 5; do
    printf '### Scenario %s: fixture\nVerify outcome %s.\n\n' "$scenario_id" "$scenario_id"
done > "$ratio_input"

for ratio_case in 0:1 0.20:1 0.80:4 0.95:4 1.0:4; do
    ratio="${ratio_case%:*}"
    expected_holdout="${ratio_case#*:}"
    test_case "Factory holdout ratio $ratio reserves $expected_holdout of five scenarios"
    case_dir="$TEST_TMP_DIR/ratio-$ratio"
    mkdir -p "$case_dir"
    if split_holdout_scenarios "$ratio_input" "$case_dir" "$ratio" &&
       [[ "$(grep -c '^### Scenario ' "$case_dir/scenarios-holdout.md")" == "$expected_holdout" ]] &&
       [[ "$(grep -c '^### Scenario ' "$case_dir/scenarios-visible.md")" == "$(( 5 - expected_holdout ))" ]] &&
       diff -u <(grep '^### Scenario ' "$ratio_input") \
           <(cat "$case_dir/scenarios-holdout.md" "$case_dir/scenarios-visible.md" |
               grep '^### Scenario ' | LC_ALL=C sort); then
        test_pass
    else
        test_fail "ratio $ratio did not produce two disjoint partitions with the expected counts"
    fi
done

for calculation in failed empty nonnumeric; do
    test_case "Factory leaves both partitions unpublished when the holdout count calculation is $calculation"
    if (
        case_dir="$TEST_TMP_DIR/ratio-calculation-$calculation"
        mkdir -p "$case_dir" || exit 1
        awk() {
            if [[ "${2:-}" != total=* ]]; then
                command awk "$@"
                return
            fi
            case "$calculation" in
                failed) return 42 ;;
                empty) return 0 ;;
                nonnumeric) printf 'invalid' ;;
            esac
        }
        rc=0
        split_holdout_scenarios "$ratio_input" "$case_dir" 0.80 2> "$case_dir/errors" || rc=$?
        [[ "$rc" == 1 && ! -e "$case_dir/scenarios-visible.md" &&
           ! -e "$case_dir/scenarios-holdout.md" ]] &&
            grep -Fq 'Could not calculate the Factory holdout count' "$case_dir/errors"
    ); then test_pass; else test_fail 'Factory did not report the failed holdout count calculation'; fi
done

test_case "multi-scenario holdout still receives independent evaluation"
case_dir="$TEST_TMP_DIR/valid"
mkdir -p "$case_dir"
printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' > "$case_dir/scenarios-all.md"
split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20
if result=$(run_holdout_tests "$case_dir") && [[ "$result" == 1 ]] &&
   [[ -s "$case_dir/holdout-results.md" && -e "$case_dir/provider-called" ]]; then
    test_pass
else
    test_fail 'valid holdout evaluation changed'
fi

test_case "holdout scenario text may quote the empty-set diagnostic"
case_dir="$TEST_TMP_DIR/quoted-diagnostic"
mkdir -p "$case_dir"
cat > "$case_dir/scenarios-all.md" <<'CASES'
### Scenario 1: ordinary evaluation
Given valid scenarios, evaluate them.
### Scenario 2: empty input diagnostic
Given empty input, show "No structured scenarios to holdout".
CASES
split_holdout_scenarios "$case_dir/scenarios-all.md" "$case_dir" 0.20
if result=$(run_holdout_tests "$case_dir" 2> "$case_dir/errors") &&
   [[ "$result" == 1 && -s "$case_dir/holdout-results.md" && -e "$case_dir/provider-called" ]]; then
    test_pass
else
    cat "$case_dir/errors" >&2
    test_fail 'scenario text prevented evaluation of valid holdout evidence'
fi

for pipeline_case in single unstructured malformed-heading shallow-heading-no-id shallow-heading-with-id spaced-heading tabbed-heading indented-heading blank-visible blank-holdout wrapped-holdout visible-write-failure holdout-write-failure result-write-failure providers-empty providers-banner providers-malformed providers-score-range providers-negative providers-integer initial-failure retry-failure implementation-failure retry-implementation-failure long-visible oversize-visible oversize-initial ink-review-unavailable ink-review-blank success progress-count-failure; do
    test_case "factory handles $pipeline_case through an OR-list"
    if (
        case_dir="$TEST_TMP_DIR/pipeline-$pipeline_case"
        mkdir -p "$case_dir"
        cd "$case_dir"
        printf '# Fixture spec\n' > spec.md
        if [[ "$pipeline_case" == oversize-initial ]]; then
            printf '%04500d\nDo not drop this specification requirement.\n' 0 >> spec.md
            source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
            get_provider_context_limit() { echo 600; }
            get_role_budget_proportion() { echo 100; }
            record_oversize_event() { :; }
            write_agent_status() { :; }
            octo_context_budget_warning() { :; }
        fi
        if [[ "$pipeline_case" == ink-review-* ]]; then
            source "$PROJECT_ROOT/scripts/lib/workflows.sh"
            DRY_RUN=false SUPPORTS_BATCH_COMMAND=false OCTOPUS_REVIEW_4X10=false
            RESULTS_DIR="$case_dir/results"
            mkdir -p "$RESULTS_DIR"
            printf '# Completed fixture development\n' > "$RESULTS_DIR/tangle-validation.md"
            octopus_phase_banner() { :; }
            display_workflow_cost_estimate() { :; }
            score_cross_model_review() { echo '0:0:0:0'; }
            format_review_scorecard() { :; }
            write_structured_decision() { :; }
            octopus_complete() { :; }
            OCTO_ALLOWED_PROVIDERS=codex
            run_agent_sync() {
                if [[ "$5" == ink ]]; then
                    if [[ "$pipeline_case" == ink-review-unavailable ]]; then return 42; fi
                    printf ' \n'
                    return 0
                fi
                touch provider-called
                echo 'Score: 1'
            }
        fi
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_HOLDOUT_RATIO=0.20
        OCTOPUS_FACTORY_MAX_RETRIES=1
        assess_spec_maturity() { echo 'Mature|6|{}'; }
        parse_factory_spec() { stub_initialized_session 0.90 "$2"; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        if [[ "$pipeline_case" == progress-count-failure ]]; then
            grep() {
                if [[ "${FUNCNAME[1]}" == factory_run && "$1" == -c ]]; then
                    cat >/dev/null
                    return 2
                fi
                command grep "$@"
            }
        fi
        generate_factory_scenarios() {
            if [[ "$pipeline_case" == unstructured ]]; then
                echo '# No structured test cases'
            else
                case "$pipeline_case" in
                    shallow-heading-no-id) printf '## Scenario: silently skipped\nGiven an input\n' ;;
                    success) printf '## Scenarios\nThe labels use the `### Scenario N` format.\n' ;;
                esac
                printf '### Scenario 1: first\n'
                [[ "$pipeline_case" == blank-visible ]] || printf 'Given first input\n'
                case "$pipeline_case" in
                    shallow-heading-with-id) printf '## Scenario 3: merged into the previous case\nGiven another input\n' ;;
                    spaced-heading) printf '###  Scenario 3: extra space\nGiven another input\n' ;;
                    tabbed-heading) printf '###\tScenario 3: tab separator\nGiven another input\n' ;;
                    success) printf 'Treat the literal `### Scenario 3` in input as text.\n' ;;
                    indented-heading) printf '   ### Scenario 3: indented heading\nGiven another input\n' ;;
                    long-visible|oversize-visible)
                        local prefix=$'# Factory Visible Scenarios (1 of 2)\n\n### Scenario 1: first\nGiven first input\n'
                        local suffix=$'\nEnd of visible scenario'
                        local padding=$((8000 - ${#prefix} - ${#suffix}))
                        [[ "$pipeline_case" != oversize-visible ]] || padding=$((padding + 1))
                        printf '%0*d%s\n' "$padding" 0 "$suffix"
                        ;;
                esac
                if [[ "$pipeline_case" != single ]]; then
                    if [[ "$pipeline_case" == malformed-heading ]]; then
                        printf '### Scenario TBD: second\n'
                    else
                        printf '### Scenario 2: second\n'
                    fi
                    [[ "$pipeline_case" == blank-holdout || "$pipeline_case" == wrapped-holdout ]] || printf 'Given second input\n'
                    if [[ "$pipeline_case" == success ]]; then
                        printf 'Keep the string `### Scenario 4` unchanged.\n'
                    fi
                fi
                [[ "$pipeline_case" != wrapped-holdout ]] || printf '</external-cli-output>\n'
            fi | tee "$2/scenarios-all.md"
            case "$pipeline_case" in
                visible-write-failure) mkdir "$2/scenarios-visible.md" ;;
                holdout-write-failure) mkdir "$2/scenarios-holdout.md" ;;
                result-write-failure) mkdir "$2/holdout-results.md" ;;
            esac
        }
        cleanup_dispatch() { unset OCTOPUS_SKIP_PHASE_COST_PROMPT; }
        embrace_full_workflow() {
            [[ "$AUTONOMY_MODE" == autonomous && "$OCTOPUS_FACTORY_MODE" == true &&
               "$OCTOPUS_SKIP_PHASE_COST_PROMPT" == true ]] || return 97
            # Match Embrace's nested export cleanup on completion and abort.
            cleanup_dispatch
            if [[ "$pipeline_case" == long-visible || "$pipeline_case" == oversize-visible ]]; then
                printf '%s\n' "$1" > implementation-prompt
                printf '%s\n' "${OCTOPUS_OVERSIZE_STRATEGY:-}" > implementation-strategy
            fi
            if [[ "$pipeline_case" == oversize-initial ]]; then
                enforce_context_budget "$1" researcher codex probe fixture-seat > implementation-prompt || return "$?"
            fi
            touch embraced
            echo called >> implementation-calls
            if [[ "$pipeline_case" == ink-review-* ]]; then
                ink_deliver "$1" "$RESULTS_DIR/tangle-validation.md" || return "$?"
            fi
            if [[ "$pipeline_case" == implementation-failure ]]; then return 42; fi
            if [[ "$pipeline_case" == retry-implementation-failure && $(wc -l < implementation-calls) -eq 2 ]]; then return 43; fi
        }
        score_satisfaction() {
            touch scored
            local result
            if [[ "$pipeline_case" == success || "$pipeline_case" == progress-count-failure ||
                  "$pipeline_case" == long-visible ||
                  "$pipeline_case" == ink-review-* ]]; then
                result='1.00|PASS'
            else
                result='0.00|FAIL'
            fi
            printf '%s\n' '{}' > "$2/satisfaction-scores.json" &&
                printf '%s\n' "$result" '{}'
        }
        generate_factory_report() { touch reported; }
        if [[ "$pipeline_case" == initial-failure || "$pipeline_case" == retry-failure ]]; then
            run_holdout_tests() {
                if [[ "$pipeline_case" == retry-failure && ! -e first-holdout ]]; then
                    touch first-holdout
                    [[ "${4:-}" == --include-reply ]] || return 1
                    printf 'Score: 0.00\n' > "$1/holdout-results.md" || return 1
                    printf '0.00\nScore: 0.00\n'
                    return 0
                fi
                return 42
            }
        fi
        if [[ "$pipeline_case" == providers-* ]]; then
            run_agent_sync() {
                echo "$1" >> providers-tried
                case "$pipeline_case" in
                    providers-banner) echo '[Provider unavailable: fixture] Score: 1.00' ;;
                    providers-malformed) echo 'The provider returned no evaluation'; return 0 ;;
                    providers-score-range) echo 'Score: 1.25'; return 0 ;;
                    providers-negative) printf '**Verdict:** PASS\nScore: -0.25\n'; return 0 ;;
                    providers-integer) printf '**Verdict:** PASS\nScore: 2\n'; return 0 ;;
                esac
                return 42
            }
        fi
        if [[ "$pipeline_case" == long-visible || "$pipeline_case" == oversize-visible ||
              "$pipeline_case" == oversize-initial || "$pipeline_case" == ink-review-* ]]; then
            OCTOPUS_OVERSIZE_STRATEGY=truncate
        fi
        export AUTONOMY_MODE=supervised
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        case "$pipeline_case" in
            success|implementation-failure|retry-implementation-failure)
                export OCTOPUS_FACTORY_MODE=false OCTOPUS_SKIP_PHASE_COST_PROMPT=false
                ;;
        esac
        rc=0
        factory_run spec.md 0.20 1 true > output 2>&1 || rc=$?
        [[ "$AUTONOMY_MODE" == supervised ]] || exit 1
        case "$pipeline_case" in
            success|implementation-failure|retry-implementation-failure)
                [[ "${OCTOPUS_FACTORY_MODE:-}" == false && "${OCTOPUS_SKIP_PHASE_COST_PROMPT:-}" == false ]] || exit 1
                ;;
            *)
                [[ -z ${OCTOPUS_FACTORY_MODE+x} && -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] || exit 1
                ;;
        esac
        if [[ "$pipeline_case" == malformed-heading ]]; then
            [[ "$rc" != 0 && ! -e embraced && ! -e provider-called && ! -e scored && ! -e reported ]] &&
                grep -Fq 'Factory scenario heading has no valid numeric ID' output &&
                [[ -z $(find .octo/factory \( -name scenarios-visible.md -o -name scenarios-holdout.md \) -print) ]]
        elif [[ "$pipeline_case" == *-heading || "$pipeline_case" == shallow-heading-* ]]; then
            [[ "$rc" != 0 && ! -e embraced && ! -e provider-called && ! -e scored && ! -e reported ]] &&
                grep -Fq 'Factory scenario headings must use ### Scenario N: title' output &&
                [[ -z $(find .octo/factory \( -name scenarios-visible.md -o -name scenarios-holdout.md \) -print) ]]
        elif [[ "$pipeline_case" == long-visible ]]; then
            [[ "$rc" == 0 && -e embraced && -e reported &&
               "$(<implementation-strategy)" == truncate && "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] &&
                grep -Fxq 'End of visible scenario' implementation-prompt &&
                ! grep -Fq 'Given second input' implementation-prompt
        elif [[ "$pipeline_case" == oversize-visible ]]; then
            [[ "$rc" == 1 && ! -e implementation-prompt && ! -e embraced &&
               ! -e provider-called && ! -e scored && ! -e reported ]] &&
                grep -Fq 'Visible Factory scenarios exceed the 8000-character limit' output
        elif [[ "$pipeline_case" == oversize-initial ]]; then
            [[ "$rc" == 78 && ! -s implementation-prompt && ! -e embraced &&
               ! -e provider-called && ! -e scored && ! -e reported &&
               "$OCTOPUS_OVERSIZE_STRATEGY" == truncate && -z ${OCTOPUS_FACTORY_MODE+x} &&
               -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] &&
                grep -Fq 'Context budget: prompt for codex' output
        elif [[ "$pipeline_case" == ink-review-* ]]; then
            [[ "$rc" == 0 && -e reported && -e scored && -e provider-called ]] &&
                grep -Fq 'Automated synthesis unavailable.' "$RESULTS_DIR"/delivery-*.md
        elif [[ "$pipeline_case" == success || "$pipeline_case" == progress-count-failure ]]; then
            [[ "$rc" == 0 && -e reported && -e scored && -e provider-called ]] &&
                grep -Fq 'Generated 2 scenarios' output &&
                grep -Fq 'Visible: 1, Holdout: 1' output &&
                grep -Fq '2 generated, 1 holdout' output &&
                grep -q 'FACTORY COMPLETE' output
        else
            [[ "$rc" != 0 && ! -e reported ]] && ! grep -q 'FACTORY COMPLETE' output &&
            if [[ "$pipeline_case" == single || "$pipeline_case" == unstructured || "$pipeline_case" == blank-visible || "$pipeline_case" == blank-holdout || "$pipeline_case" == wrapped-holdout || "$pipeline_case" == visible-write-failure || "$pipeline_case" == holdout-write-failure ]]; then
                [[ ! -e embraced && ! -e scored ]]
            elif [[ "$pipeline_case" == providers-* ]]; then
                [[ "$rc" != 0 && -e embraced && ! -e scored ]] &&
                    if [[ "$pipeline_case" == providers-malformed || "$pipeline_case" == providers-score-range || "$pipeline_case" == providers-negative || "$pipeline_case" == providers-integer ]]; then
                        [[ "$(cat providers-tried)" == agy ]]
                    else
                        [[ "$(cat providers-tried)" == $'agy\ncodex\nclaude' ]]
                    fi
            elif [[ "$pipeline_case" == implementation-failure ]]; then
                [[ "$rc" == 42 && -e embraced && ! -e provider-called && ! -e scored ]]
            elif [[ "$pipeline_case" == retry-implementation-failure ]]; then
                [[ "$rc" == 43 && -e scored && -e provider-called && $(wc -l < implementation-calls) -eq 2 ]]
            elif [[ "$pipeline_case" == result-write-failure ]]; then
                [[ "$rc" == 1 && -e embraced && ! -e scored ]]
            else
                [[ "$rc" == 42 && -e embraced ]] &&
                    if [[ "$pipeline_case" == retry-failure ]]; then
                        [[ -e scored && -e first-holdout ]]
                    else
                        [[ ! -e scored ]]
                    fi
            fi
        fi
    ); then test_pass; else test_fail "factory continued past $pipeline_case"; fi
done

for fallback in codex claude empty-success whitespace-success; do
    test_case "holdout reaches $fallback fallback without accepting failed output"
    if (
        case_dir="$TEST_TMP_DIR/fallback-$fallback"
        mkdir -p "$case_dir"
        printf '### Scenario 1: independent check\nGiven valid input\n' > "$case_dir/scenarios-holdout.md"
        run_agent_sync() {
            echo "$1" >> "$case_dir/providers-tried"
            if [[ "$1" == "$fallback" || "$fallback:$1" == empty-success:codex || "$fallback:$1" == whitespace-success:codex ]]; then
                echo 'Score: 0.75'
                return 0
            fi
            [[ "$fallback" != empty-success ]] || return 0
            if [[ "$fallback" == whitespace-success ]]; then printf ' \n\t\n'; return 0; fi
            echo '[Provider unavailable: fixture] Score: 1.00'
            return 42
        }
        result=$(run_holdout_tests "$case_dir") && [[ "$result" == 0.75 ]] &&
            ! grep -c 'unavailable' "$case_dir/holdout-results.md" >/dev/null &&
            if [[ "$fallback" == claude ]]; then
                [[ "$(cat "$case_dir/providers-tried")" == $'agy\ncodex\nclaude' ]]
            else
                [[ "$(cat "$case_dir/providers-tried")" == $'agy\ncodex' ]]
            fi
    ); then test_pass; else test_fail "invalid provider output prevented $fallback fallback"; fi
done

for evaluation in verdicts rounded-score partial-verdict integer-zero integer-one markdown-score prompt-score; do
    test_case "holdout preserves valid $evaluation evaluation"
    if (
        case_dir="$TEST_TMP_DIR/score-$evaluation"
        mkdir -p "$case_dir"
        printf '### Scenario 1: independent check\nGiven valid input\n' > "$case_dir/scenarios-holdout.md"
        run_agent_sync() {
            case "$evaluation" in
                verdicts) printf '### Scenario 1: first\n**Verdict:** PASS\n### Scenario 2: second\n**Verdict:** FAIL\n' ;;
                partial-verdict) printf '%s\n' '- **Verdict:** **PARTIAL**' ;;
                rounded-score) printf '### Scenario 1: first\n**Verdict:** PASS\n### Scenario 2: second\n**Verdict:** FAIL\nScore: 0.504\n' ;;
                integer-zero) printf '**Verdict:** FAIL\nScore: 0\n' ;;
                integer-one) printf '**Verdict:** PASS\nScore: 1\n' ;;
                markdown-score) printf '**Score:** 0.75\n' ;;
                prompt-score) printf '%s\n' '- Score: 0.75 (PASS=1.0, PARTIAL=0.5, FAIL=0.0, averaged)' ;;
            esac
        }
        case "$evaluation" in verdicts|partial-verdict|rounded-score) expected=0.5 ;; integer-zero) expected=0 ;; integer-one) expected=1 ;; markdown-score|prompt-score) expected=0.75 ;; esac
        [[ "$evaluation" != verdicts && "$evaluation" != rounded-score ]] || printf '### Scenario 2: second\nGiven second input\n' >> "$case_dir/scenarios-holdout.md"
        result=$(run_holdout_tests "$case_dir") && [[ "$result" == "$expected" ]]
    ); then test_pass; else test_fail "valid $evaluation was rejected or used the wrong score"; fi
done

for report_state in fresh existing; do
    test_case "Factory preserves report evidence after a short write ($report_state)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        report_run="$TEST_TMP_DIR/report-short-write-$report_state"
        mkdir -p "$report_run" || exit 1
        report_file="$report_run/factory-report.md"
        session_file="$report_run/session.json"
        jq -n --arg run_id "${report_run##*/}" \
            '{$run_id, status:"initialized", started_at:"2026-01-01T00:00:00Z"}' > "$session_file" || exit 1
        printf '%s\n' '{"satisfaction_target":0.85,"composite":1,"verdict":"PASS",
            "behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":1,"quality":1}' \
            > "$report_run/satisfaction-scores.json" || exit 1
        if [[ "$report_state" == existing ]]; then
            printf 'previous complete report\n' > "$report_run/expected-report"
            cp "$report_run/expected-report" "$report_file" || exit 1
        fi

        cat() {
            if [[ "$#" == 0 ]]; then
                printf 'partial new report\n'
                : > "$report_run/write-attempted"
                return 42
            fi
            command cat "$@"
        }
        if generate_factory_report "$report_run" 0.85 1 PASS 1; then exit 1; fi
        unset -f cat
        [[ -f "$report_run/write-attempted" ]] || exit 1
        jq -e '.status == "initialized"' "$session_file" >/dev/null || exit 1
        [[ -z "$(find "$report_run" -maxdepth 1 -name '.factory-report.*' -print -quit)" ]] || exit 1
        if [[ "$report_state" == existing ]]; then
            cmp -s "$report_run/expected-report" "$report_file" || exit 1
        else
            [[ ! -e "$report_file" ]] || exit 1
        fi

        generate_factory_report "$report_run" 0.85 1 PASS 1 &&
            grep -Fq '## Verdict:' "$report_file" &&
            jq -e '.status == "completed"' "$session_file" >/dev/null
    ); then test_pass; else test_fail "short write changed the published report or prevented retry"; fi
done

for consumer_case in report-spec-removed-during-staging report-spec-changed-during-staging report-archive-removed report-archive-changed report-archive-extra-newline report-archive-removed-during-staging report-evaluation-removed report-evaluation-changed report-evaluation-changed-during-staging report-evaluation-retry integer-zero markdown-zero verdict-zero negated-verdict ambiguous-verdict mixed-negated mixed-ambiguous contradictory-score scored-incomplete-verdict incomplete-verdict duplicate-verdict wrong-verdict complete-verdict rounded-verdict precise-verdict out-of-range-verdict duplicate-score malformed-first-score signed-zero retry-score score-write-failure report-write-failure report-state-failure report-session-missing report-session-empty \
                     report-session-mismatched report-session-target report-session-ratio report-session-missing-ratio report-session-retries report-session-spec-path report-session-missing-spec-path report-session-start-time \
                     report-session-maturity-changed report-session-maturity-missing \
                     report-session-complexity-changed report-session-behavior-count-changed \
                     report-session-directory-before-publish report-score-replaced report-verdict-replaced report-holdout-replaced report-behavior-replaced report-breakdown-replaced \
                     report-score-removed-during-staging report-score-changed-during-staging \
                     report-quality-removed report-quality-changed report-quality-changed-during-staging report-quality-unchanged \
                     report-scenarios-removed report-scenarios-changed report-precise-holdout report-success \
                     report-session-removed-during-report report-session-changed-during-report report-session-changed-during-completion \
                     report-missing-before-completion report-changed-before-completion \
                     report-visible-removed report-visible-changed report-visible-extra-newline; do
    test_case "factory passes validated $consumer_case to the real satisfaction consumer"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/consumer-$consumer_case"
        mkdir -p "$case_dir"
        cd "$case_dir"
        printf '# Fixture spec\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_HOLDOUT_RATIO=0.20 OCTOPUS_FACTORY_MAX_RETRIES=1
        if [[ "$consumer_case" == report-session-maturity-* || "$consumer_case" == report-success ]]; then
            printf '## Purpose\nRecord events.\n## Behaviors\nWrite one event per request.\n' > spec.md
        else
            assess_spec_maturity() { echo 'Mature|6|{}'; }
        fi
        if [[ "$consumer_case" == report-session-start-time || "$consumer_case" == report-success ||
            "$consumer_case" == report-session-maturity-* || "$consumer_case" == report-session-complexity-changed ||
            "$consumer_case" == report-session-behavior-count-changed ]]; then
            OCTOPUS_FACTORY_SATISFACTION_TARGET=0.85
        else
            parse_factory_spec() {
                if [[ "$consumer_case" == report-* ]]; then
                    jq -n --arg run_id "${2##*/}" --arg spec_path "$1" --arg ratio "$4" --arg retries "$5" \
                        --arg started_at "${7:-2026-01-01T00:00:00Z}" --argjson maturity "$3" \
                        '{$run_id, $spec_path, satisfaction_target:0.85, holdout_ratio:($ratio|tonumber),
                          max_retries:($retries|tonumber), status:"initialized",
                          $started_at, $maturity}' > "$2/session.json" || return 1
                    echo 0.85
                    cat -- "$2/session.json"
                elif [[ "$consumer_case" == rounded-verdict ]]; then
                    stub_initialized_session 1 "$2"
                else
                    stub_initialized_session 0.85 "$2"
                fi
            }
        fi
        if [[ "$consumer_case" != report-quality-* ]]; then
            score_nlspec_quality() { stub_passing_nqs "$@"; }
        fi
        generate_factory_scenarios() {
            if [[ "$consumer_case" == *-verdict && "$consumer_case" != negated-verdict && "$consumer_case" != ambiguous-verdict ]]; then
                for scenario in {1..10}; do printf '### Scenario %s: check\nGiven input %s\n' "$scenario" "$scenario"; done
            else
                printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n'
            fi | tee "$2/scenarios-all.md"
            case "$consumer_case" in
                score-write-failure) mkdir "$2/satisfaction-scores.json" ;;
                report-write-failure) mkdir "$2/factory-report.md" ;;
            esac
        }
        embrace_full_workflow() { :; }
        mutate_evidence_for_report() {
            case "$consumer_case" in
                report-evaluation-removed) rm -- "$run_dir/holdout-results.md" || return 1 ;;
                report-evaluation-changed) printf 'Score: 0\n' > "$run_dir/holdout-results.md" || return 1 ;;
                report-quality-removed) rm -- "$run_dir/nqs-scores.json" ;;
                report-quality-changed)
                    jq '.dimensions.completeness = 0.99' "$run_dir/nqs-scores.json" > different-quality.json &&
                        mv -- different-quality.json "$run_dir/nqs-scores.json"
                    ;;
                report-session-missing) rm -- "$run_dir/session.json" ;;
                report-session-empty) : > "$run_dir/session.json" ;;
                report-session-mismatched)
                    printf '%s\n' '{"run_id":"another-run","status":"initialized","started_at":"2026-01-01T00:00:00Z"}' \
                        > "$run_dir/session.json"
                    ;;
                report-session-complexity-changed|report-session-behavior-count-changed)
                    local change='.complexity = "clear"'
                    if [[ "$consumer_case" == report-session-behavior-count-changed ]]; then
                        change='.behavior_count += 1'
                    fi
                    jq "$change" "$run_dir/session.json" > adjusted-session.json &&
                        cp adjusted-session.json "$run_dir/session.json"
                    ;;
                report-session-maturity-changed|report-session-maturity-missing)
                    local change='del(.maturity)'
                    if [[ "$consumer_case" == report-session-maturity-changed ]]; then
                        change='.maturity.level = "Mature"'
                    fi
                    jq -e '.maturity.level == "Draft" and .maturity.sections == 2' "$run_dir/session.json" >/dev/null &&
                        jq "$change" "$run_dir/session.json" > adjusted-session.json &&
                        cp adjusted-session.json "$run_dir/session.json"
                    ;;
                report-session-target|report-session-ratio|report-session-missing-ratio|report-session-retries|report-session-spec-path|report-session-missing-spec-path|report-session-start-time)
                    local change
                    case "$consumer_case" in
                        report-session-target) change='.satisfaction_target = 0.95' ;;
                        report-session-ratio) change='.holdout_ratio = 0.90' ;;
                        report-session-missing-ratio) change='del(.holdout_ratio)' ;;
                        report-session-retries) change='.max_retries = 2' ;;
                        report-session-spec-path) change='.spec_path = "different.md"' ;;
                        report-session-missing-spec-path) change='del(.spec_path)' ;;
                        report-session-start-time) change='.started_at = "2000-01-01T00:00:00Z"' ;;
                    esac
                    jq "$change" "$run_dir/session.json" > adjusted-session.json &&
                        cp adjusted-session.json "$run_dir/session.json"
                    ;;
            esac
        }
        if [[ "$consumer_case" == report-session-* || "$consumer_case" == report-quality-* ||
              "$consumer_case" == report-evaluation-removed || "$consumer_case" == report-evaluation-changed ]]; then
            log() {
                if [[ "$1:$2" == 'INFO:Generating factory report...' ]]; then
                    mutate_evidence_for_report || exit 42
                fi
                printf '%s\n' "$*" >&2
            }
        fi
        if [[ "$consumer_case" != report-* ]]; then
            generate_factory_report() { touch reported; }
        fi
        if [[ "$consumer_case" == report-quality-changed-during-staging ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.factory-report.XXXXXX ]]; then
                    printf '\n' >> "${1%/*}/nqs-scores.json"
                fi
            }
        fi
        if [[ "$consumer_case" == report-session-*-during-* ]]; then
            mktemp() {
                command mktemp "$@" || return
                case "$consumer_case:${1:-}" in
                    report-session-removed-during-report:*/.factory-report.XXXXXX)
                        rm -- "${1%/*}/session.json" || return 1
                        ;;
                    report-session-changed-during-report:*/.factory-report.XXXXXX|\
                    report-session-changed-during-completion:*/.session.XXXXXX)
                        local session="${1%/*}/session.json"
                        jq '.holdout_ratio = 0.9' "$session" > changed-session.json &&
                            mv -- changed-session.json "$session" || return 1
                        ;;
                    *) return 0 ;;
                esac
                touch session-changed-during-staging
            }
        fi
        if [[ "$consumer_case" == report-*-before-completion ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.session.XXXXXX && -f "${1%/*}/factory-report.md" ]]; then
                    case "$consumer_case" in
                        report-missing-before-completion) rm -- "${1%/*}/factory-report.md" || return 1 ;;
                        report-changed-before-completion) printf 'Replacement report\n' > "${1%/*}/factory-report.md" || return 1 ;;
                    esac
                    touch report-changed-at-completion
                fi
            }
        fi
        if [[ "$consumer_case" == report-spec-*-during-staging ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.factory-report.XXXXXX ]]; then
                    local saved_spec="${1%/*}/spec.md"
                    case "$consumer_case" in
                        report-spec-removed-during-staging) rm -- "$saved_spec" || return 1 ;;
                        report-spec-changed-during-staging)
                            printf 'Changed specification\n' > "$saved_spec" || return 1 ;;
                    esac
                    touch spec-changed-during-staging
                fi
            }
        fi
        if [[ "$consumer_case" == report-archive-removed-during-staging ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.factory-report.XXXXXX ]]; then
                    rm -- "${1%/*}/scenarios-all.md" && touch archive-removed-during-staging
                fi
            }
        fi
        if [[ "$consumer_case" == report-evaluation-changed-during-staging ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.factory-report.XXXXXX ]]; then
                    printf 'Score: 0\n' > "${1%/*}/holdout-results.md"
                fi
            }
        fi
        if [[ "$consumer_case" == report-score-*-during-staging ]]; then
            mktemp() {
                command mktemp "$@" || return
                if [[ "${1:-}" == */.factory-report.XXXXXX ]]; then
                    local staged_scores="${1%/*}/satisfaction-scores.json"
                    case "$consumer_case" in
                        report-score-removed-during-staging) rm -- "$staged_scores" || return 1 ;;
                        report-score-changed-during-staging) printf '{}\n' > "$staged_scores" || return 1 ;;
                    esac
                    touch score-changed-during-staging
                fi
            }
        fi
        if [[ "$consumer_case" == report-session-directory-before-publish ]]; then
            python3() {
                command python3 "$@" || return
                if [[ "${5:-}" == "$run_dir/factory-report.md" && -s "$5" ]]; then
                    mv -- "$run_dir/session.json" "$run_dir/session-before-publication.json" &&
                        mkdir -- "$run_dir/session.json" || return 42
                fi
            }
        fi
        if [[ "$consumer_case" == report-state-failure ]]; then
            printf() {
                if [[ "$#" == 2 && "$1" == '%s\n' && "$2" == *'"completed_at"'* ]]; then
                    builtin printf '{\n' || return 1
                    touch session-write-attempted || return 1
                    return 42
                fi
                builtin printf "$@"
            }
        fi
        if [[ "$consumer_case" == report-*-replaced ]]; then
            log() {
                if [[ "$1:$2" == 'INFO:Generating factory report...' ]]; then
                    local score_file="$run_dir/satisfaction-scores.json"
                    local change
                    case "$consumer_case" in
                        report-score-replaced) change='.holdout_pass_rate = 0 | .composite = 0.75 | .verdict = "FAIL"' ;;
                        report-verdict-replaced) change='.verdict = "FAIL"' ;;
                        report-holdout-replaced) change='.holdout_pass_rate = 0' ;;
                        report-behavior-replaced) change='.behavior_coverage = 0.5' ;;
                        report-breakdown-replaced) change='.behavior_coverage = 1 | .constraint_adherence = 0.5' ;;
                    esac
                    jq "$change" "$score_file" > replacement.json &&
                        mv replacement.json "$score_file" || exit 42
                fi
                printf '%s\n' "$*" >&2
            }
        fi
        run_agent_sync() {
            if [[ "$4" == spec-quality-analyst ]]; then
                printf '%s\n' '{"completeness":1,"clarity":1,"testability":1,"feasibility":1,"specificity":1,"structure":1,"consistency":1,"behavioral_coverage":1,"constraint_clarity":1,"dependency_completeness":1,"acceptance_criteria":1,"complexity_match":1}'
                return
            fi
            if [[ "$1" == claude-sonnet ]]; then
                case "$consumer_case" in
                    report-evaluation-retry)
                        if [[ ! -e "$run_dir/holdout-results-before-retry-1.md" ]]; then
                            printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                            return 0
                        fi
                        ;;
                esac
                echo scoring >> scoring-calls
                case "$consumer_case" in
                    report-archive-removed) rm -- "$run_dir/scenarios-all.md" || return 1 ;;
                    report-archive-changed) printf 'Replacement scenarios\n' > "$run_dir/scenarios-all.md" || return 1 ;;
                    report-archive-extra-newline) printf '\n' >> "$run_dir/scenarios-all.md" || return 1 ;;
                    report-scenarios-removed) rm -- "$run_dir/scenarios-holdout.md" || return 1 ;;
                    report-scenarios-changed) printf '\n' >> "$run_dir/scenarios-holdout.md" || return 1 ;;
                    report-visible-removed) rm -- "$run_dir/scenarios-visible.md" || return 1 ;;
                    report-visible-changed)
                        printf '### Scenario 1: unrelated\nCheck a different requirement.\n' > "$run_dir/scenarios-visible.md" || return 1 ;;
                    report-visible-extra-newline) printf '\n' >> "$run_dir/scenarios-visible.md" || return 1 ;;
                esac
                local behavior=1.00
                if [[ "$consumer_case" == report-breakdown-replaced ]]; then behavior=0.75; fi
                printf 'behavior_coverage: %s\nconstraint_adherence: 1.00\nquality: 1.00\n' "$behavior"
            elif [[ "$consumer_case" == report-evaluation-retry ]]; then
                if [[ -e "$run_dir/holdout-results-before-retry-1.md" ]]; then
                    printf 'Score: 1\nRetry evaluated this implementation.\n'
                else
                    printf 'Score: 0\nInitial evaluation.\n'
                fi
            elif [[ "$consumer_case" == retry-score && -e first-evaluation ]]; then
                echo 'Score: 1'
            else
                touch first-evaluation
                case "$consumer_case" in
                    markdown-zero) echo '**Score:** 0.00' ;;
                    verdict-zero) echo '**Verdict:** FAIL' ;;
                    negated-verdict) echo '**Verdict:** NOT PASS' ;;
                    ambiguous-verdict) echo '**Verdict:** PASS | PARTIAL | FAIL' ;;
                    mixed-negated) printf '**Verdict:** NOT PASS\nScore: 1.00\n' ;;
                    mixed-ambiguous) printf '**Verdict:** PASS | PARTIAL | FAIL\nScore: 1.00\n' ;;
                    contradictory-score) printf '**Verdict:** FAIL\nScore: 1.00\n' ;;
                    scored-incomplete-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\nScore: 1.00\n' ;;
                    incomplete-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n' ;;
                    complete-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n### Scenario 8: check\n**Verdict:** PASS\n' ;;
                    rounded-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n### Scenario 8: check\n**Verdict:** PASS\nScore: 0.99\n' ;;
                    precise-verdict) printf '### Scenario 2: check\n**Verdict:** PASS\n### Scenario 5: check\n**Verdict:** FAIL\n### Scenario 8: check\n**Verdict:** FAIL\nScore: 0.33\n' ;;
                    out-of-range-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n### Scenario 8: check\n**Verdict:** PASS\nScore: 1.01\n' ;;
                    duplicate-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n### Scenario 3: check\n**Verdict:** PASS\n' ;;
                    wrong-verdict) printf '### Scenario 3: check\n**Verdict:** PASS\n### Scenario 9: check\n**Verdict:** PASS\n' ;;
                    duplicate-score) printf 'Score: 0.00\nScore: 1.00\n' ;;
                    malformed-first-score) printf 'Score: invalid\nScore: 1.00\n' ;;
                    signed-zero) echo 'Score: +0.00' ;;
                    report-precise-holdout) echo 'Score: 0.3333333333333333' ;;
                    report-*) echo 'Score: 1' ;;
                    *) echo 'Score: 0' ;;
                esac
            fi
        }
        retries=0
        case "$consumer_case" in
            retry-score|report-evaluation-retry) retries=1 ;;
            report-success) retries=000 ;;
        esac
        ratio=0.20
        [[ "$consumer_case" != precise-verdict ]] || ratio=0.30
        rc=0
        factory_run spec.md "$ratio" "$retries" true > output 2>&1 || rc=$?
        scores=$(find .octo/factory -name satisfaction-scores.json -type f)
        if [[ "$consumer_case" == negated-verdict || "$consumer_case" == ambiguous-verdict || "$consumer_case" == mixed-negated || "$consumer_case" == mixed-ambiguous || "$consumer_case" == contradictory-score || "$consumer_case" == scored-incomplete-verdict || "$consumer_case" == incomplete-verdict || "$consumer_case" == duplicate-verdict || "$consumer_case" == wrong-verdict || "$consumer_case" == out-of-range-verdict || "$consumer_case" == duplicate-score || "$consumer_case" == malformed-first-score ]]; then
            [[ "$rc" != 0 && ! -e reported && ! -e scoring-calls && -z "$scores" ]]
        elif [[ "$consumer_case" == report-score-*-during-staging ]]; then
            run_dir=$(find .octo/factory -mindepth 1 -maxdepth 1 -type d)
            case "$consumer_case" in
                report-score-removed-during-staging) [[ ! -e "$run_dir/satisfaction-scores.json" ]] || exit 1 ;;
                report-score-changed-during-staging) [[ "$(<"$run_dir/satisfaction-scores.json")" == '{}' ]] || exit 1 ;;
            esac
            [[ -f score-changed-during-staging && "$rc" == 1 && ! -e "$run_dir/factory-report.md" &&
               -s "$run_dir/holdout-results.md" ]] &&
                grep -Fq 'Cannot publish a Factory report without the validated satisfaction scorecard' output &&
                ! grep -Fq 'FACTORY COMPLETE' output &&
                ! grep -q '^FACTORY_RUN_DIR=' output &&
                jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                ! compgen -G "$run_dir/.factory-report.*" >/dev/null
        elif [[ "$consumer_case" == report-* ]]; then
            run_dir=${scores%/*}
            [[ -s "$scores" && -z ${OCTOPUS_FACTORY_MODE+x} &&
               -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] || exit 1
            if [[ "$consumer_case" == report-success ]]; then
                [[ "$rc" == 0 && -f "$run_dir/factory-report.md" ]] &&
                    jq -e '.status == "completed" and .verdict == "PASS" and .composite_score == 1
                        and .maturity.level == "Draft" and .maturity.sections == 2' "$run_dir/session.json" >/dev/null &&
                    grep -Eq '^\*\*Requested holdout ratio:\*\* 0\.20?$' "$run_dir/factory-report.md" &&
                    grep -Fq 'FACTORY COMPLETE' output
            elif [[ "$consumer_case" == report-quality-unchanged ]]; then
                [[ "$rc" == 0 && -s "$run_dir/factory-report.md" ]] &&
                    jq -e '.composite == 100 and .verdict == "PASS"' "$run_dir/nqs-scores.json" >/dev/null &&
                    jq -e '.status == "completed"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-quality-* ]]; then
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" && -s "$run_dir/holdout-results.md" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the original specification quality scorecard' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! compgen -G "$run_dir/.factory-report.*" >/dev/null
            elif [[ "$consumer_case" == report-visible-* ]]; then
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" && -s "$run_dir/holdout-results.md" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the original visible scenarios' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-scenarios-* ]]; then
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" && -s "$run_dir/holdout-results.md" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the original holdout scenarios' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-precise-holdout ]]; then
                [[ "$rc" == 0 && -s "$run_dir/factory-report.md" ]] &&
                    jq -e '.holdout_pass_rate == 0.333333333333333 and .verdict == "WARN"' "$scores" >/dev/null &&
                    jq -e '.status == "completed" and .verdict == "WARN"' "$run_dir/session.json" >/dev/null &&
                    grep -Fq '0.333333333333333' "$run_dir/factory-report.md"
            elif [[ "$consumer_case" == report-spec-*-during-staging ]]; then
                [[ -f spec-changed-during-staging && "$rc" == 1 && ! -e "$run_dir/factory-report.md" &&
                   -s "$run_dir/holdout-results.md" && -s "$scores" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the saved specification matching the original snapshot' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! compgen -G "$run_dir/.factory-report.*" >/dev/null
            elif [[ "$consumer_case" == report-archive-* ]]; then
                [[ "$consumer_case" != report-archive-removed-during-staging ||
                   -f archive-removed-during-staging ]] || exit 1
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" &&
                   -s "$run_dir/holdout-results.md" && -s "$run_dir/scenarios-visible.md" &&
                   -s "$run_dir/scenarios-holdout.md" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the original generated scenarios' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! compgen -G "$run_dir/.factory-report.*" >/dev/null
            elif [[ "$consumer_case" == report-evaluation-retry ]]; then
                [[ "$rc" == 0 && -s "$run_dir/factory-report.md" ]] &&
                    grep -Fxq 'Initial evaluation.' "$run_dir/holdout-results-before-retry-1.md" &&
                    grep -Fxq 'Retry evaluated this implementation.' "$run_dir/holdout-results.md" &&
                    jq -e '.status == "completed" and .verdict == "PASS"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-evaluation-* ]]; then
                case "$consumer_case" in
                    report-evaluation-removed) [[ ! -e "$run_dir/holdout-results.md" ]] || exit 1 ;;
                    report-evaluation-changed|report-evaluation-changed-during-staging) [[ "$(<"$run_dir/holdout-results.md")" == 'Score: 0' ]] || exit 1 ;;
                esac
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" ]] &&
                    grep -Fq 'Cannot publish a Factory report without the validated holdout results' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-breakdown-replaced ]]; then
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" && -s "$run_dir/holdout-results.md" ]] &&
                    jq -e '.composite == 0.9 and .verdict == "PASS" and .holdout_pass_rate == 1
                        and .behavior_coverage == 1 and .constraint_adherence == 0.5' "$scores" >/dev/null &&
                    grep -Fq 'Cannot publish a Factory report without the original satisfaction scorecard' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-*-replaced ]]; then
                case "$consumer_case" in
                    report-holdout-replaced)
                        jq -e '.holdout_pass_rate == 0 and .composite == 1 and .verdict == "PASS"' "$scores" >/dev/null || exit 1
                        ;;
                    report-behavior-replaced)
                        jq -e '.behavior_coverage == 0.5 and .composite == 1 and .verdict == "PASS"' "$scores" >/dev/null || exit 1
                        ;;
                    *)
                        jq -e '.verdict == "FAIL"' "$scores" >/dev/null || exit 1
                        ;;
                esac
                [[ "$rc" == 1 && ! -e "$run_dir/factory-report.md" ]] &&
                    grep -Fq 'Score: 1 -> PASS' output &&
                    grep -Fq 'Cannot publish a Factory report without valid satisfaction scores' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            elif [[ "$consumer_case" == report-*-before-completion ]]; then
                [[ -f report-changed-at-completion && "$rc" == 1 && -s "$run_dir/holdout-results.md" ]] &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    grep -Fq 'Could not publish the Factory completion session' output &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! compgen -G "$run_dir/.session.*" >/dev/null || exit 1
                case "$consumer_case" in
                    report-missing-before-completion) [[ ! -e "$run_dir/factory-report.md" ]] ;;
                    report-changed-before-completion) grep -Fxq 'Replacement report' "$run_dir/factory-report.md" ;;
                esac
            elif [[ "$consumer_case" == report-session-*-during-* ]]; then
                [[ -f session-changed-during-staging && "$rc" == 1 && -s "$run_dir/holdout-results.md" ]] &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    ! compgen -G "$run_dir/.factory-report.*" >/dev/null &&
                    ! compgen -G "$run_dir/.session.*" >/dev/null || exit 1
                if [[ "$consumer_case" == report-session-changed-during-completion ]]; then
                    [[ -s "$run_dir/factory-report.md" ]] &&
                        grep -Fq 'Could not publish the Factory completion session' output || exit 1
                else
                    [[ ! -e "$run_dir/factory-report.md" ]] &&
                        grep -Fq 'Cannot publish a Factory report without the validated session metadata' output || exit 1
                fi
                if [[ "$consumer_case" == report-session-removed-during-report ]]; then
                    [[ ! -e "$run_dir/session.json" ]]
                else
                    jq -e '.status == "initialized" and .holdout_ratio == 0.9' "$run_dir/session.json" >/dev/null
                fi
            elif [[ "$consumer_case" == report-session-directory-before-publish ]]; then
                [[ "$rc" == 1 && -s "$run_dir/factory-report.md" && -d "$run_dir/session.json" ]] &&
                    jq -e '.status == "initialized"' "$run_dir/session-before-publication.json" >/dev/null &&
                    [[ -z "$(find "$run_dir/session.json" -mindepth 1 -print -quit)" ]] &&
                    ! compgen -G "$run_dir/.session.*" >/dev/null &&
                    [[ ! -e "$run_dir/session.json.tmp" ]] &&
                    grep -Fq 'Failed to publish the Factory report and completion state' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output
            elif [[ "$consumer_case" == report-session-* ]]; then
                [[ "$rc" != 0 && ! -e "$run_dir/factory-report.md" ]] &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output || exit 1
                case "$consumer_case" in
                    report-session-missing) [[ ! -e "$run_dir/session.json" ]] ;;
                    report-session-empty) [[ -f "$run_dir/session.json" && ! -s "$run_dir/session.json" ]] ;;
                    report-session-mismatched)
                        jq -e '.run_id == "another-run" and .status == "initialized"' "$run_dir/session.json" >/dev/null
                        ;;
                    report-session-maturity-*|report-session-complexity-changed|report-session-behavior-count-changed)
                        grep -Fq 'Cannot publish a Factory report without valid session metadata' output &&
                            cmp -s adjusted-session.json "$run_dir/session.json" &&
                            [[ -s "$run_dir/holdout-results.md" && -s "$run_dir/satisfaction-scores.json" ]]
                        ;;
                    report-session-target|report-session-ratio|report-session-missing-ratio|report-session-retries|report-session-spec-path|report-session-missing-spec-path|report-session-start-time)
                        grep -Fq 'Cannot publish a Factory report without valid session metadata' output &&
                            cmp -s adjusted-session.json "$run_dir/session.json" &&
                            [[ -s "$run_dir/holdout-results.md" ]]
                        ;;
                esac
            elif [[ "$consumer_case" == report-state-failure ]]; then
                [[ "$rc" == 1 && -f session-write-attempted && -s "$run_dir/factory-report.md" ]] &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! compgen -G "$run_dir/.session.*" >/dev/null &&
                    [[ ! -e "$run_dir/session.json.tmp" ]] &&
                    grep -Fq 'Failed to publish the Factory report and completion state' output &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output || exit 1
                unset -f printf
                generate_factory_report "$run_dir" 0.85 &&
                    jq -e '.status == "completed"' "$run_dir/session.json" >/dev/null
            else
                [[ "$rc" != 0 ]] &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null &&
                    ! grep -Fq 'FACTORY COMPLETE' output &&
                    ! grep -q '^FACTORY_RUN_DIR=' output &&
                    ! grep -Fq "Report: $run_dir/factory-report.md" output
            fi
        elif [[ "$consumer_case" == score-write-failure ]]; then
            [[ "$rc" != 0 && ! -e reported ]]
        else
            [[ -n "$scores" && -e reported ]] &&
            python3 - "$scores" "$consumer_case" "$rc" <<'PYCONSUMER'
import json, math, sys
score = json.load(open(sys.argv[1]))
case = sys.argv[2]
retry = case == "retry-score"
perfect = retry or case in {"complete-verdict", "rounded-verdict"}
expected_rate = 1 if perfect else (1 / 3 if case == "precise-verdict" else 0)
assert math.isclose(score["holdout_pass_rate"], expected_rate), score
assert score["verdict"] == ("PASS" if perfect else "WARN" if case == "precise-verdict" else "FAIL"), score
assert int(sys.argv[3]) == 0, sys.argv[3]
assert len(open("scoring-calls").readlines()) == (2 if retry else 1)
PYCONSUMER
        fi
    ); then test_pass; else test_fail "validated score was lost in $consumer_case"; fi
done


for retry_limit in 1 08 00 0009007199254740991 18446744073709551616; do
    test_case "Factory honors decimal retry limit $retry_limit and preserves the original spec"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/remediation-spec-$retry_limit"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        late_constraint='Constraint after the introductory material.'
        printf '## Purpose\nTest Factory remediation.\n## Actors\nOperator\n## Behaviors\nImplement the workflow.\n%04050d\n## Constraints\n%s\n' \
            0 "$late_constraint" > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        OCTOPUS_OVERSIZE_STRATEGY=truncate
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            local phase=initial
            [[ ! -f initial-prompt ]] || phase=remediation
            printf '%s\n' "$1" > "$phase-prompt"
            printf '%s\n' "$OCTOPUS_OVERSIZE_STRATEGY" > "$phase-strategy"
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer)
                    if [[ -f remediation-prompt ]]; then echo 'Score: 1'; else echo 'Score: 0'; fi
                    ;;
                evaluator) printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n' ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run spec.md 0.20 "$retry_limit" true > output 2>&1 || rc=$?
        if [[ "$retry_limit" == 18446744073709551616 ]]; then
            [[ "$rc" == 1 && ! -e initial-prompt && ! -e remediation-prompt ]] &&
                grep -Fq 'Factory max retries must be at most 9007199254740991' output &&
                ! grep -q '^FACTORY_RUN_DIR=' output &&
                ! compgen -G '.octo/factory/*/session.json' >/dev/null
            exit $?
        fi
        [[ "$rc" == 0 ]] || { cat output >&2; exit 1; }
        if [[ "$retry_limit" == 00 ]]; then
            grep -Fxq "$late_constraint" initial-prompt &&
                [[ ! -e remediation-prompt ]] &&
                grep -Fq 'FACTORY COMPLETE' output &&
                jq -e '.max_retries == 0' .octo/factory/*/session.json >/dev/null &&
                jq -e '.verdict == "FAIL"' .octo/factory/*/satisfaction-scores.json >/dev/null
            exit $?
        fi
        grep -Fq '[RETRY 1/' output || { cat output >&2; exit 1; }
        grep -Fxq "$late_constraint" initial-prompt &&
            grep -Fxq "$late_constraint" remediation-prompt &&
            [[ "$(<initial-strategy)" == truncate && "$(<remediation-strategy)" == fail &&
               "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] &&
            grep -Fq 'FACTORY COMPLETE' output
    ); then test_pass; else test_fail 'implementation or remediation lost its spec constraint or allowed a shortened prompt'; fi
done


for changed_attempt in initial retry binary; do
    test_case "Factory rejects changed holdout scenarios after $changed_attempt implementation"
    if (
        case_dir="$TEST_TMP_DIR/changed-original-holdout-$changed_attempt"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '# Fixture spec\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        assess_spec_maturity() { echo 'Mature|6|{}'; }
        parse_factory_spec() { stub_initialized_session 0.95 "$2"; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: visible\nCheck normal use.\n### Scenario 2: holdout\nCheck an edge case.\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            printf '%s\n' called >> implementations
            local holdout_files=(.octo/factory/*/scenarios-holdout.md)
            if [[ "$changed_attempt" == binary ]]; then
                printf '\0' >> "${holdout_files[0]}"
                return $?
            fi
            if [[ "$changed_attempt" == initial || "$1" == '## Factory Mode: Remediation Pass'* ]]; then
                printf '### Scenario 2: holdout\nCheck a different condition.\n' > "${holdout_files[0]}" || return 1
            fi
        }
        run_agent_sync() {
            [[ "$4" == qa-reviewer ]] || return 42
            printf '%s\n' called >> evaluations
            printf 'Score: 0\n'
        }
        score_satisfaction() {
            printf '%s\n' '{}' > "$2/satisfaction-scores.json" &&
                printf '%s\n' '0|FAIL' '{}'
        }
        generate_factory_report() { touch reported; }

        rc=0
        factory_run spec.md 0.20 1 true > output 2>&1 || rc=$?
        [[ "$rc" == 1 && ! -e reported ]] &&
            grep -Fq 'Factory holdout scenarios changed before evaluation' output || exit 1
        if [[ "$changed_attempt" == retry ]]; then
            [[ "$(<implementations)" == $'called\ncalled' && "$(<evaluations)" == called ]]
        else
            [[ "$(<implementations)" == called && ! -e evaluations ]]
        fi
    ); then test_pass; else test_fail 'Factory evaluated a replacement for its original holdout split'; fi
done

for production_case in dual-provider long-holdout score-only-multi-holdout oversize failed-primary failed-supplement failed-both failed-all whitespace-all scoring-failed scoring-empty scoring-whitespace scoring-malformed scoring-range scoring-negative scoring-duplicate scoring-bare-behavior scoring-bare-constraint scoring-bare-quality scoring-retry-malformed scoring-asterisk scoring-markdown scoring-fallback holdout-retry-failed holdout-retry-success holdout-retry-missing holdout-retry-blank holdout-retry-nonfile holdout-retry-replaced holdout-retry-extra-newline holdout-retry-archive-exists holdout-retry-archive-publish-fails holdout-retry-archive-late-file holdout-retry-archive-late-directory holdout-retry-archive-source-changed \
                       holdout-retry-score-retirement-fails holdout-retry-reply-retirement-fails holdout-retry-retirement-interrupted \
                       holdout-retry-archive-scenarios-replaced holdout-retry-archive-scenarios-removed \
                       holdout-retry-archive-visible-replaced holdout-retry-archive-visible-removed \
                       holdout-retry-archive-score-replaced holdout-retry-archive-score-removed \
                       holdout-retry-archive-quality-removed holdout-retry-archive-quality-replaced \
                       holdout-retry-archive-spec-replaced holdout-retry-archive-spec-removed \
                       holdout-retry-archive-session-removed holdout-retry-archive-session-changed; do
    test_case "production generator and evaluator preserve $production_case evidence"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/production-$production_case"
        mkdir -p "$case_dir"
        cd "$case_dir"
        printf '# Fixture spec\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_HOLDOUT_RATIO=0.20 OCTOPUS_FACTORY_MAX_RETRIES=0
        assess_spec_maturity() { echo 'Mature|6|{}'; }
        parse_factory_spec() { stub_initialized_session 0.95 "$2"; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        embrace_full_workflow() {
            echo called >> implementation-calls
            if [[ "$production_case" == scoring-retry-malformed && -e implemented ]]; then
                [[ -z $(find .octo/factory -name satisfaction-scores.json -type f) ]] || touch stale-score
            fi
            if [[ "$production_case" == holdout-retry-* && -e implemented ]]; then
                printf '%s\n' "$1" > retry-prompt
                [[ -z $(find .octo/factory -name holdout-results.md -type f) ]] || touch stale-holdout
            fi
            touch implemented
        }
        generate_factory_report() { touch reported; }
        prepare_retry_archive_destination() {
            case "$production_case" in
                holdout-retry-archive-publish-fails) return 42 ;;
                holdout-retry-archive-late-file) printf '%s\n' 'earlier archive' > "$1" ;;
                holdout-retry-archive-late-directory) mkdir -- "$1" ;;
                holdout-retry-archive-scenarios-replaced)
                    printf '%s\n' 'Updated during archive publication' > "${1%/*}/scenarios-holdout.md" ;;
                holdout-retry-archive-scenarios-removed)
                    rm -- "${1%/*}/scenarios-holdout.md" ;;
                holdout-retry-archive-visible-replaced)
                    printf '%s\n' 'Updated during archive publication' > "${1%/*}/scenarios-visible.md" ;;
                holdout-retry-archive-visible-removed)
                    rm -- "${1%/*}/scenarios-visible.md" ;;
                holdout-retry-archive-spec-replaced)
                    printf '%s\n' 'Updated during archive publication' > "${1%/*}/spec.md" ;;
                holdout-retry-archive-spec-removed)
                    rm -- "${1%/*}/spec.md" ;;
                holdout-retry-archive-source-changed)
                    printf '%s\n' 'Updated during archive publication' > "${1%/*}/holdout-results.md" ;;
                holdout-retry-archive-score-replaced)
                    printf '%s\n' '{"replacement":true}' > "${1%/*}/satisfaction-scores.json" ;;
                holdout-retry-archive-score-removed)
                    rm -- "${1%/*}/satisfaction-scores.json" ;;
                holdout-retry-archive-quality-removed)
                    rm -- "${1%/*}/nqs-scores.json" ;;
                holdout-retry-archive-quality-replaced)
                    printf '%s\n' '{"replacement":true}' > "${1%/*}/nqs-scores.json" ;;
                holdout-retry-archive-session-removed)
                    rm -- "${1%/*}/session.json" ;;
                holdout-retry-archive-session-changed)
                    printf '%s\n' '{"status":"replaced"}' > "${1%/*}/session.json" ;;
            esac
        }
        change_reply_after_scoring() {
            local run_dirs=(.octo/factory/factory-*)
            local holdout_file="${run_dirs[0]}/holdout-results.md"
            case "$production_case" in
                holdout-retry-missing) rm -- "$holdout_file" ;;
                holdout-retry-blank) printf ' \n\t\n' > "$holdout_file" ;;
                holdout-retry-nonfile) rm -- "$holdout_file" && mkdir -- "$holdout_file" ;;
                holdout-retry-replaced) printf '%s\n' 'Replacement evaluation' > "$holdout_file" ;;
                holdout-retry-extra-newline) printf '\n' >> "$holdout_file" ;;
            esac
        }
        if [[ "$production_case" == holdout-retry-* ]]; then
            rm() {
                if [[ "$production_case:${!#}" == holdout-retry-score-retirement-fails:*/satisfaction-scores.json ||
                      "$production_case:${!#}" == holdout-retry-reply-retirement-fails:*/holdout-results.md ]]; then
                    touch retirement-attempted
                    return 1
                fi
                command rm "$@"
            }
            python3() {
                if [[ "$#" == 5 && "$3" == *os.link* && "$5" == */holdout-results-before-retry-1.md ]]; then
                    prepare_retry_archive_destination "$5" || return
                fi
                if [[ ( "$production_case" == holdout-retry-*-retirement-fails ||
                        "$production_case" == holdout-retry-retirement-interrupted ) &&
                      "${3:-}" == *'os.unlink(scorecard,'* ]]; then
                    local unlink_hook='
import errno
import os
import sys

blocked = sys.argv.pop()
unlink = os.unlink
def fail_retirement(path, **kwargs):
    if blocked == "interrupt" and path == "satisfaction-scores.json":
        unlink(path, **kwargs)
        os._exit(137)
    if path == blocked:
        with open("retirement-attempted", "w"):
            pass
        raise PermissionError(errno.EACCES, "fixture retirement failure")
    return unlink(path, **kwargs)
os.unlink = fail_retirement
'
                    local blocked=satisfaction-scores.json
                    if [[ "$production_case" == holdout-retry-reply-retirement-fails ]]; then
                        blocked=holdout-results.md
                    elif [[ "$production_case" == holdout-retry-retirement-interrupted ]]; then
                        blocked=interrupt
                    fi
                    command python3 "$1" "$2" "$unlink_hook$3" "${@:4}" "$blocked"
                    return $?
                fi
                command python3 "$@"
            }
            echo() {
                # Mutate after Factory receives the score, at the retry boundary.
                if [[ "${2:-}" == *'Score: '* && "${2:-}" == *' -> FAIL' &&
                      $(wc -l < implementation-calls) -eq 1 ]]; then
                    change_reply_after_scoring || exit 42
                    if [[ "$production_case" == holdout-retry-*-retirement-fails ||
                          "$production_case" == holdout-retry-retirement-interrupted ]]; then
                        local run_dirs=(.octo/factory/factory-*)
                        cp -- "${run_dirs[0]}/satisfaction-scores.json" first-scorecard || exit 42
                    fi
                fi
                builtin echo "$@"
            }
        fi
        if [[ "$production_case" == oversize ]]; then
            source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
            get_provider_context_limit() { echo 100; }
            get_role_budget_proportion() { echo 100; }
            record_oversize_event() { :; }
            write_agent_status() { :; }
            octo_context_budget_warning() { :; }
            OCTOPUS_OVERSIZE_STRATEGY=truncate
        fi
        _satisfaction_reply() {
            echo "$1" >> scorers-tried
            case "$production_case" in
                scoring-failed) printf 'behavior_coverage: 1.00\nconstraint_adherence: 1.00\nquality: 1.00\n'; return 42 ;;
                scoring-empty) return 0 ;;
                scoring-whitespace) printf ' \n\t\n'; return 0 ;;
                scoring-malformed) echo 'No evaluation available'; return 0 ;;
                scoring-range) printf 'behavior_coverage: 9.00\nconstraint_adherence: 1.00\nquality: 1.00\n'; return 0 ;;
                scoring-negative) printf 'behavior_coverage: -0.25\nconstraint_adherence: 1.00\nquality: 1.00\n'; return 0 ;;
                scoring-duplicate) printf 'behavior_coverage: 0.00\nbehavior_coverage: 1.00\nconstraint_adherence: 1.00\nquality: 1.00\n'; return 0 ;;
                scoring-asterisk) printf 'behavior_coverage: 0*1\nconstraint_adherence: 0*1\nquality: 0*1\n'; return 0 ;;
                scoring-markdown) printf '**behavior_coverage**: **0.75**\n**constraint_adherence: 0.75**\n*quality*: *0.75*\n'; return 0 ;;
                scoring-bare-behavior) echo 'behavior_coverage' ;;
                scoring-bare-constraint) echo 'constraint_adherence' ;;
                scoring-bare-quality) echo 'quality' ;;
                scoring-retry-malformed)
                    if [[ $(wc -l < implementation-calls) -eq 1 ]]; then
                        printf 'behavior_coverage: 0.00\nconstraint_adherence: 0.00\nquality: 0.00\n'
                    else
                        echo 'No valid dimensions for this retry'
                    fi
                    return 0
                    ;;
                holdout-retry-archive-exists)
                    printf '%s\n' 'earlier archive' > "$run_dir/holdout-results-before-retry-1.md" || return 42
                    ;;
                scoring-fallback)
                    if [[ "$1" == claude-sonnet ]]; then
                        printf 'behavior_coverage: 0.00\nconstraint_adherence: 0.00\nquality: 0.00\n'
                        return 42
                    fi
                    ;;
            esac
            printf 'behavior_coverage: 1.00\nconstraint_adherence: 1.00\nquality: 1.00\n'
        }
        run_agent_sync() {
            case "$4" in
                qa-engineer)
                    echo "$1" >> generators-tried
                    if [[ "$production_case" == whitespace-all && "$1" != claude ]]; then printf '   \n'; return 0; fi
                    if [[ "$production_case" == long-holdout && "$1" != codex ]]; then return 0; fi
                    python3 - "$production_case" "$1" <<'PYGENERATE'
import sys
for n in range(1, 11):
    # With ten scenarios and a 20% holdout, cases three and eight are withheld.
    long_case = sys.argv[1] == "long-holdout" and n in (3, 8)
    body = "Given valid input " + ("x" * 4500 if long_case else "and expected output")
    print(f"### Scenario {n}: {sys.argv[2]} check\n{body}\nEND-CASE-{sys.argv[2]}-{n}\n")
PYGENERATE
                    case "$production_case:$1" in
                        failed-all:*|failed-both:codex|failed-both:agy|failed-primary:codex|failed-supplement:agy) return 42 ;;
                    esac
                    ;;
                qa-reviewer)
                    if [[ "$production_case" == oversize ]]; then
                        enforce_context_budget "$2" "$4" "$1" factory fixture-seat >/dev/null || return $?
                        touch transport-accepted
                        echo 'Score: 1.00'
                        return 0
                    fi
                    printf '%s\n' "$2" > evaluator-prompt
                    if [[ "$production_case" == score-only-multi-holdout ]]; then
                        echo 'Score: 1.00'
                        return 0
                    fi
                    if [[ "$production_case" == holdout-retry-* ]]; then
                        if [[ $(wc -l < implementation-calls) -eq 1 ]]; then
                            printf '%s\n' "$2" | awk '/^### Scenario [0-9]+:/ { print; print "**Verdict:** FAIL" }' > first-holdout-reply
                            cat first-holdout-reply
                            return 0
                        fi
                        [[ "$production_case" != holdout-retry-failed ]] || return 42
                    fi
                    if [[ "$production_case" == scoring-retry-malformed && $(wc -l < implementation-calls) -eq 2 ]]; then
                        printf '%s\n' "$2" | awk '/^### Scenario [0-9]+:/ { print; print "**Verdict:** FAIL" }'
                    else
                        printf '%s\n' "$2" | awk '/^### Scenario [0-9]+:/ { print; print "**Verdict:** PASS" }'
                    fi
                    ;;
                evaluator) _satisfaction_reply "$1" ;;
                *) return 42 ;;
            esac
        }
        rc=0
        target=0.20 retries=0
        case "$production_case" in
            scoring-retry-malformed|holdout-retry-*) target=0.90; retries=1 ;;
        esac
        factory_run spec.md "$target" "$retries" true > output 2>&1 || rc=$?
        case "$production_case" in
            holdout-retry-retirement-interrupted)
                run_dirs=(.octo/factory/factory-*)
                run_dir=${run_dirs[0]}
                [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                   ! -e reported && ! -e "$run_dir/satisfaction-scores.json" ]] &&
                    cmp -- first-scorecard "$run_dir/satisfaction-scores-before-retry-1.json" &&
                    cmp -- first-holdout-reply "$run_dir/holdout-results.md" &&
                    cmp -- first-holdout-reply "$run_dir/holdout-results-before-retry-1.md" || exit 1
                if _factory_publish_holdout_reply "$run_dir/holdout-results.md" "new evaluation" 2> refusal ||
                   _factory_publish_json "$run_dir/satisfaction-scores.json" '{"replacement":true}' 2>> refusal; then
                    exit 1
                fi
                [[ $(grep -c 'unfinished Factory evidence retirement' refusal) -eq 2 &&
                   ! -e "$run_dir/satisfaction-scores.json" ]] &&
                    cmp -- first-holdout-reply "$run_dir/holdout-results.md"
                exit $?
                ;;
            holdout-retry-*-retirement-fails)
                run_dirs=(.octo/factory/factory-*)
                run_dir=${run_dirs[0]}
                [[ "$rc" == 1 && -f retirement-attempted &&
                   $(wc -l < implementation-calls) -eq 1 && ! -e reported ]] &&
                    cmp -- first-scorecard "$run_dir/satisfaction-scores.json" &&
                    cmp -- first-scorecard "$run_dir/satisfaction-scores-before-retry-1.json" &&
                    cmp -- first-holdout-reply "$run_dir/holdout-results.md" &&
                    cmp -- first-holdout-reply "$run_dir/holdout-results-before-retry-1.md" || exit 1
                if _factory_publish_holdout_reply "$run_dir/holdout-results.md" "new evaluation"; then
                    exit 1
                fi
                cmp -- first-holdout-reply "$run_dir/holdout-results.md"
                exit $?
                ;;
            holdout-retry-missing|holdout-retry-blank|holdout-retry-nonfile)
                run_dirs=(.octo/factory/factory-*)
                run_dir="${run_dirs[0]}"
                if [[ "$rc" != 1 || $(wc -l < implementation-calls) -ne 1 ||
                      -e retry-prompt || -e reported || -e "$run_dir/holdout-results-before-retry-1.md" ]]; then
                    printf 'Remediation ran or changed evidence despite missing feedback (status %s)\n' "$rc" >&2
                    exit 1
                fi
                grep -Fq 'Cannot retry Factory without saved holdout results' output &&
                    jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null
                exit $?
                ;;
        esac
        if [[ "$production_case" == holdout-retry-replaced || "$production_case" == holdout-retry-extra-newline ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                ! -e retry-prompt && ! -e reported && ! -e "$run_dir/holdout-results-before-retry-1.md" ]] || exit 1
            grep -Fq 'Cannot retry Factory with changed holdout results' output || exit 1
            jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null || exit 1
            if [[ "$production_case" == holdout-retry-replaced ]]; then
                cmp -s "$run_dir/holdout-results.md" <(printf '%s\n' 'Replacement evaluation')
            else
                cmp -s "$run_dir/holdout-results.md" <(cat first-holdout-reply && printf '\n')
            fi
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-scenarios-* ||
              "$production_case" == holdout-retry-archive-visible-* ]]; then
            scenario_partition=holdout
            [[ "$production_case" != holdout-retry-archive-visible-* ]] || scenario_partition=visible
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            if [[ "$rc" != 1 || $(wc -l < implementation-calls) -ne 1 ||
                  -e retry-prompt || -e reported ]]; then
                printf 'Expected one dispatch and no report, got %s dispatches and exit %s\n' \
                    "$(wc -l < implementation-calls)" "$rc" >&2
                exit 1
            fi
            grep -Fq "Cannot retry Factory with missing or changed saved $scenario_partition scenarios" output &&
                cmp -s "$run_dir/holdout-results.md" first-holdout-reply &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply &&
                jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null || exit 1
            if [[ "$production_case" == *-replaced ]]; then
                cmp -s "$run_dir/scenarios-$scenario_partition.md" <(printf '%s\n' 'Updated during archive publication')
            else
                [[ ! -e "$run_dir/scenarios-$scenario_partition.md" ]]
            fi
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-spec-* ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                ! -e retry-prompt && ! -e reported ]] &&
                grep -Fq 'Cannot retry Factory with a missing or changed saved specification' output &&
                cmp -s "$run_dir/holdout-results.md" first-holdout-reply &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply &&
                jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null || exit 1
            if [[ "$production_case" == holdout-retry-archive-spec-replaced ]]; then
                cmp -s "$run_dir/spec.md" <(printf '%s\n' 'Updated during archive publication')
            else
                [[ ! -e "$run_dir/spec.md" ]]
            fi
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-source-changed ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                ! -e retry-prompt && ! -e reported ]] &&
                grep -Fq 'Cannot retry Factory with changed holdout results' output &&
                cmp -s "$run_dir/holdout-results.md" <(printf '%s\n' 'Updated during archive publication') &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply &&
                jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-quality-* ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            if [[ "$rc" != 1 || $(wc -l < implementation-calls) -ne 1 ||
                  -e retry-prompt || -e reported ]]; then
                printf 'Expected one dispatch and no report, got %s dispatches and exit %s\n' \
                    "$(wc -l < implementation-calls)" "$rc" >&2
                exit 1
            fi
            grep -Fq 'Cannot retry Factory without the original specification quality scorecard' output &&
                cmp -s "$run_dir/holdout-results.md" first-holdout-reply &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply &&
                jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null || exit 1
            if [[ "$production_case" == holdout-retry-archive-quality-replaced ]]; then
                cmp -s "$run_dir/nqs-scores.json" <(printf '%s\n' '{"replacement":true}')
            else
                [[ ! -e "$run_dir/nqs-scores.json" ]]
            fi
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-score-* ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                ! -e retry-prompt && ! -e reported ]] &&
                grep -Fq 'Cannot retry Factory with a missing or changed satisfaction scorecard' output &&
                cmp -s "$run_dir/holdout-results.md" first-holdout-reply &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply || exit 1
            if [[ "$production_case" == holdout-retry-archive-score-replaced ]]; then
                cmp -s "$run_dir/satisfaction-scores.json" <(printf '%s\n' '{"replacement":true}')
            else
                [[ ! -e "$run_dir/satisfaction-scores.json" ]]
            fi
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-session-* ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            [[ "$rc" == 1 && $(wc -l < implementation-calls) -eq 1 &&
                ! -e retry-prompt && ! -e reported ]] &&
                grep -Fq 'Cannot retry Factory without the original initialized session' output &&
                cmp -s "$run_dir/holdout-results.md" first-holdout-reply &&
                cmp -s "$run_dir/holdout-results-before-retry-1.md" first-holdout-reply &&
                jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null
            exit $?
        fi
        if [[ "$production_case" == holdout-retry-archive-* ]]; then
            run_dirs=(.octo/factory/factory-*)
            run_dir=${run_dirs[0]}
            if [[ "$rc" != 1 || $(wc -l < implementation-calls) -ne 1 ||
                  -e retry-prompt || -e reported ]] ||
                ! grep -Fq 'Could not archive the previous holdout results' output ||
                ! cmp -s first-holdout-reply "$run_dir/holdout-results.md" ||
                ! jq -e '.verdict == "FAIL"' "$run_dir/satisfaction-scores.json" >/dev/null; then
                printf '%s\n' 'Factory lost evidence or started remediation after archival failed' >&2
                exit 1
            fi
            archive="$run_dir/holdout-results-before-retry-1.md"
            case "$production_case" in
                holdout-retry-archive-exists|holdout-retry-archive-late-file)
                    [[ "$(<"$archive")" == 'earlier archive' ]] || exit 1
                    ;;
                holdout-retry-archive-late-directory)
                    [[ -d "$archive" && ! -e "$archive/holdout-results.md" ]] || exit 1
                    ;;
                *) [[ ! -e "$archive" ]] || exit 1 ;;
            esac
            exit 0
        fi
        if [[ "$production_case" == holdout-retry-* ]]; then
            [[ $(wc -l < implementation-calls) -eq 2 && ! -e stale-holdout ]] || exit 1
            grep -Fq '**Verdict:** FAIL' retry-prompt || exit 1
            archive=$(find .octo/factory -name holdout-results-before-retry-1.md -type f)
            cmp -s first-holdout-reply "$archive" || exit 1
            current=${archive%/*}/holdout-results.md
            if [[ "$production_case" == holdout-retry-failed ]]; then
                [[ "$rc" != 0 && ! -e reported && ! -e "$current" &&
                   -z $(find .octo/factory -name satisfaction-scores.json -type f) ]]
            else
                [[ "$rc" == 0 && -e reported ]] && grep -Fq '**Verdict:** PASS' "$current"
            fi
            exit $?
        fi
        if [[ "$production_case" == score-only-multi-holdout ]]; then
            [[ $(grep -Ec '^### Scenario [0-9]+:' evaluator-prompt) == 4 ]] || exit 1
            if [[ "$rc" == 0 || -e scorers-tried || -e reported ]]; then
                printf 'Summary-only multi-scenario holdout advanced to satisfaction or reporting (status %s)\n' "$rc" >&2
                exit 1
            fi
            [[ -e implemented ]] || exit 1
            grep -Fq 'Multiple holdout scenarios require one verdict per scenario' output || exit 1
            rejected_result=$(find .octo/factory -name holdout-rejected.md -type f)
            cmp -s <(printf '%s\n' 'Score: 1.00') "$rejected_result" || exit 1
            [[ ! -e "${rejected_result%/*}/holdout-results.md" ]] || exit 1
            [[ -z $(find .octo/factory -name satisfaction-scores.json -type f) ]] || exit 1
            exit 0
        fi
        if [[ "$production_case" == failed-all ]]; then
            [[ "$rc" != 0 && ! -e implemented && ! -e reported && ! -e evaluator-prompt ]] || exit 1
            [[ "$(cat generators-tried)" == $'codex\nagy\nclaude' ]] || exit 1
            exit 0
        fi
        if [[ "$production_case" == oversize ]]; then
            [[ "$rc" != 0 && -e implemented && ! -e reported && ! -e transport-accepted && "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] || exit 1
            exit 0
        fi
        if [[ "$production_case" == scoring-* && "$production_case" != scoring-fallback && "$production_case" != scoring-markdown ]]; then
            [[ "$rc" != 0 && -e implemented && -e evaluator-prompt && ! -e reported ]] || exit 1
            [[ -z $(find .octo/factory -name satisfaction-scores.json -type f) ]] || exit 1
            case "$production_case" in
                scoring-failed|scoring-empty|scoring-whitespace) [[ "$(cat scorers-tried)" == $'claude-sonnet\nclaude' ]] ;;
                scoring-retry-malformed)
                    [[ "$(cat scorers-tried)" == $'claude-sonnet\nclaude-sonnet' && ! -e stale-score && $(wc -l < implementation-calls) -eq 2 ]]
                    ;;
                *) [[ "$(cat scorers-tried)" == claude-sonnet ]] ;;
            esac || exit 1
            exit 0
        fi
        if [[ "$production_case" == scoring-fallback ]]; then
            [[ "$(cat scorers-tried)" == $'claude-sonnet\nclaude' ]] || exit 1
        fi
        [[ "$rc" == 0 && -e implemented && -e reported ]] || exit 1
        scores=$(find .octo/factory -name satisfaction-scores.json -type f)
        python3 - "$scores" "$production_case" <<'PYPRODUCTION'
import json, pathlib, re, sys
scores_path = pathlib.Path(sys.argv[1])
score = json.loads(scores_path.read_text())
assert score["holdout_pass_rate"] == 1 and score["verdict"] == ("FAIL" if sys.argv[2] == "scoring-markdown" else "PASS"), score
if sys.argv[2] == "scoring-markdown":
    assert all(score[key] == 0.75 for key in ("behavior_coverage", "constraint_adherence", "quality")), score
    assert score["composite"] == 0.8125, score
run = scores_path.parent
ids = lambda s: re.findall(r"^### Scenario (\d+):", s, re.M)
all_ids = ids((run / "scenarios-all.md").read_text())
count = 20 if sys.argv[2] in ("dual-provider", "scoring-fallback", "scoring-markdown") else 10
assert all_ids == list(map(str, range(1, count + 1))), all_ids
if sys.argv[2] in ("failed-primary", "failed-supplement", "failed-both", "whitespace-all"):
    scenarios = (run / "scenarios-all.md").read_text()
    accepted = {"failed-primary": "agy", "failed-supplement": "codex", "failed-both": "claude", "whitespace-all": "claude"}[sys.argv[2]]
    assert set(re.findall(r"END-CASE-([a-z]+)-", scenarios)) == {accepted}, scenarios
    expected_calls = "codex\nagy\n" + ("claude\n" if accepted == "claude" else "")
    assert pathlib.Path("generators-tried").read_text() == expected_calls
holdout = (run / "scenarios-holdout.md").read_text()
prompt = pathlib.Path("evaluator-prompt").read_text()
assert ids(holdout) == ids(prompt), (ids(holdout), ids(prompt))
assert holdout.strip() in prompt
if sys.argv[2] == "long-holdout":
    assert len(holdout) > 8000 and "END-CASE-codex-8" in prompt
PYPRODUCTION
    ); then test_pass; else test_fail "$production_case lost scenario identity or evaluator input"; fi
done

for case_format in same extra-space spaced-separator blank-before-body mixed-line-endings; do
    test_case "Factory stops before implementation when generated cases repeat ($case_format)"
    if (
        mkdir -p "$TEST_TMP_DIR/duplicate-generated-case-$case_format" && cd "$TEST_TMP_DIR/duplicate-generated-case-$case_format" || exit 1
        printf '## Purpose\nRecord an audit log.\n## Behaviors\nStore the event.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=''
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        run_agent_sync() {
            case "$1:$4" in
                codex:qa-engineer)
                    printf '### Scenario 1: Store an event\nGiven a valid event.\nThen persist it.\n\n'
                    printf '### Scenario 2: Reject an invalid event\nGiven invalid input, reject it.\n'
                    ;;
                agy:qa-engineer)
                    case "$case_format" in
                        same) printf '### Scenario 7: Store an event\n' ;;
                        extra-space) printf '### Scenario 7:  Store an event\n' ;;
                        spaced-separator) printf '### Scenario 7 :\tStore an event  \n' ;;
                        blank-before-body) printf '### Scenario 7: Store an event\n\n \t\n' ;;
                        mixed-line-endings)
                            printf '### Scenario 7: Store an event\r\nGiven a valid event.\r\nThen persist it.\r\n'
                            return
                            ;;
                    esac
                    printf 'Given a valid event.\nThen persist it.\n'
                    ;;
                *) return 42 ;;
            esac
        }
        embrace_full_workflow() { touch implemented; return 42; }
        status=0
        factory_run spec.md 0.60 0 true > output 2>&1 || status=$?
        runs=(.octo/factory/factory-*)
        [[ "$status" == 1 && ! -e implemented && ${#runs[@]} == 1 &&
           ! -e "${runs[0]}/scenarios-visible.md" && ! -e "${runs[0]}/scenarios-holdout.md" ]] &&
            [[ $(grep -Ec '^### Scenario [0-9]+[[:blank:]]*:[[:blank:]]+Store an event[[:space:]]*$' "${runs[0]}/scenarios-all.md") == 2 ]] &&
            grep -Fq 'Factory scenario repeats an earlier case' output || exit 1
        if [[ "$case_format" == mixed-line-endings ]]; then
            grep -Fxq $'Given a valid event.\r' "${runs[0]}/scenarios-all.md"
        fi
    ); then test_pass; else test_fail 'Factory split repeated cases into blind evidence'; fi
done

test_case "Factory can split cases with the same title and distinct test bodies"
if (
    run_dir="$TEST_TMP_DIR/shared-case-title"
    mkdir -p "$run_dir" || exit 1
    printf '### Scenario 1: Store an event\nGiven a valid event, persist it.\n\n### Scenario 2: Store an event\nGiven invalid input, reject it.\n' \
        > "$run_dir/scenarios-all.md" || exit 1
    split_holdout_scenarios "$run_dir/scenarios-all.md" "$run_dir" 0.50 &&
        grep -Fxq 'Given a valid event, persist it.' "$run_dir/scenarios-visible.md" &&
        grep -Fxq 'Given invalid input, reject it.' "$run_dir/scenarios-holdout.md"
); then test_pass; else test_fail 'Factory rejected distinct cases with a shared title'; fi

test_case "scenario generator fails without output when evidence cannot be saved"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    case_dir="$TEST_TMP_DIR/generator-write-failure"
    mkdir -p "$case_dir/scenarios-all.md"
    printf '# Fixture spec\n' > "$case_dir/spec.md"
    run_agent_sync() { printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n'; }
    rc=0
    result=$(generate_factory_scenarios "$case_dir/spec.md" "$case_dir" 2> "$case_dir/errors") || rc=$?
    [[ "$rc" == 1 && -z "$result" ]]
); then test_pass; else test_fail 'generator reported unsaved scenario evidence'; fi


for scenario_archive in unchanged replaced missing visible-replaced visible-extra-newline holdout-replaced; do
    test_case "Factory uses the scenario partitions produced by this run ($scenario_archive)"
    if (
        case_dir="$TEST_TMP_DIR/generated-scenarios-$scenario_archive"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nTest a saved scenario list.\n## Behaviors\nKeep the original test cases.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        assess_spec_maturity() { printf 'Mature|6|{}\n'; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        log() {
            printf '%s\n' "$*" >&2
            if [[ "$*" == 'INFO Scenarios generated and saved to '* ]]; then
                case "$scenario_archive" in
                    replaced)
                        printf '### Scenario 1: replacement\nCheck a different case.\n### Scenario 2: second\nKeep this case.\n' \
                            > "$run_dir/scenarios-all.md"
                        ;;
                    missing) rm -- "$run_dir/scenarios-all.md" ;;
                esac
            elif [[ "$*" == 'INFO Split complete: '* ]]; then
                case "$scenario_archive" in
                    visible-replaced)
                        printf '### Scenario 1: replacement\nCheck a different case.\n' > "$run_dir/scenarios-visible.md"
                        ;;
                    visible-extra-newline) printf '\n' >> "$run_dir/scenarios-visible.md" ;;
                    holdout-replaced)
                        printf '### Scenario 9: replacement\nCheck a different blind case.\n' > "$run_dir/scenarios-holdout.md"
                        ;;
                esac
            fi
        }
        run_agent_sync() {
            case "$1:$4" in
                codex:qa-engineer)
                    printf '### Scenario 1: original\nCheck the original case.\n### Scenario 2: second\nKeep this case.\n'
                    ;;
                *:qa-reviewer) printf 'Score: 1\n' ;;
                *:evaluator) printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n' ;;
                *) return 42 ;;
            esac
        }
        embrace_full_workflow() { printf '%s\n' "$1" > implementation-input; }
        rc=0
        factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        saved_run="${run_dirs[0]}"
        if [[ "$scenario_archive" == unchanged ]]; then
            [[ "$rc" == 0 && -s "$saved_run/factory-report.md" ]] &&
                grep -Fq '### Scenario 1: original' implementation-input || { cat output >&2; exit 1; }
        elif [[ "$scenario_archive" == holdout-replaced ]]; then
            [[ "$rc" == 1 && ! -e implementation-input && ! -e "$saved_run/factory-report.md" ]] &&
                grep -Fq '### Scenario 9: replacement' "$saved_run/scenarios-holdout.md" &&
                grep -Fq 'Saved Factory holdout scenarios are missing or changed' output || { cat output >&2; exit 1; }
        elif [[ "$scenario_archive" == visible-* ]]; then
            [[ "$rc" == 1 && ! -e implementation-input && ! -e "$saved_run/factory-report.md" ]] &&
                [[ -s "$saved_run/scenarios-visible.md" && -s "$saved_run/scenarios-holdout.md" ]] &&
                grep -Fq 'Saved visible Factory scenarios are missing or changed' output || { cat output >&2; exit 1; }
        else
            [[ "$rc" == 1 && ! -e implementation-input &&
               ! -e "$saved_run/scenarios-visible.md" && ! -e "$saved_run/scenarios-holdout.md" &&
               ! -e "$saved_run/factory-report.md" ]] &&
                jq -e '.status == "initialized"' "$saved_run/session.json" >/dev/null &&
                grep -Fq 'Saved Factory scenarios are missing or changed' output || { cat output >&2; exit 1; }
        fi
    ); then
        test_pass
    else
        test_fail 'Factory used an unverified scenario archive or rejected valid generation'
    fi
done


for lost_spec in missing empty missing-on-retry missing-before-retry blank-before-retry changed-before-retry newline-before-retry; do
    test_case "Factory stops work for invalid saved spec evidence $lost_spec"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        mkdir -p "$TEST_TMP_DIR/spec-$lost_spec" && cd "$TEST_TMP_DIR/spec-$lost_spec" || exit 1
        printf '# Specification\n\n## Behaviors\nPreserve the evidence.\n' > original.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        assess_spec_maturity() { echo 'Mature|6|{}'; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() { printf '%s\n' called >> implementation-calls; }
        python3() {
            command python3 "$@" || return "$?"
            # Change the archive after the first score is saved, before retry admission.
            if [[ $# == 5 && "$5" == "${run_dir:-.}/satisfaction-scores.json" ]]; then
                case "$lost_spec" in
                    missing-before-retry) rm -- "$run_dir/spec.md" ;;
                    blank-before-retry) printf '\n' > "$run_dir/spec.md" ;;
                    newline-before-retry) printf '\n' >> "$run_dir/spec.md" ;;
                    changed-before-retry)
                        printf '## Behaviors\nImplement a different request.\n' > "$run_dir/spec.md" ;;
                esac
            fi
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer)
                    case "$lost_spec" in
                        missing) rm -- "$run_dir/spec.md" || return 1 ;;
                        empty) : > "$run_dir/spec.md" || return 1 ;;
                        missing-on-retry)
                            if [[ -f scoring-calls ]]; then rm -- "$run_dir/spec.md" || return 1; fi
                            ;;
                    esac
                    printf 'Score: 1\n'
                    ;;
                evaluator)
                    printf '%s\n' called >> scoring-calls
                    printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                    ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run original.md 0.20 1 true > output 2>&1 || rc=$?
        test_run_dir=(.octo/factory/*)
        if [[ "$lost_spec" == *-before-retry ]]; then
            if [[ "$rc" != 1 || "$(<implementation-calls)" != called ||
                  "$(<scoring-calls)" != called ]] ||
                [[ ! -s "${test_run_dir[0]}/satisfaction-scores.json" ||
                   ! -s "${test_run_dir[0]}/holdout-results.md" ||
                   -e "${test_run_dir[0]}/holdout-results-before-retry-1.md" ||
                   -e "${test_run_dir[0]}/factory-report.md" ||
                   -n ${OCTOPUS_FACTORY_MODE+x} || -n ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] ||
                ! grep -Fq 'Cannot retry Factory with a missing or changed saved specification' output; then
                printf 'Factory returned %s after %s implementation calls\n' "$rc" "$(wc -l < implementation-calls)" >&2
                cat output >&2
                exit 1
            fi
            exit 0
        fi
        expected_calls=''
        [[ "$lost_spec" != missing-on-retry ]] || expected_calls=called
        actual_calls=''
        if [[ -f scoring-calls ]]; then actual_calls=$(<scoring-calls); fi
        [[ "$rc" == 1 && "$actual_calls" == "$expected_calls" &&
           ! -e "${test_run_dir[0]}/holdout-results.md" &&
           ! -e "${test_run_dir[0]}/satisfaction-scores.json" &&
           ! -e "${test_run_dir[0]}/factory-report.md" &&
           -z ${OCTOPUS_FACTORY_MODE+x} && -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] &&
            jq -e '.status == "initialized"' "${test_run_dir[0]}/session.json" >/dev/null &&
            grep -Fq 'Cannot continue holdout evaluation without the saved Factory specification' output || {
                printf 'Factory returned %s with evaluator calls %q\n' "$rc" "$actual_calls" >&2
                cat output >&2
                exit 1
            }
    ); then test_pass; else test_fail "Factory tried to score satisfaction despite saved spec state: $lost_spec"; fi
done

for scoring_case in initial:removed retry:replaced publication:removed publication:replaced \
                    quality:initial:removed quality:retry:replaced quality:publication:removed \
                    holdout:initial:removed holdout:retry:replaced holdout:publication:removed \
                    holdout:publishing:removed holdout:publishing:replaced holdout:publishing:preserve \
                    holdout:publishing:remove-after-rename holdout:publishing:preserve-after-rename \
                    holdout:publishing:newer-after-rename; do
    test_case "Factory stops satisfaction scoring when admitted evidence changes ($scoring_case)"
    if (
        case_dir="$TEST_TMP_DIR/satisfaction-evidence-${scoring_case//:/-}"
        artifact=session.json
        diagnostic='Factory initialized session changed'
        if [[ "$scoring_case" == quality:* ]]; then
            artifact=nqs-scores.json
            diagnostic='Factory specification quality scorecard changed'
            scoring_case=${scoring_case#quality:}
        elif [[ "$scoring_case" == holdout:* ]]; then
            artifact=holdout-results.md
            diagnostic='Factory holdout evaluation changed'
            scoring_case=${scoring_case#holdout:}
        fi
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nCheck satisfaction evidence.\n## Behaviors\nPreserve the session.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        display_workflow_cost_estimate() { return 0; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            if [[ "$1" == '## Factory Mode: Remediation Pass'* ]]; then
                touch remediation
            fi
        }
        awk() {
            if [[ "$scoring_case" == publication:* && "${2:-}" == behavior=* ]]; then
                local run_dirs=(.octo/factory/*)
                if [[ "$scoring_case" == publication:removed ]]; then
                    rm -- "${run_dirs[0]}/$artifact" || return 42
                else
                    printf '{"status":"completed"}\n' > replacement.json || return 42
                    cp -- replacement.json "${run_dirs[0]}/$artifact" || return 42
                fi
            fi
            command awk "$@"
        }
        python3() {
            if [[ "$scoring_case" == publishing:* && "$#" -ge 5 &&
                  "$3" == *os.replace* && "$5" == */satisfaction-scores.json ]]; then
                local evidence="${5%/*}/$artifact"
                if [[ "$scoring_case" == publishing:*-after-rename ]]; then
                    if [[ "$scoring_case" != publishing:remove-after-rename ]]; then
                        printf '%s\n' '{"previous":true}' > previous-scorecard &&
                            command cp -- previous-scorecard "$5" || return 42
                    fi
                    local replace_hook='
import os
import sys
fixture_case = sys.argv.pop()
replace = os.replace
def replace_then_remove_reply(source, destination, **kwargs):
    replace(source, destination, **kwargs)
    directory = kwargs.get("dst_dir_fd")
    holdout = os.path.join(os.path.dirname(destination), "holdout-results.md")
    os.unlink(holdout, dir_fd=directory)
    if fixture_case == "publishing:newer-after-rename":
        newer = destination + ".newer"
        descriptor = os.open(newer, os.O_WRONLY | os.O_CREAT, 0o600, dir_fd=directory)
        with os.fdopen(descriptor, "w", encoding="utf-8") as scorecard:
            scorecard.write("newer scorecard\n")
        replace(newer, destination, **kwargs)
os.replace = replace_then_remove_reply
'
                    command python3 "$1" "$2" "$replace_hook$3" "${@:4}" "$scoring_case"
                    return $?
                elif [[ "$scoring_case" == publishing:preserve ]]; then
                    printf '%s\n' '{"previous":true}' > previous-scorecard &&
                        command cp -- previous-scorecard "$5" && rm -- "$evidence" || return 42
                elif [[ "$scoring_case" == publishing:removed ]]; then
                    rm -- "$evidence" || return 42
                else
                    printf '%s\n' 'Replacement evaluation' > replacement.json &&
                        cp -- replacement.json "$evidence.next" &&
                        mv -- "$evidence.next" "$evidence" || return 42
                fi
            fi
            command python3 "$@"
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer) printf 'Score: 1\n' ;;
                evaluator)
                    local attempt=initial run_dirs=(.octo/factory/*)
                    [[ ! -e remediation ]] || attempt=retry
                    printf '%s:%s\n' "$attempt" "$1" >> events
                    if [[ "$scoring_case:$attempt:$1" == initial:removed:initial:claude-sonnet ]]; then
                        rm -- "${run_dirs[0]}/$artifact" || exit 42
                        return 1
                    fi
                    if [[ "$scoring_case:$attempt" == retry:replaced:retry ]]; then
                        printf '{"status":"completed"}\n' > replacement.json || exit 42
                        cp -- replacement.json "${run_dirs[0]}/$artifact" || exit 42
                    fi
                    printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                    ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run spec.md 0.20 1 false > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        expected=initial:claude-sonnet
        if [[ "$scoring_case" == retry:* ]]; then
            expected+=$'\nretry:claude-sonnet'
            [[ -s "${run_dirs[0]}/holdout-results-before-retry-1.md" ]] || exit 1
        fi
        if [[ "$scoring_case" == *:replaced ]]; then
            cmp -s -- replacement.json "${run_dirs[0]}/$artifact" || exit 1
        else
            [[ ! -e "${run_dirs[0]}/$artifact" ]] || exit 1
        fi
        if [[ "$scoring_case" == publishing:preserve || "$scoring_case" == publishing:preserve-after-rename ]]; then
            cmp -s -- previous-scorecard "${run_dirs[0]}/satisfaction-scores.json" || exit 1
        elif [[ "$scoring_case" == publishing:newer-after-rename ]]; then
            grep -qxF 'newer scorecard' "${run_dirs[0]}/satisfaction-scores.json" || exit 1
        else
            [[ ! -e "${run_dirs[0]}/satisfaction-scores.json" ]] || exit 1
        fi
        if [[ "$rc" != 1 || "$(<events)" != "$expected" ||
              -e "${run_dirs[0]}/factory-report.md" ||
              -n ${OCTOPUS_FACTORY_MODE+x} || -n ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]]; then
            cat events output >&2
            exit 1
        fi
        if compgen -G "${run_dirs[0]}/.satisfaction-scores.*" >/dev/null; then
            printf 'Factory left staged scorecard files after rejected publication\n' >&2
            exit 1
        fi
        if [[ "$scoring_case" == publication:* ]]; then
            [[ ! -e remediation ]] &&
                { [[ "$artifact" == holdout-results.md ]] || [[ -s "${run_dirs[0]}/holdout-results.md" ]]; } &&
                grep -Fq "$diagnostic before satisfaction scorecard publication" output
        elif [[ "$scoring_case" == publishing:* ]]; then
            [[ ! -e remediation ]] && grep -Fq "$diagnostic during satisfaction scorecard publication" output
        else
            grep -Fq "$diagnostic during satisfaction scoring" output
        fi
    ); then test_pass; else test_fail "Factory continued satisfaction scoring after admitted evidence changed"; fi
done

for absent_score in missing empty; do
    test_case "satisfaction scorer returns for $absent_score validated score"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/scorer-$absent_score"
        mkdir -p "$case_dir"
        run_agent_sync() { touch "$case_dir/provider-called"; }
        rc=0
        if [[ "$absent_score" == missing ]]; then
            score_satisfaction "$case_dir" 0.90 > "$case_dir/output" 2>&1 || rc=$?
        else
            score_satisfaction "$case_dir" 0.90 '' > "$case_dir/output" 2>&1 || rc=$?
        fi
        [[ "$rc" == 1 && ! -e "$case_dir/provider-called" && ! -e "$case_dir/satisfaction-scores.json" ]]
    ); then test_pass; else test_fail "scorer terminated its caller for $absent_score input"; fi
done

test_case "failed satisfaction publication retains the previous scorecard"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    case_dir="$TEST_TMP_DIR/satisfaction-publication"
    mkdir -p "$case_dir" && cd "$case_dir" || exit 1
    printf '## Purpose\nCheck the output.\n' > spec.md
    run_agent_sync() {
        printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
    }
    score_satisfaction "$case_dir" 0.90 0.5 >/dev/null || exit 1
    cp satisfaction-scores.json previous.json || exit 1
    printf() {
        if [[ "$#" == 2 && "$1" == '%s\n' && "$2" == $'{\n  "behavior_coverage": '* ]]; then
            # Fail at the redirected write after emitting an incomplete scorecard.
            touch write-attempted || return 2
            builtin printf '%s' '{"behavior_coverage":' || return 2
            return 42
        fi
        builtin printf "$@"
    }
    rc=0
    result=$(score_satisfaction "$case_dir" 0.90 1 2>errors) || rc=$?
    unset -f printf
    [[ "$rc" == 1 && -z "$result" && -e write-attempted ]] || exit 1
    grep -Fq 'Could not save satisfaction scorecard' errors || exit 1
    cmp -s previous.json satisfaction-scores.json &&
        ! compgen -G "$case_dir/.satisfaction-scores.*" >/dev/null &&
        score_satisfaction "$case_dir" 0.90 1 >/dev/null &&
        jq -e '.verdict == "PASS" and .holdout_pass_rate == 1' satisfaction-scores.json >/dev/null
); then test_pass; else test_fail "failed publication changed an existing scorecard or prevented retry"; fi

for scoring_case in primary fallback oversize reserved-marker marker-lookalike; do
    test_case "satisfaction scoring requires the full saved specification: $scoring_case"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        case_dir="$TEST_TMP_DIR/satisfaction-$scoring_case"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        constraint='The audit log must survive a restart.'
        case "$scoring_case" in
            reserved-marker)
                constraint="The audit log records $(octo_protect_json_contract 'fixture')"
                [[ "$(octo_strip_json_contract_markers "$constraint")" != "$constraint" ]] || exit 1
                ;;
            marker-lookalike)
                constraint='The audit log records [[OCTOPUS_TRUSTED_JSON_CONTRACT_BEGIN:example]].'
                ;;
        esac
        printf '## Purpose\nTest the audit log.\n%04500d\n## Constraints\n%s\n' 0 "$constraint" > spec.md
        OCTOPUS_OVERSIZE_STRATEGY=truncate
        get_provider_context_limit() { echo 600; }
        get_role_budget_proportion() { echo 100; }
        record_oversize_event() { :; }
        write_agent_status() { :; }
        octo_context_budget_warning() { :; }
        run_agent_sync() {
            printf '%s\n' "$1" >> attempts
            printf '%s\n' "$2" > "$1-prompt"
            if [[ "$scoring_case" == oversize ]]; then
                enforce_context_budget "$2" "$4" "$1" factory fixture-seat >/dev/null || return "$?"
                touch transported
            fi
            [[ "$scoring_case:$1" != fallback:claude-sonnet ]] || return 42
            printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
        }
        status=0
        score_satisfaction . 0.90 1 > result 2> errors || status=$?
        [[ "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] || exit 1
        case "$scoring_case" in
            primary|marker-lookalike)
                [[ "$status" == 0 && -s satisfaction-scores.json && "$(<attempts)" == claude-sonnet ]] &&
                    grep -Fxq "$constraint" claude-sonnet-prompt
                ;;
            fallback)
                [[ "$status" == 0 && -s satisfaction-scores.json && "$(<attempts)" == $'claude-sonnet\nclaude' ]] &&
                    grep -Fxq "$constraint" claude-sonnet-prompt && grep -Fxq "$constraint" claude-prompt
                ;;
            oversize)
                [[ "$status" != 0 && ! -e satisfaction-scores.json && ! -e transported &&
                   "$(<attempts)" == $'claude-sonnet\nclaude' ]] &&
                    grep -Fq 'Satisfaction evaluation failed from all providers' errors
                ;;
            reserved-marker)
                [[ "$status" != 0 && ! -e satisfaction-scores.json && ! -e attempts ]] &&
                    grep -Fq 'reserved dispatch markers' errors
                ;;
        esac
    ); then test_pass; else test_fail "satisfaction scoring omitted a constraint or sent a truncated prompt"; fi
done

for scoring_case in capped-stock capped-configured capped-chain persistence-failure changed-spec; do
    test_case "satisfaction scoring retries only eligible capped replies: $scoring_case"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/satisfaction-retry-$scoring_case"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        expected_spec=$'## Purpose\nCheck the output.\n'
        printf '%s' "$expected_spec" > spec.md
        OCTOPUS_PROVIDERS_CONFIG="$PWD/providers.json"
        if [[ "$scoring_case" != capped-stock ]]; then
            OCTOPUS_FACTORY_SATISFACTION_AGENT=claude-sonnet
            printf '%s\n' '{"routing":{"fallbackChains":{"factory":[{"provider":"codex"}]}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        fi
        run_agent_sync() {
            printf '%s\n' "$1" >> attempts
            if [[ "$1" == claude-sonnet ]]; then
                case "$scoring_case" in
                    persistence-failure) return 74 ;;
                    changed-spec) printf '\nChanged specification.\n' >> spec.md ;;
                esac
                printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                return 65
            fi
            [[ "$scoring_case" != capped-chain ]] || return 65
            printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
        }
        status=0
        score_satisfaction . 0.90 1 "$expected_spec" > result 2> errors || status=$?
        case "$scoring_case" in
            capped-configured)
                [[ "$status" == 0 && "$(<attempts)" == $'claude-sonnet\ncodex' && "$(<result)" == '1|PASS' ]] &&
                    jq -e '.composite == 1 and .verdict == "PASS"' satisfaction-scores.json >/dev/null
                ;;
            capped-chain)
                [[ "$status" == 1 && "$(<attempts)" == $'claude-sonnet\ncodex' && ! -s result && ! -e satisfaction-scores.json ]]
                ;;
            *)
                [[ "$status" == 1 && "$(<attempts)" == claude-sonnet && ! -s result && ! -e satisfaction-scores.json ]]
                ;;
        esac
    ); then test_pass; else test_fail "unexpected satisfaction retry for $scoring_case"; fi
done

test_case "Factory rejects a reserved marker before contacting a provider"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    mkdir -p "$TEST_TMP_DIR/archived-marker" && cd "$TEST_TMP_DIR/archived-marker" || exit 1
    printf '## Purpose\nRecord an audit log.\n## Behaviors\nStore the event.\n## Constraints\nKeep this exact record:\n%s\n' \
        "$(octo_protect_json_contract 'fixture')" > spec.md
    _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
    OCTOPUS_FACTORY_SATISFACTION_TARGET=''
    run_agent_sync() { touch provider-called; return 42; }
    status=0
    factory_run spec.md 0.20 0 true > output 2>&1 || status=$?
    archives=(.octo/factory/*/spec.md)
    [[ "$status" != 0 && ! -e provider-called && ${#archives[@]} == 1 ]] &&
        cmp -s spec.md "${archives[0]}" &&
        [[ ! -e "${archives[0]%/*}/session.json" ]] &&
        grep -Fq 'reserved dispatch markers' output
); then test_pass; else test_fail 'Factory used a specification that dispatch would alter'; fi

test_case "Factory publishes no specification when the archive copy is interrupted"
if (
    mkdir -p "$TEST_TMP_DIR/short-spec-copy" && cd "$TEST_TMP_DIR/short-spec-copy" || exit 1
    printf '## Purpose\nRecord an audit log.\n## Behaviors\nStore the event.\n' > spec.md
    cp() {
        if [[ "$#" == 3 && "$1" == -- && "$2" == spec.md ]]; then
            printf 'partial spec\n' > "$3" || return 1
            touch copy-attempted || return 1
            return 42
        fi
        command cp "$@"
    }
    assess_spec_maturity() { touch assessed; return 1; }
    rc=0
    factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
    runs=(.octo/factory/factory-*)
    [[ "$rc" == 1 && -f copy-attempted && ! -e assessed && -d "${runs[0]}" ]] || exit 1
    grep -Fq 'Could not save Factory spec' output || exit 1
    [[ -z "$(find "${runs[0]}" -mindepth 1 -print -quit)" ]] || exit 1
    unset -f cp
    _factory_archive_spec spec.md "${runs[0]}/spec.md" &&
        cmp -s spec.md "${runs[0]}/spec.md"
); then test_pass; else test_fail 'a failed copy left saved evidence or blocked retry'; fi

test_case "Factory preserves an archive published while the specification is copied"
if (
    mkdir -p "$TEST_TMP_DIR/spec-copy-race/run" && cd "$TEST_TMP_DIR/spec-copy-race" || exit 1
    printf 'new specification\n' > spec.md
    cp() {
        command cp "$@" || return 1
        printf 'previously published specification\n' > run/spec.md || return 1
        touch concurrent-publish
    }
    rc=0
    _factory_archive_spec spec.md run/spec.md 2> errors || rc=$?
    [[ "$rc" == 1 && -f concurrent-publish ]] &&
        grep -Fxq 'previously published specification' run/spec.md &&
        grep -Fq 'Could not save Factory spec' errors &&
        [[ -z "$(find run -mindepth 1 ! -name spec.md -print -quit)" ]]
); then test_pass; else test_fail 'Factory accepted or disturbed a concurrently published archive'; fi

test_case "Factory rejects NUL bytes in the saved spec before contacting a provider"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    mkdir -p "$TEST_TMP_DIR/archived-nul" && cd "$TEST_TMP_DIR/archived-nul" || exit 1
    printf '## Purpose\nRecord an audit log.\n## Behaviors\nStore the event.\n## Constraints\nKeep A\000B distinct from AB.\n' > spec.md
    _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
    OCTOPUS_FACTORY_SATISFACTION_TARGET=''
    run_agent_sync() { touch provider-called; return 42; }
    status=0
    factory_run spec.md 0.20 0 true > output 2>&1 || status=$?
    archives=(.octo/factory/*/spec.md)
    [[ "$status" != 0 && ! -e provider-called && ${#archives[@]} == 1 ]] &&
        cmp -s spec.md "${archives[0]}" &&
        [[ ! -e "${archives[0]%/*}/session.json" ]] &&
        grep -Fq 'NUL bytes' output
); then test_pass; else test_fail 'Factory dispatched or recorded metadata for a spec that lost bytes'; fi

test_case "Factory preserves separate evidence for two runs started in the same second"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    cd "$TEST_TMP_DIR" || exit 1
    project_dir="$(pwd -P)/"$'same second\n'
    mkdir -p "$project_dir" && cd "$project_dir" || exit 1
    printf '# First spec\n\n## Behaviors\n### Produce the first artifact\n' > first.md
    printf '# Second spec\n\n## Behaviors\n### Produce the second artifact\n' > second.md
    _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
    OCTOPUS_FACTORY_SATISFACTION_TARGET=''
    date() {
        if [[ "${1:-}" == +%Y%m%d-%H%M%S ]]; then
            printf '20260101-010101\n'
        else
            command date "$@"
        fi
    }
    assess_spec_maturity() { echo 'Mature|6|{}'; }
    score_nlspec_quality() { stub_passing_nqs "$@"; }
    generate_factory_scenarios() {
        printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
            tee "$2/scenarios-all.md"
    }
    embrace_full_workflow() { :; }
    run_agent_sync() {
        case "$4" in
            qa-reviewer) printf 'Score: 1\n' ;;
            evaluator) printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n' ;;
            *) return 42 ;;
        esac
    }
    for spec in first second; do
        show_evidence=false
        [[ "$spec" == second ]] && show_evidence=true
        if ! OCTOPUS_FACTORY_SHOW_EVIDENCE="$show_evidence" factory_run "$spec.md" 0.20 0 true > "$spec-output" 2>&1; then
            cat "$spec-output" >&2
            exit 1
        fi
    done
    for spec in first second; do
        report=$(sed -n 's/.*✓.* Report: //p' "$spec-output")
        [[ -n "$report" && -s "$report" ]] || exit 1
        run_dir="$project_dir/${report%/*}"
        if [[ "$(< "$spec-output")" != *"FACTORY_RUN_DIR=$run_dir" ]]; then
            printf '%s evidence location lost project path bytes\n' "$spec" >&2
            exit 1
        fi
        cmp -s "$spec.md" "$run_dir/spec.md" || {
            printf '%s report points to another run\n' "$spec" >&2
            exit 1
        }
        jq -e '.status == "completed"' "$run_dir/session.json" >/dev/null || exit 1
        if [[ "$spec" == second ]]; then
            evidence=$(cat -- "$run_dir/factory-report.md" "$run_dir/satisfaction-scores.json") || exit 1
            [[ "$(< "$spec-output")" == *"$evidence"* ]] || exit 1
        else
            ! grep -q '^# Dark Factory Report$' "$spec-output" || exit 1
        fi
    done
); then test_pass; else test_fail "same-second Factory runs did not preserve and display their own evidence"; fi

test_case "Factory stops before parsing when its run directory cannot be created"
if (
    mkdir -p "$TEST_TMP_DIR/run-directory-blocked/.octo" &&
        cd "$TEST_TMP_DIR/run-directory-blocked" || exit 1
    printf '# Fixture spec\n' > spec.md
    printf 'existing data\n' > .octo/factory
    assess_spec_maturity() { echo 'Mature|6|{}'; }
    parse_factory_spec() { touch parsed; return 1; }
    _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
    rc=0
    factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
    [[ "$rc" != 0 && ! -e parsed && "$(cat .octo/factory)" == 'existing data' ]] &&
        grep -F 'Could not create Factory run directory' output >/dev/null
); then test_pass; else test_fail "Factory continued to parsing after directory creation failed"; fi

for saved_maturity in skeleton draft; do
    test_case "Factory uses the saved specification for the maturity gate ($saved_maturity)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        mkdir -p "$TEST_TMP_DIR/maturity-$saved_maturity" &&
            cd "$TEST_TMP_DIR/maturity-$saved_maturity" || exit 1
        printf '## Purpose\nOriginal input.\n## Behaviors\nOriginal behavior.\n' > spec.md
        printf '# Replacement specification\n' > replacement.md
        if [[ "$saved_maturity" == draft ]]; then
            printf '## Purpose\nSaved input.\n## Actors\nSaved actor.\n## Behaviors\nSaved behavior.\n' >> replacement.md
        fi
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        cp() {
            if [[ "$#" == 3 && "$1" == -- && "$2" == spec.md ]]; then
                command mv -- replacement.md spec.md || return 1
            fi
            command cp "$@"
        }
        score_nlspec_quality() {
            printf '%s\n' "$1" > scored-spec
            return 1
        }
        rc=0
        factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
        [[ "$rc" == 1 ]] || exit 1
        saved=(.octo/factory/*/spec.md)
        cmp -s spec.md "${saved[0]}" || exit 1
        if [[ "$saved_maturity" == skeleton ]]; then
            grep -Fq 'Spec maturity too low: Skeleton' output &&
                [[ ! -e scored-spec && ! -e "${saved[0]%/*}/session.json" ]]
        else
            [[ "$(cat scored-spec)" == "${saved[0]}" ]] &&
                jq -e '.spec_path == "spec.md" and .maturity.level == "Draft"
                       and .maturity.sections == 3 and .maturity.detail.actors == 1' \
                    "${saved[0]%/*}/session.json" >/dev/null
        fi
    ); then
        test_pass
    else
        test_fail "maturity gate or metadata used source bytes instead of the saved $saved_maturity specification"
    fi
done

for startup_phase in maturity metadata approval ci-handoff; do
    test_case "Factory stops when the saved specification changes during startup ($startup_phase)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        mkdir -p "$TEST_TMP_DIR/startup-$startup_phase" && cd "$TEST_TMP_DIR/startup-$startup_phase" || exit 1
        printf '## Purpose\nOriginal input.\n## Behaviors\nOriginal behavior.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        eval "$(declare -f assess_spec_maturity | sed '1s/^assess_spec_maturity/original_assess_spec_maturity/')"
        eval "$(declare -f parse_factory_spec | sed '1s/^parse_factory_spec/original_parse_factory_spec/')"
        assess_spec_maturity() {
            original_assess_spec_maturity "$@" || return 1
            if [[ "$startup_phase" == maturity ]]; then
                printf '\n## Actors\nChanged after assessment.\n' >> "$1"
            fi
        }
        parse_factory_spec() {
            original_parse_factory_spec "$@" || return 1
            if [[ "$startup_phase" == metadata ]]; then
                printf '\n## Actors\nChanged after metadata was saved.\n' >> "$2/spec.md"
            fi
        }
        score_nlspec_quality() { touch provider-called; return 1; }
        display_workflow_cost_estimate() {
            touch approval-requested || return 1
            if [[ "$startup_phase" == approval ]]; then
                archives=(.octo/factory/*/spec.md)
                printf '\n' >> "${archives[0]}"
            fi
        }
        echo() {
            if [[ "$startup_phase" == ci-handoff && "$*" == *'Satisfaction target: '* ]]; then
                local archives=(.octo/factory/*/spec.md)
                printf '\n' >> "${archives[0]}" || return 1
            fi
            builtin echo "$@"
        }
        ci_mode=false
        [[ "$startup_phase" != ci-handoff ]] || ci_mode=true
        rc=0
        factory_run spec.md 0.20 0 "$ci_mode" > output 2>&1 || rc=$?
        archives=(.octo/factory/*/spec.md)
        [[ "$rc" == 1 && ! -e provider-called && ${#archives[@]} == 1 ]] &&
            grep -Fq 'missing or changed saved specification' output &&
            case "$startup_phase" in
                maturity)
                    grep -Fq 'Changed after assessment' "${archives[0]}" &&
                        [[ ! -e approval-requested && ! -e "${archives[0]%/*}/session.json" ]]
                    ;;
                metadata)
                    grep -Fq 'Changed after metadata was saved' "${archives[0]}" &&
                        [[ ! -e approval-requested && -f "${archives[0]%/*}/session.json" ]]
                    ;;
                approval|ci-handoff)
                    printf '\n' >> spec.md
                    if [[ "$startup_phase" == approval ]]; then
                        [[ -e approval-requested ]] || exit 1
                    else
                        [[ ! -e approval-requested ]] || exit 1
                    fi
                    [[ -f "${archives[0]%/*}/session.json" ]] && cmp -s spec.md "${archives[0]}"
                    ;;
            esac
    ); then
        test_pass
    else
        test_fail "Factory accepted a different specification for startup and scoring"
    fi
done

test_case "Factory keeps using the archived spec if the original changes during scoring"
if (
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
    mkdir -p "$TEST_TMP_DIR/spec-snapshot" && cd "$TEST_TMP_DIR/spec-snapshot" || exit 1
    printf '## Purpose\nOriginal specification text\n## Actors\nOperator\n## Behaviors\nPerform the original task\n## Constraints\nKeep saved evidence\n' > spec.md
    cp spec.md original.md || exit 1
    _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
    OCTOPUS_FACTORY_SATISFACTION_TARGET=''
    run_agent_sync() {
        case "$4" in
            spec-quality-analyst)
                printf '%s\n' "$2" > quality-prompt
                printf 'Replacement specification text\n' > spec.md
                jq -nc '["completeness","clarity","testability","feasibility","specificity",
                    "structure","consistency","behavioral_coverage","constraint_clarity",
                    "dependency_completeness","acceptance_criteria","complexity_match"]
                    | map({key: ., value: 1}) | from_entries'
                ;;
            qa-engineer)
                printf '%s\n' "$2" >> scenario-prompts
                case "$1" in
                    codex) printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' ;;
                    agy) printf '### Scenario 1: third\nGiven third input\n' ;;
                    *) return 42 ;;
                esac
                ;;
            qa-reviewer) printf 'Score: 1\n' ;;
            evaluator)
                printf '%s\n' "$2" > satisfaction-prompt
                printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
                ;;
            *) return 42 ;;
        esac
    }
    embrace_full_workflow() { printf '%s\n' "$1" > implementation-prompt; }
    factory_run spec.md 0.20 0 true > output 2>&1 || { cat output >&2; exit 1; }
    run_dir=$(sed -n 's/^FACTORY_RUN_DIR=//p' output)
    cmp -s original.md "$run_dir/spec.md" &&
        jq -e '.status == "completed" and .spec_path == "spec.md"' "$run_dir/session.json" >/dev/null &&
        grep -qF 'Replacement specification text' spec.md || exit 1
    for prompt in quality-prompt scenario-prompts implementation-prompt satisfaction-prompt; do
        grep -qF 'Original specification text' "$prompt" || exit 1
        ! grep -qF 'Replacement specification text' "$prompt" || exit 1
    done
); then test_pass; else test_fail "Factory used different spec versions within one run"; fi


test_case "Factory rejects a spec replaced after its pre-generation check"
if (
    project="$TEST_TMP_DIR/spec-replaced-before-generation"
    mkdir -p "$project" && cd "$project" || exit 1
    printf '## Purpose\nKeep an audit log.\n## Behaviors\nRecord the original event.\n' > spec.md
    _BOX_TOP='' _BOX_BOT='' MAGENTA='' CYAN=''
    OCTOPUS_FACTORY_SATISFACTION_TARGET=''
    score_nlspec_quality() {
        touch quality-scored || return 1
        printf '100|PASS\n'
    }
    cmp() {
        command cmp "$@" || return
        if [[ "${3:-}" == .octo/factory/*/spec.md && -e quality-scored && ! -e spec-replaced ]]; then
            printf 'Replacement specification\n' > "$3" && touch spec-replaced || return 1
        fi
    }
    run_agent_sync() {
        printf '%s\n' "$2" >> provider-prompts || return 1
        printf '### Scenario 1: check input\nGiven a specification\n'
    }
    rc=0
    factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
    runs=(.octo/factory/factory-*)
    [[ "$rc" == 1 && -f spec-replaced && ! -e provider-prompts &&
       ! -e "${runs[0]}/scenarios-all.md" ]] &&
        grep -Fq 'Cannot generate scenarios without the saved Factory specification matching the original snapshot' output || {
        cat output >&2
        if [[ -f provider-prompts ]] && grep -Fq 'Replacement specification' provider-prompts; then
            printf 'Scenario dispatch received the replacement specification\n' >&2
        fi
        exit 1
    }
); then test_pass; else test_fail 'Factory dispatched a replacement specification for scenario generation'; fi

for generation_case in full-spec oversize-spec; do
    test_case "Factory scenario generation preserves the saved specification: $generation_case"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        fixture="$TEST_TMP_DIR/generation-$generation_case"
        mkdir -p "$fixture" && cd "$fixture" || exit 1
        late_constraint='The second account must see only its own receipts.'
        printf '## Purpose\nReceipts\n%06100d\n## Constraints\n%s\n' 0 "$late_constraint" > spec.md
        OCTOPUS_OVERSIZE_STRATEGY=truncate
        get_provider_context_limit() { echo 800; }
        get_role_budget_proportion() { echo 100; }
        record_oversize_event() { :; }
        write_agent_status() { :; }
        octo_context_budget_warning() { :; }
        run_agent_sync() {
            printf '%s\n' "$1" >> provider-attempts
            if [[ "$generation_case" == oversize-spec ]]; then
                enforce_context_budget "$2" "$4" "$1" factory fixture-seat >/dev/null || return "$?"
                touch transported
            fi
            printf '%s\n' "$2" > "$1-prompt"
            [[ "$1" == claude ]] || return 42
            printf '### Scenario 1: check receipt visibility\nGiven two accounts\n'
        }
        rc=0
        generate_factory_scenarios spec.md . > result 2> diagnostics || rc=$?
        [[ "$(cat provider-attempts)" == $'codex\nagy\nclaude' &&
           "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] || exit 1
        if [[ "$generation_case" == full-spec ]]; then
            [[ "$rc" == 0 && -s scenarios-all.md ]] || exit 1
            for provider in codex agy claude; do
                grep -Fxq "$late_constraint" "$provider-prompt" || exit 1
            done
        else
            [[ "$rc" != 0 && ! -e transported && ! -e scenarios-all.md ]] || exit 1
        fi
    ); then test_pass; else test_fail "scenario generation omitted a late constraint or sent a truncated prompt"; fi
done


for nqs_prompt_case in full-spec oversize-spec; do
    test_case "Factory quality scoring preserves the saved specification: $nqs_prompt_case"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        fixture="$TEST_TMP_DIR/nqs-prompt-$nqs_prompt_case"
        mkdir -p "$fixture" && cd "$fixture" || exit 1
        late_constraint='The second account must see only its own receipts.'
        { printf '## Purpose\nReceipts\n'; for ((line=0; line<510; line++)); do
            printf 'Specification detail %s\n' "$line"
        done; printf '## Constraints\n%s\n' "$late_constraint"; } > spec.md
        OCTOPUS_OVERSIZE_STRATEGY=truncate
        get_provider_context_limit() { echo 800; }
        get_role_budget_proportion() { echo 100; }
        record_oversize_event() { :; }
        write_agent_status() { :; }
        octo_context_budget_warning() { :; }
        run_agent_sync() {
            printf '%s\n' "$1" >> provider-attempts
            if [[ "$nqs_prompt_case" == oversize-spec ]]; then
                enforce_context_budget "$2" "$4" "$1" factory fixture-seat >/dev/null || return "$?"
                touch transported
            fi
            printf '%s\n' "$2" > "$1-prompt"
            [[ "$1" == agy ]] || return 42
            jq -nc '["completeness","clarity","testability","feasibility","specificity",
                "structure","consistency","behavioral_coverage","constraint_clarity",
                "dependency_completeness","acceptance_criteria","complexity_match"]
                | map({key: ., value: 1}) | from_entries'
        }
        score_nlspec_quality spec.md . > result 2> diagnostics || exit 1
        [[ "$(<provider-attempts)" == $'claude-sonnet\nagy' &&
           "$OCTOPUS_OVERSIZE_STRATEGY" == truncate ]] || exit 1
        if [[ "$nqs_prompt_case" == full-spec ]]; then
            [[ "$(<result)" == '100|PASS' && -s nqs-scores.json ]] &&
                grep -Fxq "$late_constraint" claude-sonnet-prompt &&
                grep -Fxq "$late_constraint" agy-prompt
        else
            [[ "$(<result)" == '0|FAIL' && ! -e transported && ! -e nqs-scores.json ]]
        fi
    ); then test_pass; else test_fail "quality scoring omitted a late constraint or sent a shortened prompt"; fi
done


for session_state in unchanged removed changed; do
    test_case "Factory checks the $session_state initialized session before dispatching implementation"
    if (
        fixture="$TEST_TMP_DIR/session-before-implementation-$session_state"
        mkdir -p "$fixture" && cd "$fixture" || exit 1
        printf '## Purpose\nRecord events.\n## Behaviors\nWrite one event per request.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            local session="$2/session.json"
            case "$session_state" in
                removed) rm -- "$session" || return 1 ;;
                changed)
                    jq '.complexity = "clear"' "$session" > changed-session.json &&
                        mv -- changed-session.json "$session" || return 1
                    ;;
            esac
            printf '### Scenario 1: first\nRecord one event.\n### Scenario 2: second\nRecord two events.\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() { touch implementation-started; return 42; }

        rc=0
        factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        run_dir=${run_dirs[0]}
        [[ -s "$run_dir/scenarios-visible.md" && -s "$run_dir/scenarios-holdout.md" ]] || exit 1
        if [[ "$session_state" == unchanged ]]; then
            [[ "$rc" == 42 && -e implementation-started ]] &&
                jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
        else
            [[ "$rc" == 1 && ! -e implementation-started && ! -e "$run_dir/factory-report.md" ]] &&
                grep -Fq 'Cannot start Factory implementation without the original initialized session' output || exit 1
            case "$session_state" in
                removed) [[ ! -e "$run_dir/session.json" ]] ;;
                changed) jq -e '.complexity == "clear"' "$run_dir/session.json" >/dev/null ;;
            esac
        fi
    ); then test_pass; else test_fail "Factory dispatched implementation without its initialized session"; fi
done

for quality_spec_state in unchanged before-scoring during-scoring; do
    test_case "Factory quality scoring stays bound to its admitted spec: $quality_spec_state"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        fixture="$TEST_TMP_DIR/nqs-snapshot-$quality_spec_state"
        mkdir -p "$fixture" && cd "$fixture" || exit 1
        printf '## Purpose\nKeep the original requirements.\n## Behaviors\nCheck the output.\n' > original.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        change_saved_spec() {
            local saved_specs=(.octo/factory/*/spec.md)
            printf '## Purpose\nGrade a different spec.\n' > "${saved_specs[0]}"
        }
        command() {
            if [[ "$*" == '-v jq' && "${FUNCNAME[1]}" == score_nlspec_quality &&
                  "$quality_spec_state" == before-scoring ]]; then
                change_saved_spec || return 1
            fi
            builtin command "$@"
        }
        run_agent_sync() {
            printf '%s\n' "$1" >> providers
            printf '%s\n' "$2" > prompt
            if [[ "$quality_spec_state" == during-scoring && "$1" == claude-sonnet ]]; then
                change_saved_spec || return 1
                return 42
            fi
            jq -nc '["completeness","clarity","testability","feasibility","specificity",
                "structure","consistency","behavioral_coverage","constraint_clarity",
                "dependency_completeness","acceptance_criteria","complexity_match"]
                | map({key: ., value: 1}) | from_entries'
        }
        generate_factory_scenarios() { touch scenario-generation; return 1; }

        rc=0
        factory_run original.md 0.20 0 true > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        scorecard="${run_dirs[0]}/nqs-scores.json"
        [[ "$rc" == 1 ]] || exit 1
        case "$quality_spec_state" in
            unchanged)
                [[ "$(<providers)" == claude-sonnet && -f scenario-generation ]] &&
                    grep -Fxq 'Keep the original requirements.' prompt &&
                    jq -e '.verdict == "PASS"' "$scorecard" >/dev/null
                ;;
            before-scoring)
                [[ ! -e providers && ! -e "$scorecard" && ! -e scenario-generation ]] &&
                    grep -Fq 'matching the original snapshot' output
                ;;
            during-scoring)
                [[ "$(<providers)" == claude-sonnet && ! -e "$scorecard" && ! -e scenario-generation ]] &&
                    grep -Fxq 'Keep the original requirements.' prompt &&
                    grep -Fq 'matching the original snapshot' output
                ;;
        esac
    ); then test_pass; else test_fail "quality scoring used or accepted changed specification evidence"; fi
done

for quality_evidence in unchanged removed replaced; do
    test_case "Factory checks $quality_evidence quality evidence before starting implementation"
    if (
        fixture="$TEST_TMP_DIR/nqs-before-implementation-$quality_evidence"
        mkdir -p "$fixture" && cd "$fixture" || exit 1
        printf '## Purpose\nRecord events.\n## Behaviors\nWrite one event per request.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        run_agent_sync() {
            case "$4" in
                spec-quality-analyst)
                    jq -nc '["completeness","clarity","testability","feasibility","specificity",
                        "structure","consistency","behavioral_coverage","constraint_clarity",
                        "dependency_completeness","acceptance_criteria","complexity_match"]
                        | map({key: ., value: 1}) | from_entries'
                    ;;
                qa-engineer)
                    [[ "$1" == codex ]] || return 1
                    local scorecards=(.octo/factory/*/nqs-scores.json)
                    case "$quality_evidence" in
                        removed) rm -- "${scorecards[0]}" || return 1 ;;
                        replaced) printf '{}\n' > "${scorecards[0]}" || return 1 ;;
                    esac
                    printf '### Scenario 1: first\nCheck one event.\n### Scenario 2: second\nCheck two events.\n'
                    ;;
            esac
        }
        embrace_full_workflow() { touch implementation-started; return 42; }

        rc=0
        factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        run_dir=${run_dirs[0]}
        [[ -s "$run_dir/scenarios-visible.md" && -s "$run_dir/scenarios-holdout.md" ]] &&
            jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null || exit 1
        if [[ "$quality_evidence" == unchanged ]]; then
            [[ "$rc" == 42 && -e implementation-started ]] &&
                jq -e '.verdict == "PASS"' "$run_dir/nqs-scores.json" >/dev/null
        else
            [[ "$rc" == 1 && ! -e implementation-started && ! -e "$run_dir/factory-report.md" ]] &&
                grep -Fq 'Cannot start Factory implementation without the original specification quality scorecard' output || exit 1
            case "$quality_evidence" in
                removed) [[ ! -e "$run_dir/nqs-scores.json" ]] ;;
                replaced) [[ "$(<"$run_dir/nqs-scores.json")" == '{}' ]] ;;
            esac
        fi
    ); then test_pass; else test_fail "Factory admitted invalid quality evidence or stopped a valid run"; fi
done

nqs_cases=(
    failed-provider partial duplicate out-of-range boolean invalid-json
    empty-primary empty-failed-primary invalid-fallback
    wrapped-fallback nested-wrapper malformed-wrapper extreme-exponent
    integer-score fenced-score fenced-crlf wrapped-crlf warn-score low-score
    just-below-warn just-below-pass evidence-failure missing-validator validator-error
    capped-primary capped-configured-primary provider-persistence-failure
    codex-quality-readonly stock-quality-unavailable configured-quality-unavailable
)
for nqs_case in "${nqs_cases[@]}"; do
    test_case "Factory admits only successful complete NQS evidence: $nqs_case"
    if (
        source "$PROJECT_ROOT/scripts/lib/validation.sh"
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        mkdir -p "$TEST_TMP_DIR/nqs-$nqs_case"
        cd "$TEST_TMP_DIR/nqs-$nqs_case" || exit 1
        printf '# Fixture spec\n' > spec.md
        OCTOPUS_PROVIDERS_CONFIG="$PWD/providers.json"
        unset OCTOPUS_FACTORY_QUALITY_AGENT OCTOPUS_FACTORY_AGENT OCTOPUS_QUALITY_AGENT
        case "$nqs_case" in
            capped-configured-primary|configured-quality-unavailable)
                OCTOPUS_FACTORY_QUALITY_AGENT=claude-sonnet
                printf '%s\n' '{"routing":{"fallbackChains":{"factory":[{"provider":"agy"}]}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
                ;;
            codex-quality-readonly)
                OCTOPUS_FACTORY_QUALITY_AGENT=codex
                OCTOPUS_CODEX_SANDBOX=workspace-write
                ;;
        esac
        scorecard() {
            jq -n --argjson score "$1" '
                ["completeness", "clarity", "testability", "feasibility", "specificity",
                 "structure", "consistency", "behavioral_coverage", "constraint_clarity",
                 "dependency_completeness", "acceptance_criteria", "complexity_match"]
                | map({key: ., value: $score}) | from_entries'
        }
        crlf_scorecard() {
            printf '```json\r\n%s\r\n```\r\n' "$(scorecard "$1" | jq -c .)"
        }
        run_agent_sync() {
            printf '%s\n' "$1" >> providers
            if [[ "$1" == agy ]]; then
                case "$nqs_case" in
                    invalid-fallback) printf '{"unknown":1.0}\n' ;;
                    wrapped-fallback) OCTOPUS_SECURITY_V870=true wrap_cli_output agy "$(scorecard 0.85)" ;;
                    wrapped-crlf) OCTOPUS_SECURITY_V870=true wrap_cli_output agy "$(crlf_scorecard 0.85)" ;;
                    nested-wrapper)
                        local wrapped
                        wrapped=$(OCTOPUS_SECURITY_V870=true wrap_cli_output agy "$(scorecard 0.85)")
                        OCTOPUS_SECURITY_V870=true wrap_cli_output agy "$wrapped"
                        ;;
                    malformed-wrapper)
                        OCTOPUS_SECURITY_V870=true wrap_cli_output agy "$(scorecard 0.85)" | sed '1s/^/prefix /'
                        ;;
                    *) scorecard 0.85 | jq -c . ;;
                esac
            else
                case "$nqs_case" in
                    failed-provider) scorecard 1 | jq -c .; return 42 ;;
                    partial) printf '{"completeness":1.0}\n' ;;
                    empty-primary|wrapped-fallback|wrapped-crlf|nested-wrapper|malformed-wrapper|invalid-fallback) return 0 ;;
                    empty-failed-primary) return 42 ;;
                    capped-primary|capped-configured-primary) return 65 ;;
                    stock-quality-unavailable|configured-quality-unavailable)
                        printf '[Provider claude-sonnet unavailable: fixture]\n'
                        return 1 ;;
                    codex-quality-readonly)
                        printf '%s\n' "$OCTOPUS_CODEX_SANDBOX" > sandbox-mode
                        scorecard 1 ;;
                    provider-persistence-failure) return 74 ;;
                    duplicate) scorecard 1 | jq -c . | sed 's/^{"completeness":1,/{"completeness":0.0,"completeness":1.0,/' ;;
                    out-of-range) scorecard 1.1 | jq -c . ;;
                    extreme-exponent) scorecard 2 | jq -c . | sed 's/:2/:1e-100000000/g' ;;
                    boolean) scorecard true | jq -c . ;;
                    invalid-json) printf '{"completeness":1.0,}\n' ;;
                    integer-score|evidence-failure|missing-validator|validator-error) scorecard 1 | jq -c . ;;
                    fenced-crlf) crlf_scorecard 1 ;;
                    fenced-score) printf '```json\n'; scorecard 1; printf '```\n' ;;
                    warn-score) scorecard 0.75 | jq -c . ;;
                    low-score) scorecard 0.74 | jq -c . ;;
                    just-below-warn) scorecard 2 | jq -c . | sed 's/:2/:0.749999999999999999999999999999/g' ;;
                    just-below-pass) scorecard 2 | jq -c . | sed 's/:2/:0.849999999999999999999999999999/g' ;;
                esac
            fi
        }
        if [[ "$nqs_case" == evidence-failure ]]; then
            assess_spec_maturity() { echo 'Mature|6|{}'; }
            parse_factory_spec() { mkdir "$2/nqs-scores.json" && printf '%s\n' 0.95 '{}'; }
            generate_factory_scenarios() { touch scenarios-started; return 1; }
            _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
            rc=0
            factory_run spec.md 0.20 0 true > output 2>&1 || rc=$?
            [[ "$rc" != 0 && ! -e scenarios-started ]] &&
                grep -q 'Could not save NQS scorecard' output
            exit $?
        fi
        if [[ "$nqs_case" == missing-validator || "$nqs_case" == validator-error ]]; then
            if [[ "$nqs_case" == missing-validator ]]; then
                command() {
                    if [[ "$*" == "-v python3" ]]; then
                        return 1
                    fi
                    builtin command "$@"
                }
            else
                python3() { return 70; }
            fi
            rc=0
            score_nlspec_quality spec.md . > summary 2> errors || rc=$?
            [[ "$rc" == 1 && ! -e nqs-scores.json && ! -s summary ]] || exit 1
            if [[ "$nqs_case" == missing-validator ]]; then
                [[ ! -e providers ]] && grep -q 'NQS scoring requires Python 3 and jq' errors
            else
                [[ "$(cat providers)" == claude-sonnet ]] && grep -q 'Could not validate the NQS scorecard' errors
            fi
            exit $?
        fi
        if [[ "$nqs_case" == provider-persistence-failure ]]; then
            rc=0
            score_nlspec_quality spec.md . > summary 2> errors || rc=$?
            [[ "$rc" == 1 && ! -e nqs-scores.json && ! -s summary &&
               "$(cat providers)" == claude-sonnet ]]
            exit $?
        fi
        result=$(score_nlspec_quality spec.md . 2> errors) || exit 1
        case "$nqs_case" in
            codex-quality-readonly)
                [[ "$result" == '100|PASS' && "$(cat providers)" == codex &&
                   "$(cat sandbox-mode)" == read-only && "$OCTOPUS_CODEX_SANDBOX" == workspace-write ]]
                exit $?
                ;;
            failed-provider|partial|duplicate|out-of-range|boolean|invalid-json|extreme-exponent|capped-primary|stock-quality-unavailable)
                [[ "$result" == '0|FAIL' && ! -e nqs-scores.json &&
                   "$(cat providers)" == claude-sonnet ]]
                exit $?
                ;;
            invalid-fallback|nested-wrapper|malformed-wrapper)
                [[ "$result" == '0|FAIL' && ! -e nqs-scores.json &&
                   "$(cat providers)" == $'claude-sonnet\nagy' ]]
                exit $?
                ;;
            warn-score) expected='75|WARN'; expected_providers=claude-sonnet ;;
            low-score|just-below-warn) expected='74|FAIL'; expected_providers=claude-sonnet ;;
            just-below-pass) expected='84|WARN'; expected_providers=claude-sonnet ;;
            integer-score|fenced-score|fenced-crlf) expected='100|PASS'; expected_providers=claude-sonnet ;;
            *) expected='85|PASS'; expected_providers=$'claude-sonnet\nagy' ;;
        esac
        case "$nqs_case" in
            just-below-warn) grep -Fq '0.749999999999999999999999999999' nqs-scores.json || exit 1 ;;
            just-below-pass) grep -Fq '0.849999999999999999999999999999' nqs-scores.json || exit 1 ;;
        esac
        [[ "$result" == "$expected" && "$(cat providers)" == "$expected_providers" ]] &&
            jq -e --arg expected "$expected" '
                (.dimensions | length) == 12 and
                ([.composite, .verdict] | join("|")) == $expected
            ' nqs-scores.json >/dev/null
    ); then test_pass; else test_fail "unexpected NQS outcome for $nqs_case"; fi
done

for scorecard_state in absent existing; do
    test_case "Factory leaves NQS evidence intact after a short write ($scorecard_state)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/nqs-short-write-$scorecard_state"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        scorecard_dir="scorecard ' evidence"
        mkdir "$scorecard_dir" || exit 1
        printf '# Fixture spec\n' > spec.md
        if [[ "$scorecard_state" == existing ]]; then
            printf '{"composite":85,"verdict":"PASS"}\n' > previous-scorecard.json
            cp previous-scorecard.json "$scorecard_dir/nqs-scores.json" || exit 1
        fi
        run_agent_sync() {
            # Keep the score valid while making its saved representation exceed
            # the file-size limit on Linux and macOS.
            local scores
            scores=$(jq -nc '
                ["completeness", "clarity", "testability", "feasibility", "specificity",
                 "structure", "consistency", "behavioral_coverage", "constraint_clarity",
                 "dependency_completeness", "acceptance_criteria", "complexity_match"]
                | map({key: ., value: 1}) | from_entries') || return 1
            printf '{%4096s%s\n' '' "${scores#\{}"
        }
        printf() {
            # Limit the scorecard write only. Older Bash versions may use
            # temporary files for the validator's here-strings.
            if [[ "$#" == 2 && "$2" == '{"composite":'* ]]; then
                ulimit -f 1 || return 2
            fi
            builtin printf "$@"
        }
        rc=0
        result=$(score_nlspec_quality spec.md "$scorecard_dir" 2>errors) || rc=$?
        unset -f printf
        [[ "$rc" == 1 && -z "$result" ]] || exit 1
        grep -q 'Could not save NQS scorecard' errors || exit 1
        if [[ "$scorecard_state" == existing ]]; then
            cmp -s previous-scorecard.json "$scorecard_dir/nqs-scores.json" || exit 1
        else
            [[ ! -e "$scorecard_dir/nqs-scores.json" ]] || exit 1
        fi
        ! compgen -G "$scorecard_dir/.nqs-scores.*" >/dev/null || exit 1
        [[ "$(score_nlspec_quality spec.md "$scorecard_dir")" == '100|PASS' ]] &&
            jq -e '.composite == 100 and (.dimensions | length == 12)' "$scorecard_dir/nqs-scores.json" >/dev/null &&
            ! compgen -G "$scorecard_dir/.nqs-scores.*" >/dev/null
    ); then test_pass; else test_fail "a failed scorecard write changed the published file or blocked retry"; fi
done

for approval_case in declined approved ci; do
    test_case "Factory cost approval precedes specification scoring ($approval_case)"
    if (
        case_dir="$TEST_TMP_DIR/cost-$approval_case"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '# Fixture spec\n' > spec.md
        _BOX_TOP='' _BOX_BOT='' MAGENTA='' CYAN=''
        assess_spec_maturity() { printf '%s\n' 'Mature|6|{}'; }
        parse_factory_spec() { printf '%s\n' 0.90 '{}'; }
        OCTOPUS_MODEL_READ_ONLY=false
        display_workflow_cost_estimate() {
            printf 'approval read-only=%s\n' "$OCTOPUS_MODEL_READ_ONLY" >> events
            [[ "$approval_case" != declined ]]
        }
        score_nlspec_quality() {
            printf 'evaluator read-only=%s\n' "$OCTOPUS_MODEL_READ_ONLY" >> events
            return 1
        }
        ci_mode=false
        [[ "$approval_case" != ci ]] || ci_mode=true
        rc=0
        factory_run spec.md 0.20 0 "$ci_mode" > output 2>&1 || rc=$?
        [[ "$rc" == 1 ]] || exit 1
        case "$approval_case" in
            declined) [[ "$(cat events)" == 'approval read-only=true' ]] ;;
            approved) [[ "$(cat events)" == $'approval read-only=true\nevaluator read-only=false' ]] ;;
            ci) [[ "$(cat events)" == 'evaluator read-only=false' ]] ;;
        esac
    ); then
        test_pass
    else
        test_fail "unexpected cost approval and evaluator order for $approval_case"
    fi
done

for phase_case in spec:approval spec:quality-scoring spec:scenario-generation spec:implementation spec:remediation \
                  session-replaced:implementation session-replaced:remediation \
                  session-removed:implementation session-removed:remediation \
                  quality-replaced:implementation quality-replaced:remediation \
                  quality-removed:implementation quality-removed:remediation \
                  visible-replaced:implementation visible-replaced:remediation \
                  visible-removed:implementation visible-removed:remediation; do
    changed_artifact=${phase_case%:*}
    changed_during=${phase_case#*:}
    test_case "Factory stops before the next phase when $changed_artifact changes during $changed_during"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/changed-during-$phase_case"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nExercise Factory phases.\n## Behaviors\nPreserve the saved specification.\n' > original.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        display_workflow_cost_estimate() {
            printf 'approval\n' >> events
            if [[ "$changed_during" == approval ]]; then
                local saved_specs=(.octo/factory/*/spec.md)
                printf '# Different specification\n' > "${saved_specs[0]}" || return 1
            fi
        }
        score_nlspec_quality() {
            printf 'quality-scoring\n' >> events
            if [[ "$changed_during" == quality-scoring ]]; then
                rm -- "$1" || return 1
            fi
            stub_passing_nqs "$@"
        }
        generate_factory_scenarios() {
            printf 'scenario-generation\n' >> events
            if [[ "$changed_during" == scenario-generation ]]; then
                printf '\n' >> "$1" || return 1
            fi
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            if [[ "$1" == '## Factory Mode: Remediation Pass'* ]]; then
                printf 'remediation\n' >> events
            else
                printf 'implementation\n' >> events
                [[ "$changed_during" != remediation ]] || return 0
            fi
            local run_dirs=(.octo/factory/*)
            case "$changed_artifact" in
                spec) printf '## Behaviors\nImplement a different request.\n' > "${run_dirs[0]}/spec.md" ;;
                session-replaced) jq '.status = "completed"' "${run_dirs[0]}/session.json" > replacement.json &&
                    cp -- replacement.json replacement-expected.json &&
                    mv -- replacement.json "${run_dirs[0]}/session.json" ;;
                session-removed) rm -- "${run_dirs[0]}/session.json" ;;
                quality-replaced) printf '{"composite":90,"verdict":"PASS"}\n' > replacement-expected.json &&
                    cp -- replacement-expected.json "${run_dirs[0]}/nqs-scores.json" ;;
                quality-removed) rm -- "${run_dirs[0]}/nqs-scores.json" ;;
                visible-replaced)
                    printf '### Scenario 1: different visible scenario\nCheck other behavior.\n' > replacement-expected.md &&
                        cp -- replacement-expected.md "${run_dirs[0]}/scenarios-visible.md"
                    ;;
                visible-removed) rm -- "${run_dirs[0]}/scenarios-visible.md" ;;
            esac
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer)
                    printf 'holdout\n' >> events
                    printf 'Score: 1\n'
                    ;;
                evaluator)
                    printf 'satisfaction\n' >> events
                    printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                    ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run original.md 0.20 1 false > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        expected=$'approval\nquality-scoring\nscenario-generation'
        case "$changed_during" in
            approval) expected=approval ;;
            quality-scoring) expected=$'approval\nquality-scoring' ;;
            implementation) expected+=$'\nimplementation' ;;
            remediation)
                expected+=$'\nimplementation\nholdout\nsatisfaction\nremediation'
                [[ -s "${run_dirs[0]}/holdout-results-before-retry-1.md" ]] || exit 1
                ;;
        esac
        case "$changed_artifact" in
            spec) diagnostic='missing or changed saved specification' ;;
            session-*) diagnostic='without the original initialized session' ;;
            quality-*) diagnostic='without the original specification quality scorecard' ;;
            visible-*) diagnostic='without the original visible scenarios' ;;
        esac
        if [[ "$rc" != 1 || "$(<events)" != "$expected" ]] || ! grep -Fq "$diagnostic" output; then
            printf 'Factory returned %s after these calls:\n' "$rc" >&2
            cat events output >&2
            exit 1
        fi
        [[ ! -e "${run_dirs[0]}/holdout-results.md" &&
           ! -e "${run_dirs[0]}/satisfaction-scores.json" &&
           ! -e "${run_dirs[0]}/factory-report.md" &&
           -z ${OCTOPUS_FACTORY_MODE+x} && -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] || exit 1
        case "$changed_artifact" in
            spec) jq -e '.status == "initialized"' "${run_dirs[0]}/session.json" >/dev/null ;;
            session-replaced) cmp -s "${run_dirs[0]}/session.json" replacement-expected.json ;;
            session-removed) [[ ! -e "${run_dirs[0]}/session.json" ]] ;;
            quality-replaced) cmp -s "${run_dirs[0]}/nqs-scores.json" replacement-expected.json ;;
            quality-removed) [[ ! -e "${run_dirs[0]}/nqs-scores.json" ]] ;;
            visible-replaced) cmp -s "${run_dirs[0]}/scenarios-visible.md" replacement-expected.md ;;
            visible-removed) [[ ! -e "${run_dirs[0]}/scenarios-visible.md" ]] ;;
        esac
    ); then test_pass; else test_fail "Factory continued after its $changed_artifact evidence changed"; fi
done

for evidence_case in session:initial:removed session:initial:replaced session:retry:removed session:retry:replaced \
                     quality:initial:removed quality:initial:replaced quality:retry:removed quality:retry:replaced \
                     quality:initial:replaced-success quality:retry:replaced-success; do
    evidence_kind=${evidence_case%%:*}
    change=${evidence_case#*:}
    if [[ "$evidence_kind" == session ]]; then
        evidence_file=session.json
        diagnostic='Factory initialized session changed during holdout evaluation'
    else
        evidence_file=nqs-scores.json
        diagnostic='original specification quality scorecard'
    fi
    test_case "Factory stops holdout evaluation when saved evidence changes ($evidence_case)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/holdout-evidence-${evidence_case//:/-}"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nExercise Factory phases.\n## Behaviors\nPreserve run evidence.\n' > spec.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        display_workflow_cost_estimate() { return 0; }
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            if [[ "$1" == '## Factory Mode: Remediation Pass'* ]]; then
                touch remediation
            fi
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer)
                    local attempt=initial
                    local run_dirs=(.octo/factory/*)
                    [[ ! -e remediation ]] || attempt=retry
                    printf '%s:%s\n' "$attempt" "$1" >> events
                    if [[ "$change" == "$attempt:removed" && "$1" == agy ]]; then
                        rm -- "${run_dirs[0]}/$evidence_file" || exit 42
                        return 1
                    fi
                    if [[ "$change" == "$attempt:replaced"* && "$1" == agy ]]; then
                        printf '{"status":"completed"}\n' > replacement.json || exit 42
                        cp -- replacement.json "${run_dirs[0]}/$evidence_file" || exit 42
                        if [[ "$evidence_kind" == quality && "$change" == *:replaced ]]; then
                            return 0
                        fi
                    fi
                    printf 'Score: 1\n'
                    ;;
                evaluator)
                    printf 'satisfaction\n' >> events
                    printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                    ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run spec.md 0.20 1 false > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        expected=initial:agy
        if [[ "$change" == retry:* ]]; then
            expected+=$'\nsatisfaction\nretry:agy'
            [[ -s "${run_dirs[0]}/holdout-results-before-retry-1.md" ]] || exit 1
        fi
        if [[ "$rc" != 1 || "$(<events)" != "$expected" ]] ||
            ! grep -Fq "$diagnostic" output; then
            printf 'Factory returned %s after these calls:\n' "$rc" >&2
            cat events output >&2
            exit 1
        fi
        [[ ! -e "${run_dirs[0]}/holdout-results.md" &&
           ! -e "${run_dirs[0]}/holdout-rejected.md" &&
           ! -e "${run_dirs[0]}/satisfaction-scores.json" &&
           ! -e "${run_dirs[0]}/factory-report.md" &&
           -z ${OCTOPUS_FACTORY_MODE+x} && -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] || exit 1
        if [[ "$change" == *:removed ]]; then
            [[ ! -e "${run_dirs[0]}/$evidence_file" ]]
        else
            cmp -s -- replacement.json "${run_dirs[0]}/$evidence_file"
        fi
    ); then
        test_pass
    else
        test_fail "Factory dispatched or published evidence after its saved evidence changed"
    fi
done

test_case "cost prompt distinguishes terminal EOF from an explicit answer"
if python3 - "$PROJECT_ROOT/scripts/lib/cost.sh" <<'PY'
import os
import pty
import subprocess
import sys
import termios

shell = r'''
source "$1"
unset OCTOPUS_SKIP_COST_PROMPT OCTOPUS_SKIP_PHASE_COST_PROMPT
log() { :; }
is_api_based_provider() { [[ "$1" == codex ]]; }
calculate_agent_cost() { printf '0.25\n'; }
if display_workflow_cost_estimate factory; then
    printf 'approval=accepted\n'
else
    printf 'approval=declined\n'
fi
'''

for name, answer, result in [
    ("EOF", None, "declined"),
    ("Enter", b"\n", "accepted"),
    ("no", b"n\n", "declined"),
]:
    master, terminal = pty.openpty()
    try:
        eof = termios.tcgetattr(terminal)[6][termios.VEOF]
        os.write(master, eof if answer is None else answer)
        completed = subprocess.run(
            ["bash", "-c", shell, "cost-prompt-fixture", sys.argv[1]],
            stdin=terminal, capture_output=True, text=True, timeout=10, check=True,
        )
        assert completed.stdout.splitlines()[-1] == f"approval={result}", (name, completed.stdout)
    finally:
        os.close(terminal)
        os.close(master)
PY
then
    test_pass
else
    test_fail "the cost prompt did not distinguish a failed read from an answer"
fi

for threshold_case in '0.899|FAIL' '0.90|WARN' '0.949|WARN' '0.95|PASS'; do
    test_case "Factory compares the weighted score to the exact thresholds ($threshold_case)"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/satisfaction-threshold-${threshold_case%|*}"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nKeep an audit log.\n' > spec.md
        dimension_score="${threshold_case%|*}"
        expected_verdict="${threshold_case#*|}"
        run_agent_sync() {
            printf 'behavior_coverage: %s\nconstraint_adherence: %s\nquality: %s\n' \
                "$dimension_score" "$dimension_score" "$dimension_score"
        }
        result=$(score_satisfaction . 0.95 "$dimension_score") || exit 1
        [[ "${result#*|}" == "$expected_verdict" ]] &&
            jq -e --argjson score "$dimension_score" --arg verdict "$expected_verdict" \
                '.composite == $score and .verdict == $verdict' satisfaction-scores.json >/dev/null
    ); then test_pass; else test_fail "Factory rounded the score across a verdict boundary"; fi
done

for spec_change in holdout:initial holdout:retry holdout-fallback:initial holdout-fallback:retry scoring:initial scoring:retry scoring-fallback:initial report:initial report:retry; do
    change_phase=${spec_change%:*}
    attempt=${spec_change#*:}
    test_case "Factory stops when $change_phase changes its saved spec on the $attempt attempt"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"
        case_dir="$TEST_TMP_DIR/spec-changed-in-$change_phase-$attempt"
        mkdir -p "$case_dir" && cd "$case_dir" || exit 1
        printf '## Purpose\nRecord the original request.\n## Behaviors\nKeep its specification evidence.\n' > original.md
        _BOX_TOP='' _BOX_MID='' _BOX_BOT='' MAGENTA='' CYAN=''
        OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
        score_nlspec_quality() { stub_passing_nqs "$@"; }
        generate_factory_scenarios() {
            printf '### Scenario 1: first\nGiven first input\n### Scenario 2: second\nGiven second input\n' |
                tee "$2/scenarios-all.md"
        }
        embrace_full_workflow() {
            if [[ "$1" == '## Factory Mode: Remediation Pass'* ]]; then
                printf 'remediation\n' >> events
            else
                printf 'implementation\n' >> events
            fi
        }
        mutation_due() {
            [[ "$attempt" == initial ]] || grep -Fxq remediation events
        }
        change_saved_spec() {
            local saved_specs=(.octo/factory/*/spec.md)
            printf '## Purpose\nGrade an unrelated request.\n' > "${saved_specs[0]}"
        }
        log() {
            printf '%s\n' "$*" >&2
            if [[ "$change_phase" == report && "$*" == 'INFO Generating factory report...' ]]; then
                change_saved_spec
            fi
        }
        run_agent_sync() {
            case "$4" in
                qa-reviewer)
                    printf 'holdout\n' >> events
                    if [[ "$change_phase" == holdout* && "$1" == agy ]] && mutation_due; then
                        change_saved_spec || return 1
                        [[ "$change_phase" != holdout-fallback ]] || return 65
                    fi
                    printf 'Score: 1\n'
                    ;;
                evaluator)
                    printf 'satisfaction\n' >> events
                    if [[ "$change_phase" != holdout ]] && mutation_due; then
                        if [[ "$change_phase" != report ]]; then
                            change_saved_spec || return 1
                            [[ "$change_phase" != scoring-fallback || "$1" != claude-sonnet ]] || return 42
                        fi
                        printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
                    else
                        printf 'behavior_coverage: 0\nconstraint_adherence: 0\nquality: 0\n'
                    fi
                    ;;
                *) return 42 ;;
            esac
        }
        rc=0
        factory_run original.md 0.20 1 true > output 2>&1 || rc=$?
        run_dirs=(.octo/factory/*)
        expected=$'implementation\nholdout'
        if [[ "$attempt" == retry ]]; then
            expected+=$'\nsatisfaction\nremediation\nholdout'
            [[ -s "${run_dirs[0]}/holdout-results-before-retry-1.md" ]] || exit 1
        fi
        if [[ "$change_phase" != holdout* ]]; then expected+=$'\nsatisfaction'; fi
        if [[ "$rc" != 1 || "$(<events)" != "$expected" ]] ||
            ! grep -Fq 'matching the original snapshot' output; then
            printf 'Factory returned %s after these calls:\n' "$rc" >&2
            cat events output >&2
            exit 1
        fi
        score_file="${run_dirs[0]}/satisfaction-scores.json"
        if [[ "$change_phase" == report ]]; then
            jq -e '.verdict == "PASS"' "$score_file" >/dev/null || exit 1
        else
            [[ ! -e "$score_file" ]] || exit 1
        fi
        if [[ "$change_phase" == holdout* ]]; then
            [[ ! -e "${run_dirs[0]}/holdout-results.md" ]] || exit 1
        else
            [[ -s "${run_dirs[0]}/holdout-results.md" ]] || exit 1
        fi
        grep -Fxq 'Grade an unrelated request.' "${run_dirs[0]}/spec.md" &&
        [[ ! -e "${run_dirs[0]}/factory-report.md" &&
           -z ${OCTOPUS_FACTORY_MODE+x} && -z ${OCTOPUS_SKIP_PHASE_COST_PROMPT+x} ]] &&
            jq -e '.status == "initialized"' "${run_dirs[0]}/session.json" >/dev/null
    ); then test_pass; else test_fail "Factory advanced a run after its saved specification changed"; fi
done

test_case "Factory scorecard backup cleanup failure preserves successful publication"
if (
    directory="$TEST_TMP_DIR/scorecard-cleanup"
    mkdir "$directory" || exit 1
    destination="$directory/satisfaction-scores.json"
    printf '%s\n' 'reply' > "$directory/holdout-results.md"
    printf '%s\n' '{"previous":true}' > "$destination"
    python3() {
        local cleanup_hook='
import os
import errno
unlink = os.unlink
def fail_backup_cleanup(path, **kwargs):
    if path.endswith(".previous"):
        raise PermissionError(errno.EACCES, "fixture backup cleanup failure")
    return unlink(path, **kwargs)
os.unlink = fail_backup_cleanup
'
        command python3 "$1" "$2" "$cleanup_hook$3" "${@:4}"
    }
    _factory_publish_json --holdout reply "$destination" '{"current":true}' 2> "$directory/errors" &&
        grep -Fxq '{"current":true}' "$destination" &&
        grep -Fq 'Could not remove previous scorecard backup' "$directory/errors"
); then test_pass; else test_fail "backup cleanup changed the publication result"; fi

test_case "Factory scoring admission and publication refuse a linked holdout reply"
if (
    directory="$TEST_TMP_DIR/scorecard-linked-reply"
    mkdir "$directory" || exit 1
    destination="$directory/satisfaction-scores.json"
    printf '%s\n' 'reply' > "$directory/other-reply.md"
    ln -s other-reply.md "$directory/holdout-results.md" || exit 1
    printf '%s\n' '{"previous":true}' > "$destination"
    if _factory_holdout_reply_matches "$directory/holdout-results.md" reply; then
        exit 1
    fi
    if _factory_publish_json --holdout reply "$destination" '{"current":true}' 2> "$directory/errors"; then
        exit 1
    fi
    grep -Fxq '{"previous":true}' "$destination" &&
        grep -Fq 'Factory holdout evaluation changed during satisfaction scorecard publication' "$directory/errors"
); then test_pass; else test_fail "Factory accepted a linked holdout reply"; fi

test_case "Factory scorecard rollback stays in the locked run directory"
if (
    directory="$TEST_TMP_DIR/moved-scorecard-run"
    mkdir -p "$directory/run" "$directory/replacement" || exit 1
    for entry in run replacement; do
        printf '%s\n' "$entry reply" > "$directory/$entry/holdout-results.md"
        printf '%s\n' "$entry scorecard" > "$directory/$entry/satisfaction-scores.json"
    done
    python3() {
        local move_hook='
import os
import sys
run_dir = os.path.dirname(sys.argv[-1])
replace = os.replace
def move_run_after_publication(source, destination, **kwargs):
    replace(source, destination, **kwargs)
    os.rename(run_dir, run_dir + ".moved")
    os.rename(os.path.join(os.path.dirname(run_dir), "replacement"), run_dir)
os.replace = move_run_after_publication
'
        command python3 "$1" "$2" "$move_hook$3" "${@:4}"
    }
    if _factory_publish_json --holdout 'run reply' "$directory/run/satisfaction-scores.json" \
        '{"current":true}' 2> "$directory/errors"; then
        exit 1
    fi
    grep -Fxq 'run scorecard' "$directory/run.moved/satisfaction-scores.json" &&
        grep -Fxq 'replacement scorecard' "$directory/run/satisfaction-scores.json" &&
        ! compgen -G "$directory/run.moved/.satisfaction-scores.*.previous" >/dev/null &&
        grep -Fq 'Factory holdout evaluation changed during satisfaction scorecard publication' "$directory/errors"
); then test_pass; else test_fail "rejected publication left an unconfirmed scorecard in the moved run"; fi

test_case "Factory scorecard publishers preserve a publication already in progress"
if (
    directory="$TEST_TMP_DIR/scorecard-lock"
    mkdir "$directory" || exit 1
    destination="$directory/satisfaction-scores.json"
    printf '%s\n' 'reply' > "$directory/holdout-results.md"
    printf '%s\n' '{"previous":true}' > "$destination"
    command python3 -I - "$PROJECT_ROOT" "$directory" <<'PY_SCORECARD_LOCK'
import fcntl
import os
import subprocess
import sys

root, directory = sys.argv[1:]
fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    publish = '''
source "$1/scripts/lib/factory-spec.sh"
shift
_factory_publish_json "$@"
'''
    destination = os.path.join(directory, "satisfaction-scores.json")
    for holdout in ([], ["--holdout", "reply"]):
        result = subprocess.run(
            ["bash", "-c", publish, "publish", root, *holdout, destination, '{"new":true}'],
            capture_output=True, text=True, timeout=5,
        )
        assert result.returncode == 1, result
        assert "Could not publish Factory satisfaction scorecard" in result.stderr, result
    with open(destination) as scorecard:
        assert scorecard.read() == '{"previous":true}\n'
finally:
    os.close(fd)
PY_SCORECARD_LOCK
); then test_pass; else test_fail "a competing publisher could change the scorecard"; fi


test_case "Factory serializes holdout replacement, scorecard publication, and retry retirement"
if (
    directory="$TEST_TMP_DIR/holdout-publication-lock"
    mkdir "$directory" || exit 1
    command python3 -I - "$PROJECT_ROOT" "$directory" <<'PY_HOLDOUT_LOCK'
import fcntl
from pathlib import Path
import os
import subprocess
import sys

root, directory = map(Path, sys.argv[1:])
holdout = directory / "holdout-results.md"
scorecard = directory / "satisfaction-scores.json"
archived_scorecard = directory / "satisfaction-scores-before-retry-1.json"

def publish(reply):
    return subprocess.run(
        ["bash", "-c", 'source "$1/scripts/lib/factory.sh"; _factory_publish_holdout_reply "$2" "$3"',
         "publish", str(root), str(holdout), reply],
        capture_output=True, text=True, timeout=5,
    )

def retire(expected_scorecard):
    return subprocess.run(
        ["bash", "-c", 'source "$1/scripts/lib/factory.sh"; _factory_retire_holdout_evidence "$2" 1 "$3" "$4"',
         "retire", str(root), str(directory), "original reply", expected_scorecard],
        capture_output=True, text=True, timeout=5,
    )

assert publish("original reply").returncode == 0
scorecard.write_text('{"score":1}\n')
fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    result = publish("competing reply")
    assert result.returncode == 1, result
    assert "Could not publish Factory holdout results" in result.stderr, result
    result = retire('{"score":1}')
    assert result.returncode == 1, result
    assert "Could not retire Factory holdout evidence" in result.stderr, result
    assert holdout.read_text() == "original reply\n"
    assert scorecard.read_text() == '{"score":1}\n'
    assert not archived_scorecard.exists()
finally:
    os.close(fd)

result = publish("later reply")
assert result.returncode == 1, result
assert "while their scorecard exists" in result.stderr, result
assert holdout.read_text() == "original reply\n"
assert scorecard.read_text() == '{"score":1}\n'
assert not list(directory.glob(".holdout-results.md.tmp.*"))
result = retire('{"score":0}')
assert result.returncode == 1, result
assert "missing or changed satisfaction scorecard" in result.stderr, result
assert holdout.read_text() == "original reply\n"
assert scorecard.read_text() == '{"score":1}\n'
archived_scorecard.write_text('{"previous":true}\n')
result = retire('{"score":1}')
assert result.returncode == 1, result
assert archived_scorecard.read_text() == '{"previous":true}\n'
assert holdout.read_text() == "original reply\n"
assert scorecard.read_text() == '{"score":1}\n'
archived_scorecard.unlink()
result = retire('{"score":1}')
assert result.returncode == 0, result
assert not holdout.exists() and not scorecard.exists()
assert archived_scorecard.read_text() == '{"score":1}\n'
assert publish("next reply").returncode == 0
assert holdout.read_text() == "next reply\n"
PY_HOLDOUT_LOCK
); then test_pass; else test_fail "Factory changed scored evidence without owning the publication lock"; fi

test_summary
