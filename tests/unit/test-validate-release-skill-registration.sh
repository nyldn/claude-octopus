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

# Validate release skill registration
group_tag="$$.validate-release-skill-registration.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group validate-release-skill-registration || exit 1
set +uo pipefail
# Regression test for issue #829.
#
# validate-release.sh's skill registration check only searched
# skills/<name>/SKILL.md (depth 2 below skills/), so skills nested one level
# deeper at skills/<pack>/<name>/SKILL.md (skills/octopus-starter-pack/*) were
# reported as "does not exist" even though they were registered in
# plugin.json and present on disk.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "validate-release.sh skill registration (issue #829)"

VALIDATE_RELEASE="$PROJECT_ROOT/scripts/validate-release.sh"

test_case "validate-release.sh exists"
if [[ -f "$VALIDATE_RELEASE" ]]; then
    test_pass
else
    test_fail "missing $VALIDATE_RELEASE"
    test_summary
    exit 1
fi

test_case "find_skill_md_files locates ordinary and one-level-nested SKILL.md, ignoring other files"
FIXTURE_DIR="$TEST_TMP_DIR/skill-fixture-$$"
rm -rf "$FIXTURE_DIR"
mkdir -p "$FIXTURE_DIR/skills/plain-skill"
mkdir -p "$FIXTURE_DIR/skills/starter-pack/nested-skill"
printf -- '---\nname: plain-skill\n---\n' > "$FIXTURE_DIR/skills/plain-skill/SKILL.md"
printf -- '---\nname: nested-skill\n---\n' > "$FIXTURE_DIR/skills/starter-pack/nested-skill/SKILL.md"
printf 'not a skill file\n' > "$FIXTURE_DIR/skills/plain-skill/README.md"

FUNC_SRC=$(sed -n '/^find_skill_md_files()/,/^}/p' "$VALIDATE_RELEASE")
if [[ -z "$FUNC_SRC" ]]; then
    test_fail "find_skill_md_files() helper not found in validate-release.sh"
