#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: agent lifecycle and event-monitor contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   agent-lifecycle-events
#   lifecycle-events-498
#   event-monitor

octo_groups=(agent-lifecycle-events lifecycle-events-498 event-monitor)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
agent-lifecycle-events)
# Regression coverage for agent lifecycle events and optional observer hook.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

log() { :; }
octo_provider_identity_from_agent_type() { printf '%s\n' "${1%%-*}"; }
get_agent_model() { printf '%s\n' "fixture-model"; }
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/events.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/spawn.sh"

MONOTONIC_PYTHON=$(command -v python3)
monotonic_millis() {
  "$MONOTONIC_PYTHON" -c 'import time; print(time.monotonic_ns() // 1000000)'
}

test_suite "agent lifecycle events"

TEST_TMP_DIR="/tmp/octopus-tests-$$"
mkdir -p "$TEST_TMP_DIR"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
TMP_DIR="$TEST_TMP_DIR"

RESULTS_DIR="$TMP_DIR/results"
WORKSPACE_DIR="$TMP_DIR/workspace"
OCTO_EVENT_LOG="$TMP_DIR/events.jsonl"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR"

cat > "$TMP_DIR/hook.sh" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'argv=%s\n' "$1"
  printf 'event=%s\n' "$OCTOPUS_AGENT_HOOK_EVENT"
  printf 'event_name=%s\n' "$OCTOPUS_AGENT_EVENT_NAME"
  printf 'provider=%s\n' "$OCTOPUS_AGENT_PROVIDER"
  printf 'agent=%s\n' "$OCTOPUS_AGENT_TYPE"
  printf 'task=%s\n' "$OCTOPUS_AGENT_TASK_ID"
  printf 'role=%s\n' "$OCTOPUS_AGENT_ROLE"
  printf 'phase=%s\n' "$OCTOPUS_AGENT_PHASE"
  printf 'pid=%s\n' "$OCTOPUS_AGENT_PID"
  printf 'result=%s\n' "$OCTOPUS_AGENT_RESULT_FILE"
  printf 'results_dir=%s\n' "$OCTOPUS_AGENT_RESULTS_DIR"
  printf 'workspace=%s\n' "$OCTOPUS_AGENT_WORKSPACE_DIR"
  printf 'exit=%s\n' "$OCTOPUS_AGENT_EXIT_CODE"
  printf 'status=%s\n' "$OCTOPUS_AGENT_STATUS"
  printf 'root=%s\n' "$OCTOPUS_AGENT_ROOT_SESSION_ID"
  printf 'parent=%s\n' "$OCTOPUS_AGENT_PARENT_SESSION_ID"
} >> "$HOOK_CAPTURE"
echo noisy stdout
echo noisy stderr >&2
HOOK
chmod +x "$TMP_DIR/hook.sh"

cat > "$TMP_DIR/fail-hook.sh" <<'HOOK'
#!/usr/bin/env bash
echo failing hook
exit 42
HOOK
chmod +x "$TMP_DIR/fail-hook.sh"

test_case "lifecycle event writes OCTO_EVENT_LOG and optional hook metadata"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/hook.sh"
export OCTOPUS_AGENT_LIFECYCLE_HOOK_LOG="$TMP_DIR/hook.log"
export HOOK_CAPTURE="$TMP_DIR/capture.txt"
export CRABFLEET_ROOT_SESSION_ID="IS-ROOT"
export CRABFLEET_PARENT_SESSION_ID="IS-PARENT"
stdout="$(_octopus_agent_lifecycle_event "spawned" "codex-standard" "task-1" "developer" "tangle" "12345" "$RESULTS_DIR/codex-task-1.md" "" "running")"
if [[ -z "$stdout" ]] && \
   grep -q '"event":"agent.spawned"' "$OCTO_EVENT_LOG" && \
   grep -q '"agent_type":"codex-standard"' "$OCTO_EVENT_LOG" && \
   grep -q '"provider":"codex"' "$OCTO_EVENT_LOG" && \
   grep -q '^argv=spawned$' "$HOOK_CAPTURE" && \
   grep -q '^event_name=agent.spawned$' "$HOOK_CAPTURE" && \
   grep -q '^provider=codex$' "$HOOK_CAPTURE" && \
   grep -q '^root=IS-ROOT$' "$HOOK_CAPTURE" && \
   grep -q '^parent=IS-PARENT$' "$HOOK_CAPTURE" && \
   grep -q 'noisy stdout' "$TMP_DIR/hook.log" && \
   grep -q 'noisy stderr' "$TMP_DIR/hook.log"; then
  test_pass
