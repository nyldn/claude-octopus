#!/usr/bin/env bash
# Sourced by the provider, routing, and doctor suites.
set -euo pipefail

stop_group() {
    [[ -n $group_tag ]] || return 0
    python3 -I - "${group_pid:-${!:-0}}" "$group_tag" "$$" <<'PY'
import os
import signal
import sys
import time

if sys.platform == "darwin":
    import ctypes
    import errno
    import struct
    import subprocess

root = int(sys.argv[1])
tag = os.fsencode("OCTO_C3B_GROUP_TAG=" + sys.argv[2])
supervisor = int(sys.argv[3])
uid = os.geteuid()
eio_retries = 20  # Shared by the whole cleanup, so retries add at most about 0.2 seconds.


def linux_processes():
    with os.scandir("/proc") as processes:
        for entry in processes:
            if not entry.name.isdecimal():
                continue
            pid = int(entry.name)
            try:
                with open(entry.path + "/stat", "rb") as stat:
                    fields = stat.read().rsplit(b")", 1)[1].split()
                state, parent, started = fields[0], int(fields[1]), fields[19]
            except (FileNotFoundError, ProcessLookupError):
                continue
            except PermissionError:
                if pid == root:
                    raise
                continue

            tagged = False
            if state != b"Z":
                try:
                    if entry.stat().st_uid == uid:
                        with open(entry.path + "/environ", "rb") as environ:
                            tagged = tag in environ.read().split(b"\0")
                except (FileNotFoundError, ProcessLookupError):
                    continue
                except PermissionError:
                    # Ancestry can still identify children with hidden environments.
                    if pid == root:
                        raise
            yield pid, parent, started, state == b"Z", tagged


def darwin_environment(pid):
    # CTL_KERN / KERN_PROCARGS2 returns argc, the executable path, argv, envp.
    mib = (ctypes.c_int * 3)(1, 49, pid)
    libc = ctypes.CDLL(None, use_errno=True)
    size = ctypes.c_size_t()
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        raise OSError(ctypes.get_errno(), "KERN_PROCARGS2 size query")
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        raise OSError(ctypes.get_errno(), "KERN_PROCARGS2 read")
    argc = struct.unpack_from("=i", buf.raw)[0]
    start = buf.raw.index(b"\0", 4) + 1
    return buf.raw[start:].lstrip(b"\0").split(b"\0")[argc:]


def darwin_processes():
    global eio_retries
    output = subprocess.check_output(
        ["/bin/ps", "-axo", "pid=,ppid=,uid=,state=,lstart="], env=dict(os.environ, LC_ALL="C")
    )
    for line in output.splitlines():
        pid, parent, owner, state, started = line.split(None, 4)
        pid = int(pid)
        tagged = False
        if int(owner) == uid and not state.startswith(b"Z"):
            while True:
                try:
                    tagged = tag in darwin_environment(pid)
                except OSError as error:
                    # EIO means the memory went away mid-read. Read again to learn whether the process did too.
                    if error.errno == errno.EIO and eio_retries:
                        eio_retries -= 1
                        time.sleep(0.01)
                        continue
                    # macOS also returns EINVAL for processes that exit during the query.
                    if error.errno not in (errno.ESRCH, errno.ENOENT, errno.EINVAL):
                        if error.errno not in (errno.EPERM, errno.EACCES) or pid == root:
                            raise
                break
        yield pid, int(parent), started, state.startswith(b"Z"), tagged


def snapshot():
    if sys.platform.startswith("linux"):
        return {row[0]: row[1:] for row in linux_processes()}
    if sys.platform == "darwin":
        darwin_environment(os.getpid())
        return {row[0]: row[1:] for row in darwin_processes()}
    raise RuntimeError("unsupported process discovery platform: " + sys.platform)


def discover(known):
    processes = snapshot()
    owned = {
        pid for pid, (parent, started, _, tagged) in processes.items()
        if tagged or known.get(pid) == started or (pid == root and parent == supervisor)
    }
    owned.discard(supervisor)
    while True:
        children = {
            pid for pid, (parent, _, _, _) in processes.items()
            if parent in owned and pid not in owned and pid != supervisor
        }
        if not children:
            break
        owned.update(children)
    known.update((pid, processes[pid][1]) for pid in owned)
    return sorted((pid for pid in owned if not processes[pid][2]), key=lambda pid: pid == root)


def send(pids, sig):
    for pid in pids:
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            pass


def stop():
    known = {}
    pids = discover(known)
    send(pids, signal.SIGTERM)
    if pids:
        time.sleep(0.02)
    deadline = time.monotonic() + 4
    empty = False
    while True:
        pids = discover(known)
        if not pids and empty:
            return 0
        if time.monotonic() >= deadline:
            print("C3b group still has live processes:", pids, file=sys.stderr)
            return 3
        # Stop the batch before killing it so survivors cannot keep forking.
        send(pids, signal.SIGSTOP)
        send(pids, signal.SIGKILL)
        empty = not pids
        time.sleep(0.01)


try:
    sys.exit(stop())
except Exception as error:
    print("C3b process discovery or teardown failed:", error, file=sys.stderr)
    sys.exit(2)
PY
    local result=$?
    if [[ $result -eq 0 ]]; then
        group_tag=
        group_pid=
    fi
    return "$result"
}

record_cleanup_signal() {
    trap '' INT TERM HUP
    cleanup_sig=$1
}

