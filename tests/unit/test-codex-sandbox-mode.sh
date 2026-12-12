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

# Codex sandbox mode
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Codex sandbox mode dispatch"

log() { :; }
migrate_provider_config() { :; }
resolve_octopus_model() { echo "test-model"; }
export _BARE_OPT=""
export OCTOPUS_PLATFORM="${OCTOPUS_PLATFORM:-Linux}"
export PLUGIN_DIR="${PLUGIN_DIR:-$PROJECT_ROOT}"

source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

test_case "danger-full-access sandbox is accepted for codex dispatch"
export OCTOPUS_CODEX_SANDBOX=danger-full-access
cmd="$(get_agent_command codex tangle implementer)"
if [[ "$cmd" == *"--sandbox danger-full-access"* ]]; then
    test_pass
else
    test_fail "expected danger-full-access sandbox, got: $cmd"
fi

test_case "invalid codex sandbox falls back to workspace-write"
export OCTOPUS_CODEX_SANDBOX=invalid-mode
cmd="$(get_agent_command codex tangle implementer)"
if [[ "$cmd" == *"--sandbox workspace-write"* ]]; then
    test_pass
else
    test_fail "expected workspace-write fallback, got: $cmd"
fi

# Issue #746: `codex exec review` has no --sandbox flag, so the seat used to
# silently inherit sandbox_mode from ~/.codex/config.toml regardless of
# OCTOPUS_CODEX_SANDBOX. It must thread the resolved sandbox through -c
# sandbox_mode=... instead.
test_case "codex-review threads OCTOPUS_CODEX_SANDBOX via -c sandbox_mode"
export OCTOPUS_CODEX_SANDBOX=read-only
cmd="$(get_agent_command codex-review tangle reviewer)"
if [[ " $cmd " == *" -c sandbox_mode=read-only "* ]]; then
    test_pass
else
    test_fail "expected -c sandbox_mode=read-only, got: $cmd"
fi

test_case "codex-review defaults to workspace-write when unset"
unset OCTOPUS_CODEX_SANDBOX
cmd="$(get_agent_command codex-review tangle reviewer)"
if [[ " $cmd " == *" -c sandbox_mode=workspace-write "* ]]; then
    test_pass
else
    test_fail "expected -c sandbox_mode=workspace-write default, got: $cmd"
fi

test_case "codex-review never passes bare --sandbox (unsupported by codex exec review)"
export OCTOPUS_CODEX_SANDBOX=danger-full-access
cmd="$(get_agent_command codex-review tangle reviewer)"
if [[ " $cmd " != *" --sandbox "* ]]; then
    test_pass
else
    test_fail "codex-review must not pass --sandbox, got: $cmd"
fi

# `codex exec review` takes its custom review instructions as a positional
# argument, where `-` means stdin. Dispatch pipes the prompt on stdin, so
# without the trailing `-` codex sees neither a review target nor instructions
# and exits 1 with "Specify --uncommitted, --base, --commit, or provide custom
# review instructions". That made codex-review unusable as a fallback for
# text-review roles such as the Tangle decomposition adequacy gate.
test_case "codex-review reads review instructions from stdin via trailing -"
unset OCTOPUS_CODEX_SANDBOX
cmd="$(get_agent_command codex-review tangle reviewer)"
if [[ "$cmd" == *" -" ]]; then
    test_pass
else
    test_fail "expected command to end with ' -' so codex reads stdin, got: $cmd"
fi

test_summary
)
group_status=$?
set -e
record_group codex-sandbox-mode "$group_status"

# Codex sandbox persistence
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Regression coverage for issue #648: restricted Codex hosts must not let
# optional Octopus persistence block an otherwise healthy provider call.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Codex sandbox persistence degradation"

prepare_cleanup() {
    chmod u+w "$TEST_TMP_DIR/home/.claude-octopus" "$TEST_TMP_DIR/home" 2>/dev/null || true
    chmod -R u+w "$TEST_TMP_DIR" 2>/dev/null || true
}

cleanup_fixture() {
    prepare_cleanup
    cleanup_test_environment
}

after_all prepare_cleanup
trap cleanup_fixture EXIT

test_case "event logging fails open without stderr when its path is denied"
readonly_events="$TEST_TMP_DIR/readonly-events"
mkdir -p "$readonly_events/events.jsonl"
chmod 500 "$readonly_events"

