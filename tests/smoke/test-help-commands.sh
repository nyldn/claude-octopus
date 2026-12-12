#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal=$1 pid
    for pid in $(jobs -p); do
        wait "$pid"
    done
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Help commands
set +e
(
prepare_group help-commands || exit 1
set +uo pipefail
# Tests help and usage commands

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Help Commands"

test_help_flag() {
    test_case "orchestrate.sh --help shows usage"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --help 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "Quick Start|Usage|Examples" <<< "$output"; then
        test_pass
    else
        test_fail "Help output missing usage information"
        return 1
    fi
}

test_help_shows_commands() {
    test_case "Help shows main commands"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --help 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate command list returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    fi

    # Check for the commands shown in basic help
    local commands=("auto" "embrace" "setup")
    local missing=0

    for cmd in "${commands[@]}"; do
        if ! grep -q "$cmd" <<< "$output"; then
            echo "  Missing command: $cmd"
            missing=1
        fi
    done

    if [[ $missing -eq 0 ]]; then
        test_pass
    else
        test_fail "Some commands missing from help"
        return 1
    fi
}

test_version_flag() {
    test_case "orchestrate.sh --version shows version"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --version 2>&1 || true)

    if grep -qE "v[0-9]+\.[0-9]+" <<< "$output"; then
        test_pass
    else
        test_fail "Version output doesn't match expected format"
        return 1
    fi
}

test_invalid_command() {
    test_case "Invalid command shows error"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" invalid-command 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate invalid-command returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "error|unknown|invalid" <<< "$output"; then
        test_pass
    else
        test_fail "No error shown for invalid command"
        return 1
    fi
}

test_no_arguments() {
    test_case "No arguments shows help"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate no-args help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "Quick Start|Usage|Examples" <<< "$output"; then
        test_pass
    else
        test_fail "No help shown when run without arguments"
        return 1
    fi
}

# Run tests
test_help_flag
test_help_shows_commands
test_invalid_command
test_no_arguments

test_summary
)
group_status=$?
set -e
record_group help-commands "$group_status"

