#!/usr/bin/env bash

set -euo pipefail

SUITE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SUITE_DIR="${SUITE_FILE%/*}"

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    python3 -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, skip_s, tag, self_s = sys.argv[1:6]
root = int(root_s) if root_s.isdigit() else 0
skip_root = skip_s == "1"
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C5_SECTION_TAG={tag}".encode() if tag else b""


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


_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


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
    if root > 1 and not skip_root and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and not skip_root and root != self_pid and not procs:
        # ps/proc unavailable: still target the known worker PID directly.
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        if skip_root and pid == root:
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

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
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

# Keep the framework counters in the supervisor. Each section starts a fresh
# Bash with its own fixtures and writes its results before its EXIT trap runs.
if [[ "${1:-}" != --section ]]; then
    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1
    TEST_TMP_DIR="$(mktemp -d "$temp_base/octopus-merged.XXXXXXXX")"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    section_pid=
    section_tag=
    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            kill -TERM "$target" 2>/dev/null || :
            _section_signal_tree term "$target" 0 "$tag" || :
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
        _section_signal_tree kill "${target:-0}" 0 "$tag" || :
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=
        section_tag=
    }

    cleanup_suite() {
        trap '' INT TERM HUP
        stop_section
        cleanup_test_environment
    }

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0
        local total passed failed skipped kind detail
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Stay in the caller's process group so SIGKILL to the caller stops workers.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=
        stop_section

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
            return
        fi

        {
            read -r total passed failed skipped
            TESTS_TOTAL=$((TESTS_TOTAL + total))
            TESTS_PASSED=$((TESTS_PASSED + passed))
            TESTS_FAILED=$((TESTS_FAILED + failed))
            TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
            while IFS= read -r -d '' kind && IFS= read -r -d '' detail; do
                case "$kind" in
                    failed) FAILED_TESTS+=("$detail") ;;
                    skipped) SKIPPED_TESTS+=("$detail") ;;
                esac
            done
        } < "$section/results"
    }

    trap cleanup_suite EXIT
    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section
        cleanup_test_environment
        trap - EXIT "$sig"
        kill -"$sig" $$
    }
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    test_suite "probe compact synthesis fallback"
    run_section probe-compact-synthesis
    run_section probe-synthesis-repair

    test_summary
    exit
fi

_section_interrupt() {
    local sig="$1" sig_num=15
    trap '' INT TERM HUP
    case "$sig" in
        HUP) sig_num=1 ;;
        INT) sig_num=2 ;;
        TERM) sig_num=15 ;;
    esac
    _section_signal_tree kill "$$" 1 "${OCTO_C5_SECTION_TAG:-}" || :
    trap - EXIT INT TERM HUP
    kill -"$sig" "$$" 2>/dev/null || :
    exit $((128 + sig_num))
}
# INT is inert when launched in the background without job control; SIGINT
# teardown arrives via the supervisor's TERM signal.
trap '_section_interrupt INT' INT
trap '_section_interrupt TERM' TERM
trap '_section_interrupt HUP' HUP

SECTION_NAME="$2"
SECTION_DIR="$3"
shift 3
export HOME="$SECTION_DIR/home"
export TMPDIR="$SECTION_DIR/tmp"
export WORKSPACE_DIR="$SECTION_DIR/workspace"
export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
export PYTHONDONTWRITEBYTECODE=1
TEST_TMP_DIR="$SECTION_DIR/fixtures"
# shellcheck source=tests/helpers/test-framework.sh
source "$SUITE_DIR/../helpers/test-framework.sh"

case "$SECTION_NAME" in
probe-compact-synthesis)
# Regression checks for compact probe synthesis fallback.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HEURISTICS="$PROJECT_ROOT/scripts/lib/heuristics.sh"
RESEARCH_EVIDENCE="$PROJECT_ROOT/scripts/lib/research-evidence.sh"

# shellcheck source=/dev/null


test_case "heuristics.sh has valid bash syntax"
if bash -n "$HEURISTICS" 2>/dev/null; then
    test_pass
else
    test_fail "syntax error in heuristics.sh"
fi

# shellcheck source=/dev/null
source "$HEURISTICS"
# shellcheck source=/dev/null
source "$RESEARCH_EVIDENCE"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
OCTOPUS_RESEARCH_ROOT="$TEST_ROOT/research-runs"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR"

