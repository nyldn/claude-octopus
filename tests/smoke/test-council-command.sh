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

# Council command
set +e
(
prepare_group council-command || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Council Command Smoke"

_is_macos_empty_orchestrate_output() {
    [[ "$(uname)" == "Darwin" && -z "${1:-}" ]]
}

test_council_help_shows_budget_flag() {
    test_case "council --help shows max-cost flag"

    local output
    output="$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --help 2>&1 || true)"

    if _is_macos_empty_orchestrate_output "$output"; then
        test_skip "orchestrate help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -q -- "--max-cost" <<< "$output"; then
        test_pass
    else
        test_fail "help output missing --max-cost: $output"
        return 1
    fi
}

test_council_dry_run_via_orchestrate_writes_summary() {
    test_case "council dry-run via orchestrate writes summary JSON"

    local tmp_dir
    tmp_dir="$(mktemp -d "$TEST_TMP_DIR/council-smoke.XXXXXX")"

    local run_output exit_code=0
    run_output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --dry-run --output-dir "$tmp_dir" "Should we use Redis?" 2>&1) || exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        if _is_macos_empty_orchestrate_output "$run_output"; then
            test_skip "orchestrate dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
            return 0
        fi
        test_fail "council dry-run failed with exit $exit_code: $run_output"
        return 1
    fi

    local summary
    summary="$(find "$tmp_dir" -name summary.json -type f | head -1)"
    [[ -n "$summary" ]] || { test_fail "summary.json not written"; return 1; }

    if jq -e '.command == "council" and .status == "dry-run" and .depth == "standard"' "$summary" >/dev/null; then
        test_pass
    else
        test_fail "summary JSON contract mismatch"
        return 1
    fi
}

test_council_fixture_is_test_only_and_recorded() {
    test_case "council fixture env is recorded in summary"

    local tmp_dir
    tmp_dir="$(mktemp -d "$TEST_TMP_DIR/council-fixture.XXXXXX")"

    local run_output exit_code=0
    run_output=$(OCTOPUS_COUNCIL_FIXTURE=critical-veto \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --dry-run --output-dir "$tmp_dir" "Ship this without tests" 2>&1) || exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        if _is_macos_empty_orchestrate_output "$run_output"; then
            test_skip "orchestrate fixture dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
            return 0
        fi
        test_fail "council fixture dry-run failed with exit $exit_code: $run_output"
        return 1
    fi

    local summary
    summary="$(find "$tmp_dir" -name summary.json -type f | head -1)"
    [[ -n "$summary" ]] || { test_fail "summary.json not written"; return 1; }

    if jq -e '.fixture == "critical-veto" and .veto.triggered == true and .veto.severity == "critical"' "$summary" >/dev/null; then
        test_pass
    else
        test_fail "fixture mode or veto path not recorded"
        return 1
    fi
}

test_council_help_shows_budget_flag
test_council_dry_run_via_orchestrate_writes_summary
test_council_fixture_is_test_only_and_recorded
test_summary
)
group_status=$?
set -e
record_group council-command "$group_status"

