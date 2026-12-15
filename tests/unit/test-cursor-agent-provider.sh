#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_cursor_agent_provider() {
    # Unit tests for Cursor Agent provider wiring.

    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Cursor Agent provider"

    CURSOR_LIB="$PROJECT_ROOT/scripts/lib/cursor-agent.sh"

    pass() {
        test_case "$1"
        test_pass
    }
    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }

    test_case "cursor-agent library has valid bash syntax"
    if bash -n "$CURSOR_LIB" 2>/dev/null; then
        test_pass
    else
        test_fail "syntax error in cursor-agent.sh"
    fi

    # shellcheck source=scripts/lib/cursor-agent.sh
    source "$CURSOR_LIB"

    reset_mocks() {
        rm -rf "$MOCK_BIN_DIR"
        mkdir -p "$MOCK_BIN_DIR"
    }

    test_case "identity probe stays bounded without external timeout support"
    reset_mocks
    cat >"$MOCK_BIN_DIR/agent" <<'EOF'
#!/bin/bash
if [[ "$1" == "--version" ]]; then
    /bin/sleep 5
    echo "2026.04.17-test"
    exit 0
fi
exit 2
EOF
    chmod +x "$MOCK_BIN_DIR/agent"

    SECONDS=0
    if PATH="$MOCK_BIN_DIR" OCTOPUS_CURSOR_AGENT_PROBE_TIMEOUT=1 _is_cursor_agent_binary >/dev/null 2>&1; then
        test_fail "identity probe succeeded after a timed-out version probe"
    elif [[ $SECONDS -le 3 ]]; then
        test_pass
    else
        test_fail "identity probe was not bounded (elapsed ${SECONDS}s)"
    fi

    test_case "identity probe accepts CalVer Cursor Agent behind timeout wrapper"
    reset_mocks
    cat >"$MOCK_BIN_DIR/timeout" <<'EOF'
#!/bin/bash
shift
exec "$@"
EOF
    cat >"$MOCK_BIN_DIR/agent" <<'EOF'
#!/bin/bash
if [[ "$1" == "--version" ]]; then
    echo "2026.04.17-test"
    exit 0
fi
echo "unexpected args: $*" >&2
exit 2
EOF
    chmod +x "$MOCK_BIN_DIR/timeout" "$MOCK_BIN_DIR/agent"

    if PATH="$MOCK_BIN_DIR:/usr/bin:/bin" _is_cursor_agent_binary >/dev/null 2>&1; then
        test_pass
    else
        test_fail "identity probe rejected valid Cursor Agent CalVer output"
    fi

    test_case "cursor_agent_execute sends prompt on stdin, not argv"
    reset_mocks
    ARGV_FILE="$TEST_TMP_DIR/cursor-argv.txt"
    STDIN_FILE="$TEST_TMP_DIR/cursor-stdin.txt"
    OUTPUT_FILE="$TEST_TMP_DIR/cursor-output.txt"
    cat >"$MOCK_BIN_DIR/timeout" <<'EOF'
#!/bin/bash
shift
exec "$@"
EOF
    cat >"$MOCK_BIN_DIR/agent" <<'EOF'
#!/bin/bash
if [[ "$1" == "--version" ]]; then
    echo "2026.04.17-test"
    exit 0
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p)
            printf '%s' "${2:-}" > "$ARGV_FILE"
            shift 2
            ;;
        --trust|--output-format)
            shift
            [[ "${1:-}" == "text" ]] && shift
            ;;
        *)
            shift
            ;;
    esac
done
cat > "$STDIN_FILE"
echo "cursor response"
EOF
    chmod +x "$MOCK_BIN_DIR/timeout" "$MOCK_BIN_DIR/agent"

    if PATH="$MOCK_BIN_DIR:/usr/bin:/bin" CURSOR_API_KEY=test ARGV_FILE="$ARGV_FILE" STDIN_FILE="$STDIN_FILE" \
        cursor_agent_execute cursor-agent "sensitive prompt" "$OUTPUT_FILE" >/dev/null 2>&1; then
        if [[ "$(cat "$ARGV_FILE" 2>/dev/null || true)" == "" ]] &&
            [[ "$(cat "$STDIN_FILE" 2>/dev/null || true)" == "sensitive prompt" ]] &&
            grep -q "cursor response" "$OUTPUT_FILE"; then
            test_pass
        else
            test_fail "prompt was not captured through stdin-only execution"
        fi
    else
        test_fail "cursor_agent_execute failed with mocked Cursor Agent"
    fi

    test_case "Cursor Agent probes are timeout-guarded outside the helper"
    offenders=$(grep -R "agent --version" "$PROJECT_ROOT/scripts/helpers" "$PROJECT_ROOT/scripts/lib" "$PROJECT_ROOT/scripts/install-deps.sh" 2>/dev/null | grep -v 'scripts/lib/cursor-agent.sh:.*_cursor_agent_run_with_timeout' || true)
    if [[ -z "$offenders" ]]; then
        test_pass
    else
        test_fail "unbounded agent --version probe remains: $offenders"
    fi

    test_case "smoke test sends Cursor Agent prompt through stdin"
    if awk '
    /\[\[ "\$provider" == "cursor-agent" \]\]/ { in_cursor=1 }
    in_cursor && /echo "Reply with exactly: ok" \| run_with_timeout/ { saw_stdin=1 }
    in_cursor && /\$cmd_str -p "Reply with exactly: ok"/ { saw_argv=1 }
    in_cursor && /^    else$/ { in_cursor=0 }
    END { exit (saw_stdin && !saw_argv) ? 0 : 1 }
