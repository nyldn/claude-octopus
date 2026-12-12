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

# Packaging integrity
group_tag="$$.packaging-integrity.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group packaging-integrity || exit 1
set +uo pipefail
# Validates all sourced scripts and required files exist in the package
# Regression test for issue #19 (missing metrics-tracker.sh)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Packaging Integrity (Regression: Issue #19)"

PACKAGING_FIXTURE_DIR=""
cleanup_packaging_fixture() {
    case "$PACKAGING_FIXTURE_DIR" in
        "$TEST_TMP_DIR"/npm-pack-*) rm -rf -- "$PACKAGING_FIXTURE_DIR" ;;
    esac
    PACKAGING_FIXTURE_DIR=""
}
trap cleanup_packaging_fixture EXIT

ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"

packaged_health_command() (
    local package_root="$1"
    local home="$2"
    local host="$3"
    local active_root="$4"
    shift 4
    cd "$home" || return 1

    case "$host" in
        claude)
            env -i HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" \
                TMPDIR="$home/tmp" PATH="$PATH" \
                OCTOPUS_HOST=claude CLAUDE_PLUGIN_ROOT="$active_root" \
                OCTOPUS_INSTALL_SCOPE=user "$package_root/bin/octopus" "$@"
            ;;
        codex)
            env -i HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" TMPDIR="$home/tmp" \
                CODEX_HOME="$home/.codex" PATH="$PATH" OCTOPUS_HOST=codex \
                CODEX_PLUGIN_ROOT="$active_root" OCTOPUS_INSTALL_SCOPE=user \
                "$package_root/bin/octopus" "$@"
            ;;
        *) return 2 ;;
    esac
)

packaged_home_snapshot() {
    local home="$1"
    {
        find "$home" -mindepth 1 -print 2>/dev/null
        find "$home" -mindepth 1 -exec ls -ldn {} \; 2>/dev/null
        find "$home" -type f -exec cksum {} \; 2>/dev/null
        find "$home" -type l -exec readlink {} \; 2>/dev/null
    } | LC_ALL=C sort | cksum
}

