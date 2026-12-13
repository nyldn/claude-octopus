#!/usr/bin/env python3
"""Bounded-concurrency suite scheduler for tests/run-all-tests.sh.

The runner execs this helper (as ``python3 -I``) only for ``--jobs=N`` with
N > 1 or ``--suite-timeout``. Each suite runs in its own session with a
private TMPDIR (plus HOME and XDG roots for parallel-safe suites), a private log
that is replayed whole when the suite ends, and a deadline. TEST_TMP_DIR is
never exported, so every test-framework.sh instance (including those of a
nested runner) allocates its own directory under its own TMPDIR.

A suite owns every process in its session or process group, their
descendants, every orphan carrying its inherited token (Linux /proc environ,
Darwin KERN_PROCARGS2) and, on Linux, every orphan this subreaper adopted that
still holds the suite's inherited marker descriptor (which survives ``env -i``
and ``setsid``). On Darwin, an orphan reparented to launchd is also owned when
its current directory lies inside the suite's private root. Owned PIDs found
before TERM stay tracked through KILL even after they reparent or lose the
token.

Darwin boundary: a descendant that drops the token (``env -i``), leaves the
session (``setsid``), changes directory out of the suite root (for example
``cd /``) and is reparented to launchd before the first scan cannot be
attributed and escapes teardown. Linux has no such gap (subreaper plus the
marker descriptor).

Deadlines are checked for every active suite before any blocking teardown. A
per-leader watcher thread records when the leader exits (without reaping it),
so a suite is judged by its exit time, not by when the loop reaped it: one that
exited after its deadline is a timeout even with status 0, and one that exited
in time keeps its status even when reaping or reporting ran late.

A runner signal (INT, TERM, HUP) or --fail-fast stops scheduling, signals every
in-flight suite together under one shared grace deadline, kills what is left,
writes ``interrupted`` records, removes the temp root and (for signals)
re-raises so callers observe signal termination. Survivors, unverifiable
process scans and undeletable temp trees are reported as cleanup failures.
"""

from __future__ import annotations

import argparse
import ctypes
import errno
import fcntl
import json
import math
import os
import posixpath
import secrets
import select
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time

RED = "\033[0;31m"
GREEN = "\033[0;32m"
YELLOW = "\033[1;33m"
BLUE = "\033[0;34m"
CYAN = "\033[0;36m"
NC = "\033[0m"
RULE = "━" * 56
TOKEN_VAR = "OCTO_RUNNER_SUITE_TOKENS"
LINUX = sys.platform.startswith("linux")
DARWIN = sys.platform == "darwin"
# run-ci-step.py sends SIGKILL 2.0s after its TERM: one shared grace for all
# workers plus the kill window and record flush stay well inside that.
INTERRUPT_GRACE = 0.15
KILL_WINDOW = 0.15
LEAK_GRACE = 0.5
MY_UID = os.getuid()
NOFOLLOW = os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | NOFOLLOW
ANCESTOR_DIR_FLAGS = (
    (os.O_PATH | os.O_DIRECTORY | NOFOLLOW)
    if LINUX and hasattr(os, "O_PATH")
    else ((os.O_SEARCH | os.O_DIRECTORY | NOFOLLOW) if DARWIN and hasattr(os, "O_SEARCH") else DIR_FLAGS)
)


class SetupError(Exception):
    pass


def positive_seconds(value: str) -> float:
    seconds = float(value)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError(value)
    return seconds


def out(data) -> None:
    """Write to stdout; a closed pipe must not abort teardown or reporting."""
    if isinstance(data, str):
        data = data.encode("utf-8", "replace")
    try:
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
    except (BrokenPipeError, OSError, ValueError):
        pass


def err(text: str) -> None:
    try:
        sys.stderr.write(text + "\n")
        sys.stderr.flush()
    except (OSError, ValueError):
        pass


def close_fd(fd: int) -> None:
    if fd >= 0:
        try:
            os.close(fd)
        except OSError:
            pass


# ---------------------------------------------------------------- processes

def proc_table():
    """Return ({pid: (ppid, pgid, sid, state, uid, ident)}, scan_ok)."""
    table = {}
    if LINUX:
        try:
            names = os.listdir("/proc")
        except OSError:
            return table, False
        for name in names:
            if not name.isdigit():
                continue
            try:
                with open(f"/proc/{name}/stat", "rb") as handle:
                    data = handle.read().decode("latin1")
                uid = os.stat(f"/proc/{name}").st_uid
            except OSError:
                continue
            fields = data[data.rfind(")") + 2:].split()
            if len(fields) >= 20:
                # starttime pins identity so a recycled PID is never signalled.
                table[int(name)] = (int(fields[1]), int(fields[2]), int(fields[3]),
                                    fields[0], uid, fields[19])
        return table, bool(table)
    # Separate -o flags: BSD/macOS ps takes everything after the first '=' as
    # the header of that column, so combined renamed columns misparse.
    try:
        result = subprocess.run(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=",
             "-o", "uid=", "-o", "stat=", "-o", "lstart="],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return table, False
    for row in result.stdout.decode("latin1").splitlines():
        parts = row.split(None, 5)
        if len(parts) < 5 or not all(p.isdigit() for p in parts[:4]):
            continue
        pid = int(parts[0])
        try:
            sid = os.getsid(pid)
        except OSError:
            sid = -1
        table[pid] = (int(parts[1]), int(parts[2]), sid, parts[4][:1], int(parts[3]),
                      parts[5].strip() if len(parts) > 5 else "")
    return table, result.returncode == 0 and bool(table)


