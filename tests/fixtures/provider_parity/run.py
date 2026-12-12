"""Own the provider-parity suite's scratch directory and process session across interrupts.

Processes:
  supervisor     the PID the caller started; returns the suite's status.
  sentinel       stays in the supervisor's process group. When that group is
                 signalled or the supervisor exits, it triggers teardown and
                 holds the caller group open until teardown finishes.
  startup_owner  leaves the caller's process group before the suite calls
                 setsid(), so a zero-grace caller-group SIGKILL while the
                 suite is stopped pre-watchdog still kills the suite.
  suite          Bash, in a new session. Every fork inherits the session ID
                 atomically, so unregistered workers are always found.
  watchdog       in the suite's session but its own process group, forked
                 before the scratch root exists and the only process that
                 creates or removes it. Its session membership pins the
                 session ID against reuse while teardown kills the session
                 and any process whose environment carries this run's tag.
"""

import errno
import os
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time

TAG = "OCTO_PARITY_RUN_TAG"
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
HAS_PIDFD = hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal")


class Interrupted(Exception):
    """Wake the supervisor when it is waiting for the suite."""


def procargs2_env(buf):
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
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def darwin_env(pid):
    import ctypes

    libc = ctypes.CDLL(None, use_errno=True)
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def pids():
    if sys.platform.startswith("linux"):
        return [int(name) for name in os.listdir("/proc") if name.isdecimal()]
    # Separate -o flags: BSD/macOS ps treats everything after the first '=' as
    # the header text for that column.
    rows = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "stat="], text=True)
    result = []
    for row in rows.splitlines():
        parts = row.split()
        if len(parts) < 2 or not parts[0].isdecimal():
            continue
        if parts[1].startswith("Z"):
            continue
        result.append(int(parts[0]))
    return result


def has_tag_checked(pid, entry):
    if sys.platform.startswith("linux"):
        with open(f"/proc/{pid}/environ", "rb") as handle:
            return entry in handle.read().split(b"\0")
    return entry in darwin_env(pid)


def has_tag(pid, entry):
    try:
        return has_tag_checked(pid, entry)
    except OSError:
        return False


def zombie(pid):
    if not sys.platform.startswith("linux"):
        return False
    try:
        with open(f"/proc/{pid}/stat", "rb") as handle:
            return handle.read().rsplit(b")", 1)[1].split()[0] == b"Z"
    except (OSError, IndexError):
        return False


def kill_owned(pid, session, entry):
    """SIGKILL pid if it is in the session or carries the tag; report whether it was."""
    pidfd = None
    if HAS_PIDFD:
        try:
            pidfd = os.pidfd_open(pid)  # pinned before the ownership check
        except ProcessLookupError:
            return False
        except OSError as err:
            if err.errno != errno.ENOSYS:
                # Never downgrade EMFILE/ENFILE to numeric kill or killpg.
                # Keep stop_run retrying if the process belongs to our session,
                # carries our run tag, or cannot be checked due to FD exhaustion.
                if zombie(pid):
                    return False
                try:
                    if os.getsid(pid) == session:
                        return True
                except (ProcessLookupError, PermissionError):
                    return False
                try:
                    return has_tag_checked(pid, entry)
                except OSError as tag_err:
                    return tag_err.errno in (errno.EMFILE, errno.ENFILE)
            pidfd = None  # kernel without pidfd support
    try:
        if zombie(pid):
            return False
        try:
            owned = os.getsid(pid) == session
        except (ProcessLookupError, PermissionError):
            return False
        if not (owned or has_tag(pid, entry)):
            return False
        try:
            if pidfd is not None:
                signal.pidfd_send_signal(pidfd, signal.SIGKILL)
            else:
                # No pidfd (Darwin or pre-5.3 Linux): never call killpg(getpgid(pid)),
                # because a recycled PID could name an unrelated process group.
                os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            return False
        return True
    finally:
        if pidfd is not None:
            os.close(pidfd)


def stop_run(session, entry):
    """SIGKILL the session and tagged escapees until none remain."""
    me = os.getpid()
    deadline = time.monotonic() + 5
    while True:
        try:
            # The watchdog is in this session, so the ID cannot name another group.
            os.killpg(session, signal.SIGKILL)
        except ProcessLookupError:
            pass
        found = False
        for pid in pids():
            if pid != me and kill_owned(pid, session, entry):
                found = True
        if not found:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("provider parity suite processes survived teardown")
        time.sleep(0.01)


def make_root():
    explicit = os.environ.get("TEST_TMP_DIR", "")
    if explicit:
        # Caller owns TEST_TMP_DIR (and any sibling files inside it); own one subdir.
        base = os.path.abspath(explicit)
        os.makedirs(base, exist_ok=True)
        return tempfile.mkdtemp(prefix="octopus-provider-parity-", dir=base)
    base = os.path.abspath(os.environ.get("TMPDIR") or "/tmp")
    os.makedirs(base, exist_ok=True)
    return tempfile.mkdtemp(prefix="octopus-provider-parity-", dir=base)


