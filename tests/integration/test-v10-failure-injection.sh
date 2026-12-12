#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1

_group_signal_tree() {
    local mode="$1" root="${2:-0}" tag="${3:-}"
    python3 -I - "$mode" "$root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, tag, self_s = sys.argv[1:5]
root = int(root_s) if root_s.isdigit() else 0
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C9_GROUP_TAG={tag}".encode() if tag else b""
_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and root != self_pid and not procs:
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

group_pid=
group_tag=
stop_group() {
    local target="${group_pid:-}" tag="${group_tag:-}" tries=0 stat="" ps_rc=0
    if [[ -z "$target" && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        kill -TERM "$target" 2>/dev/null || :
        _group_signal_tree term "$target" "$tag" || :
        while [[ "$tries" -lt 40 ]]; do
            ps_rc=0
            stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
            if [[ "$ps_rc" -ne 0 ]]; then
                if ! kill -0 "$target" 2>/dev/null; then
                    break
                fi
            elif [[ -z "$stat" || "$stat" == Z* ]]; then
                break
            fi
            sleep 0.02
            tries=$((tries + 1))
        done
    fi
    _group_signal_tree kill "${target:-0}" "$tag" || :
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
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
    local signal="$1"
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
    fi
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}
group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        exit 130
    fi
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# V10 failure injection
group_tag="$$.v10-failure-injection.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group v10-failure-injection || exit 1
set +uo pipefail
# End-to-end v10 failure injection through scripts/orchestrate.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/v10-failure-fixtures.sh"
test_suite "v10 end-to-end failure injection"

ORACLES="$PROJECT_ROOT/tests/fixtures/v10-failure-oracles.tsv"
fixture_template="$TEST_TMP_DIR/v10-provider-template.sh"
v10_fixture_write_template "$fixture_template"

system_path="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"

run_case() {
    local scenario="$1" target="$2"
    local root="$TEST_TMP_DIR/cases/$scenario"
    local home="$root/home" project="$root/project"
    local state="$root/workspace" runtime="$root/runtime"
    local fake_bin prompt="Exercise the $scenario end-to-end fixture."
    mkdir -p "$home" "$project" "$runtime"
    fake_bin="$(v10_fixture_install "$root" "$scenario")"

    if [[ "$scenario" == health-fail ]]; then
        rm -f "$fake_bin/agy"
    fi

    if [[ "$scenario" == persistence-fail ]]; then
        : > "$state"
    else
        mkdir -p "$state"
    fi
    if [[ "$scenario" == oversize ]]; then
        prompt="This prompt is intentionally longer than the injected thirty-two byte provider ceiling."
    fi

    local timeout=5 allowed=agy max_payload=1048576
    case "$scenario" in
        # Leave enough wall-clock headroom for preflight so these fixtures
        # deterministically enter provider dispatch before timing out.
        timeout|partial-then-timeout|child-tree) timeout=3 ;;
        oversize) max_payload=32 ;;
    esac

    set +e
    (
        cd "$project"
        env -i \
          HOME="$home" USER="octopus-e2e" SHELL="/bin/bash" TERM="dumb" \
          LANG="C" LC_ALL="C" TMPDIR="$runtime" \
          PATH="$fake_bin:$system_path" \
          CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" CLAUDE_PLUGIN_DATA="$state" \
          CLAUDE_CODE_SESSION_ID="v10-$scenario" OCTOPUS_RUN_ID="v10-$scenario" \
          OCTOPUS_PROJECT_DIR="$project" OCTO_ALLOWED_PROVIDERS="$allowed" \
          OCTOPUS_SKIP_PROVIDER_PROBES="true" OCTOPUS_DEBUG="false" \
          OCTOPUS_AGENT_TIMEOUT="$timeout" OCTOPUS_AGY_PRINT_TIMEOUT="${timeout}s" \
          OCTOPUS_AGY_MAX_PAYLOAD_BYTES="$max_payload" \
          OCTOPUS_AGY_FORCE_INLINE="0" OCTOPUS_AGY_NO_PTY_FALLBACK="1" \
          OCTOPUS_ALLOW_FULL_AGY_ENV="false" OCTO_EVENT_LOG="$state/events.jsonl" \
          OPENAI_API_KEY= CLAUDE_SDK_API_KEY= ANTHROPIC_API_KEY= GEMINI_API_KEY= \
          GOOGLE_API_KEY= QWEN_API_KEY= OPENROUTER_API_KEY= ORCAROUTER_API_KEY= \
          PERPLEXITY_API_KEY= XAI_API_KEY= CURSOR_API_KEY= MISTRAL_API_KEY= \
          /bin/bash "$PROJECT_ROOT/scripts/orchestrate.sh" spawn "$target" "$prompt"
    ) > "$root/stdout" 2> "$root/stderr"
    case_rc=$?
    set -e
    printf '%s\n' "$case_rc" > "$root/rc"
}

assert_case() {
    local scenario="$1" target="$2" expected_rc="$3" expected_calls="$4"
    local expected_transitions="$5" expected_terminal="$6"
    local expected_contribution="$7" expected_reason="$8" artifact_policy="$9"
    local root="$TEST_TMP_DIR/cases/$scenario" ledger
    local calls=0 transitions=- terminal=- contribution=- reason=- artifact=""
    local unexpected=0 synthesis=0 cache_messages=0 temp_files=0 descendants=dead

    run_case "$scenario" "$target"
    ledger="$root/workspace/runs/v10-$scenario/seats.jsonl"
    [[ -f "$root/provider-calls.tsv" ]] && calls="$(awk -F '\t' '$1 == "dispatch" {n++} END {print n + 0}' "$root/provider-calls.tsv")"
    [[ -f "$root/provider-calls.tsv" ]] && unexpected="$(awk -F '\t' '$1 == "unexpected" {n++} END {print n + 0}' "$root/provider-calls.tsv")"
    if [[ -s "$ledger" ]]; then
        transitions="$(jq -r '.transition' "$ledger" | paste -sd, -)"
        terminal="$(jq -r '.transition' "$ledger" | tail -1)"
        contribution="$(jq -r '.contribution' "$ledger" | tail -1)"
        reason="$(jq -r '.reason' "$ledger" | tail -1)"
        artifact="$(jq -r '.artifacts.output // ""' "$ledger" | tail -1)"
    fi
    synthesis="$(find "$root" -type f \( -name '*synthesis*' -o -name '*aggregate*' \) 2>/dev/null | wc -l | tr -d ' ')"
    cache_messages="$({ grep -Ehi '(^|[^[:alpha:]])cached([^[:alpha:]]|$)' "$root/stdout" "$root/stderr" 2>/dev/null || true; } | wc -l | tr -d ' ')"
    temp_files="$(find "$root" -type f \( -name '.tmp-agent-*' -o -name '*.tmp' -o -name 'octo-agy-*' \) 2>/dev/null | wc -l | tr -d ' ')"
    if [[ -s "$root/child.pid" ]]; then
        child_pid="$(cat "$root/child.pid")"
        if kill -0 "$child_pid" 2>/dev/null; then
            descendants=alive
            kill -KILL "$child_pid" 2>/dev/null || true
        fi
    fi

    local artifact_ok=false
    if [[ "$artifact_policy" == required && -n "$artifact" && -s "$artifact" ]]; then
        artifact_ok=true
    elif [[ "$artifact_policy" == forbidden && ( -z "$artifact" || ! -e "$artifact" ) ]]; then
        artifact_ok=true
    fi

    test_case "$scenario matches the end-to-end failure oracle"
    if [[ "$(cat "$root/rc")" == "$expected_rc" ]] &&
       [[ "$calls" == "$expected_calls" ]] &&
       [[ "$transitions" == "$expected_transitions" ]] &&
       [[ "$terminal" == "$expected_terminal" ]] &&
       [[ "$contribution" == "$expected_contribution" ]] &&
       [[ "$reason" == "$expected_reason" || ( "$expected_reason" == - && -z "$reason" ) ]] &&
       [[ "$unexpected" == 0 && "$synthesis" == 0 && "$cache_messages" == 0 ]] &&
       [[ "$temp_files" == 0 && "$descendants" == dead && "$artifact_ok" == true ]]; then
        test_pass
    else
        test_fail "rc=$(cat "$root/rc") calls=$calls transitions=$transitions terminal=$terminal contribution=$contribution reason=$reason artifact=$artifact_policy/$artifact unexpected=$unexpected synthesis=$synthesis cache=$cache_messages temp=$temp_files descendants=$descendants"
    fi
}

while IFS=$'\t' read -r scenario target rc calls transitions terminal contribution reason artifact; do
    [[ -n "$scenario" && "$scenario" != \#* ]] || continue
    assert_case "$scenario" "$target" "$rc" "$calls" "$transitions" "$terminal" "$contribution" "$reason" "$artifact"
done < "$ORACLES"

test_case "every checked-in failure oracle executed without skips"
oracle_count="$(awk -F '\t' '$1 !~ /^#/ && NF {n++} END {print n + 0}' "$ORACLES")"
if [[ "$TESTS_SKIPPED" -eq 0 && "$TESTS_TOTAL" -eq $((oracle_count + 1)) ]]; then
    test_pass
else
    test_fail "expected $oracle_count scenarios and zero skips; total=$TESTS_TOTAL skipped=$TESTS_SKIPPED"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group v10-failure-injection "$group_status"

# Probe workflow
group_tag="$$.probe-workflow.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group probe-workflow || exit 1
set +uo pipefail
# Tests probe (research) workflow

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$SCRIPT_DIR/../helpers/mock-helpers.sh"

test_suite "Probe Workflow Integration"

test_probe_basic_execution() {
    test_case "Probe executes research phase"

    # Create mock responses
    local probe_response
    probe_response=$(generate_probe_response "OAuth authentication")
    local response_file
    response_file=$(create_success_response "codex" "$probe_response")

    mock_codex "$response_file" 0

    # Execute probe in dry-run
    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "Research OAuth authentication" 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "Probe should execute successfully"

    test_pass
}

test_probe_with_multiple_agents() {
    test_case "Probe coordinates multiple agents for research"

    # Mock both agents with different responses
    local codex_response
    codex_response=$(generate_probe_response "Database design")
    local gemini_response
    gemini_response=$(generate_probe_response "Database patterns")

    mock_alternating "codex" "gemini" "$codex_response" "$gemini_response"

    # Execute probe
    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "Research database patterns" 2>&1)
    local exit_code=$?

    # Should complete successfully
    assert_success "$exit_code" "Multi-agent probe should succeed"

    test_pass
}

test_probe_output_format() {
    test_case "Probe dry-run produces output"

    local response
    response=$(generate_probe_response "API design")
    local response_file
    response_file=$(create_success_response "codex" "$response")

    mock_codex "$response_file" 0

    local output exit_code=0
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "Research API design" 2>&1) || exit_code=$?

    if [[ $exit_code -ne 0 ]]; then
        test_fail "Probe dry-run exited with $exit_code"
        return 1
    fi

    # Dry-run should produce some output (banner, dry-run notice, etc.)
    if [[ -n "$output" ]]; then
        test_pass
    else
        test_fail "Probe dry-run produced no output"
        return 1
    fi
}

test_probe_handles_timeout() {
    test_case "Probe handles timeout gracefully"

    # Mock timeout scenario
    mock_timeout "codex" 2

    local output exit_code=0
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "Research with timeout" 2>&1) || exit_code=$?

    # In dry-run mode, timeout won't trigger — just verify it doesn't crash
    if [[ $exit_code -eq 0 ]]; then
        test_skip "Timeout not exercised in dry-run mode"
    elif echo "$output" | grep -qi "timeout\|timed out"; then
        test_pass
    else
        test_fail "Probe failed unexpectedly (exit $exit_code): $output"
        return 1
    fi
}

