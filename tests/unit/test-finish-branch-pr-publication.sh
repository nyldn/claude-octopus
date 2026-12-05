#!/usr/bin/env bash
# Execute the PR recipe against disposable local remotes and inert GitHub tools.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Branch completion PR publication"
test_case "presented choices agree with execution and quick reference on every host"
if python3 -I - "$PROJECT_ROOT" <<'PY_CHOICES'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
expected = {1: 'create pr', 2: 'merge locally', 3: 'keep as-is', 4: 'discard'}
complete = True
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    for label, pattern in (
        ('menu', r'^(\d+)\. \*\*([^*]+)\*\*'),
        ('execution', r'^#### Option (\d+): (.+)$'),
        ('quick reference', r'^\| (\d+)\. ([^|]+) \|'),
    ):
        options = [(int(number), action.lower()) for number, action
                   in re.findall(pattern, text, re.M)]
        if dict(options) != expected or len(options) != len(expected):
            print(f'{tree}: {label} has {options!r}', file=sys.stderr)
            complete = False
    if 'Execute Option 1 (Create PR)' not in text:
        print(f'{tree}: the PR example must select option 1', file=sys.stderr)
        complete = False
sys.exit(not complete)
PY_CHOICES
then
    test_pass
else
    test_fail "branch completion choices disagree"
fi

