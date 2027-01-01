#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'develop-checkpoint-failures
        develop-state-failures
        task-resume-admission' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
develop-checkpoint-failures)
# Execute authored/generated checkpoint recipes against real Git and Markdown state.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Develop checkpoint failures"
test_case "checkpoint completion respects project persistence and records Development"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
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
             'phase advances after tag', 'root lookup failure', 'invalid nested checkout',
             'revision moves before tag', 'revision moves during tag', 'revision moves after tag',
             'detached HEAD')
moving_revisions = ('revision moves before tag', 'revision moves during tag', 'revision moves after tag')
bad_timestamps = {
    'failed timestamp': 'exit 7',
    'failed timestamp with output': 'printf "20261117-071700\\n"; exit 7',
    'empty timestamp': 'exit 0',
    'malformed timestamp': 'printf "invalid\\n"',
}
scenarios += tuple(bad_timestamps)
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
                    checkpoint_date = bad_timestamps.get(scenario, 'printf "20261117-071700\\n"')
                    if scenario == 'revision moves before tag':
                        checkpoint_date = (
                            'git commit --allow-empty -qm "concurrent change" && ' + checkpoint_date
                        )
                    date.write_text('#!/bin/sh\n'
                                    'if [ "$1" = -u ]; then printf "2026-11-17T07:17:00Z\\n"; '
                                    f'else {checkpoint_date}; fi\n')
                    date.chmod(0o755)
                    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
                    env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
                               GIT_AUTHOR_NAME='Fixture', GIT_AUTHOR_EMAIL='fixture@example.invalid',
                               GIT_COMMITTER_NAME='Fixture', GIT_COMMITTER_EMAIL='fixture@example.invalid',
                               CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                               OCTOPUS_WORKFLOW_STATE_DIR=str(Path(temporary) / 'workflow'),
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
                    if scenario in ('revision moves during tag', 'revision moves after tag'):
                        env['FIXTURE_GIT'] = shutil.which('git')
                        git_wrapper = binaries / 'git'
                        run_tag = '"$FIXTURE_GIT" "$@" || exit $?'
                        advance = '"$FIXTURE_GIT" commit --allow-empty -qm "concurrent change" || exit $?'
                        steps = (advance, run_tag) if scenario == 'revision moves during tag' else (run_tag, advance)
                        git_wrapper.write_text(
                            '#!/bin/sh\n'
                            'if [ "$1" = tag ] && [ "$#" -gt 1 ]; then\n'
                            + ''.join(f'  {step}\n' for step in steps)
                            + 'else\n  exec "$FIXTURE_GIT" "$@"\nfi\n')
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
                        admitted_head = git('rev-parse', 'HEAD')
                        if scenario == 'detached HEAD':
                            git('switch', '--detach', admitted_head)
                    if scenario == 'tag collision':
                        git('tag', '-a', tag, '-m', 'preserve existing checkpoint')
                    before_tags = git('show-ref', '--tags') if scenario == 'tag collision' else ''
                    state = project / '.octo/STATE.md'
                    initial_state = ('# Octo State\n\n**Schema:** 2.0\n**Current Phase:** 2\n'
                                     '**Current Position:** Definition\n**Status:** in_progress\n'
                                     '\n## History\n\n- earlier note\n')
                    if (scenario in ('existing state', 'Git trace', 'opted in', 'unsupported history',
                                     'later phase', 'phase advances after tag', *moving_revisions)
                            or scenario in bad_phase_headers or scenario in bad_timestamps):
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
                    completes = scenario in ('host only', 'existing state', 'Git trace', 'opted in', 'detached HEAD')
                    valid = ((result.returncode == 0) == completes
                             and ('recipe completed' in result.stdout) == completes)
                    if completes or scenario in ('unsupported history', 'phase advances after tag',
                                                 'revision moves during tag', 'revision moves after tag'):
                        valid = valid and git('tag') == tag
                        valid = valid and git('rev-parse', tag + '^{}') == admitted_head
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
                    elif scenario in bad_timestamps:
                        valid = (valid and state.read_text() == initial_state
                                 and 'could not determine the checkpoint timestamp' in result.stderr)
                    elif scenario in moving_revisions:
                        valid = (valid and state.read_text() == initial_state
                                 and git('rev-parse', 'HEAD') != admitted_head
                                 and 'Develop stopped: HEAD changed' in result.stderr)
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

