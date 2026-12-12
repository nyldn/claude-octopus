"""Run isolated Doctor fixtures concurrently and report in suite order."""

import ctypes
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

GROUPS = (
    ("standalone",),
    ("probe-errors",),
    ("providers", "error"),
    ("providers", "stall"),
    ("state",),
    *(("version-failures", category) for category in ("config", "skills", "agents", "")),
    ("status-127",),
    *(("missing-client", category) for category in ("smoke", "config", "skills", "agents", "")),
    ("claude-deadline",),
    ("help-and-codex",),
    ("home-and-factory",),
    ("factory-deadline",),
    ("smoke-cache",),
    ("gateway",),
    *(("bare-key", key) for key in ("unset", "empty", "key")),
    ("bare-helper",),
    ("sourced",),
    ("live",),
    ("broken-helpers",),
    ("static",),
)
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
DEADLINES = {"claude-deadline", "factory-deadline"}
LINUX = sys.platform.startswith("linux")


def diagnostic(message):
    try:
        os.write(sys.stderr.fileno(), f"{message}\n".encode())
    except OSError:
        pass


def session_members(session):
    if LINUX:
        for entry in Path("/proc").iterdir():
            if not entry.name.isdigit():
                continue
            try:
                fields = (entry / "stat").read_bytes().rsplit(b")", 1)[1].split()
            except (FileNotFoundError, ProcessLookupError, PermissionError):
                continue
            if fields[0] not in (b"Z", b"X") and int(fields[3]) == session:
                yield int(entry.name)
    else:
        records = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "stat="], text=True,
        )
        for record in records.splitlines():
            pid, state = record.split()
            if "Z" not in state and pid != str(session):
                try:
                    if os.getsid(int(pid)) == session:
                        yield int(pid)
                except ProcessLookupError:
                    pass


def stop_session():
    # This process is the session leader and keeps its ID reserved. Bash's
    # version-probe supervisor creates new process groups inside the session.
    session = os.getpid()
    deadline = time.monotonic() + 5
    while True:
        members = [pid for pid in session_members(session) if pid != session]
        if not members:
            return
        for pid in members:
            try:
                if LINUX:
                    fd = os.pidfd_open(pid)
                    try:
                        if os.getsid(pid) == session:
                            signal.pidfd_send_signal(fd, signal.SIGKILL)
                    finally:
                        os.close(fd)
                else:
                    if os.getsid(pid) == session:
                        os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if time.monotonic() >= deadline:
            raise TimeoutError("Doctor fixture processes did not exit")
        time.sleep(0.01)


def owner_exited(timeout=0):
    # The only writer is the foreground process. EOF also covers SIGKILL.
    return bool(select.select([sys.stdin], [], [], timeout)[0])


def run_groups(command, root):
    reports = [root / str(index) for index in range(len(GROUPS))]
    started = str(int(time.time()))

    def launch(args, tmp, **kwargs):
        return subprocess.Popen(
            [*command, *args], stdin=subprocess.DEVNULL,
            env={**os.environ, "TEST_TMP_DIR": str(tmp)}, **kwargs,
        )

    # Start expensive whole-Doctor runs first. Keep the one-second stalls on
    # their own, after the pool has drained, to avoid competing with the pool.
    def priority(index):
        group = GROUPS[index]
        if group in (("version-failures", ""), ("missing-client", ""), ("static",), ("standalone",)):
            return 0
        if group[0] == "providers":
            return 1
        return 2

    concurrent = sorted((i for i, g in enumerate(GROUPS) if g[0] not in DEADLINES), key=priority)
    deadlines = [i for i, g in enumerate(GROUPS) if g[0] in DEADLINES]
    for indices, limit in ((concurrent, 6), (deadlines, 1)):
        pending = iter(indices)
        active = {}
        while not owner_exited():
            for index, process in list(active.items()):
                status = process.poll()
                if status is None:
                    continue
                del active[index]
                if status:
                    sys.stdout.buffer.write((reports[index] / "stdout").read_bytes())
                    diagnostic(f"Doctor fixture {GROUPS[index]} exited with status {status}")
                    return 1
            while len(active) < limit:
                index = next(pending, None)
                if index is None:
                    break
                report = reports[index]
                report.mkdir()
                with (report / "stdout").open("wb") as output:
                    active[index] = launch(["--group", *GROUPS[index]], report / "fixture", stdout=output)
            if not active:
                break
            if owner_exited(0.025):
                return 1
        else:
            return 1

    report = launch(["--report", started, *map(str, reports)], root / "report")
    while report.poll() is None:
        if owner_exited(0.025):
            return 1
    return report.returncode


def worker(command):
    if LINUX:
        # Reap orphaned grandchildren after interrupting the private session.
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(36, 1, 0, 0, 0):  # PR_SET_CHILD_SUBREAPER
            raise OSError(ctypes.get_errno(), "cannot enable fixture child reaping")
    base = Path(os.environ.get("TEST_TMP_DIR") or os.environ.get("TMPDIR") or "/tmp").resolve()
    base.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="doctor-early-dispatch-", dir=base))
    try:
        return run_groups(command, root)
    finally:
        try:
            stop_session()
            if LINUX:
                try:
                    while os.waitpid(-1, 0)[0]:
                        pass
                except ChildProcessError:
                    pass
        finally:
            shutil.rmtree(root)


def main(command):
    caller = os.getppid()
    interrupted = None

    def interrupt(signum, _frame):
        nonlocal interrupted
        if interrupted is None:
            interrupted = signum

    for signum in SIGNALS:
        signal.signal(signum, interrupt)
    with subprocess.Popen(
        [sys.executable, "-B", __file__, "--worker", *command],
        stdin=subprocess.PIPE, start_new_session=True,
    ) as process:
        while process.poll() is None:
            if interrupted is not None or os.getppid() != caller:
                process.stdin.close()
                process.wait()
                break
            time.sleep(0.025)
        return 128 + interrupted if interrupted is not None else process.returncode


if __name__ == "__main__":
    args = sys.argv[1:]
    sys.exit(worker(args[1:]) if args[0] == "--worker" else main(args))
