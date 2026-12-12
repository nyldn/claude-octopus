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

# Install readiness
group_tag="$$.install-readiness.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group install-readiness || exit 1
set +uo pipefail
# Focused contract coverage for install readiness and lightweight hook profiles.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Install readiness and lightweight profiles"
# Run hooks as a fresh process, not as the session that launched this suite.
# octo_resolve_session_id prefers these variables over the hook's stdin, so a
# run inside Claude Code or Codex would otherwise bind every hook fixture to
# the caller's own session and see no active workflow.
unset CLAUDE_CODE_SESSION CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CODEX_SESSION_ID CODEX_TASK_ID

LIFECYCLE_LIB="$PROJECT_ROOT/scripts/lib/lifecycle.sh"
CAPABILITIES="$PROJECT_ROOT/scripts/capabilities.sh"
CACHE_CHECK="$PROJECT_ROOT/scripts/cache-check.sh"
REPAIR="$PROJECT_ROOT/scripts/repair.sh"
SECURITY_AUDIT="$PROJECT_ROOT/scripts/security-audit.sh"
PROFILE="$PROJECT_ROOT/scripts/profile.sh"
HANDOFF="$PROJECT_ROOT/scripts/handoff.sh"

portable_file_mode() {
    local path="$1" value=""
    if value="$(stat -f '%Lp' "$path" 2>/dev/null)"; then
        printf '%s\n' "$value"
        return 0
    fi
    if value="$(stat -c '%a' "$path" 2>/dev/null)"; then
        printf '%s\n' "$value"
        return 0
    fi
    return 1
}

test_case "lifecycle state keeps Claude and Codex records separate"
home="$TEST_TMP_DIR/lifecycle-home"
state="$home/.claude-octopus/install-state.json"
mkdir -p "$home"
if HOME="$home" OCTOPUS_INSTALL_STATE_FILE="$state" bash -c '
    set -euo pipefail
    source "$1"
    OCTOPUS_HOST=claude CLAUDE_PLUGIN_ROOT="$2" OCTOPUS_INSTALL_SCOPE=user \
        octo_lifecycle_record_install
    OCTOPUS_HOST=codex CODEX_PLUGIN_ROOT="$2" OCTOPUS_INSTALL_SCOPE=project \
        octo_lifecycle_record_install
' _ "$LIFECYCLE_LIB" "$PROJECT_ROOT" 2>/dev/null &&
   jq -e '.schema == 2 and .hosts.claude.install_scope == "user" and
          .hosts.codex.install_scope == "project"' "$state" >/dev/null; then
    test_pass
else
    test_fail "host-scoped lifecycle state was not preserved"
fi

test_case "lifecycle state becomes stale when the loaded root changes"
root_a="$TEST_TMP_DIR/root-a"
root_b="$TEST_TMP_DIR/root-b"
mkdir -p "$root_a/.claude-plugin" "$root_b/.claude-plugin"
printf '%s\n' '{"version":"1.0.0"}' > "$root_a/.claude-plugin/plugin.json"
printf '%s\n' '{"version":"1.0.0"}' > "$root_b/.claude-plugin/plugin.json"
stale_result="$(HOME="$home" OCTOPUS_INSTALL_STATE_FILE="$state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$root_b" bash -c 'source "$1"; if octo_lifecycle_state_valid; then echo valid; else echo stale; fi' \
    _ "$LIFECYCLE_LIB" 2>/dev/null || true)"
if [[ "$stale_result" == "stale" ]]; then test_pass; else test_fail "changed root remained valid: $stale_result"; fi

test_case "lifecycle state detects version, scope, and profile changes"
fresh_home="$TEST_TMP_DIR/freshness-home"
fresh_root="$TEST_TMP_DIR/freshness-root"
fresh_state="$fresh_home/.claude-octopus/install-state.json"
mkdir -p "$fresh_home" "$fresh_root/.claude-plugin"
printf '%s\n' '{"version":"1.0.0"}' > "$fresh_root/.claude-plugin/plugin.json"
freshness_failures=0
HOME="$fresh_home" OCTOPUS_INSTALL_STATE_FILE="$fresh_state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$fresh_root" OCTOPUS_INSTALL_SCOPE=user OCTOPUS_CONTEXT_PROFILE=core \
    bash -c 'source "$1"; octo_lifecycle_record_install' _ "$LIFECYCLE_LIB" 2>/dev/null || \
    freshness_failures=$((freshness_failures + 1))
printf '%s\n' '{"version":"2.0.0"}' > "$fresh_root/.claude-plugin/plugin.json"
HOME="$fresh_home" OCTOPUS_INSTALL_STATE_FILE="$fresh_state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$fresh_root" OCTOPUS_INSTALL_SCOPE=user OCTOPUS_CONTEXT_PROFILE=core \
    bash -c 'source "$1"; ! octo_lifecycle_state_valid' _ "$LIFECYCLE_LIB" 2>/dev/null || \
    freshness_failures=$((freshness_failures + 1))
printf '%s\n' '{"version":"1.0.0"}' > "$fresh_root/.claude-plugin/plugin.json"
HOME="$fresh_home" OCTOPUS_INSTALL_STATE_FILE="$fresh_state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$fresh_root" OCTOPUS_INSTALL_SCOPE=project OCTOPUS_CONTEXT_PROFILE=core \
    bash -c 'source "$1"; ! octo_lifecycle_state_valid' _ "$LIFECYCLE_LIB" 2>/dev/null || \
    freshness_failures=$((freshness_failures + 1))
HOME="$fresh_home" OCTOPUS_INSTALL_STATE_FILE="$fresh_state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$fresh_root" OCTOPUS_INSTALL_SCOPE=user OCTOPUS_CONTEXT_PROFILE=orchestration \
    bash -c 'source "$1"; ! octo_lifecycle_state_valid' _ "$LIFECYCLE_LIB" 2>/dev/null || \
    freshness_failures=$((freshness_failures + 1))
if [[ "$freshness_failures" -eq 0 ]]; then test_pass; else test_fail "$freshness_failures freshness checks failed"; fi

test_case "SessionStart refreshes stale install metadata without blocking"
mkdir -p "$home/.claude-octopus"
printf '%s\n' '{}' > "$home/.claude-octopus/.setup-complete"
printf '%s\n' '{"schema":2,"hosts":{"claude":{"plugin_root":"/stale"}}}' > "$state"
HOME="$home" OCTOPUS_INSTALL_STATE_FILE="$state" OCTOPUS_HOST=claude \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_CONTEXT_PROFILE=core \
    bash "$PROJECT_ROOT/hooks/session-start-memory.sh" <<< '{"session_id":"readiness-session"}' >/dev/null 2>&1 || true
if jq -e --arg root "$PROJECT_ROOT" '.hosts.claude.plugin_root == $root' "$state" >/dev/null; then
    test_pass
else
    test_fail "SessionStart left stale install metadata"
fi

