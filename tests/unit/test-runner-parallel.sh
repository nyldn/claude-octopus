#!/usr/bin/env bash
# Bounded parallel runner (--jobs, --suite-timeout), per-suite isolation,
# signal teardown, serial-only manifest, chmod-free discovery, python3 -I, and
# the opt-in fixture isolation helper. Fixtures live in disposable tests/ trees.
set -euo pipefail
unset PYTHONOPTIMIZE OCTO_TEST_JOBS

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/../helpers/fixture-isolation.sh"
test_suite "Bounded parallel runner and fixture isolation"

mkdir -p "$TEST_TMP_DIR"
# Nested runners and their fixtures must allocate their own TEST_TMP_DIR; an
# inherited one would be reused and deleted under this suite.
export -n TEST_TMP_DIR
RB="${BASH:-bash}"
REAL_RUNNER="$PROJECT_ROOT/tests/run-all-tests.sh"
SCHED="$PROJECT_ROOT/tests/helpers/parallel-suite-runner.py"
MARK="octo-par-$$-$RANDOM"
export OCTO_PAR_MARK="$MARK"

now_ms() { python3 -I -S -c 'import time; print(int(time.monotonic() * 1000))'; }

# Scan an existing directory for unexpected entries; fail explicitly if the
# directory disappeared or find exits non-zero rather than treating it as empty.
dir_leftovers() {  # <dir> [extra find args...]
    local dir="$1" out="" rc=0
    shift
    [[ -d "$dir" ]] || { printf 'missing-dir:%s\n' "$dir"; return 1; }
    out="$(find "$dir" -mindepth 1 "$@" 2>/dev/null)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf 'find-failed(%s):%s\n' "$rc" "$dir"
        return 1
    fi
    if [[ -n "$out" ]]; then
        printf '%s\n' "$out" | head -3 | tr '\n' ' '
        return 1
    fi
    return 0
}

rel_leftovers() {  # <dir> <expected_subdir>
    local dir="$1" keep="$2" out="" filtered="" rc=0
    [[ -d "$dir" && -d "$keep" ]] || { printf 'missing-dir:%s\n' "$dir"; return 1; }
    out="$(find "$dir" -mindepth 1 2>/dev/null)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf 'find-failed(%s):%s\n' "$rc" "$dir"
        return 1
    fi
    filtered="$(printf '%s\n' "$out" | grep -Fxv -- "$keep" || true)"
    if [[ -n "$filtered" ]]; then
        printf '%s\n' "$filtered" | head -3 | tr '\n' ' '
        return 1
    fi
    return 0
}
PY3="$(command -v python3)"

# Portable process probe: Linux /proc, Darwin ps (separate -o flags) plus
# KERN_PROCARGS2 for environments. Modes:
#   survivors MARK      live non-probe PIDs whose environment carries MARK
#   alive PIDFILE...    recorded PIDs that are still alive (not zombies)
#   reap DETACH PIDFILE...  SIGKILL recorded PIDs that are still ours (MARK in
#                       the environment or the DETACH helper in argv), so a
#                       reused PID is never signalled; print any still alive
PROBE="$TEST_TMP_DIR/probe.py"
cat > "$PROBE" <<'PROBE_PY'
import ctypes, os, struct, subprocess, sys

LINUX = sys.platform.startswith("linux")


def table():
    rows = {}
    if LINUX:
        for name in os.listdir("/proc"):
            if name.isdigit():
                try:
                    data = open(f"/proc/{name}/stat", "rb").read().decode("latin1")
                except OSError:
                    continue
                rows[int(name)] = data[data.rfind(")") + 2:].split()[0]
        return rows
    text = subprocess.run(["/bin/ps", "-ax", "-o", "pid=", "-o", "stat="],
                          stdout=subprocess.PIPE, check=True).stdout.decode("latin1")
    for row in text.splitlines():
        parts = row.split()
        if len(parts) >= 2 and parts[0].isdigit():
            rows[int(parts[0])] = parts[1][:1]
    return rows


def environ(pid):
    if LINUX:
        try:
            with open(f"/proc/{pid}/environ", "rb") as env, open(f"/proc/{pid}/cmdline", "rb") as cmd:
                return env.read().split(b"\0"), cmd.read().replace(b"\0", b" ")
        except OSError:
            return [], b""
    libc = ctypes.CDLL(None, use_errno=True)
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    if libc.sysctl((ctypes.c_int * 3)(1, 8, 0), 2, ctypes.byref(argmax), ctypes.byref(size), None, 0):
        return [], b""
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    if libc.sysctl((ctypes.c_int * 3)(1, 49, pid), 3, buf, ctypes.byref(size), None, 0):
        return [], b""
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0") + 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env, b" ".join(fields[:argc])


rows = table()
if sys.argv[1] == "survivors":
    mark = ("OCTO_PAR_MARK=" + sys.argv[2]).encode()
    for pid, state in sorted(rows.items()):
        if pid == os.getpid() or state == "Z":
            continue
        env, cmd = environ(pid)
        if mark in env and not any(s in cmd for s in (b"OCTO_SURVIVOR_PROBE", b"test-runner-parallel.sh", b"probe.py")):
            print(pid, cmd.decode("latin1", "replace").strip())
elif sys.argv[1] == "reap":
    import signal, time
    mark = ("OCTO_PAR_MARK=" + os.environ["OCTO_PAR_MARK"]).encode()
    detach = sys.argv[2].encode()
    mine = []
    for path in sys.argv[3:]:
        for line in open(path):
            line = line.strip()
            if line.isdigit() and rows.get(int(line), "Z") != "Z":
                env, cmd = environ(int(line))
                if mark in env or detach in cmd:
                    mine.append(int(line))
                    try:
                        os.kill(int(line), signal.SIGKILL)
                    except ProcessLookupError:
                        pass
    deadline = time.monotonic() + 5
    while mine and time.monotonic() < deadline:
        time.sleep(0.05)
        rows = table()
        mine = [p for p in mine if rows.get(p, "Z") != "Z"]
    for pid in mine:
        print(pid)
else:
    for path in sys.argv[2:]:
        for line in open(path):
            line = line.strip()
            if line.isdigit() and rows.get(int(line), "Z") != "Z":
                print(line)
PROBE_PY

# Portable replacement for setsid(1) used by the hang fixtures:
#   setsid PIDFILE READY   become a session leader, record PID, mark ready, sleep
#   orphan PIDFILE READY   fork a session-leader child and exit once it is ready
DETACH="$TEST_TMP_DIR/detach.py"
cat > "$DETACH" <<'DETACH_PY'
import os, sys, time
mode, pids, ready = sys.argv[1:4]
if mode == "orphan" and os.fork():
    while not os.path.exists(ready):
        time.sleep(0.01)
    os._exit(0)
os.setsid()
with open(pids, "a") as handle:
    handle.write(f"{os.getpid()}\n")
open(ready, "w").close()  # ready only after detachment
time.sleep(60)
DETACH_PY
export OCTO_PAR_DETACH="$DETACH" OCTO_PAR_PY="$PY3"

# Disposable tests/ tree with the runner, framework and scheduler.
make_tree() {
    mkdir -p "$1/unit" "$1/helpers"
    cp "$REAL_RUNNER" "$1/run-all-tests.sh"
    cp "$PROJECT_ROOT/tests/helpers/test-framework.sh" \
        "$PROJECT_ROOT/tests/helpers/node-case-reporter.mjs" \
        "$SCHED" "$1/helpers/"
    : > "$1/serial-only-suites.txt"
}
fixture() {
    { printf '#!/usr/bin/env bash\nset -euo pipefail\n'
      printf 'source "$(dirname "$0")/../helpers/test-framework.sh"\ntest_suite "%s"\n' "$2"
      cat; } > "$1/unit/$2"
}

