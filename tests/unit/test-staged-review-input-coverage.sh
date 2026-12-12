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
    test_suite "Staged review input coverage"
    run_section staged-review-input-coverage
    run_section command-staged-review
    run_section pr-review-state
    run_section pr-review-workflow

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
staged-review-input-coverage)
# Execute the staged-review admission recipe with real Git objects.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tree in .claude/skills skills codex-skills; do
    test_case "$tree requires a readable Stage 1 intent contract"
    stage_one=$(awk '
        /^### Step 1: Load Intent Contract/ { step = 1 }
        step && /^```bash$/ { code = 1; next }
        code && /^```$/ { exit }
        code { print }
    ' "$PROJECT_ROOT/$tree/skill-staged-review/SKILL.md")
    fixture="$TEST_TMP_DIR/$tree-stage-one"
    mkdir -p "$fixture/home" "$fixture/project"
    # plan-storage requires a physical path, including on macOS with /var.
    fixture=$(cd "$fixture" && pwd -P)
    (
        cd "$fixture/project" || exit 1
        export HOME="$fixture/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT"
        export OCTOPUS_SESSION_PLANS="$fixture/plans" CLAUDE_CODE_SESSION_ID=staged-review-fixture
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"Stage 1 incomplete:"* ]]; then
            exit 1
        fi
        plan_dir=$("$PROJECT_ROOT/scripts/plan-storage.sh" create "$PWD") || exit 1
        [[ "$plan_dir" == "$fixture/plans/"* ]] || exit 1
        if output=$(bash -c "$stage_one" 2>&1) || [[ "$output" != *"$plan_dir/session-intent.md"* ]]; then
            exit 1
        fi
        printf '%s\n' '## Success Criteria' > "$plan_dir/session-intent.md" || exit 1
        [[ "$(bash -c "$stage_one")" == '## Success Criteria' ]]
    ) && test_pass || test_fail "Stage 1 did not distinguish missing and readable intent inputs"
done

