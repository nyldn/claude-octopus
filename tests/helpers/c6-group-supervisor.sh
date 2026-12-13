# shellcheck shell=bash
# Shared process-group and temp-directory supervisor for consolidated C6 runtime suites.

_c6_suite_tmp=""
_c6_self_pgid=""
_c6_uncleaned_groups=()
group_pid=""
group_pgid=""
group_tag=""
group_state_file=""

octo_reap() {
    local mode="$1" root="${2:-0}" target_pgid="${3:-0}" tag="${4:-}" state_file="${5:-}"
    local py_bin="${OCTO_C6_REAPER_PYTHON:-${OCTO_C6_PYTHON:-python3}}"
    "$py_bin" -I -S - "$mode" "$root" "$target_pgid" "$tag" "$state_file" "$$" <<'OCTO_REAP_PY'
import ctypes
import errno
import json
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, pgid_s, tag, state_file, self_s = sys.argv[1:7]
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
        err_no = ctypes.get_errno()
        if err_no in (errno.ENOMEM, errno.EMFILE, errno.ENFILE):
            return None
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
    except OSError as exc:
        if exc.errno in (errno.EMFILE, errno.ENFILE, errno.ENOMEM):
            return False, False
        return False, True


def linux_proc_info(pid):
    try:
        with open(f"/proc/{pid}/stat", "rb") as handle:
            fields = handle.read().rsplit(b")", 1)[1].split()
        if fields[0] in (b"Z", b"X"):
            return None, True, False
        return (int(fields[1]), int(fields[2]), fields[19].decode("ascii")), True, False
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ESRCH):
            return None, True, False
        if exc.errno in (errno.EACCES, errno.EPERM):
            try:
                if os.stat(f"/proc/{pid}").st_uid != os.getuid():
                    return None, True, True
            except OSError as stat_exc:
                if stat_exc.errno in (errno.ENOENT, errno.ESRCH):
                    return None, True, False
        return None, False, False
    except (IndexError, ValueError, UnicodeDecodeError):
        return None, False, False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs, False, None, set()
        scan_ok = True
        unreadable = set()
        foreign_unreadable = set()
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            info, entry_ok, is_foreign = linux_proc_info(pid)
            if not entry_ok:
                scan_ok = False
                unreadable.add(pid)
            elif is_foreign:
                foreign_unreadable.add(pid)
            elif info is not None:
                procs[pid] = info
        return procs, scan_ok and bool(procs), unreadable, foreign_unreadable
    try:
        # Separate -o flags: BSD ps treats text after the first '=' as a header.
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat=", "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs, False, None, set()
    for line in out.splitlines():
        parts = line.split(None, 4)
        if len(parts) < 5 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]), parts[4].strip())
    return procs, bool(procs), set(), set()


def identity_matches(pid, expected_start):
    if expected_start is None:
        return False
    if sys.platform.startswith("linux"):
        info, _ok, _foreign = linux_proc_info(pid)
        return info is not None and info[2] == expected_start
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-p", str(pid), "-o", "stat=", "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.SubprocessError):
        return False
    parts = out.split(None, 1)
    return len(parts) == 2 and not parts[0].startswith("Z") and parts[1].strip() == expected_start


def load_state():
    leader_pid = root if root not in skip else 0
    leader_start = None
    retained = {}
    if state_file and os.path.isfile(state_file):
        try:
            with open(state_file, encoding="utf-8") as handle:
                data = json.load(handle)
            leader = data.get("leader")
            if isinstance(leader, list) and len(leader) == 2:
                lp, ls = leader
                if isinstance(lp, int) and lp not in skip and isinstance(ls, str) and ls:
                    if leader_pid in (0, lp):
                        leader_pid = lp
                        leader_start = ls
            raw_retained = data.get("retained")
            if isinstance(raw_retained, dict):
                for k, v in raw_retained.items():
                    if isinstance(k, str) and k.isdecimal() and isinstance(v, str) and v:
                        pid = int(k)
                        if pid not in skip:
                            retained[pid] = v
        except (OSError, ValueError, TypeError):
            pass
    return leader_pid, leader_start, retained


def save_state(leader_pid, leader_start, retained):
    if not state_file:
        return
    payload = {
        "leader": [leader_pid, leader_start] if (leader_pid and leader_start) else None,
        "retained": {str(pid): tok for pid, tok in sorted(retained.items()) if tok},
    }
    tmp_path = f"{state_file}.tmp.{os.getpid()}"
    try:
        with open(tmp_path, "w", encoding="utf-8") as handle:
            json.dump(payload, handle)
        os.replace(tmp_path, state_file)
    except OSError:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass


def safe_kill(pid, signum, expected_start):
    if pid in skip or expected_start is None:
        return
    if not identity_matches(pid, expected_start):
        return
    try:
        os.kill(pid, signum)
    except (ProcessLookupError, PermissionError):
        pass


def safe_killpg(pgid, signum, procs, owned, root_reused, scan_ok):
    if not scan_ok or pgid <= 1 or pgid == my_pgid:
        return
    if pgid == target_pgid and (root_reused or leader_start is None):
        return
    if pgid in procs and pgid not in owned:
        return
    if pgid in owned and not identity_matches(pgid, owned[pgid][1]):
        return
    members = [p for p, (_ppid, p_pgid, _st) in procs.items() if p_pgid == pgid]
    if not members or any(p not in owned for p in members):
        return
    try:
        os.killpg(pgid, signum)
    except (ProcessLookupError, PermissionError):
        pass


leader_pid, leader_start, retained_identities = load_state()
root_reused = False


def scan_owned(retained):
    global root_reused
    procs, scan_ok, unreadable, foreign_unreadable = scan_procs()
    owned = {}
    check_root = root if root not in skip else leader_pid
    if check_root in foreign_unreadable or target_pgid in foreign_unreadable:
        root_reused = True
        scan_ok = False
        if unreadable is not None:
            unreadable = unreadable | (foreign_unreadable & {check_root, target_pgid})
    if check_root not in skip and leader_start is not None and check_root in procs:
        _r_ppid, r_pgid, r_start = procs[check_root]
        if r_start != leader_start:
            root_reused = True
        else:
            owned[check_root] = (r_pgid, r_start)
    if (
        not root_reused
        and leader_start is not None
        and target_pgid > 1
        and target_pgid in procs
        and procs[target_pgid][2] != leader_start
    ):
        root_reused = True

    # Distinguish a leader confirmed gone from one whose stat could not be read.
    # Defer ownership inferred solely from numeric leader PID/PGID when the leader
    # is neither verified alive with our exact leader_start nor confirmed absent.
    root_verified_alive = check_root in owned
    root_confirmed_gone = (
        not root_verified_alive
        and not root_reused
        and check_root not in procs
        and unreadable is not None
        and check_root not in unreadable
        and target_pgid not in unreadable
        and scan_ok
    )
    leader_trustworthy = (
        not root_reused
        and leader_start is not None
        and (root_verified_alive or root_confirmed_gone)
    )

    for pid, (ppid, pgid, start_tok) in procs.items():
        if pid in skip:
            continue
        matched = False
        if pid in retained:
            if retained[pid] == start_tok:
                matched = True
            else:
                # PID was recycled by an unrelated process; forget the dead identity.
                del retained[pid]
        if (
            not matched
            and leader_trustworthy
            and target_pgid > 1
            and target_pgid != my_pgid
            and pgid == target_pgid
        ):
            if (
                sys.platform.startswith("linux")
                and leader_start.isdecimal()
                and start_tok.isdecimal()
                and int(start_tok) < int(leader_start)
            ):
                pass
            else:
                matched = True
        if (
            not matched
            and leader_trustworthy
            and check_root > 1
            and (check_root in owned or check_root not in procs)
        ):
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == check_root:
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
            owned[pid] = (pgid, start_tok)

    # Include any direct/indirect children of matched PIDs.
    children = {}
    for pid, (ppid, _pgid, _start_tok) in procs.items():
        children.setdefault(ppid, []).append(pid)
    stack = list(owned)
    while stack:
        parent = stack.pop()
        for child in children.get(parent, ()):
            if child not in skip and child not in owned and child in procs:
                owned[child] = (procs[child][1], procs[child][2])
                stack.append(child)

    for pid, (_pgid, start_tok) in owned.items():
        if start_tok is not None:
            retained[pid] = start_tok

    # Prune retained entries that are demonstrably gone when the scan succeeded.
    if scan_ok:
        for pid in list(retained):
            if pid not in procs or procs[pid][2] != retained[pid]:
                del retained[pid]

    return owned, procs, scan_ok


def confirmed_empty(retained):
    # One empty scan can miss a TERM handler that forks a tagged child after
    # /proc enumeration and exits before its own stat is read; rescan after a
    # brief settle so that handoff is caught before teardown is certified.
    time.sleep(0.02)
    rem, procs, ok = scan_owned(retained)
    return ok and not rem, rem, procs, ok


term_scan_ok = True