test_probe_parallel_mode() {
    test_case "Probe can run in parallel mode"

    local response
    response=$(generate_probe_response "Microservices")
    local response_file
    response_file=$(create_success_response "codex" "$response")

    mock_codex "$response_file" 0

    # Test with parallel flag if available
    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "Research microservices" 2>&1)
    local exit_code=$?

    assert_success "$exit_code" "Parallel probe should succeed"

    test_pass
}

# Run all tests
test_probe_basic_execution
test_probe_with_multiple_agents
test_probe_output_format
test_probe_handles_timeout
test_probe_parallel_mode

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group probe-workflow "$group_status"

# Scheduler lifecycle
group_tag="$$.scheduler-lifecycle.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group scheduler-lifecycle || exit 1
set +uo pipefail
# Test: Scheduler Lifecycle Integration
# Tests daemon start/stop, job add/list/remove, policy enforcement, and kill switches

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Scheduler Lifecycle Integration"


# Use a temporary scheduler directory to avoid polluting real state
HOME="$(mktemp -d)"
export HOME
SCHEDULER_DIR="${HOME}/.claude-octopus/scheduler"

# Source modules
source "${PROJECT_ROOT}/scripts/scheduler/store.sh"
source "${PROJECT_ROOT}/scripts/scheduler/cron.sh"
source "${PROJECT_ROOT}/scripts/scheduler/policy.sh"

