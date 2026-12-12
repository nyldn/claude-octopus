#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: event, lifecycle, research and atomic lock contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   event-lock-admission
#   event-lock-replacement
#   lifecycle-lock-admission
#   research-lock-admission
#   atomic-lock-recovery

octo_groups=(event-lock-admission event-lock-replacement lifecycle-lock-admission research-lock-admission atomic-lock-recovery)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
event-lock-admission)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/events.sh"
test_suite "Exclusive event lock admission"
fixture="$TEST_TMP_DIR/event-lock-admission"
mkdir -p "$fixture"

test_case "successful lock records the live caller rather than the claim subshell"
target="$fixture/caller"
_octo_event_lock "$target"
owner="$(cat "$target.lock/pid")"
if [[ "$owner" == "${BASHPID:-$$}" ]] && kill -0 "$owner"; then test_pass
else test_fail "lock recorded a dead claim process"; fi
_octo_event_unlock "$target"

test_case "false mkdir success cannot replace a live owner or its timestamp"
target="$fixture/foreign"
mkdir "$target.lock"
sleep 30 & holder=$!
printf '%s\n' "$holder" > "$target.lock/pid"
printf '1\n' > "$target.lock/ts"
rc=0
(
    mkdir() { return 0; }
    sleep() { :; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 75 && "$(cat "$target.lock/pid")" == "$holder" && "$(cat "$target.lock/ts")" == 1 ]]; then test_pass
else test_fail "false-success contender admitted or replaced foreign metadata"; fi
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
rm -f "$target.lock/pid" "$target.lock/ts"
rmdir "$target.lock"

test_case "ordinary contention keeps its fifty attempts and forty-nine waits"
target="$fixture/attempts"
mkdir "$target.lock"
printf '%s\n' "$$" > "$target.lock/pid"
printf '1\n' > "$target.lock/ts"
(
    attempts=0 waits=0
    _octo_event_mkdir() { attempts=$((attempts + 1)); return 75; }
    sleep() { [[ "$1" == 0.02 ]] || return 1; waits=$((waits + 1)); }
    rc=0; _octo_event_lock "$target" || rc=$?
    [[ "$rc" == 75 && "$attempts" == 50 && "$waits" == 49 ]]
) && test_pass || test_fail "contention deadline or status changed"
rm -f "$target.lock/pid" "$target.lock/ts"
rmdir "$target.lock"

test_case "stale bare directories remain reclaimable"
target="$fixture/bare"
mkdir "$target.lock"
touch -t 200001010000 "$target.lock"
# Supply the portable stat result explicitly. The host's stat -f behavior is
# unrelated to admission and differs between BSD and uutils implementations.
(
    stat() { printf '946684800\n'; }
    OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_lock "$target"
) && test_pass || test_fail "stale bare lock did not recover"
_octo_event_unlock "$target"

test_case "unavailable bare-directory metadata preserves failure and the directory"
target="$fixture/bare-unreadable"
mkdir "$target.lock"
rc=0
(
    stat() { return 1; }
    sleep() { :; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && -d "$target.lock" ]]; then test_pass
else test_fail "unreadable bare lock changed status or was removed"; fi
rmdir "$target.lock"

test_case "malformed foreign owner metadata fails without deletion"
target="$fixture/malformed"
mkdir "$target.lock" "$target.lock/pid"
printf 'foreign\n' > "$target.lock/pid/evidence"
rc=0
(
    sleep() { :; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && "$(cat "$target.lock/pid/evidence")" == foreign ]]; then test_pass
else test_fail "malformed owner was admitted or deleted"; fi

test_case "failed initial PID writes return failure and remove only the empty claim"
target="$fixture/write-failure"
rc=0
(
    printf() { return 74; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && ! -e "$target.lock" ]]; then test_pass
else test_fail "failed PID write leaked a claim or changed status"; fi

test_case "failed timestamp writes release the acquired claim"
target="$fixture/date-failure"
rc=0
(
    date() { return 74; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && ! -e "$target.lock" ]]; then test_pass
else test_fail "failed timestamp write leaked a claim or changed status"; fi

test_case "parallel owners never overlap before unlock"
overlaps=0
for trial in $(seq 1 50); do
    target="$fixture/concurrent-$trial"
    mkdir "$target"
    for seat in one two; do
        (
            while [[ ! -e "$target/start" ]]; do sleep 0.001; done
            _octo_event_lock "$target/event"
            touch "$target/active-$seat"
            if [[ -e "$target/active-one" && -e "$target/active-two" ]]; then touch "$target/overlap"; fi
            sleep 0.05
            rm "$target/active-$seat"
            _octo_event_unlock "$target/event"
        ) &
        if [[ "$seat" == one ]]; then first=$!; else second=$!; fi
    done
    touch "$target/start"
    wait "$first"; wait "$second"
    if [[ -e "$target/overlap" ]]; then overlaps=$((overlaps + 1)); fi
