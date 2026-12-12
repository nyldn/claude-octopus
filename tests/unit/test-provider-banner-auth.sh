#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_provider_banner_auth() {
    # Regression coverage for #799: installed provider binaries are not usable
    # seats until the banner path can also find authentication.

    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "Provider banner authentication"

    FAKE_HOME="$TEST_TMP_DIR/home"
    FAKE_BIN="$TEST_TMP_DIR/bin"
    mkdir -p "$FAKE_HOME" "$FAKE_BIN"

    printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/codex"
    chmod +x "$FAKE_BIN/codex"
    cat >"$FAKE_BIN/copilot" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--help" ]]; then
    printf '%s\n' '--prompt --model --silent --no-ask-user --disable-builtin-mcps'
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/copilot"
    cat >"$FAKE_BIN/opencode" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "auth" && "${2:-}" == "list" ]] || exit 64
case "${OCTO_TEST_OPENCODE_MODE:-success}" in
    success) exit 0 ;;
    failure) exit 1 ;;
    slow)
        : > "${OCTO_TEST_OPENCODE_CALLED:?missing invocation marker}"
        exec sleep 5
        ;;
    *) exit 65 ;;
esac
EOF
    chmod +x "$FAKE_BIN/opencode"
    printf '#!/usr/bin/env bash\nexit 1\n' >"$FAKE_BIN/gh"
    chmod +x "$FAKE_BIN/gh"
    cat >"$FAKE_BIN/timeout" <<'EOF'
#!/usr/bin/env bash
duration="${1:-}"
shift || exit 64
[[ "$duration" =~ ^[0-9]+$ ]] || exit 64

"$@" &
child_pid=$!
(
    sleep "$duration"
    kill -TERM "$child_pid" 2>/dev/null || true
) &
watchdog_pid=$!

while kill -0 "$child_pid" 2>/dev/null && kill -0 "$watchdog_pid" 2>/dev/null; do
    sleep 0.05
done

if kill -0 "$child_pid" 2>/dev/null; then
    kill -TERM "$child_pid" 2>/dev/null || true
    sleep 0.05
    kill -KILL "$child_pid" 2>/dev/null || true
    wait "$child_pid" 2>/dev/null || true
    wait "$watchdog_pid" 2>/dev/null || true
    exit 124
fi

wait "$child_pid"
child_rc=$?
kill "$watchdog_pid" 2>/dev/null || true
wait "$watchdog_pid" 2>/dev/null || true
exit "$child_rc"
EOF
    chmod +x "$FAKE_BIN/timeout"

    provider_state() {
        local provider="$1"
        local opencode_mode="${2:-success}"
        local command_path="${3:-$FAKE_BIN:$PATH}"
        (
            unset OPENAI_API_KEY COPILOT_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN
            env \
                "HOME=$FAKE_HOME" \
                "PATH=$command_path" \
                "OCTO_ALLOWED_PROVIDERS=$provider" \
                "OCTO_TEST_OPENCODE_MODE=$opencode_mode" \
                "OCTO_TEST_OPENCODE_CALLED=$TEST_TMP_DIR/opencode-called" \
                bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh" 2>/dev/null |
                grep "^${provider}:" | tail -1
        )
    }

    test_case "installed Codex without auth is degraded"
    if [[ "$(provider_state codex)" == "codex:degraded" ]]; then test_pass; else test_fail "Codex binary alone must not be available"; fi

    mkdir -p "$FAKE_HOME/.codex"
    printf '{}\n' >"$FAKE_HOME/.codex/auth.json"
    test_case "Codex auth file makes the installed provider available"
    if [[ "$(provider_state codex)" == "codex:available" ]]; then test_pass; else test_fail "Codex auth file was not recognized"; fi

    test_case "installed OpenCode without auth is degraded"
    if [[ "$(provider_state opencode)" == "opencode:degraded" ]]; then test_pass; else test_fail "OpenCode binary alone must not be available"; fi

    mkdir -p "$FAKE_HOME/.local/share/opencode"
    printf '{}\n' >"$FAKE_HOME/.local/share/opencode/auth.json"
    test_case "OpenCode auth file plus successful auth check is available"
    if [[ "$(provider_state opencode)" == "opencode:available" ]]; then test_pass; else test_fail "OpenCode auth was not recognized"; fi

    test_case "OpenCode static readiness does not invoke its interactive auth command"
    rm -f "$TEST_TMP_DIR/opencode-called"
    SLOW_OPENCODE_STATE="$(provider_state opencode slow || true)"
    if [[ "$SLOW_OPENCODE_STATE" == "opencode:available" && ! -e "$TEST_TMP_DIR/opencode-called" ]]; then
        test_pass
    else
        test_fail "static OpenCode readiness invoked a live auth command (state=$SLOW_OPENCODE_STATE)"
    fi

    test_case "OpenCode static readiness uses safe config metadata without a timeout utility"
    mv "$FAKE_BIN/timeout" "$FAKE_BIN/timeout.disabled"
    printf '#!/usr/bin/env bash\nexit 127\n' >"$FAKE_BIN/timeout"
    chmod +x "$FAKE_BIN/timeout"
    if [[ "$(provider_state opencode)" == "opencode:available" ]]; then test_pass; else test_fail "OpenCode safe auth metadata required a live timeout utility"; fi
    mv "$FAKE_BIN/timeout.disabled" "$FAKE_BIN/timeout"

    test_case "installed Copilot without auth is degraded"
    if [[ "$(provider_state copilot)" == "copilot:degraded" ]]; then test_pass; else test_fail "Copilot binary alone must not be available"; fi

    test_case "Copilot token makes the installed provider available"
    COPILOT_STATE=$(
        env \
            "HOME=$FAKE_HOME" \
            "PATH=$FAKE_BIN:$PATH" \
            "OCTO_ALLOWED_PROVIDERS=copilot" \
            "COPILOT_GITHUB_TOKEN=test-token" \
            bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh" 2>/dev/null |
            grep '^copilot:' | tail -1
    )
    if [[ "$COPILOT_STATE" == "copilot:available" ]]; then test_pass; else test_fail "Copilot token was not recognized"; fi

    test_summary
}

