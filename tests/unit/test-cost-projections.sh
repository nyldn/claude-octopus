#!/usr/bin/env bash
# Unit tests for Cost Projections from Completed Work
# Covers scripts/metrics-tracker.sh (function + CLI), HUD/statusline rendering,
# band-state schema integration, validation, and portable awk math (zero bc).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

METRICS_SCRIPT="$PROJECT_ROOT/scripts/metrics-tracker.sh"
HUD_MJS="$PROJECT_ROOT/hooks/octopus-hud.mjs"
STATUSLINE_SH="$PROJECT_ROOT/hooks/octopus-statusline.sh"
BAND_STATE_MJS="$PROJECT_ROOT/scripts/band-state.mjs"

# Track any temporary /tmp/octopus-ctx-* bridge files created by HUD tests
BRIDGE_FILES=()
cleanup_cost_proj_suite() {
    local bf
    for bf in "${BRIDGE_FILES[@]+"${BRIDGE_FILES[@]}"}"; do
        rm -f "$bf" 2>/dev/null || true
    done
    cleanup_test_environment
}
trap cleanup_cost_proj_suite EXIT

# Ensure ambient budget/session env vars from outer shells cannot leak into unit tests
unset OCTOPUS_BUDGET_CEILING OCTO_BUDGET_CEILING OCTOPUS_MAX_COST_USD
export OCTOPUS_SESSION_FILE="$TEST_TMP_DIR/no-ambient-session.json"

test_suite "Cost Projections from Completed Work"

# Helper to seed isolated HUD home directory (no network / keychain probes)
setup_hud_home() {
    local hud_home="$1"
    local cache_dir="$hud_home/.claude-octopus/.hud-cache"
    mkdir -p "$cache_dir" "$TEST_TMP_DIR/stub-bin"
    printf '#!/bin/sh\nexit 44\n' > "$TEST_TMP_DIR/stub-bin/security"
    chmod +x "$TEST_TMP_DIR/stub-bin/security"
    local ts
    ts="$(date +%s)000"
    printf '{"timestamp":%s,"data":null,"error":true}\n' "$ts" > "$cache_dir/usage-cache.json"
    printf '{"timestamp":%s,"data":"2.1.79"}\n' "$ts" > "$cache_dir/version-check.json"
}

strip_hud_ansi() {
    LC_ALL=C sed $'s/\x1b\\[[0-9;]*m//g; s/\xc2\xa0/ /g'
}

# ═══════════════════════════════════════════════════════════════════════════════
# Group 1: Minimum sample guard (< 2 completed steps)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "0 completed steps emits projection_available=false (insufficient_samples)"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 0 --remaining-steps 4 --spent 0.00 --json)
if jq -e '
    .projection_available == false and
    .reason == "insufficient_samples" and
    .completed_steps == 0 and
    .remaining_steps == 4 and
    .spent_usd == 0 and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null and
    .budget_warning == false and
    .hud_text == "Spent: $0.00"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "unexpected JSON for 0 completed steps: $out"
fi

test_case "1 completed step emits projection_available=false and does not extrapolate"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 1 --remaining-steps 3 --spent 1.25 --budget 2.00 --json)
if jq -e '
    .projection_available == false and
    .reason == "insufficient_samples" and
    .completed_steps == 1 and
    .remaining_steps == 3 and
    .spent_usd == 1.25 and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null and
    .budget_ceiling == 2 and
    .budget_warning == false and
    .warning_message == null and
    .hud_text == "Spent: $1.25"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "unexpected JSON for 1 completed step: $out"
fi

test_case "1 completed step plain text output omits Est. remaining"
plain=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 1 --remaining-steps 3 --spent 1.25)
if assert_equals "Spent: \$1.25" "$plain" "plain output should only show Spent when < 2 steps"; then
    test_pass
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 2: Core projection math (>= 2 completed steps)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "2 completed steps, \$2.40 spent, 3 remaining -> avg \$1.20, rem \$3.60, total \$6.00"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
if jq -e '
    .projection_available == true and
    .reason == null and
    .completed_steps == 2 and
    .remaining_steps == 3 and
    .spent_usd == 2.4 and
    .avg_cost_per_step == 1.2 and
    .projected_remaining == 3.6 and
    .projected_total == 6 and
    .budget_ceiling == null and
    .budget_warning == false and
    .budget_overage == 0 and
    .warning_message == null and
    .hud_text == "Spent: $2.40 | Est. remaining: $3.60"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "unexpected projection JSON: $out"
fi

test_case "plain HUD output format without budget ceiling"
plain=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40)
if assert_equals "Spent: \$2.40 | Est. remaining: \$3.60" "$plain" "HUD format mismatch"; then
    test_pass
fi

test_case "sourced metrics_project_remaining_cost function matches CLI output"
fn_out=$(
    OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" \
    WORKSPACE_DIR="$TEST_TMP_DIR/ws" METRICS_BASE="$TEST_TMP_DIR/ws" \
    bash -c 'source "$1" && metrics_project_remaining_cost --completed-steps 2 --remaining-steps 3 --spent 2.40 --json' _ "$METRICS_SCRIPT"
)
if jq -e '.projection_available == true and .avg_cost_per_step == 1.2 and .projected_remaining == 3.6 and .projected_total == 6' >/dev/null <<<"$fn_out"; then
    test_pass
else
    test_fail "sourced function output mismatch: $fn_out"
fi

test_case "zero remaining steps with >= 2 completed emits projection_available=false (no_remaining_steps) and spent-only HUD text"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 4 --remaining-steps 0 --spent 4.00 --budget 2.00 --json)
plain=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 4 --remaining-steps 0 --spent 4.00 --budget 2.00)
if jq -e '
    .projection_available == false and
    .reason == "no_remaining_steps" and
    .completed_steps == 4 and
    .remaining_steps == 0 and
    .spent_usd == 4 and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null and
    .budget_ceiling == 2 and
    .budget_warning == false and
    .budget_overage == 0 and
    .warning_message == null and
    .hud_text == "Spent: $4.00"
' >/dev/null <<<"$out" && \
   assert_equals "Spent: \$4.00" "$plain" "plain output should only show Spent when remaining_steps == 0"; then
    test_pass
else
    test_fail "unexpected output for 0 remaining steps: json=$out plain=$plain"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 3: Budget ceiling checks (under / equal / over / env / zero)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "budget ceiling under projected total -> no warning"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 10.00 --json)
if jq -e '
    .budget_ceiling == 10 and
    .budget_warning == false and
    .budget_overage == 0 and
    .warning_message == null and
    .hud_text == "Spent: $2.40 | Est. remaining: $3.60"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "expected no budget warning when under ceiling: $out"
fi

test_case "budget ceiling equal to projected total -> no warning"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 6.00 --json)
if jq -e '
    .budget_ceiling == 6 and
    .budget_warning == false and
    .budget_overage == 0 and
    .warning_message == null and
    .hud_text == "Spent: $2.40 | Est. remaining: $3.60"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "expected no budget warning when equal to ceiling: $out"
fi

test_case "budget ceiling exceeded -> warning flag, overage, warning_message, and HUD suffix"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 5.00 --json)
if jq -e '
    .budget_ceiling == 5 and
    .budget_warning == true and
    .budget_overage == 1 and
    .warning_message == "Budget warning: projected $6.00 exceeds $5.00 ceiling (+$1.00)" and
    .hud_text == "Spent: $2.40 | Est. remaining: $3.60 | ⚠️ Est. $6.00 > $5.00 budget"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "budget overrun output mismatch: $out"
fi

test_case "OCTOPUS_BUDGET_CEILING env var triggers budget warning when --budget omitted"
out=$(OCTOPUS_BUDGET_CEILING="5.00" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
if jq -e '.budget_ceiling == 5 and .budget_warning == true and .budget_overage == 1' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "OCTOPUS_BUDGET_CEILING not applied: $out"
fi

test_case "budget ceiling of 0 disables budget warning"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 0 --json)
if jq -e '.budget_ceiling == null and .budget_warning == false and .budget_overage == 0' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "budget 0 should disable ceiling check: $out"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 4: Reading from metrics JSON file (--metrics-file)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "--metrics-file reads phases length and totals.estimated_cost_usd from metrics-session.json"
metrics_json="$TEST_TMP_DIR/metrics-session.json"
cat > "$metrics_json" <<'EOF'
{
  "session_id": "test-session",
  "started_at": "2026-12-20T00:00:00Z",
  "phases": [
    { "agent": "codex", "phase": "probe", "estimated_cost_usd": 1.10 },
    { "agent": "gemini", "phase": "grasp", "estimated_cost_usd": 1.30 }
  ],
  "totals": {
    "duration_seconds": 42,
    "estimated_tokens": 2000,
    "estimated_cost_usd": 2.40,
    "agent_calls": 2
  }
}
EOF
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --metrics-file "$metrics_json" --remaining-steps 3 --budget 5.00 --json)
if jq -e '
    .projection_available == true and
    .completed_steps == 2 and
    .remaining_steps == 3 and
    .spent_usd == 2.4 and
    .avg_cost_per_step == 1.2 and
    .projected_remaining == 3.6 and
    .projected_total == 6 and
    .budget_warning == true
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "failed reading metrics-session.json: $out"
fi