test_case "delivery entry rejects invalid project state or saved decisions before phase writes"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DELIVERY'
import json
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
native_trees = ('.claude/skills', 'skills', 'codex-skills')
bad_decisions = ('decision object instead of array', 'null decision record')
project_cases = ('host only', 'traced host only', 'opted in', 'roadmap only', 'state directory',
                 'dangling state', 'complete Develop', 'invalid Develop status',
                 'missing phase', 'later phase', 'nested Develop', 'nested roadmap',
                 'broken repository', 'incomplete git directory', 'incomplete nested checkout')
for tree in (*native_trees, 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'flow-deliver/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('### STEP 3: Read Prior State', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    scenarios = (*project_cases, *bad_decisions) if tree in native_trees else bad_decisions
    for shell in ('-c', '-euc'):
        for scenario in scenarios:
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
                workflow_state = project / 'workflow/state.json'
                malformed_decisions = scenario in bad_decisions
                if scenario not in ('host only', 'traced host only', 'opted in', 'broken repository',
                                    'incomplete git directory', 'incomplete nested checkout'):
                    state.parent.mkdir()
                if scenario in ('roadmap only', 'nested roadmap'):
                    (state.parent / 'ROADMAP.md').write_text('existing roadmap\n')
                if scenario == 'state directory':
                    state.mkdir()
                if scenario == 'dangling state':
                    state.symlink_to('missing.md')
                if malformed_decisions or scenario in ('complete Develop', 'invalid Develop status',
                                                        'missing phase', 'later phase', 'nested Develop'):
                    status = 'invalid' if scenario == 'invalid Develop status' else 'complete'
                    phase = '**Current Phase:** 5\n' if scenario == 'later phase' else '**Current Phase:** 3\n'
                    if scenario == 'missing phase':
                        phase = 'Preserve this report\n'
                    state.write_text(f'# Octo State\n\n**Schema:** 2.0\n{phase}'
                                     '**Current Position:** Development\n'
                                     f'**Status:** {status}\n\n## History\n')
                    initial = state.read_bytes()
                if malformed_decisions:
                    decision = {'phase': 'develop', 'decision': 'Keep the previous choice'}
                    decisions = {'previous': decision} if scenario == 'decision object instead of array' else [decision, None]
                    workflow_state.parent.mkdir()
                    workflow_state.write_text(json.dumps({
                        'current_workflow': 'flow-develop', 'current_phase': 'develop',
                        'decisions': decisions, 'context': {},
                    }))
                    initial_workflow_state = workflow_state.read_bytes()
                recipe_env = dict(env, OCTOPUS_PROJECT_PERSISTENCE=str(scenario == 'opted in').lower(),
                                  OCTOPUS_WORKFLOW_STATE_DIR=str(workflow_state.parent))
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
                    valid = (valid and '**Current Phase:** 4' in state.read_text()
                             and json.loads(workflow_state.read_text())['current_phase'] == 'deliver')
                elif malformed_decisions:
                    valid = (valid and state.read_bytes() == initial
                             and workflow_state.read_bytes() == initial_workflow_state
                             and 'Expected a workflow decision' in result.stderr
                             and 'Validation Context Summary:' not in result.stdout)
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
then test_pass; else test_fail "delivery advanced without valid project state and decisions"; fi

test_case "project updates use a writable lock file and reject linked locks"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LOCK'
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
;;

develop-state-failures)
# Run the production Develop state recipe under failed writes and partial retries.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Develop implementation state failures"
test_case "Develop stops before dispatch when prior workflow state cannot be loaded"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_PREFLIGHT'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
trees = ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
operations = ('init_state', 'get_decisions', 'get_context discover', 'get_context define', 'set_current_workflow')
failures = []
checked = 0
with tempfile.TemporaryDirectory(dir=scratch) as directory:
    project = Path(directory)
    fixture = project / 'fixture'
    manager = fixture / 'scripts/state-manager.sh'
    manager.parent.mkdir(parents=True)
    manager.write_text("""#!/bin/bash
operation="$1"
if [[ "$operation" == get_context ]]; then operation="$1 $2"; fi
printf '%s\n' "$operation" >> "$STATE_CALLS"
if [[ "$FAIL_OPERATION" == real-init ]]; then exec "$REAL_STATE_MANAGER" "$@"; fi
[[ "$operation" != "$FAIL_OPERATION" ]] || exit 23
case "$operation" in
    get_decisions) printf '%s\n' '[{"decision":"Saved decision"}]' ;;
    'get_context discover') printf '%s\n' 'Saved discovery' ;;
    'get_context define') printf '%s\n' 'Saved scope' ;;
esac
""")
    manager.chmod(0o755)
    project_state_tool = fixture / 'scripts/octo-state.sh'
    project_state_tool.write_text('#!/bin/sh\n[ "$1" = project_root ] && pwd -P\n')
    project_state_tool.chmod(0o755)
    state = project / 'state'
    (state / 'state.json').mkdir(parents=True)
    calls = project / 'calls'
    for tree in trees:
        entry = (root / tree / 'flow-develop/SKILL.md').read_text()
        recipe = re.search(r'```bash\n(.*?)\n```', entry.split('### STEP 3: Read Prior State', 1)[1], re.S)[1]
        for options in (('-c',), ('-euo', 'pipefail', '-c')):
            for failing in ('none', 'real-init', *operations):
                calls.write_text('')
                env = dict(os.environ, OCTO_ROOT=str(fixture), CLAUDE_PLUGIN_ROOT=str(fixture),
                           CODEX_PLUGIN_ROOT=str(fixture), OCTOPUS_WORKFLOW_STATE_DIR=str(state),
                           REAL_STATE_MANAGER=str(root / 'scripts/state-manager.sh'),
                           STATE_CALLS=str(calls), FAIL_OPERATION=failing)
                program = recipe + '\nprintf "dispatch reached: %s\\n" "$prior_decisions"'
                if options[0] == '-euo':
                    program = '(\n' + program + '\n) && exit 0; exit $?'
                result = subprocess.run(['bash', *options, program], cwd=project, env=env,
                                        text=True, capture_output=True, timeout=10)
                success = failing == 'none'
                if success:
                    expected = operations
                elif failing == 'real-init':
                    expected = ('init_state',)
                else:
                    expected = operations[:operations.index(failing) + 1]
                observed = tuple(calls.read_text().splitlines())
                if not ((result.returncode == 0) == success and observed == expected
                        and all((value in result.stdout) == success for value in
                                ('dispatch reached', 'Saved decision', 'Saved discovery', 'Saved scope'))
                        and (failing != 'real-init' or 'not a regular file' in result.stderr)):
                    failures.append(f'{tree}: {options=} {failing=} exit={result.returncode} calls={observed}')
                checked += 1
    assert (state / 'state.json').is_dir(), 'initialization modified the existing directory'