else
  test_fail "event log or hook metadata/output redirection did not match expectations"
fi


test_case "empty phase is normalized consistently for event stream and hook"
: > "$OCTO_EVENT_LOG"
: > "$HOOK_CAPTURE"
_octopus_agent_lifecycle_event "spawned" "codex" "task-empty-phase" "developer" "" "444" "$RESULTS_DIR/codex-empty-phase.md" "" "running"
if grep -q '"phase":"unknown"' "$OCTO_EVENT_LOG" && grep -q '^phase=unknown$' "$HOOK_CAPTURE"; then
  test_pass
else
  test_fail "expected empty phase to normalize to unknown across event stream and hook"
fi

cat > "$TMP_DIR/slow-hook.sh" <<'HOOK'
#!/usr/bin/env bash
# Must sleep LONGER than the widened pass bound (timeout + 29s) below, or a
# broken timeout would let the hook finish naturally inside the bound and
# the test would false-pass.
sleep 60
HOOK
chmod +x "$TMP_DIR/slow-hook.sh"

test_case "built-in lifecycle timeout uses a sleep watchdog, not a wall clock"
# shellcheck disable=SC2016 # Intentionally match literal shell source.
fallback_impl=$(sed -n '/# Built-in timeout fallback:/,/wait "\$_hook_watchdog_pid"/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")
if grep -Fq "sleep \"\$hook_timeout\" &" <<<"$fallback_impl" &&
   grep -Fq "kill \"\$_hook_watchdog_pid\"" <<<"$fallback_impl" &&
   grep -Fq "wait \"\$_hook_watchdog_pid\"" <<<"$fallback_impl" &&
   ! grep -Fq "\$SECONDS" <<<"$fallback_impl"; then
  test_pass
else
  test_fail "fallback must use a reaped sleep watchdog without a SECONDS deadline"
fi

test_case "lifecycle hook timeout prevents observer hangs"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/slow-hook.sh"
hook_timeout_secs=1
export OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT="$hook_timeout_secs"
start_ms=$(monotonic_millis)
_octopus_agent_lifecycle_event "spawned" "codex" "task-slow-hook" "developer" "tangle" "555" "$RESULTS_DIR/codex-slow-hook.md" "" "running"
elapsed_ms=$(( $(monotonic_millis) - start_ms ))
# oco-588: measure against the configured timeout plus a generous grace
# margin instead of a fixed small bound — loaded runners have exhibited
# scheduler pauses above 10s. The hook sleeps 60s so a broken timeout still
# cannot finish naturally inside this 30s bound.
if [[ "$elapsed_ms" -lt $(( (hook_timeout_secs + 29) * 1000 )) ]]; then
  test_pass
else
  test_fail "hook timeout did not return promptly (${elapsed_ms}ms)"
fi
unset OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT



test_case "lifecycle hook timeout accepts zero-padded decimal values"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/slow-hook.sh"
export OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT=08
_octopus_agent_lifecycle_event "spawned" "codex" "task-zero-padded-timeout" "developer" "tangle" "557" "$RESULTS_DIR/codex-zero-padded-timeout.md" "" "running"
if grep -q '"task_id":"task-zero-padded-timeout"' "$OCTO_EVENT_LOG" && ! grep -q 'value too great for base' "$TMP_DIR/hook.log"; then
  test_pass
else
  test_fail "zero-padded hook timeout should be normalized as decimal"
fi
unset OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT

cat > "$TMP_DIR/slow-fallback-hook.sh" <<'HOOK'
#!/usr/bin/env bash
# Must sleep LONGER than the widened pass bound (timeout + 29s) below — see
# slow-hook.sh above.
sleep 60
HOOK
chmod +x "$TMP_DIR/slow-fallback-hook.sh"

test_case "lifecycle hook uses built-in timeout fallback when timeout commands are unavailable"
no_timeout_bin="$TMP_DIR/no-timeout-bin"
mkdir -p "$no_timeout_bin"
ln -sf /bin/sleep "$no_timeout_bin/sleep"
ln -sf /bin/bash "$no_timeout_bin/bash"
ln -sf /bin/date "$no_timeout_bin/date"
ln -sf /usr/bin/dirname "$no_timeout_bin/dirname"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/slow-fallback-hook.sh"
hook_timeout_secs=1
export OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT="$hook_timeout_secs"
saved_path="$PATH"
start_ms=$(monotonic_millis)
PATH="$no_timeout_bin"
# declare -f run_with_timeout is checked before the PATH-based `timeout`
# lookup, so PATH alone doesn't guarantee this test hits the built-in
# fallback — force it explicitly, since nothing in this file's sourcing
# defines that function today but a future refactor could.
unset -f run_with_timeout 2>/dev/null || true
_octopus_agent_lifecycle_event "spawned" "codex" "task-fallback-timeout" "developer" "tangle" "556" "$RESULTS_DIR/codex-fallback-timeout.md" "" "running"
PATH="$saved_path"
elapsed_ms=$(( $(monotonic_millis) - start_ms ))
# oco-588: same generous grace margin as the primary timeout test above —
# the built-in fallback watchdog sleeps in whole seconds, which adds its own
# rounding jitter on top of scheduler jitter.
if [[ "$elapsed_ms" -lt $(( (hook_timeout_secs + 29) * 1000 )) ]]; then
  test_pass
else
  test_fail "built-in timeout fallback did not return promptly (${elapsed_ms}ms)"
fi
unset OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT

mkdir -p "$TMP_DIR/orphan-check"
cat > "$TMP_DIR/multi-child-hook.sh" <<HOOK
#!/usr/bin/env bash
# Only record a PID once kill -0 confirms it's actually running — proves
# each descendant was alive before teardown, so a fixture that failed to
# start a child (e.g. sleep missing) can't produce a vacuous pass.
sleep 60 &
child1=\$!
kill -0 "\$child1" 2>/dev/null || exit 1
echo "\$child1" > "$TMP_DIR/orphan-check/child1.pid"
sleep 60 &
child2=\$!
kill -0 "\$child2" 2>/dev/null || exit 1
echo "\$child2" > "$TMP_DIR/orphan-check/child2.pid"
wait
HOOK
chmod +x "$TMP_DIR/multi-child-hook.sh"

test_case "built-in timeout fallback reaps hook's forked children without pkill"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/multi-child-hook.sh"
export OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT=1
saved_path="$PATH"
PATH="$no_timeout_bin"
unset -f run_with_timeout 2>/dev/null || true
# oco-827: the hook itself `wait`s on its own children, so a fallback that
# silently stops enforcing the timeout would let this call block until both
# sleep-60 children exit naturally — bound elapsed time so that regression
# can't hide behind an eventual, too-slow pass. Same generous grace margin
# as the sibling built-in-fallback test above.
hook_started_ms=$(monotonic_millis)
_octopus_agent_lifecycle_event "spawned" "codex" "task-orphan-check" "developer" "tangle" "558" "$RESULTS_DIR/codex-orphan-check.md" "" "running"
hook_elapsed_ms=$(( $(monotonic_millis) - hook_started_ms ))
PATH="$saved_path"
orphan_survivor=0
child_count=0
for pidfile in "$TMP_DIR/orphan-check"/child*.pid; do
  [[ -f "$pidfile" ]] || continue
  child_count=$((child_count + 1))
  child_pid="$(cat "$pidfile")"
  # kill -0 alone isn't enough: a killed process whose parent (the hook) is
  # already gone reparents to init as a zombie and still answers kill -0
  # until reaped. Check STAT instead — only a non-zombie entry means the
  # sleep is still genuinely running.
  child_stat="$(ps -o stat= -p "$child_pid" 2>/dev/null | tr -d '[:space:]')" || true
  if [[ -n "$child_stat" && "$child_stat" != Z* ]]; then
    orphan_survivor=1
  fi
done
if [[ "$hook_elapsed_ms" -lt $(( (hook_timeout_secs + 29) * 1000 )) && "$child_count" -eq 2 && "$orphan_survivor" -eq 0 ]]; then
  test_pass
else
  test_fail "fallback did not finish within the bound (${hook_elapsed_ms}ms), didn't record both children ($child_count/2), or a grandchild survived teardown"
fi
unset OCTOPUS_AGENT_LIFECYCLE_HOOK_TIMEOUT

test_case "completed lifecycle event carries exit status"
_octopus_agent_lifecycle_event "completed" "gemini-fast" "task-2" "reviewer" "review" "222" "$RESULTS_DIR/gemini-task-2.md" "124" "timeout"
if grep -q '"event":"agent.completed"' "$OCTO_EVENT_LOG" && \
   grep -q '"exit_code":"124"' "$OCTO_EVENT_LOG" && \
   grep -q '"status":"timeout"' "$OCTO_EVENT_LOG"; then
  test_pass
else
  test_fail "completed event missing exit/status attributes"
fi

test_case "hook failure is ignored"
export OCTOPUS_AGENT_LIFECYCLE_HOOK="$TMP_DIR/fail-hook.sh"
if _octopus_agent_lifecycle_event "completed" "gemini" "task-3" "reviewer" "review" "333" "$RESULTS_DIR/gemini-task-3.md" "1" "failed"; then
  test_pass
else
  test_fail "hook failure should not fail agent lifecycle"
fi

test_case "missing hook is a no-op while event stream still works"
unset OCTOPUS_AGENT_LIFECYCLE_HOOK
before=$(wc -l < "$OCTO_EVENT_LOG")
_octopus_agent_lifecycle_event "spawned" "codex" "task-4" "developer" "tangle" "444" "$RESULTS_DIR/codex-task-4.md" "" "running"
after=$(wc -l < "$OCTO_EVENT_LOG")
if [[ "$after" -eq $((before + 1)) ]]; then
  test_pass
else
  test_fail "unset hook should not suppress event stream emission"
fi

test_summary
;;
lifecycle-events-498)
# #498: coverage for the review.finding + synthesis lifecycle events —
# event contract (emit shape) + HUD rendering (no write-only telemetry) +
# the jq extraction review.sh uses to derive per-finding attributes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
log() { :; }
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/events.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/event-monitor.sh"

