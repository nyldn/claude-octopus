#!/usr/bin/env bash
# Contract tests for expensive, explicit-only frontier models.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Frontier model policy"

export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"

source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
source "$PROJECT_ROOT/scripts/lib/provider-versions.sh"

test_case "Fable 5.1 and Astra are canonical catalog entries"
if is_known_model claude-fable-5-1 && is_known_model gpt-6-astra &&
   grep -Fxq claude-fable-5-1 < <(octo_model_ids) &&
   grep -Fxq gpt-6-astra < <(octo_model_ids); then
    test_pass
else
    test_fail "missing claude-fable-5-1 or gpt-6-astra from canonical catalog"
fi

test_case "frontier metadata matches provider capabilities and rollout state"
fable_catalog="$(get_model_catalog claude-fable-5-1)"
astra_catalog="$(get_model_catalog gpt-6-astra)"
if [[ "$fable_catalog" == "1000|yes|yes|yes|claude|premium|active" &&
      "$astra_catalog" == "1050|yes|yes|yes|codex|premium|limited" ]]; then
    test_pass
else
    test_fail "unexpected frontier metadata: fable=$fable_catalog astra=$astra_catalog"
fi

test_case "frontier policy makes both models explicit-only and non-automatic"
if [[ "$(get_model_policy claude-fable-5-1)" == "explicit|no|0|1|general" &&
      "$(get_model_policy gpt-6-astra)" == "explicit|no|0|1|limited" ]] &&
   ! octo_model_auto_eligible claude-fable-5-1 &&
   ! octo_model_auto_eligible gpt-6-astra; then
    test_pass
else
    test_fail "expensive frontier models became eligible for automatic routing"
fi

test_case "Astra identity is canonical across transport namespaces"
canonical_forms=(
    "gpt-6-astra"
    "codex:gpt-6-astra"
    "openai/gpt-6-astra"
    "openrouter:openai/gpt-6-astra"
)
canonical_ok=true
for form in "${canonical_forms[@]}"; do
    if [[ "$(octo_model_canonical_id "$form")" != "gpt-6-astra" ]] ||
       [[ "$(get_model_policy "$form")" != "explicit|no|0|1|limited" ]] ||
       octo_model_automatic_target_allowed "$form" openrouter; then
        canonical_ok=false
    fi
done
if [[ "$canonical_ok" == "true" ]]; then
    test_pass
else
    test_fail "an Astra namespace bypassed canonical policy"
fi

test_case "Fable 5.1 docs separate host and SDK-seat prerequisites"
if grep -Fq 'Claude Code v2.1.255 or newer' "$PROJECT_ROOT/README.md" &&
   grep -Fq 'Claude Code v2.1.255 or newer' "$PROJECT_ROOT/CLAUDE.md" &&
   grep -Fq 'CLAUDE_SDK_API_KEY' "$PROJECT_ROOT/README.md" &&
   grep -Fq 'claude-agent' "$PROJECT_ROOT/README.md"; then
    test_pass
else
    test_fail "Fable 5.1 runtime prerequisites are incomplete"
fi

test_case "Fable README distinguishes ordinary pins from exact security seats"
if grep -Fq 'Exact model-qualified Fable security seats fail closed' "$PROJECT_ROOT/README.md"; then
    test_pass
else
    test_fail "Fable README omits the exact-seat security exception"
fi

test_case "model-config exposes explicit-only policy beside frontier models"
model_config_output="$(HOME="$TEST_TMP_DIR/home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" models 2>/dev/null)"
if grep -E '^  gpt-6-astra[[:space:]].*premium[[:space:]]+explicit[[:space:]]+limited$' <<< "$model_config_output" >/dev/null &&
   grep -E '^  claude-fable-5-1[[:space:]].*premium[[:space:]]+explicit[[:space:]]+active$' <<< "$model_config_output" >/dev/null; then
    test_pass
else
    test_fail "model-config hides the explicit-only frontier policy"
fi

