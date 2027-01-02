#!/usr/bin/env python3
"""Exercise actual host adapter and runtime phase boundaries offline."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
import errno
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[2]
ADAPTER = REPO / 'scripts/helpers/feature-workflow.sh'
LIB = REPO / 'scripts/lib/feature-workflow.sh'
SUPERVISOR = REPO / 'tests/fixtures/feature_workflow/supervise.py'
SIGNAL_CASE = 'test_interrupted_policy_binding_does_not_allocate_feature'
PARALLEL_MATRICES = {'test_actual_tangle_binds_reviewed_plan', 'test_ambiguous_features_only_stop_binding_commands'}
CPU_COUNT = len(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else os.cpu_count()
WORKERS = min(12, CPU_COUNT or 1)
COMMAND_SLOTS = threading.BoundedSemaphore(WORKERS)


def setUpModule():
    global template
    # Import by filename so that python -P / PYTHONSAFEPATH works in discovery.
    spec = importlib.util.spec_from_file_location('octopus_feature_test_supervisor', SUPERVISOR)
    supervisor = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(supervisor)
    workspace = tempfile.TemporaryDirectory(prefix='cases.', dir=supervisor.temp_base())
    unittest.addModuleCleanup(workspace.cleanup)
    template = Path(workspace.name)
    env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
    env.update(HOME=str(template), XDG_CONFIG_HOME=str(template / 'xdg'),
               GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
    committed = template / 'committed'
    subprocess.run(['git', 'init', '-q', str(committed)], env=env, check=True)
    (committed / 'AGENTS.md').write_text('Keep the public API stable.\n')
    # Most cases originally started on an unborn branch. Keep that exact Git
    # state for them and copy the committed fixture where HEAD is required.
    shutil.copytree(committed, template / 'unborn')
    subprocess.run(['git', '-C', str(committed), 'add', 'AGENTS.md'], env=env, check=True)
    subprocess.run(['git', '-C', str(committed), '-c', 'user.name=Fixture',
                    '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'fixture'],
                   env=env, check=True)


class Workflow(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp(dir=template)).resolve()
        self.addCleanup(shutil.rmtree, self.base)
        self.root = self.base / 'repo'
        committed = self._testMethodName in {
            'test_actual_tangle_binds_alternate_plan_before_decomposition',
            'test_actual_tangle_binds_reviewed_plan',
        }
        shutil.copytree(template / ('committed' if committed else 'unborn'), self.root)
        self.home = self.base / 'home'
        self.home.mkdir()
        self.env = dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / '.config'),
                        OCTOPUS_PROJECT_DIR=str(self.root),
                        CLAUDE_OCTOPUS_WORKSPACE=str(self.base / 'runtime'))
        for key in tuple(self.env):
            if key.startswith(('FEATURE_', 'GIT_', 'OCTOPUS_FEATURE', 'OCTOPUS_WORKFLOW_STATE')):
                self.env.pop(key, None)
        self.env['GIT_CONFIG_NOSYSTEM'] = '1'
        self.env['GIT_CONFIG_GLOBAL'] = os.devnull
        self.spec = self.base / 'draft.md'
        self.spec.write_text('''# Example
## Purpose
Test portable intent.
## Actors
- User: requests export.
## Behaviors
### FR-001: Export data
Postcondition: a saved export exists.
## Constraints
Keep the API stable.
## Dependencies
None.
## Acceptance Definition
Given saved data
When export starts
Then an artifact exists.
''')

    def adapter(self, *args, success=True):
        p = subprocess.run(['/bin/bash', str(ADAPTER), *args], cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0 if success else 1, p.stderr)
        return [json.loads(line) for line in p.stdout.splitlines() if line.startswith('{')][-1]

    def test_prepare_without_runtime_context_returns_json(self):
        before = set(self.root.rglob('*'))
        stale = self.base / 'stale-selection.json'
        stale.write_text('{"feature":"specs/999-stale","spec_path":"specs/999-stale/spec.md"}\n')
        for unavailable in ['dry-run', 'stale-dry-run', 'python3', 'jq', 'project-root']:
            with self.subTest(unavailable=unavailable):
                env = dict(self.env)
                if unavailable in ['dry-run', 'stale-dry-run']:
                    env['DRY_RUN'] = 'true'
                    if unavailable == 'stale-dry-run':
                        env.update(FEATURE_SELECTION=str(stale), FEATURE_RUNTIME_DIR=str(self.base),
                                   FEATURE_SOURCE_ROOT=str(self.base), FEATURE_ACTIVE='true',
                                   FEATURE_SELECTED='specs/999-stale')
                elif unavailable == 'project-root':
                    env['OCTOPUS_PROJECT_DIR'] = str(self.base / 'missing')
                else:
                    binary_dir = self.base / ('without-' + unavailable)
                    binary_dir.mkdir()
                    for command in ['dirname', 'git', 'python3', 'jq']:
                        if command != unavailable:
                            (binary_dir / command).symlink_to(shutil.which(command))
                    env['PATH'] = str(binary_dir)
                result = subprocess.run(['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export'],
                                        cwd=self.root, env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout),
                                 {'schema_version': 1, 'feature': None, 'feature_context': False})
                self.assertIn('feature context unavailable', result.stderr)
                self.assertNotIn('unbound variable', result.stderr)
                self.assertEqual(set(self.root.rglob('*')), before)
                self.assertFalse((self.base / 'runtime').exists())

    def test_boundary_without_feature_returns_legacy_json(self):
        for phase in ('plan', 'develop'):
            with self.subTest(phase=phase):
                result = subprocess.run(['/bin/bash', str(ADAPTER), 'boundary', phase],
                                        cwd=self.root, env=self.env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout), {'feature_context': False, 'batch': []})

    def test_legacy_plan_boundaries_before_and_after_spec_publication(self):
        self.env['OCTOPUS_FEATURE_LAYOUT'] = 'legacy'
        (self.root / 'plan.md').write_text('Keep the public API stable.\n')
        direct = ('source "$1"; feature_workflow_begin develop feature false; '
                  'feature_workflow_preimplement')

        def preimplement():
            return subprocess.run(['/bin/bash', '-c', direct, '_', str(LIB)],
                                  cwd=self.root, env=self.env, capture_output=True, text=True)

        for phase in ('plan', 'develop'):
            with self.subTest(phase=phase, spec='unsaved'):
                self.assertEqual(self.adapter('boundary', phase), {'feature_context': False, 'batch': []})
        result = preimplement()
        self.assertEqual(result.returncode, 0, result.stderr)

        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-legacy', '')
        self.assertTrue(self.adapter('boundary', 'plan')['feature_context'])
        (self.root / 'spec.md').unlink()
        for phase in ('plan', 'develop'):
            with self.subTest(phase=phase, spec='missing after publication'):
                result = subprocess.run(['/bin/bash', str(ADAPTER), 'boundary', phase],
                                        cwd=self.root, env=self.env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(preimplement().returncode, 1)

    def test_feature_boundaries_use_the_registered_spec_path(self):
        feature = 'specs/001-export'
        custom = f'{feature}/design.md'
        self.adapter('prepare', 'spec', 'export', custom)
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-custom', custom)
        self.assertFalse((self.root / feature / 'spec.md').exists())
        direct = ('source "$1"; OCTOPUS_FEATURE="$2"; '
                  'feature_workflow_begin develop feature false && feature_workflow_preimplement')

        def preimplement():
            return subprocess.run(['/bin/bash', '-c', direct, '_', str(LIB), feature],
                                  cwd=self.root, env=self.env, capture_output=True, text=True)

        for phase in ('plan', 'develop'):
            for selector in (feature, custom, ''):
                with self.subTest(phase=phase, selector=selector):
                    self.assertTrue(self.adapter('boundary', phase, selector)['feature_context'])
        result = preimplement()
        self.assertEqual(result.returncode, 0, result.stderr)
        alternate = f'{feature}/another.md'
        self.assertEqual(self.adapter('prepare', 'spec', 'export', alternate)['spec_path'], alternate)

        (self.root / custom).unlink()
        shutil.copyfile(self.spec, self.root / feature / 'spec.md')
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'boundary', 'develop', feature],
                                cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(preimplement().returncode, 1)

    def test_implicit_refresh_keeps_a_newer_spec_registration(self):
        feature = 'specs/001-export'
        old_spec = f'{feature}/design.md'
        new_spec = f'{feature}/revised.md'
        self.adapter('prepare', 'spec', 'export', old_spec)
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-original', old_spec)
        script = r'''
source "$1"
OCTOPUS_FEATURE="$4"
feature_workflow_begin develop feature false || exit 1
[[ "$FEATURE_SPEC_PATH" == "$4/design.md" ]] || exit 2
bash "$2" save spec "$3" claude unknown run-revised "$4/revised.md" || exit 3
feature_workflow_preimplement
'''
        result = subprocess.run(['/bin/bash', '-c', script, '_', str(LIB), str(ADAPTER), str(self.spec), feature],
                                cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = json.loads((self.root / feature / 'feature.json').read_text())
        self.assertEqual(manifest['artifacts']['spec']['path'], new_spec)

    def test_root_boundaries_use_the_registered_spec_path(self):
        self.adapter('prepare', 'spec', 'export', 'design.md')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-custom', 'design.md')
        for layout in ('auto', 'legacy'):
            self.env['OCTOPUS_FEATURE_LAYOUT'] = layout
            for phase in ('plan', 'develop'):
                with self.subTest(layout=layout, phase=phase):
                    self.assertTrue(self.adapter('boundary', phase)['feature_context'])
        (self.root / 'design.md').unlink()
        shutil.copyfile(self.spec, self.root / 'spec.md')
        self.env['OCTOPUS_FEATURE_LAYOUT'] = 'auto'
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'boundary', 'develop'],
                                cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        manifest = json.loads((self.root / '.octopus-feature.json').read_text())
        self.assertEqual(manifest['artifacts']['spec']['path'], 'design.md')

    def test_feature_setup_does_not_use_shared_state_after_identity_failure(self):
        workspace = Path(self.env['CLAUDE_OCTOPUS_WORKSPACE'])
        shared = workspace / 'projects' / 'feature-contract'
        shared.mkdir(parents=True)
        stale = shared / 'clarifications.json'
        stale.write_text('{"batch":["unrelated feature"]}\n')
        startup = self.base / 'state-identity.sh'
        startup.write_text('''_octo_defer_workflow_state_paths=true
source "$STATE_MANAGER"
sha256sum() {
    if [[ "$IDENTITY_RESULT" == failed ]]; then return 1; fi
    return 0
}
''')
        env = dict(self.env, BASH_ENV=str(startup), STATE_MANAGER=str(REPO / 'scripts/state-manager.sh'))
        script = '''source "$LIB"
feature_workflow_bind_command develop export || exit 1
printf '%s' "${FEATURE_RUNTIME_DIR:-}"
'''
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                env=dict(env, LIB=str(LIB), IDENTITY_RESULT='failed'),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, '')
        self.assertIn('project identity unavailable', result.stderr)
        self.assertEqual(list(shared.iterdir()), [stale])

        for outcome in ('failed', 'empty'):
            for args in (('prepare', 'spec', 'export'), ('boundary', 'develop')):
                with self.subTest(outcome=outcome, operation=args[0]):
                    result = subprocess.run(['/bin/bash', str(ADAPTER), *args], cwd=self.root,
                                            env=dict(env, IDENTITY_RESULT=outcome), capture_output=True, text=True)
                    if args[0] == 'prepare':
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(json.loads(result.stdout),
                                         {'schema_version': 1, 'feature': None, 'feature_context': False})
                    else:
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertEqual(result.stdout, '')
                    self.assertIn('project identity unavailable', result.stderr)
                    self.assertEqual(list(shared.iterdir()), [stale])

        explicit = self.base / 'explicit-state'
        explicit.mkdir()
        explicit_before = set(explicit.iterdir())
        for args in (('prepare', 'spec', 'export'),
                     ('save', 'spec', str(self.spec), 'claude', 'unknown', 'failed-binding', 'spec.md')):
            with self.subTest(operation=args[0], configured_state=True):
                result = subprocess.run(['/bin/bash', str(ADAPTER), *args], cwd=self.root,
                                        env=dict(env, IDENTITY_RESULT='failed', OCTOPUS_WORKFLOW_STATE_DIR=str(explicit)),
                                        capture_output=True, text=True)
                self.assertIn('project identity unavailable', result.stderr)
                if args[0] == 'prepare':
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(result.stdout),
                                     {'schema_version': 1, 'feature': None, 'feature_context': False})
                else:
                    self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(set(explicit.iterdir()), explicit_before)

        result = subprocess.run(['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export'], cwd=self.root,
                                env=dict(self.env, OCTOPUS_WORKFLOW_STATE_DIR=str(explicit)),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(Path(json.loads(result.stdout)['runtime_dir']), explicit / 'feature-contract')
        self.assertEqual(list(shared.iterdir()), [stale])

    def test_optional_verification_discards_previous_binding_after_failed_selection(self):
        spec = self.root / 'spec.md'
        spec.write_text(self.spec.read_text())
        script = '''set -euo pipefail
source "$LIB"
feature_workflow_begin plan example false
test "$FEATURE_ACTIVE" = true
previous_runtime="$FEATURE_RUNTIME_DIR"
export OCTOPUS_FEATURE=specs/001-missing
feature_workflow_bind_command verification-only
feature_workflow_refresh_clarifications
test "${FEATURE_ACTIVE:-false}" = false
test -z "${FEATURE_RUNTIME_DIR:-}${FEATURE_SELECTION:-}${FEATURE_POLICY_SNAPSHOT:-}"
test ! -e "$previous_runtime/clarifications.json"
'''
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                env=dict(self.env, LIB=str(LIB)), capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('feature selection unavailable', result.stderr)

    def test_runtime_override_stays_with_its_bound_project(self):
        previous_root = self.base / 'previous-repo'
        previous_root.mkdir()
        previous_state = self.base / 'previous-state'
        previous_runtime = previous_state / 'feature-contract'
        previous_runtime.mkdir(parents=True)
        sentinel = previous_runtime / 'clarifications.json'
        sentinel.write_text('{"batch":["previous project"]}\n')
        (self.root / 'spec.md').write_text(self.spec.read_text())
        state = self.base / 'explicit-state'
        script = '''set -euo pipefail
source "$LIB"
feature_workflow_bind_command deliver
test "$FEATURE_SOURCE_ROOT" = "$PWD"
test "$FEATURE_ACTIVE" = true
printf '%s\n' "$FEATURE_RUNTIME_DIR"
'''
        workspace = Path(self.env['CLAUDE_OCTOPUS_WORKSPACE'])
        project_id = hashlib.sha256(f'|{self.root}'.encode()).hexdigest()
        env = dict(self.env, LIB=str(LIB), FEATURE_RUNTIME_DIR=str(previous_runtime))
        cases = (
            (previous_root, '', workspace / 'projects' / project_id / 'feature-contract'),
            (previous_root, str(previous_state), workspace / 'projects' / project_id / 'feature-contract'),
            (previous_root, str(previous_state) + '///', workspace / 'projects' / project_id / 'feature-contract'),
            (previous_root, str(state), state / 'feature-contract'),
            (self.root, str(state), previous_runtime),
            ('', str(state), previous_runtime),
        )
        for bound_root, state_dir, expected_runtime in cases:
            with self.subTest(bound_root=bound_root, state_dir=state_dir):
                result = subprocess.run(
                    ['/bin/bash', '-c', script], cwd=self.root,
                    env=dict(env, FEATURE_SOURCE_ROOT=str(bound_root), OCTOPUS_WORKFLOW_STATE_DIR=state_dir),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(Path(result.stdout.strip()), expected_runtime)
                self.assertEqual(sentinel.read_text(), '{"batch":["previous project"]}\n')
                if expected_runtime != previous_runtime:
                    self.assertEqual(list(previous_runtime.iterdir()), [sentinel])

    def test_adapter_rebinds_aliased_state_before_save_and_answer(self):
        previous_root = self.base / 'previous-repo'
        previous_root.mkdir()
        previous_state = self.base / 'previous-state'
        previous_runtime = previous_state / 'feature-contract'
        previous_runtime.mkdir(parents=True)
        alias = self.base / 'state-alias'
        alias.symlink_to(previous_state, target_is_directory=True)
        sentinel = previous_runtime / 'clarifications.json'
        sentinel.write_text('{"batch":["previous project"]}\n')
        spec = self.root / 'spec.md'
        spec.write_text(self.spec.read_text())
        answers = self.base / 'answers.json'
        answers.write_text('[]\n')
        env = dict(self.env, FEATURE_SOURCE_ROOT=str(previous_root),
                   FEATURE_RUNTIME_DIR=str(previous_runtime), OCTOPUS_WORKFLOW_STATE_DIR=str(alias))
        for args in (('save', 'spec', str(self.spec), 'claude', 'unknown', 'new-project', 'spec.md'),
                     ('answer', str(answers), 'spec.md')):
            with self.subTest(operation=args[0]):
                result = subprocess.run(['/bin/bash', str(ADAPTER), *args], cwd=self.root,
                                        env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(list(previous_runtime.iterdir()), [sentinel])
                self.assertEqual(sentinel.read_text(), '{"batch":["previous project"]}\n')

    def test_project_switch_drops_old_state_for_retries_and_child_adapters(self):
        previous_root = self.base / 'previous-repo'
        previous_root.mkdir()
        previous_state = self.base / 'previous-state'
        previous_runtime = previous_state / 'feature-contract'
        previous_runtime.mkdir(parents=True)
        (self.root / 'spec.md').write_text(self.spec.read_text())
        explicit_state = self.base / 'explicit-state'
        script = '''set -euo pipefail
source "$LIB"
if [[ "$PREVIOUS_ATTEMPT" != none ]]; then
    PROJECT_ROOT="$PWD/unavailable"
    feature_workflow_begin deliver feature false
    test -z "${FEATURE_SOURCE_ROOT:-}${FEATURE_RUNTIME_DIR:-}"
    PROJECT_ROOT="$PWD"
    if [[ -n "$EXPLICIT_STATE" ]]; then
        export OCTOPUS_WORKFLOW_STATE_DIR="$EXPLICIT_STATE"
    fi
fi
if [[ "$PREVIOUS_ATTEMPT" != child-first ]]; then
    feature_workflow_begin deliver feature false
    printf '%s\\n' "$FEATURE_RUNTIME_DIR"
fi
bash "$ADAPTER" prepare plan feature spec.md
'''
        workspace = Path(self.env['CLAUDE_OCTOPUS_WORKSPACE'])
        project_id = hashlib.sha256(f'|{self.root}'.encode()).hexdigest()
        default_runtime = workspace / 'projects' / project_id / 'feature-contract'
        env = dict(self.env, LIB=str(LIB), ADAPTER=str(ADAPTER), FEATURE_SOURCE_ROOT=str(previous_root),
                   FEATURE_RUNTIME_DIR=str(previous_runtime), OCTOPUS_WORKFLOW_STATE_DIR=str(previous_state))
        for attempt, override, expected in (('none', '', default_runtime), ('failed', '', default_runtime),
                                            ('failed', str(explicit_state), explicit_state / 'feature-contract'),
                                            ('child-first', '', default_runtime),
                                            ('child-first', str(explicit_state), explicit_state / 'feature-contract')):
            with self.subTest(attempt=attempt, override=override):
                previous_files = set(previous_runtime.iterdir())
                result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                        env=dict(env, PREVIOUS_ATTEMPT=attempt, EXPLICIT_STATE=override),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                lines = result.stdout.splitlines()
                if attempt != 'child-first':
                    self.assertEqual(Path(lines[0]), expected)
                self.assertEqual(Path(json.loads(lines[-1])['runtime_dir']), expected)
                self.assertEqual(set(previous_runtime.iterdir()), previous_files)

    def test_project_switch_rebinds_state_even_when_previous_runtime_was_overridden(self):
        previous_root = self.base / 'previous-repo'
        previous_root.mkdir()
        subprocess.run(['git', 'init', '-q', str(previous_root)], env=self.env, check=True)
        previous_state = self.base / 'previous-state'
        override_state = self.base / 'previous-runtime-state'
        previous_runtime = override_state / 'feature-contract'
        previous_state.mkdir()
        alias = self.base / 'previous-state-alias'
        alias.symlink_to(previous_state, target_is_directory=True)
        sentinel = previous_state / 'feature-contract' / 'clarifications.json'
        sentinel.parent.mkdir()
        sentinel.write_text('{"batch":["previous project"]}\n')
        for root in (previous_root, self.root):
            (root / 'spec.md').write_text(self.spec.read_text())
        script = '''set -euo pipefail
source "$LIB"
PROJECT_ROOT="$PREVIOUS_ROOT"
cd "$PROJECT_ROOT"
feature_workflow_begin deliver feature false
test "$FEATURE_RUNTIME_DIR" = "$PREVIOUS_RUNTIME"
cd "$OCTOPUS_PROJECT_DIR"
export OCTOPUS_WORKFLOW_STATE_DIR="$NEXT_STATE"
bash "$ADAPTER" prepare plan feature spec.md
'''
        project_id = hashlib.sha256(f'|{self.root}'.encode()).hexdigest()
        default_state = Path(self.env['CLAUDE_OCTOPUS_WORKSPACE']) / 'projects' / project_id
        explicit_state = self.base / 'explicit-state'
        env = dict(self.env, LIB=str(LIB), ADAPTER=str(ADAPTER), PREVIOUS_ROOT=str(previous_root),
                   PREVIOUS_RUNTIME=str(previous_runtime), FEATURE_RUNTIME_DIR=str(previous_runtime))
        for bound_state, next_state, expected_state in (
            (previous_state, explicit_state, explicit_state),
            (previous_state, previous_state, default_state),
            (previous_state, alias, default_state),
            (previous_state, override_state, default_state),
            ('.workflow-state', '.workflow-state', self.root / '.workflow-state'),
        ):
            with self.subTest(next_state=next_state):
                result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                        env=dict(env, OCTOPUS_WORKFLOW_STATE_DIR=str(bound_state),
                                                 NEXT_STATE=str(next_state)),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                actual_runtime = self.root / json.loads(result.stdout)['runtime_dir']
                self.assertEqual(actual_runtime, expected_state / 'feature-contract')
                self.assertEqual(list(sentinel.parent.iterdir()), [sentinel])
                self.assertEqual(sentinel.read_text(), '{"batch":["previous project"]}\n')

    def test_prepare_does_not_allocate_feature_without_runtime_files(self):
        startup = self.base / 'block-runtime-file.sh'
        startup.write_text('''mktemp() {
    if [[ "${1##*/}" == "$BLOCKED_RUNTIME_FILE" ]]; then return 1; fi
    command mktemp "$@"
}
jq() {
    if [[ "$BLOCKED_RUNTIME_FILE" == policy-encoding &&
          "${1:-}" == '{policy:{source:.source,digest:.digest}}' ]]; then
        printf 'partial JSON'
        return 1
    fi
    command jq "$@"
}
''')
        before = set(self.root.rglob('*'))
        for blocked in ('policy.XXXXXX', 'selection.XXXXXX', 'policy-reference.XXXXXX', 'policy-encoding'):
            with self.subTest(blocked=blocked):
                result = subprocess.run(
                    ['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export'], cwd=self.root,
                    env=dict(self.env, BASH_ENV=str(startup), BLOCKED_RUNTIME_FILE=blocked),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                expected_warning = ('feature policy reference unavailable' if blocked.startswith('policy-')
                                    else 'runtime context unavailable')
                self.assertIn(expected_warning, result.stderr)
                self.assertEqual(json.loads(result.stdout),
                                 {'schema_version': 1, 'feature': None, 'feature_context': False})
                self.assertEqual(set(self.root.rglob('*')), before)
                self.assertFalse(any(path.is_file() for path in (self.base / 'runtime').rglob('*')))

    def test_prepare_preserves_selection_without_rewriting_an_unchanged_identity(self):
        startup = self.base / 'fail-selection-rewrite.sh'
        startup.write_text('''jq() {
    if [[ "${1:-}" == --arg && "${2:-}" == identity ]]; then
        printf 'partial output'
        return 1
    fi
    command jq "$@"
}
''')
        result = subprocess.run(
            ['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export'],
            cwd=self.root, env=dict(self.env, BASH_ENV=str(startup)), capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        context = json.loads(result.stdout)
        self.assertEqual(context['feature'], 'specs/001-export')
        self.assertEqual(context['spec_path'], 'specs/001-export/spec.md')
        manifest = json.loads((self.root / context['feature'] / 'feature.json').read_text())
        self.assertEqual(context['feature_id'], manifest['feature_id'])
        self.assertNotIn('selection identity could not be refreshed', result.stderr)
        runtime = Path(context['runtime_dir'])
        self.assertEqual(list(runtime.glob('selection-update.*')), [])
        self.assertEqual(list((self.root / 'specs').glob('[0-9]*')), [self.root / context['feature']])

    def test_develop_boundary_rejects_unavailable_feature_runtime(self):
        (self.root / 'spec.md').write_text(self.spec.read_text())
        startup = self.base / 'block-runtime-file.sh'
        startup.write_text('''mktemp() {
    if [[ "${1##*/}" == "$BLOCKED_RUNTIME_FILE" ]]; then return 1; fi
    command mktemp "$@"
}
''')
        state = self.base / 'state'
        state.mkdir()
        runtime = state / 'feature-contract'
        runtime.write_text('keep this file\n')
        before = set(self.root.rglob('*'))
        env = dict(self.env, OCTOPUS_WORKFLOW_STATE_DIR=str(state), BASH_ENV=str(startup))
        for blocked in ('directory', 'policy.XXXXXX', 'selection.XXXXXX'):
            with self.subTest(blocked=blocked):
                result = subprocess.run(
                    ['/bin/bash', str(ADAPTER), 'boundary', 'develop', 'spec.md'], cwd=self.root,
                    env=dict(env, BLOCKED_RUNTIME_FILE=blocked), capture_output=True, text=True,
                )
                if blocked == 'directory':
                    self.assertEqual(runtime.read_text(), 'keep this file\n')
                    runtime.unlink()
                else:
                    self.assertEqual(list(runtime.iterdir()), [])
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, '')
                self.assertIn('runtime context unavailable', result.stderr)
                self.assertEqual(set(self.root.rglob('*')), before)

    def test_unavailable_policy_reference_leaves_no_partial_feature_binding(self):
        (self.root / 'spec.md').write_text(self.spec.read_text())
        script = '''set -euo pipefail
source "$LIB"
mktemp() {
    case "${1##*/}" in policy-reference.*) return 1 ;; esac
    command mktemp "$@"
}
if feature_workflow_bind_command develop feature; then exit 1; fi
feature_workflow_refresh_clarifications
feature_workflow_prompt develop 'plain prompt'
'''
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                env=dict(self.env, LIB=str(LIB)), capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, 'plain prompt')
        self.assertIn('feature policy reference unavailable', result.stderr)
        self.assertFalse((self.root / '.octopus-feature.json').exists())

    def test_prepare_retries_from_committed_identity_after_selection_refresh_failure(self):
        (self.root / 'spec.md').write_text(self.spec.read_text())
        (self.root / 'tasks.md').write_text('- [ ] T001 [P] [FR-001] Implement `src/export.py`\n')
        startup = self.base / 'fail-selection-rename.sh'
        startup.write_text('''mv() {
    case "${1##*/}" in selection-update.*) return 1 ;; esac
    command mv "$@"
}
''')
        result = subprocess.run(
            ['/bin/bash', str(ADAPTER), 'prepare', 'plan', 'export', 'spec.md'], cwd=self.root,
            env=dict(self.env, BASH_ENV=str(startup)), capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout),
                         {'schema_version': 1, 'feature': None, 'feature_context': False})
        self.assertIn('selection identity could not be refreshed', result.stderr)
        manifest = json.loads((self.root / '.octopus-feature.json').read_text())
        context = self.adapter('prepare', 'plan', 'export', 'spec.md')
        self.assertEqual(context['feature_id'], manifest['feature_id'])
        runtime = Path(context['runtime_dir'])
        self.assertEqual(len(list(runtime.glob('selection.*'))), 1)
        task_contracts = [json.loads(path.read_text()) for path in runtime.glob('tasks.*')]
        self.assertEqual([contract['feature_id'] for contract in task_contracts], [manifest['feature_id']])

    def test_interrupted_policy_binding_does_not_allocate_feature(self):
        startup = self.base / 'interrupt-policy.sh'
        marker = self.base / 'policy-started'
        startup.write_text('''python3() {
    if [[ "${1:-}" == */feature-policy.py && "${2:-}" == bind ]]; then
        touch "$POLICY_STARTED"
        kill -TERM "$$"
        return 143
    fi
    command python3 "$@"
}
''')
        result = subprocess.run(
            ['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export'],
            cwd=self.root, env=dict(self.env, BASH_ENV=str(startup), POLICY_STARTED=str(marker)),
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, -15, result.stderr)
        self.assertTrue(marker.is_file())
        self.assertFalse((self.root / 'specs').exists())

    def test_feature_mutations_require_bound_state(self):
        startup = self.base / 'block-feature-binding.sh'
        startup.write_text('''state_project_id() { return 1; }
mktemp() {
    case "${1:-}" in
        /answers.*) printf 'unbound answer path attempted\\n' >&2; return 1 ;;
        *) command mktemp "$@" ;;
    esac
}
''')
        workspace = Path(self.env['CLAUDE_OCTOPUS_WORKSPACE'])
        before = set(self.root.rglob('*'))
        env = dict(self.env, BASH_ENV=str(startup))
        for runtime in ({}, {'FEATURE_RUNTIME_DIR': ''}, {'FEATURE_RUNTIME_DIR': str(self.base / 'unrelated')}):
            for operation in (
                ('save', 'spec', str(self.spec), 'claude', 'unknown', 'failed-binding', 'spec.md'),
                ('answer', str(self.base / 'answers.json'), 'spec.md'),
            ):
                with self.subTest(operation=operation[0], runtime=runtime):
                    result = subprocess.run(['/bin/bash', str(ADAPTER), *operation], cwd=self.root,
                                            env=dict(env, **runtime), capture_output=True, text=True)
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertEqual(result.stdout, '')
                    self.assertIn('project identity unavailable', result.stderr)
                    self.assertNotIn('unbound', result.stderr)
                    self.assertFalse(workspace.exists())
                    self.assertFalse((self.base / 'unrelated').exists())
                    self.assertEqual(set(self.root.rglob('*')), before)

    def test_save_rejects_missing_explicit_feature_without_replacing_root_spec(self):
        root_spec = self.root / 'spec.md'
        root_spec.write_text('keep the root specification\n')
        result = subprocess.run(
            ['/bin/bash', str(ADAPTER), 'save', 'spec', str(self.spec), 'claude', 'unknown',
             'missing-feature', 'specs/001-missing'],
            cwd=self.root, env=self.env, capture_output=True, text=True,
        )
        self.assertEqual(root_spec.read_text(), 'keep the root specification\n')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('feature selection unavailable', result.stderr)

    def test_blocked_boundary_emits_native_questions_before_failure(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.spec.write_text(self.spec.read_text() + '\n```octopus-clarifications\n' + json.dumps([{
            'question': 'Which exports are in scope?', 'kind': 'user_decision', 'category': 'scope',
            'umbrella': True, 'phases': ['plan', 'develop'], 'blocking_phases': ['plan', 'develop'],
            'blocking_reason': 'The user must select the supported exports.'}]) + '\n```\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'boundary-run', context['feature'])
        plan = self.root / context['feature'] / 'plan.md'
        plan.write_text('Remove the public API.\n```octopus-policy-findings\n[{"score": 1e999}]\n```\n')
        result = self.adapter('boundary', 'develop', context['feature'], success=False)
        self.assertTrue(result['feature_context'])
        self.assertEqual(len(result['batch']), 1)
        self.assertEqual(result['batch'][0]['question'], 'Which exports are in scope?')
        self.assertTrue(result['markers'][0]['blocking_phases'])
        self.assertIn('score', result)
        self.assertIn('umbrella', result)

    def orchestrator_dispatch(self, *args, base=None):
        # Run the shipped startup and command parser. Stop only at the provider
        # or human-review entry point, before any external work or approval.
        base = self.base if base is None else base
        root, home = base / 'repo', base / 'home'
        interception = base / 'dispatch-interception.sh'
        interception.write_text('''trap 'case "$BASH_COMMAND" in
    "probe_discover "*|"probe_single_cli "*|"probe_single_agent "*|"grasp_define "*|"tangle_develop "*|"ink_deliver "*|"tangle_verify "*|"embrace_full "*|"review_run "*|"council_run "*|list_pending_reviews|"approve_review "*)
        printf "DISPATCH:%s|active=%s|ambiguous=%s|selected=%s|task=%s|root=%s|runtime=%s\\n" "$BASH_COMMAND" "${FEATURE_ACTIVE:-false}" "${FEATURE_AMBIGUOUS:-false}" "${FEATURE_SELECTED:-}" "${FEATURE_TASK_CONTRACT:-}" "${FEATURE_SOURCE_ROOT:-}" "${FEATURE_RUNTIME_DIR:-}"
        exit 0 ;;
esac' DEBUG
''')
        env = dict(self.env, BASH_ENV=str(interception), HOME=str(home), OCTOPUS_PROJECT_DIR=str(root),
                   OCTOPUS_SKIP_PROVIDER_PROBES='true',
                   OCTOPUS_REMOTE_SESSION='true', OCTOPUS_HOST='claude', CLAUDE_CODE='1',
                   CLAUDE_OCTOPUS_WORKSPACE=str(home / 'runtime'),
                   CODEX_HOME=str(home / 'codex'), CLAUDE_CONFIG_DIR=str(home / 'claude'))
        for key in list(env):
            if key.endswith(('_API_KEY', '_TOKEN')):
                env.pop(key)
        return subprocess.run(['/bin/bash', str(REPO / 'scripts/orchestrate.sh'), *args],
                              cwd=root, env=env, capture_output=True, text=True, timeout=45)

    def test_delivery_dispatch_preserves_missing_and_existing_feature_metadata(self):
        for feature in ['', 'specs/001-export']:
            selected = self.root / feature
            selected.mkdir(parents=True, exist_ok=True)
            (selected / 'spec.md').write_text(self.spec.read_text())
            self.env['OCTOPUS_FEATURE'] = str(selected / 'spec.md')
            for existing in [False, True]:
                if existing:
                    update = self.base / 'update.json'
                    update.write_text('{"policy":null}')
                    subprocess.run(['python3', str(REPO / 'scripts/helpers/feature-contract.py'),
                                    'update', '--root', str(self.root), '--feature', feature,
                                    '--input', str(update)], env=self.env, check=True,
                                   capture_output=True, text=True)
                subprocess.run(['git', '-C', str(self.root), 'add', '.'], env=self.env, check=True)
                subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Fixture',
                                '-c', 'user.email=fixture@example.invalid', 'commit', '--allow-empty',
                                '-qm', 'delivery source'], env=self.env, check=True)
                before = {str(path.relative_to(self.root)): path.read_bytes()
                          for path in self.root.rglob('*') if path.is_file()
                          and '.git' not in path.relative_to(self.root).parts}
                for command in ['ink', 'deliver']:
                    with self.subTest(feature=feature, existing=existing, command=command):
                        result = self.orchestrator_dispatch(command, 'Audit committed source')
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn('DISPATCH:', result.stdout)
                        self.assertIn('|active=true|', result.stdout)
                        after = {str(path.relative_to(self.root)): path.read_bytes()
                                 for path in self.root.rglob('*') if path.is_file()
                                 and '.git' not in path.relative_to(self.root).parts}
                        self.assertEqual(after, before, 'delivery binding changed source')
                        status = subprocess.check_output(['git', '-C', str(self.root), 'status',
                                                          '--porcelain'], env=self.env, text=True)
                        self.assertEqual(status, '', 'delivery binding dirtied committed source')

    def test_ambiguous_features_only_stop_binding_commands(self):
        for ordinal, name in [(1, 'export'), (2, 'search')]:
            feature = self.root / 'specs' / f'{ordinal:03d}-{name}'
            feature.mkdir(parents=True)
            (feature / 'spec.md').write_text(self.spec.read_text())
        before = {str(path.relative_to(self.root)): path.read_bytes()
                  for path in self.root.rglob('*') if path.is_file()}
        unrelated = [('probe', 'Research unrelated caching'),
                     ('probe-single', 'claude', 'security', 'fixture-task', 'Research unrelated caching'),
                     ('research', 'Research unrelated caching'),
                     ('discover', 'Research unrelated caching'),
                     ('review', 'list'), ('review', 'approve', 'fixture-review'),
                     ('council', 'Review unrelated caching'), ('code-review', '{}'),
                     ('deliver', 'Validate unrelated change'), ('ink', 'Validate unrelated change'),
                     ('verify', 'Diagnose unrelated change'), ('verification-only', 'Diagnose unrelated change')]
        binding = [('agent-resume',) if command == 'agent-resume' else (command, 'Build export')
                   for command in ('define', 'grasp', 'develop', 'tangle', 'embrace', 'agent-resume')]

        def dispatch(args):
            # An orchestrator invocation can write host state even when it
            # leaves the source checkout alone. Give each command both roots.
            with tempfile.TemporaryDirectory(dir=self.base) as directory:
                base = Path(directory)
                root = base / 'repo'
                shutil.copytree(self.root, root)
                (base / 'home').mkdir()
                with COMMAND_SLOTS:
                    result = self.orchestrator_dispatch(*args, base=base)
                after = {str(path.relative_to(root)): path.read_bytes()
                         for path in root.rglob('*') if path.is_file()}
                return base, result, after

        with ThreadPoolExecutor(max_workers=WORKERS) as pool:
            independent = [pool.submit(dispatch, args) for args in unrelated]
            blocked = [pool.submit(dispatch, args) for args in binding]
            for args, future in zip(unrelated, independent):
                with self.subTest(args=args):
                    base, result, after = future.result()
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('DISPATCH:', result.stdout)
                    self.assertIn('|active=false|ambiguous=true|selected=|task=', result.stdout)
                    self.assertIn('|root=' + str(base / 'repo') + '|runtime=' + str(base / 'home/runtime'), result.stdout)
                    self.assertIn('multiple features found', result.stderr)
                    self.assertEqual(after, before)
            for args, future in zip(binding, blocked):
                with self.subTest(command=args[0]):
                    _, result, _ = future.result()
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertNotIn('DISPATCH:', result.stdout)
                    self.assertRegex(result.stderr, 'multiple features found|Several repository features exist')
        self.env['OCTOPUS_FEATURE'] = 'specs/002-search'
        selected = self.orchestrator_dispatch('develop', 'Build search')
        self.assertEqual(selected.returncode, 0, selected.stderr)
        self.assertIn('|active=true|ambiguous=false|selected=specs/002-search|', selected.stdout)
        self.assertFalse((self.root / 'specs/001-export/feature.json').exists())
        self.assertTrue((self.root / 'specs/002-search/feature.json').exists())

    def test_legacy_layout_and_configured_policy_environment(self):
        (self.root / 'PROJECT.md').write_text('Preserve exports.\n')
        self.env['OCTOPUS_FEATURE_LAYOUT'] = 'legacy'
        self.env['OCTOPUS_PROJECT_POLICY'] = 'PROJECT.md'
        context = self.adapter('prepare', 'spec', 'export')
        self.assertEqual(context['spec_path'], 'spec.md')
        policy = json.loads(Path(context['policy_snapshot']).read_text())
        self.assertEqual(policy['source'], 'PROJECT.md')
        self.assertFalse((self.root / 'specs').exists())

    def test_first_and_repeat_host_activation(self):
        context = self.adapter('prepare', 'spec', 'export')
        feature = context['feature']
        self.assertTrue(feature.startswith('specs/001-export'))
        policy = json.loads(Path(context['policy_snapshot']).read_text())
        self.assertEqual(policy['source'], 'AGENTS.md')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-1', feature)
        result = self.adapter('boundary', 'plan', feature)
        self.assertEqual(result['batch'], [])
        again = self.adapter('prepare', 'plan', 'export', feature)
        self.assertEqual(again['feature_id'], context['feature_id'])
        self.assertEqual(len(list((self.root / 'specs').glob('[0-9]*'))), 1)

    def test_challenge_markers_persist_and_native_answers_reopen(self):
        context = self.adapter('prepare', 'spec', 'export')
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Which export formats are in scope?]\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-2', context['feature'], str(challenge))
        first = self.adapter('boundary', 'plan', context['feature'])
        self.assertEqual(len(first['batch']), 1)
        self.assertLess(first['score']['percentage'], 100)
        manifest = json.loads((self.root / context['feature'] / 'feature.json').read_text())
        marker_id = manifest['clarifications']['markers'][0]['id']
        answers = self.base / 'answers.json'
        answers.write_text(json.dumps({'answers': [{'question_id': marker_id, 'answer': 'CSV only.',
                        'provenance': {'kind': 'native_question_response', 'actor': 'user', 'response_id': 'native-round-1'}}]}))
        result = self.adapter('answer', str(answers), context['feature'])
        self.assertEqual(result['batch'], [])
        self.assertEqual(result['markers'][0]['status'], 'answered')
        stale = Path(context['runtime_dir']) / 'clarifications.json'
        stale.write_text(json.dumps(manifest['clarifications']))
        refreshed = self.adapter('boundary', 'plan', context['feature'])
        self.assertEqual(refreshed['markers'][0]['status'], 'answered')

    def test_challenge_questions_with_matching_text_keep_distinct_identities(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        challenge = self.base / 'challenge.md'
        markers = [
            {'id': marker_id, 'identity': scope, 'kind': 'user_decision',
             'category': 'scope', 'question': 'Which export format?'}
            for marker_id, scope in [('C001', 'summary-export'), ('C002', 'detail-export')]
        ]
        challenge.write_text(f'```octopus-clarifications\n{json.dumps(markers)}\n```\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'challenge-run', feature, str(challenge))
        boundary = self.adapter('boundary', 'plan', feature)
        self.assertEqual([(m['id'], m['identity']) for m in boundary['markers']],
                         [('C001', 'summary-export'), ('C002', 'detail-export')])
        answers = self.base / 'answers.json'
        answers.write_text(json.dumps({'answers': [{'question_id': 'C002', 'answer': 'CSV.',
                           'provenance': {'kind': 'native_question_response', 'actor': 'user',
                                          'response_id': 'fixture'}}]}))
        result = self.adapter('answer', str(answers), feature)
        self.assertEqual([(m['id'], m['status']) for m in result['markers']],
                         [('C001', 'open'), ('C002', 'answered')])

    def test_answer_render_failure_preserves_the_published_spec_and_open_marker(self):
        context = self.adapter('prepare', 'spec', 'export')
        feature = context['feature']
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Which format should exports use?]\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'challenge-run', feature, str(challenge))
        spec = self.root / feature / 'spec.md'
        before = spec.read_bytes()
        answers = self.base / 'answers.json'
        answers.write_text(json.dumps({'answers': [{'question_id': 'C001', 'answer': 'CSV only.',
                           'provenance': {'kind': 'native_question_response', 'actor': 'user', 'response_id': 'fixture'}}]}))
        startup = self.base / 'fail-render.sh'
        startup.write_text('''python3() {
    command python3 "$@" || return
    if [[ "$1" == */feature-clarifications.py && "${2:-}" == answer ]]; then touch "$ANSWERED"; fi
}
jq() {
    if [[ "${1:-}" == -j && "${2:-}" == .spec_text && -f "$ANSWERED" ]]; then
        printf 'Truncated render'
        return 1
    fi
    command jq "$@"
}
''')
        env = dict(self.env, BASH_ENV=str(startup), ANSWERED=str(self.base / 'answer-produced'))
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'answer', str(answers), feature], cwd=self.root,
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertTrue(Path(env['ANSWERED']).exists(), result.stderr)
        self.assertEqual((result.returncode, spec.read_bytes()), (1, before))
        manifest = json.loads((spec.parent / 'feature.json').read_text())
        self.assertEqual(manifest['clarifications']['markers'][0]['status'], 'open')

    def test_failed_challenge_save_preserves_spec_and_manifest(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'original', feature)
        spec = self.root / feature / 'spec.md'
        manifest = spec.parent / 'feature.json'
        before = spec.read_bytes(), manifest.read_bytes()
        self.spec.write_text('# A replacement specification\n')
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Should exports use /home/fixture/exports?]\n')
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'save', 'spec', str(self.spec),
                                 'claude', 'unknown', 'rejected', feature, str(challenge)],
                                cwd=self.root, env=self.env, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual((spec.read_bytes(), manifest.read_bytes()), before)

    def test_save_ignores_a_challenge_that_exceeds_the_collection_limit(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.spec.write_text('# Export\n\n[NEEDS CLARIFICATION: Which format should exports use?]\n')
        challenge = self.base / 'challenge.md'
        challenge.write_text(''.join(f'[NEEDS CLARIFICATION: Optional question {i}?]\n' for i in range(257)))
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'save', 'spec', str(self.spec),
                                 'claude', 'unknown', 'new', feature, str(challenge)],
                                cwd=self.root, env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('optional challenge could not be collected', result.stderr)
        manifest = json.loads((self.root / feature / 'feature.json').read_text())
        self.assertEqual([m['question'] for m in manifest['clarifications']['markers']],
                         ['Which format should exports use?'])

    def test_empty_answer_path_refuses_before_refreshing_spec(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'original', feature)
        spec = self.root / feature / 'spec.md'
        manifest = spec.parent / 'feature.json'
        spec.write_text('# Edited Spec\n\n[NEEDS CLARIFICATION: Which format should exports use?]\n')
        before = spec.read_bytes(), manifest.read_bytes()
        result = subprocess.run(['/bin/bash', str(ADAPTER), 'answer', '', feature],
                                cwd=self.root, env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 64, result.stderr)
        self.assertEqual((spec.read_bytes(), manifest.read_bytes()), before)

    def test_publish_rejects_invalid_clarifications_and_manifest_alias(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'original', feature)
        spec = self.root / feature / 'spec.md'
        manifest = spec.parent / 'feature.json'
        before = spec.read_bytes(), manifest.read_bytes()
        metadata = self.base / 'metadata.json'
        command = [sys.executable, str(REPO / 'scripts/helpers/feature-contract.py'), 'publish',
                   '--root', str(self.root), '--feature', feature, '--kind', 'spec', '--input', str(self.spec)]
        for value in (None, {}, {'schema_version': 1, 'markers': [{'question': 'Missing ID'}]}):
            with self.subTest(value=value):
                metadata.write_text(json.dumps({'clarifications': value}))
                result = subprocess.run([*command, '--clarifications', str(metadata)],
                                        env=self.env, capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertEqual((spec.read_bytes(), manifest.read_bytes()), before)
        result = subprocess.run([*command, '--target', f'{feature}/FEATURE.JSON'],
                                env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertEqual((spec.read_bytes(), manifest.read_bytes()), before)
        metadata.write_text(json.dumps({'clarifications': {'schema_version': 1, 'markers': []}}))
        result = subprocess.run([*command, '--clarifications', str(metadata), '--target', f'{feature}/design.md'],
                                env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / feature / 'design.md').is_file())

    def test_other_feature_does_not_inherit_open_questions(self):
        context = self.adapter('prepare', 'spec', 'export')
        export = context['feature']
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Which format should exports use?]\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'export', export, str(challenge))
        manifest = json.loads((self.root / export / 'feature.json').read_text())
        legacy_cache = Path(context['runtime_dir']) / 'clarifications.json'
        legacy_cache.write_text(json.dumps(manifest['clarifications']))
        search = 'specs/002-search'
        (self.root / search).mkdir()
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'search', search)
        self.assertEqual(self.adapter('boundary', 'plan', search)['batch'], [])
        self.assertEqual(len(self.adapter('boundary', 'plan', export)['batch']), 1)
        self.assertNotIn('Which format should exports use?', (self.root / search / 'spec.md').read_text())

    def test_develop_boundary_gates_the_questions_it_returns(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Which format should exports use?]\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'export', feature, str(challenge))
        answers = self.base / 'answers.json'
        answers.write_text(json.dumps({'answers': [{'question_id': 'C001', 'answer': 'CSV only.',
                           'provenance': {'kind': 'native_question_response', 'actor': 'user', 'response_id': 'fixture'}}]}))
        calls = self.base / 'clarification-calls'
        startup = self.base / 'answer-after-boundary-refresh.sh'
        startup.write_text('''python3() {
    if [[ "$1" == */feature-clarifications.py && "${2:-}" == collect ]]; then
        printf '%s\n' collect >> "$COLLECTION_CALLS"
    fi
    command python3 "$@" || return
    if [[ "$1" == */feature-contract.py && "${2:-}" == with-lock && "${@: -3:1}" == boundary ]]; then
        # Commit the answer after the boundary releases its feature lock.
        BASH_ENV= /bin/bash "$TEST_ADAPTER" answer "$TEST_ANSWERS" "$TEST_FEATURE" >/dev/null
    fi
}
''')
        result = subprocess.run(
            ['/bin/bash', str(ADAPTER), 'boundary', 'develop', feature],
            cwd=self.root, env=dict(self.env, BASH_ENV=str(startup), COLLECTION_CALLS=str(calls),
                                    TEST_ADAPTER=str(ADAPTER), TEST_ANSWERS=str(answers), TEST_FEATURE=feature),
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        response = json.loads(result.stdout.splitlines()[-1])
        self.assertEqual(len(response['batch']), 1)
        self.assertIn('"open_count": 1', result.stderr)
        self.assertEqual(calls.read_text().splitlines(), ['collect'])
        manifest = json.loads((self.root / feature / 'feature.json').read_text())
        self.assertEqual(manifest['clarifications']['markers'][0]['status'], 'answered')

    def test_clarification_refresh_failure_defers_development(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'export', feature)
        self.adapter('boundary', 'develop', feature)
        (self.root / feature / 'spec.md').unlink()
        boundary = subprocess.run(['/bin/bash', str(ADAPTER), 'boundary', 'develop', feature],
                                  cwd=self.root, env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(boundary.returncode, 1, boundary.stderr)
        self.assertIn('could not refresh clarification decisions', boundary.stderr)

        direct = subprocess.run(
            ['/bin/bash', '-c', 'source "$1"; feature_workflow_begin develop feature false false && '
             'feature_workflow_preimplement', '_', str(LIB)],
            cwd=self.root, env=dict(self.env, OCTOPUS_FEATURE=feature), capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(direct.returncode, 1, direct.stderr)
        self.assertIn('could not refresh clarification decisions', direct.stderr)

    def test_manifest_write_failure_restores_spec_and_metadata(self):
        from argparse import Namespace

        helper = REPO / 'scripts/helpers/feature-contract.py'
        module = importlib.util.spec_from_file_location('fixture_feature_contract', helper)
        storage = importlib.util.module_from_spec(module)
        module.loader.exec_module(storage)
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        path = self.root / feature / 'spec.md'
        manifest = path.parent / 'feature.json'
        initial_manifest = manifest.read_bytes()
        metadata = self.base / 'clarifications.json'
        metadata.write_text('{"clarifications":{"schema_version":1,"markers":[]}}')
        args = Namespace(root=str(self.root), feature=feature, kind='spec', input=str(self.spec),
                         provider='claude', model='unknown', run_id='fixture', target='',
                         distilled=False, preserve_phase=False, clarifications=str(metadata))
        write = storage.Root.write

        def fail_manifest(root, target, data):
            write(root, target, data)
            if target == f'{feature}/feature.json':
                raise OSError('injected error after manifest rename')

        with patch.object(storage.Root, 'write', fail_manifest):
            with self.assertRaisesRegex(OSError, 'injected error'):
                storage.publish(args)
        self.assertFalse(path.exists())
        self.assertEqual(manifest.read_bytes(), initial_manifest)
        storage.publish(args)
        previous = path.read_bytes(), manifest.read_bytes()
        self.spec.write_text('# A replacement specification\n')
        with patch.object(storage.Root, 'write', fail_manifest):
            with self.assertRaisesRegex(OSError, 'injected error'):
                storage.publish(args)
        self.assertEqual((path.read_bytes(), manifest.read_bytes()), previous)
        self.assertEqual(list(path.parent.glob('.octopus-stage-*')), [])

        storage.os = SimpleNamespace(**vars(os))
        replace = storage.os.replace

        def fail_manifest_restore(source, target, **kwargs):
            if target == 'feature.json':
                raise PermissionError('injected manifest restore error')
            return replace(source, target, **kwargs)

        with patch.object(storage.Root, 'write', fail_manifest):
            with patch.object(storage.os, 'replace', fail_manifest_restore):
                with self.assertRaisesRegex(OSError, 'restore'):
                    storage.publish(args)

        self.assertEqual(path.read_bytes(), self.spec.read_bytes())
        recorded = json.loads(manifest.read_text())['artifacts']['spec']['digest']
        self.assertEqual(recorded, storage.digest(path.read_bytes()))
        self.assertCountEqual([backup.read_bytes() for backup in path.parent.glob('.octopus-stage-*')], previous)

    def test_spec_publication_without_hard_links_or_backup_cleanup(self):
        from argparse import Namespace

        helper = REPO / 'scripts/helpers/feature-contract.py'
        module = importlib.util.spec_from_file_location('fixture_feature_contract', helper)
        storage = importlib.util.module_from_spec(module)
        module.loader.exec_module(storage)
        storage.os = SimpleNamespace(**vars(os))
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        path = self.root / feature / 'spec.md'
        manifest = path.parent / 'feature.json'
        metadata = self.base / 'clarifications.json'
        metadata.write_text('{"clarifications":{"schema_version":1,"markers":[]}}')
        args = Namespace(root=str(self.root), feature=feature, kind='spec', input=str(self.spec),
                         provider='claude', model='unknown', run_id='fixture', target='',
                         distilled=False, preserve_phase=False, clarifications=str(metadata))
        storage.publish(args)
        previous_spec = b'# Existing specification\n' + b'x' * storage.MAX_BYTES
        previous_manifest = manifest.read_bytes()
        path.write_bytes(previous_spec)
        path.chmod(0o640)
        self.spec.write_text('# A replacement specification\n')
        write = storage.Root.write

        def fail_manifest(root, target, data):
            write(root, target, data)
            if target == f'{feature}/feature.json':
                raise OSError('injected error after manifest rename')

        with self.subTest('restore a large Spec without hard links'):
            with patch.object(storage.os, 'link', side_effect=OSError(errno.EOPNOTSUPP, 'no hard links')):
                with patch.object(storage.Root, 'write', fail_manifest):
                    with self.assertRaisesRegex(OSError, 'injected error'):
                        storage.publish(args)
            self.assertEqual(path.read_bytes(), previous_spec)
            self.assertEqual(path.stat().st_mode & 0o777, 0o640)
            self.assertEqual(manifest.read_bytes(), previous_manifest)
            self.assertEqual(list(path.parent.glob('.octopus-stage-*')), [])

        with self.subTest('replace a large Spec without hard links'):
            with patch.object(storage.os, 'link', side_effect=OSError(errno.EOPNOTSUPP, 'no hard links')):
                self.assertTrue(storage.publish(args)['published'])
            self.assertEqual(path.read_bytes(), self.spec.read_bytes())
        self.spec.write_text('# A second replacement specification\n')
        link, unlink = storage.os.link, storage.os.unlink
        backups = set()

        def record_backup(source, target, **kwargs):
            link(source, target, **kwargs)
            backups.add(target)

        def fail_cleanup(target, **kwargs):
            if target in backups:
                raise PermissionError('injected backup cleanup failure')
            return unlink(target, **kwargs)

        with self.subTest('backup cleanup refused'):
            with patch.object(storage.os, 'link', record_backup), patch.object(storage.os, 'unlink', fail_cleanup):
                self.assertTrue(storage.publish(args)['published'])
            self.assertEqual(path.read_bytes(), self.spec.read_bytes())
            recorded = json.loads(manifest.read_text())['artifacts']['spec']['digest']
            self.assertEqual(recorded, storage.digest(path.read_bytes()))

    def test_signal_during_spec_publication_respects_commit_point(self):
        feature = self.adapter('prepare', 'spec', 'export')['feature']
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'export', feature)
        path = self.root / feature / 'spec.md'
        manifest = path.parent / 'feature.json'
        previous = path.read_bytes(), manifest.read_bytes()
        metadata = self.base / 'clarifications.json'
        metadata.write_text('{"clarifications":{"schema_version":1,"markers":[]}}')
        self.spec.write_text('# A replacement specification\n')
        fixture = """
