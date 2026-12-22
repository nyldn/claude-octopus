#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Cost pricing
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Focused token-component pricing behavior.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "usage component pricing"

WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
# shellcheck disable=SC2034
DRY_RUN=false
# shellcheck disable=SC2034
SUPPORTS_ACCOUNT_ENV_VARS=false
log() { :; }
is_api_based_provider() { return 0; }
init_usage_tracking
: > "${USAGE_FILE}.log"

test_case "actual uncached usage replaces the reservation price"
call_id="$(record_agent_start codex-api gpt-6-astra x pricing)"
record_agent_call codex-api gpt-6-astra x pricing reviewer 0 "$call_id"
record_agent_complete "$call_id" codex-api gpt-6-astra "" pricing 300 0 1 100 200
report="$(generate_usage_json)"
if [[ "$(jq -r '.calls[0].cost_usd' <<<"$report")" == "0.011" ]]; then
  test_pass
else
  test_fail "actual component price did not replace the reservation"
fi

test_case "known cache tariff prices cached input tokens at the model's published rate"
cached_id="$(record_agent_start codex-api gpt-5.6-sol x pricing)"
record_agent_call codex-api gpt-5.6-sol x pricing reviewer 0 "$cached_id"
record_agent_complete "$cached_id" codex-api gpt-5.6-sol "" pricing 30 0 1 10 10 10 0 0
report="$(generate_usage_json)"
if jq -e --arg id "$cached_id" '.calls[] | select(.call_id == $id) | .cost_usd == 0.000355 and .cost_status == "actual"' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "known cached-token tariff was not computed accurately: $report"
fi

test_case "unknown cache tariff is never silently billed as uncached input"
unknown_cached_id="$(record_agent_start mystery-api mystery-model x pricing)"
record_agent_call mystery-api mystery-model x pricing reviewer 0 "$unknown_cached_id"
record_agent_complete "$unknown_cached_id" mystery-api mystery-model "" pricing 30 0 1 10 10 10 0 0
report="$(generate_usage_json)"
if jq -e --arg id "$unknown_cached_id" '.calls[] | select(.call_id == $id) | .cost_usd == null and .cost_status == "unknown-cache-tariff"' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "unknown cached-token tariff was fabricated: $report"
fi

test_case "shut-down o3-pro pins keep their tariff and context but are never automatic"
if (
    for model in o3-pro openai/o3-pro codex:o3-pro; do
        [[ "$(get_model_pricing "$model" codex-api)" == "20.00:80.00" &&
           "$(get_model_capability "$model" context_k)" == 200 ]] || exit 1
        ! octo_model_automatic_target_allowed "$model" codex || exit 1
    done
    ! grep -Fxq o3-pro < <(octo_model_ids)
); then
    test_pass
else
    test_fail "a saved o3-pro pin lost its metadata, became automatic, or was listed"
fi

test_case "shut-down OpenAI and retired Claude fast models stay priced but leave the picker and automatic routes"
if (
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
    for model in o3 o3-pro o3-mini gpt-5.2-codex gpt-5.1-codex-max; do
        [[ "$(get_model_capability "$model" status)" == legacy ]] || exit 1
        [[ "$(get_model_policy "$model")" == "explicit|no|0|0|general" ]] || exit 1
        ! octo_model_auto_eligible "$model" || exit 1
        ! octo_model_automatic_target_allowed "$model" codex || exit 1
        ! octo_model_automatic_target_allowed "codex:$model" codex || exit 1
        get_model_pricing "$model" codex-api >/dev/null || exit 1
        ! grep -Fxq "$model" < <(octo_model_ids) || exit 1
    done
    for model in claude-opus-4.6-fast claude-opus-4.8-fast; do
        [[ "$(get_model_capability "$model" status)" == legacy ]] || exit 1
        [[ "$(get_model_policy "$model")" == "explicit|no|0|0|general" ]] || exit 1
        ! octo_model_auto_eligible "$model" || exit 1
        ! octo_model_automatic_target_allowed "$model" claude || exit 1
        ! octo_model_automatic_target_allowed "claude:$model" claude || exit 1
        ! grep -Fxq "$model" < <(octo_model_ids) || exit 1
    done
    [[ "$(get_model_pricing claude-opus-4.6-fast claude)" == "30.00:150.00" ]] || exit 1
    [[ "$(get_model_pricing claude-opus-4.8-fast claude)" == "10.00:50.00" ]] || exit 1
    # Symbolic capability routes remain allowed after known-model policy check.
    octo_model_automatic_target_allowed codex:fast codex || exit 1
    octo_model_automatic_target_allowed codex:reasoning codex || exit 1
    octo_model_automatic_target_allowed claude:opus claude || exit 1
); then
    test_pass
