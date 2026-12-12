#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal=$1 pid
    for pid in $(jobs -p); do
        wait "$pid"
    done
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Native skill registration
set +e
(
prepare_group native-skill-registration || exit 1
set +uo pipefail
# Claude must discover native skills while Codex keeps its adapted tree.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
test_suite "Native skill registration"
export TMPDIR="$TEST_TMP_DIR"
test_case "Claude registrations preserve native bodies, names, alias and starter pack"
if python3 - "$PROJECT_ROOT" <<'PY'
import json
import importlib.util
import re
import sys
from pathlib import Path
root = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("assembly", root / "scripts/validate-plugin-assembly.py")
assembly = importlib.util.module_from_spec(spec)
spec.loader.exec_module(assembly)
manifest = json.loads((root / '.claude-plugin/plugin.json').read_text())
registered = {path: (root / path / 'SKILL.md').read_text() for path in manifest['skills']}
# These workflows consume agreed scope or ask the user during execution.
# Native discovery must keep them in the conversation, just like command loaders.
for name in ('flow-develop', 'flow-deliver', 'skill-debate'):
    entry = registered['./skills/' + name]
    frontmatter, error = assembly.extract_frontmatter(entry)
    assert not error
    assert frontmatter.get('context') != 'fork', f'conversation-dependent workflow forks: {name}'
for path, text in registered.items():
    assert 'Host: Codex CLI' not in text, f'Claude loads Codex instructions: {path}'
native = list((root / '.claude/skills').glob('*/SKILL.md'))
for source in native:
    name = re.search(r'^name: (.+)$', source.read_text(), re.M)[1]
    native_text = (root / 'skills' / name / 'SKILL.md').read_text()
    assert native_text.startswith(source.read_text()), f'native body changed: {source}'
    supplement = native_text[len(source.read_text()):]
    if supplement:
        assert re.search(r'^execution_mode: enforced$', source.read_text(), re.M), name
        assert 'Execution Contract (MANDATORY - CANNOT SKIP)' in supplement
        assert 'generated Claude Code skill' in supplement
        assert 'Do not claim provider output' in supplement
    if name in {'octopus-security-audit', 'skill-staged-review'}:
        assert supplement, f'missing native execution contract: {name}'
    meta, error = assembly.extract_frontmatter(source.read_text())
    assert not error
    assert meta.get('agent') not in {'Explore', 'Plan'}, f'read-only agent cannot execute native workflow: {source}'
assert set(registered) == {'./' + str(f.parent.relative_to(root)) for f in (root / 'skills').rglob('SKILL.md')}, 'automatic and explicit discovery differ'
assert len(registered) == 64, 'existing skill registration count changed'
assert any(re.search(r'^name: skill-verify$', text, re.M) for text in registered.values()), 'verification alias lost'
assert sum('/octopus-starter-pack/' in path for path in registered) == 4, 'starter pack lost'
assert json.loads((root / '.codex-plugin/plugin.json').read_text())['skills'] == './codex-skills/'
assert 'Host: Codex CLI' in (root / 'codex-skills/flow-develop/SKILL.md').read_text()
assert 'Bash tool' in (root / '.claude/skills/flow-develop/SKILL.md').read_text()
print(f'{len(native)} native sources and {len(registered)} registrations checked')
PY
then test_pass; else test_fail "host-specific skill registration contract failed"; fi

test_summary
)
group_status=$?
set -e
record_group native-skill-registration "$group_status"

