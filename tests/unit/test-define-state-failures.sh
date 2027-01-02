#!/usr/bin/env bash

set -euo pipefail

_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _suite_dir_arg="."
[[ "$_suite_dir_arg" == /* ]] || _suite_dir_arg="$PWD/$_suite_dir_arg"
SUITE_DIR="$(CDPATH='' cd -P -- "$_suite_dir_arg" && pwd -P)"
SUITE_FILE="$SUITE_DIR/${BASH_SOURCE[0]##*/}"
unset _suite_dir_arg
# shellcheck source=tests/helpers/section-supervisor.sh
source "$SUITE_DIR/../helpers/section-supervisor.sh"

if [[ "${1:-}" != --section ]]; then
    section_supervisor_run "Define workflow recipes" \
        define-state-failures \
        discover-state-failures \
        deliver-state-failures \
        ink-compact-delivery \
        ink-retrospective-gate \
        grasp-empty-synthesis
fi

section_worker_init "$@"
shift 3

case "$SECTION_NAME" in
define-state-failures)
# Exercise the production Define recipe, including a real argument-size failure.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "Define stops before phase discussion when prior workflow state cannot be loaded"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DEFINE_PREPARE'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
trees = ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
operations = ('init_state', 'get_decisions', 'get_context', 'set_current_workflow')
failures = []
checked = 0
actual_checked = 0

with tempfile.TemporaryDirectory(dir=scratch) as directory:
    project = Path(directory)
    fixture = project / 'fixture'
    manager = fixture / 'scripts/state-manager.sh'
    manager.parent.mkdir(parents=True)
    manager.write_text(r'''#!/usr/bin/env bash
printf '%s\n' "$1" >> "$STATE_CALLS"
case "$1" in
    get_decisions)
        case "$FAIL_OPERATION" in
            malformed-decisions) printf '%s\n' '[invalid' ;;
            false-decisions) printf '%s\n' false ;;
            null-entry) printf '%s\n' '[{"decision":"Keep exports local","phase":"discover"},null]' ;;
            empty-decisions) printf '%s\n' '[]' ;;
            null-decisions) printf '%s\n' null ;;
            *) printf '%s\n' '[{"decision":"Keep exports local","phase":"discover","rationale":"Prior choice"}]' ;;
        esac ;;
    get_context) printf '%s\n' 'Saved discovery' ;;
esac
[[ "$1" != "$FAIL_OPERATION" ]]
''')
    manager.chmod(0o755)
    calls = project / 'calls'

    for tree in trees:
        entry = root / tree / 'flow-define/SKILL.md'
        if not entry.exists():
            continue
        section = entry.read_text().split('### STEP 2: Read Prior State', 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        valid = ('none', 'empty-decisions', 'null-decisions')
        for failing in (*valid, *operations, 'malformed-decisions', 'false-decisions', 'null-entry'):
            calls.write_text('')
            env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(fixture), OCTO_ROOT=str(fixture),
                       STATE_CALLS=str(calls), FAIL_OPERATION=failing)
            program = recipe + '\nprintf "phase discussion reached\\n"'
            result = subprocess.run(['bash', '-c', program], cwd=project, env=env,
                                    text=True, capture_output=True, timeout=10)
            success = failing in valid
            if success:
                expected = operations
            elif failing in operations:
                expected = operations[:operations.index(failing) + 1]
            else:
                expected = operations[:-1]
            observed = tuple(calls.read_text().splitlines())
            if not ((result.returncode == 0) == success and observed == expected
                    and ('phase discussion reached' in result.stdout) == success
                    and ('Keep exports local (discover): Prior choice' in result.stdout) == (failing == 'none')
                    and ('Saved discovery' in result.stdout) == success
                    and (success or 'Respecting prior decisions' not in result.stdout)
                    and (success or 'Define workflow stopped' in result.stderr)):
                failures.append(f'{tree}: {failing=} exit={result.returncode} calls={observed}')
            checked += 1

        for shell in ('-c', '-euc'):
            for malformed in (False, True):
                with tempfile.TemporaryDirectory(dir=scratch) as case_dir:
                    case_root = Path(case_dir)
                    state = case_root / 'state.json'
                    markdown = case_root / '.octo/STATE.md'
                    markdown.parent.mkdir()
                    markdown.write_text('# Octo State\n\n**Schema:** 2.0\n**Current Phase:** 1\n'
                                        '**Current Position:** Discovery\n**Status:** complete\n\n## History\n')
                    decision = {'phase': 'discover', 'decision': 'Keep exports local'}
                    state.write_text(json.dumps({
                        'current_workflow': 'flow-discover', 'current_phase': 'discover',
                        'context': {}, 'decisions': [decision, None] if malformed else [decision],
                    }))
                    original_state, original_markdown = state.read_bytes(), markdown.read_bytes()
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                               OCTOPUS_WORKFLOW_STATE_DIR=str(case_root))
                    result = subprocess.run(['bash', shell, recipe + '\nprintf "phase discussion reached\\n"'],
                                            env=env, cwd=case_root, text=True, capture_output=True, timeout=10)
                    reached_discussion = 'phase discussion reached' in result.stdout
                    if malformed:
                        valid = (result.returncode != 0 and not reached_discussion
                                 and 'Expected a workflow decision object' in result.stderr
                                 and state.read_bytes() == original_state
                                 and markdown.read_bytes() == original_markdown)
                    else:
                        valid = (result.returncode == 0 and reached_discussion
                                 and json.loads(state.read_text())['current_phase'] == 'define'
                                 and '**Current Phase:** 2' in markdown.read_text())
                    if not valid:
                        failures.append(f'{tree}: real Define recipe, {shell}, {malformed=}, '
                                        f'exit={result.returncode}, stderr={result.stderr}')
                    actual_checked += 1

total = checked + actual_checked
print(f'{total - len(failures)}/{total} Define preparation controls passed ({actual_checked} with real state files)')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_DEFINE_PREPARE
then test_pass; else test_fail "Define continued without its saved workflow state"; fi

test_case "Define presents consensus without hard-coded Claude attribution"
if python3 -I - "$PROJECT_ROOT" <<'PY_ATTRIBUTION'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
failures = []
for tree in ('skills', '.claude/skills', 'codex-skills', 'portable-skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    if not entry.exists() and tree in ('codex-skills', 'portable-skills'):
        continue
    skill = entry.read_text(encoding='utf-8')
    template = skill.split('### Problem Definition Format', 1)[1].split('## Example Usage', 1)[0]
    example = skill.split('### Example 1:', 1)[1].split('### Example 2:', 1)[0]
    presentation = skill.split('### STEP 7:', 1)[1].split('\n---\n', 1)[0]
    banner = skill.split('Provider Availability:\n', 1)[1].split('\n\n', 1)[0]
    for name, section in (('result template', template), ('worked example', example)):
        if re.findall(r'^[ \t]*### ([^\n]*Synthesis[^\n]*)$', section, re.M) != ['Consensus Synthesis']:
            failures.append(f'{tree}: wrong synthesis heading in the {name}')
    if '`synthesizer:`' not in presentation or 'final consensus footer' not in presentation:
        failures.append(f'{tree}: presentation does not use the synthesis source in the report')
    if banner != '${provider_availability}':
        failures.append(f'{tree}: the availability banner includes a fixed provider row')
    presentation_surfaces = template + example + (entry.parent / 'references/reference.md').read_text(encoding='utf-8')
    if re.search(r'^\s*### (Codex|Antigravity) Analysis', presentation_surfaces, re.M):
        failures.append(f'{tree}: a perspective is assigned to a fixed provider')
    if 'Credit a provider for a perspective only when the run evidence identifies its contribution.' not in presentation:
        failures.append(f'{tree}: perspective attribution does not require evidence from the run')
if failures:
    raise SystemExit('\n'.join(failures))
PY_ATTRIBUTION
then test_pass; else test_fail "Define should use the validated report for synthesis attribution"; fi

test_case "failed writes stop later operations and presentation in each host recipe"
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
    section = entry.read_text().split('### STEP 6:', 1)[1].split('### STEP 7:', 1)[0]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for strict in (False, True):
        for conditional in (False, True):
            for failing in ['none'] + operations:
                with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                    directory = Path(temporary)
                    plugin = directory / 'plugin'
                    (plugin / 'scripts').mkdir(parents=True)
                    (plugin / 'scripts/helpers').symlink_to(root / 'scripts/helpers')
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
                               DEFINE_PLUGIN_ROOT=str(plugin), SYNTHESIS_FILE=str(synthesis),
                               SYNTHESIS_SHA256=hashlib.sha256(synthesis.read_bytes()).hexdigest(),
                               STATE_CALLS=str(calls),
                               STATE_SAVED=str(saved), FAIL_OPERATION=failing)
                    program = recipe + '\nprintf "presentation reached\\n"'
                    if conditional:
                        program = '(\n' + program + '\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', '-euc' if strict else '-c', program], env=env,
                                            cwd=directory, capture_output=True, text=True, timeout=10)
                    expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                    assert calls.read_text().splitlines() == expected, (tree, failing, result.stderr)
                    persisted = saved.read_text().splitlines() if saved.exists() else []
                    assert persisted == (operations if failing == 'none' else expected[:-1])
                    assert (result.returncode == 0) == (failing == 'none'), (tree, failing, strict, conditional)
                    assert ('presentation reached' in result.stdout) == (failing == 'none')
                    checked += 1