test_case "repair dry-run reports a broken stable link without changing it"
repair_home="$TEST_TMP_DIR/repair-home"
mkdir -p "$repair_home/.claude-octopus"
ln -s "$repair_home/missing-version" "$repair_home/.claude-octopus/plugin"
before="$(readlink "$repair_home/.claude-octopus/plugin")"
repair_json="$(HOME="$repair_home" OCTOPUS_STABLE_PLUGIN_ROOT="$repair_home/.claude-octopus/plugin" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --dry-run --json 2>/dev/null || true)"
after="$(readlink "$repair_home/.claude-octopus/plugin")"
if [[ "$before" == "$after" ]] && [[ "$(jq -r '.status' <<<"$repair_json" 2>/dev/null)" == "broken" ]]; then
    test_pass
else
    test_fail "dry-run mutated or misclassified the broken link"
fi

test_case "repair apply replaces a broken stable link through the shared root helper"
if HOME="$repair_home" OCTOPUS_STABLE_PLUGIN_ROOT="$repair_home/.claude-octopus/plugin" \
      OCTOPUS_INSTALL_STATE_FILE="$repair_home/.claude-octopus/install-state.json" \
      CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --apply --json >/dev/null 2>&1 &&
   [[ "$(cd "$repair_home/.claude-octopus/plugin" && pwd -P)" == "$PROJECT_ROOT" ]]; then
    test_pass
else
    test_fail "broken stable link was not repaired"
fi

test_case "repair apply replaces a self-referential stable link"
self_home="$TEST_TMP_DIR/self-link-home"
mkdir -p "$self_home/.claude-octopus"
ln -s "$self_home/.claude-octopus/plugin" "$self_home/.claude-octopus/plugin"
if HOME="$self_home" OCTOPUS_STABLE_PLUGIN_ROOT="$self_home/.claude-octopus/plugin" \
      OCTOPUS_INSTALL_STATE_FILE="$self_home/.claude-octopus/install-state.json" \
      CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --apply --json >/dev/null 2>&1 &&
   [[ "$(cd "$self_home/.claude-octopus/plugin" && pwd -P)" == "$PROJECT_ROOT" ]]; then
    test_pass
else
    test_fail "self-referential stable link was not repaired"
fi

test_case "repair detects and refreshes a stale script shim"
shim_home="$TEST_TMP_DIR/stale-shim-home"
shim_old="$TEST_TMP_DIR/stale-shim-old"
shim_root="$shim_home/.claude-octopus/plugin"
mkdir -p "$shim_root/scripts" "$shim_old/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$shim_old/scripts/orchestrate.sh"
printf -v shim_old_quoted '%q' "$shim_old/scripts/orchestrate.sh"
printf '%s\n' '#!/usr/bin/env bash' "exec $shim_old_quoted \"\$@\"" > "$shim_root/scripts/orchestrate.sh"
chmod +x "$shim_old/scripts/orchestrate.sh" "$shim_root/scripts/orchestrate.sh"
shim_dry_json="$(HOME="$shim_home" OCTOPUS_STABLE_PLUGIN_ROOT="$shim_root" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --dry-run --json 2>/dev/null || true)"
shim_apply_json="$(HOME="$shim_home" OCTOPUS_STABLE_PLUGIN_ROOT="$shim_root" \
    OCTOPUS_INSTALL_STATE_FILE="$shim_home/.claude-octopus/install-state.json" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --apply --json 2>/dev/null || true)"
if [[ "$(jq -r '.status' <<<"$shim_dry_json" 2>/dev/null)" == "mismatch" ]] &&
   [[ "$(jq -r '.status' <<<"$shim_apply_json" 2>/dev/null)" == "shim" ]] &&
   grep -F "$PROJECT_ROOT/scripts/orchestrate.sh" "$shim_root/scripts/orchestrate.sh" >/dev/null 2>&1; then
    test_pass
else
    test_fail "stale script shim was not detected and refreshed"
fi

test_case "repair refuses an unowned regular file without changing it"
blocked_home="$TEST_TMP_DIR/blocked-repair-home"
mkdir -p "$blocked_home/.claude-octopus"
printf '%s\n' 'keep this file' > "$blocked_home/.claude-octopus/plugin"
blocked_rc=0
HOME="$blocked_home" OCTOPUS_STABLE_PLUGIN_ROOT="$blocked_home/.claude-octopus/plugin" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --apply --json \
    > "$TEST_TMP_DIR/blocked-repair.json" 2>/dev/null || blocked_rc=$?
if [[ "$blocked_rc" -ne 0 ]] && [[ "$(cat "$blocked_home/.claude-octopus/plugin")" == "keep this file" ]] &&
   jq -e '.result == "blocked" and .status == "invalid"' \
      "$TEST_TMP_DIR/blocked-repair.json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "repair changed or accepted an unowned regular file (exit=$blocked_rc)"
fi

test_case "repair human output explains install-state write failures"
repair_state_rc=0
repair_state_output="$(HOME="$repair_home" \
    OCTOPUS_STABLE_PLUGIN_ROOT="$repair_home/.claude-octopus/plugin" \
    OCTOPUS_INSTALL_STATE_FILE="/dev/null/install-state.json" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$REPAIR" --apply 2>/dev/null)" || repair_state_rc=$?
if [[ "$repair_state_rc" -ne 0 ]] &&
   grep -Fq 'result: state-write-failed' <<<"$repair_state_output"; then
    test_pass
else
    test_fail "repair hid the state-write-failed result (exit=$repair_state_rc)"
fi

test_case "capabilities render shared readiness states, not guessed auth booleans"
cap_home="$TEST_TMP_DIR/capabilities-home"
cap_bin="$TEST_TMP_DIR/capabilities-bin"
mkdir -p "$cap_home" "$cap_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$cap_bin/qwen"
chmod +x "$cap_bin/qwen"
cap_json="$(HOME="$cap_home" PATH="$cap_bin:$PATH" QWEN_API_KEY='' \
    "$CAPABILITIES" --json 2>/dev/null || true)"
if jq -e '.providers[] | select(.id == "qwen") |
          .status == "degraded" and .reason_code == "auth-missing" and
          (has("auth_ready") | not)' <<<"$cap_json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "capability output bypassed provider readiness: ${cap_json:-<empty>}"
fi

test_case "core profile suppresses optional context reinforcement in a real hook run"
hook_home="$TEST_TMP_DIR/hook-home"
mkdir -p "$hook_home/.claude-octopus"
printf '%s\n' '{"host_session_id":"hook-session","status":"active","current_phase":"develop"}' \
    > "$hook_home/.claude-octopus/session.json"
core_output="$(printf '%s' '{"session_id":"hook-session"}' | HOME="$hook_home" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_CONTEXT_PROFILE=core \
    bash "$PROJECT_ROOT/hooks/context-reinforcement.sh" 2>/dev/null || true)"
workflow_output="$(printf '%s' '{"session_id":"hook-session"}' | HOME="$hook_home" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_CONTEXT_PROFILE=orchestration \
    bash "$PROJECT_ROOT/hooks/context-reinforcement.sh" 2>/dev/null || true)"
if [[ -z "$core_output" ]] && jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' \
      <<<"$workflow_output" >/dev/null 2>&1; then
    test_pass
