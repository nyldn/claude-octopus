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
        context-budget \
        agent-timeout-budget \
        provider-stall-watchdog
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
context-budget)
# Model-, transport-, and encoding-aware context admission contracts.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "context admission"

log() { :; }
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

# Use a configured seat so budget tests do not depend on host routing state.
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
printf '%s\n' '{"routing":{"features":{"summarizer":["agy"]}}}' > "$OCTOPUS_PROVIDERS_CONFIG"

test_case "exact Claude SDK Haiku seat cannot exceed its catalog window"
OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET=1000000
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=0
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=0
if [[ "$(get_provider_context_limit 'claude-sdk:claude-haiku-4.5')" == 200000 ]]; then
  test_pass
else
  test_fail "exact Haiku seat inherited the generic 1M SDK limit"
fi

test_case "output and system-tool reserves reduce available input"
OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET=10000
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1000
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=500
if [[ "$(get_provider_context_limit 'claude-sdk:claude-haiku-4.5')" == 8500 ]]; then
  test_pass
else
  test_fail "context reserves were not deducted from the smallest ceiling"
fi

test_case "excessive configured override clamps to the model limit"
OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET=999999999
if [[ "$(get_provider_context_limit 'claude-sdk:claude-haiku-4.5')" == 198500 ]]; then
  test_pass
else
  test_fail "oversized override escaped the model catalog ceiling"
fi

test_case "CLI-effective transport limit can be stricter than the model"
OCTOPUS_CLAUDE_SDK_EFFECTIVE_CONTEXT_LIMIT=100000
if [[ "$(get_provider_context_limit 'claude-sdk:claude-haiku-4.5')" == 98500 ]]; then
  test_pass
else
  test_fail "transport limit did not constrain available input"
fi
unset OCTOPUS_CLAUDE_SDK_EFFECTIVE_CONTEXT_LIMIT

test_case "reserves that consume the whole context fail closed"
OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET=1000
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=900
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=100
if get_provider_context_limit 'claude-sdk:claude-haiku-4.5' >/dev/null 2>&1; then
  test_fail "zero available input was admitted"
else
  test_pass
fi

test_case "non-ASCII prompts use a byte-aware token estimate"
OCTOPUS_CONTEXT_BUDGET=12
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=1
OCTOPUS_OVERSIZE_STRATEGY=fail
emoji_prompt='😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀'
set +e
enforce_context_budget "$emoji_prompt" "" codex review >/dev/null 2>&1
emoji_rc=$?
set -e
if [[ "$emoji_rc" -eq 78 ]]; then
  test_pass
else
  test_fail "byte-dense prompt bypassed token admission (rc=$emoji_rc)"
fi

# The estimate sums ASCII at 4 chars per token and non-ASCII at 3 UTF-8 bytes
# per token. The old estimate charged the WHOLE prompt at the byte rate once any
# non-ASCII character appeared, so an em-dash cost a quarter of the budget
# (sail-cruisey #3011). Exercise UTF-8 calls here and the C locale below.
utf8_locale=""
for _loc in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
  if LC_ALL="$_loc" bash -c '[[ ${#1} -eq 1 ]]' _ "$(printf '\xe2\x80\x94')" 2>/dev/null; then utf8_locale="$_loc"; break; fi
done

test_case "token estimate sums ASCII at 4 chars per token and non-ASCII at 3 bytes per token"
if [[ -z "$utf8_locale" ]]; then
  test_skip "no UTF-8 locale available"
else
  ascii4000="$(printf 'a%.0s' $(seq 1 4000))"
  dashes50="$(printf '\xe2\x80\x94%.0s' $(seq 1 50))"
  cjk30="$(printf '\xe6\xbc\xa2%.0s' $(seq 1 30))"
  got=""
  for sample in "$ascii4000" "${ascii4000}a" "${ascii4000:0:3999}—" "${ascii4000:0:3300}${dashes50}" "$cjk30" ""; do
    got="${got}$(LC_ALL="$utf8_locale" octo_estimate_prompt_tokens "$sample")|"
  done
  # 4000 ASCII -> 1000; 4001 -> 1001; 3999 + one em-dash -> 999.75 + 1 = 1001
  # (was 1334); 3300 + 50 em-dashes -> 825 + 50 = 875 (was 1150); 30 CJK chars =
  # 90 bytes -> 30; empty -> 0.
  if [[ "$got" == "1000|1001|1001|875|30|0|" ]]; then
    test_pass
  else
    test_fail "estimates=$got want 1000|1001|1001|875|30|0|"
  fi
fi

test_case "a few non-ASCII characters no longer refuse an otherwise-fitting prompt"
if [[ -z "$utf8_locale" ]]; then
  test_skip "no UTF-8 locale available"
else
  OCTOPUS_CONTEXT_BUDGET=1002
  OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1
  OCTOPUS_CONTEXT_OVERHEAD_TOKENS=1
  OCTOPUS_OVERSIZE_STRATEGY=fail
  # 875 estimated tokens against a 1000-token admission limit. The old estimate
  # made this 1150 and refused it.
  mixed_prompt="$(printf 'a%.0s' $(seq 1 3300))$(printf '\xe2\x80\x94%.0s' $(seq 1 50))"
  set +e
  mixed_out="$(LC_ALL="$utf8_locale" enforce_context_budget "$mixed_prompt" "" codex review 2>/dev/null)"
  mixed_rc=$?
  set -e
  if [[ "$mixed_rc" -eq 0 && "$mixed_out" == "$mixed_prompt" ]]; then
    test_pass
  else
    test_fail "875-token prompt refused at a 1000-token budget (rc=$mixed_rc out_chars=${#mixed_out})"
  fi
  OCTOPUS_CONTEXT_BUDGET=12
  OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1
  OCTOPUS_CONTEXT_OVERHEAD_TOKENS=1
