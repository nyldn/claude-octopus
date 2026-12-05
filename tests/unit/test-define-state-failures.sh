#!/usr/bin/env bash
# Exercise the production Define recipe, including a real argument-size failure.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Define workflow recipes"
test_case "Define presents consensus without hard-coded Claude attribution"
if python3 -I - "$PROJECT_ROOT" <<'PY_ATTRIBUTION'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    skill = entry.read_text(encoding='utf-8')
    template = skill.split('### Problem Definition Format', 1)[1].split('## Example Usage', 1)[0]
    example = skill.split('### Example 1:', 1)[1].split('### Example 2:', 1)[0]
    presentation = skill.split('### STEP 6:', 1)[1].split('\n---\n', 1)[0]
    banner = skill.split('Provider Availability:\n', 1)[1].split('\n\n', 1)[0]
    for name, section in (('result template', template), ('worked example', example)):
        if re.findall(r'^[ \t]*### ([^\n]*Synthesis[^\n]*)$', section, re.M) != ['Consensus Synthesis']:
            failures.append(f'{tree}: wrong synthesis heading in the {name}')
    if '`synthesizer:`' not in presentation or 'final consensus footer' not in presentation:
        failures.append(f'{tree}: presentation does not use the synthesis source in the report')
    if banner != '${provider_availability}':
        failures.append(f'{tree}: the availability banner includes a fixed provider row')
if failures:
    raise SystemExit('\n'.join(failures))
PY_ATTRIBUTION
then test_pass; else test_fail "Define should use the validated report for synthesis attribution"; fi

test_case "failed writes stop later operations after approval in each host recipe"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checked = 0
operations = ['write_decision', 'update_context', 'update_metrics']
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    section = entry.read_text().split('### STEP 7:', 1)[1].split('\n# Define Workflow', 1)[0]
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', section, re.S))
    for strict in (False, True):
        for conditional in (False, True):
            for failing in ['none'] + operations:
                with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                    directory = Path(temporary)
                    plugin = directory / 'plugin'
                    (plugin / 'scripts/helpers').mkdir(parents=True)
                    for name in ('workflow-result.sh', 'read-verified-workflow-report.py'):
                        (plugin / 'scripts' / 'helpers' / name).symlink_to(root / 'scripts/helpers' / name)
                    helper = plugin / 'scripts/state-manager.sh'
                    helper.write_text('#!/bin/sh\n'
                                      'printf "%s\\n" "$1" >> "$STATE_CALLS"\n'
                                      '[ "$1" != "$FAIL_OPERATION" ] || exit 23\n'
                                      'printf "%s\\n" "$1" >> "$STATE_SAVED"\n')
                    helper.chmod(0o755)
                    synthesis = directory / 'synthesis.md'
                    synthesis.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
                    calls, saved = directory / 'calls', directory / 'saved'
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                               DEFINE_APPROVED_REPORT=str(synthesis), STATE_CALLS=str(calls),
                               DEFINE_APPROVED_SHA256=hashlib.sha256(synthesis.read_bytes()).hexdigest(),
                               DEFINE_PROJECT_PERSISTENCE="false",
                               DEFINE_PROJECT_DIR=str(directory),
                               DEFINE_STATE_PROJECT_ROOT=str(directory), DEFINE_WORKFLOW_STATE_DIR=str(directory / 'host-state'),
                               STATE_SAVED=str(saved), FAIL_OPERATION=failing)
                    program = recipe + '\nprintf "development handoff reached\\n"'
                    if conditional:
                        program = '(\n' + program + '\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', '-euc' if strict else '-c', program], env=env,
                                            cwd=directory, capture_output=True, text=True, timeout=10)
                    expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                    assert calls.read_text().splitlines() == expected, (tree, failing, result.stderr)
                    persisted = saved.read_text().splitlines() if saved.exists() else []
                    assert persisted == (operations if failing == 'none' else expected[:-1])
                    assert (result.returncode == 0) == (failing == 'none'), (tree, failing, strict, conditional)
                    assert ('development handoff reached' in result.stdout) == (failing == 'none')
                    checked += 1
print(f'{checked}/{checked} production recipe controls passed')
PY_CONTROLS
then test_pass; else test_fail "Define continued after a failed state operation"; fi

