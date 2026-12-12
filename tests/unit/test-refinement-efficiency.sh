#!/usr/bin/env bash

set -euo pipefail

SUITE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SUITE_DIR="${SUITE_FILE%/*}"

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    python3 -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, skip_s, tag, self_s = sys.argv[1:6]
root = int(root_s) if root_s.isdigit() else 0
skip_root = skip_s == "1"
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C5_SECTION_TAG={tag}".encode() if tag else b""


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and not skip_root and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and not skip_root and root != self_pid and not procs:
        # ps/proc unavailable: still target the known worker PID directly.
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        if skip_root and pid == root:
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

# Keep the framework counters in the supervisor. Each section starts a fresh
# Bash with its own fixtures and writes its results before its EXIT trap runs.
if [[ "${1:-}" != --section ]]; then
    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1
    TEST_TMP_DIR="$(mktemp -d "$temp_base/octopus-merged.XXXXXXXX")"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    section_pid=
    section_tag=
    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            kill -TERM "$target" 2>/dev/null || :
            _section_signal_tree term "$target" 0 "$tag" || :
            while [[ "$tries" -lt 40 ]]; do
                ps_rc=0
                stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
                if [[ "$ps_rc" -ne 0 ]]; then
                    if ! kill -0 "$target" 2>/dev/null; then
                        break
                    fi
                elif [[ -z "$stat" || "$stat" == Z* ]]; then
                    break
                fi
                sleep 0.02
                tries=$((tries + 1))
            done
        fi
        _section_signal_tree kill "${target:-0}" 0 "$tag" || :
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=
        section_tag=
    }

    cleanup_suite() {
        trap '' INT TERM HUP
        stop_section
        cleanup_test_environment
    }

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0
        local total passed failed skipped kind detail
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Stay in the caller's process group so SIGKILL to the caller stops workers.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=
        stop_section

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
            return
        fi

        {
            read -r total passed failed skipped
            TESTS_TOTAL=$((TESTS_TOTAL + total))
            TESTS_PASSED=$((TESTS_PASSED + passed))
            TESTS_FAILED=$((TESTS_FAILED + failed))
            TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
            while IFS= read -r -d '' kind && IFS= read -r -d '' detail; do
                case "$kind" in
                    failed) FAILED_TESTS+=("$detail") ;;
                    skipped) SKIPPED_TESTS+=("$detail") ;;
                esac
            done
        } < "$section/results"
    }

    trap cleanup_suite EXIT
    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section
        cleanup_test_environment
        trap - EXIT "$sig"
        kill -"$sig" $$
    }
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    test_suite "Refinement workflow efficiency"
    run_section refinement-efficiency
    run_section refinement-run

    test_summary
    exit
fi

_section_interrupt() {
    local sig="$1" sig_num=15
    trap '' INT TERM HUP
    case "$sig" in
        HUP) sig_num=1 ;;
        INT) sig_num=2 ;;
        TERM) sig_num=15 ;;
    esac
    _section_signal_tree kill "$$" 1 "${OCTO_C5_SECTION_TAG:-}" || :
    trap - EXIT INT TERM HUP
    kill -"$sig" "$$" 2>/dev/null || :
    exit $((128 + sig_num))
}
# INT is inert when launched in the background without job control; SIGINT
# teardown arrives via the supervisor's TERM signal.
trap '_section_interrupt INT' INT
trap '_section_interrupt TERM' TERM
trap '_section_interrupt HUP' HUP

SECTION_NAME="$2"
SECTION_DIR="$3"
shift 3
export HOME="$SECTION_DIR/home"
export TMPDIR="$SECTION_DIR/tmp"
export WORKSPACE_DIR="$SECTION_DIR/workspace"
export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
export PYTHONDONTWRITEBYTECODE=1
TEST_TMP_DIR="$SECTION_DIR/fixtures"
# shellcheck source=tests/helpers/test-framework.sh
source "$SUITE_DIR/../helpers/test-framework.sh"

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
        run = self.pair_fixture(deadline=time.time() + 2)
        result = subprocess.run(self.pair_args, env=dict(os.environ, TEST_DELAY='5'), capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads((run/'round-0/manifest.json').read_text())['state'], 'failed')
        # Both normal termination and a lost terminal cancel every owned seat.
        for signum in (signal.SIGTERM, signal.SIGHUP):
            other = self.base / f'cancel-{signum}'; other.mkdir()
            self.pair_args[1] = str(other)
            self.pair_args[6] = str(time.time() + 20)
            self.prepare_pair()
            child = subprocess.Popen(self.pair_args, env=dict(os.environ, TEST_DELAY='5'), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            limit = time.time() + 4
            while not (other / 'round-0/1/started').exists() and time.time() < limit:
                time.sleep(.02)
            self.assertTrue((other / 'round-0/1/started').exists())
            child.send_signal(signum)
            child.communicate(timeout=3)
            self.assertNotEqual(child.returncode, 0)
            time.sleep(.1)
            self.assertFalse((other / 'round-0/0/ended').exists())
            self.assertFalse((other / 'round-0/1/ended').exists())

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

    def pair(self, name, candidate, correction=None, **env):
        """Dispatch inert judges with fixed identities and optional correction metadata."""
        return subprocess.run([sys.executable,str(self.scripts/'refinement-pair.py'),str(self.run),name,str(self.prompt),str(candidate),str(self.rubric),str(self.deadline),'14','claude:claude-fixed','high','codex:codex-fixed','high'] + (['--rubric-correction',correction,'repair an omitted criterion'] if correction else []),env=dict(os.environ,**env),capture_output=True,text=True)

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
        self.deadline = time.time()+2.5
        self.cli('init',self.run,self.original,self.rubric,'--deadline',self.deadline,'--claude','claude:claude-fixed','--codex','codex:codex-fixed')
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
        with module.locked(self.run):
            state = module.admit(self.run,'baseline',frozen,self.deadline,14,state['seats'])
            module.dispatched(self.run,state,{})
        (self.run/'baseline').mkdir()
        manifest = self.run/'baseline'/'manifest.json'
        manifest.write_text(json.dumps({'pair_id':'baseline','state':'failed'}))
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

if [[ -n "$AFTER_ALL_HOOK" ]]; then
    eval "$AFTER_ALL_HOOK"
fi
{
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        for detail in "${FAILED_TESTS[@]}"; do printf 'failed\0%s\0' "$detail"; done
    fi
    if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
        for detail in "${SKIPPED_TESTS[@]}"; do printf 'skipped\0%s\0' "$detail"; done
    fi
} > "$SECTION_DIR/results"
