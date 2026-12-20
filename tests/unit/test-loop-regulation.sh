#!/usr/bin/env bash
# tests/unit/test-loop-regulation.sh
# Unit tests for scripts/lib/loop-regulation.sh, config/loop-config.conf.example,
# and loop self-regulation skill wiring.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

LIB_PATH="$PROJECT_ROOT/scripts/lib/loop-regulation.sh"
EXAMPLE_CONF="$PROJECT_ROOT/config/loop-config.conf.example"

test_suite "Loop Self-Regulation (scripts/lib/loop-regulation.sh)"

# Isolate HOME and config path so tests never touch user ~/.claude-octopus
ISOLATED_HOME="$TEST_TMP_DIR/home"
mkdir -p "$ISOLATED_HOME"
export HOME="$ISOLATED_HOME"
unset OCTOPUS_LOOP_CONFIG

# -----------------------------------------------------------------------------
# 1. Bash 3.2 compliance, source guard, shellcheck, and clean attribution
# -----------------------------------------------------------------------------

test_case "loop-regulation.sh passes bash -n syntax check"
if bash -n "$LIB_PATH"; then
    test_pass
else
    test_fail "bash -n failed on $LIB_PATH"
fi

test_case "loop-regulation.sh avoids Bash 4+ constructs (declare -A, mapfile, readarray)"
if grep -Ev '^[[:space:]]*#' "$LIB_PATH" | grep -En '(declare[[:space:]]+-[a-zA-Z]*[An]|local[[:space:]]+-[a-zA-Z]*n|mapfile\b|readarray\b|\|\&|\$\{[a-zA-Z0-9_]+(,,|\^\^)\})' >/dev/null 2>&1; then
    test_fail "Found Bash 4+ construct in $LIB_PATH"
else
    test_pass
fi

test_case "loop-regulation.sh has zero shellcheck -S warning findings"
if ! command -v shellcheck >/dev/null 2>&1; then
    test_skip "shellcheck not installed"
else
    sc_out=""
    if sc_out="$(shellcheck -S warning "$LIB_PATH" 2>&1)"; then
        test_pass
    else
        test_fail "shellcheck reported warnings:\n$sc_out"
    fi
fi

test_case "loop-regulation.sh is source-guarded and safe under set -euo pipefail"
if (
    set -euo pipefail
    # shellcheck source=/dev/null
    source "$LIB_PATH"
    # shellcheck source=/dev/null
    source "$LIB_PATH"
    [[ "${_OCTO_LOOP_REGULATION_LOADED:-}" == "true" ]]
); then
    test_pass
else
    test_fail "Double-sourcing $LIB_PATH failed under set -euo pipefail"
fi

test_case "deliverables contain zero third-party attribution references"
if grep -Eqi '(gstack|gsd-2|garrytan|temm1e)' \
    "$LIB_PATH" \
    "$EXAMPLE_CONF" \
    "$PROJECT_ROOT/skills/skill-iterative-loop/SKILL.md" \
    "$PROJECT_ROOT/skills/flow-develop/SKILL.md" \
    "$PROJECT_ROOT/skills/skill-debug/SKILL.md"; then
    test_fail "Found prohibited third-party reference in loop self-regulation deliverables"
else
    test_pass
fi

# Source library for functional tests
# shellcheck source=/dev/null
source "$LIB_PATH"

# -----------------------------------------------------------------------------
# 2. Safe config parsing & defaults
# -----------------------------------------------------------------------------

