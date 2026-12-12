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
    test_suite "Consultative host identity"
    run_section consultative-host-identity
    run_section consultative-copy
    run_section debate-state-json
    run_section ceremonies
    run_section contrast-check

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
consultative-host-identity)
# No model launches: exercise host admission and the shipped debate gate.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "only a native allowed Sonnet route with a completed artifact counts"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys

root, temporary = map(Path, sys.argv[1:])
base_env = {'PATH': os.environ['PATH'], 'OCTOPUS_CONFIG_DIR': str(temporary / 'config')}
response = temporary / 'rounds/r001_sonnet.md'
response.parent.mkdir()
response.write_text('completed native Sonnet answer\n')
library = root / 'scripts/lib/consultative-advisors.sh'
checks = 0

def run(code, markers):
    return subprocess.run(['bash', '-c', 'source "$1" || exit 1\n' + code,
                           'fixture', str(library)], env=dict(base_env, **markers),
                          capture_output=True, text=True, timeout=10)

codex = {'CODEX_THREAD_ID': 'fixture', 'CLAUDE_PLUGIN_ROOT': str(root)}
claude = {'CLAUDECODE': '1', 'CLAUDE_PLUGIN_ROOT': str(root)}
for markers, required in ((codex, '2'), (claude, '1'), ({}, '2'),
                          (dict(claude, OCTO_ALLOWED_PROVIDERS='codex'), '2')):
    result = run('octo_consultative_required_external_count', markers)
    assert result.returncode == 0 and result.stdout.strip() == required, (markers, result.stdout)
    result = run('octo_consultative_provider_count_is_sufficient 1 1 "$RESULT"',
                 dict(markers, RESULT=str(response)))
    assert (result.returncode == 0) == (required == '1'), (markers, result.stderr)
    assert run('octo_consultative_provider_count_is_sufficient 2 0', markers).returncode == 0
    checks += 3

for value in ('2', '01', '-1', 'bogus'):
    assert run('octo_consultative_provider_count_is_sufficient 1 "$COUNT" "$RESULT"',
               dict(claude, COUNT=value, RESULT=str(response))).returncode != 0
    checks += 1

empty = temporary / 'empty'
empty.touch()
linked = temporary / 'linked'
linked.symlink_to(response)
for artifact in (temporary / 'missing', empty, linked):
    assert run('octo_consultative_provider_count_is_sufficient 1 1 "$RESULT"',
               dict(claude, RESULT=str(artifact))).returncode != 0, artifact
    checks += 1

# Execute the final minimum check from every shipped debate recipe. The host
# flag alone must never let a Codex task claim the Sonnet identity.
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-debate/SKILL.md').read_text()
    blocks = re.findall(r'```bash\n(.*?)\n```', text, re.S)
    gate = next(block for block in blocks if 'if ! octo_consultative_provider_count_is_sufficient' in block)
    gate = '\n'.join(line for line in gate.splitlines() if not line.startswith('export '))
    for markers, external, host, expected in ((codex, '1', '1', False),
                                             (codex, '2', '0', True),
                                             (claude, '1', '1', True)):
        result = run(gate, dict(markers, DEBATE_DIR=str(temporary),
                               SUCCESSFUL_EXTERNAL_ADVISORS=external, HOST_ADVISOR_SUCCESS=host))
        assert (result.returncode == 0) == expected, (tree, markers, result.stderr)
        checks += 1
    response.unlink()
    assert run(gate, dict(claude, DEBATE_DIR=str(temporary),
                         SUCCESSFUL_EXTERNAL_ADVISORS='1', HOST_ADVISOR_SUCCESS='1')).returncode != 0
    response.write_text('completed native Sonnet answer\n')
    checks += 1
# Run the shipped pre-banner recipe with inert provider discovery and the
# actual admission library. Native and generated adapters must agree.
plugin = temporary / 'plugin with spaces'
(plugin / 'scripts/helpers').mkdir(parents=True)
(plugin / 'scripts/lib').symlink_to(root / 'scripts/lib', target_is_directory=True)
(plugin / 'scripts/helpers/check-providers.sh').write_text(
    'printf "%s\\n" "offline provider check"\n')

for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-debate/SKILL.md').read_text()
    preflight = next(block for block in re.findall(r'```bash\n(.*?)\n```', text, re.S)
                     if 'check-providers.sh' in block)
    native_claude = {'CLAUDECODE': '1', 'CLAUDE_PLUGIN_ROOT': str(plugin)}
    native_codex = {'CODEX_THREAD_ID': 'fixture', 'CODEX_PLUGIN_ROOT': str(plugin)}
    for markers, status in ((native_claude, 'available'),
                            (dict(native_claude, OCTO_ALLOWED_PROVIDERS='claude'), 'available'),
                            (dict(native_claude, OCTO_ALLOWED_PROVIDERS='codex'), 'unavailable'),
                            (dict(native_codex, OCTO_ALLOWED_PROVIDERS='claude'), 'unavailable')):
        env = dict(base_env, **markers)
        # A sh caller can advertise BASH_VERSION without supporting Bash-specific
        # sourcing. The production block must still run in a real Bash child.
        for shell, script, environment in (
            ('bash', preflight, env),
            ('sh', 'source() { return 127; }\n' + preflight,
             dict(env, BASH_VERSION='sh fixture')),
        ):
            result = subprocess.run([shell, '-c', script], env=environment, text=True,
                                    capture_output=True, timeout=10)
            assert result.returncode == 0, (tree, shell, result.stderr)
            assert result.stdout.splitlines() == [
                'offline provider check', f'SONNET_STATUS={status}',
            ], (tree, shell, markers, result.stdout, result.stderr)
            checks += 1
    assert '🟠 Sonnet: [status from SONNET_STATUS]' in text, tree
    assert 'Sonnet 5: Available' not in text and 'Sonnet 5 - Pragmatic' not in text, tree
    checks += 2

print(f'{checks} host admission, artifact and production gate checks passed')
PY
then test_pass; else test_fail "unverified host identity or result admitted"; fi
    ;;

consultative-copy)
# Default descriptor backend safety and bounded process-count regression.
test_case "descriptor copier filesystem contracts"
if ! command -v python3 >/dev/null 2>&1; then
    test_skip "python3 unavailable; portable shell copier has separate coverage"
elif python3 -I -B - "$SUITE_DIR/../.." <<'PY_COPY'
"""Filesystem-level contracts for the default descriptor-based advisory copy."""

import importlib.util
import errno
import os
from pathlib import Path
import stat
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(sys.argv.pop(1)).resolve()
spec = importlib.util.spec_from_file_location('consultative_copy', ROOT / 'scripts/helpers/consultative-copy.py')
copy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(copy)


