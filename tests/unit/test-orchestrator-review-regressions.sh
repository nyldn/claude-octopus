#!/usr/bin/env bash

set -euo pipefail

SUITE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SUITE_DIR="${SUITE_FILE%/*}"

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    python3 -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, skip_s, tag, self_s = sys.argv[1:6]
root = int(root_s) if root_s.isdigit() else 0
skip_root = skip_s == "1"
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C5_SECTION_TAG={tag}".encode() if tag else b""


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


_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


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
    if root > 1 and not skip_root and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and not skip_root and root != self_pid and not procs:
        # ps/proc unavailable: still target the known worker PID directly.
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        if skip_root and pid == root:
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

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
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

# Keep the framework counters in the supervisor. Each section starts a fresh
# Bash with its own fixtures and writes its results before its EXIT trap runs.
if [[ "${1:-}" != --section ]]; then
    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1
    TEST_TMP_DIR="$(mktemp -d "$temp_base/octopus-merged.XXXXXXXX")"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    section_pid=
    section_tag=
    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            kill -TERM "$target" 2>/dev/null || :
            _section_signal_tree term "$target" 0 "$tag" || :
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
        _section_signal_tree kill "${target:-0}" 0 "$tag" || :
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=
        section_tag=
    }

    cleanup_suite() {
        trap '' INT TERM HUP
        stop_section
        cleanup_test_environment
    }

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0
        local total passed failed skipped kind detail
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Stay in the caller's process group so SIGKILL to the caller stops workers.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=
        stop_section

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
            return
        fi

        {
            read -r total passed failed skipped
            TESTS_TOTAL=$((TESTS_TOTAL + total))
            TESTS_PASSED=$((TESTS_PASSED + passed))
            TESTS_FAILED=$((TESTS_FAILED + failed))
            TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
            while IFS= read -r -d '' kind && IFS= read -r -d '' detail; do
                case "$kind" in
                    failed) FAILED_TESTS+=("$detail") ;;
                    skipped) SKIPPED_TESTS+=("$detail") ;;
                esac
            done
        } < "$section/results"
    }

    trap cleanup_suite EXIT
    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section
        cleanup_test_environment
        trap - EXIT "$sig"
        kill -"$sig" $$
    }
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    test_suite "Orchestrator review regressions"
    run_section orchestrator-review-regressions
    run_section rollback-preview-binding
    run_section tool-policy
    run_section contract-eval-replay

    test_summary
    exit
fi

_section_interrupt() {
    local sig="$1" sig_num=15
    trap '' INT TERM HUP
    case "$sig" in
        HUP) sig_num=1 ;;
        INT) sig_num=2 ;;
        TERM) sig_num=15 ;;
    esac
    _section_signal_tree kill "$$" 1 "${OCTO_C5_SECTION_TAG:-}" || :
    trap - EXIT INT TERM HUP
    kill -"$sig" "$$" 2>/dev/null || :
    exit $((128 + sig_num))
}
# INT is inert when launched in the background without job control; SIGINT
# teardown arrives via the supervisor's TERM signal.
trap '_section_interrupt INT' INT
trap '_section_interrupt TERM' TERM
trap '_section_interrupt HUP' HUP

SECTION_NAME="$2"
SECTION_DIR="$3"
shift 3
export HOME="$SECTION_DIR/home"
export TMPDIR="$SECTION_DIR/tmp"
export WORKSPACE_DIR="$SECTION_DIR/workspace"
export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
export PYTHONDONTWRITEBYTECODE=1
TEST_TMP_DIR="$SECTION_DIR/fixtures"
# shellcheck source=tests/helpers/test-framework.sh
source "$SUITE_DIR/../helpers/test-framework.sh"

case "$SECTION_NAME" in
orchestrator-review-regressions)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ORCHESTRATOR="$PROJECT_ROOT/scripts/orchestrate.sh"
log() { :; }

source "$PROJECT_ROOT/scripts/lib/pid-ledger.sh"
eval "$(sed -n '/^kill_agents() {/,/^}/p' "$ORCHESTRATOR")"
PID_FILE="$TEST_TMP_DIR/pids"
cancelled="$TEST_TMP_DIR/cancelled"
review_kill_process_tree_frozen() { printf '%s:%s\n' "$1" "${2:-}" >> "$cancelled"; }

