#!/usr/bin/env bash
# Workflow feature contracts consolidated from historical release suites:
#   v7.16 UX (progress verbs, progress tracking, timeout visibility)
#   v7.19 performance boundaries (output capture, partial results, caching)
#   v8.25 Dark Factory CLI, command, and skill contract
#   v8.26 settings hot-reload, doctor agents, memory delegation
#   v8.27 hardening (context reinforcement, opaque descriptions, HARD-GATE,
#         staged review, plan-mode interceptor)
#   v8.41 hook adoption, persona-agent sync, telemetry, Factory droids
# Hermetic: hooks and the orchestrator run with an isolated HOME and TMPDIR.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Workflow feature contracts"

export HOME="$TEST_TMP_DIR/home" TMPDIR="$TEST_TMP_DIR"
mkdir -p "$HOME"
trap 'cleanup_test_environment' EXIT
trap 'cleanup_test_environment; exit 130' INT TERM HUP

ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"
HOOKS_DIR="$PROJECT_ROOT/hooks"
HOOKS_JSON="$HOOKS_DIR/claude-hooks.json"
SRC="$TEST_TMP_DIR/all-src.sh"
cat "$ORCH" "$PROJECT_ROOT/scripts/lib/"*.sh > "$SRC"
src_has() { grep -q -- "$1" "${2:-$SRC}"; }
check() {
    local name="$1"
    shift
    test_case "$name"
    if "$@" >/dev/null 2>&1; then test_pass; else test_fail "$name"; fi
}
# all_in FILE PATTERN...: every BRE pattern occurs in FILE.
all_in() {
    local file="$1" pattern
    shift
    for pattern in "$@"; do grep -q -- "$pattern" "$file" || return 1; done
}

# ════════════════════════════════════════════════════════════════════════════
# v7.16 UX: active-form verbs, progress tracking, timeout visibility.
# ════════════════════════════════════════════════════════════════════════════
active_verb() {
    (
        eval "$(sed -n '/^get_active_form_verb() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/error-tracking.sh")"
        get_active_form_verb "$1" "$2"
    )
}
for case_spec in "probe other 🔍" "grasp other 🎯" "tangle other 🛠️" "ink other ✅" \
                 "probe codex 🔴" "grasp agy 🧭" "tangle claude-opus 🔵"; do
    set -- $case_spec
    check "active-form verb for $1/$2 starts with $3" bash -c '[[ "$1" == "$2"* ]]' _ "$(active_verb "$1" "$2")" "$3"
done
check "spawn_agent publishes active-form progress for the Claude task" \
    all_in "$SRC" 'get_active_form_verb.*phase.*agent_type' 'update_task_progress.*CLAUDE_TASK_ID' \
    'CLAUDE_TASK_ID="\${CLAUDE_CODE_TASK_ID:-}"' 'CLAUDE_CODE_CONTROL="\${CLAUDE_CODE_CONTROL_PIPE:-}"' \
    'TASK_PROGRESS_ENABLED.*!= "true"'
check "UX helpers are defined and initialized quietly" \
    all_in "$SRC" '^atomic_json_update()' '^validate_claude_code_task_features()' '^check_ux_dependencies()' \
    '^[[:space:]]*validate_claude_code_task_features.*2>/dev/null' '^[[:space:]]*check_ux_dependencies.*2>/dev/null' \
    '^update_task_progress()' 'lockfile.*lock'
check "progress tracking initializes, marks running/completed/failed, and summarizes" \
    all_in "$SRC" '^init_progress_tracking()' '^update_agent_status()' '^display_progress_summary()' \
    '^cleanup_old_progress_files()' 'init_progress_tracking.*discover' 'update_agent_status.*"running"' \
    'update_agent_status.*"completed"' 'update_agent_status.*"failed"' 'PROGRESS_TRACKING_ENABLED.*!= "true"' \
    'WORKFLOW SUMMARY' 'Provider Results:' 'Estimated API Cost:' 'Total Time:'
check "timeouts explain remediation and warn at 80 percent" \
    all_in "$SRC" 'TIMEOUT EXCEEDED' 'Possible solutions:' 'Increase timeout:' timeout_warning timeout_ms \
    remaining_ms 'timeout_pct.*80\|80.*timeout_pct' 'Approaching timeout' 'Timeout Guidance:'

# ════════════════════════════════════════════════════════════════════════════
# v7.19 performance boundaries.
# ════════════════════════════════════════════════════════════════════════════
check "provider output is captured through files, not a descriptor-blocking tee" \
    bash -c 'grep -q "run_with_timeout.*<.*temp_input.*>.*raw_output" "$1" && ! grep -q "tee.*raw_output" "$1" &&
             grep -q "raw_output=.*\.raw-.*\.out" "$1" && grep -q "result_size.*wc -c.*result_file" "$1"' _ "$SRC"