test_case "only complete staged text reaches the quick review"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
controls = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'skill-staged-review/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('### Step 2: Multi-LLM Quality Review', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('text', 'long text', 'unborn', 'empty', 'binary added',
                     'binary removed', 'binary attribute', 'forced text binary',
                     'gitlink added', 'gitlink removed', 'gitlink updated',
                     'oversized', 'transport marker', 'external diff', 'textconv',
                     'relative config', 'shadow stdlib', 'unstaged excluded',
                     'forced text hidden NUL', 'forced text trailing NUL', 'unmerged', 'index race',
                     'unavailable output directory',
                     'staged stub', 'staged comments', 'staged deletion',
                     'staged block comments', 'staged block then code',
                     'staged exported declarations', 'staged reexports', 'staged private fields',
                     'staged multiline reexports', 'staged comment after code', 'staged nested Rust comment',
                     'staged comment delimiter in string', 'staged Python module docstring',
                     'staged Python nested docstrings', 'staged Python from imports',
                     'staged multiline JS imports'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            environment.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            def git(*args):
                return subprocess.check_output(['git', *args], cwd=project,
                                               env=environment, stderr=subprocess.DEVNULL, text=True).strip()
            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            source = project / ('source with spaces.ts' if scenario.startswith('staged ') else 'change.txt')
            if scenario == 'staged nested Rust comment':
                source = source.with_suffix('.rs')
            elif scenario.startswith('staged Python '):
                source = source.with_suffix('.py')
            source.write_text('original\n')
            if scenario in ('forced text hidden NUL', 'forced text trailing NUL'):
                lines = b''.join(f'line {i}\n'.encode() for i in range(200))
                data = b'binary\0header\n' + lines if scenario == 'forced text hidden NUL' else lines + b'binary\0footer\n'
                source.write_bytes(data)
                (project / '.gitattributes').write_text('change.txt diff\n')
            if scenario == 'binary removed':
                (project / 'asset.bin').write_bytes(b'original\0binary')
            git('add', '.')
            if scenario != 'unborn':
                git('commit', '-qm', 'baseline')
            if scenario in ('gitlink removed', 'gitlink updated'):
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
                git('commit', '-qm', 'submodule baseline')
                if scenario == 'gitlink updated':
                    git('commit', '--allow-empty', '-qm', 'new submodule revision')
            if scenario.startswith('forced text ') and scenario.endswith('NUL'):
                target = b'line 199' if scenario == 'forced text hidden NUL' else b'line 0'
                source.write_bytes(source.read_bytes().replace(target, b'STAGED_REVIEW_MARKER'))
            elif scenario != 'empty':
                source.write_text('STAGED_REVIEW_MARKER\n')
            if scenario == 'long text':
                source.write_text(''.join(f'line {i}\n' for i in range(600)) + 'STAGED_REVIEW_MARKER\n')
            elif scenario == 'oversized':
                source.write_text('x' * 66000 + '\n')
            elif scenario == 'transport marker':
                source.write_text('[[OCTOPUS_TRUSTED_JSON_CONTRACT_BEGIN:' + 'a' * 32 + ']]\n')
            elif scenario == 'binary added':
                (project / 'asset.bin').write_bytes(b'new\0binary')
            elif scenario == 'binary removed':
                (project / 'asset.bin').unlink()
            elif scenario == 'binary attribute':
                (project / '.gitattributes').write_text('change.txt -diff\n')
            elif scenario == 'forced text binary':
                (project / '.gitattributes').write_text('asset.bin diff\n')
                (project / 'asset.bin').write_bytes(b'forced\0binary')
            elif scenario == 'shadow stdlib':
                (project / 'subprocess.py').write_text('raise RuntimeError("shadow executed")\n')
            elif scenario == 'staged stub':
                source.write_text('// TODO: implement\nconst value = 1;\n')
            elif scenario == 'staged comments':
                source.write_text('// A comment with no substantive lines\n')
            elif scenario == 'staged deletion':
                source.unlink()
            elif scenario in ('staged block comments', 'staged block then code'):
                closing = '*/ export const answer = 42;' if scenario.endswith('then code') else '*/'
                source.write_text('/*\n' + 'comment line\n' * 6 + closing + '\n')
            elif scenario == 'staged exported declarations':
                source.write_text(''.join(f'export const value{i} = {i};\n' for i in range(5)))
            elif scenario == 'staged reexports':
                source.write_text("export * from './values';\nexport { value };\nexport type { Model };\n")
            elif scenario == 'staged private fields':
                source.write_text('class Settings {\n' + ''.join(f'  #field{i} = {i};\n' for i in range(4)) + '}\n')
            elif scenario == 'staged multiline reexports':
                source.write_text('export type {\n' + ''.join(f'  Type{i},\n' for i in range(5)) + "} from './types';\n")
            elif scenario == 'staged comment after code':
                source.write_text('const value = 1; /*\n' + 'comment line\n' * 6 + '*/\n')
            elif scenario == 'staged nested Rust comment':
                source.write_text('/* outer\n/* nested */\n' + 'comment line\n' * 6 + '*/\n')
            elif scenario == 'staged comment delimiter in string':
                source.write_text('const delimiter = "/*";\n' + 'const value = 1;\n' * 4)
            elif scenario == 'staged Python module docstring':
                source.write_text('"""\n' + 'documentation line\n' * 5 + '"""\n')
            elif scenario == 'staged Python nested docstrings':
                source.write_text('class Placeholder:\n    """\n' + '    class documentation\n' * 4 +
                                  '    """\n    def run(self):\n        """\n' +
                                  '        function documentation\n' * 4 + '        """\n')
            elif scenario == 'staged Python from imports':
                source.write_text('from .helpers import (\n' + ''.join(f'    helper{i},\n' for i in range(5)) +
                                  ')\nfrom .extras import extra\n')
            elif scenario == 'staged multiline JS imports':
                source.write_text('import defaultThing, {\n' + ''.join(f'  helper{i},\n' for i in range(5)) +
                                  "} from './helpers';\n")
            if scenario in ('external diff', 'textconv'):
                command = project / '.git/unsafe-diff'
                command.write_text('#!/bin/sh\ntouch "' + str(project / 'executed') + '"\necho OMITTED\n')
                command.chmod(0o755)
                if scenario == 'external diff':
                    git('config', 'diff.external', str(command))
                else:
                    (project / '.gitattributes').write_text('change.txt diff=fixture\n')
                    git('config', 'diff.fixture.textconv', str(command))
            git('add', '.')
            if scenario == 'gitlink added':
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
            elif scenario == 'gitlink removed':
                git('update-index', '--force-remove', 'nested')
            elif scenario == 'gitlink updated':
                git('update-index', '--add', '--cacheinfo', '160000,' + git('rev-parse', 'HEAD') + ',nested')
            if scenario == 'unstaged excluded':
                source.write_text('UNSTAGED_MUST_NOT_BE_REVIEWED\n')
            if scenario.startswith('staged '):
                source.write_text('working_tree_only = True\n' * 5)
            cwd = project
            if scenario == 'relative config':
                git('config', 'diff.relative', 'true')
                cwd = project / 'subdir'
                cwd.mkdir()
            if scenario == 'unmerged':
                old = git('rev-parse', 'HEAD:change.txt')
                new = git('rev-parse', ':change.txt')
                git('update-index', '--force-remove', 'change.txt')
                records = f'100644 {old} 1\tchange.txt\n100644 {new} 2\tchange.txt\n100644 {old} 3\tchange.txt\n'
                subprocess.run(['git', 'update-index', '--index-info'], input=records, text=True,
                               cwd=project, env=environment, check=True)
            before = git('ls-files', '--stage', '-z')
            expected = subprocess.check_output(['git', 'diff', '--cached', '--no-ext-diff',
                '--no-textconv', '--no-renames', '--no-relative', '--ignore-submodules=none',
                '--no-color', '--binary', '--'], cwd=project, env=environment, text=True).rstrip('\n')
            fixture = project / '.git'
            plugin = fixture / 'plugin root'
            (plugin / 'scripts').mkdir(parents=True)
            launcher = plugin / 'scripts/orchestrate.sh'
            launcher.write_text(
                '#!/bin/bash\n'
                '[[ "$1" == spawn && "$2" == --response-file && $# == 5 ]] || exit 2\n'
                'printf "%s" "$5" > "$REVIEW_FIXTURE/$4-prompt"\n'
                'printf "%s\\n" "Fixture reviewer inspected the supplied text." > "$3"\n'
            )
            launcher.chmod(0o755)
            has_providers = scenario in ('long text', 'index race', 'empty',
                                         'unavailable output directory')
            temp_root = fixture
            if scenario == 'unavailable output directory':
                temp_root = fixture / 'not-a-directory'
                temp_root.touch()
            call_environment = dict(environment, CLAUDE_PLUGIN_ROOT=str(plugin), TMPDIR=str(temp_root),
                                    REVIEW_FIXTURE=str(fixture), REVIEW_PROVIDERS=str(int(has_providers)))
            expected_index = before
            if scenario == 'index race':
                binary_dir = project / '.git/bin'
                binary_dir.mkdir()
                wrapper = binary_dir / 'git'
                wrapper.write_text('#!' + sys.executable + '\nimport os, subprocess, sys\n'
                    'real = os.environ["REAL_GIT"]\n'
                    'result = subprocess.run([real, *sys.argv[1:]])\n'
                    'if sys.argv[1] == "diff" and "--raw" in sys.argv:\n'
                    '    subprocess.run([real, "update-index", "--add", "--cacheinfo", "160000," + os.environ["RACE_HEAD"] + ",nested"], check=True)\n'
                    'sys.exit(result.returncode)\n')
                wrapper.chmod(0o755)
                race_head = git('rev-parse', 'HEAD')
                call_environment.update(PATH=str(binary_dir) + ':' + environment['PATH'],
                                        REAL_GIT=shutil.which('git'), RACE_HEAD=race_head)
                expected_index += f'160000 {race_head} 0\tnested\0'
            # Give the recipe two inert providers only for the dispatch controls.
            provider_lookup = '''
command() {
    if [[ "$1" == -v && ( "$2" == codex || "$2" == agy ) ]]; then
        [[ "$REVIEW_PROVIDERS" == 1 ]]
    else
        builtin command "$@"
    fi
}
'''
            result = subprocess.run(['bash', '-c', provider_lookup + recipe + '\nwait'],
                                    cwd=cwd, env=call_environment,
                                    capture_output=True, text=True, timeout=5)
            blocked = scenario.startswith(('binary', 'gitlink')) or scenario in (
                'empty', 'forced text binary', 'oversized', 'transport marker',
                'forced text hidden NUL', 'forced text trailing NUL', 'unmerged',
                'unavailable output directory')
            valid = ((result.returncode != 0) == blocked and
                     not (project / 'executed').exists() and
                     git('ls-files', '--stage', '-z') == expected_index)
            output_dirs = list(fixture.glob('octopus-staged-review.*'))
            valid = valid and len(output_dirs) == (0 if blocked else 1)
            if blocked:
                valid = valid and result.stdout == ''
            elif output_dirs:
                staged_diff = output_dirs[0] / 'staged.diff'
                files = {'staged.diff'}
                if has_providers:
                    files.update(('codex.md', 'codex.log', 'agy.md', 'agy.log'))
                valid = (valid and result.stdout == f'Staged review input: {staged_diff}\n' and
                         {path.name for path in output_dirs[0].iterdir()} == files and
                         staged_diff.read_text() == expected + '\n')
            for provider in ('codex', 'agy'):
                prompt = fixture / f'{provider}-prompt'
                if has_providers and not blocked:
                    valid = valid and prompt.is_file()
                    if prompt.is_file():
                        valid = valid and prompt.read_text().partition('\nDIFF:\n')[2] == expected
                else:
                    valid = valid and not prompt.exists()
            if scenario == 'staged stub':
                valid = valid and '1 TODO/FIXME markers' in result.stderr
            elif scenario == 'staged comments':
                valid = valid and 'only 0 substantive lines' in result.stderr
                valid = valid and 'TODO/FIXME markers' not in result.stderr
            elif scenario == 'staged deletion':
                valid = valid and '0 source files scanned' in result.stderr
            elif scenario in ('staged block comments', 'staged reexports',
                              'staged multiline reexports', 'staged nested Rust comment',
                              'staged Python module docstring', 'staged Python from imports',
                              'staged multiline JS imports'):
                valid = valid and 'only 0 substantive lines' in result.stderr
            elif scenario == 'staged Python nested docstrings':
                valid = valid and 'only 2 substantive lines' in result.stderr
            elif scenario in ('staged block then code', 'staged comment after code'):
                valid = valid and 'only 1 substantive lines' in result.stderr
            elif scenario in ('staged exported declarations', 'staged private fields',
                              'staged comment delimiter in string'):
                valid = valid and '1 source files scanned, 0 issues found' in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: exit={result.returncode} {result.stderr}')
            controls += 1