done
if [[ "$overlaps" == 0 ]]; then test_pass
else test_fail "simultaneous active owners in $overlaps of fifty trials"; fi

test_summary
;;
event-lock-replacement)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/events.sh"
test_suite "Event lock directory replacement safety"
fixture="$TEST_TMP_DIR/event-lock-replacement"
mkdir -p "$fixture"

replace_foreign() {
    command mv "$lockdir" "$lockdir.old"
    command mkdir "$lockdir"
    builtin printf '%s\n' "$foreign_owner" > "$lockdir/pid"
    builtin printf '%s\n' '987654321' > "$lockdir/ts"
}

foreign_preserved() {
    [[ "$(cat "$lockdir/pid" 2>/dev/null)" == "$foreign_owner" ]] &&
        [[ "$(cat "$lockdir/ts" 2>/dev/null)" == 987654321 ]]
}

test_case "relative lock paths retain caller ownership and caller working directory"
(
    cd "$fixture"
    prior="$PWD" owner="${BASHPID:-$$}"
    _octo_event_lock relative
    [[ "$PWD" == "$prior" && "$(cat relative.lock/pid)" == "$owner" ]]
    _octo_event_unlock relative
    [[ ! -e relative.lock && "$PWD" == "$prior" ]]
) && test_pass || test_fail "relative lock changed directory or ownership"

test_case "failed PID write preserves a replacement live owner"
target="$fixture/pid-failure" lockdir="$fixture/pid-failure.lock" foreign_owner="${BASHPID:-$$}"
rc=0
(
    printf() { replace_foreign; return 74; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 ]] && foreign_preserved; then test_pass
else test_fail "PID failure deleted replacement metadata"; fi

test_case "stale reclamation cleans only the inode it inspected"
target="$fixture/stale" lockdir="$fixture/stale.lock" foreign_owner="${BASHPID:-$$}"
mkdir "$lockdir"
printf '999999999\n' > "$lockdir/pid"
printf '1\n' > "$lockdir/ts"
rc=0
(
    date() { replace_foreign; builtin printf '100\n'; }
    OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_reclaim_stale_lock "$lockdir"
) || rc=$?
if [[ "$rc" == 1 ]] && foreign_preserved; then test_pass
else test_fail "stale reclaimer deleted a new live owner's metadata"; fi

test_case "timestamp failure preserves a replacement live owner"
target="$fixture/ts-failure" lockdir="$fixture/ts-failure.lock" foreign_owner="${BASHPID:-$$}"
rc=0
(
    date() { replace_foreign; return 74; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 ]] && foreign_preserved; then test_pass
else test_fail "timestamp failure deleted replacement metadata"; fi

test_case "successful metadata writes cannot admit an owner of a replaced inode"
target="$fixture/ts-success" lockdir="$fixture/ts-success.lock" foreign_owner="${BASHPID:-$$}"
rc=0
(
    date() { replace_foreign; builtin printf '100\n'; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 ]] && foreign_preserved; then test_pass
else test_fail "metadata writes admitted or damaged a replacement owner"; fi

test_case "an empty replacement before PID claim fails closed"
target="$fixture/empty" lockdir="$fixture/empty.lock"
rc=0
(
    cd() {
        builtin cd "$@" || return $?
        command mv "$lockdir" "$lockdir.old"
        command mkdir "$lockdir"
    }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && ! -e "$lockdir" && ! -e "$lockdir.old/pid" ]]; then test_pass
else test_fail "empty replacement admitted a false owner"; fi

test_case "unlock from another live caller preserves ownership"
target="$fixture/unlock-foreign" lockdir="$fixture/unlock-foreign.lock"
_octo_event_lock "$target"
owner="$(cat "$lockdir/pid")"
# A Bash subshell retains $$ on legacy shells; use a distinct process and
# deliberately exercise the production fallback without BASHPID.
if bash -c '
    unset BASHPID
    [[ -z "${BASHPID+x}" && "$$" != "$3" ]] || exit 1
    source "$1"
    _octo_event_unlock "$2"
' event-unlock-peer "$PROJECT_ROOT/scripts/lib/events.sh" "$target" "$owner" &&
    [[ "$(cat "$lockdir/pid" 2>/dev/null)" == "$owner" ]]; then test_pass
else test_fail "another caller removed the live claim"; fi
_octo_event_unlock "$target"

test_case "unlock cleanup remains anchored after the public name changes"
target="$fixture/unlock-race" lockdir="$fixture/unlock-race.lock" foreign_owner="${BASHPID:-$$}"
(
    _octo_event_lock "$target"
    rm() { replace_foreign; command rm "$@"; }
    _octo_event_unlock "$target"
) && foreign_preserved && test_pass || test_fail "unlock removed replacement metadata"

test_case "a parent may still clean a finished subshell's abandoned claim"
target="$fixture/finished" lockdir="$fixture/finished.lock"
(
    _octo_event_lock "$target"
)
_octo_event_unlock "$target"
if [[ ! -e "$lockdir" ]]; then test_pass
else test_fail "finished subshell claim was not cleanable"; fi

