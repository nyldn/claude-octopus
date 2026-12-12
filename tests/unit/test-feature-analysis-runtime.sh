#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'feature-analysis-runtime
        feature-analysis
        feature-policy
        feature-clarifications' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
feature-analysis-runtime)
# Exercise the shared runtime boundary with actual artifacts and offline seats.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Feature analysis runtime"
test_case "shared revision cache and bounded independent semantic seat"
if PYTHONDONTWRITEBYTECODE=1 python3 -I -B - "$SCRIPT_DIR/../../scripts/lib/feature-analysis-runtime.sh" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

LIBRARY = Path(sys.argv.pop(1)).resolve()


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name).resolve()
        self.feature = self.root / "specs/001-feature"
        self.feature.mkdir(parents=True)
        self.runtime = self.root / "runtime"
        self.runtime.mkdir()
        self.manifest = {"schema_version": 1, "feature_id": "test-feature", "complexity": "simple",
                         "authors": [{"provider": "claude", "model": "author-model"}]}
        self.write_manifest()
        (self.feature / "spec.md").write_text("- **B1**: First\n- **FR001**: Second\n")
        self.contract = {"schema_version": 1, "feature_id": "test-feature", "tasks": []}
        self.write_tasks()
        self.env = dict(os.environ, FEATURE_SOURCE_ROOT=str(self.root),
                        FEATURE_SELECTED="specs/001-feature", FEATURE_RUNTIME_DIR=str(self.runtime),
                        FIXTURE_ROOT=str(self.root), FIXTURE_MODE="success", FIXTURE_UNAVAILABLE="",
                        FIXTURE_BLOCKED="", FIXTURE_QUOTA="", FIXTURE_PIN="gpt-6.1-sol-pin",
                        OCTOPUS_CODEX_REASONING_LEVEL="high", PYTHONDONTWRITEBYTECODE="1")
        self.stub = r'''
octo_provider_canonical() {
    case "${1%%:*}" in
      codex*) printf 'codex\n';; agy*|gemini*|antigravity) printf 'agy\n';;
      claude-sdk*|anthropic-api|claude*) printf 'claude\n';;
      openrouter) printf 'openrouter\n';; *) return 1;;
    esac
}
octo_provider_allowed() { [[ ",${FIXTURE_BLOCKED:-}," != *",$1,"* ]]; }
octo_quota_is_dead() { [[ ",${FIXTURE_QUOTA:-}," == *",$1,"* ]]; }
octo_provider_readiness_result() {
    printf '%s|%s\n' "$1" "$2" >> "$FIXTURE_ROOT/readiness"
    [[ "$2" == static ]] || return 2
    if [[ ",${FIXTURE_UNAVAILABLE:-}," == *",$1,"* ]]; then
      printf '{"status":"degraded"}\n'
    else printf '{"status":"available"}\n'; fi
}
get_agent_model() {
    printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$FIXTURE_ROOT/models"
    case "$1" in codex*) printf '%s\n' "$FIXTURE_PIN";; agy*) printf 'gemini-pin\n';; *) printf 'claude-sonnet-pin\n';; esac
}
run_agent_sync_consultative() {
    [[ "$3" == 45 && "$4" == reviewer && "$5" == feature-analysis ]] || return 2
    printf '%s|%s|%s\n' "$1" "$OCTOPUS_CODEX_REASONING_LEVEL" "$5" >> "$FIXTURE_ROOT/calls"
    printf '%s' "$2" > "$FIXTURE_ROOT/prompt"
    case "$FIXTURE_MODE" in
      failed) printf 'private failure\n'; return 1;;
      timeout) printf 'private timeout\n'; return 124;;
      refusal) printf '{"schema_version":1,"status":"refused","findings":[]}\n'; return 0;;
      malformed) printf 'not JSON private text\n'; return 0;;
      slow) sleep 0.3;;
    esac
    python3 -I -B - "$FEATURE_ANALYSIS_CONTEXT" "$FIXTURE_MODE" <<'RESPONSE'
import json, sys
from pathlib import Path
context = json.loads(Path(sys.argv[1]).read_text())
snapshot = context["snapshots"][0]
first = snapshot["lines"][0]
source = {"path": snapshot["path"], "digest": snapshot["digest"],
          "line_start": first["line"], "line_end": first["line"], "quote": first["text"]}
if sys.argv[2] == "fabricated": source["quote"] = "Fabricated quote."
if sys.argv[2] == "wrong_digest": source["digest"] = "0" * 64
if sys.argv[2] == "outside": source["path"] = "../outside"
if sys.argv[2] == "stale":
    path = Path(context["source_root"]) / snapshot["path"]
    path.write_text(path.read_text() + "Changed during semantic review.\n")
response = {"schema_version": 1, "findings": [{"kind": "consistency", "severity": "medium",
            "summary": "Independently authored observation.", "sources": [source]}]}
print("## UNVERIFIED CONSULTATIVE OUTPUT\n\nAdvisory only.\n\n```octopus-feature-analysis")
print(json.dumps(response))
print("```\n\n## END UNVERIFIED CONSULTATIVE OUTPUT")
RESPONSE
}
'''

    def tearDown(self):
        self.tmp.cleanup()

    def write_manifest(self):
        (self.feature / "feature.json").write_text(json.dumps(self.manifest))

    def write_tasks(self):
        (self.feature / "tasks.md").write_text("```octopus-tasks\n" + json.dumps(self.contract) + "\n```\n")

    def command(self):
        return ["/bin/bash", "-c", self.stub + '\nsource "$1"\nfeature_analysis_preimplement\n',
                "feature-analysis-runtime", str(LIBRARY)]

    def run_boundary(self):
        result = subprocess.run(self.command(), env=self.env, text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        for raw_text in ("private failure", "private timeout", "not JSON private text"):
            self.assertNotIn(raw_text, result.stdout)
        return json.loads(result.stdout)

    def call_count(self):
        calls = self.root / "calls"
        return len(calls.read_text().splitlines()) if calls.exists() else 0

    def test_triggered_one_independent_seat_preserves_pin_and_effort(self):
        result = self.run_boundary()
        self.assertEqual(result["status"], "reviewed")
        self.assertEqual(result["attempts"], 1)
        self.assertEqual(result["selected"]["provider"], "codex")
        self.assertEqual(result["selected"]["model"], self.env["FIXTURE_PIN"])
        self.assertEqual(self.call_count(), 1)
        self.assertIn("codex:" + self.env["FIXTURE_PIN"] + "|high|feature-analysis", (self.root / "calls").read_text())
        self.assertEqual(result["verification"], "exact_source_quotes_only")
        summary = json.loads(Path(result["verified_summary_path"]).read_text())
        self.assertEqual(len(summary["findings"]), 1)

    def test_clean_complex_zero_calls_and_no_readiness(self):
        self.manifest["complexity"] = "complex"
        self.write_manifest()
        self.contract["tasks"] = [{"id": "T001", "identity": "stable", "requirements": ["B1", "FR001"]}]
        self.write_tasks()
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)
        self.assertEqual(self.call_count(), 0)
        self.assertFalse((self.root / "readiness").exists())

    def test_single_artifact_zero_calls(self):
        (self.feature / "tasks.md").unlink()
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)
        self.assertFalse((self.root / "readiness").exists())

    def test_missing_any_author_identity_skips(self):
        for authors in ([], [{"model": "known"}], [{"provider": "claude"}, {"provider": "unidentified"}]):
            with self.subTest(authors=authors):
                self.manifest["authors"] = authors
                self.write_manifest()
                result = self.run_boundary()
                self.assertEqual(result["attempts"], 0)
        self.assertEqual(self.call_count(), 0)

    def test_provider_wide_author_and_alias_exclusion(self):
        self.manifest["authors"] = [{"provider": "codex", "model": "another-model"},
                                    {"provider": "gemini-fast", "model": "another-model"},
                                    {"provider": "claude-sdk", "model": "another-model"}]
        self.write_manifest()
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)
        self.assertEqual(self.call_count(), 0)

    def test_unavailable_claim_prevents_later_second_host_attempt(self):
        self.env["FIXTURE_UNAVAILABLE"] = "codex,agy,claude-sonnet"
        first = self.run_boundary()
        self.assertEqual(first["attempts"], 0)
        self.env["FIXTURE_UNAVAILABLE"] = ""
        second = self.run_boundary()
        self.assertEqual(first["analysis_digest"], second["analysis_digest"])
        self.assertEqual(self.call_count(), 0)

    def test_failure_timeout_refusal_and_malformed_are_advisory(self):
        for mode in ("failed", "timeout", "refusal", "malformed"):
            with self.subTest(mode=mode):
                self.env["FIXTURE_MODE"] = mode
                (self.feature / "spec.md").write_text((self.feature / "spec.md").read_text() + mode + "\n")
                result = self.run_boundary()
                self.assertEqual(result["attempts"], 1)
                self.assertNotEqual(result["status"], "reviewed")
                before = self.call_count()
                self.run_boundary()
                self.assertEqual(before, self.call_count())
        self.assertEqual(self.call_count(), 4)

    def test_repeat_and_administrative_manifest_changes_share_attempt(self):
        first = self.run_boundary()
        original_report_time = Path(first["report_path"]).stat().st_mtime_ns
        self.run_boundary()
        self.manifest.update(analysis={"done": True}, phase="develop", task_completion=[], clarifications=[])
        self.write_manifest()
        second = self.run_boundary()
        self.assertEqual(first["analysis_digest"], second["analysis_digest"])
        self.assertEqual(self.call_count(), 1)
        self.assertEqual(original_report_time, Path(second["report_path"]).stat().st_mtime_ns)

    def test_changed_artifact_revision_gets_one_new_attempt(self):
        self.run_boundary()
        (self.feature / "spec.md").write_text((self.feature / "spec.md").read_text() + "New revision.\n")
        self.run_boundary()
        self.run_boundary()
        self.assertEqual(self.call_count(), 2)

    def test_concurrent_host_and_runtime_calls_have_one_claim(self):
        self.env["FIXTURE_MODE"] = "slow"
        processes = [subprocess.Popen(self.command(), env=self.env, text=True, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE) for _ in range(2)]
        for process in processes:
            stdout, stderr = process.communicate(timeout=15)
            self.assertEqual(process.returncode, 0, stderr)
            json.loads(stdout)
        self.assertEqual(self.call_count(), 1)

    def test_fabricated_wrong_digest_external_and_stale_quotes_not_published(self):
        for mode in ("fabricated", "wrong_digest", "outside", "stale"):
            with self.subTest(mode=mode):
                self.env["FIXTURE_MODE"] = mode
                (self.feature / "spec.md").write_text((self.feature / "spec.md").read_text() + mode + "\n")
                result = self.run_boundary()
                self.assertEqual(result["attempts"], 1)
                self.assertNotEqual(result["status"], "reviewed")
                self.assertFalse(Path(result["verified_summary_path"]).exists())

    def test_allowlist_and_quota_narrow_selection(self):
        self.env["FIXTURE_BLOCKED"] = "codex"
        result = self.run_boundary()
        self.assertEqual(result["selected"]["provider"], "agy")
        (self.feature / "spec.md").write_text((self.feature / "spec.md").read_text() + "Revision\n")
        self.env["FIXTURE_BLOCKED"] = ""
        self.env["FIXTURE_QUOTA"] = "codex,agy"
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)

    def test_unknown_routing_functions_skip_advisory(self):
        command = ["/bin/bash", "-c", 'source "$1"; feature_analysis_preimplement', "runtime", str(LIBRARY)]
        result = subprocess.run(command, env=self.env, text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["attempts"], 0)

    def test_runtime_symlink_is_not_followed_and_artifacts_not_changed(self):
        before = {p: p.read_bytes() for p in self.feature.iterdir()}
        outside = self.root / "elsewhere"
        outside.mkdir()
        (self.runtime / "analysis").symlink_to(outside, target_is_directory=True)
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)
        self.assertFalse(list(outside.iterdir()))
        self.assertEqual(before, {p: p.read_bytes() for p in self.feature.iterdir()})

    def test_artifact_author_provenance_is_included_and_invalidates_selection(self):
        first = self.run_boundary()
        self.manifest["artifacts"] = {"spec": {"path": "spec.md", "authors": [{"provider": "codex", "model": "author-pin"}]}}
        self.write_manifest()
        second = self.run_boundary()
        self.assertNotEqual(first["analysis_digest"], second["analysis_digest"])
        self.assertEqual(second["selected"]["provider"], "agy")

    def test_claude_profile_is_used_when_other_providers_authored(self):
        self.manifest["authors"] = [{"provider": "codex", "model": "author"}, {"provider": "agy", "model": "author"}]
        self.write_manifest()
        result = self.run_boundary()
        self.assertEqual(result["selected"]["agent"], "claude-sonnet")
        self.assertEqual(result["selected"]["provider"], "claude")
        self.assertEqual(self.call_count(), 1)

    def test_one_high_impact_finding_only_complex_feature_can_dispatch(self):
        self.contract["tasks"] = [{"id": "T001", "identity": "stable", "requirements": ["B1"]}]
        self.write_tasks()
        first = self.run_boundary()
        self.assertEqual(first["attempts"], 0)
        self.manifest["complexity"] = "complex"
        self.write_manifest()
        second = self.run_boundary()
        self.assertEqual(second["attempts"], 1)
        self.assertEqual(second["trigger"], "complex_high_impact_finding")

    def test_clean_bounded_empty_semantic_response_is_valid(self):
        self.stub = self.stub.replace('case "$FIXTURE_MODE" in', '''case "$FIXTURE_MODE" in
      empty) printf '{"schema_version":1,"findings":[]}\\n'; return 0;;''', 1)
        self.env["FIXTURE_MODE"] = "empty"
        result = self.run_boundary()
        self.assertEqual(result["status"], "reviewed")
        self.assertEqual(result["verified_findings"], 0)

    def test_oversized_semantic_output_is_private_and_not_verified(self):
        self.stub = self.stub.replace('case "$FIXTURE_MODE" in', '''case "$FIXTURE_MODE" in
      overlong)
          python3 -I -B - <<"PY_OVERLONG"
print("x" * 200000)
PY_OVERLONG
          return 0;;''', 1)
        self.env["FIXTURE_MODE"] = "overlong"
        result = self.run_boundary()
        self.assertEqual(result["status"], "failed")
        self.assertEqual(result["attempts"], 1)
        raw = Path(result["receipt_path"]).parent / "semantic.raw"
        self.assertEqual(raw.stat().st_size, 131072)
        self.assertEqual(raw.stat().st_mode & 0o777, 0o600)

    def test_policy_claim_without_policy_and_plan_quotes_is_unverified(self):
        self.stub = self.stub.replace('"kind": "consistency"', '"kind": "policy_violation"')
        result = self.run_boundary()
        self.assertEqual(result["status"], "unverified")
        self.assertFalse(Path(result["verified_summary_path"]).exists())

    def test_policy_claim_quotes_both_bound_policy_and_current_plan(self):
        text = "Use approved storage.\n"
        policy = self.root / "policy-snapshot.json"
        policy.write_text(json.dumps({"schema_version": 1, "source": "AGENTS.md", "text": text,
                                      "digest": hashlib.sha256(text.encode()).hexdigest()}))
        self.env["FEATURE_POLICY_SNAPSHOT"] = str(policy)
        (self.feature / "plan.md").write_text("Use alternate storage.\n")
        self.stub = self.stub.replace('response = {"schema_version": 1,', '''policy_snapshot = next(s for s in context["snapshots"] if s["path"] == "AGENTS.md")
policy_line = policy_snapshot["lines"][0]
policy_evidence = {"path": policy_snapshot["path"], "digest": policy_snapshot["digest"],
                   "line_start": policy_line["line"], "line_end": policy_line["line"], "quote": policy_line["text"]}
response = {"schema_version": 1,''')
        self.stub = self.stub.replace('"kind": "consistency"', '"kind": "policy_violation"')
        self.stub = self.stub.replace('"sources": [source]', '"sources": [source, policy_evidence]')
        result = self.run_boundary()
        self.assertEqual(result["status"], "reviewed")
        summary = json.loads(Path(result["verified_summary_path"]).read_text())
        self.assertEqual(len(summary["findings"][0]["sources"]), 2)

    def test_absent_optional_runtime_snapshot_preserves_deterministic_report(self):
        self.env["FEATURE_POLICY_SNAPSHOT"] = str(self.root / "absent-policy.json")
        result = self.run_boundary()
        self.assertTrue(Path(result["report_path"]).exists())
        self.assertEqual(self.call_count(), 1)

    def test_relative_runtime_contract_resolves_under_feature_source_root(self):
        contract = {"schema_version": 1, "feature_id": "test-feature", "tasks": [
                    {"id": "T001", "identity": "stable", "requirements": ["B1", "FR001"]}]}
        (self.root / "contract.json").write_text(json.dumps(contract))
        self.env["FEATURE_TASK_CONTRACT"] = "contract.json"
        result = self.run_boundary()
        self.assertEqual(result["attempts"], 0)
        self.assertEqual(self.call_count(), 0)


