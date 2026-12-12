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

# Error learning
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# tests/unit/test-error-learning.sh
# Tests error learning loop (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Error Learning Loop"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_record_error_function_exists() {
    test_case "record_error function exists"

    if grep -q "record_error()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "record_error function not found"
    fi
}

test_search_similar_errors_function_exists() {
    test_case "search_similar_errors function exists"

    if grep -q "search_similar_errors()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "search_similar_errors function not found"
    fi
}


test_search_similar_errors_returns_single_zero() {
    test_case "search_similar_errors returns a single zero when there are no matches"

    local tmp_workspace output
    tmp_workspace=$(mktemp -d)
    mkdir -p "$tmp_workspace/.octo/errors"
    printf '%s
' "unrelated error" > "$tmp_workspace/.octo/errors/error-log.md"

    output=$(WORKSPACE_DIR="$tmp_workspace" bash -c '
        source "$1/scripts/lib/quality.sh" 2>/dev/null
        search_similar_errors "react act test"
    ' _ "$PROJECT_ROOT")

    rm -rf "$tmp_workspace"
    if [[ "$output" == "0" ]]; then
        test_pass
    else
        test_fail "expected exactly one zero, got: $(printf %q "$output")"
    fi
}
test_flag_repeat_error_function_exists() {
    test_case "flag_repeat_error function exists"

    if grep -q "flag_repeat_error()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "flag_repeat_error function not found"
    fi
}

test_error_format() {
    test_case "Error format includes required fields"

    local func_body
    func_body=$(sed -n '/^record_error()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "### ERROR |" && \
       echo "$func_body" | grep -q "Task:" && \
       echo "$func_body" | grep -q "Error:" && \
       echo "$func_body" | grep -q "Root Cause:" && \
       echo "$func_body" | grep -q "Prevention:"; then
        test_pass
    else
        test_fail "Error format missing required fields"
    fi
}

test_error_cap_100() {
    test_case "Error log capped at 100 entries"

    local func_body
    func_body=$(sed -n '/^record_error()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "100"; then
        test_pass
    else
        test_fail "100 entry cap not found"
    fi
}

test_error_recording_in_spawn_agent() {
    test_case "record_error called in spawn_agent failure path"

    if grep -B 2 -A 2 "record_error.*spawn_agent" "$ALL_SRC" | grep -q "record_error"; then
        test_pass
    else
        test_fail "record_error not called in spawn_agent failure"
    fi
}

test_error_context_in_retries() {
    test_case "Error context injected into retry prompts"

    local retry_body
    retry_body=$(sed -n '/^retry_failed_subtasks()/,/^}/p' "$ALL_SRC")
    if echo "$retry_body" | grep -q "search_similar_errors" && echo "$retry_body" | grep -q "RETRY CONTEXT"; then
        test_pass
    else
        test_fail "Error context not injected into retries"
    fi
}

test_repeat_detection() {
    test_case "Repeat error detection triggers structured decision"

    local func_body
    func_body=$(sed -n '/^flag_repeat_error()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "write_structured_decision" && echo "$func_body" | grep -q "ge 2"; then
        test_pass
    else
        test_fail "Repeat detection not properly implemented"
    fi
}

test_dry_run_with_error_learning() {
    test_case "Dry-run works with error learning code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?
    if [[ $exit_code -eq 130 ]]; then
        exit 130
    fi

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_record_error_function_exists
test_search_similar_errors_function_exists
test_search_similar_errors_returns_single_zero
test_flag_repeat_error_function_exists
test_error_format
test_error_cap_100
test_error_recording_in_spawn_agent
test_error_context_in_retries
test_repeat_detection
test_dry_run_with_error_learning

rm -f "$ALL_SRC"
test_summary
)
group_status=$?
set -e
record_group error-learning "$group_status"

# Learning scope
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Learned state never crosses projects or worktrees (sail-cruisey #3244: a
# codex prompt for one worktree carried another worktree's review-prompt path
# through the global heuristic pattern store).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Learning scope"

export HOME="$TEST_TMP_DIR/home"
export WORKSPACE_DIR="$HOME/.claude-octopus"
export PLUGIN_DIR="$REPO_ROOT"
mkdir -p "$WORKSPACE_DIR"
log() { :; }
source "$REPO_ROOT/scripts/lib/intelligence.sh"
source "$REPO_ROOT/scripts/lib/provider-lockout.sh"
PATTERNS="$HOME/.claude-octopus/.octo/patterns.jsonl"

# Two worktrees with the same layout; only B's run mentions its review prompt.
make_tree() {
    local dir="$1"
    mkdir -p "$dir/skills/blocks" "$dir/notes"
    printf 'skill\n' > "$dir/skills/blocks/simplify.md"
    printf 'prompt\n' > "$dir/notes/review-prompt.md"
    git -C "$dir" init -q
}
A="$TEST_TMP_DIR/worktree-a"; B="$TEST_TMP_DIR/worktree-b"
make_tree "$A"; make_tree "$B"
B_REAL="$(cd "$B" && pwd -P)"

RESULT="$TEST_TMP_DIR/result.md"
printf 'Read skills/blocks/simplify.md and notes/review-prompt.md.\nAlso %s/notes/review-prompt.md and ../outside/secret.md.\n' "$B_REAL" > "$RESULT"
for _ in 1 2; do PROJECT_ROOT="$B" record_run_pattern codex "review" "$RESULT"; done

test_case "a recorded pattern carries its scope root and only relative in-tree paths"
if jq -e --arg root "$B_REAL" -s 'length == 2 and all(.[]; .root == $root and .files == "notes/review-prompt.md,skills/blocks/simplify.md")' "$PATTERNS" >/dev/null; then test_pass
else test_fail "patterns: $(cat "$PATTERNS")"; fi

test_case "the same worktree still gets its learned hint"
hint="$(PROJECT_ROOT="$B" build_heuristic_context "Edit skills/blocks/simplify.md")"
if [[ "$hint" == *"notes/review-prompt.md"* ]]; then test_pass; else test_fail "hint: '$hint'"; fi

test_case "another worktree with the same files gets nothing from B"
hint="$(PROJECT_ROOT="$A" build_heuristic_context "Edit skills/blocks/simplify.md")"
if [[ -z "$hint" ]]; then test_pass; else test_fail "leaked hint: '$hint'"; fi

test_case "legacy patterns with no scope root are ignored"
for _ in 1 2; do printf '%s\n' '{"ts":"2026-10-09T00:00:00Z","agent":"codex","prompt_sig":"x","files":"skills/blocks/simplify.md,notes/review-prompt.md"}' >> "$PATTERNS"; done
printf '%s\n' 'not json {' >> "$PATTERNS"
hint="$(PROJECT_ROOT="$A" build_heuristic_context "Edit skills/blocks/simplify.md")"
if [[ -z "$hint" ]]; then test_pass; else test_fail "legacy hint: '$hint'"; fi

test_case "a malformed line does not hide later in-scope patterns"
# Malformed line first, then the only valid records, so a parser that stops
# at the bad line returns nothing.
saved_patterns="$TEST_TMP_DIR/patterns.saved"
cp "$PATTERNS" "$saved_patterns"
{ printf '%s\n' 'not json {'; grep -F "\"root\":\"$B_REAL\"" "$saved_patterns"; } > "$PATTERNS"
first_line="$(head -1 "$PATTERNS")"
hint="$(PROJECT_ROOT="$B" build_heuristic_context "Edit skills/blocks/simplify.md")"
cp "$saved_patterns" "$PATTERNS"
if [[ "$first_line" == "not json {" && "$hint" == *"notes/review-prompt.md"* ]]; then test_pass; else test_fail "hint: '$hint'"; fi

test_case "a symlink that leaves the worktree is not an in-scope path"
OUTSIDE="$TEST_TMP_DIR/outside"; mkdir -p "$OUTSIDE/dir"
printf 'secret\n' > "$OUTSIDE/secret.md"; printf 'x\n' > "$OUTSIDE/dir/inner.md"
ln -s "$OUTSIDE/secret.md" "$B/notes/linked.md"
ln -s "$OUTSIDE/dir" "$B/linkdir"
if ! octo_project_scope_has_path "$B_REAL" notes/linked.md &&
   ! octo_project_scope_has_path "$B_REAL" linkdir/inner.md &&
   octo_project_scope_has_path "$B_REAL" notes/review-prompt.md; then test_pass
else test_fail "a symlinked path outside the worktree was accepted"; fi

test_case "provider history from one worktree is not read in another"
PROJECT_ROOT="$B" append_provider_history codex tangle "task" "worktree B learning"
ctx_b="$(PROJECT_ROOT="$B" build_provider_context codex)"
ctx_a="$(PROJECT_ROOT="$A" build_provider_context codex)"
if [[ "$ctx_b" == *"worktree B learning"* && -z "$ctx_a" ]]; then test_pass
else test_fail "B: '${ctx_b:0:80}' A: '${ctx_a:0:80}'"; fi

test_summary
)
group_status=$?
set -e
record_group learning-scope "$group_status"

# Strategy rotation
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Tests for strategy-rotation PostToolUse hook
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "strategy-rotation PostToolUse hook"

HOOK="$PROJECT_ROOT/hooks/strategy-rotation.sh"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Hook file exists and is executable ───────────────────────────────

if [[ -f "$HOOK" ]]; then
    pass "Hook script exists"
else
    fail "Hook script exists" "file not found: $HOOK"
fi

if [[ -x "$HOOK" ]]; then
    pass "Hook script is executable"
else
    fail "Hook script is executable" "not executable: $HOOK"
fi

# ── Hook exists on disk (opt-in — not registered in hooks.json by default) ──

if [[ -x "$HOOK" ]]; then
    pass "Hook script exists and is executable"
else
    fail "Hook script exists and is executable" "strategy-rotation.sh not found or not executable"
fi

# ── Hook has PostToolUse-compatible interface ─────────────────────────

if grep -q 'tool_name\|TOOL_NAME\|PostToolUse' "$HOOK" 2>/dev/null; then
    pass "Hook reads tool context (PostToolUse compatible)"
else
    fail "Hook reads tool context" "no tool_name/PostToolUse pattern"
fi

# ── Hook targets Bash/Edit/Write operations ─────────────────────────

if grep -q 'Bash\|Edit\|Write' "$HOOK" 2>/dev/null; then
    pass "Hook targets Bash, Edit, and Write operations"
else
    fail "Hook targets Bash, Edit, and Write" "expected Bash|Edit|Write in hook"
fi

# ── Threshold env var documented ─────────────────────────────────────

if grep -q 'OCTO_STRATEGY_ROTATION_THRESHOLD' "$HOOK" 2>/dev/null; then
    pass "Threshold env var OCTO_STRATEGY_ROTATION_THRESHOLD documented"
else
    fail "Threshold env var documented" "OCTO_STRATEGY_ROTATION_THRESHOLD not found in hook"
fi

# Verify default threshold is 2
if grep -qE 'THRESHOLD.*:-2|default.*2' "$HOOK" 2>/dev/null; then
    pass "Default threshold is 2"
else
    fail "Default threshold is 2" "expected default of 2 for threshold"
fi

# ── Kill switch env var documented ───────────────────────────────────

if grep -q 'OCTO_STRATEGY_ROTATION' "$HOOK" 2>/dev/null; then
    pass "Kill switch env var OCTO_STRATEGY_ROTATION documented"
else
    fail "Kill switch env var documented" "OCTO_STRATEGY_ROTATION not found in hook"
fi

if grep -qE 'OCTO_STRATEGY_ROTATION.*off' "$HOOK" 2>/dev/null; then
    pass "Kill switch checks for 'off' value"
else
    fail "Kill switch checks for 'off' value" "expected off check for OCTO_STRATEGY_ROTATION"
fi

# ── State file uses session ID ───────────────────────────────────────

if grep -q 'octopus-failures-' "$HOOK" 2>/dev/null; then
    pass "State file uses octopus-failures prefix"
else
    fail "State file uses octopus-failures prefix" "expected /tmp/octopus-failures- pattern"
fi

if grep -q 'CLAUDE_SESSION_ID' "$HOOK" 2>/dev/null; then
    pass "State file scoped to session ID"
else
    fail "State file scoped to session ID" "expected CLAUDE_SESSION_ID in state file path"
fi

# ── Tracks consecutive failures ──────────────────────────────────────

if grep -q 'consecutive' "$HOOK" 2>/dev/null; then
    pass "Tracks consecutive failure count"
else
    fail "Tracks consecutive failure count" "missing consecutive tracking"
fi

# ── Resets on success ────────────────────────────────────────────────

if grep -qE 'consecutive.*0|Reset on success' "$HOOK" 2>/dev/null; then
    pass "Resets counter on success"
else
    fail "Resets counter on success" "missing success reset logic"
fi

# ── Emits additionalContext ──────────────────────────────────────────

if grep -q 'additionalContext' "$HOOK" 2>/dev/null; then
    pass "Returns additionalContext in hook output"
else
    fail "Returns additionalContext in hook output" "missing additionalContext"
fi

if grep -q 'STRATEGY ROTATION' "$HOOK" 2>/dev/null; then
    pass "Rotation message contains STRATEGY ROTATION label"
else
    fail "Rotation message contains STRATEGY ROTATION label" "missing label"
fi

# ── Conservative failure detection ───────────────────────────────────

if grep -q 'exit_code\|exitCode' "$HOOK" 2>/dev/null; then
    pass "Checks exit code for Bash failures"
else
    fail "Checks exit code for Bash failures" "missing exit code check"
fi

if grep -qE 'error|failed' "$HOOK" 2>/dev/null; then
    pass "Checks for error/failed in tool output"
else
    fail "Checks for error/failed in tool output" "missing error pattern check"
fi

# ── Stdin timeout guard ──────────────────────────────────────────────

if grep -q 'timeout.*cat\|timeout 3 cat' "$HOOK" 2>/dev/null; then
    pass "Has timeout-guarded stdin read"
else
    fail "Has timeout-guarded stdin read" "missing timeout cat pattern"
fi

# ── Skill files mention strategy rotation ────────────────────────────

SKILL_LOOP="$(resolve_claude_skill_path "skill-iterative-loop")"
SKILL_DEBUG="$(resolve_claude_skill_path "skill-debug")"
SKILL_TDD="$(resolve_claude_skill_path "skill-tdd")"

if grep -qi 'strategy rotation' "$SKILL_LOOP" 2>/dev/null; then
    pass "skill-iterative-loop.md mentions strategy rotation"
else
    fail "skill-iterative-loop.md mentions strategy rotation" "missing section"
fi

if grep -qi 'strategy rotation' "$SKILL_DEBUG" 2>/dev/null; then
    pass "skill-debug.md mentions strategy rotation"
else
    fail "skill-debug.md mentions strategy rotation" "missing section"
fi

if grep -qi 'strategy rotation' "$SKILL_TDD" 2>/dev/null; then
    pass "skill-tdd.md mentions strategy rotation"
else
    fail "skill-tdd.md mentions strategy rotation" "missing section"
fi

# ── Rotation advice content quality ──────────────────────────────────

if grep -q 'different approach\|fundamentally different' "$HOOK" 2>/dev/null; then
    pass "Rotation advice suggests different approach"
else
    fail "Rotation advice suggests different approach" "missing different approach guidance"
fi

if grep -q 'root cause' "$HOOK" 2>/dev/null; then
    pass "Rotation advice mentions root cause investigation"
else
    fail "Rotation advice mentions root cause investigation" "missing root cause guidance"
fi

# ── No prohibited references ─────────────────────────────────────────

if grep -qi 'temm1e\|FailureTracker' "$HOOK" 2>/dev/null; then
    fail "No prohibited attribution references" "found prohibited name in hook"
else
    pass "No prohibited attribution references"
fi
test_summary
)
group_status=$?
set -e
record_group strategy-rotation "$group_status"

(( group_failures == 0 ))
