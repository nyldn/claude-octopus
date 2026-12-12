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
    test_suite "Define workflow recipes"
    run_section define-state-failures
    run_section discover-state-failures
    run_section deliver-state-failures
    run_section ink-compact-delivery
    run_section ink-retrospective-gate
    run_section grasp-empty-synthesis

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
define-state-failures)
# Exercise the production Define recipe, including a real argument-size failure.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "Define presents consensus without hard-coded Claude attribution"
if python3 -I - "$PROJECT_ROOT" <<'PY_ATTRIBUTION'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    skill = entry.read_text(encoding='utf-8')
    template = skill.split('### Problem Definition Format', 1)[1].split('## Example Usage', 1)[0]
    example = skill.split('### Example 1:', 1)[1].split('### Example 2:', 1)[0]
    presentation = skill.split('### STEP 7:', 1)[1].split('\n---\n', 1)[0]
    banner = skill.split('Provider Availability:\n', 1)[1].split('\n\n', 1)[0]
    for name, section in (('result template', template), ('worked example', example)):
        if re.findall(r'^[ \t]*### ([^\n]*Synthesis[^\n]*)$', section, re.M) != ['Consensus Synthesis']:
            failures.append(f'{tree}: wrong synthesis heading in the {name}')
    if '`synthesizer:`' not in presentation or 'final consensus footer' not in presentation:
        failures.append(f'{tree}: presentation does not use the synthesis source in the report')
    if banner != '${provider_availability}':
        failures.append(f'{tree}: the availability banner includes a fixed provider row')
if failures:
    raise SystemExit('\n'.join(failures))
PY_ATTRIBUTION
then test_pass; else test_fail "Define should use the validated report for synthesis attribution"; fi

test_case "failed writes stop later operations and presentation in each host recipe"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checked = 0
operations = ['write_decision', 'update_context', 'update_metrics']
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    section = entry.read_text().split('### STEP 6:', 1)[1].split('### STEP 7:', 1)[0]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for strict in (False, True):
        for conditional in (False, True):
            for failing in ['none'] + operations:
                with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                    directory = Path(temporary)
                    plugin = directory / 'plugin'
                    (plugin / 'scripts').mkdir(parents=True)
                    helper = plugin / 'scripts/state-manager.sh'
                    helper.write_text('#!/bin/sh\n'
                                      'printf "%s\\n" "$1" >> "$STATE_CALLS"\n'
                                      '[ "$1" != "$FAIL_OPERATION" ] || exit 23\n'
                                      'printf "%s\\n" "$1" >> "$STATE_SAVED"\n')
                    helper.chmod(0o755)
                    synthesis = directory / 'synthesis.md'
                    synthesis.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
                    calls, saved = directory / 'calls', directory / 'saved'
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                               SYNTHESIS_FILE=str(synthesis), STATE_CALLS=str(calls),
                               STATE_SAVED=str(saved), FAIL_OPERATION=failing)
                    program = recipe + '\nprintf "presentation reached\\n"'
                    if conditional:
                        program = '(\n' + program + '\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', '-euc' if strict else '-c', program], env=env,
                                            cwd=directory, capture_output=True, text=True, timeout=10)
                    expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                    assert calls.read_text().splitlines() == expected, (tree, failing, result.stderr)
                    persisted = saved.read_text().splitlines() if saved.exists() else []
                    assert persisted == (operations if failing == 'none' else expected[:-1])
                    assert (result.returncode == 0) == (failing == 'none'), (tree, failing, strict, conditional)
                    assert ('presentation reached' in result.stdout) == (failing == 'none')
                    checked += 1
print(f'{checked}/{checked} production recipe controls passed')
PY_CONTROLS
then test_pass; else test_fail "Define continued after a failed state operation"; fi

test_case "a fresh shell cannot save Define state without the validated report"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REPORT'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    skill = entry.read_text()
    for step in ('### STEP 6:', '## Post-Definition: State Update'):
        section = skill.split(step, 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        for report in ('unset', 'missing', 'empty', 'directory', 'valid'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                directory = Path(temporary)
                scripts = directory / 'scripts'
                scripts.mkdir()
                calls = directory / 'calls'
                helper = ('#!/bin/sh\n'
                          'if [ "$1" = update_roadmap ]; then\n'
                          '  [ "$2" = --from-synthesis ] && [ "$3" = "$SYNTHESIS_FILE" ] &&\n'
                          '    [ -f "$3" ] && [ -r "$3" ] && [ -s "$3" ] || exit 1\n'
                          'fi\n'
                          'printf "%s\\n" "$1" >> "$STATE_CALLS"\n')
                for script in ('state-manager.sh', 'octo-state.sh'):
                    (scripts / script).write_text(helper)
                    (scripts / script).chmod(0o755)
                source = directory / 'validated report.md'
                if report == 'directory':
                    source.mkdir()
                elif report == 'empty':
                    source.touch()
                elif report == 'valid':
                    source.write_text('## Problem Definition\nPersist requirements.\n')
                env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(directory),
                           CODEX_PLUGIN_ROOT=str(directory), STATE_CALLS=str(calls))
                env.pop('SYNTHESIS_FILE', None)
                if report != 'unset':
                    env['SYNTHESIS_FILE'] = str(source)
                for shell_options in ([], ['-euo', 'pipefail']):
                    calls.unlink(missing_ok=True)
                    result = subprocess.run(['bash', *shell_options, '-c', recipe], cwd=directory, env=env,
                                            capture_output=True, text=True, timeout=10)
                    expected = []
                    if report == 'valid':
                        expected = (['update_context', 'update_metrics'] if step.startswith('###')
                                    else ['update_roadmap', 'update_state'])
                    actual = calls.read_text().splitlines() if calls.exists() else []
                    if actual != expected or (result.returncode == 0) != (report == 'valid'):
                        failures.append(f'{tree}, {step}, {report}, {shell_options}: '
                                        f'exit={result.returncode}, writes={actual}, stderr={result.stderr.strip()}')
                    checked += 1
if failures:
    raise SystemExit(f'{len(failures)}/{checked} controls failed:\n' + '\n'.join(failures))
print(f'{checked}/{checked} report readback controls passed')
PY_REPORT
then test_pass; else test_fail "Define saved state after losing its validated report"; fi

test_case "real oversized context does not increment completion; ordinary context persists"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REAL'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
section = (root / '.claude/skills/flow-define/SKILL.md').read_text().split('### STEP 6:', 1)[1]
recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    directory = Path(temporary)
    synthesis = directory / 'synthesis.md'
    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
               SYNTHESIS_FILE=str(synthesis), OCTOPUS_WORKFLOW_STATE_DIR=str(directory / 'state'))
    subprocess.run([str(root / 'scripts/state-manager.sh'), 'init_state'], env=env,
                   cwd=directory, capture_output=True, check=True)
    state_file = directory / 'state/state.json'
    initial = state_file.read_bytes()
    synthesis.write_text('## Problem Definition\n' + 'A' * 4194304 + '\nPersist requirements.\n')
    failed = subprocess.run(['bash', '-c', recipe], env=env, cwd=directory,
                            capture_output=True, text=True, timeout=30)
    assert failed.returncode != 0, failed.stdout
    assert state_file.read_bytes() == initial, 'Failed context changed state or completion'
    synthesis.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
    succeeded = subprocess.run(['bash', '-c', recipe], env=env, cwd=directory,
                               capture_output=True, text=True, timeout=10)
    assert succeeded.returncode == 0, succeeded.stderr
    state = json.loads(state_file.read_text())
    assert 'using PostgreSQL' in state['context']['define']
    assert state['metrics']['phases_completed'] == 1
    assert len(state['decisions']) == 1 and state['decisions'][0]['phase'] == 'define'