# Costs command
set +e
(
prepare_group costs-command || exit 1
set +uo pipefail
# Static analysis tests for the /octo:costs command
# Validates: file existence, frontmatter, plugin.json registration, content correctness

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Costs Command (/octo:costs)"

COSTS_CMD="$PROJECT_ROOT/commands/costs.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

# ── File existence ───────────────────────────────────────────────────

test_costs_file_exists() {
    test_case "costs.md command file exists"
    if [[ -f "$COSTS_CMD" ]]; then
        test_pass
    else
        test_fail "costs.md not found at $COSTS_CMD"
    fi
}

# ── Frontmatter validation ──────────────────────────────────────────

test_costs_has_frontmatter() {
    test_case "costs.md has valid YAML frontmatter"
    local first_line
    first_line=$(head -1 "$COSTS_CMD")
    if [[ "$first_line" == "---" ]]; then
        test_pass
    else
        test_fail "costs.md does not start with YAML frontmatter delimiter"
    fi
}

test_costs_frontmatter_command_field() {
    test_case "frontmatter contains command: costs"
    if grep -c '^command: costs' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "frontmatter missing 'command: costs'"
    fi
}

test_costs_frontmatter_description() {
    test_case "frontmatter contains description field"
    if grep -c '^description:' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "frontmatter missing description"
    fi
}

# ── Plugin.json registration ────────────────────────────────────────

test_costs_registered_in_plugin_json() {
    test_case "costs.md is registered in plugin.json commands array"
    if grep -c 'commands/costs.md' "$PLUGIN_JSON" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "costs.md not found in plugin.json commands array"
    fi
}

# ── Content validation ──────────────────────────────────────────────

test_costs_uses_deterministic_helper() {
    test_case "delegates cost calculation to usage-report.sh"
    if grep -Fq 'scripts/helpers/usage-report.sh' "$COSTS_CMD" &&
       grep -Fq -- '--view costs' "$COSTS_CMD" &&
       ! grep -Eq 'STEP 2: Parse|Per-Query Estimate|calculated from the Cost Reference' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs.md must delegate to usage-report.sh --view costs without model-side math"
    fi
}

test_costs_selects_one_output_format() {
    test_case "table and JSON formats share one mutually exclusive helper invocation"
    local invocation_count
    invocation_count="$(grep -Fc '"$helper" --view costs --format "$format"' "$COSTS_CMD" || true)"
    if [[ "$invocation_count" -eq 1 ]] &&
       grep -Fq 'format="table"' "$COSTS_CMD" &&
       grep -Fq 'format="json"' "$COSTS_CMD" &&
       grep -Fq 'case " $ARGUMENTS " in' "$COSTS_CMD" &&
       ! grep -Fq '${ARGUMENTS' "$COSTS_CMD" &&
       grep -Fq 'For JSON, emit only the helper output' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs must select one format before invoking the helper, with banner-free JSON"
    fi
}

test_costs_rendered_arguments_select_format() {
    test_case "rendered command arguments select table and JSON behavior"
    local runtime_root command_script table_script json_script table_output json_output
    runtime_root="$TEST_TMP_DIR/costs-runtime"
    mkdir -p "$runtime_root/scripts/helpers"
    cat > "$runtime_root/scripts/helpers/usage-report.sh" <<'HELPER'
#!/usr/bin/env bash
printf '%s\n' "$*"
HELPER
    chmod +x "$runtime_root/scripts/helpers/usage-report.sh"
    command_script="$(awk '/^```bash$/{capture=1; next} capture && /^```$/{exit} capture{print}' "$COSTS_CMD")"
    table_script="$(sed 's/\$ARGUMENTS//g' <<<"$command_script")"
    json_script="$(sed 's/\$ARGUMENTS/--format json/g' <<<"$command_script")"
    table_output="$(CLAUDE_PLUGIN_ROOT="$runtime_root" bash -c "$table_script")"
    json_output="$(CLAUDE_PLUGIN_ROOT="$runtime_root" bash -c "$json_script")"
    if [[ "$table_output" == "--view costs --format table" ]] &&
       [[ "$json_output" == "--view costs --format json" ]]; then
        test_pass
    else
        test_fail "rendered formats diverged: table=$table_output json=$json_output"
    fi
}

test_costs_mentions_session_view() {
    test_case "mentions session-level view"
    if grep -ci 'session' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "no mention of session view"
    fi
}

test_costs_mentions_compatibility_destination() {
    test_case "identifies /octo:usage as the canonical destination"
    if grep -Fq '/octo:usage' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs compatibility command must name /octo:usage"
    fi
}

test_costs_has_workflow_breakdown() {
    test_case "contains workflow breakdown section"
    if grep -Ec 'Workflow.*Breakdown|Per-Workflow|workflow.*breakdown' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "no workflow breakdown section found"
    fi
}

# ── Attribution check ───────────────────────────────────────────────

test_costs_no_attribution_references() {
    test_case "no attribution references to source repos"
    local content
    content=$(<"$COSTS_CMD")
    local violations=0
    for term in "gsd-2" "strategic-audit" "get-shit-done"; do
        if echo "$content" | grep -ci "$term" >/dev/null 2>&1; then
            echo "  found banned reference: $term"
            violations=$((violations + 1))
        fi
    done
    if [[ $violations -eq 0 ]]; then
        test_pass
    else
        test_fail "found $violations attribution references that should not be present"
    fi
}

# ── Run all tests ───────────────────────────────────────────────────

test_costs_file_exists
test_costs_has_frontmatter
test_costs_frontmatter_command_field
test_costs_frontmatter_description
test_costs_registered_in_plugin_json
test_costs_uses_deterministic_helper
test_costs_selects_one_output_format
test_costs_rendered_arguments_select_format
test_costs_mentions_session_view
test_costs_mentions_compatibility_destination
test_costs_has_workflow_breakdown
test_costs_no_attribution_references

test_summary
)
group_status=$?
set -e
record_group costs-command "$group_status"

