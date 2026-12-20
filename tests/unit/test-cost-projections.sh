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

# Ensure ambient budget env vars from outer shells cannot leak into unit tests
unset OCTOPUS_BUDGET_CEILING OCTO_BUDGET_CEILING OCTOPUS_MAX_COST_USD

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

test_case "zero remaining steps with >= 2 completed projects \$0.00 remaining"
out=$(OCTOPUS_BUDGET_CEILING="" OCTO_BUDGET_CEILING="" bash "$METRICS_SCRIPT" project \
    --completed-steps 4 --remaining-steps 0 --spent 4.00 --json)
if jq -e '
    .projection_available == true and
    .avg_cost_per_step == 1 and
    .projected_remaining == 0 and
    .projected_total == 4 and
    .hud_text == "Spent: $4.00 | Est. remaining: $0.00"
' >/dev/null <<<"$out"; then
    test_pass
else
    test_fail "unexpected JSON for 0 remaining steps: $out"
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
       assert_equals "0" "$bc_calls" "bc mock must never be called"; then
        test_pass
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
    cat > "$parity_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "status": "in_progress",
  "host_session_id": "parity-1",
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

    sid="parity-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
    hud_in=$(printf '{"session_id":"%s","model":{"id":"claude-opus-4-6","display_name":"Opus 4.6"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40},"version":"2.1.79"}' "$sid")
    sl_in=$(printf '{"session_id":"%s","model":{"display_name":"Opus"},"context_window":{"used_percentage":20},"cost":{"total_cost_usd":2.40}}' "$sid")

    # (a) Scientific notation 4e0 across all 4 consumers
    cli_4e0=$(OCTOPUS_BUDGET_CEILING="4e0" bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
    hud_4e0=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_4e0=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_4e0=$(env -i PATH="$PATH" HOME="$parity_home" OCTOPUS_BUDGET_CEILING="4e0" \
        node "$BAND_STATE_MJS" --json --state-dir "$parity_home/.claude-octopus" --session-id "parity-1")

    # (b) OCTOPUS_MAX_COST_USD=4 across all 4 consumers
    cli_max=$(OCTOPUS_MAX_COST_USD="4" bash "$METRICS_SCRIPT" project --completed-steps 2 --remaining-steps 3 --spent 2.40 --json)
    hud_max=$(env -i PATH="$TEST_TMP_DIR/stub-bin:$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        node "$HUD_MJS" <<<"$hud_in" 2>/dev/null | strip_hud_ansi)
    sl_max=$(env -i PATH="$TEST_TMP_DIR/no-node-bin:$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        bash "$STATUSLINE_SH" <<<"$sl_in" | strip_hud_ansi)
    bs_max=$(env -i PATH="$PATH" HOME="$parity_home" OCTOPUS_MAX_COST_USD="4" \
        node "$BAND_STATE_MJS" --json --state-dir "$parity_home/.claude-octopus" --session-id "parity-1")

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
    cat > "$rej_home/.claude-octopus/session.json" <<'EOF'
{
  "current_phase": "tangle",
  "status": "in_progress",
  "host_session_id": "rej-1",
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

    sid="rej-$$-$RANDOM"
    BRIDGE_FILES+=("/tmp/octopus-ctx-${sid}.json")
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
        node "$BAND_STATE_MJS" --json --state-dir "$rej_home/.claude-octopus" --session-id "rej-1")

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

test_summary
