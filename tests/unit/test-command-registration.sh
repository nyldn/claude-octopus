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

# Command registration
group_tag="$$.command-registration.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-registration || exit 1
set +uo pipefail
# Test command registration and file integrity
# Validates that all command files exist and are registered

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "command registration and file integrity"

PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"
COMMANDS_DIR="$PROJECT_ROOT/commands"

echo -e "${BLUE}🧪 Testing command registration${NC}"
echo ""

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

info() { echo "$1"; }

# Test 1: plugin.json exists
echo "Test 1: Checking plugin.json exists..."
if [[ -f "$PLUGIN_JSON" ]]; then
    pass "plugin.json found"
else
    fail "plugin.json not found" "Expected: $PLUGIN_JSON"
    exit 1
fi

# Test 2: plugin.json has commands array
echo ""
echo "Test 2: Checking commands array in plugin.json..."
if grep -q '"commands"' "$PLUGIN_JSON"; then
    pass "Commands array exists in plugin.json"
else
    fail "Commands array missing" "plugin.json should have commands array"
fi

# Test 3: Extract all registered commands
echo ""
echo "Test 3: Extracting registered commands..."
REGISTERED_COMMANDS=$(grep -o '"\./commands/[^"]*"' "$PLUGIN_JSON" || true)
COMMAND_COUNT=$(echo "$REGISTERED_COMMANDS" | grep -c '.md' || echo 0)

if [[ $COMMAND_COUNT -gt 0 ]]; then
    pass "Found $COMMAND_COUNT registered commands"
    info "Registered commands:"
    echo "$REGISTERED_COMMANDS" | sed 's/^/     /'
else
    fail "No commands registered" "plugin.json should register command files"
fi

# Test 4: Verify each registered command file exists
echo ""
echo "Test 4: Checking if all registered command files exist..."
MISSING_FILES=0
while IFS= read -r cmd_path; do
    # Extract filename from path
    cmd_file=$(echo "$cmd_path" | sed 's/.*\/\([^"]*\)".*/\1/')
    full_path="$COMMANDS_DIR/$cmd_file"

    if [[ -f "$full_path" ]]; then
        pass "Command file exists: $cmd_file"
    else
        fail "Missing command file" "File not found: $full_path"
        MISSING_FILES=$((MISSING_FILES + 1))
    fi
done <<< "$REGISTERED_COMMANDS"

# Test 5: Verify multi.md is registered
echo ""
echo "Test 5: Checking multi.md registration..."
if grep -q 'multi\.md' <<< "$REGISTERED_COMMANDS"; then
    pass "multi.md is registered"
else
    fail "multi.md not registered" "plugin.json should include multi.md"
fi

# Test 6: Verify all .md files in commands dir are registered
echo ""
echo "Test 6: Checking for unregistered command files..."
UNREGISTERED=0
if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            basename=$(basename "$cmd_file")
            if ! grep -Fxq "\"./commands/$basename\"" <<< "$REGISTERED_COMMANDS"; then
                fail "Unregistered command file" "File exists but not in plugin.json: $basename"
                UNREGISTERED=$((UNREGISTERED + 1))
            fi
        fi
    done

    if [[ $UNREGISTERED -eq 0 ]]; then
        pass "All command files are registered"
    fi
else
    fail "Commands directory not found" "Expected: $COMMANDS_DIR"
fi

# Test 7: Check each command file has valid frontmatter
echo ""
echo "Test 7: Validating command file frontmatter..."
INVALID_FRONTMATTER=0
if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            basename=$(basename "$cmd_file")

            # Check for opening ---
            if [[ "$(head -1 "$cmd_file")" != "---" ]]; then
                fail "Invalid frontmatter" "$basename missing opening ---"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi

            # Check for closing --- within first 40 lines
            if ! awk 'NR >= 2 && NR <= 40 && $0 == "---" { found=1 } END { exit !found }' "$cmd_file"; then
                fail "Invalid frontmatter" "$basename missing closing ---"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi

            # Check for description: field
            if ! grep -q '^description:' "$cmd_file"; then
                fail "Missing description field" "$basename has no description: field"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi
        fi
    done

    if [[ $INVALID_FRONTMATTER -eq 0 ]]; then
        pass "All command files have valid frontmatter"
    fi