# Only record directories for which our mkdir succeeded. Another supervisor
# may be setting up the same base at the same time.
create_temp_base() {
    local dir=$1 parent=${1%/*}
    [[ -d $dir ]] && return 0
    create_temp_base "${parent:-/}" || return 1
    [[ -d $dir ]] && return 0  # A trailing /, /. or /.. may now resolve.
    if (trap '' INT TERM HUP; exec mkdir -- "$dir"); then
        created_base_dirs+=("$dir")
    else
        [[ -d $dir ]] || return 1
    fi
}

remove_suite_tmp() (
    # The parent records group-wide cancellation while these children finish.
    trap '' INT TERM HUP
    local i status=0
    if [[ -n $_suite_tmp ]]; then
        if [[ ! -L $_suite_tmp ]]; then
            chmod -R u+rwx -- "$_suite_tmp" 2>/dev/null || :
        fi
        if ! rm -rf -- "$_suite_tmp"; then
            printf 'C3b could not remove %s\n' "$_suite_tmp" >&2
            status=1
        fi
    fi
    for ((i=${#created_base_dirs[@]}-1; i>=0; i--)); do
        rmdir -- "${created_base_dirs[i]}" 2>/dev/null || :
    done
    return "$status"
)

cleanup_suite() {
    local status=$1 cleanup_sig=${2:-}
    if [[ -n $cleanup_sig ]]; then
        trap '' INT TERM HUP
    else
        trap 'record_cleanup_signal INT' INT
        trap 'record_cleanup_signal TERM' TERM
        trap 'record_cleanup_signal HUP' HUP
    fi

    if ! stop_group; then
        printf '%s\n' 'C3b group cleanup failed during suite exit' >&2
        status=1
    fi
    if ! remove_suite_tmp; then
        status=1
    fi

    if [[ -n $cleanup_sig ]]; then
        trap - EXIT "$cleanup_sig"
        kill -"$cleanup_sig" "$$"
    fi
    trap - EXIT
    exit "$status"
}

c3b_run_groups() {
    local suite=$1
    shift
    local orig_pwd temp_base candidate group dir status=0
    orig_pwd=$(pwd -P)
    temp_base=${TEST_TMP_DIR:-${TMPDIR:-/tmp}}
    case $temp_base in
        /*) ;;
        *) temp_base=$orig_pwd/$temp_base ;;
    esac
    if [[ $suite != /* ]]; then
        suite=$orig_pwd/$suite
    fi

    _suite_tmp=
    group_pid=
    group_tag=
    cleanup_sig=
    created_base_dirs=()
    trap 'cleanup_suite "$?" "${cleanup_sig:-}"' EXIT
    # Defer cancellation until mkdir ownership is recorded for EXIT cleanup.
    trap 'record_cleanup_signal INT' INT
    trap 'record_cleanup_signal TERM' TERM
    trap 'record_cleanup_signal HUP' HUP
    create_temp_base "$temp_base" || return 1
    temp_base=$(CDPATH='' cd -P -- "$temp_base" && pwd -P) || return 1

    for group in "$@"; do
        if [[ $temp_base/$group == *:* ]]; then
            printf 'C3b scratch path contains a colon and cannot be a Git ceiling: %s\n' "$temp_base/$group" >&2
            return 1
        fi
    done

    candidate=${temp_base%/}/octo-c3b-$$-$RANDOM-$RANDOM
    if [[ -e $candidate || -L $candidate ]]; then
        printf 'C3b temporary path already exists: %s\n' "$candidate" >&2
        return 1
    fi
    _suite_tmp=$candidate
    if ! (trap '' INT TERM HUP; exec mkdir -- "$candidate"); then
        _suite_tmp=
    fi
    if [[ -n $cleanup_sig ]]; then
        cleanup_suite 1 "$cleanup_sig"
    fi
    trap 'cleanup_suite 1 INT' INT
    trap 'cleanup_suite 1 TERM' TERM
    trap 'cleanup_suite 1 HUP' HUP
    [[ -n $_suite_tmp ]] || return 1

    set +m
    for group in "$@"; do
        dir=$_suite_tmp/$group
        mkdir -- "$dir" "$dir/cwd"
        # Stay in the caller's process group under Ctrl-C, tests/run-all-tests.sh,
        # and tests/helpers/run-ci-step.py. PID-directed TERM uses the traps
        # above. kill -KILL -- -$pgid reaches members of that process group.
        group_tag=${_suite_tmp##*/}:$group
        OCTO_C3B_GROUP_TAG=$group_tag python3 -I - "$BASH" "$suite" "$group" "$dir" <<'PY' &
import os
import signal
import sys

bash, suite, group, directory = sys.argv[1:]
for sig in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(sig, signal.SIG_DFL)
# Keep relative and empty PATH entries anchored to the caller across chdir.
if "PATH" in os.environ:
    caller_cwd = os.getcwd()
    os.environ["PATH"] = os.pathsep.join(
        os.path.join(caller_cwd, entry) if entry else caller_cwd
        for entry in os.environ["PATH"].split(os.pathsep)
    )
os.chdir(os.path.join(directory, "cwd"))
os.execv(bash, [bash, suite, "--group", group, directory])
PY
        group_pid=$!
        if ! wait "$group_pid"; then
            printf 'C3b group failed: %s\n' "$group" >&2
            status=1
        fi
        if ! stop_group; then
            printf 'C3b group cleanup failed: %s\n' "$group" >&2
            return 1
        fi
    done
    return "$status"
}

c3b_enter_group() {
    [[ $# -eq 3 && -n ${OCTO_C3B_GROUP_TAG:-} ]] || return 2
    export TMPDIR=$3 TEST_TMP_DIR=$3/test
    unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    # Fixture git discovery must stop before any repository above the temp tree.
    export GIT_CEILING_DIRECTORIES=$3
    unset CDPATH
}
