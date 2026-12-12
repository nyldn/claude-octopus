#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: synchronous signal retry and caller process-group contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   agent-sync-signal-retry
#   preserve-caller-process-group

octo_groups=(agent-sync-signal-retry preserve-caller-process-group)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
agent-sync-signal-retry)
# Regression coverage for issue #943: intermittent AGY SIGSEGV failures must
# receive one bounded retry, and signal stderr must remain inspectable.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "synchronous provider signal retry"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/secure.sh"
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
eval "$(declare -f run_with_timeout | sed '1s/^run_with_timeout/octopus_test_real_run_with_timeout/')"

test_case "retry attempts use a conservative remainder of the original timeout"
if declare -F octopus_sync_attempt_timeout >/dev/null 2>&1 && \
   [[ "$(octopus_sync_attempt_timeout 130 100 0)" == "30" ]] && \
   [[ "$(octopus_sync_attempt_timeout 130 100 1)" == "29" ]] && \
   ! octopus_sync_attempt_timeout 130 129 1 >/dev/null 2>&1 && \
   ! octopus_sync_attempt_timeout 130 130 0 >/dev/null 2>&1; then
    test_pass
else
    test_fail "retry timeout helper can extend or revive an exhausted wall-clock budget"
fi

run_sync_fixture() (
    local provider="$1"
    local fail_count="$2"
    local scenario="${3:-${provider}-${fail_count}}"
    local sync_timeout="${4:-30}"
    local fixture_root="$TEST_TMP_DIR/$scenario"
    local fake_provider="$fixture_root/provider.sh"

    mkdir -p "$fixture_root/results"
    export RESULTS_DIR="$fixture_root/results"
    export ATTEMPT_FILE="$fixture_root/attempts"
    export FAIL_COUNT="$fail_count"

    cat > "$fake_provider" <<'EOF'
#!/usr/bin/env bash
attempt=0
[[ -f "$ATTEMPT_FILE" ]] && attempt="$(cat "$ATTEMPT_FILE")"
attempt=$((attempt + 1))
printf '%s\n' "$attempt" > "$ATTEMPT_FILE"
if [[ -n "${STDOUT_FAILURE:-}" ]]; then
    printf '%s\n' "${STDERR_FAILURE:-a harmless warning}" >&2
    printf '%s\n' "$STDOUT_FAILURE"
    exit 1
fi
if [[ "$attempt" -le "$FAIL_COUNT" ]]; then
    if [[ "${OVERLONG_FIRST_ATTEMPT:-false}" == "true" ]] && [[ "$attempt" -eq 1 ]]; then
        if [[ -n "${OVERLONG_COMPLETION_FILE:-}" ]]; then
            python3 -c '
import pathlib
import sys
import time

time.sleep(float(sys.argv[2]))
pathlib.Path(sys.argv[1]).write_text("completed\\n")
' "$OVERLONG_COMPLETION_FILE" "${OVERLONG_SLEEP:-3}"
        else
            sleep "${OVERLONG_SLEEP:-3}"
        fi
    fi
    printf 'synthetic provider crash attempt %s\n' "$attempt" >&2
    exit 139
fi
printf 'recovered provider output\n'
EOF
    chmod 755 "$fake_provider"

    log() { [[ -z "${LOG_FILE:-}" ]] || printf '%s %s\n' "$1" "$2" >> "$LOG_FILE"; }
    if [[ "${USE_PRODUCTION_LOGGER:-false}" == true ]]; then
        eval "$(sed -n '/^log() {/,/^}/p' "$PROJECT_ROOT/scripts/orchestrate.sh")"
        VERBOSE=false OCTOPUS_DEBUG=false _LOG_TS=fixed _LOG_TS_AT=$SECONDS
        BLUE='' GREEN='' YELLOW='' RED='' CYAN='' NC=''
    fi
    classify_task() { printf 'standard\n'; }
    get_role_for_context() { printf 'reviewer\n'; }
    apply_persona() { printf '%s\n' "$2"; }
    load_earned_skills() { :; }
    build_provider_context() { :; }
    enforce_context_budget() { printf '%s\n' "$1"; }
    get_agent_model() { printf 'fixture-model\n'; }
    estimate_agent_call_cost() { printf '0.000000\n'; }
    check_provider_health() { return 0; }
    record_agent_call() { :; }
    get_agent_command() { printf '%s\n' "$fake_provider"; }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    run_with_timeout() {
        printf '%s\n' "$1" >> "$fixture_root/timeouts"
        if [[ "${ENFORCE_TIMEOUT:-false}" == "true" ]]; then
            octopus_test_real_run_with_timeout "$@"
            return $?
        fi
        shift
        "$@"
    }
    stop_quota_watcher() { :; }
    update_agent_status() { :; }
    octo_estimate_tokens_for_file() { printf '0\n'; }
    classify_agent_output() { printf '%s\n' "${CLASSIFICATION_RESULT:-ok:}"; }
    wrap_cli_output() { printf '%s\n' "$2"; }
    write_agent_status() {
        printf '%s|%s|%s|%s\n' "$1" "$2" "$5" "$7" >> "$fixture_root/statuses"
    }

    if [[ "${CALLER_ERREXIT:-on}" == "off" ]]; then
        set +e
    fi

    OCTOPUS_PERSISTENCE_AVAILABLE=true \
        run_agent_sync "$provider" 'review this change' "$sync_timeout" reviewer council
    local sync_rc=$?
    printf '%s\n' "$-" > "$fixture_root/caller-options-after"
    return "$sync_rc"
)

