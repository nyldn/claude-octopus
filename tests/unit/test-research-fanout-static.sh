#!/usr/bin/env bash
# Static coverage for research fanout and synthesis safeguards.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Research fanout safeguards"

test_case "Discover agrees on the single-result fallback across shipped hosts"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_FALLBACK'
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

root = Path(sys.argv[1])
plugin = Path(sys.argv[2]) / 'summary fixture'
orchestrator = plugin / 'scripts/orchestrate.sh'
orchestrator.parent.mkdir(parents=True)
orchestrator.write_text('''#!/usr/bin/env bash
if [[ "$1" == agent-summary ]]; then
  [[ "${OCTOPUS_RUN_ID:-}" == "$RUN_ID" ]] || exit 99
  [[ "$OCTOPUS_REQUIRE_ALL" == false && "$2" == --require-readable ]] || exit 98
  printf '%s' "${OCTOPUS_RUN_ID}"
  exit "${SUMMARY_STATUS:-0}"
elif [[ "$1" == research-verify ]]; then
  [[ "${OCTOPUS_RUN_ID:-}" == original-session ]] || exit 99
  [[ "$2" == "$RUN_ID" && "$3" == "$SYNTHESIS_DRAFT" ]] || exit 97
  cp "$SYNTHESIS_DRAFT" "$SYNTHESIS_FILE" || exit 97
  printf '%s\n' "$SYNTHESIS_FILE"
else
  [[ "${OCTOPUS_RUN_ID:-}" == "$RUN_ID" ]] || exit 99
  [[ "$1" == --research-run && "$2" == "$RUN_ID" && "$3" == probe-single ]] || exit 2
  if [[ -n "${PROBE_CALL_LOG:-}" ]]; then
    printf '%s\\n' "$TASK_ID" >> "$PROBE_CALL_LOG" || exit 96
  fi
  exit "$PROBE_STATUS"
fi
''')
orchestrator.chmod(0o755)
receipt_writer = plugin / 'scripts/helpers/private-atomic-write.py'
receipt_writer.parent.mkdir()
shutil.copyfile(root / 'scripts/helpers/private-atomic-write.py', receipt_writer)
state_manager = plugin / 'scripts/state-manager.sh'
state_manager.write_text('#!/bin/sh\nprintf "%s\\n" "$0.fixture"\n')
state_manager.chmod(0o755)
handoff = plugin / 'scripts/helpers/discovery-handoff.py'
handoff.write_text('import sys\nassert sys.argv[1] == "begin"\n')
seats = Path(sys.argv[2]) / 'discover seat fixtures'
seats.mkdir()
shells = ['bash']
if zsh := shutil.which('zsh'):
    shells.append(zsh)

