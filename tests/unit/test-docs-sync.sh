#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Docs sync
c9_begin_group docs-sync
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group docs-sync || exit 1
set +uo pipefail
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Docs Sync"

set +o pipefail  # restore: original did not use pipefail

cd "$PROJECT_ROOT"

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

warn() { echo "$1"; }

info() { echo "$1"; }

# Extract version from plugin.json
get_plugin_version() {
  if [ ! -f ".claude-plugin/plugin.json" ]; then
    echo "ERROR: plugin.json not found"
    exit 1
  fi

  # Extract version using grep and sed (portable, no jq needed)
  # Use head -n 1 to get only the first version (main plugin version, not dependencies)
  grep '"version"' .claude-plugin/plugin.json | head -n 1 | sed 's/.*"version": *"\([^"]*\)".*/\1/'
}

# Check if version appears in README badges
check_readme_version() {
  local version="$1"

  if [ ! -f "README.md" ]; then
    fail "README.md not found"
    return 1
  fi

  if grep -q "Version-${version}" README.md; then
    pass "README.md badge shows version ${version}"
  else
    fail "README.md badge does not show version ${version}"
  fi
}

# Check if README body text matches actual command/skill/persona counts
check_readme_counts() {
  local actual_commands actual_skills actual_personas
  actual_commands=$(python3 -c 'import json; print(len(json.load(open(".claude-plugin/plugin.json")).get("commands", [])))')
  actual_skills=$(python3 -c 'import json; print(len(json.load(open(".claude-plugin/plugin.json")).get("skills", [])))')
  actual_personas=$(find agents/personas -name "*.md" -type f 2>/dev/null | wc -l | tr -d ' ')

  if grep -q "${actual_commands} commands" README.md; then
    pass "README body shows correct command count ($actual_commands)"
  else
    fail "README body has wrong command count (expected $actual_commands)"
  fi

  if grep -q "${actual_skills} skills" README.md; then
    pass "README body shows correct skill count ($actual_skills)"
  else
    fail "README body has wrong skill count (expected $actual_skills)"
  fi

  if grep -q "${actual_personas}.*personas\|${actual_personas} specialized" README.md; then
    pass "README body shows correct persona count ($actual_personas)"
  else
    fail "README body has wrong persona count (expected $actual_personas)"
  fi
}

# Check if version appears in CHANGELOG
check_changelog_version() {
  local version="$1"

  if [ ! -f "CHANGELOG.md" ]; then
    fail "CHANGELOG.md not found"
    return 1
  fi

  if grep -q "## \[${version}\]" CHANGELOG.md || grep -q "## ${version}" CHANGELOG.md; then
    pass "CHANGELOG.md has entry for version ${version}"
  else
    fail "CHANGELOG.md missing entry for version ${version}"
  fi
}

# Check README structure
check_readme_structure() {
  local readme="README.md"

  info "\nValidating README.md structure..."

  # Check required sections exist
  local required_sections=(
    "# Claude Octopus"
    "## Quickstart"
    "## [0-9]+ Commands That Matter Most"
    "## How It Works"
    "## Documentation"
    "## Attribution"
    "## Contributing"
    "## License"
  )

  for section in "${required_sections[@]}"; do
    # Allow emoji prefixes in section headers (e.g., "# 🐙 Claude Octopus")
    local section_text="${section#\#* }"
    if grep -Eq "^${section}" "$readme" || grep -qE "^#+ .*${section_text}" "$readme"; then
      pass "README has section: $section"
    else
      fail "README missing section: $section"
    fi
  done

  # Check if README mentions visual indicators (v7.4 feature)
  if grep -q "Visual Indicators" "$readme" || grep -q "visual indicators" "$readme"; then
    pass "README documents visual indicators (v7.4 feature)"
  else
    warn "README missing visual indicators documentation"
  fi

  # Check if README mentions natural language workflows (v7.4 feature)
  if grep -q "Natural Language" "$readme" || grep -q "natural language" "$readme"; then
    pass "README documents natural language workflows (v7.4 feature)"
  else
    warn "README missing natural language documentation"
  fi

  # Check README length (should be under 600 lines for plugin-first approach)
  local line_count
  line_count=$(wc -l < "$readme" | tr -d ' ')
  if [ "$line_count" -le 600 ]; then
    pass "README.md is concise ($line_count lines, target ≤600)"
  else
    warn "README.md is long ($line_count lines, target ≤600)"
  fi
}

# Check documentation files exist
check_docs_files() {
  info "\nValidating documentation files..."

  local required_docs=(
    "docs/README.md"
    "docs/COMMAND-REFERENCE.md"
    "docs/ARCHITECTURE.md"
  )

  for doc in "${required_docs[@]}"; do
    if [ -f "$doc" ]; then
      pass "Documentation file exists: $doc"
    else
      fail "Missing documentation file: $doc"
    fi
  done
}