else
    test_fail "profile did not gate real hook execution"
fi

test_case "orchestration profile activates post-tool coordination only for an active workflow"
post_session="profile-post-tool-$$"
post_state="/tmp/octopus-failures-${post_session}.json"
# Strategy rotation uses a session-specific path outside TMPDIR.
trap 'rm -f -- "$post_state"; cleanup_test_environment' EXIT
rm -f "$post_state"
post_input="$(jq -cn --arg session "$post_session" \
    '{session_id:$session,tool_name:"Bash",exit_code:1,result:"error: fixture failure"}')"
printf '%s\n' "$post_input" | HOME="$hook_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    CLAUDE_SESSION_ID="$post_session" OCTOPUS_CONTEXT_PROFILE=core \
    bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh" >/dev/null 2>&1 || true
core_created=false
[[ -e "$post_state" ]] && core_created=true
printf '%s\n' "$(jq -cn --arg session "$post_session" \
    '{host_session_id:$session,status:"active",current_phase:"develop"}')" \
    > "$hook_home/.claude-octopus/session.json"
printf '%s\n' "$post_input" | HOME="$hook_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    CLAUDE_SESSION_ID="$post_session" OCTOPUS_CONTEXT_PROFILE=orchestration \
    bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh" >/dev/null 2>&1 || true
if [[ "$core_created" == false ]] &&
   jq -e '.bash.consecutive == 1' "$post_state" >/dev/null 2>&1; then
    test_pass
else
    test_fail "profile did not control real post-tool coordination"
fi
rm -f "$post_state"

test_case "profile-managed hooks fail closed when their registry is unavailable"
missing_profile_config="$TEST_TMP_DIR/missing-hook-profiles.json"
profile_gate_rc=0
HOME="$hook_home" OCTOPUS_CONTEXT_PROFILE=full \
    OCTOPUS_HOOK_PROFILE_CONFIG="$missing_profile_config" \
    bash -c 'source "$1"; octo_hook_profile_allows context-reinforcement' \
    _ "$PROJECT_ROOT/scripts/lib/hook-activation.sh" >/dev/null 2>&1 || profile_gate_rc=$?