test_case "--metrics-file derives remaining steps from total_phases and respects < 2 guard"
metrics_one="$TEST_TMP_DIR/metrics-one.json"
cat > "$metrics_one" <<'EOF'
{
  "completed_phases": 1,
  "total_phases": 4,
  "totals": { "estimated_cost_usd": 0.80, "agent_calls": 1 }
}
EOF
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --metrics-file "$metrics_one" --json)
if jq -e '
    .projection_available == false and
    .reason == "insufficient_samples" and
    .completed_steps == 1 and
    .remaining_steps == 3 and
    .spent_usd == 0.8
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "failed reading 1-phase metrics file: $out"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 5: HUD & Statusline rendering (with and without budget warning)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "HUD (octopus-hud.mjs) renders Spent + Est. remaining without warning when under budget"
if command -v node >/dev/null 2>&1; then
    hud_home="$TEST_TMP_DIR/hud-under"
    setup_hud_home "$hud_home"
    cat > "$hud_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "completed_phases": 2,
  "total_phases": 5
}
EOF
    sid="cost-proj-under-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    hud_out=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$hud_home" OCTOPUS_BUDGET_CEILING="10.00" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    if assert_contains "$hud_out" "Spent: \$2.40 | Est. remaining: \$3.60" "HUD missing projection text" && \
       assert_not_contains "$hud_out" "budget" "HUD should not show budget warning when under ceiling"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "HUD (octopus-hud.mjs) appends budget warning when projected total exceeds ceiling"
if command -v node >/dev/null 2>&1; then
    hud_home="$TEST_TMP_DIR/hud-over"
    setup_hud_home "$hud_home"
    cat > "$hud_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "completed_phases": 2,
  "total_phases": 5
}
EOF
    sid="cost-proj-over-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    hud_out=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$hud_home" OCTOPUS_BUDGET_CEILING="5.00" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    if assert_contains "$hud_out" "Spent: \$2.40 | Est. remaining: \$3.60" "HUD missing projection text" && \
       assert_contains "$hud_out" "Est. \$6.00 > \$5.00 budget" "HUD missing budget overrun warning"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "HUD (octopus-hud.mjs) omits projection when completed_phases < 2"
if command -v node >/dev/null 2>&1; then
    hud_home="$TEST_TMP_DIR/hud-low"
    setup_hud_home "$hud_home"
    cat > "$hud_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "grasp",
  "completed_phases": 1,
  "total_phases": 4
}
EOF
    sid="cost-proj-low-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":1.20},"version":"2.1.79"}' "$sid")
    hud_out=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$hud_home" OCTOPUS_BUDGET_CEILING="2.00" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    if assert_contains "$hud_out" "Spent: \$1.20" "HUD should display current spend" && \
       assert_not_contains "$hud_out" "Est. remaining:" "HUD must not extrapolate from < 2 phases"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "Tier 2 bash statusline (octopus-statusline.sh) surfaces projection and budget warning"
sl_home="$TEST_TMP_DIR/statusline-tier2"
mkdir -p "$sl_home/.claude-octopus" "$TEST_TMP_DIR/no-node-bin"
# Stub node to version 0 so octopus-statusline.sh exercises Tier 2 (Bash + jq)
printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
chmod +x "$TEST_TMP_DIR/no-node-bin/node"
cat > "$sl_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "completed_steps": 2,
  "remaining_steps": 3
}
EOF
sid="sl-tier2-$$-$RANDOM"
BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":35},"cost":{"total_cost_usd":2.40}}' "$sid")
sl_out=$(PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$sl_home" OCTOPUS_BUDGET_CEILING="5.00" \
    bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
if assert_contains "$sl_out" "Spent: \$2.40 | Est. remaining: \$3.60" "Tier 2 statusline missing projection" && \
   assert_contains "$sl_out" "Est. \$6.00 > \$5.00 budget" "Tier 2 statusline missing budget warning"; then
    test_pass
fi

test_case "band-state.mjs includes schema-valid spend.projection and renders summary"
if command -v node >/dev/null 2>&1; then
    bs_dir="$TEST_TMP_DIR/band-state"
    mkdir -p "$bs_dir"
    cat > "$bs_dir/session.json" <<'EOF'
{"current_phase":"tangle","status":"in_progress","host_session_id":"bs-1","completed_steps":2,"remaining_steps":3}
EOF
    cat > "$bs_dir/metrics-session.json" <<'EOF'
{"phases":[{"agent":"codex","estimated_tokens":500,"estimated_cost_usd":1.2},{"agent":"gemini","estimated_tokens":500,"estimated_cost_usd":1.2}],"totals":{"estimated_cost_usd":2.4,"agent_calls":2,"estimated_tokens":1000}}
EOF
    bs_json=$(OCTOPUS_BUDGET_CEILING="5.00" node "$BAND_STATE_MJS" --json --state-dir "$bs_dir" --session-id "bs-1")
    bs_summary=$(OCTOPUS_BUDGET_CEILING="5.00" node "$BAND_STATE_MJS" --state-dir "$bs_dir" --session-id "bs-1")
    if jq -e '
        .spend.projection.completed_steps == 2 and
        .spend.projection.remaining_steps == 3 and
        .spend.projection.avg_cost_per_step == 1.2 and
        .spend.projection.projected_remaining == 3.6 and
        .spend.projection.projected_total == 6 and
        .spend.projection.budget_warning == true and
        .spend.projection.budget_overage == 1
    ' >/dev/null <<<"$bs_json" && \
       assert_contains "$bs_summary" "Est. remaining: \$3.60" "band-state summary missing Est. remaining" && \
       assert_contains "$bs_summary" "Est. \$6.00 > \$5.00 budget" "band-state summary missing budget warning"; then
        test_pass
    else
        test_fail "band-state projection mismatch: json=$bs_json summary=$bs_summary"
    fi
else
    test_skip "Node.js not available"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 6: Invalid and negative input rejection
# ═══════════════════════════════════════════════════════════════════════════════

test_case "rejects negative completed steps"
set +e
err=$(bash "$METRICS_SCRIPT" project --completed-steps -1 --remaining-steps 3 --spent 2.40 2>&1)
rc=$?
set -e
if assert_failure "$rc" "negative completed steps should fail" && \
   assert_contains "$err" "non-negative integer" "expected validation message"; then
    test_pass
fi

test_case "rejects negative remaining steps"
set +e
err=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps -3 --spent 2.40 2>&1)
rc=$?
set -e
if assert_failure "$rc" "negative remaining steps should fail" && \
   assert_contains "$err" "non-negative integer" "expected validation message"; then
    test_pass
fi

test_case "rejects negative spent amount"
set +e
err=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent -2.40 2>&1)
rc=$?
set -e
if assert_failure "$rc" "negative spent should fail" && \
   assert_contains "$err" "non-negative number" "expected validation message"; then
    test_pass
fi

test_case "rejects negative and non-numeric budget ceiling"
set +e
bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget -5.00 >/dev/null 2>&1
rc_neg=$?
bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget notanumber >/dev/null 2>&1
rc_nan=$?
set -e
if assert_failure "$rc_neg" "negative budget should fail" && \
   assert_failure "$rc_nan" "non-numeric budget should fail"; then
    test_pass
fi

test_case "rejects non-integer completed steps and non-numeric spent"
set +e
bash "$METRICS_SCRIPT" project --completed-steps 2.5 --remaining-steps 3 --spent 2.40 >/dev/null 2>&1
rc_float=$?
bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent abc >/dev/null 2>&1
rc_str=$?
set -e
if assert_failure "$rc_float" "decimal completed steps should fail" && \
   assert_failure "$rc_str" "non-numeric spent should fail"; then
    test_pass
fi

test_case "rejects missing or corrupt --metrics-file"
bad_json="$TEST_TMP_DIR/corrupt.json"
echo "{not valid json" > "$bad_json"
set +e
bash "$METRICS_SCRIPT" project --metrics-file "$TEST_TMP_DIR/does-not-exist.json" >/dev/null 2>&1
rc_missing=$?
bash "$METRICS_SCRIPT" project --metrics-file "$bad_json" >/dev/null 2>&1
rc_corrupt=$?
set -e
if assert_failure "$rc_missing" "missing metrics file should fail" && \
   assert_failure "$rc_corrupt" "corrupt metrics JSON should fail"; then
    test_pass
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 7: Zero bc usage (static + runtime verification)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "zero bc invocations in metrics-tracker.sh and octopus-statusline.sh"
if grep -En '(^|[[:space:]|;(])bc([[:space:]]|$)' "$METRICS_SCRIPT" "$STATUSLINE_SH" | grep -v '^[[:space:]]*#' >/dev/null 2>&1; then
    test_fail "found forbidden bc usage in metrics-tracker.sh or octopus-statusline.sh"
