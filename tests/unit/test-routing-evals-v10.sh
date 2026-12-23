#!/usr/bin/env bash
set -euo pipefail

suite_path=${BASH_SOURCE[0]}
orig_pwd=$(pwd -P)
case $suite_path in
    /*) ;;
    *) suite_path=$orig_pwd/$suite_path ;;
esac
SUITE_DIR=$(CDPATH='' cd -P -- "${suite_path%/*}" && pwd -P)

# shellcheck source=tests/helpers/c3b-group-supervisor.sh
source "$SUITE_DIR/../helpers/c3b-group-supervisor.sh"

if [[ ${1:-} != --group ]]; then
    c3b_run_groups "$suite_path" \
        routing-evals-v10 \
        automatic-peer \
        cross-model-review \
        debate-routing \
        frontier-escalation \
        knowledge-routing \
        model-aware-seats \
        native-first-routing \
        persona-spawn-routing \
        provider-neutral-design-review \
        review-provider-report \
        routing \
        routing-features-consumers \
        routing-preview \
        routing-rules \
        summarizer-routing \
        tangle-reformat-agent-routing \
        tangle-subtask-allowlist-routing
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

# Isolate every group from ambient provider model allowlists (explicit restriction
# tests set their own allowlists inline).
while IFS= read -r _allowlist_var; do
    if [[ "$_allowlist_var" == *_ALLOWED_MODELS ]]; then
        unset "$_allowlist_var" 2>/dev/null || true
    fi
done < <(compgen -v || true)

case $group_name in
routing-evals-v10)
# Deterministic v10 routing and Fable dispatch-gate evaluations.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "v10 routing evaluations"

PROFILE_LIB="$PROJECT_ROOT/scripts/lib/execution-profile.sh"
FABLE_LIB="$PROJECT_ROOT/scripts/lib/fable5.sh"
DISPATCH_LIB="$PROJECT_ROOT/scripts/lib/dispatch.sh"
CASES="$PROJECT_ROOT/data/routing/v10-eval-cases.json"

test_case "routing evaluation fixture is valid v10 JSON"
if jq -e '.schema_version == "10.0" and (.cases | length >= 9)' "$CASES" >/dev/null; then
    test_pass
else
    test_fail "routing fixture is missing or invalid"
fi

while IFS= read -r case_json; do
    id="$(jq -r '.id' <<< "$case_json")"
    prompt="$(jq -r '.prompt' <<< "$case_json")"
    role="$(jq -r '.role' <<< "$case_json")"
    phase="$(jq -r '.phase' <<< "$case_json")"
    policy="$(jq -r '.policy' <<< "$case_json")"
    user_pin="$(jq -r '.user_pin // ""' <<< "$case_json")"
    project_pin="$(jq -r '.project_pin // ""' <<< "$case_json")"
    author_model="$(jq -r '.author_model // ""' <<< "$case_json")"
    candidate_verifier="$(jq -r '.candidate_verifier // ""' <<< "$case_json")"
    requires_independent="$(jq -r '.requires_independent // false' <<< "$case_json")"
    expected_class="$(jq -r '.expected_class' <<< "$case_json")"
    expected_provider="$(jq -r '.expected_provider' <<< "$case_json")"
    expected_model="$(jq -r '.expected_model' <<< "$case_json")"
    expected_reason="$(jq -r '.expected_reason' <<< "$case_json")"
    expected_coverage="$(jq -r '.expected_coverage // "not-required"' <<< "$case_json")"

    test_case "eval case: $id"
    actual_class="$(bash -c 'source "$1"; octo_route_task_class "$2" "$3" "$4"' _ "$PROFILE_LIB" "$prompt" "$role" "$phase")"
    actual_decision="$(bash -c 'source "$1"; octo_route_decision "$2" "$3" "$4" "$5" "$6" "$7" "$8"' _ \
        "$PROFILE_LIB" "$actual_class" "$policy" "$user_pin" "$project_pin" \
        "$requires_independent" "$author_model" "$candidate_verifier")"
    if [[ "$actual_class" == "$expected_class" ]] &&
       jq -e --arg provider "$expected_provider" --arg model "$expected_model" \
         --arg reason "$expected_reason" --arg coverage "$expected_coverage" \
         '.provider == $provider and .model == $model and .reason == $reason and .coverage == $coverage' \
         <<< "$actual_decision" >/dev/null; then
        test_pass
    else
        test_fail "expected $expected_class/$expected_provider/$expected_model/$expected_reason/$expected_coverage; got $actual_class/$actual_decision"
    fi
done < <(jq -c '.cases[]' "$CASES")

test_case "evaluated premium routing selects Opus 5.5 when the host supports it"
opus55_decision="$(SUPPORTS_OPUS_5_5=true bash -c \
    'source "$1"; octo_route_decision premium eval "" "" false "" ""' \
    _ "$PROFILE_LIB")"
if jq -e '.provider == "claude-opus" and .model == "claude-opus-5-5" and .reason == "eval-premium"' \
    <<< "$opus55_decision" >/dev/null; then
    test_pass
else
    test_fail "Opus 5.5-capable premium route returned: $opus55_decision"
fi

test_case "cross-vendor verification selects Opus 5.5 when the host supports it"
opus55_review="$(SUPPORTS_OPUS_5_5=true bash -c \
    'source "$1"; octo_route_decision review eval "" "" true gpt-6.2-sol ""' \
    _ "$PROFILE_LIB")"
if jq -e '.provider == "claude-opus" and .model == "claude-opus-5-5" and .reason == "cross-vendor-verifier" and .coverage == "independent"' \
    <<< "$opus55_review" >/dev/null; then
    test_pass
else
    test_fail "Opus 5.5-capable verifier route returned: $opus55_review"
fi

test_case "evaluated premium routing prefers Opus 5.6 when the host supports it"
opus56_decision="$(SUPPORTS_CLAUDE_5_6=true SUPPORTS_OPUS_5_5=true bash -c \
    'source "$1"; octo_route_decision premium eval "" "" false "" ""' \
    _ "$PROFILE_LIB")"
if jq -e '.provider == "claude-opus" and .model == "claude-opus-5-6"' <<< "$opus56_decision" >/dev/null; then
    test_pass
else
    test_fail "Opus 5.6-capable premium route returned: $opus56_decision"
fi

test_case "Fable input gate accepts the default byte ceiling exactly"
if bash -c 'source "$1"; fable5_prompt_within_budget 524288' _ "$FABLE_LIB"; then
    test_pass
else
    test_fail "524288 bytes must be accepted by the default ceiling"
fi

test_case "Fable input gate rejects a prompt one byte over the ceiling"
set +e
bash -c 'source "$1"; fable5_prompt_within_budget 524289' _ "$FABLE_LIB"
over_rc=$?
set -e
if [[ "$over_rc" -eq 1 ]]; then
    test_pass
else
    test_fail "524289 bytes must be rejected with status 1, got $over_rc"
fi

test_case "Fable input gate rejects an invalid configured ceiling"
set +e
OCTOPUS_FABLE5_MAX_INPUT_BYTES=invalid bash -c 'source "$1"; fable5_prompt_within_budget 1' _ "$FABLE_LIB"
gate_rc=$?
set -e
if [[ "$gate_rc" -eq 2 ]]; then
    test_pass
else
    test_fail "invalid ceiling must return 2, got $gate_rc"
fi

test_case "dispatch prompt measurement counts UTF-8 bytes rather than characters"
byte_count="$(bash -c 'source "$1"; octo_prompt_byte_length "éé"' _ "$DISPATCH_LIB")"
if [[ "$byte_count" == 4 ]]; then
    test_pass
else
    test_fail "expected two UTF-8 characters to measure 4 bytes, got ${byte_count:-<empty>}"
fi

test_case "prompt byte measurement is owned by the shared agent spec"
agent_spec_bytes="$(bash -c 'source "$1/scripts/lib/agent-spec.sh"; octo_prompt_byte_length "éé"' _ "$PROJECT_ROOT")"
if [[ "$agent_spec_bytes" == 4 ]]; then
    test_pass
else
    test_fail "expected agent-spec to measure two UTF-8 characters as 4 bytes, got ${agent_spec_bytes:-<empty>}"
fi

test_case "retain-current never claims independent review coverage"
retain_decision="$(bash -c 'source "$1"; octo_route_decision review off "" "" true gpt-6.2-sol ""' _ "$PROFILE_LIB")"
if jq -e '.model == "retain-current" and .coverage == "degraded-verifier-unresolved"' <<< "$retain_decision" >/dev/null; then
    test_pass
else
    test_fail "unresolved verifier claimed coverage: $retain_decision"
fi

for route_case in \
    'composer-2.5|cursor-agent' \
    'cursor-agent-auto|cursor-agent' \
    'cursor-grok-4.6-high|cursor-agent' \
    'grok-4-fast|grok'; do
    route_model="${route_case%%|*}"
    expected_provider="${route_case#*|}"
    test_case "model route: $route_model uses $expected_provider"
    route_decision="$(bash -c 'source "$1"; octo_route_decision balanced off "$2" "" false "" ""' _ "$PROFILE_LIB" "$route_model")"
    if jq -e --arg provider "$expected_provider" --arg model "$route_model" \
        '.provider == $provider and .model == $model' <<< "$route_decision" >/dev/null; then
        test_pass
    else
        test_fail "expected $route_model to use $expected_provider, got $route_decision"
    fi
done

test_case "both synchronous and background dispatch pass byte counts to command routing"
if grep -q 'octo_prompt_byte_length.*enhanced_prompt' "$PROJECT_ROOT/scripts/lib/agent-sync.sh" &&
   grep -q 'octo_prompt_byte_length.*enhanced_prompt' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_pass
else
    test_fail "one or more dispatch paths still use a character count"
fi

test_case "oversized Fable escalation falls back before dispatch"
decision="$(OCTOPUS_FABLE5_ROUTING=escalate bash -c '
  source "$1"
  fable5_resolve_dispatch_model claude-opus-5 architect claude-opus define 524289
' _ "$FABLE_LIB")"
if jq -e '.requested_model == "claude-fable-5-1" and .resolved_model == "claude-opus-5" and .reason == "prompt-budget-fallback"' <<< "$decision" >/dev/null; then
    test_pass
else
    test_fail "oversized Fable decision was not a pre-dispatch Opus fallback: $decision"
fi

test_case "refusal recovery selects the non-Fable fallback"
decision="$(bash -c 'source "$1"; fable5_recovery_decision claude-fable-5 refusal' _ "$FABLE_LIB")"
if jq -e '.resolved_model == "claude-opus-5" and .reason == "refusal-fallback"' <<< "$decision" >/dev/null; then
    test_pass
else
    test_fail "refusal recovery was not auditable: $decision"
fi

test_case "quota exhaustion selects the non-Fable fallback"
decision="$(bash -c 'source "$1"; fable5_recovery_decision claude-fable-5 quota-exhausted' _ "$FABLE_LIB")"
if jq -e '.resolved_model == "claude-opus-5" and .reason == "quota-fallback"' <<< "$decision" >/dev/null; then
    test_pass
else
    test_fail "quota recovery was not auditable: $decision"
fi

test_case "model resolver applies eval class only when no higher-precedence route exists"
empty_home="$TEST_TMP_DIR/empty-home"
mkdir -p "$empty_home"
resolved="$(HOME="$empty_home" OCTOPUS_ROUTING_POLICY=eval OCTOPUS_TASK_CLASS=mechanical \
  PLUGIN_DIR="$PROJECT_ROOT" bash -c '
    log(){ :; }
    source "$1/scripts/lib/models.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model codex codex-standard develop implementer
  ' _ "$PROJECT_ROOT")"
if [[ "$resolved" == "gpt-5.6-luna" ]]; then
    test_pass
else
    test_fail "mechanical eval route should resolve Luna, got $resolved"
fi

test_case "explicit provider model pin outranks eval class in the resolver"
resolved="$(HOME="$empty_home" OCTOPUS_ROUTING_POLICY=eval OCTOPUS_TASK_CLASS=mechanical \
  OCTOPUS_CODEX_MODEL=gpt-6.2-sol PLUGIN_DIR="$PROJECT_ROOT" bash -c '
    log(){ :; }
    source "$1/scripts/lib/models.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model codex codex-standard develop implementer
  ' _ "$PROJECT_ROOT")"
if [[ "$resolved" == "gpt-6.2-sol" ]]; then
    test_pass
else
    test_fail "explicit model pin must outrank eval route, got $resolved"
fi

test_case "recorded project eval policy applies before generic model defaults"
policy_home="$TEST_TMP_DIR/policy-home"
mkdir -p "$policy_home/.claude-octopus/config"
printf '%s\n' '{"routing":{"policy":"eval"},"providers":{"codex":{"default":"gpt-6.2-sol"}}}' \
  > "$policy_home/.claude-octopus/config/providers.json"
resolved="$(HOME="$policy_home" OCTOPUS_TASK_CLASS=mechanical PLUGIN_DIR="$PROJECT_ROOT" bash -c '
    log(){ :; }
    source "$1/scripts/lib/models.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model codex codex-standard develop implementer
  ' _ "$PROJECT_ROOT")"
if [[ "$resolved" == "gpt-5.6-luna" ]]; then
    test_pass
else
    test_fail "recorded eval policy did not select Luna before generic default: $resolved"
fi

test_case "explicit project role route outranks recorded eval policy"
printf '%s\n' '{"routing":{"policy":"eval","roles":{"implementer":{"provider":"codex","model":"gpt-6.2-sol"}}},"providers":{"codex":{"default":"gpt-6.1-terra"}}}' \
  > "$policy_home/.claude-octopus/config/providers.json"
resolved="$(HOME="$policy_home" OCTOPUS_TASK_CLASS=mechanical PLUGIN_DIR="$PROJECT_ROOT" bash -c '
    log(){ :; }
    source "$1/scripts/lib/models.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model codex codex-standard develop implementer
  ' _ "$PROJECT_ROOT")"
if [[ "$resolved" == "gpt-6.2-sol" ]]; then
    test_pass
else
    test_fail "explicit project role route must outrank eval policy: $resolved"
fi

test_case "oversized Fable prompt is absent from the generated provider command"
command="$(env -u OCTOPUS_PROVIDERS_CONFIG HOME="$TEST_TMP_DIR/no-config" OCTOPUS_FABLE5_ROUTING=escalate SUPPORTS_SDK_MODEL_CAPS=false \
  SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true SUPPORTS_OPUS_4_7=true \
  SUPPORTS_EFFORT_COMMAND=false SUPPORTS_XHIGH_EFFORT=false \
  PLUGIN_DIR="$PROJECT_ROOT" bash -c '
    log(){ :; }
    export _BARE_OPT= OCTOPUS_PLATFORM=Linux
    source "$1/scripts/lib/model-resolver.sh"
    source "$1/scripts/lib/agents.sh"
    source "$1/scripts/lib/dispatch.sh"
    get_agent_command claude-opus define architect 524289
  ' _ "$PROJECT_ROOT" 2>/dev/null)"
if [[ "$command" == *"--model claude-opus-5"* && "$command" != *"claude-fable-5"* ]]; then
    test_pass
else
    test_fail "oversized prompt serialized a Fable dispatch: $command"
fi

test_case "single Fable seat cap survives command substitutions in one durable run"
cap_workspace="$TEST_TMP_DIR/fable-cap-workspace"
mkdir -p "$cap_workspace"
cap_decisions="$(WORKSPACE_DIR="$cap_workspace" OCTOPUS_RUN_ID=cap-run \
  OCTOPUS_FABLE5_ROUTING=escalate bash -c '
    source "$1/scripts/lib/run-contract.sh"
    source "$1/scripts/lib/fable5.sh"
    first="$(fable5_resolve_dispatch_model claude-opus-5 architect claude-opus define 100)"
    second="$(fable5_resolve_dispatch_model claude-opus-5 strategist claude-opus define 100)"
    printf "%s\n%s\n" "$first" "$second"
  ' _ "$PROJECT_ROOT")"
if [[ "$(sed -n '1p' <<< "$cap_decisions" | jq -r '.resolved_model + ":" + .reason')" == "claude-fable-5-1:fable-selected" ]] &&
   [[ "$(sed -n '2p' <<< "$cap_decisions" | jq -r '.resolved_model + ":" + .reason')" == "claude-opus-5:seat-cap-fallback" ]]; then
    test_pass
else
    test_fail "durable one-seat cap was not enforced: $cap_decisions"
fi

test_case "Fable dispatch preview does not consume the durable one-seat claim"
preview_workspace="$TEST_TMP_DIR/fable-preview-workspace"
mkdir -p "$preview_workspace"
preview_decisions="$(WORKSPACE_DIR="$preview_workspace" OCTOPUS_RUN_ID=preview-run \
  OCTOPUS_FABLE5_ROUTING=escalate bash -c '
    source "$1/scripts/lib/run-contract.sh"
    source "$1/scripts/lib/fable5.sh"
    preview="$(OCTOPUS_DISPATCH_PREVIEW=true fable5_resolve_dispatch_model claude-opus-5 architect claude-opus define 100)"
    actual="$(fable5_resolve_dispatch_model claude-opus-5 architect claude-opus define 100)"
    printf "%s\n%s\n" "$preview" "$actual"
  ' _ "$PROJECT_ROOT")"
if [[ "$(sed -n '1p' <<< "$preview_decisions" | jq -r '.resolved_model + ":" + .reason')" == "claude-fable-5-1:fable-preview" ]] &&
   [[ "$(sed -n '2p' <<< "$preview_decisions" | jq -r '.resolved_model + ":" + .reason')" == "claude-fable-5-1:fable-selected" ]]; then
    test_pass
else
    test_fail "preview consumed or misreported the Fable seat: $preview_decisions"
fi

test_summary
;;

automatic-peer)
# Automatic Premium peer policy and receipt contract.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Automatic Premium peer check"

export HOME="$TEST_TMP_DIR/home"
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
mkdir -p "$HOME"

source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/automatic-peer.sh"
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"

printf '%s\n' '{"cost_mode":"premium"}' > "$OCTOPUS_PROVIDERS_CONFIG"
unset FORCE_TIER OCTOPUS_COST_MODE OCTOPUS_PREMIUM_PEER_CHECK OCTOPUS_AUTO_PEER_ACTIVE OCTOPUS_AUTO_PEER_CHECKED

test_case "Premium config enables the automatic policy without a flag"
if octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "Premium config did not enable the automatic peer policy"
fi

test_case "Budget and Standard do not add an automatic peer"
non_premium_ok=true
for mode in budget standard; do
    OCTOPUS_COST_MODE="$mode" bash -c 'source "$1"; ! octo_auto_peer_should_run coding standard' _ "$PROJECT_ROOT/scripts/lib/automatic-peer.sh" || non_premium_ok=false
done
if [[ "$non_premium_ok" == true ]]; then
    test_pass
else
    test_fail "non-Premium cost mode enabled the automatic peer policy"
fi
unset OCTOPUS_COST_MODE

test_case "an explicit --premium tier enables Premium when no cost mode is configured"
rm -f "$OCTOPUS_PROVIDERS_CONFIG"
FORCE_TIER=premium
if octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "explicit premium tier did not enable the policy"
fi
unset FORCE_TIER
printf '%s\n' '{"cost_mode":"premium"}' > "$OCTOPUS_PROVIDERS_CONFIG"

test_case "a persisted Budget mode wins over an explicit Premium tier"
printf '%s\n' '{"cost_mode":"budget"}' > "$OCTOPUS_PROVIDERS_CONFIG"
FORCE_TIER=premium
if ! octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "explicit Premium tier overrode the persisted Budget mode"
fi
unset FORCE_TIER
printf '%s\n' '{"cost_mode":"premium"}' > "$OCTOPUS_PROVIDERS_CONFIG"

test_case "an explicit quick tier suppresses the Premium peer"
FORCE_TIER=trivial
if ! octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "explicit quick tier did not suppress the Premium peer"
fi
unset FORCE_TIER

test_case "the automatic addition has one explicit opt-out"
OCTOPUS_PREMIUM_PEER_CHECK=off
if ! octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "automatic peer opt-out was ignored"
fi
unset OCTOPUS_PREMIUM_PEER_CHECK

test_case "the persisted preference disables only the automatic addition"
mkdir -p "$HOME/.claude-octopus"
printf '%s\n' '{"premium_peer_check":"off"}' > "$HOME/.claude-octopus/preferences.json"
if ! octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "persisted Premium peer preference was ignored"
fi
rm -f "$HOME/.claude-octopus/preferences.json"

test_case "quick and specialized routes skip the automatic peer"
skipped=true
for pair in "coding direct" "coding lightweight" "research standard" "diamond-develop standard" "crossfire-squeeze full" "image standard"; do
    set -- $pair
    if octo_auto_peer_should_run "$1" "$2"; then
        skipped=false
    fi
done
if [[ "$skipped" == true ]]; then
    test_pass
else
    test_fail "a quick or specialized route was admitted"
fi

test_case "the automatic check records one independent peer result"
export RESULTS_DIR="$TEST_TMP_DIR/results"
export OCTOPUS_COST_MODE=premium
export OCTOPUS_AUTO_PEER_RUN_ID=automatic-peer-test
export OCTOPUS_AUTO_PEER_CHECKED=false
peer_calls_file="$TEST_TMP_DIR/peer-calls"
rm -f "$peer_calls_file"
octo_agent_spec_provider() {
    case "$1" in
        codex*) printf '%s\n' codex ;;
        claude*) printf '%s\n' claude ;;
        *) printf '%s\n' unknown ;;
    esac
}
get_agent_model() {
    case "$1" in
        codex*) printf '%s\n' gpt-5.6-sol ;;
        claude*) printf '%s\n' claude-opus-5 ;;
        *) return 1 ;;
    esac
}
is_agent_available_v2() { return 0; }
run_agent_sync() {
    printf '%s\n' call >> "$peer_calls_file"
    printf '%s\n' 'peer finding: inspect the changed error path'
}
octo_auto_peer_run coding standard "implement the error-path change" codex-standard "owner completed the implementation"
receipt="$RESULTS_DIR/automatic-peer-test.automatic-peer.json"
if [[ "$(wc -l < "$peer_calls_file" | tr -d ' ')" -eq 1 ]] &&
   jq -e '.status == "reviewed" and .attempts == 1 and .independent == true and .owner.output_sha256 != "" and .peer.output_sha256 != ""' "$receipt" >/dev/null; then
    test_pass
else
    test_fail "expected one independent peer attempt and a hashed receipt"
fi

test_case "repeated calls in one workflow are idempotent"
octo_auto_peer_run coding standard "implement the error-path change" codex-standard "owner completed the implementation"
if [[ "$(wc -l < "$peer_calls_file" | tr -d ' ')" -eq 1 ]]; then
    test_pass
else
    test_fail "automatic peer ran more than once for one workflow"
fi

test_case "same-family peer output is not claimed as independent"
rm -f "$RESULTS_DIR/.same-family.automatic-peer.claim" "$RESULTS_DIR/same-family.automatic-peer.json"
export OCTOPUS_AUTO_PEER_RUN_ID=same-family
export OCTOPUS_AUTO_PEER_CHECKED=false
get_agent_model() {
    case "$1" in
        codex*) printf '%s\n' gpt-5.6-sol ;;
        claude*) printf '%s\n' gpt-5.6-sol ;;
        *) return 1 ;;
    esac
}
octo_auto_peer_run coding standard "same-family test" codex-standard "owner result"
if jq -e '.status == "skipped" and .independent == false and .attempts == 0' "$RESULTS_DIR/same-family.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "same-family result was dispatched or marked independent"
fi

test_case "an unknown concrete model family is not inferred from its executor"
rm -f "$RESULTS_DIR/.unknown-family.automatic-peer.claim" "$RESULTS_DIR/unknown-family.automatic-peer.json"
export OCTOPUS_AUTO_PEER_RUN_ID=unknown-family
export OCTOPUS_AUTO_PEER_CHECKED=false
get_agent_model() {
    case "$1" in
        codex*) printf '%s\n' tenant-deployment ;;
        claude*) printf '%s\n' tenant-peer ;;
        *) return 1 ;;
    esac
}
is_agent_available_v2() { return 0; }
octo_auto_peer_run coding standard "unknown family test" codex-standard "owner result"
if jq -e '.status == "skipped" and .independent == false and .attempts == 0' "$RESULTS_DIR/unknown-family.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "unknown model family was inferred from an executor alias"
fi

test_case "an unavailable peer is never counted as independent"
rm -f "$RESULTS_DIR/.unavailable.automatic-peer.claim" "$RESULTS_DIR/unavailable.automatic-peer.json"
export OCTOPUS_AUTO_PEER_RUN_ID=unavailable
export OCTOPUS_AUTO_PEER_CHECKED=false
get_agent_model() {
    case "$1" in
        codex*) printf '%s\n' gpt-5.6-sol ;;
        claude*) printf '%s\n' claude-opus-5 ;;
        *) return 1 ;;
    esac
}
is_agent_available_v2() { return 1; }
octo_auto_peer_run coding standard "unavailable test" codex-standard "owner result"
if jq -e '.status == "skipped" and .independent == false and .attempts == 0' "$RESULTS_DIR/unavailable.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "unavailable peer was counted as independent"
fi

test_case "nested automatic peer calls are suppressed"
export OCTOPUS_AUTO_PEER_ACTIVE=true
if ! octo_auto_peer_should_run coding standard; then
    test_pass
else
    test_fail "nested automatic peer call was admitted"
fi

test_case "the native /octo:auto command uses the shared automatic runtime"
if grep -q 'scripts/orchestrate\.sh" auto' "$PROJECT_ROOT/commands/auto.md" &&
   grep -q 'auto --workflow' "$PROJECT_ROOT/commands/auto.md"; then
    test_pass
else
    test_fail "native /octo:auto does not document the shared workflow override"
fi

source "$PROJECT_ROOT/scripts/lib/routing.sh"
test_case "explicit parallel intent remains owned by the parallel workflow"
if [[ "$(classify_task 'decompose this into parallel work packages')" == parallel ]]; then
    test_pass
else
    test_fail "parallel intent fell through to a single-owner route"
fi

test_case "explicit native intents do not fall into the automatic peer path"
unset OCTOPUS_AUTO_PEER_ACTIVE OCTOPUS_AUTO_PEER_CHECKED
native_routing_ok=true
for pair in \
    "run the complete lifecycle for this feature:native-embrace" \
    "write unit tests for the payment adapter:native-tdd" \
    "add unit tests for the payment adapter:native-tdd" \
    "create a pitch deck for the board:native-deck" \
    "create a deck for the board:native-deck" \
    "use all providers for this assessment:native-multi" \
    "debug the authentication crash:native-debug" \
    "fix the payment bug:native-debug" \
    "prototype a queue adapter to measure throughput:native-plan" \
    "write tests for both payment adapters in parallel:parallel"; do
    native_prompt="${pair%%:*}"
    native_type="${pair##*:}"
    [[ "$(classify_task "$native_prompt")" == "$native_type" ]] || native_routing_ok=false
done
if [[ "$native_routing_ok" == true ]] &&
   octo_auto_peer_should_run coding standard "implement the retry handler" &&
   ! octo_auto_peer_should_run general standard "run the complete lifecycle for this feature" &&
   ! octo_auto_peer_should_run coding standard "write unit tests for the payment adapter" &&
   ! octo_auto_peer_should_run coding standard "add unit tests for the payment adapter" &&
   ! octo_auto_peer_should_run general standard "create a pitch deck for the board" &&
   ! octo_auto_peer_should_run general standard "create a deck for the board" &&
   ! octo_auto_peer_should_run coding standard "fix the payment bug" &&
   ! octo_auto_peer_should_run coding standard "write tests in parallel" &&
   ! octo_auto_peer_should_run design standard "prototype a queue adapter to measure throughput"; then
    test_pass
else
    test_fail "an explicit native intent was classified or peer-admitted as generic work"
fi

test_case "the nested-peer guard survives isolated provider environments"
guard_result=$(OCTOPUS_AUTO_PEER_ACTIVE=true OCTOPUS_AUTO_PEER_RUN_ID=guard-test \
    bash -c '
        source "$1/scripts/lib/provider-routing.sh"
        build_provider_env codex
        "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''printf "%s %s\\n" "${OCTOPUS_AUTO_PEER_ACTIVE:-missing}" "${OCTOPUS_AUTO_PEER_RUN_ID:-missing}"'\''
    ' _ "$PROJECT_ROOT")
if [[ "$guard_result" == "true guard-test" ]]; then
    test_pass
else
    test_fail "isolated provider environment dropped the nested-peer guard (got: $guard_result)"
fi

test_case "dispatch marker failure prevents an unaccounted provider launch"
marker_target="$TEST_TMP_DIR/missing-marker-dir/dispatch"
marker_called="$TEST_TMP_DIR/marker-called"
rm -rf "${marker_target%/*}" "$marker_called"
marker_rc=0
if OCTOPUS_AUTO_PEER_DISPATCH_MARKER="$marker_target" \
    run_with_timeout 1 bash -c 'printf launched > "$1"' _ "$marker_called" >/dev/null 2>&1; then
    marker_rc=0
else
    marker_rc=$?
fi
if [[ "$marker_rc" -eq 74 && ! -e "$marker_called" ]]; then
    test_pass
else
    test_fail "provider command remained reachable after marker persistence failed"
fi

test_case "/octo:auto runs the owner and one peer without --peer"
unset OCTOPUS_AUTO_PEER_ACTIVE
export OCTOPUS_AUTO_PEER_CHECKED=false
export OCTOPUS_AUTO_PEER_RUN_ID=auto-route-test
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
rm -f "$peer_calls_file"
source "$PROJECT_ROOT/scripts/lib/auto-route.sh"
MAGENTA='' BLUE='' YELLOW='' CYAN='' GREEN='' RED='' NC=''
FORCE_TIER='' FORCE_BRANCH='' VERBOSE=false DRY_RUN=false KNOWLEDGE_WORK_MODE=false CI=''
classify_task() { printf '%s\n' coding; }
estimate_complexity() { printf '%s\n' 2; }
get_tier_name() { printf '%s\n' standard; }
evaluate_branch_condition() { printf '%s\n' standard; }
get_branch_display() { printf '%s\n' standard; }
detect_context() { printf '%s\n' code:local; }
get_context_display() { printf '%s\n' local; }
get_context_info() { :; }
classify_cynefin() { printf '%s\n' complicated; }
detect_response_mode() { printf '%s\n' standard; }
load_user_config() { :; }
get_tiered_agent() { printf '%s\n' codex-standard; }
get_agent_command() { printf '%s\n' 'codex --model gpt-5.6-sol'; }
log() { :; }
record_task_metric() { :; }
octo_agent_spec_provider() {
    case "$1" in
        codex*) printf '%s\n' codex ;;
        claude*) printf '%s\n' claude ;;
        *) printf '%s\n' unknown ;;
    esac
}
get_agent_model() {
    case "$1" in
        codex*) printf '%s\n' gpt-5.6-sol ;;
        claude*) printf '%s\n' claude-opus-5 ;;
        *) return 1 ;;
    esac
}
is_agent_available_v2() { return 0; }
octo_provider_allowed() { return 0; }
run_agent_sync() {
    printf '%s\n' "$5" >> "$peer_calls_file"
    if [[ "$5" == auto-route ]]; then
        # The owner is executed with the nested-peer guard set. This nested
        # attempt must not claim the root workflow's peer slot.
        OCTOPUS_AUTO_PEER_RUN_ID=auto-route-test \
            octo_auto_peer_run coding standard "nested owner route" codex-standard "nested owner result"
        printf '%s\n' 'owner result'
    else
        printf '%s\n' 'peer result'
    fi
}
spawn_agent() {
    [[ "${DRY_RUN:-false}" == true ]] || printf '%s\n' 'unexpected async dispatch' >> "$peer_calls_file"
}

test_case "a confirmed workflow takes precedence over reclassification"
selected_workflow_output=$(auto_route "the original request is intentionally ambiguous" "debug")
if grep -q 'Native workflow requested: /octo:debug' <<< "$selected_workflow_output"; then
    test_pass
else
    test_fail "confirmed workflow was reclassified instead of preserved"
fi

test_case "an invalid workflow selection falls back to classification"
invalid_workflow_output=$(DRY_RUN=true auto_route "implement the error-path change" "../debug")
if grep -q 'Detected Type: coding' <<< "$invalid_workflow_output"; then
    test_pass
else
    test_fail "invalid workflow selection did not fall back to classification"
fi

test_case "parallel intent is not short-circuited by direct response mode"
parallel_route_file="$TEST_TMP_DIR/parallel-route"
rm -f "$parallel_route_file"
classify_task() { printf '%s\n' parallel; }
detect_response_mode() { printf '%s\n' direct; }
parallel_execute() { printf '%s\n' dispatched > "$parallel_route_file"; }
detect_trivial_task() { printf '%s\n' trivial; }
handle_trivial_task() { printf '%s\n' swallowed > "$parallel_route_file"; }
export OCTOPUS_COST_TIER=balanced
if parallel_output=$(auto_route "decompose this into parallel work packages") &&
   grep -q 'Native workflow requested: /octo:parallel' <<< "$parallel_output" &&
   [[ ! -e "$parallel_route_file" ]]; then
    test_pass
else
    test_fail "parallel intent did not reach the /octo:parallel handoff"
fi
unset OCTOPUS_COST_TIER
unset -f detect_trivial_task handle_trivial_task

classify_task() { printf '%s\n' coding; }
detect_response_mode() { printf '%s\n' standard; }
if auto_route "implement the error-path change"; then
    route_receipt="$RESULTS_DIR/auto-route-test.automatic-peer.json"
    if [[ "$(wc -l < "$peer_calls_file" | tr -d ' ')" -eq 2 ]] &&
       jq -e '.status == "reviewed" and .independent == true and .owner.model == "gpt-5.6-sol"' "$route_receipt" >/dev/null; then
        test_pass
    else
        test_fail "auto route did not run exactly one owner and one independent peer"
    fi
else
    test_fail "auto route returned a failure"
fi

test_case "dry-run Premium auto routing launches no owner or peer"
export DRY_RUN=true
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$peer_calls_file"
auto_route "implement the error-path change"
if [[ ! -s "$peer_calls_file" ]]; then
    test_pass
else
    test_fail "dry-run auto routing launched a provider"
fi
unset DRY_RUN

test_case "large owner results are bounded without a pipefail abort"
export OCTOPUS_AUTO_PEER_RUN_ID=large-owner
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$RESULTS_DIR/.large-owner.automatic-peer.claim" "$RESULTS_DIR/large-owner.automatic-peer.json"
large_owner=""
for ((i=0; i<13000; i++)); do large_owner+="x"; done
octo_auto_peer_run coding standard "large owner test" codex-standard "$large_owner"
if jq -e '.status == "reviewed" and .attempts == 1' "$RESULTS_DIR/large-owner.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "large owner result prevented a bounded peer review"
fi

test_case "a pre-dispatch failure is not counted as a provider attempt"
export OCTOPUS_AUTO_PEER_RUN_ID=pre-dispatch-failure
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$RESULTS_DIR/.pre-dispatch-failure.automatic-peer.claim" "$RESULTS_DIR/pre-dispatch-failure.automatic-peer.json"
run_agent_sync() { return 74; }
octo_auto_peer_run coding standard "pre-dispatch failure test" codex-standard "owner result"
if jq -e '.status == "unavailable" and .attempts == 0 and (.reason | startswith("peer dispatch was not started"))' \
    "$RESULTS_DIR/pre-dispatch-failure.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "pre-dispatch failure was counted as a provider attempt"
fi

test_case "a pre-dispatch exit 1 is not counted as a provider attempt"
export OCTOPUS_AUTO_PEER_RUN_ID=pre-dispatch-exit-one
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$RESULTS_DIR/.pre-dispatch-exit-one.automatic-peer.claim" "$RESULTS_DIR/pre-dispatch-exit-one.automatic-peer.json"
run_agent_sync() { return 1; }
octo_auto_peer_run coding standard "pre-dispatch exit one test" codex-standard "owner result"
if jq -e '.status == "unavailable" and .attempts == 0 and (.reason | startswith("peer dispatch was not started"))' \
    "$RESULTS_DIR/pre-dispatch-exit-one.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "pre-dispatch exit 1 was counted as a provider attempt"
fi

test_case "a provider failure after dispatch counts one attempt"
export OCTOPUS_AUTO_PEER_RUN_ID=provider-failure
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$RESULTS_DIR/.provider-failure.automatic-peer.claim" "$RESULTS_DIR/provider-failure.automatic-peer.json"
run_agent_sync() {
    printf '%s\n' started > "$OCTOPUS_AUTO_PEER_DISPATCH_MARKER"
    return 1
}
octo_auto_peer_run coding standard "provider failure test" codex-standard "owner result"
if jq -e '.status == "unavailable" and .attempts == 1 and (.reason | startswith("peer execution failed"))' \
    "$RESULTS_DIR/provider-failure.automatic-peer.json" >/dev/null; then
    test_pass
else
    test_fail "provider failure after dispatch did not count one attempt"
fi

test_case "receipt failures are reported as unrecorded"
export OCTOPUS_AUTO_PEER_RUN_ID=receipt-failure
export OCTOPUS_AUTO_PEER_CHECKED=false
rm -f "$RESULTS_DIR/.receipt-failure.automatic-peer.claim" "$RESULTS_DIR/receipt-failure.automatic-peer.json"
log() { printf '%s\n' "$*" >&2; }
octo_auto_peer_write_receipt() { return 1; }
receipt_output="$(octo_auto_peer_run coding standard "receipt failure test" codex-standard "owner result" 2>&1)"
if [[ "$receipt_output" == *"unrecorded"* ]] && [[ ! -e "$RESULTS_DIR/receipt-failure.automatic-peer.json" ]]; then
    test_pass
else
    test_fail "receipt failure was presented as a recorded result"
fi

test_summary
;;

cross-model-review)
# Tests cross-model review scoring 4x10 (v8.19.0)

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "Cross-Model Review Scoring (4x10)"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_score_function_exists() {
    test_case "score_cross_model_review function exists"

    if grep -q "score_cross_model_review()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "score_cross_model_review function not found"
    fi
}

test_scorecard_function_exists() {
    test_case "format_review_scorecard function exists"

    if grep -q "format_review_scorecard()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "format_review_scorecard function not found"
    fi
}

test_cross_model_reviewer_function_exists() {
    test_case "get_cross_model_reviewer function exists"

    if grep -q "get_cross_model_reviewer()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "get_cross_model_reviewer function not found"
    fi
}

test_review_4x10_env_var() {
    test_case "OCTOPUS_REVIEW_4X10 env var defined with default false"

    if grep -q 'OCTOPUS_REVIEW_4X10.*false' "$ALL_SRC"; then
        test_pass
    else
        test_fail "OCTOPUS_REVIEW_4X10 default not false"
    fi
}

test_explicit_score_extraction() {
    test_case "Explicit 'Security: N/10' pattern extraction"

    local func_body
    func_body=$(sed -n '/^score_cross_model_review()/,/^}/p' "$ALL_SRC")

    # v9.5: score function uses bash regex vars (_re_sec, _re_rel, etc.)
    if grep -q '_re_sec.*ecurity.*10' <<< "$func_body" && grep -q '_re_rel.*eliability.*10' <<< "$func_body"; then
        test_pass
    else
        test_fail "Explicit score extraction patterns not found"
    fi
}

test_heuristic_scoring() {
    test_case "Heuristic fallback for missing dimensions"

    local func_body
    func_body=$(sed -n '/^score_cross_model_review()/,/^}/p' "$ALL_SRC")

    if grep -q "vulnerab\|injection\|xss" <<< "$func_body" && grep -q "crash\|unstable" <<< "$func_body"; then
        test_pass
    else
        test_fail "Heuristic keyword patterns not found"
    fi
}

test_scorecard_format() {
    test_case "Scorecard has visual bar chart format"

    local func_body
    func_body=$(sed -n '/^format_review_scorecard()/,/^}/p' "$ALL_SRC")

    if grep -q "Security:" <<< "$func_body" && \
       grep -q "Reliability:" <<< "$func_body" && \
       grep -q "Performance:" <<< "$func_body" && \
       grep -q "Accessibility:" <<< "$func_body"; then
        test_pass
    else
        test_fail "Scorecard dimensions not all present"
    fi
}

test_cross_model_assignment() {
    test_case "Cross-model reviewer assignment (codex->agy, agy->codex)"

    local func_body
    func_body=$(sed -n '/^get_cross_model_reviewer()/,/^}/p' "$ALL_SRC")

    # Google seat is agy (Gemini CLI sunset 2026-06-18): codex author -> agy
    # reviewer, agy author -> codex reviewer.
    if grep -q 'codex.*agy' <<< "$func_body" && grep -q 'agy.*codex' <<< "$func_body"; then
        test_pass
    else
        test_fail "Cross-model assignment not correct"
    fi
}

test_4x10_gate_in_ink_deliver() {
    test_case "4x10 gate check in ink_deliver"

    if sed -n '/^ink_deliver()/,/^}/p' "$ALL_SRC" | grep "OCTOPUS_REVIEW_4X10" >/dev/null; then
        test_pass
    else
        test_fail "4x10 gate not in ink_deliver"
    fi
}

test_4x10_default_off() {
    test_case "4x10 gate is off by default"

    # The env var defaults to false, so the gate should not trigger
    if grep -q 'OCTOPUS_REVIEW_4X10:-false' "$ALL_SRC" || \
       grep -q 'OCTOPUS_REVIEW_4X10.*false' "$ALL_SRC"; then
        test_pass
    else
        test_fail "4x10 gate default is not false"
    fi
}

test_dry_run_with_review_scoring() {
    test_case "Dry-run works with cross-model review code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n ink "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_score_function_exists
test_scorecard_function_exists
test_cross_model_reviewer_function_exists
test_review_4x10_env_var
test_explicit_score_extraction
test_heuristic_scoring
test_scorecard_format
test_cross_model_assignment
test_4x10_gate_in_ink_deliver
test_4x10_default_off
test_dry_run_with_review_scoring

rm -f "$ALL_SRC"
test_summary
;;

debate-routing)
# Tests debate command routing and dry-run behavior

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "Debate Command Routing"

test_debate_command_exists() {
    test_case "Debate command pattern exists in orchestrate.sh"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if grep -q "debate|deliberate|consensus)" "$orchestrate"; then
        test_pass
    else
        test_fail "Debate command pattern not found"
        return 1
    fi
}

test_debate_submodule_check() {
    test_case "Debate command checks for submodule"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    # Should check for .dependencies/claude-skills/skills/debate.md
    if grep -q ".dependencies/claude-skills/skills/debate.md" "$orchestrate"; then
        test_pass
    else
        test_fail "Missing submodule check in debate command"
        return 1
    fi
}

test_debate_sets_environment_vars() {
    test_case "Debate command sets integration environment variables"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if grep -q "CLAUDE_OCTOPUS_DEBATE_MODE" "$orchestrate" && \
       grep -q "CLAUDE_CODE_SESSION" "$orchestrate"; then
        test_pass
    else
        test_fail "Missing environment variable setup"
        return 1
    fi
}

test_debate_shows_attribution() {
    test_case "Debate command output includes wolverin0 attribution"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if grep -A 20 "debate|deliberate|consensus)" "$orchestrate" | \
       grep -q "wolverin0"; then
        test_pass
    else
        test_fail "Missing attribution in command output"
        return 1
    fi
}

test_debate_command_help() {
    test_case "Debate command provides usage examples"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if grep -A 30 "debate|deliberate|consensus)" "$orchestrate" | \
       grep -q "Usage examples:"; then
        test_pass
    else
        test_fail "Missing usage examples"
        return 1
    fi
}

test_debate_dry_run() {
    test_case "Debate command works in dry-run mode"

    # Check if submodule is initialized
    if [[ ! -f "$PROJECT_ROOT/.dependencies/claude-skills/skills/debate.md" ]]; then
        test_skip "Submodule not initialized"
        return 0
    fi

    # Dry-run should not fail (it shows info, doesn't execute debate)
    local output
    if output=$(cd "$PROJECT_ROOT" && ./scripts/orchestrate.sh debate 2>&1) &&
       [[ $output == *"AI Debate Hub is active"* ]]; then
        test_pass
    else
        test_fail "Expected an active Debate Hub from the dry-run, got: $output"
        return 1
    fi
}

test_deliberate_alias() {
    test_case "Deliberate alias routes to same handler"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    # Should have debate|deliberate|consensus in same case statement
    if grep -q "debate|deliberate|consensus)" "$orchestrate"; then
        test_pass
    else
        test_fail "Deliberate alias not found"
        return 1
    fi
}

test_consensus_alias() {
    test_case "Consensus alias routes to same handler"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    # Should have debate|deliberate|consensus in same case statement
    if grep -q "debate|deliberate|consensus)" "$orchestrate"; then
        test_pass
    else
        test_fail "Consensus alias not found"
        return 1
    fi
}

test_debate_styles_documented() {
    test_case "Debate styles are documented in command output"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if grep -A 40 "debate|deliberate|consensus)" "$orchestrate" | \
       grep -q "quick" && \
       grep -A 40 "debate|deliberate|consensus)" "$orchestrate" | \
       grep -q "thorough" && \
       grep -A 40 "debate|deliberate|consensus)" "$orchestrate" | \
       grep -q "adversarial"; then
        test_pass
    else
        test_fail "Missing debate style documentation"
        return 1
    fi
}

test_debate_provider_checks_are_portable() {
    test_case "Debate skill rejects non-portable provider checks"

    local debate_skill="$PROJECT_ROOT/skills/skill-debate/SKILL.md"

    if grep -q "never use \`grep -P\`" "$debate_skill" && \
       grep -q "capture the exit code" "$debate_skill"; then
        test_pass
    else
        test_fail "Debate skill must forbid grep -P and fail-open shell checks"
        return 1
    fi
}

# Run all tests
test_debate_command_exists
test_debate_submodule_check
test_debate_sets_environment_vars
test_debate_shows_attribution
test_debate_command_help
test_debate_dry_run
test_deliberate_alias
test_consensus_alias
test_debate_styles_documented
test_debate_provider_checks_are_portable

test_summary
;;

frontier-escalation)
# Bounded premium-tier escalation for explicit-only frontier models.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Bounded frontier escalation"

export HOME="$TEST_TMP_DIR/home"
export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
# The suite owns routing state. Developer shell overrides must not replace the
# temporary providers.json values used to exercise Standard and Premium modes.
unset OCTOPUS_COST_MODE OCTOPUS_CODEX_MODEL OCTOPUS_CODEX_ALLOWED_MODELS \
    OCTOPUS_CLAUDE_MODEL OCTOPUS_OPUS_MODEL CLAUDE_MODEL OCTOPUS_CLAUDE_BIN
mkdir -p "$(dirname "$OCTOPUS_PROVIDERS_CONFIG")"

write_frontier_config() {
    local mode="$1" provider="$2" model="$3"
    jq -n --arg mode "$mode" --arg provider "$provider" --arg model "$model" '
      {
        version: "3.0",
        cost_mode: $mode,
        routing: {frontier: {($provider): {model: $model}}}
      }
    ' >"$OCTOPUS_PROVIDERS_CONFIG"
}

fake_bin="$TEST_TMP_DIR/bin"
mkdir -p "$fake_bin"
cat >"$fake_bin/codex" <<'EOF'
#!/usr/bin/env bash
printf 'codex-cli %s\n' "${OCTOPUS_TEST_CODEX_VERSION:-0.171.0}"
EOF
cat >"$fake_bin/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s (Claude Code)\n' "${OCTOPUS_TEST_CLAUDE_VERSION:-2.1.255}"
EOF
chmod +x "$fake_bin/codex" "$fake_bin/claude"
export PATH="$fake_bin:$PATH"

source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/provider-versions.sh"
source "$PROJECT_ROOT/scripts/lib/frontier-escalation.sh"

run_contract_root="$TEST_TMP_DIR/run-contract"
octo_run_contract_dir() {
    printf '%s\n' "$run_contract_root"
}

test_case "premium tier stores frontier models as bounded escalation policy"
config_home="$TEST_TMP_DIR/config-home"
mkdir -p "$config_home"
if HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier premium codex gpt-6-astra >/dev/null 2>&1 &&
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier premium claude claude-fable-5-1 >/dev/null 2>&1; then
    config_file="$config_home/.claude-octopus/config/providers.json"
    if jq -e '
        .routing.frontier.codex.model == "gpt-6-astra" and
        .routing.frontier.claude.model == "claude-fable-5-1" and
        .tiers.premium.codex == "default" and
        .tiers.premium.claude == "opus"
      ' "$config_file" >/dev/null; then
        test_pass
    else
        test_fail "premium frontier policy replaced literal tier routes"
    fi
else
    test_fail "premium tier rejected a bounded frontier target"
fi

test_case "legacy config migration preserves a newly saved frontier policy"
legacy_home="$TEST_TMP_DIR/legacy-home"
mkdir -p "$legacy_home/.claude-octopus/config"
jq -n '{version:"2.0", providers:{codex:{default:"gpt-6.2-sol"}}, routing:{}, tiers:{premium:{codex:"default"}}, overrides:{}}' \
    >"$legacy_home/.claude-octopus/config/providers.json"
if HOME="$legacy_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier premium codex gpt-6-astra >/dev/null 2>&1 &&
   HOME="$legacy_home" bash -c 'source "$1/scripts/lib/provider-routing.sh"; log() { :; }; migrate_provider_config' _ "$PROJECT_ROOT" >/dev/null 2>&1 &&
   jq -e '.version == "3.0" and .routing.frontier.codex.model == "gpt-6-astra"' \
      "$legacy_home/.claude-octopus/config/providers.json" >/dev/null; then
    test_pass
else
    test_fail "legacy migration discarded the saved frontier policy"
fi

test_case "frontier mismatch guidance names the target provider"
mismatch_output="$(HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
    tier premium claude gpt-6-astra 2>&1 || true)"
if [[ "$mismatch_output" == *"tier premium codex gpt-6-astra"* ]]; then
    test_pass
else
    test_fail "mismatch guidance suggested the wrong provider: $mismatch_output"
fi

test_case "non-premium and literal routing surfaces still reject frontier models"
if HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier standard codex gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier budget claude claude-fable-5-1 >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      route review codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      route-role architect codex:gpt-6-astra >/dev/null 2>&1; then
    test_fail "a literal automatic route admitted an explicit-only frontier model"
else
    test_pass
fi

test_case "model-config lists the bounded frontier policy and pin warning"
list_output="$(HOME="$config_home" OCTOPUS_CODEX_MODEL=gpt-6-astra \
    bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" list 2>/dev/null)"
if [[ "$list_output" == *"Bounded Frontier Escalation"* &&
      "$list_output" == *"codex: gpt-6-astra (1 dispatch/run"* &&
      "$list_output" == *"provider-wide pin disables bounded escalation"* ]]; then
    test_pass
else
    test_fail "model-config did not disclose frontier policy and pin interaction: $list_output"
fi

test_case "provider reset removes its bounded frontier policy"
if HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      reset codex >/dev/null 2>&1 &&
   ! jq -e '.routing.frontier.codex' "$config_file" >/dev/null; then
    test_pass
else
    test_fail "provider reset left the bounded Codex frontier policy active"
fi

test_case "Astra escalates one premium judgment dispatch and then falls back"
write_frontier_config premium codex gpt-6-astra
first_model="$(OCTOPUS_RUN_ID=astra-once OCTOPUS_MAX_COST_USD=5 OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
second_model="$(OCTOPUS_RUN_ID=astra-once OCTOPUS_MAX_COST_USD=5 OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol strategist codex define 4000)"
if [[ "$first_model" == gpt-6-astra && "$second_model" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "bounded Astra result: first=$first_model second=$second_model"
fi

test_case "Astra requires premium mode, a cost ceiling, and a supported CLI"
write_frontier_config standard codex gpt-6-astra
standard_model="$(OCTOPUS_RUN_ID=astra-standard OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
write_frontier_config premium codex gpt-6-astra
uncapped_model="$(OCTOPUS_RUN_ID=astra-uncapped \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
old_cli_model="$(OCTOPUS_RUN_ID=astra-old OCTOPUS_MAX_COST_USD=5 OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
restricted_model="$(OCTOPUS_RUN_ID=astra-restricted OCTOPUS_MAX_COST_USD=5 \
    OCTOPUS_CODEX_ALLOWED_MODELS=gpt-6.2-sol \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
if [[ "$standard_model" == gpt-6.2-sol && "$uncapped_model" == gpt-6.2-sol &&
      "$old_cli_model" == gpt-6.2-sol && "$restricted_model" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "Astra admission leaked: standard=$standard_model uncapped=$uncapped_model old=$old_cli_model restricted=$restricted_model"
fi

test_case "Astra projected list-price usage must fit the configured ceiling"
too_small_model="$(OCTOPUS_RUN_ID=astra-too-small OCTOPUS_MAX_COST_USD=0.01 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
large_enough_model="$(OCTOPUS_RUN_ID=astra-large-enough OCTOPUS_MAX_COST_USD=0.12 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
if [[ "$too_small_model" == gpt-6.2-sol && "$large_enough_model" == gpt-6-astra ]]; then
    test_pass
else
    test_fail "Astra ceiling was not enforced: too-small=$too_small_model large-enough=$large_enough_model"
fi

test_case "Astra pricing rules reject malformed request multipliers"
invalid_pricing_file="$TEST_TMP_DIR/invalid-pricing.tsv"
printf '%s\n' \
    $'model\tgpt-6-astra\t10\t50' \
    $'request-rule\tgpt-6-astra\t1000\t-1\t1' >"$invalid_pricing_file"
if OCTOPUS_MODEL_PRICING_FILE="$invalid_pricing_file" \
    octo_frontier_projected_cost gpt-6-astra 4000 >/dev/null 2>&1; then
    test_fail "malformed Astra request multipliers were accepted"
else
    test_pass
fi

test_case "Astra requires a measured non-empty prompt before claiming a seat"
unmeasured_model="$(OCTOPUS_RUN_ID=astra-unmeasured OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 0)"
if [[ "$unmeasured_model" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "Astra claimed an unmeasured dispatch: $unmeasured_model"
fi

test_case "Astra excludes security phases even for an eligible role"
security_phase_model="$(OCTOPUS_RUN_ID=astra-security-phase OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex security 4000)"
if [[ "$security_phase_model" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "Astra entered a security phase: $security_phase_model"
fi

test_case "Astra escalation excludes review, security, implementation, and exact seats"
review_model="$(OCTOPUS_RUN_ID=astra-review OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol code-reviewer codex review 4000)"
security_model="$(OCTOPUS_RUN_ID=astra-security OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol security-reviewer codex security 4000)"
implement_model="$(OCTOPUS_RUN_ID=astra-implement OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol implementer-heavy codex develop 4000)"
exact_model="$(OCTOPUS_RUN_ID=astra-exact OCTOPUS_MAX_COST_USD=5 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex:gpt-6.2-sol define 4000)"
if [[ "$review_model" == gpt-6.2-sol && "$security_model" == gpt-6.2-sol &&
      "$implement_model" == gpt-6.2-sol && "$exact_model" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "Astra escaped the judgment-only boundary"
fi

test_case "premium Claude policy activates the same bounded Fable path"
write_frontier_config premium claude claude-fable-5-1
source "$PROJECT_ROOT/scripts/lib/fable5.sh"
fable_model="$(OCTOPUS_RUN_ID=fable-premium \
    fable5_maybe_escalate claude-opus-5 architect claude-opus define)"
fable_off_model="$(OCTOPUS_RUN_ID=fable-premium-off OCTOPUS_FABLE5_ROUTING=off \
    fable5_maybe_escalate claude-opus-5 architect claude-opus define)"
if [[ "$fable_model" == claude-fable-5-1 && "$fable_off_model" == claude-opus-5 ]]; then
    test_pass
else
    test_fail "premium Claude policy or explicit stand-down failed: selected=$fable_model off=$fable_off_model"
fi

test_case "Astra and Fable share one frontier claim per run"
jq -n '
    {version:"3.0", cost_mode:"premium",
     routing:{frontier:{codex:{model:"gpt-6-astra"}, claude:{model:"claude-fable-5-1"}}}}
' >"$OCTOPUS_PROVIDERS_CONFIG"
shared_astra_model="$(OCTOPUS_RUN_ID=frontier-shared-claim OCTOPUS_MAX_COST_USD=5 \
    OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
    octo_frontier_maybe_escalate codex gpt-6.2-sol architect codex define 4000)"
shared_fable_model="$(OCTOPUS_RUN_ID=frontier-shared-claim \
    fable5_maybe_escalate claude-opus-5 architect claude-opus define)"
if [[ "$shared_astra_model" == gpt-6-astra && "$shared_fable_model" == claude-opus-5 ]]; then
    test_pass
else
    test_fail "frontier providers did not share one run claim: Astra=$shared_astra_model Fable=$shared_fable_model"
fi

test_case "premium Fable escalation requires a supported Claude CLI"
fable_old_model="$(OCTOPUS_RUN_ID=fable-old OCTOPUS_TEST_CLAUDE_VERSION=2.1.254 \
    fable5_maybe_escalate claude-opus-5 architect claude-opus define)"
if [[ "$fable_old_model" == claude-opus-5 ]]; then
    test_pass
else
    test_fail "old Claude CLI admitted bounded Fable escalation: $fable_old_model"
fi

test_case "premium Fable version check uses the configured Claude launcher"
cat >"$fake_bin/clarp" <<'EOF'
#!/usr/bin/env bash
printf '%s (Claude Code)\n' "${OCTOPUS_TEST_CLARP_VERSION:-2.1.255}"
EOF
chmod +x "$fake_bin/clarp"
configured_fable_model="$(OCTOPUS_RUN_ID=fable-configured-launcher \
    OCTOPUS_CLAUDE_BIN='clarp --strict-mcp-config' \
    fable5_maybe_escalate claude-opus-5 architect claude-opus define)"
if [[ "$configured_fable_model" == claude-fable-5-1 ]]; then
    test_pass
else
    test_fail "configured Claude launcher was not used for Fable version detection: $configured_fable_model"
fi

test_case "model-config refuses an Astra tier when the Codex CLI is too old"
unavailable_home="$TEST_TMP_DIR/unavailable-codex-home"
mkdir -p "$unavailable_home"
if ! HOME="$unavailable_home" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
      bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
      tier premium codex gpt-6-astra >/dev/null 2>&1 &&
   ! jq -e '.routing.frontier.codex' \
      "$unavailable_home/.claude-octopus/config/providers.json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "model-config saved an Astra policy below the Codex CLI floor"
fi

test_case "Codex command construction applies the bounded escalation decision"
write_frontier_config premium codex gpt-6-astra
PLUGIN_DIR="$PROJECT_ROOT"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
get_agent_model() { printf '%s\n' gpt-6.2-sol; }
octopus_resolve_reasoning_level() { printf '%s\n' high; }
octopus_resolve_reasoning_policy() { printf '%s\n' default; }
octopus_reasoning_cli_fragment() { :; }
first_command="$(OCTOPUS_RUN_ID=astra-dispatch OCTOPUS_MAX_COST_USD=5 \
    get_agent_command codex define architect 100)"
second_command="$(OCTOPUS_RUN_ID=astra-dispatch OCTOPUS_MAX_COST_USD=5 \
    get_agent_command codex define strategist 100)"
if [[ "$first_command" == *"--model gpt-6-astra"* &&
      "$second_command" == *"--model gpt-6.2-sol"* ]]; then
    test_pass
else
    test_fail "dispatch did not apply one bounded Astra seat: first=$first_command second=$second_command"
fi

test_summary
;;

knowledge-routing)
# Tests knowledge worker routing and intent detection (v6.0)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$SCRIPT_DIR/../helpers/mock-helpers.sh"
source "$PROJECT_ROOT/scripts/lib/routing.sh"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export OCTOPUS_SKIP_PROVIDER_PROBES=true
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "Knowledge Worker Routing (v6.0)"

output_matches() {
    local output="$1"
    local pattern="$2"
    grep -qi -- "$pattern" <<< "$output"
}

test_empathize_command() {
    test_case "empathize command executes in dry-run mode"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n empathize "synthesize user interview findings" 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "empathize should succeed in dry-run"
    if output_matches "$output" "empathize\|ux.*research"; then
        test_pass
    else
        test_fail "Should show empathize workflow indicator: $output"
    fi
}

test_advise_command() {
    test_case "advise command executes in dry-run mode"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n advise "analyze market entry strategy" 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "advise should succeed in dry-run"
    if output_matches "$output" "advise\|strategy\|consult"; then
        test_pass
    else
        test_fail "Should show advise workflow indicator: $output"
    fi
}

test_synthesize_command() {
    test_case "synthesize command executes in dry-run mode"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n synthesize "literature review on machine learning" 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "synthesize should succeed in dry-run"
    if output_matches "$output" "synthesize\|literature\|research"; then
        test_pass
    else
        test_fail "Should show synthesize workflow indicator: $output"
    fi
}

test_knowledge_toggle() {
    test_case "knowledge-toggle command works"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" knowledge-toggle 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "knowledge-toggle should succeed"
    if output_matches "$output" "knowledge.*mode\|on\|off"; then
        test_pass
    else
        test_fail "Should show mode toggle: $output"
    fi
}

test_intent_detection_ux_research() {
    test_case "Detects UX research intent correctly"

    local prompts=(
        "synthesize user interview findings"
        "create user personas from research"
        "journey map for onboarding flow"
        "analyze usability test results"
    )

    for prompt in "${prompts[@]}"; do
        if [[ "$(classify_task "$prompt")" != "knowledge-empathize" ]]; then
            test_fail "Should detect UX research intent for: $prompt"
            return 1
        fi
    done

    test_pass
}

test_intent_detection_strategy() {
    test_case "Detects strategy consulting intent correctly"

    local prompts=(
        "competitive analysis for our product"
        "SWOT analysis for market expansion"
        "business case for new feature"
        "market intelligence report"
    )

    for prompt in "${prompts[@]}"; do
        if [[ "$(classify_task "$prompt")" != "knowledge-advise" ]]; then
            test_fail "Should detect strategy intent for: $prompt"
            return 1
        fi
    done

    test_pass
}

test_intent_detection_literature() {
    test_case "Detects literature review intent correctly"

    local prompts=(
        "literature review on distributed systems"
        "research synthesis on AI safety"
        "systematic review of caching strategies"
        "identify research gaps in authentication"
    )

    for prompt in "${prompts[@]}"; do
        if [[ "$(classify_task "$prompt")" != "knowledge-synthesize" ]]; then
            test_fail "Should detect literature review intent for: $prompt"
            return 1
        fi
    done

    test_pass
}

test_new_intent_choices() {
    test_case "New intent choices 11-13 map correctly"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" help --full 2>&1)

    if output_matches "$output" "strategy.*consulting\|11"; then
        if output_matches "$output" "empathize\|advise\|synthesize"; then
            test_pass
        else
            test_fail "Should show knowledge worker commands in help"
        fi
    else
        test_fail "Should document new intent choices"
    fi
}

test_command_aliases() {
    test_case "Knowledge command aliases share their canonical dispatch arms"

    if grep -Fq '    empathize|empathy|ux-research)' "$PROJECT_ROOT/scripts/orchestrate.sh" &&
       grep -Fq '    advise|consult|strategy)' "$PROJECT_ROOT/scripts/orchestrate.sh" &&
       grep -Fq '    synthesize|synthesis|lit-review)' "$PROJECT_ROOT/scripts/orchestrate.sh"; then
        test_pass
    else
        test_fail "A knowledge command alias is detached from its canonical dispatch arm"
    fi
}

test_status_shows_mode() {
    test_case "status command shows current mode"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" status 2>&1)

    # Status output shows "Mode:" line with one of: Development, Knowledge, Auto-Detect
    if output_matches "$output" "Mode:.*Development\|Mode:.*Knowledge\|Mode:.*Auto-Detect"; then
        test_pass
    else
        test_fail "Status should show current mode"
    fi
}

test_dev_command() {
    test_case "dev command activates Dev mode"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" dev 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "dev command should succeed"
    if output_matches "$output" "Dev Mode"; then
        test_pass
    else
        test_fail "Should show Dev Mode activation"
    fi
}

test_mode_symmetry() {
    test_case "/octo:dev and /octo:km off both result in Dev mode"

    # First, enable knowledge mode
    "$PROJECT_ROOT/scripts/orchestrate.sh" knowledge-mode on >/dev/null 2>&1

    # Test dev command output
    local dev_output=$("$PROJECT_ROOT/scripts/orchestrate.sh" dev 2>&1)

    # Re-enable knowledge mode
    "$PROJECT_ROOT/scripts/orchestrate.sh" knowledge-mode on >/dev/null 2>&1

    # Test km off output
    local km_off_output=$("$PROJECT_ROOT/scripts/orchestrate.sh" knowledge-mode off 2>&1)

    # Both should indicate Dev mode
    if output_matches "$dev_output" "Dev Mode"; then
        if output_matches "$km_off_output" "Dev Mode"; then
            test_pass
        else
            test_fail "/octo:km off should show Dev Mode: $km_off_output"
        fi
    else
        test_fail "/octo:dev should show Dev Mode: $dev_output"
    fi
}

# Run all tests
test_empathize_command
test_advise_command
test_synthesize_command
test_knowledge_toggle
test_intent_detection_ux_research
test_intent_detection_strategy
test_intent_detection_literature
test_new_intent_choices
test_command_aliases
test_status_shows_mode
test_dev_command
test_mode_symmetry

test_summary
;;

model-aware-seats)
set -euo pipefail
SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Model-aware seats"
cd "$PROJECT_ROOT"

source scripts/lib/agent-spec.sh

test_case "agent spec separates executor and explicit model"
if [[ "$(octo_agent_spec_executor 'commandcode:stealth/ox-alpha')" == commandcode ]] && \
   [[ "$(octo_agent_spec_explicit_model 'commandcode:stealth/ox-alpha')" == stealth/ox-alpha ]]; then test_pass; else test_fail "agent spec parsing mismatch"; fi

test_case "agent spec slug is path-safe"
[[ "$(octo_agent_spec_slug 'commandcode:stealth/ox-alpha')" == commandcode_stealth_ox-alpha ]] && test_pass || test_fail "unexpected slug"

test_case "legacy executor aliases stay intact while provider identity is canonicalized"
if [[ "$(octo_agent_spec_executor 'codex-standard')" == codex-standard ]] && \
   [[ "$(octo_agent_spec_provider 'codex-standard')" == codex ]] && \
   [[ "$(octo_agent_spec_provider 'commandcode:stealth/ox-alpha')" == commandcode ]]; then
  test_pass
else
  test_fail "executor alias and provider identity were conflated"
fi

test_case "model family distinguishes MiniMax and OpenAI"
if [[ "$(octo_agent_spec_model_family 'commandcode:minimaxai/minimax-m3')" == minimax ]] && \
   [[ "$(octo_agent_spec_model_family 'codex:gpt-5.6-luna')" == openai ]]; then test_pass; else test_fail "model family mismatch"; fi

log(){ :; }
PLUGIN_DIR="$PROJECT_ROOT"
_BARE_OPT=""
source scripts/lib/utils.sh
source scripts/lib/validation.sh
source scripts/lib/model-resolver.sh
source scripts/lib/dispatch.sh

# Keep exact-model command-shape coverage independent of the host AGY catalog
# and any ambient provider model allowlists (restriction rejection is tested below).
# Provider catalog membership is covered by test-agy-provider.sh.
validate_agy_model_name() { validate_model_name "$1"; }

test_case "model-qualified dispatch preserves CommandCode and Codex pins"
cc_model="$(get_agent_model 'commandcode:stealth/ox-alpha' ceremony code-reviewer)"
codex_model="$(get_agent_model 'codex:gpt-5.6-luna' ceremony code-reviewer)"
cc_cmd="$(get_agent_command 'commandcode:stealth/ox-alpha' ceremony code-reviewer)"
codex_cmd="$(get_agent_command 'codex:gpt-5.6-luna' ceremony code-reviewer)"
if [[ "$cc_model" == stealth/ox-alpha && "$codex_model" == gpt-5.6-luna && "$cc_cmd" == *'commandcode-exec.sh stealth/ox-alpha'* && "$codex_cmd" == *'--model gpt-5.6-luna'* ]]; then test_pass; else test_fail "model-qualified dispatch mismatch"; fi

test_case "qualified contextual providers carry the exact model into dispatch"
exact_model='vendor/seat-exact-model'
agy_cmd="$(get_agent_command "agy:${exact_model}" review implementation-security-reviewer 2>/dev/null || true)"
claude_cmd="$(get_agent_command "claude:${exact_model}" review implementation-architecture-reviewer 2>/dev/null || true)"
opus_cmd="$(get_agent_command "claude-opus:${exact_model}" review implementation-architecture-reviewer 2>/dev/null || true)"
openrouter_cmd="$(get_agent_command "openrouter:${exact_model}" review implementation-diversity-reviewer 2>/dev/null || true)"
orcarouter_cmd="$(get_agent_command "orcarouter:${exact_model}" review implementation-diversity-reviewer 2>/dev/null || true)"
vibe_cmd="$(get_agent_command "vibe:${exact_model}" review implementation-diversity-reviewer 2>/dev/null || true)"
atlas_cmd="$(get_agent_command "atlascloud-agent:${exact_model}" review implementation-cve-reviewer 2>/dev/null || true)"
if [[ "$agy_cmd" == "env OCTOPUS_AGY_MODEL=${exact_model} $PROJECT_ROOT/scripts/helpers/agy-exec.sh" ]] && \
   [[ "$claude_cmd" == *"--model ${exact_model}"* ]] && \
   [[ "$opus_cmd" == *"--model ${exact_model}"* ]] && \
   [[ "$openrouter_cmd" == "openrouter_execute_model ${exact_model}" ]] && \
   [[ "$orcarouter_cmd" == "orcarouter_execute_model ${exact_model}" ]] && \
   [[ "$vibe_cmd" == *"OCTOPUS_VIBE_MODEL=${exact_model}"* ]] && \
   [[ "$atlas_cmd" == *"--provider atlascloud --model ${exact_model}"* ]] && \
   validate_agent_command "$agy_cmd" && \
   validate_agent_command "$claude_cmd" && \
   validate_agent_command "$opus_cmd" && \
   validate_agent_command "$openrouter_cmd" && \
   validate_agent_command "$orcarouter_cmd" && \
   validate_agent_command "$vibe_cmd" && \
   validate_agent_command "$atlas_cmd"; then
  test_pass
else
  test_fail "an exact contextual model was omitted: agy=[$agy_cmd] claude=[$claude_cmd] opus=[$opus_cmd] openrouter=[$openrouter_cmd] orcarouter=[$orcarouter_cmd] vibe=[$vibe_cmd] atlas=[$atlas_cmd]"
fi

test_case "Codex review dispatch enforces Astra's model-specific CLI floor"
fake_codex_bin="$TEST_TMP_DIR/fake-codex-bin"
mkdir -p "$fake_codex_bin"
cat > "$fake_codex_bin/codex" <<'EOF'
#!/bin/sh
printf 'codex-cli %s\n' "${OCTOPUS_TEST_CODEX_VERSION:?}"
EOF
chmod +x "$fake_codex_bin/codex"
astra_review_old_rc=0
astra_review_old="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
    get_agent_command 'codex-review:gpt-6-astra' review implementation-logic-reviewer 2>/dev/null)" || astra_review_old_rc=$?
astra_review_new="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
    get_agent_command 'codex-review:gpt-6-astra' review implementation-logic-reviewer 2>/dev/null || true)"
if [[ "$astra_review_old_rc" -ne 0 && -z "$astra_review_old" ]] &&
   [[ "$astra_review_new" == *'codex exec review --model gpt-6-astra'* ]]; then
  test_pass
else
  test_fail "Astra review floor mismatch: old_rc=$astra_review_old_rc old=[$astra_review_old] new=[$astra_review_new]"
fi

test_case "explicit Claude seats preserve dotted model IDs byte-for-byte"
claude_dotted_cmd="$(get_agent_command 'claude:claude-3.5-sonnet' review implementation-architecture-reviewer 2>/dev/null || true)"
opus_dotted_cmd="$(get_agent_command 'claude-opus:claude-3.5-sonnet' review implementation-architecture-reviewer 2>/dev/null || true)"
if [[ "$claude_dotted_cmd" == *'--model claude-3.5-sonnet'* ]] &&
   [[ "$opus_dotted_cmd" == *'--model claude-3.5-sonnet'* ]] &&
   [[ "$claude_dotted_cmd" != *'--model claude-3-5-sonnet'* ]] &&
   [[ "$opus_dotted_cmd" != *'--model claude-3-5-sonnet'* ]]; then
  test_pass
else
  test_fail "explicit dotted Claude model was normalized: claude=[$claude_dotted_cmd] opus=[$opus_dotted_cmd]"
fi

test_case "unqualified Claude routes retain legacy dotted-model normalization"
legacy_claude_cmd="$(OCTOPUS_CLAUDE_MODEL='claude-3.5-sonnet' get_agent_command claude review implementation-architecture-reviewer 2>/dev/null || true)"
legacy_opus_cmd="$(OCTOPUS_OPUS_MODEL='claude-3.5-sonnet' get_agent_command claude-opus review implementation-architecture-reviewer 2>/dev/null || true)"
if [[ "$legacy_claude_cmd" == *'--model claude-3-5-sonnet'* ]] &&
   [[ "$legacy_opus_cmd" == *'--model claude-3-5-sonnet'* ]]; then
  test_pass
else
  test_fail "legacy Claude normalization changed: claude=[$legacy_claude_cmd] opus=[$legacy_opus_cmd]"
fi

test_case "an explicit model blocked by restrictions fails instead of falling back"
OCTOPUS_CODEX_ALLOWED_MODELS='gpt-5.6-luna'
restricted_rc=0
restricted_out="$(get_agent_model 'codex:gpt-5.6-sol' review implementation-logic-reviewer 2>/dev/null)" || restricted_rc=$?
unset OCTOPUS_CODEX_ALLOWED_MODELS
if [[ "$restricted_rc" -ne 0 && -z "$restricted_out" ]]; then
  test_pass
else
  test_fail "explicit model restriction silently substituted rc=$restricted_rc out=[$restricted_out]"
fi

test_case "an exact Fable model fails closed for security dispatches"
fable_security_rc=0
fable_security_out="$(get_agent_command 'claude-opus:claude-fable-5' review implementation-security-reviewer 2>/dev/null)" || fable_security_rc=$?
if [[ "$fable_security_rc" -ne 0 && -z "$fable_security_out" ]]; then
  test_pass
else
  test_fail "unsafe exact Fable security pin was dispatched rc=$fable_security_rc out=[$fable_security_out]"
fi

test_case "an exact Fable 5.1 model fails closed for security dispatches"
fable51_security_rc=0
fable51_security_out="$(get_agent_command 'claude-opus:claude-fable-5-1' review implementation-security-reviewer 2>/dev/null)" || fable51_security_rc=$?
if [[ "$fable51_security_rc" -ne 0 && -z "$fable51_security_out" ]]; then
  test_pass
else
  test_fail "unsafe exact Fable 5.1 security pin was dispatched rc=$fable51_security_rc out=[$fable51_security_out]"
fi

test_case "Fable 5.2 pins retain security, input, effort and exact SDK guards"
fable52_ok=true
for executor in claude claude-opus claude-sdk; do
  if get_agent_command "$executor:claude-fable-5-2" review implementation-security-reviewer >/dev/null 2>&1 ||
     OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 get_agent_command "$executor:claude-fable-5-2" review implementation-logic-reviewer 2 >/dev/null 2>&1; then
    fable52_ok=false
  fi
done
fable52_cmd="$(get_agent_command 'claude-sdk:claude-fable-5-2' review implementation-logic-reviewer 2>/dev/null || true)"
fable52_fallback="$(OCTOPUS_CLAUDE_MODEL=claude-fable-5-2 get_agent_command claude review implementation-security-reviewer 2>/dev/null || true)"
if [[ "$fable52_ok" == true && "$fable52_fallback" == *'--model claude-opus-5'* &&
      "$fable52_cmd" == "env OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-2 OCTOPUS_FABLE5_NO_RETRY=1 $PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" &&
      "$(fable5_clamp_effort_for_model max claude-fable-5-2)" == high &&
      "$(OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5-2 fable5_fallback_model)" == claude-opus-5 ]] &&
   validate_agent_command "$fable52_cmd"; then
  test_pass
else
  test_fail "Fable 5.2 bypassed a dispatch guard or lost its exact model pin"
fi

test_case "ordinary Claude env pins cannot bypass Fable security rerouting"
fable_env_security="$(OCTOPUS_CLAUDE_MODEL=claude-fable-5-1 get_agent_command claude review implementation-security-reviewer 2>/dev/null || true)"
if [[ "$fable_env_security" == *'--model claude-opus-5'* ]] && [[ "$fable_env_security" != *'claude-fable-5-1'* ]]; then
  test_pass
else
  test_fail "ordinary Claude Fable security pin bypassed rerouting: [$fable_env_security]"
fi

test_case "exact Fable seats fail closed above the input ceiling"
large_prompt_bytes=600000
fable_claude_rc=0
fable_opus_rc=0
fable_sdk_rc=0
OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 get_agent_command 'claude:claude-fable-5-1' review implementation-logic-reviewer "$large_prompt_bytes" >/dev/null 2>&1 || fable_claude_rc=$?
OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 get_agent_command 'claude-opus:claude-fable-5-1' review implementation-logic-reviewer "$large_prompt_bytes" >/dev/null 2>&1 || fable_opus_rc=$?
OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 get_agent_command 'claude-sdk:claude-fable-5-1' review implementation-logic-reviewer "$large_prompt_bytes" >/dev/null 2>&1 || fable_sdk_rc=$?
if [[ "$fable_claude_rc" -ne 0 && "$fable_opus_rc" -ne 0 && "$fable_sdk_rc" -ne 0 ]]; then
  test_pass
else
  test_fail "oversized exact Fable seat escaped input gate: claude=$fable_claude_rc opus=$fable_opus_rc sdk=$fable_sdk_rc"
fi

test_case "ordinary Fable pins fall back above the input ceiling"
implicit_claude="$(OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 OCTOPUS_CLAUDE_MODEL=claude-fable-5-1 \
  get_agent_command claude review implementation-logic-reviewer "$large_prompt_bytes" 2>/dev/null || true)"
implicit_sonnet="$(OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 OCTOPUS_CLAUDE_MODEL=claude-fable-5-1 \
  get_agent_command claude-sonnet review implementation-logic-reviewer "$large_prompt_bytes" 2>/dev/null || true)"
implicit_sdk="$(OCTOPUS_FABLE5_MAX_INPUT_BYTES=1 OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 \
  get_agent_command claude-sdk review implementation-logic-reviewer "$large_prompt_bytes" 2>/dev/null || true)"
if [[ "$implicit_claude" == *'--model claude-opus-5'* ]] &&
   [[ "$implicit_sonnet" == *'--model claude-opus-5'* ]] &&
   [[ "$implicit_sdk" == *'OCTOPUS_CLAUDE_SDK_MODEL=claude-opus-5'* ]]; then
  test_pass
else
  test_fail "ordinary Fable pin bypassed input fallback: claude=[$implicit_claude] sonnet=[$implicit_sonnet] sdk=[$implicit_sdk]"
fi

test_case "an exact Claude SDK Fable seat disables the shim retry without changing compatibility routes"
exact_fable_sdk_cmd="$(get_agent_command 'claude-sdk:claude-fable-5' review implementation-logic-reviewer 2>/dev/null || true)"
compat_fable_sdk_cmd="$(OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 get_agent_command claude-sdk review implementation-logic-reviewer 2>/dev/null || true)"
if [[ "$exact_fable_sdk_cmd" == "env OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 OCTOPUS_FABLE5_NO_RETRY=1 $PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" ]] && \
   [[ "$compat_fable_sdk_cmd" == "env OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 $PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" ]]; then
  test_pass
else
  test_fail "exact/default Fable retry contract mismatch: exact=[$exact_fable_sdk_cmd] compatibility=[$compat_fable_sdk_cmd]"
fi

test_case "an exact Claude SDK Fable 5.1 seat disables the shim retry"
exact_fable51_sdk_cmd="$(get_agent_command 'claude-sdk:claude-fable-5-1' review implementation-logic-reviewer 2>/dev/null || true)"
if [[ "$exact_fable51_sdk_cmd" == "env OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 OCTOPUS_FABLE5_NO_RETRY=1 $PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" ]]; then
  test_pass
else
  test_fail "exact Fable 5.1 retry contract mismatch: [$exact_fable51_sdk_cmd]"
fi

test_case "review order keeps same-provider model variants and Ox Alpha before Luna"
fake="$TEST_TMP_DIR/provider-check.sh"
cat > "$fake" <<'CHECK'
#!/usr/bin/env bash
echo commandcode:available
echo codex:available
echo claude:available
CHECK
chmod +x "$fake"
order="$(OCTOPUS_PROVIDER_CHECKER="$fake" OCTOPUS_COUNCIL_DEFAULT_PROVIDERS='commandcode:stealth/ox-alpha,commandcode:minimaxai/minimax-m3,commandcode:deepseek/deepseek-v4-flash,codex:gpt-5.6-luna,codex:gpt-5.6-sol' bash scripts/helpers/build-fleet.sh review-order standard test)"
ox_line="$(printf '%s\n' "$order" | grep -n -F 'commandcode:stealth/ox-alpha' | head -1 | cut -d: -f1)"
luna_line="$(printf '%s\n' "$order" | grep -n -F 'codex:gpt-5.6-luna' | head -1 | cut -d: -f1)"
all_present=true
for spec in 'commandcode:stealth/ox-alpha' 'commandcode:minimaxai/minimax-m3' 'commandcode:deepseek/deepseek-v4-flash' 'codex:gpt-5.6-luna' 'codex:gpt-5.6-sol'; do
  grep -Fxq "$spec" <<< "$order" || all_present=false
done
if [[ "$all_present" == true && -n "$ox_line" && -n "$luna_line" && "$ox_line" -lt "$luna_line" ]]; then test_pass; else test_fail "review order mismatch"; fi

source scripts/lib/council.sh
council_prompt_for_member(){ echo prompt; }
council_persona_should_fail(){ return 1; }
run_quorum_case(){
  local roster="$1" d
  d="$TEST_TMP_DIR/quorum-$RANDOM"
  mkdir -p "$d/responses"
  COUNCIL_RUN_DIR="$d"
  COUNCIL_DEPTH=standard
  COUNCIL_FIXTURE=full-success
  COUNCIL_EXECUTION_MODE=""
  COUNCIL_TASK=x
  COUNCIL_GOAL=advice
  COUNCIL_DOMAIN=auto
  COUNCIL_STYLE=balanced
  COUNCIL_ROSTER_JSON="$roster"
  council_run_advice_phase >/dev/null 2>&1 || true
}

test_case "same provider with different model families contributes independent quorum"
case_a='[{"persona":"strategy-analyst","seat":"chair","agent_spec":"claude-sonnet","provider":"claude-sonnet","provider_org":"anthropic","model":"claude-sonnet-5","model_family":"anthropic"},{"persona":"code-reviewer","seat":"member","agent_spec":"commandcode:minimaxai/minimax-m3","provider":"commandcode","provider_org":"commandcode","model":"minimaxai/minimax-m3","model_family":"minimax"},{"persona":"backend-architect","seat":"member","agent_spec":"commandcode:deepseek/deepseek-v4-flash","provider":"commandcode","provider_org":"commandcode","model":"deepseek/deepseek-v4-flash","model_family":"deepseek"}]'
run_quorum_case "$case_a"
if [[ "$COUNCIL_QUORUM_MET" == true && "$COUNCIL_DISTINCT_APPROVING_MODEL_FAMILIES" == 2 && "$COUNCIL_DISTINCT_APPROVING_PROVIDERS" == 1 ]]; then test_pass; else test_fail "same-provider family quorum mismatch"; fi

test_case "different providers with one model family do not create false independence"
case_b='[{"persona":"strategy-analyst","seat":"chair","agent_spec":"claude-sonnet","provider":"claude-sonnet","provider_org":"anthropic","model":"claude-sonnet-5","model_family":"anthropic"},{"persona":"code-reviewer","seat":"member","agent_spec":"commandcode:openai/gpt-5","provider":"commandcode","provider_org":"commandcode","model":"openai/gpt-5","model_family":"openai"},{"persona":"backend-architect","seat":"member","agent_spec":"codex:gpt-5.6-luna","provider":"codex","provider_org":"openai","model":"gpt-5.6-luna","model_family":"openai"}]'
run_quorum_case "$case_b"
if [[ "$COUNCIL_QUORUM_MET" == false && "$COUNCIL_DISTINCT_APPROVING_MODEL_FAMILIES" == 1 && "$COUNCIL_DISTINCT_APPROVING_PROVIDERS" == 2 ]]; then test_pass; else test_fail "same-family quorum mismatch"; fi


test_case "model-qualified large-context Codex keeps the large context budget"
OCTOPUS_CONTEXT_BUDGET=12000
OCTOPUS_CODEX_CONTEXT_BUDGET=24000
OCTOPUS_CODEX_LARGE_CONTEXT_BUDGET=77777
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=0
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=0
if [[ "$(get_provider_context_limit 'codex-large-context:gpt-5')" == 77777 ]]; then
  test_pass
else
  test_fail "qualified codex-large-context lost its special budget"
fi

test_case "Council provider status canonicalizes model-qualified provider keys"
COUNCIL_PROVIDERS='commandcode:stealth/ox-alpha'
OCTOPUS_COUNCIL_PROVIDER_FIXTURE='commandcode:stealth/ox-alpha:available'
council_detect_providers
if [[ "$(jq -r '.commandcode // "missing"' <<< "$COUNCIL_PROVIDER_STATUS_JSON")" == available ]] && \
   [[ "$(jq -r 'has("commandcode:stealth/ox-alpha")' <<< "$COUNCIL_PROVIDER_STATUS_JSON")" == false ]] && \
   council_provider_is_available 'commandcode:stealth/ox-alpha'; then
  test_pass
else
  test_fail "provider status map was not canonicalized: $COUNCIL_PROVIDER_STATUS_JSON"
fi
unset OCTOPUS_COUNCIL_PROVIDER_FIXTURE

test_summary
;;

native-first-routing)
set -euo pipefail

PROJECT_ROOT="$(cd -P -- "$SUITE_DIR/../.." && pwd -P)"

source "$PROJECT_ROOT/tests/helpers/test-framework.sh"
test_suite "Native First Routing"

SKILL_FILE="$PROJECT_ROOT/skills/skill-native-escalation-routing/SKILL.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

test_case "native-first routing skill exists and is registered"
if assert_file_exists "$SKILL_FILE" "portable skill directory contains SKILL.md" && \
   assert_file_contains "$SKILL_FILE" '^name: skill-native-escalation-routing$' "skill has expected frontmatter name" && \
   assert_file_contains "$SKILL_FILE" 'Claude-native first' "skill documents Claude-native first policy" && \
   assert_file_contains "$SKILL_FILE" '/review' "skill documents /review routing" && \
   assert_file_contains "$SKILL_FILE" '/security-review' "skill documents /security-review routing" && \
   assert_file_contains "$SKILL_FILE" '/init' "skill documents /init routing" && \
   assert_file_contains "$SKILL_FILE" 'multiple model opinions' "skill documents Octopus escalation criteria" && \
   assert_file_contains "$PLUGIN_JSON" '\./skills/skill-native-escalation-routing' "plugin.json registers portable skill directory"; then
    test_pass
else
    if [[ $TESTS_FAILED -eq 0 ]]; then
        test_fail "native-first routing skill or plugin registration check failed"
    fi
fi

test_summary
;;

persona-spawn-routing)
# Regression coverage for persona names accepted by `orchestrate.sh spawn`.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENTS_LIB="$PROJECT_ROOT/scripts/lib/agents.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck source=/dev/null
source "$AGENTS_LIB"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "persona spawn routing"
# The GPT-6.2 Sol default needs Codex CLI 0.171.0+; don't depend on an installed one.
use_stub_codex_version 0.171.0

run_orchestrate() {
    (cd "$PROJECT_ROOT" && bash scripts/orchestrate.sh --dry-run "$@" 2>&1)
}

test_case "spawn resolves backend-architect to its configured provider and preserves the persona role"
agy_bin="$TEST_TMP_DIR/persona-primary-bin"
mkdir -p "$agy_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$agy_bin/agy"
chmod +x "$agy_bin/agy"
out="$(PATH="$agy_bin:$PATH" run_orchestrate spawn backend-architect "Design a durable coordinator")" && rc=0 || rc=$?
if [[ "$rc" -eq 0 ]] && \
   [[ "$out" == *"[DRY-RUN] Would execute:"* ]] && \
   [[ "$out" == *"agy-exec.sh"* ]] && \
   [[ "$out" == *"role=backend-architect"* ]] && \
   [[ "$out" != *"Unknown agent type: backend-architect"* ]]; then
    test_pass
else
    test_fail "expected persona dispatch dry-run; got exit=$rc, output: $out"
fi

test_case "persona resolver keeps an available configured primary provider"
get_agent_config() {
    case "$2" in
        cli) printf '%s\n' 'agy # configured primary' ;;
        fallback_cli) printf '%s\n' 'codex' ;;
    esac
}
is_agent_available_v2() { [[ "$1" == "agy" ]]; }
out="$(resolve_persona_spawn_target backend-architect)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == "agy" ]]; then
    test_pass
else
    test_fail "expected available primary agy; got exit=$rc, output: $out"
fi

test_case "persona resolver uses configured fallback only when primary is unavailable"
is_agent_available_v2() { [[ "$1" == "codex" ]]; }
out="$(resolve_persona_spawn_target backend-architect)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == "codex" ]]; then
    test_pass
else
    test_fail "expected fallback codex; got exit=$rc, output: $out"
fi

test_case "persona resolver preserves the primary when no configured provider is available"
is_agent_available_v2() { return 1; }
out="$(resolve_persona_spawn_target backend-architect)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == "agy" ]]; then
    test_pass
else
    test_fail "expected unavailable primary agy for concrete dispatch diagnostics; got exit=$rc, output: $out"
fi

test_case "persona resolver never reinterprets a direct provider listed in AVAILABLE_AGENTS"
AVAILABLE_AGENTS="codex agy"
config_marker="$TEST_TMP_DIR/direct-provider-config-called"
rm -f "$config_marker"
get_agent_config() { touch "$config_marker"; printf '%s\n' 'agy'; }
resolve_persona_spawn_target codex >/dev/null 2>&1 && rc=0 || rc=$?
unset AVAILABLE_AGENTS
if [[ "$rc" -ne 0 && ! -e "$config_marker" ]]; then
    test_pass
else
    test_fail "direct provider was reinterpreted through persona config"
fi

test_case "persona resolver rejects unsafe target names before config lookup"
config_marker="$TEST_TMP_DIR/persona-config-called"
rm -f "$config_marker"
get_agent_config() { touch "$config_marker"; printf '%s\n' 'agy'; }
resolve_persona_spawn_target 'backend.*' >/dev/null 2>&1 && rc=0 || rc=$?
if [[ "$rc" -ne 0 && ! -e "$config_marker" ]]; then
    test_pass
else
    test_fail "unsafe target reached config lookup or resolved successfully"
fi

test_case "direct provider spawn remains provider-oriented"
out="$(run_orchestrate spawn codex "Review a durable coordinator")" && rc=0 || rc=$?
if [[ "$rc" -eq 0 ]] && \
   [[ "$out" == *"[DRY-RUN] Would execute: codex"* ]] && \
   [[ "$out" != *"role=backend-architect"* ]]; then
    test_pass
else
    test_fail "expected unchanged direct provider dry-run; got exit=$rc, output: $out"
fi

test_case "unknown persona target still fails closed"
out="$(run_orchestrate spawn not-a-persona "Review a durable coordinator")" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"Unknown agent type: not-a-persona"* ]]; then
    test_pass
else
    test_fail "expected unknown target rejection; got exit=$rc, output: $out"
fi

test_case "direct agy dry-run preserves the legacy none role without live dispatch"
out="$(PATH="$agy_bin:$PATH" run_orchestrate spawn agy "Review a durable coordinator")" && rc=0 || rc=$?
if [[ "$rc" -eq 0 ]] && \
   [[ "$out" == *"[DRY-RUN] Would execute:"* ]] && \
   [[ "$out" == *"agy-exec.sh"* ]] && \
   [[ "$out" == *"role=none"* ]] && \
   [[ "$out" != *"Running agy synchronously"* ]]; then
    test_pass
else
    test_fail "expected safe legacy-role AGY dry-run; got exit=$rc, output: $out"
fi

test_summary
;;

provider-neutral-design-review)
set -euo pipefail
SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider-neutral design review ceremony"

TMP_HOME="$TEST_TMP_DIR/provider-neutral-design-review"
CHECKER="$TMP_HOME/check-providers.sh"
mkdir -p "$TMP_HOME/.claude-octopus/config"
cat >"$CHECKER" <<'EOF'
#!/bin/sh
cat <<'STATUS'
PROVIDER_CHECK_START
codex:available
commandcode:available
agy:missing
perplexity:missing
openrouter:missing
PROVIDER_CHECK_END
STATUS
EOF
chmod +x "$CHECKER"
cat >"$TMP_HOME/.claude-octopus/config/providers.json" <<'EOF'
{
  "version":"3.0",
  "providers": {
    "codex": {"default":"gpt-5.6-sol"},
    "commandcode": {
      "default":"deepseek/deepseek-v4-flash",
      "roles": {
        "researcher":"minimaxai/minimax-m3",
        "code-reviewer":"minimaxai/minimax-m3",
        "synthesizer":"minimaxai/minimax-m3"
      }
    },
    "claude": {"default":"claude-sonnet-5"}
  },
  "routing":{"phases":{},"roles":{}},
  "tiers":{},
  "overrides":{}
}
EOF

export HOME="$TMP_HOME"
export "OCTOPUS_PROVIDERS_CONFIG=$TMP_HOME/.claude-octopus/config/providers.json"
export OCTOPUS_PROVIDER_CHECKER="$CHECKER"
export OCTO_ALLOWED_PROVIDERS="codex commandcode claude"
export PLUGIN_DIR="$PROJECT_ROOT"
export WORKSPACE_DIR="$TMP_HOME/workspace"
mkdir -p "$WORKSPACE_DIR"
source "$PROJECT_ROOT/scripts/lib/quality.sh"

test_case "design review defaults use the provider-neutral council pool"
defaults="$(design_review_default_agents test)"
if [[ "$defaults" == $'claude-sonnet\ncodex\ncommandcode\nclaude-sonnet' ]]; then
  test_pass
else
  test_fail "expected exact admitted provider sequence, got: $(tr '\n' '|' <<< "$defaults")"
fi

test_case "design review defaults fail closed when the allowlist admits no available provider"
defaults=""
if defaults="$(OCTO_ALLOWED_PROVIDERS=agy design_review_default_agents test)"; then
  test_fail "provider discovery unexpectedly succeeded with no admitted provider: $defaults"
elif [[ -z "$defaults" ]]; then
  test_pass
else
  test_fail "failed discovery emitted an unadmitted fallback: $defaults"
fi

test_case "invalid council provider policy prevents design review defaults"
defaults=""
if defaults="$(OCTOPUS_COUNCIL_DEFAULT_PROVIDERS=codex,codex design_review_default_agents test)"; then
  test_fail "invalid duplicate provider policy unexpectedly succeeded: $defaults"
elif [[ -z "$defaults" ]]; then
  test_pass
else
  test_fail "invalid policy emitted fallback providers: $defaults"
fi

test_case "design review assigns providers independently from semantic roles"
CAPTURE="$TMP_HOME/design-review.calls"
: > "$CAPTURE"
DRY_RUN=false
OCTOPUS_CEREMONIES=true
CYAN="" GREEN="" NC="" _BOX_TOP="" _BOX_BOT=""
log() { :; }
octo_provider_identity_label() { printf '%s / fixture\n' "$1"; }
write_structured_decision() { :; }
run_agent_sync_consultative() {
  printf '%s|%s|%s\n' "$1" "$4" "$5" >> "$CAPTURE"
  printf '%s\n' '- Architecture: keep boundaries explicit and preserve existing contracts.' '- Risks: validate edge cases, dependency failures, and integration behavior.' '- Testing: run focused unit coverage plus end-to-end verification before delivery.'
}
design_review_ceremony "test" >/dev/null
roles="$(cut -d'|' -f2 "$CAPTURE" | tr '\n' '|')"
captured_providers="$(cut -d'|' -f1 "$CAPTURE" | tr '\n' '|')"
expected_calls=$'claude-sonnet|design-feasibility-reviewer|ceremony\ncodex|design-research-reviewer|ceremony\ncommandcode|design-code-reviewer|ceremony\nclaude-sonnet|design-synthesizer|ceremony'
if [[ "$(<"$CAPTURE")" == "$expected_calls" ]]; then
  test_pass
else
  test_fail "expected exact provider/role ceremony sequence; roles=$roles providers=$captured_providers calls=$(tr '\n' ';' < "$CAPTURE")"
fi

test_case "design review can return its synthesis to the caller without changing stdout contract"
returned_synthesis=""
design_review_ceremony "test" "" returned_synthesis >/dev/null
if [[ "$returned_synthesis" == *"Architecture: keep boundaries explicit"* ]] && [[ "$returned_synthesis" == *"Testing: run focused unit coverage"* ]]; then
  test_pass
else
  test_fail "caller did not receive design-review synthesis: ${returned_synthesis:0:160}"
fi

test_case "design review supplies bound policy evidence to its synthesizer"
POLICY_PROMPT="$TMP_HOME/design-review-policy-prompt"
run_agent_sync_consultative() {
  if [[ "$4" == design-synthesizer ]]; then
    printf '%s\n' "$2" > "$POLICY_PROMPT"
    printf '%s\n' '{"schema_version":1,"conflicts":[],"gaps":[],"resolution":"Keep the API.","risks":[],"decisions":[],"policy_findings":[{"source":"AGENTS.md"}]}'
  else
    printf '%s\n' '{"schema_version":1,"approach":["Review the API."],"dependencies":[],"risks":[],"testing":[],"integration":[]}'
  fi
}
returned_synthesis=""
design_review_ceremony "test" "" returned_synthesis $'Policy source: AGENTS.md\nPlan SHA256: fixture-plan' >/dev/null
if grep -Fq '"policy_findings":[]' "$POLICY_PROMPT" &&
    grep -Fq 'Plan SHA256: fixture-plan' "$POLICY_PROMPT" &&
    jq -e '.policy_findings == [{"source":"AGENTS.md"}]' <<< "$returned_synthesis" >/dev/null; then
  test_pass
else
  test_fail "policy evidence or the structured findings were dropped at the synthesis boundary"
fi

test_case "explicit design-review override cannot bypass the provider allowlist"
: > "$CAPTURE"
override_rc=0
OCTO_ALLOWED_PROVIDERS=codex \
OCTOPUS_DESIGN_REVIEW_RESEARCHER_AGENT=agy \
  design_review_ceremony "test" >/dev/null 2>&1 || override_rc=$?
if [[ "$override_rc" -ne 0 && ! -s "$CAPTURE" ]]; then
  test_pass
else
  test_fail "disallowed override was dispatched or ceremony did not fail closed: rc=$override_rc calls=$(tr '\n' ';' < "$CAPTURE")"
fi

test_case "exhausted policy synthesis reports failure while a skipped ceremony succeeds"
run_agent_sync_consultative() {
  [[ "$4" != design-synthesizer ]] || return 1
  printf '%s\n' '{"schema_version":1,"approach":["Review the API."],"dependencies":[],"risks":[],"testing":[],"integration":[]}'
}
returned_synthesis=""
if design_review_ceremony "test" "" returned_synthesis 'Policy evidence' >/dev/null ||
    [[ -n "$returned_synthesis" ]]; then
  test_fail "exhausted synthesis was reported as a successful policy review"
elif ! OCTOPUS_CEREMONIES=false design_review_ceremony "test" "" returned_synthesis 'Policy evidence' >/dev/null; then
  test_fail "a deliberately skipped ceremony reported a review failure"
else
  test_pass
fi

test_case "provider-local model keeps provider identity separate from role model"
log() { :; }
export OCTOPUS_PLATFORM=Linux
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
expected_model="$(jq -r '.providers.commandcode.roles.researcher' "$TMP_HOME/.claude-octopus/config/providers.json")"
model="$(resolve_octopus_model commandcode commandcode ceremony researcher)"
if [[ "$model" == "$expected_model" ]]; then
  test_pass
else
  test_fail "expected provider-local researcher model '$expected_model', got '$model'"
fi

test_case "design review retries the same model before falling back"
CALLS="$TMP_HOME/retry.calls"
: > "$CALLS"
log() { :; }
design_review_candidate_agents() { printf '%s\n' 'commandcode:stealth/ox-alpha' 'codex:gpt-5.6-luna'; }
run_agent_sync_consultative() {
  printf '%s\n' "$1" >> "$CALLS"
  if [[ "$(wc -l < "$CALLS" | tr -d ' ')" == "1" ]]; then
    printf '%s\n' 'PROJECT_DOCUMENTATION_PATH: /tmp/repo'
  else
    printf '%s\n' '- Architecture: preserve current contracts and isolate the change behind a narrow interface.' '- Risks: validate provider failures and malformed outputs without reducing review coverage.' '- Testing: exercise retry, fallback, and successful synthesis paths with deterministic fixtures.'
  fi
}
retry_out=""; retry_agent=""
design_review_run_seat_with_recovery 'commandcode:minimaxai/minimax-m3' 'code-reviewer' 'prompt' 0   'commandcode:minimaxai/minimax-m3 codex:gpt-5.6-luna' retry_out retry_agent
if [[ "$retry_agent" == 'commandcode:minimaxai/minimax-m3' ]] && [[ "$(wc -l < "$CALLS" | tr -d ' ')" == "2" ]]; then
  test_pass
else
  test_fail "same-seat retry did not recover: agent=$retry_agent calls=$(tr '\n' '|' < "$CALLS")"
fi

test_case "design review falls back through the shared council order after retry exhaustion"
CALLS="$TMP_HOME/fallback.calls"
: > "$CALLS"
design_review_candidate_agents() {
  printf '%s\n'     'commandcode:minimaxai/minimax-m3'     'commandcode:stealth/ox-alpha'     'codex:gpt-5.6-luna'
}
run_agent_sync_consultative() {
  printf '%s\n' "$1" >> "$CALLS"
  case "$1" in
    commandcode:minimaxai/minimax-m3) printf '%s\n' 'PROJECT_DOCUMENTATION_PATH: /tmp/repo' ;;
    commandcode:stealth/ox-alpha)
      printf '%s\n' '- Architecture: use the existing orchestration path and preserve seat semantics.' '- Risks: recover invalid provider output without silently dropping an independent perspective.' '- Testing: verify model-qualified fallback order and best-effort degradation behavior.' ;;
    *) printf '%s\n' 'unexpected fallback' ;;
  esac
}
fallback_out=""; fallback_agent=""
design_review_run_seat_with_recovery 'commandcode:minimaxai/minimax-m3' 'code-reviewer' 'prompt' 0   'commandcode:minimaxai/minimax-m3 codex:gpt-5.6-luna' fallback_out fallback_agent
if [[ "$fallback_agent" == 'commandcode:stealth/ox-alpha' ]] &&    [[ "$(sed -n '3p' "$CALLS")" == 'commandcode:stealth/ox-alpha' ]]; then
  test_pass
else
  test_fail "fallback order wrong: agent=$fallback_agent calls=$(tr '\n' '|' < "$CALLS")"
fi

test_case "review order supports multiple models from one provider with Ox Alpha before Luna"
order="$(OCTOPUS_PROVIDER_CHECKER="$CHECKER" OCTOPUS_COUNCIL_DEFAULT_PROVIDERS='commandcode:stealth/ox-alpha,commandcode:minimaxai/minimax-m3,commandcode:deepseek/deepseek-v4-flash,codex:gpt-5.6-luna,codex:gpt-5.6-sol' bash "$PROJECT_ROOT/scripts/helpers/build-fleet.sh" review-order standard test 2>/dev/null)"
first_four="$(printf '%s\n' "$order" | sed -n '1,4p')"
if [[ "$first_four" == $'commandcode:stealth/ox-alpha\ncommandcode:minimaxai/minimax-m3\ncommandcode:deepseek/deepseek-v4-flash\ncodex:gpt-5.6-luna' ]]; then
  test_pass
else
  test_fail "model-qualified council order mismatch: $(tr '\n' '|' <<< "$order")"
fi

test_case "wrapped degenerate consultative output is rejected"
wrapped_bad=$'## UNVERIFIED CONSULTATIVE OUTPUT\n\nThis output came from a disposable workspace. It is advisory and non-deliverable. Claimed file changes, test counts, live probes, or completed implementation are not verified evidence and must not be reported as delivered work.\n\nPROJECT_DOCUMENTATION_PATH: /tmp/repo\n\n## END UNVERIFIED CONSULTATIVE OUTPUT'
if design_review_approach_valid "$wrapped_bad"; then
  test_fail "wrapper/disclaimer masked degenerate inner payload"
else
  test_pass
fi

test_case "large wrapped degenerate consultative output is rejected"
large_meta="$(printf 'X%.0s' {1..131072})"
wrapped_large=$'## UNVERIFIED CONSULTATIVE OUTPUT\n\nThis output came from a disposable workspace. It is advisory and non-deliverable. Claimed file changes, test counts, live probes, or completed implementation are not verified evidence and must not be reported as delivered work.\n\nPROJECT_DOCUMENTATION_PATH: /tmp/repo-'"$large_meta"$'\n\n## END UNVERIFIED CONSULTATIVE OUTPUT'
if design_review_approach_valid "$wrapped_large"; then
  test_fail "large wrapper payload bypassed inner-content validation"
else
  test_pass
fi

test_case "lowercase metadata key with dotted path is rejected"
lowercase_path='project_documentation_path: /tmp/repo/README.md with additional metadata words that should never count as substantive review content for this seat'
if design_review_approach_valid "$lowercase_path"; then
  test_fail "lowercase dotted path metadata passed validation"
else
  test_pass
fi

test_case "ordinary prose containing a colon is not treated as path metadata"
prose='Recommendation: preserve the existing orchestration contract, validate fallback behavior carefully, and add regression coverage for provider failures before merging the implementation.'
if design_review_approach_valid "$prose"; then
  test_pass
else
  test_fail "substantive prose with colon was rejected as metadata"
fi


test_case "invalid outputs are persisted as bounded diagnostic artifacts"
RESULTS_DIR="$TMP_HOME/diagnostic-results"
export RESULTS_DIR
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
large_invalid="$(printf 'X%.0s' {1..20000})"
design_review_write_invalid_diagnostic "seat" "code-reviewer" "commandcode:stealth/ox-alpha" "1" "0" "too_few_words" "$large_invalid"
diag_file="$(find "$RESULTS_DIR/design-review-diagnostics" -type f -name 'seat-code-reviewer-*.json' | head -1)"
if [[ -n "$diag_file" ]] && \
   [[ "$(jq -r '.agent_spec' "$diag_file")" == 'commandcode:stealth/ox-alpha' ]] && \
   [[ "$(jq -r '.validation_failure' "$diag_file")" == 'too_few_words' ]] && \
   [[ "$(jq -r '.bytes' "$diag_file")" == '20000' ]] && \
   [[ "$(jq -r '.raw_truncated' "$diag_file")" == 'true' ]] && \
   [[ "$(jq -r '.raw_excerpt | length' "$diag_file")" == '16384' ]]; then
  test_pass
else
  test_fail "bounded diagnostic artifact missing or malformed: file=$diag_file"
fi

test_case "design review synthesis retries the same model before fallback"
RESULTS_DIR="$TMP_HOME/synthesis-retry-results"
export RESULTS_DIR
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
CALLS="$TMP_HOME/synthesis-retry.calls"
: > "$CALLS"
design_review_candidate_agents() { printf '%s\n' 'commandcode:stealth/ox-alpha' 'codex:gpt-5.6-luna'; }
run_agent_sync_consultative() {
  printf '%s\n' "$1" >> "$CALLS"
  if [[ "$(wc -l < "$CALLS" | tr -d ' ')" == "1" ]]; then
    printf '%s\n' 'PROJECT_DOCUMENTATION_PATH: /tmp/repo'
  else
    printf '%s\n' 'CONFLICTS: The reviewers differ on sequencing but agree on preserving the existing orchestration boundary.' 'GAPS: Failure diagnostics and retry semantics need explicit validation before implementation continues.' 'RESOLUTION: Keep the current architecture, retry the same synthesizer once, then use the shared review pool only if the second response is still invalid.'
  fi
}
synth_out=""; synth_agent=""
design_review_run_synthesis_with_recovery 'commandcode:minimaxai/minimax-m3' 'synthesis prompt' 0 \
  'commandcode:minimaxai/minimax-m3 codex:gpt-5.6-luna' synth_out synth_agent
if [[ "$synth_agent" == 'commandcode:minimaxai/minimax-m3' ]] && \
   [[ "$(wc -l < "$CALLS" | tr -d ' ')" == '2' ]] && \
   [[ "$synth_out" == *'RESOLUTION:'* ]] && \
   find "$RESULTS_DIR/design-review-diagnostics" -type f -name 'synthesis-design-synthesizer-*.json' | grep . >/dev/null; then
  test_pass
else
  test_fail "same-model synthesis retry did not recover: agent=$synth_agent calls=$(tr '\n' '|' < "$CALLS")"
fi

test_case "design review synthesis falls back through the shared review order"
RESULTS_DIR="$TMP_HOME/synthesis-fallback-results"
export RESULTS_DIR
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
CALLS="$TMP_HOME/synthesis-fallback.calls"
: > "$CALLS"
design_review_candidate_agents() {
  printf '%s\n' 'commandcode:minimaxai/minimax-m3' 'commandcode:stealth/ox-alpha' 'codex:gpt-5.6-luna'
}
run_agent_sync_consultative() {
  printf '%s\n' "$1" >> "$CALLS"
  case "$1" in
    commandcode:minimaxai/minimax-m3) printf '%s\n' 'PROJECT_DOCUMENTATION_PATH: /tmp/repo' ;;
    commandcode:stealth/ox-alpha)
      printf '%s\n' 'CONFLICTS: The seats disagree on implementation ordering, but not on the desired contract.' 'GAPS: The review needs explicit failure diagnostics and bounded fallback behavior.' 'RESOLUTION: Preserve the admitted review pool, record the failed synthesizer output, and continue with this alternate synthesizer for the final planning summary.' ;;
    *) printf '%s\n' 'unexpected synthesis candidate' ;;
  esac
}
synth_out=""; synth_agent=""
design_review_run_synthesis_with_recovery 'commandcode:minimaxai/minimax-m3' 'synthesis prompt' 0 \
  'commandcode:minimaxai/minimax-m3 codex:gpt-5.6-luna' synth_out synth_agent
if [[ "$synth_agent" == 'commandcode:stealth/ox-alpha' ]] && \
   [[ "$(sed -n '3p' "$CALLS")" == 'commandcode:stealth/ox-alpha' ]] && \
   [[ "$synth_out" == *'RESOLUTION:'* ]]; then
  test_pass
else
  test_fail "synthesis fallback order wrong: agent=$synth_agent calls=$(tr '\n' '|' < "$CALLS")"
fi

test_case "design review synthesis degrades explicitly after exhausting the pool"
RESULTS_DIR="$TMP_HOME/synthesis-degraded-results"
export RESULTS_DIR
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
CALLS="$TMP_HOME/synthesis-degraded.calls"
: > "$CALLS"
design_review_candidate_agents() { printf '%s\n' 'commandcode:minimaxai/minimax-m3'; }
run_agent_sync_consultative() {
  printf '%s\n' "$1" >> "$CALLS"
  printf '%s\n' 'PROJECT_DOCUMENTATION_PATH: /tmp/repo'
}
synth_out="sentinel"; synth_agent=""
design_review_run_synthesis_with_recovery 'commandcode:minimaxai/minimax-m3' 'synthesis prompt' 0 \
  'commandcode:minimaxai/minimax-m3' synth_out synth_agent
if [[ -z "$synth_out" ]] && \
   [[ "$synth_agent" == 'commandcode:minimaxai/minimax-m3' ]] && \
   [[ "$(wc -l < "$CALLS" | tr -d ' ')" == '2' ]]; then
  test_pass
else
  test_fail "synthesis did not degrade cleanly after pool exhaustion: agent=$synth_agent output=$synth_out calls=$(tr '\n' '|' < "$CALLS")"
fi


test_case "wrapper marker quoted in substantive prose is not unwrapped"
quoted_marker='Recommendation: document the literal marker ## UNVERIFIED CONSULTATIVE OUTPUT as part of the trust-boundary protocol, but preserve this substantive review response and continue validating architecture, retries, diagnostics, and fallback behavior normally.'
if [[ "$(design_review_unwrap_consultative_output "$quoted_marker")" == "$quoted_marker" ]] && design_review_approach_valid "$quoted_marker"; then
  test_pass
else
  test_fail "marker quoted in prose was misclassified as a wrapper header"
fi

test_case "synthesis dispatch scopes supervised execution env without leaking to caller"
RESULTS_DIR="$TMP_HOME/synthesis-env-results"
export RESULTS_DIR
mkdir -p "$RESULTS_DIR"
export OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED='caller-value'
CALL_ENV="$TMP_HOME/synthesis-env.calls"
: > "$CALL_ENV"
design_review_candidate_agents() { printf '%s\n' 'commandcode:stealth/ox-alpha'; }
run_agent_sync_consultative() {
  printf '%s\n' "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-unset}" >> "$CALL_ENV"
  printf '%s\n' 'CONFLICTS: The approaches differ only in sequencing and all preserve the established runtime boundaries.' 'GAPS: Diagnostics and retry behavior need explicit regression coverage across provider failures.' 'RESOLUTION: Keep the existing architecture, validate the bounded diagnostic artifacts, and use the shared fallback pool only after retrying the same synthesizer.'
}
synth_out=""; synth_agent=""
design_review_run_synthesis_with_recovery 'commandcode:stealth/ox-alpha' 'synthesis prompt' 0 \
  'commandcode:stealth/ox-alpha' synth_out synth_agent
if [[ "$(head -1 "$CALL_ENV")" == 'design-review-ceremony' ]] && \
   [[ "$OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED" == 'caller-value' ]] && \
   [[ -n "$synth_out" ]]; then
  test_pass
else
  test_fail "synthesis env scope leaked or was not applied"
fi
unset OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED

test_case "design council roles do not inherit execution-role model routes"
cat >"$TMP_HOME/.claude-octopus/config/providers.json" <<'EOF'
{
  "version":"3.0",
  "providers": {
    "codex": {"default":"gpt-5.6-sol"},
    "commandcode": {"default":"deepseek/deepseek-v4-flash"},
    "claude": {"default":"claude-sonnet-5"}
  },
  "routing": {
    "phases": {},
    "roles": {
      "implementer": {"provider":"commandcode","model":"deepseek/deepseek-v4-flash"},
      "researcher": {"provider":"commandcode","model":"minimaxai/minimax-m3"},
      "code-reviewer": {"provider":"commandcode","model":"deepseek/deepseek-v4-pro"},
      "synthesizer": {"provider":"commandcode","model":"deepseek/deepseek-v4-pro"}
    }
  },
  "tiers":{},
  "overrides":{}
}
EOF
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
if [[ "$(resolve_octopus_model commandcode commandcode ceremony design-feasibility-reviewer)" == "deepseek/deepseek-v4-flash" ]] && \
   [[ "$(resolve_octopus_model commandcode commandcode ceremony design-research-reviewer)" == "deepseek/deepseek-v4-flash" ]] && \
   [[ "$(resolve_octopus_model commandcode commandcode ceremony design-code-reviewer)" == "deepseek/deepseek-v4-flash" ]]; then
  test_pass
else
  test_fail "namespaced design roles inherited execution-role routing"
fi

test_case "build-fleet keeps multiline prompts in one record per provider"
multiline_prompt=$'line one\r\nPROJECT_DOCUMENTATION_PATH:\r/data/example\nline four'
fleet_output="$(bash "$PROJECT_ROOT/scripts/helpers/build-fleet.sh" review standard "$multiline_prompt" 2>/dev/null)"
record_count="$(printf '%s\n' "$fleet_output" | grep -c '|')"
line_count="$(printf '%s\n' "$fleet_output" | wc -l | tr -d ' ')"
expected_labels=$'Logic Reviewer\nSecurity Reviewer\nArchitecture Reviewer\nCVE Reviewer\nDiversity Reviewer\nVerifier\nDebater\nSynthesizer'
actual_labels="$(printf '%s\n' "$fleet_output" | cut -d'|' -f2)"
expected_count="$(printf '%s\n' "$expected_labels" | wc -l | tr -d ' ')"
if [[ "$record_count" -eq "$expected_count" && "$line_count" -eq "$expected_count" ]] && \
   [[ "$actual_labels" == "$expected_labels" ]] && \
   ! grep -q '^PROJECT_DOCUMENTATION_PATH:$' <<< "$fleet_output" && \
   ! grep -q $'\r' <<< "$fleet_output"; then
  test_pass
else
  test_fail "review fleet records did not match the eight semantic seats: records=$record_count lines=$line_count labels=[$(tr '\n' ';' <<< "$actual_labels")]"
fi

test_summary
;;

review-provider-report)
# Regression coverage for evidence-based review provider status (#891).

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/review.sh"

test_suite "Review provider report"

status_file="$TEST_TMP_DIR/provider-status.txt"

test_case "review provider-status parsing delegates to the shared parser"
if (
    octo_parse_provider_status_record() {
        OCTO_PROVIDER_STATUS_PROVIDER=commandcode
        OCTO_PROVIDER_STATUS_MODEL=model-one.v1
        OCTO_PROVIDER_STATUS_VALUE=fallback
        OCTO_PROVIDER_STATUS_DETAIL='shared parser detail'
        return 0
    }
    review_parse_provider_status_record 'ignored|input|that|must|not be parsed locally' &&
    [[ "$REVIEW_STATUS_PROVIDER" == commandcode &&
       "$REVIEW_STATUS_MODEL" == model-one.v1 &&
       "$REVIEW_STATUS_VALUE" == fallback &&
       "$REVIEW_STATUS_DETAIL" == 'shared parser detail' ]] || exit 1
    octo_parse_provider_status_record() { return 73; }
    parse_rc=0
    review_parse_provider_status_record 'ignored|input' || parse_rc=$?
    [[ "$parse_rc" -eq 73 ]]
); then
    test_pass
else
    test_fail "review parser bypassed the shared provider-status parser"
fi

test_case "Claude is not reported healthy without a successful execution"
printf '%s\n' 'codex|fallback|Round 1 agent did not complete successfully' > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1"
    print_provider_report "$2"
' _ "$PROJECT_ROOT/scripts/lib/review.sh" "$status_file")"
if grep -Eq 'Claude:[[:space:]]+not used' <<< "$report"; then
    test_pass
else
    test_fail "Claude received an optimistic status without execution evidence: $report"
fi

test_case "Claude failures are rendered as failures"
printf '%s\n' 'claude|fallback|Round 1 agent did not complete successfully' > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1"
    print_provider_report "$2"
' _ "$PROJECT_ROOT/scripts/lib/review.sh" "$status_file")"
if grep -Eq 'Claude:[[:space:]]+.*FALLBACK' <<< "$report" &&
   [[ "$report" == *"Round 1 agent did not complete successfully"* ]]; then
    test_pass
else
    test_fail "Claude failure was hidden by the provider report: $report"
fi

test_case "review failure detail preserves the actionable provider error"
failure_file="$TEST_TMP_DIR/openai-compatible-failed.md"
cat > "$failure_file" <<'EOF'
# Agent result

## Output
```
You've hit your weekly limit · resets Aug 15, 7am (UTC)
```

## Status: FAILED (Provider exited 1)
EOF
detail="$(review_result_failure_detail "$failure_file")"
if [[ "$detail" == "You've hit your weekly limit · resets Aug 15, 7am (UTC)" ]]; then
    test_pass
else
    test_fail "provider error was replaced by a generic failure: ${detail:-<empty>}"
fi

test_case "review failure detail falls back to the actionable stderr error"
stderr_failure_file="$TEST_TMP_DIR/provider-stderr-failed.md"
cat > "$stderr_failure_file" <<'EOF'
# Agent result

## Output
```
(no output captured — provider produced no stdout)
```

## Status: FAILED (Provider exited 1)

## Error Log
```
provider=generic
urllib.error.HTTPError: HTTP Error 410: Gone
RuntimeError: HTTP 410: GitHub Models is retired; use GitHub Copilot
```
EOF
detail="$(review_result_failure_detail "$stderr_failure_file")"
if [[ "$detail" == "RuntimeError: HTTP 410: GitHub Models is retired; use GitHub Copilot" ]]; then
    test_pass
else
    test_fail "provider stderr error was hidden: ${detail:-<empty>}"
fi

codex_usage_limit_error="ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 7:17 PM."

test_case "review failure detail reports the codex ERROR line past the echoed prompt"
codex_quota_file="$TEST_TMP_DIR/codex-usage-limit-failed.md"
cat > "$codex_quota_file" <<'EOF'
# Agent: codex-standard
# Executor alias: codex-standard
# Configured provider: codex
# Configured model: gpt-5.6-sol
# Task ID: review-r1-implementation-logic-reviewer-1790632512
# Role: implementation-logic-reviewer
# Phase: review
# Prompt-Format: octopus-length-v1
# Prompt-Bytes: 327
You are running as a non-interactive subagent dispatched by Claude Octopus via codex exec.

If required review is unavailable or denied, report incomplete coverage without
claiming completion.

## Assigned task
You are the implementation-logic-reviewer specialist. Focus on: correctness and logic bugs, edge cases, regressions.
# Started: Mon Sep 28 18:55:17 -03 2026

## Output
```
(no output captured — codex-standard produced no stdout; check provider auth/config with 'orchestrate.sh doctor')
```

## Status: FAILED (exit code: 1)

## Error Log
```
OpenAI Codex v0.146.0
--------
workdir: /tmp/review-worktree
model: gpt-5.6-sol
provider: openai
approval: never
--------
user
You are running as a non-interactive subagent dispatched by Claude Octopus via codex exec.

If required review is unavailable or denied, report incomplete coverage without
claiming completion.

## Assigned task
You are the implementation-logic-reviewer specialist. Focus on: correctness and logic bugs, edge cases, regressions.
ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 7:17 PM.
ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 7:17 PM.
```
# Completed: Mon Sep 28 18:55:27 -03 2026
EOF
detail="$(review_result_failure_detail "$codex_quota_file")"
if [[ "$detail" == "$codex_usage_limit_error" ]]; then
    test_pass
else
    test_fail "codex failure cause was replaced by echoed prompt text: ${detail:-<empty>}"
fi

test_case "review failure detail does not report echoed prompt text when codex prints no ERROR line"
codex_crash_file="$TEST_TMP_DIR/codex-crash-failed.md"
cat > "$codex_crash_file" <<'EOF'
# Agent: codex-standard
# Prompt-Format: octopus-length-v1
# Prompt-Bytes: 211
You are a code reviewer. Review the following diff.
If required review is unavailable or denied, report incomplete coverage without
claiming completion.

## Diff
-    throw new Error(
+    throw new ClientError(
# Started: Mon Sep 28 18:55:17 -03 2026

## Output
```
(no output captured — codex-standard produced no stdout; check provider auth/config with 'orchestrate.sh doctor')
```

## Status: FAILED (exit code: 101)

## Error Log
```
OpenAI Codex v0.146.0
--------
model: gpt-5.6-sol
--------
user
You are a code reviewer. Review the following diff.
If required review is unavailable or denied, report incomplete coverage without
claiming completion.

## Diff
-    throw new Error(
+    throw new ClientError(
thread 'main' panicked at codex-rs/exec/src/lib.rs:88:14
```
EOF
detail="$(review_result_failure_detail "$codex_crash_file")"
if [[ "$detail" == "OpenAI Codex v0.146.0" ]]; then
    test_pass
else
    test_fail "echoed prompt text was reported as the failure cause: ${detail:-<empty>}"
fi

test_case "review failure detail prefers a stderr ERROR line over partial stdout"
partial_stdout_file="$TEST_TMP_DIR/codex-partial-stdout-failed.md"
cat > "$partial_stdout_file" <<'EOF'
# Agent: codex-standard
# Started: Mon Sep 28 18:55:17 -03 2026

## Output
```
Reviewing the diff for correctness and logic bugs.
```

## Status: FAILED (exit code: 1)

## Error Log
```
OpenAI Codex v0.146.0
--------
model: gpt-5.6-sol
--------
ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 7:17 PM.
```
EOF
detail="$(review_result_failure_detail "$partial_stdout_file")"
if [[ "$detail" == "$codex_usage_limit_error" ]]; then
    test_pass
else
    test_fail "stderr ERROR line lost to partial stdout: ${detail:-<empty>}"
fi

test_case "review failure detail prefers the last ERROR line in a transcript Output"
transcript_output_file="$TEST_TMP_DIR/codex-transcript-output-failed.md"
cat > "$transcript_output_file" <<'EOF'
# Agent: codex-standard
# Started: Mon Sep 28 18:55:17 -03 2026

## Output
```
OpenAI Codex v0.146.0
--------
model: gpt-5.6-sol
--------
user
If required review is unavailable or denied, report incomplete coverage without
claiming completion.

## Assigned task
You are the implementation-logic-reviewer specialist.
ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 7:17 PM.
```

## Status: FAILED (exit code: 1)
EOF
detail="$(review_result_failure_detail "$transcript_output_file")"
if [[ "$detail" == "$codex_usage_limit_error" ]]; then
    test_pass
else
    test_fail "transcript Output reported its first line instead of the error: ${detail:-<empty>}"
fi

test_case "review failure detail reads the message from a codex JSON error"
codex_json_error_file="$TEST_TMP_DIR/codex-json-error-failed.md"
cat > "$codex_json_error_file" <<'EOF'
# Agent: codex
# Started: Tue Jul 21 18:54:30 -03 2026

## Output
```
(no output captured)
```

## Status: FAILED (exit code: 1)

## Error Log
```
OpenAI Codex v0.144.0
--------
model: gpt-5.4
--------
user
You are a code reviewer. Review the following diff.
diff --git a/src/client.ts b/src/client.ts
-    throw new Error(
+    throw new ClientError(

## What to look for
Correctness and logic bugs.
ERROR: {
  "type": "error",
  "error": {
    "type": "invalid_request_error",
    "code": "invalid_value",
    "message": "Invalid value: 'max'. Supported values are: 'none', 'minimal', 'low', 'medium', 'high', and 'xhigh'.",
    "param": "reasoning.effort"
  },
  "status": 400
}
```
EOF
detail="$(review_result_failure_detail "$codex_json_error_file")"
if [[ "$detail" == "ERROR: Invalid value: 'max'. Supported values are: 'none', 'minimal', 'low', 'medium', 'high', and 'xhigh'." ]]; then
    test_pass
else
    test_fail "codex JSON error message was not reported: ${detail:-<empty>}"
fi

test_case "review failure detail prefers an error line over the first Output line"
output_error_file="$TEST_TMP_DIR/output-error-after-progress.md"
cat > "$output_error_file" <<'EOF'
# Agent result

## Output
```
Connecting to the provider API...
Error: 429 Too Many Requests (rate limit exceeded)
```

## Status: FAILED (Provider exited 1)
EOF
detail="$(review_result_failure_detail "$output_error_file")"
if [[ "$detail" == "Error: 429 Too Many Requests (rate limit exceeded)" ]]; then
    test_pass
else
    test_fail "Output error line lost to the first Output line: ${detail:-<empty>}"
fi

test_case "review failure detail keeps the first Output line when nothing looks like an error"
login_failure_file="$TEST_TMP_DIR/output-no-error-line.md"
cat > "$login_failure_file" <<'EOF'
# Agent result

## Output
```
Not logged in · Please run /login
Run claude, then /login, to sign in again.
```

## Status: FAILED (exit code: 1)
EOF
detail="$(review_result_failure_detail "$login_failure_file")"
if [[ "$detail" == "Not logged in · Please run /login" ]]; then
    test_pass
else
    test_fail "first Output line fallback changed: ${detail:-<empty>}"
fi

test_case "single-provider override keeps every review phase on the requested provider"
override_fleet="$({
    review_single_provider_is_available() { [[ "$1" == openai-compatible-agent ]]; }
    OCTO_ALLOWED_PROVIDERS=openai-compatible-agent OCTOPUS_REVIEW_SINGLE_PROVIDER=openai-compatible-agent build_review_fleet
})"
override_phase="$({
    review_single_provider_is_available() { [[ "$1" == openai-compatible-agent ]]; }
    OCTO_ALLOWED_PROVIDERS=openai-compatible-agent OCTOPUS_REVIEW_SINGLE_PROVIDER=openai-compatible-agent review_phase_provider claude-sonnet
})"
debate_block="$(sed -n '/# ── Debate gate/,/# ── ROUND 3/p' "$PROJECT_ROOT/scripts/lib/review.sh")"
if [[ "$(wc -l <<< "$override_fleet" | tr -d ' ')" -eq 1 ]] &&
   [[ "$override_fleet" == openai-compatible-agent:general-reviewer:* ]] &&
   [[ "$override_phase" == "openai-compatible-agent" ]] &&
   [[ "$override_fleet" != *"claude"* ]] &&
   grep -q 'review_phase_provider' <<< "$debate_block" &&
   ! grep -q 'review_run_agent_sync_progress "codex"' <<< "$debate_block"; then
    test_pass
else
    test_fail "single-provider review escaped to another provider: fleet=$override_fleet phase=$override_phase"
fi

test_case "single-provider override fails closed without caller availability authority"
override_rc=0
override_output="$(unset AVAILABLE_AGENTS; OCTO_ALLOWED_PROVIDERS=openai-compatible-agent OCTOPUS_REVIEW_SINGLE_PROVIDER=openai-compatible-agent review_single_provider_override 2>/dev/null)" || override_rc=$?
if [[ "$override_rc" -ne 0 && -z "$override_output" ]]; then
    test_pass
else
    test_fail "override was accepted without an availability authority: rc=$override_rc output=[$override_output]"
fi

test_case "static provider inventory is not live availability authority"
override_rc=0
override_output="$({
    is_agent_available_v2() { return 1; }
    AVAILABLE_AGENTS=perplexity \
        OCTO_ALLOWED_PROVIDERS=perplexity \
        OCTOPUS_REVIEW_SINGLE_PROVIDER=perplexity \
        review_single_provider_override 2>/dev/null
})" || override_rc=$?
if [[ "$override_rc" -ne 0 && -z "$override_output" ]]; then
    test_pass
else
    test_fail "static inventory admitted an unavailable provider: rc=$override_rc output=[$override_output]"
fi

test_case "shared live resolver may admit a non-host single provider"
override_output="$({
    is_agent_available_v2() { [[ "$1" == perplexity ]]; }
    OCTO_ALLOWED_PROVIDERS=perplexity \
        OCTOPUS_REVIEW_SINGLE_PROVIDER=perplexity \
        review_single_provider_override 2>/dev/null
})"
if [[ "$override_output" == perplexity ]]; then
    test_pass
else
    test_fail "live resolver did not admit the available provider: output=[$override_output]"
fi

test_case "review provider mapping keeps claude-sdk before the broad Claude glob"
sdk_line="$(grep -n 'claude-sdk\*)' "$PROJECT_ROOT/scripts/lib/review.sh" | head -1 | cut -d: -f1)"
claude_line="$(grep -n '^[[:space:]]*claude\*)' "$PROJECT_ROOT/scripts/lib/review.sh" | head -1 | cut -d: -f1)"
if [[ -n "$sdk_line" && -n "$claude_line" && "$sdk_line" -lt "$claude_line" ]]; then
    test_pass
else
    test_fail "claude-sdk must precede claude* in review provider mapping"
fi

test_case "OpenAI-compatible failures are visible with their full detail"
printf '%s\n' "openai-compatible|fallback|You've hit your weekly limit · resets Aug 15, 7am (UTC)" > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1"
    print_provider_report "$2"
' _ "$PROJECT_ROOT/scripts/lib/review.sh" "$status_file")"
if grep -Eq 'Compatible:[[:space:]]+.*FALLBACK' <<< "$report" &&
   [[ "$report" == *"You've hit your weekly limit · resets Aug 15, 7am (UTC)"* ]]; then
    test_pass
else
    test_fail "OpenAI-compatible provider failure was hidden or truncated: $report"
fi

test_case "Copilot fallback failures are visible with their full detail"
printf '%s\n' "copilot|fallback|Copilot request denied by repository policy" > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1"
    print_provider_report "$2"
' _ "$PROJECT_ROOT/scripts/lib/review.sh" "$status_file")"
if grep -Eq 'Copilot:[[:space:]]+.*FALLBACK' <<< "$report" &&
   [[ "$report" == *"Copilot request denied by repository policy"* ]]; then
    test_pass
else
    test_fail "Copilot provider failure was hidden or truncated: $report"
fi

test_case "provider report renders admitted contextual providers with canonical keys"
printf '%s\n' \
  'vibe|ok|completed' \
  'atlas-cloud|fallback|Atlas request failed' \
  'anthropic|ok|completed' > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1/scripts/lib/provider-registry.sh"
    source "$1/scripts/lib/review.sh"
    print_provider_report "$2"
' _ "$PROJECT_ROOT" "$status_file")"
if grep -Eq 'Vibe:[[:space:]]+.*OK' <<< "$report" && \
   grep -Eq 'Atlascloud:[[:space:]]+.*FALLBACK' <<< "$report" && \
   grep -Eq 'Claude:[[:space:]]+.*OK' <<< "$report" && \
   [[ "$report" == *'Atlas request failed'* ]]; then
    test_pass
else
    test_fail "provider report omitted or mis-keyed a contextual provider: $report"
fi

test_case "provider report keeps distinct models from the same provider"
: > "$status_file"
review_append_provider_status "$status_file" 'commandcode:model-one.v1' implementation-logic-reviewer ok completed
review_append_provider_status "$status_file" 'commandcode:model-two.v2' implementation-security-reviewer fallback 'second model failed'
status_records="$(cat "$status_file")"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1/scripts/lib/provider-registry.sh"
    source "$1/scripts/lib/review.sh"
    print_provider_report "$2"
' _ "$PROJECT_ROOT" "$status_file")"
if [[ "$status_records" == *'v2|commandcode|model-one.v1|ok|completed'* ]] && \
   [[ "$status_records" == *'v2|commandcode|model-two.v2|fallback|second model failed'* ]] && \
   grep -Eq 'Commandcode/model-one\.v1:.*OK' <<< "$report" && \
   grep -Eq 'Commandcode/model-two\.v2:.*FALLBACK' <<< "$report" && \
   [[ "$(grep -cE 'Commandcode/model-(one\.v1|two\.v2):' <<< "$report")" -eq 2 ]]; then
    test_pass
else
    test_fail "same-provider model identities collapsed in report: $report"
fi

test_case "v2 provider status keeps exact OpenAI-compatible registry identities"
: > "$status_file"
for exact_provider in openai-compatible openai-tools openai-compatible-agent; do
    review_append_provider_status "$status_file" "${exact_provider}:shared-model" implementation-logic-reviewer ok completed
done
status_records="$(cat "$status_file")"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1/scripts/lib/provider-registry.sh"
    source "$1/scripts/lib/review.sh"
    print_provider_report "$2"
' _ "$PROJECT_ROOT" "$status_file")"
if [[ "$status_records" == *'v2|openai-compatible|shared-model|ok|completed'* ]] && \
   [[ "$status_records" == *'v2|openai-tools|shared-model|ok|completed'* ]] && \
   [[ "$status_records" == *'v2|openai-compatible-agent|shared-model|ok|completed'* ]] && \
   [[ "$(grep -cE 'Openai-(compatible|tools|compatible-agent)/shared-model:.*OK' <<< "$report")" -eq 3 ]]; then
    test_pass
else
    test_fail "exact v2 provider identities collided: records=[$status_records] report=[$report]"
fi

test_case "legacy OpenAI-compatible status still aggregates by provider family"
printf '%s\n' \
  'openai-compatible|ok|completed' \
  'openai-tools|fallback|tool loop failed' \
  'openai-compatible-agent|ok|completed' > "$status_file"
report="$(env "HOME=${TEST_TMP_DIR}" bash -c '
    source "$1/scripts/lib/provider-registry.sh"
    source "$1/scripts/lib/review.sh"
    print_provider_report "$2"
' _ "$PROJECT_ROOT" "$status_file")"
if [[ "$(grep -cE 'Compatible:[[:space:]]+' <<< "$report")" -eq 1 ]] && \
   ! grep -Eq 'Openai-(tools|compatible-agent):' <<< "$report"; then
    test_pass
else
    test_fail "legacy provider family status stopped aggregating: $report"
fi

test_case "synthesis lifecycle event uses the canonical provider key"
synthesis_event="$(sed -n '/# #498: emit a synthesis lifecycle event/,/if \[\[ -n "$proof_dir" \]\]/p' "$PROJECT_ROOT/scripts/lib/review.sh")"
if grep -Fq 'provider="$synthesis_provider_key"' <<< "$synthesis_event" && \
   ! grep -Fq 'provider="$synthesis_provider"' <<< "$synthesis_event"; then
    test_pass
else
    test_fail "synthesis event does not use the canonical provider key"
fi

test_summary
;;

routing)
# Tests provider routing logic

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$SCRIPT_DIR/../helpers/mock-helpers.sh"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "Provider Routing"

test_provider_detection() {
    test_case "Detects available providers"

    # Mock both providers available
    mock_provider_available "codex" "true"
    mock_provider_available "gemini" "true"

    # Test that orchestrate can detect providers (dry-run)
    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)
    local exit_code=$?

    # Should succeed when providers available
    assert_success "$exit_code" "Should succeed with providers available"
    test_pass
}

test_single_provider_fallback() {
    test_case "Falls back to single provider when one unavailable"

    # Mock only codex available
    mock_provider_available "codex" "true"
    mock_command "gemini" "exit 127"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)
    local exit_code=$?

    # Should still work with single provider
    if [[ $exit_code -eq 0 ]] || ! grep -qi "fatal\|error.*no providers" <<< "$output"; then
        test_pass
    else
        test_fail "Should work with single provider: $output"
    fi
}

test_command_execution() {
    test_case "Commands execute with valid syntax"

    # Test each command in dry-run mode
    local commands=("probe" "grasp" "tangle" "ink" "embrace" "grapple" "squeeze")

    for cmd in "${commands[@]}"; do
        local result=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n "$cmd" "test" 2>&1)
        local code=$?

        if [[ $code -ne 0 ]]; then
            test_fail "Command $cmd failed in dry-run: $result"
            return 1
        fi
    done

    test_pass
}

test_help_accessibility() {
    test_case "Help is accessible for all commands"

    local commands=("probe" "grasp" "tangle" "ink" "embrace" "grapple" "squeeze")

    for cmd in "${commands[@]}"; do
        local help_output=$("$PROJECT_ROOT/scripts/orchestrate.sh" "$cmd" --help 2>&1 || true)

        if ! grep -qi "usage\|help\|$cmd" <<< "$help_output"; then
            test_fail "No help for command: $cmd"
            return 1
        fi
    done

    test_pass
}

test_invalid_command_handling() {
    test_case "Invalid commands show appropriate error"

    local output=$("$PROJECT_ROOT/scripts/orchestrate.sh" invalid-nonexistent-command 2>&1 || true)

    if grep -qi "error\|invalid\|unknown\|usage" <<< "$output"; then
        test_pass
    else
        test_fail "Should show error for invalid command"
    fi
}

test_design_token_boundaries() {
    test_case "Does not treat build as a UI design request"

    # The UI/UX classifier must match standalone tokens. "build" contains
    # "ui" but should remain a normal implementation task.
    source "$PROJECT_ROOT/scripts/lib/routing.sh"
    local build_class
    local ui_class
    build_class=$(classify_task "the nightly build is failing, implement the retry fix")
    ui_class=$(classify_task "UI design for the dashboard")

    if [[ "$build_class" == "design" ]]; then
        test_fail "build prompt was misclassified as design"
        return 1
    fi
    if [[ "$ui_class" != "native-design-ui-ux" ]]; then
        test_fail "standalone UI prompt was not routed to native design"
        return 1
    fi

    test_pass
}

# Run all tests
test_provider_detection
test_single_provider_fallback
test_command_execution
test_help_accessibility
test_invalid_command_handling
test_design_token_boundaries

test_summary
;;

routing-features-consumers)
# Static regression checks for routing.features.* consumers.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ROUTING="$PROJECT_ROOT/scripts/lib/routing.sh"
PARALLEL="$PROJECT_ROOT/scripts/lib/parallel.sh"
DEBATE="$PROJECT_ROOT/scripts/lib/debate.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "routing.features consumers"

assert_file_has() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qE "$pattern" "$file"; then
        test_pass
    else
        test_fail "pattern not found in $(basename "$file"): $pattern"
    fi
}

assert_file_lacks() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qE "$pattern" "$file"; then
        test_fail "unexpected pattern found in $(basename "$file"): $pattern"
    else
        test_pass
    fi
}

for file in "$ROUTING" "$PARALLEL" "$DEBATE"; do
    test_case "$(basename "$file") has valid bash syntax"
    if bash -n "$file" 2>/dev/null; then
        test_pass
    else
        test_fail "syntax error in $file"
    fi
done

assert_file_has "$ROUTING" '^resolve_provider_to_agent\(\)' \
    "shared provider resolver exists"

assert_file_has "$PARALLEL" 'resolve_provider_to_agent "\$_a"' \
    "fan_out uses shared provider resolver"

assert_file_has "$DEBATE" 'resolve_provider_to_agent "\$_provider"' \
    "debate uses shared provider resolver"

assert_file_has "$DEBATE" 'grep -cv .*\|\| true' \
    "debate participant count is pipefail-safe"

assert_file_has "$DEBATE" '2>/dev/null \|\| true' \
    "debate config jq read is failure-tolerant"

assert_file_has "$PARALLEL" '2>/dev/null \|\| true' \
    "parallel config jq read is failure-tolerant"

assert_file_has "$DEBATE" '_resolved_count' \
    "debate config logging is gated on resolved participants"

assert_file_lacks "$DEBATE" 'codex, gemini, sonnet, or hybrid' \
    "debate synthesis choices are not hardcoded"

assert_file_has "$DEBATE" '\$\{label_a_upper\}, \$\{label_b_upper\}, \$\{label_c_upper\}, or hybrid' \
    "debate synthesis choices use dynamic labels"

test_case "provider resolver maps configured tokens to available agents"
AVAILABLE_AGENTS="codex agy claude-sonnet claude-opus openrouter qwen perplexity"
source "$ROUTING"
if [[ "$(resolve_provider_to_agent claude)" == "claude-sonnet" ]] \
   && [[ "$(resolve_provider_to_agent openrouter)" == "openrouter" ]] \
   && ! resolve_provider_to_agent missing-provider >/dev/null 2>&1; then
    test_pass
else
    test_fail "provider resolver did not map/validate expected tokens"
fi

test_case "fan_out consumes configured parallel providers at runtime"
if (
    tmp_home=$(mktemp -d)
    trap 'rm -rf "$tmp_home"' EXIT
    export HOME="$tmp_home"
    mkdir -p "$HOME/.claude-octopus/config"
    cat > "$HOME/.claude-octopus/config/providers.json" <<'JSON'
{"routing":{"features":{"parallel":["claude","gemini","missing-provider"]}}}
JSON
    # The persisted gemini token represents a stale config and must be
    # canonicalized to the available AGY seat before dispatch.
    AVAILABLE_AGENTS="claude-sonnet agy"
    RESULTS_DIR="$tmp_home/results"
    CYAN=""
    NC=""
    log() { :; }
    sleep() { :; }
    spawn_agent_capture_pid() {
        printf '%s\n' "$1" >> "$tmp_home/spawned"
        echo "$$"
    }
    source "$PARALLEL"
    fan_out "runtime provider config" >/dev/null
    grep -qx "claude-sonnet" "$tmp_home/spawned" && \
        grep -qx "agy" "$tmp_home/spawned" && \
        ! grep -qx "missing-provider" "$tmp_home/spawned"
); then
    test_pass
else
    test_fail "fan_out did not consume configured providers correctly"
fi

test_case "grapple_debate keeps duplicate display labels unique at runtime"
if (
    tmp_home=$(mktemp -d)
    trap 'rm -rf "$tmp_home"' EXIT
    export HOME="$tmp_home"
    mkdir -p "$HOME/.claude-octopus/config"
    cat > "$HOME/.claude-octopus/config/providers.json" <<'JSON'
{"routing":{"features":{"debate":["claude","claude-sonnet"]}}}
JSON
    AVAILABLE_AGENTS="claude-sonnet"
    DRY_RUN=true
    RED=""
    CYAN=""
    NC=""
    _BOX_TOP=""
    _BOX_BOT=""
    PLUGIN_DIR="$PROJECT_ROOT"
    log() { :; }
    source "$DEBATE"
    output=$(grapple_debate "runtime debate config" "default" 3 "standard")
    grep -q "Sonnet vs claude-sonnet vs claude-sonnet-c" <<< "$output"
); then
    test_pass
else
    test_fail "grapple_debate did not make duplicate labels unique"
fi

test_summary
;;

routing-preview)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Offline routing preview"

HELPER="$PROJECT_ROOT/scripts/helpers/preview-routing.py"
SUPERVISOR="$PROJECT_ROOT/shared/process_supervisor.py"

export PYTHONDONTWRITEBYTECODE=1

run_preview() {
    printf '%s\n' "$1" | python3 -B "$HELPER" --input -
}

test_case "policy preview preserves resolver result and denies dispatch verification"
policy_request='{"schema_version":1,"kind":"policy","prompt":"review this change","role":"reviewer","phase":"deliver","policy":"eval","user_pin":"","project_pin":"","requires_independent":true,"author_model":"gpt-5.6-sol","candidate_verifier":"claude-opus-5","observations":[]}'
if output="$(run_preview "$policy_request")" &&
   jq -e '.preview_kind == "policy" and
          .decision.task_class == "review" and
          .decision.model == "claude-opus-5" and
          .production_dispatch_verified == false and
          .dispatch_admissibility == "not_checked"' <<<"$output" >/dev/null; then
    test_pass
else
    test_fail "policy preview did not preserve its limited guarantee: ${output:-no output}"
fi

test_case "unknown author family cannot establish independent coverage"
unknown_request="${policy_request/\"gpt-5.6-sol\"/\"opaque-model\"}"
if output="$(run_preview "$unknown_request")" &&
   jq -e '.decision.coverage == "independent" and
          .independence_qualified == false and
          (.limitations | index("independence-not-established-author-family-unknown"))' <<<"$output" >/dev/null; then
    test_pass
else
    test_fail "raw resolver independence was not qualified"
fi

test_case "workflow preview matches production precedence without resolving a model"
workflow_request='{"schema_version":1,"kind":"workflow-provider","phase":"tangle","operation":"coding","role":"implementer","default_provider":"claude-sonnet","config":{"routing":{"roles":{"implementer":"ollama:local-model"},"phases":{}}},"environment":{"OCTOPUS_TANGLE_CODING_AGENT":"agy"},"available_binaries":["codex"],"observations":[]}'
if output="$(run_preview "$workflow_request")" &&
   jq -e '.decision.provider == "agy" and .decision.effective_model == null and
          .production_dispatch_verified == false' <<<"$output" >/dev/null; then
    test_pass
else
    test_fail "phase-operation precedence or model honesty drifted: ${output:-no output}"
fi

test_case "caller-supplied effective reviewer choice reaches production selector"
review_request='{"schema_version":1,"kind":"workflow-provider","phase":"deliver","operation":"review","role":"reviewer","default_provider":"codex-review","config":{"routing":{"roles":{},"phases":{}}},"environment":{},"available_binaries":["codex"],"effective_preferences":{"reviewer_flip":"claude"},"observations":[]}'
if output="$(run_preview "$review_request")" &&
   jq -e '.decision.provider == "claude-opus" and
          .decision.reviewer_choice_source == "caller-supplied-effective-choice"' <<<"$output" >/dev/null; then
    test_pass
else
    test_fail "effective reviewer choice was dropped: ${output:-no output}"
fi

test_case "environment override outranks supplied effective preference"
override_request='{"schema_version":1,"kind":"workflow-provider","phase":"deliver","operation":"review","role":"reviewer","default_provider":"codex-review","config":{"routing":{"roles":{},"phases":{}}},"environment":{"OCTOPUS_REVIEWER_FLIP":"codex"},"available_binaries":["codex"],"effective_preferences":{"reviewer_flip":"claude"},"observations":[]}'
if output="$(run_preview "$override_request")" &&
   jq -e '.decision.provider == "codex-review" and
          .decision.reviewer_choice_source == "request-environment-override"' <<<"$output" >/dev/null; then
    test_pass
else
    test_fail "request environment precedence drifted: ${output:-no output}"
fi

test_case "credentials and duplicate keys fail closed without value reflection"
secret='octopus-routing-secret-sentinel'
bad='{"schema_version":1,"schema_version":1,"kind":"workflow-provider","OPENAI_API_KEY":"octopus-routing-secret-sentinel"}'
set +e
error="$(run_preview "$bad" 2>&1)"
rc=$?
set -e
if [[ "$rc" -eq 2 && "$error" != *"$secret"* ]]; then
    test_pass
else
    test_fail "invalid protocol rc=$rc error=$error"
fi

test_case "malformed and oversized input fails closed while shell metacharacters remain prompt data"
if HELPER="$HELPER" PROJECT_ROOT="$PROJECT_ROOT" python3 -I -B - <<'PYTEST'
import json
import os
import subprocess
import tempfile
from pathlib import Path

helper = os.environ["HELPER"]
root = Path(os.environ["PROJECT_ROOT"])
base = {
    "schema_version": 1,
    "kind": "policy",
    "prompt": "$(touch routing-preview-escape); review",
    "role": "reviewer",
    "phase": "deliver",
    "policy": "eval",
    "user_pin": "",
    "project_pin": "",
    "requires_independent": False,
    "author_model": "",
    "candidate_verifier": "",
    "observations": [],
}
ok = subprocess.run([helper, "--input", "-"], input=json.dumps(base), text=True, capture_output=True, cwd=root)
assert ok.returncode == 0, ok.stderr
assert not (root / "routing-preview-escape").exists()
oversized = subprocess.run([helper, "--input", "-"], input="x" * (1024 * 1024 + 1), text=True, capture_output=True)
assert oversized.returncode == 2
bad_version = dict(base, schema_version=2)
invalid = subprocess.run([helper, "--input", "-"], input=json.dumps(bad_version), text=True, capture_output=True)
assert invalid.returncode == 2
boolean_version = dict(base, schema_version=True)
invalid = subprocess.run([helper, "--input", "-"], input=json.dumps(boolean_version), text=True, capture_output=True)
assert invalid.returncode == 2

observation = {
    "provider": "codex",
    "readiness": "available",
    "billing_mode": "subscription",
    "checked_at": "2026-09-06T00:00:00Z",
    "source": "test",
}
malformed = [
    dict(base, policy=[]),
    dict(base, prompt="\ud800"),
    dict(base, prompt="prefix\0suffix"),
    dict(base, observations=[dict(observation, readiness=[])]),
    dict(base, observations=[dict(observation, billing_mode=[])]),
]
for request in malformed:
    invalid = subprocess.run(
        [helper, "--input", "-"],
        input=json.dumps(request),
        text=True,
        capture_output=True,
    )
    assert invalid.returncode == 2, (request, invalid.returncode, invalid.stderr)
    assert "Traceback" not in invalid.stderr
huge_integer = json.dumps(base).replace('"schema_version": 1', '"schema_version": ' + "9" * 5000, 1)
invalid = subprocess.run([helper, "--input", "-"], input=huge_integer, text=True, capture_output=True)
assert invalid.returncode == 2 and not invalid.stdout and "Traceback" not in invalid.stderr

workflow = {
    "schema_version": 1,
    "kind": "workflow-provider",
    "phase": "deliver",
    "operation": "review",
    "role": "reviewer",
    "default_provider": "codex-review",
    "config": {"routing": {"roles": {}, "phases": {}}},
    "environment": {},
    "available_binaries": [],
    "effective_preferences": {"reviewer_flip": None},
    "observations": [],
}
invalid = subprocess.run([helper, "--input", "-"], input=json.dumps(workflow), text=True, capture_output=True)
assert invalid.returncode == 2 and "Traceback" not in invalid.stderr
workflow["effective_preferences"]["reviewer_flip"] = []
invalid = subprocess.run([helper, "--input", "-"], input=json.dumps(workflow), text=True, capture_output=True)
assert invalid.returncode == 2 and "Traceback" not in invalid.stderr
PYTEST
then
    test_pass
else
    test_fail "input validation, size bound, or prompt transport failed"
fi

test_case "ambient credentials are not propagated and binary markers are not invoked"
if output="$(OPENAI_API_KEY=octopus-routing-secret AWS_SECRET_ACCESS_KEY=octopus-aws-secret run_preview "$workflow_request")" &&
   jq -e '.status == "complete"' <<<"$output" >/dev/null &&
   [[ "$output" != *octopus-routing-secret* && "$output" != *octopus-aws-secret* ]]; then
    test_pass
else
    test_fail "preview leaked ambient credentials or invoked a marker"
fi

test_case "strict supervisor rejects diagnostics truncated before valid JSON"
if SUPERVISOR="$SUPERVISOR" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import subprocess
import sys
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("preview_supervisor_test", os.environ["SUPERVISOR"])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with tempfile.TemporaryDirectory() as directory:
    try:
        module.run_bounded_process(
            [sys.executable, "-c", 'print("D" * 4096 + "{}")'],
            Path(directory), 2, shell=False, output_limit=16, strict_output=True,
        )
    except module.OutputLimitExceeded:
        pass
    else:
        raise AssertionError("overflow ending in valid JSON was accepted")
PYTEST
then
    test_pass
else
    test_fail "strict output overflow was not rejected"
fi

test_case "strict supervisor rejects output that never reaches EOF within its deadline"
if SUPERVISOR="$SUPERVISOR" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

if os.name != "posix":
    raise SystemExit(0)
spec = importlib.util.spec_from_file_location("preview_incomplete_output", os.environ["SUPERVISOR"])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
child = "import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); print('{}',flush=True); time.sleep(2)"
launcher = "import subprocess,sys,time; subprocess.Popen([sys.executable,'-c',%r]); time.sleep(0.18)" % child
with tempfile.TemporaryDirectory() as directory:
    started = time.monotonic()
    try:
        module.run_bounded_process(
            [sys.executable, "-c", launcher], Path(directory), 0.2,
            shell=False, output_limit=1024, kill_grace=0.1, strict_output=True,
        )
    except (subprocess.TimeoutExpired, module.IncompleteOutput):
        pass
    else:
        raise AssertionError("a valid prefix without EOF was accepted")
    assert time.monotonic() - started < 0.55
PYTEST
then
    test_pass
else
    test_fail "strict preview accepted an incompletely drained JSON prefix"
fi

test_case "SIGTERM exits cleanly and removes the helper-owned temporary directory"
if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import os
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

helper = os.environ["HELPER"]
with tempfile.TemporaryDirectory() as directory:
    request = Path(directory, "request.json")
    marker = Path(directory, "temp-path")
    request.write_text('{"schema_version":1,"kind":"policy","prompt":"review","role":"reviewer","phase":"deliver","policy":"off","user_pin":"","project_pin":"","requires_independent":false,"author_model":"","candidate_verifier":"","observations":[]}')
    program = r'''
import importlib.util, sys, time
from pathlib import Path
helper_path, request_path, marker_path = sys.argv[1:4]
spec=importlib.util.spec_from_file_location("preview_sigterm", helper_path)
mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
def slow(_request, temp_root):
    # Rename, so the parent never reads the marker before the path is in it.
    Path(marker_path + ".tmp").write_text(str(temp_root))
    Path(marker_path + ".tmp").replace(marker_path)
    while True: time.sleep(0.05)
mod.preview_policy=slow
sys.argv=[helper_path, "--input", request_path]
raise SystemExit(mod.main())
    '''
    process = subprocess.Popen([sys.executable, "-I", "-B", "-c", program, helper, str(request), str(marker)])
    deadline = time.monotonic() + 2
    while not marker.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert marker.exists(), "preview did not enter temporary workspace"
    temp_path = Path(marker.read_text())
    process.send_signal(signal.SIGTERM)
    assert process.wait(timeout=2) == 130
    assert not temp_path.exists(), temp_path
PYTEST
then
    test_pass
else
    test_fail "SIGTERM left preview temporary state behind"
fi

test_summary
;;

routing-rules)
# Tests agent routing rules (v8.19.0)

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$HOME" "$WORKSPACE_DIR"

test_suite "Agent Routing Rules"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_load_routing_rules_function_exists() {
    test_case "load_routing_rules function exists"

    if grep -q "load_routing_rules()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "load_routing_rules function not found"
    fi
}

test_match_routing_rule_function_exists() {
    test_case "match_routing_rule function exists"

    if grep -q "match_routing_rule()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "match_routing_rule function not found"
    fi
}

test_routing_first_match_wins() {
    test_case "Routing uses first-match-wins evaluation"

    local func_body
    func_body=$(sed -n '/^match_routing_rule()/,/^}/p' "$ALL_SRC")

    # Should return after first match
    if grep -q "return 0" <<< "$func_body"; then
        test_pass
    else
        test_fail "First-match-wins pattern not found"
    fi
}

test_routing_no_match_returns_1() {
    test_case "No match returns exit code 1"

    local func_body
    func_body=$(sed -n '/^match_routing_rule()/,/^}/p' "$ALL_SRC")

    if grep -q "return 1" <<< "$func_body"; then
        test_pass
    else
        test_fail "No-match return 1 not found"
    fi
}

test_routing_graceful_no_file() {
    test_case "Missing routing rules file handled gracefully"

    local func_body
    func_body=$(sed -n '/^load_routing_rules()/,/^}/p' "$ALL_SRC")

    if grep -q "return 1" <<< "$func_body"; then
        test_pass
    else
        test_fail "Missing file not handled gracefully"
    fi
}

test_routing_in_spawn_agent() {
    test_case "Routing rules checked in spawn_agent"

    local spawn_body
    spawn_body=$(sed -n '/^spawn_agent() {$/,/^}$/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")
    if grep -Fq '$(match_routing_rule ' <<< "$spawn_body"; then
        test_pass
    else
        test_fail "Routing rules not checked in spawn_agent"
    fi
}

test_dry_run_with_routing() {
    test_case "Dry-run works with routing rules code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_load_routing_rules_function_exists
test_match_routing_rule_function_exists
test_routing_first_match_wins
test_routing_no_match_returns_1
test_routing_graceful_no_file
test_routing_in_spawn_agent
test_dry_run_with_routing

rm -f "$ALL_SRC"
test_summary
;;

summarizer-routing)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

test_suite "summarizer routing feature"

CFG="$TEST_TMP_DIR/providers.json"
export OCTOPUS_PROVIDERS_CONFIG="$CFG"
unset OCTOPUS_OVERSIZE_SUMMARIZER

# Keep these tests focused on feature routing rather than the provider registry.
validate_model_name_for_provider() { return 0; }
octo_fallback_canonical_agent_spec() { printf '%s\n' "$1"; }
octo_fallback_admit_automatic_spec() { return 0; }

write_config() {
    cat > "$CFG" <<'JSON'
{
  "routing": {
    "features": {
      "summarizer": [
        "commandcode:vendor/compact-contributor",
        "codex:gpt-mini",
        "commandcode:vendor/free-model:free"
      ]
    }
  }
}
JSON
}
write_config

test_case "routing.features.summarizer preserves configured order and exact model specs"
actual="$(octo_summarizer_candidates)"
expected=$'commandcode:vendor/compact-contributor\ncodex:gpt-mini\ncommandcode:vendor/free-model:free'
if [[ "$actual" == "$expected" ]]; then
    test_pass
else
    test_fail "unexpected summarizer candidates: [$actual]"
fi

test_case "explicit override is first and configured duplicate is de-duplicated"
OCTOPUS_OVERSIZE_SUMMARIZER='codex:gpt-mini'
actual="$(octo_summarizer_candidates)"
unset OCTOPUS_OVERSIZE_SUMMARIZER
expected=$'codex:gpt-mini\ncommandcode:vendor/compact-contributor\ncommandcode:vendor/free-model:free'
if [[ "$actual" == "$expected" ]]; then
    test_pass
else
    test_fail "override order/dedup mismatch: [$actual]"
fi

test_case "invalid explicit override does not suppress configured candidates"
OCTOPUS_OVERSIZE_SUMMARIZER='unknown-provider'
octo_fallback_canonical_agent_spec() {
    [[ "$1" != 'unknown-provider' ]] && printf '%s\n' "$1"
}
actual="$(octo_summarizer_candidates)"
unset OCTOPUS_OVERSIZE_SUMMARIZER
octo_fallback_canonical_agent_spec() { printf '%s\n' "$1"; }
expected=$'commandcode:vendor/compact-contributor\ncodex:gpt-mini\ncommandcode:vendor/free-model:free'
if [[ "$actual" == "$expected" ]]; then
    test_pass
else
    test_fail "invalid override suppressed configured candidates: [$actual]"
fi

test_case "canonical target aliases are not selected for summarization"
printf '%s\n' '{"routing":{"features":{"summarizer":["agy"]}}}' > "$CFG"
unset -f octo_fallback_canonical_agent_spec octo_fallback_admit_automatic_spec
CALLS="$TEST_TMP_DIR/alias-target-calls"
: > "$CALLS"
run_agent_sync() {
    printf '%s\n' "$1" >> "$CALLS"
    printf '%s\n' 'unexpected summary'
}
if summary="$(summarize_then_dispatch 'very long prompt body' researcher antigravity 80)"; then
    test_fail "canonical target alias was dispatched: summary=[$summary] calls=[$(cat "$CALLS")]"
elif [[ ! -s "$CALLS" ]]; then
    test_pass
else
    test_fail "canonical target alias made unexpected calls: [$(cat "$CALLS")]"
fi
octo_fallback_canonical_agent_spec() { printf '%s\n' "$1"; }
octo_fallback_admit_automatic_spec() { return 0; }

test_case "empty summarizer feature has no hidden provider fallback"
printf '%s\n' '{"routing":{"features":{"summarizer":[]}}}' > "$CFG"
actual="$(octo_summarizer_candidates)"
if [[ -z "$actual" ]]; then
    test_pass
else
    test_fail "unexpected hidden fallback candidates: [$actual]"
fi

test_case "missing summarizer feature has no hidden provider fallback"
printf '%s\n' '{"routing":{"features":{}}}' > "$CFG"
actual="$(octo_summarizer_candidates)"
if [[ -z "$actual" ]]; then
    test_pass
else
    test_fail "unexpected candidates without configured feature: [$actual]"
fi

test_case "automatic policy may reject configured seats without reintroducing defaults"
write_config
octo_fallback_admit_automatic_spec() {
    [[ "$1" != 'codex:gpt-mini' ]]
}
actual="$(octo_summarizer_candidates)"
expected=$'commandcode:vendor/compact-contributor\ncommandcode:vendor/free-model:free'
if [[ "$actual" == "$expected" ]]; then
    test_pass
else
    test_fail "policy filtering mismatch: [$actual]"
fi

test_case "summarize_then_dispatch tries configured candidates in order"
write_config
octo_fallback_admit_automatic_spec() { return 0; }
CALLS="$TEST_TMP_DIR/calls"
: > "$CALLS"
run_agent_sync() {
    printf '%s\n' "$1" >> "$CALLS"
    case "$1" in
        commandcode:vendor/compact-contributor) return 1 ;;
        codex:gpt-mini) printf '%s\n' 'condensed summary'; return 0 ;;
        *) return 1 ;;
    esac
}
summary="$(summarize_then_dispatch 'very long prompt body' researcher commandcode 80)"
actual_calls="$(cat "$CALLS")"
expected_calls=$'commandcode:vendor/compact-contributor\ncodex:gpt-mini'
if [[ "$summary" == 'condensed summary' && "$actual_calls" == "$expected_calls" ]]; then
    test_pass
else
    test_fail "dispatch order/result mismatch: summary=[$summary] calls=[$actual_calls]"
fi

test_case "summarizer implementation contains no legacy hard-coded provider cascade"
function_text="$(sed -n '/^summarize_then_dispatch() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/dispatch.sh")"
if ! grep -Eq 'candidates\+=\("agy"|codex-mini.*claude-sonnet|"codex"\)' <<< "$function_text"; then
    test_pass
else
    test_fail "legacy provider cascade is still hard-coded"
fi

test_summary
;;

tangle-reformat-agent-routing)
# Regression checks for tangle decomposition reformat routing.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle reformat agent routing"

WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"
AGENT_UTILS="$PROJECT_ROOT/scripts/lib/agent-utils.sh"
CALL_LOG="$TEST_TMP_DIR/reformat-calls.log"
mkdir -p "$TEST_TMP_DIR"

PLUGIN_DIR="$PROJECT_ROOT"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$TEST_TMP_DIR/results"
mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
log() { :; }

source "$AGENT_UTILS"
source "$WORKFLOWS"

run_agent_sync() {
    local agent="$1"
    local prompt="$2"
    local timeout="$3"
    local role="$4"
    local phase="$5"
    printf '%s|%s|%s|%s\n' "$agent" "$timeout" "$role" "$phase" >> "$CALL_LOG"
    if [[ "$agent" == "gemini" || "$agent" == "agy" ]]; then
        printf '1. [CODING] Reformatted task — Files: scripts/lib/workflows.sh — Task: use configured reformat route\n'
        return 0
    fi
    return 1
}

test_case "reformat uses OCTOPUS_TANGLE_DECOMPOSE_AGENT before legacy defaults"
if (
    rm -f "$CALL_LOG"
    export OCTOPUS_TANGLE_DECOMPOSE_AGENT="gemini"
    export OCTOPUS_TANGLE_DECOMPOSE_FALLBACK_AGENT="codex"
    result=$(tangle_reformat_decomposition "task" "bad decomposition" "overlap" "")
    [[ "$result" == *"Reformatted task"* ]] &&
    [[ "$(sed -n '1p' "$CALL_LOG")" == "gemini|0|researcher|tangle" ]] &&
    [[ "$(wc -l < "$CALL_LOG")" -eq 1 ]]
); then
    test_pass
else
    test_fail "reformat did not use OCTOPUS_TANGLE_DECOMPOSE_AGENT first"
fi

test_case "invalid explicit reformat provider fails closed before dispatch"
if (
    rm -f "$CALL_LOG"
    export OCTOPUS_TANGLE_DECOMPOSE_AGENT="unavailable-agent"
    export OCTOPUS_TANGLE_DECOMPOSE_FALLBACK_AGENT="gemini"
    if tangle_reformat_decomposition "task" "bad decomposition" "overlap" "" >/dev/null 2>&1; then
        exit 1
    fi
    [[ ! -s "$CALL_LOG" ]]
); then
    test_pass
else
    test_fail "invalid explicit provider reached dispatch or fell back"
fi


test_case "reformat keeps legacy agy/codex compatibility when override helper is absent"
if (
    rm -f "$CALL_LOG"
    unset -f octopus_agent_override
    unset OCTOPUS_TANGLE_DECOMPOSE_AGENT
    unset OCTOPUS_TANGLE_DECOMPOSE_FALLBACK_AGENT
    result=$(tangle_reformat_decomposition "task" "bad decomposition" "overlap" "")
    [[ "$result" == *"Reformatted task"* ]] &&
    [[ "$(sed -n '1p' "$CALL_LOG")" == "agy|0|researcher|tangle" ]] &&
    [[ "$(wc -l < "$CALL_LOG")" -eq 1 ]]
); then
    test_pass
else
    test_fail "reformat did not preserve agy/codex compatibility without octopus_agent_override"
fi

test_case "reformat dispatch no longer hardcodes agy claude-sonnet chain"
reformat_body=$(sed -n '/^tangle_reformat_decomposition()/,/^}/p' "$WORKFLOWS")
if [[ "$(printf '%s\n' "$reformat_body" | grep -c 'run_agent_sync "agy"' || true)" -eq 0 ]] &&
   [[ "$(printf '%s\n' "$reformat_body" | grep -c 'run_agent_sync "claude-sonnet"' || true)" -eq 0 ]]; then
    test_pass
else
    test_fail "reformat still contains hardcoded agy/claude-sonnet dispatch"
fi

test_summary
;;

tangle-subtask-allowlist-routing)
# WHY: Tangle's Step 2 routed every [REASONING] subtask to agy whenever the agy
# binary was on PATH, ignoring OCTO_ALLOWED_PROVIDERS. spawn_agent then refused
# the seat ("produced no provider PID"), and that single refusal aborted the
# whole Tangle run after ~15 minutes of design review and decomposition, with
# the CODING subtasks already spawned. A provider outside the allowlist must be
# treated exactly like a missing binary, for [CODING] and [REASONING] alike.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

test_suite "tangle subtask routing honours the provider allowlist"

WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"
unset OCTO_ALLOWED_PROVIDERS
mkdir -p "$TEST_TMP_DIR/provider-allowlist"
export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/provider-allowlist"

STUB_ALL="$TEST_TMP_DIR/bin-all"
STUB_CODEX="$TEST_TMP_DIR/bin-codex"
STUB_NONE="$TEST_TMP_DIR/bin-none"
mkdir -p "$STUB_ALL" "$STUB_CODEX" "$STUB_NONE"
for stub in "$STUB_ALL/agy" "$STUB_ALL/codex" "$STUB_CODEX/codex"; do
    printf '#!/bin/sh\nexit 0\n' > "$stub"
    chmod +x "$stub"
done

route() {
    local stub_dir="$1" allowlist="$2" kind="$3" agent="$4"
    (
        if [[ -n "$allowlist" ]]; then
            export OCTO_ALLOWED_PROVIDERS="$allowlist"
        else
            unset OCTO_ALLOWED_PROVIDERS
        fi
        PATH="$stub_dir:/usr/bin:/bin"
        command() {
            if [[ "${1:-}" == "-v" && ( "${2:-}" == "agy" || "${2:-}" == "codex" ) ]]; then
                if [[ -x "$stub_dir/$2" ]]; then
                    printf '%s\n' "$stub_dir/$2"
                    return 0
                fi
                return 1
            fi
            builtin command "$@"
        }
        tangle_route_subtask_agent "$kind" "$agent"
    )
}

expect_route() {
    local name="$1" expected="$2"
    shift 2
    test_case "$name"
    local got
    got=$(route "$@")
    if [[ "$got" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected $expected, got $got"
    fi
}

expect_route "allowlist 'codex claude' sends [REASONING] away from an installed agy to codex" \
    codex "$STUB_ALL" "codex claude" reasoning agy
expect_route "allowlist 'claude' sends [REASONING] to claude-sonnet when agy and codex are both installed" \
    claude-sonnet "$STUB_ALL" "claude" reasoning agy
expect_route "allowlist 'claude' sends [CODING] away from codex to claude-sonnet" \
    claude-sonnet "$STUB_ALL" "claude" coding codex
expect_route "allowlist 'codex claude' keeps [CODING] on codex" \
    codex "$STUB_ALL" "codex claude" coding codex
expect_route "allowlist 'codex claude' moves a disallowed [CODING] override to codex" \
    codex "$STUB_ALL" "codex claude" coding agy
expect_route "no allowlist keeps an installed agy for [REASONING]" \
    agy "$STUB_ALL" "" reasoning agy
expect_route "no allowlist falls back from a missing agy to codex" \
    codex "$STUB_CODEX" "" reasoning agy
expect_route "no allowlist falls back to claude-sonnet when neither agy nor codex is installed" \
    claude-sonnet "$STUB_NONE" "" reasoning agy
expect_route "no allowlist leaves [CODING] alone even when its binary is missing" \
    codex "$STUB_NONE" "" coding codex

# Use the actual Step 2 setup, with a marker in place of fleet dispatch.
step2_setup=$(sed -n '/# Step 2: Parallel execution/,/^[[:space:]]*fleet_dispatch_begin$/p' "$WORKFLOWS")
run_step2_setup() (
    local subtasks="$1" parseable_subtask_count="$2"
    local task_group=fixture TMUX_MODE=false
    local RESULTS_DIR="$TEST_TMP_DIR"
    export OCTO_ALLOWED_PROVIDERS="$3"
    PATH="$STUB_NONE:/usr/bin:/bin"
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "agy" || "${2:-}" == "codex" ) ]]; then
            if [[ -x "$STUB_NONE/$2" ]]; then
                printf '%s\n' "$STUB_NONE/$2"
                return 0
            fi
            return 1
        fi
        builtin command "$@"
    }
    log() { printf '%s\n' "$2"; }
    fleet_dispatch_begin() { printf 'dispatch coding=%s\n' "$tangle_coding_agent"; }
    eval "$step2_setup"
)

test_case "Step 2 stops before dispatch when neither coding fallback is allowed"
if output=$(run_step2_setup '1. [CODING] Implement' 1 agy); then
    test_fail "unexpected dispatch: $output"
elif [[ "$output" == *"No permitted provider available for Tangle coding subtasks"* &&
        "$output" != *"dispatch coding="* ]]; then
    test_pass
else
    test_fail "missing coding routing error or unexpected dispatch: $output"
fi

test_case "Step 2 validates the reasoning route before dispatching the first coding subtask"
if output=$(run_step2_setup $'1. [CODING] Implement\n2. [REASONING] Analyze' 2 codex); then
    test_fail "unexpected dispatch: $output"
elif [[ "$output" == *"No permitted provider available for Tangle reasoning subtasks"* &&
        "$output" != *"dispatch coding="* ]]; then
    test_pass
else
    test_fail "missing reasoning routing error or unexpected dispatch: $output"
fi

test_case "Step 2 dispatches a coding-only plan when only the configured coding provider is eligible"
if output=$(run_step2_setup '1. [CODING] Implement' 1 codex) &&
    [[ "$output" == *"dispatch coding=codex"* ]]; then
    test_pass
else
    test_fail "coding-only dispatch failed: $output"
fi

test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
