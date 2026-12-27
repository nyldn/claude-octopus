#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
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

# Compound init
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "compound init model resolution"

export PLUGIN_DIR="$PROJECT_ROOT"
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
export OCTOPUS_STATE_DIR="$TEST_TMP_DIR/state"
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export OCTOPUS_REVIEWER_FLIP=codex OCTOPUS_ROUTING_POLICY=off
mkdir -p "$WORKSPACE_DIR"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/agent-utils.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
# Disable only persistent caching; exercise the real provider and model resolvers.
octo_model_cache_file() { return 1; }
# shellcheck disable=SC2034
SUPPORTS_SONNET_5=true
# shellcheck disable=SC2034
SUPPORTS_OPUS_5=true
unset OCTOPUS_CODEX_MODEL OCTOPUS_CLAUDE_MODEL OCTOPUS_OPUS_MODEL CLAUDE_MODEL
printf '%s\n' '{"routing":{"roles":{},"phases":{}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
INIT_BLOCK="$(awk '/^    init-workflow\)/ {active=1; next} active && /^[[:space:]]*;;$/ {exit} active {print}' "$PROJECT_ROOT/scripts/orchestrate.sh")"
bundle() { ( eval "$INIT_BLOCK" ); }

assert_models() {
    local description="$1" expression="$2" data="$3"
    test_case "$description"
    if jq -e "$expression" <<< "$data" >/dev/null; then test_pass; else test_fail "incorrect summary: $data"; fi
}
assert_models "default summary distinguishes research, implementation and synthesis" \
    '.models.researcher == "default" and .models.implementer == "gpt-6.2-sol" and .models.reviewer == "gpt-6.2-sol" and .models.synthesizer == "claude-sonnet-5"' "$(bundle tangle)"

printf '%s\n' '{"routing":{"roles":{"implementer":{"provider":"claude","model":"claude-opus-5"}}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
assert_models "configured role provider and model reach the summary" \
    '.models.implementer == "claude-opus-5"' "$(bundle tangle)"

printf '%s\n' '{"routing":{"phases":{"tangle":{"provider":"codex","model":"gpt-6.1-terra"}}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
assert_models "phase routing uses the requested workflow" \
    '.models.implementer == "gpt-6.1-terra" and .models.synthesizer == "gpt-6.1-terra"' "$(bundle tangle)"
assert_models "environment model pin wins over configuration" \
    '.models.implementer == "gpt-5.6-luna"' "$(OCTOPUS_CODEX_MODEL=gpt-5.6-luna bundle tangle)"
assert_models "unresolvable provider is reported as unknown" \
    '.models.implementer == "unknown"' "$(OCTOPUS_TANGLE_CODING_AGENT=unregistered-provider bundle tangle)"
assert_models "develop alias honors Tangle coding and reasoning overrides" \
    '.models.implementer == "claude-opus-5" and .models.researcher == "claude-sonnet-5"' \
    "$(OCTOPUS_TANGLE_CODING_AGENT=claude-opus OCTOPUS_TANGLE_REASONING_AGENT=claude-sonnet bundle develop)"

# Keep every standalone orchestrator fixture independent of local providers.
export OCTOPUS_SKIP_PROVIDER_PROBES=true
command() {
    if [[ "$#" == 2 && "$1" == -v ]]; then
        case "$2" in
            codex|agy|claude) return 1 ;;
        esac
    fi
    builtin command "$@"
}
export -f command

test_case "the init-workflow command refuses to return a bundle when state initialization fails"
if (
    export HOME="$TEST_TMP_DIR/blocked-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    mkdir -p "$saved" || exit 1
    printf '%s\n' 'keep this file' > "$saved/sentinel" || exit 1
    if "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" init-workflow tangle \
        > "$HOME/bundle.json" 2> "$HOME/bundle.err"; then
        exit 1
    fi
    [[ ! -s "$HOME/bundle.json" ]] &&
        grep -Fq 'State destination is not a regular file:' "$HOME/bundle.err" &&
        grep -Fxq 'keep this file' "$saved/sentinel"
); then test_pass; else test_fail "the command hid a state initialization failure or returned a bundle"; fi

