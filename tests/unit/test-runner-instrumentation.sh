#!/usr/bin/env bash
# Runner JSONL reports, suite inventory, per-case timing markers and the Python
# unittest timing wrapper. Every fixture lives in a disposable copy of tests/.
set -euo pipefail
# Keep Python assert statements enabled in test oracles even if caller sets PYTHONOPTIMIZE.
unset PYTHONOPTIMIZE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Runner and case timing instrumentation"

REAL_RUNNER="$PROJECT_ROOT/tests/run-all-tests.sh"
PY_RUNNER="$PROJECT_ROOT/tests/helpers/python-timing-runner.py"
CI_STEP="$PROJECT_ROOT/tests/helpers/run-ci-step.py"

# Copy the runner and framework into a disposable tests/ tree.
make_tree() {
    mkdir -p "$1/unit" "$1/helpers"
    cp "$REAL_RUNNER" "$1/run-all-tests.sh"
    cp "$PROJECT_ROOT/tests/helpers/test-framework.sh" "$1/helpers/test-framework.sh"
}
# TREE holds exactly the three suites the --unit report test expects; XTREE
# holds the rest, which tests select with --suite.
TREE="$TEST_TMP_DIR/tree/tests"
XTREE="$TEST_TMP_DIR/xtree/tests"
make_tree "$TREE"
make_tree "$XTREE"

# Write a fixture suite (into $1/unit) that sources the framework copy.
fixture() {
    { printf '#!/usr/bin/env bash\nset -euo pipefail\n'
      printf 'source "$(dirname "$0")/../helpers/test-framework.sh"\ntest_suite "%s"\n' "$2"
      cat; } > "$1/unit/$2"
}
fixture "$TREE" test-a-pass.sh <<'EOF'
test_case 'alpha "quoted" \ case'
test_pass
test_summary
EOF
fixture "$TREE" test-b-fail.sh <<'EOF'
test_case "beta ok"
test_pass
test_case "beta broken"
test_fail "boom"
test_summary
EOF
fixture "$TREE" test-c-timeout.sh <<'EOF'
test_case "gamma stalled"
exit 124
EOF
# Records the sleeper's pid, then signals readiness. The 30s sleep far outlasts
# every bound below, so a runner that waits it out fails.
fixture "$XTREE" test-d-hang.sh <<'EOF'
test_case "delta hangs"
bash -c '[ -z "$1" ] || echo $$ > "$1"; [ -z "$2" ] || touch "$2"; exec sleep 30' _ \
    "${OCTO_SLEEP_PID:-}" "${OCTO_SIG_READY:-}"
EOF
fixture "$XTREE" test-e-nested.sh <<'EOF'
test_case "outer case"
bash "$(dirname "$0")/../run-all-tests.sh" --suite=unit/test-a-pass.sh >/dev/null 2>&1
test_pass
test_summary
EOF
cp "$TREE/unit/test-a-pass.sh" "$XTREE/unit/test-a-pass.sh"
fixture "$XTREE" test-f-tagged.sh <<'EOF'
test_case "run ${OCTO_RUN_TAG:-none}"
test_pass
test_summary
EOF
fixture "$XTREE" test-g-tab.sh <<'EOF'
test_case "$(printf 'A\tB\nC')"
test_fail "multi-line name"
test_summary
EOF
fixture "$XTREE" test-h-ignore-term.sh <<'EOF'
test_case "hotel ignores term"
bash -c 'trap "" TERM; [ -z "$1" ] || echo $$ > "$1"; [ -z "$2" ] || touch "$2"; exec sleep 30' _ \
    "${OCTO_SLEEP_PID:-}" "${OCTO_SIG_READY:-}"
EOF
LONG_SUITE="test-$(printf '%0.sa' {1..240}).sh"
fixture "$XTREE" "$LONG_SUITE" <<'EOF'
test_case "long filename suite"
test_pass
test_summary
EOF
fixture "$XTREE" test-i-ctrl-utf8.sh <<'EOF'
test_case "$(python3 -c 'import sys; sys.stdout.write("A\u0085B\x01\x08\x0c\x7f" + "x" * 4000)')"
test_pass
test_summary
EOF
fixture "$XTREE" test-j-term-spawns.sh <<'EOF'
test_case "juliet term spawns sleeper"
trap 'sleep 30 & [ -z "${OCTO_SLEEP_PID:-}" ] || printf "%s\n" "$!" > "$OCTO_SLEEP_PID"; exit 0' TERM
[ -z "${OCTO_SIG_READY:-}" ] || touch "$OCTO_SIG_READY"
sleep 30 &
wait
EOF
fixture "$XTREE" test-k-setsid.sh <<'EOF'
test_case "kilo setsid sleeper"
python3 -c 'import os, sys, time; os.setsid(); open(sys.argv[1], "w").write(str(os.getpid())); open(sys.argv[2], "w").close(); time.sleep(30)' \
    "${OCTO_SLEEP_PID}" "${OCTO_SIG_READY}"
EOF
fixture "$XTREE" test-l-pass-leak.sh <<'EOF'
test_case "lima passing leak"
sleep 30 </dev/null >/dev/null 2>&1 &
[ -z "${OCTO_SLEEP_PID:-}" ] || printf '%s\n' "$!" > "$OCTO_SLEEP_PID"
test_pass
test_summary
EOF
fixture "$XTREE" test-m-tty-read.sh <<'EOF'
test_case "mike tty read"
IFS= read -r line
assert_equals "hello-tty" "$line"
test_pass
test_summary
EOF
fixture "$XTREE" test-q-devtty-read.sh <<'EOF'
test_case "quebec devtty read"
IFS= read -r line </dev/tty
assert_equals "hello-devtty" "$line"
test_pass
test_summary
EOF
fixture "$XTREE" test-n-late-setsid.sh <<'EOF'
test_case "november late setsid"
py_ready="${OCTO_SIG_READY}.py"
python3 -c '
import os, signal, sys, time
pidfile, py_ready = sys.argv[1], sys.argv[2]
go = [False]
signal.signal(signal.SIGTERM, signal.SIG_IGN)
signal.signal(signal.SIGUSR1, lambda *_: go.__setitem__(0, True))
open(py_ready, "w").close()
while not go[0]:
    time.sleep(0.01)
child = os.fork()
if child == 0:
    os.setsid()
    tmp = pidfile + ".tmp"
    open(tmp, "w").write(str(os.getpid()))
    os.replace(tmp, pidfile)
    time.sleep(30)
    os._exit(0)
os._exit(0)
' "${OCTO_SLEEP_PID}" "$py_ready" &
helper_pid=$!
trap 'kill -USR1 "$helper_pid" 2>/dev/null || true; while [[ ! -s "${OCTO_SLEEP_PID}" ]]; do sleep 0.005; done; exit 0' TERM
while [[ ! -e "$py_ready" ]]; do sleep 0.005; done
: > "${OCTO_SIG_READY}"
wait "$helper_pid"
EOF
fixture "$XTREE" test-o-sigint-trap.sh <<'EOF'
test_case "oscar sigint trap"
caught=0
trap 'caught=1' INT
kill -INT "$$"
assert_equals "1" "$caught" "suite INT trap did not run"
test_pass
test_summary
EOF
fixture "$XTREE" test-p-sigpipe-trap.sh <<'EOF'
test_case "papa sigpipe trap"
caught=0
trap 'caught=1' PIPE
kill -PIPE "$$"
assert_equals "1" "$caught" "suite PIPE trap did not run"
test_pass
test_summary
EOF
mkdir -p "$XTREE/live"

# Run with no inherited instrumentation, so an outer report cannot leak in.
clean() {
    env -u OCTO_TEST_REPORT_JSONL -u OCTO_CASE_TIMING_FILE -u OCTO_LAST_CASE_FILE -u TEST_TMP_DIR "$@"
}
# The copied minimal runner has no parallel scheduler; a caller's
# OCTO_TEST_JOBS must not route its runs (clean or not) into that branch.
unset OCTO_TEST_JOBS

# Drop second-granularity durations (and the duration-sorted slowest list) so
# two runs compare byte for byte. Also drop the harmless notice macOS Bash prints
# when a job-control child exits before its parent sets the process group.
normalize() {
    # Basic syntax here: BSD sed has no backreferences under -E.
    sed '/run-all-tests\.sh: child setpgid (\([0-9][0-9]*\) to \1): Operation not permitted$/d' |
        sed -E '/^  [0-9]+s /d; s/\([0-9]+s\)/(Ns)/; s/^Duration: [0-9]+s/Duration: Ns/'
}

REPORT="$TEST_TMP_DIR/report.jsonl"

test_case "--report-jsonl records pass, fail and timeout suites"
rc=0
clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$REPORT" > "$TEST_TMP_DIR/report.out" 2>&1 || rc=$?
if [[ "$rc" -eq 1 ]] && python3 - "$REPORT" <<'PY'
import json, os, sys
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
left = sorted(os.listdir(sys.argv[1] + ".cases"))
assert left == sorted(os.path.basename(r["cases_jsonl"]) for r in (a, b)), left
PY
then
    test_pass
else
    test_fail "unexpected report (rc=$rc): $(cat "$REPORT" 2>/dev/null)"
fi

test_case "normalize drops only the macOS same-process setpgid notice"
notice="$TREE/run-all-tests.sh: child setpgid"
assert_equals "$notice (7 to 8): Operation not permitted
kept" "$(printf '%s\n' "$notice (7 to 7): Operation not permitted" \
    "$notice (7 to 8): Operation not permitted" kept | normalize)"
test_pass

test_case "reporting leaves default runner output unchanged"
plain_rc=0
clean bash "$TREE/run-all-tests.sh" --unit > "$TEST_TMP_DIR/plain.out" 2>&1 || plain_rc=$?
if [[ "$plain_rc" -eq 1 ]] &&
   diff <(normalize < "$TEST_TMP_DIR/plain.out") <(normalize < "$TEST_TMP_DIR/report.out") >/dev/null; then
    test_pass
else
    test_fail "output differs with --report-jsonl: $(diff <(normalize < "$TEST_TMP_DIR/plain.out") <(normalize < "$TEST_TMP_DIR/report.out") | head -10)"
fi

test_case "OCTO_TEST_REPORT_JSONL and --report-jsonl agree and ignore a nested runner"
flag_rc=0; env_rc=0
clean bash "$XTREE/run-all-tests.sh" --suite=unit/test-e-nested.sh \
    --report-jsonl "$TEST_TMP_DIR/nest-flag.jsonl" >/dev/null 2>&1 || flag_rc=$?
clean env "OCTO_TEST_REPORT_JSONL=$TEST_TMP_DIR/nest-env.jsonl" \
    bash "$XTREE/run-all-tests.sh" --suite=unit/test-e-nested.sh >/dev/null 2>&1 || env_rc=$?