# Check all skill directories are registered in plugin.json (v9.38+)
# Skills migrated from .claude/skills/*.md to skills/*/ directories
check_skills_registered() {
  info "\nValidating skill registration..."

  local plugin_json=".claude-plugin/plugin.json"
  local skills_dir="skills"

  if [ ! -f "$plugin_json" ]; then
    fail "plugin.json not found"
    return 1
  fi

  if [ ! -d "$skills_dir" ]; then
    fail "Skills directory not found: $skills_dir"
    return 1
  fi

  # v9.38+: Skills are directories under skills/ containing SKILL.md
  # plugin.json references them as ./skills/<name>
  for skill_subdir in "$skills_dir"/*/; do
    local skill_name
    skill_name=$(basename "$skill_subdir")
    local skill_path="./skills/${skill_name}"

    if [ ! -f "${skill_subdir}SKILL.md" ]; then
      continue  # Skip dirs without SKILL.md (e.g. blocks/)
    fi

    if grep -q "\"${skill_path}\"" "$plugin_json"; then
      pass "Skill registered: ${skill_name}"
    else
      fail "Skill NOT registered in plugin.json: ${skill_name}"
    fi
  done
}

# Check workflow skills exist (v7.5+: renamed to flow-*)
check_workflow_skills() {
  info "\nValidating workflow skills (v7.5+: flow-* naming)..."

  # v7.9+: Double Diamond workflow phases
  local workflow_skills=(
    "flow-discover"
    "flow-define"
    "flow-develop"
    "flow-deliver"
  )

  for skill_name in "${workflow_skills[@]}"; do
    if [ -f ".claude/skills/${skill_name}/SKILL.md" ]; then
      pass "Workflow skill exists: ${skill_name}"
    else
      fail "Missing workflow skill: ${skill_name}"
    fi
  done
}

# Check hooks configuration
check_hooks_config() {
  info "\nValidating hooks configuration..."

  local hooks_json="hooks/claude-hooks.json"

  if [ ! -f "$hooks_json" ]; then
    fail "hooks.json not found"
    return 1
  fi

  # Documented hook schema: string matchers only; command-level regex filtering
  # lives inside the hook scripts, so assert the scripts are wired, and the
  # standard top-level "hooks" wrapper is present (issue #611).
  if python3 -c "
import json,sys
d=json.load(open('$hooks_json'))
sys.exit(0 if isinstance(d.get('hooks'), dict) and d['hooks'] else 1)
" 2>/dev/null; then
    pass "hooks.json has standard top-level hooks wrapper"
  else
    fail "hooks.json missing standard top-level hooks wrapper"
  fi

  if grep -q "workflow-indicator.sh\|orchestrate-guard.sh\|auto-router-inject.sh\|session-start-dispatch.sh" "$hooks_json"; then
    pass "hooks.json has orchestrate.sh workflow hooks"
  else
    fail "hooks.json missing orchestrate.sh workflow hooks"
  fi

  if grep -q "guard.sh" "$hooks_json"; then
    pass "hooks.json has consolidated PreToolUse safety guard hook"
  else
    fail "hooks.json missing consolidated PreToolUse safety guard hook"
  fi

  if python3 -c "
import json,sys
d=json.load(open('$hooks_json'))
ms=[b.get('matcher') for bs in d['hooks'].values() for b in bs if 'matcher' in b]
sys.exit(0 if all(isinstance(m,str) for m in ms) else 1)
" 2>/dev/null; then
    pass "hooks.json matchers are documented string form"
  else
    fail "hooks.json contains non-string matchers"
  fi

  # Claude Code reads only "matcher" and "hooks" in a matcher group. It ignores
  # any other key there and reports it at startup ("hooks.json: unknown keys ...
  # ignored"), so a group-level "if" never gates anything. Claude Code evaluates
  # "if" only on handlers (permission rule syntax) and Codex ignores it at both
  # levels, so conditions that must hold on every host belong in the hook script.
  # "hooks" is required; "matcher" stays optional because the docs let a group
  # omit it to match every occurrence of the event.
  local group_problems
  if group_problems="$(python3 -c "
import json
d=json.load(open('$hooks_json'))
problems=[]
for event, groups in d['hooks'].items():
    for i, group in enumerate(groups):
        where='hooks.%s[%d]' % (event, i)
        if not isinstance(group, dict) or not isinstance(group.get('hooks'), list):
            problems.append(where + ':missing-hooks-list')
            continue
        problems.extend('%s.%s' % (where, key)
                        for key in group if key not in ('matcher', 'hooks'))
print(' '.join(problems))
" 2>/dev/null)"; then
    if [ -z "$group_problems" ]; then
      pass "hooks.json matcher groups declare only matcher and hooks"
    else
      fail "hooks.json matcher groups declare only matcher and hooks" \
        "malformed or ignored matcher-group entries: ${group_problems}"
    fi
  else
    fail "hooks.json matcher groups could not be inspected"
  fi
}

# Check debate skill (v7.5+: renamed to skill-debate.md)
check_debate_skill() {
  info "\nValidating debate skill (v7.5+: skill-debate naming)..."

  # v7.5+: Primary skill is skill-debate.md, debate.md is a shortcut alias
  local debate_skill=".claude/skills/skill-debate/SKILL.md"

  # Check primary skill exists
  if [ ! -f "$debate_skill" ]; then
    fail "skill-debate/SKILL.md not found"
    return 1
  fi

  # Check if SKILL.md has YAML frontmatter
  if head -n 1 "$debate_skill" | grep -q "^---$"; then
    pass "skill-debate/SKILL.md has YAML frontmatter"
  else
    fail "skill-debate/SKILL.md missing YAML frontmatter (required for Claude Code)"
  fi

  # Check if skill-debate is registered in plugin.json (directory format)
  if grep -q "skill-debate" ".claude-plugin/plugin.json"; then
    pass "skill-debate registered in plugin.json"
  else
    fail "skill-debate NOT registered in plugin.json"
  fi

  # Shortcut alias no longer needed in directory format
}

# Check marketplace.json version sync
check_marketplace_version() {
  info "\nValidating marketplace.json version sync..."

  local marketplace_json=".claude-plugin/marketplace.json"
  local plugin_json=".claude-plugin/plugin.json"

  if [ ! -f "$marketplace_json" ]; then
    fail "marketplace.json not found"
    return 1
  fi

  if [ ! -f "$plugin_json" ]; then
    fail "plugin.json not found"
    return 1
  fi

  # Extract version from plugin.json
  local plugin_version
  plugin_version=$(grep '"version"' "$plugin_json" | head -n 1 | sed 's/.*"version": *"\([^"]*\)".*/\1/')

  if ! command -v jq >/dev/null 2>&1; then
    fail "jq is required to parse marketplace.json"
    return 1
  fi

  # Extract the octo plugin version, not marketplace metadata or sibling plugins.
  local marketplace_version
  if ! marketplace_version=$(jq -r '.plugins[] | select(.name == "octo") | .version // empty' "$marketplace_json"); then
    fail "Unable to parse octo version from marketplace.json"
    return 1
  fi

  # Check if versions match
  if [ "$plugin_version" = "$marketplace_version" ]; then
    pass "marketplace.json version matches plugin.json ($plugin_version)"
  else
    fail "marketplace.json version ($marketplace_version) does not match plugin.json ($plugin_version)"
  fi

  # Check if version appears at START of description
  if grep -q "\"description\": \"v${plugin_version}" "$marketplace_json"; then
    pass "marketplace.json description starts with version (v${plugin_version})"
  else
    fail "marketplace.json description should start with 'v${plugin_version} - ...'"
  fi
}

