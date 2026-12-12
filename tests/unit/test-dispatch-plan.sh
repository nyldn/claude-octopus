#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: dispatch plan, round-trip, profile and smoke exclusion contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   dispatch-plan
#   dispatch-round-trip
#   execution-profile-dispatch
#   smoke-test-dispatch-exclusion

octo_groups=(dispatch-plan dispatch-round-trip execution-profile-dispatch smoke-test-dispatch-exclusion)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
dispatch-plan)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT_SOURCE="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Immutable dispatch plan"

log() { :; }
PROJECT_ROOT="$TEST_TMP_DIR/project"
PLUGIN_DIR="$TEST_TMP_DIR/plugin"
RESULTS_DIR="$TEST_TMP_DIR/results"
mkdir -p "$PROJECT_ROOT" "$PLUGIN_DIR" "$RESULTS_DIR"
EXPECTED_PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd -P)"
EXPECTED_PLUGIN_ROOT="$(cd "$PLUGIN_DIR" && pwd -P)"

source "$PROJECT_ROOT_SOURCE/scripts/lib/models.sh"
source "$PROJECT_ROOT_SOURCE/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT_SOURCE/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT_SOURCE/scripts/lib/execution-profile.sh"
source "$PROJECT_ROOT_SOURCE/scripts/lib/utils.sh"
source "$PROJECT_ROOT_SOURCE/scripts/lib/dispatch-plan.sh"

get_provider_context_limit() { printf '198500\n'; }
get_tool_policy() { printf 'read_exec\n'; }
octo_tool_loop_requires_no_tools() { return 0; }
_octo_usage_billing_mode() { printf 'metered\n'; }

dispatch_plan_from_command() {
  local argv_json
  argv_json="$(octo_dispatch_command_argv_json "$4")" || return 2
  octo_dispatch_plan_create "$1" "$2" "$3" "$argv_json" "$5" "$6" "$7" "${8:-false}"
}

PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "OPENAI_API_KEY=super-secret" "TRACEPARENT=trace")

test_case "plan contains one redacted resolved dispatch decision"
plan="$(dispatch_plan_from_command \
  'codex:openai/gpt-6-astra' review code-reviewer \
  'codex exec --model openai/gpt-6-astra' 'openai/gpt-6-astra' 123456 4096)"
if jq -e \
  --arg project "$EXPECTED_PROJECT_ROOT" --arg plugin "$EXPECTED_PLUGIN_ROOT" '
    .schema_version == 1 and
    .agent_spec == "codex:openai/gpt-6-astra" and
    .provider == "codex" and
    .requested_model == "openai/gpt-6-astra" and
    .canonical_model == "gpt-6-astra" and
    .model_family == "openai" and
    .selection_source == "explicit-agent-spec" and
    .project_root == $project and .plugin_root == $plugin and
    .argv == ["codex","exec","--model","openai/gpt-6-astra"] and
    .credential_names == ["OPENAI_API_KEY"] and
    .environment_names == ["PATH","HOME","OPENAI_API_KEY","TRACEPARENT"] and
    .tool_policy == "none" and
    .budgets.available_input_tokens == 198500 and
    .budgets.prompt_bytes == 4096 and
    .deadline_epoch == 123456 and
    .billing_mode == "metered"
  ' <<<"$plan" >/dev/null && [[ "$plan" != *super-secret* ]]; then
  test_pass
else
  test_fail "dispatch plan omitted, changed, or exposed a secret: $plan"
fi

test_case "consumers load argv without reinterpreting shell syntax"
if octo_dispatch_plan_load_argv "$plan" &&
   [[ "${#OCTO_DISPATCH_PLAN_ARGV[@]}" -eq 4 ]] &&
   [[ "${OCTO_DISPATCH_PLAN_ARGV[0]}" == codex ]] &&
   [[ "${OCTO_DISPATCH_PLAN_ARGV[3]}" == openai/gpt-6-astra ]]; then
  test_pass
else
  test_fail "plan argv did not round-trip"
fi

test_case "argv elements containing newlines remain one element"
newline_argv_json="$(jq -cn --arg value $'line one\nline two' '["tool", $value]')"
newline_plan="$(octo_dispatch_plan_create codex review code-reviewer \
  "$newline_argv_json" gpt-5.6-sol 0 1)"
if octo_dispatch_plan_load_argv "$newline_plan" &&
   [[ "${#OCTO_DISPATCH_PLAN_ARGV[@]}" -eq 2 ]] &&
   [[ "${OCTO_DISPATCH_PLAN_ARGV[1]}" == $'line one\nline two' ]]; then
  test_pass