test_case "AGY exit 139 retries once and records the recovered crash artifact"
agy_output="$(run_sync_fixture agy 1)" && agy_rc=0 || agy_rc=$?
agy_root="$TEST_TMP_DIR/agy-1"
agy_artifact="$(find "$agy_root/results" -maxdepth 1 -name 'sync-failure-*.stderr.log' -print -quit)"
agy_mode="$(stat -c '%a' "$agy_artifact" 2>/dev/null || stat -f '%Lp' "$agy_artifact" 2>/dev/null || true)"
agy_result_artifact="$(awk -F'|' '$1 == "agy" && $2 == "degraded" {print $4}' "$agy_root/statuses" | tail -n 1)"
first_timeout="$(sed -n '1p' "$agy_root/timeouts")"
retry_timeout="$(sed -n '2p' "$agy_root/timeouts")"
if [[ "$agy_rc" -eq 0 ]] && [[ "$(cat "$agy_root/attempts")" == "2" ]] && \
   [[ "$agy_output" == *"recovered provider output"* ]] && \
   [[ "$first_timeout" =~ ^[0-9]+$ ]] && [[ "$retry_timeout" =~ ^[0-9]+$ ]] && \
   [[ "$retry_timeout" -lt "$first_timeout" ]] && \
   [[ -f "$agy_artifact" ]] && grep -q 'synthetic provider crash attempt 1' "$agy_artifact" && \
   [[ "$agy_mode" == "600" ]] && \
   [[ -s "$agy_result_artifact" ]] && grep -q 'recovered provider output' "$agy_result_artifact" && \
   grep -Fq "agy|degraded|Recovered after AGY exit 139|$agy_result_artifact" "$agy_root/statuses"; then
    test_pass
else
    test_fail "AGY retry/artifact contract failed (rc=$agy_rc attempts=$(cat "$agy_root/attempts" 2>/dev/null || echo 0) timeouts=${first_timeout:-missing}/${retry_timeout:-missing} artifact=${agy_artifact:-missing} mode=${agy_mode:-unknown})"
fi

test_case "a second AGY exit 139 fails without a third attempt and retains stderr"
set +e
run_sync_fixture agy 2 >/dev/null 2>&1
terminal_rc=$?
set -e
terminal_root="$TEST_TMP_DIR/agy-2"
terminal_artifact="$(find "$terminal_root/results" -maxdepth 1 -name 'sync-failure-*-attempt-2.stderr.log' -print -quit)"
if [[ "$terminal_rc" -eq 139 ]] && [[ "$(cat "$terminal_root/attempts")" == "2" ]] && \
   [[ -f "$terminal_artifact" ]] && grep -q 'synthetic provider crash attempt 2' "$terminal_artifact" && \
   grep -Fq "agy|failed|Exit code 139|$terminal_artifact" "$terminal_root/statuses"; then
    test_pass
else
    test_fail "terminal AGY crash did not stop after one retry with evidence (rc=$terminal_rc attempts=$(cat "$terminal_root/attempts" 2>/dev/null || echo 0))"
