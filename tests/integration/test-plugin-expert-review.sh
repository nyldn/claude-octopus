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

# Plugin expert review
group_tag="$$.plugin-expert-review.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group plugin-expert-review || exit 1
set +uo pipefail
# Expert review of claude-octopus as a Claude Code plugin
# Reviews: plugin structure, skills quality, commands, hooks, marketplace readiness

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Import test framework
source "$SCRIPT_DIR/../helpers/test-framework.sh"

# Test counters
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

#==============================================================================
# Helper Functions
#==============================================================================

print_test_header() {
    echo ""
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}

assert_file_exists() {
    local file="$1"
    local description="$2"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if [[ -f "$PROJECT_ROOT/$file" ]]; then
        echo "  ✓ $description"
        PASSED_TESTS=$((PASSED_TESTS + 1))
        return 0
    else
        echo "  ✗ $description (missing: $file)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
}

assert_dir_exists_custom() {
    local dir="$1"
    local description="$2"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if [[ -d "$PROJECT_ROOT/$dir" ]]; then
        echo "  ✓ $description"
        PASSED_TESTS=$((PASSED_TESTS + 1))
        return 0
    else
        echo "  ✗ $description (missing: $dir)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
}

assert_file_contains() {
    local file="$1"
    local pattern="$2"
    local description="$3"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if [[ ! -f "$PROJECT_ROOT/$file" ]]; then
        echo "  ✗ $description (file missing: $file)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if grep -q "$pattern" "$PROJECT_ROOT/$file"; then
        echo "  ✓ $description"
        PASSED_TESTS=$((PASSED_TESTS + 1))
        return 0
    else
        echo "  ✗ $description (pattern not found: $pattern)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
}

assert_valid_json() {
    local file="$1"
    local description="$2"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if [[ ! -f "$PROJECT_ROOT/$file" ]]; then
        echo "  ✗ $description (file missing: $file)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi

    if python3 -c "import json; json.load(open('$PROJECT_ROOT/$file'))" 2>/dev/null; then
        echo "  ✓ $description"
        PASSED_TESTS=$((PASSED_TESTS + 1))
        return 0
    else
        echo "  ✗ $description (invalid JSON)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
}

assert_gitignored() {
    local pattern="$1"
    local description="$2"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))

    if grep -q "^$pattern" "$PROJECT_ROOT/.gitignore"; then
        echo "  ✓ $description"
        PASSED_TESTS=$((PASSED_TESTS + 1))
        return 0
    else
        echo "  ✗ $description (pattern not in .gitignore: $pattern)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
        return 1
    fi
}

#==============================================================================
# Plugin Structure Tests
#==============================================================================

test_plugin_metadata() {
    print_test_header "Plugin Metadata Files"

    assert_file_exists ".claude-plugin/plugin.json" "plugin.json exists"
    assert_valid_json ".claude-plugin/plugin.json" "plugin.json is valid JSON"
    assert_file_contains ".claude-plugin/plugin.json" '"version"' "plugin.json has version field"
    assert_file_contains ".claude-plugin/plugin.json" '"name".*octo' "plugin.json has correct name"
    assert_file_contains ".claude-plugin/plugin.json" '"skills"' "plugin.json declares skills"
    assert_file_contains ".claude-plugin/plugin.json" '"commands"' "plugin.json declares commands"

    assert_file_exists ".claude-plugin/marketplace.json" "marketplace.json exists"
    assert_valid_json ".claude-plugin/marketplace.json" "marketplace.json is valid JSON"

    assert_file_exists "hooks/claude-hooks.json" "claude-hooks.json exists"
    assert_valid_json "hooks/claude-hooks.json" "claude-hooks.json is valid JSON"
    assert_file_contains ".claude-plugin/plugin.json" '"hooks".*claude-hooks\.json' "plugin.json declares claude-hooks.json"
}

test_essential_documentation() {
    print_test_header "Essential Documentation"

    assert_file_exists "README.md" "README.md exists"
    assert_file_exists "LICENSE" "LICENSE exists"
    assert_file_exists "CHANGELOG.md" "CHANGELOG.md exists"
    assert_file_exists "SECURITY.md" "SECURITY.md exists"

    # README should mention Claude Code
    assert_file_contains "README.md" "Claude Code\|claude-code" "README mentions Claude Code"

    # README should have installation instructions
    assert_file_contains "README.md" "install\|Installation" "README has installation section"
}