test_case "unverifiable legacy registrations never reach the signal helper"
printf '%s:codex:legacy\n' "$$" > "$PID_FILE"
kill_agents legacy
if [[ ! -e "$cancelled" && ! -s "$PID_FILE" ]]; then test_pass; else test_fail "legacy entry was signalled or retained"; fi

test_case "valid registration is retired without removing another task"
token="$(octopus_pid_register "$$" codex first)"
octopus_pid_register "$$" codex second >/dev/null
kill_agents first
if [[ "$(cat "$cancelled")" == "$$:$token" ]] && grep -q ':second:' "$PID_FILE" && ! grep -q ':first:' "$PID_FILE"; then
    test_pass
else
    test_fail "exact registration retirement failed"
fi

test_case "identity mismatch is rejected before any signal helper call"
rm -f "$cancelled"
printf '%s:codex:stale:not-the-recorded-start-identity\n' "$$" >> "$PID_FILE"
kill_agents stale
if [[ ! -e "$cancelled" ]] && grep -q ':second:' "$PID_FILE" && ! grep -q ':stale:' "$PID_FILE"; then
    test_pass
else
    test_fail "identity mismatch reached signalling or removed a different entry"
fi

test_case "concurrent registration, pruning and retirement retain every active task"
# shellcheck disable=SC2034
obsolete_token="$(octopus_pid_register "$$" codex obsolete-task)"
retire_token="$(octopus_pid_register "$$" codex retire-target)"
jobs_to_wait=()
for number in 1 2 3 4 5 6 7 8; do
    octopus_pid_register "$$" codex "parallel-$number" >/dev/null &
    jobs_to_wait+=("$!")
done
octopus_pid_prune obsolete- &
jobs_to_wait+=("$!")
octopus_pid_retire "$$" retire-target "$retire_token" &
jobs_to_wait+=("$!")
for job in "${jobs_to_wait[@]}"; do wait "$job"; done
if [[ "$(grep -c ':parallel-' "$PID_FILE")" == 8 ]] && ! grep -q ':obsolete-' "$PID_FILE" \
   && ! grep -q ':retire-target:' "$PID_FILE"; then
    test_pass
else
    test_fail "concurrent updates lost entries or retained a pruned task"
fi

test_case "provider-qualified agent names round-trip without shifting ledger fields"
qualified_token="$(octopus_pid_register "$$" 'codex:gpt-test%3A' qualified)"
qualified_row="$(awk -F: '$3 == "qualified" {print}' "$PID_FILE")"
# shellcheck disable=SC2034
IFS=: read -r qualified_pid qualified_agent qualified_task recorded_token <<< "$qualified_row"
if [[ "$(octopus_pid_agent_name "$qualified_agent")" == 'codex:gpt-test%3A' && "$recorded_token" == "$qualified_token" ]]; then
    test_pass
else
    test_fail "qualified agent corrupted the ledger columns"
fi
octopus_pid_retire "$$" qualified "$qualified_token"

eval "$(sed -n '/^do_release() {/,/^}/p' "$ORCHESTRATOR")"
SCRIPT_DIR="$TEST_TMP_DIR/release scripts"
mkdir -p "$SCRIPT_DIR"
cat > "$SCRIPT_DIR/release.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$RELEASE_CAPTURE"
exit 17
SH
export RELEASE_CAPTURE="$TEST_TMP_DIR/release-args"
DRY_RUN=false
test_case "release requires explicit version and summary without invoking backend"
release_rc=0
do_release >/dev/null 2>&1 || release_rc=$?
if [[ "$release_rc" == 2 && ! -e "$RELEASE_CAPTURE" ]]; then test_pass; else test_fail "argument validation did not stop release"; fi

test_case "release delegates exact arguments and preserves failure status"
release_rc=0
do_release 11.2.1 'Keep the summary intact' || release_rc=$?
if [[ "$release_rc" == 17 && "$(cat "$RELEASE_CAPTURE")" == $'11.2.1\nKeep the summary intact' ]]; then
    test_pass
else
    test_fail "release wrapper lost arguments or exit status"
fi

test_case "dry-run release never invokes backend"
rm -f "$RELEASE_CAPTURE"
# shellcheck disable=SC2034
DRY_RUN=true
do_release 11.2.1 'Preview only' >/dev/null
if [[ ! -e "$RELEASE_CAPTURE" ]]; then test_pass; else test_fail "dry-run invoked release"; fi