validate_extracted_lifecycle_contract() {
    local package_root="$1"
    local active_root
    local home="$PACKAGING_FIXTURE_DIR/health-home"
    local state="$home/.claude-octopus/install-state.json"
    local sentinel="$home/.claude-octopus/results/user-result.txt"
    local missing_root="$home/missing-active-root"
    local expected_version version show_json doctor_json missing_doctor_json repair_json
    local before after before_dry after_dry before_records after_records rc=0

    active_root="$(cd "$package_root" && pwd -P)" || return 1
    mkdir -p "$(dirname "$sentinel")" "$home/.claude" "$home/.codex" "$home/tmp" || return 1
    printf '%s\n' 'keep-user-result' > "$sentinel"
    expected_version="$(jq -r '.version' "$package_root/.claude-plugin/plugin.json")"
    if version="$(packaged_health_command "$package_root" "$home" claude \
        "$active_root" version 2>&1)"; then
        :
    else
        printf 'packaged version command failed\n'
        return 1
    fi
    if [[ "$version" != "$expected_version" ]]; then
        printf 'packaged version mismatch: expected %s, got %s\n' "$expected_version" "$version"
        return 1
    fi

    packaged_health_command "$package_root" "$home" claude "$active_root" \
        install-state record >/dev/null 2>&1 || return 1
    packaged_health_command "$package_root" "$home" codex "$active_root" \
        install-state record >/dev/null 2>&1 || return 1
    before_records="$(jq -c '.hosts | with_entries(.value |= del(.recorded_at))' "$state")"
    packaged_health_command "$package_root" "$home" claude "$active_root" \
        install-state record >/dev/null 2>&1 || return 1
    packaged_health_command "$package_root" "$home" codex "$active_root" \
        install-state record >/dev/null 2>&1 || return 1
    after_records="$(jq -c '.hosts | with_entries(.value |= del(.recorded_at))' "$state")"

    if [[ "$before_records" != "$after_records" ]] ||
       ! jq -e --arg root "$active_root" --arg version "$expected_version" '
        .schema == 2 and (.hosts | keys | sort) == ["claude","codex"] and
        .hosts.claude.plugin_root == $root and
        .hosts.codex.plugin_root == $root and
        .hosts.claude.plugin_version == $version and
        .hosts.codex.plugin_version == $version and
        .hosts.claude.install_scope == "user" and
        .hosts.codex.install_scope == "user"
    ' "$state" >/dev/null 2>&1; then
        printf 'repeated recording did not preserve exactly one record for each host\n'
        return 1
    fi
    if show_json="$(packaged_health_command "$package_root" "$home" codex \
        "$active_root" install-state show 2>/dev/null)"; then
        :
    else
        printf 'packaged install-state show failed\n'
        return 1
    fi
    if ! jq -e '.current == true and .recorded.host == "codex"' \
        <<<"$show_json" >/dev/null 2>&1; then
        printf 'repeated host record is not current\n'
        return 1
    fi

    if doctor_json="$(packaged_health_command "$package_root" "$home" claude \
        "$active_root" doctor installation --json 2>/dev/null)"; then
        :
    else
        printf 'packaged installation doctor failed for the candidate\n'
        return 1
    fi
    if ! jq -e '
        any(.results[]; .name == "install-state" and .status == "pass") and
        any(.results[]; .name == "stable-plugin-root" and .status == "warn")
    ' <<<"$doctor_json" >/dev/null 2>&1; then
        printf 'packaged installation doctor omitted lifecycle evidence\n'
        return 1
    fi

    before="$(cksum "$state")"
    if packaged_health_command "$package_root" "$home" claude "$missing_root" \
        install-state record >/dev/null 2>&1; then
        printf 'missing active root was recorded\n'
        return 1
    else
        rc=$?
    fi
    after="$(cksum "$state")"
    if [[ "$rc" -eq 0 || "$before" != "$after" ]]; then
        printf 'missing active root changed the saved host records\n'
        return 1
    fi
    rc=0
    if missing_doctor_json="$(packaged_health_command "$package_root" "$home" claude \
        "$missing_root" doctor installation --json 2>/dev/null)"; then
        rc=0
    else
        rc=$?
    fi
    if [[ "$rc" -eq 0 ]] || ! jq -e '
        any(.results[]; .category == "installation" and .status == "fail")
    ' <<<"$missing_doctor_json" >/dev/null 2>&1; then
        printf 'installation doctor did not reject a missing active root\n'
        return 1
    fi

    before_dry="$(packaged_home_snapshot "$home")"
    if repair_json="$(packaged_health_command "$package_root" "$home" claude \
        "$active_root" repair --dry-run --json 2>/dev/null)"; then
        :
    else
        printf 'packaged repair dry-run failed\n'
        return 1
    fi
    after_dry="$(packaged_home_snapshot "$home")"
    if [[ "$before_dry" != "$after_dry" || -e "$home/.claude-octopus/plugin" ]] ||
       ! jq -e '.mode == "dry-run" and .status == "missing" and .result == "ready"' \
           <<<"$repair_json" >/dev/null 2>&1; then
        printf 'repair dry-run changed isolated host state\n'
        return 1
    fi
    if [[ "$(cat "$sentinel" 2>/dev/null || true)" != "keep-user-result" ]]; then
        printf 'lifecycle health commands changed user data\n'
        return 1
    fi
}

test_public_publication_boundary() {
    test_case "public checkout excludes private development material"
    local output
    local boundary_home="$TEST_TMP_DIR/public-boundary-home"
    mkdir -p "$boundary_home/npm-cache" "$boundary_home/tmp"
    if output=$(env -i HOME="$boundary_home" TMPDIR="$boundary_home/tmp" PATH="$PATH" \
        NPM_CONFIG_CACHE="$boundary_home/npm-cache" NPM_CONFIG_USERCONFIG=/dev/null \
        bash "$PROJECT_ROOT/scripts/validate-no-hardcoded-paths.sh" 2>&1); then
        test_pass
    else
        test_fail "public publication boundary failed: $output"
        return 1
    fi
}

