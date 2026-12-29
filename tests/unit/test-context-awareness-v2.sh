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

# Context awareness v2
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Tests for v9.6.0 workflow-aware context awareness hook
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "v9.6.0 workflow-aware context awareness hook"

HOOK="$PROJECT_ROOT/hooks/context-awareness.sh"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Three severity levels ───────────────────────────────────────────

if grep -q 'AUTO_COMPACT' "$HOOK" 2>/dev/null; then
    pass "Has AUTO_COMPACT severity level"
else
    fail "Has AUTO_COMPACT severity level" "missing AUTO_COMPACT"
fi

if grep -q 'CRITICAL' "$HOOK" 2>/dev/null; then
    pass "Has CRITICAL severity level"
else
    fail "Has CRITICAL severity level" "missing CRITICAL"
fi

if grep -q 'WARNING' "$HOOK" 2>/dev/null; then
    pass "Has WARNING severity level"
else
    fail "Has WARNING severity level" "missing WARNING"
fi

# ── 80% threshold ───────────────────────────────────────────────────

if grep -qE '\-ge 80|>= 80' "$HOOK" 2>/dev/null; then
    pass "Has 80% AUTO_COMPACT threshold"
else
    fail "Has 80% AUTO_COMPACT threshold" "missing 80 check"
fi

# ── Reads session.json for workflow state ────────────────────────────

if grep -q 'session.json' "$HOOK" 2>/dev/null; then
    pass "Reads session.json for workflow state"
else
    fail "Reads session.json for workflow state" "missing session.json reference"
fi

if grep -q 'current_phase' "$HOOK" 2>/dev/null; then
    pass "Extracts current_phase from session"
else
    fail "Extracts current_phase from session" "missing current_phase"
fi

# ── Phase-specific advice ───────────────────────────────────────────

if grep -q 'probe\|grasp' "$HOOK" 2>/dev/null; then
    pass "Has advice for probe/grasp phases"
else
    fail "Has advice for probe/grasp phases" "missing research phase advice"
fi

if grep -q 'tangle' "$HOOK" 2>/dev/null; then
    pass "Has advice for tangle phase"
else
    fail "Has advice for tangle phase" "missing implementation phase advice"
fi

if grep -q 'ink' "$HOOK" 2>/dev/null; then
    pass "Has advice for ink phase"
else
    fail "Has advice for ink phase" "missing validation phase advice"
fi

# ── Workflow-specific command suggestions ────────────────────────────

if grep -q '/octo:quick\|/octo:develop' "$HOOK" 2>/dev/null; then
    pass "Suggests Octopus commands in advice"
else
    fail "Suggests Octopus commands in advice" "missing /octo: command suggestions"
fi

# ── Octopus branding ────────────────────────────────────────────────

if grep -q '🐙' "$HOOK" 2>/dev/null; then
    pass "Messages use 🐙 branding"
else
    fail "Messages use 🐙 branding" "missing octopus emoji"
fi

# ── Debounce mechanism preserved ────────────────────────────────────

if grep -q 'debounce' "$HOOK" 2>/dev/null; then
    pass "Debounce mechanism present"
else
    fail "Debounce mechanism present" "missing debounce"
fi

if grep -qE 'COUNT.*%.*5|5.*tool' "$HOOK" 2>/dev/null; then
    pass "Fires every 5 tool calls"
else
    fail "Fires every 5 tool calls" "missing modulo-5 pattern"
fi

# ── Severity escalation preserved ───────────────────────────────────

if grep -qi 'escalat' "$HOOK" 2>/dev/null; then
    pass "Severity escalation bypass present"
else
    fail "Severity escalation bypass present" "missing escalation"
fi
test_summary
)
group_status=$?
set -e
record_group context-awareness-v2 "$group_status"

# Context bridge
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Tests for context bridge — verify bridge write in statusline hooks
# and context-awareness.sh exists with threshold patterns
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "context bridge — verify bridge write in statusline hooks"

HOOKS_DIR="$PROJECT_ROOT/hooks"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Bridge write in bash statusline ─────────────────────────────────────────

if grep -q 'octopus-ctx-' "$HOOKS_DIR/octopus-statusline.sh" 2>/dev/null; then
    pass "octopus-statusline.sh writes bridge file"
else
    fail "octopus-statusline.sh writes bridge file" "no octopus-ctx- pattern"
fi

if grep -q 'used_pct' "$HOOKS_DIR/octopus-statusline.sh" 2>/dev/null; then
    pass "octopus-statusline.sh bridge has used_pct field"
