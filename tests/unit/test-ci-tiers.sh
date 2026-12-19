#!/usr/bin/env bash
# Exercise the actual required-gate scripts and complete shard inventory.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$PROJECT_ROOT/tests/helpers/test-framework.sh"
test_suite "CI tiers"

test_case "required gates reject failures and skipped coverage"
if python3 - "$PROJECT_ROOT" <<'PY'
from pathlib import Path
import os
import re
import subprocess
import sys

root = Path(sys.argv[1])
workflow = (root / '.github/workflows/test.yml').read_text()
jobs = dict(re.findall(r'^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S))

def script(job):
    """Read the aggregate's shell gate from the workflow itself."""
    marker = '        run: |\n'
    assert marker in jobs[job], (job, 'missing multiline run block')
    return jobs[job].split(marker, 1)[1]

def check(job, updates, expected):
    """Execute a gate with the same status values GitHub supplies."""
    values = {
        'github.event_name': 'pull_request',
        'needs.classify-changes.result': 'success',
        'needs.classify-changes.outputs.full_unit': 'false',
        'needs.smoke.result': 'success',
        'needs.portability-lint.result': 'success',
        'needs.unit-focused.result': 'success',
        'needs.unit-full.result': 'skipped',
        'needs.symlinked-path.result': 'success',
        'needs.windows-runtime.result': 'success',
        'needs.integration-heavy.result': 'success',
        'needs.smoke-required.result': 'success',
        'needs.unit-required.result': 'success',
        'needs.integration.result': 'success',
    }
    values.update(updates)
    body = script(job)
    for key, value in values.items():
        body = body.replace('${{ ' + key + ' }}', value)
    assert '${{' not in body, (job, body)
    rc = subprocess.run(['bash', '-eo', 'pipefail', '-c', body],
                        env=dict(os.environ, GITHUB_STEP_SUMMARY=os.devnull)).returncode
    assert (rc == 0) == expected, (job, updates, rc)

for job in ('smoke-required', 'unit-required', 'integration'):
    assert '    if: always()' in jobs[job], job
    check(job, {}, True)
    for status in ('failure', 'cancelled', 'skipped'):
        check(job, {'needs.classify-changes.result': status}, False)
for job, dependency in [('smoke-required', 'smoke'), ('smoke-required', 'portability-lint'),
                        ('unit-required', 'unit-focused'), ('unit-required', 'symlinked-path'),
                        ('unit-required', 'windows-runtime'),
                        ('integration', 'integration-heavy')]:
    for status in ('failure', 'cancelled', 'skipped'):
        check(job, {'needs.' + dependency + '.result': status}, False)
check('test-summary', {}, True)
for dependency in ('smoke-required', 'unit-required', 'integration', 'portability-lint'):
    for status in ('failure', 'cancelled', 'skipped'):
        check('test-summary', {'needs.' + dependency + '.result': status}, False)
for event in ('push', 'schedule', 'workflow_dispatch', 'merge_group'):
    check('unit-required', {'github.event_name': event}, False)
    check('unit-required', {'github.event_name': event, 'needs.unit-full.result': 'success'}, True)
check('unit-required', {'needs.classify-changes.outputs.full_unit': 'true'}, False)
check('unit-required', {'needs.classify-changes.outputs.full_unit': ''}, False)
check('unit-required', {'needs.classify-changes.outputs.full_unit': 'true',
                       'needs.unit-full.result': 'success'}, True)

# Required check names are referenced by branch protection rules.
assert re.search(r'^    name: Smoke Tests$', jobs['smoke-required'], re.M)
assert re.search(r'^    name: Unit Tests$', jobs['unit-required'], re.M)
assert re.search(r'^    name: Integration Tests$', jobs['integration'], re.M)

# Integration has no unit artifacts to consume. A unit failure must still
# leave an independently useful integration result.
assert re.search(r'^    needs: smoke$', jobs['integration-heavy'], re.M)
assert not re.search(r'^    if:', jobs['integration-heavy'], re.M)
assert 'make test-integration' in jobs['integration-heavy']
assert 'make test-symlink-sensitive' in jobs['symlinked-path']
assert not re.search(r'make test-unit(?:\s|$)', jobs['symlinked-path'])
assert 'unit-deep' not in jobs
assert 'make test-smoke' in jobs['smoke']
assert not re.search(r'^    if:', jobs['smoke'], re.M)
assert 'make sync-check' in jobs['smoke']
assert 'os: [ubuntu-latest, macos-latest]' in jobs['smoke']
assert 'os: [ubuntu-latest, macos-latest]' in jobs['unit-focused']
assert 'make sync-check' not in jobs['unit-focused']
assert 'make sync-check' not in jobs['unit-full']
assert 'make sync-check' not in jobs['symlinked-path']
assert '--skip-smoke --skip-sync-check' in jobs['unit-focused']
assert '--skip-smoke --skip-sync-check' in jobs['classify-changes']
assert re.search(r'^    needs: \[classify-changes, smoke, portability-lint\]$', jobs['unit-focused'], re.M)
assert 'package-integrity' not in jobs  # packaging is already in smoke
PY
then test_pass; else test_fail "a required gate accepted missing coverage"; fi

test_case "full tier shards cover every suite exactly once per supported OS"
if python3 - "$PROJECT_ROOT" <<'PY'
from pathlib import Path
import re
import shlex
import subprocess
import sys

root = Path(sys.argv[1])
workflow = (root / '.github/workflows/test.yml').read_text()
job = re.search(r'^  unit-full:\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S)[1]
lanes = re.findall(r'^          - os: (\S+)\n            shard_index: (\d+)\n            shard_count: (\d+)$', job, re.M)
assert lanes, 'missing full-unit matrix entries'
oses = {lane[0] for lane in lanes}
assert oses == {'ubuntu-latest', 'macos-latest'}
command = re.search(r'^        run: (python3 tests/helpers/run-ci-step.py .+)$', job, re.M)[1]
run_shard_step = re.search(r'^      - name: Run full unit shard\n(.*?)(?=^      - name:|\Z)', job, re.M | re.S)[1]
assert re.search(r'^          SHARD_INDEX: \$\{\{ matrix.shard_index \}\}$', run_shard_step, re.M)
assert re.search(r'^          SHARD_COUNT: \$\{\{ matrix.shard_count \}\}$', run_shard_step, re.M)
assert re.search(r"^          JOBS: \$\{\{ matrix\.os == 'ubuntu-latest' && 4 \|\| 2 \}\}$", run_shard_step, re.M)
assert '${{' not in command, 'pass workflow expressions through the environment'
for lane in ('unit-focused', 'unit-full'):
    lane_job = re.search(r'^  ' + lane + r':\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S)[1]
    lane_command = re.search(r'^        run: (python3 tests/helpers/run-ci-step.py .+)$', lane_job, re.M)[1]
    lane_parts = shlex.split(lane_command)
    timeout = int(next(part.split('=', 1)[1] for part in lane_parts if part.startswith('--timeout=')))
    job_timeout = int(re.search(r'^    timeout-minutes: (\d+)$', lane_job, re.M)[1]) * 60
    assert 0 < timeout < job_timeout - 60, (lane, timeout, job_timeout)
    log_path = lane_parts[lane_parts.index('--log') + 1]
    assert log_path.startswith('$RUNNER_TEMP/'), (lane, log_path)
    artifact_path = '${{ runner.temp }}/' + log_path[len('$RUNNER_TEMP/'):]
    assert artifact_path in lane_job and 'if: failure() || cancelled()' in lane_job, lane

def suites(args):
    """List the real runner's selected suites without starting providers."""
    output = subprocess.check_output(['bash', 'tests/run-all.sh', *args, '--list'],
                                     cwd=root, text=True)
    return re.findall(r'^  - (unit/[^\n]+\.(?:sh|test\.mjs))$', output, re.M)

expected = suites(['unit'])
assert 'unit/test-council-command.sh' in expected
assert 'unit/test-host-manifests.test.mjs' in expected
for os_name in oses:
    os_lanes = [(int(index), int(count)) for name, index, count in lanes if name == os_name]
    counts = {count for _, count in os_lanes}
    assert len(counts) == 1 and next(iter(counts)) > 0, (os_name, counts)
    count = next(iter(counts))
    assert sorted(index for index, _ in os_lanes) == list(range(count)), (os_name, os_lanes)
    selected = []
    for index, count in os_lanes:
        expected_jobs = '4' if os_name == 'ubuntu-latest' else '2'
        parts = shlex.split(
            command.replace('$SHARD_INDEX', str(index))
                   .replace('$SHARD_COUNT', str(count))
                   .replace('$JOBS', expected_jobs)
        )
        runner_command = parts[parts.index('--') + 1:]
        assert runner_command[:2] == ['./tests/run-all.sh', 'unit'], runner_command
        assert f'--jobs={expected_jobs}' in runner_command, runner_command
        args = runner_command[1:]
        subset = suites(args)
        assert subset, (os_name, index)
        selected.extend(subset)
    assert sorted(selected) == sorted(expected), os_name
    assert len(selected) == len(set(selected)), os_name
PY
then test_pass; else test_fail "the full tier dropped or duplicated a unit suite"; fi

test_case "hosted smoke requires archive prerequisites while local runs skip when missing"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

root = Path(sys.argv[1])
tmp = Path(sys.argv[2]) / "archive-prereqs"
tmp.mkdir(parents=True, exist_ok=True)
workflow = (root / ".github/workflows/test.yml").read_text(encoding="utf-8")
smoke_job = re.search(r'^  smoke:\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S)[1]

def extract_step_run(job_text, step_name):
    match = re.search(
        r'^      - name: ' + re.escape(step_name) + r'\n(.*?)(?=^      - name:|\Z)',
        job_text,
        re.M | re.S,
    )
    assert match, f"missing step {step_name}"
    body = match[1]
    assert '        run: |\n' in body, f"step {step_name} missing multiline run block"
    lines = body.split('        run: |\n', 1)[1].splitlines()
    block = []
    for line in lines:
        if line and not line.startswith('          '):
            break
        block.append(line[10:] if line.startswith('          ') else '')
    return '\n'.join(block) + '\n'

prereq_script = extract_step_run(smoke_job, "Verify archive prerequisites")
run_smoke_step = re.search(r'^      - name: Run smoke tests\n(.*?)(?=^      - name:|\Z)', smoke_job, re.M | re.S)[1]
assert 'OCTOPUS_REQUIRE_ARCHIVE_TOOLS: "1"' in run_smoke_step, run_smoke_step

# Exercise the exact workflow prerequisite step with all 4 tools present and each one removed.
bash_bin = shutil.which("bash")
assert bash_bin, "bash not found on PATH"
fake_bin = tmp / "all-tools"
fake_bin.mkdir()
for tool in ("npm", "jq", "tar", "python3"):
    stub = fake_bin / tool
    stub.write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
    stub.chmod(0o755)
ok_res = subprocess.run(
    [bash_bin, "-eo", "pipefail", "-c", prereq_script],
    env={"PATH": str(fake_bin)},
    capture_output=True, text=True,
)
assert ok_res.returncode == 0, (ok_res.returncode, ok_res.stdout, ok_res.stderr)

for omit in ("npm", "jq", "tar", "python3"):
    partial = tmp / f"missing-{omit}"
    partial.mkdir()
    for tool in ("npm", "jq", "tar", "python3"):
        if tool == omit:
            continue
        stub = partial / tool
        stub.write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
        stub.chmod(0o755)
    fail_res = subprocess.run(
        [bash_bin, "-eo", "pipefail", "-c", prereq_script],
        env={"PATH": str(partial)},
        capture_output=True, text=True,
    )
    assert fail_res.returncode != 0 and omit in fail_res.stdout, (omit, fail_res.returncode, fail_res.stdout, fail_res.stderr)

# Build a shadow PATH hiding only npm while preserving all other system tools.
shadow_dirs = []
for idx, raw_dir in enumerate(os.environ.get("PATH", "").split(os.pathsep)):
    if not raw_dir:
        continue
    d = Path(raw_dir)
    if not d.is_dir():
        shadow_dirs.append(raw_dir)
        continue
    has_npm = False
    try:
        entries = list(d.iterdir())
    except OSError:
        shadow_dirs.append(raw_dir)
        continue
    for entry in entries:
        if entry.name.lower() == "npm":
            has_npm = True
            break
    if not has_npm:
        shadow_dirs.append(raw_dir)
        continue
    shadow = tmp / f"shadow-{idx}"
    shadow.mkdir()
    for entry in entries:
        if entry.name.lower() == "npm":
            continue
        try:
            (shadow / entry.name).symlink_to(entry)
        except OSError:
            pass
    shadow_dirs.append(str(shadow))

fallback_stubs = tmp / "archive-tool-stubs"
fallback_stubs.mkdir()
for stub_tool in ("jq", "tar"):
    stub = fallback_stubs / stub_tool
    stub.write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
    stub.chmod(0o755)
shadow_dirs.append(str(fallback_stubs))

no_npm_path = os.pathsep.join(shadow_dirs)
assert shutil.which("npm", path=no_npm_path) is None, "failed to shadow npm from PATH"
for needed in ("jq", "tar", "python3", "bash"):
    assert shutil.which(needed, path=no_npm_path) is not None, f"shadow PATH lost {needed}"

base_env = {
    k: v for k, v in os.environ.items()
    if k not in ("GITHUB_ACTIONS", "CI", "OCTOPUS_REQUIRE_ARCHIVE_TOOLS")
}
base_env["PATH"] = no_npm_path

# Local run without CI flags skips the archive check cleanly.
local_res = subprocess.run(
    ["bash", str(root / "tests/smoke/test-packaging-integrity.sh")],
    env=base_env, capture_output=True, text=True,
)
assert local_res.returncode == 0, (local_res.returncode, local_res.stdout, local_res.stderr)
assert "npm required for npm archive validation" in local_res.stdout, local_res.stdout

# Hosted/CI env vars must fail closed instead of skipping.
for ci_var, ci_val in (
    ("GITHUB_ACTIONS", "true"),
    ("CI", "true"),
    ("CI", "1"),
    ("OCTOPUS_REQUIRE_ARCHIVE_TOOLS", "1"),
):
    ci_env = dict(base_env, **{ci_var: ci_val})
    ci_res = subprocess.run(
        ["bash", str(root / "tests/smoke/test-packaging-integrity.sh")],
        env=ci_env, capture_output=True, text=True,
    )
    assert ci_res.returncode != 0, (ci_var, ci_res.returncode, ci_res.stdout, ci_res.stderr)
    assert "required archive tool(s) missing in CI: npm" in ci_res.stdout, (ci_var, ci_res.stdout)
PY
then test_pass; else test_fail "hosted smoke archive prerequisite enforcement failed"; fi

test_case "adapter test dependencies install only in lanes running unit/test-mcp-server.sh"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
tmp = Path(sys.argv[2]) / "cond-test-deps"
tmp.mkdir(parents=True, exist_ok=True)
workflow = (root / ".github/workflows/test.yml").read_text(encoding="utf-8")
jobs = dict(re.findall(r'^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S))

def extract_step_run(job_text, step_name):
    match = re.search(
        r'^      - name: ' + re.escape(step_name) + r'\n(.*?)(?=^      - name:|\Z)',
        job_text,
        re.M | re.S,
    )
    assert match, f"missing step {step_name}"
    body = match[1]
    assert '        run: |\n' in body, f"step {step_name} missing multiline run block"
    lines = body.split('        run: |\n', 1)[1].splitlines()
    block = []
    for line in lines:
        if line and not line.startswith('          '):
            break
        block.append(line[10:] if line.startswith('          ') else '')
    return '\n'.join(block) + '\n'

# Verify unit-focused stages the plan before checking adapter dependencies.
uf_job = jobs["unit-focused"]
assert uf_job.index("Stage changed-scope plan") < uf_job.index("Install adapter test dependencies") < uf_job.index("Run changed-surface unit tests")

uf_deps = extract_step_run(uf_job, "Install adapter test dependencies")
full_deps = extract_step_run(jobs["unit-full"], "Install adapter test dependencies")
sym_deps = extract_step_run(jobs["symlinked-path"], "Install adapter test dependencies")

stub_bin = tmp / "bin"
stub_bin.mkdir()
make_log = tmp / "make.log"
stub_make = stub_bin / "make"
stub_make.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$MAKE_LOG"\n', encoding="utf-8")
stub_make.chmod(0o755)
base_env = dict(os.environ, PATH=str(stub_bin) + os.pathsep + os.environ["PATH"], MAKE_LOG=str(make_log))

# 1. unit-focused: only installs when mode == full or tests/unit/test-mcp-server.sh is in suites.
runner_temp = tmp / "runner-temp"
runner_temp.mkdir()
plan_file = runner_temp / "changed-scope-plan.json"
uf_env = dict(base_env, RUNNER_TEMP=str(runner_temp))

focused_cases = [
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "focused", "unit_only": True,
      "suites": ["tests/unit/test-ci-tiers.sh", "tests/unit/test-suite-reachability.sh"]}, 0, []),
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "focused", "unit_only": True,
      "suites": ["tests/unit/test-mcp-server.sh", "tests/unit/test-suite-reachability.sh"]}, 0, ["test-deps"]),
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "full", "unit_only": True, "suites": []}, 0, ["test-deps"]),
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "focused", "unit_only": True, "suites": []}, 2, []),
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "focused", "unit_only": True, "suites": [123]}, 2, []),
    ({"schema_version": 1, "commit_sha": "0" * 40, "mode": "bogus", "unit_only": True, "suites": []}, 2, []),
]
for payload, expected_rc, expected_calls in focused_cases:
    make_log.unlink(missing_ok=True)
    plan_file.write_text(json.dumps(payload) + "\n", encoding="utf-8")
    res = subprocess.run(["bash", "-eo", "pipefail", "-c", uf_deps], env=uf_env, capture_output=True, text=True)
    calls = make_log.read_text(encoding="utf-8").splitlines() if make_log.exists() else []
    assert res.returncode == expected_rc and calls == expected_calls, (payload, res.returncode, calls, res.stderr)