else
  test_fail "newline-containing argv element was split during plan transfer"
fi

test_case "quoted command arguments are serialized before plan construction"
quoted_command='"/opt/Claude Octopus/bin/tool" --label "value with spaces" "" "literal;touch /tmp/never"'
quoted_argv_json=""
quoted_plan=""
if declare -f octo_dispatch_command_argv_json >/dev/null 2>&1 &&
   quoted_argv_json="$(octo_dispatch_command_argv_json "$quoted_command")" &&
   quoted_plan="$(octo_dispatch_plan_create codex review code-reviewer \
     "$quoted_argv_json" gpt-5.6-sol 0 1)" &&
   jq -e '.argv == ["/opt/Claude Octopus/bin/tool", "--label", "value with spaces", "", "literal;touch /tmp/never"]' \
     <<<"$quoted_plan" >/dev/null; then
  test_pass
else
  test_fail "quoted or empty argv boundaries were not preserved: $quoted_plan"
fi

test_case "headless providers retain the required empty prompt argument"
headless_plan="$(dispatch_plan_from_command codex review code-reviewer \
  'codex exec' gpt-5.6-sol 0 1 true)"
if jq -e '.argv == ["codex","exec","-p",""]' <<<"$headless_plan" >/dev/null; then
  test_pass
else
  test_fail "empty provider argument was lost: $headless_plan"
fi

test_case "Antigravity model labels remain one environment argv element"
PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "OCTOPUS_AGY_MODEL=stale")
octo_dispatch_plan_bind_model_env 'agy:Gemini 3.5 Flash (High)' 'Gemini 3.5 Flash (High)'
agy_plan="$(dispatch_plan_from_command 'agy:Gemini 3.5 Flash (High)' review reviewer \
  "$PLUGIN_DIR/scripts/helpers/agy-exec.sh" 'Gemini 3.5 Flash (High)' 0 1)"
if [[ "${PROVIDER_ENV_ARRAY[3]}" == 'OCTOPUS_AGY_MODEL=Gemini 3.5 Flash (High)' ]] &&
   jq -e --arg command "$PLUGIN_DIR/scripts/helpers/agy-exec.sh" \
     '.argv == [$command] and .requested_model == "Gemini 3.5 Flash (High)"' \
     <<<"$agy_plan" >/dev/null; then
  test_pass
else
  test_fail "Antigravity model was split between command and environment argv"
fi

test_case "commands cannot embed credential values in the recorded argv"
if dispatch_plan_from_command codex review code-reviewer \
  'env OPENAI_API_KEY=secret codex exec' gpt-5.6-sol 0 1 >/dev/null 2>&1; then
  test_fail "credential-bearing argv was admitted"
else
  test_pass
fi

test_case "recorded explanation remains valid JSON and secret-free"
trace_file="$RESULTS_DIR/dispatch-plans.jsonl"
if octo_dispatch_plan_record "$plan" "$trace_file" &&
   [[ "$(wc -l < "$trace_file" | tr -d ' ')" == 1 ]] &&
   jq -e -s 'length == 1 and .[0].event == "dispatch-plan" and .[0].plan.schema_version == 1' "$trace_file" >/dev/null &&
   ! grep -q 'super-secret' "$trace_file"; then
  test_pass
else
  test_fail "explanation record is malformed or sensitive"
fi

test_case "a dead dispatch-plan writer cannot wedge later dispatches"
stale_trace="$RESULTS_DIR/stale-dispatch-plans.jsonl"
mkdir "${stale_trace}.lock"
printf '99999999\n' > "${stale_trace}.lock/pid"
printf '1\n' > "${stale_trace}.lock/ts"
if OCTOPUS_DISPATCH_PLAN_LOCK_STALE_SECS=1 \
   octo_dispatch_plan_record "$plan" "$stale_trace" &&
   [[ ! -e "${stale_trace}.lock" ]] &&
   jq -e -s 'length == 1 and .[0].event == "dispatch-plan"' "$stale_trace" >/dev/null; then
  test_pass
else
  test_fail "stale dispatch-plan lock was not reclaimed"
fi

test_case "unsafe project authority fails closed"
PROJECT_ROOT=relative/path
if dispatch_plan_from_command codex review reviewer 'codex exec' gpt-5.6-sol 0 1 >/dev/null 2>&1; then
  test_fail "relative project root was admitted"
else
  test_pass
fi