test_case "Discover commands stop before research when workflow state cannot be initialized"
if (
    export HOME="$TEST_TMP_DIR/blocked-discover"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    # No provider matches this allowlist, even when the command reaches preflight.
    export OCTO_ALLOWED_PROVIDERS=fixture-disabled
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    mkdir -p "$saved" || exit 1
    printf '%s\n' 'keep this file' > "$saved/sentinel" || exit 1
    for phase in discover research probe; do
        if "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.out" 2> "$HOME/$phase.err"; then
            exit 1
        fi
        grep -Fq 'State destination is not a regular file:' "$HOME/$phase.err" &&
            ! grep -Fq 'Phase 1: Parallel exploration' "$HOME/$phase.out" "$HOME/$phase.err" &&
            grep -Fxq 'keep this file' "$saved/sentinel" || exit 1
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.preview" 2>&1 &&
            grep -Fq '[DRY-RUN] Would probe:' "$HOME/$phase.preview" || exit 1
    done
); then test_pass; else test_fail "a Discover command ignored the state error or blocked a dry run"; fi

test_case "Develop commands stop before dispatch when workflow state cannot be initialized"
if (
    export HOME="$TEST_TMP_DIR/blocked-develop"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export OCTO_ALLOWED_PROVIDERS=fixture-disabled
    export OCTOPUS_TANGLE_RUN_WORKTREE=false OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE=false
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    mkdir -p "$saved" || exit 1
    printf '%s\n' 'keep this file' > "$saved/sentinel" || exit 1
    for phase in develop tangle; do
        if "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.out" 2>&1; then
            exit 1
        fi
        grep -Fq 'State destination is not a regular file:' "$HOME/$phase.out" &&
            ! grep -Fq 'Phase 3: Parallel development' "$HOME/$phase.out" &&
            grep -Fxq 'keep this file' "$saved/sentinel" || exit 1
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.preview" 2>&1 &&
            grep -Fq '[DRY-RUN] Would tangle:' "$HOME/$phase.preview" || exit 1
    done
); then test_pass; else test_fail "a Develop command ignored the state error or blocked a dry run"; fi

test_case "Deliver commands stop before dispatch when workflow state cannot be initialized"
if (
    export HOME="$TEST_TMP_DIR/blocked-deliver"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export OCTO_ALLOWED_PROVIDERS=fixture-disabled
    saved="$OCTOPUS_WORKFLOW_STATE_DIR/state.json"
    mkdir -p "$saved" || exit 1
    printf '%s\n' 'keep this file' > "$saved/sentinel" || exit 1
    for phase in deliver ink; do
        if "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.out" 2>&1; then
            exit 1
        fi
        grep -Fq 'State destination is not a regular file:' "$HOME/$phase.out" &&
            ! grep -Fq 'Phase 4: Finalizing delivery' "$HOME/$phase.out" &&
            grep -Fxq 'keep this file' "$saved/sentinel" || exit 1
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" "$phase" 'state check' \
            > "$HOME/$phase.preview" 2>&1 &&
            grep -Fq '[DRY-RUN] Would ink:' "$HOME/$phase.preview" || exit 1
    done
); then test_pass; else test_fail "a Deliver command ignored the state error or blocked a dry run"; fi

test_case "the init-workflow command emits one JSON bundle for new and existing state"
if (
    export HOME="$TEST_TMP_DIR/"'working "home"\path'
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export OCTOPUS_WORKSPACE="$HOME/workspace"
    mkdir -p "$HOME" || exit 1
    for state in new existing; do
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run --dir "$HOME" init-workflow tangle \
            > "$HOME/$state.json" 2> "$HOME/$state.err" &&
            jq -es --arg workspace "$OCTOPUS_WORKSPACE" --arg data "$CLAUDE_PLUGIN_DATA" '
                length == 1 and .[0].workflow == "tangle" and
                .[0].paths.workspace == $workspace and
                (.[0].paths.results | startswith($data + "/"))
            ' "$HOME/$state.json" >/dev/null &&
            jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null || exit 1
    done
); then test_pass; else test_fail "workflow initialization did not leave valid state and clean JSON output"; fi

