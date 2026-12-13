#!/usr/bin/env bash
# Run all test suites for Claude Octopus plugin
# This is the main test entry point
#
# Usage:
#   ./run-all-tests.sh [OPTIONS] [--CATEGORY ...]
#
# Categories (combine multiple):
#   --smoke         Tests in smoke/
#   --unit          Tests in unit/
#   --integration   Tests in integration/
#   --root          Root-level test-*.sh and validate-*.sh
#   --live          Tests in live/ (requires real CLIs, opt-in)
#   --all           All categories except live (default)
#   --everything    All categories including live
#
# Options:
#   --fail-fast     Stop on first suite failure
#   --list          List discovered tests without running them
#   --suite=PATH    Run one explicit suite path relative to tests/ (repeatable)
#   --exclude=PATH  Exclude one discovered suite path relative to tests/ (repeatable)
#   --shard=K/N   One-based shard number and shard count
#   --shard-index=N Zero-based deterministic shard index (default: 0)
#   --shard-count=N Number of deterministic shards (default: 1)
#   --shard-weights=PATH Duration weights (default: tests/shard-weights.tsv)
#   --symlink-sensitive  Keep only unit suites that exercise path indirection
#   --report-jsonl PATH  Append one JSON result record per executed suite
#                        (also --report-jsonl=PATH or OCTO_TEST_REPORT_JSONL)
#   --inventory-json     Print the selected suites as JSON without running them
#   --jobs=N        Run up to N suites concurrently (default 1 = serial; also
#                   --jobs N or OCTO_TEST_JOBS). Suites in serial-only-suites.txt
#                   and live/ suites never overlap another suite.
#   --suite-timeout=SECS Per-suite deadline; a timed-out suite and its process
#                   tree are stopped and reported as timeout (exit 124)

set -euo pipefail
# Clear inherited monitor mode (e.g. `bash -m`) so controlling-terminal suites
# run in the foreground process group unless run_test_suite isolates them.
set +m 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Track overall results
TOTAL_SUITES=0
PASSED_SUITES=0
FAILED_SUITES=0
SKIPPED_SUITES=0
FAIL_FAST=false
LIST_ONLY=false
SHARD_INDEX=0
SHARD_COUNT=1
SHARD_WEIGHTS_FILE="$SCRIPT_DIR/shard-weights.tsv"
SUITE_TIMINGS=()
REPORT_JSONL="${OCTO_TEST_REPORT_JSONL:-}"
JOBS="${OCTO_TEST_JOBS:-1}"
SUITE_TIMEOUT=""
REPORT_WRITE_FAILED=false
INVENTORY_JSON=false
REPORT_SIGNAL=""
RUNNER_TMP_DIR=""
ACTIVE_SUITE_NAME=""
ACTIVE_REPORT_START=0
ACTIVE_CASE_FILE=""
ACTIVE_LAST_FILE=""
ACTIVE_CHILD_PID=""
ACTIVE_USE_PGID=false
ACTIVE_VERIFIED_PGID=0
ACTIVE_INT_FILE=""
IN_SUITE_WAIT=0
# Instrumentation is per runner: a nested runner (a suite that runs this script)
# must not append to its parent's report or case files.
unset OCTO_TEST_REPORT_JSONL OCTO_CASE_TIMING_FILE OCTO_LAST_CASE_FILE

# Describe supported runner flags without discovering or executing suites.
print_usage() {
    cat <<'EOF'
Usage: ./tests/run-all-tests.sh [OPTIONS] [--CATEGORY ...]

Categories:
  --smoke              Tests in tests/smoke/
  --unit               Tests in tests/unit/
  --integration        Tests in tests/integration/
  --root               Legacy root-level suites
  --live               Opt-in tests that may call real providers
  --all                All categories except live (default)
  --everything         All categories, including live

Options:
  --suite=PATH         Run one suite relative to tests/; repeatable
  --exclude=PATH       Exclude one discovered suite relative to tests/; repeatable
  --fail-fast          Stop after the first failed suite
  --list               List selected suites without running them
  --shard=K/N          One-based shard number and shard count
  --shard-index=N      Zero-based deterministic shard index
  --shard-count=N      Number of deterministic shards
  --shard-weights=PATH Duration weights; missing files use alphabetical fallback
  --symlink-sensitive  Keep only path-indirection unit suites
  --report-jsonl PATH  Append one JSON record per executed suite to PATH
                       (also OCTO_TEST_REPORT_JSONL); per-case files go to PATH.cases/
  --inventory-json     Print selected suites as a JSON array without running them
  --jobs=N             Run up to N suites concurrently (default 1, or
                       OCTO_TEST_JOBS); serial-only-suites.txt and live/ stay serial
  --suite-timeout=SECS Stop and report a suite as timeout after SECS seconds
  -h, --help           Show this help and exit
EOF
}

