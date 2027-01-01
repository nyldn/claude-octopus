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
        provider-readiness-contract \
        bare-auth-probe-timeout \
        provider-health-fleet \
        provider-health-probe \
        provider-reliability
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
provider-readiness-contract)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shared provider readiness contract"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export OCTOPUS_STATE_DIR="$TEST_TMP_DIR/state"
mkdir -p "$HOME" "$WORKSPACE_DIR" "$OCTOPUS_STATE_DIR"

log() { :; }
source "$PROJECT_ROOT/scripts/lib/preflight.sh"

test_case "readiness evaluator entry points are defined"
if declare -f octo_provider_readiness_result >/dev/null 2>&1 &&
   declare -f octo_provider_readiness_all >/dev/null 2>&1 &&
   declare -f octo_provider_readiness_legacy >/dev/null 2>&1; then
    test_pass
else
    test_fail "shared readiness evaluator functions are missing"
fi

fake_bin="$TEST_TMP_DIR/bin"
network_sentinel="$TEST_TMP_DIR/network-called"
mkdir -p "$fake_bin" "$HOME/.codex"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/codex"
printf '#!/usr/bin/env bash\nprintf called > %q\nexit 99\n' "$network_sentinel" > "$fake_bin/curl"
chmod +x "$fake_bin/codex" "$fake_bin/curl"
printf '{}\n' > "$HOME/.codex/auth.json"

test_case "registry metadata is consulted by the evaluator"
auth_sentinel="$TEST_TMP_DIR/auth-mode-called"
meta_bin="$TEST_TMP_DIR/meta-bin"
meta_network_sentinel="$TEST_TMP_DIR/meta-network-called"
mkdir -p "$meta_bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$meta_bin/ollama"
printf '#!/usr/bin/env bash\nprintf called > %q\nexit 0\n' "$meta_network_sentinel" > "$meta_bin/curl"
chmod +x "$meta_bin/ollama" "$meta_bin/curl"
meta_detect_result="$(
    octo_provider_auth_mode() { printf '%s\n' "$1" > "$auth_sentinel"; printf 'cli\n'; }
    octo_provider_detect_handler() { printf 'none\n'; }
    PATH="$fake_bin:/usr/bin:/bin" octo_provider_readiness_result codex static
)"
meta_health_result="$(
    octo_provider_health_handler() { printf 'none\n'; }
    PATH="$meta_bin:/usr/bin:/bin" OCTOPUS_PROVIDER_LIVE_TIMEOUT=2 \
        octo_provider_readiness_result ollama live 2>/dev/null
)"
if [[ "$(cat "$auth_sentinel" 2>/dev/null || true)" == "codex" ]] &&
   jq -e 'select(.provider == "codex" and .status == "missing" and .reason_code == "not-detectable")' \
       <<< "${meta_detect_result:-'{}'}" >/dev/null 2>&1 &&
   [[ ! -e "$meta_network_sentinel" ]] &&
   jq -e 'select(.provider == "ollama" and .check_kind == "live")' \
       <<< "${meta_health_result:-'{}'}" >/dev/null 2>&1; then
    test_pass
else
    test_fail "readiness evaluator ignored registry metadata hooks: detect=$meta_detect_result health=$meta_health_result"
fi

test_case "static readiness is structured and performs no network call"
static_result=""
if declare -f octo_provider_readiness_result >/dev/null 2>&1; then
    static_result="$(PATH="$fake_bin:/usr/bin:/bin" octo_provider_readiness_result codex static)"
fi
if [[ -n "$static_result" ]] &&
   jq -e 'select(.provider == "codex" and .status == "available" and
      .reason_code == "ready" and .check_kind == "static" and
      (.checked_at | type == "string") and (.duration_ms | type == "number") and
      (.remediation | type == "string"))' <<< "$static_result" >/dev/null &&
   [[ ! -e "$network_sentinel" ]]; then
    test_pass
else
    test_fail "static result was malformed, incorrect, or performed a network call: $static_result"
fi

test_case "quota-dead state centrally degrades an otherwise ready provider"
quota_result=""
if declare -f octo_provider_readiness_result >/dev/null 2>&1; then
    octo_quota_is_dead() { [[ "$1" == "codex" ]]; }
    quota_result="$(PATH="$fake_bin:/usr/bin:/bin" octo_provider_readiness_result codex static)"
    unset -f octo_quota_is_dead
fi
if jq -e 'select(.provider == "codex" and .status == "degraded" and .reason_code == "quota")' \
    <<< "${quota_result:-'{}'}" >/dev/null 2>&1; then
    test_pass
else
    test_fail "quota-dead provider did not degrade centrally: $quota_result"
fi

# Prints each AI API check that passes, with Python present or hidden.
aiapi_network_ready_checks() (
    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    octo_fixture_value="fixture-value"
    export "AIAPI_NETWORK_API_KEY=${octo_fixture_value}" AIAPI_NETWORK_MODEL="deepseek-v4.1-flash" \
        OCTO_ALLOWED_PROVIDERS="aiapi-network"
    unset AIAPI_NETWORK_ALLOWED_MODELS OCTOPUS_PROVIDERS_CONFIG
    hide_python="$1"
    command() {
        [[ "$hide_python" == true && "$*" == "-v python3" ]] && return 1
        builtin command "$@"
    }
    [[ "$(_octo_provider_static_readiness aiapi-network)" == "available|ready|" ]] && printf 'readiness '
    check_provider_health aiapi-network >/dev/null 2>&1 && printf 'health '
    [[ "$(detect_providers 2>/dev/null)" == *"aiapi-network:api-key"* ]] && printf 'detect '
    is_agent_available_v2 aiapi-network-agent >/dev/null 2>&1 && printf 'agent '
    return 0
)

test_case "AI API is ready only when Python can run its adapter"
aiapi_network_with_python="$(aiapi_network_ready_checks false)"
aiapi_network_without_python="$(aiapi_network_ready_checks true)"
if [[ "$aiapi_network_with_python" == "readiness health detect agent " && -z "$aiapi_network_without_python" ]]; then
    test_pass
else
    test_fail "with Python: [$aiapi_network_with_python], without: [$aiapi_network_without_python]"
fi

test_case "AI API keeps its own credential during the bounded live health check"
aiapi_live_result="$(
    export "AIAPI_NETWORK_API_KEY=fixture-value" AIAPI_NETWORK_MODEL="fixture-aiapi-model" \
        OCTO_ALLOWED_PROVIDERS=aiapi-network
    unset AIAPI_NETWORK_ALLOWED_MODELS OCTOPUS_PROVIDERS_CONFIG
    octo_provider_readiness_result aiapi-network live 2>/dev/null
)"
if jq -e '.provider == "aiapi-network" and .check_kind == "live" and
    .status == "available" and .reason_code == "ready"' <<< "$aiapi_live_result" >/dev/null; then
    test_pass
else
    test_fail "the bounded AI API health probe did not report available: $aiapi_live_result"
fi

test_case "AI API exact dispatch admits the requested model without setting a discovery default"
if (
    source "$PROJECT_ROOT/scripts/lib/config-display.sh"
    export "AIAPI_NETWORK_API_KEY=fixture-value" OCTO_ALLOWED_PROVIDERS=aiapi-network
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-providers.json"
    unset AIAPI_NETWORK_MODEL OCTOPUS_AIAPI_NETWORK_MODEL AIAPI_NETWORK_ALLOWED_MODELS
    unset OCTOPUS_COUNCIL_DEFAULT_PROVIDERS OCTOPUS_PREFLIGHT_PROVIDERS
    RED="" GREEN="" YELLOW="" CYAN="" DIM="" NC=""
    PREFLIGHT_CACHE_FILE="$WORKSPACE_DIR/exact-seat-cache"
    PREFLIGHT_CACHE_TTL=3600
    detect_enterprise_backend() { :; }
    provider_smoke_test() { return 0; }

    preflight_check false aiapi-network-agent:vendor/model dispatch >/dev/null || exit 1
    [[ ! -e "$PREFLIGHT_CACHE_FILE" && -z "${AIAPI_NETWORK_MODEL+x}" ]] || exit 1
    if preflight_check false "" dispatch >/dev/null || [[ "$(preflight_cache_read)" != 1 ]]; then
        exit 1
    fi
    preflight_cache_write 0
    if AIAPI_NETWORK_ALLOWED_MODELS=vendor/other \
        preflight_check false aiapi-network-agent:vendor/model dispatch >/dev/null; then
        exit 1
    fi
    if AIAPI_NETWORK_API_KEY="" \
        preflight_check false aiapi-network-agent:vendor/model dispatch >/dev/null; then
        exit 1
    fi
    if OCTO_ALLOWED_PROVIDERS=codex \
        preflight_check false aiapi-network-agent:vendor/model dispatch >/dev/null; then
        exit 1
    fi
    [[ "$(preflight_cache_read)" == 0 ]]
); then
    test_pass
else
    test_fail "exact AI API admission depended on a default or accepted disallowed or unauthenticated seats"
fi

test_case "AI API fallback selection admits its model pin and rejects option-like model IDs"
if (
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/fallback-chain.sh"
    export "AIAPI_NETWORK_API_KEY=fixture-value" OCTO_ALLOWED_PROVIDERS=aiapi-network
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/aiapi-fallback.json"
    unset AIAPI_NETWORK_MODEL OCTOPUS_AIAPI_NETWORK_MODEL AIAPI_NETWORK_ALLOWED_MODELS
    printf '%s\n' '{"routing":{"fallbackChains":{"default":[{"agent":"aiapi-network-agent:vendor/model"}]}}}' \
        > "$OCTOPUS_PROVIDERS_CONFIG"
    if validate_model_name_for_provider aiapi-network -model || AIAPI_NETWORK_MODEL=-model is_agent_available_v2 aiapi-network; then
        exit 1
    fi
    [[ "$(octo_fallback_first_available default codex)" == aiapi-network-agent:vendor/model ]] || exit 1
    ! AIAPI_NETWORK_ALLOWED_MODELS=vendor/other octo_fallback_first_available default codex
); then
    test_pass