if [[ "$profile_gate_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "full profile bypassed the missing registry"
fi

test_case "profile reports failure when its setting cannot be persisted"
profile_rc=0
HOME=/dev/null "$PROFILE" orchestration >/dev/null 2>&1 || profile_rc=$?
if [[ "$profile_rc" -ne 0 ]]; then test_pass; else test_fail "profile claimed an impossible write succeeded"; fi

test_case "security audit exits nonzero when the hook manifest fails"
audit_root="$TEST_TMP_DIR/audit-root"
mkdir -p "$audit_root/hooks" "$audit_root/scripts"
printf '%s\n' '{invalid' > "$audit_root/hooks/claude-hooks.json"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$audit_root/scripts/ok.sh"
audit_rc=0
OCTOPUS_SECURITY_AUDIT_ROOT="$audit_root" "$SECURITY_AUDIT" --json \
    > "$TEST_TMP_DIR/audit.json" 2>/dev/null || audit_rc=$?
if [[ "$audit_rc" -ne 0 ]] && jq -e '.checks[] | select(.name == "hooks-manifest" and .status == "fail")' \
      "$TEST_TMP_DIR/audit.json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "invalid hook manifest did not fail the audit (exit=$audit_rc)"
fi

test_case "security audit rejects malformed present Cursor and Factory manifests"
adapter_audit_failures=0
for adapter_manifest in .cursor-plugin/plugin.json .factory-plugin/plugin.json; do
    adapter_root="$TEST_TMP_DIR/audit-${adapter_manifest%%/*}"
    mkdir -p "$adapter_root/hooks" "$adapter_root/scripts" \
        "$adapter_root/$(dirname "$adapter_manifest")"
    printf '%s\n' '{"hooks":{}}' > "$adapter_root/hooks/claude-hooks.json"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$adapter_root/scripts/ok.sh"
    printf '%s\n' '{invalid' > "$adapter_root/$adapter_manifest"
    adapter_rc=0
    OCTOPUS_SECURITY_AUDIT_ROOT="$adapter_root" "$SECURITY_AUDIT" --json \
        > "$adapter_root/audit.json" 2>/dev/null || adapter_rc=$?
    if [[ "$adapter_rc" -eq 0 ]] ||
       ! jq -e '.checks[] | select(.name == "plugin-manifests" and .status == "fail")' \
           "$adapter_root/audit.json" >/dev/null 2>&1; then
        adapter_audit_failures=$((adapter_audit_failures + 1))
    fi
done
if [[ "$adapter_audit_failures" -eq 0 ]]; then
    test_pass
else
    test_fail "$adapter_audit_failures adapter manifest audit(s) accepted malformed JSON"
fi

test_case "cache check validates the active cache rather than only the newest directory"
cache_home="$TEST_TMP_DIR/cache-home"
claude_cache="$cache_home/.claude/plugins/cache/nyldn-plugins/octo"
codex_cache="$cache_home/.codex/plugins/cache/nyldn-plugins/claude-octopus"
mkdir -p "$claude_cache/1.0.0/.claude-plugin" "$claude_cache/2.0.0/.claude-plugin" "$codex_cache"
printf '%s\n' '{invalid' > "$claude_cache/1.0.0/.claude-plugin/plugin.json"
printf '%s\n' '{"version":"2.0.0","commands":[],"skills":[]}' > "$claude_cache/2.0.0/.claude-plugin/plugin.json"
mkdir -p "$claude_cache/2.0.0/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$claude_cache/2.0.0/scripts/orchestrate.sh"
chmod +x "$claude_cache/2.0.0/scripts/orchestrate.sh"
cache_rc=0
HOME="$cache_home" CLAUDE_PLUGIN_ROOT="$claude_cache/1.0.0" \
    OCTOPUS_STABLE_PLUGIN_ROOT="$cache_home/.claude-octopus/plugin" \
    "$CACHE_CHECK" --json > "$TEST_TMP_DIR/cache.json" 2>/dev/null || cache_rc=$?
if [[ "$cache_rc" -ne 0 ]] && jq -e '
      any(.checks[]; .host == "claude" and .version == "1.0.0" and
          .role == "active" and .status == "fail") and
      any(.checks[]; .host == "claude" and .version == "2.0.0" and
          .role == "newest" and .status == "pass")' \
      "$TEST_TMP_DIR/cache.json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "active invalid cache was not reported (exit=$cache_rc)"
fi

test_case "portable mode lookup discards output from a failed stat probe"
stat_bin="$TEST_TMP_DIR/stat-bin"
mkdir -p "$stat_bin"
# shellcheck disable=SC2016 # Keep parameter expansion inside the generated fixture.
printf '%s\n' \
    '#!/usr/bin/env bash' \
    'if [[ "$1" == -f ]]; then printf "filesystem details\\n"; exit 1; fi' \
    'if [[ "$1" == -c ]]; then printf "600\\n"; exit 0; fi' \
    'exit 2' > "$stat_bin/stat"
chmod +x "$stat_bin/stat"
mode="$(PATH="$stat_bin:$PATH" portable_file_mode "$TEST_TMP_DIR/unused")"
if [[ "$mode" == "600" ]]; then
    test_pass
else
    test_fail "failed stat probe polluted fallback mode: $mode"
fi

test_case "portable handoff export is structured, private, and redacted"
handoff_home="$TEST_TMP_DIR/handoff-home"
mkdir -p "$handoff_home/data"
printf '%s\n' '{"workflow":"develop","current_phase":"build","status":"running","decisions":["OPENAI_API_KEY=do-not-export"]}' \
    > "$handoff_home/data/session.json"
handoff_file="$TEST_TMP_DIR/portable-handoff.json"
handoff_json="$(HOME="$handoff_home" CLAUDE_PLUGIN_DATA="$handoff_home/data" \
    OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" "$HANDOFF" export --json --out "$handoff_file" \
    2>/dev/null || true)"
mode="$(portable_file_mode "$handoff_file" || true)"
if jq -e '.workflow == "develop" and .phase == "build" and
          (tostring | contains("do-not-export") | not)' <<<"$handoff_json" >/dev/null 2>&1 &&
   [[ "$mode" == "600" ]]; then
    test_pass
else
    test_fail "portable handoff was missing, unredacted, or not private"
fi

test_case "handoff project ID follows the lifecycle producer contract"
expected_handoff_id="$(bash -c 'source "$1"; octo_lifecycle_handoff_id "$2"' \
    _ "$LIFECYCLE_LIB" "$PROJECT_ROOT")"
if jq -e --arg expected "$expected_handoff_id" '.project_id == $expected' \
      <<<"$handoff_json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "handoff project ID diverged from octo_lifecycle_handoff_id"
fi

test_case "handoff preserves existing output directory permissions"
handoff_out="$TEST_TMP_DIR/shared-output"
mkdir -p "$handoff_out"
chmod 755 "$handoff_out"
HOME="$handoff_home" CLAUDE_PLUGIN_DATA="$handoff_home/data" \
    "$HANDOFF" export --out "$handoff_out/checkpoint.json" >/dev/null 2>&1
mode="$(portable_file_mode "$handoff_out")"
if [[ "$mode" == 755 ]]; then test_pass; else test_fail "changed existing directory permissions to $mode"; fi

test_case "handoff rejects a directory as the output file"
handoff_rc=0
HOME="$handoff_home" "$HANDOFF" export --out "$handoff_out" >/dev/null 2>&1 || handoff_rc=$?
if [[ "$handoff_rc" -ne 0 ]]; then test_pass; else test_fail "directory destination was accepted"; fi

test_case "handoff validates summary field types and redacts every exported string"
printf '%s\n' '{"workflow":{"token":"private-value"},"status":"token=private-status","decisions":"unexpected","blockers":[{"token":"private-object"}]}' \
    > "$handoff_home/data/session.json"
handoff_json="$(HOME="$handoff_home" CLAUDE_PLUGIN_DATA="$handoff_home/data" \
    "$HANDOFF" export --json 2>/dev/null || true)"
if jq -e '.workflow == "none" and .decisions == [] and .blockers == [] and
    (tostring | contains("private-") | not)' <<<"$handoff_json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "invalid or sensitive summary fields escaped the export schema"
fi

test_case "handoff uses canonical project decisions and suppresses secret-bearing notes"
project_state="$TEST_TMP_DIR/project-state"
mkdir -p "$project_state"
printf '%s\n' '{"current_workflow":"develop","current_phase":"deliver","decisions":[{"decision":"Keep SQLite","rationale":"Fits the workload"},{"decision":"AWS_SECRET_ACCESS_KEY=private-aws"},{"decision":"{\"password\":\"private-pass word\"}"}],"blockers":[{"description":"Need design approval","status":"active"},{"description":"Already resolved","status":"resolved"}]}' > "$project_state/state.json"
handoff_json="$(HOME="$handoff_home" CLAUDE_PLUGIN_DATA="$handoff_home/data" OCTOPUS_WORKFLOW_STATE_DIR="$project_state" \
    "$HANDOFF" export --json 2>/dev/null || true)"
if jq -e '.workflow == "develop" and .phase == "deliver" and
    (.decisions | index("Keep SQLite")) != null and .blockers == ["Need design approval"] and
    (has("resume_command") | not) and (tostring | contains("private-") | not)' <<<"$handoff_json" >/dev/null 2>&1; then
    test_pass
else
    test_fail "handoff missed canonical state or exported sensitive notes"
fi

test_case "explicit hook profile overrides the context profile"
profile_name="$(OCTOPUS_CONTEXT_PROFILE=core OCTOPUS_HOOK_PROFILE=full bash -c 'source "$1"; octo_hook_profile' _ "$PROJECT_ROOT/scripts/lib/hook-activation.sh")"
if [[ "$profile_name" == full ]]; then test_pass; else test_fail "explicit hook profile did not win"; fi

test_case "new diagnostic CLIs reject unknown arguments"
cli_failures=0
for cli in "$CAPABILITIES" "$CACHE_CHECK" "$REPAIR" "$SECURITY_AUDIT" "$PROFILE" "$HANDOFF"; do
    rc=0
    "$cli" --not-a-real-option >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]] || cli_failures=$((cli_failures + 1))
done
rc=0
"$PROJECT_ROOT/scripts/orchestrate.sh" install-state nonsense >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 2 ]] || cli_failures=$((cli_failures + 1))
if [[ "$cli_failures" -eq 0 ]]; then test_pass; else test_fail "$cli_failures CLI(s) accepted invalid arguments"; fi

test_case "orchestrator exposes diagnostics without generic workflow initialization"
orchestrator_home="$TEST_TMP_DIR/orchestrator-home"
mkdir -p "$orchestrator_home"
orchestrator_json="$(HOME="$orchestrator_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    "$PROJECT_ROOT/scripts/orchestrate.sh" capabilities --json 2>/dev/null || true)"
doctor_json="$(HOME="$orchestrator_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    "$PROJECT_ROOT/scripts/orchestrate.sh" doctor installation --json 2>/dev/null || true)"
if jq -e '.providers | type == "array"' <<<"$orchestrator_json" >/dev/null 2>&1 &&
   jq -e '.results[] | select(.category == "installation")' <<<"$doctor_json" >/dev/null 2>&1 &&
   [[ ! -d "$orchestrator_home/.claude-octopus/results" ]]; then
    test_pass
else
    test_fail "diagnostic dispatch was missing or initialized workflow state"
fi

test_case "installed octopus CLI exposes the readiness commands and rejects unknown commands"
bin_failures=0
for command in capabilities cache-check repair security-audit handoff profile; do
    bin_help="$("$PROJECT_ROOT/bin/octopus" "$command" --help 2>/dev/null || true)"
    [[ "$bin_help" == *"Usage:"* && "$bin_help" == *"$command"* ]] || bin_failures=$((bin_failures + 1))