else
    fail "octopus-statusline.sh bridge has used_pct field" "missing used_pct"
fi

# ── Bridge write in Node.js HUD ────────────────────────────────────────────

if grep -q 'octopus-ctx-' "$HOOKS_DIR/octopus-hud.mjs" 2>/dev/null; then
    pass "octopus-hud.mjs writes bridge file"
else
    fail "octopus-hud.mjs writes bridge file" "no octopus-ctx- pattern"
fi

if grep -q 'used_pct' "$HOOKS_DIR/octopus-hud.mjs" 2>/dev/null; then
    pass "octopus-hud.mjs bridge has used_pct field"
else
    fail "octopus-hud.mjs bridge has used_pct field" "missing used_pct"
fi

# ── context-awareness.sh exists ─────────────────────────────────────────────

AWARENESS="$HOOKS_DIR/context-awareness.sh"
if [[ -f "$AWARENESS" ]]; then
    pass "context-awareness.sh exists"
else
    fail "context-awareness.sh exists" "file not found"
    echo ""; echo "FAILURES: $FAIL_COUNT"; exit 1
fi

if [[ -x "$AWARENESS" ]]; then
    pass "context-awareness.sh is executable"
else
    fail "context-awareness.sh is executable" "not executable"
fi

# ── Threshold patterns in context-awareness.sh ──────────────────────────────

if grep -q '65' "$AWARENESS" && grep -q '75' "$AWARENESS"; then
    pass "context-awareness.sh has 65/75 thresholds"
else
    fail "context-awareness.sh has 65/75 thresholds" "missing threshold values"
fi

if grep -q 'WARNING' "$AWARENESS" && grep -q 'CRITICAL' "$AWARENESS"; then
    pass "context-awareness.sh has WARNING/CRITICAL severity levels"
else
    fail "context-awareness.sh has WARNING/CRITICAL severity levels" "missing severity"
fi

# ── Debounce mechanism ──────────────────────────────────────────────────────

if grep -q 'debounce' "$AWARENESS" 2>/dev/null; then
    pass "context-awareness.sh has debounce mechanism"
else
    fail "context-awareness.sh has debounce mechanism" "no debounce pattern"
fi

if grep -qE 'COUNT.*%.*5|5.*tool' "$AWARENESS" 2>/dev/null; then
    pass "context-awareness.sh fires every 5 tool calls"
else
    fail "context-awareness.sh fires every 5 tool calls" "missing modulo-5 pattern"
fi

# ── Severity escalation bypasses debounce ───────────────────────────────────

if grep -qi 'escalat' "$AWARENESS" 2>/dev/null; then
    pass "context-awareness.sh has severity escalation bypass"
else
    fail "context-awareness.sh has severity escalation bypass" "no escalation pattern"
fi

# ── Hook exists on disk (not registered in hooks.json — opt-in only) ────────

if [[ -x "$PROJECT_ROOT/hooks/context-awareness.sh" ]]; then
    pass "context-awareness.sh exists and is executable"
else
    fail "context-awareness.sh exists and is executable" "not found or not executable"
fi
test_summary
)
group_status=$?
set -e
record_group context-bridge "$group_status"

# Runtime context
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Tests for RUNTIME.md convention
# Verifies: template exists, has expected sections, doctor references it, no attribution leaks
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "RUNTIME.md convention"

TEMPLATE="$PROJECT_ROOT/config/templates/RUNTIME.md"
DOCTOR="$(resolve_claude_skill_path "skill-doctor")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Template existence ───────────────────────────────────────────────────────

if [[ -f "$TEMPLATE" ]]; then
    pass "RUNTIME.md template exists in config/templates/"
else
    fail "RUNTIME.md template exists in config/templates/" "not found at $TEMPLATE"
fi

# ── Template has expected sections ───────────────────────────────────────────

if grep -q '## API Endpoints' "$TEMPLATE" 2>/dev/null; then
    pass "template has API Endpoints section"
else
    fail "template has API Endpoints section" "missing ## API Endpoints"
fi

if grep -q '## Environment Variables' "$TEMPLATE" 2>/dev/null; then
    pass "template has Environment Variables section"
else
    fail "template has Environment Variables section" "missing ## Environment Variables"
fi

if grep -q '## Test Commands' "$TEMPLATE" 2>/dev/null; then
    pass "template has Test Commands section"
else
    fail "template has Test Commands section" "missing ## Test Commands"
fi

