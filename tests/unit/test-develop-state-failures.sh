#!/usr/bin/env bash
# Run the production Develop state recipe under failed writes and partial retries.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Develop implementation state failures"
test_case "failed state writes stop before later writes or completion"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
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
    entry = root / tree / 'flow-develop/SKILL.md'
    if not entry.exists():
        continue
    section = entry.read_text().split('### STEP 6: Update State', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for strict in (False, True):
        for with_decision in (False, True):
            operations = (['write_decision'] if with_decision else []) + ['update_context', 'update_metrics']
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
                    synthesis.write_text('## Implementation\n' +
                                         ('implemented the request\n' if with_decision else 'plain design description\n'))
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                               SYNTHESIS_FILE=str(synthesis), STATE_CALLS=str(calls), FAIL_OPERATION=failing,
                               DEVELOP_WORKFLOW_STATE_DIR=str(temporary / 'host-state'))
                    # Tool hosts may evaluate a whole recipe as a conditional;
                    # that disables errexit even when the shell used -e.
                    for conditional in (False, True):
                        if calls.exists():
                            calls.unlink()
                        program = recipe + '\nprintf "completion reached\\n"'
                        if conditional:
                            program = '(\n' + program + '\n) && exit 0; exit $?'
                        result = subprocess.run(['bash', '-euc' if strict else '-c', program],
                                                env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                        observed = calls.read_text().splitlines() if calls.exists() else []
                        expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                        valid = ((result.returncode == 0) == (failing == 'none') and observed == expected and
                                 ('completion reached' in result.stdout) == (failing == 'none'))
                        if not valid:
                            failures.append(f'{tree}: fail={failing}, decision={with_decision}, '
                                            f'strict={strict}, conditional={conditional}, '
                                            f'exit={result.returncode}, writes={observed}')
                        checked += 1
print(f'{checked - len(failures)}/{checked} actual state-write controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Develop continued after failed implementation-state writes"; fi

test_case "Develop completion writes to the selected namespace after origin changes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_NAMESPACE'
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
manager = root / 'scripts/state-manager.sh'
failures = []
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-develop/SKILL.md').read_text()
    entry, completion = (
        re.search(r'```bash\n(.*?)\n```', text.split(heading, 1)[1], re.S)[1]
        for heading in ('### STEP 3: Read Prior State', '### STEP 6: Update State')
    )
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        for name in ('OCTOPUS_WORKFLOW_STATE_DIR', 'OCTOPUS_STATE_PROJECT_ROOT'):
            env.pop(name, None)
        env.update(CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                   CLAUDE_PLUGIN_DATA=str(project / 'host data'), OCTOPUS_PROJECT_PERSISTENCE='false',
                   GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')

        def run(*args):
            return subprocess.check_output(args, cwd=project, env=env, text=True, timeout=10)

        run('git', 'init', '-q')
        entry_output = run('bash', '-euc', entry)
        saved = Path(run(manager, 'state_path').strip())
        assignment = re.search(r'^DEVELOP_WORKFLOW_STATE_DIR=(.+)$', entry_output, re.M)
        assert assignment, entry_output
        env['DEVELOP_WORKFLOW_STATE_DIR'] = shlex.split(assignment[1])[0]

        run('git', 'config', 'remote.origin.url', 'https://example.invalid/renamed.git')
        run(manager, 'init_state')
        other = Path(run(manager, 'state_path').strip())
        assert other != saved
        other_before = other.read_bytes()
        synthesis = project / 'synthesis.md'
        synthesis.write_text('## Implementation\nusing PostgreSQL\n')
        env['SYNTHESIS_FILE'] = str(synthesis)
        run('bash', '-euc', completion)
        updated = json.loads(saved.read_bytes())
        if (other.read_bytes() != other_before
                or 'using PostgreSQL' not in (updated['context']['develop'] or '')
                or updated['metrics']['phases_completed'] != 1
                or not any(item['phase'] == 'develop' for item in updated['decisions'])):
            failures.append(tree)
if failures:
    raise SystemExit('Develop wrote completion to the wrong state in: ' + ', '.join(failures))
print('3/3 Develop completion namespace controls passed')
PY_NAMESPACE
then test_pass; else test_fail "Develop did not preserve the selected state directory"; fi

test_case "phase entry uses the host state and project checkout that passed validation"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ENTRY'
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
manager = root / 'scripts/state-manager.sh'
project_tool = root / 'scripts/octo-state.sh'
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    for flow, phase in (('develop', 3), ('deliver', 4)):
        text = (root / tree / f'flow-{flow}/SKILL.md').read_text()
        heading = '### STEP 3: Read Prior State'
        recipe = re.search(r'```bash\n(.*?)\n```', text.split(heading, 1)[1], re.S)[1]
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            fixture = Path(temporary).resolve()
            project = fixture / 'outer checkout'
            nested = project / 'nested checkout'
            nested.mkdir(parents=True)
            plugin = fixture / 'plugin'
            (plugin / 'scripts').mkdir(parents=True)
            (plugin / 'scripts/octo-state.sh').symlink_to(project_tool)
            wrapper = plugin / 'scripts/state-manager.sh'
            wrapper.write_text(
                '#!/usr/bin/env bash\n'
                'if [[ "$1" == state_path ]]; then\n'
                '  "$REAL_STATE_MANAGER" "$@" || exit\n'
                '  git init -q || exit\n'
                '  git config remote.origin.url https://example.invalid/nested.git || exit\n'
                'else\n'
                '  exec "$REAL_STATE_MANAGER" "$@"\n'
                'fi\n'
            )
            wrapper.chmod(0o755)
            env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
            for key in ('OCTOPUS_WORKFLOW_STATE_DIR', 'OCTOPUS_STATE_PROJECT_ROOT'):
                env.pop(key, None)
            env.update(CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                       REAL_STATE_MANAGER=str(manager), CLAUDE_PLUGIN_DATA=str(fixture / 'host data'),
                       OCTOPUS_PROJECT_PERSISTENCE='true', GIT_CONFIG_GLOBAL=os.devnull,
                       GIT_CONFIG_NOSYSTEM='1')

            def run(cwd, *args):
                return subprocess.check_output(args, cwd=cwd, env=env, text=True, timeout=10)

            run(project, 'git', 'init', '-q')
            run(project, project_tool, 'init_project')
            run(project, project_tool, 'update_state', '--phase', str(phase - 1),
                '--status', 'complete')
            shutil.copytree(project / '.octo', nested / '.octo')
            nested_before = (nested / '.octo/STATE.md').read_bytes()
            run(nested, manager, 'init_state')
            selected = Path(run(nested, manager, 'state_path').strip())
            output = run(nested, 'bash', '-euc', recipe)
            selected_phase = json.loads(selected.read_bytes())['current_phase']
            other = Path(run(nested, manager, 'state_path').strip())
            assert selected != other
            outer_state = (project / '.octo/STATE.md').read_text()
            outer_phase = re.search(r'^\*\*Current Phase:\*\* (\d+)$', outer_state, re.M)[1]
            warning = 'not marked complete' in output
            if (outer_phase != str(phase) or (nested / '.octo/STATE.md').read_bytes() != nested_before
                    or selected_phase != flow or other.exists() or warning):
                failures.append(f'{tree}/{flow}: project phase={outer_phase}, host phase={selected_phase}, '
                                f'new namespace={other.exists()}, unexpected warning={warning}')
if failures:
    raise SystemExit('\n'.join(failures))
print('6/6 phase entry identity controls passed')
PY_ENTRY
then test_pass; else test_fail "phase entry advanced an unchecked project or host state"; fi
test_summary
