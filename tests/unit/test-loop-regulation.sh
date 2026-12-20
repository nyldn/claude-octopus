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
# 1. Bash 3.2 compliance, source guard, shellcheck, and atomic temp safety
# -----------------------------------------------------------------------------

test_case "loop-regulation.sh has executable bit (-x)"
if [[ -x "$LIB_PATH" ]]; then
    test_pass
else
    test_fail "Expected $LIB_PATH to have executable permission (+x)"
fi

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

test_case "loop-regulation.sh uses atomic mktemp instead of predictable .tmp.\$\$ paths"
if grep -q 'mktemp ' "$LIB_PATH" && ! grep -q '\.tmp\.\$\$' "$LIB_PATH"; then
    test_pass
else
    test_fail "Expected mktemp atomic writes and zero .tmp.\$\$ references in $LIB_PATH"
fi

# Source library for functional tests
# shellcheck source=/dev/null
source "$LIB_PATH"

# -----------------------------------------------------------------------------
# 2. Safe config parsing, bounds, & defaults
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

test_case "large config values bound to <= 10000 (HARD_CAP <= 50) and large computed scores saturate without zero-reset"
big_conf="$TEST_TMP_DIR/big.conf"
cat > "$big_conf" <<'EOF'
WINDOW_SIZE=50000
HARD_CAP=999999999999
WTF_THRESHOLD=5000
WEIGHT_REVERT=999999
WEIGHT_UNRELATED_FILE=1000000000
EOF
s_big="$TEST_TMP_DIR/big-score.state"
(
    export OCTOPUS_LOOP_CONFIG="$big_conf"
    octo_loop_reg_load_config
    [[ "$OCTO_LOOP_WINDOW_SIZE" -eq 10000 ]] &&
    [[ "$OCTO_LOOP_HARD_CAP" -eq 50 ]] &&
    [[ "$OCTO_LOOP_WTF_THRESHOLD" -eq 5000 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_REVERT" -eq 10000 ]] &&
    [[ "$OCTO_LOOP_WEIGHT_UNRELATED_FILE" -eq 10000 ]] &&
    # Exact 1000000000 computed score (100000 * 10000) is preserved, never reset to 0
    score_exact="$(octo_loop_reg_score 100000 0 0 0 0)" &&
    [[ "$score_exact" == "score=1000000000% (reverts:+1000000000)" ]] &&
    # Overflowing product saturates to 1000000000 instead of wrapping or resetting to 0
    score_sat="$(octo_loop_reg_score 999999999999 999999999999 0 0 0)" &&
    [[ "$score_sat" == "score=1000000000% (reverts:+1000000000, unrelated_files:+1000000000)" ]] &&
    # Evaluate preserves 1000000000 score and triggers diagnostic_retry (NOT continue)
    octo_loop_reg_init "$s_big" &&
    octo_loop_reg_record "$s_big" 1 "a.sh" "E1" "1" 100000 0 0 0 >/dev/null &&
    eval_big="$(octo_loop_reg_evaluate "$s_big")" &&
    [[ "$eval_big" == *"decision=diagnostic_retry"* ]] &&
    [[ "$eval_big" == *"wtf_score=1000000000% (threshold=5000%)"* ]]
) && test_pass || test_fail "Large config bounding or score saturation failed"

test_case "HARD_CAP=100 in config clamps to 50 and halts at iteration 50 while HARD_CAP=20 lowers cap to 20"
cap_high_conf="$TEST_TMP_DIR/hard-cap-100.conf"
cap_low_conf="$TEST_TMP_DIR/hard-cap-20.conf"
printf 'HARD_CAP=100\n' > "$cap_high_conf"
printf 'HARD_CAP=20\n' > "$cap_low_conf"
s_cap_high="$TEST_TMP_DIR/hard-cap-100.state"
s_cap_low="$TEST_TMP_DIR/hard-cap-20.state"
(
    export OCTOPUS_LOOP_CONFIG="$cap_high_conf"
    octo_loop_reg_load_config
    [[ "$OCTO_LOOP_HARD_CAP" -eq 50 ]] &&
    octo_loop_reg_init "$s_cap_high" &&
    octo_loop_reg_record "$s_cap_high" 49 "f49.sh" "E49" "49" 0 0 1 0 >/dev/null &&
    ev49="$(octo_loop_reg_evaluate "$s_cap_high")" &&
    [[ "$ev49" == *"decision=continue"* ]] &&
    [[ "$ev49" == *"iteration=49/50"* ]] &&
    octo_loop_reg_record "$s_cap_high" 50 "f50.sh" "E50" "50" 0 0 1 0 >/dev/null &&
    ev50="$(octo_loop_reg_evaluate "$s_cap_high")" &&
    [[ "$ev50" == *"decision=halt"* ]] &&
    [[ "$ev50" == *"reason=hard_cap"* ]] &&
    [[ "$ev50" == *"iteration=50/50"* ]]
) && (
    export OCTOPUS_LOOP_CONFIG="$cap_low_conf"
    octo_loop_reg_load_config
    [[ "$OCTO_LOOP_HARD_CAP" -eq 20 ]] &&
    octo_loop_reg_init "$s_cap_low" &&
    octo_loop_reg_record "$s_cap_low" 19 "f19.sh" "E19" "19" 0 0 1 0 >/dev/null &&
    ev19="$(octo_loop_reg_evaluate "$s_cap_low")" &&
    [[ "$ev19" == *"decision=continue"* ]] &&
    [[ "$ev19" == *"iteration=19/20"* ]] &&
    octo_loop_reg_record "$s_cap_low" 20 "f20.sh" "E20" "20" 0 0 1 0 >/dev/null &&
    ev20="$(octo_loop_reg_evaluate "$s_cap_low")" &&
    [[ "$ev20" == *"decision=halt"* ]] &&
    [[ "$ev20" == *"reason=hard_cap"* ]] &&
    [[ "$ev20" == *"iteration=20/20"* ]]
) && test_pass || test_fail "HARD_CAP ceiling clamping (>50 -> 50) or lowering (20) failed"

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

test_case "fingerprint escapes % before | so x|y and x%7Cy never collide"
fp_pipe="$(octo_loop_reg_fingerprint "a.sh" "x|y" "1")"
fp_pct="$(octo_loop_reg_fingerprint "a.sh" "x%7Cy" "1")"
s_esc="$TEST_TMP_DIR/escape-pipe.state"
octo_loop_reg_init "$s_esc"
rec_e1="$(octo_loop_reg_record "$s_esc" 1 "a.sh" "x|y" "1")"
ev_e1="$(octo_loop_reg_evaluate "$s_esc")"
rec_e2="$(octo_loop_reg_record "$s_esc" 2 "a.sh" "x%7Cy" "1")"
ev_e2="$(octo_loop_reg_evaluate "$s_esc")"
rec_e3="$(octo_loop_reg_record "$s_esc" 3 "a.sh" "x|y" "1")"
ev_e3="$(octo_loop_reg_evaluate "$s_esc")"
if [[ "$fp_pipe" == "a.sh|x%7Cy|1" ]] &&
   [[ "$fp_pct" == "a.sh|x%257Cy|1" ]] &&
   [[ "$fp_pipe" != "$fp_pct" ]] &&
   [[ "$rec_e1" == *"pattern=none"* && "$ev_e1" == *"decision=continue"* ]] &&
   [[ "$rec_e2" == *"pattern=none"* && "$ev_e2" == *"decision=continue"* ]] &&
   [[ "$rec_e3" == *"pattern=none"* && "$ev_e3" == *"decision=continue"* ]]; then
    test_pass
else
    test_fail "Fingerprint escaping collision check failed: fp_pipe='$fp_pipe' fp_pct='$fp_pct' ev_e2='$ev_e2' ev_e3='$ev_e3'"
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
# 5. Pattern detection & recovery-safe semantics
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

test_case "recovered loop A X A Y A B C D E does NOT halt on fresh states B..E and resets strikes"
s_rec="$TEST_TMP_DIR/recovery.state"
octo_loop_reg_init "$s_rec"
octo_loop_reg_record "$s_rec" 1 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_rec" 2 "x.sh" "E_X" "2" >/dev/null
octo_loop_reg_record "$s_rec" 3 "a.sh" "E_A" "1" >/dev/null
octo_loop_reg_record "$s_rec" 4 "y.sh" "E_Y" "3" >/dev/null
octo_loop_reg_record "$s_rec" 5 "a.sh" "E_A" "1" >/dev/null
eval_a3="$(octo_loop_reg_evaluate "$s_rec")"

rec_ok=true
[[ "$eval_a3" == *"decision=diagnostic_retry"* ]] || rec_ok=false
[[ "$eval_a3" == *"strikes=1/2"* ]] || rec_ok=false

# Fresh states B, C, D, E must all evaluate cleanly (decision=continue, strikes=0/2)
iter_num=6
for label in B C D E; do
    rec_step="$(octo_loop_reg_record "$s_rec" "$iter_num" "${label}.sh" "E_${label}" "$iter_num")"
    eval_step="$(octo_loop_reg_evaluate "$s_rec")"
    [[ "$rec_step" == *"pattern=none"* ]] || rec_ok=false
    [[ "$eval_step" == *"decision=continue"* ]] || rec_ok=false
    [[ "$eval_step" == *"strikes=0/2"* ]] || rec_ok=false
    iter_num=$((iter_num + 1))
done

# Much later, an unrelated repeat gets a fresh Strike 1 (diagnostic_retry), not immediate halt
octo_loop_reg_record "$s_rec" 10 "f.sh" "E_F" "10" >/dev/null
octo_loop_reg_record "$s_rec" 11 "f.sh" "E_F" "10" >/dev/null
eval_later="$(octo_loop_reg_evaluate "$s_rec")"
[[ "$eval_later" == *"decision=diagnostic_retry"* ]] || rec_ok=false
[[ "$eval_later" == *"strikes=1/2"* ]] || rec_ok=false

if [[ "$rec_ok" == "true" ]]; then
    test_pass
else
    test_fail "Recovery / strike-reset failed. eval_a3='$eval_a3' eval_later='$eval_later'"
fi

# -----------------------------------------------------------------------------
# 6. Cumulative scoring, idempotent evaluate, 2-strike cap, & record-count hard cap
# -----------------------------------------------------------------------------

test_case "cumulative reverts across 2 iterations score 30% (15%+15%) and trigger diagnostic_retry"
s_cum="$TEST_TMP_DIR/cumulative.state"
cum_conf="$TEST_TMP_DIR/cumulative-small-win.conf"
printf 'WINDOW_SIZE=2\n' > "$cum_conf"
(
    export OCTOPUS_LOOP_CONFIG="$cum_conf"
    octo_loop_reg_init "$s_cum"
    # Iter 1: 1 revert (15%) -> continue
    octo_loop_reg_record "$s_cum" 1 "a.sh" "E1" "1" 1 0 1 0 >/dev/null
    e1="$(octo_loop_reg_evaluate "$s_cum")"
    # Iter 2: 1 more revert -> cumulative 2 reverts = 30% > 20% -> diagnostic_retry
    octo_loop_reg_record "$s_cum" 2 "b.sh" "E2" "2" 1 0 1 0 >/dev/null
    e2="$(octo_loop_reg_evaluate "$s_cum")"
    # Iter 3 & 4 with 0 reverts push Iter 1 & 2 out of WINDOW_SIZE=2, yet cum_reverts=2 stays 30%
    octo_loop_reg_record "$s_cum" 3 "c.sh" "E3" "3" 0 0 1 0 >/dev/null
    octo_loop_reg_record "$s_cum" 4 "d.sh" "E4" "4" 0 0 1 0 >/dev/null
    e4="$(octo_loop_reg_evaluate "$s_cum")"

    [[ "$e1" == *"decision=continue"* ]] &&
    [[ "$e1" == *"score_line=score=15% (reverts:+15)"* ]] &&
    [[ "$e2" == *"decision=diagnostic_retry"* ]] &&
    [[ "$e2" == *"strikes=1/2"* ]] &&
    [[ "$e2" == *"score_line=score=30% (reverts:+30)"* ]] &&
    [[ "$e4" == *"decision=halt"* ]] &&
    [[ "$e4" == *"strikes=2/2"* ]] &&
    [[ "$e4" == *"score_line=score=30% (reverts:+30)"* ]]
) && test_pass || test_fail "Cumulative revert scoring across iterations failed"

test_case "cumulative wide-fix flags and fix_count accumulate independently while all_low_sev reflects latest snapshot"
s_cum2="$TEST_TMP_DIR/cumulative-wide-fix.state"
octo_loop_reg_init "$s_cum2"
# Iter 1: 4 files (>3 -> wide_fix=1 -> +5%), fix_count=8, all_low_sev=1 (+10%) => 15%
octo_loop_reg_record "$s_cum2" 1 "a.sh,b.sh,c.sh,d.sh" "E1" "1" 0 0 8 1 >/dev/null
cw1="$(octo_loop_reg_evaluate "$s_cum2")"
# Iter 2: 4 files (cum_wide=2 -> +10%), +9 fixes (cum_fix=17 -> +2%), all_low_sev=0 (+0%) => 12%
octo_loop_reg_record "$s_cum2" 2 "e.sh,f.sh,g.sh,h.sh" "E2" "2" 0 0 9 0 >/dev/null
cw2="$(octo_loop_reg_evaluate "$s_cum2")"
# Iter 3: 4 files (cum_wide=3 -> +15%), +5 fixes (cum_fix=22 -> +7%), all_low_sev=1 (+10%) => 32% -> diagnostic_retry
octo_loop_reg_record "$s_cum2" 3 "i.sh,j.sh,k.sh,l.sh" "E3" "3" 0 0 5 1 >/dev/null
cw3="$(octo_loop_reg_evaluate "$s_cum2")"
if [[ "$cw1" == *"decision=continue"* ]] &&
   [[ "$cw1" == *"score_line=score=15% (wide_fix:+5, all_low_severity:+10)"* ]] &&
   [[ "$cw2" == *"decision=continue"* ]] &&
   [[ "$cw2" == *"score_line=score=12% (wide_fix:+10, over_fix_cap:+2)"* ]] &&
   [[ "$cw3" == *"decision=diagnostic_retry"* ]] &&
   [[ "$cw3" == *"score_line=score=32% (wide_fix:+15, over_fix_cap:+7, all_low_severity:+10)"* ]]; then
    test_pass
else
    test_fail "Cumulative wide_fix/fix_count/all_low_sev tracking failed.\ncw1:\n$cw1\ncw2:\n$cw2\ncw3:\n$cw3"
fi

test_case "1 revert + all_low_sev=1 (25% Strike 1) followed by distinct clean state with all_low_sev=0 drops to 15%, returns continue, and resets strikes to 0"
s_low_rec="$TEST_TMP_DIR/all-low-sev-recovery.state"
octo_loop_reg_init "$s_low_rec"
# Iter 1: 1 revert (+15%) + all_low_sev=1 (+10%) => 25% > 20% => Strike 1 diagnostic_retry
octo_loop_reg_record "$s_low_rec" 1 "a.sh" "E1" "1" 1 0 1 1 >/dev/null
lr1="$(octo_loop_reg_evaluate "$s_low_rec")"
# Iter 2: distinct clean state with all_low_sev=0 => cumulative 1 revert (15%) <= 20% => continue & strikes reset to 0
octo_loop_reg_record "$s_low_rec" 2 "b.sh" "E2" "2" 0 0 1 0 >/dev/null
lr2="$(octo_loop_reg_evaluate "$s_low_rec")"
lr2_json="$(octo_loop_reg_evaluate "$s_low_rec" --json)"
if [[ "$lr1" == *"decision=diagnostic_retry"* ]] &&
   [[ "$lr1" == *"strikes=1/2"* ]] &&
   [[ "$lr1" == *"score_line=score=25% (reverts:+15, all_low_severity:+10)"* ]] &&
   [[ "$lr2" == *"decision=continue"* ]] &&
   [[ "$lr2" == *"strikes=0/2"* ]] &&
   [[ "$lr2" == *"score_line=score=15% (reverts:+15)"* ]] &&
   [[ "$lr2_json" == *'"decision":"continue"'* ]] &&
   [[ "$lr2_json" == *'"strikes":0'* ]] &&
   [[ "$lr2_json" == *'"wtf_score":15'* ]]; then
    test_pass
else
    test_fail "all_low_sev recovery / strike reset failed.\nlr1:\n$lr1\nlr2:\n$lr2\nlr2_json:\n$lr2_json"
fi

test_case "evaluate is idempotent when called repeatedly without a new record"
s_idem="$TEST_TMP_DIR/idempotent.state"
octo_loop_reg_init "$s_idem"
octo_loop_reg_record "$s_idem" 1 "a.sh" "E1" "1" 1 1 1 0 >/dev/null
ev_first="$(octo_loop_reg_evaluate "$s_idem")"
ev_second="$(octo_loop_reg_evaluate "$s_idem")"
ev_json="$(octo_loop_reg_evaluate "$s_idem" --json)"
if [[ "$ev_first" == *"decision=diagnostic_retry"* ]] &&
   [[ "$ev_first" == *"strikes=1/2"* ]] &&
   [[ "$ev_second" == "$ev_first" ]] &&
   [[ "$ev_json" == *'"decision":"diagnostic_retry"'* ]] &&
   [[ "$ev_json" == *'"strikes":1'* ]]; then
    test_pass
else
    test_fail "Idempotent double-evaluate failed.\nFirst:\n$ev_first\nSecond:\n$ev_second\nJSON:\n$ev_json"
fi

test_case "2-strike engine halts at Strike 2/2 and never prints Strike 3/2 on subsequent evaluations"
s_2s="$TEST_TMP_DIR/two-strike.state"
octo_loop_reg_init "$s_2s"
# Strike 1: 1 revert + 1 unrelated = 35%
octo_loop_reg_record "$s_2s" 1 "a.sh" "E1" "1" 1 1 2 0 >/dev/null
strike1="$(octo_loop_reg_evaluate "$s_2s")"
# Strike 2: +1 revert +1 unrelated -> cumulative 70%
octo_loop_reg_record "$s_2s" 2 "b.sh" "E2" "2" 1 1 3 0 >/dev/null
strike2="$(octo_loop_reg_evaluate "$s_2s")"
# Subsequent record + evaluate after halt must remain halt with Strike 2/2 (never 3/2)
octo_loop_reg_record "$s_2s" 3 "c.sh" "E3" "3" 0 0 1 0 >/dev/null
strike3="$(octo_loop_reg_evaluate "$s_2s")"
if [[ "$strike1" == *"decision=diagnostic_retry"* ]] &&
   [[ "$strike1" == *"strikes=1/2"* ]] &&
   [[ "$strike1" == *"score=35% (reverts:+15, unrelated_files:+20)"* ]] &&
   [[ "$strike2" == *"decision=halt"* ]] &&
   [[ "$strike2" == *"strikes=2/2"* ]] &&
   [[ "$strike2" == *"iteration=2/50"* ]] &&
   [[ "$strike2" == *"recent_window="* ]] &&
   [[ "$strike2" == *"score=70% (reverts:+30, unrelated_files:+40)"* ]] &&
   [[ "$strike3" == *"decision=halt"* ]] &&
   [[ "$strike3" == *"strikes=2/2"* ]] &&
   [[ "$strike3" != *"Strike 3/2"* ]] &&
   [[ "$strike3" != *"strikes=3/2"* ]]; then
    test_pass
else
    test_fail "2-strike progression failed.\nStrike 1:\n$strike1\nStrike 2:\n$strike2\nStrike 3:\n$strike3"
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

test_case "lowering HARD_CAP on an already-evaluated state enforces hard_cap halt even when last_eval_seq == record_count"
s_cap_lower="$TEST_TMP_DIR/hard-cap-lower-cached.state"
s_cap_lower_s1="$TEST_TMP_DIR/hard-cap-lower-cached-s1.state"
conf_cap_50="$TEST_TMP_DIR/cap-50.conf"
conf_cap_20="$TEST_TMP_DIR/cap-20.conf"
conf_cap_5="$TEST_TMP_DIR/cap-5.conf"
printf 'HARD_CAP=50\n' > "$conf_cap_50"
printf 'HARD_CAP=20\n' > "$conf_cap_20"
printf 'HARD_CAP=5\n' > "$conf_cap_5"
(
    # Part 1: cached continue at iter 25 (last_eval_seq == record_count == 1), then HARD_CAP lowered to 20 -> immediate hard_cap halt
    export OCTOPUS_LOOP_CONFIG="$conf_cap_50"
    octo_loop_reg_init "$s_cap_lower" &&
    octo_loop_reg_record "$s_cap_lower" 25 "f25.sh" "E25" "25" 0 0 1 0 >/dev/null &&
    ev_before="$(octo_loop_reg_evaluate "$s_cap_lower")" &&
    [[ "$ev_before" == *"decision=continue"* ]] &&
    [[ "$ev_before" == *"iteration=25/50"* ]] &&
    [[ "$ev_before" == *"strikes=0/2"* ]] &&
    export OCTOPUS_LOOP_CONFIG="$conf_cap_20" &&
    ev_after="$(octo_loop_reg_evaluate "$s_cap_lower")" &&
    ev_after_again="$(octo_loop_reg_evaluate "$s_cap_lower")" &&
    [[ "$ev_after" == *"decision=halt"* ]] &&
    [[ "$ev_after" == *"reason=hard_cap"* ]] &&
    [[ "$ev_after" == *"iteration=25/20"* ]] &&
    [[ "$ev_after" == *"strikes=0/2"* ]] &&
    [[ "$ev_after_again" == "$ev_after" ]] &&

    # Part 2: cached diagnostic_retry (Strike 1) at iter 5 stays cached under HARD_CAP=20 without adding strikes,
    # then halts with reason=hard_cap (still strikes=1/2) when HARD_CAP lowered to 5
    export OCTOPUS_LOOP_CONFIG="$conf_cap_50" &&
    octo_loop_reg_init "$s_cap_lower_s1" &&
    octo_loop_reg_record "$s_cap_lower_s1" 5 "f5.sh" "E5" "5" 1 1 1 0 >/dev/null &&
    ev_s1="$(octo_loop_reg_evaluate "$s_cap_lower_s1")" &&
    [[ "$ev_s1" == *"decision=diagnostic_retry"* ]] &&
    [[ "$ev_s1" == *"strikes=1/2"* ]] &&
    export OCTOPUS_LOOP_CONFIG="$conf_cap_20" &&
    ev_s1_cached="$(octo_loop_reg_evaluate "$s_cap_lower_s1")" &&
    [[ "$ev_s1_cached" == *"decision=diagnostic_retry"* ]] &&
    [[ "$ev_s1_cached" == *"strikes=1/2"* ]] &&
    export OCTOPUS_LOOP_CONFIG="$conf_cap_5" &&
    ev_s1_cap="$(octo_loop_reg_evaluate "$s_cap_lower_s1")" &&
    [[ "$ev_s1_cap" == *"decision=halt"* ]] &&
    [[ "$ev_s1_cap" == *"reason=hard_cap"* ]] &&
    [[ "$ev_s1_cap" == *"iteration=5/5"* ]] &&
    [[ "$ev_s1_cap" == *"strikes=1/2"* ]]
) && test_pass || test_fail "Lowering HARD_CAP on cached evaluation failed to enforce hard_cap halt"

test_case "hard cap halts on 60 records even when caller passes empty iteration"
s_cap60="$TEST_TMP_DIR/hard-cap-60.state"
octo_loop_reg_init "$s_cap60"
for i in $(seq 1 60); do
    octo_loop_reg_record "$s_cap60" "" "file_${i}.sh" "err_${i}" "$i" 0 0 0 0 >/dev/null
done
eval_cap60="$(octo_loop_reg_evaluate "$s_cap60")"
eval_cap60_again="$(octo_loop_reg_evaluate "$s_cap60")"
if [[ "$eval_cap60" == *"decision=halt"* ]] &&
   [[ "$eval_cap60" == *"reason=hard_cap"* ]] &&
   [[ "$eval_cap60" == *"iteration=60/50"* ]] &&
   [[ "$eval_cap60_again" == "$eval_cap60" ]]; then
    test_pass
else
    test_fail "Record-count hard cap failed on 60 records with empty iteration:\n$eval_cap60"
fi

# -----------------------------------------------------------------------------
# 7. Symlink state-file rejection & atomic temp cleanup
# -----------------------------------------------------------------------------

test_case "rejects symlink state_file (existing target and dangling) without modifying target"
sym_dir="$TEST_TMP_DIR/symlink-test"
mkdir -p "$sym_dir"
victim="$sym_dir/victim.txt"
printf 'DO_NOT_TOUCH\n' > "$victim"
sym_existing="$sym_dir/state-link.state"
sym_dangling="$sym_dir/dangling-link.state"
ln -s "$victim" "$sym_existing"
ln -s "$sym_dir/nonexistent-target" "$sym_dangling"

sym_ok=true
if octo_loop_reg_init "$sym_existing" 2>/dev/null; then sym_ok=false; fi
if octo_loop_reg_record "$sym_existing" 1 "a.sh" "E1" "1" >/dev/null 2>&1; then sym_ok=false; fi
if octo_loop_reg_detect_pattern "$sym_existing" >/dev/null 2>&1; then sym_ok=false; fi
if octo_loop_reg_evaluate "$sym_existing" >/dev/null 2>&1; then sym_ok=false; fi
if octo_loop_reg_init "$sym_dangling" 2>/dev/null; then sym_ok=false; fi
if octo_loop_reg_record "$sym_dangling" 1 "a.sh" "E1" "1" >/dev/null 2>&1; then sym_ok=false; fi
[[ "$(cat "$victim")" == "DO_NOT_TOUCH" ]] || sym_ok=false
[[ ! -e "$sym_dir/nonexistent-target" ]] || sym_ok=false

# Also verify normal atomic writes leave zero leftover temp files in state dir
good_state="$sym_dir/real.state"
octo_loop_reg_init "$good_state"
octo_loop_reg_record "$good_state" 1 "a.sh" "E1" "1" >/dev/null
octo_loop_reg_evaluate "$good_state" >/dev/null
leftovers="$(find "$sym_dir" -maxdepth 1 -name '.octo-loop-reg.*' | wc -l | tr -d ' ')"
[[ "$leftovers" -eq 0 ]] || sym_ok=false

if [[ "$sym_ok" == "true" ]]; then
    test_pass
else
    test_fail "Symlink rejection or atomic mktemp cleanup check failed"
fi

# -----------------------------------------------------------------------------
# 8. ANSI/control-char stripping & portable JSON encoding (verified with jq)
# -----------------------------------------------------------------------------

test_case "ANSI-colored error signature and control bytes normalize cleanly and emit jq-valid JSON"
s_ansi="$TEST_TMP_DIR/ansi-json.state"
octo_loop_reg_init "$s_ansi"
ansi_files=$'\033[32msrc/a.sh\033[0m, \033[31msrc/b.sh\033[0m'
ansi_err=$'\033[1;31mFAIL\033[0m: Error "bad" at C:\\path\\file.ts\001\007\b\f\r\n\t\037\177&ok'
plain_fp="$(octo_loop_reg_fingerprint "src/a.sh,src/b.sh" 'FAIL: Error "bad" at C:\path\file.ts &ok' "7")"
ansi_fp="$(octo_loop_reg_fingerprint "$ansi_files" "$ansi_err" $'\033[33m7\033[0m')"
octo_loop_reg_record "$s_ansi" 1 "$ansi_files" "$ansi_err" $'\033[33m7\033[0m' 1 1 1 0 >/dev/null
json_out="$(octo_loop_reg_evaluate "$s_ansi" --json)"

# Also verify direct JSON string encoder escapes control chars < 0x20, \b, \f, \n, \r, \t, \\, \"
raw_ctrl=$'a\\b"c\bd\fe\nf\rg\th\001\033'
raw_json="$(_octo_loop_reg_json_escape "$raw_ctrl")"

ansi_ok=true
[[ "$ansi_fp" == "$plain_fp" ]] || ansi_ok=false
[[ "$raw_json" == '"a\\b\"c\bd\fe\nf\rg\th\u0001\u001b"' ]] || ansi_ok=false

if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$json_out" | jq -e '
        .decision == "diagnostic_retry" and
        .strikes == 1 and
        .wtf_score == 35 and
        .hard_cap == 50 and
        (.recent_window | type == "array" and length == 1) and
        (.recent_window[0] | contains("FAIL: Error \"bad\" at C:\\path\\file.ts")) and
        (.recent_window[0] | contains("\u001b") | not)
    ' >/dev/null 2>&1 || ansi_ok=false
    printf '%s\n' "$raw_json" | jq -e '. == "a\\b\"c\bd\fe\nf\rg\th\u0001\u001b"' >/dev/null 2>&1 || ansi_ok=false
elif command -v node >/dev/null 2>&1; then
    node -e '
        const data = JSON.parse(process.argv[1]);
        if (data.decision !== "diagnostic_retry") process.exit(1);
        if (data.strikes !== 1) process.exit(2);
        if (data.wtf_score !== 35) process.exit(3);
        if (!Array.isArray(data.recent_window) || data.recent_window.length !== 1) process.exit(4);
        if (!data.recent_window[0].includes("C:\\path\\file.ts")) process.exit(5);
    ' "$json_out" || ansi_ok=false
else
    [[ "$json_out" == *'"decision":"diagnostic_retry"'* && "$json_out" == *'"wtf_score":35'* ]] || ansi_ok=false
fi

if [[ "$ansi_ok" == "true" ]]; then
    test_pass
else
    test_fail "ANSI normalization or JSON encoding failed.\nplain_fp='$plain_fp'\nansi_fp='$ansi_fp'\nraw_json='$raw_json'\njson_out='$json_out'"
fi

test_case "OSC title sequences and UTF-8 C1 (U+009B) controls normalize cleanly to plain ERR"
plain_err_fp="$(octo_loop_reg_fingerprint "a.sh" "ERR" "1")"
osc_bel_fp="$(octo_loop_reg_fingerprint "a.sh" $'\033]0;title\007ERR' "1")"
osc_st_fp="$(octo_loop_reg_fingerprint "a.sh" $'\033]0;title\033\\ERR' "1")"
c1_bare_fp="$(octo_loop_reg_fingerprint "a.sh" $'\302\233ERR' "1")"
c1_csi_fp="$(octo_loop_reg_fingerprint "a.sh" $'\302\23331mERR\302\2330m' "1")"
all_fields_fp="$(octo_loop_reg_fingerprint $'\033]0;win\007\302\233a.sh' $'\033]0;title\007\302\233ERR' $'\033]0;m\033\\\302\2331')"
s_osc="$TEST_TMP_DIR/osc-c1.state"
octo_loop_reg_init "$s_osc"
octo_loop_reg_record "$s_osc" 1 "a.sh" "ERR" "1" >/dev/null
rec_osc="$(octo_loop_reg_record "$s_osc" 2 $'\033]0;win\007a.sh' $'\033]0;title\007\302\233ERR' $'\302\2331')"
if [[ "$plain_err_fp" == "a.sh|ERR|1" ]] &&
   [[ "$osc_bel_fp" == "$plain_err_fp" ]] &&
   [[ "$osc_st_fp" == "$plain_err_fp" ]] &&
   [[ "$c1_bare_fp" == "$plain_err_fp" ]] &&
   [[ "$c1_csi_fp" == "$plain_err_fp" ]] &&
   [[ "$all_fields_fp" == "$plain_err_fp" ]] &&
   [[ "$rec_osc" == *"pattern=repeated_single_state"* ]]; then
    test_pass
else
    test_fail "OSC/C1 normalization failed: plain='$plain_err_fp' osc_bel='$osc_bel_fp' osc_st='$osc_st_fp' c1_bare='$c1_bare_fp' c1_csi='$c1_csi_fp' all='$all_fields_fp' rec='$rec_osc'"
fi

test_case "invalid UTF-8 bytes in error_sig emit strictly valid UTF-8 JSON (python3 & jq)"
s_bad_utf8="$TEST_TMP_DIR/invalid-utf8.state"
octo_loop_reg_init "$s_bad_utf8"
bad_sig=$'\377\376ERR'
valid_utf8_sig="$(printf 'caf\303\251 \342\206\222 ok')"
octo_loop_reg_record "$s_bad_utf8" 1 "a.sh" "$bad_sig" "1" >/dev/null
octo_loop_reg_record "$s_bad_utf8" 2 "b.sh" "$valid_utf8_sig" "2" >/dev/null
bad_json_out="$(octo_loop_reg_evaluate "$s_bad_utf8" --json)"
esc_bad="$(_octo_loop_reg_json_escape $'\377\376')"
esc_c1="$(_octo_loop_reg_json_escape $'\302\233')"

utf8_ok=true
[[ "$esc_bad" == '"\u00ff\u00fe"' ]] || utf8_ok=false
[[ "$esc_c1" == '"\u009b"' ]] || utf8_ok=false

if command -v python3 >/dev/null 2>&1; then
    printf '%s\n' "$bad_json_out" | python3 -m json.tool >/dev/null 2>&1 || utf8_ok=false
    printf '%s\n' "$bad_json_out" | python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
assert data["decision"] == "continue", data
assert len(data["recent_window"]) == 2, data
assert data["recent_window"][0] == "1:a.sh|\u00ff\u00feERR|1", repr(data["recent_window"][0])
assert data["recent_window"][1] == "2:b.sh|caf\u00e9 \u2192 ok|2", repr(data["recent_window"][1])
' || utf8_ok=false
fi

if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$bad_json_out" | jq -e '
        .decision == "continue" and
        (.recent_window | length == 2) and
        (.recent_window[0] | contains("ERR")) and
        (.recent_window[1] == "2:b.sh|café → ok|2")
    ' >/dev/null 2>&1 || utf8_ok=false
fi

if [[ "$utf8_ok" == "true" ]]; then
    test_pass
else
    test_fail "Invalid UTF-8 JSON encoding failed.\nesc_bad='$esc_bad'\nesc_c1='$esc_c1'\nbad_json_out='$bad_json_out'"
fi

# -----------------------------------------------------------------------------
# 9. Skill wiring, runtime plugin paths, & line budget checks
# -----------------------------------------------------------------------------

test_case "skills wire runtime plugin root paths for loop-regulation.sh and meet flow-develop <= 500-line budget"
skill_ok=true
expected_root_ref='${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/scripts/lib/loop-regulation.sh'
expected_conf_ref='${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/config/loop-config.conf.example'

for tree in skills .claude/skills; do
    for skill in skill-iterative-loop flow-develop skill-debug; do
        sfile="$PROJECT_ROOT/$tree/$skill/SKILL.md"
        if [[ "$skill" == "flow-develop" ]]; then
            grep -Fq '"$OCTO_ROOT/scripts/lib/loop-regulation.sh"' "$sfile" || skill_ok=false
            grep -Fq '"$OCTO_ROOT/config/loop-config.conf.example"' "$sfile" || skill_ok=false
            grep -Fq '[[ -r "$OCTO_ROOT/scripts/lib/loop-regulation.sh" ]]' "$sfile" || skill_ok=false
        else
            grep -Fq "$expected_root_ref" "$sfile" || skill_ok=false
            grep -Fq "$expected_conf_ref" "$sfile" || skill_ok=false
        fi
        grep -q 'loop-config.conf' "$sfile" || skill_ok=false
        grep -Fq 'octo_loop_reg_init' "$sfile" || skill_ok=false
        grep -Fq 'octo_loop_reg_record' "$sfile" || skill_ok=false
        grep -Fq 'octo_loop_reg_evaluate' "$sfile" || skill_ok=false
        grep -Fq 'all_low_sev' "$sfile" || skill_ok=false
        # Ensure no bare backticked relative path remains
        if grep -Eq '`scripts/lib/loop-regulation\.sh`|`config/loop-config\.conf\.example`' "$sfile"; then
            skill_ok=false
        fi
        # Ensure no contradictory immediate-STOP-at->20% phrasing remains
        if grep -Fq 'If score > 20%: STOP' "$sfile"; then
            skill_ok=false
        fi
    done
    grep -Fq 'stateless single-step preview helper' "$PROJECT_ROOT/$tree/skill-iterative-loop/SKILL.md" || skill_ok=false
    dev_lines="$(wc -l < "$PROJECT_ROOT/$tree/flow-develop/SKILL.md" | tr -d ' ')"
    [[ "$dev_lines" -le 500 ]] || skill_ok=false
done
for skill in skill-iterative-loop flow-develop skill-debug; do
    cmp -s "$PROJECT_ROOT/skills/$skill/SKILL.md" "$PROJECT_ROOT/.claude/skills/$skill/SKILL.md" || skill_ok=false
done

if [[ "$skill_ok" == "true" ]]; then
    test_pass
else
    test_fail "Skill runtime plugin path wiring missing or flow-develop exceeded 500 lines"
fi

test_summary