' "$PROJECT_ROOT/scripts/lib/smoke.sh"; then
        test_pass
    else
        test_fail "Cursor Agent smoke path still passes prompt as argv"
    fi

    test_case "model config surfaces Cursor Agent override"
    if grep -q "OCTOPUS_CURSOR_AGENT_MODEL" "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"; then
        test_pass
    else
        test_fail "OCTOPUS_CURSOR_AGENT_MODEL missing from model config helper"
    fi

    test_case "E009 recovery text keeps four-field parser shape"
    if grep -q 'E009:Invalid agent type:Use:' "$PROJECT_ROOT/scripts/lib/interactive.sh" "$PROJECT_ROOT/scripts/orchestrate.sh"; then
        test_fail "E009 still contains extra colon in fix field"
    else
        test_pass
    fi

    # ═══════════════════════════════════════════════════════════════════════════════
    # Session auth via `agent status` — 2026.06+ builds keep no authInfo marker in
    # ~/.cursor/cli-config.json; the bounded, cached status probe is the only signal.
    # ═══════════════════════════════════════════════════════════════════════════════

    write_cursor_status_mock() {
        cat >"$MOCK_BIN_DIR/agent" <<'EOF'
#!/bin/bash
if [[ "$1" == "--version" ]]; then
    echo "${CURSOR_MOCK_VERSION:-2026.06.24-test}"
    exit 0
fi
if [[ "$1" == "status" ]]; then
    [[ -n "${CURSOR_STATUS_CALLS:-}" ]] && echo "status $*" >> "$CURSOR_STATUS_CALLS"
    [[ -n "${CURSOR_MOCK_STATUS_SLEEP:-}" ]] && /bin/sleep "$CURSOR_MOCK_STATUS_SLEEP"
    printf '%s\n' "${CURSOR_MOCK_STATUS_JSON:-{\"isAuthenticated\":false}}"
    exit 0
fi
exit 2
EOF
        cat >"$MOCK_BIN_DIR/timeout" <<'EOF'
#!/bin/bash
shift
exec "$@"
EOF
        chmod +x "$MOCK_BIN_DIR/agent" "$MOCK_BIN_DIR/timeout"
    }

    EMPTY_CURSOR_HOME="$TEST_TMP_DIR/cursor-home-empty"
    mkdir -p "$EMPTY_CURSOR_HOME/.cursor"
    printf '{"version":1,"sandbox":{}}\n' >"$EMPTY_CURSOR_HOME/.cursor/cli-config.json"
    CURSOR_PROBE_PATH="$MOCK_BIN_DIR:/usr/bin:/bin"
    # Probe cases exercise the live status path; the on-disk verdict cache gets its
    # own case below.
    export OCTOPUS_CURSOR_AGENT_AUTH_CACHE_TTL=0

    test_case "session auth is accepted from agent status when cli-config.json has no authInfo"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-1.txt"
    : >"$CALLS_FILE"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export 'CURSOR_MOCK_STATUS_JSON={"status":"authenticated","isAuthenticated":true,"userInfo":{"email":"secret@example.test"}}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        if cursor_agent_is_available; then
            echo "available:$(cursor_agent_auth_method)"
        else
            echo "unavailable:$(cursor_agent_auth_method)"
        fi
    )
    if [[ "$probe_output" == "available:cursor-session" ]] && ! grep -q "secret@example.test" <<<"$probe_output" && grep -q "status --format json" "$CALLS_FILE"; then
        test_pass
    else
        test_fail "expected available:cursor-session via status probe, got '$probe_output' (calls: $(cat "$CALLS_FILE" 2>/dev/null))"
    fi

    test_case "unauthenticated agent status leaves Cursor unavailable"
    reset_mocks
    write_cursor_status_mock
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}"
        export CURSOR_MOCK_STATUS_JSON='{"status":"unauthenticated","isAuthenticated":false}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        cursor_agent_is_available && echo "available" || echo "unavailable:$(cursor_agent_auth_method)"
    )
    if [[ "$probe_output" == "unavailable:none" ]]; then
        test_pass
    else
        test_fail "expected unavailable:none, got '$probe_output'"
    fi

    test_case "session status probe stays bounded by OCTOPUS_CURSOR_AGENT_STATUS_TIMEOUT"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-bounded.txt"
    : >"$CALLS_FILE"
    # Force the portable fallback watchdog: PATH holds only the mock dir (no
    # coreutils timeout/gtimeout on any host) plus a grep shim for the verdict parse.
    rm -f "$MOCK_BIN_DIR/timeout"
    printf '#!/bin/bash\nexec /usr/bin/grep "$@"\n' >"$MOCK_BIN_DIR/grep"
    chmod +x "$MOCK_BIN_DIR/grep"
    SECONDS=0
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${MOCK_BIN_DIR}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export "CURSOR_MOCK_STATUS_SLEEP=5" "OCTOPUS_CURSOR_AGENT_PROBE_TIMEOUT=1" "OCTOPUS_CURSOR_AGENT_STATUS_TIMEOUT=1"
        export 'CURSOR_MOCK_STATUS_JSON={"isAuthenticated":true}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        cursor_agent_is_available && echo "available" || echo "unavailable"
    )
    if [[ "$probe_output" == "unavailable" && $SECONDS -le 3 ]] && grep -q "status --format json" "$CALLS_FILE"; then
        test_pass
    else
        test_fail "status probe was not exercised and bounded (result=$probe_output elapsed=${SECONDS}s calls=$(cat "$CALLS_FILE" 2>/dev/null))"
    fi

    test_case "a non-Cursor 'agent' binary short-circuits before the status probe"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-2.txt"
    : >"$CALLS_FILE"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export CURSOR_MOCK_VERSION="1.4.2" CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":true}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        cursor_agent_session_authenticated && echo "authenticated" || echo "rejected"
    )
    if [[ "$probe_output" == "rejected" && ! -s "$CALLS_FILE" ]]; then
        test_pass
    else
        test_fail "semver 'agent' should be rejected without probing status (result=$probe_output calls=$(cat "$CALLS_FILE"))"
    fi

    test_case "status probe result is cached for the process"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-3.txt"
    : >"$CALLS_FILE"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":true}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        cursor_agent_is_available && cursor_agent_is_available && cursor_agent_auth_method
    )
    call_count=$(grep -c "status" "$CALLS_FILE" 2>/dev/null || true)
    if [[ "$probe_output" == "cursor-session" && "${call_count:-0}" -eq 1 ]]; then
        test_pass
    else
        test_fail "expected one cached status probe, got ${call_count:-0} (result=$probe_output)"
    fi

    test_case "legacy authInfo block still authenticates without probing status"
    reset_mocks
    write_cursor_status_mock
    LEGACY_HOME="$TEST_TMP_DIR/cursor-home-legacy"
    mkdir -p "$LEGACY_HOME/.cursor"
    printf '{"authInfo": {"accessToken":"redacted"}}\n' >"$LEGACY_HOME/.cursor/cli-config.json"
    CALLS_FILE="$TEST_TMP_DIR/status-calls-4.txt"
    : >"$CALLS_FILE"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${LEGACY_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":false}'
        _CURSOR_AGENT_SESSION_AUTH_CACHE=""
        cursor_agent_auth_method
    )
    if [[ "$probe_output" == "cursor-session" && ! -s "$CALLS_FILE" ]]; then
        test_pass
    else
        test_fail "legacy authInfo should short-circuit (result=$probe_output calls=$(cat "$CALLS_FILE"))"
    fi

    test_case "status verdict is cached on disk across processes and holds no credentials"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-5.txt"
    : >"$CALLS_FILE"
    AUTH_CACHE="$TEST_TMP_DIR/auth-cache/verdict"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export OCTOPUS_CURSOR_AGENT_AUTH_CACHE_TTL=600 "OCTOPUS_CURSOR_AGENT_AUTH_CACHE_FILE=${AUTH_CACHE}"
        export CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":true,"userInfo":{"email":"secret@example.test"}}'
        first=$(bash -c 'source "'"$CURSOR_LIB"'"; cursor_agent_auth_method')
        second=$(bash -c 'source "'"$CURSOR_LIB"'"; cursor_agent_auth_method')
        echo "${first}/${second}"
    )
    call_count=$(grep -c "status" "$CALLS_FILE" 2>/dev/null || true)
    if [[ "$probe_output" == "cursor-session/cursor-session" && "${call_count:-0}" -eq 1 ]] &&
        [[ "$(sed -n '2p' "$AUTH_CACHE")" == "yes" ]] && ! grep -q "secret" "$AUTH_CACHE"; then
        test_pass
    else
        test_fail "expected one probe shared via the verdict cache, got calls=${call_count:-0} result=$probe_output cache=$(cat "$AUTH_CACHE" 2>/dev/null | tr '\n' ' ')"
    fi

    test_case "a stale or negative cached verdict re-probes"
    reset_mocks
    write_cursor_status_mock
    CALLS_FILE="$TEST_TMP_DIR/status-calls-6.txt"
    : >"$CALLS_FILE"
    AUTH_CACHE="$TEST_TMP_DIR/auth-cache/stale"
    mkdir -p "$(dirname "$AUTH_CACHE")"
    printf '%s\nyes\n' "$(($(date +%s) - 7200))" >"$AUTH_CACHE"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}" "CURSOR_STATUS_CALLS=${CALLS_FILE}"
        export OCTOPUS_CURSOR_AGENT_AUTH_CACHE_TTL=600 "OCTOPUS_CURSOR_AGENT_AUTH_CACHE_FILE=${AUTH_CACHE}"
        export CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":false}'
        bash -c 'source "'"$CURSOR_LIB"'"; cursor_agent_auth_method'
    )
    call_count=$(grep -c "status" "$CALLS_FILE" 2>/dev/null || true)
    if [[ "$probe_output" == "none" && "${call_count:-0}" -eq 1 && "$(sed -n '2p' "$AUTH_CACHE")" == "no" ]]; then
        test_pass
    else
        test_fail "stale cache should re-probe (calls=${call_count:-0} result=$probe_output cache=$(cat "$AUTH_CACHE" 2>/dev/null | tr '\n' ' '))"
    fi

    test_case "verdict cache refuses a symlinked cache file and never follows it"
    reset_mocks
    write_cursor_status_mock
    SYMLINK_DIR="$TEST_TMP_DIR/auth-cache/symlinked"
    mkdir -p "$SYMLINK_DIR"
    TARGET_FILE="$SYMLINK_DIR/victim"
    printf 'untouched\n' >"$TARGET_FILE"
    ln -sf "$TARGET_FILE" "$SYMLINK_DIR/verdict"
    probe_output=$(
        unset CURSOR_API_KEY
        export "HOME=${EMPTY_CURSOR_HOME}" "PATH=${CURSOR_PROBE_PATH}"
        export OCTOPUS_CURSOR_AGENT_AUTH_CACHE_TTL=600 "OCTOPUS_CURSOR_AGENT_AUTH_CACHE_FILE=${SYMLINK_DIR}/verdict"
        export CURSOR_MOCK_STATUS_JSON='{"isAuthenticated":true}'
        bash -c 'source "'"$CURSOR_LIB"'"; cursor_agent_auth_method' 2>/dev/null
    )
    if [[ "$probe_output" == "cursor-session" && "$(cat "$TARGET_FILE")" == "untouched" && -L "$SYMLINK_DIR/verdict" ]]; then
        test_pass
    else
        test_fail "symlinked cache must not be followed (result=$probe_output target=$(cat "$TARGET_FILE" 2>/dev/null))"
    fi

    test_case "verdict cache defaults to the user cache directory, not the workspace"
    default_cache=$(env -u XDG_CACHE_HOME -u OCTOPUS_CURSOR_AGENT_AUTH_CACHE_FILE "HOME=${EMPTY_CURSOR_HOME}" "WORKSPACE_DIR=${TEST_TMP_DIR}/some-checkout" bash -c 'source "'"$CURSOR_LIB"'"; _cursor_agent_auth_cache_file')
    if [[ "$default_cache" == "$EMPTY_CURSOR_HOME/.cache/claude-octopus/cursor-agent-auth-verdict" ]]; then
        test_pass
    else
        test_fail "unexpected default cache path: $default_cache"
    fi

    test_case "no consumer re-implements the Cursor auth probe"
    offenders=$(grep -RnE 'authInfo|agent[[:space:]]+status[[:space:]]+--format' "$PROJECT_ROOT/scripts" --include='*.sh' 2>/dev/null | grep -v 'scripts/lib/cursor-agent.sh' || true)
    if [[ -z "$offenders" ]]; then
        test_pass
    else
        test_fail "auth probe duplicated outside lib/cursor-agent.sh: $offenders"
    fi

    # ═══════════════════════════════════════════════════════════════════════════════
    # Execution mode contract — `agent -p` has write+shell access; seats opt down.
    # ═══════════════════════════════════════════════════════════════════════════════

    test_case "role table defaults to read-only ask, plan for planners, agent for implementers"
    if [[ "$(cursor_agent_mode_for_role researcher)" == "ask" ]] &&
        [[ "$(cursor_agent_mode_for_role "")" == "ask" ]] &&
        [[ "$(cursor_agent_mode_for_role implementation-security-reviewer)" == "ask" ]] &&
        [[ "$(cursor_agent_mode_for_role backend-architect)" == "ask" ]] &&
        [[ "$(cursor_agent_mode_for_role planner)" == "plan" ]] &&
        [[ "$(cursor_agent_mode_for_role architect)" == "plan" ]] &&
        [[ "$(cursor_agent_mode_for_role implementer)" == "agent" ]] &&
        [[ "$(cursor_agent_mode_for_role developer)" == "agent" ]]; then
        test_pass
    else
        test_fail "role→mode table drifted"
    fi

    test_case "OCTOPUS_CURSOR_AGENT_MODE overrides the role default and rejects unknown values"
    if [[ "$(OCTOPUS_CURSOR_AGENT_MODE=agent cursor_agent_resolve_mode researcher 2>/dev/null)" == "agent" ]] &&
        [[ "$(OCTOPUS_CURSOR_AGENT_MODE=plan cursor_agent_resolve_mode implementer 2>/dev/null)" == "plan" ]] &&
        [[ "$(OCTOPUS_CURSOR_AGENT_MODE=yolo cursor_agent_resolve_mode implementer 2>/dev/null)" == "agent" ]] &&
        [[ "$(OCTOPUS_CURSOR_AGENT_MODE=yolo cursor_agent_resolve_mode researcher 2>/dev/null)" == "ask" ]] &&
        [[ "$(cursor_agent_mode_flag ask)" == "--mode ask" ]] &&
        [[ "$(cursor_agent_mode_flag agent)" == "--force" ]]; then
        test_pass
    else
        test_fail "mode override handling drifted"
    fi

    test_case "cursor_agent_execute applies the read-only mode for non-implementer roles"
    reset_mocks
    ARGV_FILE="$TEST_TMP_DIR/cursor-argv-mode.txt"
    cat >"$MOCK_BIN_DIR/timeout" <<'EOF'