def procargs2_env(buf: bytes):
    """Environment entries from a Darwin KERN_PROCARGS2 buffer, skipping argv."""
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    env = []
    for field in rest[pos:].split(b"\0")[argc:]:
        if not field:
            break
        env.append(field)
    return env


def process_env(pid: int):
    if LINUX:
        try:
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return handle.read().split(b"\0"), True
        except OSError as error:
            if error.errno in (errno.ENOENT, errno.ESRCH, errno.EACCES, errno.EPERM):
                return [], True
            return [], False
    if not DARWIN:
        return [], True
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
        if libc.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            return [], False
        if argmax.value <= 0:
            return [], False
        buf = ctypes.create_string_buffer(argmax.value)
        size = ctypes.c_size_t(argmax.value)
        mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
        if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
            err_no = ctypes.get_errno()
            if err_no == errno.ESRCH:
                return [], True
            return [], False
        return procargs2_env(buf.raw[: size.value]), True
    except (OSError, AttributeError, ValueError):
        return [], False


def env_tokens(pid: int):
    prefix = TOKEN_VAR.encode() + b"="
    items, ok = process_env(pid)
    if not ok:
        return (), False
    for item in items:
        if item.startswith(prefix):
            return item[len(prefix):].decode("latin1").split(), True
    return (), True


_LIBPROC = None
PROC_PIDVNODEPATHINFO = 9
# struct proc_vnodepathinfo: two vnode_info_path (152-byte vnode_info followed
# by a MAXPATHLEN path); the first is the current directory.
VNODEPATHINFO_SIZE = 2 * (152 + 1024)


def darwin_cwd(pid: int) -> str:
    """Darwin: pid's current directory via proc_pidinfo, or "" if unknown."""
    global _LIBPROC
    try:
        if _LIBPROC is None:
            libc = ctypes.CDLL(None, use_errno=True)
            libc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64,
                                          ctypes.c_void_p, ctypes.c_int]
            libc.proc_pidinfo.restype = ctypes.c_int
            _LIBPROC = libc
        buf = ctypes.create_string_buffer(VNODEPATHINFO_SIZE)
        size = _LIBPROC.proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, buf, VNODEPATHINFO_SIZE)
    except (OSError, AttributeError, ValueError):
        return ""
    if size != VNODEPATHINFO_SIZE:
        return ""
    return buf.raw[152:152 + 1024].split(b"\0", 1)[0].decode("utf-8", "surrogateescape")


def inside(path: str, root: str) -> bool:
    return bool(root) and (path == root or path.startswith(root.rstrip("/") + "/"))


def holds_marker(pid: int, marker: str) -> bool:
    """Linux: does pid hold the suite's inherited marker descriptor?"""
    try:
        fds = os.listdir(f"/proc/{pid}/fd")
    except OSError:
        return False
    for fd in fds:
        try:
            if os.readlink(f"/proc/{pid}/fd/{fd}") == marker:
                return True
        except OSError:
            continue
    return False


def owned(suite, table, sweep=False):
    """Live PIDs owned by suite and whether discovery verified cleanly."""
    me = os.getpid()
    found = set()
    reused = set()
    scan_ok = True
    for pid, known_ident in list(suite.known.items()):
        row = table.get(pid)
        if row is None:
            continue
        if row[5] == known_ident:
            if row[3] != "Z":
                found.add(pid)
        else:
            reused.add(pid)
    leader = suite.pid
    leader_reused = getattr(suite, "leader_reused", False)
    if leader > 0 and not leader_reused:
        leader_row = table.get(leader)
        if leader in reused or (
            suite.rc is not None and leader_row is not None and leader_row[3] != "Z"
        ):
            leader_reused = True
            suite.leader_reused = True
    for pid, (ppid, pgid, sid, state, uid, _ident) in table.items():
        if pid == me or state == "Z" or pid in found:
            continue
        if leader > 0 and not leader_reused and (sid == leader or pgid == leader):
            found.add(pid)
        elif LINUX and ppid == me and pid not in RUNNING_LEADERS:
            if sweep:
                found.add(pid)
            else:
                tokens, tok_ok = env_tokens(pid)
                if not tok_ok:
                    scan_ok = False
                if suite.token in tokens or holds_marker(pid, suite.marker):
                    found.add(pid)
        elif DARWIN and ppid == 1 and uid == MY_UID and suite.token:
            if (pid, _ident) in BASELINE_ORPHANS:
                continue
            # An env -i orphan is still owned while its cwd is inside the suite
            # root; see the module docstring for the remaining Darwin boundary.
            tokens, tok_ok = env_tokens(pid)
            if not tok_ok:
                scan_ok = False
            if suite.token in tokens or inside(darwin_cwd(pid), suite.real_root):
                found.add(pid)
    changed = True
    while changed:
        changed = False
        for pid, (ppid, _pgid, _sid, state, _uid, _ident) in table.items():
            if pid not in found and pid != me and state != "Z" and ppid in found:
                found.add(pid)
                changed = True
    for pid in found:
        suite.known.setdefault(pid, table[pid][5])
    return found, scan_ok


def signal_all(pids, signum) -> None:
    for pid in pids:
        if pid <= 1 or pid == os.getpid():
            continue
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


def reap_children() -> None:
    """Reap adopted orphans and finished leaders without blocking."""
    while True:
        try:
            pid, status = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            return
        except InterruptedError:
            continue
        if pid == 0:
            return
        suite = RUNNING_LEADERS.pop(pid, None)
        if suite is not None:
            suite.finish_status(status)


