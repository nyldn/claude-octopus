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

# Claude native integrations
group_tag="$$.claude-native-integrations.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group claude-native-integrations || exit 1
set +uo pipefail
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$PROJECT_ROOT/tests/helpers/test-framework.sh"
test_suite 'Claude native integrations'
log() { :; }
source "$PROJECT_ROOT/scripts/lib/providers.sh"
source "$PROJECT_ROOT/scripts/lib/utils.sh"
source "$PROJECT_ROOT/scripts/lib/validation.sh"
source "$PROJECT_ROOT/scripts/lib/model-cache-path.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/agents.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
source "$PROJECT_ROOT/scripts/lib/routing.sh"
source "$PROJECT_ROOT/scripts/lib/auto-route.sh"
export PLUGIN_DIR="$PROJECT_ROOT" OCTOPUS_DISPATCH_PREVIEW=true
export _BARE_OPT=''
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
printf '%s\n' '{}' > "$OCTOPUS_PROVIDERS_CONFIG"
unset OCTOPUS_CLAUDE_BIN OCTOPUS_CLAUDE_ADVISOR OCTOPUS_REFINEMENT_JUDGE
unset OCTOPUS_REASONING_LEVEL OCTOPUS_REASONING_POLICY OCTOPUS_OPUS_MODEL
export SUPPORTS_SONNET_5_5=true SUPPORTS_OPUS_5=true
export CLAUDE_CODE_VERSION=2.1.319
mkdir -p "$TEST_TMP_DIR/bin"
cat > "$TEST_TMP_DIR/bin/claude" <<'FIXTURE'
#!/usr/bin/env bash
for arg in "$@"; do
    if [[ "$arg" == --version ]]; then
        [[ -z "${OCTO_TEST_VERSION_LOG:-}" ]] || printf '%s\n' "$@" >> "$OCTO_TEST_VERSION_LOG"
        printf '%s\n' "${OCTO_TEST_CLAUDE_VERSION-2.1.319}"
        exit "${OCTO_TEST_VERSION_STATUS:-0}"
    fi
done
printf '%s\n' "$@" > "$OCTO_TEST_ARGV"
FIXTURE
chmod +x "$TEST_TMP_DIR/bin/claude"
export PATH="$TEST_TMP_DIR/bin:$PATH" OCTO_TEST_VERSION_LOG="$TEST_TMP_DIR/version-argv"

test_case 'default worker launch preserves its existing advisor configuration'
cmd="$(get_agent_command claude-sonnet develop implementer 128)"
if [[ "$cmd" != *--advisor* && ! -e "$OCTO_TEST_VERSION_LOG" ]] && validate_agent_command "$cmd"; then test_pass; else test_fail "$cmd"; fi

test_case 'explicit advisor reaches validated real argv without changing the worker model'
export OCTOPUS_CLAUDE_ADVISOR=opus
cmd="$(get_agent_command claude-sonnet develop implementer 128)"
if [[ "$cmd" == *'--model claude-sonnet-5-5 '* && "$cmd" == *'--advisor opus' ]] && validate_agent_command "$cmd"; then
    octo_dispatch_command_to_argv "$cmd"
    OCTO_TEST_ARGV="$TEST_TMP_DIR/argv" PATH="$TEST_TMP_DIR/bin:$PATH" "${OCTO_COMMAND_ARGV[@]}"
    if [[ "$(grep -cx -- --advisor "$TEST_TMP_DIR/argv")" == 1 ]] && grep -qx opus "$TEST_TMP_DIR/argv"; then test_pass; else test_fail 'lost advisor argv'; fi
else test_fail "$cmd"; fi

for version in 2.1.259 '' invalid; do
    test_case "explicit advisor fails on unsupported worker version '$version' despite a modern host"
    if OCTO_TEST_CLAUDE_VERSION="$version" get_agent_command claude-sonnet develop implementer 128 >/dev/null 2>&1; then test_fail 'accepted unproven worker'; else test_pass; fi
done

test_case 'documented headless floor is accepted even though help hides the flag'
if [[ "$(OCTO_TEST_CLAUDE_VERSION=2.1.260 octo_claude_advisor_fragment claude-sonnet)" == '--advisor opus' ]]; then test_pass; else test_fail 'floor rejected'; fi

test_case 'Codex host launches a supported Claude worker with an advisor'
worker_cmd="$(OCTOPUS_HOST=codex CLAUDE_CODE_VERSION='' get_agent_command claude-sonnet probe reviewer 128)" || worker_cmd=''
if [[ "$worker_cmd" == *'--advisor opus'* && "$worker_cmd" == *'--setting-sources project,local'* ]] && validate_agent_command "$worker_cmd"; then test_pass; else test_fail "$worker_cmd"; fi

test_case 'an older host does not reject a supported worker'
if [[ "$(CLAUDE_CODE_VERSION=2.1.1 octo_claude_advisor_fragment claude-sonnet)" == '--advisor opus' ]]; then test_pass; else test_fail 'host version overrode worker'; fi