print(f'{checked}/{checked} production recipe controls passed')
PY_CONTROLS
then test_pass; else test_fail "Define continued after a failed state operation"; fi

test_case "a fresh shell cannot save Define state without the validated report"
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
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'flow-define/SKILL.md'
    skill = entry.read_text()
    for step in ('### STEP 6:', '## Post-Definition: State Update'):
        section = skill.split(step, 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        for report in ('unset', 'missing', 'empty', 'directory', 'changed', 'link', 'missing digest', 'missing root', 'valid'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                directory = Path(temporary)
                scripts = directory / 'scripts'
                scripts.mkdir()
                (scripts / 'helpers').symlink_to(root / 'scripts/helpers')
                calls = directory / 'calls'
                helper = ('#!/bin/sh\n'
                          'if [ "$1" = update_roadmap ]; then\n'
                          '  [ "$2" = --from-synthesis ] && cmp -s "$3" "$SYNTHESIS_FILE" &&\n'
                          '    [ -f "$3" ] && [ -r "$3" ] && [ -s "$3" ] || exit 1\n'
                          'fi\n'
                          'printf "%s\\n" "$1" >> "$STATE_CALLS"\n')
                for script in ('state-manager.sh', 'octo-state.sh'):
                    (scripts / script).write_text(helper)
                    (scripts / script).chmod(0o755)
                source = directory / 'validated report.md'
                content = b'## Problem Definition\nPersist requirements.\n'
                if report == 'directory':
                    source.mkdir()
                elif report == 'empty':
                    source.touch()
                elif report in ('valid', 'missing digest', 'missing root'):
                    source.write_bytes(content)
                elif report == 'changed':
                    source.write_bytes(b'## Problem Definition\nUnrelated requirements.\n')
                elif report == 'link':
                    original = directory / 'original.md'
                    original.write_bytes(content)
                    source.symlink_to(original)
                env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(directory),
                           CODEX_PLUGIN_ROOT=str(directory), STATE_CALLS=str(calls),
                           DEFINE_PLUGIN_ROOT=str(directory))
                if report == 'missing root':
                    env.pop('DEFINE_PLUGIN_ROOT')
                env.pop('SYNTHESIS_SHA256', None)
                if report != 'missing digest':
                    env['SYNTHESIS_SHA256'] = hashlib.sha256(content).hexdigest()
                env.pop('SYNTHESIS_FILE', None)
                if report != 'unset':
                    env['SYNTHESIS_FILE'] = str(source)
                for shell_options in ([], ['-euo', 'pipefail']):
                    calls.unlink(missing_ok=True)
                    result = subprocess.run(['bash', *shell_options, '-c', recipe], cwd=directory, env=env,
                                            capture_output=True, text=True, timeout=10)
                    expected = []
                    if report == 'valid':
                        expected = (['update_context', 'update_metrics'] if step.startswith('###')
                                    else ['update_roadmap', 'update_state'])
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
section = (root / '.claude/skills/flow-define/SKILL.md').read_text().split('### STEP 6:', 1)[1]
recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    directory = Path(temporary)
    synthesis = directory / 'synthesis.md'
    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
               DEFINE_PLUGIN_ROOT=str(root), SYNTHESIS_FILE=str(synthesis),
               OCTOPUS_WORKFLOW_STATE_DIR=str(directory / 'state'))
    subprocess.run([str(root / 'scripts/state-manager.sh'), 'init_state'], env=env,
                   cwd=directory, capture_output=True, check=True)
    state_file = directory / 'state/state.json'
    initial = state_file.read_bytes()
    synthesis.write_text('## Problem Definition\n' + 'A' * 4194304 + '\nPersist requirements.\n')
    env['SYNTHESIS_SHA256'] = hashlib.sha256(synthesis.read_bytes()).hexdigest()
    failed = subprocess.run(['bash', '-c', recipe], env=env, cwd=directory,
                            capture_output=True, text=True, timeout=30)
    assert failed.returncode != 0, failed.stdout
    assert state_file.read_bytes() == initial, 'Failed context changed state or completion'
    synthesis.write_text('## Problem Definition\nusing PostgreSQL\nPersist requirements.\n')
    env['SYNTHESIS_SHA256'] = hashlib.sha256(synthesis.read_bytes()).hexdigest()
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
    ;;

discover-state-failures)
# Execute Discover's shared production recipe with inert persistence failures.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "invalid synthesis and failed writes stop presentation and later writes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
entry = root / 'skills/flow-discover/references/synthesize.md'
section = entry.read_text().split('### STEP 7:', 1)[1]
blocks = re.findall(r'```bash\n(.*?)\n```', section, re.S)
assert len(blocks) == 2, 'Expected the actual validation and state-write recipes'
recipe = '\n'.join(blocks)
operations = ['update_context_stdin:discover', 'update_metrics:provider:agy',
              'update_metrics:provider:codex', 'update_metrics:phases_completed']