test_case "init-workflow keeps its exit status and stdout contract when diagnostics cannot be written"
if (
    unset CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
    python3 -IB - "$TEST_TMP_DIR" "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" <<'PYTEST'
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
bash, orchestrator = sys.argv[2:]
for name, mode, corrupt, blocked in (
    ("first-run-hint", "writable", False, False),
    ("read-only-stderr", "read-only", False, False),
    ("closed-stderr", "closed-fd", False, False),
    ("closed-recovery-pipe", "closed-pipe", True, False),
    ("closed-failure-pipe", "closed-pipe", False, True),
):
    home = root / name
    state = home / "workflow" / "state.json"
    state.parent.mkdir(parents=True)
    if corrupt:
        state.write_text("corrupt state\n")
    if blocked:
        state.mkdir()
        (state / "sentinel").write_text("keep")
    env = dict(os.environ, HOME=str(home), CLAUDE_PLUGIN_DATA=str(home / "plugin-data"),
               OCTOPUS_WORKFLOW_STATE_DIR=str(state.parent))
    diagnostic_path = home / "diagnostics"
    if mode == "closed-pipe":
        reader, writer = os.pipe()
        os.close(reader)
        diagnostics = os.fdopen(writer, "wb")
    elif mode == "read-only":
        diagnostic_path.touch()
        diagnostics = diagnostic_path.open("r")
    else:
        diagnostics = diagnostic_path.open("w")
    command = [bash, orchestrator, "--dir", str(home), "init-workflow", "tangle"]
    if mode == "closed-fd":
        command = [bash, "-c", 'exec 2>&-; exec "$@"', "test", *command]
    with diagnostics:
        result = subprocess.run(
            command, cwd=home, env=env, stderr=diagnostics, stdout=subprocess.PIPE, timeout=30,
        )
    assert result.returncode == int(blocked), f"{name}: exit {result.returncode}"
    if blocked:
        assert not result.stdout, f"{name}: unexpected bundle"
        assert (state / "sentinel").read_text() == "keep", name
        continue
    try:
        bundle = json.loads(result.stdout)
    except (UnicodeDecodeError, ValueError) as exc:
        raise AssertionError(f"{name}: invalid bundle prefix {result.stdout[:160]!r}") from exc
    assert bundle["workflow"] == "tangle", name
    assert isinstance(json.loads(state.read_text()), dict), name
    if mode == "writable":
        assert "First time?" in (home / "diagnostics").read_text(), name
    if corrupt:
        archives = list(state.parent.glob("state.json.corrupt.*"))
        assert len(archives) == 1 and archives[0].read_text() == "corrupt state\n", name
PYTEST
); then test_pass; else test_fail "a diagnostics sink changed initialization or its response"; fi

test_case "init-workflow keeps the plugin directory warning on stderr"
if (
    unset OCTOPUS_PROJECT_DIR CLAUDE_PROJECT_DIR
    export HOME="$TEST_TMP_DIR/plugin-directory-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    mkdir -p "$HOME" && cd "$PROJECT_ROOT" &&
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run init-workflow tangle \
            > "$HOME/bundle.json" 2> "$HOME/bundle.err" &&
        jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/bundle.json" >/dev/null &&
        grep -Fq 'orchestrate.sh invoked from inside the plugin install' "$HOME/bundle.err"
); then test_pass; else test_fail "the plugin directory warning was missing or polluted stdout"; fi

