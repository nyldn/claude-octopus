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

# Council command
group_tag="$$.council-command.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group council-command || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Council Command Smoke"

_is_macos_empty_orchestrate_output() {
    [[ "$(uname)" == "Darwin" && -z "${1:-}" ]]
}

test_council_help_shows_budget_flag() {
    test_case "council --help shows max-cost flag"

    local output
    output="$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --help 2>&1 || true)"

    if _is_macos_empty_orchestrate_output "$output"; then
        test_skip "orchestrate help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -q -- "--max-cost" <<< "$output"; then
        test_pass
    else
        test_fail "help output missing --max-cost: $output"
        return 1
    fi
}

test_council_dry_run_via_orchestrate_writes_summary() {
    test_case "council dry-run via orchestrate writes summary JSON"

    local tmp_dir
    tmp_dir="$(mktemp -d "$TEST_TMP_DIR/council-smoke.XXXXXX")"

    local run_output exit_code=0
    run_output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --dry-run --output-dir "$tmp_dir" "Should we use Redis?" 2>&1) || exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        if _is_macos_empty_orchestrate_output "$run_output"; then
            test_skip "orchestrate dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
            return 0
        fi
        test_fail "council dry-run failed with exit $exit_code: $run_output"
        return 1
    fi

    local summary
    summary="$(find "$tmp_dir" -name summary.json -type f | head -1)"
    [[ -n "$summary" ]] || { test_fail "summary.json not written"; return 1; }

    if jq -e '.command == "council" and .status == "dry-run" and .depth == "standard"' "$summary" >/dev/null; then
        test_pass
    else
        test_fail "summary JSON contract mismatch"
        return 1
    fi
}