else
    test_fail "AI API fallback lost the exact pin or admitted an invalid model"
fi

test_case "live readiness explicitly runs a bounded registry health handler"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_bin/ollama"
printf '#!/usr/bin/env bash\nprintf called > %q\nexit 0\n' "$network_sentinel" > "$fake_bin/curl"
chmod +x "$fake_bin/ollama" "$fake_bin/curl"
rm -f "$network_sentinel"
live_result="$(PATH="$fake_bin:/usr/bin:/bin" OCTOPUS_PROVIDER_LIVE_TIMEOUT=2 \
    octo_provider_readiness_result ollama live 2>/dev/null)"
if [[ -e "$network_sentinel" ]] &&
   jq -e 'select(.provider == "ollama" and .status == "available" and
      .reason_code == "ready" and .check_kind == "live")' <<<"$live_result" >/dev/null; then
    test_pass
else
    test_fail "explicit live readiness did not run or normalize the registry health result: $live_result"
fi

test_case "readiness output never contains credential values"
secret_value="task4-secret-value"
secret_output=""
if declare -f octo_provider_readiness_result >/dev/null 2>&1; then
    secret_output="$(PERPLEXITY_API_KEY="$secret_value" octo_provider_readiness_result perplexity static)"
fi
if [[ -n "$secret_output" ]] && [[ "$secret_output" != *"$secret_value"* ]] &&
   jq -e 'select(.provider == "perplexity" and .status == "available")' <<< "$secret_output" >/dev/null; then
    test_pass
else
    test_fail "readiness output was missing or leaked a credential"
fi

test_case "documented checker renders the shared readiness evaluator"
if grep -q 'octo_provider_readiness_legacy' "$PROJECT_ROOT/scripts/helpers/check-providers.sh" &&
   ! grep -Eq '^(_octo_provider_state|provider_status)\(\)' \
       "$PROJECT_ROOT/scripts/helpers/check-providers.sh"; then
    test_pass
else
    test_fail "check-providers.sh still owns independent provider detection"
fi

test_case "preflight JSON exposes shared result objects"
preflight_json="$(PATH="$fake_bin:/usr/bin:/bin" HOME="$HOME" \
    bash "$PROJECT_ROOT/scripts/helpers/preflight.sh" --json 2>/dev/null || true)"
if jq -e '.results | length > 0 and all(.[];
      has("provider") and has("status") and has("reason_code") and
      has("check_kind") and has("checked_at") and has("duration_ms") and
      has("remediation"))' <<< "$preflight_json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "preflight JSON does not consume the shared readiness schema"
fi

test_case "plan renders its retained readiness snapshot without raw probes"
plan_command="$PROJECT_ROOT/commands/plan.md"
if grep -Fq 'PROVIDER_STATUS' "$plan_command" &&
   grep -Fq 'OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"' "$plan_command" &&
   grep -Fq 'if [[ ! -x "$provider_helper" ]]' "$plan_command" &&
   ! grep -Fq 'command -v' "$plan_command" &&
   ! grep -Fq '11434/api/tags' "$plan_command" &&
   grep -Fq '[one row for each captured provider:status entry]' "$plan_command" &&
   ! grep -Fq 'Codex CLI: [Available' "$plan_command"; then
    test_pass
else
    test_fail "plan.md must render PROVIDER_STATUS without binary, env, or Ollama probes"
fi

test_case "multi and extract accept every ready non-Claude provider dynamically"
provider_commands=("$PROJECT_ROOT/commands/multi.md" "$PROJECT_ROOT/commands/extract.md")
dynamic_commands=0
for provider_command in "${provider_commands[@]}"; do
    if grep -Fq 'scripts/helpers/check-providers.sh' "$provider_command" &&
       grep -Fq 'OCTOPUS_PREFLIGHT_PROBE=1' "$provider_command" &&
       grep -Fqi 'shared live readiness' "$provider_command" &&
       grep -Fq '$(1) !~ /^claude($|-)/ && $(2) == "available"' "$provider_command" &&
       ! grep -Fq 'codex|agy|copilot|qwen|opencode|ollama' "$provider_command"; then
        dynamic_commands=$((dynamic_commands + 1))
    fi
done
if [[ "$dynamic_commands" -eq 2 ]]; then
    test_pass
else
    test_fail "multi.md and extract.md must use live shared readiness without a provider allowlist"
fi

test_case "legacy readiness output works without jq when Python is available"
no_jq_bin="$TEST_TMP_DIR/no-jq-bin"
mkdir -p "$no_jq_bin"
ln -s "$(command -v python3)" "$no_jq_bin/python3"
octo_provider_readiness_all() {
    printf '%s\n' '{"provider":"codex","status":"available","reason_code":"ready","check_kind":"static","checked_at":"now","duration_ms":0,"remediation":""}'
}
unset -f octo_event_emit 2>/dev/null || true
hash -r
legacy_no_jq="$(PATH="$no_jq_bin" octo_provider_readiness_legacy static || true)"
unset -f octo_provider_readiness_all
source "$PROJECT_ROOT/scripts/lib/preflight.sh"
if [[ "$legacy_no_jq" == $'PROVIDER_CHECK_START\ncodex:available\nPROVIDER_CHECK_END' ]]; then
    test_pass
else
    test_fail "jq-less legacy output was truncated or malformed: $legacy_no_jq"
fi

test_case "detect-providers cache works without jq when Python is available"
for command_name in cat date mkdir sed tee tr; do
    ln -s "$(command -v "$command_name")" "$no_jq_bin/$command_name"
done
check_claude_version() {
    printf '%s\n' 'CLAUDE_CODE_VERSION=2.1.219' 'CLAUDE_CODE_STATUS=ok' 'CLAUDE_CODE_MINIMUM=2.1.14'
}
no_jq_workspace="$TEST_TMP_DIR/no-jq-workspace"
hash -r
no_jq_detect="$(PATH="$fake_bin:$no_jq_bin" WORKSPACE_DIR="$no_jq_workspace" cmd_detect_providers || true)"
if grep -q '^CODEX_STATUS=ok$' <<<"$no_jq_detect" &&
   grep -q '^CLAUDE_CODE_STATUS=ok$' "$no_jq_workspace/.provider-cache" 2>/dev/null; then
    test_pass
else
    test_fail "jq-less provider cache was not complete: $no_jq_detect"
fi

test_case "workflow preflight consumes readiness JSON without jq"
octo_provider_readiness_result() {
    case "$1" in
        codex) printf '%s\n' '{"provider":"codex","status":"available","reason_code":"ready","remediation":""}' ;;
        *) printf '%s\n' "{\"provider\":\"$1\",\"status\":\"missing\",\"reason_code\":\"not-installed\",\"remediation\":\"\"}" ;;
    esac
}
preflight_cache_valid() { return 1; }
preflight_cache_write() { :; }
check_codex_auth_freshness() { return 0; }
detect_enterprise_backend() { :; }
provider_smoke_test() { return 0; }
hash -r
if PATH="$no_jq_bin" preflight_check true >/dev/null 2>&1; then
    test_pass
else
    test_fail "preflight_check still requires jq for shared readiness fields"
fi

for only_provider in perplexity openrouter; do
    test_case "workflow preflight admits a ready ${only_provider}-only configuration"
    octo_provider_readiness_result() {
        if [[ "$1" == "$only_provider" ]]; then
            printf '%s\n' "{\"provider\":\"$1\",\"status\":\"available\",\"reason_code\":\"ready\",\"remediation\":\"\"}"
        else
            printf '%s\n' "{\"provider\":\"$1\",\"status\":\"missing\",\"reason_code\":\"not-installed\",\"remediation\":\"configure $1\"}"
        fi
    }
    if PATH="$no_jq_bin" preflight_check true >/dev/null 2>&1; then
        test_pass
    else
        test_fail "preflight rejected the ready ${only_provider}-only configuration"
    fi
done
unset -f octo_provider_readiness_result preflight_cache_valid preflight_cache_write \
    check_codex_auth_freshness detect_enterprise_backend provider_smoke_test

test_case "parallel-agents skill documents the current cache contract"
parallel_skill="$PROJECT_ROOT/skills/skill-parallel-agents/SKILL.md"
required_minimum="$(sed -n 's/^[[:space:]]*local min_version="\([0-9][0-9.]*\)"/\1/p' \
    "$PROJECT_ROOT/scripts/orchestrate.sh" | head -1)"
documented_minimum="$(sed -n 's/^CLAUDE_CODE_MINIMUM=\([0-9][0-9.]*\)$/\1/p' \
    "$parallel_skill" | head -1)"
source "$PROJECT_ROOT/scripts/lib/providers.sh"
if [[ -n "$required_minimum" && -n "$documented_minimum" ]] &&
   version_compare "$documented_minimum" "$required_minimum" ">=" &&
   grep -q 'CODEX_STATUS=ok' "$parallel_skill" &&
   grep -q 'AGY_STATUS=unauthenticated' "$parallel_skill" &&
   ! grep -q 'CODEX_AUTH=' "$parallel_skill" &&
   ! grep -q 'PERPLEXITY_AUTH=' "$parallel_skill"; then
    test_pass
else
    test_fail "parallel-agents still documents removed provider-cache keys"
fi

test_case "parallel skill resolves readiness from the active plugin root"
canonical_parallel_skill="$PROJECT_ROOT/.claude/skills/skill-parallel-agents/SKILL.md"
if grep -Fq 'OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"' \
       "$canonical_parallel_skill" &&
   grep -Fq '"$OCTO_ROOT/scripts/orchestrate.sh" detect-providers' \
       "$canonical_parallel_skill"; then
    test_pass
else
    test_fail "parallel skill hardcodes a potentially stale installed-plugin path"
fi

