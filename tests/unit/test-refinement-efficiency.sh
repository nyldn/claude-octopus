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
    section_supervisor_run "Refinement workflow efficiency" \
        refinement-efficiency \
        refinement-run
fi

section_worker_init "$@"
shift 3

case "$SECTION_NAME" in
refinement-efficiency)
# Offline checks for provider panels, paired dispatch and shipped phase resources.
test_case "provider panels, paired dispatch and shipped resources"
if python3 -I -B - "$SUITE_DIR/../.." <<'PY_EFFICIENCY'
"""Offline panel, receipt, paired reservation, and phase packaging regressions."""
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(sys.argv.pop(1)).resolve()


class Efficiency(unittest.TestCase):
    def setUp(self):
        """Give each case an isolated directory with automatic cleanup."""
        self.tmp = tempfile.TemporaryDirectory(prefix="octo-efficiency-")
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)

    def test_nul_fields_bash32(self):
        """Keep empty fields and embedded whitespace intact on Bash 3.2."""
        script = r'''source "$1/scripts/lib/preflight.sh"
{ IFS= read -r -d '' a; IFS= read -r -d '' b; IFS= read -r -d '' c; IFS= read -r -d '' d; } < <(_octo_readiness_json_fields '{"a":"","b":null,"c":"x\n\t\n","d":"last"}' a b c d)
[[ "$a" == "" && "$b" == "" && "$c" == $'x\n\t\n' && "$d" == last ]]
'''
        subprocess.run(["/bin/bash", "-eu", "-c", script, "test", str(ROOT)], check=True)

    def fixture_panel(self):
        """Build an inert provider panel behind the real preflight helper."""
        helpers = self.base / "scripts/helpers"
        lib = self.base / "scripts/lib"
        helpers.mkdir(parents=True)
        lib.mkdir()
        for name in ("preflight.sh", "readiness-receipt.py"):
            shutil.copy(ROOT / "scripts/helpers" / name, helpers / name)
        (lib / "preflight.sh").write_text(f'source "{ROOT}/scripts/lib/preflight.sh"\n' + r'''
octo_provider_ids() { printf '%s\n' claude codex agy; }
octo_provider_readiness_result() {
    jq -cn --arg p "$1" --arg k "$2" --arg s "${TEST_STATUS:-available}" '{provider:$p,status:$s,reason_code:"fixture",check_kind:$k,checked_at:"fixture",duration_ms:0,remediation:""}'
}
''')
        return helpers / "preflight.sh"

    def test_scope_receipt_parity_pins_and_fail_closed(self):
        """Require fresh panel evidence and reject changed receipt identity."""
        helper = self.fixture_panel()
        workspace = self.base / "workspace"; workspace.mkdir()
        env = dict(os.environ, OCTOPUS_PREFLIGHT_PROVIDERS="", OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="", WORKSPACE_DIR=str(workspace))
        def run(*args, changes=None):
            """Invoke fixture readiness checks with only the requested environment changes."""
            return subprocess.run(["bash", str(helper), "--json", *args], env=dict(env, **(changes or {})), capture_output=True, text=True)
        full = json.loads(run().stdout)
        selected = json.loads(run("--providers", "claude,codex").stdout)
        self.assertEqual(selected["results"], full["results"][:2])
        pinned = json.loads(run(changes={"OCTOPUS_COUNCIL_DEFAULT_PROVIDERS":"claude,codex"}).stdout)
        self.assertEqual(selected["results"], pinned["results"])
        override = json.loads(run("--providers", "claude,codex", changes={"OCTOPUS_COUNCIL_DEFAULT_PROVIDERS":"agy"}).stdout)
        self.assertEqual(override["roster"], ["claude", "codex"])
        for scope in ("unknown", "openai-tools", "claude,,codex", ",", "claude:"):
            self.assertNotEqual(run("--providers", scope).returncode, 0, scope)
        receipt = self.base / "receipt.json"
        self.assertEqual(run("--providers", "claude,codex", "--run-id", "one", "--report-out", str(receipt)).returncode, 0)
        args = ("--providers", "claude,codex", "--run-id", "one", "--report-in", str(receipt))
        self.assertEqual(run(*args).returncode, 0)
        fresh = self.base / 'fresh-codex-check'
        transport = f'''source "{ROOT}/scripts/lib/preflight.sh"
_preflight_registry_dir="{helper.parent.parent / 'lib'}"
WORKSPACE_DIR="{workspace}"
check_codex_auth_freshness() {{ touch "{fresh}"; }}
log() {{ :; }}
preflight_check true
'''
        transport_env = dict(env, OCTOPUS_PREFLIGHT_PROVIDERS='claude,codex',
                             OCTOPUS_PREFLIGHT_REPORT=str(receipt), OCTOPUS_PREFLIGHT_RUN_ID='one')
        prepared = subprocess.run(['bash', '-eu', '-c', transport], env=transport_env, capture_output=True, text=True)
        self.assertEqual(prepared.returncode, 0, prepared.stderr)
        self.assertTrue(fresh.is_file())
        prepared = subprocess.run(['bash', '-eu', '-c', transport],
            env=dict(transport_env, OCTOPUS_PREFLIGHT_RUN_ID='wrong-run'), capture_output=True, text=True)
        self.assertNotEqual(prepared.returncode, 0)
        self.assertNotEqual(run(*args, changes={"TEST_STATUS":"degraded"}).returncode, 0)
        self.assertNotEqual(run(*args, changes={"OCTOPUS_CODEX_MODEL":"changed"}).returncode, 0)
        self.assertNotEqual(run(*args, changes={"OCTO_ALLOWED_PROVIDERS":"agy"}).returncode, 0)
        # Transport into preparation uses the panel environment without altering receipt identity.
        self.assertEqual(run(*args, changes={"OCTOPUS_PREFLIGHT_PROVIDERS":"claude,codex"}).returncode, 0)
        config = self.base/'scripts/lib/config-fixture.sh'
        config.write_text('changed')
        self.assertNotEqual(run(*args).returncode, 0)
        config.unlink()
        binary_dir = self.base/'bin'; binary_dir.mkdir()
        binary = binary_dir/'codex'; binary.write_text('#!/bin/sh\nexit 0\n'); binary.chmod(0o755)
        binary_receipt = self.base/'binary-receipt.json'
        scoped_env = {'PATH':str(binary_dir)+':'+os.environ['PATH'], 'WORKSPACE_DIR':str(self.base/'workspace')}
        self.assertEqual(run('--providers','claude,codex','--run-id','one','--report-out',str(binary_receipt),changes=scoped_env).returncode,0)
        binary_args = ('--providers','claude,codex','--run-id','one','--report-in',str(binary_receipt))
        self.assertEqual(run(*binary_args,changes=scoped_env).returncode,0)
        binary.write_text('#!/bin/sh\nexit 1\n')
        self.assertNotEqual(run(*binary_args,changes=scoped_env).returncode,0)
        binary_receipt.unlink()
        self.assertEqual(run('--providers','claude,codex','--run-id','one','--report-out',str(binary_receipt),changes=scoped_env).returncode,0)
        self.assertEqual(run(*binary_args,changes=scoped_env).returncode,0)
        quota = self.base/'workspace/state/.provider-quota-dead'; quota.parent.mkdir(parents=True)
        quota.write_text('codex')
        self.assertNotEqual(run(*binary_args,changes=scoped_env).returncode,0)
        blank = run('--providers', 'claude,codex', '--run-id', 'blank', '--report-out', str(self.base / 'blank.json'), changes={'OCTOPUS_CODEX_BIN': '   '})
        self.assertEqual(blank.returncode, 0, blank.stderr)
        malformed = run('--providers', 'claude,codex', '--run-id', 'bad', '--report-out', str(self.base / 'bad.json'), changes={'OCTOPUS_CODEX_BIN': "'"})
        self.assertEqual(malformed.returncode, 2)
        self.assertNotIn('Traceback', malformed.stderr)
        original = receipt.read_text()
        for key, value in (("created_at", 0), ("version", 99), ("scope", ["agy"]), ("run_id", "two"), ("state", "bad")):
            data = json.loads(original); data[key] = value; receipt.write_text(json.dumps(data))
            self.assertNotEqual(run(*args).returncode, 0, key)
        receipt.write_text("{bad")
        self.assertNotEqual(run(*args).returncode, 0)

    def test_optional_diagnostics_scope(self):
        """Run version diagnostics only for the selected provider panel."""
        binaries = self.base/'bin'; binaries.mkdir()
        log = self.base/'versions'
        for name in ('codex','agy','qwen','gh','opencode'):
            cli = binaries/name
            cli.write_text('#!/bin/sh\necho '+name+' >> "'+str(log)+'"\necho 1.0.0\n')
            cli.chmod(0o755)
        subprocess.run(['bash',str(ROOT/'scripts/helpers/check-versions.sh'),'--json'],
            env=dict(os.environ, PATH=str(binaries)+':'+os.environ['PATH'], OCTO_ROOT=str(ROOT),
                     OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS='codex'), check=True,capture_output=True)
        self.assertEqual(log.read_text().splitlines(), ['codex'])
        log.unlink()
        result = subprocess.run(['bash', str(ROOT / 'scripts/helpers/check-versions.sh'), '--json'],
            env=dict(os.environ, PATH=str(binaries)+':'+os.environ['PATH'], OCTO_ROOT=str(ROOT),
                     OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS='copilot', OCTO_GH_MIN_VERSION='2.0.0'), check=True, capture_output=True, text=True)
        self.assertEqual(log.read_text().splitlines(), ['gh'])
        self.assertTrue(json.loads(result.stdout)['any_below_floor'])

    def pair_fixture(self, deadline=None, budget=4):
        """Put inert provider execution behind the mandatory judge adapter."""
        scripts = self.base / "scripts"
        scripts.mkdir()
        for name in ("refinement-pair.py", "refinement-judge.sh", "refinement-run.py", "refinement-score.py"):
            shutil.copy2(ROOT / "scripts" / name, scripts / name)
        spec = importlib.util.spec_from_file_location('boundary_fixture', ROOT / 'tests/fixtures/refinement-boundary.py')
        fixture = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fixture)
        binaries = fixture.install(ROOT, scripts)
        self.original_path = os.environ['PATH']
        os.environ['PATH'] = binaries + os.pathsep + self.original_path
        self.addCleanup(os.environ.__setitem__, 'PATH', self.original_path)
        # Inert orchestrator behind the real mandatory adapter. No credentials/model CLI.
        runner = scripts / "orchestrate.sh"
        runner.write_text('''#!/usr/bin/env python3
import json,os,sys,time,hashlib
from pathlib import Path
args=sys.argv
provider=args[4]
prompt=Path(args[args.index('--perspective-file')+1])
out=Path(args[args.index('--output-dir')+1])
(out/'started').write_text(str(time.time()))
(out/'record.json').write_text(json.dumps(dict(provider=provider, request=hashlib.sha256(prompt.read_bytes()).hexdigest(), retry=os.environ['OCTOPUS_AUTH_RETRIES'], effort=os.environ['OCTOPUS_REASONING_LEVEL'], sandbox=os.environ['OCTOPUS_CODEX_SANDBOX'], tools=os.environ['OCTOPUS_CLAUDE_BIN'])))
time.sleep(float(os.environ.get('TEST_DELAY','0.4')))
(out/'ended').write_text(str(time.time()))
if os.environ.get('TEST_FAIL') == provider: sys.exit(1)
print('raw unvalidated output')
''')
        runner.chmod(0o755)
        run = self.base / "run"; run.mkdir()
        prompt = self.base / "prompt"; prompt.write_text("blind same candidate and rubric")
        self.deadline = str(deadline or time.time() + 20)
        rubric = self.base / 'rubric.json'; rubric.write_text(self.rubric_text('initial rubric'))
        self.pair_args = [str(scripts / "refinement-pair.py"), str(run), "round-0", str(prompt), str(prompt), str(rubric), self.deadline, str(budget), "claude-opus:claude-fixed", "high", "codex:codex-fixed", "high"]
        self.prepare_pair()
        return run

    @staticmethod
    def rubric_text(description):
        return json.dumps({'schema_version':1,'target':95,'criteria':[{'id':'correctness','description':description,'weight':100,'minimum':3,'anchors':{str(i):str(i) for i in range(5)}}], 'guards':[]})

    def run_control(self, *args):
        command = [sys.executable, str(self.base/'scripts/refinement-run.py'), *map(str,args)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def prepare_pair(self):
        args = self.pair_args
        run = Path(args[1])
        if not (run/'iterations.jsonl').exists():
            self.run_control('init', run, args[4], args[5], '--deadline',args[6], '--max-calls',args[7], '--claude',args[8], '--claude-effort',args[9], '--codex',args[10], '--codex-effort',args[11])
        self.run_control('begin',run,args[2])
        guards = self.base/'guard-results.json'; guards.write_text('[]')
        self.run_control('prepare',run,args[4],guards,'--rubric',args[5])

    def finish_pair(self, value=3.2):
        args = self.pair_args; pair = Path(args[1])/args[2]
        manifest = json.loads((pair/'manifest.json').read_text())
        criteria = json.loads((pair/'rubric').read_text())['criteria']
        assessment = {'artifact_sha256':manifest['hashes']['candidate'],'guards':[],'judges':[]}
        for provider, seat in zip(('claude','codex'),manifest['seats']):
            assessment['judges'].append({'provider':provider,'model':seat['provider'].split(':',1)[1],'effort':seat['effort'],'rubric_sha256':manifest['hashes']['rubric'],'artifact_sha256':manifest['hashes']['candidate'],'criteria':[{'id':c['id'],'score':value,'evidence':'inert fixture checks'} for c in criteria],'blockers':[]})
        path = self.base/'assessment.json'; path.write_text(json.dumps(assessment))
        return self.run_control('record',args[1],path)

    def test_pair_overlap_identity_reservation_and_failure(self):
        """Overlap two pinned judges and retain failed calls in the budget ledger."""
        run = self.pair_fixture()
        result = subprocess.run(self.pair_args, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        seats = [run / "round-0" / str(i) for i in range(2)]
        self.assertLess(max(float((s/'started').read_text()) for s in seats), min(float((s/'ended').read_text()) for s in seats))
        records = [json.loads((s/'record.json').read_text()) for s in seats]
        self.assertEqual(records[0]['request'], records[1]['request'])
        for record in records:
            self.assertEqual(record['retry'], '0'); self.assertEqual(record['effort'], 'high')
            self.assertEqual(record['sandbox'], 'read-only'); self.assertIn('--strict-mcp-config', record['tools'])
        manifest = json.loads((run/'round-0/manifest.json').read_text())
        self.assertFalse(manifest['score_validated'])
        self.finish_pair()
        self.assertNotEqual(subprocess.run(self.pair_args, capture_output=True).returncode, 0)
        self.pair_args[2] = 'round-1'
        Path(self.pair_args[4]).write_text('edited candidate')
        self.prepare_pair()
        failed = subprocess.run(self.pair_args, env=dict(os.environ, TEST_FAIL='codex:codex-fixed'), capture_output=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertEqual(len((run/'calls.jsonl').read_text().splitlines()), 2)
        self.pair_args[2] = 'round-2'
        self.assertNotEqual(subprocess.run(self.pair_args, capture_output=True).returncode, 0)

    def test_deadline_and_cancellation(self):
        """Stop owned judges at the shared deadline or on interruption."""
        # Setup spends part of this deadline; leave room for slow runners to launch.
        run = self.pair_fixture(deadline=time.time() + 10)
        result = subprocess.run(self.pair_args, env=dict(os.environ, TEST_DELAY='30'), capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads((run/'round-0/manifest.json').read_text())['state'], 'failed')
        self.assertTrue((run/'round-0/1/started').exists())
        self.assertFalse((run/'round-0/1/ended').exists())
        # Both normal termination and a lost terminal cancel every owned seat.
        for signum in (signal.SIGTERM, signal.SIGHUP):
            other = self.base / f'cancel-{signum}'; other.mkdir()
            self.pair_args[1] = str(other)
            self.pair_args[6] = str(time.time() + 20)
            self.prepare_pair()
            child = subprocess.Popen(self.pair_args, env=dict(os.environ, TEST_DELAY='30'), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            limit = time.time() + 15
            while not (other / 'round-0/1/started').exists() and time.time() < limit:
                time.sleep(.02)
            self.assertTrue((other / 'round-0/1/started').exists())
            child.send_signal(signum)
            _, stderr = child.communicate(timeout=10)
            self.assertNotEqual(child.returncode, 0)
            self.assertIn(b'paired dispatch cancelled', stderr)
            time.sleep(.1)
            self.assertFalse((other / 'round-0/0/ended').exists())
            self.assertFalse((other / 'round-0/1/ended').exists())

    def test_cancellation_during_launch_stops_the_new_judge(self):
        """Stop a judge that starts just before the cancellation arrives."""
        self.pair_fixture()
        pid_file = self.base / 'judge-pid'
        # Deliver SIGTERM after the judge starts but before Popen returns it.
        launcher = """import os, runpy, signal, subprocess, sys
real, pid_file = subprocess.Popen, sys.argv[1]
def popen(command, *args, **kwargs):
    child = real(command, *args, **kwargs)
    if 'refinement-seat' in command:
        open(pid_file, 'w').write(str(child.pid))
        os.kill(os.getpid(), signal.SIGTERM)
    return child
subprocess.Popen = popen
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0], run_name='__main__')
"""
        result = subprocess.run([sys.executable, '-c', launcher, str(pid_file)] + self.pair_args,
                                env=dict(os.environ, TEST_DELAY='30'), capture_output=True)
        judge = int(pid_file.read_text())
        try:
            os.killpg(judge, signal.SIGKILL)
            survived = True
        except ProcessLookupError:
            survived = False
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'paired dispatch cancelled', result.stderr)
        self.assertFalse(survived, 'judge outlived the cancelled pair')

    def test_cleanup_continues_past_an_exited_group(self):
        """Stop the second judge when macOS answers EPERM for an exited first one."""
        spec = importlib.util.spec_from_file_location('refinement_pair', ROOT / 'scripts/refinement-pair.py')
        pair = importlib.util.module_from_spec(spec); spec.loader.exec_module(pair)
        exited = subprocess.Popen(['true'], start_new_session=True)
        os.waitid(os.P_PID, exited.pid, os.WEXITED | os.WNOWAIT)
        running = subprocess.Popen(['/bin/sh', '-c', 'trap : TERM; echo ready; while :; do sleep 1; done'],
                                   stdout=subprocess.PIPE, start_new_session=True)
        running.stdout.readline()
        real = os.killpg
        def killpg(group, signum):
            if group == exited.pid:
                raise PermissionError(1, 'Operation not permitted')
            real(group, signum)
        pair.os.killpg = killpg
        try:
            pair.terminate_owned_children([exited, running])
            self.assertEqual(running.returncode, -signal.SIGKILL)
        finally:
            pair.os.killpg = real
            if running.poll() is None:
                real(running.pid, signal.SIGKILL); running.wait()
            exited.wait()
            running.stdout.close()

    def test_explicit_rubric_correction_retains_run_limits(self):
        """Version a corrected rubric without resetting calls, time or model pins."""
        run = self.pair_fixture(budget=6)
        rubric = Path(self.pair_args[5])
        baseline = subprocess.run(self.pair_args, capture_output=True, text=True)
        self.assertEqual(baseline.returncode, 0, baseline.stderr)
        self.finish_pair()
        ledger = run / 'calls.jsonl'
        prior_ledger = ledger.read_bytes()
        original = json.loads(prior_ledger.splitlines()[0])
        previous = original['hashes']['rubric']
        rubric.write_text(self.rubric_text('corrected rubric with the missing criterion'))
        self.pair_args[2] = 'rubric-v2-original'
        self.prepare_pair()
        silent = subprocess.run(self.pair_args, capture_output=True, text=True)
        self.assertNotEqual(silent.returncode, 0)
        transition = ['--rubric-correction', previous, 'Add the omitted user requirement']
        stale = subprocess.run(self.pair_args + ['--rubric-correction', '0' * 64, transition[-1]], capture_output=True, text=True)
        self.assertNotEqual(stale.returncode, 0)
        self.assertIn('current hash', stale.stderr)
        best = self.base / 'best'; best.write_text('improved candidate')
        original_candidate = self.pair_args[4]
        self.pair_args[4] = str(best)
        wrong_candidate = subprocess.run(self.pair_args + transition, capture_output=True, text=True)
        self.assertNotEqual(wrong_candidate.returncode, 0)
        self.assertIn('candidate', wrong_candidate.stderr)
        self.pair_args[4] = original_candidate
        self.pair_args[8] = 'claude-opus:changed'
        changed_panel = subprocess.run(self.pair_args + transition, capture_output=True, text=True)
        self.assertNotEqual(changed_panel.returncode, 0)
        self.assertIn('panel', changed_panel.stderr)
        self.pair_args[8] = 'claude-opus:claude-fixed'
        self.assertEqual(ledger.read_bytes(), prior_ledger)
        corrected = subprocess.run(self.pair_args + transition, capture_output=True, text=True)
        self.assertEqual(corrected.returncode, 0, corrected.stderr)
        self.finish_pair()
        self.assertTrue(ledger.read_bytes().startswith(prior_ledger))
        revised = json.loads(ledger.read_text().splitlines()[1])
        self.assertEqual(revised['rubric_version'], 2)
        self.assertEqual(revised['rubric_correction']['previous_sha256'], previous)
        self.assertEqual(revised['rubric_correction']['reason'], transition[-1])
        self.assertEqual(revised['deadline'], original['deadline'])
        self.assertEqual(revised['max_calls'], 6)
        self.pair_args[2] = 'rubric-v2-best'
        repeated = subprocess.run(self.pair_args + transition, capture_output=True, text=True)
        self.assertNotEqual(repeated.returncode, 0)
        self.pair_args[4] = str(best)
        self.prepare_pair()
        rescored = subprocess.run(self.pair_args, capture_output=True, text=True)
        self.assertEqual(rescored.returncode, 0, rescored.stderr)
        self.finish_pair(3.5)
        entries = [json.loads(line) for line in ledger.read_text().splitlines()]
        self.assertEqual(sum(entry['calls'] for entry in entries), 6)
        self.assertEqual(entries[-1]['rubric_version'], 2)
        full_ledger = ledger.read_bytes()
        exhausted = subprocess.run([sys.executable, str(self.base/'scripts/refinement-run.py'),
                                    'begin', str(run), 'over-budget'], capture_output=True, text=True)
        self.assertNotEqual(exhausted.returncode, 0)
        self.assertIn('reserve two scoring calls', exhausted.stderr)
        self.assertEqual(ledger.read_bytes(), full_ledger)

    def test_reusing_historical_rubric_bytes_requires_a_new_version(self):
        """Preserve version history when an explicit correction restores prior bytes."""
        spec = importlib.util.spec_from_file_location('refinement_pair', ROOT / 'scripts/refinement-pair.py')
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        entries = [{'hashes': {'rubric': 'old', 'candidate': 'original'}},
                   {'hashes': {'rubric': 'current', 'candidate': 'original'}, 'rubric_version': 2}]
        frozen = {'rubric': 'old', 'candidate': 'original'}
        with self.assertRaisesRegex(ValueError, '--rubric-correction'):
            module.rubric_transition(entries, frozen, None)
        revision = module.rubric_transition(entries, frozen, ['current', 'Undo an incorrect criterion'])
        self.assertEqual(revision['rubric_version'], 3)
        self.assertEqual(revision['rubric_correction']['previous_sha256'], 'current')
        self.assertEqual(revision['rubric_correction']['new_sha256'], 'old')

    def test_rubric_correction_needs_budget_for_both_rescores(self):
        """Keep the ledger unchanged when only one scoring pair remains."""
        run = self.pair_fixture()
        rubric = Path(self.pair_args[5])
        baseline = subprocess.run(self.pair_args, capture_output=True, text=True)
        self.assertEqual(baseline.returncode, 0, baseline.stderr)
        self.finish_pair()
        ledger = run / 'calls.jsonl'; before = ledger.read_bytes()
        previous = json.loads(before)['hashes']['rubric']
        rubric.write_text(self.rubric_text('corrected rubric'))
        self.pair_args[2] = 'correction'
        self.run_control('begin',run,'correction')
        result = subprocess.run([sys.executable,str(self.base/'scripts/refinement-run.py'),'prepare',str(run),self.pair_args[4],str(self.base/'guard-results.json'),'--rubric',str(rubric)],capture_output=True,text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('both rescores', result.stderr)
        self.assertEqual(ledger.read_bytes(), before)

    def test_group_signals_precede_reaping(self):
        """Keep process-group ownership until every cancellation signal is sent."""
        spec = importlib.util.spec_from_file_location('refinement_pair', ROOT / 'scripts/refinement-pair.py')
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        events = []
        class Child:
            def __init__(self, pid): self.pid = pid
            def wait(self, timeout): events.append(('wait', self.pid))
        with patch.object(module.os, 'killpg', side_effect=lambda pid, sig: events.append(('signal', pid, sig))), patch.object(module.time, 'sleep'):
            module.terminate_owned_children([Child(101), Child(102)])
        self.assertEqual([event[0] for event in events], ['signal'] * 4 + ['wait'] * 2)
        self.assertEqual([event[2] for event in events[:4]], [signal.SIGTERM] * 2 + [signal.SIGKILL] * 2)

    def test_resources_and_packaging(self):
        """Retain explicit invocation, installed-root lookup and phase resources."""
        for skill in ('skill-refine','flow-discover'):
            text=(ROOT/'skills'/skill/'SKILL.md').read_text()
            self.assertIn('disable-model-invocation: true', text)
            if skill == 'flow-discover':
                frontmatter = text.split('---', 2)[1]
                self.assertNotRegex(frontmatter, r'(?m)^(agent|context):')
                self.assertIn('main\nconversation', text)
            for link in re.findall(r'skills/[^`\s]+\.md',text):
                self.assertTrue((ROOT/link).is_file(),link)
        for skill in ('skill-refine', 'flow-discover'):
            text = (ROOT / 'skills' / skill / 'SKILL.md').read_text()
            match = re.search(r'```bash\n(.*?)\n```', text, re.S)
            self.assertIsNotNone(match, f'{skill}: no fenced bash block')
            block = match.group(1)
            for entry in (ROOT / 'skills' / skill / 'SKILL.md', ROOT / '.claude/skills' / skill / 'SKILL.md'):
                isolated = {k: v for k, v in os.environ.items() if k not in ('CLAUDE_PLUGIN_ROOT', 'CODEX_PLUGIN_ROOT', 'OCTO_ROOT')}
                isolated.update(HOME=str(self.base), OCTO_SKILL_FILE=str(entry))
                result = subprocess.run(['bash', '-eu', '-c', block + '\nprintf "%s" "$OCTO_ROOT"'],
                    env=isolated, cwd=self.base, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(Path(result.stdout), ROOT)
        fixture=self.base/'plugin'; (fixture/'scripts').mkdir(parents=True)
        (fixture/'.claude/skills').mkdir(parents=True)
        shutil.copy2(ROOT/'scripts/build-codex-skills.sh',fixture/'scripts')
        shutil.copytree(ROOT/'skills',fixture/'skills')
        for skill in ('skill-refine','flow-discover'):
            shutil.copytree(ROOT/'.claude/skills'/skill,fixture/'.claude/skills'/skill)
        subprocess.run(['bash',str(fixture/'scripts/build-codex-skills.sh')],check=True,capture_output=True)
        for skill in ('skill-refine','flow-discover'):
            self.assertEqual((fixture/'skills'/skill/'SKILL.md').read_bytes(),(fixture/'.claude/skills'/skill/'SKILL.md').read_bytes())
            self.assertEqual(sorted(p.name for p in (ROOT/'skills'/skill/'references').iterdir()), sorted(p.name for p in (fixture/'skills'/skill/'references').iterdir()))
        subprocess.run(['bash',str(fixture/'scripts/build-codex-skills.sh'),'--check'],check=True,capture_output=True)

if __name__ == '__main__':
    unittest.main()
PY_EFFICIENCY
then
    test_pass
else
    test_fail "Refinement workflow efficiency regressions failed"
fi
    ;;

refinement-run)
test_case "persisted refinement admission with paired judges"
if python3 -I -B - "$SUITE_DIR/../.." <<'PY_RUN'
"""Exercise persisted refinement admission with inert paired judges."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(sys.argv.pop(1)).resolve()

class RunControlTest(unittest.TestCase):
    def setUp(self):
        """Build an isolated installation with credential-free judge adapters."""
        self.assertTrue((ROOT/'scripts/refinement-run.py').is_file(), 'persisted refinement controller is missing')
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.scripts = self.base/'scripts'; self.scripts.mkdir()
        for name in ('refinement-run.py','refinement-pair.py','refinement-judge.sh','refinement-score.py'):
            shutil.copy2(ROOT/'scripts'/name, self.scripts/name)
        spec = importlib.util.spec_from_file_location('boundary_fixture', ROOT / 'tests/fixtures/refinement-boundary.py')
        fixture = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fixture)
        binaries = fixture.install(ROOT, self.scripts)
        original_path = os.environ['PATH']
        os.environ['PATH'] = binaries + os.pathsep + original_path
        self.addCleanup(os.environ.__setitem__, 'PATH', original_path)
        backend = self.scripts/'orchestrate.sh'
        backend.write_text('#!/bin/sh\n'
            '# REFUSE_ALL imitates a seat stopped by the context budget before the judge model is called.\n'
            'if [ "${REFUSE_ALL:-0}" = 1 ]; then printf "budget refused\\n" > "$OCTOPUS_REFINEMENT_ADMISSION_FILE"; exit 2; fi\n'
            'case "$*" in *claude:claude-fixed*) [ "${SLOW_CLAUDE_REFUSAL:-0}" != 1 ] || { sleep 3; printf "late\\n" > "$OCTOPUS_REFINEMENT_ADMISSION_FILE"; exit 2; };; esac\n'
            'case "$*" in *claude:claude-fixed*) [ "${REFUSE_CLAUDE:-0}" != 1 ] || { printf "budget refused\\n" > "$OCTOPUS_REFINEMENT_ADMISSION_FILE"; exit 2; };; esac\n'
            '# SLOW_CODEX exits only after the Claude seat has published its own exit status.\n'
            'case "$*" in *codex:codex-fixed*) [ -z "${SLOW_CODEX:-}" ] || { sibling="${OCTOPUS_REFINEMENT_EXIT_FILE%/1/exit-status}/0/exit-status"; '
            'i=0; while [ ! -f "$sibling" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done; exit "$SLOW_CODEX"; };; esac\n'
            'case "$*" in *codex:codex-fixed*) [ "${FAIL_CODEX:-0}" != 1 ] || exit 1;; esac\nprintf "inert judge result\\n"\n')
        backend.chmod(0o755)
        self.run = self.base/'run'; self.run.mkdir()
        self.original = self.base/'original'; self.original.write_text('original')
        self.candidate = self.base/'candidate'; self.candidate.write_text('candidate')
        self.rubric = self.base/'rubric.json'
        self.rubric.write_text(json.dumps({'schema_version':1,'target':95,'criteria':[{'id':'correctness','description':'Works','weight':100,'minimum':3,'anchors':{str(i):str(i) for i in range(5)}}], 'guards':[{'id':'tests','description':'Tests pass'}]}))
        self.guards = self.base/'guards.json'; self.guards.write_text(json.dumps([{'id':'tests','status':'pass','evidence':'inert checks passed'}]))
        self.prompt = self.base/'prompt'; self.prompt.write_text('blind fixture request')
        self.deadline = time.time()+90
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline',self.deadline,'--max-calls',14,'--max-rounds',5,'--claude','claude:claude-fixed','--codex','codex:codex-fixed')

    def cli(self, *args, ok=True):
        """Check the exit status and decode successful journal-backed output."""
        p = subprocess.run([sys.executable,str(self.scripts/'refinement-run.py'),*map(str,args)],text=True,capture_output=True)
        if ok: self.assertEqual(p.returncode,0,p.stderr)
        else: self.assertNotEqual(p.returncode,0,p.stdout)
        return json.loads(p.stdout) if p.returncode == 0 else p

    def controller(self):
        """Import the controller from this test's isolated installation."""
        spec = importlib.util.spec_from_file_location('refinement_run_control', self.scripts/'refinement-run.py')
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        return module

    def pair(self, name, candidate, correction=None, budget=None, **env):
        """Dispatch inert judges with fixed identities and optional correction metadata."""
        return subprocess.run([sys.executable,str(self.scripts/'refinement-pair.py'),str(self.run),name,str(self.prompt),str(candidate),str(self.rubric),str(self.deadline),str(self.budget if budget is None else budget),'claude:claude-fixed','high','codex:codex-fixed','high'] + (['--rubric-correction',correction,'repair an omitted criterion'] if correction else []),env=dict(os.environ,**env),capture_output=True,text=True)

    def score_custom(self, name, judge_specs, artifact=None, budget=None, correction=None):
        """Dispatch and record one pair with explicit per-judge criterion scores and blockers."""
        artifact = artifact or (self.original if name == 'baseline' else self.candidate)
        self.cli('begin', self.run, name)
        self.cli('prepare', self.run, artifact, self.guards)
        result = self.pair(name, artifact, correction=correction, budget=budget)
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = json.loads((self.run/name/'manifest.json').read_text())
        assessment = {'artifact_sha256': manifest['hashes']['candidate'],
                      'guards': json.loads(self.guards.read_text()), 'judges': []}
        for provider, spec in zip(('claude', 'codex'), judge_specs):
            assessment['judges'].append({
                'provider': provider, 'model': provider + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': cid, 'score': val, 'evidence': 'inert behavior evidence'}
                             for cid, val in spec['criteria'].items()],
                'blockers': spec.get('blockers', []),
            })
        path = self.base / (name + '-assessment.json')
        path.write_text(json.dumps(assessment))
        return self.cli('record', self.run, path)

    def score(self, name, value=3.2, blockers=None, artifact=None, correction=None, late=False, interrupted=False):
        """Exercise ordinary, expired or interrupted recording of one inert pair."""
        artifact = artifact or (self.original if name == 'baseline' else self.candidate)
        self.cli('begin',self.run,name)
        self.cli('prepare',self.run,artifact,self.guards)
        result = self.pair(name,artifact,correction=correction)
        self.assertEqual(result.returncode,0,result.stderr)
        manifest = json.loads((self.run/name/'manifest.json').read_text())
        assessment = {'artifact_sha256':manifest['hashes']['candidate'],'guards':json.loads(self.guards.read_text()),'judges':[]}
        for provider in ('claude','codex'):
            assessment['judges'].append({'provider':provider,'model':provider+'-fixed','effort':'high','rubric_sha256':manifest['hashes']['rubric'],'artifact_sha256':manifest['hashes']['candidate'],'criteria':[{'id':'correctness','score':value,'evidence':'inert behavior evidence'}],'blockers':blockers or []})
        path = self.base/(name+'-assessment.json');path.write_text(json.dumps(assessment))
        if late or interrupted:
            spec = importlib.util.spec_from_file_location('late_refinement_run',self.scripts/'refinement-run.py')
            module = importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
            if late:
                with patch.object(module.time,'time',return_value=self.deadline+1):
                    module.record(self.run,module.load(self.run),path)
                return self.cli('status',self.run)
            with patch.object(module,'persist',side_effect=OSError('interrupted checkpoint')):
                with self.assertRaises(OSError): module.record(self.run,module.load(self.run),path)

        return self.cli('record',self.run,path)

    def test_guard_failure_and_rejection_stop_before_third_attempt(self):
        self.run = self.base/'two-stall-run'; self.run.mkdir()
        self.cli('init', self.run, self.original, self.rubric, '--deadline',self.deadline,'--max-calls',14,'--max-rounds',5,'--max-stalls',2,'--claude','claude:claude-fixed','--codex','codex:codex-fixed')
        self.score('baseline')
        self.cli('begin',self.run,'round-1')
        self.guards.write_text(json.dumps([{'id':'tests','status':'fail','evidence':'regression reproduced'}]))
        self.cli('prepare',self.run,self.candidate,self.guards)
        self.guards.write_text(json.dumps([{'id':'tests','status':'pass','evidence':'inert checks passed'}]))
        self.candidate.write_text('repair after the guard failure')
        result = self.score('round-2',3.6,['unresolved defect'])
        self.assertEqual(result['stop_reason'],'two-round stall')
        self.cli('begin',self.run,'round-3',ok=False)
        self.assertEqual(len((self.run/'calls.jsonl').read_text().splitlines()),2)

    def test_pending_round_and_unmanaged_dispatch_fail_closed(self):
        self.cli('begin',self.run,'baseline')
        self.cli('begin',self.run,'other',ok=False)
        self.assertNotEqual(self.pair('baseline',self.original).returncode,0)
        other = self.base/'unmanaged';other.mkdir()
        self.run = other
        self.assertNotEqual(self.pair('unmanaged',self.original).returncode,0)
        self.assertFalse((other/'calls.jsonl').exists())

    def test_best_candidate_and_trajectory_survive_restart(self):
        """Reload a lost trajectory without promoting a later rejected edit."""
        self.score('baseline',3.0)
        self.candidate.write_text('improved')
        self.score('round-1',3.5)
        best = self.cli('status',self.run)['best']
        self.candidate.write_text('rejected next version')
        self.score('round-2',3.1)
        (self.run/'trajectory.json').unlink()
        status = self.cli('status',self.run)
        self.assertEqual(status['best'],best)
        self.assertEqual(Path(best['artifact']).read_text(),'improved')
        trajectory = json.loads((self.run/'trajectory.json').read_text())
        self.assertEqual([r['decision'] for r in trajectory],['baseline retained','accepted','rejected'])

    def test_initialization_hashes_the_bytes_it_snapshots(self):
        """Edit the live original after capture to expose a second-read hash race."""
        module = self.controller()
        run = self.base/'racy-init'; run.mkdir()
        original_bytes = self.original.read_bytes()
        real_read = Path.read_bytes
        reads = []
        def read_once(path):
            """Change only the source file after returning its initial bytes."""
            data = real_read(path)
            if path == self.original:
                reads.append(path)
                path.write_text('changed after the read')
            return data
        with patch.object(Path, 'read_bytes', read_once):
            module.initialize(run, self.original, self.rubric, self.deadline, 14, 5,
                              module.load(self.run)['seats'])
        state = module.load(run)
        self.assertEqual(len(reads), 1)
        self.assertEqual((run/'original.snapshot').read_bytes(), original_bytes)
        self.assertEqual(state['original_sha256'], hashlib.sha256(original_bytes).hexdigest())

    def test_preparation_validates_and_freezes_one_read_of_each_input(self):
        """Mutate each live input after capture and compare the retained evidence."""
        module = self.controller()
        self.cli('begin', self.run, 'baseline')
        inputs = {p:p.read_bytes() for p in [self.original, self.guards, self.rubric]}
        counts = {p:0 for p in inputs}
        real_read = Path.read_bytes
        def read_once(path):
            """Count live reads while simulating edits immediately after capture."""
            data = real_read(path)
            if path in inputs:
                counts[path] += 1
                path.write_text('changed after validation')
            return data
        with patch.object(Path, 'read_bytes', read_once):
            state = module.prepare(self.run, module.load(self.run), self.original, self.guards)
        self.assertEqual(list(counts.values()), [1,1,1])
        directory = self.run/'candidates/baseline'
        for name, path in [('candidate',self.original),('guards',self.guards),('rubric',self.rubric)]:
            self.assertEqual((directory/name).read_bytes(), inputs[path])
        self.assertEqual(state['pending']['candidate_hash'], hashlib.sha256(inputs[self.original]).hexdigest())

    def test_round_limit_and_no_reinitialization(self):
        """Spend every improvement round before attempting a sixth and a reset."""
        self.score('baseline')
        self.candidate.write_text('better one'); self.score('one',3.3)
        for i in range(2,6):
            self.candidate.write_text('better '+str(i)); self.score('r'+str(i),3.3+i*.05)
        self.cli('begin',self.run,'six',ok=False)
        self.cli('init',self.run,self.original,self.rubric,'--deadline',self.deadline+60,ok=False)

    def test_pair_cannot_change_deadline_or_skip_recording(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        self.deadline += 60
        result = self.pair('baseline',self.original)
        self.assertNotEqual(result.returncode,0)
        self.assertIn('dispatch differs from frozen run limits or panel',result.stderr)
        self.assertFalse((self.run/'calls.jsonl').exists())

    def test_prepared_admission_enforces_frozen_budget_and_deadline(self):
        """Start from admissible prepared state so missing preparation cannot mask a limit bypass."""
        self.cli('begin',self.run,'baseline')
        self.cli('prepare',self.run,self.original,self.guards)
        module = self.controller()
        state = module.load(self.run)
        frozen = {'candidate':state['pending']['candidate_hash'], 'rubric':state['pending']['rubric_hash']}
        before = (self.run/'iterations.jsonl').read_bytes()
        with module.locked(self.run):
            admitted = module.admit(self.run,'baseline',frozen,self.deadline,14,state['seats'])
            self.assertEqual(admitted['pending']['phase'],'prepared')
            for deadline, budget in [(self.deadline,13),(self.deadline,16),(self.deadline+60,14)]:
                with self.subTest(deadline=deadline,budget=budget):
                    with self.assertRaisesRegex(ValueError,'dispatch differs from frozen run limits or panel'):
                        module.admit(self.run,'baseline',frozen,deadline,budget,state['seats'])
        self.assertEqual((self.run/'iterations.jsonl').read_bytes(),before)
        self.assertFalse((self.run/'calls.jsonl').exists())

    def test_rubric_correction_can_rescore_an_original_with_failed_guards(self):
        self.guards.write_text(json.dumps([{'id':'tests','status':'fail','evidence':'known original defect'}]))
        self.score('baseline',3.0)
        previous = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        data = json.loads(self.rubric.read_text()); data['criteria'][0]['description'] = 'Corrected requirement'
        self.rubric.write_text(json.dumps(data))
        status = self.score('corrected-original',3.1,artifact=self.original,correction=previous)
        self.assertIsNone(status['correction'])
        self.assertEqual(status['stalls'],0)
        self.assertEqual(status['rounds'][-1]['decision'],'baseline retained')

    def test_correction_completes_both_rescores_before_target_success(self):
        self.score('baseline',3.0)
        self.candidate.write_text('best existing candidate'); self.score('better',3.5)
        previous = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        data = json.loads(self.rubric.read_text()); data['criteria'][0]['description'] = 'Corrected requirement'
        self.rubric.write_text(json.dumps(data))
        original = self.score('corrected-original',4,artifact=self.original,correction=previous)
        self.assertIsNone(original['stop_reason'])
        final = self.score('corrected-best',3.9)
        self.assertEqual(final['stop_reason'],'target reached')
        self.assertIsNone(final['correction'])
        self.assertEqual(len((self.run/'calls.jsonl').read_text().splitlines()),4)

    def correction_with_retained_best(self, original_score=3.0, stall=False):
        """Stage recalibration after an accepted candidate and an optional stalled edit."""
        self.score('baseline',3.0)
        self.candidate.write_text('retained best'); self.score('better',3.5)
        best = self.cli('status',self.run)['best']
        if stall:
            self.candidate.write_text('rejected candidate'); self.score('rejected',3.1)
            self.candidate.write_text('retained best')
        previous = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        data = json.loads(self.rubric.read_text()); data['criteria'][0]['description'] = 'Corrected requirement'
        self.rubric.write_text(json.dumps(data))
        self.score('corrected-original',original_score,artifact=self.original,correction=previous)
        return best

    def test_accepted_correction_best_preserves_stall_count(self):
        self.correction_with_retained_best(stall=True)
        status = self.score('corrected-best',3.5)
        self.assertTrue(status['rounds'][-1]['accepted'])
        self.assertEqual(status['stalls'],1)
        self.assertIsNone(status['stop_reason'])

    def test_rejected_correction_best_preserves_stall_count(self):
        self.correction_with_retained_best(original_score=3.6,stall=True)
        status = self.score('corrected-best',3.5)
        self.assertFalse(status['rounds'][-1]['accepted'])
        self.assertEqual(status['stalls'],1)
        self.assertIsNone(status['stop_reason'])

    def test_stopped_correction_retains_the_previous_best_and_rubric(self):
        best = self.correction_with_retained_best()
        status = self.cli('stop',self.run,'host stopped')
        self.assertEqual(status['best'],best)
        self.assertTrue(status['correction']['incomplete'])
        self.assertFalse(status['best']['target_met'])

    def test_expired_correction_status_persists_the_previous_best(self):
        """Expire unfinished recalibration, then reload it after restoring the clock."""
        import contextlib, io
        best = self.correction_with_retained_best()
        module = self.controller()
        with patch.object(module.time,'time',return_value=self.deadline+1), contextlib.redirect_stdout(io.StringIO()):
            module.main(['status',str(self.run)])
        status = self.cli('status',self.run)
        self.assertEqual(status['stop_reason'],'elapsed time limit')
        self.assertEqual(status['best'],best)
        self.assertTrue(status['correction']['incomplete'])

    def test_delivery_stop_keeps_the_first_terminal_reason(self):
        self.score('baseline',4)
        status = self.cli('stop',self.run,'delivery complete')
        self.assertEqual(status['stop_reason'],'target reached')

    def test_late_correction_best_does_not_promote_provisional_success(self):
        self.score('baseline',3.0)
        self.candidate.write_text('retained best');self.score('better',3.5)
        previous = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        data = json.loads(self.rubric.read_text());data['criteria'][0]['description'] = 'Corrected requirement'
        self.rubric.write_text(json.dumps(data))
        self.score('corrected-original',4,artifact=self.original,correction=previous)
        status = self.score('corrected-best',3.9,late=True)
        self.assertEqual(status['stop_reason'],'elapsed time limit')
        self.assertFalse(status['best']['target_met'])
        self.assertEqual(status['best']['score'],87.5)
        self.assertEqual(status['best']['rubric_sha256'],previous)
        self.assertTrue(status['correction']['incomplete'])

    def test_resume_after_retaining_assessment_before_journal_commit(self):
        """Recover retained assessment bytes without reserving another judge pair."""
        status = self.score('baseline',interrupted=True)
        self.assertEqual(len(status['rounds']),1)
        self.assertEqual(len((self.run/'calls.jsonl').read_text().splitlines()),1)

    def test_resume_after_freezing_inputs_before_journal_commit(self):
        """Reuse matching frozen inputs after an interrupted preparation checkpoint."""
        self.cli('begin',self.run,'baseline')
        spec = importlib.util.spec_from_file_location('interrupted_prepare',self.scripts/'refinement-run.py')
        module = importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
        with patch.object(module,'persist',side_effect=OSError('interrupted checkpoint')):
            with self.assertRaises(OSError):
                module.prepare(self.run,module.load(self.run),self.original,self.guards)
        status = self.cli('prepare',self.run,self.original,self.guards)
        self.assertEqual(status['pending']['phase'],'prepared')
        self.assertFalse((self.run/'calls.jsonl').exists())

    def test_invalid_rubric_cannot_consume_judge_calls(self):
        self.cli('begin',self.run,'baseline')
        rubric = json.loads(self.rubric.read_text()); rubric['criteria'][0]['weight'] = 99
        self.rubric.write_text(json.dumps(rubric))
        self.cli('prepare',self.run,self.original,self.guards,ok=False)
        self.assertFalse((self.run/'calls.jsonl').exists())
        data = self.rubric.read_text().replace('"target": 95', '"target": 95, "target": 96')
        data = data.replace('"weight": 99', '"weight": 100')
        self.rubric.write_text(data)
        self.cli('prepare',self.run,self.original,self.guards,ok=False)
        self.assertFalse((self.run/'calls.jsonl').exists())

    def test_external_calls_leave_scoring_capacity_and_ids_cannot_collide(self):
        self.cli('reserve',self.run,'research',12)
        before = (self.run/'calls.jsonl').read_bytes()
        self.cli('reserve',self.run,'overspend',1,ok=False)
        self.cli('begin',self.run,'research',ok=False)
        self.assertEqual((self.run/'calls.jsonl').read_bytes(),before)

    def test_expired_assessment_cannot_claim_target_success(self):
        """Record completed judge results after expiry without reporting target success."""
        self.run = self.base/'short-run'; self.run.mkdir()
        self.deadline = time.time()+10  # A slow macOS runner needs more than 2.5 seconds for the pair.
        init_state = self.cli('init',self.run,self.original,self.rubric,'--deadline',self.deadline,'--claude','claude:claude-fixed','--codex','codex:codex-fixed')
        self.assertEqual((init_state['max_calls'], init_state['max_rounds'], init_state['max_stalls']), (30, 8, 3))
        self.budget = init_state['max_calls']
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        self.assertEqual(self.pair('baseline',self.original).returncode,0)
        manifest = json.loads((self.run/'baseline/manifest.json').read_text())
        assessment = {'artifact_sha256':manifest['hashes']['candidate'],'guards':json.loads(self.guards.read_text()),'judges':[
            {'provider':provider,'model':provider+'-fixed','effort':'high','rubric_sha256':manifest['hashes']['rubric'],'artifact_sha256':manifest['hashes']['candidate'],'criteria':[{'id':'correctness','score':4,'evidence':'inert checks'}],'blockers':[]} for provider in ('claude','codex')]}
        path = self.base/'late-assessment.json';path.write_text(json.dumps(assessment))
        time.sleep(max(0,self.deadline-time.time())+.05)
        status = self.cli('record',self.run,path)
        self.assertEqual(status['stop_reason'],'elapsed time limit')
        self.assertFalse(status['rounds'][-1]['target_met'])

    def test_failed_pair_stops_run_without_accepting_single_success(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        result = self.pair('baseline',self.original,FAIL_CODEX='1')
        self.assertNotEqual(result.returncode,0)
        self.assertIn('provider',self.cli('status',self.run)['stop_reason'])
        self.cli('begin',self.run,'retry',ok=False)

    def test_oversized_request_is_refused_before_any_reservation(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        self.prompt.write_text('judge request ' * 2000)
        before = (self.run/'iterations.jsonl').read_bytes()
        result = self.pair('baseline',self.original,OCTOPUS_REFINEMENT_CONTEXT_BUDGET='3000')
        self.assertNotEqual(result.returncode,0)
        self.assertIn('judge request does not fit',result.stderr)
        self.assertIn('OCTOPUS_REFINEMENT_CONTEXT_BUDGET',result.stderr)
        self.assertIn('Nothing was reserved',result.stderr)
        self.assertFalse((self.run/'calls.jsonl').exists())
        self.assertFalse((self.run/'baseline').exists())
        self.assertEqual((self.run/'iterations.jsonl').read_bytes(),before)
        # The default judge budget admits the same request under the same pair ID.
        result = self.pair('baseline',self.original)
        self.assertEqual(result.returncode,0,result.stderr)

    def test_refusal_before_launch_keeps_run_open_for_a_new_pair(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        result = self.pair('baseline',self.original,REFUSE_ALL='1')
        self.assertNotEqual(result.returncode,0)
        self.assertIn('refused before launch: budget refused',result.stderr)
        self.assertIn('new pair ID',result.stderr)
        manifest = json.loads((self.run/'baseline'/'manifest.json').read_text())
        self.assertEqual(manifest['state'],'refused')
        status = self.cli('status',self.run)
        self.assertIsNone(status['stop_reason'])
        self.assertEqual(status['pending']['phase'],'prepared')
        self.assertEqual(status['pending']['refused_pairs'],['baseline'])
        self.assertEqual(status['stalls'],0)
        # The refused reservation stays spent and its pair ID is never reused.
        self.assertEqual(sum(json.loads(l)['calls'] for l in (self.run/'calls.jsonl').read_text().splitlines()),2)
        self.assertNotEqual(self.pair('baseline',self.original).returncode,0)
        result = self.pair('baseline-2',self.original)
        self.assertEqual(result.returncode,0,result.stderr)
        manifest = json.loads((self.run/'baseline-2'/'manifest.json').read_text())
        self.assertEqual(manifest['rubric_version'],1)
        assessment = {'artifact_sha256':manifest['hashes']['candidate'],'guards':json.loads(self.guards.read_text()),'judges':[
            {'provider':provider,'model':provider+'-fixed','effort':'high','rubric_sha256':manifest['hashes']['rubric'],
             'artifact_sha256':manifest['hashes']['candidate'],'criteria':[{'id':'correctness','score':3.2,'evidence':'inert'}],'blockers':[]}
            for provider in ('claude','codex')]}
        path = self.base/'assessment.json'; path.write_text(json.dumps(assessment))
        status = self.cli('record',self.run,path)
        self.assertEqual(status['rounds'][-1]['pair_id'],'baseline-2')
        self.assertEqual(status['rounds'][-1]['calls_consumed'],4)
        self.assertEqual(status['best']['round'],0)

    def test_refusal_mixed_with_provider_failure_still_stops_run(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        result = self.pair('baseline',self.original,FAIL_CODEX='1',SLOW_CLAUDE_REFUSAL='1')
        self.assertNotEqual(result.returncode,0)
        self.assertIn('seat 1 exited 1',result.stderr)
        self.assertIn('provider',self.cli('status',self.run)['stop_reason'])

    def test_refusal_waits_for_a_launched_sibling_before_deciding(self):
        """A sibling that already launched decides the outcome, never a cancellation."""
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        result = self.pair('baseline',self.original,REFUSE_CLAUDE='1',SLOW_CODEX='1')
        self.assertNotEqual(result.returncode,0)
        manifest = json.loads((self.run/'baseline'/'manifest.json').read_text())
        self.assertEqual((manifest['state'],manifest['exit_codes']),('failed',[2,1]))
        self.assertIn('seat 1 exited 1',result.stderr)
        self.assertIn('provider',self.cli('status',self.run)['stop_reason'])

    def test_refusal_with_a_finished_sibling_keeps_run_open(self):
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        result = self.pair('baseline',self.original,REFUSE_CLAUDE='1',SLOW_CODEX='0')
        self.assertNotEqual(result.returncode,0)
        manifest = json.loads((self.run/'baseline'/'manifest.json').read_text())
        self.assertEqual((manifest['state'],manifest['exit_codes']),('refused',[2,0]))
        status = self.cli('status',self.run)
        self.assertIsNone(status['stop_reason'])
        self.assertEqual(status['pending']['phase'],'prepared')

    def test_status_reopens_a_refusal_interrupted_before_its_journal_step(self):
        """A saved refused manifest with the round still judging must stay resumable."""
        self.cli('begin',self.run,'baseline'); self.cli('prepare',self.run,self.original,self.guards)
        module = self.controller()
        state = module.load(self.run)
        frozen = {'candidate':state['pending']['candidate_hash'], 'rubric':state['pending']['rubric_hash']}
        entry = {'reservation_id':'baseline','pair_id':'baseline','kind':'pair','calls':2,'budget_version':0,
                 'deadline':self.deadline,'max_calls':14,'hashes':frozen,'seats':state['seats'],
                 'rubric_version':1,'state':'reserved','score_validated':False}
        with module.locked(self.run):
            state = module.admit(self.run,'baseline',frozen,self.deadline,14,state['seats'])
            with (self.run/'calls.jsonl').open('a') as stream:
                stream.write(json.dumps(entry) + '\n')
            module.dispatched(self.run,state,entry)
        (self.run/'baseline').mkdir()
        manifest = self.run/'baseline'/'manifest.json'
        manifest.write_text(json.dumps({'pair_id':'baseline','state':'reserved'}))
        self.assertEqual(self.cli('status',self.run)['pending']['phase'],'judging')
        manifest.write_text(json.dumps({'pair_id':'baseline','state':'refused','refusals':['seat 0 refused before launch: budget']}))
        status = self.cli('status',self.run)
        self.assertEqual(status['pending']['phase'],'prepared')
        self.assertEqual(status['pending']['refused_pairs'],['baseline'])
        self.assertIsNone(status['stop_reason'])
        # The pair helper's own finalizer may run after status reopened the round.
        self.assertTrue(module.refuse(self.run,'baseline','seat 0 refused before launch: budget'))
        status = self.cli('status',self.run)
        self.assertIsNone(status['stop_reason'])
        self.assertEqual((status['pending']['phase'],status['pending']['refused_pairs']),('prepared',['baseline']))
        self.assertEqual(self.pair('baseline-2',self.original).returncode,0)
        # A late finalizer after redispatch must not stop the run either.
        self.assertTrue(module.refuse(self.run,'baseline','late finalizer'))
        self.assertIsNone(self.cli('status',self.run)['stop_reason'])
        # Nor after the replacement pair has been recorded and the round closed.
        manifest = json.loads((self.run/'baseline-2'/'manifest.json').read_text())
        assessment = {'artifact_sha256':manifest['hashes']['candidate'],'guards':json.loads(self.guards.read_text()),'judges':[
            {'provider':provider,'model':provider+'-fixed','effort':'high','rubric_sha256':manifest['hashes']['rubric'],
             'artifact_sha256':manifest['hashes']['candidate'],'criteria':[{'id':'correctness','score':3.2,'evidence':'inert'}],'blockers':[]}
            for provider in ('claude','codex')]}
        path = self.base/'assessment.json'; path.write_text(json.dumps(assessment))
        self.assertIsNone(self.cli('record',self.run,path)['pending'])
        self.assertTrue(module.refuse(self.run,'baseline','delayed finalizer'))
        status = self.cli('status',self.run)
        self.assertIsNone(status['stop_reason'])
        self.assertEqual(status['best']['round'],0)

    def test_intermediate_acceptance_from_low_baseline_and_equal_score_deficit_reduction(self):
        """Accept intermediate progress from a low baseline while keeping target_met strict."""
        self.run = self.base/'low-baseline'; self.run.mkdir()
        self.rubric.write_text(json.dumps({
            'schema_version': 1, 'target': 95,
            'criteria': [
                {'id': 'correctness', 'description': 'Works', 'weight': 50, 'minimum': 3,
                 'anchors': {str(i): str(i) for i in range(5)}},
                {'id': 'completeness', 'description': 'Complete', 'weight': 50, 'minimum': 3,
                 'anchors': {str(i): str(i) for i in range(5)}},
            ],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        self.budget = 30
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 30, '--max-rounds', 8, '--max-stalls', 3,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        # Baseline: 50/100 with 4 criterion failures and 5 blockers.
        base = self.score_custom('baseline', [
            {'criteria': {'correctness': 2.0, 'completeness': 2.0}, 'blockers': ['b1', 'b2', 'b3']},
            {'criteria': {'correctness': 2.0, 'completeness': 2.0}, 'blockers': ['b4', 'b5']},
        ])
        self.assertEqual(base['best']['score'], 50.0)
        self.assertEqual(base['best']['blocker_count'], 5)
        self.assertEqual(len(base['best']['criterion_failures']), 4)
        self.assertFalse(base['best']['target_met'])

        # Round 1: 50 -> 55 with remaining criterion failures & blockers is accepted; stalls stay 0.
        self.candidate.write_text('v1: improved score')
        r1 = self.score_custom('r1', [
            {'criteria': {'correctness': 2.2, 'completeness': 2.2}, 'blockers': ['b1', 'b2', 'b3']},
            {'criteria': {'correctness': 2.2, 'completeness': 2.2}, 'blockers': ['b4', 'b5']},
        ])
        self.assertEqual(r1['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(r1['stalls'], 0)
        self.assertEqual(r1['best']['score'], 55.0)
        self.assertFalse(r1['best']['target_met'])
        self.assertIsNone(r1['stop_reason'])

        # Round 2: equal score (55) with fewer blockers (5 -> 3) is accepted.
        self.candidate.write_text('v2: fewer blockers at same score')
        r2 = self.score_custom('r2', [
            {'criteria': {'correctness': 2.2, 'completeness': 2.2}, 'blockers': ['b1', 'b2']},
            {'criteria': {'correctness': 2.2, 'completeness': 2.2}, 'blockers': ['b4']},
        ])
        self.assertEqual(r2['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(r2['stalls'], 0)
        self.assertEqual(r2['best']['blocker_count'], 3)
        self.assertFalse(r2['best']['target_met'])

        # Round 3: equal score (55), equal blockers (3), fewer criterion failures (4 -> 2) is accepted.
        self.candidate.write_text('v3: cleared correctness minimum at same score')
        r3 = self.score_custom('r3', [
            {'criteria': {'correctness': 3.0, 'completeness': 1.4}, 'blockers': ['b1', 'b2']},
            {'criteria': {'correctness': 3.0, 'completeness': 1.4}, 'blockers': ['b4']},
        ])
        self.assertEqual(r3['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(r3['stalls'], 0)
        self.assertEqual(r3['best']['criterion_failures'], ['claude:completeness', 'codex:completeness'])
        self.assertFalse(r3['best']['target_met'])

        # Round 4: equal score, equal blockers, equal criterion failures -> rejected (stall).
        self.candidate.write_text('v4: no verified deficit reduction')
        r4 = self.score_custom('r4', [
            {'criteria': {'correctness': 3.0, 'completeness': 1.4}, 'blockers': ['b1', 'b2']},
            {'criteria': {'correctness': 3.0, 'completeness': 1.4}, 'blockers': ['b4']},
        ])
        self.assertEqual(r4['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(r4['stalls'], 1)

        # Round 5: meets all strict target conditions -> target reached.
        self.candidate.write_text('v5: target met')
        r5 = self.score_custom('r5', [
            {'criteria': {'correctness': 3.9, 'completeness': 3.9}, 'blockers': []},
            {'criteria': {'correctness': 3.9, 'completeness': 3.9}, 'blockers': []},
        ])
        self.assertEqual(r5['rounds'][-1]['decision'], 'accepted')
        self.assertTrue(r5['best']['target_met'])
        self.assertEqual(r5['stop_reason'], 'target reached')

    def test_intermediate_rejects_criterion_regression_and_more_blockers(self):
        """Reject higher scores that regress a passing criterion or increase blockers."""
        self.run = self.base/'no-regress'; self.run.mkdir()
        self.rubric.write_text(json.dumps({
            'schema_version': 1, 'target': 95,
            'criteria': [
                {'id': 'correctness', 'description': 'Works', 'weight': 50, 'minimum': 3,
                 'anchors': {str(i): str(i) for i in range(5)}},
                {'id': 'completeness', 'description': 'Complete', 'weight': 50, 'minimum': 3,
                 'anchors': {str(i): str(i) for i in range(5)}},
            ],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        self.budget = 20
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 5, '--max-stalls', 3,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [
            {'criteria': {'correctness': 3.2, 'completeness': 1.6}, 'blockers': ['b1']},
            {'criteria': {'correctness': 3.2, 'completeness': 1.6}, 'blockers': ['b2']},
        ])
        # Higher score (77.5 > 60) but correctness regresses below minimum 3.
        self.candidate.write_text('regresses correctness')
        r1 = self.score_custom('r1', [
            {'criteria': {'correctness': 2.6, 'completeness': 3.6}, 'blockers': ['b1']},
            {'criteria': {'correctness': 3.2, 'completeness': 3.6}, 'blockers': ['b2']},
        ])
        self.assertEqual(r1['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(r1['best']['score'], 60.0)
        self.assertEqual(r1['stalls'], 1)
        # Higher score (70 > 60) with no criterion regression, but blocker count rises 2 -> 3.
        self.candidate.write_text('adds blocker')
        r2 = self.score_custom('r2', [
            {'criteria': {'correctness': 3.2, 'completeness': 2.4}, 'blockers': ['b1', 'b3']},
            {'criteria': {'correctness': 3.2, 'completeness': 2.4}, 'blockers': ['b2']},
        ])
        self.assertEqual(r2['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(r2['best']['score'], 60.0)
        self.assertEqual(r2['stalls'], 2)

    def test_intermediate_accepts_progress_with_wide_disagreement_while_target_met_stays_false(self):
        """Accept intermediate progress with disagreement > 10 without granting target_met."""
        self.run = self.base/'disagreement-progress'; self.run.mkdir()
        self.rubric.write_text(json.dumps({
            'schema_version': 1, 'target': 85,
            'criteria': [{'id': 'correctness', 'description': 'Works', 'weight': 100, 'minimum': 3,
                          'anchors': {str(i): str(i) for i in range(5)}}],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        self.budget = 20
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 5, '--max-stalls', 3,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [
            {'criteria': {'correctness': 2.0}},
            {'criteria': {'correctness': 2.0}},
        ])
        # 50/50 -> 60/75 (disagreement = 15 > 10): accepted intermediate progress, target_met False.
        self.candidate.write_text('v1: 60 vs 75')
        r1 = self.score_custom('r1', [
            {'criteria': {'correctness': 2.4}},
            {'criteria': {'correctness': 3.0}},
        ])
        self.assertEqual(r1['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(r1['best']['score'], 60.0)
        self.assertEqual(r1['stalls'], 0)
        self.assertFalse(r1['best']['target_met'])
        self.assertIsNone(r1['stop_reason'])
        # 85/97.5 meets score target (85) with 0 blockers/failures, but disagreement 12.5 > 10 keeps target_met False.
        self.candidate.write_text('v2: 85 vs 97.5')
        r2 = self.score_custom('r2', [
            {'criteria': {'correctness': 3.4}},
            {'criteria': {'correctness': 3.9}},
        ])
        self.assertEqual(r2['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(r2['best']['score'], 85.0)
        self.assertFalse(r2['best']['target_met'])
        self.assertIsNone(r2['stop_reason'])

    def test_configurable_round_and_stall_limits_and_legacy_compat(self):
        """Support --max-rounds up to 50, --max-stalls 0..20, and legacy 2-stall ledgers."""
        bad_run = self.base/'bad-limits'; bad_run.mkdir()
        for extra in [('--max-rounds', 51), ('--max-rounds', 0), ('--max-stalls', -1), ('--max-stalls', 21)]:
            with self.subTest(extra=extra):
                self.cli('init', bad_run, self.original, self.rubric, '--deadline', self.deadline,
                         *extra, '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed', ok=False)

        self.run = self.base/'no-stall-run'; self.run.mkdir()
        self.budget = 20
        init_state = self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                              '--max-calls', 20, '--max-rounds', 20, '--max-stalls', 0,
                              '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.assertEqual((init_state['max_rounds'], init_state['max_stalls']), (20, 0))
        self.score('baseline', 3.2)
        for idx in range(1, 5):
            self.candidate.write_text(f'stalled-{idx}')
            status = self.score(f'stall-{idx}', 3.0)
            self.assertEqual(status['stalls'], idx)
            self.assertIsNone(status['stop_reason'])
        # Run stays open past 4 stalls and accepts a later genuine improvement.
        self.candidate.write_text('breakthrough')
        improved = self.score('round-5', 3.5)
        self.assertEqual(improved['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(improved['stalls'], 0)

        # Default --max-stalls 3 stops at 3 stalls with "3-round stall".
        self.run = self.base/'three-stall-run'; self.run.mkdir()
        self.budget = 20
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.2)
        for idx in range(1, 3):
            self.candidate.write_text(f'three-stall-{idx}')
            status = self.score(f's{idx}', 3.0)
            self.assertIsNone(status['stop_reason'])
        self.candidate.write_text('three-stall-3')
        stopped = self.score('s3', 3.0)
        self.assertEqual(stopped['stop_reason'], '3-round stall')

        # Legacy ledger without max_stalls defaults to two-round stall.
        legacy = self.base/'legacy-run'; legacy.mkdir()
        self.run = legacy
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        journal = legacy / 'iterations.jsonl'
        records = [json.loads(line) for line in journal.read_text().splitlines()]
        for rec in records:
            rec['state'].pop('max_stalls', None)
        journal.write_text('\n'.join(json.dumps(r) for r in records) + '\n')
        self.budget = 14
        self.score('baseline', 3.2)
        self.candidate.write_text('legacy-1'); self.score('l1', 3.0)
        self.candidate.write_text('legacy-2'); legacy_stop = self.score('l2', 3.0)
        self.assertEqual(legacy_stop['stop_reason'], 'two-round stall')

    def test_extend_reopens_run_preserves_history_and_rejects_abuse_or_tampering(self):
        """Extend soft-stopped runs monotonically while failing closed on tampering."""
        self.run = self.base/'extend-run'; self.run.mkdir()
        d0 = time.time() + 60
        self.deadline = d0
        self.budget = 8
        init_state = self.cli('init', self.run, self.original, self.rubric, '--deadline', d0,
                              '--max-calls', 8, '--max-rounds', 3, '--max-stalls', 2,
                              '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('stall-a'); self.score('r1', 2.8)
        self.candidate.write_text('stall-b'); stalled = self.score('r2', 2.9)
        self.assertEqual(stalled['stop_reason'], 'two-round stall')
        prior_calls = (self.run / 'calls.jsonl').read_bytes()
        prior_best = stalled['best']

        # Reject invalid extension arguments.
        for bad_args in [
            ('--reason', '   '),
            ('--reason', 'x' * 2001),
            ('--reason', 'shrink deadline', '--deadline', d0 - 10),
            ('--reason', 'shrink calls', '--max-calls', 6),
            ('--reason', 'shrink rounds', '--max-rounds', 2),
            ('--reason', 'too many rounds', '--max-rounds', 51),
            ('--reason', 'bad stalls high', '--max-stalls', 21),
            ('--reason', 'bad stalls low', '--max-stalls', -1),
        ]:
            with self.subTest(bad_args=bad_args):
                self.cli('extend', self.run, *bad_args, ok=False)

        # Valid extension reopens the stall-stopped run and preserves all prior evidence.
        d1 = d0 + 120
        ext = self.cli('extend', self.run, '--reason', 'User authorized more budget',
                       '--deadline', d1, '--max-calls', 14, '--max-rounds', 6, '--max-stalls', 3)
        self.assertIsNone(ext['stop_reason'])
        self.assertEqual(ext['stalls'], 0)
        self.assertEqual((ext['deadline'], ext['max_calls'], ext['max_rounds'], ext['max_stalls']), (d1, 14, 6, 3))
        self.assertEqual(ext['original_sha256'], init_state['original_sha256'])
        self.assertEqual(ext['started_at'], init_state['started_at'])
        self.assertEqual(ext['seats'], init_state['seats'])
        self.assertEqual(ext['best'], prior_best)
        self.assertEqual(len(ext['extensions']), 1)
        self.assertEqual((self.run / 'calls.jsonl').read_bytes(), prior_calls)

        # No-op extension on an open run is rejected.
        self.cli('extend', self.run, '--reason', 'no change', ok=False)

        # Extension while a round is pending is rejected.
        self.cli('begin', self.run, 'r3')
        self.cli('extend', self.run, '--reason', 'while pending', '--max-calls', 16, ok=False)

        # Complete r3 under the extended limits and verify call ledger continuity.
        self.deadline = d1
        self.budget = 14
        self.candidate.write_text('extended-improvement')
        self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertEqual(self.pair('r3', self.candidate).returncode, 0)
        manifest = json.loads((self.run / 'r3/manifest.json').read_text())
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(self.guards.read_text()),
            'judges': [{
                'provider': p, 'model': p + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': 3.5, 'evidence': 'inert checks'}],
                'blockers': [],
            } for p in ('claude', 'codex')],
        }
        ap = self.base / 'r3-assessment.json'; ap.write_text(json.dumps(assessment))
        rec = self.cli('record', self.run, ap)
        self.assertEqual(rec['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(rec['rounds'][-1]['calls_consumed'], 8)
        self.assertEqual(rec['best']['score'], 87.5)
        call_rows = [json.loads(line) for line in (self.run / 'calls.jsonl').read_text().splitlines()]
        self.assertEqual([r['max_calls'] for r in call_rows], [8, 8, 8, 14])

        # Verify load() still fails closed on tampering in iterations.jsonl or calls.jsonl.
        module = self.controller()
        good_journal = (self.run / 'iterations.jsonl').read_bytes()
        good_calls = (self.run / 'calls.jsonl').read_bytes()

        # 1) Unauthorized limit mutation on a non-budget-extended event.
        rows = [json.loads(line) for line in good_journal.decode().splitlines()]
        rows[-1]['state']['max_calls'] = 99
        (self.run / 'iterations.jsonl').write_text('\n'.join(json.dumps(r) for r in rows) + '\n')
        with self.assertRaisesRegex(ValueError, 'run limits or original changed'):
            module.load(self.run)
        (self.run / 'iterations.jsonl').write_bytes(good_journal)

        # 2) Unauthorized call entry with forged limit pair.
        forged_call = dict(call_rows[-1], pair_id='forged', max_calls=99)
        (self.run / 'calls.jsonl').write_text(good_calls.decode() + json.dumps(forged_call) + '\n')
        with self.assertRaisesRegex(ValueError, 'call ledger differs'):
            module.load(self.run)

        # 3) Out-of-order call entry reverting to an earlier limit pair after extension.
        reverted_call = dict(call_rows[0], pair_id='reverted')
        (self.run / 'calls.jsonl').write_text(good_calls.decode() + json.dumps(reverted_call) + '\n')
        with self.assertRaisesRegex(ValueError, 'call ledger differs'):
            module.load(self.run)
        (self.run / 'calls.jsonl').write_bytes(good_calls)

        # Cannot extend a run that reached target.
        target_run = self.base / 'target-reached-run'; target_run.mkdir()
        self.run = target_run
        self.deadline = time.time() + 90
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        done = self.score('baseline', 4.0)
        self.assertEqual(done['stop_reason'], 'target reached')
        self.cli('extend', self.run, '--reason', 'after target', '--max-calls', 20, ok=False)

        # Cannot extend a run stopped by provider failure.
        failed_run = self.base / 'provider-failed-run'; failed_run.mkdir()
        self.run = failed_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('begin', self.run, 'baseline')
        self.cli('prepare', self.run, self.original, self.guards)
        self.assertNotEqual(self.pair('baseline', self.original, FAIL_CODEX='1').returncode, 0)
        self.cli('extend', self.run, '--reason', 'after provider failure', '--max-calls', 20, ok=False)

        # Cannot extend if the resulting limits still lack capacity for another round or 2 calls.
        cap_run = self.base / 'cap-run'; cap_run.mkdir()
        self.run = cap_run
        self.budget = 4
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 4, '--max-rounds', 1,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('cap-r1')
        at_limit = self.score('r1', 3.2)
        self.assertEqual(at_limit['stop_reason'], 'improvement round limit')
        # Raising max_rounds without raising max_calls fails (4/4 calls spent).
        self.cli('extend', self.run, '--reason', 'rounds only', '--max-rounds', 3, ok=False)
        # Raising max_calls without raising max_rounds fails (next_round 2 > 1).
        self.cli('extend', self.run, '--reason', 'calls only', '--max-calls', 8, ok=False)
        # Raising both succeeds.
        reopened = self.cli('extend', self.run, '--reason', 'both raised', '--max-rounds', 3, '--max-calls', 8)
        self.assertIsNone(reopened['stop_reason'])

    def test_forged_journal_transitions_exact_types_and_sticky_terminal_states(self):
        """Reject forged extensions, rewritten history, sticky-stop clears, and bad numeric types."""
        module = self.controller()
        self.cli('reserve', self.run, 'res1', 12)
        journal_path = self.run / 'iterations.jsonl'
        calls_path = self.run / 'calls.jsonl'
        good_journal = journal_path.read_bytes()
        good_calls = calls_path.read_bytes()

        # Probe 1 (Astra P1-1): relabel reservation event as budget-extended and bump max_calls to 99.
        rows = [json.loads(line) for line in good_journal.decode().splitlines()]
        rows[-1]['event'] = 'budget-extended'
        rows[-1]['state']['max_calls'] = 99
        journal_path.write_text('\n'.join(json.dumps(r) for r in rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        journal_path.write_bytes(good_journal)

        # Probe 2 (Astra P1-1): alter legitimate extension limit & clear rounds/best/next_round.
        self.cli('extend', self.run, '--reason', 'legit extend', '--max-calls', 16)
        ext_journal = journal_path.read_bytes()
        rows = [json.loads(line) for line in ext_journal.decode().splitlines()]
        tampered = json.loads(json.dumps(rows))
        tampered[-1]['state']['max_calls'] = 99
        journal_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        tampered = json.loads(json.dumps(rows))
        tampered[-1]['state']['next_round'] = 1
        journal_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        journal_path.write_bytes(ext_journal)

        # Probe 3 (Astra P2-10): boolean sequence / schema_version, float max_calls, dup keys, NaN.
        for mutate_name, mutate in [
            ('bool_seq', lambda rs: rs[0].update(sequence=False)),
            ('bool_schema', lambda rs: rs[0]['state'].update(schema_version=True)),
            ('float_max_calls', lambda rs: rs[0]['state'].update(max_calls=14.0)),
            ('bool_stalls', lambda rs: rs[0]['state'].update(stalls=False)),
        ]:
            with self.subTest(mutate=mutate_name):
                bad_rows = json.loads(json.dumps(rows))
                mutate(bad_rows)
                journal_path.write_text('\n'.join(json.dumps(r) for r in bad_rows) + '\n')
                with self.assertRaises(ValueError):
                    module.load(self.run)
        # Duplicate JSON key and NaN constant in iterations.jsonl.
        journal_path.write_text(ext_journal.decode().replace('"schema_version": 1', '"schema_version": 1, "schema_version": 1', 1))
        with self.assertRaisesRegex(ValueError, 'duplicate JSON key'):
            module.load(self.run)
        journal_path.write_text(ext_journal.decode().replace('"stalls": 0', '"stalls": NaN', 1))
        with self.assertRaisesRegex(ValueError, 'invalid JSON constant'):
            module.load(self.run)
        journal_path.write_bytes(ext_journal)

        # Float max_calls, duplicate key, and NaN in calls.jsonl.
        call_rows = [json.loads(line) for line in good_calls.decode().splitlines()]
        bad_call = dict(call_rows[0], max_calls=14.0)
        calls_path.write_text(json.dumps(bad_call) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        calls_path.write_text(good_calls.decode().replace('"calls": 12', '"calls": 12, "calls": 12', 1))
        with self.assertRaisesRegex(ValueError, 'duplicate JSON key'):
            module.load(self.run)
        calls_path.write_text(good_calls.decode().replace('"calls": 12', '"calls": Infinity', 1))
        with self.assertRaisesRegex(ValueError, 'invalid JSON constant'):
            module.load(self.run)
        calls_path.write_bytes(good_calls)

        # Probe 4 (Opus P2-5): forged "stopped" record clearing stop_reason after "target reached".
        t_run = self.base / 'sticky-target'; t_run.mkdir()
        self.run = t_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 4.0)
        t_journal = self.run / 'iterations.jsonl'
        t_rows = [json.loads(line) for line in t_journal.read_text().splitlines()]
        forged_state = json.loads(json.dumps(t_rows[-1]['state']))
        forged_state['stop_reason'] = None
        t_rows.append({'event': 'stopped', 'sequence': len(t_rows), 'time': time.time(), 'state': forged_state})
        t_journal.write_text('\n'.join(json.dumps(r) for r in t_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

        # Probe 5 (Astra P1-1): altering retained best's failure keys / blocker count fails closed.
        b_run = self.base / 'tamper-best'; b_run.mkdir()
        self.run = b_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 2.8, blockers=['real blocker'])
        b_journal = self.run / 'iterations.jsonl'
        b_good = b_journal.read_bytes()
        b_rows = [json.loads(line) for line in b_good.decode().splitlines()]
        b_rows[-1]['state']['best']['blocker_count'] = 0
        b_rows[-1]['state']['best']['blocker_counts'] = {'claude': 0, 'codex': 0}
        b_rows[-1]['state']['best']['criterion_failures'] = []
        b_journal.write_text('\n'.join(json.dumps(r) for r in b_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        b_journal.write_bytes(b_good)

        # Monotonic max_stalls: 0 -> N tightening is refused; N -> 0 loosening is allowed.
        z_run = self.base / 'monotonic-stalls'; z_run.mkdir()
        self.run = z_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5, '--max-stalls', 0,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('extend', self.run, '--reason', 'tighten 0 to 3', '--max-stalls', 3, ok=False)
        n_run = self.base / 'loosen-stalls'; n_run.mkdir()
        self.run = n_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5, '--max-stalls', 3,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('extend', self.run, '--reason', 'tighten 3 to 2', '--max-stalls', 2, ok=False)
        loosened = self.cli('extend', self.run, '--reason', 'disable stalls', '--max-stalls', 0)
        self.assertEqual(loosened['max_stalls'], 0)

    def test_authoritative_call_ledger_reconciliation_and_crash_recovery(self):
        """Reject reduced, deleted, truncated, or restamped call entries; recover interrupted writes."""
        module = self.controller()
        self.score('baseline', 3.0)
        self.cli('extend', self.run, '--reason', 'ext 1', '--max-calls', 16)
        self.budget = 16
        self.candidate.write_text('v1')
        self.score('r1', 3.2)
        self.cli('extend', self.run, '--reason', 'ext 2', '--max-calls', 18)
        self.budget = 18
        self.candidate.write_text('v2')
        self.score('r2', 3.4)

        calls_path = self.run / 'calls.jsonl'
        good_calls = calls_path.read_bytes()
        rows = [json.loads(line) for line in good_calls.decode().splitlines()]

        # 1) Reduce paired reservation calls 2 -> 1.
        tampered = json.loads(json.dumps(rows))
        tampered[1]['calls'] = 1
        calls_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

        # 2) Restamp latest reservation with preceding limit (18 -> 16) or budget_version (2 -> 1).
        tampered = json.loads(json.dumps(rows))
        tampered[-1]['max_calls'] = 16
        calls_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        tampered = json.loads(json.dumps(rows))
        tampered[-1]['budget_version'] = 1
        tampered[-1]['max_calls'] = 16
        calls_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

        # 3) Truncate last calls.jsonl entry.
        calls_path.write_text('\n'.join(json.dumps(r) for r in rows[:-1]) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

        # 4) Delete calls.jsonl entirely.
        calls_path.unlink()
        with self.assertRaises(ValueError):
            module.load(self.run)
        calls_path.write_bytes(good_calls)

        # 5) Crash recovery: trailing valid uncommitted external reservation is counted and reconciled.
        trailing = {
            'reservation_id': 'crashed-ext', 'pair_id': 'crashed-ext', 'kind': 'external',
            'calls': 4, 'budget_version': 2, 'deadline': self.deadline, 'max_calls': 18,
        }
        calls_path.write_text(good_calls.decode() + json.dumps(trailing) + '\n')
        status = self.cli('status', self.run)
        self.assertEqual(status['calls_consumed'], 10)
        self.assertEqual(status['reservations'][-1]['reservation_id'], 'crashed-ext')

        # 6) Legacy ledger (no reservations key) still rejects missing/truncated calls.jsonl.
        leg = self.base / 'legacy-calls-check'; leg.mkdir()
        self.run = leg
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('leg-v1')
        self.score('r1', 3.2)
        j_path = self.run / 'iterations.jsonl'
        j_rows = [json.loads(line) for line in j_path.read_text().splitlines()]
        for rec in j_rows:
            rec['state'].pop('reservations', None)
            rec['state'].pop('calls_consumed', None)
        j_path.write_text('\n'.join(json.dumps(r) for r in j_rows) + '\n')
        c_path = self.run / 'calls.jsonl'
        c_lines = c_path.read_text().splitlines()
        # Intact legacy ledger loads cleanly.
        self.assertEqual(len(module.load(self.run)['rounds']), 2)
        # Deleting last line fails closed.
        c_path.write_text(c_lines[0] + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

    def test_rubric_correction_provisional_target_and_live_expiry_extend(self):
        """Never expose best.target_met=true mid-correction; refuse expired correction extend directly."""
        self.score('baseline', 3.0)
        self.candidate.write_text('retained best')
        self.score('better', 3.5)
        previous = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        data = json.loads(self.rubric.read_text())
        data['criteria'][0]['description'] = 'Corrected requirement'
        self.rubric.write_text(json.dumps(data))
        mid = self.score('corrected-original', 4.0, artifact=self.original, correction=previous)
        self.assertEqual(mid['correction']['phase'], 'best')
        self.assertIsNone(mid['stop_reason'])
        # Astra P1-3: both trajectory and best must keep target_met=False until correction completes.
        self.assertFalse(mid['best']['target_met'])
        self.assertFalse(mid['rounds'][-1]['target_met'])
        status = self.cli('status', self.run)
        self.assertFalse(status['best']['target_met'])

        # Opus P2-2: direct extend after deadline expiry mid-correction (without calling status first) must fail.
        module = self.controller()
        with patch.object(module.time, 'time', return_value=self.deadline + 10):
            with self.assertRaisesRegex(ValueError, 'incomplete rubric correction'):
                module.extend(self.run, module.load(self.run), 'extend expired correction',
                              deadline=self.deadline + 120)

        # Completing correction-best before deadline promotes corrected-original to target_met=True.
        final = self.score('corrected-best', 3.9)
        self.assertIsNone(final['correction'])
        self.assertEqual(final['stop_reason'], 'target reached')
        self.assertTrue(final['best']['target_met'])
        self.assertTrue(final['rounds'][-2]['target_met'])

    def test_terminal_failure_persists_across_expiry_and_reconciles_failed_manifests(self):
        """Provider failure stays non-extendable even after expiry or interrupted manifest save."""
        module = self.controller()
        # 1) Provider failure occurring after deadline still sets terminal_failure=True and blocks extend.
        self.cli('begin', self.run, 'baseline')
        self.cli('prepare', self.run, self.original, self.guards)
        self.assertEqual(self.pair('baseline', self.original).returncode, 0)
        with patch.object(module.time, 'time', return_value=self.deadline + 5):
            aborted = module.abort(self.run, module.PROVIDER_FAILURE_REASON)
        self.assertEqual(aborted['stop_reason'], 'elapsed time limit')
        self.assertTrue(aborted['terminal_failure'])
        self.cli('extend', self.run, '--reason', 'try reopen after expired failure',
                 '--deadline', self.deadline + 120, ok=False)

        # 2) Interrupted failed manifest (before abort journaled) reconciled by status, stop, and extend.
        for first_cmd in ('status', 'stop', 'extend'):
            with self.subTest(first_cmd=first_cmd):
                f_run = self.base / f'failed-manifest-{first_cmd}'; f_run.mkdir()
                self.run = f_run
                self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                         '--max-calls', 14, '--max-rounds', 5,
                         '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
                self.cli('begin', self.run, 'baseline')
                self.cli('prepare', self.run, self.original, self.guards)
                st = module.load(self.run)
                frozen = {'candidate': st['pending']['candidate_hash'], 'rubric': st['pending']['rubric_hash']}
                entry = {
                    'reservation_id': 'baseline', 'pair_id': 'baseline', 'kind': 'pair', 'calls': 2,
                    'budget_version': 0, 'deadline': self.deadline, 'max_calls': 14,
                    'hashes': frozen, 'seats': st['seats'], 'rubric_version': 1,
                    'state': 'reserved', 'score_validated': False,
                }
                with module.locked(self.run):
                    st = module.admit(self.run, 'baseline', frozen, self.deadline, 14, st['seats'])
                    with (self.run / 'calls.jsonl').open('a') as stream:
                        stream.write(json.dumps(entry) + '\n')
                    module.dispatched(self.run, st, entry)
                (self.run / 'baseline').mkdir()
                (self.run / 'baseline' / 'manifest.json').write_text(
                    json.dumps({'pair_id': 'baseline', 'state': 'failed', 'exit_codes': [0, 1]}))
                if first_cmd == 'status':
                    res = self.cli('status', self.run)
                    self.assertTrue(res['terminal_failure'])
                    self.assertIsNone(res['pending'])
                    self.assertEqual(res['stop_reason'], module.PROVIDER_FAILURE_REASON)
                elif first_cmd == 'stop':
                    res = self.cli('stop', self.run, 'manual pause')
                    self.assertTrue(res['terminal_failure'])
                    self.assertIsNone(res['pending'])
                else:
                    self.cli('extend', self.run, '--reason', 'try reopen', '--max-calls', 20, ok=False)
                # In all cases, extend must be refused.
                self.cli('extend', self.run, '--reason', 'reopen failed run', '--max-calls', 20, ok=False)

        # 3) Interrupted failed manifest reconciled AFTER deadline preserves elapsed time limit AND terminal_failure.
        ef_run = self.base / 'expired-failed-manifest'; ef_run.mkdir()
        self.run = ef_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('begin', self.run, 'baseline')
        self.cli('prepare', self.run, self.original, self.guards)
        st = module.load(self.run)
        frozen = {'candidate': st['pending']['candidate_hash'], 'rubric': st['pending']['rubric_hash']}
        entry = {
            'reservation_id': 'baseline', 'pair_id': 'baseline', 'kind': 'pair', 'calls': 2,
            'budget_version': 0, 'deadline': self.deadline, 'max_calls': 14,
            'hashes': frozen, 'seats': st['seats'], 'rubric_version': 1,
            'state': 'reserved', 'score_validated': False,
        }
        with module.locked(self.run):
            st = module.admit(self.run, 'baseline', frozen, self.deadline, 14, st['seats'])
            with (self.run / 'calls.jsonl').open('a') as stream:
                stream.write(json.dumps(entry) + '\n')
            module.dispatched(self.run, st, entry)
        (self.run / 'baseline').mkdir()
        (self.run / 'baseline' / 'manifest.json').write_text(
            json.dumps({'pair_id': 'baseline', 'state': 'failed', 'exit_codes': [0, 1]}))
        with patch.object(module.time, 'time', return_value=self.deadline + 5):
            with module.locked(self.run):
                reconciled = module.reconcile(self.run, module.load(self.run))
        self.assertEqual(reconciled['stop_reason'], 'elapsed time limit')
        self.assertTrue(reconciled['terminal_failure'])
        self.assertIsNone(reconciled['pending'])
        self.cli('extend', self.run, '--reason', 'reopen expired failed manifest',
                 '--deadline', self.deadline + 120, ok=False)

    def test_exact_score_per_provider_blockers_disagreement_resolution_and_legacy_best(self):
        """Enforce exact scores, per-provider blockers, equal-score target resolution, and legacy best."""
        # 1) Astra P1-5: resolving disagreement at unchanged score 95 with max_disagreement=0 reaches target.
        d_run = self.base / 'disagreement-resolve'; d_run.mkdir()
        self.run = d_run
        self.rubric.write_text(json.dumps({
            'schema_version': 1, 'target': 95, 'max_disagreement': 0,
            'criteria': [{'id': 'correctness', 'description': 'Works', 'weight': 100, 'minimum': 3,
                          'anchors': {str(i): str(i) for i in range(5)}}],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        self.budget = 20
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [{'criteria': {'correctness': 3.2}}, {'criteria': {'correctness': 3.2}}])
        self.candidate.write_text('95 vs 100')
        r1 = self.score_custom('r1', [{'criteria': {'correctness': 3.8}}, {'criteria': {'correctness': 4.0}}])
        self.assertEqual(r1['rounds'][-1]['decision'], 'accepted')
        self.assertFalse(r1['best']['target_met'])
        self.candidate.write_text('95 vs 95 resolved')
        r2 = self.score_custom('r2', [{'criteria': {'correctness': 3.8}}, {'criteria': {'correctness': 3.8}}])
        self.assertEqual(r2['rounds'][-1]['decision'], 'accepted')
        self.assertTrue(r2['best']['target_met'])
        self.assertEqual(r2['stop_reason'], 'target reached')

        # 2) Astra P1-5 in correction-best: equal score resolving disagreement is accepted.
        cb_run = self.base / 'corr-best-disagreement'; cb_run.mkdir()
        self.run = cb_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [{'criteria': {'correctness': 3.0}}, {'criteria': {'correctness': 3.0}}])
        self.candidate.write_text('kept-best')
        self.score_custom('r1', [{'criteria': {'correctness': 3.5}}, {'criteria': {'correctness': 3.5}}])
        prev_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rdata = json.loads(self.rubric.read_text())
        rdata['criteria'][0]['description'] = 'Corrected strict rubric'
        self.rubric.write_text(json.dumps(rdata))
        self.score_custom('corr-orig', [{'criteria': {'correctness': 3.8}}, {'criteria': {'correctness': 4.0}}],
                          artifact=self.original, correction=prev_hash)
        res = self.score_custom('corr-best', [{'criteria': {'correctness': 3.8}}, {'criteria': {'correctness': 3.8}}])
        self.assertEqual(res['rounds'][-1]['decision'], 'accepted')
        self.assertTrue(res['best']['target_met'])
        self.assertEqual(res['stop_reason'], 'target reached')

        # 2b) correction-best cannot replace a target-meeting corrected-original with a disagreement-failing candidate.
        cb2_run = self.base / 'corr-best-keep-passing-orig'; cb2_run.mkdir()
        self.run = cb2_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [{'criteria': {'correctness': 3.0}}, {'criteria': {'correctness': 3.0}}])
        self.candidate.write_text('kept-best-2')
        self.score_custom('r1', [{'criteria': {'correctness': 3.5}}, {'criteria': {'correctness': 3.5}}])
        prev_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rdata = json.loads(self.rubric.read_text())
        rdata['criteria'][0]['description'] = 'Corrected strict rubric 2'
        self.rubric.write_text(json.dumps(rdata))
        mid2 = self.score_custom('corr-orig', [{'criteria': {'correctness': 3.8}}, {'criteria': {'correctness': 3.8}}],
                                 artifact=self.original, correction=prev_hash)
        self.assertFalse(mid2['best']['target_met'])
        res2 = self.score_custom('corr-best', [{'criteria': {'correctness': 3.9}}, {'criteria': {'correctness': 4.0}}])
        self.assertEqual(res2['rounds'][-1]['decision'], 'rejected')
        self.assertTrue(res2['best']['target_met'])
        self.assertEqual(res2['best']['artifact_sha256'], mid2['original_sha256'])
        self.assertEqual(res2['stop_reason'], 'target reached')

        # 3) Astra P2-6: display rounding (3.8 vs 3.799999999 -> both 95.0) must reject actual regression.
        ex_run = self.base / 'exact-score'; ex_run.mkdir()
        self.run = ex_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        base = self.score_custom('baseline', [
            {'criteria': {'correctness': 3.8}, 'blockers': ['b1']},
            {'criteria': {'correctness': 3.8}, 'blockers': []},
        ])
        self.assertEqual(base['best']['score'], 95.0)
        self.assertEqual(base['best']['score_exact'], '95/1')
        self.candidate.write_text('slightly lower 3.799999999')
        reg = self.score_custom('r1', [
            {'criteria': {'correctness': 3.799999999}, 'blockers': []},
            {'criteria': {'correctness': 3.799999999}, 'blockers': []},
        ])
        self.assertEqual(reg['rounds'][-1]['score'], 95.0)
        self.assertEqual(reg['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(reg['best']['round'], 0)

        # 4) Opus P2-1: per-provider blocker counts reject blockers jumping between judges.
        bp_run = self.base / 'per-provider-blockers'; bp_run.mkdir()
        self.run = bp_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [
            {'criteria': {'correctness': 2.0}, 'blockers': []},
            {'criteria': {'correctness': 2.0}, 'blockers': ['codex blocker']},
        ])
        # Moving blocker from codex (1->0) to claude (0->1) with higher score must be rejected.
        self.candidate.write_text('moved blocker to claude')
        moved = self.score_custom('r1', [
            {'criteria': {'correctness': 2.4}, 'blockers': ['claude blocker']},
            {'criteria': {'correctness': 2.4}, 'blockers': []},
        ])
        self.assertEqual(moved['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(moved['best']['round'], 0)

        # 5) Opus N-1: legacy best missing deficit fields reconstructs them from validated score.json.
        leg_run = self.base / 'legacy-best-reconstruct'; leg_run.mkdir()
        self.run = leg_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score_custom('baseline', [
            {'criteria': {'correctness': 2.0}, 'blockers': ['b1']},
            {'criteria': {'correctness': 2.0}, 'blockers': ['b2']},
        ])
        j_path = self.run / 'iterations.jsonl'
        j_rows = [json.loads(line) for line in j_path.read_text().splitlines()]
        for key in ('blocker_count', 'blocker_counts', 'criterion_failures', 'score_exact',
                    'strict_target_eligible', 'score_report'):
            j_rows[-1]['state']['best'].pop(key, None)
        j_path.write_text('\n'.join(json.dumps(r) for r in j_rows) + '\n')
        self.candidate.write_text('improved with same baseline deficits')
        acc = self.score_custom('r1', [
            {'criteria': {'correctness': 2.5}, 'blockers': ['b1']},
            {'criteria': {'correctness': 2.5}, 'blockers': ['b2']},
        ])
        self.assertEqual(acc['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(acc['best']['score'], 62.5)

    def test_interrupted_baseline_recovery_refused_exhausted_extend_and_correction_reserve(self):
        """Recover interrupted baselines, refused-exhausted rounds, correction reserve, selective stalls, late target."""
        # 1) Astra P2-7: interrupted baseline resumes baseline assessment after extend.
        ib_run = self.base / 'interrupted-baseline'; ib_run.mkdir()
        self.run = ib_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('begin', self.run, 'baseline')
        self.cli('prepare', self.run, self.original, self.guards)
        stopped = self.cli('stop', self.run, 'manual pause')
        self.assertIsNone(stopped['best'])
        self.assertEqual(stopped['next_round'], 1)
        self.cli('extend', self.run, '--reason', 'resume baseline')
        # Wrong candidate bytes on resumed baseline must be rejected.
        self.cli('begin', self.run, 'baseline-wrong')
        self.cli('prepare', self.run, self.candidate, self.guards, ok=False)
        self.cli('stop', self.run, 'abort wrong bytes')
        self.cli('extend', self.run, '--reason', 'resume with original')
        resumed = self.score('baseline-retry', 4.0, artifact=self.original)
        self.assertEqual(resumed['rounds'][-1]['decision'], 'baseline retained')
        self.assertEqual(resumed['best']['score'], 100.0)
        self.assertTrue(resumed['best']['target_met'])
        self.assertEqual(resumed['stop_reason'], 'target reached')
        self.assertEqual(resumed['next_round'], 3)

        # 2) Astra P2-8 Path A: refused before launch with exhausted budget extends directly while pending.
        rf_run = self.base / 'refused-exhausted-direct'; rf_run.mkdir()
        self.run = rf_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.cli('reserve', self.run, 'research-10', 10)
        self.candidate.write_text('refused candidate bytes')
        self.cli('begin', self.run, 'r1')
        self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertNotEqual(self.pair('r1', self.candidate, REFUSE_ALL='1').returncode, 0)
        # All 14 calls are now spent; redispatch fails, direct extend succeeds preserving pending!
        self.assertNotEqual(self.pair('r1-retry', self.candidate).returncode, 0)
        ext = self.cli('extend', self.run, '--reason', 'more calls after refusal', '--max-calls', 16)
        self.assertEqual(ext['pending']['phase'], 'prepared')
        self.assertEqual(ext['pending']['refused_pairs'], ['r1'])
        self.budget = 16
        self.assertEqual(self.pair('r1-retry', self.candidate).returncode, 0)
        manifest = json.loads((self.run / 'r1-retry' / 'manifest.json').read_text())
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(self.guards.read_text()),
            'judges': [{
                'provider': p, 'model': p + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': 3.5, 'evidence': 'inert checks'}],
                'blockers': [],
            } for p in ('claude', 'codex')],
        }
        ap = self.base / 'r1-retry-assess.json'; ap.write_text(json.dumps(assessment))
        rec = self.cli('record', self.run, ap)
        self.assertEqual(rec['rounds'][-1]['decision'], 'accepted')
        self.assertEqual(rec['calls_consumed'], 16)

        # 3) Astra P2-8 Path B: close -> extend -> prepare identical bytes is NOT rejected as unchanged.
        rf2_run = self.base / 'refused-exhausted-close'; rf2_run.mkdir()
        self.run = rf2_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.cli('reserve', self.run, 'research-10', 10)
        self.candidate.write_text('never-scored candidate')
        self.cli('begin', self.run, 'r1')
        self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertNotEqual(self.pair('r1', self.candidate, REFUSE_ALL='1').returncode, 0)
        self.cli('stop', self.run, 'close exhausted refused round')
        self.cli('extend', self.run, '--reason', 'extend after close', '--max-calls', 18)
        self.budget = 18
        self.cli('begin', self.run, 'r2')
        prep = self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertEqual(prep['pending']['phase'], 'prepared')

        # 4) Astra P2-9: reserve protects 4 calls during correction-original preparation and 2 during correction-best.
        cr_run = self.base / 'correction-reserve'; cr_run.mkdir()
        self.run = cr_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('distinct best')
        self.score('r1', 3.5)
        prev_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rdata = json.loads(self.rubric.read_text())
        rdata['criteria'][0]['description'] = 'Updated rubric'
        self.rubric.write_text(json.dumps(rdata))
        self.cli('begin', self.run, 'corr-orig')
        self.cli('prepare', self.run, self.original, self.guards)
        # 4 calls spent of 14; 4 must stay reserved for correction -> 8 fails, 6 succeeds!
        self.cli('reserve', self.run, 'too-big', 8, ok=False)
        self.cli('reserve', self.run, 'fits', 6)
        self.assertEqual(self.pair('corr-orig', self.original, correction=prev_hash).returncode, 0)
        # 12 spent of 14; 2 must stay reserved for correction-best -> 1 fails!
        self.cli('reserve', self.run, 'steal-best', 1, ok=False)

        # 5) Opus P2-3: selective stall reset in extend.
        ss_run = self.base / 'selective-stalls'; ss_run.mkdir()
        self.run = ss_run
        self.budget = 20
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 20, '--max-rounds', 8, '--max-stalls', 3,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.2)
        self.candidate.write_text('s1'); self.score('r1', 3.0)
        self.candidate.write_text('s2'); st = self.score('r2', 3.0)
        self.assertEqual(st['stalls'], 2)
        # Call-only extend on open run preserves stalls=2!
        ext1 = self.cli('extend', self.run, '--reason', 'more calls', '--max-calls', 24)
        self.assertEqual(ext1['stalls'], 2)
        # Changing max_stalls resets stalls=0!
        ext2 = self.cli('extend', self.run, '--reason', 'raise stalls', '--max-stalls', 4)
        self.assertEqual(ext2['stalls'], 0)

        # 6) Opus P2-4: refuse extend when retained best already met target late under current rubric.
        lt_run = self.base / 'late-target-extend'; lt_run.mkdir()
        self.run = lt_run
        self.budget = 14
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        late_status = self.score('baseline', 4.0, late=True)
        self.assertEqual(late_status['stop_reason'], 'elapsed time limit')
        self.assertFalse(late_status['best']['target_met'])
        res = self.cli('extend', self.run, '--reason', 'extend after late target',
                       '--deadline', self.deadline + 120, ok=False)
        self.assertIn('report the best candidate as late', res.stderr)
        # Late baseline BELOW target can still be extended cleanly.
        lt2_run = self.base / 'late-non-target-extend'; lt2_run.mkdir()
        self.run = lt2_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0, late=True)
        ok_ext = self.cli('extend', self.run, '--reason', 'extend late non-target',
                          '--deadline', self.deadline + 120)
        self.assertIsNone(ok_ext['stop_reason'])

        # 7) Astra P2-11: phase-4 extend bash block is executable (no literal optional brackets)
        #    and phase-3 instructs refreshing RUN_DEADLINE_UNIX and MAX_CALLS after extend.
        phase4 = (ROOT / 'skills/skill-refine/references/phase-4.md').read_text()
        self.assertNotIn('[--deadline', phase4)
        self.assertNotIn('[--max-calls', phase4)
        blocks = [b for b in phase4.split('```bash\n')[1:] if 'refinement-run.py" extend' in b]
        self.assertEqual(len(blocks), 1)
        cmd_block = blocks[0].split('\n```', 1)[0]
        syntax = subprocess.run(['bash', '-n', '-c', cmd_block], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)
        exec_env = dict(
            os.environ,
            OCTO_ROOT=str(ROOT),
            RUN_DIR=str(lt2_run),
            EXTENSION_REASON='executable phase-4 doc check',
            NEW_DEADLINE_UNIX=str(self.deadline + 240),
            NEW_MAX_CALLS='20',
            NEW_MAX_ROUNDS='8',
            NEW_MAX_STALLS='4',
        )
        exec_res = subprocess.run(['bash', '-eu', '-c', cmd_block], env=exec_env, capture_output=True, text=True)
        self.assertEqual(exec_res.returncode, 0, exec_res.stderr)
        self.assertEqual(json.loads(exec_res.stdout)['max_calls'], 20)
        phase3 = (ROOT / 'skills/skill-refine/references/phase-3.md').read_text()
        self.assertIn('RUN_DEADLINE_UNIX', phase3)
        self.assertIn('MAX_CALLS', phase3)
        self.assertIn('refinement-run.py extend', phase3)

    def _legacy_load(self, run_dir):
        """Return latest state dict and calls list from a self-contained pre-v12.1 fixture run."""
        j_path = run_dir / 'iterations.jsonl'
        records = [json.loads(line) for line in j_path.read_text().splitlines()]
        c_path = run_dir / 'calls.jsonl'
        call_rows = [json.loads(line) for line in c_path.read_text().splitlines()] if c_path.exists() else []
        return records, json.loads(json.dumps(records[-1]['state'])), call_rows

    def _legacy_persist(self, run_dir, state, event):
        """Append one exact pre-v12.1 journal record and refresh trajectory.json."""
        j_path = run_dir / 'iterations.jsonl'
        seq = len(j_path.read_text().splitlines()) if j_path.exists() else 0
        rec = {'event': event, 'sequence': seq, 'time': time.time(), 'state': state}
        with j_path.open('a') as stream:
            stream.write(json.dumps(rec, allow_nan=False) + '\n')
        (run_dir / 'trajectory.json').write_text(json.dumps(state['rounds'], indent=2) + '\n')
        return json.loads(json.dumps(state))

    def _legacy_close(self, run_dir, state, decision, result=None, accepted=False, baseline=False):
        """Close a pending round using exact pre-v12.1 (d2e52b47) schema and semantics."""
        pending = state['pending']
        c_path = run_dir / 'calls.jsonl'
        call_rows = [json.loads(line) for line in c_path.read_text().splitlines()] if c_path.exists() else []
        now = time.time()
        row = {
            'round': pending['round'],
            'pair_id': pending['pair_id'],
            'decision': decision,
            'accepted': accepted,
            'score': result['score'] if result else None,
            'target_met': bool(
                result and result['target_met'] and (accepted or baseline)
                and not state.get('correction') and now < state['deadline']
            ),
            'judges': result['judges'] if result else [],
            'artifact_sha256': pending.get('candidate_hash'),
            'rubric_sha256': pending.get('rubric_hash'),
            'score_report': pending.get('score_report'),
            'calls_consumed': sum(e['calls'] for e in call_rows),
            'elapsed_seconds': now - state['started_at'],
        }
        state['rounds'].append(row)
        if baseline or accepted:
            # Pre-v12.1 persisted provisional best.target_met=True even while correction was active.
            state['best'] = {
                'round': pending['round'],
                'score': result['score'],
                'artifact': pending['candidate'],
                'artifact_sha256': pending['candidate_hash'],
                'rubric_sha256': pending['rubric_hash'],
                'target_met': bool(result['target_met'] and now < state['deadline']),
            }
        if pending.get('purpose') != 'correction-best':
            if accepted:
                state['stalls'] = 0
            elif not baseline and pending['round'] > 0:
                state['stalls'] += 1
        if now >= state['deadline']:
            state['stop_reason'] = state['stop_reason'] or 'elapsed time limit'
            if state['best']:
                state['best']['target_met'] = False
        if not state.get('correction') and state['best'] and state['best'].get('target_met'):
            state['stop_reason'] = state['stop_reason'] or 'target reached'
            for prior in state['rounds']:
                if prior['round'] == state['best']['round']:
                    prior['target_met'] = True
        state['pending'] = None
        if not state['stop_reason']:
            if now >= state['deadline']:
                state['stop_reason'] = 'elapsed time limit'
            elif state['stalls'] >= 2:
                state['stop_reason'] = 'two-round stall'
            elif state['next_round'] > state['max_rounds']:
                state['stop_reason'] = 'improvement round limit'
        return self._legacy_persist(run_dir, state, decision)

    def legacy_init(self, run_dir, original, rubric, deadline, max_calls=14, max_rounds=5):
        """Initialize a self-contained pre-v12.1 (d2e52b47) run directory without calling git."""
        orig_bytes = Path(original).read_bytes()
        rub_bytes = Path(rubric).read_bytes()
        for name, data in (('original.snapshot', orig_bytes), ('rubric.snapshot', rub_bytes)):
            snap = run_dir / name
            snap.write_bytes(data)
            snap.chmod(0o400)
        state = {
            'schema_version': 1,
            'started_at': time.time() - 1.0,
            'deadline': float(deadline),
            'max_calls': max_calls,
            'max_rounds': max_rounds,
            'seats': [
                {'provider': 'claude:claude-fixed', 'effort': 'high'},
                {'provider': 'codex:codex-fixed', 'effort': 'high'},
            ],
            'original_sha256': hashlib.sha256(orig_bytes).hexdigest(),
            'rubric_path': str(Path(rubric).resolve()),
            'next_round': 0,
            'pending': None,
            'rounds': [],
            'best': None,
            'stalls': 0,
            'stop_reason': None,
            'correction': None,
        }
        return self._legacy_persist(run_dir, state, 'initialized')

    def legacy_begin(self, run_dir, pair_id):
        """Append an exact pre-v12.1 round-begun record."""
        _, state, _ = self._legacy_load(run_dir)
        state['pending'] = {'round': state['next_round'], 'pair_id': pair_id, 'phase': 'editing'}
        state['next_round'] += 1
        return self._legacy_persist(run_dir, state, 'round-begun')

    def legacy_prepare(self, run_dir, candidate, guards, rubric=None):
        """Freeze candidate/guards/rubric snapshots and append a pre-v12.1 candidate-prepared record."""
        _, state, call_rows = self._legacy_load(run_dir)
        rubric_path = Path(rubric or state['rubric_path'])
        cand_bytes = Path(candidate).read_bytes()
        guard_bytes = Path(guards).read_bytes()
        rub_bytes = rubric_path.read_bytes()
        cand_hash = hashlib.sha256(cand_bytes).hexdigest()
        rub_hash = hashlib.sha256(rub_bytes).hexdigest()
        scored = [e for e in call_rows if e.get('hashes', {}).get('rubric')]
        correction = state.get('correction')
        correcting_original = bool(
            scored and not correction
            and cand_hash == state['original_sha256']
            and rub_hash != scored[-1]['hashes']['rubric']
        )
        correcting_best = bool(correction and correction['phase'] == 'best')
        pending = state['pending']
        pending['purpose'] = (
            'correction-original' if correcting_original
            else 'correction-best' if correcting_best
            else 'ordinary'
        )
        directory = run_dir / 'candidates' / pending['pair_id']
        directory.mkdir(parents=True, mode=0o700, exist_ok=True)
        for fname, data in (('candidate', cand_bytes), ('guards', guard_bytes), ('rubric', rub_bytes)):
            snap = directory / fname
            snap.write_bytes(data)
            snap.chmod(0o400)
        pending.update(
            phase='prepared',
            candidate=str(directory / 'candidate'),
            candidate_hash=cand_hash,
            guards=str(directory / 'guards'),
            rubric_hash=rub_hash,
        )
        return self._legacy_persist(run_dir, state, 'candidate-prepared')

    def legacy_reserve_external(self, run_dir, call_id, count, write_journal=True, include_kind=True):
        """Append a pre-v12.1 external call row (no reservation_id/budget_version) and optional journal record."""
        _, state, _ = self._legacy_load(run_dir)
        entry = {
            'pair_id': call_id,
            'calls': count,
            'deadline': state['deadline'],
            'max_calls': state['max_calls'],
        }
        if include_kind:
            entry['kind'] = 'external'
        with (run_dir / 'calls.jsonl').open('a') as stream:
            stream.write(json.dumps(entry, allow_nan=False) + '\n')
        if write_journal:
            return self._legacy_persist(run_dir, state, 'external-call-reserved')
        return state

    def legacy_dispatch_pair(self, run_dir, pair_id, artifact, rubric=None, correction=None,
                             write_journal=True, manifest_state='raw-results'):
        """Write pre-v12.1 calls.jsonl pair row, pair snapshots, manifest.json, and optional pair-reserved."""
        _, state, call_rows = self._legacy_load(run_dir)
        rubric_path = Path(rubric or state['rubric_path'])
        prompt_bytes = self.prompt.read_bytes()
        cand_bytes = Path(artifact).read_bytes()
        rub_bytes = rubric_path.read_bytes()
        hashes = {
            'prompt': hashlib.sha256(prompt_bytes).hexdigest(),
            'candidate': hashlib.sha256(cand_bytes).hexdigest(),
            'rubric': hashlib.sha256(rub_bytes).hexdigest(),
        }
        scored = [e for e in call_rows if e.get('hashes', {}).get('rubric')]
        prev_ver = scored[-1].get('rubric_version', 1) if scored else 1
        entry = {
            'pair_id': pair_id,
            'calls': 2,
            'deadline': state['deadline'],
            'max_calls': state['max_calls'],
            'hashes': hashes,
            'seats': state['seats'],
            'rubric_version': prev_ver + 1 if correction else prev_ver,
            'state': 'reserved',
            'score_validated': False,
        }
        if correction:
            entry['rubric_correction'] = {
                'previous_sha256': correction,
                'new_sha256': hashes['rubric'],
                'reason': 'repair an omitted criterion',
            }
        with (run_dir / 'calls.jsonl').open('a') as stream:
            stream.write(json.dumps(entry, allow_nan=False) + '\n')
        pair_dir = run_dir / pair_id
        pair_dir.mkdir(mode=0o700, exist_ok=True)
        for fname, data in (('request.txt', prompt_bytes), ('candidate', cand_bytes), ('rubric', rub_bytes)):
            snap = pair_dir / fname
            snap.write_bytes(data)
            snap.chmod(0o400)
        manifest = dict(entry, state=manifest_state)
        if manifest_state == 'raw-results':
            manifest['exit_codes'] = [0, 0]
        (pair_dir / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
        if write_journal:
            if correction:
                state['correction'] = {
                    'phase': 'original',
                    'best': dict(state['best']),
                    'rubric_hash': hashes['rubric'],
                }
            state['pending']['phase'] = 'judging'
            return self._legacy_persist(run_dir, state, 'pair-reserved')
        return state

    def legacy_score(self, run_dir, name, value, artifact, deadline=None, budget=14, correction=None, blockers=None):
        """Run one complete pre-v12.1 begin -> prepare -> dispatch -> record cycle offline."""
        self.legacy_begin(run_dir, name)
        self.legacy_prepare(run_dir, artifact, self.guards, rubric=self.rubric)
        self.legacy_dispatch_pair(run_dir, name, artifact, rubric=self.rubric, correction=correction)
        _, state, _ = self._legacy_load(run_dir)
        pending = state['pending']
        pair_dir = run_dir / pending['pair_id']
        manifest = json.loads((pair_dir / 'manifest.json').read_text())
        rubric_bytes = (pair_dir / 'rubric').read_bytes()
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(Path(pending['guards']).read_text()),
            'judges': [{
                'provider': p,
                'model': p + '-fixed',
                'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': value, 'evidence': 'inert legacy checks'}],
                'blockers': blockers or [],
            } for p in ('claude', 'codex')],
        }
        assess_bytes = json.dumps(assessment).encode('utf-8')
        val_path = pair_dir / 'validated-assessment.json'
        val_path.write_bytes(assess_bytes)
        val_path.chmod(0o400)
        engine = self.controller().scoring()
        full_result = engine.evaluate(
            engine.load_json(rubric_bytes),
            engine.load_json(assess_bytes),
            pending['rubric_hash'],
            pending['candidate_hash'],
        )
        # Pre-v12.1 score.json did not include score_exact, blocker_counts, or max_disagreement.
        legacy_result = {
            k: v for k, v in full_result.items()
            if k not in ('score_exact', 'blocker_counts', 'max_disagreement')
        }
        report = pair_dir / 'score.json'
        report.write_text(json.dumps(legacy_result, indent=2) + '\n')
        pending['score_report'] = str(report)
        best = state['best']
        baseline = pending['round'] == 0 or bool(manifest.get('rubric_correction'))
        eligible = (
            not legacy_result['criterion_failures']
            and not legacy_result['blockers']
            and not legacy_result['failed_guards']
            and legacy_result['disagreement'] <= 10
        )
        accepted = (
            not baseline and eligible and best is not None
            and best['rubric_sha256'] == pending['rubric_hash']
            and legacy_result['score'] > best['score']
            and time.time() < state['deadline']
        )
        if manifest.get('rubric_correction'):
            if state['correction']['best']['artifact_sha256'] == state['original_sha256']:
                state['correction'] = None
            else:
                state['correction']['phase'] = 'best'
        elif pending.get('purpose') == 'correction-best':
            state['correction'] = None
        decision = 'baseline retained' if baseline else 'accepted' if accepted else 'rejected'
        return self._legacy_close(run_dir, state, decision, legacy_result, accepted, baseline)

    def legacy_stop(self, run_dir, reason):
        """Stop a pre-v12.1 run: closing a pending round persists event == stop_reason (e.g. 'rejected')."""
        _, state, _ = self._legacy_load(run_dir)
        state['stop_reason'] = state['stop_reason'] or reason
        if state.get('correction'):
            state['correction']['incomplete'] = True
            state['best'] = dict(state['correction']['best'], target_met=False)
        if state['pending']:
            return self._legacy_close(run_dir, state, state['stop_reason'])
        return self._legacy_persist(run_dir, state, 'stopped')

    def test_p1_1_legacy_upgrade_migrates_and_blocks_budget_replenishment(self):
        """Upgraded pre-v12.1 legacy runs journal a one-time migration and bind spent calls immutably."""
        module = self.controller()

        # 1) Create a pre-v12.1 legacy run with baseline (2), external reserve (4), and r1 (2) = 8/14 calls.
        leg_run = self.base / 'legacy-v12-upgrade'; leg_run.mkdir()
        d0 = time.time() + 120
        self.legacy_init(leg_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(leg_run, 'baseline', 3.0, self.original, d0, 14)
        self.legacy_reserve_external(leg_run, 'ext1', 4)
        self.candidate.write_text('legacy-r1')
        self.legacy_score(leg_run, 'r1', 3.4, self.candidate, d0, 14)

        pre_rows = [json.loads(line) for line in (leg_run / 'iterations.jsonl').read_text().splitlines()]
        self.assertNotIn('reservations', pre_rows[-1]['state'])

        # Missing/truncated calls.jsonl BEFORE migration must refuse upgrade/load!
        calls_path = leg_run / 'calls.jsonl'
        orig_calls_bytes = calls_path.read_bytes()
        calls_lines = orig_calls_bytes.decode().splitlines()
        calls_path.write_text('\n'.join([calls_lines[0], calls_lines[2]]) + '\n')  # dropped ext1!
        self.cli('reserve', leg_run, 'ext2', 2, ok=False)
        calls_path.unlink()
        self.cli('reserve', leg_run, 'ext2', 2, ok=False)
        calls_path.write_bytes(orig_calls_bytes)

        # Now run a mutating HEAD command (`reserve ext2 2`): must emit legacy-migrated first!
        after = self.cli('reserve', leg_run, 'ext2', 2)
        self.assertEqual(after['calls_consumed'], 10)
        self.assertEqual([r['pair_id'] for r in after['reservations']], ['baseline', 'ext1', 'r1', 'ext2'])
        post_rows = [json.loads(line) for line in (leg_run / 'iterations.jsonl').read_text().splitlines()]
        self.assertEqual([r['event'] for r in post_rows[-2:]], ['legacy-migrated', 'external-call-reserved'])
        self.assertEqual(post_rows[-2]['state']['calls_consumed'], 8)
        self.assertEqual(post_rows[-2]['state']['rounds'], pre_rows[-1]['state']['rounds'])
        self.assertEqual(post_rows[-2]['state']['best'], pre_rows[-1]['state']['best'])

        # Deleting ANY calls.jsonl row or reducing calls on upgraded run MUST fail closed!
        good_calls = calls_path.read_bytes()
        good_journal = (leg_run / 'iterations.jsonl').read_bytes()
        c_rows = [json.loads(l) for l in good_calls.decode().splitlines()]
        # Delete legacy ext1:
        calls_path.write_text('\n'.join(json.dumps(r) for r in [c_rows[0], c_rows[2], c_rows[3]]) + '\n')
        self.cli('status', leg_run, ok=False)
        self.cli('reserve', leg_run, 'replenish', 2, ok=False)
        # Reduce legacy ext1 calls 4 -> 1:
        reduced = json.loads(json.dumps(c_rows))
        reduced[1]['calls'] = 1
        calls_path.write_text('\n'.join(json.dumps(r) for r in reduced) + '\n')
        self.cli('status', leg_run, ok=False)
        # Modify legacy baseline rubric hash:
        bad_hash = json.loads(json.dumps(c_rows))
        bad_hash[0]['hashes']['rubric'] = '0' * 64
        calls_path.write_text('\n'.join(json.dumps(r) for r in bad_hash) + '\n')
        self.cli('status', leg_run, ok=False)
        calls_path.write_bytes(good_calls)

        # Forging a second legacy-migrated event in iterations.jsonl must fail closed!
        j_rows = [json.loads(l) for l in good_journal.decode().splitlines()]
        forged_mig = {
            'event': 'legacy-migrated',
            'sequence': len(j_rows),
            'time': time.time(),
            'state': json.loads(json.dumps(j_rows[-1]['state'])),
        }
        (leg_run / 'iterations.jsonl').write_text('\n'.join(json.dumps(r) for r in j_rows + [forged_mig]) + '\n')
        with self.assertRaises(ValueError):
            module.load(leg_run)
        (leg_run / 'iterations.jsonl').write_bytes(good_journal)

        # 2) Direct pair dispatch via HEAD refinement-pair.py on a legacy prepared round migrates first!
        leg_pair_run = self.base / 'legacy-v12-pair-upgrade'; leg_pair_run.mkdir()
        self.legacy_init(leg_pair_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_begin(leg_pair_run, 'baseline')
        self.legacy_prepare(leg_pair_run, self.original, self.guards)
        self.run = leg_pair_run
        self.deadline = d0
        self.budget = 14
        res = self.pair('baseline', self.original)
        self.assertEqual(res.returncode, 0, res.stderr)
        p_rows = [json.loads(l) for l in (leg_pair_run / 'iterations.jsonl').read_text().splitlines()]
        self.assertEqual([r['event'] for r in p_rows[-2:]], ['legacy-migrated', 'pair-reserved'])
        self.assertEqual(p_rows[-1]['state']['calls_consumed'], 2)

        # 3) Crashed legacy pre-v12.1 pair (written to calls.jsonl before pair-reserved) recovers cleanly!
        leg_crash = self.base / 'legacy-v12-crashed-pair'; leg_crash.mkdir()
        self.legacy_init(leg_crash, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_begin(leg_crash, 'baseline')
        prep = self.legacy_prepare(leg_crash, self.original, self.guards)
        legacy_pair_entry = {
            'pair_id': 'baseline', 'calls': 2, 'deadline': d0, 'max_calls': 14,
            'hashes': {'prompt': 'p' * 64, 'candidate': prep['pending']['candidate_hash'],
                       'rubric': prep['pending']['rubric_hash']},
            'seats': prep['seats'], 'rubric_version': 1, 'state': 'reserved', 'score_validated': False,
        }
        (leg_crash / 'calls.jsonl').write_text(json.dumps(legacy_pair_entry) + '\n')
        recovered = self.cli('status', leg_crash)
        self.assertEqual(recovered['pending']['phase'], 'judging')
        self.assertEqual(recovered['calls_consumed'], 2)
        self.assertEqual(recovered['reservations'][0]['pair_id'], 'baseline')
        # Subsequent load() succeeds and deleting calls.jsonl fails closed!
        self.assertEqual(module.load(leg_crash)['calls_consumed'], 2)
        (leg_crash / 'calls.jsonl').unlink()
        with self.assertRaises(ValueError):
            module.load(leg_crash)

    def test_p1_2_opus_p2_strict_stop_correction_and_target_reached_invariants(self):
        """Enforce strict stop->correction rollback, sticky incomplete, and bidirectional target reached."""
        module = self.controller()
        best = self.correction_with_retained_best()
        j_path = self.run / 'iterations.jsonl'
        mid_bytes = j_path.read_bytes()
        mid_rows = [json.loads(l) for l in mid_bytes.decode().splitlines()]

        # Opus P2-A: forged stopped event dropping correction to None (so extend could reopen!).
        bad_drop = json.loads(json.dumps(mid_rows[-1]['state']))
        bad_drop['stop_reason'] = 'manual stop'
        bad_drop['correction'] = None
        bad_drop['best'] = dict(best, target_met=False)
        j_path.write_text('\n'.join(json.dumps(r) for r in mid_rows + [
            {'event': 'stopped', 'sequence': len(mid_rows), 'time': time.time(), 'state': bad_drop}
        ]) + '\n')
        with self.assertRaisesRegex(ValueError, 'correction'):
            module.load(self.run)

        # Forged stopped event keeping correction.incomplete=False.
        bad_flag = json.loads(json.dumps(mid_rows[-1]['state']))
        bad_flag['stop_reason'] = 'manual stop'
        bad_flag['correction']['incomplete'] = False
        bad_flag['best'] = dict(best, target_met=False)
        j_path.write_text('\n'.join(json.dumps(r) for r in mid_rows + [
            {'event': 'stopped', 'sequence': len(mid_rows), 'time': time.time(), 'state': bad_flag}
        ]) + '\n')
        with self.assertRaisesRegex(ValueError, 'correction'):
            module.load(self.run)
        j_path.write_bytes(mid_bytes)

        # Genuine stop marks correction.incomplete=True; subsequent event cannot clear it!
        stopped = self.cli('stop', self.run, 'manual pause')
        self.assertTrue(stopped['correction']['incomplete'])
        stopped_bytes = j_path.read_bytes()
        s_rows = [json.loads(l) for l in stopped_bytes.decode().splitlines()]
        for clear_val in (None, dict(s_rows[-1]['state']['correction'], incomplete=False)):
            with self.subTest(clear_val=clear_val):
                bad_clear = json.loads(json.dumps(s_rows[-1]['state']))
                bad_clear['correction'] = clear_val
                j_path.write_text('\n'.join(json.dumps(r) for r in s_rows + [
                    {'event': 'stopped', 'sequence': len(s_rows), 'time': time.time(), 'state': bad_clear}
                ]) + '\n')
                with self.assertRaisesRegex(ValueError, 'sticky|correction'):
                    module.load(self.run)
        j_path.write_bytes(stopped_bytes)

        # Opus P2-B: CLI `stop RUN "target reached"` and forged stopped event claiming "target reached".
        tr_run = self.base / 'forged-target-stop'; tr_run.mkdir()
        self.run = tr_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.cli('stop', self.run, 'target reached', ok=False)
        t_path = self.run / 'iterations.jsonl'
        t_good = t_path.read_bytes()
        t_rows = [json.loads(l) for l in t_good.decode().splitlines()]
        # Variant 1: stop_reason="target reached" while best.target_met=False.
        forged1 = json.loads(json.dumps(t_rows[-1]['state']))
        forged1['stop_reason'] = 'target reached'
        t_path.write_text('\n'.join(json.dumps(r) for r in t_rows + [
            {'event': 'stopped', 'sequence': len(t_rows), 'time': time.time(), 'state': forged1}
        ]) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        # Variant 2: stop_reason="target reached" AND forged best.target_met=True on stopped event.
        forged2 = json.loads(json.dumps(t_rows[-1]['state']))
        forged2['stop_reason'] = 'target reached'
        forged2['best']['target_met'] = True
        forged2['best']['strict_target_eligible'] = True
        t_path.write_text('\n'.join(json.dumps(r) for r in t_rows + [
            {'event': 'stopped', 'sequence': len(t_rows), 'time': time.time(), 'state': forged2}
        ]) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        t_path.write_bytes(t_good)

        # Invalid correction invention on scored accepted event.
        self.candidate.write_text('normal-v1')
        self.score('r1', 3.3)
        t_rows2 = [json.loads(l) for l in t_path.read_text().splitlines()]
        t_rows2[-1]['state']['correction'] = {
            'phase': 'best', 'best': t_rows2[-1]['state']['best'],
            'rubric_hash': t_rows2[-1]['state']['best']['rubric_sha256'],
        }
        t_path.write_text('\n'.join(json.dumps(r) for r in t_rows2) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

    def test_p1_3_strict_pending_transitions_and_history_derived_baseline(self):
        """Reject mutated pending fields across all events and derive baseline strictly from history."""
        module = self.controller()
        self.score('baseline', 3.4)
        self.candidate.write_text('worse-candidate')
        self.cli('begin', self.run, 'r1')
        self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertEqual(self.pair('r1', self.candidate).returncode, 0)

        j_path = self.run / 'iterations.jsonl'
        good_journal = j_path.read_bytes()
        rows = [json.loads(l) for l in good_journal.decode().splitlines()]

        # 1) Tampering pending.baseline False -> True on pair-reserved fails closed.
        for mutate_name, fn in [
            ('flip_baseline', lambda p: p.update(baseline=True)),
            ('change_round', lambda p: p.update(round=0)),
            ('change_hash', lambda p: p.update(candidate_hash='0' * 64)),
            ('change_purpose', lambda p: p.update(purpose='correction-original')),
            ('stray_key', lambda p: p.update(injected='bad')),
        ]:
            with self.subTest(mutate=mutate_name):
                tampered = json.loads(json.dumps(rows))
                fn(tampered[-1]['state']['pending'])
                j_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
                with self.assertRaises(ValueError):
                    module.load(self.run)
        j_path.write_bytes(good_journal)

        # 2) Tampering pending on external-call-reserved fails closed.
        self.cli('reserve', self.run, 'ext-mid', 2)
        ext_journal = j_path.read_bytes()
        e_rows = [json.loads(l) for l in ext_journal.decode().splitlines()]
        e_rows[-1]['state']['pending']['baseline'] = True
        j_path.write_text('\n'.join(json.dumps(r) for r in e_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)
        j_path.write_bytes(ext_journal)

        # 3) Direct record() ignores in-memory pending['baseline']=True when best is already retained!
        manifest = json.loads((self.run / 'r1' / 'manifest.json').read_text())
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(self.guards.read_text()),
            'judges': [{
                'provider': p, 'model': p + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': 2.0, 'evidence': 'lower score'}],
                'blockers': [],
            } for p in ('claude', 'codex')],
        }
        ap = self.base / 'r1-worse-assessment.json'; ap.write_text(json.dumps(assessment))
        loaded = module.load(self.run)
        loaded['pending']['baseline'] = True
        recorded = module.record(self.run, loaded, ap)
        self.assertEqual(recorded['rounds'][-1]['decision'], 'rejected')
        self.assertEqual(recorded['best']['round'], 0)
        self.assertEqual(recorded['best']['score'], 85.0)

        # 4) Forging baseline=True on round-begun when best is not None fails closed.
        self.cli('begin', self.run, 'r2')
        r2_rows = [json.loads(l) for l in j_path.read_text().splitlines()]
        r2_rows[-1]['state']['pending']['baseline'] = True
        j_path.write_text('\n'.join(json.dumps(r) for r in r2_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(self.run)

    def test_p1_4_historical_manifest_reconciliation_and_unresolved_launched_pairs(self):
        """Reconcile all historical manifests and refuse reopening while any launched pair is unresolved."""
        module = self.controller()

        def stage_running_pair(run_dir, pair_id, manifest_state='reserved'):
            self.cli('begin', run_dir, pair_id)
            self.cli('prepare', run_dir, self.original, self.guards)
            st = module.load(run_dir)
            frozen = {'candidate': st['pending']['candidate_hash'], 'rubric': st['pending']['rubric_hash']}
            entry = {
                'reservation_id': pair_id, 'pair_id': pair_id, 'kind': 'pair', 'calls': 2,
                'budget_version': len(st.get('extensions', [])),
                'deadline': st['deadline'], 'max_calls': st['max_calls'],
                'hashes': frozen, 'seats': st['seats'], 'rubric_version': 1,
                'state': 'reserved', 'score_validated': False,
            }
            with module.locked(run_dir):
                st = module.admit(run_dir, pair_id, frozen, st['deadline'], st['max_calls'], st['seats'])
                module.append_jsonl(run_dir / 'calls.jsonl', entry)
                module.dispatched(run_dir, st, entry)
            pair_dir = run_dir / pair_id
            pair_dir.mkdir(exist_ok=True)
            if manifest_state is not None:
                (pair_dir / 'manifest.json').write_text(json.dumps({
                    'pair_id': pair_id, 'state': manifest_state,
                    **({'exit_codes': [0, 0]} if manifest_state == 'raw-results' else {}),
                }))
            return pair_dir / 'manifest.json'

        # 1) stop while pair is still running ('reserved', 'running', or missing manifest) blocks extend!
        for mstate in ('reserved', 'running', None):
            with self.subTest(manifest_state=mstate):
                r_dir = self.base / f'unresolved-{mstate}'; r_dir.mkdir()
                self.cli('init', r_dir, self.original, self.rubric, '--deadline', self.deadline,
                         '--max-calls', 14, '--max-rounds', 5,
                         '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
                mpath = stage_running_pair(r_dir, 'p1', manifest_state=mstate)
                stopped = self.cli('stop', r_dir, 'manual pause while running')
                self.assertIsNone(stopped['pending'])
                self.assertEqual(stopped['stop_reason'], 'manual pause while running')
                res = self.cli('extend', r_dir, '--reason', 'reopen before finalized', '--max-calls', 16, ok=False)
                self.assertIn('unresolved launched pair', res.stderr)
                # Once finalized cleanly as raw-results [0, 0], extend succeeds!
                mpath.write_text(json.dumps({'pair_id': 'p1', 'state': 'raw-results', 'exit_codes': [0, 0]}))
                ok_ext = self.cli('extend', r_dir, '--reason', 'reopen after clean finalize', '--max-calls', 16)
                self.assertIsNone(ok_ext['stop_reason'])

        # 2) Late failure published to historical pair manifest after stop -> status AND extend record terminal_failure!
        for first_op in ('status', 'extend'):
            with self.subTest(first_op=first_op):
                f_dir = self.base / f'late-fail-{first_op}'; f_dir.mkdir()
                self.cli('init', f_dir, self.original, self.rubric, '--deadline', self.deadline,
                         '--max-calls', 14, '--max-rounds', 5,
                         '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
                mpath = stage_running_pair(f_dir, 'p1', manifest_state='reserved')
                self.cli('stop', f_dir, 'manual pause')
                # Late failure arrives on historical pair p1 while pending is None.
                mpath.write_text(json.dumps({'pair_id': 'p1', 'state': 'failed', 'exit_codes': [0, 1]}))
                if first_op == 'status':
                    st = self.cli('status', f_dir)
                    self.assertTrue(st['terminal_failure'])
                    self.assertEqual(st['stop_reason'], 'manual pause')
                self.cli('extend', f_dir, '--reason', 'try reopen after late fail', '--max-calls', 18, ok=False)
                st_after = self.cli('status', f_dir)
                self.assertTrue(st_after['terminal_failure'])
                self.cli('begin', f_dir, 'p2', ok=False)
                self.cli('reserve', f_dir, 'ext1', 2, ok=False)

        # 3) Late failure published on an earlier pair while a later pair is open blocks begin/prepare/reserve/admit/record!
        m_dir = self.base / 'late-fail-mid-run'; m_dir.mkdir()
        self.run = m_dir
        self.cli('init', m_dir, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('next-candidate')
        self.cli('begin', m_dir, 'r1')
        self.cli('prepare', m_dir, self.candidate, self.guards)
        # Historical baseline manifest turns failed!
        (m_dir / 'baseline' / 'manifest.json').write_text(
            json.dumps({'pair_id': 'baseline', 'state': 'failed', 'exit_codes': [1, 0]}))
        # Direct pair dispatch via refinement-pair.py must reconcile and refuse!
        pair_res = self.pair('r1', self.candidate)
        self.assertNotEqual(pair_res.returncode, 0)
        st_final = self.cli('status', m_dir)
        self.assertTrue(st_final['terminal_failure'])
        self.assertIsNone(st_final['pending'])

    def test_p2_1_stop_reason_cannot_collide_with_event_names(self):
        """User-supplied stop reasons equal to event names persist event='stopped' and reload cleanly."""
        for reason in ('rejected', 'budget-extended', 'legacy-migrated', 'pair-reserved', 'accepted'):
            for with_pending in (True, False):
                with self.subTest(reason=reason, with_pending=with_pending):
                    s_dir = self.base / f'stop-collide-{reason}-{with_pending}'; s_dir.mkdir()
                    self.cli('init', s_dir, self.original, self.rubric, '--deadline', self.deadline,
                             '--max-calls', 14, '--max-rounds', 5,
                             '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
                    if with_pending:
                        self.cli('begin', s_dir, 'baseline')
                        self.cli('prepare', s_dir, self.original, self.guards)
                    stopped = self.cli('stop', s_dir, reason)
                    self.assertEqual(stopped['stop_reason'], reason)
                    rows = [json.loads(l) for l in (s_dir / 'iterations.jsonl').read_text().splitlines()]
                    self.assertEqual(rows[-1]['event'], 'stopped')
                    reloaded = self.cli('status', s_dir)
                    self.assertEqual(reloaded['stop_reason'], reason)
                    if with_pending:
                        self.assertEqual(reloaded['rounds'][-1]['decision'], reason)

    def test_p2_2_safe_jsonl_append_newline_repair_and_truncation_rejection(self):
        """Repair missing trailing newlines before append and reject truncated JSONL lines."""
        module = self.controller()
        j_path = self.run / 'iterations.jsonl'
        # Strip trailing newline from iterations.jsonl and run begin -> must repair cleanly.
        j_path.write_bytes(j_path.read_bytes().rstrip(b'\n'))
        self.assertFalse(j_path.read_bytes().endswith(b'\n'))
        self.cli('begin', self.run, 'baseline')
        self.assertTrue(j_path.read_bytes().endswith(b'\n'))
        self.assertEqual(len(j_path.read_text().splitlines()), 2)

        # Prepare and dispatch baseline, then strip trailing newline from calls.jsonl!
        self.cli('prepare', self.run, self.original, self.guards)
        self.assertEqual(self.pair('baseline', self.original).returncode, 0)
        c_path = self.run / 'calls.jsonl'
        c_path.write_bytes(c_path.read_bytes().rstrip(b'\n'))
        self.assertFalse(c_path.read_bytes().endswith(b'\n'))
        # Reserve appends via append_jsonl and repairs newline boundary cleanly.
        self.cli('reserve', self.run, 'ext-boundary', 2)
        self.assertEqual(len(c_path.read_text().splitlines()), 2)
        # Complete baseline, strip calls.jsonl newline again, and dispatch r1 via refinement-pair.py!
        manifest = json.loads((self.run / 'baseline' / 'manifest.json').read_text())
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(self.guards.read_text()),
            'judges': [{
                'provider': p, 'model': p + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': 3.2, 'evidence': 'inert'}],
                'blockers': [],
            } for p in ('claude', 'codex')],
        }
        ap = self.base / 'b-assess.json'; ap.write_text(json.dumps(assessment))
        self.cli('record', self.run, ap)
        c_path.write_bytes(c_path.read_bytes().rstrip(b'\n'))
        self.candidate.write_text('after-newline-repair')
        self.cli('begin', self.run, 'r1')
        self.cli('prepare', self.run, self.candidate, self.guards)
        self.assertEqual(self.pair('r1', self.candidate).returncode, 0)
        self.assertEqual(len(c_path.read_text().splitlines()), 3)
        self.assertEqual(self.cli('status', self.run)['calls_consumed'], 6)

        # Truncated JSON line must be rejected before appending!
        trunc_file = self.base / 'truncated.jsonl'
        trunc_file.write_text('{"ok": 1}\n{"half": ')
        with self.assertRaises(ValueError):
            module.append_jsonl(trunc_file, {'next': 2})
        self.assertEqual(trunc_file.read_text(), '{"ok": 1}\n{"half": ')

    def test_p2_3_genuine_origin_main_completed_and_inprogress_rubric_correction(self):
        """Replay pre-v12.1 completed & in-progress correction runs while keeping new runs strict."""
        module = self.controller()

        # 1) Create a completed pre-v12.1 rubric-correction run with self-contained legacy fixtures!
        comp_run = self.base / 'legacy-v12-corr-completed'; comp_run.mkdir()
        d0 = time.time() + 120
        self.legacy_init(comp_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(comp_run, 'baseline', 3.0, self.original, d0, 14)
        self.candidate.write_text('legacy-best-candidate')
        self.legacy_score(comp_run, 'better', 3.5, self.candidate, d0, 14)
        prev_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rdata = json.loads(self.rubric.read_text())
        rdata['criteria'][0]['description'] = 'Corrected legacy rubric'
        self.rubric.write_text(json.dumps(rdata))
        mid = self.legacy_score(comp_run, 'corr-orig', 4.0, self.original, d0, 14, correction=prev_hash)
        # Confirm pre-v12.1 persisted provisional best.target_met=True while correction was active!
        self.assertTrue(mid['best']['target_met'])
        self.assertEqual(mid['correction']['phase'], 'best')
        final_leg = self.legacy_score(comp_run, 'corr-best', 3.9, self.candidate, d0, 14)
        self.assertEqual(final_leg['stop_reason'], 'target reached')
        self.assertIsNone(final_leg['correction'])
        self.assertTrue(final_leg['best']['target_met'])

        # HEAD status reads completed pre-v12.1 correction run cleanly and reports target reached!
        head_status = self.cli('status', comp_run)
        self.assertEqual(head_status['stop_reason'], 'target reached')
        self.assertTrue(head_status['best']['target_met'])
        self.assertIsNone(head_status['correction'])

        # 2) In-progress pre-v12.1 correction run: HEAD status suppresses provisional target_met,
        #    and completing correction-best on HEAD migrates and reaches target cleanly!
        ip_run = self.base / 'legacy-v12-corr-ip'; ip_run.mkdir()
        rubric_v1 = self.base / 'rubric-ip.json'
        rubric_v1.write_text(json.dumps({
            'schema_version': 1, 'target': 95,
            'criteria': [{'id': 'correctness', 'description': 'v1', 'weight': 100, 'minimum': 3,
                          'anchors': {str(i): str(i) for i in range(5)}}],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        old_rubric = self.rubric
        self.rubric = rubric_v1
        self.legacy_init(ip_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(ip_run, 'baseline', 3.0, self.original, d0, 14)
        self.candidate.write_text('ip-best-candidate')
        self.legacy_score(ip_run, 'better', 3.5, self.candidate, d0, 14)
        p_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rd2 = json.loads(self.rubric.read_text())
        rd2['criteria'][0]['description'] = 'v2 corrected'
        self.rubric.write_text(json.dumps(rd2))
        ip_mid = self.legacy_score(ip_run, 'corr-orig', 4.0, self.original, d0, 14, correction=p_hash)
        self.assertTrue(ip_mid['best']['target_met'])
        # HEAD status suppresses provisional target_met=True while correction is active!
        head_ip_status = self.cli('status', ip_run)
        self.assertFalse(head_ip_status['best']['target_met'])
        self.assertEqual(head_ip_status['correction']['phase'], 'best')
        # Finish correction-best on HEAD -> migrates and promotes to target reached!
        self.run = ip_run
        self.deadline = d0
        self.budget = 14
        finished = self.score('corr-best', 3.9, artifact=self.candidate)
        self.assertEqual(finished['stop_reason'], 'target reached')
        self.assertTrue(finished['best']['target_met'])
        self.assertIsNone(finished['correction'])
        self.rubric = old_rubric

        # 3) On NEW runs (with reservations), provisional best.target_met=True mid-correction is STILL rejected!
        new_run = self.base / 'new-provisional-reject'; new_run.mkdir()
        self.run = new_run
        self.deadline = time.time() + 90
        self.budget = 14
        self.cli('init', new_run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.correction_with_retained_best(original_score=4.0)
        nj_path = new_run / 'iterations.jsonl'
        nj_rows = [json.loads(l) for l in nj_path.read_text().splitlines()]
        nj_rows[-1]['state']['best']['target_met'] = True
        nj_path.write_text('\n'.join(json.dumps(r) for r in nj_rows) + '\n')
        with self.assertRaisesRegex(ValueError, 'provisional correction best'):
            module.load(new_run)

    def test_p2_4_crash_recovery_enforces_full_admission_invariants(self):
        """Trailing uncommitted calls.jsonl rows must satisfy full external and pair admission invariants."""
        module = self.controller()
        self.cli('reserve', self.run, 'ext-12', 12)
        c_path = self.run / 'calls.jsonl'
        good_calls = c_path.read_bytes()

        # 1) At 12/14 calls (2 reserved for scoring), trailing external reserve of 2 must FAIL!
        steal_ext = {
            'reservation_id': 'steal-2', 'pair_id': 'steal-2', 'kind': 'external',
            'calls': 2, 'budget_version': 0, 'deadline': self.deadline, 'max_calls': 14,
        }
        c_path.write_text(good_calls.decode() + json.dumps(steal_ext) + '\n')
        with self.assertRaisesRegex(ValueError, 'reserved scoring capacity'):
            module.load(self.run)
        self.cli('status', self.run, ok=False)
        c_path.write_bytes(good_calls)

        # 2) Fabricated rubric_correction on an ordinary trailing pair must FAIL (never initializes correction)!
        p_run = self.base / 'trailing-pair-invariants'; p_run.mkdir()
        self.run = p_run
        self.cli('init', self.run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('ordinary-next')
        self.cli('begin', self.run, 'r1')
        prep = self.cli('prepare', self.run, self.candidate, self.guards)
        pc_path = self.run / 'calls.jsonl'
        pc_good = pc_path.read_bytes()
        base_trailing = {
            'reservation_id': 'r1', 'pair_id': 'r1', 'kind': 'pair', 'calls': 2,
            'budget_version': 0, 'deadline': self.deadline, 'max_calls': 14,
            'hashes': {'candidate': prep['pending']['candidate_hash'], 'rubric': prep['pending']['rubric_hash']},
            'seats': prep['seats'], 'rubric_version': 1, 'state': 'reserved', 'score_validated': False,
        }
        for bad_name, patch_entry in [
            ('fabricated_correction', lambda e: e.update(rubric_correction={
                'previous_sha256': '0' * 64, 'new_sha256': prep['pending']['rubric_hash'], 'reason': 'fake'
            })),
            ('wrong_candidate_hash', lambda e: e['hashes'].update(candidate='1' * 64)),
            ('wrong_rubric_hash', lambda e: e['hashes'].update(rubric='2' * 64)),
            ('wrong_pair_id', lambda e: e.update(reservation_id='r99', pair_id='r99')),
            ('wrong_calls', lambda e: e.update(calls=1)),
            ('wrong_seats', lambda e: e.update(seats=[{'provider': 'claude:x', 'effort': 'high'}, prep['seats'][1]])),
        ]:
            with self.subTest(bad=bad_name):
                bad_entry = json.loads(json.dumps(base_trailing))
                patch_entry(bad_entry)
                pc_path.write_text(pc_good.decode() + json.dumps(bad_entry) + '\n')
                with self.assertRaises(ValueError):
                    module.load(self.run)

        # 3) Valid ordinary trailing pair recovers cleanly with hashes bound and correction=None!
        pc_path.write_text(pc_good.decode() + json.dumps(base_trailing) + '\n')
        rec = self.cli('status', self.run)
        self.assertEqual(rec['pending']['phase'], 'judging')
        self.assertIsNone(rec['correction'])
        self.assertEqual(rec['reservations'][-1]['candidate_sha256'], prep['pending']['candidate_hash'])
        self.assertEqual(rec['reservations'][-1]['rubric_sha256'], prep['pending']['rubric_hash'])

    def test_p2_5_pair_hash_binding_and_prospective_persist_validation(self):
        """Reject modified rubric/candidate hashes in calls.jsonl and block invalid transitions before write."""
        module = self.controller()
        self.score('baseline', 3.0)
        c_path = self.run / 'calls.jsonl'
        c_good = c_path.read_bytes()
        c_rows = [json.loads(l) for l in c_good.decode().splitlines()]

        # 1) Modifying hashes.rubric, hashes.candidate, or hashes.prompt in calls.jsonl fails closed!
        for hkey in ('rubric', 'candidate', 'prompt'):
            with self.subTest(hash_key=hkey):
                bad = json.loads(json.dumps(c_rows))
                bad[0]['hashes'][hkey] = 'f' * 64
                c_path.write_text('\n'.join(json.dumps(r) for r in bad) + '\n')
                with self.assertRaisesRegex(ValueError, 'differs? from committed reservation'):
                    module.load(self.run)
        c_path.write_bytes(c_good)

        # 2) persist() validates prospective transitions in memory BEFORE touching iterations.jsonl!
        j_path = self.run / 'iterations.jsonl'
        j_before = j_path.read_bytes()
        state = module.load(self.run)
        bad_limit = json.loads(json.dumps(state))
        bad_limit['max_calls'] = 999
        with self.assertRaises(ValueError):
            module.persist(self.run, bad_limit, 'round-begun')
        self.assertEqual(j_path.read_bytes(), j_before)

        bad_target = json.loads(json.dumps(state))
        bad_target['stop_reason'] = 'target reached'
        with self.assertRaises(ValueError):
            module.persist(self.run, bad_target, 'stopped')
        self.assertEqual(j_path.read_bytes(), j_before)

    def test_p2_6_nonfinite_float_overflow_and_exact_type_comparisons(self):
        """Reject 1e999/-1e999 across all JSON files and enforce type-sensitive historical equality."""
        module = self.controller()
        self.score('baseline', 3.0)
        self.cli('extend', self.run, '--reason', 'ext 1', '--max-calls', 16)
        self.budget = 16
        self.cli('begin', self.run, 'r1')
        self.cli('prepare', self.run, self.candidate, self.guards)

        j_path = self.run / 'iterations.jsonl'
        c_path = self.run / 'calls.jsonl'
        m_path = self.run / 'baseline' / 'manifest.json'
        s_path = self.run / 'baseline' / 'score.json'
        j_good, c_good = j_path.read_bytes(), c_path.read_bytes()
        m_good, s_good = m_path.read_bytes(), s_path.read_bytes()

        # 1) Non-finite float overflow (1e999, -1e999) rejected in iterations, calls, manifest, and score!
        for lit in ('1e999', '-1e999'):
            with self.subTest(file='iterations', lit=lit):
                j_path.write_text(j_good.decode().replace('"stalls": 0', f'"stalls": {lit}', 1))
                with self.assertRaisesRegex(ValueError, 'non-finite'):
                    module.load(self.run)
                j_path.write_bytes(j_good)

            with self.subTest(file='calls', lit=lit):
                c_path.write_text(c_good.decode().replace('"calls": 2', f'"calls": {lit}', 1))
                with self.assertRaisesRegex(ValueError, 'non-finite'):
                    module.load(self.run)
                c_path.write_bytes(c_good)

            with self.subTest(file='manifest', lit=lit):
                m_path.write_text(m_good.decode().replace('"calls": 2', f'"calls": {lit}', 1))
                self.assertTrue(module.has_failed_manifest(self.run, module.load(self.run)))
                m_path.write_bytes(m_good)

            with self.subTest(file='score', lit=lit):
                s_path.write_text(s_good.decode().replace('"score": 75.0', f'"score": {lit}', 1))
                with self.assertRaises(ValueError):
                    module.load(self.run)
                s_path.write_bytes(s_good)

        # 2) Exact type-sensitive historical comparisons (16 != 16.0, 0 != False, 1 != True).
        rows = [json.loads(l) for l in j_good.decode().splitlines()]
        for case_name, mutate in [
            ('ext_prev_max_calls_float', lambda s: s['extensions'][0]['previous'].update(max_calls=14.0)),
            ('ext_prev_stalls_bool', lambda s: s['extensions'][0]['previous'].update(stalls=False)),
            ('round_num_bool', lambda s: s['rounds'][0].update(round=False)),
            ('round_calls_float', lambda s: s['rounds'][0].update(calls_consumed=2.0)),
            ('res_calls_float', lambda s: s['reservations'][0].update(calls=2.0)),
            ('res_bv_bool', lambda s: s['reservations'][0].update(budget_version=False)),
            ('best_round_bool', lambda s: s['best'].update(round=False)),
            ('pending_round_bool', lambda s: s['pending'].update(round=True)),
            ('max_calls_float', lambda s: s.update(max_calls=16.0)),
        ]:
            with self.subTest(case=case_name):
                tampered = json.loads(json.dumps(rows))
                mutate(tampered[-1]['state'])
                j_path.write_text('\n'.join(json.dumps(r) for r in tampered) + '\n')
                with self.assertRaises(ValueError):
                    module.load(self.run)
        j_path.write_bytes(j_good)

    def test_p3_1_refused_correction_original_redispatch_and_trailing_recovery(self):
        """Allow redispatch and crash recovery after a correction-original pair is refused before launch."""
        module = self.controller()

        # (a) Refuse a correction-original pair before launch, redispatch under a fresh pair ID,
        #     keep both pairs charged, and complete correction-original + correction-best to target!
        self.score('baseline', 3.0)
        self.candidate.write_text('retained-best-v1')
        self.score('better', 3.5)
        prev_hash = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rdata = json.loads(self.rubric.read_text())
        rdata['criteria'][0]['description'] = 'Corrected rubric for refused redispatch'
        self.rubric.write_text(json.dumps(rdata))

        self.cli('begin', self.run, 'corr-orig-1')
        self.cli('prepare', self.run, self.original, self.guards)
        refused_res = self.pair('corr-orig-1', self.original, correction=prev_hash, REFUSE_ALL='1')
        self.assertNotEqual(refused_res.returncode, 0)
        st_refused = self.cli('status', self.run)
        self.assertIsNone(st_refused['stop_reason'])
        self.assertEqual(st_refused['pending']['phase'], 'prepared')
        self.assertEqual(st_refused['pending']['purpose'], 'correction-original')
        self.assertEqual(st_refused['pending']['refused_pairs'], ['corr-orig-1'])
        self.assertEqual(st_refused['correction']['phase'], 'original')
        self.assertEqual(st_refused['calls_consumed'], 6)

        # Reusing the refused pair ID fails; redispatching under a fresh pair ID succeeds!
        self.assertNotEqual(self.pair('corr-orig-1', self.original, correction=prev_hash).returncode, 0)
        redispatch = self.pair('corr-orig-2', self.original, correction=prev_hash)
        self.assertEqual(redispatch.returncode, 0, redispatch.stderr)
        st_judging = self.cli('status', self.run)
        self.assertEqual(st_judging['pending']['pair_id'], 'corr-orig-2')
        self.assertEqual(st_judging['pending']['phase'], 'judging')
        self.assertEqual(st_judging['calls_consumed'], 8)
        self.assertEqual(
            [r['pair_id'] for r in st_judging['reservations']],
            ['baseline', 'better', 'corr-orig-1', 'corr-orig-2'],
        )

        # Record correction-original (4.0) and correction-best (3.9) -> target reached!
        manifest = json.loads((self.run / 'corr-orig-2' / 'manifest.json').read_text())
        assessment = {
            'artifact_sha256': manifest['hashes']['candidate'],
            'guards': json.loads(self.guards.read_text()),
            'judges': [{
                'provider': p, 'model': p + '-fixed', 'effort': 'high',
                'rubric_sha256': manifest['hashes']['rubric'],
                'artifact_sha256': manifest['hashes']['candidate'],
                'criteria': [{'id': 'correctness', 'score': 4.0, 'evidence': 'inert checks'}],
                'blockers': [],
            } for p in ('claude', 'codex')],
        }
        ap = self.base / 'corr-orig-2-assess.json'; ap.write_text(json.dumps(assessment))
        mid = self.cli('record', self.run, ap)
        self.assertEqual(mid['correction']['phase'], 'best')
        self.assertFalse(mid['best']['target_met'])
        final = self.score('corr-best', 3.9, artifact=self.candidate)
        self.assertEqual(final['stop_reason'], 'target reached')
        self.assertTrue(final['best']['target_met'])
        self.assertIsNone(final['correction'])
        self.assertEqual(final['calls_consumed'], 10)
        self.assertEqual(
            [r['pair_id'] for r in final['reservations']],
            ['baseline', 'better', 'corr-orig-1', 'corr-orig-2', 'corr-best'],
        )

        # (b) Trailing-entry crash recovery for a refused correction-original redispatch!
        tr_run = self.base / 'refused-corr-trailing-recovery'; tr_run.mkdir()
        self.run = tr_run
        tr_rubric = self.base / 'tr-rubric.json'
        tr_rubric.write_text(json.dumps({
            'schema_version': 1, 'target': 95,
            'criteria': [{'id': 'correctness', 'description': 'v1', 'weight': 100, 'minimum': 3,
                          'anchors': {str(i): str(i) for i in range(5)}}],
            'guards': [{'id': 'tests', 'description': 'Tests pass'}],
        }))
        old_rubric = self.rubric
        self.rubric = tr_rubric
        self.budget = 14
        self.cli('init', tr_run, self.original, self.rubric, '--deadline', self.deadline,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.score('baseline', 3.0)
        self.candidate.write_text('tr-retained-best')
        self.score('better', 3.5)
        prev_h = hashlib.sha256(self.rubric.read_bytes()).hexdigest()
        rd = json.loads(self.rubric.read_text())
        rd['criteria'][0]['description'] = 'v2 corrected'
        self.rubric.write_text(json.dumps(rd))
        new_h = hashlib.sha256(self.rubric.read_bytes()).hexdigest()

        self.cli('begin', tr_run, 'corr-orig-1')
        prep = self.cli('prepare', tr_run, self.original, self.guards)
        self.assertNotEqual(self.pair('corr-orig-1', self.original, correction=prev_h, REFUSE_ALL='1').returncode, 0)
        # Simulate crash after writing corr-orig-2 to calls.jsonl before pair-reserved persisted.
        c_path = tr_run / 'calls.jsonl'
        c_good = c_path.read_bytes()
        trailing_redispatch = {
            'reservation_id': 'corr-orig-2', 'pair_id': 'corr-orig-2', 'kind': 'pair', 'calls': 2,
            'budget_version': 0, 'deadline': self.deadline, 'max_calls': 14,
            'hashes': {'candidate': prep['pending']['candidate_hash'], 'rubric': new_h},
            'seats': prep['seats'], 'rubric_version': 2,
            'rubric_correction': {'previous_sha256': prev_h, 'new_sha256': new_h, 'reason': 'redispatch after refusal'},
            'state': 'reserved', 'score_validated': False,
        }
        # Corrupted correction state in trailing recovery (mismatched rubric_hash) still fails closed.
        bad_trailing = json.loads(json.dumps(trailing_redispatch))
        bad_trailing['rubric_correction']['previous_sha256'] = '0' * 64
        c_path.write_text(c_good.decode() + json.dumps(bad_trailing) + '\n')
        with self.assertRaises(ValueError):
            module.load(tr_run)
        # Valid trailing redispatch recovers cleanly via status!
        c_path.write_text(c_good.decode() + json.dumps(trailing_redispatch) + '\n')
        recovered = self.cli('status', tr_run)
        self.assertEqual(recovered['pending']['pair_id'], 'corr-orig-2')
        self.assertEqual(recovered['pending']['phase'], 'judging')
        self.assertEqual(recovered['correction']['phase'], 'original')
        self.assertEqual(recovered['calls_consumed'], 8)
        self.assertEqual(
            [r['pair_id'] for r in recovered['reservations']],
            ['baseline', 'better', 'corr-orig-1', 'corr-orig-2'],
        )
        self.assertEqual(module.load(tr_run)['calls_consumed'], 8)
        self.rubric = old_rubric

    def test_p3_2_legacy_stop_records_with_scoring_event_names(self):
        """Accept pre-v12.1 legacy stop records whose event matches a scoring or structured event name."""
        module = self.controller()
        d0 = time.time() + 120

        # 1) Legacy `begin RUN baseline` + `stop RUN <reason>` loads cleanly and supports status & extend!
        for reason in (
            'rejected', 'accepted', 'baseline retained', 'budget-extended',
            'legacy-migrated', 'pair-reserved', 'external-call-reserved',
        ):
            with self.subTest(legacy_stop_reason=reason):
                l_run = self.base / f'legacy-stop-{reason.replace(" ", "-")}'; l_run.mkdir()
                self.legacy_init(l_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
                self.legacy_begin(l_run, 'baseline')
                stopped = self.legacy_stop(l_run, reason)
                self.assertEqual(stopped['stop_reason'], reason)
                raw_rows = [json.loads(l) for l in (l_run / 'iterations.jsonl').read_text().splitlines()]
                self.assertEqual(raw_rows[-1]['event'], reason)
                self.assertIsNone(raw_rows[-1]['state']['rounds'][-1]['score'])

                # HEAD status loads cleanly without crashing!
                st = self.cli('status', l_run)
                self.assertEqual(st['stop_reason'], reason)
                self.assertIsNone(st['pending'])
                self.assertEqual(st['rounds'][-1]['decision'], reason)
                self.assertIsNone(st['rounds'][-1]['score'])

                # HEAD extend migrates & reopens cleanly!
                ext = self.cli('extend', l_run, '--reason', f'reopen after legacy {reason}')
                self.assertIsNone(ext['stop_reason'])
                self.assertIn('reservations', ext)
                self.assertEqual(ext['calls_consumed'], 0)

        # Finish an extended legacy `stop RUN rejected` run through baseline scoring to target!
        cont_run = self.base / 'legacy-stop-rejected-complete'; cont_run.mkdir()
        self.legacy_init(cont_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_begin(cont_run, 'baseline')
        self.legacy_stop(cont_run, 'rejected')
        self.cli('extend', cont_run, '--reason', 'resume after legacy rejected stop')
        self.run = cont_run
        self.deadline = d0
        self.budget = 14
        done = self.score('baseline-resumed', 4.0, artifact=self.original)
        self.assertEqual(done['stop_reason'], 'target reached')
        self.assertTrue(done['best']['target_met'])

        # 2) Legacy stop with pending r1 (post-baseline) increments stalls=1 and loads/extends cleanly.
        post_run = self.base / 'legacy-stop-post-baseline'; post_run.mkdir()
        self.legacy_init(post_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(post_run, 'baseline', 3.0, self.original, d0, 14)
        self.legacy_begin(post_run, 'r1')
        self.legacy_stop(post_run, 'rejected')
        st_post = self.cli('status', post_run)
        self.assertEqual(st_post['stop_reason'], 'rejected')
        self.assertEqual(st_post['stalls'], 1)
        ext_post = self.cli('extend', post_run, '--reason', 'reopen post-baseline stop')
        self.assertIsNone(ext_post['stop_reason'])

        # 3) Legacy stop with unchanged rounds/pending (both pending=None and editing pending, incl. reservation event names).
        for idle_reason, with_editing_pending in (
            ('rejected', False),
            ('pair-reserved', False),
            ('pair-reserved', True),
            ('external-call-reserved', False),
            ('external-call-reserved', True),
        ):
            with self.subTest(idle_reason=idle_reason, with_editing_pending=with_editing_pending):
                slug = f'{idle_reason}-{"edit" if with_editing_pending else "none"}'
                idle_run = self.base / f'legacy-stop-unchanged-{slug}'; idle_run.mkdir()
                self.legacy_init(idle_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
                if with_editing_pending:
                    self.legacy_begin(idle_run, 'baseline')
                _, idle_state, _ = self._legacy_load(idle_run)
                idle_state['stop_reason'] = idle_reason
                self._legacy_persist(idle_run, idle_state, idle_reason)
                st_idle = self.cli('status', idle_run)
                self.assertEqual(st_idle['stop_reason'], idle_reason)
                if not with_editing_pending:
                    ext_idle = self.cli('extend', idle_run, '--reason', f'reopen {slug}')
                    self.assertIsNone(ext_idle['stop_reason'])
                    self.assertIn('reservations', ext_idle)
                    self.assertEqual(ext_idle['calls_consumed'], 0)

        # 4) Strict validation remains intact:
        #    (a) New runs (has_reservations=True) MUST still reject event='rejected' with score=None.
        new_run = self.base / 'new-forged-stop-rejected'; new_run.mkdir()
        self.cli('init', new_run, self.original, self.rubric, '--deadline', d0,
                 '--max-calls', 14, '--max-rounds', 5,
                 '--claude', 'claude:claude-fixed', '--codex', 'codex:codex-fixed')
        self.cli('begin', new_run, 'baseline')
        self.cli('stop', new_run, 'rejected')
        nj_path = new_run / 'iterations.jsonl'
        n_rows = [json.loads(l) for l in nj_path.read_text().splitlines()]
        n_rows[-1]['event'] = 'rejected'
        nj_path.write_text('\n'.join(json.dumps(r) for r in n_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(new_run)

        #    (b) Legacy stop record with event='budget-extended' CANNOT alter max_calls!
        forged_ext = self.base / 'legacy-stop-forged-limit'; forged_ext.mkdir()
        self.legacy_init(forged_ext, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_begin(forged_ext, 'baseline')
        self.legacy_stop(forged_ext, 'budget-extended')
        fj_path = forged_ext / 'iterations.jsonl'
        f_rows = [json.loads(l) for l in fj_path.read_text().splitlines()]
        f_rows[-1]['state']['max_calls'] = 99
        fj_path.write_text('\n'.join(json.dumps(r) for r in f_rows) + '\n')
        with self.assertRaises(ValueError):
            module.load(forged_ext)

    def test_p3_3_legacy_multiple_trailing_external_reconciliation(self):
        """Reconcile multiple legacy trailing external call rows, marking each with legacy=True."""
        module = self.controller()
        d0 = time.time() + 120

        # 1) Legacy run with scored baseline (2) + TWO uncommitted trailing legacy external rows (2 + 2).
        m_run = self.base / 'legacy-two-trailing-ext'; m_run.mkdir()
        self.legacy_init(m_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(m_run, 'baseline', 3.0, self.original, d0, 14)
        self.legacy_reserve_external(m_run, 'ext1', 2, write_journal=False, include_kind=True)
        self.legacy_reserve_external(m_run, 'ext2', 2, write_journal=False, include_kind=False)

        # status migrates and reconciles BOTH trailing legacy external rows cleanly!
        st = self.cli('status', m_run)
        self.assertEqual(st['calls_consumed'], 6)
        self.assertEqual([r['pair_id'] for r in st['reservations']], ['baseline', 'ext1', 'ext2'])
        self.assertTrue(all(r.get('legacy') is True for r in st['reservations']))
        j_rows = [json.loads(l) for l in (m_run / 'iterations.jsonl').read_text().splitlines()]
        self.assertEqual(
            [r['event'] for r in j_rows[-3:]],
            ['legacy-migrated', 'external-call-reserved', 'external-call-reserved'],
        )

        # Subsequent load(), status, and reserve all succeed!
        self.assertEqual(module.load(m_run)['calls_consumed'], 6)
        self.assertEqual(self.cli('status', m_run)['calls_consumed'], 6)
        after_res = self.cli('reserve', m_run, 'ext3', 2)
        self.assertEqual(after_res['calls_consumed'], 8)
        self.assertNotIn('legacy', after_res['reservations'][-1])

        # Once a non-legacy reservation has appeared, forging legacy=True on a later record fails closed!
        j_path = m_run / 'iterations.jsonl'
        c_path = m_run / 'calls.jsonl'
        j_good = j_path.read_bytes()
        c_good = c_path.read_bytes()
        forged_call = {'pair_id': 'ext4', 'calls': 2, 'deadline': d0, 'max_calls': 14}
        c_path.write_text(c_good.decode() + json.dumps(forged_call) + '\n')
        rows_now = [json.loads(l) for l in j_good.decode().splitlines()]
        forged_state = json.loads(json.dumps(rows_now[-1]['state']))
        forged_state['reservations'].append({
            'reservation_id': 'ext4', 'pair_id': 'ext4', 'kind': 'external', 'calls': 2,
            'budget_version': 0, 'deadline': d0, 'max_calls': 14, 'legacy': True,
        })
        forged_state['calls_consumed'] += 2
        j_path.write_text('\n'.join(json.dumps(r) for r in rows_now + [
            {'event': 'external-call-reserved', 'sequence': len(rows_now), 'time': time.time(), 'state': forged_state}
        ]) + '\n')
        with self.assertRaises(ValueError):
            module.load(m_run)
        j_path.write_bytes(j_good)
        c_path.write_bytes(c_good)

        # 2) Mid-batch crash recovery: interrupted after ext1 committed (legacy=True), before ext2 committed!
        mid_run = self.base / 'legacy-two-trailing-mid-crash'; mid_run.mkdir()
        self.legacy_init(mid_run, self.original, self.rubric, d0, max_calls=14, max_rounds=5)
        self.legacy_score(mid_run, 'baseline', 3.0, self.original, d0, 14)
        self.legacy_reserve_external(mid_run, 'ext1', 2, write_journal=False, include_kind=True)
        self.legacy_reserve_external(mid_run, 'ext2', 2, write_journal=False, include_kind=True)
        # Reconcile ext1 via persist, then simulate crash before ext2 by truncating the last journal line.
        self.cli('status', mid_run)
        mj_path = mid_run / 'iterations.jsonl'
        m_rows = [json.loads(l) for l in mj_path.read_text().splitlines()]
        self.assertEqual(m_rows[-1]['event'], 'external-call-reserved')
        mj_path.write_text('\n'.join(json.dumps(r) for r in m_rows[:-1]) + '\n')
        # Now journal ends at ext1 (legacy=True) while calls.jsonl still has trailing ext2 (legacy format)!
        recovered = self.cli('status', mid_run)
        self.assertEqual(recovered['calls_consumed'], 6)
        self.assertEqual([r['pair_id'] for r in recovered['reservations']], ['baseline', 'ext1', 'ext2'])
        self.assertTrue(all(r.get('legacy') is True for r in recovered['reservations']))
        self.assertEqual(module.load(mid_run)['calls_consumed'], 6)

if __name__ == '__main__': unittest.main()
PY_RUN
then
    test_pass
else
    test_fail "Persisted refinement admission regressions failed"
fi
    ;;

    *) exit 2 ;;
esac

section_worker_finish