test_case "a fresh shell requires the approved report even if a draft exists"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REPORT'
import hashlib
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
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree == 'codex-skills':
        continue
    skill = entry.read_text()
    for step in ('### STEP 7:', '#### Save project state and record completion'):
        section = skill.split(step, 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        for report in ('unset', 'missing', 'empty', 'directory', 'valid'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                directory = Path(temporary)
                scripts = directory / 'scripts'
                (scripts / 'helpers').mkdir(parents=True)
                for name in ('workflow-result.sh', 'read-verified-workflow-report.py'):
                    (scripts / 'helpers' / name).symlink_to(root / 'scripts/helpers' / name)
                calls = directory / 'calls'
                helper = ('#!/bin/sh\n'
                          'if [ "$1" = project_root ]; then pwd -P; fi\n'
                          'if [ "$1" = update_roadmap ]; then\n'
                          '  [ "$2" = --from-synthesis ] && cmp -s "$3" "$DEFINE_APPROVED_REPORT" &&\n'
                          '    [ -f "$3" ] && [ -r "$3" ] && [ -s "$3" ] || exit 1\n'
                          'fi\n'
                          'printf "%s\\n" "$1" >> "$STATE_CALLS"\n')
                for script in ('state-manager.sh', 'octo-state.sh'):
                    (scripts / script).write_text(helper)
                    (scripts / script).chmod(0o755)
                source = directory / 'validated report.md'
                if report == 'directory':
                    source.mkdir()
                elif report == 'empty':
                    source.touch()
                elif report == 'valid':
                    source.write_text('## Problem Definition\nPersist requirements.\n')
                env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(directory),
                           CODEX_PLUGIN_ROOT=str(directory), STATE_CALLS=str(calls),
                           DEFINE_PROJECT_PERSISTENCE="false", DEFINE_PROJECT_DIR=str(directory),
                           DEFINE_STATE_PROJECT_ROOT=str(directory), DEFINE_WORKFLOW_STATE_DIR=str(directory / 'host-state'))
                if step == '#### Save project state and record completion':
                    (directory / '.octo').mkdir()
                    (directory / '.octo/STATE.md').touch()
                draft = directory / 'unapproved.md'
                draft.write_text('## Problem Definition\nUnapproved draft.\n')
                env['SYNTHESIS_FILE'] = str(draft)
                env.pop('DEFINE_APPROVED_REPORT', None)
                env['DEFINE_APPROVED_SHA256'] = (hashlib.sha256(source.read_bytes()).hexdigest()
                    if source.is_file() else '0' * 64)
                if report != 'unset':
                    env['DEFINE_APPROVED_REPORT'] = str(source)
                for shell_options in ([], ['-euo', 'pipefail']):
                    calls.unlink(missing_ok=True)
                    result = subprocess.run(['bash', *shell_options, '-c', recipe], cwd=directory, env=env,
                                            capture_output=True, text=True, timeout=10)
                    expected = []
                    if report == 'valid':
                        expected = (['update_context'] if step == '### STEP 7:'
                                    else ['check_current_phase', 'update_roadmap', 'update_state', 'update_metrics'])
                    actual = calls.read_text().splitlines() if calls.exists() else []
                    if actual != expected or (result.returncode == 0) != (report == 'valid'):
                        failures.append(f'{tree}, {step}, {report}, {shell_options}: '
                                        f'exit={result.returncode}, writes={actual}, stderr={result.stderr.strip()}')
                    checked += 1
if failures:
    raise SystemExit(f'{len(failures)}/{checked} controls failed:\n' + '\n'.join(failures))
print(f'{checked}/{checked} report readback controls passed')
PY_REPORT
then test_pass; else test_fail "Define saved state after losing its validated report"; fi

test_case "real oversized context does not increment completion; ordinary context persists"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REAL'
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
section = (root / '.claude/skills/flow-define/SKILL.md').read_text().split('### STEP 7:', 1)[1].split('\n# Define Workflow', 1)[0]
recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', section, re.S))
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    directory = Path(temporary)
    synthesis = directory / 'synthesis.md'
    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
               DEFINE_APPROVED_REPORT=str(synthesis), DEFINE_PROJECT_PERSISTENCE='false',
               DEFINE_PROJECT_DIR=str(directory),
               DEFINE_STATE_PROJECT_ROOT=str(directory),
               DEFINE_WORKFLOW_STATE_DIR=str(directory / 'state'),
               OCTOPUS_WORKFLOW_STATE_DIR=str(directory / 'state'))
    subprocess.run([str(root / 'scripts/state-manager.sh'), 'init_state'], env=env,
                   cwd=directory, capture_output=True, check=True)
    state_file = directory / 'state/state.json'
    initial = state_file.read_bytes()
    synthesis.write_text('## Problem Definition\n' + 'A' * 4194304 + '\nPersist requirements.\n')
    env['DEFINE_APPROVED_SHA256'] = hashlib.sha256(synthesis.read_bytes()).hexdigest()
    failed = subprocess.run(['bash', '-c', recipe], env=env, cwd=directory,
                            capture_output=True, text=True, timeout=30)
    assert failed.returncode != 0, failed.stdout
    assert state_file.read_bytes() == initial, 'Failed context changed state or completion'
    synthesis.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
    env['DEFINE_APPROVED_SHA256'] = hashlib.sha256(synthesis.read_bytes()).hexdigest()
    succeeded = subprocess.run(['bash', '-c', recipe], env=env, cwd=directory,
                               capture_output=True, text=True, timeout=10)
    assert succeeded.returncode == 0, succeeded.stderr
    state = json.loads(state_file.read_text())
    assert 'using PostgreSQL' in state['context']['define']
    assert state['metrics']['phases_completed'] == 1
    assert len(state['decisions']) == 1 and state['decisions'][0]['phase'] == 'define'
