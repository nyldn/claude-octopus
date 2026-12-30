#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
_C4_HELPER_DIR="$SCRIPT_DIR"

# Sourced by the consolidated feature and Tangle suites. Keep worker setup and
# shutdown here so each suite follows the same process ownership rules.
prepare_group() {
    local group_tmp variable
    group_tmp="$(mktemp -d "$1/g.XXXXXX")" || return 1
    unset CDPATH WORKSPACE_DIR CLAUDE_OCTOPUS_WORKSPACE CLAUDE_PLUGIN_DATA OCTOPUS_WORKFLOW_STATE_DIR \
        GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
        GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
    while IFS= read -r variable; do
        case "$variable" in
            CLAUDE_*SESSION*|CODEX_*|XDG_*|*_API_KEY|*_AUTH_TOKEN|GH_TOKEN|GITHUB_TOKEN|COPILOT_GITHUB_TOKEN)
                unset "$variable"
                ;;
        esac
    done < <(compgen -A export)
    export HOME="$group_tmp/home" TMPDIR="$group_tmp/tmp" TEST_TMP_DIR="$group_tmp/test"
    export OCTOPUS_SKIP_PROVIDER_PROBES=true PYTHONDONTWRITEBYTECODE=1
    mkdir -p -- "$HOME" "$TMPDIR" "$TEST_TMP_DIR"
}

stop_group() {
    local status=0
    if [[ -n "$group_tag" ]]; then
        python3 -I -B - "$group_pid" "$group_tag" "$$" "$_C4_HELPER_DIR/../fixtures/provider_parity/run.py" "$group_id_file" <<'PY' || status=$?
import errno
import os
import runpy
import signal
import subprocess
import sys
import time

worker, tag, wrapper, parity_script, id_file = sys.argv[1:]
worker = int(worker or 0)
wrapper = int(wrapper)
entry = b"OCTO_GROUP_TAG=" + os.fsencode(tag)
linux = sys.platform.startswith("linux")
known = {}
leader_pid = 0
leader_start = None
leader_reused = False

if id_file and os.path.isfile(id_file):
    try:
        with open(id_file, "rb") as stream:
            lines = stream.read().splitlines()
        if len(lines) >= 2 and lines[0].isdigit():
            leader_pid = int(lines[0])
            leader_start = lines[1] if linux else lines[1].decode("utf-8", "surrogateescape")
    except OSError:
        pass


def linux_process(pid):
    with open(f"/proc/{pid}/stat", "rb") as stream:
        fields = stream.read().rsplit(b")", 1)[1].split()
    return int(fields[1]), int(fields[3]), fields[0].decode("ascii"), fields[19]


if not linux:
    import ctypes

    parse_environment = runpy.run_path(parity_script)["procargs2_env"]
    sysctl = ctypes.CDLL(None, use_errno=True).sysctl
    argmax = ctypes.c_int()
    size = ctypes.c_size_t(ctypes.sizeof(argmax))
    mib = (ctypes.c_int * 2)(1, 8)  # CTL_KERN, KERN_ARGMAX
    if sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        raise OSError(ctypes.get_errno(), "KERN_ARGMAX")
    buffer = ctypes.create_string_buffer(argmax.value)


def tagged(pid):
    if linux:
        try:
            with open(f"/proc/{pid}/environ", "rb") as stream:
                return entry in stream.read().split(b"\0")
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            return False
    size = ctypes.c_size_t(len(buffer))
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if sysctl(mib, 3, buffer, ctypes.byref(size), None, 0) != 0:
        return False
    return entry in parse_environment(buffer.raw[:size.value])


def snapshot():
    global leader_reused
    if linux:
        processes = {}
        scan_ok = True
        my_uid = os.getuid()
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                processes[pid] = linux_process(pid)
            except (FileNotFoundError, ProcessLookupError):
                continue
            except PermissionError:
                try:
                    if os.stat(f"/proc/{pid}").st_uid != my_uid:
                        if leader_pid and pid == leader_pid:
                            leader_reused = True
                            scan_ok = False
                        continue
                except OSError:
                    pass
                scan_ok = False
            except OSError as exc:
                if exc.errno in (errno.ENOENT, errno.ESRCH):
                    continue
                scan_ok = False
        return processes, scan_ok
    rows = subprocess.check_output(
        ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat=", "-o", "lstart="],
        text=True,
    )
    processes = {}
    for row in rows.splitlines():
        pid_s, parent_s, status, started = row.split(None, 3)
        pid_i = int(pid_s)
        try:
            sid_i = os.getsid(pid_i)
        except OSError:
            sid_i = -1
        processes[pid_i] = (int(parent_s), sid_i, status, started.strip())
    return processes, True


def owned_processes():
    global leader_reused
    processes, scan_ok = snapshot()
    if leader_pid and leader_pid in processes:
        if processes[leader_pid][3] != leader_start:
            leader_reused = True
    owned = set()
    for pid, (parent, sid, status, started) in processes.items():
        if pid == os.getpid() or status.startswith("Z"):
            continue
        is_direct_worker = worker and pid == worker and parent == wrapper
        is_known = known.get(pid) == started
        is_session_member = (
            not leader_reused
            and leader_pid > 0
            and (
                sid == leader_pid
                or (pid == leader_pid and started == leader_start)
            )
        )
        if is_direct_worker or is_known or is_session_member or tagged(pid):
            owned.add(pid)
    # Close over the tree so children that deliberately clear their environment
    # are owned too. Keep their identities for later scans after reparenting.
    children = {}
    for pid, (parent, _, _, _) in processes.items():
        children.setdefault(parent, []).append(pid)
    pending = list(owned)
    while pending:
        for pid in children.get(pending.pop(), ()):
            if pid not in owned and not processes[pid][2].startswith("Z"):
                owned.add(pid)
                pending.append(pid)
    known.update((pid, processes[pid][3]) for pid in owned)
    return {pid: processes[pid][2] for pid in owned}, scan_ok


def send(pid, sig):
    try:
        if linux:
            if linux_process(pid)[3] != known[pid]:
                return
        else:
            row = subprocess.check_output(
                ["/bin/ps", "-o", "lstart=", "-p", str(pid)],
                stderr=subprocess.DEVNULL, text=True,
            ).strip()
            if not row or row != known[pid]:
                return
        os.kill(pid, sig)
    except (FileNotFoundError, ProcessLookupError, subprocess.CalledProcessError, OSError):
        pass


def running(pids):
    if not pids:
        return False
    try:
        rows = subprocess.check_output(
            ["/bin/ps", "-o", "pid=", "-o", "stat=", "-p", ",".join(map(str, pids))],
            stderr=subprocess.DEVNULL, text=True,
        )
        return any(not row.split()[1].startswith("Z") for row in rows.splitlines())
    except (OSError, subprocess.CalledProcessError):
        for pid in pids:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                continue
            return True
        return False


if worker:
    initial_owned, _ = owned_processes()
    for pid in initial_owned:
        send(pid, signal.SIGTERM)
    grace = time.monotonic() + 0.3
    while time.monotonic() < grace and running(known):
        time.sleep(0.02)

# Stop the tree before killing it so a worker cannot fork between the scan and
# the kill. Rescan for new children, including tagged processes adopted by PID 1.
deadline = time.monotonic() + 5
scan_failed = False
while True:
    owned, scan_ok = owned_processes()
    if not scan_ok:
        scan_failed = True
    if not owned:
        break
    while any(not status.startswith(("T", "t")) for status in owned.values()):
        for pid in owned:
            send(pid, signal.SIGSTOP)
        if time.monotonic() >= deadline:
            # Best-effort kill pass over all revalidated owned processes so
            # already-stopped siblings are not left suspended on timeout.
            final_owned, _ = owned_processes()
            for pid in final_owned:
                send(pid, signal.SIGKILL)
            sys.exit("Could not stop the test group")
        time.sleep(0.01)
        owned, scan_ok = owned_processes()
        if not scan_ok:
            scan_failed = True
    for pid in owned:
        send(pid, signal.SIGKILL)
    if time.monotonic() >= deadline:
        sys.exit("Test group processes survived cleanup")
    time.sleep(0.01)
if scan_failed:
    sys.exit("Incomplete process scan during test group cleanup")
PY
    fi
    # A failed process scan can leave the worker running. Keep the group
    # identity available to retry cleanup and report the failure without waiting.
    if [[ "$status" -ne 0 ]]; then
        return "$status"
    fi
    if [[ -n "$group_pid" ]]; then
        wait "$group_pid" 2>/dev/null || :
    fi
    group_pid=""
    [[ -n "$group_id_file" ]] && rm -f -- "$group_id_file" 2>/dev/null || :
    group_id_file=""
    group_tag=""
}

cleanup_suite() {
    trap '' INT TERM HUP
    local status=0
    stop_group || status=$?
    if [[ -n "$suite_tmp" ]]; then
        chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
        rm -rf -- "$suite_tmp" || status=$?
    fi
    return "$status"
}

interrupt_suite() {
    local sig=$1
    trap '' INT TERM HUP
    # A trap can fire after the background launch but before assignment from $!.
    if [[ -z "$group_pid" ]]; then
        group_pid="$(jobs -p)"
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
    exit "$((128 + $(kill -l "$sig")))"
}

run_group() {
    local name=$1 group_status cleanup_status
    shift
    group_tag="$$.$name.$RANDOM.$(date +%s)"
    group_id_file="$suite_tmp/.group-id.$name.$$.$RANDOM"
    rm -f -- "$group_id_file"
    set +e
    (
        export OCTO_GROUP_TAG="$group_tag"
        unset BASH_ENV
        # Restore signals ignored by asynchronous Bash commands or Python,
        # start a dedicated session for ownership of env-cleared descendants,
        # and publish the verified (pid, start_token) identity before exec.
        exec python3 -I -B - "$BASH" "$suite_file" "$name" "$suite_tmp" "$group_id_file" "$@" <<'PY'
import os
import signal
import subprocess
import sys

for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGQUIT, signal.SIGTERM, signal.SIGPIPE):
    signal.signal(sig, signal.SIG_DFL)
os.setsid()
bash, suite, name, root, id_file, *args = sys.argv[1:]
pid = os.getpid()
if sys.platform.startswith("linux"):
    with open(f"/proc/{pid}/stat", "rb") as stream:
        start_token = stream.read().rsplit(b")", 1)[1].split()[19]
    payload = f"{pid}\n".encode("ascii") + start_token + b"\n"
else:
    start_token = subprocess.check_output(
        ["/bin/ps", "-o", "lstart=", "-p", str(pid)], text=True
    ).strip()
    if not start_token:
        sys.exit("Unable to capture leader start time")
    payload = f"{pid}\n{start_token}\n".encode("utf-8", "surrogateescape")
tmp_id = f"{id_file}.tmp"
with open(tmp_id, "wb") as stream:
    stream.write(payload)
os.replace(tmp_id, id_file)
os.execv(bash, [bash, suite, "--c4-group", name, root, *args])
PY
    ) &
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    cleanup_status=$?
    set -e

    if [[ "$group_status" -eq 130 ]]; then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if [[ "$cleanup_status" -ne 0 ]]; then
        printf 'Group %s exited %s (cleanup %s)\n' "$name" "$group_status" "$cleanup_status" >&2
        suite_status=1
        group_cleanup_failed=1
        return 0
    fi
    if [[ "$group_status" -ne 0 ]]; then
        printf 'Group %s exited %s (cleanup %s)\n' "$name" "$group_status" "$cleanup_status" >&2
        suite_status=1
    fi
}

run_groups() {
    local groups=$1 name suite_tmp_base _suite_dir_logical _pending_sig="" _candidate_tmp="" _mk_attempt=0
    local -a names
    shift
    IFS=' ' read -r -a names <<< "${groups//$'\n'/ }"
    _suite_dir_logical="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -L)" || exit 1
    suite_file="$_suite_dir_logical/${0##*/}"
    suite_status=0
    group_cleanup_failed=0
    suite_tmp=""
    group_pid=""
    group_tag=""
    group_id_file=""
    set +m

    suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$suite_tmp_base" || exit 1
    suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
    trap '_pending_sig=INT' INT
    trap '_pending_sig=TERM' TERM
    trap '_pending_sig=HUP' HUP
    trap cleanup_suite EXIT
    while :; do
        _mk_attempt=$((_mk_attempt + 1))
        _candidate_tmp="$suite_tmp_base/octo-suite.$$.${RANDOM}.${_mk_attempt}"
        if ( umask 077 && mkdir -- "$_candidate_tmp" ) 2>/dev/null; then
            suite_tmp="$_candidate_tmp"
            break
        fi
        if [[ "$_mk_attempt" -ge 100 ]]; then
            exit 1
        fi
    done
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    if [[ -n "$_pending_sig" ]]; then
        interrupt_suite "$_pending_sig"
    fi

    for name in "${names[@]}"; do
        run_group "$name" "$@"
        set --
        if [[ "$group_cleanup_failed" -ne 0 ]]; then
            break
        fi
    done
    cleanup_suite || suite_status=1
    trap - EXIT
    exit "$suite_status"
}

# Other suites source the shared wrapper above.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    return
fi

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'flow-state-api
        phase-context-slots
        phase-output-registry' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
flow-state-api)
# Exercise the real state commands used by workflow skills.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "workflow state API"
STATE="$PROJECT_ROOT/scripts/octo-state.sh"
mkdir -p "$TEST_TMP_DIR/project"
cd "$TEST_TMP_DIR/project"
"$STATE" init_project >/dev/null