unittest.main()
PY
then test_pass
else test_fail "feature analysis runtime fixtures failed"
fi
test_case "source safe with caller options and traps"
if /bin/bash -c '
  set +e +u
  flags=$-
  directory=$PWD
  traps=$(trap -p)
  source "$1"
  source "$1"
  [[ "$flags" == "$-" && "$directory" == "$PWD" && "$traps" == "$(trap -p)" ]]
  declare -F feature_analysis_preimplement >/dev/null
' runtime "$SCRIPT_DIR/../../scripts/lib/feature-analysis-runtime.sh"; then
    test_pass
else test_fail "runtime library changed caller state"
fi
test_case "AGY feature-analysis crash cannot retry"
if (
    source "$SCRIPT_DIR/../../scripts/lib/agent-sync.sh"
    fixture="$TEST_TMP_DIR/analysis-signal"
    mkdir -p "$fixture/results"
    export RESULTS_DIR="$fixture/results"
    fake_provider="$fixture/provider.sh"
    export ATTEMPT_FILE="$fixture/attempts"
    cat > "$fake_provider" <<'PROVIDER'
#!/usr/bin/env bash
printf 'attempt\n' >> "$ATTEMPT_FILE"
printf 'synthetic crash\n' >&2
exit 139
PROVIDER
    chmod 755 "$fake_provider"
    log() { :; }
    classify_task() { printf 'standard\n'; }
    get_role_for_context() { printf 'reviewer\n'; }
    apply_persona() { printf '%s\n' "$2"; }
    load_earned_skills() { :; }
    build_provider_context() { :; }
    enforce_context_budget() { printf '%s\n' "$1"; }
    get_agent_model() { printf 'fixture-model\n'; }
    estimate_agent_call_cost() { printf '0\n'; }
    check_provider_health() { return 0; }
    record_agent_call() { :; }
    run_contract_transition() { :; }
    get_agent_command() { printf '%s\n' "$fake_provider"; }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    octo_dispatch_command_argv_json() { printf '[]\n'; }
    octo_dispatch_plan_create() { printf '{}\n'; }
    octo_dispatch_plan_load_argv() { OCTO_DISPATCH_PLAN_ARGV=("$fake_provider"); }
    octo_dispatch_plan_record() { :; }
    run_with_timeout() { printf '%s\n' "$1" >> "$fixture/timeouts"; shift; "$@"; }
    stop_quota_watcher() { :; }
    update_agent_status() { :; }
    octo_estimate_tokens_for_file() { printf '0\n'; }
    classify_agent_output() { printf 'ok:\n'; }
    wrap_cli_output() { printf '%s\n' "$2"; }
    write_agent_status() { :; }
    for global_timeout in 0 600; do
        : > "$ATTEMPT_FILE"
        : > "$fixture/timeouts"
        rc=0
        OCTOPUS_AGENT_TIMEOUT="$global_timeout" OCTOPUS_PERSISTENCE_AVAILABLE=true run_agent_sync 'agy:fixture-model' 'Check artifacts' 45 reviewer feature-analysis >"$fixture/output" 2>"$fixture/error" || rc=$?
        attempts="$(wc -l < "$ATTEMPT_FILE" | tr -d ' ')"
        actual_timeout="$(cat "$fixture/timeouts")"
        if [[ "$rc" != 139 || "$attempts" != 1 || ! "$actual_timeout" =~ ^[1-9][0-9]*$ ]] ||
            [[ "$actual_timeout" -gt 45 ]]; then
            printf 'Signal fixture rc=%s attempts=%s timeout=%s\n' "$rc" "$attempts" "$actual_timeout" >&2
            cat "$fixture/error" >&2
            exit 1
        fi
    done
); then test_pass
else test_fail "feature analysis caused more than one AGY provider invocation"
fi
test_summary
;;

