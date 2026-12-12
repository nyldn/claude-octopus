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
    test_suite "Refinement judge dispatch"
    run_section refinement-judge
    run_section refinement-score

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
refinement-judge)
# Check dispatch boundaries without launching providers or using authentication.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
test_case "read-only dispatch, timeout reservations, and provider restrictions"
if python3 - "$ROOT" <<'PY'
import json
import importlib.util
import os
from pathlib import Path
import shutil
import signal
import time
import subprocess
import sys
import tempfile
from unittest.mock import patch

root = Path(sys.argv[1]).resolve()
validation = r'''
source "$1/scripts/lib/utils.sh"
OCTOPUS_CLAUDE_BIN='claude --tools Read,Glob,Grep --strict-mcp-config --restricted --safe-mode'
_validate_claude_agent_command 'claude --tools Read,Glob,Grep --strict-mcp-config --restricted --safe-mode --print --model exact-model --allowed-tools Read,Glob,Grep'
OCTOPUS_CLAUDE_BIN='claude --tools Read,Write --strict-mcp-config'
if _validate_claude_agent_command 'claude --tools Read,Write --strict-mcp-config --print --model exact-model --allowed-tools Read,Glob,Grep'; then exit 1; fi
'''
subprocess.run(["bash", "-eu", "-c", validation, "test", str(root)], check=True)
spec = importlib.util.spec_from_file_location("policy", root / "scripts/helpers/refinement-codex-policy.py")
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)
os.environ["OCTOPUS_REFINEMENT_INPUT_DIR"] = str(root)
with tempfile.TemporaryDirectory(prefix="refinement-codex-launcher-") as temporary:
    install = Path(temporary).resolve()
    executable = install / "bin" / "codex"
    executable.parent.mkdir()
    executable.touch(mode=0o755)
    executable.with_name("codex-linux-sandbox").symlink_to(executable)
    launcher = install / "codex"
    launcher.symlink_to(executable)
    with patch.dict(os.environ, {"PATH": str(install)}), patch.object(sys, "platform", "linux"):
        flags = policy.flags([{"name": "safe-server", "env": {"SECRET": "must-not-emit"}}])
        assert "mcp_servers.safe-server.enabled=false" in flags
        assert "must-not-emit" not in str(flags)
        name = policy.profile_name(root)
        assert f'default_permissions="{name}"' in flags
        assert 'shell_environment_policy.inherit="none"' in flags
        assert 'shell_environment_policy.exclude=["*"]' in flags
        assert 'shell_environment_policy.set={PATH="/usr/bin:/bin"}' in flags
        mounts = ",".join(json.dumps(str(path)) + '="read"' for path in (":minimal", root, executable))
        assert f"permissions.{name}={{filesystem={{{mounts}}},network={{enabled=false}}}}" in flags
        for bad in [[{"name": "unsafe.name"}], [{"name": "server;exit"}], {"name": "not-a-list"}]:
            try:
                policy.flags(bad)
            except ValueError:
                pass
            else:
                raise AssertionError("unsafe inventory accepted")
    if shutil.which("node"):
        arch = subprocess.check_output(["node", "-p", "process.arch"], text=True).strip()
        architecture = {"x64": "x86_64", "arm64": "aarch64"}.get(arch)
        if architecture:
            modules = install / "lib" / "node_modules" / "@openai"
            wrapper = modules / "codex" / "bin" / "codex.js"
            wrapper.parent.mkdir(parents=True)
            wrapper.touch(mode=0o755)
            platform_package = modules / f"codex-linux-{arch}"
            runtime = platform_package / "vendor" / f"{architecture}-unknown-linux-musl"
            native = runtime / "bin" / "codex"
            helper = runtime / "codex-resources" / "codex-linux-sandbox"
            for entry in (native, helper):
                entry.parent.mkdir(parents=True)
                entry.touch(mode=0o755)
            (platform_package / "package.json").write_text("{}")
            launcher.unlink()
            launcher.symlink_to(wrapper)
            with patch.dict(os.environ, {"PATH": str(install) + os.pathsep + os.environ["PATH"]}), \
                    patch.object(sys, "platform", "linux"):
                flags = policy.flags([])
                mounts = ",".join(json.dumps(str(path)) + '="read"'
                                  for path in (":minimal", root, native, helper))
                assert f"permissions.{name}={{filesystem={{{mounts}}},network={{enabled=false}}}}" in flags
    with patch.dict(os.environ, {"PATH": ""}), patch.object(sys, "platform", "darwin"):
        flags = policy.flags([])
        assert 'shell_environment_policy.set={}' in flags
        assert str(executable) not in str(flags)