test_case "init-workflow forwards captured diagnostics on termination"
if (
    unset OCTOPUS_PROJECT_DIR CLAUDE_PROJECT_DIR
    export HOME="$TEST_TMP_DIR/terminated-init-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export TMPDIR="$HOME/tmp"
    mkdir -p "$TMPDIR" || exit 1
    cat > "$HOME/cancel-before-bundle.sh" <<'BASH_FIXTURE'
trap 'case "$BASH_COMMAND" in "jq -n --arg workflow "*) kill -TERM "$$" ;; esac' DEBUG
BASH_FIXTURE
    cd "$PROJECT_ROOT" || exit 1
    status=0
    BASH_ENV="$HOME/cancel-before-bundle.sh" \
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run init-workflow tangle \
        > "$HOME/bundle.json" 2> "$HOME/bundle.err" || status=$?
    [[ "$status" == 143 && ! -s "$HOME/bundle.json" ]] &&
        grep -Fq 'orchestrate.sh invoked from inside the plugin install' "$HOME/bundle.err" &&
        jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null &&
        ! compgen -G "$TMPDIR/claude-octopus.*" >/dev/null
); then test_pass; else test_fail "the signal discarded diagnostics, emitted a bundle, or leaked temporary files"; fi

test_case "init-workflow cleans up when interrupted at diagnostic handoff or during replay"
if (
    unset OCTOPUS_PROJECT_DIR CLAUDE_PROJECT_DIR
    export HOME="$TEST_TMP_DIR/interrupted-replay-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export TMPDIR="$HOME/tmp"
    mkdir -p "$TMPDIR" || exit 1
    cat > "$HOME/cancel-replay.sh" <<'BASH_FIXTURE'
interrupt_diagnostics() {
    touch "$HOME/replay-interrupted"
    kill -TERM "$$"
}
builtin trap 'if [[ "$INTERRUPT_AT" == repeat || "$INTERRUPT_AT" == before-cleanup ]] &&
    [[ "$BASH_COMMAND" == "jq -n --arg workflow "* ]]; then
    kill -TERM "$$"
fi' DEBUG
trap() {
    if [[ "$INTERRUPT_AT" == early-handoff && "$#" == 2 && "$2" == EXIT &&
          "$1" == 'octopus_orchestrator_handle_exit "$?"' ]]; then
        builtin trap 'early_exit_status=$?; interrupt_diagnostics; octopus_orchestrator_handle_exit "$early_exit_status"' EXIT
        return
    fi
    if [[ "$INTERRUPT_AT" == process-group-empty && "$#" == 2 && "$2" == EXIT &&
          "$1" == 'octopus_orchestrator_handle_exit "$?"' ]]; then
        builtin trap 'early_exit_status=$?; : > "$_octo_init_diagnostics_log"; octopus_orchestrator_handle_exit "$early_exit_status"' EXIT
        return
    fi
    builtin trap "$@"
    if [[ "$INTERRUPT_AT" == handoff || "$INTERRUPT_AT" == before-cleanup ||
          "$INTERRUPT_AT" == repeat-at-exit ]] &&
        [[ "$#" == 2 && "$1" == - && "$2" == EXIT &&
          -s "${OCTOPUS_TMP_DIR:-}/init-workflow.log" ]]; then
        interrupt_diagnostics
    fi
}
rm() {
    if [[ "$INTERRUPT_AT" == process-group* && "$#" == 2 && "$1" == -rf &&
          "$2" == "${OCTOPUS_TMP_DIR:-}" ]]; then
        touch "$HOME/replay-interrupted"
        "$BASH" -c 'kill -TERM -- "-$1"; shift; command rm "$@"' cleanup "$$" "$@"
        return
    fi
    if [[ "$INTERRUPT_AT" == repeat-at-exit && "$#" == 2 && "$1" == -rf &&
          "$2" == "${OCTOPUS_TMP_DIR:-}" && -f "$HOME/replay-interrupted" ]]; then
        interrupt_diagnostics
    fi
    command rm "$@"
}
python3() {
    if [[ "$INTERRUPT_AT" == replay || "$INTERRUPT_AT" == repeat ]] &&
        [[ "$#" == 3 && "$1" == -I && "$2" == - &&
          "$3" == 9 ]]; then
        if { : >&7; } 2>/dev/null; then
            touch "$HOME/response-still-open"
        fi
        interrupt_diagnostics
        return 0
    fi
    command python3 "$@"
}
BASH_FIXTURE
    cd "$PROJECT_ROOT" || exit 1
    for interrupt_at in early-handoff handoff replay repeat before-cleanup repeat-at-exit process-group process-group-empty; do
        rm -f "$HOME/replay-interrupted"
        status=0
        run=("$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run init-workflow tangle)
        if [[ "$interrupt_at" == process-group* ]]; then
            # Only the disposable orchestrator session receives the group signal.
            run=(python3 -I -c 'import subprocess, sys
result = subprocess.run(sys.argv[1:], start_new_session=True, timeout=30)
sys.exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)' "${run[@]}")
        fi
        INTERRUPT_AT="$interrupt_at" BASH_ENV="$HOME/cancel-replay.sh" "${run[@]}" \
            > "$HOME/bundle.json" 2> "$HOME/bundle.err" || status=$?
        [[ "$status" == 143 && -f "$HOME/replay-interrupted" ]] || exit 1
        if [[ -e "$HOME/response-still-open" ]]; then
            printf 'stdout remained open at diagnostic replay\n' >&2
            exit 1
        fi
        if [[ "$interrupt_at" == repeat || "$interrupt_at" == before-cleanup ]]; then
            [[ ! -s "$HOME/bundle.json" ]] || exit 1
        else
            jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/bundle.json" >/dev/null || exit 1
        fi
        if compgen -G "$TMPDIR/claude-octopus.*" >/dev/null; then
            printf 'diagnostic spool remained after %s interruption\n' "$interrupt_at" >&2
            exit 1
        fi
    done
); then test_pass; else test_fail "interrupting diagnostic replay lost the bundle or leaked temporary files"; fi

test_case "init-workflow completes with a full stderr pipe in CI"
if (
    unset OCTOPUS_PROJECT_DIR CLAUDE_PROJECT_DIR
    python3 -IB - "$TEST_TMP_DIR" "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" <<'PYTEST'
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
bash, orchestrator = sys.argv[2:]
plugin_root = Path(orchestrator).parent.parent
for blocked in (False, True):
    home = root / ("full-stderr-blocked" if blocked else "full-stderr-recovery")
    state = home / "workflow" / "state.json"
    state.parent.mkdir(parents=True)
    if blocked:
        state.mkdir()
        (state / "sentinel").write_text("keep")
    else:
        state.write_text("corrupt state\n")
    env = dict(os.environ, CI="true", GITHUB_ACTIONS="true", HOME=str(home),
               CLAUDE_PLUGIN_DATA=str(home / "plugin-data"),
               OCTOPUS_WORKFLOW_STATE_DIR=str(state.parent))
    reader, writer = os.pipe()
    try:
        os.set_blocking(writer, False)
        for chunk in (b"x" * 4096, b"x"):
            try:
                while True:
                    os.write(writer, chunk)
            except BlockingIOError:
                pass
        os.set_blocking(writer, True)
        result = subprocess.run(
            [bash, orchestrator, "--dir", str(home), "init-workflow", "tangle"],
            cwd=home if blocked else plugin_root, env=env, stderr=writer,
            stdout=subprocess.PIPE, timeout=20,
        )
        assert result.returncode == int(blocked), (blocked, result.returncode)
        if blocked:
            assert not result.stdout
            assert (state / "sentinel").read_text() == "keep"
        else:
            assert json.loads(result.stdout)["workflow"] == "tangle"
            assert isinstance(json.loads(state.read_text()), dict)
            archives = list(state.parent.glob("state.json.corrupt.*"))
            assert len(archives) == 1 and archives[0].read_text() == "corrupt state\n"
    finally:
        os.close(reader)
        os.close(writer)
PYTEST
); then test_pass; else test_fail "a full diagnostics pipe prevented initialization or its response"; fi

test_case "init-workflow completes when its local diagnostic log cannot be written"
if [[ ! -c /dev/full ]]; then
    test_skip "requires /dev/full"
elif (
    unset CI GITHUB_ACTIONS GITLAB_CI JENKINS_URL CLAUDE_CODE_DISABLE_BACKGROUND_TASKS
    export HOME="$TEST_TMP_DIR/unwritable-log-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    marker="$HOME/.claude-octopus/.config-reload-signal"
    mkdir -p "${marker%/*}" && touch "$marker" || exit 1
    mktemp() {
        local temp_path
        temp_path="$(command mktemp "$@")" || return 1
        if [[ "${1:-}" == -d && "${2:-}" == */claude-octopus.XXXXXX ]]; then
            ln -s /dev/full "$temp_path/init-workflow.log" || return 1
        fi
        printf '%s\n' "$temp_path"
    }
    export -f mktemp
    cd "$HOME" &&
        "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" init-workflow tangle > "$HOME/bundle.json" 2> "$HOME/bundle.err" &&
        jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/bundle.json" >/dev/null &&
        jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null &&
        [[ ! -e "$marker" ]]
); then test_pass; else test_fail "a local diagnostic write prevented the bundle or config reload"; fi

test_case "init-workflow continues and cleans up when the diagnostic log cannot be opened"
if (
    export HOME="$TEST_TMP_DIR/unopenable-log-home"
    export CLAUDE_PLUGIN_DATA="$HOME/plugin-data"
    export OCTOPUS_WORKFLOW_STATE_DIR="$HOME/workflow"
    export TMPDIR="$HOME/tmp"
    mkdir -p "$TMPDIR" || exit 1
    mktemp() {
        local temp_path
        temp_path="$(command mktemp "$@")" || return 1
        if [[ "${1:-}" == -d && "${2:-}" == "$TMPDIR"/claude-octopus.XXXXXX ]]; then
            mkdir "$temp_path/init-workflow.log" || return 1
        fi
        printf '%s\n' "$temp_path"
    }
    export -f mktemp
    cd "$HOME" || exit 1
    orchestrator="$PROJECT_ROOT/scripts/orchestrate.sh"
    "$BASH" "$orchestrator" init-workflow --help > "$HOME/help" 2> "$HOME/help.err" &&
        grep -Fq 'init-workflow [workflow]' "$HOME/help" &&
        "$BASH" "$orchestrator" init-workflow tangle > "$HOME/bundle.json" 2> "$HOME/bundle.err" &&
        jq -es 'length == 1 and .[0].workflow == "tangle"' "$HOME/bundle.json" >/dev/null &&
        jq -e 'type == "object"' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" >/dev/null || exit 1
    rm "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" && mkdir "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" || exit 1
    status=0
    "$BASH" "$orchestrator" init-workflow tangle > "$HOME/blocked.json" 2> "$HOME/blocked.err" || status=$?
    shopt -s nullglob
    remaining=("$TMPDIR"/claude-octopus.*)
    [[ "$status" == 1 && ! -s "$HOME/blocked.json" && "${#remaining[@]}" == 0 ]]
); then test_pass; else test_fail "a diagnostic log open failure changed the response or leaked temporary files"; fi

test_summary
)
group_status=$?
set -e
record_group compound-init "$group_status"

