#!/usr/bin/env bash
# Tests for HUD smart mode, timeout fallback, Octo column, and context bridge fixes
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# The production bridge uses /tmp regardless of TMPDIR. Clean up the one
# test-specific file alongside the framework's temporary directory.
hud_bridge_file=
cleanup_hud_suite() {
    if [[ -n "$hud_bridge_file" ]]; then rm -f "$hud_bridge_file"; fi
    cleanup_test_environment
}
trap cleanup_hud_suite EXIT

test_suite "HUD smart mode and display contracts"

HOOKS_DIR="$PROJECT_ROOT/hooks"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ═══════════════════════════════════════════════════════════════════════════════
# Group 1: Timeout fallback — hooks work without GNU timeout
# ═══════════════════════════════════════════════════════════════════════════════

echo "── Group 1: Timeout fallback ──"

# All 6 hooks must have the timeout fallback guard
# Hooks (not statusline) must have timeout guard — statusline doesn't need it
# because Claude Code cancels in-flight statusline scripts on new updates
for hook in user-prompt-submit.sh subagent-result-capture.sh \
            context-reinforcement.sh task-completion-checkpoint.sh; do
    if grep -q 'command -v timeout' "$HOOKS_DIR/$hook" 2>/dev/null; then
        pass "$hook has timeout availability check"
    else
        fail "$hook has timeout availability check" "missing 'command -v timeout' guard"
    fi
done

# Drain-only hooks should use plain cat (no timeout wrapper needed)
for hook in context-awareness.sh budget-gate.sh; do
    if grep -q 'cat > /dev/null' "$HOOKS_DIR/$hook" 2>/dev/null; then
        pass "$hook drains stdin with plain cat"
    else
        fail "$hook drains stdin with plain cat" "still using timeout for drain"
    fi
done

# No hook should have bare 'timeout 3 cat' without the guard
for hook in user-prompt-submit.sh subagent-result-capture.sh \
            context-reinforcement.sh task-completion-checkpoint.sh; do
    # Count lines with 'timeout 3 cat' NOT preceded by 'if command -v timeout'
    unguarded=$(grep -n 'timeout 3 cat' "$HOOKS_DIR/$hook" 2>/dev/null | while read -r line; do
        lineno=$(echo "$line" | cut -d: -f1)
        prev=$((lineno - 1))
        if ! sed -n "${prev}p" "$HOOKS_DIR/$hook" | grep -q 'command -v timeout'; then
            echo "unguarded"
        fi
    done)
    if [[ -z "$unguarded" ]]; then
        pass "$hook has no unguarded timeout calls"
    else
        fail "$hook has no unguarded timeout calls" "found bare 'timeout 3 cat'"
    fi
done

# Statusline uses plain cat (Claude Code cancels in-flight scripts per official docs)
if grep -q 'input=\$(cat 2>/dev/null' "$HOOKS_DIR/octopus-statusline.sh"; then
    pass "octopus-statusline.sh uses plain cat (no timeout needed for statusline)"
else
    fail "octopus-statusline.sh uses plain cat" "unexpected stdin pattern"
fi

# Statusline has Node version check before ESM delegation
if grep -q 'NODE_MAJOR.*16' "$HOOKS_DIR/octopus-statusline.sh"; then
    pass "octopus-statusline.sh checks Node >= 16 before HUD delegation"
else
    fail "octopus-statusline.sh checks Node >= 16 before HUD delegation" "missing version check"
fi

# Statusline has 3-tier fallback (Node → jq → pure bash)
if grep -q 'TIER 1' "$HOOKS_DIR/octopus-statusline.sh" && \
   grep -q 'TIER 2' "$HOOKS_DIR/octopus-statusline.sh" && \
   grep -q 'TIER 3' "$HOOKS_DIR/octopus-statusline.sh"; then
    pass "octopus-statusline.sh has 3-tier fallback (Node → jq → pure bash)"
else
    fail "octopus-statusline.sh has 3-tier fallback" "missing tier markers"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 2: Smart HUD — column factory and smart mode
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "── Group 2: Smart HUD ──"

HUD="$HOOKS_DIR/octopus-hud.mjs"

