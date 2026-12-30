#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: flow-parallel worktree isolation and wave gate contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   flow-parallel-worktree-isolation
#   flow-parallel-wave-gates
#   worktree-bg-isolation

octo_groups=(flow-parallel-worktree-isolation flow-parallel-wave-gates worktree-bg-isolation)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
flow-parallel-worktree-isolation)
# flow-parallel renders one launch.sh per work package and runs them concurrently.
# The template used to reuse the session branch, so `git worktree add <dir>
# <current-branch>` succeeded for the first package and failed for every other
# one — git refuses to check a branch out in two worktrees, and the retry arm
# only covered an already-existing directory, so packages 2..N exited 1 before
# their agent ever started. It also ran under `set -e` with `EXIT_CODE=$?` after
# the agent call, so a non-zero `claude -p` aborted the script before exit-code
# and .done were written and the orchestrator's monitor waited out the whole
# wave timeout. Finally it force-removed the worktree unconditionally, on the
# claim that "changes are in output.md not the worktree", which destroyed the
# diff of every package that actually edited files.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# Hook-provided Git variables must not redirect operations into a real repo.
while IFS= read -r git_var; do unset "$git_var"; done < <(git rev-parse --local-env-vars)
test_suite "flow-parallel worktree isolation"

SKILL_FILES=(
    "$(resolve_claude_skill_path flow-parallel)"
    "$PROJECT_ROOT/skills/flow-parallel/SKILL.md"
    "$PROJECT_ROOT/codex-skills/flow-parallel/SKILL.md"
)

# Helper: return SKILL.md plus sibling references/reference.md if present.
skill_bundle_files() {
    local skill="$1"
    local ref
    ref="$(dirname "$skill")/references/reference.md"
    printf '%s\n' "$skill"
    [[ -f "$ref" ]] && printf '%s\n' "$ref"
}

export CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" CODEX_PLUGIN_ROOT="$PROJECT_ROOT"

