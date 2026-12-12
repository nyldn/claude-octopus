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

# Host runtime detection
group_tag="$$.host-runtime-detection.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group host-runtime-detection || exit 1
set +uo pipefail
# Host runtime detection: runtime markers must outrank the CODEX_HOME config
# hint. An exported CODEX_HOME inside Claude Code made Octopus treat the session
# as a Codex host, so council marked codex seats host-native (same quorum loss
# as #1103) and lifecycle/plugin-update picked Codex behavior.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "host runtime detection"

CLAUDE_INSTALL="/home/u/.claude/plugins/cache/nyldn-plugins/octo/11.9.3"
CODEX_INSTALL="/home/u/.codex/plugins/cache/nyldn-plugins/claude-octopus/11.9.3"
CHECKOUT="/home/u/src/claude-octopus"

# Run one detector in a clean environment. $1 = function, $2 = plugin root,
# remaining args = VAR=value assignments.
detect() {
    local fn="$1" root="$2"
    shift 2
    env -i "PATH=${PATH}" "HOME=${TEST_TMP_DIR}" "$@" bash -c '
        source "$1/scripts/lib/host-runtime.sh"
        source "$1/scripts/lib/lifecycle.sh" >/dev/null 2>&1 || true
        source "$1/scripts/lib/plugin-update.sh" >/dev/null 2>&1 || true
        unset OCTOPUS_HOST OCTOPUS_PLUGIN_HOST
        "$2" "$3"
    ' _ "$PROJECT_ROOT" "$fn" "$root"
}

expect() {
    local want="$1" root="$2"
    shift 2
    local got
    got="$(detect octo_detect_host_runtime "$root" "$@")"
    [[ "$got" == "$want" ]] || { printf 'helper: want %s got %s for %s\n' "$want" "$got" "$*"; return 1; }
}

test_case "an exported CODEX_HOME does not make a Claude install a Codex host"
if expect claude "$CLAUDE_INSTALL" "CODEX_HOME=/home/u/.codex" && \
   expect claude "$CHECKOUT" "CODEX_HOME=/home/u/.codex" "CLAUDE_PLUGIN_ROOT=$CLAUDE_INSTALL"; then
    test_pass
else
    test_fail "CODEX_HOME still outranks Claude signals"
fi

test_case "Codex runtime markers identify a Codex host"
if expect codex "$CLAUDE_INSTALL" "CODEX_THREAD_ID=t-1" && \
   expect codex "$CHECKOUT" "CODEX_SESSION_ID=s-1" && \
   expect codex "$CHECKOUT" "CODEX_SANDBOX=seatbelt" && \
   expect codex "$CHECKOUT" "CODEX_PLUGIN_ROOT=$CODEX_INSTALL"; then
    test_pass
else
    test_fail "a Codex runtime marker was not recognized"
fi

test_case "Codex runtime markers outrank the CLAUDE_PLUGIN_ROOT Codex supplies to hooks"
if expect codex "$CODEX_INSTALL" "CODEX_THREAD_ID=t-1" "CLAUDE_PLUGIN_ROOT=$CODEX_INSTALL"; then
    test_pass
else
    test_fail "a Codex hook with CLAUDE_PLUGIN_ROOT set was detected as Claude"
fi

test_case "a CLAUDE_PLUGIN_ROOT inside a Codex plugin cache means Codex"
# Codex hooks get CLAUDE_PLUGIN_ROOT but may lack the shell-command markers.
if expect codex "" "CLAUDE_PLUGIN_ROOT=$CODEX_INSTALL" && \
   expect codex "" "CODEX_HOME=/srv/codex" "CLAUDE_PLUGIN_ROOT=/srv/codex/plugins/cache/nyldn-plugins/claude-octopus/11.9.3" && \
   expect claude "" "CODEX_HOME=/srv/codex" "CLAUDE_PLUGIN_ROOT=$CLAUDE_INSTALL"; then
    test_pass
else
    test_fail "a Codex plugin-cache root was not recognized, or a Claude root was misread"
fi

test_case "claude seats do not inherit Codex runtime markers"
routing_source="$(cat "$PROJECT_ROOT/scripts/lib/provider-routing.sh")"
if [[ "$routing_source" == *'-u CODEX_THREAD_ID -u CODEX_SESSION_ID -u CODEX_TASK_ID -u CODEX_SANDBOX -u CODEX_PLUGIN_ROOT "OCTOPUS_PROVIDER_CHILD=true"'* ]] && \
   [[ "$routing_source" == *'_octo_is_codex_plugin_cache "${CLAUDE_PLUGIN_ROOT:-}"; then'* ]]; then
    test_pass
else
    test_fail "the claude child environment still carries Codex runtime markers"
fi

test_case "Claude Code runtime markers outrank the CODEX_HOME hint"
# Claude Code's Bash tool sets these but not CLAUDE_PLUGIN_ROOT, so a run from a
# development checkout (no host path) must not fall through to CODEX_HOME.
if expect claude "$CHECKOUT" "CODEX_HOME=/home/u/.codex" "CLAUDE_CODE_SESSION_ID=c-1" && \
   expect claude "$CHECKOUT" "CODEX_HOME=/home/u/.codex" "CLAUDECODE=1" && \
   expect claude "$CHECKOUT" "CODEX_HOME=/home/u/.codex" "CLAUDE_CODE_ENTRYPOINT=cli" && \
    expect codex "$CHECKOUT" "CLAUDECODE=1" "CODEX_THREAD_ID=t-1"; then
    test_pass
else
    test_fail "CODEX_HOME outranked Claude Code runtime markers, or Claude markers outranked Codex"
fi