else
    test_fail "a retired model is still listed, automatic, active, or lost its cost row"
fi

test_case "explicit GPT-6.2 estimates apply the standard and whole-request long-context rates"
if [[ "$(get_model_pricing gpt-6.2-sol codex-api 272000)" == "2.00:10.00" &&
      "$(get_model_pricing gpt-6.2-sol codex-api 272001)" == "4.000000:15.000000" &&
      "$(get_model_pricing gpt-6.2-astra codex-api 272000)" == "8.00:40.00" &&
      "$(get_model_pricing gpt-6.2-astra codex-api 272001)" == "16.000000:60.000000" ]]; then
  test_pass
else
  test_fail "GPT-6.2 request estimates did not use the published threshold and tariffs"
fi

test_case "explicit GPT-6.3 Astra estimates apply the standard and whole-request long-context rates"
if [[ "$(get_model_pricing gpt-6.3-astra codex-api 272000)" == "8.00:40.00" &&
      "$(get_model_pricing gpt-6.3-astra codex-api 272001)" == "16.000000:60.000000" ]]; then
  test_pass
else
  test_fail "GPT-6.3 Astra request estimates did not use the published threshold and tariffs"
fi

test_case "OpenRouter GLM-5 and Kimi K2.5 list prices match the 2026-12-14 listing"
if [[ "$(get_model_pricing z-ai/glm-5 openrouter)" == "0.60:1.92" &&
      "$(get_model_capability z-ai/glm-5 context_k)" == 204 &&
      "$(get_model_pricing moonshotai/kimi-k2.5 openrouter)" == "0.60:3.00" ]]; then
  test_pass
else
  test_fail "OpenRouter GLM-5 or Kimi K2.5 pricing drifted"
fi

test_case "Claude 4.6 native metadata has a 1M context and Sonnet 4.6 reasoning"
if [[ "$(get_model_catalog claude-opus-4.6)" == "1000|yes|yes|yes|claude|premium|legacy" &&
      "$(get_model_catalog claude-sonnet-4.6)" == "1000|yes|yes|yes|claude|standard|active" ]]; then
  test_pass
else
  test_fail "Claude 4.6 native metadata is stale"
fi

test_case "GPT-5.4 and GPT-5.5 flagship metadata matches OpenAI API context and reasoning"
if (
    for model in gpt-5.4 gpt-5.4-pro gpt-5.5 gpt-5.5-pro; do
        [[ "$(get_model_capability "$model" context_k)" == 1050 ]] &&
        [[ "$(get_model_capability "$model" reasoning)" == yes ]] || exit 1
    done
); then
    test_pass
else
    test_fail "a flagship model has a stale context or reasoning flag"
fi

test_case "GPT-5.5 Pro estimates apply the whole-request long-context rates"
if [[ "$(get_model_pricing gpt-5.5-pro codex-api 272000)" == "30.00:180.00" &&
      "$(get_model_pricing gpt-5.5-pro codex-api 272001)" == "60.000000:270.000000" ]]; then
    test_pass
else
    test_fail "GPT-5.5 Pro request estimates did not use the published tariff"
fi

