#!/usr/bin/env bash
# Regression coverage for the fail-closed changed-scope local CI gate.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "changed-scope local CI selection"

CI_CHANGED="$PROJECT_ROOT/scripts/ci-changed.sh"
RUN_ALL="$PROJECT_ROOT/tests/run-all-tests.sh"

plan_for() {
    bash "$CI_CHANGED" --list --changed "$1" 2>&1 || true
}

test_case "changed-scope entrypoint and manifest exist"
if [[ -x "$CI_CHANGED" && -f "$PROJECT_ROOT/tests/changed-scope.tsv" ]]; then
    test_pass
else
    test_fail "missing executable scripts/ci-changed.sh or tests/changed-scope.tsv"
fi

test_case "review-only changes select review suites without Council"
review_plan="$(plan_for 'scripts/lib/review.sh')"
if grep -q '^Mode: focused$' <<< "$review_plan" &&
   grep -q 'tests/unit/test-review-aggregation-robustness.sh' <<< "$review_plan" &&
   grep -q 'tests/unit/test-pid-ledger-python.sh' <<< "$review_plan" &&
   ! grep -q 'test-council-command.sh' <<< "$review_plan"; then
    test_pass
else
    test_fail "review selection was not focused and auditable: $review_plan"
fi

test_case "shared orchestrator changes select the full matrix"
orchestrator_plan="$(plan_for 'scripts/orchestrate.sh')"
if grep -q '^Mode: full$' <<< "$orchestrator_plan" &&
   grep -q 'scripts/orchestrate.sh' <<< "$orchestrator_plan"; then
    test_pass
else
    test_fail "orchestrator change did not fail closed: $orchestrator_plan"
fi

test_case "generator changes select the full matrix"
generator_plan="$(plan_for 'scripts/sync-readme.py')"
if grep -q '^Mode: full$' <<< "$generator_plan" &&
   grep -q 'scripts/sync-readme.py' <<< "$generator_plan"; then
    test_pass
else
    test_fail "generator change did not fail closed: $generator_plan"
fi

test_case "selector and manifest changes select the full matrix"
selector_plan="$(plan_for 'scripts/ci-changed.sh')"
manifest_plan="$(plan_for 'tests/changed-scope.tsv')"
if grep -q '^Mode: full$' <<< "$selector_plan" &&
   grep -q '^Mode: full$' <<< "$manifest_plan"; then
    test_pass
else
    test_fail "gate implementation changes did not fail closed"
fi

test_case "unknown paths select the full matrix"
unknown_plan="$(plan_for 'scripts/lib/new-unmapped-surface.sh')"
if grep -q '^Mode: full$' <<< "$unknown_plan" &&
   grep -q 'unmapped' <<< "$unknown_plan"; then
    test_pass
else
    test_fail "unknown change did not fail closed: $unknown_plan"
fi

test_case "missing comparison bases select the full matrix"
missing_base_plan="$(bash "$CI_CHANGED" --list --base 'refs/heads/does-not-exist' 2>&1 || true)"
if grep -q '^Mode: full$' <<< "$missing_base_plan" &&
   grep -q 'no valid comparison base' <<< "$missing_base_plan"; then
    test_pass
else
    test_fail "missing comparison base did not fail closed: $missing_base_plan"
fi

test_case "unit-only fallback keeps the complete deep unit matrix without integration work"
unit_only_plan="$(bash "$CI_CHANGED" --list --unit-only --skip-smoke --changed 'scripts/orchestrate.sh' 2>&1 || true)"
if grep -q '^Mode: full$' <<< "$unit_only_plan" &&
   grep -q '^Command: make test-unit-deep$' <<< "$unit_only_plan" &&
   ! grep -q '^Command: make test-unit$' <<< "$unit_only_plan" &&
   ! grep -q '^Command: make ci-local$' <<< "$unit_only_plan"; then
    test_pass
else
    test_fail "unit-only fallback did not preserve make test-unit-deep: $unit_only_plan"
fi

test_case "full fallback delegates once while unit-only keeps its own prerequisites"
if python3 - "$CI_CHANGED" "$TEST_TMP_DIR" <<'FULL_FALLBACK'
from pathlib import Path
import os
import shutil
import subprocess
import sys