for tree in ('skills', '.claude/skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    discover = root / tree / 'flow-discover'
    entry = (discover / 'SKILL.md').read_text(encoding='utf-8')
    resource = root / 'skills/flow-discover' if tree == '.claude/skills' else discover
    dispatch = (resource / 'references/dispatch.md').read_text(encoding='utf-8')
    entry_text = ' '.join(entry.split())
    assert 'One usable result supports reduced-coverage synthesis' in entry_text, tree
    assert "Timeouts from this run's probes and execution-contract timeouts are coverage gaps even with partial output." in entry_text, tree
    assert 'stop if any planned seat lacks a recorded successful exit' in entry, tree
    assert 'Two usable results are recommended' in dispatch, tree
    fallback = re.findall(r'^- \d[^\n]*usable results?: [^\n]*(?:\n[ \t]+[^\n]+)*',
                          dispatch, re.MULTILINE)
    assert [' '.join(bullet.split()) for bullet in fallback] == [
        '- 0 usable results: Stop before synthesis and show the relevant logs.',
        '- 1 usable result: Warn the user and proceed with reduced coverage. Identify the '
        'sole contribution and report the missing perspectives.',
        '- 2 or more usable results: Proceed and report any missing perspectives.',
    ], tree
    assert "Timeouts from this run's `probe-single` calls and execution-contract timeouts are coverage gaps even with partial output." in ' '.join(dispatch.split()), tree
    assert 'minimum 2 results required' not in dispatch.lower(), tree
    assert 'needs at least two usable' not in entry, tree
    child = dispatch.split('```bash\n', 1)[1].split('```', 1)[0]
    bootstrap = entry.split('For a **new discovery only**', 1)[1]
    bootstrap = bootstrap.split('```bash\n', 1)[1].split('```', 1)[0]
    check = dispatch.split('Run the current invocation check before synthesis:', 1)[1]
    check = check.split('```bash\n', 1)[1].split('```', 1)[0]
    summary = dispatch.split('For diagnostics scoped to this invocation, run:', 1)[1]
    summary = summary.split('```bash\n', 1)[1].split('```', 1)[0]
    verification = (resource / 'references/synthesize.md').read_text(encoding='utf-8')
    verification = verification.split('Before presenting the synthesis', 1)[1]
    verification = verification.split('```bash\n', 1)[1].split('```', 1)[0]
    env = dict(os.environ, OCTO_RESEARCH_ROOT=str(plugin), OCTO_ROOT=str(plugin), RUN_ID='fixture',
               AGENT_TYPE='codex', TASK_ID='first', DISCOVER_INPUT_DIR=str(seats),
               PERSPECTIVE_FILE='/unused-perspective', ORIGINAL_PROMPT_FILE='/unused-prompt')
    env.pop('OCTOPUS_RUN_ID', None)
    env.pop('OCTOPUS_REQUIRE_ALL', None)
    env.pop('DISCOVER_REQUIRE_ALL', None)
    env.pop('DISCOVER_STATUS_DIR', None)
    run = subprocess.run(['bash', '-uc', summary], env=dict(env, OCTOPUS_REQUIRE_ALL='true'),
                         capture_output=True, text=True)
    assert (run.returncode, run.stdout) == (0, env['RUN_ID']), (tree, run)
    run = subprocess.run(['bash', '-uc', summary + '\nprintf continued'],
                         env=dict(env, SUMMARY_STATUS='1'), capture_output=True, text=True)
    assert (run.returncode, run.stdout) == (1, env['RUN_ID']), (tree, run)
    assert 'See the relevant logs' in run.stderr, (tree, run)
    assert 'Perform this cleanup even when either check exits nonzero.' in dispatch, tree
    assert 'Keep the strict seat receipt directory through synthesis and handoff publication.' in ' '.join(dispatch.split()), tree
    completion = (resource / 'references/complete.md').read_text(encoding='utf-8')
    assert 'Remove the strict seat receipt directory after the handoff is published' in ' '.join(completion.split()), tree
    draft, published = (seats / name for name in ('draft.md', 'published.md'))
    draft.write_text('Current synthesis\n')
    run = subprocess.run(['bash', '-uc', verification],
                         env=dict(env, SYNTHESIS_DRAFT=str(draft), SYNTHESIS_FILE=str(published),
                                  OCTOPUS_RESEARCH_EVIDENCE='true', OCTOPUS_RUN_ID='original-session'),
                         capture_output=True, text=True)
    assert run.returncode == 0, (tree, run)
    assert published.read_bytes() == draft.read_bytes(), tree
    for strict in ('true', 'false'):
        for directory in (None, seats / 'missing-input-directory'):
            check_env = dict(env, DISCOVER_REQUIRE_ALL=strict)
            if directory is None:
                check_env.pop('DISCOVER_INPUT_DIR')
            else:
                check_env['DISCOVER_INPUT_DIR'] = str(directory)
            run = subprocess.run(['bash', '-uc', 'DISCOVER_TASK_IDS=(first)\n' + check],
                                 env=check_env, capture_output=True, text=True)
            if strict == 'true':
                assert run.returncode == 78 and 'Restore the private Discover seat receipt directory' in run.stderr, (tree, run)
            else:
                # The prompt files were cleaned up after a rejected ledger. Recheck
                # the original invocation without running a provider or restoring them.
                for ledger_status in ('78', '0'):
                    retried = subprocess.run(
                        ['bash', '-uc', check + summary + '\nprintf continued'],
                        env=dict(check_env, SUMMARY_STATUS=ledger_status), capture_output=True, text=True)
                    expected = env['RUN_ID'] + ('continued' if ledger_status == '0' else '')
                    assert (retried.returncode, retried.stdout) == (int(ledger_status), expected), (tree, retried)
    before_prompts = dispatch.split('Create a private temporary directory', 1)[0]
    assert 'Before creating any prompt files, run the seat receipt setup below' in before_prompts, tree
    setup = dispatch.split('Set up strict seat receipts before dispatch:', 1)[1]
    setup = setup.split('```bash\n', 1)[1].split('```', 1)[0]
    for shell in shells:
        setup_env = dict(env, TMPDIR=sys.argv[2], DISCOVER_REQUIRE_ALL='true')
        optional = subprocess.run(
            [shell, '-uc', 'unset DISCOVER_TASK_IDS\nmktemp() { return 93; }\n' + setup + 'printf continued'],
            env=dict(setup_env, DISCOVER_REQUIRE_ALL='false'), capture_output=True, text=True)
        assert (optional.returncode, optional.stdout) == (0, 'continued'), (tree, shell, optional)
        unknown = subprocess.run(
            [shell, '-uc', 'unset DISCOVER_REQUIRE_ALL\n' + setup],
            env=setup_env, capture_output=True, text=True)
        assert (unknown.returncode, unknown.stdout) == (78, ''), (tree, shell, unknown)
        assert 'Restore the Discover policy' in unknown.stderr, (tree, shell, unknown)
        for missing_roster in ('unset DISCOVER_TASK_IDS', 'DISCOVER_TASK_IDS=()',
                               'DISCOVER_TASK_IDS=("" second)'):
            rejected = subprocess.run([shell, '-uc', missing_roster + '\n' + setup],
                                      env=setup_env, capture_output=True, text=True)
            assert (rejected.returncode, rejected.stdout) == (78, ''), (tree, shell, rejected)
            assert 'record the planned Discover seat roster' in rejected.stderr, (tree, shell, rejected)
        existing_receipts = set(Path(setup_env['TMPDIR']).glob('octo-discover-status.*'))
        invalid_roster = subprocess.run(
            [shell, '-uc', 'DISCOVER_TASK_IDS=(first "invalid task")\n' + setup],
            env=setup_env, capture_output=True, text=True)
        assert invalid_roster.returncode == 78, (tree, shell, invalid_roster)
        assert 'invalid task ID' in invalid_roster.stderr, (tree, shell, invalid_roster)
        assert set(Path(setup_env['TMPDIR']).glob('octo-discover-status.*')) == existing_receipts
        missing_run = subprocess.run(
            [shell, '-uc', 'unset RUN_ID\nDISCOVER_TASK_IDS=(first second)\n' + setup],
            env=setup_env, capture_output=True, text=True)
        assert (missing_run.returncode, missing_run.stdout) == (78, ''), (tree, shell, missing_run)
        partial_roster = r'''
DISCOVER_TASK_IDS=(first second)
printf() {
    if [[ "$1" == '%s\n' && "${2:-}" == fixture ]]; then
        builtin printf 'partial roster'
        return 1
    fi
    builtin printf "$@"
}
'''
        rejected = subprocess.run([shell, '-uc', partial_roster + setup],
                                  env=setup_env, capture_output=True, text=True)
        assert (rejected.returncode, rejected.stdout) == (78, ''), (tree, shell, rejected)
        assert 'Cannot save the planned Discover seat roster' in rejected.stderr, (tree, shell, rejected)
        assert set(Path(setup_env['TMPDIR']).glob('octo-discover-status.*')) == existing_receipts, (tree, shell)
        setup_run = subprocess.run([shell, '-uc', 'DISCOVER_TASK_IDS=(first second)\n' + setup],
                                   env=setup_env, capture_output=True, text=True, check=True)
        receipt_path = Path(shlex.split(setup_run.stdout)[0].split('=', 1)[1])
        roster_path = receipt_path / 'roster'
        assert roster_path.read_text() == 'fixture\n2\nfirst\nsecond\n', (tree, shell, setup_run)
    first, second = (receipt_path / name for name in ('first.status', 'second.status'))
    env['DISCOVER_STATUS_DIR'] = str(receipt_path)
    called = seats / 'probe-calls'
    for policy in (None, '', 'unknown', 'false'):
        called.unlink(missing_ok=True)
        dispatch_env = dict(env, PROBE_STATUS='47', PROBE_CALL_LOG=str(called))
        if policy is not None:
            dispatch_env['DISCOVER_REQUIRE_ALL'] = policy
        run = subprocess.run(['bash', '-uc', child], env=dispatch_env,
                             capture_output=True, text=True)
        assert run.returncode == (47 if policy == 'false' else 78), (tree, policy, run)
        if policy == 'false':
            assert called.read_text() == 'first\n', (tree, run)
        else:
            assert 'Restore the Discover policy' in run.stderr, (tree, policy, run)
            assert not called.exists(), (tree, policy, run)
        assert not first.exists(), (tree, policy)
    called.unlink()
    for identity in ('', 'invalid task'):
        run = subprocess.run(
            ['bash', '-uc', child],
            env=dict(env, PROBE_STATUS='47', PROBE_CALL_LOG=str(called),
                     DISCOVER_REQUIRE_ALL='true', TASK_ID=identity),
            capture_output=True, text=True)
        assert run.returncode == 78 and not called.exists(), (tree, identity, run)
    first.mkdir()
    run = subprocess.run(['bash', '-uc', child],
                         env=dict(env, PROBE_STATUS='0', DISCOVER_REQUIRE_ALL='true'),
                         capture_output=True, text=True)
    assert run.returncode == 1 and first.is_dir(), (tree, run)
    first.rmdir()
    for status in (0, 1, 124):
        run = subprocess.run(['bash', '-c', child],
                             env=dict(env, PROBE_STATUS=str(status), DISCOVER_REQUIRE_ALL='true'),
                             capture_output=True, text=True)
        assert run.returncode == status, (tree, status, run)
        assert first.read_text() == f'{status}\n', (tree, status)
    for strict, outcomes, roster, expected in (
        ('true', ('0', '0'), 'first second', 0),
        ('true', ('0', '1'), 'first second', 78),
        ('true', ('0', '124'), 'first second', 78),
        ('true', ('0', None), 'first second', 78),
        ('true', ('0', '0'), '', 78),
        ('true', ('0', '0'), 'first', 78),
        ('true', ('0', '0'), 'first first', 78),
        ('false', ('0', None), 'first second', 0),
        (None, ('0', '0'), 'first second', 78),
    ):
        for path, status in zip((first, second), outcomes):
            path.unlink(missing_ok=True)
            if status is not None:
                path.write_text(status + '\n')
        (receipt_path / 'earlier.status').write_text('1\n')
        literals = ''
        run_id = env['RUN_ID']
        if strict is not None:
            run = subprocess.run(['bash', '-uc', bootstrap], env=dict(env, OCTOPUS_REQUIRE_ALL=strict),
                                 capture_output=True, text=True, check=True)
            literals = run.stdout
            assert f'DISCOVER_REQUIRE_ALL={strict}\n' in literals, (tree, literals)
            run_id = re.search(r'^RUN_ID=(.+)$', literals, re.M)[1]
        roster_path.write_text(f'{run_id}\n2\n' + ''.join(task + '\n' for task in roster.split()))
        recipe = literals + check + 'printf continued'
        run = subprocess.run(['bash', '-uc', recipe], env=env, capture_output=True, text=True)
        assert run.returncode == expected, (tree, strict, outcomes, roster, run)
        assert run.stdout == ('continued' if expected == 0 else ''), (tree, run)
    # A rejected ledger must not destroy the successful strict exits needed for retry.
    first.write_text('0\n')
    second.write_text('0\n')
    roster_path.write_text('fixture\n2\nfirst\nsecond\n')
    strict_env = dict(env, DISCOVER_REQUIRE_ALL='true')
    recipe = check + summary + '\nprintf continued'
    refused = subprocess.run(['bash', '-uc', recipe], env=dict(strict_env, SUMMARY_STATUS='78'),
                             capture_output=True, text=True)
    assert (refused.returncode, refused.stdout) == (78, env['RUN_ID']), (tree, refused)
    strict_env.pop('DISCOVER_INPUT_DIR')
    retried = subprocess.run(['bash', '-uc', recipe], env=strict_env, capture_output=True, text=True)
    assert (retried.returncode, retried.stdout) == (0, env['RUN_ID'] + 'continued'), (tree, retried)
    # Also resume after a successful check followed by an interrupted synthesis.
    resumed = subprocess.run(['bash', '-uc', recipe], env=strict_env, capture_output=True, text=True)
    assert (resumed.returncode, resumed.stdout) == (0, env['RUN_ID'] + 'continued'), (tree, resumed)
    unrelated = subprocess.run(['bash', '-uc', recipe], env=dict(strict_env, RUN_ID='different-run'),
                               capture_output=True, text=True)
    assert unrelated.returncode == 78 and 'a different invocation' in unrelated.stderr, (tree, unrelated)
    for roster, status, diagnostic in (
        (b'fixture\n1\nfirst\nsecond', b'0\n', 'unterminated task ID'),
        (b'fixture\n1\nfirst\n', b'0\n1\n', 'could not verify a successful exit'),
        (b'fixture\n1\nfirst\n', b'0\n\n', 'could not verify a successful exit'),
        (b'fixture\n1\nfirst\n', b'0\n\x00', 'could not verify a successful exit'),
        (b'fixture\n1\nfirst\n', b'0', 'could not verify a successful exit'),
    ):
        roster_path.write_bytes(roster)
        first.write_bytes(status)
        malformed = subprocess.run(['bash', '-uc', recipe], env=strict_env,
                                   capture_output=True, text=True)
        assert (malformed.returncode, malformed.stdout) == (78, ''), (tree, roster, status, malformed)
        assert diagnostic in malformed.stderr, (tree, roster, status, malformed)
PY_FALLBACK
then
    test_pass
else
    test_fail "Discover gave conflicting instructions for one usable provider result"
fi

test_case "research command supports breadth routing"
research_cmd="$(<"$PROJECT_ROOT/commands/research.md")"
if [[ "$research_cmd" == *"--breadth=light|standard|exhaustive"* && "$research_cmd" == *"[breadth=exhaustive]"* ]]; then
    test_pass
else
    test_fail "expected breadth parsing in research command"
fi

test_case "research command routes to dedicated research skill"
if [[ "$research_cmd" == *'.claude/skills/skill-deep-research/SKILL.md'* \
   && "$research_cmd" != *'Read `${HOME}/.claude-octopus/plugin/.claude/skills/flow-discover/'* ]]; then
    test_pass
else
    test_fail "expected /octo:research to load its dedicated source, not discover"
fi

test_case "research skill forwards the routed intensity as an orchestrate.sh flag"
research_skill="$(<"$(resolve_claude_skill_path "skill-deep-research")")"
if [[ "$research_skill" == *'[intensity=quick|standard|deep]` token from the skill args'* \
   && "$research_skill" == *'`light → quick`, `exhaustive → deep`; `quick`, `standard` and `deep` pass through unchanged'* \
   && "$research_skill" != *'--depth "${depth_choice}"'* \
   && "$research_skill" != *'--focus "${focus_choice}"'* \
   && "$research_skill" != *'--format "${format_choice}"'* ]] &&
   python3 - "$(resolve_claude_skill_path "skill-deep-research")" <<'PY'
from pathlib import Path
import shlex
import sys

for line in Path(sys.argv[1]).read_text().splitlines():
    if ' --intensity=' not in line:
        continue
    words = shlex.split(line.rstrip(' \\'))
    if words and words[0].startswith('OCTOPUS_WORKFLOW_INVOCATION_ID='):
        words = words[1:]
    if (words and words[0].endswith('/scripts/orchestrate.sh')
            and words[1:3] == ['--intensity=${research_intensity:?}', 'probe']):
        break
else:
    raise AssertionError('intensity must precede probe in the shell arguments')
PY
then
    test_pass
else
    test_fail "expected the research skill to pass --intensity= before probe and no unparsed flags"
fi

test_case "research availability displays one Antigravity row on every host"
if python3 - "$(resolve_claude_skill_path "skill-deep-research")" \
    "$PROJECT_ROOT/skills/octopus-research/SKILL.md" \
    "$PROJECT_ROOT/codex-skills/octopus-research/SKILL.md" <<'PY'
from pathlib import Path
import sys

failures = []
for name in sys.argv[1:]:
    banner = Path(name).read_text(encoding='utf-8').split('Provider Availability:\n', 1)[1]
    rows = [line for line in banner.split('\n\n', 1)[0].splitlines()
            if 'Antigravity CLI:' in line]
    if rows != ['🧭 Antigravity CLI: ${agy_status}']:
        failures.append(f'{name}: {rows!r}')
if failures:
    raise SystemExit('\n'.join(failures))
PY
then
    test_pass
else
    test_fail "expected a single Antigravity status row with the provider's compass marker"
fi

test_case "research distinguishes provider readiness on both hosts"
if python3 - "$(resolve_claude_skill_path "skill-deep-research")" \
    "$PROJECT_ROOT/skills/octopus-research/SKILL.md" \
    "$PROJECT_ROOT/codex-skills/octopus-research/SKILL.md" "$TEST_TMP_DIR" <<'PYTEST'
import os
from pathlib import Path
import subprocess
import sys

plugin = Path(sys.argv[-1]) / 'research readiness plugin'
helper = plugin / 'scripts/helpers/check-providers.sh'
helper.parent.mkdir(parents=True)
helper.write_text('printf "%s\\n" "$FIXTURE_READINESS"; exit "$FIXTURE_STATUS"\n',
                  encoding='utf-8')
for skill in map(Path, sys.argv[1:-1]):
    step = skill.read_text(encoding='utf-8').split('### STEP 2:', 1)[1]
    recipe = step.split('```bash\n', 1)[1].split('```', 1)[0]
    recipe += '\nprintf "%s|%s" "$codex_status" "$agy_status"'
    env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin))
    for rows, status, expected in (
        ('codex:degraded\nagy:available', '0', 'Not ready|Available'),
        ('agy:degraded\ncodex:missing', '0', 'Unavailable|Not ready'),
        ('codex:available-extra', '0', 'Unknown|Unknown'),
        ('codex:available\nagy:missing', '0', 'Available|Unavailable'),
        ('codex:available', '2', ''),
    ):
        result = subprocess.run(
            ['bash', '-c', recipe],
            env=dict(env, FIXTURE_READINESS=rows, FIXTURE_STATUS=status),
            text=True, capture_output=True, timeout=10,
        )
        actual = (result.returncode, result.stdout, result.stderr)
        wanted = (0, expected, '') if status == '0' else (1, '', 'Provider readiness check failed.\n')
        assert actual == wanted, (skill, rows, actual, wanted)