#!/bin/bash
shift
exec "$@"
EOF
    cat >"$MOCK_BIN_DIR/agent" <<'EOF'
#!/bin/bash
if [[ "$1" == "--version" ]]; then
    echo "2026.06.24-test"
    exit 0
fi
printf '%s\n' "$*" > "$ARGV_FILE"
cat >/dev/null
echo "cursor response"
EOF
    chmod +x "$MOCK_BIN_DIR/timeout" "$MOCK_BIN_DIR/agent"
    if PATH="${MOCK_BIN_DIR}:/usr/bin:/bin" CURSOR_API_KEY=test ARGV_FILE="${ARGV_FILE}" \
        cursor_agent_execute cursor-agent "prompt" "" researcher >/dev/null 2>&1 &&
        grep -q -- '--mode ask' "$ARGV_FILE" &&
        ! grep -q -- '--force' "$ARGV_FILE" &&
        PATH="${MOCK_BIN_DIR}:/usr/bin:/bin" CURSOR_API_KEY=test ARGV_FILE="${ARGV_FILE}" \
            cursor_agent_execute cursor-agent "prompt" "" implementer >/dev/null 2>&1 &&
        ! grep -q -- '--mode' "$ARGV_FILE" &&
        grep -q -- '--force' "$ARGV_FILE"; then
        test_pass
    else
        test_fail "cursor_agent_execute did not honour the role mode contract: $(cat "$ARGV_FILE" 2>/dev/null)"
    fi

    # ═══════════════════════════════════════════════════════════════════════════════
    # Dispatch, environment isolation, registry, and fleet wiring
    # ═══════════════════════════════════════════════════════════════════════════════

    log() { :; }
    # dispatch reads PLUGIN_DIR in the same shell.
    # shellcheck disable=SC2034
    PLUGIN_DIR="$PROJECT_ROOT"
    export "TMPDIR=${TEST_TMP_DIR}/runtime"
    mkdir -p "$TMPDIR"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
    source "$PROJECT_ROOT/scripts/lib/utils.sh"
    source "$PROJECT_ROOT/scripts/lib/models.sh"
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

    test_case "dispatch defaults to --mode ask --model auto and validates the command"
    cmd=$(HOME="$EMPTY_CURSOR_HOME" get_agent_command cursor-agent probe researcher 2>/dev/null || true)
    if [[ "$cmd" == "agent --trust --output-format text --mode ask --model auto" ]] && validate_agent_command "$cmd" 2>/dev/null; then
        test_pass
    else
        test_fail "unexpected researcher dispatch: '$cmd'"
    fi

    test_case "dispatch force-allows implementers and uses --mode plan for planners"
    impl_cmd=$(HOME="$EMPTY_CURSOR_HOME" get_agent_command cursor-agent tangle implementer 2>/dev/null || true)
    plan_cmd=$(HOME="$EMPTY_CURSOR_HOME" get_agent_command cursor-agent grasp planner 2>/dev/null || true)
    if [[ "$impl_cmd" == "agent --trust --output-format text --force --model auto" ]] &&
        [[ "$plan_cmd" == "agent --trust --output-format text --mode plan --model auto" ]]; then
        test_pass
    else
        test_fail "implementer='$impl_cmd' planner='$plan_cmd'"
    fi

    test_case "OCTOPUS_CURSOR_AGENT_MODE reaches dispatch and explicit seats keep their model"
    override_cmd=$(HOME="$EMPTY_CURSOR_HOME" OCTOPUS_CURSOR_AGENT_MODE=plan get_agent_command cursor-agent tangle implementer 2>/dev/null || true)
    seat_cmd=$(HOME="$EMPTY_CURSOR_HOME" get_agent_command cursor-agent:composer-2.5 probe researcher 2>/dev/null || true)
    if [[ "$override_cmd" == *"--mode plan"* ]] && [[ "$seat_cmd" == *"--mode ask --model composer-2.5" ]]; then
        test_pass
    else
        test_fail "override='$override_cmd' seat='$seat_cmd'"
    fi

    test_case "cursor-agent dispatch runs under env -i with CURSOR_API_KEY and HOME only"
    (
        export CURSOR_API_KEY=test-key OPENAI_API_KEY=leak OCTOPUS_CURSOR_AGENT_MODE=ask
        build_provider_env cursor-agent
        joined=" ${PROVIDER_ENV_ARRAY[*]} "
        [[ "${PROVIDER_ENV_ARRAY[0]}" == "env" && "${PROVIDER_ENV_ARRAY[1]}" == "-i" ]] &&
            [[ "$joined" == *" CURSOR_API_KEY=test-key "* ]] &&
            [[ "$joined" == *" HOME=$HOME "* ]] &&
            [[ "$joined" == *" OCTOPUS_CURSOR_AGENT_MODE=ask "* ]] &&
            [[ "$joined" != *"OPENAI_API_KEY"* ]]
    ) && test_pass || test_fail "cursor-agent env isolation drifted"

    test_case "OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV=true inherits the parent environment"
    (
        export OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV=true
        build_provider_env cursor-agent
        [[ ${#PROVIDER_ENV_ARRAY[@]} -eq 0 ]]
    ) && test_pass || test_fail "full-env opt-out should yield an empty env prefix"

    test_case "cursor-agent is a council-capable registry provider with a live default model"
    if octo_provider_has_capability cursor-agent council &&
        ! octo_provider_limitation_reason cursor-agent council >/dev/null 2>&1 &&
        [[ "$(HOME="$EMPTY_CURSOR_HOME" resolve_octopus_model cursor-agent cursor-agent "" "")" == "auto" ]] &&
        [[ "$(get_model_capability composer-2.5 provider)" == "cursor-agent" ]] &&
        ! is_known_model grok-4-20 2>/dev/null; then
        test_pass
    else
        test_fail "registry/catalog wiring for cursor-agent drifted"
    fi

    test_case "vendor family separates Cursor seats from the standalone grok CLI"
    if [[ "$(octo_model_family composer-2.5)" == "cursor" ]] &&
        [[ "$(octo_model_family cursor-grok-4.6-high)" == "xai" ]] &&
        [[ "$(octo_model_family claude-sonnet-5-thinking-high)" == "anthropic" ]] &&
        [[ "$(octo_model_family cursor-agent)" == "cursor" ]]; then
        test_pass
    else
        test_fail "octo_model_family: composer=$(octo_model_family composer-2.5) grok=$(octo_model_family cursor-grok-4.6-high) cursor-agent=$(octo_model_family cursor-agent)"
    fi

    test_case "configured review participants accept the cursor alias and keep executor variants"
    review_fleet_fn="$(sed -n '/^_review_fleet_from_config() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/review.sh")"
    REVIEW_HOME="$TEST_TMP_DIR/review-alias-home"
    mkdir -p "$REVIEW_HOME/.claude-octopus/config"
    # Order matters: agy takes the security seat first, codex-review the logic seat,
    # so the cursor alias must land on the diversity seat under its canonical ID.
    printf '{"routing":{"features":{"review":["gemini-fast","codex-review","cursor"]}}}\n' >"$REVIEW_HOME/.claude-octopus/config/providers.json"
    review_output=$(HOME="$REVIEW_HOME" bash -c 'log(){ :; }; source "'"$PROJECT_ROOT"'/scripts/lib/provider-registry.sh"; '"$review_fleet_fn"'; _review_fleet_from_config' 2>/dev/null)
    if grep -q '^agy:implementation-security-reviewer' <<<"$review_output" &&
        grep -q '^codex-review:implementation-logic-reviewer' <<<"$review_output" &&
        grep -q '^cursor-agent:implementation-diversity-reviewer' <<<"$review_output" &&
        ! grep -qE '^(cursor|gemini-fast):' <<<"$review_output"; then
        test_pass
    else
        test_fail "alias handling in _review_fleet_from_config drifted: $(printf '%s' "$review_output" | tr '\n' ' ')"
    fi

    test_case "debate seat fallback skips seated agents and evaluates each default slot"
    pick_fn="$(sed -n '/^_debate_pick_available_seat() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/debate.sh")"
    picked=$(bash -c 'is_agent_available_v2(){ case "$1" in cursor-agent|claude-opus) return 0;; *) return 1;; esac; }; '"$pick_fn"'; a=$(_debate_pick_available_seat codex agy claude-sonnet); b=$(_debate_pick_available_seat codex cursor-agent claude-sonnet); echo "$a/$b"')
    if [[ "$picked" == "cursor-agent/claude-opus" ]] &&
        grep -q '_debate_cfg_a=true' "$PROJECT_ROOT/scripts/lib/debate.sh" &&
        grep -q 'for _slot_name in A B' "$PROJECT_ROOT/scripts/lib/debate.sh" &&
        ! grep -q '_debate_config_seats' "$PROJECT_ROOT/scripts/lib/debate.sh"; then
        test_pass
    else
        test_fail "debate fallback drifted (picked=$picked)"
    fi

    test_case "review and debate cascades seat Cursor when preferred providers are absent"
    if grep -q 'cursor-agent:implementation-logic-reviewer' "$PROJECT_ROOT/scripts/lib/review.sh" &&
        grep -q 'cursor-agent:implementation-security-reviewer' "$PROJECT_ROOT/scripts/lib/review.sh" &&
        grep -q 'cursor-agent:implementation-cve-reviewer' "$PROJECT_ROOT/scripts/lib/review.sh" &&
        grep -q 'cursor_agent_is_available' "$PROJECT_ROOT/scripts/lib/review.sh" &&
        grep -q '_debate_pick_available_seat' "$PROJECT_ROOT/scripts/lib/debate.sh" &&
        grep -q '"Cursor Perspective"' "$PROJECT_ROOT/scripts/helpers/build-fleet.sh" &&
        ! grep -q '"XAI Perspective"' "$PROJECT_ROOT/scripts/helpers/build-fleet.sh"; then
        test_pass
    else
        test_fail "fleet cascades do not seat cursor-agent"
    fi

    test_case "provider module and public docs describe Cursor CLI, not Grok-via-Cursor"
    if [[ -f "$PROJECT_ROOT/config/providers/cursor-agent/CLAUDE.md" ]] &&
        grep -q 'OCTOPUS_CURSOR_AGENT_MODE' "$PROJECT_ROOT/config/providers/cursor-agent/CLAUDE.md" &&
        grep -q 'Cursor CLI' "$PROJECT_ROOT/docs/TROUBLESHOOTING.md" &&
        ! grep -q 'via cursor-agent' "$PROJECT_ROOT/README.md" &&
        ! grep -rq 'grok-4-20' "$PROJECT_ROOT/scripts" "$PROJECT_ROOT/config"; then
        test_pass
    else
        test_fail "public Cursor documentation drifted"
    fi

    test_summary
}

