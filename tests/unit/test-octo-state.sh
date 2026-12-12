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

# Octo state
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Test octo-state.sh functionality
# Validates project state management for Claude Octopus v7.22.0

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "octo-state.sh functionality"

OCTO_STATE="$PROJECT_ROOT/scripts/octo-state.sh"


# Test directory (created fresh each run)
TEST_DIR=""

echo -e "${BLUE}🧪 Testing octo-state.sh (v7.22.0 Project Lifecycle)${NC}"
echo ""

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

info() { echo "$1"; }

# Setup test directory
setup() {
    TEST_DIR=$(mktemp -d)
    cd "$TEST_DIR"
    info "Test directory: $TEST_DIR"
}

# Cleanup test directory
cleanup() {
    if [[ -n "$TEST_DIR" ]] && [[ -d "$TEST_DIR" ]]; then
        rm -rf "$TEST_DIR"
    fi
}

# Trap to cleanup on exit
trap cleanup EXIT

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: Script exists and is executable
# ═══════════════════════════════════════════════════════════════════════════════

echo "Test 1: Checking octo-state.sh exists and is executable..."
if [[ -f "$OCTO_STATE" ]]; then
    pass "octo-state.sh exists"
else
    fail "octo-state.sh not found" "Expected: $OCTO_STATE"
    exit 1
fi

if [[ -x "$OCTO_STATE" ]]; then
    pass "octo-state.sh is executable"
else
    fail "octo-state.sh is not executable" "Run: chmod +x $OCTO_STATE"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: Help command
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 2: Checking help command..."
if "$OCTO_STATE" help 2>&1 | grep -q "Octo State Manager"; then
    pass "Help command works"
else
    fail "Help command failed" "Did not find expected output"
fi

if "$OCTO_STATE" help 2>&1 | grep -q "init_project"; then
    pass "Help mentions init_project command"
else
    fail "Help missing init_project" "Should document init_project command"
fi

test_case "Help mentions update_project command"
if "$OCTO_STATE" help 2>&1 | grep -q "update_project"; then
    test_pass
else
    test_fail "Help should document bounded project-section updates"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: init_project --dry-run
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 3: Checking init_project --dry-run..."
setup

output=$("$OCTO_STATE" init_project --dry-run 2>&1)
if grep -q "DRY RUN" <<< "$output"; then
    pass "init_project --dry-run shows dry run message"
else
    fail "init_project --dry-run failed" "Did not show DRY RUN message"
fi

if [[ ! -d ".octo" ]]; then
    pass "init_project --dry-run did not create directory"
else
    fail "init_project --dry-run created directory" "Should not create files in dry-run mode"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: init_project (actual)
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 4: Checking init_project..."

output=$("$OCTO_STATE" init_project 2>&1)
if grep -q "SUCCESS" <<< "$output"; then
    pass "init_project succeeds"
else
    fail "init_project failed" "$output"
fi

# Check directory structure
if [[ -d ".octo" ]]; then
    pass ".octo/ directory created"
else
    fail ".octo/ directory not created" "Expected .octo/ to exist"
fi

if [[ -d ".octo/phases" ]]; then
    pass ".octo/phases/ directory created"
else
    fail ".octo/phases/ directory not created" "Expected .octo/phases/ to exist"
fi

if [[ -d ".octo/codebase" ]]; then
    pass ".octo/codebase/ directory created"
else
    fail ".octo/codebase/ directory not created" "Expected .octo/codebase/ to exist"
fi

# Check files
for file in STATE.md PROJECT.md ROADMAP.md config.json ISSUES.md LESSONS.md; do
    if [[ -f ".octo/$file" ]]; then
        pass ".octo/$file created"
    else
        fail ".octo/$file not created" "Expected .octo/$file to exist"
    fi
done

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: update_project with bounded file input
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 5: Checking update_project bounded file input..."

SYNTHESIS_FILE="$TEST_DIR/synthesis.md"
printf '%s\n' 'Complete discovery finding one.' 'Complete discovery finding two.' > "$SYNTHESIS_FILE"
test_case "update_project replaces one section from a content file"
if output=$("$OCTO_STATE" update_project --section vision --content-file "$SYNTHESIS_FILE" 2>&1) &&
   grep -q 'Complete discovery finding one.' .octo/PROJECT.md &&
   grep -q '^## Requirements$' .octo/PROJECT.md; then
    test_pass
else
    test_fail "${output:-update_project failed or damaged PROJECT.md}"