done
bin_unknown_rc=0
"$PROJECT_ROOT/bin/octopus" definitely-not-a-command >/dev/null 2>&1 || bin_unknown_rc=$?
if [[ "$bin_failures" -eq 0 && "$bin_unknown_rc" -eq 2 ]]; then
    test_pass
else
    test_fail "CLI dispatch failures=$bin_failures unknown-exit=$bin_unknown_rc"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group install-readiness "$group_status"

# Plugin assembly standard
group_tag="$$.plugin-assembly-standard.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group plugin-assembly-standard || exit 1
set +uo pipefail
# Test: Plugin assembly standard and structural validator
# Ensures Octopus keeps skills, agents, commands, and connector metadata in a
# disciplined Claude Code plugin shape.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Plugin assembly standard and validator"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

assert_file() {
    local file="$1"
    local label="$2"
    if [[ -f "$PROJECT_ROOT/$file" ]]; then
        pass "$label"
    else
        fail "$label" "missing $file"
    fi
}

assert_executable() {
    local file="$1"
    local label="$2"
    if [[ -x "$PROJECT_ROOT/$file" ]]; then
        pass "$label"
    else
        fail "$label" "$file is not executable"
    fi
}

assert_contains_file() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    if grep -qE "$pattern" "$PROJECT_ROOT/$file"; then
        pass "$label"
    else
        fail "$label" "missing pattern '$pattern' in $file"
    fi
}

assert_contains_repo_file() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    local content=""

    if [[ -f "$PROJECT_ROOT/$file" ]]; then
        content=$(cat "$PROJECT_ROOT/$file")
    elif git -C "$PROJECT_ROOT" cat-file -e "HEAD:$file" 2>/dev/null; then
        content=$(git -C "$PROJECT_ROOT" show "HEAD:$file")
    else
        fail "$label" "missing $file"
        return
    fi

    if grep -qE "$pattern" <<<"$content"; then
        pass "$label"
    else
        fail "$label" "missing pattern '$pattern' in $file"
    fi
}

echo "=== 1. Assembly standard documentation ==="
assert_file "docs/PLUGIN-ASSEMBLY-STANDARD.md" \
    "plugin assembly standard document exists"
assert_contains_file "docs/PLUGIN-ASSEMBLY-STANDARD.md" '^## Skill Assembly Contract' \
    "standard defines skill assembly contract"
assert_contains_file "docs/PLUGIN-ASSEMBLY-STANDARD.md" '^## Agent Assembly Contract' \
    "standard defines agent assembly contract"
assert_contains_file "docs/PLUGIN-ASSEMBLY-STANDARD.md" '^## Connector Assembly Contract' \
    "standard defines connector assembly contract"
assert_contains_file "docs/PLUGIN-ASSEMBLY-STANDARD.md" '^## Validation Contract' \
    "standard defines validation contract"
assert_contains_file "docs/README.md" 'PLUGIN-ASSEMBLY-STANDARD.md' \
    "docs index links plugin assembly standard"

echo ""
echo "=== 2. Validator exists and passes current repo ==="
assert_file "scripts/validate-plugin-assembly.py" \
    "plugin assembly validator exists"
assert_executable "scripts/validate-plugin-assembly.py" \
    "plugin assembly validator is executable"
assert_contains_repo_file "Makefile" '^validate-plugin-assembly:' \
    "Makefile exposes validate-plugin-assembly target"

if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$PROJECT_ROOT" 2>&1); then
    if grep -q '^OK — plugin assembly' <<<"$output"; then
        pass "validator passes current plugin assembly"
    else
        fail "validator passes current plugin assembly" "unexpected output: $output"
    fi
else
    fail "validator passes current plugin assembly" "$output"
fi

echo ""
echo "=== 3. Validator catches structural drift ==="
fixture="$TEST_TMP_DIR/assembly-bad"
rm -rf "$fixture"
mkdir -p "$fixture/.claude-plugin" "$fixture/skills/bad-skill" "$fixture/commands"
printf '{"name":"bad","version":"0.0.0"}\n' > "$fixture/.claude-plugin/plugin.json"
printf '# Bad Skill\n\nNo frontmatter.\n' > "$fixture/skills/bad-skill/SKILL.md"
cat > "$fixture/commands/bad.md" <<'EOF'
---
argument-hint: "[thing]"
---

# Missing description
EOF

if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$fixture" 2>&1); then
    fail "validator rejects missing frontmatter and command descriptions" \
        "validator unexpectedly passed: $output"
else
    if grep -q 'missing frontmatter' <<<"$output" && grep -q 'missing required frontmatter field: description' <<<"$output"; then
        pass "validator rejects missing frontmatter and command descriptions"
    else
        fail "validator rejects missing frontmatter and command descriptions" \
            "unexpected failure output: $output"
    fi
fi


test_case "validator rejects a Codex-adapted skill registered for Claude"
mkdir -p "$fixture/skills/portable"
printf '%s\n' '---' 'name: portable' 'description: fixture' 'disable-model-invocation: true' '---' '> **Host: Codex CLI**' > "$fixture/skills/portable/SKILL.md"
printf '%s\n' '{"name":"fixture","version":"0.0.0","description":"fixture","skills":["./skills/portable"]}' > "$fixture/.claude-plugin/plugin.json"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$fixture" 2>&1); then
    test_fail "validator accepted Codex instructions for Claude"
elif [[ "$output" == *"Claude Code registers a Codex-adapted skill"* ]]; then
    test_pass
else
    test_fail "missing host mismatch diagnostic: $output"
fi


scalar_fixture="$TEST_TMP_DIR/assembly-scalar"
mkdir -p "$scalar_fixture/.claude-plugin" "$scalar_fixture/skills/demo"
printf '%s\n' '---' 'name: demo' 'description: fixture' 'disable-model-invocation: true' '---' '# Native skill' > "$scalar_fixture/skills/demo/SKILL.md"
for skill_path in './skills/demo' './skills/'; do
    test_case "validator accepts native scalar skill registration: $skill_path"
    python3 - "$scalar_fixture/.claude-plugin/plugin.json" "$skill_path" <<'PY_MANIFEST'
import json, sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps({"name":"fixture", "version":"0.0.0", "description":"fixture", "skills":sys.argv[2]}))
PY_MANIFEST
    if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
        test_pass
    else
        test_fail "supported scalar registration rejected: $output"
    fi
done

test_case "container registrations still reject nested Codex adaptations"
printf '%s\n' '> **Host: Codex CLI**' >> "$scalar_fixture/skills/demo/SKILL.md"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
    test_fail "container bypassed host validation"
elif [[ "$output" == *"Claude Code registers a Codex-adapted skill"* ]]; then
    test_pass
else
    test_fail "missing nested host mismatch diagnostic: $output"
fi

test_case "default root discovery rejects unlisted Codex skills"
mkdir -p "$scalar_fixture/native/demo"
grep -v 'Host: Codex CLI' "$scalar_fixture/skills/demo/SKILL.md" > "$scalar_fixture/native/demo/SKILL.md"
printf '%s\n' '{"name":"fixture","version":"0.0.0","description":"fixture","skills":"./native/demo"}' > "$scalar_fixture/.claude-plugin/plugin.json"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
    test_fail "unlisted root skill bypassed native host validation"