reports = {
    'valid': ('## Key Findings\nverified findings\n', 'verified findings'),
    'late_findings': ('## Executive Summary\nsummary\n' + 'intro\n' * 52
                      + '## Key Findings\n\nfirst\nsecond\nthird\nfourth\n'
                      + '## Themes & Patterns\nother section\n', 'first second third'),
    'legacy_summary': ('## Summary\nlegacy result\n## Sources\nsource\n', 'legacy result'),
    'executive_summary': ('## Executive Summary\nexecutive result\n', 'executive result'),
    'subsections': ('## Key Findings\n### Latency\nrequests got faster\n'
                    '### Cost\nless compute\n## Sources\nsource only\n',
                    'requests got faster less compute'),
    'heading_only': ('## Key Findings\n### Latency fell by 30% [inference]\n'
                     '### Cost fell by 20% [inference]\n',
                     'Latency fell by 30% [inference] Cost fell by 20% [inference]'),
    'mixed_subsections': ('## Key Findings\n### Latency fell by 30% [inference]\n'
                          '### Cost\nless compute\n## Sources\nsource only\n',
                          'Latency fell by 30% [inference] less compute'),
    'no_context': ('## Sources\nsource only\n', None),
    'blank_context': ('## Key Findings\n  \n## Sources\nsource only\n', None),
}
scenarios = [('valid', value) for value in ['none'] + operations] + [
    (kind, 'none') for kind in reports if kind != 'valid'
] + [('missing', 'none'), ('empty', 'none'), ('directory', 'none')]
failures = []
checked = 0
for strict in (False, True):
    for conditional in (False, True):
        for synthesis_kind, failing in scenarios:
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                temporary = Path(temporary)
                plugin = temporary / 'plugin'
                (plugin / 'scripts').mkdir(parents=True)
                calls = temporary / 'calls'
                saved = temporary / 'saved'
                context = temporary / 'context'
                helper = plugin / 'scripts/state-manager.sh'
                helper.write_text('#!/bin/sh\n'
                                  'operation="$1:$2"\n'
                                  '[ "$operation" != update_metrics:provider ] || operation="$operation:$3"\n'
                                  'printf "%s\\n" "$operation" >> "$STATE_CALLS"\n'
                                  '[ "$operation" != "$FAIL_OPERATION" ] || exit 23\n'
                                  'if [ "$operation" = update_context_stdin:discover ]; then cat > "$STATE_CONTEXT"; fi\n'
                                  'printf "%s\\n" "$operation" >> "$STATE_SAVED"\n')
                helper.chmod(0o755)
                synthesis = temporary / 'synthesis.md'
                report, expected_context = reports.get(synthesis_kind, (None, None))
                if report is not None:
                    synthesis.write_text(report)
                elif synthesis_kind == 'empty':
                    synthesis.touch()
                elif synthesis_kind == 'directory':
                    synthesis.mkdir()
                env = dict(os.environ, OCTO_ROOT=str(plugin), SYNTHESIS_FILE=str(synthesis),
                           STATE_CALLS=str(calls), STATE_SAVED=str(saved), STATE_CONTEXT=str(context),
                           FAIL_OPERATION=failing,
                           FLEET_OUTPUT='codex|coding\nagy|research\ncodex|duplicate')
                program = recipe + '\nprintf "presentation reached\\n"'
                if conditional:
                    program = '(\n' + program + '\n) && exit 0; exit $?'
                result = subprocess.run(['bash', '-euo', 'pipefail', '-c', program] if strict else ['bash', '-c', program],
                                        env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                observed = calls.read_text().splitlines() if calls.exists() else []
                persisted = saved.read_text().splitlines() if saved.exists() else []
                success = expected_context is not None and failing == 'none'
                if expected_context is None:
                    expected = []
                    expected_saved = []
                elif failing == 'none':
                    expected = operations
                    expected_saved = operations
                else:
                    index = operations.index(failing)
                    expected = operations[:index + 1]
                    expected_saved = operations[:index]
                actual_context = context.read_text() if context.exists() else None
                if failing == 'update_context_stdin:discover':
                    expected_context = None
                if not ((result.returncode == 0) == success and observed == expected and
                        persisted == expected_saved and actual_context == expected_context and
                        ('presentation reached' in result.stdout) == success):
                    failures.append(f'{synthesis_kind=} {failing=} {strict=} {conditional=} '
                                    f'exit={result.returncode} writes={observed} saved={persisted} context={actual_context!r}')
                checked += 1
print(f'{checked - len(failures)}/{checked} actual Discover recipe controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Discover continued after invalid synthesis or failed state writes"; fi

test_case "Discover stops preparation when prior workflow state cannot be loaded"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_PREPARE'
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root, scratch = map(Path, sys.argv[1:])
trees = ('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
operations = ('init_state', 'set_current_workflow', 'get_decisions', 'read_state')
failures = []
checked = 0

with tempfile.TemporaryDirectory(dir=scratch) as directory:
    project = Path(directory)
    state = project / 'state'
    (state / 'state.json').mkdir(parents=True)
    fixture = project / 'fixture'
    manager = fixture / 'scripts/state-manager.sh'
    manager.parent.mkdir(parents=True)
    manager.write_text("""#!/usr/bin/env bash
printf '%s\\n' "$1" >> "$STATE_CALLS"
case "$1" in
    get_decisions) printf '%s\\n' '[{"decision":"Keep the saved choice","phase":"define","rationale":"fixture"}]' ;;
    read_state) printf '%s\\n' '{"context":{"define":"saved context"}}' ;;
esac
[[ "$1" != "$FAIL_OPERATION" ]]
""")
    manager.chmod(0o755)
    calls = project / 'calls'
    for tree in trees:
        reference = (root / tree / 'flow-discover/references/prepare.md').read_text()
        recipe = re.search(r'```bash\n(.*?)\n```', reference.split('### STEP 3:', 1)[1], re.S)[1]
        for options in (('-c',), ('-euo', 'pipefail', '-c')):
            for conditional in (False, True):
                for failing in ('none', 'real-init', *operations):
                    calls.write_text('')
                    real = failing == 'real-init'
                    env = dict(os.environ, OCTO_ROOT=str(root if real else fixture),
                               OCTOPUS_WORKFLOW_STATE_DIR=str(state),
                               STATE_CALLS=str(calls), FAIL_OPERATION=failing)
                    program = recipe + '\nprintf "fleet preparation reached\\n"'
                    if conditional:
                        program = '(\n' + program + '\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', *options, program], env=env, cwd=project,
                                            text=True, capture_output=True, timeout=10)
                    success = failing == 'none'
                    expected = () if real else (
                        operations if success else operations[:operations.index(failing) + 1]
                    )
                    observed = tuple(calls.read_text().splitlines())
                    if not ((result.returncode == 0) == success
                            and ('fleet preparation reached' in result.stdout) == success
                            and ('Keep the saved choice' in result.stdout) == success
                            and observed == expected
                            and (not real or 'not a regular file' in result.stderr)):
                        failures.append(f'{tree}: {options=} {conditional=} {failing=} '
                                        f'exit={result.returncode} calls={observed}')
                    checked += 1
    assert (state / 'state.json').is_dir(), 'initialization modified the existing directory'
print(f'{checked - len(failures)}/{checked} Discover preparation controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_PREPARE
then test_pass; else test_fail "Discover continued without its saved workflow state"; fi

test_case "Discover saves long finding lines without losing context or completion"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_LONG_FINDINGS'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
manager = root / 'scripts/state-manager.sh'
long_line = 'Résumé 漢字 ' * 32768 + 'last finding'
for tree in ('skills', 'codex-skills'):
    source = (root / tree / 'flow-discover/references/synthesize.md').read_text()
    section = source.split('### STEP 7:', 1)[1]
    recipe = '\n'.join(re.findall(r'```bash\n(.*?)\n```', section, re.S))
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        project = Path(temporary)
        report = project / 'synthesis.md'
        report.write_text(f'## Key Findings\n{long_line}\nsecond finding\n', encoding='utf-8')
        state = project / 'state'
        env = dict(os.environ, OCTO_ROOT=str(root), SYNTHESIS_FILE=str(report),
                   OCTOPUS_WORKFLOW_STATE_DIR=str(state), FLEET_OUTPUT='codex|research')
        subprocess.run([manager, 'init_state'], cwd=project, env=env,
                       check=True, capture_output=True, timeout=10)
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', recipe],
                                cwd=project, env=env, capture_output=True, text=True, timeout=10)
        assert result.returncode == 0, (tree, result.stderr)
        saved = json.loads((state / 'state.json').read_text())
        assert saved['context']['discover'] == long_line + ' second finding', tree
        assert saved['metrics']['provider_usage']['codex'] == 1, tree
        assert saved['metrics']['phases_completed'] == 1, tree
PY_LONG_FINDINGS
then test_pass; else test_fail "Discover failed to preserve long synthesis context"; fi

test_case "Discover guidance uses the synthesis path from the current run"
guidance_failures=()
for skill_tree in skills codex-skills; do
    guidance_path="$PROJECT_ROOT/$skill_tree/flow-discover/references/guidance.md"
    guidance="$(<"$guidance_path")"
    if [[ "$guidance" != *'Read `$SYNTHESIS_FILE`'* \
       || "$guidance" != *'Full research saved to: <full synthesis path for this run>'* ]] \
       || grep -E '(discover|probe)-synthesis-[^[:space:]]*\.md' "$guidance_path"; then
        guidance_failures+=("$skill_tree")
    fi
done
if [[ ${#guidance_failures[@]} -eq 0 ]]; then
    test_pass
else
    test_fail "Discover guidance does not consistently use SYNTHESIS_FILE in: ${guidance_failures[*]}"
fi

test_case "Discover credits the active host for in-conversation synthesis"
if python3 -I - "$PROJECT_ROOT" <<'PY_SYNTHESIS_HOST'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
trees = ('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')
failures = []
for tree in trees:
    references = root / tree / 'flow-discover/references'
    prepare = (references / 'prepare.md').read_text()
    guidance = (references / 'guidance.md').read_text()
    synthesis = (references / 'synthesize.md').read_text()

    if prepare.count('Synthesis: ${synthesis_host}') != 2 or re.search(
        r'^🔵 Claude:.*synthesis', prepare, re.M
    ):
        failures.append(f'{tree}: each preflight banner must credit the active host')
    banners = re.findall(r'^`{3}[^\n]*\n(.*?)^`{3}[ \t]*$', prepare, re.M | re.S)
    for context in ('Dev', 'Knowledge'):
        banner = next((block for block in banners if f'[{context}] Discover Phase:' in block), '')
        if '🔵 Claude CLI: ${claude_status}' not in banner.splitlines():
            failures.append(f'{tree}: the {context} banner must show Claude CLI availability')
    if '`claude:`' not in prepare:
        failures.append(f'{tree}: Claude CLI availability must come from the provider check')
    if len(re.findall(r'^ *### In-Conversation Synthesis$', guidance, re.M)) != 3 or (
        'Claude Synthesis' in guidance or 'Claude (You)' in guidance
    ):
        failures.append(f'{tree}: presentation examples must identify in-conversation synthesis')
    if '*Synthesis: <model or host that wrote the synthesis>*' not in synthesis or (
        'Claude Synthesizes' in synthesis or 'You (Claude)' in synthesis
    ):
        failures.append(f'{tree}: the synthesis recipe must credit its author separately')

for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_SYNTHESIS_HOST
then test_pass; else test_fail "Discover misattributes in-conversation synthesis"; fi

test_case "Discover uses one preparation banner per context"
if python3 -I - "$PROJECT_ROOT" <<'PY_BANNERS'
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
for tree in ('skills', 'codex-skills'):
    references = root / tree / 'flow-discover/references'
    prepare = (references / 'prepare.md').read_text()
    guidance = (references / 'guidance.md').read_text()
    examples = re.findall(r'^```[^\n]*\n(.*?)^```[ \t]*$', prepare, re.M | re.S)
    for context in ('Dev', 'Knowledge'):
        banners = [block for block in examples if f'[{context}] Discover Phase:' in block]
        if len(banners) != 1 or len(re.findall(r'^.* Antigravity CLI:', banners[0], re.M)) != 1:
            failures.append(f'{tree}: expected one Antigravity row in the {context} banner')
        elif banners[0].count('Session: ${discover_session_id}') != 1:
            failures.append(f'{tree}: expected one resolved session ID in the {context} banner')
    checks = [block for block in examples if 'scripts/helpers/check-providers.sh' in block]
    if len(checks) != 1:
        failures.append(f'{tree}: expected one provider preflight')
    else:
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory)
            (fixture / 'scripts/lib').mkdir(parents=True)
            (fixture / 'scripts/helpers').mkdir()
            (fixture / 'scripts/lib/session-id.sh').symlink_to(root / 'scripts/lib/session-id.sh')
            (fixture / 'scripts/helpers/check-providers.sh').write_text('printf "provider fixture\\n"\n')
            cases = (
                ({"CLAUDE_CODE_SESSION_ID": "claude-session"}, "Session: claude-session"),
                ({"CODEX_SESSION_ID": "codex-session"}, "Session: codex-session"),
                ({"OCTOPUS_HOST": "codex", "CODEX_TASK_ID": "codex-task",
                  "CLAUDE_SESSION_ID": "wrong-host"}, "Session: codex-task"),
                ({}, None),
            )
            for host, expected in cases:
                result = subprocess.run(['bash', '-eu', '-c', checks[0]],
                                        env=dict(host, PATH=os.environ['PATH'], OCTO_ROOT=directory),
                                        text=True, capture_output=True)
                expected_lines = ([expected] if expected else []) + ['provider fixture']
                if result.returncode or result.stdout.splitlines() != expected_lines:
                    failures.append(f'{tree}: unexpected session and provider preflight output for {host}')
    if ('{{VISUAL_INDICATORS}}' in guidance or 'CLAUDE OCTOPUS ACTIVATED' in guidance
            or 'skills/flow-discover/references/prepare.md' not in guidance):
        failures.append(f'{tree}: supplemental guidance must refer to the preparation banners')

for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_BANNERS
then test_pass; else test_fail "Discover preparation and guidance disagree about the banner"; fi

for skill_tree in skills codex-skills; do
    test_case "$skill_tree synthesis passes its output path to a fresh shell"
    synthesis_reference="$PROJECT_ROOT/$skill_tree/flow-discover/references/synthesize.md"
    path_recipe="$(sed -n '/^draft_dir=\$(mktemp /,/^```/ { /^```/d; p; }' "$synthesis_reference")"
    fixture_run_id='flow-1700000000-0123456789abcdef0123456789abcdef'
    expected_path="$HOME/.claude-octopus/results/probe-synthesis-${fixture_run_id}.md"
    if assignment="$(RUN_ID="$fixture_run_id" TMPDIR="$TEST_TMP_DIR" bash -eu -c "$path_recipe")" &&
       restored_path="$(bash -eu -c "$assignment"$'\n[[ -d "${SYNTHESIS_DRAFT%/*}" && ! -e "$SYNTHESIS_DRAFT" && "$SYNTHESIS_DRAFT" != "$SYNTHESIS_FILE" ]] && printf "%s" "${SYNTHESIS_FILE:?}"')" &&
       [[ "$restored_path" == "$expected_path" ]]; then
        test_pass
    else
        test_fail "The synthesis recipe did not pass its exact path to a fresh shell"
    fi
done

test_case "Discover validates URLs and frames content in fresh shells"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SECURITY'
import os
from pathlib import Path
import re
import subprocess
import sys

root, scratch = map(Path, sys.argv[1:])
failures = []
checked = 0
for tree in ('skills', 'codex-skills'):
    reference = root / tree / 'flow-discover/references/security.md'
    *prepare, frame = re.findall(
        r'^[ \t]*```bash\n(.*?)^[ \t]*```$', reference.read_text(), re.M | re.S
    )
    prepare = '\n'.join(prepare)
    source_url = 'https://example.com/article'
    payload = 'Example article content.'
    scenarios = (
        ('public URL', prepare, source_url, root, payload, (source_url,)),
        ('social URL', prepare, 'https://x.com/example/status/42',
         root, payload, ('https://api.fxtwitter.com/example/status/42',)),
        ('HTTP URL', prepare, 'http://example.com/', root, payload, None),
        ('invalid social path', prepare, 'https://x.com/example', root, payload, None),
        ('missing validation library', prepare, source_url, scratch, payload, None),
        ('framed content', frame, source_url, root, payload,
         (f'URL: {source_url}', payload)),
        ('empty content', frame, source_url, root, '', None),
        ('missing framing library', frame, source_url, scratch, payload, None),
    )
    for strict in ((), ('-euo', 'pipefail')):
        for name, recipe, url, plugin_root, content, expected in scenarios:
            env = dict(os.environ, OCTO_ROOT=str(plugin_root), url=url,
                       source_url=url, raw_content=content)
            env.pop('BASH_ENV', None)
            result = subprocess.run(
                ['bash', *strict, '-c', recipe + '\nprintf "recipe finished\\n"'],
                cwd=scratch, env=env, capture_output=True, text=True, timeout=10,
            )
            lines = result.stdout.splitlines()
            finished = lines[-1:] == ['recipe finished']
            if expected is None:
                passed = result.returncode != 0 and not lines
            else:
                passed = (result.returncode == 0 and finished and not result.stderr
                          and all(line in lines for line in expected))
                if name == 'framed content':
                    begin_m = [re.fullmatch(r'---BEGIN UNTRUSTED CONTENT \(([0-9a-f]{16})\)---', line) for line in lines]
                    end_m = [re.fullmatch(r'---END UNTRUSTED CONTENT \(([0-9a-f]{16})\)---', line) for line in lines]
                    begins = [m.group(1) for m in begin_m if m]
                    ends = [m.group(1) for m in end_m if m]
                    passed = passed and len(begins) == 1 and begins == ends
                if recipe == prepare:
                    passed = passed and lines[:-1] == list(expected)
            if not passed:
                failures.append(f'{tree} {name} {strict}: exit={result.returncode}, '
                                f'stdout={result.stdout!r}, stderr={result.stderr!r}')
            checked += 1
print(f'{checked - len(failures)}/{checked} Discover external-content recipe controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_SECURITY
then test_pass; else test_fail "Discover could not validate a URL or frame fetched content"; fi
    ;;

deliver-state-failures)
# Execute the delivered skill recipes with failing persistence helpers.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
test_case "failed state operations stop validation, completion, and shipping guidance"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTROLS'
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
for tree in ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    entry = root / tree / 'flow-deliver/SKILL.md'
    text = entry.read_text()
    for section, operations in (
        ('### STEP 3: Read Prior State', ['project_root', 'init_state', 'get_decisions',
                                         'get_context discover', 'get_context define', 'get_context develop',
                                         'set_current_workflow']),
        ('### STEP 6: Update State', ['update_context', 'update_metrics', 'show_summary']),
        ('## Post-Delivery: Route to Ship', ['update_state']),
    ):
        recipe = re.search(r'```bash\n(.*?)\n```', text.split(section, 1)[1], re.S)[1]
        for strict in (False, True):
            for conditional in (False, True):
                for failing in ['none'] + operations:
                    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                        temporary = Path(temporary)
                        plugin = temporary / 'plugin'
                        helpers = plugin / 'scripts/helpers'
                        helpers.mkdir(parents=True)
                        for helper in ('workflow-result.sh', 'read-verified-workflow-report.py'):
                            (helpers / helper).symlink_to(root / 'scripts/helpers' / helper)
                        calls = temporary / 'calls'
                        # Record only successful writes as durable state. A failure
                        # must retain those writes and prevent subsequent operations.
                        saved = temporary / 'saved'
                        helper_text = r"""#!/bin/sh
operation=$1
if [ "$operation" = get_context ]; then operation="$1 $2"; fi
printf '%s\n' "$operation" >> "$STATE_CALLS"
[ "$operation" != "$FAIL_OPERATION" ] || exit 23
printf '%s\n' "$operation" >> "$SAVED_STATE"
case "$operation" in
    project_root) pwd ;;
    get_decisions) printf '%s\n' '[{"decision":"Saved decision","phase":"develop"}]' ;;
    get_context*) printf '%s\n' "Saved $2 context" ;;
esac
"""
                        for name in ('state-manager.sh', 'octo-state.sh'):
                            helper = plugin / 'scripts' / name
                            helper.write_text(helper_text)
                            helper.chmod(0o755)
                        validation = temporary / 'validation.md'
                        validation.write_text('## Summary\nPass\nreview accepted\n')
                        env = dict(os.environ, OCTO_ROOT=str(plugin),
                                   CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                                   VALIDATION_PLUGIN_ROOT=str(plugin), OCTOPUS_PROJECT_PERSISTENCE='false',
                                   VALIDATION_FILE=str(validation),
                                   VALIDATION_SHA256=hashlib.sha256(validation.read_bytes()).hexdigest(), STATE_CALLS=str(calls),
                                   SAVED_STATE=str(saved), FAIL_OPERATION=failing)
                        program = recipe + '\nprintf "completion reached\\n"'
                        if conditional:
                            program = '(\n' + program + '\n) && exit 0; exit $?'
                        result = subprocess.run(['bash', '-euc' if strict else '-c', program],
                                                env=env, cwd=temporary, capture_output=True, text=True, timeout=10)
                        observed = calls.read_text().splitlines() if calls.exists() else []
                        persisted = saved.read_text().splitlines() if saved.exists() else []
                        expected = operations if failing == 'none' else operations[:operations.index(failing) + 1]
                        expected_saved = operations if failing == 'none' else expected[:-1]
                        context_markers = ('Validation Context Summary:', 'Saved decision',
                                           'Saved discover context', 'Saved define context', 'Saved develop context')
                        expected_context = section.startswith('### STEP 3') and failing == 'none'
                        context_matches = all((marker in result.stdout) == expected_context
                                              for marker in context_markers)
                        completion = any(marker in result.stdout for marker in
                                         ('completion reached', 'Session Complete', 'WORKFLOW COMPLETE', 'Project ready!'))
                        valid = ((result.returncode == 0) == (failing == 'none') and
                                 observed == expected and persisted == expected_saved and
                                 context_matches and
                                 completion == (failing == 'none'))
                        if not valid:
                            failures.append(f'{tree}: {section}, fail={failing}, strict={strict}, '
                                            f'conditional={conditional}, exit={result.returncode}, '
                                            f'calls={observed}, saved={persisted}, completion={completion}')
                        checked += 1
print(f'{checked - len(failures)}/{checked} actual Deliver state controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_CONTROLS
then test_pass; else test_fail "Deliver continued after a failed state operation"; fi
test_case "fresh shells require the validated report bytes before state writes or PR comments"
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
with tempfile.TemporaryDirectory(dir=sys.argv[2], prefix='deliver report ') as temporary:
    directory = Path(temporary)
    scripts = directory / 'scripts'
    scripts.mkdir()
    helpers = scripts / 'helpers'
    helpers.mkdir()
    for helper in ('workflow-result.sh', 'read-verified-workflow-report.py'):
        (helpers / helper).symlink_to(root / 'scripts/helpers' / helper)
    side_effect = directory / 'side effect'
    for helper, script in (
        ('state-manager.sh', 'printf "%s\\n" "$1" >> "$SIDE_EFFECT"'),
        ('safe-gh-comment.sh', 'cat >> "$SIDE_EFFECT"'),
    ):
        path = scripts / helper
        path.write_text(f'#!/bin/bash\n{script}\n')
        path.chmod(0o755)
    valid = directory / 'validated report.md'
    valid.write_text('## Status: COMPLETE\n## Summary\nPass\nValidated review\n')
    no_summary = directory / 'validated report without summary.md'
    no_summary.write_text('## Status: COMPLETE\nValidated review\n')
    empty = directory / 'empty.md'
    empty.touch()
    unrelated = directory / 'delivery-newer.md'
    unrelated.write_text('## Summary\nPass\nUnrelated review\n')
    replaced = directory / 'replaced.md'
    replaced.write_bytes(unrelated.read_bytes())
    linked = directory / 'linked.md'
    linked.symlink_to(valid)
    valid_digest = hashlib.sha256(valid.read_bytes()).hexdigest()
    no_summary_digest = hashlib.sha256(no_summary.read_bytes()).hexdigest()
    git_and_gh = """
git() { echo feature; }
gh() {
    case "$1 $2" in
        'pr list') echo 123 ;;
        'repo view') echo test/example ;;
        *) return 1 ;;
    esac
}
"""
    for tree in ('.claude/skills', 'skills', 'codex-skills'):
        text = (root / tree / 'flow-deliver/SKILL.md').read_text()
        for section in ('### STEP 6: Update State', '#### Post to PR'):
            recipe = re.search(r'```bash\n(.*?)\n```', text.split(section, 1)[1], re.S)[1]
            for shell in ('-c', '-euo'):
                for report, digest, plugin, admitted in (
                    (None, valid_digest, directory, False), ('', valid_digest, directory, False),
                    (directory / 'missing.md', valid_digest, directory, False),
                    (directory, valid_digest, directory, False), (empty, valid_digest, directory, False),
                    (valid, None, directory, False), (valid, '0' * 64, directory, False),
                    (replaced, valid_digest, directory, False), (linked, valid_digest, directory, False),
                    (valid, valid_digest, None, False), (valid, valid_digest, directory, True),
                    (no_summary, no_summary_digest, directory, True),
                ):
                    # A later shell can point at another installed version.
                    stale_plugin = directory / 'other installation'
                    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(stale_plugin), CODEX_PLUGIN_ROOT=str(stale_plugin),
                               SIDE_EFFECT=str(side_effect))
                    env.pop('VALIDATION_FILE', None)
                    env.pop('VALIDATION_SHA256', None)
                    env.pop('VALIDATION_PLUGIN_ROOT', None)
                    if plugin is not None:
                        env['VALIDATION_PLUGIN_ROOT'] = str(plugin)
                    if digest is not None:
                        env['VALIDATION_SHA256'] = digest
                    if report is not None:
                        env['VALIDATION_FILE'] = str(report)
                    flags = ['-euo', 'pipefail', '-c'] if shell == '-euo' else ['-c']
                    program = git_and_gh + '(\n' + recipe + '\nprintf "completion reached\\n"\n) && exit 0; exit $?'
                    result = subprocess.run(['bash', *flags, program], env=env, cwd=directory,
                                            capture_output=True, text=True, timeout=10)
                    effect = side_effect.read_text() if side_effect.exists() else ''
                    side_effect.unlink(missing_ok=True)
                    expected_effect = ('Validated review' in effect and 'Unrelated review' not in effect
                                       if section == '#### Post to PR'
                                       else effect.splitlines() == ['update_context', 'update_metrics', 'show_summary'])
                    if admitted:
                        passed = result.returncode == 0 and 'completion reached' in result.stdout and expected_effect
                    else:
                        passed = (result.returncode != 0 and 'completion reached' not in result.stdout
                                  and not effect and 'validated report' in result.stderr.lower())
                    if not passed:
                        failures.append(f'{tree}: {section}, {shell}, report={report!r}, digest={digest!r}, exit={result.returncode}, '
                                        f'evidence={effect!r}, stderr={result.stderr.strip()!r}')
                    checked += 1
print(f'{checked - len(failures)}/{checked} Deliver report handoff controls passed')
for failure in failures:
    print(failure, file=sys.stderr)
sys.exit(bool(failures))
PY_REPORT
then test_pass; else test_fail "Deliver accepted a missing or unreadable validated report"; fi
test_case "actual summary reads fail without printing success-shaped output"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SUMMARY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
helper = root / 'scripts/state-manager.sh'
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
    directory = Path(temporary)
    env = dict(os.environ, OCTOPUS_WORKFLOW_STATE_DIR=str(directory))
    subprocess.run([str(helper), 'init_state'], env=env, capture_output=True, check=True)
    state_file = directory / 'state.json'
    original = state_file.read_text()
    good = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
    assert good.returncode == 0 and 'Active Blockers: 0' in good.stdout
    baseline = json.loads(original)
    malformed_records = (
        {"decisions": "three"},
        {"decisions": {"one": {}}},
        {"decisions": [{}, None]},
        {"decisions": [{}, True]},
        {"blockers": [{"status": "active"}, None]},
        {"blockers": [{"status": "active"}, False]},
    )
    for sections in malformed_records:
        saved = json.dumps(dict(baseline, **sections))
        state_file.write_text(saved)
        result = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True)
        assert result.returncode != 0 and not result.stdout, (sections, result.returncode, result.stdout)
        assert "Expected workflow " in result.stderr, result.stderr
        assert state_file.read_text() == saved
    corruptions = ('', ' \n\t', 'invalid JSON', original + original,
                   json.dumps(dict(baseline, blockers={})),
                   json.dumps(dict(baseline, blockers='active')),
                   json.dumps(dict(baseline, blockers=None)),
                   json.dumps({key: value for key, value in baseline.items() if key != 'blockers'}))
    for corrupted in corruptions:
        state_file.write_text(corrupted)
        result = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
        assert result.returncode != 0 and not result.stdout, (result.returncode, result.stdout)
    legacy = {key: value for key, value in baseline.items() if key != "decisions"}
    for sections in (legacy, dict(legacy, decisions=None)):
        state_file.write_text(json.dumps(sections))
        empty = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True, check=True)
        assert empty.stdout == good.stdout, empty.stdout
    state_file.write_text(json.dumps(dict(baseline, decisions=[{}, {}],
                                         blockers=[{"status": "active"}, {"status": "resolved"}])))
    counted = subprocess.run([str(helper), "show_summary"], env=env, capture_output=True, text=True, check=True)
    assert "Decisions: 2" in counted.stdout and "Active Blockers: 1" in counted.stdout, counted.stdout
    state_file.write_text(original)
    restored = subprocess.run([str(helper), 'show_summary'], env=env, capture_output=True, text=True)
    assert restored.returncode == 0 and restored.stdout == good.stdout
    total = len(corruptions) + len(malformed_records) + 5
    print(f'{total}/{total} production summary controls passed')
PY_SUMMARY
then test_pass; else test_fail "summary read failure was hidden"; fi
test_case "resume a failed summary without repeating successful metrics writes"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_RETRY'
import json
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
helper = root / 'scripts/state-manager.sh'
for tree in ('.claude/skills', 'skills'):
    text = (root / tree / 'flow-deliver/SKILL.md').read_text()
    section = text.split('### STEP 6:', 1)[1].split('### STEP 7:', 1)[0]
    assert 'resume at the failed operation' in section
    assert 'Do not repeat successful context or' in section
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    resume = recipe.split('# Display final state summary', 1)[1]
    with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
        directory = Path(temporary)
        validation = directory / 'validation.md'
        validation.write_text('## Summary\nPass\nreview accepted\n')
        env = dict(os.environ, VALIDATION_PLUGIN_ROOT=str(root),
                   VALIDATION_FILE=str(validation), VALIDATION_SHA256=hashlib.sha256(validation.read_bytes()).hexdigest(),
                   OCTOPUS_WORKFLOW_STATE_DIR=str(directory / 'state'))
        subprocess.run([str(helper), 'init_state'], env=env, capture_output=True, check=True)
        state_file = directory / 'state/state.json'
        state = json.loads(state_file.read_text())
        state['blockers'] = None
        state_file.write_text(json.dumps(state))
        failed = subprocess.run(['bash', '-euc', recipe], env=env, capture_output=True, text=True)
        state = json.loads(state_file.read_text())
        assert failed.returncode != 0 and state['metrics']['phases_completed'] == 1
        assert state['context']['deliver'].strip() == 'Pass review accepted'
        state['blockers'] = []
        state_file.write_text(json.dumps(state))
        before = state_file.read_bytes()
        retried = subprocess.run(['bash', '-euc', resume], env=env, capture_output=True, text=True)
        assert retried.returncode == 0 and 'Active Blockers: 0' in retried.stdout
        assert state_file.read_bytes() == before, 'summary retry repeated a successful write'
print('2/2 production failed-summary resume controls passed')
PY_RETRY
then test_pass; else test_fail "summary retry repeated successful writes"; fi
test_case "shipping completes only the recorded Deliver phase"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SHIP'
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
helper = root / 'scripts/octo-state.sh'
env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root))
failures = []
checked = 0
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-deliver/SKILL.md').read_text()
    section = text.split('## Post-Delivery: Route to Ship', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for phase in ('3', '4', '5', 'malformed'):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            project = Path(directory)
            subprocess.run([helper, 'init_project'], cwd=project, env=env,
                           capture_output=True, check=True, timeout=10)
            state = project / '.octo/STATE.md'
            if phase == 'malformed':
                state.write_text(state.read_text().replace('**Current Phase:** 1', '**Current Phase:** unknown'))
            else:
                setup = subprocess.run([helper, 'update_state', '--phase', phase, '--status', 'in_progress'],
                                       cwd=project, env=env, text=True, capture_output=True, timeout=10)
                assert setup.returncode == 0, setup.stderr
            before = state.read_bytes()
            result = subprocess.run(['bash', '-euc', recipe], cwd=project, env=env, text=True,
                                    capture_output=True, timeout=10)
            if phase == '4':
                status = subprocess.check_output([helper, 'get_phase_status', '4'], cwd=project,
                                                 env=env, text=True, timeout=10).strip()
                valid = result.returncode == 0 and status == 'complete' and 'Project ready!' in result.stdout
            else:
                valid = (result.returncode != 0 and state.read_bytes() == before
                         and 'Project ready!' not in result.stdout and 'phase' in result.stderr.lower())
            if not valid:
                failures.append(f'{tree}: phase {phase}: exit={result.returncode}, {result.stderr.strip()}')
            checked += 1
print(f'{checked - len(failures)}/{checked} Deliver shipping phase controls passed')
if failures:
    raise SystemExit('\n'.join(failures))
PY_SHIP
then test_pass; else test_fail "Deliver shipping completed the wrong phase"; fi
    ;;

ink-compact-delivery)
# Regression checks for compact /octo:ink delivery context.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null


# shellcheck source=/dev/null
source "$WORKFLOWS"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
WORKSPACE_DIR="$TEST_ROOT/workspace"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

make_payload() {
    local token="$1"
    local count="$2"
    local i
    for i in $(seq 1 "$count"); do
        printf '%s line %04d: repeated raw provider output for delivery regression\n' "$token" "$i"
    done
}

reset_results() {
    rm -rf "$RESULTS_DIR"
    mkdir -p "$RESULTS_DIR"
}

only_delivery_file() {
    local files=("$RESULTS_DIR"/delivery-*.md)
    [[ ${#files[@]} -eq 1 && -f "${files[0]}" ]] || return 1
    printf '%s\n' "${files[0]}"
}

reset_results
probe_file="$RESULTS_DIR/probe-synthesis-test.md"
grasp_file="$RESULTS_DIR/grasp-consensus-test.md"
tangle_file="$RESULTS_DIR/tangle-validation-test.md"

{
    echo "# Probe"
    echo "[Synthesis failed - raw results attached]"
    make_payload "PROBE_RAW" 180
} > "$probe_file"

printf '%s\n' "# Grasp" "Consensus: use bounded delivery context." > "$grasp_file"

{
    echo "# Tangle"
    echo "### Quality Gate: PASSED"
    make_payload "TANGLE_RAW" 180
    echo "RAW_TAIL_SHOULD_NOT_APPEAR"
} > "$tangle_file"

# shellcheck disable=SC2034
OCTOPUS_INK_FILE_CONTEXT_CHARS=900
# shellcheck disable=SC2034
OCTOPUS_INK_CONTEXT_CHARS=4200

test_case "compact delivery context is bounded and sanitizes failed synthesis markers"
context="$(build_ink_delivery_context "$tangle_file")"
if [[ ${#context} -le 5200 ]] && \
   [[ "$context" == *"## Source: Tangle Validation"* ]] && \
   [[ "$context" == *"## Source: Grasp Consensus"* ]] && \
   [[ "$context" == *"## Source: Probe Synthesis"* ]] && \
   [[ "$context" == *"Upstream phase synthesis failed; raw fallback omitted"* ]] && \
   [[ "$context" != *"[Synthesis failed - raw results attached]"* ]] && \
   [[ "$context" == *"truncated by ink delivery context"* ]] && \
   [[ "$context" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
    test_pass
else
    test_fail "compact delivery context did not stay bounded/sanitized"
fi

test_case "delivery context leaves out other runs' validation reports when one is named"
other_tangle="$RESULTS_DIR/tangle-validation-zz-other.md"
printf '%s\n' "# Tangle" "OTHER_RUN_REPORT" > "$other_tangle"
touch -t 203001010000 "$other_tangle"
named_context="$(OCTOPUS_INK_CONTEXT_CHARS=60000 build_ink_delivery_context "$tangle_file")"
unnamed_context="$(OCTOPUS_INK_CONTEXT_CHARS=60000 build_ink_delivery_context "")"
rm -f "$other_tangle"
if [[ "$named_context" == *"TANGLE_RAW"* && "$named_context" != *"OTHER_RUN_REPORT"* && \
      "$named_context" == *"## Source: Grasp Consensus"* && "$unnamed_context" == *"OTHER_RUN_REPORT"* ]]; then
    test_pass
else
    test_fail "delivery context mixed validation reports from different runs"
fi

test_case "delivery context keeps the earlier waves of the named run"
printf '%s\n' "# Tangle" "FIRST_WAVE_REPORT" > "$RESULTS_DIR/tangle-validation-100-wave-1.md"
printf '%s\n' "# Tangle" "SECOND_WAVE_REPORT" > "$RESULTS_DIR/tangle-validation-100-wave-2.md"
printf '%s\n' "# Tangle" "OTHER_RUN_REPORT" > "$RESULTS_DIR/tangle-validation-1001-wave-1.md"
printf '%s\n' "# Tangle" "OTHER_RUN_REPORT" > "$RESULTS_DIR/tangle-validation-100-wave-hotfix.md"
# An earlier run that reused this run ID.
printf '%s\n' "# Tangle" "<!-- octopus-workflow-invocation: earlier -->" "OTHER_RUN_REPORT" > "$RESULTS_DIR/tangle-validation-100-wave-3.md"
wave_context="$(OCTOPUS_INK_CONTEXT_CHARS=60000 build_ink_delivery_context "$RESULTS_DIR/tangle-validation-100-wave-2.md")"
rm -f "$RESULTS_DIR"/tangle-validation-100*-wave-*.md
if [[ "$wave_context" == *"FIRST_WAVE_REPORT"* && "$wave_context" == *"SECOND_WAVE_REPORT"* && \
      "$wave_context" != *"OTHER_RUN_REPORT"* ]]; then
    test_pass
else
    test_fail "delivery context lost a wave of its own run or added another run"
fi

CYAN=""
GREEN=""
MAGENTA=""
NC=""
DRY_RUN=false
SUPPORTS_BATCH_COMMAND=false
OCTOPUS_REVIEW_4X10=false
AGY_EMPTY_SUCCESS=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
retrospective_ceremony() { :; }
score_cross_model_review() { echo "10:10:10:10"; }
format_review_scorecard() { :; }
write_structured_decision() { :; }
octopus_complete() { :; }
octo_provider_allowed() { return 0; }
agy() { :; }
run_agent_sync() {
    local provider="$1"
    local role="${4:-}"
    local phase="${5:-}"
    if [[ "$role" == "synthesizer" ]]; then
        printf '%s\n' "$provider" >> "$TEST_ROOT/synthesis-calls"
    fi
    if [[ "$provider" == "agy" && "$AGY_EMPTY_SUCCESS" == "true" ]]; then
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$role" == "synthesizer" && "$phase" == "ink" ]]; then
        printf '%s\n' "SONNET_SYNTHESIS_MARKER"
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$phase" == "ink" ]]; then
        printf '%s\n' \
            "Security: 10/10" \
            "Reliability: 10/10" \
            "Performance: 10/10" \
            "Accessibility: 10/10" \
            "No issues found."
        return 0
    fi
    return 1
}

test_case "ink fallback delivery does not attach raw phase artifacts"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ -n "$delivery_file" ]] && \
       [[ "$delivery_content" == *"Automated synthesis unavailable."* ]] && \
       [[ "$delivery_content" == *"Context policy: bounded excerpts"* ]] && \
       [[ "$delivery_content" != *"[Synthesis failed - raw results attached]"* ]] && \
       [[ "$delivery_content" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
        test_pass
    else
        test_fail "fallback delivery attached raw artifacts or propagated failed synthesis marker"
    fi
else
    test_fail "ink_deliver returned non-zero in fallback scenario"
fi

test_case "ink proceeds when an optional delivery excerpt cannot be read"
unreadable="$RESULTS_DIR/supporting-unreadable.md"
make_payload OPTIONAL_RESULT 40 > "$unreadable"
if (
    head() {
        if [[ "${*: -1}" == "$unreadable" ]]; then
            return 1
        fi
        command head "$@"
    }
    ink_deliver "Deliver with the supplied Develop report" "$tangle_file" &&
        grep -Fq 'Results synthesized: 3 compact source files' "$INK_DELIVERY_FILE" &&
        ! grep -Fq 'supporting-unreadable.md' "$INK_DELIVERY_FILE"
) > "$TEST_ROOT/optional.out" 2> "$TEST_ROOT/optional.err" &&
   grep -Fq 'Skipping unreadable supporting delivery report' "$TEST_ROOT/optional.err"; then
    test_pass
else
    test_fail "Ink stopped or included a partial optional excerpt"
fi
rm -f -- "$unreadable"

test_case "ink falls back when agy succeeds with empty synthesis"
AGY_EMPTY_SUCCESS=true
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"Automated synthesis unavailable."* ]]; then
        test_pass
    else
        test_fail "empty successful agy synthesis produced an empty delivery"
    fi
else
    test_fail "ink_deliver returned non-zero for empty successful agy synthesis"
fi

AGY_EMPTY_SUCCESS=false
_aggregate_pick_synth_agent() { echo "claude-sonnet"; }

test_case "ink synthesizes with the shared picker's claude-sonnet when agy is not chosen"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"SONNET_SYNTHESIS_MARKER"* ]] && \
       [[ "$delivery_content" != *"Automated synthesis unavailable."* ]]; then
        test_pass
    else
        test_fail "ink ignored the shared synthesis picker and used the fallback stub"
    fi
else
    test_fail "ink_deliver returned non-zero with a claude-sonnet synthesizer"
fi

_aggregate_pick_synth_agent() { echo ""; }

test_case "ink falls back when the shared picker finds no synthesizer"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1; then
    delivery_file="$(ls -t "$RESULTS_DIR"/delivery-*.md 2>/dev/null | head -1)"
    delivery_content="$(cat "$delivery_file")"
    if [[ "$delivery_content" == *"Automated synthesis unavailable."* ]] && \
       [[ "$delivery_content" != *"SONNET_SYNTHESIS_MARKER"* ]]; then
        test_pass
    else
        test_fail "ink synthesized although the shared picker found no synthesizer"
    fi
else
    test_fail "ink_deliver returned non-zero when no synthesizer is available"
fi

# Exercise the real picker with an installed but disallowed provider.
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/parallel.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
# shellcheck disable=SC2034
OCTO_ALLOWED_PROVIDERS="codex claude"
claude() { :; }

test_case "ink's real picker honors the allowlist and selects Claude"
rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/synthesis-calls"
if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1 && \
   [[ "$(cat "$TEST_ROOT/synthesis-calls")" == "claude-sonnet" ]] && \
   delivery_file="$(only_delivery_file)" && \
   grep -q 'SONNET_SYNTHESIS_MARKER' "$delivery_file"; then
    test_pass
else
    test_fail "real picker did not use the allowed Claude synthesizer"
fi

unset -f octo_provider_allowed
for picker_state in loaded absent; do
    [[ "$picker_state" == loaded ]] || unset -f _aggregate_pick_synth_agent
    test_case "ink skips synthesis without authorization, picker $picker_state"
    rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/synthesis-calls"
    if ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1 && \
       [[ ! -s "$TEST_ROOT/synthesis-calls" ]] && \
       delivery_file="$(only_delivery_file)" && \
       grep -q 'Automated synthesis unavailable.' "$delivery_file"; then
        test_pass
    else
        test_fail "ink attempted synthesis without an authorization helper"
    fi
done

for rejected_stage in review simplification synthesis; do
    test_case "ink rejects context-budget failure during $rejected_stage without publishing completion"
    if (
        rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/budget-rejected"
        SUPPORTS_BATCH_COMMAND=false
        [[ "$rejected_stage" != simplification ]] || SUPPORTS_BATCH_COMMAND=true
        octo_provider_allowed() { return 0; }
        _aggregate_pick_synth_agent() { echo claude-sonnet; }
        run_agent_sync() {
            local stage=review
            [[ "${4:-}" != synthesizer ]] || stage=synthesis
            [[ "$2" != 'Review the following code changes'* ]] || stage=simplification
            if [[ "$stage" == "$rejected_stage" ]]; then
                printf '%s\n' "$stage" > "$TEST_ROOT/budget-rejected"
                return 78
            fi
            printf 'Completed %s\n' "$stage"
        }
        rc=0
        ink_deliver "Audit the complete committed source" "$tangle_file" > "$TEST_ROOT/budget-output" 2>&1 || rc=$?
        [[ "$rc" == 78 && "$(cat "$TEST_ROOT/budget-rejected")" == "$rejected_stage" ]] &&
            ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
            ! grep -q 'Final document:' "$TEST_ROOT/budget-output"
    ); then test_pass; else test_fail "budget rejection became a completed delivery at $rejected_stage"; fi
done

for review_output in empty whitespace; do
    for strategy in fail summarize; do
        test_case "ink handles $review_output review output under $strategy strategy"
        if (
            rm -f "$RESULTS_DIR"/delivery-*.md
            OCTOPUS_OVERSIZE_STRATEGY="$strategy"
            SUPPORTS_BATCH_COMMAND=false
            _aggregate_pick_synth_agent() { echo claude-sonnet; }
            run_agent_sync() {
                if [[ "${4:-}" == code-reviewer ]]; then
                    [[ "$review_output" != whitespace ]] || printf ' \t\n'
                    return 0
                fi
                echo "Completed synthesis"
            }
            rc=0
            ink_deliver "Audit committed source" "$tangle_file" > "$TEST_ROOT/empty-review-output" 2>&1 || rc=$?
            if [[ "$strategy" == fail ]]; then
                [[ "$rc" -ne 0 ]] &&
                    ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
                    ! grep -q 'Final document:' "$TEST_ROOT/empty-review-output"
            else
                [[ "$rc" == 0 ]] && compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
            fi
        ); then test_pass; else test_fail "unexpected $review_output review disposition under $strategy"; fi
    done
done

for review_status in 1 42; do
    for review_output in empty partial; do
        for strategy in fail summarize; do
            test_case "ink handles failed review $review_status with $review_output output under $strategy"
            if (
                rm -f "$RESULTS_DIR"/delivery-*.md "$TEST_ROOT/failed-review-synthesis"
                # shellcheck disable=SC2034
                OCTOPUS_OVERSIZE_STRATEGY="$strategy"
                SUPPORTS_BATCH_COMMAND=false
                _aggregate_pick_synth_agent() { echo claude-sonnet; }
                run_agent_sync() {
                    if [[ "${4:-}" == code-reviewer ]]; then
                        [[ "$review_output" != partial ]] || echo 'Incomplete review'
                        return "$review_status"
                    fi
                    touch "$TEST_ROOT/failed-review-synthesis"
                    echo 'Completed synthesis'
                }
                rc=0
                ink_deliver "Audit committed source" "$tangle_file" > "$TEST_ROOT/failed-review-output" 2>&1 || rc=$?
                if [[ "$strategy" == fail ]]; then
                    [[ "$rc" == "$review_status" ]] &&
                        [[ ! -e "$TEST_ROOT/failed-review-synthesis" ]] &&
                        ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null &&
                        ! grep -q 'Final document:' "$TEST_ROOT/failed-review-output"
                else
                    [[ "$rc" == 0 ]] && compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
                fi
            ); then test_pass; else test_fail "unexpected failed-review disposition under $strategy"; fi
        done
    done
done

for audit_fixture in stale empty; do
    test_case "committed audit uses the source prompt with $audit_fixture phase artifacts"
    if (
        reset_results
        if [[ "$audit_fixture" == stale ]]; then
            printf '%s\n' 'Summary for an earlier feature' > "$RESULTS_DIR/probe-synthesis-old.md"
        fi
        SUPPORTS_BATCH_COMMAND=true
        octo_provider_allowed() { return 0; }
        _aggregate_pick_synth_agent() { echo claude-sonnet; }
        run_agent_sync() {
            printf '%s\n' "$2" >> "$TEST_ROOT/audit-prompts"
            echo 'Completed audit stage'
        }
        rm -f "$TEST_ROOT/audit-prompts"
        ink_deliver "Review the committed change in export.py" "" --committed-audit > "$TEST_ROOT/audit-output" 2>&1 &&
            [[ "$(grep -c 'Review the committed change in export.py' "$TEST_ROOT/audit-prompts")" == 3 ]] &&
            ! grep -q 'earlier feature' "$TEST_ROOT/audit-prompts" &&
            delivery_file="$(only_delivery_file)" &&
            grep -q 'Context policy: committed audit prompt only' "$delivery_file"
    ); then
        test_pass
    else
        test_fail "committed audit did not use the committed source for all review stages"
    fi
done

test_case "ordinary deliver still requires results with an ambient audit setting"
if (
    reset_results
    ! OCTOPUS_INK_COMMITTED_AUDIT=1 ink_deliver "Deliver the feature" > "$TEST_ROOT/audit-output" 2>&1 &&
        ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
); then
    test_pass
else
    test_fail "an ambient audit setting changed ordinary delivery"
fi
    ;;

ink-retrospective-gate)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"



# shellcheck source=/dev/null
source "$WORKFLOWS"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
WORKSPACE_DIR="$TEST_ROOT/workspace"
RETROSPECTIVE_LOG="$TEST_ROOT/retrospective-calls"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
DRY_RUN=false
# shellcheck disable=SC2034
SUPPORTS_BATCH_COMMAND=false
# shellcheck disable=SC2034
OCTOPUS_REVIEW_4X10=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
score_cross_model_review() { echo "10:10:10:10"; }
format_review_scorecard() { :; }
write_structured_decision() { :; }
octopus_complete() { :; }
octo_provider_allowed() { return 1; }
run_agent_sync() { return 1; }
retrospective_ceremony() { printf '%s\n' "$2" >> "$RETROSPECTIVE_LOG"; }

retrospective_calls() {
    if [[ -f "$RETROSPECTIVE_LOG" ]]; then
        wc -l < "$RETROSPECTIVE_LOG" | tr -d '[:space:]'
    else
        echo 0
    fi
}

deliver_with_tangle_gate() {
    local gate_line="$1"
    local tangle_file="$RESULTS_DIR/tangle-validation-test.md"

    rm -rf "$RESULTS_DIR" "$RETROSPECTIVE_LOG"
    mkdir -p "$RESULTS_DIR"
    {
        printf '%s\n' '# Tangle' '<!-- octopus-task-bytes: 4 -->' '## Task: task'
        [[ -z "$gate_line" ]] || echo "$gate_line"
        echo "Implementation notes for the requested feature."
    } > "$tangle_file"

    ink_deliver "Implement the requested feature" "$tangle_file" >/dev/null 2>&1
}

test_case "ink rejects an unusable explicit Develop report before dispatch"
if (
    cd "$TEST_ROOT" || exit 1
    printf '%s\n' 'Earlier phase report' > "$RESULTS_DIR/probe-synthesis-earlier.md"
    mkdir directory
    : > empty.md
    mkfifo fifo || exit 1
    printf '%s\n' 'Unreadable report' > unreadable.md
    chmod 000 unreadable.md
    run_agent_sync() { touch dispatched; }
    reports=(missing.md empty.md directory fifo)
    [[ -r unreadable.md ]] || reports+=(unreadable.md)
    for report in "${reports[@]}"; do
        if ink_deliver task "$report" >/dev/null 2>&1 || [[ -e dispatched ]]; then
            exit 1
        fi
    done
    ! compgen -G "$RESULTS_DIR/delivery-*.md" >/dev/null
); then
    test_pass
else
    test_fail "ink dispatched or published with an unusable Develop report"
fi

for gate_line in "" '### Quality Gate: UNKNOWN'; do
    test_case "ink keeps an explicit Develop report with no passing gate partial (${gate_line:-missing})"
    if deliver_with_tangle_gate "$gate_line" &&
       [[ "$INK_DELIVERY_COMPLETE" == false ]] &&
       [[ "$(retrospective_calls)" == 0 ]] &&
       grep -Fxq '## Status: PARTIAL - Review Required' "$INK_DELIVERY_FILE" &&
       grep -Fxq -- '- Pre-delivery checks: NEEDS REVIEW' "$INK_DELIVERY_FILE"; then
        test_pass
    else
        test_fail "ink certified a delivery without a recognized Develop gate"
    fi
done

test_case "ink uses the Develop report available after cost approval for both its gate and context"
if (
    report="$RESULTS_DIR/tangle-validation-test.md"
    display_workflow_cost_estimate() {
        printf '%s\n' '# Tangle' '### Quality Gate: FAILED' 'Replacement report after approval' > "$report"
    }
    deliver_with_tangle_gate '### Quality Gate: PASSED' &&
        [[ "$INK_DELIVERY_COMPLETE" == false ]] &&
        [[ "$(retrospective_calls)" == 1 ]] &&
        grep -Fxq '## Status: PARTIAL - Review Required' "$INK_DELIVERY_FILE" &&
        grep -Fxq -- '- Pre-delivery checks: NEEDS REVIEW' "$INK_DELIVERY_FILE" &&
        grep -Fxq 'Replacement report after approval' "$INK_DELIVERY_FILE" &&
        grep -Fxq -- "- File: $report" "$INK_DELIVERY_FILE"
); then
    test_pass
else
    test_fail "ink certified an earlier gate or lost the approved report context"
fi

test_case "ink stops before dispatch if the Develop report disappears during approval"
if (
    display_workflow_cost_estimate() {
        rm -- "$RESULTS_DIR/tangle-validation-test.md" &&
            printf '%s\n' 'Earlier phase report' > "$RESULTS_DIR/probe-synthesis-earlier.md"
    }
    run_agent_sync() { touch "$TEST_ROOT/dispatched"; }
    ! deliver_with_tangle_gate '### Quality Gate: PASSED' &&
        [[ ! -e "$TEST_ROOT/dispatched" && -z "$INK_DELIVERY_FILE" ]]
); then
    test_pass
else
    test_fail "ink dispatched after its Develop report disappeared"
fi

test_case "ink uses the captured Develop bytes even if the original changes after gate evaluation"
if (
    report="$RESULTS_DIR/tangle-validation-test.md"
    eval "$(declare -f tangle_report_gate | sed '1s/^tangle_report_gate/read_original_gate/')"
    tangle_report_gate() {
        read_original_gate "$1" || return 1
        printf '%s\n' '# Tangle' 'Unexpected replacement' > "$report"
    }
    deliver_with_tangle_gate '### Quality Gate: FAILED' &&
        grep -Fxq '## Status: PARTIAL - Review Required' "$INK_DELIVERY_FILE" &&
        grep -Fxq 'Implementation notes for the requested feature.' "$INK_DELIVERY_FILE" &&
        ! grep -Fq 'Unexpected replacement' "$INK_DELIVERY_FILE"
); then
    test_pass
else
    test_fail "ink mixed the captured gate with replacement report content"
fi

test_case "ink stops before dispatch when the Develop excerpt cannot be read"
if (
    ink_delivery_sanitize_context() {
        printf '%s\n' 'Incomplete excerpt'
        return 1
    }
    run_agent_sync() { touch "$TEST_ROOT/dispatched"; }
    ! deliver_with_tangle_gate '### Quality Gate: PASSED' &&
        [[ ! -e "$TEST_ROOT/dispatched" && -z "$INK_DELIVERY_FILE" ]]
); then
    test_pass
else
    test_fail "ink dispatched with an incomplete Develop excerpt"
fi

test_case "ink can render bounded context with only the Develop snapshot on temporary storage"
if (
    mktemp() {
        case "$1" in
            */octo-ink-context.*) return 1 ;;
            *) command mktemp "$@" ;;
        esac
    }
    deliver_with_tangle_gate '### Quality Gate: PASSED' &&
        [[ "$INK_DELIVERY_COMPLETE" == true ]] &&
        grep -Fxq 'Implementation notes for the requested feature.' "$INK_DELIVERY_FILE"
); then
    test_pass