fi

test_case "non-AGY exit 139 is not retried but still preserves signal stderr"
set +e
run_sync_fixture openrouter 1 >/dev/null 2>&1
other_rc=$?
set -e
other_root="$TEST_TMP_DIR/openrouter-1"
other_artifact="$(find "$other_root/results" -maxdepth 1 -name 'sync-failure-*.stderr.log' -print -quit)"
if [[ "$other_rc" -eq 139 ]] && [[ "$(cat "$other_root/attempts")" == "1" ]] && \
   [[ -f "$other_artifact" ]] && grep -q 'synthetic provider crash attempt 1' "$other_artifact"; then
    test_pass
else
    test_fail "non-AGY signal policy regressed (rc=$other_rc attempts=$(cat "$other_root/attempts" 2>/dev/null || echo 0))"
fi

test_case "a recovered crash keeps its artifact when output classification fails"
set +e
CLASSIFICATION_RESULT='failed:Empty output' run_sync_fixture agy 1 classified >/dev/null 2>&1
classified_rc=$?
set -e
classified_root="$TEST_TMP_DIR/classified"
classified_artifact="$(find "$classified_root/results" -maxdepth 1 -name 'sync-failure-*-attempt-1.stderr.log' -print -quit)"
if [[ "$classified_rc" -eq 1 ]] && [[ -f "$classified_artifact" ]] && \
   grep -Fq "agy|failed|Empty output|$classified_artifact" "$classified_root/statuses"; then
    test_pass
else
    test_fail "post-retry classification failure dropped its crash artifact (rc=$classified_rc artifact=${classified_artifact:-missing})"
fi

test_case "recovered crashes preserve an existing degraded classifier reason"
CLASSIFICATION_RESULT='degraded:Partial output' run_sync_fixture agy 1 degraded >/dev/null
degraded_root="$TEST_TMP_DIR/degraded"
degraded_artifact="$(find "$degraded_root/results" -maxdepth 1 -name 'sync-failure-*-attempt-1.stderr.log' -print -quit)"
degraded_result_artifact="$(awk -F'|' '$1 == "agy" && $2 == "degraded" {print $4}' "$degraded_root/statuses" | tail -n 1)"
if [[ -s "$degraded_artifact" ]] && [[ -s "$degraded_result_artifact" ]] && \
   grep -Fq "agy|degraded|Recovered after AGY exit 139; Partial output|$degraded_result_artifact" "$degraded_root/statuses"; then
    test_pass
else
    test_fail "recovery status overwrote the classifier's degraded reason"
fi

test_case "a failure reported only on stdout is kept in the log"
stdout_log="$TEST_TMP_DIR/stdout-failure.log"
set +e
STDOUT_FAILURE='Not logged in · Please run /login' LOG_FILE="$stdout_log" \
    run_sync_fixture openrouter 0 stdout-failure >/dev/null 2>&1
stdout_rc=$?
set -e
if [[ "$stdout_rc" -eq 1 ]] && grep -Fq 'Not logged in · Please run /login' "$stdout_log"; then
    test_pass
else
    test_fail "stdout failure detail was dropped (rc=$stdout_rc log: $(tr '\n' ' ' < "$stdout_log" 2>/dev/null))"
fi

test_case "the production logger preserves certified stdout as literal text"
stdout_log="$TEST_TMP_DIR/stdout-literal.log"
literal_diagnostic='Not logged in: \e]0;provider-title\a \x1b[2J \c final diagnostic'
STDOUT_FAILURE="$literal_diagnostic" USE_PRODUCTION_LOGGER=true \
    run_sync_fixture openrouter 0 stdout-literal > /dev/null 2> "$stdout_log" && stdout_rc=0 || stdout_rc=$?
if [[ "$stdout_rc" == 1 ]] && grep -Fq "Output tail: $literal_diagnostic" "$stdout_log" &&
   python3 -I - "$stdout_log" <<'PY_LITERAL'
import pathlib
import sys
text = pathlib.Path(sys.argv[1]).read_bytes()
assert b"\x1b" not in text and b"\x07" not in text
PY_LITERAL
then
    test_pass
else
    test_fail "production logging reinterpreted certified output"
fi