test_case "Claude Code runtime markers outrank a shared plugin pointing into the Codex cache (#1175)"
if expect claude "$CODEX_INSTALL" "CLAUDECODE=1" && \
   expect claude "$CODEX_INSTALL" "CLAUDE_CODE_ENTRYPOINT=cli" && \
   expect claude "$CODEX_INSTALL" "CLAUDE_CODE_SESSION_ID=c-1" && \
   expect codex "$CODEX_INSTALL" "CLAUDECODE=1" "CODEX_THREAD_ID=t-1"; then
    test_pass
else
    test_fail "the cached install path outranked the active runtime, or a Codex runtime marker was lost"
fi

test_case "install paths and CODEX_HOME remain fallbacks"
if expect codex "$CODEX_INSTALL" && expect claude "$CLAUDE_INSTALL" && \
   expect codex "$CHECKOUT" "CODEX_HOME=/home/u/.codex" && \
   expect standalone "$CHECKOUT" && \
   expect factory "$CHECKOUT" "DROID_PLUGIN_ROOT=/home/u/.factory/x" "CODEX_THREAD_ID=t-1"; then
    test_pass
else
    test_fail "fallback ordering changed"
fi

test_case "lifecycle and plugin-update use the same detection"
lc="$(detect octo_lifecycle_host "" "CODEX_HOME=/home/u/.codex" "CLAUDE_PLUGIN_ROOT=$CLAUDE_INSTALL")"
pu="$(detect octo_plugin_detect_host "$CLAUDE_INSTALL" "CODEX_HOME=/home/u/.codex")"
pu_codex="$(detect octo_plugin_detect_host "$CHECKOUT" "CODEX_THREAD_ID=t-1")"
if [[ "$lc" == "claude" && "$pu" == "claude" && "$pu_codex" == "codex" ]]; then
    test_pass
else
    test_fail "lifecycle=$lc plugin-update=$pu plugin-update(codex)=$pu_codex; expected claude claude codex"
fi

test_case "lifecycle host detection uses its own install path before OCTOPUS_HOST is set"
# A Claude install run from a terminal (no CLAUDE_PLUGIN_ROOT, no runtime
# markers) with CODEX_HOME exported must still report claude.
lc_install="$TEST_TMP_DIR/home/.claude/plugins/cache/nyldn-plugins/octo/9.9.9"
mkdir -p "$lc_install/scripts/lib"
cp "$PROJECT_ROOT/scripts/lib/host-runtime.sh" "$PROJECT_ROOT/scripts/lib/lifecycle.sh" "$lc_install/scripts/lib/"
lc_host="$(env -i "PATH=${PATH}" "HOME=${TEST_TMP_DIR}" "CODEX_HOME=/home/u/.codex" bash -c '
    source "$1/scripts/lib/lifecycle.sh" >/dev/null 2>&1 || true
    unset OCTOPUS_HOST
    octo_lifecycle_host
' _ "$lc_install")"
if [[ "$lc_host" == "claude" ]]; then
    test_pass
else
    test_fail "lifecycle reported ${lc_host:-nothing} for a Claude install with CODEX_HOME exported"
fi

test_case "orchestrate.sh sets OCTOPUS_HOST through the shared helper"
orchestrate_source="$(cat "$PROJECT_ROOT/scripts/orchestrate.sh")"
if [[ "$orchestrate_source" == *'OCTOPUS_HOST="$(octo_detect_host_runtime "$PLUGIN_DIR")"'* ]] && \
   [[ "$orchestrate_source" != *'elif [[ -n "${CODEX_HOME:-}" || -n "${CODEX_SANDBOX:-}"'* ]]; then
    test_pass
else
    test_fail "orchestrate.sh still carries its own CODEX_HOME-first host detection"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group host-runtime-detection "$group_status"

# Configurable fallback chains
group_tag="$$.configurable-fallback-chains.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group configurable-fallback-chains || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

test_suite "configurable fallback chains"

TMP_ROOT="$TEST_TMP_DIR"
CFG="$TEST_TMP_DIR/providers.json"
mkdir -p "$TEST_TMP_DIR/model-cache"
mkdir -p "$TEST_TMP_DIR/provider-allowlist"
export TMPDIR="$TEST_TMP_DIR/model-cache"
export OCTOPUS_PROVIDERS_CONFIG="$CFG"
unset OCTO_ALLOWED_PROVIDERS
export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/provider-allowlist"

write_config() {
    cat > "$CFG" <<'JSON'
{
  "providers": {
    "codex": {
      "default": "gpt-5.6-terra",
      "council": "gpt-5.5"
    },
    "claude": {
      "default": "claude-sonnet-5"
    }
  },
  "routing": {
    "roles": {
      "code-reviewer": {"provider":"codex","model":"gpt-5.6-luna"},
      "implementer-heavy": {"provider":"codex","model":"gpt-5.6-sol"},
      "architect": {"provider":"claude","model":"claude-opus-4.8"}
    }
  }
}
JSON
}
write_config

test_case "built-in default chain is code-reviewer -> implementer-heavy -> architect"
chain=$(octo_fallback_builtin_chain_json default | jq -r '[.[].role] | join(",")')
if [[ "$chain" == "code-reviewer,implementer-heavy,architect" ]]; then test_pass; else test_fail "unexpected default: $chain"; fi

test_case "default roles resolve through routing.roles provider and model"
specs=$(octo_fallback_chain_agent_specs default)
expected=$'codex:gpt-5.6-luna\ncodex:gpt-5.6-sol\nclaude:claude-opus-4.8'
if [[ "$specs" == "$expected" ]]; then test_pass; else test_fail "unexpected specs: [$specs]"; fi

