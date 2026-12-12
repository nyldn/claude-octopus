#!/usr/bin/env python3
"""Bounded-concurrency suite scheduler for tests/run-all-tests.sh.

The runner execs this helper (as ``python3 -I``) only for ``--jobs=N`` with
N > 1 or ``--suite-timeout``. Each suite runs in its own session with private
TMPDIR/TEST_TMP_DIR (plus HOME and XDG roots for parallel-safe suites), a
private log that is replayed whole when the suite ends, and a deadline. Leaked
descendants are found by session, process group, parent chain and, on Linux,
an inherited token on orphans this subreaper adopts, then killed.

A runner signal (INT, TERM, HUP) stops scheduling, tears down every in-flight
suite, writes ``interrupted`` records, removes the temp root and re-raises the
signal so callers observe signal termination.
"""

from __future__ import annotations

import argparse
import ctypes
import fcntl
import json
import math
import os
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

RED = "\033[0;31m"
GREEN = "\033[0;32m"
YELLOW = "\033[1;33m"
BLUE = "\033[0;34m"
CYAN = "\033[0;36m"
NC = "\033[0m"
RULE = "━" * 56
TOKEN_VAR = "OCTO_RUNNER_SUITE_TOKENS"
LINUX = sys.platform.startswith("linux")
INTERRUPT_GRACE = 0.15  # run-ci-step.py sends SIGKILL 0.5s after its TERM
LEAK_GRACE = 0.5


def positive_seconds(value: str) -> float:
    seconds = float(value)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError(value)
    return seconds


def out(data) -> None:
    """Write to stdout; a closed pipe must not abort teardown or reporting."""
    if isinstance(data, str):
        data = data.encode("utf-8", "replace")
    try:
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
    except (BrokenPipeError, OSError, ValueError):
        pass


def err(text: str) -> None:
    try:
        sys.stderr.write(text + "\n")
        sys.stderr.flush()
    except (OSError, ValueError):
        pass


# ---------------------------------------------------------------- processes

def proc_table():
    """Return {pid: (ppid, pgid, sid, state)} for live processes."""
    table = {}
    if LINUX:
        for name in os.listdir("/proc"):
            if not name.isdigit():
                continue
            try:
                with open(f"/proc/{name}/stat", "rb") as handle:
                    data = handle.read().decode("latin1")
            except OSError:
                continue
            fields = data[data.rfind(")") + 2:].split()
            if len(fields) >= 4:
                table[int(name)] = (int(fields[1]), int(fields[2]), int(fields[3]), fields[0])
        return table
    # shortcut: without /proc, a descendant that setsid()s and loses its parent
    # escapes to launchd; add a platform reaper (kqueue NOTE_TRACK) if that bites.
    try:
        rows = subprocess.run(
            ["ps", "-ax", "-o", "pid=,ppid=,pgid=,sess=,stat="],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=False,
        ).stdout.decode("latin1").splitlines()
    except (OSError, subprocess.SubprocessError):
        return table
    for row in rows:
        parts = row.split()
        if len(parts) >= 5 and all(p.lstrip("-").isdigit() for p in parts[:4]):
            table[int(parts[0])] = (int(parts[1]), int(parts[2]), int(parts[3]), parts[4][:1])
    return table


def env_tokens(pid: int):
    try:
        with open(f"/proc/{pid}/environ", "rb") as handle:
            data = handle.read()
    except OSError:
        return ()
    prefix = TOKEN_VAR.encode() + b"="
    for item in data.split(b"\0"):
        if item.startswith(prefix):
            return item[len(prefix):].decode("latin1").split()
    return ()


def members(leader: int, token: str, table, all_orphans=False):
    """PIDs owned by one suite: session, group, adopted token orphans, children.

    all_orphans (final sweep, no suite running) claims every adopted orphan.
    """
    me = os.getpid()
    found = set()
    for pid, (ppid, pgid, sid, state) in table.items():
        if pid == me or state == "Z":
            continue
        if leader > 0 and (sid == leader or pgid == leader):
            found.add(pid)
        elif LINUX and ppid == me and pid not in RUNNING_LEADERS:
            if all_orphans or token in env_tokens(pid):
                found.add(pid)
    changed = True
    while changed:
        changed = False
        for pid, (ppid, _pgid, _sid, state) in table.items():
            if pid not in found and pid != me and state != "Z" and ppid in found:
                found.add(pid)
                changed = True
    return found


