#!/bin/bash
set -euo pipefail

# tests/unit/test-cli-flag-after-subcommand.sh
# Regression coverage for issue #698: a global flag placed AFTER the
# subcommand (e.g. `orchestrate.sh define --timeout 540 "prompt"`) that
# isn't recognized by the late-args loop used to be silently read as the
# prompt itself, discarding the real prompt with no error. orchestrate.sh
# must now fail loud instead of running on the flag name as its task.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test_suite "CLI flags, help, debug, modes, and planning"

# Keep provider probes and user configuration outside the CLI checks.
run_orchestrate() (
    cd "$PROJECT_ROOT"
    local invocation_tmp
    mkdir -p "$group_tmp"
    invocation_tmp=$(mktemp -d "$group_tmp/invocation.XXXXXX")
    export HOME="$invocation_tmp/home" WORKSPACE_DIR="$invocation_tmp/workspace" TMPDIR="$invocation_tmp"
    export OCTOPUS_SKIP_PROVIDER_PROBES=true
    unset USER_CONFIG_FILE OCTOPUS_CONFIG_DIR OCTOPUS_DEBUG
    if [[ -n "${cli_config:-}" ]]; then export USER_CONFIG_FILE="$cli_config"; fi
    if [[ -n "${cli_debug:-}" ]]; then export OCTOPUS_DEBUG="$cli_debug"; fi
    mkdir -p "$HOME" "$WORKSPACE_DIR"
    exec bash scripts/orchestrate.sh "$@" 2>&1
)

flags_after_subcommand() {
    local group_tmp="$TEST_TMP_DIR/flags" out rc entry cmd flag GUARDED_COMMANDS

    test_case "define --timeout after subcommand fails loud instead of eating the prompt"
    out="$(run_orchestrate define --timeout 540 "REAL PROMPT HERE" --dry-run)" && rc=0 || rc=$?
    if [[ "$rc" -ne 0 && "$out" == *"looks like a flag but was read as the prompt"* ]]; then
        test_pass
    else
        test_fail "expected a loud error; got exit=$rc, output: $out"
    fi

    test_case "define --timeout after subcommand never reaches grasp_define with the flag as prompt"
    out="$(run_orchestrate define --timeout 540 "REAL PROMPT HERE" --dry-run)" || true
    if [[ "$out" != *"Would grasp: --timeout"* ]]; then
        test_pass
    else
        test_fail "flag name was silently treated as the prompt: $out"
    fi

    test_case "--timeout before the subcommand still works (unaffected)"
    out="$(run_orchestrate --timeout 540 define "REAL PROMPT HERE" --dry-run)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"Would grasp: REAL PROMPT HERE"* ]]; then
        test_pass
    else
        test_fail "expected successful dry-run with the real prompt; got exit=$rc, output: $out"
    fi

    # Table-driven coverage: every command that consumes a free-text prompt and
    # shares the vulnerable late-args loop should get the same guard. grapple and
    # probe-single are deliberately excluded — they run their own local flag
    # parsers instead of falling through to the shared late-args loop.
    GUARDED_COMMANDS=(
        "discover:--parallel 3"
        "research:--parallel 3"
        "probe:--parallel 3"
        "grasp:--timeout 540"
        "verify:--branch foo"
        "verification-only:--branch foo"
        "develop:--branch foo"
        "tangle:--branch foo"
        "deliver:--branch foo"
        "ink:--branch foo"
        "embrace:--branch foo"
        "squeeze:--branch foo"
        "red-team:--branch foo"
    )

    for entry in "${GUARDED_COMMANDS[@]}"; do
        cmd="${entry%%:*}"
        flag="${entry#*:}"
        test_case "$cmd $flag after subcommand fails loud"
        # shellcheck disable=SC2086 # deliberate split of the "flag value" pair
        out="$(run_orchestrate "$cmd" $flag "some prompt" --dry-run)" && rc=0 || rc=$?
        if [[ "$rc" -ne 0 && "$out" == *"looks like a flag but was read as the prompt"* ]]; then
            test_pass
        else
            test_fail "expected a loud error; got exit=$rc, output: $out"
        fi
    done

    test_case "define -h prints usage and is not mistaken for the flag-guard error"
    out="$(run_orchestrate define -h)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"Usage:"* && "$out" != *"looks like a flag but was read as the prompt"* ]]; then
        test_pass
    else
        test_fail "expected usage output; got exit=$rc, output: $out"
    fi

    test_case "define --help prints usage and is not mistaken for the flag-guard error"
    out="$(run_orchestrate define --help)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"Usage:"* && "$out" != *"looks like a flag but was read as the prompt"* ]]; then
        test_pass
    else
        test_fail "expected usage output; got exit=$rc, output: $out"
    fi
}