test_suite "lifecycle events: review.finding + synthesis (#498)"

FIXTURE="$(mktemp -d)"
trap 'rm -rf "$FIXTURE"' EXIT INT TERM

# ── review.finding event shape ────────────────────────────────────────────
test_review_finding_shape() {
    test_case "review.finding emits provider/severity/message/round attributes"
    export OCTO_EVENT_LOG="$FIXTURE/rf.jsonl"
    : > "$OCTO_EVENT_LOG"
    octo_event_emit "review.finding" provider=codex severity=normal message="null deref in auth" round=1
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$OCTO_EVENT_LOG" <<'PY' || { test_fail "review.finding JSON invalid"; return; }
import json, sys
row = json.loads(open(sys.argv[1]).readline())
a = row["attributes"]
assert row["event"] == "review.finding", row["event"]
assert a["provider"] == "codex"
assert a["severity"] == "normal"
assert a["message"] == "null deref in auth"
assert a["round"] == "1"
PY
    else
        grep -q '"event":"review.finding"' "$OCTO_EVENT_LOG" || { test_fail "event name missing"; return; }
    fi
    test_pass
}

# ── synthesis event shape ───────────────────────────────────────────────────
test_synthesis_shape() {
    test_case "synthesis emits phase/provider/count attributes"
    export OCTO_EVENT_LOG="$FIXTURE/syn.jsonl"
    : > "$OCTO_EVENT_LOG"
    octo_event_emit "synthesis" phase=review provider=claude-sonnet count=7
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$OCTO_EVENT_LOG" <<'PY' || { test_fail "synthesis JSON invalid"; return; }
import json, sys
row = json.loads(open(sys.argv[1]).readline())
a = row["attributes"]
assert row["event"] == "synthesis", row["event"]
assert a["phase"] == "review"
assert a["provider"] == "claude-sonnet"
assert a["count"] == "7"
PY
    else
        grep -q '"event":"synthesis"' "$OCTO_EVENT_LOG" || { test_fail "event name missing"; return; }
    fi
    test_pass
}

