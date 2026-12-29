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
        model-catalog-refresh \
        current-provider-model-defaults \
        model-metadata-parity
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
model-catalog-refresh)
# Compare shipped metadata with a dated, public provider response.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "November model catalog refresh"

source "$PROJECT_ROOT/scripts/lib/models.sh"
WORKSPACE_DIR="$TEST_TMP_DIR"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
source "$PROJECT_ROOT/scripts/lib/providers.sh"
snapshot="$PROJECT_ROOT/tests/fixtures/model-catalog-20261124.json"
jq -e '.sources.opencode.models | length == 4' "$snapshot" >/dev/null

while IFS=$'\t' read -r id context tools images reasoning input output; do
    model="opencode/$id"
    test_case "$model capabilities match the public OpenCode listing"
    expected="$context|$tools|$images|$reasoning"
    actual="$(get_model_catalog "$model" | cut -d'|' -f1-4)"
    if [[ "$actual" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected $expected, got $actual"
    fi

    test_case "$model uses the listed input and output tariff"
    price="$(get_model_pricing "$model" opencode)"
    if jq -en --arg price "$price" --argjson input "$input" --argjson output "$output" \
        '$price | split(":") | map(tonumber) | . == [$input, $output]' >/dev/null; then
        test_pass
    else
        test_fail "expected $input:$output, got $price"
    fi
done < <(jq -r '.sources.opencode.models[] | [
    .id, (.limit.context / 1000),
    (if .capabilities.tools.supported then "yes" else "no" end),
    (if any(.modalities.input[]; startswith("image/")) then "yes" else "no" end),
    (if .capabilities.reasoning.supported then "yes" else "no" end),
    .cost.text.input.price, .cost.text.output.price
] | @tsv' "$snapshot")

test_case "large OpenCode GPT-5.4 requests use the whole-request premium"
if [[ "$(get_model_pricing opencode/gpt-5.4 opencode 272000)" == "2.50:15.00" &&
      "$(get_model_pricing opencode/gpt-5.4 opencode 272001)" == "5.000000:22.500000" ]]; then
    test_pass
else
    test_fail "OpenCode GPT-5.4 did not apply the 272K request threshold"
fi

test_case "usage and costs reports apply the OpenCode GPT-5.4 premium"
mkdir -p "$TEST_TMP_DIR/report-usage" "$TEST_TMP_DIR/report-results"
printf '%s\n' '{"provider":"opencode","model":"opencode/gpt-5.4","tokens_in":300000,"tokens_out":1000}' \
    > "$TEST_TMP_DIR/report-usage/requests.jsonl"
report_ok=true
for view in usage costs; do
    report="$(bash "$PROJECT_ROOT/scripts/helpers/usage-report.sh" --view "$view" --format json \
        --usage-dir "$TEST_TMP_DIR/report-usage" --results-dir "$TEST_TMP_DIR/report-results")"
    if ! jq -e '.totals.est_cost_usd == 1.5225' >/dev/null <<<"$report"; then
        report_ok=false
    fi
done
if [[ "$report_ok" == true ]]; then
    test_pass
else
    test_fail "OpenCode report omitted its whole-request multiplier"
fi

OPENROUTER_ROUTING_OVERRIDE=""
PROVIDER_OPENROUTER_ROUTING_PREF=default
for task in coding review research design general; do
    test_case "OpenRouter $task selects the listed Sonnet successor"
    selected="$(get_openrouter_model "$task" 2)"
    if jq -e --arg id "$selected" '.sources.openrouter.models | any(.id == $id)' \
        "$snapshot" >/dev/null; then
        test_pass
    else
        test_fail "unlisted OpenRouter model: $selected"
    fi
done

test_case "OpenRouter successor retains routing suffixes and API pricing"
OPENROUTER_ROUTING_OVERRIDE=:nitro
PROVIDER_OPENROUTER_ROUTING_PREF=floor
if [[ "$(get_openrouter_model review 2)" == "anthropic/claude-sonnet-4.6:nitro" &&
      "$(get_model_pricing anthropic/claude-sonnet-4.6:nitro openrouter)" == "3.00:15.00" &&
      "$(OPENROUTER_ROUTING_OVERRIDE= get_openrouter_model research 2)" == "anthropic/claude-sonnet-4.6:floor" ]]; then
    test_pass
else
    test_fail "OpenRouter routing preference or pricing changed"
fi

test_case "routing suffixes preserve the gateway context override"
expected_context="$(jq -r '.sources.openrouter.models[0].context_length / 1000' "$snapshot")"
if [[ "$(get_model_capability anthropic/claude-sonnet-4.6:nitro context_k)" == "$expected_context" &&
      "$(get_model_capability anthropic/claude-sonnet-4.6:floor context_k)" == "$expected_context" ]]; then
    test_pass
else
    test_fail "gateway context was replaced by native-Claude metadata"
fi

test_case "retired OpenCode IDs are absent from the advertised catalog"
if ! octo_model_ids | grep -Eq '^opencode/(deepseek-v4-flash-free|glm-5\.1)$'; then
    test_pass
else
    test_fail "retired OpenCode models remain advertised"
fi

test_summary
;;

current-provider-model-defaults)
# Regression coverage for issue #800: provider-owned defaults and explicit pins.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Current provider model defaults (#800)"
export "TMPDIR=${TEST_TMP_DIR}/runtime"
export "USER=octo-issue800-$$"
export "CLAUDE_CODE_SESSION=issue800-$$"
mkdir -p "$TMPDIR"

log() { :; }
PLUGIN_DIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/utils.sh"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
source "$PROJECT_ROOT/scripts/lib/copilot.sh"

empty_home="$TEST_TMP_DIR/home"
mkdir -p "$empty_home"

test_case "Copilot delegates its unpinned model choice to CLI auto selection"
copilot_model="$(HOME="$empty_home" resolve_octopus_model copilot copilot "" "")"
if [[ "$copilot_model" == "auto" ]]; then
    test_pass
else
    test_fail "expected Copilot auto model selection, got: $copilot_model"
fi

test_case "Copilot dispatch forwards an explicit OCTOPUS_COPILOT_MODEL pin"
copilot_command="$(HOME="$empty_home" OCTOPUS_COPILOT_MODEL="gpt-5.4" get_agent_command copilot probe researcher)"
if [[ "$copilot_command" == *"OCTOPUS_COPILOT_MODEL=gpt-5.4"* ]] &&
   [[ "$copilot_command" == *"copilot-exec.sh"* ]]; then
    test_pass
else
    test_fail "Copilot model pin did not reach its shim: $copilot_command"
fi

test_case "Copilot shim passes its resolved model to the CLI"
fake_bin="$TEST_TMP_DIR/bin"
capture="$TEST_TMP_DIR/copilot-argv"
mkdir -p "$fake_bin"
cat > "$fake_bin/copilot" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$OCTOPUS_TEST_CAPTURE"
EOF
chmod +x "$fake_bin/copilot"
printf 'fixture prompt' | PATH="$fake_bin:/usr/bin:/bin" \
    OCTOPUS_TEST_CAPTURE="$capture" \
    OCTOPUS_COPILOT_MODEL="gpt-5.4" \
    "$PROJECT_ROOT/scripts/helpers/copilot-exec.sh"
if grep -Fxq -- '--model' "$capture" && grep -Fxq -- 'gpt-5.4' "$capture" &&
   grep -Fxq -- '-s' "$capture"; then
    test_pass
else
    test_fail "Copilot shim omitted the model argument: $(tr '\n' ' ' < "$capture")"
fi

test_case "Copilot shim can deny every model tool for untrusted review diffs"
printf 'fixture review prompt' | PATH="$fake_bin:/usr/bin:/bin" \
    OCTOPUS_TEST_CAPTURE="$capture" \
    OCTOPUS_COPILOT_MODEL="auto" \
    OCTOPUS_COPILOT_TOOL_POLICY="none" \
    "$PROJECT_ROOT/scripts/helpers/copilot-exec.sh"
if grep -Fxq -- '--deny-tool=shell,write,read,url,memory' "$capture" &&
   grep -Fxq -- '--available-tools=' "$capture" &&
   grep -Fxq -- '--no-ask-user' "$capture" &&
   grep -Fxq -- '--disable-builtin-mcps' "$capture"; then
    test_pass
else
    test_fail "Copilot no-tools review policy was not forwarded: $(tr '\n' ' ' < "$capture")"
fi

test_case "Copilot availability fails closed when required CLI flags are absent"
mkdir -p "$empty_home/.copilot"
printf '{}\n' > "$empty_home/.copilot/config.json"
cat > "$fake_bin/copilot" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--help" ]]; then
    printf '%s\n' "${OCTOPUS_TEST_COPILOT_HELP:-}"
    exit 0
fi
exit 0
EOF
chmod +x "$fake_bin/copilot"
required_help='--prompt --model --silent --no-ask-user --disable-builtin-mcps'
if PATH="$fake_bin:/usr/bin:/bin" HOME="$empty_home" OCTOPUS_TEST_COPILOT_HELP='--prompt --no-ask-user' copilot_is_available; then
    test_fail "an outdated Copilot CLI missing --model was admitted"
elif PATH="$fake_bin:/usr/bin:/bin" HOME="$empty_home" \
    OCTOPUS_TEST_COPILOT_HELP='--prompt-file --model-file --silent-mode --no-ask-user-help --disable-builtin-mcps-config' \
    copilot_is_available; then
    test_fail "suffixed Copilot option names were mistaken for required exact flags"
elif PATH="$fake_bin:/usr/bin:/bin" HOME="$empty_home" OCTOPUS_TEST_COPILOT_HELP="$required_help" copilot_is_available; then
    test_pass
else
    test_fail "a Copilot CLI with every required capability was rejected"
fi

test_case "Ollama selects an already-installed local model instead of a stale pin"
ollama_model="$({
    curl() { printf '%s\n' '{"models":[{"name":"qwen3-coder:30b"},{"name":"local-second:latest"}]}'; }
    HOME="$empty_home" resolve_octopus_model ollama ollama installed ""
})"
if [[ "$ollama_model" == "qwen3-coder:30b" ]]; then
    test_pass