else
    test_fail "ink requires a second temporary file for bounded delivery context"
fi

# Develop also finishes successfully with a warning or a reviewed challenge.
for gate_status in PASSED WARNING CHALLENGED; do
    test_case "ink completes delivery for the recognized Develop gate $gate_status"
    if deliver_with_tangle_gate "### Quality Gate: $gate_status" &&
       [[ "$INK_DELIVERY_COMPLETE" == true ]] &&
       [[ "$(retrospective_calls)" == 0 ]] &&
       grep -Fxq '## Status: COMPLETE' "$INK_DELIVERY_FILE"; then
        test_pass
    else
        test_fail "ink did not complete delivery for Develop gate $gate_status"
    fi
done

test_case "tangle results with a failed quality gate run the failure retrospective once"
if deliver_with_tangle_gate "### Quality Gate: FAILED"; then
    calls="$(retrospective_calls)"
    if [[ "$calls" == "1" ]] && \
       [[ "$(cat "$RETROSPECTIVE_LOG")" == "Quality gate FAILED in tangle phase" ]]; then
        test_pass
    else
        test_fail "expected one failure retrospective, got $calls call(s)"
    fi
else
    test_fail "ink_deliver returned non-zero for tangle results with a failed quality gate"
fi
    ;;

grasp-empty-synthesis)
# Regression check: a zero-exit AGY call with no output is not a valid consensus.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

