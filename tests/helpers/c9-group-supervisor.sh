# shellcheck shell=bash
# Shared process-group and temp-directory supervisor for consolidated C9 suites.

_c9_suite_tmp=""
_c9_self_pgid=""
_c9_extra_cleanup_paths=()
_c9_uncleaned_groups=()
group_pid=""
group_pgid=""
group_tag=""
group_failures=0

_group_signal_tree() {
    local mode="$1" root="${2:-0}" target_pgid="${3:-0}" tag="${4:-}"
    local py_bin="${OCTO_C9_PYTHON:-python3}"
    "$py_bin" -I - "$mode" "$root" "$target_pgid" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, pgid_s, tag, self_s = sys.argv[1:6]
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


def linux_proc_info(pid):
    try:
        with open(f"/proc/{pid}/stat", "rb") as handle:
            fields = handle.read().rsplit(b")", 1)[1].split()
        if fields[0] in (b"Z", b"X"):
            return None
        return int(fields[1]), int(fields[2]), fields[19]
    except (OSError, IndexError, ValueError):
        return None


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
            info = linux_proc_info(pid)
            if info is not None:
                procs[pid] = info
        return procs, bool(procs)
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat=", "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs, False
    for line in out.splitlines():
        parts = line.split(None, 4)
        if len(parts) < 5 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]), parts[4].strip())
    return procs, bool(procs)


def identity_matches(pid, expected_start):
    if expected_start is None:
        return True
    if sys.platform.startswith("linux"):
        info = linux_proc_info(pid)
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


def safe_kill(pid, signum, expected_start=None):
    if pid in skip:
        return
    if expected_start is not None and not identity_matches(pid, expected_start):
        return
    try:
        os.kill(pid, signum)
    except (ProcessLookupError, PermissionError):
        pass


def scan_owned(retained):
    procs, scan_ok = scan_procs()
    owned = {}
    if root not in skip and root in procs:
        _ppid, pgid, start_tok = procs[root]
        owned[root] = (pgid, start_tok)
    elif root not in skip and not procs:
        try:
            os.kill(root, 0)
            owned[root] = (os.getpgid(root), None)
        except OSError:
            pass
    for pid, (ppid, pgid, start_tok) in procs.items():
        if pid in skip:
            continue
        matched = False
        if target_pgid > 1 and target_pgid != my_pgid and pgid == target_pgid:
            matched = True
        if not matched and pid in retained and retained[pid] == start_tok:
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
    return owned, scan_ok


retained_identities = {}
term_scan_ok = True

if mode == "stop" and root not in skip:
    owned, ok = scan_owned(retained_identities)
    if not ok:
        term_scan_ok = False
    ordered = [item for item in owned.items() if item[0] != root]
    if root in owned:
        ordered.append((root, owned[root]))
    if target_pgid > 1 and target_pgid != my_pgid:
        try:
            os.killpg(target_pgid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
    for pid, (pgid, start_tok) in ordered:
        safe_kill(pid, signal.SIGTERM, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid and identity_matches(pid, start_tok):
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    # Stay within run-ci-step.py's 0.5s TERM-to-KILL grace window.
    grace_deadline = time.monotonic() + 0.2
    while time.monotonic() < grace_deadline:
        rem_now, ok_now = scan_owned(retained_identities)
        if ok_now and not rem_now:
            if term_scan_ok:
                sys.exit(0)
            break
        time.sleep(0.02)

stopped = {}
groups = set()
if target_pgid > 1 and target_pgid != my_pgid:
    groups.add(target_pgid)
    try:
        os.killpg(target_pgid, signal.SIGSTOP)
    except (ProcessLookupError, PermissionError):
        pass

for _ in range(30):
    found_new = False
    owned, _ = scan_owned(retained_identities)
    for pid, (pgid, start_tok) in owned.items():
        if stopped.get(pid) != start_tok:
            found_new = True
            stopped[pid] = start_tok
            safe_kill(pid, signal.SIGSTOP, start_tok)
            if pid == pgid and pid not in skip and pgid != my_pgid and identity_matches(pid, start_tok):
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
for pid, start_tok in stopped.items():
    safe_kill(pid, signal.SIGKILL, start_tok)

deadline = time.monotonic() + 2.0
verified_clean = False
rem = {}
failed_scans = 0
while time.monotonic() < deadline:
    rem, ok = scan_owned(retained_identities)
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
    for pid, (pgid, start_tok) in rem.items():
        safe_kill(pid, signal.SIGKILL, start_tok)
        if pid == pgid and pid not in skip and pgid != my_pgid and identity_matches(pid, start_tok):
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)

if rem:
    sys.stderr.write(f"group cleanup timed out with remaining PIDs: {sorted(rem)}\n")
    sys.exit(3)
if not verified_clean or not term_scan_ok:
    sys.stderr.write("group cleanup could not verify process discovery\n")
    sys.exit(2)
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
    local target="${group_pid:-}" pgid="${group_pgid:-0}" tag="${group_tag:-}"
    local stop_rc=0
    if [[ -z "$target" && ( -z "$pgid" || "$pgid" == "0" ) && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        _group_signal_tree stop "$target" "$pgid" "$tag" || stop_rc=$?
    else
        _group_signal_tree kill 0 "$pgid" "$tag" || stop_rc=$?
    fi
    if [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "$$" && "$pgid" != "${_c9_self_pgid:-0}" ]]; then
        kill -KILL -- "-$pgid" 2>/dev/null || :
    fi
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
    fi
    group_pid=""
    if [[ "$stop_rc" -eq 0 ]]; then
        group_pgid=""
        group_tag=""
        return 0
    fi
    return "$stop_rc"
}

_c9_cleanup_uncleaned_groups() {
    local entry saved_pgid saved_tag
    if [[ ${#_c9_uncleaned_groups[@]} -gt 0 ]]; then
        for entry in "${_c9_uncleaned_groups[@]}"; do
            saved_pgid="${entry%%|*}"
            saved_tag="${entry#*|}"
            _group_signal_tree kill 0 "${saved_pgid:-0}" "$saved_tag" || :
        done
        _c9_uncleaned_groups=()
    fi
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
    _c9_cleanup_uncleaned_groups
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
    _c9_cleanup_uncleaned_groups
    _c9_cleanup_extra_paths || :
    if [[ -n "${_c9_suite_tmp:-}" ]]; then
        _c9_remove_dir "$_c9_suite_tmp" || :
    fi
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

c9_begin_group() {
    local name="$1"
    if [[ -n "${group_tag:-}" || -n "${group_pgid:-}" ]]; then
        _c9_uncleaned_groups+=("${group_pgid:-0}|${group_tag:-}")
        group_pgid=""
        group_tag=""
    fi
    group_tag="$$.${name}.${RANDOM}.$(date +%s)"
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
    local orig_pwd temp_base candidate_tmp
    orig_pwd="$(pwd -P)"
    _c9_self_pgid="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]' || true)"
    _c9_suite_tmp=""
    suite_tmp=""

    # Register cleanup and signal handlers before creating the suite directory.
    # _c9_suite_tmp stays empty until we assign our own path below, so an early
    # signal never deletes an inherited caller TEST_TMP_DIR.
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
    _c9_suite_tmp="$candidate_tmp"
    if ! mkdir -- "$candidate_tmp"; then
        _c9_suite_tmp=""
        exit 1
    fi
    suite_tmp="$candidate_tmp"

    export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
    unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
    unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY
}