echo "================================================================"
echo "  Scheduler Lifecycle - Integration Tests"
echo "================================================================"
echo ""
echo "Using temp HOME: $HOME"
echo ""

pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

# --- Test: Store initialization ---
echo "--- Store Initialization ---"

store_init
if [[ -d "$JOBS_DIR" ]] && [[ -d "$RUNS_DIR" ]] && [[ -d "$RUNTIME_DIR" ]]; then
    pass "store_init creates directory structure"
else
    fail "store_init directory structure"
fi

if [[ -f "${LEDGER_DIR}/daily.json" ]]; then
    local_date=$(jq -r '.date' "${LEDGER_DIR}/daily.json")
    today=$(date +%Y-%m-%d)
    if [[ "$local_date" == "$today" ]]; then
        pass "Daily ledger initialized with today's date"
    else
        fail "Daily ledger date mismatch: $local_date != $today"
    fi
else
    fail "Daily ledger not created"
fi

# --- Test: Atomic write ---
echo ""
echo "--- Atomic Write ---"

test_file="${SCHEDULER_DIR}/test-atomic.json"
store_atomic_write "$test_file" '{"key":"value"}'
if [[ -f "$test_file" ]] && jq -e '.key == "value"' "$test_file" > /dev/null 2>&1; then
    pass "atomic_write creates valid JSON file"