print(f'{checked - len(failures)}/{checked} Develop preflight controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_PREFLIGHT
then test_pass; else test_fail "Develop continued without its saved workflow state"; fi
test_case "Develop reads saved state before advancing either phase record"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ADMISSION'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
trees = ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
decision = {'phase': 'define', 'decision': 'Keep the saved choice'}
scenarios = {
    'non-list decisions': ({'one': decision}, {}),
    'malformed decision entry': ([decision, None], {}),
    'malformed context': ([decision], {'discover': []}),
    'legacy null decisions': (None, {}),
    'valid decisions': ([decision], {}),
}
failures = []
checked = 0
for tree in trees:
    entry = (root / tree / 'flow-develop/SKILL.md').read_text()
    step = entry.split('### STEP 3: Read Prior State', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', step, re.S)[1]
    for options in (('-c',), ('-euo', 'pipefail', '-c')):
        for scenario, (decisions, context) in scenarios.items():
            with tempfile.TemporaryDirectory(dir=scratch) as directory:
                project = Path(directory)
                markdown = project / '.octo/STATE.md'
                markdown.parent.mkdir()
                markdown.write_text('# Octo State\n\n**Schema:** 2.0\n**Current Phase:** 2\n'
                                    '**Current Position:** Definition\n**Status:** complete\n\n## History\n')
                workflow = project / 'workflow/state.json'
                workflow.parent.mkdir()
                workflow.write_text(json.dumps({'current_workflow': 'flow-define',
                                                'current_phase': 'define',
                                                'decisions': decisions, 'context': context}))
                before = (markdown.read_bytes(), workflow.read_bytes())
                env = dict(os.environ, OCTO_ROOT=str(root), CLAUDE_PLUGIN_ROOT=str(root),
                           CODEX_PLUGIN_ROOT=str(root), OCTOPUS_WORKFLOW_STATE_DIR=str(workflow.parent))
                result = subprocess.run(['bash', *options, recipe + '\nprintf "dispatch reached\\n"'],
                                        cwd=project, env=env, text=True, capture_output=True, timeout=10)
                if scenario in ('legacy null decisions', 'valid decisions'):
                    valid = (result.returncode == 0 and 'dispatch reached' in result.stdout
                             and '**Current Phase:** 3' in markdown.read_text()
                             and json.loads(workflow.read_text())['current_phase'] == 'develop')
                else:
                    valid = (result.returncode != 0 and 'dispatch reached' not in result.stdout
                             and before == (markdown.read_bytes(), workflow.read_bytes()))
                if not valid:
                    failures.append(f'{tree}: {options=} {scenario=} exit={result.returncode}')
                checked += 1
print(f'{checked - len(failures)}/{checked} actual Develop phase-state controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_ADMISSION
then test_pass; else test_fail "Develop changed phase state before validating saved inputs"; fi
test_case "Develop requires a readable report and stops after a failed state write"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'flow-develop/SKILL.md'
    step = entry.read_text().split('### STEP 6: Update State', 1)[1].split('### STEP 7:', 1)[0]
    reference_link = 'references/reference.md#record-develop-state'
    assert reference_link in step, f'{tree}: Step 6 must direct callers to the state recipe'
    reference_path = entry.parent / reference_link.split('#', 1)[0]
    section = reference_path.read_text().split('## Record Develop state', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for strict in (False, True):
        for report in ('with-decision', 'without-decision', 'no-approach', 'long-report',
                       'missing', 'unset', 'directory', 'read-error'):
            report_ok = report in ('with-decision', 'without-decision', 'no-approach', 'long-report')
            operations = ['update_context', 'update_metrics'] if report_ok else []
            if report == 'with-decision':
                operations.insert(0, 'write_decision')
            for failing in ['none'] + operations:
                with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                    temporary = Path(temporary)
                    plugin = temporary / 'plugin'
                    (plugin / 'scripts').mkdir(parents=True)
                    calls = temporary / 'calls'
                    helper = plugin / 'scripts/state-manager.sh'
                    helper.write_text('#!/bin/sh\n'
                                      'printf "%s\\n" "$1" >> "$STATE_CALLS"\n'
                                      '[ "$1" != "$FAIL_OPERATION" ] || exit 23\n')
                    helper.chmod(0o755)
                    synthesis = temporary / 'synthesis.md'
                    if report_ok:
                        report_text = {
                            'with-decision': '## Implementation\nimplemented the request\n',
                            'without-decision': '## Implementation\nplain design description\n',
                            'no-approach': '# Results\nThe changes passed their tests.\n',
                            'long-report': '## Approach\nplain design description\n' +
                                           ('Detailed results\n' * 20000) +
                                           '## Implementation\nimplemented out of scope\n',
                        }[report]
                        synthesis.write_text(report_text)
                    elif report == 'directory':
                        synthesis.mkdir()
                    elif report == 'read-error':
                        synthesis.write_text('## Implementation\nimplemented before the read error\n')
                    env = dict(os.environ, OCTO_ROOT=str(plugin), CLAUDE_PLUGIN_ROOT=str(plugin),
                               CODEX_PLUGIN_ROOT=str(plugin), SYNTHESIS_FILE=str(synthesis),
                               STATE_CALLS=str(calls), FAIL_OPERATION=failing)
                    if report == 'unset':
                        env.pop('SYNTHESIS_FILE')
                    # Tool hosts may evaluate a whole recipe as a conditional;
                    # that disables errexit even when the shell used -e.
                    for conditional in (False, True):
                        if calls.exists():
                            calls.unlink()
                        program = recipe + '\nprintf "completion reached\\n"'
                        if report == 'read-error':
                            # Model a reader that fails after returning a valid-looking prefix.
                            program = 'cat() { command cat "$@"; return 23; }\n' + program
                        if conditional:
                            program = '(\n' + program + '\n) && exit 0; exit $?'
                        options = ['-eu', '-o', 'pipefail'] if strict else []
                        result = subprocess.run(['bash', *options, '-c', program],
                                                env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                        observed = calls.read_text().splitlines() if calls.exists() else []
                        expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                        should_complete = report_ok and failing == 'none'
                        valid = ((result.returncode == 0) == should_complete and observed == expected and
                                 ('completion reached' in result.stdout) == should_complete and
                                 (report_ok or 'readable synthesis from Step 4' in result.stderr
                                  or (report == 'read-error' and 'Cannot read the Develop synthesis' in result.stderr)))
                        if not valid:
                            failures.append(f'{tree}: fail={failing}, report={report}, '
                                            f'strict={strict}, conditional={conditional}, '
                                            f'exit={result.returncode}, writes={observed}')
                        checked += 1
print(f'{checked - len(failures)}/{checked} actual state-write controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Develop report admission or implementation-state writes failed"; fi
test_summary
;;

task-resume-admission)
# Execute task-resume selection with inert native task tools.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Task resume dependency admission"
test_case "resume starts only a currently unblocked pending task"
if python3 -I -B - "$PROJECT_ROOT" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys
import unittest

root = Path(sys.argv[1])
entries = [root / '.claude/skills/skill-task-management-v2/SKILL.md']
entries.extend(root / tree / 'skill-task-management/SKILL.md' for tree in
               ('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'))


class ResumeAdmission(unittest.TestCase):
    def test_selection(self):
        cases = [
            ('blocked first', [{'id': 'blocked', 'status': 'pending', 'blockedBy': ['dep']},
                               {'id': 'ready', 'status': 'pending', 'blockedBy': []}], 'ready', None),
            ('all blocked', [{'id': 'blocked', 'status': 'pending', 'blockedBy': ['dep']}], None, 'blocked'),
            ('no pending', [], None, 'pending'),
            ('other statuses', [{'id': 'done', 'status': 'completed'},
                                {'id': 'ready', 'status': 'pending'}], 'ready', None),
            ('missing dependency field', [{'id': 'ready', 'status': 'pending'}], 'ready', None),
        ]
        for entry in entries:
            text = entry.read_text().split('#### Step 4: Execute Based on Choice', 1)[1]
            recipe = re.search(r'```javascript\n(.*?)\n\s*```', text, re.S)[1]
            for label, tasks, expected, message in cases:
                with self.subTest(entry=str(entry), scenario=label):
                    self.check(recipe, tasks, tasks, expected, message)
            with self.subTest(entry=str(entry), scenario='changed while choosing'):
                self.check(recipe, [{'id': 'formerly-ready', 'status': 'pending'}],
                           [{'id': 'formerly-ready', 'status': 'pending', 'blockedBy': ['dep']}],
                           None, 'blocked')

    def test_resume_confirms_start_before_work(self):
        tasks = [{'id': 'ready', 'status': 'pending', 'subject': 'Ready task'}]
        for entry in entries:
            text = entry.read_text().split('#### Step 4: Execute Based on Choice', 1)[1]
            recipe = re.search(r'```javascript\n(.*?)\n\s*```', text, re.S)[1]
            for outcome, message in (
                ('refused', 'could not start'),
                ('unrecorded', 'could not confirm start'),
                ('removed', 'could not confirm start'),
                ('blocked', 'could not confirm start'),
                ('unavailable', 'task list unavailable'),
            ):
                with self.subTest(entry=str(entry), outcome=outcome):
                    self.check(recipe, tasks, tasks, 'ready', message, outcome)

    def test_resume_recovers_a_persisted_start_after_readback_fails(self):
        tasks = [
            {'id': 'ready', 'status': 'pending', 'subject': 'Ready task'},
            {'id': 'later', 'status': 'pending', 'subject': 'Later task'},
        ]
        for entry in entries:
            text = entry.read_text().split('#### Step 4: Execute Based on Choice', 1)[1]
            recipe = re.search(r'```javascript\n(.*?)\n\s*```', text, re.S)[1]
            for outcome, message in (
                ('retry', 'Proceeding with: Ready task'),
                ('retry-blocked', 'Task ready is blocked by review.'),
                ('retry-multiple', 'Multiple tasks are in progress'),
            ):
                with self.subTest(entry=str(entry), outcome=outcome):
                    self.check(recipe, tasks, tasks, 'ready', message, outcome)

    def test_proceed_refreshes_after_completing_the_current_task(self):
        before = [
            {'id': 'current', 'status': 'in_progress'},
            {'id': 'dependent', 'status': 'pending', 'blockedBy': ['current']},
            {'id': 'later', 'status': 'pending', 'blockedBy': []},
        ]
        cases = [
            ('newly unblocked', [{'id': 'dependent', 'status': 'pending', 'blockedBy': []},
                                 before[2]], None, 'dependent', None),
            ('still blocked', [
                {'id': 'dependent', 'status': 'pending', 'blockedBy': ['other', 'review']},
                {'id': 'followup', 'status': 'pending', 'blockedBy': ['dependent']},
            ], None, None, 'blocked'),
            ('empty', [], None, None, 'pending'),
            ('completion refused', before, 'completed', None, 'could not complete'),
            ('start refused', [before[2]], 'in_progress', 'later', 'could not start'),
            ('completion not recorded', before, 'unrecorded:completed', None, 'could not confirm completion'),
            ('start not recorded', [before[2]], 'unrecorded:in_progress', 'later', 'could not confirm start'),
            ('another task is already active', [
                {'id': 'existing', 'status': 'in_progress'}, before[2],
            ], None, None, 'task existing is still in progress'),
            ('start readback has a new blocker', [before[2]], 'new-blocker', 'later',
             'could not confirm start'),
            ('retry after missing start readback', [before[2]], 'lost-readback', 'later',
             'completion has not been confirmed'),
        ]
        for entry in entries:
            section = entry.read_text().split('### 4. Proceeding to Next Steps', 1)[1]
            recipes = re.findall(r'```javascript\n(.*?)\n```', section.split('#### Step 3:', 1)[0], re.S)
            self.assertEqual(len(recipes), 2)
            for label, after, refused, expected, message in cases:
                with self.subTest(entry=str(entry), scenario=label):
                    harness = f'const before = {json.dumps(before)}, after = {json.dumps(after)};\n'
                    harness += f'const refused = {json.dumps(refused)};\n'
                    harness += '''const updates = [], messages = [];
let state = before;
let loseReadback = false;
const TaskList = () => {
  if (loseReadback) {
    loseReadback = false;
    throw new Error('Task list unavailable');
  }
  return state;
};
const TaskUpdate = change => {
  updates.push(change);
  if (change.status === refused) return { success: false };
  if (`unrecorded:${change.status}` === refused) return { success: true };
  if (change.status === 'completed') {
    state = [{ ...before[0], status: 'completed' }, ...after];
  } else {
    state = state.map(task => task.id === change.taskId ? { ...task, status: change.status } : task);
    if (refused === 'new-blocker') {
      state = state.map(task => task.id === change.taskId ? { ...task, blockedBy: ['review'] } : task);
    }
    loseReadback = refused === 'lost-readback';
  }
  return { success: true };
};
const console = {log: text => messages.push(text)};
'''
                    harness += 'function proceed(confirmedCompletedTaskId) {\ntry {\n'
                    harness += '\n'.join(recipes) + '\n} catch (error) { messages.push(error.message); }\n}\n'
                    harness += "proceed('current');\nif (refused === 'lost-readback') proceed('');\n"
                    harness += '\nprocess.stdout.write(JSON.stringify({updates, messages}));\n'
                    result = subprocess.run(['node', '-e', harness], capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    data = json.loads(result.stdout)
                    updates = [{'taskId': 'current', 'status': 'completed'}]
                    if expected:
                        updates.append({'taskId': expected, 'status': 'in_progress'})
                    self.assertEqual(data['updates'], updates)
                    if message:
                        self.assertIn(message, ' '.join(data['messages']).lower())
                    self.assertEqual(any('Proceeding with:' in msg for msg in data['messages']),
                                     expected is not None and refused is None)
                    self.assertEqual(any(msg.startswith('✓ ') for msg in data['messages']),
                                     refused not in ('completed', 'unrecorded:completed'))
                    if label == 'still blocked':
                        self.assertIn('Task dependent is blocked by other, review.', data['messages'])
                        self.assertIn('Task followup is blocked by dependent.', data['messages'])

    def check(self, recipe, old_tasks, current_tasks, expected, message, outcome='started'):
        harness = 'const pending = ' + json.dumps(old_tasks) + '.filter(t => t.status === "pending");\n'
        harness += 'let state = ' + json.dumps(current_tasks) + ';\n'
        harness += 'const outcome = ' + json.dumps(outcome) + ';\n'
        harness += '''const updates = [], messages = [];
let failReadback = false;
const TaskList = () => {
  if (failReadback) {
    failReadback = false;
    throw new Error('Task list unavailable');
  }
  return state;
};
const TaskUpdate = change => {
  updates.push(change);
  if (outcome === 'refused') return { success: false };
  if (outcome === 'unrecorded') return { success: true };
  if (outcome === 'removed') {
    state = state.filter(task => task.id !== change.taskId);
  } else {
    state = state.map(task => task.id === change.taskId
      ? { ...task, status: change.status, blockedBy: outcome === 'blocked' ? ['review'] : [] }
      : task);
  }
  failReadback = outcome === 'unavailable' || outcome.startsWith('retry');
  return { success: true };
};
const console = {log: text => messages.push(text)};
'''
        harness += 'function resume() { try {\n' + recipe + '\n} catch (error) { messages.push(error.message); } }\n'
        harness += '''resume();
if (outcome.startsWith('retry')) {
  if (outcome === 'retry-blocked') {
    state = state.map(task => task.id === 'ready' ? {...task, blockedBy: ['review']} : task);
  }
  if (outcome === 'retry-multiple') {
    state = state.map(task => task.id === 'later' ? {...task, status: 'in_progress'} : task);
  }
  resume();
}
process.stdout.write(JSON.stringify({updates, messages}));
'''
        result = subprocess.run(['node', '-e', harness], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data['updates'], [] if expected is None else
                         [{'taskId': expected, 'status': 'in_progress'}])
        if message:
            self.assertIn(message.lower(), ' '.join(data['messages']).lower())
        if outcome.startswith('retry'):
            self.assertEqual(data['messages'][0], 'Task list unavailable')
        self.assertEqual(any(msg.startswith('Proceeding with:') for msg in data['messages']),
                         expected is not None and outcome in ('started', 'retry'))


unittest.main(argv=[sys.argv[0]], verbosity=2)
PY
then test_pass; else test_fail "resume ignored dependencies, stale state, or an empty queue"; fi
test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
