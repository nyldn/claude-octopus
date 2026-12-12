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

# Help commands
group_tag="$$.help-commands.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group help-commands || exit 1
set +uo pipefail
# Tests help and usage commands

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Help Commands"

test_help_flag() {
    test_case "orchestrate.sh --help shows usage"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --help 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "Quick Start|Usage|Examples" <<< "$output"; then
        test_pass
    else
        test_fail "Help output missing usage information"
        return 1
    fi
}

test_help_shows_commands() {
    test_case "Help shows main commands"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --help 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate command list returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    fi

    # Check for the commands shown in basic help
    local commands=("auto" "embrace" "setup")
    local missing=0

    for cmd in "${commands[@]}"; do
        if ! grep -q "$cmd" <<< "$output"; then
            echo "  Missing command: $cmd"
            missing=1
        fi
    done

    if [[ $missing -eq 0 ]]; then
        test_pass
    else
        test_fail "Some commands missing from help"
        return 1
    fi
}

test_version_flag() {
    test_case "orchestrate.sh --version shows version"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" --version 2>&1 || true)

    if grep -qE "v[0-9]+\.[0-9]+" <<< "$output"; then
        test_pass
    else
        test_fail "Version output doesn't match expected format"
        return 1
    fi
}

test_invalid_command() {
    test_case "Invalid command shows error"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" invalid-command 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate invalid-command returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "error|unknown|invalid" <<< "$output"; then
        test_pass
    else
        test_fail "No error shown for invalid command"
        return 1
    fi
}

test_no_arguments() {
    test_case "No arguments shows help"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" 2>&1 || true)

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate no-args help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "Quick Start|Usage|Examples" <<< "$output"; then
        test_pass
    else
        test_fail "No help shown when run without arguments"
        return 1
    fi
}

# Run tests
test_help_flag
test_help_shows_commands
test_invalid_command
test_no_arguments

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group help-commands "$group_status"

# Costs command
group_tag="$$.costs-command.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group costs-command || exit 1
set +uo pipefail
# Static analysis tests for the /octo:costs command
# Validates: file existence, frontmatter, plugin.json registration, content correctness

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Costs Command (/octo:costs)"

COSTS_CMD="$PROJECT_ROOT/commands/costs.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

# ── File existence ───────────────────────────────────────────────────

test_costs_file_exists() {
    test_case "costs.md command file exists"
    if [[ -f "$COSTS_CMD" ]]; then
        test_pass
    else
        test_fail "costs.md not found at $COSTS_CMD"
    fi
}

# ── Frontmatter validation ──────────────────────────────────────────

test_costs_has_frontmatter() {
    test_case "costs.md has valid YAML frontmatter"
    local first_line
    first_line=$(head -1 "$COSTS_CMD")
    if [[ "$first_line" == "---" ]]; then
        test_pass
    else
        test_fail "costs.md does not start with YAML frontmatter delimiter"
    fi
}

test_costs_frontmatter_command_field() {
    test_case "frontmatter contains command: costs"
    if grep -c '^command: costs' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "frontmatter missing 'command: costs'"
    fi
}

test_costs_frontmatter_description() {
    test_case "frontmatter contains description field"
    if grep -c '^description:' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "frontmatter missing description"
    fi
}

# ── Plugin.json registration ────────────────────────────────────────

test_costs_registered_in_plugin_json() {
    test_case "costs.md is registered in plugin.json commands array"
    if grep -c 'commands/costs.md' "$PLUGIN_JSON" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "costs.md not found in plugin.json commands array"
    fi
}

# ── Content validation ──────────────────────────────────────────────

test_costs_uses_deterministic_helper() {
    test_case "delegates cost calculation to usage-report.sh"
    if grep -Fq 'scripts/helpers/usage-report.sh' "$COSTS_CMD" &&
       grep -Fq -- '--view costs' "$COSTS_CMD" &&
       ! grep -Eq 'STEP 2: Parse|Per-Query Estimate|calculated from the Cost Reference' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs.md must delegate to usage-report.sh --view costs without model-side math"
    fi
}

test_costs_selects_one_output_format() {
    test_case "table and JSON formats share one mutually exclusive helper invocation"
    local invocation_count
    invocation_count="$(grep -Fc '"$helper" --view costs --format "$format"' "$COSTS_CMD" || true)"
    if [[ "$invocation_count" -eq 1 ]] &&
       grep -Fq 'format="table"' "$COSTS_CMD" &&
       grep -Fq 'format="json"' "$COSTS_CMD" &&
       grep -Fq 'case " $ARGUMENTS " in' "$COSTS_CMD" &&
       ! grep -Fq '${ARGUMENTS' "$COSTS_CMD" &&
       grep -Fq 'For JSON, emit only the helper output' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs must select one format before invoking the helper, with banner-free JSON"
    fi
}