else
    test_fail "expected first installed Ollama model, got: $ollama_model"
fi

test_case "Ollama fails closed when no local model is installed"
if {
    curl() { printf '%s\n' '{"models":[]}'; }
    HOME="$empty_home" resolve_octopus_model ollama ollama empty ""
} >/dev/null 2>&1; then
    test_fail "Ollama guessed or pulled a model despite an empty local inventory"
else
    test_pass
fi

test_case "Ollama sed fallback selects the first model when jq and python3 are unavailable"
fallback_model="$({
    command() {
        if [[ "${1:-}" == "-v" && ( "${2:-}" == "jq" || "${2:-}" == "python3" ) ]]; then
            return 1
        fi
        builtin command "$@"
    }
    curl() { printf '%s\n' '{"models":[{"name":"first-local:latest"},{"name":"second-local:latest"}]}'; }
    ollama_default_model
})"
if [[ "$fallback_model" == "first-local:latest" ]]; then
    test_pass
else
    test_fail "sed fallback did not select the first installed model: $fallback_model"
fi

test_case "OpenRouter DeepSeek uses the current V4 Pro route"
deepseek_model="$(HOME="$empty_home" resolve_octopus_model openrouter openrouter-deepseek "" "")"
deepseek_command="$(HOME="$empty_home" get_agent_command openrouter-deepseek probe researcher)"
if [[ "$deepseek_model" == "deepseek/deepseek-v4-pro" ]] && is_known_model "$deepseek_model" &&
   [[ "$deepseek_command" == *"deepseek/deepseek-v4-pro"* ]]; then
    test_pass