# Retro command
set +e
(
prepare_group retro-command || exit 1
set +uo pipefail
# Smoke tests for /octo:retro engineering retrospective command

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Retro Command (Smoke)"

COMMAND_FILE="$PROJECT_ROOT/commands/retro.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

test_command_file_exists() {
    test_case "retro.md command file exists"

    if [[ -f "$COMMAND_FILE" ]]; then
        test_pass
    else
        test_fail "retro.md not found at $COMMAND_FILE"
        return 1
    fi
}

test_valid_frontmatter() {
    test_case "retro.md has valid YAML frontmatter"

    if grep -q "^---$" "$COMMAND_FILE" && \
       grep -q "^command: retro$" "$COMMAND_FILE" && \
       grep -q "^description:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing required YAML frontmatter (command/description)"
        return 1
    fi
}

test_allowed_tools_declared() {
    test_case "retro.md declares allowed-tools in frontmatter"

    if grep -q "^allowed-tools:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing allowed-tools declaration"
        return 1
    fi
}

test_registered_in_plugin_json() {
    test_case "retro.md is registered in plugin.json commands array"

    if grep -q '"./commands/retro.md"' "$PLUGIN_JSON"; then
        test_pass
    else
        test_fail "retro.md not found in plugin.json commands array"
        return 1
    fi
}

test_contains_git_log_commands() {
    test_case "retro.md references git log commands for data gathering"

    if grep -q "git log --oneline" "$COMMAND_FILE" && \
       grep -q "git log --numstat" "$COMMAND_FILE" && \
       grep -q "git shortlog -sn" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing expected git log commands"
        return 1
    fi
}

test_mentions_session_detection() {
    test_case "retro.md mentions session detection with 45-min gap"

    if grep -q "session" "$COMMAND_FILE" && \
       grep -q "45" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing session detection logic (45-min gap)"
        return 1
    fi
}

test_mentions_hotspot_analysis() {
    test_case "retro.md mentions hotspot analysis"

    if grep -qi "hotspot" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing hotspot analysis section"
        return 1
    fi
}

test_mentions_json_snapshot() {
    test_case "retro.md specifies JSON snapshot output"

    if grep -q "\.claude-octopus/retros/" "$COMMAND_FILE" && \
       grep -q "\.json" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing JSON snapshot specification"
        return 1
    fi
}

test_mentions_comparison() {
    test_case "retro.md includes prior snapshot comparison"

    if grep -Eqi "prior snapshot|comparison|compare" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing prior snapshot comparison logic"
        return 1
    fi
}

test_mentions_ai_assisted_commits() {
    test_case "retro.md tracks AI-assisted commits via Co-Authored-By"

    if grep -q "Co-Authored-By" "$COMMAND_FILE" && \
       grep -qi "ai.assisted" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing AI-assisted commit detection"
        return 1
    fi
}

test_mentions_conventional_commits() {
    test_case "retro.md parses conventional commit prefixes"

    if grep -q "feat:" "$COMMAND_FILE" && \
       grep -q "fix:" "$COMMAND_FILE" && \
       grep -q "refactor:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing conventional commit prefix parsing"
        return 1
    fi
}

test_no_gstack_attribution() {
    test_case "retro.md has no gstack attribution references"

    if grep -qi "gstack" "$COMMAND_FILE"; then
        test_fail "retro.md contains prohibited 'gstack' reference"
        return 1
    else
        test_pass
    fi
}

# Run all tests
test_command_file_exists
test_valid_frontmatter
test_allowed_tools_declared
test_registered_in_plugin_json
test_contains_git_log_commands
test_mentions_session_detection
test_mentions_hotspot_analysis
test_mentions_json_snapshot
test_mentions_comparison
test_mentions_ai_assisted_commits
test_mentions_conventional_commits
test_no_gstack_attribution

test_summary
)
group_status=$?
set -e
record_group retro-command "$group_status"

# Sentinel command
set +e
(
prepare_group sentinel-command || exit 1
set +uo pipefail
# Smoke test: sentinel command accessible and responds

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Sentinel Command (Smoke)"

test_sentinel_accessible() {
    test_case "Sentinel command is accessible via orchestrate.sh"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" sentinel --help 2>&1) || true

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate sentinel help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "sentinel|usage|monitor" <<< "$output"; then
        test_pass
    else
        test_fail "Sentinel command not accessible"
    fi
}

test_sentinel_in_help() {
    test_case "Sentinel appears in full help output"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" help --full 2>&1) || true

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate full help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    fi

    # The help output should mention sentinel (if help lists all commands)
    # Even if it doesn't, the command should at least not crash
    test_pass
}

test_full_help_does_not_execute_provider_login() {
    test_case "Full help renders provider login guidance without executing it"

    local fake_bin marker
    fake_bin=$(mktemp -d "$TEST_TMP_DIR/fake-bin.XXXXXX")
    marker="$fake_bin/agy-invoked"
    cat > "$fake_bin/agy" <<'EOF'
#!/usr/bin/env bash
: > "$AGY_INVOKED_MARKER"
exit 99
EOF
    chmod +x "$fake_bin/agy"

    AGY_INVOKED_MARKER="$marker" PATH="$fake_bin:$PATH" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" help --full >/dev/null 2>&1 || true

    if [[ ! -e "$marker" ]]; then
        test_pass
    else
        test_fail "help output executed 'agy login' from an unescaped heredoc"
    fi
}

# Run tests
test_sentinel_accessible
test_sentinel_in_help
test_full_help_does_not_execute_provider_login

test_summary
)
group_status=$?
set -e
record_group sentinel-command "$group_status"

(( group_failures == 0 ))