# Run the shipped validation block in a fresh shell for each artifact.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/wbs-gate.sh"
    awk '/^# Validate WBS was created$/{grab=1} grab && /^```$/{exit} grab' $(skill_bundle_files "$skill") > "$gate"
    fixture="$TEST_TMP_DIR/wbs"
    mkdir -p "$fixture/.octo/parallel"
    wbs="$fixture/.octo/parallel/wbs.json"
    rm -f "$wbs"

    for state in missing malformed invalid-utf8 NaN Infinity -Infinity null missing-packages object-packages \
        empty-packages non-object-package missing-id malformed-id duplicate-id dependency-string \
        dependency-empty-string dependency-null dependency-number dependency-object dependency-list-number \
        dependency-list-invalid-id dependency-empty-list valid; do
        test_case "${skill#"$PROJECT_ROOT"/} WBS validation with $state input"
        case "$state" in
            missing) expected=1; message='WBS validation: FAILED - file not found' ;;
            malformed)
                printf '{broken\n' > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            invalid-utf8)
                printf '{"task":"\377","work_packages":[]}\n' > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            NaN|Infinity|-Infinity)
                printf '{"estimate":%s,"work_packages":[{"id":"WP-1"}]}\n' "$state" > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            null|missing-packages|object-packages|empty-packages)
                case "$state" in
                    null) printf '%s\n' 'null' ;;
                    missing-packages) printf '%s\n' '{}' ;;
                    object-packages) printf '%s\n' '{"work_packages":{"id":"WP-1"}}' ;;
                    empty-packages) printf '%s\n' '{"work_packages":[]}' ;;
                esac > "$wbs"
                expected=1
                message='WBS validation: FAILED - work_packages must be a nonempty list'
                ;;
            non-object-package|missing-id|malformed-id)
                case "$state" in
                    non-object-package) printf '%s\n' '{"work_packages":["WP-1"]}' ;;
                    missing-id) printf '%s\n' '{"work_packages":[{}]}' ;;
                    malformed-id) printf '%s\n' '{"work_packages":[{"id":"WP-0"}]}' ;;
                esac > "$wbs"
                expected=1
                message='WBS validation: FAILED - each work package needs a WP-N ID'
                ;;
            duplicate-id)
                printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-1"}]}' > "$wbs"
                expected=1
                message='WBS validation: FAILED - duplicate package ID WP-1'
                ;;
            dependency-*)
                case "$state" in
                    dependency-string) dependencies='"WP-1"' ;;
                    dependency-empty-string) dependencies='""' ;;
                    dependency-null) dependencies=null ;;
                    dependency-number) dependencies=1 ;;
                    dependency-object) dependencies='{"WP-1":true}' ;;
                    dependency-list-number) dependencies='[1]' ;;
                    dependency-list-invalid-id) dependencies='["WP-0"]' ;;
                    dependency-empty-list) dependencies='[]' ;;
                esac
                printf '{"work_packages":[{"id":"WP-1"},{"id":"WP-2","dependencies":%s}]}\n' \
                    "$dependencies" > "$wbs"
                if [[ "$state" == dependency-empty-list ]]; then
                    expected=0
                    message='WBS validation: PASSED'
                else
                    expected=1
                    message='WBS validation: FAILED - WP-2 dependencies must be a list of WP-N IDs'
                fi
                ;;
            valid)
                printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-2","dependencies":["WP-1"]}]}' > "$wbs"
                expected=0
                message='WBS validation: PASSED'
                ;;
        esac
        rc=0
        (cd "$fixture" && OCTO_ROOT="$PROJECT_ROOT" bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" || rc=$?
        actual_file="$fixture/stdout"
        empty_file="$fixture/stderr"
        if [[ "$expected" == 1 ]]; then
            actual_file="$fixture/stderr"
            empty_file="$fixture/stdout"
        fi
        if [[ "$rc" == "$expected" && "$(cat "$actual_file")" == "$message" && ! -s "$empty_file" ]]; then
            test_pass
        else
            test_fail "expected rc=$expected and $message, got rc=$rc: $(cat "$fixture/stdout" "$fixture/stderr")"
        fi
    done
done

# Exercise initial WBS publication independently of validation and wave assignment.
run_limited_wbs_recipe() (
    cd "$1" || exit 1
    OCTO_ROOT="$PROJECT_ROOT" bash -c '
        python3() (
            ulimit -f 1
            command python3 "$@"
        )
        source "$1"
    ' wbs-recipe "$2"
)

for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    recipe="$TEST_TMP_DIR/wbs-publish.sh"
    awk '/^# Create parallel coordination directory$/{grab=1} grab && /^```$/{exit} grab' $(skill_bundle_files "$skill") > "$recipe"
    fixture=$(mktemp -d "$TEST_TMP_DIR/wbs-publish.XXXXXX")
    mkdir -p "$fixture/.octo/parallel"
    wbs="$fixture/.octo/parallel/wbs.json"
    printf '%s\n' '{"task":"Previous plan","work_packages":[{"id":"WP-1"}]}' > "$fixture/prior.json"
    cp "$fixture/prior.json" "$wbs"
    chmod 440 "$wbs"
    if [[ ! -w "$wbs" ]]; then
        test_case "${skill#"$PROJECT_ROOT"/} leaves a read-only saved plan unchanged during regeneration"
        if (cd "$fixture" && OCTO_ROOT="$PROJECT_ROOT" bash "$recipe") > "$fixture/stdout" 2> "$fixture/stderr"; then
            test_fail "WBS publication replaced a read-only plan"
        elif cmp -s "$fixture/prior.json" "$wbs" && grep -Fq 'write access to the saved WBS is required' "$fixture/stderr"; then
            test_pass
        else
            test_fail "WBS publication did not preserve the saved plan and explain the permission failure"
        fi
    fi
    chmod 640 "$wbs"
    python3 -I - "$wbs" <<'PY_OLD_WBS'
import json
from pathlib import Path
import sys

Path(sys.argv[1]).write_text(json.dumps({"task": "old" * 8192, "work_packages": [{"id": "WP-1"}]}))
PY_OLD_WBS
    chmod 640 "$wbs"
    test_case "${skill#"$PROJECT_ROOT"/} can replace a saved plan larger than the current file-size limit"
    if run_limited_wbs_recipe "$fixture" "$recipe" > "$fixture/stdout" 2> "$fixture/stderr" &&
        jq -e '.task == "<compound task description>"' "$wbs" >/dev/null &&
        [[ -n "$(find "$wbs" -perm 640 -print)" ]]; then
        test_pass
    else
        test_fail "the publisher could not save the smaller plan: $(cat "$fixture/stderr")"
    fi
    cp "$fixture/prior.json" "$wbs"
    chmod 640 "$wbs"
    python3 -I - "$recipe" <<'PY_LARGE_WBS'
from pathlib import Path
import sys

recipe = Path(sys.argv[1])
recipe.write_text(recipe.read_text().replace("<compound task description>", "a" * 16384))
PY_LARGE_WBS

    test_case "${skill#"$PROJECT_ROOT"/} preserves the saved WBS after an interrupted initial write"
    if run_limited_wbs_recipe "$fixture" "$recipe" > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "WBS publication returned success after a partial write"
    elif ! grep -Fq 'WBS publication: FAILED' "$fixture/stderr"; then
        test_fail "the file-size limit did not reach the WBS publisher"
    elif ! cmp -s "$fixture/prior.json" "$wbs"; then
        test_fail "the failed WBS publication damaged the previous plan"
    elif [[ -n "$(find "$fixture/.octo/parallel" -name '.wbs.*' -print)" ]]; then
        test_fail "the failed WBS publication left an incomplete staged file"
    else
        test_pass
    fi

    for invalid_plan in '{malformed' '{"work_packages":[]}'; do
        test_case "${skill#"$PROJECT_ROOT"/} preserves the saved WBS when a replacement is invalid"
        awk -v plan="$invalid_plan" '
            /<<.WBSEOF./ { print; print plan; heredoc = 1; next }
            /^WBSEOF$/ { print; exit }
            !heredoc { print }
        ' "$recipe" > "$fixture/invalid-recipe.sh"
        if (cd "$fixture" && OCTO_ROOT="$PROJECT_ROOT" bash "$fixture/invalid-recipe.sh") > "$fixture/stdout" 2> "$fixture/stderr"; then
            test_fail "invalid WBS publication returned success"
        elif ! cmp -s "$fixture/prior.json" "$wbs"; then
            test_fail "invalid WBS publication replaced the previous plan"
        elif ! grep -Fq 'WBS validation: FAILED' "$fixture/stderr"; then
            test_fail "invalid WBS publication did not explain the validation failure"
        else
            test_pass
        fi
        cp "$fixture/prior.json" "$wbs"
        chmod 640 "$wbs"
    done

    test_case "${skill#"$PROJECT_ROOT"/} preserves a symlinked plan after an interrupted save"
    mv "$wbs" "$fixture/saved-plan.json"
    ln -s "$fixture/saved-plan.json" "$wbs"
    if run_limited_wbs_recipe "$fixture" "$recipe" \
        > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "WBS publication falsely succeeded after an interrupted save through a symlink"
    elif ! grep -Fq 'WBS publication: FAILED' "$fixture/stderr"; then
        test_fail "the file-size limit did not reach the symlinked WBS publisher"
    elif [[ -L "$wbs" ]] && cmp -s "$fixture/prior.json" "$fixture/saved-plan.json"; then
        test_pass
    else
        test_fail "the interrupted save damaged the symlink or its saved target"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} publishes a complete replacement WBS on retry"
    if (cd "$fixture" && OCTO_ROOT="$PROJECT_ROOT" bash "$recipe") > "$fixture/stdout" 2> "$fixture/stderr" &&
        jq -e '(.task | length) == 16384 and .work_packages[0].id == "WP-1"' "$wbs" >/dev/null &&
        [[ -L "$wbs" && -n "$(find "$fixture/saved-plan.json" -perm 640 -print)" ]]; then
        test_pass
    else
        test_fail "WBS retry did not publish the complete plan with the original permissions"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} publishes a fresh WBS with the runtime used for readiness"
    fresh=$(mktemp -d "$TEST_TMP_DIR/wbs-fresh.XXXXXX")
    wbs_octo_root="$PROJECT_ROOT"
    wbs_claude_root="$PROJECT_ROOT"
    case "${skill#"$PROJECT_ROOT"/}" in
        .claude/skills/*|skills/*) wbs_octo_root="$TEST_TMP_DIR/old-installation" ;;
        portable-skills/*|adapters/factory/skills/*) wbs_claude_root="$TEST_TMP_DIR/old-installation" ;;
    esac
    if (cd "$fresh" && OCTO_ROOT="$wbs_octo_root" CLAUDE_PLUGIN_ROOT="$wbs_claude_root" bash "$recipe") \
        > "$fixture/stdout" 2> "$fixture/stderr" &&
        jq -e '(.task | length) == 16384 and .work_packages[0].id == "WP-1"' "$fresh/.octo/parallel/wbs.json" >/dev/null; then
        test_pass
    else
        test_fail "WBS publication did not create a fresh plan using the ready runtime: $(cat "$fixture/stderr")"
    fi
done

export OCTO_ROOT="$PROJECT_ROOT"

test_case "WBS validation immediately rejects an unwritten pipe"
if python3 -I - "$PROJECT_ROOT/scripts/helpers/publish-parallel-wbs.py" "$TEST_TMP_DIR" <<'PY_WBS_PIPE'
import os
from pathlib import Path
import subprocess
import sys

pipe = Path(sys.argv[2]) / 'wbs-pipe'
os.mkfifo(pipe)
run = subprocess.run([sys.executable, '-I', sys.argv[1], '--check', pipe],
                     capture_output=True, text=True, timeout=5)
assert run.returncode == 1 and 'plan must be a regular file' in run.stderr, run
PY_WBS_PIPE
then
    test_pass
else
    test_fail "checking a non-regular plan must fail without waiting for data"
fi

test_case "WBS publication serializes writers and publishes fresh plans with a single link"
if python3 -I - "$PROJECT_ROOT/scripts/helpers/publish-parallel-wbs.py" "$TEST_TMP_DIR" <<'PY_WBS_PUBLICATION'
from contextlib import redirect_stderr
import ctypes
import errno
import io
import os
from pathlib import Path
import pwd
from runpy import run_path
import shutil
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

publish = run_path(sys.argv[1])['publish_wbs']
fixture_root = sys.argv[2]
sys.argv = sys.argv[:1]


class PublicationTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory(dir=fixture_root)
        self.addCleanup(fixture.cleanup)
        self.root = Path(fixture.name)
        self.plan = self.root / 'wbs.json'

    def test_overlapping_publication(self):
        self.plan.write_text('original')
        original = self.plan.stat()
        replace = os.replace

        def publish_with_competitor(staged, destination):
            if staged.read_text() == 'first update':
                with self.assertRaises(BlockingIOError):
                    publish(self.plan, original, lambda path: path.write_text('second update'))
            replace(staged, destination)

        with patch.object(os, 'replace', publish_with_competitor):
            publish(self.plan, original, lambda path: path.write_text('first update'))
        self.assertEqual(self.plan.read_text(), 'first update')
        with self.assertRaisesRegex(OSError, 'saved WBS changed'):
            publish(self.plan, original, lambda path: path.write_text('stale update'))
        publish(self.plan, self.plan.stat(), lambda path: path.write_text('retried update'))
        self.assertEqual(self.plan.read_text(), 'retried update')

    def test_replacement_preserves_access_acl(self):
        self.plan.write_text('original')
        if sys.platform == 'darwin':
            owner = pwd.getpwuid(os.getuid()).pw_name
            subprocess.run(['chmod', '+a', f'{owner} allow read', self.plan], check=True)

            def read_acl():
                listing = subprocess.check_output(['ls', '-lde', self.plan], text=True)
                return listing.splitlines()[1:]
        elif shutil.which('setfacl') and shutil.which('getfacl'):
            subprocess.run(['setfacl', '-m', f'u:{os.getuid()}:r--', self.plan], check=True)

            def read_acl():
                return subprocess.check_output(['getfacl', '-c', self.plan], text=True)
        else:
            self.skipTest('access ACL fixture needs the host ACL tools')

        original_acl = read_acl()
        self.assertTrue(original_acl)
        publish(self.plan, self.plan.stat(), lambda path: path.write_text('updated plan'))
        self.assertEqual(read_acl(), original_acl)
        self.assertEqual(self.plan.read_text(), 'updated plan')

    @unittest.skipUnless(sys.platform == 'darwin', 'requires Darwin ACL inheritance')
    def test_replacement_discards_inherited_staging_acl(self):
        def read_acl(path):
            listing = subprocess.check_output(['ls', '-lde', path], text=True)
            return listing.splitlines()[1:]

        for explicit_acl in (False, True):
            with self.subTest(explicit_acl=explicit_acl):
                parent = self.root / str(explicit_acl)
                parent.mkdir()
                plan = parent / 'wbs.json'
                plan.write_text('original')
                if explicit_acl:
                    owner = pwd.getpwuid(os.getuid()).pw_name
                    subprocess.run(['chmod', '+a', f'{owner} allow read', plan], check=True)
                original_acl = read_acl(plan)
                subprocess.run(
                    ['chmod', '+a', 'everyone allow read,file_inherit,directory_inherit', parent],
                    check=True,
                )

                def write(staged):
                    staged.write_text('updated plan')
                    self.assertTrue(any('inherited' in entry for entry in read_acl(staged)))

                publish(plan, plan.stat(), write)
                self.assertEqual(read_acl(plan), original_acl)
                self.assertEqual(plan.read_text(), 'updated plan')

    def test_darwin_copy_replaces_and_checks_staging_acl(self):
        inherited = b'inherited staging entry'
        for original_acl in (b'', b'original inherited entry'):
            for can_set_acl in (False, True):
                with self.subTest(original_acl=original_acl, can_set_acl=can_set_acl):
                    plan = self.root / f'{bool(original_acl)}-{can_set_acl}.json'
                    plan.write_text('original')
                    plan.chmod(0o640)
                    original = plan.stat()
                    entries = {original.st_ino: original_acl}
                    buffers = {}
                    empty = b'empty ACL handle'

                    def copyfile(source, destination, state, flags):
                        # Model copyfile retaining inherited entries on the draft.
                        self.assertEqual(flags, 7)
                        shutil.copymode(source, destination)
                        entries[Path(os.fsdecode(destination)).stat().st_ino] = inherited
                        return 0

                    def read_acl(fd):
                        value = entries[os.fstat(fd).st_ino]
                        if not value:
                            ctypes.set_errno(errno.ENOENT)
                            return None
                        return value

                    def empty_acl(count):
                        return empty

                    def set_acl(fd, acl):
                        if can_set_acl:
                            entries[os.fstat(fd).st_ino] = b'' if acl == empty else acl
                        return 0

                    def acl_to_text(acl, length):
                        if acl == empty:
                            acl = b''
                        buffer = ctypes.create_string_buffer(acl)
                        pointer = ctypes.addressof(buffer)
                        buffers[pointer] = buffer
                        length._obj.value = len(acl)
                        return pointer

                    def free_acl(acl):
                        buffers.pop(acl, None)
                        return 0

                    library = SimpleNamespace(copyfile=copyfile, acl_get_fd=read_acl, acl_init=empty_acl,
                                              acl_set_fd=set_acl, acl_to_text=acl_to_text, acl_free=free_acl)
                    preserve_metadata = publish.__globals__['preserve_metadata']

                    def emulate_darwin_metadata(*args):
                        with patch.object(sys, 'platform', 'darwin'), patch.object(
                            ctypes, 'CDLL', return_value=library,
                        ):
                            preserve_metadata(*args)

                    def write(staged):
                        staged.write_text('updated plan')

                    with patch.dict(publish.__globals__, preserve_metadata=emulate_darwin_metadata):
                        if can_set_acl:
                            publish(plan, original, write)
                            self.assertEqual(entries[plan.stat().st_ino], original_acl)
                            self.assertEqual(plan.read_text(), 'updated plan')
                        else:
                            with self.assertRaisesRegex(OSError, 'ACL differs'):
                                publish(plan, original, write)
                            self.assertTrue(os.path.samestat(plan.stat(), original))
                            self.assertEqual(plan.read_text(), 'original')
                    self.assertFalse(buffers)

    def test_darwin_metadata_copy_observes_changed_plan_mode(self):
        self.plan.write_text('original')
        self.plan.chmod(0o640)
        original = self.plan.stat()

        def copyfile(source, destination, state, flags):
            self.plan.chmod(0o600)
            shutil.copymode(source, destination)
            return 0

        preserve_metadata = publish.__globals__['preserve_metadata']

        def emulate_darwin_metadata(*args):
            # Exercise the Darwin metadata path with the host's real lock.
            library = SimpleNamespace(copyfile=copyfile)
            with patch.object(sys, 'platform', 'darwin'), patch.object(ctypes, 'CDLL', return_value=library):
                preserve_metadata(*args)

        with patch.dict(publish.__globals__, preserve_metadata=emulate_darwin_metadata,
                        copy_darwin_acl=lambda *args: None):
            with self.assertRaisesRegex(OSError, 'saved WBS changed during publication'):
                publish(self.plan, original, lambda path: path.write_text('new plan'))
        self.assertEqual(self.plan.read_text(), 'original')
        self.assertEqual(stat.S_IMODE(self.plan.stat().st_mode), 0o600)
        self.assertEqual(list(self.root.glob('.wbs.*')), [])

    def test_first_publication_before_cleanup(self):
        plan = self.plan

        class InspectPublication(tempfile.TemporaryDirectory):
            def __exit__(self, *exc):
                try:
                    if plan.exists():
                        self.link_count = plan.stat().st_nlink
                finally:
                    super().__exit__(*exc)

        staging = InspectPublication(dir=self.root)
        with patch.object(tempfile, 'TemporaryDirectory', return_value=staging):
            publish(plan, None, lambda path: path.write_text('first plan'))
        self.assertEqual(staging.link_count, 1)
        self.assertEqual(plan.read_text(), 'first plan')

    def test_stale_first_publication(self):
        self.plan.write_text('other plan')
        with self.assertRaises(FileExistsError):
            publish(self.plan, None, lambda path: path.write_text('stale plan'))
        self.assertEqual(self.plan.read_text(), 'other plan')

    def test_write_and_search_only_directory(self):
        if os.geteuid() == 0:
            self.skipTest('root bypasses directory permissions')
        self.root.chmod(0o300)
        try:
            publish(self.plan, None, lambda path: path.write_text('first plan'))
            publish(self.plan, self.plan.stat(), lambda path: path.write_text('updated plan'))
            self.assertEqual(self.plan.read_text(), 'updated plan')
        finally:
            self.root.chmod(0o700)

    def test_darwin_requires_plan_read_access_before_staging(self):
        self.plan.write_text('original plan')
        original = self.plan.stat()
        open_path = os.open

        def deny_read(path, flags, *args, **kwargs):
            if Path(path) == self.plan and flags & os.O_ACCMODE != os.O_WRONLY:
                raise PermissionError(errno.EACCES, 'saved plan permits writes only', path)
            return open_path(path, flags, *args, **kwargs)

        with patch.object(sys, 'platform', 'darwin'), \
             patch.object(os, 'open', side_effect=deny_read), \
             self.assertRaisesRegex(OSError, 'read and write access to the saved WBS is required on macOS'):
            publish(self.plan, original, lambda _: self.fail('staging began before access was checked'))

        self.assertEqual(self.plan.read_text(), 'original plan')
        self.assertEqual(list(self.root.iterdir()), [self.plan])

    def test_elevated_save_does_not_transfer_an_existing_lock(self):
        self.plan.write_text('original')
        original = self.plan.stat()
        lock_path = self.root / '.publish-wbs.json.lock'
        lock_path.touch()
        lock_path.chmod(0o640)
        original_lock = lock_path.stat()
        publisher_uid = original.st_uid + 1
        fstat = os.fstat

        def elevated_lock_stat(fd):
            info = fstat(fd)
            if not os.path.samestat(info, original_lock):
                return info
            return SimpleNamespace(st_dev=info.st_dev, st_ino=info.st_ino,
                                   st_uid=publisher_uid, st_mode=info.st_mode,
                                   st_nlink=info.st_nlink, st_size=info.st_size)

        with patch.object(os, 'fstat', side_effect=elevated_lock_stat), \
             patch.object(os, 'geteuid', return_value=publisher_uid), \
             patch.object(os, 'fchown', wraps=os.fchown) as chown:
            publish(self.plan, original, lambda path: path.write_text('updated plan'))

        chown.assert_not_called()
        self.assertEqual(self.plan.read_text(), 'updated plan')
        self.assertTrue(os.path.samestat(original_lock, lock_path.stat()))
        mode = stat.S_IMODE(lock_path.stat().st_mode)
        self.assertEqual(mode, 0o640)

    def test_new_lock_preserves_group_access_in_shared_directory(self):
        self.root.chmod(0o2770)
        lock_path = self.root / '.publish-wbs.json.lock'
        previous_umask = os.umask(0o022)
        try:
            publish(self.plan, None, lambda path: path.write_text('first plan'))
            original_lock = lock_path.stat()
            self.assertEqual(stat.S_IMODE(original_lock.st_mode), 0o660)
            self.assertEqual(original_lock.st_gid, self.root.stat().st_gid)
            publish(self.plan, self.plan.stat(), lambda path: path.write_text('updated plan'))
        finally:
            os.umask(previous_umask)
        self.assertTrue(os.path.samestat(original_lock, lock_path.stat()))
        self.assertEqual(self.plan.read_text(), 'updated plan')

    @unittest.skipUnless(sys.platform == 'linux' and shutil.which('setfacl'), 'requires Linux POSIX ACLs')
    def test_shared_lock_does_not_inherit_named_acl_entries(self):
        self.root.chmod(0o2770)
        # Use a mapped UID even when the runner has a single-UID namespace.
        named_user = os.geteuid()
        subprocess.run(['setfacl', '-m', f'd:u:{named_user}:rw-', self.root], check=True)

        publish(self.plan, None, lambda path: path.write_text('first plan'))

        lock_path = self.root / '.publish-wbs.json.lock'
        original_lock = lock_path.stat()
        self.assertNotIn('system.posix_acl_access', os.listxattr(lock_path))
        self.assertEqual(original_lock.st_gid, self.root.stat().st_gid)
        self.assertEqual(stat.S_IMODE(original_lock.st_mode), 0o660)
        self.assertIn('system.posix_acl_access', os.listxattr(self.plan))

        publish(self.plan, self.plan.stat(), lambda path: path.write_text('updated plan'))
        self.assertTrue(os.path.samestat(original_lock, lock_path.stat()))
        self.assertEqual(self.plan.read_text(), 'updated plan')

    @unittest.skipUnless(sys.platform == 'linux' and shutil.which('setfacl'), 'requires Linux POSIX ACLs')
    def test_shared_lock_uses_owning_group_permissions_instead_of_acl_mask(self):
        named_user = os.geteuid()
        subprocess.run(['setfacl', '-m', f'g::r-x,u:{named_user}:rwx,m::rwx', self.root], check=True)
        self.assertEqual(stat.S_IMODE(self.root.stat().st_mode), 0o770)

        publish(self.plan, None, lambda path: path.write_text('first plan'))

        lock_path = self.root / '.publish-wbs.json.lock'
        self.assertEqual(stat.S_IMODE(lock_path.stat().st_mode), 0o600)

    def test_new_lock_uses_writable_directory_group_without_setgid(self):
        self.root.chmod(0o770)
        directory_group = self.root.stat().st_gid
        fstat = os.fstat
        fchown = os.fchown
        staging_checked = False
        assigned = False

        def staging_group(fd):
            nonlocal staging_checked
            info = fstat(fd)
            if not staging_checked:
                staging_checked = True
                return SimpleNamespace(st_gid=directory_group + 1)
            return info

        def assign_directory_group(fd, uid, gid):
            nonlocal assigned
            fchown(fd, uid, gid)
            assigned = gid == directory_group

        with patch.object(os, 'fstat', side_effect=staging_group), \
             patch.object(os, 'getgroups', return_value=[directory_group]), \
             patch.object(os, 'fchown', side_effect=assign_directory_group):
            publish(self.plan, None, lambda path: path.write_text('first plan'))

        lock = self.root / '.publish-wbs.json.lock'
        original_lock = lock.stat()
        self.assertTrue(assigned)
        self.assertEqual(original_lock.st_gid, directory_group)
        self.assertEqual(stat.S_IMODE(original_lock.st_mode), 0o660)
        publish(self.plan, self.plan.stat(), lambda path: path.write_text('updated plan'))
        self.assertTrue(os.path.samestat(original_lock, lock.stat()))
        self.assertEqual(self.plan.read_text(), 'updated plan')

    def test_elevated_new_lock_uses_the_saved_plan_group_before_setting_mode(self):
        # Model a temporary file created with a different publisher group.
        # The real chown uses the current test user's UID and GID.
        self.root.chmod(0o770)
        self.plan.write_text('original plan')
        original = self.plan.stat()
        fstat = os.fstat
        fchown = os.fchown
        handoff_done = False
        group_applied = False

        def publisher_group_before_handoff(fd):
            info = fstat(fd)
            if not handoff_done and info.st_size == 0 and stat.S_ISREG(info.st_mode):
                return SimpleNamespace(st_gid=original.st_gid + 1)
            return info

        def apply_group(fd, uid, gid):
            nonlocal handoff_done, group_applied
            fchown(fd, uid, gid)
            handoff_done = True
            group_applied = gid == original.st_gid

        with patch.object(os, 'geteuid', return_value=original.st_uid + 1), \
             patch.object(os, 'fstat', side_effect=publisher_group_before_handoff), \
             patch.object(os, 'fchown', side_effect=apply_group):
            publish(self.plan, original, lambda path: path.write_text('updated plan'))

        lock = (self.root / '.publish-wbs.json.lock').stat()
        self.assertTrue(group_applied)
        self.assertEqual(lock.st_gid, original.st_gid)
        self.assertEqual(stat.S_IMODE(lock.st_mode), 0o660)
        self.assertEqual(self.plan.read_text(), 'updated plan')

    def test_existing_sibling_keeps_its_permissions(self):
        self.root.chmod(0o2770)
        lock_path = self.root / '.publish-wbs.json.lock'
        lock_path.write_text('keep private')
        lock_path.chmod(0o600)
        original_lock = lock_path.stat()

        with self.assertRaisesRegex(OSError, 'empty regular file'):
            publish(self.plan, None, lambda path: path.write_text('first plan'))

        current_lock = lock_path.stat()
        self.assertTrue(os.path.samestat(original_lock, current_lock))
        self.assertEqual(stat.S_IMODE(current_lock.st_mode), 0o600)
        self.assertEqual(lock_path.read_text(), 'keep private')
        self.assertFalse(self.plan.exists())

    def test_lock_owner_can_retry_interrupted_shared_initialization(self):
        self.root.chmod(0o2770)
        lock_path = self.root / '.publish-wbs.json.lock'
        with patch.object(os, 'fchmod', side_effect=OSError('interrupted initialization')):
            with self.assertRaisesRegex(OSError, 'interrupted initialization'):
                publish(self.plan, None, lambda path: path.write_text('unused plan'))
        self.assertFalse(lock_path.exists())
        self.assertFalse(self.plan.exists())

        publish(self.plan, None, lambda path: path.write_text('retried plan'))

        retried_lock = lock_path.stat()
        self.assertEqual(stat.S_IMODE(retried_lock.st_mode), 0o660)
        self.assertEqual(self.plan.read_text(), 'retried plan')

    def test_competing_lock_install_keeps_the_first_inode(self):
        lock_path = self.root / '.publish-wbs.json.lock'
        installed = None
        load_helper = publish.__globals__['run_path']

        def load_with_competitor(helper_path):
            install = load_helper(helper_path)['publish']

            def competing_install(candidate, destination):
                nonlocal installed
                lock_path.touch(mode=0o600, exist_ok=False)
                installed = lock_path.stat()
                install(candidate, destination)

            return {'publish': competing_install}

        with patch.dict(publish.__globals__, run_path=load_with_competitor):
            publish(self.plan, None, lambda path: path.write_text('first plan'))

        self.assertTrue(os.path.samestat(installed, lock_path.stat()))
        self.assertEqual(self.plan.read_text(), 'first plan')

    def test_unsupported_exclusive_rename_preserves_saved_plan(self):
        self.plan.write_text('original plan')
        lock_path = self.root / '.publish-wbs.json.lock'

        def unsupported(*args):
            raise OSError(errno.ENOTSUP, 'unsupported rename')

        with patch.dict(publish.__globals__, run_path=lambda _: {'publish': unsupported}):
            with self.assertRaisesRegex(OSError, 'filesystem does not support exclusive lock installation') as failure:
                publish(self.plan, self.plan.stat(), lambda path: path.write_text('unused plan'))

        self.assertEqual(failure.exception.filename, lock_path)
        self.assertEqual(self.plan.read_text(), 'original plan')
        self.assertFalse(lock_path.exists())

    def test_failed_elevated_save_prepares_lock_for_plan_owner(self):
        self.plan.write_text('original plan')
        original = self.plan.stat()
        lock_path = self.root / '.publish-wbs.json.lock'
        publisher_uid = original.st_uid + 1

        def fail_metadata(*args):
            raise OSError('injected metadata failure')

        with patch.object(os, 'geteuid', return_value=publisher_uid), \
             patch.object(os, 'fchown', wraps=os.fchown) as chown, \
             patch.dict(publish.__globals__, preserve_metadata=fail_metadata):
            with self.assertRaisesRegex(OSError, 'injected metadata failure'):
                publish(self.plan, original, lambda path: path.write_text('unused plan'))
        self.assertEqual(chown.call_count, 1)
        self.assertEqual(chown.call_args.args[1:], (original.st_uid, original.st_gid))
        self.assertEqual(self.plan.read_text(), 'original plan')
        self.assertTrue(stat.S_IMODE(lock_path.stat().st_mode) & stat.S_IWUSR)

    def test_interrupted_ownership_handoff_leaves_no_public_lock(self):
        self.plan.write_text('original plan')
        original = self.plan.stat()
        lock_path = self.root / '.publish-wbs.json.lock'
        with patch.object(os, 'geteuid', return_value=original.st_uid + 1), \
             patch.object(os, 'fchown', side_effect=OSError('interrupted ownership handoff')):
            with self.assertRaisesRegex(OSError, 'interrupted ownership handoff'):
                publish(self.plan, original, lambda path: path.write_text('unused plan'))

        self.assertFalse(lock_path.exists())
        self.assertEqual(self.plan.read_text(), 'original plan')
        publish(self.plan, original, lambda path: path.write_text('retried by the plan owner'))
        self.assertEqual(self.plan.read_text(), 'retried by the plan owner')

    def test_close_failure_reports_committed_plan(self):
        close = os.close
        replace = os.replace
        warning = io.StringIO()

        def replace_then_fail_close(staged, destination):
            replace(staged, destination)
            close_patch.start()

        def fail_close_once(descriptor):
            close_patch.stop()
            close(descriptor)
            raise OSError('injected close error')

        close_patch = patch.object(os, 'close', fail_close_once)
        self.addCleanup(close_patch.stop)
        with patch.object(os, 'replace', replace_then_fail_close), redirect_stderr(warning):
            publish(self.plan, None, lambda path: path.write_text('saved plan'))
        self.assertEqual(self.plan.read_text(), 'saved plan')
        self.assertIn('injected close error', warning.getvalue())


unittest.main()
PY_WBS_PUBLICATION
then
    test_pass
else
    test_fail "WBS publisher did not preserve its publication guarantees"
fi

# Run the shipped wave assignment with a serializer that writes part of the
# plan before the output fails, independently of platform file-limit signals.
for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    gate="$TEST_TMP_DIR/wbs-waves.sh"
    awk '/^python3 .*DEPEOF/{grab=1} grab{print} grab && /^DEPEOF$/{exit}' $(skill_bundle_files "$skill") > "$gate"
    fixture=$(mktemp -d "$TEST_TMP_DIR/wbs-waves.XXXXXX")
    mkdir -p "$fixture/.octo/parallel"
    wbs="$fixture/.octo/parallel/wbs.json"
    jq -n '{
        task: "Keep the existing task description",
        work_packages: [{id: "WP-1"}, {id: "WP-2", dependencies: ["WP-1"]}]
    }' > "$fixture/original.json"
    cp "$fixture/original.json" "$wbs"
    chmod 440 "$wbs"
    if [[ ! -w "$wbs" ]]; then
        test_case "${skill#"$PROJECT_ROOT"/} leaves a read-only saved plan unchanged during wave assignment"
        if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr"; then
            test_fail "wave assignment replaced a read-only plan"
        elif cmp -s "$fixture/original.json" "$wbs" && grep -Fq 'write access to the saved WBS is required' "$fixture/stderr"; then
            test_pass
        else
            test_fail "wave assignment did not preserve the saved plan and explain the permission failure"
        fi
    fi
    chmod 640 "$wbs"
    cp "$fixture/original.json" "$wbs"

    test_case "${skill#"$PROJECT_ROOT"/} preserves the WBS when wave assignment cannot write"
    if (
        cd "$fixture" || exit 1
        python3() {
            {
                cat <<'PY_PARTIAL_WRITE'
import errno
import json

def partial_write(document, output, **options):
    output.write("{")
    raise OSError(errno.ENOSPC, "injected partial write")

json.dump = partial_write
PY_PARTIAL_WRITE
                cat
            } | command python3 "$@"
        }
        # shellcheck source=/dev/null
        source "$gate"
    ) > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "wave assignment returned success after a failed write"
    elif ! cmp -s "$fixture/original.json" "$wbs"; then
        test_fail "wave assignment damaged the previous WBS"
    elif ! grep -Eq 'could not save wave assignments: .*injected partial write' "$fixture/stderr"; then
        test_fail "wave assignment did not report the write failure: $(cat "$fixture/stderr")"
    elif [[ -n "$(find "$fixture/.octo/parallel" -name '.wbs.*' -print)" ]]; then
        test_fail "wave assignment left an incomplete staged file"
    else
        test_pass
    fi

    test_case "${skill#"$PROJECT_ROOT"/} publishes dependency waves on retry"
    if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" &&
        jq -e '[.work_packages[].wave] == [1, 2] and .task == "Keep the existing task description"' "$wbs" >/dev/null &&
        [[ -n "$(find "$wbs" -perm 640 -print)" ]]; then
        test_pass
    else
        test_fail "wave assignment did not publish both dependency waves"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} rejects a non-regular plan before wave assignment"
    rm -- "$wbs"
    mkfifo "$fixture/plan-pipe"
    ln -s "$fixture/plan-pipe" "$wbs"
    if python3 -I - "$fixture" "$gate" <<'PY_WBS_WAVE_PIPE'
from pathlib import Path
import subprocess
import sys

fixture, gate = map(Path, sys.argv[1:])
result = subprocess.run(["bash", gate], cwd=fixture,
                        capture_output=True, text=True, timeout=5)
assert result.returncode == 1 and "plan must be a regular file" in result.stderr, result
assert (fixture / ".octo/parallel/wbs.json").is_symlink()
assert (fixture / "plan-pipe").is_fifo()
PY_WBS_WAVE_PIPE
    then
        test_pass
    else
        test_fail "wave assignment did not reject a non-regular plan promptly"
    fi
    rm -- "$wbs" "$fixture/plan-pipe"

    test_case "${skill#"$PROJECT_ROOT"/} preserves both names of a linked WBS"
    cp "$fixture/original.json" "$wbs"
    alias_path="$fixture/linked-wbs.json"
    ln "$wbs" "$alias_path"
    if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "wave assignment accepted a shared WBS inode"
    elif [[ "$wbs" -ef "$alias_path" ]] &&
        cmp -s "$fixture/original.json" "$wbs" &&
        grep -Fq 'saved WBS must have a single hard link' "$fixture/stderr"; then
        test_pass
    else
        test_fail "wave assignment did not preserve the linked WBS and explain the refusal"
    fi
    rm -f -- "$alias_path"

    jq '.task = "A newer task description"' "$fixture/original.json" > "$fixture/newer.json"
    for change in mode contents replacement; do
        cp "$fixture/original.json" "$wbs"
        chmod 640 "$wbs"
        cp "$fixture/newer.json" "$fixture/replacement.json"
        expected_plan="$fixture/newer.json"
        expected_mode=640
        if [[ "$change" == mode ]]; then
            expected_plan="$fixture/original.json"
            expected_mode=600
        elif [[ "$change" == replacement ]]; then
            chmod 640 "$fixture/replacement.json"
        fi
        test_case "${skill#"$PROJECT_ROOT"/} keeps a concurrent WBS change ($change)"
        if (
            cd "$fixture" || exit 1
            export WBS_TEST_CHANGE="$change"
            python3() {
                {
                    cat <<'PY_CHANGE_PLAN'
import json
import os
from pathlib import Path

dump = json.dump
def change_plan(document, output, **options):
    dump(document, output, **options)
    plan = Path('.octo/parallel/wbs.json')
    change = os.environ['WBS_TEST_CHANGE']
    if change == 'mode':
        plan.chmod(0o600)
    elif change == 'contents':
        plan.write_bytes(Path('newer.json').read_bytes())
    else:
        Path('replacement.json').replace(plan)

json.dump = change_plan
PY_CHANGE_PLAN
                    cat
                } | command python3 "$@"
            }
            # shellcheck source=/dev/null
            source "$gate"
        ) > "$fixture/stdout" 2> "$fixture/stderr"; then
            test_fail "wave assignment returned success after a concurrent $change change"
        elif grep -Fq 'saved WBS changed during publication' "$fixture/stderr" &&
            cmp -s "$expected_plan" "$wbs" &&
            [[ -n "$(find "$wbs" -perm "$expected_mode" -print)" ]] &&
            [[ -z "$(find "$fixture/.octo/parallel" -name '.wbs.*' -print)" ]]; then
            test_pass
        else
            test_fail "wave assignment did not retain the newer WBS and clean up staging"
        fi
    done

    metadata_failures=(denied-darwin-metadata cleanup)
    if [[ "$(uname -s)" != Darwin ]]; then
        metadata_failures+=(no-xattrs denied-xattrs)
    fi
    for failure in "${metadata_failures[@]}"; do
        cp "$fixture/original.json" "$wbs"
        test_case "${skill#"$PROJECT_ROOT"/} reports the WBS save accurately ($failure)"
        if (
            cd "$fixture" || exit 1
            export WBS_TEST_FAILURE="$failure"
            python3() {
                {
                    cat <<'PY_SAVE_FAILURE'
import ctypes
import errno
import os
from pathlib import Path
import runpy
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

failure = os.environ['WBS_TEST_FAILURE']
if failure == 'cleanup':
    cleanup = tempfile.TemporaryDirectory.cleanup
    def fail_cleanup(directory):
        cleanup(directory)
        raise OSError('injected cleanup failure')
    tempfile.TemporaryDirectory.cleanup = fail_cleanup
elif failure == 'denied-darwin-metadata':
    def fail_copyfile(source, destination, state, flags):
        assert Path(os.fsdecode(destination)).is_file()
        assert flags == 7
        print('injected Darwin metadata copy failure', file=sys.stderr)
        ctypes.set_errno(errno.EACCES)
        return -1

    load_script = runpy.run_path

    def load_with_darwin_metadata(*args, **kwargs):
        script = load_script(*args, **kwargs)
        if 'publish_wbs' in script:
            publisher = script['publish_wbs'].__globals__
            preserve_metadata = publisher['preserve_metadata']

            def preserve_darwin_metadata(*args):
                library = SimpleNamespace(copyfile=fail_copyfile)
                # Leave locking on the real host and exercise Darwin's metadata branch.
                with patch.object(sys, 'platform', 'darwin'), patch.object(ctypes, 'CDLL', return_value=library):
                    preserve_metadata(*args)

            publisher['preserve_metadata'] = preserve_darwin_metadata
        return script

    runpy.run_path = load_with_darwin_metadata
else:
    def list_attributes(path):
        code = errno.ENOTSUP if failure == 'no-xattrs' else errno.EACCES
        raise OSError(code, 'injected xattr listing failure')
    os.listxattr = list_attributes
PY_SAVE_FAILURE
                    cat
                } | command python3 "$@"
            }
            # shellcheck source=/dev/null
            source "$gate"
        ) > "$fixture/stdout" 2> "$fixture/stderr"; then
            if [[ "$failure" != denied-* ]] &&
                jq -e '[.work_packages[].wave] == [1, 2]' "$wbs" >/dev/null &&
                { [[ "$failure" != cleanup ]] || grep -Fq 'saved WBS but could not clean up' "$fixture/stderr"; }; then
                test_pass
            else
                test_fail "wave assignment reported success without the expected saved plan and diagnostics"
            fi
        elif [[ "$failure" == denied-xattrs ]] && cmp -s "$fixture/original.json" "$wbs" &&
            grep -Eq 'could not save wave assignments: .*injected xattr listing failure' "$fixture/stderr"; then
            test_pass
        elif [[ "$failure" == denied-darwin-metadata ]] && cmp -s "$fixture/original.json" "$wbs" &&
            grep -Fq 'injected Darwin metadata copy failure' "$fixture/stderr" &&
            grep -Fq 'could not save wave assignments:' "$fixture/stderr"; then
            test_pass
        else
            test_fail "unexpected wave assignment failure: $(cat "$fixture/stderr")"
        fi
    done

    if command -v setfacl >/dev/null && command -v getfacl >/dev/null &&
        setfacl -m d:u:65534:r-- "$(dirname "$wbs")" 2>/dev/null; then
        test_case "${skill#"$PROJECT_ROOT"/} retains the existing WBS access ACL"
        getfacl -cp "$wbs" > "$fixture/acl.before"
        if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" &&
            getfacl -cp "$wbs" > "$fixture/acl.after" &&
            cmp -s "$fixture/acl.before" "$fixture/acl.after"; then
            test_pass
        else
            test_fail "wave assignment changed the WBS access ACL"
        fi
    fi
done

# Step 5 must fail in a plain shell before the workflow launches workers.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/instructions-gate.sh"
    awk '/^# Read the declared IDs so gaps in numbering do not change which workers are checked\.$/{grab=1} grab && /^```$/{exit} grab' $(skill_bundle_files "$skill") > "$gate"
    for state in missing-wbs malformed-wbs empty-packages missing-instructions missing-launch complete sparse-complete sparse-missing-launch; do
        test_case "${skill#"$PROJECT_ROOT"/} instruction validation with $state"
        fixture="$TEST_TMP_DIR/instructions-$state"
        parallel="$fixture/.octo/parallel"
        mkdir -p "$parallel/WP-1" "$parallel/WP-2"
        printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-2"}]}' > "$parallel/wbs.json"
        touch "$parallel/WP-1/instructions.md" "$parallel/WP-1/launch.sh"
        touch "$parallel/WP-2/instructions.md" "$parallel/WP-2/launch.sh"
        expected=1
        case "$state" in
            missing-wbs) rm "$parallel/wbs.json" ;;
            malformed-wbs) printf '{broken\n' > "$parallel/wbs.json" ;;
            empty-packages) printf '%s\n' '{"work_packages":[]}' > "$parallel/wbs.json" ;;
            missing-instructions) rm "$parallel/WP-2/instructions.md" ;;
            missing-launch) rm "$parallel/WP-2/launch.sh" ;;
            complete) expected=0 ;;
            sparse-complete|sparse-missing-launch)
                printf '%s\n' '{"work_packages":[{"id":"WP-4"},{"id":"WP-1"}]}' > "$parallel/wbs.json"
                mkdir -p "$parallel/WP-4"
                touch "$parallel/WP-4/instructions.md"
                if [[ "$state" == sparse-complete ]]; then
                    touch "$parallel/WP-4/launch.sh"
                    rm "$parallel/WP-2/launch.sh"
                    expected=0
                fi
                ;;
        esac
        rc=0
        output="$(cd "$fixture" && bash "$gate" 2>&1)" || rc=$?
        if [[ "$rc" == "$expected" ]] &&
           { [[ "$expected" == 0 && "$output" == *"PASSED (2 work packages)"* ]] ||
             [[ "$expected" == 1 && "$output" == *"FAILED"* && "$output" != *"PASSED"* ]]; }; then
            test_pass
        else
            test_fail "expected rc=$expected and corresponding validation result, got rc=$rc: $output"
        fi
    done
done

# The launch template lives in a fenced heredoc inside the skill. Render it the
# way the orchestrator does rather than re-stating it here, so the test tracks
# the shipped text.
extract_launch_template() {
    # Read the authored heredoc so the test exercises the shipped launcher.
    awk '/^cat > "\.octo\/parallel\/WP-N\/launch\.sh" << .LAUNCHEOF.$/ {grab=1; next}
         grab && /^LAUNCHEOF$/ {exit}
         grab {print}' $(skill_bundle_files "$1")
}

render_launch() {
    # Substitute the package's explicit project, branch, and base ref.
    local skill="$1" root="$2" wp_id="$3" branch="$4" base="$5" out="$6"
    base="$(git -C "$root" rev-parse --verify "$base^{commit}")" || return 1
    extract_launch_template "$skill" \
        | sed -e "s|<absolute-project-root-path>|$root|g" \
              -e "s|WP_ID=\"WP-N\"|WP_ID=\"$wp_id\"|" \
              -e "s|<wp-branch-name>|$branch|g" \
              -e "s|<base-ref>|$base|g" > "$out"
    chmod +x "$out"
}

test_case "the launch template is extractable from each skill copy"
missing=""
for f in "${SKILL_FILES[@]}"; do
    [[ -s "$f" ]] || { missing="$missing ${f#"$PROJECT_ROOT"/}"; continue; }
    [[ -n "$(extract_launch_template "$f")" ]] || missing="$missing ${f#"$PROJECT_ROOT"/}"
done
if [[ -z "$missing" ]]; then test_pass; else test_fail "no launch template in:$missing"; fi

test_case "no copy pins work packages to the session branch"
bad=""
for f in "${SKILL_FILES[@]}"; do
    tpl="$(extract_launch_template "$f")"
    grep -q 'CURRENT_BRANCH' <<< "$tpl" && bad="$bad ${f#"$PROJECT_ROOT"/}(CURRENT_BRANCH)"
    grep -q 'WP_BRANCH' <<< "$tpl" || bad="$bad ${f#"$PROJECT_ROOT"/}(no WP_BRANCH)"
done
if [[ -z "$bad" ]]; then test_pass; else test_fail "session-branch reuse:$bad"; fi

test_case "no copy aborts before recording exit-code and .done"
bad=""
for f in "${SKILL_FILES[@]}"; do
    tpl="$(extract_launch_template "$f")"
    grep -qE '^set -e' <<< "$tpl" && bad="$bad ${f#"$PROJECT_ROOT"/}(set -e)"
done
if [[ -z "$bad" ]]; then test_pass; else test_fail "agent failure can skip the markers:$bad"; fi

# --- behavioural cases, against a throwaway repo and a stub agent -------------

FIXTURE="$TEST_TMP_DIR/repo"
STUB_BIN="$TEST_TMP_DIR/bin"
PLUGIN_DIR="$TEST_TMP_DIR/installed octopus"
PLUGIN_FIXTURE="$TEST_TMP_DIR/octopus link"
mkdir -p "$FIXTURE" "$STUB_BIN" "$PLUGIN_DIR/.claude-plugin"
cp "$PROJECT_ROOT/.claude-plugin/plugin.json" "$PLUGIN_DIR/.claude-plugin/plugin.json"
ln -s "$PLUGIN_DIR" "$PLUGIN_FIXTURE"
PLUGIN_PHYSICAL="$(cd "$PLUGIN_DIR" && pwd -P)"
unset CLAUDE_PLUGIN_ROOT
export CODEX_PLUGIN_ROOT="$PLUGIN_FIXTURE"

git -C "$FIXTURE" init --quiet -b main
git -C "$FIXTURE" config user.email octo@example.com
git -C "$FIXTURE" config user.name "Octo Test"
printf 'seed\n' > "$FIXTURE/seed.txt"
git -C "$FIXTURE" add seed.txt
git -C "$FIXTURE" commit --quiet -m "seed"
# The session branch is checked out, exactly as it is when the skill runs.
git -C "$FIXTURE" checkout --quiet -b session/in-progress

make_stub() {
    # Replace the billed agent with deterministic fixture behavior.
    cat > "$STUB_BIN/claude" <<SH
#!/usr/bin/env bash
cat > /dev/null
$1
SH
    chmod +x "$STUB_BIN/claude"
}

run_package() {
    # Render and run a package without a live provider or user registry.
    local wp_id="$1" branch="$2" dir="$TEST_TMP_DIR/$1" root="${3:-$FIXTURE}" base="${4:-main}"
    local skill="${5:-${SKILL_FILES[0]}}"
    mkdir -p "$dir"
    printf 'do the thing\n' > "$dir/instructions.md"
    render_launch "$skill" "$root" "$wp_id" "$branch" "$base" "$dir/launch.sh"
    ( PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" bash "$dir/launch.sh" ) >/dev/null 2>&1 || true
}

test_case "Claude and Codex launchers load the selected Octopus plugin explicitly"
make_stub 'printf "%s\n" "$@"'
for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    wp="WP-PLUGIN-$index"
    case "$skill" in
        */.claude/skills/*)
            CLAUDE_PLUGIN_ROOT="$PLUGIN_FIXTURE" CODEX_PLUGIN_ROOT="$TEST_TMP_DIR/missing" \
                run_package "$wp" "octo/$wp" "$FIXTURE" main "$skill"
            ;;
        *)
            run_package "$wp" "octo/$wp" "$FIXTURE" main "$skill"
            ;;
    esac
    if [[ "$(cat "$TEST_TMP_DIR/$wp/output.md" 2>/dev/null)" == "-p"$'\n'"--plugin-dir"$'\n'"$PLUGIN_PHYSICAL" ]]; then
        test_pass
    else
        test_fail "launch did not pass the selected plugin root as one argument: $skill"
    fi
done

test_case "a missing or unrelated plugin fails before worker launch"
WRONG_PLUGIN="$TEST_TMP_DIR/unrelated"
mkdir -p "$WRONG_PLUGIN/.claude-plugin"
printf '{"name":"unrelated"}\n' > "$WRONG_PLUGIN/.claude-plugin/plugin.json"
make_stub 'echo AGENT_RAN'
for plugin_root in "$TEST_TMP_DIR/missing" "$WRONG_PLUGIN"; do
    wp="WP-BAD-PLUGIN-${plugin_root##*/}"
    CODEX_PLUGIN_ROOT="$plugin_root" run_package "$wp" "octo/$wp"
    dir="$TEST_TMP_DIR/$wp"
    if [[ "$(cat "$dir/exit-code" 2>/dev/null)" == 1 && -e "$dir/.done" && ! -e "$dir/output.md" ]] &&
       ! git -C "$FIXTURE" show-ref --verify --quiet "refs/heads/octo/$wp"; then
        test_pass
    else
        test_fail "invalid plugin allowed a worker or branch to start: $plugin_root"
    fi