fi


test_case "C locale token estimates preserve ASCII and UTF-8 byte rates"
c_ascii="$(printf 'a%.0s' $(seq 1 3300))"
c_dashes="$(printf '—%.0s' $(seq 1 50))"
c_dense="$(printf '—%.0s' $(seq 1 1200))"
c_cjk="$(printf '漢%.0s' $(seq 1 30))"
c_estimates=""
for sample in "" "$c_ascii" "${c_ascii}${c_dashes}" "$c_dense" "$c_cjk"; do
  c_estimates="${c_estimates}$(LC_ALL=C octo_estimate_prompt_tokens "$sample")|"
done
if [[ "$c_estimates" == "0|825|875|1200|30|" ]]; then
  test_pass
else
  test_fail "C-locale estimates=$c_estimates want 0|825|875|1200|30|"
fi

test_case "failed ASCII byte counting uses the conservative byte rate"
set +e
fallback_count="$(LC_ALL=C BASH_ENV=/dev/null bash -c '
  set -euo pipefail
  source "$1"
  tr() { return 1; }
  octo_estimate_prompt_tokens "$2"
' _ "$PROJECT_ROOT/scripts/lib/dispatch.sh" "${c_ascii}${c_dashes}" 2>/dev/null)"
fallback_rc=$?
set -e
if [[ "$fallback_rc" -eq 0 && "$fallback_count" == 1150 ]]; then
  test_pass
else
  test_fail "failed counter returned rc=$fallback_rc estimate=$fallback_count, want 1150"
fi

test_case "C locale refuses a dense Unicode prompt above the token budget"
OCTOPUS_CONTEXT_BUDGET=1002
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=1
OCTOPUS_OVERSIZE_STRATEGY=fail
set +e
LC_ALL=C enforce_context_budget "$c_dense" "" codex review >/dev/null 2>&1
c_dense_rc=$?
set -e
if [[ "$c_dense_rc" -eq 78 ]]; then test_pass; else test_fail "1200-token prompt admitted at 1000 tokens (rc=$c_dense_rc)"; fi
OCTOPUS_CONTEXT_BUDGET=12
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=1

test_case "preflight synthesizer inherits at least the target effective budget"
OCTOPUS_CONTEXT_BUDGET=12000
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1024
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=512
OCTOPUS_PREFLIGHT_CONTEXT_BUDGET=8326
OCTOPUS_OVERSIZE_STRATEGY=fail
preflight_prompt=$(printf "p%.0s" {1..28000})
if enforce_context_budget "$preflight_prompt" "synthesizer" codex preflight >/dev/null 2>&1; then
  test_pass
else
  test_fail "preflight still inherited the 25% synthesizer budget"
fi
unset OCTOPUS_PREFLIGHT_CONTEXT_BUDGET

test_case "small target oversize is admitted without destructive summarization"
OCTOPUS_CONTEXT_BUDGET=12000
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1024
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=512
OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO=110
OCTOPUS_OVERSIZE_STRATEGY=summarize
summary_probe="$TEST_TMP_DIR/summary-called"
run_agent_sync() { : > "$summary_probe"; printf "summary\n"; }
small_oversize=$(printf "x%.0s" {1..26000})
if enforce_context_budget "$small_oversize" "researcher" codex tangle >/dev/null 2>&1 && [[ ! -e "$summary_probe" ]]; then
  test_pass
else
  test_fail "prompt only slightly above the role budget invoked summarization"
fi

test_case "preflight budget derives from target budget rather than synthesizer quota"
if [[ "$(octo_preflight_context_budget 6278)" == 8326 ]]; then
  test_pass
else
  test_fail "unexpected preflight target budget: $(octo_preflight_context_budget 6278)"
fi

test_case "preflight ratio override changes the derived input budget"
if [[ "$(OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_RATIO=150 octo_preflight_context_budget 12000)" == 18000 ]]; then
  test_pass
else
  test_fail "preflight ratio override did not change the derived budget"
fi

test_case "preflight additive override changes the floor and accepts zero"
if [[ "$(OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_ADDITIVE=4096 octo_preflight_context_budget 6278)" == 10374 ]] &&
   [[ "$(OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_ADDITIVE=0 octo_preflight_context_budget 6278)" == 7848 ]]; then
  test_pass
else
  test_fail "preflight additive override did not control the budget floor"
fi

test_case "summary trigger override changes the admission threshold"
if [[ "$(OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO=120 octo_summary_trigger_budget 1000)" == 1200 ]]; then
  test_pass
else
  test_fail "summary trigger override did not change the threshold"
fi

