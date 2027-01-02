#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_provider_auth_validity() {
    set -euo pipefail

    # Behavioral coverage for the provider auth-validation gap (oco-dar):
    #   1. octo_oauth_token_valid() honors expiry_date and fails closed.
    #   2. qwen_auth_method()/qwen_is_usable() treat an expired OAuth token as
    #      unusable ("oauth-expired"), not a usable "oauth"; API-key and
    #      Coding-Plan env auth take precedence over stale OAuth.
    #   3. check-providers.sh reports qwen:degraded (not :available) for an expired
    #      token, and qwen:available for a valid one.
    #   4. run_with_timeout escalates to SIGKILL so a SIGTERM-ignoring process dies
    #      within the cap + kill-after grace (the qwen 10-min hang regression).

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "Provider auth validity (oco-dar)"

    # Stub log() — qwen.sh/heartbeat.sh call it outside orchestrate.sh.
    log() { :; }

    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/auth.sh" 2>/dev/null || true
    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/qwen.sh" 2>/dev/null || true
    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/heartbeat.sh" 2>/dev/null || true

    for fn in octo_oauth_token_valid qwen_auth_method qwen_is_usable run_with_timeout; do
        if ! declare -f "$fn" >/dev/null 2>&1; then
            test_case "$fn() is defined"
            test_fail "$fn not sourced"
            test_summary
            exit 1
        fi
    done

    test_case "Codex OAuth login does not pass an unrelated Xindu credential"
    auth_bin="$TEST_TMP_DIR/codex-login-bin"
    mkdir -p "$auth_bin" "$TEST_TMP_DIR/codex-login-home"
    cat > "$auth_bin/codex" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == login && -z "${XINDU_API_KEY+x}" && "${CODEX_LOGIN_TEST_MARKER:-}" == retained ]]