else
    # Runtime proof: place a failing bc shim ahead of PATH
    mock_command bc 'echo "FORBIDDEN bc call" >&2; exit 99'
    out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
        --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 5.00 --json)
    bc_calls=$(cat "$TEST_TMP_DIR/mock_bc_count")
    unmock_command bc
    if jq -e '.projected_total == 6 and .budget_warning == true' >/dev/null <<<"$out" && \
       [[ "$bc_calls" == "0" ]]; then
        test_pass
    else
        test_fail "zero-bc runtime proof failed (bc_calls=${bc_calls}, out=${out})"
    fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 8: Round 1 /refine P2 Regression & Cross-Consumer Parity Tests
# ═══════════════════════════════════════════════════════════════════════════════

test_case "--metrics-file counts distinct completed phases (2 agents in same probe phase = 1, no premature extrapolation)"
same_phase_json="$TEST_TMP_DIR/same-phase-metrics.json"
cat > "$same_phase_json" <<'EOF'
{
  "session_id": "test-same-phase",
  "total_phases": 4,
  "phases": [
    { "agent": "codex", "phase": "probe", "estimated_cost_usd": 0.90 },
    { "agent": "gemini", "phase": "probe", "estimated_cost_usd": 1.10 }
  ],
  "totals": {
    "estimated_cost_usd": 2.00,
    "agent_calls": 2
  }
}
EOF
out=$(bash "$METRICS_SCRIPT" project --metrics-file "$same_phase_json" --json)
if jq -e '
    .projection_available == false and
    .reason == "insufficient_samples" and
    .completed_steps == 1 and
    .remaining_steps == 3 and
    .spent_usd == 2 and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "2 agents in same probe phase should count as 1 distinct phase: $out"
fi

test_case "--metrics-file prefers authoritative completed_phases counter over .phases[] rows"
auth_counter_json="$TEST_TMP_DIR/auth-counter-metrics.json"
cat > "$auth_counter_json" <<'EOF'
{
  "completed_phases": 1,
  "total_phases": 4,
  "phases": [
    { "agent": "codex", "phase": "probe", "estimated_cost_usd": 0.50 },
    { "agent": "gemini", "phase": "grasp", "estimated_cost_usd": 0.70 }
  ],
  "totals": { "estimated_cost_usd": 1.20, "agent_calls": 2 }
}
EOF
out=$(bash "$METRICS_SCRIPT" project --metrics-file "$auth_counter_json" --json)
if jq -e '.projection_available == false and .completed_steps == 1 and .remaining_steps == 3' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "authoritative completed_phases counter should take precedence: $out"
fi

test_case "base-10 integer normalization handles leading zeros (--completed-steps 08 --total-steps 010)"
out_total=$(bash "$METRICS_SCRIPT" project --completed-steps 08 --total-steps 010 --spent 8.00 --json)
out_rem=$(bash "$METRICS_SCRIPT" project --completed-steps 08 --remaining-steps 02 --spent 8.00 --json)
if jq -e '
    .projection_available == true and
    .completed_steps == 8 and
    .remaining_steps == 2 and
    .spent_usd == 8 and
    .avg_cost_per_step == 1 and
    .projected_remaining == 2 and
    .projected_total == 10
' >/dev/null <<<"$out_total" && \
   jq -e '.completed_steps == 8 and .remaining_steps == 2 and .projected_total == 10' >/dev/null <<<"$out_rem"; then
    test_pass
else
    test_fail "base-10 leading-zero normalization failed: total=$out_total rem=$out_rem"
fi

test_case "rejects non-finite and astronomical float values (--spent 1e999, inf, nan, 1e15, computed overflow)"
float_ok=true
for bad_spent in "1e999" "inf" "Infinity" "nan" "NaN" "1e15"; do
    set +e
    bad_out=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent "$bad_spent" --json 2>/dev/null)
    bad_rc=$?
    set -e
    if [[ "$bad_rc" -eq 0 || -n "$bad_out" ]]; then
        test_fail "--spent $bad_spent must fail nonzero with empty stdout (rc=$bad_rc, out=$bad_out)"
        float_ok=false
        break
    fi
done
if [[ "$float_ok" == "true" ]]; then
    set +e
    ovf_out=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 100 --spent 1e14 --json 2>/dev/null)
    ovf_rc=$?
    bovf_out=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget 1e999 --json 2>/dev/null)
    bovf_rc=$?
    set -e
    if assert_failure "$ovf_rc" "computed projection >= 1e15 must fail nonzero" && \
       assert_equals "" "$ovf_out" "computed overflow must emit no stdout" && \
       assert_failure "$bovf_rc" "--budget 1e999 must fail nonzero" && \
       assert_equals "" "$bovf_out" "--budget 1e999 must emit no stdout"; then
        test_pass
    fi
fi