for diagnostic_stream in stdout stderr; do
    test_case "real control bytes in $diagnostic_stream retain safe sync and seat diagnostics"
    control_diagnostic="$(printf '\033[31mAuthentication failed: sk-%s\007%s\033[0m\177' \
        'cccccccccccccccc' 'cccccccccccccccc')"
    control_log="$TEST_TMP_DIR/control-$diagnostic_stream.log"
    control_err="$TEST_TMP_DIR/control-$diagnostic_stream.err"
    control_out="$TEST_TMP_DIR/control-$diagnostic_stream.out"
    control_seat="$TEST_TMP_DIR/control-$diagnostic_stream-seat.log"
    : > "$control_err"; : > "$control_out"
    if [[ "$diagnostic_stream" == stderr ]]; then
        printf '%s\n' "$control_diagnostic" > "$control_err"
        control_stderr="$control_diagnostic"
    else
        printf '%s\n' "$control_diagnostic" > "$control_out"
        control_stderr='a harmless warning'
    fi
    STDOUT_FAILURE="$control_diagnostic" STDERR_FAILURE="$control_stderr" USE_PRODUCTION_LOGGER=true \
        run_sync_fixture openrouter 0 "control-$diagnostic_stream" >/dev/null 2> "$control_log" && stdout_rc=0 || stdout_rc=$?
    _OCTOPUS_SEAT_STDERR_FILE="$control_seat" \
        octo_capture_seat_failure fixture 1 failed "$control_err" "$control_out"
    if [[ "$stdout_rc" == 1 ]] && python3 -I - "$control_log" "$control_seat" <<'PY_CONTROLS'
import pathlib
import stat
import sys
for name in sys.argv[1:]:
    data = pathlib.Path(name).read_bytes()
    assert b'Authentication failed' in data and b'[REDACTED-' in data
    assert b'cccccccccccccccc' not in data
    assert not any(c < 32 and c not in (9, 10, 13) or c == 127 for c in data)
assert stat.S_IMODE(pathlib.Path(sys.argv[2]).stat().st_mode) == 0o600
PY_CONTROLS
    then test_pass; else test_fail "safe $diagnostic_stream failure details were lost or uncertified"; fi
done

test_case "control cleanup preserves permitted whitespace and UTF-8 bytes"
python3 -I - "$TEST_TMP_DIR/control-input" "$TEST_TMP_DIR/control-expected" <<'PY_CONTROL_BYTES'
from pathlib import Path
import sys
suffix = 'Erreur dépassée\n\n'.encode()
Path(sys.argv[1]).write_bytes(bytes(range(32)) + b'\x7f' + suffix)
Path(sys.argv[2]).write_bytes(b'\t\n\r' + suffix)
PY_CONTROL_BYTES
if octo_safe_diagnostic_tail "$TEST_TMP_DIR/control-input" > "$TEST_TMP_DIR/control-actual" &&
   cmp -s "$TEST_TMP_DIR/control-expected" "$TEST_TMP_DIR/control-actual"; then
    test_pass
else
    test_fail "control cleanup changed permitted whitespace or UTF-8"
fi

test_case "failed control cleanup returns its status without partial output"
if (
    tr() { printf 'untrusted partial output'; return 9; }
    octo_safe_diagnostic_tail "$TEST_TMP_DIR/control-input"
) > "$TEST_TMP_DIR/control-failed-tail"; then control_rc=0; else control_rc=$?; fi
if [[ "$control_rc" == 9 && ! -s "$TEST_TMP_DIR/control-failed-tail" ]]; then
    test_pass
else
    test_fail "failed control cleanup returned rc=$control_rc or published partial output"
fi

test_case "invalid stdout-tail limits fall back to a bounded diagnostic"
large_failure="$(python3 -c 'print("x" * 6000 + " final diagnostic")')"
invalid_limits_passed=true
for tail_limit in +1 0 65537 nonsense 99999999999999999999; do
    stdout_log="$TEST_TMP_DIR/stdout-invalid-${tail_limit}.log"
    STDOUT_FAILURE="$large_failure" LOG_FILE="$stdout_log" \
        OCTOPUS_SYNC_FAILURE_OUTPUT_TAIL_BYTES="$tail_limit" \
        run_sync_fixture openrouter 0 "stdout-invalid-${tail_limit}" >/dev/null 2>&1 && stdout_rc=0 || stdout_rc=$?
    output_tail="$(sed -n 's/^ERROR Output tail: //p' "$stdout_log")"
    if [[ "$stdout_rc" -ne 1 || "${#output_tail}" -gt 2000 || "$output_tail" != *'final diagnostic' ]]; then
        invalid_limits_passed=false
        test_fail "invalid limit $tail_limit escaped its bound or lost diagnostics"
        break
    fi
