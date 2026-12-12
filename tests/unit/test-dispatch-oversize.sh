#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: dispatch output size, truncation and guard contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   dispatch-oversize
#   agent-output-cap
#   anomaly-truncation
#   output-guard

octo_groups=(dispatch-oversize agent-output-cap anomaly-truncation output-guard)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
dispatch-oversize)
# Tests for prompt-size preflight behavior.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Dispatch oversize preflight"

log() { :; }
octo_notice_warn() { printf '%s\n' "$*" > "$TEST_TMP_DIR/oversize-notice"; }
record_oversize_event() { printf '%s\n' "$*" > "$TEST_TMP_DIR/oversize-event.args"; }
write_agent_status() { :; }
validate_agent_type() { return 0; }

source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

# These cases isolate compression mechanics from the separately tested output
# and system/tool context reserves.
OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=0
OCTOPUS_CONTEXT_OVERHEAD_TOKENS=0

long_prompt="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

test_case "truncate strategy includes its marker inside the exact resolved boundary"
OCTOPUS_CONTEXT_BUDGET=40
OCTOPUS_OVERSIZE_STRATEGY=truncate
output="$(enforce_context_budget "$long_prompt" "reviewer" "codex" "review")"
event_args="$(cat "$TEST_TMP_DIR/oversize-event.args")"
notice="$(cat "$TEST_TMP_DIR/oversize-notice")"
if [[ "${#output}" -eq 64 ]] &&
   [[ "$output" == *"truncated to fit context budget"* ]] &&
   [[ "$event_args" == "codex ${#long_prompt} 64 truncated reviewer review 16" ]] &&
   [[ "$notice" == "Context budget: truncated codex role=reviewer phase=review from ${#long_prompt} to 64 chars (budget=16 tokens/64 chars)" ]]; then
    test_pass
else
    test_fail "boundary/accounting mismatch: output_chars=${#output} event='$event_args'"
fi

test_case "fail strategy returns context-budget status"
set +e
OCTOPUS_CONTEXT_BUDGET=40
OCTOPUS_OVERSIZE_STRATEGY=fail
enforce_context_budget "$long_prompt" "reviewer" "codex" "review" >"$TEST_TMP_DIR/oversize-fail.out"
rc=$?
set -e
event_args="$(cat "$TEST_TMP_DIR/oversize-event.args")"
if [[ $rc -eq 78 ]] &&
   [[ "$event_args" == "codex ${#long_prompt} ${#long_prompt} failed reviewer review 16" ]]; then
    test_pass
else
    test_fail "expected attributed exit 78, got rc=$rc event='$event_args'"
fi

test_case "summarize strategy dispatches through configured summarizer"
SUMMARIZER_CFG="$TEST_TMP_DIR/providers-summarizer.json"
printf '%s\n' '{"routing":{"features":{"summarizer":["commandcode"]}}}' > "$SUMMARIZER_CFG"
export OCTOPUS_PROVIDERS_CONFIG="$SUMMARIZER_CFG"
octo_fallback_canonical_agent_spec() { printf '%s\n' "$1"; }
octo_fallback_admit_automatic_spec() { return 0; }
run_agent_sync() {
    echo "condensed prompt"
}
OCTOPUS_CONTEXT_BUDGET=40
OCTOPUS_OVERSIZE_STRATEGY=summarize
output="$(enforce_context_budget "$long_prompt" "reviewer" "codex" "review")"
event_args="$(cat "$TEST_TMP_DIR/oversize-event.args")"
notice="$(cat "$TEST_TMP_DIR/oversize-notice")"
if [[ "$output" == "condensed prompt" ]] &&
   [[ "$event_args" == "codex ${#long_prompt} 16 summarized reviewer review 16" ]] &&
   [[ "$notice" == "Context budget: summarized codex role=reviewer phase=review from ${#long_prompt} to 16 chars (budget=16 tokens/64 chars)" ]]; then
    test_pass
else
    test_fail "expected attributed summarized prompt, got output='$output' event='$event_args'"
fi
unset OCTOPUS_PROVIDERS_CONFIG

test_case "leading-zero context budget is normalized as decimal before arithmetic"
decimal_prompt="$(printf '%04000d' 0)"
OCTOPUS_CONTEXT_BUDGET=0900
OCTOPUS_OVERSIZE_STRATEGY=truncate
set +e
output="$(enforce_context_budget "$decimal_prompt" "reviewer" "codex" "review" \
    2>"$TEST_TMP_DIR/decimal-budget.err")"
