#!/usr/bin/env bash
# Execute authored/generated checkpoint recipes against real Git and Markdown state.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Develop checkpoint failures"
test_case "checkpoint completion respects project persistence and records Development"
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
checked = 0
scenarios = ('host only', 'existing state', 'Git trace', 'opted in', 'unborn', 'tag collision',
             'missing state', 'roadmap only', 'unsupported history', 'later phase',
             'missing phase', 'invalid phase', 'duplicate phase',
             'phase advances after tag', 'root lookup failure', 'invalid nested checkout')
bad_phase_headers = {
    'missing phase': '',
    'invalid phase': '**Current Phase:** unknown\n',
    'duplicate phase': '**Current Phase:** 2\n**Current Phase:** 3\n',
}
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-develop/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('## Post-Development: Checkpoint', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    pre_develop = entry.read_text().split('### STEP 3: Read Prior State', 1)[1]
    start = re.search(r'```bash\n(.*?)\n```', pre_develop, re.S)[1]
    deliver = (entry.parent.parent / 'flow-deliver/SKILL.md').read_text()
    deliver_check = deliver.split('### STEP 3: Read Prior State', 1)[1]
    handoff = re.search(r'```bash\n(.*?)\n```', deliver_check, re.S)[1]
    for strict in (False, True):
        for nested in (False, True):
            for scenario in scenarios:
                with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                    project = Path(temporary) / 'project'
                    project.mkdir()
                    cwd = project / 'nested' if nested else project
                    cwd.mkdir(exist_ok=True)
                    binaries = Path(temporary) / 'bin'
                    binaries.mkdir()
                    date = binaries / 'date'
                    date.write_text('#!/bin/sh\n'
                                    'if [ "$1" = -u ]; then printf "2026-11-17T07:17:00Z\\n"; '
                                    'else printf "20261117-071700\\n"; fi\n')
                    date.chmod(0o755)
                    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
                    env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                               CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                               OCTOPUS_WORKFLOW_STATE_DIR=str(Path(temporary) / 'workflow-state'),
                               OCTOPUS_PROJECT_PERSISTENCE='true' if scenario in ('opted in', 'missing state') else 'false',
                               PATH=str(binaries) + os.pathsep + env['PATH'])
                    if scenario == 'Git trace':
                        env['GIT_TRACE'] = '1'
                    if scenario == 'invalid nested checkout':
                        checkout = project / 'incomplete checkout'
                        (checkout / '.git').mkdir(parents=True)
                        (checkout / '.git/HEAD').write_text('ref: refs/heads/main\n')
                        (checkout / '.octo').mkdir()
                        (checkout / '.octo/ROADMAP.md').write_text('nested project roadmap\n')
                        cwd = checkout / 'nested' if nested else checkout
                        cwd.mkdir(exist_ok=True)
                    if scenario == 'phase advances after tag':
                        env['FIXTURE_GIT'] = shutil.which('git')
                        git_wrapper = binaries / 'git'
                        git_wrapper.write_text(
                            '#!/bin/sh\n'
                            '"$FIXTURE_GIT" "$@" || exit $?\n'
                            'if [ "$1" = tag ] && [ "$#" -gt 1 ]; then\n'
                            '  root=$("$FIXTURE_GIT" rev-parse --show-toplevel) || exit $?\n'
                            '  cd "$root" || exit $?\n'
                            '  "$CLAUDE_PLUGIN_ROOT/scripts/octo-state.sh" update_state '
                            '--phase 4 --position Delivery --status in_progress || exit $?\n'
                            '  cp .octo/STATE.md state-after-deliver.md\n'
                            'fi\n')
                        git_wrapper.chmod(0o755)
                    if scenario == 'root lookup failure':
                        env['FIXTURE_GIT'] = shutil.which('git')
                        git_wrapper = binaries / 'git'
                        git_wrapper.write_text(
                            '#!/bin/sh\n'
                            'if [ "$1" = rev-parse ] && [ "$2" = --show-toplevel ]; then\n'
                            '  printf "%s\\n" "fatal: cannot resolve worktree" >&2\n'
                            '  exit 128\n'
                            'fi\n'
                            'exec "$FIXTURE_GIT" "$@"\n')
                        git_wrapper.chmod(0o755)

                    def git(*args):
                        return subprocess.check_output([shutil.which('git'), *args], cwd=project, env=env,
                                                       stderr=subprocess.DEVNULL, text=True).strip()

                    git('init', '-q', '-b', 'main')
                    tag = 'octo-checkpoint-post-develop-20261117-071700'
                    if scenario != 'unborn':
                        git('commit', '--allow-empty', '-qm', 'base')
                        (project / 'source.txt').write_text('committed source\n')
                        git('add', 'source.txt')
                        git('commit', '-qm', 'source')
                    if scenario == 'tag collision':
                        git('tag', '-a', tag, '-m', 'preserve existing checkpoint')
                    before_tags = git('show-ref', '--tags') if scenario == 'tag collision' else ''
                    state = project / '.octo/STATE.md'
                    initial_state = ('# Octo State\n\n**Schema:** 2.0\n**Current Phase:** 2\n'
                                     '**Current Position:** Definition\n**Status:** in_progress\n'
                                     '\n## History\n\n- earlier note\n')
                    if scenario in ('existing state', 'Git trace', 'opted in', 'unsupported history', 'later phase',
                                    'phase advances after tag') or scenario in bad_phase_headers:
                        state.parent.mkdir()
                        if scenario in bad_phase_headers:
                            initial_state = initial_state.replace('**Current Phase:** 2\n', bad_phase_headers[scenario])
                        if scenario == 'unsupported history':
                            initial_state += '**History Format:** unknown\n'
                        if scenario == 'later phase':
                            initial_state = initial_state.replace('**Current Phase:** 2', '**Current Phase:** 4')
                            initial_state = initial_state.replace('**Current Position:** Definition',
                                                                  '**Current Position:** Delivery')
                        state.write_text(initial_state)
                    if scenario == 'roadmap only':
                        state.parent.mkdir()
                        (state.parent / 'ROADMAP.md').write_text('existing roadmap\n')

                    result = subprocess.run(['bash', '-euc' if strict else '-c',
                                             recipe + '\nprintf "recipe completed\\n"'],
                                            cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
                    completes = scenario in ('host only', 'existing state', 'Git trace', 'opted in')
                    valid = ((result.returncode == 0) == completes
                             and ('recipe completed' in result.stdout) == completes)
                    if completes or scenario in ('unsupported history', 'phase advances after tag'):
                        valid = valid and git('tag') == tag
                        valid = valid and git('rev-parse', tag + '^{}') == git('rev-parse', 'HEAD')
                    else:
                        valid = valid and 'Created checkpoint:' not in result.stdout
                        valid = valid and (git('show-ref', '--tags') == before_tags if before_tags else git('tag') == '')
                    if scenario in ('existing state', 'Git trace', 'opted in'):
                        updated = state.read_text()
                        valid = valid and all(text in updated for text in (
                            '**Current Phase:** 3', '**Current Position:** Development', '**Status:** complete',
                            'Phase 3: [complete] Development', 'Develop phase completed', 'Files modified: source.txt',
                            '- earlier note'))
                        lock = state.parent / '.state-writer.lock'
                        valid = valid and lock.is_file()
                    elif scenario in ('unsupported history', 'later phase'):
                        valid = valid and state.read_text() == initial_state
                    elif scenario in bad_phase_headers:
                        valid = (valid and state.read_text() == initial_state
                                 and 'Cannot verify the current project phase' in result.stderr)
                    elif scenario == 'phase advances after tag':
                        snapshot = project / 'state-after-deliver.md'
                        later_state = snapshot.read_bytes() if snapshot.is_file() else b''
                        valid = (valid and b'**Current Phase:** 4' in later_state
                                 and state.read_bytes() == later_state)
                    else:
                        valid = valid and not state.exists()
                    if scenario == 'host only':
                        development = subprocess.run(['bash', '-euc' if strict else '-c', start],
                                                     cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
                        delivery = subprocess.run(['bash', '-euc' if strict else '-c', handoff],
                                                  cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
                        valid = (valid and development.returncode == delivery.returncode == 0
                                 and not state.parent.exists())
                    if scenario == 'later phase':
                        retry = subprocess.run(['bash', '-euc' if strict else '-c', start],
                                               cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
                        valid = (valid and retry.returncode != 0 and state.read_text() == initial_state
                                 and git('tag') == '')
                    if scenario in ('root lookup failure', 'invalid nested checkout'):
                        for phase_recipe in (start, handoff):
                            stopped = subprocess.run(['bash', '-euc' if strict else '-c', phase_recipe],
                                                     cwd=cwd, env=env, capture_output=True, text=True, timeout=10)
                            message = ('cannot resolve worktree' if scenario == 'root lookup failure'
                                       else 'Cannot resolve the project root')
                            valid = valid and stopped.returncode != 0 and message in stopped.stderr
                    if scenario == 'roadmap only':
                        valid = valid and (state.parent / 'ROADMAP.md').read_text() == 'existing roadmap\n'
                    if scenario in ('missing state', 'roadmap only'):
                        workflow = Path(env['OCTOPUS_WORKFLOW_STATE_DIR'])
                        workflow.mkdir()
                        saved = workflow / 'state.json'
                        saved.write_text('{"current_phase":"define","decisions":[]}\n')
                        before = saved.read_bytes()
                        admission = subprocess.run(['bash', '-euc' if strict else '-c', start],
                                                   cwd=cwd, env=env, capture_output=True,
                                                   text=True, timeout=10)
                        valid = (valid and admission.returncode != 0
                                 and 'Develop project state is missing' in admission.stderr
                                 and saved.read_bytes() == before and not state.exists())
                    if not valid:
                        failures.append(f'{tree}: {scenario}, nested={nested}, strict={strict}, '
                                        f'exit={result.returncode}, tags={git("tag")!r}')
                    checked += 1
print(f'{checked - len(failures)}/{checked} actual checkpoint controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "development recorded incorrect checkpoint or phase state"; fi

test_case "delivery entry rejects missing or unusable required Markdown state"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DELIVERY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root))
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-deliver/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('### STEP 3: Read Prior State', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for shell in ('-c', '-euc'):
        for scenario in ('host only', 'traced host only', 'opted in', 'roadmap only', 'state directory',
                         'dangling state', 'complete Develop', 'invalid Develop status',
                         'missing phase', 'later phase', 'nested Develop', 'nested roadmap',
                         'broken repository', 'incomplete git directory', 'incomplete nested checkout'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                project = Path(temporary)
                cwd = project
                if scenario.startswith('nested'):
                    subprocess.run(['git', 'init', '-q', str(project)], check=True)
                    cwd = project / 'nested path'
                    cwd.mkdir()
                if scenario == 'broken repository':
                    (project / '.git').write_text('gitdir: missing-worktree-metadata\n')
                if scenario == 'incomplete git directory':
                    (project / '.git').mkdir()
                    (project / '.git/HEAD').write_text('ref: refs/heads/main\n')
                if scenario == 'incomplete nested checkout':
                    subprocess.run(['git', 'init', '-q', str(project)], check=True)
                    cwd = project / 'incomplete checkout'
                    (cwd / '.git').mkdir(parents=True)
                    (cwd / '.git/HEAD').write_text('ref: refs/heads/main\n')
                    (cwd / '.octo').mkdir()
                    (cwd / '.octo/ROADMAP.md').write_text('nested project roadmap\n')
                state = project / '.octo/STATE.md'
                if scenario not in ('host only', 'traced host only', 'opted in', 'broken repository',
                                    'incomplete git directory', 'incomplete nested checkout'):
                    state.parent.mkdir()
                if scenario in ('roadmap only', 'nested roadmap'):
                    (state.parent / 'ROADMAP.md').write_text('existing roadmap\n')
                if scenario == 'state directory':
                    state.mkdir()
                if scenario == 'dangling state':
                    state.symlink_to('missing.md')
                if scenario in ('complete Develop', 'invalid Develop status',
                                'missing phase', 'later phase', 'nested Develop'):
                    status = 'invalid' if scenario == 'invalid Develop status' else 'complete'
                    phase = '**Current Phase:** 5\n' if scenario == 'later phase' else '**Current Phase:** 3\n'
                    if scenario == 'missing phase':
                        phase = 'Preserve this report\n'
                    state.write_text(f'# Octo State\n\n**Schema:** 2.0\n{phase}'
                                     '**Current Position:** Development\n'
                                     f'**Status:** {status}\n\n## History\n')
                    initial = state.read_bytes()
                env['OCTOPUS_PROJECT_PERSISTENCE'] = str(scenario == 'opted in').lower()
                recipe_env = dict(env, OCTOPUS_WORKFLOW_STATE_DIR=str(Path(temporary) / 'workflow-state'))
                if scenario == 'traced host only':
                    recipe_env['GIT_TRACE'] = '1'
                result = subprocess.run(['bash', shell, recipe + '\nprintf "delivery entered\\n"'],
                                        cwd=cwd, env=recipe_env, capture_output=True, text=True, timeout=10)
                enters = scenario in ('host only', 'traced host only', 'complete Develop', 'nested Develop')
                checked += 1
                valid = ((result.returncode == 0) == enters
                         and ('delivery entered' in result.stdout) == enters)
                if scenario in ('host only', 'traced host only'):
                    valid = valid and not state.parent.exists()
                elif scenario in ('complete Develop', 'nested Develop'):
                    valid = valid and '**Current Phase:** 4' in state.read_text()
                elif scenario == 'invalid Develop status':
                    valid = valid and state.read_bytes() == initial and 'Invalid status' in result.stderr
                elif scenario in ('missing phase', 'later phase'):
                    error = ('Cannot verify the current project phase' if scenario == 'missing phase'
                             else 'Project state already records phase 5')
                    valid = valid and state.read_bytes() == initial and error in result.stderr
                elif scenario in ('broken repository', 'incomplete git directory', 'incomplete nested checkout'):
                    valid = valid and 'resolve the project root' in result.stderr and not state.parent.exists()
                else:
                    valid = valid and 'Delivery project state' in result.stderr
                if not valid:
                    failures.append(f'{tree}: {scenario}, {shell}, exit={result.returncode}')
print(f'{checked - len(failures)}/{checked} actual delivery entry controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_DELIVERY
then test_pass; else test_fail "delivery entered without required Markdown state"; fi

test_case "Develop and Deliver validate and update the invocation's workflow state from a subdirectory"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_NAMESPACE'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
manager = root / 'scripts/state-manager.sh'
project_tool = root / 'scripts/octo-state.sh'
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    for workflow, phase in (('develop', 3), ('deliver', 4)):
        text = (root / tree / f'flow-{workflow}/SKILL.md').read_text()
        entry = text.split('### STEP 3: Read Prior State', 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', entry, re.S)[1]
        for override in ('default', 'relative directory', 'relative project'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                project = Path(temporary)
                nested = project / 'nested path'
                nested.mkdir()
                env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                           CLAUDE_PLUGIN_DATA=str(project / 'plugin data'))
                env.pop('OCTOPUS_WORKFLOW_STATE_DIR', None)
                env.pop('OCTOPUS_STATE_PROJECT_ROOT', None)

                def run_helper(command, cwd, environment):
                    return subprocess.run(command, cwd=cwd, env=environment, check=True,
                                          capture_output=True, text=True, timeout=10).stdout.strip()

                run_helper(['git', 'init', '-q'], project, env)
                run_helper([project_tool, 'init_project'], project, env)
                run_helper([project_tool, 'update_state', '--phase', str(phase - 1),
                            '--status', 'complete'], project, env)
                markdown = project / '.octo/STATE.md'
                original_markdown = markdown.read_bytes()
                root_state = Path(run_helper([manager, 'state_path'], project, env))
                run_helper([manager, 'init_state'], project, env)
                root_before = root_state.read_bytes()

                if override == 'relative directory':
                    env['OCTOPUS_WORKFLOW_STATE_DIR'] = 'custom state'
                elif override == 'relative project':
                    (nested / 'custom project').mkdir()
                    env['OCTOPUS_STATE_PROJECT_ROOT'] = 'custom project'
                path = Path(run_helper([manager, 'state_path'], nested, env))
                state = nested / path
                run_helper([manager, 'init_state'], nested, env)
                nested_valid = json.loads(state.read_bytes())
                state.write_text(json.dumps(dict(nested_valid, decisions=[{'decision': 7}])))
                invalid_before = state.read_bytes()
                result = subprocess.run(['bash', '-c', recipe], cwd=nested, env=env,
                                        capture_output=True, text=True, timeout=10)
                checked += 1
                if not (result.returncode != 0 and 'decision' in result.stderr
                        and markdown.read_bytes() == original_markdown
                        and root_state.read_bytes() == root_before and state.read_bytes() == invalid_before):
                    failures.append(f'{tree}: {workflow} read the wrong saved decisions with {override}')

                markdown.write_bytes(original_markdown)
                root_state.write_bytes(root_before)
                nested_valid['decisions'] = [{'decision': 'Invocation decision', 'phase': 'define'}]
                state.write_text(json.dumps(nested_valid))
                result = subprocess.run(['bash', '-euc', recipe], cwd=nested, env=env,
                                        capture_output=True, text=True, timeout=10)
                checked += 1
                if not (result.returncode == 0 and 'Invocation decision' in result.stdout
                        and json.loads(state.read_bytes())['current_phase'] == workflow
                        and f'**Current Phase:** {phase}' in markdown.read_text()
                        and root_state.read_bytes() == root_before):
                    failures.append(f'{tree}: {workflow} updated the wrong workflow state with {override}')

print(f'{checked - len(failures)}/{checked} nested workflow state controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_NAMESPACE
then test_pass; else test_fail "workflow entry used a different host state namespace"; fi

test_case "Develop and Deliver dispatch retain the state directory validated at entry"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISPATCH'
from itertools import product
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
skill_root = Path(os.environ.get('WORKFLOW_SKILL_ROOT', root))
manager = root / 'scripts/state-manager.sh'
failures = []
for phase, tree in product(('develop', 'deliver'), ('.claude/skills', 'skills', 'codex-skills')):
    skill = (skill_root / tree / f'flow-{phase}/SKILL.md').read_text()
    entry, dispatch = (
        re.search(r'```bash\n(.*?)\n```', skill.split(heading, 1)[1], re.S)[1]
        for heading in ('### STEP 3:', '### STEP 4:')
    )
    # Run the orchestrator's actual state initialization without calling providers.
    dispatch = dispatch.split('REPORT_STATUS=0', 1)[0]
    request = 'implementation' if phase == 'develop' else 'validation'
    provider_call = f'{phase} "<user\'s {request} request>"'
    assert dispatch.count(provider_call) == 1, tree
    dispatch = dispatch.replace(provider_call, f'--dry-run init-workflow {phase}')
    dispatch += '\nrm -f "$RUN_MARKER"\nexit "$RUN_STATUS"\n'

    for override in ('default', 'relative project', 'relative directory'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary) / 'checkout'
            nested = project / 'nested path'
            nested.mkdir(parents=True)
            env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
            for name in ('OCTOPUS_STATE_PROJECT_ROOT', 'OCTOPUS_WORKFLOW_STATE_DIR'):
                env.pop(name, None)
            workspace = Path(temporary) / 'host data'
            home = Path(temporary) / 'home'
            home.mkdir()
            env.update(CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                       CLAUDE_PLUGIN_DATA=str(workspace), HOME=str(home),
                       GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                       OCTOPUS_PROJECT_PERSISTENCE='false')
            subprocess.run(['git', 'init', '-q'], cwd=project, env=env, check=True, timeout=10)
            if override == 'relative project':
                (nested / 'custom project').mkdir()
                env['OCTOPUS_STATE_PROJECT_ROOT'] = 'custom project'
            elif override == 'relative directory':
                env['OCTOPUS_WORKFLOW_STATE_DIR'] = '../custom state'

            def run(*args):
                return subprocess.check_output(args, cwd=nested, env=env, text=True, timeout=15)

            run(manager, 'init_state')
            run(manager, 'write_decision', 'define', 'use the saved namespace', 'test')
            saved = (nested / run(manager, 'state_path').strip()).resolve()
            entry_output = run('bash', '-euc', entry)
            assert 'use the saved namespace' in entry_output, (tree, override, entry_output)
            key = f'{phase.upper()}_WORKFLOW_STATE_DIR'
            for line in entry_output.splitlines():
                if line.startswith(key + '='):
                    env[key] = shlex.split(line.split('=', 1)[1])[0]
            before = saved.read_bytes()
            run('bash', '-euc', dispatch)
            states = {path.resolve() for path in (workspace / 'projects').glob('*/state.json')}
            if override == 'relative directory':
                states.add(saved)
            if states != {saved} or saved.read_bytes() != before:
                failures.append(f'{tree}: {phase} dispatch changed or split {override} state')

for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_DISPATCH
then test_pass; else test_fail "workflow dispatched with a different host state directory"; fi

test_case "project updates use a writable lock file and reject linked locks"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LOCK'
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    fixture = Path(temporary)
    state_tool = root / 'scripts/octo-state.sh'
    subprocess.run([state_tool, 'init_project'], cwd=fixture, check=True, capture_output=True, timeout=5)
    lock = fixture / '.octo/.state-writer.lock'
    state = fixture / '.octo/STATE.md'
    initial = state.read_bytes()
    target = fixture / 'other-file'
    target.write_text('preserve\n')
    for make_link in (lock.symlink_to, lambda source: os.link(source, lock)):
        make_link(target)
        result = subprocess.run([state_tool, 'update_state', '--phase', '3'], cwd=fixture,
                                capture_output=True, timeout=5)
        assert result.returncode != 0 and state.read_bytes() == initial
        assert target.read_text() == 'preserve\n'
        lock.unlink()

    check_descriptor = """
import fcntl
import os
import sys

target = os.stat(sys.argv[1])
for descriptor in range(3, 64):
    try:
        if not os.path.samestat(target, os.fstat(descriptor)):
            continue
    except OSError:
        continue
    assert (fcntl.fcntl(descriptor, fcntl.F_GETFL) & os.O_ACCMODE) == os.O_RDWR
    break
else:
    sys.exit('Project state writer did not inherit the lock descriptor')
"""
    subprocess.run([sys.executable, '-I', root / 'scripts/helpers/project-state-lock.py',
                    lock, sys.executable, '-I', '-c', check_descriptor, lock],
                   cwd=fixture, check=True, timeout=5)
    lock.unlink()
    for mask, expected_mode in ((0o077, 0o600), (0o007, 0o660)):
        subprocess.run([state_tool, 'update_state', '--phase', '3'], cwd=fixture,
                       check=True, capture_output=True, timeout=5, umask=mask)
        assert stat.S_IMODE(lock.stat().st_mode) == expected_mode
        lock.unlink()
PY_LOCK
then test_pass; else test_fail "project lock was unsafe or not opened for writing"; fi
test_summary
