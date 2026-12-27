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

# Ship checkpoint provenance
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Execute the actual shipped-checkpoint recipe after source changes or Git failure.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping checkpoint provenance"
test_case "only the audited clean revision receives a shipped checkpoint"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
import itertools
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'skill-ship/SKILL.md'
    if not entry.is_file():
        failures.append(f'{tree}: missing Ship skill')
        continue
    section = entry.read_text().split('#### Step 1: Create Shipped Checkpoint and Update STATE.md', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    recipe = recipe.split('# Publish shipment state', 1)[0]
    archive_section = entry.read_text().split('### Phase 4: Archive Project State', 1)[1]
    archive_recipe = re.search(r'```bash\n(.*?)\n```', archive_section, re.S)[1]
    for strict in (False, True):
        for scenario, nested in itertools.product(('clean', 'missing head', 'missing root', 'advanced head',
                         'unstaged', 'staged', 'untracked', 'wrong root', 'tag exists',
                         'assume modified', 'assume deleted', 'skip modified',
                         'skip deleted', 'sparse config', 'submodule clean', 'submodule hidden',
                         'submodule nested hidden', 'submodule skip', 'submodule dirty',
                         'submodule clean parent context', 'submodule nested hidden parent context',
                         'concurrent commit', 'missing archive timestamp', 'empty archive timestamp',
                         'checkpoint clock failure', 'empty checkpoint clock',
                         'archive missing', 'archive parent link', 'archive directory link',
                         'archive state missing', 'archive state link', 'archive state fifo',
                         'archive state hard link', 'archive state empty', 'archive state invalid UTF-8',
                         'archive state NUL', 'archive state historical status only',
                         'archive state canonical status', 'nested project archive',
                         'archive project outside', 'archive project link',
                         'archive project submodule', 'archive project below submodule'), (False, True)):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                physical = Path(temporary) / 'physical'
                physical.mkdir()
                alias = Path(temporary) / 'aliased-temp'
                alias.symlink_to(physical, target_is_directory=True)
                project = alias / 'project'
                project.mkdir()
                env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
                env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                           ARCHIVE_TIMESTAMP='fixture', VALIDATION_FILE='validation.md')
                env.pop('ARCHIVE_PROJECT_DIR', None)
                env.pop('CHECKPOINT_TAG_OBJECT', None)

                def git(*args):
                    return subprocess.check_output(['git', *args], cwd=project, env=env,
                                                   stderr=subprocess.DEVNULL, text=True).strip()

                git('init', '-q', '-b', 'main')
                (project / '.gitignore').write_text('.octo/\ncompleted\n/linked-project\n')
                (project / 'source.txt').write_text('audited source\n')
                git('add', '.')
                git('commit', '-qm', 'audited revision')
                submodule_archive = scenario in ('archive project submodule', 'archive project below submodule')
                if scenario.startswith('submodule ') or submodule_archive:
                    child = Path(temporary) / 'child'
                    child.mkdir()
                    subprocess.run(['git', 'init', '-q', str(child)], env=env, check=True)
                    (child / 'child.txt').write_text('audited child\n')
                    if submodule_archive:
                        (child / '.gitignore').write_text('**/.octo/archive/\n')
                        state_project = child / 'nested app' if scenario.endswith('below submodule') else child
                        (state_project / '.octo').mkdir(parents=True)
                        (state_project / '.octo/STATE.md').write_text('status: delivery_pending\nphase: audit\n')
                    subprocess.run(['git', '-C', str(child), 'add', '.'], env=env, check=True)
                    subprocess.run(['git', '-C', str(child), 'commit', '-qm', 'child'], env=env, check=True)
                    git('-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', str(child), 'sub')
                    if scenario.startswith('submodule nested hidden'):
                        git('-C', 'sub', '-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', str(child), 'nested')
                        git('-C', 'sub', 'commit', '-qam', 'nested child')
                    git('add', '.')
                    git('commit', '-qm', 'audited submodules')
                audited = git('rev-parse', 'HEAD')
                env.update(AUDIT_HEAD=audited, AUDIT_REPO=git('rev-parse', '--show-toplevel'))
                (project / '.octo').mkdir()
                (project / '.octo/STATE.md').write_text('status: delivery_pending\n')
                archive_parent = project / '.octo/archive'
                archive = archive_parent / 'fixture'
                archived_state = archive / 'STATE.md'
                if submodule_archive or scenario in ('nested project archive', 'archive project outside', 'archive project link'):
                    if submodule_archive:
                        archive_project = project / 'sub' / state_project.relative_to(child)
                    else:
                        archive_project = (Path(temporary) / 'external-project' if scenario == 'archive project outside'
                                           else project / 'packages' / 'nested app')
                        (archive_project / '.octo').mkdir(parents=True)
                        (archive_project / '.octo/STATE.md').write_text('status: delivery_pending\n')
                    archive_result = subprocess.run(['bash', '-eu', '-c', archive_recipe], cwd=archive_project,
                                                    env=env, capture_output=True, text=True, check=True, timeout=10)
                    archive_fields = dict(line.split('=', 1) for line in archive_result.stdout.splitlines())
                    assert archive_fields['ARCHIVE_PROJECT_DIR'] == str(archive_project.resolve()), archive_result
                    assert (archive_project / archive_fields['ARCHIVE_DIR'] / 'STATE.md').is_file(), archive_result
                    env.update(archive_fields)
                    if submodule_archive:
                        child_state = archive_project / '.octo/STATE.md'
                        audited_state = child_state.read_bytes()
                        archived_state = archive_project / archive_fields['ARCHIVE_DIR'] / 'STATE.md'
                        archived_state.write_text('status: delivery_pending\nphase: deliver\n')
                        archive_before = archived_state.read_bytes()
                        assert git('status', '--porcelain=v1', '--ignore-submodules=none') == ''
                    if scenario == 'archive project link':
                        linked_project = project / 'linked-project'
                        linked_project.symlink_to(archive_project.resolve(), target_is_directory=True)
                        env['ARCHIVE_PROJECT_DIR'] = str(project.resolve() / linked_project.name)
                elif scenario != 'archive missing':
                    archive.mkdir(parents=True)
                    if scenario == 'archive state link':
                        archived_state.symlink_to(project / '.octo/STATE.md')
                    elif scenario == 'archive state fifo':
                        os.mkfifo(archived_state)
                    elif scenario == 'archive state hard link':
                        os.link(project / '.octo/STATE.md', archived_state)
                    elif scenario == 'archive state invalid UTF-8':
                        archived_state.write_bytes(b'status: delivery_pending\n\n## History\n\xff\n')
                    elif scenario == 'archive state NUL':
                        archived_state.write_bytes(b'status: delivery_pending\x00\n')
                    elif scenario == 'archive state historical status only':
                        archived_state.write_text('# State\n\n## History\nstatus: delivery_pending\n')
                    elif scenario == 'archive state canonical status':
                        archived_state.write_text('# State\n\n**Status:** delivery_pending\n'
                                                  '\n## History\nEarlier checkpoint: déjà vu\n',
                                                  encoding='utf-8')
                    elif scenario != 'archive state missing':
                        archived_state.write_text('' if scenario == 'archive state empty'
                                                  else 'status: delivery_pending\n')
                    if scenario == 'archive parent link':
                        outside = Path(temporary) / 'external-archives'
                        archive_parent.rename(outside)
                        archive_parent.symlink_to(outside, target_is_directory=True)
                    elif scenario == 'archive directory link':
                        outside = Path(temporary) / 'external-archive'
                        archive.rename(outside)
                        archive.symlink_to(outside, target_is_directory=True)
                if scenario == 'missing head':
                    env.pop('AUDIT_HEAD')
                elif scenario == 'missing root':
                    env.pop('AUDIT_REPO')
                elif scenario in ('advanced head', 'unstaged', 'staged'):
                    (project / 'source.txt').write_text('unreviewed source\n')
                    if scenario != 'unstaged':
                        git('add', 'source.txt')
                    if scenario == 'advanced head':
                        git('commit', '-qm', 'unaudited revision')
                elif scenario == 'untracked':
                    (project / 'new-source.txt').write_text('unreviewed new source\n')
                elif scenario == 'missing archive timestamp':
                    env.pop('ARCHIVE_TIMESTAMP')
                elif scenario == 'empty archive timestamp':
                    env['ARCHIVE_TIMESTAMP'] = ''
                elif scenario == 'wrong root':
                    env['AUDIT_REPO'] = str(Path(temporary) / 'different-checkout')
                elif scenario == 'tag exists':
                    git('tag', '-a', 'octo-checkpoint-shipped-fixture', '-m', 'existing checkpoint')
                elif scenario.startswith(('assume ', 'skip ')):
                    flag = '--assume-unchanged' if scenario.startswith('assume ') else '--skip-worktree'
                    git('update-index', flag, 'source.txt')
                    if scenario.endswith('deleted'):
                        (project / 'source.txt').unlink()
                    else:
                        (project / 'source.txt').write_text('hidden unreviewed source\n')
                    assert git('status', '--porcelain=v1') == ''
                elif scenario == 'sparse config':
                    git('config', 'core.sparseCheckout', 'true')
                if scenario.startswith('submodule ') and not scenario.startswith('submodule clean'):
                    sub = 'sub/nested' if scenario.startswith('submodule nested hidden') else 'sub'
                    if scenario != 'submodule dirty':
                        flag = '--skip-worktree' if scenario == 'submodule skip' else '--assume-unchanged'
                        git('-C', sub, 'update-index', flag, 'child.txt')
                    (project / sub / 'child.txt').write_text('unaudited child\n')
                    if scenario != 'submodule dirty':
                        assert git('status', '--porcelain=v1', '--ignore-submodules=none') == ''
                before_head = git('rev-parse', 'HEAD')
                before_index = git('write-tree')
                before_flags = git('ls-files', '-v')
                before_status = git('status', '--porcelain=v1')
                before_tags = git('show-ref', '--tags') if scenario == 'tag exists' else ''
                invocation_directory = project / 'nested' if nested else project
                invocation_directory.mkdir(exist_ok=True)
                command = ['bash', '-eu' if strict else '-c']
                if strict:
                    command.append('-c')
                if scenario == 'concurrent commit':
                    real_git = subprocess.check_output(['which', 'git'], text=True).strip()
                    wrapper_dir = Path(temporary) / 'bin'
                    wrapper_dir.mkdir()
                    wrapper = wrapper_dir / 'git'
                    wrapper.write_text('#!/usr/bin/env bash\n'
                                       'if [[ "$*" == *"status --porcelain=v1"* && ! -e "$RACE_MARKER" ]]; then\n'
                                       '  touch "$RACE_MARKER"\n'
                                       '  "$CHECKPOINT_TEST_GIT" -C "$AUDIT_REPO" commit --allow-empty -qm concurrent || exit 1\n'
                                       'fi\nexec "$CHECKPOINT_TEST_GIT" "$@"\n')
                    wrapper.chmod(0o755)
                    env.update(CHECKPOINT_TEST_GIT=real_git, RACE_MARKER=str(Path(temporary) / 'raced'),
                               PATH=str(wrapper_dir) + os.pathsep + env['PATH'])
                clock = {
                    'checkpoint clock failure': "date() { printf '%s\\n' 'partial date'; return 7; }\n",
                    'empty checkpoint clock': 'date() { return 0; }\n',
                }.get(scenario, '')
                recipe_env = env.copy()
                if scenario.endswith('parent context'):
                    recipe_env.update(GIT_DIR=git('rev-parse', '--absolute-git-dir'),
                                      GIT_WORK_TREE=str(project.resolve()),
                                      GIT_INDEX_FILE=str(project.resolve() / '.git/index'))
                result = subprocess.run(command + [clock + recipe + '\nprintf done > completed'],
                                        cwd=invocation_directory, env=recipe_env, capture_output=True,
                                        text=True, timeout=10)
                accepted = scenario in ('clean', 'submodule clean', 'submodule clean parent context', 'nested project archive',
                                        'archive state canonical status')
                valid = ((result.returncode == 0) == accepted
                         and (invocation_directory / 'completed').exists() == accepted
                         and (git('rev-parse', 'HEAD') != before_head if scenario == 'concurrent commit'
                              else git('rev-parse', 'HEAD') == before_head)
                         and git('write-tree') == before_index
                         and git('ls-files', '-v') == before_flags
                         and git('status', '--porcelain=v1') == before_status)
                if accepted:
                    checkpoint = 'octo-checkpoint-shipped-' + env['ARCHIVE_TIMESTAMP']
                    valid = valid and git('rev-parse', checkpoint + '^{}') == audited
                elif scenario.startswith('archive '):
                    valid = (valid and git('tag') == '' and 'Checkpoint pending:' in result.stderr
                             and 'state archive' in result.stderr and 'Checkpoint created:' not in result.stdout)
                    if submodule_archive:
                        valid = (valid and 'different Git checkout' in result.stderr
                                 and child_state.read_bytes() == audited_state
                                 and archived_state.read_bytes() == archive_before)
                elif scenario == 'tag exists':
                    valid = valid and git('show-ref', '--tags') == before_tags
                elif scenario == 'submodule nested hidden parent context':
                    valid = (valid and git('tag') == ''
                             and 'assume-unchanged exclusions' in result.stderr)
                else:
                    valid = valid and git('tag') == ''
                if not valid:
                    failures.append(f'{tree}: {scenario}, nested={nested}, strict={strict}, exit={result.returncode}')
                checked += 1