else
    test_fail "expected cataloged current DeepSeek V4 Pro, got model=$deepseek_model command=$deepseek_command"
fi

test_case "Copilot auto selector has provider metadata"
if [[ "$(get_model_capability auto provider)" == "copilot" ]]; then
    test_pass
else
    test_fail "Copilot auto selector is missing from the model catalog"
fi

test_case "Generic OpenAI-compatible routing requires an explicit model"
if HOME="$empty_home" env -u OPENAI_COMPAT_MODEL \
    bash -c 'source "$1/scripts/lib/utils.sh"; log(){ :; }; source "$1/scripts/lib/model-resolver.sh"; resolve_octopus_model openai-compatible-agent openai-compatible-agent "" ""' _ "$PROJECT_ROOT" \
    >/dev/null 2>&1; then
    test_fail "generic OpenAI-compatible routing silently guessed a model"
else
    test_pass
fi

test_case "Routing guide and CLI help name the models Octopus uses by default"
model_label() {
    awk -F- '{
        if ($1 == "gpt") printf "GPT-%s %s%s\n", $2, toupper(substr($3, 1, 1)), substr($3, 2)
        else printf "%s%s %s%s\n", toupper(substr($2, 1, 1)), substr($2, 2), $3, (NF > 3 ? "." $4 : "")
    }' <<< "$1"
}
roster="$(awk '/^## /{p = ($0 == "## Default roster")} p' "$PROJECT_ROOT/skills/blocks/frontier-model-routing.md" | tr '\n' ' ')"
full_help="$(sed -n '/^usage_full() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/usage-help.sh")"
completion="$(sed -n '/^generate_zsh_completion() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/usage-help.sh")"
stale=""
for seat in codex:premium codex:balanced codex:mechanical claude:premium claude:balanced claude:mechanical; do
    label="$(model_label "$(OCTOPUS_OPUS_MODEL="" OCTOPUS_PROVIDERS_CONFIG="" HOME="$empty_home" SUPPORTS_CLAUDE_5_6=true _octo_eval_model_for_class "${seat%%:*}" "${seat#*:}")")"
    [[ "$roster" == *"$label"* ]] || stale="$stale guide:$label"
    [[ "$seat" == codex:* ]] || continue
    [[ "$full_help" == *"$label"* ]] || stale="$stale help:$label"
    [[ "$completion" == *"$label"* ]] || stale="$stale completion:$label"