feature-analysis)
# Run the actual offline analyser and check that sourcing preserves the caller.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Deterministic feature analysis"
test_case "functional CLI fixtures without provider calls"
if PYTHONDONTWRITEBYTECODE=1 python3 "$SCRIPT_DIR/feature_analysis_fixture.py" \
    "$SCRIPT_DIR/../../scripts/helpers/feature-analysis.py"; then
    test_pass
else
    test_fail "feature analysis fixture failed"
fi
test_case "library is source safe under Bash 3.2"
if /bin/bash -c '
    set +e +u
    before_flags=$-
    before_pwd=$PWD
    before_traps=$(trap -p)
    source "$1"
    source "$1"
    [[ "$before_flags" == "$-" && "$before_pwd" == "$PWD" && "$before_traps" == "$(trap -p)" ]]
    declare -F octo_feature_analyze >/dev/null
' feature-analysis "$SCRIPT_DIR/../../scripts/lib/feature-analysis.sh"; then
    test_pass
else
    test_fail "source changed caller state or helper missing"
fi
test_case "confined root crosses an execute-only ancestor"
# Hosted CI temp dirs are readable, so build the 0711-style ancestor explicitly.
# Without O_PATH (macOS) the helper keeps O_RDONLY, which cannot cross it.
if ! python3 -I -B - 2>/dev/null <<'PY_O_PATH'
import os
os.O_PATH
PY_O_PATH
then
    test_skip "os.O_PATH is unavailable on this platform"
