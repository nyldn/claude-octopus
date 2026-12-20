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

# Mandatory compliance
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Tests that all commands/skills calling orchestrate.sh have MANDATORY COMPLIANCE enforcement
# Prevents Claude from rationalizing workflow bypass
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "that all commands/skills calling orchestrate.sh have MANDATORY COMPLIANCE enforcement"


pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Commands that call orchestrate.sh MUST have MANDATORY COMPLIANCE ─────────
# Exceptions: utility commands that don't run multi-LLM workflows

EXEMPT_COMMANDS="octo-auto octo-careful octo-doctor octo-freeze octo-guard octo-guide octo-history octo-km octo-model-config octo-setup octo-unfreeze"

for f in "$PROJECT_ROOT"/.cursor-plugin/commands/octo-*.md; do
    name=$(basename "$f" .md)

    # Skip exempt utility commands
    if echo " $EXEMPT_COMMANDS " | grep -q " $name "; then
        continue
    fi

    uses_orchestrate=$(grep -c 'orchestrate\.sh' "$f" 2>/dev/null || true)

    if [[ "$uses_orchestrate" -gt 0 ]]; then
        if grep -q 'MANDATORY COMPLIANCE' "$f" 2>/dev/null; then
            pass "$name has MANDATORY COMPLIANCE (uses orchestrate.sh)"
        else
            fail "$name missing MANDATORY COMPLIANCE" "calls orchestrate.sh but has no enforcement block"
        fi
    fi
done

# ── Skills that call orchestrate.sh MUST have enforcement ────────────────────
# Exceptions: utility skills, template-only skills

# flow-define is a pilot for skills/blocks/enforcement-patterns.md, which names
# stacked MANDATORY/CRITICAL as emphasis inflation, and for CLAUDE.md's guidance
# that the same emphasis degrades Fable 5. It still states each step and what
# would be wrong; it just states each rule once instead of three times. The
# contract below is unchanged for every other skill until this one is reviewed.
# Context Detection calls the runtime only to read the saved mode.
EXEMPT_SKILLS="skill-doctor sys-configure skill-finish-branch skill-verification-gate skill-verify flow-define skill-context-detection"

for f in "$PROJECT_ROOT"/skills/*/SKILL.md; do
    name=$(basename "$(dirname "$f")")

    if echo " $EXEMPT_SKILLS " | grep -q " $name "; then
        continue
    fi

    uses_orchestrate=$(grep -c 'orchestrate\.sh' "$f" 2>/dev/null || true)

    if [[ "$uses_orchestrate" -gt 0 ]]; then
        if ! contract_text="$(read_skill_contract "$f")"; then
            fail "$name contract unreadable" "a referenced skill resource is missing or unreadable"
        elif grep -c 'MANDATORY COMPLIANCE\|EXECUTION CONTRACT.*MANDATORY\|CANNOT SKIP' <<< "$contract_text" >/dev/null; then
            pass "$name has enforcement (uses orchestrate.sh)"
        else
            fail "$name missing enforcement" "calls orchestrate.sh but has no MANDATORY COMPLIANCE or EXECUTION CONTRACT"
        fi
    fi
done

# ── Enforcement blocks must include PROHIBITED ───────────────────────────────

for f in "$PROJECT_ROOT"/.cursor-plugin/commands/octo-*.md "$PROJECT_ROOT"/skills/*/SKILL.md; do
    if grep -q 'MANDATORY COMPLIANCE' "$f" 2>/dev/null; then
        name=$(basename "$f" .md)
        [[ "$name" == "SKILL" ]] && name=$(basename "$(dirname "$f")")
        if grep -q 'PROHIBITED' "$f" 2>/dev/null; then
            pass "$name enforcement includes PROHIBITED list"
        else
            fail "$name enforcement weak" "has MANDATORY COMPLIANCE but no PROHIBITED list"
        fi
    fi
done
test_summary
)
group_status=$?
set -e
record_group mandatory-compliance "$group_status"

# Coverage audit
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Tests for skill-coverage-audit: codepath tracing, test mapping, auto-generation (CONSOLIDATED-10)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "skill-coverage-audit: codepath tracing, test mapping, auto-generation (CONSOLIDATED-10)"

SKILL_FILE="$(resolve_claude_skill_path "skill-coverage-audit")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

assert_contains() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && pass "$label" || fail "$label" "missing: $pattern"
}

assert_not_contains() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && fail "$label" "should not contain: $pattern" || pass "$label"
}

SKILL_CONTENT=$(<"$SKILL_FILE")

# ── File exists ──────────────────────────────────────────────────────────────

if [[ -f "$SKILL_FILE" ]]; then
  pass "skill-coverage-audit.md exists"
else
  fail "skill-coverage-audit.md exists" "file not found at $SKILL_FILE"
fi

# ── YAML frontmatter structure ───────────────────────────────────────────────

FIRST_LINE=$(head -n 1 "$SKILL_FILE")
if [[ "$FIRST_LINE" == "---" ]]; then
  pass "frontmatter: opening delimiter present"
else
  fail "frontmatter: opening delimiter present" "first line is not ---"
fi

CLOSING_DELIM=$(tail -n +2 "$SKILL_FILE" | grep -c '^---$' || true)
if [[ "$CLOSING_DELIM" -ge 1 ]]; then
  pass "frontmatter: closing delimiter present"
else
  fail "frontmatter: closing delimiter present" "no closing --- found"