source "$PROJECT_ROOT/scripts/lib/interactive.sh"
for ci_env in CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS; do
    test_case "unattended detection survives initialization for $ci_env"
    if (
        unset CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
        export "$ci_env=true"
        CI_MODE=false
        AUTONOMY_MODE=interactive
        # Include top-level assignments so a later reset cannot go unnoticed.
        ci_mode_assignments="$(sed -n '/^CI_MODE=/p' "$ORCHESTRATOR")"
        [[ -n "$ci_mode_assignments" ]] || exit 1
        eval "$ci_mode_assignments"
        init_ci_mode
        [[ "$CI_MODE" == true && "$AUTONOMY_MODE" == autonomous ]]
    ); then test_pass; else test_fail "unattended state was lost"; fi
done
test_case "explicit --ci mode survives without CI environment variables"
if (
    unset CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
    CI_MODE=true
    AUTONOMY_MODE=interactive
    init_ci_mode
    [[ "$CI_MODE" == true && "$AUTONOMY_MODE" == autonomous ]]
); then test_pass; else test_fail "explicit CI mode was lost"; fi

RECOVERY_BLOCK="$(awk '/^    synthesize-probe\)/ {active=1; next} active && /^[[:space:]]*;;$/ {exit} active {print}' "$ORCHESTRATOR")"
export RECOVERY_BLOCK
export RESULTS_DIR="$TEST_TMP_DIR/probe results" LOGS_DIR="$TEST_TMP_DIR/logs"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR"
printf '%s\n' 'A collected result' > "$RESULTS_DIR/codex-probe-12345-0.md"
run_recovery() {
    bash -eo pipefail -c '
        source "$1/scripts/lib/probe-results.sh"
        shift
        log() { :; }
        probe_result_file_is_usable() { [[ -s "$1" ]]; }
        synthesize_probe_results() { printf "synthesized=%s\n" "$1"; }
        eval "$RECOVERY_BLOCK"
    ' _ "$PROJECT_ROOT"
}
test_case "recovery reaches existing results without a marker under errexit"
recovery_rc=0
recovery_output="$(run_recovery 2>&1)" || recovery_rc=$?
if [[ "$recovery_rc" == 0 && "$recovery_output" == *'synthesized=12345'* ]]; then
    test_pass
else
    test_fail "recovery failed ($recovery_rc): $recovery_output"
fi
test_case "recovery reports an existing synthesis without synthesizing again"
saved_synthesis="$RESULTS_DIR/probe-synthesis-12345.md"
printf '# Saved synthesis\n%0600d\n' 0 > "$saved_synthesis"
saved_checksum=$(cksum < "$saved_synthesis")
if recovery_output="$(run_recovery 2>&1)" &&
   [[ "$recovery_output" == *'Synthesis already exists'* &&
      "$recovery_output" == *"$saved_synthesis"* &&
      "$recovery_output" != *'synthesized=12345'* &&
      "$(cksum < "$saved_synthesis")" == "$saved_checksum" ]]; then
    test_pass
else
    test_fail "the recovery result did not clearly identify the existing synthesis"
fi

test_case "empty recovery emits actionable guidance"
rm "$RESULTS_DIR/codex-probe-12345-0.md"
recovery_rc=0
recovery_output="$(run_recovery 2>&1)" || recovery_rc=$?
if [[ "$recovery_rc" == 1 && "$recovery_output" == *'No pending probe results detected'* ]]; then
    test_pass
else
    test_fail "empty recovery exited without guidance ($recovery_rc): $recovery_output"
fi

test_case "worker ownership check consumes a complete job listing under pipefail"
if (
    set -o pipefail
    eval "$(sed -n '/^_octopus_spawn_job_is_running() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
    pid="$$"
    jobs() { awk -v target="$pid" 'BEGIN {print target; for (i=0;i<100000;i++) print 0}'; }
    _octopus_spawn_job_is_running "$pid"
); then test_pass; else test_fail "job listing closed early or ownership predicate disappeared"; fi

