#!/usr/bin/env bash
# council-wait.sh: efficient wait on the council completion beacon.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
if [[ "${1:-}" != --fixture-child ]]; then
    exec python3 -S "$PROJECT_ROOT/tests/fixtures/council_timing/supervise.py" "$BASH" "$SCRIPT_DIR/${0##*/}"
fi

source "$SCRIPT_DIR/../helpers/test-framework.sh"

WAIT="$PROJECT_ROOT/scripts/helpers/council-wait.sh"

test_suite "council-wait"

# Guarded runner: captures stdout in $out and exit code in $rc without tripping
# set -e on the helper's intentional non-zero exits (timeout=2, usage=64).
out=""; rc=0
WAIT_CLOCK="$PROJECT_ROOT/tests/fixtures/council_timing/wait-clock.sh"
_clock_wait() {
    BASH_ENV="$WAIT_CLOCK" python3 -S "$PROJECT_ROOT/tests/fixtures/council_timing/bounded-wait.py" \
        "$BASH" "$WAIT" "$@"
}

_runwait() {
    rc=0
    if [[ -n "${WAIT_ENV:-}" ]]; then
        out="$(BASH_ENV="$WAIT_ENV" "$BASH" "$WAIT" "$@" 2>/dev/null)" || rc=$?
    else
        out="$(_clock_wait "$@" 2>/dev/null)" || rc=$?
        if [[ $rc -eq 124 ]]; then
            test_fail "logical-clock waiter exceeded its 5-second wall-clock limit"
            test_summary
        fi
    fi
}

# The waiter's sleep occurs only after it has inspected the selected run. Keep
# this observation hook in the fixture PATH so production code needs no test flag.
_observe_waiter() {
    local bin="$1/wait-bin"
    mkdir -p "$bin"
    cat > "$bin/sleep" <<'SH'
#!/bin/bash
: > "${COUNCIL_WAIT_OBSERVED:?}"
exec /bin/sleep "$@"
SH
    chmod +x "$bin/sleep"
}
_await_observation() {
    local marker="$1" deadline=$((SECONDS + 10))
    until [[ -f "$marker" ]]; do
        (( SECONDS < deadline )) || return 1
        /bin/sleep 0.05
    done
}

_mkrun() { # _mkrun <pool> <run_id> <state> [valid_summary]
    local pool="$1" rid="$2" state="$3" valid="${4:-yes}" rd="$1/$2"
    mkdir -p "$rd"
    jq -n --arg state "$state" --arg rid "$rid" --arg key "${5:-}" --argjson order "${6:-0}" \
        '{state:$state,run_id:$rid,supersede_key:$key,created_order:$order,superseded:false}' > "$rd/run-status.json"
    if [[ "$state" == "finished" ]]; then
        if [[ "$valid" == "yes" ]]; then printf '{"status":"completed","quorum":{"met":true}}\n' > "$rd/summary.json"
        else printf '{bad json' > "$rd/summary.json"; fi
    fi
    printf '%s' "$rd"
}

test_case "finished run prints its summary.json path and exits 0"
pool="$(mktemp -d "$TEST_TMP_DIR/p1.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
_runwait --pool "$pool" --interval 1 --timeout 5
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "rc=$rc out=$out want=$rd/summary.json"; fi

test_case "a running run times out with exit 2 (no false completion)"
pool="$(mktemp -d "$TEST_TMP_DIR/p2.XXXXXX")"
_mkrun "$pool" 20260101-000000-00bbbb running >/dev/null
_runwait --pool "$pool" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "rc=$rc want 2"; fi

test_case "awaits the NEWEST run in the pool, not a stale earlier one"
pool="$(mktemp -d "$TEST_TMP_DIR/p3.XXXXXX")"
_mkrun "$pool" 20260101-000000-00aaaa finished >/dev/null      # stale older, finished
_mkrun "$pool" 20260101-010000-00cccc running >/dev/null       # newest, still running
_runwait --pool "$pool" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "picked the stale finished run (rc=$rc, expected timeout on newest-running)"; fi

test_case "a finished beacon with torn/invalid summary.json is not reported complete"
pool="$(mktemp -d "$TEST_TMP_DIR/p4.XXXXXX")"
_mkrun "$pool" 20260101-000000-00dddd finished no >/dev/null   # finished state but bad summary
_runwait --pool "$pool" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "reported complete on invalid summary (rc=$rc)"; fi