fi

# Test 8: Verify key commands exist
echo ""
echo "Test 8: Checking for essential commands..."
ESSENTIAL_COMMANDS=("multi.md" "review.md" "discover.md" "embrace.md" "setup.md")  # v8.41.0: debate/research/setup consolidated into skills
MISSING_ESSENTIAL=0

for essential in "${ESSENTIAL_COMMANDS[@]}"; do
    if [[ -f "$COMMANDS_DIR/$essential" ]]; then
        pass "Essential command exists: $essential"
    else
        fail "Missing essential command" "Expected: $essential"
        MISSING_ESSENTIAL=$((MISSING_ESSENTIAL + 1))
    fi
done

# Test 9: Check for duplicate command names in frontmatter (when present)
echo ""
echo "Test 9: Checking for duplicate command names..."
COMMAND_NAMES=()
DUPLICATES=0

if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            cmd_name=$(grep '^command:' "$cmd_file" 2>/dev/null | sed 's/command:[[:space:]]*//' | tr -d '\r' || true)

            # command frontmatter is optional; skip files without it
            [[ -z "$cmd_name" ]] && continue

            # Check if this command name already exists
            if [[ ${#COMMAND_NAMES[@]} -gt 0 ]] && [[ " ${COMMAND_NAMES[*]} " == *" ${cmd_name} "* ]]; then
                fail "Duplicate command name" "Command '$cmd_name' appears in multiple files"
                DUPLICATES=$((DUPLICATES + 1))
            else
                COMMAND_NAMES+=("$cmd_name")
            fi
        fi
    done

    if [[ $DUPLICATES -eq 0 ]]; then
        pass "No duplicate command names found"
        info "Unique commands: ${#COMMAND_NAMES[@]}"
    fi
fi

# Test 10: Codex compatibility scans the migrated command directory once
echo ""
echo "Test 10: Checking Codex compatibility command targets..."
CODEX_COMPAT_SCRIPT="$PROJECT_ROOT/scripts/test-codex-compat.sh"
ROOT_COMMAND_TARGET_COUNT=$(grep -Fc 'CODEX_INSTRUCTION_TARGETS="$CODEX_INSTRUCTION_TARGETS commands"' "$CODEX_COMPAT_SCRIPT" || true)

if [[ "$ROOT_COMMAND_TARGET_COUNT" -eq 1 ]] && ! grep -F '.claude/commands' "$CODEX_COMPAT_SCRIPT" >/dev/null; then
    pass "Codex compatibility scans commands/ exactly once"
else
    fail "Duplicate or stale Codex command target" "Expected one commands/ target and no .claude/commands target"
fi

# Summary
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "${BLUE}Test Summary${NC}"
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group command-registration "$group_status"

# Command compatibility redirects
group_tag="$$.command-compatibility-redirects.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-compatibility-redirects || exit 1
set +uo pipefail
# Test deterministic command compatibility redirects and their removal metadata.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "command compatibility redirects"

TABLE="$PROJECT_ROOT/config/command-compatibility.json"

semver_ge() {
  local current="$1" minimum="$2" current_part minimum_part index
  local old_ifs="$IFS" current_parts minimum_parts
  IFS='.' read -r -a current_parts <<< "$current"
  IFS='.' read -r -a minimum_parts <<< "$minimum"
  IFS="$old_ifs"
  for index in 0 1 2; do
    current_part="${current_parts[$index]:-0}"
    minimum_part="${minimum_parts[$index]:-0}"
    [[ "$current_part" =~ ^[0-9]+$ && "$minimum_part" =~ ^[0-9]+$ ]] || return 1
    (( current_part > minimum_part )) && return 0
    (( current_part < minimum_part )) && return 1
  done
  return 0
}

test_case "Compatibility table exists and parses"
if [[ -f "$TABLE" ]] && jq -e '.schema_version == 1 and (.entries | type == "array")' "$TABLE" >/dev/null; then
  test_pass
else
  test_fail "config/command-compatibility.json must define schema version 1"
fi

assert_compatibility_entry() {
  local command_name="$1" destination="$2" cost_mode="${3:-}"
  test_case "/octo:$command_name has one deterministic compatibility entry"
  if [[ ! -f "$TABLE" ]]; then
    test_fail "compatibility table is missing"
    return
  fi

  local count minimum_removal removal_version
  count="$(jq --arg command "$command_name" '[.entries[] | select(.command == $command)] | length' "$TABLE")"
  minimum_removal="$(jq -r '.minimum_removal_version // empty' "$TABLE")"
  removal_version="$(jq -r --arg command "$command_name" \
      '.entries[] | select(.command == $command) | .removal_version' "$TABLE")"
  if [[ "$count" -ne 1 ]]; then
    test_fail "expected one entry for $command_name, found $count"
  elif ! jq -e --arg command "$command_name" --arg destination "$destination" \
      '.entries[] | select(.command == $command) |
       .destination == $destination' "$TABLE" >/dev/null ||
       [[ -z "$minimum_removal" ]] || ! semver_ge "$removal_version" "$minimum_removal"; then
    test_fail "$command_name must target $destination and meet the shared removal-version floor"
  elif [[ -n "$cost_mode" ]] && ! jq -e --arg command "$command_name" --arg cost_mode "$cost_mode" \
      '.entries[] | select(.command == $command) | .arguments.cost_mode == $cost_mode' "$TABLE" >/dev/null; then
    test_fail "$command_name must preserve cost mode $cost_mode"
  else
    test_pass
  fi
}

assert_compatibility_entry "budget-mode" "model-config" "budget"
assert_compatibility_entry "standard-mode" "model-config" "standard"
assert_compatibility_entry "premium-mode" "model-config" "premium"
assert_compatibility_entry "octo" "auto"
assert_compatibility_entry "costs" "usage"

test_case "/octo:costs preserves the costs view argument"
if jq -e '.entries[] | select(.command == "costs") | .arguments.view == "costs"' "$TABLE" >/dev/null; then
  test_pass
else
  test_fail "costs must redirect to the costs view of usage"
fi

for mode in budget standard premium; do
  command_file="$PROJECT_ROOT/commands/${mode}-mode.md"
  test_case "/octo:${mode}-mode invokes the real model-config helper"
  if grep -Fq 'scripts/helpers/octo-model-config.sh' "$command_file" &&
     grep -Fq 'cost-mode' "$command_file" &&
     grep -Fq '/octo:model-config' "$command_file"; then
    test_pass
  else
    test_fail "${mode}-mode must preserve helper behavior and name /octo:model-config"
  fi
done

test_case "/octo:octo delegates to the registered auto command"
if grep -Fq 'commands/auto.md' "$PROJECT_ROOT/commands/octo.md" &&
   grep -Fq '/octo:auto' "$PROJECT_ROOT/commands/octo.md"; then
  test_pass
else
  test_fail "octo must remain a deterministic redirect to auto"
fi

test_case "Compatibility entries remain registered for v10"
unregistered=0
while IFS= read -r command_name; do
  if ! jq -e --arg path "./commands/${command_name}.md" '.commands | index($path)' \
      "$PROJECT_ROOT/.claude-plugin/plugin.json" >/dev/null; then
    printf 'unregistered compatibility command: %s\n' "$command_name"
    unregistered=$((unregistered + 1))
  fi
done < <(printf '%s\n' budget-mode standard-mode premium-mode octo costs)

if [[ "$unregistered" -eq 0 ]]; then
  test_pass
else
  test_fail "$unregistered compatibility command(s) are unregistered"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group command-compatibility-redirects "$group_status"

# Command meta prompt
group_tag="$$.command-meta-prompt.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-meta-prompt || exit 1
set +uo pipefail
# Tests for /octo:meta-prompt command file integrity
# Validates: file exists, frontmatter, skill reference, core techniques, registration
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "/octo:meta-prompt command file integrity"

CMD_FILE="$PROJECT_ROOT/commands/meta-prompt.md"
SKILL_FILE="$(resolve_claude_skill_path "skill-meta-prompt")"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. File exists ──────────────────────────────────────────────────
if [[ -f "$CMD_FILE" ]]; then
    pass "meta-prompt.md exists"
else
    fail "meta-prompt.md exists" "file not found at $CMD_FILE"
fi

# ── 2. YAML frontmatter uses 'command:' field ───────────────────────
if head -1 "$CMD_FILE" | grep -q "^---$"; then
    if grep -c "^command: meta-prompt" "$CMD_FILE" >/dev/null 2>&1; then
        pass "frontmatter has command: meta-prompt"
    else
        fail "frontmatter has command: meta-prompt" "missing or incorrect command field"
    fi
else
    fail "frontmatter has command: meta-prompt" "no YAML frontmatter found"
fi

# ── 3. Has description in frontmatter ────────────────────────────────
if grep -c "^description:" "$CMD_FILE" >/dev/null 2>&1; then
    pass "frontmatter has description"
else
    fail "frontmatter has description" "missing description field"
fi

# ── 4. References skill-meta-prompt ──────────────────────────────────
if grep -c "skill-meta-prompt" "$CMD_FILE" >/dev/null 2>&1; then
    pass "references skill-meta-prompt"
else
    fail "references skill-meta-prompt" "no reference to skill-meta-prompt found"
fi

# ── 5. Skill file exists ────────────────────────────────────────────
if [[ -f "$SKILL_FILE" ]]; then
    pass "skill-meta-prompt.md exists"
else
    fail "skill-meta-prompt.md exists" "referenced skill file not found"
fi

# ── 6. Contains core techniques ──────────────────────────────────────
if grep -c "Task Decomposition" "$CMD_FILE" >/dev/null 2>&1; then
    pass "core technique: Task Decomposition"
else
    fail "core technique: Task Decomposition" "missing from command file"
fi

if grep -c "Fresh Eyes" "$CMD_FILE" >/dev/null 2>&1; then
    pass "core technique: Fresh Eyes Review"
else
    fail "core technique: Fresh Eyes Review" "missing from command file"
fi

# ── 7. Registered in plugin.json ─────────────────────────────────────
if grep -c "meta-prompt.md" "$PLUGIN_JSON" >/dev/null 2>&1; then
    pass "registered in plugin.json"
else
    fail "registered in plugin.json" "meta-prompt.md not found in plugin.json"
fi
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group command-meta-prompt "$group_status"

# Command workflow efficiency
group_tag="$$.command-workflow-efficiency.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-workflow-efficiency || exit 1
set +uo pipefail
# Inert fixtures for the workflow efficiency changes.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Command and workflow efficiency"
test_case "completion, retries, metadata, usage, context, and convergence behavior"
if python3 -I - "$(cd "$SCRIPT_DIR/../.." && pwd)" <<'PY_EFFICIENCY'
"""Inert behavior regressions for workflow sampling, lookup, and waiting."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(sys.argv.pop(1))
LIB = ROOT / "scripts/lib"


def shell(script, *args, cwd=ROOT, timeout=12):
    """Run an inert shell fixture with a bounded timeout."""
    return subprocess.check_output(["bash", "-c", script, "bash", *(str(arg) for arg in args)],
                                   cwd=cwd, stderr=subprocess.PIPE, timeout=timeout).decode()


class EfficiencyTests(unittest.TestCase):
    def test_correction_completion_and_failure(self):
        """Notice fast worker completion without waiting for the progress cadence."""
        for rc in (0, 9):
            with tempfile.TemporaryDirectory() as tmp:
                script = f'''source "$1/workflows.sh"
RESULTS_DIR="$2"
log() {{ :; }}
tangle_normal_findings_summary() {{ echo finding; }}
tangle_correction_strategy_prompt() {{ :; }}
tangle_worktree_fingerprint() {{ echo same; }}
tangle_scope_contamination_summary() {{ :; }}
tangle_correction_identity_message() {{ :; }}
get_agent_model() {{ echo inert; }}
run_agent_sync() {{ sleep 0.15; echo partial; return {rc}; }}
OCTOPUS_TANGLE_CORRECTION_POLL_SECS=30
OCTOPUS_TANGLE_CORRECTION_STALL_WINDOW=1
start=$SECONDS
tangle_apply_review_corrections task context findings 1 inert || :
printf '%s\n' "$((SECONDS-start))" "$TANGLE_CORRECTION_STATUS"
cat "$TANGLE_CORRECTION_FILE"
'''
                out = shell(script, LIB, tmp)
                self.assertLess(int(out.splitlines()[0]), 4)
                self.assertIn("completed" if rc == 0 else "failed-no-progress", out)
                self.assertIn("partial", out)

    def test_retry_policy_and_inert_probe_loop(self):
        # Exercise the actual probe retry loop with file-backed inert captures.
        """Retry recoverable failures while preserving terminal-error behavior."""
        src = (LIB / "workflows.sh").read_text()
        start = src.index('    local auth_deadline=0')
        loop = src[start:src.index('    # Process output', start)]
        cases = [("ERROR: invalid API key", 1),
                 ("ERROR: API key revoked\nERROR: ECONNRESET", 1),
                 ("See auth/credentials.md, issue 401", 1),
                 ("ERROR: not logged in", 1),
                 ("ERROR: sandbox permission denied\nERROR: ECONNRESET", 1),
                 ("ERROR: HTTP 503 Service unavailable", 3),
                 ("ERROR: token refresh failed: connection timeout", 3),
                 ("ERROR: QUOTA_EXHAUSTED\nERROR: ECONNRESET", 1)]
        for diagnostic, expected in cases:
            with tempfile.TemporaryDirectory() as tmp:
                Path(tmp, "diagnostic").write_text(diagnostic)
                script = f'''source "$1/provider-failure.sh"
FIXTURE_TMP="$2"
run() {{
local agent_type=codex seat_timeout=100 max_auth_retries=2 auth_attempt=0 exit_code=0
local temp_input="$FIXTURE_TMP/in" raw_output="$FIXTURE_TMP/out" temp_output="$FIXTURE_TMP/copy" temp_errors="$FIXTURE_TMP/err"
local enhanced_prompt=x
local cmd_array=(inert)
local calls=0
log() {{ :; }}
sleep() {{ :; }}
octopus_capture_provider_output() {{ calls=$((calls+1)); cp "$FIXTURE_TMP/diagnostic" "$temp_errors"; : > "$raw_output"; return 1; }}
{loop}
echo "$calls"
}}
run
'''
                self.assertEqual(int(shell(script, LIB, tmp).strip()), expected, diagnostic)

    def test_workflows_can_be_sourced_by_basename(self):
        """Resolve workflow imports independently of the source path spelling."""
        output = shell('source workflows.sh; declare -F octopus_provider_failure_classify', cwd=LIB)
        self.assertEqual(output.strip(), 'octopus_provider_failure_classify')

    def test_large_diagnostics_preserve_pipefail_classification(self):
        """Consume large diagnostics without losing their classification to SIGPIPE."""
        for first, expected in [('ERROR: invalid API key', 'terminal'),
                                ('ERROR: ECONNRESET', 'retryable'),
                                ('ERROR: sandbox permission denied', 'other'),
                                ('RATE_LIMIT', 'terminal')]:
            script = '''set -o pipefail
source "$1/provider-failure.sh"
OCTOPUS_QUOTA_PATTERN=RATE_LIMIT
diagnostic="$2"
for ((i=0; i<20000; i++)); do diagnostic+=$'\\ncontext line'; done
octopus_provider_failure_classify codex "$diagnostic"
'''
            self.assertEqual(shell(script, LIB, first).strip(), expected)

    def test_stat_fallback_remains_size_sensitive(self):
        """Retain size sensitivity when both stat variants fail."""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, 'artifact'); path.write_text('first')
            script = '''source "$1/heartbeat.sh"
stat() { return 1; }
_octo_capture_file_signature "$2"
printf 'longer content' > "$2"
_octo_capture_file_signature "$2"
'''
            self.assertEqual([line.strip() for line in shell(script, LIB, path).splitlines()], ['5:unknown', '14:unknown'])

    def test_metadata_framing_and_freshness(self):
        """Preserve path framing and observe renames without reading file contents."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            names = ["space name", "line\nname", "unicode-雪", "deleted", "link", "broken", ".octo/runtime"]
            for name in names[:3]:
                (root / name).write_text("data")
            (root / "link").symlink_to("space name")
            (root / "broken").symlink_to("absent")
            paths = names + [names[0]]  # staged/unstaged duplicates stay framed
            def sample():
                """Collect the real metadata sampler output for the current fixture paths."""
                return subprocess.check_output(["python3", str(LIB / "worktree-metadata.py"), tmp],
                    input=b"\0".join(os.fsencode(n) for n in paths) + b"\0")
            expected = b""
            for n in paths:
                if n.startswith(".octo/"):
                    continue
                sig = "missing"
                if (root / n).exists():
                    st = (root / n).lstat()
                    sig = f"{st.st_size}:{st.st_mtime_ns // 1_000_000_000}"
                expected += b"path=" + os.fsencode(n) + b";" + sig.encode() + b"\n"
            self.assertEqual(sample(), expected)
            (root / names[0]).write_text("longer data")
            self.assertNotEqual(sample(), expected)
            (root / names[0]).rename(root / "renamed")
            self.assertIn(b"path=space name;missing", sample())
            stop = threading.Event()
            def rename_repeatedly():
                """Move the fixture path while the sampler observes concurrent changes."""
                while not stop.is_set():
                    (root / "renamed").rename(root / names[0])
                    (root / names[0]).rename(root / "renamed")
            worker = threading.Thread(target=rename_repeatedly)
            worker.start()
            try:
                for _ in range(4):
                    self.assertIn(b"path=space name;", sample())
            finally:
                stop.set()
                worker.join()
            # Sampling failures produce metadata sentinels, never file reads.
            code = f'''import io, runpy, sys, unittest.mock as m
sys.argv = ["sampler", {tmp!r}]
sys.stdin = m.Mock(buffer=io.BytesIO(b"space name\\0"))
with m.patch("os.path.exists", return_value=True), m.patch("os.lstat", side_effect=PermissionError):
 runpy.run_path({str(LIB / "worktree-metadata.py")!r}, run_name="__main__")
'''
            self.assertIn(b"0:unknown", subprocess.check_output(["python3", "-I", "-c", code]))

    def test_worktree_digest_matches_original_framing(self):
        """Match the original digest for staged, changed and unusual paths."""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp, "repo")
            repo.mkdir()
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
            shell('''set -o pipefail
source "$1/heartbeat.sh"
python3() { echo unexpected-python >&2; return 97; }
_octo_capture_worktree_fingerprint "$2"
''', LIB, repo)
            for name in ("changed", "deleted", "renamed", "space 雪", "line\nname"):
                (repo / name).write_text("before")
            subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
            (repo / "changed").write_text("after and longer")
            os.utime(repo / "changed", ns=(-500_000_000, -500_000_000))
            (repo / "deleted").unlink()
            (repo / "renamed").rename(repo / "destination")
            (repo / "untracked").write_text("new")
            (repo / ".octo").mkdir()
            (repo / ".octo/runtime").write_text("runtime")
            (repo / "broken").symlink_to("missing")
            baseline = Path(tmp, "old.sh")
            baseline.write_bytes((ROOT / "tests/fixtures/command-workflow-efficiency/metadata-reference.sh").read_bytes())
            before = shell('source "$1"; _octo_capture_worktree_fingerprint "$2"', baseline, repo)
            after = shell('source "$1/heartbeat.sh"; _octo_capture_worktree_fingerprint "$2"', LIB, repo)
            self.assertEqual(before, after)
            # Runtime-only writes must not change the digest.
            (repo / ".octo/runtime").write_text("runtime changed")
            self.assertEqual(after, shell('source "$1/heartbeat.sh"; _octo_capture_worktree_fingerprint "$2"', LIB, repo))

    def test_fractional_pre_epoch_metadata_matches_stat_and_shell_fallback(self):
        """Keep batch, original and no-Python digests equal across the epoch."""
        reference = ROOT / "tests/fixtures/command-workflow-efficiency/metadata-reference.sh"
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            subprocess.run(["git", "init", "-q", tmp], check=True)
            artifact = repo / "space 雪\nchanged"
            artifact.write_text("before")
            subprocess.run(["git", "-C", tmp, "add", "."], check=True)
            artifact.write_text("after and longer")
            (repo / "link").symlink_to(artifact.name)
            (repo / "broken").symlink_to("missing")
            (repo / ".octo").mkdir()
            (repo / ".octo/runtime").write_text("ignored")
            for ns in (-1_500_000_001, -1_000_000_000, -500_000_000, -1,
                       0, 500_000_000, 1_500_000_001):
                with self.subTest(mtime_ns=ns):
                    os.utime(artifact, ns=(ns, ns))
                    script = '''source "$1"
_octo_capture_worktree_fingerprint "$3"
source "$2/heartbeat.sh"
_octo_capture_worktree_fingerprint "$3"
command() {
    [[ "$*" != "-v python3" ]] || return 1
    builtin command "$@"
}
_octo_capture_worktree_fingerprint "$3"
'''
                    original, batch, fallback = shell(script, reference, LIB, repo).splitlines()
                    self.assertEqual(batch, original)
                    self.assertEqual(fallback, original)

    def test_ordinary_metadata_does_not_launch_stat(self):
        """Keep whole seconds and post-epoch fractions on the batch fast path."""
        with tempfile.TemporaryDirectory() as tmp:
            artifact = Path(tmp, "artifact")
            artifact.write_text("data")
            for ns in (-1_000_000_000, 0, 500_000_000):
                with self.subTest(mtime_ns=ns):
                    os.utime(artifact, ns=(ns, ns))
                    code = f'''import io, runpy, sys, unittest.mock as m
sys.argv = ["sampler", {tmp!r}]
sys.stdin = m.Mock(buffer=io.BytesIO(b"artifact\\0"))
with m.patch("subprocess.run", side_effect=AssertionError("unexpected stat subprocess")):
 runpy.run_path({str(LIB / "worktree-metadata.py")!r}, run_name="__main__")
'''
                    expected = f"path=artifact;4:{artifact.lstat().st_mtime_ns // 1_000_000_000}\n"
                    self.assertEqual(subprocess.check_output(["python3", "-I", "-c", code]).decode(), expected)

    def test_context_snapshot_is_per_call(self):
        """Reuse one tracked-file snapshot without hiding later index changes."""
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["git", "init", "-q", tmp], check=True)
            for i in range(6):
                p = Path(tmp, str(i), "target.sh")
                p.parent.mkdir()
                p.write_text("fixture")
            subprocess.run(["git", "-C", tmp, "add", "."], check=True)
            out = shell('''source "$1/workflows.sh"
PROJECT_ROOT="$2"
git() { echo "$*" >> "$PROJECT_ROOT/git-calls"; command git "$@"; }
tangle_build_repo_context_block "wrong/target.sh wrong/another.py"
''', LIB, tmp)
            self.assertIn("0/target.sh\n1/target.sh\n2/target.sh\n3/target.sh", out)
            calls = Path(tmp, "git-calls").read_text().splitlines()
            self.assertEqual(sum(line.endswith(" ls-files") for line in calls), 1)
            p = Path(tmp, "another.py")
            p.write_text("fixture")
            subprocess.run(["git", "-C", tmp, "add", "another.py"], check=True)
            out = shell('''source "$1/workflows.sh"; PROJECT_ROOT="$2"
tangle_resolve_repo_context_files "wrong/another.py"
''', LIB, tmp)
            self.assertEqual(out.strip(), "another.py")

    def test_usage_stream_matches_baseline(self):
        # Frozen v11.19.0 output fixtures also work without repository history.
        """Keep report bytes stable while streaming the synthetic usage log."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "usage").mkdir()
            (root / "results/run").mkdir(parents=True)
            records = [{"provider": "codex", "model": "gpt-6-astra", "tokens_in": 300000,
                        "tokens_out": 100, "skill": "test", "mcp_server": "fixture"},
                       {"provider": "agy", "tokens_in": 1}]
            (root / "usage/a.jsonl").write_text("\ninvalid\n" + "\n".join(json.dumps(r) for r in records * 1000))
            (root / "results/run/summary.json").write_text('{"workflow":"test","seats":[{"provider":"claude"}]}')
            env = dict(os.environ, OCTOPUS_MODEL_PRICING_FILE=str(ROOT / "config/model-pricing.tsv"))
            for fmt in ("json", "csv", "table"):
                for view in ("usage", "costs"):
                    args = ["--format", fmt, "--view", view, "--usage-dir", str(root / "usage"), "--results-dir", str(root / "results")]
                    old = (ROOT / "tests/fixtures/command-workflow-efficiency" / f"{view}.{fmt}").read_bytes()
                    new = subprocess.check_output(["bash", str(ROOT / "scripts/helpers/usage-report.sh"), *args], cwd=ROOT, env=env)
                    self.assertEqual(old, new)

    def test_usage_append_and_rotation_keep_open_file_semantics(self):
        """Read appended rows from the open file after its pathname rotates."""
        script = (ROOT / "scripts/helpers/usage-report.sh").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            usage = root / "usage"
            usage.mkdir()
            path = usage / "a.jsonl"
            path.write_text('{"provider":"codex","tokens_in":1}\n')
            body = script.split("python3 - <<'PYEOF'\n", 1)[1].rsplit("\nPYEOF", 1)[0]
            hook = f'''import builtins, os
original_open = builtins.open
target = {str(path)!r}
class RotateOnRead:
 def __init__(self, f): self.f = f; self.changed = False
 def __enter__(self): return self
 def __exit__(self, *args): self.f.close()
 def __iter__(self): return self
 def __next__(self):
  line = next(self.f)
  if not self.changed:
   self.changed = True
   with original_open(target, 'a') as out: out.write('{{"provider":"codex","tokens_in":2}}\\n')
   os.rename(target, target + '.rotated')
   with original_open(target, 'w') as out: out.write('{{"provider":"codex","tokens_in":999}}\\n')
  return line
def hooked_open(path, *args, **kwargs):
 f = original_open(path, *args, **kwargs)
 return RotateOnRead(f) if str(path) == target else f
builtins.open = hooked_open
'''
            env = dict(os.environ, _OCTOPUS_USAGE_DIR=str(usage),
                _OCTOPUS_RESULTS_DIR=str(root / "results"), _OCTOPUS_FORMAT="json",
                _OCTOPUS_VIEW="usage", _OCTOPUS_MODEL_PRICING_FILE=str(ROOT / "config/model-pricing.tsv"))
            output = subprocess.check_output(["python3", "-I", "-c", hook + body], cwd=ROOT, env=env)
        totals = json.loads(output)["totals"]
        self.assertEqual(totals["queries"], 2)
        self.assertEqual(totals["tokens_in"], 3)

    def test_yaml_wait_has_one_budget_and_keeps_required_workers(self):
        """Wait for required workers within one shared phase budget."""
        src = (LIB / "yaml-workflow.sh").read_text()
        start = src.index('    # Wait for remaining parallel agents')
        block = src[start:src.index('    # Result files land', start)]
        for completes_at, remaining in [(100, 0), (4, 2)]:
            out = shell(f'''run() {{
local pids=(12 13) phase_name=fixture task_group=fixture
RESULTS_DIR=/nonexistent TIMEOUT=6 OCTOPUS_CONVERGENCE_ENABLED=true
SECONDS=0
log() {{ :; }}
kill() {{ [[ "$1" == -0 ]] || exit 90; (( SECONDS < {completes_at} )); }}
sleep() {{ SECONDS=$((SECONDS + $1)); }}
check_convergence() {{ echo observed; return 0; }}
_yaml_wait_for_pids() {{ echo "remaining=$1"; }}
{block}
}}
run
''')
            self.assertEqual(out.count("observed"), 1)
            self.assertIn(f"remaining={remaining}", out)

    def test_explicit_convergence_files_and_cache(self):
        """Invalidate cached convergence only when the explicit inputs change."""
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp, "a space.md"), Path(tmp, "b\n雪.md")
            a.write_text("# Same\n")
            b.write_text("# Same\n")
            out = shell('''source "$1/similarity.sh"
OCTOPUS_CONVERGENCE_ENABLED=true
check_convergence "$2" "$3" || exit 1
jaccard_similarity() { echo recomputed >&2; return 99; }
check_convergence "$2" "$3" || exit 2
printf '# Different\n' > "$3"
check_convergence "$2" "$3" && exit 3
printf ok
''', LIB, a, b)
            self.assertEqual(out, "ok")


if __name__ == "__main__":
    unittest.main()
PY_EFFICIENCY
then
    test_pass
else
    test_fail "workflow efficiency regressions failed"
fi
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group command-workflow-efficiency "$group_status"

(( group_failures == 0 ))
