#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Rollback clean worktree
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Execute the rollback recipes against disposable repositories with user work.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Rollback worktree preservation"
test_case "dirty worktrees stop before preview, safety tag and restore"
if python3 - "$PROJECT_ROOT" <<'PY'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
source = (root / '.claude/skills/skill-rollback/SKILL.md').read_text().split('## Mode: ROLLBACK\n', 1)[1]

def recipe(step):
    section = source.split('### Step ' + str(step) + ':', 1)[1]
    return re.search(r'```bash\n(.*?)\n```', section, re.S)[1]

checks = 0
with tempfile.TemporaryDirectory() as temporary:
    repo = Path(temporary)
    env = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
               CHECKPOINT_TAG='octo-checkpoint-fixture', LESSONS_PRESERVED='false')
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=repo, env=env, stderr=subprocess.DEVNULL)
    def preview_env(values):
        result = subprocess.run(['bash', '-c', recipe(2)], cwd=repo, env=values,
                                capture_output=True, text=True, check=True)
        confirmed = dict(values)
        for line in result.stdout.splitlines():
            if line.startswith(('ROLLBACK_PREVIEW_', 'ROLLBACK_TARGET_COMMIT=')):
                name, value = line.split('=', 1)
                confirmed[name] = value
        return confirmed
    git('init', '-q')
    path = repo / 'file with spaces.txt'
    path.write_text('checkpoint\n')
    removed = repo / 'removed since checkpoint.txt'
    removed.write_text('restore this file\n')
    newline = repo / 'ignored\nlocal.txt'
    newline.write_text('checkpoint newline path\n')
    historical = repo / 'historical'
    historical.mkdir()
    (historical / 'config.env').write_text('checkpoint config\n')
    lessons = repo / '.octo/LESSONS.md'
    lessons.parent.mkdir()
    lessons.write_text('checkpoint lessons\n')
    nested = repo / 'nested'
    nested.mkdir()
    (nested / 'inside.txt').write_text('nested checkpoint\n')
    git('add', '.')
    git('commit', '-qm', 'checkpoint')
    git('tag', 'octo-checkpoint-fixture')
    path.write_text('current commit\n')
    removed.unlink()
    newline.unlink()
    (historical / 'config.env').unlink()
    historical.rmdir()
    added = repo / 'added since checkpoint.txt'
    added.write_text('remove this file on rollback\n')
    lessons.write_text('current lessons must survive\n')
    (nested / 'inside.txt').write_text('nested current\n')
    git('add', '-A')
    git('commit', '-qm', 'current')
    # Capture while clean, before introducing each post-confirmation edit.
    env = preview_env(env)
    head = git('rev-parse', 'HEAD')
    clean_tags = git('tag', '-l')
    for state in ('unstaged', 'staged', 'staged deletion', 'untracked'):
        git('reset', '--hard', '-q', 'HEAD')
        untracked = repo / 'new user file.txt'
        if untracked.exists():
            untracked.unlink()
        if state == 'staged deletion':
            git('rm', '-q', '--', path.name)
        elif state == 'untracked':
            untracked.write_text('untracked user work\n')
        else:
            path.write_text('user work\n')
            if state == 'staged':
                git('add', '--', path.name)
        status = git('status', '--porcelain=v1', '--untracked-files=all')
        index = git('diff', '--cached', '--binary')
        files = {p.name: p.read_bytes() for p in repo.iterdir() if p.is_file()}
        for step in (2, 4, 6):
            result = subprocess.run(['bash', '-c', recipe(step)], cwd=repo, env=env,
                                    capture_output=True, timeout=5)
            assert result.returncode != 0, (state, step, result.stdout, result.stderr)
            assert b'Rollback requires a clean working tree and index' in result.stderr, (state, step, result.stderr)
            assert git('status', '--porcelain=v1', '--untracked-files=all') == status, (state, step)
            assert git('diff', '--cached', '--binary') == index, (state, step)
            assert {p.name: p.read_bytes() for p in repo.iterdir() if p.is_file()} == files, (state, step)
            assert git('rev-parse', 'HEAD') == head and git('tag', '-l') == clean_tags, (state, step)
            checks += 1
    untracked.unlink()
    git('reset', '--hard', '-q', 'HEAD')
    # Ignored local files do not appear in the ordinary clean-tree guard.
    (repo / '.git/info/exclude').write_text('*\n')
    cache = repo / 'unrelated.cache'
    cache.write_text('keep ignored cache\n')
    # Git reports an ignored embedded repository as one trailing-slash entry.
    git('init', '-q', str(historical))
    embedded_file = historical / 'config.env'
    embedded_file.write_text('uncommitted embedded repository data\n')
    before_tree = git('write-tree')
    result = subprocess.run(['bash', '-c', recipe(6)], cwd=nested, env=env,
                            capture_output=True, timeout=5)
    assert result.returncode != 0, 'rollback overwrote an ignored embedded repository'
    assert b'ignored local files' in result.stderr, result.stderr
    assert embedded_file.read_text() == 'uncommitted embedded repository data\n'
    assert (historical / '.git/HEAD').is_file()
    assert git('write-tree') == before_tree
    assert git('rev-parse', 'HEAD') == head and git('tag', '-l') == clean_tags
    checks += 1
    shutil.rmtree(historical)
    for collision in (removed, newline, historical, removed / 'local.env'):
        collision.parent.mkdir(exist_ok=True)
        collision.write_text('ignored local data\n')
        assert not git('status', '--porcelain=v1', '--untracked-files=all')
        before_index = git('diff', '--cached', '--binary')
        result = subprocess.run(['bash', '-c', recipe(6)], cwd=nested, env=env,
                                capture_output=True, timeout=5)
        assert result.returncode != 0, ('rollback overwrote ignored local files', collision)
        assert b'ignored local files' in result.stderr, result.stderr
        assert collision.read_text() == 'ignored local data\n'
        assert git('diff', '--cached', '--binary') == before_index
        assert path.read_text() == 'current commit\n'
        assert git('rev-parse', 'HEAD') == head and git('tag', '-l') == clean_tags
        checks += 1
        collision.unlink()
        if collision.parent == removed:
            removed.rmdir()
    timestamp_cases = (
        ('failed clock', 'return 73', False),
        ('failed clock with output', 'echo 20261226-131700; return 73', False),
        ('empty timestamp', 'return 0', False),
        ('malformed timestamp', 'echo broken-clock', False),
        ('valid timestamp', 'echo 20261226-131700', True),
    )
    timestamp_failures = []
    for skill_dir in ('skills', '.claude/skills', 'codex-skills',
                      'portable-skills', 'adapters/factory/skills'):
        skill = root / skill_dir / 'skill-rollback/SKILL.md'
        section = skill.read_text().split('### Step 4: Create Safety Checkpoint', 1)[1]
        checkpoint = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        for name, date_body, valid in timestamp_cases:
            result = subprocess.run(['bash', '-c', 'date() { ' + date_body + '; }\n' + checkpoint],
                                    cwd=repo, env=env, capture_output=True, timeout=5)
            tags = git('tag', '-l', 'octo-checkpoint-pre-rollback-*').decode().splitlines()
            if valid:
                tag = 'octo-checkpoint-pre-rollback-20261226-131700'
                assert result.returncode == 0 and tags == [tag], (skill_dir, name, result.stderr)
                assert git('rev-parse', tag + '^{commit}') == head, (skill_dir, name)
                assert b'Safety checkpoint: ' + tag.encode() in result.stdout, (skill_dir, name)
            elif (result.returncode == 0 or tags or b'Safety checkpoint:' in result.stdout or
                  b'could not determine the safety checkpoint timestamp' not in result.stderr):
                timestamp_failures.append((skill_dir, name, result.returncode, tags))
            for tag in tags:
                git('tag', '-d', tag)
            assert git('rev-parse', 'HEAD') == head and git('tag', '-l') == clean_tags
            checks += 1
    assert not timestamp_failures, timestamp_failures
    for step in (2, 4, 6):
        result = subprocess.run(['bash', '-c', recipe(step)], cwd=nested if step == 6 else repo, env=env,
                                capture_output=True, timeout=5)
        assert result.returncode == 0, (step, result.stdout, result.stderr)
        checks += 1
    assert path.read_text() == 'checkpoint\n'
    assert (nested / 'inside.txt').read_text() == 'nested checkpoint\n'
    assert not added.exists(), 'rollback retained a tracked file absent from the checkpoint'
    assert removed.read_text() == 'restore this file\n'
    assert lessons.read_text() == 'current lessons must survive\n'
    assert cache.read_text() == 'keep ignored cache\n'
    assert git('show', ':.octo/LESSONS.md') == b'current lessons must survive\n'
    assert not git('diff', '--cached', 'octo-checkpoint-fixture', '--', '.', ':(exclude).octo/LESSONS.md')
    checks += 1
    assert git('rev-parse', 'HEAD') == head
    safety = git('tag', '-l', 'octo-checkpoint-pre-rollback-*').decode().strip()
    recovery_env = dict(env, CHECKPOINT_TAG=safety)
    # Restoration stages changes. Returning to the safety checkpoint requires
    # preserving that restored state in a commit before another rollback.
    result = subprocess.run(['bash', '-c', recipe(2)], cwd=repo, env=recovery_env,
                            capture_output=True, timeout=5)
    assert result.returncode != 0 and path.read_text() == 'checkpoint\n'
    checks += 1
    git('commit', '-qm', 'preserve restored state')
    recovery_env = preview_env(recovery_env)
    for step in (2, 6):
        result = subprocess.run(['bash', '-c', recipe(step)], cwd=nested if step == 6 else repo, env=recovery_env,
                                capture_output=True, timeout=5)
        assert result.returncode == 0, (step, result.stdout, result.stderr)
        checks += 1
    assert path.read_text() == 'current commit\n'
    assert (nested / 'inside.txt').read_text() == 'nested current\n'
    assert added.read_text() == 'remove this file on rollback\n'
    assert not removed.exists(), 'safety recovery retained a file absent from its checkpoint'
    assert lessons.read_text() == 'current lessons must survive\n'
    checks += 1
    git('commit', '-qm', 'preserve recovered state')
    protected_head = git('rev-parse', 'HEAD').decode().strip()
    for kind in ('file', 'symlink'):
        lessons.unlink()
        lessons.parent.rmdir()
        if kind == 'file':
            lessons.parent.write_text('checkpoint replaces lessons directory\n')
        else:
            lessons.parent.symlink_to('historical')
        git('add', '-f', '--', '.octo')
        git('add', '-A')
        git('commit', '-qm', 'checkpoint with lessons ancestor ' + kind)
        tag = 'octo-checkpoint-ancestor-' + kind
        git('tag', tag)
        git('reset', '--hard', '-q', protected_head)
        before_tree = git('write-tree')
        before_status = git('status', '--porcelain=v1', '--untracked-files=all')
        result = subprocess.run(['bash', '-c', recipe(6)], cwd=nested,
                                env=preview_env(dict(env, CHECKPOINT_TAG=tag)),
                                capture_output=True, timeout=5)
        assert result.returncode != 0, ('rollback replaced protected lessons directory', kind)
        assert b'protected lessons' in result.stderr, result.stderr
        assert lessons.read_text() == 'current lessons must survive\n'
        assert git('show', ':.octo/LESSONS.md') == b'current lessons must survive\n'
        assert git('write-tree') == before_tree
        assert git('status', '--porcelain=v1', '--untracked-files=all') == before_status
        assert git('rev-parse', 'HEAD').decode().strip() == protected_head
        checks += 1
    git('update-index', '--skip-worktree', '--', '.octo/LESSONS.md')
    lessons.unlink()
    for kind in ('file', 'symlink'):
        before_tree = git('write-tree')
        before_flags = git('ls-files', '-v', '--', '.octo/LESSONS.md')
        result = subprocess.run(['bash', '-c', recipe(6)], cwd=nested,
                                env=preview_env(dict(env, CHECKPOINT_TAG='octo-checkpoint-ancestor-' + kind)),
                                capture_output=True, timeout=5)
        assert result.returncode != 0, ('rollback removed index-only lessons', kind)
        assert b'protected lessons' in result.stderr, result.stderr
        assert not lessons.exists()
        assert git('show', ':.octo/LESSONS.md') == b'current lessons must survive\n'
        assert git('write-tree') == before_tree
        assert git('ls-files', '-v', '--', '.octo/LESSONS.md') == before_flags
        assert git('rev-parse', 'HEAD').decode().strip() == protected_head
        checks += 1
    # History runs in a fresh shell after restoration, often from a subdirectory.
    state = repo / '.octo/STATE.md'
    state.write_text('fixture state\n')
    for target, safety_tag in (('', ''), ('octo-checkpoint-fixture', ''),
                               ('missing-target', safety), ('octo-checkpoint-fixture', 'missing-safety')):
        before = state.read_bytes()
        result = subprocess.run(['bash', '-c', recipe(7)], cwd=repo,
                                env=dict(env, CHECKPOINT_TAG=target, SAFETY_CHECKPOINT_TAG=safety_tag),
                                capture_output=True, timeout=5)
        assert result.returncode != 0, ('history accepted missing recovery context', target, safety_tag)
        assert state.read_bytes() == before, 'invalid context changed rollback history'
        checks += 1
    result = subprocess.run(['bash', '-c', recipe(7)], cwd=nested,
                            env=dict(env, SAFETY_CHECKPOINT_TAG=safety),
                            capture_output=True, timeout=5)
    assert result.returncode == 0, result.stderr
    history = state.read_text()
    assert '- **Target:** octo-checkpoint-fixture\n' in history, history
    assert '- **Safety checkpoint:** ' + safety + '\n' in history, history
    assert not (nested / '.octo/STATE.md').exists()
    checks += 1
    # A later shell can accidentally run in another clone with identical tags.
    # That clone must never receive the confirmed repository's recovery entry.
    failures = []
    with tempfile.TemporaryDirectory() as other:
        clone = Path(other) / 'clone'
        git('clone', '-q', '--no-local', str(repo), str(clone))
        clone_state = clone / '.octo/STATE.md'
        clone_state.write_text('other repository state\n')
        for tree in ('.claude/skills', 'skills', 'codex-skills'):
            entry = root / tree / 'skill-rollback/SKILL.md'
            if not entry.exists():
                continue
            section = entry.read_text().split('### Step 7: Update STATE.md (If Exists)', 1)[1]
            history_recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
            for context in ('missing', 'empty', 'other clone'):
                values = dict(env, SAFETY_CHECKPOINT_TAG=safety)
                if context == 'missing':
                    values.pop('ROLLBACK_PREVIEW_ROOT', None)
                elif context == 'empty':
                    values['ROLLBACK_PREVIEW_ROOT'] = ''
                before = state.read_bytes(), clone_state.read_bytes()
                working = clone if context == 'other clone' else nested
                result = subprocess.run(['bash', '-c', history_recipe], cwd=working,
                                        env=values, capture_output=True, timeout=5)
                if result.returncode == 0 or (state.read_bytes(), clone_state.read_bytes()) != before:
                    failures.append((tree, context, result.returncode))
                checks += 1
    assert not failures, ('history accepted an unconfirmed repository', failures)
    # Checkpoints can track symlinks, including a state path outside the repo.
    evil_tag = 'octo-checkpoint-$(id)'
    git('tag', evil_tag)
    with tempfile.TemporaryDirectory() as outside:
        victim = Path(outside) / 'STATE.md'
        victim.write_text('outside shell file must remain unchanged\n')
        before = victim.read_bytes()
        state.unlink()
        state.symlink_to(victim)
        result = subprocess.run(['bash', '-c', recipe(7)], cwd=nested,
                                env=dict(env, CHECKPOINT_TAG=evil_tag, SAFETY_CHECKPOINT_TAG=safety),
                                capture_output=True, timeout=5)
        assert result.returncode != 0, 'history followed a symlinked state file'
        assert victim.read_bytes() == before, 'history corrupted an external file'
        state.unlink()
        checks += 1
        saved = repo / 'saved-octo'
        state.parent.rename(saved)
        state.parent.symlink_to(outside)
        result = subprocess.run(['bash', '-c', recipe(7)], cwd=nested,
                                env=dict(env, SAFETY_CHECKPOINT_TAG=safety),
                                capture_output=True, timeout=5)
        assert result.returncode != 0, 'history followed a symlinked .octo directory'
        assert victim.read_bytes() == before
        state.parent.unlink()
        saved.rename(state.parent)
        checks += 1
        # A hard link bypasses O_NOFOLLOW while sharing an external inode.
        failures = []
        for tree in ('.claude/skills', 'skills', 'codex-skills'):
            entry = root / tree / 'skill-rollback/SKILL.md'
            if not entry.exists():
                continue
            section = entry.read_text().split('### Step 7: Update STATE.md (If Exists)', 1)[1]
            history_recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
            for linked in (False, True):
                victim.write_bytes(before)
                if linked:
                    os.link(victim, state)
                else:
                    state.write_bytes(before)
                state.chmod(0o600)
                result = subprocess.run(['bash', '-c', history_recipe + '\nprintf done > history-completed'],
                                        cwd=nested, env=dict(env, SAFETY_CHECKPOINT_TAG=safety),
                                        capture_output=True, timeout=5)
                completed = nested / 'history-completed'
                valid = ((result.returncode == 0) == (not linked)
                         and completed.exists() == (not linked)
                         and victim.read_bytes() == before
                         and state.stat().st_mode & 0o777 == 0o600)
                if linked:
                    valid = valid and state.read_bytes() == before
                else:
                    valid = valid and '- **Safety checkpoint:** ' + safety in state.read_text()
                if not valid:
                    failures.append((tree, linked, result.returncode))
                state.unlink()
                if completed.exists():
                    completed.unlink()
                checks += 1
        assert not failures, ('rollback history escaped its state boundary', failures)
    os.mkfifo(state)
    result = subprocess.run(['bash', '-c', recipe(7)], cwd=nested,
                            env=dict(env, SAFETY_CHECKPOINT_TAG=safety),
                            capture_output=True, timeout=5)
    assert result.returncode != 0, 'history accepted a non-regular state file'
    state.unlink()
    checks += 1