EXIT_LOCK = threading.Lock()
EXIT_SEEN = threading.Event()


def record_exit(suite) -> float:
    """First observer of a leader's exit (watcher or reaper) sets its exit time."""
    with EXIT_LOCK:
        if suite.exit_time is None:
            suite.exit_time = time.monotonic()
        return suite.exit_time


def watch_exit(suite) -> None:
    """Block until the leader exits, without reaping it; reap_children owns waitpid."""
    exited = False
    try:
        if hasattr(os, "waitid"):
            while True:
                try:
                    info = os.waitid(os.P_PID, suite.pid, os.WEXITED | os.WNOWAIT)
                    if info is not None and info.si_pid == suite.pid:
                        exited = True
                    break
                except InterruptedError:
                    continue
        elif hasattr(select, "kqueue"):  # CPython on macOS has no os.waitid
            kq = select.kqueue()
            try:
                while True:
                    try:
                        events = kq.control([select.kevent(suite.pid, select.KQ_FILTER_PROC,
                                                          select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                                                          select.KQ_NOTE_EXIT)], 1, None)
                        if events:
                            ev = events[0]
                            if not (ev.flags & select.KQ_EV_ERROR):
                                exited = True
                            elif ev.data == errno.ESRCH:
                                exited = True
                        break
                    except InterruptedError:
                        continue
            finally:
                kq.close()
        else:
            return  # no watcher: the reap time stands in for the exit time
    except OSError as error:
        # Only ECHILD/ESRCH confirms the leader already exited or was reaped.
        # Setup/resource errors (e.g. EMFILE) must leave exit_time unset so
        # deadline enforcement stays active while the leader is still running.
        if error.errno not in (errno.ECHILD, errno.ESRCH):
            return
        exited = True
    if exited:
        record_exit(suite)
        EXIT_SEEN.set()


def teardown(suites, grace: float, stop=None) -> bool:
    """TERM every owned process of all suites, share one grace, then KILL.

    Returns True only when a successful scan shows nothing left and every
    leader has been reaped. Never blocks in waitpid and never signals a PID
    whose identity cannot be verified against the current process table.
    """
    def live(table, ok):
        pids = set()
        all_ok = ok
        for suite in suites:
            suite_pids, owned_ok = owned(suite, table, sweep=suite.sweep)
            pids |= suite_pids
            if not owned_ok:
                all_ok = False
            # An unreaped direct child cannot have its PID reused before waitpid.
            if suite.pid > 0 and suite.rc is None:
                pids.add(suite.pid)
                row = table.get(suite.pid)
                if row is not None:
                    suite.known.setdefault(suite.pid, row[5])
        return pids, all_ok

    def leaders_done():
        return all(s.rc is not None for s in suites if s.pid > 0)

    reap_children()
    table, ok = proc_table()
    pids, all_ok = live(table, ok)
    if not pids and all_ok and leaders_done():
        return True
    signal_all(pids, signal.SIGTERM)
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline and not (stop and stop()):
        time.sleep(0.02)
        reap_children()
        table, ok = proc_table()
        pids, all_ok = live(table, ok)
        if not pids and all_ok and leaders_done():
            return True
        signal_all(pids, signal.SIGTERM)  # newly discovered members too
    deadline = time.monotonic() + KILL_WINDOW
    while True:
        reap_children()
        table, ok = proc_table()
        pids, all_ok = live(table, ok)
        if not pids and all_ok and leaders_done():
            return True
        if time.monotonic() >= deadline:
            break
        signal_all(pids, signal.SIGSTOP)
        signal_all(pids, signal.SIGKILL)
        for suite in suites:  # unreaped session leader still owns its pgid
            if not ok and suite.pid > 0 and suite.rc is None:
                try:
                    os.killpg(suite.pid, signal.SIGKILL)
                except OSError:
                    pass
        time.sleep(0.01)
    for suite in suites:
        if suite.pid > 0 and suite.rc is None:
            suite.rc = 128 + signal.SIGKILL
    return False


# ------------------------------------------------------------------- report

def read_fd(fd: int) -> bytes:
    chunks = []
    offset = 0
    while True:
        chunk = os.pread(fd, 1 << 20, offset)
        if not chunk:
            return b"".join(chunks)
        chunks.append(chunk)
        offset += len(chunk)


def stream_fd(fd: int) -> bool:
    """Stream fd to stdout in fixed-size chunks without buffering whole logs."""
    offset = 0
    try:
        while True:
            chunk = os.pread(fd, 65536, offset)
            if not chunk:
                return True
            out(chunk)
            offset += len(chunk)
    except OSError:
        return False


def finalize_case_fd(fd: int) -> bool:
    """Keep only complete JSON object lines; a blank line ends the valid prefix."""
    try:
        data = read_fd(fd)
        end = valid = pos = 0
        while pos < len(data):
            newline = data.find(b"\n", pos)
            if newline == -1:
                break
            line = data[pos:newline]
            try:
                if not line.strip() or not isinstance(json.loads(line.decode("utf-8")), dict):
                    break
            except ValueError:
                break
            valid += 1
            pos = end = newline + 1
        if valid:
            os.ftruncate(fd, end)
        return bool(valid)
    except OSError:
        return False