elif [[ "$output" == *"Claude Code registers a Codex-adapted skill"* ]]; then
    test_pass
else
    test_fail "missing default-root diagnostic: $output"
fi
test_case "automatic discovery checks nested hosts beside a root SKILL.md"
cp "$scalar_fixture/native/demo/SKILL.md" "$scalar_fixture/skills/SKILL.md"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
    test_fail "root SKILL.md hid the nested Codex adaptation"
elif [[ "$output" == *"Claude Code registers a Codex-adapted skill"* ]]; then
    test_pass
else
    test_fail "missing nested host mismatch beside root skill: $output"
fi

test_case "automatic discovery permits native root and nested entries together"
cp "$scalar_fixture/native/demo/SKILL.md" "$scalar_fixture/skills/demo/SKILL.md"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
    test_pass
else
    test_fail "native root and nested catalog rejected: $output"
fi
rm -rf "$scalar_fixture/skills"
for invalid_path in 'native/demo' "$scalar_fixture/native/demo" ''; do
    test_case "native manifest rejects malformed skill path: $invalid_path"
    python3 - "$scalar_fixture/.claude-plugin/plugin.json" "$invalid_path" <<'PY_MANIFEST'
import json, sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps({"name":"fixture", "version":"0.0.0", "description":"fixture", "skills":sys.argv[2]}))
PY_MANIFEST
    if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then
        test_fail "malformed registration accepted"
    elif [[ "$output" == *"skill path must be . or start with ./"* ]]; then
        test_pass
    else
        test_fail "missing path-shape diagnostic: $output"
    fi
done

test_case "native registration permits an empty automatic root skills directory"
mkdir -p "$scalar_fixture/skills"
printf '%s\n' '{"name":"fixture","version":"0.0.0","description":"fixture","skills":"./native/demo"}' > "$scalar_fixture/.claude-plugin/plugin.json"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then test_pass; else test_fail "$output"; fi

test_case "native registration permits a plugin-root skill"
cp "$scalar_fixture/native/demo/SKILL.md" "$scalar_fixture/SKILL.md"
printf '%s\n' '{"name":"fixture","version":"0.0.0","description":"fixture","skills":"."}' > "$scalar_fixture/.claude-plugin/plugin.json"
if output=$(python3 "$PROJECT_ROOT/scripts/validate-plugin-assembly.py" --root "$scalar_fixture" 2>&1); then test_pass; else test_fail "$output"; fi
test_case "custom registrations validate frontmatter and Codex packages retain their generated tree"
if python3 - "$PROJECT_ROOT" <<'PY_REGISTRATIONS'
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

validator = Path(sys.argv[1]) / 'scripts/validate-plugin-assembly.py'
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    manifest = root / '.claude-plugin/plugin.json'
    manifest.parent.mkdir()
    skill = root / 'native/demo/SKILL.md'
    skill.parent.mkdir(parents=True)
    valid = '---\nname: demo\ndescription: fixture\ndisable-model-invocation: true\n---\nBody.\n'
    cases = [
        ('valid', valid, None),
        ('invalid UTF-8 host marker', valid + '\xffHost: Codex CLI\n', 'Claude Code registers a Codex-adapted skill'),
        ('missing frontmatter', '# Body only\n', 'missing frontmatter'),
        ('missing name', valid.replace('name: demo\n', ''), 'missing required frontmatter field: name'),
        ('bad name', valid.replace('name: demo', 'name: Bad Name'), 'name must be kebab-case'),
        ('missing description', valid.replace('description: fixture\n', ''), 'missing required frontmatter field: description'),
        ('missing invocation policy', valid.replace('disable-model-invocation: true\n', ''), 'disable-model-invocation must be true'),
        ('implicit invocation', valid.replace('disable-model-invocation: true', 'disable-model-invocation: false'), 'disable-model-invocation must be true'),
    ]
    def validate():
        return subprocess.run([sys.executable, str(validator), '--root', str(root)],
                              capture_output=True, text=True, timeout=10)
    for registration in ['./native/demo', ['./native'], '.']:
        manifest.write_text(json.dumps({'name': 'fixture', 'version': '0.0.0',
                                       'description': 'fixture', 'skills': registration}))
        for name, text, diagnostic in cases:
            if name == 'invalid UTF-8 host marker':
                skill.write_bytes(text.encode('latin-1'))
            else:
                skill.write_text(text)
            result = validate()
            assert (result.returncode == 0) == (diagnostic is None), (registration, name, result.stderr)
            if diagnostic:
                assert diagnostic in result.stderr, (registration, name, result.stderr)
                assert 'Traceback' not in result.stderr, result.stderr
                if name == 'invalid UTF-8 host marker':
                    assert 'native/demo/SKILL.md' in result.stderr, result.stderr
    skill.write_text(valid)
    codex_manifest = root / '.codex-plugin/plugin.json'
    codex_manifest.parent.mkdir()
    codex_manifest.write_text(json.dumps({'name': 'fixture', 'version': '0.0.0',
                                         'skills': './codex-skills/'}))
    result = validate()
    assert result.returncode != 0 and 'codex-skills/: missing or unsafe required' in result.stderr, result.stderr
    generated = root / 'codex-skills/demo/SKILL.md'
    generated.parent.mkdir(parents=True)
    result = validate()
    assert result.returncode != 0 and 'generated skill directory is empty' in result.stderr, result.stderr
    generated.write_text(valid)
    metadata = generated.parent / 'agents/openai.yaml'
    metadata.parent.mkdir()
    metadata.write_text('policy:\n  allow_implicit_invocation: false\n')
    assert validate().returncode == 0
    codex_data = json.loads(codex_manifest.read_text())
    for value in [[], None, 'not a manifest', 42, True]:
        codex_manifest.write_text(json.dumps(value))
        result = validate()
        assert result.returncode != 0, (value, result.stdout, result.stderr)
        assert '.codex-plugin/plugin.json: manifest must be a JSON object' in result.stderr, (value, result.stderr)
    codex_manifest.write_text(json.dumps(codex_data))
    assert validate().returncode == 0
    codex_data['skills'] = './skills/'
    codex_manifest.write_text(json.dumps(codex_data))
    result = validate()
    assert result.returncode != 0 and 'skills must target ./codex-skills/' in result.stderr
    codex_data['skills'] = './codex-skills/'
    codex_manifest.write_text(json.dumps(codex_data))
    codex_data['hooks'] = './hooks/codex-hooks.json'
    codex_manifest.write_text(json.dumps(codex_data))
    result = validate()
    assert result.returncode != 0 and 'Codex plugin must not bundle hooks' in result.stderr, result.stderr
    del codex_data['hooks']
    codex_manifest.write_text(json.dumps(codex_data))
    (root / 'hooks').mkdir(exist_ok=True)
    (root / 'hooks/hooks.json').write_text('{"hooks":{}}\n')
    result = validate()
    assert result.returncode != 0 and 'root hook manifest must not exist' in result.stderr, result.stderr
    (root / 'hooks/hooks.json').unlink()
    assert validate().returncode == 0
    manifest.write_text(json.dumps({'name': 'octo', 'version': '0.0.0',
                                   'description': 'fixture', 'skills': './native/demo',
                                   'hooks': './hooks/missing.json'}))
    authored = root / '.claude/skills/demo/SKILL.md'
    authored.parent.mkdir(parents=True)
    authored.write_text(valid)
    result = validate()
    assert result.returncode != 0 and 'hook manifest does not exist' in result.stderr, result.stderr
    (root / 'hooks/claude-hooks.json').write_text('{"hooks":{}}\n')
    manifest.write_text(json.dumps({'name': 'octo', 'version': '0.0.0',
                                   'description': 'fixture', 'skills': './native/demo',
                                   'hooks': './hooks/claude-hooks.json'}))
    assert validate().returncode == 0
    for bad_hook_json in ('[]\n', 'null\n', '"hooks"\n', '{"hooks":[]}\n'):
        (root / 'hooks/claude-hooks.json').write_text(bad_hook_json)
        result = validate()
        assert result.returncode != 0 and 'missing top-level hooks object' in result.stderr, (bad_hook_json, result.stderr)
    (root / 'hooks/claude-hooks.json').write_text('{"hooks":{}}\n')
    assert validate().returncode == 0
    shutil.rmtree(root / '.claude/skills')
    manifest.write_text(json.dumps({'name': 'octo', 'version': '0.0.0',
                                   'description': 'fixture', 'skills': './native/demo'}))
    result = validate()
    assert result.returncode != 0 and '.claude/skills/: missing or unsafe required Octopus command catalog' in result.stderr, result.stderr
    authored = root / '.claude/skills/demo/SKILL.md'
    authored.parent.mkdir(parents=True)
    result = validate()
    assert result.returncode != 0 and 'required Octopus command catalog' in result.stderr, result.stderr
    authored.write_text(valid)
    assert validate().returncode == 0
    shutil.rmtree(root / 'codex-skills')
    outside = root.parent / (root.name + '-outside')
    outside.mkdir()
    try:
        (root / 'codex-skills').symlink_to(outside, target_is_directory=True)
        result = validate()
        assert result.returncode != 0 and 'codex-skills/: missing or unsafe required' in result.stderr, result.stderr
    finally:
        outside.rmdir()