if [[ "$flag_rc" -eq 0 && "$env_rc" -eq 0 ]] &&
   python3 - "$TEST_TMP_DIR/nest-flag.jsonl" "$TEST_TMP_DIR/nest-env.jsonl" <<'PY'
import json, os, sys
expected = {"suite_id": "unit/test-e-nested.sh", "category": "unit", "status": "pass",
            "exit_code": 0, "log_path": None, "last_started_case": None}
for report in sys.argv[1:]:
    lines = open(report).read().splitlines()
    assert len(lines) == 1, lines
    row = json.loads(lines[0])
    assert isinstance(row.pop("duration_ms"), int), row
    cases = row.pop("cases_jsonl")
    assert row == expected, row
    assert [os.path.join(report + ".cases", n) for n in os.listdir(report + ".cases")] == [cases]
    assert [json.loads(x)["case_name"] for x in open(cases)] == ["outer case"], open(cases).read()
PY
then
    test_pass
else
    test_fail "rc flag=$flag_rc env=$env_rc: $(cat "$TEST_TMP_DIR"/nest-*.jsonl 2>/dev/null)"
fi

test_case "rerunning a suite into one report keeps every run's cases"
twice_ok=true
for tag in one two; do
    clean env "OCTO_RUN_TAG=$tag" bash "$XTREE/run-all-tests.sh" --suite=unit/test-f-tagged.sh \
        --report-jsonl "$TEST_TMP_DIR/twice.jsonl" >/dev/null 2>&1 || twice_ok=false
done
if $twice_ok && python3 - "$TEST_TMP_DIR/twice.jsonl" <<'PY'
import json, os, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert len(rows) == 2 and rows[0]["cases_jsonl"] != rows[1]["cases_jsonl"], rows
for row, tag in zip(rows, ("one", "two")):
    assert [json.loads(x)["case_name"] for x in open(row["cases_jsonl"])] == ["run " + tag], row
left = os.listdir(sys.argv[1] + ".cases")
assert len(left) == 2 and not [n for n in left if n.endswith(".last")], left
PY
then
    test_pass
else
    test_fail "second run lost the first run's cases: $(cat "$TEST_TMP_DIR/twice.jsonl" 2>/dev/null)"
fi

test_case "tabs and newlines round-trip in case names and report paths"
TAB_DIR="$TEST_TMP_DIR/tab"$'\t'"dir"
mkdir -p "$TAB_DIR"
tab_rc=0
clean bash "$XTREE/run-all-tests.sh" --suite=unit/test-g-tab.sh \
    --report-jsonl "$TAB_DIR/report.jsonl" >/dev/null 2>&1 || tab_rc=$?
if [[ "$tab_rc" -eq 1 ]] && python3 - "$TAB_DIR/report.jsonl" <<'PY'
import json, os, sys
(row,) = [json.loads(line) for line in open(sys.argv[1])]
assert row["status"] == "fail" and row["last_started_case"] == "A\tB\nC", row
assert os.path.dirname(row["cases_jsonl"]) == sys.argv[1] + ".cases", row
assert [json.loads(x)["case_name"] for x in open(row["cases_jsonl"])] == ["A\tB\nC"], row
PY
then
    test_pass
else
    test_fail "lossy escaping (rc=$tab_rc): $(cat "$TAB_DIR/report.jsonl" 2>/dev/null)"
fi

test_case "non-ASCII UTF-8 and long control-char case names escape cleanly and quickly"
if clean python3 - "$XTREE/run-all-tests.sh" "$TEST_TMP_DIR/ctrl.jsonl" <<'PY'
import json, subprocess, sys, time
runner, report = sys.argv[1], sys.argv[2]
start = time.monotonic()
rc = subprocess.run(
    ["bash", runner, "--suite=unit/test-i-ctrl-utf8.sh", "--report-jsonl", report],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
).returncode
elapsed = time.monotonic() - start
assert rc == 0 and elapsed < 10, (rc, elapsed)
(row,) = [json.loads(line) for line in open(report, encoding="utf-8")]
cases = [json.loads(line) for line in open(row["cases_jsonl"], encoding="utf-8")]
expected = "A\u0085B\x01\x08\x0c\x7f" + ("x" * 4000)
assert [(c["case_name"], c["status"]) for c in cases] == [(expected, "pass")], (
    len(cases), repr(cases[0]["case_name"][:30]) if cases else None
)
PY
then
    test_pass
else
    test_fail "UTF-8/control escaping failed: $(cat "$TEST_TMP_DIR/ctrl.jsonl" 2>/dev/null)"
fi

test_case "248-byte suite filename allocates a case file without looping"
long_rc=0
clean bash "$XTREE/run-all-tests.sh" "--suite=unit/$LONG_SUITE" \
    --report-jsonl "$TEST_TMP_DIR/long.jsonl" >/dev/null 2>&1 || long_rc=$?
if [[ "$long_rc" -eq 0 ]] && python3 - "$TEST_TMP_DIR/long.jsonl" "unit/$LONG_SUITE" <<'PY'
import json, os, sys
(row,) = [json.loads(line) for line in open(sys.argv[1])]
assert row["suite_id"] == sys.argv[2] and row["status"] == "pass", row
assert os.path.isfile(row["cases_jsonl"]), row
assert [json.loads(x)["case_name"] for x in open(row["cases_jsonl"])] == ["long filename suite"], row
PY
then
    test_pass
else
    test_fail "long suite name failed (rc=$long_rc): $(cat "$TEST_TMP_DIR/long.jsonl" 2>/dev/null)"
fi

test_case "TERM to the runner pid alone stops a hung suite and its sleeper"
if clean python3 - "$XTREE/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import json, os, signal, subprocess, sys, time
runner, tmp = sys.argv[1], sys.argv[2]
report, ready, pidfile = (os.path.join(tmp, n) for n in ("sig.jsonl", "sig.ready", "sig.pid"))
def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
    return bool(out) and not out.startswith("Z")
env = dict(os.environ, OCTO_SIG_READY=ready, OCTO_SLEEP_PID=pidfile)
proc = subprocess.Popen(["bash", runner, "--suite=unit/test-d-hang.sh", "--report-jsonl", report],
                        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        start_new_session=True)
try:
    deadline = time.monotonic() + 15
    while not os.path.exists(ready):
        assert time.monotonic() < deadline and proc.poll() is None, "fixture never started"
        time.sleep(0.05)
    sleeper = int(open(pidfile).read())
    sent = time.monotonic()
    os.kill(proc.pid, signal.SIGTERM)
    rc = proc.wait(timeout=15)
    elapsed = time.monotonic() - sent
finally:
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGKILL)
assert rc == 143 and elapsed < 3, (rc, elapsed)
(row,) = [json.loads(line) for line in open(report)]
assert row["status"] == "interrupted" and row["exit_code"] != 0, row
assert row["last_started_case"] == "delta hangs", row
deadline = time.monotonic() + 2
while pid_alive(sleeper):
    if time.monotonic() > deadline:
        os.kill(sleeper, signal.SIGKILL)
        raise AssertionError("sleeper survived the runner")
    time.sleep(0.05)
PY
then
    test_pass
else
    test_fail "PID-only TERM did not stop and record the hung suite"
fi

test_case "TERM and process-group TERM kill TERM-ignoring and TERM-spawned descendants"
if clean python3 - "$XTREE/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import json, os, signal, subprocess, sys, time
runner, tmp = sys.argv[1], sys.argv[2]
def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
    return bool(out) and not out.startswith("Z")

cases = [
    ("ign-pid", "unit/test-h-ignore-term.sh", "hotel ignores term", "pid", True),
    ("ign-pg", "unit/test-h-ignore-term.sh", "hotel ignores term", "pg", True),
    ("spawn-pid", "unit/test-j-term-spawns.sh", "juliet term spawns sleeper", "pid", False),
    ("setsid-pid", "unit/test-k-setsid.sh", "kilo setsid sleeper", "pid", True),
]
if sys.platform.startswith("linux"):
    cases.append(("late-setsid", "unit/test-n-late-setsid.sh", "november late setsid", "pid", False))
for tag, suite, expected_case, mode, wait_pid_before_sig in cases:
    report, ready, pidfile = (os.path.join(tmp, f"{tag}.{ext}") for ext in ("jsonl", "ready", "pid"))
    env = dict(os.environ, OCTO_SIG_READY=ready, OCTO_SLEEP_PID=pidfile)
    proc = subprocess.Popen(["bash", runner, f"--suite={suite}", "--report-jsonl", report],
                            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            start_new_session=True)
    try:
        deadline = time.monotonic() + 15
        while not os.path.exists(ready):
            assert time.monotonic() < deadline and proc.poll() is None, f"{tag}: fixture never started"
            time.sleep(0.05)
        sleeper = int(open(pidfile).read()) if wait_pid_before_sig else None
        sent = time.monotonic()
        if mode == "pg":
            os.killpg(proc.pid, signal.SIGTERM)
        else:
            os.kill(proc.pid, signal.SIGTERM)
        rc = proc.wait(timeout=15)
        elapsed = time.monotonic() - sent
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
    assert rc == 143 and elapsed < 5, (tag, rc, elapsed)
    (row,) = [json.loads(line) for line in open(report)]
    assert row["status"] == "interrupted" and row["exit_code"] != 0, (tag, row)
    assert row["last_started_case"] == expected_case, (tag, row)
    if sleeper is None:
        assert os.path.exists(pidfile), f"{tag}: TERM handler did not record spawned sleeper"
        sleeper = int(open(pidfile).read().strip())
    deadline = time.monotonic() + 2
    while pid_alive(sleeper):
        if time.monotonic() > deadline:
            os.kill(sleeper, signal.SIGKILL)
            raise AssertionError(f"{tag}: sleeper {sleeper} survived the runner")
        time.sleep(0.05)
PY
then
    test_pass
else
    test_fail "TERM or process-group TERM leaked a TERM-ignoring or TERM-spawned descendant"
fi

test_case "TERM delivered right before wait does not block on a hung suite"
if clean python3 - "$XTREE/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import json, os, signal, subprocess, sys, time
runner, tmp = sys.argv[1], sys.argv[2]
patched = os.path.join(os.path.dirname(runner), "run-all-tests-prewait.sh")
src = open(runner, encoding="utf-8").read()
needle = '    wait "$child_pid" || test_rc=$?\n'
assert needle in src, "wait line not found"
with open(patched, "w", encoding="utf-8") as handle:
    handle.write(src.replace(needle, '    kill -TERM "$$"\n' + needle, 1))