fi

# Extract frontmatter (between first and second ---)
FRONTMATTER=$(awk '/^---$/{if(++count==2) exit} count==1' "$SKILL_FILE")

# ── Required frontmatter fields ──────────────────────────────────────────────

assert_contains "$FRONTMATTER" "^name: skill-coverage-audit" "frontmatter: name field is skill-coverage-audit"

assert_contains "$FRONTMATTER" "coverage-audit" "frontmatter: aliases include coverage-audit"

assert_contains "$FRONTMATTER" "test-coverage" "frontmatter: aliases include test-coverage"

assert_contains "$FRONTMATTER" "description:" "frontmatter: description field present"

assert_contains "$FRONTMATTER" "trigger:" "frontmatter: trigger field present"

# ── Trigger phrases ──────────────────────────────────────────────────────────

assert_contains "$FRONTMATTER" "coverage" "frontmatter: trigger mentions coverage"

assert_contains "$FRONTMATTER" "untested" "frontmatter: trigger mentions untested"

assert_contains "$FRONTMATTER" "generate tests" "frontmatter: trigger mentions generate tests"

# ── Section: Codepath Tracing ────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "Codepath Tracing" "section: codepath tracing present"

assert_contains "$SKILL_CONTENT" "Conditionals" "codepath tracing: covers conditionals"

assert_contains "$SKILL_CONTENT" "Error paths" "codepath tracing: covers error paths"

assert_contains "$SKILL_CONTENT" "Function calls" "codepath tracing: covers function calls"

assert_contains "$SKILL_CONTENT" "Guard clauses" "codepath tracing: covers guard clauses"

assert_contains "$SKILL_CONTENT" "Loop boundaries" "codepath tracing: covers loop boundaries"

assert_contains "$SKILL_CONTENT" "Codepath Inventory" "codepath tracing: has inventory template"

# ── Section: Quality Scoring ─────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "Quality Scoring" "section: quality scoring present"

assert_contains "$SKILL_CONTENT" "Behavior.*edge cases" "quality scoring: has full coverage tier"

assert_contains "$SKILL_CONTENT" "Happy path" "quality scoring: has happy path tier"

assert_contains "$SKILL_CONTENT" "Smoke test" "quality scoring: has smoke test tier"

assert_contains "$SKILL_CONTENT" "No test found" "quality scoring: has no-test tier"

assert_contains "$SKILL_CONTENT" "Coverage Map" "quality scoring: has coverage map template"

# ── Section: ASCII Coverage Diagram ──────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "Coverage Diagram" "section: ASCII coverage diagram present"

assert_contains "$SKILL_CONTENT" "COVERAGE:.*paths tested" "diagram: has coverage summary line"

assert_contains "$SKILL_CONTENT" "Code paths:" "diagram: has code paths breakdown"

assert_contains "$SKILL_CONTENT" "GAPS:.*paths need tests" "diagram: has gaps summary"

assert_contains "$SKILL_CONTENT" "BY TYPE:" "diagram: has type breakdown"

assert_contains "$SKILL_CONTENT" "BY RISK:" "diagram: has risk breakdown"

# ── Section: Auto-Generate Tests ─────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "Auto-Generate" "section: auto-generate tests present"

assert_contains "$SKILL_CONTENT" "Detect.*Test Conventions" "auto-generate: convention detection step"

assert_contains "$SKILL_CONTENT" "Framework:" "auto-generate: detects test framework"

assert_contains "$SKILL_CONTENT" "Generate Tests.*Uncovered" "auto-generate: generates for uncovered paths"

assert_contains "$SKILL_CONTENT" "BEFORE:.*paths tested" "auto-generate: before/after count present"

assert_contains "$SKILL_CONTENT" "AFTER:.*paths tested" "auto-generate: after count present"

assert_contains "$SKILL_CONTENT" "New tests generated:" "auto-generate: reports new test count"

# ── Caps and limits ──────────────────────────────────────────────────────────

assert_contains "$SKILL_CONTENT" "30 code paths max" "caps: 30 code path limit documented"

assert_contains "$SKILL_CONTENT" "20 tests generated max" "caps: 20 test generation limit documented"

assert_contains "$SKILL_CONTENT" "2-minute per-test exploration cap" "caps: 2-min per-test exploration cap documented"

# ── No attribution to external sources ───────────────────────────────────────

assert_not_contains "$SKILL_CONTENT" "gstack" "no attribution: does not reference gstack"

assert_not_contains "$SKILL_CONTENT" "github\.com/[a-z].*source" "no attribution: no source repo references"

# ── Description length check (must be <= 120 chars per superpowers hardening) ─

DESC_LINE=$(grep '^description:' "$SKILL_FILE" | head -1)
DESC_VALUE=${DESC_LINE#description: }
DESC_VALUE=${DESC_VALUE#\"}
DESC_VALUE=${DESC_VALUE%\"}
DESC_LEN=${#DESC_VALUE}
if [[ "$DESC_LEN" -le 120 ]]; then
  pass "description length <= 120 chars (actual: $DESC_LEN)"
else
  fail "description length <= 120 chars" "actual: $DESC_LEN"
fi

# ── No banned words in description ───────────────────────────────────────────

assert_not_contains "$DESC_VALUE" "independent|compound|team of teams|claude instances" "description: no banned words"
test_summary
)
group_status=$?
set -e
record_group coverage-audit "$group_status"

(( group_failures == 0 ))