decimal_rc=$?
set -e
event_args="$(cat "$TEST_TMP_DIR/oversize-event.args")"
if [[ "$decimal_rc" -eq 0 ]] && [[ "${#output}" -eq 1440 ]] &&
   [[ "$event_args" == "codex 4000 1440 truncated reviewer review 360" ]]; then
    test_pass
else
    test_fail "0900 was not normalized safely: rc=$decimal_rc output_chars=${#output} event='$event_args' error='$(cat "$TEST_TMP_DIR/decimal-budget.err")'"
fi

test_case "invalid and overflowing context budgets fail before compression"
invalid_budget_ok=true
invalid_budget_failures=""
for invalid_budget in 0 -1 18446744073709551616 9223372036854775807; do
    rm -f "$TEST_TMP_DIR/oversize-event.args" "$TEST_TMP_DIR/oversize-notice"
    set +e
    OCTOPUS_CONTEXT_BUDGET="$invalid_budget" OCTOPUS_OVERSIZE_STRATEGY=truncate \
        enforce_context_budget "$long_prompt" "reviewer" "codex" "review" \
        >"$TEST_TMP_DIR/invalid-budget.out" 2>"$TEST_TMP_DIR/invalid-budget.err"
    rc=$?
    set -e
    invalid_output="$(cat "$TEST_TMP_DIR/invalid-budget.out")"
    if [[ "$rc" -ne 2 ]] || [[ -s "$TEST_TMP_DIR/invalid-budget.out" ]] ||
       [[ -e "$TEST_TMP_DIR/oversize-event.args" ]] || [[ -e "$TEST_TMP_DIR/oversize-notice" ]]; then
        invalid_budget_ok=false
        invalid_budget_failures="${invalid_budget_failures}${invalid_budget}:rc=${rc}:chars=${#invalid_output};"
    fi
done
if [[ "$invalid_budget_ok" == true ]]; then
    test_pass
else
    test_fail "invalid budgets reached prompt processing: $invalid_budget_failures"
fi

test_summary
;;
agent-output-cap)
# Static assertions for the run_agent_sync output cap + partial-writes probe.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENT_SYNC="$PROJECT_ROOT/scripts/lib/agent-sync.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Agent Output Cap & Partial-Writes Diagnostics"

test_output_cap_default() {
    test_case "output cap defaults to 256 KiB (OCTOPUS_AGENT_MAX_OUTPUT_BYTES)"
    if grep -q 'OCTOPUS_AGENT_MAX_OUTPUT_BYTES:-262144' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "OCTOPUS_AGENT_MAX_OUTPUT_BYTES:-262144 not found"
    fi
}

test_output_cap_disable_sentinel() {
    test_case "cap honours 0 as disable sentinel"
    if grep -q '"\$_max_bytes" -gt 0' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "missing '\$_max_bytes -gt 0' guard"
    fi
}

test_output_cap_bash3_compat() {
    test_case "byte extraction uses portable head and tail counts"
    if grep -q 'head -c "\$_head_bytes"' "$AGENT_SYNC" \
       && grep -q 'tail -c "\$_tail_bytes"' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "must use byte-oriented head/tail extraction"
    fi
}

test_output_cap_tail_bias() {
    test_case "truncation preserves tail (deliverable summary)"
    if grep -q '_tail_bytes=\$((_budget - _head_bytes))' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "tail-bias start calculation not found"
    fi
}

test_output_cap_banner_measured() {
    test_case "banner byte-length is measured (not assumed) to bound final output"
    if grep -q '_banner_bytes=.*wc -c' "$AGENT_SYNC" \
       && grep -q '_budget=\$((_max_bytes - _banner_bytes))' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "cap math must use measured banner length, not hardcoded reserve"
    fi
}

test_output_cap_banner() {
    test_case "truncation banner is emitted"
    if grep -q 'OUTPUT TRUNCATED' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "OUTPUT TRUNCATED marker missing"
    fi
}

test_partial_writes_exit_gate() {
    test_case "partial-writes probe gated on 124/143 (timeout exit codes)"
    if grep -qE 'exit_code -eq 124 \|\| \$exit_code -eq 143|exit_code -eq 124 \|\| exit_code -eq 143' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "timeout exit-code guard missing"
    fi
}