# ── HUD renders the new events (no write-only telemetry) ─────────────────────
test_hud_renders_review_finding() {
    test_case "HUD formatter surfaces review.finding severity + message"
    local line out
    line='{"timestamp":"2026-07-01T00:00:00Z","event":"review.finding","source":"octopus","pid":1,"session_id":"s","attributes":{"provider":"codex","severity":"normal","message":"boom","round":"1"}}'
    out="$(octo_hud_format_line "$line")" || { test_fail "formatter returned non-zero"; return; }
    assert_contains "$out" "review.finding"
    assert_contains "$out" "provider=codex"
    assert_contains "$out" "severity=normal"
    assert_contains "$out" "msg=boom"
    test_pass
}

test_hud_renders_synthesis() {
    test_case "HUD formatter surfaces synthesis count"
    local line out
    line='{"timestamp":"2026-07-01T00:00:00Z","event":"synthesis","source":"octopus","pid":1,"session_id":"s","attributes":{"phase":"parallel","provider":"agy","count":"5"}}'
    out="$(octo_hud_format_line "$line")" || { test_fail "formatter returned non-zero"; return; }
    assert_contains "$out" "synthesis"
    assert_contains "$out" "provider=agy"
    assert_contains "$out" "count=5"
    test_pass
}

# ── the jq extraction review.sh uses to derive per-finding attributes ────────
test_review_finding_extraction() {
    test_case "review.sh jq extraction yields severity<TAB>title per finding"
    local findings tsv
    findings='[{"severity":"normal","title":"A","file":"x"},{"title":"B"},{"severity":"nit"}]'
    tsv="$(printf '%s' "$findings" | jq -r '.[]? | [(.severity // "unknown"), (.title // .message // "")] | @tsv' 2>/dev/null)"
    # 3 findings → 3 lines; missing severity → "unknown"; missing title → ""
    assert_equals "3" "$(printf '%s\n' "$tsv" | grep -c .)"
    assert_contains "$tsv" "normal	A"
    assert_contains "$tsv" "unknown	B"
    assert_contains "$tsv" "nit	"
    test_pass
}