test_case "model-only and agent-spec family APIs are distinct"
if [[ "$(octo_model_family 'gpt-5.6-luna')" == openai ]] &&
   [[ "$(octo_agent_spec_model_family 'commandcode:minimaxai/minimax-m3')" == minimax ]] &&
   [[ "$(octo_agent_spec_model_family 'codex:gpt-5.6-luna')" == openai ]]; then
  test_pass
else
  test_fail "model and spec family classification diverged"
fi

test_summary
;;
dispatch-round-trip)
# Every provider's emitted dispatch command must survive validation (#750).
#
# validate_agent_command has been asserted shim-by-shim: a test names one shim,
# checks it is allowed, and the next provider added to dispatch has no such
# test. That has failed four times in one cycle, each time silently, each time
# only discovered when a user's dispatch aborted with "Invalid agent command":
#
#   #696  commandcode   rejected by the model-config whitelist
#   #697  copilot       copilot-exec.sh missing from the shim allowlist
#   #705  agy           agy-exec.sh missing from the shim allowlist
#   #769  grok          grok-exec.sh missing, plus the env-prefixed form
#         claude-sdk    claude-sdk-exec.sh missing, same
#
# This suite closes the loop by deriving its work list from the provider
# registry rather than a hand-kept list, so a provider added to the registry is
# covered here the moment it exists.
#
# Design note, learned by getting it wrong first. The obvious version of this
# test iterates the shim files in scripts/helpers/ and asserts each path
# validates. That produces false failures: dispatch never emits a bare
# gemini-exec.sh path, only `env NODE_NO_WARNINGS=1 .../gemini-exec.sh <model>`,
# and the bare path is correctly rejected. The command that matters is the one
# get_agent_command actually emits, so that is what this asserts.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Dispatch command round-trip (#750)"

# dispatch.sh reaches model-resolver.sh and provider-routing.sh at call time;
# without them get_agent_command returns empty for every provider and the whole
# suite would pass vacuously. The count guard below is what catches that.
export _BARE_OPT="${_BARE_OPT:-}"
export OCTOPUS_PLATFORM="${OCTOPUS_PLATFORM:-Linux}"
export PLUGIN_DIR="${PLUGIN_DIR:-$PROJECT_ROOT}"
export CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$PROJECT_ROOT}"

for _lib in provider-registry utils model-resolver provider-routing dispatch; do
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/${_lib}.sh" 2>/dev/null || true
done

test_case "the dispatch and validation entry points are loaded"
if declare -f get_agent_command >/dev/null 2>&1 &&
   declare -f validate_agent_command >/dev/null 2>&1 &&
   declare -f octo_provider_ids >/dev/null 2>&1; then
    test_pass
else
    test_fail "get_agent_command, validate_agent_command or octo_provider_ids is undefined — the suite cannot judge anything"
fi

# Derived from the registry (#762), not hardcoded. A provider registered on the
# model-config surface is dispatched from it, so that is the right work list.
# octo_provider_ids emits a single space-separated line; normalise to one per
# line here so every consumer below can read it the same way. Reading it as
# newline-delimited treats the whole roster as one provider name, which yields
# an empty command for it and a silently vacuous pass.
providers="$(octo_provider_ids model-config 2>/dev/null | tr ' ' '\n' | grep -v '^$' || true)"

test_case "the provider registry yields a work list"
provider_count="$(printf '%s\n' "$providers" | grep -c . || true)"
if [[ "${provider_count:-0}" -ge 10 ]]; then
    test_pass
else
    test_fail "registry returned ${provider_count} providers — expected at least 10, so every assertion below would be near-vacuous"
fi

# The assertion. Each provider's *emitted* command must validate.
#
# Providers whose command is empty are recorded, not failed: several
# (atlascloud, the openai-compatible family) resolve a model only when their
# API key or config is present, and CI has neither. An empty command is not a
# dispatch that would be rejected — it is a provider that never dispatches.
# The emitted count is asserted separately so this cannot pass by emitting
# nothing at all.
rejected=""
emitted=0
skipped=""
while IFS= read -r provider; do
    [[ -n "$provider" ]] || continue
    cmd="$(get_agent_command "$provider" probe researcher 2>/dev/null || true)"
    if [[ -z "$cmd" ]]; then
        skipped="$skipped $provider"
        continue
    fi
    emitted=$((emitted + 1))
    if ! validate_agent_command "$cmd" >/dev/null 2>&1; then
        rejected="$rejected ${provider}"
    fi
done < <(printf '%s\n' "$providers")