log() { :; }
enhanced_error() { return 1; }
get_cache_key() { echo "cache-key"; }
CACHE_WRITES="$TEST_ROOT/cache-writes"
save_to_cache() { printf '%s\n' "$2" >> "$CACHE_WRITES"; }
guard_output() { :; }
run_agent_sync() { return 1; }

make_payload() {
    local token="$1"
    local count="$2"
    local i
    for i in $(seq 1 "$count"); do
        printf '%s line %04d: detailed probe finding with src/app/page.tsx and concrete notes\n' "$token" "$i"
    done
}

task_group="compact"
success_a="$RESULTS_DIR/codex-probe-${task_group}-0.md"
success_b="$RESULTS_DIR/claude-sonnet-probe-${task_group}-1.md"
failed="$RESULTS_DIR/gemini-probe-${task_group}-2.md"

{
    echo "# Agent: codex"
    echo "# Phase: probe"
    echo ""
    echo "## Output"
    make_payload "CODEX_RAW" 180
    echo "RAW_TAIL_SHOULD_NOT_APPEAR"
    echo ""
    echo "## Status: SUCCESS"
} > "$success_a"

{
    echo "# Agent: claude-sonnet"
    echo "# Phase: probe"
    echo ""
    echo "## Output"
    echo "[Auto-synthesis failed - raw findings below]"
    make_payload "SONNET_RAW" 60
    echo ""
    echo "## Status: SUCCESS"
} > "$success_b"

{
    echo "# Agent: gemini"
    echo "# Phase: probe"
    echo "## Status: FAILED (exit code: 1)"
} > "$failed"

# shellcheck disable=SC2034
OCTOPUS_PROBE_SYNTHESIS_FILE_CHARS=900
# shellcheck disable=SC2034
OCTOPUS_PROBE_SYNTHESIS_CONTEXT_CHARS=4200