test_case "preflight override cannot exceed the provider input ceiling"
ceiling_prompt=$(printf '%041856d' 0)
if OCTOPUS_PREFLIGHT_CONTEXT_BUDGET=2147483647 OCTOPUS_OVERSIZE_STRATEGY=fail \
     enforce_context_budget "$ceiling_prompt" synthesizer codex preflight >/dev/null 2>&1; then
  ceiling_rc=0
  OCTOPUS_PREFLIGHT_CONTEXT_BUDGET=2147483647 OCTOPUS_OVERSIZE_STRATEGY=fail \
    enforce_context_budget "${ceiling_prompt}x" synthesizer codex preflight >/dev/null 2>&1 || ceiling_rc=$?
  if [[ "$ceiling_rc" == 78 ]]; then
    test_pass
  else
    test_fail "preflight admitted input above the 10464-token provider ceiling"
  fi
else
  test_fail "preflight rejected input at the provider ceiling"
fi

test_case "summary trigger grace cannot admit input above the provider ceiling"
ceiling_summary=$(enforce_context_budget "${ceiling_prompt}x" "" codex tangle)
if [[ "$ceiling_summary" == summary && -e "$summary_probe" ]]; then
  test_pass
else
  test_fail "summary trigger admitted a prompt above the provider ceiling"
fi

test_case "preflight budget saturates maximum-target configuration"
OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_RATIO=2147483647
if [[ "$(octo_preflight_context_budget 2147483647)" == 2147483647 ]]; then
  test_pass
else
  test_fail "preflight ratio did not saturate at the maximum budget"
fi
unset OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_RATIO

test_case "summary trigger saturates maximum-target configuration"
OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO=2147483647
if [[ "$(octo_summary_trigger_budget 2147483647)" == 2147483647 ]]; then
  test_pass
else
  test_fail "summary trigger ratio did not saturate at the maximum budget"
fi
unset OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO

test_case "derived budget helpers saturate before ceiling validation"
if [[ "$(octo_saturating_context_add 2147483646 2)" == 2147483647 ]] &&
   [[ "$(octo_saturating_context_percent 2147483647 100)" == 2147483647 ]]; then
  test_pass
else
  test_fail "derived budget helpers did not cap exact-boundary results"
fi

test_case "derived budget helpers reject arithmetic-overflow inputs"
if ! octo_saturating_context_add 2147483648 1 >/dev/null 2>&1 &&
   ! octo_saturating_context_percent 2147483647 2147483648 >/dev/null 2>&1; then
  test_pass
else
  test_fail "derived budget helpers accepted values above the bounded arithmetic range"
fi

test_case "unused summary trigger configuration does not block truncation"
OCTOPUS_CONTEXT_BUDGET=12000
OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO=invalid
OCTOPUS_OVERSIZE_STRATEGY=truncate
if enforce_context_budget "$(printf 'z%.0s' {1..60000})" "researcher" codex tangle >/dev/null 2>&1; then
  test_pass
else
  test_fail "truncate strategy unexpectedly evaluated an unused summary trigger"
fi
unset OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO OCTOPUS_OVERSIZE_STRATEGY

test_case "preflight summary rejects loss of Tangle structural clauses"
validate_agent_type() { return 0; }
run_agent_sync() { printf '%s\n' "Condensed prose without the machine contract"; }
structural_prompt="1. [CODING] Implement — Reads: plan.md — Files: app.kt — Creates: tests.kt — Task: preserve this contract"
if summarize_then_dispatch "$structural_prompt" researcher commandcode 6278 >/dev/null 2>&1; then
  test_fail "summary that dropped Tangle clauses was accepted"
else
  test_pass
fi

test_case "preflight summary receives expanded budget and preserves contract"
run_agent_sync() {
  printf 'BUDGET=%s\n1. [CODING] Implement — Reads: plan.md — Files: app.kt — Creates: tests.kt — Task: preserve this contract\n' "${OCTOPUS_PREFLIGHT_CONTEXT_BUDGET:-missing}"
}
summary=$(summarize_then_dispatch "$structural_prompt" researcher commandcode 6278)
if [[ "$summary" == *"BUDGET=8326"* && "$summary" == *"Task:"* && "$summary" == *"Files:"* ]]; then
  test_pass
else
  test_fail "preflight did not expose target-sized budget or preserve contract"
fi

test_case "summarizer overrides stay scoped to the candidate dispatch"
OCTOPUS_PREFLIGHT_CONTEXT_BUDGET=4321
OCTOPUS_OVERSIZE_STRATEGY=caller-strategy
OCTOPUS_DEBUG=caller-debug
run_agent_sync() { printf '%s\n' "Condensed prose without the machine contract"; }
if summarize_then_dispatch "$structural_prompt" researcher commandcode 6278 >/dev/null 2>&1; then
  test_fail "invalid summary unexpectedly passed"
elif [[ "${OCTOPUS_PREFLIGHT_CONTEXT_BUDGET:-}" == "4321" &&
        "${OCTOPUS_OVERSIZE_STRATEGY:-}" == "caller-strategy" &&
        "${OCTOPUS_DEBUG:-}" == "caller-debug" ]]; then
  test_pass
else
  test_fail "summarizer overrides leaked after rejected summary"
fi

test_case "fitted summary cannot drop structural clauses after validation"
run_agent_sync() {
  printf '%s' "$(printf 'x%.0s' {1..30000})"
  printf '%s\n' " [CODING] Reads: summary-tail Creates: summary-tail Files: summary-tail Task: summary-tail"
}
if summarize_then_dispatch "$structural_prompt" researcher commandcode 4000 >/dev/null 2>&1; then
  test_fail "summarize_then_dispatch accepted a fitted summary after losing structural clauses"
else
  test_pass
fi