print('24 custom-registration cases and required Codex-tree controls passed')
PY_REGISTRATIONS
then test_pass; else test_fail "registered frontmatter or required Codex-tree check failed"; fi

test_case "Codex assembly requires explicit invocation policy for every entry"
if python3 - "$PROJECT_ROOT" <<'PY_CODEX_POLICY'
import json
from pathlib import Path
import subprocess
import sys
import tempfile

validator = Path(sys.argv[1]) / 'scripts/validate-plugin-assembly.py'
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    manifest = root / '.claude-plugin/plugin.json'
    manifest.parent.mkdir()
    manifest.write_text(json.dumps({'name': 'fixture', 'version': '0.0.0', 'description': 'fixture'}))
    valid_skill = '---\nname: demo\ndescription: fixture\ndisable-model-invocation: true\n---\nBody.\n'
    cases = [
        ('missing file', None, False),
        ('missing policy', 'interface:\n  display_name: Demo\n', False),
        ('implicit invocation', 'policy:\n  allow_implicit_invocation: true\n', False),
        ('wrong section', 'interface:\n  allow_implicit_invocation: false\n', False),
        ('comment only', '# policy:\n#   allow_implicit_invocation: false\n', False),
        ('duplicate key', 'policy:\n  allow_implicit_invocation: false\n  allow_implicit_invocation: true\n', False),
        ('duplicate policy', 'policy:\n  allow_implicit_invocation: false\npolicy:\n  allow_implicit_invocation: true\n', False),
        ('spaced duplicate policy', 'policy:\n  allow_implicit_invocation: false\npolicy :\n  allow_implicit_invocation: true\n', False),
        ('quoted duplicate policy', 'policy:\n  allow_implicit_invocation: false\n"policy":\n  allow_implicit_invocation: true\n', False),
        ('quoted duplicate key', 'policy:\n  allow_implicit_invocation: false\n  "allow_implicit_invocation": true\n', False),
        ('spaced duplicate key', 'policy:\n  allow_implicit_invocation: false\n  allow_implicit_invocation : true\n', False),
        ('string false', 'policy:\n  allow_implicit_invocation: "false"\n', False),
        ('unclosed interface', 'interface: [\npolicy:\n  allow_implicit_invocation: false\n', False),
        ('unclosed display sequence', 'interface:\n  display_name: [\npolicy:\n  allow_implicit_invocation: false\n', False),
        ('unclosed display quote', 'interface:\n  display_name: "Demo\npolicy:\n  allow_implicit_invocation: false\n', False),
        ('unknown scalar escape', 'interface:\n  display_name: "Demo\\q"\npolicy:\n  allow_implicit_invocation: false\n', False),
        ('explicit invocation', 'interface:\n  display_name: "Demo"\npolicy:\n  allow_implicit_invocation: false\n', True),
    ]
    checked = 0
    for entry in ['demo', 'octopus-starter-pack/demo']:
        skill = root / 'codex-skills' / entry / 'SKILL.md'
        skill.parent.mkdir(parents=True)
        skill.write_text(valid_skill)
        metadata = skill.parent / 'agents/openai.yaml'
        metadata.parent.mkdir()
        for name, content, accepted in cases:
            if content is None:
                metadata.unlink(missing_ok=True)
            else:
                metadata.write_text(content)
            result = subprocess.run([sys.executable, str(validator), '--root', str(root)],
                                    capture_output=True, text=True, timeout=10)
            assert (result.returncode == 0) == accepted, (entry, name, result.stdout, result.stderr)
            if not accepted:
                assert str(metadata.relative_to(root)) in result.stderr, (entry, name, result.stderr)
            checked += 1
    print(f'{checked} top-level and nested Codex policy controls passed')
PY_CODEX_POLICY
then test_pass; else test_fail "Codex invocation metadata drift was accepted"; fi

test_case "registered hook commands execute from a plugin path containing spaces"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PYHOOKS'
from pathlib import Path
import json
import os
import re
import shlex
import subprocess
import sys

source = Path(sys.argv[1])
fixture = Path(sys.argv[2]) / "plugin root with spaces"
fixture.mkdir()
manifest = json.loads((source / "hooks/claude-hooks.json").read_text())
checked = 0
for groups in manifest["hooks"].values():
    for group in groups:
        for hook in group.get("hooks", []):
            if hook.get("type") != "command":
                continue
            command = hook["command"]
            match = re.search(r'\$\{CLAUDE_PLUGIN_ROOT\}(/[^"\s]+)', command)
            assert match, command
            relative = match.group(1).lstrip("/")
            assert (source / relative).is_file(), relative
            script = fixture / relative
            script.parent.mkdir(parents=True, exist_ok=True)
            script.write_text("#!" + sys.executable + "\nimport json,sys\nprint(json.dumps(sys.argv[1:]))\n")
            script.chmod(0o700)
            result = subprocess.run(["bash", "-c", command], env=dict(os.environ,
                CLAUDE_PLUGIN_ROOT=str(fixture)), capture_output=True, text=True)
            assert result.returncode == 0, (command, result.stderr)
            assert json.loads(result.stdout) == shlex.split(command)[1:], command
            checked += 1