print(f'{checked - len(failures)}/{checked} actual checkpoint controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "checkpoint accepted unaudited source or continued after failure"; fi
test_case "shipment state follows the checkpoint and a saved checkpoint can be retried"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_FINALIZATION'
from pathlib import Path
import itertools
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
ready = '**Current Phase:** 4\n**Status:** ready\n'
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'skill-ship/SKILL.md'
    if not entry.is_file():
        failures.append(f'{tree}: missing Ship skill')
        continue
    archive_section, finalization = entry.read_text().split('### Phase 5: Create Delivery Summary', 1)
    archive_section = archive_section.split('### Phase 4: Archive Project State', 1)[1]
    archive_recipe = re.search(r'```bash\n(.*?)\n```', archive_section, re.S)[1]
    steps, metrics_section = re.split(r'^#### Step \d+: Count Metrics$', finalization, maxsplit=1, flags=re.M)
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', steps, re.S))
    metrics_recipe = re.search(r'```bash\n(.*?)\n```', metrics_section, re.S)[1]
    scenarios = ['success', 'archive missing', 'tag collision', 'changed source',
                 'retry', 'stale checkpoint object', 'tracked state retry', 'tracked state retry CRLF',
                 'tracked state retry CRLF under LF checkout rules', 'tracked state retry binary rules',
                 'tracked state retry CRLF before auto text rules',
                 'tracked state retry with literal pathspecs', 'tracked state retry with shorter filter',
                 'tracked state retry with Latin-1 smudge filter',
                 'tracked state retry with failed smudge filter',
                 'tracked state retry with ignored mode', 'exact archive with failed smudge filter',
                 'tracked archive changed before checkpoint', 'tracked binary archive changed before checkpoint',
                 'tracked literal pathspec archive changed before checkpoint',
                 'tracked shorter filter archive changed before checkpoint', 'CR-only archived status']
    # Root can read a 000-mode file, so it cannot exercise an access denial.
    if os.geteuid() != 0:
        scenarios.append('archive unreadable')
    for scenario, strict, nested in itertools.product(scenarios, (False, True), (False, True)):
        tracked_retry = scenario.startswith('tracked state retry')
        changed_archive = scenario.endswith('archive changed before checkpoint')
        legacy_crlf = scenario.endswith('before auto text rules')
        filtered = 'shorter filter' in scenario
        latin1_smudge = 'Latin-1 smudge filter' in scenario
        failed_smudge = scenario.endswith('failed smudge filter')
        ignored_mode = scenario.endswith('ignored mode')
        checkpoint_succeeds = scenario in ('success', 'exact archive with failed smudge filter')
        cr_only = scenario == 'CR-only archived status'
        original_state = ready + ('Audit note ' + 'x' * 64 + '\n' if filtered else '')
        if latin1_smudge:
            original_state += 'Audit note: café\n'
        if cr_only:
            original_state = original_state.replace('\n', '\r')
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            checkout = Path(temporary)
            project = checkout / 'nested [project]' if nested else checkout
            project.mkdir(exist_ok=True)
            state = project / '.octo/STATE.md'
            state.parent.mkdir()
            state.write_bytes(original_state.encode())
            (state.parent / 'ISSUES.md').write_text('- [x] Resolved\n- [ ] Pending\n')
            (state.parent / 'LESSONS.md').write_text('## First\n\n## Second\n')
            if nested:
                root_state = checkout / '.octo'
                root_state.mkdir()
                (root_state / 'ISSUES.md').write_text('- [x] Unrelated\n- [x] Also unrelated\n')
                (root_state / 'LESSONS.md').write_text('## Unrelated\n')
            (checkout / '.gitignore').write_text('.octo/\n')
            env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
            env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                       GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                       GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                       VALIDATION_FILE='validation.md')
            env.pop('CHECKPOINT_TAG_OBJECT', None)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=checkout, env=env, text=True).strip()

            def run(shell, directory=checkout):
                return subprocess.run(['bash', *(['-eu'] if strict else []), '-c', shell],
                                      cwd=directory, env=env, text=True, capture_output=True, timeout=10)

            git('init', '-q', '-b', 'main')
            git('add', '.gitignore')
            if 'CRLF' in scenario:
                state.write_bytes(ready.replace('\n', '\r\n').encode())
                if not legacy_crlf:
                    eol = 'lf' if scenario.endswith('LF checkout rules') else 'crlf'
                    (checkout / '.gitattributes').write_text(f'STATE.md text eol={eol}\n')
                    git('add', '.gitattributes')
            elif 'binary' in scenario:
                (checkout / '.gitattributes').write_text('STATE.md -text\n')
                git('add', '.gitattributes')
            elif filtered:
                size = len(original_state.encode()) - original_state.count('\n')
                (checkout / '.gitattributes').write_text('STATE.md filter=short-state -text\n')
                git('config', 'filter.short-state.smudge', f'head -c {size}')
                git('add', '.gitattributes')
            elif latin1_smudge:
                (checkout / '.gitattributes').write_text('STATE.md filter=latin-state -text\n')
                transcode = 'import sys; sys.stdout.buffer.write(sys.stdin.buffer.read().decode().encode("latin-1"))'
                git('config', 'filter.latin-state.smudge', shlex.join([sys.executable, '-c', transcode]))
                git('add', '.gitattributes')
            elif failed_smudge:
                (checkout / '.gitattributes').write_text('STATE.md filter=state -text\n')
                git('config', 'filter.state.clean', 'cat')
                git('config', 'filter.state.smudge', 'cat')
                git('config', 'filter.state.required', 'true')
                git('add', '.gitattributes')
            if tracked_retry or changed_archive or failed_smudge:
                git('add', '-f', str(state.relative_to(checkout)))
            git('commit', '-qm', 'audited revision')
            if ignored_mode:
                assert not state.stat().st_mode & 0o100
                git('config', 'core.filemode', 'false')
                state.chmod(0o755)
                assert not git('status', '--porcelain')
            if legacy_crlf:
                (checkout / '.gitattributes').write_text('STATE.md text=auto\n')
                git('add', '.gitattributes')
                git('commit', '-qm', 'apply text attributes to future changes')
                blob = git('rev-parse', f'HEAD:{state.relative_to(checkout)}')
                assert blob == git('hash-object', '--no-filters', str(state))
                assert blob != git('hash-object', '--path', str(state.relative_to(checkout)), str(state))
            if latin1_smudge:
                filtered_state = subprocess.check_output(
                    ['git', 'cat-file', '--filters', f'HEAD:{state.relative_to(checkout)}'],
                    cwd=checkout, env=env)
                assert filtered_state == original_state.encode('latin-1')
                assert state.read_bytes() == original_state.encode('utf-8')
                assert not git('status', '--porcelain')
            if 'CRLF' in scenario:
                assert b'\r\n' in state.read_bytes()
                assert not git('status', '--porcelain')
            env.update(AUDIT_HEAD=git('rev-parse', 'HEAD'), AUDIT_REPO=git('rev-parse', '--show-toplevel'))
            archive = run(archive_recipe, project)
            assert archive.returncode == 0, archive.stderr
            env.update(line.split('=', 1) for line in archive.stdout.splitlines())
            if 'literal pathspec' in scenario:
                env['GIT_LITERAL_PATHSPECS'] = '1'
            tag = 'octo-checkpoint-shipped-' + env['ARCHIVE_TIMESTAMP']
            if scenario == 'archive missing':
                shutil.rmtree(project / env['ARCHIVE_DIR'])
            elif scenario == 'archive unreadable':
                archived_state = project / env['ARCHIVE_DIR'] / 'STATE.md'
                archived_state.chmod(0)
                assert not os.access(archived_state, os.R_OK), archived_state
            elif scenario == 'tag collision':
                git('tag', '-a', tag, '-m', 'existing unrelated checkpoint')
            elif scenario == 'stale checkpoint object':
                previous = 'octo-checkpoint-shipped-previous'
                git('tag', '-a', previous, '-m', 'previous checkpoint')
                env['CHECKPOINT_TAG_OBJECT'] = git('rev-parse', f'refs/tags/{previous}^{{tag}}')
            elif scenario == 'changed source':
                (checkout / 'unreviewed').write_text('changed after audit\n')
            elif scenario == 'retry':
                state.unlink()
            elif failed_smudge and checkpoint_succeeds:
                git('config', 'filter.state.smudge', 'false')
                assert not git('status', '--porcelain')
            elif changed_archive:
                archived_state = project / env['ARCHIVE_DIR'] / 'STATE.md'
                original = archived_state.read_bytes()
                if 'binary' in scenario:
                    altered = original.replace(b'\n', b'\r\n')
                elif filtered:
                    altered = original + b'additional notes\n'
                else:
                    altered = original.replace(b'Phase:** 4', b'Phase:** 5')
                assert original != altered
                archived_state.write_bytes(altered)
                assert not git('status', '--porcelain')
            tags_before = git('tag', '--format=%(objectname) %(refname)')
            if tracked_retry:
                assert recipe.count('os.fsync(state)') == 1
                result = run(recipe.replace('os.fsync(state)', "raise OSError('injected directory sync failure')"))
            else:
                result = run(recipe)
            valid = (result.returncode == 0) == checkpoint_succeeds
            if scenario == 'archive unreadable':
                valid = valid and 'cannot verify state archive' in result.stderr
            if cr_only:
                valid = valid and 'archived STATE.md has no current status field' in result.stderr
            if changed_archive:
                valid = (valid and 'tracked state differs from the audited shipment update' in result.stderr
                         and archived_state.read_bytes() == altered)
            if scenario == 'stale checkpoint object':
                valid = valid and 'the saved checkpoint does not match this audited shipment' in result.stderr
            if scenario == 'retry':
                saved = re.search(r'^CHECKPOINT_TAG_OBJECT=(\S+)$', result.stdout, re.M)
                valid = valid and saved is not None and not state.exists()
                if saved:
                    valid = valid and saved[1] == git('rev-parse', f'refs/tags/{tag}^{{tag}}')
                    state.write_text(ready)
                    env['CHECKPOINT_TAG_OBJECT'] = env['AUDIT_HEAD']
                    different_object = run(recipe)
                    valid = valid and different_object.returncode != 0 and state.read_text() == ready
                    env['CHECKPOINT_TAG_OBJECT'] = saved[1]
                    retried = run(recipe)
                    repeated = run(recipe)
                    valid = valid and retried.returncode == repeated.returncode == 0
                    valid = valid and git('rev-parse', f'refs/tags/{tag}^{{tag}}') == saved[1]
            if tracked_retry:
                saved = re.search(r'^CHECKPOINT_TAG_OBJECT=(\S+)$', result.stdout, re.M)
                published = state.read_bytes()
                valid = (valid and saved is not None and b'**Status:** shipped' in published
                         and 'injected directory sync failure' in result.stderr)
                if saved:
                    env['CHECKPOINT_TAG_OBJECT'] = saved[1]
                    # An unrelated edit, a staged state, a changed mode or a
                    # different payload must stop the retry without a rewrite.
                    unrelated = checkout / 'unreviewed'
                    unrelated.write_text('changed after audit\n')
                    valid = valid and run(recipe).returncode != 0 and state.read_bytes() == published
                    unrelated.unlink()
                    relative = str(state.relative_to(checkout))
                    git('add', '-f', relative)
                    valid = valid and run(recipe).returncode != 0 and state.read_bytes() == published
                    git('restore', '--staged', relative)
                    if not ignored_mode:
                        original_mode = state.stat().st_mode & 0o777
                        state.chmod(original_mode | 0o100)
                        valid = (valid and run(recipe).returncode != 0
                                 and state.stat().st_mode & 0o777 == original_mode | 0o100)
                        state.chmod(original_mode)
                    changed = published + b'separate local edit\n'
                    state.write_bytes(changed)
                    valid = valid and run(recipe).returncode != 0 and state.read_bytes() == changed
                    state.write_bytes(published)
                    env['VALIDATION_FILE'] = 'different-validation.md'
                    valid = valid and run(recipe).returncode != 0 and state.read_bytes() == published
                    env['VALIDATION_FILE'] = 'validation.md'
                    archived_state = project / env['ARCHIVE_DIR'] / 'STATE.md'
                    original_bytes = archived_state.read_bytes()
                    edited_archive = original_bytes.replace(b'Phase:** 4', b'Phase:** 5')
                    assert edited_archive != original_bytes
                    archived_state.write_bytes(edited_archive)
                    archive_only_retry = run(recipe)
                    valid = (valid and archive_only_retry.returncode != 0
                             and 'tracked state differs from the audited shipment update' in archive_only_retry.stderr
                             and state.read_bytes() == published
                             and archived_state.read_bytes() == edited_archive)
                    archived_state.write_bytes(original_bytes)
                    if filtered:
                        archived_state.write_bytes(original_bytes + b'additional notes\n')
                        extra_archive = run(recipe)
                        valid = (valid and extra_archive.returncode != 0
                                 and 'tracked state differs from the audited shipment update' in extra_archive.stderr
                                 and state.read_bytes() == published)
                        archived_state.write_bytes(original_bytes)
                    if scenario.endswith('LF checkout rules'):
                        # Matching archive and published edits must not turn
                        # an unrelated text change into an accepted retry.
                        edited_state = published.replace(b'Phase:** 4', b'Phase:** 5')
                        archived_state.write_bytes(edited_archive)
                        state.write_bytes(edited_state)
                        valid = valid and run(recipe).returncode != 0 and state.read_bytes() == edited_state
                        archived_state.write_bytes(original_bytes)
                        state.write_bytes(published)
                    if scenario.endswith('binary rules'):
                        archived_state = project / env['ARCHIVE_DIR'] / 'STATE.md'
                        original_bytes = archived_state.read_bytes()
                        changed = published.replace(b'\n', b'\r\n', original_bytes.count(b'\n'))
                        archived_state.write_bytes(original_bytes.replace(b'\n', b'\r\n'))
                        state.write_bytes(changed)
                        valid = valid and run(recipe).returncode != 0 and state.read_bytes() == changed
                        archived_state.write_bytes(original_bytes)
                        state.write_bytes(published)
                    if failed_smudge:
                        git('config', 'filter.state.smudge', 'false')
                    retried = run(recipe)
                    repeated = run(recipe)
                    valid = valid and retried.returncode == repeated.returncode == 0
                    valid = valid and state.read_bytes() == published
                    valid = valid and git('rev-parse', f'refs/tags/{tag}^{{tag}}') == saved[1]
                    if ignored_mode:
                        valid = valid and state.stat().st_mode & 0o777 == 0o755
            if tracked_retry or checkpoint_succeeds or scenario == 'retry':
                updated = state.read_text() if state.exists() else ''
                valid = valid and git('tag') == tag
                valid = valid and git('rev-parse', f'refs/tags/{tag}^{{commit}}') == env['AUDIT_HEAD']
                valid = valid and '**Status:** shipped\n' in updated
                valid = valid and updated.count('- **Event:** Project shipped\n') == 1
                valid = valid and (project / env['ARCHIVE_DIR'] / 'STATE.md').read_text() == original_state
                if not nested:
                    env.pop('ARCHIVE_PROJECT_DIR')
                metrics = run(metrics_recipe)
                valid = valid and metrics.returncode == 0
                valid = valid and metrics.stdout == 'Issues resolved: 1\nLessons captured: 2\n'
                (state.parent / 'ISSUES.md').write_text(
                    '## Open Issues\n'
                    '| ISS-20261225-001 | high | logic-error | Pending | 2026-12-25 | Deliver |\n'
                    '\n## Resolved Issues\n'
                    '| ID | Severity | Category | Description | Created | Resolved | Resolution |\n'
                    '|----|----------|----------|-------------|---------|----------|------------|\n'
                    '| <!-- Resolved issues moved here --> |\n'
                    '### First phase\n'
                    '| ISS-20261225-002 | high | logic-error | Fixed | 2026-12-25 | 2026-12-25 | Verified |\n'
                    '#### Follow-up\n'
                    '- [x] Ignore legacy entries when canonical rows exist\n'
                    '| ISS-20261225-1000 | low | ux | Fixed | 2026-12-25 | 2026-12-25 | Verified |\n'
                    '\n## Notes\n'
                    '- [x] Unrelated checklist entry\n'
                    '| ISS-20261225-003 | Reference only |\n'
                )
                table_metrics = run(metrics_recipe)
                valid = valid and table_metrics.returncode == 0
                valid = valid and table_metrics.stdout == 'Issues resolved: 2\nLessons captured: 2\n'
                (state.parent / 'ISSUES.md').write_text(
                    '## Open Issues\n- [ ] Pending\n'
                    '\n## Resolved Issues\n### Earlier phase\n- [x] Earlier resolved item\n'
                    '\n# Notes\n### References\n- [x] Unrelated checklist entry\n'
                )
                legacy_metrics = run(metrics_recipe)
                valid = valid and legacy_metrics.returncode == 0
                valid = valid and legacy_metrics.stdout == 'Issues resolved: 1\nLessons captured: 2\n'
                (state.parent / 'ISSUES.md').write_text('- [ ] Pending\n')
                (state.parent / 'LESSONS.md').unlink()
                empty_metrics = run(metrics_recipe)
                valid = valid and empty_metrics.returncode == 0
                valid = valid and empty_metrics.stdout == 'Issues resolved: 0\nLessons captured: 0\n'
            else:
                valid = valid and state.read_bytes() == original_state.encode()
                valid = valid and git('tag', '--format=%(objectname) %(refname)') == tags_before
            if not valid:
                failures.append(f'{tree}: {scenario}, nested={nested}, strict={strict}, exit={result.returncode}')
            checked += 1
