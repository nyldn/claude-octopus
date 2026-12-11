#!/usr/bin/env bash
# Runner JSONL reports, suite inventory, per-case timing markers and the Python
# unittest timing wrapper. Every fixture lives in a disposable copy of tests/.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Runner and case timing instrumentation"

REAL_RUNNER="$PROJECT_ROOT/tests/run-all-tests.sh"
PY_RUNNER="$PROJECT_ROOT/tests/helpers/python-timing-runner.py"
TREE="$TEST_TMP_DIR/tree/tests"
mkdir -p "$TREE/unit" "$TREE/helpers"
cp "$REAL_RUNNER" "$TREE/run-all-tests.sh"
cp "$PROJECT_ROOT/tests/helpers/test-framework.sh" "$TREE/helpers/test-framework.sh"

# Write a fixture suite that sources the real framework copy.
fixture() {
    { printf '#!/usr/bin/env bash\nset -euo pipefail\n'
      printf 'source "$(dirname "$0")/../helpers/test-framework.sh"\ntest_suite "%s"\n' "$1"
      cat; } > "$TREE/unit/$1"
}
fixture test-a-pass.sh <<'EOF'
test_case 'alpha "quoted" \ case'
test_pass
test_summary
EOF
fixture test-b-fail.sh <<'EOF'
test_case "beta ok"
test_pass
test_case "beta broken"
test_fail "boom"
test_summary
EOF
fixture test-c-timeout.sh <<'EOF'
test_case "gamma stalled"
exit 124
EOF

# Run with no inherited instrumentation, so an outer report cannot leak in.
clean() {
    env -u OCTO_TEST_REPORT_JSONL -u OCTO_CASE_TIMING_FILE -u OCTO_LAST_CASE_FILE -u TEST_TMP_DIR "$@"
}

# Drop second-granularity durations (and the duration-sorted slowest list) so
# two runs compare byte for byte.
normalize() {
    sed -E '/^  [0-9]+s /d; s/\([0-9]+s\)/(Ns)/; s/^Duration: [0-9]+s/Duration: Ns/'
}

REPORT="$TEST_TMP_DIR/report.jsonl"

test_case "--report-jsonl records pass, fail and timeout suites"
rc=0
clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$REPORT" > "$TEST_TMP_DIR/report.out" 2>&1 || rc=$?
if [[ "$rc" -eq 1 ]] && python3 - "$REPORT" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
keys = {"suite_id", "category", "status", "exit_code", "duration_ms", "log_path",
        "last_started_case", "cases_jsonl"}
assert [r["suite_id"] for r in rows] == ["unit/test-a-pass.sh", "unit/test-b-fail.sh",
                                        "unit/test-c-timeout.sh"], rows
for r in rows:
    assert set(r) == keys, r
    assert r["category"] == "unit" and r["log_path"] is None, r
    assert isinstance(r["duration_ms"], int) and r["duration_ms"] >= 0, r
a, b, c = rows
assert (a["status"], a["exit_code"], a["last_started_case"]) == ("pass", 0, None), a
assert (b["status"], b["exit_code"], b["last_started_case"]) == ("fail", 1, "beta broken"), b
assert (c["status"], c["exit_code"], c["last_started_case"]) == ("timeout", 124, "gamma stalled"), c
assert c["cases_jsonl"] is None, c
cases = [json.loads(line) for line in open(b["cases_jsonl"])]
assert [(x["case_name"], x["status"]) for x in cases] == [("beta ok", "pass"), ("beta broken", "fail")], cases
quoted = json.loads(open(a["cases_jsonl"]).readline())
assert quoted["case_name"] == 'alpha "quoted" \\ case', quoted
PY
then
    test_pass
else
    test_fail "unexpected report (rc=$rc): $(cat "$REPORT" 2>/dev/null)"
fi

test_case "reporting leaves default runner output unchanged"
plain_rc=0
clean bash "$TREE/run-all-tests.sh" --unit > "$TEST_TMP_DIR/plain.out" 2>&1 || plain_rc=$?
if [[ "$plain_rc" -eq 1 ]] &&
   diff <(normalize < "$TEST_TMP_DIR/plain.out") <(normalize < "$TEST_TMP_DIR/report.out") >/dev/null; then
    test_pass