# Exercise workflow ledger admission with inert signal helpers.
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
review_kill_process_tree_frozen() { printf '%s:%s\n' "$1" "${2:-}" >> "$cancelled"; }
review_kill_descendants_frozen() { :; }
_octopus_probe_terminate_tree() { printf '%s:%s\n' "$1" "${2:-}" >> "$cancelled"; }
WORKSPACE_DIR="$TEST_TMP_DIR/workflow"
RESULTS_DIR="$WORKSPACE_DIR/results"
PID_FILE="$WORKSPACE_DIR/pids"
mkdir -p "$RESULTS_DIR"
waited="$TEST_TMP_DIR/workflow-waited"
verification_calls="$TEST_TMP_DIR/verification-calls"
system_python="$(command -v python3)"
ledger_python="$TEST_TMP_DIR/ledger-python"
cat > "$ledger_python" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "$_OCTO_PID_LEDGER_HELPER" && ( "\${2:-}" == verify || "\${2:-}" == verified ) ]]; then
    printf '%s\n' "\$2" >> "$verification_calls"
fi
exec "$system_python" "\$@"
EOF
chmod +x "$ledger_python"
OCTOPUS_PYTHON="$ledger_python"
export OCTOPUS_PYTHON
# Record workflow waits for the fixture identity. Supervisor children need real waits.
wait() {
    if [[ "${1:-}" == "$$" ]]; then
        printf '%s\n' "$*" >> "$waited"
        return 0
    fi
    builtin wait "$@"
}
for workflow in probe tangle scoped; do
    for registration in legacy mismatch valid memory-mismatch memory-missing; do
        [[ "$workflow" != scoped || "$registration" != memory-* ]] || continue
        test_case "$workflow cancellation admits only verified ledger workers: $registration"
        rm -f "$cancelled" "$waited" "$verification_calls"
        task="${workflow}-fixture-0"
        [[ "$workflow" != scoped ]] || task="review-r1-fixture-artifact"
        : > "$PID_FILE"
        case "$registration" in
            legacy) printf '%s:codex:%s\n' "$$" "$task" > "$PID_FILE" ;;
            mismatch|memory-mismatch) printf '%s:codex:%s:wrong-identity\n' "$$" "$task" > "$PID_FILE" ;;
            valid) token="$(octopus_pid_register "$$" codex "$task")" ;;
        esac
        case "$workflow" in
            probe)
                OCTOPUS_ACTIVE_PROBE_TASK_GROUP=fixture
                OCTOPUS_ACTIVE_PROBE_PIDS=()
                OCTOPUS_ACTIVE_PROBE_AGENTS=()
                OCTOPUS_ACTIVE_PROBE_TASK_IDS=()
                if [[ "$registration" == memory-* ]]; then
                    OCTOPUS_ACTIVE_PROBE_PIDS=("$$")
                    OCTOPUS_ACTIVE_PROBE_AGENTS=(codex)
                    OCTOPUS_ACTIVE_PROBE_TASK_IDS=("$task")
                fi
                # shellcheck disable=SC2034
                OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID=""
                # shellcheck disable=SC2034
                OCTOPUS_ACTIVE_PROBE_SYNTHESIS_LAUNCHING=false
                octopus_probe_cancel_active TERM
                ;;
            tangle)
                OCTOPUS_ACTIVE_TANGLE_TASK_GROUP=fixture
                OCTOPUS_ACTIVE_TANGLE_PIDS=()
                OCTOPUS_ACTIVE_TANGLE_AGENTS=()
                OCTOPUS_ACTIVE_TANGLE_TASK_IDS=()
                if [[ "$registration" == memory-* ]]; then
                    OCTOPUS_ACTIVE_TANGLE_PIDS=("$$")
                    OCTOPUS_ACTIVE_TANGLE_AGENTS=(codex)
                    OCTOPUS_ACTIVE_TANGLE_TASK_IDS=("$task")
                fi
                octopus_tangle_cancel_active TERM
                ;;
            scoped) _tangle_review_kill_scoped_ledger_groups artifact ;;
        esac
        if [[ "$registration" == valid && "$(cat "$cancelled" 2>/dev/null)" == "$$:$token" \
              && "$(wc -l < "$verification_calls" | tr -d ' ')" == 1 ]] || \
           [[ "$registration" != valid && ! -e "$cancelled" && ! -e "$waited" ]]; then
            test_pass
        else
            test_fail "$workflow admitted an unverified worker or refused a valid identity"
        fi
    done
done