def remove_tree(root):
    shutil.rmtree(root, ignore_errors=True)
    if not os.path.exists(root):
        return
    stack = [root]
    while stack:
        current = stack.pop()
        if os.path.islink(current):
            continue
        try:
            os.chmod(current, 0o700 if os.path.isdir(current) else 0o600)
        except OSError:
            pass
        if os.path.isdir(current):
            try:
                with os.scandir(current) as entries:
                    for entry in entries:
                        stack.append(entry.path)
            except OSError:
                pass
    shutil.rmtree(root, ignore_errors=True)
    if os.path.exists(root):
        raise RuntimeError(f"could not remove {root}")


def wait_readable(fds, timeout=None):
    poller = select.poll()
    for fd in fds:
        poller.register(fd, select.POLLIN)
    timeout_ms = None if timeout is None else max(0, int(timeout * 1000))
    return {fd for fd, _ in poller.poll(timeout_ms)}


def watch(trigger, result, path_write, ready_write, session, entry):
    os.setpgrp()
    for signum in SIGNALS:
        signal.signal(signum, signal.SIG_IGN)
    try:
        os.write(ready_write, b"11")  # one byte each for startup_owner and sentinel
    except BrokenPipeError:
        pass
    finally:
        os.close(ready_write)

    root = None
    try:
        # If teardown already fired before root creation, skip mkdtemp.
        if not wait_readable([trigger], 0):
            root = make_root()
            try:
                os.write(path_write, os.fsencode(root))
            except BrokenPipeError:
                pass
            else:
                os.close(path_write)
                path_write = None
                os.read(trigger, 1)
    finally:
        if path_write is not None:
            try:
                os.close(path_write)
            except OSError:
                pass
        try:
            stop_run(session, entry)
        finally:
            if root is not None:
                remove_tree(root)
    try:
        os.write(result, b"00")  # one byte each for supervisor and sentinel
    except BrokenPipeError:
        pass  # both were killed


def read_all(fd):
    data = b""
    while chunk := os.read(fd, 4096):
        data += chunk
    os.close(fd)
    return data


def launch_suite(trigger, result, ready_write, tag):
    os.setsid()
    for signum in SIGNALS:
        signal.signal(signum, signal.SIG_DFL)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)

    session = os.getpid()
    entry = f"{TAG}={tag}".encode()
    path_read, path_write = os.pipe()
    # Fork the watchdog before creating the scratch directory so the dir is never unowned.
    watchdog = os.fork()
    if watchdog == 0:
        os.close(path_read)
        try:
            watch(trigger, result, path_write, ready_write, session, entry)
        except BaseException:
            import traceback

            traceback.print_exc()
            os._exit(1)
        os._exit(0)

    os.close(trigger)
    os.close(result)
    os.close(ready_write)
    os.close(path_write)
    root = os.fsdecode(read_all(path_read))
    if not root:
        sys.exit("provider parity watchdog could not create the scratch directory")
    env = dict(
        os.environ,
        TEST_TMP_DIR=root,
        TMPDIR=root,
        _PARITY_SUPERVISED_ROOT=root,
    )
    env[TAG] = tag
    bash, script, *args = sys.argv[1:]
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    os.execvpe(bash, [bash, script, "--parity-worker", *args], env)


def child(body):
    pid = os.fork()
    if pid:
        return pid
    try:
        body()
    except BaseException:
        import traceback

        traceback.print_exc()
        os._exit(1)
    os._exit(0)