test_case "published GPT-5.4 and GPT-5.5 snapshots share metadata and tariffs but keep their pin identity"
if (
    for mapping in \
        'gpt-5.4-2026-03-05 gpt-5.4 5.000000:22.500000' \
        'gpt-5.4-pro-2026-03-05 gpt-5.4-pro 60.000000:270.000000' \
        'gpt-5.5-2026-04-23 gpt-5.5 10.000000:45.000000' \
        'gpt-5.5-pro-2026-04-23 gpt-5.5-pro 60.000000:270.000000'; do
        read -r snapshot model tariff <<< "$mapping"
        for spelling in "$snapshot" "openai/$snapshot" "codex:$snapshot"; do
            [[ "$(octo_model_canonical_id "$spelling")" == "$snapshot" &&
               "$(octo_model_pricing_id "$spelling")" == "$model" &&
               "$(get_model_capability "$spelling" context_k)" == 1050 &&
               "$(get_model_capability "$spelling" reasoning)" == yes &&
               "$(get_model_pricing "$spelling" codex-api 272001)" == "$tariff" ]] || exit 1
            if octo_model_automatic_target_allowed "$spelling" codex; then
                exit 1
            fi
        done
        octo_model_automatic_target_allowed "$model" codex || exit 1
    done
    [[ "$(octo_model_canonical_id 'openai/gpt-5.5-pro-2026-01-01')" == 'openai/gpt-5.5-pro-2026-01-01' ]]
); then
    test_pass
else
    test_fail "a snapshot changed identity, capabilities, tariff, or routing policy"
fi

test_case "model-config still refuses to save a dated OpenAI pin as an automatic default"
if HOME="$TEST_TMP_DIR/snapshot-home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" \
    set codex gpt-5.5-2026-04-23 > "$TEST_TMP_DIR/snapshot-config.log" 2>&1; then
    test_fail "a published snapshot became an automatic provider default"
elif grep -Fq 'is explicit-only' "$TEST_TMP_DIR/snapshot-config.log"; then
    test_pass
else
    test_fail "model-config did not report the explicit-only policy"
fi

test_case "native metrics parser keeps cache and reasoning fields"
# shellcheck disable=SC2034
SUPPORTS_NATIVE_TASK_METRICS=true
# shellcheck disable=SC2034
SUPPORTS_OTEL_SPEED=false
parse_task_metrics $'<usage>\ninput_tokens: 100\ncached_input_tokens: 20\ncache_creation_input_tokens: 10\noutput_tokens: 50\nreasoning_tokens: 10\ntotal_tokens: 190\n</usage>'
if [[ "$_PARSED_INPUT_TOKENS" == 100 && "$_PARSED_CACHED_INPUT_TOKENS" == 20 &&
      "$_PARSED_CACHE_WRITE_TOKENS" == 10 && "$_PARSED_OUTPUT_TOKENS" == 50 &&
      "$_PARSED_REASONING_TOKENS" == 10 ]]; then
  test_pass
else
  test_fail "native usage components were not parsed independently"
fi

test_case "explicit GPT-5.4 Mini usage uses its API tariff"
mini_id="$(record_agent_start codex-api gpt-5.4-mini x pricing)"
record_agent_call codex-api gpt-5.4-mini x pricing reviewer 0 "$mini_id"
record_agent_complete "$mini_id" codex-api gpt-5.4-mini "" pricing 3000 0 1 1000 2000
report="$(generate_usage_json)"
if jq -e --arg id "$mini_id" '.calls[] | select(.call_id == $id) | .cost_usd == 0.00975' >/dev/null <<<"$report"; then
  test_pass
else
  test_fail "GPT-5.4 Mini usage did not use the verified input/output tariff"
fi

test_case "GPT-5.4 Mini exposes vision and reasoning to capability selection"
mini_candidates="$(list_models codex --tools --images --reasoning --tier budget)"
if awk '$1 == "gpt-5.4-mini" && /\$0.75\/\$4.50 MTok/ { found=1 } END { exit !found }' <<<"$mini_candidates"; then
  test_pass
else
  test_fail "GPT-5.4 Mini was excluded from vision or reasoning work"
fi