test_sourced_scripts_exist() {
    test_case "All scripts sourced by orchestrate.sh exist"

    if [[ ! -f "$ORCHESTRATE" ]]; then
        test_fail "orchestrate.sh not found"
        return 1
    fi

    local missing=0
    local script_dir
    script_dir=$(dirname "$ORCHESTRATE")

    # Extract all source statements from orchestrate.sh
    # Matches: source "${SCRIPT_DIR}/foo.sh" and source "$SCRIPT_DIR/foo.sh"
    while IFS= read -r line; do
        # Extract the filename from source "${SCRIPT_DIR}/filename.sh"
        local sourced_file
        sourced_file=$(echo "$line" | grep -oE 'source "\$\{?SCRIPT_DIR\}?/[^"]+' | sed 's|source "\${SCRIPT_DIR}/||;s|source "$SCRIPT_DIR/||')

        if [[ -n "$sourced_file" ]]; then
            local full_path="${script_dir}/${sourced_file}"
            if [[ ! -f "$full_path" ]]; then
                echo "  MISSING: ${sourced_file} (referenced in orchestrate.sh)"
                missing=$((missing + 1))
            fi
        fi
    done < <(grep '^source ' "$ORCHESTRATE" 2>/dev/null)

    if [[ $missing -eq 0 ]]; then
        test_pass
    else
        test_fail "$missing sourced script(s) missing from package"
        return 1
    fi
}

test_metrics_tracker_exists() {
    test_case "metrics-tracker.sh exists (regression: issue #19)"

    local expected="$PROJECT_ROOT/scripts/metrics-tracker.sh"

    if [[ -f "$expected" ]]; then
        test_pass
    else
        test_fail "metrics-tracker.sh missing - this was bug #19"
        return 1
    fi
}

test_state_manager_exists() {
    test_case "state-manager.sh exists"

    local expected="$PROJECT_ROOT/scripts/state-manager.sh"

    if [[ -f "$expected" ]]; then
        test_pass
    else
        test_fail "state-manager.sh missing from scripts/"
        return 1
    fi
}

test_hook_scripts_exist() {
    test_case "All hook scripts referenced in hooks/ are valid"

    local hooks_dir="$PROJECT_ROOT/hooks"

    if [[ ! -d "$hooks_dir" ]]; then
        test_skip "hooks/ directory not found"
        return 0
    fi

    local missing=0
    for hook in "$hooks_dir"/*.sh; do
        [[ ! -f "$hook" ]] && continue

        # Verify hook is valid bash
        if ! bash -n "$hook" 2>/dev/null; then
            echo "  INVALID SYNTAX: $(basename "$hook")"
            missing=$((missing + 1))
        fi

        # Verify hook is executable
        if [[ ! -x "$hook" ]]; then
            echo "  NOT EXECUTABLE: $(basename "$hook")"
            missing=$((missing + 1))
        fi
    done

    if [[ $missing -eq 0 ]]; then
        test_pass
    else
        test_fail "$missing hook script issue(s) found"
        return 1
    fi
}

test_orchestrate_can_source_deps() {
    test_case "orchestrate.sh can source all dependencies without error"

    if [[ ! -f "$ORCHESTRATE" ]]; then
        test_fail "orchestrate.sh not found"
        return 1
    fi

    # Extract source lines and verify each target file exists
    # Note: we check file existence rather than eval-sourcing because sourced
    # scripts may reference variables only set during orchestrate.sh runtime
    local result="OK"
    local script_dir
    script_dir=$(dirname "$ORCHESTRATE")
    while IFS= read -r line; do
        # Extract the path from 'source "$SCRIPT_DIR/lib/foo.sh" 2>/dev/null || true' etc.
        # Strip 'source ', quotes, and any trailing redirects/error handling
        local src_path
        src_path=$(echo "$line" | sed 's/^source //' | sed 's/"//g' | sed 's/ *2>.*//' | sed "s|\\\$SCRIPT_DIR|$script_dir|g" | sed "s|\${SCRIPT_DIR}|$script_dir|g")
        if [[ ! -f "$src_path" ]]; then
            result="FAIL: $line (resolved to $src_path)"
            break
        fi
    done < <(grep "^source " "$ORCHESTRATE" 2>/dev/null)

    if [[ "$result" == "OK" ]]; then
        test_pass
    else
        test_fail "Failed to source dependencies: $result"
        return 1
    fi
}