print(f'{checks} dirty, clean and recovery rollback recipe cases passed')
PY
then test_pass; else test_fail "rollback modified user work or rejected a clean restore"; fi
test_summary
)
group_status=$?
set -e
record_group rollback-clean-worktree "$group_status"

# Rollback lessons backup
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Exercise the authored backup and restore recipes across separate shells.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Private rollback lessons backup"
test_case "private backup survives fresh shells and preserves unrelated files"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    source = (root / tree / 'skill-rollback/SKILL.md').read_text().split('## Mode: ROLLBACK\n', 1)[1]
    def recipe(step):
        section = source.split('### Step ' + str(step) + ':', 1)[1]
        return re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for mode in ('present', 'absent', 'dirty', 'missing-backup', 'linked-backup', 'linked-source', 'restore-failed', 'relative-tmp', 'local-tmp', 'cdpath-tmp', 'cdpath-search'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2], prefix='lessons space ') as temporary:
            base = Path(temporary)
            if mode == 'cdpath-search':
                logical = base / 'logical-root'
                logical.symlink_to(base.resolve(), target_is_directory=True)
                base = logical
            repo = base / 'repo'
            repo.mkdir()
            env = dict(os.environ, TMPDIR=temporary, GIT_CONFIG_GLOBAL='/dev/null',
                       GIT_CONFIG_NOSYSTEM='1', GIT_AUTHOR_NAME='Fixture',
                       GIT_AUTHOR_EMAIL='fixture@example.invalid', GIT_COMMITTER_NAME='Fixture',
                       GIT_COMMITTER_EMAIL='fixture@example.invalid', CHECKPOINT_TAG='octo-checkpoint-fixture')
            if mode == 'relative-tmp':
                env['TMPDIR'] = '..'
                (repo / 'nested').mkdir()
            elif mode == 'local-tmp':
                env['TMPDIR'] = '.'
            elif mode in ('cdpath-tmp', 'cdpath-search'):
                scratch = base / 'outside'
                scratch.mkdir()
                (repo / 'scratch').symlink_to(scratch, target_is_directory=True)
                env['TMPDIR'] = 'scratch'
                env['CDPATH'] = '.'
                if mode == 'cdpath-search':
                    search = base / 'search'
                    search.mkdir()
                    (search / 'scratch').symlink_to(scratch, target_is_directory=True)
                    env['CDPATH'] = str(search)
            for key in subprocess.check_output(['git', 'rev-parse', '--local-env-vars'], text=True).splitlines():
                env.pop(key, None)
            def git(*args):
                return subprocess.check_output(['git', '-C', str(repo), *args], env=env,
                                               stderr=subprocess.DEVNULL)
            def run(step):
                # Relocate only the vulnerable legacy destination into this owned
                # fixture. Never touch a real shared backup or user lessons file.
                code = recipe(step).replace('/tmp/LESSONS_PRESERVED.md', shlex.quote(str(legacy)))
                if mode == 'restore-failed' and step == 6:
                    # Let the real checkout finish, then fail only its restore
                    # copy. This is deterministic even when tests run as root.
                    code = 'cp() { return 73; }\n' + code
                working_dir = repo / 'nested' if mode == 'relative-tmp' and step == 6 else repo
                return subprocess.run(['bash', '-c', code], cwd=working_dir, env=env,
                                      capture_output=True, text=True, timeout=10)
            def capture(result):
                assert result.returncode == 0, (tree, mode, result.stderr)
                for line in result.stdout.splitlines():
                    if line.startswith(('ROLLBACK_PREVIEW_', 'ROLLBACK_TARGET_COMMIT=',
                                        'LESSONS_BACKUP_DIR=', 'LESSONS_PRESERVED=')):
                        name, value = line.split('=', 1)
                        if name == 'LESSONS_BACKUP_DIR':
                            value = shlex.split(line)[0].split('=', 1)[1]
                        env[name] = value
            git('init', '-q', '-b', 'main')
            (repo / 'work.txt').write_text('checkpoint\n')
            (repo / '.octo').mkdir()
            lessons = repo / '.octo/LESSONS.md'
            if mode != 'absent':
                lessons.write_text('checkpoint lessons\n')
            git('add', '.')
            git('commit', '-qm', 'checkpoint')
            git('tag', env['CHECKPOINT_TAG'])
            (repo / 'work.txt').write_text('current\n')
            if mode != 'absent':
                lessons.write_text('current lessons\n')
            sentinel = base / 'unrelated'
            sentinel.write_text('untouched\n')
            legacy = base / 'LESSONS_PRESERVED.md'
            legacy.symlink_to(sentinel)
            if mode == 'linked-source':
                lessons.unlink()
                lessons.symlink_to(sentinel)
            git('add', '.')
            git('commit', '-qm', 'current')
            capture(run(2))
            backup_dir = None
            try:
                preserved = run(5)
                if mode != 'linked-source':
                    capture(preserved)
                    backup_dir = Path(env['LESSONS_BACKUP_DIR']) if env['LESSONS_BACKUP_DIR'] else None
                assert sentinel.read_text() == 'untouched\n', (tree, mode, 'backup followed the occupied destination')
                if mode == 'linked-source':
                    assert preserved.returncode != 0, (tree, mode, 'linked source admitted')
                    checks += 1
                    continue
                assert env['LESSONS_PRESERVED'] == ('false' if mode == 'absent' else 'true')
                if backup_dir:
                    assert backup_dir.is_absolute(), (tree, mode, 'backup path depends on the previous shell working directory')
                    if mode in ('cdpath-tmp', 'cdpath-search'):
                        assert backup_dir.parent == scratch.resolve(), (tree, mode, 'CDPATH changed the backup location')
                    backup = backup_dir / 'LESSONS.md'
                    assert backup_dir.stat().st_mode & 0o777 == 0o700
                    assert backup.stat().st_mode & 0o777 == 0o600
                    assert backup.read_text() == 'current lessons\n'
                if mode == 'dirty':
                    (repo / 'work.txt').write_text('unsaved work\n')
                elif mode == 'missing-backup':
                    backup.unlink()
                elif mode == 'linked-backup':
                    backup.unlink()
                    backup.symlink_to(sentinel)
                before = git('write-tree')
                result = run(6)
                if mode in ('present', 'absent', 'relative-tmp', 'local-tmp', 'cdpath-tmp', 'cdpath-search'):
                    assert result.returncode == 0, (tree, mode, result.stderr)
                    assert (repo / 'work.txt').read_text() == 'checkpoint\n'
                    assert lessons.read_text() == 'current lessons\n' if mode != 'absent' else not lessons.exists()
                    assert backup_dir is None or not backup_dir.exists()
                elif mode == 'restore-failed':
                    assert result.returncode == 1, (tree, mode, result.stderr)
                    assert git('write-tree') != before, 'checkout never ran before the failed copy'
                    assert (repo / 'work.txt').read_text() == 'checkpoint\n'
                    assert backup_dir.is_dir() and backup.read_text() == 'current lessons\n', 'failed copy discarded recovery state'
                else:
                    assert result.returncode != 0, (tree, mode, result.stderr)
                    assert git('write-tree') == before
                    assert (repo / 'work.txt').read_text() == ('unsaved work\n' if mode == 'dirty' else 'current\n')
                    assert backup_dir.exists(), 'failed restoration discarded recovery state'
                assert legacy.is_symlink() and sentinel.read_text() == 'untouched\n'
                checks += 1
            finally:
                if backup_dir is not None and backup_dir.exists():
                    (backup_dir / 'LESSONS.md').unlink(missing_ok=True)
                    backup_dir.rmdir()