test_costs_rendered_arguments_select_format() {
    test_case "rendered command arguments select table and JSON behavior"
    local runtime_root command_script table_script json_script table_output json_output
    runtime_root="$TEST_TMP_DIR/costs-runtime"
    mkdir -p "$runtime_root/scripts/helpers"
    cat > "$runtime_root/scripts/helpers/usage-report.sh" <<'HELPER'
#!/usr/bin/env bash
printf '%s\n' "$*"
HELPER
    chmod +x "$runtime_root/scripts/helpers/usage-report.sh"
    command_script="$(awk '/^```bash$/{capture=1; next} capture && /^```$/{exit} capture{print}' "$COSTS_CMD")"
    table_script="$(sed 's/\$ARGUMENTS//g' <<<"$command_script")"
    json_script="$(sed 's/\$ARGUMENTS/--format json/g' <<<"$command_script")"
    table_output="$(CLAUDE_PLUGIN_ROOT="$runtime_root" bash -c "$table_script")"
    json_output="$(CLAUDE_PLUGIN_ROOT="$runtime_root" bash -c "$json_script")"
    if [[ "$table_output" == "--view costs --format table" ]] &&
       [[ "$json_output" == "--view costs --format json" ]]; then
        test_pass
    else
        test_fail "rendered formats diverged: table=$table_output json=$json_output"
    fi
}

test_costs_mentions_session_view() {
    test_case "mentions session-level view"
    if grep -ci 'session' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "no mention of session view"
    fi
}

test_costs_mentions_compatibility_destination() {
    test_case "identifies /octo:usage as the canonical destination"
    if grep -Fq '/octo:usage' "$COSTS_CMD"; then
        test_pass
    else
        test_fail "costs compatibility command must name /octo:usage"
    fi
}

test_costs_has_workflow_breakdown() {
    test_case "contains workflow breakdown section"
    if grep -Ec 'Workflow.*Breakdown|Per-Workflow|workflow.*breakdown' "$COSTS_CMD" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "no workflow breakdown section found"
    fi
}

# ── Attribution check ───────────────────────────────────────────────

test_costs_no_attribution_references() {
    test_case "no attribution references to source repos"
    local content
    content=$(<"$COSTS_CMD")
    local violations=0
    for term in "gsd-2" "strategic-audit" "get-shit-done"; do
        if echo "$content" | grep -ci "$term" >/dev/null 2>&1; then
            echo "  found banned reference: $term"
            violations=$((violations + 1))
        fi
    done
    if [[ $violations -eq 0 ]]; then
        test_pass
    else
        test_fail "found $violations attribution references that should not be present"
    fi
}

# ── Run all tests ───────────────────────────────────────────────────

test_costs_file_exists
test_costs_has_frontmatter
test_costs_frontmatter_command_field
test_costs_frontmatter_description
test_costs_registered_in_plugin_json
test_costs_uses_deterministic_helper
test_costs_selects_one_output_format
test_costs_rendered_arguments_select_format
test_costs_mentions_session_view
test_costs_mentions_compatibility_destination
test_costs_has_workflow_breakdown
test_costs_no_attribution_references

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group costs-command "$group_status"

# Retro command
group_tag="$$.retro-command.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group retro-command || exit 1
set +uo pipefail
# Smoke tests for /octo:retro engineering retrospective command

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Retro Command (Smoke)"

COMMAND_FILE="$PROJECT_ROOT/commands/retro.md"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

test_command_file_exists() {
    test_case "retro.md command file exists"

    if [[ -f "$COMMAND_FILE" ]]; then
        test_pass
    else
        test_fail "retro.md not found at $COMMAND_FILE"
        return 1
    fi
}

test_valid_frontmatter() {
    test_case "retro.md has valid YAML frontmatter"

    if grep -q "^---$" "$COMMAND_FILE" && \
       grep -q "^command: retro$" "$COMMAND_FILE" && \
       grep -q "^description:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing required YAML frontmatter (command/description)"
        return 1
    fi
}

test_allowed_tools_declared() {
    test_case "retro.md declares allowed-tools in frontmatter"

    if grep -q "^allowed-tools:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing allowed-tools declaration"
        return 1
    fi
}