print(f'{checked - len(failures)}/{checked} shipment finalization controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_FINALIZATION
then test_pass; else test_fail "shipment state changed before the checkpoint or retry failed"; fi
test_summary
)
group_status=$?
set -e
record_group ship-checkpoint-provenance "$group_status"

# Ship archive boundary
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Execute the shipped archive recipe against redirected and nonregular paths.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping archive boundary"
test_case "archive copies remain private and inside the project state directory"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import resource
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
controls = 0
names = ('STATE.md', 'PROJECT.md', 'ROADMAP.md', 'ISSUES.md')
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'skill-ship/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('### Phase 4: Archive Project State', 1)[1].split('### Phase 5:', 1)[0]
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', section, re.S))
    scenarios = ('ordinary', 'repeat', 'parent link', 'archive link', 'fifo', 'directory',
                 'missing state', 'copy failure',
                 'missing optional', *('link ' + name for name in names), 'hard link')
    for scenario in scenarios:
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            directory = Path(temporary)
            project = directory / 'project'
            state = project / '.octo'
            state.mkdir(parents=True)
            outside = directory / 'outside'
            outside.mkdir()
            victim = outside / 'private'
            victim.write_text('outside private sentinel\n')
            for name in names:
                (state / name).write_text(name + '\n')
                (state / name).chmod(0o600)
            (state / 'LESSONS.md').write_text('lessons stay in place\n')
            if scenario.startswith('link '):
                target = state / scenario[5:]
                target.unlink()
                target.symlink_to(victim)
            elif scenario == 'hard link':
                (state / 'PROJECT.md').unlink()
                os.link(victim, state / 'PROJECT.md')
            elif scenario in ('fifo', 'directory'):
                (state / 'PROJECT.md').unlink()
                if scenario == 'fifo':
                    os.mkfifo(state / 'PROJECT.md')
                else:
                    (state / 'PROJECT.md').mkdir()
            elif scenario == 'parent link':
                state.rename(outside / 'state')
                state.symlink_to(outside / 'state', target_is_directory=True)
            elif scenario == 'archive link':
                (state / 'archive').symlink_to(outside, target_is_directory=True)
            elif scenario == 'missing optional':
                (state / 'ROADMAP.md').unlink()
            elif scenario == 'missing state':
                (state / 'STATE.md').unlink()
            elif scenario == 'copy failure':
                (state / 'PROJECT.md').write_text('large state\n' * 2048)
            expected = scenario in ('ordinary', 'repeat', 'missing optional')
            valid = True
            for attempt in range(2 if scenario == 'repeat' else 1):
                try:
                    result = subprocess.run(['bash', '-c', recipe], cwd=project,
                                            capture_output=True, text=True, timeout=5,
                                            preexec_fn=(lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (1024, 1024)))
                                            if scenario == 'copy failure' else None)
                except subprocess.TimeoutExpired:
                    valid = False
                    break
                valid = valid and ((result.returncode == 0) == expected)
            if expected:
                archives = list((state / 'archive').iterdir())
                valid = valid and len(archives) == (2 if scenario == 'repeat' else 1)
                for archive in archives:
                    valid = valid and archive.is_dir() and archive.stat().st_mode & 0o077 == 0
                    for name in names:
                        target = archive / name
                        if scenario == 'missing optional' and name == 'ROADMAP.md':
                            valid = valid and not target.exists()
                        else:
                            valid = valid and target.read_text() == name + '\n' and target.stat().st_mode & 0o077 == 0
                    valid = valid and not (archive / 'LESSONS.md').exists()
            # No linked private bytes may appear anywhere in the project archive.
            if not state.is_symlink() and not (state / 'archive').is_symlink():
                valid = valid and all(b'outside private sentinel' not in p.read_bytes()
                                      for p in (state / 'archive').rglob('*') if p.is_file() and not p.is_symlink())
            valid = valid and victim.read_text() == 'outside private sentinel\n'
            valid = valid and sorted(p.name for p in outside.iterdir()) == (['private', 'state'] if scenario == 'parent link' else ['private'])
            if not valid:
                failures.append(f'{tree}: {scenario}: archive boundary failed')
            controls += 1