test_case "built-in role defaults remain bare so session model precedence is preserved"
printf '%s\n' '{"routing":{"fallbackChains":{"default":[{"role":"code-reviewer"}]}}}' > "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
resolved=$(OCTOPUS_CODEX_MODEL=gpt-session-override resolve_octopus_model codex "$specs" "tangle" "code-reviewer")
if [[ "$specs" == "codex-review" && "$resolved" == "gpt-session-override" ]]; then
    test_pass
else
    test_fail "role default became an exact pin or bypassed session precedence: spec=[$specs] model=[$resolved]"
fi
write_config

test_case "session model overrides beat configured fallback role models"
printf '%s\n' '{"routing":{"roles":{"code-reviewer":{"provider":"codex","model":"gpt-role-default"}},"fallbackChains":{"default":[{"role":"code-reviewer"}]}}}' > "$CFG"
specs=$(OCTOPUS_CODEX_MODEL=gpt-session-override octo_fallback_chain_agent_specs default)
if [[ "$specs" == "codex:gpt-session-override" ]]; then
    test_pass
else
    test_fail "configured role model bypassed session precedence: [$specs]"
fi
write_config

test_case "session model overrides beat legacy string role models"
printf '%s\n' '{"routing":{"roles":{"code-reviewer":"gpt-role-default"},"fallbackChains":{"default":[{"role":"code-reviewer"}]}}}' > "$CFG"
specs=$(OCTOPUS_CODEX_MODEL=gpt-session-override octo_fallback_chain_agent_specs default)
if [[ "$specs" == "codex-review:gpt-session-override" ]]; then
    test_pass
else
    test_fail "legacy role model bypassed session precedence: [$specs]"
fi
write_config

test_case "bare-provider role routes clear the inherited static-role model"
jq '.routing.roles["code-reviewer"]="claude" | .routing.fallbackChains.default=[{"role":"code-reviewer"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
if [[ "$specs" == "claude" ]]; then test_pass; else test_fail "bare provider retained the prior role model: [$specs]"; fi

test_case "legacy agy-research role routes remain on the AGY provider"
jq '.routing.roles["code-reviewer"]="agy-research" | .routing.fallbackChains.default=[{"role":"code-reviewer"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
if [[ "$specs" == "agy" ]]; then test_pass; else test_fail "agy-research was treated as a model or rerouted: [$specs]"; fi

test_case "provider capability role routes resolve to a concrete model"
jq '.routing.roles["code-reviewer"]="codex:council" | .routing.fallbackChains.default=[{"role":"code-reviewer"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
if [[ "$specs" == "codex:gpt-5.5" ]]; then test_pass; else test_fail "provider capability was not recursively resolved: [$specs]"; fi
write_config

test_case "providers.json may replace the fallback chain"
jq '.routing.fallbackChains.default=[{"role":"architect"},{"provider":"commandcode","model":"custom/model"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
expected=$'claude:claude-opus-4.8\ncommandcode:custom/model'
if [[ "$specs" == "$expected" ]]; then test_pass; else test_fail "override not honored: [$specs]"; fi

test_case "configured fallback cannot select explicit-only Astra without an invocation grant"
jq '.routing.fallbackChains.default=[{"provider":"codex","model":"gpt-6-astra"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=""
rc=0
specs=$(octo_fallback_chain_agent_specs default review 2>/dev/null) || rc=$?
if [[ "$rc" -ne 0 && -z "$specs" ]]; then
    test_pass
else
    test_fail "automatic fallback admitted Astra: rc=$rc specs=[$specs]"
fi

test_case "invocation-scoped fallback grant admits only its exact frontier model"
specs=$(octo_fallback_chain_agent_specs default review gpt-6-astra 2>/dev/null || true)
if [[ "$specs" == "codex:gpt-6-astra" ]]; then
    test_pass
else
    test_fail "exact invocation grant did not admit Astra: [$specs]"
fi

test_case "provider-native Astra namespace remains explicit-only in fallback chains"
jq '.routing.fallbackChains.default=[{"provider":"commandcode","model":"openai/gpt-6-astra"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
specs=""
rc=0
specs=$(octo_fallback_chain_agent_specs default review 2>/dev/null) || rc=$?
if [[ "$rc" -ne 0 && -z "$specs" ]]; then
    test_pass
else
    test_fail "provider-native Astra bypassed fallback admission: rc=$rc specs=[$specs]"
fi
write_config

test_case "provider aliases canonicalize and equivalent candidates are deduplicated"
printf '%s\n' '{"routing":{"fallbackChains":{"default":[{"provider":"anthropic","model":"claude-opus-4.8"},{"provider":"agy"},{"provider":"antigravity"},{"provider":"gemini"}]}}}' > "$CFG"
specs=$(octo_fallback_chain_agent_specs default)
expected=$'claude:claude-opus-4.8\nagy'
if [[ "$specs" == "$expected" ]]; then
    test_pass
else
    test_fail "aliases were rejected or retried: [$specs]"
fi

assert_invalid_chain_fails_closed() {
    local description="$1" contents="$2" output="" rc=0
    test_case "$description"
    printf '%s\n' "$contents" > "$CFG"
    output=$(octo_fallback_chain_agent_specs default 2>/dev/null) || rc=$?
    if [[ "$rc" -ne 0 && -z "$output" ]]; then
        test_pass
    else
        test_fail "invalid chain fell back or partially dispatched: rc=$rc output=[$output]"
    fi
}

assert_invalid_chain_fails_closed \
    "malformed providers JSON fails closed" \
    '{"routing":{"fallbackChains":'