test_case "OCTOPUS_BUDGET_CEILING=abc is ignored gracefully while explicit --budget abc fails"
out_ignored=$(OCTOPUS_BUDGET_CEILING="abc" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
out_fallthrough=$(OCTOPUS_BUDGET_CEILING="abc" OCTOPUS_MAX_COST_USD="4" bash "$METRICS_SCRIPT" project \
    --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
set +e
err_flag=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget abc 2>&1)
rc_flag=$?
set -e
if jq -e '.projection_available == true and .budget_ceiling == null and .budget_warning == false' >/dev/null <<<"$out_ignored" && \
   jq -e '.projection_available == true and .budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2' >/dev/null <<<"$out_fallthrough" && \
   assert_failure "$rc_flag" "explicit --budget abc must fail nonzero" && \
   assert_contains "$err_flag" "--budget" "error message must name --budget"; then
    test_pass
else
    test_fail "invalid env vs explicit --budget mismatch: ignored=$out_ignored fallthrough=$out_fallthrough err=$err_flag"
fi

test_case "4e0 and OCTOPUS_MAX_COST_USD=4 parity across CLI, HUD, Tier 2 statusline, and band-state"
if command -v node >/dev/null 2>&1; then
    parity_home="$TEST_TMP_DIR/parity-home"
    setup_hud_home "$parity_home"
    sid="parity-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    cat > "$parity_home/.claude-octopus/session.json" <<EOF
{
  "current_phase": "tangle",
  "status": "in_progress",
  "host_session_id": "$sid",
  "completed_steps": 2,
  "remaining_steps": 3
}
EOF
    cat > "$parity_home/.claude-octopus/metrics-session.json" <<'EOF'
{
  "phases": [
    { "agent": "codex", "phase": "probe", "estimated_cost_usd": 1.20 },
    { "agent": "gemini", "phase": "grasp", "estimated_cost_usd": 1.20 }
  ],
  "totals": { "estimated_cost_usd": 2.40, "agent_calls": 2, "estimated_tokens": 1000 }
}
EOF
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$sid")

    # (a) Scientific notation 4e0 across all 4 consumers
    cli_4e0=$(OCTOPUS_BUDGET_CEILING="4e0" bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
    hud_4e0=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_4e0=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_4e0=$(env -i PATH="$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        node "$BAND_STATE_MJS" --json --state-dir "$parity_home/.claude-octopus" --session-id "$sid")

    # (b) OCTOPUS_MAX_COST_USD=4 across all 4 consumers
    cli_max=$(OCTOPUS_MAX_COST_USD="4" bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
    hud_max=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_max=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_max=$(env -i PATH="$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        node "$BAND_STATE_MJS" --json --state-dir "$parity_home/.claude-octopus" --session-id "$sid")

    if jq -e '.budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2' >/dev/null <<<"$cli_4e0" && \
       assert_contains "$hud_4e0" "Est. \$6.00 > \$4.00 budget" "HUD 4e0 mismatch" && \
       assert_contains "$sl_4e0" "Est. \$6.00 > \$4.00 budget" "statusline 4e0 mismatch" && \
       jq -e '.spend.projection.budget_ceiling == 4 and .spend.projection.budget_warning == true and .spend.projection.budget_overage == 2' >/dev/null <<<"$bs_4e0" && \
       jq -e '.budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2' >/dev/null <<<"$cli_max" && \
       assert_contains "$hud_max" "Est. \$6.00 > \$4.00 budget" "HUD OCTOPUS_MAX_COST_USD=4 mismatch" && \
       assert_contains "$sl_max" "Est. \$6.00 > \$4.00 budget" "statusline OCTOPUS_MAX_COST_USD=4 mismatch" && \
       jq -e '.spend.projection.budget_ceiling == 4 and .spend.projection.budget_warning == true and .spend.projection.budget_overage == 2' >/dev/null <<<"$bs_max"; then
        test_pass
    else
        test_fail "4e0 / OCTOPUS_MAX_COST_USD=4 parity failed"
    fi
else
    test_skip "Node.js not available"
fi

test_case "strict numeric grammar rejects ' 5' and '0x10' across CLI, HUD, statusline, and band-state"
if command -v node >/dev/null 2>&1; then
    rej_home="$TEST_TMP_DIR/reject-home"
    setup_hud_home "$rej_home"
    sid="rej-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    cat > "$rej_home/.claude-octopus/session.json" <<EOF
{
  "current_phase": "tangle",
  "status": "in_progress",
  "host_session_id": "$sid",
  "completed_steps": 2,
  "remaining_steps": 3
}
EOF
    cat > "$rej_home/.claude-octopus/metrics-session.json" <<'EOF'
{
  "totals": { "estimated_cost_usd": 2.40, "agent_calls": 2, "estimated_tokens": 1000 }
}
EOF
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$sid")

    # Explicit CLI --budget must fail on " 5" and "0x10"
    set +e
    bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget " 5" >/dev/null 2>&1
    rc_ws=$?
    bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --budget "0x10" >/dev/null 2>&1
    rc_hex=$?
    set -e

    # Ambient env vars with " 5" and "0x10" are rejected/ignored cleanly across all 4 consumers
    cli_ws=$(OCTOPUS_BUDGET_CEILING=" 5" OCTO_BUDGET_CEILING="0x10" bash "$METRICS_SCRIPT" project \
        --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
    hud_ws=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$rej_home" OCTOPUS_BUDGET_CEILING=" 5" OCTO_BUDGET_CEILING="0x10" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_ws=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$rej_home" OCTOPUS_BUDGET_CEILING=" 5" OCTO_BUDGET_CEILING="0x10" \
        bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_ws=$(env -i PATH="$PATH" HOME="$rej_home" OCTOPUS_BUDGET_CEILING=" 5" OCTO_BUDGET_CEILING="0x10" \
        node "$BAND_STATE_MJS" --json --state-dir "$rej_home/.claude-octopus" --session-id "$sid")

    if assert_failure "$rc_ws" "explicit --budget ' 5' must fail" && \
       assert_failure "$rc_hex" "explicit --budget '0x10' must fail" && \
       jq -e '.budget_ceiling == null and .budget_warning == false' >/dev/null <<<"$cli_ws" && \
       assert_not_contains "$hud_ws" "budget" "HUD must ignore ' 5' and '0x10'" && \
       assert_not_contains "$sl_ws" "budget" "statusline must ignore ' 5' and '0x10'" && \
       jq -e '.spend.projection.budget_ceiling == null and .spend.projection.budget_warning == false' >/dev/null <<<"$bs_ws"; then
        test_pass
    else
        test_fail "strict grammar rejection failed across consumers"
    fi
else
    test_skip "Node.js not available"
fi

test_case "HUD (octopus-hud.mjs) with no total/remaining phases shows no projection"
if command -v node >/dev/null 2>&1; then
    notot_home="$TEST_TMP_DIR/hud-no-total"
    setup_hud_home "$notot_home"
    cat > "$notot_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "completed_phases": 2
}
EOF
    sid="hud-notot-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    hud_out=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$notot_home" OCTOPUS_BUDGET_CEILING="4.00" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    if assert_contains "$hud_out" "Spent: \$2.40" "HUD should still display Spent" && \
       assert_not_contains "$hud_out" "Est. remaining:" "HUD must not use hardcoded 4-phase fallback when total/remaining unset" && \
       assert_not_contains "$hud_out" "budget" "HUD must not emit budget warning without projection"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "band-state.mjs CLI omits projection for inactive/foreign session or missing spend"
if command -v node >/dev/null 2>&1; then
    bs_gate_dir="$TEST_TMP_DIR/band-state-gate"
    mkdir -p "$bs_gate_dir"
    cat > "$bs_gate_dir/session.json" <<'EOF'
{"current_phase":"tangle","status":"in_progress","host_session_id":"bs-active","completed_steps":2,"remaining_steps":3}
EOF
    # Missing spend source (active session, no metrics/usage files) -> no projection
    bs_no_spend=$(node "$BAND_STATE_MJS" --json --state-dir "$bs_gate_dir" --session-id "bs-active")
    # Add spend, then query with foreign session id -> inactive -> no projection
    cat > "$bs_gate_dir/metrics-session.json" <<'EOF'
{"totals":{"estimated_cost_usd":2.40,"agent_calls":2,"estimated_tokens":1000}}
EOF
    bs_foreign=$(node "$BAND_STATE_MJS" --json --state-dir "$bs_gate_dir" --session-id "bs-foreign")
    if jq -e '.workflow.active == true and .spend.source == null and (.spend | has("projection") | not)' >/dev/null <<<"$bs_no_spend" && \
       jq -e '.workflow.active == false and (.spend | has("projection") | not)' >/dev/null <<<"$bs_foreign"; then
        test_pass
    else
        test_fail "band-state gating mismatch: no_spend=$bs_no_spend foreign=$bs_foreign"
    fi
else
    test_skip "Node.js not available"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 9: Round 2 /refine Parity Regressions (spend source, precedence, session gating)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "--metrics-file without numeric spend emits no_spend_source (never \$0.00), while explicit 0 projects \$0.00"
no_spend_json="$TEST_TMP_DIR/metrics-no-spend.json"
printf '{"completed_steps":3,"remaining_steps":1}\n' > "$no_spend_json"
out_missing=$(bash "$METRICS_SCRIPT" project --metrics-file "$no_spend_json" --json)
plain_missing=$(bash "$METRICS_SCRIPT" project --metrics-file "$no_spend_json")

null_spend_json="$TEST_TMP_DIR/metrics-null-spend.json"
cat > "$null_spend_json" <<'EOF'
{
  "completed_steps": 3,
  "remaining_steps": 1,
  "totals": { "estimated_cost_usd": null, "cost_usd": null },
  "spent_usd": null,
  "cost_usd": null
}
EOF
out_null=$(bash "$METRICS_SCRIPT" project --metrics-file "$null_spend_json" --json)

zero_spend_json="$TEST_TMP_DIR/metrics-zero-spend.json"
printf '{"completed_steps":3,"remaining_steps":1,"totals":{"estimated_cost_usd":0}}\n' > "$zero_spend_json"
out_zero=$(bash "$METRICS_SCRIPT" project --metrics-file "$zero_spend_json" --json)

zero_cost_usd_json="$TEST_TMP_DIR/metrics-zero-cost-usd.json"
printf '{"completed_steps":3,"remaining_steps":1,"cost_usd":0}\n' > "$zero_cost_usd_json"
out_zero_cost=$(bash "$METRICS_SCRIPT" project --metrics-file "$zero_cost_usd_json" --json)

if jq -e '
    .projection_available == false and
    .reason == "no_spend_source" and
    .completed_steps == 3 and
    .remaining_steps == 1 and
    .spent_usd == null and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null and
    .budget_warning == false and
    .hud_text == ""
' >/dev/null <<<"$out_missing" && \
   assert_equals "" "$plain_missing" "plain output must not fabricate \$0.00 when spend is absent" && \
   jq -e '.projection_available == false and .reason == "no_spend_source" and .spent_usd == null' >/dev/null <<<"$out_null" && \
   jq -e '
    .projection_available == true and
    .reason == null and
    .spent_usd == 0 and
    .projected_remaining == 0 and
    .projected_total == 0 and
    .hud_text == "Spent: $0.00 | Est. remaining: $0.00"
' >/dev/null <<<"$out_zero" && \
   jq -e '.projection_available == true and .spent_usd == 0 and .hud_text == "Spent: $0.00 | Est. remaining: $0.00"' >/dev/null <<<"$out_zero_cost"; then
    test_pass
else
    test_fail "no_spend_source / explicit 0 mismatch: missing=$out_missing null=$out_null zero=$out_zero zero_cost=$out_zero_cost"
fi

test_case "session ceiling \$4 beats metrics ceiling \$10 when projected \$6 across CLI, HUD, statusline, and band-state"
if command -v node >/dev/null 2>&1; then
    prec_home="$TEST_TMP_DIR/prec-home"
    setup_hud_home "$prec_home"
    sid="prec-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    prec_session="$prec_home/.claude-octopus/session.json"
    prec_metrics="$prec_home/.claude-octopus/metrics-session.json"
    cat > "$prec_session" <<EOF
{
  "current_phase": "tangle",
  "status": "in_progress",
  "host_session_id": "$sid",
  "completed_steps": 2,
  "remaining_steps": 3,
  "budget_ceiling": 4
}
EOF
    cat > "$prec_metrics" <<EOF
{
  "session_id": "$sid",
  "completed_steps": 2,
  "remaining_steps": 3,
  "budget_ceiling": 10,
  "totals": { "estimated_cost_usd": 2.40, "agent_calls": 2, "estimated_tokens": 1000 }
}
EOF
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    # CLI with explicit --session-file
    cli_explicit=$(bash "$METRICS_SCRIPT" project --metrics-file "$prec_metrics" --session-file "$prec_session" --json)
    # CLI with default HOME/.claude-octopus/session.json (unset OCTOPUS_SESSION_FILE)
    cli_default=$(env -i PATH="$PATH" HOME="$prec_home" bash "$METRICS_SCRIPT" project --metrics-file "$prec_metrics" --json)
    # CLI with OCTOPUS_SESSION_FILE env default
    cli_env=$(env -i PATH="$PATH" HOME="$TEST_TMP_DIR/other-home" OCTOPUS_SESSION_FILE="$prec_session" \
        bash "$METRICS_SCRIPT" project --metrics-file "$prec_metrics" --json)

    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$sid")
    hud_prec=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$prec_home" node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_prec=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$prec_home" bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_prec=$(env -i PATH="$PATH" HOME="$prec_home" node "$BAND_STATE_MJS" --json --state-dir "$prec_home/.claude-octopus" --session-id "$sid")

    if jq -e '.budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2 and .projected_total == 6' >/dev/null <<<"$cli_explicit" && \
       jq -e '.budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2' >/dev/null <<<"$cli_default" && \
       jq -e '.budget_ceiling == 4 and .budget_warning == true and .budget_overage == 2' >/dev/null <<<"$cli_env" && \
       assert_contains "$hud_prec" "Est. \$6.00 > \$4.00 budget" "HUD should warn on session ceiling \$4" && \
       assert_contains "$sl_prec" "Est. \$6.00 > \$4.00 budget" "statusline should warn on session ceiling \$4" && \
       jq -e '.spend.projection.budget_ceiling == 4 and .spend.projection.budget_warning == true and .spend.projection.budget_overage == 2' >/dev/null <<<"$bs_prec"; then
        test_pass
    else
        test_fail "session > metrics ceiling precedence failed: explicit=$cli_explicit default=$cli_default env=$cli_env hud=$hud_prec sl=$sl_prec bs=$bs_prec"
    fi
else
    test_skip "Node.js not available"
fi

test_case "CLI prefers completed_steps over completed_phases (and remaining_steps/total_steps over *_phases)"
steps_pref_json="$TEST_TMP_DIR/steps-pref.json"
cat > "$steps_pref_json" <<'EOF'
{
  "completed_steps": 3,
  "completed_phases": 1,
  "remaining_steps": 1,
  "remaining_phases": 3,
  "totals": { "estimated_cost_usd": 3.00 }
}
EOF
total_pref_json="$TEST_TMP_DIR/total-pref.json"
cat > "$total_pref_json" <<'EOF'
{
  "completed_steps": 2,
  "completed_phases": 5,
  "total_steps": 5,
  "total_phases": 9,
  "totals": { "estimated_cost_usd": 2.40 }
}
EOF
out_steps=$(bash "$METRICS_SCRIPT" project --metrics-file "$steps_pref_json" --json)
out_total=$(bash "$METRICS_SCRIPT" project --metrics-file "$total_pref_json" --json)
if jq -e '
    .projection_available == true and
    .completed_steps == 3 and
    .remaining_steps == 1 and
    .avg_cost_per_step == 1 and
    .projected_remaining == 1 and
    .projected_total == 4
' >/dev/null <<<"$out_steps" && \
   jq -e '
    .projection_available == true and
    .completed_steps == 2 and
    .remaining_steps == 3 and
    .projected_total == 6
' >/dev/null <<<"$out_total"; then
    test_pass
else
    test_fail "completed_steps/total_steps precedence failed: steps=$out_steps total=$out_total"
fi

test_case "HUD and Tier 2 statusline suppress projection and budget warning for failed, completed, done, expired, or foreign sessions"
if command -v node >/dev/null 2>&1; then
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    gate_ok="true"
    for case_name in failed phase_failed completed_status done_phase foreign_host foreign_sid expired; do
        g_home="$TEST_TMP_DIR/gate-${case_name}"
        setup_hud_home "$g_home"
        g_sid="caller-${case_name}-$$-$RANDOM"
        BRIDGE_FILES+=("/tmp/octopus-ctx-${g_sid}.json")
        g_session="$g_home/.claude-octopus/session.json"
        case "$case_name" in
            failed)
                printf '{"current_phase":"tangle","status":"failed","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$g_sid" > "$g_session"
                ;;
            phase_failed)
                printf '{"current_phase":"tangle","status":"in_progress","phase_status":"failed","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$g_sid" > "$g_session"
                ;;
            completed_status)
                printf '{"current_phase":"tangle","status":"completed","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$g_sid" > "$g_session"
                ;;
            done_phase)
                printf '{"current_phase":"done","status":"in_progress","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$g_sid" > "$g_session"
                ;;
            foreign_host)
                printf '{"current_phase":"tangle","status":"in_progress","host_session_id":"other-session","completed_steps":2,"remaining_steps":3}\n' > "$g_session"
                ;;
            foreign_sid)
                printf '{"current_phase":"tangle","status":"in_progress","session_id":"other-session","completed_steps":2,"remaining_steps":3}\n' > "$g_session"
                ;;
            expired)
                printf '{"current_phase":"tangle","status":"in_progress","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$g_sid" > "$g_session"
                node -e 'const fs = require("node:fs"); const old = new Date(Date.now() - 25 * 3600 * 1000); fs.utimesSync(process.argv[1], old, old);' "$g_session"
                ;;
        esac
        hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$g_sid")
        sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$g_sid")
        hud_g=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$g_home" OCTOPUS_BUDGET_CEILING="4.00" \
            node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
        sl_g=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$g_home" OCTOPUS_BUDGET_CEILING="4.00" \
            bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
        if [[ "$hud_g" == *"Est. remaining:"* || "$hud_g" == *"budget"* ]]; then
            test_fail "HUD leaked projection/budget for ${case_name}: $hud_g"
            gate_ok="false"
            break
        fi
        if [[ "$sl_g" == *"Est. remaining:"* || "$sl_g" == *"budget"* ]]; then
            test_fail "statusline leaked projection/budget for ${case_name}: $sl_g"
            gate_ok="false"
            break
        fi
    done
    if [[ "$gate_ok" == "true" ]]; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "HUD workflow row does not fabricate 2/4 or 0/4 when total_phases/total_steps is missing"