test_case "workflow state rejects failed, empty, partial, or malformed project hashes before selecting a namespace"
if (
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/workflow-namespace"
    unset OCTOPUS_WORKFLOW_STATE_DIR
    shared="$CLAUDE_PLUGIN_DATA/projects"
    truncated_id='abc123'
    mkdir -p "$shared/partial" "$shared/$truncated_id" || exit 1
    printf '%s\n' '{"context":{"define":"preserved"}}' > "$shared/state.json" || exit 1
    cp "$shared/state.json" "$shared/partial/state.json" || exit 1
    cp "$shared/state.json" "$shared/$truncated_id/state.json" || exit 1
    cp "$shared/state.json" "$TEST_TMP_DIR/namespace-before.json" || exit 1

    sha256sum() {
        cat >/dev/null || return 1
        case "$OCTO_TEST_HASH_MODE" in
            failed) return 23 ;;
            empty) return 0 ;;
            partial) printf 'partial  -\n'; return 23 ;;
            truncated) printf '%s  -\n' "$truncated_id" ;;
            malformed) printf 'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz  -\n' ;;
        esac
    }
    export truncated_id
    export -f sha256sum
    for OCTO_TEST_HASH_MODE in failed empty partial truncated malformed; do
        export OCTO_TEST_HASH_MODE
        if "$BASH" "$manager" update_context define wrong > "$TEST_TMP_DIR/namespace.out" 2> "$TEST_TMP_DIR/namespace.err" ||
           [[ -s "$TEST_TMP_DIR/namespace.out" ]] ||
           ! grep -Fq 'Cannot identify the project for workflow state.' "$TEST_TMP_DIR/namespace.err" ||
           ! cmp -s "$shared/state.json" "$TEST_TMP_DIR/namespace-before.json" ||
           ! cmp -s "$shared/partial/state.json" "$TEST_TMP_DIR/namespace-before.json" ||
           ! cmp -s "$shared/$truncated_id/state.json" "$TEST_TMP_DIR/namespace-before.json" ||
           [[ -e "$shared/state.json.backup" || -e "$shared/partial/state.json.backup" ||
              -e "$shared/$truncated_id/state.json.backup" ]]; then
            exit 1
        fi
    done

    explicit="$TEST_TMP_DIR/explicit-state"
    [[ "$(OCTOPUS_WORKFLOW_STATE_DIR="$explicit" "$BASH" "$manager" state_path)" == "$explicit/state.json" ]] || exit 1
    # shellcheck source=/dev/null
    OCTOPUS_WORKFLOW_STATE_DIR="$explicit" source "$manager" || exit 1
    unset OCTOPUS_WORKFLOW_STATE_DIR
    # shellcheck source=/dev/null
    if source "$manager"; then
        exit 1
    fi
    [[ -z "${STATE_DIR:-}${STATE_FILE:-}${BACKUP_FILE:-}" ]]
); then test_pass; else test_fail "a bad project hash selected workflow state or overrode an explicit directory"; fi

test_case "an invalid project hash preserves corrupt state at an explicit directory"
if (
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/explicit-corrupt-state"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    printf '{corrupt state\n' > "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" || exit 1
    sha256sum() { cat >/dev/null && printf 'abc123  -\n'; }
    export -f sha256sum
    if "$BASH" "$manager" init_state > "$TEST_TMP_DIR/explicit-corrupt.out" 2> "$TEST_TMP_DIR/explicit-corrupt.err"; then
        exit 1
    fi
    grep -Fxq '{corrupt state' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" &&
        grep -Fxq 'ERROR: Cannot identify the project for workflow state.' "$TEST_TMP_DIR/explicit-corrupt.err" &&
        [[ ! -s "$TEST_TMP_DIR/explicit-corrupt.out" ]] &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.corrupt.*' -print)" ]]
); then test_pass; else test_fail "invalid recovery identity moved the original corrupt state"; fi

test_case "the fallback checksum requires both a checksum and byte count"
if (
    export CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/checksum-namespace"
    unset OCTOPUS_WORKFLOW_STATE_DIR
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    fallback_bin="$TEST_TMP_DIR/checksum-bin"
    mkdir -p "$fallback_bin" || exit 1
    cksum() {
        IFS= read -r -d '' _ || true
        printf '%s\n' "$OCTO_TEST_CHECKSUM"
    }
    export -f cksum
    for OCTO_TEST_CHECKSUM in '' '123' '123 invalid' $'123 45\n678 90'; do
        export OCTO_TEST_CHECKSUM
        if PATH="$fallback_bin" "$BASH" "$manager" state_path > "$TEST_TMP_DIR/checksum.out" 2> "$TEST_TMP_DIR/checksum.err" ||
           [[ -s "$TEST_TMP_DIR/checksum.out" ]] ||
           ! grep -Fq 'Cannot identify the project for workflow state.' "$TEST_TMP_DIR/checksum.err"; then
            exit 1
        fi
    done
    OCTO_TEST_CHECKSUM='123 45'
    [[ "$(PATH="$fallback_bin" "$BASH" "$manager" state_path)" == "$CLAUDE_PLUGIN_DATA/projects/123-45/state.json" ]]
); then test_pass; else test_fail "workflow state accepted an incomplete checksum or changed a valid fallback path"; fi

test_case "the orchestrator hashes only the project selected for workflow state"
if (
    export HOME="$TEST_TMP_DIR/orchestrator-namespace-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_SKIP_PROVIDER_PROBES=true
    mock_command claude '
        if [[ "${1:-}" == --version ]]; then
            printf "2.1.280 (fixture)\n"
        else
            touch "$HOME/unexpected-provider-call"
            exit 99
        fi
    ' || exit 1
    unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT
    shared="$CLAUDE_PLUGIN_DATA/projects/state.json"
    mkdir -p "$HOME/target" "$(dirname "$shared")" || exit 1
    printf '%s\n' '{"context":{"define":"preserved"}}' > "$shared" || exit 1
    cp "$shared" "$HOME/before.json" || exit 1
    export OCTO_TEST_PROJECT
    OCTO_TEST_PROJECT="$(cd "$HOME/target" && pwd -P)" || exit 1

    sha256sum() {
        local identity
        identity=$(cat) || return 1
        if [[ "$identity" == *"|$OCTO_TEST_FAIL_PROJECT" ]]; then
            printf '%s\n' "${identity##*|}" > "$HOME/hash-failure"
            return 23
        fi
        printf '%064x  -\n' 1
    }
    export -f sha256sum
    orchestrate="$PROJECT_ROOT/scripts/orchestrate.sh"
    export OCTO_TEST_FAIL_PROJECT="$OCTO_TEST_PROJECT"
    # This command reaches workflow state setup without needing a provider.
    if "$BASH" "$orchestrate" --dry-run --dir "$HOME/target" init-workflow --help \
        > "$HOME/status.out" 2> "$HOME/status.err"; then
        exit 1
    fi
    grep -Fq 'Cannot identify the project for workflow state.' "$HOME/status.err" &&
        grep -Fxq "$OCTO_TEST_PROJECT" "$HOME/hash-failure" &&
        cmp -s "$shared" "$HOME/before.json" && [[ ! -e "$shared.backup" ]] || exit 1

    rm "$HOME/hash-failure" || exit 1
    OCTO_TEST_FAIL_PROJECT="$(pwd -P)" || exit 1
    expected_id="$(printf '%064x' 1)"
    "$BASH" "$orchestrate" --dry-run --dir "$HOME/target" init-workflow --help > "$HOME/status.out" 2> "$HOME/status.err" &&
        [[ ! -e "$HOME/hash-failure" ]] &&
        jq -e --arg id "$expected_id" '.project_id == $id' \
            "$CLAUDE_PLUGIN_DATA/projects/$expected_id/state.json" >/dev/null || exit 1

    if "$BASH" "$orchestrate" status --run missing-run --json > "$HOME/status.out" 2> "$HOME/status.err"; then
        exit 1
    fi
    [[ ! -e "$HOME/hash-failure" ]] &&
        [[ ! -e "$HOME/unexpected-provider-call" ]] &&
        ! grep -Fq 'Cannot identify the project for workflow state.' "$HOME/status.err"
); then test_pass; else test_fail "the orchestrator hashed the wrong project before using workflow state"; fi

test_case "doctor checks the selected state path without attempting recovery"
if (
    orch="$PROJECT_ROOT/scripts/orchestrate.sh"
    export HOME="$TEST_TMP_DIR/doctor-state-path"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data" OCTOPUS_WORKFLOW_STATE_DIR="$HOME/state"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    printf '{broken}\n' > "$saved" || exit 1
    cp "$saved" "$HOME/before.json" || exit 1
    for entry in direct flagged; do
        args=("$orch")
        if [[ "$entry" == flagged ]]; then args+=(--dry-run); fi
        if "$BASH" "${args[@]}" doctor state --json > "$HOME/doctor.json" 2> "$HOME/doctor.err" ||
           ! jq -e 'any(.results[]; .name == "state-json" and .status == "fail")' "$HOME/doctor.json" >/dev/null ||
           ! cmp -s "$saved" "$HOME/before.json" ||
           [[ -n "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.corrupt.*' -print)" ]]; then
            exit 1
        fi
    done
); then test_pass; else test_fail "doctor skipped the selected state file or attempted recovery"; fi

test_case "doctor checks workflow state in the same workspace as its other diagnostics"
if (
    export HOME="$TEST_TMP_DIR/doctor-alternate-workspace"
    export WORKSPACE_DIR="$HOME/workspace"
    unset CLAUDE_PLUGIN_DATA CLAUDE_OCTOPUS_WORKSPACE OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT STATE_FILE
    saved="$(CLAUDE_PLUGIN_DATA="$WORKSPACE_DIR" bash "$PROJECT_ROOT/scripts/state-manager.sh" state_path)" || exit 1
    mkdir -p "$(dirname "$saved")" || exit 1
    printf '{broken}\n' > "$saved" || exit 1
    cp "$saved" "$HOME/before.json" || exit 1
    if bash "$PROJECT_ROOT/scripts/orchestrate.sh" doctor state --json > "$HOME/doctor.json" 2> "$HOME/doctor.err"; then
        exit 1
    fi
    jq -e --arg workspace "$WORKSPACE_DIR" --arg saved "$saved" '
        any(.results[]; .name == "workspace-writable" and .status == "pass" and .detail == $workspace)
        and any(.results[]; .name == "state-json" and .status == "fail" and (.detail | startswith($saved)))
    ' "$HOME/doctor.json" >/dev/null &&
        cmp -s "$saved" "$HOME/before.json" &&
        [[ -z "$(find "$WORKSPACE_DIR" -name 'state.json.corrupt.*' -print)" ]]
); then test_pass; else test_fail "doctor used different workspaces for diagnostics or modified corrupt state"; fi

test_case "both Doctor entry points honor the selected project directory"
if (
    orch="$PROJECT_ROOT/scripts/orchestrate.sh"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export HOME="$TEST_TMP_DIR/doctor-selected-project"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    unset OCTOPUS_STATE_PROJECT_ROOT OCTOPUS_WORKFLOW_STATE_DIR STATE_FILE
    mkdir -p "$HOME/selected" "$HOME/other" || exit 1
    saved="$(OCTOPUS_STATE_PROJECT_ROOT="$HOME/selected" "$BASH" "$manager" state_path)" || exit 1
    mkdir -p "$(dirname "$saved")" || exit 1
    printf '{broken}\n' > "$saved" || exit 1
    cp "$saved" "$HOME/before.json" || exit 1
    cd "$PROJECT_ROOT" || exit 1

    for project_source in explicit host; do
        if [[ "$project_source" == explicit ]]; then
            export OCTOPUS_PROJECT_DIR="$HOME/selected" CLAUDE_PROJECT_DIR="$HOME/other"
        else
            unset OCTOPUS_PROJECT_DIR
            export CLAUDE_PROJECT_DIR="$HOME/selected"
        fi
        for entry in direct flagged; do
            args=("$orch")
            if [[ "$entry" == flagged ]]; then args+=(--dry-run); fi
            if "$BASH" "${args[@]}" doctor state --json > "$HOME/doctor.json" 2> "$HOME/doctor.err" ||
               ! jq -e --arg saved "$saved" '
                   any(.results[]; .name == "state-json" and .status == "fail" and (.detail | startswith($saved)))
               ' "$HOME/doctor.json" >/dev/null; then
                exit 1
            fi
        done
    done
    cmp -s "$saved" "$HOME/before.json" &&
        [[ -z "$(find "$CLAUDE_PLUGIN_DATA" -name 'state.json.corrupt.*' -print)" ]]
); then test_pass; else test_fail "Doctor ignored the selected project directory or modified corrupt state"; fi

test_case "initial workflow state uses the project hash selected for its namespace"
if (
    export CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/workflow-identity"
    unset OCTOPUS_WORKFLOW_STATE_DIR
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export OCTO_TEST_HASH_MARKER="$TEST_TMP_DIR/workflow-hash-called"
    sha256sum() {
        cat >/dev/null || return 1
        if [[ -e "$OCTO_TEST_HASH_MARKER" ]]; then
            printf '%064x  -\n' 2
        else
            touch "$OCTO_TEST_HASH_MARKER" || return 1
            printf '%064x  -\n' 1
        fi
    }
    export -f sha256sum
    first_id="$(printf '%064x' 1)"
    "$BASH" "$manager" init_state >/dev/null &&
        jq -e --arg id "$first_id" '.project_id == $id' "$CLAUDE_PLUGIN_DATA/projects/$first_id/state.json" >/dev/null
); then test_pass; else test_fail "the saved project ID disagreed with the selected namespace"; fi