early_help() {
    local group_tmp="$TEST_TMP_DIR/help-early" lib host args argv rc expected_rc

    mkdir -p "$group_tmp"
    mkdir -p "$group_tmp/plugin/scripts/lib" "$group_tmp/home/.claude/agents"
    printf 'custom agent fixture\n' > "$group_tmp/home/.claude/agents/example.md"
    cp "$PROJECT_ROOT/scripts/orchestrate.sh" "$group_tmp/plugin/scripts/"
    for lib in usage-help provider-registry provider-policy agent-spec models plugin-root host-runtime; do
        cp "$PROJECT_ROOT/scripts/lib/$lib.sh" "$group_tmp/plugin/scripts/lib/"
    done
    for host in claude codex factory; do
        for args in '--help' '-h' 'help' '--help --full' 'help --full' 'help council' 'help discover' 'help unknown'; do
            test_case "$host $args matches the shared renderer without runtime libraries"
            read -r -a argv <<< "$args"
            rc=0; expected_rc=0
            env -i PATH="$PATH" HOME="$group_tmp/home" OCTOPUS_HOST="$host" CLAUDE_OCTOPUS_QUALITY_THRESHOLD=83 \
                bash "$group_tmp/plugin/scripts/orchestrate.sh" "${argv[@]}" > "$group_tmp/actual" 2> "$group_tmp/err" || rc=$?
            env -i PATH="$PATH" HOME="$group_tmp/home" CLAUDE_OCTOPUS_QUALITY_THRESHOLD=83 \
                bash -c 'source "$1"; shift; octopus_help_colors; octopus_help_defaults; [[ "$1" != help ]] || shift; usage "$@"' \
                "$group_tmp/plugin/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/usage-help.sh" "${argv[@]}" > "$group_tmp/expected" 2> "$group_tmp/expected-err" || expected_rc=$?
            if [[ "$rc" == "$expected_rc" ]] && cmp -s "$group_tmp/actual" "$group_tmp/expected" && cmp -s "$group_tmp/err" "$group_tmp/expected-err"; then test_pass
            else test_fail "rc=$rc expected=$expected_rc stderr=$(cat "$group_tmp/err")"; fi
        done
    done
    test_case "full help retains all three configurable/default values"
    env -i PATH="$PATH" HOME="$group_tmp/home" bash "$group_tmp/plugin/scripts/orchestrate.sh" --help --full > "$group_tmp/full"
    if grep -q 'Quality threshold (default: 75)' "$group_tmp/full" && grep -q 'Max parallel agents (default: 3)' "$group_tmp/full" && grep -q 'Timeout per task (default: 600)' "$group_tmp/full"; then test_pass; else test_fail "missing defaults"; fi
    test_case "help creates no workspace state"
    if [[ ! -e "$group_tmp/home/.claude-octopus" ]]; then test_pass; else test_fail "help initialized workspace"; fi
}

debug_mode() {
    local group_tmp="$TEST_TMP_DIR/debug" output

    local all_src="$group_tmp/orchestrate-sources.sh"
    mkdir -p "$group_tmp"
    cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$all_src"

    test_case "Debug output enabled with --debug flag"
    output=$(run_orchestrate --debug probe "test debug mode" --dry-run | sed -n '1,50p') || true
    if grep -qF -- DEBUG <<< "$output"; then test_pass; else test_fail "missing DEBUG output"; fi

    test_case "Debug output enabled with OCTOPUS_DEBUG=true"
    output=$(cli_debug=true run_orchestrate probe "test debug env" --dry-run | sed -n '1,50p') || true
    if grep -qF -- DEBUG <<< "$output"; then test_pass; else test_fail "missing DEBUG output"; fi

    test_case "No debug output without --debug"
    output=$(run_orchestrate probe "test no debug" --dry-run | sed -n '1,50p') || true
    if ! grep -qF -- DEBUG <<< "$output"; then test_pass; else test_fail "unexpected DEBUG output"; fi

    test_case "Shows agent command in debug output"
    if grep -q 'log.*DEBUG.*Command:' "$all_src"; then test_pass; else test_fail "missing DEBUG Command: log"; fi

    test_case "Shows spawn_agent debug info"
    if grep -q 'log.*DEBUG.*spawn_agent' "$all_src"; then test_pass; else test_fail "missing DEBUG spawn_agent log"; fi

    test_case "Help text mentions --debug flag"
    output=$(run_orchestrate --help)
    if grep -qF -- --debug <<< "$output"; then test_pass; else test_fail "missing --debug help"; fi
}

setup_test_config() {
    mkdir -p "$TEST_CONFIG_DIR"
}

cleanup_test_config() {
    rm -rf "$TEST_CONFIG_DIR"
}