else
    test_fail "output differs with --report-jsonl: $(diff <(normalize < "$TEST_TMP_DIR/plain.out") <(normalize < "$TEST_TMP_DIR/report.out") | head -10)"
fi

test_case "OCTO_TEST_REPORT_JSONL enables the same report"
ENV_REPORT="$TEST_TMP_DIR/env-report.jsonl"
clean env "OCTO_TEST_REPORT_JSONL=$ENV_REPORT" bash "$TREE/run-all-tests.sh" --suite=unit/test-a-pass.sh >/dev/null 2>&1 || true
if [[ "$(grep -c '"status":"pass"' "$ENV_REPORT" 2>/dev/null)" == 1 ]]; then
    test_pass
else
    test_fail "env-var report missing or wrong: $(cat "$ENV_REPORT" 2>/dev/null)"
fi

# The hang outlasts the 15s bound by far, so a runner that ignored the signal fails.
SIG_TREE="$TEST_TMP_DIR/sig/tests"
mkdir -p "$SIG_TREE/unit" "$SIG_TREE/helpers"
cp "$TREE/run-all-tests.sh" "$SIG_TREE/run-all-tests.sh"
cp "$TREE/helpers/test-framework.sh" "$SIG_TREE/helpers/test-framework.sh"
cat > "$SIG_TREE/unit/test-d-hang.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../helpers/test-framework.sh"
test_suite "hang"
test_case "delta hangs"
touch "$OCTO_SIG_READY"
sleep 60
EOF

test_case "a signalled run records the in-flight suite as interrupted"
if clean python3 - "$SIG_TREE/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import json, os, signal, subprocess, sys, time
runner, tmp = sys.argv[1], sys.argv[2]
report, ready = os.path.join(tmp, "sig.jsonl"), os.path.join(tmp, "sig.ready")
env = dict(os.environ, OCTO_SIG_READY=ready)
proc = subprocess.Popen(["bash", runner, "--unit", "--report-jsonl", report], env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    deadline = time.monotonic() + 15
    while not os.path.exists(ready):
        assert time.monotonic() < deadline and proc.poll() is None, "fixture never started"
        time.sleep(0.05)
    os.killpg(proc.pid, signal.SIGTERM)
    rc = proc.wait(timeout=15)
finally:
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGKILL)
assert rc == 143, rc
(row,) = [json.loads(line) for line in open(report)]
assert row["status"] == "interrupted" and row["last_started_case"] == "delta hangs", row
assert row["duration_ms"] < 30000, row
PY
then
    test_pass
else
    test_fail "interrupted run did not produce the expected record"
fi

test_case "--inventory-json matches --list on the real runner"
if clean python3 - "$REAL_RUNNER" "$PROJECT_ROOT" <<'PY'
import json, os, subprocess, sys
runner, root = sys.argv[1], sys.argv[2]
for args in (["--all"], ["--unit", "--shard-count=4", "--shard-index=1"], ["--suite=unit/test-ci-tiers.sh"]):
    inventory = json.loads(subprocess.check_output(["bash", runner, *args, "--inventory-json"], text=True))
    listed = [line[4:] for line in subprocess.check_output(["bash", runner, *args, "--list"], text=True).splitlines()
              if line.startswith("  - ")]
    assert [x["suite_id"] for x in inventory] == listed, args
    for x in inventory:
        assert set(x) == {"suite_id", "category", "path"}, x
        assert x["path"] == "tests/" + x["suite_id"] and os.path.isfile(os.path.join(root, x["path"])), x
        expected = x["suite_id"].split("/")[0] if "/" in x["suite_id"] else "root"
        assert x["category"] == expected, x
PY
then
    test_pass
else
    test_fail "inventory disagrees with --list or has the wrong schema"
fi

test_case "framework records case timing and the started case when enabled"
plain="$(clean bash "$TREE/unit/test-b-fail.sh" 2>&1 || true)"
timed="$(clean env "OCTO_CASE_TIMING_FILE=$TEST_TMP_DIR/fw.jsonl" "OCTO_LAST_CASE_FILE=$TEST_TMP_DIR/fw.last" \
    bash "$TREE/unit/test-b-fail.sh" 2>&1 || true)"