else
    eval "$FUNC_SRC"
    found=$(find_skill_md_files "$FIXTURE_DIR/skills" | sed "s|^$FIXTURE_DIR/skills/||;s|/SKILL.md\$||" | sort)
    expected=$'plain-skill\nstarter-pack/nested-skill'
    if [[ "$found" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected:\n$expected\ngot:\n$found"
    fi
fi
rm -rf "$FIXTURE_DIR"

test_case "real octopus-starter-pack nested skills are reported registered, not missing"
CURRENT_VERSION=$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")
OUTPUT=$(cd "$PROJECT_ROOT" && bash "$VALIDATE_RELEASE" "$CURRENT_VERSION" 2>&1 || true)

if grep -cF -- "Registered skill 'octopus-starter-pack" <<< "$OUTPUT" >/dev/null; then
    test_fail "validate-release.sh still reports registered nested skills as missing:\n$(grep -F -- "octopus-starter-pack" <<< "$OUTPUT")"
elif grep -cE -- "All [0-9]+ skills properly registered" <<< "$OUTPUT" >/dev/null; then
    test_pass
else
    test_fail "could not confirm skill registration passed; output:\n$OUTPUT"
fi

test_case "release registration accepts the same leaf, scalar and container forms as assembly"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REGISTRATION_FORMS'
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
root = Path(sys.argv[1])
temp_root = sys.argv[2]
source = (root / 'scripts/validate-release.sh').read_text()
section = source[source.index('find_skill_md_files()'):source.index('# 7. SKILL FRONTMATTER FORMAT CHECK')]
with tempfile.TemporaryDirectory(prefix='octopus[1] with spaces ', dir=temp_root) as temporary:
    fixture = Path(temporary)
    (fixture / '.claude-plugin').mkdir()
    (fixture / 'scripts').mkdir()
    shutil.copyfile(root / 'scripts/validate-plugin-assembly.py', fixture / 'scripts/validate-plugin-assembly.py')
    for name in ('one', 'pack/two'):
        path = fixture / 'skills' / name
        path.mkdir(parents=True)
        (path / 'SKILL.md').write_text('---\nname: ' + name.split('/')[-1] +
            '\ndescription: Fixture\ndisable-model-invocation: true\n---\nNative skill\n')
    shutil.copytree(fixture / 'skills', fixture / '.claude/skills')
    manifest = fixture / '.claude-plugin/plugin.json'
    valid = [['./skills/one/', './skills/pack/two/'], './skills/', ['./skills/'],
             ['./skills/one', './skills/pack/'], ['./skills/', './skills/one/'],
             None, [], ['./skills/one/']]
    invalid = [['./skills/missing/'], ['../escape'], [7], {'path': './skills/'}]
    for registrations in valid + invalid:
        data = dict(name='octo', version='1.0.0', description='Fixture')
        if registrations is not None:
            data['skills'] = registrations
        manifest.write_text(json.dumps(data))
        command = 'set -euo pipefail\nROOT_DIR="$1"\nerrors=0\nGREEN=\nNC=\nlog() { printf "%s\\n" "$*" >&2; }\n' + section + '\nexit "$errors"\n'
        result = subprocess.run(['bash', '-c', command, 'registration-check', str(fixture)], capture_output=True, text=True)
        assert (result.returncode == 0) == (registrations in valid), (registrations, result.stdout, result.stderr)
        if registrations in valid:
            assert 'All 2 skills properly registered' in result.stdout, (registrations, result.stdout)
print('8 supported and 4 invalid registration forms checked through the release section')
PY_REGISTRATION_FORMS
then test_pass; else test_fail "release and assembly disagree on supported registration forms"; fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group validate-release-skill-registration "$group_status"

# Validate release tag scope
group_tag="$$.validate-release-tag-scope.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group validate-release-tag-scope || exit 1
set +uo pipefail
# Feature branches may validate release contents without impersonating a release commit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VALIDATE_RELEASE="$PROJECT_ROOT/scripts/validate-release.sh"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "validate-release tag mismatch scope"

# Load only the tag-scope function so fixtures cannot run the whole validator.
load_tag_scope_helper() {
    local helper
    helper=$(awk '
        /^tag_mismatch_is_fatal\(\)/ { capture = 1 }
        capture { print }
        capture && /^}/ { exit }
    ' "$VALIDATE_RELEASE")
    [[ -n "$helper" ]] || return 1
    eval "$helper"
}

test_case "tag scope helper is available"
if load_tag_scope_helper; then
    test_pass
else
    test_fail "tag_mismatch_is_fatal helper not found"
fi

test_case "tag mismatch remains fatal on main"
CURRENT_BRANCH=main
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "main could ignore a mismatched release tag"
fi

test_case "tag mismatch remains fatal on a release branch"
CURRENT_BRANCH=release/v10.1.0
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "release branch could ignore a mismatched release tag"
fi

test_case "tag mismatch remains fatal on detached HEAD"
CURRENT_BRANCH=
if tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "detached HEAD could ignore a mismatched release tag"
fi

test_case "ordinary feature branch treats an existing release tag as validation-only"
# shellcheck disable=SC2034 # Used by the sourced fixture.
CURRENT_BRANCH=feat/simplify-install-setup-use
if ! tag_mismatch_is_fatal; then
    test_pass
else
    test_fail "feature branch incorrectly requires the existing release tag at HEAD"
fi

test_case "mismatched-tag branch is guarded by the tag scope helper"
tag_block=$(sed -n '/if git tag -l/,/^    fi$/p' "$VALIDATE_RELEASE")
if grep -q 'tag_mismatch_is_fatal' <<< "$tag_block"; then
    test_pass
else
    test_fail "tag mismatch handling does not consult tag scope"
fi

test_case "release validation never writes tags or GitHub releases, including on clean main"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'READ_ONLY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

source = Path(sys.argv[1]) / 'scripts/validate-release.sh'
with tempfile.TemporaryDirectory(prefix='release-readonly-', dir=sys.argv[2]) as temporary:
    root = Path(temporary) / 'plugin'
    root.mkdir()
    (root / 'scripts/helpers').mkdir(parents=True)
    shutil.copyfile(source, root / 'scripts/validate-release.sh')
    shutil.copyfile(source.with_name('validate-plugin-assembly.py'),
                    root / 'scripts/validate-plugin-assembly.py')
    audit = root / 'scripts/helpers/audit-provider-contracts.sh'
    audit.write_text('#!/usr/bin/env bash\nprintf "SUMMARY fixture audit passed\\n"\n')
    audit.chmod(0o755)
    for directory in ['.claude-plugin', '.codex-plugin', '.cursor-plugin', '.factory-plugin', 'commands', 'skills/flow-fixture', '.claude/skills/flow-fixture', 'codex-skills/flow-fixture']:
        (root / directory).mkdir(parents=True)
    version = '99.1.0'
    plugin = {'name': 'octo', 'description': 'Native fixture plugin', 'version': version, 'commands': ['./commands/fixture.md'],
              'skills': ['./skills/flow-fixture']}
    (root / '.claude-plugin/plugin.json').write_text(json.dumps(plugin, indent=2))
    (root / '.claude-plugin/marketplace.json').write_text(json.dumps({'plugins': [
        {'name': 'octo', 'version': version, 'description': 'v' + version}]}, indent=2))
    for directory in ['.codex-plugin', '.cursor-plugin', '.factory-plugin']:
        (root / directory / 'plugin.json').write_text(json.dumps({'name': 'claude-octopus', 'version': version}, indent=2))
    (root / '.factory-plugin/marketplace.json').write_text(json.dumps({'plugins': [
        {'name': 'claude-octopus', 'version': version}]}, indent=2))
    (root / 'package.json').write_text(json.dumps({'version': version, 'files': [
        '.claude-plugin/', '.codex-plugin/', '.cursor-plugin/', '.factory-plugin/',
        '.opencode/', '.mcp.json', 'bin/', 'managed-settings.d/', 'skills/', 'docs/']}, indent=2))
    (root / 'README.md').write_text('Version-' + version + '\n')
    (root / 'CHANGELOG.md').write_text('## [' + version + '] - 2026-01-01\n\nFixture release.\n')
    (root / 'commands/fixture.md').write_text('---\ncommand: fixture\n---\n')
    (root / 'skills/flow-fixture/SKILL.md').write_text(
        '---\nname: flow-fixture\ndescription: Native release fixture\ndisable-model-invocation: true\n---\n')
    fixture_skill = (root / 'skills/flow-fixture/SKILL.md').read_text()
    (root / '.claude/skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    (root / 'codex-skills/flow-fixture/SKILL.md').write_text(fixture_skill)
    codex_manifest = root / '.codex-plugin/plugin.json'
    codex_data = json.loads(codex_manifest.read_text())
    codex_data['skills'] = './codex-skills/'
    codex_manifest.write_text(json.dumps(codex_data, indent=2))
    binaries = Path(temporary) / 'bin'
    binaries.mkdir()
    cli = r'''
import json
import os
from pathlib import Path
import sys

name = Path(sys.argv[0]).name
args = sys.argv[1:]
with Path(os.environ['FIXTURE_COMMAND_LOG']).open('a') as log:
    log.write(json.dumps([name, args]) + '\n')
if name == 'claude':
    if args == ['--help']:
        print('--plugin-url --plugin-dir .zip')
    raise SystemExit(0)
if name == 'git':
    if args[:1] == ['-C']:
        args = args[2:]
    if args == ['rev-parse', '--is-inside-work-tree']:
        print('true')
    elif args == ['rev-parse', 'HEAD'] or args[:1] == ['rev-list']:
        print('b' * 40 if os.environ['FIXTURE_TAG'] == 'mismatch' and args[:1] == ['rev-list'] else 'a' * 40)
    elif args == ['branch', '--show-current']:
        print('main')
    elif args == ['status', '--porcelain']:
        pass
    elif args[:1] == ['show-ref']:
        raise SystemExit(0 if os.environ['FIXTURE_TAG'] != 'missing' else 1)
    elif args[:2] == ['tag', '-l']:
        if os.environ['FIXTURE_TAG'] != 'missing':
            print('v99.1.0')
    elif args[:1] == ['ls-remote']:
        print('a' * 40 + '\trefs/tags/v99.1.0')
    else:
        print('Forbidden git operation: ' + repr(args), file=sys.stderr)
        raise SystemExit(88)
    raise SystemExit(0)
if name == 'gh':
    if args == ['auth', 'status']:
        raise SystemExit(0)
    if args[:2] == ['release', 'view']:
        raise SystemExit(0 if os.environ['FIXTURE_RELEASE'] == 'present' else 1)
    print('Forbidden gh operation: ' + repr(args), file=sys.stderr)
    raise SystemExit(88)
raise SystemExit(89)
'''
    for name in ['git', 'gh', 'claude']:
        path = binaries / name
        path.write_text('#!' + sys.executable + '\n' + cli)
        path.chmod(0o755)
    for tag, release, expected in [('missing', 'missing', 0), ('present', 'missing', 0),
                                   ('present', 'present', 0), ('mismatch', 'missing', 1)]:
        log = Path(temporary) / (tag + '-' + release + '.jsonl')
        env = dict(os.environ, PATH=str(binaries) + os.pathsep + os.environ['PATH'],
                   HOME=str(Path(temporary) / 'home'), FIXTURE_COMMAND_LOG=str(log),
                   FIXTURE_TAG=tag, FIXTURE_RELEASE=release, OCTOPUS_RELEASE_RUNTIME_SMOKE='0')
        result = subprocess.run(['bash', str(root / 'scripts/validate-release.sh')],
                                cwd=root, env=env, capture_output=True, text=True)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        calls = [(name, args[2:] if name == 'git' and args[:1] == ['-C'] else args)
                 for name, args in calls]
        assert all(name != 'git' or args in [
            ['rev-parse', '--is-inside-work-tree'], ['rev-parse', 'HEAD'],
            ['branch', '--show-current'], ['status', '--porcelain'],
            ['tag', '-l', 'v99.1.0'], ['rev-list', '-n', '1', 'v99.1.0'],
            ['show-ref', '--verify', '--quiet', 'refs/tags/v99.1.0'],
            ['show-ref', '--verify', '--quiet', 'refs/tags/99.1.0'],
            ['ls-remote', 'origin', 'refs/tags/v99.1.0'],
            ['ls-remote', 'origin', 'refs/tags/v99.1.0^{}']]
            for name, args in calls), calls
        assert not any(name == 'gh' and args[:2] != ['release', 'view'] and
                       args != ['auth', 'status'] for name, args in calls), calls
        assert result.returncode == expected, (tag, release, result.returncode, result.stdout, result.stderr)
        if tag == 'missing' or release == 'missing':
            assert 'scripts/release.sh' in result.stdout, result.stdout
        if tag == 'mismatch':
            assert "doesn't point to HEAD" in result.stdout, result.stdout
READ_ONLY
then test_pass; else test_fail "validator mutated release state or lost validation behavior"; fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group validate-release-tag-scope "$group_status"

(( group_failures == 0 ))