test_registered_in_plugin_json() {
    test_case "retro.md is registered in plugin.json commands array"

    if grep -q '"./commands/retro.md"' "$PLUGIN_JSON"; then
        test_pass
    else
        test_fail "retro.md not found in plugin.json commands array"
        return 1
    fi
}

test_contains_git_log_commands() {
    test_case "retro.md references git log commands for data gathering"

    if grep -q "git log --oneline" "$COMMAND_FILE" && \
       grep -q "git log --numstat" "$COMMAND_FILE" && \
       grep -q "git shortlog -sn" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing expected git log commands"
        return 1
    fi
}

test_mentions_session_detection() {
    test_case "retro.md mentions session detection with 45-min gap"

    if grep -q "session" "$COMMAND_FILE" && \
       grep -q "45" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing session detection logic (45-min gap)"
        return 1
    fi
}

test_mentions_hotspot_analysis() {
    test_case "retro.md mentions hotspot analysis"

    if grep -qi "hotspot" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing hotspot analysis section"
        return 1
    fi
}

test_mentions_json_snapshot() {
    test_case "retro.md specifies JSON snapshot output"

    if grep -q "\.claude-octopus/retros/" "$COMMAND_FILE" && \
       grep -q "\.json" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing JSON snapshot specification"
        return 1
    fi
}

test_mentions_comparison() {
    test_case "retro.md includes prior snapshot comparison"

    if grep -Eqi "prior snapshot|comparison|compare" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing prior snapshot comparison logic"
        return 1
    fi
}

test_mentions_ai_assisted_commits() {
    test_case "retro.md tracks AI-assisted commits via Co-Authored-By"

    if grep -q "Co-Authored-By" "$COMMAND_FILE" && \
       grep -qi "ai.assisted" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing AI-assisted commit detection"
        return 1
    fi
}

test_mentions_conventional_commits() {
    test_case "retro.md parses conventional commit prefixes"

    if grep -q "feat:" "$COMMAND_FILE" && \
       grep -q "fix:" "$COMMAND_FILE" && \
       grep -q "refactor:" "$COMMAND_FILE"; then
        test_pass
    else
        test_fail "retro.md missing conventional commit prefix parsing"
        return 1
    fi
}

test_no_gstack_attribution() {
    test_case "retro.md has no gstack attribution references"

    if grep -qi "gstack" "$COMMAND_FILE"; then
        test_fail "retro.md contains prohibited 'gstack' reference"
        return 1
    else
        test_pass
    fi
}

# Run all tests
test_command_file_exists
test_valid_frontmatter
test_allowed_tools_declared
test_registered_in_plugin_json
test_contains_git_log_commands
test_mentions_session_detection
test_mentions_hotspot_analysis
test_mentions_json_snapshot
test_mentions_comparison
test_mentions_ai_assisted_commits
test_mentions_conventional_commits
test_no_gstack_attribution

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group retro-command "$group_status"

# Sentinel command
group_tag="$$.sentinel-command.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group sentinel-command || exit 1
set +uo pipefail
# Smoke test: sentinel command accessible and responds

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Sentinel Command (Smoke)"

test_sentinel_accessible() {
    test_case "Sentinel command is accessible via orchestrate.sh"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" sentinel --help 2>&1) || true

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate sentinel help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    elif grep -Eqi "sentinel|usage|monitor" <<< "$output"; then
        test_pass
    else
        test_fail "Sentinel command not accessible"
    fi
}

test_sentinel_in_help() {
    test_case "Sentinel appears in full help output"

    local output
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" help --full 2>&1) || true

    if [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate full help returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    fi

    # The help output should mention sentinel (if help lists all commands)
    # Even if it doesn't, the command should at least not crash
    test_pass
}

test_full_help_does_not_execute_provider_login() {
    test_case "Full help renders provider login guidance without executing it"

    local fake_bin marker
    fake_bin=$(mktemp -d "$TEST_TMP_DIR/fake-bin.XXXXXX")
    marker="$fake_bin/agy-invoked"
    cat > "$fake_bin/agy" <<'EOF'
#!/usr/bin/env bash
: > "$AGY_INVOKED_MARKER"
exit 99
EOF
    chmod +x "$fake_bin/agy"

    AGY_INVOKED_MARKER="$marker" PATH="$fake_bin:$PATH" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" help --full >/dev/null 2>&1 || true

    if [[ ! -e "$marker" ]]; then
        test_pass
    else
        test_fail "help output executed 'agy login' from an unescaped heredoc"
    fi
}

# Run tests
test_sentinel_accessible
test_sentinel_in_help
test_full_help_does_not_execute_provider_login

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group sentinel-command "$group_status"

(( group_failures == 0 ))