else
traverse_tmp="$(mktemp -d)"
mkdir -p "$traverse_tmp/outer/project"
chmod 0111 "$traverse_tmp/outer"
if PYTHONDONTWRITEBYTECODE=1 python3 -I -B - "$SCRIPT_DIR/../../scripts/helpers/feature-analysis.py" \
    "$traverse_tmp/outer/project" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("feature_analysis", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
root = module.ConfinedRoot(sys.argv[2])
os.listdir(root.fd)  # The root itself must still be readable.
root.close()
PY
then
    test_pass
else
    test_fail "ConfinedRoot needs read access to every ancestor"
fi
chmod 0755 "$traverse_tmp/outer"
rm -rf "$traverse_tmp"
fi
test_summary
;;

feature-policy)
# Functional policy discovery and citation checks using disposable repositories.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "feature policy"
test_case "actual Python helper acceptance"
if python3 -I -B - "$PROJECT_ROOT" <<'PY'
import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO = Path(sys.argv[1])
HELPER = REPO / "scripts/helpers/feature-policy.py"
WRAPPER = REPO / "scripts/lib/feature-policy.sh"


class PolicyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="octopus-policy-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.project = self.root / "project with spaces"
        self.project.mkdir()

    def write(self, path, text):
        file = self.project / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def call(self, *args, success=True):
        proc = subprocess.run([sys.executable, str(HELPER), *map(str, args)],
                              capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0 if success else 1, proc.stderr + proc.stdout)
        return json.loads(proc.stdout)

    def bind(self, configured=None):
        args = ["bind", "--root", self.project]
        if configured is not None:
            args.extend(["--configured", configured])
        return self.call(*args)

    def test_empty_configured_policy_is_omitted(self):
        self.write("AGENTS.md", "Preserve files.\n")
        selected = self.bind("")
        self.assertEqual(selected["source"], "AGENTS.md")
        self.assertFalse(any(item["path"] == "" for item in selected["candidates"]))
        self.assertFalse(any("unsafe-path ()" in warning for warning in selected["warnings"]))

    def evidence(self):
        self.write("AGENTS.md", "# Guidance\nDo not deploy automatically.\nPreserve unrelated files.\n")
        snapshot = self.bind()
        plan = self.write("plan.md", "# Plan\nDeploy automatically.\nRun local checks.\n")
        finding = {"source": "AGENTS.md", "digest": snapshot["digest"],
                   "line_start": 2, "line_end": 2, "quote": "Do not deploy automatically.",
                   "plan_digest": hashlib.sha256(plan.read_bytes()).hexdigest(),
                   "plan_line_start": 2, "plan_line_end": 2, "plan_action": "Deploy automatically.",
                   "description": "The proposed action contradicts the cited policy."}
        return snapshot, plan, finding

    def verify(self, snapshot, plan, findings, success=True):
        policy_file = self.root / "runtime-policy.json"
        findings_file = self.root / "findings.json"
        policy_file.write_text(json.dumps(snapshot))
        findings_file.write_text(json.dumps(findings))
        return self.call("verify", "--policy", policy_file, "--plan", plan,
                         "--findings", findings_file, success=success)

    def test_agents_only_and_no_creation(self):
        file = self.write("AGENTS.md", "Keep source history.\n")
        before = set(self.project.rglob("*"))
        result = self.bind()
        self.assertEqual(result["source"], "AGENTS.md")
        self.assertEqual(result["digest"], hashlib.sha256(file.read_bytes()).hexdigest())
        self.assertEqual(result["passages"], [{"line": 1, "text": "Keep source history."}])
        self.assertEqual(before, set(self.project.rglob("*")))

    def test_full_precedence_and_passed_over_sources(self):
        paths = [".specify/memory/constitution.md", "docs/policy.md", "AGENTS.md", "CLAUDE.md",
                 "CONTRIBUTING.md", ".github/CONTRIBUTING.md"]
        for path in paths:
            self.write(path, "Policy from " + path + "\n")
        for index, path in enumerate(paths):
            with self.subTest(winner=path):
                result = self.bind("docs/policy.md")
                self.assertEqual(result["source"], path)
                self.assertEqual([item["path"] for item in result["candidates"]], paths)
                self.assertEqual([item["path"] for item in result["candidates"] if item["status"] == "passed-over"], paths[index + 1:])
                (self.project / path).unlink()

    def test_none_is_unbound_without_side_effects(self):
        result = self.bind()
        self.assertIsNone(result["source"])
        self.assertIsNone(result["digest"])
        self.assertIn("no project policy source found", result["warnings"])
        self.assertEqual(list(self.project.iterdir()), [])

    def test_empty_unreadable_and_invalid_sources_fall_through(self):
        self.write(".specify/memory/constitution.md", " \n\t")
        unreadable = self.write("docs/policy.md", "Unavailable.\n")
        unreadable.chmod(0)
        self.addCleanup(unreadable.chmod, 0o600)
        (self.project / "AGENTS.md").write_bytes(b"\xff")
        self.write("CLAUDE.md", "Valid fallback.\n")
        result = self.bind("docs/policy.md")
        self.assertEqual(result["source"], "CLAUDE.md")
        self.assertEqual([item.get("reason") for item in result["candidates"][:3]],
                         ["empty", "unreadable", "invalid-utf8"])
        self.assertEqual(len(result["warnings"]), 3)

    def test_unsafe_configured_paths_cannot_escape(self):
        outside = self.root / "outside-policy.md"
        outside.write_text("External private content.\n")
        self.write("AGENTS.md", "Use the repository policy.\n")
        for configured in ("../outside-policy.md", str(outside), "docs/../policy.md", "./AGENTS.md", "docs//policy.md"):
            with self.subTest(path=configured):
                result = self.bind(configured)
                self.assertEqual(result["source"], "AGENTS.md")
                self.assertEqual(result["candidates"][1]["reason"], "unsafe-path")
                self.assertNotIn("External private content", json.dumps(result))

    def test_leaf_and_directory_symlinks_are_skipped(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "constitution.md").write_text("External content.\n")
        self.project.joinpath(".specify").mkdir()
        self.project.joinpath(".specify/memory").symlink_to(outside, target_is_directory=True)
        self.project.joinpath("AGENTS.md").symlink_to(outside / "constitution.md")
        self.write("CLAUDE.md", "Fallback.\n")
        result = self.bind()
        self.assertEqual(result["source"], "CLAUDE.md")
        self.assertEqual(result["candidates"][0]["reason"], "unsafe-path")
        self.assertEqual(result["candidates"][1]["reason"], "unsafe-path")
        self.assertNotIn("External content", json.dumps(result))

    def test_nonregular_oversized_control_and_line_limits(self):
        self.project.joinpath("AGENTS.md").mkdir()
        self.write("CLAUDE.md", "x" * 262145)
        self.write("CONTRIBUTING.md", "Keep changes.\x00")
        self.write(".github/CONTRIBUTING.md", "x\n" * 10001)
        result = self.bind()
        self.assertIsNone(result["source"])
        self.assertEqual([item.get("reason") for item in result["candidates"][1:]],
                         ["not-regular-file", "too-large", "invalid-text", "too-many-lines"])

    def test_utf8_crlf_and_no_trailing_newline_have_exact_digest(self):
        file = self.project / "AGENTS.md"
        file.write_bytes("# Café\r\nKeep résumé text.".encode())
        result = self.bind()
        self.assertEqual(result["digest"], hashlib.sha256(file.read_bytes()).hexdigest())
        self.assertEqual(result["passages"][0]["text"], "# Café")
        self.assertEqual(result["text"].encode(), file.read_bytes())
        plan = self.write("plan.md", "Keep résumé text.")
        finding = {"source": result["source"], "digest": result["digest"], "line_start": 2,
                   "line_end": 2, "quote": "Keep résumé text.", "plan_digest": hashlib.sha256(plan.read_bytes()).hexdigest(),
                   "plan_line_start": 1, "plan_line_end": 1, "plan_action": "Keep résumé text."}
        checked = self.verify(result, plan, [finding])
        self.assertEqual(checked["verified_violations"], [finding])

    def test_exact_policy_and_plan_evidence_verified_without_rewriting(self):
        snapshot, plan, finding = self.evidence()
        before = plan.read_bytes()
        result = self.verify(snapshot, plan, {"findings": [finding]})
        self.assertEqual(result["verified_violations"], [finding])
        self.assertEqual(result["unsupported_observations"], [])
        self.assertEqual(plan.read_bytes(), before)

    def test_fabricated_policy_plan_source_digest_and_ranges_rejected(self):
        snapshot, plan, finding = self.evidence()
        variants = {"source": "CLAUDE.md", "digest": "0" * 64, "quote": "Invented principle.",
                    "line_start": 100, "line_end": True, "plan_digest": "1" * 64,
                    "plan_action": "Invented action.", "plan_line_start": 0,
                    "plan_line_end": 4}
        observations = []
        for key, value in variants.items():
            item = copy.deepcopy(finding)
            item[key] = value
            observations.append(item)
        observations.append({"description": "A semantic observation without source evidence."})
        result = self.verify(snapshot, plan, observations)
        self.assertEqual(result["verified_violations"], [])
        self.assertEqual(len(result["unsupported_observations"]), len(observations))

    def test_plan_revision_invalidates_old_action_evidence(self):
        snapshot, plan, finding = self.evidence()
        plan.write_text("# Plan\nDeploy automatically.\nRun broader checks.\n")
        result = self.verify(snapshot, plan, [finding])
        self.assertEqual(result["verified_violations"], [])
        self.assertEqual(result["unsupported_observations"][0]["reason"], "plan-digest-mismatch")

    def test_snapshot_mutation_and_missing_policy_do_not_verify(self):
        snapshot, plan, finding = self.evidence()
        for mutation in ("text", "passages"):
            changed = copy.deepcopy(snapshot)
            if mutation == "text":
                changed["text"] += "Unbound principle.\n"
            else:
                changed["passages"][1]["text"] = "Invented principle."
            result = self.verify(changed, plan, [finding])
            self.assertEqual(result["verified_violations"], [])
            self.assertEqual(result["unsupported_observations"][0]["reason"], "invalid-policy-snapshot")
        result = self.verify({"schema_version": 1, "source": None}, plan, [finding])
        self.assertEqual(result["verified_violations"], [])
        self.assertIn("no project policy source found", result["warnings"])

    def test_runtime_input_symlink_invalid_json_and_size_fail_closed(self):
        snapshot, plan, finding = self.evidence()
        policy = self.root / "snapshot.json"
        policy.write_text(json.dumps(snapshot))
        findings = self.root / "findings.json"
        findings.write_text(json.dumps([finding]))
        link = self.root / "link.json"
        link.symlink_to(policy)
        result = self.call("verify", "--policy", link, "--plan", plan, "--findings", findings, success=False)
        self.assertEqual(result["verified_violations"], [])
        policy.write_text("not json")
        self.assertEqual(self.call("verify", "--policy", policy, "--plan", plan, "--findings", findings,
                                   success=False)["error"], "invalid-json")
        plan.write_bytes(b"x" * 1048577)
        policy.write_text(json.dumps(snapshot))
        self.assertEqual(self.call("verify", "--policy", policy, "--plan", plan, "--findings", findings,
                                   success=False)["error"], "too-large")

    def test_large_policy_is_read_fully_without_preview_truncation(self):
        content = "Keep changes scoped. " * 6000 + "\nFinal required instruction.\n"
        file = self.write("AGENTS.md", content)
        result = self.bind()
        self.assertEqual(result["text"], content)
        self.assertEqual(result["digest"], hashlib.sha256(file.read_bytes()).hexdigest())
        self.assertEqual(result["passages"][-1]["text"], "Final required instruction.")

    def test_runtime_json_ambiguity_is_rejected(self):
        snapshot, plan, finding = self.evidence()
        policy = self.root / "snapshot.json"
        policy.write_text(json.dumps(snapshot))
        findings = self.root / "findings.json"
        for content, error in (("{\"findings\":[],\"findings\":[]}", "duplicate-json-key"),
                               ("[NaN]", "invalid-json-constant")):
            findings.write_text(content)
            result = self.call("verify", "--policy", policy, "--plan", plan,
                               "--findings", findings, success=False)
            self.assertEqual(result["error"], error)
        snapshot["schema_version"] = True
        self.assertEqual(self.verify(snapshot, plan, [finding])["verified_violations"], [])

    def test_findings_limit_and_full_line_quotes(self):
        snapshot, plan, finding = self.evidence()
        result = self.verify(snapshot, plan, [finding] * 257, success=False)
        self.assertEqual(result["error"], "invalid-findings")
        finding["quote"] = "Do not deploy"
        self.assertEqual(self.verify(snapshot, plan, [finding])["verified_violations"], [])

    def test_bash_wrappers_are_source_safe_and_match_cli(self):
        snapshot, plan, finding = self.evidence()
        policy = self.root / "runtime.json"
        observations = self.root / "observations.json"
        policy.write_text(json.dumps(snapshot))
        observations.write_text(json.dumps([finding]))
        script = 'set -eu; before="$-"; source "$1"; [[ "$before" == "$-" ]]; feature_policy_bind "$2"'
        proc = subprocess.run(["/bin/bash", "-c", script, "policy-wrapper", str(WRAPPER), str(self.project)],
                              text=True, capture_output=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout), snapshot)
        script = 'set -eu; source "$1"; feature_policy_verify "$2" "$3" "$4"'
        proc = subprocess.run(["/bin/bash", "-c", script, "policy-wrapper", str(WRAPPER), str(policy), str(plan), str(observations)],
                              text=True, capture_output=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout)["verified_violations"], [finding])