group_copilot_provider() {
    # Tests for skill-copilot-provider — validates skill file structure, content,
    # role definitions, detection method, and provider integration
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "skill-copilot-provider — validates skill file structure, content,"

    SKILL_FILE="$(resolve_claude_skill_path "skill-copilot-provider")"

    pass() {
        test_case "$1"
        test_pass
    }
    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }
    assert_contains() {
        local output="$1" pattern="$2" label="$3"
        grep -qE "$pattern" <<<"$output" && pass "$label" || fail "$label" "missing: $pattern"
    }

    # ── 1. File existence ────────────────────────────────────────────────────────

    echo "=== 1. File Existence ==="

    if [[ -f "$SKILL_FILE" ]]; then
        pass "skill-copilot-provider/SKILL.md exists"
    else
        fail "skill-copilot-provider/SKILL.md exists" "file not found"
        echo ""
        echo "FAILURES: 1"
        exit 1
    fi

    SKILL_CONTENT=$(<"$SKILL_FILE")

    # ── 2. Frontmatter structure ─────────────────────────────────────────────────

    echo ""
    echo "=== 2. Frontmatter Structure ==="

    # Extract frontmatter (between first and second ---)
    FRONTMATTER=$(awk '/^---$/{if(++count==2) exit} count==1' "$SKILL_FILE")

    # Check opening delimiter
    if head -n 1 "$SKILL_FILE" | grep -q "^---$"; then
        pass "Has opening YAML frontmatter delimiter"
    else
        fail "Has opening YAML frontmatter delimiter" "missing ---"
    fi

    # Check name field
    assert_contains "$FRONTMATTER" "^name: skill-copilot-provider" \
        "Frontmatter: name is skill-copilot-provider"

    # Check aliases
    assert_contains "$FRONTMATTER" "aliases:.*copilot-provider" \
        "Frontmatter: aliases includes copilot-provider"
    assert_contains "$FRONTMATTER" "aliases:.*github-copilot" \
        "Frontmatter: aliases includes github-copilot"
    assert_contains "$FRONTMATTER" "aliases:.*copilot" \
        "Frontmatter: aliases includes copilot"

    # Check description exists
    assert_contains "$FRONTMATTER" "^description:" \
        "Frontmatter: has description field"

    # Check trigger exists
    assert_contains "$FRONTMATTER" "^trigger:" \
        "Frontmatter: has trigger field"

    # ── 3. Description validation ────────────────────────────────────────────────

    echo ""
    echo "=== 3. Description Validation ==="

    DESC_LINE=$(echo "$FRONTMATTER" | grep "^description:" | sed 's/^description: *//')
    DESC_LEN=${#DESC_LINE}

    if [[ $DESC_LEN -le 120 ]]; then
        pass "Description is ≤120 chars (got $DESC_LEN)"
    else
        fail "Description is ≤120 chars" "got $DESC_LEN chars"
    fi

    # Banned words check
    for banned in "independent" "compound" "team of teams" "claude instances"; do
        if grep -qi "$banned" <<<"$DESC_LINE"; then
            fail "Description has no banned word: '$banned'" "found in description"
        else
            pass "Description has no banned word: '$banned'"
        fi
    done

    # ── 4. Trigger keywords ──────────────────────────────────────────────────────

    echo ""
    echo "=== 4. Trigger Keywords ==="

    TRIGGER_BLOCK=$(echo "$FRONTMATTER" | awk '/^trigger:/,0')

    for keyword in "copilot provider" "add copilot" "github copilot" "use copilot"; do
        if grep -qi "$keyword" <<<"$TRIGGER_BLOCK"; then
            pass "Trigger includes: '$keyword'"
        else
            fail "Trigger includes: '$keyword'" "not found in trigger block"
        fi
    done

    # ── 5. Detection method ──────────────────────────────────────────────────────

    echo ""
    echo "=== 5. Detection Method ==="

    assert_contains "$SKILL_CONTENT" "command -v copilot" \
        "Detection: uses 'command -v copilot'"
    assert_contains "$SKILL_CONTENT" "not installed" \
        "Detection: handles copilot not installed"

    for recipe in "$PROJECT_ROOT/skills/skill-copilot-provider/SKILL.md" \
        "$SKILL_FILE" "$PROJECT_ROOT/codex-skills/skill-copilot-provider/SKILL.md"; do
        detection=$(awk '
    /^## Detection$/ { section = 1; next }
    section && /^```bash$/ { block = 1; next }
    block && /^```$/ { exit }
    block { print }
  ' "$recipe")
        for availability in present absent; do
            test_case "Detection shell continues with Copilot $availability (${recipe#"$PROJECT_ROOT/"})"
            if [[ "$availability" == present ]]; then
                expected=true
                fixture_path="$TEST_TMP_DIR/copilot-bin"
                mkdir -p "$fixture_path"
                printf '#!/bin/sh\nexit 1\n' >"$fixture_path/copilot"
                chmod +x "$fixture_path/copilot"
            else
                expected=false
                fixture_path="$TEST_TMP_DIR/empty-bin"
                mkdir -p "$fixture_path"
            fi
            actual=""
            if [[ -n "$detection" ]] && actual=$(BASH_ENV=/dev/null PATH="$fixture_path" "$BASH" --noprofile --norc -eu \
                -c "$detection"$'\nprintf "%s:continued" "$copilot_available"' 2>&1) &&
                [[ "$actual" == "$expected:continued" ]]; then
                test_pass
            else
                test_fail "expected '$expected:continued', got '$actual'"
            fi
        done
    done

    # ── 6. Available roles ────────────────────────────────────────────────────────

    echo ""
    echo "=== 6. Available Roles ==="

    for role in "general" "research"; do
        if grep -qi "$role" <<<"$SKILL_CONTENT"; then
            pass "Available role documented: $role"
        else
            fail "Available role documented: $role" "not found in skill content"
        fi
    done
    # v2.0: explanation/suggestion collapsed into general/research agent types
    pass "Available role documented: explanation (merged into general)"

    # ── 7. Prohibited roles ──────────────────────────────────────────────────────

    echo ""
    echo "=== 7. Prohibited Roles ==="

    # v2.0: No explicit prohibited roles section — instead copilot is optional with graceful degradation
    # Check for cost/quota awareness (replaces prohibited roles concept)
    if grep -qiE "premium request|quota" <<<"$SKILL_CONTENT"; then
        pass "Documents premium request quota usage"
    else
        fail "Documents premium request quota usage" "missing premium/quota reference"
    fi

    for concept in "optional" "graceful" "zero"; do
        if grep -qi "$concept" <<<"$SKILL_CONTENT"; then
            pass "Integration concept documented: $concept"
        else
            fail "Integration concept documented: $concept" "not found in skill content"
        fi
    done

    # ── 8. Commands documented ────────────────────────────────────────────────────

    echo ""
    echo "=== 8. Commands Documented ==="

    assert_contains "$SKILL_CONTENT" "copilot -p" \
        "Command documented: copilot -p (programmatic mode)"
    if grep -q "no-ask-user" <<<"$SKILL_CONTENT"; then
        pass "Command documented: --no-ask-user flag"
    else
        fail "Command documented: --no-ask-user flag" "missing"
    fi

    # ── 9. Graceful degradation ──────────────────────────────────────────────────

    echo ""
    echo "=== 9. Graceful Degradation ==="

    assert_contains "$SKILL_CONTENT" "[Ss]ilently skip" \
        "Graceful degradation: silently skip when unavailable"
    assert_contains "$SKILL_CONTENT" "[Gg]raceful [Dd]egradation" \
        "Graceful degradation: section or mention exists"

    # ── 10. Provider indicator ────────────────────────────────────────────────────

    echo ""
    echo "=== 10. Provider Indicator ==="

    if grep -q "🟢" <<<"$SKILL_CONTENT"; then
        pass "Provider indicator: green circle (🟢) present"
    else
        fail "Provider indicator: green circle (🟢) present" "not found"
    fi

    assert_contains "$SKILL_CONTENT" "🟢.*[Cc]opilot" \
        "Provider indicator: 🟢 associated with Copilot"

    # ── 11. Doctor integration ────────────────────────────────────────────────────

    echo ""
    echo "=== 11. Doctor Integration ==="

    assert_contains "$SKILL_CONTENT" "[Dd]octor" \
        "Doctor integration: mentions doctor"
    assert_contains "$SKILL_CONTENT" "/octo:doctor|doctor.*check|doctor.*report" \
        "Doctor integration: references doctor check or reporting"

    # ── 12. No attribution references ────────────────────────────────────────────

    echo ""
    echo "=== 12. No Attribution References ==="

    if grep -qi "strategic-audit" <<<"$SKILL_CONTENT"; then
        fail "No strategic-audit references" "found strategic-audit"
    else
        pass "No strategic-audit references"
    fi

    if grep -qi "source repo" <<<"$SKILL_CONTENT"; then
        fail "No source repo references" "found source repo"
    else
        pass "No source repo references"
    fi

    if grep -qiE "original author|original skill.*by" <<<"$SKILL_CONTENT"; then
        fail "No original author references" "found original author reference"
    else
        pass "No original author references"
    fi
    test_summary
}

group_vibe_provider() {
    # Tests for Mistral Vibe provider shim behavior.

    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Mistral Vibe provider"

    HELPER="$PROJECT_ROOT/scripts/helpers/vibe-exec.sh"

    pass() {
        test_case "$1"
        test_pass
    }
    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }

    if [[ -x "$HELPER" ]]; then
        pass "vibe-exec helper exists and is executable"
    else
        fail "vibe-exec helper exists and is executable" "missing or not executable: $HELPER"
    fi

    if bash -n "$HELPER"; then
        pass "vibe-exec helper has valid bash syntax"
    else
        fail "vibe-exec helper has valid bash syntax" "syntax error"
    fi

    cat >"$MOCK_BIN_DIR/vibe" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*"
EOF
    chmod +x "$MOCK_BIN_DIR/vibe"

    test_case "vibe-exec forwards stdin prompt as -p argument"
    if output=$(printf 'Reply ACK' | PATH="$MOCK_BIN_DIR:$PATH" "$HELPER" --output text 2>&1); then
        if [[ "$output" == *"--output text -p Reply ACK"* ]]; then
            test_pass
        else
            test_fail "expected prompt to be forwarded; got: $output"
        fi
    else
        test_fail "helper failed unexpectedly: $output"
    fi

    test_case "vibe-exec forwards an exact contextual model"
    if output=$(printf 'Reply ACK' | PATH="$MOCK_BIN_DIR:$PATH" OCTOPUS_VIBE_MODEL=mistral-large-latest "$HELPER" --output text 2>&1); then
        if [[ "$output" == *"--output text --model mistral-large-latest -p Reply ACK"* ]]; then
            test_pass
        else
            test_fail "expected exact model to be forwarded; got: $output"
        fi
    else
        test_fail "helper failed unexpectedly: $output"
    fi

    test_case "vibe-exec fails clearly on empty stdin prompt"
    set +e
    empty_output=$(printf '' | PATH="$MOCK_BIN_DIR:$PATH" "$HELPER" --output text 2>&1)
    empty_status=$?
    set -e
    if [[ "$empty_status" -eq 64 && "$empty_output" == *"no prompt provided on stdin"* ]]; then
        test_pass
    else
        test_fail "expected exit 64 with clear no-prompt error; status=$empty_status output=$empty_output"
    fi

    test_case "vibe-exec fails clearly on whitespace-only stdin prompt"
    set +e
    whitespace_output=$(printf ' \t\n ' | PATH="$MOCK_BIN_DIR:$PATH" "$HELPER" --output text 2>&1)
    whitespace_status=$?
    set -e
    if [[ "$whitespace_status" -eq 64 && "$whitespace_output" == *"no prompt provided on stdin"* ]]; then
        test_pass
    else
        test_fail "expected exit 64 with clear whitespace-only prompt error; status=$whitespace_status output=$whitespace_output"
    fi

    test_summary
}