assert checked > 0
print(f"Validated {checked} registered hook commands with inert executables")
PYHOOKS
then test_pass; else test_fail "registered hook path split into shell words"; fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group plugin-assembly-standard "$group_status"

# Retired claw admin
group_tag="$$.retired-claw-admin.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group retired-claw-admin || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "retired claw admin boundary"

assert_absent() {
    local relative_path="$1"
    test_case "$relative_path is retired"
    if [[ ! -e "$PROJECT_ROOT/$relative_path" ]]; then
        test_pass
    else
        test_fail "$relative_path should not ship"
    fi
}

assert_text_absent() {
    local relative_path="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if [[ ! -f "$PROJECT_ROOT/$relative_path" ]]; then
        test_fail "$relative_path must remain present for this boundary check"
        return
    fi
    if ! grep -q -- "$pattern" "$PROJECT_ROOT/$relative_path"; then
        test_pass
    else
        test_fail "$relative_path still contains retired admin wiring: $pattern"
    fi
}

for relative_path in \
    .claude/skills/skill-claw \
    .cursor-plugin/commands/octo-claw.md \
    agents/personas/openclaw-admin.md \
    commands/claw.md \
    hooks/sysadmin-safety-gate.sh \
    skills/skill-claw; do
    assert_absent "$relative_path"
done

assert_text_absent .claude-plugin/plugin.json 'skills/skill-claw' \
    "plugin manifest does not register skill-claw"
assert_text_absent .claude-plugin/plugin.json 'commands/claw.md' \
    "plugin manifest does not register the claw command"
assert_text_absent agents/config.yaml 'openclaw-admin' \
    "agent registry does not expose openclaw-admin"
assert_text_absent agents/config.yaml 'skill-claw' \
    "agent registry does not route to skill-claw"
assert_text_absent docs/COMMAND-REFERENCE.md '/octo:claw' \
    "command reference does not advertise /octo:claw"
assert_text_absent docs/COMMAND-REFERENCE.md 'manage my openclaw server' \
    "command reference does not retain claw admin routing examples"
assert_text_absent tests/smoke/test-safety-hooks.sh 'sysadmin-safety-gate' \
    "safety smoke tests do not invoke the retired sysadmin hook"
assert_text_absent SECURITY.md 'sysadmin-safety-gate' \
    "security guidance does not document the retired sysadmin hook"

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group retired-claw-admin "$group_status"

# Retired openclaw
group_tag="$$.retired-openclaw.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group retired-openclaw || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "retired OpenClaw integration"

retired_token_pattern='openclaw|octo-claw|OCTO_CLAW|CLAUDE_OCTOPUS_OPENCLAW'

assert_absent() {
    local relative_path="$1"
    test_case "$relative_path does not ship"
    if [[ ! -e "$PROJECT_ROOT/$relative_path" ]]; then
        test_pass
    else
        test_fail "$relative_path must be removed"
    fi
}

for relative_path in \
    openclaw \
    scripts/build-openclaw.sh \
    tests/validate-openclaw.sh \
    tests/unit/test-openclaw-compat.sh \
    tests/unit/test-openclaw-integration.sh; do
    assert_absent "$relative_path"
done

test_case "active product files contain no OpenClaw integration wiring"
matches="$(
    cd "$PROJECT_ROOT"
    git grep -n -i -E "$retired_token_pattern" -- \
        ':!CHANGELOG.md' \
        ':!docs/UPGRADING-V11.0.1.md' \
        ':!README.md' \
        ':!.claude-plugin/plugin.json' \
        ':!.claude-plugin/marketplace.json' \
        ':!tests/unit/test-install-readiness.sh' \
        || true
)"
if [[ -z "$matches" ]]; then
    test_pass
else
    test_fail "retired OpenClaw wiring remains:\n$matches"
fi

test_case "the retirement release records removal without current metadata wiring"
expected_removal_note="Remove the unused OpenClaw integration and simplify MCP setup"
retirement_doc="$(grep -il -m1 'no longer ships the OpenClaw extension' "$PROJECT_ROOT"/docs/UPGRADING-*.md 2>/dev/null | head -n 1)"
retirement_release="$(basename "$retirement_doc" | sed -E 's/^UPGRADING-V([0-9]+\.[0-9]+\.[0-9]+)\.md$/\1/')"
retirement_heading="## [${retirement_release}]"
retirement_section="$(awk -v target="$retirement_heading" '
    /^## \[/ {
        if (in_target) {
            printf "%s", section
            exit
        }
        in_target = (index($0, target) == 1)
        section = in_target ? $0 ORS : ""
        next
    }
    in_target {
        section = section $0 ORS
    }
    END {
        if (in_target) {
            printf "%s", section
        }
    }
' "$PROJECT_ROOT/CHANGELOG.md")"
current_metadata_matches="$({
    cd "$PROJECT_ROOT"
    git grep -n -i -E "$retired_token_pattern" -- \
        README.md \
        .claude-plugin/plugin.json \
        .claude-plugin/marketplace.json \
        || true
})"
if [[ -f "$retirement_doc" ]] &&
   [[ "$retirement_release" != "$(basename "$retirement_doc")" ]] &&
   [[ -n "$retirement_release" ]] &&
   printf '%s\n' "$retirement_section" | grep -qF "$retirement_heading" &&
   printf '%s\n' "$retirement_section" | grep -qF "$expected_removal_note" &&
   [[ -z "$current_metadata_matches" ]]; then
    test_pass
else
    test_fail "retirement release note or current metadata contract is invalid:\n${retirement_section:-missing retirement release section or removal note}\n${current_metadata_matches:-}"
fi

test_case "retirement release version matching rejects longer version prefixes"
escaped_retirement_release="${retirement_release//./\\.}"
retirement_release_pattern="v${escaped_retirement_release}([^0-9.]|$)"
if ! [[ "v${retirement_release}0" =~ $retirement_release_pattern ]] &&
   ! [[ "v${retirement_release}.1" =~ $retirement_release_pattern ]]; then
    test_pass
else
    test_fail "release version matching accepted a longer version prefix"
fi

test_case "MCP server starts without the retired OpenClaw opt-in variable"
if ! grep -q 'OCTO_CLAW_ENABLED' "$PROJECT_ROOT/mcp-server/src/index.ts"; then
    test_pass
else
    test_fail "mcp-server/src/index.ts still depends on OCTO_CLAW_ENABLED"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group retired-openclaw "$group_status"

(( group_failures == 0 ))