MOCK
    chmod +x "$auth_bin/codex"
    if (
        export HOME="$TEST_TMP_DIR/codex-login-home" PATH="$auth_bin:$PATH"
        export CODEX_LOGIN_TEST_MARKER=retained "XINDU_API_KEY=xindu-fixture"
        unset OPENAI_API_KEY
        CYAN='' YELLOW='' GREEN='' RED='' NC='' _BOX_TOP='' _BOX_BOT=''
        handle_auth_command login >/dev/null && [[ "$XINDU_API_KEY" == xindu-fixture ]]
    ); then test_pass; else test_fail "Codex login did not preserve the provider boundary"; fi

    FIXTURE="$TEST_TMP_DIR/auth"
    mkdir -p "$FIXTURE"

    now="$(date +%s)"
    echo '{"expiry_date": 1776902104264}' >"$FIXTURE/past.json"                # 2026-04-22
    echo "{\"expiry_date\": $(((now + 7200) * 1000))}" >"$FIXTURE/future.json" # +2h
    echo '{"access_token":"x"}' >"$FIXTURE/noexpiry.json"
    echo 'not json at all' >"$FIXTURE/garbage.json"
    echo "{\"expiry_date\": $(((now + 7200) * 1000))" >"$FIXTURE/malformed-with-expiry.json"

    # ── 1. octo_oauth_token_valid ────────────────────────────────────────────────
    test_validator_past_invalid() {
        test_case "octo_oauth_token_valid: expired token is invalid"
        if ! octo_oauth_token_valid "$FIXTURE/past.json"; then
            test_pass
        else test_fail "expired token accepted as valid"; fi
    }
    test_validator_future_valid() {
        test_case "octo_oauth_token_valid: unexpired token is valid"
        if octo_oauth_token_valid "$FIXTURE/future.json"; then
            test_pass
        else test_fail "unexpired token rejected"; fi
    }
    test_validator_noexpiry_failclosed() {
        test_case "octo_oauth_token_valid: missing expiry_date fails closed"
        if ! octo_oauth_token_valid "$FIXTURE/noexpiry.json"; then
            test_pass
        else test_fail "token with no expiry_date accepted"; fi
    }
    test_validator_garbage_failclosed() {
        test_case "octo_oauth_token_valid: unparseable file fails closed"
        if ! octo_oauth_token_valid "$FIXTURE/garbage.json"; then
            test_pass
        else test_fail "garbage file accepted"; fi
    }
    test_validator_malformed_json_failclosed() {
        test_case "octo_oauth_token_valid: malformed JSON with expiry_date fails closed"
        if ! octo_oauth_token_valid "$FIXTURE/malformed-with-expiry.json"; then
            test_pass
        else test_fail "malformed JSON accepted"; fi
    }
    test_validator_missing_failclosed() {
        test_case "octo_oauth_token_valid: missing file fails closed"
        if ! octo_oauth_token_valid "$FIXTURE/does-not-exist.json"; then
            test_pass
        else test_fail "missing file accepted"; fi
    }

    # ── 2. qwen_auth_method / qwen_is_usable ─────────────────────────────────────
    # Run in a subshell with HOME pointed at a fixture so we don't touch ~/.qwen.
    qwen_state_with() { # $1 = fixture creds file (or "none"); echoes auth method
        local creds="$1"
        local home
        home="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        [[ "$creds" != "none" ]] && cp "$creds" "$home/.qwen/oauth_creds.json"
        HOME="$home" QWEN_API_KEY="" bash -c '
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/auth.sh"
        source "'"$PROJECT_ROOT"'/scripts/lib/qwen.sh"
        qwen_auth_method
    '
        rm -rf "$home"
    }

    qwen_state_with_env() { # $1 = fixture creds file; $2 = shell env assignments
        local creds="$1" env_assignments="$2"
        local home
        home="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$creds" "$home/.qwen/oauth_creds.json"
        local got
        got="$(HOME="$home" bash -c '
        '"$env_assignments"'
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/auth.sh"
        source "'"$PROJECT_ROOT"'/scripts/lib/qwen.sh"
        qwen_auth_method
    ')"
        rm -rf "$home"
        printf '%s\n' "$got"
    }

    qwen_usable_with() { # $1 = fixture creds file; $2 = shell env assignments
        local creds="$1" env_assignments="$2"
        local home bin
        home="$(mktemp -d)"
        bin="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$creds" "$home/.qwen/oauth_creds.json"
        printf '#!/bin/bash\nprintf "qwen stub\\n"\n' >"$bin/qwen"
        chmod +x "$bin/qwen"
        local got
        got="$(HOME="$home" PATH="$bin:$PATH" bash -c '
        '"$env_assignments"'
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/auth.sh"
        source "'"$PROJECT_ROOT"'/scripts/lib/qwen.sh"
        if qwen_is_usable; then echo usable; else echo unusable; fi
    ')"
        rm -rf "$home" "$bin"
        printf '%s\n' "$got"
    }

    test_qwen_expired_is_oauth_expired() {
        test_case "qwen_auth_method: expired OAuth reports oauth-expired"
        local got
        got="$(qwen_state_with "$FIXTURE/past.json")"
        if [[ "$got" == "oauth-expired" ]]; then
            test_pass
        else test_fail "expected oauth-expired, got: $got"; fi
    }
    test_qwen_valid_is_oauth() {
        test_case "qwen_auth_method: unexpired OAuth reports oauth"
        local got
        got="$(qwen_state_with "$FIXTURE/future.json")"
        if [[ "$got" == "oauth" ]]; then
            test_pass
        else test_fail "expected oauth, got: $got"; fi
    }
    test_qwen_without_validator_fails_closed() {
        test_case "qwen_auth_method: OAuth without validator is not usable"
        local home
        home="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$FIXTURE/future.json" "$home/.qwen/oauth_creds.json"
        local got
        got="$(HOME="$home" QWEN_API_KEY="" bash -c '
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/qwen.sh"
        qwen_auth_method')"
        rm -rf "$home"
        if [[ "$got" == "oauth-unvalidated" ]]; then
            test_pass
        else test_fail "expected oauth-unvalidated, got: $got"; fi
    }
    test_qwen_apikey_precedence() {
        test_case "qwen_auth_method: QWEN_API_KEY wins over expired OAuth"
        local home
        home="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$FIXTURE/past.json" "$home/.qwen/oauth_creds.json"
        local got
        got="$(HOME="$home" QWEN_API_KEY="sk-test" bash -c '
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/auth.sh"
        source "'"$PROJECT_ROOT"'/scripts/lib/qwen.sh"
        qwen_auth_method')"
        rm -rf "$home"
        if [[ "$got" == "env:QWEN_API_KEY" ]]; then
            test_pass
        else test_fail "expected env:QWEN_API_KEY, got: $got"; fi
    }
    test_qwen_openai_compat_precedence() {
        test_case "qwen_auth_method: Coding-Plan env wins over expired OAuth"
        local got
        got="$(qwen_state_with_env "$FIXTURE/past.json" 'export QWEN_API_KEY=""; export OPENAI_API_KEY="sk-test"; export OPENAI_BASE_URL="https://dashscope-intl.aliyuncs.com/compatible-mode/v1"')"
        if [[ "$got" == "env:OPENAI_COMPAT" ]]; then
            test_pass
        else test_fail "expected env:OPENAI_COMPAT, got: $got"; fi
    }
    test_qwen_usable_rejects_expired() {
        test_case "qwen_is_usable: expired OAuth is unusable even when binary exists"
        local got
        got="$(qwen_usable_with "$FIXTURE/past.json" 'export QWEN_API_KEY=""; unset OPENAI_API_KEY OPENAI_BASE_URL')"
        if [[ "$got" == "unusable" ]]; then
            test_pass
        else test_fail "expected unusable, got: $got"; fi
    }
    test_qwen_usable_accepts_openai_compat() {
        test_case "qwen_is_usable: Coding-Plan env is usable over expired OAuth"
        local got
        got="$(qwen_usable_with "$FIXTURE/past.json" 'export QWEN_API_KEY=""; export OPENAI_API_KEY="sk-test"; export OPENAI_BASE_URL="https://dashscope-intl.aliyuncs.com/compatible-mode/v1"')"
        if [[ "$got" == "usable" ]]; then
            test_pass
        else test_fail "expected usable, got: $got"; fi
    }

    # ── 3. check-providers.sh banner state ───────────────────────────────────────
    preflight_qwen_line() { # $1 = fixture creds file
        local home
        home="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$1" "$home/.qwen/oauth_creds.json"
        # Provide a fake qwen binary on PATH so the binary check passes.
        local bin
        bin="$(mktemp -d)"
        printf '#!/bin/bash\n' >"$bin/qwen"
        chmod +x "$bin/qwen"
        HOME="$home" QWEN_API_KEY="" PATH="$bin:$PATH" \
            bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh" 2>/dev/null | grep '^qwen:'
        rm -rf "$home" "$bin"
    }

    fleet_qwen_lines() { # $1 = fixture creds file; $2 = shell env assignments
        local home bin
        home="$(mktemp -d)"
        bin="$(mktemp -d)"
        mkdir -p "$home/.qwen"
        cp "$1" "$home/.qwen/oauth_creds.json"
        printf '#!/bin/bash\nprintf "qwen stub\\n"\n' >"$bin/qwen"
        chmod +x "$bin/qwen"
        HOME="$home" PATH="$bin:/usr/bin:/bin" OCTO_ALLOWED_PROVIDERS="qwen" bash -c '
        '"$2"'
        "'"$PROJECT_ROOT"'/scripts/helpers/build-fleet.sh" research standard "auth test"
    ' 2>/dev/null | grep '^qwen|' || true
        rm -rf "$home" "$bin"
    }

    test_preflight_expired_degraded() {
        test_case "check-providers.sh: expired qwen reports degraded (not available)"
        local line
        line="$(preflight_qwen_line "$FIXTURE/past.json")"
        if [[ "$line" == "qwen:degraded" ]]; then
            test_pass
        else test_fail "expected qwen:degraded, got: $line"; fi
    }
    test_preflight_valid_available() {
        test_case "check-providers.sh: valid qwen reports available"
        local line
        line="$(preflight_qwen_line "$FIXTURE/future.json")"
        if [[ "$line" == "qwen:available" ]]; then
            test_pass
        else test_fail "expected qwen:available, got: $line"; fi
    }
    test_fleet_excludes_expired_qwen() {
        test_case "build-fleet.sh: expired qwen is excluded from fleets"
        local lines
        lines="$(fleet_qwen_lines "$FIXTURE/past.json" 'export QWEN_API_KEY=""; unset OPENAI_API_KEY OPENAI_BASE_URL')"
        if [[ -z "$lines" ]]; then
            test_pass
        else test_fail "expected no qwen fleet entries, got: $lines"; fi
    }
    test_fleet_includes_openai_compat_qwen() {
        test_case "build-fleet.sh: Coding-Plan qwen is included in fleets"
        local lines
        lines="$(fleet_qwen_lines "$FIXTURE/past.json" 'export QWEN_API_KEY=""; export OPENAI_API_KEY="sk-test"; export OPENAI_BASE_URL="https://dashscope-intl.aliyuncs.com/compatible-mode/v1"')"
        if printf '%s\n' "$lines" | grep -c '^qwen|' >/dev/null; then
            test_pass
        else test_fail "expected qwen fleet entry, got: $lines"; fi
    }

    # ── 4. run_with_timeout SIGKILL escalation ───────────────────────────────────
    # A process that traps & ignores SIGTERM must still die via the kill-after
    # SIGKILL backstop. Cap=2s, kill-after=10s → must complete within a bounded
    # CI window. The in-process fallback normalizes the timeout to 124, while GNU
    # timeout/gtimeout reports 137 when its KILL backstop fires.
    test_timeout_kills_term_ignorer() {
        test_case "run_with_timeout: SIGTERM-ignoring process is SIGKILLed"
        local stubborn="$FIXTURE/stubborn.sh"
        local started="$FIXTURE/stubborn.started"
        cat >"$stubborn" <<'EOF'
#!/bin/bash
printf '%s\n' "$$" > "$1"
trap '' TERM        # ignore SIGTERM — only SIGKILL can stop us
sleep 600
EOF
        chmod +x "$stubborn"

        local start_ms end_ms dur_ms ec started_pid="" still_alive=false
        fixture_now_ms() {
            python3 -I - <<'PY_MONOTONIC'
import time

print(time.monotonic_ns() // 1000000)
PY_MONOTONIC
        }
        start_ms=$(fixture_now_ms)
        set +e
        run_with_timeout 2 "$stubborn" "$started" >/dev/null 2>&1
        ec=$?
        set -e
        end_ms=$(fixture_now_ms)
        dur_ms=$((end_ms - start_ms))
        [[ -s "$started" ]] && started_pid=$(cat "$started")
        if [[ -n "$started_pid" ]] && kill -0 "$started_pid" 2>/dev/null; then
            still_alive=true
        fi

        if [[ ("$ec" -eq 124 || "$ec" -eq 137) && -n "$started_pid" &&
            "$still_alive" == "false" && "$dur_ms" -lt 30000 ]]; then
            test_pass
        else
            test_fail "stubborn process did not prove timeout + SIGKILL escalation (exit=$ec, pid=${started_pid:-missing}, alive=$still_alive, dur=${dur_ms}ms; expected exit=124/137, started+dead pid, <30000ms)"
        fi
    }

    test_validator_past_invalid
    test_validator_future_valid
    test_validator_noexpiry_failclosed
    test_validator_garbage_failclosed
    test_validator_malformed_json_failclosed
    test_validator_missing_failclosed
    test_qwen_expired_is_oauth_expired
    test_qwen_valid_is_oauth
    test_qwen_without_validator_fails_closed
    test_qwen_apikey_precedence
    test_qwen_openai_compat_precedence
    test_qwen_usable_rejects_expired
    test_qwen_usable_accepts_openai_compat
    test_preflight_expired_degraded
    test_preflight_valid_available
    test_fleet_excludes_expired_qwen
    test_fleet_includes_openai_compat_qwen
    test_timeout_kills_term_ignorer

    test_summary
}