report = os.path.join(tmp, "prewait.jsonl")
start = time.monotonic()
proc = subprocess.run(
    ["bash", patched, "--suite=unit/test-d-hang.sh", "--report-jsonl", report],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False,
)
elapsed = time.monotonic() - start
assert proc.returncode == 143 and elapsed < 5, (proc.returncode, elapsed)
(row,) = [json.loads(line) for line in open(report)]
assert row["suite_id"] == "unit/test-d-hang.sh" and row["status"] == "interrupted" and row["exit_code"] != 0, row
PY
then
    test_pass
else
    test_fail "TERM delivered right before wait blocked or failed to record interruption"
fi

test_case "run-ci-step timeout records interruption even for a TERM-ignoring suite"
ci_ign_rc=0
ci_ign_pid="$TEST_TMP_DIR/ci-ign.pid"
clean env "OCTO_SLEEP_PID=$ci_ign_pid" python3 "$CI_STEP" --timeout 2 --log "$TEST_TMP_DIR/ci-ign-log/step.log" -- \
    bash "$XTREE/run-all-tests.sh" --suite=unit/test-h-ignore-term.sh \
    --report-jsonl "$TEST_TMP_DIR/ci-ign.jsonl" >/dev/null 2>&1 || ci_ign_rc=$?
if [[ "$ci_ign_rc" -eq 124 ]] && python3 - "$TEST_TMP_DIR/ci-ign.jsonl" "$ci_ign_pid" <<'PY'
import json, os, signal, subprocess, sys, time
(row,) = [json.loads(line) for line in open(sys.argv[1])]
assert row["suite_id"] == "unit/test-h-ignore-term.sh" and row["status"] == "interrupted", row
assert row["exit_code"] != 0 and row["last_started_case"] == "hotel ignores term", row
assert os.path.exists(sys.argv[2]), "fixture never recorded sleeper pid"
pid = int(open(sys.argv[2]).read().strip())
deadline = time.monotonic() + 2
while True:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
    if not out or out.startswith("Z"):
        break
    if time.monotonic() > deadline:
        os.kill(pid, signal.SIGKILL)
        raise AssertionError("TERM-ignoring sleeper survived run-ci-step")
    time.sleep(0.05)
PY
then
    test_pass
else
    test_fail "rc=$ci_ign_rc report: $(cat "$TEST_TMP_DIR/ci-ign.jsonl" 2>/dev/null)"
fi

test_case "a passing suite cannot leak an ordinary background child under run-ci-step"
leak_rc=0
leak_pid="$TEST_TMP_DIR/leak.pid"
clean env "OCTO_SLEEP_PID=$leak_pid" python3 "$CI_STEP" --timeout 10 --log "$TEST_TMP_DIR/ci-leak-log/step.log" -- \
    bash "$XTREE/run-all-tests.sh" --suite=unit/test-l-pass-leak.sh >/dev/null 2>&1 || leak_rc=$?
if [[ "$leak_rc" -eq 0 ]] && python3 - "$leak_pid" <<'PY'
import os, signal, subprocess, sys, time
assert os.path.exists(sys.argv[1]), "passing suite did not record sleeper pid"
pid = int(open(sys.argv[1]).read().strip())
deadline = time.monotonic() + 2
while True:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        break
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
    if not out or out.startswith("Z"):
        break
    if time.monotonic() > deadline:
        os.kill(pid, signal.SIGKILL)
        raise AssertionError("passing suite leaked background sleeper")
    time.sleep(0.05)
PY
then
    test_pass
else
    test_fail "passing suite leaked a background child (rc=$leak_rc)"
fi

test_case "a suite reading from a controlling terminal does not stop on SIGTTIN"
if clean python3 - "$XTREE/run-all-tests.sh" <<'PY'
import fcntl, os, pty, select, subprocess, sys, termios, time
runner = sys.argv[1]
cmds = [
    (["bash", runner, "--suite=unit/test-m-tty-read.sh"], "slave", b"hello-tty\n"),
    (["bash", runner, "--suite=unit/test-q-devtty-read.sh"], "devnull", b"hello-devtty\n"),
]
if subprocess.run(["bash", "-m", "-c", ":"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
    cmds.append((["bash", "-m", runner, "--suite=unit/test-m-tty-read.sh"], "slave", b"hello-tty\n"))
for cmd, stdin_mode, payload in cmds:
    master, slave = pty.openpty()
    def set_ctty(s=slave):
        os.setsid()
        fcntl.ioctl(s, termios.TIOCSCTTY, 0)
    stdin_arg = subprocess.DEVNULL if stdin_mode == "devnull" else slave
    proc = subprocess.Popen(
        cmd, stdin=stdin_arg, stdout=slave, stderr=slave, preexec_fn=set_ctty, close_fds=True,
    )
    os.close(slave)
    try:
        time.sleep(0.2)
        os.write(master, payload)
        out = bytearray()
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            r, _, _ = select.select([master], [], [], 0.1)
            if r:
                try:
                    chunk = os.read(master, 4096)
                    if not chunk:
                        break
                    out.extend(chunk)
                except OSError:
                    break
            if proc.poll() is not None and not r:
                break
        rc = proc.wait(timeout=2)
    finally:
        os.close(master)
        if proc.poll() is None:
            proc.kill()
    assert rc == 0, (cmd, stdin_mode, rc, out.decode("utf-8", errors="replace")[-300:])
PY
then
    test_pass
else
    test_fail "suite reading from controlling terminal failed or stopped on SIGTTIN"
fi

test_case "a late setsid descendant is cleaned up even on a controlling terminal"
if [[ "$(uname -s)" != Linux ]]; then
    test_skip "requires Linux PR_SET_CHILD_SUBREAPER"
elif clean python3 - "$XTREE/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import fcntl, json, os, pty, signal, subprocess, sys, termios, time
runner, tmp = sys.argv[1], sys.argv[2]
report, ready, pidfile = (os.path.join(tmp, f"pty-setsid.{ext}") for ext in ("jsonl", "ready", "pid"))
def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
    return bool(out) and not out.startswith("Z")
master, slave = pty.openpty()
def set_ctty():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
env = dict(os.environ, OCTO_SIG_READY=ready, OCTO_SLEEP_PID=pidfile)
proc = subprocess.Popen(
    ["bash", runner, "--suite=unit/test-n-late-setsid.sh", "--report-jsonl", report],
    stdin=slave, stdout=slave, stderr=slave, env=env, preexec_fn=set_ctty, close_fds=True,
)
os.close(slave)
try:
    deadline = time.monotonic() + 15
    while not os.path.exists(ready):
        assert time.monotonic() < deadline and proc.poll() is None, "fixture never started"
        time.sleep(0.05)
    os.kill(proc.pid, signal.SIGTERM)
    rc = proc.wait(timeout=15)
finally:
    os.close(master)
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGKILL)
assert rc == 143, rc
(row,) = [json.loads(line) for line in open(report)]
assert row["status"] == "interrupted" and row["exit_code"] != 0, row
assert os.path.exists(pidfile), "TERM handler did not record late setsid sleeper"
sleeper = int(open(pidfile).read().strip())
deadline = time.monotonic() + 2
while pid_alive(sleeper):
    if time.monotonic() > deadline:
        os.kill(sleeper, signal.SIGKILL)
        raise AssertionError(f"PTY late setsid sleeper {sleeper} survived")
    time.sleep(0.05)
PY
then
    test_pass
else
    test_fail "controlling-terminal cancellation left a late setsid sleeper running"
fi

test_case "suites retain SIGINT and SIGPIPE handling inside the runner"
int_rc=0; pipe_rc=0
clean bash "$XTREE/run-all-tests.sh" --suite=unit/test-o-sigint-trap.sh >/dev/null 2>&1 || int_rc=$?
clean bash "$XTREE/run-all-tests.sh" --suite=unit/test-p-sigpipe-trap.sh >/dev/null 2>&1 || pipe_rc=$?
if [[ "$int_rc" -eq 0 && "$pipe_rc" -eq 0 ]]; then
    test_pass
else
    test_fail "suite signal traps failed (int_rc=$int_rc pipe_rc=$pipe_rc)"
fi

test_case "run-ci-step timeout still yields an interruption record"
ci_rc=0
clean python3 "$CI_STEP" --timeout 3 --log "$TEST_TMP_DIR/ci-log/step.log" -- \
    bash "$XTREE/run-all-tests.sh" --suite=unit/test-d-hang.sh \
    --report-jsonl "$TEST_TMP_DIR/ci.jsonl" >/dev/null 2>&1 || ci_rc=$?
if [[ "$ci_rc" -eq 124 ]] && python3 - "$TEST_TMP_DIR/ci.jsonl" <<'PY'
import json, sys
(row,) = [json.loads(line) for line in open(sys.argv[1])]
assert row["suite_id"] == "unit/test-d-hang.sh" and row["status"] == "interrupted", row
assert row["exit_code"] != 0 and row["last_started_case"] == "delta hangs", row
PY
then
    test_pass
else
    test_fail "rc=$ci_rc report: $(cat "$TEST_TMP_DIR/ci.jsonl" 2>/dev/null)"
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

test_case "Node suites report cases and stop on SIGINT and SIGTERM without leaks"
NODE_TREE="$TEST_TMP_DIR/node/tests"
make_tree "$NODE_TREE"
cp "$PROJECT_ROOT/tests/helpers/node-case-reporter.mjs" "$NODE_TREE/helpers/"
cat > "$NODE_TREE/unit/a-hang.test.mjs" <<'EOF'
import assert from 'node:assert/strict';
import { mkdtempSync, renameSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, test } from 'node:test';

function hang() {
    assert.equal(process.env.TMP, tmpdir());
    assert.equal(process.env.TEMP, tmpdir());
    const temp = mkdtempSync(join(tmpdir(), 'octopus-node-'));
    const ready = process.env.FIXTURE_READY;
    writeFileSync(ready + '.pending', JSON.stringify({ pids: [process.pid, process.ppid], temp }));
    renameSync(ready + '.pending', ready);
    return new Promise(() => setTimeout(() => {}, 30000));
}

if (process.env.FIXTURE_HANG_SECOND === 'yes') {
    test('first Node case', () => {});
    describe('outer', () => {
        describe('inner', () => {
            test('second Node case', hang);
        });
    });
} else {
    test('first Node case', hang);
    test('queued Node case', () => assert.fail('queued case ran'));
}
EOF
cat > "$NODE_TREE/unit/z-pass.test.mjs" <<'EOF'
import test from 'node:test';
import { writeFileSync } from 'node:fs';
test('passing Node case', () => {
    writeFileSync(process.env.FIXTURE_NEXT, 'ran');
});
EOF
if clean python3 - "$NODE_TREE" <<'PYTEST'
import json, os, pathlib, signal, subprocess, sys, time

tree = pathlib.Path(sys.argv[1])
root = tree.parent
runner = ["bash", str(tree / "run-all-tests.sh")]
ids = ["unit/a-hang.test.mjs", "unit/z-pass.test.mjs"]
inventory = lambda *args: json.loads(subprocess.check_output(
    runner + ["--unit", "--inventory-json", *args], text=True))
assert [row["suite_id"] for row in inventory()] == ids
assert [row["suite_id"] for lane in (1, 2)
        for row in inventory(f"--shard={lane}/2")] == ids
assert [row["suite_id"] for row in inventory("--exclude=" + ids[0])] == ids[1:]

tmpdir = root / "tmp"
tmpdir.mkdir()
next_case = root / "next"
env = dict(os.environ, TMPDIR=str(tmpdir), FIXTURE_NEXT=str(next_case))
report = root / "pass.jsonl"
subprocess.run(runner + ["--suite=" + ids[1], f"--report-jsonl={report}"],
               env=env, check=True, stdout=subprocess.DEVNULL, timeout=15)
row = json.loads(report.read_text())
assert (row["suite_id"], row["status"], row["exit_code"]) == (ids[1], "pass", 0), row
assert row["duration_ms"] >= 0, row
case = json.loads(pathlib.Path(row["cases_jsonl"]).read_text())
assert case["case_name"] == "passing Node case" and case["status"] == "pass", case
assert case["duration_ms"] >= 0, case
next_case.unlink()

def cancel(sent, hang_second):
    ready = root / f"ready-{sent}-{hang_second}"
    report = root / f"interrupt-{sent}-{hang_second}.jsonl"
    expected = "second Node case" if hang_second else "first Node case"
    case_dir = pathlib.Path(str(report) + ".cases")
    proc = subprocess.Popen(runner + ["--unit", f"--report-jsonl={report}"],
                            env=dict(env, FIXTURE_READY=str(ready),
                                     FIXTURE_HANG_SECOND="yes" if hang_second else "no"),
                            stdout=subprocess.DEVNULL, start_new_session=True)
    node_pids = []
    try:
        deadline = time.monotonic() + 10
        while not ready.exists():
            assert proc.poll() is None and time.monotonic() < deadline, sent
            time.sleep(0.02)
        state = json.loads(ready.read_text())
        node_pids = state["pids"]
        temp = pathlib.Path(state["temp"])
        assert temp.is_dir(), state

        # Readiness comes from the worker. Give its dequeue event time to
        # reach the reporter process before cancelling.
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            if any(p.read_text().strip() == json.dumps(expected) for p in case_dir.glob("*.last")):
                break
            time.sleep(0.01)

        proc.send_signal(sent)
        started = time.monotonic()
        rc = proc.wait(timeout=8)
        elapsed = time.monotonic() - started
        assert rc == -sent, (sent, rc)
        assert not next_case.exists(), sent
        row = json.loads(report.read_text())
        assert row["suite_id"] == ids[0] and row["status"] == "interrupted", row
        assert row["exit_code"] == 128 + sent and row["duration_ms"] > 0, row
        assert row["last_started_case"] == expected, row
        for pid in node_pids[:]:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                node_pids.remove(pid)
            else:
                raise AssertionError(f"orphaned Node process {pid}")
        assert not temp.exists() and not list(tmpdir.iterdir()), list(tmpdir.iterdir())
        assert temp.parents[2] == tmpdir and temp.parents[1].name.startswith("octo-runner."), temp
        if hang_second:
            cases = [json.loads(line)["case_name"] for line in pathlib.Path(row["cases_jsonl"]).read_text().splitlines()]
            assert cases == ["first Node case"], cases
        else:
            assert not list(case_dir.iterdir())
        print(f"Node suite {sent.name}: {elapsed:.3f}s, last case {expected!r}, zero leaked workers or temp files")
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        for pid in node_pids:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

for sent in (signal.SIGINT, signal.SIGTERM):
    for hang_second in (False, True):
        cancel(sent, hang_second)
PYTEST
then
    test_pass
else
    test_fail "Node runner discovery, timing, or cancellation differed"
fi

test_case "Both Node launchers run failing cases despite ambient Node settings"
cp "$PROJECT_ROOT/tests/helpers/run-node-tests.mjs" "$NODE_TREE/helpers/"
cat > "$NODE_TREE/unit/fail.test.mjs" <<'EOF'
import test from 'node:test';
test('fixture fails', () => { throw new Error('intentional Node failure'); });
EOF
if clean python3 - "$NODE_TREE" <<'PYTEST'
import os, pathlib, subprocess, sys

tree = pathlib.Path(sys.argv[1])
runner = ["bash", str(tree / "run-all-tests.sh"), "--suite=unit/fail.test.mjs"]
helper = str(tree / "helpers/run-node-tests.mjs")
direct = ["node", helper, "fail.test.mjs"]
settings = (
    ("NODE_TEST_CONTEXT", "child-v8"),
    ("NODE_OPTIONS", "--test-name-pattern=zzz"),
    ("NODE_OPTIONS", "--test-only"),
    ("NODE_OPTIONS", "--test-skip-pattern=fails"),
    ("NODE_OPTIONS", "--import=data:text/javascript,process.exit(0)"),
)
clean_env = {key: value for key, value in os.environ.items()
             if key not in {"NODE_TEST_CONTEXT", "NODE_OPTIONS"}}

def run(command, env):
    return subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=15)