test_skills_structure() {
    print_test_header "Skills Structure"

    # Check that portable skills directory exists
    assert_dir_exists_custom "skills" "portable skills directory exists"

    # Verify key skills exist (from plugin.json)
    assert_file_exists "skills/flow-discover/SKILL.md" "flow-discover skill exists"
    assert_file_exists "skills/flow-define/SKILL.md" "flow-define skill exists"

    # Check that skills have proper frontmatter structure
    local skill_file="$PROJECT_ROOT/skills/flow-discover/SKILL.md"
    if [[ -f "$skill_file" ]]; then
        TOTAL_TESTS=$((TOTAL_TESTS + 1))
        if head -1 "$skill_file" | grep -q "^---$"; then
            echo "  ✓ Skills use YAML frontmatter"
            PASSED_TESTS=$((PASSED_TESTS + 1))
        else
            echo "  ✗ Skills should use YAML frontmatter (---)"
            FAILED_TESTS=$((FAILED_TESTS + 1))
        fi
    fi
}

test_commands_structure() {
    print_test_header "Commands Structure"

    # Check that commands directory exists
    assert_dir_exists_custom "commands" "commands directory exists"

    # Verify key commands exist
    assert_file_exists "commands/embrace.md" "embrace command exists"
    assert_file_exists "commands/discover.md" "discover command exists"
}

test_gitignore_best_practices() {
    print_test_header "Git Ignore Best Practices"

    # Development artifacts should be gitignored
    assert_gitignored ".dev/" "Development directory (.dev/) is gitignored"
    assert_gitignored "test-results" "Test results are gitignored"
    assert_gitignored "coverage-report" "Coverage reports are gitignored"
    assert_gitignored ".DS_Store" "macOS .DS_Store is gitignored"
    assert_gitignored "tests/tmp/" "Test temp files are gitignored"
    assert_gitignored "\*.log" "Log files are gitignored"

    # Temporary and runtime files
    assert_gitignored "tmp/" "tmp/ directory is gitignored"
    assert_gitignored "temp/" "temp/ directory is gitignored"

    # Results directory (workspace artifacts)
    assert_gitignored "results/" "results/ directory is gitignored"
}

test_root_directory_cleanliness() {
    print_test_header "Root Directory Organization"

    # Check that .DS_Store is not tracked by git (the file itself is a macOS artifact)
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if git -C "$PROJECT_ROOT" ls-files --error-unmatch .DS_Store &>/dev/null; then
        echo "  ✗ .DS_Store is tracked by git (should be gitignored and removed from index)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    else
        echo "  ✓ .DS_Store not tracked by git"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi

    # Check that coverage reports are not committed (they're generated)
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if git ls-files --error-unmatch "$PROJECT_ROOT/coverage-report.html" &>/dev/null; then
        echo "  ⚠ coverage-report.html is tracked by git (should be gitignored)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    else
        echo "  ✓ Coverage reports not tracked by git"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi
}

test_version_consistency() {
    print_test_header "Version Consistency"

    # Extract versions from different files
    local plugin_version
    plugin_version=$(grep -o '"version".*"[0-9.]*"' "$PROJECT_ROOT/.claude-plugin/plugin.json" | grep -o '[0-9.]*' | head -1)
    local package_version
    package_version=$(grep -o '"version".*"[0-9.]*"' "$PROJECT_ROOT/package.json" | grep -o '[0-9.]*' | head -1)

    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if [[ "$plugin_version" == "$package_version" ]]; then
        echo "  ✓ plugin.json and package.json versions match ($plugin_version)"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo "  ✗ Version mismatch: plugin.json=$plugin_version, package.json=$package_version"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi

    # Check if CHANGELOG mentions the current version
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if grep -q "$plugin_version" "$PROJECT_ROOT/CHANGELOG.md"; then
        echo "  ✓ CHANGELOG.md mentions current version ($plugin_version)"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo "  ✗ CHANGELOG.md doesn't mention current version ($plugin_version)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi
}