test_case "OpenCode GPT-5.4 Mini exposes vision and reasoning to capability selection"
mini_candidates="$(list_models opencode --tools --images --reasoning --tier budget)"
if awk '$1 == "opencode/gpt-5.4-mini" { found=1 } END { exit !found }' <<<"$mini_candidates"; then
  test_pass
else
  test_fail "qualified GPT-5.4 Mini was excluded from OpenCode vision or reasoning work"
fi

test_case "UberLLM DeepSeek Flash uses the shared peak uncached fallback estimate"
flash_id="$(record_agent_start uberllm-agent deepseek/deepseek-v4-flash x pricing)"
record_agent_call uberllm-agent deepseek/deepseek-v4-flash x pricing reviewer 0 "$flash_id"
record_agent_complete "$flash_id" uberllm-agent deepseek/deepseek-v4-flash "" pricing 3000 0 1 1000 2000
report="$(generate_usage_json)"
if [[ "$(get_model_pricing deepseek/deepseek-v4-flash uberllm-agent)" == "0.30:1.20" ]] &&
   jq -e --arg id "$flash_id" '.calls[] | select(.call_id == $id) | .cost_usd == 0.0027' >/dev/null <<< "$report"; then
    test_pass
else
    test_fail "DeepSeek Flash retained the unrelated generic fallback rate"
fi

test_case "OpenCode paid routes record token costs while the free route stays zero"
opencode_costs_ok=true
for model in opencode/glm-5.3 opencode/gpt-5.4 opencode/gpt-5.4-mini opencode/deepseek-v4.1-flash-free; do
    case "$model" in
        opencode/glm-5.3) expected=0.00408 ;;
        opencode/gpt-5.4) expected=0.0325 ;;
        opencode/gpt-5.4-mini) expected=0.00975 ;;
        *) expected=0 ;;
    esac
    opencode_id="$(record_agent_start opencode "$model" x pricing)"
    record_agent_call opencode "$model" x pricing reviewer 0 "$opencode_id"
    record_agent_complete "$opencode_id" opencode "$model" "" pricing 3000 0 1 1000 2000
    report="$(generate_usage_json)"
    if ! jq -e --arg id "$opencode_id" --argjson expected "$expected" \
        '.calls[] | select(.call_id == $id) | .cost_usd == $expected' >/dev/null <<<"$report"; then
        echo "unexpected recorded cost for $model"
        opencode_costs_ok=false
    fi
done
if [[ "$opencode_costs_ok" == true ]]; then
    test_pass
else
    test_fail "OpenCode token usage did not use its model tariff"
fi

test_case "provider overrides bypass model request rules in every Bash billing path"
override_ok=true
for provider in grok-agent copilot cursor-agent-preview; do
    for override_model in gpt-5.5 openai/gpt-5.5; do
        expected_actual=0
        expected_estimate=0.000000
        expected_workflow=0.0000
        if [[ "$provider" == grok-agent ]]; then
            expected_actual=0.915
            expected_estimate=9.900000
            # Reviewer role caps estimated output at min(input/2, 4096):
            # (300000 * 3 + 4096 * 15) / 1e6 = 0.96144 -> 0.9614
            expected_workflow=0.9614
        fi
        reservation="$(
            estimate_tokens() { echo 300000; }
            estimate_agent_call_cost "$provider" "$override_model" x
        )"
        workflow="$(
            # shellcheck disable=SC2034
            phase=pricing role=reviewer
            get_agent_model() { echo "$override_model"; }
            estimate_tokens() { echo 300000; }
            calculate_agent_cost "$provider" 1
        )"
        override_id="$(record_agent_start "$provider" "$override_model" x pricing)"
        record_agent_call "$provider" "$override_model" x pricing reviewer 0 "$override_id"
        record_agent_complete "$override_id" "$provider" "$override_model" "" pricing 301000 0 1 300000 1000
        actual="$(generate_usage_json | jq -r --arg id "$override_id" '.calls[] | select(.call_id == $id) | .cost_usd')"
        if ! jq -en --argjson actual "$actual" --argjson expected "$expected_actual" '$actual == $expected' >/dev/null ||
           [[ "$reservation" != "$expected_estimate" || "$workflow" != "$expected_workflow" ]]; then
            echo "$provider $override_model actual=$actual reservation=$reservation workflow=$workflow"
            override_ok=false
        fi
    done
