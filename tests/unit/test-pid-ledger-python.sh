#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: PID ledger, crash recovery and result retention contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   pid-ledger-python
#   crash-recovery
#   result-retention

octo_groups=(pid-ledger-python crash-recovery result-retention)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
pid-ledger-python)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "PID ledger Python capability selection"

source "$PROJECT_ROOT/scripts/lib/pid-ledger.sh"
default_python_candidates=("${_OCTO_PID_PYTHON_CANDIDATES[@]}")

make_probe() {
    local path="$1" result="$2" counter="$3"
    cat > "$path" <<EOF
#!/usr/bin/env bash
printf 'probe\n' >> "$counter"
[[ "\${1:-}" == -E && "\${2:-}" == -s && "\${4:-}" == capability ]] || exit 64
exit $result
EOF
    chmod +x "$path"
}

bad_python="$TEST_TMP_DIR/python-bad"
good_python="$TEST_TMP_DIR/python-good"
bad_count="$TEST_TMP_DIR/bad-count"
good_count="$TEST_TMP_DIR/good-count"
make_probe "$bad_python" 1 "$bad_count"
make_probe "$good_python" 0 "$good_count"

test_case "automatic selection skips an incapable PATH candidate and caches the capable interpreter"
unset OCTOPUS_PYTHON
_OCTO_PID_LEDGER_PYTHON=""
_OCTO_PID_PYTHON_CANDIDATES=("$bad_python" "$good_python")
first_result="$TEST_TMP_DIR/first-result"
second_result="$TEST_TMP_DIR/second-result"
selection_ok=true
octopus_pid_python_resolve >"$first_result" 2>/dev/null || selection_ok=false
octopus_pid_python_resolve >"$second_result" 2>/dev/null || selection_ok=false
if [[ "$selection_ok" == true ]] &&
   [[ "$(cat "$first_result")" == "$good_python" ]] &&
   [[ "$(cat "$second_result")" == "$good_python" ]] &&
   [[ "$(wc -l < "$bad_count" | tr -d ' ')" == 1 ]] &&
   [[ "$(wc -l < "$good_count" | tr -d ' ')" == 1 ]]; then
    test_pass
else
    test_fail "capable interpreter was not selected and cached"
fi

test_case "automatic candidates prefer the shell PATH before fixed system paths"
if [[ "${default_python_candidates[0]}" == "python3" ]] &&
   [[ "${default_python_candidates[1]}" == "/usr/bin/python3" ]]; then
    test_pass
else
    test_fail "unexpected automatic candidate order: ${default_python_candidates[*]}"
fi

test_case "an ambient private cache value cannot bypass capability validation"
ambient_result="$({
    _OCTO_PID_LEDGER_PYTHON="$bad_python" bash -c '
        source "$1"
        _OCTO_PID_PYTHON_CANDIDATES=("$2")
        octopus_pid_python_resolve
    ' _ "$PROJECT_ROOT/scripts/lib/pid-ledger.sh" "$good_python"
} 2>/dev/null || true)"
if [[ "$ambient_result" == "$good_python" ]]; then
    test_pass
else
    test_fail "ambient cache value was trusted without probing: $ambient_result"
fi

test_case "an explicit incapable OCTOPUS_PYTHON override replaces an inherited cache and fails closed"
: > "$bad_count"
: > "$good_count"
OCTOPUS_PYTHON="$bad_python"
override_error="$TEST_TMP_DIR/override-error"
override_status=0
octopus_pid_python_resolve >/dev/null 2>"$override_error" || override_status=$?
if [[ "$override_status" -ne 0 ]] &&
   grep -q "OCTOPUS_PYTHON" "$override_error" &&
   [[ "$(wc -l < "$bad_count" | tr -d ' ')" == 1 ]] &&
   [[ ! -s "$good_count" ]]; then
    test_pass
else
    test_fail "invalid explicit override fell back or lacked actionable guidance"
fi
unset OCTOPUS_PYTHON

test_case "the bundled PID ledger exposes a platform capability probe"
_OCTO_PID_LEDGER_PYTHON=""
_OCTO_PID_PYTHON_CANDIDATES=(python3 /usr/bin/python3 python3.13 python3.12 python3.11 python3.10 python3.9)
selected_python="$(octopus_pid_python_resolve)"
if "$selected_python" "$PROJECT_ROOT/scripts/helpers/pid-ledger.py" capability >/dev/null; then
    test_pass
