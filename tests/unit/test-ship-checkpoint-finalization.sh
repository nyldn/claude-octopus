#!/usr/bin/env bash
set -euo pipefail

# Split from test-ship-checkpoint-provenance.sh so CI can run the two slowest Ship
# cases on different shards.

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

# Ship checkpoint finalization
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Execute the actual finalization recipe against saved, changed and retried archives.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Shipping checkpoint finalization"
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
tested = {}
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
    # The cases below use only these three recipes, so an identical copy would repeat them.
    first = tested.setdefault((archive_recipe, recipe, metrics_recipe), tree)
    if first != tree:
        print(f'{tree}: recipes identical to {first}, covered by its cases')
        continue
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
record_group ship-checkpoint-finalization "$group_status"

(( group_failures == 0 ))