done
if [[ -n "$roster" && -z "$stale" ]]; then
    test_pass
else
    test_fail "update skills/blocks/frontier-model-routing.md or usage-help.sh; missing:$stale"
fi

test_summary
;;

model-metadata-parity)
# Regression coverage for issue #801: one catalog and one pricing source.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Model metadata parity (#801)"

source "$PROJECT_ROOT/scripts/lib/models.sh"

test_case "model-config renders every ID from the canonical model catalog"
catalog_output="$(env "HOME=${TEST_TMP_DIR}" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" models 2>/dev/null)"
catalog_ids="$(awk '$2 ~ /^[0-9]+K$/ { print $1 }' <<< "$catalog_output")"
missing=""
while IFS= read -r model; do
    [[ -n "$model" ]] || continue
    grep -F -x -c -- "$model" <<< "$catalog_ids" >/dev/null || missing="$missing $model"
done < <(octo_model_ids)
if [[ -z "$missing" ]] && ! grep -q 'Inline catalog' "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"; then
    test_pass
else
    test_fail "model-config diverges from canonical model IDs:$missing"
fi

test_case "one checked-in pricing table drives Bash and Python reports"
pricing_file="$PROJECT_ROOT/config/model-pricing.tsv"
if [[ -f "$pricing_file" ]] &&
   grep -Fq 'config/model-pricing.tsv' "$PROJECT_ROOT/scripts/lib/cost.sh" &&
   grep -Fq 'config/model-pricing.tsv' "$PROJECT_ROOT/scripts/helpers/usage-report.sh" &&
   ! grep -q '"grok":[[:space:]]*(' "$PROJECT_ROOT/scripts/helpers/usage-report.sh" &&
   ! grep -q '"gpt-5\.6-sol":[[:space:]]*(' "$PROJECT_ROOT/scripts/helpers/usage-report.sh"; then
    test_pass
else
    test_fail "cost.sh and usage-report.sh do not share config/model-pricing.tsv"
fi

test_case "every canonical model has exactly one pricing row"
missing=""
while IFS= read -r model; do
    [[ -n "$model" ]] || continue
    count="$(awk -F '\t' -v id="$model" '$1 == "model" && $2 == id { n++ } END { print n + 0 }' "$pricing_file")"
    [[ "$count" -eq 1 ]] || missing="$missing $model($count)"
done < <(octo_model_ids)
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "canonical models with missing/duplicate pricing rows:$missing"
fi

test_case "subscription Cursor Grok and metered standalone Grok stay distinct"
export "WORKSPACE_DIR=${TEST_TMP_DIR}"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
cursor_price="$(get_model_pricing cursor-grok-4.6-high cursor-agent)"
standalone_price="$(get_model_pricing cursor-grok-4.6-high grok)"
if [[ "$cursor_price" == "0.00:0.00" && "$standalone_price" == "3.00:15.00" ]]; then
    test_pass
else
    test_fail "provider-aware Grok pricing drifted: cursor=$cursor_price standalone=$standalone_price"
fi

test_case "Copilot subscription overrides explicit model API pricing"
if [[ "$(get_model_pricing gpt-5.4 copilot)" == "0.00:0.00" ]]; then
    test_pass
else
    test_fail "Copilot model pin was priced as direct API usage"
fi

test_case "current OpenRouter DeepSeek estimates come from the shared table"
if [[ "$(get_model_pricing deepseek/deepseek-v4-pro openrouter)" == "0.888188:1.5082" &&
      "$(get_model_pricing deepseek/deepseek-r1-0528 openrouter)" == "0.50:2.15" ]]; then
    test_pass
else
    test_fail "DeepSeek OpenRouter pricing is missing or stale"
fi

test_case "current Sol, Terra, Luna, and Claude models retain capabilities and prices"
if [[ "$(get_model_catalog gpt-6.1-sol)" == "1050|yes|yes|yes|codex|standard|active" &&
      "$(get_model_catalog gpt-6.1-terra)" == "1050|yes|yes|yes|codex|standard|active" &&
      "$(get_model_catalog claude-fable-5-2)" == "1000|yes|yes|yes|claude|premium|active" &&
      "$(get_model_catalog gpt-6-sol)" == "1050|yes|yes|yes|codex|standard|active" &&
      "$(get_model_catalog gpt-6-luna)" == "1050|yes|yes|yes|codex|budget|active" &&
      "$(get_model_catalog claude-sonnet-5-5)" == "1000|yes|yes|yes|claude|standard|active" &&
      "$(get_model_pricing openai/gpt-6.1-sol:nitro)" == "2.00:10.00" &&
      "$(get_model_pricing openai/gpt-6.1-terra:nitro)" == "1.00:5.00" &&
      "$(get_model_pricing anthropic/claude-fable-5-2)" == "8.00:40.00" &&
      "$(get_model_pricing gpt-6-sol)" == "2.00:10.00" &&
      "$(get_model_pricing gpt-6-luna)" == "0.10:0.50" &&
      "$(get_model_pricing claude-sonnet-5-5)" == "2.00:10.00" ]]; then
    test_pass