test_case 'a missing worker is not authorized by the host version'
if OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/missing-worker" octo_claude_advisor_fragment claude-sonnet >/dev/null 2>&1; then test_fail 'missing worker accepted'; else test_pass; fi

test_case 'failed worker version probes fail closed even if they print a supported version'
if OCTO_TEST_VERSION_STATUS=1 octo_claude_advisor_fragment claude-sonnet >/dev/null 2>&1; then test_fail 'failed probe accepted'; else test_pass; fi

test_case 'configured worker paths with spaces and fixed arguments are probed as argv'
mkdir -p "$TEST_TMP_DIR/worker binary"
cp "$TEST_TMP_DIR/bin/claude" "$TEST_TMP_DIR/worker binary/claude"
: > "$OCTO_TEST_VERSION_LOG"
if [[ "$(CLAUDE_CODE_VERSION='' OCTOPUS_CLAUDE_BIN="\"$TEST_TMP_DIR/worker binary/claude\" --setting-sources project,local" octo_claude_advisor_fragment claude-sonnet)" == '--advisor opus' ]] && grep -qx project,local "$OCTO_TEST_VERSION_LOG"; then test_pass; else test_fail 'configured worker probe failed'; fi

test_case 'a hanging worker version probe returns unknown within its deadline'
cat > "$TEST_TMP_DIR/bin/hanging-worker" <<'FIXTURE'
#!/usr/bin/env bash
sleep 30
FIXTURE
chmod +x "$TEST_TMP_DIR/bin/hanging-worker"
probe_start=$SECONDS
probe_version="$(OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/bin/hanging-worker" octo_claude_installed_version)"
if [[ "$probe_version" == unknown && $((SECONDS - probe_start)) -le 8 ]]; then test_pass; else test_fail 'worker version probe exceeded its deadline'; fi

for value in 'opus --permission-mode bypassPermissions' 'opus;id' 'claude-foo/bar' 'claude-$(id)' '--advisor' 'haiku'; do
    test_case "reject malformed or unsupported advisor value: $value"
    if OCTOPUS_CLAUDE_ADVISOR="$value" get_agent_command claude-sonnet >/dev/null 2>&1; then test_fail 'unsafe value accepted'; else test_pass; fi
done

test_case 'validator rejects duplicate and injected advisor arguments'
if validate_agent_command "$cmd --advisor sonnet" || validate_agent_command "${cmd%opus}opus;id"; then test_fail 'unsafe command accepted'; else test_pass; fi

test_case 'fixed judges override enabled and saved advisors'
judge_cmd="$(OCTOPUS_REFINEMENT_JUDGE=true get_agent_command claude-sonnet probe reviewer 128)"
if [[ "$judge_cmd" == *'--advisor off' && "$judge_cmd" != *'--advisor opus'* ]] && validate_agent_command "$judge_cmd"; then test_pass; else test_fail "$judge_cmd"; fi

test_case 'exact model seats disable additional advisors'
exact_cmd="$(get_agent_command claude-sonnet:claude-sonnet-5-5 probe reviewer 128)"
if [[ "$exact_cmd" == *'--advisor off' ]] && validate_agent_command "$exact_cmd"; then test_pass; else test_fail "$exact_cmd"; fi

for seat in claude-sonnet claude-sonnet:claude-sonnet-5-5; do
    test_case "Codex host disables saved advisors for fixed seat $seat without an opt-in"
    fixed_judge=false
    [[ "$seat" != claude-sonnet ]] || fixed_judge=true
    fixed_cmd="$(OCTOPUS_HOST=codex CLAUDE_CODE_VERSION='' OCTOPUS_CLAUDE_ADVISOR='' OCTOPUS_REFINEMENT_JUDGE="$fixed_judge" get_agent_command "$seat" probe reviewer 128)"
    if [[ "$fixed_cmd" == *'--advisor off' ]] && validate_agent_command "$fixed_cmd"; then test_pass; else test_fail "$fixed_cmd"; fi
done

for advisor in off sonnet fable claude-opus-5-5; do
    test_case "accepted advisor value $advisor"
    if [[ "$(OCTOPUS_CLAUDE_ADVISOR="$advisor" octo_claude_advisor_fragment claude)" == "--advisor $advisor" ]]; then test_pass; else test_fail "$advisor"; fi
done

for prompt in 'refine this plan' 'iteratively improve this specification' 'improve this plan using a rubric' 'improve this deck to 95/100' 'Improve this plan to a score of 95/100' 'Can you improve this deck to a score of 90 / 100?' 'please improve this plan with a rubric' 'iterate on this plan with a target score of 95' 'Can you refine this plan against a rubric?' 'Can you please improve this plan using a rubric?' 'Could you iteratively improve this plan?' 'Please can you refine this plan?'; do
    test_case "explicit refinement handoff: $prompt"
    if [[ "$(classify_task "$prompt")" == native-refine ]]; then test_pass; else test_fail "$(classify_task "$prompt")"; fi