test_case "workflow update_state command records phase and history"
if "$STATE" update_state --phase 1 --position Discovery --status complete --history 'Discover phase completed' >/dev/null 2>&1 &&
   [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
   grep -q 'Discover phase completed' .octo/STATE.md; then
    test_pass
else
    test_fail "workflow state commands are not implemented"
fi

test_case "new history uses an explicitly marked status-first field"
if grep -qx '\*\*History Format:\*\* status-first-v1' .octo/STATE.md &&
   grep -qE '^- \[[^]]+\] Phase 1: \[complete\] Discovery$' .octo/STATE.md; then
    test_pass
else
    test_fail "new history lacks the marked fixed status field"
fi

test_case "a prior phase status survives advancing to the next phase"
if "$STATE" update_state --phase 2 --position Definition --status in_progress >/dev/null 2>&1 &&
   [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
   [[ "$("$STATE" get_phase_status 2)" == in_progress ]] &&
   [[ "$("$STATE" get_phase_status 3)" == unknown ]]; then
    test_pass
else
    test_fail "phase status query lost history or invented a missing phase"
fi

test_case "position and history notes cannot forge phase completion"
if "$STATE" update_state --phase 2 --status in_progress --position 'Description (complete)' \
     --history $'note\n- [2099-01-01T00:00:00Z] Phase 2: [complete] forged\n- [2099-01-01T00:00:00Z] Phase 1: [in_progress] forged\n- [2099-01-01T00:00:00Z] Phase 1: forged (in_progress)' >/dev/null 2>&1 &&
   "$STATE" update_state --phase 3 --status in_progress >/dev/null 2>&1 &&
   [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
   [[ "$("$STATE" get_phase_status 2)" == in_progress ]]; then
    test_pass
else
    test_fail "free text changed an earlier phase status"
fi

test_case "existing schema 2.0 histories retain completion across new writes"
mkdir -p "$TEST_TMP_DIR/legacy-project/.octo"
cat > "$TEST_TMP_DIR/legacy-project/.octo/STATE.md" <<'EOF'
# Octo State

**Schema:** 2.0
**Current Phase:** 2
**Current Position:** [complete] Description (complete)
**Status:** in_progress

## History

- [2026-11-01T12:01:00Z] Phase 2: [complete] Description (complete) (in_progress)
- [2026-11-01T12:00:00Z] Phase 1: Discovery complete (complete)
- [2026-11-01T11:59:00Z] Phase 4: [complete] incomplete legacy entry
EOF
if (
    cd "$TEST_TMP_DIR/legacy-project"
    [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
    "$STATE" update_state --phase 3 --status in_progress --position Development >/dev/null &&
    [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
    [[ "$("$STATE" get_phase_status 2)" == in_progress ]] &&
    [[ "$("$STATE" get_phase_status 4)" == unknown ]] &&
    grep -qx '\*\*History Format:\*\* status-first-v1' .octo/STATE.md &&
    grep -qE '^- \[[^]]+\] Phase 1: \[complete\] Discovery complete$' .octo/STATE.md
); then test_pass; else test_fail "existing history lost status or free text forged completion"; fi

test_case "missing option values fail without changing state"
cp .octo/STATE.md "$TEST_TMP_DIR/state-before"
rc=0
"$STATE" update_state --phase >"$TEST_TMP_DIR/missing-value.out" 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]] && cmp -s .octo/STATE.md "$TEST_TMP_DIR/state-before"; then test_pass; else test_fail "invalid state update changed the file"; fi

test_case "explicit empty phase or status is rejected before writing"
empty_rejected=true
for option in --phase --status; do
    rc=0
    "$STATE" update_state "$option" '' >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -eq 0 ]] || ! cmp -s .octo/STATE.md "$TEST_TMP_DIR/state-before"; then empty_rejected=false; fi
done
if [[ "$empty_rejected" == true ]]; then test_pass; else test_fail "empty state field was silently accepted"; fi

test_case "roadmap import preserves existing phase plans and is replaceable"
printf '\n## Existing phase plan\nKeep this plan.\n' >> .octo/ROADMAP.md
printf '# Requirements\n\nFirst synthesis.\n' > "$TEST_TMP_DIR/synthesis.md"
if "$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/synthesis.md" >/dev/null 2>&1; then
    printf '# Requirements\n\nRevised synthesis.\n' > "$TEST_TMP_DIR/synthesis.md"
    "$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/synthesis.md" >/dev/null
    if grep -q 'Keep this plan.' .octo/ROADMAP.md && grep -q 'Revised synthesis.' .octo/ROADMAP.md &&
       ! grep -q 'First synthesis.' .octo/ROADMAP.md; then test_pass; else test_fail "roadmap import destroyed plans or duplicated old content"; fi
else
    test_fail "roadmap import is unavailable"
fi

test_case "roadmap import preserves the existing file permissions"
chmod 640 .octo/ROADMAP.md
if "$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/synthesis.md" >/dev/null 2>&1 &&
   python3 -I -B - <<'PY_MODE'
import os
assert os.stat(".octo/ROADMAP.md").st_mode & 0o7777 == 0o640
PY_MODE
then
    test_pass
else
    test_fail "roadmap import changed its existing permissions"
fi

test_case "unreadable roadmap input leaves the roadmap unchanged"
cp .octo/ROADMAP.md "$TEST_TMP_DIR/roadmap-before"
rc=0
"$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/missing.md" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]] && cmp -s .octo/ROADMAP.md "$TEST_TMP_DIR/roadmap-before"; then test_pass; else test_fail "failed roadmap import changed the plan"; fi

test_case "roadmap import rejects a file symlink without changing the link or its target"
if (
    mkdir -p "$TEST_TMP_DIR/symlink-project"
    cd "$TEST_TMP_DIR/symlink-project"
    "$STATE" init_project >/dev/null
    mv .octo/ROADMAP.md "$TEST_TMP_DIR/roadmap-target.md"
    cp "$TEST_TMP_DIR/roadmap-target.md" "$TEST_TMP_DIR/roadmap-target-before.md"
    ln -s "$TEST_TMP_DIR/roadmap-target.md" .octo/ROADMAP.md
    rc=0
    "$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/synthesis.md" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 && -L .octo/ROADMAP.md ]] &&
        cmp -s "$TEST_TMP_DIR/roadmap-target.md" "$TEST_TMP_DIR/roadmap-target-before.md"
); then test_pass; else test_fail "roadmap import replaced a symlink or changed its target"; fi

test_case "initialization preserves issues and lessons when STATE.md is absent"
printf 'Keep existing issues.\n' > .octo/ISSUES.md
printf 'Keep existing lessons.\n' > .octo/LESSONS.md
rm .octo/STATE.md
"$STATE" init_project >/dev/null
if grep -qx 'Keep existing issues.' .octo/ISSUES.md && grep -qx 'Keep existing lessons.' .octo/LESSONS.md; then
    test_pass
else
    test_fail "initialization overwrote existing project records"
fi

test_case "malformed roadmap markers fail without changing the plan"
printf '\n<!-- octopus:definition-synthesis:start -->\nunfinished\n' >> .octo/ROADMAP.md
cp .octo/ROADMAP.md "$TEST_TMP_DIR/malformed-roadmap"
rc=0
"$STATE" update_roadmap --from-synthesis "$TEST_TMP_DIR/synthesis.md" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]] && cmp -s .octo/ROADMAP.md "$TEST_TMP_DIR/malformed-roadmap"; then test_pass; else test_fail "malformed roadmap was overwritten"; fi

test_case "Discover replaces its phase summary without changing the project vision"
read_claude_skill_contract flow-discover > "$TEST_TMP_DIR/discover-contract.md"
python3 -I -B - "$TEST_TMP_DIR/discover-contract.md" "$STATE" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import re
import sys
text = Path(sys.argv[1]).read_text()
for name, title in (("pre", "Pre-Discovery: Optional Project Persistence"), ("post", "Post-Discovery: State Update")):
    section = text.split("## " + title, 1)[1].split("\n## ", 1)[0]
    block = re.search(r"```bash\n(.*?)\n```", section, re.S).group(1)
    block = block.replace('"${HOME}/.claude-octopus/plugin/scripts/octo-state.sh"', '"' + sys.argv[2] + '"')
    block = block.replace('"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/octo-state.sh"', '"' + sys.argv[2] + '"')
    block = block.replace('"${OCTO_ROOT:?}/scripts/octo-state.sh"', '"' + sys.argv[2] + '"')
    Path(sys.argv[3], name + ".sh").write_text(block)
PY
DISCOVERY_FIXTURE_HOME="$TEST_TMP_DIR/discovery-home"
DISCOVERY_SYNTHESIS_FILE="$DISCOVERY_FIXTURE_HOME/.claude-octopus/results/probe-synthesis-discovery-lifecycle.md"
mkdir -p "$(dirname "$DISCOVERY_SYNTHESIS_FILE")"
mkdir -p "$TEST_TMP_DIR/discover-project"
if (
    cd "$TEST_TMP_DIR/discover-project"
    # Each lifecycle fixture owns its environment in this subshell.
    # shellcheck disable=SC2030
    export OCTOPUS_PROJECT_PERSISTENCE=true OCTO_ROOT="$PROJECT_ROOT" RUN_ID=discovery-lifecycle
    # shellcheck disable=SC2030
    export HOME="$DISCOVERY_FIXTURE_HOME" CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/discovery-host"
    export SYNTHESIS_FILE="$DISCOVERY_SYNTHESIS_FILE"
    unset OCTOPUS_STATE_PROJECT_ROOT OCTOPUS_WORKFLOW_STATE_DIR
    HANDOFF_STATE_FILE=$("$PROJECT_ROOT/scripts/state-manager.sh" state_path)
    python3 "$PROJECT_ROOT/scripts/helpers/discovery-handoff.py" begin "$HANDOFF_STATE_FILE" "$RUN_ID"
    "$STATE" init_project >/dev/null
    printf '# Project\n\n## Vision\n\nKeep the original goals.\n\n## Requirements\n\nKeep these requirements.\n' > .octo/PROJECT.md
    cp .octo/PROJECT.md "$TEST_TMP_DIR/discovery-project-before.md"
    printf '# Research\n\n## Key Findings\n\nFirst discovery.\n\n## Sources\n\nOld source.\n' > "$SYNTHESIS_FILE"
    bash "$TEST_TMP_DIR/pre.sh" >/dev/null &&
    bash "$TEST_TMP_DIR/post.sh" >/dev/null &&
    [[ "$("$STATE" get_phase_status 1)" == complete ]] &&
    cmp -s .octo/PROJECT.md "$TEST_TMP_DIR/discovery-project-before.md" &&
    cmp -s .octo/phases/phase-1-summary.md "$SYNTHESIS_FILE" &&
    printf '# Research\n\n## Key Findings\n\nLatest discovery.\n\n## Sources\n\nNew source.\n' > "$SYNTHESIS_FILE" &&
    python3 "$PROJECT_ROOT/scripts/helpers/discovery-handoff.py" begin "$HANDOFF_STATE_FILE" "$RUN_ID" &&
    bash "$TEST_TMP_DIR/pre.sh" >/dev/null &&
    bash "$TEST_TMP_DIR/post.sh" >/dev/null &&
    cmp -s .octo/PROJECT.md "$TEST_TMP_DIR/discovery-project-before.md" &&
    cmp -s .octo/phases/phase-1-summary.md "$SYNTHESIS_FILE" &&
    "$STATE" get_context_tier execution | grep -c 'Latest discovery.' >/dev/null
); then test_pass; else test_fail "discovery overwrote project goals, retained old findings, or lost its summary"; fi

test_case "a failed discovery copy preserves the previous summary and leaves the phase incomplete"
mkdir -p "$TEST_TMP_DIR/copy-fail-bin"
cat > "$TEST_TMP_DIR/copy-fail-bin/cp" <<'EOF'
#!/usr/bin/env bash
printf 'partial copy\n' > "$2"
exit 42
EOF
chmod +x "$TEST_TMP_DIR/copy-fail-bin/cp"
if (
    cd "$TEST_TMP_DIR/discover-project"
    # Set a fresh fixture environment; no export from the earlier subshell is used.
    # shellcheck disable=SC2031
    export OCTO_ROOT="$PROJECT_ROOT" RUN_ID=discovery-lifecycle
    # shellcheck disable=SC2031
    export HOME="$DISCOVERY_FIXTURE_HOME" CLAUDE_PLUGIN_DATA="$TEST_TMP_DIR/discovery-host"
    unset OCTOPUS_STATE_PROJECT_ROOT OCTOPUS_WORKFLOW_STATE_DIR
    HANDOFF_STATE_FILE=$("$PROJECT_ROOT/scripts/state-manager.sh" state_path)
    python3 "$PROJECT_ROOT/scripts/helpers/discovery-handoff.py" begin "$HANDOFF_STATE_FILE" "$RUN_ID"
    cp .octo/phases/phase-1-summary.md "$TEST_TMP_DIR/discovery-summary-before.md"
    env OCTOPUS_PROJECT_PERSISTENCE=true SYNTHESIS_FILE="$DISCOVERY_SYNTHESIS_FILE" \
        bash "$TEST_TMP_DIR/pre.sh" >/dev/null || exit 1
    rc=0
    env PATH="$TEST_TMP_DIR/copy-fail-bin:$PATH" OCTOPUS_PROJECT_PERSISTENCE=true \
        SYNTHESIS_FILE="$DISCOVERY_SYNTHESIS_FILE" \
        bash "$TEST_TMP_DIR/post.sh" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 && "$("$STATE" get_phase_status 1)" == in_progress ]] &&
    cmp -s .octo/PROJECT.md "$TEST_TMP_DIR/discovery-project-before.md" &&
    cmp -s .octo/phases/phase-1-summary.md "$TEST_TMP_DIR/discovery-summary-before.md" &&
    [[ -z "$(find .octo/phases -name 'phase-1-summary.md.tmp.*' -print)" ]]
); then test_pass; else test_fail "failed discovery persistence changed prior artifacts or recorded completion"; fi

test_case "TERM to the public CLI PID cancels roadmap publication and cleans its temporary file"
if python3 -I -B - "$STATE" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import os
import shutil
import signal
import subprocess
import sys
import time
state, base = sys.argv[1], Path(sys.argv[2])
project, shim = base / 'public-signal-project', base / 'interrupt-bin'
project.mkdir(); shim.mkdir()
subprocess.run([state, 'init_project'], cwd=project, stdout=subprocess.DEVNULL, check=True)
roadmap = project / '.octo/ROADMAP.md'
before = roadmap.read_bytes()
ready, release = base / 'awk-ready', base / 'awk-release'
awk = shim / 'awk'
awk.write_text('#!/bin/sh\n: > "$OCTO_TEST_AWK_READY"\n'
               'while [ ! -f "$OCTO_TEST_AWK_RELEASE" ]; do /bin/sleep 0.02; done\n'
               'exec "$OCTO_TEST_REAL_AWK" "$@"\n')
awk.chmod(0o755)
env = dict(os.environ, PATH=str(shim) + os.pathsep + os.environ['PATH'],
           OCTO_TEST_AWK_READY=str(ready), OCTO_TEST_AWK_RELEASE=str(release),
           OCTO_TEST_REAL_AWK=shutil.which('awk'))
process = subprocess.Popen([state, 'update_roadmap', '--from-synthesis', str(base / 'synthesis.md')],
                           cwd=project, env=env, start_new_session=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    deadline = time.monotonic() + 10
    while not ready.exists():
        if process.poll() is not None or time.monotonic() >= deadline:
            raise AssertionError('roadmap import did not reach the controlled read')
        time.sleep(0.02)
    process.terminate()
    release.touch()
    output, errors = process.communicate(timeout=10)
    problems = []
    if process.returncode != 143: problems.append('exit=' + str(process.returncode))
    if roadmap.read_bytes() != before: problems.append('roadmap changed after public-PID cancellation')
    if list((project / '.octo').glob('ROADMAP.md.tmp.*')): problems.append('temporary file remained')
    assert not problems, (problems, output, errors)
finally:
    release.touch()
    try: os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError: pass
    process.wait(timeout=5)
PY
then test_pass; else test_fail "public-PID cancellation failed to preserve the roadmap"; fi


test_case "Markdown state export preserves the previous report when saved JSON is invalid"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-state"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" write_state_md && [[ ! -e "$report" ]] || exit 1

    "$manager" init_state >/dev/null &&
    "$manager" set_current_workflow develop 3 >/dev/null &&
    "$manager" write_state_md &&
    grep -Fxq -- '- **Workflow:** develop' "$report" &&
    grep -Fxq -- '- **Phase:** 3' "$report" || exit 1
    cp "$report" "$TEST_TMP_DIR/state-report-before"

    failures=0
    for invalid in $'{"current_workflow":"first"}\n{"current_workflow":"second"}' \
        '{"current_workflow":"new","legacy":NaN}' $'{"current_workflow":"\377"}' \
        '{"current_workflow":"unterminated'; do
        printf '%s\n' "$invalid" > "$saved"
        cp "$saved" "$TEST_TMP_DIR/state-json-before"
        if "$manager" write_state_md > "$TEST_TMP_DIR/state-export-stdout" 2> "$TEST_TMP_DIR/state-export-stderr" ||
           [[ -s "$TEST_TMP_DIR/state-export-stdout" ]] ||
           ! grep -Fq 'State file is corrupted' "$TEST_TMP_DIR/state-export-stderr" ||
           ! cmp -s "$TEST_TMP_DIR/state-report-before" "$report" ||
           ! cmp -s "$TEST_TMP_DIR/state-json-before" "$saved"; then
            printf 'Markdown export did not preserve saved state and report for %q\n' "$invalid"
            failures=$((failures + 1))
        fi
    done
    [[ "$failures" -eq 0 ]]
); then test_pass; else test_fail "invalid saved data reached the state report"; fi

