"""Own the suite's temp files and process session across interrupts."""

import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback


class Interrupted(Exception):
    """Wake the outer supervisor immediately when it is waiting."""


def session_members(session):
    if sys.platform.startswith("linux"):
        # getsid is cheaper than opening stat for every process on a busy host.
        with os.scandir("/proc") as entries:
            for entry in entries:
                if not entry.name.isdecimal():
                    continue
                pid = int(entry.name)
                try:
                    if os.getsid(pid) == session:
                        stat = Path(entry.path, "stat").read_bytes()
                        yield pid, stat.rsplit(b")", 1)[1].split()[0] == b"Z"
                except (ProcessLookupError, FileNotFoundError, PermissionError):
                    continue
    else:
        # On macOS, stop_session checks getsid before signaling each candidate.
        rows = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "stat="], text=True
        )
        for row in rows.splitlines():
            parts = row.split()
            if len(parts) < 2 or not parts[0].isdecimal():
                continue
            yield int(parts[0]), parts[1].startswith("Z")


def stop_session(session):
    # The watchdog is in a different group, but keeps the session ID alive
    # even if the suite leader has already exited.
    try:
        os.killpg(session, signal.SIGKILL)
    except ProcessLookupError:
        pass

    deadline = time.monotonic() + 5
    watchdog = os.getpid()
    while True:
        found = False
        for pid, zombie in session_members(session):
            if pid == watchdog or zombie:
                continue
            try:
                if os.getsid(pid) == session:
                    os.kill(pid, signal.SIGKILL)
                    found = True
            except (ProcessLookupError, PermissionError):
                continue
        if not found:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("advisor and event fixture processes survived teardown")
        time.sleep(0.01)


def watch_session(control, result, root, session):
    # Leave the suite's process group before processing EOF. Only the outer
    # supervisor owns the control pipe's write end.
    os.setpgrp()
    logs = Path(root, "fixtures")
    latest = {}
    marker = "▶ ".encode()
    # The CI runner closes its output pipe before signaling a timeout.
    # Publish progress while the suite is still running.
    while not select.select([control], [], [], 0.25)[0]:
        try:
            for log in sorted(logs.glob("worker-*.log")):
                for line in reversed(log.read_bytes().split(b"\n")[:-1]):
                    _, prefix, case = line.partition(marker)
                    if not prefix:
                        continue
                    case = case.split(b"\x1b", 1)[0]
                    if latest.get(log) != case:
                        latest[log] = case
                        group = os.fsencode(log.stem[len("worker-"):])
                        os.write(2, b"[group " + group + b"] " + marker + case + b"\n")
                    break
        except OSError:
            # A closed pipe or terminal must not prevent session cleanup.
            break
    interrupted = os.read(control, 1) != b"0"
    tails = []
    try:
        stop_session(session)
        if interrupted:
            for log in sorted(logs.glob("worker-*.log")):
                with log.open("rb") as stream:
                    stream.seek(max(0, log.stat().st_size - 4096))
                    tails.append(b"\nInterrupted " + os.fsencode(log.name) + b" tail:\n" + stream.read())
    finally:
        shutil.rmtree(root, ignore_errors=True)
        if os.path.exists(root):
            raise RuntimeError(f"could not remove {root}")
    try:
        for tail in tails:
            os.write(2, tail)
    except OSError:
        # The CI runner may have already closed its output pipe.
        pass
    try:
        os.write(result, b"0")
    except BrokenPipeError:
        pass  # The outer supervisor was killed.


def launch_fixture(control, result):
    os.setsid()
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, signal.SIG_DFL)

    base = Path(tempfile.gettempdir()).resolve()
    # Avoid stray host Git repositories above the temp dir (e.g. /tmp/.git) while
    # preserving any usable caller-configured TMPDIR outside a Git worktree.
    in_git_tree = any((ancestor / ".git").exists() for ancestor in (base, *base.parents))
    if sys.platform.startswith("linux") and in_git_tree:
        fallback = Path("/var/tmp").resolve()
        if fallback.is_dir() and os.access(fallback, os.W_OK | os.X_OK):
            base = fallback

    root = tempfile.mkdtemp(prefix="octopus-advisor-events.", dir=base)
    session = os.getpid()
    try:
        watchdog = os.fork()
    except OSError:
        shutil.rmtree(root)
        raise
    if watchdog == 0:
        watch_session(control, result, root, session)
        return

    os.close(control)
    os.close(result)
    cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count()
    env = dict(
        os.environ, TMPDIR=root, TEST_TMP_DIR=f"{root}/fixtures",
        OCTO_FIXTURE_WORKERS=str(min(3, cpus or 1)),
    )
    os.execvpe(sys.argv[1], [*sys.argv[1:], "--fixture-child"], env)


def main():
    interrupted = 0
    waiting = False

    def interrupt(signum, _frame):
        nonlocal interrupted
        if not interrupted:
            interrupted = signum
            if waiting:
                raise Interrupted

    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, interrupt)

    control_read, control_write = os.pipe()
    result_read, result_write = os.pipe()
    fixture = os.fork()
    if fixture == 0:
        try:
            os.close(control_write)
            os.close(result_read)
            launch_fixture(control_read, result_write)
        except BaseException:
            traceback.print_exc()
            os._exit(1)
        os._exit(0)

    os.close(control_read)
    os.close(result_write)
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
        if not interrupted:
            try:
                os.write(control_write, b"0")
            except BrokenPipeError:
                pass
        os.close(control_write)
        cleaned = os.read(result_read, 1)
        os.close(result_read)

    if interrupted:
        # A handler can run just after waitpid has already reaped the fixture.
        try:
            os.waitpid(fixture, 0)
        except ChildProcessError:
            pass
        if cleaned != b"0":
            try:
                os.write(
                    sys.stderr.fileno(),
                    b"advisor and event fixture watchdog did not complete teardown\n",
                )
            except OSError:
                pass
        return 128 + interrupted
    if cleaned != b"0":
        raise RuntimeError("advisor and event fixture watchdog did not complete teardown")
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