done

test_case "workers refuse a mutable base before starting an agent"
make_stub 'echo AGENT_RAN'
for skill in "${SKILL_FILES[@]}"; do
    dir="$TEST_TMP_DIR/mutable-base"
    mkdir -p "$dir"
    printf 'inert instructions\n' > "$dir/instructions.md"
    render_launch "$skill" "$FIXTURE" WP-MUTABLE octo/wp-mutable main "$dir/launch.sh"
    frozen="$(git -C "$FIXTURE" rev-parse main)"
    sed "s/$frozen/main/g" "$dir/launch.sh" > "$dir/mutable.sh"
    code=0
    ( HOME="$TEST_TMP_DIR/home" PATH="$STUB_BIN:$PATH" bash "$dir/mutable.sh" ) > "$dir/result" 2>&1 || code=$?
    if [[ "$code" == 1 && "$(cat "$dir/exit-code" 2>/dev/null)" == 1 && -e "$dir/.done" ]] &&
       ! grep -q AGENT_RAN "$dir/result" && ! git -C "$FIXTURE" show-ref --verify --quiet refs/heads/octo/wp-mutable; then
        test_pass
    else
        test_fail "mutable base ran an agent or created a worker branch: $skill"
    fi
done

test_case "one frozen base survives ref advancement between worker launches"
for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    freeze="$(awk '/^# Freeze the selected base once/ {grab=1} grab && /^```$/ {exit} grab {print}' $(skill_bundle_files "$skill"))"
    frozen="$(cd "$FIXTURE" && BASE_REF=main bash -eu -c "$freeze")"
    frozen="${frozen#BASE_COMMIT=}"
    if [[ "$frozen" != "$(git -C "$FIXTURE" rev-parse main)" ]]; then
        test_fail "setup did not resolve the selected ref: $skill"
        continue
    fi
    make_stub 'git rev-parse HEAD'
    run_package "WP-FROZEN-$index-A" "octo/frozen-$index-a" "$FIXTURE" "$frozen" "$skill"
    git -C "$FIXTURE" commit --quiet --allow-empty -m "advance selected base"
    git -C "$FIXTURE" update-ref refs/heads/main HEAD
    run_package "WP-FROZEN-$index-B" "octo/frozen-$index-b" "$FIXTURE" "$frozen" "$skill"
    if [[ "$(cat "$TEST_TMP_DIR/WP-FROZEN-$index-A/output.md")" == "$frozen" &&
          "$(cat "$TEST_TMP_DIR/WP-FROZEN-$index-B/output.md")" == "$frozen" ]]; then
        test_pass
    else
        test_fail "workers started from different commits: $skill"
    fi
    git -C "$FIXTURE" update-ref refs/heads/main "$frozen"