print(f'{controls - len(failures)}/{controls} staged review controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "staged review admitted incomplete input or omitted source"; fi

test_case "production spawn preserves fitting input and refuses oversized staged reviews before dispatch"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SPAWN'
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
skill = (root / '.claude/skills/skill-staged-review/SKILL.md').read_text()
section = skill.split('### Step 2: Multi-LLM Quality Review', 1)[1]
recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
for scenario in ('fitting', 'oversized', 'codex failed', 'codex empty', 'agy failed'):
    oversized = scenario == 'oversized'
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as location:
        project = Path(location)
        for directory in ('bin', 'home', 'tmp'):
            (project / directory).mkdir()
        installed_plugin = project / 'home' / '.claude-octopus' / 'plugin'
        installed_plugin.parent.mkdir()
        installed_plugin.symlink_to(root, target_is_directory=True)
        for provider, capture_prompt in {
            'codex': '[[ "$1" == exec ]] || exit 0\ncat > "$capture.tmp"\n',
            'agy': '''while [[ $# -gt 1 && "$1" != --print ]]; do shift; done
[[ "$1" == --print ]] || exit 0
printf '%s' "$2" > "$capture.tmp"
''',
        }.items():
            stub = project / 'bin' / provider
            capture = shlex.quote(str(project / f'{provider}.prompt'))
            finish = 'echo "Fixture reviewer inspected the supplied text."\n'
            if scenario == f'{provider} failed':
                finish = 'sleep 1\nprintf "Fixture reviewer failed\\n" >&2\nexit 42\n'
            elif scenario == f'{provider} empty':
                finish = 'exit 0\n'
            # The GPT-6.2 Sol default needs Codex CLI 0.171.0+.
            version = '0.171.0' if provider == 'codex' else '0.160.0'
            stub.write_text(
                '#!/bin/bash\n'
                f'case "$1" in --version|-v|version) echo "{version}"; exit 0;; esac\n'
                f'capture={capture}\n' + capture_prompt +
                'mv "$capture.tmp" "$capture"\n' + finish
            )
            stub.chmod(0o755)
        environment = dict(
            PATH=str(project / 'bin') + ':' + os.environ['PATH'],
            HOME=str(project / 'home'), TMPDIR=str(project / 'tmp'),
            CLAUDE_PLUGIN_ROOT=str(root), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
            OPENAI_API_KEY='fixture-unusable', OCTO_ALLOWED_PROVIDERS='codex,agy',
            OCTOPUS_CONTEXT_BUDGET='4000', OCTOPUS_OVERSIZE_STRATEGY='truncate',
            OCTOPUS_HEURISTIC_LEARNING='off', OCTOPUS_PERSONA_PACKS='off',
        )
        for args in (('init', '-q'), ('config', 'core.hooksPath', os.devnull)):
            subprocess.run(['git', *args], cwd=project, env=environment, check=True)
        (project / 'change.txt').write_text(
            'START_STAGED_EVIDENCE\n' + 'x' * (50000 if oversized else 10) + '\nEND_STAGED_EVIDENCE\n'
        )
        subprocess.run(['git', 'add', 'change.txt'], cwd=project, env=environment, check=True)
        expected = subprocess.check_output(['git', 'diff', '--cached', '--binary'], cwd=project,
                                           env=environment, text=True).rstrip('\n')
        result = subprocess.run(['bash', '-c', 'umask 022\n' + recipe], cwd=project, env=environment,
                                capture_output=True, text=True, timeout=45)
        snapshot, = (project / 'tmp').glob('octopus-staged-review.*/staged.diff')
        assert snapshot.read_text() == expected + '\n'
        assert result.returncode == int(scenario != 'fitting'), (scenario, result.stderr)
        for provider in ('codex', 'agy'):
            capture = project / f'{provider}.prompt'
            diagnostic = (snapshot.parent / f'{provider}.log').read_text()
            if oversized:
                assert not capture.exists(), (provider, 'oversized dispatch')
                assert 'Context budget: prompt for ' + provider in diagnostic, diagnostic
                assert f'External review incomplete for {provider}.' in result.stderr, result.stderr
            else:
                assert capture.exists(), (provider, diagnostic)
                assert '\nDIFF:\n' + expected in capture.read_text(), (provider, 'incomplete prompt')
                answer = snapshot.parent / f'{provider}.md'
                if scenario.startswith(provider + ' '):
                    assert f'External review incomplete for {provider}.' in result.stderr, result.stderr
                    assert not answer.exists(), (scenario, answer)
                else:
                    assert 'Fixture reviewer inspected the supplied text.' in answer.read_text(), (provider, answer)
                    assert answer.stat().st_mode & 0o777 == 0o600, (provider, 'response must be owner-only')
print('5/5 staged review production spawn controls passed')
PY_SPAWN
then test_pass; else test_fail "production spawn changed or omitted staged-review input"; fi
    ;;

command-staged-review)
# Tests for /octo:staged-review command file integrity
# Validates: file exists, frontmatter, no broken refs, compliance block, skill reference, registration

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


