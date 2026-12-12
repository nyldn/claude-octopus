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
    local mode="$1" root="${2:-0}" target_pgid="${3:-0}" tag="${4:-}" pid_file="${5:-}"
    local py_bin="${OCTO_C9_PYTHON:-python3}"
    "$py_bin" -I - "$mode" "$root" "$target_pgid" "$tag" "$pid_file" "$$" <<'PY_TREE'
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


def load_retained():
    retained = set()
    if pid_file and os.path.isfile(pid_file):
        try:
            for token in open(pid_file, encoding="utf-8").read().split():
                if token.isdecimal():
                    pid = int(token)
                    if pid > 1 and pid != self_pid and pid != os.getpid():
                        retained.add(pid)
        except OSError:
            pass
    return retained


def scan_owned(retained):
    procs, scan_ok = scan_procs()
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
    return owned, scan_ok


retained_pids = load_retained()

if mode == "term":
    owned, ok = scan_owned(retained_pids)
    if pid_file and owned:
        try:
            with open(pid_file, "w", encoding="utf-8") as handle:
                for pid in sorted(owned):
                    handle.write(f"{pid}\n")
        except OSError:
            pass
    # Signal descendants and dedicated process group before signaling the root leader.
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
        if pid == pgid and pid != self_pid and pgid != my_pgid:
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
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)

if verified_clean:
    sys.exit(0)
if rem:
    sys.stderr.write(f"group cleanup timed out with remaining PIDs: {sorted(rem)}\n")
    sys.exit(3)
sys.stderr.write("group cleanup could not verify process discovery\n")
sys.exit(2)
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
    local tries=0 stat="" ps_rc=0 kill_rc=0 pid_file=""
    if [[ -z "$target" && ( -z "$pgid" || "$pgid" == "0" ) && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "${_c9_suite_tmp:-}" && -d "$_c9_suite_tmp" ]]; then
        pid_file="$_c9_suite_tmp/.cleanup-pids.${RANDOM}"
    fi
    if [[ -n "$target" ]]; then
        # Discover and retain descendant PIDs before terminating the leader.
        _group_signal_tree term "$target" "$pgid" "$tag" "$pid_file" || :
        if [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "$$" && "$pgid" != "${_c9_self_pgid:-0}" ]]; then
            kill -TERM -- "-$pgid" 2>/dev/null || :
        fi
        kill -TERM "$target" 2>/dev/null || :
        # Stay within run-ci-step.py's 0.5s TERM-to-KILL grace window.
        while [[ "$tries" -lt 10 ]]; do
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
    _group_signal_tree kill "${target:-0}" "$pgid" "$tag" "$pid_file" || kill_rc=$?
    if [[ -n "$pid_file" ]]; then
        rm -f -- "$pid_file" 2>/dev/null || :
    fi
    if [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "$$" && "$pgid" != "${_c9_self_pgid:-0}" ]]; then
        kill -KILL -- "-$pgid" 2>/dev/null || :
    fi
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
    fi
    group_pid=""
    if [[ "$kill_rc" -eq 0 ]]; then
        group_pgid=""
        group_tag=""
        return 0
    fi
    return "$kill_rc"
}

_c9_cleanup_uncleaned_groups() {
    local entry saved_pgid saved_tag
    if [[ ${#_c9_uncleaned_groups[@]} -gt 0 ]]; then
        for entry in "${_c9_uncleaned_groups[@]}"; do
            saved_pgid="${entry%%|*}"
            saved_tag="${entry#*|}"
            _group_signal_tree kill 0 "${saved_pgid:-0}" "$saved_tag" "" || :
        done
        _c9_uncleaned_groups=()
    fi
}

_c9_cleanup_extra_paths() {
    local extra
    if [[ ${#_c9_extra_cleanup_paths[@]} -gt 0 ]]; then
        for extra in "${_c9_extra_cleanup_paths[@]}"; do
            rm -rf -- "$extra" 2>/dev/null || :
        done
    fi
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
    _c9_cleanup_extra_paths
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
    _c9_cleanup_extra_paths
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
    local group_status=0 cleanup_status=0
    group_pid="$pid"
    group_pgid="$pid"
    wait "$group_pid" || group_status=$?
    group_pid=""
    stop_group || cleanup_status=$?
    _c9_cleanup_extra_paths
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
