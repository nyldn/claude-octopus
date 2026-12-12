# shellcheck shell=bash
# Shared process-group and temp-directory supervisor for consolidated C6 runtime suites.

_c6_suite_tmp=""
_c6_self_pgid=""
_c6_uncleaned_groups=()
group_pid=""
group_pgid=""
group_tag=""

octo_reap() {
    local mode="$1" root="${2:-0}" target_pgid="${3:-0}" tag="${4:-}" pid_file="${5:-}"
    local py_bin="${OCTO_C6_REAPER_PYTHON:-${OCTO_C6_PYTHON:-python3}}"
    "$py_bin" -I - "$mode" "$root" "$target_pgid" "$tag" "$pid_file" "$$" <<'OCTO_REAP_PY'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, pgid_s, tag, pid_file, self_s = sys.argv[1:7]
root = int(root_s) if root_s.isdigit() else 0
target_pgid = int(pgid_s) if pgid_s.isdigit() else 0
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_GROUP_TAG={tag}".encode() if tag else b""
skip = {0, 1, self_pid, os.getpid()}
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
        mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return None
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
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
                if fields[0] in (b"Z", b"X"):
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs, bool(procs)
    try:
        # Separate -o flags: BSD ps treats text after the first '=' as a header.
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


def load_retained():
    retained = set()
    if pid_file and os.path.isfile(pid_file):
        try:
            with open(pid_file, encoding="utf-8") as handle:
                for token in handle.read().split():
                    if token.isdecimal():
                        pid = int(token)
                        if pid not in skip:
                            retained.add(pid)
        except OSError:
            pass
    return retained


def scan_owned(retained):
    procs, scan_ok = scan_procs()
    owned = {}
    if root not in skip and root in procs:
        owned[root] = procs[root][1]
    elif root not in skip and not procs:
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid in skip:
            continue
        matched = False
        if target_pgid > 1 and target_pgid != my_pgid and pgid == target_pgid:
            matched = True
        if not matched and pid in retained:
            matched = True
        if not matched and root > 1:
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
    # Include any direct/indirect children of matched PIDs.
    children = {}
    for pid, (ppid, _pgid) in procs.items():
        children.setdefault(ppid, []).append(pid)
    stack = list(owned)
    while stack:
        parent = stack.pop()
        for child in children.get(parent, ()):
            if child not in skip and child not in owned and child in procs:
                owned[child] = procs[child][1]
                stack.append(child)
    return owned, scan_ok


retained_pids = load_retained()

if mode == "TERM":
    owned, ok = scan_owned(retained_pids)
    if pid_file and owned:
        try:
            with open(pid_file, "w", encoding="utf-8") as handle:
                for pid in sorted(owned):
                    handle.write(f"{pid}\n")
        except OSError:
            pass
    ordered = [item for item in owned.items() if item[0] != root]
    if root in owned:
        ordered.append((root, owned[root]))
    if target_pgid > 1 and target_pgid != my_pgid:
        try:
            os.killpg(target_pgid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
    for pid, pgid in ordered:
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid not in skip and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0 if ok else 2)

stopped = set()
groups = set()
if target_pgid > 1 and target_pgid != my_pgid:
    groups.add(target_pgid)
    try:
        os.killpg(target_pgid, signal.SIGSTOP)
    except (ProcessLookupError, PermissionError):
        pass

for _ in range(30):
    found_new = False
    owned, _ = scan_owned(retained_pids)
    for pid, pgid in owned.items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid not in skip and pgid != my_pgid:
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
    rem, ok = scan_owned(retained_pids)
    if ok and not rem:
        verified_clean = True
        break
    if not ok and not rem:
        failed_scans += 1
        if failed_scans >= 3:
            break
    for pgid in groups:
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid not in skip and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)

if verified_clean:
    sys.exit(0)
if rem:
    sys.stderr.write(f"test group processes survived teardown: {sorted(rem)}\n")
    sys.exit(3)
sys.stderr.write("test group teardown could not verify process discovery\n")
sys.exit(2)
OCTO_REAP_PY
}

