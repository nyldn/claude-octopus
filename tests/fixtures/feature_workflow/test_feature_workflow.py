"""Expose the hyphenated feature workflow module to unittest discovery."""

import importlib.util
from pathlib import Path
import sys


def load_tests(loader, _tests, _pattern):
    name = 'tests.unit.test-feature-workflow'
    if name not in sys.modules:
        source = Path(__file__).resolve().parents[2] / 'unit/test-feature-workflow.py'
        spec = importlib.util.spec_from_file_location(name, source)
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            del sys.modules[name]
            raise
    return loader.loadTestsFromModule(sys.modules[name])