else
    test_fail "current model metadata or namespaced pricing is missing"
fi

test_case "Claude 5.6 models are the defaults only where the CLI supports them"
if (
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/metrics-tracker.sh" >/dev/null
    unset OCTOPUS_OPUS_MODEL OCTOPUS_PROVIDERS_CONFIG
    export HOME="$TEST_TMP_DIR/no-config"
    export SUPPORTS_OPUS_5_5=true SUPPORTS_SONNET_5_5=true
    [[ "$(get_model_catalog claude-opus-5-6)" == "1000|yes|yes|yes|claude|premium|active" &&
       "$(get_model_catalog claude-sonnet-5-6)" == "1000|yes|yes|yes|claude|standard|active" &&
       "$(get_model_pricing anthropic/claude-opus-5-6)" == "4.00:20.00" &&
       "$(get_model_pricing claude-sonnet-5-6)" == "2.00:10.00" &&
       "$(get_model_cost claude-opus-5-6):$(get_model_cost claude-sonnet-5-6)" == "4.00:2.00" &&
       "$(opus_default_model):$(sonnet_default_model)" == "claude-opus-5-5:claude-sonnet-5-5" &&
       "$(SUPPORTS_CLAUDE_5_6=true opus_default_model):$(SUPPORTS_CLAUDE_5_6=true sonnet_default_model)" == "claude-opus-5-6:claude-sonnet-5-6" &&
       "$(OCTOPUS_OPUS_MODEL=claude-opus-5-6 opus_default_model)" == "claude-opus-5-6" ]] &&
    validate_model_name_for_provider anthropic-api claude-opus-5-6 &&
    validate_model_name_for_provider anthropic-api claude-sonnet-5-6 &&
    [[ "$(octo_model_ids | grep -Ec '^claude-(opus|sonnet)-5-6$')" == 2 ]]
); then
    test_pass
else
    test_fail "Claude 5.6 metadata, pinning, or version-gated defaults are wrong"
fi

test_case "cached input uses each model's published rate and keeps provider fallbacks"
if [[ "$(octo_get_cache_tariff claude-opus-5-6 claude)" == "0.05:1.25:1.00" &&
      "$(octo_get_cache_tariff claude-fable-5-2 claude)" == "0.025:1.25:1.00" &&
      "$(octo_get_cache_tariff gpt-6.2-sol codex)" == "0.05:1.25:1.00" &&
      "$(octo_get_cache_tariff gpt-6-luna codex)" == "0.10:1.25:1.00" &&
      "$(octo_get_cache_tariff gpt-5.6 codex)" == "$(octo_get_cache_tariff gpt-5.6-sol codex)" &&
      "$(octo_get_cache_tariff gpt-5.6 codex)" == "0.10:1.25:1.00" &&
      "$(octo_get_cache_tariff gpt-5.5 codex)" == "0.10:1.00:1.00" &&
      "$(octo_get_cache_tariff claude-opus-5 claude)" == "0.10:1.25:1.00" &&
      "$(octo_get_cache_tariff gpt-unlisted codex)" == "0.50:1.00:1.00" ]]; then
    test_pass
else
    test_fail "cached-input tariff is missing or replaced a provider fallback"
fi

test_case "OpenAI long-context pricing changes only above 272000 input tokens"
if PRICING_FILE="$pricing_file" python3 -I - <<'PY'
import os, subprocess
root = os.path.dirname(os.path.dirname(os.environ["PRICING_FILE"]))
for model, input_rate, output_rate in [
    ("gpt-6.1-terra", 1, 5), ("gpt-6.1-sol", 2, 10),
    ("gpt-6-sol", 2, 10), ("gpt-6-luna", .1, .5),
    ("gpt-5.6", 5, 30), ("gpt-5.6-sol", 5, 30),
    ("gpt-5.6-terra", 2, 12), ("gpt-5.6-luna", .2, 1.2),
    ("gpt-5.5", 5, 30), ("gpt-5.4", 2.5, 15),
    ("gpt-5.4-pro", 30, 180),
]:
    for input_tokens in (271999, 272000, 272001):
        # Exercise the billing function, including canonical namespace handling.
        command = 'source "$1/scripts/lib/models.sh"; source "$1/scripts/lib/cost.sh"; is_api_based_provider() { return 0; }; estimate_tokens() { printf "%s" "$test_input_tokens"; }; test_input_tokens="$3"; estimate_agent_call_cost codex-api "$2" ignored'
        actual = float(subprocess.check_output(["bash", "-c", command, "test", root, "openai/" + model + ":floor", str(input_tokens)], text=True))
        in_multiplier, out_multiplier = (2, 1.5) if input_tokens > 272000 else (1, 1)
        expected = (input_tokens * input_rate * in_multiplier + input_tokens * 2 * output_rate * out_multiplier) / 1e6
        assert abs(actual - expected) < .000001, (model, input_tokens, actual, expected)