if command -v node >/dev/null 2>&1; then
    unk_home="$TEST_TMP_DIR/hud-unknown-total"
    setup_hud_home "$unk_home"
    sid="hud-unk-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")

    # (a) completed_phases=2, no total -> must render 2/? and never 2/4 or 0/4
    printf '{"current_phase":"tangle","status":"in_progress","host_session_id":"%s","completed_phases":2}\n' "$sid" > "$unk_home/.claude-octopus/session.json"
    hud_two=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$unk_home" node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)

    # (b) no completed and no total -> must never render 0/4 or 2/4
    printf '{"current_phase":"tangle","status":"in_progress","host_session_id":"%s"}\n' "$sid" > "$unk_home/.claude-octopus/session.json"
    hud_none=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$unk_home" node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)

    if assert_contains "$hud_two" "tangle 2/?" "HUD should render 2/? when total is unset" && \
       assert_not_contains "$hud_two" "2/4" "HUD must not fabricate 2/4" && \
       assert_not_contains "$hud_two" "0/4" "HUD must not fabricate 0/4" && \
       assert_contains "$hud_none" "tangle" "HUD should still display active phase" && \
       assert_not_contains "$hud_none" "0/4" "HUD must not fabricate 0/4 when counts unset" && \
       assert_not_contains "$hud_none" "2/4" "HUD must not fabricate 2/4"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Group 10: PR #1754 Review Regressions (Threads 7, 8, 16, 17, 18)
# ═══════════════════════════════════════════════════════════════════════════════

