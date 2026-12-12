"""Own the Vibe keyring suite's process session and temporary directory."""

import errno
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time


SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
LINUX = sys.platform.startswith("linux")
HAVE_PIDFD = LINUX and hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal")
FD_EXHAUSTION = (errno.EMFILE, errno.ENFILE)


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
    return tempfile.mkdtemp(prefix="octo-vibe.", dir=base)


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


def linux_kill(pid, leader):
    try:
        if pid != leader and os.getsid(pid) != leader:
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
                    # The unreaped leader can also be stopped before setsid().
                    if pid == leader or os.getsid(pid) == leader:
                        poll = select.poll()
                        poll.register(fd, select.POLLIN)
                        if not poll.poll(0):
                            signal.pidfd_send_signal(fd, signal.SIGKILL)
                            return True
                    return False
                finally:
                    os.close(fd)
        # Older Linux without pidfds still checks membership before signaling.
        state = Path(f"/proc/{pid}/stat").read_bytes().rsplit(b")", 1)[1].split()[0]
        if state != b"Z" and (pid == leader or os.getsid(pid) == leader):
            os.kill(pid, signal.SIGKILL)
            return True
    except (ProcessLookupError, FileNotFoundError):
        pass
    return False


def sweep_session(leader):
    found = False
    if LINUX:
        for name in os.listdir("/proc"):
            if name.isdecimal() and linux_kill(int(name), leader):
                found = True
    else:
        rows = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "stat="], text=True
        )
        for row in rows.splitlines():
            parts = row.split()
            if len(parts) != 2 or not parts[0].isdecimal() or parts[1].startswith("Z"):
                continue
            pid = int(parts[0])
            try:
                if pid == leader or os.getsid(pid) == leader:
                    os.kill(pid, signal.SIGKILL)
                    found = True
            except (ProcessLookupError, PermissionError):
                continue
    return found


def stop_session(leader):
    deadline = time.monotonic() + 5
    while True:
        try:
            if not sweep_session(leader):
                return
        except OSError as error:
            if error.errno not in FD_EXHAUSTION:
                raise
        if time.monotonic() >= deadline:
            raise RuntimeError("Vibe keyring fixture processes survived teardown")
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
    leader = None
    status = 0
    try:
        try:
            if not control_ready(control, 0):
                root = make_root()
                if not control_ready(control, 0):
                    leader = os.fork()
                    if leader == 0:
                        try:
                            os.setsid()
                            reset_signals = (*SIGNALS, signal.SIGPIPE)
                            if hasattr(signal, "SIGXFSZ"):
                                reset_signals = (*reset_signals, signal.SIGXFSZ)
                            for signum in reset_signals:
                                signal.signal(signum, signal.SIG_DFL)
                            env = dict(os.environ, TMPDIR=root, TEST_TMP_DIR=f"{root}/framework")
                            os.execvpe(command[0], command, env)
                        except BaseException as error:
                            report(f"Vibe keyring worker could not start: {error}")
                            os._exit(1)
                    wait_for_end(leader, control)
        finally:
            if leader is not None:
                stop_session(leader)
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
            report(f"Vibe keyring watchdog: {error}")
            os._exit(1)

    os.close(control_read)
    os.close(cleaned_write)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
    _, status = os.waitpid(watchdog, 0)
    success = os.read(cleaned_read, 1) == b"1"
    if not success:
        report("Vibe keyring watchdog did not complete teardown")
    if interrupted:
        signal.signal(interrupted, signal.SIG_DFL)
        os.kill(os.getpid(), interrupted)
        return 128 + interrupted
    return exit_code(status) if success else 1


if __name__ == "__main__":
    # Keep signal exit codes even when stderr is a closed pipe.
    os._exit(main(sys.argv[1:]))