# Return 0 iff $1 is valid UTF-8 (RFC 3629). Fast-paths pure ASCII.
report_is_valid_utf8() {
    local LC_ALL=C
    local s="$1"
    if [[ "$s" != *[![:ascii:]]* ]]; then
        return 0
    fi
    local len=${#s} i=0 b0 b1 b2 b3
    while [[ $i -lt $len ]]; do
        printf -v b0 '%d' "'${s:i:1}"
        b0=$((b0 & 255))
        if [[ $b0 -ge 0 && $b0 -lt 128 ]]; then
            i=$((i + 1))
        elif [[ $b0 -ge 194 && $b0 -le 223 && $((i + 1)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            b1=$((b1 & 255))
            if [[ $b1 -ge 128 && $b1 -le 191 ]]; then
                i=$((i + 2))
            else
                return 1
            fi
        elif [[ $b0 -ge 224 && $b0 -le 239 && $((i + 2)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 ]] && {
                [[ $b0 -eq 224 && $b1 -ge 160 && $b1 -le 191 ]] ||
                [[ $b0 -eq 237 && $b1 -ge 128 && $b1 -le 159 ]] ||
                [[ $b0 -ne 224 && $b0 -ne 237 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                i=$((i + 3))
            else
                return 1
            fi
        elif [[ $b0 -ge 240 && $b0 -le 244 && $((i + 3)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            printf -v b3 '%d' "'${s:i+3:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            b3=$((b3 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 && $b3 -ge 128 && $b3 -le 191 ]] && {
                [[ $b0 -eq 240 && $b1 -ge 144 && $b1 -le 191 ]] ||
                [[ $b0 -eq 244 && $b1 -ge 128 && $b1 -le 143 ]] ||
                [[ $b0 -ge 241 && $b0 -le 243 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                i=$((i + 4))
            else
                return 1
            fi
        else
            return 1
        fi
    done
    return 0
}

# Replace any invalid UTF-8 byte sequence with \ufffd while preserving valid
# UTF-8 characters (RFC 3629). Fast-paths pure ASCII with zero iteration.
report_sanitize_utf8_json() {
    local LC_ALL=C
    local s="$1"
    if [[ "$s" != *[![:ascii:]]* ]]; then
        printf '%s' "$s"
        return 0
    fi
    local out="" len=${#s} i=0 b0 b1 b2 b3
    while [[ $i -lt $len ]]; do
        printf -v b0 '%d' "'${s:i:1}"
        b0=$((b0 & 255))
        if [[ $b0 -ge 0 && $b0 -lt 128 ]]; then
            out+="${s:i:1}"
            i=$((i + 1))
        elif [[ $b0 -ge 194 && $b0 -le 223 && $((i + 1)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            b1=$((b1 & 255))
            if [[ $b1 -ge 128 && $b1 -le 191 ]]; then
                out+="${s:i:2}"
                i=$((i + 2))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        elif [[ $b0 -ge 224 && $b0 -le 239 && $((i + 2)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 ]] && {
                [[ $b0 -eq 224 && $b1 -ge 160 && $b1 -le 191 ]] ||
                [[ $b0 -eq 237 && $b1 -ge 128 && $b1 -le 159 ]] ||
                [[ $b0 -ne 224 && $b0 -ne 237 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                out+="${s:i:3}"
                i=$((i + 3))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        elif [[ $b0 -ge 240 && $b0 -le 244 && $((i + 3)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            printf -v b3 '%d' "'${s:i+3:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            b3=$((b3 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 && $b3 -ge 128 && $b3 -le 191 ]] && {
                [[ $b0 -eq 240 && $b1 -ge 144 && $b1 -le 191 ]] ||
                [[ $b0 -eq 244 && $b1 -ge 128 && $b1 -le 143 ]] ||
                [[ $b0 -ge 241 && $b0 -le 243 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                out+="${s:i:4}"
                i=$((i + 4))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        else
            out+='\ufffd'
            i=$((i + 1))
        fi
    done
    printf '%s' "$out"
}

# Print a string as a valid UTF-8 JSON string literal (same policy as
# _octo_json_str in helpers/test-framework.sh; this runner does not source the
# framework). Valid UTF-8 and C0 controls are preserved/escaped; invalid UTF-8
# bytes become \ufffd.
report_json_str() {
    local LC_ALL=C
    local s="$1" code oct hex ch
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\b'/\\b}"
    s="${s//$'\f'/\\f}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    if [[ "$s" == *[[:cntrl:]]* ]]; then
        for code in 1 2 3 4 5 6 7 11 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 127; do
            printf -v oct '%o' "$code"
            printf -v ch '%b' "\\0$oct"
            if [[ "$s" == *"$ch"* ]]; then
                printf -v hex '%02x' "$code"
                s="${s//"$ch"/\\u00$hex}"
            fi
        done
    fi
    if [[ "$s" == *[![:ascii:]]* ]]; then
        s="$(report_sanitize_utf8_json "$s")"
    fi
    printf '"%s"' "$s"
}

# Record the first runner signal; later ones keep the original exit status.
# A supervisor may close our output pipe before signalling, so stop SIGPIPE
# from killing the runner before it writes the interruption record. When a
# suite is awaiting completion, unwind immediately so a signal arriving right
# before `wait` cannot let `wait` block on a hung suite.
report_signal() {
    trap '' PIPE
    [[ -n "$REPORT_SIGNAL" ]] || REPORT_SIGNAL="$1"
    if [[ "$IN_SUITE_WAIT" -eq 1 && -n "$ACTIVE_CHILD_PID" ]]; then
        cleanup_interrupted_suite
    fi
}

# Non-blocking liveness probe that never invokes ps (avoids blocking cancellation).
suite_alive_fast() {
    local p="$1" stat_line="" state=""
    kill -0 "$p" 2>/dev/null || return 1
    if [[ -r "/proc/$p/stat" ]]; then
        IFS= read -r stat_line < "/proc/$p/stat" 2>/dev/null || return 1
        state="${stat_line##*) }"
        [[ "${state%% *}" != "Z" ]]
        return $?
    fi
    return 0
}

# Monotonic millisecond clock for cancellation deadline accounting (never reads
# wall-clock EPOCHREALTIME). Fast-paths Linux /proc/uptime with zero forks and
# falls back to perl Time::HiRes or python3 time.monotonic on macOS/BSD within
# run-ci-step.py's 2s SIGKILL grace. Returns empty string if no monotonic clock
# exists, letting callers fall back to finite tick caps.
cleanup_now_ms() {
    local up="" secs="" cs="" mono=""
    if [[ -r /proc/uptime ]]; then
        IFS=' ' read -r up _ < /proc/uptime 2>/dev/null || up=""
        if [[ "$up" == *.* ]]; then
            secs="${up%%.*}"
            cs="${up#*.}"
            cs="${cs:0:2}"
            while [[ ${#cs} -lt 2 ]]; do cs="${cs}0"; done
            if [[ "$secs" =~ ^[0-9]+$ && "$cs" =~ ^[0-9]+$ ]]; then
                echo $(( 10#$secs * 1000 + 10#$cs * 10 ))
                return 0
            fi
        fi
    fi
    if command -v perl >/dev/null 2>&1; then
        mono="$(perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%d\n", clock_gettime(CLOCK_MONOTONIC) * 1000' 2>/dev/null || true)"
        if [[ "$mono" =~ ^[0-9]+$ ]]; then
            printf '%s\n' "$mono"
            return 0
        fi
    fi
    if command -v python3 >/dev/null 2>&1; then
        mono="$(python3 -I -S -c 'import time; print(int(time.monotonic() * 1000))' 2>/dev/null || true)"
        if [[ "$mono" =~ ^[0-9]+$ ]]; then
            printf '%s\n' "$mono"
            return 0
        fi
    fi
}

# Bounded recursive pgrep -P fallback for systems without /proc (e.g. macOS)
# when ps fails or times out on a foreground suite. Must run BEFORE signaling
# $spid so children are recorded before they can be reparented to PID 1.
scan_pgrep_descendants() {
    local deadline_ms="$1"; shift
    local queue=() seen=" " cur child out="" now_ms="" idx=0
    command -v pgrep >/dev/null 2>&1 || return 1
    for cur in "$@"; do
        [[ "$cur" =~ ^[1-9][0-9]*$ ]] || continue
        if [[ "$seen" != *" $cur "* ]]; then
            seen="${seen}${cur} "
            queue+=("$cur")
        fi
    done
    local max_nodes=32
    [[ -n "$deadline_ms" ]] || max_nodes=12
    while [[ "$idx" -lt "${#queue[@]}" && "$idx" -lt "$max_nodes" ]]; do
        if [[ -n "$deadline_ms" ]]; then
            now_ms="$(cleanup_now_ms)"
            [[ -z "$now_ms" || "$now_ms" -lt "$deadline_ms" ]] || break
        fi
        cur="${queue[$idx]}"
        idx=$((idx + 1))
        for child in $(pgrep -P "$cur" 2>/dev/null || true); do
            [[ "$child" =~ ^[1-9][0-9]*$ ]] || continue
            if [[ "$seen" != *" $child "* ]]; then
                seen="${seen}${child} "
                queue+=("$child")
                out="${out:+$out }$child"
            fi
        done
    done
    printf '%s' "$out"
}

# Fast Linux /proc fallback when ps fails or times out: walks /proc/<pid>/stat
# without invoking ps. Prints "<group_active>\t<extras>".
scan_procfs_fallback() {
    local root="$1" use_pgid_flag="$2" verified_pgid="$3" tracked="$4"
    [[ -r /proc/self/stat ]] || return 1
    command -v python3 >/dev/null 2>&1 || return 1
    python3 -I -S -c '
import os, sys
root = sys.argv[1]
use_pgid = sys.argv[2] == "1"
verified = sys.argv[3] == "1"
tracked = {t for t in sys.argv[4].split() if t}
ppid, pgid, stat = {}, {}, {}
for name in os.listdir("/proc"):
    if not name.isdigit():
        continue
    try:
        data = open(f"/proc/{name}/stat", "rb").read().decode("latin1")
        rp = data.rfind(")")
        if rp < 0:
            continue
        fields = data[rp + 2:].split()
        if len(fields) >= 3:
            stat[name], ppid[name], pgid[name] = fields[0], fields[1], fields[2]
    except OSError:
        continue
leader_own = use_pgid and root in stat and stat[root] != "Z" and pgid.get(root) == root
pgid_live = use_pgid and any(st != "Z" and pgid.get(p) == root for p, st in stat.items())
group_active = (leader_own or pgid_live) if verified else leader_own
def is_desc(p, match_pgid):
    seen = set()
    cur = p
    while cur and cur != "0" and cur not in seen:
        seen.add(cur)
        if cur == root or cur in tracked or (match_pgid and pgid.get(cur) == root):
            return True
        cur = ppid.get(cur, "")
    return False
extras = []
for p, st in stat.items():
    if st == "Z":
        continue
    if group_active:
        if pgid.get(p) != root and is_desc(p, True):
            extras.append(p)
    elif p == root or is_desc(p, False):
        extras.append(p)
print(("1" if group_active else "0") + "\t" + " ".join(extras))
' "$root" "$use_pgid_flag" "$verified_pgid" "$tracked" 2>/dev/null
}

# Inspect the suite's process tree in one bounded ps+awk pass (max_ticks * 20ms)
# so slow or failing ps/awk cannot abort cancellation under pipefail or push
# teardown past a supervisor's SIGKILL grace window. Tracks live PGID membership
# separately from leader liveness when verified_pgid=1 so a reparented member of
# a verified private group is never abandoned after the leader disappears.
# Prints "<group_active>\t<space-separated non-PGID/tree PIDs>".
# Returns 0 on success, 124 on timeout, 1 on ps/awk failure.
scan_suite_procs_bounded() {
    local root="$1" use_pgid_flag="$2" verified_pgid="$3" tracked="$4" max_ticks="${5:-4}"
    local base ps_file out_file pid_file rc_file sub_pid rc=1 ticks=0 child_p=""
    if [[ -z "${RUNNER_TMP_DIR:-}" ]]; then
        return 1
    fi
    base="$RUNNER_TMP_DIR/scan.$$.$RANDOM"
    ps_file="${base}.ps"
    out_file="${base}.out"
    pid_file="${base}.pid"
    rc_file="${base}.rc"
    (
        trap - HUP INT TERM PIPE
        trap '' XFSZ 2>/dev/null || true
        ps -ax -o pid=,ppid=,pgid=,stat= > "$ps_file" 2>/dev/null &
        p=$!
        printf '%s\n' "$p" > "$pid_file" 2>/dev/null || true
        s_rc=0
        wait "$p" 2>/dev/null || s_rc=$?
        if [[ "$s_rc" -ne 0 ]]; then
            printf '%s\n' "$s_rc" > "$rc_file" 2>/dev/null || true
            exit "$s_rc"
        fi
        awk -v root="$root" -v use_pgid="$use_pgid_flag" -v verified="$verified_pgid" -v tracked="$tracked" '
            BEGIN {
                n_t = split(tracked, t_arr, " ")
                for (i = 1; i <= n_t; i++) {
                    if (t_arr[i] != "") is_tracked[t_arr[i]] = 1
                }
            }
            function is_desc(p, match_pgid,    cur) {
                ++gen
                cur = p
                while (cur != "" && cur != "0" && seen[cur] != gen) {
                    seen[cur] = gen
                    if (cur == root || (cur in is_tracked) || (match_pgid && pgid[cur] == root)) return 1
                    cur = ppid[cur]
                }
                return 0
            }
            {
                p = $1; pp = $2; g = $3; st = $4
                ppid[p] = pp; pgid[p] = g; stat[p] = st
                pids[++n] = p
            }
            END {
                leader_own = (use_pgid && stat[root] != "" && substr(stat[root], 1, 1) != "Z" && pgid[root] == root) ? 1 : 0
                pgid_live = 0
                if (use_pgid) {
                    for (i = 1; i <= n; i++) {
                        p = pids[i]
                        if (substr(stat[p], 1, 1) != "Z" && pgid[p] == root) {
                            pgid_live = 1
                            break
                        }
                    }
                }
                group_active = verified ? ((leader_own || pgid_live) ? 1 : 0) : leader_own
                extras = ""
                for (i = 1; i <= n; i++) {
                    p = pids[i]
                    if (substr(stat[p], 1, 1) == "Z") continue
                    if (group_active) {
                        if (pgid[p] != root && is_desc(p, 1)) {
                            extras = (extras == "" ? p : extras " " p)
                        }
                    } else if (p == root || is_desc(p, 0)) {
                        extras = (extras == "" ? p : extras " " p)
                    }
                }
                print group_active "\t" extras
            }
        ' "$ps_file" > "$out_file" 2>/dev/null &
        p=$!
        printf '%s\n' "$p" > "$pid_file" 2>/dev/null || true
        s_rc=0
        wait "$p" 2>/dev/null || s_rc=$?
        printf '%s\n' "$s_rc" > "$rc_file" 2>/dev/null || true
    ) >/dev/null 2>&1 &
    sub_pid=$!
    while [[ ! -s "$rc_file" ]]; do
        if [[ "$ticks" -ge "$max_ticks" ]]; then
            if [[ -s "$pid_file" ]]; then
                IFS= read -r child_p < "$pid_file" || true
                [[ -z "$child_p" ]] || kill -KILL "$child_p" 2>/dev/null || true
            fi
            kill -KILL "$sub_pid" 2>/dev/null || true
            wait "$sub_pid" 2>/dev/null || true
            rm -f "$ps_file" "$out_file" "$pid_file" "$rc_file" 2>/dev/null || true
            return 124
        fi
        sleep 0.02
        ticks=$((ticks + 1))
    done
    wait "$sub_pid" 2>/dev/null || true
    IFS= read -r rc < "$rc_file" || rc=1
    if [[ "$rc" == "0" && -s "$out_file" ]]; then
        cat "$out_file"
        rm -f "$ps_file" "$out_file" "$pid_file" "$rc_file" 2>/dev/null || true
        return 0
    fi
    rm -f "$ps_file" "$out_file" "$pid_file" "$rc_file" 2>/dev/null || true
    return 1
}

# Clean up leaked PGID siblings and full descendant tree before leader exits.
# Bounds each ps scan so a stalled ps cannot block suite completion.
kill_pgid_siblings() {
    local pgid="$1" int_file="${2:-}" pid killed passes=0 ticks ps_timed_out
    local ps_dir="${RUNNER_TMP_DIR:-${TMPDIR:-/tmp}}" ps_tmp="" sub_pid ps_child_p ps_rc
    [[ "$pgid" =~ ^[1-9][0-9]*$ && "$pgid" != "1" ]] || return 0
    if [[ -n "$int_file" ]]; then
        ps_tmp="${int_file}.pgid.ps"
    else
        ps_tmp="$(mktemp "${ps_dir%/}/octo-pgid-ps.XXXXXX" 2>/dev/null)" || return 0
    fi
    while [[ "$passes" -lt 10 ]]; do
        [[ -z "$int_file" || ! -e "$int_file" ]] || break
        passes=$((passes + 1))
        killed=false
        rm -f "$ps_tmp" "${ps_tmp}.pid" "${ps_tmp}.rc" 2>/dev/null || true
        (
            trap - HUP INT TERM PIPE
            trap '' XFSZ 2>/dev/null || true
            ps -ax -o pid=,pgid=,ppid=,stat= > "$ps_tmp" 2>/dev/null &
            p=$!
            printf '%s\n' "$p" > "${ps_tmp}.pid" 2>/dev/null || true
            s_rc=0
            wait "$p" 2>/dev/null || s_rc=$?
            printf '%s\n' "$s_rc" > "${ps_tmp}.rc" 2>/dev/null || true
        ) >/dev/null 2>&1 &
        sub_pid=$!
        ticks=0
        ps_timed_out=false
        while [[ ! -s "${ps_tmp}.rc" ]]; do
            if [[ -n "$int_file" && -e "$int_file" ]] || [[ "$ticks" -ge 20 ]]; then
                ps_child_p=""
                if [[ -s "${ps_tmp}.pid" ]]; then
                    IFS= read -r ps_child_p < "${ps_tmp}.pid" || true
                fi
                if [[ -n "$ps_child_p" ]]; then
                    pkill -KILL -P "$ps_child_p" 2>/dev/null || true
                    kill -KILL "$ps_child_p" 2>/dev/null || true
                fi
                kill -KILL "$sub_pid" 2>/dev/null || true
                wait "$sub_pid" 2>/dev/null || true
                ps_timed_out=true
                break
            fi
            sleep 0.02
            ticks=$((ticks + 1))
        done
        if [[ "$ps_timed_out" == true ]]; then
            break
        fi
        wait "$sub_pid" 2>/dev/null || true
        ps_rc=""
        IFS= read -r ps_rc < "${ps_tmp}.rc" || ps_rc=1
        [[ "$ps_rc" == "0" ]] || break
        ps_child_p=""
        if [[ -s "${ps_tmp}.pid" ]]; then
            IFS= read -r ps_child_p < "${ps_tmp}.pid" || true
        fi
        for pid in $(awk -v root="$pgid" -v skip1="$sub_pid" -v skip2="$ps_child_p" '
            function is_desc(p,    cur) {
                ++gen
                cur = p
                while (cur != "" && cur != "0" && seen[cur] != gen) {
                    seen[cur] = gen
                    if (cur == root || pgid[cur] == root) return 1
                    cur = ppid[cur]
                }
                return 0
            }
            { p = $1; pgid[p] = $2; ppid[p] = $3; stat[p] = $4; pids[++n] = p }
            END {
                for (i = 1; i <= n; i++) {
                    p = pids[i]
                    if (p == root || p == skip1 || (skip2 != "" && p == skip2) || substr(stat[p], 1, 1) == "Z") continue
                    if (pgid[p] == root || is_desc(p)) print p
                }
            }
        ' "$ps_tmp" 2>/dev/null); do
            if kill -KILL "$pid" 2>/dev/null; then
                killed=true
            fi
        done
        [[ "$killed" == true ]] || break
    done
    rm -f "$ps_tmp" "${ps_tmp}.pid" "${ps_tmp}.rc" 2>/dev/null || true
}

# Suite leader wrapper executed in its own bash process when python3 is present
# (giving private PGID when requested, restored SIGINT/SIGQUIT/SIGPIPE, and
# Linux subreaper adoption even on controlling PTYs or Bash without job control).
SUITE_LEADER_SCRIPT='
case_file="$1"; last_file="$2"; int_file="$3"; own_pgid="$4"; skip_probes="$5"
shift 5
trap ":" HUP INT TERM PIPE
suite_rc=0
(
    trap - HUP INT TERM PIPE
    if [[ -n "$case_file" ]]; then
        export OCTO_CASE_TIMING_FILE="$case_file" OCTO_LAST_CASE_FILE="$last_file"
    fi
    if [[ -n "$int_file" ]]; then
        if [[ -n "${BASHPID:-}" ]]; then
            printf "%s\n" "$BASHPID" > "${int_file}.spid" 2>/dev/null || true
        else
            sh -c '\''printf "%s\n" "$PPID"'\'' > "${int_file}.spid" 2>/dev/null || true
        fi
    fi
    [[ "$skip_probes" == false ]] || export OCTOPUS_SKIP_PROVIDER_PROBES=true
    exec "$@"
) <&0 || suite_rc=$?
if [[ -n "$int_file" && -e "$int_file" ]]; then
    : > "${int_file}.held" 2>/dev/null || true
    while :; do sleep 1; done
fi
ps_tmp=""
if [[ -n "$int_file" ]]; then
    ps_tmp="${int_file}.leader.ps"
else
    ps_tmp="$(mktemp "${TMPDIR:-/tmp}/octo-leader-ps.XXXXXX" 2>/dev/null)" || ps_tmp=""
fi
if [[ -n "$ps_tmp" ]]; then
    passes=0
    while [[ "$passes" -lt 10 ]]; do
        [[ -z "$int_file" || ! -e "$int_file" ]] || break
        passes=$((passes + 1))
        killed=false
        rm -f "$ps_tmp" "${ps_tmp}.pid" "${ps_tmp}.rc" 2>/dev/null || true
        (
            trap - HUP INT TERM PIPE
            trap "" XFSZ 2>/dev/null || true
            ps -ax -o pid=,pgid=,ppid=,stat= > "$ps_tmp" 2>/dev/null &
            p=$!
            printf "%s\n" "$p" > "${ps_tmp}.pid" 2>/dev/null || true
            s_rc=0
            wait "$p" 2>/dev/null || s_rc=$?
            printf "%s\n" "$s_rc" > "${ps_tmp}.rc" 2>/dev/null || true
        ) >/dev/null 2>&1 &
        sub_pid=$!
        ticks=0
        ps_timed_out=false
        while [[ ! -s "${ps_tmp}.rc" ]]; do
            if [[ -n "$int_file" && -e "$int_file" ]] || [[ "$ticks" -ge 20 ]]; then
                ps_child_p=""
                if [[ -s "${ps_tmp}.pid" ]]; then
                    IFS= read -r ps_child_p < "${ps_tmp}.pid" || true
                fi
                if [[ -n "$ps_child_p" ]]; then
                    pkill -KILL -P "$ps_child_p" 2>/dev/null || true
                    kill -KILL "$ps_child_p" 2>/dev/null || true
                fi
                kill -KILL "$sub_pid" 2>/dev/null || true
                wait "$sub_pid" 2>/dev/null || true
                ps_timed_out=true
                break
            fi
            sleep 0.02
            ticks=$((ticks + 1))
        done
        if [[ "$ps_timed_out" == true ]]; then
            break
        fi
        wait "$sub_pid" 2>/dev/null || true
        ps_rc=""
        IFS= read -r ps_rc < "${ps_tmp}.rc" || ps_rc=1
        [[ "$ps_rc" == "0" ]] || break
        ps_child_p=""
        if [[ -s "${ps_tmp}.pid" ]]; then
            IFS= read -r ps_child_p < "${ps_tmp}.pid" || true
        fi
        for pid in $(awk -v root="$$" -v own="$own_pgid" -v skip1="$sub_pid" -v skip2="$ps_child_p" '\''
            function is_desc(p,    cur) {
                ++gen
                cur = p
                while (cur != "" && cur != "0" && seen[cur] != gen) {
                    seen[cur] = gen
                    if (cur == root || (own == 1 && pgid[cur] == root)) return 1
                    cur = ppid[cur]
                }
                return 0
            }
            { p = $1; pgid[p] = $2; ppid[p] = $3; stat[p] = $4; pids[++n] = p }
            END {
                for (i = 1; i <= n; i++) {
                    p = pids[i]
                    if (p == root || p == skip1 || (skip2 != "" && p == skip2) || substr(stat[p], 1, 1) == "Z") continue
                    if ((own == 1 && pgid[p] == root) || is_desc(p)) print p
                }
            }
        '\'' "$ps_tmp" 2>/dev/null); do
            if kill -KILL "$pid" 2>/dev/null; then
                killed=true
            fi
        done
        [[ "$killed" == true ]] || break
    done
    rm -f "$ps_tmp" "${ps_tmp}.pid" "${ps_tmp}.rc" 2>/dev/null || true
fi
if [[ -n "$int_file" ]]; then
    # In-process atomic O_CREAT|O_EXCL mutex (no external mkdir child that a
    # group TERM could kill after creating the lock): whichever wins owns exit.
    set -C
    if { printf "" > "${int_file}.lock"; } 2>/dev/null; then
        set +C
    else
        set +C
        : > "${int_file}.held" 2>/dev/null || true
        while :; do sleep 1; done
    fi
fi
exit "$suite_rc"
'

# Split space-separated PIDs into extra_arr without <<< (Bash 3.2 writes
# here-strings to a temp file, which fails with SIGXFSZ under ulimit -f 0).
cleanup_split_pids() {
    local rest="$1" tok=""
    extra_arr=()
    while [[ -n "$rest" ]]; do
        rest="${rest#"${rest%%[! ]*}"}"
        [[ -n "$rest" ]] || break
        tok="${rest%% *}"
        extra_arr+=("$tok")
        if [[ "$rest" == *" "* ]]; then
            rest="${rest#* }"
        else
            rest=""
        fi
    done
}

# Terminate the active suite (private process group plus any setsid descendants),
# record the interruption, and exit. Atomic noclobber lock ($int_file.lock) is
# acquired in-process so neither leader nor cleanup can deadlock on group TERM.
# Enforces a cumulative 280ms deadline so final SIGKILL + record write always
# finish well before run-ci-step.py's 2s supervisor SIGKILL grace expires.
cleanup_interrupted_suite() {
    local pid="$ACTIVE_CHILD_PID" use_pgid="$ACTIVE_USE_PGID" int_file="$ACTIVE_INT_FILE"
    local verified_pgid="$ACTIVE_VERIFIED_PGID"
    local test_rc=0 use_pgid_flag=0 locked=false
    local scan_out="" own_pgid=0 scanned_group=0 extras="" tracked="" spid="" pgrep_out="" p
    local scan_rc=0 scan_timed_out=false scan_confirmed_empty=false scan_pass=0 grace_ticks=0
    local newly_stopped stopped_pids="" sent_pgid_term=false
    local start_ms="" deadline_ms="" grace_until_ms="" now_ms="" rem_ms=0 pass_ticks=0
    local extra_arr=()
    IN_SUITE_WAIT=0
    ACTIVE_CHILD_PID=""
    trap '' HUP INT TERM PIPE XFSZ 2>/dev/null || trap '' HUP INT TERM PIPE
    start_ms="$(cleanup_now_ms)"
    if [[ "$start_ms" =~ ^[0-9]+$ ]]; then
        deadline_ms=$((start_ms + 280))
        grace_until_ms=$((start_ms + 140))
    fi
    if [[ -n "$int_file" ]]; then
        : > "$int_file" 2>/dev/null || true
        set -C
        if { printf "" > "${int_file}.lock"; } 2>/dev/null; then
            locked=true
        fi
        set +C
    fi
    if [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != "1" ]]; then
        [[ "$use_pgid" == true ]] && use_pgid_flag=1
        if [[ -z "$int_file" || "$locked" == true ]]; then
            if [[ "$use_pgid" == true && -n "$int_file" && -e "${int_file}.pgid" ]]; then
                verified_pgid=1
            fi
            if [[ -n "$int_file" && -s "${int_file}.spid" ]]; then
                IFS= read -r spid < "${int_file}.spid" || spid=""
                [[ "$spid" =~ ^[1-9][0-9]*$ && "$spid" != "1" ]] || spid=""
            fi
            own_pgid="$verified_pgid"
            # On Linux (where PR_SET_CHILD_SUBREAPER keeps setsid descendants under
            # $pid), signal an isolated private process group immediately before any
            # ps scan. On non-Linux (macOS/BSD, no subreaper) and foreground
            # controlling-TTY suites, run the bounded scan first so setsid/background
            # descendants are recorded before their parent exits and reparents them
            # to PID 1.
            if [[ "$own_pgid" -eq 1 && -r /proc/self/stat ]]; then
                kill -TERM -- "-$pid" 2>/dev/null || true
                sent_pgid_term=true
            elif [[ "$own_pgid" -ne 1 && -n "$spid" ]]; then
                tracked="$spid"
            fi
            scan_out=""
            scan_rc=0
            pass_ticks=4
            [[ -r /proc/self/stat ]] || pass_ticks=2
            scan_out="$(scan_suite_procs_bounded "$pid" "$use_pgid_flag" "$verified_pgid" "$tracked" "$pass_ticks")" || scan_rc=$?
            if [[ "$scan_rc" -ne 0 ]]; then
                [[ "$scan_rc" -eq 124 ]] && scan_timed_out=true
                # On Linux, /proc walk succeeds in <15ms even when ps fails or hangs.
                scan_out=""
                if scan_out="$(scan_procfs_fallback "$pid" "$use_pgid_flag" "$verified_pgid" "$tracked")"; then
                    scan_rc=0
                elif [[ "$own_pgid" -ne 1 || ! -r /proc/self/stat ]]; then
                    # On systems without /proc (e.g. macOS/BSD), record descendants
                    # via pgrep -P before signaling so foreground or setsid() children
                    # cannot be orphaned first.
                    pgrep_out="$(scan_pgrep_descendants "${grace_until_ms:-}" "$pid" "$spid" 2>/dev/null || true)"
                    if [[ -n "$pgrep_out" ]]; then
                        cleanup_split_pids "$pgrep_out"
                        for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                            if [[ " $tracked " != *" $p "* ]]; then
                                tracked="${tracked:+$tracked }$p"
                            fi
                        done
                    fi
                fi
            fi
            if [[ "$scan_rc" -eq 0 && -n "$scan_out" ]]; then
                scanned_group="${scan_out%%$'\t'*}"
                if [[ "$scan_out" == *$'\t'* ]]; then
                    extras="${scan_out#*$'\t'}"
                else
                    extras=""
                fi
                if [[ "$scanned_group" -eq 1 ]]; then
                    verified_pgid=1
                    own_pgid=1
                else
                    own_pgid=0
                    scan_confirmed_empty=true
                fi
                if [[ -n "$extras" ]]; then
                    cleanup_split_pids "$extras"
                    for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                        if [[ " $tracked " != *" $p "* ]]; then
                            tracked="${tracked:+$tracked }$p"
                        fi
                    done
                fi
            fi
            # Deliver TERM to the isolated PGID (if not already sent pre-scan) and
            # to all recorded non-PGID/foreground descendants (children first, then
            # $spid and $pid on foreground runs).
            if [[ "$own_pgid" -eq 1 && "$sent_pgid_term" == false ]]; then
                kill -TERM -- "-$pid" 2>/dev/null || true
                sent_pgid_term=true
            fi
            if [[ -n "$tracked" ]]; then
                cleanup_split_pids "$tracked"
                for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                    [[ "$p" == "$pid" || ( -n "$spid" && "$p" == "$spid" ) ]] && continue
                    kill -TERM "$p" 2>/dev/null || true
                done
            fi
            if [[ "$own_pgid" -ne 1 ]]; then
                [[ -z "$spid" ]] || kill -TERM "$spid" 2>/dev/null || true
                kill -TERM "$pid" 2>/dev/null || true
            fi
            # Grace window bounded by both monotonic clock and a finite tick cap
            # (never waits for wall time to catch up and never invokes blocking ps).
            local max_grace_ticks=4
            [[ -n "$grace_until_ms" ]] || max_grace_ticks=3
            [[ "$scan_timed_out" == false ]] || max_grace_ticks=1
            while [[ "$grace_ticks" -lt "$max_grace_ticks" ]]; do
                if [[ -n "$grace_until_ms" ]]; then
                    now_ms="$(cleanup_now_ms)"
                    [[ -z "$now_ms" || "$now_ms" -lt "$grace_until_ms" ]] || break
                fi
                if [[ "$own_pgid" -eq 1 ]]; then
                    if [[ -n "$int_file" && -e "${int_file}.held" && -z "$tracked" ]]; then
                        break
                    fi
                elif [[ -n "$int_file" && -e "${int_file}.held" && ( -z "$tracked" || "$tracked" == "$spid" ) ]]; then
                    break
                elif [[ -z "$tracked" ]] && ! suite_alive_fast "$pid"; then
                    break
                fi
                sleep 0.02
                grace_ticks=$((grace_ticks + 1))
            done
            # Re-check pgid/spid markers in case startup finished right after launch.
            if [[ "$own_pgid" -ne 1 && "$scan_confirmed_empty" == false && "$use_pgid" == true && -n "$int_file" && -e "${int_file}.pgid" ]]; then
                verified_pgid=1
                own_pgid=1
            fi
            if [[ -z "$spid" && -n "$int_file" && -s "${int_file}.spid" ]]; then
                IFS= read -r spid < "${int_file}.spid" || spid=""
                if [[ "$spid" =~ ^[1-9][0-9]*$ && "$spid" != "1" && " $tracked " != *" $spid "* ]]; then
                    tracked="${tracked:+$tracked }$spid"
                fi
            fi
            # Freeze the private PGID (or direct foreground suite PID) and converge
            # SIGSTOP across non-PGID descendants while staying within deadline_ms.
            if [[ "$own_pgid" -eq 1 ]]; then
                kill -STOP -- "-$pid" 2>/dev/null || true
            elif [[ -n "$spid" ]]; then
                kill -STOP "$spid" 2>/dev/null || true
                stopped_pids="${stopped_pids:+$stopped_pids }$spid"
            fi
            while [[ "$scan_pass" -lt 3 ]]; do
                pass_ticks=2
                if [[ -n "$deadline_ms" ]]; then
                    now_ms="$(cleanup_now_ms)"
                    if [[ "$now_ms" =~ ^[0-9]+$ ]]; then
                        rem_ms=$((deadline_ms - now_ms))
                        [[ "$rem_ms" -ge 40 ]] || break
                        pass_ticks=$(( (rem_ms - 20) / 20 ))
                        [[ "$pass_ticks" -le 3 ]] || pass_ticks=3
                        [[ "$pass_ticks" -ge 1 ]] || pass_ticks=1
                    fi
                fi
                scan_pass=$((scan_pass + 1))
                newly_stopped=false
                scan_out=""
                scan_rc=0
                if [[ "$scan_timed_out" == true ]]; then
                    scan_out="$(scan_procfs_fallback "$pid" "$use_pgid_flag" "$verified_pgid" "$tracked")" || scan_rc=$?
                else
                    scan_out="$(scan_suite_procs_bounded "$pid" "$use_pgid_flag" "$verified_pgid" "$tracked" "$pass_ticks")" || scan_rc=$?
                    if [[ "$scan_rc" -ne 0 ]]; then
                        [[ "$scan_rc" -eq 124 ]] && scan_timed_out=true
                        scan_out=""
                        if scan_out="$(scan_procfs_fallback "$pid" "$use_pgid_flag" "$verified_pgid" "$tracked")"; then
                            scan_rc=0
                        fi
                    fi
                fi
                if [[ "$scan_rc" -ne 0 || -z "$scan_out" ]]; then
                    if [[ ! -r /proc/self/stat ]]; then
                        pgrep_out="$(scan_pgrep_descendants "${deadline_ms:-}" "$pid" "$spid" 2>/dev/null || true)"
                        if [[ -n "$pgrep_out" ]]; then
                            cleanup_split_pids "$pgrep_out"
                            for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                                [[ "$p" == "$pid" ]] && continue
                                if [[ " $tracked " != *" $p "* ]]; then
                                    tracked="${tracked:+$tracked }$p"
                                fi
                                if [[ " $stopped_pids " != *" $p "* ]]; then
                                    kill -STOP "$p" 2>/dev/null || true
                                    stopped_pids="${stopped_pids:+$stopped_pids }$p"
                                    newly_stopped=true
                                fi
                            done
                        fi
                    fi
                    break
                fi
                scanned_group="${scan_out%%$'\t'*}"
                if [[ "$scan_out" == *$'\t'* ]]; then
                    extras="${scan_out#*$'\t'}"
                else
                    extras=""
                fi
                if [[ "$scanned_group" -eq 1 ]]; then
                    verified_pgid=1
                    if [[ "$own_pgid" -ne 1 ]]; then
                        own_pgid=1
                        kill -STOP -- "-$pid" 2>/dev/null || true
                    fi
                else
                    own_pgid=0
                fi
                if [[ -n "$extras" ]]; then
                    cleanup_split_pids "$extras"
                    for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                        [[ "$p" == "$pid" ]] && continue
                        if [[ " $tracked " != *" $p "* ]]; then
                            tracked="${tracked:+$tracked }$p"
                        fi
                        if [[ " $stopped_pids " != *" $p "* ]]; then
                            kill -STOP "$p" 2>/dev/null || true
                            stopped_pids="${stopped_pids:+$stopped_pids }$p"
                            newly_stopped=true
                        fi
                    done
                fi
                [[ "$newly_stopped" == true ]] || break
            done
            if [[ "$own_pgid" -eq 1 ]]; then
                kill -KILL -- "-$pid" 2>/dev/null || true
            fi
            if [[ -n "$tracked" ]]; then
                cleanup_split_pids "$tracked"
                for p in ${extra_arr[@]+"${extra_arr[@]}"}; do
                    [[ "$p" == "$pid" ]] || kill -KILL "$p" 2>/dev/null || true
                done
            fi
            if [[ "$own_pgid" -ne 1 ]]; then
                kill -KILL "$pid" 2>/dev/null || true
            fi
        fi
        wait "$pid" 2>/dev/null || test_rc=$?
    fi
    [[ -z "$int_file" ]] || rm -rf "$int_file" "${int_file}.held" "${int_file}.lock" "${int_file}.pgid" "${int_file}.spid" 2>/dev/null || true
    if [[ "$ACTIVE_SUITE_NAME" == *.test.mjs || "$test_rc" -eq 0 || "$test_rc" -eq 127 ]]; then
        test_rc="$REPORT_SIGNAL"
    fi
    if [[ -n "$REPORT_JSONL" ]]; then
        write_suite_record "$ACTIVE_SUITE_NAME" "$test_rc" "$ACTIVE_REPORT_START" \
            "$ACTIVE_CASE_FILE" "$ACTIVE_LAST_FILE" true || true
        rm -f "$ACTIVE_LAST_FILE" 2>/dev/null || true
    fi
    # Expose a Node suite's cancellation signal to the supervising process.
    if [[ "$ACTIVE_SUITE_NAME" == *.test.mjs ]]; then
        [[ -z "$RUNNER_TMP_DIR" ]] || rm -rf "$RUNNER_TMP_DIR"
        local signal_number=$((REPORT_SIGNAL - 128))
        trap - "$signal_number"
        kill -s "$signal_number" "$$"
    fi
    exit "$REPORT_SIGNAL"
}

# Print the first user-controlled symlink among the ancestors of $1 (absolute)
# and succeed; fail when there is none. Root-owned links in root-owned
# directories that group and others cannot write (macOS /var, /tmp) are trusted.
report_symlink_ancestor() {
    local rest="${1%/*}" cur="" part
    rest="${rest#/}"
    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        [[ -n "$part" && "$part" != . ]] || continue
        cur="$cur/$part"
        [[ -L "$cur" ]] || continue
        if [[ -z "$(find "$cur" -maxdepth 0 -user 0 -print 2>/dev/null)" ]] ||
            [[ -z "$(find "${cur%/*}/" -maxdepth 0 -user 0 ! -perm -0020 ! -perm -0002 -print 2>/dev/null)" ]]; then
            printf '%s\n' "$cur"
            return 0
        fi
    done
    return 1
}

# Millisecond clock: monotonic via python3, else wall-clock seconds * 1000.
report_now_ms() {
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -S -c 'import time; print(int(time.monotonic() * 1000))'
    else
        echo $(( $(date +%s) * 1000 ))
    fi
}

# Map a tests/-relative suite id to its runner category.
suite_category() {
    case "$1" in
        */*) printf '%s' "${1%%/*}" ;;
        *) printf 'root' ;;
    esac
}

# Function to run a test suite
run_test_suite() {
    local test_file="$1"
    local test_name
    local suite_start suite_end suite_duration
    # Show relative path from tests/ for clarity
    test_name="${test_file#"$SCRIPT_DIR"/}"

    echo ""
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}Running: ${test_name}${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    TOTAL_SUITES=$((TOTAL_SUITES + 1))
    local report_start=0 case_file="" last_file="" node_tmp_dir=""
    if [[ -n "$REPORT_JSONL" ]]; then
        # One fresh case file per execution, created exclusively with a short
        # name so reruns never collide and long suite names never hit NAME_MAX.
        case_file="$(mktemp "$REPORT_JSONL.cases/suite.XXXXXX" 2>/dev/null)" || {
            echo -e "${RED}Cannot create case file in: $REPORT_JSONL.cases${NC}" >&2
            exit 2
        }
        last_file="${case_file}.last"
        report_start="$(report_now_ms)"
    fi
    local skip_probes=true
    local suite_command=(bash "$test_file")
    if [[ "$test_file" == "$SCRIPT_DIR/live/"* ]]; then
        skip_probes=false
    fi
    if [[ "$test_file" == *.test.mjs ]]; then
        if [[ -z "$RUNNER_TMP_DIR" ]] ||
           ! node_tmp_dir="$(mktemp -d "$RUNNER_TMP_DIR/node.XXXXXX" 2>/dev/null)"; then
            echo -e "${RED}Cannot create temporary directory for: $test_name${NC}" >&2
            rm -f "$case_file"
            exit 2
        fi
        suite_command=("${BASH:-bash}" -c '
            unset NODE_TEST_CONTEXT NODE_OPTIONS
            export TMPDIR="$1" TMP="$1" TEMP="$1"
            shift
            exec node --test "$@"
        ' _ "$node_tmp_dir")
        if [[ -n "$case_file" ]]; then
            suite_command+=("--import=$SCRIPT_DIR/helpers/node-case-reporter.mjs")
            suite_command+=(--test-reporter=tap "--test-reporter=$SCRIPT_DIR/helpers/node-case-reporter.mjs")
            suite_command+=(--test-reporter-destination=stdout --test-reporter-destination=stdout)
        fi
        suite_command+=("$test_file")
    fi
    suite_start="$(date +%s)"

    # Non-live suites must never launch real provider/auth probes. Besides
    # spending API quota, a CLI blocked on Keychain can stall the entire gate.
    # When not reading a controlling terminal (and job control is available),
    # isolate the suite in its own process group whose leader catches TERM so
    # PGID ownership persists until SIGKILL and leaking suites are swept on
    # normal exit. On controlling-terminal runs or shells without job control,
    # stay in the foreground group so terminal reads never stop on SIGTTIN.
    if [[ -n "$REPORT_SIGNAL" ]]; then
        rm -f "$case_file" "$last_file"
        exit "$REPORT_SIGNAL"
    fi
    local int_file="" use_pgid=false use_pgid_flag=0 has_python3=false has_perl=false monitor_on=false
    if [[ -n "$RUNNER_TMP_DIR" ]]; then
        int_file="$RUNNER_TMP_DIR/int.$TOTAL_SUITES"
    fi
    command -v python3 >/dev/null 2>&1 && has_python3=true
    command -v perl >/dev/null 2>&1 && has_perl=true
    ACTIVE_SUITE_NAME="$test_name"
    ACTIVE_REPORT_START="$report_start"
    ACTIVE_CASE_FILE="$case_file"
    ACTIVE_LAST_FILE="$last_file"
    ACTIVE_CHILD_PID=""
    ACTIVE_USE_PGID=false
    ACTIVE_VERIFIED_PGID=0
    ACTIVE_INT_FILE="$int_file"
    IN_SUITE_WAIT=0
    local test_rc=0 child_pid
    # Only isolate into a background PGID when no controlling terminal is
    # attached: even with stdin redirected to /dev/null, a suite opening
    # /dev/tty directly would stop on SIGTTIN from a background process group.
    if ! (: </dev/tty) 2>/dev/null; then
        if set -m 2>/dev/null; then
            monitor_on=true
            use_pgid=true
            use_pgid_flag=1
        elif [[ "$has_python3" == true || "$has_perl" == true ]]; then
            use_pgid=true
            use_pgid_flag=1
        fi
    else
        set +m 2>/dev/null || true
    fi
    if [[ "$has_python3" == true ]]; then
        python3 -I -S -c '
import ctypes, os, signal, sys
if sys.argv[1] == "1":
    try:
        os.setpgid(0, 0)
    except OSError:
        pass
    if sys.argv[2] and os.getpgrp() == os.getpid():
        try:
            open(sys.argv[2] + ".pgid", "w").close()
        except OSError:
            pass
signal.signal(signal.SIGINT, signal.SIG_DFL)
signal.signal(signal.SIGQUIT, signal.SIG_DFL)
signal.signal(signal.SIGPIPE, signal.SIG_DFL)
if sys.platform.startswith("linux"):
    try:
        ctypes.CDLL(None).prctl(36, 1, 0, 0, 0)
    except Exception:
        pass
os.execvp(sys.argv[3], sys.argv[3:])
' "$use_pgid_flag" "$int_file" "${BASH:-bash}" -c "$SUITE_LEADER_SCRIPT" _ \
            "$case_file" "$last_file" "$int_file" "$use_pgid_flag" "$skip_probes" "${suite_command[@]}" <&0 &
        child_pid=$!
        [[ "$monitor_on" == false ]] || set +m 2>/dev/null || true
    elif [[ "$has_perl" == true ]]; then
        perl -MPOSIX -e '
my $pg = shift @ARGV;
my $int_file = shift @ARGV;
if ($pg eq "1") {
    eval { setpgrp(0, 0) };
    if ($int_file ne "" && getpgrp(0) == $$) {
        if (open my $fh, ">", "$int_file.pgid") { close $fh; }
    }
}
$SIG{INT} = "DEFAULT";
$SIG{QUIT} = "DEFAULT";
$SIG{PIPE} = "DEFAULT";
if ($^O eq "linux") {
    my $m = (POSIX::uname())[4];
    my $nr = $m eq "x86_64" ? 157 : ($m =~ /^(aarch64|arm64)$/ ? 167 : ($m =~ /^i[3-6]86$/ ? 172 : 0));
    eval { syscall($nr, 36, 1, 0, 0, 0) } if $nr;
}
exec @ARGV or exit 127;
' "$use_pgid_flag" "$int_file" "${BASH:-bash}" -c "$SUITE_LEADER_SCRIPT" _ \
            "$case_file" "$last_file" "$int_file" "$use_pgid_flag" "$skip_probes" "${suite_command[@]}" <&0 &
        child_pid=$!
        [[ "$monitor_on" == false ]] || set +m 2>/dev/null || true
    elif env --default-signal=INT,QUIT,PIPE true 2>/dev/null; then
        # Portable fallback without python3 or perl: restores SIGINT/SIGQUIT/SIGPIPE.
        # A child that calls setsid() after its parent exits on a controlling terminal
        # requires an OS subreaper (python3/perl on Linux) and is outside shell containment.
        env --default-signal=INT,QUIT,PIPE "${BASH:-bash}" -c "$SUITE_LEADER_SCRIPT" _ \
            "$case_file" "$last_file" "$int_file" "$use_pgid_flag" "$skip_probes" "${suite_command[@]}" <&0 &
        child_pid=$!
        [[ "$monitor_on" == false ]] || set +m 2>/dev/null || true
    elif [[ "$use_pgid" == true ]]; then
        (
            set +m 2>/dev/null || true
            trap ':' HUP INT TERM PIPE
            my_pgid=""
            if [[ -n "${BASHPID:-}" ]]; then
                my_pgid="$BASHPID"
            else
                my_pgid="$(sh -c 'ps -o pgid= -p $$' 2>/dev/null | tr -d '[:space:]')"
            fi
            suite_rc=0
            (
                trap - HUP INT TERM PIPE
                if [[ -n "$case_file" ]]; then
                    export OCTO_CASE_TIMING_FILE="$case_file" OCTO_LAST_CASE_FILE="$last_file"
                fi
                if [[ "$test_file" == *.test.mjs ]]; then
                    if [[ "$skip_probes" == false ]]; then
                        "${suite_command[@]}"
                    else
                        OCTOPUS_SKIP_PROVIDER_PROBES=true "${suite_command[@]}"
                    fi
                elif [[ "$test_file" == "$SCRIPT_DIR/live/"* ]]; then
                    bash "$test_file"
                else
                    OCTOPUS_SKIP_PROVIDER_PROBES=true bash "$test_file"
                fi
            ) <&0 || suite_rc=$?
            if [[ -n "$int_file" && -e "$int_file" ]]; then
                : > "${int_file}.held" 2>/dev/null || true
                while :; do sleep 1; done
            fi
            kill_pgid_siblings "$my_pgid" "$int_file"
            if [[ -n "$int_file" ]]; then
                set -C
                if { printf "" > "${int_file}.lock"; } 2>/dev/null; then
                    set +C
                else
                    set +C
                    : > "${int_file}.held" 2>/dev/null || true
                    while :; do sleep 1; done
                fi
            fi
            exit "$suite_rc"
        ) <&0 &
        child_pid=$!
        set +m 2>/dev/null || true
    else
        (
            trap - HUP INT TERM PIPE
            if [[ -n "$case_file" ]]; then
                export OCTO_CASE_TIMING_FILE="$case_file" OCTO_LAST_CASE_FILE="$last_file"
            fi
            if [[ "$test_file" == *.test.mjs ]]; then
                if [[ "$skip_probes" == false ]]; then
                    "${suite_command[@]}"
                else
                    OCTOPUS_SKIP_PROVIDER_PROBES=true "${suite_command[@]}"
                fi
            elif [[ "$test_file" == "$SCRIPT_DIR/live/"* ]]; then
                bash "$test_file"
            else
                OCTOPUS_SKIP_PROVIDER_PROBES=true bash "$test_file"
            fi
        ) <&0 &
        child_pid=$!
    fi
    ACTIVE_USE_PGID="$use_pgid"
    if [[ "$monitor_on" == true && "$use_pgid" == true ]]; then
        ACTIVE_VERIFIED_PGID=1
    else
        ACTIVE_VERIFIED_PGID=0
    fi
    ACTIVE_CHILD_PID="$child_pid"
    IN_SUITE_WAIT=1
    [[ -z "$REPORT_SIGNAL" ]] || cleanup_interrupted_suite
    wait "$child_pid" || test_rc=$?
    IN_SUITE_WAIT=0
    ACTIVE_CHILD_PID=""
    ACTIVE_VERIFIED_PGID=0
    [[ -z "$int_file" ]] || rm -rf "$int_file" "${int_file}.held" "${int_file}.lock" "${int_file}.pgid" "${int_file}.spid" 2>/dev/null || true
    [[ -z "$node_tmp_dir" ]] || rm -rf "$node_tmp_dir"
    suite_end="$(date +%s)"
    suite_duration=$((suite_end - suite_start))
    SUITE_TIMINGS+=("${suite_duration}"$'\t'"${test_name}")
    if [[ -n "$REPORT_JSONL" ]]; then
        local suite_interrupted=false
        [[ "$test_rc" -eq 130 ]] && suite_interrupted=true
        write_suite_record "$test_name" "$test_rc" "$report_start" "$case_file" "$last_file" "$suite_interrupted" || true
        rm -f "$last_file"
    fi
    [[ -z "$REPORT_SIGNAL" ]] || exit "$REPORT_SIGNAL"

    if [[ "$test_rc" -eq 0 ]]; then
        PASSED_SUITES=$((PASSED_SUITES + 1))
        echo ""
        echo -e "${GREEN}  PASS: ${test_name}${NC}"
    elif [[ "$test_rc" -eq 130 ]]; then
        echo ""
        echo -e "${YELLOW}  INTERRUPTED: ${test_name}${NC}"
        exit 130
    else
        FAILED_SUITES=$((FAILED_SUITES + 1))
        echo ""
        echo -e "${RED}  FAIL: ${test_name}${NC}"
        if $FAIL_FAST; then
            echo ""
            echo -e "${YELLOW}--fail-fast: stopping after first failure${NC}"
            print_summary
            if [[ "$REPORT_WRITE_FAILED" == true ]]; then
                echo -e "${RED}Error: --report-jsonl output is incomplete: $REPORT_JSONL${NC}" >&2
            fi
            exit 1
        fi
    fi
}

# Restore a report file to its pre-append byte boundary after a failed short write.
report_truncate_file() {
    local path="$1" size="$2"
    [[ "$size" =~ ^[0-9]+$ ]] || return 0
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -S -c 'import os, sys; os.truncate(sys.argv[1], int(sys.argv[2]))' "$path" "$size" 2>/dev/null || true
    elif command -v perl >/dev/null 2>&1; then
        perl -e 'truncate($ARGV[0], $ARGV[1])' "$path" "$size" 2>/dev/null || true
    elif command -v truncate >/dev/null 2>&1; then
        truncate -s "$size" "$path" 2>/dev/null || true
    fi
}

# Serialize tail validation, size read, append, and short-write rollback on the
# report inode. Streams record bytes on stdin (no argv length limit), checks
# the trailing newline under the lock, and uses OS-released flock(2) via python3,
# perl, or flock(1) with truncate (failing closed with exit 3 if none is usable).
# mode: "validate" (checks writability + complete tail) or "append" (reads stdin).
# Returns 0 on success, 2 on incomplete trailing record, 3 on missing lock/rollback
# helper, and 1 on lock/I/O error.
report_locked_op() {
    local mode="$1" path="$2" short_wait="${3:-false}" start_ms_arg="${4:-}"
    local lock_timeout="2.0"
    if [[ "$short_wait" == true || -n "${REPORT_SIGNAL:-}" ]]; then
        lock_timeout="0.05"
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -S -c '
import fcntl, os, signal, sys, time

mode, path, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
start_ms_arg = sys.argv[4] if len(sys.argv) > 4 else ""
record = sys.stdin.buffer.read() if mode == "append" else b""
if mode == "append" and start_ms_arg.isdigit():
    dur = max(0, int(time.monotonic() * 1000) - int(start_ms_arg))
    record = record.replace(
        b"\"duration_ms\":__OCTO_DURATION_MS__",
        f"\"duration_ms\":{dur}".encode("ascii"),
        1,
    )
if hasattr(signal, "SIGXFSZ"):
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
try:
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_APPEND, 0o666)
except OSError:
    sys.exit(1)
locked = False
try:
    deadline = time.monotonic() + timeout
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            locked = True
            break
        except BlockingIOError:
            if time.monotonic() >= deadline:
                sys.exit(1)
            time.sleep(0.01)
    prev_size = os.fstat(fd).st_size
    if prev_size > 0 and os.pread(fd, 1, prev_size - 1) != b"\n":
        sys.exit(2)
    if mode == "validate":
        sys.exit(0)
    try:
        # Advance fg_offset to EOF before writing: on Darwin/XNU, vn_write checks
        # RLIMIT_FSIZE against fp->fg_offset before IO_APPEND jumps to EOF.
        os.lseek(fd, 0, os.SEEK_END)
        view = memoryview(record)
        written = 0
        while written < len(record):
            n = os.write(fd, view[written:])
            if n <= 0:
                raise OSError("short write")
            written += n
    except OSError:
        try:
            os.ftruncate(fd, prev_size)
        except OSError:
            pass
        sys.exit(1)
finally:
    if locked:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
    os.close(fd)
' "$mode" "$path" "$lock_timeout" "$start_ms_arg" 2>/dev/null
        return $?
    fi
    if command -v perl >/dev/null 2>&1; then
        perl -MFcntl=:flock,:seek -MTime::HiRes=sleep -MErrno -e '
my ($mode, $path, $timeout) = @ARGV;
my $record = "";
if ($mode eq "append") {
    local $/;
    binmode(STDIN);
    $record = <STDIN>;
    $record = "" unless defined $record;
}
$SIG{XFSZ} = "IGNORE";
sysopen(my $fh, $path, Fcntl::O_RDWR() | Fcntl::O_CREAT() | Fcntl::O_APPEND(), 0666) or exit 1;
my $mono = eval {
    my $clk = Time::HiRes::CLOCK_MONOTONIC();
    defined Time::HiRes::clock_gettime($clk) ? sub { Time::HiRes::clock_gettime($clk) } : undef;
};
my $start = $mono ? $mono->() : undef;
my $max_tries = int($timeout / 0.01) + 1;
$max_tries = 1 if $max_tries < 1;
my $tries = 0;
while (1) {
    last if flock($fh, LOCK_EX | LOCK_NB);
    exit 1 unless $!{EAGAIN} || $!{EWOULDBLOCK} || $!{EINTR};
    $tries++;
    if (defined $start) {
        exit 1 if ($mono->() - $start) >= $timeout || $tries >= $max_tries * 4;
    } else {
        exit 1 if $tries >= $max_tries;
    }
    sleep(0.01);
}
my $prev_size = (stat($fh))[7];
if (!defined $prev_size) { flock($fh, LOCK_UN); close($fh); exit 1; }
if ($prev_size > 0) {
    my $tail = "";
    sysseek($fh, $prev_size - 1, SEEK_SET) or do { flock($fh, LOCK_UN); close($fh); exit 1; };
    my $r = sysread($fh, $tail, 1);
    if (!defined $r || $r != 1 || $tail ne "\n") {
        flock($fh, LOCK_UN); close($fh); exit 2;
    }
}
if ($mode eq "validate") { flock($fh, LOCK_UN); close($fh); exit 0; }
sysseek($fh, 0, SEEK_END);
my ($off, $len, $ok) = (0, length($record), 1);
while ($off < $len) {
    my $n = syswrite($fh, $record, $len - $off, $off);
    if (!defined $n || $n <= 0) { $ok = 0; last; }
    $off += $n;
}
if (!$ok) {
    truncate($fh, $prev_size);
    flock($fh, LOCK_UN); close($fh); exit 1;
}
flock($fh, LOCK_UN); close($fh); exit 0;
' "$mode" "$path" "$lock_timeout" 2>/dev/null
        return $?
    fi
    if command -v flock >/dev/null 2>&1 && command -v truncate >/dev/null 2>&1; then
        local flock_rc=0
        (
            trap '' XFSZ 2>/dev/null || true
            exec 9>>"$path"
            flock -w "$lock_timeout" 9 || exit 1
            local prev_size="" wc_rc=0
            prev_size="$(wc -c < "$path" 2>/dev/null)" || wc_rc=$?
            prev_size="${prev_size//[[:space:]]/}"
            [[ "$wc_rc" -eq 0 && "$prev_size" =~ ^[0-9]+$ ]] || exit 1
            if [[ "$prev_size" -gt 0 ]]; then
                [[ "$(tail -c 1 "$path" 2>/dev/null | od -An -tx1 2>/dev/null | tr -d '[:space:]')" == "0a" ]] || exit 2
            fi
            if [[ "$mode" == "validate" ]]; then
                truncate -s "$prev_size" "$path" 2>/dev/null || exit 3
                exit 0
            fi
            if ! cat >&9 2>/dev/null; then
                report_truncate_file "$path" "$prev_size"
                exit 1
            fi
        ) 2>/dev/null || flock_rc=$?
        return "$flock_rc"
    fi
    # Fail closed if no OS-released flock(2) helper with rollback is available.
    return 3
}

# Ensure cases_jsonl contains only complete, newline-terminated JSON objects
# before advertising its path. Truncates any incomplete trailing fragment in
# place and removes the file if no complete records remain.
finalize_case_file() {
    local case_file="$1" short_budget="${2:-false}"
    [[ -n "$case_file" && -s "$case_file" ]] || {
        [[ -z "$case_file" ]] || rm -f "$case_file" 2>/dev/null || true
        return 1
    }
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -S - "$case_file" "$short_budget" <<'PY'
import json, os, sys, time

path = sys.argv[1]
short_budget = sys.argv[2] == "true"
deadline = (time.monotonic() + 0.05) if short_budget else None
valid_end = 0
valid_records = 0
try:
    if short_budget and os.path.getsize(path) > 2 * 1024 * 1024:
        try:
            os.unlink(path)
        except OSError:
            pass
        sys.exit(1)
    with open(path, "r+b") as fh:
        data = fh.read()
        pos = 0
        n = len(data)
        lines_seen = 0
        while pos < n:
            if deadline is not None and (lines_seen & 63) == 0 and time.monotonic() >= deadline:
                sys.exit(2)
            lines_seen += 1
            nl = data.find(b"\n", pos)
            if nl == -1:
                break
            raw_line = data[pos:nl]
            try:
                if raw_line.strip():
                    obj = json.loads(raw_line.decode("utf-8"))
                    if not isinstance(obj, dict):
                        break
                    valid_records += 1
            except (UnicodeDecodeError, ValueError):
                break
            pos = nl + 1
            if valid_records > 0:
                valid_end = pos
        if valid_records == 0:
            fh.truncate(0)
        elif valid_end < n:
            fh.truncate(valid_end)
except OSError:
    try:
        os.unlink(path)
    except OSError:
        pass
    sys.exit(1)

if valid_records == 0:
    try:
        os.unlink(path)
    except OSError:
        pass
    sys.exit(1)
sys.exit(0)
PY
        local py_rc=$?
        if [[ "$py_rc" -ne 0 ]]; then
            rm -f "$case_file" 2>/dev/null || true
        fi
        return "$py_rc"
    fi
    if [[ "$(tail -c 1 "$case_file" 2>/dev/null | od -An -tx1 2>/dev/null | tr -d '[:space:]')" == "0a" ]]; then
        return 0
    fi
    if [[ "$short_budget" == true ]]; then
        rm -f "$case_file" 2>/dev/null || true
        return 1
    fi
    if command -v perl >/dev/null 2>&1; then
        perl -e '
            my ($path) = @ARGV;
            open my $fh, "+<", $path or exit 1;
            binmode $fh;
            local $/;
            my $data = <$fh>;
            $data = "" unless defined $data;
            my $idx = rindex($data, "\n");
            if ($idx < 0) {
                close $fh;
                unlink $path;
                exit 1;
            }
            truncate($fh, $idx + 1) or do { close $fh; unlink $path; exit 1; };
            close $fh;
            exit 0;
        ' "$case_file" 2>/dev/null && return 0
    fi
    rm -f "$case_file" 2>/dev/null || true
    return 1
}

# Append one suite result. Records hold only ids, statuses, timings and paths.
# Returns non-zero and marks REPORT_WRITE_FAILED on append failure without
# killing the runner via SIGXFSZ, aborting suite accounting, or leaving a
# partial trailing JSON fragment in REPORT_JSONL.
write_suite_record() {
    local test_name="$1" rc="$2" start_ms="$3" case_file="$4" last_file="$5" interrupted="${6:-false}"
    local status duration last="null" cases="null" line="" record="" lock_short="$interrupted"
    if [[ "$interrupted" == true ]]; then
        status=interrupted
    elif [[ "$rc" -eq 0 ]]; then
        status=pass
    elif [[ "$rc" -eq 124 ]]; then
        status=timeout
    else
        status=fail
    fi
    local duration_field="" start_ms_arg=""
    if command -v python3 >/dev/null 2>&1; then
        duration_field="__OCTO_DURATION_MS__"
        start_ms_arg="$start_ms"
    else
        duration=$(( $(report_now_ms) - start_ms ))
        [[ "$duration" -ge 0 ]] || duration=0
        duration_field="$duration"
    fi
    # The marker already holds one JSON string literal.
    if [[ "$status" != pass && -s "$last_file" ]]; then
        IFS= read -r line < "$last_file" || true
        if [[ "$line" == \"*\" ]]; then
            last="$(report_sanitize_utf8_json "$line")"
        fi
    fi
    [[ -z "${REPORT_SIGNAL:-}" ]] || lock_short=true
    if finalize_case_file "$case_file" "$lock_short"; then
        cases="$(report_json_str "$case_file")"
    else
        [[ -z "$case_file" ]] || rm -f "$case_file"
    fi
    printf -v record '{"suite_id":%s,"category":%s,"status":"%s","exit_code":%d,"duration_ms":%s,"log_path":null,"last_started_case":%s,"cases_jsonl":%s}\n' \
        "$(report_json_str "$test_name")" "$(report_json_str "$(suite_category "$test_name")")" \
        "$status" "$rc" "$duration_field" "$last" "$cases"
    if ! printf '%s' "$record" | report_locked_op append "$REPORT_JSONL" "$lock_short" "$start_ms_arg"; then
        REPORT_WRITE_FAILED=true
        echo -e "${RED}Warning: failed to append suite record to --report-jsonl: $REPORT_JSONL${NC}" >&2
        return 1
    fi
}

# Discover test files in a directory (sorted by name for deterministic order)
discover_tests() {
    local dir="$1"
    if [[ -d "$dir" ]]; then
        local files=()
        while IFS= read -r -d '' f; do
            files+=("$f")
        done < <(
            if [[ "$dir" == "$SCRIPT_DIR/unit" ]]; then
                find "$dir" -maxdepth 1 \( -name 'test-*.sh' -o -name '*.test.mjs' -type f \) -print0
            else
                find "$dir" -maxdepth 1 -name 'test-*.sh' -print0
            fi | LC_ALL=C sort -z
        )
        # Also pick up validate-*.sh at root level
        if [[ "$dir" == "$SCRIPT_DIR" ]]; then
            while IFS= read -r -d '' f; do
                files+=("$f")
            done < <(find "$dir" -maxdepth 1 -name 'validate-*.sh' -print0 | LC_ALL=C sort -z)
        fi
        # Guarded: bash 3.2 treats an empty array as unbound under set -u.
        [[ ${#files[@]} -eq 0 ]] || printf '%s\n' "${files[@]}"
    fi
}

# Report suite failures and durations after the selected test run.
print_summary() {
    echo ""
    echo ""
    echo -e "${CYAN}╔══════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║                    Final Summary                         ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "Total test suites: ${BLUE}$TOTAL_SUITES${NC}"
    echo -e "Passed:            ${GREEN}$PASSED_SUITES${NC}"
    echo -e "Failed:            ${RED}$FAILED_SUITES${NC}"
    if [[ $SKIPPED_SUITES -gt 0 ]]; then
        echo -e "Skipped:           ${YELLOW}$SKIPPED_SUITES${NC}"
    fi
    echo ""

    echo "Slowest suites:"
    printf '%s\n' "${SUITE_TIMINGS[@]}" |
        LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 |
        awk 'NR <= 10' |
        while IFS=$'\t' read -r duration suite; do
            printf '  %ss %s\n' "$duration" "$suite"
        done
    echo ""

    if [[ $FAILED_SUITES -eq 0 ]]; then
        echo -e "${GREEN}  ALL TESTS PASSED  ${NC}"
    else
        echo -e "${RED}  SOME TESTS FAILED  ${NC}"
    fi
    echo ""
}

# Parse flags
declare -a CATEGORIES=()
declare -a EXPLICIT_SUITE_ARGS=()
declare -a EXCLUDED_SUITE_ARGS=()
SYMLINK_SENSITIVE=false
while [[ $# -gt 0 ]]; do
    arg="$1"
    shift
    case "$arg" in
        --smoke)       CATEGORIES+=("smoke") ;;
        --unit)        CATEGORIES+=("unit") ;;
        --integration) CATEGORIES+=("integration") ;;
        --root)        CATEGORIES+=("root") ;;
        --live)        CATEGORIES+=("live") ;;
        # Removed compat aliases: --e2e ran "integration" and --performance ran
        # "live", so each category was reachable under two names. --e2e made
        # `make test-all` run the integration suites twice, and --performance
        # dispatched real provider sessions without the warning `test-live`
        # prints. --regression ran "root", which is now reachable as --root.
        --all)         CATEGORIES=("smoke" "unit" "integration" "root") ;;
        --everything)  CATEGORIES=("smoke" "unit" "integration" "root" "live") ;;
        -h|--help)      print_usage; exit 0 ;;
        --fail-fast)   FAIL_FAST=true ;;
        --list)        LIST_ONLY=true ;;
        --shard=*)
            shard_pair="${arg#--shard=}"
            if ! [[ "$shard_pair" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]]; then
                echo -e "${RED}--shard requires positive integers in K/N form.${NC}" >&2
                exit 2
            fi
            shard_number="${shard_pair%/*}"
            SHARD_INDEX=$((10#$shard_number - 1))
            SHARD_COUNT="${shard_pair#*/}"
            ;;
        --shard-index=*) SHARD_INDEX="${arg#--shard-index=}" ;;
        --shard-count=*) SHARD_COUNT="${arg#--shard-count=}" ;;
        --shard-weights=*) SHARD_WEIGHTS_FILE="${arg#--shard-weights=}" ;;
        --symlink-sensitive) SYMLINK_SENSITIVE=true ;;
        --inventory-json) INVENTORY_JSON=true ;;
        --jobs=*) JOBS="${arg#--jobs=}" ;;
        --jobs)
            JOBS="${1-}"
            [[ $# -eq 0 ]] || shift
            ;;
        --suite-timeout=*)
            SUITE_TIMEOUT="${arg#--suite-timeout=}"
            [[ -n "$SUITE_TIMEOUT" ]] || SUITE_TIMEOUT="missing"
            ;;
        --suite-timeout)
            SUITE_TIMEOUT="${1-}"
            [[ $# -eq 0 ]] || shift
            [[ -n "$SUITE_TIMEOUT" ]] || SUITE_TIMEOUT="missing"
            ;;
        --report-jsonl=*)
            REPORT_JSONL="${arg#--report-jsonl=}"
            if [[ -z "$REPORT_JSONL" ]]; then
                echo -e "${RED}--report-jsonl requires a file path${NC}" >&2
                exit 2
            fi
            ;;
        --report-jsonl)
            if [[ $# -eq 0 || -z "$1" || "$1" == -* ]]; then
                echo -e "${RED}--report-jsonl requires a file path${NC}" >&2
                exit 2
            fi
            REPORT_JSONL="$1"
            shift
            ;;
        --suite=*)
            suite_arg="${arg#--suite=}"
            if [[ -z "$suite_arg" ]]; then
                echo -e "${RED}--suite requires a path relative to tests/${NC}" >&2
                exit 2
            fi
            EXPLICIT_SUITE_ARGS+=("$suite_arg")
            ;;
        --exclude=*)
            exclude_arg="${arg#--exclude=}"
            if [[ -z "$exclude_arg" ]]; then
                echo -e "${RED}--exclude requires a path relative to tests/${NC}" >&2
                exit 2
            fi
            EXCLUDED_SUITE_ARGS+=("$exclude_arg")
            ;;
        *)
            echo -e "${RED}Unknown flag '$arg'${NC}" >&2
            print_usage >&2
            exit 2
            ;;
    esac
done

if ! [[ "$SHARD_COUNT" =~ ^[1-9][0-9]*$ ]] ||
   ! [[ "$SHARD_INDEX" =~ ^[0-9]+$ ]]; then
    echo -e "${RED}Shard count must be positive and shard index must be non-negative.${NC}" >&2
    exit 2
fi
SHARD_COUNT=$((10#$SHARD_COUNT))
# Bounded digits keep 10# arithmetic from overflowing.
if ! [[ "$JOBS" =~ ^[0-9]{1,4}$ ]] || [[ $((10#$JOBS)) -lt 1 ]]; then
    echo -e "${RED}--jobs must be a positive integer: '$JOBS'${NC}" >&2
    exit 2
fi
JOBS=$((10#$JOBS))
if [[ -n "$SUITE_TIMEOUT" ]] && {
    ! [[ "$SUITE_TIMEOUT" =~ ^([0-9]{1,6}(\.[0-9]{0,6})?|\.[0-9]{1,6})$ ]] ||
    ! [[ "$SUITE_TIMEOUT" =~ [1-9] ]]
}; then
    echo -e "${RED}--suite-timeout must be positive, finite seconds: '$SUITE_TIMEOUT'${NC}" >&2
    exit 2
fi
SHARD_INDEX=$((10#$SHARD_INDEX))
if [[ "$SHARD_INDEX" -ge "$SHARD_COUNT" ]]; then
    echo -e "${RED}Shard index $SHARD_INDEX is outside shard count $SHARD_COUNT.${NC}" >&2
    exit 2
fi

# A standalone selector scans unit tests. When combined with --suite, it filters
# only those explicit suites instead of silently adding the entire unit tree.
if [[ "$SYMLINK_SENSITIVE" == true && ${#CATEGORIES[@]} -eq 0 && ${#EXPLICIT_SUITE_ARGS[@]} -eq 0 ]]; then
    CATEGORIES=("unit")
fi

# Default to --all only when no category, selector, or explicit suite was requested.
if [[ "$SYMLINK_SENSITIVE" == false && ${#CATEGORIES[@]} -eq 0 && ${#EXPLICIT_SUITE_ARGS[@]} -eq 0 ]]; then
    CATEGORIES=("smoke" "unit" "integration" "root")
fi

# Deduplicate categories while preserving order
declare -a UNIQUE_CATS=()
for cat in ${CATEGORIES[@]+"${CATEGORIES[@]}"}; do
    local_dup=false
    for seen in "${UNIQUE_CATS[@]+"${UNIQUE_CATS[@]}"}"; do
        if [[ "$seen" == "$cat" ]]; then
            local_dup=true
            break
        fi
    done
    if ! $local_dup; then
        UNIQUE_CATS+=("$cat")
    fi
done
CATEGORIES=()
for seen in ${UNIQUE_CATS[@]+"${UNIQUE_CATS[@]}"}; do
    CATEGORIES+=("$seen")
done

# Build test list from categories via auto-discovery
declare -a TEST_SUITES=()
for cat in ${CATEGORIES[@]+"${CATEGORIES[@]}"}; do
    case "$cat" in
        smoke)
            while IFS= read -r f; do
                [[ -n "$f" ]] && TEST_SUITES+=("$f")
            done < <(discover_tests "$SCRIPT_DIR/smoke")
            ;;
        unit)
            while IFS= read -r f; do
                [[ -n "$f" ]] && TEST_SUITES+=("$f")
            done < <(discover_tests "$SCRIPT_DIR/unit")
            ;;
        integration)
            while IFS= read -r f; do
                [[ -n "$f" ]] && TEST_SUITES+=("$f")
            done < <(discover_tests "$SCRIPT_DIR/integration")
            ;;
        root)
            while IFS= read -r f; do
                [[ -n "$f" ]] && TEST_SUITES+=("$f")
            done < <(discover_tests "$SCRIPT_DIR")
            ;;
        live)
            while IFS= read -r f; do
                [[ -n "$f" ]] && TEST_SUITES+=("$f")
            done < <(discover_tests "$SCRIPT_DIR/live")
            ;;
    esac
done

# Add explicitly requested suites after category discovery. Paths are confined
# to tests/ and must name existing files; invalid input fails instead of
# silently expanding to the default matrix.
for suite_arg in ${EXPLICIT_SUITE_ARGS[@]+"${EXPLICIT_SUITE_ARGS[@]}"}; do
    case "$suite_arg" in
        /*|../*|*/../*|*/..)
            echo -e "${RED}Invalid --suite path outside tests/: $suite_arg${NC}" >&2
            exit 2
            ;;
        tests/*) suite_path="$SCRIPT_DIR/${suite_arg#tests/}" ;;
        *)       suite_path="$SCRIPT_DIR/$suite_arg" ;;
    esac
    case "${suite_path##*/}" in
        test-*.sh|validate-*.sh) ;;
        *.test.mjs)
            if [[ "$suite_path" != "$SCRIPT_DIR/unit/"* || "${suite_path#"$SCRIPT_DIR/unit/"}" == */* ]]; then
                echo -e "${RED}Node suite must be directly under tests/unit/: $suite_arg${NC}" >&2
                exit 2
            fi
            ;;
        *)
            echo -e "${RED}Explicit suite must be test-*.sh, validate-*.sh or unit/*.test.mjs: $suite_arg${NC}" >&2
            exit 2
            ;;
    esac
    if [[ ! -f "$suite_path" ]]; then
        echo -e "${RED}Explicit suite not found: $suite_arg${NC}" >&2
        exit 2
    fi
    TEST_SUITES+=("$suite_path")
done

# Deduplicate explicit/category overlap while preserving deterministic order.
declare -a UNIQUE_SUITES=()
for suite in ${TEST_SUITES[@]+"${TEST_SUITES[@]}"}; do
    suite_seen=false
    for seen in ${UNIQUE_SUITES[@]+"${UNIQUE_SUITES[@]}"}; do
        if [[ "$seen" == "$suite" ]]; then
            suite_seen=true
            break
        fi
    done
    if ! $suite_seen; then
        UNIQUE_SUITES+=("$suite")
    fi
done
TEST_SUITES=()
for suite in ${UNIQUE_SUITES[@]+"${UNIQUE_SUITES[@]}"}; do
    TEST_SUITES+=("$suite")
done

# Validate and apply exclusions after category/explicit deduplication, before
# symlink filtering or sharding. Excluded suites consume no shard capacity.
declare -a EXCLUDED_SUITES=()
for exclude_arg in ${EXCLUDED_SUITE_ARGS[@]+"${EXCLUDED_SUITE_ARGS[@]}"}; do
    case "$exclude_arg" in
        /*|../*|*/../*|*/..)
            echo -e "${RED}Invalid --exclude path outside tests/: $exclude_arg${NC}" >&2
            exit 2
            ;;
        tests/*) exclude_path="$SCRIPT_DIR/${exclude_arg#tests/}" ;;
        *)       exclude_path="$SCRIPT_DIR/$exclude_arg" ;;
    esac
    case "${exclude_path##*/}" in
        test-*.sh|validate-*.sh) ;;
        *.test.mjs)
            if [[ "$exclude_path" != "$SCRIPT_DIR/unit/"* || "${exclude_path#"$SCRIPT_DIR/unit/"}" == */* ]]; then
                echo -e "${RED}Node suite must be directly under tests/unit/: $exclude_arg${NC}" >&2
                exit 2
            fi
            ;;
        *)
            echo -e "${RED}Excluded suite must be test-*.sh, validate-*.sh or unit/*.test.mjs: $exclude_arg${NC}" >&2
            exit 2
            ;;
    esac
    if [[ ! -f "$exclude_path" ]]; then
        echo -e "${RED}Excluded suite not found: $exclude_arg${NC}" >&2
        exit 2
    fi
    EXCLUDED_SUITES+=("$exclude_path")
done

if [[ ${#EXCLUDED_SUITES[@]} -gt 0 ]]; then
    declare -a FILTERED_SUITES=()
    for suite in ${TEST_SUITES[@]+"${TEST_SUITES[@]}"}; do
        excluded=false
        for excluded_suite in "${EXCLUDED_SUITES[@]}"; do
            if [[ "$suite" == "$excluded_suite" ]]; then
                excluded=true
                break
            fi
        done
        if ! $excluded; then
            FILTERED_SUITES+=("$suite")
        fi
    done
    TEST_SUITES=("${FILTERED_SUITES[@]+"${FILTERED_SUITES[@]}"}")
fi

if [[ "$SYMLINK_SENSITIVE" == true ]]; then
    declare -a SYMLINK_SUITES=()
    SYMLINK_SUITE_FILE="${OCTOPUS_SYMLINK_SUITE_FILE:-$SCRIPT_DIR/symlink-sensitive.txt}"
    if [[ ! -r "$SYMLINK_SUITE_FILE" ]]; then
        echo -e "${RED}Symlink-sensitive suite list is missing: $SYMLINK_SUITE_FILE${NC}" >&2
        exit 1
    fi
    while IFS= read -r suite_relative || [[ -n "$suite_relative" ]]; do
        case "$suite_relative" in
            ''|'#'*) continue ;;
        esac
        if [[ "$suite_relative" != unit/test-*.sh || ! -f "$SCRIPT_DIR/$suite_relative" ]]; then
            echo -e "${RED}Stale symlink-sensitive suite entry: $suite_relative${NC}" >&2
            exit 1
        fi
    done < "$SYMLINK_SUITE_FILE"
    for suite in ${TEST_SUITES[@]+"${TEST_SUITES[@]}"}; do
        suite_relative="${suite#"$SCRIPT_DIR"/}"
        if grep -Fxq "$suite_relative" "$SYMLINK_SUITE_FILE"; then
            SYMLINK_SUITES+=("$suite")
        fi
    done
    TEST_SUITES=("${SYMLINK_SUITES[@]+"${SYMLINK_SUITES[@]}"}")
    if [[ -z "${TEST_SUITES[*]-}" ]]; then
        echo -e "${RED}Symlink-sensitive selection produced no test suites.${NC}" >&2
        exit 1
    fi
fi

if [[ "$SHARD_COUNT" -gt 1 ]]; then
    declare -a SHARDED_SUITES=()
    if [[ -r "$SHARD_WEIGHTS_FILE" ]]; then
        while IFS=$'\t' read -r assigned_shard suite_relative; do
            if [[ "$assigned_shard" == "$SHARD_INDEX" && -n "$suite_relative" ]]; then
                SHARDED_SUITES+=("$SCRIPT_DIR/$suite_relative")
            fi
        done < <(
            printf '%s\n' ${TEST_SUITES[@]+"${TEST_SUITES[@]}"} |
                awk -v prefix="$SCRIPT_DIR/" '
                    index($0, prefix) == 1 { print substr($0, length(prefix) + 1); next }
                    { print }
                ' |
                awk -v weights_file="$SHARD_WEIGHTS_FILE" '
                    BEGIN {
                        while ((getline line < weights_file) > 0) {
                            if (line ~ /^[[:space:]]*#/ || line ~ /^[[:space:]]*$/) continue
                            split(line, fields, "\t")
                            if (fields[1] != "" && fields[2] ~ /^[0-9]+$/) weight[fields[1]] = fields[2]
                        }
                        close(weights_file)
                    }
                    { print (($0 in weight) ? weight[$0] : 1) "\t" $0 }
                ' |
                LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 |
                awk -F '\t' -v shard_count="$SHARD_COUNT" '
                    {
                        target = 0
                        for (i = 1; i < shard_count; i++) {
                            if (load[i] < load[target]) target = i
                        }
                        print target "\t" $2
                        load[target] += $1
                    }
                '
        )
    else
        # A source archive may omit the optional timing profile. Preserve a
        # stable complete partition using the previous alphabetical strategy.
        suite_index=0
        while IFS= read -r suite; do
            if [[ $((suite_index % SHARD_COUNT)) -eq "$SHARD_INDEX" ]]; then
                SHARDED_SUITES+=("$suite")
            fi
            suite_index=$((suite_index + 1))
        done < <(printf '%s\n' ${TEST_SUITES[@]+"${TEST_SUITES[@]}"} | LC_ALL=C sort)
    fi
    TEST_SUITES=("${SHARDED_SUITES[@]+"${SHARDED_SUITES[@]}"}")
    if [[ -z "${TEST_SUITES[*]-}" ]]; then
        echo -e "${RED}Shard $SHARD_INDEX of $SHARD_COUNT produced no test suites.${NC}" >&2
        exit 1
    fi
fi

if $INVENTORY_JSON; then
    for suite in ${TEST_SUITES[@]+"${TEST_SUITES[@]}"}; do
        suite_id="${suite#"$SCRIPT_DIR"/}"
        if ! report_is_valid_utf8 "$suite_id"; then
            echo -e "${RED}Cannot represent non-UTF-8 suite path in --inventory-json: $suite_id${NC}" >&2
            exit 2
        fi
    done
    printf '['
    inventory_sep=""
    for suite in ${TEST_SUITES[@]+"${TEST_SUITES[@]}"}; do
        suite_id="${suite#"$SCRIPT_DIR"/}"
        printf '%s\n  {"suite_id":%s,"category":%s,"path":%s}' "$inventory_sep" \
            "$(report_json_str "$suite_id")" "$(report_json_str "$(suite_category "$suite_id")")" \
            "$(report_json_str "tests/$suite_id")"
        inventory_sep=","
    done
    printf '\n]\n'
    exit 0
fi

if [[ -z "${TEST_SUITES[*]-}" ]]; then
    echo -e "${YELLOW}No test files discovered for categories: ${CATEGORIES[*]-}${NC}"
    exit 0
fi

echo ""
echo -e "${CYAN}╔══════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║          Claude Octopus Test Suite                       ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════╝${NC}"
echo ""
if [[ -n "${CATEGORIES[*]-}" ]]; then
    echo -e "${BLUE}Categories:${NC} ${CATEGORIES[*]}"
else
    echo -e "${BLUE}Categories:${NC} explicit suites"
fi
echo -e "${BLUE}Discovered:${NC} ${#TEST_SUITES[@]} test suites"
if [[ "$SHARD_COUNT" -gt 1 ]]; then
    echo -e "${BLUE}Shard:${NC} $((SHARD_INDEX + 1))/${SHARD_COUNT}"
fi
if $FAIL_FAST; then
    echo -e "${BLUE}Fail-fast:${NC} enabled"
fi
if [[ "$JOBS" -gt 1 || -n "$SUITE_TIMEOUT" ]]; then
    echo -e "${BLUE}Jobs:${NC} $JOBS${SUITE_TIMEOUT:+ (suite timeout ${SUITE_TIMEOUT}s)}"
fi
echo ""
echo -e "${BLUE}Suites:${NC}"
for suite in "${TEST_SUITES[@]}"; do
    echo "  - ${suite#"$SCRIPT_DIR"/}"
done

if $LIST_ONLY; then
    echo ""
    echo -e "${BLUE}(--list mode: not executing)${NC}"
    exit 0
fi

if [[ -n "$REPORT_JSONL" ]]; then
    # Suites may cd, so per-suite marker paths must be absolute.
    # Physical cwd: a logical $PWD through a user symlink would be refused below.
    [[ "$REPORT_JSONL" == /* ]] || REPORT_JSONL="$(pwd -P)/$REPORT_JSONL"
    if ! report_is_valid_utf8 "$REPORT_JSONL"; then
        echo -e "${RED}Cannot represent non-UTF-8 --report-jsonl path in JSON: $REPORT_JSONL${NC}" >&2
        exit 2
    fi
    for suite in "${TEST_SUITES[@]}"; do
        suite_id="${suite#"$SCRIPT_DIR"/}"
        if ! report_is_valid_utf8 "$suite_id"; then
            echo -e "${RED}Cannot represent non-UTF-8 suite path in --report-jsonl: $suite_id${NC}" >&2
            exit 2
        fi
    done
    if [[ -L "$REPORT_JSONL" || -L "$REPORT_JSONL.cases" ]] ||
       { [[ "$JOBS" -gt 1 || -n "$SUITE_TIMEOUT" ]] && [[ -L "$REPORT_JSONL.logs" ]]; }; then
        echo -e "${RED}Cannot write --report-jsonl file (symlinks are refused): $REPORT_JSONL${NC}" >&2
        exit 2
    fi
    if report_ancestor="$(report_symlink_ancestor "$REPORT_JSONL")"; then
        echo -e "${RED}Cannot write --report-jsonl file (symlinks are refused; symlinked ancestor $report_ancestor): $REPORT_JSONL${NC}" >&2
        exit 2
    fi
    if [[ -e "$REPORT_JSONL" && ! -f "$REPORT_JSONL" ]]; then
        echo -e "${RED}Cannot write --report-jsonl file (not a regular file): $REPORT_JSONL${NC}" >&2
        exit 2
    fi
    preflight_rc=0
    report_locked_op validate "$REPORT_JSONL" false || preflight_rc=$?
    if [[ "$preflight_rc" -eq 2 ]]; then
        echo -e "${RED}Cannot append to --report-jsonl file (incomplete trailing record): $REPORT_JSONL${NC}" >&2
        exit 2
    elif [[ "$preflight_rc" -eq 3 ]]; then
        echo -e "${RED}Cannot lock --report-jsonl file (requires python3, perl, or flock with truncate): $REPORT_JSONL${NC}" >&2
        exit 2
    elif [[ "$preflight_rc" -ne 0 ]] || ! mkdir -p "$REPORT_JSONL.cases" 2>/dev/null; then
        echo -e "${RED}Cannot write --report-jsonl file: $REPORT_JSONL${NC}" >&2
        exit 2
    fi
fi
# Bounded concurrency and per-suite deadlines run under one Python scheduler
# that owns isolation, output buffering, teardown and signal re-raise. -I keeps
# caller cwd modules and PYTHON* variables out of the scheduler.
if [[ "$JOBS" -gt 1 || -n "$SUITE_TIMEOUT" ]]; then
    if ! command -v python3 >/dev/null 2>&1; then
        echo -e "${RED}--jobs > 1 and --suite-timeout require python3${NC}" >&2
        exit 2
    fi
    parallel_args=(--jobs "$JOBS" --script-dir "$SCRIPT_DIR" --bash "bash"
        --serial-file "$SCRIPT_DIR/serial-only-suites.txt")
    [[ -z "$SUITE_TIMEOUT" ]] || parallel_args+=(--suite-timeout "$SUITE_TIMEOUT")
    [[ -z "$REPORT_JSONL" ]] || parallel_args+=(--report-jsonl "$REPORT_JSONL")
    ! $FAIL_FAST || parallel_args+=(--fail-fast)
    exec python3 -I "$SCRIPT_DIR/helpers/parallel-suite-runner.py" "${parallel_args[@]}" \
        -- "${TEST_SUITES[@]}"
fi

# A signal stops the in-flight suite; with a report, its record names the
# stalled case before the runner exits 128+signal.
RUNNER_TMP_DIR="$(umask 077 && mktemp -d "${TMPDIR:-/tmp}/octo-runner.XXXXXX" 2>/dev/null || true)"
trap '[[ -z "${RUNNER_TMP_DIR:-}" ]] || rm -rf "$RUNNER_TMP_DIR" 2>/dev/null || true' EXIT
trap 'report_signal 129' HUP
trap 'report_signal 130' INT
trap 'report_signal 143' TERM

# Suites run as `bash FILE` (or `node --test FILE`), so discovery and execution never chmod the tree.
for suite in "${TEST_SUITES[@]}"; do
    [[ -z "$REPORT_SIGNAL" ]] || exit "$REPORT_SIGNAL"
    run_test_suite "$suite"
done

print_summary

if [[ "$REPORT_WRITE_FAILED" == true ]]; then
    echo -e "${RED}Error: --report-jsonl output is incomplete: $REPORT_JSONL${NC}" >&2
fi

if [[ $FAILED_SUITES -gt 0 ]]; then
    exit 1
fi
if [[ "$REPORT_WRITE_FAILED" == true ]]; then
    exit 2
fi