done

test_case "a retry refuses a worktree that predates its frozen base"
stale_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-STALEBASE"
git -C "$FIXTURE" worktree add --quiet -b octo/stale-base "$stale_dir" main
make_stub 'echo AGENT_RAN'
run_package WP-STALEBASE octo/stale-base "$FIXTURE" session/in-progress
if [[ "$(cat "$TEST_TMP_DIR/WP-STALEBASE/exit-code")" == 1 &&
      -e "$TEST_TMP_DIR/WP-STALEBASE/.done" && ! -e "$TEST_TMP_DIR/WP-STALEBASE/output.md" ]] &&
   [[ "$(git -C "$stale_dir" rev-parse HEAD)" == "$(git -C "$FIXTURE" rev-parse main)" ]]; then
    test_pass
else
    test_fail "an incompatible retry ran an agent or changed the retained worktree"
fi

test_case "two packages each get their own worktree and branch"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "wp work"; echo done'
run_package WP-1 octo/wp-1
run_package WP-2 octo/wp-2
both_done=1
for wp in WP-1 WP-2; do
    [[ -f "$TEST_TMP_DIR/$wp/.done" ]] || both_done=0
    [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code" 2>/dev/null)" == "0" ]] || both_done=0
done
branches="$(git -C "$FIXTURE" branch --list 'octo/wp-*' --format '%(refname:short)' | sort | tr '\n' ' ')"
if [[ "$both_done" -eq 1 && "$branches" == "octo/wp-1 octo/wp-2 " ]]; then
    test_pass
