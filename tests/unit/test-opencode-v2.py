#!/usr/bin/env python3
"""Exercise both OpenCode generations without auth, installs, or model calls."""
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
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
    "test_live_deadline_includes_startup_and_both_probes",
    "test_failed_direct_probe_completes_its_durable_seat",
    "test_registry_declares_the_implemented_health_contract",
)


def run_case(case):
    result = unittest.TestResult()
    case.run(result)
    return result


def run_parallel(result):
    # Each method owns its environment and files. Overlap independent probes
    # and their waits, while keeping every real CLI invocation in a child process.
    workers = min(4, os.cpu_count() or 1)
    priority = {name: index for index, name in enumerate(LONG_TESTS)}
    cases = sorted(unittest.defaultTestLoader.loadTestsFromTestCase(OpenCodeCompatibility),
                   key=lambda case: priority.get(case.id().rsplit(".", 1)[-1], len(priority)))
    try:
        OpenCodeCompatibility.setUpClass()
        with ThreadPoolExecutor(max_workers=workers) as executor:
            # Merge on the main thread in submission order, including any
            # failing subtests and their original tracebacks.
            for case_result in executor.map(run_case, cases):
                result.testsRun += case_result.testsRun
                for outcome in ("failures", "errors", "skipped",
                                "expectedFailures", "unexpectedSuccesses"):
                    getattr(result, outcome).extend(getattr(case_result, outcome))
    finally:
        OpenCodeCompatibility.doClassCleanups()


if __name__ == "__main__":
    if len(sys.argv) > 1:
        unittest.main()
    else:
        sys.exit(not unittest.TextTestRunner(verbosity=0).run(run_parallel).wasSuccessful())