fi

OVERSIZED_FILE="$TEST_DIR/oversized-synthesis.md"
dd if=/dev/zero of="$OVERSIZED_FILE" bs=1048577 count=1 2>/dev/null
test_case "update_project rejects content above its one-MiB bound"
if ! "$OCTO_STATE" update_project --section vision --content-file "$OVERSIZED_FILE" >/dev/null 2>&1; then
    test_pass
else
    test_fail "Content-file input must be bounded"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: init_project (idempotent)
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 5: Checking init_project idempotency..."

output=$("$OCTO_STATE" init_project 2>&1)
if grep -q "already exists" <<< "$output"; then
    pass "init_project is idempotent (warns on existing)"
else
    fail "init_project not idempotent" "Should warn when .octo/ exists"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: read_state
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 6: Checking read_state..."

output=$("$OCTO_STATE" read_state 2>&1)
if grep -q "schema=" <<< "$output"; then
    pass "read_state returns schema"
else
    fail "read_state missing schema" "Should return schema=value"
fi

if grep -q "current_phase=1" <<< "$output"; then
    pass "read_state returns current_phase=1"
else
    fail "read_state wrong phase" "Should return current_phase=1"
fi

if grep -q "status=ready" <<< "$output"; then
    pass "read_state returns status=ready"
else
    fail "read_state wrong status" "Should return status=ready"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: write_state
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 7: Checking write_state..."

"$OCTO_STATE" write_state --phase 2 --status planning --position "Planning phase 2" 2>&1
output=$("$OCTO_STATE" read_state 2>&1)

if grep -q "current_phase=2" <<< "$output"; then
    pass "write_state updates phase"
else
    fail "write_state did not update phase" "Expected current_phase=2"
fi

if grep -q "status=planning" <<< "$output"; then
    pass "write_state updates status"
else
    fail "write_state did not update status" "Expected status=planning"
fi

if grep -q "current_position=Planning phase 2" <<< "$output"; then
    pass "write_state updates position"
else
    fail "write_state did not update position" "Expected position='Planning phase 2'"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: write_state with blocker
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 8: Checking write_state with blocker..."

"$OCTO_STATE" write_state --status blocked --blocker "Waiting for API access" 2>&1

if grep -q "Waiting for API access" .octo/STATE.md; then
    pass "write_state adds blocker"
else
    fail "write_state did not add blocker" "Blocker text not found in STATE.md"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: update_phase shorthand
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 9: Checking update_phase shorthand..."

"$OCTO_STATE" update_phase 3 "Building auth module" building 2>&1
output=$("$OCTO_STATE" read_state 2>&1)

if grep -q "current_phase=3" <<< "$output"; then
    pass "update_phase updates phase"
else
    fail "update_phase did not update phase" "Expected current_phase=3"
fi

if grep -q "status=building" <<< "$output"; then
    pass "update_phase updates status"
else
    fail "update_phase did not update status" "Expected status=building"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: Validation - invalid status
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 10: Checking validation (invalid status)..."

if ! "$OCTO_STATE" write_state --status invalid_status 2>&1; then
    pass "Invalid status rejected"
else
    fail "Invalid status accepted" "Should reject 'invalid_status'"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: Validation - invalid phase
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 11: Checking validation (invalid phase)..."

if ! "$OCTO_STATE" write_state --phase -1 2>&1; then
    pass "Negative phase rejected"
else
    fail "Negative phase accepted" "Should reject phase=-1"
fi

if ! "$OCTO_STATE" write_state --phase abc 2>&1; then
    pass "Non-numeric phase rejected"
else
    fail "Non-numeric phase accepted" "Should reject phase=abc"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: get_context_tier - minimal
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 12: Checking get_context_tier minimal..."

output=$("$OCTO_STATE" get_context_tier minimal 2>&1)
if grep -q "Context Tier: minimal" <<< "$output"; then
    pass "get_context_tier minimal works"
else
    fail "get_context_tier minimal failed" "Did not show tier name"
fi

if grep -q "STATE.md" <<< "$output"; then
    pass "get_context_tier minimal includes STATE.md"
else
    fail "get_context_tier minimal missing STATE.md" "Should include STATE.md"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: get_context_tier - planning
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 13: Checking get_context_tier planning..."

output=$("$OCTO_STATE" get_context_tier planning 2>&1)
if grep -q "PROJECT.md" <<< "$output"; then
    pass "get_context_tier planning includes PROJECT.md"