test_case "scoped cancellation failure does not wait on the resumed worker"
rm -f "$waited"
: > "$PID_FILE"
octopus_pid_register "$$" codex review-r1-fixture-failed-cleanup >/dev/null
review_kill_process_tree_frozen() { return 1; }
cleanup_rc=0
_tangle_review_kill_scoped_ledger_groups failed-cleanup || cleanup_rc=$?
if [[ "$cleanup_rc" != 0 && ! -e "$waited" ]]; then
    test_pass
else
    test_fail "scoped cleanup waited or suppressed its failure"
fi

for workflow in probe tangle; do
    test_case "$workflow retains registrations when native cleanup fails"
    rm -f "$waited"
    : > "$PID_FILE"
    task="$workflow-retained-0"
    octopus_pid_register "$$" codex "$task" >/dev/null
    _octopus_probe_terminate_tree() { OCTO_PROCESS_CLEANUP_RESULT=unverified; return 1; }
    if [[ "$workflow" == probe ]]; then
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_PROBE_TASK_GROUP=retained
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_PROBE_PIDS=()
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_PROBE_AGENTS=()
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_PROBE_TASK_IDS=()
        octopus_probe_cancel_active TERM || true
    else
        # shellcheck disable=SC2034
        review_kill_process_tree_frozen() { OCTO_PROCESS_CLEANUP_RESULT=unverified; return 1; }
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_TANGLE_TASK_GROUP=retained
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_TANGLE_PIDS=()
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_TANGLE_AGENTS=()
        # shellcheck disable=SC2034
        OCTOPUS_ACTIVE_TANGLE_TASK_IDS=()
        octopus_tangle_cancel_active TERM || true
    fi
    if [[ -s "$PID_FILE" && ! -e "$waited" ]]; then
        test_pass
    else
        test_fail "failed cleanup lost the registration or waited on a live worker"
    fi
done

test_case "batch verification filters multiple rows in one helper invocation"
octopus_pid_register "$$" codex probe-batch-0 >/dev/null
octopus_pid_register "$$" codex probe-batch-1 >/dev/null
octopus_pid_register "$$" codex probe-batches-foreign >/dev/null
printf '%s:codex:probe-batch-stale:wrong\n0:codex:probe-batch-invalid:wrong\n' "$$" >> "$PID_FILE"
printf '%s:codex:probe-batch-legacy\n' "$$" >> "$PID_FILE"
rm -f "$verification_calls"
verified_rows="$(octopus_pid_verified_rows probe-batch-)"
if [[ "$(printf '%s\n' "$verified_rows" | wc -l | tr -d ' ')" == 2 \
      && "$(wc -l < "$verification_calls" | tr -d ' ')" == 1 ]] \
   && ! grep -Eq 'stale|invalid|legacy|foreign' <<< "$verified_rows"; then
    test_pass
else
    test_fail "batch verification repeated helpers or admitted an unrelated/unverifiable row"
fi
    ;;