# Print live PIDs (other than the caller's tree) whose environment carries MARK.
survivors() { python3 -I -S "$PROBE" survivors "$MARK"; }
# Kill recorded PIDs that are verifiably still ours so a failed assertion
# cannot leak sleepers, then retire the records so a reused PID is never hit.
reap_recorded() {
    local f files=() left
    for f in "$@"; do [[ -f "$f" ]] && files+=("$f"); done
    [[ ${#files[@]} -gt 0 ]] || return 0
    if left="$(python3 -I -S "$PROBE" reap "$DETACH" "${files[@]}")"; then
        [[ -z "$left" ]] || echo "    warning: recorded PIDs survived SIGKILL: $left" >&2
        rm -f "${files[@]}"
    else
        echo "    warning: process probe failed while reaping ${files[*]}" >&2
    fi
}
# Succeed when every recorded PID is dead; 1 when one is alive, 2 when a
# record is missing or the probe itself failed (with a diagnostic).
all_dead() {
    local f alive
    for f in "$@"; do [[ -f "$f" ]] || { echo "missing PID record: $f" >&2; return 2; }; done
    alive="$(python3 -I -S "$PROBE" alive "$@")" || { echo "process probe failed" >&2; return 2; }
    [[ -z "$alive" ]]
}
# Require the hang suite's readiness marker and all four descendant records.
hang_ready() {
    [[ -e "$SHARED/ready.$1" && -f "$SHARED/pids.$1" ]] &&
        [[ "$(grep -c '^[0-9][0-9]*$' "$SHARED/pids.$1")" -eq 4 ]]
}
# Validate JSONL and print "suite_id status exit_code timed_out" rows, sorted.
jsonl_rows() {
    python3 -I -S - "$1" <<'PY'
import json, sys
rows = []
with open(sys.argv[1], "rb") as fh:
    data = fh.read()
assert data.endswith(b"\n"), "torn trailing record"
for line in data.decode("utf-8").splitlines():
    r = json.loads(line)
    for key in ("suite_id", "category", "status", "exit_code", "duration_ms",
                "log_path", "last_started_case", "cases_jsonl"):
        assert key in r, key
    rows.append(f'{r["suite_id"]} {r["status"]} {r["exit_code"]} {str(r.get("timed_out", False)).lower()}')
print("\n".join(sorted(rows)))
PY
}
# Print "suite_id<TAB>case<TAB>status" rows from each record's cases_jsonl.
case_rows() {
    python3 -I -S - "$1" <<'PY'
import json, re, sys
out = []
for line in open(sys.argv[1], encoding="utf-8"):
    r = json.loads(line)
    if r["cases_jsonl"]:
        for c in open(r["cases_jsonl"], encoding="utf-8"):
            c = json.loads(c)
            # Case names may embed the suite's own temp path; compare the contract.
            name = re.sub(r"[^\s(]*/(?:octopus-tests(?:-\d+)?|octo-test\.[^\s/)]+)", "<TMP>", c["case_name"])
            out.append(f'{r["suite_id"]}\t{name}\t{c["status"]}')
print("\n".join(sorted(out)))
PY
}

T="$TEST_TMP_DIR/tree/tests"
make_tree "$T"
SHARED="$TEST_TMP_DIR/shared"
mkdir -p "$SHARED"
export OCTO_PAR_SHARED="$SHARED"

# ------------------------------------------------------------------ flags
test_case "invalid --jobs and --suite-timeout values exit 2 before running"
bad=""
for args in "--jobs=0" "--jobs=-1" "--jobs=abc" "--jobs=" "--jobs" "--jobs=1.5" "--jobs=99999" \
            "--suite-timeout=0" "--suite-timeout=-1" "--suite-timeout=inf" "--suite-timeout=nan" \
            "--suite-timeout=" "--suite-timeout" "--suite-timeout=0.0"; do
    rc=0
    "$RB" "$T/run-all-tests.sh" --unit $args >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]] || bad="$bad [$args rc=$rc]"
done
rc=0
OCTO_TEST_JOBS=zero "$RB" "$T/run-all-tests.sh" --list >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 2 ]] || bad="$bad [OCTO_TEST_JOBS=zero rc=$rc]"
if [[ -z "$bad" ]]; then test_pass; else test_fail "accepted:$bad"; fi

test_case "help documents --jobs and --suite-timeout"
help="$("$RB" "$REAL_RUNNER" --help)"
if [[ "$help" == *"--jobs=N"* && "$help" == *"--suite-timeout=SECS"* ]]; then
    test_pass
else
    test_fail "help is missing the new flags"
fi

# ----------------------------------------------------------- (a) parity
fixture "$T" test-p1.sh <<'EOF'
test_case "p1 one"; test_pass
test_case "p1 two"; test_pass
test_summary
EOF
fixture "$T" test-p2.sh <<'EOF'
test_case "p2 ok"; test_pass
test_case "p2 broken"; test_fail "deliberate"
test_summary
EOF
fixture "$T" test-p3.sh <<'EOF'
test_case "p3 home is private"
if [[ -n "${OCTO_PAR_EXPECT_ISOLATED:-}" && "$HOME" == "$OCTO_PAR_REAL_HOME" ]]; then test_fail "shared HOME"; else test_pass; fi
test_summary
EOF
fixture "$T" test-p4.sh <<'EOF'
test_case "p4 exits 3"
exit 3
EOF
P_ARGS=(--suite=unit/test-p1.sh --suite=unit/test-p2.sh --suite=unit/test-p3.sh --suite=unit/test-p4.sh)

test_case "synthetic suites: --jobs=1 and --jobs=2 give identical outcomes and case IDs"
rc1=0; rc2=0
OCTO_PAR_REAL_HOME="$HOME" "$RB" "$T/run-all-tests.sh" "${P_ARGS[@]}" --jobs=1 \
    --report-jsonl "$TEST_TMP_DIR/p-serial.jsonl" > "$TEST_TMP_DIR/p-serial.out" 2>&1 || rc1=$?
OCTO_PAR_REAL_HOME="$HOME" OCTO_PAR_EXPECT_ISOLATED=1 "$RB" "$T/run-all-tests.sh" "${P_ARGS[@]}" --jobs=2 \
    --report-jsonl "$TEST_TMP_DIR/p-par.jsonl" > "$TEST_TMP_DIR/p-par.out" 2>&1 || rc2=$?
s_rows="$(jsonl_rows "$TEST_TMP_DIR/p-serial.jsonl" | awk '{print $1, $2, $3}')"
p_rows="$(jsonl_rows "$TEST_TMP_DIR/p-par.jsonl" | awk '{print $1, $2, $3}')"
s_cases="$(case_rows "$TEST_TMP_DIR/p-serial.jsonl")"
p_cases="$(case_rows "$TEST_TMP_DIR/p-par.jsonl")"
if [[ "$rc1" -eq 1 && "$rc2" -eq 1 && "$s_rows" == "$p_rows" && "$s_cases" == "$p_cases" \
      && "$(printf '%s\n' "$p_rows" | grep -c . || true)" -eq 4 && "$(printf '%s\n' "$p_cases" | grep -c . || true)" -eq 5 ]]; then
    test_pass
else
    test_fail "rc=$rc1/$rc2 serial=[$s_rows] parallel=[$p_rows] cases=[$s_cases] vs [$p_cases]"
fi

test_case "parallel output is buffered per suite (no interleaving) and log_path is private"
ok=true
for spec in "test-p1.sh|p1 one|p1 two" "test-p2.sh|p2 ok|p2 broken" \
            "test-p3.sh|p3 home is private" "test-p4.sh|p4 exits 3"; do
    # Every case marker of the suite appears inside its own Running..verdict
    # block and nowhere else; no other banner interrupts the block.
    SPEC="$spec" awk '
        BEGIN { n = split(ENVIRON["SPEC"], m, "|"); s = "unit/" m[1] }
        index($0, "Running: " s) { inside = 1; banners++; next }
        inside && /Running: / { bad = 1 }
        { for (i = 2; i <= n; i++) if (index($0, m[i])) { if (inside) seen[i] = 1; else bad = 1 } }
        inside && (index($0, "PASS: " s) || index($0, "FAIL: " s)) { done = 1; inside = 0 }
        END { for (i = 2; i <= n; i++) if (!seen[i]) bad = 1; exit (done && banners == 1 && !bad) ? 0 : 1 }
    ' "$TEST_TMP_DIR/p-par.out" || ok=false
done
logs_ok="$(python3 -I -S - "$TEST_TMP_DIR/p-par.jsonl" <<'PY'
import json, os, stat, sys
for line in open(sys.argv[1]):
    p = json.loads(line)["log_path"]
    st = os.stat(p)
    if stat.S_IMODE(st.st_mode) & 0o077 or not open(p, "rb").read():
        print("bad", p); break
else:
    print("ok")
PY
)"
if $ok && [[ "$logs_ok" == ok ]]; then test_pass; else test_fail "interleaved output or bad logs ($logs_ok)"; fi

REAL_SUITES=(unit/test-agent-command-validation.sh unit/test-command-discovery.sh unit/test-cost-tracking.sh
    unit/test-error-learning.sh unit/test-handoff.sh)
test_case "real unit suites: --jobs=1 and --jobs=2 give identical outcomes and case IDs"
r_args=()
for s in "${REAL_SUITES[@]}"; do r_args+=("--suite=$s"); done
rc1=0; rc2=0
"$RB" "$REAL_RUNNER" "${r_args[@]}" --jobs=1 --report-jsonl "$TEST_TMP_DIR/r-serial.jsonl" \
    > "$TEST_TMP_DIR/r-serial.out" 2>&1 || rc1=$?