else
    fail "atomic_write file creation"
fi

# Test invalid JSON rejection
if store_atomic_write "$test_file" 'not json' 2>/dev/null; then
    fail "atomic_write should reject invalid JSON"
else
    pass "atomic_write rejects invalid JSON"
fi

# --- Test: Job management ---
echo ""
echo "--- Job Management ---"

# Create a valid job file
VALID_JOB=$(cat <<'EOF'
{
  "id": "test-job",
  "name": "Test Job",
  "enabled": true,
  "schedule": {"cron": "0 2 * * *"},
  "task": {"workflow": "probe", "prompt": "Test research task"},
  "execution": {"workspace": "/tmp", "timeout_seconds": 60},
  "budget": {"max_cost_usd_per_run": 1.0, "max_cost_usd_per_day": 5.0},
  "security": {"sandbox": "workspace-write", "deny_flags": ["--dangerously-skip-permissions"]}
}
EOF
)

# Save job
store_atomic_write "${JOBS_DIR}/test-job.json" "$VALID_JOB"
if [[ -f "${JOBS_DIR}/test-job.json" ]]; then
    pass "Job file saved to jobs directory"
else
    fail "Job file not saved"
fi

# List jobs
job_list=$(list_jobs)
if echo "$job_list" | grep -q "test-job"; then
    pass "list_jobs finds saved job"
else
    fail "list_jobs doesn't find saved job"
fi

# Load job
loaded=$(load_job "${JOBS_DIR}/test-job.json")
loaded_id=$(echo "$loaded" | jq -r '.id')
if [[ "$loaded_id" == "test-job" ]]; then
    pass "load_job returns correct data"
else
    fail "load_job returned wrong id: $loaded_id"
fi

# --- Test: Policy checks ---
echo ""
echo "--- Policy Checks ---"

# Valid job should pass
result=$(policy_check "${JOBS_DIR}/test-job.json" 2>/dev/null)
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "true" ]]; then
    pass "Valid job passes policy check"
else
    fail "Valid job rejected by policy: $result"
fi