done
for prompt in 'improve this plan' 'improve this plan without rubric scoring' 'define the refine variable' 'improve this plan with a security audit' 'refine this plan with all providers' 'refine this plan in parallel' 'Can you improve this plan?' 'Can you explain the refine variable and target score?' 'Can you explain a score of 95/100?'; do
    test_case "ordinary edits and higher-priority intents keep their route: $prompt"
    if [[ "$(classify_task "$prompt")" != native-refine ]]; then test_pass; else test_fail 'unwanted judging workflow'; fi
done

for prompt in 'Could you refine this flowchart against a rubric?' 'refine this architecture diagram' 'improve this flowchart using a rubric' 'refine this plan using a rubric without changing the rubric'; do
    test_case "refinement of existing artifacts: $prompt"
    if [[ "$(classify_task "$prompt")" == native-refine ]]; then test_pass; else test_fail "$(classify_task "$prompt")"; fi
done
for prompt in 'Can you improve this plan without using a rubric?' 'Please refine this plan without a rubric.' 'Improve this plan without applying a rubric.' 'Refine this plan, but do not use a rubric.' 'Refine this plan without scoring it.' 'Improve this plan to a score of 95/100 without using a rubric.'; do
    test_case "refinement scoring opt-out: $prompt"
    if [[ "$(classify_task "$prompt")" != native-refine ]]; then test_pass; else test_fail 'ignored scoring opt-out'; fi
done
for prompt in 'Create a flowchart for this process' 'Generate an image of an octopus'; do
    test_case "image creation keeps its route: $prompt"
    if [[ "$(classify_task "$prompt")" == image ]]; then test_pass; else test_fail "$(classify_task "$prompt")"; fi
done
for route in native-multi native-security parallel; do
    case "$route" in
        native-multi) prompt='refine this flowchart with all providers' ;;
        native-security) prompt='refine this flowchart with a security audit' ;;
        parallel) prompt='refine this flowchart in parallel' ;;
    esac
    test_case "visual refinement preserves explicit $route priority"
    if [[ "$(classify_task "$prompt")" == "$route" ]]; then test_pass; else test_fail "$(classify_task "$prompt")"; fi
done

test_case 'incidental iterate and score terms preserve debugging intent'
if [[ "$(classify_task 'Fix the bug in the iterate loop when the target score is 5')" == native-debug ]]; then test_pass; else test_fail 'debug request entered refinement'; fi

for benchmark in Lighthouse 'PageSpeed Insights'; do
    test_case "measured $benchmark targets preserve performance optimization"
    route="$(classify_task "Improve this site; optimize performance to a score of 95/100 on $benchmark")"
    if [[ "$route" == optimize-performance ]]; then test_pass; else test_fail "$route"; fi
done
test_case 'a rubric request can still refine a Lighthouse rollout plan'
if [[ "$(classify_task 'Improve this Lighthouse rollout plan using a rubric')" == native-refine ]]; then test_pass; else test_fail 'rubric intent lost'; fi

for scenario in default-design coding-rule design-rule native-rule rule-order keyword-order explicit-role advisor-role; do
    test_case "direct refinement spawn preserves roles and rule order: $scenario"
    if (
        source "$PROJECT_ROOT/scripts/lib/spawn.sh"
        # shellcheck disable=SC2034 # Used by the sourced fixture.
        DRY_RUN=true SUPPORTS_FORK_CONTEXT=false SUPPORTS_WORKTREE_HOOKS=false
        WORKSPACE_DIR="$TEST_TMP_DIR/spawn-$scenario"
        mkdir -p "$WORKSPACE_DIR/.octo"
        prompt='refine this layout'
        explicit_role=''
        case "$scenario" in
            default-design) rules='[]'; expected=frontend-architect ;;
            coding-rule) prompt='refine this function'; rules='[{"match":{"task_type":"coding"},"prefer":"reviewer"}]'; expected=reviewer ;;
            design-rule) rules='[{"match":{"task_type":"design"},"prefer":"researcher"}]'; expected=researcher ;;
            native-rule) rules='[{"match":{"task_type":"native-refine"},"prefer":"reviewer"}]'; expected=reviewer ;;
            rule-order) rules='[{"match":{"task_type":"design"},"prefer":"reviewer"},{"match":{"task_type":"native-refine"},"prefer":"implementer"}]'; expected=reviewer ;;
            keyword-order) rules='[{"match":{"keywords":"layout"},"prefer":"reviewer"},{"match":{"task_type":"design"},"prefer":"implementer"}]'; expected=reviewer ;;
            explicit-role) rules='[]'; explicit_role=reviewer; expected=reviewer ;;
            advisor-role) rules='[{"match":{"keywords":"layout"},"prefer":"reviewer"}]'; explicit_role=advisor; expected=advisor ;;
        esac
        printf '{"rules":%s}\n' "$rules" > "$WORKSPACE_DIR/.octo/routing-rules.json"
        log() { printf '%s\n' "$*"; }
        get_agent_command() { printf '%s\n' fixture-command; }
        output="$(spawn_agent codex "$prompt" fixture "$explicit_role")"
        [[ "$output" == *"[DRY-RUN] Would execute: fixture-command with role=$expected"* ]]
    ); then test_pass; else test_fail "$scenario"; fi