test_case "validated fitted summaries remain inside the target token budget"
bounded_summary="[CODING] Reads: plan.md Creates: tests.kt Files: app.kt Task: preserve this contract $(printf 'x%.0s' {1..30000})"
bounded_result="$(octo_fit_and_validate_summary "$structural_prompt" "$bounded_summary" 4000)"
if [[ "$(octo_estimate_prompt_tokens "$bounded_result")" -le 4000 ]] &&
   [[ "$bounded_result" == *"[CODING]"* ]] &&
   [[ "$bounded_result" == *"Task:"* ]] &&
   [[ "$bounded_result" == *"Files:"* ]]; then
  test_pass
else
  test_fail "validated summary exceeded the target budget or lost required anchors"
fi

test_case "enforcement falls back after rejecting a fitted summary"
OCTOPUS_CONTEXT_BUDGET=4000
OCTOPUS_OVERSIZE_STRATEGY=summarize
run_agent_sync() {
  printf '%s' "$(printf 'x%.0s' {1..30000})"
  printf '%s\n' " [CODING] Reads: summary-tail Creates: summary-tail Files: summary-tail Task: summary-tail"
}
fallback_prompt="$structural_prompt $(printf 'q%.0s' {1..30000})"
fallback=$(enforce_context_budget "$fallback_prompt" "" codex tangle 2>/dev/null)
if [[ "$fallback" != *"summary-tail"* && "$fallback" == *"[CODING]"* ]]; then
  test_pass
else
  test_fail "invalid fitted summary was returned instead of the original-prompt fallback"
fi
unset OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO OCTOPUS_OVERSIZE_STRATEGY

# Refinement judges read a frozen, hashed request. The generic 12k workflow
# budget and role shares cut a 54,689-character judge request in half in a real
# run, which then stopped the whole refinement run before either model scored.
unset OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS OCTOPUS_CONTEXT_OVERHEAD_TOKENS \
  OCTOPUS_CLAUDE_CONTEXT_BUDGET OCTOPUS_REFINEMENT_CONTEXT_BUDGET OCTOPUS_REFINEMENT_JUDGE

test_case "refinement judges use the judge budget instead of the workflow default"
OCTOPUS_CONTEXT_BUDGET=12000
ordinary="$(get_provider_context_limit 'claude-opus:claude-opus-5-5' probe researcher)"
claude_judge="$(OCTOPUS_REFINEMENT_JUDGE=true get_provider_context_limit 'claude-opus:claude-opus-5-5' probe researcher)"
codex_judge="$(OCTOPUS_REFINEMENT_JUDGE=true get_provider_context_limit 'codex:gpt-6.2-sol' probe researcher)"
if [[ "$ordinary" == 10464 && "$claude_judge" == 198464 && "$codex_judge" == 198464 ]]; then
  test_pass
else
  test_fail "ordinary=$ordinary claude_judge=$claude_judge codex_judge=$codex_judge (want 10464/198464/198464)"
fi

test_case "the judge budget override stays capped by the pinned model window"
raised="$(OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_CONTEXT_BUDGET=5000000 get_provider_context_limit 'claude-opus:claude-opus-5-5' probe researcher)"
lowered="$(OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_CONTEXT_BUDGET=50000 get_provider_context_limit 'codex:gpt-6.2-sol' probe researcher)"
if [[ "$raised" == 998464 && "$lowered" == 48464 ]]; then
  test_pass
else
  test_fail "raised=$raised lowered=$lowered (want 998464/48464)"
fi

test_case "a judge request keeps its full budget and refuses rather than summarizing"
judge_summarizer_called="$TEST_TMP_DIR/judge-summarizer-called"
run_agent_sync() { : > "$judge_summarizer_called"; printf 'summary'; }
judge_prompt="Score this frozen request. $(printf 'j%.0s' {1..60000})"
OCTOPUS_OVERSIZE_STRATEGY=summarize
set +e
admitted_judge="$(OCTOPUS_REFINEMENT_JUDGE=true enforce_context_budget "$judge_prompt" researcher 'claude-opus:claude-opus-5-5' probe 2>/dev/null)"
admitted_rc=$?
OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_CONTEXT_BUDGET=8000 enforce_context_budget "$judge_prompt" researcher 'claude-opus:claude-opus-5-5' probe >/dev/null 2>&1
refused_rc=$?
OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_CONTEXT_BUDGET=8000 OCTOPUS_OVERSIZE_STRATEGY=truncate \
  enforce_context_budget "$judge_prompt" researcher 'claude-opus:claude-opus-5-5' probe >/dev/null 2>&1
truncate_rc=$?
set -e
if [[ "$admitted_rc" -eq 0 && "$admitted_judge" == "$judge_prompt" && "$refused_rc" -eq 78 &&
      "$truncate_rc" -eq 78 && ! -e "$judge_summarizer_called" ]]; then
  test_pass
else
  test_fail "admitted_rc=$admitted_rc refused_rc=$refused_rc truncate_rc=$truncate_rc summarizer_called=$([[ -e $judge_summarizer_called ]] && echo yes || echo no)"
fi
unset OCTOPUS_OVERSIZE_STRATEGY
unset -f run_agent_sync