check "timeouts (124/143) keep partial output" \
    bash -c 'grep -q "exit_code -eq 124.*exit_code -eq 143" "$1" && grep -q "TIMEOUT - PARTIAL RESULTS" "$1"' _ "$SRC"
check "synthesis proceeds on partial usable results" \
    all_in "$SRC" 'usable_results=.*3.*-' 'file_size.*gt 500' 'Proceeding with.*usable results'
check "rich progress renders a bar and remediation-bearing errors" \
    all_in "$SRC" '^display_rich_progress()' 'bar_width=' '^enhanced_error()' \
    'probe_synthesis_no_results\|agent_spawn_failed\|result_file_empty' 'Suggested actions:\|Troubleshooting steps:'
check "Gemini identifiers route through Antigravity; no direct Gemini CLI remains" \
    bash -c '! grep -Eq "gemini-exec\.sh|@google/gemini-cli|OCTOPUS_GEMINI_MIN_VERSION|command -v gemini" "$1" &&
             ! grep -En "GEMINI_API_KEY" "$1" | grep -qvE "(_octo_unset_foreign_provider_creds|^[0-9]+:[[:space:]]*GEMINI_API_KEY$)" &&
             grep -q "gemini|gemini-fast|gemini-image|agy|agy-research|antigravity" "$1" && grep -q agy-exec.sh "$1"' _ "$SRC"
check "probe cache uses one workspace resolver, a 1-hour TTL, SHA-256 keys, and cleanup" \
    all_in "$SRC" '^octo_probe_cache_dir()' '\.cache/probe-results' 'CACHE_TTL=3600' get_cache_key 'shasum -a 256' \
    'check_cache.*cache_key' save_to_cache cleanup_cache
check "progressive synthesis starts from two results" \
    all_in "$SRC" ENABLE_PROGRESSIVE_SYNTHESIS progressive_synthesis_monitor 'min_results.*2' synthesize_probe_results_partial

# ════════════════════════════════════════════════════════════════════════════
# v8.25 Dark Factory: CLI, defaults, command, and skill contract. Pipeline
# behavior (holdout split, scoring, retries) lives in test-factory-holdout-evidence.sh.
# ════════════════════════════════════════════════════════════════════════════
factory_bin="$TEST_TMP_DIR/factory-bin"
factory_home="$TEST_TMP_DIR/factory-home"
factory_data="$TEST_TMP_DIR/factory-data"
factory_ws="$TEST_TMP_DIR/factory-ws"
factory_proj="$TEST_TMP_DIR/factory-proj"
factory_tmp="$TEST_TMP_DIR/factory-tmp"
mkdir -p "$factory_bin" "$factory_home" "$factory_data" "$factory_ws" "$factory_proj" "$factory_tmp"
printf '#!/bin/sh\n[ "$1" = --version ] && echo "2.1.132 (Claude Code)"\nexit 0\n' > "$factory_bin/claude"
chmod +x "$factory_bin/claude"
factory_cli() {
    (
        cd "$factory_proj"
        unset CLAUDE_OCTOPUS_WORKSPACE OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_DIR
        HOME="$factory_home" \
        CLAUDE_PLUGIN_DATA="$factory_data" \
        WORKSPACE_DIR="$factory_ws" \
        OCTOPUS_WORKSPACE="$factory_ws" \
        OCTOPUS_PROJECT_DIR="$factory_proj" \
        TMPDIR="$factory_tmp" \
        OCTOPUS_SKIP_PROVIDER_PROBES=true \
        PATH="$factory_bin:$PATH" \
            bash "$ORCH" factory "$@" 2>&1
    ) || true
}
check "orchestrate.sh factory --help prints Dark Factory usage" bash -c 'grep -q "Dark Factory Mode" <<< "$1"' _ "$(factory_cli --help)"
check "orchestrate.sh factory without --spec reports the missing spec" bash -c 'grep -q "Missing --spec" <<< "$1"' _ "$(factory_cli)"
check "factory parses --spec, --holdout-ratio, --max-retries, and --ci" \
    all_in "$SRC" 'factory|dark-factory)' '\-\-spec)' 'factory_spec=' '\-\-holdout-ratio)' 'factory_holdout=' \
    '\-\-max-retries)' 'factory_retries=' '\-\-ci)' 'factory_ci='
