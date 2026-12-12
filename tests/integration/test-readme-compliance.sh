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

# Readme compliance
group_tag="$$.readme-compliance.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group readme-compliance || exit 1
set +uo pipefail
# Integration Test: README.md Compliance
# Validates that documented features/instructions match actual functionality

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_HELPERS="$SCRIPT_DIR/../helpers/test-framework.sh"

# Source test framework
if [[ -f "$TEST_HELPERS" ]]; then
    # shellcheck source=/dev/null
    source "$TEST_HELPERS"
else
    echo "ERROR: Test framework not found at $TEST_HELPERS"
    exit 1
fi

# Project paths
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
README="$PROJECT_ROOT/README.md"
ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"

#===============================================================================
# Helper Functions
#===============================================================================

extract_readme_commands() {
    # Extract command examples from README (lines starting with $ or orchestrate.sh)
    grep -E "^\$ |^\./scripts/orchestrate\.sh|^orchestrate\.sh" "$README" | \
        sed 's/^\$ //' | \
        sed 's/^\.\/scripts\///' || true
}

extract_readme_features() {
    # Extract feature bullet points from README
    grep -E "^[-*] " "$README" | sed 's/^[-*] //' || true
}

check_command_exists() {
    local cmd="$1"
    # Extract just the command name (first word)
    local cmd_name
    cmd_name=$(echo "$cmd" | awk '{print $2}')  # $2 because format is "orchestrate.sh COMMAND"

    # Check if command is documented in help
    "$ORCHESTRATE" help --full 2>&1 | grep -q "^  $cmd_name " && return 0
    return 1
}

verify_command_works() {
    local cmd="$1"
    # Try running command with --dry-run and --help
    local cmd_name
    cmd_name=$(echo "$cmd" | awk '{print $2}')

    # Skip commands that require arguments
    case "$cmd_name" in
        probe|grasp|tangle|ink|embrace|grapple|squeeze|auto)
            # These require prompts - test with --help instead
            "$ORCHESTRATE" "$cmd_name" --help &>/dev/null && return 0
            return 1
            ;;
        *)
            # Other commands can be tested directly
            "$ORCHESTRATE" "$cmd_name" -n &>/dev/null && return 0
            "$ORCHESTRATE" "$cmd_name" --help &>/dev/null && return 0
            return 1
            ;;
    esac
}

#===============================================================================
# Test Suite
#===============================================================================

test_suite "README.md Compliance Tests"

#===============================================================================
# Test 1: All documented commands exist
#===============================================================================