def append_record(fd: int, record: dict) -> bool:
    """Append one line to the retained report fd under flock, rolling back a short write."""
    data = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    if hasattr(signal, "SIGXFSZ"):
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    deadline = time.monotonic() + 2.0
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic() >= deadline:
                return False
            time.sleep(0.01)
        except OSError:
            return False
    try:
        size = os.fstat(fd).st_size
        if size and os.pread(fd, 1, size - 1) != b"\n":
            return False
        try:
            os.lseek(fd, 0, os.SEEK_END)
            view = memoryview(data)
            while view:
                written = os.write(fd, view)
                if written <= 0:
                    raise OSError("short write")
                view = view[written:]
        except OSError:
            try:
                os.ftruncate(fd, size)
            except OSError:
                pass
            return False
        return True
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass


def check_dir_fd(fd: int, label: str, private: bool) -> None:
    st = os.fstat(fd)
    if not stat.S_ISDIR(st.st_mode):
        raise SetupError(f"{label} is not a directory")
    if private:
        if st.st_uid != MY_UID:
            raise SetupError(f"{label} is not owned by the current user")
    elif st.st_uid != MY_UID and (st.st_uid != 0 or (st.st_mode & 0o022 and not st.st_mode & stat.S_ISVTX)):
        raise SetupError(f"{label} must be owned by the current user, or by root and not shared-writable")


def open_trusted_dir(path: str, label: str) -> int:
    """Open an absolute directory path from / without following user symlinks.

    Only a root-owned symlink inside a root-owned directory that group and
    others cannot write (macOS /var and /tmp) is followed. Intermediate
    ancestors use O_PATH (Linux) or O_SEARCH (macOS, when exposed) so
    traverse-only (0711/0710) ancestor directories remain usable.
    """
    parts = [part for part in path.split("/") if part not in ("", ".")]
    fd = os.open("/", ANCESTOR_DIR_FLAGS if parts else DIR_FLAGS)
    hops = 0
    try:
        while parts:
            name = parts.pop(0)
            if name in ("", "."):
                continue
            has_more = any(part not in ("", ".") for part in parts)
            open_flags = ANCESTOR_DIR_FLAGS if has_more else DIR_FLAGS
            try:
                child = os.open(name, open_flags, dir_fd=fd)
            except OSError as error:
                try:
                    st = os.stat(name, dir_fd=fd, follow_symlinks=False)
                except OSError:
                    raise SetupError(f"cannot open {label}: {error.strerror}")
                if not stat.S_ISLNK(st.st_mode):
                    raise SetupError(f"cannot open {label}: {error.strerror}")
                parent = os.fstat(fd)
                if st.st_uid != 0 or parent.st_uid != 0 or parent.st_mode & 0o022 or hops >= 16:
                    raise SetupError(f"{label} has a symlinked ancestor (symlinks are refused): {name}")
                hops += 1
                target = os.readlink(name, dir_fd=fd)
                parts = [part for part in target.split("/") if part not in ("", ".")] + parts
                if target.startswith("/"):
                    os.close(fd)
                    fd = -1
                    fd = os.open("/", ANCESTOR_DIR_FLAGS if parts else DIR_FLAGS)
                continue
            os.close(fd)
            fd = child
        return fd
    except BaseException:
        close_fd(fd)
        raise


def open_dir(name: str, dir_fd, label: str, create: bool) -> int:
    """Open (creating if asked) a private directory without following a symlink."""
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=dir_fd)
        except FileExistsError:
            pass
        except OSError as error:
            raise SetupError(f"cannot create {label}: {error.strerror}")
    try:
        fd = os.open(name, DIR_FLAGS, dir_fd=dir_fd)
    except OSError as error:
        raise SetupError(f"{label} must be a real directory (not a symlink or file): {error.strerror}")
    try:
        check_dir_fd(fd, label, private=True)
    except SetupError:
        os.close(fd)
        raise
    return fd


def _repair_dir_mode(name: str, dfd: int) -> None:
    """Restore owner rwx on a sealed directory without following symlinks."""
    if LINUX and hasattr(os, "O_PATH"):
        pfd = os.open(
            name,
            os.O_PATH | os.O_DIRECTORY | NOFOLLOW | getattr(os, "O_CLOEXEC", 0),
            dir_fd=dfd,
        )
        try:
            os.chmod(f"/proc/self/fd/{pfd}", 0o700)
        finally:
            os.close(pfd)
        return
    os.chmod(name, 0o700, dir_fd=dfd, follow_symlinks=False)


def remove_entries(dfd: int) -> None:
    """Delete everything under an open directory, repairing modes bottom-up."""
    try:
        os.fchmod(dfd, 0o700)
    except OSError:
        pass
    with os.scandir(dfd) as entries:
        names = [entry.name for entry in entries]
    for name in names:
        try:
            st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
        except FileNotFoundError:
            continue
        if not stat.S_ISDIR(st.st_mode):
            os.unlink(name, dir_fd=dfd)
            continue
        try:
            child = os.open(name, DIR_FLAGS, dir_fd=dfd)
        except PermissionError:
            _repair_dir_mode(name, dfd)
            child = os.open(name, DIR_FLAGS, dir_fd=dfd)
        try:
            remove_entries(child)
        finally:
            os.close(child)
        os.rmdir(name, dir_fd=dfd)