test_partial_writes_scope() {
    test_case "partial-writes probe scoped to dispatch CWD + start time"
    if grep -q 'find "\$_dispatch_cwd" -maxdepth' "$AGENT_SYNC" \
       && grep -q '\-newermt "@\${_dispatch_start}"' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "find with -maxdepth + -newermt@dispatch_start not found"
    fi
}

test_partial_writes_depth_bounded() {
    test_case "partial-writes probe bounds traversal (OCTOPUS_PARTIAL_WRITES_DEPTH)"
    if grep -q 'OCTOPUS_PARTIAL_WRITES_DEPTH:-4' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "maxdepth default not configurable via OCTOPUS_PARTIAL_WRITES_DEPTH"
    fi
}

test_partial_writes_noise_exclusions() {
    test_case "partial-writes probe excludes .git and node_modules"
    if grep -q "not -path '\*/\.git/\*'" "$AGENT_SYNC" \
       && grep -q "not -path '\*/node_modules/\*'" "$AGENT_SYNC"; then
        test_pass
    else
        test_fail ".git / node_modules -not -path filters missing"
    fi
}

test_partial_writes_bsd_skip() {
    test_case "probe feature-detects -newermt so BSD find silently skips"
    if grep -q 'find /dev/null -newermt "@0"' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "-newermt feature-detect gate missing"
    fi
}

test_partial_writes_single_pass_scan() {
    test_case "probe uses while-read loop (no find|head SIGPIPE under pipefail)"
    if grep -q 'while IFS= read -r _line' "$AGENT_SYNC" \
       && ! grep -qE 'find .* -newermt .* \| head' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "find|head pipeline still present or while-read loop missing"
    fi
}

test_partial_writes_uses_log_helper() {
    test_case "probe routes diagnostics through log helper (no raw echo to stderr)"
    if grep -q 'log INFO "Partial writes detected' "$AGENT_SYNC" \
       && ! grep -q 'echo "ℹ️  Partial writes detected' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "raw echo still used for partial-writes diagnostic"
    fi
}

test_partial_writes_date_bsd_fallback() {
    test_case "timestamp formatting falls back to BSD date -r"
    if grep -q 'date -r "\${_dispatch_start}"' "$AGENT_SYNC"; then
        test_pass
    else
        test_fail "BSD date -r fallback missing"
    fi
}

test_output_cap_default
test_output_cap_disable_sentinel
test_output_cap_bash3_compat
test_output_cap_tail_bias
test_output_cap_banner_measured
test_output_cap_banner
test_partial_writes_exit_gate
test_partial_writes_scope
test_partial_writes_depth_bounded
test_partial_writes_noise_exclusions
test_partial_writes_bsd_skip
test_partial_writes_single_pass_scan
test_partial_writes_uses_log_helper
test_partial_writes_date_bsd_fallback

test_summary
;;
anomaly-truncation)
# Tests for anomaly-preserving output truncation in guard_output()
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "anomaly-preserving output truncation in guard_output()"

SECURE="$PROJECT_ROOT/scripts/lib/secure.sh"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null
trap 'rm -f "$ALL_SRC"' EXIT

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── guard_output function exists in secure.sh ──────────────────────

if grep -q '^guard_output()' "$SECURE" 2>/dev/null; then
    pass "guard_output() defined in secure.sh"
else
    fail "guard_output() defined in secure.sh" "function not found"
fi

# ── anomaly pattern variable is defined ─────────────────────────────

if grep -A30 'guard_output()' "$SECURE" | grep -q 'anomaly_pattern' 2>/dev/null; then
    pass "anomaly_pattern variable defined in guard_output"
else
    fail "anomaly_pattern variable defined in guard_output" "missing anomaly_pattern"
fi

# ── anomaly patterns include required keywords ──────────────────────

for keyword in ERROR FATAL FAIL PANIC Traceback Exception CRITICAL 'error:' 'failed' 'Error:'; do
    if grep -A30 'guard_output()' "$SECURE" | grep 'anomaly_pattern' | grep -qF "$keyword" 2>/dev/null; then
        pass "anomaly pattern includes $keyword"
    else
        fail "anomaly pattern includes $keyword" "keyword not found in pattern"
    fi
done

# ── truncated output includes head section (first 20 lines) ────────

if grep -A50 'guard_output()' "$SECURE" | grep -q 'head -20' 2>/dev/null; then
    pass "truncated output includes head (first 20 lines)"
else
    fail "truncated output includes head (first 20 lines)" "head -20 not found"
fi

# ── truncated output includes tail section (last 10 lines) ─────────