print('Real failure leaves completion unchanged; successful retry persists context and decision once.')
PY_REAL
then test_pass; else test_fail "Define hid a real context failure or broke successful persistence"; fi

test_case "Define presentation leaves project and host state unchanged until approval"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_APPROVAL'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
for tree in ('skills', '.claude/skills', 'codex-skills'):
    skill = root / tree / 'flow-define/SKILL.md'
    if not skill.exists() and tree == 'codex-skills':
        continue
    review = skill.read_text().split('### STEP 6:', 1)[1]
    presentation = re.search(r'(?m)^(?:### STEP 7:)? Present Problem Definition[^\n]*', review)
    assert presentation, tree
    remainder = review[presentation.end():]
    next_section = re.search(r'(?m)^(?:### STEP 7:|# Define Workflow)', remainder)
    assert next_section, tree
    before_approval = review[:presentation.end() + next_section.start()]
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', before_approval, re.S))
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        report = project / 'definition.md'
        report.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
        host_dir = project / 'host-state'
        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                   SYNTHESIS_FILE=str(report), DEFINE_PROJECT_PERSISTENCE='true',
                   DEFINE_PROJECT_DIR=str(project), DEFINE_STATE_PROJECT_ROOT=str(project),
                   DEFINE_WORKFLOW_STATE_DIR=str(host_dir), OCTOPUS_WORKFLOW_STATE_DIR=str(host_dir))

        def run(*args):
            return subprocess.run(args, cwd=project, env=env, check=True,
                                  capture_output=True, text=True, timeout=15)

        run(root / 'scripts/octo-state.sh', 'init_project')
        run(root / 'scripts/octo-state.sh', 'update_state', '--phase', '2', '--status', 'in_progress')
        run(root / 'scripts/state-manager.sh', 'init_state')
        files = [project / '.octo/STATE.md', project / '.octo/ROADMAP.md', host_dir / 'state.json']
        original = [file.read_bytes() for file in files]
        run('bash', '-euc', recipe)
        changed = [file.name for file, data in zip(files, original) if file.read_bytes() != data]
        assert not changed, (tree, changed)
    assert 'Wait for explicit approval' in before_approval, tree
PY_APPROVAL
then test_pass; else test_fail "Define saved the proposed scope before approval"; fi