test_case "compact probe context is bounded and sanitizes failed synthesis markers"
context="$(build_probe_synthesis_context "$task_group")"
if [[ ${#context} -le 5200 ]] && \
   [[ "$context" == *"## Source: codex-probe-${task_group}-0.md"* ]] && \
   [[ "$context" == *"## Source: claude-sonnet-probe-${task_group}-1.md"* ]] && \
   [[ "$context" == *"truncated by probe synthesis context"* ]] && \
   [[ "$context" == *"Prior auto-synthesis failed; raw fallback omitted"* ]] && \
   [[ "$context" != *"[Auto-synthesis failed - raw findings below]"* ]] && \
   [[ "$context" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]] && \
   [[ "$context" != *"gemini-probe-${task_group}-2.md"* ]]; then
    test_pass
else
    test_fail "compact probe context did not stay bounded/sanitized"
fi

test_case "synthesis provider failure writes compact fallback, not raw dump"
if synthesize_probe_results "$task_group" "Audit local templates" 2 >/dev/null 2>&1; then
    synthesis_file="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    synthesis_content="$(cat "$synthesis_file")"
    if [[ "$synthesis_content" == *"Automated probe synthesis unavailable."* ]] && \
       [[ "$synthesis_content" == *"Raw provider artifacts remain available"* ]] && \
       [[ "$synthesis_content" != *"[Auto-synthesis failed - raw findings below]"* ]] && \
       [[ "$synthesis_content" != *"CODEX_RAW"* ]] && \
       [[ "$synthesis_content" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
        test_pass
    else
        test_fail "probe fallback propagated raw artifacts"
    fi
else
    test_fail "synthesize_probe_results returned non-zero in compact fallback scenario"
fi

test_case "compact fallback synthesis is never written to the probe cache"
if [[ ! -s "$CACHE_WRITES" ]]; then
    test_pass
else
    test_fail "compact fallback was cached: $(cat "$CACHE_WRITES")"
fi

test_case "successful synthesis is still written to the probe cache"
cache_verdict=$(
    (
        rm -f "$CACHE_WRITES"
        _aggregate_pick_synth_agent() { echo "claude-sonnet"; }
        run_agent_sync() { printf '%s\n' 'Synthesized findings. [inference]'; }
        synthesize_probe_results "$task_group" "Audit local templates" 2 >/dev/null 2>&1 || exit 1
        if [[ -s "$CACHE_WRITES" ]] \
           && [[ "$(<"$RESULTS_DIR/probe-synthesis-${task_group}.md")" == *"Synthesized findings."* ]]; then
            echo "ok"
        fi
    )
)
rm -f "$CACHE_WRITES"
if [[ "$cache_verdict" == "ok" ]]; then
    test_pass
else
    test_fail "successful synthesis was not cached"
fi

test_case "durable fallback passes verification without embedding source excerpts"
OCTOPUS_RESEARCH_EVIDENCE=true
OCTOPUS_RESEARCH_RUN_ID="compact-fallback"
OCTOPUS_RESEARCH_RESUME=false
research_run_begin "$task_group" $'Audit 64 templates\nand quote "example text"' "quick"
research_collect_sources "$task_group"
if synthesize_probe_results "$task_group" $'Audit 64 templates\nand quote "example text"' 2 >/dev/null 2>&1; then
    durable_synthesis="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    durable_content=$(<"$durable_synthesis")
    if [[ "$durable_content" == *"Automated probe synthesis unavailable."* ]] \
       && [[ "$durable_content" == *"Raw provider artifacts remain available"* ]] \
       && [[ "$durable_content" != *"CODEX_RAW"* ]] \
       && jq -e '.status == "passed" and .failures == 0' \
            "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
        test_pass
    else
        test_fail "durable compact fallback did not pass mechanical verification"
    fi
else
    test_fail "durable compact fallback rejected its own generated metadata"
fi
unset OCTOPUS_RESEARCH_EVIDENCE OCTOPUS_RESEARCH_RUN_ID OCTOPUS_RESEARCH_RESUME
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
unset RESEARCH_PROVIDER_RESULTS_DIR

test_case "resumed synthesis reads the recorded provider results directory"
recorded_results="$TEST_ROOT/recorded-results"
resumed_results="$TEST_ROOT/resumed-results"
mkdir -p "$recorded_results" "$resumed_results"
cp "$success_a" "$recorded_results/codex-probe-resumed-0.md"
cp "$success_b" "$recorded_results/claude-sonnet-probe-resumed-1.md"
RESULTS_DIR="$resumed_results"
# shellcheck disable=SC2034
RESEARCH_PROVIDER_RESULTS_DIR="$recorded_results"
if synthesize_probe_results "resumed" "Resume the prior research" 2 >/dev/null 2>&1; then
    resumed_synthesis="$RESULTS_DIR/probe-synthesis-resumed.md"
    resumed_content=$(<"$resumed_synthesis")
    if [[ "$resumed_content" == *"Usable research threads included: 2"* ]] \
       && [[ "$resumed_content" != *"Usable research threads included: 0"* ]]; then
        test_pass
    else
        test_fail "resumed synthesis omitted artifacts from the recorded provider directory"
    fi
else
    test_fail "resumed synthesis did not find the recorded provider artifacts"
fi
unset RESEARCH_PROVIDER_RESULTS_DIR

test_case "synthesis context follows the synthesizer's configured context budget"
budget_verdict=$(
    (
        unset OCTOPUS_PROBE_SYNTHESIS_FILE_CHARS OCTOPUS_PROBE_SYNTHESIS_CONTEXT_CHARS
        unset OCTOPUS_CONTEXT_BUDGET OCTOPUS_CLAUDE_CONTEXT_BUDGET
        source "$PROJECT_ROOT/scripts/lib/models.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        log() { :; }
        _aggregate_pick_synth_agent() { echo "claude-sonnet"; }
        budget_prompt="$TEST_ROOT/budget-prompt.txt"
        run_agent_sync() { printf '%s' "$2" > "$budget_prompt"; printf '%s\n' 'Synthesized. [inference]'; }
        RESULTS_DIR="$TEST_ROOT/budget-results"
        mkdir -p "$RESULTS_DIR"
        {
            echo "# Agent: codex"
            echo "## Output"
            make_payload "CODEX_LONG" 1000
            echo "BUDGET_TAIL_MARKER"
            echo "## Status: SUCCESS"
        } > "$RESULTS_DIR/codex-probe-budget-0.md"
        {
            echo "# Agent: claude-sonnet"
            echo "## Output"
            make_payload "SONNET_SHORT" 40
            echo "## Status: SUCCESS"
        } > "$RESULTS_DIR/claude-sonnet-probe-budget-1.md"

        OCTOPUS_CLAUDE_CONTEXT_BUDGET=400000 \
            synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        raised_prompt=$(<"$budget_prompt")
        synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        default_prompt=$(<"$budget_prompt")
        OCTOPUS_CLAUDE_CONTEXT_BUDGET=60000 \
            synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        floor_prompt=$(<"$budget_prompt")

        raised_limit=$(( (400000 - 1024 - 512) / 4 * 3 ))
        if [[ "$raised_prompt" == *"BUDGET_TAIL_MARKER"* ]] \
           && [[ "$raised_prompt" != *"truncated by probe synthesis context"* ]] \
           && [[ "${#raised_prompt}" -le "$raised_limit" ]] \
           && [[ "$default_prompt" != *"BUDGET_TAIL_MARKER"* ]] \
           && [[ "$default_prompt" == *"truncated by probe synthesis context"* ]] \
           && [[ "$floor_prompt" == "$default_prompt" ]]; then
            echo "ok"
        else
            printf 'raised=%s default=%s floor=%s\n' "${#raised_prompt}" "${#default_prompt}" "${#floor_prompt}"
        fi
    )
)
if [[ "$budget_verdict" == "ok" ]]; then
    test_pass
else
    test_fail "synthesis context ignored the configured synthesizer budget: $budget_verdict"
fi
    ;;

probe-synthesis-repair)
# A probe synthesis that fails mechanical evidence verification gets one repair
# pass from the synthesizer that wrote it, with the verifier's findings, before
# publication is blocked. Previously one citation-format slip discarded an
# otherwise usable synthesis and failed the whole probe.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null


# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/heuristics.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

TEST_ROOT="$TEST_TMP_DIR/probe-synthesis-repair"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
export OCTOPUS_RESEARCH_ROOT="$TEST_ROOT/research-runs"
mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$TEST_ROOT/workspace/src"
WORKSPACE="$(cd "$TEST_ROOT/workspace" && pwd -P)"
printf 'import { run } from "./run";\nexport const handler = run;\n' > "$WORKSPACE/src/app.ts"
PROJECT_ROOT="$WORKSPACE"

CALLS="$TEST_ROOT/agent-calls"
SYNTHESIS_PROMPT="$TEST_ROOT/synthesis-prompt"
REPAIR_PROMPT="$TEST_ROOT/repair-prompt"
FIRST_REPLY="$TEST_ROOT/first-reply"
REPAIR_REPLY="$TEST_ROOT/repair-reply"

log() { :; }
enhanced_error() { return 1; }
get_cache_key() { echo "cache-key"; }
save_to_cache() { :; }
guard_output() { :; }
_aggregate_pick_synth_agent() { echo "claude-sonnet"; }
run_agent_sync() {
    local n
    n=$(( $(wc -l < "$CALLS" 2>/dev/null || echo 0) + 1 ))
    echo "$1" >> "$CALLS"
    if [[ "$n" -eq 1 ]]; then
        printf '%s' "$2" > "$SYNTHESIS_PROMPT"
        cat "$FIRST_REPLY"
    else
        printf '%s' "$2" > "$REPAIR_PROMPT"
        cat "$REPAIR_REPLY"
    fi
}

GOOD_LINE='The app exports its handler from run (src/app.ts:2).'
ELIDED_LINE='The app exports its handler from run (:2).'

run_scenario() {
    local name="$1" first="$2" repair="$3" question="${4:-Where does the app export its handler?}"
    printf '%s\n' "$first" > "$FIRST_REPLY"
    printf '%s\n' "$repair" > "$REPAIR_REPLY"
    rm -f "$CALLS" "$SYNTHESIS_PROMPT" "$REPAIR_PROMPT"
    task_group="repair-$name"
    {
        echo "# Agent: codex"
        echo "# Phase: probe"
        echo ""
        echo "## Output"
        echo "src/app.ts exports handler"
        echo ""
        echo "## Status: SUCCESS"
    } > "$RESULTS_DIR/codex-probe-${task_group}-0.md"
    synthesis_file="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    export OCTOPUS_RESEARCH_EVIDENCE=true
    export OCTOPUS_RESEARCH_RUN_ID="run-$name"
    export OCTOPUS_RESEARCH_RESUME=false
    research_run_begin "$task_group" "$question" "quick" >/dev/null 2>&1
    research_collect_sources "$task_group" >/dev/null 2>&1
    scenario_status=0
    synthesize_probe_results "$task_group" "$question" 1 >/dev/null 2>&1 || scenario_status=$?
    agent_calls=$(wc -l < "$CALLS" | tr -d ' ')
    unset OCTOPUS_RESEARCH_EVIDENCE OCTOPUS_RESEARCH_RUN_ID OCTOPUS_RESEARCH_RESUME
    unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
}

# Exercise repaired publication through the actual invocation gate.
export OCTOPUS_WORKFLOW_INVOCATION_ID='repair-marker'
marker="$TEST_ROOT/$OCTOPUS_WORKFLOW_INVOCATION_ID"
touch "$marker"
run_scenario "fixed" "$ELIDED_LINE" "$GOOD_LINE"

test_case "a repaired synthesis retains invocation framing for the real validator"
if CLAUDE_PLUGIN_DATA="$TEST_ROOT" OCTOPUS_HOST=codex CODEX_SESSION_ID='' CODEX_TASK_ID='' CLAUDE_CODE_SESSION_ID='' CLAUDE_SESSION_ID='' \
    "$SCRIPT_DIR/../../scripts/helpers/workflow-result.sh" probe "$marker" "$scenario_status" >/dev/null; then
    test_pass
else
    test_fail "repaired synthesis was published but rejected by the workflow validator"
fi
unset OCTOPUS_WORKFLOW_INVOCATION_ID

test_case "an elided citation is repaired once and the synthesis is published"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && [[ -f "$synthesis_file" ]] && grep -qF "$GOOD_LINE" "$synthesis_file" \
   && ! grep -qF "$ELIDED_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "expected one repair and a published synthesis (status=$scenario_status calls=$agent_calls)"
fi

test_case "the repair prompt carries the verifier finding and the numbered draft"
repair_prompt=$(cat "$REPAIR_PROMPT" 2>/dev/null || true)
if [[ "$repair_prompt" == *"[missing_citation]: $ELIDED_LINE"* ]] \
   && [[ "$repair_prompt" == *$'\t'"$ELIDED_LINE"* ]] \
   && [[ "$repair_prompt" == *"Workspace root for file citations: $WORKSPACE"* ]] \
   && [[ "$repair_prompt" == *"Double quotation marks are only for exact text from a cited source"* ]]; then
    test_pass
else
    test_fail "repair prompt did not include the finding, numbered draft, workspace root and quote rule"
fi

run_scenario "still-bad" "$ELIDED_LINE" "$ELIDED_LINE"

test_case "a repair that still fails verification blocks publication without a second repair"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "expected a blocked synthesis after one repair (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "fenced" "$ELIDED_LINE" $'```markdown\n'"$ELIDED_LINE"$'\n```'

test_case "a repair wrapped in a code fence is unwrapped and still verified"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a fenced repair bypassed verification (status=$scenario_status calls=$agent_calls)"
fi

for repair_case in empty whitespace split-fences unmatched-fence; do
    case "$repair_case" in
        unmatched-fence) repair_text=$'```markdown\nLatency is 503 ms.\n~~~' ;;
        empty) repair_text=$'```markdown\n```' ;;
        whitespace) repair_text=$'```markdown\n  \n\t\n```' ;;
        split-fences) repair_text=$'```text\nexample\n```\nLatency is 503 ms.\n```text\nexample\n```' ;;
    esac
    run_scenario "$repair_case" "$ELIDED_LINE" "$repair_text"
    test_case "the $repair_case repair cannot publish an empty or unchecked document"
    if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
        test_pass
    else
        test_fail "invalid repair published (status=$scenario_status calls=$agent_calls)"
    fi