test_case "every emitted dispatch command passes validate_agent_command"
if [[ -z "$rejected" ]]; then
    test_pass
else
    test_fail "dispatch emits commands that validation rejects, so these providers abort before their CLI runs:${rejected} — add the shape to validate_agent_command's allowlist (see #769)"
fi

# Guards a vacuous pass: if model resolution breaks, every command would be
# empty and the assertion above would be trivially satisfied.
test_case "most registered providers actually emit a command"
if [[ "$emitted" -ge 10 ]]; then
    test_pass
else
    test_fail "only ${emitted} of ${provider_count} providers emitted a command (skipped:${skipped:-none}) — model resolution is probably broken, which would make the round-trip assertion vacuous"
fi

# The specific regressions this suite exists to prevent, pinned by name. If the
# derivation above ever stops covering them, these still fail.
test_case "the four providers with a history of silent rejection are covered"
missing=""
for provider in commandcode copilot agy grok; do
    printf '%s\n' "$providers" | grep -qx "$provider" || missing="$missing $provider"
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "registry no longer lists:${missing} — #696, #697, #705 and #769 would go uncovered"
fi

# A validator that accepts everything would make all of the above meaningless.
test_case "validate_agent_command still rejects a command it should"
if validate_agent_command "/tmp/definitely-not-a-shim.sh --pwn" >/dev/null 2>&1; then
    test_fail "validation accepted an arbitrary path — the assertions above prove nothing"
else
    test_pass
fi