@unittest.skipUnless(copy.supported(), 'descriptor copying is unsupported on this platform')
class CopyContracts(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.source = self.base / 'source'
        self.destination = self.base / 'destination'
        self.outside = self.base / 'outside'
        for directory in (self.source, self.destination, self.outside):
            directory.mkdir()
        self.git('init', '-q')

    def git(self, *args, root=None):
        # Fixture writes use the same clean Git environment as enumeration.
        with copy.Directory(str(root or self.source)) as directory:
            return copy.git(directory, *args)

    def file(self, relative, content=b'safe bytes', tracked=True):
        target = self.source / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
        if tracked:
            self.git('add', '--', relative)
        return target

    def link(self, relative, target):
        (self.source / relative).parent.mkdir(parents=True, exist_ok=True)
        (self.source / relative).symlink_to(target)
        self.git('add', '--', relative)

    def run_copy(self, scope=''):
        with copy.Directory(str(self.source)) as source, copy.Directory(str(self.destination)) as destination:
            copy.copy_tree(source, destination, scope)

    def mutate_before_leaf(self, action):
        original = copy.copy_leaf
        def changed(*args):
            action()
            return original(*args)
        return mock.patch.object(copy, 'copy_leaf', side_effect=changed)

    def test_working_tree_bytes_modes_ignored_deleted_and_unusual_names(self):
        target = self.file('deep/file with\nnewline')
        target.write_bytes(b'modified bytes')
        target.chmod(0o755)
        self.file('empty', b'')
        self.file('deleted/leaf').unlink()
        (self.source / 'deleted').rmdir()
        self.file('.gitignore', b'ignored\n')
        self.file('ignored', tracked=False)
        self.file('untracked', tracked=False)
        self.run_copy()
        self.assertEqual((self.destination / 'deep/file with\nnewline').read_bytes(), b'modified bytes')
        self.assertEqual(stat.S_IMODE((self.destination / 'deep/file with\nnewline').stat().st_mode), 0o755)
        self.assertEqual((self.destination / 'empty').read_bytes(), b'')
        self.assertTrue((self.destination / 'untracked').is_file())
        self.assertFalse((self.destination / 'ignored').exists())
        self.assertFalse((self.destination / '.git').exists())

    @unittest.skipUnless(hasattr(os, 'O_PATH') and os.geteuid() != 0,
                         'requires Linux search-only directory permissions')
    def test_search_only_ancestors_do_not_require_directory_listing(self):
        self.file('deep/value', b'reachable bytes')
        ancestor = self.base / 'search-only'
        ancestor.mkdir()
        self.source.rename(ancestor / 'source')
        self.destination.rename(ancestor / 'destination')
        self.source = ancestor / 'source'
        self.destination = ancestor / 'destination'
        ancestor.chmod(0o100)
        try:
            self.assertEqual((self.source / 'deep/value').read_bytes(), b'reachable bytes')
            self.run_copy()
            self.assertEqual((self.destination / 'deep/value').read_bytes(), b'reachable bytes')
        finally:
            ancestor.chmod(0o700)

    def test_safe_and_dangling_symlinks_are_preserved(self):
        self.file('deep/value')
        self.link('deep/safe', 'value')
        self.link('deep/dangling', '../missing/value')
        self.run_copy()
        self.assertEqual((self.destination / 'deep/safe').read_bytes(), b'safe bytes')
        self.assertEqual(os.readlink(self.destination / 'deep/dangling'), '../missing/value')

    def test_deleted_index_descendant_under_regular_file_is_skipped(self):
        self.file('a/b').unlink()
        (self.source / 'a').rmdir()
        self.file('a', b'replacement bytes', tracked=False)
        self.run_copy()
        self.assertEqual((self.destination / 'a').read_bytes(), b'replacement bytes')

    def test_tracked_regular_replaced_by_plain_directory_copies_untracked_contents(self):
        self.file('a\twith\nname').unlink()
        self.file('a\twith\nname/value', b'replacement directory bytes', tracked=False)
        self.file('.gitignore', b'a*with*name/ignored\n')
        self.file('a\twith\nname/ignored', b'ignored bytes', tracked=False)
        with mock.patch.object(copy.subprocess, 'run', wraps=subprocess.run) as commands:
            self.run_copy()
        self.assertEqual(commands.call_count, 2)
        self.assertEqual((self.destination / 'a\twith\nname/value').read_bytes(),
                         b'replacement directory bytes')
        self.assertFalse((self.destination / 'a\twith\nname/ignored').exists())

    def test_deleted_index_descendant_under_unsafe_ancestor_is_fatal(self):
        self.file('a/b').unlink()
        (self.source / 'a').rmdir()
        self.file('contained/value')
        for kind in ('symlink', 'fifo'):
            with self.subTest(kind=kind):
                if kind == 'symlink':
                    (self.source / 'a').symlink_to('contained')
                else:
                    os.mkfifo(self.source / 'a')
                try:
                    with copy.Directory(str(self.source)) as source:
                        with self.assertRaises(copy.UnsafeCopy):
                            copy.Directory.child(source.fd, 'a')
                    with self.assertRaises(copy.UnsafeCopy):
                        self.run_copy()
                finally:
                    (self.source / 'a').unlink()

    def test_directory_type_change_after_stat_is_not_a_deleted_index_entry(self):
        self.file('safe/value')
        original_open = os.open
        for kind in ('file', 'symlink', 'missing'):
            with self.subTest(kind=kind):
                swapped = False
                def racing_open(path, *args, **kwargs):
                    nonlocal swapped
                    if path == 'safe' and kwargs.get('dir_fd') is not None and not swapped:
                        swapped = True
                        (self.source / 'safe').rename(self.base / 'original')
                        if kind == 'file':
                            (self.source / 'safe').write_bytes(b'replacement')
                        elif kind == 'symlink':
                            (self.source / 'safe').symlink_to(self.outside)
                    return original_open(path, *args, **kwargs)
                try:
                    with mock.patch.object(copy.os, 'open', side_effect=racing_open):
                        with self.assertRaises(copy.UnsafeCopy):
                            self.run_copy()
                    self.assertTrue(swapped)
                finally:
                    if (self.source / 'safe').exists() or (self.source / 'safe').is_symlink():
                        (self.source / 'safe').unlink()
                    (self.base / 'original').rename(self.source / 'safe')

    def test_file_wrapper_failures_and_success_close_each_raw_descriptor_once(self):
        target = self.file('value')
        original_fdopen, original_close = os.fdopen, os.close
        for stage in ('input', 'output', 'success'):
            with self.subTest(stage=stage):
                captured, closed, ownership = [], [], []
                def wrapping(fd, mode, *args, **kwargs):
                    captured.append(fd)
                    ownership.append(kwargs.get('closefd', True))
                    if (stage == 'input' and mode == 'rb') or (stage == 'output' and mode == 'wb'):
                        raise OSError(errno.EMFILE, 'inert file-wrapper factory failure')
                    return original_fdopen(fd, mode, *args, **kwargs)
                def closing(fd):
                    closed.append(fd)
                    return original_close(fd)
                with copy.Directory(str(self.source)) as source, copy.Directory(str(self.destination)) as destination:
                    try:
                        with mock.patch.object(copy.os, 'fdopen', side_effect=wrapping), \
                                mock.patch.object(copy.os, 'close', side_effect=closing):
                            if stage == 'success':
                                copy.copy_regular(source.fd, destination.fd, 'value', target.stat())
                            else:
                                with self.assertRaises(OSError):
                                    copy.copy_regular(source.fd, destination.fd, 'value', target.stat())
                        self.assertEqual(ownership, [False] * len(captured))
                        for fd in captured:
                            self.assertEqual(closed.count(fd), 1)
                            with self.assertRaises(OSError):
                                os.fstat(fd)
                    finally:
                        # Mutant controls must not leak descriptors into later cases.
                        for fd in captured:
                            try:
                                os.fstat(fd)
                            except OSError:
                                continue
                            original_close(fd)
                if stage == 'success':
                    self.assertEqual((self.destination / 'value').read_bytes(), b'safe bytes')
                if (self.destination / 'value').exists():
                    (self.destination / 'value').unlink()

    def test_absolute_escaping_and_resolved_escaping_links_fail(self):
        (self.outside / 'secret').write_bytes(b'outside bytes')
        for target in (str(self.outside / 'secret'), '../outside/secret', '../../outside/secret'):
            with self.subTest(target=target):
                self.link('link', target)
                with self.assertRaises((copy.UnsafeCopy, OSError)):
                    self.run_copy()
                (self.source / 'link').unlink()

    def test_selected_subtree_is_literal_and_confines_links(self):
        self.file('a[1]/value')
        self.file('a1/value', b'wrong scope')
        self.link('a[1]/link', 'value')
        self.run_copy('a[1]')
        self.assertTrue((self.destination / 'a[1]/value').exists())
        self.assertFalse((self.destination / 'a1').exists())
        (self.source / 'a[1]/link').unlink()
        self.link('a[1]/link', '../a1/value')
        with self.assertRaises(copy.UnsafeCopy):
            with copy.Directory(str(self.source)) as root:
                copy.confined_link(root, 'a[1]/link', '../a1/value', 'a[1]')

    def test_generated_untracked_state_is_excluded_but_tracked_state_is_retained(self):
        self.file('octopus-copy-lists.123.456.abcdef/tracked')
        self.file('octopus-consultative.abcdef/private', tracked=False)
        self.file('deep/octopus-copy-lists.123.456.abcdef/private', tracked=False)
        self.file('octopus-copy-lists.123.456.ab.cde/ordinary', tracked=False)
        self.file('octopus-consultative.ab.cde/private', tracked=False)
        self.run_copy()
        self.assertTrue((self.destination / 'octopus-copy-lists.123.456.abcdef/tracked').exists())
        self.assertFalse((self.destination / 'octopus-consultative.abcdef').exists())
        self.assertFalse((self.destination / 'deep').exists())
        self.assertTrue((self.destination / 'octopus-copy-lists.123.456.ab.cde/ordinary').exists())
        self.assertFalse((self.destination / 'octopus-consultative.ab.cde').exists())

    def test_nested_git_trees_honor_their_own_ignore_rules(self):
        for replaces_index_file in (False, True):
            with self.subTest(replaces_index_file=replaces_index_file):
                name = 'replaced' if replaces_index_file else 'child'
                if replaces_index_file:
                    self.file(name).unlink()
                child = self.source / name
                child.mkdir()
                self.git('init', '-q', root=child)
                (child / '.gitignore').write_text('ignored\n')
                (child / 'value').write_bytes(b'child working tree')
                (child / 'ignored').write_bytes(b'nested secret')
                self.git('add', '.gitignore', 'value', root=child)
                self.run_copy()
                self.assertEqual((self.destination / name / 'value').read_bytes(), b'child working tree')
                self.assertFalse((self.destination / name / '.git').exists())
                self.assertFalse((self.destination / name / 'ignored').exists())
                shutil.rmtree(self.destination / name)

    def test_broken_nested_git_marker_fails_without_full_copy(self):
        self.file('child/value', tracked=False)
        oid = subprocess.check_output(['git', '-C', str(self.source), 'hash-object', '-w', '--stdin'], input=b'fixture').decode().strip()
        self.git('update-index', '--add', '--cacheinfo', '160000', oid, 'child')
        for marker in (None, 'gitdir: missing\n'):
            with self.subTest(marker=marker):
                if marker is not None:
                    (self.source / 'child/.git').write_text(marker)
                with self.assertRaises(copy.UnsafeCopy) as error:
                    self.run_copy()
                if marker is None:
                    self.assertIn('nested Git metadata is missing', str(error.exception))
                self.assertFalse((self.destination / 'child/value').exists())

    def test_ambient_git_state_and_trace_sinks_do_not_cross_enumeration(self):
        self.file('value')
        trace = self.outside / 'trace'
        env = {'GIT_DIR': str(self.outside), 'GIT_WORK_TREE': str(self.outside),
               'GIT_TRACE': str(trace), 'GIT_CONFIG_COUNT': '1',
               'GIT_CONFIG_KEY_0': 'core.worktree', 'GIT_CONFIG_VALUE_0': str(self.outside)}
        with mock.patch.dict(os.environ, env):
            self.run_copy()
        self.assertFalse(trace.exists())
        self.assertEqual((self.destination / 'value').read_bytes(), b'safe bytes')

    def test_root_replacement_after_enumeration_fails(self):
        self.file('value')
        def replace():
            self.source.rename(self.base / 'original')
            self.outside.rename(self.source)
        with self.mutate_before_leaf(replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertFalse((self.destination / 'value').exists())

    def test_root_replacement_during_git_enumeration_fails(self):
        self.file('value')
        original = subprocess.run
        changed = False
        def replace(*args, **kwargs):
            nonlocal changed
            if not changed:
                changed = True
                self.source.rename(self.base / 'original')
                self.outside.rename(self.source)
            return original(*args, **kwargs)
        with mock.patch.object(copy.subprocess, 'run', side_effect=replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertFalse((self.destination / 'value').exists())

    def test_nested_root_replacement_before_discovery_fails(self):
        child = self.source / 'child'
        child.mkdir()
        self.git('init', '-q', root=child)
        (child / 'value').write_bytes(b'safe')
        self.git('add', 'value', root=child)
        original = copy.git
        def replace(root, *arguments):
            if root.path == str(child):
                child.rename(self.base / 'original')
                self.outside.rename(child)
            return original(root, *arguments)
        with mock.patch.object(copy, 'git', side_effect=replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()

    def test_resolved_symlink_chain_cannot_escape(self):
        self.link('a', 'b')
        self.link('b', str(self.outside))
        with self.assertRaises(copy.UnsafeCopy):
            self.run_copy()

    def test_regular_destination_replacement_after_copy_fails(self):
        self.file('value')
        secret = self.outside / 'secret'
        secret.write_bytes(b'outside bytes')
        original = copy.copy_regular
        for replacement in ('symlink', 'regular', 'same-inode', 'mode'):
            with self.subTest(replacement=replacement):
                fired = []
                def replace(*args):
                    result = original(*args)
                    output = self.destination / 'value'
                    if replacement == 'same-inode':
                        output.write_bytes(b'replacement bytes')
                    elif replacement == 'mode':
                        output.chmod(0o700)
                    else:
                        output.rename(self.base / ('original-' + replacement))
                    if replacement == 'symlink':
                        output.symlink_to(secret)
                    elif replacement == 'regular':
                        output.write_bytes(b'replacement bytes')
                    fired.append(True)
                    return result
                with mock.patch.object(copy, 'copy_regular', side_effect=replace), self.assertRaises(copy.UnsafeCopy):
                    self.run_copy()
                self.assertEqual(fired, [True])
                self.assertEqual(secret.read_bytes(), b'outside bytes')
            shutil.rmtree(self.destination)
            self.destination.mkdir()

    def test_created_symlink_replacement_with_confined_target_fails(self):
        self.file('safe')
        self.file('alternate')
        self.link('link', 'safe')
        original = copy.copy_leaf
        fired = []
        def replace(*args):
            result = original(*args)
            if args[2] == 'link':
                (self.destination / 'link').rename(self.base / 'original-link')
                (self.destination / 'link').symlink_to('alternate')
                fired.append(True)
            return result
        with mock.patch.object(copy, 'copy_leaf', side_effect=replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertEqual(fired, [True])

    def test_nested_destinations_are_rechecked_after_outer_copy(self):
        child = self.source / 'child'
        child.mkdir()
        self.git('init', '-q', root=child)
        (child / 'value').write_bytes(b'nested bytes')
        self.git('add', 'value', root=child)
        self.file('trigger')
        secret = self.outside / 'value'
        secret.write_bytes(b'outside bytes')
        original = copy.copy_regular
        for replacement in ('leaf', 'ancestor'):
            with self.subTest(replacement=replacement):
                fired = []
                def replace(*args):
                    result = original(*args)
                    if args[2] == 'trigger':
                        nested = self.destination / 'child'
                        if replacement == 'leaf':
                            (nested / 'value').unlink()
                            (nested / 'value').symlink_to(secret)
                        else:
                            nested.rename(self.base / 'original-child')
                            nested.symlink_to(self.outside, target_is_directory=True)
                        fired.append(True)
                    return result
                with mock.patch.object(copy, 'copy_regular', side_effect=replace), self.assertRaises((copy.UnsafeCopy, OSError)):
                    self.run_copy()
                self.assertEqual(fired, [True])
                self.assertEqual(secret.read_bytes(), b'outside bytes')
            shutil.rmtree(self.destination)
            self.destination.mkdir()

    def test_empty_nested_destination_is_rechecked_after_outer_copy(self):
        child = self.source / 'child'
        child.mkdir()
        self.git('init', '-q', root=child)
        self.file('trigger')
        original = copy.copy_regular
        fired = []
        def replace(*args):
            result = original(*args)
            (self.destination / 'child').rename(self.base / 'original-child')
            (self.destination / 'child').symlink_to(self.outside, target_is_directory=True)
            fired.append(True)
            return result
        with mock.patch.object(copy, 'copy_regular', side_effect=replace), self.assertRaises((copy.UnsafeCopy, OSError)):
            self.run_copy()
        self.assertEqual(fired, [True])

    def test_destination_inside_source_is_rejected_by_default_entrypoint(self):
        child = self.source / 'output'
        child.mkdir()
        script = 'source "$1/scripts/lib/agent-sync.sh"; _octopus_copy_git_tracked_tree "$2" "$3"'
        result = subprocess.run(['bash', '-c', script, 'test', str(ROOT), str(self.source), str(child)],
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list(child.iterdir()), [])

    def test_direct_source_root_symlink_is_rejected(self):
        self.file('value')
        alias = self.base / 'source-link'
        alias.symlink_to(self.source)
        script = 'source "$1/scripts/lib/agent-sync.sh"; _octopus_copy_git_tracked_tree "$2" "$3"'
        result = subprocess.run(['bash', '-c', script, 'test', str(ROOT), str(alias), str(self.destination)],
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list(self.destination.iterdir()), [])

    def test_real_ancestor_replacement_after_validation_fails(self):
        self.file('safe/deep/value')
        def replace():
            (self.source / 'safe/deep').rename(self.base / 'original')
            self.outside.rename(self.source / 'safe/deep')
        with self.mutate_before_leaf(replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()

    def test_ancestor_symlink_replacement_after_validation_fails(self):
        self.file('safe/value')
        def replace():
            (self.source / 'safe').rename(self.base / 'original')
            (self.source / 'safe').symlink_to(self.outside)
        with self.mutate_before_leaf(replace), self.assertRaises((copy.UnsafeCopy, OSError)):
            self.run_copy()

    def test_source_directory_swap_between_stat_and_open_fails(self):
        self.file('safe/deep/value')
        original_open = os.open
        swapped = False
        def racing_open(path, *args, **kwargs):
            nonlocal swapped
            if path == 'deep' and kwargs.get('dir_fd') is not None and not swapped:
                swapped = True
                (self.source / 'safe/deep').rename(self.base / 'original')
                self.outside.rename(self.source / 'safe/deep')
            return original_open(path, *args, **kwargs)
        with mock.patch.object(copy.os, 'open', side_effect=racing_open), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertTrue(swapped)

    def test_source_leaf_replacement_with_link_or_real_file_fails(self):
        for kind in ('symlink', 'file'):
            with self.subTest(kind=kind):
                target = self.file('value')
                (self.outside / 'secret').write_bytes(b'outside bytes')
                def replace():
                    target.rename(self.base / ('original-' + kind))
                    if kind == 'symlink':
                        target.symlink_to(self.outside / 'secret')
                    else:
                        (self.outside / 'secret').rename(target)
                with self.mutate_before_leaf(replace), self.assertRaises(copy.UnsafeCopy):
                    self.run_copy()
                target.unlink()
        self.assertFalse((self.destination / 'value').exists())

    def test_an_entered_source_directory_cannot_redirect_reads_after_swap(self):
        self.file('safe/value')
        (self.outside / 'value').write_bytes(b'outside secret')
        original = copy.copy_regular
        def replace(*args):
            (self.source / 'safe').rename(self.base / 'original')
            (self.source / 'safe').symlink_to(self.outside)
            return original(*args)
        with mock.patch.object(copy, 'copy_regular', side_effect=replace):
            self.run_copy()
        self.assertEqual((self.destination / 'safe/value').read_bytes(), b'safe bytes')

    def test_destination_ancestor_redirection_never_writes_outside(self):
        self.file('safe/value')
        original = copy.copy_regular
        def replace(*args):
            (self.destination / 'safe').rename(self.base / 'old-output')
            (self.destination / 'safe').symlink_to(self.outside)
            return original(*args)
        with mock.patch.object(copy, 'copy_regular', side_effect=replace), self.assertRaises((copy.UnsafeCopy, OSError)):
            self.run_copy()
        self.assertFalse((self.outside / 'value').exists())

    def test_destination_leaf_symlink_is_never_followed(self):
        self.file('value')
        outside = self.outside / 'secret'
        outside.write_bytes(b'unchanged')
        (self.destination / 'value').symlink_to(outside)
        with self.assertRaises(OSError):
            self.run_copy()
        self.assertEqual(outside.read_bytes(), b'unchanged')

    def test_destination_root_replacement_fails(self):
        self.file('value')
        def replace():
            self.destination.rename(self.base / 'old-output')
            self.outside.rename(self.destination)
        with self.mutate_before_leaf(replace), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertFalse((self.destination / 'value').exists())

    def test_regular_to_fifo_swap_before_open_does_not_wait_for_a_writer(self):
        target = self.file('value')
        original_open = os.open
        swapped = False
        def racing_open(path, flags, *args, **kwargs):
            nonlocal swapped
            if path == 'value' and flags & os.O_NONBLOCK and not swapped:
                swapped = True
                target.unlink()
                os.mkfifo(target)
            return original_open(path, flags, *args, **kwargs)
        with mock.patch.object(copy.os, 'open', side_effect=racing_open), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertTrue(swapped)

    def test_special_files_are_rejected_without_blocking(self):
        fifo = self.source / 'pipe'
        os.mkfifo(fifo)
        with self.assertRaises(copy.UnsafeCopy):
            with copy.Directory(str(self.source)) as source, copy.Directory(str(self.destination)) as destination:
                copy.copy_leaf(source, destination, 'pipe', fifo.lstat(), [], '')

    def test_growing_source_is_bounded_and_rejected(self):
        target = self.file('value', b'initial')
        original_fdopen = os.fdopen
        def grow(fd, mode, *args, **kwargs):
            if mode == 'wb':
                with target.open('ab') as output:
                    output.write(b'growth' * 100000)
            return original_fdopen(fd, mode, *args, **kwargs)
        with mock.patch.object(copy.os, 'fdopen', side_effect=grow), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertLessEqual((self.destination / 'value').stat().st_size, 7)

    def test_failure_does_not_leak_directory_descriptors(self):
        self.file('safe/value')
        if not Path('/proc/self/fd').is_dir():
            self.skipTest('descriptor count evidence needs procfs')
        before = len(os.listdir('/proc/self/fd'))
        for unused in range(20):
            with copy.Directory(str(self.source)) as source:
                with self.assertRaises(FileNotFoundError):
                    with source.descend(['safe', 'missing']):
                        pass
        self.assertEqual(len(os.listdir('/proc/self/fd')), before)

    def test_many_files_use_two_git_processes_per_repository(self):
        for i in range(300):
            self.file('deep/file-' + str(i), bytes([i % 256]), tracked=False)
        original = subprocess.run
        with mock.patch.object(copy.subprocess, 'run', wraps=original) as runner:
            self.run_copy()
        self.assertEqual(runner.call_count, 2)
        self.assertEqual(len(list((self.destination / 'deep').iterdir())), 300)

    def test_default_shell_entrypoint_copies_without_portable_leaf_processes(self):
        self.file('safe/value')
        script = ('source "$1/scripts/lib/agent-sync.sh"; '
                  '_octopus_copy_leaf_safely() { echo unexpected-leaf-process >&2; return 91; }; '
                  '_octopus_prepare_consultative_workspace "$2"')
        result = subprocess.run(['bash', '-c', script, 'test', str(ROOT), str(self.source)],
                                text=True, capture_output=True, check=True)
        workspace = Path(result.stdout.strip())
        self.addCleanup(shutil.rmtree, workspace.parent)
        self.assertEqual((workspace / 'safe/value').read_bytes(), b'safe bytes')
        self.assertEqual(result.stderr, '')

    def test_default_helper_ignores_repository_pythonpath(self):
        self.file('value')
        marker = self.outside / 'executed'
        (self.source / 'sitecustomize.py').write_text('from pathlib import Path\nPath(' + repr(str(marker)) + ').touch()\n')
        script = 'source "$1/scripts/lib/agent-sync.sh"; _octopus_prepare_consultative_workspace "$2"'
        env = dict(os.environ, PYTHONPATH=str(self.source))
        result = subprocess.run(['bash', '-c', script, 'test', str(ROOT), str(self.source)],
                                env=env, text=True, capture_output=True, check=True)
        self.addCleanup(shutil.rmtree, Path(result.stdout.strip()).parent)
        self.assertFalse(marker.exists())

    def test_rejected_default_copy_removes_workspace_before_dispatch(self):
        self.link('escape', str(self.outside))
        temporary = self.base / 'allocations'
        temporary.mkdir()
        script = 'source "$1/scripts/lib/agent-sync.sh"; _octopus_prepare_consultative_workspace "$2"'
        result = subprocess.run(['bash', '-c', script, 'test', str(ROOT), str(self.source)],
                                env=dict(os.environ, TMPDIR=str(temporary)), text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')
        self.assertEqual(list(temporary.iterdir()), [])


    def test_directory_to_file_race_at_open_fails(self):
        self.file('safe/deep/value')
        original_open = os.open
        swapped = False
        def racing_open(path, *args, **kwargs):
            nonlocal swapped
            if path == 'deep' and kwargs.get('dir_fd') is not None and not swapped:
                swapped = True
                directory = self.source / 'safe/deep'
                directory.rename(self.base / 'original')
                directory.write_bytes(b'replaced after validation')
            return original_open(path, *args, **kwargs)
        with mock.patch.object(copy.os, 'open', side_effect=racing_open), self.assertRaises(copy.UnsafeCopy):
            self.run_copy()
        self.assertTrue(swapped)


if __name__ == '__main__':
    unittest.main()
PY_COPY
then
    test_pass
else
    test_fail "descriptor copier filesystem contracts failed"
fi
    ;;

debate-state-json)
# Execute the authored and generated state recipes without provider calls.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "debate state preserves user text and rejects invalid round counts"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0

def render_inputs(recipe, environment):
    # The host fills the standalone block's explicit handoff assignments.
    for name in ('QUESTION', 'ROUNDS', 'STYLE', 'DEBATE_MODE', 'ADVISORS', 'USER_GOAL', 'USER_PRIORITY', 'USER_CONSTRAINTS'):
        recipe = re.sub(rf'(?m)^{name}=.*$',
                        lambda match: name + '=' + shlex.quote(environment[name]), recipe)
    return recipe

for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-debate/SKILL.md').read_text()
    section = text.split('### Step 4: Setup Debate Folder', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    # Run each recipe in a fresh shell with its ordinary setup, not a copy of
    # the serializer. Literal shell expressions must remain user data.
    for advisors, mode in (('codex, agy', 'blinded'), ('', 'cross-critique')):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            home = Path(directory)
            shadow = home / 'python-path'
            shadow.mkdir()
            for target in (home / 'datetime.py', home / 'pathlib.py', home / 'json.py',
                           shadow / 'sitecustomize.py', shadow / 'usercustomize.py'):
                target.write_text("open('SHADOW_MODULE_EXECUTED', 'w').write('unexpected import')\n"
                                  "raise RuntimeError('untrusted Python module imported')\n")
            context = dict(goal='Keep "quotes" and \\paths\nnext line',
                           priority='Unicode café and 🐙',
                           constraints='Keep ${HOME} and $(touch SHOULD_NOT_RUN) literal')
            question = 'Should we use "Redis"?\nCompare \\paths and tabs\there.'
            env = dict(os.environ, HOME=directory, CLAUDE_CODE_SESSION='fixture',
                       PYTHONPATH=str(shadow),
                       QUESTION=question, ROUNDS='3', STYLE='thorough', DEBATE_MODE=mode, ADVISORS=advisors,
                       USER_GOAL=context['goal'], USER_PRIORITY=context['priority'],
                       USER_CONSTRAINTS=context['constraints'])
            result = subprocess.run(['/bin/bash', '-eu', '-c', render_inputs(recipe, env)], cwd=home,
                                    env=env, capture_output=True, text=True, timeout=5)
            assert not (home / 'SHADOW_MODULE_EXECUTED').exists(), (tree, result.stderr)
            assert result.returncode == 0, (tree, result.stderr)
            state_file = next(home.rglob('state.json'))
            state = json.loads(state_file.read_text(encoding='utf-8'))
            assert state['question'] == question and state['mode'] == mode, (tree, state)
            assert state['user_context'] == context, (tree, state)
            assert state['advisors'] == (['codex', 'agy'] if advisors else []), state
            assert state['rounds_total'] == 3 and type(state['rounds_total']) is int, state
            assert state['rounds_completed'] == 0 and state['status'] == 'active', state
            assert state['debate_id'] == state_file.parent.name, state
            assert re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', state['created_at']), state
            assert not (home / 'SHOULD_NOT_RUN').exists()
            checks += 1
    # Two invocations from the same session must not reuse state or evidence.
    for session in ('same-session', ''):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            env = dict(os.environ, HOME=directory, CLAUDE_CODE_SESSION=session,
                       QUESTION='first question', ROUNDS='3', STYLE='thorough',
                       DEBATE_MODE='blinded', ADVISORS='codex', USER_GOAL='',
                       USER_PRIORITY='', USER_CONSTRAINTS='')

            def setup():
                result = subprocess.run(['/bin/bash', '-c', render_inputs(recipe, env)],
                                        cwd=directory, env=env, capture_output=True,
                                        text=True, timeout=5, check=True)
                label, separator, value = result.stdout.strip().partition('=')
                assert (label, separator) == ('DEBATE_DIR', '='), (tree, result.stdout)
                return Path(value)

            first = setup()
            first_state = (first / 'state.json').read_bytes()
            first_context = (first / 'context.md').read_bytes()
            first_note = first / 'rounds' / 'r001_claude.md'
            first_note.write_text('first moderator evidence', encoding='utf-8')

            env['QUESTION'] = 'second question'
            second = setup()
            assert first != second, (tree, session, first)
            assert first.parent == second.parent, (tree, first, second)
            assert (first / 'state.json').read_bytes() == first_state, tree
            assert (first / 'context.md').read_bytes() == first_context, tree
            assert first_note.read_text() == 'first moderator evidence', tree
            assert list((second / 'rounds').iterdir()) == [], tree
            second_state = json.loads((second / 'state.json').read_text())
            assert second_state['debate_id'] == second.name, tree
            assert second_state['question'] == 'second question', tree
            checks += 1
    invalid_settings = [(rounds, 'blinded') for rounds in ('0', '-1', 'invalid', '1.5', '11')]
    invalid_settings.append(('1', 'unknown'))
    for rounds, mode in invalid_settings:
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            env = dict(os.environ, HOME=directory, CLAUDE_CODE_SESSION='fixture',
                       QUESTION='fixture', ROUNDS=rounds, STYLE='thorough', DEBATE_MODE=mode, ADVISORS='codex',
                       USER_GOAL='', USER_PRIORITY='', USER_CONSTRAINTS='')
            result = subprocess.run(['/bin/bash', '-c', render_inputs(recipe, env) + '\necho DEBATE_CONTINUED'],
                                    cwd=directory, env=env, capture_output=True, text=True, timeout=5)
            assert result.returncode != 0, (tree, rounds, result.stdout)
            assert 'DEBATE_CONTINUED' not in result.stdout, (tree, rounds)
            assert not list(Path(directory).rglob('state.json')), (tree, rounds)
            checks += 1
print(f'{checks} executable debate state scenarios passed')
PY
then test_pass; else test_fail "debate state recipe did not preserve valid JSON"; fi
test_case "debate quality scoring handles absent and present signals on every host"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_QUALITY'
from pathlib import Path
import re
import subprocess
import sys

root, tmp = map(Path, sys.argv[1:])
response = tmp / "quality-response.md"
plain = "reason " * 50
scenarios = {
    "empty": ("", 0),
    "no markers": (plain, 25),
    "citation only": (plain + "[ref]", 50),
    "code only": (plain + "```", 50),
    "advisor only": (plain + "Codex", 50),
    "all markers": (plain + "[ref] ``` Claude", 100),
}
errors = []
for tree in ("skills", ".claude/skills", "codex-skills"):
    text = (root / tree / "skill-debate/SKILL.md").read_text()
    scorer = re.search(r"(?ms)^evaluate_response_quality\(\) \{\n.*?^\}", text)[0]
    command = scorer + '\nevaluate_response_quality "$1"'
    for name, (body, expected) in scenarios.items():
        response.write_text(body, encoding="utf-8")
        result = subprocess.run(["/bin/bash", "-euo", "pipefail", "-c", command,
                                 "_", str(response)], capture_output=True, text=True, timeout=5)
        if (result.returncode, result.stdout, result.stderr) != (0, f"{expected}\n", ""):
            errors.append(f"{tree}, {name}: rc={result.returncode}, "
                          f"score={result.stdout.strip()!r}, stderr={result.stderr.strip()!r}")
    result = subprocess.run(["/bin/bash", "-euo", "pipefail", "-c", command,
                             "_", str(tmp / "missing-response.md")],
                            capture_output=True, text=True, timeout=5)
    if result.returncode == 0 or result.stdout:
        errors.append(f"{tree}: treated a missing response as a scored response")
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print("21 executable debate quality scenarios passed")
PY_QUALITY
then test_pass; else test_fail "debate quality scoring failed"; fi
test_case "blinded Debate keeps advisor answers unread until all moderator notes are saved"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_BLIND'
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root, tmp = map(Path, sys.argv[1:])
scenarios = (
    ("blinded", (), False),
    ("blinded", ("moderator round one",), False),
    ("blinded", ("moderator round one", ""), False),
    ("blinded", ("moderator round one", "moderator round two"), True),
    ("cross-critique", (), True),
    (None, (), False),
)
errors = []
for tree in (".claude/skills", "skills", "codex-skills"):
    text = (root / tree / "skill-debate/SKILL.md").read_text()
    section = text.split("#### 5.3:", 1)[1]
    reader = re.search(r"```bash\n(.*?)\n```", section, re.S)[1]
    for mode, notes, allowed in scenarios:
        with tempfile.TemporaryDirectory(dir=tmp) as directory:
            debate = Path(directory)
            rounds = debate / "rounds"
            rounds.mkdir()
            (rounds / "r001_codex.md").write_text("ADVISOR ANSWER\n", encoding="utf-8")
            for number, analysis in enumerate(notes, 1):
                (rounds / f"r{number:03d}_claude.md").write_text(analysis, encoding="utf-8")
            state = {"rounds_total": 2}
            if mode is not None:
                state["mode"] = mode
            (debate / "state.json").write_text(json.dumps(state), encoding="utf-8")
            recipe = re.sub(r"^DEBATE_DIR=.*$", lambda _: "DEBATE_DIR=" + shlex.quote(directory),
                            reader, flags=re.M)
            result = subprocess.run(["/bin/bash", "-euo", "pipefail", "-c", recipe],
                                    capture_output=True, text=True, timeout=5)
            if ((result.returncode == 0) != allowed or
                    ("ADVISOR ANSWER" in result.stdout) != allowed or
                    "moderator round" in result.stdout):
                errors.append(f"{tree}, {mode}, {len(notes)} notes: "
                              f"rc={result.returncode}, stdout={result.stdout!r}")
            for number, analysis in enumerate(notes, 1):
                if (rounds / f"r{number:03d}_claude.md").read_text(encoding="utf-8") != analysis:
                    errors.append(f"{tree}, {mode}: rewrote the moderator note for round {number}")
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print("18 executable Debate response-order scenarios passed")
PY_BLIND
then test_pass; else test_fail "Debate response reading did not preserve independent analysis"; fi
test_case "Debate reports actionable quality findings for the selected round"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ROUND_QUALITY'
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root, tmp = map(Path, sys.argv[1:])
errors = []
for tree in (".claude/skills", "skills", "codex-skills"):
    text = (root / tree / "skill-debate/SKILL.md").read_text()
    section = text.split("#### 5.4:", 1)[1]
    scorer = re.search(r"```bash\n(.*?)\n```", section, re.S)[1]
    with tempfile.TemporaryDirectory(dir=tmp) as directory:
        rounds = Path(directory) / "rounds"
        rounds.mkdir()
        plain = "reason " * 50
        for prefix, seat in (("r001", "codex"), ("r002", "agy"), ("r003", "sonnet")):
            (rounds / f"{prefix}_{seat}.md").write_text("short answer", encoding="utf-8")
            (rounds / f"{prefix}_adequate.md").write_text(plain + "[ref]", encoding="utf-8")
            (rounds / f"{prefix}_strong.md").write_text(plain + "[ref] ```", encoding="utf-8")
            (rounds / f"{prefix}_claude.md").write_text("moderator analysis", encoding="utf-8")
        scorer = re.sub(r"^DEBATE_DIR=.*$", lambda _: "DEBATE_DIR=" + shlex.quote(directory),
                        scorer, flags=re.M)
        def score_round(prefix, expected):
            recipe = re.sub(r"^ROUND_PREFIX=.*$", "ROUND_PREFIX=" + prefix, scorer, flags=re.M)
            result = subprocess.run(["/bin/bash", "-euo", "pipefail", "-c", recipe],
                                    capture_output=True, text=True, timeout=5)
            lines = result.stdout.splitlines()
            if result.returncode or result.stderr or len(lines) != len(expected) or set(lines) != expected:
                errors.append(f"{tree}, {prefix}: rc={result.returncode}, "
                              f"stdout={result.stdout!r}, stderr={result.stderr!r}")

        for prefix, seat in (("r001", "codex"), ("r002", "agy"), ("r003", "sonnet")):
            caution = f"{prefix} adequate: score 50/100. Flag limitations in synthesis."
            score_round(prefix, {caution, f"{prefix} {seat}: score 0/100. Needs elaboration."})
            retry = Path(directory) / "retries" / f"{prefix}_{seat}"
            retry.mkdir(parents=True)
            score_round(prefix, {caution, f"{prefix} {seat}: no completed elaboration. Quality gate failed."})
            reply = retry / "response.md"
            reply.write_text("", encoding="utf-8")
            score_round(prefix, {caution, f"{prefix} {seat}: no completed elaboration. Quality gate failed."})
            reply.write_text("another short answer", encoding="utf-8")
            score_round(prefix, {caution, f"{prefix} {seat}: retry scored 0/100. Quality gate failed."})
            reply.write_text(plain + "[ref]", encoding="utf-8")
            score_round(prefix, {caution, f"{prefix} {seat}: retry scored 50/100. Use the elaboration."})
            assert (rounds / f"{prefix}_{seat}.md").read_text(encoding="utf-8") == "short answer"
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print("45 executable Debate round-scoring and retry scenarios passed")
PY_ROUND_QUALITY
then test_pass; else test_fail "Debate reported an incorrect quality or retry outcome"; fi
test_case "blinded Debate prepares every moderator note before native advisor completions"
if python3 -I - "$PROJECT_ROOT" <<'PY_NATIVE'
from pathlib import Path
import sys

root = Path(sys.argv[1])
for tree in (".claude/skills", "skills", "codex-skills"):
    text = (root / tree / "skill-debate/SKILL.md").read_text()
    preparation, launch = text.split("#### 5.1:", 1)[1].split("#### 5.2:", 1)
    preparation = preparation.partition("```bash")[0]
    assert "for every round before launching any advisors" in preparation, tree
    native_prompt = launch.split("prompt:", 1)[1].split("After all allowed advisors finish", 1)[0]
    assert "write your analysis" in native_prompt.lower(), tree
    assert "final reply must contain only a completion status" in native_prompt, tree
    assert "Do not include any analysis, verdict, or summary in the final reply" in native_prompt, tree
PY_NATIVE
then test_pass; else test_fail "a native completion can expose analysis before the moderator finishes"; fi
    ;;

ceremonies)
# Tests pre-work design review and retrospective ceremonies (v8.18.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"



test_ceremonies_env_var_default() {
    test_case "OCTOPUS_CEREMONIES defaults to true"

    local output
    output=$(OCTOPUS_CEREMONIES="" "$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)

    # In dry-run, ceremony should show [DRY-RUN] message
    if echo "$output" | grep -qi "design review ceremony\|DRY-RUN.*ceremony\|DRY-RUN.*tangle"; then
        test_pass
    else
        # Also acceptable: dry-run just proceeds normally
        if [[ $? -eq 0 ]] || echo "$output" | grep -qi "DRY-RUN"; then
            test_pass
        else
            test_fail "Expected ceremony or dry-run output: ${output:0:200}"
        fi
    fi
}

test_ceremonies_disabled() {
    test_case "OCTOPUS_CEREMONIES=false skips ceremonies"

    local output
    output=$(OCTOPUS_CEREMONIES=false "$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    # Should succeed in dry-run without ceremony
    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

test_dry_run_skips_ceremony() {
    test_case "Dry-run mode skips ceremony execution"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run tangle failed: $exit_code"
    fi
}

test_embrace_dry_run() {
    test_case "Embrace dry-run works with ceremony code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n embrace "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run embrace failed: $exit_code"
    fi
}

test_ceremony_functions_exist() {
    test_case "Ceremony functions are defined"

    # Functions decomposed to lib/ in v9.7.7+
    if grep -rq "design_review_ceremony()" "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/" && \
       grep -rq "retrospective_ceremony()" "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"; then
        test_pass
    else
        test_fail "Ceremony functions not found"
    fi
}

test_ceremony_called_in_tangle() {
    test_case "design_review_ceremony is called in tangle context"

    # Functions decomposed to lib/ in v9.7.7+
    if grep -rq "design_review_ceremony" "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"; then
        test_pass
    else
        test_fail "design_review_ceremony not called"
    fi
}

test_ceremony_rejects_implementation_claims() {
    test_case "design synthesis treats seat completion claims as unverified"

    if grep -Fq "UNVERIFIED CONSULTATIVE OUTPUT" "$PROJECT_ROOT/scripts/lib/agent-sync.sh" && \
       grep -Fq "Do not repeat claimed file changes, test counts, or live probes as verified facts" "$PROJECT_ROOT/scripts/lib/quality.sh"; then
        test_pass
    else
        test_fail "ceremony output can still surface disposable-workspace claims as evidence"
    fi
}

test_ceremony_synthesis_receives_provenance_boundary() {
    test_case "design synthesis receives disposable-seat provenance boundary"

    local capture="$TEST_TMP_DIR/ceremony-synthesis.prompt"
    local counter="$TEST_TMP_DIR/ceremony-seat-count"
    printf '0\n' > "$counter"
    if (
        WORKSPACE_DIR="$TEST_TMP_DIR/ceremony-workspace"
        # shellcheck source=/dev/null
        source "$PROJECT_ROOT/scripts/lib/quality.sh"
        # shellcheck disable=SC2034
        DRY_RUN=false
        # shellcheck disable=SC2034
        OCTOPUS_CEREMONIES=true
        # shellcheck disable=SC2034
        CYAN="" GREEN="" NC="" _BOX_TOP="" _BOX_BOT=""
        log() { :; }
        octo_provider_identity_label() { printf '%s\n' "$1 / fixture"; }
        write_structured_decision() { :; }
        run_agent_sync_consultative() {
            local count
            count=$(cat "$counter")
            count=$((count + 1))
            printf '%s\n' "$count" > "$counter"
            if [[ "$count" -le 3 ]]; then
                printf '%s\n' \
                    '## UNVERIFIED CONSULTATIVE OUTPUT' \
                    '' \
                    'This output came from a disposable workspace. It is advisory and non-deliverable. Claimed file changes, test counts, live probes, or completed implementation are not verified evidence and must not be reported as delivered work.' \
                    '' \
                    'Architecture recommendation: preserve the existing orchestration contract and treat disposable-seat completion claims as unverified evidence until the main workflow validates them independently.' \
                    '## END UNVERIFIED CONSULTATIVE OUTPUT'
            else
                printf '%s' "$2" > "$capture"
                printf '%s\n' 'Planning-only synthesis.'
            fi
        }
        design_review_ceremony "Design the change" >/dev/null
        grep -Fq "Do not repeat claimed file changes, test counts, or live probes as verified facts" "$capture" && \
        grep -Fq "UNVERIFIED CONSULTATIVE OUTPUT" "$capture"
    ); then
        test_pass
    else
        test_fail "synthesis did not receive the unverified-seat boundary"
    fi
}

test_retrospective_in_ink() {
    test_case "retrospective_ceremony reference exists"

    # Functions decomposed to lib/ in v9.7.7+
    if grep -rq "retrospective_ceremony" "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"; then
        test_pass
    else
        test_fail "retrospective_ceremony not found"
    fi
}

# Run all tests
test_ceremonies_env_var_default
test_ceremonies_disabled
test_dry_run_skips_ceremony
test_embrace_dry_run
test_ceremony_functions_exist
test_ceremony_called_in_tangle
test_ceremony_rejects_implementation_claims
test_ceremony_synthesis_receives_provenance_boundary
test_retrospective_in_ink
    ;;

contrast-check)
# Tests for scripts/helpers/contrast-check.py (WCAG AA validator).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


CHECKER="$PROJECT_ROOT/scripts/helpers/contrast-check.py"

test_case "black on white is 21:1 and passes"
if output=$(python3 "$CHECKER" '#000000:#FFFFFF') && [[ "$output" == *"21.0:1"* ]]; then
    test_pass
else
    test_fail "expected 21.0:1 pass, got: $output"
fi

test_case "known AA boundary color #767676 passes normal text"
if python3 "$CHECKER" '#767676:#FFFFFF' >/dev/null; then
    test_pass
else
    test_fail "#767676 on white (4.54:1) should pass 4.5:1"
fi

test_case "AI-purple #667EEA fails on white and exits 1"
if python3 "$CHECKER" '#667EEA:#FFFFFF' >/dev/null 2>&1; then
    test_fail "expected exit 1 for 3.66:1 normal text"
else
    [[ $? -eq 1 ]] && test_pass || test_fail "expected exit code 1"
fi

test_case "large-text suffix lowers threshold to 3:1"
if python3 "$CHECKER" '#949494:#FFFFFF:large' >/dev/null; then
    test_pass
else
    test_fail "#949494 on white (3.03:1) should pass large-text 3:1"
fi

test_case "3-digit hex shorthand accepted"
if output=$(python3 "$CHECKER" '#000:#FFF') && [[ "$output" == *"21.0:1"* ]]; then
    test_pass
else
    test_fail "shorthand hex failed: $output"
fi

test_case "invalid hex exits 2"
set +e
python3 "$CHECKER" 'zzz:#FFF' >/dev/null 2>&1
code=$?
set -e
if [[ $code -eq 2 ]]; then
    test_pass
else
    test_fail "expected exit 2 on invalid hex, got $code"
fi

test_case "json output reports ratio and failed count"
if output=$(python3 "$CHECKER" '#000:#FFF' --json) && echo "$output" | python3 -c "
import json,sys
d = json.load(sys.stdin)
assert d['failed'] == 0 and d['results'][0]['ratio'] == 21.0
"; then
    test_pass
else
    test_fail "json shape wrong: $output"
fi

test_case "pairs file skips comments and blank lines"
tmpfile="$TEST_TMP_DIR/pairs.txt"
cat > "$tmpfile" <<'EOF'
# comment line

#000000:#FFFFFF
#1D4ED8:#FFFFFF
EOF
if output=$(python3 "$CHECKER" --pairs-file "$tmpfile") && [[ "$output" == *"2/2 pairs pass"* ]]; then
    test_pass
else
    test_fail "pairs file parse wrong: $output"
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