test_extracted_archive_contract() {
    test_case "npm archive contains every declared component and adapter entrypoint"
    local required_tool pack_json tarball extract_dir package_root result npm_error pack_source
    for required_tool in npm jq tar python3; do
        if ! command -v "$required_tool" >/dev/null 2>&1; then
            test_skip "$required_tool is required for npm archive validation"
            return 0
        fi
    done
    PACKAGING_FIXTURE_DIR="$TEST_TMP_DIR/npm-pack-${BASHPID:-$$}"
    if ! mkdir "$PACKAGING_FIXTURE_DIR"; then
        test_fail "unable to allocate package fixture"
        return 1
    fi
    npm_error="$PACKAGING_FIXTURE_DIR/npm-pack.stderr"
    extract_dir="$PACKAGING_FIXTURE_DIR/extracted"
    pack_source="$PACKAGING_FIXTURE_DIR/source"
    mkdir -p "$extract_dir" "$PACKAGING_FIXTURE_DIR/npm-home" "$PACKAGING_FIXTURE_DIR/npm-cache"
    # Exercise exclusion with an actual report, without touching local eval data.
    if ! python3 - "$PROJECT_ROOT" "$pack_source" <<'PYFIXTURE'
import json, shutil, sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
metadata = json.loads((source / 'package.json').read_text())
for relative in ['package.json', '.npmignore', '.gitignore', *metadata['files']]:
    original, copied = source / relative, target / relative
    if original.is_dir():
        shutil.copytree(original, copied, dirs_exist_ok=True, symlinks=True,
                        ignore=shutil.ignore_patterns('.git', 'node_modules'))
    elif original.is_file():
        copied.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(original, copied)
reports = target / 'evals/results'
reports.mkdir(parents=True, exist_ok=True)
(reports / 'private-report-fixture.json').write_text('{"private": true}\n')
PYFIXTURE
    then
        cleanup_packaging_fixture
        test_fail "unable to prepare isolated package source"
        return 1
    fi
    if ! pack_json=$(cd "$pack_source" && env -i \
        HOME="$PACKAGING_FIXTURE_DIR/npm-home" PATH="$PATH" \
        TMPDIR="$PACKAGING_FIXTURE_DIR/npm-home" \
        NPM_CONFIG_CACHE="$PACKAGING_FIXTURE_DIR/npm-cache" NPM_CONFIG_USERCONFIG=/dev/null \
        npm pack --ignore-scripts --json --pack-destination "$PACKAGING_FIXTURE_DIR" \
        2>"$npm_error"); then
        result="$(tr '\n' ' ' < "$npm_error")"
        cleanup_packaging_fixture
        test_fail "npm pack failed: ${result:-no diagnostics}"
        return 1
    fi
    tarball=$(printf '%s' "$pack_json" | jq -r '.[0].filename // empty' 2>/dev/null)
    if [[ -z "$tarball" || ! -f "$PACKAGING_FIXTURE_DIR/$tarball" ]] ||
       ! tar -xzf "$PACKAGING_FIXTURE_DIR/$tarball" -C "$extract_dir"; then
        cleanup_packaging_fixture
        test_fail "npm archive could not be extracted"
        return 1
    fi
    package_root="$extract_dir/package"
    local status=0
    if result=$(python3 - "$package_root" <<'PYTEST'
import json
import os
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
missing = []

def resolve(relative, kind="path"):
    relative = str(relative)
    if relative.startswith("./"):
        relative = relative[2:]
    candidate = (root / relative).resolve()
    try:
        candidate.relative_to(root)
    except ValueError:
        missing.append(f"escaping {kind}: {relative}")
        return None
    return candidate

claude = json.loads((root / ".claude-plugin/plugin.json").read_text())
for command in claude.get("commands", []):
    path = resolve(command, "Claude command")
    if path is not None and not path.is_file():
        missing.append(str(command))
    elif path is not None:
        for source in re.findall(r"\.claude/skills/[A-Za-z0-9_./-]+/SKILL\.md", path.read_text()):
            source_path = resolve(source, "command skill source")
            if source_path is not None and not source_path.is_file():
                missing.append(f"{command} loads missing {source}")
for skill in claude.get("skills", []):
    path = resolve(skill, "Claude skill")
    if path is not None and not (path / "SKILL.md").is_file():
        missing.append(f"{skill}/SKILL.md")
claude_hooks = claude.get("hooks")
if isinstance(claude_hooks, str):
    claude_hooks = [claude_hooks]
if not isinstance(claude_hooks, list) or not claude_hooks:
    missing.append(".claude-plugin/plugin.json:missing hooks registration")
else:
    for hook_path in claude_hooks:
        path = resolve(hook_path, "Claude hook manifest")
        if path is not None and not path.is_file():
            missing.append(hook_path)

for manifest_name in (".codex-plugin/plugin.json", ".cursor-plugin/plugin.json"):
    manifest = json.loads((root / manifest_name).read_text())
    if manifest_name == ".codex-plugin/plugin.json" and "hooks" in manifest:
        missing.append(".codex-plugin/plugin.json:unexpected bundled hooks")
    for field in ("skills", "agents", "commands"):
        relative = manifest.get(field)
        if isinstance(relative, str):
            path = resolve(relative, f"{manifest_name} {field}")
            if path is not None and not path.is_dir():
                missing.append(f"{manifest_name}:{field}:{relative}")

for adapter in ("mcp-server",):
    package = root / adapter / "package.json"
    if not package.is_file():
        missing.append(str(package.relative_to(root)))
        continue
    metadata = json.loads(package.read_text())
    entrypoint = root / adapter / metadata.get("main", "")
    if not entrypoint.is_file():
        missing.append(str(entrypoint.relative_to(root)))

for required in (
    "scripts/orchestrate.sh",
    "scripts/lib/claude-native.sh",
    "scripts/helpers/readiness-contract.py",
    "hooks/claude-hooks.json",
    "config/model-pricing.tsv",
    "THIRD_PARTY_NOTICES.md",
    "licenses/mattpocock-skills-MIT.txt",
    "skills/blocks/architecture-simplification.md",
    "skills/blocks/debug-feedback-loop.md",
    "skills/blocks/domain-modeling.md",
    "data/evals/workflow-skill-cases.json",
    "data/evals/workflow-test-consolidation.json",
    "docs/CLAUDE-NATIVE-INTEGRATION.md",
    "evals/refine-missing-input/prompt.md",
    "evals/refine-missing-input/graders/skill-fired.md",
    "evals/refine-missing-input/graders/requests-artifact.md",
    "evals/refine-missing-input/graders/no-fabricated-score.md",
    "evals/unrelated-request/prompt.md",
    "evals/unrelated-request/graders/no-skill.md",
    "evals/unrelated-request/graders/answer.md",
):
    path = root / required
    if not path.exists():
        missing.append(required)
if (root / "hooks/hooks.json").exists():
    missing.append("root hooks/hooks.json must not be packaged (Codex auto-discovers it)")
if (root / "evals/results").exists():
    missing.append("private native eval reports were included in package")
license_text = (root / "licenses/mattpocock-skills-MIT.txt").read_text()
notices_text = (root / "THIRD_PARTY_NOTICES.md").read_text()
if "Copyright (c) 2026 Matt Pocock" not in license_text or "Permission is hereby granted" not in license_text:
    missing.append("complete Matt Pocock MIT notice")
for adopted in ("codebase-design", "DEEPENING", "diagnosing-bugs", "domain-modeling", "wayfinder", "prototype", "wizard", "writing-great-skills", "triage", "to-tickets", "grilling"):
    if adopted not in notices_text:
        missing.append("attribution:" + adopted)
if not os.access(root / "scripts/orchestrate.sh", os.X_OK):
    missing.append("scripts/orchestrate.sh:not-executable")

print("\n".join(missing))
raise SystemExit(bool(missing))
PYTEST
    ); then
        status=0
    else
        status=$?
    fi
    if [[ "$status" -eq 0 ]]; then
        if result="$(validate_extracted_lifecycle_contract "$package_root")"; then
            status=0
        else
            status=$?
        fi
    fi
    cleanup_packaging_fixture
    if [[ "$status" -eq 0 ]]; then
        test_pass
    else
        test_fail "extracted archive contract failed: ${result:-no diagnostics}"
        return 1
    fi
}