print(f'{controls - len(failures)}/{controls} shipping archive controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then
    test_pass
else
    test_fail "shipping archive boundary controls failed"
fi
test_summary
)
group_status=$?
set -e
record_group ship-archive-boundary "$group_status"

# Ship lessons boundary
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Execute shipped lesson recipes against ordinary and redirected paths.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping lessons boundary"
test_case "lessons stay inside a real project state directory"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
controls = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'skill-ship/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('#### Step 2: Append to LESSONS.md', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('existing', 'new', 'leaf link', 'dangling link', 'parent link',
                     'directory', 'fifo', 'hard link'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            directory = Path(temporary)
            project = directory / 'project'
            project.mkdir()
            state = project / '.octo'
            outside = directory / 'outside'
            outside.mkdir()
            victim = outside / 'LESSONS.md'
            victim.write_text('outside sentinel\n')
            state.mkdir()
            target = state / 'LESSONS.md'
            if scenario == 'existing':
                target.write_text('old lessons\n')
                target.chmod(0o600)
            elif scenario == 'hard link':
                os.link(victim, target)
            elif scenario == 'leaf link':
                target.symlink_to(victim)
            elif scenario == 'dangling link':
                target.symlink_to(outside / 'missing')
            elif scenario == 'parent link':
                state.rmdir()
                state.symlink_to(outside, target_is_directory=True)
            elif scenario == 'directory':
                target.mkdir()
            elif scenario == 'fifo':
                os.mkfifo(target)
            marker = project / 'executed'
            payload = 'literal $(touch executed) `touch executed`\nsecond line'
            environment = dict(os.environ, USER_WHAT_WENT_WELL=payload,
                               USER_WHAT_COULD_IMPROVE='improve', USER_KEY_LEARNINGS='learn')
            try:
                result = subprocess.run(['bash', '-c', recipe], cwd=project, env=environment,
                                        capture_output=True, text=True, timeout=5)
            except subprocess.TimeoutExpired:
                failures.append(f'{tree}: {scenario}: recipe blocked on the target')
                controls += 1
                continue
            safe = scenario in ('existing', 'new')
            valid = ((result.returncode == 0) == safe and
                     victim.read_text() == 'outside sentinel\n' and
                     not (outside / 'missing').exists() and not marker.exists())
            if safe:
                content = target.read_text()
                valid = (valid and payload in content and '### Key Learnings\n- learn' in content
                         and target.stat().st_mode & 0o777 == 0o600)
                if scenario == 'existing':
                    valid = valid and content.startswith('old lessons\n')
            if not valid:
                failures.append(f'{tree}: {scenario}: exit={result.returncode} {result.stderr}')
            controls += 1