assert_invalid_chain_fails_closed \
    "wrong fallback chain type fails closed" \
    '{"routing":{"fallbackChains":{"default":{"attempts":"codex"}}}}'
assert_invalid_chain_fails_closed \
    "wrong routing object type fails closed" \
    '{"routing":"codex"}'
assert_invalid_chain_fails_closed \
    "wrong routing roles type fails closed" \
    '{"routing":{"roles":"broken"}}'
assert_invalid_chain_fails_closed \
    "wrong routing phases type fails closed" \
    '{"routing":{"phases":["codex"]}}'
assert_invalid_chain_fails_closed \
    "unknown fallback role fails closed" \
    '{"routing":{"fallbackChains":{"default":[{"role":"made-up-role"}]}}}'
assert_invalid_chain_fails_closed \
    "invalid fallback candidate fails the whole chain" \
    '{"routing":{"fallbackChains":{"default":[{"provider":"claude"},{"provider":"not-a-provider"}]}}}'

test_case "malformed nested routing blocks every runtime dispatch"
printf '%s\n' '{"routing":{"roles":"broken"}}' > "$CFG"
dispatch_marker="$TEST_TMP_DIR/malformed-routing-dispatched"
rm -f "$dispatch_marker"
malformed_rc=0
malformed_output="$({
    run_agent_sync() {
        : > "$dispatch_marker"
        printf '%s\n' 'usable result'
    }
    run_agent_sync_fallback_chain agy 'plan it' 30 researcher tangle '' default
} 2>/dev/null)" || malformed_rc=$?
if [[ "$malformed_rc" -ne 0 && -z "$malformed_output" && ! -e "$dispatch_marker" ]]; then
    test_pass
else
    test_fail "malformed nested routing dispatched: rc=$malformed_rc output=[$malformed_output]"
fi

write_config
is_agent_available_v2() { [[ "$1" == "claude" ]]; }
test_case "technical availability uses the same configured/default chain"
chosen=$(octo_fallback_first_available default commandcode)
if [[ "$chosen" == "claude:claude-opus-4.8" ]]; then test_pass; else test_fail "expected qualified claude spec, got $chosen"; fi

test_case "technical fallback prefers fail-closed v2 availability when present"
is_agent_available() { return 0; }
is_agent_available_v2() { [[ "$1" == "claude" ]]; }
chosen=$(octo_fallback_first_available default commandcode)
if [[ "$chosen" == "claude:claude-opus-4.8" ]]; then test_pass; else test_fail "legacy fail-open availability leaked into fallback selection: $chosen"; fi

test_case "technical fallback fails closed when v2 availability is absent"
unset -f is_agent_available_v2
is_agent_available() { return 0; }
chain_specs="$(octo_fallback_chain_agent_specs default)"
if [[ -z "$chain_specs" ]]; then
  test_fail "default fallback chain unexpectedly empty; fail-closed assertion would be vacuous"
elif chosen=$(octo_fallback_first_available default commandcode); then
  test_fail "legacy fail-open availability selected an unverified fallback: $chosen"
else
  test_pass
fi
is_agent_available_v2() { [[ "$1" == "claude" ]]; }

test_case "technical fallback preserves explicit provider:model candidates"
jq '.routing.fallbackChains.default=[{"provider":"claude","model":"claude-opus-4.8"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
chosen=$(octo_fallback_first_available default commandcode)
if [[ "$chosen" == "claude:claude-opus-4.8" ]]; then test_pass; else test_fail "explicit model was lost: $chosen"; fi
write_config

test_case "technical fallback rejects a chain containing an invalid qualified candidate"
jq '.routing.fallbackChains.default=[{"provider":"claude","model":"bad model"},{"provider":"claude","model":"claude-opus-4.8"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
chosen=""
rc=0
chosen=$(octo_fallback_first_available default commandcode) || rc=$?
if [[ "$rc" -ne 0 && -z "$chosen" ]]; then test_pass; else test_fail "invalid qualified candidate was skipped: rc=$rc chosen=[$chosen]"; fi

test_case "technical fallback fails closed when every qualified candidate is invalid"
jq '.routing.fallbackChains.default=[{"provider":"claude","model":"bad model"},{"provider":"claude","model":"also\tbad"}]' "$CFG" > "$CFG.tmp"
mv "$CFG.tmp" "$CFG"
if chosen=$(octo_fallback_first_available default commandcode); then
  test_fail "invalid qualified chain selected a candidate: $chosen"
else
  test_pass
fi
write_config

ATTEMPTS="$TMP_ROOT/attempts.log"
: > "$ATTEMPTS"
validate_protocol() {
    [[ "$1" == *"DECISIONS:"* && "$1" == *"DECOMPOSITION:"* ]]
}
run_agent_sync() {
    local spec="$1" role="$4" phase="$5"
    printf '%s|%s|%s\n' "$spec" "$role" "$phase" >> "$ATTEMPTS"
    case "$spec" in
        commandcode:primary) printf '   \n'; return 0 ;;
        codex:gpt-5.6-luna) printf 'I will inspect this first.\n'; return 0 ;;
        codex:gpt-5.6-sol) printf 'DECISIONS:\n- ACCEPT fix\nDECOMPOSITION:\n1. [CODING] valid\n'; return 0 ;;
        claude:claude-opus-4.8) printf 'DECISIONS:\n- ACCEPT last\nDECOMPOSITION:\n1. [CODING] last\n'; return 0 ;;
        commandcode:technical-fail) return 42 ;;
        *) return 7 ;;
    esac
}
log() { :; }