test_case "Markdown export preserves literal backslashes and subsequent phase context"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-context"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    context=$'Path: C:\\new\\team\\cache\nLiteral escapes: \\n \\t \\x41'
    "$manager" init_state >/dev/null &&
        "$manager" update_context discover "$context" >/dev/null &&
        "$manager" update_context define 'Definition on the next phase' >/dev/null &&
        "$manager" write_state_md &&
        grep -Fxq 'Path: C:\new\team\cache' "$report" &&
        grep -Fxq 'Literal escapes: \n \t \x41' "$report" &&
        grep -Fxq '### DEFINE' "$report" &&
        grep -Fxq 'Definition on the next phase' "$report"
); then test_pass; else test_fail "Markdown export reinterpreted saved phase context"; fi

test_case "Conditional Markdown export preserves the previous report when required fields cannot render"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-render-failure"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR"
    printf '{"metrics":"invalid"}\n' > "$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    printf 'Previous report\n' > "$TEST_TMP_DIR/previous-render.md"
    cp "$TEST_TMP_DIR/previous-render.md" "$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"

    rc=0
    bash -c '
        source "$1"
        if write_state_md; then exit 0; else exit $?; fi
    ' test "$PROJECT_ROOT/scripts/state-manager.sh" > "$TEST_TMP_DIR/render.out" 2> "$TEST_TMP_DIR/render.err" || rc=$?

    [[ "$rc" -ne 0 && ! -s "$TEST_TMP_DIR/render.out" ]] &&
        grep -Fq 'phases_completed' "$TEST_TMP_DIR/render.err" &&
        cmp -s "$TEST_TMP_DIR/previous-render.md" "$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
); then test_pass; else test_fail "a failed render replaced the previous report"; fi

test_case "Markdown export preserves the previous report when a saved section cannot render"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-section-failure"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null && "$manager" write_state_md || exit 1
    cp "$report" "$TEST_TMP_DIR/report-before-section-failure" || exit 1

    for invalid in '{"metrics":{"provider_usage":[]}}' \
        '{"decisions":{"unexpected":{}}}' \
        '{"decisions":[{"decision":"partial output"},"invalid"]}' \
        '{"decisions":[null]}' '{"blockers":[null]}' \
        '{"blockers":"invalid"}' '{"context":false}' \
        '{"context":{"discover":"valid text","define":false}}' \
        '{"context":{"discover":"valid text","define":72}}' \
        '{"context":{"discover":"valid text","define":["legacy"]}}' \
        '{"context":{"discover":"valid text","define":{"note":"legacy"}}}'; do
        printf '%s\n' "$invalid" > "$saved" || exit 1
        if "$manager" write_state_md > "$TEST_TMP_DIR/section.out" 2> "$TEST_TMP_DIR/section.err" ||
           [[ -s "$TEST_TMP_DIR/section.out" || ! -s "$TEST_TMP_DIR/section.err" ]] ||
           ! cmp -s "$TEST_TMP_DIR/report-before-section-failure" "$report" ||
           [[ "$(cat "$saved")" != "$invalid" ]]; then
            printf 'Could not preserve the report after a section render error for %s\n' "$invalid"
            exit 1
        fi
    done
); then test_pass; else test_fail "a failed section render replaced the previous report"; fi

test_case "Markdown export preserves the previous report when a provider count is invalid"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-provider-counts"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    printf '%s\n' '{"metrics":{"provider_usage":{"codex":0,"custom":12}}}' > "$saved" || exit 1
    "$manager" write_state_md &&
        grep -Fxq -- '- **codex:** 0 calls' "$report" &&
        grep -Fxq -- '- **custom:** 12 calls' "$report" &&
        cp "$report" "$TEST_TMP_DIR/report-before-provider-error" || exit 1

    failed=0
    for count in '"12"' 'false' 'null' '[]' '{}' '-1' '1.5' '1e9999'; do
        printf '{"metrics":{"provider_usage":{"codex":0,"custom":%s}}}\n' "$count" > "$saved" || exit 1
        cp "$saved" "$TEST_TMP_DIR/json-before-provider-error" || exit 1
        cp "$TEST_TMP_DIR/report-before-provider-error" "$report" || exit 1
        if "$manager" write_state_md > "$TEST_TMP_DIR/provider.out" 2> "$TEST_TMP_DIR/provider.err" ||
           [[ -s "$TEST_TMP_DIR/provider.out" ]] ||
           ! grep -Fq 'Expected a non-negative integer provider call count' "$TEST_TMP_DIR/provider.err" ||
           ! cmp -s "$TEST_TMP_DIR/report-before-provider-error" "$report" ||
           ! cmp -s "$TEST_TMP_DIR/json-before-provider-error" "$saved"; then
            printf 'Could not preserve the report with provider count %s\n' "$count"
            failed=1
        fi
    done
    exit "$failed"
); then test_pass; else test_fail "an invalid provider count replaced the previous report"; fi

test_case "Markdown export still accepts missing and null sections in legacy state"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-legacy-sections"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    printf '%s\n' '{"current_workflow":"develop","context":null,"blockers":null}' \
        > "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" || exit 1
    "$manager" write_state_md &&
        grep -Fxq -- '- **Workflow:** develop' "$report" &&
        grep -Fxq 'None tracked.' "$report" &&
        grep -Fxq 'None yet.' "$report" &&
        grep -Fxq 'None.' "$report" &&
        grep -Fxq 'No context captured yet.' "$report"
); then test_pass; else test_fail "Markdown export rejected legacy state or lost its defaults"; fi

test_case "Markdown export preserves the previous report when its clock fails"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-clock-failure"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null || exit 1
    printf 'Previous report\n' > "$report" || exit 1
    cp "$report" "$TEST_TMP_DIR/report-before-clock-failure" || exit 1

    if bash -c '
        source "$1"
        date() { printf "Fixture clock unavailable\n" >&2; return 1; }
        if write_state_md; then exit 0; else exit $?; fi
    ' test "$manager" > "$TEST_TMP_DIR/clock.out" 2> "$TEST_TMP_DIR/clock.err"; then
        exit 1
    fi
    [[ ! -s "$TEST_TMP_DIR/clock.out" ]] &&
        grep -Fxq 'Fixture clock unavailable' "$TEST_TMP_DIR/clock.err" &&
        cmp -s "$TEST_TMP_DIR/report-before-clock-failure" "$report" &&
        "$manager" write_state_md &&
        grep -Eq '^\*\*Last updated:\*\* [0-9]{4}-[0-9]{2}-[0-9]{2}T' "$report"
); then test_pass; else test_fail "a failed clock replaced the previous report or prevented retry"; fi

test_case "Markdown export preserves the previous report when reading structured decisions fails"
if (
    project="$TEST_TMP_DIR/markdown-structured-decisions"
    export OCTOPUS_WORKFLOW_STATE_DIR="$project/state"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null && "$manager" write_state_md &&
        grep -Fxq 'No structured decisions recorded.' "$report" || exit 1
    mkdir -p "$project/.octo" &&
        printf 'Saved structured decision\n' > "$project/.octo/decisions.md" &&
        "$manager" write_state_md && grep -Fxq 'Saved structured decision' "$report" &&
        cp "$report" "$project/previous.md" || exit 1

    mkdir "$project/bin" || exit 1
    cat > "$project/bin/tail" <<'EOF' || exit 1
#!/bin/sh
printf 'Incomplete decision output\n'
printf 'Fixture decisions read failed\n' >&2
exit 1
EOF
    chmod +x "$project/bin/tail" || exit 1
    if PATH="$project/bin:$PATH" "$manager" write_state_md > "$project/export.out" 2> "$project/export.err"; then
        exit 1
    fi
    [[ ! -s "$project/export.out" ]] &&
        grep -Fxq 'Fixture decisions read failed' "$project/export.err" &&
        cmp -s "$project/previous.md" "$report" &&
        "$manager" write_state_md && grep -Fxq 'Saved structured decision' "$report"
); then test_pass; else test_fail "a failed decisions read replaced the previous report or prevented retry"; fi

test_case "Markdown export preserves the previous report when the decisions path is unusable"
if (
    project="$TEST_TMP_DIR/markdown-unusable-decisions"
    export OCTOPUS_WORKFLOW_STATE_DIR="$project/state"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    decisions="$project/.octo/decisions.md"
    "$manager" init_state >/dev/null && mkdir -p "$project/.octo" &&
        printf 'Saved structured decision\n' > "$decisions" &&
        "$manager" write_state_md && cp "$report" "$project/previous.md" &&
        mv "$decisions" "$project/saved.md" || exit 1

    mkdir "$decisions" || exit 1
    for invalid_path in directory dangling-link; do
        if [[ "$invalid_path" == dangling-link ]]; then
            rmdir "$decisions" && ln -s missing.md "$decisions" || exit 1
        fi
        if "$manager" write_state_md > "$project/export.out" 2> "$project/export.err" ||
           [[ -s "$project/export.out" ]] ||
           ! grep -Fq 'Could not read structured decisions' "$project/export.err" ||
           ! cmp -s "$project/previous.md" "$report"; then
            exit 1
        fi
    done

    rm "$decisions" && mv "$project/saved.md" "$decisions" &&
        "$manager" write_state_md && grep -Fxq 'Saved structured decision' "$report"
); then test_pass; else test_fail "an unusable decisions path replaced the previous report or prevented retry"; fi

test_case "Markdown export preserves the previous report when the decisions lookup is denied"
if [[ "$(id -u)" == 0 ]]; then
    test_skip "Root can search the fixture directory"
elif (
    project="$TEST_TMP_DIR/markdown-denied-decisions"
    export OCTOPUS_WORKFLOW_STATE_DIR="$project/state"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null && mkdir -p "$project/.octo" &&
        printf 'Saved structured decision\n' > "$project/.octo/decisions.md" &&
        "$manager" write_state_md && cp "$report" "$project/previous.md" || exit 1

    trap 'chmod u+x "$project/.octo"' EXIT
    chmod a-x "$project/.octo" || exit 1
    if "$manager" write_state_md > "$project/export.out" 2> "$project/export.err"; then
        exit 1
    fi
    [[ ! -s "$project/export.out" ]] &&
        grep -Fq 'Could not read structured decisions' "$project/export.err" &&
        cmp -s "$project/previous.md" "$report" &&
        chmod u+x "$project/.octo" &&
        "$manager" write_state_md && grep -Fxq 'Saved structured decision' "$report"
); then test_pass; else test_fail "a failed decisions lookup replaced the previous report or prevented retry"; fi

test_case "Markdown export retains the last report after a partial render"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-write-failure"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null || exit 1
    printf 'Previous report\n' > "$report" || exit 1
    chmod 640 "$report" || exit 1

    if bash -c '
        source "$1"
        cat() { printf "Incomplete report\n"; return 1; }
        if write_state_md; then exit 0; else exit $?; fi
    ' test "$manager"; then
        exit 1
    fi
    grep -Fxq 'Previous report' "$report" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'STATE.md.tmp.*' -print)" ]] &&
        "$manager" write_state_md &&
        grep -Fxq '# Project State' "$report" &&
        python3 -I -B - "$report" <<'PY_MODE'
import os
import sys
assert os.stat(sys.argv[1]).st_mode & 0o777 == 0o640
PY_MODE
); then test_pass; else test_fail "Markdown export damaged the existing report or failed to retry"; fi

if command -v setfacl >/dev/null 2>&1 && command -v getfacl >/dev/null 2>&1; then
    test_case "Markdown refresh preserves access ACLs on an existing report"
    if (
        export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-report-acl"
        manager="$PROJECT_ROOT/scripts/state-manager.sh"
        report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
        "$manager" init_state >/dev/null || exit 1
        printf 'Previous report\n' > "$report" || exit 1
        setfacl -m "u:$(id -u):r--" "$report" || exit 1
        getfacl -cn "$report" > "$TEST_TMP_DIR/report-acl-before" || exit 1

        "$manager" write_state_md &&
            grep -Fxq '# Project State' "$report" &&
            getfacl -cn "$report" > "$TEST_TMP_DIR/report-acl-after" &&
            cmp -s "$TEST_TMP_DIR/report-acl-before" "$TEST_TMP_DIR/report-acl-after"
    ); then test_pass; else test_fail "Markdown export changed the report's access ACL"; fi

    test_case "The first Markdown export honors the state directory's default ACL"
    if (
        export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-default-acl"
        manager="$PROJECT_ROOT/scripts/state-manager.sh"
        "$manager" init_state >/dev/null || exit 1
        setfacl -d -m u::rwx,g::---,o::--- "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
        umask 022
        printf 'Direct write\n' > "$OCTOPUS_WORKFLOW_STATE_DIR/direct.md" || exit 1

        "$manager" write_state_md &&
            getfacl -cn "$OCTOPUS_WORKFLOW_STATE_DIR/direct.md" > "$TEST_TMP_DIR/default-acl-direct" &&
            getfacl -cn "$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md" > "$TEST_TMP_DIR/default-acl-report" &&
            cmp -s "$TEST_TMP_DIR/default-acl-direct" "$TEST_TMP_DIR/default-acl-report"
    ); then test_pass; else test_fail "the first report broadened the inherited access ACL"; fi
fi

test_case "Markdown refresh keeps the existing report inode and works with write-only access"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-existing-inode"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null || exit 1
    printf '%4096s\n' 'Previous report' > "$report" || exit 1
    chmod 200 "$report" || exit 1

    python3 -I -B - "$manager" "$report" <<'PY'
import os
from pathlib import Path
import stat
import subprocess
import sys

manager, report = sys.argv[1], Path(sys.argv[2])
before = report.stat()
subprocess.run([manager, 'write_state_md'], check=True)
after = report.stat()
assert os.path.samestat(before, after), 'refresh replaced the report inode'
assert stat.S_IMODE(after.st_mode) == 0o200, 'refresh changed the report mode'
report.chmod(0o600)
assert report.read_text().startswith('# Project State\n')
assert after.st_size < before.st_size, 'refresh left a stale tail'
PY
); then test_pass; else test_fail "Markdown refresh replaced the existing report or changed its access"; fi