if mode == "stop" and root not in skip:
    owned, procs, ok = scan_owned(retained_identities)
    if not ok:
        term_scan_ok = False
    ordered = [item for item in owned.items() if item[0] != root]
    if root in owned:
        ordered.append((root, owned[root]))
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGTERM, procs, owned, root_reused, ok)
    for pid, (pgid, start_tok) in ordered:
        safe_kill(pid, signal.SIGTERM, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid:
            safe_killpg(pgid, signal.SIGTERM, procs, owned, root_reused, ok)
    # Stay inside run-ci-step.py's 0.5s TERM-to-KILL grace window.
    grace_deadline = time.monotonic() + 0.2
    while time.monotonic() < grace_deadline:
        rem_now, _procs_now, ok_now = scan_owned(retained_identities)
        if ok_now and not rem_now:
            if not term_scan_ok:
                break
            if confirmed_empty(retained_identities)[0]:
                sys.exit(0)
            continue
        time.sleep(0.02)

stopped = {}
for _ in range(30):
    found_new = False
    owned, procs, ok = scan_owned(retained_identities)
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGSTOP, procs, owned, root_reused, ok)
    for pid, (pgid, start_tok) in owned.items():
        if stopped.get(pid) != start_tok:
            found_new = True
            stopped[pid] = start_tok
            safe_kill(pid, signal.SIGSTOP, start_tok)
            if pid == pgid and pid not in skip and pgid != my_pgid:
                safe_killpg(pgid, signal.SIGSTOP, procs, owned, root_reused, ok)
    if not found_new:
        break
    time.sleep(0.005)

owned_now, procs_now, ok_now = scan_owned(retained_identities)
if target_pgid > 1 and target_pgid != my_pgid:
    safe_killpg(target_pgid, signal.SIGKILL, procs_now, owned_now, root_reused, ok_now)
for pid, (pgid, start_tok) in owned_now.items():
    if pid == pgid and pid not in skip and pgid != my_pgid:
        safe_killpg(pgid, signal.SIGKILL, procs_now, owned_now, root_reused, ok_now)
for pid, start_tok in stopped.items():
    safe_kill(pid, signal.SIGKILL, start_tok)
for pid, (_pgid, start_tok) in owned_now.items():
    safe_kill(pid, signal.SIGKILL, start_tok)