test_case "empty and semantically invalid success both advance the same chain"
: > "$ATTEMPTS"
out=$(run_agent_sync_fallback_chain commandcode:primary 'plan it' 30 researcher tangle validate_protocol default)
count=$(wc -l < "$ATTEMPTS" | tr -d ' ')
roles=$(cut -d'|' -f2 "$ATTEMPTS" | sort -u)
phases=$(cut -d'|' -f3 "$ATTEMPTS" | sort -u)
if [[ "$out" == *"DECOMPOSITION:"* && "$count" -eq 3 && "$roles" == "researcher" && "$phases" == "tangle" ]]; then
    test_pass
else
    test_fail "semantic fallback failed: count=$count roles=$roles phases=$phases out=[$out]"
fi

test_case "process failure advances through the same chain"
: > "$ATTEMPTS"
out=$(run_agent_sync_fallback_chain commandcode:technical-fail 'plan it' 30 researcher tangle validate_protocol default)
first=$(sed -n '1p' "$ATTEMPTS" | cut -d'|' -f1)
second=$(sed -n '2p' "$ATTEMPTS" | cut -d'|' -f1)
if [[ "$first" == "commandcode:technical-fail" && "$second" == "codex:gpt-5.6-luna" && "$out" == *"DECOMPOSITION:"* ]]; then
    # Luna is semantically invalid, so Sol should ultimately satisfy the validator.
    [[ $(wc -l < "$ATTEMPTS") -eq 3 ]] && test_pass || test_fail "expected three attempts"
else
    test_fail "technical fallback did not use common chain"
fi

test_case "chain exhausts and fails closed when every candidate is unusable"
run_agent_sync() {
    printf '%s\n' "$1" >> "$ATTEMPTS"
    printf 'not-valid\n'
    return 0
}
: > "$ATTEMPTS"
rc=0
run_agent_sync_fallback_chain commandcode:primary 'plan it' 30 researcher tangle validate_protocol default >/dev/null || rc=$?
if [[ "$rc" -ne 0 ]] && grep -c 'claude:claude-opus-4.8' "$ATTEMPTS" >/dev/null; then test_pass; else test_fail "chain did not exhaust safely"; fi

test_case "runtime, empty, and semantic failures use one real decomposition fallback path"
if (
    : > "$ATTEMPTS"
    tangle_decomposition_output_usable() { validate_protocol "$1"; }
    octo_fallback_chain_agent_specs() {
        printf '%s\n' agy antigravity gemini codex:gpt-5.6-luna codex:gpt-5.6-sol
    }
    run_agent_sync() {
        local spec="$1" role="$4" phase="$5"
        printf '%s|%s|%s\n' "$spec" "$role" "$phase" >> "$ATTEMPTS"
        case "$spec" in
            commandcode:primary) return 42 ;;
            codex:gpt-5.5) printf '   \n' ;;
            agy) printf 'not a decomposition\n' ;;
            codex:gpt-5.6-luna) printf 'still not a decomposition\n' ;;
            codex:gpt-5.6-sol) printf 'DECISIONS:\n- ACCEPT\nDECOMPOSITION:\n1. [CODING] valid\n' ;;
            *) return 7 ;;
        esac
    }
    out=$(tangle_run_decomposition_fallbacks commandcode:primary codex:gpt-5.5 'plan it' 30)
    attempted_specs=$(cut -d'|' -f1 "$ATTEMPTS" | paste -sd, -)
    [[ "$out" == *"DECOMPOSITION:"* ]] && \
        [[ "$attempted_specs" == "commandcode:primary,codex:gpt-5.5,agy,codex:gpt-5.6-luna,codex:gpt-5.6-sol" ]]
); then
    test_pass
else
    test_fail "real fallback path did not handle all failure classes or deduplicate aliases"
fi

ALLOWLIST_LOG="$TMP_ROOT/allowlist.log"
run_agent_sync() {
    printf '%s\n' "$1" >> "$ATTEMPTS"
    case "$1" in
        codex|codex:*|codex-review|codex-review:*) return 1 ;;
        claude:claude-opus-4.8) printf 'DECISIONS:\n- ACCEPT\nDECOMPOSITION:\n1. [CODING] allowed\n' ;;
        *) printf 'DECISIONS:\n- ACCEPT\nDECOMPOSITION:\n1. [CODING] disallowed\n' ;;
    esac
}
log() { printf '%s %s\n' "$1" "$2" >> "$ALLOWLIST_LOG"; }

test_case "fallback chain never dispatches a candidate outside the provider allowlist"
: > "$ATTEMPTS"
: > "$ALLOWLIST_LOG"
out=$(OCTO_ALLOWED_PROVIDERS="codex claude" run_agent_sync_fallback_chain agy 'plan it' 30 researcher tangle validate_protocol default codex)
attempted=$(paste -sd, - < "$ATTEMPTS")
if [[ "$attempted" == "codex,codex:gpt-5.6-luna,codex:gpt-5.6-sol,claude:claude-opus-4.8" && \
      "$out" == *"[CODING] allowed"* ]] && \
   grep -q "skipping agy (not in the provider allowlist)" "$ALLOWLIST_LOG"; then
    test_pass
else
    test_fail "allowlist was bypassed: attempted=[$attempted] out=[$out] log=[$(cat "$ALLOWLIST_LOG")]"
fi

test_case "fallback chain fails closed without dispatch when the allowlist admits no candidate"
: > "$ATTEMPTS"
rc=0
out=$(OCTO_ALLOWED_PROVIDERS="perplexity" run_agent_sync_fallback_chain agy 'plan it' 30 researcher tangle validate_protocol default codex) || rc=$?
if [[ "$rc" -ne 0 && -z "$out" && ! -s "$ATTEMPTS" ]]; then
    test_pass
