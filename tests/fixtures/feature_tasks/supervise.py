"""Own the feature-tasks suite's process session and temporary directory."""

import ctypes
import errno
import os
from pathlib import Path
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time


SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
LINUX = sys.platform.startswith("linux")
HAVE_PIDFD = LINUX and hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal")
FD_EXHAUSTION = (errno.EMFILE, errno.ENFILE)
_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def report(message):
    try:
        os.write(sys.stderr.fileno(), f"{message}\n".encode())
    except OSError:
        pass


def make_root():
    explicit = os.environ.get("TEST_TMP_DIR")
    if explicit:
        base = Path(explicit).resolve()
        base.mkdir(parents=True, exist_ok=True)
    else:
        base = Path(tempfile.gettempdir()).resolve()
        # A stray /tmp/.git can make discovery treat the fixture as a project.
        if any((parent / ".git").exists() for parent in (base, *base.parents)):
            fallback = Path("/var/tmp").resolve()
            if fallback.is_dir() and os.access(fallback, os.W_OK | os.X_OK):
                base = fallback
    return tempfile.mkdtemp(prefix="octo-feature-tasks.", dir=base)


def remove_root(root):
    try:
        shutil.rmtree(root)
    except PermissionError:
        Path(root).chmod(0o700)
        for parent, dirs, _ in os.walk(root):
            for name in dirs:
                directory = Path(parent, name)
                if not directory.is_symlink():
                    directory.chmod(0o700)
        shutil.rmtree(root)


def _procargs2_env(buf):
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


def _darwin_env(pid):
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
    return _procargs2_env(buf.raw[: size.value])


def _darwin_start_token(pid):
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-p", str(pid), "-o", "stat=", "-o", "lstart="],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except OSError as error:
        if error.errno in FD_EXHAUSTION:
            raise
        return None
    except subprocess.SubprocessError:
        return None
    parts = out.split(None, 1)
    if len(parts) != 2 or parts[0].startswith("Z"):
        return None
    return parts[1].strip()


def _linux_start_token(pid):
    try:
        fields = Path(f"/proc/{pid}/stat").read_bytes().rsplit(b")", 1)[1].split()
        if fields[0] in (b"Z", b"X"):
            return None
        return fields[19].decode("ascii")
    except OSError as error:
        if error.errno in FD_EXHAUSTION:
            raise
        return None
    except (IndexError, ValueError, UnicodeDecodeError):
        return None


def _load_owned_sessions(sessions_dir):
    sessions = {}
    if not sessions_dir or not os.path.isdir(sessions_dir):
        return sessions
    for name in os.listdir(sessions_dir):
        if name.startswith("."):
            continue
        path = os.path.join(sessions_dir, name)
        try:
            text = Path(path).read_text(encoding="utf-8").strip()
        except OSError as error:
            if error.errno in FD_EXHAUSTION:
                raise
            continue
        if not text:
            continue
        parts = text.split("\t", 1)
        if not parts[0].isdecimal():
            continue
        sessions[int(parts[0])] = parts[1].strip() if len(parts) > 1 else ""
    return sessions


def _has_tag(pid, tag_entry):
    if not tag_entry:
        return False
    try:
        if LINUX:
            return tag_entry in Path(f"/proc/{pid}/environ").read_bytes().split(b"\0")
        return tag_entry in _darwin_env(pid)
    except OSError as error:
        if error.errno in FD_EXHAUSTION:
            raise
        return False


def _matches_recorded_session(pid, sid, owned_sessions, procs=None):
    if not owned_sessions:
        return False
    expected = owned_sessions.get(sid)
    if not expected:
        return False
    if procs is not None:
        leader_row = procs.get(sid)
        if leader_row is not None:
            return leader_row[2] == expected
        return True
    if LINUX:
        live_tok = _linux_start_token(sid)
        if live_tok is not None:
            return live_tok == expected
        if expected.isdecimal():
            pid_tok = _linux_start_token(pid)
            if pid_tok is not None and pid_tok.isdecimal() and int(pid_tok) < int(expected):
                return False
        return True
    live_tok = _darwin_start_token(sid)
    return live_tok is None or live_tok == expected


def _is_owned(pid, leader, tag_entry, owned_sessions=None, procs=None):
    if pid == leader:
        return True
    try:
        sid = os.getsid(pid)
    except OSError:
        return False
    if sid == leader:
        return True
    if _matches_recorded_session(pid, sid, owned_sessions, procs):
        return True
    return _has_tag(pid, tag_entry)