set +e
(
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/events.sh"
    export OCTO_EVENT_LOG="$readonly_events/events.jsonl"
    octo_event_emit "sandbox.test" "host=codex"
) >"$TEST_TMP_DIR/event.stdout" 2>"$TEST_TMP_DIR/event.stderr"
event_rc=$?
set -e

if [[ "$event_rc" -eq 0 ]] && \
   [[ ! -s "$TEST_TMP_DIR/event.stdout" ]] && \
   [[ ! -s "$TEST_TMP_DIR/event.stderr" ]] && \
   [[ -d "$readonly_events/events.jsonl" ]]; then
    test_pass
else
    test_fail "optional event logging changed command behavior (rc=$event_rc, stderr=$(<"$TEST_TMP_DIR/event.stderr"))"
fi

test_case "debug mode emits one valid structured persistence diagnostic"
diagnostic_root="$TEST_TMP_DIR/state with spaces"
diagnostic_output=$( {
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/utils.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/state-root.sh"
    export OCTOPUS_PERSISTENCE_AVAILABLE=false
    export OCTOPUS_DEBUG=true
    export WORKSPACE_DIR="$diagnostic_root"
    octopus_persistence_diagnostic
    octopus_persistence_diagnostic
} 2>&1 )

diagnostic_lines=$(printf '%s\n' "$diagnostic_output" | wc -l | tr -d ' ')
if [[ "$diagnostic_lines" -eq 1 ]] && \
   [[ "$(printf '%s' "$diagnostic_output" | jq -r '.event')" == "persistence.disabled" ]] && \
   [[ "$(printf '%s' "$diagnostic_output" | jq -r '.state_root')" == "$diagnostic_root" ]]; then
    test_pass
else
    test_fail "debug persistence diagnostic was not one valid JSON record: $diagnostic_output"
fi

test_case "Codex host refuses an untracked provider call when state is denied"
fake_home="$TEST_TMP_DIR/home"
fake_bin="$TEST_TMP_DIR/bin"
project_dir="$TEST_TMP_DIR/project"
blocked_state_root="$fake_home/blocked-state-root"
mkdir -p "$fake_home/.claude-octopus" "$fake_bin" "$project_dir"
ln -s "$PROJECT_ROOT" "$fake_home/.claude-octopus/plugin"
: >"$blocked_state_root"

cat >"$fake_bin/claude" <<'FAKE_CLAUDE'
#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
    --version)
        echo "2.1.214 (Claude Code)"
        exit 0
        ;;
    --help)
        echo "--setting-sources <sources>"
        exit 0
        ;;
esac

if [[ " $* " != *" --setting-sources project,local "* ]]; then
    echo "nested Claude did not exclude user/plugin settings" >&2
    exit 42
fi

[[ -n "${FAKE_CLAUDE_MARKER:-}" ]] && : >"$FAKE_CLAUDE_MARKER"
cat >/dev/null
echo "SANDBOX_PROVIDER_OK"
FAKE_CLAUDE
chmod +x "$fake_bin/claude"

# Existing legacy layout, but denied by the outer host. The stable plugin link
# is created before permissions are removed so startup does not need to heal it.
chmod 500 "$fake_home" "$fake_home/.claude-octopus"
spawn_marker="$TEST_TMP_DIR/spawn-provider-invoked"

set +e
(
    cd "$project_dir"
    HOME="$fake_home" \
    PATH="$fake_bin:$PATH" \
    CLAUDE_PLUGIN_DATA="$blocked_state_root" \
    CI='' \
    GITHUB_ACTIONS='' \
    CODEX_SANDBOX=workspace-write \
    OCTOPUS_SKIP_PROVIDER_PROBES=true \
    OCTOPUS_DEBUG=false \
    FAKE_CLAUDE_MARKER="$spawn_marker" \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" spawn claude \
            "Reply exactly SANDBOX_PROVIDER_OK"
) >"$TEST_TMP_DIR/spawn.stdout" 2>"$TEST_TMP_DIR/spawn.stderr"
spawn_rc=$?
set -e

if [[ "$spawn_rc" -eq 130 ]]; then
    exit 130
