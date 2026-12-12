#!/usr/bin/env python3
"""Exercise both OpenCode generations without auth, installs, or model calls."""
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import signal
import sys
import unittest

# Import fixture code from this entry point, independently of the target repo.
FIXTURE_IMPORT_ROOT = Path(__file__).resolve().parents[1] / "fixtures"
sys.path.insert(0, str(FIXTURE_IMPORT_ROOT))

from opencode_v2.cases_1 import OpenCodeCases1
from opencode_v2.cases_2 import OpenCodeCases2
from opencode_v2.cases_3 import OpenCodeCases3
from opencode_v2.cases_4 import OpenCodeCases4
from opencode_v2.cases_5 import OpenCodeCases5
from opencode_v2.fixture import STOP_EVENT

class OpenCodeCompatibility(OpenCodeCases1, OpenCodeCases2, OpenCodeCases3, OpenCodeCases4, OpenCodeCases5):
    pass


del OpenCodeCases1, OpenCodeCases2, OpenCodeCases3, OpenCodeCases4, OpenCodeCases5

# Start the largest real-probe matrices early so they can overlap other tests.
LONG_TESTS = (
    "test_workflow_admission_confirms_sqlite_and_environment_logins",
    "test_fixed_panel_checks_selected_opencode_missing_from_panel",
    "test_single_probe_admits_a_pinned_opencode_roster",
    "test_live_preflight_bootstrap_does_not_run_project_path_tools_or_startup",
    "test_selected_admission_failure_preserves_broad_cache",
    "test_failed_direct_probe_completes_its_durable_seat",
    "test_registry_declares_the_implemented_health_contract",
)

# These tests need their production deadlines even under CPU contention.
SERIAL_TESTS = (
    "test_external_python_capability_probe_has_a_deadline_and_reaps_its_group",
    "test_live_deadline_includes_startup_and_both_probes",
)

stop_signal = None


def request_stop(signum, _frame):
    # Let fixtures unwind at a safe point, including when a signal arrives
    # during subprocess startup or cleanup on the main thread.
    global stop_signal
    if stop_signal is None:
        stop_signal = signum
        STOP_EVENT.set()


def run_case(case):
    result = unittest.TestResult()
    case.run(result)
    return result


def merge_results(result, case_result):
    result.testsRun += case_result.testsRun
    for outcome in ("failures", "errors", "skipped", "expectedFailures", "unexpectedSuccesses"):
        getattr(result, outcome).extend(getattr(case_result, outcome))


def run_parallel(result):
    if STOP_EVENT.is_set():
        return
    # Each method owns its environment and files. Overlap independent probes
    # and their waits, while keeping every real CLI invocation in a child process.
    cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count() or 1
    workers = min(3 if cpus <= 4 else 4, cpus)
    priority = {name: index for index, name in enumerate(LONG_TESTS)}
    cases = {case.id().rsplit(".", 1)[-1]: case
             for case in unittest.defaultTestLoader.loadTestsFromTestCase(OpenCodeCompatibility)}
    serial_cases = [cases.pop(name) for name in SERIAL_TESTS]
    parallel_cases = [cases[name] for name in sorted(cases, key=lambda name: priority.get(name, len(priority)))]
    try:
        OpenCodeCompatibility.setUpClass()
        if STOP_EVENT.is_set():
            return
        with ThreadPoolExecutor(max_workers=workers) as executor:
            # Merge on the main thread in submission order, including any
            # failing subtests and their original tracebacks.
            try:
                for case_result in executor.map(run_case, parallel_cases):
                    merge_results(result, case_result)
            except KeyboardInterrupt:
                STOP_EVENT.set()
                raise
        for case in serial_cases:
            if STOP_EVENT.is_set():
                break
            merge_results(result, run_case(case))
    finally:
        OpenCodeCompatibility.doClassCleanups()
        cleanup = unittest.FunctionTestCase(OpenCodeCompatibility.doClassCleanups)
        for error in OpenCodeCompatibility.tearDown_exceptions:
            result.addError(cleanup, error)


def main():
    signal.signal(signal.SIGTERM, request_stop)
    signal.signal(signal.SIGINT, request_stop)
    ready_file = os.environ.get("OCTO_OPENCODE_READY_FILE")
    if ready_file:
        tmp_ready = f"{ready_file}.tmp"
        with open(tmp_ready, "w", encoding="utf-8") as handle:
            handle.write("ready\n")
        os.replace(tmp_ready, ready_file)
    if STOP_EVENT.is_set():
        return 128 + (stop_signal or signal.SIGTERM)
    try:
        if len(sys.argv) > 1:
            try:
                result = unittest.main(exit=False).result
            except KeyboardInterrupt:
                OpenCodeCompatibility.doClassCleanups()
                raise
        else:
            result = unittest.TextTestRunner(verbosity=0).run(run_parallel)
    except KeyboardInterrupt:
        print("OpenCode compatibility tests interrupted", file=sys.stderr)
        return 128 + (stop_signal or signal.SIGINT)
    if stop_signal is not None:
        return 128 + stop_signal
    return int(not result.wasSuccessful())


if __name__ == "__main__":
    sys.exit(main())