else
    test_fail "done=$both_done branches='$branches' (second package used to fail on the shared branch)"
fi

test_case "a committed package lands its commit and its worktree is reclaimed"
run_package WP-CLEAN octo/wp-clean
commits="$(git -C "$FIXTURE" rev-list --count main..octo/wp-clean 2>/dev/null || echo 0)"
registered="$(git -C "$FIXTURE" worktree list --porcelain)"
if [[ "$commits" == "1" && ! -d "$FIXTURE/../.octo-worktree-repo-WP-CLEAN" ]] &&
    ! grep -q '^branch refs/heads/octo/wp-clean$' <<< "$registered"; then
    test_pass
else
    test_fail "commits=$commits; committed package worktree or registration was not reclaimed"
fi

test_case "a retry retains an existing descendant branch instead of resetting it"
descendant="$(git -C "$FIXTURE" rev-parse octo/wp-clean)"
make_stub 'git rev-parse HEAD'
run_package WP-CLEAN octo/wp-clean
if [[ "$(cat "$TEST_TMP_DIR/WP-CLEAN/output.md")" == "$descendant" &&
      "$(git -C "$FIXTURE" rev-parse octo/wp-clean)" == "$descendant" &&
      "$(cat "$TEST_TMP_DIR/WP-CLEAN/exit-code")" == 0 ]]; then
    test_pass