# Local issue initialization
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "local issue initialization"

for entry in .claude/skills/skill-issues skills/skill-issues codex-skills/skill-issues; do
    test_case "$entry creates a complete ledger and preserves an existing one"
    if python3 - "$PROJECT_ROOT" "$entry" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

root, entry, temp_root = sys.argv[1:]
skill = (Path(root) / entry / "SKILL.md").read_text(encoding="utf-8")
initializer = skill.split("### Initialize ISSUES.md\n", 1)[1].split("```bash\n", 1)[1].split("\n```", 1)[0]
template_path = Path("config/templates/ISSUES.md.template")
template = (Path(root) / template_path).read_text(encoding="utf-8")

with tempfile.TemporaryDirectory(dir=temp_root) as directory:
    work = Path(directory)
    plugins = [work / "plugin", work / "installed plugin"]
    for plugin in plugins:
        packed_template = plugin / template_path
        packed_template.parent.mkdir(parents=True)
        shutil.copyfile(Path(root) / template_path, packed_template)
    for project_name, plugin in [
        ("ordinary-project", plugins[0]),
        ("Design & QA\\tools", plugins[1]),
        ("Design\nQA", plugins[1]),
    ]:
        project = work / project_name
        project.mkdir()
        env = {"HOME": str(work), "PATH": os.environ["PATH"]}
        root_var = "CODEX_PLUGIN_ROOT" if entry.startswith("codex-skills") else "CLAUDE_PLUGIN_ROOT"
        env[root_var] = str(plugin)
        ledger = project / ".octo/ISSUES.md"
        result = subprocess.run(["bash", "-ec", initializer], cwd=project, env=env, capture_output=True, text=True)
        expected = template.replace("{{PROJECT_NAME}}", project_name.replace("\n", " "))
        if result.returncode or not ledger.exists() or ledger.read_text(encoding="utf-8") != expected:
            print(f"{project_name!r}: did not render the complete ledger: {result.stderr}", file=sys.stderr)
            sys.exit(1)
        ledger.write_text("Existing issues\n", encoding="utf-8")
        subprocess.run(["bash", "-ec", initializer], cwd=project, env=env, check=True)
        if ledger.read_text(encoding="utf-8") != "Existing issues\n":
            sys.exit("repeat initialization overwrote existing issues")

    missing = work / "missing-template"
    missing.mkdir()
    packed_template.unlink()
    result = subprocess.run(["bash", "-ec", initializer], cwd=missing, env=env, capture_output=True, text=True)
    if result.returncode == 0 or (missing / ".octo/ISSUES.md").exists():
        sys.exit("missing template did not fail cleanly")