if grep -A50 'guard_output()' "$SECURE" | grep -q 'tail -10' 2>/dev/null; then
    pass "truncated output includes tail (last 10 lines)"
else
    fail "truncated output includes tail (last 10 lines)" "tail -10 not found"
fi

# ── truncated output includes anomaly section markers ───────────────

if grep -A50 'guard_output()' "$SECURE" | grep -q 'lines omitted.*showing anomalies' 2>/dev/null; then
    pass "truncated output includes omitted/anomalies marker"
else
    fail "truncated output includes omitted/anomalies marker" "marker not found"
fi

if grep -A50 'guard_output()' "$SECURE" | grep -q 'end of anomalies' 2>/dev/null; then
    pass "truncated output includes end-of-anomalies marker"
else
    fail "truncated output includes end-of-anomalies marker" "marker not found"
fi

# ── small output passes through unchanged (under threshold) ─────────
# Source the secure.sh module to do a behavioral test

(
    # Subshell to avoid polluting this script's environment
    export OCTOPUS_TMP_DIR="${TMPDIR:-/tmp}"
    # Unset the guard to allow sourcing
    unset _OCTOPUS_SECURE_LOADED
    source "$SECURE"

    small_content="line 1
line 2
line 3"
    result=$(guard_output "$small_content" "test-small")
    if [[ "$result" == "$small_content" ]]; then
        echo "PASS_INNER: small output passes through unchanged"
    else
        echo "FAIL_INNER: small output passes through unchanged"
    fi
) > /tmp/octopus-test-anomaly-$$.out 2>/dev/null

if grep -q 'PASS_INNER' /tmp/octopus-test-anomaly-$$.out; then
    pass "small output passes through unchanged (under threshold)"
else
    fail "small output passes through unchanged (under threshold)" "content was modified"
fi
rm -f /tmp/octopus-test-anomaly-$$.out

# ── head+tail+anomaly structure in truncated output ─────────────────
# Generate content >49KB with an error line buried in the middle

(
    export OCTOPUS_TMP_DIR="${TMPDIR:-/tmp}"
    unset _OCTOPUS_SECURE_LOADED
    source "$SECURE"

    # Build oversized content (~60KB): 2000 lines of padding with one error
    big_content=""
    i=0
    while [[ $i -lt 500 ]]; do
        big_content="${big_content}padding line $i: this is normal output that fills space xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
"
        i=$((i + 1))
    done
    big_content="${big_content}ERROR: something went terribly wrong here
"
    while [[ $i -lt 1000 ]]; do
        big_content="${big_content}padding line $i: more normal output filling space yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy
"
        i=$((i + 1))
    done

    result=$(guard_output "$big_content" "test-anomaly")

    # Check for head+anomaly+tail structure
    has_head=false
    has_anomaly_marker=false
    has_error_line=false
    has_end_marker=false
    has_tail=false
    has_file_ref=false

    echo "$result" | grep -q 'padding line 0' && has_head=true
    echo "$result" | grep -q 'lines omitted.*showing anomalies' && has_anomaly_marker=true
    echo "$result" | grep -q 'ERROR.*something went terribly wrong' && has_error_line=true
    echo "$result" | grep -q 'end of anomalies' && has_end_marker=true
    echo "$result" | grep -q 'padding line 999' && has_tail=true
    echo "$result" | grep -q 'Full output: @file:' && has_file_ref=true

    if $has_head && $has_anomaly_marker && $has_error_line && $has_end_marker && $has_tail && $has_file_ref; then
        echo "PASS_INNER: head+tail+anomaly structure correct"
    else
        echo "FAIL_INNER: head=$has_head anomaly_marker=$has_anomaly_marker error=$has_error_line end=$has_end_marker tail=$has_tail file_ref=$has_file_ref"
    fi
) > /tmp/octopus-test-anomaly-struct-$$.out 2>/dev/null

if grep -q 'PASS_INNER' /tmp/octopus-test-anomaly-struct-$$.out; then
    pass "head+tail+anomaly structure in truncated output"
else
    detail=$(cat /tmp/octopus-test-anomaly-struct-$$.out)
    fail "head+tail+anomaly structure in truncated output" "$detail"
fi
rm -f /tmp/octopus-test-anomaly-struct-$$.out

# ── no-anomaly fallback uses original head-truncation ───────────────