with tempfile.TemporaryDirectory(prefix="refinement-judge-") as temporary:
    fixture = Path(temporary)
    adapter = fixture / "refinement-judge.sh"
    shutil.copyfile(root / "scripts/refinement-judge.sh", adapter)
    fixture_spec = importlib.util.spec_from_file_location("fixture", root / "tests/fixtures/refinement-boundary.py")
    fixture_module = importlib.util.module_from_spec(fixture_spec)
    fixture_spec.loader.exec_module(fixture_module)
    binaries = fixture_module.install(root, fixture)
    runner = fixture / "orchestrate.sh"
    runner.write_text('''#!/usr/bin/env python3
import json,os,sys,subprocess
resolver = 'source "$1/scripts/lib/heartbeat.sh"; source "$1/scripts/lib/agent-sync.sh"; source "$1/scripts/lib/spawn.sh"; octopus_effective_agent_timeout "$2" probe researcher'
effective = subprocess.check_output(['bash', '-c', resolver, 'test', os.environ['REFINE_TEST_ROOT'], sys.argv[2]],
    env=dict(os.environ, OCTOPUS_TIMEOUT_EXPLICIT='1', OCTOPUS_TIMEOUT_EXPLICIT_SECS=sys.argv[2]), text=True).strip()
print(json.dumps({"argv":sys.argv[1:], "judge":os.environ["OCTOPUS_REFINEMENT_JUDGE"], "retry":os.environ["OCTOPUS_AUTH_RETRIES"],
 "sandbox":os.environ["OCTOPUS_CODEX_SANDBOX"], "claude":os.environ["OCTOPUS_CLAUDE_BIN"], "effective_timeout":effective,
 "cwd":os.getcwd(), "request":open(sys.argv[6]).read(), "advisor_disabled":os.environ["CLAUDE_CODE_DISABLE_ADVISOR_TOOL"], "advisor":os.environ["OCTOPUS_CLAUDE_ADVISOR"]}))
''')
    runner.chmod(0o755)
    prompt = fixture / "prompt with spaces"
    prompt.write_text("Score the candidate; do not edit it.")
    args = ["bash", str(adapter), "codex:exact-model", "008", str(prompt), "round-0", str(fixture)]
    environment = dict(os.environ, OCTOPUS_AUTH_RETRIES="9", OCTOPUS_CODEX_SANDBOX="danger-full-access",
                       OCTOPUS_CLAUDE_BIN="custom-claude --setting-sources project,local", REFINE_TEST_ROOT=str(root), PATH=binaries+os.pathsep+os.environ["PATH"])
    result = subprocess.run(args, env=environment, capture_output=True, text=True, check=True)
    data = json.loads(result.stdout)
    assert data["judge"] == "true", data
    assert data["advisor_disabled"] == "1" and data["advisor"] == "off", data
    assert data["retry"] == "0" and data["sandbox"] == "read-only", data
    assert data["claude"] == "custom-claude --setting-sources project,local --tools Read,Glob,Grep --strict-mcp-config --restricted --safe-mode", data
    assert data["argv"] == ["--timeout", "8", "probe-single", "codex:exact-model",
                            "--perspective-file", str(Path(data["cwd"])/"request.txt"), "round-0", "--output-dir", str(fixture.resolve())], data
    assert data["request"] == prompt.read_text()
    assert not Path(data["cwd"]).exists(), "staged input leaked after completion"
    marker = fixture / "admission-refused"
    denied = subprocess.run(args, env=dict(environment, TEST_BOUNDARY_FAILURE="1",
                            OCTOPUS_REFINEMENT_ADMISSION_FILE=str(marker)), capture_output=True, text=True)
    assert denied.returncode == 2 and not denied.stdout, denied
    # A boundary failure happens before orchestration, so it is marked as a refusal.
    assert marker.read_text().startswith("the judge input boundary could not be established"), marker
    marker.unlink()
    subprocess.run(args, env=dict(environment, OCTOPUS_REFINEMENT_ADMISSION_FILE=str(marker)),
                   capture_output=True, text=True, check=True)
    assert not marker.exists(), "a dispatched judge was marked as refused"
    for ambient_timeout in ["600", "0"]:
        result = subprocess.run(args, env=dict(environment, OCTOPUS_AGENT_TIMEOUT=ambient_timeout),
                                capture_output=True, text=True, check=True)
        assert json.loads(result.stdout)["effective_timeout"] == "8", result.stdout
    for provider in ["claude-opus:exact-model", "claude-sonnet", "codex"]:
        args[2] = provider
        subprocess.run(args, env=environment, capture_output=True, text=True, check=True)
    for provider in ["qwen", "agy", "openrouter:model", "unknown"]:
        args[2] = provider
        denied = subprocess.run(args, env=environment, capture_output=True, text=True)
        assert denied.returncode == 2 and not denied.stdout, denied
    args[2] = "codex"
    for timeout in ["0", "-1", "1.5", "3601", "999999999999999999", "abc"]:
        args[3] = timeout
        denied = subprocess.run(args, env=environment, capture_output=True, text=True)
        assert denied.returncode == 2 and not denied.stdout, denied
    args[3] = "10"
    denied = subprocess.run(args, env=dict(environment, OCTOPUS_CLAUDE_BIN="claude --mcp-config unsafe.json"),
                            capture_output=True, text=True)
    assert denied.returncode == 2 and not denied.stdout, denied
    # Cancellation must remove private input even if the trusted client ignores TERM.
    runner.write_text('''#!/usr/bin/env python3
import os,signal,time
from pathlib import Path
signal.signal(signal.SIGTERM, signal.SIG_IGN)
Path(os.environ['STAGE_CAPTURE']).write_text(os.getcwd())
while True: time.sleep(1)
''')
    runner.chmod(0o755)
    capture = fixture / 'stage-path'
    cancellation_args = ['bash', str(adapter), 'claude', '30', str(prompt), 'cancel', str(fixture)]
    staged = None
    child = subprocess.Popen(cancellation_args,
        env=dict(environment, OCTOPUS_CLAUDE_BIN='claude', STAGE_CAPTURE=str(capture)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    try:
        deadline = time.monotonic() + 5
        while not capture.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert capture.exists(), 'inert judge did not launch'
        staged = Path(capture.read_text())
        assert (staged/'request.txt').is_file()
        os.killpg(child.pid, signal.SIGTERM)
        deadline = time.monotonic() + 1
        while staged.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert not staged.exists(), 'SIGTERM retained a private staged request'
    finally:
        try:
            if child.poll() is None: os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        except PermissionError:
            # macOS can report EPERM for a group whose leader just exited.
            if child.poll() is None: raise
        child.communicate(timeout=5)
        if staged is not None and staged.exists(): shutil.rmtree(staged)

PY
then
    test_pass
else
    test_fail "refinement judge dispatch regression"
fi
    ;;

refinement-score)
# Exercise score validation against malformed, stale, and blocking assessments.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
test_case "exact scoring and invalid assessment rejection"
if python3 - "$ROOT" <<'PY'
import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(sys.argv.pop())


class RefinementScoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.rubric = {
            "schema_version": 1, "target": 95,
            "criteria": [{"id": key, "weight": weight, "minimum": 3,
                          "description": key, "anchors": {str(i): f"level {i}" for i in range(5)}}
                         for key, weight in [("correctness", 80), ("clarity", 20)]],
            "guards": [{"id": "tests", "description": "Required tests"}],
        }
        self.artifact = b"candidate version one\n"
        self.assessment = {
            "judges": [{"provider": provider, "model": model, "effort": "high",
                        "criteria": [{"id": key, "score": 3.8, "evidence": "Section 1: verified"}
                                     for key in ["correctness", "clarity"]], "blockers": []}
                       for provider, model in [("claude", "claude-model"), ("codex", "codex-model")]],
            "guards": [{"id": "tests", "status": "pass", "evidence": "tests.log: exit 0"}],
        }

    def run_score(self, mutation=None, artifact=None):
        rb = json.dumps(self.rubric).encode()
        rh = hashlib.sha256(rb).hexdigest()
        ah = hashlib.sha256(self.artifact).hexdigest()
        data = copy.deepcopy(self.assessment)
        data["artifact_sha256"] = ah
        for judge in data["judges"]:
            judge.update(rubric_sha256=rh, artifact_sha256=ah)
        if mutation:
            mutation(data)
        (self.root / "rubric").write_bytes(rb)
        (self.root / "artifact").write_bytes(self.artifact if artifact is None else artifact)
        (self.root / "assessment").write_text(json.dumps(data))
        proc = subprocess.run([sys.executable, str(ROOT / "scripts/refinement-score.py"),
                               str(self.root / "rubric"), str(self.root / "artifact"),
                               str(self.root / "assessment")], text=True, capture_output=True)
        return proc.returncode, json.loads(proc.stdout)

    def test_exact_threshold_passes(self):
        rc, result = self.run_score()
        self.assertEqual(rc, 0)
        self.assertTrue(result["target_met"])
        self.assertEqual(result["score"], 95)

    def test_lower_judge_controls_score(self):
        rc, result = self.run_score(lambda a: a["judges"][1]["criteria"][0].update(score=3.6))
        self.assertEqual(rc, 0)
        self.assertEqual(result["score"], 91)
        self.assertFalse(result["target_met"])

    def test_exact_decimal_threshold_with_uneven_weights(self):
        for criterion in self.rubric["criteria"]:
            criterion["weight"] = {"correctness": 1, "clarity": 2}[criterion["id"]]
        extra = copy.deepcopy(self.rubric["criteria"][0])
        extra.update(id="completeness", weight=97)
        self.rubric["criteria"].append(extra)
        for judge in self.assessment["judges"]:
            judge["criteria"].append({"id": "completeness", "score": 3.8,
                                      "evidence": "Section 2: verified"})
        rc, result = self.run_score()
        self.assertEqual(rc, 0)
        self.assertEqual(result["score"], 95)
        self.assertTrue(result["target_met"])

    def test_rounding_never_creates_a_pass(self):
        _, result = self.run_score(lambda a: a["judges"][1]["criteria"][0].update(score=3.799999999))
        self.assertFalse(result["target_met"])

    def test_criterion_floor_cannot_be_averaged_away(self):
        self.rubric["target"] = 90
        self.rubric["criteria"][0]["weight"] = 99
        self.rubric["criteria"][1]["weight"] = 1
        def change(a):
            for judge in a["judges"]:
                judge["criteria"][0]["score"] = 4
                judge["criteria"][1]["score"] = 2
        _, result = self.run_score(change)
        self.assertEqual(result["score"], 99.5)
        self.assertFalse(result["target_met"])
        self.assertEqual(len(result["criterion_failures"]), 2)

    def test_blockers_and_unverified_guards_prevent_success(self):
        for mutate in [lambda a: a["judges"][0]["blockers"].append("Requirement R2 is absent"),
                       lambda a: a["guards"][0].update(status="unverified"),
                       lambda a: a["guards"][0].update(status="fail")]:
            with self.subTest(mutate=mutate):
                self.assertFalse(self.run_score(mutate)[1]["target_met"])

    def test_disagreement_prevents_success(self):
        self.rubric["target"] = 80
        def change(a):
            for criterion in a["judges"][0]["criteria"]:
                criterion["score"] = 4
            for criterion in a["judges"][1]["criteria"]:
                criterion["score"] = 3.5
        _, result = self.run_score(change)
        self.assertEqual(result["disagreement"], 12.5)
        self.assertFalse(result["target_met"])

    def test_invalid_assessments_fail_closed(self):
        changes = [
            lambda a: a.update(artifact_sha256="stale"),
            lambda a: a["judges"][0].update(rubric_sha256="stale"),
            lambda a: a["judges"][0].update(artifact_sha256="stale"),
            lambda a: a["judges"].pop(),
            lambda a: a["judges"][1].update(provider="claude"),
            lambda a: a["judges"][1].update(model="claude-model"),
            lambda a: a["judges"][0]["criteria"].pop(),
            lambda a: a["judges"][0]["criteria"].append(a["judges"][0]["criteria"][0]),
            lambda a: a["judges"][0]["criteria"][0].update(score=True),
            lambda a: a["judges"][0]["criteria"][0].update(score=float("nan")),
            lambda a: a["judges"][0]["criteria"][0].update(score=float("inf")),
            lambda a: a["judges"][0]["criteria"][0].update(score=5),
            lambda a: a["judges"][0]["criteria"][0].update(evidence=" "),
            lambda a: a.update(guards=[]),
            lambda a: a["guards"][0].update(status="skipped"),
            lambda a: a["judges"][0].update(blockers="none"),
        ]
        for change in changes:
            with self.subTest(change=change):
                rc, result = self.run_score(change)
                self.assertEqual(rc, 2)
                self.assertFalse(result["valid"])
                self.assertFalse(result["target_met"])

    def test_changed_artifact_invalidates_scores(self):
        rc, result = self.run_score(artifact=b"new candidate\n")
        self.assertEqual(rc, 2)
        self.assertFalse(result["target_met"])

    def test_requires_canonical_claude_and_codex_provider_ids(self):
        for label in ["claude-opus", "claude-sonnet", "codex-standard", "Claude", " codex ", "other"]:
            with self.subTest(label=label):
                def alias(a):
                    a["judges"][1].update(provider=label, model="different-model")
                rc, result = self.run_score(alias)
                self.assertEqual(rc, 2)
                self.assertFalse(result["target_met"])
                self.assertIn("canonical", result["error"])

    def test_invalid_rubrics_are_rejected(self):
        original = copy.deepcopy(self.rubric)
        for mutate in [lambda r: r.update(target=True),
                       lambda r: r.update(target=101),
                       lambda r: r["criteria"][0].update(weight=70),
                       lambda r: r["criteria"][0].update(minimum=-1),
                       lambda r: r["criteria"][0]["anchors"].pop("4"),
                       lambda r: r["criteria"][0].update(weight=0)]:
            self.rubric = copy.deepcopy(original)
            mutate(self.rubric)
            self.assertEqual(self.run_score()[0], 2)

    def test_duplicate_json_keys_rejected(self):
        self.run_score()
        (self.root / "assessment").write_text('{"judges": [], "judges": []}')
        proc = subprocess.run([sys.executable, str(ROOT / "scripts/refinement-score.py"),
                               str(self.root / "rubric"), str(self.root / "artifact"),
                               str(self.root / "assessment")], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("duplicate JSON key", json.loads(proc.stdout)["error"])


unittest.main()
PY
then
    test_pass
else
    test_fail "refinement score validation regression"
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