"$RB" "$REAL_RUNNER" "${r_args[@]}" --jobs=2 --report-jsonl "$TEST_TMP_DIR/r-par.jsonl" \
    > "$TEST_TMP_DIR/r-par.out" 2>&1 || rc2=$?
s_rows="$(jsonl_rows "$TEST_TMP_DIR/r-serial.jsonl" | awk '{print $1, $2, $3}')"
p_rows="$(jsonl_rows "$TEST_TMP_DIR/r-par.jsonl" | awk '{print $1, $2, $3}')"
s_cases="$(case_rows "$TEST_TMP_DIR/r-serial.jsonl")"
p_cases="$(case_rows "$TEST_TMP_DIR/r-par.jsonl")"
n_cases="$(printf '%s\n' "$p_cases" | grep -c . || true)"
if [[ "$rc1" -eq "$rc2" && "$s_rows" == "$p_rows" && "$s_cases" == "$p_cases" && "$n_cases" -gt 10 \
      && "$(printf '%s\n' "$p_rows" | grep -c . || true)" -eq "${#REAL_SUITES[@]}" ]]; then
    test_pass
else
    test_fail "rc=$rc1/$rc2 rows differ or empty: serial=[$s_rows] parallel=[$p_rows] cases=$n_cases"
fi

# ----------------------------------------------------------- (b) speedup
for n in 1 2 3 4; do
    fixture "$T" "test-sleep$n.sh" <<'EOF'
test_case "sleeps"
sleep 1.5
test_pass
test_summary
EOF
done
test_case "--jobs=2 runs four 1.5s suites measurably faster than --jobs=1"
s_args=(--suite=unit/test-sleep1.sh --suite=unit/test-sleep2.sh --suite=unit/test-sleep3.sh --suite=unit/test-sleep4.sh)
t0="$(now_ms)"; rc1=0
"$RB" "$T/run-all-tests.sh" "${s_args[@]}" --jobs=1 >/dev/null 2>&1 || rc1=$?
t1="$(now_ms)"; rc2=0
"$RB" "$T/run-all-tests.sh" "${s_args[@]}" --jobs=2 >/dev/null 2>&1 || rc2=$?
t2="$(now_ms)"
SERIAL_MS=$((t1 - t0)); PARALLEL_MS=$((t2 - t1))
echo "    timing: --jobs=1 ${SERIAL_MS}ms, --jobs=2 ${PARALLEL_MS}ms"
if [[ "$rc1" -eq 0 && "$rc2" -eq 0 && "$SERIAL_MS" -ge 6000 && $((PARALLEL_MS * 4)) -lt $((SERIAL_MS * 3)) ]]; then
    test_pass
else
    test_fail "rc=$rc1/$rc2 serial=${SERIAL_MS}ms parallel=${PARALLEL_MS}ms"
fi

# ------------------------------------------------------- (c) isolation
for n in 1 2 3; do
    fixture "$T" "test-iso$n.sh" <<'EOF'