test_case "failed BSD stat output does not contaminate GNU mtime fallback"
target="$fixture/stat-fallback" lockdir="$fixture/stat-fallback.lock"
mkdir "$lockdir"
(
    stat() {
        if [[ "$1" == -f ]]; then builtin printf 'filesystem diagnostics\n'; return 1; fi
        builtin printf '946684800\n'
    }
    OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_reclaim_stale_lock "$lockdir"
) && [[ ! -e "$lockdir" ]] && test_pass || test_fail "failed stat stdout hid a valid stale timestamp"

test_case "the native host stat can reclaim an aged bare directory"
target="$fixture/native-stat" lockdir="$fixture/native-stat.lock"
mkdir "$lockdir"
touch -t 200001010000 "$lockdir"
OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_reclaim_stale_lock "$lockdir" &&
    [[ ! -e "$lockdir" ]] && test_pass || test_fail "native stat could not reclaim bare directory"

test_case "symlink owner and timestamp metadata remain untouched"
(
    for metadata in pid ts; do
        target="$fixture/link-$metadata" lockdir="$fixture/link-$metadata.lock"
        mkdir "$lockdir"
        printf '999999999\n' > "$lockdir/pid"
        printf '1\n' > "$lockdir/ts"
        printf 'foreign\n' > "$fixture/backing-$metadata"
        rm "$lockdir/$metadata"
        ln -s "$fixture/backing-$metadata" "$lockdir/$metadata"
        rc=0
        OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_reclaim_stale_lock "$lockdir" || rc=$?
        [[ "$rc" == 1 && -L "$lockdir/$metadata" && "$(cat "$fixture/backing-$metadata")" == foreign ]] || exit 1
        _octo_event_unlock "$target"
        [[ -L "$lockdir/$metadata" && "$(cat "$fixture/backing-$metadata")" == foreign ]] || exit 1
    done
) && test_pass || test_fail "metadata link followed or removed"

test_case "a false-success utility cannot publish a live claim during stale cleanup"
target="$fixture/same-inode" lockdir="$fixture/same-inode.lock"
mkdir "$lockdir"
printf '999999999\n' > "$lockdir/pid"
printf '1\n' > "$lockdir/ts"
(
    while [[ ! -e "$fixture/reclaim-gap" ]]; do command sleep 0.001; done
    mkdir() { return 0; }
    sleep() { :; }
    date() { builtin printf '100\n'; }
    _octo_event_reclaim_stale_lock() { return 75; }
    rc=0; _octo_event_lock "$target" || rc=$?
    builtin printf '%s\n' "$rc" > "$fixture/contender-status"
    if [[ "$rc" == 0 ]]; then
        while [[ ! -e "$fixture/finish-contender" ]]; do command sleep 0.001; done
        _octo_event_unlock "$target"
    fi
) & contender=$!
rc=0
(
    date() {
        command rm "$lockdir/pid" "$lockdir/ts"
        touch "$fixture/reclaim-gap"
        for ((attempt=0; attempt<10000; attempt++)); do
            [[ -e "$fixture/contender-status" ]] && break
            command sleep 0.001
        done
        [[ -e "$fixture/contender-status" ]] || return 1
        builtin printf '100\n'
    }
    OCTO_EVENT_LOCK_STALE_SECS=1 _octo_event_reclaim_stale_lock "$lockdir"
) || rc=$?
contender_status="$(cat "$fixture/contender-status" 2>/dev/null || true)"
touch "$fixture/finish-contender"
wait "$contender"
if [[ "$rc" == 0 && "$contender_status" == 75 ]]; then test_pass
else test_fail "a contender entered the extant inode during stale cleanup"; fi

test_case "missing Python stops lock admission before creating metadata"
target="$fixture/no-python" lockdir="$fixture/no-python.lock"
mkdir "$fixture/no-python-bin"
for program in mkdir sleep date rm rmdir dirname wc tr; do
    ln -s "$(command -v "$program")" "$fixture/no-python-bin/$program"
done
rc=0
(
    PATH="$fixture/no-python-bin"
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && ! -e "$lockdir" ]]; then test_pass
else test_fail "unavailable Python admitted a lock or changed failure status"; fi

test_case "optional event logging keeps its unlocked fallback without Python"
target="$fixture/no-python-events.jsonl"
(
    PATH="$fixture/no-python-bin"
    OCTO_EVENT_LOG="$target" octo_event_emit event.test source=fixture
) && [[ -s "$target" && ! -e "$target.lock" ]] && test_pass || test_fail "missing Python suppressed optional event logging"

