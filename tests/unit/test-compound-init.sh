#!/usr/bin/env bash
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
SUPPORTS_SONNET_5=true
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
    python3 -I - "$TEST_TMP_DIR" "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" <<'PYTEST'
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
    python3 -I - "$TEST_TMP_DIR" "$BASH" "$PROJECT_ROOT/scripts/orchestrate.sh" <<'PYTEST'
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