check "factory defaults: mode off, 20 percent holdout, one retry, configurable target" \
    all_in "$SRC" 'OCTOPUS_FACTORY_MODE="${OCTOPUS_FACTORY_MODE:-false}"' \
    'OCTOPUS_FACTORY_HOLDOUT_RATIO="${OCTOPUS_FACTORY_HOLDOUT_RATIO:-0.20}"' \
    'OCTOPUS_FACTORY_MAX_RETRIES="${OCTOPUS_FACTORY_MAX_RETRIES:-1}"' OCTOPUS_FACTORY_SATISFACTION_TARGET
check "factory wraps embrace autonomously and records its artifacts" \
    bash -c 'for p in "^parse_factory_spec()" "^generate_factory_scenarios()" "^split_holdout_scenarios()" "^run_holdout_tests()" \
                     "^score_satisfaction()" "^generate_factory_report()" "^factory_run()" "embrace_full_workflow.*embrace_prompt" \
                     "AUTONOMY_MODE=autonomous" "OCTOPUS_SKIP_PHASE_COST_PROMPT=true" "\.octo/factory/" session.json \
                     satisfaction-scores.json "holdout_count.*awk.*printf" scenarios-visible.md scenarios-holdout.md \
                     "holdout_count -lt 1" "step.*total.*holdout_count" "0\.40.*0\.20.*0\.25.*0\.15" \
                     "verdict.*FAIL.*retry_count.*max_retries"; do grep -q -- "$p" "$1" || exit 1; done
             grep -A60 "generate_factory_scenarios()" "$1" | grep -q run_agent_sync || exit 1
             for v in PASS WARN FAIL; do grep -Eq "verdict[[:space:]]*=[[:space:]]*\"$v\"" "$1" || exit 1; done' _ "$SRC"
check "factory command documents aliases, spec flag, cost, and pipeline" \
    bash -c 'f="$1"; grep -q "command: factory" "$f" && grep -q dark-factory "$f" && grep -qE "orchestrate[.]sh\"?[[:space:]]+factory" "$f" &&
             grep -q "\-\-spec" "$f" && grep -q "0.50-2.00 USD" "$f" && grep -q "Holdout Tests" "$f" && grep -q Satisfaction "$f"' \
    _ "$PROJECT_ROOT/commands/factory.md"
check "factory skill is enforced, gated, and cannot skip the orchestrator" \
    bash -c 'f="$1"; grep -q "execution_mode: enforced" "$f" && grep -q factory_report_exists "$f" && grep -q "STEP 8" "$f" &&
             grep -q "CANNOT skip orchestrate.sh factory" "$f" && grep -qE "orchestrate[.]sh\"?[[:space:]]+factory" "$f" &&
             grep -q build-from-spec "$f" && grep -q autonomous-build "$f"' _ "$(resolve_claude_skill_path skill-factory)"

# ════════════════════════════════════════════════════════════════════════════
# v8.26 settings hot-reload, doctor agents, memory delegation, worktree hooks.
# ════════════════════════════════════════════════════════════════════════════
check "config-change-handler hot-reloads every runtime setting" \
    all_in "$HOOKS_DIR/config-change-handler.sh" OCTOPUS_CODEX_SANDBOX OCTOPUS_MEMORY_INJECTION OCTOPUS_PERSONA_PACKS \
    OCTOPUS_WORKTREE_ISOLATION OCTOPUS_MAX_PARALLEL_AGENTS OCTOPUS_QUALITY_GATE_THRESHOLD OCTOPUS_COST_WARNINGS OCTOPUS_TOOL_POLICIES
check "doctor has an agents category documented by skill-doctor" \
    bash -c 'grep -q "^doctor_check_agents()" "$1" && grep -q "categories=.*agents" "$1" &&
             grep -qE "1[0-9] check categories" "$2" && grep -q "doctor agents" "$2"' _ "$SRC" "$(resolve_claude_skill_path skill-doctor)"
check "memory injection defers to native auto-memory for project-scoped agents" \
    bash -c '{ grep -A5 build_memory_context "$1" | head -20 | grep -q SUPPORTS_NATIVE_AUTO_MEMORY ||
               grep -B2 -A2 "native auto-memory" "$1" | grep -q "build_memory_context\|Delegating.*memory"; } &&
             grep -q _skip_mem "$1" &&
             { grep -q "agent_mem.*!=.*local.*agent_mem.*!=.*none" "$1" || grep -q "agent_mem\" != \"local\" && .*agent_mem\" != \"none\"" "$1"; }' _ "$SRC"