for key, value in settings:
    ambient = dict(clean_env, **{key: value})
    result = run(runner, ambient)
    assert result.returncode == 1 and "intentional Node failure" in result.stdout, (value, result.stdout)
    if key == "NODE_OPTIONS":
        # Node rejects some test flags in NODE_OPTIONS on Node 18 and runs
        # preloads before launcher code. Inject NODE_OPTIONS after startup to
        # exercise scrubbing at the helper's spawn boundary.
        code = """import { pathToFileURL } from 'node:url';
            process.env.NODE_OPTIONS = process.env.FIXTURE_NODE_OPTIONS;
            await import(pathToFileURL(process.argv[1]));"""
        command = ["node", "--input-type=module", "-e", code, *direct[1:]]
        result = run(command, dict(clean_env, FIXTURE_NODE_OPTIONS=value))
    else:
        result = run(direct, ambient)
    assert result.returncode == 1 and "intentional Node failure" in result.stdout, (value, result.stdout)

for arg in ("./tests/unit/fail.test.mjs", r".\tests\unit\fail.test.mjs",
            str((tree / "unit/fail.test.mjs").resolve())):
    result = run(["node", helper, "--list", arg], clean_env)
    assert (result.returncode, result.stdout.strip()) == (0, "unit/fail.test.mjs"), (arg, result.stdout)
for arg in ("unit/../unit/fail.test.mjs", r"..\unit\fail.test.mjs",
            str(tree / "fail.test.mjs"), "unit/nested/fail.test.mjs", "missing.test.mjs"):
    result = run(["node", helper, "--list", arg], clean_env)
    assert result.returncode == 2, (arg, result.stdout)
PYTEST
then
    test_pass
else
    test_fail "Node runner environment isolation or path handling differed"
fi

test_case "Node reporter records sync busy-loop starts and execution-ordered concurrent completions"
cp "$PROJECT_ROOT/tests/helpers/parallel-suite-runner.py" "$NODE_TREE/helpers/"
: > "$NODE_TREE/serial-only-suites.txt"
cat > "$NODE_TREE/unit/busy-sync.test.mjs" <<'EOF'
import { writeFileSync } from 'node:fs';
import test from 'node:test';

test('setup case', () => {});
test('sync busy loop', () => {
    writeFileSync(process.env.OCTO_BUSY_ENTERED, 'yes');
    const end = Date.now() + 10000;
    while (Date.now() < end) {}
});
EOF
cat > "$NODE_TREE/unit/concurrent-complete.test.mjs" <<'EOF'
import { writeFileSync } from 'node:fs';
import test from 'node:test';

test('concurrent group', { concurrency: true }, async (t) => {
    const slow = t.test('slow branch', async () => {
        await new Promise((resolve) => setTimeout(resolve, 10000));
    });
    const fast = t.test('fast branch', () => {
        writeFileSync(process.env.OCTO_FAST_DONE, 'yes');
    });
    await Promise.all([slow, fast]);
});
EOF
if clean python3 - "$NODE_TREE" "${BASH:-bash}" <<'PYTEST'
import json, os, pathlib, signal, subprocess, sys, time

tree = pathlib.Path(sys.argv[1])
bash_bin = sys.argv[2]
runner = str(tree / "run-all-tests.sh")
base_env = {k: v for k, v in os.environ.items() if k not in {"NODE_TEST_CONTEXT", "NODE_OPTIONS"}}

def cancel_and_wait(proc):
    try:
        if proc.poll() is None:
            os.kill(proc.pid, signal.SIGTERM)
        proc.wait(timeout=15)
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait(timeout=5)