RESULTS_DIR="$TEST_TMP_DIR/results"
LOGS_DIR="$TEST_TMP_DIR/logs"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR"

# shellcheck disable=SC2034
CYAN=""
# shellcheck disable=SC2034
GREEN=""
# shellcheck disable=SC2034
MAGENTA=""
# shellcheck disable=SC2034
NC=""
# shellcheck disable=SC2034
DRY_RUN=false

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
octo_provider_allowed() { return 0; }
agy() { :; }
run_agent_sync() {
    local provider="$1"
    local role="${4:-}"
    local phase="${5:-}"
    if [[ "$provider" == "agy" && "$phase" == "grasp" ]]; then
        return 0
    fi
    if [[ "$provider" == "claude-sonnet" && "$role" == "synthesizer" && "${EMPTY_CLAUDE_SYNTHESIS:-false}" == "true" ]]; then
        return 0
    fi
    printf '%s\n' "Test perspective"
}

test_case "grasp falls back to Claude when agy succeeds with empty consensus"
if grasp_define "Define the requested feature" >/dev/null 2>&1; then
    consensus_file="$(ls -t "$RESULTS_DIR"/grasp-consensus-*.md 2>/dev/null | head -1)"
    consensus_content="$(cat "$consensus_file")"
    if [[ "$consensus_content" == *"synthesizer: claude-sonnet"* ]] && \
       [[ "$consensus_content" != *"Auto-consensus failed"* ]]; then
        test_pass
    else
        test_fail "empty successful agy synthesis did not fall back to Claude"
    fi
else
    test_fail "grasp_define returned non-zero for empty successful agy synthesis"
fi

test_case "grasp preserves perspectives when every synthesizer returns empty"
rm -f "$RESULTS_DIR"/grasp-consensus-*.md
if EMPTY_CLAUDE_SYNTHESIS=true grasp_define "Define the requested feature" >/dev/null 2>&1; then
    consensus_file="$(ls -t "$RESULTS_DIR"/grasp-consensus-*.md 2>/dev/null | head -1)"
    consensus_content="$(cat "$consensus_file")"
    if [[ "$consensus_content" == *"Auto-consensus failed - manual review required"* ]] && \
       [[ "$consensus_content" == *"Test perspective"* ]]; then
        test_pass
    else
        test_fail "empty synthesis from every provider produced an empty consensus"
    fi
else
    test_fail "grasp_define returned non-zero when every synthesizer returned empty"
fi
    ;;

    *) exit 2 ;;
esac

section_worker_finish