done
if [[ "$override_ok" == true ]]; then
    test_pass
else
    test_fail "model request tariff changed a provider override"
fi

test_case "standalone metrics and exported child writers preserve provider override precedence"
if (
    export METRICS_BASE="$TEST_TMP_DIR/override-metrics"
    mkdir -p "$METRICS_BASE"
    source "$PROJECT_ROOT/scripts/metrics-tracker.sh"
    for provider in grok-agent copilot cursor-agent-preview codex-api; do
        expected=0
        [[ "$provider" != grok-agent ]] || expected=0.915
        [[ "$provider" != codex-api ]] || expected=3.045
        for model in gpt-5.5 openai/gpt-5.5 openai/gpt-5.5-2026-04-23; do
            for mode in direct child; do
                init_metrics_tracking || exit 1
                if [[ "$mode" == child ]]; then
                    bash -c '
                        id=$(record_agent_start "$1" "$2" x pricing) || exit 1
                        record_agent_complete "$id" "$1" "$2" "" pricing 301000 0 1 300000 1000
                    ' _ "$provider" "$model" || exit 1
                else
                    id="$(record_agent_start "$provider" "$model" x pricing)" || exit 1
                    record_agent_complete "$id" "$provider" "$model" "" pricing 301000 0 1 300000 1000 || exit 1
                fi
                jq -e --argjson expected "$expected" '.totals.estimated_cost_usd == $expected' \
                    "$METRICS_BASE/metrics-session.json" >/dev/null || exit 1
            done
        done
    done
    echo "16 production standalone/child metrics controls passed"
); then
    test_pass
else
    test_fail "standalone metrics diverged from shared request-aware pricing"
fi

test_summary
)
group_status=$?
set -e
record_group cost-pricing "$group_status"

# Cost projections
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Tests for skill-cost-projections: HUD cost projection from per-phase averages
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

TEST_TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-cost-projections.XXXXXX")
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "skill-cost-projections: HUD cost projection from per-phase averages"

SKILL_FILE="$(resolve_claude_skill_path "skill-cost-projections")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

assert_contains() {
  local output="$1" pattern="$2" label="$3"
  # Herestring avoids macOS BSD-grep SIGPIPE on `echo | grep -q` under set -o pipefail:
  # grep exits on first match before echo finishes writing → pipeline reports failure
  # → pass branch never runs → false negative. No pipe, no SIGPIPE.
  grep -qE "$pattern" <<< "$output" && pass "$label" || fail "$label" "missing: $pattern"
}

assert_not_contains() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && fail "$label" "should not contain: $pattern" || pass "$label"
}

# ── File exists ──────────────────────────────────────────────────────────────

if [[ -f "$SKILL_FILE" ]]; then
  pass "skill-cost-projections.md exists"
else
  fail "skill-cost-projections.md exists" "file not found at $SKILL_FILE"
  echo ""; echo "FATAL: skill file not found, cannot continue"; exit 1
fi

SKILL_CONTENT=$(<"$SKILL_FILE")

# ── YAML frontmatter structure ───────────────────────────────────────────────

FIRST_LINE=$(head -n 1 "$SKILL_FILE")
if [[ "$FIRST_LINE" == "---" ]]; then
  pass "frontmatter: opening delimiter present"
else
  fail "frontmatter: opening delimiter present" "first line is not ---"
fi

CLOSING_DELIM=$(tail -n +2 "$SKILL_FILE" | grep -c '^---$' || true)
if [[ "$CLOSING_DELIM" -ge 1 ]]; then
  pass "frontmatter: closing delimiter present"
else
  fail "frontmatter: closing delimiter present" "no closing --- found"
fi

# Extract frontmatter (between first and second ---)
FRONTMATTER=$(awk '/^---$/{if(++count==2) exit} count==1' "$SKILL_FILE")