test_skill_quality() {
    print_test_header "Skill Quality Checks"

    # Check that skills are properly documented
    local skill_count=0
    local skills_with_description=0

    for skill_file in "$PROJECT_ROOT"/skills/*/SKILL.md; do
        [[ -f "$skill_file" ]] || continue
        skill_count=$((skill_count + 1))

        # Check for description or documentation section
        if grep -qi "description:\|## \|### " "$skill_file"; then
            skills_with_description=$((skills_with_description + 1))
        fi
    done

    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if [[ $skill_count -eq 0 ]]; then
        echo "  ✗ No skills discovered under skills/*/SKILL.md"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    elif [[ $skills_with_description -eq $skill_count ]]; then
        echo "  ✓ All $skill_count skills have documentation"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo "  ⚠ $((skill_count - skills_with_description)) of $skill_count skills lack documentation"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi
}

test_plugin_json_schema() {
    print_test_header "Plugin.json Schema Validation"

    # Check required fields (using relative path from PROJECT_ROOT)
    assert_file_contains ".claude-plugin/plugin.json" '"name"' "plugin.json has 'name' field"
    assert_file_contains ".claude-plugin/plugin.json" '"version"' "plugin.json has 'version' field"
    assert_file_contains ".claude-plugin/plugin.json" '"description"' "plugin.json has 'description' field"
    assert_file_contains ".claude-plugin/plugin.json" '"author"' "plugin.json has 'author' field"
    assert_file_contains ".claude-plugin/plugin.json" '"repository"' "plugin.json has 'repository' field"
    assert_file_contains ".claude-plugin/plugin.json" '"keywords"' "plugin.json has 'keywords' field"

    # Check that skills array is not empty
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    local skills_count
    skills_count=$(grep -o '"\./skills/[^"]*"' "$PROJECT_ROOT/.claude-plugin/plugin.json" | wc -l | tr -d ' ')
    if [[ $skills_count -gt 0 ]]; then
        echo "  ✓ plugin.json declares $skills_count skills"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo "  ✗ plugin.json has no skills declared"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi
}

test_marketplace_readiness() {
    print_test_header "Marketplace Readiness"

    # Check marketplace.json has required fields (using relative path)
    # Marketplace.json can have either registry format or direct plugin format
    assert_file_contains ".claude-plugin/marketplace.json" '"name"' "marketplace.json has name field"
    assert_file_contains ".claude-plugin/marketplace.json" '"description"' "marketplace.json has description field"
    assert_file_contains ".claude-plugin/marketplace.json" '"plugins"\|"keywords"' "marketplace.json has plugins array or keywords"

    # Check for assets
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if [[ -d "$PROJECT_ROOT/assets" || -d "$PROJECT_ROOT/docs/assets" ]]; then
        echo "  ✓ assets directory exists"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo "  ⚠ assets/ directory missing (recommended for marketplace)"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi
}

test_security_considerations() {
    print_test_header "Security Considerations"

    # Check that no hardcoded secrets are in git (look for actual secret values, not variable names)
    # Pattern: looks for "API_KEY=" or "SECRET=" followed by actual values (not just variable references)
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if git ls-files | xargs grep -E "(API_KEY|SECRET|PASSWORD)\s*=\s*['\"][^'\"]{20,}" 2>/dev/null | grep -v "\.md$\|test" | grep -q .; then
        echo "  ⚠ Potential hardcoded secrets found in tracked files"
        FAILED_TESTS=$((FAILED_TESTS + 1))
    else
        echo "  ✓ No hardcoded secrets in tracked files"
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi

    # Check that .env is gitignored
    assert_gitignored "\.env" ".env files are gitignored"
}

#==============================================================================
# Main Test Execution
#==============================================================================

main() {
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}Claude Code Plugin Expert Review${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo "Reviewing: claude-octopus v7.1.0"
    echo ""

    # Run all test suites
    test_plugin_metadata
    test_essential_documentation
    test_skills_structure
    test_commands_structure
    test_gitignore_best_practices
    test_root_directory_cleanliness
    test_version_consistency
    test_skill_quality
    test_plugin_json_schema
    test_marketplace_readiness
    test_security_considerations

    # Print summary
    echo ""
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}Expert Review Summary${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo "Total checks: $TOTAL_TESTS"
    echo -e "${GREEN}✓ Passed: $PASSED_TESTS${NC}"
    echo -e "${RED}✗ Failed: $FAILED_TESTS${NC}"
    echo ""

    if [[ $FAILED_TESTS -eq 0 ]]; then
        echo "🎉 Plugin structure meets Claude Code best practices!"
        return 0
    else
        echo "⚠️  Plugin has $FAILED_TESTS issues to address"
        return 1
    fi
}