test_case "kernel creation errors stop promptly without retry sleeps"
target="$fixture/missing-parent/event" lockdir="$fixture/missing-parent/event.lock"
rc=0
(
    sleep() { touch "$fixture/unexpected-sleep"; return 1; }
    _octo_event_lock "$target"
) || rc=$?
if [[ "$rc" == 1 && ! -e "$lockdir" && ! -e "$fixture/unexpected-sleep" ]]; then test_pass
else test_fail "infrastructure creation error was retried or admitted"; fi

test_summary
;;
lifecycle-lock-admission)
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$PROJECT_ROOT/tests/helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/lifecycle.sh"
test_suite "Lifecycle kernel lock admission"
fixture="$TEST_TMP_DIR/lifecycle-lock"
mkdir -p "$fixture"
lock_host="test"
owner="owner-test-${BASHPID:-$$}"

check() {
    test_case "$1"
    if ( "$2" ); then test_pass; else test_fail "$1"; fi
}
helper_statuses() {
    local rc=0
    _octo_lifecycle_mkdir "$fixture/status"
    _octo_lifecycle_mkdir "$fixture/status" || rc=$?
    [[ "$rc" == 75 ]] || return 1
    rc=0; _octo_lifecycle_mkdir "$fixture/absent/lock" || rc=$?
    [[ "$rc" == 1 ]]
}
check "kernel distinguishes existing-directory contention and infrastructure failure" helper_statuses

false_utility() {
    local target="$fixture/false-utility" rc=0 sleeps=0
    command mkdir "$target.lock" "$target.lock/$owner"
    mkdir() { return 0; }
    sleep() { sleeps=$((sleeps + 1)); }
    _octo_lifecycle_lock "$target" "other-claim" || rc=$?
    [[ "$rc" == 1 && "$sleeps" == 49 && -d "$target.lock/$owner" && ! -e "$target.lock/other-claim" ]]
}
check "false-success shell utility cannot admit a second live owner" false_utility

infrastructure_prompt() {
    local calls=0 rc=0 sleeps=0
    _octo_lifecycle_mkdir() { calls=$((calls + 1)); return 1; }
    sleep() { sleeps=$((sleeps + 1)); }
    _octo_lifecycle_lock "$fixture/infrastructure" "$owner" || rc=$?
    [[ "$rc" == 1 && "$calls" == 1 && "$sleeps" == 0 ]]
}
check "creation infrastructure failure stops promptly" infrastructure_prompt

bounded_contention() {
    local calls=0 sleeps=0 rc=0
    _octo_lifecycle_mkdir() { calls=$((calls + 1)); return 75; }
    sleep() { sleeps=$((sleeps + 1)); }
    command mkdir "$fixture/bounded.lock" "$fixture/bounded.lock/$owner"
    _octo_lifecycle_lock "$fixture/bounded" "other-claim" || rc=$?
    [[ "$rc" == 1 && "$calls" == 50 && "$sleeps" == 49 ]]
}
check "contention retains fifty attempts and forty-nine waits" bounded_contention

vanished_directory() {
    local calls=0 sleeps=0 target="$fixture/vanished"
    eval "$(declare -f _octo_lifecycle_mkdir | sed '1s/_octo_lifecycle_mkdir/_real_mkdir/')"
    _octo_lifecycle_mkdir() {
        calls=$((calls + 1))
        [[ "$calls" != 1 ]] || return 75
        _real_mkdir "$@"
    }
    sleep() { sleeps=$((sleeps + 1)); }
    _octo_lifecycle_lock "$target" "$owner"
    [[ "$calls" == 3 && "$sleeps" == 0 && -d "$target.lock/$owner" ]]
}
check "vanished contention path retries without stealing or delaying" vanished_directory

released_during_inspection() {
    local target="$fixture/inspection-release" rc=0 race_fired=0
    command mkdir "$target.lock"
    # Schedule a real holder release after the absence probe. DEBUG also reaches
    # the owner scan once directory classification no longer uses shell probes.
    set -T
    trap 'case "$BASH_COMMAND" in
        *"[[ -d \"\$lock\""*|*"for candidate in "*|*"_octo_lifecycle_reclaim \"\$lock\""*)
            trap - DEBUG
            command rmdir "$target.lock" || return 1
            race_fired=1 ;;
    esac' DEBUG
    _octo_lifecycle_lock "$target" "$owner" || rc=$?
    trap - DEBUG
    [[ "$race_fired" == 1 && "$rc" == 0 && -d "$target.lock/$owner" ]] || return 1
    _octo_lifecycle_unlock "$target.lock" "$owner" ""
    [[ ! -e "$target.lock" ]]
}
check "holder release during contention inspection retries successfully" released_during_inspection