test_summary
;;
execution-profile-dispatch)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/tests/helpers/test-framework.sh"
test_suite "execution profile dispatch"
export PLUGIN_DIR="$ROOT"
export OCTOPUS_PLATFORM=Linux
export OPENAI_COMPAT_BASE_URL=https://example.invalid/v1
export OPENAI_API_KEY=test-key
export _BARE_OPT=""
log(){ :; }
migrate_provider_config(){ :; }
resolve_octopus_model(){ echo model; }
get_agent_model(){ case "$1" in codex*) echo gpt-5.6;; claude*) echo sonnet;; openai-*) echo deepseek-ai/DeepSeek-V4-Pro;; *) echo model;; esac; }
validate_model_name(){ return 0; }
source "$ROOT/scripts/lib/execution-profile.sh"
source "$ROOT/scripts/lib/dispatch.sh"
get_agent_model(){ case "$1" in codex*) echo gpt-5.6;; claude*) echo sonnet;; openai-*) echo deepseek-ai/DeepSeek-V4-Pro;; *) echo model;; esac; }
validate_model_name(){ return 0; }
assert_contains() {
  local haystack="$1" needle="$2"
  test_case "contains: $needle"
  if [[ "$haystack" == *"$needle"* ]]; then test_pass; else test_fail "missing [$needle] in [$haystack]"; return 0; fi
}
assert_not_contains() {
  local haystack="$1" needle="$2"
  test_case "does not contain: $needle"
  if [[ "$haystack" != *"$needle"* ]]; then test_pass; else test_fail "unexpected [$needle] in [$haystack]"; return 0; fi
}
export OCTOPUS_REASONING_POLICY=strict
export OCTOPUS_CODEX_REASONING=medium
cmd=$(get_agent_command codex council logic-reviewer)
assert_contains "$cmd" "--model gpt-5.6"
assert_contains "$cmd" 'model_reasoning_effort="medium"'
unset OCTOPUS_CODEX_REASONING
export OCTOPUS_CLAUDE_REASONING=high
export SUPPORTS_EFFORT_COMMAND=true
export SUPPORTS_EFFORT_CLI_FLAG=true
cmd=$(get_agent_command claude-sonnet review code-reviewer)
assert_contains "$cmd" "--model sonnet"
assert_contains "$cmd" "--effort high"
export SUPPORTS_EFFORT_COMMAND=false
cmd=$(get_agent_command claude-sonnet review code-reviewer)
assert_not_contains "$cmd" "--effort"
export SUPPORTS_EFFORT_COMMAND=true
unset OCTOPUS_CLAUDE_REASONING
export OCTOPUS_OPENAI_COMPATIBLE_AGENT_REASONING=medium
cmd=$(get_agent_command openai-compatible-agent develop implementer)
assert_contains "$cmd" "--model deepseek-ai/DeepSeek-V4-Pro"
assert_contains "$cmd" "--reasoning-effort medium"
unset OCTOPUS_OPENAI_COMPATIBLE_AGENT_REASONING
# Legacy Gemini identifiers are canonicalized to the AGY Google seat. AGY
# selects its own model/reasoning policy, so Octopus emits only the wrapper.
cmd=$(get_agent_command gemini research researcher)
assert_contains "$cmd" "agy-exec.sh"
# Workflow roles are prose ("Technical implementation analysis"); the resolver
# must sanitize them into valid env-var names instead of aborting dispatch.
cmd=$(get_agent_command codex probe "Technical implementation analysis")
assert_contains "$cmd" "--model gpt-5.6"
export OCTOPUS_PROBE_TECHNICAL_IMPLEMENTATION_ANALYSIS_REASONING=medium
cmd=$(get_agent_command codex probe "Technical implementation analysis")
assert_contains "$cmd" 'model_reasoning_effort="medium"'
unset OCTOPUS_PROBE_TECHNICAL_IMPLEMENTATION_ANALYSIS_REASONING
# providers.<p>.reasoning is the v3.0 model slot, so provider-level effort
# lives in reasoning_effort/reasoning_policy beside it.
unset OCTOPUS_REASONING_POLICY
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
cat > "$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{
  "version": "3.0",
  "providers": {
    "codex": {"default": "gpt-5.6-sol", "reasoning": "gpt-5.6-sol", "reasoning_effort": "medium"},
    "openai-compatible-agent": {"reasoning_effort": "low", "reasoning_policy": "strict"}
  }
}
JSON
cmd=$(get_agent_command codex review code-reviewer)
assert_contains "$cmd" 'model_reasoning_effort="medium"'
cmd=$(get_agent_command openai-compatible-agent develop implementer)
assert_contains "$cmd" "--reasoning-effort low --reasoning-policy strict"
cat > "$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{
  "version": "3.0",
  "providers": {
    "codex": {"reasoning": {"default": "high", "policy": "best_effort"}}
  }
}
JSON
cmd=$(get_agent_command codex review code-reviewer)
assert_contains "$cmd" 'model_reasoning_effort="high"'
unset OCTOPUS_PROVIDERS_CONFIG
# ultra is a Codex reasoning effort (GPT-6 Astra and Sol); other providers clamp it to their top level.
export OCTOPUS_REASONING_POLICY=strict
export OCTOPUS_CODEX_REASONING=ultra
cmd=$(get_agent_command codex develop implementer)
assert_contains "$cmd" 'model_reasoning_effort="ultra"'
unset OCTOPUS_CODEX_REASONING
export OCTOPUS_CLAUDE_REASONING=ultra
cmd=$(get_agent_command claude-sonnet review code-reviewer)
assert_contains "$cmd" "--effort max"
assert_not_contains "$cmd" "--effort ultra"
unset OCTOPUS_CLAUDE_REASONING
export OCTOPUS_OPENAI_COMPATIBLE_AGENT_REASONING=ultra
cmd=$(get_agent_command openai-compatible-agent develop implementer)
assert_contains "$cmd" "--reasoning-effort high"
unset OCTOPUS_OPENAI_COMPATIBLE_AGENT_REASONING
unset OCTOPUS_REASONING_POLICY
# Standalone dispatch does not source providers.sh or its version_compare helper.
mkdir -p "$TEST_TMP_DIR/bin"
cat > "$TEST_TMP_DIR/bin/claude" <<'FIXTURE'
#!/usr/bin/env bash
printf '2.1.260 (Claude Code)\n'
FIXTURE
chmod +x "$TEST_TMP_DIR/bin/claude"
export PATH="$TEST_TMP_DIR/bin:$PATH" OCTOPUS_CLAUDE_ADVISOR=opus
unset CLAUDE_CODE_VERSION
cmd=$(get_agent_command claude-sonnet review code-reviewer)
assert_contains "$cmd" "--advisor opus"
cmd=$(OCTOPUS_REFINEMENT_JUDGE=true get_agent_command claude-sonnet review code-reviewer)
assert_contains "$cmd" "--advisor off"
assert_not_contains "$cmd" "--advisor opus"
cmd=$(get_agent_command claude-sonnet:claude-sonnet-5-5 review code-reviewer)
assert_contains "$cmd" "--advisor off"
assert_not_contains "$cmd" "--advisor opus"
unset CLAUDE_CODE_VERSION OCTOPUS_CLAUDE_ADVISOR
test_summary
;;
smoke-test-dispatch-exclusion)
# Regression coverage for #840: a provider that fails the current run's
# smoke test must not be selected into probe/discover dispatch a moment later.
#
# Two things had to be true for that to hold, and each half is its own bug:
#   1. provider_smoke_test() (lib/smoke.sh) must record *which* provider
#      failed somewhere a later dispatch decision can see.
#   2. get_dispatch_strategy() (lib/embrace.sh) must actually consult that
#      record, not just `command -v <provider>`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "smoke test failures exclude providers from dispatch"