for jobs in (1, 2):
    entered = tree / f"busy-entered-{jobs}"
    report = tree / f"busy-{jobs}.jsonl"
    entered.unlink(missing_ok=True)
    report.unlink(missing_ok=True)
    env = dict(base_env, OCTO_BUSY_ENTERED=str(entered))
    proc = subprocess.Popen(
        [bash_bin, runner, f"--jobs={jobs}", "--suite=unit/busy-sync.test.mjs", "--report-jsonl", str(report)],
        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    try:
        deadline = time.monotonic() + 15
        while not entered.exists() and proc.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        assert entered.exists(), f"jobs={jobs}: busy loop never entered"
    finally:
        cancel_and_wait(proc)
    rows = [json.loads(line) for line in report.read_text(encoding="utf-8").splitlines() if line.strip()]
    assert len(rows) == 1 and rows[0]["last_started_case"] == "sync busy loop", (jobs, rows)

    fast_done = tree / f"fast-done-{jobs}"
    conc_report = tree / f"conc-{jobs}.jsonl"
    fast_done.unlink(missing_ok=True)
    conc_report.unlink(missing_ok=True)
    env = dict(base_env, OCTO_FAST_DONE=str(fast_done))
    proc = subprocess.Popen(
        [bash_bin, runner, f"--jobs={jobs}", "--suite=unit/concurrent-complete.test.mjs", "--report-jsonl", str(conc_report)],
        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    try:
        deadline = time.monotonic() + 15
        while not fast_done.exists() and proc.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        assert fast_done.exists(), f"jobs={jobs}: fast branch never completed"
        # Wait briefly for test:complete IPC to flush before cancelling slow branch.
        cases_dir = pathlib.Path(str(conc_report) + ".cases")
        flush_deadline = time.monotonic() + 5
        while time.monotonic() < flush_deadline and proc.poll() is None:
            if cases_dir.is_dir() and any(
                "fast branch" in f.read_text(encoding="utf-8", errors="ignore")
                for f in cases_dir.iterdir()
                if f.is_file() and not f.name.endswith(".last")
            ):
                break
            time.sleep(0.02)
    finally:
        cancel_and_wait(proc)
    rows = [json.loads(line) for line in conc_report.read_text(encoding="utf-8").splitlines() if line.strip()]
    assert len(rows) == 1 and rows[0]["cases_jsonl"], (jobs, rows)
    cases = [json.loads(line) for line in pathlib.Path(rows[0]["cases_jsonl"]).read_text(encoding="utf-8").splitlines() if line.strip()]
    assert any(c["case_name"] == "fast branch" and c["status"] == "pass" for c in cases), (jobs, cases)
PYTEST
then
    test_pass
else
    test_fail "Node reporter missed synchronous busy-loop start or concurrent test:complete case"
fi

test_case "--inventory-json on an empty category prints []"
empty_rc=0
empty_out="$(clean bash "$XTREE/run-all-tests.sh" --live --inventory-json 2>&1)" || empty_rc=$?
if [[ "$empty_rc" -eq 0 ]] && [[ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]))' "$empty_out")" == "[]" ]]; then
    test_pass
else
    test_fail "rc=$empty_rc output: $empty_out"
fi

test_case "framework records case timing and the started case when enabled"
plain="$(clean bash "$TREE/unit/test-b-fail.sh" 2>&1 || true)"
timed="$(clean env "OCTO_CASE_TIMING_FILE=$TEST_TMP_DIR/fw.jsonl" "OCTO_LAST_CASE_FILE=$TEST_TMP_DIR/fw.last" \
    bash "$TREE/unit/test-b-fail.sh" 2>&1 || true)"
if [[ "$(normalize <<< "$plain")" == "$(normalize <<< "$timed")" ]] &&
   [[ "$(cat "$TEST_TMP_DIR/fw.last")" == '"beta broken"' ]] &&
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
mkdir -p "$PY_DIR/pkg"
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
cat > "$PY_DIR/test_two_fail.py" <<'EOF'
import unittest

class TwoFail(unittest.TestCase):
    def test_a(self):
        self.fail("first")

    def test_b(self):
        self.fail("second")
EOF
cat > "$PY_DIR/test_interrupt.py" <<'EOF'
import unittest

class Interrupt(unittest.TestCase):
    def test_stop(self):
        raise KeyboardInterrupt
EOF
cat > "$PY_DIR/test_subtest_interrupt.py" <<'EOF'
import unittest

class SubTestInterrupt(unittest.TestCase):
    def test_skip_then_stop(self):
        with self.subTest("first"):
            self.skipTest("partial skip")
        raise KeyboardInterrupt
EOF
: > "$PY_DIR/pkg/__init__.py"
echo 'VALUE = 7' > "$PY_DIR/pkg/support.py"
cat > "$PY_DIR/pkg/test_pkg.py" <<'EOF'
import unittest
from . import support

class Pkg(unittest.TestCase):
    def test_value(self):
        self.assertEqual(support.VALUE, 7)
EOF
mkdir -p "$PY_DIR/ns/pkg"
: > "$PY_DIR/ns/pkg/__init__.py"
echo 'NS_TOKEN = 88' > "$PY_DIR/ns/support.py"
cat > "$PY_DIR/ns/pkg/test_case.py" <<'EOF'
import unittest
from .. import support

class NsPkg(unittest.TestCase):
    def test_relative(self):
        self.assertEqual(support.NS_TOKEN, 88)
EOF
mkdir -p "$PY_DIR/nested" "$PY_DIR/other" "$PY_DIR/deps"
echo 'ROOT_TOKEN = 42' > "$PY_DIR/root_helper.py"
echo 'ROOT_TOKEN = 999' > "$PY_DIR/other/root_helper.py"
echo 'DEP_TOKEN = 13' > "$PY_DIR/deps/dep_helper.py"
echo 'SIBLING_TOKEN = 77' > "$PY_DIR/nested/sibling_helper.py"
echo 'SHADOW = True' > "$PY_DIR/nested/nested.py"
cat > "$PY_DIR/nested/test_sibling.py" <<'EOF'
import unittest
import sibling_helper

class Sibling(unittest.TestCase):
    def test_sibling_import(self):
        self.assertEqual(sibling_helper.SIBLING_TOKEN, 77)
EOF
cat > "$PY_DIR/nested/test_relative.py" <<'EOF'
import unittest
from .sibling_helper import SIBLING_TOKEN

class RelativeShadow(unittest.TestCase):
    def test_relative_despite_shadow(self):
        self.assertEqual(SIBLING_TOKEN, 77)
EOF
cat > "$PY_DIR/nested/test_from_cwd.py" <<'EOF'
import unittest
import root_helper

class FromCwd(unittest.TestCase):
    def test_root_import(self):
        self.assertEqual(root_helper.ROOT_TOKEN, 42)
EOF
cat > "$PY_DIR/nested/test_safepath.py" <<'EOF'
import unittest
import dep_helper
import root_helper

class SafePath(unittest.TestCase):
    def test_dep_and_cwd_imports(self):
        self.assertEqual((dep_helper.DEP_TOKEN, root_helper.ROOT_TOKEN), (13, 42))
EOF

test_case "python-timing-runner keeps unittest exit codes and writes timing"
green_rc=0; mixed_rc=0; missing_rc=0
clean python3 "$PY_RUNNER" "$PY_DIR/test_green.py" >/dev/null 2>&1 || green_rc=$?
clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/cases.jsonl" "OCTO_LAST_CASE_FILE=$PY_DIR/last" \
    python3 "$PY_RUNNER" "$PY_DIR/test_mixed.py" -v >/dev/null 2>&1 || mixed_rc=$?
clean python3 "$PY_RUNNER" "$PY_DIR/absent.py" >/dev/null 2>&1 || missing_rc=$?
if [[ "$green_rc" -eq 0 && "$mixed_rc" -eq 1 && "$missing_rc" -eq 2 ]] &&
   [[ "$(cat "$PY_DIR/last")" == '"test_mixed.Mixed.'* ]] &&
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

test_case "python-timing-runner honours -f and -v"
ff_rc=0
ff_out="$(clean python3 "$PY_RUNNER" "$PY_DIR/test_two_fail.py" -fv 2>&1)" || ff_rc=$?
if [[ "$ff_rc" -eq 1 && "$ff_out" == *"test_a ("*") ... FAIL"* && "$ff_out" == *"Ran 1 test"* && "$ff_out" != *test_b* ]]; then
    test_pass
else
    test_fail "rc=$ff_rc output: $ff_out"
fi

test_case "python-timing-runner never records an interrupted test as pass"
clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/int.jsonl" \
    python3 -c 'import subprocess, sys; subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' \
    python3 "$PY_RUNNER" "$PY_DIR/test_interrupt.py"
if python3 - "$PY_DIR/int.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [(r["case_name"], r["status"]) for r in rows] == [
    ("test_interrupt.Interrupt.test_stop", "interrupted")], rows
PY
then
    test_pass
else
    test_fail "interrupted test record: $(cat "$PY_DIR/int.jsonl" 2>/dev/null)"
fi

test_case "python-timing-runner marks KeyboardInterrupt after a skipped subTest as interrupted"
clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/subint.jsonl" \
    python3 -c 'import subprocess, sys; subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' \
    python3 "$PY_RUNNER" "$PY_DIR/test_subtest_interrupt.py"
if python3 - "$PY_DIR/subint.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [(r["case_name"], r["status"]) for r in rows] == [
    ("test_subtest_interrupt.SubTestInterrupt.test_skip_then_stop", "interrupted")], rows
PY
then
    test_pass
else
    test_fail "subTest interrupt record: $(cat "$PY_DIR/subint.jsonl" 2>/dev/null)"
fi

test_case "python-timing-runner supports package-relative, namespace, sibling, and cwd imports"
pkg_rc=0; ns_rc=0; sib_rc=0; rel_rc=0; cwd_rc=0; pp_rc=0; sp_rc=0
clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/pkg.jsonl" \
    python3 "$PY_RUNNER" "$PY_DIR/pkg/test_pkg.py" >/dev/null 2>&1 || pkg_rc=$?