group_permission_provider_disclosure() {
    # The background-permission prompt must disclose every billed provider.
    #
    # request_background_permission asks the user to approve spending their own
    # money. It named exactly two providers:
    #
    #     if echo "$providers" | grep -q "codex"; then ... OPENAI_API_KEY
    #     if echo "$providers" | grep -q "gemini"; then ... GEMINI_API_KEY
    #
    # The registry has fifteen. So a workflow dispatching grok, qwen, copilot,
    # perplexity, openrouter, agy, atlascloud, opencode, commandcode or
    # cursor-agent asked for approval while telling the user nothing about those
    # seats — the prompt showed only "Claude — included with Claude Code", which
    # reads as costing nothing.
    #
    # Found proactively by diffing the hardcoded provider lists against the registry
    # (#762), the same drift that produced #696, #697, #705 and #769. Disclosure is
    # now derived, so a provider added to the registry is disclosed automatically.
    set -uo pipefail

    PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Background-permission provider disclosure"

    MANAGER="$PROJECT_ROOT/scripts/permissions-manager.sh"

    test_case "the permissions manager exists and parses under the Bash 3.2 floor"
    if [[ -f "$MANAGER" ]] && /bin/bash -n "$MANAGER" 2>/dev/null; then
        test_pass
    else
        test_fail "missing or unparseable $MANAGER"
    fi

    # Reproduces the disclosure loop rather than driving the interactive prompt,
    # which blocks on a read. If the loop is refactored this must be updated — the
    # static guards below exist to catch that.
    disclose() {
        bash -c '
        source "'"$PROJECT_ROOT"'/scripts/lib/provider-registry.sh" 2>/dev/null || true
        providers="$1"
        _billed=0
        for _p in $providers; do
            case "$_p" in
                claude|claude-sdk|claude-sonnet|claude-opus*)
                    echo "included:$_p"; continue ;;
            esac
            _org="$(octo_provider_org "$_p" 2>/dev/null || true)"
            echo "billed:$_p:${_org:-provider}"
            _billed=$((_billed + 1))
        done
        echo "count:$_billed"
    ' _ "$1" 2>/dev/null
    }

    test_case "a non-codex, non-gemini provider is disclosed as billed"
    out="$(disclose "grok")"
    if grep -q '^billed:grok:' <<<"$out"; then
        test_pass
    else
        test_fail "grok was not disclosed — this is the exact case the old code stayed silent about: $out"
    fi

    test_case "every billed provider in a multi-seat run is named"
    out="$(disclose "grok qwen perplexity claude")"
    missing=""
    for p in grok qwen perplexity; do
        grep -q "^billed:${p}:" <<<"$out" || missing="$missing $p"
    done
    if [[ -z "$missing" ]] && grep -q '^count:3$' <<<"$out"; then
        test_pass
    else
        test_fail "undisclosed seats:${missing:- none}; output: $out"
    fi

    test_case "Claude seats are disclosed as included, not billed"
    out="$(disclose "claude")"
    if grep -q '^included:claude$' <<<"$out" && grep -q '^count:0$' <<<"$out"; then
        test_pass
    else
        test_fail "expected claude to be included and not counted as billed: $out"
    fi

    # Silence about an unrecognised seat is the failure this replaced, so an
    # unknown provider must still be disclosed rather than skipped.
    test_case "an unregistered provider is still disclosed"
    out="$(disclose "some-future-provider")"
    if grep -q '^billed:some-future-provider:' <<<"$out"; then
        test_pass
    else
        test_fail "an unknown seat was not disclosed — staying silent because the registry lagged is the original bug: $out"
    fi

    # Static guards: the disclosure must stay derived rather than drifting back to
    # a hardcoded pair.
    test_case "disclosure is not hardcoded to codex and gemini"
    if grep -qE 'grep -q "codex"' "$MANAGER" || grep -qE 'grep -q "gemini"' "$MANAGER"; then
        test_fail "provider disclosure is hardcoded again; derive it from the registry"
    else
        test_pass
    fi

    test_case "the manager loads the provider registry"
    if grep -q 'provider-registry.sh' "$MANAGER"; then
        test_pass
    else
        test_fail "permissions-manager.sh must source the registry to disclose seats it does not hardcode"
    fi

    # The cost line previously read as a total while ignoring the provider list
    # entirely. It must not imply it accounted for seats it never looked at.
    test_case "the cost estimate does not present itself as a multi-provider total"
    if grep -q 'Estimated API cost per provider' "$MANAGER"; then
        test_pass
    else
        test_fail "cost wording must state it is per provider; estimate_cost ignores its \$providers argument"
    fi

    test_case "estimate_cost records that it ignores the provider list"
    body="$(sed -n '/^estimate_cost()/,/^}/p' "$MANAGER")"
    if grep -q 'does NOT scale' <<<"$body"; then
        test_pass
    else
        test_fail "estimate_cost accepts \$providers and never uses it; that must be stated, not left to look accounted for"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_provider_banner_auth \
    group_permission_provider_disclosure
