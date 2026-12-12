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

# Fleet dispatch guard
group_tag="$$.fleet-dispatch-guard.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group fleet-dispatch-guard || exit 1
set +uo pipefail
# Ensures every parallel spawn_agent call site is wrapped with fleet_dispatch_begin/end.
# Prevents regression of issue #289 / #288: Agent Teams dispatch silently drops results
# when orchestrate.sh runs as a Bash tool subprocess.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Fleet Dispatch Guard"

# Files that contain parallel spawn_agent calls and must have fleet_dispatch_begin/end
FLEET_FILES=(
    "scripts/lib/workflows.sh"
    "scripts/lib/review.sh"
    "scripts/lib/yaml-workflow.sh"
)

test_fleet_guard_present() {
    test_case "fleet_dispatch_begin/end present in all parallel spawn files"
    local failed=0
    for rel in "${FLEET_FILES[@]}"; do
        local f="$PROJECT_ROOT/$rel"
        if ! grep -q "fleet_dispatch_begin" "$f" 2>/dev/null; then
            echo "  MISSING fleet_dispatch_begin in: $rel"
            failed=1
        fi
        if ! grep -q "fleet_dispatch_end" "$f" 2>/dev/null; then
            echo "  MISSING fleet_dispatch_end in: $rel"
            failed=1
        fi
    done
    [[ $failed -eq 0 ]] && test_pass || test_fail "One or more fleet dispatch sites are missing guards"
}

test_no_bare_force_legacy_export() {
    test_case "No raw OCTOPUS_FORCE_LEGACY_DISPATCH exports outside agent-sync.sh"
    local found
    found=$(grep -rn "export OCTOPUS_FORCE_LEGACY_DISPATCH" "$PROJECT_ROOT/scripts" \
        --include="*.sh" | grep -v "scripts/lib/agent-sync.sh" || true)
    if [[ -z "$found" ]]; then
        test_pass
    else
        test_fail "Raw export of OCTOPUS_FORCE_LEGACY_DISPATCH found (use fleet_dispatch_begin instead):
$found"
    fi
}

test_hooks_json_matchers() {
    test_case "Every hook block in hooks/claude-hooks.json has a matcher"
    local hooks_json="$PROJECT_ROOT/hooks/claude-hooks.json"
    if [[ ! -f "$hooks_json" ]]; then
        test_fail "hooks.json not found"
        return 1
    fi
    if ! python3 -m json.tool "$hooks_json" > /dev/null 2>&1; then
        test_fail "hooks.json is not valid JSON"
        return 1
    fi
    # Extract all hook-block objects and check each has "matcher"
    local missing
    missing=$(python3 - "$hooks_json" <<'EOF'
import json, sys
data = json.load(open(sys.argv[1]))
bad = []
for event, blocks in data.items():
    if not isinstance(blocks, list):
        continue
    for i, block in enumerate(blocks):
        if isinstance(block, dict) and "matcher" not in block:
            bad.append(f"{event}[{i}]")
if bad:
    print("Missing matcher in: " + ", ".join(bad))
    sys.exit(1)
EOF
)
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "$missing"
    fi
}

test_provider_pid_capture() {
    test_case "Parallel workflow waits track provider PIDs, not wrapper PIDs"

    local failed=0
    local pid_capture_files=(
        "scripts/lib/workflows.sh"
        "scripts/lib/yaml-workflow.sh"
        "scripts/lib/agent-utils.sh"
        "scripts/lib/parallel.sh"
        "scripts/lib/auto-route.sh"
        "scripts/async-tmux-features.sh"
    )
    local pid_capture_paths=()
    local rel
    for rel in "${pid_capture_files[@]}"; do
        pid_capture_paths+=("$PROJECT_ROOT/$rel")
    done

    if ! grep -q '^spawn_agent_capture_pid()' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
        echo "  MISSING spawn_agent_capture_pid helper in scripts/lib/spawn.sh"
        failed=1
    fi

    if ! sed -n '/^tangle_spawn_subtask()/,/^}/p' "$PROJECT_ROOT/scripts/lib/workflows.sh" | grep -q 'spawn_agent_capture_pid'; then
        echo "  MISSING provider PID capture in tangle_spawn_subtask"
        failed=1
    fi

    for rel in "${pid_capture_files[@]}"; do
        if ! grep -qE 'spawn_agent_capture_pid|tangle_spawn_subtask' "$PROJECT_ROOT/$rel"; then
            echo "  MISSING provider PID capture in: $rel"
            failed=1
        fi
    done

    local wrapper_tracking
    wrapper_tracking=$(
        {
            grep -RnE 'pids[^=]*[+]?=.*\$!' \
                "${pid_capture_paths[@]}" 2>/dev/null || true
            awk '
                /pid=\$!/ { pending=NR; line=$0; next }
                pending && NR <= pending + 5 && /pids/ { print FILENAME ":" pending ":" line " ... " $0; pending=0 }
                pending && NR > pending + 5 { pending=0 }
            ' "${pid_capture_paths[@]}" 2>/dev/null || true
            grep -RnE 'pid=\$\(spawn_agent[[:space:]]' \
                "${pid_capture_paths[@]}" 2>/dev/null || true
        } | sed '/^$/d'
    )
    if [[ -n "$wrapper_tracking" ]]; then
        echo "  Found wrapper PID tracking:"
        echo "$wrapper_tracking"
        failed=1
    fi

    [[ $failed -eq 0 ]] && test_pass || test_fail "Parallel workflow code still risks tracking short-lived spawn_agent wrapper PIDs"
}

test_fleet_guard_present
test_no_bare_force_legacy_export
test_hooks_json_matchers
test_provider_pid_capture

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group fleet-dispatch-guard "$group_status"

# Dry run all
group_tag="$$.dry-run-all.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group dry-run-all || exit 1
set +uo pipefail
# Tests dry-run mode for all commands

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Dry Run Mode"

test_probe_dry_run() {
    test_case "probe -n executes without errors"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test prompt" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "probe dry-run failed with exit code $exit_code"
        return 1
    fi
}

test_grasp_dry_run() {
    test_case "grasp -n executes without errors"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n grasp "test prompt" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "grasp dry-run failed with exit code $exit_code"
        return 1
    fi
}

test_tangle_dry_run() {
    test_case "tangle -n executes without errors"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test prompt" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "tangle dry-run failed with exit code $exit_code"
        return 1
    fi
}

test_ink_dry_run() {
    test_case "ink -n executes without errors"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n ink "test prompt" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "ink dry-run failed with exit code $exit_code"
        return 1
    fi
}

test_embrace_dry_run() {
    test_case "embrace -n executes without errors"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n embrace "test prompt" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "embrace dry-run failed with exit code $exit_code"
        return 1
    fi
}

test_dry_run_no_api_calls() {
    test_case "Dry run doesn't make actual API calls"

    # Verify -n flag output contains dry-run indicators
    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "dry-run|would" <<< "$output"; then
        test_pass
    else
        test_fail "Dry-run output missing expected indicators"
        return 1
    fi
}

# Run all tests
test_probe_dry_run
test_grasp_dry_run
test_tangle_dry_run
test_ink_dry_run
test_embrace_dry_run
test_dry_run_no_api_calls

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group dry-run-all "$group_status"

(( group_failures == 0 ))