(cd "$PY_DIR" && clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/ns.jsonl" \
    python3 "$PY_RUNNER" "ns/pkg/test_case.py" >/dev/null 2>&1) || ns_rc=$?
(cd "$PY_DIR" && clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/sib.jsonl" \
    python3 "$PY_RUNNER" "nested/test_sibling.py" >/dev/null 2>&1) || sib_rc=$?
(cd "$PY_DIR" && clean env "OCTO_CASE_TIMING_FILE=$PY_DIR/rel.jsonl" \
    python3 "$PY_RUNNER" "nested/test_relative.py" >/dev/null 2>&1) || rel_rc=$?
(cd "$PY_DIR" && clean env -u PYTHONPATH "OCTO_CASE_TIMING_FILE=$PY_DIR/cwd.jsonl" \
    python3 "$PY_RUNNER" "nested/test_from_cwd.py" >/dev/null 2>&1) || cwd_rc=$?
(cd "$PY_DIR" && clean env "PYTHONPATH=$PY_DIR/other:$PY_DIR" "OCTO_CASE_TIMING_FILE=$PY_DIR/pp.jsonl" \
    python3 "$PY_RUNNER" "nested/test_from_cwd.py" >/dev/null 2>&1) || pp_rc=$?
(cd "$PY_DIR" && clean env "PYTHONSAFEPATH=1" "PYTHONPATH=$PY_DIR/deps:$PY_DIR" "OCTO_CASE_TIMING_FILE=$PY_DIR/sp.jsonl" \
    python3 "$PY_RUNNER" "nested/test_safepath.py" >/dev/null 2>&1) || sp_rc=$?
if [[ "$pkg_rc" -eq 0 && "$ns_rc" -eq 0 && "$sib_rc" -eq 0 && "$rel_rc" -eq 0 && "$cwd_rc" -eq 0 && "$pp_rc" -eq 0 && "$sp_rc" -eq 0 ]] &&
   python3 - "$PY_DIR/pkg.jsonl" "$PY_DIR/ns.jsonl" "$PY_DIR/sib.jsonl" "$PY_DIR/rel.jsonl" "$PY_DIR/cwd.jsonl" "$PY_DIR/pp.jsonl" "$PY_DIR/sp.jsonl" <<'PY'
import json, sys
rows1 = [json.loads(line) for line in open(sys.argv[1])]
rows_ns = [json.loads(line) for line in open(sys.argv[2])]
rows_sib = [json.loads(line) for line in open(sys.argv[3])]
rows_rel = [json.loads(line) for line in open(sys.argv[4])]
rows2 = [json.loads(line) for line in open(sys.argv[5])]
rows3 = [json.loads(line) for line in open(sys.argv[6])]
rows4 = [json.loads(line) for line in open(sys.argv[7])]
assert [(r["case_name"], r["status"]) for r in rows1] == [("pkg.test_pkg.Pkg.test_value", "pass")], rows1
assert [(r["case_name"], r["status"]) for r in rows_ns] == [("ns.pkg.test_case.NsPkg.test_relative", "pass")], rows_ns
assert [(r["case_name"], r["status"]) for r in rows_sib] == [("nested.test_sibling.Sibling.test_sibling_import", "pass")], rows_sib
assert [(r["case_name"], r["status"]) for r in rows_rel] == [("nested.test_relative.RelativeShadow.test_relative_despite_shadow", "pass")], rows_rel
assert [(r["case_name"], r["status"]) for r in rows2] == [("nested.test_from_cwd.FromCwd.test_root_import", "pass")], rows2
assert [(r["case_name"], r["status"]) for r in rows3] == [("nested.test_from_cwd.FromCwd.test_root_import", "pass")], rows3
assert [(r["case_name"], r["status"]) for r in rows4] == [("nested.test_safepath.SafePath.test_dep_and_cwd_imports", "pass")], rows4
PY
then
    test_pass
else
    test_fail "package/ns/sib/rel/cwd/safepath test pkg_rc=$pkg_rc ns_rc=$ns_rc sib_rc=$sib_rc rel_rc=$rel_rc cwd_rc=$cwd_rc pp_rc=$pp_rc sp_rc=$sp_rc"
fi

test_case "python and shell markers reject directory OCTO_LAST_CASE_FILE without leaking temp files"
dir_marker_root="$PY_DIR/dir-marker"
mkdir -p "$dir_marker_root/target" "$dir_marker_root/sh-target"
dir_marker_rc=0
clean env "OCTO_LAST_CASE_FILE=$dir_marker_root/target" \
    python3 "$PY_RUNNER" "$PY_DIR/test_green.py" >/dev/null 2>&1 || dir_marker_rc=$?
sh_marker_rc=0
clean env "OCTO_LAST_CASE_FILE=$dir_marker_root/sh-target" \
    bash "$TREE/unit/test-a-pass.sh" >/dev/null 2>&1 || sh_marker_rc=$?
marker_entries="$(find "$dir_marker_root" -mindepth 1 | LC_ALL=C sort)"
expected_entries="$(printf '%s\n%s' "$dir_marker_root/sh-target" "$dir_marker_root/target")"
if [[ "$dir_marker_rc" -eq 0 && "$sh_marker_rc" -eq 0 && "$marker_entries" == "$expected_entries" ]]; then
    test_pass
else
    test_fail "py_rc=$dir_marker_rc sh_rc=$sh_marker_rc entries=[$marker_entries]"
fi

test_case "invalid UTF-8 case names sanitize while non-UTF-8 paths fail closed"
UTF8_TREE="$TEST_TMP_DIR/utf8-tree"
make_tree "$UTF8_TREE"
UTF8_REPORT="$TEST_TMP_DIR/utf8-report.jsonl"
utf8_suite="$UTF8_TREE/unit/test-bad-utf8.sh"
cat > "$utf8_suite" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../helpers/test-framework.sh"
test_suite "Invalid UTF-8 suite"
test_case $'bad\xffcase café\xc2\x85'
test_fail "boom"
test_summary
EOF
chmod +x "$utf8_suite"
utf8_rc=0
clean bash "$UTF8_TREE/run-all-tests.sh" --unit --report-jsonl "$UTF8_REPORT" >/dev/null 2>&1 || utf8_rc=$?
# Non-UTF-8 --report-jsonl path must fail closed (exit 2) without creating output.
bad_rep_path="$TEST_TMP_DIR/report-"$'\xff'".jsonl"
bad_rep_rc=0
clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$bad_rep_path" >/dev/null 2>&1 || bad_rep_rc=$?
# When the filesystem allows non-UTF-8 filenames (Linux), both --inventory-json and
# --report-jsonl must reject them with exit 2 instead of emitting mangled paths.
bad_path_ok=true
RAW_TREE="$TEST_TMP_DIR/raw-utf8-tree"
make_tree "$RAW_TREE"
raw_suite="$RAW_TREE/unit/test-bad"$'\xff'"-path.sh"
if { : > "$raw_suite"; } 2>/dev/null; then
    chmod +x "$raw_suite"
    inv_bad_rc=0; rep_bad_rc=0
    clean bash "$RAW_TREE/run-all-tests.sh" --unit --inventory-json >/dev/null 2>&1 || inv_bad_rc=$?
    clean bash "$RAW_TREE/run-all-tests.sh" --unit --report-jsonl "$TEST_TMP_DIR/raw-rep.jsonl" >/dev/null 2>&1 || rep_bad_rc=$?
    [[ "$inv_bad_rc" -eq 2 && "$rep_bad_rc" -eq 2 && ! -e "$TEST_TMP_DIR/raw-rep.jsonl" ]] || bad_path_ok=false
fi
if [[ "$utf8_rc" -eq 1 && "$bad_rep_rc" -eq 2 && ! -e "$bad_rep_path" && "$bad_path_ok" == true ]] &&
   python3 - "$UTF8_REPORT" <<'PY'
import json, sys
raw = open(sys.argv[1], "rb").read()
text = raw.decode("utf-8")
row = json.loads(text.strip())
assert row["status"] == "fail", row
assert row["last_started_case"] == "bad\ufffdcase caf\u00e9\u0085", repr(row["last_started_case"])
cases_raw = open(row["cases_jsonl"], "rb").read().decode("utf-8")
case_row = json.loads(cases_raw.strip())
assert case_row["case_name"] == "bad\ufffdcase caf\u00e9\u0085", repr(case_row["case_name"])
PY
then
    test_pass
else
    test_fail "utf8_rc=$utf8_rc bad_rep_rc=$bad_rep_rc bad_path_ok=$bad_path_ok report=$(cat "$UTF8_REPORT" 2>/dev/null)"
fi

test_case "failing or slow ps during cancellation still kills isolated suite and writes record"
PS_FAIL_BIN="$TEST_TMP_DIR/ps-fail-bin"
PS_SLOW_BIN="$TEST_TMP_DIR/ps-slow-bin"
mkdir -p "$PS_FAIL_BIN" "$PS_SLOW_BIN"
cat > "$PS_FAIL_BIN/ps" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$PS_SLOW_BIN/ps" <<'EOF'
#!/usr/bin/env bash
sleep 5
EOF
chmod +x "$PS_FAIL_BIN/ps" "$PS_SLOW_BIN/ps"
PS_TREE="$TEST_TMP_DIR/ps-tree"
make_tree "$PS_TREE"
PS_READY="$TEST_TMP_DIR/ps-ready"
PS_PID_FILE="$TEST_TMP_DIR/ps-sleeper.pid"
fixture "$PS_TREE" test-stall-ps.sh <<EOF
test_case "stalled under bad ps"
sleep 30 &
echo \$! > "$PS_PID_FILE"
: > "$PS_READY"
wait
EOF
PS_FAIL_REPORT="$TEST_TMP_DIR/ps-fail.jsonl"
PS_SLOW_REPORT="$TEST_TMP_DIR/ps-slow.jsonl"
PS_SLOW_LOG="$TEST_TMP_DIR/ps-slow-log/step.log"
if clean python3 - "$PS_TREE/run-all-tests.sh" "$CI_STEP" "$PS_FAIL_BIN" "$PS_SLOW_BIN" \
    "$PS_READY" "$PS_PID_FILE" "$PS_FAIL_REPORT" "$PS_SLOW_REPORT" "$PS_SLOW_LOG" <<'PY'
import json, os, signal, subprocess, sys, time

runner, ci_step, fail_bin, slow_bin, ready, pid_file, fail_rep, slow_rep, slow_log = sys.argv[1:]

def assert_dead(pid_path, label):
    assert os.path.exists(pid_path), f"{label}: sleeper pid file missing"
    pid = int(open(pid_path).read().strip())
    deadline = time.monotonic() + 2.0
    while True:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        st = subprocess.run(["/bin/ps", "-o", "stat=", "-p", str(pid)],
                            capture_output=True, text=True, check=False).stdout.strip()
        if not st or st.startswith("Z"):
            return
        if time.monotonic() > deadline:
            os.kill(pid, signal.SIGKILL)
            raise AssertionError(f"{label}: sleeper {pid} survived cancellation")
        time.sleep(0.05)

def cleanup_fixture(proc_obj, pid_path):
    if os.path.exists(pid_path):
        try:
            spid = int(open(pid_path).read().strip())
            os.kill(spid, signal.SIGKILL)
        except (OSError, ValueError):
            pass
    if proc_obj is not None:
        if proc_obj.poll() is None:
            try:
                os.killpg(proc_obj.pid, signal.SIGKILL)
            except OSError:
                try:
                    proc_obj.kill()
                except OSError:
                    pass
        try:
            proc_obj.wait(timeout=5)
        except Exception:
            pass

# Case 1: failing ps in a non-PTY isolated session preserves exit 143, kills sleeper, writes record
for p in (ready, pid_file, fail_rep):
    if os.path.exists(p):
        os.unlink(p)
env1 = os.environ.copy()
env1["PATH"] = f"{fail_bin}:{env1.get('PATH', '')}"
proc = None
try:
    proc = subprocess.Popen(
        ["bash", runner, "--unit", "--report-jsonl", fail_rep],
        env=env1, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + 5.0
    while not os.path.exists(ready):
        assert time.monotonic() < deadline, "case 1 fixture never became ready"
        time.sleep(0.02)
    os.kill(proc.pid, signal.SIGTERM)
    rc1 = proc.wait(timeout=5)
    assert rc1 == 143, f"case 1 expected rc=143, got {rc1}"
    assert_dead(pid_file, "case 1 (failing ps)")
finally:
    cleanup_fixture(proc, pid_file)

# Case 2: slow ps (sleep 5) under run-ci-step.py 2s timeout (0.5s SIGKILL grace)
for p in (ready, pid_file, slow_rep):
    if os.path.exists(p):
        os.unlink(p)
env2 = os.environ.copy()
env2["PATH"] = f"{slow_bin}:{env2.get('PATH', '')}"
res2 = subprocess.run(
    [sys.executable, ci_step, "--timeout", "2", "--log", slow_log, "--",
     "bash", runner, "--unit", "--report-jsonl", slow_rep],
    env=env2, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    timeout=10, check=False,
)
assert res2.returncode == 124, f"case 2 expected rc=124, got {res2.returncode}"
assert_dead(pid_file, "case 2 (slow ps)")

# Case 3: controlling-terminal foreground suite under slow ps still terminates sleeper
import pty, select
tty_rep = fail_rep + ".tty"
for p in (ready, pid_file, tty_rep):
    if os.path.exists(p):
        os.unlink(p)
master_fd, slave_fd = pty.openpty()
def _drain_pty(fd):
    while True:
        r, _, _ = select.select([fd], [], [], 0)
        if not r:
            break
        try:
            if not os.read(fd, 4096):
                break
        except OSError:
            break
proc3 = None
try:
    env3 = os.environ.copy()
    env3["PATH"] = f"{slow_bin}:{env3.get('PATH', '')}"
    def _set_ctty():
        os.setsid()
        import fcntl, termios
        fcntl.ioctl(slave_fd, termios.TIOCSCTTY, 0)
    proc3 = subprocess.Popen(
        ["bash", runner, "--unit", "--report-jsonl", tty_rep],
        env=env3, stdin=slave_fd, stdout=slave_fd, stderr=slave_fd,
        preexec_fn=_set_ctty,
    )
    os.close(slave_fd)
    slave_fd = -1
    deadline = time.monotonic() + 5.0
    while not os.path.exists(ready):
        _drain_pty(master_fd)
        assert time.monotonic() < deadline, "case 3 fixture never became ready"
        time.sleep(0.02)
    os.kill(proc3.pid, signal.SIGTERM)
    wait_deadline = time.monotonic() + 5.0
    while proc3.poll() is None:
        _drain_pty(master_fd)
        assert time.monotonic() < wait_deadline, "case 3 runner did not exit after SIGTERM"
        time.sleep(0.02)
    rc3 = proc3.returncode
    assert rc3 == 143, f"case 3 expected rc=143, got {rc3}"
    assert_dead(pid_file, "case 3 (controlling-tty slow ps)")
finally:
    cleanup_fixture(proc3, pid_file)
    if slave_fd >= 0:
        os.close(slave_fd)
    os.close(master_fd)

for label, path in (("fail_ps", fail_rep), ("slow_ps", slow_rep), ("tty_slow_ps", tty_rep)):
    rows = [json.loads(line) for line in open(path)]
    assert len(rows) == 1, (label, rows)
    assert rows[0]["status"] == "interrupted", (label, rows)
    assert rows[0]["last_started_case"] == "stalled under bad ps", (label, rows)
PY
then
    test_pass
else
    test_fail "failing/slow ps check failed (fail_rep=$(cat "$PS_FAIL_REPORT" 2>/dev/null) slow_rep=$(cat "$PS_SLOW_REPORT" 2>/dev/null))"
fi

test_case "report write failure preserves suite accounting and cancellation signal status"
WF_TREE="$TEST_TMP_DIR/wf-tree"
make_tree "$WF_TREE"
fixture "$WF_TREE" test-1-pass.sh <<'EOF'
test_case "first ok"
test_pass
test_summary
EOF
fixture "$WF_TREE" test-2-pass.sh <<'EOF'
test_case "second ok"
test_pass
test_summary
EOF
WF_REPORT="$TEST_TMP_DIR/wf-report.jsonl"
wf_rc=0
wf_out="$(clean bash -c 'ulimit -f 0; exec bash "$1" --unit --report-jsonl "$2"' _ "$WF_TREE/run-all-tests.sh" "$WF_REPORT" 2>&1)" || wf_rc=$?
# Also verify interrupted suite under ulimit -f 0 retains exit 143
WF_INT_TREE="$TEST_TMP_DIR/wf-int-tree"
make_tree "$WF_INT_TREE"
WF_READY="$TEST_TMP_DIR/wf-ready"
fixture "$WF_INT_TREE" test-wait.sh <<EOF
test_case "wait under fsize 0"
: > "$WF_READY"
sleep 20
EOF
WF_INT_REPORT="$TEST_TMP_DIR/wf-int.jsonl"
wf_int_rc=0
if clean python3 - "$WF_INT_TREE/run-all-tests.sh" "$WF_READY" "$WF_INT_REPORT" <<'PY'
import os, signal, subprocess, sys, time
runner, ready, report = sys.argv[1:]
proc = subprocess.Popen(
    ["bash", "-c", 'ulimit -f 0; exec bash "$1" --unit --report-jsonl "$2"', "_", runner, report],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    text=True, start_new_session=True,
)
deadline = time.monotonic() + 5.0
while not os.path.exists(ready):
    assert time.monotonic() < deadline, "wf_int fixture never became ready"
    time.sleep(0.02)
os.kill(proc.pid, signal.SIGTERM)
_, err_text = proc.communicate(timeout=5)
assert proc.returncode == 143, f"expected 143, got {proc.returncode}"
assert "failed to append suite record" in err_text, repr(err_text)
PY
then
    wf_int_rc=143
fi
if [[ "$wf_rc" -eq 2 && "$wf_out" == *"PASS: unit/test-1-pass.sh"* && "$wf_out" == *"PASS: unit/test-2-pass.sh"* && "$wf_out" == *"incomplete"* && "$wf_int_rc" -eq 143 ]]; then
    # Verify short write under RLIMIT_FSIZE rolls back partial bytes so a subsequent
    # append never glues a new record onto an unterminated JSON fragment. Use a
    # 16 KiB limit via resource.setrlimit (above APFS/Apple Silicon 16 KiB page
    # size and independent of Bash 3.2 vs 5 ulimit -f block units).
    SW_REPORT="$TEST_TMP_DIR/short-write.jsonl"
    SW_TREE="$TEST_TMP_DIR/sw-tree"
    make_tree "$SW_TREE"
    python3 -c 'import json, sys; open(sys.argv[1], "w").write(json.dumps({"seed": "a" * 16180}) + "\n")' "$SW_REPORT"
    sw_seed_size="$(wc -c < "$SW_REPORT" | tr -d '[:space:]')"
    long_name="test-$(printf 'x%.0s' $(seq 1 180)).sh"
    fixture "$SW_TREE" "$long_name" <<'EOF'
test_case "long name"
test_pass
test_summary
EOF
    sw_rc=0
    clean python3 -c '
import os, resource, sys
resource.setrlimit(resource.RLIMIT_FSIZE, (16384, 16384))
os.execvp("bash", ["bash", sys.argv[1], "--unit", "--report-jsonl", sys.argv[2]])
' "$SW_TREE/run-all-tests.sh" "$SW_REPORT" >/dev/null 2>&1 || sw_rc=$?
    # Also verify preflight rejects a pre-existing file with an unterminated trailing line.
    PARTIAL_REPORT="$TEST_TMP_DIR/partial.jsonl"
    printf '{"partial":true' > "$PARTIAL_REPORT"
    partial_rc=0
    clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$PARTIAL_REPORT" >/dev/null 2>&1 || partial_rc=$?
    if [[ "$sw_rc" -eq 2 && "$partial_rc" -eq 2 ]] && python3 - "$SW_REPORT" "$sw_seed_size" <<'PY'
import json, sys
data = open(sys.argv[1], "rb").read()
assert len(data) == int(sys.argv[2]), (len(data), int(sys.argv[2]))
assert data.endswith(b"\n"), repr(data[-40:])
rows = [json.loads(line) for line in data.decode("utf-8").splitlines()]
assert len(rows) == 1 and "seed" in rows[0], rows
PY
    then
        test_pass
    else
        test_fail "short-write/partial check failed sw_rc=$sw_rc partial_rc=$partial_rc bytes=$(wc -c < "$SW_REPORT" 2>/dev/null)"
    fi
else
    test_fail "wf_rc=$wf_rc wf_int_rc=$wf_int_rc out=$wf_out"
fi

test_case "unknown flags, FIFO targets, and missing report paths fail closed"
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
FIFO_REPORT="$TEST_TMP_DIR/report.fifo"
mkfifo "$FIFO_REPORT"
fifo_res="$(clean python3 - "$TREE/run-all-tests.sh" "$FIFO_REPORT" <<'PY'
import subprocess, sys
try:
    proc = subprocess.run(
        ["bash", sys.argv[1], "--unit", "--report-jsonl", sys.argv[2]],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3, check=False,
    )
    print(proc.returncode)
except subprocess.TimeoutExpired:
    print("timeout")
PY
)"
[[ "$fifo_res" == "2" ]] || bad="$bad [fifo -> $fifo_res]"
expect_rc2 --unit --report-jsonl "$TEST_TMP_DIR"
clean bash "$TREE/run-all-tests.sh" --unit --report-jsonl "$TEST_TMP_DIR/list.jsonl" --list >/dev/null 2>&1 || bad="$bad [--list failed]"
[[ ! -e "$TEST_TMP_DIR/list.jsonl" ]] || bad="$bad [--list wrote a report]"
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "fail-closed checks broke:$bad"
fi

test_case "perl flock fallback shares locks with python3 and no-flock environments fail closed"
LOCK_REPORT="$TEST_TMP_DIR/lock-tier.jsonl"
NO_FLOCK_REPORT="$TEST_TMP_DIR/no-flock.jsonl"
NO_PY_BIN="$TEST_TMP_DIR/no-py-bin"
NO_LOCK_BIN="$TEST_TMP_DIR/no-lock-bin"
if clean python3 - "$TREE/run-all-tests.sh" "$LOCK_REPORT" "$NO_FLOCK_REPORT" "$NO_PY_BIN" "$NO_LOCK_BIN" <<'PY'
import fcntl, json, os, shutil, subprocess, sys

runner, lock_report, no_flock_report, no_py_bin, no_lock_bin = sys.argv[1:]
os.makedirs(no_py_bin, exist_ok=True)
os.makedirs(no_lock_bin, exist_ok=True)

excluded = {"python3", "perl", "flock"}
for src_dir in os.environ.get("PATH", "").split(os.pathsep):
    if not src_dir:
        continue
    abs_dir = os.path.abspath(src_dir)
    if not os.path.isdir(abs_dir):
        continue
    try:
        entries = os.listdir(abs_dir)
    except OSError:
        continue
    for name in entries:
        if name in excluded or name.startswith("python3."):
            continue
        src = os.path.join(abs_dir, name)
        if not (os.path.isfile(src) and os.access(src, os.X_OK)):
            continue
        for dst_dir in (no_py_bin, no_lock_bin):
            dst = os.path.join(dst_dir, name)
            if not os.path.lexists(dst):
                os.symlink(src, dst)

# 1. Without python3, perl, or flock(1), --report-jsonl fails closed with exit 2,
#    names the supported lock helpers, and creates no directory lock.
env_no_lock = dict(os.environ, PATH=no_lock_bin)
proc2 = subprocess.run(
    ["bash", runner, "--unit", "--report-jsonl", no_flock_report],
    env=env_no_lock, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=10, check=False,
)
assert proc2.returncode == 2, f"expected no-flock fail-closed rc=2, got {proc2.returncode}"
for helper in ("python3", "perl", "flock"):
    assert helper in proc2.stderr, f"missing helper {helper!r} in stderr: {proc2.stderr!r}"
assert not os.path.exists(no_flock_report + ".lock"), "unexpected mkdir lock dir"

# 2. When Perl is available (always required in CI), verify Perl flock(2) fallback
#    interoperates with python3 locks without python3 or flock(1) on PATH.
perl_path = shutil.which("perl")
if os.environ.get("CI"):
    assert perl_path, "perl must exist in CI environment"
if perl_path:
    perl_abs = os.path.abspath(perl_path)
    perl_dst = os.path.join(no_py_bin, "perl")
    if not os.path.lexists(perl_dst):
        os.symlink(perl_abs, perl_dst)

    open(lock_report, "wb").close()
    fd = os.open(lock_report, os.O_RDWR | os.O_APPEND)
    fcntl.flock(fd, fcntl.LOCK_EX)
    try:
        env_no_py = dict(os.environ, PATH=no_py_bin)
        proc = subprocess.run(
            ["bash", runner, "--unit", "--report-jsonl", lock_report],
            env=env_no_py, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False,
        )
        assert proc.returncode == 2, f"expected contended perl validate rc=2, got {proc.returncode}"
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)

    env_no_py = dict(os.environ, PATH=no_py_bin)
    proc = subprocess.run(
        ["bash", runner, "--unit", "--report-jsonl", lock_report],
        env=env_no_py, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15, check=False,
    )
    assert proc.returncode == 1, f"expected fixture suite failure rc=1 under perl lock, got {proc.returncode}"
    rows = [json.loads(line) for line in open(lock_report, encoding="utf-8") if line.strip()]
    assert len(rows) == 3, rows
    assert not os.path.exists(lock_report + ".lock"), "unexpected mkdir lock dir"
PY
then
    test_pass
else
    test_fail "perl flock fallback or no-flock fail-closed check failed"
fi

test_case "slow ps scan does not stall normal suite completion"
PS_PASS_TREE="$TEST_TMP_DIR/ps-pass-tree"
# This ps outlasts the limit below, so only a run that waits for it can time out.
PS_STALL_BIN="$TEST_TMP_DIR/ps-stall-bin"
mkdir -p "$PS_STALL_BIN"
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$PS_STALL_BIN/ps"
chmod +x "$PS_STALL_BIN/ps"
make_tree "$PS_PASS_TREE"
fixture "$PS_PASS_TREE" test-quick-pass.sh <<'EOF'
test_case "quick pass"
test_pass
EOF
if clean python3 - "$PS_PASS_TREE/run-all-tests.sh" "$PS_STALL_BIN" <<'PY'
import os, subprocess, sys

runner, slow_bin = sys.argv[1:]
env = os.environ.copy()
env["PATH"] = f"{slow_bin}:{env.get('PATH', '')}"
res = subprocess.run(
    ["bash", runner, "--unit"],
    env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    timeout=15, check=False,
)
assert res.returncode == 0, f"expected rc=0 under slow ps, got {res.returncode}"
PY
then
    test_pass
else
    test_fail "slow ps stalled normal suite completion"
fi

test_case "incomplete trailing cases_jsonl record is trimmed or withheld"
PARTIAL_TREE="$TEST_TMP_DIR/partial-cases-tree"
make_tree "$PARTIAL_TREE"
fixture "$PARTIAL_TREE" test-partial-with-valid.sh <<'EOF'
test_case "valid first case"
test_pass
printf '{"case_name":"truncated' >> "$OCTO_CASE_TIMING_FILE"
EOF
fixture "$PARTIAL_TREE" test-partial-only.sh <<'EOF'
printf '{"case_name":"only truncated' >> "$OCTO_CASE_TIMING_FILE"
EOF
PARTIAL_REPORT="$TEST_TMP_DIR/partial-cases.jsonl"
if clean python3 - "$PARTIAL_TREE/run-all-tests.sh" "$PARTIAL_REPORT" <<'PY'
import json, os, subprocess, sys

runner, report = sys.argv[1:]
res = subprocess.run(
    ["bash", runner, "--unit", "--report-jsonl", report],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    timeout=15, check=False,
)
assert res.returncode == 0, f"expected rc=0, got {res.returncode}"
rows = {r["suite_id"]: r for r in (json.loads(line) for line in open(report, encoding="utf-8") if line.strip())}
r_mixed = rows["unit/test-partial-with-valid.sh"]
assert r_mixed["cases_jsonl"], f"expected preserved valid case record, got {r_mixed}"
case_rows = [json.loads(line) for line in open(r_mixed["cases_jsonl"], encoding="utf-8")]
assert len(case_rows) == 1 and case_rows[0]["case_name"] == "valid first case", case_rows
r_only = rows["unit/test-partial-only.sh"]
assert r_only["cases_jsonl"] is None, f"expected null cases_jsonl for incomplete-only file, got {r_only}"
PY
then
    test_pass
else
    test_fail "incomplete trailing cases_jsonl record was advertised as-is"
fi

test_case "node-case-reporter skips file-level container when invoked with a relative path"
REL_NODE_DIR="$TEST_TMP_DIR/rel-node"
mkdir -p "$REL_NODE_DIR/unit"
cat > "$REL_NODE_DIR/unit/sample.test.mjs" <<'EOF'
import assert from 'node:assert/strict';
import test from 'node:test';

test('unit/sample.test.mjs', () => {
    assert.equal(1 + 1, 2);
});

test('single relative case', () => {
    assert.equal(2 + 2, 4);
});
EOF
REL_CASES="$TEST_TMP_DIR/rel-cases.jsonl"
REL_LAST="$TEST_TMP_DIR/rel-last.json"
if (
    cd "$REL_NODE_DIR"
    NODE_OPTIONS= OCTO_CASE_TIMING_FILE="$REL_CASES" OCTO_LAST_CASE_FILE="$REL_LAST" \
        node --import "$PROJECT_ROOT/tests/helpers/node-case-reporter.mjs" \
            --test-reporter "$PROJECT_ROOT/tests/helpers/node-case-reporter.mjs" \
            --test unit/sample.test.mjs >/dev/null 2>&1
) && python3 -I -S - "$REL_CASES" "$REL_LAST" <<'PY'
import json, sys

cases = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
names = [c["case_name"] for c in cases]
assert names == ["unit/sample.test.mjs", "single relative case"], f"expected real named case + control (no file container), got {cases}"
assert all(c["status"] == "pass" for c in cases), cases
last = json.loads(open(sys.argv[2], encoding="utf-8").read())
assert last == "single relative case", last
PY
then
    test_pass
else
    test_fail "relative-path node --test emitted file-level container or dropped named case"
fi

test_case "cleanup_now_ms returns monotonic milliseconds with and without /proc/uptime"
if python3 -I -S - "$PROJECT_ROOT/tests/run-all-tests.sh" <<'PY'
import re
import subprocess
import sys

runner_src = open(sys.argv[1], encoding="utf-8").read()
match = re.search(r'^cleanup_now_ms\(\) \{\n.*?\n\}', runner_src, re.M | re.S)
assert match, "cleanup_now_ms not found"
fn_body = match.group(0)

# Direct call (uses /proc/uptime on Linux, perl/python fallback on macOS).
out1 = subprocess.check_output(["bash", "-c", fn_body + "\ncleanup_now_ms\nsleep 0.02\ncleanup_now_ms"], text=True).splitlines()
assert len(out1) == 2 and all(x.isdigit() for x in out1), out1
assert int(out1[1]) >= int(out1[0]), out1

# Exercise the non-/proc fallback branch explicitly (simulating macOS/BSD).
no_proc_body = fn_body.replace("/proc/uptime", "/nonexistent/proc/uptime")
out2 = subprocess.check_output(["bash", "-c", no_proc_body + "\ncleanup_now_ms\nsleep 0.02\ncleanup_now_ms"], text=True).splitlines()
assert len(out2) == 2 and all(x.isdigit() for x in out2), out2
assert int(out2[1]) >= int(out2[0]), out2
PY
then
    test_pass
else
    test_fail "cleanup_now_ms failed monotonic check or non-/proc fallback"
fi

test_case "an inherited shared, home, or checkout TEST_TMP_DIR is refused before anything is deleted"
guard_failures=""
mkdir -p "$TEST_TMP_DIR/guard/tests/helpers" "$TEST_TMP_DIR/guard-shared" "$TEST_TMP_DIR/guard-home" "$TEST_TMP_DIR/guard-own"
cp "$PROJECT_ROOT/tests/helpers/test-framework.sh" "$TEST_TMP_DIR/guard/tests/helpers/"
chmod +t "$TEST_TMP_DIR/guard-shared"
ln -s "$TEST_TMP_DIR/guard/tests/helpers/test-framework.sh" "$TEST_TMP_DIR/guard-link.sh"
for guard_dir in guard guard-bare guard-link guard-shared guard-home guard-own; do
    guard_source="$TEST_TMP_DIR/guard/tests/helpers/test-framework.sh"
    if [[ "$guard_dir" == guard-bare ]]; then guard_dir=guard guard_source=test-framework.sh; fi
    if [[ "$guard_dir" == guard-link ]]; then guard_dir=guard guard_source="$TEST_TMP_DIR/guard-link.sh"; fi
    touch "$TEST_TMP_DIR/$guard_dir/keep"
    guard_rc=0
    HOME="$TEST_TMP_DIR/guard-home" TEST_TMP_DIR="$TEST_TMP_DIR/$guard_dir" \
        bash -c 'cd "$1"; source "$2"; test_suite guard; rm -rf "$TEST_TMP_DIR"' _ \
        "$TEST_TMP_DIR/guard/tests/helpers" "$guard_source" >/dev/null 2>&1 || guard_rc=$?
    if [[ "$guard_dir" == guard-own ]]; then
        [[ "$guard_rc" -eq 0 && ! -e "$TEST_TMP_DIR/$guard_dir" ]] || guard_failures+=" $guard_dir"
    else
        [[ "$guard_rc" -eq 2 && -e "$TEST_TMP_DIR/$guard_dir/keep" ]] || guard_failures+=" $guard_dir($guard_source)"
    fi
done
if [[ -z "$guard_failures" ]]; then test_pass; else test_fail "wrong temp-directory decision:$guard_failures"; fi

test_summary