print('Real failure leaves completion unchanged; successful retry persists context and decision once.')
PY_REAL
then test_pass; else test_fail "Define hid a real context failure or broke successful persistence"; fi
    ;;

discover-state-failures)
# Execute Discover's shared production recipe with inert persistence failures.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "invalid synthesis and failed writes stop presentation and later writes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
entry = root / 'skills/flow-discover/references/synthesize.md'
section = entry.read_text().split('### STEP 7:', 1)[1]
blocks = re.findall(r'```bash\n(.*?)\n```', section, re.S)
assert len(blocks) == 2, 'Expected the actual validation and state-write recipes'
recipe = '\n'.join(blocks)
operations = ['update_context_stdin:discover', 'update_metrics:provider:agy',
              'update_metrics:provider:codex', 'update_metrics:phases_completed']
reports = {
    'valid': ('## Key Findings\nverified findings\n', 'verified findings'),
    'late_findings': ('## Executive Summary\nsummary\n' + 'intro\n' * 52
                      + '## Key Findings\n\nfirst\nsecond\nthird\nfourth\n'
                      + '## Themes & Patterns\nother section\n', 'first second third'),
    'legacy_summary': ('## Summary\nlegacy result\n## Sources\nsource\n', 'legacy result'),
    'executive_summary': ('## Executive Summary\nexecutive result\n', 'executive result'),
    'subsections': ('## Key Findings\n### Latency\nrequests got faster\n'
                    '### Cost\nless compute\n## Sources\nsource only\n',
                    'requests got faster less compute'),
    'heading_only': ('## Key Findings\n### Latency fell by 30% [inference]\n'
                     '### Cost fell by 20% [inference]\n',
                     'Latency fell by 30% [inference] Cost fell by 20% [inference]'),
    'mixed_subsections': ('## Key Findings\n### Latency fell by 30% [inference]\n'
                          '### Cost\nless compute\n## Sources\nsource only\n',
                          'Latency fell by 30% [inference] less compute'),
    'no_context': ('## Sources\nsource only\n', None),
    'blank_context': ('## Key Findings\n  \n## Sources\nsource only\n', None),
}
scenarios = [('valid', value) for value in ['none'] + operations] + [
    (kind, 'none') for kind in reports if kind != 'valid'
] + [('missing', 'none'), ('empty', 'none'), ('directory', 'none')]
failures = []
checked = 0
for strict in (False, True):
    for conditional in (False, True):
        for synthesis_kind, failing in scenarios:
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                temporary = Path(temporary)
                plugin = temporary / 'plugin'
                (plugin / 'scripts').mkdir(parents=True)
                calls = temporary / 'calls'
                saved = temporary / 'saved'
                context = temporary / 'context'
                helper = plugin / 'scripts/state-manager.sh'
                helper.write_text('#!/bin/sh\n'
                                  'operation="$1:$2"\n'
                                  '[ "$operation" != update_metrics:provider ] || operation="$operation:$3"\n'
                                  'printf "%s\\n" "$operation" >> "$STATE_CALLS"\n'
                                  '[ "$operation" != "$FAIL_OPERATION" ] || exit 23\n'
                                  'if [ "$operation" = update_context_stdin:discover ]; then cat > "$STATE_CONTEXT"; fi\n'
                                  'printf "%s\\n" "$operation" >> "$STATE_SAVED"\n')
                helper.chmod(0o755)
                synthesis = temporary / 'synthesis.md'
                report, expected_context = reports.get(synthesis_kind, (None, None))
                if report is not None:
                    synthesis.write_text(report)
                elif synthesis_kind == 'empty':
                    synthesis.touch()
                elif synthesis_kind == 'directory':
                    synthesis.mkdir()
                env = dict(os.environ, OCTO_ROOT=str(plugin), SYNTHESIS_FILE=str(synthesis),
                           STATE_CALLS=str(calls), STATE_SAVED=str(saved), STATE_CONTEXT=str(context),
                           FAIL_OPERATION=failing,
                           FLEET_OUTPUT='codex|coding\nagy|research\ncodex|duplicate')
                program = recipe + '\nprintf "presentation reached\\n"'
                if conditional:
                    program = '(\n' + program + '\n) && exit 0; exit $?'
                result = subprocess.run(['bash', '-euo', 'pipefail', '-c', program] if strict else ['bash', '-c', program],
                                        env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                observed = calls.read_text().splitlines() if calls.exists() else []
                persisted = saved.read_text().splitlines() if saved.exists() else []
                success = expected_context is not None and failing == 'none'
                if expected_context is None:
                    expected = []
                    expected_saved = []
                elif failing == 'none':
                    expected = operations
                    expected_saved = operations
                else:
                    index = operations.index(failing)
                    expected = operations[:index + 1]
                    expected_saved = operations[:index]
                actual_context = context.read_text() if context.exists() else None
                if failing == 'update_context_stdin:discover':
                    expected_context = None
                if not ((result.returncode == 0) == success and observed == expected and
                        persisted == expected_saved and actual_context == expected_context and
                        ('presentation reached' in result.stdout) == success):
                    failures.append(f'{synthesis_kind=} {failing=} {strict=} {conditional=} '
                                    f'exit={result.returncode} writes={observed} saved={persisted} context={actual_context!r}')
                checked += 1
print(f'{checked - len(failures)}/{checked} actual Discover recipe controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Discover continued after invalid synthesis or failed state writes"; fi

test_case "Discover saves long finding lines without losing context or completion"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LONG_FINDINGS'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
manager = root / 'scripts/state-manager.sh'
long_line = 'Résumé 漢字 ' * 32768 + 'last finding'
for tree in ('skills', 'codex-skills'):
    source = (root / tree / 'flow-discover/references/synthesize.md').read_text()
    section = source.split('### STEP 7:', 1)[1]
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', section, re.S))
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        report = project / 'synthesis.md'
        report.write_text(f'## Key Findings\n{long_line}\nsecond finding\n', encoding='utf-8')
        state = project / 'state'
        env = dict(os.environ, OCTO_ROOT=str(root), SYNTHESIS_FILE=str(report),
                   OCTOPUS_WORKFLOW_STATE_DIR=str(state), FLEET_OUTPUT='codex|research')
        subprocess.run([manager, 'init_state'], cwd=project, env=env,
                       check=True, capture_output=True, timeout=10)
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', recipe],
                                cwd=project, env=env, capture_output=True, text=True, timeout=10)
        assert result.returncode == 0, (tree, result.stderr)
        saved = json.loads((state / 'state.json').read_text())
        assert saved['context']['discover'] == long_line + ' second finding', tree
        assert saved['metrics']['provider_usage']['codex'] == 1, tree
        assert saved['metrics']['phases_completed'] == 1, tree
PY_LONG_FINDINGS
then test_pass; else test_fail "Discover failed to preserve long synthesis context"; fi

test_case "Discover guidance uses the synthesis path from the current run"
guidance_failures=()
for skill_tree in skills codex-skills; do
    guidance_path="$PROJECT_ROOT/$skill_tree/flow-discover/references/guidance.md"
    guidance="$(<"$guidance_path")"
    if [[ "$guidance" != *'Read `$SYNTHESIS_FILE`'* \
       || "$guidance" != *'Full research saved to: <full synthesis path for this run>'* ]] \
       || grep -E '(discover|probe)-synthesis-[^[:space:]]*\.md' "$guidance_path"; then
        guidance_failures+=("$skill_tree")
    fi
done
if [[ ${#guidance_failures[@]} -eq 0 ]]; then
    test_pass
else
    test_fail "Discover guidance does not consistently use SYNTHESIS_FILE in: ${guidance_failures[*]}"
fi

test_case "Discover uses one preparation banner per context"
if python3 -I - "$PROJECT_ROOT" <<'PY_BANNERS'
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
for tree in ('skills', 'codex-skills'):
    references = root / tree / 'flow-discover/references'
    prepare = (references / 'prepare.md').read_text()
    guidance = (references / 'guidance.md').read_text()
    examples = re.findall(r'^```[^\n]*\n(.*?)^```[ \t]*$', prepare, re.M | re.S)
    for context in ('Dev', 'Knowledge'):
        banners = [block for block in examples if f'[{context}] Discover Phase:' in block]
        if len(banners) != 1 or len(re.findall(r'^.* Antigravity CLI:', banners[0], re.M)) != 1:
            failures.append(f'{tree}: expected one Antigravity row in the {context} banner')
        elif banners[0].count('Session: ${discover_session_id}') != 1:
            failures.append(f'{tree}: expected one resolved session ID in the {context} banner')
    checks = [block for block in examples if 'scripts/helpers/check-providers.sh' in block]
    if len(checks) != 1:
        failures.append(f'{tree}: expected one provider preflight')
    else:
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory)
            (fixture / 'scripts/lib').mkdir(parents=True)
            (fixture / 'scripts/helpers').mkdir()
            (fixture / 'scripts/lib/session-id.sh').symlink_to(root / 'scripts/lib/session-id.sh')
            (fixture / 'scripts/helpers/check-providers.sh').write_text('printf "provider fixture\\n"\n')
            cases = (
                ({"CLAUDE_CODE_SESSION_ID": "claude-session"}, "Session: claude-session"),
                ({"CODEX_SESSION_ID": "codex-session"}, "Session: codex-session"),
                ({"OCTOPUS_HOST": "codex", "CODEX_TASK_ID": "codex-task",
                  "CLAUDE_SESSION_ID": "wrong-host"}, "Session: codex-task"),
                ({}, None),
            )
            for host, expected in cases:
                result = subprocess.run(['bash', '-eu', '-c', checks[0]],
                                        env=dict(host, PATH=os.environ['PATH'], OCTO_ROOT=directory),
                                        text=True, capture_output=True)
                expected_lines = ([expected] if expected else []) + ['provider fixture']
                if result.returncode or result.stdout.splitlines() != expected_lines:
                    failures.append(f'{tree}: unexpected session and provider preflight output for {host}')
    if ('{{VISUAL_INDICATORS}}' in guidance or 'CLAUDE OCTOPUS ACTIVATED' in guidance
            or 'skills/flow-discover/references/prepare.md' not in guidance):
        failures.append(f'{tree}: supplemental guidance must refer to the preparation banners')

for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_BANNERS
then test_pass; else test_fail "Discover preparation and guidance disagree about the banner"; fi

for skill_tree in skills codex-skills; do
    test_case "$skill_tree synthesis passes its output path to a fresh shell"
    synthesis_reference="$PROJECT_ROOT/$skill_tree/flow-discover/references/synthesize.md"
    path_recipe="$(sed -n '/^SYNTHESIS_FILE=/,/^```/ { /^```/d; p; }' "$synthesis_reference")"
    fixture_run_id='flow-1700000000-0123456789abcdef0123456789abcdef'
    expected_path="$HOME/.claude-octopus/results/probe-synthesis-${fixture_run_id}.md"
    if assignment="$(RUN_ID="$fixture_run_id" bash -eu -c $'mkdir() { return 0; }\n'"$path_recipe")" &&
       [[ "$assignment" == SYNTHESIS_FILE=* ]] &&
       restored_path="$(bash -eu -c "$assignment"$'\nprintf "%s" "${SYNTHESIS_FILE:?}"')" &&
       [[ "$restored_path" == "$expected_path" ]]; then
        test_pass
    else
        test_fail "The synthesis recipe did not pass its exact path to a fresh shell"
    fi
done

test_case "Discover validates URLs and frames content in fresh shells"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SECURITY'
import os
from pathlib import Path
import re
import subprocess
import sys

root, scratch = map(Path, sys.argv[1:])
failures = []
checked = 0
for tree in ('skills', 'codex-skills'):
    reference = root / tree / 'flow-discover/references/security.md'
    *prepare, frame = re.findall(
        r'^[ \t]*```bash\n(.*?)^[ \t]*```$', reference.read_text(), re.M | re.S
    )
    prepare = '\n'.join(prepare)
    source_url = 'https://example.com/article'
    payload = 'Example article content.'
    scenarios = (
        ('public URL', prepare, source_url, root, payload, (source_url,)),
        ('social URL', prepare, 'https://x.com/example/status/42',
         root, payload, ('https://api.fxtwitter.com/example/status/42',)),
        ('HTTP URL', prepare, 'http://example.com/', root, payload, None),
        ('invalid social path', prepare, 'https://x.com/example', root, payload, None),
        ('missing validation library', prepare, source_url, scratch, payload, None),
        ('framed content', frame, source_url, root, payload,
         ('---BEGIN UNTRUSTED CONTENT---', f'URL: {source_url}', payload,
          '---END UNTRUSTED CONTENT---')),
        ('empty content', frame, source_url, root, '', None),
        ('missing framing library', frame, source_url, scratch, payload, None),
    )
    for strict in ((), ('-euo', 'pipefail')):
        for name, recipe, url, plugin_root, content, expected in scenarios:
            env = dict(os.environ, OCTO_ROOT=str(plugin_root), url=url,
                       source_url=url, raw_content=content)
            env.pop('BASH_ENV', None)
            result = subprocess.run(
                ['bash', *strict, '-c', recipe + '\nprintf "recipe finished\\n"'],
                cwd=scratch, env=env, capture_output=True, text=True, timeout=10,
            )
            lines = result.stdout.splitlines()
            finished = lines[-1:] == ['recipe finished']
            if expected is None:
                passed = result.returncode != 0 and not lines
            else:
                passed = (result.returncode == 0 and finished and not result.stderr
                          and all(line in lines for line in expected))
                if recipe == prepare:
                    passed = passed and lines[:-1] == list(expected)
            if not passed:
                failures.append(f'{tree} {name} {strict}: exit={result.returncode}, '
                                f'stdout={result.stdout!r}, stderr={result.stderr!r}')
            checked += 1
print(f'{checked - len(failures)}/{checked} Discover external-content recipe controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_SECURITY
then test_pass; else test_fail "Discover could not validate a URL or frame fetched content"; fi
    ;;

deliver-state-failures)
# Execute the delivered skill recipes with failing persistence helpers.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "failed state operations stop completion and shipping guidance"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-deliver/SKILL.md'
    if not entry.exists():
        if tree == 'codex-skills':
            continue
        raise AssertionError(f'Missing maintained skill entry: {entry}')
    text = entry.read_text()
    for section, operations in (
        ('### STEP 6: Update State', ['update_context', 'update_metrics', 'show_summary']),
        ('## Post-Delivery: Route to Ship', ['update_state']),
    ):
        recipe = re.search(r'```bash\n(.*?)\n```', text.split(section, 1)[1], re.S)[1]
        for strict in (False, True):
            for conditional in (False, True):
                for failing in ['none'] + operations:
                    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                        temporary = Path(temporary)
                        plugin = temporary / 'plugin'
                        helpers = plugin / 'scripts/helpers'
                        helpers.mkdir(parents=True)
                        for helper in ('workflow-result.sh', 'read-verified-workflow-report.py'):
                            (helpers / helper).symlink_to(root / 'scripts/helpers' / helper)
                        calls = temporary / 'calls'
                        # Record only successful writes as durable state. A failure
                        # must retain those writes and prevent subsequent operations.
                        saved = temporary / 'saved'
                        helper_text = ('#!/bin/sh\n'
                                       'printf "%s\\n" "$1" >> "$STATE_CALLS"\n'
                                       '[ "$1" != "$FAIL_OPERATION" ] || exit 23\n'
                                       'printf "%s\\n" "$1" >> "$SAVED_STATE"\n')
                        for name in ('state-manager.sh', 'octo-state.sh'):
                            helper = plugin / 'scripts' / name
                            helper.write_text(helper_text)
                            helper.chmod(0o755)
                        validation = temporary / 'validation.md'
                        validation.write_text('## Summary\nPass\nreview accepted\n')
                        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                                   VALIDATION_PLUGIN_ROOT=str(plugin),
                                   VALIDATION_FILE=str(validation),
                                   VALIDATION_SHA256=hashlib.sha256(validation.read_bytes()).hexdigest(), STATE_CALLS=str(calls),
                                   SAVED_STATE=str(saved), FAIL_OPERATION=failing)
                        program = recipe + '\nprintf "completion reached\\n"'
                        if conditional:
                            program = '(\n' + program + '\n) && exit 0; exit $?'
                        result = subprocess.run(['bash', '-euc' if strict else '-c', program],
                                                env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                        observed = calls.read_text().splitlines() if calls.exists() else []
                        persisted = saved.read_text().splitlines() if saved.exists() else []
                        expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                        expected_saved = operations if failing == 'none' else expected[:-1]
                        completion = any(marker in result.stdout for marker in
                                         ('completion reached', 'Session Complete', 'WORKFLOW COMPLETE', 'Project ready!'))
                        valid = ((result.returncode == 0) == (failing == 'none') and
                                 observed == expected and persisted == expected_saved and
                                 completion == (failing == 'none'))
                        if not valid:
                            failures.append(f'{tree}: {section}, fail={failing}, strict={strict}, '
                                            f'conditional={conditional}, exit={result.returncode}, '
                                            f'calls={observed}, saved={persisted}, completion={completion}')
                        checked += 1
print(f'{checked - len(failures)}/{checked} actual Deliver state controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Deliver continued after a failed state operation"; fi
test_case "fresh shells require the validated report bytes before state writes or PR comments"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REPORT'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
with tempfile.TemporaryDirectory(dir=sys.argv[2], prefix='deliver report ') as temporary:
    directory = Path(temporary)
    scripts = directory / 'scripts'
    scripts.mkdir()
    helpers = scripts / 'helpers'
    helpers.mkdir()
    for helper in ('workflow-result.sh', 'read-verified-workflow-report.py'):
        (helpers / helper).symlink_to(root / 'scripts/helpers' / helper)
    side_effect = directory / 'side effect'
    for helper, script in (
        ('state-manager.sh', 'printf "%s\\n" "$1" >> "$SIDE_EFFECT"'),
        ('safe-gh-comment.sh', 'cat >> "$SIDE_EFFECT"'),
    ):
        path = scripts / helper
        path.write_text(f'#!/bin/bash\n{script}\n')
        path.chmod(0o755)
    valid = directory / 'validated report.md'
    valid.write_text('## Status: COMPLETE\n## Summary\nPass\nValidated review\n')
    no_summary = directory / 'validated report without summary.md'
    no_summary.write_text('## Status: COMPLETE\nValidated review\n')
    empty = directory / 'empty.md'
    empty.touch()
    unrelated = directory / 'delivery-newer.md'
    unrelated.write_text('## Summary\nPass\nUnrelated review\n')
    replaced = directory / 'replaced.md'
    replaced.write_bytes(unrelated.read_bytes())
    linked = directory / 'linked.md'
    linked.symlink_to(valid)
    valid_digest = hashlib.sha256(valid.read_bytes()).hexdigest()
    no_summary_digest = hashlib.sha256(no_summary.read_bytes()).hexdigest()
    git_and_gh = """
git() { echo feature; }
gh() {
    case "$1 $2" in
        'pr list') echo 123 ;;
        'repo view') echo test/example ;;
        *) return 1 ;;
    esac
}
"""
    for tree in ('.claude/skills', 'skills', 'codex-skills'):
        text = (root / tree / 'flow-deliver/SKILL.md').read_text()
        for section in ('### STEP 6: Update State', '#### Post to PR'):
            recipe = re.search(r'```bash\n(.*?)\n```', text.split(section, 1)[1], re.S)[1]
            for shell in ('-c', '-euo'):
                for report, digest, plugin, admitted in (
                    (None, valid_digest, directory, False), ('', valid_digest, directory, False),
                    (directory / 'missing.md', valid_digest, directory, False),
                    (directory, valid_digest, directory, False), (empty, valid_digest, directory, False),
                    (valid, None, directory, False), (valid, '0' * 64, directory, False),
                    (replaced, valid_digest, directory, False), (linked, valid_digest, directory, False),
                    (valid, valid_digest, None, False), (valid, valid_digest, directory, True),
                    (no_summary, no_summary_digest, directory, True),
                ):
                    # A later shell can point at another installed version.
                    stale_plugin = directory / 'other installation'
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(stale_plugin), CODEX_PLUGIN_ROOT=str(stale_plugin),
                               SIDE_EFFECT=str(side_effect))
                    env.pop('VALIDATION_FILE', None)
                    env.pop('VALIDATION_SHA256', None)
                    env.pop('VALIDATION_PLUGIN_ROOT', None)
                    if plugin is not None:
                        env['VALIDATION_PLUGIN_ROOT'] = str(plugin)
                    if digest is not None:
                        env['VALIDATION_SHA256'] = digest
                    if report is not None:
                        env['VALIDATION_FILE'] = str(report)
                    flags = ['-euo', 'pipefail', '-c'] if shell == '-euo' else ['-c']
                    program = git_and_gh + '(\n' + recipe + '\nprintf "completion reached\\n"\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', *flags, program], env=env, cwd=directory,
                                            capture_output=True, text=True, timeout=10)
                    effect = side_effect.read_text() if side_effect.exists() else ''
                    side_effect.unlink(missing_ok=True)
                    expected_effect = ('Validated review' in effect and 'Unrelated review' not in effect
                                       if section == '#### Post to PR'
                                       else effect.splitlines() == ['update_context', 'update_metrics', 'show_summary'])
                    if admitted:
                        passed = result.returncode == 0 and 'completion reached' in result.stdout and expected_effect
                    else:
                        passed = (result.returncode != 0 and 'completion reached' not in result.stdout
                                  and not effect and 'validated report' in result.stderr.lower())
                    if not passed:
                        failures.append(f'{tree}: {section}, {shell}, report={report!r}, digest={digest!r}, exit={result.returncode}, '
                                        f'evidence={effect!r}, stderr={result.stderr.strip()!r}')
                    checked += 1
print(f'{checked - len(failures)}/{checked} Deliver report handoff controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_REPORT
then test_pass; else test_fail "Deliver accepted a missing or unreadable validated report"; fi
test_case "actual summary reads fail without printing success-shaped output"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SUMMARY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
helper = root / 'scripts/state-manager.sh'
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    directory = Path(temporary)
    env = dict(os.environ, OCTOPUS_WORKFLOW_STATE_DIR=str(directory))
    subprocess.run([str(helper), 'init_state'], env=env, capture_output=True, check=True)
    state_file = directory / 'state.json'
    original = state_file.read_text()
    good = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
    assert good.returncode == 0 and 'Active Blockers: 0' in good.stdout
    baseline = json.loads(original)
    malformed_records = (
        {"decisions": "three"},
        {"decisions": {"one": {}}},
        {"decisions": [{}, None]},
        {"decisions": [{}, True]},
        {"blockers": [{"status": "active"}, None]},
        {"blockers": [{"status": "active"}, False]},
    )
    for sections in malformed_records:
        saved = json.dumps(dict(baseline, **sections))
        state_file.write_text(saved)
        result = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True)
        assert result.returncode != 0 and not result.stdout, (sections, result.returncode, result.stdout)
        assert "Expected workflow " in result.stderr, result.stderr
        assert state_file.read_text() == saved
    corruptions = ('', ' \n\t', 'invalid JSON', original + original,
                   json.dumps(dict(baseline, blockers={})),
                   json.dumps(dict(baseline, blockers='active')),
                   json.dumps(dict(baseline, blockers=None)),
                   json.dumps({key: value for key, value in baseline.items() if key != 'blockers'}))
    for corrupted in corruptions:
        state_file.write_text(corrupted)
        result = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
        assert result.returncode != 0 and not result.stdout, (result.returncode, result.stdout)
    legacy = {key: value for key, value in baseline.items() if key != "decisions"}
    for sections in (legacy, dict(legacy, decisions=None)):
        state_file.write_text(json.dumps(sections))
        empty = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True, check=True)
        assert empty.stdout == good.stdout, empty.stdout
    state_file.write_text(json.dumps(dict(baseline, decisions=[{}, {}],
                                         blockers=[{"status": "active"}, {"status": "resolved"}])))
    counted = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True, check=True)
    assert "Decisions: 2" in counted.stdout and "Active Blockers: 1" in counted.stdout, counted.stdout
    state_file.write_text(original)
    restored = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
    assert restored.returncode == 0 and restored.stdout == good.stdout
    total = len(corruptions) + len(malformed_records) + 5
    print(f'{total}/{total} production summary controls passed')