log() { :; }

WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
HOME="$TEST_TMP_DIR/home"
FAKE_BIN_DIR="$TEST_TMP_DIR/bin"
mkdir -p "$WORKSPACE_DIR" "$HOME" "$FAKE_BIN_DIR"

# ─── Part 1: provider_smoke_test's per-result tally marks failures dead ───

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/smoke.sh"

pass_count=0
fail_count=0
skip_count=0

# Simulate a provider that failed an earlier smoke test but has now recovered.
octo_quota_mark_dead "codex" 0
_smoke_tally_result "codex" "PASS"
_smoke_tally_result "gemini" "UNKNOWN:gemini-3.1-pro-preview"
_smoke_tally_result "agy" "SKIP"

test_case "_smoke_tally_result marks a failed provider quota-dead"
if octo_quota_is_dead "gemini"; then
    test_pass
else
    test_fail "gemini failed its smoke test but was not marked quota-dead"
fi

test_case "_smoke_tally_result clears a passing provider's stale dead marker"
if ! octo_quota_is_dead "codex"; then
    test_pass
else
    test_fail "codex passed its smoke test but its stale dead marker remained"
fi

test_case "successful smoke also clears stale per-provider expiry metadata"
if ! grep -q "^codex	" "$(octo_quota_dead_meta_file)" 2>/dev/null; then
    test_pass
else
    test_fail "codex passed its smoke test but stale permanent metadata remained"
fi

test_case "_smoke_tally_result does not mark a skipped provider quota-dead"
if ! octo_quota_is_dead "agy"; then
    test_pass
else
    test_fail "agy was skipped (not tested) but was marked quota-dead anyway"
fi

test_case "_smoke_tally_result tallies pass/fail/skip correctly"
if [[ "$pass_count" -eq 1 && "$fail_count" -eq 1 && "$skip_count" -eq 1 ]]; then
    test_pass
else
    test_fail "expected 1 pass / 1 fail / 1 skip, got ${pass_count}/${fail_count}/${skip_count}"
fi

# ─── Part 2: get_dispatch_strategy honors the quota-dead marker ───

cat > "$FAKE_BIN_DIR/codex" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$FAKE_BIN_DIR/gemini" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$FAKE_BIN_DIR/agy" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$FAKE_BIN_DIR/codex" "$FAKE_BIN_DIR/gemini" "$FAKE_BIN_DIR/agy"
export PATH="$FAKE_BIN_DIR:$PATH"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/embrace.sh"

# gemini "just failed" this run's smoke test; codex passed.
octo_quota_mark_dead "gemini"

OCTOPUS_DISPATCH_STRATEGY="smart"
result="$(get_dispatch_strategy "research this topic" "research")"

test_case "get_dispatch_strategy excludes a provider marked quota-dead by smoke test"
if [[ "$result" != *"gemini"* ]]; then
    test_pass
else
    test_fail "gemini was marked quota-dead but still appeared in dispatch: $result"
fi

test_case "get_dispatch_strategy still selects a provider that is not quota-dead"
if [[ "$result" == *"codex"* ]]; then
    test_pass
else
    test_fail "codex is healthy and on PATH but was excluded from dispatch: $result"
fi

full_result="$(OCTOPUS_DISPATCH_STRATEGY=full get_dispatch_strategy "unused" "unused")"

test_case "get_dispatch_strategy (full) also excludes a quota-dead provider"
if [[ "$full_result" != *"gemini"* && "$full_result" == *"codex"* ]]; then
    test_pass
else
    test_fail "full strategy did not exclude quota-dead gemini while keeping codex: $full_result"
fi

octo_quota_mark_dead "agy"
minimal_result="$(OCTOPUS_DISPATCH_STRATEGY=minimal get_dispatch_strategy "unused" "unused")"

test_case "get_dispatch_strategy (minimal) falls through dead Google seats to codex"
if [[ "$minimal_result" == *"codex"* && "$minimal_result" != *"gemini"* && "$minimal_result" != *"agy"* ]]; then
    test_pass
else
    test_fail "minimal strategy did not fall through dead gemini/agy seats to codex: $minimal_result"
fi

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
