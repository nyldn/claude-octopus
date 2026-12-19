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

# Write intent
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# tests/unit/test-write-intent.sh
# Enforces the write-intent principle (agents/principles/write-intent.md):
#   - Mode-switch commands MUST carry the idempotence check in their instructions
#   - Version-advisory hook MUST exist and be wired into SessionStart hooks.json
#   - Principle file itself MUST exist and be well-formed
#
# Regression target: the v9.29 bug where /octo:dev silently created
# .claude/claude-octopus.local.md for a user already in default Dev Work Mode.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Write-intent principle enforcement (v9.30+)"

version_ge() {
    local lhs="${1#v}"
    local rhs="${2#v}"
    local IFS=.
    local -a lhs_parts rhs_parts
    read -r -a lhs_parts <<< "$lhs"
    read -r -a rhs_parts <<< "$rhs"

    local i lhs_part rhs_part
    for i in 0 1 2; do
        lhs_part="${lhs_parts[$i]:-0}"
        rhs_part="${rhs_parts[$i]:-0}"
        if ((10#$lhs_part > 10#$rhs_part)); then
            return 0
        fi
        if ((10#$lhs_part < 10#$rhs_part)); then
            return 1
        fi
    done

    return 0
}

# ═══════════════════════════════════════════════════════════════════════════════
# Principle file exists and is well-formed
# ═══════════════════════════════════════════════════════════════════════════════

test_principle_file_exists() {
    test_case "agents/principles/write-intent.md exists"
    if [[ -f "$PROJECT_ROOT/agents/principles/write-intent.md" ]]; then
        test_pass
    else
        test_fail "principle file not found"
    fi
}

test_principle_has_idempotence_section() {
    test_case "principle mandates idempotence check before Write"
    local content
    content=$(<"$PROJECT_ROOT/agents/principles/write-intent.md")
    if grep -qi "idempotence\|already match\|skip the Write" <<< "$content"; then
        test_pass
    else
        test_fail "principle does not mention idempotence / already-matching state"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# /octo:dev retired in v12 (replaced by /octo:km off)
# ═══════════════════════════════════════════════════════════════════════════════

test_dev_checks_existing_state_first() {
    test_case "retired dev.md is removed and mapped to /octo:km off"
    if [[ ! -e "$PROJECT_ROOT/commands/dev.md" ]] &&
       jq -e '.removed_in_v12.dev.destination == "km" and .removed_in_v12.dev.replacement == "/octo:km off"' "$PROJECT_ROOT/config/command-compatibility.json" >/dev/null; then
        test_pass
    else
        test_fail "dev.md should be retired in v12 and mapped to /octo:km off"
    fi
}

test_dev_references_write_intent_principle() {
    test_case "replacement /octo:km documents Dev Work mode and write-intent principle"
    local content
    content=$(<"$PROJECT_ROOT/commands/km.md")
    if grep -q 'write-intent\.md\|write-intent-principle' <<< "$content" &&
       grep -qi 'Dev Work' <<< "$content"; then
        test_pass
    else
        test_fail "km.md does not reference write-intent.md and Dev Work mode"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# /octo:km carries the idempotence guard
# ═══════════════════════════════════════════════════════════════════════════════

test_km_checks_existing_state_first() {
    test_case "/octo:km instructions check current state before writing"
    local content
    content=$(<"$PROJECT_ROOT/commands/km.md")
    if grep -qi "do not create the file\|Do not rewrite the file" <<< "$content"; then
        test_pass
    else
        test_fail "km.md does not instruct 'do not create/rewrite' when target mode matches current"
    fi
}

test_km_references_write_intent_principle() {
    test_case "/octo:km cross-references the write-intent principle"
    local content
    content=$(<"$PROJECT_ROOT/commands/km.md")
    if grep -q 'write-intent\.md\|write-intent-principle' <<< "$content"; then
        test_pass
    else
        test_fail "km.md does not reference agents/principles/write-intent.md"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Version-advisory SessionStart hook
# ═══════════════════════════════════════════════════════════════════════════════

test_version_advisory_hook_exists() {
    test_case "hooks/version-advisory.sh exists and is executable"
    local hook="$PROJECT_ROOT/hooks/version-advisory.sh"
    if [[ -f "$hook" && -x "$hook" ]]; then
        test_pass
    else
        test_fail "hook missing or not executable: $hook"
    fi
}

test_version_advisory_wired_in_hooks_json() {
    test_case "version-advisory.sh wired through SessionStart hooks"
    local hooks_json="$PROJECT_ROOT/hooks/claude-hooks.json"
    local dispatcher="$PROJECT_ROOT/hooks/session-start-dispatch.sh"
    if command -v jq >/dev/null 2>&1; then
        local found
        found=$(jq -r '(.hooks // .) | .SessionStart[]?.hooks[]?.command // empty' "$hooks_json" 2>/dev/null | grep -c 'session-start-dispatch\.sh' || true)
        found=${found:-0}
        if [[ "$found" -ge 1 ]] && grep -q 'version-advisory\.sh' "$dispatcher"; then
            test_pass
        else
            test_fail "hooks.json has no SessionStart session-start-dispatch.sh wiring version-advisory.sh"
        fi
    else
        if grep -q 'session-start-dispatch\.sh' "$hooks_json" && grep -q 'version-advisory\.sh' "$dispatcher"; then
            test_pass
        else
            test_fail "hooks.json does not wire version-advisory.sh via session-start-dispatch.sh"
        fi
    fi
}

test_version_advisory_skips_on_first_run() {
    test_case "version-advisory.sh exits silently when setup-complete marker is absent"
    local hook="$PROJECT_ROOT/hooks/version-advisory.sh"
    # Simulate: fresh HOME with no .setup-complete, stubbed plugin root
    local tmpdir
    tmpdir=$(mktemp -d)
    local output
    output=$(HOME="$tmpdir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$hook" 2>&1 || true)
    rm -rf "$tmpdir"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "first-run should be silent, got output: $output"
    fi
}

test_version_advisory_seeds_on_unknown_last_seen() {
    test_case "version-advisory.sh seeds state.json silently when last_seen_version missing"
    local hook="$PROJECT_ROOT/hooks/version-advisory.sh"
    local tmpdir
    tmpdir=$(mktemp -d)
    mkdir -p "$tmpdir/.claude-octopus"
    touch "$tmpdir/.claude-octopus/.setup-complete"
    local output
    output=$(HOME="$tmpdir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$hook" 2>&1 || true)
    local seeded
    seeded=$(jq -r '.last_seen_version // empty' "$tmpdir/.claude-octopus/state.json" 2>/dev/null)
    rm -rf "$tmpdir"
    if [[ -z "$output" && -n "$seeded" ]]; then
        test_pass
    else
        test_fail "expected silent seed; got output='$output' seeded='$seeded'"
    fi
}

test_version_advisory_emits_on_version_change() {
    test_case "version-advisory.sh emits advisory when version jumps"
    local hook="$PROJECT_ROOT/hooks/version-advisory.sh"
    local current_version
    current_version=$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")
    local min_version="9.28.0"
    local tmpdir
    tmpdir=$(mktemp -d)
    mkdir -p "$tmpdir/.claude-octopus"
    touch "$tmpdir/.claude-octopus/.setup-complete"
    # Seed state with a stale old version
    printf '{"last_seen_version":"%s"}\n' "$min_version" > "$tmpdir/.claude-octopus/state.json"
    local output
    output=$(HOME="$tmpdir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$hook" 2>&1 || true)
    rm -rf "$tmpdir"
    if version_ge "$current_version" "$min_version" &&
       jq -e --arg old "$min_version" --arg current "$current_version" '
           (.systemMessage // "") as $msg
           | (has("hookSpecificOutput") | not)
             and ($msg | contains($old))
             and ($msg | contains($current))
             and ($msg | contains("/octo:whats-new"))
       ' <<<"$output" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "advisory is not valid SessionStart hook JSON. Got: $output"
    fi
}

test_version_advisory_silent_when_no_change() {
    test_case "version-advisory.sh stays silent on second run (same version)"
    local hook="$PROJECT_ROOT/hooks/version-advisory.sh"
    local tmpdir
    tmpdir=$(mktemp -d)
    mkdir -p "$tmpdir/.claude-octopus"
    touch "$tmpdir/.claude-octopus/.setup-complete"
    # First run: seeds silently
    HOME="$tmpdir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$hook" >/dev/null 2>&1 || true
    # Second run: should produce nothing
    local output
    output=$(HOME="$tmpdir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$hook" 2>&1 || true)
    rm -rf "$tmpdir"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected silent second run, got: $output"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# RUN
# ═══════════════════════════════════════════════════════════════════════════════

test_principle_file_exists
test_principle_has_idempotence_section
test_dev_checks_existing_state_first
test_dev_references_write_intent_principle
test_km_checks_existing_state_first
test_km_references_write_intent_principle
test_version_advisory_hook_exists
test_version_advisory_wired_in_hooks_json
test_version_advisory_skips_on_first_run
test_version_advisory_seeds_on_unknown_last_seen
test_version_advisory_emits_on_version_change
test_version_advisory_silent_when_no_change

test_summary
)
group_status=$?
set -e
record_group write-intent "$group_status"

(( group_failures == 0 ))