PY_SUMMARY
then test_pass; else test_fail "summary read failure was hidden"; fi
test_case "resume a failed summary without repeating successful metrics writes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_RETRY'
import json
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
helper = root / 'scripts/state-manager.sh'
for tree in ('.claude/skills', 'skills'):
    text = (root / tree / 'flow-deliver/SKILL.md').read_text()
    section = text.split('### STEP 6:', 1)[1].split('### STEP 7:', 1)[0]
    assert 'resume at the failed operation' in section
    assert 'Do not repeat successful context or' in section
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    resume = recipe.split('# Display final state summary', 1)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        directory = Path(temporary)
        validation = directory / 'validation.md'
        validation.write_text('## Summary\nPass\nreview accepted\n')
        env = dict(os.environ, VALIDATION_PLUGIN_ROOT=str(root),
                   VALIDATION_FILE=str(validation), VALIDATION_SHA256=hashlib.sha256(validation.read_bytes()).hexdigest(),
                   OCTOPUS_WORKFLOW_STATE_DIR=str(directory / 'state'))
        subprocess.run([str(helper), 'init_state'], env=env, capture_output=True, check=True)
        state_file = directory / 'state/state.json'
        state = json.loads(state_file.read_text())
        state['blockers'] = None
        state_file.write_text(json.dumps(state))
        failed = subprocess.run(['bash', '-euc', recipe], env=env, capture_output=True, text=True)
        state = json.loads(state_file.read_text())
        assert failed.returncode != 0 and state['metrics']['phases_completed'] == 1
        assert state['context']['deliver'].strip() == 'Pass review accepted'
        state['blockers'] = []
        state_file.write_text(json.dumps(state))
        before = state_file.read_bytes()
        retried = subprocess.run(['bash', '-euc', resume], env=env, capture_output=True, text=True)
        assert retried.returncode == 0 and 'Active Blockers: 0' in retried.stdout
        assert state_file.read_bytes() == before, 'summary retry repeated a successful write'