# Run main if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group plugin-expert-review "$group_status"

# Plugin lifecycle
group_tag="$$.plugin-lifecycle.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group plugin-lifecycle || exit 1
set +uo pipefail
# Hermetic lifecycle checks for the current plugin candidate.
# Native Claude CLI installation is opt-in and still uses an isolated host home.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"

# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Plugin lifecycle isolation"

candidate_command() (
    local home="$1"
    local host="$2"
    local root="$3"
    shift 3
    cd "$home" || return 1

    case "$host" in
        claude)
            env -i HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" \
                TMPDIR="$home/tmp" PATH="$PATH" \
                OCTOPUS_HOST=claude CLAUDE_PLUGIN_ROOT="$root" \
                OCTOPUS_INSTALL_SCOPE=user "$PROJECT_ROOT/bin/octopus" "$@"
            ;;
        codex)
            env -i HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" TMPDIR="$home/tmp" \
                CODEX_HOME="$home/.codex" PATH="$PATH" OCTOPUS_HOST=codex \
                CODEX_PLUGIN_ROOT="$root" OCTOPUS_INSTALL_SCOPE=user \
                "$PROJECT_ROOT/bin/octopus" "$@"
            ;;
        *)
            printf 'Unsupported test host: %s\n' "$host" >&2
            return 2
            ;;
    esac
)

isolated_claude() {
    local home="$1"
    shift
    (
        cd "$home" || return 1
        env -i HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" \
            TMPDIR="$home/tmp" PATH="$PATH" \
            DISABLE_TELEMETRY=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
            claude "$@"
    )
}

test_legacy_safety_regression() {
    test_case "lifecycle suite cannot target a real host or remote marketplace"
    local unsafe=""
    local legacy_home_delete="rm -""rf ~/"
    local legacy_remote="https""://"
    local legacy_status="local output=\$""(claude"
    local match
    for match in "$legacy_home_delete" "$legacy_remote" "$legacy_status"; do
        if grep -Fn -- "$match" "$SCRIPT_PATH" >/dev/null 2>&1; then
            unsafe="${unsafe}${unsafe:+; }$match"
        fi
    done
    if [[ -z "$unsafe" ]] && grep -Fq 'CLAUDE_CONFIG_DIR=' "$SCRIPT_PATH"; then
        test_pass
    else
        test_fail "unsafe lifecycle pattern found: ${unsafe:-missing CLAUDE_CONFIG_DIR isolation}"
    fi
}

test_claude_failure_status_is_preserved() {
    test_case "Claude command failures retain their original status"
    local stub_bin="$TEST_TMP_DIR/status-bin"
    local home="$TEST_TMP_DIR/status-home"
    local output rc=0
    mkdir -p "$stub_bin" "$home/.claude" "$home/tmp"
    {
        printf '%s\n' '#!/bin/bash'
        printf '%s\n' 'printf "stub failure\\n" >&2'
        printf '%s\n' 'exit 23'
    } > "$stub_bin/claude"
    chmod +x "$stub_bin/claude"

    if output="$(PATH="$stub_bin:$PATH" isolated_claude "$home" plugin list 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    if [[ "$rc" -eq 23 && "$output" == "stub failure" ]]; then
        test_pass
    else
        test_fail "Claude failure was swallowed (exit=$rc output=${output:-<empty>})"
    fi
}