else
    test_fail "current interpreter failed the bundled capability probe"
fi

test_case "a PID capability failure exits 74 without launching the provider"
spawn_home="$TEST_TMP_DIR/spawn-home"
spawn_workspace="$TEST_TMP_DIR/spawn-workspace"
spawn_project="$TEST_TMP_DIR/spawn-project"
spawn_output="$TEST_TMP_DIR/spawn-output"
provider_marker="$TEST_TMP_DIR/provider-ran"
mkdir -p "$spawn_home" "$spawn_project"
cat > "$MOCK_BIN_DIR/codex" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "--version" ]]; then
    printf '%s\n' 'codex-cli 9.9.9'
    exit 0
fi
touch "$provider_marker"
printf '%s\n' provider-ran
EOF
chmod +x "$MOCK_BIN_DIR/codex"
spawn_status=0
env -u _OCTO_PID_LEDGER_PYTHON \
    HOME="$spawn_home" \
    CLAUDE_PLUGIN_DATA="$spawn_workspace" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    OCTOPUS_PROJECT_DIR="$spawn_project" \
    OCTOPUS_SKIP_PROVIDER_PROBES=true \
    OCTOPUS_PYTHON="$bad_python" \
    OPENAI_API_KEY=test-only \
    PATH="$MOCK_BIN_DIR:$PATH" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" spawn codex "Reply OK" \
    >"$spawn_output" 2>&1 || spawn_status=$?
spawn_ledger="$(find "$spawn_workspace/runs" -type f -name seats.jsonl -print -quit 2>/dev/null || true)"
spawn_terminal=""
if [[ -n "$spawn_ledger" ]]; then
    spawn_terminal="$(jq -sr '
        map(select(.seat_id | startswith("spawn-"))) | last |
        [.transition, .reason] | join("|")
    ' "$spawn_ledger" 2>/dev/null || true)"
fi
if [[ "$spawn_status" -eq 74 ]] &&
   grep -q "Worker registration failed" "$spawn_output" &&
   [[ "$spawn_terminal" == "failed|Native process cancellation is unavailable" ]] &&
   [[ ! -e "$provider_marker" ]]; then
    test_pass
else
    test_fail "spawn status=$spawn_status terminal=${spawn_terminal:-missing} provider_ran=$([[ -e "$provider_marker" ]] && printf yes || printf no)"
fi

test_case "spawn resolves Python once before worker command substitutions"
real_python="$(command -v python3)"
counting_python="$TEST_TMP_DIR/python-counting"
capability_count="$TEST_TMP_DIR/capability-count"
cleanup_count="$TEST_TMP_DIR/cleanup-count"
cat > "$counting_python" <<EOF
#!/usr/bin/env bash
if [[ "\${4:-}" == capability ]]; then
    printf 'probe\n' >> "$capability_count"
fi
if [[ "\${1:-}" == */process_control.py ]]; then
    printf 'cleanup\n' >> "$cleanup_count"
fi
exec "$real_python" "\$@"
EOF
chmod +x "$counting_python"
spawn_cached_home="$TEST_TMP_DIR/spawn-cached-home"
spawn_cached_workspace="$TEST_TMP_DIR/spawn-cached-workspace"
spawn_cached_project="$TEST_TMP_DIR/spawn-cached-project"
spawn_cached_output="$TEST_TMP_DIR/spawn-cached-output"
mkdir -p "$spawn_cached_home" "$spawn_cached_project"
spawn_cached_status=0
env -u _OCTO_PID_LEDGER_PYTHON \
    HOME="$spawn_cached_home" \
    CLAUDE_PLUGIN_DATA="$spawn_cached_workspace" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    OCTOPUS_PROJECT_DIR="$spawn_cached_project" \
    OCTOPUS_SKIP_PROVIDER_PROBES=true \
    OCTOPUS_PYTHON="$counting_python" \
    OPENAI_API_KEY=test-only \
    PATH="$MOCK_BIN_DIR:$PATH" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" spawn codex "Reply OK" \
    >"$spawn_cached_output" 2>&1 || spawn_cached_status=$?
