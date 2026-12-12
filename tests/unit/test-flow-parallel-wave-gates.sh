#!/usr/bin/env bash
# Execute the shipped wave monitor with inert workers, never live providers.
set -euo pipefail
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Parallel wave success gates"
test_case "invalid plans stop launch and unsuccessful prerequisites stop dependent waves"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

root = Path(sys.argv[1])
run_id = "a" * 32
failures = []
checks = 0
conflicting_outputs = ('same-wave shared output', 'unordered shared output', 'symlinked shared output')
file_directory_conflicts = ('file before nested output', 'nested output before file')
bad_plans = ('missing WBS', 'malformed WBS', 'empty WBS', 'invalid wave',
             'duplicate package', 'same-wave dependency', 'invalid dependency list',
             'unknown dependency', *conflicting_outputs, *file_directory_conflicts)
successful_plans = ('success', 'late success', 'legacy wave default', 'plan replaced after admission',
                    'ordered shared output', 'transitively ordered shared output',
                    'ordered file replacement', 'similar output names')
worker_exit_cases = ('worker exits without marker', 'worker fails after marker')
sibling_cases = ('launcher failure cancels sibling', 'reported failure cancels sibling',
                 'terminal registry entry on cancelled sibling',
                 'completion evidence on cancelled sibling',
                 'reported completion on cancelled sibling',
                 'exited sibling with completion evidence',
                 'successful sibling with completion evidence',
                 'replacement attempt during cancellation')
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-parallel/SKILL.md').read_text()
    section = text.split('**Wave-based launch sequence:**', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1].replace('<run-id>', run_id)
    for scenario in ('success', 'failed', 'missing status', 'invalid status',
                     'timeout', 'missing dependency', 'failed dependency', 'replaced dependency',
                     'replacement before wave completion',
                     'final failed', 'final missing status', 'final invalid status',
                     *worker_exit_cases, *sibling_cases, *successful_plans[1:], *bad_plans):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            parallel = project / '.octo/parallel' / run_id
            binary = project / 'bin'
            binary.mkdir()
            registry_dir = project / 'registry'
            if scenario in sibling_cases:
                registry_script = project / 'inert-plugin/scripts/agent-registry.sh'
                registry_script.parent.mkdir(parents=True)
                registry = (root / 'scripts/agent-registry.sh').read_text()
                default = 'REGISTRY_DIR="${HOME}/.claude-octopus/agents"'
                assert registry.count(default) == 1
                registry_script.write_text(registry.replace(
                    default, 'REGISTRY_DIR="${OCTOPUS_TEST_REGISTRY_DIR:?}"'))
                registry_script.chmod(0o755)
            # Preserve the real timeout recipe while advancing only its clock.
            date = binary / 'date'
            date.write_text('''#!/bin/bash
if [[ "${WAVE_SCENARIO:-}" == "plan replaced after admission" && "$1" == +%H:%M:%S ]]; then
  printf '{' > .octo/parallel/"$FIXTURE_RUN_ID"/wbs.json
fi
if [[ "$1" == +%s && ( "$WAVE_SCENARIO" == timeout || "$WAVE_SCENARIO" == "late success" ||
                       "$WAVE_SCENARIO" == "replacement before wave completion" ||
                       "$WAVE_SCENARIO" == "successful sibling with completion evidence" ||
                       "$WAVE_SCENARIO" == "worker exits without marker" ) ]]; then
  tick=$(cat "$WAVE_CLOCK" 2>/dev/null || echo 0)
  if [[ "$WAVE_SCENARIO" == timeout && "$tick" == 0 ]]; then
    # Permit the launcher to run before the monitor begins scanning.
    /bin/sleep 0.35
  fi
  if [[ "$WAVE_SCENARIO" != timeout ]]; then
    # A marker alone does not prove the launcher exited. Hold the fake clock
    # until the launcher exits, including a launcher that leaves no marker.
    for pid_file in .octo/parallel/"$FIXTURE_RUN_ID"/WP-*/pid; do
      [[ -f "$pid_file" ]] || continue
      read -r pid < "$pid_file" || exit 1
      for ((attempt=0; attempt<400; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        /bin/sleep 0.01
      done
      if kill -0 "$pid" 2>/dev/null; then
        : > "$WAVE_CLOCK.launcher-unsettled"
        exit 1
      fi
    done
  fi
  if [[ "$WAVE_SCENARIO" == 'replacement before wave completion' && "$tick" == 0 ]]; then
    printf '%032d\n' 1 > .octo/parallel/"$FIXTURE_RUN_ID"/WP-1/.done || exit 1
  fi
  echo "$tick"
  echo "$((tick + 1000))" > "$WAVE_CLOCK"
else
  exec /bin/date "$@"
fi
''')
            date.chmod(0o755)
            sleep = binary / 'sleep'
            sleep.write_text('''#!/bin/bash
if [[ "$1" == 1 ]]; then
  marker=".octo/parallel/$FIXTURE_RUN_ID/WP-3/provider-exited"
  for ((attempt=0; attempt<100; attempt++)); do
    if [[ -e "$marker" ]]; then
      if [[ "$WAVE_SCENARIO" == 'replacement attempt during cancellation' ]]; then
        OCTOPUS_REGISTRY_ATTEMPT_ID=replacement \
          "$CLAUDE_PLUGIN_ROOT/scripts/agent-registry.sh" register "parallel-$FIXTURE_RUN_ID-WP-3" replacement-branch >/dev/null || exit 70
      fi
      exit 0
    fi
    /bin/sleep 0.01
  done
  exit 0
fi
exec /bin/sleep 0.01
''')
            sleep.chmod(0o755)
            cat = binary / 'cat'
            cat.write_text('''#!/bin/bash
if [[ "$1" == .octo/parallel/"$FIXTURE_RUN_ID"/WP-1/exit-code && ! -e "$WAVE_CLOCK.prerequisite-changed" ]]; then
  # Return the real terminal code to Wave 1, then change its retained evidence.
  case "${WAVE_SCENARIO:-}" in
    "missing dependency")
      /bin/cat "$@" || exit $?
      rm -f .octo/parallel/"$FIXTURE_RUN_ID"/WP-1/.done || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
    "failed dependency")
      /bin/cat "$@" || exit $?
      printf '9\n' > "$1" || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
    "replaced dependency")
      /bin/cat "$@" || exit $?
      printf '%032d\n' 1 > .octo/parallel/"$FIXTURE_RUN_ID"/WP-1/.done || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
  esac
fi
exec /bin/cat "$@"
''')
            cat.chmod(0o755)
            dependency = 'WP-0' if scenario == 'unknown dependency' else 'WP-1'
            packages = [dict(id='WP-1', wave=1, dependencies=[]),
                        dict(id='WP-2', wave=2, dependencies=[dependency])]
            if scenario in sibling_cases:
                packages.append(dict(id='WP-3', wave=1, dependencies=[]))
            if scenario.endswith('shared output'):
                packages[0]['expected_outputs'] = ['./src/shared.py']
                packages[1]['expected_outputs'] = ['src/shared.py']
                if scenario in conflicting_outputs:
                    packages[1]['dependencies'] = []
                if scenario == 'same-wave shared output':
                    packages[1]['wave'] = 1
                if scenario == 'symlinked shared output':
                    (project / 'src').mkdir()
                    (project / 'alias').symlink_to('src', target_is_directory=True)
                    packages[1]['expected_outputs'] = ['alias/shared.py']
                if scenario == 'transitively ordered shared output':
                    packages[1]['expected_outputs'] = ['src/bridge.py']
                    packages.append(dict(id='WP-3', wave=3, dependencies=['WP-2'],
                                         expected_outputs=['src/shared.py']))
            if scenario in (*file_directory_conflicts, 'ordered file replacement', 'similar output names'):
                paths = ['src/shared.py', 'src/shared.py/nested.py']
                if scenario == 'nested output before file':
                    paths.reverse()
                if scenario == 'similar output names':
                    paths[1] = 'src/shared.py.bak/nested.py'
                for package, path in zip(packages, paths):
                    package['expected_outputs'] = [path]
                if scenario != 'ordered file replacement':
                    packages[1]['dependencies'] = []
            for number in range(1, len(packages) + 1):
                directory = parallel / f'WP-{number}'
                directory.mkdir(parents=True)
                (directory / 'instructions.md').write_text('original instructions\n')
                status_case = scenario.removeprefix('final ')
                affected = number == (2 if scenario.startswith('final ') else 1)
                code = '7' if status_case == 'failed' else 'invalid' if status_case == 'invalid status' else '0'
                script = 'cd "$(dirname "$0")" || exit 1\nprintf "launched\\n" > launched\n'
                if scenario == 'late success':
                    script += '/bin/sleep 0.05\n'
                script += 'printf "retained worker evidence\\n" > output.md\n'
                if number == 3 and scenario in sibling_cases:
                    # Run an actual descendant and close its capture pipes so
                    # an early monitor exit remains visible to the fixture.
                    (directory / 'provider.sh').write_text("""trap 'touch provider-exited' EXIT
trap 'touch provider-stopped; exit 0' TERM
touch provider-ready
# Keep the sibling alive beyond the coordinator's ten-second test timeout.
for ((attempt=0; attempt<1500; attempt++)); do
    [[ -e release-worker ]] && exit 0
    /bin/sleep 0.01
done
exit 70
""")
                    script += '''registry="$CLAUDE_PLUGIN_ROOT/scripts/agent-registry.sh"
attempt_id="${1:-old-launcher}"
"$registry" register "parallel-other-run-WP-3" unrelated-branch >/dev/null || exit 70
OCTOPUS_REGISTRY_ATTEMPT_ID="$attempt_id" \
    "$registry" register "parallel-$FIXTURE_RUN_ID-WP-3" fixture-branch >/dev/null || exit 70
if [[ "$WAVE_SCENARIO" == 'terminal registry entry on cancelled sibling' ]]; then
    "$registry" update "parallel-$FIXTURE_RUN_ID-WP-3" --status done >/dev/null || exit 70
fi
if [[ "$WAVE_SCENARIO" == 'completion evidence on cancelled sibling' ||
      "$WAVE_SCENARIO" == 'reported completion on cancelled sibling' ||
      "$WAVE_SCENARIO" == 'exited sibling with completion evidence' ||
      "$WAVE_SCENARIO" == 'successful sibling with completion evidence' ]]; then
    printf '0\n' > exit-code
    printf '%s\n' "$attempt_id" > .done
fi
if [[ "$WAVE_SCENARIO" == 'reported completion on cancelled sibling' ]]; then
    "$registry" update "parallel-$FIXTURE_RUN_ID-WP-3" --if-attempt "$attempt_id" --status done >/dev/null || exit 70
fi
if [[ "$WAVE_SCENARIO" == 'exited sibling with completion evidence' ||
      "$WAVE_SCENARIO" == 'successful sibling with completion evidence' ]]; then
    touch provider-ready provider-exited
    [[ "$WAVE_SCENARIO" != 'successful sibling with completion evidence' ]] || exit 0
    exit 19
fi
bash provider.sh >/dev/null 2>&1
echo 0 > exit-code
touch .done
'''
                elif number == 1 and scenario in sibling_cases:
                    script += """for ((attempt=0; attempt<300; attempt++)); do
    [[ -e ../WP-3/provider-ready ]] && break
    /bin/sleep 0.01
done
[[ -e ../WP-3/provider-ready ]] || exit 70
"""
                    if scenario in ('exited sibling with completion evidence',
                                    'successful sibling with completion evidence'):
                        script += """for ((attempt=0; attempt<300; attempt++)); do
    if read -r sibling_pid < ../WP-3/pid && ! kill -0 "$sibling_pid" 2>/dev/null; then
        exit 19
    fi
    /bin/sleep 0.01
done
exit 70
"""
                    elif scenario == 'launcher failure cancels sibling':
                        script += 'exit 19\n'
                    else:
                        script += 'echo 7 > exit-code\ntouch .done\n'
                elif number == 1 and scenario == 'timeout':
                    # Close the capture pipes so Python can observe the monitor's
                    # exit while the launcher remains alive for the timeout check.
                    script += """exec >/dev/null 2>&1
for ((attempt=0; attempt<1500; attempt++)); do
    if [[ -f release-worker ]]; then
        touch worker-released
        exit 0
    fi
    /bin/sleep 0.01
done
exit 70
"""
                elif affected and scenario == 'worker exits without marker':
                    script += 'exit 19\n'
                else:
                    if not affected or status_case != 'missing status':
                        script += f'printf "%s\\n" "{code if affected else "0"}" > exit-code\n'
                    script += 'printf "%s\\n" "${1:?missing attempt}" > .done\n'
                    if affected and scenario == 'worker fails after marker':
                        script += 'exit 19\n'
                (directory / 'launch.sh').write_text(script)
            wbs = parallel / 'wbs.json'
            if scenario == 'legacy wave default':
                for package in packages:
                    package.pop('wave')
                    package.pop('dependencies')
            elif scenario == 'invalid wave':
                packages[1]['wave'] = 0
            elif scenario == 'duplicate package':
                packages[1]['id'] = packages[0]['id']
            elif scenario == 'same-wave dependency':
                packages[1]['wave'] = packages[0]['wave']
            elif scenario == 'invalid dependency list':
                packages[1]['dependencies'] = 'WP-1'

            if scenario == 'malformed WBS':
                wbs.write_text('{')
            elif scenario == 'empty WBS':
                wbs.write_text(json.dumps(dict(work_packages=[])))
            elif scenario != 'missing WBS':
                wbs.write_text(json.dumps(dict(work_packages=packages)))
            env = dict(os.environ, FIXTURE_RUN_ID=run_id, PATH=str(binary) + ':' + os.environ['PATH'],
                       WAVE_SCENARIO=scenario, WAVE_CLOCK=str(project / 'clock'),
                       OCTOPUS_TEST_REGISTRY_DIR=str(registry_dir),
                       CLAUDE_PLUGIN_ROOT=str(project / 'inert-plugin'),
                       CODEX_PLUGIN_ROOT=str(project / 'inert-plugin'))
            try:
                result = subprocess.run(['bash', '-c', recipe], cwd=project, env=env,
                                        capture_output=True, text=True, timeout=10)
            finally:
                if scenario in sibling_cases:
                    sibling = parallel / 'WP-3'
                    provider_exited = sibling / 'provider-exited'
                    if not provider_exited.exists() and (sibling / 'pid').exists():
                        (sibling / 'release-worker').touch()
                        deadline = time.monotonic() + 2
                        while not provider_exited.exists() and time.monotonic() < deadline:
                            time.sleep(0.01)
                        if not provider_exited.exists():
                            try:
                                os.killpg(int((sibling / 'pid').read_text()), signal.SIGKILL)
                            except ProcessLookupError:
                                pass
                if scenario == 'timeout':
                    worker = parallel / 'WP-1'
                    (worker / 'release-worker').touch()
                    deadline = time.monotonic() + 2
                    while not (worker / 'worker-released').exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    assert (worker / 'worker-released').exists(), 'timeout fixture did not acknowledge cleanup'
            second = parallel / 'WP-2'
            valid = result.returncode == 0 and (second / 'launched').exists()
            if scenario == 'transitively ordered shared output':
                valid = valid and (parallel / 'WP-3/launched').exists()
            if scenario.startswith('final '):
                valid = (result.returncode != 0 and (second / 'launched').exists()
                         and 'All waves executed.' not in result.stdout)
            elif scenario not in successful_plans:
                valid = (result.returncode != 0 and not (second / 'launched').exists()
                         and (second / 'instructions.md').read_text() == 'original instructions\n'
                         and 'All waves executed.' not in result.stdout)
            if scenario in ('late success', 'worker exits without marker'):
                valid = valid and not (project / 'clock.launcher-unsettled').exists()
            if scenario in worker_exit_cases:
                valid = (valid and 'WP-1 launcher exited with status 19' in result.stderr
                         and 'TIMEOUT' not in result.stderr)
            if scenario in sibling_cases:
                valid = (valid and (sibling / 'provider-ready').exists()
                         and (scenario in ('exited sibling with completion evidence',
                                           'successful sibling with completion evidence')
                              or (sibling / 'provider-stopped').exists())
                         and (sibling / 'provider-exited').exists()
                         and (sibling / 'pid').exists() and (sibling / 'output.md').exists()
                         and 'TIMEOUT' not in result.stderr)
                agents = json.loads((registry_dir / 'registry.json').read_text())['agents']
                rows = {row['id']: row for row in agents}
                worker = rows[f'parallel-{run_id}-WP-3']
                terminal = scenario in ('terminal registry entry on cancelled sibling',
                                        'successful sibling with completion evidence')
                replacement = scenario == 'replacement attempt during cancellation'
                expected_status = 'running' if replacement else ('done' if terminal else 'failed')
                expected_error = 'Cancelled after a failure in Parallel wave 1' if expected_status == 'failed' else None
                registry_valid = (worker['status'] == expected_status
                                  and worker['error'] == expected_error
                                  and (worker['completed_at'] is None) == replacement
                                  and (not replacement or worker['branch'] == 'replacement-branch')
                                  and rows['parallel-other-run-WP-3']['status'] == 'running')
                valid = valid and registry_valid
                if not registry_valid:
                    failures.append(f'{tree}: {scenario}: expected registry status {expected_status}, '
                                    f'got {worker["status"]}')
                if scenario in ('completion evidence on cancelled sibling',
                                'reported completion on cancelled sibling',
                                'exited sibling with completion evidence',
                                'successful sibling with completion evidence'):
                    marker_valid = (sibling / '.done').exists() == terminal
                    valid = valid and marker_valid
                    if not marker_valid:
                        failures.append(f'{tree}: {scenario}: stale or missing completion marker')
            if scenario == 'timeout':
                valid = valid and 'TIMEOUT: Wave 1' in result.stderr
            if scenario in bad_plans:
                valid = (valid and not (parallel / 'WP-1/launched').exists()
                         and not (parallel / 'WP-1/pid').exists())
            if scenario in ('missing dependency', 'failed dependency', 'replaced dependency'):
                valid = (valid and (parallel / 'WP-1/launched').exists()
                         and 'Wave 1 complete' in result.stdout
                         and 'Wave 2 blocked: dependency WP-1 of WP-2' in result.stderr)
            if scenario == 'replacement before wave completion':
                valid = valid and 'Wave 1 failed: WP-1' in result.stderr and 'TIMEOUT' not in result.stderr
            if scenario in conflicting_outputs:
                valid = valid and 'src/shared.py' in result.stderr and 'WP-1' in result.stderr and 'WP-2' in result.stderr
            if scenario in file_directory_conflicts:
                valid = (valid and all(value in result.stderr for value in
                         ('src/shared.py', 'src/shared.py/nested.py', 'WP-1', 'WP-2')))
            if scenario == 'same-wave dependency':
                valid = valid and 'WP-2 needs all dependencies in earlier waves' in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, '
                                f'dependent launched={(second / "launched").exists()}\n'
                                + result.stdout + result.stderr)
            checks += 1
if failures:
    raise SystemExit('\n'.join(failures))
print(f'{checks} production wave controls passed')
PY
then test_pass; else test_fail "wave monitor accepted an invalid plan or advanced without successful prerequisites"; fi
test_summary