unsafe_lock_objects() {
    local kind target rc
    command mkdir "$fixture/foreign-target"
    printf keep > "$fixture/foreign-target/user-data"
    for kind in file symlink dangling; do
        target="$fixture/unsafe-$kind"
        case "$kind" in
            file) printf keep > "$target.lock" ;;
            symlink) ln -s "$fixture/foreign-target" "$target.lock" ;;
            dangling) ln -s "$fixture/missing-target" "$target.lock" ;;
        esac
        rc=0
        _octo_lifecycle_lock "$target" "$owner" || rc=$?
        [[ "$rc" == 1 && ! -e "$target.lock/$owner" ]] || return 1
        if [[ "$kind" == file ]]; then
            [[ -f "$target.lock" && "$(cat "$target.lock")" == keep ]] || return 1
        else
            [[ -L "$target.lock" ]] || return 1
        fi
    done
    [[ "$(ls -A "$fixture/foreign-target")" == user-data && "$(cat "$fixture/foreign-target/user-data")" == keep ]]
}
check "file and live or dangling symlink lock objects fail closed without mutation" unsafe_lock_objects

replaced_lock_directory() {
    local target="$fixture/replaced-lock" foreign="$fixture/foreign-owners"
    local rc=0 race_fired=0 stale_pid stale
    ( exit 0 ) & stale_pid=$!
    wait "$stale_pid"
    stale="owner-$lock_host-$stale_pid"
    command mkdir "$target.lock" "$foreign" "$foreign/$stale"
    set -T
    trap 'case "$BASH_COMMAND" in
        *"[[ ! -e \"\$lock\""*)
            trap - DEBUG
            command rmdir "$target.lock" || return 1
            ln -s "$foreign" "$target.lock" || return 1
            race_fired=1 ;;
    esac' DEBUG
    _octo_lifecycle_lock "$target" "$owner" || rc=$?
    trap - DEBUG
    [[ "$race_fired" == 1 && "$rc" == 1 && -L "$target.lock" && -d "$foreign/$stale" ]]
}
check "a lock replaced by a symlink cannot reclaim foreign owner metadata" replaced_lock_directory

owner_failure() {
    local target="$fixture/owner-failure" rc=0
    eval "$(declare -f _octo_lifecycle_mkdir | sed '1s/_octo_lifecycle_mkdir/_real_mkdir/')"
    _octo_lifecycle_mkdir() {
        if [[ "$1" == "$target.lock/$owner" ]]; then
            command mkdir "$target.lock/foreign"
            return 75
        fi
        _real_mkdir "$@"
    }
    _octo_lifecycle_lock "$target" "$owner" || rc=$?
    [[ "$rc" == 1 && -d "$target.lock/foreign" && ! -e "$target.lock/$owner" ]]
}
check "failed owner admission preserves foreign metadata" owner_failure

missing_python() {
    local target="$fixture/no-python" tools="$fixture/tools" rc=0 name
    command mkdir "$tools"
    for name in mkdir rmdir sleep; do ln -s "$(command -v "$name")" "$tools/$name"; done
    PATH="$tools" _octo_lifecycle_lock "$target" "$owner" || rc=$?
    [[ "$rc" == 1 && ! -e "$target.lock" ]]
}
check "missing Python refuses durable ownership instead of falling back to utility mkdir" missing_python

owner_kernel() {
    local target="$fixture/kernel-owner"
    mkdir() { return 0; }
    _octo_lifecycle_lock "$target" "$owner"
    [[ -d "$target.lock/$owner" ]]
    _octo_lifecycle_unlock "$target.lock" "$owner" ""
    [[ ! -e "$target.lock" ]]
}
check "both transaction and owner directories come from kernel admission" owner_kernel

missing_runtime_record() {
    local tools="$fixture/record-tools" rc=0 name
    local OCTO_LIFECYCLE_STATE_FILE="$fixture/no-runtime-record.json"
    local OCTOPUS_HOST="claude" CLAUDE_PLUGIN_ROOT="$fixture"
    local OCTOPUS_CONTEXT_PROFILE="core" OCTOPUS_HOOK_PROFILE="core"
    command mkdir "$tools"
    for name in jq dirname mkdir sh hostname; do ln -s "$(command -v "$name")" "$tools/$name"; done
    PATH="$tools" octo_lifecycle_record_install || rc=$?
    [[ "$rc" == 6 && ! -e "$OCTO_LIFECYCLE_STATE_FILE" && ! -e "$OCTO_LIFECYCLE_STATE_FILE.lock" ]]
}
check "receipt recording without Python reports lock failure and publishes no state" missing_runtime_record

test_summary
;;
research-lock-admission)
# A successful mkdir status alone must not admit a second research creator.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Research lock admission"

