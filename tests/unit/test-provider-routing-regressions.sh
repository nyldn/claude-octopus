#!/usr/bin/env bash
# Provider, model, and routing regressions consolidated from historical suites:
#   dynamic fleet diversity (build-fleet.sh) and provider activation wiring
#   #738 OpenRouter council seat: supervisor cleanup, admission, model choice
#   #307 / v8.24 Perplexity: stdin into shell-function providers, routing, MCP
#   v9.29 role mapping, OCTOPUS_CODEX_MODEL dispatch, model configuration
#   Claude Code version comparison and detect-providers output
# Hermetic: provider admission is stubbed through OCTOPUS_PROVIDER_CHECKER and
# a fake `claude`; no codex, agy, gemini, or claude CLI is required on PATH.
# shellcheck disable=SC2034 # fixture globals are read by sourced and eval'd production functions
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider routing regressions"

export HOME="$TEST_TMP_DIR/home" TMPDIR="$TEST_TMP_DIR"
mkdir -p "$HOME"
trap 'cleanup_test_environment' EXIT
trap 'cleanup_test_environment; exit 130' INT TERM HUP

SRC="$TEST_TMP_DIR/all-src.sh"
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$SRC"
# A body runs to the next top-level function: heredocs may close with a bare `}`.
fn_body() {
    awk -v fn="$1()" 'f && /^[A-Za-z_][A-Za-z0-9_]*\(\)/ { exit } index($0, fn) == 1 { f = 1 } f { print }' "${2:-$SRC}"
}
src_has() { grep -q -- "$1" "${2:-$SRC}"; }
src_has_e() { grep -qE -- "$1" "${2:-$SRC}"; }
body_has() { grep -q -- "$2" <<< "$(fn_body "$1" "${3:-$SRC}")"; }
# check NAME COMMAND...: one test case per static contract.
check() {
    local name="$1"
    shift
    test_case "$name"
    if "$@" >/dev/null 2>&1; then test_pass; else test_fail "$name"; fi
}

for allowlist_scope in session global; do
    test_case "provider policy denies dispatch when the $allowlist_scope allowlist cannot be read"
    if (
        unset OCTO_ALLOWED_PROVIDERS CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SESSION
        export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/allowlist-$allowlist_scope"
        export OCTOPUS_SESSION_ID=allowlist-fixture
        source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
        mkdir -p "$OCTOPUS_CONFIG_DIR" || exit 1
        path="$OCTOPUS_CONFIG_DIR/provider-allowlist"
        if [[ "$allowlist_scope" == session ]]; then
            printf 'agy\n' > "$path" || exit 1
            path+=.allowlist-fixture
        fi
        printf 'codex\n' > "$path" || exit 1
        octo_provider_allowed codex && ! octo_provider_allowed agy || exit 1

        tr() {
            if [[ "${1:-}" == '\n' && "${2:-}" == ' ' ]]; then
                # Simulate a read that fails after already producing some output.
                printf 'codex '
                return 1
            fi
            command tr "$@"
        }
        if octo_provider_allowed codex || octo_provider_allowed agy; then exit 1; fi
        OCTO_ALLOWED_PROVIDERS=agy octo_provider_allowed agy || exit 1

        export -f tr
        model_config="$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"
        if bash "$model_config" providers || bash "$model_config" enable agy ||
           bash "$model_config" disable codex; then exit 1; fi
        [[ "$(cat "$path")" == codex ]]
    ); then test_pass; else test_fail "failed $allowlist_scope policy was treated as usable"; fi
done

# ════════════════════════════════════════════════════════════════════════════
# Dynamic fleet diversity. Admission is stubbed so the fleet is deterministic on
# a runner with no provider CLI installed.
# ════════════════════════════════════════════════════════════════════════════
FLEET="$PROJECT_ROOT/scripts/helpers/build-fleet.sh"
fleet_checker="$TEST_TMP_DIR/provider-checker.sh"
printf '#!/bin/sh\necho PROVIDER_CHECK_START\nfor p in codex agy claude-sdk perplexity; do echo "$p:available"; done\necho PROVIDER_CHECK_END\n' > "$fleet_checker"
chmod +x "$fleet_checker"
run_fleet() {
    OCTO_ALLOWED_PROVIDERS=codex,agy,claude-sdk,perplexity OCTOPUS_PROVIDER_CHECKER="$fleet_checker" \
        bash "$FLEET" "$@"
}
deep_fleet="$(run_fleet research deep "test prompt" 2> "$TEST_TMP_DIR/deep.err")"
quick_fleet="$(run_fleet research quick "test prompt" 2>/dev/null)"
debate_fleet="$(run_fleet debate standard "Redis vs Memcached" 2>/dev/null)"

check "fleet lines are agent|label|prompt" grep -q '^[a-z-]*|[^|]*|' <<< "$deep_fleet"
check "fleet emits FLEET_SUMMARY on stderr only" \
    bash -c 'grep -q "FLEET_SUMMARY:" "$1" && ! grep -q "FLEET_SUMMARY:" <<< "$2"' _ "$TEST_TMP_DIR/deep.err" "$deep_fleet"
test_case "deep research spans more than two providers, not only Anthropic"
deep_providers="$(cut -d'|' -f1 <<< "$deep_fleet" | sort -u)"
if [[ "$(wc -l <<< "$deep_providers" | tr -d ' ')" -gt 2 ]] && grep -qv '^claude' <<< "$deep_providers"; then
    test_pass