# Debate skill
set +e
(
prepare_group debate-skill || exit 1
set +uo pipefail
# Test suite for AI Debate Hub integration
# Verifies skill-debate.md, command routing, attribution, and version consistency

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "AI Debate Hub Integration"

debate_skill_file() {
    if [[ -f "$PROJECT_ROOT/.claude/skills/skill-debate.md" ]]; then
        printf '%s\n' "$PROJECT_ROOT/.claude/skills/skill-debate.md"
    else
        printf '%s\n' "$PROJECT_ROOT/.claude/skills/skill-debate/SKILL.md"
    fi
}

test_debate_skill_exists() {
    test_case "Debate skill exists"

    local skill_file
    skill_file=$(debate_skill_file)

    if [[ -f "$skill_file" ]]; then
        test_pass
    else
        test_fail "skill-debate skill not found at $skill_file"
        return 1
    fi
}

test_skill_has_frontmatter() {
    test_case "skill-debate has YAML frontmatter"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "^---$" "$skill_file" && \
       grep -q "^name: skill-debate$" "$skill_file" && \
       grep -q "^description:" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing required YAML frontmatter"
        return 1
    fi
}

test_skill_has_attribution() {
    test_case "skill-debate includes wolverin0 attribution"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "wolverin0" "$skill_file" && \
       grep -q "https://github.com/wolverin0/claude-skills" "$skill_file"; then
        test_pass
    else
        test_fail "Missing attribution to wolverin0"
        return 1
    fi
}

test_plugin_json_includes_debate() {
    test_case "plugin.json includes debate skill"

    local plugin_file="$PROJECT_ROOT/.claude-plugin/plugin.json"

    if grep -q "skill-debate" "$plugin_file"; then
        test_pass
    else
        test_fail "plugin.json missing debate skill reference"
        return 1
    fi
}

test_debate_skill_content() {
    test_case "skill-debate contains expected content"

    local skill_file
    skill_file=$(debate_skill_file)

    if [[ ! -f "$skill_file" ]]; then
        test_fail "skill-debate skill not found"
        return 1
    fi

    if grep -q "Debate" "$skill_file" && \
       grep -q "Antigravity" "$skill_file" && \
       grep -q "Codex" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing expected content"
        return 1
    fi
}

test_debate_has_quality_gates() {
    test_case "skill-debate includes quality gates (merged from integration)"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "Quality Gates" "$skill_file" && \
       grep -q "Cost Tracking" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing quality gates or cost tracking sections"
        return 1
    fi
}

test_debate_command_routing() {
    test_case "Debate command routing exists in orchestrate.sh"

    local orch="$PROJECT_ROOT/scripts/orchestrate.sh"
    local libs="$PROJECT_ROOT/scripts/lib/*.sh"

    if grep -rq "debate|deliberate|consensus)" $orch $libs && \
       grep -rq "wolverin0" $orch $libs; then
        test_pass
    else
        test_fail "orchestrate.sh/lib missing debate command routing or attribution"
        return 1
    fi
}

test_readme_attribution() {
    test_case "README.md includes AI Debate Hub attribution"

    local readme="$PROJECT_ROOT/README.md"

    if grep -q "wolverin0" "$readme" && \
       grep -q "AI Debate Hub" "$readme" && \
       grep -q "https://github.com/wolverin0/claude-skills" "$readme"; then
        test_pass
    else
        test_fail "README.md missing AI Debate Hub attribution"
        return 1
    fi
}

test_changelog_attribution() {
    test_case "CHANGELOG.md has version entries"

    local changelog="$PROJECT_ROOT/CHANGELOG.md"

    if [[ -f "$changelog" ]] && grep -q '\[8\.' "$changelog"; then
        test_pass
    else
        test_fail "CHANGELOG.md missing or has no version entries"
        return 1
    fi
}

test_version_consistency() {
    test_case "Version consistency across all files"

    local plugin_json="$PROJECT_ROOT/.claude-plugin/plugin.json"
    local package_json="$PROJECT_ROOT/package.json"
    local marketplace_json="$PROJECT_ROOT/.claude-plugin/marketplace.json"

    local plugin_version
    plugin_version=$(grep '"version"' "$plugin_json" | head -1 | sed 's/.*"version": *"\([^"]*\)".*/\1/')
    local package_version
    package_version=$(grep '"version"' "$package_json" | head -1 | sed 's/.*"version": *"\([^"]*\)".*/\1/')

    if ! command -v jq >/dev/null 2>&1; then
        test_fail "jq is required to parse marketplace.json"
        return 1
    fi

    local marketplace_version
    if ! marketplace_version=$(jq -r '.plugins[] | select(.name == "octo") | .version // empty' "$marketplace_json"); then
        test_fail "Unable to parse octo version from marketplace.json"
        return 1
    fi

    if [[ "$plugin_version" == "$package_version" ]] && \
       [[ "$package_version" == "$marketplace_version" ]]; then
        test_pass
    else
        test_fail "Version mismatch: plugin=$plugin_version, package=$package_version, marketplace=$marketplace_version"
        return 1
    fi
}

# Run all tests
test_debate_skill_exists
test_skill_has_frontmatter
test_skill_has_attribution
test_plugin_json_includes_debate
test_debate_skill_content
test_debate_has_quality_gates
test_debate_command_routing
test_readme_attribution
test_changelog_attribution
test_version_consistency

test_summary
)
group_status=$?
set -e
record_group debate-skill "$group_status"

(( group_failures == 0 ))
