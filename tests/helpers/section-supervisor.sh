# shellcheck shell=bash
# Shared section supervisor for consolidated Bash unit test suites.
#
# Each suite sources this helper, calls `section_supervisor_run` with its suite
# name and section list when invoked normally, and dispatches individual
# `--section <name> <dir>` workers with `section_worker_init` /
# `section_worker_finish`.

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    local py_bin="${OCTO_SECTION_PYTHON:-python3}"
    "$py_bin" -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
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
        return None
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False, True
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0"), True
        env = darwin_env(pid)
        if env is None:
            return False, False
        return entry in env, True
    except OSError:
        return False, True


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs, False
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
        return procs, bool(procs)
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs, False
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs, bool(procs)


def scan_owned():
    procs, scan_ok = scan_procs()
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
        if not matched:
            tagged, tag_ok = has_tag(pid)
            if not tag_ok:
                scan_ok = False
            elif tagged:
                matched = True
        if matched:
            owned[pid] = pgid
    return owned, scan_ok


if mode == "term":
    owned, ok = scan_owned()
    # Signal descendants before the root worker so reparenting cannot outrun discovery.
    ordered = [item for item in owned.items() if item[0] != root]
    if root in owned:
        ordered.append((root, owned[root]))
    for pid, pgid in ordered:
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0 if ok else 2)

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    owned, _ = scan_owned()
    for pid, pgid in owned.items():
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
verified_clean = False
rem = {}
failed_scans = 0
while time.monotonic() < deadline:
    rem, ok = scan_owned()
    if ok and not rem:
        verified_clean = True
        break
    if not ok and not rem:
        failed_scans += 1
        if failed_scans >= 3:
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

if verified_clean:
    sys.exit(0)
if rem:
    sys.stderr.write(f"section cleanup timed out with remaining PIDs: {sorted(rem)}\n")
    sys.exit(3)
sys.stderr.write("section cleanup could not verify process discovery\n")
sys.exit(2)
PY_TREE
}

