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

import os
import shutil
import struct
import signal
import subprocess
import sys
import tempfile
import time

TAG = "OCTO_COUNCIL_RUN_TAG"
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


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
    rows = subprocess.check_output(["/bin/ps", "-axo", "pid="], text=True)
    return [int(row) for row in rows.split()]


def has_tag(pid, entry):
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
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
    if hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal"):
        try:
            pidfd = os.pidfd_open(pid)  # pinned before the ownership check
        except ProcessLookupError:
            return False
        except OSError:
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
                # shortcut: no pidfd (Darwin), so a PID recycled between the
                # check and the kill could be hit; use a pidfd-like API if one appears.
                if owned:
                    group = os.getpgid(pid)
                    if group != os.getpgrp():
                        os.killpg(group, signal.SIGKILL)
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
    try:
        # The watchdog is in this session, so the ID cannot name another group.
        os.killpg(session, signal.SIGKILL)
    except ProcessLookupError:
        pass
    deadline = time.monotonic() + 5
    while True:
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
    return tempfile.mkdtemp(prefix="octopus-tests-council.", dir=base)


def watch(trigger, result, path_write, session, entry):
    os.setpgrp()
    root = make_root()
    os.write(path_write, root.encode())
    os.close(path_write)
    os.read(trigger, 1)
    stop_run(session, entry)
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


def launch_suite(trigger, result, tag):
    os.setsid()
    for signum in SIGNALS:
        signal.signal(signum, signal.SIG_DFL)

    session = os.getpid()
    entry = f"{TAG}={tag}".encode()
    path_read, path_write = os.pipe()
    # The watchdog exists before the run directory, so the directory is never unowned.
    watchdog = os.fork()
    if watchdog == 0:
        os.close(path_read)
        try:
            watch(trigger, result, path_write, session, entry)
        except BaseException:
            import traceback

            traceback.print_exc()
            os._exit(1)
        os._exit(0)

    os.close(trigger)
    os.close(result)
    os.close(path_write)
    root = os.fsdecode(read_all(path_read))
    if not root:
        sys.exit("council watchdog could not create the run directory")
    env = dict(os.environ, TEST_TMP_DIR=root, TMPDIR=root, _CT_SUPERVISED_ROOT=root)
    env[TAG] = tag  # in the exec-time environment, so /proc/PID/environ has it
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

    def sentinel():
        for fd in (control_write, trigger_read, result_write):
            os.close(fd)

        def stop(_signum, _frame):
            raise Interrupted

        for signum in SIGNALS:
            signal.signal(signum, stop)
        try:
            signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
            os.read(control_read, 1)  # EOF when the supervisor exits or finishes
        except Interrupted:
            pass
        for signum in SIGNALS:
            signal.signal(signum, signal.SIG_IGN)
        os.close(trigger_write)  # starts teardown
        # Hold the group open until teardown ends, so a caller that waits for
        # the group (even with the supervisor stopped) also waits for cleanup.
        os.read(result_read, 1)

    def suite():
        # The supervisor closed control_read and trigger_write before this fork.
        for fd in (control_write, result_read):
            os.close(fd)
        launch_suite(trigger_read, result_write, tag)

    if interrupted:
        return 128 + interrupted
    # Blocked across the fork so the sentinel cannot miss an early signal.
    signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    guard = child(sentinel)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
    os.close(control_read)
    os.close(trigger_write)
    fixture = child(suite)
    os.close(trigger_read)
    os.close(result_write)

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
        for pid in (guard, fixture):
            try:
                os.waitpid(pid, 0)
            except ChildProcessError:
                pass

    if interrupted:
        return 128 + interrupted
    if cleaned != b"0":
        raise RuntimeError("council watchdog did not complete teardown")
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