test_candidate_lifecycle_is_hermetic() {
    test_case "candidate health commands preserve isolated host and user state"
    local home="$TEST_TMP_DIR/candidate-home"
    local state="$home/.claude-octopus/install-state.json"
    local sentinel="$home/.claude-octopus/results/user-result.txt"
    local before after repair_json missing_rc=0 failures=0
    mkdir -p "$(dirname "$sentinel")" "$home/.claude" "$home/.codex" "$home/tmp"
    printf '%s\n' 'keep-user-result' > "$sentinel"

    candidate_command "$home" claude "$PROJECT_ROOT" install-state record \
        > "$TEST_TMP_DIR/claude-record.log" 2>&1 || failures=$((failures + 1))
    candidate_command "$home" codex "$PROJECT_ROOT" install-state record \
        > "$TEST_TMP_DIR/codex-record.log" 2>&1 || failures=$((failures + 1))
    candidate_command "$home" claude "$PROJECT_ROOT" install-state record \
        > "$TEST_TMP_DIR/claude-rerecord.log" 2>&1 || failures=$((failures + 1))

    before="$(cksum "$state" 2>/dev/null || true)"
    if candidate_command "$home" claude "$home/missing-candidate" install-state record \
        > "$TEST_TMP_DIR/missing-root.log" 2>&1; then
        missing_rc=0
    else
        missing_rc=$?
    fi
    after="$(cksum "$state" 2>/dev/null || true)"

    repair_json="$(candidate_command "$home" claude "$PROJECT_ROOT" \
        repair --dry-run --json 2>/dev/null || true)"

    if [[ "$failures" -eq 0 && "$missing_rc" -ne 0 && "$before" == "$after" ]] &&
       [[ ! -e "$home/.claude-octopus/plugin" ]] &&
       [[ "$(cat "$sentinel" 2>/dev/null || true)" == "keep-user-result" ]] &&
       jq -e --arg root "$PROJECT_ROOT" '
           .schema == 2 and (.hosts | keys | sort) == ["claude","codex"] and
           .hosts.claude.plugin_root == $root and
           .hosts.codex.plugin_root == $root
       ' "$state" >/dev/null 2>&1 &&
       jq -e '.mode == "dry-run" and .status == "missing" and .result == "ready"' \
           <<<"$repair_json" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "candidate lifecycle isolation failed (commands=$failures missing-exit=$missing_rc)"
    fi
}

run_native_claude_acceptance() {
    test_case "opt-in Claude lifecycle installs the local candidate"
    if [[ "${OCTOPUS_RUN_CLAUDE_LIFECYCLE_ACCEPTANCE:-0}" != "1" ]]; then
        test_skip "set OCTOPUS_RUN_CLAUDE_LIFECYCLE_ACCEPTANCE=1 to run isolated native acceptance"
        return 0
    fi
    if ! command -v claude >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
        test_skip "Claude CLI and jq are required for native acceptance"
        return 0
    fi

    local home="$TEST_TMP_DIR/native-home"
    local marketplace="$TEST_TMP_DIR/local-marketplace"
    local sentinel="$home/.claude-octopus/results/user-result.txt"
    local candidate_version output rc=0 failures=0
    mkdir -p "$home/.claude" "$home/tmp" "$(dirname "$sentinel")" \
        "$marketplace/.claude-plugin" "$marketplace/plugins"
    printf '%s\n' 'keep-user-result' > "$sentinel"
    ln -s "$PROJECT_ROOT" "$marketplace/plugins/candidate"
    candidate_version="$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")"
    jq -n --arg version "$candidate_version" '{
        name:"octopus-candidate",
        owner:{name:"acceptance"},
        plugins:[{name:"octo",source:"./plugins/candidate",version:$version}]
    }' > "$marketplace/.claude-plugin/marketplace.json"

    if output="$(isolated_claude "$home" plugin marketplace add "$marketplace" 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 ]] || { printf '%s\n' "$output" >&2; failures=$((failures + 1)); }

    if output="$(isolated_claude "$home" plugin install octo@octopus-candidate --scope user 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 ]] || { printf '%s\n' "$output" >&2; failures=$((failures + 1)); }

    if output="$(isolated_claude "$home" plugin list 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 && "$output" == *"octo"* ]] || failures=$((failures + 1))

    if output="$(isolated_claude "$home" plugin update octo --scope user 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 ]] || { printf '%s\n' "$output" >&2; failures=$((failures + 1)); }

    if output="$(isolated_claude "$home" plugin uninstall octo --scope user 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 ]] || { printf '%s\n' "$output" >&2; failures=$((failures + 1)); }

    if output="$(isolated_claude "$home" plugin list 2>&1)"; then
        rc=0
    else
        rc=$?
    fi
    [[ "$rc" -eq 0 && "$output" != *"octo@octopus-candidate"* ]] || \
        failures=$((failures + 1))

    if [[ "$failures" -eq 0 ]] &&
       [[ "$(cat "$sentinel" 2>/dev/null || true)" == "keep-user-result" ]]; then
        test_pass
    else
        test_fail "isolated native lifecycle had $failures failure(s) or changed user data"
    fi
}

test_legacy_safety_regression
test_claude_failure_status_is_preserved
test_candidate_lifecycle_is_hermetic
run_native_claude_acceptance

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group plugin-lifecycle "$group_status"

(( group_failures == 0 ))
