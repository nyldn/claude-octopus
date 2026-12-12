# shellcheck shell=bash
# Shared process-group and temp-directory supervisor for consolidated C9 suites.

_c9_suite_tmp=""
_c9_self_pgid=""
_c9_extra_cleanup_paths=()
_c9_uncleaned_groups=()
group_pid=""
group_pgid=""
group_tag=""
group_state_file=""
group_failures=0

_group_signal_tree() {
    local mode="$1" root="${2:-0}" target_pgid="${3:-0}" tag="${4:-}" state_file="${5:-}"
    local py_bin="${OCTO_C9_PYTHON:-python3}"
    "$py_bin" -I -S - "$mode" "$root" "$target_pgid" "$tag" "$state_file" "$$" <<'PY_TREE'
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
entry = f"OCTO_C9_GROUP_TAG={tag}".encode() if tag else b""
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
            return None, True
        return (int(fields[1]), int(fields[2]), fields[19].decode("ascii")), True
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ESRCH):
            return None, True
        if exc.errno in (errno.EACCES, errno.EPERM):
            try:
                if os.stat(f"/proc/{pid}").st_uid != os.getuid():
                    return None, True
            except OSError as stat_exc:
                if stat_exc.errno in (errno.ENOENT, errno.ESRCH):
                    return None, True
        return None, False
    except (IndexError, ValueError, UnicodeDecodeError):
        return None, False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs, False, None
        scan_ok = True
        unreadable = set()
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            info, entry_ok = linux_proc_info(pid)
            if not entry_ok:
                scan_ok = False
                unreadable.add(pid)
            elif info is not None:
                procs[pid] = info
        return procs, scan_ok and bool(procs), unreadable
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat=", "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs, False, None
    for line in out.splitlines():
        parts = line.split(None, 4)
        if len(parts) < 5 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]), parts[4].strip())
    return procs, bool(procs), set()


def identity_matches(pid, expected_start):
    if expected_start is None:
        return False
    if sys.platform.startswith("linux"):
        info, _ok = linux_proc_info(pid)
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
        return True
    payload = {
        "leader": [leader_pid, leader_start] if (leader_pid and leader_start) else None,
        "retained": {str(pid): tok for pid, tok in sorted(retained.items()) if tok},
    }
    tmp_path = f"{state_file}.tmp.{os.getpid()}"
    try:
        with open(tmp_path, "w", encoding="utf-8") as handle:
            json.dump(payload, handle)
        os.replace(tmp_path, state_file)
        return True
    except OSError as exc:
        sys.stderr.write(
            f"group cleanup failed to persist retry identities to {state_file}: {exc}\n"
        )
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        return False


def safe_kill(pid, signum, expected_start):
    if pid in skip or expected_start is None:
        return
    if not identity_matches(pid, expected_start):
        return
    try:
        os.kill(pid, signum)
    except (ProcessLookupError, PermissionError):
        pass


def safe_killpg(pgid, signum, procs, owned, leader_anchor_live, scan_ok):
    if not scan_ok or pgid <= 1 or pgid == my_pgid:
        return
    if pgid == target_pgid and not leader_anchor_live:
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
    procs, scan_ok, _unreadable = scan_procs()
    owned = {}
    check_root = root if root not in skip else leader_pid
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

    # Only treat target_pgid / check_root as an ownership anchor while the
    # verified group leader is still alive; once the leader exits and is reaped,
    # rely strictly on independently verified identities (OCTO_C9_GROUP_TAG or
    # previously retained (pid, start_token) pairs) so a reused PGID is never signaled.
    leader_anchor_live = not root_reused and leader_start is not None and check_root in owned

    for pid, (ppid, pgid, start_tok) in procs.items():
        if pid in skip:
            continue
        matched = False
        if pid in retained:
            if retained[pid] == start_tok:
                matched = True
            else:
                del retained[pid]
        if (
            not matched
            and leader_anchor_live
            and target_pgid > 1
            and target_pgid != my_pgid
            and pgid == target_pgid
        ):
            matched = True
        if not matched and leader_anchor_live and check_root > 1:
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

    if scan_ok:
        for pid in list(retained):
            if pid not in procs or procs[pid][2] != retained[pid]:
                del retained[pid]

    return owned, procs, scan_ok, leader_anchor_live


term_scan_ok = True

