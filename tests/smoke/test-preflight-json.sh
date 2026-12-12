#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1

_group_signal_tree() {
    local mode="$1" root="${2:-0}" tag="${3:-}"
    python3 -I - "$mode" "$root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, tag, self_s = sys.argv[1:5]
root = int(root_s) if root_s.isdigit() else 0
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C9_GROUP_TAG={tag}".encode() if tag else b""
_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and root != self_pid and not procs:
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

group_pid=
group_tag=
stop_group() {
    local target="${group_pid:-}" tag="${group_tag:-}" tries=0 stat="" ps_rc=0
    if [[ -z "$target" && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        kill -TERM "$target" 2>/dev/null || :
        _group_signal_tree term "$target" "$tag" || :
        while [[ "$tries" -lt 40 ]]; do
            ps_rc=0
            stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
            if [[ "$ps_rc" -ne 0 ]]; then
                if ! kill -0 "$target" 2>/dev/null; then
                    break
                fi
            elif [[ -z "$stat" || "$stat" == Z* ]]; then
                break
            fi
            sleep 0.02
            tries=$((tries + 1))
        done
    fi
    _group_signal_tree kill "${target:-0}" "$tag" || :
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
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
    local signal="$1"
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
    fi
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}
group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        exit 130
    fi
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Preflight json
group_tag="$$.preflight-json.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group preflight-json || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/preflight.sh --json mode.
# Validates: exit code 0, valid JSON, required keys, embedded versions object structure.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "preflight.sh --json"

PREFLIGHT="$PROJECT_ROOT/scripts/helpers/preflight.sh"

# Helper: assert that the captured JSON has a top-level key. Uses pure grep on
# the rendered JSON to avoid relying on jq or multi-line python -c invocations
# (the latter trip on Windows python wrappers).
_has_key() {
    local out="$1" key="$2"
    # grep -c (not -q) — -q exits on first match, closing the pipe before
    # echo finishes writing, which under this script's inherited
    # `set -o pipefail` (from test-framework.sh) can fail the whole
    # pipeline on a SIGPIPE write error even though the key was found.
    echo "$out" | grep -cE "\"${key}\"[[:space:]]*:" >/dev/null
}

test_preflight_exists() {
    test_case "preflight.sh exists"
    [[ -f "$PREFLIGHT" ]] && test_pass || test_fail "preflight.sh not found at $PREFLIGHT"
}

test_json_mode_exits_zero() {
    test_case "--json mode exits 0"
    bash "$PREFLIGHT" --json &>/dev/null
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "--json mode exited non-zero"
    fi
}

test_json_mode_emits_valid_json() {
    test_case "--json mode emits parseable JSON"
    local out
    out=$(bash "$PREFLIGHT" --json 2>/dev/null)
    if echo "$out" | python3 -c "import json,sys; json.load(sys.stdin)" 2>/dev/null; then
        test_pass
    else
        test_fail "Output is not valid JSON: ${out:0:300}"
    fi
}

test_json_required_keys() {
    test_case "--json output has required top-level keys"
    local out
    out=$(bash "$PREFLIGHT" --json 2>/dev/null)
    local missing=""
    for k in providers_ready providers_degraded results versions; do
        _has_key "$out" "$k" || missing="$missing $k"
    done
    if [[ -z "$missing" ]]; then
        test_pass
    else
        test_fail "Missing keys:${missing}"
    fi
}

test_json_versions_has_floor_field() {
    test_case "--json versions sub-object exposes any_below_floor"
    local out
    out=$(bash "$PREFLIGHT" --json 2>/dev/null)
    # any_below_floor should appear after "versions"
    if grep -q "any_below_floor" <<< "$out"; then
        test_pass
    else
        test_fail "any_below_floor not found in output"
    fi
}

test_json_results_entries_well_formed() {
    test_case "--json results entries expose the shared readiness schema"
    local out
    out=$(bash "$PREFLIGHT" --json 2>/dev/null)
    if echo "$out" | python3 -c 'import json,sys; data=json.load(sys.stdin); results=data.get("results", []); required={"provider","status","reason_code","check_kind","checked_at","duration_ms","remediation"}; assert results and all(required <= set(r) for r in results)' 2>/dev/null; then
        test_pass
    else
        test_fail "No well-formed shared readiness entries found"
    fi
}

test_exit_code_mode_returns_zero() {
    test_case "--exit-code mode always exits 0"
    bash "$PREFLIGHT" --exit-code
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "--exit-code mode returned non-zero"
    fi
}

test_human_guidance_matches_ready_provider_count() {
    test_case "human guidance distinguishes zero, Claude-only, single, and multi-provider readiness"
    local fixture_root="$TEST_TMP_DIR/preflight-guidance"
    local fixture_script="$fixture_root/helpers/preflight.sh"
    local output failures=""
    mkdir -p "$fixture_root/helpers" "$fixture_root/lib"
    cp "$PREFLIGHT" "$fixture_script"
    cat > "$fixture_root/lib/preflight.sh" <<'STUB'
octo_provider_readiness_all() {
    printf '%s\n' "$PREFLIGHT_FIXTURE_RESULTS"
}
STUB

    output="$(PREFLIGHT_FIXTURE_RESULTS='' bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"No provider is ready."* ]] || failures+="zero-ready guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS='{"provider":"claude","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"Claude-only mode is available."* ]] || failures+="Claude-only guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS='{"provider":"codex","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"One provider is ready: codex."* ]] || failures+="single-provider guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS=$'{"provider":"claude","status":"available","reason_code":"ready"}\n{"provider":"codex","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"Multi-provider mode is ready."* ]] || failures+="two-provider guidance missing; "

    if [[ -z "$failures" ]]; then
        test_pass
    else
        test_fail "$failures"
    fi
}

test_missing_jq_reports_clean_error() {
    test_case "missing jq reports a clean installation error"
    local no_jq_bin="$TEST_TMP_DIR/no-jq-bin" no_jq_output no_jq_rc
    mkdir -p "$no_jq_bin"
    ln -s "$(command -v dirname)" "$no_jq_bin/dirname"
    set +e
    no_jq_output="$(PATH="$no_jq_bin" /bin/bash "$PREFLIGHT" --json 2>&1)"
    no_jq_rc=$?
    set -e
    if [[ "$no_jq_rc" -eq 1 ]] &&
       [[ "$no_jq_output" == *"requires jq. Install jq and retry."* ]] &&
       [[ "$no_jq_output" != *"command not found"* ]]; then
        test_pass
    else
        test_fail "missing-jq diagnostic was unclear: rc=$no_jq_rc output=$no_jq_output"
    fi
}

test_preflight_exists
test_json_mode_exits_zero
test_json_mode_emits_valid_json
test_json_required_keys
test_json_versions_has_floor_field
test_json_results_entries_well_formed
test_exit_code_mode_returns_zero
test_human_guidance_matches_ready_provider_count
test_missing_jq_reports_clean_error

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group preflight-json "$group_status"

# Check versions
group_tag="$$.check-versions.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group check-versions || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/check-versions.sh
# Validates: file exists, syntax clean, all three output modes, floor comparison logic.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "check-versions.sh"

CHECK_VERSIONS="$PROJECT_ROOT/scripts/helpers/check-versions.sh"
PROVIDER_VERSIONS="$PROJECT_ROOT/scripts/lib/provider-versions.sh"

# ── File existence ─────────────────────────────────────────────────────────

test_file_exists() {
    test_case "check-versions.sh exists"
    if [[ -f "$CHECK_VERSIONS" ]]; then
        test_pass
    else
        test_fail "check-versions.sh not found at $CHECK_VERSIONS"
    fi
}

test_provider_versions_exists() {
    test_case "provider-versions.sh dependency exists"
    if [[ -f "$PROVIDER_VERSIONS" ]]; then
        test_pass
    else
        test_fail "provider-versions.sh not found at $PROVIDER_VERSIONS"
    fi
}

# ── Syntax ─────────────────────────────────────────────────────────────────

test_syntax_clean() {
    test_case "check-versions.sh has valid bash syntax"
    if bash -n "$CHECK_VERSIONS" 2>/dev/null; then
        test_pass
    else
        test_fail "bash -n reported syntax errors"
    fi
}

test_provider_versions_syntax_clean() {
    test_case "provider-versions.sh has valid bash syntax"
    if bash -n "$PROVIDER_VERSIONS" 2>/dev/null; then
        test_pass
    else
        test_fail "bash -n reported syntax errors in provider-versions.sh"
    fi
}

# ── Mode: interactive (default) ────────────────────────────────────────────

test_default_mode_runs() {
    test_case "default mode exits 0 and produces output"
    local out rc=0
    out=$(bash "$CHECK_VERSIONS" 2>/dev/null) || rc=$?
    if [[ $rc -ne 0 && $rc -ne 1 ]]; then
        test_fail "Unexpected exit code $rc"
        return 1
    fi
    # If any provider CLI is installed, output must contain at least one v<semver> line.
    # Otherwise, the no-providers marker must appear.
    if grep -qE 'v[0-9]+\.[0-9]+\.[0-9]+' <<< "$out"; then
        test_pass
    elif grep -q "version unknown" <<< "$out"; then
        test_pass
    elif grep -q "no provider CLIs detected" <<< "$out"; then
        test_pass
    else
        test_fail "Output asserts nothing meaningful: ${out:0:200}"
    fi
}

# ── Mode: --exit-code ──────────────────────────────────────────────────────

test_exit_code_mode_exits_0_when_all_ok() {
    test_case "--exit-code mode produces no output and exits 0 or 1"
    local out rc=0
    out=$(bash "$CHECK_VERSIONS" --exit-code 2>/dev/null) || rc=$?
    if [[ $rc -eq 0 || $rc -eq 1 ]] && [[ -z "$out" ]]; then
        test_pass
    else
        test_fail "Exit code was $rc or unexpected output: $out"
    fi
}

# ── Mode: --json ───────────────────────────────────────────────────────────

test_json_mode_valid_json_structure() {
    test_case "--json mode outputs valid JSON with required keys"
    local out
    out=$(bash "$CHECK_VERSIONS" --json 2>/dev/null)
    local rc=$?
    if grep -q '"any_below_floor"' <<< "$out" && grep -q '"results"' <<< "$out"; then
        test_pass
    else
        test_fail "JSON missing expected keys. Output: ${out:0:200}"
    fi
}

test_json_mode_no_stderr_errors() {
    test_case "--json mode produces no errors on stderr"
    local err
    err=$(bash "$CHECK_VERSIONS" --json 2>&1 >/dev/null)
    if [[ -z "$err" ]]; then
        test_pass
    else
        test_fail "Unexpected stderr: $err"
    fi
}

# ── Floor logic via octo_version_ok() ─────────────────────────────────────

test_version_ok_equal() {
    test_case "octo_version_ok: equal versions pass"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "1.0.0" "1.0.0"; then
        test_pass
    else
        test_fail "1.0.0 >= 1.0.0 should pass"
    fi
}

test_version_ok_newer() {
    test_case "octo_version_ok: newer installed version passes"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "2.5.3" "1.0.0"; then
        test_pass
    else
        test_fail "2.5.3 >= 1.0.0 should pass"
    fi
}

test_version_ok_older_fails() {
    test_case "octo_version_ok: older version fails (returns 1)"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if ! octo_version_ok "0.9.9" "1.0.0"; then
        test_pass
    else
        test_fail "0.9.9 < 1.0.0 should fail"
    fi
}

test_version_ok_unknown_passes() {
    test_case "octo_version_ok: unknown version fails open (returns 0)"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "unknown" "1.0.0"; then
        test_pass
    else
        test_fail "unknown should fail open (return 0)"
    fi
}

test_version_ok_patch_newer() {
    test_case "octo_version_ok: patch increment passes"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "0.100.1" "0.100.0"; then
        test_pass
    else
        test_fail "0.100.1 >= 0.100.0 should pass"
    fi
}

test_version_ok_09_not_octal() {
    test_case "octo_version_ok: versions with 08/09 components don't hit octal error"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "9.10.0" "9.09.0"; then
        test_pass
    else
        test_fail "9.10.0 >= 9.09.0 should pass (base-10 arithmetic)"
    fi
}

# ── Floor constants defined ────────────────────────────────────────────────

test_floor_constants_defined() {
    test_case "All floor constants are non-empty"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    local failed=0
    for var in OCTO_CODEX_MIN_VERSION OCTO_AGY_MIN_VERSION OCTO_QWEN_MIN_VERSION                OCTO_GH_MIN_VERSION OCTO_OPENCODE_MIN_VERSION; do
        if [[ -z "${!var:-}" ]]; then
            echo "  Missing: $var"
            failed=1
        fi
    done
    if [[ $failed -eq 0 ]]; then
        test_pass
    else
        test_fail "One or more floor constants are empty or undefined"
    fi
}

# Run all tests
test_file_exists
test_provider_versions_exists
test_syntax_clean
test_provider_versions_syntax_clean
test_default_mode_runs
test_exit_code_mode_exits_0_when_all_ok
test_json_mode_valid_json_structure
test_json_mode_no_stderr_errors
test_version_ok_equal
test_version_ok_newer
test_version_ok_older_fails
test_version_ok_unknown_passes
test_version_ok_patch_newer
test_version_ok_09_not_octal
test_floor_constants_defined

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group check-versions "$group_status"

# Detect providers
group_tag="$$.detect-providers.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group detect-providers || exit 1
set +uo pipefail
# Tests provider detection logic

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$SCRIPT_DIR/../helpers/mock-helpers.sh"

test_suite "Provider Detection"

test_detect_both_providers() {
    test_case "Detects both Codex and Antigravity when available"

    # Test detection logic (dry run) - flag must come before command
    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    elif [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "orchestrate provider detection returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    else
        test_fail "Provider detection dry-run failed (exit $exit_code): $output"
        return 1
    fi
}

test_detect_single_provider() {
    test_case "Works with single provider available"

    # Test detection (dry run) - flag must come before command
    local output exit_code=0
    output=$(OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    elif [[ "$(uname)" == "Darwin" && -z "$output" ]]; then
        test_skip "single-provider orchestrate detection returned empty output on macOS CI shell; command smoke is covered on ubuntu"
        return 0
    else
        test_fail "Single provider dry-run should work (exit $exit_code): $output"
        return 1
    fi
}

test_provider_version_check() {
    test_case "Provider commands are callable"

    # Check if real providers exist
    local has_codex=false
    local has_agy=false

    if command -v codex &>/dev/null; then
        has_codex=true
    fi

    if command -v agy &>/dev/null; then
        has_agy=true
    fi

    if [[ "$has_codex" == "true" ]] || [[ "$has_agy" == "true" ]]; then
        test_pass
    else
        test_skip "No real providers installed"
        return 0
    fi
}

# Run tests
test_detect_both_providers
test_detect_single_provider
test_provider_version_check

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group detect-providers "$group_status"

# Ollama models
group_tag="$$.ollama-models.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group ollama-models || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/check-ollama-models.sh
# Uses OCTO_OLLAMA_API_URL=file:///tmp/... to mock the Ollama API.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "check-ollama-models.sh"

set -e

CHECK_SCRIPT="$PROJECT_ROOT/scripts/helpers/check-ollama-models.sh"
PROVIDER_VERSIONS="$PROJECT_ROOT/scripts/lib/provider-versions.sh"

mkdir -p "$TEST_TMP_DIR"

# Build a fixture with 1 fresh model, 1 stale model
build_mixed_fixture() {
    python3 - "$1" <<'PYEOF'
import sys, json, datetime
now = datetime.datetime.now(datetime.timezone.utc)
fresh = now.strftime('%Y-%m-%dT%H:%M:%S.000Z')
stale = (now - datetime.timedelta(days=45)).strftime('%Y-%m-%dT%H:%M:%S.000Z')
data = {"models": [
    {"name": "fresh-model:latest", "modified_at": fresh},
    {"name": "stale-model:latest", "modified_at": stale},
]}
with open(sys.argv[1], "w") as f:
    json.dump(data, f)
PYEOF
}

build_all_fresh_fixture() {
    python3 - "$1" <<'PYEOF'
import sys, json, datetime
now = datetime.datetime.now(datetime.timezone.utc)
fresh = now.strftime('%Y-%m-%dT%H:%M:%S.000Z')
data = {"models": [
    {"name": "model-a:latest", "modified_at": fresh},
    {"name": "model-b:latest", "modified_at": fresh},
]}
with open(sys.argv[1], "w") as f:
    json.dump(data, f)
PYEOF
}

build_empty_fixture() {
    echo '{"models": []}' > "$1"
}

# ── File existence ─────────────────────────────────────────────────────────

test_file_exists() {
    test_case "check-ollama-models.sh exists"
    [[ -f "$CHECK_SCRIPT" ]] && test_pass || test_fail "Script not found at $CHECK_SCRIPT"
}

test_provider_versions_has_helper() {
    test_case "provider-versions.sh defines octo_ollama_model_age_ok"
    if grep -q "octo_ollama_model_age_ok()" "$PROVIDER_VERSIONS"; then
        test_pass
    else
        test_fail "octo_ollama_model_age_ok not found in provider-versions.sh"
    fi
}

# ── Syntax ─────────────────────────────────────────────────────────────────

test_syntax_clean() {
    test_case "check-ollama-models.sh syntax is valid"
    bash -n "$CHECK_SCRIPT" 2>/dev/null && test_pass || test_fail "Bash syntax error"
}

# ── Mixed fresh + stale ────────────────────────────────────────────────────

test_mixed_human_output() {
    test_case "Mixed fixture: human output lists both models"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local out
    out=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" 2>&1 || true)
    if grep -q "fresh-model" <<< "$out" && grep -q "stale-model" <<< "$out"; then
        test_pass
    else
        test_fail "Expected both models in output. Got: $out"
    fi
}

test_mixed_count_stale_returns_one() {
    test_case "Mixed fixture: --count-stale returns 1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "1" ]] && test_pass || test_fail "Expected 1, got '$count'"
}

test_mixed_exit_code_is_one() {
    test_case "Mixed fixture: --exit-code returns 1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    set +e
    OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    set -e
    [[ "$rc" -eq 1 ]] && test_pass || test_fail "Expected exit 1, got $rc"
}

test_mixed_json_valid() {
    test_case "Mixed fixture: --json produces valid JSON"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local out
    out=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --json 2>/dev/null)
    if echo "$out" | python3 -m json.tool >/dev/null 2>&1; then
        test_pass
    else
        test_fail "Invalid JSON: $out"
    fi
}

test_mixed_json_has_stale_field() {
    test_case "Mixed fixture: --json includes stale=1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local stale_val
    stale_val=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --json 2>/dev/null \
        | python3 -c "import json,sys; print(json.load(sys.stdin)['stale'])" 2>/dev/null)
    [[ "$stale_val" == "1" ]] && test_pass || test_fail "Expected stale=1, got '$stale_val'"
}

# ── All fresh ──────────────────────────────────────────────────────────────

test_all_fresh_count_zero() {
    test_case "All-fresh fixture: --count-stale returns 0"
    local fixture="$TEST_TMP_DIR/all-fresh.json"
    build_all_fresh_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

test_all_fresh_exit_zero() {
    test_case "All-fresh fixture: --exit-code returns 0"
    local fixture="$TEST_TMP_DIR/all-fresh.json"
    build_all_fresh_fixture "$fixture"
    OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    [[ "$rc" -eq 0 ]] && test_pass || test_fail "Expected exit 0, got $rc"
}

# ── Empty / unreachable ────────────────────────────────────────────────────

test_empty_fixture_count_zero() {
    test_case "Empty models array: --count-stale returns 0"
    local fixture="$TEST_TMP_DIR/empty.json"
    build_empty_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

test_unreachable_server_exit_zero() {
    test_case "Unreachable server: exits 0 (fail open)"
    OCTO_OLLAMA_API_URL="http://localhost:65530" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    [[ "$rc" -eq 0 ]] && test_pass || test_fail "Expected exit 0, got $rc"
}

test_unreachable_count_stale_zero() {
    test_case "Unreachable server: --count-stale returns 0"
    local count
    count=$(OCTO_OLLAMA_API_URL="http://localhost:65530" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

# ── Comparator unit tests ──────────────────────────────────────────────────

test_age_ok_unknown_date_passes() {
    test_case "octo_ollama_model_age_ok fails open on empty input"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    octo_ollama_model_age_ok "" && test_pass || test_fail "Should fail open on empty"
}

test_age_ok_garbage_date_passes() {
    test_case "octo_ollama_model_age_ok fails open on garbage input"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    octo_ollama_model_age_ok "not-a-date" && test_pass || test_fail "Should fail open on garbage"
}

test_age_ok_fresh_passes() {
    test_case "octo_ollama_model_age_ok passes for fresh model"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    local fresh
    fresh=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    octo_ollama_model_age_ok "$fresh" && test_pass || test_fail "Fresh model should pass"
}

# ── Run all tests ──────────────────────────────────────────────────────────

test_file_exists
test_provider_versions_has_helper
test_syntax_clean
test_mixed_human_output
test_mixed_count_stale_returns_one
test_mixed_exit_code_is_one
test_mixed_json_valid
test_mixed_json_has_stale_field
test_all_fresh_count_zero
test_all_fresh_exit_zero
test_empty_fixture_count_zero
test_unreachable_server_exit_zero
test_unreachable_count_stale_zero
test_age_ok_unknown_date_passes
test_age_ok_garbage_date_passes
test_age_ok_fresh_passes

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group ollama-models "$group_status"

(( group_failures == 0 ))