# ── Required frontmatter fields ──────────────────────────────────────────────

assert_contains "$FRONTMATTER" "^name: skill-cost-projections" "frontmatter: name field is skill-cost-projections"

assert_contains "$FRONTMATTER" "cost-projections" "frontmatter: aliases include cost-projections"

assert_contains "$FRONTMATTER" "cost-forecast" "frontmatter: aliases include cost-forecast"

assert_contains "$FRONTMATTER" "budget-projection" "frontmatter: aliases include budget-projection"

assert_contains "$FRONTMATTER" "description:" "frontmatter: description field present"

assert_contains "$FRONTMATTER" "trigger:" "frontmatter: trigger field present"

# ── Trigger phrases ──────────────────────────────────────────────────────────

assert_contains "$FRONTMATTER" "cost projection" "frontmatter: trigger mentions cost projection"

assert_contains "$FRONTMATTER" "estimate remaining cost" "frontmatter: trigger mentions estimate remaining cost"

assert_contains "$FRONTMATTER" "budget forecast" "frontmatter: trigger mentions budget forecast"

assert_contains "$FRONTMATTER" "how much will this cost" "frontmatter: trigger mentions how much will this cost"

# ── Section: Collect completed phase costs ───────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Cc]ollect.*[Cc]ompleted.*[Cc]ost" "section: collect completed phase costs present"

assert_contains "$SKILL_CONTENT" "metrics" "collect costs: references metrics directory"

assert_contains "$SKILL_CONTENT" "metrics-tracker" "collect costs: references metrics-tracker.sh"

# ── Section: Compute average cost ────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Cc]ompute.*[Aa]verage" "section: compute average cost present"

assert_contains "$SKILL_CONTENT" "avg_cost.*=.*total_cost.*completed_steps" "compute average: shows formula"

# ── Section: Project remaining cost ──────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Pp]roject.*[Rr]emaining" "section: project remaining cost present"

assert_contains "$SKILL_CONTENT" "projected_remaining.*=.*avg_cost.*remaining_steps" "project remaining: shows formula"

# ── Section: Display in HUD ──────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Dd]isplay.*HUD" "section: display in HUD present"

assert_contains "$SKILL_CONTENT" "Spent:.*Est\. remaining:.*Total:" "display: format includes Spent/Est. remaining/Total"

# ── Section: Budget ceiling warning ──────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Bb]udget.*[Cc]eiling" "section: budget ceiling warning present"

assert_contains "$SKILL_CONTENT" "OCTO_BUDGET_CEILING" "budget ceiling: references OCTO_BUDGET_CEILING env var"

assert_contains "$SKILL_CONTENT" "projected to exceed" "budget ceiling: warns on overrun"

# ── Section: Profile suggestion ──────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "[Pp]rofile.*[Ss]uggestion" "section: profile suggestion present"

assert_contains "$SKILL_CONTENT" "OCTO_PROFILE=budget" "profile suggestion: references OCTO_PROFILE=budget"

assert_contains "$SKILL_CONTENT" "reduce costs" "profile suggestion: mentions reducing costs"

# ── Minimum data requirement ─────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "2\+.*completed.*step" "minimum data: requires 2+ completed steps"

# ── Display format examples ──────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" 'Spent: 2\.40 USD.*Est\. remaining: 3\.60 USD.*Total: ~6\.00 USD' "display example: standard format present"

assert_contains "$SKILL_CONTENT" 'Budget ceiling: 5\.00 USD.*projected to exceed by 1\.00 USD' "display example: budget overrun format present"

assert_contains "$SKILL_CONTENT" "OCTO_PROFILE=budget to reduce costs" "display example: profile tip format present"

# ── Integration notes ────────────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "octopus-hud" "integration: references octopus-hud hook"

assert_contains "$SKILL_CONTENT" "metrics-tracker" "integration: references metrics-tracker.sh"

# ── Description length check (must be <= 120 chars per superpowers hardening) ─