else
    fail "get_context_tier planning missing PROJECT.md" "Should include PROJECT.md"
fi

if grep -q "ROADMAP.md" <<< "$output"; then
    pass "get_context_tier planning includes ROADMAP.md"
else
    fail "get_context_tier planning missing ROADMAP.md" "Should include ROADMAP.md"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: get_context_tier - auto
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 14: Checking get_context_tier auto..."

# Set status to building (should auto-detect execution tier)
"$OCTO_STATE" write_state --status building 2>&1
output=$("$OCTO_STATE" get_context_tier auto 2>&1)

if grep -q "Context Tier: execution" <<< "$output"; then
    pass "get_context_tier auto detects execution tier for building status"
else
    fail "get_context_tier auto failed" "Should detect execution tier for building status"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: History tracking
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 15: Checking history tracking..."

# History should contain multiple entries from our updates
history_count=$(grep -c "^\- \[" .octo/STATE.md || echo 0)
if [[ "$history_count" -ge 3 ]]; then
    pass "History tracks multiple updates (found $history_count entries)"
else
    fail "History not tracking updates" "Found only $history_count entries, expected 3+"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: config.json structure
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 16: Checking config.json structure..."

if grep -q '"interaction_mode"' .octo/config.json; then
    pass "config.json has interaction_mode"
else
    fail "config.json missing interaction_mode" "Should have interaction_mode field"
fi

if grep -q '"model_routing"' .octo/config.json; then
    pass "config.json has model_routing"
else
    fail "config.json missing model_routing" "Should have model_routing field"
fi

if grep -q '"context_tier"' .octo/config.json; then
    pass "config.json has context_tier"
else
    fail "config.json missing context_tier" "Should have context_tier field"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# TEST: Unknown command handling
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "Test 17: Checking unknown command handling..."

if ! "$OCTO_STATE" unknown_command 2>&1; then
    pass "Unknown command rejected"
else
    fail "Unknown command accepted" "Should reject unknown commands"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "${BLUE}Test Summary${NC}"
test_summary
)
group_status=$?
set -e
record_group octo-state "$group_status"

# Metric loop
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Validate the host-managed metric-loop instruction contract and its adapter.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/tests/helpers/test-framework.sh"
test_suite "Bounded metric candidate workflow contract"
test_case "source and generated metric contracts preserve work and finite budgets"
if python3 - "$ROOT" <<'CONTRACT'
from pathlib import Path
import re, sys
root = Path(sys.argv[1])
for file in ['.claude/skills/skill-iterative-loop/SKILL.md','skills/skill-iterative-loop/SKILL.md']:
    full=(root/file).read_text()
    metric=full.split('## Metric Verification Mode',1)[1].split('## The Bottom Line',1)[0]
    compact=' '.join(metric.split())
    assert not re.search(r'git\s+(?:add\s+(?:-A|--all|\.(?:\s|$))|revert\s+HEAD|commit\s+-m)|default: unbounded',metric),file
    assert 'five iterations, 30 elapsed minutes, and 14 additional model calls' in compact,file
    assert 'Never reset elapsed time or consumed calls on resume' in compact,file
    assert 'Preserve the original index exactly' in compact,file
    assert 'Do not silently substitute HEAD for a dirty baseline' in compact,file
    assert 'On a concurrent edit or index change, stop' in compact,file
    assert 'Without a guard, accept only a measured improvement and report that no guard ran; do not claim safety validation' in compact,file
    assert 'Metric Verification Mode replaces the general iteration limits' in ' '.join(full.split()),file
    assert 'subprocess deadline' in compact and 'missing capability and stop' in compact,file
    assert all(key in metric for key in ['Metric:','Direction: higher','Direction: lower','Guard:','Iterations:','Minutes:','Calls:']),file
    assert all('"'+key+'"' in metric for key in ['iteration','timestamp','metric','best','status','description','artifact_sha256','elapsed_seconds','calls_used']),file
    assert 'explicitly selected run directory' in compact and 'never from a shared per-day log' in compact,file
    assert '## The Process' in full,file
for file in ['commands/loop.md','.cursor-plugin/commands/octo-loop.md']:
    command=(root/file).read_text()
    compact=' '.join(command.split())
    assert all(key in command for key in ['Metric:','Direction:','Guard:','Iterations:','Minutes:','Calls:']),file
    assert 'five iterations, 30 elapsed minutes, and 14 additional model calls' in compact,file
    assert 'Without a guard, accept only a measured improvement and report that no guard ran; do not claim safety validation' in compact,file
    assert 'See the delegated skill for the complete preservation, scoring, timeout, and resume contract' in compact,file
    assert 'default: unbounded' not in command,file