group_credential_isolation() {
    # Test suite for credential isolation (v8.32.0)
    # Verifies build_provider_env() scopes keys per provider and
    # no cross-provider credential leakage occurs.

    set -euo pipefail

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "for credential isolation (v8.32.0)"

    PLUGIN_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
    PROJECT_ROOT="$PLUGIN_DIR"
    ORCH="$PLUGIN_DIR/scripts/orchestrate.sh"
    # v9.12: Search orchestrate.sh + lib/*.sh for decomposed functions.
    # Keep all suite temporaries under the test framework's TEST_TMP_DIR so its
    # existing EXIT/INT/TERM cleanup remains authoritative.
    ALL_SRC="$TEST_TMP_DIR/all-src"
    cat "$ORCH" "$PLUGIN_DIR/scripts/lib/"*.sh >"$ALL_SRC" 2>/dev/null

    pass() {
        test_case "$1"
        test_pass
    }

    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }

    suite() {
        echo ""
        echo "━━━ $1 ━━━"
    }

    # ─────────────────────────────────────────────────────────────────────
    # Suite 1: build_provider_env() function exists and is correct
    # ─────────────────────────────────────────────────────────────────────
    suite "1. build_provider_env() Function"

    # 1.1 Function exists
    if grep -q '^build_provider_env()' "$ALL_SRC"; then
        pass "build_provider_env() function exists"
    else
        fail "build_provider_env() function missing"
    fi

    # 1.2 Codex scoping — default OpenAI credential or the effective configured
    # provider credential, never both.
    CODEX_DEFAULT_HOME="$TEST_TMP_DIR/codex-default-home"
    mkdir -p "$CODEX_DEFAULT_HOME"
    test_case "Codex default provider includes OPENAI_API_KEY"
    codex_default_env=$(HOME="$CODEX_DEFAULT_HOME" OPENAI_API_KEY="openai-test-key" bash -c '
  set -eo pipefail
  unset CODEX_HOME
  source "$1/scripts/lib/provider-routing.sh"
  build_provider_env codex
  printf "%s\n" "${PROVIDER_ENV_ARRAY[@]}"
' _ "$PLUGIN_DIR")
    if grep -qx 'OPENAI_API_KEY=openai-test-key' <<< "$codex_default_env"; then
        test_pass
    else
        test_fail "Codex default env missing OPENAI_API_KEY"
    fi

    if grep -q 'GEMINI_API_KEY' <<< "$codex_default_env"; then
        fail "Codex env leaks GEMINI_API_KEY"
    else
        pass "Codex env does NOT contain GEMINI_API_KEY"
    fi

    # 1.2b Codex CLI config preservation — CODEX_HOME + configured env_key
    CODEX_RUNTIME_HOME="$TEST_TMP_DIR/codex-runtime"
    mkdir -p "$CODEX_RUNTIME_HOME"
    cat >"$CODEX_RUNTIME_HOME/config.toml" <<'EOF'
model_provider = "router"
model = "example/model"

[model_providers.router]
name = "Router"
base_url = "https://router.example/v1"
env_key = "ROUTER_API_KEY"
wire_api = "chat"
EOF
    OLD_HOME="${HOME:-}"
    OLD_CODEX_HOME="${CODEX_HOME:-}"
    OLD_OPENAI_API_KEY="${OPENAI_API_KEY:-}"
    OLD_ROUTER_API_KEY="${ROUTER_API_KEY:-}"
    OLD_GEMINI_API_KEY="${GEMINI_API_KEY:-}"
    export HOME="$CODEX_RUNTIME_HOME-home"
    export CODEX_HOME="$CODEX_RUNTIME_HOME"
    export OPENAI_API_KEY="openai-test-key"
    export ROUTER_API_KEY="router-test-key"
    export GEMINI_API_KEY="gemini-should-not-leak"
    source "$PLUGIN_DIR/scripts/lib/provider-routing.sh"
    build_provider_env codex
    CODEX_RUNTIME_ENV=" ${PROVIDER_ENV_ARRAY[*]} "
    if grep -q " CODEX_HOME=$CODEX_RUNTIME_HOME " <<< "$CODEX_RUNTIME_ENV"; then
        pass "Codex env preserves CODEX_HOME"
    else
        fail "Codex env missing CODEX_HOME"
    fi
    if grep -q " ROUTER_API_KEY=router-test-key " <<< "$CODEX_RUNTIME_ENV"; then
        pass "Codex env includes config.toml env_key"
    else
        fail "Codex env missing config.toml env_key"
    fi
    if grep -q " OPENAI_API_KEY=" <<< "$CODEX_RUNTIME_ENV"; then
        fail "Codex configured provider receives unused OPENAI_API_KEY"
    else
        pass "Codex configured provider omits unused OPENAI_API_KEY"
    fi
    if grep -q " GEMINI_API_KEY=" <<< "$CODEX_RUNTIME_ENV"; then
        fail "Codex env leaks unrelated provider key"
    else
        pass "Codex env does NOT leak unrelated provider key"
    fi
    export HOME="$OLD_HOME"
    if [[ -n "$OLD_CODEX_HOME" ]]; then export CODEX_HOME="$OLD_CODEX_HOME"; else unset CODEX_HOME; fi
    if [[ -n "$OLD_OPENAI_API_KEY" ]]; then export OPENAI_API_KEY="$OLD_OPENAI_API_KEY"; else unset OPENAI_API_KEY; fi
    if [[ -n "$OLD_ROUTER_API_KEY" ]]; then export ROUTER_API_KEY="$OLD_ROUTER_API_KEY"; else unset ROUTER_API_KEY; fi
    if [[ -n "$OLD_GEMINI_API_KEY" ]]; then export GEMINI_API_KEY="$OLD_GEMINI_API_KEY"; else unset GEMINI_API_KEY; fi
    rm -rf "$CODEX_RUNTIME_HOME" "$CODEX_RUNTIME_HOME-home"

    # 1.2c Codex provider credentials must follow the effective TOML provider,
    # independent of table order, comments, and inactive profiles.
    codex_fixture_env() {
        local fixture_home="$1"
        CODEX_HOME="$fixture_home" \
            HOME="$fixture_home/home" \
            OPENAI_API_KEY="openai-unused" \
            DIRECT_API_KEY="direct-unused" \
            ROUTER_API_KEY="router-selected" \
            UNUSED_API_KEY="unused-key" \
            bash -c '
    set -eo pipefail
    source "$1/scripts/lib/provider-routing.sh"
    build_provider_env codex
    printf "%s\n" "${PROVIDER_ENV_ARRAY[@]}"
  ' _ "$PLUGIN_DIR"
    }

    CODEX_REORDERED_HOME="$TEST_TMP_DIR/codex-reordered"
    mkdir -p "$CODEX_REORDERED_HOME/home"
    cat >"$CODEX_REORDERED_HOME/config.toml" <<'EOF'
model_provider = "router"

[model_providers.unused]
env_key = "UNUSED_API_KEY"

[model_providers.router]
env_key = "ROUTER_API_KEY"
EOF
    test_case "Codex credential selection ignores provider table order"
    reordered_env="$(codex_fixture_env "$CODEX_REORDERED_HOME")"
    if [[ "$reordered_env" == *$'\nROUTER_API_KEY=router-selected'* || "$reordered_env" == ROUTER_API_KEY=router-selected* ]] &&
        [[ "$reordered_env" != *"UNUSED_API_KEY="* ]] &&
        [[ "$reordered_env" != *"OPENAI_API_KEY="* ]]; then
        test_pass
    else
        test_fail "Codex forwarded a credential for an inactive provider"
    fi

    CODEX_PROFILE_HOME="$TEST_TMP_DIR/codex-profile"
    mkdir -p "$CODEX_PROFILE_HOME/home"
    cat >"$CODEX_PROFILE_HOME/config.toml" <<'EOF'
model_provider = "direct"
profile = "work"

[model_providers.direct]
env_key = "DIRECT_API_KEY"

[profiles.work]
model_provider = "router"

[model_providers.router]
env_key = "ROUTER_API_KEY"
EOF
    test_case "Codex credential selection applies the active profile"
    profile_env="$(codex_fixture_env "$CODEX_PROFILE_HOME")"
    if [[ "$profile_env" == *"ROUTER_API_KEY=router-selected"* ]] &&
        [[ "$profile_env" != *"DIRECT_API_KEY="* ]] &&
        [[ "$profile_env" != *"OPENAI_API_KEY="* ]]; then
        test_pass
    else
        test_fail "Codex ignored the active profile's provider"
    fi

    CODEX_COMMENT_HOME="$TEST_TMP_DIR/codex-comments"
    mkdir -p "$CODEX_COMMENT_HOME/home"
    cat >"$CODEX_COMMENT_HOME/config.toml" <<'EOF'
# model_provider = "unused"
model_provider = "router" # selected provider

[model_providers.unused]
# env_key = "UNUSED_API_KEY"
name = "text # is not a comment"

[model_providers.router]
env_key = "ROUTER_API_KEY" # selected credential
EOF
    test_case "Codex credential selection parses TOML comments structurally"
    comment_env="$(codex_fixture_env "$CODEX_COMMENT_HOME")"
    if [[ "$comment_env" == *"ROUTER_API_KEY=router-selected"* ]] &&
        [[ "$comment_env" != *"UNUSED_API_KEY="* ]] &&
        [[ "$comment_env" != *"OPENAI_API_KEY="* ]]; then
        test_pass
    else
        test_fail "Codex TOML comments changed credential selection"
    fi

    CODEX_MISSING_HOME="$TEST_TMP_DIR/codex-missing-key"
    mkdir -p "$CODEX_MISSING_HOME/home"
    cat >"$CODEX_MISSING_HOME/config.toml" <<'EOF'
model_provider = "router"

[model_providers.unused]
env_key = "UNUSED_API_KEY"

[model_providers.router]
base_url = "http://127.0.0.1:11434/v1"
EOF
    test_case "Codex provider without env_key forwards no provider credential"
    missing_env="$(codex_fixture_env "$CODEX_MISSING_HOME")"
    if [[ "$missing_env" != *"UNUSED_API_KEY="* ]] &&
        [[ "$missing_env" != *"OPENAI_API_KEY="* ]] &&
        [[ "$missing_env" != *"DIRECT_API_KEY="* ]] &&
        [[ "$missing_env" != *"ROUTER_API_KEY="* ]]; then
        test_pass
    else
        test_fail "Codex forwarded an unrelated key for a provider without env_key"
    fi

    test_case "Codex TOML fallback resolves the same effective provider"
    fallback_key=$(OCTOPUS_FORCE_CODEX_TOML_FALLBACK=1 \
        python3 -I "$PLUGIN_DIR/scripts/helpers/read-codex-config.py" "$CODEX_PROFILE_HOME/config.toml")
    if [[ "$fallback_key" == "ROUTER_API_KEY" ]]; then
        test_pass
    else
        test_fail "fallback parser resolved '$fallback_key' instead of ROUTER_API_KEY"
    fi

    CODEX_INVALID_PROFILE_HOME="$TEST_TMP_DIR/codex-invalid-profile"
    mkdir -p "$CODEX_INVALID_PROFILE_HOME/home"
    cat >"$CODEX_INVALID_PROFILE_HOME/config.toml" <<'EOF'
model_provider = "router"
profile = "missing"

[model_providers.router]
env_key = "ROUTER_API_KEY"
EOF
    test_case "Codex missing active profile fails closed"
    invalid_profile_env="$(codex_fixture_env "$CODEX_INVALID_PROFILE_HOME")"
    if [[ "$invalid_profile_env" != *"_API_KEY="* ]]; then
        test_pass
    else
        test_fail "missing active profile caused a credential to be forwarded"
    fi

    # 1.3 AGY scoping — only Antigravity's explicit credentials/config are
    # forwarded into its minimal environment. Legacy gemini IDs canonicalize to
    # this same case arm and can never recover the retired Gemini credential path.
    AGY_ENV=$(awk 'index($0, "agy*|antigravity)"){flag=1} flag{print; if (/^[[:space:]]*;;[[:space:]]*$/) exit}' "$PLUGIN_DIR/scripts/lib/provider-routing.sh")
    if [[ -z "$AGY_ENV" ]]; then
        fail "AGY env block not found"
    elif grep -q 'AGY_AUTH_TOKEN' <<< "$AGY_ENV" &&
        grep -q 'ANTIGRAVITY_API_KEY' <<< "$AGY_ENV"; then
        pass "AGY env includes Antigravity credentials"
    else
        fail "AGY env missing Antigravity credentials"
    fi

    if grep -q 'OPENAI_API_KEY' <<< "$AGY_ENV"; then
        fail "AGY env leaks OPENAI_API_KEY"
    else
        pass "AGY env does NOT contain OPENAI_API_KEY"
    fi

    # 1.4 Perplexity — shell function provider, env -i skipped (#300)
    # perplexity_execute is a bash function dispatched by get_agent_command();
    # env -i cannot exec shell functions, so build_provider_env returns empty.
    PERP_CASE=$(grep -A10 '^[[:space:]]*perplexity\*)' "$PLUGIN_DIR/scripts/lib/provider-routing.sh" | head -11 || true)
    PERP_ENV=$(echo "$PERP_CASE" | grep 'env -i' | head -1 || true)
    if grep -q 'resolve_provider_env.*PERPLEXITY_API_KEY' <<< "$PERP_CASE"; then
        pass "Perplexity resolves PERPLEXITY_API_KEY before dispatch"
    else
        fail "Perplexity missing PERPLEXITY_API_KEY resolve"
    fi

    if grep -q 'return 0' <<< "$PERP_CASE"; then
        pass "Perplexity correctly returns empty env prefix (shell function)"
    else
        fail "Perplexity should return 0 (no env -i for shell function provider)"
    fi

    if grep -q 'PROVIDER_ENV_ARRAY=()' "$ALL_SRC" && grep -q 'PROVIDER_ENV_ARRAY\[@\]' "$ALL_SRC"; then
        pass "Provider env uses argv array tokens"
    else
        fail "Provider env array token handling missing"
    fi

    if grep -A20 'build_provider_env()' "$ALL_SRC" | grep -q 'MINGW.*return 0\|MSYS.*return 0\|Windows.*return 0'; then
        fail "Windows still disables env isolation instead of preserving PATH spaces with arrays"
    else
        pass "Windows PATH spaces do not disable env isolation"
    fi

    # 1.6 Missing API keys are tolerated under set -e (#336)
    for provider in codex agy perplexity openrouter; do
        test_case "build_provider_env $provider tolerates absent API keys under set -e"
        tmp_home="$TEST_TMP_DIR/missing-${provider}-home"
        tmp_pwd="$TEST_TMP_DIR/missing-${provider}-pwd"
        mkdir -p "$tmp_home" "$tmp_pwd"
        case_output=""
        if case_output=$(HOME="$tmp_home" bash -c '
      set -eo pipefail
      cd "$1"
      unset OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY PERPLEXITY_API_KEY OPENROUTER_API_KEY
      source "$2/scripts/lib/provider-routing.sh"
      build_provider_env "$3"
      echo ok
    ' _ "$tmp_pwd" "$PLUGIN_DIR" "$provider" 2>&1); then
            if [[ "$case_output" == *"ok"* ]]; then
                test_pass
            else
                test_fail "build_provider_env $provider returned without confirmation"
            fi
        else
            test_fail "build_provider_env $provider exited under set -e: $case_output"
        fi
    done

    # 1.7 AGY: unset credentials must not become empty-but-set variables.
    test_case "AGY env omits Antigravity credentials entirely when unset"
    tmp_home="$TEST_TMP_DIR/agy-unset-home"
    mkdir -p "$tmp_home"
    agy_env_output=$(HOME="$tmp_home" bash -c '
    set -eo pipefail
    unset AGY_AUTH_TOKEN ANTIGRAVITY_API_KEY
    cd "$1"
    source "$2/scripts/lib/provider-routing.sh"
    build_provider_env agy
    printf "%s\n" "${PROVIDER_ENV_ARRAY[@]}"
  ' _ "$tmp_home" "$PLUGIN_DIR" 2>&1)
    if grep -qE '^(AGY_AUTH_TOKEN|ANTIGRAVITY_API_KEY)=' <<< "$agy_env_output"; then
        test_fail "AGY credentials present as empty-but-set: $agy_env_output"
    else
        test_pass
    fi

    # 1.8 AGY forwards its explicit config and API-key inputs.
    test_case "AGY env forwards AGY_CONFIG and ANTIGRAVITY_API_KEY when set"
    tmp_home="$TEST_TMP_DIR/agy-forward-home"
    mkdir -p "$tmp_home"
    agy_env_output=$(HOME="$tmp_home" AGY_CONFIG="/tmp/agy-config" ANTIGRAVITY_API_KEY="agy-key" bash -c '
    set -eo pipefail
    source "$1/scripts/lib/provider-routing.sh"
    build_provider_env agy
    printf "%s\n" "${PROVIDER_ENV_ARRAY[@]}"
  ' _ "$PLUGIN_DIR" 2>&1)
    if grep -qx 'AGY_CONFIG=/tmp/agy-config' <<< "$agy_env_output" &&
        grep -qx 'ANTIGRAVITY_API_KEY=agy-key' <<< "$agy_env_output"; then
        test_pass
    else
        test_fail "AGY_CONFIG/ANTIGRAVITY_API_KEY not forwarded: $agy_env_output"
    fi

    # 1.9 Tool-loop helpers execute model-requested shell commands, so they must
    # receive only their selected credential and explicit runtime configuration.
    test_case "qualified OpenAI-compatible tool-loop env excludes ambient secrets"
    if OCTOPUS_AUDIT_SENTINEL="must-not-cross" \
        OPENAI_API_KEY="unrelated-openai-key" \
        OPENAI_COMPAT_API_KEY_ENV="COMPAT_TEST_KEY" \
        COMPAT_TEST_KEY="compat-test-key" \
        bash -c '
      set -eo pipefail
      source "$1/scripts/lib/provider-routing.sh"
      build_provider_env "openai-compatible-agent:vendor/model"
      "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''
        set -e
        test -z "${OCTOPUS_AUDIT_SENTINEL:-}"
        test -z "${OPENAI_API_KEY:-}"
        test "${COMPAT_TEST_KEY:-}" = "compat-test-key"
      '\''
    ' _ "$PLUGIN_DIR"; then
        test_pass
    else
        test_fail "qualified OpenAI-compatible helper inherited ambient credentials or lost its selected key"
    fi

    test_case "Atlas tool-loop env excludes ambient secrets"
    if OCTOPUS_AUDIT_SENTINEL="must-not-cross" \
        OPENAI_API_KEY="unrelated-openai-key" \
        ATLASCLOUD_API_KEY="atlas-test-key" \
        bash -c '
      set -eo pipefail
      source "$1/scripts/lib/provider-routing.sh"
      build_provider_env "atlascloud-agent:qwen/model"
      "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''
        set -e
        test -z "${OCTOPUS_AUDIT_SENTINEL:-}"
        test -z "${OPENAI_API_KEY:-}"
        test "${ATLASCLOUD_API_KEY:-}" = "atlas-test-key"
      '\''
    ' _ "$PLUGIN_DIR"; then
        test_pass
    else
        test_fail "Atlas helper inherited ambient credentials or lost ATLASCLOUD_API_KEY"
    fi

    test_case "Cheaper Inference tool-loop env excludes ambient secrets"
    if OCTOPUS_AUDIT_SENTINEL="must-not-cross" \
        OPENAI_API_KEY="unrelated-openai-key" \
        CHEAPER_INFERENCE_API_KEY="ci-test-key" \
        bash -c '
      set -eo pipefail
      source "$1/scripts/lib/provider-routing.sh"
      build_provider_env "cheaperinference-agent:gpt-5.4-mini"
      "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''
        set -e
        test -z "${OCTOPUS_AUDIT_SENTINEL:-}"
        test -z "${OPENAI_API_KEY:-}"
        test "${CHEAPER_INFERENCE_API_KEY:-}" = "ci-test-key"
      '\''
    ' _ "$PLUGIN_DIR"; then
        test_pass
    else
        test_fail "Cheaper Inference helper inherited ambient credentials or lost CHEAPER_INFERENCE_API_KEY"
    fi

    test_case "UberLLM tool-loop env excludes ambient secrets"
    if OCTOPUS_AUDIT_SENTINEL="must-not-cross" \
        OPENAI_API_KEY="unrelated-openai-key" \
        UBERLLM_API_KEY="ull-test-key" \
        bash -c '
      set -eo pipefail
      source "$1/scripts/lib/provider-routing.sh"
      build_provider_env "uberllm-agent:deepseek/deepseek-v4-flash"
      "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''
        set -e
        test -z "${OCTOPUS_AUDIT_SENTINEL:-}"
        test -z "${OPENAI_API_KEY:-}"
        test "${UBERLLM_API_KEY:-}" = "ull-test-key"
      '\''
    ' _ "$PLUGIN_DIR"; then
        test_pass
    else
        test_fail "UberLLM helper inherited ambient credentials or lost UBERLLM_API_KEY"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Suite 2: build_provider_env() is wired into spawn_agent()
    # ─────────────────────────────────────────────────────────────────────
    suite "2. spawn_agent() Integration"

    # 2.1 spawn_agent builds the provider environment before dispatch.
    spawn_body="$(
        source "$PROJECT_ROOT/scripts/lib/spawn.sh" || exit 1
        declare -f spawn_agent
    )"
    if awk '
        /^[[:space:]]*if ! build_provider_env[[:space:]]/ { env_built = 1 }
        /^[[:space:]]*(el)?if .*octopus_capture_provider_output[[:space:]]/ {
            launch_found = 1
            if (!env_built) exit 1
        }
        END { if (!launch_found) exit 1 }
    ' <<<"$spawn_body"; then
        pass "spawn_agent builds the provider environment before launch"
    else
        fail "spawn_agent must call build_provider_env before launching a provider"
    fi

    # 2.2 Credential isolation log line exists
    if grep -q 'Credential isolation active' "$ALL_SRC"; then
        pass "Credential isolation debug logging present"
    else
        fail "Missing credential isolation debug logging"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Suite 3: /octo:parallel launch.sh credential stripping
    # ─────────────────────────────────────────────────────────────────────
    suite "3. Parallel Work Package Isolation"

    PARALLEL_SKILL="$(resolve_claude_skill_path "flow-parallel")"

    # 3.1 launch.sh template strips provider keys
    if grep -q 'unset OPENAI_API_KEY' "$PARALLEL_SKILL"; then
        pass "launch.sh template strips OPENAI_API_KEY"
    else
        fail "launch.sh template does NOT strip OPENAI_API_KEY"
    fi

    if grep -q 'unset.*AGY_AUTH_TOKEN.*ANTIGRAVITY_API_KEY' "$PARALLEL_SKILL"; then
        pass "launch.sh template strips AGY credentials"
    else
        fail "launch.sh template does NOT strip AGY credentials"
    fi

    if grep -q 'unset.*PERPLEXITY_API_KEY' "$PARALLEL_SKILL"; then
        pass "launch.sh template strips PERPLEXITY_API_KEY"
    else
        fail "launch.sh template does NOT strip PERPLEXITY_API_KEY"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Suite 4: MCP Server env filtering
    # ─────────────────────────────────────────────────────────────────────
    suite "4. MCP Server Credential Handling"

    MCP_SRC="$PLUGIN_DIR/mcp-server/src/index.ts"
    SHARED_ADAPTER_SRC="$PLUGIN_DIR/shared/adapter-runtime.mjs"

    # 4.1 MCP server does not unconditionally pass all keys
    if grep -q 'OPENAI_API_KEY: process.env.OPENAI_API_KEY,' "$MCP_SRC"; then
        fail "MCP server unconditionally passes OPENAI_API_KEY"
    else
        pass "MCP server conditionally passes OPENAI_API_KEY"
    fi

    # 4.2 MCP server uses the shared, value-filtered provider allowlist
    if grep -q 'providerEnvironment(PROVIDER_ENV_ALLOWLIST)' "$MCP_SRC" &&
        grep -q '../../shared/adapter-runtime.mjs' "$MCP_SRC" &&
        grep -q 'export function providerEnvironment' "$SHARED_ADAPTER_SRC" &&
        jq -e '.schema_version == 1 and (.names | index("OPENAI_API_KEY") != null)' \
            "$PLUGIN_DIR/config/provider-env-allowlist.json" >/dev/null; then
        pass "MCP server uses the shared provider environment allowlist"
    else
        fail "MCP server missing shared provider environment filtering"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Suite 5: Security flag and disable switch
    # ─────────────────────────────────────────────────────────────────────
    suite "5. Security Controls"

    # 5.1 OCTOPUS_SECURITY_V870 disable switch exists
    if grep -q 'OCTOPUS_SECURITY_V870' "$ALL_SRC"; then
        pass "OCTOPUS_SECURITY_V870 disable switch exists"
    else
        fail "Missing OCTOPUS_SECURITY_V870 disable switch"
    fi

    # 5.2 Security defaults to enabled (true)
    if grep -q 'OCTOPUS_SECURITY_V870:-true' "$ALL_SRC"; then
        pass "Security defaults to enabled"
    else
        fail "Security does not default to enabled"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Suite 6: No literal quotes in env values (Issue #117)
    # read -ra treats escaped quotes as literal characters, corrupting
    # HOME/PATH and causing 401 auth failures in Codex CLI.
    # ─────────────────────────────────────────────────────────────────────
    suite "6. No Literal Quotes in build_provider_env() (Issue #117)"

    # 6.1 Codex env line must not contain escaped quotes around values
    if grep -q '\\\"' <<< "$codex_default_env"; then
        fail "Codex env contains escaped quotes — causes literal quote chars after read -ra (Issue #117)"
    else
        pass "Codex env free of escaped quotes"
    fi

    # 6.2 AGY env line must not contain escaped quotes around values
    if grep -q '\\\"' <<< "$AGY_ENV"; then
        fail "AGY env contains escaped quotes — causes literal quote chars after read -ra (Issue #117)"
    else
        pass "AGY env free of escaped quotes"
    fi

    # 6.3 Perplexity env line must not contain escaped quotes around values
    if grep -q '\\\"' <<< "$PERP_ENV"; then
        fail "Perplexity env contains escaped quotes — causes literal quote chars after read -ra (Issue #117)"
    else
        pass "Perplexity env free of escaped quotes"
    fi

    # ─────────────────────────────────────────────────────────────────────
    # Summary
    # ─────────────────────────────────────────────────────────────────────
    test_summary
}

run_provider_suite "$@" -- \
    group_provider_auth_validity \
    group_credential_isolation