test_case "the admission helper reports the same verdict without calling a model"
admission_prompt="$TEST_TMP_DIR/admission-request"
printf '%s' "$judge_prompt" > "$admission_prompt"
fits="$(bash "$PROJECT_ROOT/scripts/helpers/refinement-admission.sh" 'codex:gpt-6.2-sol' "$admission_prompt")"; fits_rc=$?
set +e
too_big="$(OCTOPUS_REFINEMENT_CONTEXT_BUDGET=8000 bash "$PROJECT_ROOT/scripts/helpers/refinement-admission.sh" 'codex:gpt-6.2-sol' "$admission_prompt")"
too_big_rc=$?
set -e
if [[ "$fits_rc" -eq 0 && "$fits" == *'"admitted": true'* && "$too_big_rc" -eq 3 &&
      "$too_big" == *'"admitted": false'* && "$too_big" == *'"budget": 6464'* ]]; then
  test_pass
else
  test_fail "fits=$fits ($fits_rc) too_big=$too_big ($too_big_rc)"
fi

test_case "only a judge seat writes the refusal marker"
source "$PROJECT_ROOT/scripts/lib/workflows.sh" >/dev/null 2>&1 || true
marker="$TEST_TMP_DIR/admission-refused"
if declare -F octo_refinement_admission_refused >/dev/null; then
  OCTOPUS_REFINEMENT_ADMISSION_FILE="$marker" octo_refinement_admission_refused "ordinary seat"
  ordinary_marker=$([[ -e "$marker" ]] && echo yes || echo no)
  OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_ADMISSION_FILE="$marker" octo_refinement_admission_refused "judge seat"
  if [[ "$ordinary_marker" == no && "$(cat "$marker")" == "judge seat" ]]; then
    test_pass
  else
    test_fail "ordinary_marker=$ordinary_marker content=$(cat "$marker" 2>/dev/null)"
  fi
else
  test_fail "octo_refinement_admission_refused is not defined"
fi

test_summary
;;

agent-timeout-budget)
# Regression checks for #869: one wall-clock budget must cover all auth retries.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "agent timeout budget"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/state-root.sh"
log() { :; }

test_case "native Agent Teams requires terminal result-capture support"
TIMEOUT=0
OCTOPUS_AGENT_TEAMS=auto
OCTOPUS_FORCE_LEGACY_DISPATCH=false
SUPPORTS_STABLE_AGENT_TEAMS=true
SUPPORTS_HOOK_LAST_MESSAGE=false
is_claude_agent_type() { [[ "$1" == claude* ]]; }
if ! should_use_agent_teams "claude-sonnet" &&
   SUPPORTS_HOOK_LAST_MESSAGE=true should_use_agent_teams "claude-sonnet"; then
    test_pass
else
    test_fail "native dispatch can leave a permanent running row without SubagentStop capture"
fi
TIMEOUT=600

test_case "tangle implementers are unbounded by default but honor explicit budgets"
if declare -F octopus_effective_agent_timeout >/dev/null 2>&1 && \
   [[ "$(octopus_effective_agent_timeout 600 tangle implementer)" == "0" ]] && \
   [[ "$(OCTOPUS_TIMEOUT_EXPLICIT=1 octopus_effective_agent_timeout 900 tangle implementer)" == "900" ]] && \
   [[ "$(OCTOPUS_TANGLE_TIMEOUT=1500 octopus_effective_agent_timeout 600 tangle implementer)" == "1500" ]] && \
   [[ "$(OCTOPUS_TANGLE_TIMEOUT=0 octopus_effective_agent_timeout 600 tangle implementer)" == "0" ]] && \
   ! OCTOPUS_TANGLE_TIMEOUT=invalid octopus_effective_agent_timeout 600 tangle implementer >/dev/null 2>&1 && \
   [[ "$(octopus_effective_agent_timeout 600 probe researcher)" == "600" ]]; then
    test_pass
else
    test_fail "effective timeout helper does not preserve adaptive/unbounded and explicit-budget semantics"
fi

test_case "retry attempts receive only the remaining wall-clock budget"
if declare -F octopus_timeout_remaining >/dev/null 2>&1 && \
   [[ "$(octopus_timeout_remaining 160 100)" == "60" ]] && \
   ! octopus_timeout_remaining 100 100 >/dev/null 2>&1 && \
   ! octopus_timeout_remaining 90 100 >/dev/null 2>&1; then
    test_pass
else
    test_fail "deadline helper did not shrink or expire the retry budget"
fi

test_case "spawn retry loop excludes timed-out attempts and reports effective timeout"
spawn_source="$(cat "$PROJECT_ROOT/scripts/lib/spawn.sh")"
heartbeat_source="$(cat "$PROJECT_ROOT/scripts/lib/heartbeat.sh")"
if [[ "$spawn_source" == *'exit_code -ne 76'* ]] && \
   [[ "$spawn_source" == *'exit_code -ne 124'* ]] && \
   [[ "$spawn_source" == *'exit_code -ne 143'* ]] && \
   [[ "$spawn_source" == *'"$enhanced_prompt" "$_attempt_timeout" "$temp_input"'* ]] && \
   [[ "$heartbeat_source" == *'run_with_timeout "$timeout_secs" "$@" < "$temp_input" > "$raw_output"'* ]] && \
   [[ "$spawn_source" == *'update_agent_status "$agent_type" "running" 0 '*' "$_eff_timeout"'* ]]; then
    test_pass
else
    test_fail "spawn does not yet enforce and report one shared effective timeout"
fi