else
    test_fail "disallowed candidates dispatched: rc=$rc attempted=[$(paste -sd, - < "$ATTEMPTS")]"
fi

test_case "tangle decomposition skips a disallowed agy primary"
: > "$ATTEMPTS"
run_agent_sync() {
    printf '%s\n' "$1" >> "$ATTEMPTS"
    case "$1" in
        codex|codex:*|codex-review|codex-review:*) return 1 ;;
        *) printf '%s\n' '{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Fix","reads":[],"files":["scripts/lib/fallback-chain.sh"],"creates":[],"task":"Fix it"}]}' ;;
    esac
}
rc=0
out=$(OCTO_ALLOWED_PROVIDERS="codex claude" tangle_run_decomposition_fallbacks agy codex 'plan it' 0) || rc=$?
attempted=$(paste -sd, - < "$ATTEMPTS")
if [[ "$rc" -eq 0 && "$out" == "1. [CODING] Fix — Files: scripts/lib/fallback-chain.sh — Task: Fix it" && \
      ",$attempted," != *",agy,"* && "$attempted" == *"claude:claude-opus-4.8" ]]; then
    test_pass
else
    test_fail "decomposition dispatched outside the allowlist: rc=$rc attempted=[$attempted] out=[$out]"
fi

test_case "technical fallback availability honours the provider allowlist"
is_agent_available_v2() { return 0; }
chosen=$(OCTO_ALLOWED_PROVIDERS="claude" get_fallback_agent agy research 2>/dev/null || true)
if ! OCTO_ALLOWED_PROVIDERS="claude" octo_fallback_agent_available agy && \
   octo_fallback_agent_available agy && \
   [[ "$chosen" == "claude:claude-opus-4.8" ]]; then
    test_pass
else
    test_fail "availability ignored the allowlist: chosen=[$chosen]"
fi
is_agent_available_v2() { [[ "$1" == "claude" ]]; }

test_case "fallback dispatch fails closed when the allowlist helper is unavailable"
: > "$ATTEMPTS"
if (
    unset -f octo_provider_allowed
    export OCTO_ALLOWED_PROVIDERS=codex
    rc=0
    run_agent_sync_fallback_chain agy 'plan it' 30 researcher tangle validate_protocol default codex >/dev/null || rc=$?
    [[ "$rc" -ne 0 && ! -s "$ATTEMPTS" ]]
); then
    test_pass
else
    test_fail "fallback dispatched without the allowlist helper"
fi

test_case "standalone fallback preserves the distinct Claude SDK provider"
if (
    unset -f octo_agent_spec_provider
    export OCTO_ALLOWED_PROVIDERS=claude
    ! octo_fallback_spec_allowed claude-sdk && octo_fallback_spec_allowed claude
); then
    test_pass
else
    test_fail "standalone fallback admitted Claude SDK under a Claude-only allowlist"
fi

test_case "a semantic-invalid rejection logs the reason and saves the candidate only in debug mode"
if (
    REJECT_LOG="$TMP_ROOT/reject.log"
    export RESULTS_DIR="$TMP_ROOT/reject-results"
    : > "$REJECT_LOG"
    log() { printf '%s %s\n' "$1" "$2" >> "$REJECT_LOG"; }
    octo_fallback_chain_agent_specs() { printf '%s\n' claude:claude-opus-4.8; }
    rejected='{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Audit","reads":[],"files":[],"creates":[],"task":"Audit."},{"id":2,"kind":"coding","title":"Fix","reads":[],"files":[],"creates":[],"task":"Fix it"}]}'
    run_agent_sync() {
        case "$1" in
            codex:gpt-5.6-luna) printf '%s\n' "$rejected" ;;
            *) printf '%s\n' '{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Fix","reads":[],"files":["src/a.sh"],"creates":[],"task":"Fix it"}]}' ;;
        esac
    }
    reason="WARN Fallback chain 'default': codex:gpt-5.6-luna failed (semantic-invalid: Tangle decomposition JSON v1 rejected: subtask 2 is coding with no files or creates entry"
    OCTOPUS_DEBUG=false run_agent_sync_fallback_chain codex:gpt-5.6-luna 'plan it' 30 researcher tangle tangle_decomposition_output_usable default >/dev/null || exit 1
    [[ "$(cat "$REJECT_LOG")" == "$reason); trying next candidate" && ! -e "$RESULTS_DIR" ]] || exit 1
    : > "$REJECT_LOG"
    out=$(OCTOPUS_DEBUG=true run_agent_sync_fallback_chain codex:gpt-5.6-luna 'plan it' 30 researcher tangle tangle_decomposition_output_usable default)
    warn=$(grep '^WARN ' "$REJECT_LOG")
    saved=$(printf '%s\n' "$warn" | sed -nE 's/.*; output saved to ([^)]*)\).*/\1/p')
    printf '%s\n' 'accepted result fixture' > "$RESULTS_DIR/accepted.md"
    context=$(build_ink_delivery_context "")
    [[ "$out" == *'"src/a.sh"'* ]] && \
        [[ "$warn" == "$reason; output saved to "*"); trying next candidate" ]] && \
        [[ "$saved" == "$RESULTS_DIR"/.fallback-debug/fallback-rejected-*-codex_gpt-5.6-luna.md && -f "$saved" ]] && \
        [[ "$(cat "$saved")" == "$rejected" ]] && \
        [[ "$context" == *'accepted result fixture'* && "$context" != *"$rejected"* ]] && \
        [[ "$(stat -c %a "$saved" 2>/dev/null || stat -f %Lp "$saved")" == 600 ]]
); then
    test_pass