# Keep archive validation reachable through unconditional smoke coverage.
test_metadata_fast_path_validates_archive() {
    test_case "every CI event runs extracted archive validation through smoke"
    local smoke_job
    smoke_job=$(sed -n '/^  smoke:/,/^  unit-focused:/p' "$PROJECT_ROOT/.github/workflows/test.yml")
    if grep -q 'make test-smoke' <<< "$smoke_job" &&
       ! grep -q '^    if:' <<< "$smoke_job"; then
        test_pass
    else
        test_fail "CI can skip package archive validation"
        return 1
    fi
}

# Require a pinned packaging checkout without persisted Git credentials.
test_package_integrity_checkout_is_hardened() {
    test_case "package integrity pins checkout and does not persist credentials"
    local workflow="$PROJECT_ROOT/.github/workflows/test.yml"
    local package_job package_checkout
    package_job=$(sed -n '/^  smoke:/,/^  unit-focused:/p' "$workflow")
    package_checkout=$(grep -A3 -F 'uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' <<< "$package_job" || true)
    if grep -Fq 'uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1' <<< "$package_job" &&
       grep -Fq 'persist-credentials: false' <<< "$package_checkout"; then
        test_pass
    else
        test_fail "package integrity checkout is mutable or persists credentials"
        return 1
    fi
}

