#!/usr/bin/env python3
"""Run one unittest file with optional per-test timing.

Usage: python3 tests/helpers/python-timing-runner.py <test-file.py> [unittest args...]

Behaves like ``python3 -m unittest`` for that file. When set, it also writes:
  OCTO_CASE_TIMING_FILE  one JSON line per test: case_name, status, duration_ms
  OCTO_LAST_CASE_FILE    the id of the running test, replaced atomically
"""
import importlib.util
import json
import os
import sys
import time
import unittest


def _write_last_case(test_id):
    path = os.environ.get("OCTO_LAST_CASE_FILE")
    if not path:
        return
    tmp = f"{path}.{os.getpid()}.tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write(test_id + "\n")
        os.replace(tmp, path)
    except OSError:
        pass


def _write_case(test_id, status, duration_ms):
    path = os.environ.get("OCTO_CASE_TIMING_FILE")
    if not path:
        return
    record = {"case_name": test_id, "status": status, "duration_ms": duration_ms}
    try:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(record) + "\n")
    except OSError:
        pass


class TimingResult(unittest.TextTestResult):
    """Text result that records each test's monotonic duration and outcome."""

    def startTest(self, test):
        self._octo_status = "pass"
        self._octo_start = time.monotonic()
        _write_last_case(test.id())
        super().startTest(test)

    def stopTest(self, test):
        super().stopTest(test)
        start = getattr(self, "_octo_start", None)
        if start is not None:
            elapsed = max(0, int((time.monotonic() - start) * 1000))
            _write_case(test.id(), self._octo_status, elapsed)
            self._octo_start = None

    def _mark(self, status):
        # A failure outranks a skip; neither is overwritten by a later pass.
        if getattr(self, "_octo_status", "pass") != "fail":
            self._octo_status = status

    def addFailure(self, test, err):
        self._mark("fail")
        super().addFailure(test, err)

    def addError(self, test, err):
        self._mark("fail")
        super().addError(test, err)

    def addUnexpectedSuccess(self, test):
        self._mark("fail")
        super().addUnexpectedSuccess(test)

    def addSkip(self, test, reason):
        self._mark("skip")
        super().addSkip(test, reason)

    def addSubTest(self, test, subtest, err):
        if err is not None:
            self._mark("fail")
        super().addSubTest(test, subtest, err)


def main(argv=None):
    """Load the test file as a module and run unittest over it; exits via unittest."""
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0].startswith("-"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    test_file = os.path.abspath(argv[0])
    if not os.path.isfile(test_file):
        print(f"python-timing-runner: test file not found: {argv[0]}", file=sys.stderr)
        return 2
    # Match direct execution: the test file's directory leads the import path.
    sys.path[0] = os.path.dirname(test_file)
    spec = importlib.util.spec_from_file_location(
        os.path.splitext(os.path.basename(test_file))[0], test_file)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    # unittest.main exits with its own status codes, as `python3 -m unittest` does.
    unittest.main(
        module=module,
        argv=[test_file] + argv[1:],
        testRunner=unittest.TextTestRunner(resultclass=TimingResult),
    )


if __name__ == "__main__":
    sys.exit(main())