CONTRACT
then test_pass; else test_fail "metric instruction contract regression"; fi
test_summary
)
group_status=$?
set -e
record_group metric-loop "$group_status"

# Loop self regulation
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Tests for Loop Self-Regulation (CONSOLIDATED-02)
# Validates: sliding-window detection, WTF scoring, 3-strike rule, verification gates
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Loop Self-Regulation (CONSOLIDATED-02)"


LOOP_SKILL="$(resolve_claude_skill_path "skill-iterative-loop")"
DEBUG_SKILL="$(resolve_claude_skill_path "skill-debug")"
DELIVER_SKILL="$(resolve_claude_skill_path "flow-deliver")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Self-Regulation section exists ────────────────────────────────────────────

if grep -q '## Self-Regulation' "$LOOP_SKILL" 2>/dev/null; then
    pass "skill-iterative-loop has Self-Regulation section"
else
    fail "skill-iterative-loop has Self-Regulation section" "missing section"
fi

# ── Sliding-window detection ─────────────────────────────────────────────────

if grep -qi 'sliding.window\|sliding window' "$LOOP_SKILL" 2>/dev/null; then
    pass "Mentions sliding-window stuck detection"
else
    fail "Mentions sliding-window stuck detection" "missing sliding window"
fi

if grep -qi 'last 10 iterations' "$LOOP_SKILL" 2>/dev/null; then
    pass "Window size is 10 iterations"
else
    fail "Window size is 10 iterations" "missing window size"
fi

if grep -qi 'cycle.*detect\|A.*B.*A.*B\|multi.step cycle' "$LOOP_SKILL" 2>/dev/null; then
    pass "Detects multi-step cycles (A→B→A→B)"
else
    fail "Detects multi-step cycles (A→B→A→B)" "missing cycle detection"
fi

if grep -qi 'first detection.*diagnostic\|first detection.*retry' "$LOOP_SKILL" 2>/dev/null; then
    pass "First detection triggers diagnostic retry"
else
    fail "First detection triggers diagnostic retry" "missing first-detection behavior"
fi

if grep -qi 'second detection.*HALT\|second detection.*stop' "$LOOP_SKILL" 2>/dev/null; then
    pass "Second detection halts the loop"
else
    fail "Second detection halts the loop" "missing second-detection halt"
fi

# ── WTF-Likelihood scoring ────────────────────────────────────────────────────

if grep -q 'WTF' "$LOOP_SKILL" 2>/dev/null; then
    pass "WTF-Likelihood scoring present"
else
    fail "WTF-Likelihood scoring present" "missing WTF scoring"
fi

if grep -q '+15%' "$LOOP_SKILL" 2>/dev/null; then
    pass "Revert penalty is +15%"
else
    fail "Revert penalty is +15%" "missing revert weight"
fi

if grep -q '+20%' "$LOOP_SKILL" 2>/dev/null; then
    pass "Unrelated files penalty is +20%"
else
    fail "Unrelated files penalty is +20%" "missing unrelated files weight"
fi

if grep -q '20%' "$LOOP_SKILL" 2>/dev/null && grep -qi 'exceeds 20%.*STOP\|score.*20%' "$LOOP_SKILL" 2>/dev/null; then
    pass "WTF threshold triggers stop at 20%"
else
    fail "WTF threshold triggers stop at 20%" "missing 20% threshold"
fi

if grep -q 'HARD_CAP.*50\|Hard cap.*50\|50 iterations' "$LOOP_SKILL" 2>/dev/null; then
    pass "Hard cap at 50 iterations"
else
    fail "Hard cap at 50 iterations" "missing hard cap"
fi

# ── Score visible in iteration summary ─────────────────────────────────────

if grep -q 'Self-regulation:' "$LOOP_SKILL" 2>/dev/null; then
    pass "Self-regulation score visible in iteration summary"
else
    fail "Self-regulation score visible in iteration summary" "score not shown in output"
fi

# ── Debug skill 3-strike rule ─────────────────────────────────────────────────

if grep -q '3-Strike' "$DEBUG_SKILL" 2>/dev/null; then
    pass "Debug skill has 3-Strike Rule"