else
    test_fail "deep fleet providers: $(tr '\n' ' ' <<< "$deep_providers")"
fi
check "quick research uses exactly two perspectives" test "$(wc -l <<< "$quick_fleet" | tr -d ' ')" -eq 2
check "debate seats at least two distinct debater providers" \
    test "$(grep '|Debater|' <<< "$debate_fleet" | cut -d'|' -f1 | sort -u | wc -l | tr -d ' ')" -ge 2
# The review workflow is exercised by test-provider-neutral-council.sh.
check "build-fleet handles the architecture workflow" run_fleet architecture standard "test"
check "detectable provider registry covers every fleet/check-providers seat" bash -c '
    log() { :; }; source "$1/scripts/lib/provider-registry.sh"
    ids=" $(octo_provider_ids detect | tr "\n" " ") "
    for p in codex agy commandcode perplexity atlascloud claude-sdk vibe openai-compatible \
             opencode copilot qwen cursor-agent grok ollama openrouter; do
        [[ "$ids" == *" $p "* ]] || exit 1
    done' _ "$PROJECT_ROOT"
check "flow-discover references build-fleet.sh" src_has build-fleet.sh "$PROJECT_ROOT/skills/flow-discover/SKILL.md"
check "Claude flow-discover skill references build-fleet.sh" src_has build-fleet.sh "$(resolve_claude_skill_path flow-discover)"
check "skill-debate selects advisors through build-fleet.sh debate" src_has 'build-fleet.sh.*debate' "$PROJECT_ROOT/skills/skill-debate/SKILL.md"
check "no skill keeps the hardcoded four-provider fleet table" \
    bash -c '! grep -rq "agent_type.*codex, gemini, claude-sonnet, or perplexity" "$1/skills" "$1/.claude/skills"' _ "$PROJECT_ROOT"
test_case "Codex-format skills use check-providers.sh, not inline provider probes or metrics"
stale_skills=""
for skill_dir in flow-define flow-develop flow-deliver flow-spec octopus-architecture; do
    skill_file="$PROJECT_ROOT/skills/$skill_dir/SKILL.md"
    [[ -f "$skill_file" ]] || continue
    grep -q 'command -v codex.*codex_status=' "$skill_file" && stale_skills="$stale_skills $skill_dir"
done
while IFS= read -r skill_file; do
    grep -q 'update_metrics "provider" "codex"' "$skill_file" && stale_skills="$stale_skills $skill_file"
done < <({ find "$PROJECT_ROOT/skills" -mindepth 2 -maxdepth 2 -type f -name SKILL.md; PROJECT_ROOT="$PROJECT_ROOT" list_claude_skill_files; } | sort -u)
if [[ -z "$stale_skills" ]]; then test_pass; else test_fail "stale provider wiring:$stale_skills"; fi
for provider in copilot qwen opencode; do
    check "review.sh fleet includes $provider" src_has "$provider" "$PROJECT_ROOT/scripts/lib/review.sh"
done

# ════════════════════════════════════════════════════════════════════════════
# Provider activation: probe recovery, legacy dispatch, auth freshness, models.
# ════════════════════════════════════════════════════════════════════════════
ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"
AGENT_TEAMS_FUNCTION="$(fn_body should_use_agent_teams "$PROJECT_ROOT/scripts/lib/agent-sync.sh")"
check "synthesize-probe recovery command is dispatched and documented" \
    bash -c 'grep -q synthesize-probe "$1" && grep -q "synthesize-probe.*Synthesize\|synthesize-probe.*probe" "$2"' _ "$ORCH" "$SRC"
check "probe synthesis keeps a pending marker and finds the latest probe session" \
    bash -c 'grep -q "synthesis-pending\|\.marker\|synthesis.*marker" "$1" && grep -q "most.recent\|auto.detect\|latest.*probe\|sort.*-t\|ls.*-t.*probe" "$1"' _ "$ORCH"
check "should_use_agent_teams honors OCTOPUS_FORCE_LEGACY_DISPATCH and routes only Claude agents" \
    bash -c 'grep -q "FORCE_LEGACY" <<< "$1" && grep -q "is_claude_agent_type \"\$agent_type\"" <<< "$1"' _ "$AGENT_TEAMS_FUNCTION"
check "probe fan-out wraps the spawn loop in fleet_dispatch_begin and clears legacy dispatch" \
    bash -c 'grep -q "fleet_dispatch_begin" "$1" && grep -q "unset.*FORCE_LEGACY_DISPATCH\|FORCE_LEGACY_DISPATCH.*false" "$1"' _ "$SRC"
check "check_codex_auth_freshness reads token expiry, suggests codex login, and is called" \
    bash -c 'grep -q "expires_at\|expiry\|auth\.json" <<< "$1" && grep -q "codex auth\|codex login" <<< "$1" &&
             [[ "$(grep -c check_codex_auth_freshness "$2")" -ge 2 ]]' _ "$(fn_body check_codex_auth_freshness)" "$SRC"
check "Codex default and fallback resolve through codex_default_model (GPT-6.2 Sol)" \
    bash -c 'grep -A3 "^codex_default_model()" "$1" | grep -q "gpt-6\.2-sol" &&
             grep -A20 "Fallback to hard-coded defaults" "$1" | grep -A1 "codex\*)" | grep -q codex_default_model' _ "$SRC"