make_log.unlink(missing_ok=True)
plan_file.write_text("{not-json\n", encoding="utf-8")
bad_json_res = subprocess.run(["bash", "-eo", "pipefail", "-c", uf_deps], env=uf_env, capture_output=True, text=True)
assert bad_json_res.returncode != 0 and not make_log.exists(), (bad_json_res.returncode, bad_json_res.stderr)

# 2. unit-full: runs make test-deps on exactly 1 shard per OS matrix (the shard owning unit/test-mcp-server.sh).
for shard_count in (4, 6):
    hits = []
    for shard_index in range(shard_count):
        make_log.unlink(missing_ok=True)
        res = subprocess.run(
            ["bash", "-eo", "pipefail", "-c", full_deps],
            cwd=root,
            env=dict(base_env, SHARD_INDEX=str(shard_index), SHARD_COUNT=str(shard_count)),
            capture_output=True, text=True,
        )
        assert res.returncode == 0, (shard_count, shard_index, res.returncode, res.stderr)
        calls = make_log.read_text(encoding="utf-8").splitlines() if make_log.exists() else []
        if calls:
            assert calls == ["test-deps"], (shard_count, shard_index, calls)
            hits.append(shard_index)
    assert len(hits) == 1, (shard_count, hits)

# unit-full fails closed if --list errors (even after printing a suite line) or outputs no unit entries.
for mode, body in (
    ("error", "#!/usr/bin/env bash\necho '  - unit/test-mcp-server.sh'\nexit 1\n"),
    ("empty", "#!/usr/bin/env bash\nexit 0\n"),
):
    fake_repo = tmp / f"full-{mode}"
    (fake_repo / "tests").mkdir(parents=True)
    stub_runner = fake_repo / "tests/run-all.sh"
    stub_runner.write_text(body, encoding="utf-8")
    stub_runner.chmod(0o755)
    make_log.unlink(missing_ok=True)
    res = subprocess.run(
        ["bash", "-eo", "pipefail", "-c", full_deps],
        cwd=fake_repo,
        env=dict(base_env, SHARD_INDEX="0", SHARD_COUNT="4"),
        capture_output=True, text=True,
    )
    assert res.returncode != 0 and not make_log.exists(), (mode, res.returncode, res.stderr)