def remove_tree(path: str) -> bool:
    """Remove path without following symlinks; True only when it is gone."""
    parent, name = os.path.split(path.rstrip("/"))
    try:
        pfd = os.open(parent or "/", os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_CLOEXEC", 0))
    except OSError:
        return not os.path.lexists(path)
    try:
        try:
            st = os.stat(name, dir_fd=pfd, follow_symlinks=False)
        except FileNotFoundError:
            return True
        if stat.S_ISDIR(st.st_mode):
            try:
                child = os.open(name, DIR_FLAGS, dir_fd=pfd)
            except PermissionError:
                _repair_dir_mode(name, pfd)
                child = os.open(name, DIR_FLAGS, dir_fd=pfd)
            try:
                remove_entries(child)
            finally:
                os.close(child)
            os.rmdir(name, dir_fd=pfd)
        else:
            os.unlink(name, dir_fd=pfd)
    except OSError:
        pass
    finally:
        os.close(pfd)
    return not os.path.lexists(path)


# -------------------------------------------------------------------- suites

class Suite:
    def __init__(self, index: int, path: str, suite_id: str, serial: bool, isolate_home: bool):
        self.index = index
        self.path = path
        self.suite_id = suite_id
        self.serial = serial
        self.isolate_home = isolate_home
        self.token = secrets.token_hex(8)
        self.marker = ""
        self.known = {}
        self.leader_reused = False
        self.sweep = False
        self.proc = None
        self.pid = 0
        self.root = ""
        self.log_name = ""
        self.log_fd = -1
        self.case_name = ""
        self.case_fd = -1
        self.start = 0.0
        self.rc = None
        self.timed_out = False
        self.deadline = math.inf
        self.exit_time = None
        self.watcher = None
        self.real_root = ""
        self.live = False
        self.launch_error = ""

    def finish_status(self, status: int) -> None:
        # Exited after the deadline: the suite did not finish in time, whatever
        # its status. A late reap of an in-time exit is not a timeout.
        if record_exit(self) > self.deadline:
            self.timed_out = True
        if os.WIFSIGNALED(status):
            self.rc = 128 + os.WTERMSIG(status)
        else:
            self.rc = os.WEXITSTATUS(status)
        if self.proc is not None:
            self.proc.returncode = self.rc


RUNNING_LEADERS = {}
BASELINE_ORPHANS = set()


class Scheduler:
    def __init__(self, args):
        self.args = args
        self.jobs = args.jobs
        self.timeout = args.suite_timeout
        self.report = args.report_jsonl or ""
        self.signum = 0
        self.passed = self.failed = self.cancelled = self.total = 0
        self.report_failed = False
        self.cleanup_failed = False
        self.timings = []
        self.running = []
        self.report_fd = self.cases_fd = self.logs_fd = -1
        self.temp_root = ""
        base = os.path.abspath(os.environ.get("TMPDIR") or "/tmp")
        try:
            self.temp_root = tempfile.mkdtemp(prefix="octo-parallel.", dir=base)
            self.root_fd = open_dir(self.temp_root, None, "scheduler temp root", create=False)
            if self.report:
                self.open_report()
            else:
                self.log_dir = os.path.join(self.temp_root, "logs")
                self.logs_fd = open_dir("logs", self.root_fd, "scheduler log directory", create=True)
        except BaseException:
            self.close()
            raise

    def open_report(self) -> None:
        parent, name = os.path.split(os.path.abspath(self.report))
        pfd = open_trusted_dir(parent, "--report-jsonl directory")
        try:
            check_dir_fd(pfd, "--report-jsonl directory", private=False)
            try:
                self.report_fd = os.open(name, os.O_RDWR | os.O_APPEND | os.O_CREAT | NOFOLLOW,
                                         0o644, dir_fd=pfd)
            except OSError as error:
                raise SetupError(f"--report-jsonl must be a regular file, not a symlink: {error.strerror}")
            st = os.fstat(self.report_fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != MY_UID:
                raise SetupError("--report-jsonl must be a regular file owned by the current user")
            self.cases_fd = open_dir(name + ".cases", pfd, "--report-jsonl case directory", create=True)
            self.log_dir = self.report + ".logs"
            self.logs_fd = open_dir(name + ".logs", pfd, "--report-jsonl log directory", create=True)
        finally:
            os.close(pfd)

    def close(self) -> None:
        for attr in ("report_fd", "cases_fd", "logs_fd", "root_fd"):
            close_fd(getattr(self, attr, -1))
            setattr(self, attr, -1)
        if self.temp_root and not remove_tree(self.temp_root):
            err(f"{RED}Cleanup failed: could not remove {self.temp_root}{NC}")
            self.cleanup_failed = True

    # ---------------------------------------------------------------- launch
    def launch(self, suite: Suite) -> None:
        self.running.append(suite)
        suite.start = time.monotonic()
        if self.timeout:
            suite.deadline = suite.start + self.timeout
        try:
            self.prepare_and_spawn(suite)
        except (OSError, SetupError, subprocess.SubprocessError) as error:
            suite.rc = 127
            launcher = "node" if suite.path.endswith(".test.mjs") else self.args.bash
            suite.launch_error = f"could not launch {suite.path} with {launcher}: {error}"
            if suite.log_fd >= 0:
                try:
                    os.write(suite.log_fd, (suite.launch_error + "\n").encode("utf-8", "replace"))
                except OSError:
                    pass

    def prepare_and_spawn(self, suite: Suite) -> None:
        suite.root = os.path.join(self.temp_root, f"s{suite.index}")
        tmp = os.path.join(suite.root, "tmp")
        os.makedirs(tmp, mode=0o700)
        suite.real_root = os.path.realpath(suite.root)
        suite.log_name = f"suite.{suite.index}.{suite.token}.log"
        suite.log_fd = os.open(suite.log_name, os.O_RDWR | os.O_CREAT | os.O_EXCL | NOFOLLOW,
                               0o600, dir_fd=self.logs_fd)
        env = dict(os.environ)
        env["TMPDIR"] = tmp
        # An exported TEST_TMP_DIR would be reused (and deleted) by every nested
        # test-framework.sh, including fixtures of a nested runner.
        env.pop("TEST_TMP_DIR", None)
        if suite.isolate_home:
            for key, sub in (("HOME", "home"), ("XDG_CONFIG_HOME", "xdg/config"),
                             ("XDG_CACHE_HOME", "xdg/cache"), ("XDG_STATE_HOME", "xdg/state")):
                env[key] = os.path.join(suite.root, sub)
                os.makedirs(env[key], mode=0o700)
        env[TOKEN_VAR] = (env.get(TOKEN_VAR, "") + " " + suite.token).strip()
        for key in ("OCTO_CASE_TIMING_FILE", "OCTO_LAST_CASE_FILE", "OCTO_TEST_REPORT_JSONL"):
            env.pop(key, None)
        if self.report:
            suite.case_name = f"suite.{suite.index}.{suite.token}"
            suite.case_fd = os.open(suite.case_name, os.O_RDWR | os.O_CREAT | os.O_EXCL | NOFOLLOW,
                                    0o600, dir_fd=self.cases_fd)
            env["OCTO_CASE_TIMING_FILE"] = os.path.join(self.report + ".cases", suite.case_name)
            env["OCTO_LAST_CASE_FILE"] = env["OCTO_CASE_TIMING_FILE"] + ".last"
        if suite.live:
            env.pop("OCTOPUS_SKIP_PROVIDER_PROBES", None)
        else:
            env["OCTOPUS_SKIP_PROVIDER_PROBES"] = "true"
        if suite.path.endswith(".test.mjs"):
            env.pop("NODE_TEST_CONTEXT", None)
            env.pop("NODE_OPTIONS", None)
            env["TMP"] = tmp
            env["TEMP"] = tmp
            cmd = ["node", "--test"]
            if self.report:
                reporter = os.path.join(self.args.script_dir, "helpers", "node-case-reporter.mjs")
                cmd.extend([
                    f"--import={reporter}",
                    "--test-reporter=tap",
                    f"--test-reporter={reporter}",
                    "--test-reporter-destination=stdout",
                    "--test-reporter-destination=stdout",
                ])
            cmd.append(suite.path)
        else:
            cmd = [self.args.bash, suite.path]
        # The marker descriptor survives env -i and setsid, so adopted orphans
        # stay attributable to this suite.
        suite.marker = os.path.join(suite.root, "owner")
        marker_fd = os.open(suite.marker, os.O_RDONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        suite.marker = os.path.realpath(suite.marker)  # /proc/PID/fd links are resolved
        try:
            suite.proc = subprocess.Popen(
                cmd, stdin=subprocess.DEVNULL, stdout=suite.log_fd,
                stderr=subprocess.STDOUT, env=env, close_fds=True, pass_fds=(marker_fd,),
                start_new_session=True,
            )
        finally:
            os.close(marker_fd)
        suite.pid = suite.proc.pid
        RUNNING_LEADERS[suite.pid] = suite
        watcher = threading.Thread(target=watch_exit, args=(suite,), daemon=True)
        try:
            watcher.start()
        except RuntimeError:
            # Watcher thread is optional; reap_children() still observes exit
            # and enforces deadlines in the main loop if thread creation fails.
            suite.watcher = None
        else:
            suite.watcher = watcher

    # ---------------------------------------------------------------- finish
    def finish(self, suite: Suite, status, clean: bool) -> None:
        """Report, replay output, and release one torn-down suite."""
        duration_ms = int((time.monotonic() - suite.start) * 1000)
        self.running.remove(suite)
        RUNNING_LEADERS.pop(suite.pid, None)
        rc = suite.rc if suite.rc is not None else 128 + signal.SIGKILL
        if status is None and suite.timed_out:
            status = "timeout"
        if status == "timeout":
            rc = 124
        elif status == "interrupted":
            rc = 128 + (self.signum or signal.SIGTERM)
        elif status is None:
            status = "pass" if rc == 0 else ("timeout" if rc == 124 else "fail")
        if not clean:
            self.cleanup_failed = True
            err(f"{RED}Cleanup failed: processes of {suite.suite_id} survived teardown "
                f"or could not be verified{NC}")
            if status == "pass":
                status, rc = "fail", 1
        if suite.root and not remove_tree(suite.root):
            clean = False
            self.cleanup_failed = True
            err(f"{RED}Cleanup failed: could not remove {suite.root}{NC}")
            if status == "pass":
                status, rc = "fail", 1
        if suite.launch_error:
            err(f"{RED}{suite.launch_error}{NC}")
        self.total += 1
        self.timings.append((duration_ms // 1000, suite.suite_id))
        if status == "pass":
            self.passed += 1
        elif status == "interrupted":
            self.cancelled += 1
        else:
            self.failed += 1
        log_path = self.verified_log_path(suite)
        if self.report:
            record = {
                "suite_id": suite.suite_id,
                "category": suite.suite_id.split("/", 1)[0] if "/" in suite.suite_id else "root",
                "status": status, "exit_code": rc, "duration_ms": duration_ms,
                "log_path": log_path,
                "last_started_case": self.last_case(suite) if status != "pass" else None,
                "cases_jsonl": self.cases(suite), "timed_out": suite.timed_out,
                "cleanup_failed": not clean,
            }
            self.drop_last(suite)
            if not append_record(self.report_fd, record):
                self.report_failed = True
                err(f"{RED}Warning: failed to append suite record to --report-jsonl: {self.report}{NC}")
        self.replay(suite, status)
        close_fd(suite.log_fd)
        close_fd(suite.case_fd)
        suite.log_fd = suite.case_fd = -1
        if not self.report and suite.log_name:
            try:
                os.unlink(suite.log_name, dir_fd=self.logs_fd)
            except OSError:
                pass

    def verified_log_path(self, suite: Suite):
        if suite.log_fd < 0 or not suite.log_name or self.logs_fd < 0:
            return None
        try:
            st = os.fstat(suite.log_fd)
            now = os.stat(suite.log_name, dir_fd=self.logs_fd, follow_symlinks=False)
            if st.st_nlink and (st.st_dev, st.st_ino) == (now.st_dev, now.st_ino):
                return os.path.join(self.log_dir, suite.log_name)
        except OSError:
            pass
        return None

    def cases(self, suite: Suite):
        if suite.case_fd < 0:
            return None
        keep = False
        try:
            st = os.fstat(suite.case_fd)
            now = os.stat(suite.case_name, dir_fd=self.cases_fd, follow_symlinks=False)
            # The suite may delete or replace the file; never advertise a stranger.
            if st.st_nlink and (st.st_dev, st.st_ino) == (now.st_dev, now.st_ino):
                keep = finalize_case_fd(suite.case_fd)
        except OSError:
            keep = False
        if keep:
            return os.path.join(self.report + ".cases", suite.case_name)
        try:
            os.unlink(suite.case_name, dir_fd=self.cases_fd)
        except OSError:
            pass
        return None

    def last_case(self, suite: Suite):
        if not suite.case_name:
            return None
        try:
            fd = os.open(suite.case_name + ".last", os.O_RDONLY | os.O_NONBLOCK | NOFOLLOW,
                         dir_fd=self.cases_fd)
        except OSError:
            return None
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return None  # a FIFO or device must never block the scheduler
            line = read_fd(fd).split(b"\n", 1)[0].decode("utf-8")
            value = json.loads(line)
            return value if isinstance(value, str) else None
        except (OSError, ValueError):
            return None
        finally:
            os.close(fd)

    def drop_last(self, suite: Suite) -> None:
        if suite.case_name:
            try:
                os.unlink(suite.case_name + ".last", dir_fd=self.cases_fd)
            except OSError:
                pass

    def replay(self, suite: Suite, status: str) -> None:
        out(f"\n{BLUE}{RULE}{NC}\n{CYAN}Running: {suite.suite_id}{NC}\n{BLUE}{RULE}{NC}\n\n")
        if suite.log_fd >= 0 and not stream_fd(suite.log_fd):
            err(f"{RED}Warning: could not read log of {suite.suite_id}{NC}")
        colour, label = {
            "pass": (GREEN, "PASS"), "timeout": (RED, "TIMEOUT"),
            "interrupted": (YELLOW, "INTERRUPTED"),
        }.get(status, (RED, "FAIL"))
        detail = f" (exceeded --suite-timeout={self.timeout:g}s)" if suite.timed_out else ""
        out(f"\n{colour}  {label}: {suite.suite_id}{detail}{NC}\n")
        if status == "timeout":
            out(f"{RED}  FAIL: {suite.suite_id}{NC}\n")

    # ------------------------------------------------------------------ loop
    def on_signal(self, signum, _frame) -> None:
        if not self.signum:
            self.signum = signum

    def run(self, suites) -> int:
        for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(name, self.on_signal)
        signal.signal(signal.SIGPIPE, signal.SIG_IGN)
        if LINUX:
            try:
                ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0)  # PR_SET_CHILD_SUBREAPER
            except (OSError, AttributeError):
                pass
        elif DARWIN:
            init_table, init_ok = proc_table()
            if init_ok:
                BASELINE_ORPHANS.update(
                    (pid, row[5]) for pid, row in init_table.items()
                    if row[0] == 1 and row[4] == MY_UID
                )
        pending = list(suites)
        fail_fast_hit = False
        interrupted = lambda: bool(self.signum)  # noqa: E731
        try:
            while (pending or self.running) and not self.signum:
                reap_children()
                now = time.monotonic()
                # Scan every deadline before any blocking teardown; expired
                # suites share one grace window, like cancellation.
                expired = [s for s in self.running if s.rc is None and now >= s.deadline
                           and not (s.exit_time is not None and s.exit_time <= s.deadline)]
                done = [s for s in self.running if s.rc is not None]
                if expired:
                    for suite in expired:
                        suite.timed_out = True
                    clean = teardown(expired, LEAK_GRACE, interrupted)
                    for suite in expired:
                        self.finish(suite, "timeout", clean)
                    if self.args.fail_fast:
                        fail_fast_hit = True
                for suite in done:
                    if fail_fast_hit or self.signum:
                        break
                    # finish() reports a suite that exited after its deadline as timeout.
                    self.finish(suite, None, teardown([suite], LEAK_GRACE, interrupted))
                    if self.args.fail_fast and self.failed:
                        fail_fast_hit = True
                if fail_fast_hit or self.signum:
                    break
                while pending and not self.signum:
                    head = pending[0]
                    if head.serial:
                        if self.running:
                            break
                    elif len(self.running) >= self.jobs or any(s.serial for s in self.running):
                        break
                    self.launch(pending.pop(0))
                    if head.serial:
                        break
                if EXIT_SEEN.wait(0.02):  # a leader exit wakes the loop at once
                    EXIT_SEEN.clear()
        finally:
            try:
                if self.signum or fail_fast_hit:
                    for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
                        signal.signal(name, signal.SIG_IGN)
                active = list(self.running)
                if active:
                    clean = teardown(active, INTERRUPT_GRACE)
                    for suite in active:
                        self.finish(suite, "interrupted", clean)
                # Any adopted orphan left now belongs to a finished suite.
                sweeper = Suite(0, "", "", False, False)
                sweeper.token, sweeper.sweep = "", True
                if not teardown([sweeper], INTERRUPT_GRACE):
                    self.cleanup_failed = True
                    err(f"{RED}Cleanup failed: orphaned suite processes survived teardown{NC}")
                reap_children()
                for suite in suites:  # every reaped leader has released its watcher
                    if suite.watcher is not None:
                        try:
                            suite.watcher.join(0.5)
                        except RuntimeError:
                            pass
            finally:
                self.close()
        if self.signum:
            err(f"{YELLOW}Interrupted by signal {self.signum}; stopped in-flight suites{NC}")
            return -self.signum
        if fail_fast_hit:
            out(f"\n{YELLOW}--fail-fast: stopping after first failure{NC}\n")
        self.summary()
        if self.report_failed:
            err(f"{RED}Error: --report-jsonl output is incomplete: {self.report}{NC}")
        if self.cleanup_failed:
            err(f"{RED}Error: suite cleanup failed; see messages above{NC}")
        if self.failed or fail_fast_hit or self.cleanup_failed:
            return 1
        return 2 if self.report_failed else 0

    def summary(self) -> None:
        lines = [
            "", "", f"{CYAN}╔══════════════════════════════════════════════════════════╗{NC}",
            f"{CYAN}║                    Final Summary                         ║{NC}",
            f"{CYAN}╚══════════════════════════════════════════════════════════╝{NC}", "",
            f"Total test suites: {BLUE}{self.total}{NC}",
            f"Passed:            {GREEN}{self.passed}{NC}",
            f"Failed:            {RED}{self.failed}{NC}",
        ]
        if self.cancelled:
            lines.append(f"Cancelled:         {YELLOW}{self.cancelled}{NC}")
        lines += ["", "Slowest suites:"]
        for seconds, name in sorted(self.timings, key=lambda t: (-t[0], t[1]))[:10]:
            lines.append(f"  {seconds}s {name}")
        lines.append("")
        if self.failed or self.cancelled:
            lines.append(f"{RED}  SOME TESTS FAILED  {NC}")
        else:
            lines.append(f"{GREEN}  ALL TESTS PASSED  {NC}")
        out("\n".join(lines) + "\n\n")


def suite_key(suite_id: str) -> str:
    """Normalized suite ID for manifest and live/ comparisons (unit/./x -> unit/x)."""
    key = posixpath.normpath(suite_id)
    while key.startswith("./"):
        key = key[2:]
    return key


def load_serial_manifest(path: str, script_dir: str):
    entries = set()
    if not os.path.exists(path):
        return entries
    with open(path, "r", encoding="utf-8") as handle:
        for raw in handle:
            entry = raw.strip()
            if not entry or entry.startswith("#"):
                continue
            key = suite_key(entry)
            name = os.path.basename(key)
            is_shell = (name.startswith("test-") or name.startswith("validate-")) and name.endswith(".sh")
            is_node = key.startswith("unit/") and "/" not in key[len("unit/"):] and name.endswith(".test.mjs")
            if (entry.startswith("/") or ".." in entry.split("/")
                    or not (is_shell or is_node)
                    or not os.path.isfile(os.path.join(script_dir, key))):
                raise ValueError(f"Stale serial-only suite entry: {entry}")
            entries.add(key)
    return entries


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, required=True)
    parser.add_argument("--suite-timeout", type=positive_seconds, default=None)
    parser.add_argument("--fail-fast", action="store_true")
    parser.add_argument("--report-jsonl", default="")
    parser.add_argument("--script-dir", required=True)
    parser.add_argument("--serial-file", required=True)
    parser.add_argument("--bash", default="bash")
    parser.add_argument("suites", nargs="*")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be a positive integer")
    try:
        serial = load_serial_manifest(args.serial_file, args.script_dir)
    except (OSError, ValueError) as error:
        err(f"{RED}{error}{NC}")
        return 1
    prefix = args.script_dir.rstrip("/") + "/"
    suites = []
    for index, path in enumerate(args.suites, 1):
        suite_id = path[len(prefix):] if path.startswith(prefix) else path
        key = suite_key(suite_id)
        live = key.startswith("live/")
        is_serial = key in serial or live
        suite = Suite(index, path, suite_id, is_serial, isolate_home=not is_serial)
        suite.live = live
        suites.append(suite)
    try:
        scheduler = Scheduler(args)
    except (OSError, SetupError) as error:
        err(f"{RED}Cannot start parallel runner: {error}{NC}")
        return 2
    status = scheduler.run(suites)
    if status < 0:
        try:
            sys.stdout.flush()
        except (OSError, ValueError):
            pass
        signal.signal(-status, signal.SIG_DFL)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, [-status])
        os.kill(os.getpid(), -status)
        time.sleep(1)
        return 128 - status
    return status


if __name__ == "__main__":
    sys.exit(main())