_c6_remove_dir() {
    local dir="${1:-}" pass=0
    [[ -n "$dir" && -d "$dir" ]] || return 0
    if rm -rf -- "$dir" 2>/dev/null; then
        return 0
    fi
    while [[ -d "$dir" && "$pass" -lt 8 ]]; do
        chmod u+rwx -- "$dir" 2>/dev/null || :
        find "$dir" -type d -exec chmod u+rwx {} + 2>/dev/null || :
        if rm -rf -- "$dir" 2>/dev/null; then
            return 0
        fi
        pass=$((pass + 1))
    done
    if [[ -d "$dir" ]]; then
        printf 'warning: failed to remove suite temp directory: %s\n' "$dir" >&2
        return 1
    fi
    return 0
}

stop_group() {
    local pid="${group_pid:-}" pgid="${group_pgid:-0}" tag="${group_tag:-}"
    local tries=0 state="" ps_rc=0 kill_rc=0 pid_file=""
    if [[ -z "$pid" && ( -z "$pgid" || "$pgid" == "0" ) && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "${_c6_suite_tmp:-}" && -d "$_c6_suite_tmp" ]]; then
        pid_file="$_c6_suite_tmp/.cleanup-pids.${RANDOM}"
    fi
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$pgid" "$tag" "$pid_file" || :
        if [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "$$" && "$pgid" != "${_c6_self_pgid:-0}" ]]; then
            kill -TERM -- "-$pgid" 2>/dev/null || :
        fi
        kill -TERM "$pid" 2>/dev/null || :
        # Stay inside run-ci-step.py's 0.5s TERM-to-KILL grace window.
        while [[ "$tries" -lt 10 ]]; do
            ps_rc=0
            state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
            if [[ "$ps_rc" -ne 0 ]]; then
                if ! kill -0 "$pid" 2>/dev/null; then
                    break
                fi
            elif [[ -z "$state" || "$state" == Z* ]]; then
                break
            fi
            sleep 0.02
            tries=$((tries + 1))
        done
    fi
    octo_reap KILL "${pid:-0}" "$pgid" "$tag" "$pid_file" || kill_rc=$?
    if [[ -n "$pid_file" ]]; then
        rm -f -- "$pid_file" 2>/dev/null || :
    fi
    if [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "$$" && "$pgid" != "${_c6_self_pgid:-0}" ]]; then
        kill -KILL -- "-$pgid" 2>/dev/null || :
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=""
    if [[ "$kill_rc" -eq 0 ]]; then
        group_pgid=""
        group_tag=""
        return 0
    fi
    printf 'warning: group %s teardown failed (status %d)\n' "${tag:-unknown}" "$kill_rc" >&2
    return "$kill_rc"
}