research_parallel_admission_fixture() (
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh" || return 1
    local fixture="$TEST_TMP_DIR/research-admission"
    WORKSPACE_DIR="$fixture/workspace" RESULTS_DIR="$fixture/results"
    OCTOPUS_RESEARCH_RUN_ID="" OCTOPUS_RESEARCH_RESUME=false
    OCTOPUS_RESEARCH_EVIDENCE=true OCTOPUS_RESEARCH_INTENSITY=quick
    unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT
    unset RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR
    command mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR" || return 1
    local run_dir="$WORKSPACE_DIR/research-runs/flow-1700000003"
    local contended_attempts=0

    wait_for_marker() {
        local tries=0
        while [[ ! -e "$1" && ! -e "${2:-$1}" ]]; do
            tries=$((tries + 1))
            [[ "$tries" -le 500 ]] || return 1
            sleep 0.01
        done
    }

    mkdir() {
        local status=0
        command mkdir "$@" || status=$?
        # Reproduce the observed mkdir implementation's false-success EEXIST
        # race. The directory and its existing owner are real filesystem data.
        if [[ "$*" == *".run-create.lock" && "$status" -ne 0 \
            && -d "$run_dir/.run-create.lock" ]]; then
            contended_attempts=$((contended_attempts + 1))
            if [[ "$contended_attempts" -ge 3 ]]; then
                : > "$fixture/contender-retried"
            fi
            return 0
        fi
        return "$status"
    }

    mv() {
        if [[ "${child_label:-}" == "creator" && "$*" == *".prompt."* ]]; then
            : > "$fixture/creator-ready"
            wait_for_marker "$fixture/release-creator" || return 1
        fi
        command mv "$@"
    }

    (
        child_label=creator
        research_probe_single_begin "probe-1700000003-0" "creator topic" || exit 1
        research_probe_single_record "probe-1700000003-0" codex completed || exit 1
    ) > "$fixture/creator.log" 2>&1 &
    local creator_pid=$! creator_status=0 contender_status=0 barrier_status=0
    wait_for_marker "$fixture/creator-ready" || barrier_status=1
    local owner_before="" owner_after=""
    IFS= read -r owner_before < "$run_dir/.run-create.lock/owner" || barrier_status=1
    (
        child_label=contender
        research_probe_single_begin "probe-1700000003-1" "contender topic" || exit 1
        research_probe_single_record "probe-1700000003-1" codex completed || exit 1
        : > "$fixture/contender-finished"
    ) > "$fixture/contender.log" 2>&1 &
    local contender_pid=$!
    wait_for_marker "$fixture/contender-retried" "$fixture/contender-finished" || barrier_status=1
    if [[ -r "$run_dir/.run-create.lock/owner" ]]; then
        IFS= read -r owner_after < "$run_dir/.run-create.lock/owner" || barrier_status=1
    fi
    : > "$fixture/release-creator"
    wait "$creator_pid" || creator_status=$?
    wait "$contender_pid" || contender_status=$?

    [[ "$barrier_status" -eq 0 && "$creator_status" -eq 0 && "$contender_status" -eq 0 \
        && -n "$owner_before" && "$owner_after" == "$owner_before" \
        && "$(cat "$run_dir/prompt.txt")" == "creator topic" \
        && ! -e "$run_dir/.run-create.lock" && ! -e "$run_dir/.manifest.lock" \
        && ! -e "$run_dir/.events.lock" ]] \
        && jq -e '.prompt == "creator topic" and .task_group == "1700000003" and .intensity == "quick"' \
            "$run_dir/manifest.json" >/dev/null \
        && jq -s -e 'map(select(.event == "run.started")) | length == 1' \
            "$run_dir/events.jsonl" >/dev/null \
        && jq -s -e 'map(select(.event == "provider.completed")) | length == 2' \
            "$run_dir/events.jsonl" >/dev/null
)

test_case "parallel creator admission preserves the owner and published run"
if research_parallel_admission_fixture; then
    test_pass
else
    test_fail "a contender replaced the owner, prompt, manifest, or provider event history"
fi

research_invalid_owner_fixture() (
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh" || return 1
    local kind="$1" fixture="$TEST_TMP_DIR/research-owner-$1"
    local lock="$fixture/lock" status=0 noclobber_before="${-//[^C]/}"
    command mkdir -p "$lock" || return 1
    case "$kind" in
        directory) command mkdir "$lock/owner" || return 1 ;;
        symlink)
            printf 'preserve\n' > "$fixture/target"
            ln -s "$fixture/target" "$lock/owner" || return 1
            ;;
        dangling) ln -s "$fixture/target" "$lock/owner" || return 1 ;;
        write-failure) printf() { return 1; } ;;
    esac
    # Force false mkdir success; bounded retries must not remove this lock or
    # follow its owner symlink. Avoid spending two seconds on inert backoff.
    mkdir() { return 0; }
    sleep() { :; }
    research_lock_acquire "$lock" >/dev/null 2>&1 || status=$?
    [[ "$status" -eq 1 && -d "$lock" && "${-//[^C]/}" == "$noclobber_before" ]] || return 1
    case "$kind" in
        directory) [[ -d "$lock/owner" ]] ;;
        symlink) [[ -L "$lock/owner" && "$(cat "$fixture/target")" == "preserve" ]] ;;
        dangling) [[ -L "$lock/owner" && ! -e "$fixture/target" ]] ;;
        write-failure) [[ -f "$lock/owner" && ! -s "$lock/owner" ]] ;;
    esac
)

