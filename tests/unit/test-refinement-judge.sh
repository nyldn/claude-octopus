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
    section_supervisor_run "Refinement judge dispatch" \
        refinement-judge \
        refinement-score
fi

section_worker_init "$@"
shift 3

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
    runner.write_text(r'''#!/usr/bin/env python3
import json,os,sys,subprocess
resolver = 'source "$1/scripts/lib/heartbeat.sh"; source "$1/scripts/lib/agent-sync.sh"; source "$1/scripts/lib/spawn.sh"; octopus_effective_agent_timeout "$2" probe researcher'
effective = subprocess.check_output(['bash', '-c', resolver, 'test', os.environ['REFINE_TEST_ROOT'], sys.argv[2]],
    env=dict(os.environ, OCTOPUS_TIMEOUT_EXPLICIT='1', OCTOPUS_TIMEOUT_EXPLICIT_SECS=sys.argv[2]), text=True).strip()
worker = 'source "$1/scripts/lib/provider-routing.sh"; build_provider_env codex; "${PROVIDER_ENV_ARRAY[@]}" sh -c \'test "${XINDU_API_KEY:-}" = judge-fixture\''
selected_key_reached_worker = False
if sys.argv[4].startswith("codex"):
    subprocess.run([sys.executable, os.environ["REFINE_TEST_POLICY"]],
                   capture_output=True, check=True)
    selected_key_reached_worker = subprocess.run(
        ["bash", "-c", worker, "test", os.environ["REFINE_TEST_ROOT"]]
    ).returncode == 0
print(json.dumps({"argv":sys.argv[1:], "judge":os.environ["OCTOPUS_REFINEMENT_JUDGE"], "retry":os.environ["OCTOPUS_AUTH_RETRIES"],
 "selected_key_reached_worker":selected_key_reached_worker,
 "sandbox":os.environ["OCTOPUS_CODEX_SANDBOX"], "claude":os.environ["OCTOPUS_CLAUDE_BIN"], "effective_timeout":effective,
 "cwd":os.getcwd(), "request":open(sys.argv[6]).read(), "advisor_disabled":os.environ["CLAUDE_CODE_DISABLE_ADVISOR_TOOL"], "advisor":os.environ["OCTOPUS_CLAUDE_ADVISOR"]}))
''')
    runner.chmod(0o755)
    prompt = fixture / "prompt with spaces"
    prompt.write_text("Score the candidate; do not edit it.")
    args = ["bash", str(adapter), "codex:exact-model", "008", str(prompt), "round-0", str(fixture)]
    codex_home = fixture / "codex-home"
    codex_home.mkdir()
    config = codex_home / "config.toml"
    config.write_text('model_provider = "router"\n[model_providers.router]\nenv_key = "XINDU_API_KEY"\n')
    environment = dict(os.environ, CODEX_HOME=str(codex_home), XINDU_API_KEY="judge-fixture", OCTOPUS_AUTH_RETRIES="9", OCTOPUS_CODEX_SANDBOX="danger-full-access",
                       OCTOPUS_CLAUDE_BIN="custom-claude --setting-sources project,local", REFINE_TEST_ROOT=str(root), REFINE_TEST_POLICY=str(fixture / "helpers/refinement-codex-policy.py"), PATH=binaries+os.pathsep+os.environ["PATH"])
    result = subprocess.run(args, env=environment, capture_output=True, text=True, check=True)
    data = json.loads(result.stdout)
    assert data["judge"] == "true", data
    assert data["selected_key_reached_worker"], "Refine lost the configured Codex credential"
    config.write_text('model_provider = "router"\n[model_providers.router]\nenv_key = "OPENAI_API_KEY"\n')
    unselected = subprocess.run(args, env=environment, capture_output=True, text=True, check=True)
    assert not json.loads(unselected.stdout)["selected_key_reached_worker"]
    config.write_text('model_provider = "router"\n[model_providers.router]\nenv_key = "XINDU_API_KEY"\n')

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
capture = os.environ['STAGE_CAPTURE']
Path(capture + '.tmp').write_text(os.getcwd())
Path(capture + '.tmp').replace(capture)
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
        self.assertEqual(result["score_exact"], "95/1")
        self.assertEqual(result["blocker_counts"], {"claude": 0, "codex": 0})

    def test_exact_score_and_per_provider_blocker_counts(self):
        def mutate(a):
            a["judges"][1]["criteria"][0]["score"] = 3.799999999
            a["judges"][0]["blockers"] = ["claude issue 1", "claude issue 2"]
            a["judges"][1]["blockers"] = ["codex issue 1"]
        rc, result = self.run_score(mutate)
        self.assertEqual(rc, 0)
        self.assertEqual(result["score"], 95.0)
        self.assertNotEqual(result["score_exact"], "95/1")
        self.assertEqual(result["score_exact"], "4749999999/50000000")
        self.assertEqual(result["blocker_counts"], {"claude": 2, "codex": 1})
        self.assertFalse(result["target_met"])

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

    def test_custom_max_disagreement_controls_target_and_validates_bounds(self):
        self.rubric["target"] = 80
        def diverge(a):
            for criterion in a["judges"][0]["criteria"]:
                criterion["score"] = 4
            for criterion in a["judges"][1]["criteria"]:
                criterion["score"] = 3.5
        rc, default_result = self.run_score(diverge)
        self.assertEqual(rc, 0)
        self.assertEqual(default_result["max_disagreement"], 10.0)
        self.assertEqual(default_result["disagreement"], 12.5)
        self.assertFalse(default_result["target_met"])

        self.rubric["max_disagreement"] = 15
        rc, relaxed = self.run_score(diverge)
        self.assertEqual(rc, 0)
        self.assertEqual(relaxed["max_disagreement"], 15.0)
        self.assertTrue(relaxed["target_met"])

        self.rubric["max_disagreement"] = 0
        rc, strict_fail = self.run_score(diverge)
        self.assertEqual(rc, 0)
        self.assertEqual(strict_fail["max_disagreement"], 0.0)
        self.assertFalse(strict_fail["target_met"])
        rc, strict_pass = self.run_score()
        self.assertEqual(rc, 0)
        self.assertTrue(strict_pass["target_met"])

        self.rubric["max_disagreement"] = 10
        def slightly_over(a):
            for criterion in a["judges"][0]["criteria"]:
                criterion["score"] = 3.8
            for criterion in a["judges"][1]["criteria"]:
                criterion["score"] = 3.399999999
        rc, over_result = self.run_score(slightly_over)
        self.assertEqual(rc, 0)
        self.assertFalse(over_result["target_met"])

        for bad in [-1, 100.1, True, None, "10", float("nan"), float("inf")]:
            with self.subTest(bad=bad):
                self.rubric["max_disagreement"] = bad
                rc, result = self.run_score()
                self.assertEqual(rc, 2)
                self.assertFalse(result["valid"])
                self.assertFalse(result["target_met"])

    def test_criterion_evidence_accepts_nonempty_string_list_and_fails_closed(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("refinement_score", ROOT / "scripts/refinement-score.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertEqual(module.evidence_text([" Section 1 ", "Section 2"], "e"), "Section 1 | Section 2")

        rc, result = self.run_score(
            lambda a: a["judges"][0]["criteria"][0].update(evidence=["Section 1: verified", "Section 2: checked"]))
        self.assertEqual(rc, 0)
        self.assertTrue(result["valid"])
        self.assertTrue(result["target_met"])

        for bad in [[], [""], ["   "], ["ok", " "], [123], [None], [True], [["nested"]], None, 42]:
            with self.subTest(bad=bad):
                rc, result = self.run_score(
                    lambda a, val=bad: a["judges"][0]["criteria"][0].update(evidence=val))
                self.assertEqual(rc, 2)
                self.assertFalse(result["valid"])
                self.assertFalse(result["target_met"])

        # Non-criterion text fields stay strictly single nonempty strings.
        for mutate in [
            lambda a: a["guards"][0].update(evidence=["tests.log: exit 0"]),
            lambda a: a["judges"][0].update(blockers=[["nested blocker"]]),
        ]:
            with self.subTest(mutate=mutate):
                rc, result = self.run_score(mutate)
                self.assertEqual(rc, 2)
                self.assertFalse(result["valid"])
                self.assertFalse(result["target_met"])

    def test_rejects_nonfinite_float_overflow_globally(self):
        """Reject 1e999 / -1e999 in both scored fields and arbitrary extra JSON fields."""
        rb = json.dumps(self.rubric).encode()
        rh = hashlib.sha256(rb).hexdigest()
        ah = hashlib.sha256(self.artifact).hexdigest()
        data = copy.deepcopy(self.assessment)
        data["artifact_sha256"] = ah
        for judge in data["judges"]:
            judge.update(rubric_sha256=rh, artifact_sha256=ah)
        (self.root / "artifact").write_bytes(self.artifact)

        for literal in ("1e999", "-1e999", "NaN", "Infinity", "-Infinity"):
            with self.subTest(target="assessment", literal=literal):
                (self.root / "rubric").write_bytes(rb)
                raw = json.dumps(data)[:-1] + f', "extra": {literal}}}'
                (self.root / "assessment").write_text(raw)
                proc = subprocess.run(
                    [sys.executable, str(ROOT / "scripts/refinement-score.py"),
                     str(self.root / "rubric"), str(self.root / "artifact"),
                     str(self.root / "assessment")],
                    text=True, capture_output=True,
                )
                self.assertEqual(proc.returncode, 2)
                res = json.loads(proc.stdout)
                self.assertFalse(res["valid"])
                self.assertFalse(res["target_met"])

            with self.subTest(target="rubric", literal=literal):
                raw_rubric = json.dumps(self.rubric)[:-1] + f', "extra": {literal}}}'
                (self.root / "rubric").write_text(raw_rubric)
                rh_bad = hashlib.sha256(raw_rubric.encode()).hexdigest()
                bad_a = copy.deepcopy(data)
                for judge in bad_a["judges"]:
                    judge["rubric_sha256"] = rh_bad
                (self.root / "assessment").write_text(json.dumps(bad_a))
                proc = subprocess.run(
                    [sys.executable, str(ROOT / "scripts/refinement-score.py"),
                     str(self.root / "rubric"), str(self.root / "artifact"),
                     str(self.root / "assessment")],
                    text=True, capture_output=True,
                )
                self.assertEqual(proc.returncode, 2)
                res = json.loads(proc.stdout)
                self.assertFalse(res["valid"])
                self.assertFalse(res["target_met"])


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

section_worker_finish