fixture = Path(sys.argv[2]) / "full-fallback"
(fixture / "scripts").mkdir(parents=True)
(fixture / "tests").mkdir()
(fixture / "bin").mkdir()
selector = fixture / "scripts/ci-changed.sh"
shutil.copyfile(sys.argv[1], selector)
(fixture / "tests/changed-scope.tsv").write_text("shared.sh\t@full\n")
make = fixture / "bin/make"
make.write_text('''#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$MAKE_CALLS"
if [[ "$*" == "${FAIL_TARGET:-}" ]]; then exit 37; fi
''')
make.chmod(0o755)
calls = fixture / "calls"
base_env = dict(os.environ, PATH=str(make.parent) + os.pathsep + os.environ["PATH"], MAKE_CALLS=str(calls))

for flags, expected in [([], ["ci-local"]),
                        (["--skip-smoke"], ["ci-local"]),
                        (["--skip-sync-check"], ["ci-local"]),
                        (["--unit-only"], ["sync-check", "test-smoke", "test-unit-deep"]),
                        (["--unit-only", "--skip-smoke"], ["sync-check", "test-unit-deep"]),
                        (["--unit-only", "--skip-sync-check"], ["test-smoke", "test-unit-deep"]),
                        (["--unit-only", "--skip-smoke", "--skip-sync-check"], ["test-unit-deep"])]:
    calls.unlink(missing_ok=True)
    result = subprocess.run(["bash", str(selector), "--changed", "shared.sh", *flags],
                            env=base_env, capture_output=True, text=True)
    actual = calls.read_text().splitlines()
    assert result.returncode == 0 and actual == expected, (flags, result.returncode, actual, result.stderr)

for flags, target, expected in [([], "ci-local", ["ci-local"]),
                                (["--unit-only"], "sync-check", ["sync-check"]),
                                (["--unit-only"], "test-smoke", ["sync-check", "test-smoke"]),
                                (["--unit-only", "--skip-sync-check"], "test-smoke", ["test-smoke"])]:
    calls.unlink(missing_ok=True)
    result = subprocess.run(["bash", str(selector), "--changed", "shared.sh", *flags],
                            env=dict(base_env, FAIL_TARGET=target), capture_output=True, text=True)
    assert result.returncode == 37 and calls.read_text().splitlines() == expected, (flags, target, result.returncode)
FULL_FALLBACK
then test_pass; else test_fail "full fallback repeated prerequisites or lost failure propagation"; fi

test_case "--skip-sync-check omits sync-check in focused execution and --list output"
if python3 - "$CI_CHANGED" "$TEST_TMP_DIR" <<'SKIP_SYNC'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