test_dev_command_disables_knowledge_mode() {
    test_case "dev command disables knowledge mode"

    setup_test_config

    # Create config with knowledge mode enabled
    cat > "$TEST_CONFIG_FILE" << 'EOF'
version: "1.1"
created_at: "2024-01-01T00:00:00"
updated_at: "2024-01-01T00:00:00"

intent:
  primary: "general"
  all: [general]

resource_tier: "standard"
knowledge_work_mode: "true"

available_keys:
  openai: false
  gemini: false

settings:
  opus_budget: "balanced"
  default_complexity: 2
  prefer_gemini_for_analysis: false
  max_parallel_agents: 3
EOF

    # Run dev command with test config
    local output exit_code=0
    output=$(cli_config="$TEST_CONFIG_FILE" run_orchestrate dev 2>&1) || exit_code=$?

    assert_success "$exit_code" "dev command should succeed"

    # Check that mode was disabled
    local mode_value
    mode_value=$(grep "^knowledge_work_mode:" "$TEST_CONFIG_FILE" | sed 's/.*: *//' | tr -d '"') || true

    if [[ "$mode_value" == "false" ]]; then
        # Match actual output format: "Switched to 🔧 Dev Mode (forced)"
        if echo "$output" | grep -qi "Dev Mode"; then
            test_pass
        else
            test_fail "Should show Dev Mode message: $output"
        fi
    else
        test_fail "Config should have knowledge_work_mode: false, got: $mode_value"
    fi

    cleanup_test_config
}

test_km_on_enables_knowledge_mode() {
    test_case "km on command enables knowledge mode"

    setup_test_config

    # Create config with knowledge mode disabled
    cat > "$TEST_CONFIG_FILE" << 'EOF'
version: "1.1"
created_at: "2024-01-01T00:00:00"
updated_at: "2024-01-01T00:00:00"

intent:
  primary: "general"
  all: [general]

resource_tier: "standard"
knowledge_work_mode: "false"

available_keys:
  openai: false
  gemini: false

settings:
  opus_budget: "balanced"
  default_complexity: 2
  prefer_gemini_for_analysis: false
  max_parallel_agents: 3
EOF

    # Run km on command with test config
    local output exit_code=0
    output=$(cli_config="$TEST_CONFIG_FILE" run_orchestrate knowledge-mode on 2>&1) || exit_code=$?

    assert_success "$exit_code" "km on command should succeed"

    # Check that mode was enabled
    local mode_value
    mode_value=$(grep "^knowledge_work_mode:" "$TEST_CONFIG_FILE" | sed 's/.*: *//' | tr -d '"') || true

    if [[ "$mode_value" == "true" ]]; then
        # Match actual output format: "Switched to 🎓 Knowledge Mode (forced)"
        if echo "$output" | grep -qi "Knowledge Mode"; then
            test_pass
        else
            test_fail "Should show Knowledge Mode message: $output"
        fi
    else
        test_fail "Config should have knowledge_work_mode: true, got: $mode_value"
    fi

    cleanup_test_config
}

test_mode_persists_across_sessions() {
    test_case "mode setting persists across sessions"

    setup_test_config

    # Create initial config with dev mode
    cat > "$TEST_CONFIG_FILE" << 'EOF'
version: "1.1"
created_at: "2024-01-01T00:00:00"
updated_at: "2024-01-01T00:00:00"

intent:
  primary: "general"
  all: [general]

resource_tier: "standard"
knowledge_work_mode: "false"

available_keys:
  openai: false
  gemini: false

settings:
  opus_budget: "balanced"
  default_complexity: 2
  prefer_gemini_for_analysis: false
  max_parallel_agents: 3
EOF

    # Switch to knowledge mode
    cli_config="$TEST_CONFIG_FILE" run_orchestrate knowledge-mode on >/dev/null 2>&1

    # Verify persistence by checking status
    local status_output
    status_output=$(cli_config="$TEST_CONFIG_FILE" run_orchestrate knowledge-mode status 2>&1) || true

    # Match actual output format: "🎓 Knowledge Mode FORCED"
    if echo "$status_output" | grep -qi "Knowledge Mode"; then
        # Switch back to dev mode
        cli_config="$TEST_CONFIG_FILE" run_orchestrate dev >/dev/null 2>&1

        # Verify dev mode persists
        local status_output2
        status_output2=$(cli_config="$TEST_CONFIG_FILE" run_orchestrate knowledge-mode status 2>&1) || true

        # Match actual output: "🔧 Dev Mode FORCED" or "Auto-Detect Mode"
        if echo "$status_output2" | grep -qi "Dev Mode"; then
            test_pass
        else
            test_fail "Dev mode should persist: $status_output2"
        fi
    else
        test_fail "Knowledge mode should persist: $status_output"
    fi

    cleanup_test_config
}