rollback-preview-binding)
# Run rollback recipes in fresh shells after the confirmed Git context changes.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "changed repositories, revisions, branches and targets require a new preview"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0
for tree in ('.claude/skills', 'skills'):
    text = (root / tree / 'skill-rollback/SKILL.md').read_text().split('## Mode: ROLLBACK\n', 1)[1]
    def recipe(step):
        section = text.split('### Step ' + str(step) + ':', 1)[1]
        return re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for step in (4, 6):
        for change in ('head', 'branch', 'target', 'repository', 'missing-head',
                       'missing-root', 'missing-ref', 'missing-target'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                repo = Path(temporary) / 'repo'
                repo.mkdir()
                env = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                           CHECKPOINT_TAG='octo-checkpoint-fixture', LESSONS_PRESERVED='false')
                def git(*args):
                    return subprocess.check_output(['git', '-C', str(repo), *args], env=env,
                                                   stderr=subprocess.DEVNULL)
                git('init', '-q', '-b', 'main')
                file = repo / 'work.txt'
                file.write_text('checkpoint\n')
                git('add', '.')
                git('commit', '-qm', 'checkpoint')
                git('tag', env['CHECKPOINT_TAG'])
                file.write_text('current\n')
                git('commit', '-qam', 'current')
                preview = subprocess.run(['bash', '-c', recipe(2)], cwd=repo, env=env,
                                         capture_output=True, text=True, check=True)
                for line in preview.stdout.splitlines():
                    if line.startswith(('ROLLBACK_PREVIEW_', 'ROLLBACK_TARGET_COMMIT=')):
                        name, value = line.split('=', 1)
                        env[name] = value
                expected = {'ROLLBACK_PREVIEW_ROOT': str(repo.resolve()),
                            'ROLLBACK_PREVIEW_HEAD': git('rev-parse', 'HEAD').decode().strip(),
                            'ROLLBACK_PREVIEW_REF': git('symbolic-ref', 'HEAD').decode().strip(),
                            'ROLLBACK_TARGET_COMMIT': git('rev-parse', env['CHECKPOINT_TAG'] + '^{commit}').decode().strip()}
                for name, value in expected.items():
                    assert env.get(name) == value, (tree, step, change, name, 'preview context missing or wrong')
                if change == 'head':
                    git('commit', '--allow-empty', '-qm', 'later commit')
                elif change == 'branch':
                    git('checkout', '-qb', 'other-branch')
                elif change == 'target':
                    git('tag', '-f', env['CHECKPOINT_TAG'], 'HEAD')
                elif change == 'repository':
                    other = Path(temporary) / 'other'
                    git('clone', '-q', '--shared', str(repo), str(other))
                    repo = other
                    file = repo / 'work.txt'
                else:
                    env.pop({'missing-head': 'ROLLBACK_PREVIEW_HEAD',
                             'missing-root': 'ROLLBACK_PREVIEW_ROOT',
                             'missing-ref': 'ROLLBACK_PREVIEW_REF',
                             'missing-target': 'ROLLBACK_TARGET_COMMIT'}[change], None)
                before = (git('rev-parse', 'HEAD'), git('write-tree'), git('show-ref'), file.read_bytes())
                result = subprocess.run(['bash', '-c', recipe(step)], cwd=repo, env=env,
                                        capture_output=True, text=True, timeout=5)
                assert result.returncode != 0, (tree, step, change, result.stdout)
                diagnostic = 'Restore the confirmed preview' if change.startswith('missing-') else 'Rollback context changed'
                assert diagnostic in result.stderr, (tree, step, change, result.stderr)
                after = (git('rev-parse', 'HEAD'), git('write-tree'), git('show-ref'), file.read_bytes())
                assert after == before, (tree, step, change, 'rollback mutated a different context')
                checks += 1
print(f'{checks} changed-context cases stopped without mutations')
PY
then test_pass; else test_fail "rollback accepted a changed or missing preview"; fi
    ;;

tool-policy)
# Tests tool policy RBAC for personas (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"



# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_get_tool_policy_function_exists() {
    test_case "get_tool_policy function exists"

    if grep -q "get_tool_policy()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "get_tool_policy function not found"
    fi
}

test_apply_tool_policy_function_exists() {
    test_case "apply_tool_policy function exists"

    if grep -q "apply_tool_policy()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "apply_tool_policy function not found"
    fi
}

test_tool_policy_env_var() {
    test_case "OCTOPUS_TOOL_POLICIES env var defaults to true"

    if grep -q 'OCTOPUS_TOOL_POLICIES.*true' "$ALL_SRC"; then
        test_pass
    else
        test_fail "OCTOPUS_TOOL_POLICIES default not true"
    fi
}

