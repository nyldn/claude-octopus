#!/usr/bin/env bash
# Local configuration must admit the same provider that dispatch can run.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PARITY_FIXTURES="$PROJECT_ROOT/tests/fixtures/provider_parity"
if [[ "${1:-}" != --parity-worker ]]; then
    exec python3 -S "$PARITY_FIXTURES/run.py" "$BASH" "${BASH_SOURCE[0]}"
fi
PARITY_GROUP="cheaperinference-config"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Cheaper Inference configuration parity"
FIXTURE_HOME="$TEST_TMP_DIR/home"
mkdir -p "$FIXTURE_HOME/.claude-octopus/config"
# shellcheck source=tests/fixtures/provider_parity/queue.sh
source "$PARITY_FIXTURES/queue.sh"
CONFIG="$FIXTURE_HOME/.claude-octopus/config/providers.json"
PROBE="$TEST_TMP_DIR/probe.sh"
cat > "$PROBE" <<'PROBE'
set -u
root="$1"
log() { :; }
source "$root/scripts/lib/model-resolver.sh"
source "$root/scripts/lib/dispatch.sh"
source "$root/scripts/lib/preflight.sh"
PLUGIN_DIR="$root"
PROVIDER_CODEX_INSTALLED=false
probe_action() (
    case "$1" in
        available) is_agent_available_v2 "${PROBE_AGENT:-cheaperinference-agent}" ;;
        health) check_provider_health cheaperinference ;;
        health-qualified) check_provider_health cheaperinference "${PROBE_MODEL:-vendor/pinned}" ;;
        detection) detect_providers | grep -q 'cheaperinference:api-key' ;;
        readiness) _octo_provider_static_readiness cheaperinference | grep -q '^available|ready|' ;;
        dispatch) get_agent_command cheaperinference-agent review code-reviewer ;;
        qualified) get_agent_command "${PROBE_AGENT:-cheaperinference-agent:vendor/pinned}" review code-reviewer ;;
        resolved) get_agent_model "${PROBE_AGENT:-cheaperinference-agent}" review code-reviewer ;;
        model) octo_cheaperinference_model ;;
    esac
)

# Each action starts with the same sourced state. Shell caches, exported
# variables and shell options changed by an action stay in its subshell.
read -r -a actions <<< "$2"
if [[ "${#actions[@]}" -eq 1 ]]; then
    probe_action "${actions[0]}"
else
    expected="${actions[0]}"
    mismatch=0
    for action in "${actions[@]:1}"; do
        if probe_action "$action" >/dev/null 2>&1; then status=pass; else status=fail; fi
        if [[ "$status" != "$expected" ]]; then mismatch=1; fi
    done
    exit "$mismatch"
fi
PROBE
probe() {
    local action="$1"; shift
    env -i "PATH=$PATH" "HOME=$FAKE_HOME" "TMPDIR=$TMPDIR" "OCTO_ALLOWED_PROVIDERS=cheaperinference" \
        "CHEAPER_INFERENCE_API_KEY=fixture-key" "$@" "$BASH" "$PROBE" "$PROJECT_ROOT" "$action"
}
expect_probe() {
    local message="$1"
    shift
    if ! probe "$@" >/dev/null 2>&1; then
        printf '%s\n' "$message"
        return 1
    fi
}

configured_dispatch() {
    local command_text
    if ! command_text="$(probe dispatch 2>/dev/null)" ||
       [[ "$command_text" != *'--model vendor/config-model'* || "$command_text" != *'--tool-policy none'* ]]; then
        printf '%s\n' "configured default failed dispatch or omitted read-only policy"
        return 1
    fi
}

qualified_model() {
    local command_text
    if ! command_text="$(probe qualified CHEAPER_INFERENCE_MODEL=vendor/environment 2>/dev/null)" ||
       [[ "$command_text" != *'--model vendor/pinned'* || "$command_text" != *'--tool-policy none'* ]]; then
        printf '%s\n' "qualified model pin changed"
        return 1
    fi
}

reject_qualified_model() {
    if probe qualified CHEAPER_INFERENCE_ALLOWED_MODELS=vendor/allowed >/dev/null 2>&1; then
        printf '%s\n' "excluded qualified model was admitted"
        return 1
    fi
}

model_precedence() {
    if [[ "$(probe model CHEAPER_INFERENCE_MODEL=vendor/primary OCTOPUS_CHEAPERINFERENCE_MODEL=vendor/octopus OPENAI_COMPAT_MODEL=vendor/generic)" != vendor/primary ]] ||
       [[ "$(probe model OCTOPUS_CHEAPERINFERENCE_MODEL=vendor/octopus OPENAI_COMPAT_MODEL=vendor/generic)" != vendor/octopus ]] ||
       [[ "$(probe model OPENAI_COMPAT_MODEL=vendor/generic)" != vendor/config-model ]]; then
        printf '%s\n' "model precedence changed"
        return 1
    fi
}

default_config='{"providers":{"cheaperinference":{"default":"vendor/config-model"}}}'
printf '%s\n' "$default_config" > "$CONFIG"
for action in available health detection readiness resolved; do
    parity_case "configured default passes $action" expect_probe "configured default rejected by $action" "$action"
done
parity_case "configured default dispatch keeps read-only policy" configured_dispatch
parity_case "qualified model pin remains exact" qualified_model
parity_case "model allowlist rejects an excluded qualified model" reject_qualified_model
parity_case "model environment precedence preserves explicit pins" model_precedence

all_actions='available health detection readiness dispatch resolved'
for value in 'null' 'true' '17' '{}' '[]' '"   "' '"bad;model"' '"/absolute"' '"vendor/model\n"' '"vendor/model\u0000"'; do
    printf '{"providers":{"cheaperinference":{"default":%s}}}\n' "$value" > "$CONFIG"
    parity_case "invalid configured model $value fails closed" expect_probe "invalid config admitted" "fail $all_actions"