test_case "model-config refuses frontier models on literal automatic configuration surfaces"
config_home="$TEST_TMP_DIR/config-home"
mkdir -p "$config_home"
if HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" tier standard codex gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" tier budget codex codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex.frontier gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" route review codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" route-role reviewer codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude claude-fable-5-1 >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex gpt-6-astra --session >/dev/null 2>&1; then
    test_fail "explicit-only model was accepted by an automatic config surface"
else
    session_model="$(jq -r '.overrides.codex // empty' "$config_home/.claude-octopus/config/providers.json")"
    if [[ -z "$session_model" ]]; then
        test_pass
    else
        test_fail "rejected Astra override was still persisted"
    fi
fi

test_case "lower-level provider setter refuses stored frontier models"
provider_home="$TEST_TMP_DIR/provider-home"
if HOME="$provider_home" PROJECT_ROOT="$PROJECT_ROOT" bash -c '
    validate_model_name() { [[ -n "${1:-}" ]]; }
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
    ! set_provider_model codex gpt-6-astra >/dev/null 2>&1 &&
        ! set_provider_model openrouter openai/gpt-6-astra >/dev/null 2>&1 &&
        ! set_provider_model claude claude-fable-5-1 --session >/dev/null 2>&1
'; then
    test_pass
else
    test_fail "set_provider_model allowed an explicit-only model into providers.json"
fi

test_case "Fable 5.2 remains explicit-only without changing the escalation target"
if is_known_model claude-fable-5-2 &&
   [[ "$(get_model_policy anthropic/claude-fable-5-2)" == "explicit|no|0|0|general" ]] &&
   ! octo_model_automatic_target_allowed claude:claude-fable-5-2 claude &&
   ! HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude claude-fable-5-2 >/dev/null 2>&1 &&
   [[ "$(bash -c 'source "$1/scripts/lib/fable5.sh"; printf "%s" "$FABLE5_MODEL_ID"' _ "$PROJECT_ROOT")" == claude-fable-5-1 ]]; then
    test_pass
else
    test_fail "Fable 5.2 became an automatic target or replaced the saved escalation identity"
fi

test_case "Fable 5.2 client support starts at Claude Code 2.1.321"
if ! octo_claude_model_version_ok 2.1.320 claude-fable-5-2 &&
   ! octo_claude_model_version_ok unknown claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.321 claude:claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.322 claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.255 claude-fable-5-1; then
    test_pass
else
    test_fail "Fable 5.2 CLI floor is missing or changed Fable 5.1 support"
fi

test_case "legacy Fable remains explicit-only"
if [[ "$(get_model_policy claude-fable-5)" == "explicit|no|0|0|general" ]] &&
   ! octo_model_auto_eligible claude-fable-5; then
    test_pass
else
    test_fail "legacy Fable policy drifted"
fi

test_case "unknown models fail closed for automatic routing"
if [[ "$(get_model_policy invented-frontier-model)" == "explicit|no|0|0|unknown" ]] &&
   ! octo_model_auto_eligible invented-frontier-model &&
   ! octo_model_automatic_target_allowed invented-frontier-model codex &&
   octo_model_automatic_target_allowed vendor/custom-model commandcode; then
    test_pass
else
    test_fail "unknown model admission ignored provider custom-model policy"
fi

test_case "current direct API prices are represented exactly"
if [[ "$(get_model_pricing claude-fable-5-1 claude)" == "10.00:50.00" &&
      "$(get_model_pricing gpt-6-astra codex)" == "10.00:50.00" &&
      "$(get_model_pricing openai/gpt-6-astra openrouter)" == "10.00:50.00" &&
      "$(get_model_pricing gpt-5.6-sol codex)" == "5.00:30.00" &&
      "$(get_model_pricing gpt-5.6-terra codex)" == "2.00:12.00" &&
      "$(get_model_pricing gpt-5.6-luna codex)" == "0.20:1.20" &&
      "$(get_model_pricing claude-sonnet-5 claude)" == "2.00:10.00" ]]; then
    test_pass
else
    test_fail "frontier or adjacent model pricing is stale"
fi

test_case "namespaced Astra pricing applies the long-context rule"
if [[ "$(octo_effective_model_pricing openai/gpt-6-astra 300000 10 50)" == "20.000000:75.000000" ]]; then
    test_pass