test_case "bounded agents use the supervised subprocess instead of native Agent Teams"
agent_sync_source="$(cat "$PROJECT_ROOT/scripts/lib/agent-sync.sh")"
agent_utils_source="$(cat "$PROJECT_ROOT/scripts/lib/agent-utils.sh")"
if declare -F octopus_agent_teams_can_honor_timeout >/dev/null 2>&1 && \
   octopus_agent_teams_can_honor_timeout 0 && \
   ! octopus_agent_teams_can_honor_timeout 600 && \
   [[ "$agent_sync_source" == *'"${TIMEOUT:-0}" "${2:-${phase:-}}" "${3:-${role:-}}"'* ]] && \
   [[ "$agent_utils_source" == *'octopus_agent_teams_can_honor_timeout "${TIMEOUT:-0}" "$phase" "$role"'* ]] && \
   [[ "$spawn_source" == *'octopus_agent_teams_can_honor_timeout "$_eff_timeout" "$phase" "$role"'* ]] && \
   [[ "$spawn_source" == *'write_agent_status "$agent_type" "running" "$tokens_in" 0 "Dispatched via Agent Teams" "$_eff_timeout"'* ]]; then
    test_pass
else
    test_fail "bounded Agent Teams dispatch can bypass the enforceable provider watchdog"
fi

test_case "Tangle implementers always use the stall-supervised subprocess"
if ! octopus_agent_teams_can_honor_timeout 0 tangle implementer && \
   ! octopus_agent_teams_can_honor_timeout 0 tangle implementer-heavy && \
   octopus_agent_teams_can_honor_timeout 0 review reviewer && \
   ! SUPPORTS_HOOK_LAST_MESSAGE=true TIMEOUT=0 should_use_agent_teams "claude-sonnet" tangle implementer; then
    test_pass
else
    test_fail "an unbounded Tangle implementer can bypass the stall watchdog through Agent Teams"
fi

test_case "isolated non-persistence executor enforces an effective phase budget"
fallback_provider="$TEST_TMP_DIR/fallback-timeout-provider.sh"
cat > "$fallback_provider" <<'EOF'
#!/usr/bin/env bash
sleep 2
printf 'FALLBACK_COMPLETED\n'
EOF
chmod +x "$fallback_provider"
build_provider_env() { PROVIDER_ENV_ARRAY=(); }
octopus_persistence_diagnostic() { :; }
fallback_timeout=$(OCTOPUS_TANGLE_TIMEOUT=4 octopus_effective_agent_timeout 1 tangle implementer)
fallback_started=$(date +%s)
set +e
fallback_output=$(octopus_run_provider_without_persistence \
    claude "fallback prompt" "$fallback_timeout" "$fallback_provider")
fallback_rc=$?
set -e
fallback_elapsed=$(( $(date +%s) - fallback_started ))
if [[ "$fallback_timeout" == "4" ]] && [[ "$fallback_rc" -eq 0 ]] && \
   [[ "$fallback_output" == "FALLBACK_COMPLETED" ]] && [[ "$fallback_elapsed" -ge 2 ]]; then
    test_pass
else
    test_fail "isolated non-persistence executor bypassed the effective tangle timeout floor"
fi

test_case "non-persistence fallback terminates work beyond the effective timeout"
timeout_provider="$TEST_TMP_DIR/fallback-timeout-enforcement.sh"
cat > "$timeout_provider" <<'EOF'
#!/usr/bin/env bash
sleep 6
printf 'SHOULD_NOT_COMPLETE\n'
EOF
chmod +x "$timeout_provider"
timeout_rc=0
octopus_run_provider_without_persistence \
    claude "timeout prompt" "$fallback_timeout" "$timeout_provider" \
    >/dev/null 2>&1 || timeout_rc=$?
if [[ "$timeout_rc" -eq 124 || "$timeout_rc" -eq 143 ]]; then
    test_pass
else
    test_fail "fallback executor did not enforce the effective timeout (rc=$timeout_rc)"
fi

test_summary
;;

provider-stall-watchdog)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"

test_suite "Provider stall watchdog"

_pid_is_live() {
    local pid="$1" stat=""
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    stat="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$stat" && "$stat" != Z* ]]
}

test_case "portable supervisor supports true unbounded timeout zero"
SECONDS=0
if OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
   run_with_timeout --portable-supervisor 0 /bin/sh -c 'sleep 1; printf done' \
       > "$TEST_TMP_DIR/unbounded.out" 2>/dev/null; then
    if [[ "$(cat "$TEST_TMP_DIR/unbounded.out")" == done && "$SECONDS" -ge 1 && "$SECONDS" -lt 5 ]]; then
        test_pass
    else
        test_fail "unbounded supervised call returned unexpected output or duration"
    fi
else
    test_fail "portable supervisor rejected timeout=0"
fi

test_case "unbounded supervisor preserves shell-function exit status"
unbounded_provider_exit() { exit 37; }
rc=0
OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
    run_with_timeout --portable-supervisor 0 unbounded_provider_exit || rc=$?
unset -f unbounded_provider_exit
if [[ "$rc" -eq 37 ]]; then
    test_pass
else
    test_fail "unbounded shell function returned rc=$rc instead of 37"
fi

test_case "unbounded supervisor preserves exec-based provider status"
unbounded_provider_exec() { exec /bin/sh -c 'exit 23'; }
rc=0
OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
    run_with_timeout --portable-supervisor 0 unbounded_provider_exec || rc=$?
unset -f unbounded_provider_exec
if [[ "$rc" -eq 23 ]]; then
    test_pass