for owner_kind in directory symlink dangling write-failure; do
    test_case "failed $owner_kind owner claim preserves lock and caller options"
    if research_invalid_owner_fixture "$owner_kind"; then
        test_pass
    else
        test_fail "failed owner admission altered the lock, target, or caller options"
    fi
done

test_summary
;;
atomic-lock-recovery)
# #559: stale-lock recovery for atomic_json_update. A holder killed before its
# release trap runs leaves the mkdir lock dir behind, blocking every later
# caller until timeout. These tests cover the reclaim (dead holder) vs respect
# (live holder) behavior, plus the empty-path guard.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
log() { :; }
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/validation.sh"

test_suite "atomic_json_update stale-lock recovery (#559)"

FIXTURE="$TEST_TMP_DIR/atomic-lock"
mkdir -p "$FIXTURE"

# a PID that is guaranteed not running: spawn a trivial child and reap it
dead_pid() { ( : ) & local p=$!; wait "$p" 2>/dev/null; echo "$p"; }

test_empty_path_guard() {
    test_case "atomic_json_update rejects an empty json_file"
    if atomic_json_update "" '.x=1' 2>/dev/null; then
        test_fail "empty path should return non-zero"
    else
        test_pass
    fi
}

test_normal_update_no_lock_left() {
    test_case "normal update applies jq and leaves no lock behind"
    local f="$FIXTURE/a.json"; echo '{"n":1}' > "$f"
    atomic_json_update "$f" '.n=2' && local ok=1 || local ok=0
    local n; n=$(jq -r '.n' "$f" 2>/dev/null)
    if [[ "$ok" == "1" && "$n" == "2" && ! -e "$f.lock" ]]; then test_pass
    else test_fail "ok=$ok n=$n lock_exists=$([[ -e "$f.lock" ]] && echo yes || echo no)"; fi
}

test_reclaims_dead_holder_lock() {
    test_case "a leaked lock from a dead holder is reclaimed (no timeout)"
    local f="$FIXTURE/b.json"; echo '{"n":1}' > "$f"
    # simulate a crashed holder: lock dir with a dead PID and fresh timestamp
    mkdir -p "$f.lock"; echo "$(dead_pid)" > "$f.lock/pid"; date +%s > "$f.lock/ts"
    local start end
    start=$(date +%s)
    atomic_json_update "$f" '.n=9' && local ok=1 || local ok=0
    end=$(date +%s)
    local n; n=$(jq -r '.n' "$f" 2>/dev/null)
    # must succeed AND fast (well under the 5s timeout) — proves it reclaimed
    if [[ "$ok" == "1" && "$n" == "9" && $((end - start)) -lt 4 && ! -e "$f.lock" ]]; then test_pass
    else test_fail "ok=$ok n=$n elapsed=$((end-start))s lock=$([[ -e "$f.lock" ]] && echo left || echo clean)"; fi
}

test_respects_live_holder() {
    test_case "a live holder's lock is NOT reclaimed"
    local f="$FIXTURE/c.json"; echo '{"n":1}' > "$f"
    sleep 20 & local live=$!
    mkdir -p "$f.lock"; echo "$live" > "$f.lock/pid"
    echo $(( $(date +%s) - 120 )) > "$f.lock/ts"
    # reclaim helper must leave a live holder's lock intact
    _atomic_reclaim_stale_lock "$f.lock" 30
    local intact="no"; [[ -d "$f.lock" && "$(cat "$f.lock/pid" 2>/dev/null)" == "$live" ]] && intact="yes"
    kill "$live" 2>/dev/null || true
    rm -rf "$f.lock"
    if [[ "$intact" == "yes" ]]; then test_pass; else test_fail "live holder's lock was reclaimed"; fi
}

test_reclaims_hard_aged_live_pid_lock() {
    test_case "a hard-aged lock is reclaimed when its PID was recycled"
    local f="$FIXTURE/e.json"; echo '{"n":1}' > "$f"
    sleep 20 & local recycled=$!
    mkdir -p "$f.lock"; echo "$recycled" > "$f.lock/pid"
    echo $(( $(date +%s) - 301 )) > "$f.lock/ts"
    _atomic_reclaim_stale_lock "$f.lock" 30
    local reclaimed="no"; [[ ! -e "$f.lock" ]] && reclaimed="yes"
    kill "$recycled" 2>/dev/null || true
    rm -rf "$f.lock"
    if [[ "$reclaimed" == "yes" ]]; then test_pass; else test_fail "hard-aged recycled-PID lock was preserved"; fi
}

test_reclaims_aged_out_lock() {
    test_case "a lock older than the age threshold is reclaimed even if PID unknown"
    local f="$FIXTURE/d.json"; echo '{"n":1}' > "$f"
    mkdir -p "$f.lock"   # no pid/ts recorded, but force an old ts
    echo $(( $(date +%s) - 120 )) > "$f.lock/ts"
    _atomic_reclaim_stale_lock "$f.lock" 30
    if [[ ! -e "$f.lock" ]]; then test_pass; else test_fail "aged lock not reclaimed"; fi
}