deadline = time.monotonic() + 2.0
verified_clean = False
rem = {}
failed_scans = 0
while time.monotonic() < deadline:
    rem, procs, ok = scan_owned(retained_identities)
    if ok and not rem:
        clean, rem, procs, ok = confirmed_empty(retained_identities)
        if clean:
            verified_clean = True
            break
    if not ok and not rem:
        failed_scans += 1
        if failed_scans >= 3:
            break
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGKILL, procs, rem, root_reused, ok)
    for pid, (pgid, start_tok) in rem.items():
        safe_kill(pid, signal.SIGKILL, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid:
            safe_killpg(pgid, signal.SIGKILL, procs, rem, root_reused, ok)
    time.sleep(0.01)

if rem:
    save_state(leader_pid, leader_start, retained_identities)
    sys.stderr.write(f"test group processes survived teardown: {sorted(rem)}\n")
    sys.exit(3)
if not verified_clean or not term_scan_ok:
    save_state(leader_pid, leader_start, retained_identities)
    sys.stderr.write("test group teardown could not verify process discovery\n")
    sys.exit(2)
sys.exit(0)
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

_c6_is_job() {
    local job
    for job in $(jobs -p 2>/dev/null || true); do
        [[ "$job" == "$1" ]] && return 0
    done
    return 1
}

stop_group() {
    local pid="${group_pid:-}" pgid="${group_pgid:-0}" tag="${group_tag:-}" state_file="${group_state_file:-}"
    local stop_rc=0
    if [[ -z "$pid" && ( -z "$pgid" || "$pgid" == "0" ) && -z "$tag" && -z "$state_file" ]]; then
        return 0
    fi
    if [[ -n "$pid" ]]; then
        octo_reap stop "$pid" "$pgid" "$tag" "$state_file" || stop_rc=$?
        if [[ "$stop_rc" -eq 0 ]]; then
            # A worker that has not yet published its identity is invisible to
            # the reaper. While it is our unreaped job its PID cannot be
            # recycled, so signal it directly, then reap anything it started.
            if _c6_is_job "$pid"; then
                kill -TERM "$pid" 2>/dev/null || :
            fi
            wait "$pid" 2>/dev/null || :
            octo_reap kill 0 "$pgid" "$tag" "$state_file" || stop_rc=$?
        fi
    else
        octo_reap kill 0 "$pgid" "$tag" "$state_file" || stop_rc=$?
    fi
    group_pid=""
    if [[ "$stop_rc" -eq 0 ]]; then
        if [[ -n "$state_file" ]]; then
            rm -f -- "$state_file" 2>/dev/null || :
        fi
        group_pgid=""
        group_tag=""
        group_state_file=""
        return 0
    fi
    printf 'warning: group %s teardown failed (status %d)\n' "${tag:-unknown}" "$stop_rc" >&2
    return "$stop_rc"
}

_c6_cleanup_uncleaned_groups() {
    local entry rest saved_pgid saved_tag saved_state retry_rc=0 rc=0
    local remaining=()
    if [[ ${#_c6_uncleaned_groups[@]} -gt 0 ]]; then
        for entry in "${_c6_uncleaned_groups[@]}"; do
            saved_pgid="${entry%%|*}"
            rest="${entry#*|}"
            saved_tag="${rest%%|*}"
            saved_state="${rest#*|}"
            retry_rc=0
            octo_reap kill 0 "${saved_pgid:-0}" "$saved_tag" "$saved_state" || retry_rc=$?
            if [[ "$retry_rc" -eq 0 ]]; then
                if [[ -n "$saved_state" ]]; then
                    rm -f -- "$saved_state" 2>/dev/null || :
                fi
            else
                rc=1
                remaining+=("$entry")
            fi
        done
        if [[ ${#remaining[@]} -gt 0 ]]; then
            _c6_uncleaned_groups=("${remaining[@]}")
        else
            _c6_uncleaned_groups=()
        fi
    fi
    return "$rc"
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
    if ! _c6_cleanup_uncleaned_groups; then
        cleanup_failed=1
    fi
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
    fi
    # wait may already have reaped the leader and cleared group_pid; the saved
    # PGID, tag and state file still let stop_group reap its descendants.
    stop_group || :
    _c6_cleanup_uncleaned_groups || :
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
    local pending_sig=""
    trap 'pending_sig=INT' INT
    trap 'pending_sig=TERM' TERM
    trap 'pending_sig=HUP' HUP
    if ! mkdir -m 700 -- "$candidate_tmp"; then
        trap 'interrupt_suite INT' INT
        trap 'interrupt_suite TERM' TERM
        trap 'interrupt_suite HUP' HUP
        if [[ -n "$pending_sig" ]]; then
            interrupt_suite "$pending_sig"
        fi
        exit 1
    fi
    _c6_suite_tmp="$candidate_tmp"
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    if [[ -n "$pending_sig" ]]; then
        interrupt_suite "$pending_sig"
    fi
    suite_tmp="$candidate_tmp"

    for octo_group in "$@"; do
        if [[ -n "${group_tag:-}" || -n "${group_pgid:-}" || -n "${group_state_file:-}" ]]; then
            _c6_uncleaned_groups+=("${group_pgid:-0}|${group_tag:-}|${group_state_file:-}")
            group_pgid=""
            group_tag=""
            group_state_file=""
        fi
        mkdir -p -- "$suite_tmp/$octo_group/tmp"
        group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
        group_state_file="$suite_tmp/.cleanup-state.${octo_group}.${RANDOM}.${RANDOM}.json"
        group_status=0
        cleanup_status=0
        set +e
        OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
            "$py_bin" -I -S - "$BASH" "$suite_script" "$octo_group" "$group_state_file" <<'OCTO_LAUNCH_PY' &
import json
import os
import signal
import subprocess
import sys

# Put each group worker in its own process group so signals and teardown can
# reap reparented or env-cleared descendants without hitting the suite parent.
try:
    os.setpgrp()
except OSError:
    pass
if os.getpgrp() != os.getpid():
    sys.stderr.write("ERROR: test group worker could not lead its own process group\n")
    sys.exit(1)
# Background lists start with SIGINT and SIGQUIT ignored, and Python ignores
# SIGPIPE; restore defaults so the Bash worker matches a direct launch.
for signum in (signal.SIGINT, signal.SIGQUIT, signal.SIGPIPE):
    signal.signal(signum, signal.SIG_DFL)

state_file = sys.argv[4]
my_pid = os.getpid()
start_tok = None
if sys.platform.startswith("linux"):
    try:
        with open("/proc/self/stat", "rb") as handle:
            start_tok = handle.read().rsplit(b")", 1)[1].split()[19].decode("ascii")
    except (OSError, IndexError, UnicodeDecodeError):
        start_tok = None
else:
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-p", str(my_pid), "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if out:
            start_tok = out
    except (OSError, subprocess.SubprocessError):
        start_tok = None

if not state_file or not start_tok:
    sys.stderr.write("ERROR: failed to determine worker process identity before launch\n")
    sys.exit(1)

tmp_path = f"{state_file}.tmp.{my_pid}"
try:
    with open(tmp_path, "w", encoding="utf-8") as handle:
        json.dump({"leader": [my_pid, start_tok], "retained": {str(my_pid): start_tok}}, handle)
    os.replace(tmp_path, state_file)
except OSError as exc:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    sys.stderr.write(f"ERROR: failed to persist worker process identity: {exc}\n")
    sys.exit(1)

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