test_case "repairing an old summary preserves the keyed settle hold"
pool="$(mktemp -d "$TEST_TMP_DIR/repair.XXXXXX")"
repair_key=repair:summary
cat > "$pool/repair-after-poll" <<'SH'
#!/bin/bash
set -e
case "$1" in
    1)
        printf '{"status":"completed"}\n' > "$COUNCIL_WAIT_OLD/summary.json"
        printf '{"state":"finished","run_id":"%s","supersede_key":"repair:summary","created_order":1}\n' \
            "${COUNCIL_WAIT_OLD##*/}" > "$COUNCIL_WAIT_OLD/run-status.json"
        ;;
    2)
        mkdir "$COUNCIL_WAIT_NEW"
        printf '{"state":"running","run_id":"%s","supersede_key":"repair:summary","created_order":2}\n' \
            "${COUNCIL_WAIT_NEW##*/}" > "$COUNCIL_WAIT_NEW/run-status.json"
        ;;
    3)
        printf '{"status":"completed"}\n' > "$COUNCIL_WAIT_NEW/summary.json"
        printf '{"state":"finished","run_id":"%s","supersede_key":"repair:summary","created_order":2}\n' \
            "${COUNCIL_WAIT_NEW##*/}" > "$COUNCIL_WAIT_NEW/run-status.json"
        ;;
esac
SH
chmod +x "$pool/repair-after-poll"
repair_ok=yes
for state in finished unknown; do
    scenario="$pool/$state"
    old="$(_mkrun "$scenario" 20260101-000000-aaaaaa "$state" no "$repair_key" 1)"
    printf '{torn' > "$old/summary.json"
    new="$scenario/20260101-000001-bbbbbb"
    COUNCIL_WAIT_POLL_ACTION="$pool/repair-after-poll" COUNCIL_WAIT_OLD="$old" COUNCIL_WAIT_NEW="$new" \
        _runwait --pool "$scenario" --supersede-key "$repair_key" --settle 8 --interval 1 --timeout 12
    [[ "$rc" == 0 && "$out" == "$new/summary.json" ]] || repair_ok=no
done
if [[ "$repair_ok" == yes ]]; then
    test_pass
else
    test_fail "an invalid summary or unknown beacon impersonated a running round"
fi

test_case "returns promptly when the run flips to finished mid-wait"
pool="$(mktemp -d "$TEST_TMP_DIR/p5.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-020000-00eeee running)"
finish_run="$TEST_TMP_DIR/finish-run"
cat > "$finish_run" <<'SH'
#!/bin/bash
set -e
[[ "$1" == 1 ]] || exit 0
printf '{"status":"completed"}\n' > "$COUNCIL_WAIT_RUN/summary.json"
printf '{"state":"finished","run_id":"%s"}\n' "${COUNCIL_WAIT_RUN##*/}" > "$COUNCIL_WAIT_RUN/run-status.json"
: > "$COUNCIL_WAIT_PUBLISHED"
SH
chmod +x "$finish_run"
start=$(date +%s)
COUNCIL_WAIT_POLL_ACTION="$finish_run" COUNCIL_WAIT_RUN="$rd" COUNCIL_WAIT_PUBLISHED="$pool/published" \
    _runwait --pool "$pool" --interval 1 --timeout 20
elapsed=$(( $(date +%s) - start ))
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" && $elapsed -lt 15 ]]; then test_pass; else test_fail "rc=$rc elapsed=${elapsed}s out=$out"; fi

test_case "--supersede-key resolves the pool's latest-<slug> pointer"
pool="$(mktemp -d "$TEST_TMP_DIR/p6.XXXXXX")"
source "$PROJECT_ROOT/scripts/lib/council.sh" 2>/dev/null || true
key="2947:CP2"
if ! declare -f council_supersede_key_slug >/dev/null 2>&1; then
    test_fail "council_supersede_key_slug unavailable; cannot verify producer parity"
    # Later independent fixtures still need their pointer setup to reach summary.
    slug="$(printf '%s' "$key" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-64)-$(printf '%s' "$key" | cksum | cut -d' ' -f1)"
else
    slug="$(council_supersede_key_slug "$key")"
    cp2rd="$(_mkrun "$pool" 20260101-030000-00f111 finished yes "$key")"
    _mkrun "$pool" 20260101-040000-00f222 running yes "$key" >/dev/null  # Fallback sees this newer same-key round.
    printf '%s\n' 20260101-030000-00f111 > "$pool/latest-$slug"
    _runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 5
    if [[ $rc -eq 0 && "$out" == "$cp2rd/summary.json" ]]; then test_pass; else test_fail "key pointer not honored: rc=$rc out=$out want=$cp2rd/summary.json"; fi
fi

test_case "--run-dir waits on a specific run dir"
pool="$(mktemp -d "$TEST_TMP_DIR/p7.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-050000-00f333 finished)"
_runwait --run-dir "$rd" --interval 1 --timeout 5
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "rc=$rc out=$out"; fi

test_case "argument errors exit 64"
r1=bad r2=bad r3=bad
_runwait --pool /x --run-dir /y; [[ $rc -eq 64 ]] && r1=ok
_runwait;                        [[ $rc -eq 64 ]] && r2=ok
_runwait --pool /x --interval abc; [[ $rc -eq 64 ]] && r3=ok
if [[ "$r1" == ok && "$r2" == ok && "$r3" == ok ]]; then test_pass; else test_fail "usage guards: $r1/$r2/$r3"; fi