if mode == "stop" and root not in skip:
    owned, procs, ok, anchor_live = scan_owned(retained_identities)
    if not ok:
        term_scan_ok = False
    ordered = [item for item in owned.items() if item[0] != root]
    if root in owned:
        ordered.append((root, owned[root]))
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGTERM, procs, owned, anchor_live, ok)
    for pid, (pgid, start_tok) in ordered:
        safe_kill(pid, signal.SIGTERM, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid:
            safe_killpg(pgid, signal.SIGTERM, procs, owned, anchor_live, ok)
    # Stay within run-ci-step.py's 0.5s TERM-to-KILL grace window.
    grace_deadline = time.monotonic() + 0.2
    while time.monotonic() < grace_deadline:
        rem_now, _procs_now, ok_now, _anchor = scan_owned(retained_identities)
        if ok_now and not rem_now:
            if term_scan_ok:
                sys.exit(0)
            break
        time.sleep(0.02)

stopped = {}
for _ in range(30):
    found_new = False
    owned, procs, ok, anchor_live = scan_owned(retained_identities)
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGSTOP, procs, owned, anchor_live, ok)
    for pid, (pgid, start_tok) in owned.items():
        if stopped.get(pid) != start_tok:
            found_new = True
            stopped[pid] = start_tok
            safe_kill(pid, signal.SIGSTOP, start_tok)
            if pid == pgid and pid not in skip and pgid != my_pgid:
                safe_killpg(pgid, signal.SIGSTOP, procs, owned, anchor_live, ok)
    if not found_new:
        break
    time.sleep(0.005)

owned_now, procs_now, ok_now, anchor_now = scan_owned(retained_identities)
if target_pgid > 1 and target_pgid != my_pgid:
    safe_killpg(target_pgid, signal.SIGKILL, procs_now, owned_now, anchor_now, ok_now)
for pid, (pgid, start_tok) in owned_now.items():
    if pid == pgid and pid not in skip and pgid != my_pgid:
        safe_killpg(pgid, signal.SIGKILL, procs_now, owned_now, anchor_now, ok_now)
for pid, start_tok in stopped.items():
    safe_kill(pid, signal.SIGKILL, start_tok)
for pid, (_pgid, start_tok) in owned_now.items():
    safe_kill(pid, signal.SIGKILL, start_tok)

deadline = time.monotonic() + 2.0
verified_clean = False
rem = {}
failed_scans = 0
while time.monotonic() < deadline:
    rem, procs, ok, anchor_live = scan_owned(retained_identities)
    if ok and not rem:
        verified_clean = True
        break
    if not ok and not rem:
        failed_scans += 1
        if failed_scans >= 3:
            break
    if target_pgid > 1 and target_pgid != my_pgid:
        safe_killpg(target_pgid, signal.SIGKILL, procs, rem, anchor_live, ok)
    for pid, (pgid, start_tok) in rem.items():
        safe_kill(pid, signal.SIGKILL, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid:
            safe_killpg(pgid, signal.SIGKILL, procs, rem, anchor_live, ok)
    time.sleep(0.01)

if rem:
    persisted = save_state(leader_pid, leader_start, retained_identities)
    sys.stderr.write(f"group cleanup timed out with remaining PIDs: {sorted(rem)}\n")
    sys.exit(3 if persisted else 4)
if not verified_clean or not term_scan_ok:
    persisted = save_state(leader_pid, leader_start, retained_identities)
    sys.stderr.write("group cleanup could not verify process discovery\n")
    sys.exit(2 if persisted else 4)
sys.exit(0)
PY_TREE
}

c9_register_extra_cleanup() {
    _c9_extra_cleanup_paths+=("$1")
}