test_case "All README commands are implemented" "
    local missing_commands=()

    # Check specific commands mentioned in README
    local documented_commands=(
        'probe'
        'grasp'
        'tangle'
        'ink'
        'embrace'
        'grapple'
        'squeeze'
        'auto'
        'preflight'
        'octopus-configure'
    )

    for cmd in \"\${documented_commands[@]}\"; do
        if ! \$ORCHESTRATE \$cmd --help &>/dev/null; then
            missing_commands+=(\"\$cmd\")
        fi
    done

    if [[ \${#missing_commands[@]} -gt 0 ]]; then
        echo \"Missing commands: \${missing_commands[*]}\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 2: All commands have help documentation
#===============================================================================

test_case "All commands have --help documentation" "
    local undocumented=()

    local all_commands=(
        'probe' 'research'
        'grasp' 'define'
        'tangle' 'develop'
        'ink' 'deliver'
        'embrace'
        'grapple'
        'squeeze' 'red-team'
        'auto'
        'preflight'
        'octopus-configure'
    )

    for cmd in \"\${all_commands[@]}\"; do
        if ! \$ORCHESTRATE \$cmd --help 2>&1 | grep -q \"Usage:\"; then
            undocumented+=(\"\$cmd\")
        fi
    done

    if [[ \${#undocumented[@]} -gt 0 ]]; then
        echo \"Commands without help: \${undocumented[*]}\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 3: Double Diamond phases are documented correctly
#===============================================================================

test_case "Double Diamond phases match README description" "
    # Verify phase descriptions in README match actual behavior

    # Phase 1: Research/Probe
    if ! grep -q 'Phase 1.*Discover' \"\$README\" && \
       ! grep -q 'research.*probe.*parallel' \"\$README\"; then
        echo \"Phase 1 (Research/Probe) not properly documented\"
        return 1
    fi

    # Phase 2: Define/Grasp
    if ! grep -q 'Phase 2.*Define' \"\$README\" && \
       ! grep -q 'define.*grasp.*consensus' \"\$README\"; then
        echo \"Phase 2 (Define/Grasp) not properly documented\"
        return 1
    fi

    # Phase 3: Develop/Tangle
    if ! grep -q 'Phase 3.*Develop' \"\$README\" && \
       ! grep -q 'develop.*tangle.*implementation' \"\$README\"; then
        echo \"Phase 3 (Develop/Tangle) not properly documented\"
        return 1
    fi

    # Phase 4: Deliver/Ink
    if ! grep -q 'Phase 4.*Deliver' \"\$README\" && \
       ! grep -q 'deliver.*ink.*validation' \"\$README\"; then
        echo \"Phase 4 (Deliver/Ink) not properly documented\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 4: Key features are implemented
#===============================================================================

test_case "Key README features are implemented" "
    local missing_features=()

    # Multi-agent orchestration
    if ! grep -q 'probe_discover\\|spawn_agent.*parallel' \"\$ORCHESTRATE\"; then
        missing_features+=(\"Multi-agent orchestration\")
    fi

    # Quality gates
    if ! grep -q 'quality.*gate\\|threshold' \"\$ORCHESTRATE\"; then
        missing_features+=(\"Quality gates\")
    fi

    # Async/tmux features
    if ! grep -q 'ASYNC_MODE\\|TMUX_MODE' \"\$ORCHESTRATE\"; then
        missing_features+=(\"Async/tmux visualization\")
    fi

    # Provider detection
    if ! \$ORCHESTRATE preflight 2>&1 | grep -q \"Checking.*CLI\"; then
        missing_features+=(\"Provider detection\")
    fi

    if [[ \${#missing_features[@]} -gt 0 ]]; then
        echo \"Missing features: \${missing_features[*]}\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 5: Example commands from README work
#===============================================================================

test_case "README example commands are valid" "
    local failed_examples=()

    # Test that commands mentioned in README examples have valid syntax
    local example_commands=(
        'probe \"test task\" -n'
        'grasp \"test task\" -n'
        'tangle \"test task\" -n'
        'ink \"test task\" -n'
        'embrace \"test task\" -n'
        'grapple \"test task\" -n'
        'squeeze \"test task\" -n'
    )

    for cmd_args in \"\${example_commands[@]}\"; do
        if ! \$ORCHESTRATE \$cmd_args &>/dev/null; then
            # Check exit code - 0 or 1 are acceptable (1 = no results in dry-run)
            local exit_code=\$?
            if [[ \$exit_code -ne 0 && \$exit_code -ne 1 ]]; then
                failed_examples+=(\"\$cmd_args (exit \$exit_code)\")
            fi
        fi
    done

    if [[ \${#failed_examples[@]} -gt 0 ]]; then
        echo \"Failed examples: \${failed_examples[*]}\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 6: Installation instructions are accurate
#===============================================================================

test_case "Installation/setup instructions match actual requirements" "
    # Check that preflight identifies the same requirements as README
    local preflight_output
    preflight_output=\$(\$ORCHESTRATE preflight 2>&1 || true)

    # README should mention the same CLI requirements as preflight
    if grep -q \"Codex CLI\" \"\$README\"; then
        if ! echo \"\$preflight_output\" | grep -q \"Codex CLI\"; then
            echo \"README mentions Codex CLI but preflight doesn't check for it\"
            return 1
        fi
    fi

    if grep -q \"Gemini CLI\" \"\$README\"; then
        if ! echo \"\$preflight_output\" | grep -q \"Gemini CLI\"; then
            echo \"README mentions Gemini CLI but preflight doesn't check for it\"
            return 1
        fi
    fi

    return 0
"

#===============================================================================
# Test 7: Configuration options are documented
#===============================================================================

test_case "All configuration flags are documented in README" "
    local undocumented_flags=()

    # Extract flags from orchestrate.sh
    local script_flags
    script_flags=\$(grep -E \"^[[:space:]]*--[a-z-]+\\)\" \"\$ORCHESTRATE\" | \
                   sed 's/^[[:space:]]*//;s/).*$//' | \
                   grep -v \"^--help\$\" | \
                   sort -u || true)

    # Check if major flags are in README
    local important_flags=(
        \"--dry-run\"
        \"--verbose\"
        \"--async\"
        \"--tmux\"
        \"--quality\"
    )

    for flag in \"\${important_flags[@]}\"; do
        if ! grep -q \"\$flag\" \"\$README\"; then
            undocumented_flags+=(\"\$flag\")
        fi
    done

    # Allow some undocumented flags for internal use
    if [[ \${#undocumented_flags[@]} -gt 2 ]]; then
        echo \"Too many undocumented flags: \${undocumented_flags[*]}\"
        return 1
    fi

    return 0
"

#===============================================================================
# Test 8: Benchmark documentation matches implementation
#===============================================================================

test_case "Benchmark instructions match actual test infrastructure" "
    # Check if README mentions benchmarks
    if grep -q 'benchmark\|test.*suite' \"\$README\"; then
        # Verify benchmark files exist
        if [[ ! -f \"\$PROJECT_ROOT/tests/benchmark/manual-test.sh\" ]]; then
            echo \"README mentions benchmarks but manual-test.sh doesn't exist\"
            return 1
        fi

        if [[ ! -f \"\$PROJECT_ROOT/tests/benchmark/MANUAL-TEST-GUIDE.md\" ]]; then
            echo \"README mentions benchmarks but MANUAL-TEST-GUIDE.md doesn't exist\"
            return 1
        fi
    fi

    return 0
"

#===============================================================================
# Run Test Suite
#===============================================================================

test_summary

# Return appropriate exit code
if [[ $TESTS_FAILED -eq 0 ]]; then
    exit 0
else
    exit 1
fi
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group readme-compliance "$group_status"

# Value proposition
group_tag="$$.value-proposition.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group value-proposition || exit 1
set +uo pipefail
# Integration Test: Value Proposition Validation
# Quick smoke test to verify Claude Octopus adds value over single-agent execution
# This test runs quickly and doesn't require Claude CLI

# Use relaxed error handling - grep commands may not find patterns
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Integration Test: Value Proposition Validation"

ORCHESTRATE="${PROJECT_ROOT}/scripts/orchestrate.sh"

# Verify orchestrate.sh exists before running tests
if [[ ! -f "$ORCHESTRATE" ]]; then
    echo "ERROR: orchestrate.sh not found at: $ORCHESTRATE"
    echo "SCRIPT_DIR: $SCRIPT_DIR"
    echo "PROJECT_ROOT: $PROJECT_ROOT"
    exit 1
fi

# Build combined source for searching (orchestrate.sh + lib modules)
ALL_SRC=$(mktemp)
cat "$ORCHESTRATE" "${PROJECT_ROOT}/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null
trap 'rm -f "$ALL_SRC"' EXIT

# Test counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

CYAN='\033[0;36m'

# ═══════════════════════════════════════════════════════════════════════════════
# TEST FRAMEWORK
# ═══════════════════════════════════════════════════════════════════════════════

assert_true() {
    local condition="$1"
    local description="$2"

    ((TESTS_RUN++)) || true

    if eval "$condition"; then
        echo -e "${GREEN}✓${NC} $description"
        ((TESTS_PASSED++)) || true
        return 0
    else
        echo -e "${RED}✗${NC} $description"
        ((TESTS_FAILED++)) || true
        return 1
    fi
}

assert_file_exists() {
    local file="$1"
    local description="$2"

    ((TESTS_RUN++)) || true

    if [[ -f "$file" ]]; then
        echo -e "${GREEN}✓${NC} $description"
        ((TESTS_PASSED++)) || true
        return 0
    else
        echo -e "${RED}✗${NC} $description (file not found: $file)"
        ((TESTS_FAILED++)) || true
        return 1
    fi
}

assert_contains() {
    local file="$1"
    local pattern="$2"
    local description="$3"

    ((TESTS_RUN++)) || true

    if grep -q "$pattern" "$file" 2>/dev/null; then
        echo -e "${GREEN}✓${NC} $description"
        ((TESTS_PASSED++)) || true
        return 0
    else
        echo -e "${RED}✗${NC} $description (pattern not found: $pattern)"
        ((TESTS_FAILED++)) || true
        return 1
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# VALUE PROPOSITION TESTS
# ═══════════════════════════════════════════════════════════════════════════════

test_multi_agent_parallel_execution() {
    echo ""
    echo -e "${CYAN}Test: Multi-Agent Parallel Execution${NC}"
    echo "Validates that probe phase spawns multiple agents in parallel"
    echo ""

    # Check probe function code directly to avoid dry-run hang
    local probe_code=""
    if [[ -f "$ALL_SRC" ]]; then
        # Search for the function definition rather than the explanatory
        # probe_discover() references that precede it in the concatenated
        # source. The implementation has grown beyond a fixed line window.
        probe_code=$(awk '
            /^[[:space:]]*probe_discover\(\)[[:space:]]*\{/ { capture=1; depth=0 }
            capture {
                print
                opens=gsub(/\{/, "{")
                closes=gsub(/\}/, "}")
                depth += opens - closes
                if (depth == 0) exit
            }
        ' "$ALL_SRC") || probe_code=""
    fi

    ((TESTS_RUN++)) || true
    # Pass source directly: quiet grep can close a pipe before echo finishes,
    # making a successful match fail under pipefail.
    if grep -q "perspectives=" <<< "$probe_code"; then
        echo -e "${GREEN}✓${NC} Probe phase spawns agents with different perspectives"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Probe phase spawns agents with different perspectives"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "parallel|pids" <<< "$probe_code"; then
        echo -e "${GREEN}✓${NC} Execution uses parallel spawning"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Execution uses parallel spawning"
        ((TESTS_FAILED++)) || true
    fi
}

test_quality_gates_validation() {
    echo ""
    echo -e "${CYAN}Test: Quality Gates & Validation${NC}"
    echo "Validates that tangle phase includes quality validation"
    echo ""

    # Check the public wrapper and its delegated implementation contract. The
    # wrapper owns isolation/safety preflight; _tangle_develop_in_workspace owns
    # decomposition and validation, so line-proximity to tangle_develop() is not
    # a stable integration boundary.
    local tangle_entry_code="" tangle_workspace_code="" tangle_validation_wrapper_code=""
    if [[ -f "$ALL_SRC" ]]; then
        tangle_entry_code=$(awk '
            /^tangle_develop\(\) \{/ { capture=1 }
            capture { print }
            capture && /^}$/ { exit }
        ' "$ALL_SRC")
        tangle_workspace_code=$(awk '
            /^_tangle_develop_in_workspace\(\) \{/ { capture=1 }
            capture { print }
            capture && /^}$/ { exit }
        ' "$ALL_SRC")
        tangle_validation_wrapper_code=$(awk '
            /^tangle_validate_results_with_scope_contract\(\) \{/ { capture=1 }
            capture { print }
            capture && /^}$/ { exit }
        ' "$ALL_SRC")
    fi

    test_case "Tangle includes validation step"
    if grep -c "_tangle_develop_in_workspace" >/dev/null <<< "$tangle_entry_code" && \
       grep -c 'tangle_validate_results_with_scope_contract "$task_group"' >/dev/null <<< "$tangle_workspace_code" && \
       grep -c 'validate_tangle_results "$task_group"' >/dev/null <<< "$tangle_validation_wrapper_code"; then
        test_pass
    else
        test_fail "Tangle validation wrapper/delegation contract is missing"
    fi

    test_case "Tangle decomposes tasks for parallel execution"
    if grep -c "_tangle_develop_in_workspace" >/dev/null <<< "$tangle_entry_code" && \
       grep -c 'Decompose this task into subtasks that can be executed in parallel' >/dev/null <<< "$tangle_workspace_code"; then
        test_pass
    else
        test_fail "Tangle parallel decomposition prompt is missing"
    fi
}

test_multi_perspective_research() {
    echo ""
    echo -e "${CYAN}Test: Multi-Perspective Research${NC}"
    echo "Validates that research phase gathers multiple perspectives"
    echo ""

    # Check probe function for multi-perspective logic
    local probe_code=""
    if [[ -f "$ALL_SRC" ]]; then
        probe_code=$(awk '
            /^[[:space:]]*probe_discover\(\)[[:space:]]*\{/ { capture=1; depth=0 }
            capture {
                print
                opens=gsub(/\{/, "{")
                closes=gsub(/\}/, "}")
                depth += opens - closes
                if (depth == 0) exit
            }
        ' "$ALL_SRC") || probe_code=""
    fi

    ((TESTS_RUN++)) || true
    if grep -q "perspective" <<< "$probe_code"; then
        echo -e "${GREEN}✓${NC} Probe uses multiple perspectives"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Probe uses multiple perspectives"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    # synthesize_probe_results is defined later in the file; search full file
    if grep -qE "synthesize_probe_results" "$ALL_SRC"; then
        echo -e "${GREEN}✓${NC} Probe synthesizes findings from multiple agents"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Probe synthesizes findings from multiple agents"
        ((TESTS_FAILED++)) || true
    fi
}

test_consensus_building() {
    echo ""
    echo -e "${CYAN}Test: Consensus Building${NC}"
    echo "Validates that grasp phase builds consensus"
    echo ""

    # Check grasp function code directly
    local grasp_code=""
    if [[ -f "$ALL_SRC" ]]; then
        grasp_code=$(grep -A 80 "grasp_define()" "$ALL_SRC" 2>/dev/null) || grasp_code=""
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "consensus|agreement" <<< "$grasp_code"; then
        echo -e "${GREEN}✓${NC} Grasp phase builds consensus"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Grasp phase builds consensus"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    if grep -q "perspective" <<< "$grasp_code"; then
        echo -e "${GREEN}✓${NC} Grasp gathers multiple perspectives"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Grasp gathers multiple perspectives"
        ((TESTS_FAILED++)) || true
    fi
}

test_cost_tracking() {
    echo ""
    echo -e "${CYAN}Test: Cost Tracking${NC}"
    echo "Validates that orchestrator tracks cost/usage"
    echo ""

    # Check for cost tracking functions
    local has_cost_tracking=false
    if grep -q "record_agent_call\|track_usage\|cost" "$ALL_SRC"; then
        has_cost_tracking=true
    fi

    assert_true "[[ $has_cost_tracking == true ]]" \
        "Cost tracking is implemented"
}

test_workflow_automation() {
    echo ""
    echo -e "${CYAN}Test: Workflow Automation${NC}"
    echo "Validates that embrace runs full 4-phase workflow"
    echo ""

    # Check embrace function code directly
    local embrace_code=""
    if [[ -f "$ALL_SRC" ]]; then
        embrace_code=$(grep -A 100 "embrace_full_workflow()" "$ALL_SRC" 2>/dev/null) || embrace_code=""
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "probe|research" <<< "$embrace_code"; then
        echo -e "${GREEN}✓${NC} Embrace includes research phase"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Embrace includes research phase"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "grasp|define" <<< "$embrace_code"; then
        echo -e "${GREEN}✓${NC} Embrace includes define phase"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Embrace includes define phase"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "tangle|develop" <<< "$embrace_code"; then
        echo -e "${GREEN}✓${NC} Embrace includes develop phase"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Embrace includes develop phase"
        ((TESTS_FAILED++)) || true
    fi

    ((TESTS_RUN++)) || true
    if grep -qE "ink|deliver" <<< "$embrace_code"; then
        echo -e "${GREEN}✓${NC} Embrace includes deliver phase"
        ((TESTS_PASSED++)) || true
    else
        echo -e "${RED}✗${NC} Embrace includes deliver phase"
        ((TESTS_FAILED++)) || true
    fi
}

test_async_performance() {
    echo ""
    echo -e "${CYAN}Test: Async Performance Features${NC}"
    echo "Validates async task management is available"
    echo ""

    # Check for async features
    local async_file="${PROJECT_ROOT}/scripts/async-tmux-features.sh"

    assert_file_exists "$async_file" \
        "Async module exists"

    if [[ -f "$async_file" ]]; then
        assert_contains "$async_file" "spawn_agent_async" \
            "Async spawning implemented"

        assert_contains "$async_file" "wait_async_agents" \
            "Async waiting with progress tracking"
    fi
}

test_tmux_visualization() {
    echo ""
    echo -e "${CYAN}Test: Tmux Visualization${NC}"
    echo "Validates tmux visualization features"
    echo ""

    local async_file="${PROJECT_ROOT}/scripts/async-tmux-features.sh"

    if [[ -f "$async_file" ]]; then
        assert_contains "$async_file" "tmux_init" \
            "Tmux initialization implemented"

        assert_contains "$async_file" "tmux_spawn_pane" \
            "Tmux pane spawning implemented"

        assert_contains "$async_file" "tmux_layout" \
            "Tmux layout management implemented"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# MAIN TEST RUNNER
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo -e "${YELLOW}╔═══════════════════════════════════════════════════════════╗${NC}"
echo -e "${YELLOW}║  Value Proposition Validation Tests                      ║${NC}"
echo -e "${YELLOW}╚═══════════════════════════════════════════════════════════╝${NC}"
echo ""
echo "Verifying Claude Octopus provides quality, speed, or cost benefits"
echo ""

# Run all tests
test_multi_agent_parallel_execution
test_quality_gates_validation
test_multi_perspective_research
test_consensus_building
test_cost_tracking
test_workflow_automation
test_async_performance
test_tmux_visualization

# Summary
# This integration file still has legacy assertions that increment TESTS_RUN
# directly. Add those to framework-native TESTS_TOTAL until the remaining
# assertions are migrated to test_case/test_pass/test_fail.
TESTS_TOTAL=$((TESTS_RUN + TESTS_TOTAL))
echo ""
echo -e "${YELLOW}═══════════════════════════════════════════════════════════${NC}"
echo -e "${YELLOW}Test Summary${NC}"
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group value-proposition "$group_status"

(( group_failures == 0 ))