else
    test_fail "namespaced Astra missed its request-size tariff"
fi

test_case "Astra cost estimates include the long-context multiplier"
is_api_based_provider() { return 0; }
estimate_tokens() { printf '%s\n' 300000; }
astra_long_cost="$(estimate_agent_call_cost codex-api gpt-6-astra ignored)"
estimate_tokens() { printf '%s\n' 272000; }
astra_threshold_cost="$(estimate_agent_call_cost codex-api gpt-6-astra ignored)"
if [[ "$astra_long_cost" == "51.000000" && "$astra_threshold_cost" == "29.920000" ]]; then
    test_pass
else
    test_fail "Astra multiplier mismatch: long=$astra_long_cost threshold=$astra_threshold_cost"
fi

test_case "native usage parsing preserves separate input and output counts"
SUPPORTS_NATIVE_TASK_METRICS=true
SUPPORTS_OTEL_SPEED=false
parse_task_metrics $'<usage>\ninput_tokens: 272001\noutput_tokens: 127999\ntotal_tokens: 400000\ntool_uses: 3\nduration_ms: 1000\n</usage>'
if [[ "${_PARSED_INPUT_TOKENS:-}" == "272001" &&
      "${_PARSED_OUTPUT_TOKENS:-}" == "127999" &&
      "$_PARSED_TOKENS" == "400000" ]]; then
    test_pass
else
    test_fail "native usage parser discarded input/output token counts"
fi

test_case "session usage prices Astra from native input and output counts"
DRY_RUN=false
log() { :; }
init_usage_tracking
: > "${USAGE_FILE}.log"
record_agent_complete "astra-native-split" codex-api gpt-6-astra "" frontier \
    400000 0 1 272001 127999
native_usage="$(generate_usage_json | jq -r '.calls[-1] | [.input_tokens, .output_tokens, .total_tokens, .cost_usd] | join(":")')"
if [[ "$native_usage" == "272001:127999:400000:15.039945" ]]; then
    test_pass
else
    test_fail "session usage lost native token counts or Astra pricing: $native_usage"
fi

test_case "dry-run usage tracking leaves no start artifact"
DRY_RUN=true
dry_metrics_id="$(record_agent_start codex-api gpt-6-astra ignored frontier)"
if [[ -n "$dry_metrics_id" && ! -e "$WORKSPACE_DIR/.agent-start-$dry_metrics_id" ]]; then
    test_pass
else
    test_fail "dry-run usage tracking created a start artifact"
fi
DRY_RUN=false

test_case "session usage uses the measured prompt when only native total is available"
estimate_tokens() { printf '%s\n' 272001; }
prompt_metrics_id="$(record_agent_start codex-api gpt-6-astra ignored frontier)"
record_agent_complete "$prompt_metrics_id" codex-api gpt-6-astra "" frontier 400000 0 1
fallback_usage="$(generate_usage_json | jq -r '.calls[-1] | [.input_tokens, .output_tokens, .total_tokens, .cost_usd] | join(":")')"
if [[ "$fallback_usage" == "272001:127999:400000:15.039945" ]]; then
    test_pass
else
    test_fail "session usage ignored measured prompt tokens: $fallback_usage"
fi

test_case "legacy metrics tracking uses canonical Astra input and output pricing"
source "$PROJECT_ROOT/scripts/metrics-tracker.sh"
if [[ "$(get_model_cost openai/gpt-6-astra)" == "10.00" &&
      "$(get_model_cost codex:gpt-6-astra)" == "10.00" ]]; then
    test_pass
else
    test_fail "legacy metrics pricing did not canonicalize namespaced Astra IDs"
fi

test_case "legacy metrics tracking uses native Astra input and output counts"
METRICS_BASE="$TEST_TMP_DIR/metrics"
mkdir -p "$METRICS_BASE"
init_metrics_tracking
metrics_id="astra-test"
printf '%s|%s\n' "$(date +%s)" 300000 > "$METRICS_BASE/.agent-start-$metrics_id"
record_agent_complete "$metrics_id" codex gpt-6-astra "" frontier 400000 0 1 272001 127999
metrics_cost="$(jq -r '.phases[0].estimated_cost_usd' "$METRICS_BASE/metrics-session.json")"
if [[ "$metrics_cost" == "15.0399" ]]; then
    test_pass