test_case "Markdown export preserves both paths when the report has a hard link"
if (
    project="$TEST_TMP_DIR/markdown-linked-report"
    export OCTOPUS_WORKFLOW_STATE_DIR="$project/state"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    saved="$project/saved.md"
    "$manager" init_state >/dev/null &&
        printf 'Keep this saved report\n' > "$saved" &&
        ln "$saved" "$report" || exit 1

    if "$manager" write_state_md > "$project/export.out" 2> "$project/export.err"; then
        exit 1
    fi
    [[ ! -s "$project/export.out" && "$report" -ef "$saved" ]] &&
        grep -Fq 'State report must have exactly one hard link' "$project/export.err" &&
        grep -Fxq 'Keep this saved report' "$saved" &&
        rm "$report" &&
        "$manager" write_state_md &&
        grep -Fxq '# Project State' "$report" &&
        grep -Fxq 'Keep this saved report' "$saved"
); then test_pass; else test_fail "Markdown export modified a linked report or could not retry"; fi

test_case "Markdown export refuses a directory at the report destination"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-blocked-report"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    report="$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md"
    "$manager" init_state >/dev/null && mkdir "$report" || exit 1
    printf 'Keep this file\n' > "$report/keep" || exit 1

    if "$manager" write_state_md > "$TEST_TMP_DIR/blocked-report.out" 2> "$TEST_TMP_DIR/blocked-report.err"; then
        exit 1
    fi
    [[ ! -s "$TEST_TMP_DIR/blocked-report.out" ]] &&
        grep -Fq 'State report destination is not a writable regular file' "$TEST_TMP_DIR/blocked-report.err" &&
        grep -Fxq 'Keep this file' "$report/keep" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'STATE.md.tmp.*' -print)" ]]
); then test_pass; else test_fail "Markdown export accepted or modified a blocked destination"; fi

test_case "A failed sourced Markdown export reports the error under strict process substitution"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/markdown-process-substitution"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    "$manager" init_state >/dev/null &&
        mkdir "$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md" || exit 1

    bash -u -c '
        source "$1"
        cat <(write_state_md 2>&1)
    ' test "$manager" > "$TEST_TMP_DIR/markdown-substitution.out" 2>&1 || exit 1
    grep -Fq 'State report destination is not a writable regular file' "$TEST_TMP_DIR/markdown-substitution.out" &&
        ! grep -Fq 'unbound variable' "$TEST_TMP_DIR/markdown-substitution.out" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'STATE.md.tmp.*' -print)" ]]
); then test_pass; else test_fail "strict Bash left temporary Markdown report files after an export failure"; fi

test_case "JSON state initialization reports a blocked destination as a failure"
blocked_state="$TEST_TMP_DIR/blocked-json-state"
mkdir -p "$blocked_state/state.json"
printf 'preserve me\n' > "$blocked_state/state.json/sentinel"
rc=0
OCTOPUS_WORKFLOW_STATE_DIR="$blocked_state" bash -c '
    source "$1"
    if init_state; then exit 0; else exit $?; fi
' test "$PROJECT_ROOT/scripts/state-manager.sh" > "$TEST_TMP_DIR/blocked-state.out" 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]] &&
   ! grep -q 'SUCCESS:' "$TEST_TMP_DIR/blocked-state.out" &&
   grep -qx 'preserve me' "$blocked_state/state.json/sentinel"; then
    test_pass
else
    test_fail "initialization claimed it wrote a blocked state file"
fi

test_case "JSON state initialization preserves corrupted data if its backup fails"
corrupt_state="$TEST_TMP_DIR/corrupt-json-state"
mkdir -p "$corrupt_state"
printf 'preserve corrupt bytes\n' > "$corrupt_state/state.json"
rc=0
OCTOPUS_WORKFLOW_STATE_DIR="$corrupt_state" bash -c '
    source "$1"
    python3() {
        if [[ "$#" -eq 4 && "$3" == "$STATE_FILE" && "$4" == "$STATE_FILE".corrupt.* ]]; then
            # Emulate a filesystem that needs the copy fallback.
            return 1
        fi
        command python3 "$@"
    }
    mv() {
        if [[ -e "$2" || -L "$2" ]]; then
            printf "%s\n" "archive already visible at move"
        fi
        return 1
    }
    if init_state; then exit 0; else exit $?; fi
' test "$PROJECT_ROOT/scripts/state-manager.sh" > "$TEST_TMP_DIR/corrupt-state.out" 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]] &&
   ! grep -q 'SUCCESS:' "$TEST_TMP_DIR/corrupt-state.out" &&
   ! grep -q 'archive already visible at move' "$TEST_TMP_DIR/corrupt-state.out" &&
   grep -qx 'preserve corrupt bytes' "$corrupt_state/state.json" &&
   [[ -z "$(find "$corrupt_state" -name 'state.json.corrupt.*' -print)" ]]; then
    test_pass
else
    test_fail "failed recovery changed the corrupt state or exposed an empty archive"
fi

test_case "two JSON recoveries in the same second retain both archives"
repeated_state="$TEST_TMP_DIR/repeated-json-recovery"
mkdir -p "$repeated_state"
if OCTOPUS_WORKFLOW_STATE_DIR="$repeated_state" bash -c '
    source "$1"
    date() {
        if [[ "$*" == "+%s" ]]; then
            printf "%s\n" 1700000000
        else
            command date "$@"
        fi
    }
    printf "%s\n" "first corrupt state" > "$STATE_FILE"
    init_state &&
        printf "%s\n" "second corrupt state" > "$STATE_FILE" &&
        init_state &&
        jq -e "type == \"object\"" "$STATE_FILE" >/dev/null
' test "$PROJECT_ROOT/scripts/state-manager.sh" > "$TEST_TMP_DIR/repeated-state.out" 2>&1 &&
   grep -qFx 'first corrupt state' "$repeated_state"/state.json.corrupt.* &&
   grep -qFx 'second corrupt state' "$repeated_state"/state.json.corrupt.*; then
    test_pass
else
    test_fail "recovery replaced an earlier corrupt-state archive or failed to restore valid state"
fi