def linux_kill(pid, leader, tag_entry, owned_sessions=None):
    try:
        if not _is_owned(pid, leader, tag_entry, owned_sessions):
            return False
        if HAVE_PIDFD:
            try:
                fd = os.pidfd_open(pid)
            except OSError as error:
                if error.errno in FD_EXHAUSTION:
                    return True  # Retry without ever signaling a numeric PID.
                if error.errno != errno.ENOSYS:
                    raise
            else:
                try:
                    if _is_owned(pid, leader, tag_entry, owned_sessions):
                        poll = select.poll()
                        poll.register(fd, select.POLLIN)
                        if not poll.poll(0):
                            signal.pidfd_send_signal(fd, signal.SIGKILL)
                            return True
                    return False
                finally:
                    os.close(fd)
        state = Path(f"/proc/{pid}/stat").read_bytes().rsplit(b")", 1)[1].split()[0]
        if state != b"Z" and _is_owned(pid, leader, tag_entry, owned_sessions):
            os.kill(pid, signal.SIGKILL)
            return True
    except (ProcessLookupError, FileNotFoundError, PermissionError):
        pass
    return False


def sweep_session(leader, tag_entry, sessions_dir=None, known_owned=None):
    found = False
    self_pid = os.getpid()
    owned_sessions = _load_owned_sessions(sessions_dir)
    if LINUX:
        fd_error = None
        for name in os.listdir("/proc"):
            if name.isdecimal():
                pid = int(name)
                if pid == self_pid:
                    continue
                try:
                    if linux_kill(pid, leader, tag_entry, owned_sessions):
                        found = True
                except OSError as error:
                    if error.errno in FD_EXHAUSTION:
                        if fd_error is None:
                            fd_error = error
                        continue
                    raise
        if fd_error is not None:
            raise fd_error
    else:
        rows = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat=", "-o", "lstart="],
            text=True,
        )
        procs = {}
        children = {}
        for row in rows.splitlines():
            parts = row.split(None, 3)
            if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal()):
                continue
            if parts[2].startswith("Z"):
                continue
            pid = int(parts[0])
            ppid = int(parts[1])
            lstart = parts[3].strip()
            procs[pid] = (ppid, parts[2], lstart)
            children.setdefault(ppid, []).append(pid)

        owned = set()
        if known_owned is not None:
            for pid, expected_start in list(known_owned.items()):
                row = procs.get(pid)
                if row is not None and row[2] == expected_start and pid != self_pid:
                    owned.add(pid)
        for pid, (_ppid, _stat, lstart) in procs.items():
            if pid == self_pid or pid in owned:
                continue
            if pid in owned_sessions and owned_sessions[pid] and owned_sessions[pid] == lstart:
                owned.add(pid)
            elif _is_owned(pid, leader, tag_entry, owned_sessions, procs):
                owned.add(pid)

        # Include descendants of owned processes before killing parents so a
        # separate-session SIP-protected child cannot reparent unseen.
        stack = list(owned)
        while stack:
            parent = stack.pop()
            for child in children.get(parent, ()):
                if child != self_pid and child not in owned and child in procs:
                    owned.add(child)
                    stack.append(child)

        if known_owned is not None:
            for pid in owned:
                known_owned[pid] = procs[pid][2]

        ordered = [pid for pid in owned if pid != leader]
        if leader in owned:
            ordered.append(leader)
        fd_error = None
        for pid in ordered:
            expected_start = procs[pid][2]
            if pid != leader:
                try:
                    start = _darwin_start_token(pid)
                except OSError as error:
                    if error.errno in FD_EXHAUSTION:
                        if fd_error is None:
                            fd_error = error
                        continue
                    raise
                if start != expected_start:
                    continue
            try:
                os.kill(pid, signal.SIGKILL)
                found = True
            except (ProcessLookupError, PermissionError):
                continue
        if fd_error is not None:
            raise fd_error
    return found


def stop_session(leader, tag_entry, sessions_dir=None):
    deadline = time.monotonic() + 5
    known_owned = {}
    while True:
        try:
            if not sweep_session(leader, tag_entry, sessions_dir, known_owned):
                return
        except OSError as error:
            if error.errno not in FD_EXHAUSTION:
                raise
        if time.monotonic() >= deadline:
            raise RuntimeError("Feature tasks fixture processes survived teardown")
        time.sleep(0.01)