_c9_remove_dir() {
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
    local target="${group_pid:-}" pgid="${group_pgid:-0}" tag="${group_tag:-}" state_file="${group_state_file:-}"
    local stop_rc=0
    if [[ -z "$target" && ( -z "$pgid" || "$pgid" == "0" ) && -z "$tag" && -z "$state_file" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        _group_signal_tree stop "$target" "$pgid" "$tag" "$state_file" || stop_rc=$?
        if [[ "$stop_rc" -eq 0 ]]; then
            wait "$target" 2>/dev/null || :
        fi
    else
        _group_signal_tree kill 0 "$pgid" "$tag" "$state_file" || stop_rc=$?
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
    if [[ "$stop_rc" -eq 4 ]]; then
        _c9_unverified_cleanup=1
    fi
    return "$stop_rc"
}

_c9_cleanup_uncleaned_groups() {
    local entry rest saved_pgid saved_tag saved_state retry_rc=0 rc=0
    local remaining=()
    if [[ ${#_c9_uncleaned_groups[@]} -gt 0 ]]; then
        for entry in "${_c9_uncleaned_groups[@]}"; do
            saved_pgid="${entry%%|*}"
            rest="${entry#*|}"
            saved_tag="${rest%%|*}"
            saved_state="${rest#*|}"
            retry_rc=0
            _group_signal_tree kill 0 "${saved_pgid:-0}" "$saved_tag" "$saved_state" || retry_rc=$?
            if [[ "$retry_rc" -eq 4 ]]; then
                _c9_unverified_cleanup=1
            fi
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
            _c9_uncleaned_groups=("${remaining[@]}")
        else
            _c9_uncleaned_groups=()
        fi
    fi
    if [[ "${_c9_unverified_cleanup:-0}" -ne 0 ]]; then
        rc=1
    fi
    return "$rc"
}

_c9_cleanup_extra_paths() {
    local extra rc=0 remaining=()
    if [[ ${#_c9_extra_cleanup_paths[@]} -gt 0 ]]; then
        for extra in "${_c9_extra_cleanup_paths[@]}"; do
            if [[ -d "$extra" && ! -L "$extra" ]]; then
                _c9_remove_dir "$extra" || rc=1
            elif [[ -e "$extra" || -L "$extra" ]]; then
                if ! rm -f -- "$extra" 2>/dev/null || [[ -e "$extra" || -L "$extra" ]]; then
                    printf 'warning: failed to remove registered cleanup path: %s\n' "$extra" >&2
                    rc=1
                fi
            fi
            if [[ -e "$extra" || -L "$extra" ]]; then
                remaining+=("$extra")
            fi
        done
        if [[ ${#remaining[@]} -gt 0 ]]; then
            _c9_extra_cleanup_paths=("${remaining[@]}")
        else
            _c9_extra_cleanup_paths=()
        fi
    fi
    return "$rc"
}

cleanup_suite() {
    local exit_rc=$?
    local cleanup_sig="" cleanup_failed=0
    set +m 2>/dev/null || :
    # Keep the first cancellation signal observable during normal EXIT cleanup.
    trap 'cleanup_sig=INT; trap "" INT TERM HUP' INT
    trap 'cleanup_sig=TERM; trap "" INT TERM HUP' TERM
    trap 'cleanup_sig=HUP; trap "" INT TERM HUP' HUP
    if ! stop_group; then
        printf 'warning: group teardown did not confirm clean exit\n' >&2
        cleanup_failed=1
    fi
    if ! _c9_cleanup_uncleaned_groups; then
        cleanup_failed=1
    fi
    if ! _c9_cleanup_extra_paths; then
        cleanup_failed=1
    fi
    if [[ -n "${_c9_suite_tmp:-}" ]]; then
        _c9_remove_dir "$_c9_suite_tmp" || cleanup_failed=1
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
    local sig="$1" stop_rc=0
    trap '' INT TERM HUP
    set +m 2>/dev/null || :
    if [[ -z "${group_pid:-}" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        if [[ -n "$group_pid" && -z "${group_pgid:-}" ]]; then
            group_pgid="$group_pid"
        fi
    fi
    stop_group || stop_rc=$?
    if [[ "$stop_rc" -ne 0 ]]; then
        printf 'warning: group teardown failed during %s (status %d)\n' "$sig" "$stop_rc" >&2
    fi
    _c9_cleanup_uncleaned_groups || :
    _c9_cleanup_extra_paths || :
    if [[ -n "${_c9_suite_tmp:-}" ]]; then
        _c9_remove_dir "$_c9_suite_tmp" || :
    fi
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

prepare_group() {
    local group="$suite_tmp/$1"
    local py_bin="${OCTO_C9_PYTHON:-python3}"
    if [[ -n "${group_state_file:-}" ]]; then
        "$py_bin" -I -S - "$group_state_file" <<'PY_RECORD_LEADER' || return 1
import json
import os
import subprocess
import sys

state_file = sys.argv[1]
leader_pid = os.getpgrp()
start_tok = None
if sys.platform.startswith("linux"):
    try:
        with open(f"/proc/{leader_pid}/stat", "rb") as handle:
            start_tok = handle.read().rsplit(b")", 1)[1].split()[19].decode("ascii")
    except (OSError, IndexError, UnicodeDecodeError):
        start_tok = None
else:
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-p", str(leader_pid), "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if out:
            start_tok = out
    except (OSError, subprocess.SubprocessError):
        start_tok = None

if not start_tok:
    sys.exit(1)

tmp_path = f"{state_file}.tmp.{os.getpid()}"
with open(tmp_path, "w", encoding="utf-8") as handle:
    json.dump({"leader": [leader_pid, start_tok], "retained": {str(leader_pid): start_tok}}, handle)
os.replace(tmp_path, state_file)
PY_RECORD_LEADER
    fi
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

c9_begin_group() {
    local name="$1"
    if [[ -n "${group_tag:-}" || -n "${group_pgid:-}" || -n "${group_state_file:-}" ]]; then
        _c9_uncleaned_groups+=("${group_pgid:-0}|${group_tag:-}|${group_state_file:-}")
        group_pgid=""
        group_tag=""
        group_state_file=""
    fi
    group_tag="$$.${name}.${RANDOM}.$(date +%s)"
    group_state_file="$suite_tmp/.cleanup-state.${name}.${RANDOM}.${RANDOM}.json"
    group_pid=""
    group_pgid=""
}

c9_finish_group() {
    local name="$1" pid="$2"
    local group_status=0 cleanup_status=0 extra_status=0
    group_pid="$pid"
    group_pgid="$pid"
    wait "$group_pid" || group_status=$?
    group_pid=""
    stop_group || cleanup_status=$?
    _c9_cleanup_extra_paths || extra_status=$?
    if (( cleanup_status == 0 && extra_status != 0 )); then
        cleanup_status="$extra_status"
    fi
    record_group "$name" "$group_status" "$cleanup_status"
}

record_group() {
    local name="$1" status="$2" cleanup_status="${3:-0}"
    if (( status == 130 )); then
        interrupt_suite INT
    fi
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
    if (( cleanup_status != 0 )); then
        printf 'Test group %s cleanup failed (status %d)\n' "$name" "$cleanup_status" >&2
        group_failures=$((group_failures + 1))
    fi
}

c9_supervisor_init() {
    local orig_pwd temp_base candidate_tmp pending_sig=""
    orig_pwd="$(pwd -P)"
    _c9_self_pgid="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]' || true)"
    _c9_suite_tmp=""
    suite_tmp=""
    _c9_unverified_cleanup=0

    # Register cleanup and signal handlers before creating the suite directory.
    # Defer cancellation across mkdir so _c9_suite_tmp is recorded only after
    # acquiring ownership of the newly created directory.
    trap cleanup_suite EXIT
    trap 'pending_sig=INT' INT
    trap 'pending_sig=TERM' TERM
    trap 'pending_sig=HUP' HUP

    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    case "$temp_base" in
        /*) ;;
        *) temp_base="${orig_pwd%/}/$temp_base" ;;
    esac
    if ! mkdir -p -- "$temp_base"; then
        trap 'interrupt_suite INT' INT
        trap 'interrupt_suite TERM' TERM
        trap 'interrupt_suite HUP' HUP
        if [[ -n "$pending_sig" ]]; then
            interrupt_suite "$pending_sig"
        fi
        exit 1
    fi
    if ! temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)"; then
        trap 'interrupt_suite INT' INT
        trap 'interrupt_suite TERM' TERM
        trap 'interrupt_suite HUP' HUP
        if [[ -n "$pending_sig" ]]; then
            interrupt_suite "$pending_sig"
        fi
        exit 1
    fi

    candidate_tmp="${temp_base%/}/octo-suite.$$.${RANDOM}.${RANDOM}"
    if [[ -e "$candidate_tmp" || -L "$candidate_tmp" ]]; then
        printf 'ERROR: refusing to reuse existing suite temp path: %s\n' "$candidate_tmp" >&2
        trap 'interrupt_suite INT' INT
        trap 'interrupt_suite TERM' TERM
        trap 'interrupt_suite HUP' HUP
        if [[ -n "$pending_sig" ]]; then
            interrupt_suite "$pending_sig"
        fi
        exit 1
    fi
    if ! mkdir -m 700 -- "$candidate_tmp"; then
        trap 'interrupt_suite INT' INT
        trap 'interrupt_suite TERM' TERM
        trap 'interrupt_suite HUP' HUP
        if [[ -n "$pending_sig" ]]; then
            interrupt_suite "$pending_sig"
        fi
        exit 1
    fi
    _c9_suite_tmp="$candidate_tmp"
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    if [[ -n "$pending_sig" ]]; then
        interrupt_suite "$pending_sig"
    fi
    suite_tmp="$candidate_tmp"

    export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
    unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
    unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY OPENROUTER_API_KEY
}