test_council_fixture_is_test_only_and_recorded() {
    test_case "council fixture env is recorded in summary"

    local tmp_dir
    tmp_dir="$(mktemp -d "$TEST_TMP_DIR/council-fixture.XXXXXX")"

    local run_output exit_code=0
    run_output=$(OCTOPUS_COUNCIL_FIXTURE=critical-veto \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" council --dry-run --output-dir "$tmp_dir" "Ship this without tests" 2>&1) || exit_code=$?
    if [[ $exit_code -ne 0 ]]; then
        if _is_macos_empty_orchestrate_output "$run_output"; then
            test_skip "orchestrate fixture dry-run returned empty output on macOS CI shell; command smoke is covered on ubuntu"
            return 0
        fi
        test_fail "council fixture dry-run failed with exit $exit_code: $run_output"
        return 1
    fi

    local summary
    summary="$(find "$tmp_dir" -name summary.json -type f | head -1)"
    [[ -n "$summary" ]] || { test_fail "summary.json not written"; return 1; }

    if jq -e '.fixture == "critical-veto" and .veto.triggered == true and .veto.severity == "critical"' "$summary" >/dev/null; then
        test_pass
    else
        test_fail "fixture mode or veto path not recorded"
        return 1
    fi
}

test_council_help_shows_budget_flag
test_council_dry_run_via_orchestrate_writes_summary
test_council_fixture_is_test_only_and_recorded
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group council-command "$group_status"

# Debate skill
group_tag="$$.debate-skill.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group debate-skill || exit 1
set +uo pipefail
# Test suite for AI Debate Hub integration
# Verifies skill-debate.md, command routing, attribution, and version consistency

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "AI Debate Hub Integration"

debate_skill_file() {
    if [[ -f "$PROJECT_ROOT/.claude/skills/skill-debate.md" ]]; then
        printf '%s\n' "$PROJECT_ROOT/.claude/skills/skill-debate.md"
    else
        printf '%s\n' "$PROJECT_ROOT/.claude/skills/skill-debate/SKILL.md"
    fi
}

test_debate_skill_exists() {
    test_case "Debate skill exists"

    local skill_file
    skill_file=$(debate_skill_file)

    if [[ -f "$skill_file" ]]; then
        test_pass
    else
        test_fail "skill-debate skill not found at $skill_file"
        return 1
    fi
}

test_skill_has_frontmatter() {
    test_case "skill-debate has YAML frontmatter"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "^---$" "$skill_file" && \
       grep -q "^name: skill-debate$" "$skill_file" && \
       grep -q "^description:" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing required YAML frontmatter"
        return 1
    fi
}

test_skill_has_attribution() {
    test_case "skill-debate includes wolverin0 attribution"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "wolverin0" "$skill_file" && \
       grep -q "https://github.com/wolverin0/claude-skills" "$skill_file"; then
        test_pass
    else
        test_fail "Missing attribution to wolverin0"
        return 1
    fi
}

test_plugin_json_includes_debate() {
    test_case "plugin.json includes debate skill"

    local plugin_file="$PROJECT_ROOT/.claude-plugin/plugin.json"

    if grep -q "skill-debate" "$plugin_file"; then
        test_pass
    else
        test_fail "plugin.json missing debate skill reference"
        return 1
    fi
}

test_debate_skill_content() {
    test_case "skill-debate contains expected content"

    local skill_file
    skill_file=$(debate_skill_file)

    if [[ ! -f "$skill_file" ]]; then
        test_fail "skill-debate skill not found"
        return 1
    fi

    if grep -q "Debate" "$skill_file" && \
       grep -q "Antigravity" "$skill_file" && \
       grep -q "Codex" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing expected content"
        return 1
    fi
}

test_debate_has_quality_gates() {
    test_case "skill-debate includes quality gates (merged from integration)"

    local skill_file
    skill_file=$(debate_skill_file)

    if grep -q "Quality Gates" "$skill_file" && \
       grep -q "Cost Tracking" "$skill_file"; then
        test_pass
    else
        test_fail "skill-debate missing quality gates or cost tracking sections"
        return 1
    fi
}

test_debate_command_routing() {
    test_case "Debate command routing exists in orchestrate.sh"

    local orch="$PROJECT_ROOT/scripts/orchestrate.sh"
    local libs="$PROJECT_ROOT/scripts/lib/*.sh"

    if grep -rq "debate|deliberate|consensus)" $orch $libs && \
       grep -rq "wolverin0" $orch $libs; then
        test_pass
    else
        test_fail "orchestrate.sh/lib missing debate command routing or attribution"
        return 1
    fi
}

test_readme_attribution() {
    test_case "README.md includes AI Debate Hub attribution"

    local readme="$PROJECT_ROOT/README.md"

    if grep -q "wolverin0" "$readme" && \
       grep -q "AI Debate Hub" "$readme" && \
       grep -q "https://github.com/wolverin0/claude-skills" "$readme"; then
        test_pass
    else
        test_fail "README.md missing AI Debate Hub attribution"
        return 1
    fi
}

test_changelog_attribution() {
    test_case "CHANGELOG.md has version entries"

    local changelog="$PROJECT_ROOT/CHANGELOG.md"

    if [[ -f "$changelog" ]] && grep -q '\[8\.' "$changelog"; then
        test_pass
    else
        test_fail "CHANGELOG.md missing or has no version entries"
        return 1
    fi
}

test_version_consistency() {
    test_case "Version consistency across all files"

    local plugin_json="$PROJECT_ROOT/.claude-plugin/plugin.json"
    local package_json="$PROJECT_ROOT/package.json"
    local marketplace_json="$PROJECT_ROOT/.claude-plugin/marketplace.json"

    local plugin_version
    plugin_version=$(grep '"version"' "$plugin_json" | head -1 | sed 's/.*"version": *"\([^"]*\)".*/\1/')
    local package_version
    package_version=$(grep '"version"' "$package_json" | head -1 | sed 's/.*"version": *"\([^"]*\)".*/\1/')

    if ! command -v jq >/dev/null 2>&1; then
        test_fail "jq is required to parse marketplace.json"
        return 1
    fi

    local marketplace_version
    if ! marketplace_version=$(jq -r '.plugins[] | select(.name == "octo") | .version // empty' "$marketplace_json"); then
        test_fail "Unable to parse octo version from marketplace.json"
        return 1
    fi

    if [[ "$plugin_version" == "$package_version" ]] && \
       [[ "$package_version" == "$marketplace_version" ]]; then
        test_pass
    else
        test_fail "Version mismatch: plugin=$plugin_version, package=$package_version, marketplace=$marketplace_version"
        return 1
    fi
}

# Run all tests
test_debate_skill_exists
test_skill_has_frontmatter
test_skill_has_attribution
test_plugin_json_includes_debate
test_debate_skill_content
test_debate_has_quality_gates
test_debate_command_routing
test_readme_attribution
test_changelog_attribution
test_version_consistency

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group debate-skill "$group_status"

(( group_failures == 0 ))