test_backward_compatibility_old_config() {
    test_case "backward compatibility with configs missing knowledge_work_mode"

    setup_test_config

    # Create old config without knowledge_work_mode field
    cat > "$TEST_CONFIG_FILE" << 'EOF'
version: "1.0"
created_at: "2024-01-01T00:00:00"
updated_at: "2024-01-01T00:00:00"

intent:
  primary: "general"
  all: [general]

resource_tier: "standard"

available_keys:
  openai: false
  gemini: false

settings:
  opus_budget: "balanced"
  default_complexity: 2
  prefer_gemini_for_analysis: false
  max_parallel_agents: 3
EOF

    # Run status command - should default to auto-detect (no knowledge_work_mode field)
    local output exit_code=0
    output=$(cli_config="$TEST_CONFIG_FILE" run_orchestrate knowledge-mode status 2>&1) || exit_code=$?

    assert_success "$exit_code" "status should succeed with old config"

    # Without knowledge_work_mode field, defaults to auto-detect mode
    # Match actual output: "Auto-Detect Mode" or "Dev Mode"
    if echo "$output" | grep -qi "Auto-Detect Mode\|Dev Mode"; then
        test_pass
    else
        test_fail "Old config should default to Auto-Detect or Dev mode: $output"
    fi

    cleanup_test_config
}