check "notification-style worktree replacement hooks stay retired" \
    bash -c '[[ ! -e "$1/worktree-setup.sh" && ! -e "$1/worktree-teardown.sh" ]] && ! grep -q "\"WorktreeCreate\"\|\"WorktreeRemove\"" "$2"' \
    _ "$HOOKS_DIR" "$HOOKS_JSON"

# ════════════════════════════════════════════════════════════════════════════
# v8.27 hardening.
# ════════════════════════════════════════════════════════════════════════════
check "context reinforcement is registered and fires via session-start-dispatch only for active workflows" \
    bash -c '
        [[ -x "$1/context-reinforcement.sh" ]] &&
        grep -q session-start-dispatch.sh "$2" &&
        grep -q context-reinforcement.sh "$1/session-start-dispatch.sh" || exit 1
        tmp_home="$(mktemp -d)"
        trap "rm -rf \"$tmp_home\"" EXIT
        mkdir -p "$tmp_home/.claude-octopus"
        plugin_root="$(cd "$1/.." && pwd -P)"
        ln -s "$plugin_root" "$tmp_home/.claude-octopus/plugin"
        plugin_ver="$(jq -r .version "$plugin_root/.claude-plugin/plugin.json")"
        : > "$tmp_home/.claude-octopus/.setup-complete"
        printf "{\"last_seen_version\":\"%s\"}\n" "$plugin_ver" > "$tmp_home/.claude-octopus/state.json"
        dormant_out="$(printf "{}" | env HOME="$tmp_home" CLAUDE_PLUGIN_ROOT="$plugin_root" OCTOPUS_UPDATE_STATE_DIR="$tmp_home/no-update" OCTOPUS_ACTIVE_WORKFLOW="" OCTOPUS_HOOK_PROFILE="" OCTOPUS_CONTEXT_PROFILE="" bash "$1/session-start-dispatch.sh" 2>/dev/null)" || exit 1
        [[ -z "$dormant_out" ]] || exit 1
        active_out="$(printf "{}" | env HOME="$tmp_home" CLAUDE_PLUGIN_ROOT="$plugin_root" OCTOPUS_UPDATE_STATE_DIR="$tmp_home/no-update" OCTOPUS_ACTIVE_WORKFLOW="true" OCTOPUS_HOOK_PROFILE="full" bash "$1/session-start-dispatch.sh" 2>/dev/null)" || exit 1
        [[ -n "$active_out" && "$active_out" == *"<CONTEXT-REINFORCEMENT"* ]]
    ' _ "$HOOKS_DIR" "$HOOKS_JSON"
check "plan-mode interceptor is registered and emits valid JSON" \
    bash -c '[[ -x "$1/plan-mode-interceptor.sh" ]] && grep -q "\"EnterPlanMode\"" "$2" &&
             printf "{}" | bash "$1/plan-mode-interceptor.sh" 2>/dev/null | python3 -c "import sys,json; json.load(sys.stdin)"' _ "$HOOKS_DIR" "$HOOKS_JSON"
opaque_description() {
    local skill="$1" leak="$2" description
    description="$(grep '^description:' "$(resolve_claude_skill_path "$skill")" | head -1)"
    ! grep -qiE "$leak" <<< "$description"
}
check "skill-debug description does not leak its process" opaque_description skill-debug '(phase|investigate|analyze|hypothesize|implement)'
check "skill-tdd description does not leak its process" opaque_description skill-tdd '(discipline|write.*first|failing test|red.green)'
check "skill-factory description does not leak its process" opaque_description skill-factory '(dark factory|spec.in|software.out|holdout|satisfaction)'
check "skill-deep-research description does not leak its process" opaque_description skill-deep-research '(multi.ai|parallel|cost transparency|provider)'
check "flow-parallel description does not leak its process" opaque_description flow-parallel '(team of teams|claude instances|independent|compound)'
test_case "enforced skills wrap their gates in HARD-GATE tags"
missing_gates=""
for skill in skill-debug skill-tdd skill-factory skill-verify skill-deep-research; do
    skill_file="$(resolve_claude_skill_path "$skill")"
    [[ -f "$skill_file" ]] || skill_file="$PROJECT_ROOT/skills/$skill/SKILL.md"
    grep -q '<HARD-GATE>' "$skill_file" && grep -q '</HARD-GATE>' "$skill_file" || missing_gates="$missing_gates $skill"
done
if [[ -z "$missing_gates" ]]; then test_pass; else test_fail "missing HARD-GATE:$missing_gates"; fi
check "staged review ships a two-stage skill and a command" \
    bash -c '[[ -f "$1" && -f "$2" ]] && grep -q "Stage 1" "$1" && grep -q "Stage 2" "$1"' \
    _ "$(resolve_claude_skill_path skill-staged-review)" "$PROJECT_ROOT/commands/staged-review.md"