done
[[ "$invalid_limits_passed" != true ]] || test_pass

test_case "a positive stdout-tail override controls the diagnostic byte limit"
stdout_log="$TEST_TMP_DIR/stdout-custom-limit.log"
STDOUT_FAILURE="$large_failure" LOG_FILE="$stdout_log" OCTOPUS_SYNC_FAILURE_OUTPUT_TAIL_BYTES=32 \
    run_sync_fixture openrouter 0 stdout-custom-limit >/dev/null 2>&1 && stdout_rc=0 || stdout_rc=$?
output_tail="$(sed -n 's/^ERROR Output tail: //p' "$stdout_log")"
if [[ "$stdout_rc" -eq 1 && "${#output_tail}" -le 32 && "$output_tail" == *'final diagnostic' ]]; then
    test_pass
else
    test_fail "custom byte limit was ignored or lost the diagnostic"
fi

test_case "stdout diagnostics redact credential suffixes before truncation"
synthetic_credential="$(python3 -c 'print("sk-" + "x" * 4000)')"
stdout_log="$TEST_TMP_DIR/stdout-redaction.log"
STDOUT_FAILURE="Not logged in: $synthetic_credential" LOG_FILE="$stdout_log" \
    run_sync_fixture openrouter 0 stdout-redaction >/dev/null 2>&1 && stdout_rc=0 || stdout_rc=$?
if [[ "$stdout_rc" -eq 1 ]] && grep -Fq 'Not logged in' "$stdout_log" && ! grep -Fq 'xxxxxxxxxxxxxxxx' "$stdout_log"; then
    test_pass
else
    test_fail "stdout retained a credential suffix or dropped safe context"
fi

test_case "stdout diagnostics are omitted when redaction fails"
stdout_log="$TEST_TMP_DIR/stdout-redaction-failure.log"
(
    sanitize_secrets() { printf 'untrusted partial output'; return 1; }
    STDOUT_FAILURE='Not logged in' LOG_FILE="$stdout_log" \
        run_sync_fixture openrouter 0 stdout-redaction-failure >/dev/null 2>&1
) && stdout_rc=0 || stdout_rc=$?
if [[ "$stdout_rc" -eq 1 ]] && ! grep -Fq 'Output tail:' "$stdout_log"; then
    test_pass
else
    test_fail "failed redaction published provider output"
fi

test_case "direct diagnostic callers receive no partial output when redaction fails"
direct_tail="$TEST_TMP_DIR/direct-failed-tail"
if (
    sanitize_secrets() { printf 'untrusted partial output'; return 7; }
    octo_safe_diagnostic_tail "$PROJECT_ROOT/scripts/orchestrate.sh"
) > "$direct_tail"; then direct_rc=0; else direct_rc=$?; fi
if [[ "$direct_rc" == 7 && ! -s "$direct_tail" ]]; then
    test_pass
else
    test_fail "failed redaction returned rc=$direct_rc with $(wc -c < "$direct_tail") output bytes"
fi

test_case "direct diagnostic tails preserve trailing newlines and the exact byte limit"
printf 'safe diagnostic.\n\n\n' > "$TEST_TMP_DIR/direct-input"
tail -c 10 "$TEST_TMP_DIR/direct-input" > "$TEST_TMP_DIR/direct-expected"
if (sanitize_secrets() { cat; }; octo_safe_diagnostic_tail "$TEST_TMP_DIR/direct-input" 10) > "$TEST_TMP_DIR/direct-tail" &&
   cmp -s "$TEST_TMP_DIR/direct-expected" "$TEST_TMP_DIR/direct-tail"; then
    test_pass
else
    test_fail "successful diagnostic tail changed bytes or trailing newlines"
fi