test_codex_knowledge_mode_recipe() {
    local skill="$PROJECT_ROOT/codex-skills/skill-knowledge-work/SKILL.md"
    local env_dir="$group_tmp/codex-knowledge-mode" action mode recipe output
    local config="$env_dir/.user-config"
    local -a mode_env=(env -i "PATH=$PATH" "HOME=$env_dir"
        "CODEX_SESSION_ID=fixture" "CLAUDE_OCTOPUS_WORKSPACE=$env_dir"
        "OCTO_ROOT=$PROJECT_ROOT" "CODEX_PLUGIN_ROOT=$PROJECT_ROOT"
        "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT")
    mkdir -p "$env_dir"
    printf '%s\n' 'version: "1.0"' 'resource_tier: "standard"' > "$config"

    while read -r action mode; do
        test_case "Codex knowledge work recipe runs km $action against the installed helper"
        recipe=$(awk -F '`' -v action="$action" '$2 ~ /^bash / && $2 ~ (" km " action "$") {print $2; exit}' "$skill")
        if [[ -z "$recipe" ]]; then
            test_fail "No generated Codex shell recipe for km $action"
            continue
        fi
        if ! output=$(cd "$env_dir" && "${mode_env[@]}" bash -c "$recipe" 2>&1); then
            test_fail "Installed helper failed: $output"
            continue
        fi
        if grep -Fxq 'resource_tier: "standard"' "$config" &&
            [[ "$(grep '^knowledge_work_mode:' "$config")" == "knowledge_work_mode: \"$mode\"" ]] &&
            { [[ "$action" != status ]] || [[ "$output" == *"Auto-Detect Mode"* ]]; }; then
            test_pass
        else
            test_fail "km $action did not preserve and report the expected mode $mode"
        fi
    done <<'MODES'
on true
off false
auto auto
status auto
MODES

    local advice action_one action_two runtime_command
    printf -v runtime_command 'bash %q km' "$(cd "$PROJECT_ROOT" && pwd -P)/scripts/orchestrate.sh"
    while read -r mode action_one action_two; do
        test_case "km status recommends runtime commands when the override is $mode"
        printf 'knowledge_work_mode: "%s"\n' "$mode" > "$config"
        if advice=$(cd "$env_dir" && "${mode_env[@]}" bash "$PROJECT_ROOT/scripts/orchestrate.sh" km status 2>&1) &&
            [[ "$advice" == *"$runtime_command $action_one"* &&
               "$advice" == *"$runtime_command $action_two"* && "$advice" != *'/octo:km'* ]] &&
            grep -Fxq "knowledge_work_mode: \"$mode\"" "$config"; then
            test_pass
        else
            test_fail "expected two runtime commands and an unchanged $mode override"
        fi
    done <<'STATUS_MODES'
true off auto
false on auto
auto on off
STATUS_MODES

    local workflow_state="$env_dir/workflow-state"
    local interrupted_state="$env_dir/interrupted-state.json"
    mkdir -p "$workflow_state"
    printf '%s\n' '{"interrupted":' > "$interrupted_state"
    mode_env+=("OCTOPUS_WORKFLOW_STATE_DIR=$workflow_state")
    local tree heading
    for tree in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
        recipe=$(awk '/^### Step 1: Check for Explicit Override/ { step = 1 }
            step && /^```bash$/ { block = 1; next }
            block && /^```$/ { exit }
            block { print }' "$PROJECT_ROOT/$tree/skill-context-detection/SKILL.md")
        for mode in true false auto; do
            test_case "$tree reads the saved context override ($mode)"
            case "$mode" in
                true) heading='Knowledge Mode' ;;
                false) heading='Dev Mode' ;;
                auto) heading='Auto-Detect Mode' ;;
            esac
            printf 'knowledge_work_mode: "%s"\n' "$mode" > "$config"
            cp "$interrupted_state" "$workflow_state/state.json"
            if [[ -n "$recipe" ]] &&
                output=$(cd "$env_dir" && "${mode_env[@]}" bash -c "$recipe" 2>&1) &&
                [[ "$output" == *"$heading"* ]] &&
                [[ "$mode" == auto || "$output" == *"FORCED"* ]] &&
                cmp -s "$interrupted_state" "$workflow_state/state.json"; then
                test_pass
            else
                test_fail "expected $heading and unchanged workflow state"
            fi
        done
    done

    local -a status_args
    local command
    for command in km knowledge knowledge-mode; do
        for action in status implicit-status flagged-status; do
            status_args=("$command")
            case "$action" in
                status) status_args+=(status) ;;
                flagged-status) status_args+=(--verbose --tier standard status) ;;
            esac
            test_case "$command $action does not initialize workflow state"
            cp "$interrupted_state" "$workflow_state/state.json"
            if output=$(cd "$env_dir" && "${mode_env[@]}" bash "$PROJECT_ROOT/scripts/orchestrate.sh" "${status_args[@]}" 2>&1) &&
                [[ "$output" == *"Auto-Detect Mode"* ]] &&
                cmp -s "$interrupted_state" "$workflow_state/state.json"; then
                test_pass
            else
                test_fail "expected read-only mode status from $command"
            fi
        done
    done

    test_case "a global option before km status keeps workflow state intact"
    cp "$interrupted_state" "$workflow_state/state.json"
    if output=$(cd "$env_dir" && "${mode_env[@]}" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --dir "$env_dir" km status 2>&1) &&
        [[ "$output" == *"Auto-Detect Mode"* ]] &&
        cmp -s "$interrupted_state" "$workflow_state/state.json"; then
        test_pass
    else
        test_fail "expected read-only status with --dir before km"
    fi

    test_case "a rejected global option after km leaves workflow state intact"
    cp "$interrupted_state" "$workflow_state/state.json"
    if ! output=$(cd "$env_dir" && "${mode_env[@]}" bash "$PROJECT_ROOT/scripts/orchestrate.sh" km --dir "$env_dir" status 2>&1) &&
        [[ "$output" == *"Invalid action: "*"--dir"* ]] &&
        cmp -s "$interrupted_state" "$workflow_state/state.json"; then
        test_pass
    else
        test_fail "expected a rejected option and unchanged workflow state"
    fi

    test_case "km status reports an unreadable configuration without falling back to auto"
    local config_directory="$env_dir/config-directory"
    mkdir -p "$config_directory"
    if ! output=$(cd "$env_dir" && "${mode_env[@]}" "USER_CONFIG_FILE=$config_directory" bash "$PROJECT_ROOT/scripts/orchestrate.sh" km status 2>&1) &&
        [[ "$output" == *"Could not read the knowledge work mode configuration."* && "$output" != *"Auto-Detect Mode"* ]] &&
        cmp -s "$interrupted_state" "$workflow_state/state.json"; then
        test_pass
    else
        test_fail "expected a read error and unchanged workflow state"
    fi

    test_case "km status reads a relative configuration whose name starts with a dash"
    printf '%s\n' 'knowledge_work_mode: "true"' > "$env_dir/-mode.yaml"
    if output=$(cd "$env_dir" && "${mode_env[@]}" USER_CONFIG_FILE=-mode.yaml bash "$PROJECT_ROOT/scripts/orchestrate.sh" km status 2>&1) &&
        [[ "$output" == *"Knowledge Mode"*"FORCED"* ]] &&
        cmp -s "$interrupted_state" "$workflow_state/state.json"; then
        test_pass
    else
        test_fail "expected forced Knowledge mode and unchanged workflow state: $output"
    fi

    local private_config="$env_dir/private-config" configured_path
    mkdir -p "$private_config/settings"
    printf '%s\n' 'knowledge_work_mode: "true"' > "$private_config/settings/prefs"
    chmod 000 "$private_config"
    for configured_path in "$private_config/settings/prefs" private-config/settings/prefs; do
        test_case "km status reports unsearchable configuration at $configured_path"
        if [[ -x "$private_config" ]]; then
            test_skip "caller can traverse mode 000 directories"
        elif ! output=$(cd "$env_dir" && "${mode_env[@]}" "USER_CONFIG_FILE=$configured_path" bash "$PROJECT_ROOT/scripts/orchestrate.sh" km status 2>&1) &&
            [[ "$output" == *"Could not read the knowledge work mode configuration."* && "$output" != *"Auto-Detect Mode"* ]] &&
            cmp -s "$interrupted_state" "$workflow_state/state.json"; then
            test_pass
        else
            test_fail "expected a traversal error and unchanged workflow state"
        fi
    done
    chmod 700 "$private_config"

    test_case "initializing an empty linked config leaves the backing file untouched"
    local backing_file="$env_dir/empty-config"
    rm "$config"
    touch "$backing_file"
    ln -s "$backing_file" "$config"
    if output=$(cd "$env_dir" && "${mode_env[@]}" bash "$PROJECT_ROOT/scripts/orchestrate.sh" km on 2>&1) &&
        [[ ! -L "$config" && ! -s "$backing_file" ]] &&
        grep -Fxq 'knowledge_work_mode: "true"' "$config"; then
        test_pass
    else
        test_fail "Mode initialization did not safely replace the empty config path: $output"
    fi
}

