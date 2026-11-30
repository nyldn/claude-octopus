#!/usr/bin/env bash
# Run the Spec completion recipes with deterministic publication and state failures.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Spec publication and state failures"

test_case "Spec completion requires publication and saved phase state"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
operations = ["save:spec", "update_context:spec", "update_metrics:phases_completed",
              "update_metrics:provider:codex", "update_metrics:provider:claude"]
required = operations[:3]
failures = []
checked = 0

with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
    plugin = Path(directory)
    helpers = plugin / "scripts/helpers"
    helpers.mkdir(parents=True)
    record = """#!/usr/bin/env bash
operation="$1:$2"
if [[ "$operation" == update_metrics:provider ]]; then
    operation="$operation:$3"
fi
printf '%s\\n' "$operation" >> "$OCTO_TEST_CALLS"
[[ "$operation" != "$OCTO_TEST_FAILURE" ]]
"""
    for helper in (helpers / "feature-workflow.sh", plugin / "scripts/state-manager.sh"):
        helper.write_text(record)
        helper.chmod(0o755)
    (helpers / "check-providers.sh").write_text("printf 'codex:available\\n'\n")

    for tree in (".claude/skills", "skills", "codex-skills"):
        entry = root / tree / "flow-spec/SKILL.md"
        step = entry.read_text().split("### STEP 8: Save & Update State", 1)[1]
        step = step.split("**Present final summary to user:**", 1)[0]
        save, update = re.findall(r"```bash\n(.*?)\n```", step, re.S)
        calls = plugin / "calls"
        for options in ("-c", "-euc"):
            for conditional in (False, True):
                for failing in ("none", *operations):
                    calls.write_text("")
                    env = dict(os.environ, OCTO_ROOT=str(plugin), CLAUDE_PLUGIN_ROOT=str(plugin),
                               CODEX_PLUGIN_ROOT=str(plugin), FEATURE_RUNTIME_DIR=str(plugin),
                               SPEC_RESEARCH_RUN="fixture-run", FEATURE_SELECTOR="fixture",
                               OCTO_TEST_CALLS=str(calls), OCTO_TEST_FAILURE=failing)
                    program = save + "\n" + update + "\nprintf 'Spec completion reached\\n'\n"
                    if conditional:
                        program = "(\n" + program + "\n) && exit 0; exit $?"
                    result = subprocess.run(["bash", options, program], env=env, cwd=plugin,
                                            text=True, capture_output=True, timeout=10)
                    observed = calls.read_text().splitlines()
                    completion = failing not in required
                    expected = operations if completion else operations[:operations.index(failing) + 1]
                    valid = (observed == expected and
                             (result.returncode == 0) == completion and
                             ("Spec completion reached" in result.stdout) == completion)
                    if failing.startswith("update_metrics:provider"):
                        provider = failing.rsplit(":", 1)[1]
                        valid = valid and f"Could not record Spec provider usage for {provider}" in result.stderr
                    if not valid:
                        failures.append(f"{tree}, {options}, conditional={conditional}, {failing}: "
                                        f"exit={result.returncode}, writes={observed}")
                    checked += 1
print(f"{checked - len(failures)}/{checked} Spec completion controls passed")
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY
then
    test_pass
else
    test_fail "Spec completion did not reflect publication or state persistence"
fi
test_summary