# ── council.sh attribution extraction (chair provider + member count) ────────
test_council_synthesis_extraction() {
    test_case "council.sh derives chair provider and member count for synthesis"
    local chair provider members count
    chair='{"persona":"planner","provider":"codex","seat":"chair"}'
    provider="$(printf '%s' "$chair" | jq -r '.provider // "chair"' 2>/dev/null || echo chair)"
    assert_equals "codex" "$provider"
    # missing provider falls back to "chair"
    provider="$(printf '%s' '{"seat":"chair"}' | jq -r '.provider // "chair"' 2>/dev/null || echo chair)"
    assert_equals "chair" "$provider"
    # member count tolerates comma- and space-separated rosters
    members="planner, skeptic builder"
    count="$(printf '%s' "$members" | tr ', ' '\n\n' | grep -c . 2>/dev/null || echo 0)"
    assert_equals "3" "$count"
    test_pass
}

# ── synthesis event carries council/debate phase attribution ─────────────────
test_synthesis_phase_variants() {
    test_case "synthesis event + HUD handle council and debate phases"
    export OCTO_EVENT_LOG="$FIXTURE/syn-variants.jsonl"
    : > "$OCTO_EVENT_LOG"
    octo_event_emit "synthesis" phase=council provider=codex count=3
    octo_event_emit "synthesis" phase=debate provider=quorum count=3
    assert_equals "2" "$(grep -c '"event":"synthesis"' "$OCTO_EVENT_LOG")"
    local out
    out="$(octo_hud_format_line "$(head -1 "$OCTO_EVENT_LOG")")"
    assert_contains "$out" "provider=codex"
    assert_contains "$out" "count=3"
    test_pass
}