def main():
    interrupted = 0
    waiting = False

    def interrupt(signum, _frame):
        nonlocal interrupted
        if not interrupted:
            interrupted = signum
            if waiting:
                raise Interrupted

    for signum in SIGNALS:
        signal.signal(signum, interrupt)

    tag = f"{os.getpid()}.{time.time_ns()}.{os.urandom(6).hex()}"
    control_read, control_write = os.pipe()
    trigger_read, trigger_write = os.pipe()
    result_read, result_write = os.pipe()
    start_read, start_write = os.pipe()
    ready_read, ready_write = os.pipe()
    guard_ready_read, guard_ready_write = os.pipe()
    fixture = None
    fixture_pidfd = None
    caller_pgid = os.getpgrp()

    def kill_pre_watchdog_fixture():
        try:
            if fixture_pidfd is not None:
                signal.pidfd_send_signal(fixture_pidfd, signal.SIGKILL)
            else:
                if os.getsid(fixture) == fixture or os.getpgid(fixture) == caller_pgid:
                    os.kill(fixture, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def suite():
        for fd in (
            control_read,
            control_write,
            trigger_write,
            result_read,
            start_write,
            ready_read,
            guard_ready_read,
            guard_ready_write,
        ):
            os.close(fd)
        go = os.read(start_read, 1)
        os.close(start_read)
        if go != b"1":
            for fd in (trigger_read, result_write, ready_write):
                os.close(fd)
            return
        launch_suite(trigger_read, result_write, ready_write, tag)

    def startup_owner():
        # Leave the caller's kill group before fixture can call setsid(), so
        # zero-grace group SIGKILL of supervisor + sentinel still leaves an
        # owner alive to kill a stopped pre-watchdog leader.
        os.setpgrp()
        for signum in SIGNALS:
            signal.signal(signum, signal.SIG_IGN)
        for fd in (
            control_read,
            control_write,
            trigger_write,
            result_write,
            start_read,
            start_write,
            ready_write,
            guard_ready_read,
        ):
            os.close(fd)
        try:
            os.write(guard_ready_write, b"1")
        except BrokenPipeError:
            pass
        os.close(guard_ready_write)

        readable = wait_readable([ready_read, trigger_read, result_read])
        watchdog_ready = False
        if ready_read in readable:
            watchdog_ready = os.read(ready_read, 1) == b"1"
        elif trigger_read in readable and result_read not in readable:
            r2 = wait_readable([ready_read, result_read], 0.02)
            if ready_read in r2:
                watchdog_ready = os.read(ready_read, 1) == b"1"
            if not watchdog_ready and result_read not in r2:
                kill_pre_watchdog_fixture()
        if fixture_pidfd is not None:
            os.close(fixture_pidfd)
        for fd in (ready_read, trigger_read, result_read):
            os.close(fd)

    def sentinel():
        for fd in (
            control_write,
            trigger_read,
            result_write,
            start_read,
            start_write,
            ready_write,
            guard_ready_read,
            guard_ready_write,
        ):
            os.close(fd)

        triggered = False

        def stop(_signum, _frame):
            nonlocal triggered
            if not triggered:
                triggered = True
                raise Interrupted

        for signum in SIGNALS:
            signal.signal(signum, stop)
        try:
            signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
            os.read(control_read, 1)  # EOF when supervisor exits or finishes
            triggered = True
        except Interrupted:
            triggered = True
        signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
        for signum in SIGNALS:
            signal.signal(signum, signal.SIG_IGN)
        os.close(trigger_write)  # starts teardown

        watchdog_ready = False
        readable = wait_readable([ready_read, result_read], 0.02)
        if ready_read in readable:
            watchdog_ready = os.read(ready_read, 1) == b"1"
        if not watchdog_ready and result_read not in readable:
            kill_pre_watchdog_fixture()
        if fixture_pidfd is not None:
            os.close(fixture_pidfd)

        cleaned = os.read(result_read, 1)
        if not watchdog_ready:
            ready_late = wait_readable([ready_read], 0)
            if ready_read in ready_late:
                watchdog_ready = os.read(ready_read, 1) == b"1"
        os.close(ready_read)
        os.close(result_read)
        os.close(control_read)
        if watchdog_ready and cleaned != b"0":
            try:
                os.write(
                    sys.stderr.fileno(),
                    b"provider parity watchdog did not complete teardown\n",
                )
            except OSError:
                pass

    if interrupted:
        for fd in (
            control_read,
            control_write,
            trigger_read,
            trigger_write,
            result_read,
            result_write,
            start_read,
            start_write,
            ready_read,
            ready_write,
            guard_ready_read,
            guard_ready_write,
        ):
            os.close(fd)
        return 128 + interrupted

    signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    startup_pid = None
    try:
        fixture = child(suite)
        if HAS_PIDFD:
            try:
                fixture_pidfd = os.pidfd_open(fixture)
            except OSError:
                fixture_pidfd = None
        guard = child(sentinel)
        startup_pid = child(startup_owner)
    except BaseException:
        if fixture_pidfd is not None:
            os.close(fixture_pidfd)
        os.close(start_write)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
        raise

    if fixture_pidfd is not None:
        os.close(fixture_pidfd)
    for fd in (
        control_read,
        trigger_write,
        trigger_read,
        result_write,
        start_read,
        ready_read,
        ready_write,
        guard_ready_write,
    ):
        os.close(fd)
    guard_ok = os.read(guard_ready_read, 1) == b"1"
    os.close(guard_ready_read)
    if guard_ok:
        try:
            os.write(start_write, b"1")
        except BrokenPipeError:
            pass
    os.close(start_write)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)

    status = None
    try:
        try:
            waiting = True
            if not interrupted:
                _, status = os.waitpid(fixture, 0)
        finally:
            waiting = False
    except Interrupted:
        pass
    finally:
        os.close(control_write)
        cleaned = os.read(result_read, 1)
        os.close(result_read)
        for pid in (guard, startup_pid, fixture):
            if pid is None:
                continue
            try:
                os.waitpid(pid, 0)
            except ChildProcessError:
                pass

    if interrupted:
        if cleaned != b"0":
            try:
                os.write(
                    sys.stderr.fileno(),
                    b"provider parity watchdog did not complete teardown\n",
                )
            except OSError:
                pass
        return 128 + interrupted
    if cleaned != b"0":
        raise RuntimeError("provider parity watchdog did not complete teardown")
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