PY
    then
        test_pass
    else
        test_fail "the issue initializer did not preserve the ledger contract"
    fi

    test_case "$entry allocates the next real issue ID across both ledger tables"
    if python3 - "$PROJECT_ROOT/$entry/SKILL.md" "$PROJECT_ROOT/config/templates/ISSUES.md.template" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import subprocess
import sys
import tempfile

skill, template = (Path(path).read_text(encoding="utf-8") for path in sys.argv[1:3])
recipe = skill.split("## ID Generation Algorithm\n", 1)[1].split("```bash\n", 1)[1].split("\n```", 1)[0]
date = "date() { printf '20260203\\n'; }\n"
open_row = "| ISS-20260203-{} | high | integration | {} | 2026-02-03 | Develop |"
resolved_row = "| ISS-20260203-{} | high | integration | Fixed | 2026-02-03 | 2026-02-03 | Done |"

with tempfile.TemporaryDirectory(dir=sys.argv[3]) as directory:
    ledger = Path(directory, ".octo/ISSUES.md")
    ledger.parent.mkdir()
    for open_issues, resolved_issues, notes, next_id in [
        ("", "", "", "001"),
        (open_row.format("003", "See ISS-20260203-898"), "", "", "004"),
        (open_row.format("128", "Pending"), resolved_row.format("005"), "", "129"),
        (open_row.format("999", "Pending"), resolved_row.format("1000"), "", "1001"),
        (open_row.format("003", "Pending"), "", "\n## Notes\n| ISS-20260203-999 | Reference |\n", "004"),
    ]:
        content = template.replace("| <!-- Issues will be appended here --> |", open_issues)
        content = content.replace("| <!-- Resolved issues moved here --> |", resolved_issues) + notes
        for newline in ("\n", "\r\n"):
            before = content.replace("\n", newline).encode()
            ledger.write_bytes(before)
            result = subprocess.run(["bash", "-c", date + recipe], cwd=directory, capture_output=True, text=True)
            assert result.returncode == 0 and result.stdout == f"ISS-20260203-{next_id}\n", result
            assert ledger.read_bytes() == before

    for date_recipe in ("date() { return 1; }\n", date):
        if date_recipe == date:
            ledger.unlink()
        result = subprocess.run(["bash", "-c", date_recipe + recipe], cwd=directory, capture_output=True, text=True)
        assert result.returncode != 0 and not result.stdout, result