from argparse import Namespace
import importlib.util
import json
import os
import signal
import sys
from types import SimpleNamespace

helper, root, feature, draft, metadata, signame, target_name = sys.argv[1:]
module = importlib.util.spec_from_file_location('fixture_feature_contract', helper)
storage = importlib.util.module_from_spec(module)
module.loader.exec_module(storage)
write = storage.Root.write
storage.os = SimpleNamespace(**vars(os))
backups = set()

def record_backup(source, target, **kwargs):
    os.link(source, target, **kwargs)
    backups.add(target)

def interrupt_during_cleanup(target, **kwargs):
    os.unlink(target, **kwargs)
    if target in backups:
        os.kill(os.getpid(), getattr(signal, signame))

if target_name == 'backup-cleanup':
    storage.os.link = record_backup
    storage.os.unlink = interrupt_during_cleanup

def interrupt_after_write(root, target, data):
    write(root, target, data)
    if target == f'{feature}/{target_name}':
        os.kill(os.getpid(), getattr(signal, signame))

storage.Root.write = interrupt_after_write
print(json.dumps(storage.publish(Namespace(root=root, feature=feature, kind='spec', input=draft,
                          provider='claude', model='unknown', run_id='fixture', target='',
                          distilled=False, preserve_phase=False, clarifications=metadata))))