print(f'{controls - len(failures)}/{controls} shipping lessons controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then
    test_pass
else
    test_fail "shipping lessons boundary controls failed"
fi
test_summary
)
group_status=$?
set -e
record_group ship-lessons-boundary "$group_status"

# Ship state boundary
set +e
(
prepare_group 4 || exit 1
set +uo pipefail
# Exercise the actual delivery-state update against redirected and special files.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping state boundary"
test_case "shipment history writes only a regular unlinked project state file"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SHIP_STATE_CONTROLS'
import os
from pathlib import Path
import re
import resource
import signal
import struct
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
controls = 0
original = (root / 'config/templates/STATE.md.template').read_text().replace('{{STATUS}}', 'ready')
original = original.replace('**Phase:** {{CURRENT_PHASE}}', '**Current Phase:** 4')
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'skill-ship/SKILL.md'
    if not entry.exists():
        if tree != 'codex-skills':
            failures.append(f'{tree}: missing skill-ship entry')
            controls += 1
        continue
    section = entry.read_text().split('# Publish shipment state', 1)[1]
    recipe = 'python3 -I - ' + section.split('python3 -I - ', 1)[1].split('\nPY_STATE\n', 1)[0] + '\nPY_STATE'
    reader_section = entry.read_text().split('#### Step 2: Read STATE.md Status', 1)[1]
    reader = re.search(r'```bash\n(.*?)\n```', reader_section, re.S)[1]
    for scenario in ('regular', 'other group', 'ownership failure', 'metadata failure', 'acl', 'inherited acl', 'private preparation', 'permission race', 'partial write', 'legacy status', 'historical status', 'historical legacy status',
                     'historical status only', 'dual status legacy first', 'dual status canonical first',
                     'retry', 'directory sync', 'directory sync failure', 'directory sync retry',
                     'file sync failure', 'publication sync failure',
                     'missing status', 'missing state', 'missing archive', 'missing validation',
                     'parent link', 'leaf link', 'dangling link', 'hard link', 'directory', 'fifo'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            directory = Path(temporary)
            project = directory / 'project'
            project.mkdir()
            state = project / '.octo'
            state.mkdir()
            outside = directory / 'outside'
            outside.mkdir()
            victim = outside / 'STATE.md'
            victim.write_text(original)
            target = state / 'STATE.md'
            if scenario == 'parent link':
                state.rmdir()
                state.symlink_to(outside, target_is_directory=True)
            elif scenario == 'leaf link':
                target.symlink_to(victim)
            elif scenario == 'dangling link':
                target.symlink_to(outside / 'missing')
            elif scenario == 'hard link':
                os.link(victim, target)
            elif scenario == 'directory':
                target.mkdir()
            elif scenario == 'fifo':
                os.mkfifo(target)
            elif scenario != 'missing state':
                target.write_text(original)
                target.chmod(0o600)
            before = original
            if scenario == 'legacy status':
                before = original.replace('**Status:** ready', 'status: complete')
                target.write_text(before)
            elif scenario.startswith('dual status'):
                statuses = ('status: complete\n**Status:** ready' if scenario.endswith('legacy first')
                            else '**Status:** ready\nstatus: complete')
                before = original.replace('**Status:** ready', statuses)
                target.write_text(before)
            elif scenario == 'missing status':
                before = original.replace('**Status:** ready', 'Other field: keep')
                target.write_text(before)
            elif scenario.startswith('historical'):
                if scenario == 'historical status only':
                    before = original.replace('**Status:** ready', 'Other field: keep')
                historical = ('status: complete' if scenario == 'historical legacy status'
                              else '**Status:** ready')
                before += '\n## History - previous shipment\n\n' + historical + '\n'
                target.write_text(before)
            if scenario == 'other group':
                groups = sorted(set(os.getgroups()) - {os.getegid()})
                if not groups:
                    print(f'{tree}: alternate-group control unavailable for this account')
                    continue
                os.chown(target, -1, groups[0])
                target.chmod(0o640)
            if scenario == 'permission race':
                target.chmod(0o640)
            access_metadata = None
            if scenario in ('acl', 'inherited acl', 'private preparation'):
                if sys.platform.startswith('linux'):
                    acl = struct.pack('<I', 2) + b''.join(struct.pack('<HHI', tag, perm, who)
                        for tag, perm, who in ((1, 6, 0xffffffff), (2, 4, 65534),
                                              (4, 0, 0xffffffff), (16, 4, 0xffffffff), (32, 0, 0xffffffff)))
                    os.setxattr(state if scenario == 'inherited acl' else target,
                                'system.posix_acl_default' if scenario == 'inherited acl' else 'system.posix_acl_access', acl)
                    os.setxattr(target, 'user.octopus-fixture', b'preserve this attribute')
                    access_metadata = {name: os.getxattr(target, name) for name in os.listxattr(target)}
                elif sys.platform == 'darwin':
                    # Native macOS ACLs must survive both explicit and inherited grants.
                    import pwd
                    subprocess.run(['chmod', '+a', f'user:{pwd.getpwuid(os.getuid()).pw_name} allow read' +
                                    (',file_inherit' if scenario == 'inherited acl' else ''),
                                    str(state if scenario == 'inherited acl' else target)], check=True)
                    access_metadata = subprocess.check_output(['ls', '-le', str(target)], text=True).splitlines()[1:]
            expected_mode = target.stat().st_mode & 0o777 if target.is_file() else None
            owner = (target.stat().st_uid, target.stat().st_gid) if target.is_file() else None
            environment = dict(os.environ, ARCHIVE_TIMESTAMP='fixture-archive',
                               VALIDATION_FILE='literal $(touch executed) `touch executed`',
                               CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root))
            for key in ('CHECKPOINT_CREATED', 'CHECKPOINT_DIRTY_STATE', 'CHECKPOINT_REPO', 'CHECKPOINT_COMMIT'):
                environment.pop(key, None)
            if scenario == 'missing archive':
                environment.pop('ARCHIVE_TIMESTAMP')
            if scenario == 'missing validation':
                environment.pop('VALIDATION_FILE')
            executed_recipe = recipe
            instrumentation = ''
            if scenario == 'private preparation':
                target.chmod(0o640)
                expected_mode = 0o640
                instrumentation = '''
original_copy_access_metadata = copy_access_metadata
def private_copy_access_metadata(source, destination):
    if not getattr(private_copy_access_metadata, 'installed', False):
        assert os.fstat(destination).st_mode & 0o077 == 0, 'prepared content was readable before its ACL was installed'
        assert os.fstat(destination).st_size == 0, 'state content was written before the original access policy was installed'
        private_copy_access_metadata.installed = True
    original_copy_access_metadata(source, destination)
copy_access_metadata = private_copy_access_metadata
'''
            if scenario == 'metadata failure':
                instrumentation = '''
def denied_metadata(*args):
    raise PermissionError('injected access metadata preservation failure')
copy_access_metadata = denied_metadata
'''
            if scenario == 'permission race':
                instrumentation = '''
real_stat = os.stat
def revoking_stat(path, *args, **kwargs):
    if path == 'STATE.md' and 'dir_fd' in kwargs:
        os.chmod(path, 0o600, dir_fd=kwargs['dir_fd'])
    return real_stat(path, *args, **kwargs)
os.stat = revoking_stat
'''
            if scenario == 'ownership failure':
                instrumentation = '''
def denied_fchown(*args):
    raise PermissionError('injected ownership preservation failure')
os.fchown = denied_fchown
'''
            if scenario in ('file sync failure', 'publication sync failure'):
                instrumentation = '''
original_sync_state_file = sync_state_file
sync_calls = 0
def failing_sync(descriptor):
    global sync_calls
    sync_calls += 1
    original_sync_state_file(descriptor)
    if sync_calls == int(os.environ['FAIL_FILE_SYNC_AT']):
        raise OSError('injected file persistence failure')
sync_state_file = failing_sync
'''
                environment['FAIL_FILE_SYNC_AT'] = '1' if scenario == 'file sync failure' else '2'
            if scenario.startswith('directory sync'):
                # Instrument only fsync; execute the otherwise unchanged recipe.
                instrumentation = '''
real_fsync = os.fsync
def checked_fsync(fd):
    is_directory = stat.S_ISDIR(os.fstat(fd).st_mode)
    with open('sync-events', 'a') as events:
        events.write('directory\\n' if is_directory else 'file\\n')
    if is_directory:
        assert '- **Event:** Project shipped' in open('.octo/STATE.md').read()
        if os.environ.get('FAIL_DIRECTORY_SYNC') == '1':
            raise OSError('injected directory sync failure')
    real_fsync(fd)
os.fsync = checked_fsync
'''
                environment['FAIL_DIRECTORY_SYNC'] = '1' if scenario.endswith(('failure', 'retry')) else '0'
            if instrumentation:
                anchor = '\narchive, validation = '
                assert recipe.count(anchor) == 1, 'state instrumentation anchor changed'
                executed_recipe = recipe.replace(anchor, instrumentation + anchor)
            def limit_write():
                signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
                limit = original.index('**Status:**') + 64
                resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))

            try:
                result = subprocess.run(['bash', '-c', executed_recipe + '\nprintf done > completed'],
                                        cwd=project, env=environment, capture_output=True, text=True, timeout=2,
                                        preexec_fn=limit_write if scenario == 'partial write' else None)
            except subprocess.TimeoutExpired:
                failures.append(f'{tree}: {scenario}: recipe blocked on target')
                controls += 1
                continue
            accepted = scenario in ('regular', 'other group', 'acl', 'inherited acl', 'private preparation', 'legacy status', 'historical status',
                                    'historical legacy status', 'directory sync', 'retry', 'directory sync retry',
                                    'dual status legacy first', 'dual status canonical first')
            retry_valid = True
            if scenario in ('retry', 'directory sync retry'):
                published = target.read_text()
                retry_valid = ((result.returncode == 0) == (scenario == 'retry')
                               and (project / 'completed').exists() == (scenario == 'retry')
                               and published.count('- **Event:** Project shipped') == 1)
                environment['FAIL_DIRECTORY_SYNC'] = '0'
                result = subprocess.run(['bash', '-c', executed_recipe + '\nprintf done > completed'],
                                        cwd=project, env=environment, capture_output=True, text=True, timeout=2)
                retry_valid = retry_valid and target.read_text() == published
            valid = ((result.returncode == 0) == accepted
                     and retry_valid
                     and (project / 'completed').exists() == accepted
                     and victim.read_text() == original
                     and not (outside / 'missing').exists()
                     and not (project / 'executed').exists()
                     and not list(state.glob('.STATE.md.ship-*')))
            if accepted:
                content = target.read_text()
                if scenario in ('regular', 'legacy status', 'historical status', 'historical legacy status',
                                'dual status legacy first', 'dual status canonical first'):
                    observed = subprocess.check_output(['bash', str(root / 'scripts/octo-state.sh'),
                                                        'read_state'], cwd=project, env=environment, text=True)
                    valid = (valid and 'status=shipped' in observed.splitlines()
                             and all('=' in line for line in observed.splitlines()))
                    skill_status = subprocess.run(['bash', '-c', reader], cwd=project,
                                                  env=environment, capture_output=True, text=True, timeout=2)
                    valid = (valid and skill_status.returncode == 0
                             and skill_status.stdout == 'Status: shipped\nCurrent Phase: 4\n')
                    phase = subprocess.run(['bash', str(root / 'scripts/octo-state.sh'),
                                            'get_phase_status', '4'], cwd=project, env=environment,
                                           capture_output=True, text=True)
                    valid = valid and phase.returncode == 0 and phase.stdout == 'shipped\n'
                if scenario.startswith('dual status'):
                    expected = before.replace('**Status:** ready', '**Status:** shipped', 1)
                else:
                    expected = re.sub(r'^(\*\*Status:\*\*|status:)[^\r\n]*', r'\1 shipped', before, count=1, flags=re.M)
                valid = (valid and content.startswith(expected)
                         and content.count('- **Event:** Project shipped') == 1
                         and '- **Archive:** .octo/archive/fixture-archive/' in content
                         and environment['VALIDATION_FILE'] in content
                         and target.stat().st_mode & 0o777 == expected_mode
                         and (target.stat().st_uid, target.stat().st_gid) == owner)
                if access_metadata is not None:
                    if sys.platform.startswith('linux'):
                        valid = valid and access_metadata == {name: os.getxattr(target, name) for name in os.listxattr(target)}
                    else:
                        valid = valid and access_metadata == subprocess.check_output(['ls', '-le', str(target)], text=True).splitlines()[1:]
                if scenario in ('historical status', 'legacy status'):
                    tier = subprocess.check_output(['bash', str(root / 'scripts/octo-state.sh'),
                                                    'get_context_tier'], cwd=project, env=environment, text=True)
                    continued = subprocess.run(['bash', str(root / 'scripts/octo-state.sh'),
                                                'write_state', '--position', 'Post-shipment follow-up'],
                                               cwd=project, env=environment, capture_output=True, text=True)
                    valid = (valid and tier.splitlines()[0] == '=== Context Tier: planning ==='
                             and continued.returncode == 0)
                    phase = subprocess.run(['bash', str(root / 'scripts/octo-state.sh'),
                                            'get_phase_status', '4'], cwd=project, env=environment,
                                           capture_output=True, text=True)
                    valid = valid and phase.returncode == 0 and phase.stdout == 'shipped\n'
            elif scenario in ('missing archive', 'missing validation', 'hard link', 'missing status',
                              'partial write', 'historical status only', 'ownership failure', 'metadata failure', 'permission race', 'file sync failure'):
                valid = valid and target.read_text() == before
                if scenario == 'ownership failure':
                    valid = valid and (target.stat().st_uid, target.stat().st_gid) == owner
                if scenario == 'permission race':
                    valid = valid and target.stat().st_mode & 0o777 == 0o600
            elif scenario == 'missing state':
                valid = valid and not target.exists()
            elif scenario == 'publication sync failure':
                valid = valid and target.read_text().count('- **Event:** Project shipped') == 1
            if scenario.startswith('directory sync'):
                expected_syncs = ('file\ndirectory\n' if scenario == 'directory sync failure' else
                                  'file\ndirectory\nfile\n' * (2 if scenario.endswith('retry') else 1))
                if scenario == 'directory sync retry':
                    expected_syncs = 'file\ndirectory\nfile\ndirectory\nfile\n'
                valid = valid and (project / 'sync-events').read_text() == expected_syncs
            if scenario in ('missing status', 'historical status only'):
                phase = subprocess.run(['bash', str(root / 'scripts/octo-state.sh'),
                                        'get_phase_status', '4'], cwd=project, env=environment,
                                       capture_output=True, text=True)
                valid = valid and phase.returncode == 0 and phase.stdout == 'unknown\n'
            if not valid:
                failures.append(f'{tree}: {scenario}: exit={result.returncode}')
            controls += 1