fixture = Path(sys.argv[2]) / "skip-sync-focused"
(fixture / "scripts").mkdir(parents=True)
(fixture / "tests/unit").mkdir(parents=True)
(fixture / "bin").mkdir()
selector = fixture / "scripts/ci-changed.sh"
shutil.copyfile(sys.argv[1], selector)
(fixture / "tests/changed-scope.tsv").write_text("docs/a.md\ttests/unit/test-sample.sh\n", encoding="utf-8")
(fixture / "tests/unit/test-suite-reachability.sh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
(fixture / "tests/unit/test-sample.sh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
runner = fixture / "tests/run-all-tests.sh"
runner.write_text('#!/usr/bin/env bash\nprintf "RUN %s\\n" "$*" >> "$CALLS_LOG"\n', encoding="utf-8")
runner.chmod(0o755)
make = fixture / "bin/make"
make.write_text('#!/usr/bin/env bash\nprintf "MAKE %s\\n" "$*" >> "$CALLS_LOG"\n', encoding="utf-8")
make.chmod(0o755)

git_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
git_env["GIT_CONFIG_NOSYSTEM"] = "1"
git_env["GIT_CONFIG_GLOBAL"] = os.devnull
subprocess.run(["git", "-C", str(fixture), "init", "-q"], env=git_env, check=True)
subprocess.run(["git", "-C", str(fixture), "add", "scripts/ci-changed.sh"], env=git_env, check=True)
subprocess.run(
    ["git", "-C", str(fixture), "-c", "commit.gpgsign=false",
     "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
     "commit", "-qm", "init"],
    env=git_env, check=True,
)
head_sha = subprocess.check_output(["git", "-C", str(fixture), "rev-parse", "--verify", "HEAD"], env=git_env, text=True).strip()
plan_path = fixture / "plan.json"
plan_path.write_text(json.dumps({
    "schema_version": 1,
    "commit_sha": head_sha,
    "mode": "focused",
    "unit_only": True,
    "suites": ["tests/unit/test-sample.sh", "tests/unit/test-suite-reachability.sh"],
}) + "\n", encoding="utf-8")

calls = fixture / "calls.log"
base_env = dict(os.environ, PATH=str(make.parent) + os.pathsep + os.environ["PATH"], CALLS_LOG=str(calls))
expected_run = "RUN --suite=tests/unit/test-sample.sh --suite=tests/unit/test-suite-reachability.sh"

cases = [
    ([], "Always: make sync-check, make test-smoke", ["MAKE sync-check", "MAKE test-smoke", expected_run]),
    (["--skip-smoke"], "Always: make sync-check", ["MAKE sync-check", expected_run]),
    (["--skip-sync-check"], "Always: make test-smoke", ["MAKE test-smoke", expected_run]),
    (["--skip-smoke", "--skip-sync-check"], "Always: (none)", [expected_run]),
]
for flags, always_line, expected_calls in cases:
    list_res = subprocess.run(
        ["bash", str(selector), "--list", "--changed", "docs/a.md", *flags],
        env=base_env, capture_output=True, text=True,
    )
    assert list_res.returncode == 0 and always_line in list_res.stdout.splitlines(), (flags, list_res.stdout, list_res.stderr)

    for mode_args in (["--changed", "docs/a.md"], ["--unit-only", "--execute-plan", str(plan_path)]):
        calls.unlink(missing_ok=True)
        run_res = subprocess.run(
            ["bash", str(selector), *mode_args, *flags],
            env=base_env, capture_output=True, text=True,
        )
        actual = calls.read_text(encoding="utf-8").splitlines()
        assert run_res.returncode == 0 and actual == expected_calls, (flags, mode_args, run_res.returncode, actual, run_res.stderr)
SKIP_SYNC
then test_pass; else test_fail "--skip-sync-check did not skip sync-check cleanly in focused mode"; fi

test_case "focused unit-only selection excludes integration suites"
unit_only_focused_plan="$(bash "$CI_CHANGED" --list --unit-only --skip-smoke --changed 'skills/skill-debug/SKILL.md' 2>&1 || true)"
unit_only_selected="$(sed -n '/^Selected suites:/,$p' <<< "$unit_only_focused_plan")"
if grep -q '^Mode: focused$' <<< "$unit_only_focused_plan" &&
   grep -q 'tests/unit/test-public-reference-integrity.sh' <<< "$unit_only_selected" &&
   ! grep -q 'tests/integration/' <<< "$unit_only_selected"; then
    test_pass
else
    test_fail "focused unit-only selection leaked integration suites: $unit_only_focused_plan"
fi

test_case "automatic base selection never narrows to the previous commit"
if ! grep -q 'BASE_REF="HEAD~1"' "$CI_CHANGED"; then
    test_pass
else
    test_fail "automatic HEAD~1 fallback can omit earlier branch commits"
fi

test_case "known harness-local artifacts do not force the full matrix"
harness_plan="$(plan_for '.beads.gate.lock')"
if grep -q '^Mode: focused$' <<< "$harness_plan" &&
   grep -q 'tests/unit/test-suite-reachability.sh' <<< "$harness_plan" &&
   ! grep -q 'unmapped changed path' <<< "$harness_plan"; then
    test_pass
else
    test_fail "known harness-local artifact changed the source-test scope: $harness_plan"
fi

test_case "committed-only mode ignores CI chmod noise"
helper_path="$PROJECT_ROOT/tests/helpers/grep-octopus.sh"
helper_was_executable=false
[[ -x "$helper_path" ]] && helper_was_executable=true
tracked_mode="$(git -C "$PROJECT_ROOT" ls-files --stage -- tests/helpers/grep-octopus.sh | awk '{print $1}')"
case "$tracked_mode" in
    100644) chmod +x "$helper_path" ;;
    100755) chmod -x "$helper_path" ;;
    *) test_fail "unexpected tracked mode for $helper_path: ${tracked_mode:-missing}" ;;
esac
committed_only_plan="$(bash "$CI_CHANGED" --list --committed-only --base HEAD 2>&1 || true)"
if [[ "$helper_was_executable" == "true" ]]; then
    chmod +x "$helper_path"
else
    chmod -x "$helper_path"
fi
if ! grep -q 'tests/helpers/grep-octopus.sh' <<< "$committed_only_plan" &&
   grep -q '^Mode: focused$' <<< "$committed_only_plan"; then
    test_pass