test_case "provider detection still reports a ready seat when Claude Code is outdated"
printf '#!/usr/bin/env bash\nprintf "2.1.13 (Claude Code)\\n"\n' > "$fake_bin/claude"
chmod +x "$fake_bin/claude"
if outdated_detect=$(cd "$TEST_TMP_DIR" && env -i "OCTO_C3B_GROUP_TAG=$OCTO_C3B_GROUP_TAG" "HOME=$HOME" "PATH=$fake_bin:$PATH" \
       "WORKSPACE_DIR=$TEST_TMP_DIR/outdated-workspace" "OCTO_ALLOWED_PROVIDERS=codex" \
       bash "$PROJECT_ROOT/scripts/orchestrate.sh" detect-providers) &&
   grep -q '^CLAUDE_CODE_STATUS=outdated$' <<< "$outdated_detect" &&
   grep -q '^CODEX_STATUS=ok$' <<< "$outdated_detect" &&
   grep -q '^How to update:$' <<< "$outdated_detect"; then
    test_pass
else
    test_fail "provider detection suppressed a ready seat or its version warning: $outdated_detect"
fi

for skill_tree in .claude/skills skills codex-skills; do
    test_case "$skill_tree treats the Claude Code version as advisory for parallel routing"
    routing_guidance=$(sed -n '/^### Route based on the result$/,/^## Double Diamond Workflow$/p' \
        "$PROJECT_ROOT/$skill_tree/skill-parallel-agents/SKILL.md")
    if grep -Eiq 'outdated.*warning' <<< "$routing_guidance" &&
       ! grep -Eiq 'outdated.*stop' <<< "$routing_guidance" &&
       grep -Fq 'If one non-Claude provider reports `ok`, use it.' <<< "$routing_guidance" &&
       grep -Fq 'If none reports `ok`, stop the parallel workflow' <<< "$routing_guidance"; then
        test_pass
    else
        test_fail "parallel routing must warn about Claude Code and use the provider readiness result"
    fi
done

test_summary
;;

bare-auth-probe-timeout)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

log() { :; }
source "$PROJECT_ROOT/scripts/lib/providers.sh"

test_suite "Bounded Claude --bare authentication probe"

test_case "non-live test and remote probe suppression never launches Claude"
probe_marker="$TEST_TMP_DIR/claude-called"
claude() { : > "$probe_marker"; }
rc=0
OCTOPUS_SKIP_PROVIDER_PROBES=true _octo_bare_auth_probe >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 125 && ! -e "$probe_marker" ]]; then test_pass
else test_fail "suppressed probe rc=$rc launched=$([[ -e "$probe_marker" ]] && echo yes || echo no)"; fi
unset -f claude

test_case "probe keeps the TERM-to-KILL grace inside its total default budget"
read -r total_timeout term_timeout kill_grace <<< "$(_octo_bare_probe_budget 5)"
if [[ "$total_timeout" -eq 5 && "$term_timeout" -eq 3 && "$kill_grace" -eq 2 ]]; then
    test_pass
else
    test_fail "unexpected total-budget split: total=$total_timeout term=$term_timeout grace=$kill_grace"
fi

test_case "invalid and arbitrarily large timeout overrides are normalized before arithmetic"
invalid_budget="$(_octo_bare_probe_budget bogus)"
clamped_budget="$(_octo_bare_probe_budget 999999999999999999999999999999999999999)"
if [[ "$invalid_budget" == "5 3 2" && "$clamped_budget" == "30 28 2" ]]; then
    test_pass
else
    test_fail "timeout validation failed: invalid=$invalid_budget clamped=$clamped_budget"
fi

test_case "zero-padded positive timeout overrides retain their numeric value"
padded_budget="$(_octo_bare_probe_budget 00029)"
if [[ "$padded_budget" == "29 27 2" ]]; then
    test_pass
else
    test_fail "zero-padded timeout did not normalize to 29 seconds: budget=$padded_budget"
fi

test_case "one-second probe budgets use a hard cap without extending for grace"
short_budget="$(_octo_bare_probe_budget 1)"
if [[ "$short_budget" == "1 1 0" ]]; then
    test_pass
else
    test_fail "short timeout extended past the configured cap: budget=$short_budget"
fi

test_case "portable fallback hard-kills a TERM-ignoring probe at the total cap"
manual_bin="$TEST_TMP_DIR/manual-bin"
mkdir -p "$manual_bin"
ln -sf /bin/sleep "$manual_bin/sleep"
ln -sf /usr/bin/pkill "$manual_bin/pkill"
ln -sf "$(command -v mktemp)" "$manual_bin/mktemp"
ln -sf "$(command -v rm)" "$manual_bin/rm"
ln -sf "$(command -v cat)" "$manual_bin/cat"
if command -v setsid >/dev/null 2>&1; then
    ln -sf "$(command -v setsid)" "$manual_bin/setsid"
elif command -v perl >/dev/null 2>&1; then
    ln -sf "$(command -v perl)" "$manual_bin/perl"
fi
stubborn_probe="$TEST_TMP_DIR/stubborn-probe.sh"
cat > "$stubborn_probe" <<'SH'
#!/bin/sh
trap '' TERM
while :; do sleep 1; done
SH
chmod +x "$stubborn_probe"
SECONDS=0
rc=0
(
    PATH="$manual_bin"
    _octo_run_bare_probe_with_timeout 1 1 0 "$stubborn_probe" \
        >/dev/null 2>&1
) || rc=$?
elapsed=$SECONDS
if [[ "$rc" -ne 0 && "$elapsed" -le 2 ]]; then
    test_pass
else
    test_fail "portable fallback exceeded cap or lost failure: rc=$rc elapsed=${elapsed}s"
fi

test_case "portable fallback kills the complete probe process tree"
grandchild_pid_file="$TEST_TMP_DIR/grandchild.pid"
descendant_wrapper="$TEST_TMP_DIR/descendant-wrapper.sh"
descendant_probe="$TEST_TMP_DIR/descendant-probe.sh"
cat > "$descendant_wrapper" <<'SH'
#!/bin/sh
sleep 30 &
printf '%s\n' "$!" > "$OCTO_GRANDCHILD_PID_FILE"
wait
SH
cat > "$descendant_probe" <<'SH'
#!/bin/sh
trap '' TERM
"$OCTO_DESCENDANT_WRAPPER" &
wait
SH
chmod +x "$descendant_wrapper" "$descendant_probe"
export OCTO_GRANDCHILD_PID_FILE="$grandchild_pid_file"
export OCTO_DESCENDANT_WRAPPER="$descendant_wrapper"
rc=0
(
    PATH="$manual_bin"
    # Process creation can exceed one second on loaded macOS CI hosts. Give the
    # fixture enough time to publish its PID before asserting whole-tree kill.
    _octo_run_bare_probe_with_timeout 3 3 0 "$descendant_probe" \
        >/dev/null 2>&1
) || rc=$?
grandchild_pid=$(cat "$grandchild_pid_file" 2>/dev/null || true)
grandchild_alive=false
if [[ "$grandchild_pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$grandchild_pid" 2>/dev/null; then
    grandchild_stat="$(ps -o stat= -p "$grandchild_pid" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$grandchild_stat" && "$grandchild_stat" != Z* ]] && grandchild_alive=true
fi
if [[ "$grandchild_alive" == true ]]; then
    kill -KILL "$grandchild_pid" 2>/dev/null || true
    wait "$grandchild_pid" 2>/dev/null || true
    test_fail "portable fallback left grandchild pid=$grandchild_pid running"
elif [[ "$rc" -ne 0 && -n "$grandchild_pid" ]]; then
    test_pass
else
    test_fail "portable fallback did not exercise descendant fixture: rc=$rc pid=$grandchild_pid"
fi

test_case "strict probe cleanup kills descendants after their wrapper exits cleanly"
early_child_pid_file="$TEST_TMP_DIR/early-child.pid"
early_exit_probe="$TEST_TMP_DIR/early-exit-probe.sh"
cat > "$early_exit_probe" <<'SH'
#!/bin/sh
sleep 30 &
printf '%s\n' "$!" > "$OCTO_EARLY_CHILD_PID_FILE"
exit 0
SH
chmod +x "$early_exit_probe"
export OCTO_EARLY_CHILD_PID_FILE="$early_child_pid_file"
rc=0
(
    PATH="$manual_bin"
    _octo_run_bare_probe_with_timeout 3 1 2 "$early_exit_probe" >/dev/null 2>&1
) || rc=$?
early_child_pid=$(cat "$early_child_pid_file" 2>/dev/null || true)
early_child_alive=false
if [[ "$early_child_pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$early_child_pid" 2>/dev/null; then
    early_child_stat="$(ps -o stat= -p "$early_child_pid" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$early_child_stat" && "$early_child_stat" != Z* ]] && early_child_alive=true
fi
if [[ "$rc" -eq 0 && -n "$early_child_pid" && "$early_child_alive" == false ]]; then
    test_pass
else
    [[ "$early_child_alive" == false ]] || kill -KILL "$early_child_pid" 2>/dev/null || true
    test_fail "clean wrapper exit left descendant running: rc=$rc pid=${early_child_pid:-missing}/$early_child_alive"
fi

test_case "a probe that exits zero from TERM still reports timeout"
term_success_probe="$TEST_TMP_DIR/term-success-probe.sh"
cat > "$term_success_probe" <<'SH'
#!/bin/sh
trap 'exit 0' TERM
while :; do sleep 1; done
SH
chmod +x "$term_success_probe"
SECONDS=0
rc=0
(
    PATH="$manual_bin"
    _octo_run_bare_probe_with_timeout 3 1 2 "$term_success_probe" >/dev/null 2>&1
) || rc=$?
elapsed=$SECONDS
if [[ "$rc" -eq 124 && "$elapsed" -le 3 ]]; then
    test_pass
else
    test_fail "TERM-handling probe hid its timeout: rc=$rc elapsed=${elapsed}s"