print(f'{checks} production backup/restore cases passed')
PY
then test_pass; else test_fail "rollback backup or recovery boundary failed"; fi
test_summary
)
group_status=$?
set -e
record_group rollback-lessons-backup "$group_status"

# Rollback submodule boundary
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Rollback must not claim to restore a submodule by changing its gitlink alone.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Rollback submodule boundary"
test_case "changed submodules stop before index or worktree restoration"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
           CHECKPOINT_TAG='octo-checkpoint-fixture', LESSONS_PRESERVED='false')
checks = 0
for tree in ('.claude/skills', 'skills'):
    source = (root / tree / 'skill-rollback/SKILL.md').read_text().split('## Mode: ROLLBACK\n', 1)[1]
    def recipe(step):
        section = source.split('### Step ' + str(step) + ':', 1)[1]
        return re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for change in ('update', 'addition', 'removal', 'replacement', 'move', 'unchanged'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            base = Path(temporary)
            repo, origin = base / 'project', base / 'submodule-origin'
            repo.mkdir()
            origin.mkdir()
            def git(directory, *args):
                return subprocess.check_output(['git', '-C', str(directory), *args], env=env,
                                               stderr=subprocess.DEVNULL).decode().strip()
            for directory in (repo, origin):
                git(directory, 'init', '-q', '-b', 'main')
            (origin / 'content').write_text('first submodule revision\n')
            git(origin, 'add', '.')
            git(origin, 'commit', '-qm', 'first')
            first = git(origin, 'rev-parse', 'HEAD')
            (origin / 'content').write_text('second submodule revision\n')
            git(origin, 'commit', '-qam', 'second')
            second = git(origin, 'rev-parse', 'HEAD')
            module = repo / 'module with spaces'
            git(repo, '-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', str(origin), module.name)
            git(module, 'checkout', '-q', first)
            git(repo, 'add', module.name)
            regular = repo / 'regular.txt'
            regular.write_text('checkpoint ordinary file\n')
            if change == 'addition':
                git(repo, 'rm', '--cached', '-q', '--', module.name)
            git(repo, 'add', 'regular.txt')
            # Stage the first gitlink revision unless it is absent at checkpoint.
            if change != 'addition':
                git(repo, 'add', module.name)
            git(repo, 'commit', '-qm', 'checkpoint')
            git(repo, 'tag', env['CHECKPOINT_TAG'])
            if change == 'update':
                git(module, 'checkout', '-q', second)
            elif change == 'move':
                git(repo, 'mv', module.name, 'renamed\nmodule')
                module = repo / 'renamed\nmodule'
            elif change in ('removal', 'replacement'):
                git(repo, 'rm', '--cached', '-q', '--', module.name)
                module.rename(base / 'retained-module')
                if change == 'replacement':
                    module.write_text('ordinary replacement\n')
            regular.write_text('current ordinary file\n')
            git(repo, 'add', '-A')
            git(repo, 'commit', '-qm', 'current')
            assert not git(repo, 'status', '--porcelain'), change
            call_env = dict(env, TMPDIR=temporary)
            preview = subprocess.run(['bash', '-c', recipe(2)], cwd=repo, env=call_env,
                                     capture_output=True, text=True, check=True)
            for line in preview.stdout.splitlines():
                if line.startswith(('ROLLBACK_PREVIEW_', 'ROLLBACK_TARGET_COMMIT=')):
                    key, value = line.split('=', 1)
                    call_env[key] = value
            before = (git(repo, 'rev-parse', 'HEAD'), git(repo, 'write-tree'),
                      git(repo, 'show-ref'), regular.read_bytes())
            result = subprocess.run(['bash', '-c', recipe(5) + '\n' + recipe(6)],
                                    cwd=repo, env=call_env, capture_output=True, text=True, timeout=10)
            if change == 'unchanged':
                assert result.returncode == 0, (tree, change, result.stderr)
                assert regular.read_text() == 'checkpoint ordinary file\n'
                assert git(module, 'rev-parse', 'HEAD') == first
            else:
                assert result.returncode != 0, (tree, change, 'rollback reported success', result.stdout)
                assert 'submodule' in result.stderr.lower(), (tree, change, result.stderr)
                after = (git(repo, 'rev-parse', 'HEAD'), git(repo, 'write-tree'),
                         git(repo, 'show-ref'), regular.read_bytes())
                assert after == before, (tree, change, 'partial rollback changed the project')
                if change in ('update', 'addition'):
                    assert git(module, 'rev-parse', 'HEAD') == (second if change == 'update' else first)
            checks += 1
print(f'{checks} submodule rollback scenarios passed')
PY
then test_pass; else test_fail "rollback changed a gitlink without restoring its submodule"; fi
test_summary
)
group_status=$?
set -e
record_group rollback-submodule-boundary "$group_status"