test_case "missing config file falls back cleanly to defaults"
(
    unset OCTOPUS_LOOP_CONFIG
    octo_loop_reg_load_config "$TEST_TMP_DIR/does-not-exist.conf"
    [[ "$OCTO_LOOP_WINDOW_SIZE" -eq 10 ]] &&
    [[ "$OCTO_LOOP_HARD_CAP" -eq 50 ]] &&
    [[ "$OCTO_LOOP_WTF_THRESHOLD" -eq 20 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_REVERT" -eq 15 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_UNRELATED_FILE" -eq 20 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_WIDE_FIX" -eq 5 ]] &&
    [[ "$OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD" -eq 3 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_OVER_FIX_CAP" -eq 1 ]] &&
    [[ "$OCTO_LOOP_FIX_CAP_THRESHOLD" -eq 15 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY" -eq 10 ]]
) && test_pass || test_fail "Defaults mismatch when config file is absent"

test_case "config/loop-config.conf.example exists and loads default values"
if [[ -f "$EXAMPLE_CONF" ]] && (
    octo_loop_reg_load_config "$EXAMPLE_CONF"
    [[ "$OCTO_LOOP_WINDOW_SIZE" -eq 10 ]] &&
    [[ "$OCTO_LOOP_HARD_CAP" -eq 50 ]] &&
    [[ "$OCTO_LOOP_WTF_THRESHOLD" -eq 20 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_REVERT" -eq 15 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_UNRELATED_FILE" -eq 20 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_WIDE_FIX" -eq 5 ]] &&
    [[ "$OCTO_LOOP_WIDE_FIX_FILE_THRESHOLD" -eq 3 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_OVER_FIX_CAP" -eq 1 ]] &&
    [[ "$OCTO_LOOP_FIX_CAP_THRESHOLD" -eq 15 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY" -eq 10 ]]
); then
    test_pass
else
    test_fail "config/loop-config.conf.example missing or did not match defaults"
fi

test_case "safe config parser ignores shell injection payloads and invalid values"
pwned_marker="$TEST_TMP_DIR/pwned-should-not-exist"
malicious_conf="$TEST_TMP_DIR/malicious.conf"
cat > "$malicious_conf" <<EOF
# Injection attempts
WEIGHT_REVERT=\$(touch "$pwned_marker")
WEIGHT_UNRELATED_FILE=\`touch "$pwned_marker"\`
WTF_THRESHOLD=20; touch "$pwned_marker"
\$(touch "$pwned_marker")=99
HARD_CAP=-5
WINDOW_SIZE=0
WEIGHT_WIDE_FIX=abc
UNKNOWN_KEY=123
# One valid numeric override alongside payloads
WEIGHT_ALL_LOW_SEVERITY=12 # inline comment
EOF
(
    octo_loop_reg_load_config "$malicious_conf"
    [[ ! -e "$pwned_marker" ]] &&
    [[ "$OCTO_LOOP_WEIGHT_REVERT" -eq 15 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_UNRELATED_FILE" -eq 20 ]] &&
    [[ "$OCTO_LOOP_WTF_THRESHOLD" -eq 20 ]] &&
    [[ "$OCTO_LOOP_HARD_CAP" -eq 50 ]] &&
    [[ "$OCTO_LOOP_WINDOW_SIZE" -eq 10 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_WIDE_FIX" -eq 5 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_ALL_LOW_SEVERITY" -eq 12 ]]
) && test_pass || test_fail "Unsafe config parsing or bad fallback behavior"

test_case "custom loop-config.conf overrides weights and limits via OCTOPUS_LOOP_CONFIG"
custom_conf="$TEST_TMP_DIR/custom.conf"
cat > "$custom_conf" <<'EOF'
WINDOW_SIZE=6
HARD_CAP=25
WTF_THRESHOLD=30
WEIGHT_REVERT=25
WEIGHT_UNRELATED_FILE=35
WEIGHT_WIDE_FIX=8
WIDE_FIX_FILE_THRESHOLD=2
WEIGHT_OVER_FIX_CAP=2
FIX_CAP_THRESHOLD=10
WEIGHT_ALL_LOW_SEVERITY=7
EOF
(
    export OCTOPUS_LOOP_CONFIG="$custom_conf"
    octo_loop_reg_load_config
    score_out="$(octo_loop_reg_score 1 1 3 12 1)"
    # 25 + 35 + 8 (3 > 2) + 4 ((12-10)*2) + 7 = 79
    [[ "$OCTO_LOOP_WINDOW_SIZE" -eq 6 ]] &&
    [[ "$OCTO_LOOP_HARD_CAP" -eq 25 ]] &&
    [[ "$OCTO_LOOP_WTF_THRESHOLD" -eq 30 ]] &&
    [[ "$score_out" == "score=79% (reverts:+25, unrelated_files:+35, wide_fix:+8, over_fix_cap:+4, all_low_severity:+7)" ]]
) && test_pass || test_fail "Custom config override math did not match expected score=79%"

# -----------------------------------------------------------------------------
# 3. WTF-likelihood scoring math (defaults)
# -----------------------------------------------------------------------------

test_case "WTF scoring math: zero baseline returns score=0% (none)"
out="$(octo_loop_reg_score 0 0 0 0 0)"
if assert_equals "score=0% (none)" "$out" "Baseline zero score mismatch"; then
    test_pass
fi

test_case "WTF scoring math: revert (+15), unrelated (+20), wide fix (>3 -> +5), over cap (>15 -> +1/ea), all-low (+10)"
ok=true
[[ "$(octo_loop_reg_score 1 0 0 0 0)" == "score=15% (reverts:+15)" ]] || ok=false
[[ "$(octo_loop_reg_score 2 0 0 0 0)" == "score=30% (reverts:+30)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 1 0 0 0)" == "score=20% (unrelated_files:+20)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 0 3 0 0)" == "score=0% (none)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 0 4 0 0)" == "score=5% (wide_fix:+5)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 0 0 15 0)" == "score=0% (none)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 0 0 18 0)" == "score=3% (over_fix_cap:+3)" ]] || ok=false
[[ "$(octo_loop_reg_score 0 0 0 0 1)" == "score=10% (all_low_severity:+10)" ]] || ok=false
[[ "$(octo_loop_reg_score 1 1 0 0 0)" == "score=35% (reverts:+15, unrelated_files:+20)" ]] || ok=false
[[ "$(octo_loop_reg_score 1 1 4 17 1)" == "score=52% (reverts:+15, unrelated_files:+20, wide_fix:+5, over_fix_cap:+2, all_low_severity:+10)" ]] || ok=false
if [[ "$ok" == "true" ]]; then
    test_pass
else
    test_fail "One or more WTF scoring assertions failed"
fi

# -----------------------------------------------------------------------------
# 4. Deterministic fingerprint normalization & sliding window retention
# -----------------------------------------------------------------------------

test_case "fingerprint normalizes whitespace, order of files_csv, and separators deterministically"
fp1="$(octo_loop_reg_fingerprint "b.sh, a.sh" "  TypeError:   boom  " " 42 ")"
fp2="$(octo_loop_reg_fingerprint "a.sh,b.sh,a.sh" "TypeError: boom" "42")"
fp3="$(octo_loop_reg_fingerprint "a.sh,b.sh" "TypeError: different" "42")"
if [[ "$fp1" == "$fp2" && "$fp1" != "$fp3" && "$fp1" == "a.sh,b.sh|TypeError: boom|42" ]]; then
    test_pass
else
    test_fail "Fingerprint normalization failed: fp1='$fp1' fp2='$fp2' fp3='$fp3'"
fi

test_case "sliding window retains only last WINDOW_SIZE entries"
win_state="$TEST_TMP_DIR/window.state"
win_conf="$TEST_TMP_DIR/window.conf"
printf 'WINDOW_SIZE=4\n' > "$win_conf"
(
    export OCTOPUS_LOOP_CONFIG="$win_conf"
    octo_loop_reg_init "$win_state"
    for i in 1 2 3 4 5 6; do
        octo_loop_reg_record "$win_state" "$i" "f${i}.sh" "err${i}" "$i" >/dev/null
    done
    entry_count="$(awk -F '\t' '$1 == "ENTRY" { c++ } END { print c + 0 }' "$win_state")"
    first_iter="$(awk -F '\t' '$1 == "ENTRY" { print $2; exit }' "$win_state")"
    last_iter="$(awk -F '\t' '$1 == "ENTRY" { last = $2 } END { print last }' "$win_state")"
    [[ "$entry_count" -eq 4 && "$first_iter" -eq 3 && "$last_iter" -eq 6 ]]
) && test_pass || test_fail "Sliding window did not trim to last 4 entries"

# -----------------------------------------------------------------------------
# 5. Pattern detection: repeated single state, A->B->A->B, A->B->C->A->B->C
# -----------------------------------------------------------------------------

test_case "detects repeated single state (2 consecutive identical states)"
s_rep="$TEST_TMP_DIR/repeat-consec.state"
octo_loop_reg_init "$s_rep"
octo_loop_reg_record "$s_rep" 1 "app.sh" "AssertionError" "10" >/dev/null
rec2="$(octo_loop_reg_record "$s_rep" 2 "app.sh" "AssertionError" "10")"
if assert_contains "$rec2" "pattern=repeated_single_state" "Consecutive repeat not detected"; then
    test_pass
fi

test_case "detects repeated single state (>=3 non-consecutive occurrences in window)"
s_rep3="$TEST_TMP_DIR/repeat-3x.state"
octo_loop_reg_init "$s_rep3"
octo_loop_reg_record "$s_rep3" 1 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_rep3" 2 "x.sh" "E_X" "2" >/dev/null
octo_loop_reg_record "$s_rep3" 3 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_rep3" 4 "y.sh" "E_Y" "3" >/dev/null
rec5="$(octo_loop_reg_record "$s_rep3" 5 "a.sh" "E_A" "1")"
if assert_contains "$rec5" "pattern=repeated_single_state" "3x in-window repeat not detected"; then
    test_pass
fi

test_case "detects period-2 oscillation cycle (A->B->A->B)"
s_osc2="$TEST_TMP_DIR/osc2.state"
octo_loop_reg_init "$s_osc2"
octo_loop_reg_record "$s_osc2" 1 "init.sh" "E0" "0" >/dev/null
octo_loop_reg_record "$s_osc2" 2 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_osc2" 3 "b.sh" "E_B" "2" >/dev/null
octo_loop_reg_record "$s_osc2" 4 "a.sh" "E_A" "1" >/dev/null
rec_osc2="$(octo_loop_reg_record "$s_osc2" 5 "b.sh" "E_B" "2")"
if assert_contains "$rec_osc2" "pattern=oscillation_cycle_period_2" "A->B->A->B cycle not detected"; then
    test_pass
fi

test_case "detects period-3 oscillation cycle (A->B->C->A->B->C)"
s_osc3="$TEST_TMP_DIR/osc3.state"
octo_loop_reg_init "$s_osc3"
octo_loop_reg_record "$s_osc3" 1 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_osc3" 2 "b.sh" "E_B" "2" >/dev/null
octo_loop_reg_record "$s_osc3" 3 "c.sh" "E_C" "3" >/dev/null
octo_loop_reg_record "$s_osc3" 4 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_osc3" 5 "b.sh" "E_B" "2" >/dev/null
rec_osc3="$(octo_loop_reg_record "$s_osc3" 6 "c.sh" "E_C" "3")"
if assert_contains "$rec_osc3" "pattern=oscillation_cycle_period_3" "A->B->C->A->B->C cycle not detected"; then
    test_pass
fi

# -----------------------------------------------------------------------------
# 6. 2-strike decision engine, visible output, hard cap 50, and --json mode
# -----------------------------------------------------------------------------

test_case "evaluate returns continue with visible score and reasoning when healthy"
s_ok="$TEST_TMP_DIR/healthy.state"
octo_loop_reg_init "$s_ok"
octo_loop_reg_record "$s_ok" 1 "a.sh" "E1" "1" 1 0 1 0 >/dev/null
eval_ok="$(octo_loop_reg_evaluate "$s_ok")"
if [[ "$eval_ok" == *"decision=continue"* ]] &&
   [[ "$eval_ok" == *"score_line=score=15% (reverts:+15)"* ]] &&
   [[ "$eval_ok" == *"strikes=0/2"* ]] &&
   [[ "$eval_ok" == *"guidance="* ]]; then
    test_pass
else
    test_fail "Unexpected healthy evaluation output:\n$eval_ok"
fi

test_case "2-strike engine: 1st trigger -> diagnostic_retry, 2nd trigger -> halt with diagnostic report"
s_2s="$TEST_TMP_DIR/two-strike.state"
octo_loop_reg_init "$s_2s"
# Strike 1 triggered by WTF score 35% > 20%
octo_loop_reg_record "$s_2s" 1 "a.sh" "E1" "1" 1 1 2 0 >/dev/null
strike1="$(octo_loop_reg_evaluate "$s_2s")"
# Strike 2 triggered by oscillation or continued high score
octo_loop_reg_record "$s_2s" 2 "b.sh" "E2" "2" 1 1 3 0 >/dev/null
strike2="$(octo_loop_reg_evaluate "$s_2s")"
if [[ "$strike1" == *"decision=diagnostic_retry"* ]] &&
   [[ "$strike1" == *"strikes=1/2"* ]] &&
   [[ "$strike1" == *"score=35% (reverts:+15, unrelated_files:+20)"* ]] &&
   [[ "$strike2" == *"decision=halt"* ]] &&
   [[ "$strike2" == *"strikes=2/2"* ]] &&
   [[ "$strike2" == *"iteration=2/50"* ]] &&
   [[ "$strike2" == *"recent_window="* ]] &&
   [[ "$strike2" == *"score=35% (reverts:+15, unrelated_files:+20)"* ]]; then
    test_pass
else
    test_fail "2-strike progression failed.\nStrike 1:\n$strike1\nStrike 2:\n$strike2"
fi

test_case "hard cap 50 triggers immediate halt (reason=hard_cap) even with 0% score and 0 strikes"
s_cap="$TEST_TMP_DIR/hard-cap.state"
octo_loop_reg_init "$s_cap"
octo_loop_reg_record "$s_cap" 50 "final.sh" "clean" "100" 0 0 1 0 >/dev/null
eval_cap="$(octo_loop_reg_evaluate "$s_cap")"
if [[ "$eval_cap" == *"decision=halt"* ]] &&
   [[ "$eval_cap" == *"reason=hard_cap"* ]] &&
   [[ "$eval_cap" == *"iteration=50/50"* ]]; then
    test_pass
else
    test_fail "Hard cap did not trigger immediate halt:\n$eval_cap"
fi

test_case "evaluate --json emits valid escaped JSON with quotes and backslashes"
s_json="$TEST_TMP_DIR/json.state"
octo_loop_reg_init "$s_json"
octo_loop_reg_record "$s_json" 1 "src/a.sh" 'Error "bad" at C:\path\file.ts' "7" 1 1 1 0 >/dev/null
json_out="$(octo_loop_reg_evaluate "$s_json" --json)"
if command -v node >/dev/null 2>&1; then
    if node -e '
        const data = JSON.parse(process.argv[1]);
        if (data.decision !== "diagnostic_retry") process.exit(1);
        if (data.strikes !== 1) process.exit(2);
        if (data.wtf_score !== 35) process.exit(3);
        if (data.hard_cap !== 50) process.exit(4);
        if (!Array.isArray(data.recent_window) || data.recent_window.length !== 1) process.exit(5);
        if (!data.recent_window[0].includes("C:\\path\\file.ts")) process.exit(6);
    ' "$json_out"; then
        test_pass
    else
        test_fail "Invalid or mismatched JSON output:\n$json_out"
    fi
else
    if [[ "$json_out" == *'"decision":"diagnostic_retry"'* && "$json_out" == *'"wtf_score":35'* ]]; then
        test_pass
    else
        test_fail "JSON output missing expected fields:\n$json_out"
    fi
fi

# -----------------------------------------------------------------------------
# 7. Skill wiring & line budget checks
# -----------------------------------------------------------------------------

test_case "skills wire loop-regulation.sh and loop-config.conf without exceeding flow-develop 500-line budget"
dev_lines="$(wc -l < "$PROJECT_ROOT/skills/flow-develop/SKILL.md" | tr -d ' ')"
if grep -q 'scripts/lib/loop-regulation.sh' "$PROJECT_ROOT/skills/skill-iterative-loop/SKILL.md" &&
   grep -q 'loop-config.conf' "$PROJECT_ROOT/skills/skill-iterative-loop/SKILL.md" &&
   grep -q 'scripts/lib/loop-regulation.sh' "$PROJECT_ROOT/skills/flow-develop/SKILL.md" &&
   grep -q 'loop-config.conf' "$PROJECT_ROOT/skills/flow-develop/SKILL.md" &&
   grep -q 'scripts/lib/loop-regulation.sh' "$PROJECT_ROOT/skills/skill-debug/SKILL.md" &&
   grep -q 'loop-config.conf' "$PROJECT_ROOT/skills/skill-debug/SKILL.md" &&
   [[ "$dev_lines" -le 500 ]]; then
    test_pass
else
    test_fail "Skill wiring missing or flow-develop exceeded 500 lines ($dev_lines)"
fi

test_summary