if grep -q 'function smartColumns' "$HUD" 2>/dev/null; then
    pass "HUD has smartColumns function"
else
    fail "HUD has smartColumns function" "missing smartColumns"
fi

if grep -q 'columnFactory' "$HUD" 2>/dev/null; then
    pass "HUD uses column factory pattern"
else
    fail "HUD uses column factory pattern" "missing columnFactory"
fi

if grep -q 'config\.columns' "$HUD" && grep -q 'for.*of config\.columns' "$HUD"; then
    pass "HUD iterates columns in config order"
else
    fail "HUD iterates columns in config order" "columns not built from config order"
fi

# Smart mode should auto-detect OAuth vs API-key
if grep -q 'isOAuth' "$HUD" 2>/dev/null; then
    pass "HUD detects OAuth subscription status"
else
    fail "HUD detects OAuth subscription status" "missing isOAuth detection"
fi

# Smart mode hides Cost for OAuth, shows for API-key
if grep -qE 'isOAuth.*Cost|Cost.*isOAuth' "$HUD" 2>/dev/null || \
   grep -B2 'Cost' "$HUD" | grep -q 'isOAuth'; then
    pass "HUD conditionally shows Cost based on auth type"
else
    fail "HUD conditionally shows Cost based on auth type" "Cost not gated on isOAuth"
fi

# Context column should be last in smart mode
if grep -q '"Context"' "$HUD" 2>/dev/null; then
    # Check that Context is pushed last in smartColumns
    last_push=$(grep -n 'cols\.push' "$HUD" | grep 'Context' | tail -1 | cut -d: -f1)
    return_line=$(grep -n 'return cols' "$HUD" | head -1 | cut -d: -f1)
    if [[ -n "$last_push" && -n "$return_line" ]] && [[ "$last_push" -lt "$return_line" ]]; then
        # Check no other push between Context push and return
        between=$(sed -n "$((last_push+1)),$((return_line-1))p" "$HUD" | grep 'cols\.push' || true)
        if [[ -z "$between" ]]; then
            pass "Context is last column in smart mode"
        else
            fail "Context is last column in smart mode" "other columns pushed after Context"
        fi
    else
        fail "Context is last column in smart mode" "couldn't verify push order"
    fi
else
    fail "Context is last column in smart mode" "Context column not found"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 3: Octo brand column
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "── Group 3: Octo brand column ──"

if grep -q '"Octo"' "$HUD" 2>/dev/null; then
    pass "HUD has Octo column"
else
    fail "HUD has Octo column" "missing Octo in column definitions"
fi

if grep -q 'OCTO_VERSION' "$HUD" 2>/dev/null; then
    pass "HUD reads plugin version for Octo column"
else
    fail "HUD reads plugin version for Octo column" "missing OCTO_VERSION"
fi

if grep -q 'package\.json' "$HUD" 2>/dev/null; then
    pass "HUD reads version from package.json"
else
    fail "HUD reads version from package.json" "no package.json reference"
fi

# Octo should be first in ALL_COLUMNS
if grep -q '"Octo".*"5h Usage"' "$HUD" 2>/dev/null; then
    pass "Octo is first in ALL_COLUMNS"
else
    fail "Octo is first in ALL_COLUMNS" "Octo not at position 0"
fi

# Effort level symbol in Octo column
if grep -q 'effortSymbol' "$HUD" 2>/dev/null; then
    pass "Octo column includes effort level indicator"
else
    fail "Octo column includes effort level indicator" "missing effort symbol"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 4: Context bridge uses stdin session_id
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "── Group 4: Context bridge session_id ──"

# Bash statusline should extract session_id from stdin JSON
if grep -q 'session_id' "$HOOKS_DIR/octopus-statusline.sh" && \
   grep -q 'jq.*session_id' "$HOOKS_DIR/octopus-statusline.sh"; then
    pass "Bash statusline extracts session_id from stdin"
else
    fail "Bash statusline extracts session_id from stdin" "no jq session_id extraction"
fi

# HUD should use input.session_id for bridge
if grep -q 'input?.session_id\|input\.session_id' "$HUD" 2>/dev/null; then
    pass "HUD uses input.session_id for bridge"
else
    fail "HUD uses input.session_id for bridge" "still using only env var"