test_case "stderr failure diagnostics are redacted before logging"
stderr_log="$TEST_TMP_DIR/stderr-redaction.log"
STDOUT_FAILURE='Not logged in' STDERR_FAILURE="Authentication failed: $synthetic_credential" LOG_FILE="$stderr_log" \
    run_sync_fixture openrouter 0 stderr-redaction >/dev/null 2>&1 && stdout_rc=0 || stdout_rc=$?
if [[ "$stdout_rc" == 1 ]] && grep -Fq 'Error details: Authentication failed' "$stderr_log" &&
   ! grep -Fq 'xxxxxxxxxxxxxxxx' "$stderr_log"; then
    test_pass
else
    test_fail "stderr retained a credential suffix or dropped safe context"
fi

test_case "diagnostic helper omits output without a sanitizer or with an empty file"
empty_diagnostic="$TEST_TMP_DIR/empty-diagnostic"
: > "$empty_diagnostic"
if ! octo_safe_diagnostic_tail "$empty_diagnostic" > "$TEST_TMP_DIR/empty-tail" &&
   (unset -f sanitize_secrets; ! octo_safe_diagnostic_tail "$PROJECT_ROOT/scripts/orchestrate.sh" > "$TEST_TMP_DIR/missing-sanitizer-tail") &&
   [[ ! -s "$TEST_TMP_DIR/empty-tail" && ! -s "$TEST_TMP_DIR/missing-sanitizer-tail" ]]; then
    test_pass
else
    test_fail "unavailable diagnostic dependencies published output"
fi

test_case "successful sync dispatch preserves a caller with errexit disabled"
CALLER_ERREXIT=off run_sync_fixture agy 0 caller-errexit-off >/dev/null
caller_options="$(cat "$TEST_TMP_DIR/caller-errexit-off/caller-options-after")"
if [[ "$caller_options" != *e* ]]; then
    test_pass
else
    test_fail "run_agent_sync enabled errexit in a caller that had it disabled (options=$caller_options)"
fi

test_case "an overlong attempt is interrupted before an AGY retry can exceed the deadline"
overlong_start=$SECONDS
overlong_completion="$TEST_TMP_DIR/overlong-completed"
set +e
(
    export "ENFORCE_TIMEOUT=true"
    export "OVERLONG_FIRST_ATTEMPT=true"
    export "OVERLONG_SLEEP=30"
    export "OVERLONG_COMPLETION_FILE=$overlong_completion"
    run_sync_fixture agy 1 overlong-deadline 2 >/dev/null 2>&1
)
overlong_rc=$?
set -e
overlong_elapsed=$((SECONDS - overlong_start))
overlong_root="$TEST_TMP_DIR/overlong-deadline"
overlong_attempt_timeout="$(cat "$overlong_root/timeouts" 2>/dev/null || true)"
if [[ "$overlong_rc" -eq 124 ]] && [[ "$(cat "$overlong_root/attempts")" == "1" ]] && \
   [[ "$overlong_attempt_timeout" =~ ^[12]$ ]] && [[ ! -e "$overlong_completion" ]] && \
   [[ "$overlong_elapsed" -lt 15 ]]; then
    test_pass
else
    test_fail "overlong attempt escaped its deadline (rc=$overlong_rc attempts=$(cat "$overlong_root/attempts" 2>/dev/null || echo 0) timeout=${overlong_attempt_timeout:-missing} completed=$([[ -e "$overlong_completion" ]] && echo yes || echo no) elapsed=${overlong_elapsed}s)"
fi

# Begin seat-reason control-byte regression controls.
for reason_stream in stderr stdout; do
    test_case "provider-derived $reason_stream reason is cleaned before seat publication"
    reason_err="$TEST_TMP_DIR/reason-$reason_stream.err"
    reason_out="$TEST_TMP_DIR/reason-$reason_stream.out"
    reason_seat="$TEST_TMP_DIR/reason-$reason_stream.log"
    : > "$reason_err"; : > "$reason_out"
    reason_input="$reason_err"
    [[ "$reason_stream" != stdout ]] || reason_input="$reason_out"
    printf 'ERROR: \033[31mAuthentication failed: sk-%s\007%s\033[0m\177\n' \
        'cccccccccccccccc' 'cccccccccccccccc' > "$reason_input"
    (
        source "$PROJECT_ROOT/scripts/lib/error-tracking.sh"
        provider_reason="$(octo_failure_reason 1 'review this change' "$reason_err" "$reason_out")"
        _OCTOPUS_SEAT_STDERR_FILE="$reason_seat" \
            octo_capture_seat_failure fixture 1 "$provider_reason" "$reason_err" "$reason_out"
    )
    if python3 -I - "$reason_seat" <<'PY_REASON'