else
    test_fail "committed-only selection included worktree-only mode noise: $committed_only_plan"
fi

test_case "changed test suites select themselves"
self_plan="$(plan_for 'tests/unit/test-ci-changed.sh')"
if grep -q '^Mode: focused$' <<< "$self_plan" &&
   grep -q 'tests/unit/test-ci-changed.sh' <<< "$self_plan"; then
    test_pass
else
    test_fail "changed unit suite was not selected: $self_plan"
fi

test_case "model-resolution changes select provider suites without Council"
model_plan="$(plan_for 'scripts/lib/model-resolver.sh')"
if grep -q '^Mode: focused$' <<< "$model_plan" &&
   grep -q 'tests/unit/test-resolve-model.sh' <<< "$model_plan" &&
   grep -q 'tests/unit/test-agy-provider.sh' <<< "$model_plan" &&
   ! grep -q 'test-council-command.sh' <<< "$model_plan"; then
    test_pass
else
    test_fail "model-resolution selection was not proportional: $model_plan"
fi

test_case "PID ledger changes select process-control and cancellation contracts"
pid_plan="$(plan_for 'scripts/lib/pid-ledger.sh')"
if grep -q '^Mode: focused$' <<< "$pid_plan" &&
   grep -q 'test-pid-ledger-python.sh' <<< "$pid_plan" &&
   grep -q 'test-process-control.sh' <<< "$pid_plan" &&
   grep -q 'test-orchestrator-review-regressions.sh' <<< "$pid_plan" &&
   grep -q 'test-tangle-cancellation-cleanup.sh' <<< "$pid_plan"; then
    test_pass
else
    test_fail "PID ledger selection was incomplete or broader than necessary: $pid_plan"
fi

test_case "v10 owned surfaces select their focused contract suites"
run_contract_plan="$(plan_for 'scripts/lib/run-contract.sh')"
run_contract_selected="$(sed -n '/^Selected suites:/,$p' <<< "$run_contract_plan")"
doctor_plan="$(plan_for 'scripts/lib/doctor.sh')"
registry_plan="$(plan_for 'scripts/lib/provider-registry.sh')"
observability_plan="$(plan_for 'scripts/lib/error-tracking.sh')"
routing_plan="$(plan_for 'data/routing/v10-eval-cases.json')"
if grep -q '^Mode: focused$' <<< "$run_contract_plan" &&
   grep -Fq 'tests/unit/test-run-contract-v10.sh' <<< "$run_contract_selected" &&
   grep -Fq 'tests/unit/test-runtime-lifecycle-regressions.sh' <<< "$run_contract_selected" &&
   grep -q '^Mode: focused$' <<< "$doctor_plan" &&
   grep -q 'test-doctor-v10.sh' <<< "$doctor_plan" &&
   grep -q '^Mode: focused$' <<< "$registry_plan" &&
   grep -q 'test-provider-registry.sh' <<< "$registry_plan" &&
   grep -q '^Mode: focused$' <<< "$observability_plan" &&
   grep -q 'test-run-observability-v10.sh' <<< "$observability_plan" &&
   grep -q '^Mode: focused$' <<< "$routing_plan" &&
   grep -q 'test-routing-evals-v10.sh' <<< "$routing_plan"; then
    test_pass
else
    test_fail "v10 focused mappings were incomplete or unsafe"
fi

test_case "shared v10 lifecycle libraries retain the full matrix"
sync_plan="$(plan_for 'scripts/lib/agent-sync.sh')"
heartbeat_plan="$(plan_for 'scripts/lib/heartbeat.sh')"
if grep -q '^Mode: full$' <<< "$sync_plan" &&
   grep -q '^Mode: full$' <<< "$heartbeat_plan"; then
    test_pass
else
    test_fail "shared lifecycle mappings narrowed below the full matrix"
fi

test_case "selection output is deterministic"
first_plan="$(bash "$CI_CHANGED" --list --changed 'scripts/lib/review.sh' --changed 'scripts/lib/model-resolver.sh' 2>&1 || true)"
second_plan="$(bash "$CI_CHANGED" --list --changed 'scripts/lib/model-resolver.sh' --changed 'scripts/lib/review.sh' 2>&1 || true)"
if [[ "$first_plan" == "$second_plan" ]]; then
    test_pass
else
    test_fail "identical changed files produced different plans"
fi