fi

# Context-awareness should exit when session ID is unknown (no unsafe /tmp glob)
if grep -q 'SESSION.*unknown.*exit 0' "$HOOKS_DIR/context-awareness.sh" 2>/dev/null; then
    pass "Context-awareness exits when session ID unknown"
else
    fail "Context-awareness exits when session ID unknown" "missing unknown session guard"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 5: HUD functional test (requires node)
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo "── Group 5: HUD functional test ──"

test_hud_rendering() {
    local group_tmp="$TEST_TMP_DIR/hud"
    local session_id="hud-test-$$-$RANDOM" cache timestamp test_input hud_output stripped
    cache="$group_tmp/home/.claude-octopus/.hud-cache"
    mkdir -p "$cache" "$group_tmp/bin"
    # Stub macOS keychain lookup so isolated HUD runs never read developer credentials.
    printf '#!/bin/sh\nexit 44\n' > "$group_tmp/bin/security"
    chmod +x "$group_tmp/bin/security"
    # Seed fresh caches so rendering requires neither npm nor OAuth access.
    timestamp="$(date +%s)000"
    printf '{"timestamp":%s,"data":null,"error":true}\n' "$timestamp" > "$cache/usage-cache.json"
    printf '{"timestamp":%s,"data":"2.1.79"}\n' "$timestamp" > "$cache/version-check.json"
    hud_bridge_file="/tmp/octopus-ctx-$session_id.json"
    test_input=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":25},"cost":{"total_cost_usd":1.5,"total_lines_added":10,"total_lines_removed":5},"version":"2.1.79","effort_level":"high"}' "$session_id")
    hud_output=$(env -i PATH="$group_tmp/bin:$PATH" HOME="$group_tmp/home" node "$HUD" <<< "$test_input" 2>/dev/null) || hud_output=""

    if [[ -n "$hud_output" ]]; then
        pass "HUD produces output from test data"
    else
        fail "HUD produces output from test data" "empty output"
    fi

    if echo "$hud_output" | grep -q "Octo"; then
        pass "HUD output contains Octo column"
    else
        fail "HUD output contains Octo column" "Octo not in output"
    fi

    # Strip ANSI codes and non-breaking spaces for content matching
    stripped=$(echo "$hud_output" | sed $'s/\x1b\[[0-9;]*m//g' | tr '\xc2\xa0' ' ')
    if echo "$stripped" | grep -q "Opus"; then
        pass "HUD output shows model name"
    else
        fail "HUD output shows model name" "model not in output"
    fi

    # Verify bridge file was written with correct session_id
    if [[ -f "$hud_bridge_file" ]]; then
        if grep -Fq "\"session_id\":\"$session_id\"" "$hud_bridge_file"; then
            pass "Bridge file uses stdin session_id"
        else
            fail "Bridge file uses stdin session_id" "wrong session_id in bridge"
        fi
        rm -f "$hud_bridge_file"
        hud_bridge_file=
    else
        fail "Bridge file uses stdin session_id" "bridge file not created"
    fi
}

if command -v node &>/dev/null; then
    test_hud_rendering
else
    test_case "HUD functional rendering"
    test_skip "Node.js not available"
fi

# ═══════════════════════════════════════════════════════════════════════════════