test_case "Define saves the approved revision and records completion after project writes succeed"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_COMPLETION'
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
for tree in ('skills', '.claude/skills', 'codex-skills'):
    skill = (root / tree / 'flow-define/SKILL.md').read_text()
    context, completion = (
        re.search(r'```bash\n(.*?)\n```', skill.split(heading, 1)[1], re.S)[1]
        for heading in ('### STEP 7:', '#### Save project state and record completion')
    )
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        report = project / 'definition.md'
        report.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
        draft = project / 'draft.md'
        draft.write_text('## Problem Definition\nusing MySQL\nDiscard this proposal.\n')
        host_dir = project / 'host-state'
        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                   SYNTHESIS_FILE=str(draft), DEFINE_APPROVED_REPORT=str(report), DEFINE_PROJECT_PERSISTENCE='true',
                   DEFINE_APPROVED_SHA256=hashlib.sha256(report.read_bytes()).hexdigest(),
                   DEFINE_PROJECT_DIR=str(project), DEFINE_STATE_PROJECT_ROOT=str(project),
                   DEFINE_WORKFLOW_STATE_DIR=str(host_dir), OCTOPUS_WORKFLOW_STATE_DIR=str(host_dir))
        def run(*args, check=True):
            return subprocess.run(args, cwd=project, env=env, check=check,
                                  capture_output=True, text=True, timeout=15)

        run(root / 'scripts/octo-state.sh', 'init_project')
        run(root / 'scripts/octo-state.sh', 'update_state', '--phase', '2', '--status', 'in_progress')
        run(root / 'scripts/state-manager.sh', 'init_state')
        roadmap = project / '.octo/ROADMAP.md'
        original = roadmap.read_text()
        host_state = host_dir / 'state.json'
        project_state = project / '.octo/STATE.md'
        state_before = host_state.read_bytes(), project_state.read_bytes(), roadmap.read_bytes()
        approved = report.read_bytes()
        report.write_bytes(draft.read_bytes())
        for recipe in (context, completion):
            changed = run('bash', '-euc', recipe, check=False)
            assert changed.returncode != 0, (tree, 'replaced approved report was accepted')
            assert (host_state.read_bytes(), project_state.read_bytes(), roadmap.read_bytes()) == state_before, tree
        report.write_bytes(approved)
        roadmap.write_text(original + '\n<!-- octopus:definition-synthesis:start -->\n')
        run('bash', '-euc', context)
        failed = run('bash', '-euc', completion, check=False)
        assert failed.returncode != 0 and 'malformed synthesis markers' in failed.stderr, (tree, failed)
        assert json.loads(host_state.read_text())['metrics']['phases_completed'] == 0, tree
        roadmap.write_text(original)
        run('bash', '-euc', completion)
        saved = json.loads(host_state.read_text())
        assert 'using PostgreSQL' in saved['context']['define'], (tree, saved['context'])
        assert saved['decisions'][0]['decision'].startswith('using PostgreSQL'), (tree, saved['decisions'])
        assert 'using PostgreSQL' in roadmap.read_text() and 'using MySQL' not in roadmap.read_text(), tree
        assert saved['metrics']['phases_completed'] == 1 and len(saved['decisions']) == 1, tree
        assert run(root / 'scripts/octo-state.sh', 'get_phase_status', '2').stdout.strip() == 'complete'
PY_COMPLETION
then test_pass; else test_fail "Define recorded host completion after a failed project write"; fi