CMD_FILE="$PROJECT_ROOT/commands/staged-review.md"
SKILL_FILE="$(resolve_claude_skill_path "skill-staged-review")"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"
COMMANDS_DIR="$PROJECT_ROOT/commands"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. File exists ──────────────────────────────────────────────────
if [[ -f "$CMD_FILE" ]]; then
    pass "staged-review.md exists"
else
    fail "staged-review.md exists" "file not found at $CMD_FILE"
fi

# ── 2. YAML frontmatter uses 'command:' field ───────────────────────
if head -1 "$CMD_FILE" | grep -q "^---$"; then
    if grep -c "^command: staged-review" "$CMD_FILE" >/dev/null 2>&1; then
        pass "frontmatter has command: staged-review"
    else
        fail "frontmatter has command: staged-review" "missing or incorrect command field"
    fi
else
    fail "frontmatter has command: staged-review" "no YAML frontmatter found"
fi

# ── 3. No broken /octo:verify reference ─────────────────────────────
if grep -c '/octo:verify' "$CMD_FILE" >/dev/null 2>&1; then
    fail "no broken /octo:verify reference" "/octo:verify does not exist — should be /octo:deliver"
else
    pass "no broken /octo:verify reference"
fi

# ── 4. No broken /octo:ship reference ───────────────────────────────
if grep -c '/octo:ship' "$CMD_FILE" >/dev/null 2>&1; then
    fail "no broken /octo:ship reference" "/octo:ship does not exist — should be /octo:review"
else
    pass "no broken /octo:ship reference"
fi

# ── 5. Has mandatory compliance block ────────────────────────────────
if grep -c "MANDATORY COMPLIANCE" "$CMD_FILE" >/dev/null 2>&1; then
    pass "has mandatory compliance block"
else
    fail "has mandatory compliance block" "missing MANDATORY COMPLIANCE section"
fi

# ── 6. References the staged-review skill ────────────────────────────
if grep -c "skill-staged-review" "$CMD_FILE" >/dev/null 2>&1; then
    pass "references skill-staged-review"
else
    fail "references skill-staged-review" "no reference to skill-staged-review found"
fi

# ── 7. Skill file exists ────────────────────────────────────────────
if [[ -f "$SKILL_FILE" ]]; then
    pass "skill-staged-review.md exists"
else
    fail "skill-staged-review.md exists" "referenced skill file not found"
fi

# ── 8. Related commands reference only existing commands ─────────────
# Extract all /octo: references and verify each exists
broken_refs=0
while IFS= read -r ref; do
    cmd_name=$(echo "$ref" | sed 's|/octo:||')
    if [[ ! -f "$COMMANDS_DIR/${cmd_name}.md" ]]; then
        fail "related command exists: /octo:$cmd_name" "referenced command file not found"
        broken_refs=$((broken_refs + 1))
    fi