test_case "corrupt-state recovery does not need a second copy on a hard-link filesystem"
if (
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/recovery-no-copy"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    printf '%s\n' 'corrupt state' > "$saved" || exit 1
    chmod 640 "$saved" || exit 1

    bash -c '
        source "$1"
        cp() {
            if [[ "$*" == *".archive.tmp."* ]]; then
                return 1
            fi
            command cp "$@"
        }
        init_state
    ' test "$manager" > "$TEST_TMP_DIR/recovery-no-copy.out" 2>&1 &&
        jq -e 'type == "object"' "$saved" >/dev/null &&
        grep -Fxq 'corrupt state' "$saved".corrupt.* &&
        [[ $(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.corrupt.*' -perm 640 -print | wc -l) -eq 1 ]]
); then test_pass; else test_fail "initialization required a full copy of the corrupt state"; fi

test_case "corrupt-state recovery preserves and reuses a prior archive of the active file"
if (
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/recovery-after-interruption"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    archive="$saved.corrupt.1700000000"
    printf '%s\n' 'interrupted recovery bytes' > "$saved" || exit 1
    ln "$saved" "$archive" || exit 1

    if "$BASH" -c '
        source "$1"
        python3() {
            if [[ "$#" == 4 && "$3" == "$STATE_FILE".tmp.* && "$4" == "$STATE_FILE" ]]; then
                return 1
            fi
            command python3 "$@"
        }
        init_state
    ' test "$manager" > "$TEST_TMP_DIR/recovery-retry-failure.out" 2>&1; then
        exit 1
    fi
    [[ "$saved" -ef "$archive" ]] || exit 1

    "$BASH" "$manager" init_state > "$TEST_TMP_DIR/recovery-retry.out" 2>&1 &&
        jq -e 'type == "object"' "$saved" >/dev/null &&
        grep -Fxq 'interrupted recovery bytes' "$archive" &&
        [[ ! "$saved" -ef "$archive" ]] &&
        [[ $(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.corrupt.*' -print | wc -l) -eq 1 ]]
); then test_pass; else test_fail "retry duplicated or changed the interrupted recovery archive"; fi

# Use an executable shim so Bash 3.2 handles the publisher's error as an
# external command status and runs the production cleanup path.
publication_bin="$TEST_TMP_DIR/publication-bin"
mkdir -p "$publication_bin"
cat > "$publication_bin/python3" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$#" == 4 && "$3" == "$C4_STATE_FILE".tmp.* && "$4" == "$C4_STATE_FILE" ]]; then
    if [[ -f "$C4_STATE_FILE" ]]; then
        mv "$C4_STATE_FILE" "$C4_STATE_FILE.displaced"
    fi
    mkdir "$C4_STATE_FILE"
    printf '%s\n' keep > "$C4_STATE_FILE/sentinel"
fi
exec "$C4_REAL_PYTHON3" "$@"
SH
chmod +x "$publication_bin/python3"
publication_python="$(command -v python3)"

for recovery_stage in empty corrupt; do
    test_case "state publication refuses a directory introduced during $recovery_stage initialization"
    if (
        manager="$PROJECT_ROOT/scripts/state-manager.sh"
        export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/publication-directory-$recovery_stage"
        mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
        saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
        printf '%s\n' '{"last_good":true}' > "$saved.backup" || exit 1
        if [[ "$recovery_stage" == corrupt ]]; then
            printf '%s\n' 'keep corrupt bytes' > "$saved" || exit 1
        fi

        if PATH="$publication_bin:$PATH" C4_STATE_FILE="$saved" C4_REAL_PYTHON3="$publication_python" \
            "$BASH" "$manager" init_state > "$TEST_TMP_DIR/publication-$recovery_stage.out" \
            2> "$TEST_TMP_DIR/publication-$recovery_stage.err"; then
            exit 1
        fi
        grep -Fq 'Could not publish workflow state:' "$TEST_TMP_DIR/publication-$recovery_stage.err" &&
            grep -Fxq keep "$saved/sentinel" &&
            [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.tmp.*' -print)" ]] &&
            grep -Fxq '{"last_good":true}' "$saved.backup" || exit 1
        if [[ "$recovery_stage" == corrupt ]]; then
            grep -Fxq 'keep corrupt bytes' "$saved".corrupt.*
        fi
    ); then test_pass; else test_fail "publication accepted the directory or changed recovery files"; fi
done

test_case "failed corrupt-state preparation or publication leaves the active file in place"
if (
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/failed-state-recovery"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    printf '%s\n' 'corrupt state to preserve' > "$TEST_TMP_DIR/corrupt-original" || exit 1
    printf '%s\n' '{"last_good":true}' > "$TEST_TMP_DIR/backup-original" || exit 1
    for stage in prepare publish publish; do
        saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
        if [[ ! -e "$saved" ]]; then
            cp "$TEST_TMP_DIR/corrupt-original" "$saved" || exit 1
        fi
        cp "$TEST_TMP_DIR/backup-original" "$saved.backup" || exit 1
        if RECOVERY_FAILURE="$stage" bash -c '
            source "$1"
            mktemp() {
                if [[ "$RECOVERY_FAILURE" == prepare && "$1" == "$STATE_FILE".tmp.* ]]; then
                    return 1
                fi
                command mktemp "$@"
            }
            python3() {
                if [[ "$RECOVERY_FAILURE" == publish && "$#" == 4 && "$3" == "$STATE_FILE".tmp.* && "$4" == "$STATE_FILE" ]]; then
                    return 1
                fi
                command python3 "$@"
            }
            init_state
        ' test "$manager" > "$TEST_TMP_DIR/recovery-$stage.out" 2>&1; then
            exit 1
        fi
        cmp -s "$TEST_TMP_DIR/corrupt-original" "$saved" || exit 1
        cmp -s "$TEST_TMP_DIR/backup-original" "$saved.backup" || exit 1
        ! grep -q 'SUCCESS:' "$TEST_TMP_DIR/recovery-$stage.out" || exit 1
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name '*.tmp.*' -print)" ]] || exit 1
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.corrupt.*' -print)" ]] || exit 1
    done
    "$BASH" "$manager" init_state > "$TEST_TMP_DIR/recovery-success.out" 2>&1 &&
        jq -e 'type == "object"' "$saved" >/dev/null &&
        cmp -s "$TEST_TMP_DIR/corrupt-original" "$saved".corrupt.* &&
        cmp -s "$TEST_TMP_DIR/backup-original" "$saved.backup"
); then test_pass; else test_fail "failed recovery changed the active state or its last good backup"; fi

state_manager="$PROJECT_ROOT/scripts/state-manager.sh"

test_case "Updating an unknown blocker fails without replacing the state or backup"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/unknown-blocker"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    description='Waiting for "review"'
    "$state_manager" init_state >/dev/null &&
        "$state_manager" write_blocker "$description" 2 >/dev/null &&
        cp "$saved" "$TEST_TMP_DIR/blocker-state-before" &&
        cp "$backup" "$TEST_TMP_DIR/blocker-backup-before" || exit 1

    if "$state_manager" update_blocker_status 'Waiting for review' resolved \
        > "$TEST_TMP_DIR/blocker.out" 2> "$TEST_TMP_DIR/blocker.err"; then
        exit 1
    fi
    [[ ! -s "$TEST_TMP_DIR/blocker.out" ]] &&
        grep -Fq 'No workflow blocker matches that description' "$TEST_TMP_DIR/blocker.err" &&
        cmp -s "$TEST_TMP_DIR/blocker-state-before" "$saved" &&
        cmp -s "$TEST_TMP_DIR/blocker-backup-before" "$backup" &&
        "$state_manager" update_blocker_status "$description" resolved >/dev/null &&
        jq -e --arg desc "$description" \
            '.blockers | length == 1 and (.[0] | .description == $desc and .status == "resolved")' \
            "$saved" >/dev/null &&
        cmp -s "$TEST_TMP_DIR/blocker-state-before" "$backup"
); then test_pass; else test_fail "unknown blocker was accepted or the valid retry failed"; fi

test_case "Active blocker queries reject malformed records before printing any results"
if (
    query_state="$TEST_TMP_DIR/blocker-queries"
    mkdir -p "$query_state" || exit 1
    export OCTOPUS_WORKFLOW_STATE_DIR="$query_state"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$query_state/state.json"
    for invalid in '{"blockers":{"entry":{"status":"active"}}}' '{"blockers":false}' \
        '{"blockers":[{"status":"active","description":"partial"},"invalid"]}' \
        '{"blockers":[null]}'; do
        printf '%s\n' "$invalid" > "$query_state/before.json" &&
            cp "$query_state/before.json" "$saved" || exit 1
        if "$manager" get_active_blockers > "$query_state/out" 2> "$query_state/err" ||
            [[ -s "$query_state/out" ]] ||
            ! grep -Fq 'Expected a workflow blocker' "$query_state/err" ||
            ! cmp -s "$saved" "$query_state/before.json"; then
            printf 'Active blocker query accepted or partially emitted %s\n' "$invalid"
            exit 1
        fi
    done

    for empty in '{}' '{"blockers":null}' '{"blockers":[]}'; do
        printf '%s\n' "$empty" > "$saved" &&
            "$manager" get_active_blockers > "$query_state/out" &&
            [[ ! -s "$query_state/out" ]] || exit 1
    done

    printf '%s\n' '{"blockers":[{"status":"active","description":"first"},{"status":"resolved"},{"status":"active","description":"second"}]}' > "$saved" &&
        "$manager" get_active_blockers > "$query_state/out" &&
        jq -es 'map(.description) == ["first", "second"]' "$query_state/out" >/dev/null
); then test_pass; else test_fail "active blocker queries did not preserve their output contract"; fi

for invalid_sample in '' 'null' '42' '[]' $'{}\n{}' '{' $'{"legacy":"\377"}' \
    '{"legacy":NaN}' '{"legacy":Infinity}'; do
    test_case "JSON state rejects and archives $(printf '%q' "$invalid_sample")"
    invalid_state="$(mktemp -d "$TEST_TMP_DIR/invalid-json.XXXXXX")"
    printf '%s' "$invalid_sample" > "$invalid_state/state.json"
    cp "$invalid_state/state.json" "$invalid_state/original"
    invalid_state_cli=(env "OCTOPUS_WORKFLOW_STATE_DIR=$invalid_state" "$state_manager")
    if (
        if "${invalid_state_cli[@]}" read_state > "$invalid_state/output" 2>/dev/null; then
            exit 1
        fi
        [[ ! -s "$invalid_state/output" ]] &&
            "${invalid_state_cli[@]}" init_state >/dev/null 2>&1 &&
            cmp -s "$invalid_state/original" "$invalid_state"/state.json.corrupt.* &&
            "${invalid_state_cli[@]}" read_state | jq -es 'length == 1 and .[0].metrics.phases_completed == 0' >/dev/null
    ); then test_pass; else test_fail "invalid state was returned or recovery lost its original bytes"; fi
done

test_case "JSON state updates preserve current state and contents of a blocked backup path"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/blocked-backup"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    previous="$TEST_TMP_DIR/before-backup-update.json"
    "$manager" init_state >/dev/null && cp "$saved" "$previous" || exit 1
    mkdir "$backup" || exit 1
    printf 'existing entry\n' > "$backup/state.json" || exit 1

    if "$manager" set_current_workflow develop 3 > "$TEST_TMP_DIR/backup.out" 2> "$TEST_TMP_DIR/backup.err"; then
        exit 1
    fi
    [[ ! -s "$TEST_TMP_DIR/backup.out" ]] &&
        grep -Fq 'State backup destination is not a regular file' "$TEST_TMP_DIR/backup.err" &&
        cmp -s "$previous" "$saved" &&
        grep -Fxq 'existing entry' "$backup/state.json" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json.tmp.*' -print)" ]] || exit 1

    mv "$backup" "$TEST_TMP_DIR/previous-backup-directory" &&
        "$manager" set_current_workflow develop 3 >/dev/null &&
        cmp -s "$previous" "$backup" &&
        cp "$saved" "$previous" &&
        "$manager" set_current_workflow deliver 4 >/dev/null &&
        cmp -s "$previous" "$backup" &&
        [[ "$("$manager" get_current_workflow)" == deliver ]]
); then test_pass; else test_fail "the update did not preserve state and retry after the backup path was cleared"; fi

test_case "A partial backup copy preserves the last good backup and active workflow state"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/partial-backup"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    "$manager" init_state >/dev/null &&
        "$manager" set_current_workflow develop 3 >/dev/null &&
        cp "$saved" "$TEST_TMP_DIR/state-before-copy-failure.json" &&
        cp "$backup" "$TEST_TMP_DIR/backup-before-copy-failure.json" || exit 1

    if bash -c '
        source "$1"
        cp() {
            case "$2" in
                "$BACKUP_FILE"|"$BACKUP_FILE".tmp.*)
                    printf "partial copy\n" > "$2"
                    printf "simulated backup copy failure\n" >&2
                    return 1
                    ;;
            esac
            command cp "$@"
        }
        set_current_workflow deliver 4
    ' test "$manager" > "$TEST_TMP_DIR/partial-backup.out" 2> "$TEST_TMP_DIR/partial-backup.err"; then
        exit 1
    fi
    [[ ! -s "$TEST_TMP_DIR/partial-backup.out" ]] &&
        grep -Fq 'simulated backup copy failure' "$TEST_TMP_DIR/partial-backup.err" &&
        cmp -s "$TEST_TMP_DIR/state-before-copy-failure.json" "$saved" &&
        cmp -s "$TEST_TMP_DIR/backup-before-copy-failure.json" "$backup" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json*.tmp.*' -print)" ]] &&
        "$manager" set_current_workflow deliver 4 >/dev/null &&
        cmp -s "$TEST_TMP_DIR/state-before-copy-failure.json" "$backup" &&
        [[ "$("$manager" get_current_workflow)" == deliver ]]
); then test_pass; else test_fail "a failed backup copy damaged recovery data or could not be retried"; fi

test_case "JSON state updates preserve a backup that is read-only at publication"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/read-only-backup"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    "$manager" init_state >/dev/null &&
        "$manager" set_current_workflow develop 3 >/dev/null &&
        cp "$backup" "$TEST_TMP_DIR/backup-before-read-only.json" &&
        chmod 400 "$backup" || exit 1

    if "$manager" set_current_workflow deliver 4 > "$TEST_TMP_DIR/read-only-backup.out" 2>&1; then
        exit 1
    fi
    grep -Fq 'State backup destination is not writable' "$TEST_TMP_DIR/read-only-backup.out" &&
        cmp -s "$TEST_TMP_DIR/backup-before-read-only.json" "$backup" &&
        [[ "$("$manager" get_current_workflow)" == develop ]] &&
        chmod 600 "$backup" || exit 1

    if bash -c '
        source "$1"
        cp() {
            command cp "$@" || return 1
            chmod 400 "$BACKUP_FILE"
        }
        set_current_workflow deliver 4
    ' test "$manager" > "$TEST_TMP_DIR/read-only-after-staging.out" 2>&1; then
        exit 1
    fi
    grep -Fq 'State backup destination is not writable' "$TEST_TMP_DIR/read-only-after-staging.out" &&
        cmp -s "$TEST_TMP_DIR/backup-before-read-only.json" "$backup" &&
        [[ "$("$manager" get_current_workflow)" == develop ]]
); then test_pass; else test_fail "the update replaced a read-only backup"; fi

test_case "A privileged workflow writer honors the backup owner's write bit"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/privileged-backup"
    manager="$PROJECT_ROOT/scripts/state-manager.sh"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    "$manager" init_state >/dev/null &&
        "$manager" set_current_workflow develop 3 >/dev/null &&
        cp "$saved" "$TEST_TMP_DIR/state-before-privileged-write.json" &&
        cp "$backup" "$TEST_TMP_DIR/backup-before-privileged-write.json" || exit 1

    if bash -c '
        source "$1"
        cp() {
            command cp "$@" || return 1
            chmod 460 "$BACKUP_FILE"
        }
        python3() {
            if [[ "${4:-}" == "$BACKUP_FILE" ]]; then
                # Model root access for this call without requiring a privileged runner.
                command python3 -I -B - "$3" "$4" 3<&0 <<"PY_PRIVILEGED" || return "$?"
import os
import sys
os.geteuid = lambda: 0
os.access = lambda *args: True
with os.fdopen(3) as source:
    exec(compile(source.read(), "backup publication", "exec"))
PY_PRIVILEGED
            else
                command python3 "$@"
            fi
        }
        set_current_workflow deliver 4
    ' test "$manager" > "$TEST_TMP_DIR/privileged-backup.out" 2>&1; then
        exit 1
    fi
    grep -Fq 'State backup destination is not writable' "$TEST_TMP_DIR/privileged-backup.out" &&
        cmp -s "$TEST_TMP_DIR/backup-before-privileged-write.json" "$backup" &&
        cmp -s "$TEST_TMP_DIR/state-before-privileged-write.json" "$saved" &&
        [[ -z "$(find "$OCTOPUS_WORKFLOW_STATE_DIR" -name 'state.json*.tmp.*' -print)" ]]
); then test_pass; else test_fail "a privileged state update replaced an owner-read-only backup"; fi

test_case "JSON state mutations refuse malformed input and preserve the current backup"
if (
    mutation_state="$TEST_TMP_DIR/invalid-json-mutation"
    mkdir -p "$mutation_state"
    mutation_cli=(env "OCTOPUS_WORKFLOW_STATE_DIR=$mutation_state" "$state_manager")
    printf 'previous backup\n' > "$mutation_state/original-backup"
    for invalid_sample in $'{"legacy":"\377","blockers":[]}' '{"legacy":NaN,"blockers":[]}'; do
        printf '%s\n' "$invalid_sample" > "$mutation_state/original"
        for operation in set_current_workflow write_decision write_blocker \
            update_blocker_status update_context update_metrics; do
            cp "$mutation_state/original" "$mutation_state/state.json"
            cp "$mutation_state/original-backup" "$mutation_state/state.json.backup"
            case "$operation" in
                set_current_workflow) args=(develop 3) ;;
                write_decision) args=(3 decision rationale) ;;
                write_blocker) args=(description 3) ;;
                update_blocker_status) args=(description resolved) ;;
                update_context) args=(3 context) ;;
                update_metrics) args=(phases_completed 1) ;;
            esac
            if "${mutation_cli[@]}" "$operation" "${args[@]}" > "$mutation_state/output" 2>&1 ||
               ! grep -Fq 'State file is corrupted' "$mutation_state/output" ||
               ! cmp -s "$mutation_state/original" "$mutation_state/state.json" ||
               ! cmp -s "$mutation_state/original-backup" "$mutation_state/state.json.backup"; then
                printf 'Mutation %s did not preserve invalid state and its backup\n' "$operation"
                exit 1
            fi
        done
    done
); then test_pass; else test_fail "a mutation bypassed state document validation"; fi

test_case "Execution-time metrics reject invalid values and preserve legacy counters"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/execution-time"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    printf '{"legacy":true}\n' > "$saved"
    printf '{"older":true}\n' > "$backup"
    cp "$saved" "$TEST_TMP_DIR/execution-time-original" &&
        cp "$backup" "$TEST_TMP_DIR/execution-time-backup" || exit 1

    failures=0
    for value in null true '"late"' '[]' '{}' NaN Infinity +12 012 .5 12. 1e 1e309; do
        cp "$TEST_TMP_DIR/execution-time-original" "$saved" &&
            cp "$TEST_TMP_DIR/execution-time-backup" "$backup" || exit 1
        if "$state_manager" update_metrics execution_time "$value" > "$TEST_TMP_DIR/execution-time.out" 2>&1 ||
           ! grep -Fq 'Expected finite minutes' "$TEST_TMP_DIR/execution-time.out" ||
           ! cmp -s "$TEST_TMP_DIR/execution-time-original" "$saved" ||
           ! cmp -s "$TEST_TMP_DIR/execution-time-backup" "$backup"; then
            printf 'Execution time accepted invalid value %s or changed saved data\n' "$value"
            failures=$((failures + 1))
        fi
    done
    [[ "$failures" -eq 0 ]] &&
        "$state_manager" update_metrics execution_time $' \t1.25e+0\r\n' >/dev/null &&
        cmp -s "$TEST_TMP_DIR/execution-time-original" "$backup" &&
        "$state_manager" update_metrics execution_time -0.25 >/dev/null &&
        jq -e '.legacy and .metrics.total_execution_time_minutes == 1' "$saved" >/dev/null &&
        jq -e '.metrics.total_execution_time_minutes == 1.25' "$backup" >/dev/null
); then test_pass; else test_fail "execution-time metric validation or numeric accumulation failed"; fi

test_case "An overflowing execution-time total preserves the saved state and backup"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/execution-time-overflow"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    printf '{"metrics":{"total_execution_time_minutes":1e308}}\n' > "$saved"
    printf '{}\n' > "$backup"
    cp "$saved" "$TEST_TMP_DIR/overflow-original" &&
        cp "$backup" "$TEST_TMP_DIR/overflow-backup" || exit 1

    if "$state_manager" update_metrics execution_time 1e308 > "$TEST_TMP_DIR/overflow.out" 2>&1; then
        exit 1
    fi
    grep -Fq 'Execution time total is out of range' "$TEST_TMP_DIR/overflow.out" &&
        cmp -s "$TEST_TMP_DIR/overflow-original" "$saved" &&
        cmp -s "$TEST_TMP_DIR/overflow-backup" "$backup"
); then test_pass; else test_fail "an overflowing execution-time total changed saved data"; fi

test_case "Counter updates reject invalid saved values without replacing state or backup"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/invalid-counters"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    backup="$saved.backup"
    printf '{"older":true}\n' > "$OCTOPUS_WORKFLOW_STATE_DIR/original-backup" || exit 1
    failures=0
    for counter in phases_completed provider; do
        for value in -1 0.5 true '"2"' '[]' '{}' 9007199254740991 1e25; do
            jq -n --arg counter "$counter" --argjson value "$value" '
                if $counter == "provider" then .metrics.provider_usage.codex = $value
                else .metrics.phases_completed = $value end
            ' > "$OCTOPUS_WORKFLOW_STATE_DIR/original" || exit 1
            cp "$OCTOPUS_WORKFLOW_STATE_DIR/original" "$saved" &&
                cp "$OCTOPUS_WORKFLOW_STATE_DIR/original-backup" "$backup" || exit 1
            if "$state_manager" update_metrics "$counter" codex > "$OCTOPUS_WORKFLOW_STATE_DIR/out" 2>&1 ||
               ! grep -Fq 'Expected an incrementable non-negative integer workflow metric' "$OCTOPUS_WORKFLOW_STATE_DIR/out" ||
               ! cmp -s "$OCTOPUS_WORKFLOW_STATE_DIR/original" "$saved" ||
               ! cmp -s "$OCTOPUS_WORKFLOW_STATE_DIR/original-backup" "$backup"; then
                printf 'Invalid %s counter %s did not fail without writes\n' "$counter" "$value"
                failures=$((failures + 1))
            fi
        done
    done
    [[ "$failures" -eq 0 ]]
); then test_pass; else test_fail "counter update accepted invalid state or modified saved data"; fi