test_researcher_policy() {
    test_case "Researcher role gets read_search policy"

    local func_body
    func_body=$(sed -n '/^get_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "researcher.*read_search\|researcher.*)" && \
       echo "$func_body" | grep -q "read_search"; then
        test_pass
    else
        test_fail "Researcher not mapped to read_search"
    fi
}

test_implementer_policy() {
    test_case "Implementer role gets full policy"

    local func_body
    func_body=$(sed -n '/^get_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "implementer"; then
        test_pass
    else
        test_fail "Implementer not found in policy mapping"
    fi
}

test_code_reviewer_policy() {
    test_case "Code-reviewer role gets read_exec policy"

    local func_body
    func_body=$(sed -n '/^get_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "code-reviewer" && echo "$func_body" | grep -q "read_exec"; then
        test_pass
    else
        test_fail "Code-reviewer not mapped to read_exec"
    fi
}

test_synthesizer_policy() {
    test_case "Synthesizer role gets read_communicate policy"

    local func_body
    func_body=$(sed -n '/^get_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "synthesizer" && echo "$func_body" | grep -q "read_communicate"; then
        test_pass
    else
        test_fail "Synthesizer not mapped to read_communicate"
    fi
}

test_full_no_restriction() {
    test_case "Full policy adds no restriction text"

    local func_body
    func_body=$(sed -n '/^apply_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q 'full)'; then
        test_pass
    else
        test_fail "Full policy handling not found"
    fi
}

test_unknown_role_defaults_full() {
    test_case "Unknown role defaults to full policy"

    local func_body
    func_body=$(sed -n '/^get_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q '\*)' && echo "$func_body" | grep -q '"full"'; then
        test_pass
    else
        test_fail "Unknown role default not full"
    fi
}

test_env_var_disable() {
    test_case "OCTOPUS_TOOL_POLICIES=false disables policies"

    local func_body
    func_body=$(sed -n '/^apply_tool_policy()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "OCTOPUS_TOOL_POLICIES"; then
        test_pass
    else
        test_fail "Env var disable check not found"
    fi
}

test_policy_applied_in_persona() {
    test_case "Tool policy applied in apply_persona function"

    if grep -A 40 "apply_persona()" "$ALL_SRC" | grep -q "apply_tool_policy"; then
        test_pass
    else
        test_fail "apply_tool_policy not called in apply_persona"
    fi
}

test_config_yaml_documentation() {
    test_case "Tool policy documented in agents/config.yaml"

    if grep -q "tool_policy\|Tool Policy\|tool policy" "$PROJECT_ROOT/agents/config.yaml"; then
        test_pass
    else
        test_fail "Tool policy not documented in config.yaml"
    fi
}

test_dry_run_with_tool_policy() {
    test_case "Dry-run works with tool policy code"

    local output
    # shellcheck disable=SC2034
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run tests
test_get_tool_policy_function_exists
test_apply_tool_policy_function_exists
test_tool_policy_env_var
test_researcher_policy
test_implementer_policy
test_code_reviewer_policy
test_synthesizer_policy
test_full_no_restriction
test_unknown_role_defaults_full
test_env_var_disable
test_policy_applied_in_persona
test_config_yaml_documentation
test_dry_run_with_tool_policy

for scenario in advisor reviewer unknown disabled skipped; do
    test_case "roles without a persona preserve tool-policy behavior: $scenario"
    if (
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        get_persona_instruction() { printf ''; }
        # shellcheck disable=SC2034
        DISABLE_PERSONAS=false OCTOPUS_TOOL_POLICIES=true
        role=advisor skip=false expected='TOOL POLICY: You MUST NOT use Write, Edit, or Bash for modifications.'
        case "$scenario" in
            reviewer) role=code-reviewer; expected='TOOL POLICY: You MUST NOT use Write or Edit.' ;;
            unknown) role=fixture-unknown; expected='fixture task' ;;
            disabled)
                # shellcheck disable=SC2034
                OCTOPUS_TOOL_POLICIES=false
                expected='fixture task'
                ;;
            skipped) skip=true; expected='fixture task' ;;
        esac
        observed="$(apply_persona "$role" 'fixture task' "$skip" '')"
        if [[ "$expected" == 'fixture task' ]]; then
            [[ "$observed" == "$expected" ]]
        else
            [[ "$observed" == *"$expected"* && "$observed" == *'fixture task'* ]]
        fi
    ); then test_pass; else test_fail "$scenario policy mismatch"; fi
done

rm -f "$ALL_SRC"
    ;;

contract-eval-replay)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

test_case "every sanitized audit regression reaches its owning local contract"
replay="$("$PROJECT_ROOT/scripts/helpers/replay-contract-evals.sh")"
if jq -e '.total == 9 and .passed == 9 and .failed == 0 and all(.results[]; .matched)' <<< "$replay" >/dev/null; then
    test_pass
else
    test_fail "contract replay failed: $replay"
fi

test_case "fleet scoring rewards validated recall and preserves minority misses"
score_input="$TEST_TMP_DIR/score-input.json"
printf '%s\n' '{
  "schema_version": 1,
  "ground_truth_finding_ids": ["A", "B"],
  "runs": [
    {"strategy":"owner-verifier","latency_ms":1000,"tokens":100,"cost_usd":0.1,
     "findings":[
       {"id":"A","validated":true,"reviewers":["owner"],"included":true},
       {"id":"B","validated":true,"reviewers":["verifier"],"included":false}]},
    {"strategy":"large-council","latency_ms":3000,"tokens":500,"cost_usd":0.8,
     "findings":[
       {"id":"A","validated":true,"reviewers":["seat-1","seat-2"],"included":true},
       {"id":"C","validated":false,"reviewers":["seat-3"],"included":true}]}
  ]
}' > "$score_input"
score="$(python3 "$PROJECT_ROOT/scripts/helpers/score-review-fleet.py" "$score_input")"
if jq -e '
    (.strategies[] | select(.strategy=="owner-verifier") |
      .ground_truth_findings==2 and .unique_validated_findings==2 and
      .surfaced_validated_findings==1 and
      .unresolved_minority_findings==1 and .validated_finding_recall==0.5 and
      .total_tokens==100 and .total_cost_usd==0.1) and
    (.strategies[] | select(.strategy=="large-council") |
      .unique_validated_findings==1 and .surfaced_validated_findings==1 and
      .unresolved_minority_findings==0 and .validated_finding_recall==0.5 and
      .total_tokens==500 and .total_cost_usd==0.8)
  ' <<< "$score" >/dev/null; then
    test_pass
