#!/usr/bin/env bash
# Run aggregation in a fresh shell, independent of the launch shell's locals.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel result summary"
test_case "aggregation reads package IDs from the saved work breakdown"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0
run_id = "a" * 32
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-parallel/SKILL.md').read_text()
    section = text.split('### STEP 7: Aggregate & Present', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for mode in ('fresh', 'stale', 'missing-exit', 'invalid-json', 'wrong-type', 'missing-wbs',
                 'missing-done', 'missing-all-done', 'all-success', 'sparse', 'legacy', 'unselected',
                 'current-attempt', 'retry-read-only', 'retry-run-read-only'):
        if mode in ('retry-read-only', 'retry-run-read-only') and os.geteuid() == 0:
            continue  # The control needs ordinary directory permissions.
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            output = project / '.octo/parallel'
            if mode not in ('legacy', 'unselected'):
                output /= run_id
            output.mkdir(parents=True)
            wbs = output / 'wbs.json'
            wbs.write_text(json.dumps({'work_packages': [{'id': 'WP-1'}, {'id': 'WP-2'}]}))
            for number, code in ((1, '0'), (2, '7')):
                worker = output / f'WP-{number}'
                worker.mkdir()
                (worker / 'output.md').write_text(f'worker {number} evidence\n')
                (worker / 'exit-code').write_text('0' if mode == 'all-success' else code)
                (worker / '.done').touch()
            if mode == 'sparse':
                wbs.write_text(json.dumps({'work_packages': [{'id': 'WP-4'}, {'id': 'WP-1'}]}))
                (output / 'WP-2').rename(output / 'WP-4')
                # This successful worker belongs to another WBS and must be ignored.
                (output / 'WP-2').mkdir()
                (output / 'WP-2/.done').touch()
                (output / 'WP-2/exit-code').write_text('0')
            if mode in ('missing-done', 'missing-all-done'):
                (output / 'WP-1/.done').unlink()
                if mode == 'missing-all-done':
                    (output / 'WP-2/.done').unlink()
            elif mode == 'missing-exit':
                (output / 'WP-2/exit-code').unlink()
            elif mode == 'invalid-json':
                wbs.write_text('{')
            elif mode == 'wrong-type':
                wbs.write_text('{"work_packages": {"WP-1": {}}}')
            elif mode == 'missing-wbs':
                wbs.unlink()
            if mode in ('current-attempt', 'retry-read-only', 'retry-run-read-only'):
                package = output / 'WP-1'
                (package / '.done').write_text('b' * 32 + '\n')
                attempt = output / '.WP-1.attempt'
                attempt.write_text('b' * 32 + '\n')
                if mode != 'current-attempt':
                    launcher = text.split("<< 'LAUNCHEOF'\n", 1)[1].split('\nLAUNCHEOF', 1)[0]
                    launcher = launcher.replace('<run-id>', run_id).replace('WP-N', 'WP-1')
                    launch_file = package / 'launch.sh'
                    launch_file.write_text(launcher)
                    read_only = output if mode == 'retry-run-read-only' else package
                    read_only.chmod(0o500)
                    try:
                        retry = subprocess.run(['/bin/bash', str(launch_file), 'c' * 32],
                                               cwd=project, capture_output=True, text=True, timeout=5)
                        diagnostic = ('cannot record the attempt' if mode == 'retry-run-read-only'
                                      else 'cannot clear completion markers')
                        assert retry.returncode != 0 and diagnostic in retry.stderr, retry
                        if mode == 'retry-run-read-only':
                            assert attempt.read_text() == 'b' * 32 + '\n'
                        else:
                            assert attempt.read_text() == 'c' * 32 + '\n'
                            assert (package / '.done').read_text() == 'b' * 32 + '\n'
                            assert (package / 'exit-code').read_text() == '0'
                    finally:
                        read_only.chmod(0o700)
            env = dict(os.environ)
            env.pop('WP_COUNT', None)
            if mode == 'stale':
                env['WP_COUNT'] = '99'
            before = {str(p): p.read_bytes() for p in output.rglob('*') if p.is_file()}
            selected = 'legacy' if mode == 'legacy' else run_id
            rendered = recipe if mode == 'unselected' else recipe.replace('<run-id>', selected)
            result = subprocess.run(['/bin/bash', '-eu', '-c', rendered], cwd=project,
                                    env=env, capture_output=True, text=True, timeout=5)
            if mode in ('missing-done', 'missing-all-done', 'all-success', 'retry-read-only', 'retry-run-read-only'):
                assert result.returncode == 0, (tree, mode, result.stderr)
                expected = ('Total: 2 | Succeeded: 2 | Failed: 0' if mode == 'all-success'
                            else 'Total: 2 | Succeeded: 0 | Failed: 2')
                assert expected in result.stdout, (tree, mode, result.stdout)
                if mode != 'all-success':
                    assert 'WP-1: FAILED (exit code: N/A (not completed))' in result.stdout, result.stdout
                assert 'WP-3:' not in result.stdout, result.stdout
            elif mode == 'sparse':
                assert result.returncode == 0, (tree, mode, result.stderr)
                assert 'WP-4: FAILED (exit code: 7)' in result.stdout, result.stdout
                assert 'WP-1: SUCCESS' in result.stdout, result.stdout
                assert 'WP-2:' not in result.stdout, result.stdout
                assert 'Total: 2 | Succeeded: 1 | Failed: 1' in result.stdout, result.stdout
            elif mode in ('fresh', 'stale', 'missing-exit', 'legacy', 'current-attempt'):
                assert result.returncode == 0, (tree, mode, result.stderr)
                assert 'WP-1: SUCCESS' in result.stdout, (tree, mode, result.stdout)
                assert 'WP-2: FAILED' in result.stdout, (tree, mode, result.stdout)
                assert 'Total: 2 | Succeeded: 1 | Failed: 1' in result.stdout, result.stdout
                assert 'WP-3:' not in result.stdout, result.stdout
            else:
                assert result.returncode != 0, (tree, mode, result.stdout)
                assert '=== SUMMARY ===' not in result.stdout, (tree, mode, result.stdout)
                if mode == 'unselected':
                    assert 'ERROR: select the saved Parallel run ID' in result.stderr, (tree, result.stderr)
            assert before == {str(p): p.read_bytes() for p in output.rglob('*') if p.is_file()}
            checks += 1
print(f'{checks} executable parallel aggregation scenarios passed')
PY
then test_pass; else test_fail "parallel aggregation lost worker results or accepted an invalid WBS"; fi
test_summary