unittest.main(argv=["feature-policy"], verbosity=2)
PY
then
    test_pass
else
    test_fail "Python acceptance failed"
fi
test_summary
;;

feature-clarifications)
# Exercise clarification state through actual CLI calls in temporary directories.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "feature clarifications"
test_case "actual Python helper acceptance"
if python3 -I -B - "$PROJECT_ROOT" <<'PY'
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO = Path(sys.argv[1])
HELPER = REPO / "scripts/helpers/feature-clarifications.py"
WRAPPER = REPO / "scripts/lib/feature-clarifications.sh"
FULL_SPEC = """# Specification
## Purpose
Serve account owners.
## Actors
Account owner and administrator.
## Behaviors
FR-001: Export a report.
## Constraints
Keep audit history.
## Dependencies
Use the existing database.
## Acceptance Definition
Given an account owner
When the owner requests FR-001 export
Then one report is returned.
Postcondition: The report has its expected columns.
"""


def fence(markers):
    return "\n```octopus-clarifications\n" + json.dumps(markers) + "\n```\n"


def decision(question, **extra):
    result = dict(question=question, kind="user_decision", category="scope")
    result.update(extra)
    return result


def explicit(question_id, answer="Keep the existing scope.", **extra):
    return dict(question_id=question_id, answer=answer,
                provenance={"kind": "native_question_response", "actor": "user", "response_id": "native-round-1"}, **extra)


class ClarificationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="octopus-clarifications-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.serial = 0

    def file(self, content, name=None):
        self.serial += 1
        path = self.root / (name or "fixture " + str(self.serial))
        path.write_text(content, encoding="utf-8")
        return path

    def json_file(self, value):
        return self.file(json.dumps(value))

    def call(self, *args, ok=True):
        proc = subprocess.run([sys.executable, str(HELPER), *map(str, args)],
                              text=True, capture_output=True, timeout=10)
        self.assertEqual(proc.returncode, 0 if ok else 1, proc.stderr + proc.stdout)
        return json.loads(proc.stdout)

    def collect(self, spec=FULL_SPEC, challenge=None, previous=None):
        path = self.file(spec)
        before = path.read_bytes()
        args = ["collect", "--spec", path]
        if challenge is not None:
            args += ["--challenge", self.file(challenge)]
        if previous is not None:
            args += ["--previous", self.json_file(previous)]
        output = self.call(*args)
        self.assertEqual(path.read_bytes(), before)
        return output

    def answer(self, markers, responses):
        return self.call("answer", "--markers", self.json_file(markers), "--answers", self.json_file(responses))

    def gate(self, markers, phase="develop", task=None, requirements=None):
        args = ["gate", "--markers", self.json_file(markers), "--phase", phase]
        if task is not None:
            args += ["--task-id", task]
        if requirements is not None:
            args += ["--requirements", *requirements]
        return self.call(*args)

    def test_inline_and_challenger_decisions_merge_without_source_rewrite(self):
        source = FULL_SPEC + "\nQuoted source stays exact.\n[NEEDS CLARIFICATION: Which export formats?]\n"
        challenge = "Challenge\n[NEEDS CLARIFICATION: What is the acceptance threshold?]\n"
        result = self.collect(source, challenge)
        self.assertEqual(len(result["markers"]), 2)
        self.assertTrue(result["spec_text"].startswith(source))
        self.assertIn("[NEEDS CLARIFICATION: What is the acceptance threshold?]", result["spec_text"])
        self.assertEqual(len(result["batch"]), 2)
        self.assertLess(result["score"]["percentage"], 100)

    def test_classification_excludes_technical_and_unknown_kinds(self):
        markers = [{"kind": "technical", "question": "Which library function is fastest?"},
                   {"kind": "unknown", "question": "Is this unresolved?"},
                   decision("Which acceptance threshold?", category="acceptance")]
        spec = FULL_SPEC + fence(markers[:2]) + "[NEEDS CLARIFICATION: Which library function is fastest?]\n"
        result = self.collect(spec, fence(markers[2:]))
        self.assertEqual([m["question"] for m in result["markers"]], ["Which acceptance threshold?"])
        self.assertNotIn("[NEEDS CLARIFICATION: Which library function is fastest?]", result["spec_text"])
        self.assertTrue(result["warnings"])

    def test_identity_keeps_ids_after_reorder_and_reword(self):
        initial = self.collect(FULL_SPEC + fence([decision("Which format?", identity="format-choice"),
                                                decision("Which retention?", identity="retention-choice")]))
        ids = {m["identity"]: m["id"] for m in initial["markers"]}
        replanned = self.collect(FULL_SPEC + fence([decision("What retention period should apply?", identity="retention-choice"),
                                                  decision("What output format should apply?", identity="format-choice")]), previous=initial)
        self.assertEqual(len(replanned["markers"]), 2)
        self.assertEqual({m["identity"]: m["id"] for m in replanned["markers"]}, ids)
        self.assertIn("What output format should apply?", replanned["spec_text"])

    def test_removed_unanswered_marker_is_retained_and_rendered(self):
        initial = self.collect(FULL_SPEC + "[NEEDS CLARIFICATION: Which format?]\n")
        rerun = self.collect(FULL_SPEC, previous=initial)
        self.assertEqual(rerun["markers"][0]["id"], initial["markers"][0]["id"])
        self.assertEqual(rerun["score"]["open_count"], 1)
        self.assertIn("[NEEDS CLARIFICATION: Which format?]", rerun["spec_text"])
        self.assertLess(rerun["score"]["percentage"], 100)

    def test_explicit_identity_does_not_merge_unrelated_same_question(self):
        result = self.collect(FULL_SPEC + fence([decision("Which threshold?", identity="export", requirements=["FR-001"]),
                                                decision("Which threshold?", identity="import", requirements=["FR-002"])]))
        self.assertEqual(len(result["markers"]), 2)
        self.assertNotEqual(result["markers"][0]["id"], result["markers"][1]["id"])

    def test_skipped_partial_unmatched_and_model_answers_remain_open(self):
        state = self.collect(FULL_SPEC + fence([decision("Which format?"), decision("Which scope?"), decision("Which threshold?")]))
        skipped = self.answer(state, {"answers": []})
        self.assertEqual(skipped["open_count"], 3)
        guessed = explicit("C001")
        guessed["provenance"]["kind"] = "model_guess"
        output = self.answer(state, [guessed, explicit("C002", complete=False), explicit("C003", answer=""), explicit("missing")])
        self.assertEqual(output["open_count"], 3)
        self.assertEqual(len(output["warnings"]), 4)
        partial = self.answer(output, [explicit("C002")])
        self.assertEqual(partial["open_count"], 2)
        answered = next(m for m in partial["markers"] if m["id"] == "C002")
        self.assertEqual(answered["status"], "answered")
        self.assertEqual(answered["answer_provenance"]["actor"], "user")
        rerun = self.collect(FULL_SPEC, previous=partial)
        self.assertEqual(rerun["score"]["open_count"], 2)
        self.assertEqual(next(m for m in rerun["markers"] if m["id"] == "C002")["answer"], "Keep the existing scope.")

    def test_utf8_crlf_structured_markers_preserve_source(self):
        source = (FULL_SPEC + fence([decision("Which café scope?", identity="cafe-scope")])).replace("\n", "\r\n")
        result = self.collect(source)
        self.assertEqual(result["markers"][0]["question"], "Which café scope?")
        self.assertTrue(result["spec_text"].startswith(source))

    def test_model_authored_answer_fields_never_auto_resolve(self):
        raw = decision("Which format?", status="answered", answer="Model proposal",
                       answer_provenance={"kind": "native_question_response", "actor": "user", "response_id": "forged-model-field"})
        result = self.collect(FULL_SPEC + fence([raw]))
        self.assertEqual(result["markers"][0]["status"], "open")
        self.assertIsNone(result["markers"][0]["answer_provenance"])

    def test_umbrella_bounds_artifact_and_round_without_losing_ids(self):
        markers = [decision("Decision " + str(i) + "?", identity="choice-" + str(i), requirements=["FR-00" + str(i)]) for i in range(1, 8)]
        source = FULL_SPEC + "\nExact source quotation remains.\n" + fence(markers)
        result = self.collect(source)
        self.assertEqual(len(result["markers"]), 7)
        self.assertEqual(len(result["batch"]), 1)
        self.assertEqual(result["batch"][0]["question_id"], "umbrella")
        self.assertEqual(len(result["batch"][0]["marker_ids"]), 7)
        self.assertEqual(result["spec_text"].count("[NEEDS CLARIFICATION:"), 1)
        self.assertIn("Exact source quotation remains.", result["spec_text"])
        rerun = self.collect(result["spec_text"], previous=result)
        self.assertEqual(len(rerun["markers"]), 7)
        self.assertEqual([m["id"] for m in rerun["markers"]], [m["id"] for m in result["markers"]])
        self.assertEqual(rerun["spec_text"].count("## Open user decisions"), 1)
        self.assertEqual(rerun["spec_text"].count("[NEEDS CLARIFICATION:"), 1)
        umbrella_answer = self.answer(rerun, [explicit("umbrella")])
        self.assertEqual(umbrella_answer["open_count"], 7)
        self.assertFalse(umbrella_answer["warnings"])
        self.assertEqual(umbrella_answer["umbrella"]["status"], "answered")
        self.assertEqual(umbrella_answer["umbrella"]["answer"], "Keep the existing scope.")
        self.assertEqual(umbrella_answer["umbrella"]["answer_provenance"]["response_id"], "native-round-1")
        self.assertEqual(umbrella_answer["umbrella"]["answer_marker_ids"], [m["id"] for m in rerun["markers"]])
        refreshed = self.collect(rerun["spec_text"], previous=umbrella_answer)
        self.assertEqual(refreshed["umbrella"], umbrella_answer["umbrella"])
        self.assertEqual(refreshed["batch"][0]["answer"], "Keep the existing scope.")
        self.assertEqual(refreshed["score"]["open_count"], 7)
        self.assertTrue(all(m["status"] == "open" and m["answer_provenance"] is None for m in refreshed["markers"]))
        partial = self.answer(rerun, [explicit(m["id"]) for m in rerun["markers"][:4]])
        smaller = self.collect(rerun["spec_text"], previous=partial)
        self.assertEqual(smaller["score"]["open_count"], 3)
        self.assertEqual(len(smaller["batch"]), 3)
        self.assertEqual(smaller["spec_text"].count("[NEEDS CLARIFICATION:"), 3)

    def test_umbrella_answer_preserves_unresolved_gates_and_new_scope(self):
        markers = [decision("Choice " + str(i) + "?", identity="choice-" + str(i), task_ids=["T001"],
                            blocking_phases=["develop"], blocking_reason="The output depends on this choice.") for i in range(4)]
        initial = self.collect(FULL_SPEC + fence(markers))
        question_id = initial["batch"][0]["question_id"]
        response = explicit(question_id, answer="Use CSV for all four choices.")
        answered = self.answer(initial, [response])
        self.assertEqual(answered["umbrella"]["answer"], response["answer"])
        self.assertEqual(answered["open_count"], 4)
        gate = self.gate(answered, task="T001")
        self.assertFalse(gate["allowed"])
        self.assertEqual(gate["blocked_ids"], [m["id"] for m in initial["markers"]])
        self.assertEqual(gate["batch"][0]["answer_provenance"], response["provenance"])
        revised = self.collect(FULL_SPEC + fence(markers[::-1] + [decision("Which retention?", identity="retention")]), previous=answered)
        self.assertEqual(revised["score"]["open_count"], 5)
        self.assertEqual(revised["umbrella"]["answer_marker_ids"], initial["umbrella"]["marker_ids"])
        self.assertEqual(len(revised["umbrella"]["marker_ids"]), 5)
        self.assertEqual(revised["umbrella"]["answer"], response["answer"])

    def test_umbrella_only_explicit_constituent_answers_resolve_markers(self):
        initial = self.collect(FULL_SPEC + fence([decision("Choice " + str(i) + "?") for i in range(4)]))
        summary = explicit(initial["batch"][0]["question_id"], answer="Resolve every choice with CSV.")
        partial = self.answer(initial, [summary, explicit("C001", "CSV only.")])
        self.assertEqual(partial["open_count"], 3)
        self.assertEqual([m["id"] for m in partial["markers"] if m["status"] == "answered"], ["C001"])
        refreshed = self.collect(FULL_SPEC, previous=partial)
        self.assertEqual(refreshed["umbrella"]["answer"], summary["answer"])
        self.assertEqual([q["question_id"] for q in refreshed["batch"]], ["C002", "C003", "C004"])
        resolved = self.answer(refreshed, [explicit(q["question_id"], "CSV only.") for q in refreshed["batch"]])
        self.assertEqual(resolved["open_count"], 0)
        self.assertEqual(resolved["umbrella"]["answer_provenance"], summary["provenance"])
        self.assertTrue(all(m["answer"] == "CSV only." for m in resolved["markers"]))

    def test_umbrella_requires_complete_native_user_provenance(self):
        initial = self.collect(FULL_SPEC + fence([decision("Choice " + str(i) + "?") for i in range(4)]))
        guessed = explicit("umbrella")
        guessed["provenance"]["kind"] = "model_guess"
        output = self.answer(initial, [guessed, explicit("umbrella", complete=False), explicit("umbrella", answer="")])
        self.assertEqual(output["open_count"], 4)
        self.assertEqual(len(output["warnings"]), 3)
        self.assertNotIn("answer", output["umbrella"])
        self.assertNotIn("answer_provenance", output["umbrella"])

    def test_task_gate_blocks_only_matching_explicit_load_bearing_decisions(self):
        state = self.collect(FULL_SPEC + fence([decision("Which format?", task_ids=["T001"], requirements=["FR-001"],
                                                       phases=["develop"], blocking_phases=["develop"],
                                                       blocking_reason="T001 cannot select its output contract until the format is chosen."),
                                                decision("Which scope?", task_ids=["T002"], phases=["develop"])]))
        affected = self.gate(state, task="T001")
        self.assertFalse(affected["allowed"])
        self.assertEqual(affected["blocked_ids"], ["C001"])
        self.assertIn("cannot select", affected["blocked"][0]["reason"])
        self.assertTrue(self.gate(state, task="T002")["allowed"])
        self.assertTrue(self.gate(state, task="T003")["allowed"])
        self.assertTrue(self.gate(state, phase="plan", task="T001")["allowed"])
        self.assertTrue(self.gate(state)["allowed"])
        self.assertFalse(self.gate(state, requirements=["FR-001"])["allowed"])
        self.assertEqual(self.gate(state)["open_count"], 2)
        answered = self.answer(state, [explicit("C001", answer="CSV only.")])
        self.assertTrue(self.gate(answered, task="T001")["allowed"])

    def test_replan_can_clear_old_gate_context_without_dropping_question(self):
        initial = self.collect(FULL_SPEC + fence([decision("Which format?", identity="format-choice", task_ids=["T001"],
                                                          blocking_phases=["develop"], blocking_reason="The old contract needs this decision.")]))
        self.assertFalse(self.gate(initial, task="T001")["allowed"])
        revised = self.collect(FULL_SPEC + fence([decision("Which format?", identity="format-choice", task_ids=[],
                                                          blocking_phases=[], blocking_reason="")]), previous=initial)
        self.assertEqual(revised["markers"][0]["id"], initial["markers"][0]["id"])
        self.assertEqual(revised["markers"][0]["status"], "open")
        self.assertTrue(self.gate(revised, task="T001")["allowed"])

    def test_empty_reason_does_not_create_a_gate_block(self):
        state = self.collect(FULL_SPEC + fence([decision("Which scope?", task_ids=["T001"], blocking_phases=["develop"])]))
        self.assertTrue(self.gate(state, task="T001")["allowed"])

    def test_score_six_sections_scenario_two_prose_one(self):
        score = self.collect()["score"]
        self.assertEqual({key: score[key] for key in ("filled", "decidable", "possible", "percentage", "open_count")},
                         {"filled": 9, "decidable": 9, "possible": 9, "percentage": 100, "open_count": 0})
        weights = {item["criterion"]: item["weight"] for item in score["criteria"]}
        self.assertEqual(weights["acceptance-scenario-1"], 2)
        self.assertEqual(weights["acceptance-postcondition-1"], 1)
        missing = self.collect("## Purpose\nPurpose only.\n")["score"]
        self.assertEqual((missing["filled"], missing["decidable"], missing["possible"]), (1, 1, 6))

    def test_open_affected_sections_and_scenarios_earn_zero(self):
        spec = FULL_SPEC.replace("FR-001: Export a report.", "FR-001: Export a report. [NEEDS CLARIFICATION: Which format?]")
        result = self.collect(spec)
        behavior = next(i for i in result["score"]["criteria"] if i["criterion"] == "Behaviors")
        scenario = next(i for i in result["score"]["criteria"] if i["criterion"] == "acceptance-scenario-1")
        self.assertTrue(behavior["filled"])
        self.assertFalse(behavior["decidable"])
        # Inline placement affects Behaviors. Explicit requirement metadata also affects its scenario.
        structured = decision("Which format?", requirements=["FR-001"], sections=["Behaviors"])
        scored = self.collect(FULL_SPEC + fence([structured]))["score"]
        self.assertFalse(next(i for i in scored["criteria"] if i["criterion"] == "acceptance-scenario-1")["decidable"])
        self.assertLess(scored["decidable"], scored["filled"])
        self.assertLess(scored["percentage"], 100)

    def test_generated_appendix_does_not_fill_missing_acceptance(self):
        spec = FULL_SPEC.split("## Acceptance Definition")[0] + "## Acceptance Definition\n"
        initial = self.collect(spec, "[NEEDS CLARIFICATION: Which threshold?]")
        rerun = self.collect(initial["spec_text"], previous=initial)
        acceptance = next(i for i in rerun["score"]["criteria"] if i["criterion"] == "AcceptanceDefinition")
        self.assertFalse(acceptance["filled"])

    def test_invalid_files_bounds_and_duplicate_state_fail_closed(self):
        target = self.file(FULL_SPEC)
        link = self.root / "link.md"
        link.symlink_to(target)
        self.assertIn("error", self.call("collect", "--spec", link, ok=False))
        target.write_bytes(b"x" * 1048577)
        self.assertIn("error", self.call("collect", "--spec", target, ok=False))
        target.write_bytes(b"\xff")
        self.assertIn("error", self.call("collect", "--spec", target, ok=False))
        target.write_text(FULL_SPEC + fence([decision("Which format?")]))
        initial = self.call("collect", "--spec", target)
        initial["markers"].append(initial["markers"][0])
        self.assertIn("error", self.call("gate", "--markers", self.json_file(initial), "--phase", "develop", ok=False))
        initial["markers"] = [{"question": "Missing ID?"}]
        self.assertIn("error", self.call("answer", "--markers", self.json_file(initial), "--answers", self.json_file([]), ok=False))

    def test_quoted_marker_examples_are_preserved_and_do_not_ask_questions(self):
        quote = "\n> [NEEDS CLARIFICATION: Quoted source?]\n```text\n[NEEDS CLARIFICATION: Code example?]\n```\n"
        initial = self.collect(FULL_SPEC + quote)
        self.assertEqual(initial["markers"], [])
        self.assertTrue(initial["spec_text"].endswith(quote))
        nested = "\n````markdown\n" + fence([decision("Quoted structured example?")]) + "````\n"
        self.assertEqual(self.collect(FULL_SPEC + nested)["markers"], [])
        quote += nested
        questions = fence([decision("Choice " + str(i) + "?") for i in range(5)])
        bounded = self.collect(FULL_SPEC + quote + questions)
        self.assertIn(quote, bounded["spec_text"])
        self.assertEqual(len(bounded["markers"]), 5)

    def test_malformed_marker_blocks_warn_and_scoring_bounds_fail_closed(self):
        result = self.collect(FULL_SPEC + "\n```octopus-clarifications\nnot-json\n```\n")
        self.assertIn("spec: malformed clarification block", result["warnings"])
        result = self.collect(FULL_SPEC + "\n```octopus-clarifications\n[]\n")
        self.assertIn("spec: incomplete clarification block", result["warnings"])
        spec = self.file(FULL_SPEC + "\n" + "Postcondition: Expected result.\n" * 513)
        self.assertIn("error", self.call("collect", "--spec", spec, ok=False))

    def test_bash_wrappers_source_safe_collect_answer_gate(self):
        spec = self.file(FULL_SPEC + "[NEEDS CLARIFICATION: Which format?]\n")
        command = 'set -eu; before="$-"; source "$1"; [[ "$-" == "$before" ]]; feature_clarifications_collect "$2"'
        proc = subprocess.run(["/bin/bash", "-c", command, "clarification-wrapper", str(WRAPPER), str(spec)], capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        state = json.loads(proc.stdout)
        markers = self.json_file(state)
        answers = self.json_file([explicit("C001")])
        command = 'set -eu; source "$1"; feature_clarifications_answer "$2" "$3"'
        proc = subprocess.run(["/bin/bash", "-c", command, "clarification-wrapper", str(WRAPPER), str(markers), str(answers)], capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout)["open_count"], 0)
        command = 'set -eu; source "$1"; feature_clarifications_gate "$2" develop T001 FR-001'
        proc = subprocess.run(["/bin/bash", "-c", command, "clarification-wrapper", str(WRAPPER), str(markers)], capture_output=True, text=True, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(json.loads(proc.stdout)["allowed"])


unittest.main(argv=["feature-clarifications"], verbosity=2)
PY
then
    test_pass
else
    test_fail "Python acceptance failed"
fi
test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
