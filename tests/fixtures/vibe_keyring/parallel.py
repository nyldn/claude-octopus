"""Run independent unittest cases concurrently and report them in loader order."""

from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from itertools import zip_longest
import os
import unittest


MAX_WORKERS = 6


def worker_count():
    try:
        cpus = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cpus = os.cpu_count() or 1
    limit = max(1, min(cpus, MAX_WORKERS))
    requested = os.environ.get("OCTO_TEST_JOBS", "")
    if 0 < len(requested) <= 2 and requested.isascii() and requested.isdecimal():
        jobs = int(requested)
        if 1 <= jobs <= MAX_WORKERS:
            return jobs
    return limit


def progress(test):
    try:
        os.write(2, f"Running {test.id()}\n".encode())
    except OSError:
        pass  # The CI runner may have closed its output pipe.


class CaseEvents:
    """Save unittest callbacks for replay on the thread that owns the result."""

    failfast = False

    def __init__(self, test):
        self.events = []
        test(self)

    def __getattr__(self, name):
        if name in {
            "startTest", "stopTest", "addSuccess", "addError", "addFailure",
            "addSkip", "addSubTest", "addExpectedFailure", "addUnexpectedSuccess",
            "addDuration",
        }:
            return lambda *args: self.events.append((name, args))
        raise AttributeError(name)

    def replay(self, result, *, variant=False):
        success = False
        duration = 0
        for name, args in self.events:
            if variant and name in {"startTest", "stopTest", "addSuccess", "addDuration"}:
                if name == "addSuccess":
                    success = True
                elif name == "addDuration":
                    duration = args[1]
                continue
            callback = getattr(result, name, None)
            if callback is not None:
                callback(*args)
        return success, duration


# Dispatch the expensive discovery and setup commands early. The two long
# loops have independent variants, each of which gets its own HOME and venv.
EARLY_CASES = (
    "test_automatic_discovery_does_not_load_vibe_code",
    "test_env_python_entrypoints_use_the_selected_environment",
    "test_resumed_setup_preserves_completed_keyring_selection",
    "test_broad_live_readiness_does_not_load_vibe_code",
)


def variants(case, name):
    inputs = case.variant_inputs.get(name)
    if not inputs:
        yield case, case
        return
    for index in range(len(inputs)):
        variant = type(case)(name)
        variant.variant_index = index
        yield case, variant


def work_items(cases):
    by_name = {case.id().rsplit(".", 1)[-1]: case for case in cases}
    early = [variants(by_name.pop(name), name) for name in EARLY_CASES if name in by_name]
    for batch in zip_longest(*early):
        for item in batch:
            if item is not None:
                yield item
    for name in (
        "test_one_provider_setup_carries_the_selected_vibe_context",
        "test_preflight_keyring_deferral_names_the_explicit_setup_flow",
    ):
        if name in by_name:
            yield from variants(by_name.pop(name), name)
    for name, case in by_name.items():
        yield from variants(case, name)


def expected_variants(case):
    name = case.id().rsplit(".", 1)[-1]
    inputs = case.variant_inputs.get(name)
    return len(inputs) if inputs else 1


def replay_case(case, futures, expected_count, result):
    if expected_count == 1 and len(futures) == 1:
        futures[0].result().replay(result)
        return

    result.startTest(case)
    try:
        outcomes = [future.result().replay(result, variant=True) for future in futures]
        if hasattr(result, "addDuration"):
            result.addDuration(case, sum(duration for _, duration in outcomes))
        if len(futures) == expected_count and all(success for success, _ in outcomes):
            result.addSuccess(case)
    finally:
        result.stopTest(case)


class ParallelSuite(unittest.TestSuite):
    def run(self, result, debug=False):
        # unittest buffering replaces process-wide stdout/stderr. Failfast
        # must also run serially to stop before the next method starts.
        if debug or result.buffer or result.failfast:
            return super().run(result, debug)

        cases = list(self)
        expected = {case: expected_variants(case) for case in cases}
        queue = work_items(cases)
        jobs = worker_count()
        futures = {}
        active = set()
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            while not result.shouldStop:
                for case, variant in queue:
                    if case not in futures:
                        progress(case)
                    future = pool.submit(CaseEvents, variant)
                    futures.setdefault(case, []).append(future)
                    active.add(future)
                    if len(active) == jobs:
                        break
                if not active:
                    break
                _, active = wait(active, return_when=FIRST_COMPLETED)

        for case in cases:
            if case in futures:
                replay_case(case, futures[case], expected[case], result)
        return result