else
    test_fail "retry discarded or rejected existing work after the shared base"
fi

test_case "uncommitted work is kept, not force-removed"
make_stub 'printf "unsaved\n" > stranded.txt; echo done'
run_package WP-3 octo/wp-3
kept_dir="$FIXTURE/../.octo-worktree-repo-WP-3"
if [[ -f "$kept_dir/stranded.txt" ]]; then
    test_pass
else
    test_fail "the worktree was discarded with uncommitted work in it"
fi
git -C "$FIXTURE" worktree remove "$kept_dir" --force 2>/dev/null || true

for index in "${!SKILL_FILES[@]}"; do
    for ignored_path in worker-notes.txt 'worker output/result.txt'; do
        test_case "cleanup retains ignored $ignored_path in host $index"
        wp="WP-IGNORED-$index-${ignored_path##*/}"
        make_stub 'printf "worker-notes.txt\nworker output/\n" > .gitignore
git add .gitignore && git commit --quiet -m "worker commit" || exit 1
mkdir -p "worker output"
printf "fixture bytes\n" > "'"$ignored_path"'"'
        run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        commits="$(git -C "$FIXTURE" rev-list --count "main..octo/$wp")"
        code="$(cat "$TEST_TMP_DIR/$wp/exit-code")"
        if [[ "$commits" == 1 && "$code" == 0 && -f "$TEST_TMP_DIR/$wp/.done" &&
              -f "$retained/$ignored_path" &&
              "$(cat "$retained/$ignored_path")" == 'fixture bytes' ]] &&
           git -C "$retained" check-ignore -q -- "$ignored_path" &&
           grep -Fq 'ignored files present' "$TEST_TMP_DIR/$wp/agent.log"; then
            test_pass
        else
            test_fail "commits=$commits, exit-code=$code; ignored file or retention evidence missing"
        fi
    done
done

test_case "a failing agent still records exit-code and .done"
make_stub 'exit 42'
run_package WP-4 octo/wp-4
code="$(cat "$TEST_TMP_DIR/WP-4/exit-code" 2>/dev/null || echo missing)"
if [[ -f "$TEST_TMP_DIR/WP-4/.done" && "$code" == "42" ]]; then
    test_pass
else
    test_fail "exit-code=$code done=$([[ -f "$TEST_TMP_DIR/WP-4/.done" ]] && echo yes || echo no)"
fi
git -C "$FIXTURE" worktree remove "$FIXTURE/../.octo-worktree-repo-WP-4" --force 2>/dev/null || true

test_case "sibling projects keep separate worktrees for the same package ID"
OTHER_FIXTURE="$TEST_TMP_DIR/other-repo"
git clone --quiet "$FIXTURE" "$OTHER_FIXTURE"
git -C "$OTHER_FIXTURE" checkout --quiet main
make_stub 'printf "retained\n" > retained.txt; echo done'
run_package WP-SIB octo/wp-sibling
run_package WP-SIB octo/wp-sibling "$OTHER_FIXTURE"
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-WP-SIB/retained.txt" &&
      -f "$TEST_TMP_DIR/.octo-worktree-other-repo-WP-SIB/retained.txt" ]]; then
    test_pass
else
    test_fail "sibling projects shared or lost their worktree"
fi

test_case "an existing worktree from another repository is rejected"
foreign_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-FOREIGN"
git -C "$OTHER_FIXTURE" worktree add --quiet -b octo/wp-foreign "$foreign_dir" main
run_package WP-FOREIGN octo/wp-foreign
if [[ "$(cat "$TEST_TMP_DIR/WP-FOREIGN/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-FOREIGN/.done" && ! -e "$foreign_dir/retained.txt" &&
      ! -e "$TEST_TMP_DIR/WP-FOREIGN/output.md" ]]; then
    test_pass