else
    test_fail "legacy metrics tracker discarded native input/output counts: $metrics_cost"
fi

test_case "legacy metrics token totals include estimated prompt and output"
metrics_id="estimated-token-test"
printf '%s|%s\n' "$(date +%s)" 300 > "$METRICS_BASE/.agent-start-$metrics_id"
record_agent_complete "$metrics_id" codex gpt-5.6-sol "$(printf '%400s' '')" frontier
estimated_tokens="$(jq -r '.phases[1].estimated_tokens' "$METRICS_BASE/metrics-session.json")"
if [[ "$estimated_tokens" == "400" ]]; then
    test_pass
else
    test_fail "legacy metrics tracker recorded $estimated_tokens estimated tokens instead of 400"
fi

test_case "Astra requires the Codex release that added its catalog entry"
if ! octo_codex_model_version_ok 0.153.0 gpt-6-astra &&
   ! octo_codex_model_version_ok 0.153.0 openai/gpt-6-astra &&
   octo_codex_model_version_ok 0.153.1 gpt-6-astra &&
   octo_codex_model_version_ok 0.153.3 gpt-6-astra &&
   ! octo_codex_model_version_ok unknown gpt-6-astra &&
   octo_codex_model_version_ok 0.144.0 gpt-5.6-sol; then
    test_pass
else
    test_fail "Astra's model-specific Codex version gate is missing"
fi

test_case "Codex command construction refuses Astra on an old CLI"
PLUGIN_DIR="$PROJECT_ROOT"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
fake_codex_bin="$TEST_TMP_DIR/fake-codex-bin"
mkdir -p "$fake_codex_bin"
cat > "$fake_codex_bin/codex" <<'EOF'
#!/bin/sh
printf 'codex-cli %s\n' "${OCTOPUS_TEST_CODEX_VERSION:?}"
EOF
chmod +x "$fake_codex_bin/codex"
if PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
   _build_codex_exec_command gpt-6-astra '--sandbox workspace-write' '' >/dev/null 2>&1; then
    test_fail "old Codex CLI was allowed to dispatch Astra"
else
    astra_command="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
        _build_codex_exec_command gpt-6-astra '--sandbox workspace-write' '' 2>/dev/null || true)"
    if [[ "$astra_command" == 'codex exec --skip-git-repo-check --model gpt-6-astra --sandbox workspace-write -' ]]; then
        test_pass
    else
        test_fail "supported Codex CLI could not dispatch an explicit Astra pin"
    fi
fi

test_case "Astra version lookup ignores the removed environment override"
reported_version="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
    OCTO_CODEX_VERSION_OVERRIDE=9.9.9 octo_codex_installed_version)"
if [[ "$reported_version" == "0.153.0" ]]; then
    test_pass
else
    test_fail "version lookup trusted OCTO_CODEX_VERSION_OVERRIDE: $reported_version"
fi

for model in gpt-6.2-sol gpt-6.2-astra; do
    # Sol is the Codex default; Astra stays an explicit pin. Both need 0.171.0.
    test_case "$model keeps its routing policy and needs Codex 0.171.0 or later"
    if [[ "$model" == gpt-6.2-sol ]]; then
        auto_ok() { octo_model_auto_eligible "$1" && octo_model_automatic_target_allowed "codex:$1" codex; }
    else
        auto_ok() { ! octo_model_auto_eligible "$1" && ! octo_model_automatic_target_allowed "codex:$1" codex; }
    fi
    if auto_ok "$model" &&
       ! octo_codex_model_version_ok unknown "$model" &&
       ! PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.170.0 \
            _build_codex_exec_command "$model" '--sandbox read-only' '' >/dev/null 2>&1 &&
       command_line="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.171.0 \
            _build_codex_exec_command "$model" '--sandbox read-only' '')" &&
       [[ "$command_line" == "codex exec --skip-git-repo-check --model $model --sandbox read-only -" ]]; then
        test_pass
    else
        test_fail "$model violated its routing policy or minimum-version contract"
    fi
done

test_summary
