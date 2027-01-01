"""Install inert client capability stubs for dispatch contract tests."""
import shutil
from pathlib import Path


def install(root, scripts):
    helpers = scripts / "helpers"
    helpers.mkdir(exist_ok=True)
    for name in ("refinement-input-boundary.py", "refinement-codex-policy.py", "refinement-admission.sh"):
        shutil.copy2(root / "scripts/helpers" / name, helpers / name)
    # The admission check reads the real context-budget libraries.
    if not (scripts / "lib").exists():
        (scripts / "lib").symlink_to(root / "scripts/lib")
    binaries = scripts / "fake-clients"
    binaries.mkdir()
    for name in ("codex", "claude", "custom-claude"):
        binary = binaries / name
        binary.write_text("#!/bin/sh\n[ -z \"${XINDU_API_KEY+x}\" ] || exit 77\ncase \"$1\" in\n--help) echo --restricted --safe-mode;;\nmcp) echo '[]';;\nsandbox) exit \"${TEST_BOUNDARY_FAILURE:-0}\";;\n*) exit 90;;\nesac\n")
        binary.chmod(0o755)
    return str(binaries)