else
    test_fail "rejection reason or saved candidate missing: log=[$(cat "$TMP_ROOT/reject.log")]"
fi

test_case "a long rejection reason is bounded and the saved candidate is capped"
if (
    REJECT_LOG="$TMP_ROOT/reject-long.log"
    export RESULTS_DIR="$TMP_ROOT/reject-long-results"
    export OCTOPUS_AGENT_MAX_OUTPUT_BYTES=64
    export OCTOPUS_DEBUG=true
    : > "$REJECT_LOG"
    log() { printf '%s %s\n' "$1" "$2" >> "$REJECT_LOG"; }
    octo_fallback_chain_agent_specs() { :; }
    noisy_validator() { printf 'line one\n%s\n' "$(printf '%2000s' '' | tr ' ' x)" >&2; return 1; }
    run_agent_sync() { printf '%01048576d\n' 0; }
    rc=0
    run_agent_sync_fallback_chain codex:gpt-5.6-luna 'plan it' 30 researcher tangle noisy_validator default >/dev/null || rc=$?
    warn=$(grep '^WARN ' "$REJECT_LOG")
    detail=$(printf '%s\n' "$warn" | sed -nE 's/.*\(semantic-invalid: (.*); output saved to .*/\1/p')
    saved=$(printf '%s\n' "$warn" | sed -nE 's/.*; output saved to ([^)]*)\).*/\1/p')
    [[ "$rc" -ne 0 && "$(printf '%s\n' "$warn" | wc -l | tr -d ' ')" == 1 ]] && \
        [[ "$detail" == "line one xxx"*"..." && "${#detail}" -le 303 ]] && \
        [[ -f "$saved" && "$(cat "$saved")" == "$(printf '%064d' 0)" ]]
); then
    test_pass
else
    test_fail "unbounded rejection reason or candidate: log=[$(cat "$TMP_ROOT/reject-long.log")]"
fi

test_case "a failed debug write leaves no published or temporary rejection file"
if (
    RESULTS_DIR="$TMP_ROOT/reject-write-failure"
    head() { return 74; }
    ! octo_fallback_save_rejected_output codex rejected && \
        [[ -d "$RESULTS_DIR/.fallback-debug" && -z "$(ls -A "$RESULTS_DIR/.fallback-debug")" ]]
); then
    test_pass
else
    test_fail "rejection save succeeded or leaked a file after a failed write"
fi

test_case "TERM during validation removes its private stderr capture"
validator_tmp="$TMP_ROOT/interrupted-validator"
mkdir "$validator_tmp"
validator_rc=0
TMPDIR="$validator_tmp" "$BASH" -c '
    source "$1"
    interrupted_validator() {
        printf "partial validation diagnostic\n" >&2
        sh -c '\''kill -TERM "$PPID"; :'\''
        return 1
    }
    octo_fallback_output_usable rejected interrupted_validator
' bash "$PROJECT_ROOT/scripts/lib/fallback-chain.sh" >/dev/null 2>&1 || validator_rc=$?
if [[ "$validator_rc" != 143 ]]; then
    test_fail "interrupted validator returned $validator_rc instead of 143"
elif [[ -n "$(ls -A "$validator_tmp")" ]]; then
    test_fail "interrupted validator left its stderr capture behind"
else
    test_pass
fi

test_case "TERM before publishing a debug copy removes its staging file"
interrupted_results="$TMP_ROOT/interrupted-debug"
debug_rc=0
RESULTS_DIR="$interrupted_results" "$BASH" -c '
    source "$1"
    mv() {
        sh -c '\''kill -TERM "$PPID"; :'\''
        return 1
    }
    saved="$(octo_fallback_save_rejected_output codex rejected)"
' bash "$PROJECT_ROOT/scripts/lib/fallback-chain.sh" >/dev/null 2>&1 || debug_rc=$?
if [[ "$debug_rc" != 143 ]]; then
    test_fail "interrupted debug save returned $debug_rc instead of 143"
elif [[ ! -d "$interrupted_results/.fallback-debug" || -n "$(ls -A "$interrupted_results/.fallback-debug")" ]]; then
    test_fail "interrupted debug save left its staging file behind"
else
    test_pass
fi

test_case "accepted validator stderr and caller traps are preserved"
if (
    trap ':' HUP INT TERM
    trap 'true' EXIT
    trap -p > "$TMP_ROOT/caller-traps-before"
    accepted_validator() { printf 'suppressed\n'; printf 'accepted diagnostic\n\n' >&2; }
    octo_fallback_output_usable accepted accepted_validator > "$TMP_ROOT/validator-stdout" 2> "$TMP_ROOT/validator-stderr" &&
        [[ -z "$OCTO_FALLBACK_REJECTION" && ! -s "$TMP_ROOT/validator-stdout" ]] &&
        printf 'accepted diagnostic\n\n' | cmp -s - "$TMP_ROOT/validator-stderr" &&
        trap -p > "$TMP_ROOT/caller-traps-after" &&
        cmp -s "$TMP_ROOT/caller-traps-before" "$TMP_ROOT/caller-traps-after"
); then
    test_pass
else
    test_fail "validation changed caller traps or diagnostic output"
fi

