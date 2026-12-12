"""Own the suite's temp files and process session across interrupts."""

import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback


class Interrupted(Exception):
    """Wake the outer supervisor immediately when it is waiting."""


def session_members(session, known=None):
    watchdog = os.getpid()
    if known is None:
        known = {session}
    if sys.platform.startswith("linux"):
        # getsid is cheaper than opening stat for every process on a busy host.
        with os.scandir("/proc") as entries:
            for entry in entries:
                if not entry.name.isdecimal():
                    continue
                pid = int(entry.name)
                if pid == watchdog:
                    continue
                try:
                    if os.getsid(pid) != session:
                        continue
                except (ProcessLookupError, PermissionError):
                    continue
                known.add(pid)
                try:
                    stat = Path(entry.path, "stat").read_bytes()
                    zombie = stat.rsplit(b")", 1)[1].split()[0] == b"Z"
                except (ProcessLookupError, FileNotFoundError, PermissionError):
                    # Confirmed session member vanished before stat read; rescan.
                    yield pid, False
                    continue
                yield pid, zombie
    else:
        # Use separate -o flags: BSD/macOS ps treats everything after the first '='
        # as the header text for that column, so "-o pid=,stat=" emits only pid.
        cmd = [
            "/bin/ps",
            "-ax",
            "-o",
            "pid=",
            "-o",
            "ppid=",
            "-o",
            "pgid=",
            "-o",
            "sess=",
            "-o",
            "stat=",
        ]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        rows, _ = proc.communicate()
        has_sess = proc.returncode == 0
        if not has_sess:
            cmd = ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="]
            proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True)
            rows, _ = proc.communicate()
            if proc.returncode != 0:
                raise subprocess.CalledProcessError(proc.returncode, cmd, output=rows)
        scanner_pid = proc.pid

        parsed = []
        watchdog_sess = ""
        sess_values = set()
        for row in rows.splitlines():
            parts = row.split()
            if has_sess:
                if len(parts) < 5 or not (
                    parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()
                ):
                    continue
                pid, ppid, pgid, sess, stat = (
                    int(parts[0]),
                    int(parts[1]),
                    int(parts[2]),
                    parts[3],
                    parts[4],
                )
                sess_values.add(sess)
                if pid == watchdog:
                    watchdog_sess = sess
            else:
                if len(parts) < 4 or not (
                    parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()
                ):
                    continue
                pid, ppid, pgid, sess, stat = (
                    int(parts[0]),
                    int(parts[1]),
                    int(parts[2]),
                    "",
                    parts[3],
                )
            parsed.append((pid, ppid, pgid, sess, stat))

        use_sess = (
            has_sess
            and bool(watchdog_sess)
            and watchdog_sess not in ("0", "0x0")
            and len(sess_values) > 1
        )
        for pid, ppid, pgid, sess, stat in parsed:
            if pid in (watchdog, scanner_pid):
                continue
            zombie = stat.startswith("Z")
            if use_sess:
                if sess != watchdog_sess:
                    continue
                known.add(pid)
                yield pid, zombie
                continue
            if zombie:
                continue
            try:
                sid = os.getsid(pid)
            except ProcessLookupError:
                if pgid == session or pid in known or ppid in known:
                    yield pid, False
                continue
            except PermissionError:
                continue
            if sid == session:
                known.add(pid)
                yield pid, False


def stop_session(session):
    # The watchdog is in a different group, but keeps the session ID alive
    # even if the suite leader has already exited.
    try:
        os.killpg(session, signal.SIGKILL)
    except ProcessLookupError:
        pass

    deadline = time.monotonic() + 5
    watchdog = os.getpid()
    known = {session}
    while True:
        found = False
        for pid, zombie in session_members(session, known):
            if pid == watchdog or zombie:
                continue
            try:
                if os.getsid(pid) == session:
                    os.kill(pid, signal.SIGKILL)
                    found = True
            except ProcessLookupError:
                # The member exited during the scan. Rescan for children it forked.
                found = True
            except PermissionError:
                continue
        if not found:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("spawn fixture processes survived teardown")
        time.sleep(0.01)


def watch_session(control, result, root, session):
    # Leave the suite's process group before processing EOF. Only the outer
    # supervisor owns the control pipe's write end.
    os.setpgrp()
    os.read(control, 1)
    stop_session(session)
    shutil.rmtree(root)
    try:
        os.write(result, b"0")
    except BrokenPipeError:
        pass  # The outer supervisor was killed.


def launch_fixture(control, result):
    os.setsid()
    reset_signals = [signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT, signal.SIGPIPE]
    if hasattr(signal, "SIGXFSZ"):
        reset_signals.append(signal.SIGXFSZ)
    for signum in reset_signals:
        signal.signal(signum, signal.SIG_DFL)

    base = Path(tempfile.gettempdir()).resolve()
    # The Linux projection test uses bwrap, which replaces /tmp, /dev (including
    # /dev/shm), and /proc, hiding sibling provider fixtures from the sandbox.
    if sys.platform.startswith("linux"):
        hidden_mounts = {
            path
            for raw in ("/tmp", "/dev", "/proc")
            for path in (Path(raw), Path(raw).resolve())
        }
        if any(mount == base or mount in base.parents for mount in hidden_mounts):
            base = Path("/var/tmp").resolve()

    root = tempfile.mkdtemp(prefix="octopus-spawn-contract.", dir=base)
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
    env = dict(os.environ, TMPDIR=root, TEST_TMP_DIR=f"{root}/fixtures")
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
                    b"spawn fixture watchdog did not complete teardown\n",
                )
            except OSError:
                pass
        signal.signal(interrupted, signal.SIG_DFL)
        os.kill(os.getpid(), interrupted)
        return 128 + interrupted
    if cleaned != b"0":
        raise RuntimeError("spawn fixture watchdog did not complete teardown")
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