if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" > "$TEST_TMP_DIR/controls.tsv" <<'PY'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
real_git = shutil.which('git')
failures = []
controls = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    pr_option = re.search(r'^(\d+)\. \*\*Create PR\*\*', text, re.M)[1]
    section = text.split(f'#### Option {pr_option}: Create PR', 1)
    if len(section) != 2:
        failures.append(f'{tree}: displayed PR choice has no matching recipe')
        continue
    recipe = re.search(r'```bash\n(.*?)\n```', section[1], re.S)[1]
    for scenario in ('success', 'push failed', 'detached', 'branch lookup failed',
                     'repository lookup failed', 'empty repository',
                     'empty title', 'empty summary', 'empty reason', 'PR write failed'):
        with tempfile.TemporaryDirectory(prefix='branch-publication-', dir=sys.argv[2]) as tmp:
            temporary = Path(tmp)
            project = temporary / 'project'
            project.mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith('GIT_')}
            environment.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')
            def git(*args, cwd=project, check=True):
                return subprocess.run([real_git, '-C', str(cwd), *args], env=environment,
                                      text=True, capture_output=True, check=check)
            remote = temporary / 'remote.git'
            git('init', '-q', '--bare', str(remote))
            git('init', '-q', '-b', 'feature')
            git('config', 'core.hooksPath', os.devnull)
            (project / 'source.txt').write_text('committed work\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'reviewed work')
            head = git('rev-parse', 'HEAD').stdout.strip()
            git('remote', 'add', 'origin', str(temporary / 'missing' if scenario == 'push failed' else remote))
            if scenario == 'detached':
                git('checkout', '-q', '--detach')

            plugin = temporary / 'plugin'
            (plugin / 'scripts').mkdir(parents=True)
            helper = plugin / 'scripts/safe-gh-comment.sh'
            helper.write_text('''#!/usr/bin/env bash
printf 'pr-write\n' >> "$PUBLICATION_LOG"
[[ "$PUBLICATION_SCENARIO" != 'PR write failed' ]]
''')
            helper.chmod(0o755)
            binary = temporary / 'bin'
            binary.mkdir()
            gh = binary / 'gh'
            gh.write_text('''#!/usr/bin/env bash
if [[ "$1 $2" == 'repo view' ]]; then
  [[ "$PUBLICATION_SCENARIO" != 'repository lookup failed' ]] || exit 17
  [[ "$PUBLICATION_SCENARIO" == 'empty repository' ]] || printf 'fixture/repository\n'
elif [[ "$1 $2" == 'pr list' ]]; then
  printf 'recovery-read\n' >> "$PUBLICATION_LOG"
  printf '[]\n'
else
  exit 64
fi
''')
            gh.chmod(0o755)
            log = temporary / 'publication.log'
            environment.update(PATH=str(binary) + os.pathsep + environment['PATH'],
                               CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT='',
                               PUBLICATION_LOG=str(log), PUBLICATION_SCENARIO=scenario,
                               PR_TITLE='' if scenario == 'empty title' else 'Reviewed change',
                               CHANGE_SUMMARY='' if scenario == 'empty summary' else 'Fix bounded behavior',
                               CHANGE_REASON='' if scenario == 'empty reason' else 'Preserve completion evidence')
            prefix = ''
            if scenario == 'branch lookup failed':
                prefix = '''git() {
  if [[ "$1 $2" == 'branch --show-current' ]]; then return 19; fi
  command git "$@"
}
'''
            # Do not enable errexit: each documented recipe must stop explicitly.
            result = subprocess.run(['bash', '-c', prefix + recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=environment, text=True,
                                    capture_output=True, timeout=15)
            events = log.read_text().splitlines() if log.exists() else []
            published = git('show-ref', '--verify', 'refs/heads/feature', cwd=remote, check=False).returncode == 0
            if scenario == 'success':
                valid = result.returncode == 0 and published and events == ['pr-write'] and 'completed' in result.stdout
            elif scenario == 'PR write failed':
                valid = result.returncode != 0 and published and events == ['pr-write', 'recovery-read'] and 'completed' not in result.stdout
            else:
                valid = result.returncode != 0 and not published and not events and 'completed' not in result.stdout
            valid = valid and git('rev-parse', 'HEAD').stdout.strip() == head
            valid = valid and git('show-ref', '--verify', 'refs/heads/feature', check=False).returncode == 0
            controls += 1
            label = f'{tree}: {scenario}'
            print(('PASS' if valid else 'FAIL') + '\t' + label)
            if not valid:
                failures.append(f'{label}: rc={result.returncode}, published={published}, events={events}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print(f'PASS\t{controls} production publication controls')
PY
then
    while IFS=$'\t' read -r status label; do
        test_case "$label"
        if [[ "$status" == PASS ]]; then
            test_pass
        else
            test_fail "publication contract violated"
        fi
    done < "$TEST_TMP_DIR/controls.tsv"
else
    cat "$TEST_TMP_DIR/controls.tsv"
    test_case "production publication controls"
    test_fail "recipe continued after failed admission or publication"
fi

test_case "local merge stops on failure and retains the feature branch"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_MERGE'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {key: value for key, value in os.environ.items()
       if not key.startswith('GIT_') and key not in ('BASE_BRANCH', 'REVIEW_HEAD')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    local_merge = text.split('#### Option 2: Merge Locally', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', local_merge, re.S)[1]
    for scenario in ('detached', 'already on base', 'checkout failed', 'pull failed',
                     'merge conflict', 'tests failed', 'success', 'selected base',
                     'missing review', 'changed before merge', 'changed during pull',
                     'changed during tests', 'changed during cleanup', 'other worktree',
                     'tracking branch', 'rebasing worktree', 'bisecting worktree',
                     'unrelated detached worktree'):
        with tempfile.TemporaryDirectory(prefix='branch-merge-', dir=sys.argv[2]) as tmp:
            temporary = Path(tmp)
            project = temporary / 'project'
            project.mkdir()
            remote = temporary / 'remote.git'
            base_branch = 'develop' if scenario == 'selected base' else 'main'
            recipe_env = dict(env, BASE_BRANCH=base_branch) if scenario == 'selected base' else env

            def git(*args, check=True):
                return subprocess.run(['git', *args], cwd=project, env=env, check=check,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '--bare', str(remote))
            git('init', '-q', '-b', base_branch)
            git('config', 'core.hooksPath', os.devnull)
            source = project / 'source.txt'
            source.write_text('base\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD').stdout.strip()
            git('remote', 'add', 'origin', str(remote))
            git('push', '-qu', 'origin', base_branch)
            git('checkout', '-qb', 'feature')
            if scenario == 'bisecting worktree':
                git('commit', '-qm', 'bisect midpoint', '--allow-empty')
            source.write_text('feature\n')
            git('commit', '-qam', 'feature')
            feature = git('rev-parse', 'HEAD').stdout.strip()
            if scenario != 'missing review':
                recipe_env = dict(recipe_env, REVIEW_HEAD=feature)
            changed = scenario.startswith('changed ')
            if changed:
                source.write_text('unreviewed feature change\n')
                git('commit', '-qam', 'unreviewed feature change')
                newer = git('rev-parse', 'HEAD').stdout.strip()
                if scenario != 'changed before merge':
                    git('reset', '--hard', feature)
            if scenario in ('tracking branch', 'changed during cleanup'):
                git('update-ref', 'refs/remotes/origin/feature', feature)
                git('config', 'branch.feature.remote', 'origin')
                git('config', 'branch.feature.merge', 'refs/heads/feature')
                git('config', 'branch.feature.child.remote', 'origin')
            if scenario == 'detached':
                git('checkout', '-q', '--detach')
            elif scenario == 'already on base':
                git('checkout', '-q', 'main')
            elif scenario == 'checkout failed':
                source.write_text('unsaved feature edit\n')
            elif scenario == 'pull failed':
                git('remote', 'set-url', 'origin', str(temporary / 'missing.git'))
            elif scenario == 'merge conflict':
                git('checkout', '-q', 'main')
                source.write_text('other change\n')
                git('commit', '-qam', 'diverging base')
                base = git('rev-parse', 'HEAD').stdout.strip()
                git('checkout', '-q', 'feature')
            elif scenario == 'rebasing worktree':
                git('checkout', '-qb', 'rebase-target', base)
                source.write_text('conflicting rebase target\n')
                git('commit', '-qam', 'rebase target')
                git('checkout', '-q', 'feature')

            before = git('rev-parse', 'HEAD').stdout.strip()
            test_status = 17 if scenario == 'tests failed' else 0
            during_tests = f'git update-ref refs/heads/feature {newer} || return 1; ' if scenario == 'changed during tests' else ''
            if scenario == 'other worktree':
                during_tests = 'git worktree add --quiet ../other feature || return 1; '
            elif scenario == 'rebasing worktree':
                during_tests = ('git worktree add --quiet "../other worktree" feature || return 1; '
                                'if git -C "../other worktree" rebase --merge rebase-target; then return 1; fi; '
                                'test "$(git -C "../other worktree" ls-files -u | wc -l)" -gt 0 || return 1; '
                                'printf "detached-operation-started\\n"; ')
            elif scenario == 'bisecting worktree':
                during_tests = ('git worktree add --quiet ../other feature || return 1; '
                                f'git -C ../other bisect start feature {base} || return 1; '
                                'test -z "$(git -C ../other branch --show-current)" || return 1; '
                                'printf "detached-operation-started\\n"; ')
            elif scenario == 'unrelated detached worktree':
                during_tests = f'git worktree add --quiet --detach ../other {base} || return 1; '
            stub = f'npm() {{ printf "ran-tests\\n"; {during_tests}return {test_status}; }}'
            if scenario == 'changed during pull':
                stub += ('\ngit() { command git "$@" || return $?; '
                         f'if [[ $1 == pull ]]; then command git update-ref refs/heads/feature {newer}; fi; }}')
            if scenario == 'changed during cleanup':
                stub += ('\ngit() { if [[ "$1 ${2:-}" == "branch -d" || "$1" == update-ref ]]; then '
                         f'command git update-ref refs/heads/feature {newer} && '
                         f'command git update-ref refs/remotes/origin/feature {newer} || return 1; '
                         'fi; command git "$@"; }')
            result = subprocess.run(['bash', '-c', stub + '\n' + recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=recipe_env, text=True, capture_output=True, timeout=15)
            current = git('rev-parse', 'HEAD').stdout.strip()
            current_branch = git('branch', '--show-current').stdout.strip()
            saved_feature = git('rev-parse', '--verify', 'refs/heads/feature', check=False).stdout.strip()
            ran_tests = 'ran-tests' in result.stdout
            completed = 'completed' in result.stdout

            detached_operation = scenario in ('rebasing worktree', 'bisecting worktree')
            worktree_holds_feature = detached_operation or scenario == 'other worktree'
            if scenario in ('success', 'selected base', 'tracking branch', 'unrelated detached worktree'):
                valid = result.returncode == 0 and ran_tests and completed and not saved_feature
                valid = valid and current_branch == base_branch and current == feature
                if scenario == 'tracking branch':
                    valid = valid and git('config', '--get', 'branch.feature.remote', check=False).returncode == 1
                    valid = valid and git('config', '--get', 'branch.feature.merge', check=False).returncode == 1
                    valid = valid and git('config', '--get', 'branch.feature.child.remote').stdout.strip() == 'origin'
            elif changed or worktree_holds_feature or scenario == 'missing review':
                expected_branch = 'feature' if scenario in ('missing review', 'changed before merge') else 'main'
                cleanup = worktree_holds_feature or scenario in ('changed during tests', 'changed during cleanup')
                expected_head = (before if expected_branch == 'feature'
                                 else feature if cleanup else base)
                valid = (result.returncode != 0 and not completed and current_branch == expected_branch
                         and current == expected_head and saved_feature == (newer if changed else feature)
                         and ran_tests == cleanup)
                if scenario == 'changed during cleanup':
                    valid = valid and git('config', '--get', 'branch.feature.remote').stdout.strip() == 'origin'
                if scenario == 'other worktree':
                    checked_out = git('-C', '../other', 'symbolic-ref', 'HEAD', check=False)
                    valid = (valid and checked_out.returncode == 0
                             and checked_out.stdout.strip() == 'refs/heads/feature'
                             and 'because it is checked out in a worktree' in result.stderr)
                if detached_operation:
                    valid = valid and 'detached-operation-started' in result.stdout
            else:
                valid = result.returncode != 0 and not completed and saved_feature == feature
                valid = valid and ran_tests == (scenario == 'tests failed')
                if scenario in ('detached', 'already on base', 'checkout failed'):
                    expected = {'detached': '', 'already on base': 'main', 'checkout failed': 'feature'}
                    valid = valid and current == before and current_branch == expected[scenario]
                    if scenario == 'checkout failed':
                        valid = valid and source.read_text() == 'unsaved feature edit\n'
                else:
                    valid = valid and current_branch == 'main'
                    valid = valid and current == (feature if scenario == 'tests failed' else base)
                    if scenario == 'merge conflict':
                        valid = valid and git('rev-parse', '--verify', 'MERGE_HEAD').stdout.strip() == feature
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, '
                                f'branch={current_branch!r}, tested={ran_tests}, continued={completed}')
if failures:
    print('\n'.join(failures), file=sys.stderr)
    sys.exit(1)
print('54 production local merge controls passed')
PY_MERGE
then
    test_pass
else
    test_fail "local merge continued after a failed step"
fi

test_case "discard preserves the remote branch when local checkout fails or remote deletion is unconfirmed"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCARD'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    section = text.split('#### Option 4: Discard', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('checkout blocked', 'branch changed', 'local only', 'remote confirmed', 'remote failed'):
        with tempfile.TemporaryDirectory(prefix='branch-discard-', dir=sys.argv[2]) as tmp:
            directory = Path(tmp)
            project = directory / 'project'
            remote = directory / 'remote.git'
            project.mkdir()

            def git(*args, cwd=project, check=True):
                return subprocess.run(['git', *args], cwd=cwd, env=env, check=check,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '--bare', str(remote))
            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            source = project / 'source.txt'
            source.write_text('base\n')
            git('add', 'source.txt')
            git('commit', '-qm', 'base')
            git('switch', '-qc', 'feature')
            source.write_text('feature\n')
            git('commit', '-qam', 'reviewed feature')
            feature = git('rev-parse', 'HEAD').stdout.strip()
            git('remote', 'add', 'origin', str(remote))
            git('push', '-q', 'origin', 'feature')
            if scenario == 'checkout blocked':
                source.write_text('keep this uncommitted edit\n')
            if scenario == 'branch changed':
                git('switch', '-qc', 'other')
            if scenario == 'remote failed':
                git('remote', 'set-url', 'origin', str(directory / 'missing.git'))

            recipe_env = dict(env, BASE_BRANCH='main', FEATURE_BRANCH='feature',
                              DISCARD_REMOTE='false' if scenario == 'local only' else 'true')
            result = subprocess.run(['bash', '-c', recipe + '\nprintf "completed\\n"'],
                                    cwd=project, env=recipe_env, text=True, capture_output=True, timeout=15)
            local = git('rev-parse', '--verify', 'refs/heads/feature', check=False).stdout.strip()
            remote_head = git('rev-parse', '--verify', 'refs/heads/feature',
                              cwd=remote, check=False).stdout.strip()
            if scenario in ('checkout blocked', 'branch changed'):
                assert local == feature and remote_head == feature, (
                    tree, scenario, local, remote_head, result.stderr)
                assert result.returncode and 'completed' not in result.stdout, (tree, scenario, result)
                if scenario == 'checkout blocked':
                    assert source.read_text() == 'keep this uncommitted edit\n'
            else:
                assert not local and git('branch', '--show-current').stdout.strip() == 'main'
                assert remote_head == ('' if scenario == 'remote confirmed' else feature)
                assert (result.returncode == 0) == (scenario != 'remote failed'), (tree, scenario, result)
                if scenario == 'remote failed':
                    assert 'deleted locally' in result.stderr and 'remote deletion failed' in result.stderr
print('15 production discard controls passed')
PY_DISCARD
then
    test_pass
else
    test_fail "discard changed a branch beyond the confirmed successful operations"
fi

test_case "cleanup removes only the current clean linked worktree and reports Git failures"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CLEANUP'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = {name: value for name, value in os.environ.items() if not name.startswith('GIT_')}
env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
           GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
           GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid')

failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    text = (root / tree / 'skill-finish-branch/SKILL.md').read_text()
    cleanup = text.split('### Step 7: Cleanup', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', cleanup, re.S)[1]
    for scenario in ('primary', 'clean linked', 'nested linked', 'dirty linked', 'locked linked',
                     'ignored files', 'assume unchanged', 'skip worktree'):
        with tempfile.TemporaryDirectory(prefix='branch-cleanup-', dir=sys.argv[2]) as tmp:
            directory = Path(tmp)
            primary = directory / 'primary checkout'
            linked = directory / 'linked checkout'
            sibling = directory / 'sibling checkout'
            primary.mkdir()

            def git(*args):
                return subprocess.run(['git', '-C', str(primary), *args], env=env, check=True,
                                      text=True, capture_output=True, timeout=15)

            git('init', '-q', '-b', 'main')
            git('config', 'core.hooksPath', os.devnull)
            (primary / 'src').mkdir()
            (primary / 'src/source.txt').write_text('base\n')
            (primary / '.gitignore').write_text('*.local\n')
            git('add', '.gitignore', 'src/source.txt')
            git('commit', '-qm', 'base')
            git('worktree', 'add', '-qb', 'feature', str(linked))
            git('worktree', 'add', '-qb', 'sibling', str(sibling))
            if scenario == 'dirty linked':
                (linked / 'src/source.txt').write_text('keep this edit\n')
            if scenario == 'locked linked':
                git('worktree', 'lock', str(linked))
            local_file = linked / 'src/source.txt'
            if scenario == 'ignored files':
                local_file = linked / 'src/settings.local'
            if scenario in ('assume unchanged', 'skip worktree'):
                flag = '--assume-unchanged' if scenario == 'assume unchanged' else '--skip-worktree'
                git('-C', str(linked), 'update-index', flag, 'src/source.txt')
            protected = scenario in ('ignored files', 'assume unchanged', 'skip worktree')
            if protected:
                local_file.write_text('preserve this unsaved work\n')

            cwd = primary if scenario == 'primary' else linked
            if scenario == 'nested linked' or protected:
                cwd = linked / 'src'
            followup = '\ngit status --short || exit 23\npwd -P || exit 24\nprintf "completed\\n"'
            result = subprocess.run(['bash', '-c', recipe + followup],
                                    cwd=cwd, env=env, text=True, capture_output=True, timeout=15)
            removed = scenario in ('clean linked', 'nested linked')
            refused = scenario in ('dirty linked', 'locked linked') or protected
            registered = str(linked.resolve()) in git('worktree', 'list', '--porcelain').stdout
            valid = (primary.exists() and sibling.exists() and linked.exists() != removed
                     and registered != removed and ('Worktree cleaned up' in result.stdout) == removed
                     and (result.returncode != 0) == refused and ('completed' not in result.stdout) == refused)
            if removed:
                valid = valid and str(primary.resolve()) in result.stdout.splitlines()
            if scenario == 'dirty linked':
                valid = valid and (linked / 'src/source.txt').read_text() == 'keep this edit\n'
            if protected:
                valid = valid and local_file.read_text() == 'preserve this unsaved work\n'
                diagnostic = 'ignored files' if scenario == 'ignored files' else 'index flags'
                valid = valid and diagnostic in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, registered={registered}, '
                                f'stdout={result.stdout!r}, stderr={result.stderr!r}')
if failures:
    raise SystemExit('\n'.join(failures))
print('24 production worktree cleanup controls passed')
PY_CLEANUP
then
    test_pass
else
    test_fail "cleanup targeted the wrong checkout or continued after Git refused removal"
fi

test_summary
