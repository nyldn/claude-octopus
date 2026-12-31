#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
export OCTO_FREEZE_CLEANUP_MANIFEST="$suite_tmp/freeze-cleanup.paths"
cleanup_freeze_paths() {
    local path
    [[ -f "${OCTO_FREEZE_CLEANUP_MANIFEST:-}" ]] || return 0
    while IFS= read -r path; do
        case "$path" in
            /tmp/octopus-freeze-*.txt|"${suite_tmp}"/*/octopus-freeze-*.txt)
                rm -rf -- "$path" 2>/dev/null || true
                ;;
        esac
    done < "$OCTO_FREEZE_CLEANUP_MANIFEST"
}
stop_suite_children() {
    local pids pid tries=0 alive
    pids="$(ps -ax -o pid= -o ppid= 2>/dev/null | awk -v root="$$" '
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ { parent[$1] = $2 }
        END {
            for (p in parent) {
                if (p == root) continue
                cur = p
                while (cur != "" && cur > 1) {
                    if (cur == root) { print p; break }
                    if (!(cur in parent)) break
                    cur = parent[cur]
                }
            }
        }' || true)"
    for pid in $pids; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    while [[ "$tries" -lt 25 ]]; do
        alive=0
        for pid in $pids; do
            if kill -0 "$pid" 2>/dev/null; then
                alive=1
                break
            fi
        done
        [[ "$alive" -eq 0 ]] && break
        sleep 0.02
        tries=$((tries + 1))
    done
    for pid in $pids; do
        kill -KILL "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
}
cleanup_suite() {
    cleanup_freeze_paths
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local sig="$1"
    trap '' INT TERM HUP
    stop_suite_children
    cleanup_suite
    trap - EXIT "$sig"
    kill -"$sig" $$
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Session state resilience
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Regression coverage for #894: persistent Octopus state is optional cache,
# not a reason for lifecycle hooks to fail or for readers to see partial JSON.

set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "session state resilience (#894)"

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/.claude-octopus/.octo" "$sandbox/plugin-data"
printf '{"workflow":"embrace"}\n}\n' > "$sandbox/.claude-octopus/session.json"

state_reading_hooks=(
    session-end
    workflow-verification
    post-compact
    teammate-idle-dispatch
    task-completed-transition
    pre-compact
    user-prompt-submit
)
for hook in "${state_reading_hooks[@]}"; do
    test_case "${hook}.sh ignores malformed persistent session state"
    stdout_file="$sandbox/${hook}.stdout"
    stderr_file="$sandbox/${hook}.stderr"
    hook_rc=0
    env HOME="$sandbox" \
        CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        CLAUDE_PLUGIN_DATA="$sandbox/plugin-data" \
        bash "$PROJECT_ROOT/hooks/${hook}.sh" </dev/null \
        >"$stdout_file" 2>"$stderr_file" || hook_rc=$?

    if [[ "$hook_rc" -eq 0 && ! -s "$stderr_file" ]]; then
        test_pass
    else
        test_fail "exit=${hook_rc}; stderr=$(<"$stderr_file")"
    fi
done

test_case "workflow-verification.sh ignores a malformed compaction snapshot"
rm -f "$sandbox/.claude-octopus/session.json"
printf '{"workflow":"embrace"}\n}\n' > "$sandbox/.claude-octopus/.octo/pre-compact-snapshot.json"
snapshot_rc=0
env HOME="$sandbox" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    CLAUDE_PLUGIN_DATA="$sandbox/plugin-data" \
    bash "$PROJECT_ROOT/hooks/workflow-verification.sh" </dev/null \
    >"$sandbox/snapshot.stdout" 2>"$sandbox/snapshot.stderr" || snapshot_rc=$?
if [[ "$snapshot_rc" -eq 0 && ! -s "$sandbox/snapshot.stderr" ]]; then
    test_pass
else
    test_fail "exit=${snapshot_rc}; stderr=$(<"$sandbox/snapshot.stderr")"
fi

test_case "valid workflow state still triggers missing-dispatch verification"
printf '{"workflow":"embrace"}\n' > "$sandbox/.claude-octopus/session.json"
rm -f "$sandbox/.claude-octopus/.octo/pre-compact-snapshot.json"
mkdir -p "$sandbox/.claude-octopus/results"
valid_rc=0
valid_output="$(env HOME="$sandbox" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    CLAUDE_PLUGIN_DATA="$sandbox/plugin-data" \
    bash "$PROJECT_ROOT/hooks/workflow-verification.sh" </dev/null 2>&1)" || valid_rc=$?
if [[ "$valid_rc" -eq 0 && "$valid_output" == *"WORKFLOW VERIFICATION"* ]]; then
    test_pass
else
    test_fail "valid state no longer verifies dispatch (exit=${valid_rc}; output=${valid_output})"
fi

test_case "TaskCompleted ignores a phase whose task ledger is not initialized"
printf '{"phase":"probe","phase_tasks":{"total":0,"completed":0}}\n' \
    > "$sandbox/.claude-octopus/session.json"
zero_total_rc=0
env HOME="$sandbox" \
    CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    CLAUDE_PLUGIN_DATA="$sandbox/plugin-data" \
    bash "$PROJECT_ROOT/hooks/task-completed-transition.sh" </dev/null \
    >"$sandbox/zero-total.stdout" 2>"$sandbox/zero-total.stderr" || zero_total_rc=$?
zero_total_completed="$(jq -r '.phase_tasks.completed' "$sandbox/.claude-octopus/session.json")"
if [[ "$zero_total_rc" -eq 0 && ! -s "$sandbox/zero-total.stderr" &&
      "$zero_total_completed" == "0" ]]; then
    test_pass
else
    test_fail "exit=${zero_total_rc}; completed=${zero_total_completed}; stderr=$(<"$sandbox/zero-total.stderr")"
fi

test_case "init_session publishes state through an atomic rename"
init_session_source="$(awk '
    /^init_session\(\)/ { capture=1 }
    /^# Save checkpoint after phase completion/ { capture=0 }
    capture
' "$PROJECT_ROOT/scripts/lib/session.sh")"
if [[ "$init_session_source" == *'mktemp "${SESSION_FILE}.tmp.'* &&
      "$init_session_source" == *'mv "$session_tmp" "$SESSION_FILE"'* &&
      "$init_session_source" != *'cat > "$SESSION_FILE"'* ]]; then
    test_pass
else
    test_fail "init_session must render to a unique temporary file and rename it"
fi

test_case "Claude session naming receives no Xindu credential"
(
    mkdir -p "$sandbox/session-bin"
    cat > "$sandbox/session-bin/claude" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == '--no-input --print Session: discover: save-the-draft' ]] || exit 1
[[ -z "${XINDU_API_KEY+x}" ]] || exit 1
touch "$OCTO_SESSION_NAMING_RECEIPT"
EOF
    chmod +x "$sandbox/session-bin/claude"
    export PATH="$sandbox/session-bin:$PATH"
    export XINDU_API_KEY=fixture OCTO_SESSION_NAMING_RECEIPT="$sandbox/naming-receipt"
    SUPPORTS_AUTH_CLI=true
    CLAUDE_CODE_SESSION=fixture
    SESSION_FILE="$sandbox/named-session.json"
    check_config_reload() { :; }
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/session.sh"

    init_session discover 'Save the draft' &&
        wait "$!" &&
        [[ -f "$OCTO_SESSION_NAMING_RECEIPT" && "$XINDU_API_KEY" == fixture ]]
) && test_pass || test_fail "Session naming must omit unrelated credentials and preserve the parent environment"

test_case "Embrace state publishes through an atomic rename"
embrace_writer_source="$(awk '
    /^    _write_embrace_session_state\(\)/ { capture=1 }
    /^    _latest_embrace_output\(\)/ { capture=0 }
    capture
' "$PROJECT_ROOT/scripts/lib/workflows.sh")"
if [[ "$embrace_writer_source" == *'mktemp "${session_file}.tmp.'* &&
      "$embrace_writer_source" == *'mv "$session_tmp" "$session_file"'* &&
      "$embrace_writer_source" != *'> "$session_dir/session.json"'* ]]; then
    test_pass
else
    test_fail "Embrace state must render to a unique temporary file and rename it"
fi

test_case "shared session writers never reuse a fixed temporary path"
fixed_tmp_writers="$(grep -R -nE \
    '\$\{SESSION_FILE\}\.tmp"|\$SESSION_FILE\.tmp"|session\.json\.tmp"' \
    "$PROJECT_ROOT/hooks/session-start-memory.sh" \
    "$PROJECT_ROOT/hooks/teammate-idle-dispatch.sh" \
    "$PROJECT_ROOT/hooks/task-completed-transition.sh" \
    "$PROJECT_ROOT/hooks/user-prompt-submit.sh" \
    "$PROJECT_ROOT/scripts/lib/session.sh" \
    "$PROJECT_ROOT/scripts/lib/yaml-workflow.sh" 2>/dev/null || true)"
if [[ -z "$fixed_tmp_writers" ]]; then
    test_pass
else
    test_fail "fixed temporary paths let concurrent writers corrupt session.json:\n${fixed_tmp_writers}"
fi

test_case "Session checkpoint and completion report failed Markdown refreshes"
if (
    set -e
    export OCTOPUS_WORKFLOW_STATE_DIR="$sandbox/workflow-state"
    SESSION_FILE="$sandbox/markdown-session.json"
    source "$PROJECT_ROOT/scripts/state-manager.sh"
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    log() { printf '%s: %s\n' "$1" "$2" >&2; }
    memory_available() { printf 'false\n'; }

    init_state >/dev/null || exit 1
    printf '{"workflow":"embrace","status":"in_progress","phases":{}}\n' > "$SESSION_FILE"
    mkdir "$OCTOPUS_WORKFLOW_STATE_DIR/STATE.md" || exit 1

    save_session_checkpoint probe completed result.md >"$sandbox/checkpoint.out" 2>"$sandbox/checkpoint.err" || exit 1
    complete_session >"$sandbox/complete.out" 2>"$sandbox/complete.err" || exit 1

    jq -e '.status == "completed" and .phases.probe.output == "result.md"' "$SESSION_FILE" >/dev/null &&
        jq -e '.current_workflow == "completed" and .metrics.phases_completed == 1' "$STATE_FILE" >/dev/null &&
        grep -Fq 'WARN: Could not refresh the workflow state report (STATE.md).' "$sandbox/checkpoint.err" &&
        grep -Fq 'WARN: Could not refresh the workflow state report (STATE.md).' "$sandbox/complete.err"
); then
    test_pass
else
    test_fail "a failed Markdown refresh went unreported or prevented the session from being saved"
fi

test_summary
)
group_status=$?
set -e
record_group session-state-resilience "$group_status"

# Debug freeze state
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Execute the documented freeze activation against synthetic state only.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "debug freeze state admission"

if ! command -v python3 >/dev/null 2>&1; then
    test_case "Python required by freeze enforcement is available"
    test_fail "python3 unavailable"
    test_summary
    exit 1
fi

# The override permits meaningful baseline/mutation controls without source edits.
DEBUG_TEST_ROOT="${OCTOPUS_DEBUG_FREEZE_TEST_ROOT:-$PROJECT_ROOT}"
probe_results="$TEST_TMP_DIR/probe-results.tsv"
python3 - "$DEBUG_TEST_ROOT" "$PROJECT_ROOT" >"$probe_results" <<'PYTEST'
import json
import os
from pathlib import Path
import re
import signal
import stat
import subprocess
import sys
import tempfile
import uuid

source = Path(sys.argv[1])
hook = Path(sys.argv[2]) / "hooks/freeze-check.sh"
bash = os.environ.get("BASH", "/bin/bash")
mirrors = [".claude/skills/skill-debug/SKILL.md", "skills/skill-debug/SKILL.md"]

with tempfile.TemporaryDirectory(prefix="octo-debug-freeze-test-", dir=os.environ.get("TEST_TMP_DIR")) as tmp:
    root = Path(tmp).resolve()
    state_dir = root / "guard-state"
    state_dir.mkdir()
    cleanup_manifest = Path(os.environ["OCTO_FREEZE_CLEANUP_MANIFEST"])
    active_worker = [None]

    def register_cleanup_path(path_obj):
        with cleanup_manifest.open("a", encoding="utf-8") as mf:
            mf.write(str(path_obj) + "\n")
            mf.flush()

    def stop_active_worker():
        w = active_worker[0]
        if w is not None and w.poll() is None:
            try:
                os.killpg(w.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            try:
                w.wait(timeout=2)
            except Exception:
                pass
        active_worker[0] = None

    def handle_cancel(signum, _frame):
        stop_active_worker()
        raise SystemExit(128 + signum)

    for _sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(_sig, handle_cancel)

    module = root / "module"
    module.mkdir()
    other = root / "other"
    other.mkdir()
    for mirror in mirrors:
        text = (source / mirror).read_text()
        section = text.split("## Scoped freeze guard", 1)[1]
        code = re.search(r"```bash\n(.*?)\n```", section, re.S).group(1)
        for case in ["missing-id", "empty-ids", "legacy-only-id",
                     "empty-current-legacy-id", "codex-session", "codex-task", "codex-session-no-input",
                     "codex-task-no-input", "codex-session-other-input", "absent", "valid-existing", "opaque-existing", "empty-regular",
                     "filled-symlink", "empty-symlink", "dangling-symlink",
                     "directory", "fifo", "race-regular", "race-symlink",
                     "race-fifo", "race-symlink-fifo", "missing-python"]:
            sid = "regression-" + uuid.uuid4().hex
            legacy_sid = "legacy-" + uuid.uuid4().hex
            state = state_dir / ("octopus-freeze-" + sid + ".txt")
            legacy = state_dir / ("octopus-freeze-" + legacy_sid + ".txt")
            target = root / uuid.uuid4().hex
            marker = "SYNTHETIC_NONSECRET_" + sid
            env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(source), CLAUDE_CODE_SESSION_ID=sid,
                       CLAUDE_SESSION_ID=legacy_sid, OCTOPUS_HOST="claude",
                       OCTOPUS_GUARD_STATE_DIR=str(state_dir))
            env.pop("CLAUDE_CODE_SESSION", None)
            for key in ("CODEX_SESSION_ID", "CODEX_TASK_ID", "CODEX_PLUGIN_ROOT", "CODEX_SANDBOX", "CODEX_HOME", "PLUGIN_ROOT"):
                env.pop(key, None)
            if case.startswith("codex-"):
                for key in ("OCTOPUS_HOST", "CLAUDE_CODE_SESSION_ID", "CLAUDE_SESSION_ID", "CLAUDE_PLUGIN_ROOT"):
                    env.pop(key, None)
                env["CODEX_PLUGIN_ROOT"] = str(source)
                env["CODEX_SESSION_ID" if case.startswith("codex-session") else "CODEX_TASK_ID"] = sid
            missing_id = case in ("missing-id", "empty-ids")
            if missing_id:
                env.pop("CLAUDE_CODE_SESSION_ID", None)
                env.pop("CLAUDE_SESSION_ID", None)
                if case == "empty-ids":
                    env.update(CLAUDE_CODE_SESSION_ID="", CLAUDE_SESSION_ID="")
            elif case in ("legacy-only-id", "empty-current-legacy-id"):
                env.pop("CLAUDE_CODE_SESSION_ID", None)
                env["CLAUDE_SESSION_ID"] = sid
                if case == "empty-current-legacy-id":
                    env["CLAUDE_CODE_SESSION_ID"] = ""
            prelude = ""
            original = None
            pid_state = None
            pid_state_owned = False
            trace = root / uuid.uuid4().hex
            env["FREEZE_PROBE_PATH"] = str(trace)
            register_cleanup_path(state)
            register_cleanup_path(legacy)
            try:
                if case == "valid-existing":
                    state.write_text(str(other) + "\n")
                elif case == "opaque-existing":
                    state.write_text(marker + "\n")
                elif case == "empty-regular":
                    state.write_text("")
                elif case in ("filled-symlink", "empty-symlink"):
                    original = marker + "\n" if case == "filled-symlink" else ""
                    target.write_text(original)
                    state.symlink_to(target)
                elif case == "dangling-symlink":
                    state.symlink_to(target)
                elif case == "directory":
                    state.mkdir()
                elif case == "fifo":
                    os.mkfifo(state)
                elif case.startswith("race-"):
                    if case == "race-symlink-fifo":
                        os.mkfifo(target)
                    else:
                        original = marker + "\n"
                        target.write_text(original)
                    env["RACE_TARGET"] = str(target)
                    # umask runs after absent admission and before exclusive open.
                    actions = {
                        "race-regular": 'printf "%s\\n" SYNTHETIC_PRESEEDED > "$_OCTO_FREEZE_FILE"',
                        "race-symlink": 'ln -s "$RACE_TARGET" "$_OCTO_FREEZE_FILE"',
                        "race-fifo": 'mkfifo "$_OCTO_FREEZE_FILE"',
                        "race-symlink-fifo": 'ln -s "$RACE_TARGET" "$_OCTO_FREEZE_FILE"',
                    }
                    prelude = "umask() { " + actions[case] + '; builtin umask "$@"; }\n'
                elif case == "missing-python":
                    env["PATH"] = str(root / "missing-path")

                # Release this owned probe only after checking its synthetic PID path.
                admission = 'read -r _activate\ntrap \'printf "%s" "${_OCTO_FREEZE_FILE-}" > "$FREEZE_PROBE_PATH"\' EXIT\n'
                worker = subprocess.Popen([bash, "-c", admission + prelude + code.replace(
                    "<module-directory>", str(module))], env=env,
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                    start_new_session=True)
                active_worker[0] = worker
                try:
                    pid_state = state_dir / ("octopus-freeze-" + str(worker.pid) + ".txt")
                    if missing_id and (pid_state.exists() or pid_state.is_symlink()):
                        os.killpg(worker.pid, signal.SIGKILL)
                        worker.communicate()
                        raise AssertionError("PID fixture already exists; refused to touch it")
                    pid_state_owned = missing_id
                    if pid_state_owned:
                        register_cleanup_path(pid_state)
                    stdout, stderr = worker.communicate("\n", timeout=2)
                    active_worker[0] = None
                except subprocess.TimeoutExpired:
                    # The new session's group contains only this probe and its children.
                    try:
                        os.killpg(worker.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    worker.communicate()
                    raise AssertionError("activation blocked on synthetic state")
                proc = subprocess.CompletedProcess(worker.args, worker.returncode,
                                                   stdout, stderr)

                assert marker not in proc.stdout + proc.stderr, "state content disclosed"
                assert not legacy.exists(), "legacy ID overrode current Claude session ID"
                if missing_id:
                    assert proc.returncode != 0, "missing shared ID admitted"
                    assert "requires a stable host session ID" in proc.stderr
                    assert trace.read_text() == "", "state path selected without shared ID"
                    assert not state.exists() and not pid_state.exists(), "unenforced state created"
                elif case in ("absent", "legacy-only-id", "empty-current-legacy-id", "codex-session", "codex-task",
                              "codex-session-no-input", "codex-task-no-input", "codex-session-other-input"):
                    assert proc.returncode == 0, proc.stderr
                    assert state.read_text() == str(module) + "\n", (
                        "synthetic expected=" + repr(str(module) + "\n")
                        + " actual=" + repr(state.read_text()))
                    assert state.stat().st_mode & 0o777 == 0o600
                    payload_data = {"session_id": sid, "tool_name": "Edit", "tool_input": {
                        "file_path": str(other / "outside.py")}, "cwd": str(root)}
                    if case.endswith("-no-input"):
                        payload_data.pop("session_id")
                    elif case.endswith("-other-input"):
                        payload_data["session_id"] = "unrelated-" + uuid.uuid4().hex
                    payload = json.dumps(payload_data)
                    enforced = subprocess.run([bash, str(hook)], input=payload,
                        env=env, capture_output=True, text=True, timeout=5)
                    assert enforced.returncode == 0
                    assert '"permissionDecision":"deny"' in enforced.stdout, "outside edit escaped freeze"
                    payload_data["tool_input"]["file_path"] = str(module / "inside.py")
                    allowed = subprocess.run([bash, str(hook)], input=json.dumps(payload_data),
                        env=env, capture_output=True, text=True, timeout=5)
                    assert allowed.returncode == 0
                    assert '"permissionDecision":"deny"' not in allowed.stdout, "inside edit blocked"
                elif case in ("valid-existing", "opaque-existing"):
                    assert proc.returncode == 0, proc.stderr
                    expected = str(other) + "\n" if case == "valid-existing" else marker + "\n"
                    assert state.read_text() == expected
                    assert proc.stdout == "Freeze already active; left unchanged.\n"
                else:
                    assert proc.returncode != 0, "unsafe/existing raced state admitted"
                    if case == "empty-regular":
                        assert state.read_text() == ""
                    elif case == "dangling-symlink":
                        assert not target.exists()
                    elif case == "race-regular":
                        assert state.read_text() == "SYNTHETIC_PRESEEDED\n"
                    elif case == "missing-python":
                        assert not state.exists()
                    if original is not None:
                        assert target.read_text() == original, "synthetic target overwritten"
                print("PASS\t" + mirror + ": " + case)
            except Exception as error:
                print("FAIL\t" + mirror + ": " + case + ": " + str(error))
            finally:
                stop_active_worker()
                if state.is_dir() and not state.is_symlink():
                    state.rmdir()
                else:
                    state.unlink(missing_ok=True)
                legacy.unlink(missing_ok=True)
                if pid_state_owned and pid_state is not None and pid_state.exists():
                    info = pid_state.lstat()
                    if stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1:
                        pid_state.unlink()
PYTEST

while IFS="$(printf '\t')" read -r result label; do
    test_case "$label"
    if [[ "$result" == "PASS" ]]; then
        test_pass
    else
        test_fail "$label"
    fi
done < "$probe_results"
test_summary
)
group_status=$?
set -e
record_group debug-freeze-state "$group_status"

(( group_failures == 0 ))