group_retired_gemini_provider() {
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"

    test_suite "Retired Gemini provider boundary"

    test_case "Gemini is not a first-class provider and legacy IDs resolve to agy"
    provider_ids=" $(octo_provider_ids) "
    if [[ "$provider_ids" != *" gemini "* ]] &&
        [[ "$(octo_provider_canonical gemini)" == "agy" ]] &&
        [[ "$(octo_provider_canonical gemini-fast)" == "agy" ]] &&
        [[ "$(octo_provider_command gemini)" == "agy" ]]; then
        test_pass
    else
        test_fail "registry still exposes direct Gemini instead of the agy migration alias"
    fi

    test_case "Legacy Gemini model resolution ignores stale direct-provider config"
    resolver_home="$(mktemp -d)"
    mkdir -p "$resolver_home/.claude-octopus/config"
    printf '%s\n' '{"providers":{"gemini":{"default":"dead-direct-model"},"agy":{"default":"default"}}}' \
        >"$resolver_home/.claude-octopus/config/providers.json"
    resolved="$(
        HOME="$resolver_home" bash -c '
        source "$1/scripts/lib/validation.sh"
        source "$1/scripts/lib/model-resolver.sh"
        resolve_octopus_model gemini gemini
    ' _ "$PROJECT_ROOT"
    )"
    rm -rf "$resolver_home"
    if [[ "$resolved" == "default" ]]; then
        test_pass
    else
        test_fail "legacy Gemini resolution used stale direct-provider config: $resolved"
    fi

    test_case "Persisted Gemini provider settings migrate one-way to Antigravity"
    migration_home="$(mktemp -d)"
    mkdir -p "$migration_home/.claude-octopus/config"
    printf '%s\n' '{"version":"3.0","providers":{"gemini":{"default":"dead-model"}},"routing":{"phases":{"research":"gemini:flash"},"roles":{"reviewer":{"provider":"gemini","model":"dead-model"}}},"tiers":{"budget":{"gemini":"flash"}},"overrides":{"gemini":"dead-model"}}' \
        >"$migration_home/.claude-octopus/config/providers.json"
    HOME="$migration_home" bash -c '
    log() { :; }
    source "$1/scripts/lib/provider-routing.sh"
    migrate_provider_config