if grep -q '## Build & Deploy' "$TEMPLATE" 2>/dev/null; then
    pass "template has Build & Deploy section"
else
    fail "template has Build & Deploy section" "missing ## Build & Deploy"
fi

if grep -q '## Project Notes' "$TEMPLATE" 2>/dev/null; then
    pass "template has Project Notes section"
else
    fail "template has Project Notes section" "missing ## Project Notes"
fi

# ── Template has instructional header ────────────────────────────────────────

if grep -q 'runtime context' "$TEMPLATE" 2>/dev/null; then
    pass "template mentions runtime context in description"
else
    fail "template mentions runtime context in description" "missing runtime context reference"
fi

# ── skill-doctor.md references RUNTIME.md ────────────────────────────────────

if grep -q 'RUNTIME.md' "$DOCTOR" 2>/dev/null; then
    pass "skill-doctor.md mentions RUNTIME.md"
else
    fail "skill-doctor.md mentions RUNTIME.md" "no RUNTIME.md reference found"
fi

if grep -q 'Runtime Context' "$DOCTOR" 2>/dev/null; then
    pass "skill-doctor.md has Runtime Context section"
else
    fail "skill-doctor.md has Runtime Context section" "missing ## Runtime Context heading"
fi

# ── No attribution references ────────────────────────────────────────────────

gsd_found=0
for check_file in "$TEMPLATE" "$DOCTOR"; do
    if grep -qi 'gsd' "$check_file" 2>/dev/null; then
        gsd_found=1
    fi
    if grep -qi '\.gsd/RUNTIME' "$check_file" 2>/dev/null; then
        gsd_found=1
    fi
done

if [[ "$gsd_found" -eq 0 ]]; then
    pass "no attribution references (gsd, .gsd/RUNTIME) in template or doctor"
else
    fail "no attribution references (gsd, .gsd/RUNTIME) in template or doctor" "found gsd reference"
fi
test_summary
)
group_status=$?
set -e
record_group runtime-context "$group_status"

# Hook counters persist between calls and never evaluate file content
set +e
(
prepare_group hook-counters
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$root/tests/helpers/test-framework.sh"
set +e
test_suite "Hook counters"
sid="octo-counter-$$"
bridge="/tmp/octopus-ctx-$sid.json"
count="/tmp/octopus-ctx-debounce-$sid.count"
level="/tmp/octopus-ctx-severity-$sid.level"
compress="/tmp/octopus-compress-debounce-$sid.count"
trap 'rm -f "$bridge" "$count" "$level" "$compress"' EXIT
fired() {
    local pct="$1" i out result=""
    rm -f "$count" "$level"
    printf '{"used_pct":%s}\n' "$pct" > "$bridge"
    for i in 1 2 3 4 5 6 7 8 9 10; do
        out=$(printf '{}' | CLAUDE_SESSION_ID="$sid" bash "$root/hooks/context-awareness.sh" 2>/dev/null)
        [[ -z "$out" ]] || result+="$i "
    done
    printf '%s' "$result"
}
for expected in "70:5 10 " "77:5 10 " "85:1 5 10 "; do
    test_case "context warning cadence at ${expected%%:*}%"
    actual="$(fired "${expected%%:*}")"
    if [[ "$actual" == "${expected#*:}" ]]; then test_pass; else test_fail "fired on calls: ${actual:-none}"; fi
done
test_case "counter and bridge files in /tmp cannot run commands"
payload="BASH_VERSINFO[\$(touch $TEST_TMP_DIR/pwned)]"
mkdir -p "$TEST_TMP_DIR"
printf '%s' "$payload" > "$compress"
printf 'x' | CLAUDE_SESSION_ID="$sid" OCTOPUS_COMPRESS_ENABLED=true bash "$root/hooks/output-compressor.sh" >/dev/null 2>&1
printf '{"used_pct":70}\n' > "$bridge"; printf '%s' "$payload" > "$count"
printf '{}' | CLAUDE_SESSION_ID="$sid" bash "$root/hooks/context-awareness.sh" >/dev/null 2>&1
printf '{"used_pct":"%s"}\n' "$payload" > "$bridge"
printf '{}' | CLAUDE_SESSION_ID="$sid" bash "$root/hooks/context-awareness.sh" >/dev/null 2>&1
if [[ ! -e "$TEST_TMP_DIR/pwned" && "$(cat "$compress")" == 1 ]]; then test_pass; else test_fail "file content was evaluated"; fi
test_summary
)
group_status=$?
set -e
record_group hook-counters "$group_status"

(( group_failures == 0 ))