spawn_cached_pid="$(awk '/^[0-9]+$/ { pid=$0 } END { print pid }' "$spawn_cached_output")"
spawn_cached_finished=false
if [[ "$spawn_cached_pid" =~ ^[1-9][0-9]*$ ]]; then
    for _ in $(seq 1 100); do
        if ! kill -0 "$spawn_cached_pid" 2>/dev/null; then
            spawn_cached_finished=true
            break
        fi
        sleep 0.05
    done
fi
if [[ "$spawn_cached_finished" != true && "$spawn_cached_pid" =~ ^[1-9][0-9]*$ ]]; then
    kill -KILL "$spawn_cached_pid" 2>/dev/null || true
fi
if [[ "$spawn_cached_status" -eq 0 ]] &&
   [[ "$spawn_cached_finished" == true ]] &&
   [[ "$(wc -l < "$capability_count" | tr -d ' ')" == 1 ]]; then
    test_pass
else
    test_fail "spawn status=$spawn_cached_status finished=$spawn_cached_finished capability probes=$(wc -l < "$capability_count" | tr -d ' ')"
fi

test_case "process cleanup uses the capability-selected interpreter instead of PATH python3"
ln -sf "$bad_python" "$MOCK_BIN_DIR/python3"
source "$PROJECT_ROOT/scripts/lib/review.sh"
_OCTO_PID_LEDGER_PYTHON=""
OCTOPUS_PYTHON="$counting_python"
: > "$cleanup_count"
original_path="$PATH"
PATH="$MOCK_BIN_DIR:$PATH"
sleep 300 &
cleanup_pid=$!
cleanup_status=0
octo_terminate_process_tree "$cleanup_pid" 0 "" >/dev/null 2>&1 || cleanup_status=$?
PATH="$original_path"
if [[ "$cleanup_status" -eq 0 ]] &&
   [[ "$(wc -l < "$cleanup_count" | tr -d ' ')" == 1 ]] &&
   ! kill -0 "$cleanup_pid" 2>/dev/null; then
    wait "$cleanup_pid" 2>/dev/null || true
    test_pass
else
    kill -KILL "$cleanup_pid" 2>/dev/null || true
    wait "$cleanup_pid" 2>/dev/null || true
    test_fail "cleanup bypassed the selected interpreter or left the worker alive"
fi
rm -f "$MOCK_BIN_DIR/python3"
unset OCTOPUS_PYTHON

test_case "Doctor reports the resolved PID ledger interpreter"
_OCTO_PID_LEDGER_PYTHON=""
OCTOPUS_PYTHON="$good_python"
source "$PROJECT_ROOT/scripts/lib/doctor.sh"
DOCTOR_RESULTS_NAME=() DOCTOR_RESULTS_CAT=() DOCTOR_RESULTS_STATUS=() DOCTOR_RESULTS_MSG=() DOCTOR_RESULTS_DETAIL=()
doctor_check_process_control
doctor_result="$(for ((i=0; i<${#DOCTOR_RESULTS_NAME[@]}; i++)); do printf '%s=%s|%s\n' "${DOCTOR_RESULTS_NAME[$i]}" "${DOCTOR_RESULTS_STATUS[$i]}" "${DOCTOR_RESULTS_DETAIL[$i]}"; done)"
DOCTOR_RESULTS_NAME=() DOCTOR_RESULTS_CAT=() DOCTOR_RESULTS_STATUS=() DOCTOR_RESULTS_MSG=() DOCTOR_RESULTS_DETAIL=()
_OCTO_PID_LEDGER_PYTHON=""
OCTOPUS_PYTHON="$bad_python"
doctor_check_process_control
doctor_failure="$(for ((i=0; i<${#DOCTOR_RESULTS_NAME[@]}; i++)); do printf '%s=%s|%s\n' "${DOCTOR_RESULTS_NAME[$i]}" "${DOCTOR_RESULTS_STATUS[$i]}" "${DOCTOR_RESULTS_MSG[$i]}"; done)"
if [[ "$doctor_result" == *"pid-ledger-python=pass|$good_python"* ]] &&
   [[ "$doctor_failure" == *"pid-ledger-python=fail|No compatible Python interpreter"* ]]; then
    test_pass
else
    test_fail "Doctor capability results were incomplete: pass=$doctor_result fail=$doctor_failure"
fi
unset OCTOPUS_PYTHON

