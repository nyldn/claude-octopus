#!/usr/bin/env bash
# Execute the delivered skill recipes with failing persistence helpers.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Deliver state failure boundaries"
test_case "failed state operations stop completion and shipping guidance"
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
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    entry = root / tree / 'flow-deliver/SKILL.md'
    if not entry.exists():
        if tree == 'codex-skills':
            continue
        raise AssertionError(f'Missing maintained skill entry: {entry}')
    text = entry.read_text()
    for section, operations in (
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
                        helper_text = ('#!/bin/sh\n'
                                       'if [ "$1" = project_root ]; then pwd -P; exit; fi\n'
                                       'printf "%s\\n" "$1" >> "$STATE_CALLS"\n'
                                       '[ "$1" != "$FAIL_OPERATION" ] || exit 23\n'
                                       'printf "%s\\n" "$1" >> "$SAVED_STATE"\n')
                        for name in ('state-manager.sh', 'octo-state.sh'):
                            helper = plugin / 'scripts' / name
                            helper.write_text(helper_text)
                            helper.chmod(0o755)
                        validation = temporary / 'validation.md'
                        validation.write_text('## Summary\nPass\nreview accepted\n')
                        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                                   VALIDATION_PLUGIN_ROOT=str(plugin),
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
                        completion = any(marker in result.stdout for marker in
                                         ('completion reached', 'Session Complete', 'WORKFLOW COMPLETE', 'Project ready!'))
                        valid = ((result.returncode == 0) == (failing == 'none') and
                                 observed == expected and persisted == expected_saved and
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
    for phase, nested in (('3', False), ('4', False), ('5', False), ('malformed', False),
                          ('4', True), ('5', True)):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as directory:
            project = Path(directory)
            cwd = project
            if nested:
                subprocess.run(['git', 'init', '-q'], cwd=project, env=env, check=True, timeout=10)
                cwd = project / 'nested path'
                cwd.mkdir()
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
            result = subprocess.run(['bash', '-euc', recipe], cwd=cwd, env=env, text=True,
                                    capture_output=True, timeout=10)
            if phase == '4':
                status = subprocess.check_output([helper, 'get_phase_status', '4'], cwd=project,
                                                 env=env, text=True, timeout=10).strip()
                valid = result.returncode == 0 and status == 'complete' and 'Project ready!' in result.stdout
            else:
                valid = (result.returncode != 0 and state.read_bytes() == before
                         and 'Project ready!' not in result.stdout and 'phase' in result.stderr.lower())
            if not valid:
                failures.append(f'{tree}: phase {phase}, nested={nested}: exit={result.returncode}, {result.stderr.strip()}')
            checked += 1
print(f'{checked - len(failures)}/{checked} Deliver shipping phase controls passed')
if failures:
    raise SystemExit('\n'.join(failures))
PY_SHIP
then test_pass; else test_fail "Deliver shipping completed the wrong phase"; fi
test_summary