check "model resolution supports tier mapping and role routing" \
    bash -c 'grep -q tier_mapped_model "$1" && grep -q OCTOPUS_COST_MODE "$1" && grep -q "routing.roles" "$1"' _ "$SRC"
check "no stale gpt-5.3-codex default remains in active routing" \
    bash -c '! grep -nE "\b\"gpt-5\.3-codex\"\b" "$1" | grep -v "pricing\|cost_per\|config_template\|default_config\|select_codex_model_for_context\|#.*gpt-5\.3" | grep -q .' _ "$ORCH"
check "smart dispatch strategy seats codex and Antigravity with Sonnet" \
    bash -c 'grep -q "get_dispatch_strategy()" "$1" && grep -q "codex.*agy.*claude-sonnet\|codex,claude-sonnet" "$1" && grep -q "agy,claude-sonnet" "$1"' _ "$SRC"
check "probe synthesis admits short usable results and degrades on partial results" \
    bash -c 'grep -q probe_result_file_is_usable <<< "$2" && grep -q probe_result_file_is_usable <<< "$3" &&
             grep -A40 "^_synthesize_probe_results()" "$1" | grep -q "result_count.*-eq 1\|Proceeding with.*usable"' \
    _ "$PROJECT_ROOT/scripts/lib/heuristics.sh" "$(fn_body _synthesize_probe_results "$PROJECT_ROOT/scripts/lib/heuristics.sh")" \
    "$(fn_body build_probe_synthesis_context "$PROJECT_ROOT/scripts/lib/heuristics.sh")"
check "Agent Teams dispatch writes a result header and the legacy path captures raw output" \
    bash -c 'grep -A50 "should_use_agent_teams.*agent_type" "$1" | grep -q "Agent.*via.*Agent Teams\|result_file" &&
             grep -q "tee.*raw_output\|LEGACY PATH.*output\|legacy.*subprocess.*output\|raw_output.*result_file" "$1"' _ "$SRC"

# ════════════════════════════════════════════════════════════════════════════
# Sonnet seats in the debate, discover, define, and deliver workflows.
# ════════════════════════════════════════════════════════════════════════════
test_case "grapple_debate seats Codex, Antigravity, and Sonnet for proposals and critiques"
grapple_body="$(fn_body grapple_debate)"
grapple_gaps=""
for pattern in 'agent_b="agy"' 'agent_c="claude-sonnet"' 'sonnet_proposal=$(run_agent_sync "$agent_c"' \
               'codex_critique=$(run_agent_sync "$agent_a"' 'agy_critique=$(run_agent_sync "$agent_b"' \
               'sonnet_critique=$(run_agent_sync "$agent_c"'; do
    grep -qF "$pattern" <<< "$grapple_body" || grapple_gaps="$grapple_gaps [$pattern]"
