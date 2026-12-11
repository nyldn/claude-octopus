#!/usr/bin/env python3
"""Run one unittest file with optional per-test timing.

Usage: python3 tests/helpers/python-timing-runner.py <test-file.py> [unittest args...]

Behaves like ``python3 -m unittest`` for that file, including -v and -f. A file
inside a package (its directory has __init__.py) is imported by its dotted
name, so relative imports work. When set, it also writes:
  OCTO_CASE_TIMING_FILE  one JSON line per test: case_name, status, duration_ms
  OCTO_LAST_CASE_FILE    the running test id as a JSON string, replaced atomically
"""
import importlib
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
            handle.write(json.dumps(test_id) + "\n")
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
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
        self._octo_status = None
        self._octo_start = time.monotonic()
        _write_last_case(test.id())
        super().startTest(test)

    def stopTest(self, test):
        super().stopTest(test)
        start = getattr(self, "_octo_start", None)
        if start is not None:
            elapsed = max(0, int((time.monotonic() - start) * 1000))
            exc_type = sys.exc_info()[0]
            if exc_type is not None and issubclass(exc_type, KeyboardInterrupt):
                status = "interrupted"
            else:
                # No outcome was reported: the test was cut short (e.g. KeyboardInterrupt).
                status = self._octo_status or "interrupted"
            _write_case(test.id(), status, elapsed)
            self._octo_start = None

    def _mark(self, status):
        # A failure outranks every other outcome reported for the same test.
        if getattr(self, "_octo_status", None) != "fail":
            self._octo_status = status

    def addSuccess(self, test):
        self._mark("pass")
        super().addSuccess(test)

    def addExpectedFailure(self, test, err):
        self._mark("pass")
        super().addExpectedFailure(test, err)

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


class TimingTestRunner(unittest.TextTestRunner):
    """unittest.main builds this with the -v/-f/-b flags it parsed."""

    resultclass = TimingResult


def _set_import_paths(primary_dir, extra_dir=None):
    """Expose primary_dir, optional extra_dir, and cwd without overwriting PYTHONPATH."""
    helper_dir = os.path.dirname(os.path.abspath(__file__))
    cwd = os.getcwd()
    rest = list(sys.path)
    if not getattr(sys.flags, "safe_path", False) and rest and os.path.abspath(rest[0]) == helper_dir:
        rest.pop(0)
    prefix = [primary_dir]
    if extra_dir and extra_dir not in prefix:
        prefix.append(extra_dir)
    if cwd and cwd not in prefix:
        prefix.append(cwd)
    sys.path[:] = prefix + [p for p in rest if p not in prefix]


def _relative_module_name(test_file):
    """Return (dotted_name, base_dir) when test_file is an importable path under cwd."""
    cwd = os.getcwd()
    for target, base in ((test_file, cwd), (os.path.realpath(test_file), os.path.realpath(cwd))):
        try:
            rel = os.path.relpath(target, base)
        except ValueError:
            continue
        if rel == os.curdir or rel == os.pardir or rel.startswith(os.pardir + os.sep):
            continue
        stem, ext = os.path.splitext(rel)
        if ext != ".py":
            continue
        parts = stem.split(os.sep)
        if len(parts) > 1 and all(part.isidentifier() for part in parts):
            return ".".join(parts), base
    return None, None


def _load_module(test_file):
    """Import a package or namespace-package test by dotted name; else load by path."""
    directory = os.path.dirname(test_file)
    dotted, rel_base = _relative_module_name(test_file)
    if dotted is not None:
        orig_path = list(sys.path)
        # Resolve and verify the dotted namespace before adding the test
        # directory to sys.path so a sibling file like nested/nested.py cannot
        # shadow the `nested` namespace package.
        _set_import_paths(rel_base)
        try:
            spec = importlib.util.find_spec(dotted)
        except (ImportError, ValueError, OSError):
            spec = None
        if spec is not None and spec.origin and os.path.exists(spec.origin) and os.path.samefile(spec.origin, test_file):
            if not os.path.isfile(os.path.join(directory, "__init__.py")):
                _set_import_paths(rel_base, extra_dir=directory)
            module = importlib.util.module_from_spec(spec)
            sys.modules[spec.name] = module
            spec.loader.exec_module(module)
            return module
        sys.path[:] = orig_path
    parts = [os.path.splitext(os.path.basename(test_file))[0]]
    root = directory
    while os.path.isfile(os.path.join(root, "__init__.py")):
        parts.insert(0, os.path.basename(root))
        root = os.path.dirname(root)
    if len(parts) > 1:
        _set_import_paths(root)
        return importlib.import_module(".".join(parts))
    # Match direct execution and `python3 -m unittest`: both test dir and cwd import.
    _set_import_paths(directory)
    spec = importlib.util.spec_from_file_location(parts[0], test_file)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def main(argv=None):
    """Load the test file and run unittest over it; exits via unittest."""
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0].startswith("-"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    test_file = os.path.abspath(argv[0])
    if not os.path.isfile(test_file):
        print(f"python-timing-runner: test file not found: {argv[0]}", file=sys.stderr)
        return 2
    module = _load_module(test_file)
    # unittest.main exits with its own status codes, as `python3 -m unittest` does.
    unittest.main(module=module, argv=[test_file] + argv[1:], testRunner=TimingTestRunner)


if __name__ == "__main__":
    sys.exit(main())