test_case "private HOME, XDG and TMPDIR"
me="$(basename "$0")"
for d in "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" "$TMPDIR" "$TEST_TMP_DIR"; do
    case "$d" in /*) ;; *) echo "relative: $d"; exit 1 ;; esac
    [[ -d "$d" ]] || { echo "missing $d"; exit 1; }
    echo "$me" > "$d/owner"
done
printf '%s\n%s\n%s\n' "$HOME" "$TMPDIR" "$XDG_STATE_HOME" >> "$OCTO_PAR_SHARED/iso-dirs"
sleep 0.6
for d in "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" "$TMPDIR" "$TEST_TMP_DIR"; do
    [[ "$(cat "$d/owner")" == "$me" ]] || { echo "bleed in $d"; exit 1; }
done
[[ "$HOME" != "$OCTO_PAR_REAL_HOME" ]] || exit 1
mkdir -p "$TMPDIR/leftover/deep" "$HOME/.cache/x"
chmod 000 "$TMPDIR/leftover"
test_pass
test_summary
EOF
done
I_ARGS=(--suite=unit/test-iso1.sh --suite=unit/test-iso2.sh --suite=unit/test-iso3.sh)

test_case "per-suite HOME/XDG/TMPDIR isolation prevents bleed and leaves no temp leftovers"
CALLER_TMP="$TEST_TMP_DIR/caller-tmp"
mkdir -p "$CALLER_TMP"
: > "$SHARED/iso-dirs"
rc=0
OCTO_PAR_REAL_HOME="$HOME" TMPDIR="$CALLER_TMP" "$RB" "$T/run-all-tests.sh" "${I_ARGS[@]}" --jobs=3 \
    > "$TEST_TMP_DIR/iso.out" 2>&1 || rc=$?
distinct="$(sort -u "$SHARED/iso-dirs" | grep -c . || true)"
left_ok=true
left="$(dir_leftovers "$CALLER_TMP")" || left_ok=false
if [[ "$rc" -eq 0 && "$distinct" -eq 9 && "$left_ok" == true ]]; then
    test_pass
else
    test_fail "rc=$rc distinct=$distinct leftovers=[$left] $(tail -5 "$TEST_TMP_DIR/iso.out" | tr '\n' ' ')"
fi

test_case "relative TMPDIR=- with CDPATH=. is honored and fully cleaned"
REL="$TEST_TMP_DIR/rel"
mkdir -p "$REL/-"
: > "$SHARED/iso-dirs"
rc=0
(cd "$REL" && CDPATH=. TMPDIR=- OCTO_PAR_REAL_HOME="$HOME" "$RB" "$T/run-all-tests.sh" "${I_ARGS[@]}" --jobs=2 \
    > "$TEST_TMP_DIR/rel.out" 2>&1) || rc=$?
left_ok=true
left="$(rel_leftovers "$REL" "$REL/-")" || left_ok=false
# The runner resolves TMPDIR physically (macOS /var -> /private/var).
REL_REAL=""
[[ -d "$REL/-" ]] && REL_REAL="$(CDPATH='' cd -P -- "$REL/-" && pwd -P)"
used=0
[[ -n "$REL_REAL" ]] && used="$(P="$REL_REAL/" awk 'index($0, ENVIRON["P"]) == 1 { n++ } END { print n + 0 }' "$SHARED/iso-dirs")"
if [[ "$rc" -eq 0 && "$left_ok" == true && "$used" -eq 9 ]]; then
    test_pass
else
    test_fail "rc=$rc leftovers=[$left] used=$used"
fi

# ------------------------------------------------ (d) fail-fast / timeout / signals
# Each hang suite records a direct child, a setsid child, an env -i setsid
# child (no token; tracked from before TERM) and a detached setsid orphan,
# each ready only after detaching, then blocks.
for n in 1 2; do
    fixture "$T" "test-hang$n.sh" <<'EOF'
test_case "hang $(basename "$0")"
me="$(basename "$0" .sh)"
pids="$OCTO_PAR_SHARED/pids.$me"
sleep 60 & echo $! >> "$pids"
"$OCTO_PAR_PY" -I -S "$OCTO_PAR_DETACH" setsid "$pids" "$pids.r1" &
env -i "$OCTO_PAR_PY" -I -S "$OCTO_PAR_DETACH" setsid "$pids" "$pids.r2" &
"$OCTO_PAR_PY" -I -S "$OCTO_PAR_DETACH" orphan "$pids" "$pids.r3"
while [[ ! -e "$pids.r1" || ! -e "$pids.r2" ]]; do sleep 0.02; done
touch "$OCTO_PAR_SHARED/ready.$me"
sleep 60
EOF
done
fixture "$T" test-hang0-fail.sh <<'EOF'
test_case "fails after hangs are ready"
_wait_ticks=0
while [[ ! -e "$OCTO_PAR_SHARED/ready.test-hang1" ]]; do
    _wait_ticks=$((_wait_ticks + 1))
    if [[ "$_wait_ticks" -ge 300 ]]; then
        test_fail "timed out waiting for test-hang1 readiness"
        test_summary
        exit 1
    fi
    sleep 0.05
done
test_fail "deliberate"
test_summary
EOF
fixture "$T" test-hang9-later.sh <<'EOF'
test_case "later"
touch "$OCTO_PAR_SHARED/started.later"
test_pass
test_summary
EOF

reset_shared() { rm -f "$SHARED"/pids.* "$SHARED"/ready.* "$SHARED"/started.*; }
dtmp() { rm -rf "$TEST_TMP_DIR/dtmp"; mkdir -p "$TEST_TMP_DIR/dtmp"; echo "$TEST_TMP_DIR/dtmp"; }
teardown_ok() {  # <jsonl> -> checks readiness, survivors, temp root, JSONL validity
    local s rows dead=0 leftovers=""
    hang_ready test-hang1 || { echo "hang1 never recorded all four descendants"; return 1; }
    s="$(survivors)" || { echo "survivor probe failed"; return 1; }
    rows="$(jsonl_rows "$1" 2>&1)" || { echo "invalid jsonl: $rows"; return 1; }
    [[ -z "$s" ]] || { echo "survivors: $s"; return 1; }
    all_dead "$SHARED/pids.test-hang1" || dead=$?
    [[ "$dead" -eq 0 ]] || { echo "recorded pids alive or unverifiable (rc=$dead)"; return 1; }
    leftovers="$(dir_leftovers "$DT")" || { echo "temp leftovers: $leftovers"; return 1; }
    [[ ! -e "$SHARED/started.later" ]] || { echo "extra suite started"; return 1; }
    echo "$rows"
}

test_case "--fail-fast with --jobs=2 stops active worker trees and starts nothing else"
reset_shared; DT="$(dtmp)"; rc=0
TMPDIR="$DT" "$RB" "$T/run-all-tests.sh" --suite=unit/test-hang0-fail.sh --suite=unit/test-hang1.sh \
    --suite=unit/test-hang9-later.sh --jobs=2 --fail-fast --report-jsonl "$TEST_TMP_DIR/ff.jsonl" \
    > "$TEST_TMP_DIR/ff.out" 2>&1 || rc=$?
res="$(teardown_ok "$TEST_TMP_DIR/ff.jsonl")" || true
if [[ "$rc" -eq 1 && "$res" == *"unit/test-hang0-fail.sh fail 1"* && "$res" == *"unit/test-hang1.sh interrupted"* ]]; then
    test_pass
else
    test_fail "rc=$rc $res"
fi
reap_recorded "$SHARED"/pids.*

test_case "--suite-timeout stops the timed-out suite tree and reports timeout"
reset_shared; DT="$(dtmp)"; rc=0
t0="$(now_ms)"
TMPDIR="$DT" "$RB" "$T/run-all-tests.sh" --suite=unit/test-hang1.sh --suite=unit/test-p1.sh \
    --suite-timeout=3 --report-jsonl "$TEST_TMP_DIR/to.jsonl" > "$TEST_TMP_DIR/to.out" 2>&1 || rc=$?
el=$(( $(now_ms) - t0 ))
res="$(teardown_ok "$TEST_TMP_DIR/to.jsonl")" || true
if [[ "$rc" -eq 1 && "$el" -lt 15000 && "$res" == *"unit/test-hang1.sh timeout 124 true"* \
      && "$res" == *"unit/test-p1.sh pass 0 false"* ]] && grep -q "TIMEOUT: unit/test-hang1.sh" "$TEST_TMP_DIR/to.out"; then
    test_pass
else
    test_fail "rc=$rc elapsed=${el}ms $res"
fi
reap_recorded "$SHARED"/pids.*

# Launch the runner in its own session, wait for both hang suites, signal it.
# Prints the runner's wait status as "rc=<n>" (negative = died from signal).
signal_run() {  # <mode: pg|pid> <SIG> <jsonl>
    OCTO_SURVIVOR_PROBE=1 python3 -I -S - "$1" "$2" "$3" "$RB" "$T/run-all-tests.sh" "$SHARED" <<'PY'
import os, signal, subprocess, sys, time
mode, sig, report, bash, runner, shared = sys.argv[1:7]
p = subprocess.Popen([bash, runner, "--suite=unit/test-hang1.sh", "--suite=unit/test-hang2.sh",
                      "--suite=unit/test-hang9-later.sh", "--jobs=2", "--report-jsonl", report],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
deadline = time.monotonic() + 20
while time.monotonic() < deadline and not all(
        os.path.exists(os.path.join(shared, "ready." + n)) for n in ("test-hang1", "test-hang2")):
    time.sleep(0.05)
signum = getattr(signal, "SIG" + sig)
if mode == "pg":
    os.killpg(p.pid, signum)
else:
    os.kill(p.pid, signum)
try:
    rc = p.wait(timeout=10)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    rc = "hung"
print(f"rc={rc}")
PY
}
for spec in "pg INT" "pid TERM" "pid HUP"; do
    mode="${spec% *}"; sig="${spec#* }"
    test_case "$( [[ $mode == pg ]] && echo 'killpg' || echo 'PID-directed') SIG$sig stops all workers, re-raises, and leaves valid JSONL"
    reset_shared; DT="$(dtmp)"
    out="$(TMPDIR="$DT" signal_run "$mode" "$sig" "$TEST_TMP_DIR/sig-$sig.jsonl" || true)"
    want="rc=-$(python3 -I -S -c "import signal; print(int(signal.SIG$sig))")"
    res="$(teardown_ok "$TEST_TMP_DIR/sig-$sig.jsonl")" || true
    hang_ready test-hang2 || res="$res hang2-not-ready"
    all_dead "$SHARED/pids.test-hang2" || res="$res hang2-alive"
    if [[ "$out" == "$want" && "$res" == *"unit/test-hang1.sh interrupted"* \
          && "$res" == *"unit/test-hang2.sh interrupted"* && "$res" != *alive* && "$res" != *survivors* \
          && "$res" != *not-ready* ]]; then
        test_pass
    else
        test_fail "want $want got $out; $res"
    fi
    reap_recorded "$SHARED"/pids.*
done

# Four suites that ignore TERM (their sleep descendants inherit SIG_IGN) must
# all reach readiness before cancellation and then be killed and recorded inside
# run-ci-step.py's TERM-to-KILL window.
for n in 1 2 3 4; do
    fixture "$T" "test-term$n.sh" <<'EOF'
test_case "ignores TERM"
trap '' TERM
me="$(basename "$0" .sh)"
echo $$ >> "$OCTO_PAR_SHARED/pids.$me"
sleep 60 & echo $! >> "$OCTO_PAR_SHARED/pids.$me"
touch "$OCTO_PAR_SHARED/ready.$me"
while :; do sleep 0.05; done
EOF
done
test_case "4 TERM-ignoring suites under run-ci-step.py: readiness then cancellation leaves 4 interrupted records and no survivors"
reset_shared; DT="$(dtmp)"
mkdir -p "$TEST_TMP_DIR/ci-step"; chmod 700 "$TEST_TMP_DIR/ci-step"
rm -f "$TEST_TMP_DIR/term.jsonl"
term_driver="$(
    TMPDIR="$DT" OCTO_SURVIVOR_PROBE=1 python3 -I -S - \
        "$PROJECT_ROOT/tests/helpers/run-ci-step.py" \
        "$TEST_TMP_DIR/ci-step/log" \
        "$RB" "$T/run-all-tests.sh" "$TEST_TMP_DIR/term.jsonl" "$SHARED" "$TEST_TMP_DIR/term.out" <<'PY'
import os, signal, subprocess, sys, time
ci_step, log_path, bash, runner, report, shared, out_path = sys.argv[1:8]
cmd = [
    sys.executable, "-I", "-B", ci_step,
    "--timeout=30", "--log", log_path, "--",
    bash, runner,
    "--suite=unit/test-term1.sh", "--suite=unit/test-term2.sh",
    "--suite=unit/test-term3.sh", "--suite=unit/test-term4.sh",
    "--jobs=4", "--report-jsonl", report,
]
with open(out_path, "wb") as out_fh:
    proc = subprocess.Popen(cmd, stdout=out_fh, stderr=subprocess.STDOUT, start_new_session=True)
    deadline = time.monotonic() + 20
    expected = [os.path.join(shared, f"ready.test-term{i}") for i in (1, 2, 3, 4)]
    ready = False
    while time.monotonic() < deadline and proc.poll() is None:
        if all(os.path.exists(f) for f in expected):
            ready = True
            break
        time.sleep(0.05)
    if proc.poll() is None:
        os.kill(proc.pid, signal.SIGTERM)
    try:
        rc = proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        rc = -9
print(f"ready={'ok' if ready else 'timeout'} rc={rc}")
PY
)"
rows="$(jsonl_rows "$TEST_TMP_DIR/term.jsonl" 2>&1 || true)"
n_int="$(printf '%s\n' "$rows" | grep -c ' interrupted 143 ' || true)"
s="$(survivors)" || s="survivor-probe-failed"
term_pids_ok=true
term_pid_files=()
for n in 1 2 3 4; do
    pf="$SHARED/pids.test-term$n"
    term_pid_files+=("$pf")
    if [[ ! -f "$pf" ]] || [[ "$(grep -cE '^[0-9]+$' "$pf" 2>/dev/null || true)" -lt 2 ]]; then
        term_pids_ok=false
    fi
done
if [[ "$term_pids_ok" == true ]]; then
    alive="$(python3 -I -S "$PROBE" alive "${term_pid_files[@]}")" || alive="alive-probe-failed"
else
    alive="missing-term-pid-files"
fi
left_ok=true
left="$(dir_leftovers "$DT")" || left_ok=false
if [[ "$term_driver" == "ready=ok rc=143" && "$n_int" -eq 4 && -z "$s" && "$term_pids_ok" == true && -z "$alive" && "$left_ok" == true ]]; then
    test_pass
else
    test_fail "driver=[$term_driver] interrupted=$n_int rows=[$rows] survivors=[$s] pids_ok=$term_pids_ok alive=[$alive] temp=[$left]"
fi
reap_recorded "$SHARED"/pids.*

fixture "$T" test-tsleep.sh <<'EOF'
test_case "sleeps past the deadline, then passes"
sleep 1.2
test_pass
test_summary
EOF
test_case "concurrent deadlines: a TERM-ignoring and a slow suite both time out at 1s"
# The TERM-ignoring suite's teardown blocks while the slow suite (launched
# after test-p1 frees a slot) runs past its own deadline and exits 0.
reset_shared; DT="$(dtmp)"; rc=0
rm -f "$TEST_TMP_DIR/dl.jsonl"
TMPDIR="$DT" "$RB" "$T/run-all-tests.sh" --suite=unit/test-term1.sh --suite=unit/test-p1.sh \
    --suite=unit/test-tsleep.sh --jobs=2 --suite-timeout=1 --report-jsonl "$TEST_TMP_DIR/dl.jsonl" \
    > "$TEST_TMP_DIR/dl.out" 2>&1 || rc=$?
rows="$(jsonl_rows "$TEST_TMP_DIR/dl.jsonl" 2>&1 || true)"
if [[ "$rc" -eq 1 && "$rows" == *"unit/test-term1.sh timeout 124 true"* \
      && "$rows" == *"unit/test-tsleep.sh timeout 124 true"* && "$rows" == *"unit/test-p1.sh pass 0 false"* ]]; then
    test_pass
else
    test_fail "rc=$rc rows=[$rows]"
fi
reap_recorded "$SHARED"/pids.*

test_case "timeouts follow the exit time, not the reap time"
# Controlled clock: an exit after the deadline is a timeout even with status 0;
# an in-time exit reaped after the deadline (report lock, poll lag) keeps it.
if out="$(python3 -BI - "$SCHED" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("parallel_suite_runner", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
clock = [0.0]
mod.time.monotonic = lambda: clock[0]
got = []
for exit_at in (11.0, 9.0):
    s = mod.Suite(1, "x", "unit/x.sh", False, False)
    s.deadline = 10.0
    clock[0] = exit_at
    mod.record_exit(s)          # the watcher saw the exit
    clock[0] = 25.0             # reaped long after the deadline
    s.finish_status(0)
    got.append((s.timed_out, s.rc))
assert got == [(True, 0), (False, 0)], got
s = mod.Suite(1, "x", "unit/x.sh", False, False)
s.deadline = 10.0
clock[0] = 12.0                 # no watcher: the reap time stands in
s.finish_status(0)
assert s.timed_out, "late reap without an exit time must time out"
print("ok")
PY
)"; then
    test_pass
else
    test_fail "$out"
fi

# --------------------------------------------- per-suite cleanup and errors
fixture "$T" test-deep.sh <<'EOF'
test_case "seals 24 nested 0100 directories"
top="$TMPDIR/deep"; p="$top"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23; do p="$p/d"; done
mkdir -p "$p"; echo x > "$p/file"
while [[ "$p" != "$top" ]]; do chmod 0100 "$p"; p="${p%/d}"; done
chmod 0100 "$top"
test_pass
test_summary
EOF
test_case "24 nested 0100 directories are removed with no temp leftovers"
DT="$(dtmp)"; rc=0
TMPDIR="$DT" "$RB" "$T/run-all-tests.sh" --suite=unit/test-deep.sh --suite=unit/test-p1.sh --jobs=2 \
    > "$TEST_TMP_DIR/deep.out" 2>&1 || rc=$?
left_ok=true
left="$(dir_leftovers "$DT" -maxdepth 2)" || left_ok=false
if [[ "$rc" -eq 0 && "$left_ok" == true ]]; then
    test_pass
else
    test_fail "rc=$rc leftovers=[$left] $(tail -3 "$TEST_TMP_DIR/deep.out" | tr '\n' ' ')"
fi
chmod -R u+rwx "$DT" 2>/dev/null || true

test_case "a missing --bash interpreter records a fail per suite without a traceback or temp leftovers"
DT="$(dtmp)"; rc=0
rm -rf "$TEST_TMP_DIR/nb.jsonl"*
TMPDIR="$DT" python3 -I "$SCHED" --jobs 2 --script-dir "$T" --serial-file "$T/serial-only-suites.txt" \
    --bash "$TEST_TMP_DIR/no-such-bash" --report-jsonl "$TEST_TMP_DIR/nb.jsonl" \
    -- "$T/unit/test-p1.sh" "$T/unit/test-p3.sh" > "$TEST_TMP_DIR/nb.out" 2>&1 || rc=$?
rows="$(jsonl_rows "$TEST_TMP_DIR/nb.jsonl" 2>&1 || true)"
left_ok=true
left="$(dir_leftovers "$DT")" || left_ok=false
if [[ "$rc" -eq 1 && "$rows" == *"unit/test-p1.sh fail 127"* && "$rows" == *"unit/test-p3.sh fail 127"* && "$left_ok" == true ]] \
      && grep -q "could not launch" "$TEST_TMP_DIR/nb.out" && ! grep -q Traceback "$TEST_TMP_DIR/nb.out"; then
    test_pass
else
    test_fail "rc=$rc rows=[$rows] temp=[$left] $(tail -3 "$TEST_TMP_DIR/nb.out" | tr '\n' ' ')"
fi

test_case "a regular file at REPORT.logs fails startup cleanly with no temp leftovers"
DT="$(dtmp)"; rc=0
rm -rf "$TEST_TMP_DIR/lg.jsonl"*
: > "$TEST_TMP_DIR/lg.jsonl.logs"
TMPDIR="$DT" "$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=2 --report-jsonl "$TEST_TMP_DIR/lg.jsonl" \
    > "$TEST_TMP_DIR/lg.out" 2>&1 || rc=$?
left_ok=true
left="$(dir_leftovers "$DT")" || left_ok=false
if [[ "$rc" -eq 2 && "$left_ok" == true ]] && grep -q "log directory" "$TEST_TMP_DIR/lg.out" \
      && ! grep -q Traceback "$TEST_TMP_DIR/lg.out"; then
    test_pass
else
    test_fail "rc=$rc temp=[$left] $(tail -3 "$TEST_TMP_DIR/lg.out" | tr '\n' ' ')"
fi

test_case "symlinked --report-jsonl paths are refused and their targets untouched"
rm -rf "$TEST_TMP_DIR/sl"; mkdir -p "$TEST_TMP_DIR/sl"
echo keep > "$TEST_TMP_DIR/sl/target"
ln -s "$TEST_TMP_DIR/sl/target" "$TEST_TMP_DIR/sl/r.jsonl"
bad=""
for j in 1 2; do
    rc=0
    "$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=$j --report-jsonl "$TEST_TMP_DIR/sl/r.jsonl" \
        > "$TEST_TMP_DIR/sl/out" 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]] && grep -q "symlinks are refused" "$TEST_TMP_DIR/sl/out" || bad="$bad [jobs=$j rc=$rc]"
done
[[ "$(cat "$TEST_TMP_DIR/sl/target")" == keep && ! -e "$TEST_TMP_DIR/sl/r.jsonl.cases" ]] || bad="$bad target-touched"
if [[ -z "$bad" ]]; then test_pass; else test_fail "$bad"; fi

test_case "a symlinked ancestor of --report-jsonl under TMPDIR is refused by runner and scheduler"
rm -rf "$TEST_TMP_DIR/sla"; mkdir -p "$TEST_TMP_DIR/sla/real/deep"
ln -s "$TEST_TMP_DIR/sla/real" "$TEST_TMP_DIR/sla/link"
bad=""
for j in 1 2; do
    rc=0
    "$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=$j \
        --report-jsonl "$TEST_TMP_DIR/sla/link/deep/r.jsonl" > "$TEST_TMP_DIR/sla/out" 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]] && grep -q "symlinked ancestor" "$TEST_TMP_DIR/sla/out" || bad="$bad [jobs=$j rc=$rc]"
done
rc=0
python3 -I "$SCHED" --jobs 2 --script-dir "$T" --serial-file "$T/serial-only-suites.txt" \
    --report-jsonl "$TEST_TMP_DIR/sla/link/deep/r.jsonl" -- "$T/unit/test-p1.sh" > "$TEST_TMP_DIR/sla/out" 2>&1 || rc=$?
[[ "$rc" -eq 2 ]] && grep -q "symlinked ancestor" "$TEST_TMP_DIR/sla/out" \
    && ! grep -q Traceback "$TEST_TMP_DIR/sla/out" || bad="$bad [scheduler rc=$rc]"
[[ -z "$(find "$TEST_TMP_DIR/sla/real" -mindepth 2)" ]] || bad="$bad target-touched"
# A plain path through the real directory is still accepted.
rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=2 \
    --report-jsonl "$TEST_TMP_DIR/sla/real/deep/r.jsonl" > "$TEST_TMP_DIR/sla/out" 2>&1 || rc=$?
[[ "$rc" -eq 0 ]] || bad="$bad [real-path rc=$rc]"
if [[ -z "$bad" ]]; then test_pass; else test_fail "$bad $(tail -2 "$TEST_TMP_DIR/sla/out" | tr '\n' ' ')"; fi

test_case "a FIFO at the last-case marker never blocks the scheduler"
fixture "$T" test-fifo.sh <<'EOF'
test_case "fifo marker"
rm -f "$OCTO_LAST_CASE_FILE"
mkfifo "$OCTO_LAST_CASE_FILE"
exit 1
EOF
rm -rf "$TEST_TMP_DIR/fifo.jsonl"*; rc=0
OCTO_SURVIVOR_PROBE=1 python3 -I -S - "$RB" "$T/run-all-tests.sh" "$TEST_TMP_DIR/fifo.jsonl" \
    > "$TEST_TMP_DIR/fifo.rc" 2>&1 <<'PY' || rc=$?
import os, signal, subprocess, sys
bash, runner, report = sys.argv[1:4]
p = subprocess.Popen([bash, runner, "--suite=unit/test-fifo.sh", "--jobs=2", "--report-jsonl", report],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    print(f"rc={p.wait(timeout=20)}")
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    print("rc=hung")
PY
rows="$(jsonl_rows "$TEST_TMP_DIR/fifo.jsonl" 2>&1 || true)"
last="$(python3 -I -S -c 'import json, sys; print(json.loads(open(sys.argv[1]).readline())["last_started_case"])' \
    "$TEST_TMP_DIR/fifo.jsonl" 2>&1 || true)"
if [[ "$rc" -eq 0 && "$(cat "$TEST_TMP_DIR/fifo.rc")" == rc=1 && "$rows" == *"unit/test-fifo.sh fail 1"* && "$last" == None ]]; then
    test_pass
else
    test_fail "rc=$rc $(cat "$TEST_TMP_DIR/fifo.rc") rows=[$rows] last=[$last]"
fi

fixture "$T" test-blank.sh <<'EOF'
test_case "blank one"
test_pass
printf '\n{"incomplete"' >> "$OCTO_CASE_TIMING_FILE"
test_summary
EOF
test_case "case JSONL finalization stops at a blank line before a torn record"
rm -rf "$TEST_TMP_DIR/blank.jsonl"*; rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-blank.sh --jobs=2 --report-jsonl "$TEST_TMP_DIR/blank.jsonl" \
    > "$TEST_TMP_DIR/blank.out" 2>&1 || rc=$?
got="$(python3 -I -S - "$TEST_TMP_DIR/blank.jsonl" <<'PY'
import json, sys
rec = json.loads(open(sys.argv[1]).read())
data = open(rec["cases_jsonl"], "rb").read()
lines = data.split(b"\n")
assert data.endswith(b"\n") and all(json.loads(l) for l in lines[:-1]), data
print(len(lines) - 1)
PY
)" || got="invalid"
if [[ "$rc" -eq 0 && "$got" == 1 ]]; then test_pass; else test_fail "rc=$rc cases=$got"; fi

export OCTO_PAR_PROBE="$PROBE"
fixture "$T" test-envi.sh <<'EOF'
test_case "leaves an env -i detached orphan"
cd "$TMPDIR"  # Darwin attributes the orphan by its cwd inside the suite root
env -i "$OCTO_PAR_PY" -I -S "$OCTO_PAR_DETACH" orphan "$OCTO_PAR_SHARED/pids.envi" "$OCTO_PAR_SHARED/pids.envi.r"
test_pass
test_summary
EOF
fixture "$T" test-envi-check.sh <<'EOF'
test_case "the previous suite's env -i orphan is already gone"
if ! alive="$("$OCTO_PAR_PY" -I -S "$OCTO_PAR_PROBE" alive "$OCTO_PAR_SHARED/pids.envi")"; then
    test_fail "process probe failed"
elif [[ -n "$alive" ]]; then
    test_fail "orphan outlived its suite"
else
    test_pass
fi
test_summary
EOF
test_case "per-suite teardown reaps an env -i detached orphan before the next suite starts"
# Linux: subreaper plus marker descriptor. Darwin: cwd inside the suite root.
# Both verify actual exit through the recorded PID, never a timeout status.
case "$(uname -s)" in Linux|Darwin) envi_supported=true ;; *) envi_supported=false ;; esac
if ! $envi_supported; then
    test_skip "needs Linux or Darwin process attribution"
else
    reset_shared; rm -f "$SHARED"/pids.envi*; rc=0
    "$RB" "$T/run-all-tests.sh" --suite=unit/test-envi.sh --suite=unit/test-envi-check.sh --jobs=1 \
        --suite-timeout=60 > "$TEST_TMP_DIR/envi.out" 2>&1 || rc=$?
    if [[ "$rc" -eq 0 && -s "$SHARED/pids.envi" ]] && all_dead "$SHARED/pids.envi"; then
        test_pass
    else
        test_fail "rc=$rc $(grep -E 'FAIL|orphan' "$TEST_TMP_DIR/envi.out" | head -3 | tr '\n' ' ')"
    fi
    reap_recorded "$SHARED"/pids.envi
fi

# --------------------------------------------- (e) serial-only manifest
for n in 1 2 3 4; do
    fixture "$T" "test-ov$n.sh" <<'EOF'
test_case "overlap probe"
me="$(basename "$0" .sh)"
mkdir "$OCTO_PAR_SHARED/active.$me"
shopt -s nullglob
for _ in 1 2 3 4 5 6; do
    active=("$OCTO_PAR_SHARED"/active.*)  # one snapshot for count and names
    echo "$me ${#active[@]} ${active[*]}" >> "$OCTO_PAR_SHARED/overlap.log"
    sleep 0.15
done
rmdir "$OCTO_PAR_SHARED/active.$me"
test_pass
test_summary
EOF
done
test_case "serial-only manifest suites never overlap parallel workers"
printf '# comment\n\nunit/test-ov2.sh\n' > "$T/serial-only-suites.txt"
rm -rf "$SHARED"/active.* "$SHARED/overlap.log"
rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-ov1.sh --suite=unit/test-ov2.sh --suite=unit/test-ov3.sh \
    --suite=unit/test-ov4.sh --jobs=3 > "$TEST_TMP_DIR/ov.out" 2>&1 || rc=$?
serial_overlap="$(awk '$1 == "test-ov2" && $2 != 1' "$SHARED/overlap.log"; grep -v '^test-ov2' "$SHARED/overlap.log" | grep 'active.test-ov2' || true)"
max_par="$(awk '$1 != "test-ov2" { if ($2 > m) m = $2 } END { print m + 0 }' "$SHARED/overlap.log")"
if [[ "$rc" -eq 0 && -z "$serial_overlap" && "$max_par" -ge 2 ]]; then
    test_pass
else
    test_fail "rc=$rc max_parallel=$max_par serial_overlap=[$serial_overlap]"
fi

test_case "serial-only matching normalizes suite IDs (--suite=unit/./x, ./unit/x manifest entry)"
printf './unit/test-ov2.sh\n' > "$T/serial-only-suites.txt"
rm -rf "$SHARED"/active.* "$SHARED/overlap.log"
rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-ov1.sh --suite=unit/./test-ov2.sh --suite=unit/test-ov3.sh \
    --suite=unit/test-ov4.sh --jobs=3 > "$TEST_TMP_DIR/ovn.out" 2>&1 || rc=$?
: > "$T/serial-only-suites.txt"
serial_overlap="$(awk '$1 == "test-ov2" && $2 != 1' "$SHARED/overlap.log"; grep -v '^test-ov2' "$SHARED/overlap.log" | grep 'active.test-ov2' || true)"
if [[ "$rc" -eq 0 && -z "$serial_overlap" ]] && grep -q '^test-ov2 ' "$SHARED/overlap.log"; then
    test_pass
else
    test_fail "rc=$rc serial_overlap=[$serial_overlap]"
fi

test_case "a stale serial-only entry fails the parallel run"
printf 'unit/test-missing.sh\n' > "$T/serial-only-suites.txt"
rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=2 > "$TEST_TMP_DIR/stale.out" 2>&1 || rc=$?
: > "$T/serial-only-suites.txt"
if [[ "$rc" -eq 1 ]] && grep -q "Stale serial-only suite entry" "$TEST_TMP_DIR/stale.out"; then
    test_pass
else
    test_fail "rc=$rc"
fi

test_case "the repository serial-only manifest names existing suites"
# Use the scheduler's own loader so whitespace and comment rules stay identical.
if out="$(python3 -BI - "$SCHED" "$PROJECT_ROOT/tests/serial-only-suites.txt" "$PROJECT_ROOT/tests" 2>&1 <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("parallel_suite_runner", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
entries = mod.load_serial_manifest(sys.argv[2], sys.argv[3])
assert entries, "empty serial-only manifest"
print(len(entries))
PY
)"; then
    test_pass
else
    test_fail "$out"
fi

# ------------------------------------------------------- (f) no chmod
test_case "discovery, listing, inventory and runs never chmod suite files"
C="$TEST_TMP_DIR/ctree/tests"
make_tree "$C"
cp "$T/unit/test-p1.sh" "$T/unit/test-p3.sh" "$C/unit/"
chmod 644 "$C/unit/"*.sh
modes() { python3 -I -S -c 'import os, stat, sys
for p in sorted(sys.argv[1:]): print(oct(stat.S_IMODE(os.lstat(p).st_mode)), os.path.basename(p))' "$C/unit/"* "$C/run-all-tests.sh"; }
before="$(modes)"
bad=""
list_out="$("$RB" "$C/run-all-tests.sh" --unit --list 2>&1)" || bad="$bad list-rc"
inv_out="$("$RB" "$C/run-all-tests.sh" --unit --inventory-json 2>&1)" || bad="$bad inventory-rc"
ser_out="$("$RB" "$C/run-all-tests.sh" --unit --jobs=1 2>&1)" || bad="$bad serial-rc"
par_out="$("$RB" "$C/run-all-tests.sh" --unit --jobs=2 2>&1)" || bad="$bad jobs2-rc"
for s in unit/test-p1.sh unit/test-p3.sh; do
    [[ "$list_out" == *"$s"* ]] || bad="$bad list:$s"
    [[ "$inv_out" == *"$s"* ]] || bad="$bad inventory:$s"
    [[ "$ser_out" == *"PASS: $s"* ]] || bad="$bad serial:$s"
    [[ "$par_out" == *"PASS: $s"* ]] || bad="$bad jobs2:$s"
done
after="$(modes)"
[[ "$before" == "$after" ]] || bad="$bad modes[$before -> $after]"
! grep -nE '^[^#]*\bchmod\b' "$REAL_RUNNER" >/dev/null || bad="$bad runner-chmod"
if [[ -z "$bad" ]]; then test_pass; else test_fail "$bad"; fi

# --------------------------------------------------- (g) python3 -I
test_case "every runner and scheduler python3 invocation is isolated (-I)"
bad="$(grep -nE '(^|[^-])python3 ' "$REAL_RUNNER" | grep -v 'command -v python3' | grep -v '^[0-9]*:[[:space:]]*#' \
    | grep -vE 'python3 -I( |$)' | grep -vE '#.*python3|python3 per tick|python3 or perl|python3 is present|python3/perl|require python3' || true)"
if [[ -z "$bad" ]]; then test_pass; else test_fail "non-isolated: $bad"; fi

test_case "cwd poison modules are never imported by the runner or scheduler"
POISON="$TEST_TMP_DIR/poison"
mkdir -p "$POISON"
for m in json fcntl signal time os ctypes shutil subprocess tempfile secrets argparse; do
    # The marker path comes from __file__, never from interpolated source text.
    printf 'open(__file__.rsplit("/", 1)[0] + "/hit", "a").write("%s\\n")\n' "$m" > "$POISON/$m.py"
done
rc1=0; rc2=0
(cd "$POISON" && "$RB" "$T/run-all-tests.sh" --jobs=1 --suite=unit/test-p1.sh --report-jsonl r1.jsonl >/dev/null 2>&1) || rc1=$?
(cd "$POISON" && "$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=2 --report-jsonl r2.jsonl >/dev/null 2>&1) || rc2=$?
if [[ "$rc1" -eq 0 && "$rc2" -eq 0 && ! -e "$POISON/hit" ]]; then
    test_pass
else
    test_fail "rc=$rc1/$rc2 hits=$(tr '\n' ' ' < "$POISON/hit" 2>/dev/null)"
fi

# ----------------------------------------------- fixture isolation helper
test_case "fixture_isolate exports private HOME, XDG, TMPDIR, mock PATH, workspace, logs and reports"
out="$(
    fixture_isolate "$TEST_TMP_DIR/fx" >/dev/null
    fixture_mock_command octo-fake 'echo "fake:$*"'
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" \
        "$TMPDIR" "$FIXTURE_WORKSPACE" "$FIXTURE_LOGS" "$FIXTURE_REPORTS"
    octo-fake a b
)"
expect="$TEST_TMP_DIR/fx/home|$TEST_TMP_DIR/fx/xdg/config|$TEST_TMP_DIR/fx/xdg/cache|$TEST_TMP_DIR/fx/xdg/state|$TEST_TMP_DIR/fx/tmp|$TEST_TMP_DIR/fx/workspace|$TEST_TMP_DIR/fx/logs|$TEST_TMP_DIR/fx/reports"
if [[ "$out" == "$expect"$'\n'"fake:a b" && "$HOME" != "$TEST_TMP_DIR/fx/home" ]]; then
    test_pass
else
    test_fail "got [$out]"
fi

test_case "fixture_mock_command rejects path names and requires fixture_isolate"
rc1=0; rc2=0
( unset FIXTURE_MOCK_BIN; fixture_mock_command x 'exit 0' ) 2>/dev/null || rc1=$?
( fixture_isolate "$TEST_TMP_DIR/fx2" >/dev/null; fixture_mock_command ../escape 'exit 0' ) 2>/dev/null || rc2=$?
if [[ "$rc1" -ne 0 && "$rc2" -ne 0 && ! -e "$TEST_TMP_DIR/fx2/escape" ]]; then test_pass; else test_fail "rc=$rc1/$rc2"; fi

test_case "sealed templates are cloned writable without mutating the template"
TPL="$TEST_TMP_DIR/tpl/repo"
mkdir -p "$TPL/sub"
echo original > "$TPL/sub/file"
fixture_template_seal "$TPL"
digest() { (cd "$1" && find . -print | LC_ALL=C sort && cat sub/file && ls -lR . | awk '{print $1}'); }
d0="$(digest "$TPL")"
fixture_template_clone "$TPL" "$TEST_TMP_DIR/clone1"
fixture_template_clone "$TPL" "$TEST_TMP_DIR/clone2"
echo changed > "$TEST_TMP_DIR/clone1/sub/file"
touch "$TEST_TMP_DIR/clone1/new"
rc=0
fixture_template_clone "$TPL" "$TEST_TMP_DIR/clone1" 2>/dev/null || rc=$?
inner_rc=0
fixture_template_clone "$TPL" "$TPL/sub/inner" 2>/dev/null || inner_rc=$?
# Mode bits, not a write attempt: root with CAP_DAC_OVERRIDE writes anyway.
writable="$(python3 -I -S -c 'import os, sys
for d, dirs, files in os.walk(sys.argv[1]):
    for p in [d] + [os.path.join(d, f) for f in files]:
        if os.lstat(p).st_mode & 0o222: print(p)' "$TPL")"
if [[ "$(digest "$TPL")" == "$d0" && "$(cat "$TEST_TMP_DIR/clone2/sub/file")" == original \
      && "$(cat "$TEST_TMP_DIR/clone1/sub/file")" == changed && "$rc" -ne 0 && "$inner_rc" -ne 0 \
      && -z "$writable" ]]; then
    test_pass
else
    test_fail "template mutated or clone guard missing (rc=$rc inner=$inner_rc writable=[$writable])"
fi

test_case "fixture helpers refuse symlinked operands and mock targets"
SL="$TEST_TMP_DIR/fsl"
mkdir -p "$SL/real/sub"
echo outside > "$SL/outside"
ln -s "$SL/real" "$SL/link"
before="$(ls -ld "$SL/real" "$SL/real/sub" | awk '{print $1}')"
bad=""
( fixture_isolate "$SL/link" >/dev/null ) 2>/dev/null && bad="$bad isolate"
fixture_template_seal "$SL/link" 2>/dev/null && bad="$bad seal"
fixture_template_clone "$SL/link" "$SL/clone" 2>/dev/null && bad="$bad clone"
[[ "$(ls -ld "$SL/real" "$SL/real/sub" | awk '{print $1}')" == "$before" && ! -e "$SL/clone" ]] || bad="$bad mutated"
out="$(
    fixture_isolate "$SL/fx" >/dev/null
    ln -s "$SL/outside" "$FIXTURE_MOCK_BIN/evil"
    fixture_mock_command evil 'echo pwned' 2>/dev/null && echo accepted
    fixture_mock_command good 'echo ok' && good
)"
[[ "$out" == ok && "$(cat "$SL/outside")" == outside ]] || bad="$bad mock[$out]"
[[ -z "$(find "$SL/fx/mock-bin" -name '.mock.*')" ]] || bad="$bad mock-temp-left"
if [[ -z "$bad" ]]; then test_pass; else test_fail "accepted:$bad"; fi

test_case "fixture_isolate refuses redirected subdirectories and drops the previous mock PATH"
FR="$TEST_TMP_DIR/fred"
mkdir -p "$FR/r1" "$FR/r2" "$FR/away"
ln -s "$FR/away" "$FR/r1/home"
ln -s "$FR/away" "$FR/r2/xdg"
bad=""
( fixture_isolate "$FR/r1" >/dev/null ) 2>/dev/null && bad="$bad home-link"
( fixture_isolate "$FR/r2" >/dev/null ) 2>/dev/null && bad="$bad xdg-link"
[[ -z "$(find "$FR/away" -mindepth 1)" ]] || bad="$bad wrote-through-link"
out="$(
    fixture_isolate "$FR/a" >/dev/null
    fixture_mock_command only-a 'echo a'
    fixture_isolate "$FR/a" >/dev/null
    printf '%s\n' "$PATH" | tr ':' '\n' | grep -cxF "$FR/a/mock-bin"
    fixture_isolate "$FR/b" >/dev/null
    command -v only-a >/dev/null && echo leaked
    [[ ":$PATH:" != *":$FR/a/mock-bin:"* ]] || echo stale-a
    [[ ":$PATH:" != *":$FR/b/mock-bin:"* ]] || echo has-b
)"
[[ "$out" == $'1\nhas-b' ]] || bad="$bad path[$out]"
if [[ -z "$bad" ]]; then test_pass; else test_fail "$bad"; fi

reap_recorded "$SHARED"/pids.* 2>/dev/null || true

# ------------------------------------------------- Node .test.mjs in parallel
test_case "Node .test.mjs suites: --jobs=1 and --jobs=2 match outcomes, case records, and scrub NODE_OPTIONS"
NT="$TEST_TMP_DIR/node-tree/tests"
make_tree "$NT"
cat > "$NT/unit/test-node-ok.test.mjs" <<'EOF'
import assert from 'node:assert/strict';
import test from 'node:test';

test('node env is isolated under parallel runner', () => {
    assert.equal(process.env.NODE_OPTIONS, undefined);
    assert.notEqual(process.env.NODE_TEST_CONTEXT, 'child');
    assert.ok(process.env.TMPDIR);
    assert.equal(process.env.TMP, process.env.TMPDIR);
    assert.equal(process.env.TEMP, process.env.TMPDIR);
});
EOF
cat > "$NT/unit/test-node-fail.test.mjs" <<'EOF'
import assert from 'node:assert/strict';
import test from 'node:test';

test('node failing case reports fail', () => {
    assert.equal(1, 2);
});
EOF
printf '%s\n' 'unit/test-node-ok.test.mjs' > "$NT/serial-only-suites.txt"
rc1=0; rc2=0
NODE_OPTIONS=--test-name-pattern=zzz NODE_TEST_CONTEXT=child \
    "$RB" "$NT/run-all-tests.sh" --unit --jobs=1 --report-jsonl "$TEST_TMP_DIR/node-s.jsonl" \
    > "$TEST_TMP_DIR/node-s.out" 2>&1 || rc1=$?
NODE_OPTIONS=--test-name-pattern=zzz NODE_TEST_CONTEXT=child \
    "$RB" "$NT/run-all-tests.sh" --unit --jobs=2 --report-jsonl "$TEST_TMP_DIR/node-p.jsonl" \
    > "$TEST_TMP_DIR/node-p.out" 2>&1 || rc2=$?
ns_rows="$(jsonl_rows "$TEST_TMP_DIR/node-s.jsonl" | awk '{print $1, $2, $3}')"
np_rows="$(jsonl_rows "$TEST_TMP_DIR/node-p.jsonl" | awk '{print $1, $2, $3}')"
ns_cases="$(case_rows "$TEST_TMP_DIR/node-s.jsonl")"
np_cases="$(case_rows "$TEST_TMP_DIR/node-p.jsonl")"
# Also verify non-unit .test.mjs entries are rejected by serial-only-suites.txt.
mkdir -p "$NT/smoke"
cp "$NT/unit/test-node-ok.test.mjs" "$NT/smoke/bad.test.mjs"
printf '%s\n' 'smoke/bad.test.mjs' > "$NT/serial-only-suites.txt"
bad_rc=0
"$RB" "$NT/run-all-tests.sh" --unit --jobs=2 > "$TEST_TMP_DIR/node-bad.out" 2>&1 || bad_rc=$?
if [[ "$rc1" -eq 1 && "$rc2" -eq 1 && "$ns_rows" == "$np_rows" && "$ns_cases" == "$np_cases" \
      && "$np_rows" == *"unit/test-node-ok.test.mjs pass 0"* \
      && "$np_rows" == *"unit/test-node-fail.test.mjs fail 1"* \
      && "$np_cases" == *"node env is isolated under parallel runner"$'\t'"pass"* \
      && "$np_cases" == *"node failing case reports fail"$'\t'"fail"* \
      && "$bad_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "rc=$rc1/$rc2 bad_rc=$bad_rc s=[$ns_rows] p=[$np_rows] sc=[$ns_cases] pc=[$np_cases]"
fi

test_case "--report-jsonl succeeds through a traverse-only (0111) ancestor directory under --jobs=2"
if python3 -I -S - "$RB" "$T/run-all-tests.sh" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

bash_bin, runner, tmp_root = sys.argv[1:4]
supports_traverse_only = (
    (sys.platform.startswith("linux") and hasattr(os, "O_PATH")) or
    (sys.platform == "darwin" and hasattr(os, "O_SEARCH"))
)
if not supports_traverse_only:
    sys.exit(0)

base = Path(tmp_root) / "trav-root"
ancestor = base / "no-read-ancestor"
leaf = ancestor / "leaf"
leaf.mkdir(parents=True, mode=0o700)
os.chmod(ancestor, 0o111)
report = leaf / "report.jsonl"
try:
    res = subprocess.run(
        [bash_bin, runner, "--suite=unit/test-p1.sh", "--jobs=2", "--report-jsonl", str(report)],
        capture_output=True, text=True, check=False,
    )
    assert res.returncode == 0, f"rc={res.returncode} out={res.stdout} err={res.stderr}"
    rows = [json.loads(line) for line in report.read_text(encoding="utf-8").splitlines() if line.strip()]
    assert len(rows) == 1 and rows[0]["suite_id"] == "unit/test-p1.sh" and rows[0]["status"] == "pass", rows
finally:
    os.chmod(ancestor, 0o700)
    shutil.rmtree(base, ignore_errors=True)
PY
then
    test_pass
else
    test_fail "parallel runner failed to open --report-jsonl beneath a traverse-only (0111) ancestor"
fi

test_case "serial mode (--jobs=1) ignores a symlink at REPORT_JSONL.logs while --jobs=2 refuses it"
SLOG_DIR="$TEST_TMP_DIR/serial-logs-symlink"
mkdir -p "$SLOG_DIR/away"
SLOG_REPORT="$SLOG_DIR/report.jsonl"
ln -s "$SLOG_DIR/away" "$SLOG_REPORT.logs"
serial_rc=0
parallel_rc=0
"$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=1 --report-jsonl "$SLOG_REPORT" \
    > "$TEST_TMP_DIR/slog-serial.out" 2>&1 || serial_rc=$?
"$RB" "$T/run-all-tests.sh" --suite=unit/test-p1.sh --jobs=2 --report-jsonl "$SLOG_REPORT" \
    > "$TEST_TMP_DIR/slog-parallel.out" 2>&1 || parallel_rc=$?
if [[ "$serial_rc" -eq 0 && "$parallel_rc" -eq 2 && -z "$(find "$SLOG_DIR/away" -mindepth 1)" ]]; then
    test_pass
else
    test_fail "serial_rc=$serial_rc (want 0) parallel_rc=$parallel_rc (want 2)"
fi

test_summary