done
grep -q 'Round 1: Generate competing proposals.*label_a.*label_b.*label_c' <<< "$grapple_body" || grapple_gaps="$grapple_gaps dry-run-labels"
grep -q 'label_a.*vs.*label_b.*vs.*label_c' <<< "$grapple_body" || grapple_gaps="$grapple_gaps summary-labels"
if [[ -z "$grapple_gaps" ]]; then test_pass; else test_fail "grapple_debate drifted:$grapple_gaps"; fi
test_case "probe_discover keeps a Sonnet seat across five perspectives and cross-synthesis"
probe_body="$(fn_body probe_discover)"
if grep -q claude-sonnet <<< "$probe_body" && grep -q Cross-Synthesis <<< "$probe_body" &&
   [[ "$(grep -c '"Analyze the problem\|"Research existing\|"Explore edge\|"Investigate technical\|"Synthesize cross' <<< "$probe_body")" -eq 5 ]]; then
    test_pass
else
    test_fail "probe_discover perspectives drifted"
fi
check "grasp_define uses Codex for the problem and Sonnet for constraints across four perspectives" \
    bash -c 'grep -q "run_agent_sync \"claude-sonnet\".*constraints" <<< "$1" && grep -q "4 perspectives" <<< "$1" &&
             grep -q "run_agent_sync \"codex\".*core problem" <<< "$1"' _ "$(fn_body grasp_define)"
check "ink_deliver runs a Sonnet quality review into the synthesis" \
    bash -c 'grep -q "run_agent_sync \"claude-sonnet\"" <<< "$1" && grep -q sonnet_review <<< "$1" && grep -q "Quality Review" <<< "$1"' \
    _ "$(fn_body ink_deliver)"
check "skill-debate keeps Claude as moderator and synthesizer" src_has 'Moderator and synthesis' "$(resolve_claude_skill_path skill-debate)"

# ════════════════════════════════════════════════════════════════════════════
# #738 OpenRouter council seat and #307 stdin into shell-function providers.
# ════════════════════════════════════════════════════════════════════════════
check "#738 heartbeat guards the supervisor timer kill and wait with || true" \
    bash -c 'grep -qF "kill -KILL -- \"-\$timer_pid\" 2>/dev/null || true" "$1" && grep -qF "wait \"\$timer_pid\" 2>/dev/null || true" "$1"' \
    _ "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
test_case "#738 run_with_timeout's in-process fallback returns a fast function's output"
seat_rc=0
seat_out=$(bash -c '
    source "$1/scripts/lib/heartbeat.sh" 2>/dev/null || exit 2
    quick_ok() { echo "seat-output"; return 0; }
    export -f quick_ok
    _cmd_is_function=true
    run_with_timeout 5 quick_ok
' _ "$PROJECT_ROOT" 2>/dev/null) || seat_rc=$?
if [[ "$seat_rc" -eq 0 && "$seat_out" == "seat-output" ]]; then test_pass; else test_fail "expected rc=0 seat-output, got rc=$seat_rc output='$seat_out'"; fi

test_case "#307 run_with_timeout preserves stdin into a background shell function"
stdin_rc=0
stdin_out=$(bash -c '
    set +m
    source "$1/scripts/lib/heartbeat.sh" 2>/dev/null || exit 2
    read_stdin() { echo "stdin:[$(cat)]"; }
    export -f read_stdin
    _cmd_is_function=true
    printf "hello world" | run_with_timeout 5 read_stdin
' _ "$PROJECT_ROOT" 2>/dev/null) || stdin_rc=$?
if [[ "$stdin_rc" -eq 0 && "$stdin_out" == "stdin:[hello world]" ]]; then test_pass; else test_fail "expected rc=0 stdin:[hello world], got rc=$stdin_rc output='$stdin_out'"; fi
check "#307 heartbeat background job inherits stdin with <&0" src_has_e '"\$@" <&0 &' "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
check "#307 OpenAI-compatible replies are read from .choices[0].message.content" \
    bash -c '! grep -q "json_extract \"\$response\" \"content\"" "$1" && [[ "$(grep -c "\.choices\[0\]\.message\.content" "$1")" -ge 2 ]]' \
    _ "$PROJECT_ROOT/scripts/lib/perplexity.sh"

no_openrouter_bin="$TEST_TMP_DIR/no-openrouter-bin"
mkdir -p "$no_openrouter_bin"
ln -sf "$(command -v jq)" "$no_openrouter_bin/jq"
council_openrouter_status() {
    (
        source "$PROJECT_ROOT/scripts/lib/council.sh"
        export "PATH=$no_openrouter_bin"
        unset OCTOPUS_COUNCIL_PROVIDER_FIXTURE OPENROUTER_API_KEY
        [[ -z "$1" ]] || export "OPENROUTER_API_KEY=$1"
        COUNCIL_PROVIDERS="openrouter"
        council_detect_providers >/dev/null 2>&1
        jq -r '.openrouter // "missing"' <<< "$COUNCIL_PROVIDER_STATUS_JSON"
    )
}
check "#738 council admits OpenRouter on OPENROUTER_API_KEY alone (no binary on PATH)" \
    test "$(council_openrouter_status test-key-not-real)" = available
check "#738 council reports OpenRouter missing without OPENROUTER_API_KEY" \
    test "$(council_openrouter_status "")" = missing

assert_openrouter_model() {
    local label="$1" mode="$2" expected="$3"
    local model_file="$TEST_TMP_DIR/openrouter-model" rc=0 actual=""
    test_case "$label"
    rm -f "$model_file"
    bash -c '
        log() { :; }
        source "$1/scripts/lib/perplexity.sh" 2>/dev/null
        unset OCTOPUS_OPENROUTER_MODEL
        unset -f resolve_octopus_model 2>/dev/null || true
        model_file="$3"
        openrouter_execute_model() { printf "%s\n" "$1" > "$model_file"; echo ok; }
        case "$2" in *resolver*) resolve_octopus_model() { echo resolver-model; } ;; esac
        case "$2" in *env*) export "OCTOPUS_OPENROUTER_MODEL=env-pinned-model" ;; esac
        get_openrouter_model() { echo table-fallback-model; }
        openrouter_execute "test prompt" general 2 "" >/dev/null
    ' _ "$PROJECT_ROOT" "$mode" "$model_file" 2>/dev/null || rc=$?
    actual="$(cat "$model_file" 2>/dev/null || true)"
    if [[ "$rc" -eq 0 && "$actual" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected rc=0 model=$expected, got rc=$rc model=$actual"
    fi
}
assert_openrouter_model "#738 openrouter_execute prefers OCTOPUS_OPENROUTER_MODEL over the resolver" env-and-resolver env-pinned-model
assert_openrouter_model "#738 openrouter_execute falls back to resolve_octopus_model" resolver resolver-model
assert_openrouter_model "#738 openrouter_execute falls back to the task-type table last" plain table-fallback-model

# ════════════════════════════════════════════════════════════════════════════
# v9.29 role mapping and agent command construction.
# ════════════════════════════════════════════════════════════════════════════
export PLUGIN_DIR="$PROJECT_ROOT"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh" 2>/dev/null || true
source "$PROJECT_ROOT/scripts/lib/agent-utils.sh" 2>/dev/null || true
source "$PROJECT_ROOT/scripts/lib/dispatch.sh" 2>/dev/null || true
migrate_provider_config() { :; }
export SUPPORTS_OPUS_4_8=true SUPPORTS_OPUS_5=true SUPPORTS_SONNET_5=true SUPPORTS_OPUS_4_7=true
unset OCTOPUS_OPUS_MODEL OCTOPUS_LEGACY_ROLES
role_is() {
    local role="$1" expected="$2" legacy="${3:-}" actual
    test_case "role mapping${legacy:+ (OCTOPUS_LEGACY_ROLES=1)}: $role -> $expected"
    if [[ -n "$legacy" ]]; then
        actual="$(OCTOPUS_LEGACY_ROLES=1 get_role_mapping "$role")"
    else
        actual="$(get_role_mapping "$role")"
    fi
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "expected $expected, got $actual"; fi
}
role_is architect claude-opus:claude-opus-5
role_is code-reviewer codex-review:gpt-6.2-sol
role_is reviewer "$(get_role_mapping code-reviewer)"
role_is security-reviewer claude-opus:claude-opus-5
role_is implementer codex:gpt-6.2-sol
role_is implementer-heavy claude-opus:claude-opus-5
role_is strategist claude-opus:claude-opus-5
role_is synthesizer claude:claude-sonnet-5
role_is architect codex:gpt-5.5 legacy
role_is security-reviewer codex-review:gpt-5.5 legacy
role_is strategist claude-opus:claude-opus-4.6 legacy
check "get_role_agent architect resolves claude-opus" test "$(get_role_agent architect)" = claude-opus
check "get_role_model code-reviewer resolves gpt-6.2-sol" test "$(get_role_model code-reviewer)" = gpt-6.2-sol
test_case "OCTOPUS_CODEX_MODEL overrides the codex-review default with a nondefault model"
review_command_default=$(
    octo_codex_installed_version() { echo 0.171.0; }
    unset OCTOPUS_CODEX_MODEL
    get_agent_command codex-review review code-reviewer
)
review_command_pinned=$(
    octo_codex_installed_version() { echo 0.171.0; }
    export "OCTOPUS_CODEX_MODEL=gpt-6.1-terra"
    get_agent_command codex-review review code-reviewer
)
if [[ "$review_command_default" == *"codex exec review --model gpt-6.2-sol"* ]] &&
   [[ "$review_command_pinned" == *"codex exec review --model gpt-6.1-terra"* ]] &&
   [[ "$review_command_pinned" != *"gpt-6.2-sol"* ]]; then
    test_pass
else
    test_fail "default=$review_command_default pinned=$review_command_pinned"
fi
for agent in perplexity perplexity-fast; do
    check "get_agent_command routes $agent to perplexity_execute" \
        bash -c '[[ "$1" == *perplexity_execute* ]]' _ "$(get_agent_command "$agent" probe researcher 2>/dev/null || true)"
done

# ════════════════════════════════════════════════════════════════════════════
# Model configuration and catalog (v7.24 #16, v8.49).
# ════════════════════════════════════════════════════════════════════════════
check "model-config command exists and is registered" \
    bash -c '[[ -f "$1/commands/model-config.md" ]] && grep -q "model-config.md" "$1/.claude-plugin/plugin.json"' _ "$PROJECT_ROOT"
for fn in get_agent_model set_provider_model reset_provider_model get_model_catalog is_known_model \
          get_model_capability list_models check_provider_health check_all_providers find_capable_fallback \
          display_session_metrics display_provider_breakdown display_per_phase_cost_table record_agent_start \
          record_agent_complete detect_project_quality_commands run_project_quality_checks cleanup_old_results \
          format_workflow_banner score_result_file rank_results_by_signals; do
    check "model/config function $fn is defined" src_has "^${fn}()"
done
for env_name in OCTOPUS_CODEX_MODEL OCTOPUS_AGY_MODEL OCTOPUS_TRACE_MODELS OCTOPUS_COMPACT_BANNERS; do
    check "$env_name is honored by the runtime" src_has "$env_name"
done
check "model cache keys are field-delimited per provider/type/phase/role" \
    bash -c 'grep -q "_\${safe_p}_A_\${safe_a}_P_\${safe_ph}_R_\${safe_r}" "$1" && ! grep -q "CACHE_\${provider}_\${agent_type}" "$1" &&
             grep -qE "safe_p=\"\\\$\{(canonical_)?provider//\[\^a-zA-Z0-9\]/_\}\"" "$1"' _ "$SRC"
check "a newer providers.json invalidates the persistent model cache" src_has 'config_file.*-nt.*persistent_cache'
check "set_provider_model clears the model cache" body_has set_provider_model 'rm -f.*persistent_cache\|rm -f.*octo-model-cache'
check "reset_provider_model clears the model cache" body_has reset_provider_model 'rm -f.*persistent_cache\|rm -f.*octo-model-cache'
check "migrate_provider_config clears the model cache" body_has migrate_provider_config 'rm -f.*_octo_cache_to_clear\|rm -f.*octo-model-cache'
check "model config writes use jq --arg through atomic_json_update" \
    bash -c 'grep -A3 "atomic_json_update.*config_file" "$1" | grep -q "\-\-arg.*p.*provider.*\-\-arg.*m.*model" &&
             [[ "$(grep -c "atomic_json_update.*config_file" "$1")" -ge 2 ]] &&
             [[ "$(grep -A45 "reset_provider_model()" "$1" | grep -c atomic_json_update)" -ge 2 ]] &&
             ! grep -A20 "set_provider_model()" "$1" | grep -q "jq.*config_file.*>.*\.tmp.*&&.*mv"' _ "$SRC"
check "migration merges config as jq data and replaces stale models with --arg" \
    bash -c 'grep -q "jq -s --arg codex_model \"\$codex_model\"" "$1" && grep -B2 -A2 "Migrating stale model" "$1" | grep -q "\-\-arg val"' _ "$SRC"
check "persistent model cache writes are injection-safe and PID-unique" \
    bash -c 'grep -q "jq --arg key.*--arg val.*persistent_cache" "$1" && grep -q "persistent_cache.*\.tmp\.\\\$\\\$" "$1"' _ "$SRC"
check "model names reject shell metacharacters; --force admits custom providers" \
    bash -c 'grep -q "shell metacharacters\|spaces.*quotes" "$1" && grep -q "\-\-force" "$1" && grep -q "custom provider\|local prox" "$1"' _ "$SRC"
check "OCTOPUS_TRACE_MODELS traces context, at least seven tiers, and the result on stderr" \
    bash -c 'grep -q "\[model-trace\] Resolving:" "$1" && [[ "$(grep -c "\[model-trace\] Tier" "$1")" -ge 7 ]] &&
             grep -q "\[model-trace\] ► Result:" "$1" && grep -q "\[model-trace\].*>&2" "$1"' _ "$SRC"
check "record_agent_complete captures actual token counts" body_has record_agent_complete actual_tokens
for model in gpt-6.2-sol gpt-6.1-terra gpt-5.6-luna agy/default claude-sonnet-5 claude-opus-5 sonar-pro gpt-6.3-astra; do
    check "model catalog lists $model" bash -c 'source "$1"; octo_model_ids | grep -Fqx "$2"' _ "$PROJECT_ROOT/scripts/lib/models.sh" "$model"
done
check "list_models supports capability filters" bash -c 'grep -A20 "list_models()" "$1" | grep -q "\-\-tools\|\-\-images\|\-\-reasoning"' _ "$SRC"
for provider in codex agy claude perplexity openrouter; do
    check "check_provider_health covers $provider" \
        bash -c 'grep -A120 "check_provider_health()" "$1" | grep -Eq "(^|[|[:space:]])$2([|)]|$)"' _ "$SRC" "$provider"
done
test_case "run_agent_sync invokes the registry health handler before dispatch"
sync_body="$(fn_body run_agent_sync)"
health_line=$(awk 'index($0, "\"$_health_handler\" \"$_provider_for_health\"") { print NR; exit }' <<< "$sync_body")
dispatch_line=$(awk 'index($0, "get_agent_command \"$agent_type\"") { print NR; exit }' <<< "$sync_body")
if grep -q octo_provider_health_handler <<< "$sync_body" && [[ "$health_line" =~ ^[0-9]+$ && "$dispatch_line" =~ ^[0-9]+$ ]] &&
   (( health_line < dispatch_line )); then test_pass; else test_fail "health=$health_line dispatch=$dispatch_line"; fi
test_case "capability-aware fallback keeps tools, images, reasoning, and context capacity"
fallback_body="$(fn_body find_capable_fallback)"
if grep -q 'req_tools.*yes.*c_tools.*yes' <<< "$fallback_body" && grep -q 'req_images.*yes.*c_images.*yes' <<< "$fallback_body" &&
   grep -q 'req_reasoning.*yes.*c_reasoning.*yes' <<< "$fallback_body" && grep -q 'c_ctx < req_ctx' <<< "$fallback_body" &&
   body_has validate_model_allowed find_capable_fallback; then test_pass; else test_fail "fallback capability checks drifted"; fi
check "1M Claude fallback skips 200K Haiku and selects claude-sonnet-5" test "$(bash -c '
    log() { :; }; source "$1/models.sh"; source "$1/dispatch.sh"; find_capable_fallback claude-opus-5 claude' _ "$PROJECT_ROOT/scripts/lib")" = claude-sonnet-5
MODEL_HELPER="$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"
check "octo-model-config.sh wires a filterable models subcommand" \
    bash -c 'grep -A5 "cmd_models()" "$1" | grep -q filter && grep -q "models) cmd_models" "$1"' _ "$MODEL_HELPER"
check "interactive model catalog lists active claude-fable-5" \
    bash -c 'bash "$1" models 2>/dev/null | grep -q "claude-fable-5.*1000K.*yes.*yes.*yes.*claude.*premium.*active"' _ "$MODEL_HELPER"
for config in package.json Cargo.toml go.mod pyproject.toml Makefile; do
    check "project quality detection covers $config" body_has detect_project_quality_commands "$config"
done
check "cleanup_old_results honors retention, keeps synthesis files, and runs from embrace" \
    bash -c 'grep -A10 "cleanup_old_results()" "$1" | grep -q OCTOPUS_RESULT_RETENTION_HOURS &&
             grep -A20 "cleanup_old_results()" "$1" | grep -q "probe-synthesis.*continue" &&
             grep -A20 "embrace_full_workflow()" "$1" | grep -q cleanup_old_results' _ "$SRC"
check "flow-develop requires lint/typecheck, commenting conventions, and CLAUDE.md suggestions" \
    bash -c 'grep -q "Lint/typecheck commands run" "$1" && grep -q "commenting conventions" "$1" &&
             { grep -q "suggest adding them" "$1" || grep -q "documented in CLAUDE.md" "$1"; }' _ "$(resolve_claude_skill_path flow-develop)"
check "flow-deliver includes a lint/typecheck quality step" src_has 'lint/typecheck' "$(resolve_claude_skill_path flow-deliver)"
HEUR="$PROJECT_ROOT/scripts/lib/heuristics.sh"
check "score_result_file weighs words, code blocks, specifics, and structure" \
    bash -c 'b="$(grep -A70 "score_result_file()" "$1")"; for f in word_count code_blocks specifics structure; do grep -q "$f" <<< "$b" || exit 1; done' _ "$HEUR"
check "rank_results_by_signals sorts descending" bash -c 'grep -A30 "rank_results_by_signals()" "$1" | grep -q "sort.*-rn"' _ "$HEUR"
check "aggregate_results ranks by the user query and annotates structured synthesis" \
    bash -c 'grep -A5 "aggregate_results()" "$1" | grep -q user_query && grep -A30 "aggregate_results()" "$1" | grep -q rank_results_by_signals &&
             b="$(grep -A120 "aggregate_results()" "$1")" && grep -q "Key Findings" <<< "$b" && grep -q minority <<< "$b" && grep -q "Quality:" <<< "$b"' _ "$HEUR"
check "probe synthesis ranks compact context and reports patterns and consensus" \
    bash -c 'grep -A140 "^_synthesize_probe_results()" "$1" | grep -q build_probe_synthesis_context &&
             grep -A80 "build_probe_synthesis_context()" "$1" | grep -q "rank_results_by_signals\|score_result_file" &&
             grep -A120 "^_synthesize_probe_results()" "$1" | grep -q "Patterns & Consensus"' _ "$HEUR"

# ════════════════════════════════════════════════════════════════════════════
# v8.24 Perplexity provider: registration, cost, probe seat, MCP detection.
# ════════════════════════════════════════════════════════════════════════════
check "AVAILABLE_AGENTS registers perplexity and perplexity-fast" \
    bash -c 'grep "AVAILABLE_AGENTS=" "$1" | grep -q "perplexity-fast" && grep "AVAILABLE_AGENTS=" "$1" | grep -q "perplexity"' _ "$SRC"
check "Perplexity defaults to sonar-pro and catalogs sonar" \
    bash -c 'grep -q "perplexity.*sonar-pro\|sonar-pro.*perplexity" "$1" && grep -q "candidates=.*sonar" "$1"' _ "$SRC"
check "perplexity_execute posts a model to api.perplexity.ai and keeps citations" \
    bash -c 'grep -q "^perplexity_execute()" "$1" && grep -q PERPLEXITY_API_KEY "$1" && grep -q "api.perplexity.ai" "$1" &&
             grep -A35 "^perplexity_execute()" "$1" | grep -q "\"model\"" && grep -q citations "$1"' _ "$SRC"
check "Perplexity is whitelisted, trust-marked, API-based, and priced" \
    bash -c 'grep -q "\"perplexity_execute\"" "$1" && grep -q "codex\*|gemini\*|perplexity\*" "$1" &&
             grep -B1 -A3 "perplexity)" "$1" | grep -q PERPLEXITY_API_KEY && grep -q "sonar-pro)" "$1" && grep -q "sonar)" "$1" &&
             grep -A3 "perplexity\*)" "$1" | grep -q PERPLEXITY_API_KEY' _ "$SRC"
check "OCTOPUS_<PROVIDER>_MODEL overrides are derived for every provider" \
    bash -c 'grep -q "OCTOPUS_.*_MODEL" "$1" && grep -q "tr.*lower.*upper.*_MODEL" "$1"' _ "$SRC"
check "probe adds a key-gated live-web Perplexity seat" \
    bash -c 'grep -B5 "probe_agents+=(\"perplexity\")" "$1" | grep -q PERPLEXITY_API_KEY && grep -q "Web Research" "$1" &&
             grep -q "live web" "$1" && grep -q "source URLs" "$1"' _ "$SRC"
MCP_DETECT="$PROJECT_ROOT/scripts/mcp-provider-detection.sh"
mcp_stub_bin="$TEST_TMP_DIR/mcp-stub-bin"
mkdir -p "$mcp_stub_bin"
printf '#!/bin/sh\nexit 1\n' > "$mcp_stub_bin/mcp"
chmod +x "$mcp_stub_bin/mcp"
check "MCP detection reports Perplexity unavailable without a key" \
    bash -c 'export PATH="$2:$PATH"; unset PERPLEXITY_API_KEY; bash "$1" detect-all cli | jq -e ".providers.perplexity == {status:\"unavailable\",emoji:\"🟣\"}"' _ "$MCP_DETECT" "$mcp_stub_bin"
check "MCP detection and banner report Perplexity with a key" \
    bash -c 'export PATH="$2:$PATH" "PERPLEXITY_API_KEY=fixture-key"; bash "$1" detect-all cli | jq -e ".providers.perplexity.status == \"available\"" &&
             bash "$1" banner cli | grep -q "🟣 Perplexity: Available" && grep "Providers:" "$1" | grep -q perplexity' _ "$MCP_DETECT" "$mcp_stub_bin"
check "state manager tracks and displays Perplexity usage" \
    bash -c 'grep -q "\"perplexity\": 0" "$1" && grep -q "Perplexity:" "$1"' _ "$PROJECT_ROOT/scripts/state-manager.sh"
check "CLAUDE.md, discover references, and embrace show the 🟣 Perplexity indicator and cost" \
    bash -c 'grep -q "🟣.*Perplexity" "$1/CLAUDE.md" && grep -q "Perplexity.*Sonar" "$1/CLAUDE.md" &&
             grep -rq "🟣.*Perplexity" "$1/skills/flow-discover" && grep -q "🟣.*Perplexity" "$1/commands/embrace.md"' _ "$PROJECT_ROOT"

# ════════════════════════════════════════════════════════════════════════════
# Claude Code version comparison and detect-providers output.
# ════════════════════════════════════════════════════════════════════════════
version_ge() { bash -c 'log() { :; }; source "$1"; version_compare "$2" "$3" ">="' _ "$PROJECT_ROOT/scripts/lib/providers.sh" "$1" "$2"; }
version_lt() { ! version_ge "$@"; }
check "version_compare: 2.1.10 >= 2.1.10" version_ge 2.1.10 2.1.10
check "version_compare: 2.1.11 >= 2.1.10" version_ge 2.1.11 2.1.10
check "version_compare: 2.1.9 < 2.1.10" version_lt 2.1.9 2.1.10
check "version_compare: 3.0.0 >= 2.1.10" version_ge 3.0.0 2.1.10
check "version_compare: 1.9.9 < 2.1.10" version_lt 1.9.9 2.1.10
check "version_compare: three-digit patch 2.1.131 >= 2.1.14" version_ge 2.1.131 2.1.14

fake_claude_dir="$TEST_TMP_DIR/fake-claude"
no_claude_dir="$TEST_TMP_DIR/no-claude-bin"
mkdir -p "$fake_claude_dir" "$no_claude_dir"
printf '#!/bin/sh\n[ "$1" = --version ] && echo "$OCTOPUS_TEST_VERSION (Claude Code)"\nexit 0\n' > "$fake_claude_dir/claude"
chmod +x "$fake_claude_dir/claude"
for util in sh bash tr sed grep awk head cut sort env; do
    util_path="$(command -v "$util" 2>/dev/null || true)"
    [[ -n "$util_path" ]] && ln -sf "$util_path" "$no_claude_dir/$util"
done
claude_version_status() {
    (
        log() { :; }
        source "$PROJECT_ROOT/scripts/lib/providers.sh"
        eval "$(sed -n '/^check_claude_version() {/,/^}/p' "$ORCH")"
        if [[ "$1" == none ]]; then
            PATH="$no_claude_dir"
        else
            export OCTOPUS_TEST_VERSION="$1"
            PATH="$fake_claude_dir:$no_claude_dir"
        fi
        check_claude_version | tr '\n' ' '
    )
}
check "Claude Code 2.1.346 satisfies the 2.1.346 minimum" \
    test "$(claude_version_status 2.1.346)" = "CLAUDE_CODE_VERSION=2.1.346 CLAUDE_CODE_STATUS=ok CLAUDE_CODE_MINIMUM=2.1.346 "
check "Claude Code 2.1.345 is reported outdated" \
    bash -c '[[ "$1" == *"CLAUDE_CODE_STATUS=outdated"* ]]' _ "$(claude_version_status 2.1.345)"
check "a missing Claude Code CLI is reported not-found" \
    bash -c '[[ "$1" == *"CLAUDE_CODE_STATUS=not-found"* ]]' _ "$(claude_version_status none)"

detect_providers_fixture() {
    (
        log() { :; }
        source "$PROJECT_ROOT/scripts/lib/preflight.sh"
        unset -f octo_event_emit 2>/dev/null || true
        fixture_version="$2" fixture_status="$3"
        check_claude_version() {
            printf '%s\n' "CLAUDE_CODE_VERSION=$fixture_version" "CLAUDE_CODE_STATUS=$fixture_status" 'CLAUDE_CODE_MINIMUM=2.1.14'
        }
        octo_provider_readiness_all() {
            printf '%s\n' '{"provider":"codex","status":"available","reason_code":"ready","check_kind":"static","checked_at":"now","duration_ms":0,"remediation":""}'
            printf '%s\n' '{"provider":"agy","status":"degraded","reason_code":"auth-missing","check_kind":"static","checked_at":"now","duration_ms":0,"remediation":""}'
        }
        WORKSPACE_DIR="$1" cmd_detect_providers
    ) 2>&1
}
detect_ws="$TEST_TMP_DIR/detect-workspace"
detect_out="$(detect_providers_fixture "$detect_ws" 2.1.284 ok)"
test_case "detect-providers checks the Claude Code version before provider readiness"
if [[ "$(head -1 <<< "$detect_out")" == "Detecting Claude Code version..." ]] &&
   grep -q '^CLAUDE_CODE_MINIMUM=2.1.14$' <<< "$detect_out" && grep -q '✓ Claude Code version:' <<< "$detect_out" &&
   grep -q '^CODEX_STATUS=ok$' <<< "$detect_out" && grep -q '^AGY_STATUS=unauthenticated$' <<< "$detect_out"; then
    test_pass
else
    test_fail "unexpected detect-providers output: $detect_out"
fi
check "detect-providers caches provider status with a timestamp" \
    bash -c 'grep -q "^CODEX_STATUS=" "$1" && grep -q "^AGY_STATUS=" "$1" && grep -q "^CACHE_TIME=" "$1"' _ "$detect_ws/.provider-cache"
check "detect-providers is idempotent across repeated runs" \
    test "$(grep '_STATUS=' <<< "$detect_out")" = "$(detect_providers_fixture "$detect_ws" 2.1.284 ok | grep '_STATUS=')"
check "an outdated Claude Code shows npm, brew, and restart guidance" \
    bash -c 'grep -q "WARNING: Claude Code is outdated" <<< "$1" && grep -q "npm update -g" <<< "$1" &&
             grep -q "brew upgrade" <<< "$1" && grep -q "restart Claude Code" <<< "$1"' _ "$(detect_providers_fixture "$detect_ws" 2.1.13 outdated)"

test_summary