DESC_LINE=$(grep '^description:' "$SKILL_FILE" | head -1)
DESC_VALUE=${DESC_LINE#description: }
DESC_VALUE=${DESC_VALUE#\"}
DESC_VALUE=${DESC_VALUE%\"}
DESC_LEN=${#DESC_VALUE}
if [[ "$DESC_LEN" -le 120 ]]; then
  pass "description length <= 120 chars (actual: $DESC_LEN)"
else
  fail "description length <= 120 chars" "actual: $DESC_LEN"
fi

# ── No banned words in description ───────────────────────────────────────────

assert_not_contains "$DESC_VALUE" "independent|compound|team of teams|claude instances" "description: no banned words"

# ── No attribution to external sources ───────────────────────────────────────

assert_not_contains "$SKILL_CONTENT" "gsd-2" "no attribution: does not reference gsd-2"

assert_not_contains "$SKILL_CONTENT" "github\.com/[a-z].*source" "no attribution: no source repo references"
recipe() {
  awk '
    /^## Step [0-9]+:/ { section = $3 + 0; next }
    section >= first && section <= last && /^```bash$/ { block = 1; next }
    block && /^```$/ { block = 0; next }
    block { print }
  ' first="$2" last="$3" "$1"
}

metrics_home="$TEST_TMP_DIR/home"
mkdir -p "$metrics_home/.claude-octopus/metrics"
metrics_file="$metrics_home/.claude-octopus/metrics/session-$(date +%Y%m%d).jsonl"

check_projection() {
  local label="$1" expected="$2" numeric_locale="${3:-C}" output
  test_case "$tree: $label"
  if output=$(LANG=C LC_ALL='' LC_NUMERIC="$numeric_locale" HOME="$metrics_home" \
      "$BASH" -euo pipefail -c "$script" 2>&1) &&
     [[ "$output" == "$expected" ]]; then
    test_pass
  else
    test_fail "expected '$expected', got '$output'"
  fi
}

comma_locale=de_DE.UTF-8
if [[ $(LANG=C LC_ALL='' LC_NUMERIC="$comma_locale" "$BASH" -c 'printf "%.1f" 0' 2>/dev/null) == 0,0 ]]; then
  has_comma_locale=true
else
  has_comma_locale=false
fi

for tree in skills .claude/skills codex-skills; do
  skill="$PROJECT_ROOT/$tree/skill-cost-projections/SKILL.md"
  projection=$(recipe "$skill" 1 3)
  print_projection='printf "%.2f|%.2f|%.2f\n" "$total_spent" "$projected_remaining" "$projected_total"'
  script='total_steps=4'$'\n'"$projection"$'\n'"$print_projection"
  rm -f "$metrics_file"
  unavailable='Cost projection unavailable: no usable metrics data found.'
  check_projection 'missing metrics' "$unavailable"
  : > "$metrics_file"
  check_projection 'empty metrics' "$unavailable"
  printf '%s\n' invalid-json '{"cost":null}' '{"cost":"5"}' '{"cost":-1}' '[]' > "$metrics_file"
  check_projection 'no usable rows' "$unavailable"
  printf '%s\n' '{"cost":0.42}' >> "$metrics_file"
  check_projection 'one valid row displays spend only' 'Spent: 0.42 USD (need 2+ steps for projection)'
  printf '%s\n' '{"cost":0.18}' >> "$metrics_file"
  check_projection 'two valid rows project past malformed rows' '0.60|0.60|1.20'
  printf '%s\n' '{"cost":0}' '{"cost":0}' '{"cost":0}' >> "$metrics_file"
  check_projection 'extra completed rows never produce negative remaining cost' '0.60|0.00|0.60'

  printf '%s\n' '{"cost":0.00000001}' '{"cost":0.00000001}' > "$metrics_file"
  script+=$'\n'"$(cat <<'TINY_COSTS'
jq -en --argjson spent "$total_spent" --argjson remaining "$projected_remaining" \
    --argjson total "$projected_total" \
    '$spent > 0 and $remaining > 0 and $total > $spent' >/dev/null
TINY_COSTS
)"
  check_projection 'very small numeric costs still project' '0.00|0.00|0.00'
  script='total_steps=unknown'$'\n'"$projection"
  check_projection 'missing workflow size leaves actual spend available' 'Spent: 0.00 USD (remaining cost unavailable)'

  script='total_steps=4 OCTO_BUDGET_CEILING=1 OCTO_COST_THRESHOLD=1'
  script+=$'\n'"$projection"$'\n'"$(recipe "$skill" 5 6)"
  printf '%s\n' '{"cost":0.42}' '{"cost":0.18}' > "$metrics_file"
  check_projection 'valid thresholds report a budget overrun and profile tip' \
    $'⚠️ Budget ceiling: 1.00 USD — projected to exceed by 0.20 USD\n💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs'
  script='total_steps=4 OCTO_BUDGET_CEILING=invalid OCTO_COST_THRESHOLD=invalid'
  script+=$'\n'"$projection"$'\n'"$(recipe "$skill" 5 6)"
  check_projection 'invalid thresholds do not produce an arithmetic error' ''
  script='total_steps=2 OCTO_BUDGET_CEILING=0.30 OCTO_COST_THRESHOLD=0.30'
  script+=$'\n'"$projection"$'\n'"$(recipe "$skill" 5 6)"
  printf '%s\n' '{"cost":0.10}' '{"cost":0.20}' > "$metrics_file"
  check_projection 'a projected total equal to both thresholds produces no warnings' ''

  script='total_steps=2 OCTO_BUDGET_CEILING=0.12 OCTO_COST_THRESHOLD=0.12'
  script+=$'\n'"$projection"$'\n'"$(recipe "$skill" 4 6)"
  printf '%s\n' '{"cost":0.0625}' '{"cost":0.0625}' > "$metrics_file"
  check_projection 'a half cent agrees with the displayed total and stays within both thresholds' \
    '💰 Spent: 0.12 USD | Est. remaining: 0.00 USD | Total: ~0.12 USD'
  printf '%s\n' '{"cost":0.0625}' '{"cost":0.0635}' > "$metrics_file"
  check_projection 'a displayed total one cent over both thresholds triggers both warnings' \
    $'💰 Spent: 0.13 USD | Est. remaining: 0.00 USD | Total: ~0.13 USD\n⚠️ Budget ceiling: 0.12 USD — projected to exceed by 0.01 USD\n💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs'

  if "$has_comma_locale"; then
    check_projection 'display and thresholds agree under a comma-decimal locale' \
      $'💰 Spent: 0.13 USD | Est. remaining: 0.00 USD | Total: ~0.13 USD\n⚠️ Budget ceiling: 0.12 USD — projected to exceed by 0.01 USD\n💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs' "$comma_locale"
    script='total_steps=4'$'\n'"$projection"
    printf '%s\n' '{"cost":0.42}' > "$metrics_file"
    check_projection 'one valid row formats spend under a comma-decimal locale' \
      'Spent: 0.42 USD (need 2+ steps for projection)' "$comma_locale"
    script='total_steps=unknown'$'\n'"$projection"
    printf '%s\n' '{"cost":0.42}' '{"cost":0.18}' > "$metrics_file"
    check_projection 'unknown workflow size formats spend under a comma-decimal locale' \
      'Spent: 0.60 USD (remaining cost unavailable)' "$comma_locale"
    script='total_steps=4 OCTO_BUDGET_CEILING=1 OCTO_COST_THRESHOLD=5'
    script+=$'\n'"$projection"$'\n'"$(recipe "$skill" 5 6)"
    check_projection 'ceiling overage formats under a comma-decimal locale' \
      '⚠️ Budget ceiling: 1.00 USD — projected to exceed by 0.20 USD' "$comma_locale"
  else
    test_case "$tree: formats jq results under a comma-decimal locale"
    test_skip "$comma_locale is unavailable"
  fi
done

test_summary
)
group_status=$?
set -e
record_group cost-projections "$group_status"

(( group_failures == 0 ))