test_case "Define uses one state namespace for entry, dispatch and fresh-shell completion"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_NAMESPACE'
import hashlib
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
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    skill = (root / tree / 'flow-define/SKILL.md').read_text()
    entry, dispatch, completion, markdown = (
        re.search(r'```bash\n(.*?)\n```', skill.split(heading, 1)[1], re.S)[1]
        for heading in ('### STEP 2:', '### STEP 4:', '### STEP 7:',
                        '#### Save project state and record completion')
    )
    # Exercise the real orchestrator's state initialization without dispatching a provider.
    dispatch = dispatch.split('REPORT_STATUS=0', 1)[0]
    provider_call = 'define "<user\'s clarification request>" "$DISCOVERY_RESULTS_FILE"'
    assert dispatch.count(provider_call) == 1, (tree, 'expected one Define provider call')
    dispatch = dispatch.replace(provider_call, '--dry-run init-workflow define')
    dispatch += '\nexit "$RUN_STATUS"\n'
    for namespace in ('legacy caller', 'explicit project root', 'explicit state directory'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary) / 'checkout'
            nested = project / 'feature files'
            nested.mkdir(parents=True)
            env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            env.update(CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                       CLAUDE_PLUGIN_DATA=str(Path(temporary) / 'workspace'),
                       HOME=str(Path(temporary) / 'home'),
                       GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
            Path(env['HOME']).mkdir()
            subprocess.run(['git', 'init', '-q'], cwd=project, env=env, check=True, timeout=10)
            for name in ('OCTOPUS_WORKFLOW_STATE_DIR', 'OCTOPUS_STATE_PROJECT_ROOT',
                         'OCTOPUS_PROJECT_PERSISTENCE'):
                env.pop(name, None)
            if namespace == 'explicit project root':
                env['OCTOPUS_STATE_PROJECT_ROOT'] = '..'
            if namespace == 'explicit state directory':
                env['OCTOPUS_WORKFLOW_STATE_DIR'] = '../custom state'
            other = Path(temporary) / 'other-checkout'
            other.mkdir()
            for checkout in (project, other):
                subprocess.run([root / 'scripts/octo-state.sh', 'init_project'],
                               cwd=checkout, env=env, check=True, capture_output=True, timeout=10)
            other_state = (other / '.octo/STATE.md').read_bytes()
            other_roadmap = (other / '.octo/ROADMAP.md').read_bytes()
            def state(*args):
                return subprocess.check_output([manager, *args], cwd=nested, env=env,
                                               text=True, timeout=10).strip()
            state('init_state')
            state('write_decision', 'discover', 'keep this saved decision', 'existing state')
            saved = nested / state('state_path')
            saved = saved.resolve()
            result = subprocess.run(['bash', '-euc', entry], cwd=nested, env=env,
                                    text=True, capture_output=True, check=True, timeout=10)
            assert 'keep this saved decision' in result.stdout, (tree, namespace, result.stdout)
            assert json.loads(saved.read_text())['current_phase'] == 'define'
            for name in ('DEFINE_PROJECT_DIR', 'DEFINE_STATE_PROJECT_ROOT', 'DEFINE_PROJECT_PERSISTENCE',
                         'DEFINE_WORKFLOW_STATE_DIR', 'DEFINE_HANDOFF_STATE_OVERRIDE'):
                assignment = re.search(rf'^{name}=(.+)$', result.stdout, re.M)
                assert assignment, (tree, name, result.stdout)
                env[name] = shlex.split(assignment[1])[0]
            subprocess.run(['git', 'config', 'remote.origin.url', 'https://example.invalid/renamed.git'],
                           cwd=project, env=env, check=True, timeout=10)
            dispatched = subprocess.run(['bash', '-euc', dispatch], cwd=other, env=env,
                                        capture_output=True, text=True, timeout=15)
            assert dispatched.returncode == 0, (tree, namespace, dispatched.stderr)
            report = project / 'definition.md'
            report.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
            env['DEFINE_APPROVED_REPORT'] = str(report)
            env['DEFINE_APPROVED_SHA256'] = hashlib.sha256(report.read_bytes()).hexdigest()
            for recipe in (completion, markdown):
                subprocess.run(['bash', '-euc', recipe], cwd=other, env=env,
                               capture_output=True, check=True, timeout=10)
            assert (other / '.octo/STATE.md').read_bytes() == other_state
            assert (other / '.octo/ROADMAP.md').read_bytes() == other_roadmap
            assert 'Persist requirements.' in (project / '.octo/ROADMAP.md').read_text()
            updated = json.loads(saved.read_text())
            assert 'using PostgreSQL' in updated['context']['define']
            assert [decision['phase'] for decision in updated['decisions']] == ['discover', 'define']
            assert updated['metrics']['phases_completed'] == 1
            namespaces = Path(env['CLAUDE_PLUGIN_DATA']) / 'projects'
            generated = [state_file.resolve() for state_file in namespaces.glob('*/state.json')]
            expected = [] if namespace == 'explicit state directory' else [saved]
            assert generated == expected, (tree, namespace, generated, expected)
PY_NAMESPACE
then test_pass; else test_fail "Define split or lost saved decisions across shell calls"; fi

test_case "Define completes without project Markdown and records the correct phase when present"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_MARKDOWN'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
state_helper = root / 'scripts/octo-state.sh'
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    skill = (root / tree / 'flow-define/SKILL.md').read_text()
    entry_section = skill.split('### STEP 2: Read Prior State', 1)[1]
    entry_recipe = re.search(r'```bash\n(.*?)\n```', entry_section, re.S)[1]
    host_section = skill.split('### STEP 7: Save the Approved Definition', 1)[1]
    host_recipe = re.search(r'```bash\n(.*?)\n```', host_section, re.S)[1]
    section = skill.split('#### Save project state and record completion', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('disabled', 'unrelated .octo', 'stale phase', 'bad roadmap',
                     'roadmap only', 'enabled but missing', 'state directory', 'later phase', 'nested', 'nested opted in',
                     'nested later phase', 'lost project Markdown'):
        later = scenario.endswith('later phase')
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            cwd = project
            if scenario.startswith('nested'):
                subprocess.run(['git', 'init', '--quiet'], cwd=project,
                               capture_output=True, check=True, timeout=10)
                cwd = project / 'src'
                cwd.mkdir()
            synthesis = project / 'validated report.md'
            synthesis.write_text('## Problem Definition\nPersist this definition.\n')
            env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                       DEFINE_APPROVED_REPORT=str(synthesis) if cwd == project else '../validated report.md',
                       DEFINE_APPROVED_SHA256=hashlib.sha256(synthesis.read_bytes()).hexdigest(),
                       OCTOPUS_WORKFLOW_STATE_DIR=str(project / 'workflow-state'),
                       DEFINE_STATE_PROJECT_ROOT=str(cwd),
                       DEFINE_PROJECT_DIR=str(project),
                       DEFINE_WORKFLOW_STATE_DIR=str(project / 'workflow-state'),
                       DEFINE_PROJECT_PERSISTENCE='false',
                       OCTOPUS_PROJECT_PERSISTENCE=str(scenario in ('enabled but missing', 'nested opted in')).lower())
            state = project / '.octo/STATE.md'
            roadmap = project / '.octo/ROADMAP.md'
            if scenario == 'unrelated .octo':
                state.parent.mkdir()
                (state.parent / 'notes.md').write_text('Keep these notes.\n')
            elif scenario == 'state directory':
                state.mkdir(parents=True)
            elif later or scenario in ('stale phase', 'bad roadmap', 'roadmap only', 'nested', 'nested opted in'):
                subprocess.run([state_helper, 'init_project'], cwd=project, env=env,
                               capture_output=True, check=True, timeout=10)
                phase = '3' if later else '1'
                subprocess.run([state_helper, 'update_state', '--phase', phase, '--status', 'in_progress'],
                               cwd=project, env=env, capture_output=True, check=True, timeout=10)
                if scenario == 'bad roadmap':
                    with roadmap.open('a') as output:
                        output.write('\n<!-- octopus:definition-synthesis:start -->\n')
                if scenario == 'roadmap only':
                    state.unlink()
            if scenario in ('lost project Markdown', 'disabled'):
                if scenario == 'lost project Markdown':
                    subprocess.run([state_helper, 'init_project'], cwd=project, env=env,
                                   capture_output=True, check=True, timeout=10)
                entry = subprocess.run(['bash', '-euc', entry_recipe], cwd=cwd, env=env,
                                       capture_output=True, text=True, check=True, timeout=10)
                recorded = re.search(r'^DEFINE_PROJECT_PERSISTENCE=(true|false)$', entry.stdout, re.M)
                expected = 'true' if scenario == 'lost project Markdown' else 'false'
                if recorded is None or recorded[1] != expected:
                    failures.append(f'{tree}: {scenario} did not record {expected} at entry')
                checked += 1
                env['DEFINE_PROJECT_PERSISTENCE'] = recorded[1] if recorded else expected

                host_state = project / 'workflow-state/state.json'
                saved_host_state = host_state.read_bytes()
                if scenario == 'lost project Markdown':
                    saved_project_state, saved_roadmap = state.read_bytes(), roadmap.read_bytes()
                    state.unlink()
                    roadmap.unlink()
                host = subprocess.run(['bash', '-euc', host_recipe], cwd=cwd, env=env,
                                      capture_output=True, text=True, timeout=10)
                if scenario == 'lost project Markdown':
                    if (host.returncode == 0 or 'from workflow entry' not in host.stderr
                            or host_state.read_bytes() != saved_host_state):
                        failures.append(f'{tree}: missing Markdown changed host state: {host.stderr.strip()}')
                    completion = subprocess.run(['bash', '-euc', recipe], cwd=cwd, env=env,
                                                capture_output=True, text=True, timeout=10)
                    if completion.returncode == 0 or state.exists() or roadmap.exists():
                        failures.append(f'{tree}: missing Markdown allowed project completion')
                    checked += 1
                    state.write_bytes(saved_project_state)
                    roadmap.write_bytes(saved_roadmap)
                    subprocess.run(['bash', '-euc', host_recipe], cwd=cwd, env=env,
                                   capture_output=True, check=True, timeout=10)
                elif host.returncode != 0:
                    failures.append(f'{tree}: host-only completion stopped: {host.stderr.strip()}')
                checked += 1
            elif scenario in ('unrelated .octo', 'stale phase', 'nested', 'nested opted in'):
                subprocess.run([root / 'scripts/state-manager.sh', 'init_state'], cwd=cwd, env=env,
                               capture_output=True, check=True, timeout=10)
            original = state.read_bytes() if state.is_file() else None
            original_roadmap = roadmap.read_bytes() if roadmap.exists() else None
            result = subprocess.run(['bash', '-euc', recipe], cwd=cwd, env=env,
                                    capture_output=True, text=True, timeout=10)
            if scenario in ('stale phase', 'nested', 'nested opted in', 'lost project Markdown'):
                status = subprocess.check_output([state_helper, 'get_phase_status', '2'],
                                                 cwd=project, env=env, text=True, timeout=10).strip()
                valid = (result.returncode == 0 and status == 'complete'
                         and 'Persist this definition.' in roadmap.read_text())
            elif later:
                valid = (result.returncode != 0 and 'later than phase 2' in result.stderr
                         and state.read_bytes() == original and roadmap.read_bytes() == original_roadmap)
                host_state = project / 'workflow-state/state.json'
                host_state.parent.mkdir(exist_ok=True)
                host_state.write_text('{"current_phase":"develop","decisions":[]}')
                saved_host_state = host_state.read_bytes()
                entry = subprocess.run(['bash', '-euc', entry_recipe], cwd=cwd, env=env,
                                       capture_output=True, text=True, timeout=10)
                if (entry.returncode == 0 or 'later than phase 2' not in entry.stderr
                        or state.read_bytes() != original or host_state.read_bytes() != saved_host_state):
                    failures.append(f'{tree}: {scenario} entry: exit={entry.returncode}, {entry.stderr.strip()}')
                checked += 1
            elif scenario == 'bad roadmap':
                valid = result.returncode != 0 and state.read_bytes() == original
            elif scenario in ('roadmap only', 'state directory'):
                valid = (result.returncode != 0 and state.is_dir() == (scenario == 'state directory')
                         and not state.is_file()
                         and (roadmap.read_bytes() if roadmap.exists() else None) == original_roadmap)
            else:
                valid = ((result.returncode == 0) == (scenario != 'enabled but missing')
                         and not state.exists() and not roadmap.exists())
                if scenario == 'unrelated .octo':
                    valid = valid and (state.parent / 'notes.md').read_text() == 'Keep these notes.\n'
                else:
                    valid = valid and not state.parent.exists()
            if not valid:
                failures.append(f'{tree}: {scenario}: exit={result.returncode}, {result.stderr.strip()}')
            checked += 1
            if scenario in ('enabled but missing', 'roadmap only', 'state directory'):
                host_state = project / 'workflow-state/state.json'
                host_state.parent.mkdir(exist_ok=True)
                host_state.write_text('{"current_phase":"discover","decisions":[]}\n')
                saved_host_state = host_state.read_bytes()
                entry = subprocess.run(['bash', '-euc', entry_recipe], cwd=cwd, env=env,
                                       capture_output=True, text=True, timeout=10)
                if (entry.returncode == 0 or 'Define project state is missing' not in entry.stderr
                        or host_state.read_bytes() != saved_host_state):
                    failures.append(f'{tree}: {scenario} entry: exit={entry.returncode}, {entry.stderr.strip()}')
                checked += 1
print(f'{checked - len(failures)}/{checked} Define Markdown completion controls passed')
if failures:
    raise SystemExit('\n'.join(failures))
PY_MARKDOWN
then test_pass; else test_fail "Define required absent Markdown or recorded the wrong phase"; fi

test_case "Define entry rejects an unusable roadmap before writing either phase"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ROADMAP_ENTRY'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
for tree in ('skills', '.claude/skills', 'codex-skills'):
    skill = (root / tree / 'flow-define/SKILL.md').read_text()
    section = skill.split('### STEP 2: Read Prior State', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for unusable in ('missing', 'directory', 'symlink'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            host = project / 'host'
            env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                       OCTOPUS_WORKFLOW_STATE_DIR=str(host))
            subprocess.run([root / 'scripts/octo-state.sh', 'init_project'],
                           cwd=project, env=env, check=True, capture_output=True, timeout=10)
            host.mkdir()
            saved = host / 'state.json'
            saved.write_text('{"current_phase":"discover","decisions":[]}\n')
            state = project / '.octo/STATE.md'
            roadmap = project / '.octo/ROADMAP.md'
            original_saved, original_state, original_roadmap = (
                saved.read_bytes(), state.read_bytes(), roadmap.read_bytes()
            )
            roadmap.unlink()
            if unusable == 'directory':
                roadmap.mkdir()
            elif unusable == 'symlink':
                target = project / 'roadmap-target'
                target.write_bytes(original_roadmap)
                roadmap.symlink_to(target)
            result = subprocess.run(['bash', '-euc', recipe], cwd=project, env=env,
                                    capture_output=True, text=True, timeout=10)
            assert result.returncode and 'Define project roadmap' in result.stderr, (tree, unusable, result)
            assert saved.read_bytes() == original_saved and state.read_bytes() == original_state
            if unusable == 'directory':
                roadmap.rmdir()
            elif unusable == 'symlink':
                roadmap.unlink()
                assert target.read_bytes() == original_roadmap
            roadmap.write_bytes(original_roadmap)
            retry = subprocess.run(['bash', '-euc', recipe], cwd=project, env=env,
                                   capture_output=True, text=True, timeout=10)
            assert retry.returncode == 0 and 'DEFINE_PROJECT_PERSISTENCE=true' in retry.stdout, (tree, retry)
            assert '**Current Phase:** 2' in state.read_text()
PY_ROADMAP_ENTRY
then test_pass; else test_fail "Define started without a usable project roadmap"; fi

test_case "a later project phase blocks Define roadmap publication"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_ROADMAP_PHASE'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
state_helper = root / 'scripts/octo-state.sh'
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills'):
    skill = (root / tree / 'flow-define/SKILL.md').read_text()
    section = skill.split('#### Save project state and record completion', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        scripts = project / 'plugin/scripts'
        (scripts / 'helpers').mkdir(parents=True)
        for name in ('workflow-result.sh', 'read-verified-workflow-report.py'):
            (scripts / 'helpers' / name).symlink_to(root / 'scripts/helpers' / name)
        wrapper = scripts / 'octo-state.sh'
        wrapper.write_text(
            '#!/usr/bin/env bash\n'
            'if [[ "$1" == update_roadmap ]]; then\n'
            '  "$REAL_STATE_HELPER" update_state --phase 3 --status in_progress || exit 1\n'
            'fi\n'
            'exec "$REAL_STATE_HELPER" "$@"\n'
        )
        wrapper.chmod(0o755)
        subprocess.run([state_helper, 'init_project'], cwd=project, capture_output=True,
                       check=True, timeout=10)
        subprocess.run([state_helper, 'update_state', '--phase', '2', '--status', 'in_progress'],
                       cwd=project, capture_output=True, check=True, timeout=10)
        synthesis = project / 'synthesis.md'
        synthesis.write_text('## Problem Definition\nThis belongs to Define.\n')
        roadmap = project / '.octo/ROADMAP.md'
        original_roadmap = roadmap.read_bytes()
        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(scripts.parent),
                   CODEX_PLUGIN_ROOT=str(scripts.parent), REAL_STATE_HELPER=str(state_helper),
                   DEFINE_PROJECT_PERSISTENCE='true', DEFINE_PROJECT_DIR=str(project),
                   DEFINE_STATE_PROJECT_ROOT=str(project), DEFINE_WORKFLOW_STATE_DIR=str(project / 'host-state'),
                   DEFINE_APPROVED_REPORT=str(synthesis),
                   DEFINE_APPROVED_SHA256=hashlib.sha256(synthesis.read_bytes()).hexdigest())
        result = subprocess.run(['bash', '-euc', recipe], cwd=project, env=env,
                                capture_output=True, text=True, timeout=10)
        assert result.returncode != 0 and 'later than phase 2' in result.stderr, (tree, result)
        assert '**Current Phase:** 3' in (project / '.octo/STATE.md').read_text(), tree
        if roadmap.read_bytes() != original_roadmap:
            failures.append(tree)
if failures:
    raise SystemExit('Define replaced the later phase roadmap in: ' + ', '.join(failures))
PY_ROADMAP_PHASE
then test_pass; else test_fail "Define changed the roadmap after the project advanced"; fi
test_summary