else
    test_fail "the agent ran in another repository's worktree"
fi

test_case "an existing worktree on the wrong branch is rejected"
wrong_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-WRONG"
git -C "$FIXTURE" worktree add --quiet -b octo/wrong-branch "$wrong_dir" main
run_package WP-WRONG octo/expected-branch
if [[ "$(cat "$TEST_TMP_DIR/WP-WRONG/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-WRONG/.done" && ! -e "$wrong_dir/retained.txt" &&
      "$(git -C "$wrong_dir" branch --show-current)" == "octo/wrong-branch" ]]; then
    test_pass
else
    test_fail "the agent ran on or changed an unrelated branch"
fi

test_case "a retry clears old completion markers before calling the agent"
make_stub 'echo first run'
run_package WP-RETRY octo/wp-retry
MARKER_DIR="$TEST_TMP_DIR/WP-RETRY"
export MARKER_DIR
# The generated stub expands MARKER_DIR when the package invokes it.
# shellcheck disable=SC2016
make_stub '[[ ! -e "$MARKER_DIR/.done" && ! -e "$MARKER_DIR/exit-code" ]] || exit 91; echo fresh retry'
run_package WP-RETRY octo/wp-retry
if [[ "$(cat "$MARKER_DIR/exit-code")" == "0" && -f "$MARKER_DIR/.done" ]] &&
    grep -q 'fresh retry' "$MARKER_DIR/output.md"; then
    test_pass
else
    test_fail "the retry's agent observed old completion markers"
fi

test_case "a clean worktree with no commits reports its actual retention reason"
if grep -q "no commits beyond $(git -C "$FIXTURE" rev-parse main)" "$MARKER_DIR/agent.log" &&
    ! grep -q 'uncommitted changes or ignored files present' "$MARKER_DIR/agent.log"; then
    test_pass
else
    test_fail "the clean retry was described as containing uncommitted work"
fi

# Execute the actual cleanup after a worker commits, then hides a local change.
for index in "${!SKILL_FILES[@]}"; do
    for flag in assume-unchanged skip-worktree; do
        for change in edit delete; do
            test_case "cleanup retains $flag $change in host $index"
            wp="WP-HIDDEN-$index-$flag-$change"
            action='printf "hidden local work\n" > wp.txt'
            [[ "$change" != delete ]] || action='rm wp.txt'
            make_stub "printf 'committed\\n' > wp.txt; git add wp.txt; git commit --quiet -m 'worker commit'; git update-index --$flag wp.txt; $action"
            run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
            retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
            if [[ -d "$retained" ]] &&
               [[ "$(git -C "$retained" rev-list --count main..HEAD)" == 1 ]] &&
               [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code")" == 0 && -f "$TEST_TMP_DIR/$wp/.done" ]] &&
               { [[ "$change" == delete && ! -e "$retained/wp.txt" ]] ||
                 [[ "$change" == edit && "$(cat "$retained/wp.txt")" == 'hidden local work' ]]; }; then
                test_pass
            else
                test_fail "retained=$([[ -d $retained ]] && echo yes || echo no) code=$(cat "$TEST_TMP_DIR/$wp/exit-code" 2>/dev/null) hidden $change"
            fi
        done
    done
done

test_case "a failed Git index check retains the worktree and reports failure"
TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "${3:-}" == ls-files ]]; then exit 77; fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"'
run_package WP-INDEXFAIL octo/wp-indexfail
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-WP-INDEXFAIL/wp.txt" &&
      "$(cat "$TEST_TMP_DIR/WP-INDEXFAIL/exit-code")" == 1 &&
      -f "$TEST_TMP_DIR/WP-INDEXFAIL/.done" ]]; then
    test_pass
else
    test_fail "failed index inspection discarded work or reported success"
fi
rm "$STUB_BIN/git"

test_case "a failed Git status check retains committed and uncommitted work"
TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "${3:-}" == "status" ]]; then exit 77; fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "committed work"; printf "retained\n" >> wp.txt; echo done'
run_package WP-STATUSFAIL octo/wp-statusfail
failed_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-STATUSFAIL"
if [[ "$(cat "$TEST_TMP_DIR/WP-STATUSFAIL/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-STATUSFAIL/.done" && -f "$failed_dir/wp.txt" ]] &&
    grep -q 'retained' "$failed_dir/wp.txt"; then
    test_pass
else
    test_fail "a failed status check was treated as a clean worktree"
fi
rm "$STUB_BIN/git"

for index in "${!SKILL_FILES[@]}"; do
    for change in branch detached ancestry repository; do
        test_case "completion retains and rejects changed $change in host $index"
        wp="WP-IDENTITY-$index-$change"
        branch="octo/$wp"
        action="git checkout --quiet -b octo/escaped-$index"
        case "$change" in
            detached) action='git checkout --quiet --detach HEAD' ;;
            ancestry) action="git checkout --quiet --orphan octo/orphan-$index; git rm -q -rf .; git commit --quiet --allow-empty -m 'unrelated root'; git branch -M '$branch'" ;;
            repository) action="rm .git; git init --quiet .; git config user.email octo@example.com; git config user.name 'Octo Test'; git fetch --quiet '$FIXTURE' main; git reset --quiet --mixed FETCH_HEAD; git add .; git commit --quiet -m 'nested replacement'; git branch -M '$branch'" ;;
        esac
        make_stub "printf 'package work\\n' > wp.txt; git add wp.txt; git commit --quiet -m 'worker commit'; $action"
        run_package "$wp" "$branch" "$FIXTURE" main "${SKILL_FILES[$index]}"
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        if [[ -f "$retained/wp.txt" || "$change" == ancestry && -d "$retained" ]] &&
           [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code")" == 1 && -f "$TEST_TMP_DIR/$wp/.done" ]] &&
           [[ ! -e "$TEST_TMP_DIR/$wp/commit-count" ]] &&
           git -C "$FIXTURE" show-ref --verify --quiet "refs/heads/$branch"; then
            test_pass
        else
            test_fail "changed $change was accepted or discarded: host $index"
        fi
    done
done

test_summary
;;
flow-parallel-wave-gates)
# Execute the shipped wave monitor with inert workers, never live providers.
set -euo pipefail
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel wave success gates"
test_case "invalid plans stop launch and unsuccessful prerequisites stop dependent waves"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

root = Path(sys.argv[1])
failures = []
checks = 0
conflicting_outputs = ('same-wave shared output', 'unordered shared output', 'symlinked shared output')
file_directory_conflicts = ('file before nested output', 'nested output before file')
bad_plans = ('missing WBS', 'malformed WBS', 'empty WBS', 'invalid wave',
             'duplicate package', 'same-wave dependency', 'invalid dependency list',
             'unknown dependency', *conflicting_outputs, *file_directory_conflicts)
successful_plans = ('success', 'late success', 'legacy wave default', 'plan replaced after admission',
                    'ordered shared output', 'transitively ordered shared output',
                    'ordered file replacement', 'similar output names')