fi
if [[ "$spawn_rc" -eq 74 ]] && [[ ! -e "$spawn_marker" ]] && \
   grep -Fq 'Unable to persist planned execution contract' "$TEST_TMP_DIR/spawn.stderr"; then
    test_pass
else
    test_fail "restricted Codex dispatch failed (rc=$spawn_rc, stderr=$(<"$TEST_TMP_DIR/spawn.stderr"))"
fi

test_case "dry run never invokes a provider when persistence is unavailable"
dry_run_marker="$TEST_TMP_DIR/dry-run-provider-invoked"
set +e
(
    cd "$project_dir"
    HOME="$fake_home" \
    PATH="$fake_bin:$PATH" \
    CLAUDE_PLUGIN_DATA="$blocked_state_root" \
    CI='' \
    GITHUB_ACTIONS='' \
    CODEX_SANDBOX=workspace-write \
    OCTOPUS_SKIP_PROVIDER_PROBES=true \
    OCTOPUS_DEBUG=false \
    FAKE_CLAUDE_MARKER="$dry_run_marker" \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" --dry-run spawn claude \
            "Do not execute this provider"
) >"$TEST_TMP_DIR/dry-run.stdout" 2>"$TEST_TMP_DIR/dry-run.stderr"
dry_run_rc=$?
set -e

if [[ "$dry_run_rc" -eq 130 ]]; then
    exit 130
fi
if [[ "$dry_run_rc" -eq 0 ]] && [[ ! -e "$dry_run_marker" ]]; then
    test_pass
else
    test_fail "dry run invoked the degraded provider (rc=$dry_run_rc)"
fi

test_case "degraded provider preserves the caller's disabled errexit state"
set +e
errexit_output=$(
    set +e
    source "$PROJECT_ROOT/scripts/lib/state-root.sh"
    # shellcheck disable=SC2034
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    run_with_timeout() { return 23; }
    export OCTOPUS_PERSISTENCE_AVAILABLE=false
    export OCTOPUS_DEBUG=false

    octopus_run_provider_without_persistence claude "provider failure" 30 "ignored-command" >/dev/null
    provider_rc=$?
    [[ $- != *e* ]] || exit 90
    printf 'provider_rc=%s' "$provider_rc"
)
errexit_shell_rc=$?
set -e

if [[ "$errexit_shell_rc" -eq 0 ]] && [[ "$errexit_output" == "provider_rc=23" ]]; then
    test_pass
else
    test_fail "degraded provider changed caller errexit (shell_rc=$errexit_shell_rc, output=$errexit_output)"
fi

test_case "synchronous provider path also refuses untracked execution"
set +e
sync_output=$(
    source "$PROJECT_ROOT/scripts/lib/state-root.sh"

    log() { printf '%s\n' "$2" >&2; }
    apply_persona() { printf '%s' "$2"; }
    get_persona_override() { return 1; }
    load_earned_skills() { :; }
    build_provider_context() { :; }
    sanitize_external_content() { printf '%s' "$1"; }
    enforce_context_budget() { printf '%s' "$1"; }
    get_agent_model() { echo "test-model"; }
    check_provider_health() { return 0; }
    get_agent_command() { echo "$fake_bin/claude --setting-sources project,local --print"; }
    # shellcheck disable=SC2034
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    run_with_timeout() { local _timeout="$1"; shift; "$@"; }

    export OCTOPUS_PERSISTENCE_AVAILABLE=false
    export OCTOPUS_DEBUG=false
    export RESULTS_DIR="$readonly_events"
    export WORKSPACE_DIR="$fake_home/.claude-octopus"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    run_agent_sync claude "Reply exactly SANDBOX_PROVIDER_OK" 30 reviewer review \
        2>"$TEST_TMP_DIR/sync.stderr"
)
sync_rc=$?
set -e

if [[ "$sync_rc" -eq 74 ]] && [[ -z "$sync_output" ]] && \
   grep -Fxc 'Persistence unavailable; refusing untracked provider dispatch for claude' \
       "$TEST_TMP_DIR/sync.stderr" >/dev/null; then
    test_pass
else
    test_fail "restricted synchronous dispatch failed (rc=$sync_rc, output=$sync_output, stderr=$(<"$TEST_TMP_DIR/sync.stderr"))"
fi

test_summary
)
group_status=$?
set -e
record_group codex-sandbox-persistence "$group_status"

(( group_failures == 0 ))