test_case "supervised approval checkpoint (phase_status=completed on non-terminal phase) stays visible in HUD and Tier 2 statusline while terminal/failed workflow statuses remain rejected"
if command -v node >/dev/null 2>&1; then
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    # (a) Active supervised checkpoints must stay visible with projection in both HUD and statusline
    cp_ok="true"
    for cp_case in unset_status active_status running_status waiting_status paused_status; do
        cp_home="$TEST_TMP_DIR/cp-${cp_case}"
        setup_hud_home "$cp_home"
        cp_sid="cp-${cp_case}-$$-$RANDOM"
        BRIDGE_FILES+=("/tmp/octopus-ctx-${cp_sid}.json")
        cp_session="$cp_home/.claude-octopus/session.json"
        case "$cp_case" in
            unset_status)
                printf '{"current_phase":"grasp","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$cp_sid" > "$cp_session"
                ;;
            active_status)
                printf '{"current_phase":"grasp","status":"active","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$cp_sid" > "$cp_session"
                ;;
            running_status)
                printf '{"current_phase":"grasp","status":"running","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$cp_sid" > "$cp_session"
                ;;
            waiting_status)
                printf '{"current_phase":"grasp","status":"waiting","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$cp_sid" > "$cp_session"
                ;;
            paused_status)
                printf '{"current_phase":"grasp","workflow_status":"paused","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$cp_sid" > "$cp_session"
                ;;
        esac
        hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$cp_sid")
        sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$cp_sid")
        hud_cp=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$cp_home" node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
        sl_cp=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$cp_home" bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
        if [[ "$hud_cp" != *"grasp"* || "$hud_cp" != *'Spent: $2.40 | Est. remaining: $2.40'* ]]; then
            test_fail "HUD hid supervised checkpoint for ${cp_case}: $hud_cp"
            cp_ok="false"
            break
        fi
        if [[ "$sl_cp" != *"grasp"* || "$sl_cp" != *'Spent: $2.40 | Est. remaining: $2.40'* ]]; then
            test_fail "statusline hid supervised checkpoint for ${cp_case}: $sl_cp"
            cp_ok="false"
            break
        fi
    done

    # (b) Terminal workflow statuses, failed/aborted/cancelled/error statuses, and terminal phases still rejected
    if [[ "$cp_ok" == "true" ]]; then
        for rej_case in status_completed status_stopped status_idle wf_finished phase_aborted phase_cancelled phase_error terminal_phase; do
            rej_home="$TEST_TMP_DIR/cprej-${rej_case}"
            setup_hud_home "$rej_home"
            rej_sid="cprej-${rej_case}-$$-$RANDOM"
            BRIDGE_FILES+=("/tmp/octopus-ctx-${rej_sid}.json")
            rej_session="$rej_home/.claude-octopus/session.json"
            case "$rej_case" in
                status_completed)
                    printf '{"current_phase":"grasp","status":"completed","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                status_stopped)
                    printf '{"current_phase":"grasp","status":"stopped","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                status_idle)
                    printf '{"current_phase":"grasp","status":"idle","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                wf_finished)
                    printf '{"current_phase":"grasp","workflow_status":"finished","phase_status":"completed","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                phase_aborted)
                    printf '{"current_phase":"grasp","status":"in_progress","phase_status":"aborted","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                phase_cancelled)
                    printf '{"current_phase":"grasp","status":"in_progress","phase_status":"cancelled","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                phase_error)
                    printf '{"current_phase":"grasp","status":"in_progress","phase_status":"error","host_session_id":"%s","completed_phases":2,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
                terminal_phase)
                    printf '{"current_phase":"complete","phase_status":"completed","host_session_id":"%s","completed_phases":4,"total_phases":4}\n' "$rej_sid" > "$rej_session"
                    ;;
            esac
            hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$rej_sid")
            sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$rej_sid")
            hud_r=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$rej_home" node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
            sl_r=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$rej_home" bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
            if [[ "$hud_r" == *"Est. remaining:"* ]]; then
                test_fail "HUD leaked projection for ${rej_case}: $hud_r"
                cp_ok="false"
                break
            fi
            if [[ "$sl_r" == *"Est. remaining:"* ]]; then
                test_fail "statusline leaked projection for ${rej_case}: $sl_r"
                cp_ok="false"
                break
            fi
        done
    fi

    if [[ "$cp_ok" == "true" ]]; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "explicit cost.total_cost_usd=0 projects \$0.00 while missing/null/invalid cost suppresses projection in HUD and Tier 2 statusline"
if command -v node >/dev/null 2>&1; then
    mkdir -p "$TEST_TMP_DIR/no-node-bin"
    printf '#!/bin/sh\necho 0\n' > "$TEST_TMP_DIR/no-node-bin/node"
    chmod +x "$TEST_TMP_DIR/no-node-bin/node"

    z_home="$TEST_TMP_DIR/zero-cost-home"
    setup_hud_home "$z_home"
    z_sid="zero-cost-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${z_sid}.json")
    printf '{"current_phase":"tangle","status":"in_progress","host_session_id":"%s","completed_steps":2,"remaining_steps":3}\n' "$z_sid" > "$z_home/.claude-octopus/session.json"

    # Explicit numeric 0 -> valid $0.00 projection in BOTH HUD and Tier 2 statusline
    hud_in_zero=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":0},"version":"2.1.79"}' "$z_sid")
    sl_in_zero=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":0}}' "$z_sid")
    hud_zero=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$z_home" node "$HUD_MJS" <<<"$hud_in_zero" 2>/dev/null | strip_hud_ansi)
    sl_zero=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$z_home" bash "$STATUSLINE_SH" <<<"$sl_in_zero" | strip_hud_ansi)

    # Missing cost, null cost, and invalid string cost -> suppressed in BOTH HUD and Tier 2 statusline
    hud_in_missing=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"version":"2.1.79"}' "$z_sid")
    sl_in_missing=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20}}' "$z_sid")
    hud_in_null=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":null},"version":"2.1.79"}' "$z_sid")
    sl_in_null=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":null}}' "$z_sid")
    hud_in_bad=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":"invalid"},"version":"2.1.79"}' "$z_sid")
    sl_in_bad=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":"invalid"}}' "$z_sid")

    hud_missing=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$z_home" node "$HUD_MJS" <<<"$hud_in_missing" 2>/dev/null | strip_hud_ansi)
    sl_missing=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$z_home" bash "$STATUSLINE_SH" <<<"$sl_in_missing" | strip_hud_ansi)
    hud_null=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$z_home" node "$HUD_MJS" <<<"$hud_in_null" 2>/dev/null | strip_hud_ansi)
    sl_null=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$z_home" bash "$STATUSLINE_SH" <<<"$sl_in_null" | strip_hud_ansi)
    hud_bad=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$z_home" node "$HUD_MJS" <<<"$hud_in_bad" 2>/dev/null | strip_hud_ansi)
    sl_bad=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$z_home" bash "$STATUSLINE_SH" <<<"$sl_in_bad" | strip_hud_ansi)

    if assert_contains "$hud_zero" "Spent: \$0.00 | Est. remaining: \$0.00" "HUD must project \$0.00 for explicit cost.total_cost_usd=0" && \
       assert_contains "$sl_zero" "Spent: \$0.00 | Est. remaining: \$0.00" "statusline must project \$0.00 for explicit cost.total_cost_usd=0" && \
       assert_not_contains "$hud_missing" "Est. remaining:" "HUD must suppress projection when cost missing" && \
       assert_not_contains "$sl_missing" "Est. remaining:" "statusline must suppress projection when cost missing" && \
       assert_not_contains "$hud_null" "Est. remaining:" "HUD must suppress projection when cost is null" && \
       assert_not_contains "$sl_null" "Est. remaining:" "statusline must suppress projection when cost is null" && \
       assert_contains "$hud_bad" "tangle" "HUD must still render safely when cost is invalid string" && \
       assert_not_contains "$hud_bad" "Est. remaining:" "HUD must suppress projection when cost is invalid string" && \
       assert_not_contains "$sl_bad" "Est. remaining:" "statusline must suppress projection when cost is invalid string"; then
        test_pass
    fi
else
    test_skip "Node.js not available"
fi

test_case "metrics-tracker.sh prefers matching session.json step counts over .phases[], documents fallback in --help, and emits step_source metadata"
m16_metrics="$TEST_TMP_DIR/m16-metrics.json"
m16_session_match="$TEST_TMP_DIR/m16-session-match.json"
m16_session_foreign="$TEST_TMP_DIR/m16-session-foreign.json"
cat > "$m16_metrics" <<'EOF'
{
  "session_id": "sess-m16",
  "total_phases": 4,
  "phases": [
    { "agent": "codex", "phase": "probe", "estimated_cost_usd": 1.00 },
    { "agent": "gemini", "phase": "grasp", "estimated_cost_usd": 1.40 }
  ],
  "totals": { "estimated_cost_usd": 2.40, "agent_calls": 2 }
}
EOF
cat > "$m16_session_match" <<'EOF'
{
  "host_session_id": "sess-m16",
  "current_phase": "grasp",
  "status": "in_progress",
  "completed_phases": 1,
  "total_phases": 4
}
EOF
cat > "$m16_session_foreign" <<'EOF'
{
  "host_session_id": "sess-other",
  "current_phase": "ink",
  "status": "in_progress",
  "completed_phases": 3,
  "total_phases": 4
}
EOF