done

reject_invalid_explicit_pin() {
    if probe dispatch CHEAPER_INFERENCE_MODEL='bad;model' >/dev/null 2>&1 ||
       probe readiness CHEAPER_INFERENCE_MODEL='   ' >/dev/null 2>&1; then
        printf '%s\n' "invalid explicit pin fell back"
        return 1
    fi
}

printf '%s\n' "$default_config" > "$CONFIG"
parity_case "invalid explicit model does not fall back to configured default" reject_invalid_explicit_pin

printf '%s\n' '{broken' > "$CONFIG"
for value in $'vendor/\001' $'vendor/\177' $'vendor/model\n'; do
    parity_case "control byte in environment model fails admissions and dispatch" \
        expect_probe "control byte admitted" "fail $all_actions" "CHEAPER_INFERENCE_MODEL=$value"
done

malformed_config() {
    if probe dispatch >/dev/null 2>&1 || ! probe dispatch CHEAPER_INFERENCE_MODEL=vendor/explicit >/dev/null 2>&1; then
        printf '%s\n' "malformed config or explicit override mishandled"
        return 1
    fi
}
parity_case "malformed config fails closed but valid environment pin remains usable" malformed_config

rm -f "$CONFIG"
parity_case "missing model fails all admissions and dispatch" expect_probe "missing model admitted" "fail $all_actions"
parity_case "qualified availability accepts an exact pin without another configured model" \
    expect_probe "qualified pin required a redundant default" available PROBE_AGENT=cheaperinference-agent:vendor/pinned
for model in '' $'vendor/\001' $'vendor/\177' 'bad;model'; do
    parity_case "invalid qualified pin fails availability and dispatch" \
        expect_probe "invalid qualified pin admitted" "fail available qualified" "PROBE_AGENT=cheaperinference-agent:$model"
done
parity_case "invalid allowlist fallback fails dispatch" \
    expect_probe "control-byte fallback admitted" "fail dispatch resolved" \
    CHEAPER_INFERENCE_MODEL=vendor/blocked CHEAPER_INFERENCE_ALLOWED_MODELS=$'vendor/\001'

valid_fallback() {
    local command_text
    if ! command_text="$(probe dispatch CHEAPER_INFERENCE_MODEL=vendor/blocked CHEAPER_INFERENCE_ALLOWED_MODELS=vendor/allowed 2>/dev/null)" ||
       [[ "$command_text" != *'--model vendor/allowed'* ]]; then
        printf '%s\n' "valid fallback rejected"
        return 1
    fi
}
parity_case "valid bare allowlist fallback remains supported" valid_fallback
parity_case "whitespace-only key fails local admissions" \
    expect_probe "blank key admitted" "fail available health detection readiness" \
    CHEAPER_INFERENCE_MODEL=vendor/model 'CHEAPER_INFERENCE_API_KEY=   '

native_precedence() {
    if [[ "$(probe resolved CHEAPER_INFERENCE_MODEL=vendor/primary)" != vendor/primary ]] ||
       probe resolved OPENAI_COMPAT_MODEL=vendor/generic >/dev/null 2>&1 ||
       [[ "$(probe resolved CHEAPER_INFERENCE_MODEL=vendor/primary OCTOPUS_CHEAPERINFERENCE_MODEL=vendor/secondary)" != vendor/primary ]]; then
        printf '%s\n' "native model resolution diverged from dispatch"
        return 1
    fi
}
parity_case "native model resolution shares every documented environment pin and precedence" native_precedence

CUSTOM_CONFIG="$TEST_TMP_DIR/custom-providers.json"
printf '%s\n' '{"providers":{"cheaperinference":{"default":"vendor/custom-model"}}}' > "$CUSTOM_CONFIG"
custom_config() {
    if ! probe "pass $all_actions" "OCTOPUS_PROVIDERS_CONFIG=$CUSTOM_CONFIG" ||
       [[ "$(probe resolved "OCTOPUS_PROVIDERS_CONFIG=$CUSTOM_CONFIG")" != vendor/custom-model ]]; then
        printf '%s\n' "custom config rejected or changed"
        return 1
    fi
}
parity_case "custom provider config remains consistent across native resolution and admissions" custom_config

qualified_health() {
    if ! probe health-qualified >/dev/null 2>&1 ||
       ! probe health-qualified CHEAPER_INFERENCE_MODEL='bad;model' >/dev/null 2>&1 ||
       probe health-qualified PROBE_MODEL=$'vendor/\001' >/dev/null 2>&1; then
        printf '%s\n' "qualified health rejected the resolved pin or admitted controls"
        return 1
    fi
}
parity_case "qualified health honors the resolved pin without a default and over an invalid environment pin" qualified_health
parity_case "explicit-only model cannot be selected by an allowlist fallback" \
    expect_probe "explicit-only automatic fallback admitted" "fail resolved dispatch" \
    CHEAPER_INFERENCE_MODEL=vendor/blocked CHEAPER_INFERENCE_ALLOWED_MODELS=gpt-6-astra

explicit_user_pin() {
    if [[ "$(probe resolved CHEAPER_INFERENCE_MODEL=gpt-6-astra)" != gpt-6-astra ]] ||
       ! probe dispatch CHEAPER_INFERENCE_MODEL=gpt-6-astra >/dev/null 2>&1 ||
       ! probe qualified PROBE_AGENT=cheaperinference-agent:gpt-6-astra >/dev/null 2>&1; then
        printf '%s\n' "explicit user pin rejected"
        return 1
    fi
}
parity_case "explicit-only model remains usable through an explicit user pin" explicit_user_pin

parity_finish
test_summary