PY
    then
        test_pass
    else
        test_fail "the issue ID recipe generated an invalid sequence or changed the ledger"
    fi
done

test_summary
)
group_status=$?
set -e
record_group local-issue-initialization "$group_status"

# Local issue resolution
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "local issue resolution"

for entry in .claude/skills/skill-issues skills/skill-issues codex-skills/skill-issues; do
    test_case "$entry resolves only an exact ID in the Open Issues table"
    if python3 - "$PROJECT_ROOT/$entry/SKILL.md" "$PROJECT_ROOT/config/templates/ISSUES.md.template" "$TEST_TMP_DIR" <<'PY'
from pathlib import Path
import os
import subprocess
import sys
import tempfile

skill, template = (Path(path).read_text() for path in sys.argv[1:3])
resolve_steps = skill.split("### 3. Resolve Issue\n", 1)[1]
check_issue = resolve_steps.split("```bash\n", 1)[1].split("\n```", 1)[0]
issue_id = "ISS-20260203-001"
cases = [
    ("open", issue_id, f"| {issue_id} | high | integration | Login fails | 2026-02-03 | Develop |", "", True),
    ("open with long sequence", issue_id + "0", f"| {issue_id}0 | high | integration | Login fails | 2026-02-03 | Develop |", "", True),
    ("resolved only", issue_id, "", f"| {issue_id} | high | integration | Login fails | 2026-02-03 | 2026-02-04 | Fixed |", False),
    ("similarly named open ID", issue_id, f"| {issue_id}0 | high | integration | Login fails | 2026-02-03 | Develop |", "", False),
    ("ID in another issue's description", issue_id, f"| ISS-20260203-002 | high | integration | Follow up {issue_id} | 2026-02-03 | Develop |", "", False),
    ("ID in notes", issue_id, "", f"\n## Notes\n\n| {issue_id} | Historical reference |", False),
    ("nested subsection", issue_id, f"\n### References\n\n| {issue_id} | Historical reference |", "", False),
    ("separate reference table", issue_id, f"\n| ID | Note |\n|----|------|\n| {issue_id} | Historical reference |", "", False),
    ("matching row after prose", issue_id, f"\nHistorical reference:\n\n| {issue_id} | Historical reference |", "", False),
    ("table header", "ID", "", "", False),
    ("table separator", "----", "", "", False),
    ("short date", "ISS-2026020-001", "| ISS-2026020-001 | high | integration | Invalid date width | 2026-02-03 | Develop |", "", False),
    ("short sequence", "ISS-20260203-01", "| ISS-20260203-01 | high | integration | Invalid sequence width | 2026-02-03 | Develop |", "", False),
]

failed = False
with tempfile.TemporaryDirectory(dir=sys.argv[3]) as workdir:
    state = Path(workdir) / ".octo"
    state.mkdir()
    for name, requested_id, open_rows, resolved_rows, should_succeed in cases:
        ledger = template.replace("| <!-- Issues will be appended here --> |", open_rows)
        ledger = ledger.replace("| <!-- Resolved issues moved here --> |", resolved_rows)
        for newline in ("\n", "\r\n"):
            (state / "ISSUES.md").write_bytes(ledger.replace("\n", newline).encode())
            result = subprocess.run(
                ["bash", "-c", check_issue], cwd=workdir,
                env={"ISSUE_ID": requested_id, "PATH": os.environ.get("PATH", os.defpath)},
                capture_output=True, text=True,
            )
            if (result.returncode == 0) != should_succeed:
                print(f"{name} with {newline!r}: unexpected status {result.returncode}", file=sys.stderr)
                failed = True
sys.exit(failed)
PY
    then
        test_pass
    else
        test_fail "the Resolve issue recipe accepted an invalid match or rejected an open issue"
    fi
done

test_summary
)
group_status=$?
set -e
record_group local-issue-resolution "$group_status"

(( group_failures == 0 ))