test_case "an empty candidate is reported as empty and not saved"
if (
    REJECT_LOG="$TMP_ROOT/reject-empty.log"
    export RESULTS_DIR="$TMP_ROOT/reject-empty-results"
    export OCTOPUS_DEBUG=true
    : > "$REJECT_LOG"
    log() { printf '%s %s\n' "$1" "$2" >> "$REJECT_LOG"; }
    octo_fallback_chain_agent_specs() { :; }
    run_agent_sync() { printf '   \n'; }
    run_agent_sync_fallback_chain codex:gpt-5.6-luna 'plan it' 30 researcher tangle validate_protocol default >/dev/null || true
    grep -qxF "WARN Fallback chain 'default': codex:gpt-5.6-luna failed (semantic-invalid: empty output); trying next candidate" "$REJECT_LOG" && \
        [[ -z "$(ls -A "$RESULTS_DIR" 2>/dev/null)" ]]
); then
    test_pass
else
    test_fail "empty candidate misreported: log=[$(cat "$TMP_ROOT/reject-empty.log")]"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group configurable-fallback-chains "$group_status"

# Rtk detection
group_tag="$$.rtk-detection.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group rtk-detection || exit 1
set +uo pipefail
# Tests for RTK companion detection
# Validates: install-deps check, doctor skill mention, context-awareness tip, no hard dependency
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "RTK companion detection"


pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── install-deps.sh contains RTK check ──────────────────────────────────────

INSTALL_DEPS="$PROJECT_ROOT/scripts/install-deps.sh"

if [[ -f "$INSTALL_DEPS" ]]; then
    pass "install-deps.sh exists"
else
    fail "install-deps.sh exists" "not found"
fi

if grep -q 'has_cmd rtk\|command -v rtk' "$INSTALL_DEPS" 2>/dev/null; then
    pass "install-deps.sh checks for RTK"
else
    fail "install-deps.sh checks for RTK" "rtk detection not found"
fi

if grep -q 'rtk.*optional' "$INSTALL_DEPS" 2>/dev/null; then
    pass "install-deps.sh marks RTK as optional"
else
    fail "install-deps.sh marks RTK as optional" "missing optional label"
fi

if grep -q 'brew install rtk' "$INSTALL_DEPS" 2>/dev/null; then
    pass "install-deps.sh shows RTK install command"
else
    fail "install-deps.sh shows RTK install command" "missing install instructions"
fi

# ── skill-doctor.md mentions RTK ────────────────────────────────────────────

DOCTOR_CLAUDE="$(resolve_claude_skill_path "skill-doctor")"
DOCTOR_SKILL="$PROJECT_ROOT/skills/skill-doctor/SKILL.md"

if grep -qi 'RTK' "$DOCTOR_CLAUDE" 2>/dev/null; then
    pass "Doctor skill (.claude/skills) mentions RTK"
else
    fail "Doctor skill (.claude/skills) mentions RTK" "RTK not mentioned"
fi

if grep -qi 'RTK' "$DOCTOR_SKILL" 2>/dev/null; then
    pass "Doctor skill (skills/) mentions RTK"
else
    fail "Doctor skill (skills/) mentions RTK" "RTK not mentioned"
fi

if grep -q 'RTK token compression' "$DOCTOR_CLAUDE" 2>/dev/null; then
    pass "Doctor deps category lists RTK"
else
    fail "Doctor deps category lists RTK" "missing from deps category"
fi

if grep -q 'brew install rtk' "$DOCTOR_CLAUDE" 2>/dev/null; then
    pass "Doctor shows RTK install command"
else
    fail "Doctor shows RTK install command" "missing install instructions"
fi

# ── context-awareness.sh mentions RTK ───────────────────────────────────────

CTX_HOOK="$PROJECT_ROOT/hooks/context-awareness.sh"

if grep -q 'rtk' "$CTX_HOOK" 2>/dev/null; then
    pass "context-awareness.sh references RTK"
else
    fail "context-awareness.sh references RTK" "RTK not found"
fi

if grep -q 'command -v rtk' "$CTX_HOOK" 2>/dev/null; then
    pass "context-awareness.sh detects RTK presence"
else
    fail "context-awareness.sh detects RTK presence" "missing RTK detection"
fi

if grep -q 'WARNING.*RTK_TIP\|RTK_TIP.*WARNING\|SEVERITY.*WARNING.*rtk' "$CTX_HOOK" 2>/dev/null; then
    pass "RTK tip only shows at WARNING level"
else
    # Broader check: ensure RTK_TIP is gated on WARNING severity
    if grep -q 'SEVERITY.*WARNING' "$CTX_HOOK" 2>/dev/null && grep -q 'RTK_TIP' "$CTX_HOOK" 2>/dev/null; then
        pass "RTK tip only shows at WARNING level"
    else
        fail "RTK tip only shows at WARNING level" "not gated on WARNING"
    fi
fi

# ── No hard dependency on RTK ───────────────────────────────────────────────

ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"

if grep -qi 'rtk' "$ORCHESTRATE" 2>/dev/null; then
    fail "No hard RTK dependency in orchestrate.sh" "found rtk reference in orchestrate.sh"
else
    pass "No hard RTK dependency in orchestrate.sh"
fi

# Verify RTK is in warnings/optional, not in missing/required in install-deps
if grep -q 'missing.*rtk\|rtk.*required' "$INSTALL_DEPS" 2>/dev/null; then
    fail "RTK is not a required dependency" "found RTK in required deps"
else
    pass "RTK is not a required dependency"
fi

# ── Attribution check — no prohibited references ────────────────────────────

for f in "$INSTALL_DEPS" "$CTX_HOOK" "$DOCTOR_CLAUDE" "$DOCTOR_SKILL"; do
    fname=$(basename "$f")
    if grep -qi 'rtk-ai\|chopratejas\|headroom' "$f" 2>/dev/null; then
        fail "No prohibited attribution in $fname" "found prohibited reference"
    else
        pass "No prohibited attribution in $fname"
    fi
done
test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group rtk-detection "$group_status"

(( group_failures == 0 ))