else
    test_fail "unbounded exec-based provider returned rc=$rc instead of 23"
fi

test_case "unbounded supervisor contains descendants after provider completion"
child_file="$TEST_TMP_DIR/unbounded-child.pid"
provider="$TEST_TMP_DIR/unbounded-descendant-provider.sh"
cat > "$provider" <<'EOF'
#!/bin/sh
child_file="$1"
/bin/sh -c 'trap "" TERM; exec sleep 30' &
printf '%s\n' "$!" > "$child_file"
EOF
chmod +x "$provider"
rc=0
OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
    run_with_timeout --portable-supervisor 0 "$provider" "$child_file" || rc=$?
child_pid="$(cat "$child_file" 2>/dev/null || true)"
sleep 0.2
if [[ "$rc" -eq 0 && -n "$child_pid" ]] && ! _pid_is_live "$child_pid"; then
    test_pass
else
    [[ -n "$child_pid" ]] && kill -KILL "$child_pid" 2>/dev/null || true
    test_fail "unbounded provider descendant survived normal completion (rc=$rc child=${child_pid:-missing})"
fi

test_case "silent provider is classified as stalled instead of wall-clock timeout"
raw="$TEST_TMP_DIR/stalled.raw"
err="$TEST_TMP_DIR/stalled.err"
hint="$TEST_TMP_DIR/stalled.in"
rc=0
SECONDS=0
OCTOPUS_PROVIDER_STALL_WINDOW=2 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        /bin/sh -c 'sleep 30' || rc=$?
if [[ "$rc" -eq 76 && "$SECONDS" -ge 2 && "$SECONDS" -lt 10 ]]; then
    test_pass
else
    test_fail "expected rc=76 after short inactivity; got rc=$rc elapsed=${SECONDS}s"
fi

test_case "observable provider output resets the stall window"
raw="$TEST_TMP_DIR/progress.raw"
err="$TEST_TMP_DIR/progress.err"
hint="$TEST_TMP_DIR/progress.in"
rc=0
# The run outlasts the window, which leaves a slow runner time to start the provider.
OCTOPUS_PROVIDER_STALL_WINDOW=4 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        /bin/sh -c 'for c in a b c d e f g; do printf "$c"; sleep 1; done; printf done' || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$raw")" == abcdefgdone ]]; then
    test_pass
else
    test_fail "progressing provider was stalled or output was lost (rc=$rc)"
fi

test_case "poll interval is capped so progress is checked before stalling"
if [[ "$(_octo_bounded_stall_poll_secs 2 30)" == 2 ]] &&
   [[ "$(_octo_bounded_stall_poll_secs 2 1)" == 1 ]] &&
   [[ "$(_octo_bounded_stall_poll_secs 2 2)" == 2 ]]; then
    test_pass
else
    test_fail "poll interval was not bounded by the stall window"
fi

test_case "completed silent provider is not classified as stalled"
raw="$TEST_TMP_DIR/completed-silent.raw"
err="$TEST_TMP_DIR/completed-silent.err"
hint="$TEST_TMP_DIR/completed-silent.in"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=1 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        /bin/sh -c 'sleep 0.2' || rc=$?
if [[ "$rc" -eq 0 ]]; then
    test_pass
else
    test_fail "completed provider was classified as stalled (rc=$rc)"
fi

test_case "provider completion during the final activity sample wins over stall classification"
raw="$TEST_TMP_DIR/final-completion.raw"
err="$TEST_TMP_DIR/final-completion.err"
hint="$TEST_TMP_DIR/final-completion.in"
release="$TEST_TMP_DIR/final-completion.release"
done_marker="$TEST_TMP_DIR/final-completion.done"
signature_calls="$TEST_TMP_DIR/final-completion.calls"
provider="$TEST_TMP_DIR/final-completion-provider.sh"
cat > "$provider" <<'EOF'
#!/bin/sh
release="$1"
done_marker="$2"
while [ ! -e "$release" ]; do sleep 0.01; done
: > "$done_marker"
EOF
chmod +x "$provider"
original_activity_signature="$(declare -f _octo_capture_activity_signature)"
_octo_capture_activity_signature() {
    local calls=0
    [[ ! -f "$signature_calls" ]] || calls="$(cat "$signature_calls")"
    calls=$((calls + 1))
    printf '%s\n' "$calls" > "$signature_calls"
    if [[ "$calls" -eq 3 ]]; then
        : > "$release"
        while [[ ! -e "$done_marker" ]]; do sleep 0.01; done
        local wait_attempts=0
        while [[ ! -s "$rc_file" && "$wait_attempts" -lt 200 ]]; do
            sleep 0.01
            wait_attempts=$((wait_attempts + 1))
        done
    fi
    printf '%s\n' stable
}
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=1 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        "$provider" "$release" "$done_marker" || rc=$?
eval "$original_activity_signature"
if [[ "$rc" -eq 0 ]]; then
    test_pass
else
    test_fail "provider completion at the stall boundary was misclassified (rc=$rc)"
fi