PY
then
    test_pass
else
    test_fail "OpenAI pricing lost the threshold or whole-request multiplier"
fi

test_case "retired Codex Spark leaves the picker but keeps its metadata and price"
if [[ "$(get_model_catalog gpt-5.3-codex-spark)" == "128|yes|no|no|codex|standard|legacy" ]] &&
   ! grep -Fqx 'gpt-5.3-codex-spark' < <(octo_model_ids) &&
   grep -Eq $'^model\tgpt-5\\.3-codex-spark\t1\\.75\t14\\.00\t' "$PROJECT_ROOT/config/model-pricing.tsv"; then
    test_pass
else
    test_fail "Codex Spark is still offered or its historical metadata was lost"
fi

test_case "no shipped default names retired Codex Spark"
if ! grep -Fq 'gpt-5.3-codex-spark' "$PROJECT_ROOT/agents/config.yaml" "$PROJECT_ROOT/scripts/lib/council.sh"; then
    test_pass
else
    test_fail "a shipped default still names Codex Spark"
fi

test_case "Haiku 5.5 can be saved as a budget pin"
pin_home="$TEST_TMP_DIR/haiku-pin-home"
if env "HOME=$pin_home" OCTO_ALLOWED_PROVIDERS=claude bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude.budget claude-haiku-5-5 >/dev/null 2>&1 &&
   [[ "$(jq -r '.providers.claude.budget' "$pin_home/.claude-octopus/config/providers.json")" == "claude-haiku-5-5" ]] &&
   [[ "$(env "HOME=$pin_home" "OCTOPUS_PROVIDERS_CONFIG=$pin_home/.claude-octopus/config/providers.json" OCTOPUS_COST_MODE=budget OCTOPUS_CLAUDE_MODEL= CLAUDE_MODEL= OCTOPUS_ROUTING_POLICY=off bash -c 'source "$1/scripts/lib/model-resolver.sh"; resolve_octopus_model claude claude' _ "$PROJECT_ROOT")" == "claude-haiku-5-5" ]] &&
   [[ "$(get_model_catalog claude-haiku-5-5)" == "1000|yes|yes|yes|claude|budget|active" ]] &&
   grep -Fqx 'claude-haiku-5-5' < <(octo_model_ids); then
    test_pass
else
    test_fail "Haiku 5.5 pin admission failed or the existing budget default changed"
fi

test_case "saving a Haiku budget pin preserves the selected standard cost mode"
if [[ "$(jq -r '.cost_mode' "$pin_home/.claude-octopus/config/providers.json")" == standard ]] &&
   env "HOME=$pin_home" "OCTOPUS_PROVIDERS_CONFIG=$pin_home/.claude-octopus/config/providers.json" \
       OCTOPUS_COST_MODE= OCTOPUS_CLAUDE_MODEL= CLAUDE_MODEL= OCTOPUS_ROUTING_POLICY=off \
       bash -euo pipefail -c '
           source "$1/scripts/lib/model-resolver.sh"
           expected=$(sonnet_default_model)
           [[ "$(resolve_octopus_model claude claude)" == "$expected" ]]
       ' _ "$PROJECT_ROOT"; then
    test_pass
else
    test_fail "saving a budget pin changed standard routing without a cost-mode selection"
fi

test_case "an unpinned configuration still resolves the Haiku 4.5 budget default"
default_home="$TEST_TMP_DIR/haiku-default-home"
if env "HOME=$default_home" OCTO_ALLOWED_PROVIDERS=claude bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" cost-mode budget >/dev/null 2>&1 &&
   [[ "$(env "HOME=$default_home" "OCTOPUS_PROVIDERS_CONFIG=$default_home/.claude-octopus/config/providers.json" OCTOPUS_COST_MODE=budget OCTOPUS_CLAUDE_MODEL= CLAUDE_MODEL= OCTOPUS_ROUTING_POLICY=off bash -c 'source "$1/scripts/lib/model-resolver.sh"; resolve_octopus_model claude claude' _ "$PROJECT_ROOT")" == "claude-haiku-4.5" ]]; then
    test_pass
else
    test_fail "the effective unpinned budget default changed"
fi