# Matching session.json authoritative completed_phases=1 wins over .phases[] (which has 2 distinct phases)
out_sess_match=$(bash "$METRICS_SCRIPT" project --metrics-file "$m16_metrics" --session-file "$m16_session_match" --json)
# Foreign session.json is ignored for steps -> falls back to .phases[] distinct phase names
out_sess_foreign=$(bash "$METRICS_SCRIPT" project --metrics-file "$m16_metrics" --session-file "$m16_session_foreign" --json)
# Explicit CLI flag reports explicit_completed_steps
out_cli_explicit=$(bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 2 --spent 2.40 --json)
# --help documents distinct_phases_with_finished_agents caveat
help_text=$(bash "$METRICS_SCRIPT" project --help)

if jq -e '
    .projection_available == false and
    .reason == "insufficient_samples" and
    .step_source == "explicit_completed_phases" and
    .completed_steps == 1 and
    .remaining_steps == 3
' >/dev/null <<<"$out_sess_match" && \
   jq -e '
    .projection_available == true and
    .step_source == "distinct_phases_with_finished_agents" and
    .completed_steps == 2 and
    .remaining_steps == 2 and
    .projected_total == 4.8
' >/dev/null <<<"$out_sess_foreign" && \
   jq -e '.projection_available == true and .step_source == "explicit_completed_steps"' >/dev/null <<<"$out_cli_explicit" && \
   assert_contains "$help_text" "distinct_phases_with_finished_agents" "--help must document distinct_phases_with_finished_agents" && \
   assert_contains "$help_text" "does not guarantee full phase completion" "--help must explain .phases[] fallback caveat"; then
    test_pass
else
    test_fail "Thread 16 step_source / session precedence check failed: match=$out_sess_match foreign=$out_sess_foreign cli=$out_cli_explicit"
fi

test_case "remaining_steps == 0 derived via --total-steps or --metrics-file emits no_remaining_steps spent-only output"
m17_done="$TEST_TMP_DIR/m17-done.json"
printf '{"completed_steps":4,"total_steps":4,"totals":{"estimated_cost_usd":5.50}}\n' > "$m17_done"
out_total_done=$(bash "$METRICS_SCRIPT" project --completed-steps 4 --total-steps 4 --spent 5.50 --json)
out_file_done=$(bash "$METRICS_SCRIPT" project --metrics-file "$m17_done" --json)
plain_file_done=$(bash "$METRICS_SCRIPT" project --metrics-file "$m17_done")
if jq -e '
    .projection_available == false and
    .reason == "no_remaining_steps" and
    .completed_steps == 4 and
    .remaining_steps == 0 and
    .spent_usd == 5.5 and
    .avg_cost_per_step == null and
    .projected_remaining == null and
    .projected_total == null and
    .hud_text == "Spent: $5.50"
' >/dev/null <<<"$out_total_done" && \
   jq -e '
    .projection_available == false and
    .reason == "no_remaining_steps" and
    .step_source == "explicit_completed_steps" and
    .projected_remaining == null and
    .projected_total == null and
    .hud_text == "Spent: $5.50"
' >/dev/null <<<"$out_file_done" && \
   assert_equals "Spent: \$5.50" "$plain_file_done" "plain output for 0 remaining steps from metrics file must be spent-only"; then
    test_pass
else
    test_fail "Thread 17 no_remaining_steps check failed: total=$out_total_done file=$out_file_done plain=$plain_file_done"
fi

test_case "metrics-tracker.sh ignores stale (>24h) or terminal/inactive default session.json while explicit --session-file remains authoritative"
stale_metrics="$TEST_TMP_DIR/t5-metrics.json"
cat > "$stale_metrics" <<'EOF'
{
  "session_id": "sess-t5",
  "completed_steps": 2,
  "remaining_steps": 3,
  "budget_ceiling": 10,
  "totals": { "estimated_cost_usd": 2.40 }
}
EOF

t5_ok="true"
for t5_case in expired status_completed status_failed wf_finished phase_failed phase_done missing_phase; do
    t5_home="$TEST_TMP_DIR/t5-${t5_case}"
    mkdir -p "$t5_home/.claude-octopus"
    t5_sess="$t5_home/.claude-octopus/session.json"
    case "$t5_case" in
        expired)
            cat > "$t5_sess" <<'EOF'
{
  "host_session_id": "sess-t5",
  "current_phase": "tangle",
  "status": "in_progress",
  "completed_steps": 1,
  "remaining_steps": 4,
  "budget_ceiling": 3
}
EOF
            touch -d "25 hours ago" "$t5_sess" 2>/dev/null || python3 -c 'import os, sys, time; t = time.time() - 25 * 3600; os.utime(sys.argv[1], (t, t))' "$t5_sess"
            ;;
        status_completed)
            printf '{"host_session_id":"sess-t5","current_phase":"tangle","status":"completed","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
        status_failed)
            printf '{"host_session_id":"sess-t5","current_phase":"tangle","status":"failed","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
        wf_finished)
            printf '{"host_session_id":"sess-t5","current_phase":"tangle","workflow_status":"finished","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
        phase_failed)
            printf '{"host_session_id":"sess-t5","current_phase":"tangle","status":"in_progress","phase_status":"failed","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
        phase_done)
            printf '{"host_session_id":"sess-t5","current_phase":"done","status":"in_progress","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
        missing_phase)
            printf '{"host_session_id":"sess-t5","status":"in_progress","completed_steps":1,"remaining_steps":4,"budget_ceiling":3}\n' > "$t5_sess"
            ;;
    esac

    # Implicit default lookup (both HOME/.claude-octopus/session.json and OCTOPUS_SESSION_FILE) MUST ignore stale/terminal session
    out_def_home=$(env -i PATH="$PATH" HOME="$t5_home" bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --json)
    out_def_env=$(env -i PATH="$PATH" HOME="$TEST_TMP_DIR/empty-home" OCTOPUS_SESSION_FILE="$t5_sess" bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --json)
    if ! jq -e '
        .projection_available == true and
        .completed_steps == 2 and
        .remaining_steps == 3 and
        .projected_total == 6 and
        .budget_ceiling == 10 and
        .budget_warning == false
    ' >/dev/null <<<"$out_def_home" || ! jq -e '
        .projection_available == true and
        .completed_steps == 2 and
        .remaining_steps == 3 and
        .projected_total == 6 and
        .budget_ceiling == 10 and
        .budget_warning == false
    ' >/dev/null <<<"$out_def_env"; then
        test_fail "default session lookup failed to ignore ${t5_case}: home=$out_def_home env=$out_def_env"
        t5_ok="false"
        break
    fi

    # Explicit --session-file remains authoritative (skips default freshness/activity check)
    out_explicit=$(env -i PATH="$PATH" HOME="$TEST_TMP_DIR/empty-home" bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --session-file "$t5_sess" --json)
    if ! jq -e '
        .projection_available == false and
        .reason == "insufficient_samples" and
        .completed_steps == 1 and
        .remaining_steps == 4 and
        .budget_ceiling == 3
    ' >/dev/null <<<"$out_explicit"; then
        test_fail "explicit --session-file was not authoritative for ${t5_case}: $out_explicit"
        t5_ok="false"
        break
    fi
done

t5_help=$(bash "$METRICS_SCRIPT" project --help)
if [[ "$t5_ok" == "true" ]] && \
   assert_contains "$t5_help" "explicit --session-file is authoritative" "--help must note explicit --session-file is authoritative" && \
   assert_contains "$t5_help" "skips the default" "--help must note explicit --session-file skips default freshness check"; then
    test_pass
fi