# Run tests
test_public_publication_boundary
test_sourced_scripts_exist
test_metrics_tracker_exists
test_state_manager_exists
test_hook_scripts_exist
test_orchestrate_can_source_deps
test_extracted_archive_contract
test_metadata_fast_path_validates_archive
test_package_integrity_checkout_is_hardened

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group packaging-integrity "$group_status"

# Monolith guard
group_tag="$$.monolith-guard.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group monolith-guard || exit 1
set +uo pipefail
# Monolith guard — prevents orchestrate.sh from growing past its extraction target
# Added in Wave 1 of the decomposition plan (v9.3.0)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Monolith guard — prevents orchestrate.sh from growing past its extraction target"

ORCH="$SCRIPT_DIR/../../scripts/orchestrate.sh"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. Line count threshold ────────────────────────────────────────
MAX_LINES=3400
line_count=$(wc -l < "$ORCH" | tr -d ' ')

if [[ "$line_count" -le "$MAX_LINES" ]]; then
    pass "orchestrate.sh line count ($line_count <= $MAX_LINES)"
else
    fail "orchestrate.sh exceeds line limit" "$line_count lines (max $MAX_LINES)"
fi

# ── 2. Wave 1 lib files exist and are sourced ──────────────────────
for lib in utils.sh similarity.sh models.sh; do
    lib_path="$SCRIPT_DIR/../../scripts/lib/$lib"
    if [[ -f "$lib_path" ]]; then
        pass "lib/$lib exists"
    else
        fail "lib/$lib exists" "file not found"
    fi

    if grep -c "source.*lib/$lib" "$ORCH" >/dev/null 2>&1; then
        pass "lib/$lib sourced by orchestrate.sh"
    else
        fail "lib/$lib sourced by orchestrate.sh" "no source line found"
    fi
done

# ── 3. Extracted functions NOT duplicated in orchestrate.sh ─────────
for func in json_extract json_escape sanitize_external_content jaccard_similarity get_model_catalog; do
    count="$(grep -c "^${func}()" "$ORCH" 2>/dev/null)" || count=0
    if [[ "$count" -eq 0 ]]; then
        pass "$func not duplicated in orchestrate.sh"
    else
        fail "$func not duplicated" "found $count definition(s) still in orchestrate.sh"
    fi
done