PYTEST
then
    test_pass
else
    test_fail "expected accurate readiness labels and no success after a failed check"
fi

test_case "research tasks report the effective intensity on Claude and Codex"
if node - "$(resolve_claude_skill_path "skill-deep-research")" \
    "$PROJECT_ROOT/skills/octopus-research/SKILL.md" \
    "$PROJECT_ROOT/codex-skills/octopus-research/SKILL.md" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

for (const skill of process.argv.slice(2)) {
    const markdown = fs.readFileSync(skill, 'utf8');
    const taskSection = markdown.split('## Task Management Integration')[1];
    const recipe = taskSection.match(/```javascript\n([\s\S]*?)\n```/)[1];
    for (const intensity of ['quick', 'standard', 'deep']) {
        const tasks = [];
        vm.runInNewContext(recipe, {
            research_intensity: intensity,
            TaskCreate: task => tasks.push(task),
            TaskUpdate: () => {},
        });
        assert.equal(tasks.length, 1, skill);
        assert.equal(tasks[0].description, `Run orchestrate.sh probe at ${intensity} intensity`, skill);
        if (intensity !== 'deep') {
            const task = tasks[0];
            assert.doesNotMatch(`${task.subject} ${task.description} ${task.activeForm}`, /\bdeep\b/, skill);
        }
    }
}
JS
then
    test_pass