enhanced_hud() {
    local HUD_MJS="$HOOKS_DIR/octopus-hud.mjs"

    # ── Group 1: Core Rate Limit Functions (8 tests) ────────────────────────────
    echo "Enhanced HUD group 1: Core Rate Limit Functions"
    echo "------------------------------------------------------------"

    grep -q 'function getCredentials' "$HUD_MJS" && \
        pass "1.1 getCredentials function exists" || \
        fail "1.1 getCredentials function exists"

    grep -q 'function fetchUsage' "$HUD_MJS" && \
        pass "1.2 fetchUsage function exists" || \
        fail "1.2 fetchUsage function exists"

    grep -q 'async function getUsage' "$HUD_MJS" && \
        pass "1.3 getUsage async orchestrator exists" || \
        fail "1.3 getUsage async orchestrator exists"

    grep -q 'function readUsageCache' "$HUD_MJS" && \
        pass "1.4 readUsageCache function exists" || \
        fail "1.4 readUsageCache function exists"

    grep -q 'function writeUsageCache' "$HUD_MJS" && \
        pass "1.5 writeUsageCache function exists" || \
        fail "1.5 writeUsageCache function exists"

    grep -q 'function refreshAccessToken' "$HUD_MJS" && \
        pass "1.6 refreshAccessToken function exists" || \
        fail "1.6 refreshAccessToken function exists"

    grep -q 'OAUTH_CLIENT_ID' "$HUD_MJS" && \
        pass "1.7 OAUTH_CLIENT_ID constant defined" || \
        fail "1.7 OAUTH_CLIENT_ID constant defined"

    grep -q 'CACHE_TTL_MS' "$HUD_MJS" && \
        pass "1.8 CACHE_TTL_MS constant defined" || \
        fail "1.8 CACHE_TTL_MS constant defined"

    echo ""

    # ── Group 2: Rate Limit Display (5 tests) ───────────────────────────────────
    echo "Enhanced HUD group 2: Rate Limit Display"
    echo "------------------------------------------------------------"

    grep -q 'function colorForPercent' "$HUD_MJS" && \
        pass "2.1 colorForPercent function exists" || \
        fail "2.1 colorForPercent function exists"

    grep -q 'function formatResetTime' "$HUD_MJS" && \
        pass "2.2 formatResetTime function exists" || \
        fail "2.2 formatResetTime function exists"

    grep -q '5h Usage' "$HUD_MJS" && \
        pass "2.3 5h Usage column defined" || \
        fail "2.3 5h Usage column defined"

    grep -q '7d Usage' "$HUD_MJS" && \
        pass "2.4 7d Usage column defined" || \
        fail "2.4 7d Usage column defined"

    # Tailwind 24-bit colors (Emerald-600, Amber-600, Red-600)
    grep -q '38;2;5;150;105' "$HUD_MJS" && \
        pass "2.5 Tailwind Emerald-600 color present" || \
        fail "2.5 Tailwind Emerald-600 color present"

    echo ""

    # ── Group 3: Enhanced Features (6 tests) ────────────────────────────────────
    echo "Enhanced HUD group 3: Enhanced Features"
    echo "------------------------------------------------------------"

    grep -q 'function cacheHitRate' "$HUD_MJS" && \
        pass "3.1 cacheHitRate function exists" || \
        fail "3.1 cacheHitRate function exists"

    # Gradient bar uses ▰▱ characters
    grep -q '▰' "$HUD_MJS" && grep -q '▱' "$HUD_MJS" && \
        pass "3.2 Gradient bar characters (▰▱) present" || \
        fail "3.2 Gradient bar characters (▰▱) present"

    grep -q 'function formatDuration' "$HUD_MJS" && \
        pass "3.3 formatDuration function exists" || \
        fail "3.3 formatDuration function exists"

    grep -q 'function formatTokens' "$HUD_MJS" && \
        pass "3.4 formatTokens function exists" || \
        fail "3.4 formatTokens function exists"

    grep -q 'function fetchLatestVersion' "$HUD_MJS" && \
        pass "3.5 fetchLatestVersion function exists" || \
        fail "3.5 fetchLatestVersion function exists"

    grep -q 'async function parseTranscript' "$HUD_MJS" && \
        pass "3.6 parseTranscript async function exists" || \
        fail "3.6 parseTranscript async function exists"

    echo ""

    # ── Group 4: Octopus Functions Preserved (5 tests) ──────────────────────────
    echo "Enhanced HUD group 4: Octopus Functions Preserved"
    echo "------------------------------------------------------------"

    grep -q 'function readSession' "$HUD_MJS" && \
        pass "4.1 readSession function preserved" || \
        fail "4.1 readSession function preserved"

    grep -q 'PHASE_EMOJI' "$HUD_MJS" && \
        pass "4.2 PHASE_EMOJI mapping preserved" || \
        fail "4.2 PHASE_EMOJI mapping preserved"

    grep -q 'function providerIndicators' "$HUD_MJS" && \
        pass "4.3 providerIndicators function preserved" || \
        fail "4.3 providerIndicators function preserved"

    grep -q 'function qualityGate' "$HUD_MJS" && \
        pass "4.4 qualityGate function preserved" || \
        fail "4.4 qualityGate function preserved"

    # Context bridge writes to /tmp/octopus-ctx-
    grep -q 'octopus-ctx-' "$HUD_MJS" && \
        pass "4.5 Context bridge write preserved" || \
        fail "4.5 Context bridge write preserved"

    echo ""

    # ── Group 5: Config System (3 tests) ────────────────────────────────────────
    echo "Enhanced HUD group 5: Config System"
    echo "------------------------------------------------------------"

    grep -q 'function readConfig' "$HUD_MJS" && \
        pass "5.1 readConfig function exists" || \
        fail "5.1 readConfig function exists"

    grep -q 'function parseJsonc' "$HUD_MJS" && \
        pass "5.2 parseJsonc function exists" || \
        fail "5.2 parseJsonc function exists"

    grep -q '.hud-config.jsonc' "$HUD_MJS" && \
        pass "5.3 Config path uses .hud-config.jsonc" || \
        fail "5.3 Config path uses .hud-config.jsonc"

    echo ""

    # ── Group 6: Layout Support (3 tests) ───────────────────────────────────────
    echo "Enhanced HUD group 6: Layout Support"
    echo "------------------------------------------------------------"

    grep -q 'function padAnsi' "$HUD_MJS" && \
        pass "6.1 padAnsi function exists" || \
        fail "6.1 padAnsi function exists"

    grep -q 'function stripAnsi' "$HUD_MJS" && \
        pass "6.2 stripAnsi function exists" || \
        fail "6.2 stripAnsi function exists"

    grep -q 'horizontal' "$HUD_MJS" && grep -q 'vertical' "$HUD_MJS" && \
        pass "6.3 Horizontal and vertical layout support" || \
        fail "6.3 Horizontal and vertical layout support"

    echo ""

    # ── Group 7: v9.6.0 Features Preserved (6 tests) ───────────────────────────
    echo "Enhanced HUD group 7: v9.6.0 Features Preserved"
    echo "------------------------------------------------------------"

    grep -q 'function readProgress' "$HUD_MJS" && \
        pass "7.1 readProgress function preserved" || \
        fail "7.1 readProgress function preserved"

    grep -q '_progressCache' "$HUD_MJS" && \
        pass "7.2 readProgress has cache for performance" || \
        fail "7.2 readProgress has cache for performance"

    grep -q 'function activeAgentName' "$HUD_MJS" && \
        pass "7.3 activeAgentName function preserved" || \
        fail "7.3 activeAgentName function preserved"

    grep -q 'function readProjectState' "$HUD_MJS" && \
        pass "7.4 readProjectState function preserved" || \
        fail "7.4 readProjectState function preserved"

    grep -q 'STATE.md' "$HUD_MJS" && \
        pass "7.5 readProjectState reads .octo/STATE.md" || \
        fail "7.5 readProjectState reads .octo/STATE.md"

    grep -qE '1F480|💀' "$HUD_MJS" && \
        pass "7.6 Skull emoji for >=90% context" || \
        fail "7.6 Skull emoji for >=90% context"

    echo ""

    # ── Group 8: Cost Projection Integration (4 tests) ──────────────────────────
    echo "Enhanced HUD group 8: Cost Projection Integration"
    echo "------------------------------------------------------------"

    grep -q 'function costProjection' "$HUD_MJS" && \
        pass "8.1 costProjection function exists" || \
        fail "8.1 costProjection function exists"

    grep -q 'completed_phases' "$HUD_MJS" && \
        pass "8.2 costProjection reads completed_phases from session" || \
        fail "8.2 costProjection reads completed_phases from session"

    grep -q 'OCTO_BUDGET_CEILING' "$HUD_MJS" && \
        pass "8.3 costProjection checks OCTO_BUDGET_CEILING env var" || \
        fail "8.3 costProjection checks OCTO_BUDGET_CEILING env var"

    grep -q 'costProjection(session' "$HUD_MJS" && \
        pass "8.4 costProjection wired into workflow row render" || \
        fail "8.4 costProjection wired into workflow row render"
}

enhanced_hud

test_summary
