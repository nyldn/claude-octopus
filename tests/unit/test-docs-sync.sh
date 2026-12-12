#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1

_group_signal_tree() {
    local mode="$1" root="${2:-0}" tag="${3:-}"
    python3 -I - "$mode" "$root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, tag, self_s = sys.argv[1:5]
root = int(root_s) if root_s.isdigit() else 0
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C9_GROUP_TAG={tag}".encode() if tag else b""
_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and root != self_pid and not procs:
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

group_pid=
group_tag=
stop_group() {
    local target="${group_pid:-}" tag="${group_tag:-}" tries=0 stat="" ps_rc=0
    if [[ -z "$target" && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        kill -TERM "$target" 2>/dev/null || :
        _group_signal_tree term "$target" "$tag" || :
        while [[ "$tries" -lt 40 ]]; do
            ps_rc=0
            stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
            if [[ "$ps_rc" -ne 0 ]]; then
                if ! kill -0 "$target" 2>/dev/null; then
                    break
                fi
            elif [[ -z "$stat" || "$stat" == Z* ]]; then
                break
            fi
            sleep 0.02
            tries=$((tries + 1))
        done
    fi
    _group_signal_tree kill "${target:-0}" "$tag" || :
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal="$1"
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
    fi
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
    if (( status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        exit 130
    fi
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Docs sync
group_tag="$$.docs-sync.${RANDOM}.$(date +%s)"
set +e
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

  if grep -q "workflow-indicator.sh\|orchestrate-guard.sh\|auto-router-inject.sh" "$hooks_json"; then
    pass "hooks.json has orchestrate.sh workflow hooks"
  else
    fail "hooks.json missing orchestrate.sh workflow hooks"
  fi

  if grep -q "codex-exec-guard.sh" "$hooks_json"; then
    pass "hooks.json has Codex CLI hook"
  else
    fail "hooks.json missing Codex CLI hook"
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
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group docs-sync "$group_status"

# Doc sync
group_tag="$$.doc-sync.${RANDOM}.$(date +%s)"
set +e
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
if echo "$FRONTMATTER" | grep -q "^name: skill-doc-sync"; then
  pass "frontmatter: has name field (skill-doc-sync)"
else
  fail "frontmatter: has name field" "missing or wrong name"
fi

# aliases field
if echo "$FRONTMATTER" | grep -q "^aliases:"; then
  pass "frontmatter: has aliases field"
else
  fail "frontmatter: has aliases field" "missing aliases"
fi

# Check specific aliases
for alias in "doc-sync" "sync-docs" "document-release"; do
  if echo "$FRONTMATTER" | grep -q "$alias"; then
    pass "frontmatter: alias '$alias' present"
  else
    fail "frontmatter: alias '$alias' present" "missing alias: $alias"
  fi
done

# description field
if echo "$FRONTMATTER" | grep -q "^description:"; then
  pass "frontmatter: has description field"
else
  fail "frontmatter: has description field" "missing description"
fi

# trigger patterns in description (Use when: ...)
for trigger in "sync docs" "update doc" "document changes" "release notes"; do
  if echo "$FRONTMATTER" | grep -qi "$trigger"; then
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
  if echo "$DESC_LINE" | grep -qi "$word"; then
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

test_case "Doc Sync compares with a fetched default branch and stops without a base"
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
for tree in ('skills', '.claude/skills', 'codex-skills'):
    skill = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
    recipe = re.search(r'```bash\n(.*?)\n```', skill.split('## Step 2:', 1)[1], re.S)[1]
    with tempfile.TemporaryDirectory(dir=scratch) as directory:
        project = Path(directory)

        def git(*args):
            subprocess.run(['git', *args], cwd=project, env=env, capture_output=True, check=True)

        def compare():
            return subprocess.run(['bash', '-c', recipe + '\nprintf "ready to edit\\n"'],
                                  cwd=project, env=env, capture_output=True, text=True, timeout=10)

        git('init', '-q', '-b', 'main')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Base commit', '--allow-empty')
        missing_parent = compare()
        git('update-ref', 'refs/remotes/origin/main', 'HEAD')
        git('switch', '-qc', 'feature')
        git('branch', '-D', 'main')
        (project / 'feature.txt').write_text('changed\n')
        git('add', 'feature.txt')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
            'commit', '-qm', 'Feature change')
        fetched_base = compare()
        git('update-ref', '-d', 'refs/remotes/origin/main')
        missing_base = compare()

        assert fetched_base.returncode == 0 and 'feature.txt' in fetched_base.stdout, (tree, fetched_base)
        for result in (missing_parent, missing_base):
            assert result.returncode != 0 and 'ready to edit' not in result.stdout, (tree, result)
PY_DIFF
then
  test_pass
else
  test_fail "Doc Sync continued without a usable comparison or missed the fetched base"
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
trees = ('.claude/skills', 'skills', 'codex-skills')


class DocSyncCommit(unittest.TestCase):
    def test_recipes(self):
        for tree in trees:
            text = (root / tree / 'skill-doc-sync/SKILL.md').read_text()
            step = text.split('## Step 9: Commit Doc Changes', 1)[1]
            recipe = re.search(r'```bash\n(.*?)\n```', step, re.S)[1]
            for scenario in ('updated', 'new', 'no edits', 'rejected'):
                with self.subTest(tree=tree, scenario=scenario):
                    self.check_recipe(recipe, scenario)

    def check_recipe(self, recipe, scenario):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            repo = Path(directory)
            env = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                       GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                       GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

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
            if scenario != 'new':
                target.write_text('baseline\n')
            git('add', '.')
            git('commit', '-qm', 'base')
            before = git('rev-parse', 'HEAD')
            staged.write_text('user staged change\n')
            git('add', '--', staged.name)
            staged.write_text('user unstaged change\n')
            draft.write_text('unrelated doc changes\n')
            if scenario != 'no edits':
                target.write_text('doc-sync change\n')
                recipe = recipe.replace('set --\n', f'set -- {shlex.quote(filename)}\n', 1)
            if scenario == 'rejected':
                hook = repo / '.git/hooks/pre-commit'
                hook.write_text('#!/bin/sh\nexit 1\n')
                hook.chmod(0o755)

            result = subprocess.run(
                ['bash', '-uc', recipe + '\nprintf continued > reached-state'],
                cwd=repo, env=env, capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(git('show', ':work.txt'), 'user staged change')
            self.assertEqual(staged.read_text(), 'user unstaged change\n')
            self.assertEqual(draft.read_text(), 'unrelated doc changes\n')
            if scenario == 'rejected':
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
                self.assertFalse((repo / 'reached-state').exists())
                self.assertEqual(target.read_text(), 'doc-sync change\n')
            elif scenario == 'no edits':
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(git('rev-parse', 'HEAD'), before)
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
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group doc-sync "$group_status"

# Uninstall guidance
group_tag="$$.uninstall-guidance.${RANDOM}.$(date +%s)"
set +e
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
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group uninstall-guidance "$group_status"

(( group_failures == 0 ))