# Skill frontmatter
set +e
(
prepare_group skill-frontmatter || exit 1
set +uo pipefail
# Test Suite: YAML Frontmatter Validation
# Ensures all skills have proper YAML frontmatter for Claude Code recognition


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "YAML Frontmatter Validation"

set +o pipefail  # restore: original did not use pipefail

set -e

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

warn() { echo "$1"; }

info() { echo "$1"; }

# Check if yq is installed (for YAML parsing)
check_dependencies() {
  if ! command -v yq &> /dev/null; then
    warn "yq not installed - using grep-based validation (less accurate)"
    warn "Install yq for better validation: brew install yq"
  fi
}

# Validate YAML frontmatter structure
validate_frontmatter() {
  local file="$1"
  local filename
  filename=$(basename "$file")

  info "\nValidating: $filename"

  # Check if file has YAML frontmatter
  if ! head -n 1 "$file" | grep -q "^---$"; then
    fail "$filename: Missing opening YAML frontmatter delimiter (---)"
    return 1
  fi

  # Check if frontmatter closes
  if ! tail -n +2 "$file" | grep -q "^---$"; then
    fail "$filename: Missing closing YAML frontmatter delimiter (---)"
    return 1
  fi

  pass "$filename: Has YAML frontmatter delimiters"

  # Extract frontmatter
  local frontmatter
  frontmatter=$(awk '/^---$/{if(++count==2) exit} count==1' "$file")

  # Check required fields
  local has_name=false
  local has_description=false
  local has_trigger=false

  if echo "$frontmatter" | grep -q "^name:"; then
    has_name=true
    pass "$filename: Has 'name' field"
  else
    fail "$filename: Missing required 'name' field"
  fi

  if echo "$frontmatter" | grep -q "^description:"; then
    has_description=true
    pass "$filename: Has 'description' field"
  else
    fail "$filename: Missing required 'description' field"
  fi

  if echo "$frontmatter" | grep -q "^trigger:"; then
    has_trigger=true
    pass "$filename: Has 'trigger' field"
  else
    # Trigger is optional for some skills, just warn
    warn "$filename: No 'trigger' field (may be intentional)"
  fi

  # Validate 'name' is kebab-case
  if $has_name; then
    local name_value
    name_value=$(echo "$frontmatter" | grep "^name:" | sed 's/name: *//' | tr -d '"' | tr -d "'")
    if [[ "$name_value" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
      pass "$filename: 'name' is properly kebab-cased: $name_value"
    else
      fail "$filename: 'name' should be kebab-case, got: $name_value"
    fi
  fi

  # Validate 'description' is not empty (v8.0: all descriptions are single-line)
  if $has_description; then
    local desc_line
    desc_line=$(echo "$frontmatter" | grep "^description:")
    local desc_value
    desc_value=$(echo "$desc_line" | sed 's/description: *//')
    if [ -n "$desc_value" ]; then
      pass "$filename: 'description' has value"
      # v8.0: Verify single-line format — check if description line itself ends with |
      if echo "$desc_line" | grep -qE "^description:[[:space:]]*\|[[:space:]]*$"; then
        fail "$filename: 'description' uses multi-line format (should be single-line per v8.0)"
      fi
    else
      fail "$filename: 'description' is empty"
    fi
  fi

  # Validate 'trigger' content if present
  if $has_trigger; then
    # Check if trigger uses multi-line format (|)
    if echo "$frontmatter" | grep -A 1 "^trigger:" | grep -q "|"; then
      pass "$filename: 'trigger' uses multi-line format"

      # Manual-only skills use the trigger field as slash-menu guidance, never
      # as permission for model invocation.
      if echo "$frontmatter" | grep -q "EXPLICITLY USE"; then
        pass "$filename: 'trigger' contains explicit-use pattern"
      else
        warn "$filename: 'trigger' missing 'EXPLICITLY USE' pattern"
      fi

      # Check for "DO NOT activate" pattern
      if echo "$frontmatter" | grep -q "DO NOT activate"; then
        pass "$filename: 'trigger' contains exclusion pattern"
      else
        warn "$filename: 'trigger' missing 'DO NOT activate' exclusion pattern"
      fi
    else
      warn "$filename: 'trigger' should use multi-line format for clarity"
    fi
  fi

  return 0
}

# Main test execution
echo "================================================================"
echo "  YAML Frontmatter Validation Test Suite"
echo "================================================================"
echo

check_dependencies

# Find all skill files
skills_dir=".claude/skills"
if [ ! -d "$skills_dir" ]; then
echo -e "${RED}ERROR:${NC} Skills directory not found: $skills_dir"
echo "Run this script from the repository root"
exit 1
fi

skill_files=$(find "$skills_dir" -name "*.md" -type f)
skill_count=$(echo "$skill_files" | wc -l | tr -d ' ')

info "Found $skill_count skill files to validate"
echo

# Validate each skill
while IFS= read -r skill_file; do
validate_frontmatter "$skill_file"
done <<< "$skill_files"

# Summary
echo
echo "================================================================"
echo "  Test Results Summary"
echo "================================================================"
echo
test_summary
)
group_status=$?
set -e
record_group skill-frontmatter "$group_status"

# Skill sources
set +e
(
prepare_group skill-sources || exit 1
set +uo pipefail
# Verify skill source ownership and the legacy generator entry point.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Skill source ownership"
test_case "generation preserves authored sources and checks derived outputs"

if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import hashlib
import os
import shutil
import subprocess
import sys
import unittest

ROOT, TEMP = map(Path, sys.argv[1:])
sys.argv = sys.argv[:1]


class SkillSources(unittest.TestCase):
    """Exercise the real builder in isolated source trees."""

    def setUp(self):
        """Create a small source tree with both skill ownership layouts."""
        self.root = TEMP / self._testMethodName / 'fixture with spaces'
        scripts = self.root / 'scripts'
        scripts.mkdir(parents=True)
        for name in ['gen-skill-docs.sh', 'build-codex-skills.sh']:
            shutil.copy2(ROOT / 'scripts' / name, scripts / name)
        self.authored = self.root / '.claude/skills/flow-define/SKILL.md'
        self.authored.parent.mkdir(parents=True)
        self.authored.write_text('---\nname: flow-define\ndescription: Define the task\n---\n\nAuthored definition contract.\n')
        for name in ['flow-discover', 'skill-refine']:
            canonical = self.root / 'skills' / name / 'SKILL.md'
            canonical.parent.mkdir(parents=True)
            canonical.write_text(f'---\nname: {name}\ndescription: Phase contract\n---\n\nCanonical {name} contract.\n')
            references = canonical.parent / 'references'
            references.mkdir()
            (references / 'phase.md').write_text('Preserved phase resource.\n')
            mirror = self.root / '.claude/skills' / name / 'SKILL.md'
            mirror.parent.mkdir(parents=True)
            shutil.copy2(canonical, mirror)
        self.env = dict(os.environ, GEN_SKILL_DOCS_ROOT=str(self.root))

    def generate(self, *args, direct=False):
        """Run the selected entry point against only the fixture."""
        name = 'build-codex-skills.sh' if direct else 'gen-skill-docs.sh'
        return subprocess.run(['bash', str(self.root / 'scripts' / name), *args],
                              env=self.env, text=True, capture_output=True, timeout=30)

    def snapshot(self):
        """Record bytes and modes so check mode cannot hide a write."""
        return {str(p.relative_to(self.root)): (hashlib.sha256(p.read_bytes()).hexdigest(), p.stat().st_mode)
                for p in self.root.rglob('*') if p.is_file()}

    def assert_generated(self):
        """Require successful generation before testing drift or failures."""
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_retired_flow_templates_are_absent(self):
        """The tracked plugin must not carry a competing flow source."""
        self.assertEqual(list((ROOT / '.claude/skills').glob('flow-*/*.tmpl')), [])

    def test_generation_uses_authored_entries_and_preserves_resources(self):
        """A stale template cannot replace the active skill contract."""
        before = self.authored.read_bytes()
        (self.authored.parent / 'flow-define.tmpl').write_text('Obsolete template must not be used.\n')
        self.assert_generated()
        self.assertEqual(self.authored.read_bytes(), before)
        portable = self.root / 'skills/flow-define/SKILL.md'
        self.assertIn('Authored definition contract.', portable.read_text())
        self.assertNotIn('Obsolete template', portable.read_text())
        for name in ['flow-discover', 'skill-refine']:
            canonical = self.root / 'skills' / name
            self.assertEqual((canonical / 'SKILL.md').read_bytes(),
                             (self.root / '.claude/skills' / name / 'SKILL.md').read_bytes())
            self.assertEqual((canonical / 'references/phase.md').read_text(), 'Preserved phase resource.\n')

    def test_dry_run_is_read_only_when_current(self):
        """The compatibility flag checks current generated bytes."""
        self.assert_generated()
        before = self.snapshot()
        result = self.generate('--dry-run')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.snapshot(), before)

    def test_dry_run_reports_portable_drift_then_generation_repairs_it(self):
        """A check must detect drift without repairing it implicitly."""
        self.assert_generated()
        portable = self.root / 'skills/flow-define/SKILL.md'
        portable.write_text(portable.read_text() + 'Stale output.\n')
        before = self.snapshot()
        self.assertNotEqual(self.generate('--dry-run').returncode, 0)
        self.assertEqual(self.snapshot(), before)
        self.assert_generated()
        self.assertNotIn('Stale output.', portable.read_text())

    def test_dry_run_reports_mirror_drift_without_changing_canonical(self):
        """Claude mirrors are derived from the phase-loaded root sources."""
        self.assert_generated()
        mirror = self.root / '.claude/skills/flow-discover/SKILL.md'
        mirror.write_text('Stale mirror.\n')
        before = self.snapshot()
        self.assertNotEqual(self.generate('--dry-run').returncode, 0)
        self.assertEqual(self.snapshot(), before)
        self.assert_generated()
        self.assertEqual(mirror.read_bytes(), (self.root / 'skills/flow-discover/SKILL.md').read_bytes())

    def test_missing_canonical_source_stops_before_any_output_changes(self):
        """Both entry points reject missing inputs before deleting outputs."""
        self.assert_generated()
        for name in ['flow-discover', 'skill-refine']:
            canonical = self.root / 'skills' / name / 'SKILL.md'
            saved = canonical.read_bytes()
            canonical.unlink()
            for direct, flag in [(False, None), (False, '--dry-run'), (True, None), (True, '--check')]:
                with self.subTest(skill=name, direct=direct, flag=flag):
                    before = self.snapshot()
                    result = self.generate(*([flag] if flag else []), direct=direct)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Missing canonical skill entry:', result.stderr)
                    self.assertEqual(self.snapshot(), before)
            canonical.write_bytes(saved)

    def test_help_and_invalid_arguments_do_not_generate_files(self):
        """Argument handling cannot silently rewrite a checkout."""
        before = self.snapshot()
        help_result = self.generate('--help')
        self.assertEqual(help_result.returncode, 0)
        self.assertIn('make sync', help_result.stdout)
        self.assertNotEqual(self.generate('--unknown').returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_missing_fixture_builder_does_not_fall_back_to_real_checkout(self):
        """A fixture override is authoritative even when incomplete."""
        (self.root / 'scripts/build-codex-skills.sh').unlink()
        before = self.snapshot()
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Missing skill builder:', result.stderr)
        self.assertEqual(self.snapshot(), before)


unittest.main(verbosity=2)
PY
then
    test_pass
else
    test_fail "skill source ownership checks failed"
fi

test_summary
)
group_status=$?
set -e
record_group skill-sources "$group_status"

(( group_failures == 0 ))