# Rollback tree boundary
set +e
(
prepare_group 4 || exit 1
set +uo pipefail
# Exercise the actual restore recipe where Git can leave a partial tree.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Rollback complete tree boundary"
test_case "partial checkouts and linked lessons stop before any restoration"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env_base = dict(os.environ, GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                CHECKPOINT_TAG='octo-checkpoint-fixture', LESSONS_PRESERVED='false')
for key in subprocess.check_output(['git', 'rev-parse', '--local-env-vars'], text=True).splitlines():
    env_base.pop(key, None)
failures = []
checks = 0
for tree in ('.claude/skills', 'skills'):
    source = (root / tree / 'skill-rollback/SKILL.md').read_text().split('## Mode: ROLLBACK\n', 1)[1]
    def recipe(step):
        section = source.split('### Step ' + str(step) + ':', 1)[1]
        return re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for mode in ('complete', 'protected-skip', 'protected-assume', 'sparse-cone',
                 'sparse-noncone', 'skip-worktree', 'skip-assume', 'assume-clean',
                 'assume-edited', 'assume-deleted', 'linked-lessons', 'linked-file'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            base = Path(temporary)
            repo = base / 'repo'
            repo.mkdir()
            env = dict(env_base, TMPDIR=temporary)
            def git(*args):
                return subprocess.check_output(['git', '-C', str(repo), *args], env=env,
                                               stderr=subprocess.DEVNULL)
            def run(step):
                return subprocess.run(['bash', '-c', recipe(step)], cwd=repo, env=env,
                                      capture_output=True, text=True, timeout=10)
            git('init', '-q', '-b', 'main')
            for path in ('visible/file.txt', 'hidden/file.txt', '.octo/LESSONS.md'):
                file = repo / path
                file.parent.mkdir(exist_ok=True)
                file.write_text('checkpoint\n')
            if mode == 'linked-file':
                (repo / '.octo/LESSONS.md').unlink()
                (repo / '.octo/LESSONS.md').symlink_to('knowledge.md')
                (repo / '.octo/knowledge.md').write_text('checkpoint\n')
            git('add', '.')
            git('commit', '-qm', 'checkpoint')
            git('tag', env['CHECKPOINT_TAG'])
            for path in ('visible/file.txt', 'hidden/file.txt', '.octo/LESSONS.md'):
                (repo / path).write_text('current\n')
            if mode == 'linked-lessons':
                (repo / '.octo/LESSONS.md').unlink()
                (repo / '.octo').rmdir()
                external = base / 'external'
                external.mkdir()
                (external / 'LESSONS.md').write_text('external lessons must survive\n')
                (repo / '.octo').symlink_to(external, target_is_directory=True)
            git('add', '-A')
            git('commit', '-qm', 'current')
            if mode.startswith('sparse-'):
                git('sparse-checkout', 'init', '--cone' if mode == 'sparse-cone' else '--no-cone')
                git('sparse-checkout', 'set', 'visible' if mode == 'sparse-cone' else '/visible/')
            elif mode in ('skip-worktree', 'skip-assume'):
                git('update-index', '--skip-worktree', 'hidden/file.txt')
                if mode == 'skip-assume':
                    git('update-index', '--assume-unchanged', 'hidden/file.txt')
            elif mode.startswith('assume-'):
                git('update-index', '--assume-unchanged', 'hidden/file.txt')
                if mode == 'assume-edited':
                    (repo / 'hidden/file.txt').write_text('uncommitted user work\n')
                elif mode == 'assume-deleted':
                    (repo / 'hidden/file.txt').unlink()
                assert not git('status', '--porcelain=v1'), 'fixture did not hide local work'
            elif mode == 'protected-skip':
                git('update-index', '--skip-worktree', '.octo/LESSONS.md')
            elif mode == 'protected-assume':
                git('update-index', '--assume-unchanged', '.octo/LESSONS.md')
                (repo / '.octo/LESSONS.md').write_text('uncommitted lessons must survive\n')
            # Supply private recovery state for variants that require it. The
            # legacy backup recipe uses a shared /tmp filename, so do not run it.
            backup = base / 'backup'
            backup.mkdir()
            env['LESSONS_BACKUP_DIR'] = str(backup)
            for step in (2,):
                result = run(step)
                assert result.returncode == 0, (tree, mode, step, result.stderr)
                for line in result.stdout.splitlines():
                    if line.startswith(('ROLLBACK_PREVIEW_', 'ROLLBACK_TARGET_COMMIT=',
                                        'LESSONS_BACKUP_DIR=', 'LESSONS_PRESERVED=')):
                        name, value = line.split('=', 1)
                        env[name] = value
            before_tree = git('write-tree')
            before_flags = git('ls-files', '-v', '-z')
            hidden = repo / 'hidden/file.txt'
            before_hidden = hidden.read_bytes() if hidden.exists() else None
            before_head = git('rev-parse', 'HEAD')
            before_tags = git('tag', '-l')
            result = run(6)
            if mode in ('complete', 'protected-skip', 'protected-assume'):
                assert result.returncode == 0, (tree, mode, result.stderr)
                assert (repo / 'visible/file.txt').read_text() == 'checkpoint\n'
                assert (repo / 'hidden/file.txt').read_text() == 'checkpoint\n'
                expected_lessons = 'uncommitted lessons must survive\n' if mode == 'protected-assume' else 'current\n'
                assert (repo / '.octo/LESSONS.md').read_text() == expected_lessons
            else:
                diagnostic = 'protected lessons' if mode in ('linked-lessons', 'linked-file') else 'complete working tree'
                if result.returncode == 0 or diagnostic not in result.stderr:
                    if mode == 'linked-file' and result.returncode == 0:
                        assert (repo / '.octo/knowledge.md').read_text() == 'checkpoint\n', 'control did not restore the backing file'
                    failures.append((tree, mode, result.returncode, result.stderr))
                    continue
                assert git('write-tree') == before_tree, (tree, mode, 'index changed')
                assert git('ls-files', '-v', '-z') == before_flags, (tree, mode, 'index flags changed')
                assert (hidden.read_bytes() if hidden.exists() else None) == before_hidden, (tree, mode, 'hidden local work changed')
                assert (repo / 'visible/file.txt').read_text() == 'current\n'
                if mode == 'linked-lessons':
                    assert (repo / '.octo').is_symlink()
                    assert (external / 'LESSONS.md').read_text() == 'external lessons must survive\n'
                if mode == 'linked-file':
                    assert (repo / '.octo/LESSONS.md').is_symlink()
                    assert (repo / '.octo/knowledge.md').read_text() == 'current\n'
                if mode == 'skip-worktree':
                    assert (repo / 'hidden/file.txt').read_text() == 'current\n'
            assert git('rev-parse', 'HEAD') == before_head
            assert git('tag', '-l') == before_tags
            checks += 1
assert not failures, failures
print(f'{checks} production restore cases passed')
PY
then test_pass; else test_fail "rollback accepted a partial or linked protected tree"; fi
test_summary
)
group_status=$?
set -e
record_group rollback-tree-boundary "$group_status"

(( group_failures == 0 ))