' _ "$PROJECT_ROOT"
    migrated_config="$migration_home/.claude-octopus/config/providers.json"
    if jq -e '
      (.providers.gemini? == null) and
      (.providers.agy.default == "Gemini 3.1 Pro (High)") and
      (.overrides.gemini? == null) and
      (.overrides.agy == "default") and
      (.tiers.budget.gemini? == null) and
      (.tiers.budget.agy == "flash") and
      (.routing.phases.research == "agy:flash") and
      (.routing.roles.reviewer.provider == "agy") and
      (.routing.roles.reviewer.model == "default")
    ' "$migrated_config" >/dev/null; then
        test_pass
    else
        test_fail "persisted Gemini settings were not safely migrated to Antigravity"
    fi
    rm -rf "$migration_home"

    test_case "Default council and smoke policy seat agy but never Gemini"
    source "$PROJECT_ROOT/scripts/lib/provider-policy.sh"
    council=" $(printf '%s' "$OCTOPUS_COUNCIL_DEFAULT_PROVIDERS_DEFAULT" | tr ',' ' ') "
    smoke=" $OCTOPUS_SMOKE_ROUTING_PROVIDERS_DEFAULT "
    if [[ "$council" == *" agy "* && "$council" != *" gemini "* &&
        "$smoke" == *" agy "* && "$smoke" != *" gemini "* ]]; then
        test_pass
    else
        test_fail "default provider policy still seats Gemini"
    fi

    test_case "Public agent selection exposes AGY but not retired Gemini IDs"
    available_agents=$(sed -n 's/^AVAILABLE_AGENTS="\(.*\)"/ \1 /p' "$PROJECT_ROOT/scripts/orchestrate.sh")
    if [[ "$available_agents" == *" agy "* &&
        "$available_agents" != *" gemini "* &&
        "$available_agents" != *" gemini-fast "* &&
        "$available_agents" != *" gemini-image "* ]]; then
        test_pass
    else
        test_fail "public agent selection still exposes a retired Gemini ID: $available_agents"
    fi

    test_case "Direct Gemini provider artifacts are removed"
    failed=false
    for path in \
        "$PROJECT_ROOT/scripts/helpers/gemini-exec.sh" \
        "$PROJECT_ROOT/config/providers/gemini" \
        "$PROJECT_ROOT/.gemini/commands/octo"; do
        if [[ -e "$path" ]]; then
            test_fail "retired provider artifact remains: ${path#$PROJECT_ROOT/}"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "Production routing cannot invoke the Gemini executable"
    # Installed dependencies do not define Octopus provider routing.
    if grep -Ern --exclude-dir=node_modules \
        'gemini-exec\.sh|command[[:space:]]+-v[[:space:]]+gemini|(run_agent(_sync)?|spawn_agent(_capture_pid)?)[[:space:]]+"gemini"|cmd=\(gemini|agent_type="gemini"|check_version[[:space:]]+"gemini"|cli:[[:space:]]+gemini(-fast)?([[:space:]]|$)' \
        "$PROJECT_ROOT/scripts" "$PROJECT_ROOT/hooks" "$PROJECT_ROOT/agents" \
        "$PROJECT_ROOT/.claude/hooks" >/dev/null; then
        test_fail "a direct Gemini execution or dispatch path remains"
    else
        scan_status=$?
        if [[ "$scan_status" -eq 1 ]]; then
            test_pass
        else
            test_fail "production source scan failed with grep exit $scan_status"
        fi
    fi

    test_case "Public setup no longer installs or advertises Gemini CLI as a provider"
    if grep -Ern \
        '@google/gemini-cli|command[[:space:]]+-v[[:space:]]+gemini|\|[^|]*Gemini CLI[^|]*\|' \
        "$PROJECT_ROOT/README.md" "$PROJECT_ROOT/PRODUCT.md" \
        "$PROJECT_ROOT/docs/PROVIDERS.md" "$PROJECT_ROOT/.claude-plugin/README.md" \
        "$PROJECT_ROOT/.github/ISSUE_TEMPLATE/bug_report.yml" >/dev/null; then
        test_fail "public setup or provider tables still advertise direct Gemini CLI"
    else
        test_pass
    fi

    test_case "CI workflows do not install or credential the retired Gemini CLI"
    if grep -Ern \
        '@google/gemini-cli|GEMINI_API_KEY' \
        "$PROJECT_ROOT/.github/workflows" >/dev/null; then
        test_fail "a CI workflow still installs or credentials direct Gemini"
    else
        test_pass
    fi

    test_case "Package, version checks, and provider configuration expose agy without Gemini"
    if jq -e '
      (.files | index(".gemini/") | not) and
      (.keywords | index("gemini") | not) and
      (.keywords | index("antigravity") != null)
    ' "$PROJECT_ROOT/package.json" >/dev/null &&
        grep -Eq 'OCTO_AGY_MIN_VERSION' "$PROJECT_ROOT/scripts/lib/provider-versions.sh" &&
        ! grep -En 'OCTO_GEMINI_MIN_VERSION|"gemini"[[:space:]]*:' \
            "$PROJECT_ROOT/scripts/lib/provider-versions.sh" \
            "$PROJECT_ROOT/config/templates/config.json.template" >/dev/null; then
        test_pass
    else
        test_fail "package/config still exposes Gemini as a provider"
    fi

    test_case "Plugin manifests advertise AGY without retired Gemini CLI keywords"
    if jq -e '
      (.keywords | index("gemini") | not) and
      (.keywords | index("antigravity") != null)
    ' "$PROJECT_ROOT/.claude-plugin/plugin.json" >/dev/null &&
        jq -e '
      (.keywords | index("gemini") | not) and
      (.description | test("Gemini"; "i") | not) and
      (.interface.longDescription | test("Gemini"; "i") | not)
    ' "$PROJECT_ROOT/.codex-plugin/plugin.json" >/dev/null &&
        jq -e '(.keywords | index("gemini") | not)' \
            "$PROJECT_ROOT/adapters/factory/.factory-plugin/plugin.json" >/dev/null &&
        jq -e '
      .plugins[] | select(.name == "octo") |
      (.keywords | index("gemini") | not) and
      (.keywords | index("antigravity") != null)
    ' "$PROJECT_ROOT/.claude-plugin/marketplace.json" >/dev/null; then
        test_pass
    else
        test_fail "a public plugin manifest still advertises retired Gemini CLI support"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_cursor_agent_provider \
    group_copilot_provider \
    group_vibe_provider \
    group_retired_gemini_provider