else
    test_fail "evidence-weighted fleet score mismatch: $score"
fi

test_case "invalid scorer input fails closed"
if printf '{"schema_version":1,"ground_truth_finding_ids":[],"runs":[]}' |
   python3 "$PROJECT_ROOT/scripts/helpers/score-review-fleet.py" >/dev/null 2>&1; then
    test_fail "invalid scorer schema was accepted"
else
    test_pass
fi

test_case "fleet scoring treats unavailable numeric metrics as zero"
score_input="$TEST_TMP_DIR/score-null-metrics.json"
printf '%s\n' '{
  "schema_version": 1,
  "ground_truth_finding_ids": ["A"],
  "runs": [
    {"strategy":"partial","latency_ms":null,"tokens":"n/a","cost_usd":null,"findings":[]}
  ]
}' > "$score_input"
if score="$(python3 "$PROJECT_ROOT/scripts/helpers/score-review-fleet.py" "$score_input")" &&
   jq -e '.strategies[0].median_latency_ms == 0 and .strategies[0].total_tokens == 0 and .strategies[0].total_cost_usd == 0' <<< "$score" >/dev/null; then
    test_pass
else
    test_fail "unavailable numeric metrics crashed or changed zero defaults"
fi

test_case "fleet scoring rejects malformed findings without a traceback"
score_input="$TEST_TMP_DIR/score-malformed-findings.json"
printf '%s\n' '{
  "schema_version": 1,
  "ground_truth_finding_ids": ["A"],
  "runs": [
    {"strategy":"partial","findings":{"id":"A","validated":true}}
  ]
}' > "$score_input"
score_error="$TEST_TMP_DIR/score-malformed-findings.err"
if python3 "$PROJECT_ROOT/scripts/helpers/score-review-fleet.py" "$score_input" > /dev/null 2> "$score_error"; then
    test_fail "malformed findings object was accepted"
elif grep -Fq 'Traceback' "$score_error"; then
    test_fail "malformed findings emitted a traceback: $(cat "$score_error")"
else
    test_pass
fi

test_case "fleet scoring rejects malformed reviewers without a traceback"
score_input="$TEST_TMP_DIR/score-malformed-reviewers.json"
printf '%s\n' '{
  "schema_version": 1,
  "ground_truth_finding_ids": ["A"],
  "runs": [
    {"strategy":"partial","findings":[{"id":"A","validated":true,"reviewers":null}]}
  ]
}' > "$score_input"
score_error="$TEST_TMP_DIR/score-malformed-reviewers.err"
if python3 "$PROJECT_ROOT/scripts/helpers/score-review-fleet.py" "$score_input" > /dev/null 2> "$score_error"; then
    test_fail "malformed reviewers value was accepted"
elif grep -Fq 'Traceback' "$score_error"; then
    test_fail "malformed reviewers emitted a traceback: $(cat "$score_error")"
else
    test_pass
fi
    ;;

    *) exit 2 ;;
esac

if [[ -n "$AFTER_ALL_HOOK" ]]; then
    eval "$AFTER_ALL_HOOK"
fi
{
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        for detail in "${FAILED_TESTS[@]}"; do printf 'failed\0%s\0' "$detail"; done
    fi
    if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
        for detail in "${SKIPPED_TESTS[@]}"; do printf 'skipped\0%s\0' "$detail"; done
    fi
} > "$SECTION_DIR/results"