test_case "a saved Haiku 5.5 budget pin preserves explicit session model choices"
if env "HOME=$pin_home" "OCTOPUS_PROVIDERS_CONFIG=$pin_home/.claude-octopus/config/providers.json" \
    OCTOPUS_COST_MODE=budget OCTOPUS_CLAUDE_MODEL= CLAUDE_MODEL= OCTOPUS_ROUTING_POLICY=off \
    bash -euo pipefail -c '
        source "$1/scripts/lib/model-resolver.sh"
        [[ "$(resolve_octopus_model claude claude)" == claude-haiku-5-5 ]]
        OCTOPUS_CLAUDE_MODEL=claude-opus-5-5
        [[ "$(resolve_octopus_model claude claude)" == claude-opus-5-5 ]]
        unset OCTOPUS_CLAUDE_MODEL
        CLAUDE_MODEL=claude-sonnet-5-5
        [[ "$(resolve_octopus_model claude claude)" == claude-sonnet-5-5 ]]
        unset CLAUDE_MODEL
        [[ "$(resolve_octopus_model claude claude)" == claude-haiku-5-5 ]]
    ' _ "$PROJECT_ROOT"; then
    test_pass
else
    test_fail "a saved budget pin displaced an explicit model or failed to resume afterward"
fi

test_case "Haiku 5.5 budget dispatch composes with tier effort and explicit overrides"
tier_config="$TEST_TMP_DIR/haiku-tier.json"
jq '.cost_mode = "budget" | .tiers.budget.claude = {capability:"budget",reasoning:"low"} |
    .providers.claude.reasoning_effort = "high"' \
    "$pin_home/.claude-octopus/config/providers.json" > "$tier_config"
if env "HOME=$pin_home" "PLUGIN_DIR=$PROJECT_ROOT" "OCTOPUS_PROVIDERS_CONFIG=$tier_config" \
    OCTOPUS_MODEL_READ_ONLY=true OCTOPUS_SKIP_PROVIDER_PROBES=1 OCTOPUS_DISPATCH_PREVIEW=true \
    OCTOPUS_COST_MODE= OCTOPUS_CLAUDE_MODEL= CLAUDE_MODEL= OCTOPUS_CLAUDE_REASONING= \
    OCTOPUS_ROUTING_POLICY=off SUPPORTS_EFFORT_COMMAND=true SUPPORTS_EFFORT_CLI_FLAG=true \
    bash -euo pipefail -c '
        log() { :; }
        _BARE_OPT=""
        source "$1/scripts/lib/model-resolver.sh"
        source "$1/scripts/lib/dispatch.sh"
        command_line=$(get_agent_command claude develop implementer)
        [[ "$command_line" == *"--model claude-haiku-5-5"* && "$command_line" == *"--effort low"* ]]
        command_line=$(OCTOPUS_CLAUDE_REASONING=medium get_agent_command claude develop implementer)
        [[ "$command_line" == *"--model claude-haiku-5-5"* && "$command_line" == *"--effort medium"* ]]
        command_line=$(OCTOPUS_CLAUDE_MODEL=claude-sonnet-5 get_agent_command claude develop implementer)
        [[ "$command_line" == *"--model claude-sonnet-5"* && "$command_line" == *"--effort high"* ]]
    ' _ "$PROJECT_ROOT"; then
    test_pass
else
    test_fail "saved budget dispatch lost its model, tier effort or explicit override precedence"
fi

test_case "Haiku 5.5 billing applies the whole-request tariff strictly above 100K"
if PRICING_FILE="$pricing_file" python3 -I - <<'PY'
import os, subprocess
root = os.path.dirname(os.path.dirname(os.environ["PRICING_FILE"]))
for model in ("claude-haiku-5-5", "anthropic/claude-haiku-5-5"):
    for input_tokens in (99999, 100000, 100001):
        command = 'source "$1/scripts/lib/models.sh"; source "$1/scripts/lib/cost.sh"; is_api_based_provider() { return 0; }; estimate_tokens() { printf "%s" "$test_input_tokens"; }; test_input_tokens="$3"; estimate_agent_call_cost claude-sdk "$2" ignored'
        actual = float(subprocess.check_output(["bash", "-c", command, "test", root, model, str(input_tokens)], text=True))
        multiplier = 5 if input_tokens > 100000 else 1
        expected = input_tokens * (.1 + 2 * .5) * multiplier / 1e6
        assert abs(actual - expected) < .000001, (model, input_tokens, actual, expected)
PY
then
    test_pass
else
    test_fail "Haiku 5.5 pricing lost the strict threshold or whole-request multiplier"
fi