else
    test_fail "expected task progress to reflect quick, standard and deep dispatch"
fi

test_case "discover skill requires dynamic multi-provider fleet"
discover_skill="$(read_claude_skill_contract flow-discover)"
if [[ "$discover_skill" == *"build-fleet.sh"* && "$discover_skill" == *"codex, agy, copilot, qwen, opencode"* ]]; then
    test_pass
else
    test_fail "expected dynamic provider fleet instructions"
fi

test_case "discover skill surfaces agent summary before synthesis"
if [[ "$discover_skill" == *"orchestrate.sh\" agent-summary"* && "$discover_skill" == *"Failed provider output"* ]]; then
    test_pass
else
    test_fail "expected agent-summary gate before synthesis"
fi

test_case "Discover passes both prompt files to probe-single on Claude and Codex"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys

project, fixture = map(Path, sys.argv[1:])
root = fixture / "plugin's test path"
script = root / "scripts/orchestrate.sh"
script.parent.mkdir(parents=True)
script.write_text('''
[[ "$1" == --research-run && "$2" == "$RUN_ID" && "$3" == probe-single ]] || exit 99
shift 3
source "$WORKFLOWS"
probe_single_agent() {
    python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "$@"
}
probe_single_cli "$@"
''')
receipt_writer = root / 'scripts/helpers/private-atomic-write.py'
receipt_writer.parent.mkdir()
receipt_writer.write_bytes((project / 'scripts/helpers/private-atomic-write.py').read_bytes())
perspective_file = fixture / "seat's perspective.txt"
original_file = fixture / "original question.txt"
receipt_dir = fixture / 'private receipts'
receipt_dir.mkdir(mode=0o700)
status_path = receipt_dir / 'fixture-task.status'
env = dict(os.environ, OCTO_RESEARCH_ROOT=str(root), RUN_ID='fixture-run',
           AGENT_TYPE='codex', TASK_ID='fixture-task', PERSPECTIVE_FILE=str(perspective_file),
           DISCOVER_REQUIRE_ALL='true', DISCOVER_STATUS_DIR=str(receipt_dir), ORIGINAL_PROMPT_FILE=str(original_file),
           WORKFLOWS=str(project / 'scripts/lib/workflows.sh'))