done < <(grep -oE '/octo:[a-zA-Z0-9_-]+' "$CMD_FILE" 2>/dev/null | sort -u || true)
if [[ $broken_refs -eq 0 ]]; then
    pass "all /octo: references point to existing commands"
fi

# ── 9. Registered in plugin.json ─────────────────────────────────────
if grep -c "staged-review.md" "$PLUGIN_JSON" >/dev/null 2>&1; then
    pass "registered in plugin.json"
else
    fail "registered in plugin.json" "staged-review.md not found in plugin.json"
fi
    ;;

pr-review-state)
# Unit tests for round-aware PR review state helpers.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
STATE_LIB="$PROJECT_ROOT/scripts/lib/pr-review-state.sh"

# shellcheck source=/dev/null


if [[ -f "$STATE_LIB" ]]; then
    # shellcheck source=/dev/null
    source "$STATE_LIB"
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

test_case "pr-review-state.sh has valid bash syntax"
if [[ -f "$STATE_LIB" ]] && bash -n "$STATE_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "missing or invalid $STATE_LIB"
fi

for fn in \
    pr_review_state_enabled \
    pr_review_state_path \
    pr_review_state_validate \
    pr_review_state_append_round \
    pr_review_state_next_round \
    pr_review_state_previous_round \
    pr_review_state_classify_findings \
    pr_review_state_diff_since \
    pr_review_state_context_for_prompt \
    pr_review_state_render_timeline
do
    assert_function_exists "$fn"
done

test_case "state path includes host owner repo and PR number"
if declare -F pr_review_state_path >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    path=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    expected="$tmp_home/.claude-octopus/pr-state/github.com/nyldn/claude-octopus/322.json"
    rm -rf "$tmp_home"
    if [[ "$path" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected $expected, got $path"
    fi
else
    test_fail "pr_review_state_path is not defined"
fi

test_case "OCTOPUS_PR_HISTORY=0 disables state"
if declare -F pr_review_state_enabled >/dev/null 2>&1; then
    if OCTOPUS_PR_HISTORY=0 pr_review_state_enabled; then
        test_fail "expected disabled when OCTOPUS_PR_HISTORY=0"
    else
        test_pass
    fi
else
    test_fail "pr_review_state_enabled is not defined"
fi

test_case "append round creates versioned schema and next round increments"
if declare -F pr_review_state_append_round >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    findings='[{"id":"f-001","providers":["codex"],"severity":"normal","file":"scripts/foo.sh","line":42,"category":"logic","title":"Missing null check","detail":"detail","confidence":0.92,"status":"open"}]'
    classification='{"addressed":0,"persistent":0,"new":1,"regressed":0}'
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "abc123" '["codex","gemini"]' "$findings" "$classification"
    if jq -e '.schema == 1 and .pr.host == "github.com" and .pr.repo == "nyldn/claude-octopus" and .pr.number == 322 and (.rounds | length) == 1 and .rounds[0].n == 1' "$state_file" >/dev/null \
       && [[ "$(pr_review_state_next_round "$state_file")" == "2" ]]; then
        test_pass
    else
        test_fail "state schema or next round value was incorrect"
    fi
    rm -rf "$tmp_home"
else
    test_fail "pr_review_state_append_round is not defined"
fi

test_case "previous round returns latest round object"
if declare -F pr_review_state_previous_round >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha1" '["codex"]' '[]' '{"addressed":0,"persistent":0,"new":0,"regressed":0}'
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha2" '["gemini"]' '[]' '{"addressed":0,"persistent":0,"new":0,"regressed":0}'
    if [[ "$(pr_review_state_previous_round "$state_file" | jq -r '.n')" == "2" ]]; then
        test_pass
    else
        test_fail "did not return the latest round"
    fi
    rm -rf "$tmp_home"
else
    test_fail "pr_review_state_previous_round is not defined"
fi

test_case "finding classifier reports addressed persistent new and regressed"
# The fixture variables must NOT be named `previous`/`current`. The jq program
# inside pr_review_state_classify_findings once referenced $previous/$current
# unescaped, so bash expanded them before jq ever saw the filter. This test
# passed anyway only because it happened to define shell variables by those
# exact names, feeding the right JSON in by accident while the function was
# broken for every real caller. Distinct names keep the collision impossible.
if declare -F pr_review_state_classify_findings >/dev/null 2>&1; then
    fixture_prev='[
      {"id":"a","file":"a.sh","line":1,"title":"A","status":"open"},
      {"id":"b","file":"b.sh","line":2,"title":"B","status":"open"},
      {"id":"c","file":"c.sh","line":3,"title":"C","status":"addressed"}
    ]'
    fixture_curr='[
      {"file":"a.sh","line":1,"title":"A"},
      {"file":"c.sh","line":3,"title":"C"},
      {"file":"d.sh","line":4,"title":"D"}
    ]'
    classify_rc=0
    result=$(pr_review_state_classify_findings "$fixture_prev" "$fixture_curr") || classify_rc=$?
    if [[ "$classify_rc" -ne 0 || -z "$result" ]]; then
        test_fail "classifier exited $classify_rc with output: ${result:-<empty>}"
    elif jq -e '.addressed == 1 and .persistent == 1 and .new == 1 and .regressed == 1' <<< "$result" >/dev/null; then
        test_pass
    else
        test_fail "unexpected classification: $result"
    fi
else
    test_fail "pr_review_state_classify_findings is not defined"
fi