_c6_cleanup_uncleaned_groups() {
    local entry saved_pgid saved_tag
    if [[ ${#_c6_uncleaned_groups[@]} -gt 0 ]]; then
        for entry in "${_c6_uncleaned_groups[@]}"; do
            saved_pgid="${entry%%|*}"
            saved_tag="${entry#*|}"
            octo_reap KILL 0 "${saved_pgid:-0}" "$saved_tag" "" || :
        done
        _c6_uncleaned_groups=()
    fi
}

cleanup_suite() {
    local exit_rc=$?
    local cleanup_sig="" cleanup_failed=0
    trap 'cleanup_sig=INT; trap "" INT TERM HUP' INT
    trap 'cleanup_sig=TERM; trap "" INT TERM HUP' TERM
    trap 'cleanup_sig=HUP; trap "" INT TERM HUP' HUP
    if ! stop_group; then
        cleanup_failed=1
    fi
    _c6_cleanup_uncleaned_groups
    if [[ -n "${_c6_suite_tmp:-}" ]]; then
        _c6_remove_dir "$_c6_suite_tmp" || cleanup_failed=1
    fi
    if [[ -n "$cleanup_sig" ]]; then
        trap - EXIT "$cleanup_sig"
        kill -s "$cleanup_sig" "$$"
    fi
    if (( cleanup_failed != 0 && exit_rc == 0 )); then
        trap - EXIT
        exit 1
    fi
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p 2>/dev/null || true); do
            group_pid="$pid"
            if [[ -z "${group_pgid:-}" ]]; then
                group_pgid="$pid"
            fi
            stop_group || :
        done
    else
        stop_group || :
    fi
    _c6_cleanup_uncleaned_groups
    if [[ -n "${_c6_suite_tmp:-}" ]]; then
        _c6_remove_dir "$_c6_suite_tmp" || :
    fi
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

c6_run_suite_groups() {
    local suite_script="$1"
    shift
    local orig_pwd temp_base candidate_tmp suite_tmp=""
    local octo_group group_status=0 cleanup_status=0 group_failures=0 failed_groups=""
    local py_bin="${OCTO_C6_PYTHON:-python3}"

    orig_pwd="$(pwd -P)"
    _c6_self_pgid="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]' || true)"
    case "$suite_script" in
        /*) ;;
        *) suite_script="${orig_pwd%/}/$suite_script" ;;
    esac
    suite_script="$(CDPATH='' cd -P -- "${suite_script%/*}" && pwd -P)/${suite_script##*/}"

    _c6_suite_tmp=""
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

    candidate_tmp="${temp_base%/}/octo-suite.$$.${RANDOM}.${RANDOM}"
    if [[ -e "$candidate_tmp" || -L "$candidate_tmp" ]]; then
        printf 'ERROR: refusing to reuse existing suite temp path: %s\n' "$candidate_tmp" >&2
        exit 1
    fi
    _c6_suite_tmp="$candidate_tmp"
    if ! mkdir -- "$candidate_tmp"; then
        _c6_suite_tmp=""
        exit 1
    fi
    suite_tmp="$candidate_tmp"

    for octo_group in "$@"; do
        if [[ -n "${group_tag:-}" || -n "${group_pgid:-}" ]]; then
            _c6_uncleaned_groups+=("${group_pgid:-0}|${group_tag:-}")
            group_pgid=""
            group_tag=""
        fi
        mkdir -p -- "$suite_tmp/$octo_group/tmp"
        group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
        group_status=0
        cleanup_status=0
        set +e
        OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
            "$py_bin" -I - "$BASH" "$suite_script" "$octo_group" <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Put each group worker in its own process group so signals and teardown can
# reap reparented or env-cleared descendants without hitting the suite parent.
try:
    os.setpgrp()
except OSError:
    pass
# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
devnull = os.open(os.devnull, os.O_RDONLY)
os.dup2(devnull, 0)
if devnull > 2:
    os.close(devnull)
for fd_dir in ("/proc/self/fd", "/dev/fd"):
    if os.path.isdir(fd_dir):
        for name in os.listdir(fd_dir):
            if name.isdecimal():
                fd = int(name)
                if fd > 2:
                    try:
                        os.close(fd)
                    except OSError:
                        pass
        break
else:
    os.closerange(3, 1024)
for var in (
    "TEST_TMP_DIR",
    "CDPATH",
    "GIT_DIR",
    "GIT_INDEX_FILE",
    "GIT_WORK_TREE",
    "GIT_COMMON_DIR",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_PREFIX",
    "GIT_CONFIG_PARAMETERS",
    "GIT_CONFIG_COUNT",
):
    os.environ.pop(var, None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
        group_pid=$!
        group_pgid=$group_pid
        wait "$group_pid" || group_status=$?
        group_pid=""
        stop_group || cleanup_status=$?
        set -e
        if (( group_status == 130 )); then
            interrupt_suite INT
        fi
        if (( group_status != 0 || cleanup_status != 0 )); then
            group_failures=$((group_failures + 1))
            if (( group_status != 0 && cleanup_status != 0 )); then
                failed_groups="$failed_groups $octo_group($group_status,cleanup=$cleanup_status)"
            elif (( cleanup_status != 0 )); then
                failed_groups="$failed_groups $octo_group(cleanup=$cleanup_status)"
            else
                failed_groups="$failed_groups $octo_group($group_status)"
            fi
        fi
    done

    if (( group_failures > 0 )); then
        printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
        exit 1
    fi
    printf '\nAll %d test groups passed.\n' "$#"
}