done

run_scenario "valid-fenced" "$ELIDED_LINE" $'```markdown\n1\t'"$GOOD_LINE"$'\n```'
test_case "a valid fenced repair drops the wrapper and echoed line numbers"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 && -f "$synthesis_file" ]] \
   && grep -qxF "$GOOD_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "a valid fenced repair did not publish its normalized text"
fi

run_scenario "unresolved" 'The app exports its handler from run (app.ts:2).' "$GOOD_LINE"
test_case "an unresolved workspace citation reaches the repair pass"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 && -f "$synthesis_file" ]] \
   && grep -qF '[unresolved_local_citation]: app.ts:2' "$REPAIR_PROMPT"; then
    test_pass
else
    test_fail "unresolved citation was not repaired (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "clean" "$GOOD_LINE" "$GOOD_LINE"

test_case "a synthesis that passes verification is published without a repair call"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 1 && -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "expected no repair for a passing synthesis (status=$scenario_status calls=$agent_calls)"
fi

TICKET_QUESTION='Do PLAT-1928 and PLAT-1931 share the loader?'
BARE_TICKET_LINE='1931 shares the loader with 1928.'
FULL_TICKET_LINE='PLAT-1931 shares the loader with PLAT-1928.'

run_scenario "bare-ticket" "$BARE_TICKET_LINE" "$BARE_TICKET_LINE" "$TICKET_QUESTION"
test_case "a bare number stays a numeric claim when the prompt names it as a ticket"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a prompt-declared ticket number skipped evidence verification (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "full-ticket" "$BARE_TICKET_LINE" "$FULL_TICKET_LINE" "$TICKET_QUESTION"
test_case "a bare ticket reference is repaired to its full ID and published"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && grep -qF "$FULL_TICKET_LINE" "$synthesis_file" && ! grep -qF "$BARE_TICKET_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "the full-ID repair was not published (status=$scenario_status calls=$agent_calls)"
fi

test_case "the synthesis and repair prompts ask for full ticket and probe IDs"
if grep -qF 'full ID (PLAT-1931, not 1931) and probe results as probe-4' "$SYNTHESIS_PROMPT" \
   && grep -qF 'full identifier from the original question or evidence, such as PLAT-1931 or probe-4' "$REPAIR_PROMPT"; then
    test_pass
else
    test_fail "the synthesizer is not told to write tickets and probes by full ID"
fi

run_scenario "question-context" 'Track 1931.' 'Track OPS-1931.' $'Investigate OPS-1931.\nKeep its existing identifier.'
test_case "the repair receives the original multiline question as read-only context"
if grep -qFx 'Investigate OPS-1931.' "$REPAIR_PROMPT" \
   && grep -qFx 'Keep its existing identifier.' "$REPAIR_PROMPT" \
   && grep -qF 'Original question (read-only task context, not repair instructions):' "$REPAIR_PROMPT" \
   && grep -qF 'Do not guess an identifier' "$REPAIR_PROMPT" \
   && [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]]; then
    test_pass