if [[ "$(normalize <<< "$plain")" == "$(normalize <<< "$timed")" ]] &&
   [[ "$(cat "$TEST_TMP_DIR/fw.last")" == "beta broken" ]] &&
   python3 - "$TEST_TMP_DIR/fw.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [(r["case_name"], r["status"]) for r in rows] == [("beta ok", "pass"), ("beta broken", "fail")], rows
assert all(set(r) == {"case_name", "status", "duration_ms"} and r["duration_ms"] >= 0 for r in rows), rows
PY
then
    test_pass
else
    test_fail "framework instrumentation changed output or wrote the wrong records"
fi

test_case "framework writes no markers when the variables are unset"
mkdir -p "$TEST_TMP_DIR/unset" && (cd "$TEST_TMP_DIR/unset" && clean bash "$TREE/unit/test-a-pass.sh" >/dev/null 2>&1)
if [[ -z "$(ls -A "$TEST_TMP_DIR/unset")" ]]; then
    test_pass
else
    test_fail "unset instrumentation still wrote: $(ls -A "$TEST_TMP_DIR/unset")"
fi

PY_DIR="$TEST_TMP_DIR/py"
mkdir -p "$PY_DIR"
cat > "$PY_DIR/test_mixed.py" <<'EOF'
import unittest

class Mixed(unittest.TestCase):
    def test_ok(self):
        pass

    def test_broken(self):
        self.fail("boom")

    @unittest.skip("not here")
    def test_skipped(self):
        pass
EOF
cat > "$PY_DIR/test_green.py" <<'EOF'
import unittest

class Green(unittest.TestCase):
    def test_ok(self):
        pass
EOF

test_case "python-timing-runner keeps unittest exit codes and writes timing"
green_rc=0; mixed_rc=0; missing_rc=0
clean python3 "$PY_RUNNER" "$PY_DIR/test_green.py" >/dev/null 2>&1 || green_rc=$?
clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/cases.jsonl" "OCTO_LAST_CASE_FILE=$PY_DIR/last" \
    python3 "$PY_RUNNER" "$PY_DIR/test_mixed.py" -v >/dev/null 2>&1 || mixed_rc=$?
clean python3 "$PY_RUNNER" "$PY_DIR/absent.py" >/dev/null 2>&1 || missing_rc=$?
if [[ "$green_rc" -eq 0 && "$mixed_rc" -eq 1 && "$missing_rc" -eq 2 ]] &&
   [[ "$(cat "$PY_DIR/last")" == test_mixed.Mixed.* ]] &&
   python3 - "$PY_DIR/cases.jsonl" <<'PY'
import json, sys
rows = {r["case_name"]: r for r in map(json.loads, open(sys.argv[1]))}
assert {k: v["status"] for k, v in rows.items()} == {
    "test_mixed.Mixed.test_ok": "pass", "test_mixed.Mixed.test_broken": "fail",
    "test_mixed.Mixed.test_skipped": "skip"}, rows
assert all(isinstance(r["duration_ms"], int) and r["duration_ms"] >= 0 for r in rows.values()), rows
PY
then
    test_pass
else
    test_fail "python runner rc green=$green_rc mixed=$mixed_rc missing=$missing_rc or bad timing output"
fi

test_case "unknown flags and missing report paths fail closed"
bad=""
expect_rc2() {
    local rc=0
    clean bash "$TREE/run-all-tests.sh" "$@" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]] || bad="$bad [$* -> $rc]"
}
expect_rc2 --bogus
expect_rc2 --unit --report-jsonl
expect_rc2 --unit --report-jsonl --list
expect_rc2 --unit --report-jsonl=
expect_rc2 --unit --report-jsonl "$TEST_TMP_DIR/no-such-dir/r.jsonl"
clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$TEST_TMP_DIR/list.jsonl" --list >/dev/null 2>&1 || bad="$bad [--list failed]"
[[ ! -e "$TEST_TMP_DIR/list.jsonl" ]] || bad="$bad [--list wrote a report]"
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "fail-closed checks broke:$bad"
fi

test_summary