else
    fail "Debug skill has 3-Strike Rule" "missing 3-strike heading"
fi

if grep -qi 'anti.rationalization\|Should work now.*RUN IT' "$DEBUG_SKILL" 2>/dev/null; then
    pass "Debug skill has anti-rationalization prompts"
else
    fail "Debug skill has anti-rationalization prompts" "missing anti-rationalization"
fi

if grep -qi '4th fix.*user approval\|Do not attempt a 4th' "$DEBUG_SKILL" 2>/dev/null; then
    pass "Debug skill blocks 4th fix without user approval"
else
    fail "Debug skill blocks 4th fix without user approval" "missing 4th fix block"
fi

# ── Deliver verification gate ─────────────────────────────────────────────────

if grep -qi 'Verify Execution.*MANDATORY\|Validation Gate' "$DELIVER_SKILL" 2>/dev/null; then
    pass "Deliver has verification gate"
else
    fail "Deliver has verification gate" "missing verification gate"
fi

if grep -qi 'simulating.*workflow\|evidence\|CANNOT SKIP' "$DELIVER_SKILL" 2>/dev/null; then
    pass "Deliver has anti-rationalization prompts"
else
    fail "Deliver has anti-rationalization prompts" "missing prompts"
fi

# ── Configurable weights via config file ─────────────────────────────────────

if grep -q 'loop-config.conf' "$LOOP_SKILL" 2>/dev/null; then
    pass "References loop-config.conf for configurable weights"
else
    fail "References loop-config.conf for configurable weights" "missing config file reference"
fi

if grep -qi 'WINDOW_SIZE\|REVERT_PENALTY\|WTF_THRESHOLD' "$LOOP_SKILL" 2>/dev/null; then
    pass "Config file documents key=value format"
else
    fail "Config file documents key=value format" "missing config key examples"
fi

if grep -qi 'defaults\|default.*weight\|not exist.*use' "$LOOP_SKILL" 2>/dev/null; then
    pass "Falls back to defaults when config absent"
else
    fail "Falls back to defaults when config absent" "missing fallback behavior"
fi

# ── Self-regulation available for flow-develop (via skill-iterative-loop) ────
# Note: Self-regulation lives in skill-iterative-loop.md, not flow-develop.md.
# flow-develop invokes loop skills when iterating, which loads self-regulation.

DEVELOP_SKILL="$(resolve_claude_skill_path "flow-develop")"

if [[ -f "$DEVELOP_SKILL" ]]; then
    pass "flow-develop skill exists (self-regulation via iterative-loop)"
else
    fail "flow-develop skill exists" "missing flow-develop.md"
fi

# ── Self-regulation wired into skill-debug ───────────────────────────────────

if grep -qi 'Self-Regulation Score.*Debug\|WTF score' "$DEBUG_SKILL" 2>/dev/null; then
    pass "skill-debug has WTF scoring section"
else
    fail "skill-debug has WTF scoring section" "missing WTF scoring in debug"
fi

if grep -q 'loop-config.conf' "$DEBUG_SKILL" 2>/dev/null; then
    pass "skill-debug references config file"
else
    fail "skill-debug references config file" "missing config reference"
fi

if grep -q '+15%' "$DEBUG_SKILL" 2>/dev/null; then
    pass "skill-debug has revert penalty"
else
    fail "skill-debug has revert penalty" "missing revert weight in debug"
fi

if grep -qi 'exceeds 20%.*STOP\|score.*20%' "$DEBUG_SKILL" 2>/dev/null; then
    pass "skill-debug WTF threshold triggers stop"
else
    fail "skill-debug WTF threshold triggers stop" "missing threshold in debug"
fi

if grep -q 'Self-regulation:' "$DEBUG_SKILL" 2>/dev/null; then
    pass "skill-debug shows score in fix attempts"
else
    fail "skill-debug shows score in fix attempts" "missing score display in debug"
fi

# ── No attribution references ─────────────────────────────────────────────────

for f in "$LOOP_SKILL" "$DEBUG_SKILL" "$DELIVER_SKILL" "$DEVELOP_SKILL"; do
    fname=$(basename "$f")
    if grep -qi 'gstack\|gsd-2\|temm1e' "$f" 2>/dev/null; then
        fail "$fname has no attribution" "found prohibited reference"
    else
        pass "$fname has no attribution"
    fi
done
test_summary
)
group_status=$?
set -e
record_group loop-self-regulation "$group_status"

(( group_failures == 0 ))