# 3. symlinked-path: installs when symlink-sensitive includes unit/test-mcp-server.sh, skips when absent, fails closed on error/empty.
make_log.unlink(missing_ok=True)
real_sym_res = subprocess.run(["bash", "-eo", "pipefail", "-c", sym_deps], cwd=root, env=base_env, capture_output=True, text=True)
assert real_sym_res.returncode == 0, (real_sym_res.returncode, real_sym_res.stderr)
assert (make_log.read_text(encoding="utf-8").splitlines() if make_log.exists() else []) == ["test-deps"]

for label, body, expected_rc, expected_calls in (
    ("without-mcp", "#!/usr/bin/env bash\necho '  - unit/test-ensure-plugin-root.sh'\n", 0, []),
    ("error", "#!/usr/bin/env bash\necho '  - unit/test-mcp-server.sh'\nexit 1\n", 1, []),
    ("empty", "#!/usr/bin/env bash\nexit 0\n", 1, []),
):
    fake_repo = tmp / f"sym-{label}"
    (fake_repo / "tests").mkdir(parents=True)
    stub_runner = fake_repo / "tests/run-all.sh"
    stub_runner.write_text(body, encoding="utf-8")
    stub_runner.chmod(0o755)
    make_log.unlink(missing_ok=True)
    res = subprocess.run(["bash", "-eo", "pipefail", "-c", sym_deps], cwd=fake_repo, env=base_env, capture_output=True, text=True)
    calls = make_log.read_text(encoding="utf-8").splitlines() if make_log.exists() else []
    assert res.returncode == expected_rc and calls == expected_calls, (label, res.returncode, calls, res.stderr)