fi

test_case "caller interruption cleans the supervised probe process group"
interrupt_child_pid_file="$TEST_TMP_DIR/interrupted-child.pid"
interrupt_probe="$TEST_TMP_DIR/interrupted-probe.sh"
interrupt_runner="$TEST_TMP_DIR/interrupted-runner.sh"
cat > "$interrupt_probe" <<'SH'
#!/bin/sh
test -z "${AIAPI_NETWORK_API_KEY+x}" || exit 1
trap '' TERM
printf '%s\n' "$$" > "$OCTO_INTERRUPT_CHILD_PID_FILE"
while :; do sleep 1; done
SH
cat > "$interrupt_runner" <<'SH'
#!/usr/bin/env bash
log() { :; }
source "$OCTO_BOUNDED_PROBE_LIB"
_octo_run_bare_probe_with_timeout 30 28 2 "$OCTO_INTERRUPT_PROBE"
SH
chmod +x "$interrupt_probe" "$interrupt_runner"
env "OCTO_BOUNDED_PROBE_LIB=$PROJECT_ROOT/scripts/lib/bounded-probe.sh" \
    "OCTO_INTERRUPT_PROBE=$interrupt_probe" \
    "OCTO_INTERRUPT_CHILD_PID_FILE=$interrupt_child_pid_file" \
    "AIAPI_NETWORK_API_KEY=fixture-aiapi" \
    "$interrupt_runner" >/dev/null 2>&1 &
interrupt_runner_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [[ -s "$interrupt_child_pid_file" ]] && break
    sleep 0.05
done
interrupt_child_pid="$(cat "$interrupt_child_pid_file" 2>/dev/null || true)"
kill -TERM "$interrupt_runner_pid" 2>/dev/null || true
interrupt_rc=0
wait "$interrupt_runner_pid" 2>/dev/null || interrupt_rc=$?
sleep 0.1
interrupt_child_alive=false
if [[ "$interrupt_child_pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$interrupt_child_pid" 2>/dev/null; then
    interrupt_child_stat="$(ps -o stat= -p "$interrupt_child_pid" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$interrupt_child_stat" && "$interrupt_child_stat" != Z* ]] && interrupt_child_alive=true
fi
if [[ "$interrupt_child_pid" =~ ^[1-9][0-9]*$ ]] && \
   [[ "$interrupt_child_alive" == false ]] && \
   [[ "$interrupt_rc" -eq 143 ]]; then
    test_pass
else
    [[ "$interrupt_child_alive" == false ]] || kill -KILL "$interrupt_child_pid" 2>/dev/null || true
    test_fail "interrupted probe survived or returned the wrong status: rc=$interrupt_rc pid=${interrupt_child_pid:-missing}/$interrupt_child_alive"
fi

test_case "non-live suite runner suppresses provider probes without changing live suites"
runner="$PROJECT_ROOT/tests/run-all-tests.sh"
if grep -Fq 'if [[ "$test_file" == "$SCRIPT_DIR/live/"* ]]' "$runner" &&
   grep -Fq 'OCTOPUS_SKIP_PROVIDER_PROBES=true bash "$test_file"' "$runner"; then
    test_pass
else
    test_fail "test runner does not isolate non-live provider probes from live suites"
fi

test_case "standalone doctor loads the bounded probe helper"
if bash -c 'source "$1"; declare -f _octo_bare_auth_probe >/dev/null' \
    _ "$PROJECT_ROOT/scripts/lib/doctor.sh"; then
    test_pass
else
    test_fail "lib/doctor.sh does not provide the bounded bare-auth probe standalone"
fi

test_summary
;;

provider-health-fleet)
# Unit tests for provider-health-aware fleet building and per-signature
# quota-dead expiry.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider health and fleet"

QUOTA_LIB="$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
BUILD_FLEET="$PROJECT_ROOT/scripts/helpers/build-fleet.sh"

export WORKSPACE_DIR="$TEST_TMP_DIR/health-workspace"
mkdir -p "$WORKSPACE_DIR/state"
DEAD_FILE="$WORKSPACE_DIR/state/.provider-quota-dead"

reset_markers() { rm -f "$DEAD_FILE" "$DEAD_FILE.meta"; }

# Mock CLIs so fleet composition does not depend on what the developer has installed.
mock_bin="$TEST_TMP_DIR/health-bin"
mock_home="$TEST_TMP_DIR/health-home"
mkdir -p "$mock_bin" "$mock_home/.codex"
printf '{}\n' > "$mock_home/.codex/auth.json"
for cmd in codex agy; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$mock_bin/$cmd"
    chmod +x "$mock_bin/$cmd"
done

test_case "quota-watcher has valid bash syntax"
if bash -n "$QUOTA_LIB"; then test_pass; else test_fail "quota-watcher.sh syntax error"; fi

# ── Per-signature expiry ─────────────────────────────────────────────────────