from pathlib import Path
import stat
import sys
data = Path(sys.argv[1]).read_bytes()
header = data.splitlines()[0]
assert b'Exit code 1' in header and b'Authentication failed' in header and b'[REDACTED-' in header
assert b'cccccccccccccccc' not in data
assert not any(c < 32 and c not in (9, 10, 13) or c == 127 for c in data)
assert stat.S_IMODE(Path(sys.argv[1]).stat().st_mode) == 0o600
PY_REASON
    then test_pass; else test_fail "reason escaped control cleanup or credential redaction"; fi
done

test_case "header-only seat reasons discard partial output if control cleanup fails"
reason_seat="$TEST_TMP_DIR/reason-partial.log"
(
    tr() { printf 'untrusted partial header'; return 9; }
    _OCTOPUS_SEAT_STDERR_FILE="$reason_seat" \
        octo_capture_seat_failure fixture 1 failed /dev/null /dev/null
)
if [[ ! -e "$reason_seat" ]]; then test_pass; else test_fail "failed header cleanup published partial output"; fi
# End seat-reason control-byte regression controls.

test_summary
;;
preserve-caller-process-group)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Caller process-group preservation"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"

test_case "preserve mode isolates the provider from the caller process group"
parent_pgid="$(ps -o pgid= -p $$ | tr -d ' ')"
child_pgid="$(OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true run_with_timeout 5 sh -c 'ps -o pgid= -p $$ | tr -d " "')"
if [[ -n "$child_pgid" && "$child_pgid" != "$parent_pgid" ]]; then
    test_pass
else
    test_fail "provider was not isolated from caller PGID $parent_pgid: child=$child_pgid"
fi

test_case "preserve mode cleans up timed-out descendants"
tmpdir="$TEST_TMP_DIR/preserve-timeout"
mkdir -p "$tmpdir"
pidfile="$tmpdir/child.pid"
if (
    export "OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true"
    run_with_timeout 1 sh -c 'sleep 30 & echo "$!" > "$1"; wait' sh "$pidfile" >/dev/null 2>&1
); then
    status=0
else
    status=$?
fi
child_pid="$(cat "$pidfile" 2>/dev/null || true)"
case "$child_pid" in ''|0*|*[!0-9]*) child_pid="" ;; esac
sleep 0.3
child_stat=""
if [[ -n "$child_pid" ]]; then
    child_stat="$(ps -o stat= -p "$child_pid" 2>/dev/null | tr -d "[:space:]" || true)"
fi
if [[ -z "$child_pid" ]]; then
    # No recorded descendant means the fixture never proved anything was contained.
    test_fail "fixture did not record a descendant PID (status=$status)"
elif [[ -n "$child_stat" && "$child_stat" != Z* ]]; then
    kill -KILL "$child_pid" 2>/dev/null || true
    test_fail "descendant survived preserve-mode timeout: $child_pid (stat=$child_stat)"
elif [[ "$status" -eq 124 ]]; then
    test_pass
else
    test_fail "unexpected timeout status: $status"
fi

test_case "preserve mode never delegates containment to GNU timeout"
fake_bin="$TEST_TMP_DIR/fake-timeout-bin"
timeout_marker="$TEST_TMP_DIR/system-timeout-used"
mkdir -p "$fake_bin"
for timeout_name in gtimeout timeout; do
    cat > "$fake_bin/$timeout_name" <<'SH'
#!/bin/sh
: > "$OCTO_TIMEOUT_MARKER"
exit 99
SH
    chmod +x "$fake_bin/$timeout_name"
done
if PATH="$fake_bin:$PATH" OCTO_TIMEOUT_MARKER="$timeout_marker" \
   OCTOPUS_PRESERVE_CALLER_PROCESS_GROUP=true \
   run_with_timeout 5 sh -c 'exit 0' >/dev/null 2>&1 && \
   [[ ! -e "$timeout_marker" ]]; then
    test_pass
else
    test_fail "preserve mode invoked an external timeout implementation"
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