test_case "standalone metrics retain the session writer and complete request pricing"
if PROJECT_ROOT="$PROJECT_ROOT" python3 -I - <<'PY'
import json, os, pathlib, subprocess, tempfile
root = os.environ["PROJECT_ROOT"]
command = '''set -euo pipefail
source "$1/scripts/metrics-tracker.sh"
init_metrics_tracking
printf '%s|%s\\n' "$(date +%s)" "$3" > "$METRICS_BASE/.agent-start-pricing"
if [[ "$5" == child ]]; then
    bash -euo pipefail -c 'record_agent_complete pricing "$2" "$1" "" pricing "$(( $3 + 100000 ))" 0 1 "$3" 100000' test "$2" "$4" "$3"
else
    record_agent_complete pricing "$4" "$2" '' pricing "$(( $3 + 100000 ))" 0 1 "$3" 100000
fi
'''
for model in ("claude-haiku-5-5", "anthropic/claude-haiku-5-5"):
    for provider in ("claude-sdk", "copilot"):
        for count, execution in ((n, mode) for n in (99999, 100000, 100001) for mode in ("direct", "child")):
            with tempfile.TemporaryDirectory() as workspace:
                env = dict(os.environ, METRICS_BASE=workspace)
                env.pop("WORKSPACE_DIR", None)
                subprocess.run(["bash", "-c", command, "test", root, model, str(count), provider, execution], env=env, check=True)
                report = json.loads((pathlib.Path(workspace) / "metrics-session.json").read_text())
                expected = round((count * .1 + 100000 * .5) * (5 if count > 100000 else 1) / 1e6, 4)
                if provider == "copilot":
                    expected = 0
                assert report["totals"]["agent_calls"] == 1, report
                assert report["phases"][0]["metrics_source"] == "native", report
                assert abs(report["totals"]["estimated_cost_usd"] - expected) < .000001, (model, provider, count, report, expected)
                assert not (pathlib.Path(workspace) / "usage-session.json").exists()
PY
then
    test_pass
else
    test_fail "standalone metrics lost request pricing or replaced the metrics-session writer"
fi

test_case "standalone batch metrics tolerate unset native capability flags"
if PROJECT_ROOT="$PROJECT_ROOT" python3 -I - <<'PYTEST'
import json, os, pathlib, subprocess, tempfile
with tempfile.TemporaryDirectory() as workspace:
    env = dict(os.environ, METRICS_BASE=workspace, RESULTS_DIR=workspace)
    for flag in ("WORKSPACE_DIR", "SUPPORTS_NATIVE_TASK_METRICS", "SUPPORTS_OTEL_SPEED"):
        env.pop(flag, None)
    command = '''set -euo pipefail
source "$1/scripts/metrics-tracker.sh"
init_metrics_tracking
printf '%s|100\\n' "$(date +%s)" > "$METRICS_BASE/.agent-start-batch"
printf 'task-1:batch:claude-sdk:claude-haiku-5-5\\n' > "$METRICS_BASE/.metrics-map"
printf '<usage>\\ntotal_tokens: 200\\ninput_tokens: 100\\noutput_tokens: 100\\n</usage>\\n' > "$RESULTS_DIR/probe-task-1.md"
record_agents_batch_complete probe task
SUPPORTS_NATIVE_TASK_METRICS=true
parse_task_metrics "$(cat "$RESULTS_DIR/probe-task-1.md")"
[[ "$_PARSED_TOKENS" == 200 && -z "$_PARSED_SPEED" ]]
'''
    subprocess.run(["bash", "-c", command, "test", os.environ["PROJECT_ROOT"]], env=env, check=True)
    report = json.loads((pathlib.Path(workspace) / "metrics-session.json").read_text())
    assert report["totals"]["agent_calls"] == 1, report
    assert report["phases"][0]["metrics_source"] == "estimated", report
PYTEST
then
    test_pass
else
    test_fail "standalone native metrics parsing requires initialized capability flags"
fi

test_case "standalone metrics use the Haiku 5.5 base input rate"
source "$PROJECT_ROOT/scripts/metrics-tracker.sh"
if [[ "$(get_model_cost claude-haiku-5-5)" == "0.10" ]]; then
    test_pass
else
    test_fail "Haiku 5.5 standalone input estimate is missing"
fi

test_case "routing suffix normalization preserves custom model identities"
if [[ "$(octo_model_canonical_id floor)" == "floor" &&
      "$(octo_model_canonical_id :nitro)" == ":nitro" &&
      "$(octo_model_canonical_id vendor/custom:nitro)" == "vendor/custom:nitro" &&
      "$(octo_model_canonical_id openai/gpt-6.1-sol:custom)" == "openai/gpt-6.1-sol:custom" &&
      "$(get_model_policy openai/gpt-6-astra:nitro)" == "explicit|no|0|1|limited" ]]; then
    test_pass
else
    test_fail "routing suffix normalization rewrote a custom ID or bypassed frontier policy"
fi

test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