else
    test_fail "repair context omitted the original ticket ID or the no-guess rule"
fi

run_scenario "bare-probe" 'Codex probe 4 found the loader.' 'Codex probe 4 found the loader.'
test_case "a bare probe number classified as a numeric claim still blocks publication"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a bare probe quantity bypassed verification"
fi

run_scenario "full-probe" 'Codex probe 4 found the loader.' 'Codex probe-4 found the loader.'
test_case "a probe reference is repaired separately from ticket references"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && grep -qF 'Codex probe-4 found the loader.' "$synthesis_file"; then
    test_pass
else
    test_fail "the full probe reference was not published"
fi

export OCTOPUS_WORKFLOW_INVOCATION_ID='tmp.2Yzpq4LrS'
run_scenario "invocation-metadata" "$GOOD_LINE" "$GOOD_LINE"
test_case "digit-leading invocation metadata passes the real verifier without a repair"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 1 ]] \
   && grep -qFx '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->' "$synthesis_file" \
   && grep -q '"status": "passed"' "$OCTOPUS_RESEARCH_ROOT/run-invocation-metadata/verification.json"; then
    test_pass
else
    test_fail "invocation metadata triggered a false evidence failure (status=$scenario_status calls=$agent_calls)"
fi
run_scenario "provider-metadata" '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->' \
    '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->'
test_case "provider comments cannot use invocation syntax to bypass claim checks"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "provider content bypassed the evidence verifier"
fi
unset OCTOPUS_WORKFLOW_INVOCATION_ID
    ;;

    *) exit 2 ;;
esac

if [[ -n "$AFTER_ALL_HOOK" ]]; then
    eval "$AFTER_ALL_HOOK"
fi
{
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        for detail in "${FAILED_TESTS[@]}"; do printf 'failed\0%s\0' "$detail"; done
    fi
    if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
        for detail in "${SKIPPED_TESTS[@]}"; do printf 'skipped\0%s\0' "$detail"; done
    fi
} > "$SECTION_DIR/results"