test_case "one unsafe file makes a mixed change set full"
mixed_plan="$(bash "$CI_CHANGED" --list --changed 'scripts/lib/review.sh' --changed 'scripts/orchestrate.sh' 2>&1 || true)"
if grep -q '^Mode: full$' <<< "$mixed_plan"; then
    test_pass
else
    test_fail "mixed safe and unsafe changes did not fail closed: $mixed_plan"
fi

test_case "test runner accepts one explicit suite without defaulting to all"
runner_list="$(bash "$RUN_ALL" --list --suite=unit/test-ci-changed.sh 2>&1 || true)"
if grep -q 'Discovered:.*1 test suites' <<< "$runner_list" &&
   grep -q 'unit/test-ci-changed.sh' <<< "$runner_list" &&
   ! grep -q 'unit/test-council-command.sh' <<< "$runner_list"; then
    test_pass
else
    test_fail "explicit suite selection expanded to the default matrix: $runner_list"
fi

test_case "test runner help exits without discovering or running suites"
runner_help_rc=0
runner_help="$(bash "$RUN_ALL" --help --list 2>&1)" || runner_help_rc=$?
if [[ "$runner_help_rc" -eq 0 ]] &&
   grep -q '^Usage:' <<< "$runner_help" &&
   ! grep -q 'Discovered:' <<< "$runner_help" &&
   ! grep -q '^Running:' <<< "$runner_help"; then
    test_pass
else
    test_fail "--help exited $runner_help_rc or did not stop before suite discovery: $runner_help"
fi

test_case "test harness disables production Tangle worktree isolation by default"
preserved_tangle_setting="$(OCTOPUS_TANGLE_RUN_WORKTREE=true bash -c 'source "$1"; printf "%s" "$OCTOPUS_TANGLE_RUN_WORKTREE"' _ "$PROJECT_ROOT/tests/helpers/test-framework.sh")"
if [[ "${OCTOPUS_TANGLE_RUN_WORKTREE:-}" == "false" ]] &&
   [[ "$preserved_tangle_setting" == "true" ]] &&
   grep -q '^unset OCTOPUS_TANGLE_RUN_WORKTREE' "$PROJECT_ROOT/tests/unit/test-tangle-run-worktree.sh"; then
    test_pass
else
    test_fail "ordinary unit suites can still create production-style Tangle worktrees"
fi

test_case "test runner reports its slowest suites"
timing_output="$(bash "$RUN_ALL" --suite=unit/test-suite-reachability.sh 2>&1 || true)"
if grep -q '^Slowest suites:' <<< "$timing_output" &&
   grep -Eq '^[[:space:]]+[0-9]+s[[:space:]]+unit/test-suite-reachability\.sh$' <<< "$timing_output"; then
    test_pass
else
    test_fail "runner did not emit actionable per-suite timing: $timing_output"
fi

test_case "test runner rejects non-suite explicit paths"
invalid_runner_output="$TEST_TMP_DIR/invalid-runner.out"
if bash "$RUN_ALL" --list --suite=changed-scope.tsv > "$invalid_runner_output" 2>&1; then
    invalid_runner_rc=0
else
    invalid_runner_rc=$?
fi
if [[ "$invalid_runner_rc" -eq 2 ]] &&
   grep -q 'Explicit suite must be' "$invalid_runner_output" &&
   ! grep -q 'test-council-command.sh' "$invalid_runner_output"; then
    test_pass
else
    test_fail "invalid explicit path did not fail safely: rc=$invalid_runner_rc"
fi

test_case "Makefile and agent instructions expose proportional gates"
if grep -q '^ci-changed:' "$PROJECT_ROOT/Makefile" &&
   grep -q 'make ci-changed' "$PROJECT_ROOT/AGENTS.md" &&
   grep -q 'make ci-changed' "$PROJECT_ROOT/CLAUDE.md" &&
   grep -q 'tests/changed-scope.tsv' "$PROJECT_ROOT/docs/DEVELOPER.md"; then
    test_pass
else
    test_fail "changed-scope command or iterative versus final guidance is missing"
fi