test_case "a poll interval larger than the deadline cannot extend the wait"
pool="$(mktemp -d "$TEST_TMP_DIR/deadline.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa running)"
if python3 - "$WAIT" "$rd" <<'PY'
import os, signal, subprocess, sys, time
started = time.monotonic()
child = subprocess.Popen(["/bin/bash",sys.argv[1],"--run-dir",sys.argv[2],"--interval","6","--timeout","1"],stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=os.setpgrp)
try:
    child.communicate(timeout=5)
except subprocess.TimeoutExpired:
    os.killpg(child.pid,signal.SIGKILL)
    child.communicate()
    sys.exit(1)
sys.exit(0 if child.returncode == 2 and time.monotonic()-started < 4 else 1)
PY
then test_pass; else test_fail "interval extended the one-second deadline"; fi

test_case "leading zeros remain decimal and oversized integers reject"
pool="$(mktemp -d "$TEST_TMP_DIR/decimal.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
_runwait --run-dir "$rd" --timeout 08 --interval 09
decimal_rc="$rc"
_runwait --run-dir "$rd" --timeout 999999999999999999999999
if [[ "$decimal_rc" == 0 && "$rc" == 64 ]]; then test_pass; else test_fail "decimal=$decimal_rc oversized=$rc"; fi

test_case "since uses immutable UTC run creation time, not directory mtime"
pool="$(mktemp -d "$TEST_TMP_DIR/since.XXXXXX")"
_mkrun "$pool" 20260101-000000-00aaaa finished >/dev/null
_runwait --pool "$pool" --since 1767312000 --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "selected a stale run with fresh directory mtime"; fi

test_case "since also filters a stale keyed pointer"
pool="$(mktemp -d "$TEST_TMP_DIR/key-since.XXXXXX")"
_mkrun "$pool" 20260101-000000-00aaaa finished yes "$key" >/dev/null
printf '%s\n' 20260101-000000-00aaaa > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --since 1767312000 --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "key pointer bypassed since"; fi

test_case "a stale-only pool remains excluded while polling until its deadline"
pool="$(mktemp -d "$TEST_TMP_DIR/since-poll.XXXXXX")"
_mkrun "$pool" 20200101-000000-00aaaa finished >/dev/null
_runwait --pool "$pool" --since 1735689600 --interval 1 --timeout 2
if [[ "$rc" == 2 && -z "$out" ]]; then test_pass; else test_fail "stale-only pool completed: rc=$rc out=$out"; fi

test_case "same-second creation order beats a reversed PID suffix"
pool="$(mktemp -d "$TEST_TMP_DIR/order.XXXXXX")"
_mkrun "$pool" 20260101-000000-ffffff finished yes '' 1 >/dev/null
_mkrun "$pool" 20260101-000000-000001 running yes '' 2 >/dev/null
_runwait --pool "$pool" --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "selected the older finished PID"; fi

test_case "an absent supersede key cannot select an unrelated finished round"
pool="$(mktemp -d "$TEST_TMP_DIR/key-missing.XXXXXX")"
_mkrun "$pool" 20260101-000000-00aaaa finished yes unrelated >/dev/null
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "selected an unrelated key"; fi