# Run all tests

mode_switching() {
    local group_tmp="$TEST_TMP_DIR/modes"
    local TEST_CONFIG_DIR="$group_tmp/config" TEST_CONFIG_FILE="$group_tmp/config/user-config.yaml"

    test_dev_command_disables_knowledge_mode
    test_km_on_enables_knowledge_mode
    test_mode_persists_across_sessions
    test_backward_compatibility_old_config
    test_codex_knowledge_mode_recipe
}

# Invoke the production detect_response_mode classifier in an isolated subshell
fixture_detect_response_mode() {
    (
        WORKSPACE_DIR="${group_tmp:-$TEST_TMP_DIR}/workspace"
        # shellcheck source=/dev/null
        source "$PROJECT_ROOT/scripts/lib/quality.sh"
        detect_response_mode "$@"
    )
}

# ── Tests ──

test_quick_signal() {
    test_case "User signal 'quick' returns direct mode"

    local mode
    mode=$(fixture_detect_response_mode "quick review of this file")

    if [[ "$mode" == "direct" ]]; then
        test_pass
    else
        test_fail "Expected 'direct', got '$mode'"
    fi
}

test_fast_signal() {
    test_case "User signal 'fast' returns direct mode"

    local mode
    mode=$(fixture_detect_response_mode "fast check on the API endpoint")

    if [[ "$mode" == "direct" ]]; then
        test_pass
    else
        test_fail "Expected 'direct', got '$mode'"
    fi
}