for tree in ('skills', 'codex-skills'):
    reference = (project / tree / 'flow-discover/references/dispatch.md').read_text()
    recipe = next(block for block in re.findall(r'```bash\n(.*?)\n```', reference, re.S)
                  if 'probe-single' in block)
    for perspective, original in [("Compare the team's options.\nInclude café examples.",
                                   "What's the state of React server components?\nDetails, please.\n"),
                                  ('--output-dir', '--dry-run')]:
        perspective_file.write_text(perspective, encoding='utf-8')
        original_file.write_text(original, encoding='utf-8')
        result = subprocess.run(['bash', '-c', recipe], env=env, check=True,
                                capture_output=True, text=True, timeout=10)
        assert json.loads(result.stdout) == ['codex', perspective, 'fixture-task', original, 'file'], tree
        assert status_path.read_text() == '0\n', tree

    original_file.unlink()
    missing = subprocess.run(['bash', '-c', recipe], env=env, capture_output=True, text=True, timeout=10)
    assert missing.returncode == 1 and not missing.stdout, tree
    assert '--original-prompt-file requires a readable regular file' in missing.stderr, tree
    assert status_path.read_text() == '1\n', tree

original_file.write_text('Question from file.', encoding='utf-8')
duplicate = subprocess.run(['bash', str(script), '--research-run', env['RUN_ID'], 'probe-single',
                            'codex', 'perspective', 'fixture-task', 'positional question',
                            '--original-prompt-file', str(original_file)],
                           env=env, capture_output=True, text=True, timeout=10)
assert duplicate.returncode == 1 and not duplicate.stdout
assert 'specify the original prompt as text or a file' in duplicate.stderr
PY
then
    test_pass
else
    test_fail "Discover changed the prompt text or dispatched without an unambiguous input"
fi

test_case "probe progress display receives actual provider roster"
workflows_lib="$(<"$PROJECT_ROOT/scripts/lib/workflows.sh")"
session_lib="$(<"$PROJECT_ROOT/scripts/lib/session.sh")"
if [[ "$workflows_lib" == *"OCTO_PROGRESS_AGENT_TYPES"* && \
      "$session_lib" == *"OCTO_PROGRESS_AGENT_TYPES"* && \
      "$session_lib" == *"perplexity*)"* ]]; then
    test_pass
else
    test_fail "expected rich progress to use dynamic probe provider metadata"
fi

test_summary