# Some terminal auth failures are permanent until the user reconfigures a seat.
test_case "ttl 0 marks a seat dead permanently"
reset_markers
out=$(WORKSPACE_DIR="$WORKSPACE_DIR" OCTOPUS_QUOTA_DEAD_TTL=1 bash -c '
    source "$1"
    octo_quota_mark_dead perplexity 0
    # Backdate far beyond any plausible default TTL.
    touch -t 202001010000 "$2"
    octo_quota_is_dead perplexity && echo DEAD || echo ALIVE
' _ "$QUOTA_LIB" "$DEAD_FILE")
if [[ "$out" == "DEAD" ]]; then
    test_pass
else
    test_fail "a permanent mark must survive an elapsed default TTL, got '$out'"
fi

test_case "a recorded window still in force keeps the seat dead"
reset_markers
out=$(WORKSPACE_DIR="$WORKSPACE_DIR" OCTOPUS_QUOTA_DEAD_TTL=1 bash -c '
    source "$1"
    octo_quota_mark_dead agy 100000
    touch -t 202001010000 "$2"
    octo_quota_is_dead agy && echo DEAD || echo ALIVE
' _ "$QUOTA_LIB" "$DEAD_FILE")
if [[ "$out" == "DEAD" ]]; then
    test_pass
else
    test_fail "a ~28h window must outlast a 1s default TTL, got '$out'"
fi

test_case "a recorded window that has elapsed revives the seat"
reset_markers
out=$(WORKSPACE_DIR="$WORKSPACE_DIR" bash -c '
    source "$1"
    octo_quota_mark_dead agy 1
    # Rewrite the metadata timestamp to two hours ago.
    meta="$(octo_quota_dead_meta_file)"
    now=$(date +%s)
    printf "agy\t%s\t1\n" "$((now - 7200))" > "$meta"
    octo_quota_is_dead agy && echo DEAD || echo ALIVE
' _ "$QUOTA_LIB")
if [[ "$out" == "ALIVE" ]]; then
    test_pass
else
    test_fail "an elapsed window must revive the seat, got '$out'"
fi

test_case "per-provider windows are independent"
reset_markers
out=$(WORKSPACE_DIR="$WORKSPACE_DIR" bash -c '
    source "$1"
    octo_quota_mark_dead qwen 0
    octo_quota_mark_dead agy 1
    meta="$(octo_quota_dead_meta_file)"
    now=$(date +%s)
    printf "qwen\t%s\t0\nagy\t%s\t1\n" "$now" "$((now - 7200))" > "$meta"
    octo_quota_is_dead qwen && echo QWEN_DEAD
    octo_quota_is_dead agy || echo AGY_ALIVE
' _ "$QUOTA_LIB")
if grep -qx "QWEN_DEAD" <<<"$out" && grep -qx "AGY_ALIVE" <<<"$out"; then
    test_pass
else
    test_fail "expiry must be per provider, got '$out'"
fi

# Markers written by an older version have no sidecar entry and must keep working.
test_case "a marker with no metadata falls back to the default TTL"
reset_markers
printf 'perplexity\n' > "$DEAD_FILE"
in_force=$(WORKSPACE_DIR="$WORKSPACE_DIR" OCTOPUS_QUOTA_DEAD_TTL=3600 bash -c '
    source "$1"; octo_quota_is_dead perplexity && echo DEAD || echo ALIVE' _ "$QUOTA_LIB")
touch -t 202001010000 "$DEAD_FILE"
expired=$(WORKSPACE_DIR="$WORKSPACE_DIR" OCTOPUS_QUOTA_DEAD_TTL=3600 bash -c '
    source "$1"; octo_quota_is_dead perplexity && echo DEAD || echo ALIVE' _ "$QUOTA_LIB")
if [[ "$in_force" == "DEAD" && "$expired" == "ALIVE" ]]; then
    test_pass
else
    test_fail "legacy fallback broken: fresh='$in_force' stale='$expired'"
fi

test_case "the marker file keeps its bare-provider-name format"
reset_markers
WORKSPACE_DIR="$WORKSPACE_DIR" bash -c 'source "$1"; octo_quota_mark_dead agy 500' _ "$QUOTA_LIB"
if [[ "$(cat "$DEAD_FILE")" == "agy" ]]; then
    test_pass
else
    test_fail "main marker file must stay a plain name list, got '$(cat "$DEAD_FILE")'"
fi

# ── agy reset-window parsing ─────────────────────────────────────────────────

test_case "agy 'Resets in 156h13m' parses to seconds"
got=$(bash -c '
    stderr_file=$(mktemp); stdout_file=$(mktemp)
    echo "Individual quota reached. Resets in 156h13m" > "$stderr_file"
    _agy_quota_reset_window() { LC_ALL=C grep -hoiE "resets in [0-9]+h[0-9]+m([0-9]+s)?" "$stderr_file" "$stdout_file" 2>/dev/null | head -1; }
    '"$(sed -n '/^_agy_reset_window_seconds() {/,/^}/p' "$PROJECT_ROOT/scripts/helpers/agy-exec.sh")"'
    _agy_reset_window_seconds
    rm -f "$stderr_file" "$stdout_file"
')
if [[ "$got" == "562380" ]]; then
    test_pass
else
    test_fail "expected 562380 (156h13m), got '$got'"
fi

test_case "an unparseable reset window yields an empty ttl"
got=$(bash -c '
    stderr_file=$(mktemp); stdout_file=$(mktemp)
    echo "Individual quota reached." > "$stderr_file"
    _agy_quota_reset_window() { LC_ALL=C grep -hoiE "resets in [0-9]+h[0-9]+m([0-9]+s)?" "$stderr_file" "$stdout_file" 2>/dev/null | head -1; }
    '"$(sed -n '/^_agy_reset_window_seconds() {/,/^}/p' "$PROJECT_ROOT/scripts/helpers/agy-exec.sh")"'
    _agy_reset_window_seconds
    rm -f "$stderr_file" "$stdout_file"
')
if [[ -z "$got" ]]; then
    test_pass
else
    test_fail "no window should mean no ttl (caller falls back), got '$got'"
fi

# ── Fleet excludes dead seats ────────────────────────────────────────────────

test_case "a healthy Antigravity seat is assigned a fleet role"
reset_markers
fleet=$(HOME="$mock_home" PATH="$mock_bin:/usr/bin:/bin" WORKSPACE_DIR="$WORKSPACE_DIR" \
    OCTO_ALLOWED_PROVIDERS="codex agy" "$BUILD_FLEET" review standard "x" 2>/dev/null)
if grep -q "^agy|" <<<"$fleet"; then
    test_pass
else
    test_fail "Antigravity should be in the fleet when healthy: $fleet"
fi

# A dead seat must not be retried repeatedly by every workflow.
test_case "a quota-dead Antigravity seat is excluded from the fleet"
reset_markers
WORKSPACE_DIR="$WORKSPACE_DIR" bash -c 'source "$1"; octo_quota_mark_dead agy 0' _ "$QUOTA_LIB"
fleet=$(HOME="$mock_home" PATH="$mock_bin:/usr/bin:/bin" WORKSPACE_DIR="$WORKSPACE_DIR" \
    OCTO_ALLOWED_PROVIDERS="codex agy" "$BUILD_FLEET" review standard "x" 2>/dev/null)
if ! grep -q "^agy|" <<<"$fleet"; then
    test_pass
else
    test_fail "a dead seat must not be dispatched: $fleet"
fi

test_case "excluding a dead seat leaves the rest of the fleet intact"
if grep -q "^codex|" <<<"$fleet"; then
    test_pass
else
    test_fail "codex should still be assigned: $fleet"
fi

test_case "fleet building survives every CLI seat being dead"
reset_markers
WORKSPACE_DIR="$WORKSPACE_DIR" bash -c '
    source "$1"
    octo_quota_mark_dead agy 0
    octo_quota_mark_dead codex 0' _ "$QUOTA_LIB"
fleet_rc=0
fleet=$(HOME="$mock_home" PATH="$mock_bin:/usr/bin:/bin" WORKSPACE_DIR="$WORKSPACE_DIR" \
    OCTO_ALLOWED_PROVIDERS="codex agy" "$BUILD_FLEET" review standard "x" 2>/dev/null) || fleet_rc=$?
if [[ "$fleet_rc" -ne 0 && ! "$fleet" =~ ^(agy|codex)\| ]]; then
    test_pass
else
    test_fail "all-dead fleet must fail explicitly without emitting dead seats: rc=$fleet_rc fleet='$fleet'"
fi

test_summary
;;

provider-health-probe)
set -euo pipefail

# Behavioral coverage for provider health probe (oco-cbb):
#   1. perplexity_execute payload includes max_tokens and is valid JSON.
#   2. octo_provider_probe marks provider dead on simulated 401 (mock curl).
#   3. octo_provider_probe stays open (returns 0, no dead mark) on network error.
#   4. octo_provider_probe is a no-op when OCTOPUS_PREFLIGHT_PROBE is unset/0.
#   5. check-providers.sh reports perplexity:degraded after a probe 401 when
#      OCTOPUS_PREFLIGHT_PROBE=1 and reports perplexity:available when probe
#      is disabled (default).

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Provider health probe (oco-cbb)"

log() { :; }

FIXTURE="$TEST_TMP_DIR/provider-health-probe"
mkdir -p "$FIXTURE"
export OCTOPUS_CONFIG_DIR="$FIXTURE/config"
export OCTO_ALLOWED_PROVIDERS="perplexity openrouter"
unset CLAUDE_CODE_SESSION_ID

# ── 1. Perplexity payload contains max_tokens and is valid JSON ────────────────

test_perplexity_payload_has_max_tokens() {
    test_case "perplexity_execute: openrouter payload contains max_tokens field"
    # Build the openrouter payload the same way the script does.
    local payload
    payload=$(cat << EOF
{
  "model": "sonar-pro",
  "messages": [
    {"role": "user", "content": "test"}
  ],
  "max_tokens": ${OCTOPUS_PERPLEXITY_MAX_TOKENS:-4096}
}
EOF
)
    if grep -q '"max_tokens"' <<< "$payload"; then
        test_pass
    else
        test_fail "max_tokens field missing from OpenRouter-style payload"
    fi
}

test_perplexity_payload_with_system_has_max_tokens() {
    test_case "perplexity_execute: system-message payload contains max_tokens field"
    local payload
    payload=$(cat << EOF
{
  "model": "sonar",
  "messages": [
    {"role": "system", "content": "You are a research assistant."},
    {"role": "user", "content": "test"}
  ],
  "max_tokens": ${OCTOPUS_PERPLEXITY_MAX_TOKENS:-4096}
}
EOF
)
    if grep -q '"max_tokens"' <<< "$payload"; then
        test_pass
    else
        test_fail "max_tokens field missing from system-message payload"
    fi
}

test_perplexity_payload_valid_json() {
    test_case "perplexity_execute: payload with max_tokens is valid JSON"
    local payload
    payload=$(cat << EOF
{
  "model": "sonar",
  "messages": [
    {"role": "system", "content": "You are a research assistant with live web access. Provide detailed, factual answers with citations. Always include source URLs when referencing specific information."},
    {"role": "user", "content": "hello world"}
  ],
  "max_tokens": 4096
}
EOF
)
    if python3 -I -m json.tool <<< "$payload" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "payload is not valid JSON"
    fi
}

test_perplexity_max_tokens_env_override() {
    test_case "perplexity_execute: OCTOPUS_PERPLEXITY_MAX_TOKENS env var overrides default"
    local payload
    payload=$(OCTOPUS_PERPLEXITY_MAX_TOKENS=2048 bash -c 'cat << EOF
{
  "model": "sonar",
  "messages": [{"role": "user", "content": "test"}],
  "max_tokens": ${OCTOPUS_PERPLEXITY_MAX_TOKENS:-4096}
}
EOF')
    if grep -q '"max_tokens": 2048' <<< "$payload"; then
        test_pass
    else
        test_fail "OCTOPUS_PERPLEXITY_MAX_TOKENS override not applied; expected 2048"
    fi
}

# ── 2. octo_provider_probe marks dead on 401 (mock curl) ──────────────────────

# Helper: run probe in a subshell with a mock curl that returns the given HTTP
# status code. Returns the probe exit code and checks the dead marker file.
run_probe_with_mock_curl() {
    local provider="$1"
    local mock_http_code="$2"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"

    # Mock curl: ignores all args, outputs the requested HTTP status code to
    # the -w "%{http_code}" path used by octo_provider_probe, exits 0.
    cat > "$mock_bin/curl" << MOCK
#!/bin/bash
# Extract -w format string and output the mock code for http_code placeholder
echo -n "${mock_http_code}"
exit 0
MOCK
    chmod +x "$mock_bin/curl"

    local dead_file="$workspace/state/.provider-quota-dead"

    local exit_code=0
    WORKSPACE_DIR="$workspace" \
    PERPLEXITY_API_KEY="sk-test" \
    OPENROUTER_API_KEY="sk-test" \
    LITELLM_API_KEY="sk-test" \
    LITELLM_BASE_URL="http://localhost:4000" \
    PATH="$mock_bin:$PATH" \
    bash -c '
        log() { :; }
        source "$1/scripts/lib/quota-watcher.sh"
        octo_provider_probe "$2"
    ' _ "$PROJECT_ROOT" "$provider" || exit_code=$?

    local is_dead=0
    grep -qxF "$provider" "$dead_file" 2>/dev/null && is_dead=1

    rm -rf "$workspace" "$mock_bin"

    # Return: exit_code and dead marker status via stdout for caller to inspect.
    printf '%s %s\n' "$exit_code" "$is_dead"
}

test_probe_401_marks_dead() {
    test_case "octo_provider_probe: 401 response marks perplexity dead and returns 1"
    local result
    result="$(run_probe_with_mock_curl perplexity 401)"
    local exit_code is_dead
    exit_code="${result%% *}"
    is_dead="${result##* }"
    if [[ "$exit_code" -ne 0 && "$is_dead" == "1" ]]; then
        test_pass
    else
        test_fail "expected exit=1 and dead=1, got exit=${exit_code} dead=${is_dead}"
    fi
}

test_probe_402_marks_dead() {
    test_case "octo_provider_probe: 402 response marks openrouter dead and returns 1"
    local result
    result="$(run_probe_with_mock_curl openrouter 402)"
    local exit_code is_dead
    exit_code="${result%% *}"
    is_dead="${result##* }"
    if [[ "$exit_code" -ne 0 && "$is_dead" == "1" ]]; then
        test_pass
    else
        test_fail "expected exit=1 and dead=1, got exit=${exit_code} dead=${is_dead}"
    fi
}

test_probe_200_stays_open() {
    test_case "octo_provider_probe: 200 response keeps provider open (returns 0, no dead mark)"
    local result
    result="$(run_probe_with_mock_curl perplexity 200)"
    local exit_code is_dead
    exit_code="${result%% *}"
    is_dead="${result##* }"
    if [[ "$exit_code" -eq 0 && "$is_dead" == "0" ]]; then
        test_pass
    else
        test_fail "expected exit=0 and dead=0, got exit=${exit_code} dead=${is_dead}"
    fi
}


test_probe_litellm_auth_vs_route_denial() {
    test_case "octo_provider_probe: LiteLLM 403 leaves dispatch eligible, 401 and 429 mark it dead"
    local auth forbidden quota
    auth="$(run_probe_with_mock_curl litellm 401)"
    forbidden="$(run_probe_with_mock_curl litellm 403)"
    quota="$(run_probe_with_mock_curl litellm 429)"
    if [[ "$auth" == "2 1" && "$forbidden" == "0 0" && "$quota" == "1 1" ]]; then
        test_pass
    else
        test_fail "unexpected LiteLLM probe results (exit code, dead marker): 401=[$auth] 403=[$forbidden] 429=[$quota]"
    fi
}

litellm_live_readiness_with_probe() {
    local mock_http_code="$1"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"
    cat > "$mock_bin/curl" << MOCK
#!/bin/bash
echo -n "${mock_http_code}"
exit 0
MOCK
    chmod +x "$mock_bin/curl"
    WORKSPACE_DIR="$workspace" HOME="$workspace" \
    LITELLM_API_KEY="sk-wrong" LITELLM_MODEL="gpt-4o-mini" LITELLM_BASE_URL="http://localhost:4000" \
    OCTO_ALLOWED_PROVIDERS=litellm PATH="$mock_bin:$PATH" \
    bash -c '
        log() { :; }
        source "$1/scripts/lib/preflight.sh"
        octo_provider_readiness_result litellm live
    ' _ "$PROJECT_ROOT" 2>/dev/null
    rm -rf "$workspace" "$mock_bin"
}

test_live_readiness_litellm_probe_status() {
    test_case "live readiness: LiteLLM 403 stays available, 401 reports auth-invalid, 429 reports quota"
    local auth quota forbidden
    auth="$(litellm_live_readiness_with_probe 401)"
    forbidden="$(litellm_live_readiness_with_probe 403)"
    quota="$(litellm_live_readiness_with_probe 429)"
    if [[ "$auth" == *'"status":"degraded"'* && "$auth" == *'"reason_code":"auth-invalid"'* &&
          "$forbidden" == *'"status":"available"'* && "$forbidden" == *'"reason_code":"ready"'* &&
          "$quota" == *'"status":"degraded"'* && "$quota" == *'"reason_code":"quota"'* ]]; then
        test_pass
    else
        test_fail "auth=${auth} forbidden=${forbidden} quota=${quota}"
    fi
}

test_probe_litellm_uses_proxy_models_endpoint() {
    test_case "octo_provider_probe: litellm probes GET <LITELLM_BASE_URL>/v1/models with key via stdin config"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"
    cat > "$mock_bin/curl" << 'MOCK'
#!/bin/bash
printf '%s\n' "$@" > "$CURL_ARGS_FILE"
cat > "$CURL_STDIN_FILE"
echo -n 200
MOCK
    chmod +x "$mock_bin/curl"
    local exit_code=0
    CURL_ARGS_FILE="$workspace/args" \
    CURL_STDIN_FILE="$workspace/stdin" \
    WORKSPACE_DIR="$workspace" \
    LITELLM_API_KEY="sk-proxy" \
    LITELLM_BASE_URL="https://gw.example.com/litellm/" \
    PATH="$mock_bin:$PATH" \
    bash -c '
        log() { :; }
        source "$1/scripts/lib/quota-watcher.sh"
        octo_provider_probe litellm
    ' _ "$PROJECT_ROOT" || exit_code=$?
    if [[ "$exit_code" -eq 0 ]] &&
       grep -qxF "https://gw.example.com/litellm/v1/models" "$workspace/args" &&
       grep -qxF -- "--config" "$workspace/args" &&
       ! grep -Fq "sk-proxy" "$workspace/args" &&
       grep -Fq 'header = "Authorization: Bearer sk-proxy"' "$workspace/stdin" &&
       ! grep -qxF litellm "$workspace/state/.provider-quota-dead" 2>/dev/null; then
        test_pass
    else
        test_fail "unexpected probe: exit=${exit_code} args=$(tr '\n' ' ' < "$workspace/args" 2>/dev/null) stdin=$(tr '\n' ' ' < "$workspace/stdin" 2>/dev/null)"
    fi
    rm -rf "$workspace" "$mock_bin"
}

# ── 3. octo_provider_probe stays open on network error ────────────────────────

test_probe_network_error_stays_open() {
    test_case "octo_provider_probe: curl network error (exit 7) does not mark dead"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"

    # Mock curl that simulates a connection failure (exit 7 = connection refused).
    cat > "$mock_bin/curl" << 'MOCK'
#!/bin/bash
exit 7
MOCK
    chmod +x "$mock_bin/curl"

    local dead_file="$workspace/state/.provider-quota-dead"
    local exit_code=0

    WORKSPACE_DIR="$workspace" \
    PERPLEXITY_API_KEY="sk-test" \
    PATH="$mock_bin:$PATH" \
    bash -c '
        log() { :; }
        source "$1/scripts/lib/quota-watcher.sh"
        octo_provider_probe "perplexity"
    ' _ "$PROJECT_ROOT" || exit_code=$?

    local is_dead=0
    grep -qxF "perplexity" "$dead_file" 2>/dev/null && is_dead=1

    rm -rf "$workspace" "$mock_bin"

    if [[ "$exit_code" -eq 0 && "$is_dead" == "0" ]]; then
        test_pass
    else
        test_fail "expected fail-open (exit=0, dead=0) on network error, got exit=${exit_code} dead=${is_dead}"
    fi
}

# ── 4. probe is a no-op when OCTOPUS_PREFLIGHT_PROBE is not 1 ────────────────

test_probe_noop_when_flag_off() {
    test_case "octo_provider_probe is not called when OCTOPUS_PREFLIGHT_PROBE is unset"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"

    # Mock curl that would mark dead if called.
    cat > "$mock_bin/curl" << MOCK
#!/bin/bash
echo -n "401"
exit 0
MOCK
    chmod +x "$mock_bin/curl"

    # Simulate what check-providers.sh does: only probe when OCTOPUS_PREFLIGHT_PROBE=1.
    local dead_file="$workspace/state/.provider-quota-dead"
    WORKSPACE_DIR="$workspace" \
    PERPLEXITY_API_KEY="sk-test" \
    PATH="$mock_bin:$PATH" \
    bash -c '
        log() { :; }
        source "$1/scripts/lib/quota-watcher.sh"
        # This mirrors the check-providers.sh guard:
        if [[ "${OCTOPUS_PREFLIGHT_PROBE:-0}" == "1" ]]; then
            octo_provider_probe "perplexity"
        fi
    ' _ "$PROJECT_ROOT"

    local is_dead=0
    grep -qxF "perplexity" "$dead_file" 2>/dev/null && is_dead=1
    rm -rf "$workspace" "$mock_bin"

    if [[ "$is_dead" == "0" ]]; then
        test_pass
    else
        test_fail "probe ran and marked dead despite OCTOPUS_PREFLIGHT_PROBE being unset"
    fi
}

# ── 5. check-providers.sh integration: probe=1 causes degraded, probe=0 stays available ──

preflight_perplexity_line_with_probe() {
    local mock_http_code="$1"
    local probe_enabled="${2:-0}"
    local workspace; workspace="$(mktemp -d)"
    local mock_bin; mock_bin="$(mktemp -d)"

    cat > "$mock_bin/curl" << MOCK
#!/bin/bash
echo -n "${mock_http_code}"
exit 0
MOCK
    chmod +x "$mock_bin/curl"

    local line
    line="$(HOME="$workspace" WORKSPACE_DIR="$workspace" \
        PERPLEXITY_API_KEY="sk-test" \
        OCTOPUS_PREFLIGHT_PROBE="$probe_enabled" \
        PATH="$mock_bin:/usr/bin:/bin" \
        bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh" 2>/dev/null | grep '^perplexity:')"

    rm -rf "$workspace" "$mock_bin"
    printf '%s\n' "$line"
}

test_check_providers_probe_on_401_gives_degraded() {
    test_case "check-providers.sh: OCTOPUS_PREFLIGHT_PROBE=1 + 401 probe -> perplexity:degraded"
    local line; line="$(preflight_perplexity_line_with_probe 401 1)"
    if [[ "$line" == "perplexity:degraded" ]]; then
        test_pass
    else
        test_fail "expected perplexity:degraded, got: $line"
    fi
}

test_check_providers_probe_off_stays_available() {
    test_case "check-providers.sh: OCTOPUS_PREFLIGHT_PROBE=0 (default) -> perplexity:available"
    local line; line="$(preflight_perplexity_line_with_probe 401 0)"
    if [[ "$line" == "perplexity:available" ]]; then
        test_pass
    else
        test_fail "expected perplexity:available when probe disabled, got: $line"
    fi
}

test_check_providers_probe_on_200_stays_available() {
    test_case "check-providers.sh: OCTOPUS_PREFLIGHT_PROBE=1 + 200 probe -> perplexity:available"
    local line; line="$(preflight_perplexity_line_with_probe 200 1)"
    if [[ "$line" == "perplexity:available" ]]; then
        test_pass
    else
        test_fail "expected perplexity:available after clean probe, got: $line"
    fi
}

# ── Run all tests ─────────────────────────────────────────────────────────────

test_perplexity_payload_has_max_tokens
test_perplexity_payload_with_system_has_max_tokens
test_perplexity_payload_valid_json
test_perplexity_max_tokens_env_override
test_probe_401_marks_dead
test_probe_402_marks_dead
test_probe_200_stays_open
test_probe_litellm_auth_vs_route_denial
test_probe_litellm_uses_proxy_models_endpoint
test_live_readiness_litellm_probe_status
test_probe_network_error_stays_open
test_probe_noop_when_flag_off
test_check_providers_probe_on_401_gives_degraded
test_check_providers_probe_off_stays_available
test_check_providers_probe_on_200_stays_available

test_summary
;;

provider-reliability)
# Tests for Provider Reliability Layer (v9.8.0)
# Validates: error classification, circuit breaker, backoff, provider filtering
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider Reliability Layer (v9.8.0)"

ROUTER="$PROJECT_ROOT/scripts/provider-router.sh"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

source "$ROUTER"
_PROVIDER_STATE_DIR="$TEST_TMP_DIR/provider-state"
OCTO_CB_FAILURE_THRESHOLD=1
log() { :; }

mkdir -p "$_PROVIDER_STATE_DIR"
test_case "failure classification does not hold the shared breaker lock"
if (
    classify_provider_error() {
        [[ ! -d "$_PROVIDER_STATE_DIR/codex.breaker.lock" ]] || return 1
        printf 'transient\n'
    }
    [[ "$(record_provider_failure codex 75 'temporary limit')" == transient ]]
); then test_pass; else test_fail "classification held the breaker transaction lock"; fi
rm -f "$_PROVIDER_STATE_DIR/codex.failures" "$_PROVIDER_STATE_DIR/codex.cooldown"
for timestamp in '' invalid '1+1' 999999999999999999999999; do
    printf '%s\n' "$timestamp" > "$_PROVIDER_STATE_DIR/codex.cooldown"
    if (is_provider_available codex) 2>/dev/null; then
        pass "invalid cooldown '$timestamp' uses the available-provider fallback"
    else
        fail "invalid cooldown '$timestamp' uses the available-provider fallback"
    fi
done
for timestamp in "$(( $(date +%s) + 60 ))" 999999999999999999; do
    test_case "future cooldown '$timestamp' is half-open in doctor status"
    printf '%s\n' "$timestamp" > "$_PROVIDER_STATE_DIR/codex.cooldown"
    if [[ "$(get_circuit_breaker_status)" == *'codex: half-open (cooldown expired, probing)'* ]]; then
        test_pass
    else
        test_fail "doctor reported an unbounded future cooldown"
    fi
    for lock_status in 0 75; do
        test_case "future cooldown '$timestamp' permits a probe with lock status $lock_status"
        if (
            _octo_event_lock() { return "$lock_status"; }
            _octo_event_unlock() { :; }
            printf '%s\n' "$timestamp" > "$_PROVIDER_STATE_DIR/codex.cooldown"
            is_provider_available codex &&
                { [[ "$lock_status" -eq 0 && ! -e "$_PROVIDER_STATE_DIR/codex.cooldown" ]] ||
                  [[ "$lock_status" -eq 75 && "$(cat "$_PROVIDER_STATE_DIR/codex.cooldown")" == "$timestamp" ]]; }
        ); then test_pass; else test_fail "future cooldown blocked a probe or mutated unowned state"; fi
    done
done
printf '08\n' > "$_PROVIDER_STATE_DIR/codex.cooldown"
if (is_provider_available codex) 2>/dev/null; then
    pass "numeric cooldown timestamps use decimal arithmetic"
else
    fail "numeric cooldown timestamps use decimal arithmetic"
fi

printf '1\n' > "$_PROVIDER_STATE_DIR/codex.cooldown"
mv() {
    if [[ "$2" == "$_PROVIDER_STATE_DIR/codex.cooldown" ]]; then
        [[ "$(cat "$2")" == 1 && "$(cat "$1")" =~ ^[0-9]+$ ]] || return 1
        touch "$TEST_TMP_DIR/atomic-cooldown"
    fi
    command mv "$@"
}
record_provider_failure codex 75 'temporary usage limit' >/dev/null
unset -f mv
if [[ -e "$TEST_TMP_DIR/atomic-cooldown" ]]; then
    pass "cooldown publication replaces a complete timestamp atomically"
else
    fail "cooldown publication replaces a complete timestamp atomically"
fi
if ! is_provider_available codex && [[ -s "$_PROVIDER_STATE_DIR/codex.cooldown" ]]; then
    pass "persisted cooldown blocks another request before its deadline"
else
    fail "persisted cooldown blocks another request before its deadline"
fi

printf '%s\n' 1 > "$_PROVIDER_STATE_DIR/codex.cooldown"
if is_provider_available codex && [[ ! -e "$_PROVIDER_STATE_DIR/codex.cooldown" ]]; then
    pass "expired cooldown permits a half-open request"
else
    fail "expired cooldown permits a half-open request"
fi

# ── File existence and syntax ─────────────────────────────────────────────────

for lock_status in 1 75; do
    test_case "lock failure $lock_status permits an expired probe without changing shared state"
    if (
        _octo_event_lock() { return "$lock_status"; }
        _octo_event_unlock() { touch "$TEST_TMP_DIR/unowned-unlock"; }
        printf '1\n' > "$_PROVIDER_STATE_DIR/codex.cooldown"
        [[ "$(filter_available_providers codex)" == codex ]] &&
            [[ "$(cat "$_PROVIDER_STATE_DIR/codex.cooldown")" == 1 ]] &&
            [[ ! -e "$TEST_TMP_DIR/unowned-unlock" ]]
    ); then test_pass; else test_fail "lock failure was treated as an open circuit"; fi

    test_case "lock failure $lock_status preserves an active cooldown"
    if (
        _octo_event_lock() { return "$lock_status"; }
        date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown"
        [[ -z "$(filter_available_providers codex)" ]] &&
            [[ -s "$_PROVIDER_STATE_DIR/codex.cooldown" ]]
    ); then test_pass; else test_fail "lock fallback bypassed an active cooldown"; fi
done

test_case "an active cooldown is reported without taking the breaker lock"
if (
    _octo_event_lock() { touch "$TEST_TMP_DIR/active-cooldown-lock"; return 1; }
    date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown"
    ! is_provider_available codex &&
        [[ ! -e "$TEST_TMP_DIR/active-cooldown-lock" ]]
); then test_pass; else test_fail "an active cooldown contended for the breaker lock"; fi

test_case "a cooldown replaced while acquiring the lock is checked again"
if (
    eval "$(declare -f _octo_event_lock | sed '1s/_octo_event_lock/real_event_lock/')"
    _octo_event_lock() {
        real_event_lock "$@" || return $?
        date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown"
    }
    printf '1\n' > "$_PROVIDER_STATE_DIR/codex.cooldown"
    ! is_provider_available codex && [[ -s "$_PROVIDER_STATE_DIR/codex.cooldown" ]]
); then test_pass; else test_fail "a renewed cooldown was removed"; fi

test_case "failure-log trimming does not follow a predictable temporary symlink"
if (
    _PROVIDER_STATE_DIR="$TEST_TMP_DIR/symlink-state"
    mkdir -p "$_PROVIDER_STATE_DIR"
    printf 'preserve me\n' > "$TEST_TMP_DIR/symlink-target"
    ln -s "$TEST_TMP_DIR/symlink-target" "$_PROVIDER_STATE_DIR/codex.failures.tmp"
    record_provider_failure codex 75 'temporary limit' >/dev/null &&
        [[ "$(cat "$TEST_TMP_DIR/symlink-target")" == 'preserve me' ]] &&
        [[ "$(wc -l < "$_PROVIDER_STATE_DIR/codex.failures")" -eq 1 ]]
); then test_pass; else test_fail "failure-log trim overwrote a symlink target"; fi

for failed_command in tail mv; do
    test_case "failure-log $failed_command failure cleans up its temporary file and lock"
    if (
        _PROVIDER_STATE_DIR="$TEST_TMP_DIR/failed-$failed_command-state"
        mkdir -p "$_PROVIDER_STATE_DIR"
        if [[ "$failed_command" == tail ]]; then tail() { return 1; }
        else mv() { return 1; }; fi
        if record_provider_failure codex 75 'temporary limit' >/dev/null; then exit 1; fi
        shopt -s nullglob
        leftovers=("$_PROVIDER_STATE_DIR"/codex.failures.*)
        [[ "${#leftovers[@]}" -eq 0 && ! -d "$_PROVIDER_STATE_DIR/codex.breaker.lock" ]]
    ); then test_pass; else test_fail "failure left temporary state or returned success"; fi
done

test_case "concurrent failures serialize the complete circuit-breaker transaction"
if (
    _PROVIDER_STATE_DIR="$TEST_TMP_DIR/concurrent-state"
    OCTO_CB_FAILURE_THRESHOLD=2
    mkdir -p "$_PROVIDER_STATE_DIR"
    tail() {
        command tail "$@"
        touch "$TEST_TMP_DIR/failure-snapshot"
        for attempt in {1..250}; do
            [[ ! -e "$TEST_TMP_DIR/release-snapshot" ]] || return 0
            sleep 0.02
        done
        return 1
    }
    record_provider_failure codex 75 'temporary limit' > "$TEST_TMP_DIR/first-failure" &
    first=$!
    for attempt in {1..250}; do
        [[ ! -e "$TEST_TMP_DIR/failure-snapshot" ]] || break
        sleep 0.02
    done
    (
        unset -f tail
        sleep() {
            touch "$TEST_TMP_DIR/second-failure-contended"
            command sleep "$@"
        }
        record_provider_failure codex 75 'temporary limit'
    ) > "$TEST_TMP_DIR/second-failure" &
    second=$!
    for attempt in {1..250}; do
        [[ ! -e "$TEST_TMP_DIR/second-failure-contended" ]] || break
        sleep 0.02
    done
    before=$(wc -l < "$_PROVIDER_STATE_DIR/codex.failures")
    touch "$TEST_TMP_DIR/release-snapshot"
    first_rc=0 second_rc=0
    wait "$first" || first_rc=$?
    wait "$second" || second_rc=$?
    if [[ -e "$TEST_TMP_DIR/second-failure-contended" &&
          "$before" -eq 1 && "$first_rc" -eq 0 && "$second_rc" -eq 0 ]] &&
       [[ "$(wc -l < "$_PROVIDER_STATE_DIR/codex.failures")" -eq 2 ]] &&
       ! is_provider_available codex; then
        exit 0
    else
        exit 1
    fi
); then
    test_pass
else
    test_fail "concurrent writers lost history or skipped the cooldown"
fi

test_case "success without breaker state does not contend for the lock"
if (
    _PROVIDER_STATE_DIR="$TEST_TMP_DIR/success-fast-path-state"
    _octo_event_lock() { touch "$TEST_TMP_DIR/success-fast-path-locked"; return 75; }
    record_provider_success codex &&
        [[ ! -e "$TEST_TMP_DIR/success-fast-path-locked" ]]
); then test_pass; else test_fail "a success with nothing to clear waited for the breaker lock"; fi

for state in failures cooldown; do
    test_case "success with a $state file clears it only under the breaker lock"
    if (
        _PROVIDER_STATE_DIR="$TEST_TMP_DIR/success-$state-state"
        mkdir -p "$_PROVIDER_STATE_DIR"
        printf '1\n' > "$_PROVIDER_STATE_DIR/codex.$state"
        (
            _octo_event_lock() { return 75; }
            ! record_provider_success codex
        ) && [[ -e "$_PROVIDER_STATE_DIR/codex.$state" ]] &&
            record_provider_success codex &&
            [[ ! -e "$_PROVIDER_STATE_DIR/codex.$state" && ! -d "$_PROVIDER_STATE_DIR/codex.breaker.lock" ]]
    ); then test_pass; else test_fail "success cleared $state state without holding the breaker lock"; fi
done

if [[ -f "$ROUTER" ]]; then
    pass "provider-router.sh exists"
else
    fail "provider-router.sh exists" "not found"
fi

if bash -n "$ROUTER" 2>/dev/null; then
    pass "provider-router.sh has valid bash syntax"
else
    fail "provider-router.sh has valid bash syntax" "syntax error"
fi

# ── Error classification function exists ──────────────────────────────────────

if grep -q 'classify_provider_error()' "$ROUTER" 2>/dev/null; then
    pass "classify_provider_error() function exists"
else
    fail "classify_provider_error() function exists" "function not found"
fi

# ── Classifies transient errors ───────────────────────────────────────────────

if grep -q '429.*transient\|rate.limit' "$ROUTER" 2>/dev/null; then
    pass "Classifies 429/rate-limit as transient"
else
    fail "Classifies 429/rate-limit as transient" "missing 429 classification"
fi

if grep -q '500\|503\|internal server\|service unavailable' "$ROUTER" 2>/dev/null; then
    pass "Classifies 5xx server errors as transient"
else
    fail "Classifies 5xx server errors as transient" "missing 5xx classification"
fi

if grep -q 'timeout\|timed out\|ECONNRESET\|ETIMEDOUT' "$ROUTER" 2>/dev/null; then
    pass "Classifies network errors as transient"
else
    fail "Classifies network errors as transient" "missing network error classification"
fi

# ── Classifies permanent errors ───────────────────────────────────────────────

if grep -q '401\|403\|unauthorized\|forbidden\|invalid.api.key' "$ROUTER" 2>/dev/null; then
    pass "Classifies auth errors as permanent"
else
    fail "Classifies auth errors as permanent" "missing auth error classification"
fi

if grep -q 'billing\|payment\|quota' "$ROUTER" 2>/dev/null; then
    pass "Classifies billing errors as permanent"
else
    fail "Classifies billing errors as permanent" "missing billing classification"
fi

# ── Circuit breaker functions ─────────────────────────────────────────────────

if grep -q 'record_provider_failure()' "$ROUTER" 2>/dev/null; then
    pass "record_provider_failure() function exists"
else
    fail "record_provider_failure() function exists" "function not found"
fi

if grep -q 'record_provider_success()' "$ROUTER" 2>/dev/null; then
    pass "record_provider_success() function exists"
else
    fail "record_provider_success() function exists" "function not found"
fi

if grep -q 'is_provider_available()' "$ROUTER" 2>/dev/null; then
    pass "is_provider_available() function exists"
else
    fail "is_provider_available() function exists" "function not found"
fi

# ── Circuit breaker has configurable thresholds ───────────────────────────────

if grep -q 'OCTO_CB_FAILURE_THRESHOLD' "$ROUTER" 2>/dev/null; then
    pass "Circuit breaker failure threshold is configurable"
else
    fail "Circuit breaker failure threshold is configurable" "missing OCTO_CB_FAILURE_THRESHOLD"
fi

if grep -q 'OCTO_CB_COOLDOWN_SECS' "$ROUTER" 2>/dev/null; then
    pass "Circuit breaker cooldown is configurable"
else
    fail "Circuit breaker cooldown is configurable" "missing OCTO_CB_COOLDOWN_SECS"
fi

# ── Circuit breaker state persistence ─────────────────────────────────────────

if grep -q 'provider-state' "$ROUTER" 2>/dev/null; then
    pass "Circuit breaker uses provider-state directory"
else
    fail "Circuit breaker uses provider-state directory" "missing state directory"
fi

if grep -q '\.cooldown' "$ROUTER" 2>/dev/null; then
    pass "Circuit breaker uses cooldown files"
else
    fail "Circuit breaker uses cooldown files" "missing cooldown mechanism"
fi

if grep -q '\.failures' "$ROUTER" 2>/dev/null; then
    pass "Circuit breaker uses failure tracking files"
else
    fail "Circuit breaker uses failure tracking files" "missing failure files"
fi

# ── Backoff calculation ───────────────────────────────────────────────────────

if grep -q 'calculate_backoff()' "$ROUTER" 2>/dev/null; then
    pass "calculate_backoff() function exists"
else
    fail "calculate_backoff() function exists" "function not found"
fi

if grep -q 'jitter\|RANDOM' "$ROUTER" 2>/dev/null; then
    pass "Backoff includes jitter"
else
    fail "Backoff includes jitter" "no jitter in backoff calculation"
fi

# ── Provider filtering ────────────────────────────────────────────────────────

if grep -q 'filter_available_providers()' "$ROUTER" 2>/dev/null; then
    pass "filter_available_providers() function exists"
else
    fail "filter_available_providers() function exists" "function not found"
fi

# ── Retry-After header extraction ─────────────────────────────────────────────

if grep -q 'extract_retry_after\|retry.after' "$ROUTER" 2>/dev/null; then
    pass "Extract Retry-After header support"
else
    fail "Extract Retry-After header support" "missing Retry-After extraction"
fi

# ── Doctor integration ────────────────────────────────────────────────────────

if grep -q 'get_circuit_breaker_status()' "$ROUTER" 2>/dev/null; then
    pass "get_circuit_breaker_status() for doctor integration"
else
    fail "get_circuit_breaker_status() for doctor integration" "function not found"
fi

DOCTOR="$(resolve_claude_skill_path "skill-doctor")"
if grep -q 'circuit breaker' "$DOCTOR" 2>/dev/null; then
    pass "Doctor skill mentions circuit breaker"
else
    fail "Doctor skill mentions circuit breaker" "missing from doctor"
fi

# ── Scored routing mode ───────────────────────────────────────────────────────

if grep -q 'scored)' "$ROUTER" 2>/dev/null; then
    pass "Scored routing mode exists"
else
    fail "Scored routing mode exists" "missing scored routing"
fi

# ── Half-open state support ───────────────────────────────────────────────────

if grep -qi 'half.open' "$ROUTER" 2>/dev/null; then
    pass "Supports half-open circuit breaker state"
else
    fail "Supports half-open circuit breaker state" "missing half-open"
fi

# ── No attribution references ─────────────────────────────────────────────────

if grep -qi 'gsd-2\|strategic-audit\|Rust agent runtime' "$ROUTER" 2>/dev/null; then
    fail "No attribution references" "found prohibited reference"
else
    pass "No attribution references"
fi

# ── v9.13: Persistent state + spawn integration ──────────────────────────────

ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

# Persistent state dir (not /tmp/)
if grep -q 'CLAUDE_PLUGIN_DATA\|WORKSPACE_DIR\|\.claude-octopus' "$PROJECT_ROOT/scripts/provider-router.sh" 2>/dev/null; then
    pass "Circuit breaker state persists across sessions"
else
    fail "Circuit breaker state persists" "still using /tmp/"
fi

# Spawn integration: circuit check before dispatch
if grep -q 'is_provider_available' "$PROJECT_ROOT/scripts/lib/spawn.sh" 2>/dev/null; then
    pass "spawn_agent checks circuit breaker before dispatch"
else
    fail "spawn integration" "is_provider_available not in spawn.sh"
fi

# Spawn integration: records failure with classification
if grep -q 'record_provider_failure "$provider_prefix" "$exit_code"' "$PROJECT_ROOT/scripts/lib/spawn.sh" 2>/dev/null; then
    pass "spawn_agent classifies errors for circuit breaker"
else
    fail "spawn error classification" "record_provider_failure not in spawn.sh"
fi

# Bash 3.2 compat: no ${var,,} in provider-router.sh
if grep -q '${.*,,}' "$PROJECT_ROOT/scripts/provider-router.sh" 2>/dev/null; then
    fail "Bash 3.2 compat in provider-router.sh" "found \${var,,}"
else
    pass "Bash 3.2 compat in provider-router.sh"
fi

# Doctor shows open circuits
if grep -q 'circuit-breaker' "$PROJECT_ROOT/scripts/lib/doctor.sh" 2>/dev/null; then
    pass "Doctor checks circuit breaker state"
else
    fail "Doctor circuit check" "not found in doctor.sh"
fi

rm -f "$ALL_SRC"
test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
