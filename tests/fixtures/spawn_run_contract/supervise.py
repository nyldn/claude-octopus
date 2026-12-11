"""Own the suite's temp files and process session across INT and TERM."""

import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def stop_session(child):
    # Spawn workers and timeout supervisors create separate process groups.
    # Session membership also covers children reparented when a launcher exits.
    deadline = time.monotonic() + 5
    while True:
        child.poll()
        rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,stat="], text=True)
        found = False
        for row in rows.splitlines():
            pid, state = row.split()
            if state.startswith("Z"):
                continue
            pid = int(pid)
            try:
                same_session = os.getsid(pid) == child.pid
            except (ProcessLookupError, PermissionError):
                continue
            if not same_session:
                continue
            try:
                os.kill(pid, signal.SIGKILL)
                found = True
            except ProcessLookupError:
                pass
        if not found:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("spawn fixture processes survived teardown")
        time.sleep(0.02)


def main():
    interrupted = 0

    def interrupt(signum, _frame):
        nonlocal interrupted
        interrupted = interrupted or signum

    signal.signal(signal.SIGINT, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
    base = Path(tempfile.gettempdir()).resolve()
    # The Linux projection test uses bwrap, which hides /tmp from the provider.
    if sys.platform.startswith("linux") and Path("/tmp") in (base, *base.parents):
        base = Path("/var/tmp")

    with tempfile.TemporaryDirectory(prefix="octopus-spawn-contract.", dir=base) as root:
        env = dict(os.environ, TMPDIR=root, TEST_TMP_DIR=f"{root}/fixtures")
        child = subprocess.Popen([*sys.argv[1:], "--fixture-child"],
                                 env=env, start_new_session=True)
        try:
            while not interrupted:
                try:
                    child.wait(timeout=0.1)
                    break
                except subprocess.TimeoutExpired:
                    pass
        finally:
            stop_session(child)
            child.wait()
    return 128 + interrupted if interrupted else child.returncode


if __name__ == "__main__":
    sys.exit(main())