# ════════════════════════════════════════════════════════════════════════════
# v8.41 hook adoption, persona agents, telemetry, task manager, droids.
# ════════════════════════════════════════════════════════════════════════════
check "PreCompact snapshots workflow phase, autonomy, and completed phases" \
    all_in "$HOOKS_DIR/pre-compact.sh" pre-compact-snapshot.json phase workflow autonomy completed_phases 'exit 0'
check "SessionEnd writes summary metrics, preferences, and clears the snapshot" \
    all_in "$HOOKS_DIR/session-end.sh" session-summary octopus-preferences.md autonomy pre-compact-snapshot.json 'exit 0'
check "UserPromptSubmit classifies intent without network calls" \
    bash -c 'grep -q detected_intent "$1" && grep -q "exit 0" "$1" && ! grep -q "curl\|wget\|http" "$1"' _ "$HOOKS_DIR/user-prompt-submit.sh"
check "SessionStart restores preferences from auto-memory" \
    all_in "$HOOKS_DIR/session-start-memory.sh" octopus-preferences.md autonomy restored_from_memory 'exit 0'
check "telemetry webhook is opt-in, asynchronous, and defers to native HTTP hooks" \
    bash -c '[[ -x "$1" ]] && grep -q OCTOPUS_WEBHOOK_URL "$1" && grep -q "async.*true\|&$" "$1" && grep -q SUPPORTS_HTTP_HOOKS "$1"' \
    _ "$HOOKS_DIR/telemetry-webhook.sh"
check "task manager keeps its cleanup command" bash -c '[[ -f "$1" ]] && grep -q cleanup "$1"' _ "$PROJECT_ROOT/scripts/task-manager.sh"
AGENTS_DIR="$PROJECT_ROOT/.claude/agents"
DROIDS_DIR="$PROJECT_ROOT/agents/droids"
test_case "exposed agents mirror personas with concise, valid frontmatter"
agent_gaps="" agent_count=0
for agent_file in "$AGENTS_DIR"/*.md; do
    [[ -f "$agent_file" ]] || continue
    agent_count=$((agent_count + 1))
    name=$(basename "$agent_file" .md)
    [[ -f "$PROJECT_ROOT/agents/personas/$name.md" ]] || agent_gaps="$agent_gaps $name(persona)"
    all_in "$agent_file" '^name:' '^description:' '^model:' || agent_gaps="$agent_gaps $name(frontmatter)"
    [[ "$(grep '^description:' "$agent_file" | sed 's/^description: //' | wc -c | tr -d ' ')" -le 121 ]] || agent_gaps="$agent_gaps $name(description)"
    case "$(grep '^model:' "$agent_file" | sed 's/^model: //' | tr -d ' ')" in
        opus|sonnet|inherit) ;;
        *) agent_gaps="$agent_gaps $name(model)" ;;
    esac
done
[[ "$agent_count" -ge 8 ]] || agent_gaps="$agent_gaps count=$agent_count"
for critical in security-auditor code-reviewer backend-architect debugger performance-engineer frontend-developer; do
    [[ -f "$AGENTS_DIR/$critical.md" ]] || agent_gaps="$agent_gaps $critical(missing)"
done
if [[ -z "$agent_gaps" ]]; then test_pass; else test_fail "agent definition gaps:$agent_gaps"; fi
test_case "every exposed agent has an octo- prefixed Factory droid with frontmatter"
droid_gaps=""
[[ "$(find "$DROIDS_DIR" -name '*.md' | wc -l | tr -d ' ')" -eq "$agent_count" ]] || droid_gaps="$droid_gaps count"
[[ "$(find "$DROIDS_DIR" -name '*.md' ! -name 'octo-*' | wc -l | tr -d ' ')" -eq 0 ]] || droid_gaps="$droid_gaps prefix"
for agent_file in "$AGENTS_DIR"/*.md; do
    [[ -f "$DROIDS_DIR/octo-$(basename "$agent_file")" ]] || droid_gaps="$droid_gaps octo-$(basename "$agent_file")"
done
for droid_file in "$DROIDS_DIR"/*.md; do
    all_in "$droid_file" '^name:' '^description:' '^model:' || droid_gaps="$droid_gaps $(basename "$droid_file")(frontmatter)"
done
grep -q 'agents/droids\|DROIDS_OUT' "$PROJECT_ROOT/scripts/build-factory-skills.sh" || droid_gaps="$droid_gaps generator"
if [[ -z "$droid_gaps" ]]; then test_pass; else test_fail "droid gaps:$droid_gaps"; fi

test_summary