"""
        for signame in ('SIGINT', 'SIGTERM'):
            for target in ('spec.md', 'feature.json', 'backup-cleanup'):
                with self.subTest(signal=signame, target=target):
                    path.write_bytes(previous[0])
                    manifest.write_bytes(previous[1])
                    child = subprocess.run(
                        [sys.executable, '-B', '-c', fixture, str(REPO / 'scripts/helpers/feature-contract.py'),
                         str(self.root), feature, str(self.spec), str(metadata), signame, target],
                        env=self.env, capture_output=True, timeout=15,
                    )
                    if target == 'backup-cleanup':
                        self.assertEqual(child.returncode, 0, child.stderr)
                        self.assertTrue(json.loads(child.stdout)['published'])
                        self.assertEqual(path.read_bytes(), self.spec.read_bytes())
                        recorded = json.loads(manifest.read_text())['artifacts']['spec']['digest']
                        self.assertEqual(recorded, hashlib.sha256(path.read_bytes()).hexdigest())
                    else:
                        self.assertEqual(child.returncode, -getattr(signal, signame), child.stderr)
                        self.assertEqual((path.read_bytes(), manifest.read_bytes()), previous)
                    self.assertEqual(list(path.parent.glob('.octopus-stage-*')), [])

    def test_save_holds_feature_lock_through_challenge_publication(self):
        context = self.adapter('prepare', 'spec', 'export')
        feature = context['feature']
        challenge = self.base / 'challenge.md'
        challenge.write_text('[NEEDS CLARIFICATION: Which format should exports use?]\n')
        reached = self.base / 'reached'
        proceed = self.base / 'proceed'
        startup = self.base / 'pause-snapshot.sh'
        startup.write_text('''python3() {
    if [[ "$1" == */feature-clarifications.py && "${2:-}" == collect ]]; then
        touch "$REACHED"
        until [[ -e "$PROCEED" ]]; do sleep 0.05; done
    fi
    command python3 "$@"
}
''')
        env = dict(self.env, BASH_ENV=str(startup), REACHED=str(reached), PROCEED=str(proceed))
        command = ['/bin/bash', str(ADAPTER), 'save', 'spec', str(self.spec), 'claude',
                   'unknown', 'challenge-run', feature, str(challenge)]
        with subprocess.Popen(command, cwd=self.root, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True, start_new_session=True) as save:
            try:
                deadline = time.monotonic() + 10
                while not reached.exists() and save.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(reached.exists(), 'save did not reach clarification collection')
                directory = os.open(self.root / feature, os.O_RDONLY | os.O_DIRECTORY)
                try:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
                finally:
                    os.close(directory)
            finally:
                proceed.touch()
                try:
                    _, errors = save.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(save.pid, signal.SIGKILL)
                    save.communicate(timeout=5)
                    self.fail('save did not exit after collection was released')
        self.assertEqual(save.returncode, 0, errors)
        published = self.root / feature / 'spec.md'
        self.assertIn('Which format should exports use?', published.read_text())
        manifest = json.loads((published.parent / 'feature.json').read_text())
        self.assertEqual(manifest['artifacts']['spec']['run_id'], 'challenge-run')

    def test_task_specific_marker_blocks_before_spawn(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.spec.write_text(self.spec.read_text() + '\n```octopus-clarifications\n' + json.dumps([{
            'question': 'Which format?', 'kind': 'user_decision', 'category': 'acceptance', 'task_ids': ['T001'],
            'requirements': ['FR-001'], 'phases': ['develop'], 'blocking_phases': ['develop'],
            'blocking_reason': 'T001 cannot select the file format.'}]) + '\n```\n')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-3', context['feature'])
        script = '''source "$LIB"
feature_workflow_begin develop feature false
feature_workflow_refresh_clarifications
if feature_workflow_gate develop T001; then printf spawned > "$TRIPWIRE"; else printf deferred; fi
if feature_workflow_gate develop T002; then printf independent; fi
'''
        env = dict(self.env, LIB=str(LIB), OCTOPUS_FEATURE=context['feature'], TRIPWIRE=str(self.base / 'spawned'))
        p = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse((self.base / 'spawned').exists())
        self.assertIn('deferredindependent', p.stdout)

    def test_verified_policy_conflict_blocks_before_spawn(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-4', context['feature'])
        plan = self.root / context['feature'] / 'plan.md'
        plan.write_text('Remove the public API.\n')
        policy = json.loads(Path(context['policy_snapshot']).read_text())
        findings = [{'source': 'AGENTS.md', 'digest': policy['digest'], 'line_start': 1, 'line_end': 1,
                     'quote': 'Keep the public API stable.', 'plan_digest': hashlib.sha256(plan.read_bytes()).hexdigest(),
                     'plan_line_start': 1, 'plan_line_end': 1, 'plan_action': 'Remove the public API.'}]
        response = self.base / 'review.md'
        response.write_text('```octopus-policy-findings\n' + json.dumps(findings) + '\n```\n')
        script = 'source "$LIB"; feature_workflow_begin develop feature false; '
        script += 'if feature_workflow_gate develop "" "" "" "$(cat "$RESPONSE")"; then echo spawned; else echo blocked; fi'
        env = dict(self.env, LIB=str(LIB), RESPONSE=str(response), OCTOPUS_FEATURE=context['feature'])
        p = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), 'blocked')
        self.assertIn('Keep the public API stable.', p.stderr)
        self.assertIn('Remove the public API.', p.stderr)
        findings[0]['quote'] = 'Invented rule'
        response.write_text('```octopus-policy-findings\n' + json.dumps(findings) + '\n```\n')
        p = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(p.stdout.strip(), 'spawned')

    def test_invalid_findings_cannot_erase_a_blocking_policy_finding(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'overflow-run', context['feature'])
        plan = self.root / context['feature'] / 'plan.md'
        plan.write_text('Remove the public API.\n')
        policy = json.loads(Path(context['policy_snapshot']).read_text())
        finding = {'source': 'AGENTS.md', 'digest': policy['digest'], 'line_start': 1, 'line_end': 1,
                   'quote': 'Keep the public API stable.', 'plan_digest': hashlib.sha256(plan.read_bytes()).hexdigest(),
                   'plan_line_start': 1, 'plan_line_end': 1, 'plan_action': 'Remove the public API.'}
        response = self.base / 'review.md'
        env = dict(self.env, LIB=str(LIB), RESPONSE=str(response), OCTOPUS_FEATURE=context['feature'])
        for route in ('response', 'plan'):
            for number in ('1e999', '-1e999'):
                with self.subTest(route=route, number=number):
                    body = '[' + json.dumps(finding) + ', {"score": ' + number + '}]'
                    response.write_text('```octopus-policy-findings\n' + body + '\n```\n')
                    gate = 'feature_workflow_gate develop'
                    if route == 'response':
                        gate += ' "" "" "" "$(cat "$RESPONSE")"'
                    else:
                        plan.write_text('Remove the public API.\n' + response.read_text())
                    script = 'source "$LIB"; feature_workflow_begin develop feature false; '
                    script += f'if {gate}; then echo spawned; else echo blocked; fi'
                    result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                            capture_output=True, text=True, timeout=20)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), 'blocked', result.stderr)
                    self.assertIn('policy verification unavailable', result.stderr)

    def test_policy_response_blocks_legacy_plan_without_spec(self):
        plan = self.root / 'plan.md'
        plan.write_text('Remove the public API.\n')
        findings = [{'source': 'AGENTS.md',
                     'digest': hashlib.sha256((self.root / 'AGENTS.md').read_bytes()).hexdigest(),
                     'line_start': 1, 'line_end': 1, 'quote': 'Keep the public API stable.',
                     'plan_digest': hashlib.sha256(plan.read_bytes()).hexdigest(),
                     'plan_line_start': 1, 'plan_line_end': 1, 'plan_action': 'Remove the public API.'}]
        response = self.base / 'review.md'
        script = '''source "$LIB"
feature_workflow_begin develop feature false
test "$FEATURE_ACTIVE" = false || exit 8
if feature_workflow_preimplement; then echo preimplement-allowed; else echo preimplement-blocked; fi
if feature_workflow_gate develop "" "" "" "$(cat "$RESPONSE")"; then echo design-allowed; else echo design-blocked; fi
'''
        env = dict(self.env, LIB=str(LIB), RESPONSE=str(response))
        for quote, expected in [('Keep the public API stable.', 'blocked'), ('Invented rule', 'allowed')]:
            findings[0]['quote'] = quote
            response.write_text('```octopus-policy-findings\n' + json.dumps(findings) + '\n```\n')
            result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ['preimplement-allowed', 'design-' + expected])
            if expected == 'blocked':
                self.assertIn('AGENTS.md:1', result.stderr)
                self.assertIn('Keep the public API stable.', result.stderr)
        self.assertFalse((self.root / '.octopus-feature.json').exists())

    def test_actual_tangle_binds_alternate_plan_before_decomposition(self):
        plan = self.root / 'alternate-plan.md'
        plan.write_text('Remove the public API.\n')
        subprocess.run(['git', '-C', str(self.root), 'add', 'alternate-plan.md'], env=self.env, check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Fixture',
                        '-c', 'user.email=fixture@example.invalid', 'commit', '--amend', '--no-edit', '-q'],
                       env=self.env, check=True)
        finding = {'source': 'AGENTS.md',
                   'digest': hashlib.sha256((self.root / 'AGENTS.md').read_bytes()).hexdigest(),
                   'line_start': 1, 'line_end': 1, 'quote': 'Keep the public API stable.',
                   'plan_digest': hashlib.sha256(plan.read_bytes()).hexdigest(),
                   'plan_line_start': 1, 'plan_line_end': 1, 'plan_action': 'Remove the public API.'}
        response = self.base / 'design-response.md'
        tripwire = self.base / 'decomposition-started'
        script = '''source "$PLUGIN/scripts/lib/workflows.sh"
source "$LIB"
DRY_RUN=false; TMUX_MODE=false; SUPPORTS_PARALLEL_FILE_SAFETY=false; MAGENTA=; CYAN=; NC=
log(){ :; }; octopus_phase_banner(){ :; }
review_kill_process_tree_frozen(){ :; }; review_kill_descendants_frozen(){ :; }
tangle_clean_baseline_guard_enabled(){ return 1; }
display_workflow_cost_estimate(){ return 0; }; reset_provider_lockouts(){ :; }
tangle_file_digest(){ shasum -a256 "$1" | cut -d ' ' -f1; }
design_review_ceremony(){
    [[ "$1" == *'Remove the public API.'* ]] || return 90
    printf -v "$3" '%s' "$(cat "$RESPONSE")"
}
tangle_run_decomposition_fallbacks(){ printf started > "$TRIPWIRE"; return 77; }
tangle_decomposition_json_contract_guidance(){ :; }
tangle_decompose_agent=fixture; tangle_decompose_fallback_agent=fixture
feature_workflow_begin develop feature false
_tangle_develop_in_workspace alternate-plan.md '' fixture-run ''
echo TANGLE_RC=$?
'''
        env = dict(self.env, LIB=str(LIB), PLUGIN=str(REPO), PROJECT_ROOT=str(self.root),
                   RESPONSE=str(response), TRIPWIRE=str(tripwire), RESULTS_DIR=str(self.base / 'results'))
        for quote, blocked in [('Keep the public API stable.', True), ('Invented rule', False)]:
            finding['quote'] = quote
            response.write_text('```octopus-policy-findings\n' + json.dumps([finding]) + '\n```\n')
            result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(tripwire.exists(), not blocked, result.stderr)
            if blocked:
                self.assertIn('TANGLE_RC=1', result.stdout)
                self.assertIn('AGENTS.md:1', result.stderr)
        self.assertFalse((self.root / 'plan.md').exists())

    def test_absolute_plan_snapshot_stays_confined(self):
        plan = self.root / 'alternate-plan.md'
        plan.write_text('Accepted plan.\n')
        outside = self.base / 'outside.md'
        outside.write_text('Outside sentinel.\n')
        (self.root / 'linked.md').symlink_to(outside)
        for path, accepted in [(plan, True), (outside, False), (self.root / 'linked.md', False),
                               (self.root / '../outside.md', False),
                               (str(self.root) + '/nested/../alternate-plan.md', False)]:
            result = subprocess.run(['python3', str(REPO / 'scripts/helpers/feature-workflow.py'),
                                     'snapshot', '--root', str(self.root), '--path', str(path)],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0 if accepted else 2, result.stderr)
            self.assertNotIn('Outside sentinel.', result.stdout + result.stderr)
            if accepted:
                self.assertEqual(result.stdout, plan.read_text())

    def outside_plan_finding(self, plan):
        return {'source': 'AGENTS.md',
                'digest': hashlib.sha256((self.root / 'AGENTS.md').read_bytes()).hexdigest(),
                'line_start': 1, 'line_end': 1, 'quote': 'Keep the public API stable.',
                'plan_digest': hashlib.sha256(plan.read_bytes()).hexdigest(),
                'plan_line_start': 1, 'plan_line_end': 1, 'plan_action': 'Remove the public API.'}

    def test_gate_binds_referenced_plan_outside_root(self):
        plans = self.base / 'session-plans'
        plans.mkdir()
        plan = plans / '-lane-plan.md'
        plan.write_text('Remove the public API.\n')
        finding = self.outside_plan_finding(plan)
        response = self.base / 'review.md'
        script = 'source "$LIB"; source "$TESTING_LIB"; feature_workflow_begin develop feature false; '
        script += 'if feature_workflow_gate develop "" "$PLAN" "$PLAN_DIGEST" "$(cat "$RESPONSE")"; then echo spawned; else echo blocked; fi'
        env = dict(self.env, LIB=str(LIB), TESTING_LIB=str(LIB.with_name('testing.sh')),
                   RESPONSE=str(response), PLAN=str(plan), PLAN_DIGEST=finding['plan_digest'])
        for quote, expected in [('Keep the public API stable.', 'blocked'), ('Invented rule', 'spawned')]:
            with self.subTest(quote=quote):
                finding['quote'] = quote
                response.write_text('```octopus-policy-findings\n' + json.dumps([finding]) + '\n```\n')
                result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                        capture_output=True, text=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected, result.stderr)
                self.assertNotIn('policy verification unavailable', result.stderr)
                if expected == 'blocked':
                    self.assertIn('AGENTS.md:1', result.stderr)

    def test_gate_keeps_escaping_plan_paths_confined(self):
        outside = self.base / 'outside.md'
        outside.write_text('Outside sentinel.\n')
        (self.root / 'linked.md').symlink_to(outside)
        script = 'source "$LIB"; feature_workflow_begin develop feature false; '
        script += 'if feature_workflow_gate develop "" "$PLAN"; then echo spawned; else echo blocked; fi'
        for plan in (str(self.root) + '/../outside.md', str(self.root / 'linked.md'), 'linked.md'):
            with self.subTest(plan=plan):
                env = dict(self.env, LIB=str(LIB), PLAN=plan)
                result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                        capture_output=True, text=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), 'blocked', result.stderr)
                self.assertIn('cannot be read inside ' + str(self.root), result.stderr)
                self.assertNotIn('Outside sentinel.', result.stdout + result.stderr)

    def test_gate_does_not_admit_an_unreviewed_external_fallback(self):
        fallback = self.base / 'grasp.md'
        fallback.write_text('Unreviewed external context.\n')
        script = 'source "$LIB"; feature_workflow_begin develop feature false; '
        script += 'feature_workflow_gate develop "" "$PLAN"'
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                env=dict(self.env, LIB=str(LIB), PLAN=str(fallback)),
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('cannot be read inside ' + str(self.root), result.stderr)

    def test_develop_gates_ignore_shared_findings_from_an_older_review(self):
        default_plan = self.root / 'plan.md'
        default_plan.write_text('Remove the public API.\n')
        alternate = self.base / 'alternate.md'
        alternate.write_text('Document the public API.\n')
        findings = self.base / 'legacy.json'
        findings.write_text(json.dumps([self.outside_plan_finding(default_plan)]))
        script = '''source "$LIB"
source "$TESTING_LIB"
feature_workflow_begin develop feature false
cp "$LEGACY_FINDINGS" "$FEATURE_RUNTIME_DIR/policy-findings.json" || exit 1
feature_workflow_preimplement && echo preimplement-allowed
feature_workflow_gate develop "" "$ALTERNATE" "$ALTERNATE_DIGEST" "" && echo review-allowed
feature_workflow_gate develop T001 && echo task-allowed
cmp "$LEGACY_FINDINGS" "$FEATURE_RUNTIME_DIR/policy-findings.json"
'''
        env = dict(self.env, LIB=str(LIB), TESTING_LIB=str(LIB.with_name('testing.sh')),
                   LEGACY_FINDINGS=str(findings), ALTERNATE=str(alternate),
                   ALTERNATE_DIGEST=hashlib.sha256(alternate.read_bytes()).hexdigest())
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env,
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ['preimplement-allowed', 'review-allowed', 'task-allowed'],
                         result.stderr)

    def test_actual_tangle_binds_reviewed_plan(self):
        plans = self.base / 'session-plans'
        plan = plans / 'lane-plan.md'
        grasp = self.root / 'grasp.md'
        results = self.base / 'results'
        generated_grasp = results / 'grasp-consensus-fixture.md'
        linked_grasp = results / 'grasp-consensus-linked.md'
        script = '''source "$PLUGIN/scripts/lib/workflows.sh"
source "$PLUGIN/scripts/lib/quality.sh"
source "$LIB"
DRY_RUN=false; TMUX_MODE=false; SUPPORTS_PARALLEL_FILE_SAFETY=false; MAGENTA=; CYAN=; NC=
log(){ :; }; octopus_phase_banner(){ :; }
review_kill_process_tree_frozen(){ :; }; review_kill_descendants_frozen(){ :; }
tangle_clean_baseline_guard_enabled(){ return 1; }
display_workflow_cost_estimate(){ return 0; }; reset_provider_lockouts(){ :; }
tangle_file_digest(){ shasum -a256 "$1" | cut -d ' ' -f1; }
design_review_ceremony(){
    [[ "$PLAN_UPDATE" != skip-review ]] || return 0
    [[ "$1 $2" == *'Remove the public API.'* ]] || return 90
    [[ "$1 $2" != *"Plan SHA256: $EXPECTED_DIGEST"* ]] || echo REVIEW_PROMPT_BOUND
    [[ "$4" == *'1: Keep the public API stable.'* && "$4" == *"Plan SHA256: $EXPECTED_DIGEST"* ]] || return 91
    [[ "$PLAN_UPDATE" != fail-review ]] || return 1
    local canonical
    canonical="$(design_review_materialize_synthesis "$(cat "$RESPONSE")")" || return 92
    printf -v "$3" '%s' "$canonical"
    case "$PLAN_UPDATE" in
        edit) printf '\\nAdditional notes.\\n' >> "$PLAN" ;;
        remove) rm "$PLAN" ;;
    esac
}
tangle_run_decomposition_fallbacks(){ printf started > "$TRIPWIRE"; return 77; }
tangle_decomposition_json_contract_guidance(){ :; }
tangle_decompose_agent=fixture; tangle_decompose_fallback_agent=fixture
feature_workflow_begin develop feature false
printf '%s\n' '[{"source":"other-run"}]' > "$FEATURE_RUNTIME_DIR/policy-findings.json"
if [[ "$EMBRACE_GRASP" == true ]]; then
    OCTOPUS_TANGLE_RUN_WORKTREE=false tangle_develop "$TANGLE_PROMPT" "$GRASP_REF" "$RESULTS_DIR"
else
    _tangle_develop_in_workspace "$TANGLE_PROMPT" "$GRASP_REF" fixture-run ''
fi
echo TANGLE_RC=$?
printf 'Shared findings: '
cat "$FEATURE_RUNTIME_DIR/policy-findings.json"
'''
        cases = (
            (str(plan), 'Keep the public API stable.', '', 'AGENTS.md:1'),
            (str(plan), 'Invented rule', '', ''),
            (str(plan), '', 'edit', 'plan changed during design review'),
            (str(plan), '', 'remove', 'cannot be read inside'),
            (str(plan), '', 'skip-review', 'requires a completed design review'),
            (str(plan), '', 'truncate', 'exceeds the design review input limit'),
            ('../session-plans/lane-plan.md', '', '', 'plan reference resolves outside'),
            ('linked-plans/lane-plan.md', '', '', 'plan reference resolves outside'),
            (f'{self.root}/../session-plans/lane-plan.md', '', '', 'plan reference resolves outside'),
            ('', 'Keep the public API stable.', '', 'AGENTS.md:1'),
            ('', 'Invented rule', '', ''),
            ('', '', 'fail-review', 'design review failed; deferring implementation'),
            ('', '', 'skip-review', ''),
            ('', 'Keep the public API stable.', 'full-grasp', 'AGENTS.md:1'),
            ('', '', 'edit', 'plan changed during design review'),
            ('', '', 'remove', 'cannot be read inside'),
        )
        responses = [('json', *case) for case in cases] + [
            ('markdown', str(plan), 'Keep the public API stable.', '', 'AGENTS.md:1'),
            ('markdown', str(plan), 'Invented rule', '', ''),
        ]
        responses = [(*case, grasp, False) for case in responses] + [
            ('json', '', 'Keep the public API stable.', '', 'AGENTS.md:1', generated_grasp, True),
            ('json', '', '', '', '', generated_grasp, True),
            ('json', '', '', 'edit', 'plan changed during design review', generated_grasp, True),
            ('json', '', '', 'remove', 'cannot be read inside', generated_grasp, True),
            ('json', '', '', 'outside', 'cannot be read inside', generated_grasp, False),
            ('json', '', '', 'outside', 'cannot be read inside', plans / generated_grasp.name, True),
            ('json', '', '', 'outside', 'cannot be read inside', linked_grasp, True),
        ]
        plan_limits = {'truncate': '8', 'full-grasp': '8'}

        def develop(case):
            response_format, plan_ref, quote, plan_update, _, grasp_ref, embrace_grasp = case
            with tempfile.TemporaryDirectory(dir=self.base) as directory:
                # Each invocation may rewrite or remove its plan and publish
                # review state. Keep those writes inside this case's fixture.
                base = Path(directory)
                root, home = base / 'repo', base / 'home'
                shutil.copytree(self.root, root)
                home.mkdir()
                session_plans, result_dir = base / plans.name, base / results.name
                session_plans.mkdir()
                result_dir.mkdir()
                (result_dir / linked_grasp.name).symlink_to(root / grasp.name)
                (root / 'linked-plans').symlink_to(session_plans, target_is_directory=True)
                source_plan = session_plans / plan.name
                source_plan.write_text('Remove the public API.\n')
                selected = source_plan if plan_ref else base / grasp_ref.relative_to(self.base)
                selected.write_text('Remove the public API.\n')
                finding = self.outside_plan_finding(source_plan)
                finding['quote'] = quote
                findings = [finding] if quote else []
                response, tripwire = base / 'design-response.md', base / 'decomposition-started'
                payloads = {
                    'json': json.dumps(dict(schema_version=1, conflicts=[], gaps=[], resolution='Review complete.',
                                            risks=[], decisions=[], policy_findings=findings)),
                    'markdown': 'CONFLICTS: The reviewers differ on how to migrate downstream callers.\n'
                                'GAPS: Compatibility coverage needs a representative caller fixture.\n'
                                'RESOLUTION: Verify the public interface before continuing with implementation.\n\n'
                                '```octopus-policy-findings\n' + json.dumps(findings) + '\n```\n',
                }
                response.write_text(payloads[response_format])
                reference = plan_ref.replace(str(self.base), str(base), 1)
                env = dict(self.env, HOME=str(home), OCTOPUS_PROJECT_DIR=str(root),
                           CLAUDE_OCTOPUS_WORKSPACE=str(base / 'runtime'), LIB=str(LIB), PLUGIN=str(REPO),
                           PROJECT_ROOT=str(root), RESPONSE=str(response), TRIPWIRE=str(tripwire),
                           RESULTS_DIR=str(result_dir), EXPECTED_DIGEST=finding['plan_digest'],
                           PLAN=str(selected), PLAN_UPDATE=plan_update,
                           OCTOPUS_PLAN_INJECT_MAX_BYTES=plan_limits.get(plan_update, '40000'),
                           TANGLE_PROMPT=f'Implement plan:{reference}' if reference else 'Implement',
                           GRASP_REF='' if reference else str(selected), EMBRACE_GRASP=str(embrace_grasp).lower())
                with COMMAND_SLOTS:
                    result = subprocess.run(['/bin/bash', '-c', script], cwd=root, env=env,
                                            capture_output=True, text=True, timeout=30)
                return result, tripwire.exists()

        with ThreadPoolExecutor(max_workers=WORKERS) as pool:
            futures = [pool.submit(develop, case) for case in responses]
            for case, future in zip(responses, futures):
                response_format, plan_ref, quote, plan_update, diagnostic, grasp_ref, embrace_grasp = case
                with self.subTest(response_format=response_format, plan_ref=plan_ref, quote=quote,
                                  plan_update=plan_update, grasp=grasp_ref, embrace=embrace_grasp):
                    result, decomposition_started = future.result()
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('Shared findings: [{"source":"other-run"}]', result.stdout)
                    self.assertEqual(decomposition_started, not diagnostic, result.stderr)
                    completed_review = plan_ref in ('', str(plan)) and plan_update not in ('skip-review', 'truncate', 'outside')
                    self.assertEqual('REVIEW_PROMPT_BOUND' in result.stdout, completed_review, result.stderr)
                    if diagnostic:
                        self.assertIn('TANGLE_RC=1', result.stdout)
                        self.assertIn(diagnostic, result.stderr)
                    else:
                        self.assertNotIn('policy verification unavailable', result.stderr)

    def test_legacy_import_persists_identity_before_parsing_tasks(self):
        (self.root / 'spec.md').write_text(self.spec.read_text())
        (self.root / 'tasks.md').write_text('- [ ] T001 [P] [FR-001] Implement `src/export.py`\n')
        script = '''source "$LIB"
for round in 1 2; do
    feature_workflow_begin develop feature false
    jq -c --arg feature "$FEATURE_ID" '{feature:$feature,contract:.feature_id,identity:.tasks[0].identity}' "$FEATURE_TASK_CONTRACT"
done
'''
        for policy_present in [True, False]:
            if not policy_present:
                (self.root / 'AGENTS.md').unlink()
                (self.root / '.octopus-feature.json').unlink()
            result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root,
                                    env=dict(self.env, LIB=str(LIB)), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            first, second = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertEqual(first, second)
            self.assertEqual(first['feature'], first['contract'])
            self.assertTrue(first['identity'])
            manifest = json.loads((self.root / '.octopus-feature.json').read_text())
            self.assertEqual(manifest['feature_id'], first['feature'])

    def test_custom_filename_resumes_and_runtime_drafts_stay_private(self):
        context = self.adapter('prepare', 'spec', 'export', 'design.md')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-5', 'design.md')
        self.assertTrue((self.root / 'design.md').exists())
        self.assertFalse((self.root / 'spec.md').exists())
        command = ['python3', str(REPO / 'scripts/helpers/feature-contract.py'), 'resume', '--root', str(self.root), '--explicit', 'design.md']
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)['artifacts']['spec']['path'], 'design.md')
        self.assertFalse((self.root / 'specs').exists())
        self.assertNotIn(str(self.home), (self.root / '.octopus-feature.json').read_text())

    def run_resume_at_prompt(self, target, *args, remove_spec=False):
        script = r'''source "$LIB"
grasp_define() {
    local provider_prompt
    printf 'BOUND=%s\n' "$FEATURE_SPEC_PATH"
    if [[ "${REMOVE_RESUMED_SPEC:-}" == 1 ]]; then
        rm -- "$FEATURE_SOURCE_ROOT/$FEATURE_SPEC_PATH"
    fi
    provider_prompt="$(feature_workflow_prompt define "$1")" || return 1
    printf '%s' "$provider_prompt"
}
tangle_develop() {
    printf 'PLAN=%s\n' "${2:-}"
}
feature_workflow_resume_command "$@"
printf 'TRANSCRIPT=%s\n' "$1"
'''
        env = dict(self.env, LIB=str(LIB), REMOVE_RESUMED_SPEC='1' if remove_spec else '0')
        return subprocess.run(['/bin/bash', '-e', '-c', script, 'resume', target, *args],
                              cwd=self.root, env=env, capture_output=True, text=True)

    def test_resume_dispatch_keeps_the_recovered_spec_path(self):
        feature = 'specs/001-export'
        custom = f'{feature}/design.md'
        self.adapter('prepare', 'spec', 'export', custom)
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-resume', custom)
        (self.root / feature / 'spec.md').write_text('# Unselected default spec\n')
        for target in (feature, custom, str(self.root / custom)):
            with self.subTest(target=target):
                result = self.run_resume_at_prompt(target)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'BOUND={custom}\n', result.stdout)
                self.assertIn('Test portable intent.', result.stdout)
                self.assertNotIn('Unselected default spec', result.stdout)
        for target, expected in ((f'{feature}/missing.md', 1), ('abc123', 0)):
            with self.subTest(target=target):
                result = self.run_resume_at_prompt(target)
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertNotIn('BOUND=', result.stdout)
                self.assertEqual(f'TRANSCRIPT={target}' in result.stdout, expected == 0)
        for followup in ('', 'Notes about [Octopus bound feature context]'):
            with self.subTest(followup=followup):
                (self.root / custom).write_text(self.spec.read_text())
                result = self.run_resume_at_prompt(custom, followup, remove_spec=True)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(f'BOUND={custom}\n', result.stdout)
                self.assertNotIn('[Octopus bound feature context]', result.stdout)

    def test_resume_uses_checkout_state_from_a_subdirectory(self):
        feature = 'specs/001-export'
        spec_path = f'{feature}/spec.md'
        (self.root / feature).mkdir(parents=True)
        (self.root / spec_path).write_text(self.spec.read_text())
        nested = self.root / 'nested'
        nested.mkdir()
        workspace = self.home / 'runtime'
        bin_dir = self.base / 'bin'
        bin_dir.mkdir()
        claude = bin_dir / 'claude'
        claude.write_text(r'''#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = --version ] || exit 1
printf '%s\\n' '2.1.284 (Claude Code)'
''')
        claude.chmod(0o755)
        env = dict(self.env, OCTOPUS_SKIP_PROVIDER_PROBES='true', OCTOPUS_REMOTE_SESSION='true',
                   CLAUDE_PLUGIN_ROOT=str(REPO), CLAUDE_PLUGIN_DATA=str(workspace),
                   PATH=os.pathsep.join((str(bin_dir), self.env.get('PATH', os.defpath))))
        for marker in ('DROID_PLUGIN_ROOT', 'CODEX_THREAD_ID', 'CODEX_SESSION_ID',
                       'CODEX_SANDBOX', 'CODEX_PLUGIN_ROOT'):
            env.pop(marker, None)
        env.pop('OCTOPUS_PROJECT_DIR')
        expected_id = hashlib.sha256(f'|{self.root}'.encode()).hexdigest()
        # Git can skip a nested checkout with a HEAD and no object database.
        # Refuse that fallback before selecting either checkout's host state.
        partial_git = nested / '.git'
        partial_git.mkdir()
        head = partial_git / 'HEAD'
        head.write_text('ref: refs/heads/main\n')
        git_root = subprocess.check_output(['git', 'rev-parse', '--show-toplevel'],
                                           cwd=nested, env=env, text=True).strip()
        self.assertEqual(Path(git_root), self.root)
        for args in ((feature,), ('--dir', str(nested), feature)):
            with self.subTest(incomplete_metadata=args):
                cwd = nested if len(args) == 1 else self.root
                result = subprocess.run(['/bin/bash', str(REPO / 'scripts/orchestrate.sh'),
                                         '--dry-run', *args[:-1], 'agent-resume', args[-1]],
                                        cwd=cwd, env=env, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn('Git did not select the checkout', result.stderr)
                self.assertNotIn('Recovered repository feature context', result.stdout)
                self.assertEqual(list((workspace / 'projects').glob('*/state.json')), [])
        head.unlink()
        partial_git.rmdir()

        for target in (feature, spec_path, str(self.root / spec_path)):
            with self.subTest(target=target):
                result = subprocess.run(['/bin/bash', str(REPO / 'scripts/orchestrate.sh'),
                                         '--dry-run', 'agent-resume', target], cwd=nested,
                                        env=env, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'Would grasp: Plan the existing repository specification in {spec_path}.',
                              result.stdout + result.stderr)
                self.assertEqual(list((workspace / 'projects').glob('*/state.json')),
                                 [workspace / 'projects' / expected_id / 'state.json'])

    def test_normal_prompt_loads_artifacts_from_the_bound_feature(self):
        script = '''source "$LIB"
PROJECT_ROOT="$OCTOPUS_PROJECT_DIR"
feature_workflow_begin ink 'Review feature' false
feature_workflow_prompt ink 'Review the plan.'
'''
        for feature in ('specs/001-export', ''):
            with self.subTest(feature=feature):
                prefix = f'{feature}/' if feature else ''
                (self.root / feature).mkdir(parents=True, exist_ok=True)
                (self.root / f'{prefix}spec.md').write_text('Saved specification.\n')
                (self.root / f'{prefix}plan.md').write_text('Saved plan for review.\n')
                selected = f'{prefix}alternate.md'
                (self.root / selected).write_text('Alternate specification.\n')
                result = subprocess.run(['/bin/bash', '-e', '-c', script], cwd=self.root,
                                        env=dict(self.env, LIB=str(LIB), OCTOPUS_FEATURE=selected),
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'Artifact plan path: {prefix}plan.md', result.stdout)
                self.assertIn('Saved plan for review.', result.stdout)

    def test_resume_uses_non_markdown_specs_registered_in_the_manifest(self):
        helper = REPO / 'scripts/helpers/feature-contract.py'
        for feature in ('specs/001-export', ''):
            with self.subTest(feature=feature):
                target = (f'{feature}/' if feature else '') + 'design notes.txt'
                alternate = (self.root / target).with_name('unregistered.txt')
                subprocess.run(['python3', str(helper), 'publish', '--root', str(self.root),
                                '--feature', feature, '--kind', 'spec', '--target', target,
                                '--input', str(self.spec), '--run-id', 'text-resume'],
                               capture_output=True, text=True, check=True)
                alternate.write_text(self.spec.read_text())
                result = self.run_resume_at_prompt(str(self.root / target), 'Keep the saved scope.')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f'BOUND={target}\n', result.stdout)
                self.assertIn('Test portable intent.', result.stdout)
                self.assertIn('Keep the saved scope.', result.stdout)
                rejected = self.run_resume_at_prompt(str(alternate))
                self.assertEqual(rejected.returncode, 1, rejected.stdout)
                self.assertNotIn('BOUND=', rejected.stdout)

    def test_resume_dispatch_uses_the_saved_plan_path(self):
        feature = 'specs/001-export'
        spec_path = f'{feature}/spec.md'
        plan_path = f'{feature}/implementation plan.md'
        self.adapter('prepare', 'spec', 'export', spec_path)
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'resume-plan', spec_path)
        plan = self.base / 'plan.md'
        plan.write_text('# Plan\nImplement FR-001.\n')
        subprocess.run(['python3', str(REPO / 'scripts/helpers/feature-contract.py'),
                        'publish', '--root', str(self.root), '--feature', feature,
                        '--kind', 'plan', '--target', plan_path,
                        '--input', str(plan), '--run-id', 'resume-plan'],
                       capture_output=True, text=True, check=True)
        (self.root / feature / 'plan.md').write_text('# Unselected default plan\n')

        result = self.run_resume_at_prompt(spec_path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f'PLAN={self.root / plan_path}\n', result.stdout)

    def test_explicit_spec_path_in_new_directory_persists_identity_at_prepare(self):
        target = '.tasks/_session/export/spec.md'
        prepared = subprocess.run(['/bin/bash', str(ADAPTER), 'prepare', 'spec', 'export', target],
                                  cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(prepared.returncode, 0, prepared.stderr)
        self.assertNotIn('persistent task identity unavailable', prepared.stderr)
        context = json.loads(prepared.stdout.splitlines()[-1])
        self.assertEqual(context['feature'], '.tasks/_session/export')
        self.assertEqual(context['spec_path'], target)
        manifest_path = self.root / '.tasks/_session/export/feature.json'
        manifest = json.loads(manifest_path.read_text())
        self.assertEqual(manifest['feature_id'], context['feature_id'])
        self.assertEqual(manifest['policy']['source'], 'AGENTS.md')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-explicit', target)
        self.assertTrue((self.root / target).exists())
        self.assertEqual(json.loads(manifest_path.read_text())['feature_id'], context['feature_id'])
        self.assertFalse((self.root / 'specs').exists())
        self.adapter('prepare', 'plan', 'export', '.tasks/_session/other/spec.md')
        self.assertFalse((self.root / '.tasks/_session/other').exists())
        outside = self.base / 'outside'
        outside.mkdir()
        (self.root / 'linked').symlink_to(outside)
        self.adapter('prepare', 'spec', 'export', 'linked/escape/spec.md')
        self.assertEqual(list(outside.iterdir()), [])

    def test_accepted_plan_emits_and_reconciles_portable_tasks(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-6', context['feature'])
        task = {'id': 'T001', 'kind': 'coding', 'title': 'Export data', 'requirements': ['FR-001'],
                'files': [], 'reads': [], 'creates': ['src/export.py'], 'dependencies': [],
                'parallel_hint': True, 'status': 'pending'}
        contract = {'schema_version': 1, 'feature_id': context['feature_id'], 'tasks': [task]}
        plan = self.base / 'plan.md'
        plan.write_text('# Plan\nImplement FR-001.\n```octopus-tasks\n' + json.dumps(contract) + '\n```\n')
        self.adapter('save', 'plan', str(plan), 'claude', 'sonnet-5.5', 'run-6-plan', context['feature'])
        feature = self.root / context['feature']
        manifest = json.loads((feature / 'feature.json').read_text())
        saved = manifest['task_history']['tasks'][0]
        self.assertEqual(saved['id'], 'T001')
        self.assertIn('```octopus-tasks', (feature / 'tasks.md').read_text())
        saved['title'] = 'Export the requested data'
        contract['tasks'] = [saved]
        plan.write_text('# Replan\n```octopus-tasks\n' + json.dumps(contract) + '\n```\n')
        self.adapter('save', 'plan', str(plan), 'claude', 'sonnet-5.5', 'run-6-replan', context['feature'])
        current = json.loads((feature / 'feature.json').read_text())['task_history']['tasks'][0]
        self.assertEqual(current['identity'], saved['identity'])
        self.assertEqual(current['id'], 'T001')


    def test_host_preimplementation_persists_only_portable_analysis(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-analysis', context['feature'])
        self.adapter('boundary', 'develop', context['feature'])
        manifest_path = self.root / context['feature'] / 'feature.json'
        first = json.loads(manifest_path.read_text())['analysis']
        self.assertEqual(first['attempts'], 0)
        self.assertIn(first['status'], ('clean', 'skipped'))
        self.assertNotIn(str(self.base), manifest_path.read_text())
        self.assertNotIn('raw_path', manifest_path.read_text())
        self.adapter('boundary', 'develop', context['feature'])
        second = json.loads(manifest_path.read_text())['analysis']
        self.assertEqual(first['analysis_digest'], second['analysis_digest'])
        self.assertEqual(first['status'], second['status'])

    def test_completion_publication_preserves_contract_and_excludes_runtime_authority(self):
        context = self.adapter('prepare', 'spec', 'export')
        self.adapter('save', 'spec', str(self.spec), 'claude', 'unknown', 'run-7', context['feature'])
        task = {'id': 'T001', 'kind': 'coding', 'title': 'Export data', 'requirements': ['FR-001'],
                'files': [], 'reads': [], 'creates': ['src/export.py'], 'dependencies': [], 'parallel_hint': True}
        plan = self.base / 'plan.md'
        plan.write_text('```octopus-tasks\n' + json.dumps({'schema_version': 1, 'feature_id': context['feature_id'], 'tasks': [task]}) + '\n```\n')
        self.adapter('save', 'plan', str(plan), 'claude', 'unknown', 'run-7-plan', context['feature'])
        subprocess.run(['git', '-C', str(self.root), 'add', '.'], env=self.env, check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Fixture',
                        '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'baseline'],
                       env=self.env, check=True)
        manifest = json.loads((self.root / context['feature'] / 'feature.json').read_text())
        contract = manifest['task_history']
        task = contract['tasks'][0]
        raw = {'schema_version': 1, 'contract_digest': contract['contract_digest'], 'tasks': [{
            'id': task['id'], 'identity': task['identity'], 'status': 'completed', 'contract_digest': contract['contract_digest'],
            'parent_verified': True, 'evidence': 'run:wave-1', 'write_evidence': {
                'execution_root_digest': 'private-runtime-authority', 'launch_snapshot': 'private-snapshot',
                'paths': {'src/export.py': {'type': 'file', 'mode': 420, 'digest': 'sha256:' + 'a' * 64}}}}]}
        completed = self.base / 'completion.json'
        completed.write_text(json.dumps(raw))
        script = 'source "$LIB"; feature_workflow_begin develop feature false; feature_workflow_tasks_completed "$COMPLETION"'
        env = dict(self.env, LIB=str(LIB), OCTOPUS_FEATURE=context['feature'], COMPLETION=str(completed))
        result = subprocess.run(['/bin/bash', '-c', script], cwd=self.root, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        portable = (self.root / context['feature'] / 'feature.json').read_text()
        self.assertNotIn('parent_verified', portable)
        self.assertNotIn('private-runtime-authority', portable)
        history = json.loads(portable)['task_completion']
        self.assertEqual(json.loads(portable)['phase'], 'verify')
        self.assertEqual(history['tasks'][0]['evidence']['files'][0]['relativepath'], 'src/export.py')
        self.assertEqual(history['tasks'][0]['evidence']['run_id'], 'wave-1')
        document = (self.root / context['feature'] / 'tasks.md').read_text()
        self.assertIn('- [x] T001', document)
        parsed = subprocess.run(['python3', str(REPO / 'scripts/helpers/feature-tasks.py'), 'parse', '--tasks', str(self.root / context['feature'] / 'tasks.md'), '--feature-id', context['feature_id']], capture_output=True, text=True)
        self.assertEqual(parsed.returncode, 0, parsed.stderr)
        self.assertEqual(json.loads(parsed.stdout)['contract_digest'], contract['contract_digest'])


class CaseResult(unittest.TestResult):
    """Record unittest callbacks for ordered replay on the runner thread."""

    def __init__(self):
        super().__init__()
        self.events = []

    def addSuccess(self, *args):
        self.events.append(('addSuccess', args))

    def addError(self, *args):
        self.events.append(('addError', args))

    def addFailure(self, *args):
        self.events.append(('addFailure', args))

    def addSkip(self, *args):
        self.events.append(('addSkip', args))

    def addExpectedFailure(self, *args):
        self.events.append(('addExpectedFailure', args))

    def addUnexpectedSuccess(self, *args):
        self.events.append(('addUnexpectedSuccess', args))

    def addSubTest(self, test, subtest, error):
        if error is not None:
            self.events.append(('addSubTest', (test, subtest, error)))


def run_case(test):
    worker = threading.current_thread().name
    try:
        os.write(sys.stderr.fileno(), f'[{worker}] ▶ {test.id()}\n'.encode())
    except OSError:
        pass
    recorded = CaseResult()
    # Matrix methods reserve slots for their subprocesses individually.
    lease = nullcontext() if test._testMethodName in PARALLEL_MATRICES else COMMAND_SLOTS
    with lease:
        test(recorded)
    return recorded.events


def cases_in(suite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from cases_in(item)
        else:
            yield item


class ParallelWorkflowSuite(unittest.TestSuite):
    def run(self, result, debug=False):
        cases = list(cases_in(self))
        if not cases:
            return result
        try:
            setUpModule()
            # This case delivers an actual TERM to its adapter shell.
            completed = {index: run_case(test) for index, test in enumerate(cases)
                         if test._testMethodName == SIGNAL_CASE}
            with ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix='worker') as pool:
                parallel = {index: pool.submit(run_case, test)
                            for index, test in enumerate(cases) if index not in completed}
            for index, test in enumerate(cases):
                events = completed[index] if index in completed else parallel[index].result()
                result.startTest(test)
                for name, args in events:
                    getattr(result, name)(*args)
                result.stopTest(test)
        finally:
            unittest.doModuleCleanups()
        return result


class WorkflowRunner(unittest.TextTestRunner):
    def run(self, test):
        # These unittest options require process-global buffering or a
        # synchronous stop after the first failed case.
        if not self.buffer and not self.failfast:
            test = ParallelWorkflowSuite([test])
        return super().run(test)


if __name__ == '__main__':
    if sys.argv[1:2] == ['--fixture-child']:
        del sys.argv[1]
        unittest.main(testRunner=WorkflowRunner)
    else:
        os.execv(sys.executable, [sys.executable, '-S', '-B', str(SUPERVISOR),
                                  sys.executable, '-S', '-B', __file__, '--fixture-child', *sys.argv[1:]])
