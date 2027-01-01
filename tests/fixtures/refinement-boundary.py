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
        binary.write_text('''#!/bin/sh
if [ "${TEST_REQUIRE_AIAPI_ISOLATION:-0}" = 1 ] && [ -n "${AIAPI_NETWORK_API_KEY+x}" ]; then
    exit 91
fi
case "$1" in
--help) echo --restricted --safe-mode;;
sandbox) exit "${TEST_BOUNDARY_FAILURE:-0}";;
mcp) [ "${2:-}" = list ] || exit 90; printf '[]\\n';;
*) exit 90;;
esac
''')
        binary.chmod(0o755)
    return str(binaries)