test_case "diff since previous SHA degrades when SHA is unavailable"
if declare -F pr_review_state_diff_since >/dev/null 2>&1; then
    tmp_repo=$(mktemp -d)
    (
        cd "$tmp_repo"
        git init -q
        git -c user.name=Octo -c user.email=octo@example.com commit --allow-empty -m init >/dev/null
        if pr_review_state_diff_since "missing-sha" "HEAD" >/dev/null 2>&1; then
            exit 1
        fi
    )
    status=$?
    rm -rf "$tmp_repo"
    if [[ "$status" -eq 0 ]]; then
        test_pass
    else
        test_fail "expected missing SHA to return non-zero"
    fi
else
    test_fail "pr_review_state_diff_since is not defined"
fi

test_case "context prompt includes prior findings and since-last-round diff"
if declare -F pr_review_state_context_for_prompt >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    tmp_repo=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "sha1" '["codex"]' '[{"file":"a.sh","line":1,"title":"A","severity":"normal","status":"open"}]' '{"addressed":0,"persistent":0,"new":1,"regressed":0}'
    context=$(pr_review_state_context_for_prompt "$state_file" "diff --git a/a.sh b/a.sh" 2000)
    rm -rf "$tmp_home" "$tmp_repo"
    if grep -q "Prior round-aware review context" <<< "$context" \
       && grep -q '"title":"A"' <<< "$context" \
       && grep -q "diff --git" <<< "$context"; then
        test_pass
    else
        test_fail "context did not include prior findings and diff"
    fi
else
    test_fail "pr_review_state_context_for_prompt is not defined"
fi

test_case "timeline renders carry-over counts"
if declare -F pr_review_state_render_timeline >/dev/null 2>&1; then
    tmp_home=$(mktemp -d)
    HOME="$tmp_home"
    state_file=$(pr_review_state_path "github.com" "nyldn/claude-octopus" "322")
    pr_review_state_append_round "$state_file" "github.com" "nyldn/claude-octopus" "322" "abc123" '["codex"]' '[]' '{"addressed":2,"persistent":1,"new":3,"regressed":0}'
    timeline=$(pr_review_state_render_timeline "$state_file" "def456")
    rm -rf "$tmp_home"
    if grep -q "Round 2" <<< "$timeline" \
       && grep -q "Addressed: 2" <<< "$timeline" \
       && grep -q "Persistent: 1" <<< "$timeline" \
       && grep -q "New: 3" <<< "$timeline"; then
        test_pass
    else
        test_fail "timeline output was unexpected: $timeline"
    fi
else
    test_fail "pr_review_state_render_timeline is not defined"
fi
    ;;

pr-review-workflow)
# Regression coverage for the first-party PR review workflow (#888).


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


WORKFLOW="$PROJECT_ROOT/.github/workflows/claude-octopus.yml"
ACTIONLINT_CONFIG="$PROJECT_ROOT/.github/actionlint.yaml"

test_case "automatic advisory model review requires explicit repository opt-in"
if grep -Fq "vars.OCTOPUS_AUTOMATED_PR_REVIEW == 'true'" "$WORKFLOW" &&
   grep -Fq "github.event_name == 'workflow_dispatch'" "$WORKFLOW" &&
   grep -Fq '  comment-command:' "$WORKFLOW"; then
    test_pass
else
    test_fail "advisory review runs on every push or explicit review paths disappeared"
fi

test_case "first-party jobs install the provider that has a configured credential"
if grep -q 'npm install -g @anthropic-ai/claude-code' "$WORKFLOW" &&
   ! grep -q 'npm install -g @openai/codex' "$WORKFLOW"; then
    test_pass
else
    test_fail "workflow installs unauthenticated Codex instead of configured Claude Code"
fi

test_case "first-party jobs pass the Claude OAuth secret to orchestration"
oauth_bindings="$(grep -c 'CLAUDE_CODE_OAUTH_TOKEN:.*secrets.CLAUDE_CODE_OAUTH_TOKEN' "$WORKFLOW" || true)"
non_bare_bindings="$(grep -c 'OCTOPUS_DISABLE_BARE: 1' "$WORKFLOW" || true)"
if [[ "$oauth_bindings" -ge 3 && "$non_bare_bindings" -ge 3 ]]; then
    test_pass
else
    test_fail "expected Claude OAuth/non-bare binding in all three jobs; found oauth=$oauth_bindings non-bare=$non_bare_bindings"
fi

test_case "Claude Code jobs use the supported Node runtime"
if python3 -I - "$WORKFLOW" <<'PY_NODE'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    text = handle.read()
if "\njobs:\n" not in text:
    sys.exit("workflow missing jobs section")
jobs_part = text.split("\njobs:\n", 1)[1]
jobs = {}
current = None
for line in jobs_part.splitlines():
    match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
    if match:
        current = match.group(1)
        jobs[current] = []
    elif re.match(r"^[^\s#]", line):
        current = None
    elif current is not None:
        jobs[current].append(line)

checked = 0
for name, lines in jobs.items():
    body = "\n".join(lines)
    if "@anthropic-ai/claude-code" not in body:
        continue
    checked += 1
    versions = re.findall(r"node-version:\s*['\"]?([0-9]+)(?:\.[0-9]+)*['\"]?", body)
    if not versions or any(int(v) < 22 for v in versions):
        sys.exit(f"job {name} missing node-version >= 22 (found {versions})")
if checked < 3:
    sys.exit(f"expected >= 3 Claude Code jobs, checked {checked}")
PY_NODE
then
    test_pass
else
    test_fail "every Claude Code job must configure node-version >= 22"
fi

