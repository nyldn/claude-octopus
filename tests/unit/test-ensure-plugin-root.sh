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

# Ensure plugin root
group_tag="$$.ensure-plugin-root.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group ensure-plugin-root || exit 1
set +uo pipefail
# Stable plugin entrypoint must advance to the version loaded by the host.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Stable plugin root follows the loaded version"

TEST_HOME="$(mktemp -d "${TMPDIR:-/tmp}/octo-plugin-root.XXXXXX")"
trap 'rm -rf "$TEST_HOME"' EXIT
OLD_ROOT="$TEST_HOME/cache/9.63.0"
NEW_ROOT="$TEST_HOME/cache/9.64.0"
mkdir -p "$OLD_ROOT/scripts" "$NEW_ROOT/scripts" "$TEST_HOME/.claude-octopus"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$OLD_ROOT/scripts/orchestrate.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$NEW_ROOT/scripts/orchestrate.sh"
chmod +x "$OLD_ROOT/scripts/orchestrate.sh" "$NEW_ROOT/scripts/orchestrate.sh"
ln -s "$OLD_ROOT" "$TEST_HOME/.claude-octopus/plugin"
NEW_ROOT_PHYSICAL="$(cd "$NEW_ROOT" && pwd -P)"

test_case "a valid but stale symlink advances to CLAUDE_PLUGIN_ROOT"
HOME="$TEST_HOME" CLAUDE_PLUGIN_ROOT="$NEW_ROOT" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$NEW_ROOT_PHYSICAL" ]]; then
    test_pass
else
    test_fail "stable root still resolves to ${resolved:-missing}; expected $NEW_ROOT_PHYSICAL"
fi

test_case "the refreshed stable entrypoint remains executable"
if [[ -x "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "refreshed stable root has no executable orchestrator"
fi

test_case "a checkout without CLAUDE_PLUGIN_ROOT does not take over a working link"
# check-providers.sh runs this helper on every provider check. From a
# development checkout the inferred root must not redirect other sessions.
rm -f "$TEST_HOME/.claude-octopus/plugin"
ln -s "$NEW_ROOT" "$TEST_HOME/.claude-octopus/plugin"
env -u CLAUDE_PLUGIN_ROOT "HOME=${TEST_HOME}" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$NEW_ROOT_PHYSICAL" ]]; then
    test_pass
else
    test_fail "inferred checkout root took over a working link: ${resolved:-missing}"
fi

test_case "a checkout without CLAUDE_PLUGIN_ROOT still repairs a missing link"
rm -f "$TEST_HOME/.claude-octopus/plugin"
env -u CLAUDE_PLUGIN_ROOT "HOME=${TEST_HOME}" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$PROJECT_ROOT" ]]; then
    test_pass
else
    test_fail "missing link resolved to ${resolved:-missing}; expected $PROJECT_ROOT"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group ensure-plugin-root "$group_status"

# Octo init symlink
group_tag="$$.octo-init-symlink.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group octo-init-symlink || exit 1
set +uo pipefail
# Existing .octo links must not redirect project initialization (#1304).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Project initialization symlink boundary"

sandbox="$(mktemp -d "$TEST_TMP_DIR/init-symlink.XXXXXX")"
initializer="${1:-$PROJECT_ROOT/scripts/octo-state.sh}"

snapshot() {
    python3 - "$1" <<'PY'
import hashlib
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
print(root.exists())
if root.exists():
    for path in sorted(root.rglob('*')):
        print(path.relative_to(root), path.stat().st_mode,
              hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else 'directory')
PY
}

run_initializer() (
    local caller="$1" checkout="$2"
    shift 2
    cd "$checkout" || return $?
    case "$caller" in
        cli) bash "$initializer" init_project "$@" ;;
        sourced) bash -c 'source "$1"; shift; init_project "$@"' _ "$initializer" "$@" ;;
        conditional) bash -c '
            source "$1"; shift
            if init_project "$@"; then
                exit 0
            else
                rc=$?
                printf "caller retained control\n"
                exit "$rc"
            fi
        ' _ "$initializer" "$@" ;;
    esac
)

for caller in cli sourced conditional; do
    for link in relative absolute; do
        for target_state in empty partial initialized dangling; do
            case_root="$sandbox/$caller-$link-$target_state"
            checkout="$case_root/project"
            destination="$case_root/external"
            mkdir -p "$checkout"
            if [[ "$target_state" != dangling ]]; then
                mkdir -p "$destination"
                if [[ "$target_state" == partial || "$target_state" == initialized ]]; then
                    printf 'Retain saved project content\n' > "$destination/PROJECT.md"
                fi
                if [[ "$target_state" == initialized ]]; then
                    printf 'Retain saved state\n' > "$destination/STATE.md"
                fi
            fi
            link_target="$destination"
            [[ "$link" != relative ]] || link_target='../external'
            ln -s "$link_target" "$checkout/.octo"
            before="$(snapshot "$destination")"

            for operation in actual preview; do
                set --
                [[ "$operation" != preview ]] || set -- --dry-run
                test_case "$caller $operation refuses $link link to $target_state target"
                rc=0
                output="$(run_initializer "$caller" "$checkout" "$@" 2>&1)" || rc=$?
                after="$(snapshot "$destination")"
                if [[ "$rc" -ne 0 && "$output" == *"symbolic link"* &&
                      "$after" == "$before" && -L "$checkout/.octo" &&
                      "$(readlink "$checkout/.octo")" == "$link_target" ]]; then
                    if [[ "$caller" != conditional || "$output" == *"caller retained control"* ]]; then
                        test_pass
                    else
                        test_fail "initializer exited the sourced caller: $output"
                    fi
                else
                    test_fail "rc=$rc; linked target changed or refusal missing: $output"
                fi
            done

            test_case "$caller $link $target_state can initialize after removing link"
            rm "$checkout/.octo"
            if (cd "$checkout" && bash "$initializer" init_project >/dev/null) &&
               [[ -f "$checkout/.octo/STATE.md" && ! -L "$checkout/.octo" &&
                  "$(snapshot "$destination")" == "$before" ]]; then
                test_pass
            else
                test_fail "retry failed or modified the old link destination"
            fi
        done
    done
done

test_case "ordinary initialized directory preserves saved state on retry"
printf 'Saved session\n' > "$checkout/.octo/STATE.md"
before="$(snapshot "$checkout/.octo")"
if (cd "$checkout" && bash "$initializer" init_project >/dev/null) &&
   [[ "$(snapshot "$checkout/.octo")" == "$before" ]]; then
    test_pass
else
    test_fail "repeat initialization changed saved state"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group octo-init-symlink "$group_status"

(( group_failures == 0 ))