PY
then test_pass; else test_fail "conditional adapter dependency installation check failed"; fi

test_case "windows-runtime lane runs pinned Node 20 tests and native Windows launcher smoke"
if python3 - "$PROJECT_ROOT" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
workflow = (root / ".github/workflows/test.yml").read_text(encoding="utf-8")
jobs = dict(re.findall(r'^  ([\w-]+):\n(.*?)(?=^  [\w-]+:|\Z)', workflow, re.M | re.S))
assert "windows-runtime" in jobs, "missing windows-runtime job"
assert re.search(r'^    needs: \[.*windows-runtime.*\]$', jobs["unit-required"], re.M), jobs["unit-required"]
win = jobs["windows-runtime"]
assert re.search(r'^    runs-on: windows-latest$', win, re.M), win
assert re.search(r'uses: actions/checkout@[0-9a-f]{40}', win), "actions/checkout must be pinned by SHA"
assert re.search(r'uses: actions/setup-node@[0-9a-f]{40}', win), "actions/setup-node must be pinned by SHA"
assert "node-version: '20'" in win, win
assert "tests/unit/test-runtime-core.test.mjs" in win, win
assert "tests/unit/test-runtime-phase4.test.mjs" in win, win
assert r'.\bin\octopus.cmd version' in win, win
assert r'.\bin\octopus.cmd doctor --json' in win, win
PY
then test_pass; else test_fail "windows-runtime CI lane contract failed"; fi

test_summary