print(f'{controls - len(failures)}/{controls} shipping state controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_SHIP_STATE_CONTROLS
then test_pass; else test_fail "shipping state boundary controls failed"; fi

test_case "macOS missing ACL is distinct from a metadata read failure"
if python3 -IB - "$PROJECT_ROOT" <<'PY_MAC_ACL'
import ast
import ctypes
import errno
import os
from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import patch

source = (Path(sys.argv[1]) / '.claude/skills/skill-ship/SKILL.md').read_text()
runtime = source.split("<<'PY_STATE' || exit 1\n", 1)[1].split('\nPY_STATE', 1)[0]
function = next(node for node in ast.parse(runtime).body
                if isinstance(node, ast.FunctionDef) and node.name == 'copy_access_metadata')
scope = {'sys': SimpleNamespace(platform='darwin'), 'os': os}
exec(compile(ast.Module(body=[function], type_ignores=[]), '<shipping-metadata>', 'exec'), scope)

class NativeFunction:
    def __init__(self, callback):
        self.callback = callback
    def __call__(self, *args):
        return self.callback(*args)

for read_error in (errno.ENOENT, errno.EACCES):
    changes = []
    released = []
    text = ctypes.create_string_buffer(b'empty ACL')
    def get_acl(fd):
        ctypes.set_errno(read_error)
        return None
    def set_acl(fd, acl):
        changes.append((fd, acl))
        return 0
    def to_text(acl, length):
        length._obj.value = len(b'empty ACL')
        return ctypes.addressof(text)
    native = SimpleNamespace(**{name: NativeFunction(callback) for name, callback in {
        'fcopyfile': lambda *args: 0, 'acl_get_fd': get_acl,
        'acl_set_fd': set_acl, 'acl_init': lambda count: 123,
        'acl_free': lambda acl: released.append(acl) or 0, 'acl_to_text': to_text,
    }.items()})
    with patch.object(ctypes, 'CDLL', return_value=native):
        if read_error == errno.ENOENT:
            scope['copy_access_metadata'](10, 20)
            assert changes == [(20, 123)], changes
            assert released.count(123) == 2, released
        else:
            try:
                scope['copy_access_metadata'](10, 20)
            except OSError as error:
                assert error.errno == errno.EACCES, error
            else:
                raise AssertionError('a genuine metadata read failure was ignored')
            assert not changes, changes
print('Absent-ACL replacement and permission-error refusal contracts passed')
PY_MAC_ACL
then test_pass; else test_fail "macOS absent-ACL contract failed"; fi

test_case "macOS state sync flushes the drive cache and propagates failures"
if python3 -IB - "$PROJECT_ROOT" <<'PY_MAC_SYNC'
import ast
import fcntl
from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import patch

source = (Path(sys.argv[1]) / '.claude/skills/skill-ship/SKILL.md').read_text()
runtime = source.split("<<'PY_STATE' || exit 1\n", 1)[1].split('\nPY_STATE', 1)[0]
function = next(node for node in ast.parse(runtime).body
                if isinstance(node, ast.FunctionDef) and node.name == 'sync_state_file')
for platform in ('linux', 'darwin'):
    for fail in (False, True):
        events = []
        def full_sync(fd, operation):
            events.append(('full', fd, operation))
            if fail:
                raise OSError('injected drive-cache flush failure')
        scope = {'sys': SimpleNamespace(platform=platform),
                 'os': SimpleNamespace(fsync=lambda fd: events.append(('fsync', fd)))}
        exec(compile(ast.Module(body=[function], type_ignores=[]), '<state-sync>', 'exec'), scope)
        with patch.object(fcntl, 'F_FULLFSYNC', 51, create=True), patch.object(fcntl, 'fcntl', full_sync):
            try:
                scope['sync_state_file'](10)
            except OSError:
                assert platform == 'darwin' and fail
            else:
                assert platform != 'darwin' or not fail
        assert events == ([('fsync', 10), ('full', 10, 51)] if platform == 'darwin' else [('fsync', 10)])
print('Native flush selection, ordering and failure contracts passed')
PY_MAC_SYNC
then test_pass; else test_fail "macOS drive-cache flush contract failed"; fi

test_case "missing required shipping recipes cannot produce a vacuous pass"
if python3 -IB - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_MISSING'
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
source = (root / 'tests/unit/test-ship-checkpoint-provenance.sh').read_text()
controls = source.split("<<'PY_SHIP_STATE_CONTROLS'\n", 1)[1].split('\nPY_SHIP_STATE_CONTROLS', 1)[0]
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    fixture = Path(temporary)
    templates = fixture / 'config/templates'
    templates.mkdir(parents=True)
    shutil.copyfile(root / 'config/templates/STATE.md.template', templates / 'STATE.md.template')
    result = subprocess.run([sys.executable, '-I', '-', str(fixture), str(fixture)],
                            input=controls, capture_output=True, text=True, timeout=5)
    assert result.returncode != 0, result.stdout
    for tree in ('.claude/skills', 'skills'):
        assert f'{tree}: missing skill-ship entry' in result.stderr, result.stderr
PY_MISSING
then test_pass; else test_fail "missing required recipes were accepted"; fi
test_summary
)
group_status=$?
set -e
record_group ship-state-boundary "$group_status"