def signal_all(pids, signum) -> None:
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


def reap_children() -> None:
    """Reap adopted orphans and finished leaders without blocking."""
    while True:
        try:
            pid, status = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            return
        except InterruptedError:
            continue
        if pid == 0:
            return
        suite = RUNNING_LEADERS.pop(pid, None)
        if suite is not None:
            suite.finish_status(status)


def teardown(leader: int, token: str, grace: float, orphans=False) -> None:
    """TERM the suite's processes, wait up to grace, then KILL to a fixpoint."""
    pids = members(leader, token, proc_table(), orphans)
    if not pids:
        return
    signal_all(pids, signal.SIGTERM)
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        reap_children()
        if not members(leader, token, proc_table(), orphans):
            return
        time.sleep(0.02)
    for _ in range(50):
        reap_children()
        pids = members(leader, token, proc_table(), orphans)
        if not pids:
            return
        signal_all(pids, signal.SIGSTOP)
        signal_all(members(leader, token, proc_table(), orphans) | pids, signal.SIGKILL)
        time.sleep(0.01)


# ------------------------------------------------------------------- report

def finalize_case_file(path: str) -> bool:
    """Keep only complete JSON object lines; drop the file when none remain."""
    try:
        with open(path, "r+b") as handle:
            data = handle.read()
            end = valid = pos = 0
            while pos < len(data):
                newline = data.find(b"\n", pos)
                if newline == -1:
                    break
                line = data[pos:newline]
                if line.strip():
                    try:
                        if not isinstance(json.loads(line.decode("utf-8")), dict):
                            break
                    except ValueError:
                        break
                    valid += 1
                pos = newline + 1
                if valid:
                    end = pos
            if valid:
                handle.truncate(end)
    except OSError:
        valid = 0
    if not valid:
        try:
            os.unlink(path)
        except OSError:
            pass
    return bool(valid)


def append_record(path: str, record: dict) -> bool:
    """Append one line under flock, rolling back a short write."""
    data = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    if hasattr(signal, "SIGXFSZ"):
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    try:
        fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_APPEND, 0o666)
    except OSError:
        return False
    try:
        deadline = time.monotonic() + 2.0
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    return False
                time.sleep(0.01)
        size = os.fstat(fd).st_size
        if size and os.pread(fd, 1, size - 1) != b"\n":
            return False
        try:
            os.lseek(fd, 0, os.SEEK_END)
            view = memoryview(data)
            while view:
                written = os.write(fd, view)
                if written <= 0:
                    raise OSError("short write")
                view = view[written:]
        except OSError:
            try:
                os.ftruncate(fd, size)
            except OSError:
                pass
            return False
        return True
    finally:
        os.close(fd)


def last_started_case(path: str):
    try:
        with open(path, "rb") as handle:
            line = handle.readline().rstrip(b"\n").decode("utf-8")
        value = json.loads(line)
        return value if isinstance(value, str) else None
    except (OSError, ValueError):
        return None


def remove_tree(path: str) -> None:
    """Remove a temp tree even when a suite left unreadable directories."""
    def fix(_func, target, _exc):
        # Restore owner access; the next rmtree pass removes what this unblocks.
        for item in (os.path.dirname(target), target):
            try:
                if os.path.isdir(item) and not os.path.islink(item):
                    os.chmod(item, 0o700)
            except OSError:
                pass
    handler = {"onexc": fix} if sys.version_info >= (3, 12) else {"onerror": fix}
    for _ in range(8):
        if not os.path.lexists(path):
            return
        try:
            shutil.rmtree(path, **handler)
        except OSError:
            pass


# -------------------------------------------------------------------- suites