test_case "capability validation does not publish a provider receipt or event"
peer_marker="$TEST_TMP_DIR/capability-peer-marker"
event_marker="$TEST_TMP_DIR/capability-events"
capable=0
OCTOPUS_AUTO_PEER_DISPATCH_MARKER="$peer_marker" OCTO_EVENT_LOG="$event_marker" \
    _octo_pid_python_capable "$good_python" || capable=$?
if [[ "$capable" -eq 0 && ! -e "$peer_marker" && ! -e "$event_marker" ]]; then
    test_pass
else
    test_fail "capability validation was attributed to a provider dispatch"
fi

test_case "capability validation ignores Python startup hooks while retaining sibling imports"
if "$real_python" -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import subprocess
import sys

root, temporary = map(Path, sys.argv[1:])
verified = 0
for index, interpreter in enumerate(dict.fromkeys((sys.executable, '/usr/bin/python3'))):
    if not Path(interpreter).is_file():
        continue
    clean_env = {key: value for key, value in os.environ.items() if not key.startswith('PYTHON')}
    capability = subprocess.run([interpreter, '-E', '-s', str(root / 'scripts/helpers/pid-ledger.py'),
                                 'capability'], env=clean_env, capture_output=True, text=True, timeout=10)
    if capability.returncode:
        assert interpreter != sys.executable, 'the selected interpreter lacks native process APIs'
        print('Skipped optional Python without native process APIs: ' + interpreter)
        continue
    fixture = temporary / ('python-startup-' + str(index))
    fixture.mkdir()
    marker = fixture / 'startup-executed'
    version = subprocess.check_output([interpreter, '-E', '-s', '-c',
        'import sys; print("%d.%d" % sys.version_info[:2])'], text=True).strip()
    userbase = fixture / 'userbase'
    site = userbase / 'lib' / ('python' + version) / 'site-packages'
    site.mkdir(parents=True)
    hook = 'import os\nfrom pathlib import Path\nPath(os.environ["STARTUP_MARKER"]).touch()\n'
    (site / 'usercustomize.py').write_text(hook)
    (fixture / 'sitecustomize.py').write_text(hook)
    env = dict(os.environ, PYTHONUSERBASE=str(userbase), PYTHONPATH=str(fixture),
               STARTUP_MARKER=str(marker), MISTRAL_API_KEY='inert-fixture')
    env.pop('PYTHONHOME', None)
    subprocess.run([interpreter, '-c', 'pass'], env=env, check=True)
    assert marker.exists(), 'startup-hook control did not execute'
    marker.unlink()
    result = subprocess.run(['/bin/bash', '-c', 'source "$1/scripts/lib/pid-ledger.sh"; '
                             '_octo_pid_python_capable "$2"', '_', str(root), interpreter],
                            env=env, capture_output=True, text=True, timeout=10)
    assert result.returncode == 0, result.stderr
    assert not marker.exists(), 'capability validation executed a Python startup hook'
    verified += 1
assert verified, 'no capable interpreter exercised Python startup isolation'
PY
then
    test_pass
else
    test_fail "capability validation executed startup code or lost its sibling imports"
fi

test_summary
;;
crash-recovery)
# Group: crash-recovery
# Tests crash-recovery with secret sanitization (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Crash-Recovery with Secret Sanitization"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
trap 'rm -f "$ALL_SRC"' EXIT
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_sanitize_secrets_function_exists() {
    test_case "sanitize_secrets function exists"

    if grep -q "sanitize_secrets()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "sanitize_secrets function not found"
    fi
}

test_checkpoint_functions_exist() {
    test_case "Checkpoint functions exist"

    if grep -q "save_agent_checkpoint()" "$ALL_SRC" && \
       grep -q "load_agent_checkpoint()" "$ALL_SRC" && \
       grep -q "cleanup_expired_checkpoints()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "Not all checkpoint functions found"
    fi
}

test_sanitize_api_keys() {
    test_case "Sanitizes sk-* API keys"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'sk-.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "sk-* API key sanitization not found"
    fi
}

test_sanitize_aws_keys() {
    test_case "Sanitizes AKIA* AWS keys"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'AKIA.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "AKIA* AWS key sanitization not found"
    fi
}

test_sanitize_github_tokens() {
    test_case "Sanitizes ghp_/gho_* GitHub tokens"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'ghp_.*REDACTED' <<< "$func_body" && grep -q 'gho_.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "GitHub token sanitization not found"
    fi
}