# Check release validation parses the octo marketplace entry explicitly
check_release_validator_marketplace_parser() {
  info "\nValidating release marketplace parser..."

  local release_validator="scripts/validate-release.sh"

  if [ ! -f "$release_validator" ]; then
    fail "validate-release.sh not found"
    return 1
  fi

  if grep -Fq '.plugins[] | select(.name == "octo") | .version' "$release_validator"; then
    pass "validate-release.sh selects octo marketplace version explicitly"
  else
    fail "validate-release.sh should select octo marketplace version explicitly"
  fi

  if grep -Fq 'grep -v "1.0.0"' "$release_validator"; then
    fail "validate-release.sh should not filter marketplace versions with grep -v 1.0.0"
  else
    pass "validate-release.sh does not use marketplace version heuristic filter"
  fi
}

# Check command YAML frontmatter (v7.5.5+)
check_command_frontmatter() {
  info "\nValidating command YAML frontmatter..."

  local commands_dir="commands"

  if [ ! -d "$commands_dir" ]; then
    fail "Commands directory not found: $commands_dir"
    return 1
  fi

  # Check each command file
  for cmd_file in "$commands_dir"/*.md; do
    if [ ! -f "$cmd_file" ]; then
      continue
    fi

    local filename
    filename=$(basename "$cmd_file")

    # Check if file has YAML frontmatter
    if ! head -1 "$cmd_file" | grep -q "^---$"; then
      fail "$filename: Missing YAML frontmatter"
      continue
    fi

    # Check if it uses 'command:' field (correct)
    if grep -q "^command:" "$cmd_file"; then
      pass "$filename uses 'command:' field"
    else
      # Check if it incorrectly uses 'name:' field
      if grep -q "^name:" "$cmd_file"; then
        fail "$filename uses 'name:' instead of 'command:' (run: ./scripts/fix-command-frontmatter.sh)"
      else
        fail "$filename: No 'command:' field found"
      fi
    fi
  done
}

# Main test execution
echo "================================================================"
echo "  Documentation Sync Validation Test Suite"
echo "================================================================"
echo

# Get version from plugin.json
VERSION=$(get_plugin_version)
info "Current version from plugin.json: $VERSION"
echo

# Run test suites
check_readme_version "$VERSION"
check_readme_counts
check_changelog_version "$VERSION"
check_readme_structure
check_docs_files
check_skills_registered
check_workflow_skills
check_hooks_config
check_debate_skill
check_marketplace_version
check_release_validator_marketplace_parser
check_command_frontmatter

# Summary
echo
echo "================================================================"
echo "  Test Results Summary"
echo "================================================================"
echo
test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group docs-sync "$group_pid"
set -e

# Doc sync
c9_begin_group doc-sync
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group doc-sync || exit 1
set +uo pipefail
# Tests for skill-doc-sync: post-ship documentation synchronization
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "skill-doc-sync: post-ship documentation synchronization"

SKILL_FILE="$(resolve_claude_skill_path "skill-doc-sync")"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── File existence ───────────────────────────────────────────────────────────

if [[ -f "$SKILL_FILE" ]]; then
  pass "skill-doc-sync.md exists"
else
  fail "skill-doc-sync.md exists" "file not found at $SKILL_FILE"
  echo "Cannot continue without skill file."
  exit 1
fi

CONTENT=$(<"$SKILL_FILE")

# ── Frontmatter structure ────────────────────────────────────────────────────

FRONTMATTER=$(awk '/^---$/{if(++count==2) exit} count==1' "$SKILL_FILE")

# name field
if grep -q "^name: skill-doc-sync" <<< "$FRONTMATTER"; then
  pass "frontmatter: has name field (skill-doc-sync)"
else
  fail "frontmatter: has name field" "missing or wrong name"
fi

# aliases field
if grep -q "^aliases:" <<< "$FRONTMATTER"; then
  pass "frontmatter: has aliases field"
else
  fail "frontmatter: has aliases field" "missing aliases"
fi

# Check specific aliases
for alias in "doc-sync" "sync-docs" "document-release"; do
  if grep -q "$alias" <<< "$FRONTMATTER"; then
    pass "frontmatter: alias '$alias' present"
  else
    fail "frontmatter: alias '$alias' present" "missing alias: $alias"
  fi
done

# description field
if grep -q "^description:" <<< "$FRONTMATTER"; then
  pass "frontmatter: has description field"
else
  fail "frontmatter: has description field" "missing description"
fi

# trigger patterns in description (Use when: ...)
for trigger in "sync docs" "update doc" "document changes" "release notes"; do
  if grep -qi "$trigger" <<< "$FRONTMATTER"; then
    pass "frontmatter: trigger pattern '$trigger' present"
  else
    fail "frontmatter: trigger pattern '$trigger' present" "missing trigger: $trigger"
  fi
done

# ── Description constraints ──────────────────────────────────────────────────

DESC_LINE=$(echo "$FRONTMATTER" | grep "^description:" | sed 's/^description: *//')
DESC_LEN=${#DESC_LINE}

if [[ "$DESC_LEN" -le 120 ]]; then
  pass "description length <= 120 chars ($DESC_LEN chars)"
else
  fail "description length <= 120 chars" "got $DESC_LEN chars"
fi

# Banned words check
BANNED_WORDS=("independent" "compound" "team of teams" "claude instances")
for word in "${BANNED_WORDS[@]}"; do
  if grep -qi "$word" <<< "$DESC_LINE"; then
    fail "description: no banned word '$word'" "found banned word in description"
  else
    pass "description: no banned word '$word'"
  fi
done

# ── All 9 steps present ─────────────────────────────────────────────────────

STEP_LABELS=(
  "Step 1.*Discover"
  "Step 2.*Cross-[Rr]eference"
  "Step 3.*Auto-[Uu]pdate"
  "Step 4.*Risky"
  "Step 5.*CHANGELOG"
  "Step 6.*Cross-[Dd]oc"
  "Step 7.*Discoverability"
  "Step 8.*TODO"
  "Step 9.*Commit"
)

for i in "${!STEP_LABELS[@]}"; do
  step_num=$((i + 1))
  pattern="${STEP_LABELS[$i]}"
  if grep -qE "$pattern" <<< "$CONTENT"; then
    pass "step $step_num present (${pattern})"
  else
    fail "step $step_num present" "missing pattern: $pattern"
  fi
done

# ── Key patterns ─────────────────────────────────────────────────────────────

# git diff reference
if grep -q "git diff" <<< "$CONTENT"; then
  pass "references git diff"
else
  fail "references git diff" "no git diff found in content"
fi

# sell test
if grep -qi "sell test" <<< "$CONTENT"; then
  pass "references sell test"
else
  fail "references sell test" "no sell test reference found"
fi

# cross-doc consistency
if grep -qi "cross-doc consistency" <<< "$CONTENT"; then
  pass "references cross-doc consistency"
else
  fail "references cross-doc consistency" "not found"
fi

# discoverability check
if grep -qi "discoverability" <<< "$CONTENT"; then
  pass "references discoverability"
else
  fail "references discoverability" "not found"
fi

# CHANGELOG append-only
if grep -qi "append only" <<< "$CONTENT"; then
  pass "CHANGELOG append-only rule documented"
else
  fail "CHANGELOG append-only rule documented" "not found"
fi

# Never clobber CHANGELOG
if grep -Eqi "never.*clobber|never.*delete.*existing.*entries" <<< "$CONTENT"; then
  pass "never clobber CHANGELOG rule documented"
else
  fail "never clobber CHANGELOG rule documented" "not found"
fi

# ── Caps documented ──────────────────────────────────────────────────────────

# 30 file cap
if grep -q "30" <<< "$CONTENT"; then
  pass "30-file cap documented"
else
  fail "30-file cap documented" "no mention of 30-file limit"
fi

# User confirmation for risky changes
if grep -qi "user.*confirm\|ask.*user\|require.*confirmation\|user.*approval" <<< "$CONTENT"; then
  pass "user confirmation for risky changes documented"
else
  fail "user confirmation for risky changes documented" "not found"
fi

# ── No attribution / no source repo references ──────────────────────────────

if grep -qi "gstack" <<< "$CONTENT"; then
  fail "no gstack reference" "found 'gstack' in content"
else
  pass "no gstack reference"
fi

if grep -qi "source repo" <<< "$CONTENT"; then
  fail "no source repo reference" "found 'source repo' in content"
else
  pass "no source repo reference"
fi

# Check no Attribution section
if grep -qi "^## Attribution" <<< "$CONTENT"; then
  fail "no Attribution section" "found Attribution heading"
else
  pass "no Attribution section"
fi

# ── Integration notes ────────────────────────────────────────────────────────

if grep -qi "flow-deliver" <<< "$CONTENT"; then
  pass "references flow-deliver integration"
else
  fail "references flow-deliver integration" "not found"
fi

# ── flow-deliver actually wires doc-sync ───────────────────────────────────

DELIVER_SKILL="$PROJECT_ROOT/skills/flow-deliver/SKILL.md"
if [[ -f "$DELIVER_SKILL" ]]; then
  if grep -qi 'doc.sync\|doc-sync\|sync docs' "$DELIVER_SKILL" 2>/dev/null; then
    pass "flow-deliver references doc-sync step"
  else
    fail "flow-deliver references doc-sync step" "no doc-sync reference in flow-deliver"
  fi
else
  fail "flow-deliver references doc-sync step" "flow-deliver SKILL.md not found"
fi

test_case "Doc Sync lists up to 30 regular Markdown files without losing filenames"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCOVERY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
trees = ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
for tree in trees:
    skill = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
    recipe = re.search(r'```bash\n(.*?)\n```', skill.split('## Step 1:', 1)[1], re.S)[1]
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        project = Path(directory)

        def discover():
            return subprocess.run(['bash', '-euo', 'pipefail', '-c', recipe],
                                  cwd=project, capture_output=True, text=True, timeout=10)

        def listing(result, count, capped=False):
            assert result.returncode == 0, (tree, result.stderr)
            summary, *entries = result.stdout.splitlines()
            assert summary == f'Found {count} doc files to scan (cap: 30)', (tree, summary)
            if capped:
                assert entries.pop(0).startswith('WARNING: Doc file cap reached'), tree
            assert len(entries) == count, (tree, entries)
            return [json.loads(entry) for entry in entries]

        assert listing(discover(), 0) == []
        paths = {'./ordinary.md', './docs/example space.md', './docs/line\nbreak.md'}
        for path in paths:
            target = project / path
            target.parent.mkdir(exist_ok=True)
            target.touch()
        for path in ('vendor/skipped.md', 'node_modules/skipped.md', '.git/skipped.md',
                     '.claude/skipped.md', 'docs/deeper/skipped.md'):
            target = project / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.touch()
        (project / 'directory.md').mkdir()
        (project / 'link.md').symlink_to('ordinary.md')
        assert set(listing(discover(), 3)) == paths, tree

        for index in range(27):
            (project / f'{index:04d}.md').touch()
        listing(discover(), 30)
        for index in range(27, 600):
            (project / f'{index:04d}-{"x" * 80}.md').touch()
        a = listing(discover(), 30, capped=True)
        assert a == listing(discover(), 30, capped=True) and len(set(a)) == 30, tree

        if os.geteuid() != 0:
            # This directory sorts before the first match and must be readable.
            unreadable = project / '!unreadable'
            unreadable.mkdir()
            unreadable.chmod(0)
            try:
                failed = discover()
                assert failed.returncode != 0 and not failed.stdout, (tree, failed)
            finally:
                unreadable.chmod(0o700)
PY_DISCOVERY
then
  test_pass
else
  test_fail "Doc Sync discovery returned an incorrect, incomplete, or unusable file list"
fi

test_case "Doc Sync compares committed changes on default and feature branches"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DIFF'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
env['CLAUDE_PLUGIN_ROOT'] = str(root)
env['OCTO_ROOT'] = str(root)
for tree in ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    skill = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
    recipe = re.search(r'```bash\n(.*?)\n```', skill.split('## Step 2:', 1)[1], re.S)[1]
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        project = Path(directory)

        def git(*args):
            subprocess.run(['git', *args], cwd=project, env=env, capture_output=True, check=True)

        def compare(**overrides):
            return subprocess.run(['bash', '-c', recipe + '\nprintf "ready to edit\\n%s\\n" "$DIFF_FULL"'],
                                  cwd=project, env=dict(env, **overrides), capture_output=True, text=True, timeout=10)

        git('init', '-q', '-b', 'main')
        for name in ('staged.txt', 'unstaged.txt'):
            (project / name).write_text('base\n')
            git('add', name)
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Base commit')
        missing_parent = compare()
        git('update-ref', 'refs/remotes/origin/main', 'HEAD')
        (project / 'upstream-only.txt').write_text('already on the default branch\n')
        git('add', 'upstream-only.txt')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Upstream change')
        git('update-ref', 'refs/remotes/origin/trunk', 'HEAD')
        git('switch', '-qc', 'trunk')
        git('-c', 'tag.gpgSign=false', 'tag', 'trunk')
        git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
        on_trunk = compare()
        git('symbolic-ref', '--delete', 'refs/remotes/origin/HEAD')
        git('switch', '-q', 'main')
        (project / 'feature.txt').write_text('committed change\n')
        git('add', 'feature.txt')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Feature change')
        (project / 'feature.txt').write_text('unstaged replacement\n')
        (project / 'staged.txt').write_text('staged local edit\n')
        git('add', 'staged.txt')
        (project / 'unstaged.txt').write_text('unstaged local edit\n')
        git('-c', 'tag.gpgSign=false', 'tag', 'main')
        on_main = compare()
        git('switch', '-qc', 'feature')
        git('branch', '-f', 'main', 'refs/remotes/origin/main')
        git('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/trunk')
        advertised_base = compare()
        git('symbolic-ref', '--delete', 'refs/remotes/origin/HEAD')
        git('update-ref', 'refs/remotes/origin/main', 'refs/remotes/origin/trunk')
        fetched_base = compare()
        git('update-ref', '-d', 'refs/remotes/origin/main')
        git('branch', '-f', 'main', 'refs/remotes/origin/trunk')
        local_base = compare()
        git('branch', '-D', 'main')
        missing_base = compare()

        assert on_trunk.returncode == 0 and '+already on the default branch' in on_trunk.stdout, (tree, on_trunk)
        for result in (on_main, advertised_base, fetched_base, local_base):
            assert result.returncode == 0 and 'feature.txt' in result.stdout, (tree, result)
            assert '+committed change' in result.stdout, (tree, result)
            for marker in ('staged.txt', 'unstaged.txt', 'unstaged replacement', 'upstream-only.txt'):
                assert marker not in result.stdout, (tree, marker, result)
        for result in (missing_parent, missing_base):
            assert result.returncode != 0 and 'ready to edit' not in result.stdout, (tree, result)

    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        project = Path(directory)
        remote = str(project / 'remote.git')
        git('init', '--bare', '-qb', 'master', remote)
        git('clone', '-q', remote, 'source')
        git('-C', 'source', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Original default', '--allow-empty')
        git('-C', 'source', 'push', '-q', 'origin', 'master')
        git('clone', '-q', remote, 'checkout')
        git('-C', 'source', 'switch', '-qc', 'main')
        (project / 'source/upstream-only.txt').write_text('already on the new default branch\n')
        git('-C', 'source', 'add', 'upstream-only.txt')
        git('-C', 'source', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'New default change')
        git('-C', 'source', 'push', '-q', 'origin', 'main')
        git('--git-dir', remote, 'symbolic-ref', 'HEAD', 'refs/heads/main')

        project /= 'checkout'
        git('config', 'remote.origin.followRemoteHEAD', 'never')
        unfetched_default = compare()
        assert unfetched_default.returncode != 0 and 'ready to edit' not in unfetched_default.stdout, (
            tree, unfetched_default,
        )
        assert 'advertised default branch locally' in unfetched_default.stderr, (tree, unfetched_default)
        git('fetch', '-q', 'origin')
        git('switch', '-qc', 'feature', 'refs/remotes/origin/main')
        (project / 'feature.txt').write_text('feature branch change\n')
        git('add', 'feature.txt')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Feature after changing the default branch')
        cached_head = subprocess.check_output(
            ['git', 'symbolic-ref', 'refs/remotes/origin/HEAD'], cwd=project, env=env,
        )
        assert cached_head == b'refs/remotes/origin/master\n', (tree, cached_head)
        renamed_default = compare()
        assert renamed_default.returncode == 0 and 'feature.txt' in renamed_default.stdout, (tree, renamed_default)
        assert 'upstream-only.txt' not in renamed_default.stdout, (tree, renamed_default)
        assert subprocess.check_output(
            ['git', 'symbolic-ref', 'refs/remotes/origin/HEAD'], cwd=project, env=env,
        ) == cached_head, tree
        ssh = project / 'fixture-ssh'
        ssh_log = project / 'ssh-environment'
        ssh.write_text('#!/bin/sh\nprintf "%s\\n" "$SSH_ASKPASS_REQUIRE" "$SSH_ASKPASS" > "$FIXTURE_SSH_LOG"\n'
                       'exec git upload-pack "$FIXTURE_REMOTE"\n')
        ssh.chmod(0o700)
        git('remote', 'set-url', 'origin', 'fixture@octopus.invalid:remote.git')
        ssh_default = compare(GIT_SSH=str(ssh), GIT_SSH_VARIANT='ssh', SSH_ASKPASS_REQUIRE='never',
                              FIXTURE_SSH_LOG=str(ssh_log), FIXTURE_REMOTE=remote)
        assert ssh_default.returncode == 0 and 'upstream-only.txt' not in ssh_default.stdout, (tree, ssh_default)
        assert ssh_log.read_text().splitlines() == ['force', 'false'], (tree, ssh_log.read_text())
        git('remote', 'set-url', 'origin', str(project / 'missing-remote.git'))
        offline = compare()
        assert offline.returncode == 0 and 'feature.txt' in offline.stdout, (tree, offline)
        assert 'upstream-only.txt' in offline.stdout, (tree, offline)
        git('symbolic-ref', '--delete', 'refs/remotes/origin/HEAD')
        offline_without_cache = compare()
        assert offline_without_cache.returncode == 0, (tree, offline_without_cache)
        assert 'upstream-only.txt' not in offline_without_cache.stdout, (tree, offline_without_cache)

        git('remote', 'set-url', 'origin', remote)
        git('-C', '../source', 'switch', '--orphan', 'unrelated')
        git('-C', '../source', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Unrelated history', '--allow-empty')
        git('-C', '../source', 'push', '-q', 'origin', 'unrelated')
        git('--git-dir', remote, 'symbolic-ref', 'HEAD', 'refs/heads/unrelated')
        git('fetch', '-q', 'origin')
        unrelated = compare()
        assert unrelated.returncode != 0 and not unrelated.stdout, (tree, unrelated)
        assert 'comparison base' in unrelated.stderr and 'refs/remotes/origin/unrelated' in unrelated.stderr, (
            tree, unrelated,
        )
        assert "could not verify origin's default branch" in offline.stderr, (tree, offline)
        assert 'refs/remotes/origin/master' in offline.stderr, (tree, offline)
        assert 'refs/remotes/origin/main' in offline_without_cache.stderr, (tree, offline_without_cache)
PY_DIFF
then
  test_pass
else
  test_fail "Doc Sync used local edits, missed the fetched base, or continued without a comparison"
fi

test_case "shipped doc-sync commit recipes preserve unrelated work"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PYTHON'
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import unittest

root = Path(sys.argv[1])
trees = ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')


class DocSyncCommit(unittest.TestCase):
    def test_recipes(self):
        for tree in trees:
            text = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
            step = text.split('## Step 9: Commit Doc Changes', 1)[1]
            recipe = re.search(r'```bash\n(.*?)\n```', step, re.S)[1]
            comparison = re.search(r'```bash\n(.*?)\n```', text.split('## Step 2:', 1)[1], re.S)[1]
            for scenario in ('updated', 'new', 'removed', 'staged removal', 'staged rename',
                             'missing', 'no edits', 'rejected', 'switched branch', 'advanced head',
                             'missing comparison', 'different checkout with trailing newline',
                             'same checkout with trailing newline'):
                with self.subTest(tree=tree, scenario=scenario):
                    self.check_recipe(comparison, recipe, scenario)

    def check_recipe(self, comparison, recipe, scenario):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            repo = Path(directory) / ('checkout\n' if scenario == 'same checkout with trailing newline' else 'checkout')
            repo.mkdir()
            env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            env.update(
                GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
            )

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=repo, env=env, text=True).strip()

            git('init', '-q', '-b', 'main')
            filename = 'docs/guide [1].md'
            draft = repo / 'docs/guide 1.md'
            staged = repo / 'work.txt'
            target = repo / filename
            draft.parent.mkdir()
            for path in (draft, staged):
                path.write_text('baseline\n')
            if scenario not in ('new', 'missing'):
                target.write_text('baseline\n')
            git('add', '.')
            git('commit', '-qm', 'base')
            git('commit', '-qm', 'comparison target', '--allow-empty')
            compared = subprocess.run(['bash', '-uc', comparison], cwd=repo, env=env,
                                      capture_output=True, text=True, timeout=10)
            self.assertEqual(compared.returncode, 0, compared.stderr)
            if scenario == 'different checkout with trailing newline':
                clone = repo.with_name(repo.name + '\n')
                git('clone', '-q', '--', str(repo), str(clone))
                repo = clone
                target = repo / filename
                draft = repo / 'docs/guide 1.md'
                staged = repo / 'work.txt'
            if scenario == 'switched branch':
                git('switch', '-qc', 'unrelated')
            elif scenario == 'advanced head':
                git('commit', '-qm', 'another change', '--allow-empty')
            before = git('rev-parse', 'HEAD')
            staged.write_text('user staged change\n')
            git('add', '--', staged.name)
            staged.write_text('user unstaged change\n')
            draft.write_text('unrelated doc changes\n')
            recorded_paths = [filename]
            renamed = 'docs/renamed guide.md'
            if scenario == 'removed':
                target.unlink()
            elif scenario == 'staged removal':
                git('--literal-pathspecs', 'rm', '--', filename)
            elif scenario == 'staged rename':
                git('mv', '--', filename, renamed)
                recorded_paths.append(renamed)
            elif scenario not in ('no edits', 'missing'):
                target.write_text('doc-sync change\n')
            if scenario != 'no edits':
                quoted_paths = ' '.join(map(shlex.quote, recorded_paths))
                recipe = recipe.replace('set --\n', f'set -- {quoted_paths}\n', 1)
            if scenario == 'rejected':
                hook = repo / '.git/hooks/pre-commit'
                hook.write_text('#!/bin/sh\nexit 1\n')
                hook.chmod(0o755)

            context = '\n'.join(line for line in compared.stdout.splitlines() if line.startswith('DOC_SYNC_'))
            if scenario == 'missing comparison':
                context = ''
            result = subprocess.run(
                ['bash', '-uc', context + '\n' + recipe + '\nprintf continued > reached-state'],
                cwd=repo, env=env, capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(git('show', ':work.txt'), 'user staged change')
            self.assertEqual(staged.read_text(), 'user unstaged change\n')
            self.assertEqual(draft.read_text(), 'unrelated doc changes\n')
            if scenario in ('switched branch', 'advanced head', 'missing comparison',
                            'different checkout with trailing newline'):
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
                self.assertEqual(git('diff', '--cached', '--name-only'), 'work.txt')
                self.assertFalse((repo / 'reached-state').exists())
                self.assertEqual(target.read_text(), 'doc-sync change\n')
            elif scenario == 'rejected':
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
                self.assertFalse((repo / 'reached-state').exists())
                self.assertEqual(target.read_text(), 'doc-sync change\n')
            elif scenario == 'no edits':
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
            elif scenario == 'missing':
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
                self.assertFalse((repo / 'reached-state').exists())
            elif scenario in ('removed', 'staged removal', 'staged rename'):
                self.assertEqual(result.returncode, 0, result.stderr)
                changes = git('diff-tree', '--no-commit-id', '--name-status', '--no-renames', '-r', 'HEAD')
                expected = {f'D\t{filename}'}
                if scenario == 'staged rename':
                    expected.add(f'A\t{renamed}')
                self.assertEqual(set(changes.splitlines()), expected)
                self.assertEqual(git('diff', '--cached', '--name-only'), 'work.txt')
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(git('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD'), filename)
                self.assertEqual(git('show', f'HEAD:{filename}'), 'doc-sync change')
                self.assertEqual(git('diff', '--cached', '--name-only'), 'work.txt')


unittest.main(argv=['doc-sync-commit'])
PYTHON
then
  test_pass
else
  test_fail "doc-sync included unrelated changes or mishandled its commit outcome"
fi

test_case "shipped doc-sync recipes update the PR body without replacing unrelated text"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PYTHON'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

root = Path(sys.argv[1])
trees = ('.claude/skills', 'skills', 'codex-skills')
start = '<!-- octopus-doc-sync:start -->'
end = '<!-- octopus-doc-sync:end -->'


class DocSyncPullRequest(unittest.TestCase):
    def test_recipes(self):
        for tree in trees:
            text = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
            step = text.split('## Step 9: Commit Doc Changes', 1)[1].split('## Integration', 1)[0]
            recipe = re.findall(r'```bash\n(.*?)\n```', step, re.S)[1]
            for scenario in ('append', 'replace', 'unchanged', 'invalid markers', 'closed',
                             'changed body', 'changed after no-op', 'edit failed',
                             'credential blocked', 'missing helper'):
                with self.subTest(tree=tree, scenario=scenario):
                    self.check_recipe(recipe, scenario)

    def check_recipe(self, recipe, scenario):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            fixture = Path(directory)
            fake_gh = fixture / 'gh'
            fake_gh.write_text("""#!/usr/bin/env python3
import os
from pathlib import Path
import sys

root = Path(os.environ['TEST_DOC_SYNC_FIXTURE'])
if sys.argv[1:3] == ['pr', 'view']:
    current = root / 'current.json'
    response = root / 'pr.json'
    if sys.argv[3].startswith('https://') and current.exists():
        response = current
    print(response.read_text())
elif sys.argv[1:3] == ['pr', 'edit']:
    if sys.argv[3].startswith('https://'):
        assert sys.argv[4] == '--body-file' and len(sys.argv) == 6
    else:
        assert sys.argv[3:7] == ['2', '--repo', 'example/project', '--body-file']
        assert len(sys.argv) == 8 and os.environ['GH_HOST'] == 'github.example.test'
    if (root / 'reject-edit').exists():
        sys.exit(1)
    (root / 'edited').write_bytes(Path(sys.argv[-1]).read_bytes())
else:
    sys.exit(3)
""")
            fake_gh.chmod(0o755)
            prefix = '## Context\n\nExisting PR text.  \n'
            suffix = '\n\n## Testing\n\nStill here.\n'
            summary = '- Updated docs/guide.md\n'
            section = f'{start}\n## Documentation sync\n\n{summary}{end}'
            body = prefix
            if scenario in ('replace', 'unchanged', 'changed after no-op'):
                previous = f'{start}\nPrevious summary\n{end}' if scenario == 'replace' else section
                body = f'{prefix}\n{previous}{suffix}'
            if scenario == 'invalid markers':
                body = f'{prefix}\n{start}\n'
            if scenario == 'edit failed':
                (fixture / 'reject-edit').touch()
            if scenario == 'credential blocked':
                summary = 'OPENAI_API_' + 'KEY=fixture-' + 'abc01234' * 4
            (fixture / 'summary.md').write_text(summary)
            pr = {
                'number': 2, 'url': 'https://github.example.test/example/project/pull/2',
                'state': 'CLOSED' if scenario == 'closed' else 'OPEN', 'body': body,
            }
            (fixture / 'pr.json').write_text(json.dumps(pr))
            if scenario == 'changed body':
                (fixture / 'current.json').write_text(json.dumps(dict(pr, body=f'{body}New edit.')))
            if scenario == 'changed after no-op':
                changed = body.replace(summary, '- Summary edited on GitHub.\n')
                (fixture / 'current.json').write_text(json.dumps(dict(pr, body=changed)))
            env = dict(os.environ, PATH=f'{fixture}:{os.environ["PATH"]}',
                       TEST_DOC_SYNC_FIXTURE=directory,
                       OCTO_ROOT=directory if scenario == 'missing helper' else str(root),
                       DOC_SYNC_SUMMARY_FILE=str(fixture / 'summary.md'))
            result = subprocess.run(['bash', '-c', recipe], env=env, capture_output=True, text=True)
            edited = fixture / 'edited'
            if scenario in ('append', 'replace'):
                self.assertEqual(result.returncode, 0, result.stderr)
                expected = f'{prefix}\n{section}{suffix if scenario == "replace" else chr(10)}'
                self.assertEqual(edited.read_text(), expected)
            else:
                self.assertFalse(edited.exists())
                self.assertNotIn('Updated PR', result.stdout)
                if scenario not in ('closed', 'unchanged'):
                    self.assertNotEqual(result.returncode, 0)
                if scenario in ('changed body', 'changed after no-op'):
                    self.assertIn('Rerun this step', result.stderr)
                if scenario == 'credential blocked':
                    self.assertIn('credential-safety gate', result.stderr)
                    self.assertNotIn(summary, result.stderr)


unittest.main(argv=['doc-sync-pull-request'])
PYTHON
then
  test_pass
else
  test_fail "doc-sync lost existing PR text or mishandled its update outcome"
fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group doc-sync "$group_pid"
set -e

# Uninstall guidance
c9_begin_group uninstall-guidance
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group uninstall-guidance || exit 1
set +uo pipefail
# Public uninstall docs must separate plugin removal from retained user data.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Uninstall guidance"

README="$PROJECT_ROOT/README.md"
DOCS_INDEX="$PROJECT_ROOT/docs/README.md"
TROUBLESHOOTING="$PROJECT_ROOT/docs/TROUBLESHOOTING.md"
PUBLIC_DOCS=("$README" "$DOCS_INDEX" "$TROUBLESHOOTING")

test_case "public docs make no clean-uninstall or no-residue claim"
if ! grep -Eiq 'clean uninstall|uninstalls cleanly|no residual config changes' "${PUBLIC_DOCS[@]}"; then
    test_pass
else
    test_fail "public docs still imply plugin removal deletes retained data"
fi

test_case "README separates plugin uninstall from retained data"
if grep -q 'claude plugin uninstall octo' "$README" &&
   grep -qi 'does not delete' "$README" &&
   grep -q '[~]/.claude-octopus/results/' "$README" &&
   grep -q '[~]/.claude-octopus/logs/' "$README" &&
   grep -q '[~]/.claude-octopus/' "$README" &&
   grep -q '`\.octo/`' "$README"; then
    test_pass
else
    test_fail "README does not state what uninstall preserves"
fi

test_case "troubleshooting gives separate preserve and review procedures"
if grep -q '^## Uninstall the plugin and keep local data$' "$TROUBLESHOOTING" &&
   grep -q '^## Review retained data before manual removal$' "$TROUBLESHOOTING" &&
   grep -qi 'exact paths' "$TROUBLESHOOTING" &&
   grep -qi 'confirmation' "$TROUBLESHOOTING" &&
   grep -qi 'archive' "$TROUBLESHOOTING"; then
    test_pass
else
    test_fail "troubleshooting does not distinguish uninstall from confirmation-gated cleanup"
fi

test_case "retained-state inventory is read-only"
if grep -q 'du -sh "${HOME}/.claude-octopus"' "$TROUBLESHOOTING" &&
   grep -q "find . -maxdepth 3 -type d -name '.octo' -prune -print" "$TROUBLESHOOTING" &&
   ! grep -Eq 'rm -r[fF].*(\.claude-octopus|\.octo)|find .* -delete' "$TROUBLESHOOTING"; then
    test_pass
else
    test_fail "retained-state guidance is missing a read-only inventory or includes automatic deletion"
fi

test_case "docs index routes operators to uninstall guidance"
if grep -q '\[TROUBLESHOOTING.md\](./TROUBLESHOOTING.md).*uninstall' "$DOCS_INDEX"; then
    test_pass
else
    test_fail "docs index does not expose uninstall and retained-data guidance"
fi

test_case "documentation defers an automatic purge command"
if grep -qi 'does not provide an automatic purge command' "$TROUBLESHOOTING"; then
    test_pass
else
    test_fail "docs do not state that retained-data deletion remains manual"
fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group uninstall-guidance "$group_pid"
set -e

(( group_failures == 0 ))
