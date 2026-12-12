"""Keep the workflow suite's processes and files owned if its launcher dies."""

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


INTERRUPTS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
LINUX = sys.platform.startswith('linux')


def temp_base():
    explicit = os.environ.get('TEST_TMP_DIR')
    if explicit:
        base = Path(explicit).resolve()
        base.mkdir(parents=True, exist_ok=True)
        return base
    base = Path(tempfile.gettempdir()).resolve()
    if LINUX and any(os.path.lexists(path / '.git') for path in (base, *base.parents)):
        # Some tests deliberately ask Git to walk up from an incomplete checkout.
        return Path('/var/tmp')
    return base


def session_members(session):
    if LINUX:
        with os.scandir('/proc') as entries:
            for entry in entries:
                if not entry.name.isdecimal():
                    continue
                pid = int(entry.name)
                try:
                    if pid != session and os.getsid(pid) == session:
                        state = Path(entry.path, 'stat').read_bytes().rsplit(b')', 1)[1].split()[0]
                        if state != b'Z':
                            yield pid
                except (ProcessLookupError, FileNotFoundError, PermissionError):
                    continue
    else:
        rows = subprocess.check_output(['/bin/ps', '-ax', '-o', 'pid=', '-o', 'stat='], text=True)
        for row in rows.splitlines():
            pid, state = row.split()
            if int(pid) != session and not state.startswith('Z'):
                yield int(pid)


def stop_session(session):
    # This watchdog is the session leader, so the session ID stays reserved
    # even after the suite exits and its remaining children are reparented.
    deadline = time.monotonic() + 5
    previous_scan_empty = False
    while True:
        found = False
        for pid in session_members(session):
            try:
                if os.getsid(pid) != session:
                    continue
                found = True
                if LINUX:
                    fd = os.pidfd_open(pid)
                    try:
                        if os.getsid(pid) == session:
                            signal.pidfd_send_signal(fd, signal.SIGKILL)
                    finally:
                        os.close(fd)
                else:
                    os.kill(pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                continue
            except OSError as error:
                if not LINUX or error.errno not in (errno.EMFILE, errno.ENFILE, errno.ENOSYS):
                    raise
        if not found and previous_scan_empty:
            return
        previous_scan_empty = not found
        if time.monotonic() >= deadline:
            raise RuntimeError('feature workflow processes survived teardown')
        time.sleep(0.01)


def diagnostic(message):
    try:
        os.write(sys.stderr.fileno(), (message + '\n').encode())
    except OSError:
        pass


def watchdog(command):
    # Only the launcher owns a write end. EOF also arrives when it is killed.
    control = sys.stdin.fileno()
    if select.select([control], [], [], 0)[0]:
        return 0
    root = tempfile.mkdtemp(prefix='octopus-feature-workflow.', dir=temp_base())
    child = None
    try:
        env = dict(os.environ, TMPDIR=root, TEST_TMP_DIR=root)
        child = subprocess.Popen(command, stdin=subprocess.DEVNULL, env=env)
        while child.poll() is None:
            if select.select([control], [], [], 0.05)[0]:
                return 0
        return child.returncode if child.returncode >= 0 else 128 - child.returncode
    finally:
        try:
            stop_session(os.getpid())
        finally:
            shutil.rmtree(root)
        if child is not None:
            child.wait()


def supervise(command):
    interrupted = 0

    def interrupt(signum, _frame):
        nonlocal interrupted
        if not interrupted:
            interrupted = signum

    previous = {signum: signal.signal(signum, interrupt) for signum in INTERRUPTS}
    try:
        guard = subprocess.Popen([sys.executable, '-S', '-B', __file__, '--watchdog', *command],
                                 start_new_session=True, stdin=subprocess.PIPE)
        try:
            while not interrupted:
                try:
                    guard.wait(timeout=0.05)
                    break
                except subprocess.TimeoutExpired:
                    continue
        finally:
            guard.stdin.close()
            status = guard.wait()
        if interrupted:
            diagnostic(f'feature workflow interrupted by signal {interrupted}')
            return 128 + interrupted
        return status if status >= 0 else 128 - status
    finally:
        for signum, handler in previous.items():
            signal.signal(signum, handler)


if __name__ == '__main__':
    if sys.argv[1] == '--watchdog':
        try:
            sys.exit(watchdog(sys.argv[2:]))
        except (OSError, RuntimeError, AttributeError) as error:
            diagnostic(f'feature workflow cleanup failed: {error}')
            sys.exit(1)
    sys.exit(supervise(sys.argv[1:]))