# Invalid workflow should fail
BAD_WORKFLOW=$(echo "$VALID_JOB" | jq '.task.workflow = "evil-command"')
bad_wf_file="${SCHEDULER_DIR}/bad-workflow.json"
store_atomic_write "$bad_wf_file" "$BAD_WORKFLOW"
result=$(policy_check "$bad_wf_file" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "Invalid workflow rejected by policy"
else
    fail "Invalid workflow not rejected"
fi

# Path traversal should fail
BAD_PATH=$(echo "$VALID_JOB" | jq '.execution.workspace = "/tmp/../etc"')
bad_path_file="${SCHEDULER_DIR}/bad-path.json"
store_atomic_write "$bad_path_file" "$BAD_PATH"
result=$(policy_check "$bad_path_file" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "Path traversal rejected by policy"
else
    fail "Path traversal not rejected"
fi

# Root workspace should fail
BAD_ROOT=$(echo "$VALID_JOB" | jq '.execution.workspace = "/"')
bad_root_file="${SCHEDULER_DIR}/bad-root.json"
store_atomic_write "$bad_root_file" "$BAD_ROOT"
result=$(policy_check "$bad_root_file" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "Root workspace rejected by policy"
else
    fail "Root workspace not rejected"
fi

# Dangerous flag in prompt should fail
BAD_FLAG=$(echo "$VALID_JOB" | jq '.task.prompt = "run with --dangerously-skip-permissions"')
bad_flag_file="${SCHEDULER_DIR}/bad-flag.json"
store_atomic_write "$bad_flag_file" "$BAD_FLAG"
result=$(policy_check "$bad_flag_file" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "Dangerous flag in prompt rejected by policy"
else
    fail "Dangerous flag in prompt not rejected"
fi

# --- Test: Kill switches ---
echo ""
echo "--- Kill Switches ---"

# KILL_ALL should block
touch "${SWITCHES_DIR}/KILL_ALL"
result=$(policy_check "${JOBS_DIR}/test-job.json" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    reason=$(echo "$result" | jq -r '.reason')
    if echo "$reason" | grep -q "KILL_ALL"; then
        pass "KILL_ALL switch blocks jobs"
    else
        fail "KILL_ALL switch wrong reason: $reason"
    fi
else
    fail "KILL_ALL switch not blocking"
fi
rm -f "${SWITCHES_DIR}/KILL_ALL"

# PAUSE_ALL should block
touch "${SWITCHES_DIR}/PAUSE_ALL"
result=$(policy_check "${JOBS_DIR}/test-job.json" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "PAUSE_ALL switch blocks jobs"
else
    fail "PAUSE_ALL switch not blocking"
fi
rm -f "${SWITCHES_DIR}/PAUSE_ALL"

# After removing switches, should pass again
result=$(policy_check "${JOBS_DIR}/test-job.json" 2>/dev/null)
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "true" ]]; then
    pass "Jobs allowed after removing kill switches"
else
    fail "Jobs still blocked after removing switches"
fi

# --- Test: Ledger tracking ---
echo ""
echo "--- Ledger Tracking ---"

update_ledger "1.50" "test-job"
daily_spend=$(get_daily_spend)
if [[ "$daily_spend" == "1.5" ]]; then
    pass "Ledger tracks cost correctly (\$1.50)"
else
    fail "Ledger cost wrong: $daily_spend (expected 1.5)"
fi

update_ledger "0.75" "test-job"
daily_spend=$(get_daily_spend)
if awk -v s="$daily_spend" 'BEGIN { exit (s + 0 >= 2.2 && s + 0 <= 2.3) ? 0 : 1 }'; then
    pass "Ledger accumulates costs (\$2.25)"
else
    fail "Ledger accumulation wrong: $daily_spend (expected ~2.25)"
fi

# Budget admission with exceeded limit
BUDGET_JOB=$(echo "$VALID_JOB" | jq '.budget.max_cost_usd_per_day = 2.0')
budget_file="${SCHEDULER_DIR}/budget-job.json"
store_atomic_write "$budget_file" "$BUDGET_JOB"
result=$(policy_check "$budget_file" 2>/dev/null) || true
allowed=$(echo "$result" | jq -r '.allowed')
if [[ "$allowed" == "false" ]]; then
    pass "Budget admission rejects when daily limit exceeded"
else
    fail "Budget admission should reject (spent \$2.25, limit \$2.00)"
fi

# --- Test: Event log ---
echo ""
echo "--- Event Log ---"

append_event '{"event":"test","timestamp":"2026-02-16T00:00:00Z"}'
if [[ -f "${LEDGER_DIR}/events.jsonl" ]] && grep -q '"event":"test"' "${LEDGER_DIR}/events.jsonl"; then
    pass "Event appended to events.jsonl"
else
    fail "Event not found in events.jsonl"
fi

# --- Test: Run metadata ---
echo ""
echo "--- Run Metadata ---"

save_run "run-20260216-020000-test-job" '{"run_id":"run-20260216-020000-test-job","job_id":"test-job","status":"completed","exit_code":0,"cost_usd":0.5}'
if [[ -f "${RUNS_DIR}/run-20260216-020000-test-job.json" ]]; then
    run_status=$(jq -r '.status' "${RUNS_DIR}/run-20260216-020000-test-job.json")
    if [[ "$run_status" == "completed" ]]; then
        pass "Run metadata saved correctly"
    else
        fail "Run metadata wrong status: $run_status"
    fi
else
    fail "Run metadata file not created"
fi

# --- Cleanup ---
echo ""
echo "Cleaning up temp HOME: $HOME"
rm -rf "$HOME"
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group scheduler-lifecycle "$group_status"

(( group_failures == 0 ))