(
    export OCTOPUS_TMP_DIR="${TMPDIR:-/tmp}"
    unset _OCTOPUS_SECURE_LOADED
    source "$SECURE"

    # Build oversized content with NO error patterns
    big_content=""
    i=0
    while [[ $i -lt 1000 ]]; do
        big_content="${big_content}normal line $i: everything is fine here zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz
"
        i=$((i + 1))
    done

    result=$(guard_output "$big_content" "test-noerror")

    if echo "$result" | grep -q 'Output exceeded.*bytes' && echo "$result" | grep -q '@file:'; then
        echo "PASS_INNER: fallback to head-truncation when no anomalies"
    else
        echo "FAIL_INNER: expected head-truncation fallback"
    fi
) > /tmp/octopus-test-anomaly-fallback-$$.out 2>/dev/null

if grep -q 'PASS_INNER' /tmp/octopus-test-anomaly-fallback-$$.out; then
    pass "no-anomaly fallback uses original head-truncation"
else
    fail "no-anomaly fallback uses original head-truncation" "fallback behavior incorrect"
fi
rm -f /tmp/octopus-test-anomaly-fallback-$$.out

# ── attribution check — no prohibited references ────────────────────

if grep -riE 'github\.com/[a-z]|@[a-z]+/' "$SECURE" 2>/dev/null | grep -ivE 'file:|REDACTED|CONNECTION-STRING' | grep -qiE 'github\.com|author'; then
    fail "no prohibited source references in secure.sh" "found external attribution"
else
    pass "no prohibited source references in secure.sh"
fi
test_summary
;;
output-guard)
# Tests for guard_output() function
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "guard_output() function"

SECURE="$PROJECT_ROOT/scripts/lib/secure.sh"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null
trap 'rm -f "$ALL_SRC"' EXIT

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

function_body() {
    local name="$1"
    awk -v declaration="${name}() {" '
        $0 == declaration { in_function=1 }
        in_function { print }
        in_function && $0 == "}" { exit }
    ' "$ALL_SRC"
}

# ── guard_output function exists ────────────────────────────────────

if grep -q '^guard_output()' "$SECURE" 2>/dev/null; then
    pass "guard_output() defined in secure.sh"
else
    fail "guard_output() defined in secure.sh" "function not found"
fi

# ── guard_output has max_bytes threshold ────────────────────────────

if grep -A5 'guard_output()' "$SECURE" | grep -q 'max_bytes' 2>/dev/null; then
    pass "guard_output has max_bytes threshold"
else
    fail "guard_output has max_bytes threshold" "missing max_bytes"
fi

# ── guard_output uses secure_tempfile ───────────────────────────────

if grep -A15 'guard_output()' "$SECURE" | grep -q 'secure_tempfile' 2>/dev/null; then
    pass "guard_output uses secure_tempfile for overflow"
else
    fail "guard_output uses secure_tempfile for overflow" "missing secure_tempfile call"
fi

# ── guard_output has @file: pointer pattern ─────────────────────────

if grep -A50 'guard_output()' "$SECURE" | grep -q '@file:' 2>/dev/null; then
    pass "guard_output emits @file: pointer for oversize content"
else
    fail "guard_output emits @file: pointer for oversize content" "missing @file: pattern"
fi

# ── guard_output wired into aggregate_results ───────────────────────

if function_body aggregate_results | grep -c 'guard_output' >/dev/null 2>&1; then
    pass "guard_output wired into aggregate_results()"
else
    fail "guard_output wired into aggregate_results()" "not found in function body"
fi

# ── guard_output wired into synthesize_probe_results ────────────────

if function_body synthesize_probe_results | grep -c 'guard_output' >/dev/null 2>&1; then
    pass "guard_output wired into synthesize_probe_results()"
else
    fail "guard_output wired into synthesize_probe_results()" "not found in function body"
fi
test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

_c6_orig_pwd="$(pwd -P)"
_c6_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c6_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c6_dir_arg="."
case "$_c6_dir_arg" in
    /*) ;;
    *) _c6_dir_arg="${_c6_orig_pwd%/}/$_c6_dir_arg" ;;
esac
_C6_SUITE_DIR="$(CDPATH='' cd -P -- "$_c6_dir_arg" && pwd -P)"
unset _c6_orig_pwd _c6_dir_arg

# shellcheck source=tests/helpers/c6-group-supervisor.sh
source "$_C6_SUITE_DIR/../helpers/c6-group-supervisor.sh"
c6_run_suite_groups "${BASH_SOURCE[0]}" "${octo_groups[@]}"