# Workflow scheduling/failure semantics live in the behavioral tier test.
test_case "GitHub CI exposes the focused and full unit tiers with a single SHA-bound plan"
if grep -Fq 'unit-focused:' "$PROJECT_ROOT/.github/workflows/test.yml" &&
   grep -Fq 'unit-full:' "$PROJECT_ROOT/.github/workflows/test.yml" &&
   grep -Fq 'changed_plan: ${{ steps.classify.outputs.changed_plan }}' "$PROJECT_ROOT/.github/workflows/test.yml" &&
   grep -Fq './scripts/ci-changed.sh --execute-plan "$RUNNER_TEMP/changed-scope-plan.json" --unit-only --skip-smoke --skip-sync-check' "$PROJECT_ROOT/.github/workflows/test.yml"; then
    test_pass
else
    test_fail "GitHub CI no longer passes one SHA-bound plan from classify-changes to unit-focused"
fi

test_case "SHA-bound changed-scope plans round-trip cleanly and reject mismatches or tampering"
if python3 - "$CI_CHANGED" "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PLAN_TEST'
import json
import os
from pathlib import Path
import subprocess
import sys

selector, root, tmp = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
head_sha = subprocess.check_output(["git", "-C", str(root), "rev-parse", "--verify", "HEAD"], text=True).strip()
plan_file = tmp / "focused-plan.json"

# Write plan for review-only change (using relative path from a different cwd).
rel_dir = tmp / "caller-cwd"
rel_dir.mkdir(exist_ok=True)
write_res = subprocess.run(
    ["bash", str(selector), "--list", "--unit-only", "--skip-smoke",
     "--write-plan", "focused-plan.json", "--changed", "scripts/lib/review.sh"],
    cwd=rel_dir, capture_output=True, text=True,
)
assert write_res.returncode == 0, write_res.stderr
written = rel_dir / "focused-plan.json"
assert written.is_file(), "relative --write-plan did not write relative to caller cwd"
payload = json.loads(written.read_text(encoding="utf-8"))
assert payload["schema_version"] == 1
assert payload["commit_sha"] == head_sha
assert payload["mode"] == "focused"
assert payload["unit_only"] is True
assert "tests/unit/test-review-aggregation-robustness.sh" in payload["suites"]
assert "tests/unit/test-suite-reachability.sh" in payload["suites"]

# Execute plan (--list) with matching HEAD SHA succeeds without running git diff.
exec_res = subprocess.run(
    ["bash", str(selector), "--list", "--unit-only", "--skip-smoke",
     "--execute-plan", "focused-plan.json"],
    cwd=rel_dir, capture_output=True, text=True,
)
assert exec_res.returncode == 0, exec_res.stderr
assert "Mode: focused" in exec_res.stdout
assert f"Commit: {head_sha}" in exec_res.stdout
assert "  - tests/unit/test-review-aggregation-robustness.sh" in exec_res.stdout

# Mismatched SHA, wrong unit_only, missing reachability, traversal, non-existent, and symlink plans fail closed (rc=2).
bad_cases = [
    dict(payload, commit_sha="0" * 40),
    dict(payload, unit_only=False),
    dict(payload, suites=["tests/unit/test-review-aggregation-robustness.sh"]),
    dict(payload, suites=["tests/unit/test-suite-reachability.sh", "tests/unit/../smoke/test-safety-hooks.sh"]),
    dict(payload, suites=["tests/unit/test-suite-reachability.sh", "tests/unit/test-does-not-exist.sh"]),
    dict(payload, suites=["tests/unit/test-suite-reachability.sh", "tests/integration/test-readme-compliance.sh"]),
    dict(payload, suites=["tests/unit/test-suite-reachability.sh", "tests/unit//test-suite-reachability.sh"]),
    dict(payload, suites=["tests/unit/test-suite-reachability.sh", "tests/unit/./test-review-aggregation-robustness.sh"]),
    dict(payload, suites=[]),
    dict(payload, schema_version=99),
]
for idx, bad in enumerate(bad_cases):
    bad_path = tmp / f"bad-plan-{idx}.json"
    bad_path.write_text(json.dumps(bad) + "\n", encoding="utf-8")
    res = subprocess.run(
        ["bash", str(selector), "--list", "--unit-only", "--skip-smoke", "--execute-plan", str(bad_path)],
        capture_output=True, text=True,
    )
    assert res.returncode == 2, (idx, bad, res.returncode, res.stdout, res.stderr)