test_case "Counter updates initialize missing legacy values and add exactly one"
if (
    export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/legacy-counters"
    mkdir -p "$OCTOPUS_WORKFLOW_STATE_DIR" || exit 1
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    printf '{"legacy":true,"metrics":{"phases_completed":null}}\n' > "$saved" &&
        "$state_manager" update_metrics phases_completed 1 >/dev/null &&
        "$state_manager" update_metrics provider codex >/dev/null &&
        "$state_manager" update_metrics phases_completed 1 >/dev/null &&
        "$state_manager" update_metrics provider codex >/dev/null &&
        jq -e '.legacy and .metrics.phases_completed == 2 and .metrics.provider_usage.codex == 2' "$saved" >/dev/null &&
        jq -e '.metrics.phases_completed == 2 and .metrics.provider_usage.codex == 1' "$saved.backup" >/dev/null
); then test_pass; else test_fail "legacy counter initialization or increment failed"; fi

test_case "JSON state preserves an existing object and refuses to archive it if validation cannot run"
valid_state="$TEST_TMP_DIR/valid-json-state"
mkdir -p "$valid_state"
printf '\n{ "legacy": 9223372036854775809, "label": "caf\303\251" }\n\n' > "$valid_state/state.json"
cp "$valid_state/state.json" "$valid_state/original"
if (
    if OCTOPUS_WORKFLOW_STATE_DIR="$valid_state" bash -c '
        source "$1"
        python3() {
            # An unhandled Python exception exits 1, including a MemoryError
            # while opening or decoding the live file.
            if [[ "${3:-}" == "$STATE_FILE" ]]; then return 1; fi
            command python3 "$@"
        }
        init_state
    ' test "$state_manager" >/dev/null 2>&1; then
        exit 1
    fi
    OCTOPUS_WORKFLOW_STATE_DIR="$valid_state" "$state_manager" init_state >/dev/null &&
        OCTOPUS_WORKFLOW_STATE_DIR="$valid_state" "$state_manager" read_state > "$valid_state/output" &&
        cmp -s "$valid_state/original" "$valid_state/state.json" &&
        cmp -s "$valid_state/original" "$valid_state/output" &&
        [[ -z "$(find "$valid_state" -name 'state.json.corrupt.*' -print)" ]]
); then test_pass; else test_fail "a valid existing state object was changed or archived"; fi

test_case "JSON state preserves valid data beyond the validator nesting limit"
deep_state="$TEST_TMP_DIR/deep-json-state"
mkdir -p "$deep_state"
python3 -I -B - > "$deep_state/original" <<'PY_DEEP_STATE'
print('{"legacy":' + "[" * 2000 + "0" + "]" * 2000 + "}")
PY_DEEP_STATE
cp "$deep_state/original" "$deep_state/state.json"
if ! jq empty "$deep_state/original" >/dev/null 2>&1; then
    test_skip "installed jq does not accept this nesting depth"
elif (
    if ! OCTOPUS_WORKFLOW_STATE_DIR="$deep_state" "$state_manager" init_state > "$deep_state/init.log" 2>&1; then
        grep -Fq 'Could not validate workflow state' "$deep_state/init.log" || exit 1
    fi
    cmp -s "$deep_state/original" "$deep_state/state.json" &&
        [[ -z "$(find "$deep_state" -name 'state.json.corrupt.*' -print)" ]]
); then test_pass; else test_fail "a decoder depth limit triggered corrupt-state recovery"; fi

test_case "overlapping JSON state mutations preserve both increments"
if python3 -I -B - "$PROJECT_ROOT/scripts/state-manager.sh" "$TEST_TMP_DIR" <<'PYTEST'
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

manager = Path(sys.argv[1])
fixture = Path(sys.argv[2]) / "state-writer-lock"
binaries = fixture / "bin"
binaries.mkdir(parents=True)
jq = binaries / "jq"
jq.write_text("""#!/usr/bin/env bash
set -e
if [[ "${STATE_TEST_PAUSE:-0}" == 1 && "${!#}" == *'.metrics.phases_completed'* ]]; then
    "$STATE_TEST_REAL_JQ" "$@" > "$STATE_TEST_CONTROL/result"
    touch "$STATE_TEST_CONTROL/read"
    until [[ -e "$STATE_TEST_CONTROL/release" ]]; do sleep 0.02; done
    cat "$STATE_TEST_CONTROL/result"
else
    exec "$STATE_TEST_REAL_JQ" "$@"
fi
""")
jq.chmod(0o755)
state = fixture / "state"
env = dict(os.environ, OCTOPUS_WORKFLOW_STATE_DIR=str(state),
           STATE_TEST_REAL_JQ=shutil.which("jq"), STATE_TEST_CONTROL=str(fixture),
           PATH=str(binaries) + os.pathsep + os.environ["PATH"])
subprocess.run(["bash", str(manager), "init_state"], env=env, stdout=subprocess.DEVNULL, check=True)
command = ["bash", str(manager), "update_metrics", "phases_completed", "1"]
first = subprocess.Popen(command, env=dict(env, STATE_TEST_PAUSE="1"), stdout=subprocess.DEVNULL)
second = None
try:
    deadline = time.monotonic() + 5
    while not (fixture / "read").exists():
        if first.poll() is not None or time.monotonic() > deadline:
            raise AssertionError("first writer did not pause after reading state")
        time.sleep(0.02)
    descriptor = os.open(state, os.O_RDONLY)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            held = False
        except BlockingIOError:
            held = True
    finally:
        os.close(descriptor)
    second = subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL)
    if not held:
        # Reproduce the lost update by publishing the second result before the
        # first writer releases its already computed result.
        assert second.wait(timeout=5) == 0
    (fixture / "release").touch()
    assert first.wait(timeout=5) == 0
    assert second.wait(timeout=5) == 0
    result = json.loads((state / "state.json").read_text())
    assert result["metrics"]["phases_completed"] == 2, result["metrics"]
    assert held, "writer did not hold the directory lock while reading state"
finally:
    (fixture / "release").touch()
    for process in (first, second):
        if process is not None and process.poll() is None:
            process.kill()
            process.wait()
PYTEST
then
    test_pass
else
    test_fail "JSON state mutations lost an overlapping write"
fi

test_case "JSON state queries reject corrupted input without displaying partial results"
if (
    query_state="$TEST_TMP_DIR/state-queries"
    mkdir -p "$query_state"
    query=(env "OCTOPUS_WORKFLOW_STATE_DIR=$query_state" "$PROJECT_ROOT/scripts/state-manager.sh")
    [[ "$("${query[@]}" get_current_phase)" == null &&
       "$("${query[@]}" get_context develop)" == null &&
       "$("${query[@]}" get_decisions)" == '[]' &&
       "$("${query[@]}" get_active_blockers)" == '[]' ]] || exit 1

    valid='{"current_workflow":"develop","current_phase":"3","context":{"develop":"saved"},"decisions":[{"phase":"3"}],"blockers":[{"status":"active"}]}'
    printf '%s\n' "$valid" > "$query_state/state.json"
    [[ "$("${query[@]}" get_current_workflow)" == develop &&
       "$("${query[@]}" get_current_phase)" == 3 &&
       "$("${query[@]}" get_context develop)" == saved ]] &&
    "${query[@]}" get_decisions all | jq -e 'length == 1' >/dev/null &&
    "${query[@]}" get_decisions 3 | jq -e '.phase == "3"' >/dev/null &&
    "${query[@]}" get_active_blockers | jq -e '.status == "active"' >/dev/null &&
    "${query[@]}" show_summary | grep -Fx 'Active Blockers: 1' >/dev/null || exit 1

    failures=0
    for suffix in ',"legacy":NaN}' $',"legacy":"\377"}' $'}\n{}'; do
        printf '%s%s\n' "${valid%\}}" "$suffix" > "$query_state/original"
        cp "$query_state/original" "$query_state/state.json"
        for operation in get_current_workflow get_current_phase get_context \
            get_decisions get_active_blockers show_summary; do
            args=("$operation")
            case "$operation" in
                get_context) args+=(develop) ;;
                get_decisions) args+=(3) ;;
            esac
            if "${query[@]}" "${args[@]}" > "$query_state/stdout" 2> "$query_state/stderr" ||
               [[ -s "$query_state/stdout" ]] ||
               ! grep -Fq 'State file is corrupted' "$query_state/stderr"; then
                printf 'State query %s did not reject %q\n' "$operation" "$suffix"
                failures=$((failures + 1))
            fi
        done
        cmp -s "$query_state/original" "$query_state/state.json" || exit 1
    done
    [[ "$failures" -eq 0 ]]
); then test_pass; else test_fail "a state query accepted invalid saved data"; fi

test_case "Saved decision queries reject invalid collections before printing any results"
if (
    fixture="$TEST_TMP_DIR/decision-query"
    mkdir -p "$fixture"
    query=(env "OCTOPUS_WORKFLOW_STATE_DIR=$fixture" "$PROJECT_ROOT/scripts/state-manager.sh" get_decisions)
    saved_decision='{"phase":"3","decision":"Keep the current interface"}'

    for saved in '{}' '{"decisions":null}'; do
        printf '%s\n' "$saved" > "$fixture/state.json"
        [[ "$("${query[@]}" all)" == null ]] || exit 1
    done
    printf '%s\n' '{"decisions":[]}' > "$fixture/state.json"
    [[ "$("${query[@]}" all)" == '[]' && -z "$("${query[@]}" 3)" ]] || exit 1
    printf '{"decisions":[%s,{"phase":"2","decision":"Keep prior notes"}]}\n' "$saved_decision" > "$fixture/state.json"
    "${query[@]}" all | jq -e 'length == 2' >/dev/null || exit 1
    "${query[@]}" 3 | jq -e --argjson expected "$saved_decision" '. == $expected' >/dev/null || exit 1

    for decisions in false 1 '"text"' "{\"old\":$saved_decision}" "[$saved_decision,null]" "[$saved_decision,false]"; do
        printf '{"decisions":%s}\n' "$decisions" > "$fixture/original"
        cp "$fixture/original" "$fixture/state.json"
        for phase in all 3; do
            if "${query[@]}" "$phase" > "$fixture/stdout" 2> "$fixture/stderr" ||
               [[ -s "$fixture/stdout" ]] ||
               ! grep -Fq 'Expected a workflow decision' "$fixture/stderr"; then
                printf 'Decision query %s accepted or partially printed %s\n' "$phase" "$decisions"
                exit 1
            fi
        done
        cmp -s "$fixture/original" "$fixture/state.json" || exit 1
    done
); then test_pass; else test_fail "a decision query accepted malformed saved decisions"; fi

test_case "Saved workflow context exposes only the requested phase text"
if (
    fixture="$TEST_TMP_DIR/context-query"
    mkdir -p "$fixture"
    query=(env "OCTOPUS_WORKFLOW_STATE_DIR=$fixture" "$PROJECT_ROOT/scripts/state-manager.sh" get_context develop)

    for saved in '{}' '{"context":null}' '{"context":{}}' '{"context":{"develop":null}}'; do
        printf '%s\n' "$saved" > "$fixture/state.json"
        [[ "$("${query[@]}")" == null ]] || exit 1
    done

    printf '%s\n' '{"context":{"develop":"line one\nline two \\","define":false}}' > "$fixture/state.json"
    [[ "$("${query[@]}")" == $'line one\nline two \\' ]] || exit 1
    printf '%s\n' '{"context":{"develop":""}}' > "$fixture/state.json"
    "${query[@]}" > "$fixture/stdout" || exit 1
    printf '\n' | cmp -s - "$fixture/stdout" || exit 1

    failures=0
    for context in 'false' '[]' '"text"' '{"develop":false}' '{"develop":1}' '{"develop":["text"]}' '{"develop":{"note":"text"}}'; do
        printf '{"context":%s}\n' "$context" > "$fixture/original"
        cp "$fixture/original" "$fixture/state.json"
        if "${query[@]}" > "$fixture/stdout" 2> "$fixture/stderr" ||
           [[ -s "$fixture/stdout" ]] ||
           ! grep -Fq 'Expected saved workflow context' "$fixture/stderr"; then
            printf 'Incorrect result for saved context %s\n' "$context"
            failures=$((failures + 1))
        fi
        cmp -s "$fixture/original" "$fixture/state.json" || exit 1
    done
    [[ "$failures" -eq 0 ]]
); then test_pass; else test_fail "get_context accepted malformed saved context"; fi

test_case "Workflow recipes stop when saved phase context cannot be read"
if python3 -I -B - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_CONTEXT_RECIPES'
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
for host in ('.claude/skills', 'skills', 'codex-skills'):
    for phase in ('define', 'develop', 'deliver'):
        skill = (root / host / f'flow-{phase}/SKILL.md').read_text()
        section = skill.split('Read Prior State', 1)[1]
        recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
        for shell in ('-c', '-euc'):
            with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
                project = Path(temporary)
                env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(root), CODEX_PLUGIN_ROOT=str(root),
                           OCTOPUS_WORKFLOW_STATE_DIR=str(project))
                state = project / 'state.json'
                producer = {'define': 'discover', 'develop': 'define', 'deliver': 'develop'}[phase]
                for content in (['invalid context'], 'saved phase text'):
                    state.write_text(json.dumps({'context': {producer: content},
                                                 'decisions': [], 'blockers': []}))
                    result = subprocess.run(
                        ['bash', shell, recipe + '\nprintf "workflow continued\\n"'],
                        cwd=project, env=env, capture_output=True, text=True, timeout=10,
                    )
                    context = f'{host}/{phase} {shell} with {content!r}'
                    assert json.loads(state.read_text())['context'][producer] == content, context
                    if isinstance(content, str):
                        assert result.returncode == 0, (context, result.stderr)
                        assert 'saved phase text' in result.stdout and 'workflow continued' in result.stdout, context
                    else:
                        assert result.returncode != 0, (context, result.stdout)
                        assert 'Expected saved workflow context' in result.stderr, context
                        assert 'workflow continued' not in result.stdout, context
print('36 actual workflow recipe controls passed')
PY_CONTEXT_RECIPES
then test_pass; else test_fail "a workflow continued after a failed context read"; fi