test_case "a stale pointer can resolve the newest matching nonsuperseded beacon"
pool="$(mktemp -d "$TEST_TMP_DIR/key-fallback.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished yes "$key" 2)"
printf '%s\n' nonexistent > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 3
if [[ "$rc" == 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "matching fallback failed"; fi

test_case "keyed waiting follows a newer matching pointer during the wait"
pool="$(mktemp -d "$TEST_TMP_DIR/key-flip.XXXXXX")"
_mkrun "$pool" 20260101-000000-00aaaa running yes "$key" 1 >/dev/null
rd="$(_mkrun "$pool" 20260101-000001-00bbbb finished yes "$key" 2)"
printf '%s\n' 20260101-000000-00aaaa > "$pool/latest-$slug"
cat > "$pool/flip-pointer" <<'SH'
#!/bin/bash
[[ "$1" == 1 ]] || exit 0
printf '%s\n' 20260101-000001-00bbbb > "$COUNCIL_WAIT_POINTER"
SH
chmod +x "$pool/flip-pointer"
COUNCIL_WAIT_POLL_ACTION="$pool/flip-pointer" COUNCIL_WAIT_POINTER="$pool/latest-$slug" \
    _runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 4
if [[ "$rc" == 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "remained latched on older keyed run"; fi

test_case "keyed polling follows an earlier finished pointer despite a newer running round"
pool="$(mktemp -d "$TEST_TMP_DIR/key-flip-earlier.XXXXXX")"
_mkrun "$pool" 20260101-050000-00f501 running yes "$key" 2 >/dev/null
rd="$(_mkrun "$pool" 20260101-040000-00f500 finished yes "$key" 1)"
printf '%s\n' 20260101-050000-00f501 > "$pool/latest-$slug"
# Observe the actual running-state check on the initial running round.
real_jq="$(command -v jq)"
barrier_bin="$pool/bin"; mkdir -p "$barrier_bin"
observed="$pool/initial-running-observed"; flipped="$pool/pointer-flipped"
cat > "$barrier_bin/jq" <<'SH'
#!/bin/bash
"$WAITER_REAL_JQ" "$@"
result=$?
last=""; running_filter=no
for arg in "$@"; do
    [[ "$arg" != *'.state == "running"'* ]] || running_filter=yes
    last="$arg"
done
if [[ "$result" == 0 && "$running_filter" == yes && "$last" == "$WAITER_RUNNING_STATUS" ]]; then
    : > "$WAITER_INITIAL_OBSERVED"
fi
exit "$result"
SH
chmod +x "$barrier_bin/jq"
# A pool scan keeps selecting the newer running round after this pointer changes.
# Change it at the poll boundary, after the real jq state read.
cat > "$barrier_bin/flip" <<'SH'
#!/bin/bash
set -e
[[ "$1" == 1 ]] || exit 0
[[ -f "$WAITER_INITIAL_OBSERVED" ]]
printf '%s\n' 20260101-040000-00f500 > "$WAITER_POINTER.next"
mv "$WAITER_POINTER.next" "$WAITER_POINTER"
: > "$WAITER_POINTER_FLIPPED"
SH
chmod +x "$barrier_bin/flip"
PATH="$barrier_bin:$PATH" WAITER_REAL_JQ="$real_jq" \
    WAITER_RUNNING_STATUS="$pool/20260101-050000-00f501/run-status.json" \
    WAITER_INITIAL_OBSERVED="$observed" WAITER_POINTER="$pool/latest-$slug" \
    WAITER_POINTER_FLIPPED="$flipped" COUNCIL_WAIT_POLL_ACTION="$barrier_bin/flip" \
    _runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 6
flip_rc=0
[[ "$rc" != 94 ]] || flip_rc=94
if [[ "$flip_rc" == 0 && -f "$observed" && -f "$flipped" && "$rc" == 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "earlier pointer flip not honored: barrier=$flip_rc rc=$rc out=$out want=$rd/summary.json"; fi

test_case "a key pointer cannot leave its pool or accept a symlinked run"
parent="$(mktemp -d "$TEST_TMP_DIR/outside.XXXXXX")"
pool="$parent/pool"; mkdir -p "$pool"
rd="$(_mkrun "$parent" 20260101-000000-00aaaa finished yes "$key")"
printf '%s\n' ../20260101-000000-00aaaa > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
outside_rc="$rc"
ln -s "$rd" "$pool/20260101-000000-00aaaa"
printf '%s\n' 20260101-000000-00aaaa > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
if [[ "$outside_rc" == 2 && "$rc" == 2 ]]; then test_pass; else test_fail "outside=$outside_rc symlink=$rc"; fi

test_case "superseded keyed beacons do not advertise current completion"
pool="$(mktemp -d "$TEST_TMP_DIR/superseded.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished yes "$key")"
jq '.superseded=true' "$rd/run-status.json" > "$rd/status-next.json"
mv "$rd/status-next.json" "$rd/run-status.json"
printf '%s\n' 20260101-000000-00aaaa > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "selected a superseded run"; fi

test_case "summary must be one object with matching optional run identity"
pool="$(mktemp -d "$TEST_TMP_DIR/summary.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
bad=0
for record in '[{"status":"completed"}]' '{"status":"completed"} {"status":"completed"}' '{"status":"completed","run_id":"wrong"}' '{}'; do
    printf '%s\n' "$record" > "$rd/summary.json"
    _runwait --run-dir "$rd" --timeout 0
    [[ "$rc" == 2 ]] || bad=$((bad+1))
done
if [[ "$bad" == 0 ]]; then test_pass; else test_fail "$bad invalid summaries admitted"; fi

test_case "a beacon from another run cannot complete this directory"
pool="$(mktemp -d "$TEST_TMP_DIR/beacon.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
printf '%s\n' '{"state":"finished","run_id":"wrong"}' > "$rd/run-status.json"
_runwait --run-dir "$rd" --timeout 0
if [[ "$rc" == 2 ]]; then test_pass; else test_fail "foreign beacon admitted"; fi

test_case "pool-only filters cannot silently apply to an explicit run directory"
_runwait --run-dir /x --since 1
since_rc="$rc"
_runwait --run-dir /x --supersede-key x
if [[ "$since_rc" == 64 && "$rc" == 64 ]]; then test_pass; else test_fail "ignored pool-only filter"; fi

test_case "actual atomic writer and supersession select the current same-second round"
pool="$(mktemp -d "$TEST_TMP_DIR/writer.XXXXXX")"
old="$pool/20260101-000000-ffffff"; current="$pool/20260101-000000-000001"
mkdir -p "$old" "$current"
writer="$PROJECT_ROOT/scripts/helpers/council-run-state.py"
printf '%s\n' '{"status":"completed","run_id":"20260101-000000-ffffff"}' > "$old/summary.json"
jq -n --arg key "$key" '{state:"finished",run_id:"20260101-000000-ffffff",supersede_key:$key}' | python3 "$writer" write "$old"
jq -n --arg key "$key" '{state:"running",run_id:"20260101-000000-000001",supersede_key:$key}' | python3 "$writer" write "$current"
python3 "$writer" supersede "$pool" "$current" "$key" "latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
running_rc="$rc"
printf '%s\n' '{"status":"partial","run_id":"20260101-000000-000001"}' > "$current/summary.json"
jq -n --arg key "$key" '{state:"finished",run_id:"20260101-000000-000001",supersede_key:$key}' | python3 "$writer" write "$current"
# This checks artifact identity, not a zero-second deadline boundary.
_runwait --pool "$pool" --supersede-key "$key" --timeout 3
if [[ "$running_rc" == 2 && "$rc" == 0 && "$out" == "$current/summary.json" ]]; then test_pass; else test_fail "running=$running_rc finished=$rc output=$out"; fi

test_case "an expired partial scan cannot return an older finished summary"
pool="$(mktemp -d "$TEST_TMP_DIR/large-pool.XXXXXX")"
if python3 - "$WAIT" "$pool" <<'PY'
import json, os, signal, subprocess, sys
from pathlib import Path
pool=Path(sys.argv[2])
for index in range(1,1501):
    rid="20260101-000000-"+format(index,"06x")
    directory=pool/rid
    directory.mkdir()
    (directory/"run-status.json").write_text(json.dumps({"state":"running" if index==1500 else "finished","run_id":rid,"created_order":index}))
    (directory/"summary.json").write_text(json.dumps({"status":"completed","run_id":rid}))
child=subprocess.Popen(["/bin/bash",sys.argv[1],"--pool",str(pool),"--timeout","1"],stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=os.setpgrp)
try:
    output,_=child.communicate(timeout=5)
except subprocess.TimeoutExpired:
    os.killpg(child.pid,signal.SIGKILL)
    child.communicate()
    sys.exit(1)
sys.exit(0 if child.returncode==2 and not output else 1)
PY
then test_pass; else test_fail "partial scan reported a stale completion"; fi

test_case "explicit trailing-slash run directories preserve their valid identity"
pool="$(mktemp -d "$TEST_TMP_DIR/trailing.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
_runwait --run-dir "$rd/" --timeout 3
if [[ "$rc" == 0 && "$out" == "$rd//summary.json" ]]; then test_pass; else test_fail "trailing slash lost run identity"; fi

test_case "an explicit relative run directory resolves identity without changing the output path"
pool="$(mktemp -d "$TEST_TMP_DIR/relative.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-000000-00aaaa finished)"
rc=0
out="$(cd -- "$rd" && /bin/bash "$WAIT" --run-dir . --timeout 3 2>/dev/null)" || rc=$?
if [[ "$rc" == 0 && "$out" == './summary.json' ]]; then test_pass; else test_fail "relative directory lost run identity"; fi

# The runner's default pool nests runs as councils/session-<slug>/<run_id>/.
test_case "a finished run in a session sub-pool returns immediately (sail-cruisey #3011)"
pool="$(mktemp -d "$TEST_TMP_DIR/session.XXXXXX")"
rd="$(_mkrun "$pool/session-abc-123" 20260101-000000-00aaaa finished yes "" 1)"
start=$SECONDS
_runwait --pool "$pool" --interval 1 --timeout 20
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" && $(( SECONDS - start )) -lt 5 ]]; then test_pass; else test_fail "rc=$rc out=$out elapsed=$(( SECONDS - start ))s"; fi

test_case "--supersede-key honors a session sub-pool's latest pointer"
pool="$(mktemp -d "$TEST_TMP_DIR/session-key.XXXXXX")"
rd="$(_mkrun "$pool/session-abc-123" 20260101-000000-00aaaa finished yes "$key" 1)"
printf '%s\n' 20260101-000000-00aaaa > "$pool/session-abc-123/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 5
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "rc=$rc out=$out"; fi

test_case "the runner's shared-pool pointer resolves into its session sub-pool"
pool="$(mktemp -d "$TEST_TMP_DIR/session-shared.XXXXXX")"
rd="$(_mkrun "$pool/session-abc-123" 20260101-000000-00aaaa finished yes "$key" 1)"
printf '%s\n' 20260101-000000-00aaaa > "$pool/session-abc-123/latest-$slug"
if declare -f council_publish_shared_pool_pointer >/dev/null 2>&1; then
    council_publish_shared_pool_pointer "$pool/session-abc-123" "$key"
    pointer="$(cat "$pool/latest-$slug" 2>/dev/null || true)"
    # Without the sub-pool's own pointer, only the shared pointer can resolve it.
    rm -f "$pool/session-abc-123/latest-$slug"
    _runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 5
    if [[ "$pointer" == "session-abc-123/20260101-000000-00aaaa" && $rc -eq 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "pointer=$pointer rc=$rc out=$out"; fi
else
    test_fail "council_publish_shared_pool_pointer unavailable"
fi

test_case "same-second pointers cannot select a finished round over a running one"
pool="$(mktemp -d "$TEST_TMP_DIR/session-same-second.XXXXXX")"
older="$(_mkrun "$pool/session-older-1" 20260101-000000-ffaaaa finished yes "$key" 1)"
newer="$(_mkrun "$pool/session-newer-2" 20260101-000000-00bbbb running yes "$key" 1)"
printf '%s\n' "${older##*/}" > "$pool/session-older-1/latest-$slug"
printf '%s\n' "${newer##*/}" > "$pool/session-newer-2/latest-$slug"
printf '%s\n' "session-newer-2/${newer##*/}" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "older finished run overrode the shared pointer: rc=$rc out=$out"; fi

test_case "a stale shared pointer cannot select a finished same-second round"
pool="$(mktemp -d "$TEST_TMP_DIR/session-stale-shared.XXXXXX")"
older="$(_mkrun "$pool/session-older-1" 20260101-000000-00aaaa finished yes "$key" 1)"
newer="$(_mkrun "$pool/session-newer-2" 20260101-000000-ffbbbb running yes "$key" 1)"
printf '%s\n' "${older##*/}" > "$pool/session-older-1/latest-$slug"
printf '%s\n' "${newer##*/}" > "$pool/session-newer-2/latest-$slug"
printf '%s\n' "session-older-1/${older##*/}" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "stale shared pointer selected an old summary: rc=$rc out=$out"; fi

test_case "matching shared and session pointers remain unambiguous"
pool="$(mktemp -d "$TEST_TMP_DIR/session-matching-pointers.XXXXXX")"
rd="$(_mkrun "$pool/session-aaa-1" 20260101-000000-00aaaa finished yes "$key" 1)"
printf '%s\n' "${rd##*/}" > "$pool/session-aaa-1/latest-$slug"
printf '%s\n' "session-aaa-1/${rd##*/}" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 2
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" ]]; then test_pass; else test_fail "matching pointers became ambiguous: rc=$rc out=$out"; fi

test_case "ambiguous completed pointers report recovery through an explicit run directory"
pool="$(mktemp -d "$TEST_TMP_DIR/session-ambiguous-complete.XXXXXX")"
first="$(_mkrun "$pool/session-aaa-1" 20260101-000000-00aaaa finished yes "$key" 1)"
second="$(_mkrun "$pool/session-bbb-2" 20260101-000000-ffbbbb finished yes "$key" 1)"
printf '%s\n' "${first##*/}" > "$pool/session-aaa-1/latest-$slug"
printf '%s\n' "${second##*/}" > "$pool/session-bbb-2/latest-$slug"
printf '%s\n' "session-aaa-1/${first##*/}" > "$pool/latest-$slug"
ambiguous_rc=0
ambiguous_out="$(_clock_wait --pool "$pool" --supersede-key "$key" --timeout 1 2>"$pool/wait.stderr")" || ambiguous_rc=$?
_runwait --run-dir "$second" --timeout 2
if [[ "$ambiguous_rc" -eq 2 && -z "$ambiguous_out" && $rc -eq 0 && "$out" == "$second/summary.json" ]] && grep -qF 'ambiguous runs created in the same UTC second' "$pool/wait.stderr"; then test_pass; else test_fail "ambiguous=$ambiguous_rc explicit=$rc out=$out"; fi

test_case "an unambiguously newer keyed round supersedes older timestamp ambiguity"
pool="$(mktemp -d "$TEST_TMP_DIR/session-newest-after-tie.XXXXXX")"
first="$(_mkrun "$pool/session-aaa-1" 20260101-000000-00aaaa finished yes "$key" 1)"
second="$(_mkrun "$pool/session-bbb-2" 20260101-000000-ffbbbb finished yes "$key" 1)"
newest="$(_mkrun "$pool/session-ccc-3" 20260101-000001-00cccc finished yes "$key" 1)"
printf '%s\n' "${first##*/}" > "$pool/session-aaa-1/latest-$slug"
printf '%s\n' "${second##*/}" > "$pool/session-bbb-2/latest-$slug"
printf '%s\n' "${newest##*/}" > "$pool/session-ccc-3/latest-$slug"
printf '%s\n' "session-aaa-1/${first##*/}" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 3
if [[ $rc -eq 0 && "$out" == "$newest/summary.json" ]]; then test_pass; else test_fail "older ambiguity hid the newest keyed round: rc=$rc out=$out"; fi

test_case "unkeyed pools also refuse indistinguishable creation times"
pool="$(mktemp -d "$TEST_TMP_DIR/session-unkeyed-tie.XXXXXX")"
_mkrun "$pool/session-aaa-1" 20260101-000000-00aaaa finished yes "" 1 >/dev/null
_mkrun "$pool/session-bbb-2" 20260101-000000-ffbbbb running yes "" 1 >/dev/null
_runwait --pool "$pool" --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "unkeyed timestamp tie selected a finished round: rc=$rc out=$out"; fi

test_case "the newest run across session sub-pools wins over a stale finished one"
pool="$(mktemp -d "$TEST_TMP_DIR/session-newest.XXXXXX")"
_mkrun "$pool/session-aaa-1" 20260101-000000-00aaaa finished yes "" 9 >/dev/null
_mkrun "$pool/session-bbb-2" 20260101-010000-00bbbb running yes "" 1 >/dev/null
_runwait --pool "$pool" --interval 1 --timeout 2
if [[ $rc -eq 2 ]]; then test_pass; else test_fail "selected the stale finished run: rc=$rc out=$out"; fi

test_case "a shared pointer cannot escape its pool or follow a symlinked sub-pool"
parent="$(mktemp -d "$TEST_TMP_DIR/session-escape.XXXXXX")"
pool="$parent/pool"; mkdir -p "$pool"
outside="$(_mkrun "$parent/session-out-1" 20260101-000000-00aaaa finished yes "$key" 1)"
printf '%s\n' "session-x/../../session-out-1/20260101-000000-00aaaa" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
escape_rc="$rc"
ln -s "$parent/session-out-1" "$pool/session-out-1"
printf '%s\n' "session-out-1/20260101-000000-00aaaa" > "$pool/latest-$slug"
_runwait --pool "$pool" --supersede-key "$key" --timeout 0
symlink_rc="$rc"
rm -f "$pool/latest-$slug"
_runwait --pool "$pool" --timeout 0
if [[ "$escape_rc" == 2 && "$symlink_rc" == 2 && "$rc" == 2 ]]; then test_pass; else test_fail "escape=$escape_rc symlink=$symlink_rc scan=$rc (outside=$outside)"; fi

test_case "a keyed wait started before the next round publishes returns that round, not the previous one"
pool="$(mktemp -d "$TEST_TMP_DIR/settle-next.XXXXXX")"
prev="$(_mkrun "$pool" 20260101-172823-00aaaa finished yes "$key" 1)"
printf '%s\n' 20260101-172823-00aaaa > "$pool/latest-$slug"
_observe_waiter "$pool"
observed="$pool/observed"
running_observed="$pool/running-observed"
next_run="$pool/20260101-173700-00bbbb"
real_jq="$(command -v jq)"
cat > "$pool/wait-bin/jq" <<'SH'
#!/bin/bash
rc=0
"${COUNCIL_WAIT_REAL_JQ:?}" "$@" || rc=$?
if [[ "${!#}" == "${COUNCIL_WAIT_NEXT_RUN:?}/run-status.json" && "$*" == *'.state == "'* ]] &&
        "${COUNCIL_WAIT_REAL_JQ}" -e '.state == "running"' "${!#}" >/dev/null; then
    # Finish between the state read and its caller consuming the result. The
    # waiter must retain a running observation even across that transition.
    : > "${COUNCIL_WAIT_RUNNING_OBSERVED:?}"
    deadline=$((SECONDS + 10))
    until [[ -e "${COUNCIL_WAIT_NEXT_RUN}/published" ]]; do
        (( SECONDS < deadline )) || exit 94
        /bin/sleep 0.01
    done
fi
exit "$rc"
SH
cat > "$pool/wait-bin/sleep" <<'SH'
#!/bin/bash
: > "${COUNCIL_WAIT_OBSERVED:?}"
if [[ -e "${COUNCIL_WAIT_NEXT_RUN:?}/published" ]]; then
    count=0
    [[ ! -f "${COUNCIL_WAIT_OBSERVED}.after-completion" ]] ||
        read -r count < "${COUNCIL_WAIT_OBSERVED}.after-completion"
    count=$((count + 1))
    printf '%s\n' "$count" > "${COUNCIL_WAIT_OBSERVED}.after-completion"
    (( count <= 1 )) || exit 93
fi
exec /bin/sleep "$@"
SH
chmod +x "$pool/wait-bin/jq" "$pool/wait-bin/sleep"
( observation_rc=0; _await_observation "$observed" || observation_rc=$?
  next="$(_mkrun "$pool" 20260101-173700-00bbbb running yes "$key" 2)"
  printf '%s\n' 20260101-173700-00bbbb > "$pool/latest-$slug"
  _await_observation "$running_observed" || observation_rc=$?
  printf '{"status":"completed"}\n' > "$next/summary.json"
  printf '{"state":"finished","run_id":"20260101-173700-00bbbb","supersede_key":"%s"}\n' "$key" > "$next/run-status.json"
  : > "$next/published"
  exit "$observation_rc" ) &
next_pid=$!
PATH="$pool/wait-bin:$PATH" COUNCIL_WAIT_OBSERVED="$observed" \
    COUNCIL_WAIT_REAL_JQ="$real_jq" COUNCIL_WAIT_NEXT_RUN="$next_run" \
    COUNCIL_WAIT_RUNNING_OBSERVED="$running_observed" \
    WAIT_ENV=/dev/null _runwait --pool "$pool" --supersede-key "$key" --interval 1 --timeout 30
publish_rc=0; wait "$next_pid" 2>/dev/null || publish_rc=$?
if [[ "$publish_rc" -eq 0 && -f "$running_observed" && $rc -eq 0 && "$out" == "$pool/20260101-173700-00bbbb/summary.json" ]]; then test_pass; else test_fail "rc=$rc out=$out (previous round: $prev)"; fi

test_case "a keyed round finished at first sight returns after the settle window"
pool="$(mktemp -d "$TEST_TMP_DIR/settle-only.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-172823-00aaaa finished yes "$key" 1)"
printf '%s\n' 20260101-172823-00aaaa > "$pool/latest-$slug"
start=$SECONDS
WAIT_ENV=/dev/null _runwait --pool "$pool" --supersede-key "$key" --settle 2 --interval 1 --timeout 30
elapsed=$(( SECONDS - start ))
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" && $elapsed -ge 2 ]]; then test_pass; else test_fail "rc=$rc elapsed=${elapsed}s out=$out"; fi

test_case "--since skips the settle hold"
pool="$(mktemp -d "$TEST_TMP_DIR/settle-since.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-172823-00aaaa finished yes "$key" 1)"
printf '%s\n' 20260101-172823-00aaaa > "$pool/latest-$slug"
_observe_waiter "$pool"
observed="$pool/observed"
PATH="$pool/wait-bin:$PATH" COUNCIL_WAIT_OBSERVED="$observed" \
    WAIT_ENV=/dev/null _runwait --pool "$pool" --supersede-key "$key" --since 1767288000 --interval 1 --timeout 30
if [[ $rc -eq 0 && "$out" == "$rd/summary.json" && ! -e "$observed" ]]; then test_pass; else test_fail "rc=$rc slept=$([[ -e "$observed" ]] && echo yes || echo no) out=$out"; fi

test_case "--background waits past the default bound's role and rejects --timeout"
pool="$(mktemp -d "$TEST_TMP_DIR/background.XXXXXX")"
rd="$(_mkrun "$pool" 20260101-020000-00eeee running)"
observed="$pool/observed"
COUNCIL_WAIT_POLL_ACTION="$finish_run" COUNCIL_WAIT_RUN="$rd" COUNCIL_WAIT_PUBLISHED="$observed" \
    _runwait --pool "$pool" --interval 1 --background
bg_rc=$rc bg_out=$out
publish_rc=0
[[ "$bg_rc" != 94 ]] || publish_rc=94
_runwait --pool "$pool" --background --timeout 5
if [[ "$publish_rc" -eq 0 && -f "$observed" && $bg_rc -eq 0 && "$bg_out" == "$rd/summary.json" && $rc -eq 64 ]]; then test_pass; else test_fail "bg_rc=$bg_rc bg_out=$bg_out conflict_rc=$rc"; fi

test_case "a timeout says the round may still be running and how to re-arm"
pool="$(mktemp -d "$TEST_TMP_DIR/timeout-hint.XXXXXX")"
_mkrun "$pool" 20260101-000000-00bbbb running >/dev/null
err="$(bash "$WAIT" --pool "$pool" --interval 1 --timeout 1 2>&1 >/dev/null)" && trc=0 || trc=$?
if [[ $trc -eq 2 && "$err" == *"re-run the same command"* && "$err" == *"--background"* ]]; then test_pass; else test_fail "rc=$trc err=$err"; fi

test_case "usage documents --settle and --background"
help="$(bash "$WAIT" --help)"
if [[ "$help" == *"--settle SECONDS"* && "$help" == *"--background"* && "$help" == *"previous round"* ]]; then test_pass; else test_fail "help: $help"; fi

test_summary