test_case "metrics-tracker.sh excludes mismatched default/explicit session from budget lookup while preserving explicit/env precedence"
mm_home="$TEST_TMP_DIR/mm-home"
mkdir -p "$mm_home/.claude-octopus"
mm_sess="$mm_home/.claude-octopus/session.json"
cat > "$mm_sess" <<'EOF'
{
  "host_session_id": "sess-other",
  "current_phase": "tangle",
  "status": "in_progress",
  "completed_steps": 1,
  "remaining_steps": 4,
  "budget_ceiling": 3
}
EOF
out_mm_def=$(env -i PATH="$PATH" HOME="$mm_home" bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --json)
out_mm_exp=$(env -i PATH="$PATH" HOME="$TEST_TMP_DIR/empty-home" bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --session-file "$mm_sess" --json)
out_mm_env=$(env -i PATH="$PATH" HOME="$mm_home" OCTOPUS_BUDGET_CEILING=5 bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --json)
out_mm_flag=$(env -i PATH="$PATH" HOME="$mm_home" OCTOPUS_BUDGET_CEILING=5 bash "$METRICS_SCRIPT" project --metrics-file "$stale_metrics" --budget 4 --json)
if jq -e '.projection_available == true and .completed_steps == 2 and .remaining_steps == 3 and .projected_total == 6 and .budget_ceiling == 10 and .budget_warning == false' >/dev/null <<<"$out_mm_def" && \
   jq -e '.projection_available == true and .completed_steps == 2 and .remaining_steps == 3 and .projected_total == 6 and .budget_ceiling == 10 and .budget_warning == false' >/dev/null <<<"$out_mm_exp" && \
   jq -e '.projection_available == true and .projected_total == 6 and .budget_ceiling == 5 and .budget_warning == true' >/dev/null <<<"$out_mm_env" && \
   jq -e '.projection_available == true and .projected_total == 6 and .budget_ceiling == 4 and .budget_warning == true' >/dev/null <<<"$out_mm_flag"; then
    test_pass
else
    test_fail "mismatched session budget isolation failed: def=$out_mm_def exp=$out_mm_exp env=$out_mm_env flag=$out_mm_flag"
fi

test_case "init_metrics_tracking records host_session_id separately from timestamp session_id and metrics project reads one validated snapshot"
ns_home="$TEST_TMP_DIR/ns-home"
mkdir -p "$ns_home/.claude-octopus"
ns_metrics="$ns_home/.claude-octopus/metrics-session.json"
ns_sess="$ns_home/.claude-octopus/session.json"

# 1. init_metrics_tracking records host_session_id alongside timestamp session_id when SESSION_ID is unset
(
    export HOME="$ns_home"
    export WORKSPACE_DIR="$ns_home"
    export METRICS_BASE="$ns_home/.claude-octopus"
    export CLAUDE_SESSION_ID="claude-host-42"
    unset SESSION_ID CLAUDE_CODE_SESSION_ID
    source "$METRICS_SCRIPT"
    init_metrics_tracking
)
init_ok="false"
if jq -e '(.session_id | test("^[0-9]{8}-[0-9]{6}$")) and .host_session_id == "claude-host-42"' "$ns_metrics" >/dev/null 2>&1; then
    init_ok="true"
fi

# Populate 2 finished phases and $2.40 spend without total_phases in metrics-session.json
jq '.phases = [{"phase":"probe","estimated_cost_usd":1.2},{"phase":"grasp","estimated_cost_usd":1.2}] | .totals.estimated_cost_usd = 2.40' \
    "$ns_metrics" > "${ns_metrics}.tmp" && mv "${ns_metrics}.tmp" "$ns_metrics"

# Matching Embrace session.json (host_session_id matches, total_phases=4, budget_ceiling=4)
cat > "$ns_sess" <<'EOF'
{
  "host_session_id": "claude-host-42",
  "current_phase": "tangle",
  "status": "in_progress",
  "total_phases": 4,
  "budget_ceiling": 4
}
EOF
out_ns_match=$(env -i PATH="$PATH" HOME="$ns_home" bash "$METRICS_SCRIPT" project --metrics-file "$ns_metrics" --json)

# Legacy metrics file (timestamp session_id only, no host_session_id) matches via CLAUDE_SESSION_ID caller check
ns_legacy_metrics="$TEST_TMP_DIR/ns-legacy-metrics.json"
jq 'del(.host_session_id)' "$ns_metrics" > "$ns_legacy_metrics"
out_ns_legacy_match=$(env -i PATH="$PATH" HOME="$ns_home" CLAUDE_SESSION_ID="claude-host-42" bash "$METRICS_SCRIPT" project --metrics-file "$ns_legacy_metrics" --json)
out_ns_legacy_foreign=$(env -i PATH="$PATH" HOME="$ns_home" CLAUDE_SESSION_ID="claude-other-99" bash "$METRICS_SCRIPT" project --metrics-file "$ns_legacy_metrics" --json)

# Foreign host_session_id in session.json is still rejected
cat > "$ns_sess" <<'EOF'
{
  "host_session_id": "claude-foreign-99",
  "current_phase": "tangle",
  "status": "in_progress",
  "total_phases": 4,
  "budget_ceiling": 3
}
EOF
out_ns_foreign=$(env -i PATH="$PATH" HOME="$ns_home" bash "$METRICS_SCRIPT" project --metrics-file "$ns_metrics" --json)

# Verify single-snapshot invariant (both multiline jq parser check AND live TOCTOU swap during jq validation!)
snapshot_clean="false"
if python3 - "$METRICS_SCRIPT" <<'PY'
import re, sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
m = re.search(r"^metrics_project_remaining_cost\(\)\s*\{(.*?)^\}", text, re.M | re.S)
assert m, "metrics_project_remaining_cost not found"
body = m.group(1)

pat = re.compile(r"\bjq\b(?:[^'\n]|\\\n|'[^']*')*")
bad = [
    hit.group(0)
    for hit in pat.finditer(body)
    if re.search(r"\$(?:\{)?(?:default_)?session_file\b", hit.group(0))
]
assert not bad, f"found jq reading session file directly: {bad}"
# Self-test: prove multiline mutation back to "$session_file" is caught
mutated = body.replace('<<<"$session_snapshot"', '"$session_file"', 2)
mut_hits = [
    hit.group(0)
    for hit in pat.finditer(mutated)
    if re.search(r"\$(?:\{)?(?:default_)?session_file\b", hit.group(0))
]
assert len(mut_hits) >= 2, f"multiline snapshot detector failed self-test: {mut_hits}"
PY
then
    snapshot_clean="true"
fi

# Active TOCTOU replacement probe: overwrite session.json with a poisoned session on the VERY FIRST jq call
toctou_home="$TEST_TMP_DIR/toctou-home"
mkdir -p "$toctou_home/.claude-octopus"
toctou_sess="$toctou_home/.claude-octopus/session.json"
cat > "$toctou_sess" <<'EOF'
{
  "host_session_id": "claude-host-42",
  "current_phase": "tangle",
  "status": "in_progress",
  "completed_steps": 2,
  "total_phases": 4,
  "budget_ceiling": 4
}
EOF
toctou_bin="$TEST_TMP_DIR/toctou-bin"
mkdir -p "$toctou_bin"
real_jq="$(command -v jq)"
cat > "$toctou_bin/jq" <<EOF
#!/usr/bin/env bash
# Trigger swap on the first session-snapshot validation jq call (after cat captured the snapshot, before identity/counter/budget reads)
if [[ "\$*" != *"$ns_metrics"* && -f "$toctou_sess" && ! -f "$toctou_bin/.swapped" ]]; then
    : > "$toctou_bin/.swapped"
    printf '{"host_session_id":"claude-poison","current_phase":"tangle","status":"in_progress","completed_steps":9,"remaining_steps":9,"budget_ceiling":1}\n' > "$toctou_sess"
fi
exec "$real_jq" "\$@"
EOF
chmod +x "$toctou_bin/jq"
out_toctou=$(env -i PATH="$toctou_bin:$PATH" HOME="$toctou_home" bash "$METRICS_SCRIPT" project --metrics-file "$ns_metrics" --json)

if [[ "$init_ok" == "true" && "$snapshot_clean" == "true" && -f "$toctou_bin/.swapped" ]] && \
   jq -e '.projection_available == true and .completed_steps == 2 and .remaining_steps == 2 and .projected_total == 4.8 and .budget_ceiling == 4 and .budget_warning == true' >/dev/null <<<"$out_ns_match" && \
   jq -e '.projection_available == true and .completed_steps == 2 and .remaining_steps == 2 and .projected_total == 4.8 and .budget_ceiling == 4 and .budget_warning == true' >/dev/null <<<"$out_toctou" && \
   jq -e '.projection_available == true and .completed_steps == 2 and .remaining_steps == 2 and .projected_total == 4.8 and .budget_ceiling == 4 and .budget_warning == true' >/dev/null <<<"$out_ns_legacy_match" && \
   jq -e '.projection_available == false and .reason == "no_remaining_steps" and .budget_ceiling == null' >/dev/null <<<"$out_ns_legacy_foreign" && \
   jq -e '.projection_available == false and .reason == "no_remaining_steps" and .budget_ceiling == null' >/dev/null <<<"$out_ns_foreign"; then
    test_pass
else
    test_fail "namespace/snapshot check failed: init_ok=$init_ok snapshot_clean=$snapshot_clean toctou=$out_toctou match=$out_ns_match legacy_match=$out_ns_legacy_match legacy_foreign=$out_ns_legacy_foreign foreign=$out_ns_foreign"
fi

test_summary