# ── 4. Source guards present in lib files ───────────────────────────
for lib in utils.sh similarity.sh models.sh; do
    lib_path="$SCRIPT_DIR/../../scripts/lib/$lib"
    if grep -c '_LOADED.*return 0' "$lib_path" >/dev/null 2>&1; then
        pass "lib/$lib has source guard"
    else
        fail "lib/$lib has source guard" "no _LOADED guard found"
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
record_group monolith-guard "$group_status"

# Syntax
group_tag="$$.syntax.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group syntax || exit 1
set +uo pipefail
# Validates shell script syntax

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Syntax Validation"

test_orchestrate_syntax() {
    test_case "orchestrate.sh has valid syntax"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if [[ ! -f "$orchestrate" ]]; then
        test_fail "orchestrate.sh not found"
        return 1
    fi

    # Run bash syntax check
    if bash -n "$orchestrate" 2>/dev/null; then
        test_pass
    else
        test_fail "Syntax error in orchestrate.sh"
        return 1
    fi
}

test_main_skill_syntax() {
    test_case ".claude/skills/skill-parallel-agents has valid frontmatter"

    local main_skill="$PROJECT_ROOT/.claude/skills/skill-parallel-agents.md"
    if [[ ! -f "$main_skill" ]]; then
        main_skill="$PROJECT_ROOT/.claude/skills/skill-parallel-agents/SKILL.md"
    fi

    if [[ ! -f "$main_skill" ]]; then
        test_fail "skill-parallel-agents skill not found"
        return 1
    fi

    # Check frontmatter exists
    if head -n 1 "$main_skill" | grep -q "^---$"; then
        test_pass
    else
        test_fail "No frontmatter found in skill-parallel-agents"
        return 1
    fi
}

test_helper_scripts_syntax() {
    test_case "All test helper scripts have valid syntax"

    local helpers_dir="$SCRIPT_DIR/../helpers"
    local failed=0

    for script in "$helpers_dir"/*.sh; do
        if [[ -f "$script" ]]; then
            if ! bash -n "$script" 2>/dev/null; then
                echo "  Syntax error in: $(basename "$script")"
                failed=1
            fi
        fi
    done

    if [[ $failed -eq 0 ]]; then
        test_pass
    else
        test_fail "One or more helper scripts have syntax errors"
        return 1
    fi
}

test_executable_permissions() {
    test_case "orchestrate.sh is executable"

    local orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"

    if [[ -x "$orchestrate" ]]; then
        test_pass
    else
        test_fail "orchestrate.sh is not executable"
        return 1
    fi
}

# One authoritative syntax sweep over the shipped scripts.
#
# Previously only orchestrate.sh and tests/helpers/*.sh were checked here, so
# scripts/lib/*.sh and scripts/helpers/*.sh had no syntax gate in CI at all.
# Seven unit suites had each grown their own `workflows.sh has valid bash
# syntax` case to compensate, and the only comprehensive sweeps lived in the
# tests/ root files that no CI gate runs (#741). That is the worst of both:
# the same file checked seven times, and 95 others not checked at all.
test_shipped_scripts_syntax() {
    test_case "All shipped scripts have valid bash syntax"

    local failed=0 checked=0 script
    for script in "$PROJECT_ROOT"/scripts/lib/*.sh "$PROJECT_ROOT"/scripts/helpers/*.sh; do
        [[ -f "$script" ]] || continue
        checked=$((checked + 1))
        if ! bash -n "$script" 2>/dev/null; then
            echo "  Syntax error in: ${script#"$PROJECT_ROOT"/}"
            failed=1
        fi
    done

    # Guards a vacuous pass: if the globs stop matching, every file would be
    # skipped and this would report success having checked nothing.
    if [[ "$checked" -lt 50 ]]; then
        test_fail "only ${checked} scripts matched — the glob is wrong, so this assertion proves nothing"
        return 1
    fi

    if [[ $failed -eq 0 ]]; then
        test_pass
    else
        test_fail "One or more shipped scripts have syntax errors"
        return 1
    fi
}

# Run tests
test_orchestrate_syntax
test_main_skill_syntax
test_helper_scripts_syntax
test_shipped_scripts_syntax
test_executable_permissions

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group syntax "$group_status"

(( group_failures == 0 ))