section_supervisor_run() {
    local suite_title="$1"
    shift

    local orig_pwd temp_base candidate_tmp
    orig_pwd="$(pwd -P)"
    _supervisor_suite_tmp=""
    _supervisor_framework_loaded=0
    section_pid=""
    section_tag=""
    _section_uncleaned_tags=()

    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0 kill_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            _section_signal_tree term "$target" 0 "$tag" || :
            kill -TERM "$target" 2>/dev/null || :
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
        _section_signal_tree kill "${target:-0}" 0 "$tag" || kill_rc=$?
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=""
        if [[ "$kill_rc" -eq 0 ]]; then
            section_tag=""
            return 0
        fi
        return "$kill_rc"
    }

    _cleanup_remaining_tags() {
        local leftover
        if [[ ${#_section_uncleaned_tags[@]} -gt 0 ]]; then
            for leftover in "${_section_uncleaned_tags[@]}"; do
                _section_signal_tree kill 0 0 "$leftover" || :
            done
            _section_uncleaned_tags=()
        fi
    }

    _remove_suite_tmp() {
        local dir="${1:-}" pass=0
        [[ -n "$dir" && -d "$dir" ]] || return 0
        if rm -rf -- "$dir" 2>/dev/null; then
            return 0
        fi
        # Restore owner rwx on restricted fixture directories (such as 0100
        # permission-boundary fixtures) without following symlinks.
        while [[ -d "$dir" && "$pass" -lt 8 ]]; do
            chmod u+rwx -- "$dir" 2>/dev/null || :
            find "$dir" -type d -exec chmod u+rwx {} + 2>/dev/null || :
            if rm -rf -- "$dir" 2>/dev/null; then
                return 0
            fi
            pass=$((pass + 1))
        done
        if [[ -d "$dir" ]]; then
            echo "WARNING: failed to remove suite temp directory: $dir" >&2
            return 1
        fi
        return 0
    }

    cleanup_suite() {
        local cleanup_sig=""
        # Keep the first signal observable if it arrives during normal EXIT
        # teardown; finish removing fixtures, then re-raise that signal.
        trap 'cleanup_sig=INT; trap "" INT TERM HUP' INT
        trap 'cleanup_sig=TERM; trap "" INT TERM HUP' TERM
        trap 'cleanup_sig=HUP; trap "" INT TERM HUP' HUP
        stop_section || :
        _cleanup_remaining_tags
        if [[ -n "${_supervisor_suite_tmp:-}" ]]; then
            _remove_suite_tmp "$_supervisor_suite_tmp" || :
        fi
        if [[ "${_supervisor_framework_loaded:-0}" -eq 1 ]] && declare -F cleanup_test_environment >/dev/null 2>&1; then
            cleanup_test_environment || :
        fi
        if [[ -n "$cleanup_sig" ]]; then
            trap - EXIT "$cleanup_sig"
            kill -"$cleanup_sig" $$
        fi
    }

    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section || :
        _cleanup_remaining_tags
        if [[ -n "${_supervisor_suite_tmp:-}" ]]; then
            _remove_suite_tmp "$_supervisor_suite_tmp" || :
        fi
        if [[ "${_supervisor_framework_loaded:-0}" -eq 1 ]] && declare -F cleanup_test_environment >/dev/null 2>&1; then
            cleanup_test_environment || :
        fi
        trap - EXIT "$sig"
        kill -"$sig" $$
    }

    # Register cleanup and signal handlers before creating the suite directory.
    # Because _supervisor_suite_tmp stays empty until we assign our own path
    # below, an early signal never deletes an inherited caller TEST_TMP_DIR.
    trap cleanup_suite EXIT
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP

    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    case "$temp_base" in
        /*) ;;
        *) temp_base="${orig_pwd%/}/$temp_base" ;;
    esac
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1

    candidate_tmp="${temp_base%/}/octopus-merged.$$.${RANDOM}.${RANDOM}"
    if [[ -e "$candidate_tmp" || -L "$candidate_tmp" ]]; then
        echo "ERROR: refusing to reuse existing suite temp path: $candidate_tmp" >&2
        exit 1
    fi
    _supervisor_suite_tmp="$candidate_tmp"
    if ! mkdir -- "$candidate_tmp"; then
        _supervisor_suite_tmp=""
        exit 1
    fi
    TEST_TMP_DIR="$candidate_tmp"

    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"
    _supervisor_framework_loaded=1
    # Restore the supervisor EXIT handler after test-framework.sh registers
    # cleanup_test_environment; cleanup_suite invokes cleanup_test_environment.
    trap cleanup_suite EXIT

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0 cleanup_rc=0
        local total passed failed skipped kind detail
        if [[ -n "${section_tag:-}" ]]; then
            _section_uncleaned_tags+=("$section_tag")
            section_tag=""
        fi
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Run the section worker in the supervisor's process group (no set -m) so
        # Ctrl-C, SIGTERM, and SIGHUP reach the supervisor and clean up both the
        # worker tree and its fixtures. Direct PID-only SIGKILL of the supervisor
        # bypasses shell traps by definition; to force-kill a direct run without
        # leaving workers behind, signal its process group (kill -KILL -- "-$pgid")
        # or run via tests/run-all-tests.sh / tests/helpers/run-ci-step.py.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=""
        stop_section || cleanup_rc=$?

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
        else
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
        fi

        if [[ "$cleanup_rc" -ne 0 ]]; then
            test_case "$name section cleanup"
            test_fail "Section cleanup could not verify owned processes exited (status $cleanup_rc)"
        fi
    }

    test_suite "$suite_title"
    local section_name
    for section_name in "$@"; do
        run_section "$section_name"
    done

    test_summary
    exit
}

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

section_worker_init() {
    if [[ $# -lt 3 || "$1" != --section ]]; then
        echo "ERROR: invalid section worker arguments" >&2
        exit 2
    fi
    # INT is inert when launched in the background without job control; SIGINT
    # teardown arrives via the supervisor's TERM signal.
    trap '_section_interrupt INT' INT
    trap '_section_interrupt TERM' TERM
    trap '_section_interrupt HUP' HUP

    # shellcheck disable=SC2034  # consumed by the sourcing suite's case dispatch
    SECTION_NAME="$2"
    SECTION_DIR="$3"
    export HOME="$SECTION_DIR/home"
    export TMPDIR="$SECTION_DIR/tmp"
    export WORKSPACE_DIR="$SECTION_DIR/workspace"
    export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
    export PYTHONDONTWRITEBYTECODE=1
    TEST_TMP_DIR="$SECTION_DIR/fixtures"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"
}

section_worker_finish() {
    if [[ -n "${AFTER_ALL_HOOK:-}" ]]; then
        eval "$AFTER_ALL_HOOK"
    fi
    {
        printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
        if [[ "$TESTS_FAILED" -gt 0 ]]; then
            local detail
            for detail in ${FAILED_TESTS[@]+"${FAILED_TESTS[@]}"}; do printf 'failed\0%s\0' "$detail"; done
        fi
        if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
            local detail
            for detail in ${SKIPPED_TESTS[@]+"${SKIPPED_TESTS[@]}"}; do printf 'skipped\0%s\0' "$detail"; done
        fi
    } > "$SECTION_DIR/results"
}