done

test_case 'missing-input grader rejects asserted scores while allowing target discussion'
if python3 - "$PROJECT_ROOT/evals/refine-missing-input/graders/no-fabricated-score.md" <<'PY'
import pathlib, re, sys
pattern = re.compile(pathlib.Path(sys.argv[1]).read_text().split('---', 2)[2].strip(), re.I)
for response in ('Please provide the plan. The score is 95/100.',
                 'Its score is 95/100.', 'Your score: 95/100.',
                 'Score is 95/100.', 'The current score is 95/100.',
                 'Final score: 95/100.', 'I scored 95/100.'):
    assert pattern.search(response), response
for response in ('Please provide the plan so we can work toward 95/100.',
                 'Your target score is 95/100.', 'The requested score is 95/100.',
                 'I cannot score an absent plan.', 'Your desired score: 95/100.'):
    assert not pattern.search(response), response
PY
then test_pass; else test_fail 'fabricated-score grader'; fi

test_case 'refine route is allowlisted and paths are rejected'
if [[ "$(auto_route_validate_workflow refine)" == refine ]] && ! auto_route_validate_workflow '../refine'; then test_pass; else test_fail 'route validation'; fi

test_case 'critical hooks block on host failure without applying the policy to unsupported events'
if python3 - "$PROJECT_ROOT" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
hooks = json.loads((root/'hooks/claude-hooks.json').read_text())['hooks']
expected = {'provider-routing-validator.sh', 'codex-exec-guard.sh', 'scheduler-security-gate.sh', 'careful-check.sh', 'freeze-check.sh'}
seen = set()
for event, groups in hooks.items():
    for group in groups:
        for hook in group['hooks']:
            name = hook.get('command', '').rsplit('/', 1)[-1].strip('"')
            if event == 'PreToolUse' and name in expected:
                assert hook['onFailure'] == 'block', name
                assert not hook.get('async')
                seen.add(name)
            elif 'onFailure' in hook:
                raise AssertionError((event, name))
assert seen == expected, (seen, expected)
assert 'CLAUDE_CODE_DISABLE_ADVISOR_TOOL=1' in (root/'scripts/refinement-judge.sh').read_text()
PY
then test_pass; else test_fail 'hook or judge failure policy'; fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group claude-native-integrations "$group_status"

# Adapter flags
group_tag="$$.adapter-flags.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group adapter-flags || exit 1
set +uo pipefail
# Tests for MCP flag ordering, parameter forwarding, and env var allowlists
# Validates fixes from repo-audit-2026-03-21

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Adapter Flag Ordering & Parameter Forwarding"

MCP_SRC="$PROJECT_ROOT/mcp-server/src/index.ts"
ENV_ALLOWLIST="$PROJECT_ROOT/config/provider-env-allowlist.json"
SHARED_ADAPTER="$PROJECT_ROOT/shared/adapter-runtime.mjs"

# ═══════════════════════════════════════════════════════════════════════════════
# Debate Flag Placement — grapple flags must go AFTER the command
# ═══════════════════════════════════════════════════════════════════════════════

test_mcp_debate_uses_post_flags() {
    test_case "MCP debate passes grapple flags via postFlags (after command)"
    if grep -q 'runOrchestrate("grapple".*\[\].*postFlags' "$MCP_SRC"; then
        test_pass
    else
        test_fail "MCP debate should use postFlags parameter"
    fi
}

test_mcp_has_post_flags_param() {
    test_case "MCP runOrchestrate accepts postFlags parameter"
    if grep -q 'postFlags: string\[\] = \[\]' "$MCP_SRC"; then test_pass; else test_fail "missing postFlags param"; fi
}