test_case "workflow position queries and reports only emit supported scalar values"
if (
    query_state="$TEST_TMP_DIR/state-position"
    mkdir -p "$query_state"
    query=(env "OCTOPUS_WORKFLOW_STATE_DIR=$query_state" "$PROJECT_ROOT/scripts/state-manager.sh")
    saved="$query_state/state.json"
    report="$query_state/STATE.md"
    printf '%s\n' '{}' > "$saved"
    [[ "$("${query[@]}" get_current_workflow)" == null &&
       "$("${query[@]}" get_current_phase)" == null ]] || exit 1
    printf '%s\n' '{"current_workflow":null,"current_phase":null}' > "$saved"
    [[ "$("${query[@]}" get_current_workflow)" == null &&
       "$("${query[@]}" get_current_phase)" == null ]] || exit 1
    printf '%s\n' '{"current_workflow":"flow-develop","current_phase":"develop"}' > "$saved"
    [[ "$("${query[@]}" get_current_workflow)" == flow-develop &&
       "$("${query[@]}" get_current_phase)" == develop ]] || exit 1
    printf '%s\n' '{"current_workflow":"flow-develop","current_phase":3,"blockers":[]}' > "$saved"
    [[ "$("${query[@]}" get_current_phase)" == 3 ]] || exit 1
    "${query[@]}" show_summary > "$query_state/summary" &&
        grep -Fxq 'Current Workflow: flow-develop' "$query_state/summary" &&
        grep -Fxq 'Current Phase: 3' "$query_state/summary" &&
        "${query[@]}" write_state_md &&
        grep -Fxq -- '- **Workflow:** flow-develop' "$report" &&
        grep -Fxq -- '- **Phase:** 3' "$report" &&
        cp "$report" "$query_state/previous-report" || exit 1

    failures=0
    for field in current_workflow current_phase; do
        bad_values=('{}' '[]' 'true' 'false')
        [[ "$field" == current_workflow ]] && bad_values+=(3)
        for bad_value in "${bad_values[@]}"; do
            printf '{"%s":%s,"blockers":[]}\n' "$field" "$bad_value" > "$query_state/original"
            cp "$query_state/original" "$saved"
            cp "$query_state/previous-report" "$report"
            for operation in "get_$field" show_summary write_state_md; do
                if "${query[@]}" "$operation" > "$query_state/stdout" 2> "$query_state/stderr" ||
                   [[ -s "$query_state/stdout" ]] ||
                   ! grep -Fq 'Expected saved workflow' "$query_state/stderr" ||
                   ! cmp -s "$query_state/original" "$saved" ||
                   ! cmp -s "$query_state/previous-report" "$report"; then
                    printf 'State command %s did not safely reject %s=%s\n' "$operation" "$field" "$bad_value"
                    failures=$((failures + 1))
                fi
            done
        done
    done
    [[ "$failures" -eq 0 ]] || exit 1
    printf '%s\n' '{"current_workflow":null,"blockers":[]}' > "$saved"
    "${query[@]}" show_summary > "$query_state/summary" &&
        grep -Fxq 'Current Workflow: none' "$query_state/summary" &&
        grep -Fxq 'Current Phase: none' "$query_state/summary" &&
        "${query[@]}" write_state_md &&
        grep -Fxq -- '- **Workflow:** none' "$report" &&
        grep -Fxq -- '- **Phase:** none' "$report"
); then test_pass; else test_fail "a state query or report accepted malformed workflow position"; fi

test_case "JSON state queries and Markdown export reject a non-file at the saved state path"
if (
    query_state="$TEST_TMP_DIR/non-file-state"
    mkdir -p "$query_state/state.json"
    query=(env "OCTOPUS_WORKFLOW_STATE_DIR=$query_state" "$PROJECT_ROOT/scripts/state-manager.sh")
    printf 'Previous report\n' > "$query_state/previous-report"
    cp "$query_state/previous-report" "$query_state/STATE.md"
    failures=0
    for path_type in directory dangling-link; do
        for operation in get_current_workflow get_current_phase get_context \
            get_decisions get_active_blockers show_summary read_state write_state_md; do
            if "${query[@]}" "$operation" > "$query_state/stdout" 2> "$query_state/stderr" ||
               [[ -s "$query_state/stdout" ]] ||
               ! grep -Fq 'State destination is not a regular file' "$query_state/stderr"; then
                printf 'State command %s did not reject %s\n' "$operation" "$path_type"
                failures=$((failures + 1))
            fi
        done
        cmp -s "$query_state/previous-report" "$query_state/STATE.md" || exit 1
        if [[ "$path_type" == directory ]]; then
            rmdir "$query_state/state.json"
            ln -s missing.json "$query_state/state.json"
        fi
    done
    [[ "$failures" -eq 0 && -L "$query_state/state.json" && ! -e "$query_state/state.json" ]]
); then test_pass; else test_fail "an unusable state file was treated as missing"; fi

test_summary
;;

phase-context-slots)
# Phases can hand off named findings, not just interpolated prose (#724).
#
# research.sh built phase 2's prompt as "Based on this research synthesis:
# $synthesis". Anything the sending phase knew but did not write into that
# string was gone at the boundary, and nothing recorded that it was lost.
#
# The .phases registry already existed (status/output/timestamp per phase); what
# was missing was a place for a phase to deposit *content* a later phase reads
# by key. save_phase_slot/get_phase_slot add that alongside the registry rather
# than replacing it.
#
# The hyphenated-phase and injection cases below are not hypothetical: the same
# registry's reader spliced the phase name into a jq filter, so `debate-probe`
# parsed as subtraction and every debate-gate checkpoint was write-only (#743).
# Slots take a phase AND a key, so both are bound with --arg here.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Phase context slots (#724)"

SESSION_LIB="$PROJECT_ROOT/scripts/lib/session.sh"
FIXTURE="$TEST_TMP_DIR/phase-context-slots"
mkdir -p -- "$FIXTURE"

# Extract only the slot functions. Sourcing session.sh wholesale runs top-level
# code (check_resume_session carries a `read -p`), which hangs a test run.
SLOTS="$FIXTURE/slots.sh"
for fn in save_phase_slot get_phase_slot list_phase_slots; do
    sed -n "/^${fn}()/,/^}/p" "$SESSION_LIB" >> "$SLOTS"
done

printf '{"workflow":"research","phases":{}}\n' > "$FIXTURE/session.json"

# Always returns 0: the framework sources `set -euo pipefail`, so a probing call
# that legitimately fails would abort the suite before it could be reported.
slot() {
    { bash -c '
        SESSION_FILE="$1"
        source "$2"
        case "$3" in
            set)  save_phase_slot "$4" "$5" "$6" ;;
            get)  get_phase_slot "$4" "$5" ;;
            list) list_phase_slots "$4" | tr "\n" " " ;;
        esac
    ' _ "$FIXTURE/session.json" "$SLOTS" "$@" 2>/dev/null || true; }
}

test_case "the slot helpers were extracted"
if [[ -s "$SLOTS" ]] && grep -q 'save_phase_slot' "$SLOTS" && grep -q 'get_phase_slot' "$SLOTS"; then
    test_pass
else
    test_fail "could not extract the slot functions from session.sh — nothing below is meaningful"
fi

test_case "a slot round-trips"
slot set empathize synthesis "pain points and unmet needs" >/dev/null
got="$(slot get empathize synthesis)"
if [[ "$got" == "pain points and unmet needs" ]]; then test_pass; else test_fail "got '$got'"; fi

test_case "a hyphenated phase name round-trips"
slot set debate-probe verdict "codex dissented" >/dev/null
got="$(slot get debate-probe verdict)"
if [[ "$got" == "codex dissented" ]]; then
    test_pass
else
    test_fail "got '$got' — a hyphenated phase parses as subtraction unless bound with --arg (#743)"
fi

test_case "an unfilled slot reads empty rather than failing"
got="$(slot get empathize never-written)"
if [[ -z "$got" ]]; then
    test_pass
else
    test_fail "expected empty, got '$got' — a missing handoff must degrade, not abort a run"
fi

test_case "an unknown phase reads empty"
got="$(slot get no-such-phase synthesis)"
if [[ -z "$got" ]]; then test_pass; else test_fail "got '$got'"; fi

test_case "slots are additive within a phase"
slot set empathize themes "three behavioural clusters" >/dev/null
a="$(slot get empathize synthesis)"
b="$(slot get empathize themes)"
if [[ "$a" == "pain points and unmet needs" && "$b" == "three behavioural clusters" ]]; then
    test_pass
else
    test_fail "writing a second key disturbed the first: synthesis='$a' themes='$b'"
fi

test_case "re-running a phase overwrites its own key, not another phase's"
slot set empathize synthesis "revised synthesis" >/dev/null
a="$(slot get empathize synthesis)"
b="$(slot get debate-probe verdict)"
if [[ "$a" == "revised synthesis" && "$b" == "codex dissented" ]]; then
    test_pass
else
    test_fail "overwrite leaked across phases: empathize='$a' debate-probe='$b'"
fi

# Distinguishes "not recorded" from "recorded empty" without guessing key names.
test_case "list_phase_slots names what a phase filled"
got="$(slot list empathize)"
if grep -q 'synthesis' <<< "$got" && grep -q 'themes' <<< "$got"; then
    test_pass
else
    test_fail "expected synthesis and themes, got '$got'"
fi

# Slot keys and phase names come from workflow code, so this input is reachable.
test_case "a key containing jq syntax is looked up, not evaluated"
slot set empathize 'x"] | keys' "injected" >/dev/null
got="$(slot get empathize 'x"] | keys')"
if [[ "$got" == "injected" ]]; then
    test_pass
else
    test_fail "expected 'injected' via key lookup, got '$got'"
fi

# Static guards, so a later refactor cannot reintroduce the splice.
test_case "both slot helpers bind phase and key with --arg"
body="$(cat "$SLOTS")"
if [[ "$(grep -c -- '--arg key' <<< "$body")" -ge 2 ]] && [[ "$(grep -c -- '--arg phase' <<< "$body")" -ge 2 ]]; then
    test_pass
else
    test_fail "slot helpers must bind both phase and key as data"
fi

# The consumer. A slot API nothing uses proves nothing about the handoff.
test_case "research.sh writes and reads the empathize synthesis slot"
r="$PROJECT_ROOT/scripts/lib/research.sh"
if grep -q 'save_phase_slot "empathize" "synthesis"' "$r" && grep -q 'get_phase_slot "empathize" "synthesis"' "$r"; then
    test_pass
else
    test_fail "research.sh must both record and consume the slot, or the contract is unexercised"
fi

# The handoff must still work where jq is missing or the session file is absent,
# because that is the state most CI and first-run environments are in.
test_case "research.sh falls back to the interpolated prose when no slot exists"
if grep -q '_handoff_synthesis="$synthesis"' "$r"; then
    test_pass
else
    test_fail "research.sh must default to the prior free-text value so a missing slot degrades instead of emptying the prompt"
fi

test_summary
;;

phase-output-registry)
# Phase-output registry round-trip (issue #724).
#
# save_session_checkpoint() records .phases[<name>] = {status, output, timestamp}
# and get_phase_output() reads the output path back. That registry is the
# structured phase handoff #724 asked for — it already existed — but the reader
# was broken for any phase name jq cannot parse as a bare field path.
#
# workflows.sh:3300 writes `save_session_checkpoint "debate-${gate_slug}"`. The
# reader's filter was `jq -r ".phases.$phase.output"`, which parses
# `debate-probe` as subtraction and fails with `probe/0 is not defined`. Every
# debate-gate checkpoint was therefore write-only, and splicing a phase name into
# a jq program is an injection vector besides.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Phase output registry round-trip (#724)"

SESSION_LIB="$PROJECT_ROOT/scripts/lib/session.sh"
FIXTURE="$TEST_TMP_DIR/phase-output-registry"
mkdir -p -- "$FIXTURE"

# Extract only the reader. Sourcing session.sh wholesale executes top-level code
# (check_resume_session carries a `read -p`), which hangs a test run.
READER="$FIXTURE/reader.sh"
sed -n '/^get_phase_output()/,/^}/p' "$SESSION_LIB" > "$READER"

# A session file in exactly the shape save_session_checkpoint writes, including
# the hyphenated debate-gate key from workflows.sh:3300.
cat > "$FIXTURE/session.json" <<'JSON'
{
  "workflow": "embrace",
  "status": "in_progress",
  "phases": {
    "probe":        { "status": "completed", "output": "/tmp/probe-1.md" },
    "debate-probe": { "status": "completed", "output": "/tmp/gate-probe.md" },
    "probe\"] | keys": { "status": "completed", "output": "/tmp/inj.md" }
  }
}
JSON

# Always returns 0: the framework sources `set -euo pipefail`, so a probing call
# that legitimately fails (which is the point of the hyphenated case) would
# otherwise abort the whole suite before it could be reported.
read_phase() {
    { bash -c '
        SESSION_FILE="$1"
        source "$2"
        get_phase_output "$3" 2>/dev/null
    ' _ "$FIXTURE/session.json" "$READER" "$1" 2>/dev/null || true; } | tail -1
}

test_case "a plain phase name reads back"
got="$(read_phase probe)"
if [[ "$got" == "/tmp/probe-1.md" ]]; then test_pass; else test_fail "expected /tmp/probe-1.md, got '$got'"; fi

# The bug. workflows.sh writes this shape for every debate gate.
test_case "a hyphenated phase name reads back"
got="$(read_phase debate-probe)"
if [[ "$got" == "/tmp/gate-probe.md" ]]; then
    test_pass
else
    test_fail "expected /tmp/gate-probe.md, got '$got' — jq parses 'debate-probe' as subtraction unless bound via --arg"
fi

test_case "an unrecorded phase yields empty, not an error string"
got="$(read_phase never-ran)"
if [[ -z "$got" ]]; then test_pass; else test_fail "expected empty, got '$got'"; fi

# Phase names come from workflow code and gate slugs, so this input is reachable.
test_case "a phase name containing jq syntax is looked up, not evaluated"
got="$(read_phase 'probe"] | keys')"
if [[ "$got" == "/tmp/inj.md" ]]; then
    test_pass
else
    test_fail "expected /tmp/inj.md via key lookup, got '$got'"
fi

# Static guards, so a later refactor cannot quietly reintroduce the splice.
test_case "get_phase_output binds the phase with --arg"
fn="$(cat "$READER")"
if grep -q -- '--arg' <<< "$fn"; then test_pass; else test_fail "reader must bind the phase with --arg"; fi

test_case "get_phase_output does not interpolate the phase into the jq program"
# Strip comments first: the fix documents the old broken form, and that prose
# would otherwise trip this guard.
code="$(grep -v '^[[:space:]]*#' <<< "$fn")"
if grep -q 'phases\.\$' <<< "$code"; then
    test_fail "reader still splices the phase name into the filter"
else
    test_pass
fi

test_case "save_session_checkpoint writes with --arg phase (unchanged)"
writer="$(sed -n '/^save_session_checkpoint()/,/^}/p' "$SESSION_LIB")"
if grep -q -- '--arg phase' <<< "$writer"; then test_pass; else test_fail "writer should bind phase with --arg"; fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