test_reclaims_aged_empty_lock() {
    test_case "an aged lock with no initialized metadata is reclaimed"
    local f="$FIXTURE/i.json"; echo '{"n":1}' > "$f"
    mkdir -p "$f.lock"
    touch -t 202001010000 "$f.lock"
    _atomic_reclaim_stale_lock "$f.lock" 30
    if [[ ! -e "$f.lock" ]]; then test_pass; else test_fail "aged empty lock not reclaimed"; fi
}

test_release_requires_matching_owner_token() {
    test_case "an old writer cannot release a successor's lock"
    local f="$FIXTURE/f.json"; echo '{"n":1}' > "$f"
    mkdir -p "$f.lock"; echo "successor-token" > "$f.lock/token"
    _atomic_release_owned_lock "$f.lock" "old-token"
    local preserved="no"; [[ -d "$f.lock" ]] && preserved="yes"
    _atomic_release_owned_lock "$f.lock" "successor-token"
    if [[ "$preserved" == "yes" && ! -e "$f.lock" ]]; then test_pass
    else test_fail "release removed the wrong owner or retained the matching owner"; fi
}

test_signal_cleanup_terminates_operation() {
    test_case "TERM cleans the lock and terminates the interrupted update"
    local f="$FIXTURE/g.json"; echo '{"n":1}' > "$f"
    local fake_bin="$FIXTURE/signal-bin"
    mkdir -p "$fake_bin"
    cat > "$fake_bin/jq" <<'EOF'
#!/usr/bin/env bash
last=""
for arg in "$@"; do last="$arg"; done
kill -TERM "$PPID"
sleep 0.1
/bin/cat "$last"
EOF
    chmod +x "$fake_bin/jq"

    local prior_term_trap
    prior_term_trap=$(trap -p TERM)
    trap ':' TERM
    local trap_before trap_after
    trap_before=$(trap -p TERM)
    local rc=0
    (
        PATH="$fake_bin:$PATH"
        atomic_json_update "$f" '.n=2' 2>/dev/null
    ) || rc=$?
    trap_after=$(trap -p TERM)
    if [[ -n "$prior_term_trap" ]]; then eval "$prior_term_trap"; else trap - TERM; fi
    if [[ "$rc" -ne 0 && ! -e "$f.lock" && "$trap_after" == "$trap_before" ]]; then test_pass
    else test_fail "interrupted update returned rc=$rc lock=$([[ -e "$f.lock" ]] && echo left || echo clean) caller_trap_preserved=$([[ "$trap_after" == "$trap_before" ]] && echo yes || echo no)"; fi
}

test_signal_during_lock_initialization() {
    test_case "TERM during post-mkdir initialization does not leak an empty lock"
    local f="$FIXTURE/h.json"; echo '{"n":1}' > "$f"
    local pid_marker="$FIXTURE/init-owner.pid" release_marker="$FIXTURE/init-release"

    local rc=0
    (
        # Pause the successful lock mkdir after the directory exists but before
        # atomic_json_update can initialize pid/ts/token. Intercepting the
        # Bash-3-only owner-PID fallback misses this window on Bash 4+, where
        # BASHPID is available (and made this regression test fail on Ubuntu).
        mkdir() {
            command mkdir "$@"
            local mkdir_rc=$?
            if [[ "$mkdir_rc" -eq 0 && "$1" == "$f.lock" ]]; then
                /bin/sh -c 'printf "%s\n" "$PPID"' > "$pid_marker"
                local i=0
                while [[ ! -f "$release_marker" && "$i" -lt 100 ]]; do
                    sleep 0.1
                    i=$((i + 1))
                done
            fi
            return "$mkdir_rc"
        }
        atomic_json_update "$f" '.n=2' 2>/dev/null
    ) &
    local worker=$!
    local i=0
    while [[ ! -s "$pid_marker" && "$i" -lt 100 ]]; do sleep 0.1; i=$((i + 1)); done
    local target=""; target=$(cat "$pid_marker" 2>/dev/null || true)
    if [[ "$target" =~ ^[0-9]+$ ]]; then kill -TERM "$target" 2>/dev/null || true; fi
    : > "$release_marker"
    wait "$worker" || rc=$?
    if [[ "$target" =~ ^[0-9]+$ && "$rc" -ne 0 && ! -e "$f.lock" ]]; then test_pass
    else test_fail "initialization signal target=${target:-missing} returned rc=$rc lock=$([[ -e "$f.lock" ]] && echo left || echo clean)"; fi
}

test_empty_path_guard
test_normal_update_no_lock_left
test_reclaims_dead_holder_lock
test_respects_live_holder
test_reclaims_hard_aged_live_pid_lock
test_reclaims_aged_out_lock
test_reclaims_aged_empty_lock
test_release_requires_matching_owner_token
test_signal_cleanup_terminates_operation
test_signal_during_lock_initialization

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