test_review_finding_shape
test_synthesis_shape
test_hud_renders_review_finding
test_hud_renders_synthesis
test_review_finding_extraction
test_council_synthesis_extraction
test_synthesis_phase_variants

test_summary
;;
event-monitor)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Event monitor HUD (oco-8gw)"

# shellcheck disable=SC1091
source "$PROJECT_ROOT/scripts/lib/event-monitor.sh"

FIXTURE="$(mktemp -d)"
trap 'rm -rf "$FIXTURE"' EXIT

_dispatch_end='{"timestamp":"2026-06-15T01:00:00Z","event":"dispatch.end","attributes":{"command":"codex","outcome":"ok","exit_code":"0"}}'
_provider_status='{"timestamp":"2026-06-15T01:00:01Z","event":"provider.status","attributes":{"provider":"gemini","status":"degraded"}}'

test_format_parses_event() {
    test_case "octo_hud_format_line renders event name + key attributes"
    local out
    out="$(octo_hud_format_line "$_dispatch_end")"
    if [[ "$out" == *dispatch.end* && "$out" == *codex* && "$out" == *outcome=ok* ]]; then
        test_pass
    else test_fail "unexpected format: $out"; fi
}

test_format_provider_status() {
    test_case "octo_hud_format_line surfaces provider + status"
    local out
    out="$(octo_hud_format_line "$_provider_status")"
    if [[ "$out" == *provider=gemini* && "$out" == *status=degraded* ]]; then
        test_pass
    else test_fail "unexpected: $out"; fi
}

test_malformed_skipped() {
    test_case "malformed / blank input is skipped without error"
    local rc1=0 rc2=0 rc3=0
    octo_hud_format_line "not json at all" >/dev/null 2>&1 || rc1=$?
    octo_hud_format_line "" >/dev/null 2>&1 || rc2=$?
    octo_hud_format_line "{}" >/dev/null 2>&1 || rc3=$?
    # All should return non-zero (nothing rendered) and not crash the caller.
    if [[ "$rc1" -ne 0 && "$rc2" -ne 0 && "$rc3" -ne 0 ]]; then test_pass
    else test_fail "expected non-zero for malformed (got $rc1/$rc2/$rc3)"; fi
}

test_degrades_when_not_tty() {
    test_case "octo_hud_run is a no-op when stdout is not a TTY"
    local f="$FIXTURE/ev.jsonl"; printf '%s\n' "$_dispatch_end" > "$f"
    # stdout is captured (a pipe, not a TTY) → expect no output, clean exit.
    local out rc
    out="$(octo_hud_run "$f" 2>/dev/null)"; rc=$?
    if [[ -z "$out" && "$rc" -eq 0 ]]; then test_pass
    else test_fail "expected no output + rc=0 in non-TTY (rc=$rc, out='${out:0:40}')"; fi
}

test_format_parses_event
test_format_provider_status
test_malformed_skipped
test_degrades_when_not_tty

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