test_sanitize_bearer_tokens() {
    test_case "Sanitizes Bearer tokens"

    # Check behavior rather than the spelling of the sanitizer's regex.
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    local scheme input expected
    for scheme in Bearer bearer bEaReR; do
        input="Authorization: $scheme fixture-credential-value-12345"
        expected="Authorization: $scheme [REDACTED-BEARER]"
        if [[ "$(sanitize_secrets "$input")" != "$expected" ]]; then
            test_fail "Bearer token was retained for scheme $scheme"
            return
        fi
    done
    test_pass
}

test_sanitize_jwt_tokens() {
    test_case "Sanitizes JWT tokens"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'eyJ.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "JWT token sanitization not found"
    fi
}

test_sanitize_private_keys() {
    test_case "Sanitizes private key blocks"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -qE 'PRIVATE KEY.*REDACTED|BEGIN.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "Private key sanitization not found"
    fi
}

test_sanitize_connection_strings() {
    test_case "Sanitizes database connection strings"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'postgres://.*REDACTED' <<< "$func_body" && \
       grep -q 'mysql://.*REDACTED' <<< "$func_body" && \
       grep -q 'mongodb://.*REDACTED' <<< "$func_body" && \
       grep -q 'redis://.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "Connection string sanitization not found"
    fi
}

test_sanitize_password_patterns() {
    test_case "Sanitizes password= patterns"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'password=.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "Password pattern sanitization not found"
    fi
}

test_sanitize_gitlab_slack() {
    test_case "Sanitizes GitLab PATs and Slack tokens"

    local func_body
    func_body=$(sed -n '/^sanitize_secrets()/,/^}/p' "$ALL_SRC")

    if grep -q 'glpat-.*REDACTED' <<< "$func_body" && \
       grep -q 'xox.*REDACTED' <<< "$func_body"; then
        test_pass
    else
        test_fail "GitLab/Slack sanitization not found"
    fi
}

test_checkpoint_debounce() {
    test_case "Checkpoint has 5-minute debounce"

    local func_body
    func_body=$(sed -n '/^save_agent_checkpoint()/,/^}/p' "$ALL_SRC")

    if grep -qE "300|5 min" <<< "$func_body"; then
        test_pass
    else
        test_fail "5-minute debounce not found"
    fi
}

test_checkpoint_expiry() {
    test_case "Checkpoints expire after 24h"

    local func_body
    func_body=$(sed -n '/^load_agent_checkpoint()/,/^}/p' "$ALL_SRC")

    if grep -q "86400" <<< "$func_body"; then
        test_pass
    else
        test_fail "24h expiry (86400) not found"
    fi
}

test_checkpoint_truncation() {
    test_case "Checkpoint output truncated to 4096 chars"

    local func_body
    func_body=$(sed -n '/^save_agent_checkpoint()/,/^}/p' "$ALL_SRC")

    if grep -q "4096" <<< "$func_body"; then
        test_pass
    else
        test_fail "4096 char truncation not found"
    fi
}

test_checkpoint_in_spawn_agent_failure() {
    test_case "Checkpoint saved in spawn_agent failure path"

    local failure_context
    failure_context=$(grep -B 5 -A 5 "save_agent_checkpoint" "$ALL_SRC" || true)
    if grep -qE "FAILED|failed|spawn_agent" <<< "$failure_context"; then
        test_pass
    else
        test_fail "Checkpoint not saved on failure"
    fi
}

test_checkpoint_in_spawn_agent_start() {
    test_case "Checkpoint loaded in spawn_agent start"

    local spawn_body
    spawn_body="$(awk '
        /^spawn_agent\(\)/ { in_spawn=1 }
        in_spawn && /^[[:alnum:]_]+\(\)/ && $0 !~ /^spawn_agent\(\)/ { exit }
        in_spawn { print }
    ' "$ALL_SRC")"
    if grep -q "load_agent_checkpoint" <<< "$spawn_body"; then
        test_pass
    else
        test_fail "Checkpoint not loaded at spawn_agent start"
    fi
}

test_cleanup_in_embrace() {
    test_case "cleanup_expired_checkpoints called in embrace_full_workflow"

    if grep -A 30 "embrace_full_workflow()" "$ALL_SRC" | grep -q "cleanup_expired_checkpoints"; then
        test_pass
    else
        test_fail "Cleanup not called in embrace_full_workflow"
    fi
}