test_case "first-party jobs pin the tested Claude Code package"
install_count="$(grep -c 'npm install -g @anthropic-ai/claude-code@2.1.228' "$WORKFLOW" || true)"
if [[ "$install_count" -eq 3 ]] &&
   ! grep -Eq 'npm install -g @anthropic-ai/claude-code([[:space:]]|$)' "$WORKFLOW"; then
    test_pass
else
    test_fail "expected all three jobs to pin Claude Code 2.1.228, found ${install_count}"
fi

test_case "artifact uploads use known immutable v7 commits"
artifact_refs="$(grep 'actions/upload-artifact' "$WORKFLOW" || true)"
# Verified upstream v7.0.1 and v7.0.2 commits; extend only after verifying a new release.
artifact_v7_commits='043fb46d1a93c77aae656e7c1c64a875d1fc6a0a|cf430e030ddbb5b0abf93d22962f4752f3646cd9'
artifact_pin_pattern="^[[:space:]]*(-[[:space:]]+)?uses[[:space:]]*:[[:space:]]*actions/upload-artifact@(${artifact_v7_commits})[[:space:]]+# v7[[:space:]]*$"
artifact_count="$(grep -Ec "$artifact_pin_pattern" <<< "$artifact_refs" || true)"
if [[ "$artifact_count" -eq 2 ]] && ! grep -Evq "$artifact_pin_pattern" <<< "$artifact_refs"; then
    test_pass
else
    test_fail "expected exactly two known immutable v7 artifact upload references"
fi

test_case "PR review preserves provider diagnostics when orchestration fails"
if grep -q 'name: Upload PR Review Diagnostics' "$WORKFLOW" &&
   grep -A10 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q 'if: always()' &&
   grep -A10 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q '~''/.claude-octopus/results/' &&
   grep -A12 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q '~''/.claude-octopus/runs/' &&
   grep -A12 'name: Upload PR Review Diagnostics' "$WORKFLOW" | grep -q 'include-hidden-files: true'; then
    test_pass
else
    test_fail "failed PR reviews discard hidden provider result/error evidence needed for diagnosis"
fi

test_case "PR review grants the job-scoped token Copilot request access"
pr_permissions="$(awk '
    /pr-review:/ { job=1 }
    job && /permissions:/ { capture=1 }
    capture { print }
    capture && /steps:/ { exit }
' "$WORKFLOW")"
if grep -q 'contents: read' <<< "$pr_permissions" &&
   grep -q 'pull-requests: write' <<< "$pr_permissions" &&
   grep -q 'copilot-requests: write' <<< "$pr_permissions" &&
   ! grep -q 'models: read' <<< "$pr_permissions"; then
    test_pass
else
    test_fail "PR review does not use the supported Copilot job-token permission set"
fi

test_case "actionlint suppresses only its stale Copilot permission diagnostic"
if [[ -f "$ACTIONLINT_CONFIG" ]] &&
   grep -Fq '.github/workflows/claude-octopus.yml:' "$ACTIONLINT_CONFIG" &&
   grep -Fq 'unknown permission scope "copilot-requests"' "$ACTIONLINT_CONFIG"; then
    test_pass
else
    test_fail "actionlint is not scoped to ignore its stale copilot-requests diagnostic"
fi

test_case "Claude quota failure triggers a GitHub Copilot fallback"
fallback_block="$(awk '
    /- name: Install GitHub Copilot CLI Fallback/ { capture=1 }
    capture { print }
    capture && /- name: Finalize Review Outcome/ { exit }
' "$WORKFLOW")"
if grep -q "steps.review.outcome == 'failure'" <<< "$fallback_block" &&
   grep -q 'npm install -g @github/copilot@1.0.79' <<< "$fallback_block" &&
   grep -q 'OCTOPUS_REVIEW_SINGLE_PROVIDER: copilot' <<< "$fallback_block" &&
   grep -q 'OCTOPUS_COPILOT_TOOL_POLICY: none' <<< "$fallback_block" &&
   grep -q 'GITHUB_TOKEN:.*github.token' <<< "$fallback_block" &&
   ! grep -q 'models.github.ai' <<< "$fallback_block" &&
   ! grep -q 'CLAUDE_CODE_OAUTH_TOKEN' <<< "$fallback_block"; then
    test_pass
else
    test_fail "PR review does not isolate or correctly configure the GitHub Copilot fallback"
fi

test_case "PR review fails closed when primary and fallback both fail"
finalize_block="$(awk '
    /- name: Finalize Review Outcome/ { capture=1 }
    capture { print }
    capture && /- name: Upload PR Review Diagnostics/ { exit }
' "$WORKFLOW")"
if grep -q 'PRIMARY_OUTCOME:.*steps.review.outcome' <<< "$finalize_block" &&
   grep -q 'FALLBACK_OUTCOME:.*steps.review_fallback.outcome' <<< "$finalize_block" &&
   grep -Eq 'PRIMARY_OUTCOME.*success.*\|\|.*FALLBACK_OUTCOME.*success' <<< "$finalize_block" &&
   grep -Eq 'exit[[:space:]]+1' <<< "$finalize_block"; then
    test_pass
else
    test_fail "PR review can pass after both provider paths fail"
fi

test_case "PR review materializes the base-to-head diff for review"
if grep -q 'git diff .*origin/.*\.\.\.HEAD.*> pr-review\.diff' "$WORKFLOW" &&
   grep -q '"target":"pr-review\.diff"' "$WORKFLOW"; then
    test_pass
else
    test_fail "pr-review does not feed the base-to-head diff artifact to code-review"
fi

test_case "PR review never asks code-review for the empty staged index"
if grep -q 'code-review.*"target":"staged"' "$WORKFLOW"; then
    test_fail "clean Actions checkouts have no staged diff"
else
    test_pass
fi