test_case "progress in the final poll interval resets the stall window"
raw="$TEST_TMP_DIR/final-poll.raw"
err="$TEST_TMP_DIR/final-poll.err"
hint="$TEST_TMP_DIR/final-poll.in"
rc=0
# The watchdog tracks whole seconds, and its start time is truncated, so the
# progress must land well clear of the stall boundary: after the probe at 4s,
# about 1.7s before the 7s boundary. The provider keeps running past that
# boundary, so a missed progress sample still stalls and fails this case.
OCTOPUS_PROVIDER_STALL_WINDOW=7 OCTOPUS_PROVIDER_STALL_POLL_SECS=4 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        /bin/sh -c 'sleep 4.3; printf progress; sleep 4; printf done' || rc=$?
if [[ "$rc" -eq 0 && "$(cat "$raw")" == progressdone ]]; then
    test_pass
else
    test_fail "progress after the scheduled probe was missed (rc=$rc)"
fi

test_case "silent provider worktree writes reset the stall window"
repo="$TEST_TMP_DIR/progress-repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name Test
printf 'base\n' > "$repo/progress.txt"
git -C "$repo" add progress.txt
git -C "$repo" commit -qm base
writer="$TEST_TMP_DIR/worktree-writer.sh"
cat > "$writer" <<'EOF'
#!/bin/sh
repo="$1"
# Leave startup margin before the first stall check. Later writes keep the
# provider active across further polls.
printf 'one\n' >> "$repo/progress.txt"
sleep 1
printf 'two\n' >> "$repo/progress.txt"
sleep 1
printf 'three\n' >> "$repo/progress.txt"
sleep 1
EOF
chmod +x "$writer"
raw="$TEST_TMP_DIR/worktree.raw"
err="$TEST_TMP_DIR/worktree.err"
hint="$TEST_TMP_DIR/worktree.in"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=2 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 OCTOPUS_PROVIDER_STALL_WORKTREE="$repo" \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        "$writer" "$repo" || rc=$?
if [[ "$rc" -eq 0 && "$(wc -l < "$repo/progress.txt" | tr -d ' ')" -eq 4 ]]; then
    test_pass
else
    test_fail "observable worktree progress did not keep provider healthy (rc=$rc)"
fi

test_case ".octo housekeeping does not reset the stall window"
repo="$TEST_TMP_DIR/octo-state-repo"
mkdir -p "$repo/.octo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name Test
printf '.octo/\n' > "$repo/.gitignore"
printf 'base\n' > "$repo/.octo/events.log"
git -C "$repo" add .gitignore
git -C "$repo" add -f .octo/events.log
git -C "$repo" commit -qm base
state_writer="$TEST_TMP_DIR/octo-state-writer.sh"
cat > "$state_writer" <<'EOF'
#!/bin/sh
repo="$1"
while :; do
    date +%s >> "$repo/.octo/events.log"
    sleep 1
done
EOF
chmod +x "$state_writer"
raw="$TEST_TMP_DIR/octo-state.raw"
err="$TEST_TMP_DIR/octo-state.err"
hint="$TEST_TMP_DIR/octo-state.in"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=2 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 OCTOPUS_PROVIDER_STALL_WORKTREE="$repo" \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        "$state_writer" "$repo" || rc=$?
if [[ "$rc" -eq 76 ]]; then
    test_pass
else
    test_fail ".octo state writes prevented stall detection (rc=$rc)"
fi

test_case "explicit wall-clock timeout still caps a progressing provider"
raw="$TEST_TMP_DIR/bounded.raw"
err="$TEST_TMP_DIR/bounded.err"
hint="$TEST_TMP_DIR/bounded.in"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=10 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 2 "$hint" "$raw" "$err" \
        /bin/sh -c 'while :; do printf x; sleep 1; done' || rc=$?
if [[ "$rc" -eq 124 ]]; then
    test_pass
else
    test_fail "explicit wall-clock timeout did not cap progressing provider (rc=$rc)"
fi

test_case "stall cleanup terminates provider descendants"
raw="$TEST_TMP_DIR/tree.raw"
err="$TEST_TMP_DIR/tree.err"
hint="$TEST_TMP_DIR/tree.in"
child_file="$TEST_TMP_DIR/tree-child.pid"
provider="$TEST_TMP_DIR/stalling-provider.sh"
cat > "$provider" <<'EOF'
#!/bin/sh
child_file="$1"
/bin/sh -c 'trap "" TERM; exec sleep 30' &
printf '%s\n' "$!" > "$child_file"
sleep 30
EOF
chmod +x "$provider"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=2 OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$hint" "$raw" "$err" \
        "$provider" "$child_file" || rc=$?
child_pid="$(cat "$child_file" 2>/dev/null || true)"
sleep 0.2
if [[ "$rc" -eq 76 && -n "$child_pid" ]] && ! _pid_is_live "$child_pid"; then
    test_pass
else
    [[ -n "$child_pid" ]] && kill -KILL "$child_pid" 2>/dev/null || true
    test_fail "stalled provider descendant survived cleanup (rc=$rc child=${child_pid:-missing})"
fi

test_case "invalid stall configuration fails before provider launch"
marker="$TEST_TMP_DIR/should-not-run"
rc=0
OCTOPUS_PROVIDER_STALL_WINDOW=invalid OCTOPUS_PROVIDER_STALL_POLL_SECS=1 \
    octopus_capture_provider_output "prompt" 0 "$TEST_TMP_DIR/invalid.in" \
        "$TEST_TMP_DIR/invalid.raw" "$TEST_TMP_DIR/invalid.err" \
        /bin/sh -c "touch '$marker'" || rc=$?
if [[ "$rc" -eq 2 && ! -e "$marker" ]]; then
    test_pass
else
    test_fail "invalid stall config did not fail closed (rc=$rc)"
fi

test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