worker_exit_cases = ('worker exits without marker', 'worker fails after marker')
sibling_cases = ('launcher failure cancels sibling', 'reported failure cancels sibling')
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    skill_dir = root / tree / 'flow-parallel'
    ref_file = skill_dir / 'references/reference.md'
    text = (ref_file if ref_file.is_file() else skill_dir / 'SKILL.md').read_text()
    section = text.split('**Wave-based launch sequence:**', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('success', 'failed', 'missing status', 'invalid status',
                     'timeout', 'missing dependency', 'failed dependency', 'instruction write failure',
                     'final failed', 'final missing status', 'final invalid status',
                     *worker_exit_cases, *sibling_cases, *successful_plans[1:], *bad_plans):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            parallel = project / '.octo/parallel'
            binary = project / 'bin'
            binary.mkdir()
            # Preserve the real timeout recipe while advancing only its clock.
            date = binary / 'date'
            date.write_text('''#!/bin/bash
if [[ "${WAVE_SCENARIO:-}" == "plan replaced after admission" && "$1" == +%H:%M:%S ]]; then
  printf '{' > .octo/parallel/wbs.json
fi
if [[ "$1" == +%s && ( "$WAVE_SCENARIO" == timeout || "$WAVE_SCENARIO" == "late success" ||
                       "$WAVE_SCENARIO" == "worker exits without marker" ) ]]; then
  tick=$(cat "$WAVE_CLOCK" 2>/dev/null || echo 0)
  if [[ "$WAVE_SCENARIO" == timeout && "$tick" == 0 ]]; then
    # Permit the launcher to run before the monitor begins scanning.
    /bin/sleep 0.35
  fi
  if [[ "$WAVE_SCENARIO" != timeout ]]; then
    # A marker alone does not prove the launcher exited. Hold the fake clock
    # until the launcher exits, including a launcher that leaves no marker.
    for pid_file in .octo/parallel/WP-*/pid; do
      [[ -f "$pid_file" ]] || continue
      read -r pid < "$pid_file" || exit 1
      for ((attempt=0; attempt<400; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        /bin/sleep 0.01
      done
      if kill -0 "$pid" 2>/dev/null; then
        : > "$WAVE_CLOCK.launcher-unsettled"
        exit 1
      fi
    done
  fi
  echo "$tick"
  echo "$((tick + 1000))" > "$WAVE_CLOCK"
else
  exec /bin/date "$@"
fi
''')
            date.chmod(0o755)
            sleep = binary / 'sleep'
            sleep.write_text('''#!/bin/bash
if [[ "$1" == 1 && "$WAVE_SCENARIO" == *"cancels sibling" ]]; then
  exec /bin/sleep 0.25
fi
exec /bin/sleep 0.01
''')
            sleep.chmod(0o755)
            cat = binary / 'cat'
            cat.write_text('''#!/bin/bash
if [[ "$1" == .octo/parallel/WP-1/exit-code && ! -e "$WAVE_CLOCK.prerequisite-changed" ]]; then
  # Return the real terminal code to Wave 1, then change its retained evidence.
  case "${WAVE_SCENARIO:-}" in
    "missing dependency")
      /bin/cat "$@" || exit $?
      rm -f .octo/parallel/WP-1/.done || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
    "failed dependency")
      /bin/cat "$@" || exit $?
      printf '9\n' > "$1" || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
  esac
fi
exec /bin/cat "$@"
''')
            cat.chmod(0o755)
            dependency = 'WP-0' if scenario == 'unknown dependency' else 'WP-1'
            packages = [dict(id='WP-1', wave=1, dependencies=[]),
                        dict(id='WP-2', wave=2, dependencies=[dependency])]
            if scenario in sibling_cases:
                packages.append(dict(id='WP-3', wave=1, dependencies=[]))
            if scenario.endswith('shared output'):
                packages[0]['expected_outputs'] = ['./src/shared.py']
                packages[1]['expected_outputs'] = ['src/shared.py']
                if scenario in conflicting_outputs:
                    packages[1]['dependencies'] = []
                if scenario == 'same-wave shared output':
                    packages[1]['wave'] = 1
                if scenario == 'symlinked shared output':
                    (project / 'src').mkdir()
                    (project / 'alias').symlink_to('src', target_is_directory=True)
                    packages[1]['expected_outputs'] = ['alias/shared.py']
                if scenario == 'transitively ordered shared output':
                    packages[1]['expected_outputs'] = ['src/bridge.py']
                    packages.append(dict(id='WP-3', wave=3, dependencies=['WP-2'],
                                         expected_outputs=['src/shared.py']))
            if scenario in (*file_directory_conflicts, 'ordered file replacement', 'similar output names'):
                paths = ['src/shared.py', 'src/shared.py/nested.py']
                if scenario == 'nested output before file':
                    paths.reverse()
                if scenario == 'similar output names':
                    paths[1] = 'src/shared.py.bak/nested.py'
                for package, path in zip(packages, paths):
                    package['expected_outputs'] = [path]
                if scenario != 'ordered file replacement':
                    packages[1]['dependencies'] = []
            for number in range(1, len(packages) + 1):
                directory = parallel / f'WP-{number}'
                directory.mkdir(parents=True)
                (directory / 'instructions.md').write_text('original instructions\n')
                status_case = scenario.removeprefix('final ')
                affected = number == (2 if scenario.startswith('final ') else 1)
                code = '7' if status_case == 'failed' else 'invalid' if status_case == 'invalid status' else '0'
                script = 'cd "$(dirname "$0")" || exit 1\nprintf "launched\\n" > launched\n'
                if scenario == 'late success':
                    script += '/bin/sleep 0.05\n'
                script += 'printf "retained worker evidence\\n" > output.md\n'
                if number == 3 and scenario in sibling_cases:
                    # Run an actual descendant and close its capture pipes so
                    # an early monitor exit remains visible to the fixture.
                    (directory / 'provider.sh').write_text("""trap 'touch provider-stopped; exit 0' TERM
touch provider-ready
# Keep the sibling alive beyond the coordinator's ten-second test timeout.
for ((attempt=0; attempt<1500; attempt++)); do
    [[ -e release-worker ]] && exit 0
    /bin/sleep 0.01
done
exit 70
""")
                    script += 'bash provider.sh >/dev/null 2>&1\necho 0 > exit-code\ntouch .done\n'
                elif number == 1 and scenario in sibling_cases:
                    script += """for ((attempt=0; attempt<300; attempt++)); do
    [[ -e ../WP-3/provider-ready ]] && break
    /bin/sleep 0.01
done
[[ -e ../WP-3/provider-ready ]] || exit 70
"""
                    if scenario == 'launcher failure cancels sibling':
                        script += 'exit 19\n'
                    else:
                        script += 'echo 7 > exit-code\ntouch .done\n'
                elif number == 1 and scenario == 'timeout':
                    # Close the capture pipes so Python can observe the monitor's
                    # exit while the launcher remains alive for the timeout check.
                    script += """exec >/dev/null 2>&1
for ((attempt=0; attempt<1500; attempt++)); do
    if [[ -f release-worker ]]; then
        touch worker-released
        exit 0
    fi
    /bin/sleep 0.01
done
exit 70
"""
                elif affected and scenario == 'worker exits without marker':
                    script += 'exit 19\n'
                else:
                    if not affected or status_case != 'missing status':
                        script += f'printf "%s\\n" "{code if affected else "0"}" > exit-code\n'
                    script += 'touch .done\n'
                    if affected and scenario == 'worker fails after marker':
                        script += 'exit 19\n'
                (directory / 'launch.sh').write_text(script)
            if scenario == 'instruction write failure':
                instructions = parallel / 'WP-2/instructions.md'
                instructions.unlink()
                instructions.mkdir()
            wbs = parallel / 'wbs.json'
            if scenario == 'legacy wave default':
                for package in packages:
                    package.pop('wave')
                    package.pop('dependencies')
            elif scenario == 'invalid wave':
                packages[1]['wave'] = 0
            elif scenario == 'duplicate package':
                packages[1]['id'] = packages[0]['id']
            elif scenario == 'same-wave dependency':
                packages[1]['wave'] = packages[0]['wave']
            elif scenario == 'invalid dependency list':
                packages[1]['dependencies'] = 'WP-1'

            if scenario == 'malformed WBS':
                wbs.write_text('{')
            elif scenario == 'empty WBS':
                wbs.write_text(json.dumps(dict(work_packages=[])))
            elif scenario != 'missing WBS':
                wbs.write_text(json.dumps(dict(work_packages=packages)))
            fixture_home = project / 'home'
            fixture_home.mkdir()
            plugin_root = str(project / 'inert-plugin')
            env = dict(os.environ, PATH=str(binary) + ':' + os.environ['PATH'],
                       HOME=str(fixture_home), OCTO_ROOT=plugin_root,
                       WAVE_SCENARIO=scenario, WAVE_CLOCK=str(project / 'clock'),
                       CLAUDE_PLUGIN_ROOT=plugin_root, CODEX_PLUGIN_ROOT=plugin_root)
            try:
                result = subprocess.run(['bash', '-c', recipe], cwd=project, env=env,
                                        capture_output=True, text=True, timeout=10)
            finally:
                if scenario in sibling_cases:
                    sibling = parallel / 'WP-3'
                    if not (sibling / 'provider-stopped').exists():
                        (sibling / 'release-worker').touch()
                        deadline = time.monotonic() + 2
                        while not (sibling / '.done').exists() and time.monotonic() < deadline:
                            time.sleep(0.01)
                if scenario == 'timeout':
                    worker = parallel / 'WP-1'
                    (worker / 'release-worker').touch()
                    deadline = time.monotonic() + 2
                    while not (worker / 'worker-released').exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    assert (worker / 'worker-released').exists(), 'timeout fixture did not acknowledge cleanup'
            second = parallel / 'WP-2'
            valid = result.returncode == 0 and (second / 'launched').exists()
            if scenario == 'transitively ordered shared output':
                valid = valid and (parallel / 'WP-3/launched').exists()
            if scenario.startswith('final '):
                valid = (result.returncode != 0 and (second / 'launched').exists()
                         and 'All waves executed.' not in result.stdout)
            elif scenario == 'instruction write failure':
                valid = (result.returncode != 0 and not (second / 'launched').exists()
                         and (second / 'instructions.md').is_dir()
                         and 'could not prepare dependency instructions for WP-2' in result.stderr
                         and 'All waves executed.' not in result.stdout)
            elif scenario not in successful_plans:
                valid = (result.returncode != 0 and not (second / 'launched').exists()
                         and (second / 'instructions.md').read_text() == 'original instructions\n'
                         and 'All waves executed.' not in result.stdout)
            if scenario in ('late success', 'worker exits without marker'):
                valid = valid and not (project / 'clock.launcher-unsettled').exists()
            if scenario in worker_exit_cases:
                valid = (valid and 'WP-1 launcher exited with status 19' in result.stderr
                         and 'TIMEOUT' not in result.stderr)
            if scenario in sibling_cases:
                valid = (valid and (sibling / 'provider-ready').exists()
                         and (sibling / 'provider-stopped').exists()
                         and (sibling / 'pid').exists() and (sibling / 'output.md').exists()
                         and 'TIMEOUT' not in result.stderr)
            if scenario == 'timeout':
                valid = valid and 'TIMEOUT: Wave 1' in result.stderr
            if scenario in bad_plans:
                valid = (valid and not (parallel / 'WP-1/launched').exists()
                         and not (parallel / 'WP-1/pid').exists())
            if scenario in ('missing dependency', 'failed dependency'):
                valid = (valid and (parallel / 'WP-1/launched').exists()
                         and 'Wave 1 complete' in result.stdout
                         and 'Wave 2 blocked: dependency WP-1 of WP-2' in result.stderr)
            if scenario in conflicting_outputs:
                valid = valid and 'src/shared.py' in result.stderr and 'WP-1' in result.stderr and 'WP-2' in result.stderr
            if scenario in file_directory_conflicts:
                valid = (valid and all(value in result.stderr for value in
                         ('src/shared.py', 'src/shared.py/nested.py', 'WP-1', 'WP-2')))
            if scenario == 'same-wave dependency':
                valid = valid and 'WP-2 needs all dependencies in earlier waves' in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, '
                                f'dependent launched={(second / "launched").exists()}\n'
                                + result.stdout + result.stderr)
            checks += 1
if failures:
    raise SystemExit('\n'.join(failures))
print(f'{checks} production wave controls passed')
PY
then test_pass; else test_fail "wave monitor accepted an invalid plan or advanced without successful prerequisites"; fi
test_summary
;;
worktree-bg-isolation)
# Tests for native Claude Code worktree ownership.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Native worktree lifecycle"

HOOKS_JSON="$PROJECT_ROOT/hooks/claude-hooks.json"

test_case "plugin does not replace Claude Code native WorktreeCreate"
if ! jq -e '.hooks.WorktreeCreate // empty' "$HOOKS_JSON" >/dev/null; then
    test_pass
else
    test_fail "WorktreeCreate command hooks replace native Git creation and must return a created path"
fi

test_case "plugin does not replace Claude Code native WorktreeRemove"
if ! jq -e '.hooks.WorktreeRemove // empty' "$HOOKS_JSON" >/dev/null; then
    test_pass
else
    test_fail "WorktreeRemove is paired only with custom non-Git worktree creation"
fi

test_case "plugin does not ship dormant worktree credential writers"
if [[ ! -e "$PROJECT_ROOT/hooks/worktree-setup.sh" && ! -e "$PROJECT_ROOT/hooks/worktree-teardown.sh" ]]; then
    test_pass
else
    test_fail "obsolete worktree hook can persist provider credentials in a repository"
fi

test_case "providers.sh downgrades SUPPORTS_WORKTREE_ISOLATION when flag is false"
if grep -q 'OCTOPUS_WORKTREE_BG_ISOLATION' "$PROJECT_ROOT/scripts/lib/providers.sh"; then
    test_pass
else
    test_fail "providers.sh does not honor OCTOPUS_WORKTREE_BG_ISOLATION"
fi

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

_c6_orig_pwd="$(pwd -P)"
_c6_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c6_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c6_dir_arg="."
case "$_c6_dir_arg" in
    /*) ;;
    *) _c6_dir_arg="${_c6_orig_pwd%/}/$_c6_dir_arg" ;;
esac
_C6_SUITE_DIR="$(CDPATH='' cd -P -- "$_c6_dir_arg" && pwd -P)"
unset _c6_orig_pwd _c6_dir_arg

# shellcheck source=tests/helpers/c6-group-supervisor.sh
source "$_C6_SUITE_DIR/../helpers/c6-group-supervisor.sh"
c6_run_suite_groups "${BASH_SOURCE[0]}" "${octo_groups[@]}"