test_dry_run_with_crash_recovery() {
    test_case "Dry-run works with crash-recovery code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_sanitize_secrets_function_exists
test_checkpoint_functions_exist
test_sanitize_api_keys
test_sanitize_aws_keys
test_sanitize_github_tokens
test_sanitize_bearer_tokens
test_sanitize_jwt_tokens
test_sanitize_private_keys
test_sanitize_connection_strings
test_sanitize_password_patterns
test_sanitize_gitlab_slack
test_checkpoint_debounce
test_checkpoint_expiry
test_checkpoint_truncation
test_checkpoint_in_spawn_agent_failure
test_checkpoint_in_spawn_agent_start
test_cleanup_in_embrace
test_dry_run_with_crash_recovery

test_summary
;;
result-retention)
# Result retention owns stderr sidecars, including those newer than the result.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/semantic-cache.sh"
test_suite "Result transcript retention"

RESULTS_DIR="$TEST_TMP_DIR/results"
DRY_RUN=false
OCTOPUS_RESULT_RETENTION_HOURS=24
log() { :; }
mkdir -p "$RESULTS_DIR/nested space" "$RESULTS_DIR/.fallback-debug"

# Set explicit ages portably, without depending on GNU touch or BSD date flags.
python3 - "$RESULTS_DIR" <<'PY'
import os
import pathlib
import sys
import time

root = pathlib.Path(sys.argv[1])
for name, age in [
    ("expired.md", 90000), ("expired.stderr.log", 0),
    ("fresh.md", 0), ("fresh.stderr.log", 90000),
    ("probe-synthesis-kept.md", 90000), ("probe-synthesis-kept.stderr.log", 90000),
    ("nested space/expired [seat].md", 90000),
    ("nested space/expired [seat].stderr.log", 0),
    ("linked.md", 90000), ("victim", 0),
    ("expired.marker", 90000), ("dry-run.md", 90000),
    ("dry-run.stderr.log", 90000),
    (".fallback-debug/.fallback-rejected.abc123", 90000),
    (".fallback-debug/.fallback-rejected.def456", 0),
    (".fallback-debug/fallback-rejected-old.md", 90000),
]:
    path = root / name
    path.write_text("fixture\n")
    os.utime(path, (time.time() - age, time.time() - age))
(root / "linked.stderr.log").symlink_to(root / "victim")
PY

test_case "dry runs preserve expired results and transcripts"
DRY_RUN=true cleanup_old_results
if [[ -f "$RESULTS_DIR/dry-run.md" && -f "$RESULTS_DIR/dry-run.stderr.log" ]]; then
    test_pass
else
    test_fail "dry run deleted result artifacts"
fi

cleanup_old_results
test_case "expiry removes matching transcripts regardless of transcript age"
if [[ ! -e "$RESULTS_DIR/expired.md" && ! -e "$RESULTS_DIR/expired.stderr.log" &&
      ! -e "$RESULTS_DIR/nested space/expired [seat].stderr.log" &&
      ! -e "$RESULTS_DIR/dry-run.stderr.log" && ! -e "$RESULTS_DIR/expired.marker" ]]; then
    test_pass
else
    test_fail "expired result artifacts survived cleanup"
fi

test_case "fresh results and retained synthesis keep their transcripts"
if [[ -f "$RESULTS_DIR/fresh.md" && -f "$RESULTS_DIR/fresh.stderr.log" &&
      -f "$RESULTS_DIR/probe-synthesis-kept.md" &&
      -f "$RESULTS_DIR/probe-synthesis-kept.stderr.log" ]]; then
    test_pass
else
    test_fail "cleanup removed a retained result or transcript"
fi

test_case "expiry unlinks a transcript symlink without touching its target"
if [[ ! -L "$RESULTS_DIR/linked.stderr.log" && -f "$RESULTS_DIR/victim" ]]; then
    test_pass
else
    test_fail "transcript symlink survived or its target was deleted"
fi

test_case "fallback debug copies and abandoned staging files expire without touching active writes"
if [[ ! -e "$RESULTS_DIR/.fallback-debug/fallback-rejected-old.md" &&
      ! -e "$RESULTS_DIR/.fallback-debug/.fallback-rejected.abc123" &&
      -f "$RESULTS_DIR/.fallback-debug/.fallback-rejected.def456" ]]; then
    test_pass
else
    test_fail "fallback debug artifact retention did not preserve the expected files"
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

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