class Suite:
    def __init__(self, index: int, path: str, suite_id: str, serial: bool, isolate_home: bool):
        self.index = index
        self.path = path
        self.suite_id = suite_id
        self.serial = serial
        self.isolate_home = isolate_home
        self.token = secrets.token_hex(8)
        self.proc = None
        self.pid = 0
        self.root = ""
        self.log_path = ""
        self.case_file = ""
        self.start = 0.0
        self.rc = None
        self.timed_out = False

    def finish_status(self, status: int) -> None:
        if os.WIFSIGNALED(status):
            self.rc = 128 + os.WTERMSIG(status)
        else:
            self.rc = os.WEXITSTATUS(status)
        if self.proc is not None:
            self.proc.returncode = self.rc


RUNNING_LEADERS = {}


class Scheduler:
    def __init__(self, args):
        self.args = args
        self.jobs = args.jobs
        self.timeout = args.suite_timeout
        self.report = args.report_jsonl or ""
        self.signum = 0
        self.passed = self.failed = self.cancelled = self.total = 0
        self.report_failed = False
        self.timings = []
        self.running = []
        base = os.path.abspath(os.environ.get("TMPDIR") or "/tmp")
        self.temp_root = tempfile.mkdtemp(prefix="octo-parallel.", dir=base)
        if self.report:
            self.log_dir = self.report + ".logs"
            os.makedirs(self.log_dir, mode=0o700, exist_ok=True)
        else:
            self.log_dir = os.path.join(self.temp_root, "logs")
            os.mkdir(self.log_dir, 0o700)

    # ---------------------------------------------------------------- launch
    def launch(self, suite: Suite) -> None:
        suite.root = os.path.join(self.temp_root, f"s{suite.index}")
        tmp = os.path.join(suite.root, "tmp")
        os.makedirs(os.path.join(tmp, "octopus-tests"), mode=0o700)
        env = dict(os.environ)
        env.update(TMPDIR=tmp, TEST_TMP_DIR=os.path.join(tmp, "octopus-tests"))
        if suite.isolate_home:
            for key, sub in (("HOME", "home"), ("XDG_CONFIG_HOME", "xdg/config"),
                             ("XDG_CACHE_HOME", "xdg/cache"), ("XDG_STATE_HOME", "xdg/state")):
                env[key] = os.path.join(suite.root, sub)
                os.makedirs(env[key], mode=0o700)
        env[TOKEN_VAR] = (env.get(TOKEN_VAR, "") + " " + suite.token).strip()
        for key in ("OCTO_CASE_TIMING_FILE", "OCTO_LAST_CASE_FILE", "OCTO_TEST_REPORT_JSONL"):
            env.pop(key, None)
        if self.report:
            fd, suite.case_file = tempfile.mkstemp(prefix="suite.", dir=self.report + ".cases")
            os.close(fd)
            env["OCTO_CASE_TIMING_FILE"] = suite.case_file
            env["OCTO_LAST_CASE_FILE"] = suite.case_file + ".last"
        if suite.suite_id.startswith("live/"):
            env.pop("OCTOPUS_SKIP_PROVIDER_PROBES", None)
        else:
            env["OCTOPUS_SKIP_PROVIDER_PROBES"] = "true"
        fd, suite.log_path = tempfile.mkstemp(prefix="suite.", suffix=".log", dir=self.log_dir)
        try:
            suite.start = time.monotonic()
            suite.proc = subprocess.Popen(
                [self.args.bash, suite.path], stdin=subprocess.DEVNULL, stdout=fd,
                stderr=subprocess.STDOUT, env=env, close_fds=True, start_new_session=True,
            )
        finally:
            os.close(fd)
        suite.pid = suite.proc.pid
        RUNNING_LEADERS[suite.pid] = suite
        self.running.append(suite)

    # ---------------------------------------------------------------- finish
    def complete(self, suite: Suite, status: str, grace: float) -> None:
        """Tear down, report, replay output, and release one suite."""
        if suite.rc is None:
            teardown(suite.pid, suite.token, grace)
            reap_children()
            if suite.rc is None:  # leader survived KILL bookkeeping; reap it directly
                try:
                    _pid, raw = os.waitpid(suite.pid, 0)
                    RUNNING_LEADERS.pop(suite.pid, None)
                    suite.finish_status(raw)
                except ChildProcessError:
                    suite.rc = 128 + signal.SIGKILL
        else:
            teardown(suite.pid, suite.token, grace)
        duration_ms = int((time.monotonic() - suite.start) * 1000)
        self.running.remove(suite)
        rc = suite.rc
        if status == "timeout":
            rc = 124
        elif status == "interrupted":
            rc = 128 + (self.signum or signal.SIGTERM)
        elif status is None:
            status = "pass" if rc == 0 else ("timeout" if rc == 124 else "fail")
        self.total += 1
        self.timings.append((duration_ms // 1000, suite.suite_id))
        if status == "pass":
            self.passed += 1
        elif status == "interrupted":
            self.cancelled += 1
        else:
            self.failed += 1
        if self.report:
            last = None
            if status != "pass":
                last = last_started_case(suite.case_file + ".last")
            try:
                os.unlink(suite.case_file + ".last")
            except OSError:
                pass
            cases = suite.case_file if finalize_case_file(suite.case_file) else None
            record = {
                "suite_id": suite.suite_id,
                "category": suite.suite_id.split("/", 1)[0] if "/" in suite.suite_id else "root",
                "status": status, "exit_code": rc, "duration_ms": duration_ms,
                "log_path": suite.log_path, "last_started_case": last,
                "cases_jsonl": cases, "timed_out": suite.timed_out,
            }
            if not append_record(self.report, record):
                self.report_failed = True
                err(f"{RED}Warning: failed to append suite record to --report-jsonl: {self.report}{NC}")
        self.replay(suite, status)
        remove_tree(suite.root)
        if not self.report:
            try:
                os.unlink(suite.log_path)
            except OSError:
                pass

    def replay(self, suite: Suite, status: str) -> None:
        out(f"\n{BLUE}{RULE}{NC}\n{CYAN}Running: {suite.suite_id}{NC}\n{BLUE}{RULE}{NC}\n\n")
        try:
            with open(suite.log_path, "rb") as handle:
                shutil.copyfileobj(handle, _StdoutBytes())
        except OSError:
            pass
        colour, label = {
            "pass": (GREEN, "PASS"), "timeout": (RED, "TIMEOUT"),
            "interrupted": (YELLOW, "INTERRUPTED"),
        }.get(status, (RED, "FAIL"))
        detail = f" (exceeded --suite-timeout={self.timeout:g}s)" if suite.timed_out else ""
        out(f"\n{colour}  {label}: {suite.suite_id}{detail}{NC}\n")
        if status == "timeout":
            out(f"{RED}  FAIL: {suite.suite_id}{NC}\n")

    # ------------------------------------------------------------------ loop
    def on_signal(self, signum, _frame) -> None:
        if not self.signum:
            self.signum = signum

    def run(self, suites) -> int:
        for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(name, self.on_signal)
        signal.signal(signal.SIGPIPE, signal.SIG_IGN)
        if LINUX:
            try:
                ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0)  # PR_SET_CHILD_SUBREAPER
            except (OSError, AttributeError):
                pass
        pending = list(suites)
        fail_fast_hit = False
        try:
            while (pending or self.running) and not self.signum:
                reap_children()
                now = time.monotonic()
                for suite in list(self.running):
                    if suite.rc is not None:
                        self.complete(suite, None, LEAK_GRACE)
                        if self.args.fail_fast and self.failed:
                            fail_fast_hit = True
                    elif self.timeout and now - suite.start >= self.timeout:
                        suite.timed_out = True
                        self.complete(suite, "timeout", LEAK_GRACE)
                        if self.args.fail_fast:
                            fail_fast_hit = True
                    if fail_fast_hit or self.signum:
                        break
                if fail_fast_hit or self.signum:
                    break
                while pending and not self.signum:
                    head = pending[0]
                    if head.serial:
                        if self.running:
                            break
                    elif len(self.running) >= self.jobs or any(s.serial for s in self.running):
                        break
                    self.launch(pending.pop(0))
                    if head.serial:
                        break
                time.sleep(0.02)
        finally:
            if self.signum or fail_fast_hit:
                for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
                    signal.signal(name, signal.SIG_IGN)
            for suite in list(self.running):
                self.complete(suite, "interrupted", INTERRUPT_GRACE)
            # Any adopted orphan left now belongs to a finished suite.
            teardown(0, "", INTERRUPT_GRACE, orphans=True)
            reap_children()
            remove_tree(self.temp_root)
        if self.signum:
            err(f"{YELLOW}Interrupted by signal {self.signum}; stopped in-flight suites{NC}")
            return -self.signum
        if fail_fast_hit:
            out(f"\n{YELLOW}--fail-fast: stopping after first failure{NC}\n")
        self.summary()
        if self.report_failed:
            err(f"{RED}Error: --report-jsonl output is incomplete: {self.report}{NC}")
        if self.failed or fail_fast_hit:
            return 1
        return 2 if self.report_failed else 0

    def summary(self) -> None:
        lines = [
            "", "", f"{CYAN}╔══════════════════════════════════════════════════════════╗{NC}",
            f"{CYAN}║                    Final Summary                         ║{NC}",
            f"{CYAN}╚══════════════════════════════════════════════════════════╝{NC}", "",
            f"Total test suites: {BLUE}{self.total}{NC}",
            f"Passed:            {GREEN}{self.passed}{NC}",
            f"Failed:            {RED}{self.failed}{NC}",
        ]
        if self.cancelled:
            lines.append(f"Cancelled:         {YELLOW}{self.cancelled}{NC}")
        lines += ["", "Slowest suites:"]
        for seconds, name in sorted(self.timings, key=lambda t: (-t[0], t[1]))[:10]:
            lines.append(f"  {seconds}s {name}")
        lines.append("")
        if self.failed or self.cancelled:
            lines.append(f"{RED}  SOME TESTS FAILED  {NC}")
        else:
            lines.append(f"{GREEN}  ALL TESTS PASSED  {NC}")
        out("\n".join(lines) + "\n\n")


class _StdoutBytes:
    def write(self, data) -> int:
        out(data)
        return len(data)


def load_serial_manifest(path: str, script_dir: str):
    entries = set()
    if not os.path.exists(path):
        return entries
    with open(path, "r", encoding="utf-8") as handle:
        for raw in handle:
            entry = raw.strip()
            if not entry or entry.startswith("#"):
                continue
            name = os.path.basename(entry)
            if (entry.startswith("/") or ".." in entry.split("/")
                    or not (name.startswith("test-") or name.startswith("validate-"))
                    or not entry.endswith(".sh")
                    or not os.path.isfile(os.path.join(script_dir, entry))):
                raise ValueError(f"Stale serial-only suite entry: {entry}")
            entries.add(entry)
    return entries


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, required=True)
    parser.add_argument("--suite-timeout", type=positive_seconds, default=None)
    parser.add_argument("--fail-fast", action="store_true")
    parser.add_argument("--report-jsonl", default="")
    parser.add_argument("--script-dir", required=True)
    parser.add_argument("--serial-file", required=True)
    parser.add_argument("--bash", default="bash")
    parser.add_argument("suites", nargs="*")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be a positive integer")
    try:
        serial = load_serial_manifest(args.serial_file, args.script_dir)
    except (OSError, ValueError) as error:
        err(f"{RED}{error}{NC}")
        return 1
    prefix = args.script_dir.rstrip("/") + "/"
    suites = []
    for index, path in enumerate(args.suites, 1):
        suite_id = path[len(prefix):] if path.startswith(prefix) else path
        is_serial = suite_id in serial or suite_id.startswith("live/")
        suites.append(Suite(index, path, suite_id, is_serial, isolate_home=not is_serial))
    scheduler = Scheduler(args)
    status = scheduler.run(suites)
    if status < 0:
        try:
            sys.stdout.flush()
        except (OSError, ValueError):
            pass
        signal.signal(-status, signal.SIG_DFL)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, [-status])
        os.kill(os.getpid(), -status)
        time.sleep(1)
        return 128 - status
    return status


if __name__ == "__main__":
    sys.exit(main())