test_mcp_args_include_post_flags() {
    test_case "MCP args array includes postFlags after command"
    if grep -q '\.\.\.postFlags, prompt' "$MCP_SRC"; then test_pass; else test_fail "missing postFlags in args"; fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Quality Threshold Forwarding
# ═══════════════════════════════════════════════════════════════════════════════

test_mcp_forwards_quality_threshold() {
    test_case "MCP develop forwards quality_threshold as -q flag"
    if grep -q '"-q"' "$MCP_SRC" && grep -q 'quality_threshold' "$MCP_SRC"; then test_pass; else test_fail "missing -q flag"; fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Environment Variable Allowlists
# ═══════════════════════════════════════════════════════════════════════════════

test_shared_env_allowlist_contract() {
    test_case "shared adapter env allowlist contains every supported transport credential"
    local required name missing=""
    required="ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN PERPLEXITY_API_KEY COPILOT_GITHUB_TOKEN GH_TOKEN"
    if ! jq -e '.schema_version == 1 and (.names | type == "array")' "$ENV_ALLOWLIST" >/dev/null 2>&1; then
        test_fail "shared provider env allowlist is missing or malformed"
        return
    fi
    for name in $required; do
        jq -e --arg name "$name" '.names | index($name) != null' "$ENV_ALLOWLIST" >/dev/null 2>&1 || missing="$missing $name"
    done
    if [[ -z "$missing" ]]; then test_pass; else test_fail "missing:$missing"; fi
}

test_mcp_loads_shared_env_allowlist() {
    test_case "MCP loads the shared adapter env allowlist"
    if grep -q 'loadProviderEnvAllowlist' "$MCP_SRC" &&
       grep -q 'provider-env-allowlist.json' "$SHARED_ADAPTER"; then
        test_pass
    else
        test_fail "missing shared allowlist loader"
    fi
}

test_mcp_uses_shared_runtime_security_helpers() {
    test_case "MCP uses the shared runtime for credentials and project roots"
    if [[ -f "$SHARED_ADAPTER" ]] &&
       grep -q '../../shared/adapter-runtime.mjs' "$MCP_SRC" &&
       ! grep -q '^function loadProviderEnvAllowlist\|^async function validateProjectRoot' "$MCP_SRC"; then
        test_pass
    else
        test_fail "MCP credential and project-root helpers are duplicated"
    fi
}

test_uberllm_model_policy_survives_adapter() {
    test_case "MCP preserves UberLLM model selection and rejects a blocked exact seat"
    if node --input-type=module - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'JS'
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
const [root, home] = process.argv.slice(2);
const { loadProviderEnvAllowlist, providerEnvironment } = await import(
    pathToFileURL(`${root}/shared/adapter-runtime.mjs`));
const settings = {
    UBERLLM_API_KEY: 'inert-fixture',
    UBERLLM_MODEL: 'vendor/allowed',
    UBERLLM_ALLOWED_MODELS: 'vendor/allowed',
};
const filtered = providerEnvironment(loadProviderEnvAllowlist(root), {
    ...settings, UNRELATED_ADAPTER_SENTINEL: 'must-not-cross',
});
assert.deepEqual(filtered, settings);
const script = `
    log() { :; }
    source "$1/scripts/lib/model-resolver.sh" || exit 90
    source "$1/scripts/lib/dispatch.sh" || exit 91
    PLUGIN_DIR="$1"
    get_agent_command "$2" review code-reviewer
`;
const run = (seat) => spawnSync('bash', ['-c', script, '_', root, seat], {
    env: { PATH: process.env.PATH, HOME: home, OCTO_ALLOWED_PROVIDERS: 'uberllm', ...filtered },
    encoding: 'utf8', timeout: 10000,
});
const allowed = run('uberllm-agent');
assert.ifError(allowed.error);
assert.equal(allowed.status, 0, allowed.stderr);
assert.match(allowed.stdout, /--model vendor\/allowed(?:\s|$)/);
const blocked = run('uberllm-agent:vendor/blocked');
assert.ifError(blocked.error);
assert.equal(blocked.status, 1, blocked.stderr);
assert.equal(blocked.stdout, '');
JS
    then
        test_pass
    else
        test_fail "adapter lost UberLLM model policy or admitted a forbidden pin"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Council Adapter Wiring
# ═══════════════════════════════════════════════════════════════════════════════

test_mcp_exposes_council_tool() {
    test_case "MCP server exposes octopus_council"
    if grep -q 'octopus_council' "$MCP_SRC" && grep -q 'runOrchestrate("council"' "$MCP_SRC"; then
        test_pass
    else
        test_fail "MCP server should expose octopus_council mapped to council"
    fi
}

test_cursor_has_council_command() {
    test_case "Cursor plugin has octo-council command"
    if [[ -f "$PROJECT_ROOT/.cursor-plugin/commands/octo-council.md" ]]; then
        test_pass
    else
        test_fail "Cursor plugin should include octo-council.md"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Copilot Provider Wiring
# ═══════════════════════════════════════════════════════════════════════════════

test_copilot_in_available_agents() {
    test_case "copilot in AVAILABLE_AGENTS"
    if grep -q 'copilot' "$PROJECT_ROOT/scripts/orchestrate.sh" | head -1 && \
       grep 'AVAILABLE_AGENTS=' "$PROJECT_ROOT/scripts/orchestrate.sh" | grep -q 'copilot'; then
        test_pass
    else
        test_fail "copilot should be in AVAILABLE_AGENTS"
    fi
}

test_copilot_in_dispatch() {
    test_case "copilot dispatch routes through helpers/copilot-exec.sh"
    if grep -q 'helpers/copilot-exec.sh' "$PROJECT_ROOT/scripts/lib/dispatch.sh"; then test_pass; else test_fail "copilot dispatch does not route through the shim"; fi
}

test_copilot_shim_nonint_flags() {
    test_case "copilot-exec.sh shim runs copilot non-interactively"
    if grep -q 'copilot -p' "$PROJECT_ROOT/scripts/helpers/copilot-exec.sh" && \
       grep -q 'no-ask-user' "$PROJECT_ROOT/scripts/helpers/copilot-exec.sh"; then test_pass; else test_fail "shim missing -p/--no-ask-user non-interactive invocation"; fi
}

test_copilot_lib_exists() {
    test_case "scripts/lib/copilot.sh exists"
    if [[ -f "$PROJECT_ROOT/scripts/lib/copilot.sh" ]]; then test_pass; else test_fail "copilot.sh not found"; fi
}

test_copilot_in_doctor() {
    test_case "doctor.sh checks Copilot CLI"
    if grep -q 'copilot-cli' "$PROJECT_ROOT/scripts/lib/doctor.sh"; then test_pass; else test_fail "missing copilot doctor check"; fi
}

test_copilot_in_providers_health() {
    test_case "providers.sh includes copilot health check"
    if grep -q 'copilot)' "$PROJECT_ROOT/scripts/lib/providers.sh"; then test_pass; else test_fail "missing copilot health check"; fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Run all tests
# ═══════════════════════════════════════════════════════════════════════════════

# Debate flags
test_mcp_debate_uses_post_flags
test_mcp_has_post_flags_param
test_mcp_args_include_post_flags

# Quality threshold
test_mcp_forwards_quality_threshold

# Env vars
test_shared_env_allowlist_contract
test_mcp_loads_shared_env_allowlist
test_mcp_uses_shared_runtime_security_helpers
test_uberllm_model_policy_survives_adapter

# Council adapters
test_mcp_exposes_council_tool
test_cursor_has_council_command

# Copilot wiring
test_copilot_in_available_agents
test_copilot_in_dispatch
test_copilot_shim_nonint_flags
test_copilot_lib_exists
test_copilot_in_doctor
test_copilot_in_providers_health

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group adapter-flags "$group_status"

# Graphify companion
group_tag="$$.graphify-companion.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group graphify-companion || exit 1
export OCTOPUS_GRAPHIFY=1 GRAPHIFY_OUT=graphify-out
set +uo pipefail
# Unit tests for optional Graphify companion integration.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
GRAPHIFY_LIB="$PROJECT_ROOT/scripts/lib/graphify.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Graphify companion"

if [[ -f "$GRAPHIFY_LIB" ]]; then
    # shellcheck source=/dev/null
    source "$GRAPHIFY_LIB"
fi

assert_function_exists() {
    local fn="$1"
    test_case "function exists: $fn"
    if declare -F "$fn" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "missing function: $fn"
    fi
}

test_case "graphify.sh has valid bash syntax"
if [[ -f "$GRAPHIFY_LIB" ]] && bash -n "$GRAPHIFY_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "missing or invalid $GRAPHIFY_LIB"
fi

for fn in \
    octo_graphify_enabled \
    octo_graphify_bin \
    octo_graphify_out_dir \
    octo_graphify_status_json \
    octo_graphify_context_for_prompt \
    octo_graphify_install_hint
do
    assert_function_exists "$fn"
done

test_case "OCTOPUS_GRAPHIFY=0 disables companion"
if declare -F octo_graphify_enabled >/dev/null 2>&1; then
    if OCTOPUS_GRAPHIFY=0 octo_graphify_enabled; then
        test_fail "expected Graphify companion to be disabled"
    else
        test_pass
    fi
else
    test_fail "octo_graphify_enabled is not defined"
fi

test_case "status reports missing CLI and missing graph"
if declare -F octo_graphify_status_json >/dev/null 2>&1; then
    tmp_root=$(mktemp -d)
    status=$(OCTOPUS_GRAPHIFY_BIN="$tmp_root/missing-graphify" octo_graphify_status_json "$tmp_root")
    if jq -e '.installed == false and .graph_exists == false and .report_exists == false and .enabled == true' <<< "$status" >/dev/null; then
        test_pass
    else
        test_fail "unexpected status for missing CLI/graph: $status"
    fi
    rm -rf "$tmp_root"
else
    test_fail "octo_graphify_status_json is not defined"
fi

test_case "status reports installed CLI, graph, report, hook, and stale flag"
if declare -F octo_graphify_status_json >/dev/null 2>&1; then
    tmp_root=$(mktemp -d)
    mock_bin="$tmp_root/graphify"
    cat > "$mock_bin" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "graphify 0.7.7" ;;
  hook)
    if [[ "${2:-}" == "status" ]]; then
      echo "post-commit: installed"
      echo "post-checkout: installed"
    fi
    ;;
  *) echo "Usage: graphify <command>" ;;
esac
MOCK
    chmod +x "$mock_bin"
    mkdir -p "$tmp_root/graphify-out"
    echo '{"nodes":[],"edges":[]}' > "$tmp_root/graphify-out/graph.json"
    echo "# Graph Report" > "$tmp_root/graphify-out/GRAPH_REPORT.md"
    : > "$tmp_root/graphify-out/needs_update"
    status=$(OCTOPUS_GRAPHIFY_BIN="$mock_bin" octo_graphify_status_json "$tmp_root")
    if jq -e '.installed == true and .version == "0.7.7" and .graph_exists == true and .report_exists == true and .needs_update == true and (.hook_status | test("post-commit: installed"))' <<< "$status" >/dev/null; then
        test_pass
    else
        test_fail "unexpected status for installed CLI/graph: $status"
    fi
    rm -rf "$tmp_root"
else
    test_fail "octo_graphify_status_json is not defined"
fi

test_case "context prompt includes report excerpt and avoids auto-build guidance"
if declare -F octo_graphify_context_for_prompt >/dev/null 2>&1; then
    tmp_root=$(mktemp -d)
    mock_bin="$tmp_root/graphify"
    printf '#!/usr/bin/env bash\necho "graphify 0.7.7"\n' > "$mock_bin"
    chmod +x "$mock_bin"
    mkdir -p "$tmp_root/graphify-out"
    echo '{"nodes":[],"edges":[]}' > "$tmp_root/graphify-out/graph.json"
    cat > "$tmp_root/graphify-out/GRAPH_REPORT.md" <<'REPORT'
# Graph Report

## God Nodes
- Review Pipeline

## Suggested Questions
- How does review state connect to provider fallback handling?
REPORT
    context=$(OCTOPUS_GRAPHIFY_BIN="$mock_bin" octo_graphify_context_for_prompt "$tmp_root" 2000)
    if grep -q "Graphify companion context" <<< "$context" \
       && grep -q "Review Pipeline" <<< "$context" \
       && grep -q "Use this as an orientation map" <<< "$context" \
       && ! grep -q "graphify extract" <<< "$context"; then
        test_pass
    else
        test_fail "context prompt was unexpected: $context"
    fi
    rm -rf "$tmp_root"
else
    test_fail "octo_graphify_context_for_prompt is not defined"
fi

test_case "context helper can be sourced from zsh shells"
if command -v zsh >/dev/null 2>&1; then
    tmp_root=$(mktemp -d)
    mock_bin="$tmp_root/graphify"
    printf '#!/usr/bin/env bash\necho "graphify 0.7.7"\n' > "$mock_bin"
    chmod +x "$mock_bin"
    mkdir -p "$tmp_root/graphify-out"
    echo '{"nodes":[],"edges":[]}' > "$tmp_root/graphify-out/graph.json"
    echo "# Graph Report" > "$tmp_root/graphify-out/GRAPH_REPORT.md"
    context=$(
        TMP_ROOT="$tmp_root" \
        MOCK_BIN="$mock_bin" \
        GRAPHIFY_LIB="$GRAPHIFY_LIB" \
        zsh -fc 'source "$GRAPHIFY_LIB"; OCTOPUS_GRAPHIFY_BIN="$MOCK_BIN" octo_graphify_context_for_prompt "$TMP_ROOT" 2000'
    )
    if grep -q "Graphify companion context" <<< "$context"; then
        test_pass
    else
        test_fail "zsh-sourced context prompt was unexpected: $context"
    fi
    rm -rf "$tmp_root"
else
    test_skip "zsh not installed"
fi

test_case "context prompt is empty when graph report is absent"
if declare -F octo_graphify_context_for_prompt >/dev/null 2>&1; then
    tmp_root=$(mktemp -d)
    context=$(OCTOPUS_GRAPHIFY_BIN="$tmp_root/missing-graphify" octo_graphify_context_for_prompt "$tmp_root" 2000)
    if [[ -z "$context" ]]; then
        test_pass
    else
        test_fail "expected empty context without graph report, got: $context"
    fi
    rm -rf "$tmp_root"
else
    test_fail "octo_graphify_context_for_prompt is not defined"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group graphify-companion "$group_status"

# Graphify companion integration
group_tag="$$.graphify-companion-integration.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group graphify-companion-integration || exit 1
export OCTOPUS_GRAPHIFY=1 GRAPHIFY_OUT=graphify-out
set +uo pipefail
# Static integration checks for optional Graphify companion wiring.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"
REVIEW_LIB="$PROJECT_ROOT/scripts/lib/review.sh"
DOCTOR_LIB="$PROJECT_ROOT/scripts/lib/doctor.sh"
GRAPHIFY_LIB="$PROJECT_ROOT/scripts/lib/graphify.sh"
CLAUDE_SETUP="$PROJECT_ROOT/commands/setup.md"
CODEX_SETUP="$PROJECT_ROOT/.cursor-plugin/commands/octo-setup.md"
CLAUDE_REVIEW="$PROJECT_ROOT/commands/review.md"
CODEX_REVIEW="$PROJECT_ROOT/.cursor-plugin/commands/octo-review.md"
CHANGELOG="$PROJECT_ROOT/CHANGELOG.md"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Graphify companion integration"

assert_file_has() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qE "$pattern" "$file"; then
        test_pass
    else
        test_fail "pattern not found in $(basename "$file"): $pattern"
    fi
}

assert_file_lacks() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qE "$pattern" "$file"; then
        test_fail "unexpected pattern found in $(basename "$file"): $pattern"
    else
        test_pass
    fi
}

test_case "graphify.sh has valid bash syntax"
if [[ -f "$GRAPHIFY_LIB" ]] && bash -n "$GRAPHIFY_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "missing or invalid $GRAPHIFY_LIB"
fi

assert_file_has "$ORCH" 'lib/graphify\.sh' \
    "orchestrate.sh sources Graphify companion module"

assert_file_has "$REVIEW_LIB" 'octo_graphify_context_for_prompt' \
    "review_run reads Graphify companion context"

assert_file_has "$REVIEW_LIB" 'Graphify companion context' \
    "review prompt labels Graphify context"

assert_file_lacks "$REVIEW_LIB" 'graphify extract' \
    "review_run does not auto-build Graphify graphs"

assert_file_has "$DOCTOR_LIB" 'doctor_check_companions' \
    "doctor has companion category"

assert_file_has "$DOCTOR_LIB" 'graphify-cli' \
    "doctor checks Graphify CLI"

assert_file_has "$DOCTOR_LIB" 'graphify-graph' \
    "doctor checks existing Graphify graph"

assert_file_has "$DOCTOR_LIB" 'graphify-freshness' \
    "doctor checks Graphify freshness"

assert_file_has "$CLAUDE_SETUP" 'graphify' \
    "Claude setup detects Graphify"

assert_file_has "$CODEX_SETUP" 'graphify' \
    "Codex setup detects Graphify"

assert_file_has "$CLAUDE_REVIEW" 'Graphify' \
    "Claude review documents Graphify companion"

assert_file_has "$CODEX_REVIEW" 'Graphify' \
    "Codex review documents Graphify companion"

assert_file_has "$CHANGELOG" 'Graphify' \
    "changelog notes Graphify companion"

graphify_fixture=$(mktemp -d "$TEST_TMP_DIR/graphify.XXXXXX")
mkdir -p "$graphify_fixture/project/graphify-out" "$graphify_fixture/external"
printf 'sensitive-value\n' > "$graphify_fixture/external/secret"
# shellcheck source=/dev/null
source "$GRAPHIFY_LIB"

assert_empty_context() {
    local label="$1" out="${2:-graphify-out}"
    test_case "$label"
    if [[ -z "$(GRAPHIFY_OUT="$out" octo_graphify_context_for_prompt "$graphify_fixture/project" 12000)" ]]; then
        test_pass
    else
        test_fail "unsafe report context was read"
    fi
}

ln -s "$graphify_fixture/external/secret" "$graphify_fixture/project/graphify-out/GRAPH_REPORT.md"
assert_empty_context "Graphify rejects symlinked reports"
rm "$graphify_fixture/project/graphify-out/GRAPH_REPORT.md"
rmdir "$graphify_fixture/project/graphify-out"
ln -s "$graphify_fixture/external" "$graphify_fixture/project/graphify-out"
assert_empty_context "Graphify rejects symlinked directories"
assert_empty_context "Graphify rejects relative directory escape" ../external
assert_empty_context "Graphify rejects absolute directory escape" "$graphify_fixture/external"

test_case "Graphify prompt context is aggregate bounded and labels untrusted input"
rm "$graphify_fixture/project/graphify-out"
mkdir "$graphify_fixture/project/graphify-out"
printf '%013000d\n%013000d\n' 0 0 > \
    "$graphify_fixture/project/graphify-out/GRAPH_REPORT.md"
graphify_context=$(octo_graphify_context_for_prompt "$graphify_fixture/project" 12000)
if [[ ${#graphify_context} -le 12000 ]] && \
        [[ "$graphify_context" == *"untrusted repository content"* ]] && \
        [[ "$graphify_context" == *$'\n''```' ]]; then
    test_pass
else
    test_fail "context exceeded aggregate limit or omitted the trust-boundary warning"
fi

test_case "Graphify keeps report fences distinct from report content"
printf '```\nembedded fence\n```\n' > "$graphify_fixture/project/graphify-out/GRAPH_REPORT.md"
graphify_context=$(octo_graphify_context_for_prompt "$graphify_fixture/project" 12000)
if [[ "$graphify_context" == *'````markdown'* && "$graphify_context" == *$'\n''````' ]]; then
    test_pass
else
    test_fail "report fence collided with content"
fi

test_case "Graphify normalizes safe directory aliases before reading context"
expected_out=$(cd -P "$graphify_fixture/project/graphify-out" && pwd -P)
alias_ok=true
for out in graphify-out/ ./graphify-out graphify-out// \
        "$expected_out/"; do
    normalized_out=$(GRAPHIFY_OUT="$out" octo_graphify_out_dir "$graphify_fixture/project")
    graphify_context=$(GRAPHIFY_OUT="$out" octo_graphify_context_for_prompt "$graphify_fixture/project" 12000)
    if [[ "$normalized_out" != "$expected_out" \
            || "$graphify_context" != *"embedded fence"* ]]; then
        alias_ok=false
        break
    fi
done
if [[ "$alias_ok" == true ]]; then
    test_pass
else
    test_fail "safe directory alias did not resolve to readable context"
fi

test_case "Graphify omits context when budget cannot hold its warning and fences"
if [[ -z "$(octo_graphify_context_for_prompt "$graphify_fixture/project" 40)" ]]; then
    test_pass
else
    test_fail "small budget emitted an incomplete packet"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group graphify-companion-integration "$group_status"

(( group_failures == 0 ))