test_thorough_signal() {
    test_case "User signal 'thorough' returns full mode"

    local mode
    mode=$(fixture_detect_response_mode "thorough analysis of the authentication system")

    if [[ "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'full', got '$mode'"
    fi
}

test_comprehensive_signal() {
    test_case "User signal 'comprehensive' returns full mode"

    local mode
    mode=$(fixture_detect_response_mode "comprehensive review of all security measures")

    if [[ "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'full', got '$mode'"
    fi
}

test_short_prompt_direct() {
    test_case "Short prompt (<10 words) returns direct mode"

    local mode
    mode=$(fixture_detect_response_mode "fix the bug")

    if [[ "$mode" == "direct" ]]; then
        test_pass
    else
        test_fail "Expected 'direct', got '$mode'"
    fi
}

test_long_prompt_full() {
    test_case "Long prompt (>80 words) returns full mode"

    # Generate a prompt with > 80 words
    local long_prompt="Please analyze the following system architecture and provide recommendations for improving the performance scalability and reliability of the distributed microservices platform including the API gateway service mesh configuration database sharding strategy cache invalidation approach message queue topology load balancing algorithm circuit breaker patterns rate limiting implementation retry policies timeout configurations health check endpoints monitoring dashboards alerting rules logging aggregation trace sampling strategies deployment pipeline optimizations blue green deployment canary release progressive rollout feature flag management configuration management secrets rotation certificate renewal DNS failover CDN configuration and edge computing placement strategy for our multi-region deployment"

    local mode
    mode=$(fixture_detect_response_mode "$long_prompt")

    if [[ "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'full', got '$mode'"
    fi
}

test_crossfire_task_type() {
    test_case "Task type crossfire-* returns full mode"

    local mode
    mode=$(fixture_detect_response_mode "some task" "crossfire-debate")

    if [[ "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'full', got '$mode'"
    fi
}

test_image_task_type() {
    test_case "Task type image-* returns lightweight mode"

    local mode
    mode=$(fixture_detect_response_mode "analyze this screenshot" "image-analysis")

    if [[ "$mode" == "lightweight" ]]; then
        test_pass
    else
        test_fail "Expected 'lightweight', got '$mode'"
    fi
}

test_env_var_override() {
    test_case "OCTOPUS_RESPONSE_MODE env var overrides auto-detection"

    # shellcheck disable=SC2034
    local OCTOPUS_RESPONSE_MODE="full"

    local mode
    mode=$(fixture_detect_response_mode "quick fix")


    if [[ "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'full' (override), got '$mode'"
    fi
}

test_tech_keywords_standard() {
    test_case "Technical keyword triggers standard or full mode"

    local mode
    mode=$(fixture_detect_response_mode "review the database schema for the API endpoint and check the security configuration")

    if [[ "$mode" == "standard" || "$mode" == "full" ]]; then
        test_pass
    else
        test_fail "Expected 'standard' or 'full', got '$mode'"
    fi
}

test_generic_prompt_standard() {
    test_case "Generic medium-length prompt returns standard"

    local mode
    mode=$(fixture_detect_response_mode "please look at the login page and tell me what you think about the design choices and user experience flow")

    if [[ "$mode" == "standard" ]]; then
        test_pass
    else
        test_fail "Expected 'standard', got '$mode'"
    fi
}

test_response_mode_dry_run() {
    test_case "Dry-run probe works with response mode code"

    local output
    local exit_code=0
    output=$(run_orchestrate -n probe "test") || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run all tests

response_mode() {
    # shellcheck disable=SC2034
    local group_tmp="$TEST_TMP_DIR/response" OCTOPUS_RESPONSE_MODE="auto"

    test_quick_signal
    test_fast_signal
    test_thorough_signal
    test_comprehensive_signal
    test_short_prompt_direct
    test_long_prompt_full
    test_crossfire_task_type
    test_image_task_type
    test_env_var_override
    test_tech_keywords_standard
    test_generic_prompt_standard
    test_response_mode_dry_run
}

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }
info() { printf "%s\n" "$1"; }

plan_command() {
    local PLAN_FILE PLUGIN_JSON question_count has_goal has_knowledge has_clarity has_success
    local has_constraints has_headers has_options has_multiselect

    PLAN_FILE="$PROJECT_ROOT/commands/plan.md"
    PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"



    echo -e "${BLUE}🧪 Testing /octo:plan Command${NC}"
    echo ""

    # Helper functions



    # Test 1: Check if plan.md exists
    echo "Test 1: Checking if plan.md exists..."
    if [[ -f "$PLAN_FILE" ]]; then
        pass "plan.md file exists"
    else
        fail "plan.md not found" "Expected: $PLAN_FILE"
        echo ""
        echo -e "${RED}❌ Cannot continue - plan.md missing${NC}"
        return 0
    fi

    # Test 2: Check frontmatter has correct command name
    echo ""
    echo "Test 2: Checking command name in frontmatter..."
    if grep -q '^command: plan$' "$PLAN_FILE" || grep -q '^command:plan$' "$PLAN_FILE"; then
        pass "Command name is 'plan'"
    else
        fail "Incorrect or missing command name" "Should be 'command: plan'"
    fi

    # Test 3: Check for aliases
    echo ""
    echo "Test 3: Checking for command aliases..."
    if grep -q 'build-plan' "$PLAN_FILE" && grep -q 'intent' "$PLAN_FILE"; then
        pass "Command has expected aliases (build-plan, intent)"
    else
        fail "Missing expected aliases" "Should have aliases: build-plan, intent"
    fi

    # Test 4: Check registration in plugin.json
    echo ""
    echo "Test 4: Checking if plan.md is registered in plugin.json..."
    if grep -q '"\./commands/plan\.md"' "$PLUGIN_JSON"; then
        pass "plan.md is registered in plugin.json"
    else
        fail "plan.md not registered" "Should be listed in plugin.json commands array"
    fi

    # Test 5: Check for Step 1 - Capture Comprehensive Intent
    echo ""
    echo "Test 5: Checking for Step 1: Capture Comprehensive Intent..."
    if grep -q "Step 1: Capture Comprehensive Intent" "$PLAN_FILE" || \
       grep -q "Capture Comprehensive Intent" "$PLAN_FILE"; then
        pass "Has Step 1: Capture Comprehensive Intent section"
    else
        fail "Missing Step 1 section" "Should have 'Capture Comprehensive Intent' section"
    fi

    # Test 6: Check for 5 strategic questions
    echo ""
    echo "Test 6: Checking for 5 strategic questions..."
    question_count=$(grep -E -o '("|'"'"')?question("|'"'"')?\s*:' "$PLAN_FILE" | wc -l | tr -d ' ')

    if [[ $question_count -ge 5 ]]; then
        pass "Has $question_count questions (expected 5 strategic questions)"
    else
        fail "Insufficient strategic questions" "Found $question_count questions, expected at least 5"
    fi

    # Test 7: Check for specific question topics
    echo ""
    echo "Test 7: Checking for specific strategic question topics..."
    has_goal=false
    has_knowledge=false
    has_clarity=false
    has_success=false
    has_constraints=false

    grep -i "goal\|objective\|what" "$PLAN_FILE" | grep -q "question" && has_goal=true
    grep -i "knowledge\|know\|context" "$PLAN_FILE" | grep -q "question" && has_knowledge=true
    grep -i "clarity\|clear\|ambiguous" "$PLAN_FILE" | grep -q "question" && has_clarity=true
    grep -i "success\|done\|complete" "$PLAN_FILE" | grep -q "question" && has_success=true
    grep -i "constraint\|limitation\|avoid" "$PLAN_FILE" | grep -q "question" && has_constraints=true

    if $has_goal && $has_knowledge && $has_clarity && $has_success && $has_constraints; then
        pass "Has questions covering: goal, knowledge, clarity, success, constraints"
    elif $has_goal && $has_success && $has_constraints; then
        pass "Has core strategic questions (goal, success, constraints)"
    else
        fail "Missing key question topics" "Should cover goal, knowledge, clarity, success, and constraints"
    fi

    # Test 8: Check for Step 2 - Create Intent Contract
    echo ""
    echo "Test 8: Checking for Step 2: Create Intent Contract..."
    if grep -q "Step 2: Create Intent Contract" "$PLAN_FILE" || \
       grep -q "Create Intent Contract" "$PLAN_FILE"; then
        pass "Has Step 2: Create Intent Contract section"
    else
        fail "Missing Step 2 section" "Should have 'Create Intent Contract' section"
    fi

    # Test 9: Check for Step 3 - Analyze and Route
    echo ""
    echo "Test 9: Checking for Step 3: Analyze and Route..."
    if grep -q "Step 3: Analyze and Route" "$PLAN_FILE" || \
       grep -q "Analyze and Route" "$PLAN_FILE"; then
        pass "Has Step 3: Analyze and Route section"
    else
        fail "Missing Step 3 section" "Should have 'Analyze and Route' section"
    fi

    # Test 10: Check for routing logic
    echo ""
    echo "Test 10: Checking for routing logic and conditions..."
    if grep -qi "routing\|route to\|workflow" "$PLAN_FILE" && \
       (grep -qi "discover\|probe" "$PLAN_FILE" || \
        grep -qi "define\|grasp" "$PLAN_FILE" || \
        grep -qi "develop\|tangle" "$PLAN_FILE" || \
        grep -qi "deliver\|ink" "$PLAN_FILE"); then
        pass "Has routing logic for workflows"
    else
        fail "Missing routing logic" "Should have routing conditions for different workflows"
    fi

    # Test 11: Check for Step 4 - Present the Plan
    echo ""
    echo "Test 11: Checking for Step 4: Present the Plan..."
    if grep -q "Step 4: Present the Plan" "$PLAN_FILE" || \
       grep -q "Present the Plan" "$PLAN_FILE"; then
        pass "Has Step 4: Present the Plan section"
    else
        fail "Missing Step 4 section" "Should have 'Present the Plan' section"
    fi

    # Test 12: Check for plan visualization/formatting
    echo ""
    echo "Test 12: Checking for plan visualization..."
    if grep -qi "visualization\|format\|present" "$PLAN_FILE"; then
        pass "Has plan presentation/visualization instructions"
    else
        fail "Missing visualization instructions" "Should specify how to present the plan"
    fi

    # Test 13: Check for validation section
    echo ""
    echo "Test 13: Checking for validation against intent contract..."
    if grep -qi "validate.*intent\|validation.*contract\|Step 7" "$PLAN_FILE"; then
        pass "Has validation against intent contract"
    else
        fail "Missing validation section" "Should validate plan against intent contract"
    fi

    # Test 14: Check for phase weight calculations
    echo ""
    echo "Test 14: Checking for phase weight calculations..."
    if grep -q "25%" "$PLAN_FILE" || grep -qi "weight\|percentage\|allocation" "$PLAN_FILE"; then
        pass "Has phase weight/allocation calculations"
    else
        fail "Missing phase weight calculations" "Should calculate weights for each phase (e.g., 25% ± adjustments)"
    fi

    # Test 15: Check for integration with intent contract
    echo ""
    echo "Test 15: Checking for intent contract integration..."
    if grep -q "session-intent\.md" "$PLAN_FILE" || \
       grep -qi "intent contract" "$PLAN_FILE"; then
        pass "References intent contract system"
    else
        fail "Missing intent contract integration" "Should reference session-intent.md or intent contract"
    fi

    # Test 16: Check for provider availability check
    echo ""
    echo "Test 16: Checking for provider availability check..."
    if grep -qi "codex\|gemini\|provider" "$PLAN_FILE"; then
        pass "References provider availability"
    else
        fail "Missing provider availability check" "Should check for Codex/Gemini availability"
    fi

    # Test 17: Check for AskUserQuestion usage
    echo ""
    echo "Test 17: Checking for AskUserQuestion tool usage..."
    if grep -q "AskUserQuestion" "$PLAN_FILE"; then
        pass "Uses AskUserQuestion tool for strategic questions"
    else
        fail "Missing AskUserQuestion usage" "Should use AskUserQuestion for the 5 strategic questions"
    fi

    # Test 18: Check for proper question structure
    echo ""
    echo "Test 18: Checking question structure (header, options, multiSelect)..."
    has_headers=$(grep -E -c '("|'"'"')?header("|'"'"')?\s*:' "$PLAN_FILE" || echo 0)
    has_options=$(grep -E -c '("|'"'"')?options("|'"'"')?\s*:' "$PLAN_FILE" || echo 0)
    has_multiselect=$(grep -E -c '("|'"'"')?multiSelect("|'"'"')?\s*:' "$PLAN_FILE" || echo 0)

    if [[ $has_headers -ge 5 ]] && [[ $has_options -ge 5 ]] && [[ $has_multiselect -ge 5 ]]; then
        pass "Questions have proper structure (header, options, multiSelect)"
    else
        fail "Incomplete question structure" \
            "headers: $has_headers, options: $has_options, multiSelect: $has_multiselect (expected ≥5 each)"
    fi

    # Summary
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}Test Summary${NC}"
}

flags_after_subcommand
early_help
debug_mode
mode_switching
response_mode
plan_command

test_summary