def control_ready(control, timeout_ms):
    poller = select.poll()
    poller.register(control, select.POLLIN)
    return bool(poller.poll(timeout_ms))


def wait_for_end(leader, control):
    """Wait for caller EOF or worker exit, keeping the worker PID reserved."""
    if hasattr(os, "waitid"):
        flags = os.WEXITED | os.WNOHANG | os.WNOWAIT
        while os.waitid(os.P_PID, leader, flags) is None:
            if control_ready(control, 25):
                break
    else:
        # Python < 3.13 on macOS has no waitid. kqueue observes the exit
        # without reaping the child, and also wakes on caller EOF.
        with select.kqueue() as queue:
            events = [
                select.kevent(control, filter=select.KQ_FILTER_READ),
                select.kevent(leader, filter=select.KQ_FILTER_PROC, fflags=select.KQ_NOTE_EXIT),
            ]
            try:
                queue.control(events, 1)
            except ProcessLookupError:
                pass  # The leader exited before registration.


def watch(control, cleaned, command):
    # Leave the caller's group before creating files or forking a leader.
    # Even a leader stopped before setsid() remains this watchdog's child.
    os.setpgrp()
    for signum in SIGNALS:
        signal.signal(signum, signal.SIG_IGN)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)

    root = None
    sessions_dir = None
    leader = None
    tag_entry = b""
    status = 0
    try:
        try:
            if not control_ready(control, 0):
                root = make_root()
                sessions_dir = os.path.join(root, ".owned-sessions")
                os.mkdir(sessions_dir, 0o700)
                tag_value = f"{os.getpid()}.{time.monotonic_ns()}"
                tag_entry = f"OCTO_FEATURE_TASKS_TAG={tag_value}".encode()
                if not control_ready(control, 0):
                    leader = os.fork()
                    if leader == 0:
                        try:
                            os.setsid()
                            reset_signals = (*SIGNALS, signal.SIGQUIT, signal.SIGPIPE)
                            if hasattr(signal, "SIGXFSZ"):
                                reset_signals = (*reset_signals, signal.SIGXFSZ)
                            for signum in reset_signals:
                                signal.signal(signum, signal.SIG_DFL)
                            env = dict(
                                os.environ,
                                TMPDIR=root,
                                TEST_TMP_DIR=f"{root}/framework",
                                OCTO_FEATURE_TASKS_TAG=tag_value,
                                OCTO_FEATURE_TASKS_SESSIONS_DIR=sessions_dir,
                            )
                            os.execvpe(command[0], command, env)
                        except BaseException as error:
                            report(f"Feature tasks worker could not start: {error}")
                            os._exit(1)
                    wait_for_end(leader, control)
        finally:
            if leader is not None:
                stop_session(leader, tag_entry, sessions_dir)
                _, status = os.waitpid(leader, 0)
    finally:
        if root is not None:
            remove_root(root)

    try:
        os.write(cleaned, b"1")
    except BrokenPipeError:
        pass  # The caller was killed.
    return exit_code(status)


def exit_code(status):
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


def main(command):
    control_read, control_write = os.pipe()
    cleaned_read, cleaned_write = os.pipe()
    interrupted = 0

    def interrupt(signum, _frame):
        nonlocal interrupted
        if not interrupted:
            interrupted = signum
            os.close(control_write)

    signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    for signum in SIGNALS:
        signal.signal(signum, interrupt)

    watchdog = os.fork()
    if watchdog == 0:
        os.close(control_write)
        os.close(cleaned_read)
        try:
            os._exit(watch(control_read, cleaned_write, command))
        except BaseException as error:
            report(f"Feature tasks watchdog: {error}")
            os._exit(1)

    os.close(control_read)
    os.close(cleaned_write)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
    _, status = os.waitpid(watchdog, 0)
    success = os.read(cleaned_read, 1) == b"1"
    if not success:
        report("Feature tasks watchdog did not complete teardown")
    if interrupted:
        signal.signal(interrupted, signal.SIG_DFL)
        os.kill(os.getpid(), interrupted)
        return 128 + interrupted
    return exit_code(status) if success else 1


if __name__ == "__main__":
    # Keep signal exit codes even when stderr is a closed pipe.
    os._exit(main(sys.argv[1:]))
