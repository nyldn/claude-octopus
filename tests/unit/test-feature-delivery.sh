#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'feature-delivery
        command-prd-score
        spec-state-failures' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
feature-delivery)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "portable feature delivery acceptance"
test_case "shipped package and complete offline feature lifecycle"
if python3 "$SCRIPT_DIR/test-feature-delivery.py"; then
    test_pass
else
    test_fail "feature delivery acceptance failed"
fi
test_summary
;;

command-prd-score)
# Tests for /octo:prd-score command file integrity
# Validates: file exists, frontmatter with arguments, scoring categories, grade scale, registration
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "/octo:prd-score command file integrity"

CMD_FILE="$PROJECT_ROOT/commands/prd-score.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. File exists ──────────────────────────────────────────────────
if [[ -f "$CMD_FILE" ]]; then
    pass "prd-score.md exists"
else
    fail "prd-score.md exists" "file not found at $CMD_FILE"
fi

# ── 2. YAML frontmatter uses 'command:' field ───────────────────────
if head -1 "$CMD_FILE" | grep -q "^---$"; then
    if grep -c "^command: prd-score" "$CMD_FILE" >/dev/null 2>&1; then
        pass "frontmatter has command: prd-score"
    else
        fail "frontmatter has command: prd-score" "missing or incorrect command field"
    fi
else
    fail "frontmatter has command: prd-score" "no YAML frontmatter found"
fi

# ── 3. Has arguments field in frontmatter ────────────────────────────
if grep -c "^arguments:" "$CMD_FILE" >/dev/null 2>&1; then
    pass "frontmatter has arguments field"
else
    fail "frontmatter has arguments field" "prd-score requires a file argument"
fi

# ── 4. Scoring categories A-D ───────────────────────────────────────
for category in "Category A" "Category B" "Category C" "Category D"; do
    if grep -c "$category" "$CMD_FILE" >/dev/null 2>&1; then
        pass "scoring category: $category"
    else
        fail "scoring category: $category" "missing from command file"
    fi
done

# ── 5. 100-point reference ──────────────────────────────────────────
if grep -c "100-point" "$CMD_FILE" >/dev/null 2>&1; then
    pass "references 100-point framework"
else
    fail "references 100-point framework" "missing 100-point scoring reference"
fi

# ── 6. Grade scale ──────────────────────────────────────────────────
if grep -c "Grade Scale" "$CMD_FILE" >/dev/null 2>&1; then
    pass "contains Grade Scale"
else
    fail "contains Grade Scale" "missing Grade Scale definition"
fi

# ── 7. Category point totals sum to 100 ─────────────────────────────
# Verify via static content - categories mention 25, 25, 30, 20
if grep -c "25 points" "$CMD_FILE" >/dev/null 2>&1 && grep -c "30 points" "$CMD_FILE" >/dev/null 2>&1 && grep -c "20 points" "$CMD_FILE" >/dev/null 2>&1; then
    pass "category point totals present (25+25+30+20=100)"
else
    fail "category point totals present" "expected 25+25+30+20=100 points across categories"
fi

# ── 8. Registered in plugin.json ─────────────────────────────────────
if grep -c "prd-score.md" "$PLUGIN_JSON" >/dev/null 2>&1; then
    pass "registered in plugin.json"
else
    fail "registered in plugin.json" "prd-score.md not found in plugin.json"
fi
test_summary
;;

spec-state-failures)
# Run the Spec completion recipes with deterministic publication and state failures.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Spec publication and state failures"

test_case "Spec completion requires publication and saved phase state"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
spec_path = "specs/001-fixture/Custom Spec.md"
operations = [f"save:spec:{spec_path}", "update_context:spec", "update_metrics:phases_completed",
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
elif [[ "$operation" == save:spec ]]; then
    operation="$operation:$7"
fi
printf '%s\\n' "$operation" >> "$OCTO_TEST_CALLS"
[[ "$operation" != "$OCTO_TEST_FAILURE" ]]
"""
    for helper in (helpers / "feature-workflow.sh", plugin / "scripts/state-manager.sh"):
        helper.write_text(record)
        helper.chmod(0o755)
    (helpers / "check-providers.sh").write_text("printf 'codex:available\\n'\n")

    for tree in (".claude/skills", "skills", "codex-skills", "portable-skills",
                 "adapters/factory/skills"):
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
                               SPEC_RESEARCH_RUN="fixture-run", SPEC_PATH=spec_path,
                               FEATURE_SELECTOR="specs/001-fixture",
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
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
