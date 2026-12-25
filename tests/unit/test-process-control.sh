#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: native process control and probe cancellation contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   process-control
#   probe-cancellation-cleanup

octo_groups=(process-control probe-cancellation-cleanup)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
process-control)
# Native process handles, cancellation, and bounded cleanup.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Native process control"
test_case "native identity, cancellation and failure handling"
if OCTO_PROJECT_ROOT="$SCRIPT_DIR/../.." python3 -I - <<'OCTO_INLINE_PY'
#!/usr/bin/env python3
"""Test cancellation contracts without attempting to force OS PID reuse."""

import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
HELPER = Path(os.environ["OCTO_PROJECT_ROOT"]).resolve() / "scripts/helpers/process_control.py"
control = None
if HELPER.exists():
    spec = importlib.util.spec_from_file_location("process_control", HELPER)
    control = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = control
    spec.loader.exec_module(control)


class Availability(unittest.TestCase):
    def test_identity_bound_teardown_is_packaged(self):
        self.assertTrue(HELPER.is_file(), "shared identity-bound teardown is missing")


@unittest.skipIf(control is None, "implementation not present yet")
class ProcessControlTests(unittest.TestCase):
    def setUp(self):
        self.children = []

    def tearDown(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=3)

    def child(self, code="import time; time.sleep(30)"):
        child = subprocess.Popen([sys.executable, "-c", code])
        self.children.append(child)
        return child

    def _private_group_leader(self):
        """Return a fixture only after its private session is established."""
        root = self.child("import os,time; os.setsid(); time.sleep(30)")
        deadline = time.monotonic() + 3
        while os.getpgid(root.pid) != root.pid and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(os.getpgid(root.pid), root.pid)
        return root

    def test_snapshot_is_stable_and_has_real_parent(self):
        child = self.child()
        first = control.snapshot(child.pid)
        second = control.snapshot(child.pid)
        self.assertEqual(first.token, second.token)
        self.assertEqual(first.ppid, os.getpid())

    def test_handoff_enumeration_failure_resumes_the_caller(self):
        root = self._private_group_leader()
        with mock.patch.object(control, "children", side_effect=PermissionError("denied")):
            with self.assertRaises(PermissionError):
                control.handoff_to_children(root.pid)
        self.assertFalse(control.snapshot(root.pid).stopped)
        self.assertIsNone(root.poll())

    def test_handoff_rejects_a_changed_caller_identity_without_signalling(self):
        root = self._private_group_leader()
        with mock.patch.object(control.Process, "send") as send:
            with self.assertRaises(control.StaleProcess):
                control.handoff_to_children(root.pid, "wrong-birth")
            send.assert_not_called()

    def test_handoff_cannot_freeze_its_own_process(self):
        with mock.patch.object(control.Process, "send") as send:
            with self.assertRaises(ValueError):
                control.handoff_to_children(os.getpid())
            send.assert_not_called()

    def test_quota_callback_requires_the_registered_worker_identity(self):
        """A delayed watcher must not signal a replacement worker or its child."""
        for expected in ("wrong-birth", ""):
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as temporary:
                marker = Path(temporary) / "child"
                root = self.child(
                    "import pathlib,subprocess,sys,time; "
                    "p=subprocess.Popen([sys.executable,'-c','import time; time.sleep(30)']); "
                    f"pathlib.Path({str(marker) + '.tmp'!r}).write_text(str(p.pid)); "
                    f"pathlib.Path({str(marker) + '.tmp'!r}).replace({str(marker)!r}); time.sleep(30)"
                )
                deadline = time.monotonic() + 3
                while not marker.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(marker.exists())
                with control.Process(int(marker.read_text())) as child:
                    try:
                        result = subprocess.run(
                            ["bash", "-c", 'source "$1/scripts/lib/spawn.sh"; '
                             'log() { printf "%s\\n" "$2"; }; quota_watcher_kill_spawn_children "$2" "$3"',
                             "_", str(HELPER.parents[2]), str(root.pid), expected],
                            capture_output=True, text=True, timeout=10,
                        )
                        self.assertNotEqual(result.returncode, 0, result.stderr)
                        refusal = ("worker identity no longer matches registration" if expected
                                   else "worker registration identity is missing")
                        self.assertIn(refusal, result.stderr if expected else result.stdout)
                        self.assertTrue(child.running(), "unregistered child's process was signalled")
                        self.assertFalse(control.snapshot(root.pid).stopped)
                    finally:
                        child.send(signal.SIGKILL)

    def test_handoff_does_not_kill_a_supervisor_that_still_owns_cleanup(self):
        with tempfile.TemporaryDirectory(prefix="octo-handoff-test-") as temporary:
            marker = Path(temporary) / "child"
            child_code = ("import os,pathlib,signal,time; "
                          "signal.signal(signal.SIGTERM,signal.SIG_IGN); "
                          f"pathlib.Path({str(marker) + '.tmp'!r}).write_text(str(os.getpid())); "
                          f"pathlib.Path({str(marker) + '.tmp'!r}).replace({str(marker)!r}); "
                          "time.sleep(30)")
            root = self.child(
                "import subprocess,sys,time; "
                f"p=subprocess.Popen([sys.executable,'-c',{child_code!r}]); "
                "time.sleep(30)"
            )
            deadline = time.monotonic() + 3
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(marker.exists())
            with control.Process(int(marker.read_text())) as child:
                try:
                    with mock.patch.object(control, "_wait", return_value=False):
                        self.assertEqual(control.handoff_to_children(root.pid), "survived")
                    self.assertTrue(child.running())
                    self.assertFalse(control.snapshot(root.pid).stopped)
                finally:
                    child.send(signal.SIGKILL)

    def test_expected_identity_is_required_before_binding(self):
        child = self.child()
        with self.assertRaises(control.StaleProcess):
            control.Process(child.pid, expected="not-this-process")
        self.assertIsNone(child.poll())

    def test_parent_must_match_before_admitting_descendant(self):
        child = self.child()
        with self.assertRaises(control.StaleProcess):
            control.Process(child.pid, parent=1)
        self.assertIsNone(child.poll())

    def test_bound_signal_terminates_owned_child(self):
        child = self.child()
        with control.Process(child.pid) as handle:
            self.assertTrue(handle.send(signal.SIGTERM))
            child.wait(timeout=3)
            self.assertFalse(handle.running())
            self.assertFalse(handle.send(signal.SIGKILL))

    def test_graceful_exit_does_not_pay_full_grace_delay(self):
        child = self.child()
        start = time.monotonic()
        self.assertEqual(control.terminate(child.pid, grace=3), "terminated")
        self.assertLess(time.monotonic() - start, 1.5)
        child.wait(timeout=3)

    def test_invalid_and_ancestor_roots_are_not_signalled(self):
        with mock.patch.object(control.Process, "send") as send:
            for pid in (0, 1, -1, os.getpid(), os.getppid()):
                with self.assertRaises(ValueError):
                    control.terminate(pid)
            send.assert_not_called()

    def test_out_of_range_pids_never_reach_native_conversion(self):
        with mock.patch.object(sys, "platform", "darwin"), \
             mock.patch.object(control, "_darwin_info", side_effect=AssertionError("invalid PID reached native API")):
            for pid in (2**31, 2**32, 2**63, 1.5):
                with self.assertRaises(ValueError):
                    control.snapshot(pid)

    def test_disappeared_root_is_not_replaced_by_numeric_group_kill(self):
        child = self.child()
        child.kill()
        child.wait(timeout=3)
        with mock.patch.object(os, "kill") as kill, mock.patch.object(os, "killpg") as killpg:
            self.assertEqual(control.terminate(child.pid, frozen=True), "already-exited")
            kill.assert_not_called()
            killpg.assert_not_called()

    def test_native_boundary_never_falls_back_to_numeric_kill(self):
        child = self.child()
        with control.Process(child.pid) as handle:
            with mock.patch.object(handle, "_send_native", side_effect=PermissionError("denied")), \
                 mock.patch.object(os, "kill") as kill:
                with self.assertRaises(PermissionError):
                    handle.send(signal.SIGSTOP)
                kill.assert_not_called()

    def test_terminated_tree_includes_term_ignoring_descendant(self):
        with tempfile.TemporaryDirectory(prefix="octo-control-test-") as temporary:
            marker = Path(temporary) / "child"
            root = self.child(
                "import subprocess,sys,time,pathlib,signal; "
                "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                "p=subprocess.Popen([sys.executable,'-c',"
                "'import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(30)']); "
                f"pathlib.Path({str(marker) + '.tmp'!r}).write_text(str(p.pid)); "
                f"pathlib.Path({str(marker) + '.tmp'!r}).replace({str(marker)!r}); "
                "time.sleep(30)"
            )
            deadline = time.monotonic() + 3
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(marker.exists())
            with control.Process(int(marker.read_text())) as descendant:
                try:
                    self.assertEqual(control.terminate(root.pid, grace=0.05), "terminated")
                    self.assertFalse(descendant.running())
                finally:
                    descendant.send(signal.SIGKILL)

    def test_owned_group_captures_orphan_without_signalling_another_group(self):
        """A double-forked helper stays owned by its still-live private leader."""
        unrelated = self.child()
        with tempfile.TemporaryDirectory(prefix="octo-group-test-") as temporary:
            marker = Path(temporary) / "helper"
            ready = Path(temporary) / "ready"
            root = self.child(
                "import os,pathlib,signal,time; os.setsid(); p=os.fork(); "
                "\nif p == 0:"
                "\n if os.fork() != 0: os._exit(0)"
                "\n signal.signal(signal.SIGTERM,signal.SIG_IGN)"
                f"\n pathlib.Path({str(marker) + '.tmp'!r}).write_text(str(os.getpid()))"
                f"\n pathlib.Path({str(marker) + '.tmp'!r}).replace({str(marker)!r})"
                "\n while True: time.sleep(1)"
                # Force the helper to publish before its parent reaps the
                # intermediate child. Its PID alone is not fixture readiness.
                "\ntime.sleep(0.25); os.waitpid(p,0)"
                f"\npathlib.Path({str(ready)!r}).touch()"
                "\ntime.sleep(30)"
            )
            deadline = time.monotonic() + 3
            while not (marker.exists() and ready.exists()) and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(marker.exists())
            self.assertTrue(ready.exists(), "fixture parent did not finish reaping")
            with control.Process(int(marker.read_text())) as orphan:
                try:
                    self.assertNotEqual(orphan.info.ppid, root.pid)
                    self.assertEqual(os.getpgid(orphan.info.pid), root.pid)
                    scans = []

                    def changing_groups():
                        scans.append(control.snapshot(root.pid).stopped)
                        if len(scans) == 1:
                            yield 2**30, root.pid
                        # This fixture tests native admission and signalling.
                        # Global procfs churn is covered by separate scan tests.
                        yield root.pid, root.pid
                        yield orphan.info.pid, root.pid

                    with mock.patch.object(os, "kill") as kill, \
                         mock.patch.object(os, "killpg") as killpg, \
                         mock.patch.object(control, "_process_groups", changing_groups):
                        self.assertEqual(control.terminate(root.pid, frozen=True, owned_groups=True),
                                         "terminated")
                        kill.assert_not_called()
                        killpg.assert_not_called()
                    self.assertEqual(scans, [True, True])
                    self.assertFalse(orphan.running())
                    self.assertIsNone(unrelated.poll())
                finally:
                    orphan.send(signal.SIGKILL)

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux procfs scheduling barrier")
    def test_owned_group_fork_exit_during_stat_read_cannot_hide_newborn(self):
        """A real fork after directory capture cannot yield false cleanup success."""
        unrelated = self.child()
        real_read = Path.read_bytes
        real_scan = os.scandir
        for state in ("zombie", "reaped"):
            with self.subTest(state=state), tempfile.TemporaryDirectory(prefix="octo-scan-race-") as temporary:
                directory = Path(temporary)
                root = self.child(
                    "import os,pathlib,signal,time; os.setsid(); p=os.fork()"
                    "\nif p == 0:"
                    "\n if os.fork() != 0: os._exit(0)"
                    f"\n d=pathlib.Path({temporary!r})"
                    "\n (d/'parent.tmp').write_text(str(os.getpid()))"
                    "\n (d/'parent.tmp').replace(d/'parent')"
                    "\n while not (d/'fork').exists(): time.sleep(0.005)"
                    "\n if os.fork() != 0: os._exit(0)"
                    "\n signal.signal(signal.SIGTERM,signal.SIG_IGN)"
                    "\n (d/'newborn.tmp').write_text(str(os.getpid()))"
                    "\n (d/'newborn.tmp').replace(d/'newborn')"
                    "\n while True: time.sleep(1)"
                    # An unreaped intermediate child refuses admission before
                    # the barrier. Publish readiness only after reaping it.
                    "\ntime.sleep(0.25); os.waitpid(p,0)"
                    f"\npathlib.Path({temporary!r}, 'ready').touch()"
                    "\ntime.sleep(30)"
                )
                deadline = time.monotonic() + 3
                while not ((directory / "parent").exists() and (directory / "ready").exists()) \
                        and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue((directory / "parent").exists())
                self.assertTrue((directory / "ready").exists(), "fixture parent did not finish reaping")
                parent = int((directory / "parent").read_text())
                triggered = []
                group_scan = []
                real_groups = control._process_groups

                def owned_group_scan():
                    group_scan.append(True)
                    try:
                        yield from real_groups()
                    finally:
                        group_scan.pop()

                def captured_directory(path):
                    # Freeze this directory iteration before allowing the fork.
                    # A newborn need not appear in a scan already in progress.
                    with real_scan(path) as entries:
                        captured = list(entries)
                    result = mock.MagicMock()
                    result.__enter__.return_value = captured
                    return result

                def fork_before_read(path):
                    if group_scan and str(path) == f"/proc/{parent}/stat" and not triggered:
                        triggered.append(control.snapshot(root.pid).stopped)
                        (directory / "fork").touch()
                        deadline = time.monotonic() + 3
                        while time.monotonic() < deadline:
                            try:
                                fields = real_read(path).rsplit(b")", 1)[1].split()
                                exited = fields[0] in (b"Z", b"X")
                            except FileNotFoundError:
                                exited = True
                            if exited and (directory / "newborn").exists():
                                break
                            time.sleep(0.005)
                        else:
                            self.fail("fork/exit barrier did not complete")
                        if state == "reaped":
                            # A reaped stat read has no remaining PGID evidence.
                            raise FileNotFoundError("enumerated member reaped")
                    return real_read(path)

                refused = False
                try:
                    with mock.patch.object(os, "scandir", captured_directory), \
                         mock.patch.object(control, "_process_groups", owned_group_scan), \
                         mock.patch.object(Path, "read_bytes", fork_before_read):
                        try:
                            result = control.terminate(root.pid, frozen=True, owned_groups=True)
                            self.assertEqual(result, "terminated")
                        except control.StaleProcess:
                            refused = True
                    self.assertEqual(triggered, [True], "leader must stay stopped at the barrier")
                    try:
                        with control.Process(int((directory / "newborn").read_text())) as newborn:
                            try:
                                self.assertTrue(refused or not newborn.running(),
                                                "cleanup succeeded while the unseen newborn survived")
                            finally:
                                newborn.send(signal.SIGKILL)
                    except ProcessLookupError:
                        pass  # A complete rescan is also allowed to cancel the newborn.
                    if refused:
                        deadline = time.monotonic() + 1
                        while control.snapshot(root.pid).stopped and time.monotonic() < deadline:
                            time.sleep(0.01)
                        self.assertFalse(control.snapshot(root.pid).stopped)
                    self.assertIsNone(unrelated.poll())
                finally:
                    # Also clean the orphan if a test assertion failed early.
                    for marker in ("newborn", "parent"):
                        if (directory / marker).exists():
                            try:
                                with control.Process(int((directory / marker).read_text())) as remaining:
                                    remaining.send(signal.SIGKILL)
                            except ProcessLookupError:
                                pass

    def test_owned_group_requires_live_original_leader_before_enumeration(self):
        """An exited or changed leader cannot authorize numeric group recovery."""
        leader = mock.Mock()
        leader.info.pid = 4242
        for running, pgid in [(False, 4242), (True, 4343)]:
            leader.running.return_value = running
            with mock.patch.object(os, "getpgid", return_value=pgid), \
                 mock.patch.object(control, "_process_groups") as scan:
                with self.assertRaises(control.StaleProcess):
                    list(control._owned_group_candidates([leader]))
                scan.assert_not_called()

    def test_descendant_exit_before_binding_refuses_owned_group_teardown(self):
        """A vanished private leader must not let its supervisor be killed."""
        root = self._private_group_leader()
        real_process = control.Process
        with mock.patch.object(control, "children", return_value=[2**30]), \
             mock.patch.object(control, "Process", side_effect=lambda pid, **kw:
                               real_process(pid, **kw)), \
             mock.patch.object(os, "kill") as kill, mock.patch.object(os, "killpg") as killpg:
            with self.assertRaisesRegex(control.StaleProcess, "descendant.*admission"):
                control.terminate(root.pid, frozen=True, owned_groups=True)
            kill.assert_not_called()
            killpg.assert_not_called()
        self.assertIsNone(root.poll())
        deadline = time.monotonic() + 1
        while control.snapshot(root.pid).stopped and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(control.snapshot(root.pid).stopped)

    def test_darwin_zombie_lookup_is_explicit(self):
        lib = mock.Mock()
        lib.proc_pidinfo.side_effect = lambda pid, flavor, arg, info, size: size
        with mock.patch.object(control, "_darwin", return_value=lib):
            control._darwin_info(4242, 13, control._ShortInfo)
            self.assertEqual(lib.proc_pidinfo.call_args.args[2], 0)
            control._darwin_info(4242, 13, control._ShortInfo, include_zombies=True)
            self.assertEqual(lib.proc_pidinfo.call_args.args[2], 1)

    @unittest.skipUnless(sys.platform == "darwin", "native macOS zombie lookup")
    def test_darwin_persistent_zombie_identity(self):
        root = self.child("import os,time; os.setsid(); time.sleep(0.1)")
        # Do not poll/wait: the direct child must remain an unreaped zombie.
        deadline = time.monotonic() + 3
        identity = None
        while identity is None and time.monotonic() < deadline:
            identity = control._zombie_group_identity(root.pid, root.pid)
            time.sleep(0.01)
        self.assertIsNotNone(identity)
        self.assertEqual(control._zombie_group_identity(root.pid, root.pid), identity)

    def test_owned_group_member_must_still_belong_to_bound_leader(self):
        """Membership races refuse admission before any signal is delivered."""
        leader, member = mock.Mock(), mock.Mock()
        leader.info.pid = 4242
        member.running.return_value = True
        handles = []
        with mock.patch.object(control, "_owned_group_candidates", return_value=[(4343, leader)]), \
             mock.patch.object(control, "Process", return_value=member), \
             mock.patch.object(os, "getpgid", return_value=4444), \
             mock.patch.object(os, "kill") as kill, mock.patch.object(os, "killpg") as killpg:
            with self.assertRaises(control.StaleProcess):
                control._admit_owned_group_members([leader], handles, set(), set())
            member.send.assert_not_called()
            kill.assert_not_called()
            killpg.assert_not_called()
        self.assertEqual(handles, [member], "caller retains the handle for final cleanup")

    def test_group_scan_preserves_exited_members_for_rescan(self):
        """A zombie snapshot row must not disappear before group admission."""
        leader = mock.Mock()
        leader.info.pid = 4242
        result = subprocess.CompletedProcess([], 0, stdout=b"4343 4242 Z\n4444 4444 S\n")
        records = [(4343, [b"Z", b"1", b"4242"]), (4444, [b"S", b"1", b"4444"])]
        for platform in ("linux", "darwin"):
            with self.subTest(platform=platform), \
                 mock.patch.object(sys, "platform", platform), \
                 mock.patch.object(subprocess, "run", return_value=result), \
                 mock.patch.object(control, "_linux_proc_records", return_value=records), \
                 mock.patch.object(os, "getpgid", return_value=4242), \
                 mock.patch.object(control, "Process", side_effect=ProcessLookupError()), \
                 mock.patch.object(control, "_zombie_group_identity", return_value=None):
                self.assertEqual(control._admit_owned_group_members([leader], [], set(), set()),
                                 ([], True))

    def test_group_member_disappearance_cannot_report_successful_admission(self):
        """A listed process may leave a child behind before its identity binds."""
        leader = mock.Mock()
        leader.info.pid = 4242
        with mock.patch.object(control, "_owned_group_candidates", return_value=[(4343, leader)]), \
             mock.patch.object(control, "Process", side_effect=ProcessLookupError()):
            self.assertEqual(control._admit_owned_group_members([leader], [], set(), set()),
                             ([], True))

    def test_owned_group_rescans_after_exit_without_resuming_the_leader(self):
        """Transient group churn retains the stopped owner until a complete scan."""
        root = self._private_group_leader()
        scans = []

        def groups():
            scans.append(control.snapshot(root.pid).stopped)
            if len(scans) == 1:
                yield 2**30, root.pid

        with mock.patch.object(control, "_process_groups", groups):
            self.assertEqual(control.terminate(root.pid, frozen=True, owned_groups=True), "terminated")
        self.assertEqual(scans, [True, True])

    def test_owned_group_persistent_churn_is_bounded_and_resumes_the_leader(self):
        """Exhausted rescans refuse safely and resume the same stopped process."""
        root = self._private_group_leader()
        scans = []

        def groups():
            scans.append(control.snapshot(root.pid).stopped)
            yield 2**30, root.pid

        with mock.patch.object(control, "_process_groups", groups):
            with self.assertRaisesRegex(control.StaleProcess, "kept changing"):
                control.terminate(root.pid, frozen=True, owned_groups=True)
        self.assertEqual(scans, [True] * 5)
        deadline = time.monotonic() + 1
        while control.snapshot(root.pid).stopped and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(control.snapshot(root.pid).stopped)
        self.assertIsNone(root.poll())

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux procfs enumeration")
    def test_owned_group_cleanup_on_linux_does_not_require_ps(self):
        """Minimal Linux hosts need only the existing readable procfs contract."""
        root = self._private_group_leader()
        # Global procfs churn is covered by separate scan tests.
        records = [(root.pid, [b"T", str(os.getpid()).encode(), str(root.pid).encode()])]
        with mock.patch.object(subprocess, "run", side_effect=FileNotFoundError("ps")), \
             mock.patch.object(control, "_linux_proc_records", side_effect=lambda **_: iter(records)) as scan:
            self.assertEqual(control.terminate(root.pid, frozen=True, owned_groups=True), "terminated")
        scan.assert_called_with(require_complete=True)

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux complete snapshot retries")
    def test_incomplete_group_snapshot_retries_before_exposing_candidates(self):
        """Discard partial rows and bound retry while retaining a complete next scan."""
        def partial():
            yield 4343, [b"S", b"1", b"4242"]
            raise control.StaleProcess("vanished record")

        complete = [(4444, [b"S", b"1", b"4242"])]
        with mock.patch.object(control, "_linux_proc_records", side_effect=[partial(), complete]) as scan:
            self.assertEqual(list(control._process_groups()), [(4444, 4242)])
            self.assertEqual(scan.call_count, 2)
        with mock.patch.object(control, "_linux_proc_records", side_effect=control.StaleProcess()) as scan:
            with self.assertRaises(control.StaleProcess):
                list(control._process_groups())
            self.assertEqual(scan.call_count, 5)

    def test_linux_zombie_identity_requires_dead_state_and_owned_group(self):
        """Only an atomic dead-state, group and birth record can be remembered."""
        for state, pgid, expected in ((b"Z", b"4242", (4343, b"123")),
                                      (b"S", b"4242", None), (b"Z", b"4444", None)):
            fields = [state, b"1", pgid] + [b"0"] * 16 + [b"123"]
            with mock.patch.object(sys, "platform", "linux"), \
                 mock.patch.object(Path, "read_bytes", return_value=b"4343 (helper) " + b" ".join(fields)):
                self.assertEqual(control._zombie_group_identity(4343, 4242), expected)
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(Path, "read_bytes", side_effect=PermissionError()):
            with self.assertRaises(PermissionError):
                control._zombie_group_identity(4343, 4242)

    def test_darwin_zombie_identity_requires_stable_birth_and_owned_group(self):
        """A reused PID or live native record cannot authorize skipping an exit."""
        for status, pgid, birth, expected in ((5, 4242, 100, (4343, 100)),
                                             (2, 4242, 100, None),
                                             (5, 4444, 100, None), (5, 4242, 101, None)):
            with mock.patch.object(sys, "platform", "darwin"), \
                 mock.patch.object(control, "_darwin_info", side_effect=[
                     mock.Mock(unique=100), mock.Mock(status=status, pgid=pgid), mock.Mock(unique=birth)]):
                self.assertEqual(control._zombie_group_identity(4343, 4242), expected)

    def test_confirmed_persistent_zombie_allows_cleanup_after_rescan(self):
        """An unchanged zombie cannot fork again and must not starve teardown."""
        root = self._private_group_leader()
        scans = []

        def groups():
            scans.append(control.snapshot(root.pid).stopped)
            yield 2**30, root.pid

        with mock.patch.object(control, "_process_groups", groups), \
             mock.patch.object(control, "_zombie_group_identity", return_value=(2**30, "same-birth"), create=True):
            self.assertEqual(control.terminate(root.pid, frozen=True, owned_groups=True), "terminated")
        self.assertEqual(scans, [True, True])
        root.wait(timeout=3)

    def test_changed_zombie_identity_still_requires_bounded_rescans(self):
        """PID reuse or successive exits cannot borrow an earlier dead identity."""
        root = self._private_group_leader()
        scans = []

        def groups():
            scans.append(control.snapshot(root.pid).stopped)
            yield 2**30, root.pid

        with mock.patch.object(control, "_process_groups", groups), \
             mock.patch.object(control, "_zombie_group_identity",
                               side_effect=[(2**30, birth) for birth in range(5)], create=True):
            with self.assertRaisesRegex(control.StaleProcess, "kept changing"):
                control.terminate(root.pid, frozen=True, owned_groups=True)
        self.assertEqual(scans, [True] * 5)
        self.assertIsNone(root.poll())

    def test_owned_group_scan_failure_resumes_bound_leader(self):
        """Unavailable group metadata refuses cleanup without stranding STOP."""
        root = self._private_group_leader()
        with mock.patch.object(control, "_process_groups", side_effect=PermissionError("group scan")):
            with self.assertRaises(PermissionError):
                control.terminate(root.pid, frozen=True, owned_groups=True)
        deadline = time.monotonic() + 1
        while control.snapshot(root.pid).stopped and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(control.snapshot(root.pid).stopped)
        self.assertIsNone(root.poll())

    def test_stop_confirmation_retries_the_identity_bound_signal(self):
        handle = mock.Mock()
        handle.info = control.ProcessInfo(4242, 20, "original", 0, False)
        handle.running.return_value = True
        stop_attempts = 0
        clock = 0.0

        def send(signum):
            nonlocal stop_attempts
            if signum == signal.SIGSTOP:
                stop_attempts += 1
            return True

        def snapshot(_pid):
            return handle.info._replace(stopped=stop_attempts >= 2)

        def monotonic():
            nonlocal clock
            current = clock
            clock += 0.2
            return current

        handle.send.side_effect = send

        with mock.patch.object(control, "_ancestors", return_value=set()), \
             mock.patch.object(control, "Process", return_value=handle), \
             mock.patch.object(control, "snapshot", side_effect=snapshot), \
             mock.patch.object(control, "children", return_value=[]), \
             mock.patch.object(control, "_wait", return_value=True), \
             mock.patch.object(control.time, "monotonic", side_effect=monotonic), \
             mock.patch.object(control.time, "sleep"):
            self.assertEqual(control.terminate(4242, frozen=True), "terminated")

    def test_linux_missing_task_children_uses_proc_stat_fallback(self):
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(Path, "glob", return_value=[]), \
             mock.patch.object(control, "_linux_proc_children", return_value=[4343]) as fallback:
            self.assertEqual(control.children(4242), [4343])
        fallback.assert_called_once_with(4242)

    def test_linux_byte_stat_preserves_stopped_and_zombie_states(self):
        for state in [b"T", b"t", b"Z", b"X"]:
            record = b"4242 (bad\xff) " + state + b" 20 " + b"0 " * 17 + b"12345"
            with mock.patch.object(sys, "platform", "linux"), \
                 mock.patch.object(Path, "read_bytes", return_value=record), \
                 mock.patch.object(control, "_boot_id", return_value="test-boot"):
                if state in [b"Z", b"X"]:
                    with self.assertRaises(ProcessLookupError):
                        control.snapshot(4242)
                else:
                    snapshot = control.snapshot(4242)
                    self.assertTrue(snapshot.stopped)
                    self.assertEqual(snapshot.ppid, 20)
                    expected = control.hashlib.sha256(b"test-boot:4242:12345").hexdigest()
                    self.assertEqual(snapshot.token, expected)

    def test_linux_proc_scan_accepts_invalid_utf8_process_names(self):
        entries = [mock.Mock(name="entry") for _ in range(2)]
        entries[0].name, entries[0].path = "4343", "/proc/4343"
        entries[1].name, entries[1].path = "4444", "/proc/4444"
        scan = mock.MagicMock()
        scan.__enter__.return_value = entries
        records = [b"1 (self) R 0", b"4343 (child) S 4242", b"4444 (bad\xff) R 7"]
        with mock.patch.object(control.os, "scandir", return_value=scan), \
             mock.patch.object(Path, "read_bytes", side_effect=records):
            self.assertEqual(control._linux_proc_children(4242), [4343])

    def test_linux_fallback_failure_is_not_an_empty_child_list(self):
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(Path, "glob", return_value=[]), \
             mock.patch.object(control, "_linux_proc_children", side_effect=PermissionError("denied")):
            with self.assertRaises(PermissionError):
                control.children(4242)

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux procfs enumeration")
    def test_linux_proc_scan_skips_only_disappeared_records(self):
        """Child scans skip exits; complete group scans cannot discard unknown PGIDs."""
        gone = mock.Mock()
        gone.name, gone.path = "4343", "/proc/4343"
        live = mock.Mock()
        live.name, live.path = "4444", "/proc/4444"
        scan = mock.MagicMock()
        scan.__enter__.return_value = [gone, live]
        for error in (FileNotFoundError(), ProcessLookupError()):
            with self.subTest(error=type(error).__name__), \
                 mock.patch.object(control.os, "scandir", return_value=scan), \
                 mock.patch.object(Path, "read_bytes", side_effect=[
                     b"1 (self) R 0", error, b"4444 (live) S 4242 4242"]):
                self.assertEqual(control._linux_proc_children(4242), [4444])
            with self.subTest(error=type(error).__name__, complete=True), \
                 mock.patch.object(control.os, "scandir", return_value=scan), \
                 mock.patch.object(Path, "read_bytes", side_effect=[b"1 (self) R 0", error] * 5):
                with self.assertRaisesRegex(control.StaleProcess, "during group enumeration"):
                    list(control._process_groups())
        with mock.patch.object(control.os, "scandir", return_value=scan), \
             mock.patch.object(Path, "read_bytes", side_effect=[b"1 (self) R 0", PermissionError()]):
            with self.assertRaises(PermissionError):
                list(control._linux_proc_records())

    def test_linux_handle_is_closed_if_post_open_identity_changes(self):
        info = control.ProcessInfo(4242, 20, "before", 0, False)
        replacement = control.ProcessInfo(4242, 20, "after", 0, False)
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(control, "snapshot", side_effect=[info, replacement]), \
             mock.patch.object(os, "pidfd_open", return_value=123, create=True), \
             mock.patch.object(signal, "pidfd_send_signal", create=True), \
             mock.patch.object(os, "close") as close:
            with self.assertRaises(control.StaleProcess):
                control.Process(4242)
            close.assert_called_once_with(123)

    def test_missing_linux_pidfd_support_fails_closed(self):
        info = control.ProcessInfo(4242, 20, "original", 0, False)
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(control, "snapshot", return_value=info), \
             mock.patch.object(os, "pidfd_open", None, create=True):
            with self.assertRaises(control.UnsupportedPlatform):
                control.Process(4242)

    def test_linux_capability_check_requires_both_pidfd_primitives(self):
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(os, "pidfd_open", mock.Mock(), create=True), \
             mock.patch.object(signal, "pidfd_send_signal", None, create=True):
            with self.assertRaisesRegex(control.UnsupportedPlatform, "CPython build"):
                control.require_native_cancellation_support()

        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(os, "pidfd_open", return_value=123, create=True), \
             mock.patch.object(signal, "pidfd_send_signal", mock.Mock(), create=True), \
             mock.patch.object(os, "close"):
            control.require_native_cancellation_support()

    def test_linux_capability_check_requires_working_pidfd_syscalls(self):
        with mock.patch.object(sys, "platform", "linux"), \
             mock.patch.object(os, "pidfd_open", return_value=123, create=True), \
             mock.patch.object(signal, "pidfd_send_signal",
                               side_effect=PermissionError("blocked"), create=True), \
             mock.patch.object(os, "close") as close:
            with self.assertRaisesRegex(control.UnsupportedPlatform, "cannot use pidfd"):
                control.require_native_cancellation_support()
            close.assert_called_once_with(123)

    def test_linux_escalation_uses_the_retained_handle(self):
        handle = control.Process.__new__(control.Process)
        handle.fd = 123
        handle.info = control.ProcessInfo(4242, 20, "original", 0, False)
        with mock.patch.object(signal, "pidfd_send_signal", create=True) as send, \
             mock.patch.object(control, "snapshot") as snapshot, \
             mock.patch.object(os, "kill") as kill:
            handle.send(signal.SIGTERM)
            handle.send(signal.SIGKILL)
            self.assertEqual(send.call_args_list, [mock.call(123, signal.SIGTERM),
                                                   mock.call(123, signal.SIGKILL)])
            snapshot.assert_not_called()
            kill.assert_not_called()

    def test_darwin_refreshes_exec_version_only_for_same_birth(self):
        handle = control.Process.__new__(control.Process)
        handle.fd = None
        handle.info = control.ProcessInfo(4242, 20, "original", 7, False)
        records = [handle.info, handle.info._replace(version=8)]
        sent = []

        def native(audit, signum):
            sent.append((audit[5], audit[7], signum))
            return 3 if len(sent) == 1 else 0  # ESRCH on the superseded exec version.

        lib = mock.Mock()
        lib.proc_signal_with_audittoken.side_effect = native
        with mock.patch.object(control, "snapshot", side_effect=records), \
             mock.patch.object(control, "_darwin", return_value=lib):
            self.assertTrue(handle.send(signal.SIGKILL))
        self.assertEqual(sent, [(4242, 7, signal.SIGKILL), (4242, 8, signal.SIGKILL)])

    def test_darwin_does_not_refresh_a_replacement_process(self):
        handle = control.Process.__new__(control.Process)
        handle.fd = None
        handle.info = control.ProcessInfo(4242, 20, "original", 7, False)
        with mock.patch.object(control, "snapshot", return_value=handle.info._replace(token="replacement")), \
             mock.patch.object(control, "_darwin") as lib, \
             mock.patch.object(os, "kill") as kill:
            self.assertFalse(handle.send(signal.SIGKILL))
            lib.assert_not_called()
            kill.assert_not_called()

    def test_darwin_permission_race_is_exited_when_identity_disappears(self):
        handle = control.Process.__new__(control.Process)
        handle.fd = None
        handle.info = control.ProcessInfo(4242, 20, "original", 7, False)
        lib = mock.Mock()
        lib.proc_signal_with_audittoken.return_value = 1  # EPERM
        with mock.patch.object(control, "snapshot",
                               side_effect=[handle.info, ProcessLookupError()]), \
             mock.patch.object(control, "_darwin", return_value=lib):
            self.assertFalse(handle.send(signal.SIGCONT))

    def test_darwin_unrelated_permission_error_is_not_misclassified_as_exited(self):
        # A generic OSError from the confirming snapshot() (e.g. EPERM/EACCES
        # reading a still-live process this caller can no longer introspect)
        # is not proof the process exited. It must propagate as itself so the
        # caller ends up at the documented "unverified" outcome, not be
        # silently collapsed into a false "already exited" success.
        handle = control.Process.__new__(control.Process)
        handle.fd = None
        handle.info = control.ProcessInfo(4242, 20, "original", 7, False)
        lib = mock.Mock()
        lib.proc_signal_with_audittoken.return_value = 1  # EPERM
        with mock.patch.object(control, "snapshot",
                               side_effect=[handle.info, PermissionError("denied")]), \
             mock.patch.object(control, "_darwin", return_value=lib):
            with self.assertRaises(PermissionError):
                handle.send(signal.SIGCONT)

    def test_enumeration_failure_resumes_only_processes_stopped_here(self):
        child = self.child()
        with mock.patch.object(control, "children", side_effect=PermissionError("denied")):
            with self.assertRaises(PermissionError):
                control.terminate(child.pid, frozen=True)
        deadline = time.monotonic() + 1
        while control.snapshot(child.pid).stopped and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(control.snapshot(child.pid).stopped)

    def test_frozen_cancellation_uses_no_external_probes(self):
        child = self.child()
        with mock.patch.object(subprocess, "Popen") as launch:
            self.assertEqual(control.terminate(child.pid, frozen=True), "terminated")
            launch.assert_not_called()

    def test_interruption_after_stop_delivery_still_resumes_worker(self):
        child = self.child()
        original = control.Process.send

        def send(handle, signum):
            result = original(handle, signum)
            if signum == signal.SIGSTOP:
                raise InterruptedError("interrupted after delivery")
            return result

        with mock.patch.object(control.Process, "send", send):
            with self.assertRaises(InterruptedError):
                control.terminate(child.pid, frozen=True)
        deadline = time.monotonic() + 1
        while control.snapshot(child.pid).stopped and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(control.snapshot(child.pid).stopped)

    def test_exit_during_stop_confirmation_is_local_to_that_member(self):
        handle = mock.Mock()
        handle.info = control.ProcessInfo(4242, 20, "original", 0, False)
        with mock.patch.object(control, "_ancestors", return_value=set()), \
             mock.patch.object(control, "Process", return_value=handle), \
             mock.patch.object(control, "snapshot", side_effect=ProcessLookupError()), \
             mock.patch.object(control, "_wait", return_value=True):
            self.assertEqual(control.terminate(4242, frozen=True), "terminated")
        handle.close.assert_called_once()

    def test_registration_requires_native_cancellation_support(self):
        spec = importlib.util.spec_from_file_location("pid_ledger", HELPER.with_name("pid-ledger.py"))
        ledger = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(ledger)
        with tempfile.TemporaryDirectory(prefix="octo-admission-") as temporary:
            path = Path(temporary) / "pids"
            argv = ["pid-ledger.py", "register", str(path), str(os.getpid()), "codex", "task"]
            with mock.patch.object(sys, "argv", argv), \
                 mock.patch.object(ledger, "Process", create=True,
                                   side_effect=control.UnsupportedPlatform("unavailable")):
                with self.assertRaises(control.UnsupportedPlatform):
                    ledger.main()
            self.assertFalse(path.exists())

    def test_uncertain_parent_during_admission_is_not_reported_as_terminated(self):
        root, member = mock.Mock(), mock.Mock()
        root.info = control.ProcessInfo(4242, 20, "root", 0, False)
        root.running.side_effect = [True, True, False]
        member.info = control.ProcessInfo(4343, 4242, "member", 0, False)
        with mock.patch.object(control, "_ancestors", return_value=set()), \
             mock.patch.object(control, "Process", side_effect=[root, member]), \
             mock.patch.object(control, "snapshot", return_value=root.info._replace(stopped=True)), \
             mock.patch.object(control, "children", return_value=[4343]), \
             mock.patch.object(control, "_wait", return_value=True):
            with self.assertRaises(control.StaleProcess):
                control.terminate(4242, frozen=True)
        member.send.assert_not_called()
        member.close.assert_called_once()


if __name__ == "__main__":
    unittest.main(verbosity=2)
OCTO_INLINE_PY
then
    test_pass
else
    test_fail "native process-control contracts failed"
fi
test_summary
;;
probe-cancellation-cleanup)
# Regression coverage for #841: cancelling a probe must leave no live process
# tree or stale runtime metadata, and ordinary orchestration must not write
# state into the user's project by default.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

log() { :; }
octo_provider_identity_from_agent_type() { printf '%s\n' "${1%%-*}"; }
get_agent_model() { printf '%s\n' "fixture-model"; }

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/events.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/review.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

test_suite "Probe cancellation cleanup (#841)"

provider_pid=""
provider_child_pid=""
synthesis_pid=""

cleanup_probe_processes() {
    for pid in "$provider_child_pid" "$provider_pid" "$synthesis_pid"; do
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        kill -KILL "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
}
after_all cleanup_probe_processes

probe_processes_gone() {
    local pid
    for pid in "$@"; do
        kill -0 "$pid" 2>/dev/null && return 1
    done
    return 0
}

test_case "probe cancellation helper is available"
if declare -F octopus_probe_cancel_active >/dev/null 2>&1; then
    test_pass
else
    test_fail "octopus_probe_cancel_active is missing"
fi

test_case "TERM reaps provider descendants and synthesis monitor"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$WORKSPACE_DIR/results"
PID_FILE="$WORKSPACE_DIR/pids"
OCTO_EVENT_LOG="$RESULTS_DIR/events.jsonl"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"

child_pid_file="$TEST_TMP_DIR/provider-child.pid"
bash -c '
    trap "" TERM
    sleep 300 &
    printf "%s\n" "$!" > "$1"
    wait
' _ "$child_pid_file" &
provider_pid=$!

attempt=0
while [[ ! -s "$child_pid_file" && "$attempt" -lt 100 ]]; do
    sleep 0.02
    attempt=$((attempt + 1))
done
provider_child_pid="$(cat "$child_pid_file" 2>/dev/null || true)"

sleep 300 &
synthesis_pid=$!

task_group="841001"
task_id="probe-${task_group}-0"
result_file="$RESULTS_DIR/codex-${task_id}.md"
cat > "$result_file" <<EOF
# Agent: codex
# Task ID: $task_id

## Output
\`\`\`
partial output before cancellation
EOF
touch "$WORKSPACE_DIR/.octo/agents/${provider_pid}.heartbeat"
octopus_pid_register "$provider_pid" codex "$task_id" >/dev/null

OCTOPUS_ACTIVE_PROBE_TASK_GROUP="$task_group"
OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID="$synthesis_pid"
OCTOPUS_ACTIVE_PROBE_TMUX="false"
OCTOPUS_ACTIVE_PROBE_PIDS=("$provider_pid")
OCTOPUS_ACTIVE_PROBE_AGENTS=("codex")
OCTOPUS_ACTIVE_PROBE_TASK_IDS=("$task_id")

if declare -F octopus_probe_cancel_active >/dev/null 2>&1; then
    octopus_probe_cancel_active TERM
else
    review_terminate_process_tree "$provider_pid" 0
    kill -TERM "$synthesis_pid" 2>/dev/null || true
fi

wait "$provider_pid" 2>/dev/null || true
wait "$synthesis_pid" 2>/dev/null || true

attempt=0
while ! probe_processes_gone "$provider_pid" "$provider_child_pid" "$synthesis_pid" \
      && [[ "$attempt" -lt 100 ]]; do
    sleep 0.05
    attempt=$((attempt + 1))
done
if probe_processes_gone "$provider_pid" "$provider_child_pid" "$synthesis_pid"; then
    test_pass
else
    test_fail "provider tree or synthesis monitor survived cancellation"
fi

test_case "cancellation reconciles PID and heartbeat records"
if ! grep -q "$task_id" "$PID_FILE" 2>/dev/null \
   && [[ ! -e "$WORKSPACE_DIR/.octo/agents/${provider_pid}.heartbeat" ]]; then
    test_pass
else
    test_fail "stale PID or heartbeat metadata remains"
fi

test_case "partial result is explicitly marked cancelled"
if grep -q '^## Status: CANCELLED - PARTIAL RESULTS' "$result_file"; then
    test_pass
else
    test_fail "cancelled result lacks an explicit terminal marker"
fi

test_case "spawned task receives an agent.cancelled terminal event"
if jq -e --arg task "$task_id" \
    'select(.event == "agent.cancelled" and .attributes.task_id == $task and .attributes.status == "cancelled")' \
    "$OCTO_EVENT_LOG" >/dev/null 2>&1; then
    test_pass
else
    test_fail "agent.cancelled event missing for $task_id"
fi

test_case "registered task without PID is still marked and terminated logically"
no_pid_group="841002"
no_pid_task="probe-${no_pid_group}-0"
no_pid_result="$RESULTS_DIR/codex-${no_pid_task}.md"
printf '# Agent: codex\n\npartial before PID assignment\n' > "$no_pid_result"
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="$no_pid_group"
OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID=""
OCTOPUS_ACTIVE_PROBE_TMUX="false"
OCTOPUS_ACTIVE_PROBE_PIDS=()
OCTOPUS_ACTIVE_PROBE_AGENTS=("codex")
OCTOPUS_ACTIVE_PROBE_TASK_IDS=("$no_pid_task")
octopus_probe_cancel_active TERM
if grep -q '^## Status: CANCELLED - PARTIAL RESULTS' "$no_pid_result" \
   && jq -e --arg task "$no_pid_task" \
        'select(.event == "agent.cancelled" and .attributes.task_id == $task)' \
        "$OCTO_EVENT_LOG" >/dev/null 2>&1; then
    test_pass
else
    test_fail "task registered before PID assignment was not reconciled"
fi

test_case "probe signal handler maps TERM to exit 143"
if env "HOME=$TEST_TMP_DIR/signal-home" bash -c '
    source "'"$PROJECT_ROOT"'/scripts/lib/workflows.sh"
    OCTOPUS_ACTIVE_PROBE_TASK_GROUP="signal-term"
    WORKSPACE_DIR="'"$TEST_TMP_DIR"'/signal-workspace"
    RESULTS_DIR="$WORKSPACE_DIR/results"
    PID_FILE="$WORKSPACE_DIR/pids"
    octopus_probe_handle_signal TERM
' >/dev/null 2>&1; then
    signal_rc=0
else
    signal_rc=$?
fi
if [[ "$signal_rc" -eq 143 ]]; then test_pass; else test_fail "TERM returned $signal_rc instead of 143"; fi

test_case "probe signal handler maps INT to exit 130"
if env "HOME=$TEST_TMP_DIR/signal-home" bash -c '
    source "'"$PROJECT_ROOT"'/scripts/lib/workflows.sh"
    OCTOPUS_ACTIVE_PROBE_TASK_GROUP="signal-int"
    WORKSPACE_DIR="'"$TEST_TMP_DIR"'/signal-workspace"
    RESULTS_DIR="$WORKSPACE_DIR/results"
    PID_FILE="$WORKSPACE_DIR/pids"
    octopus_probe_handle_signal INT
' >/dev/null 2>&1; then
    signal_rc=0
else
    signal_rc=$?
fi
if [[ "$signal_rc" -eq 130 ]]; then test_pass; else test_fail "INT returned $signal_rc instead of 130"; fi

test_case "dry-run orchestration keeps default state outside the project"
fixture_home="$TEST_TMP_DIR/home"
fixture_project="$TEST_TMP_DIR/project"
mkdir -p "$fixture_home/.claude-octopus" "$fixture_project"
printf '{"feature_ledger_sentinel":true}\n' > "$fixture_home/.claude-octopus/state.json"
(
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT
    cd "$fixture_project"
    env \
        "HOME=$fixture_home" \
        "OCTOPUS_NON_INTERACTIVE=1" \
        "OCTOPUS_HOST=standalone" \
        "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run probe "state placement check" \
        >/dev/null 2>&1
)
global_state_file="$(find "$fixture_home/.claude-octopus/projects" -name state.json -type f -print -quit 2>/dev/null || true)"
if [[ ! -e "$fixture_project/.claude-octopus/state.json" ]] \
   && [[ -n "$global_state_file" && -f "$global_state_file" ]] \
   && jq -e '.project_id and .metrics.provider_usage' "$global_state_file" >/dev/null 2>&1 \
   && jq -e '.feature_ledger_sentinel == true and (keys | length == 1)' \
        "$fixture_home/.claude-octopus/state.json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "orchestrate wrote state into the project or failed to create global state"
fi

test_case "standalone state manager also defaults outside the project"
direct_home="$TEST_TMP_DIR/direct-home"
direct_project="$TEST_TMP_DIR/direct-project"
mkdir -p "$direct_home" "$direct_project"
(
    cd "$direct_project"
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT \
        CLAUDE_PLUGIN_DATA CLAUDE_OCTOPUS_WORKSPACE
    HOME="$direct_home" "$PROJECT_ROOT/scripts/state-manager.sh" init_state \
        >/dev/null 2>&1
)
direct_state_file="$(find "$direct_home/.claude-octopus/projects" -name state.json -type f -print -quit 2>/dev/null || true)"
if [[ ! -e "$direct_project/.claude-octopus/state.json" \
   && -n "$direct_state_file" && -f "$direct_state_file" ]]; then
    test_pass
else
    test_fail "standalone state manager dirtied the project or lost state"
fi

test_case "standalone context manager also defaults outside the project"
context_home="$TEST_TMP_DIR/context-home"
context_project="$TEST_TMP_DIR/context-project"
mkdir -p "$context_home" "$context_project"
(
    cd "$context_project"
    env -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT \
        -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
        "HOME=$context_home" \
        "$PROJECT_ROOT/scripts/context-manager.sh" init_context_dir >/dev/null 2>&1
)
context_dir="$(find "$context_home/.claude-octopus/projects" -name context -type d -print -quit 2>/dev/null || true)"
if [[ ! -d "$context_project/.claude-octopus/context" && -n "$context_dir" ]]; then
    test_pass
else
    test_fail "standalone context manager dirtied the project or lost context state"
fi

test_case "portable CLI resolves the namespaced workflow state path"
cli_state_file=$(
    cd "$direct_project"
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT \
        CLAUDE_PLUGIN_DATA CLAUDE_OCTOPUS_WORKSPACE
    HOME="$direct_home" "$PROJECT_ROOT/bin/octopus" state-path
)
if [[ "$cli_state_file" == "$direct_state_file" ]]; then
    test_pass
else
    test_fail "octopus state-path returned $cli_state_file instead of $direct_state_file"
fi

test_case "workspace resolver expands tilde consistently"
literal_tilde='~'
tilde_state_file=$(
    cd "$direct_project"
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT CLAUDE_PLUGIN_DATA
    HOME="$direct_home" CLAUDE_OCTOPUS_WORKSPACE="${literal_tilde}/custom-octopus" \
        "$PROJECT_ROOT/bin/octopus" state-path
)
case "$tilde_state_file" in
    "$direct_home/custom-octopus/projects/"*/state.json) test_pass ;;
    *) test_fail "tilde workspace resolved unexpectedly: $tilde_state_file" ;;
esac

test_case "workspace resolver has a deterministic fallback without HOME"
no_home_state_file=$(
    cd "$direct_project"
    env -u HOME -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT \
        -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
        "$PROJECT_ROOT/bin/octopus" state-path
)
case "$no_home_state_file" in
    "$direct_project/.claude-octopus/projects/"*/state.json) test_pass ;;
    *) test_fail "HOME-less workspace resolved unexpectedly: $no_home_state_file" ;;
esac

test_case "same remote in separate checkouts gets separate state namespaces"
clone_a="$TEST_TMP_DIR/clone-a"
clone_b="$TEST_TMP_DIR/clone-b"
mkdir -p "$clone_a" "$clone_b"
git -C "$clone_a" init -q
git -C "$clone_b" init -q
git -C "$clone_a" remote add origin https://example.invalid/shared/repo.git
git -C "$clone_b" remote add origin https://example.invalid/shared/repo.git
clone_a_state=$(
    cd "$clone_a"
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT \
        CLAUDE_PLUGIN_DATA CLAUDE_OCTOPUS_WORKSPACE
    HOME="$direct_home" "$PROJECT_ROOT/bin/octopus" state-path
)
clone_b_state=$(
    cd "$clone_b"
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT \
        CLAUDE_PLUGIN_DATA CLAUDE_OCTOPUS_WORKSPACE
    HOME="$direct_home" "$PROJECT_ROOT/bin/octopus" state-path
)
if [[ "$clone_a_state" != "$clone_b_state" ]]; then
    test_pass
else
    test_fail "separate checkouts with one remote shared $clone_a_state"
fi

test_case "project-local workflow state requires explicit opt-in"
opt_in_project="$TEST_TMP_DIR/opt-in-project"
mkdir -p "$opt_in_project"
(
    cd "$opt_in_project"
    env \
        "HOME=$direct_home" \
        "OCTOPUS_WORKFLOW_STATE_DIR=$opt_in_project/.claude-octopus" \
        "$PROJECT_ROOT/scripts/state-manager.sh" init_state >/dev/null 2>&1
)
if [[ -f "$opt_in_project/.claude-octopus/state.json" ]]; then
    test_pass
else
    test_fail "explicit project-local state directory was not honored"
fi

test_case "quick research guards blind-spot injections to retained perspectives"
blind_spot_block=$(sed -n \
    '/_blind_spot_checklist=$(load_blind_spot_checklist/,/# v8\.14\.0/p' \
    "$PROJECT_ROOT/scripts/lib/workflows.sh")
if [[ "$blind_spot_block" == *'${perspectives[2]:-}'* \
   && "$blind_spot_block" == *'${perspectives[4]:-}'* ]]; then
    test_pass
else
    test_fail "quick research can address blind-spot indices removed by intensity truncation"
fi

test_case "failed agent spawn cancels the probe and closes fleet dispatch"
preflight_check() { return 0; }
display_workflow_cost_estimate() { return 0; }
get_cache_key() { printf '%s\n' fixture-key; }
check_cache() { return 1; }
cleanup_cache() { :; }
get_dispatch_strategy() { printf '%s\n' standard:codex; }
load_blind_spot_checklist() { :; }
init_progress_tracking() { :; }
fleet_dispatch_begin() { fleet_begin_count=$((fleet_begin_count + 1)); }
fleet_dispatch_end() { fleet_end_count=$((fleet_end_count + 1)); }
spawn_agent_capture_pid() { return 23; }
fleet_begin_count=0
fleet_end_count=0
DRY_RUN=false
TMUX_MODE=false
PERPLEXITY_API_KEY=""
probe_test_magenta="${MAGENTA:-}"
probe_test_cyan="${CYAN:-}"
probe_test_green="${GREEN:-}"
probe_test_yellow="${YELLOW:-}"
probe_test_red="${RED:-}"
probe_test_nc="${NC:-}"
MAGENTA=""
CYAN=""
GREEN=""
YELLOW=""
RED=""
NC=""
RESULTS_DIR="$TEST_TMP_DIR/spawn-failure-results"
LOGS_DIR="$TEST_TMP_DIR/spawn-failure-logs"
WORKSPACE_DIR="$TEST_TMP_DIR/spawn-failure-workspace"
PID_FILE="$WORKSPACE_DIR/pids"
CACHE_DIR="$TEST_TMP_DIR/spawn-failure-cache"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$CACHE_DIR"
spawn_failure_log="$TEST_TMP_DIR/spawn-failure.log"
if probe_discover "spawn failure fixture" >"$spawn_failure_log" 2>&1; then
    spawn_failure_status=0
else
    spawn_failure_status=$?
fi
MAGENTA="$probe_test_magenta"
CYAN="$probe_test_cyan"
GREEN="$probe_test_green"
YELLOW="$probe_test_yellow"
RED="$probe_test_red"
NC="$probe_test_nc"
if [[ "$spawn_failure_status" -eq 23 && "$fleet_begin_count" -eq 1 \
   && "$fleet_end_count" -eq 1 && -z "$OCTOPUS_ACTIVE_PROBE_TASK_GROUP" ]]; then
    test_pass
else
    test_fail "spawn failure was not cancelled cleanly (rc=$spawn_failure_status begin=$fleet_begin_count end=$fleet_end_count)"
fi

test_case "SIGTERM interrupts locked probe publication on fresh and resumed runs"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PYTHON'
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

root, temp = map(Path, sys.argv[1:])
run = r'''
source "$1/scripts/lib/workflows.sh"
source "$1/scripts/lib/heuristics.sh"
source "$1/scripts/lib/research-evidence.sh"
log() { :; }
display_progress_summary() { :; }
export OCTOPUS_RESEARCH_ROOT="$2"
export OCTOPUS_RESEARCH_RUN_ID=cancel-publication
export OCTOPUS_RESEARCH_EVIDENCE=true
export OCTOPUS_RESEARCH_RESUME=false
research_run_begin cancel-publication fixture quick || exit 1
touch "$2/recovery"
research_collect_sources() {
    touch "$OCTOPUS_RESEARCH_ROOT/started"
    sleep 3
    touch "$OCTOPUS_RESEARCH_ROOT/finished"
}
_synthesize_probe_results() { return 0; }
if [[ "$3" == resume ]]; then
    export OCTOPUS_RESEARCH_RESUME=true
    DRY_RUN=false
    octopus_phase_banner() { :; }
    preflight_check() { :; }
    probe_discover fixture
else
    OCTOPUS_ACTIVE_PROBE_TASK_GROUP=cancel-publication
    trap 'octopus_probe_handle_signal TERM' TERM
    _octopus_probe_finalize_synthesis cancel-publication fixture 1 "$2/recovery" ""
fi
'''
for mode in ("fresh", "resume"):
    fixture = temp / f"cancel-publication-{mode}"
    fixture.mkdir()
    with subprocess.Popen(["bash", "-c", run, "bash", str(root), str(fixture), mode],
                          start_new_session=True) as probe:
        try:
            deadline = time.monotonic() + 8
            while not (fixture / "started").exists() and probe.poll() is None:
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{mode} publication callback never started")
                time.sleep(0.02)
            assert (fixture / "started").exists(), f"{mode} publication did not start"
            probe.send_signal(signal.SIGTERM)
            assert probe.wait(timeout=8) == 143, mode
            assert not (fixture / "finished").exists(), f"{mode} publication kept running"
            assert (fixture / "recovery").is_file(), f"{mode} publication removed recovery marker"
            assert subprocess.run(
                ["bash", "-c", 'source "$1/scripts/lib/research-evidence.sh"; '
                 'export OCTOPUS_RESEARCH_ROOT="$2"; research_dispatch_publication true cancel-publication',
                 "bash", str(root), str(fixture)],
                check=False, timeout=4,
            ).returncode == 0, f"{mode} publication retained the run lock"
        finally:
            try:
                os.killpg(probe.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
PYTHON
then
    test_pass
else
    test_fail "locked research publication did not cancel cleanly"
fi

test_case "SIGTERM stops standalone research verification and resume across publication boundaries"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PYTHON'
from itertools import product
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

root, temp = map(Path, sys.argv[1:])
hook = temp / "publication-fixture.sh"
hook.write_text(r'''
pause_publication() {
    touch "$OCTO_TEST_PUBLICATION/started"
    while [[ ! -f "$OCTO_TEST_PUBLICATION/release" ]]; do sleep 0.05; done
    touch "$OCTO_TEST_PUBLICATION/finished"
}
source() {
    builtin source "$@" || return $?
    case "$1" in
        */lib/research-evidence.sh)
            case "$OCTO_TEST_PUBLICATION_PHASE" in
                before-publish)
                    research_verify_synthesis() { pause_publication; }
                    ;;
                before-commit)
                    mv() {
                        command mv "$@" || return $?
                        if [[ "${3:-}" == */.synthesis.*/probe-synthesis-*.md &&
                              "${3:-}" != */previous/* ]]; then
                            pause_publication
                        fi
                    }
                    ;;
                after-commit)
                    research_run_event() {
                        if [[ "$2" == run.complete ]]; then pause_publication; fi
                    }
                    ;;
            esac
            ;;
    esac
    return 0
}
''')
for command, phase in product(("research-verify", "research-resume"),
                              ("before-publish", "before-commit", "after-commit")):
    fixture = temp / f"{command}-{phase}"
    workspace = fixture / "workspace"
    session = "publication-fixture"
    results = workspace / "results" / session
    results.mkdir(parents=True)
    env = dict(os.environ, CLAUDE_PLUGIN_DATA=str(workspace), OCTOPUS_RESEARCH_FETCH="false",
               OCTOPUS_RESEARCH_ROOT=str(workspace / "research-runs"), RESULTS_DIR=str(results),
               OCTOPUS_RESEARCH_RUN_ID="cancel-standalone", OCTOPUS_RESEARCH_RESUME="false",
               CLAUDE_CODE_SESSION_ID=session, CODEX_SESSION_ID=session)
    for key in ("BASH_ENV", "CLAUDE_CODE_SESSION", "OCTOPUS_HOST", "OCTOPUS_ACTIVE_PROBE_TASK_GROUP"):
        env.pop(key, None)
    subprocess.run(["bash", "-c", 'source "$1/scripts/lib/research-evidence.sh"; '
                    'research_run_begin cancel-standalone fixture quick', "bash", str(root)],
                   cwd=fixture, env=env, check=True, timeout=8)
    draft = workspace / "research-runs/cancel-standalone/synthesis-draft.md"
    draft.write_text("The result is provisional [inference].\n")
    result = results / "probe-synthesis-cancel-standalone.md"
    previous = b"Previously published synthesis.\n"
    result.write_bytes(previous)
    manifest_path = draft.parent / "manifest.json"
    manifest = json.loads(manifest_path.read_text())
    manifest.update(synthesis_name=result.name, synthesis_sha256=hashlib.sha256(previous).hexdigest())
    manifest_path.write_text(json.dumps(manifest, indent=2))
    args = ["bash", str(root / "scripts/orchestrate.sh"), command, "cancel-standalone"]
    if command == "research-verify":
        supplied_draft = fixture / "draft.md"
        supplied_draft.write_bytes(draft.read_bytes())
        args.append(str(supplied_draft))
    with (fixture / "logs").open("w+") as logs:
        with subprocess.Popen(args, cwd=fixture,
                              env=dict(env, BASH_ENV=str(hook), OCTO_TEST_PUBLICATION=str(fixture),
                                       OCTO_TEST_PUBLICATION_PHASE=phase),
                              stdout=logs, stderr=logs, start_new_session=True) as wrapper:
            try:
                deadline = time.monotonic() + 12
                while not (fixture / "started").exists() and wrapper.poll() is None:
                    if time.monotonic() >= deadline:
                        break
                    time.sleep(0.02)
                logs.seek(0)
                assert (fixture / "started").is_file(), (command, logs.read())
                assert result.read_bytes() == (previous if phase == "before-publish" else draft.read_bytes()), (
                    command, phase, "wrong result at the cancellation barrier"
                )
                wrapper.send_signal(signal.SIGTERM)
                try:
                    status = wrapper.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    (fixture / "release").touch()
                    wrapper.wait(timeout=8)
                    assert not (fixture / "finished").exists(), f"{command} kept publishing after SIGTERM"
                    raise
                assert status == 143, (command, status)
                assert not (fixture / "finished").exists(), command
                expected = draft.read_bytes() if phase == "after-commit" else previous
                assert result.read_bytes() == expected, (command, phase)
                manifest = json.loads(manifest_path.read_text())
                assert manifest["synthesis_sha256"] == hashlib.sha256(expected).hexdigest(), (command, phase)
                assert (manifest["status"] == "completed") == (phase == "after-commit"), (command, phase)
                assert not list(results.glob(".synthesis.*")), (command, phase)
                assert not list(draft.parent.glob(".synthesis.*")), (command, phase, "verification snapshot left behind")
                # A fresh command must be able to acquire the run lock and publish.
                retry = subprocess.run(args, cwd=fixture, env=env, capture_output=True, text=True, timeout=12)
                assert retry.returncode == 0, (command, retry)
                assert result.read_bytes() == draft.read_bytes(), command
            finally:
                try:
                    os.killpg(wrapper.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
PYTHON
then
    test_pass
else
    test_fail "standalone research publication survived cancellation or prevented retry"
fi

test_case "evidence failure path stops synthesis monitor and restores traps"
if (
    source "$PROJECT_ROOT/scripts/lib/heuristics.sh"
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"
    OCTOPUS_RESEARCH_ROOT="$TEST_TMP_DIR/evidence-failure"
    OCTOPUS_RESEARCH_RUN_ID=evidence-failure
    OCTOPUS_RESEARCH_RESUME=false
    research_run_begin evidence-failure fixture quick || exit 1
    research_collect_sources() { return 1; }
    display_progress_summary() { return 0; }

    failure_marker="$TEST_TMP_DIR/evidence-failure.marker"
    touch "$failure_marker" || exit 1
    sleep 30 &
    monitor_pid=$!
    trap 'kill "$monitor_pid" 2>/dev/null || true; wait "$monitor_pid" 2>/dev/null || true' EXIT
    trap ':' INT
    trap 'true' TERM
    prior_int=$(trap -p INT)
    prior_term=$(trap -p TERM)
    trap 'false' INT TERM
    OCTOPUS_ACTIVE_PROBE_TASK_GROUP=evidence-failure
    OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID="$monitor_pid"
    status=0
    _octopus_probe_finalize_synthesis evidence-failure fixture 1 \
        "$failure_marker" "$monitor_pid" "$prior_int" "$prior_term" 0 || status=$?
    [[ "$status" -eq 1 && -f "$failure_marker" && -z "$OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID" &&
       "$(trap -p INT)" == "$prior_int" && "$(trap -p TERM)" == "$prior_term" ]] &&
        ! kill -0 "$monitor_pid" 2>/dev/null
); then
    test_pass
else
    test_fail "evidence failure can leak the synthesis monitor or installed traps"
fi

test_case "synthesis monitor cancellation closes the PID handoff window"
progressive_synthesis_monitor() { sleep 300; }
handoff_monitor_pid=""
_octopus_test_after_synthesis_spawn() {
    handoff_monitor_pid="$1"
    octopus_probe_cancel_active TERM
}
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="handoff-fixture"
OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID=""
OCTOPUS_ACTIVE_PROBE_PIDS=()
OCTOPUS_ACTIVE_PROBE_AGENTS=()
OCTOPUS_ACTIVE_PROBE_TASK_IDS=()
if _octopus_probe_start_synthesis_monitor "handoff-fixture" "fixture" 2; then
    handoff_status=0
else
    handoff_status=$?
fi
unset -f _octopus_test_after_synthesis_spawn
if [[ "$handoff_status" -eq 143 && "$handoff_monitor_pid" =~ ^[0-9]+$ ]] \
   && ! kill -0 "$handoff_monitor_pid" 2>/dev/null \
   && [[ -z "$OCTOPUS_ACTIVE_PROBE_TASK_GROUP" \
      && "$OCTOPUS_ACTIVE_PROBE_SYNTHESIS_LAUNCHING" == "false" ]]; then
    test_pass
else
    test_fail "synthesis monitor survived or was re-registered during PID handoff"
fi

test_case "probe synthesis success removes its recovery marker at runtime"
success_marker="$TEST_TMP_DIR/synthesis-success.marker"
touch "$success_marker"
synthesize_probe_results() { return 0; }
display_progress_summary() { return 0; }
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="synthesis-success"
if _octopus_probe_finalize_synthesis "synthesis-success" "fixture" 1 \
    "$success_marker" "" "" ""; then
    synthesis_success_status=0
else
    synthesis_success_status=$?
fi
if [[ "$synthesis_success_status" -eq 0 && ! -e "$success_marker" \
   && -z "$OCTOPUS_ACTIVE_PROBE_TASK_GROUP" ]]; then
    test_pass
else
    test_fail "successful synthesis kept its marker or leaked active state"
fi

test_case "probe synthesis failure keeps recovery marker and returns non-zero"
failure_marker="$TEST_TMP_DIR/synthesis-failure.marker"
touch "$failure_marker"
synthesize_probe_results() { return 41; }
display_progress_summary() { return 0; }
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="synthesis-failure"
if _octopus_probe_finalize_synthesis "synthesis-failure" "fixture" 1 \
    "$failure_marker" "" "" ""; then
    synthesis_failure_status=0
else
    synthesis_failure_status=$?
fi
if [[ "$synthesis_failure_status" -eq 41 && -e "$failure_marker" \
   && -z "$OCTOPUS_ACTIVE_PROBE_TASK_GROUP" ]]; then
    test_pass
else
    test_fail "failed synthesis lost its marker/status or leaked active state"
fi

test_case "summary failure restores probe state and returns its status"
summary_marker="$TEST_TMP_DIR/summary-failure.marker"
touch "$summary_marker"
synthesize_probe_results() { return 0; }
display_progress_summary() { return 37; }
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="summary-failure"
if _octopus_probe_finalize_synthesis "summary-failure" "fixture" 1 \
    "$summary_marker" "" "" ""; then
    summary_failure_status=0
else
    summary_failure_status=$?
fi
if [[ "$summary_failure_status" -eq 37 && ! -e "$summary_marker" \
   && -z "$OCTOPUS_ACTIVE_PROBE_TASK_GROUP" ]]; then
    test_pass
else
    test_fail "summary failure bypassed cleanup or lost its status"
fi

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

_c6_orig_pwd="$(pwd -P)"
_c6_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c6_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c6_dir_arg="."
case "$_c6_dir_arg" in
    /*) ;;
    *) _c6_dir_arg="${_c6_orig_pwd%/}/$_c6_dir_arg" ;;
esac
_C6_SUITE_DIR="$(CDPATH='' cd -P -- "$_c6_dir_arg" && pwd -P)"
unset _c6_orig_pwd _c6_dir_arg

# shellcheck source=tests/helpers/c6-group-supervisor.sh
source "$_C6_SUITE_DIR/../helpers/c6-group-supervisor.sh"
c6_run_suite_groups "${BASH_SOURCE[0]}" "${octo_groups[@]}"