# Symlinked directory component inside tests/unit pointing to ../integration must be rejected.
alias_dir = tmp / "alias-repo"
(alias_dir / "scripts").mkdir(parents=True)
(alias_dir / "tests/unit").mkdir(parents=True)
(alias_dir / "tests/integration").mkdir(parents=True)
import shutil
shutil.copyfile(selector, alias_dir / "scripts/ci-changed.sh")
(alias_dir / "tests/unit/test-suite-reachability.sh").write_text("#!/usr/bin/env bash\nexit 0\n")
(alias_dir / "tests/integration/test-escape.sh").write_text("#!/usr/bin/env bash\nexit 0\n")
(alias_dir / "tests/unit/alias").symlink_to("../integration")
git_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
git_env["GIT_CONFIG_NOSYSTEM"] = "1"
git_env["GIT_CONFIG_GLOBAL"] = os.devnull
subprocess.run(["git", "-C", str(alias_dir), "init", "-q"], env=git_env, check=True)
subprocess.run(["git", "-C", str(alias_dir), "add", "scripts/ci-changed.sh"], env=git_env, check=True)
subprocess.run(
    ["git", "-C", str(alias_dir), "-c", "commit.gpgsign=false",
     "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
     "commit", "-qm", "init"], env=git_env, check=True,
)
alias_sha = subprocess.check_output(["git", "-C", str(alias_dir), "rev-parse", "--verify", "HEAD"], env=git_env, text=True).strip()
alias_plan = tmp / "alias-plan.json"
alias_plan.write_text(json.dumps({
    "schema_version": 1,
    "commit_sha": alias_sha,
    "mode": "focused",
    "unit_only": True,
    "suites": ["tests/unit/test-suite-reachability.sh", "tests/unit/alias/test-escape.sh"],
}) + "\n", encoding="utf-8")
alias_res = subprocess.run(
    ["bash", str(alias_dir / "scripts/ci-changed.sh"), "--list", "--execute-plan", str(alias_plan)],
    capture_output=True, text=True,
)
assert alias_res.returncode == 2, (alias_res.returncode, alias_res.stdout, alias_res.stderr)

sym_plan = tmp / "sym-plan.json"
sym_plan.symlink_to(written)
sym_res = subprocess.run(
    ["bash", str(selector), "--list", "--unit-only", "--skip-smoke", "--execute-plan", str(sym_plan)],
    capture_output=True, text=True,
)
assert sym_res.returncode == 2, (sym_res.returncode, sym_res.stderr)

# Conflicting flags fail closed (rc=2).
conflict_res = subprocess.run(
    ["bash", str(selector), "--list", "--execute-plan", str(written), "--changed", "README.md"],
    capture_output=True, text=True,
)
assert conflict_res.returncode == 2, conflict_res.returncode

# Full unit-only plan restores unit_only scope even when --unit-only is omitted on CLI.
full_plan = tmp / "full-plan.json"
full_plan.write_text(json.dumps({
    "schema_version": 1, "commit_sha": head_sha, "mode": "full", "unit_only": True, "suites": []
}) + "\n", encoding="utf-8")
for extra_flags in (["--unit-only", "--skip-smoke"], ["--skip-smoke"]):
    full_res = subprocess.run(
        ["bash", str(selector), "--list", *extra_flags, "--execute-plan", str(full_plan)],
        capture_output=True, text=True,
    )
    assert full_res.returncode == 0 and "Mode: full" in full_res.stdout and "Command: make test-unit-deep" in full_res.stdout, (extra_flags, full_res.stdout)

# Glob expansion happens once via compgen -G so filenames with glob characters (e.g. [ab]) are not re-expanded.
bracket_dir = tmp / "bracket-repo"
(bracket_dir / "scripts").mkdir(parents=True)
(bracket_dir / "tests/unit").mkdir(parents=True)
shutil.copyfile(selector, bracket_dir / "scripts/ci-changed.sh")
(bracket_dir / "tests/unit/test-suite-reachability.sh").write_text("#!/usr/bin/env bash\nexit 0\n")
(bracket_dir / "tests/unit/test-bracket[ab].sh").write_text("#!/usr/bin/env bash\nexit 0\n")
(bracket_dir / "tests/changed-scope.tsv").write_text("docs/a.md\ttests/unit/test-bracket*.sh\n")
bracket_res = subprocess.run(
    ["bash", str(bracket_dir / "scripts/ci-changed.sh"), "--list", "--unit-only", "--changed", "docs/a.md"],
    capture_output=True, text=True,
)
assert bracket_res.returncode == 0 and "Mode: focused" in bracket_res.stdout and "  - tests/unit/test-bracket[ab].sh" in bracket_res.stdout, (
    bracket_res.returncode, bracket_res.stdout, bracket_res.stderr
)
PLAN_TEST
then test_pass; else test_fail "SHA-bound changed-scope plan validation failed"; fi

