"""Own the test process group and its scratch directory until teardown."""

import os
import signal
import subprocess
import sys
import tempfile

SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def main():
    interrupted = 0

    def interrupt(signum, _frame):
        nonlocal interrupted
        interrupted = interrupted or signum

    for signum in SIGNALS:
        signal.signal(signum, interrupt)

    # Linux can reparent killed pipeline descendants to us for reaping.
    # On macOS launchd reaps them.
    if sys.platform == "linux":
        import ctypes

        pr_set_child_subreaper = 36
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(pr_set_child_subreaper, 1, 0, 0, 0) != 0:
            errno = ctypes.get_errno()
            raise OSError(errno, os.strerror(errno))

    with tempfile.TemporaryDirectory(prefix="octopus-provider-parity-") as scratch:
        if interrupted:
            return 128 + interrupted
        env = dict(os.environ, TMPDIR=scratch, TEST_TMP_DIR=scratch)
        process = subprocess.Popen(
            [*sys.argv[1:3], "--parity-worker"], env=env, start_new_session=True
        )
        try:
            while not interrupted:
                try:
                    status = process.wait(timeout=0.05)
                    return 128 + interrupted if interrupted else status
                except subprocess.TimeoutExpired:
                    pass
        finally:
            if process.returncode is None:
                # Popen has not reaped the session leader, so its ID is still
                # reserved. Every worker inherits this group from the driver.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
                if sys.platform == "linux":
                    while True:
                        try:
                            os.waitpid(-1, 0)
                        except ChildProcessError:
                            break
    return 128 + interrupted


if __name__ == "__main__":
    sys.exit(main())