set +e
(
prepare_group 6 || exit 1
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping summary metrics"
test_case "shipped metrics count resolved table rows, legacy checklists, and empty files"
if python3 -IB - "$PROJECT_ROOT" <<'PY_SHIP_METRICS'
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
fixture_env = os.environ.copy()
fixture_env.pop('ARCHIVE_PROJECT_DIR', None)
empty_ledger = (root / 'config/templates/ISSUES.md.template').read_text()
empty_with_example = empty_ledger.replace(
    '| <!-- Resolved issues moved here --> |',
    '| <!-- Resolved issues moved here --> |\n'
    '| ISS-202612-01 | Invalid example |\n'
    '- [x] Checklist example',
)
populated_ledger = empty_ledger.replace(
    '| <!-- Issues will be appended here --> |',
    '| ISS-20261226-001 | medium | logic-error | Open issue | 2026-12-26 | Develop |',
).replace(
    '| <!-- Resolved issues moved here --> |',
    '| ISS-20261226-002 | high | logic-error | Fixed | 2026-12-26 | 2026-12-26 | Reviewed |\n'
    '| ISS-20261226-1003 | low | ux | Fixed | 2026-12-26 | 2026-12-26 | Checked |',
) + '\n| ISS-20261226-004 | Example outside the table |\n- [x] Checklist note\n'
legacy_ledger = '- [x] Saved old issue\n- [ ] Open old issue\n'
cases = {
    'missing files': (None, None, 0, 0),
    'empty files': ('', '', 0, 0),
    'empty tables': (empty_ledger, '# Lessons\n', 0, 0),
    'empty resolved table with examples': (empty_with_example, None, 0, 0),
    'resolved rows only': (populated_ledger, '# Lessons\n## First lesson\n## Second lesson\n', 2, 2),
    'Windows ledger': (populated_ledger.replace('\n', '\r\n'), None, 2, 0),
    'legacy checklist': (legacy_ledger, '## First lesson\n', 1, 1),
}
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    source = (root / tree / 'skill-ship/SKILL.md').read_text()
    metrics = next(line for line in source.splitlines() if line.endswith(': Count Metrics'))
    recipe = source.split(metrics, 1)[1].split('\x60\x60\x60bash\n', 1)[1]
    recipe = recipe.split('\x60\x60\x60', 1)[0]
    capture_recipe = source.split('**Count total lessons:**', 1)[1].split('\x60\x60\x60bash\n', 1)[1]
    capture_recipe = capture_recipe.split('\x60\x60\x60', 1)[0]
    for name, (issues, lessons, resolved, captured) in cases.items():
        with tempfile.TemporaryDirectory() as temporary:
            checkout = Path(temporary).resolve()
            subprocess.run(['git', 'init', '-q', str(checkout)], check=True, timeout=5)
            state = checkout / '.octo'
            state.mkdir()
            for filename, content in (('ISSUES.md', issues), ('LESSONS.md', lessons)):
                if content is not None:
                    (state / filename).write_bytes(content.encode())
            result = subprocess.run(['bash', '-euo', 'pipefail', '-c', recipe], cwd=temporary,
                                    env=fixture_env, capture_output=True, text=True, timeout=5)
            wanted = f'Issues resolved: {resolved}\nLessons captured: {captured}\n'
            if result.returncode or result.stdout != wanted or result.stderr:
                failures.append(f'{tree} / {name}: {result.returncode}, {result.stdout!r}, {result.stderr!r}')
            capture = subprocess.run(['bash', '-euo', 'pipefail', '-c', capture_recipe], cwd=temporary,
                                     env=fixture_env, capture_output=True, text=True, timeout=5)
            wanted_capture = f'Total lessons captured: {captured}\n'
            if capture.returncode or capture.stdout != wanted_capture or capture.stderr:
                failures.append(f'{tree} / {name} (capture): {capture.returncode}, '
                                f'{capture.stdout!r}, {capture.stderr!r}')
if failures:
    sys.exit('\n'.join(failures))
print(f'{len(cases) * 5 * 2} shipping count controls passed')
PY_SHIP_METRICS
then test_pass; else test_fail "shipping metrics differ from the saved records"; fi
test_summary
)
group_status=$?
set -e
record_group ship-summary-metrics "$group_status"

(( group_failures == 0 ))