test_case "hosted classifier emits a SHA-bound plan for focused PRs and sends unmapped paths to full"
classifier_script="$TEST_TMP_DIR/hosted-classifier.sh"
classifier_bin="$TEST_TMP_DIR/classifier-bin"
mkdir -p "$classifier_bin"
python3 - "$PROJECT_ROOT/.github/workflows/test.yml" "$classifier_script" <<'PY'
from pathlib import Path
import sys

workflow = Path(sys.argv[1]).read_text()
step = workflow.split('      - name: Classify changed files\n', 1)[1]
lines = step.split('        run: |\n', 1)[1].splitlines()
block = []
for line in lines:
    if line and not line.startswith('          '):
        break
    block.append(line[10:])
script = '\n'.join(block)
for key, value in {
    'github.event_name': 'pull_request',
    'github.event.pull_request.base.sha': 'base',
    'github.event.pull_request.head.sha': 'head',
    'github.event.before': '',
    'github.sha': 'head',
}.items():
    script = script.replace('${{ ' + key + ' }}', value)
assert '${{' not in script
Path(sys.argv[2]).write_text(script + '\n')
PY
head_sha="$(git -C "$PROJECT_ROOT" rev-parse --verify HEAD)"
cat > "$classifier_bin/git" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == rev-parse && "$2" == --verify && "$3" == --quiet && "$4" == HEAD^2 ]]; then
    [[ "${TEST_IS_MERGE_HEAD:-false}" == "true" ]] && exit 0
    exit 1
fi
if [[ "$1" == diff && "$2" == --name-only ]]; then
    if [[ "${TEST_IS_MERGE_HEAD:-false}" == "true" ]]; then
        [[ "$3" == "HEAD^1" && "$4" == "HEAD" ]] || exit 1
    else
        [[ "$3" == "base" && "$4" == "HEAD" ]] || exit 1
    fi
    printf '%s\n' "$TEST_CHANGED_FILES"
    exit 0
fi
if [[ "$1" == rev-parse && "$2" == --verify && "$3" == HEAD ]]; then
    printf '%s\n' "$TEST_HEAD_SHA"
    exit 0
fi
exit 1
SH
chmod +x "$classifier_bin/git"
classification_failed=false
for merge_mode in false true; do
    for changed in '' 'mcp-server/package.json' 'scripts/helpers/octo-model-config.sh' \
        'scripts/lib/council.sh' 'scripts/lib/review.sh' 'README.md' $'README.md\nmcp-server/package.json'; do
        output="$TEST_TMP_DIR/classification.out"
        : > "$output"
        case "$changed" in
            ''|*mcp-server/*|scripts/helpers/*|scripts/lib/council.sh) expected=true ;;
            *) expected=false ;;
        esac
        if ! (cd "$PROJECT_ROOT" && PATH="$classifier_bin:$PATH" TEST_IS_MERGE_HEAD="$merge_mode" \
            TEST_CHANGED_FILES="$changed" TEST_HEAD_SHA="$head_sha" RUNNER_TEMP="$TEST_TMP_DIR" \
            GITHUB_OUTPUT="$output" bash -eo pipefail "$classifier_script") ||
           ! grep -qx "full_unit=$expected" "$output"; then
            test_fail "hosted classifier selected the wrong unit lane (merge=$merge_mode) for $changed"
            classification_failed=true
            break 2
        fi
        plan_line="$(sed -n 's/^changed_plan=//p' "$output")"
        if [[ "$expected" == "false" ]]; then
            plan_tmp="$TEST_TMP_DIR/classified-plan.json"
            printf '%s\n' "$plan_line" > "$plan_tmp"
            if [[ -z "$plan_line" ]] ||
               ! bash "$CI_CHANGED" --list --unit-only --skip-smoke --execute-plan "$plan_tmp" >/dev/null 2>&1; then
                test_fail "hosted classifier emitted an unusable changed_plan (merge=$merge_mode) for $changed: $plan_line"
                classification_failed=true
                break 2
            fi
        elif [[ -n "$plan_line" ]]; then
            test_fail "hosted classifier emitted a non-empty changed_plan (merge=$merge_mode) for full-lane input $changed"
            classification_failed=true
            break 2
        fi
    done
done
[[ "$classification_failed" == true ]] || test_pass

test_summary