test_case "tee cannot mask a failed or empty review"
run_block="$(awk '
    /- name: Run Code Review/ { capture=1 }
    capture { print }
    capture && /- name: Post Review Comment/ { exit }
' "$WORKFLOW")"
if grep -q 'set -o pipefail' <<< "$run_block"; then
    test_pass
else
    test_fail "review pipeline does not preserve orchestrate.sh failure through tee"
fi

test_case "review diagnostics are posted even when the review fails"
post_header="$(awk '
    /- name: Post Review Comment/ { capture=1 }
    capture { print }
    capture && /uses: actions\/github-script/ { exit }
' "$WORKFLOW")"
if grep -q 'if:.*always()' <<< "$post_header"; then
    test_pass
else
    test_fail "failed review output is hidden because the comment step is success-only"
fi

test_case "issue-comment commands preserve orchestration failures through tee"
comment_run_block="$(awk '
    /- name: Run Claude Octopus/ { seen++; if (seen == 2) capture=1 }
    capture { print }
    capture && /- name: Reply to Comment/ { exit }
' "$WORKFLOW")"
if grep -q 'set -o pipefail' <<< "$comment_run_block"; then
    test_pass
else
    test_fail "comment-command can report success when orchestrate.sh failed"
fi

test_case "issue-comment diagnostics are posted even when orchestration fails"
reply_header="$(awk '
    /- name: Reply to Comment/ { capture=1 }
    capture { print }
    capture && /uses: actions\/github-script/ { exit }
' "$WORKFLOW")"
if grep -q 'if:.*always()' <<< "$reply_header"; then
    test_pass
else
    test_fail "failed issue-comment output is hidden because the reply step is success-only"
fi

test_case "manual review dispatch fetches a PR diff and invokes code-review"
if python3 - "$WORKFLOW" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import json
import os
import subprocess
import sys

workflow = Path(sys.argv[1]).read_text().split('  pr-review:', 1)[0]
block = workflow.split('      - name: Run Claude Octopus\n', 1)[1].split('        run: |\n', 1)[1]
lines = []
for line in block.splitlines():
    if line and not line.startswith('          '):
        break
    lines.append(line[10:])
script = '\n'.join(lines)
fixture = Path(sys.argv[2]) / 'manual dispatch with spaces'
(fixture / 'scripts').mkdir(parents=True)
(fixture / 'bin').mkdir()
calls = fixture / 'calls.jsonl'
orchestrate = fixture / 'scripts/orchestrate.sh'
orchestrate.write_text('''#!'''+sys.executable+'''
import json, os, sys
from pathlib import Path
with open(os.environ['FIXTURE_CALLS'], 'a') as f:
    f.write(json.dumps(['orchestrate', *sys.argv[1:]])+'\\n')
if 'code-review' in sys.argv:
    profile = json.loads(sys.argv[-1])
    assert profile['target'] == 'pr-review.diff' and profile['publish'] == 'never'
    assert profile['contextText'] == os.environ['OCTOPUS_PROMPT']
    assert Path(profile['target']).read_text() == 'fixture diff\\n'
''')
orchestrate.chmod(0o700)
gh = fixture / 'bin/gh'
gh.write_text('''#!'''+sys.executable+'''
import json, os, sys
with open(os.environ['FIXTURE_CALLS'], 'a') as f:
    f.write(json.dumps(['gh', *sys.argv[1:]])+'\\n')
if os.environ.get('FIXTURE_DIFF_FAIL'): sys.exit(42)
if not os.environ.get('FIXTURE_DIFF_EMPTY'): print('fixture diff')
''')
gh.chmod(0o700)
base = dict(os.environ, PATH=str(fixture/'bin')+os.pathsep+os.environ['PATH'],
            FIXTURE_CALLS=str(calls), GITHUB_REPOSITORY='owner/repo',
            OCTOPUS_PR_NUMBER='1275', OCTOPUS_PROMPT='focus with spaces', OCTOPUS_TIER='standard')

def run(command, **updates):
    """Execute the workflow's real dispatch block with inert command targets."""
    calls.write_text('')
    result = subprocess.run(['bash', '-eo', 'pipefail', '-c', script], cwd=fixture,
                            env=dict(base, OCTOPUS_COMMAND=command, **updates),
                            capture_output=True, text=True)
    return result.returncode, [json.loads(line) for line in calls.read_text().splitlines()]

rc, invoked = run('review', OCTOPUS_TIER='premium')
assert rc == 0, (rc, invoked)
assert invoked[0] == ['gh', 'pr', 'diff', '1275', '--repo', 'owner/repo'], invoked
assert invoked[1][:-1] == ['orchestrate', '--ci', '-P', 'code-review'], invoked
rc, invoked = run('review')
assert rc == 0 and invoked[1][:-1] == ['orchestrate', '--ci', 'code-review'], invoked
for command in ('auto', 'embrace', 'research', 'develop', 'deliver'):
    rc, invoked = run(command, OCTOPUS_TIER='quick')
    assert rc == 0 and invoked == [['orchestrate', '--ci', '-Q', command, base['OCTOPUS_PROMPT']]], invoked
for number in ('', 'abc', '-1', '1275;touch marker'):
    rc, invoked = run('review', OCTOPUS_PR_NUMBER=number)
    assert rc != 0 and not invoked, (number, rc, invoked)
for update in ({'FIXTURE_DIFF_FAIL':'1'}, {'FIXTURE_DIFF_EMPTY':'1'}):
    rc, invoked = run('review', **update)
    assert rc != 0 and len(invoked) == 1 and invoked[0][0] == 'gh', invoked
rc, invoked = run('not-a-command')
assert rc != 0 and not invoked
PY
then test_pass; else test_fail "manual review dispatch did not reach code-review safely"; fi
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