print('2/2 production failed-summary resume controls passed')
PY_RETRY
then test_pass; else test_fail "summary retry repeated successful writes"; fi
test_case "shipping completes only the recorded Deliver phase"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SHIP'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
helper = root / 'scripts/octo-state.sh'
env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root))
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-deliver/SKILL.md').read_text()
    section = text.split('## Post-Delivery: Route to Ship', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for phase in ('3', '4', '5', 'malformed'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            project = Path(directory)
            subprocess.run([helper, 'init_project'], cwd=project, env=env,
                           capture_output=True, check=True, timeout=10)
            state = project / '.octo/STATE.md'
            if phase == 'malformed':
                state.write_text(state.read_text().replace('**Current Phase:** 1', '**Current Phase:** unknown'))
            else:
                setup = subprocess.run([helper, 'update_state', '--phase', phase, '--status', 'in_progress'],
                                       cwd=project, env=env, text=True, capture_output=True, timeout=10)
                assert setup.returncode == 0, setup.stderr
            before = state.read_bytes()
            result = subprocess.run(['bash', '-euc', recipe], cwd=project, env=env, text=True,
                                    capture_output=True, timeout=10)
            if phase == '4':
                status = subprocess.check_output([helper, 'get_phase_status', '4'], cwd=project,
                                                 env=env, text=True, timeout=10).strip()
                valid = result.returncode == 0 and status == 'complete' and 'Project ready!' in result.stdout
            else:
                valid = (result.returncode != 0 and state.read_bytes() == before
                         and 'Project ready!' not in result.stdout and 'phase' in result.stderr.lower())
            if not valid:
                failures.append(f'{tree}: phase {phase}: exit={result.returncode}, {result.stderr.strip()}')
            checked += 1
print(f'{checked - len(failures)}/{checked} Deliver shipping phase controls passed')
if failures:
    raise SystemExit('\n'.join(failures))
PY_SHIP
then test_pass; else test_fail "Deliver shipping completed the wrong phase"; fi
    ;;

ink-compact-delivery)
# Regression checks for compact /octo:ink delivery context.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null


# shellcheck source=/dev/null
source "$WORKFLOWS"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
WORKSPACE_DIR="$TEST_ROOT/workspace"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

make_payload() {
    local token="$1"
    local count="$2"
    local i
    for i in $(seq 1 "$count"); do
        printf '%s line %04d: repeated raw provider output for delivery regression\n' "$token" "$i"
    done
}

reset_results() {
    rm -rf "$RESULTS_DIR"
    mkdir -p "$RESULTS_DIR"
}

only_delivery_file() {
    local files=("$RESULTS_DIR"/delivery-*.md)
    [[ ${#files[@]} -eq 1 && -f "${files[0]}" ]] || return 1
    printf '%s\n' "${files[0]}"
}

reset_results
probe_file="$RESULTS_DIR/probe-synthesis-test.md"
grasp_file="$RESULTS_DIR/grasp-consensus-test.md"
tangle_file="$RESULTS_DIR/tangle-validation-test.md"

{
    echo "# Probe"
    echo "[Synthesis failed - raw results attached]"
    make_payload "PROBE_RAW" 180
} > "$probe_file"

printf '%s\n' "# Grasp" "Consensus: use bounded delivery context." > "$grasp_file"

{
    echo "# Tangle"
    echo "### Quality Gate: PASSED"
    make_payload "TANGLE_RAW" 180
    echo "RAW_TAIL_SHOULD_NOT_APPEAR"
} > "$tangle_file"

# shellcheck disable=SC2034
OCTOPUS_INK_FILE_CONTEXT_CHARS=900
# shellcheck disable=SC2034
OCTOPUS_INK_CONTEXT_CHARS=4200

test_case "compact delivery context is bounded and sanitizes failed synthesis markers"
context="$(build_ink_delivery_context "$tangle_file")"
if [[ ${#context} -le 5200 ]] && \
   [[ "$context" == *"## Source: Tangle Validation"* ]] && \
   [[ "$context" == *"## Source: Grasp Consensus"* ]] && \
   [[ "$context" == *"## Source: Probe Synthesis"* ]] && \
   [[ "$context" == *"Upstream phase synthesis failed; raw fallback omitted"* ]] && \
   [[ "$context" != *"[Synthesis failed - raw results attached]"* ]] && \
   [[ "$context" == *"truncated by ink delivery context"* ]] && \
   [[ "$context" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
    test_pass
else
    test_fail "compact delivery context did not stay bounded/sanitized"
fi

CYAN=""
GREEN=""
MAGENTA=""
NC=""
DRY_RUN=false
SUPPORTS_BATCH_COMMAND=false
OCTOPUS_REVIEW_4X10=false
AGY_EMPTY_SUCCESS=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
retrospective_ceremony() { :; }
score_cross_model_review() { echo "10:10:10:10"; }
format_review_scorecard() { :; }
write_structured_decision() { :; }
octopus_complete() { :; }
octo_provider_allowed() { return 0; }
agy() { :; }
run_agent_sync() {
    local provider="$1"
    local role="${4:-}"
    local phase="${5:-}"
    if [[ "$role" == "synthesizer" ]]; then
        printf '%s\n' "$provider" >> "$TEST_ROOT/synthesis-calls"
    fi
    if [[ "$provider" == "agy" && "$AGY_EMPTY_SUCCESS" == "true" ]]; then
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$role" == "synthesizer" && "$phase" == "ink" ]]; then
        printf '%s\n' "SONNET_SYNTHESIS_MARKER"
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$phase" == "ink" ]]; then
        printf '%s\n' \
            "Security: 10/10" \
            "Reliability: 10/10" \
            "Performance: 10/10" \
            "Accessibility: 10/10" \
            "No issues found."
        return 0
    fi
    return 1
}

test_case "ink fallback delivery does not attach raw phase artifacts"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ -n "$delivery_file" ]] && \
       [[ "$delivery_content" == *"Automated synthesis unavailable."* ]] && \
       [[ "$delivery_content" == *"Context policy: bounded excerpts"* ]] && \
       [[ "$delivery_content" != *"[Synthesis failed - raw results attached]"* ]] && \
       [[ "$delivery_content" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
        test_pass
    else
        test_fail "fallback delivery attached raw artifacts or propagated failed synthesis marker"
    fi
else
    test_fail "ink_deliver returned non-zero in fallback scenario"
fi

test_case "ink falls back when agy succeeds with empty synthesis"
AGY_EMPTY_SUCCESS=true
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"Automated synthesis unavailable."* ]]; then
        test_pass
    else
        test_fail "empty successful agy synthesis produced an empty delivery"
    fi
else
    test_fail "ink_deliver returned non-zero for empty successful agy synthesis"
fi

AGY_EMPTY_SUCCESS=false
_aggregate_pick_synth_agent() { echo "claude-sonnet"; }

test_case "ink synthesizes with the shared picker's claude-sonnet when agy is not chosen"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"SONNET_SYNTHESIS_MARKER"* ]] && \
       [[ "$delivery_content" != *"Automated synthesis unavailable."* ]]; then
        test_pass
    else
        test_fail "ink ignored the shared synthesis picker and used the fallback stub"
    fi
else
    test_fail "ink_deliver returned non-zero with a claude-sonnet synthesizer"
fi

_aggregate_pick_synth_agent() { echo ""; }

test_case "ink falls back when the shared picker finds no synthesizer"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"Automated synthesis unavailable."* ]] && \
       [[ "$delivery_content" != *"SONNET_SYNTHESIS_MARKER"* ]]; then
        test_pass
    else
        test_fail "ink synthesized although the shared picker found no synthesizer"
    fi
else
    test_fail "ink_deliver returned non-zero when no synthesizer is available"
fi

# Exercise the real picker with an installed but disallowed provider.
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
# shellcheck disable=SC2034
OCTO_ALLOWED_PROVIDERS="codex claude"
claude() { :; }

test_case "ink's real picker honors the allowlist and selects Claude"
rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/synthesis-calls"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1 && \
   [[ "$(cat "$TEST_ROOT/synthesis-calls")" == "claude-sonnet" ]] && \
   delivery_file="$(only_delivery_file)" && \
   grep -q 'SONNET_SYNTHESIS_MARKER' "$delivery_file"; then
    test_pass
else
    test_fail "real picker did not use the allowed Claude synthesizer"
fi

unset -f octo_provider_allowed
for picker_state in loaded absent; do
    [[ "$picker_state" == loaded ]] || unset -f _aggregate_pick_synth_agent
    test_case "ink skips synthesis without authorization, picker $picker_state"
    rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/synthesis-calls"
    if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1 && \
       [[ ! -s "$TEST_ROOT/synthesis-calls" ]] && \
       delivery_file="$(only_delivery_file)" && \
       grep -q 'Automated synthesis unavailable.' "$delivery_file"; then
        test_pass
    else
        test_fail "ink attempted synthesis without an authorization helper"
    fi
done

for rejected_stage in review simplification synthesis; do
    test_case "ink rejects context-budget failure during $rejected_stage without publishing completion"
    if (
        rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/budget-rejected"
        SUPPORTS_BATCH_COMMAND=false
        [[ "$rejected_stage" != simplification ]] || SUPPORTS_BATCH_COMMAND=true
        octo_provider_allowed() { return 0; }
        _aggregate_pick_synth_agent() { echo claude-sonnet; }
        run_agent_sync() {
            local stage=review
            [[ "${4:-}" != synthesizer ]] || stage=synthesis
            [[ "$2" != 'Review the following code changes'* ]] || stage=simplification
            if [[ "$stage" == "$rejected_stage" ]]; then
                printf '%s\n' "$stage" > "$TEST_ROOT/budget-rejected"
                return 78
            fi
            printf 'Completed %s\n' "$stage"
        }
        rc=0
        ink_deliver "Audit the complete committed source" "$tangle_file" > "$TEST_ROOT/budget-output" 2>&1 || rc=$?
        [[ "$rc" == 78 && "$(cat "$TEST_ROOT/budget-rejected")" == "$rejected_stage" ]] &&
            ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
            ! grep -q 'Final document:' "$TEST_ROOT/budget-output"
    ); then test_pass; else test_fail "budget rejection became a completed delivery at $rejected_stage"; fi
done

for review_output in empty whitespace; do
    for strategy in fail summarize; do
        test_case "ink handles $review_output review output under $strategy strategy"
        if (
            rm -f "$RESULTS_DIR"/delivery-*.md
            OCTOPUS_OVERSIZE_STRATEGY="$strategy"
            SUPPORTS_BATCH_COMMAND=false
            _aggregate_pick_synth_agent() { echo claude-sonnet; }
            run_agent_sync() {
                if [[ "${4:-}" == code-reviewer ]]; then
                    [[ "$review_output" != whitespace ]] || printf ' \t\n'
                    return 0
                fi
                echo "Completed synthesis"
            }
            rc=0
            ink_deliver "Audit committed source" "$tangle_file" > "$TEST_ROOT/empty-review-output" 2>&1 || rc=$?
            if [[ "$strategy" == fail ]]; then
                [[ "$rc" -ne 0 ]] &&
                    ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
                    ! grep -q 'Final document:' "$TEST_ROOT/empty-review-output"
            else
                [[ "$rc" == 0 ]] && compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
            fi
        ); then test_pass; else test_fail "unexpected $review_output review disposition under $strategy"; fi
    done
done

for review_status in 1 42; do
    for review_output in empty partial; do
        for strategy in fail summarize; do
            test_case "ink handles failed review $review_status with $review_output output under $strategy"
            if (
                rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/failed-review-synthesis"
                # shellcheck disable=SC2034
                OCTOPUS_OVERSIZE_STRATEGY="$strategy"
                SUPPORTS_BATCH_COMMAND=false
                _aggregate_pick_synth_agent() { echo claude-sonnet; }
                run_agent_sync() {
                    if [[ "${4:-}" == code-reviewer ]]; then
                        [[ "$review_output" != partial ]] || echo 'Incomplete review'
                        return "$review_status"
                    fi
                    touch "$TEST_ROOT/failed-review-synthesis"
                    echo 'Completed synthesis'
                }
                rc=0
                ink_deliver "Audit committed source" "$tangle_file" > "$TEST_ROOT/failed-review-output" 2>&1 || rc=$?
                if [[ "$strategy" == fail ]]; then
                    [[ "$rc" == "$review_status" ]] &&
                        [[ ! -e "$TEST_ROOT/failed-review-synthesis" ]] &&
                        ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
                        ! grep -q 'Final document:' "$TEST_ROOT/failed-review-output"
                else
                    [[ "$rc" == 0 ]] && compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
                fi
            ); then test_pass; else test_fail "unexpected failed-review disposition under $strategy"; fi
        done
    done
done

for audit_fixture in stale empty; do
    test_case "committed audit uses the source prompt with $audit_fixture phase artifacts"
    if (
        reset_results
        if [[ "$audit_fixture" == stale ]]; then
            printf '%s\n' 'Summary for an earlier feature' > "$RESULTS_DIR/probe-synthesis-old.md"
        fi
        SUPPORTS_BATCH_COMMAND=true
        octo_provider_allowed() { return 0; }
        _aggregate_pick_synth_agent() { echo claude-sonnet; }
        run_agent_sync() {
            printf '%s\n' "$2" >> "$TEST_ROOT/audit-prompts"
            echo 'Completed audit stage'
        }
        rm -f "$TEST_ROOT/audit-prompts"
        ink_deliver "Review the committed change in export.py" "" --committed-audit > "$TEST_ROOT/audit-output" 2>&1 &&
            [[ "$(grep -c 'Review the committed change in export.py' "$TEST_ROOT/audit-prompts")" == 3 ]] &&
            ! grep -q 'earlier feature' "$TEST_ROOT/audit-prompts" &&
            delivery_file="$(only_delivery_file)" &&
            grep -q 'Context policy: committed audit prompt only' "$delivery_file"
    ); then
        test_pass
    else
        test_fail "committed audit did not use the committed source for all review stages"
    fi
done

test_case "ordinary deliver still requires results with an ambient audit setting"
if (
    reset_results
    ! OCTOPUS_INK_COMMITTED_AUDIT=1 ink_deliver "Deliver the feature" > "$TEST_ROOT/audit-output" 2>&1 &&
        ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
); then
    test_pass
else
    test_fail "an ambient audit setting changed ordinary delivery"
fi
    ;;

ink-retrospective-gate)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"



# shellcheck source=/dev/null
source "$WORKFLOWS"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
WORKSPACE_DIR="$TEST_ROOT/workspace"
RETROSPECTIVE_LOG="$TEST_ROOT/retrospective-calls"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
DRY_RUN=false
# shellcheck disable=SC2034
SUPPORTS_BATCH_COMMAND=false
# shellcheck disable=SC2034
OCTOPUS_REVIEW_4X10=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
score_cross_model_review() { echo "10:10:10:10"; }
format_review_scorecard() { :; }
write_structured_decision() { :; }
octopus_complete() { :; }
octo_provider_allowed() { return 1; }
run_agent_sync() { return 1; }
retrospective_ceremony() { printf '%s\n' "$2" >> "$RETROSPECTIVE_LOG"; }

retrospective_calls() {
    if [[ -f "$RETROSPECTIVE_LOG" ]]; then
        wc -l < "$RETROSPECTIVE_LOG" | tr -d '[:space:]'
    else
        echo 0
    fi
}

deliver_with_tangle_gate() {
    local gate_line="$1"
    local tangle_file="$RESULTS_DIR/tangle-validation-test.md"

    rm -rf "$RESULTS_DIR" "$RETROSPECTIVE_LOG"
    mkdir -p "$RESULTS_DIR"
    {
        echo "# Tangle"
        [[ -z "$gate_line" ]] || echo "$gate_line"
        echo "Implementation notes for the requested feature."
    } > "$tangle_file"

    ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1
}

test_case "tangle results without a quality gate line skip the failure retrospective"
if deliver_with_tangle_gate ""; then
    calls="$(retrospective_calls)"
    if [[ "$calls" == "0" ]]; then
        test_pass
    else
        test_fail "retrospective_ceremony ran $calls time(s) without a failed quality gate"
    fi
else
    test_fail "ink_deliver returned non-zero for tangle results without a quality gate line"
fi

test_case "tangle results with a passed quality gate skip the failure retrospective"
if deliver_with_tangle_gate "### Quality Gate: PASSED"; then
    calls="$(retrospective_calls)"
    if [[ "$calls" == "0" ]]; then
        test_pass
    else
        test_fail "retrospective_ceremony ran $calls time(s) after a passed quality gate"
    fi
else
    test_fail "ink_deliver returned non-zero for tangle results with a passed quality gate"
fi

test_case "tangle results with a failed quality gate run the failure retrospective once"
if deliver_with_tangle_gate "### Quality Gate: FAILED"; then
    calls="$(retrospective_calls)"
    if [[ "$calls" == "1" ]] && \
       [[ "$(cat "$RETROSPECTIVE_LOG")" == "Quality gate FAILED in tangle phase" ]]; then
        test_pass
    else
        test_fail "expected one failure retrospective, got $calls call(s)"
    fi
else
    test_fail "ink_deliver returned non-zero for tangle results with a failed quality gate"
fi
    ;;

grasp-empty-synthesis)
# Regression check: a zero-exit AGY call with no output is not a valid consensus.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

RESULTS_DIR="$TEST_TMP_DIR/results"
LOGS_DIR="$TEST_TMP_DIR/logs"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR"

# shellcheck disable=SC2034
CYAN=""
# shellcheck disable=SC2034
GREEN=""
# shellcheck disable=SC2034
MAGENTA=""
# shellcheck disable=SC2034
NC=""
# shellcheck disable=SC2034
DRY_RUN=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
octo_provider_allowed() { return 0; }
agy() { :; }
run_agent_sync() {
    local provider="$1"
    local role="${4:-}"
    local phase="${5:-}"
    if [[ "$provider" == "agy" && "$phase" == "grasp" ]]; then
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$role" == "synthesizer" && "${EMPTY_CLAUDE_SYNTHESIS:-false}" == "true" ]]; then
        return 0
    fi
    printf '%s\n' "Test perspective"
}

test_case "grasp falls back to Claude when agy succeeds with empty consensus"
if grasp_define "Define the requested feature" >/dev/null 2>&1; then
    consensus_file="$(ls -t "$RESULTS_DIR"/grasp-consensus-*.md 2>/dev/null | head -1)"
    consensus_content="$(cat "$consensus_file")"
    if [[ "$consensus_content" == *"synthesizer: claude-sonnet"* ]] && \
       [[ "$consensus_content" != *"Auto-consensus failed"* ]]; then
        test_pass
    else
        test_fail "empty successful agy synthesis did not fall back to Claude"
    fi
else
    test_fail "grasp_define returned non-zero for empty successful agy synthesis"
fi

test_case "grasp preserves perspectives when every synthesizer returns empty"
rm -f "$RESULTS_DIR"/grasp-consensus-*.md
if EMPTY_CLAUDE_SYNTHESIS=true grasp_define "Define the requested feature" >/dev/null 2>&1; then
    consensus_file="$(ls -t "$RESULTS_DIR"/grasp-consensus-*.md 2>/dev/null | head -1)"
    consensus_content="$(cat "$consensus_file")"
    if [[ "$consensus_content" == *"Auto-consensus failed - manual review required"* ]] && \
       [[ "$consensus_content" == *"Test perspective"* ]]; then
        test_pass
    else
        test_fail "empty synthesis from every provider produced an empty consensus"
    fi
else
    test_fail "grasp_define returned non-zero when every synthesizer returned empty"
fi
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
