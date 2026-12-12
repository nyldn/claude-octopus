"""Own the Council suite's run directory and process session across interrupts.

Processes:
  supervisor  the PID the caller started; returns the suite's status.
  sentinel    stays in the supervisor's process group. When that group is
              signalled (even while the supervisor is stopped) or the
              supervisor exits, it starts teardown and waits for it.
  suite       Bash, in a new session. Every fork inherits the session ID
              atomically, so unregistered workers are still found.
  watchdog    in the suite's session but its own group, forked before the run
              directory exists and the only process that creates or removes
              it. Its session membership keeps the session ID from being
              reused. When teardown starts it kills the session and any
              process whose environment (never argv) carries this run's tag,
              then removes the run directory.
"""

import errno
import os
import select
import shutil
import struct
import signal
import subprocess
import sys
import tempfile
import time

TAG = "OCTO_COUNCIL_RUN_TAG"
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
HAS_PIDFD = hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal")


class Interrupted(Exception):
    """Wake the supervisor when it is waiting for the suite."""


def procargs2_env(buf):
    """Environment entries from a Darwin KERN_PROCARGS2 buffer, skipping argv.

    Layout: int argc, exec path, NULs padding the path to a pointer boundary
    (counted from the path's start), argc argv strings, then the environment.
    Skipping every NUL after the path would also swallow an empty argv[0].
    """
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end  # no alignment padding here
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
                # Never downgrade EMFILE/ENFILE/etc. to numeric kill or killpg.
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
                # The pidfd names the instance checked above, never a recycled PID.
                signal.pidfd_send_signal(pidfd, signal.SIGKILL)
            else:
                # No pidfd (Darwin or pre-5.3 Linux): never call killpg(getpgid(pid)),
                # because a recycled PID could name an unrelated process group.
                # stop_run signals the pinned session group; signal only pid here.
                os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            return False
        return True
    finally:
        if pidfd is not None:
            os.close(pidfd)


def reraise(signum):
    signal.signal(signum, signal.SIG_DFL)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signum})
    os.kill(os.getpid(), signum)
    return 128 + signum


def stop_run(session, entry):
    """Give a live suite leader a brief SIGTERM grace, then SIGKILL all survivors."""
    me = os.getpid()
    if not zombie(session):
        try:
            if os.getsid(session) == session:
                os.kill(session, signal.SIGTERM)
                grace = time.monotonic() + 0.4
                while time.monotonic() < grace:
                    if zombie(session):
                        break
                    try:
                        os.kill(session, 0)
                    except ProcessLookupError:
                        break
                    time.sleep(0.01)
        except (ProcessLookupError, PermissionError):
            pass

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
            raise RuntimeError("council suite processes survived teardown")
        time.sleep(0.01)


def make_root():
    explicit = os.environ.get("TEST_TMP_DIR", "")
    if explicit:
        # The caller owns this directory (a retry may share it): own one subdirectory.
        base = os.path.abspath(explicit)
        os.makedirs(base, exist_ok=True)
        return tempfile.mkdtemp(prefix="council-run.", dir=base)
    base = os.path.abspath(os.environ.get("TMPDIR") or "/tmp")
    os.makedirs(base, exist_ok=True)
    return tempfile.mkdtemp(prefix="octopus-tests-council.", dir=base)


def cleanup_registered_paths(root):
    manifest = os.path.join(root, ".cleanup-paths")
    try:
        with open(manifest, "rb") as handle:
            entries = handle.read().splitlines()
    except OSError:
        return
    for raw in entries:
        if not raw:
            continue
        path = os.fsdecode(raw)
        if not os.path.isabs(path):
            continue
        try:
            os.unlink(path)
        except OSError:
            pass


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
        readable, _, _ = select.select([trigger], [], [], 0)
        if not readable:
            root = make_root()
            try:
                os.write(path_write, root.encode())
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
                cleanup_registered_paths(root)
                shutil.rmtree(root, ignore_errors=True)
                if os.path.exists(root):
                    raise RuntimeError(f"could not remove {root}")
    try:
        os.write(result, b"00")  # one byte each for the supervisor and the sentinel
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
    # The watchdog exists before the run directory, so the directory is never unowned.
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
        sys.exit("council watchdog could not create the run directory")
    env = dict(os.environ, TEST_TMP_DIR=root, TMPDIR=root, _CT_SUPERVISED_ROOT=root)
    env[TAG] = tag  # in the exec-time environment, so /proc/PID/environ has it
    for signum_name in ("SIGPIPE", "SIGXFSZ"):
        signum = getattr(signal, signum_name, None)
        if signum is not None:
            signal.signal(signum, signal.SIG_DFL)
    bash, script, *args = sys.argv[1:]
    os.execve(bash, [bash, script, "--council-child", *args], env)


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

        readable, _, _ = select.select([ready_read, trigger_read, result_read], [], [])
        watchdog_ready = False
        if ready_read in readable:
            watchdog_ready = os.read(ready_read, 1) == b"1"
        elif trigger_read in readable and result_read not in readable:
            # Caller group exited or was killed during startup: wait briefly
            # in case watchdog is just finishing fork, then kill fixture directly.
            r2, _, _ = select.select([ready_read, result_read], [], [], 0.02)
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
            os.read(control_read, 1)  # EOF when the supervisor exits or finishes
            triggered = True
        except Interrupted:
            triggered = True
        signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
        for signum in SIGNALS:
            signal.signal(signum, signal.SIG_IGN)
        os.close(trigger_write)  # starts teardown

        # If the leader was stopped between setsid() and the watchdog fork,
        # ready_read has no byte while result_read is still open; kill the
        # leader directly so it cannot survive cancellation in state T.
        watchdog_ready = False
        readable, _, _ = select.select([ready_read, result_read], [], [], 0.02)
        if ready_read in readable:
            watchdog_ready = os.read(ready_read, 1) == b"1"
        if not watchdog_ready and result_read not in readable:
            kill_pre_watchdog_fixture()
        if fixture_pidfd is not None:
            os.close(fixture_pidfd)

        # Hold the group open until teardown ends, so a caller that waits for
        # the group (even with the supervisor stopped) also waits for cleanup.
        cleaned = os.read(result_read, 1)
        if not watchdog_ready:
            ready_late, _, _ = select.select([ready_read], [], [], 0)
            if ready_read in ready_late:
                watchdog_ready = os.read(ready_read, 1) == b"1"
        os.close(ready_read)
        os.close(result_read)
        os.close(control_read)
        if watchdog_ready and cleaned != b"0":
            try:
                os.write(
                    sys.stderr.fileno(),
                    b"council watchdog did not complete teardown\n",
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
        return reraise(interrupted)

    # Fork fixture first behind the start_read barrier so both sentinel and the
    # out-of-group startup_owner inherit its PID and pidfd before setsid().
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
    # Wait until startup_owner has left the caller's kill group before releasing
    # fixture to call os.setsid().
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
        return reraise(interrupted)
    if cleaned != b"0":
        raise RuntimeError("council watchdog did not complete teardown")
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
