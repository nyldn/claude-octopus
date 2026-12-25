#!/usr/bin/env bash
# Regression coverage for the remaining #799 provider-status gaps. The banner
# and fleet builder must share one auth-aware admission result, and every
# registered dispatch seat needs an explicit banner state.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PARITY_FIXTURES="$PROJECT_ROOT/tests/fixtures/provider_parity"
if [[ "${1:-}" != --parity-worker ]]; then
    exec python3 -S "$PARITY_FIXTURES/run.py" "$BASH" "${BASH_SOURCE[0]}"
fi
PARITY_GROUP="provider-availability"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Provider availability parity (#799)"

CHECK_PROVIDERS="$PROJECT_ROOT/scripts/helpers/check-providers.sh"
BUILD_FLEET="$PROJECT_ROOT/scripts/helpers/build-fleet.sh"
FIXTURE_HOME="$TEST_TMP_DIR/home"
FAKE_BIN="$TEST_TMP_DIR/bin"
mkdir -p "$FIXTURE_HOME" "$FAKE_BIN"
# shellcheck source=tests/fixtures/provider_parity/queue.sh
source "$PARITY_FIXTURES/queue.sh"

for provider_bin in claude-agent vibe codex; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_BIN/$provider_bin"
    chmod +x "$FAKE_BIN/$provider_bin"
done

# Make a locally installed jq available even on macOS, where it is usually
# outside the system PATH. The readiness contract suite covers the Python
# fallback. Leave that fallback available when jq is absent.
if [[ ! -x /usr/bin/jq && ! -x /bin/jq ]] && jq_bin=$(type -P jq); then
    ln -s "$(cd "$(dirname "$jq_bin")" && pwd)/${jq_bin##*/}" "$FAKE_BIN/jq"
fi

provider_state() {
    local provider="$1"
    shift
    provider_env "OCTO_ALLOWED_PROVIDERS=$provider" "$@" bash "$CHECK_PROVIDERS" 2>/dev/null \
        | grep "^$provider:" | tail -1
}

# Keep the real banner and fleet entry points. Each case's HOME is private.
expect_state() {
    local provider="$1" status="$2" message="$3"
    shift 3
    if [[ "$(provider_state "$provider" "$@")" != "$provider:$status" ]]; then
        printf '%s\n' "$message"
        return 1
    fi
}

provider_env() {
    env -i "HOME=$FAKE_HOME" "PATH=$FAKE_BIN:/usr/bin:/bin" "TMPDIR=$TMPDIR" "$@"
}

expect_seat() {
    local seat="$1" message="$2" fleet
    shift 2
    if ! fleet=$(provider_env "$@" 2>/dev/null) || ! grep -q "^${seat}|" <<< "$fleet"; then
        printf '%s: %s\n' "$message" "$fleet"
        return 1
    fi
}

parity_case "Claude SDK binary without its API key is degraded" \
    expect_state claude-sdk degraded "Claude SDK binary-only state was not reported as degraded"
parity_case "Claude SDK key plus executable shim is available" \
    expect_state claude-sdk available "Claude SDK authenticated state was not reported as available" \
    "CLAUDE_SDK_API_KEY=fixture-key"

mkdir -p "$FIXTURE_HOME/.vibe"
printf 'api_key = "" # intentionally blank\n' > "$FIXTURE_HOME/.vibe/config.toml"
parity_case "Vibe rejects a blank credential file value" \
    expect_state vibe degraded "Vibe trusted a blank config credential"

printf 'export MISTRAL_API_KEY=profile-fixture-key\n' > "$FIXTURE_HOME/.profile"
parity_case "Vibe resolves a profile-backed credential before admission" \
    expect_state vibe available "Vibe ignored a profile-backed credential"
rm -f "$FIXTURE_HOME/.profile"

printf 'api_key = "fixture#value" # valid quoted hash\n' > "$FIXTURE_HOME/.vibe/config.toml"
parity_case "Vibe accepts a nonblank quoted credential" \
    expect_state vibe available "Vibe did not recognize a valid config credential"

parity_case "partial OpenAI-compatible configuration is degraded" \
    expect_state openai-compatible degraded "partial OpenAI-compatible configuration was not degraded" \
    "OPENAI_COMPAT_BASE_URL=https://example.test/v1"
parity_case "complete OpenAI-compatible configuration is available" \
    expect_state openai-compatible available "complete OpenAI-compatible configuration was not available" \
    "OPENAI_COMPAT_BASE_URL=https://example.test/v1" "OPENAI_COMPAT_API_KEY=fixture-key"

reject_whitespace() {
    local whitespace_states
    whitespace_states="$(
        provider_state openai-compatible "OPENAI_COMPAT_BASE_URL=   " "OPENAI_COMPAT_API_KEY=fixture-key"
        provider_state openai-compatible "OPENAI_COMPAT_BASE_URL=https://example.test/v1" "OPENAI_COMPAT_API_KEY=   "
        provider_state openai-compatible "OPENAI_COMPAT_BASE_URL=https://example.test/v1" "OPENAI_COMPAT_API_KEY_ENV=CUSTOM_KEY" "CUSTOM_KEY=   "
    )"
    if [[ "$(grep -c '^openai-compatible:degraded$' <<< "$whitespace_states")" -ne 3 ]]; then
        printf 'whitespace-only OpenAI-compatible settings were admitted: %s\n' "$whitespace_states"
        return 1
    fi
}
parity_case "OpenAI-compatible provider rejects whitespace-only configuration" reject_whitespace

failing_checker="$TEST_TMP_DIR/failing-provider-checker.sh"
printf '#!/usr/bin/env bash\nexit 23\n' > "$failing_checker"
chmod +x "$failing_checker"
reject_checker_error() {
    local checker_error
    if checker_error=$(provider_env "OCTOPUS_PROVIDER_CHECKER=$failing_checker" "$BUILD_FLEET" research quick fixture 2>&1); then
        printf '%s\n' "fleet ignored a failed provider admission gate"
        return 1
    elif ! grep -q 'provider admission check failed' <<< "$checker_error"; then
        printf 'fleet failed without reporting the provider gate: %s\n' "$checker_error"
        return 1
    fi
}
parity_case "fleet fails closed when the shared provider checker fails" reject_checker_error

reject_unauthenticated_codex() {
    local unauth_status=0 unauth_fleet
    unauth_fleet=$(provider_env "OCTO_ALLOWED_PROVIDERS=codex" "$BUILD_FLEET" review standard fixture 2>/dev/null) || unauth_status=$?
    if [[ "$unauth_status" -ne 1 ]] || grep -q '^codex|' <<< "$unauth_fleet"; then
        printf 'fleet auth gate returned status %s and output: %s\n' "$unauth_status" "$unauth_fleet"
        return 1
    fi
}
parity_case "fleet rejects an installed but unauthenticated Codex seat" reject_unauthenticated_codex

mkdir -p "$FIXTURE_HOME/.codex"
printf '{}\n' > "$FIXTURE_HOME/.codex/auth.json"
parity_case "fleet admits Codex after the shared auth gate passes" \
    expect_seat codex "fleet dropped authenticated Codex" \
    "OCTO_ALLOWED_PROVIDERS=codex" \
    "$BUILD_FLEET" review standard fixture

parity_case "fleet can seat an authenticated registered Vibe provider" \
    expect_seat vibe "authenticated Vibe was absent from the fleet" \
    "OCTO_ALLOWED_PROVIDERS=vibe" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet can seat an authenticated Claude SDK provider" \
    expect_seat claude-sdk "authenticated Claude SDK was absent from the fleet" \
    "OCTO_ALLOWED_PROVIDERS=claude-sdk" \
    "CLAUDE_SDK_API_KEY=fixture-key" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet can seat a configured OpenAI-compatible provider" \
    expect_seat openai-compatible "configured OpenAI-compatible seat was absent from the fleet" \
    "OCTO_ALLOWED_PROVIDERS=openai-compatible" \
    "OPENAI_COMPAT_BASE_URL=https://example.test/v1" \
    "OPENAI_COMPAT_API_KEY=fixture-key" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured Atlas Cloud to its executable agent type" \
    expect_seat atlascloud-agent "Atlas Cloud did not map to atlascloud-agent" \
    "OCTO_ALLOWED_PROVIDERS=atlascloud" \
    "ATLASCLOUD_API_KEY=fixture-key" \
    "ATLASCLOUD_MODEL=fixture/model" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured Cheaper Inference to its executable agent type" \
    expect_seat cheaperinference-agent "Cheaper Inference did not map to cheaperinference-agent" \
    "OCTO_ALLOWED_PROVIDERS=cheaperinference" \
    "CHEAPER_INFERENCE_API_KEY=fixture-key" \
    "CHEAPER_INFERENCE_MODEL=gpt-5.4-mini" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured UberLLM to its executable agent type" \
    expect_seat uberllm-agent "UberLLM did not map to uberllm-agent" \
    "OCTO_ALLOWED_PROVIDERS=uberllm" \
    "UBERLLM_API_KEY=fixture-key" \
    "UBERLLM_MODEL=deepseek/deepseek-v4-flash" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured TrustedRouter to its executable agent type" \
    expect_seat trustedrouter-agent "TrustedRouter did not map to trustedrouter-agent" \
    "OCTO_ALLOWED_PROVIDERS=trustedrouter" \
    "TRUSTEDROUTER_API_KEY=fixture-key" \
    "TRUSTEDROUTER_MODEL=deepseek/deepseek-v4-flash" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured API Route to its executable agent type" \
    expect_seat api-route-agent "API Route did not map to api-route-agent" \
    "OCTO_ALLOWED_PROVIDERS=api-route" \
    "API_ROUTE_API_KEY=fixture-key" \
    "API_ROUTE_MODEL=deepseek-v4.1-flash" \
    "$BUILD_FLEET" research quick fixture

parity_case "fleet maps configured LiteLLM to its executable agent type" \
    expect_seat litellm-agent "LiteLLM did not map to litellm-agent" \
    "OCTO_ALLOWED_PROVIDERS=litellm" \
    "LITELLM_API_KEY=fixture-key" \
    "LITELLM_BASE_URL=http://localhost:4000" \
    "LITELLM_MODEL=gpt-4.1-mini" \
    "$BUILD_FLEET" research quick fixture

reject_duplicate_family() {
    local model="$1" fleet
    fleet="$(provider_env \
        "OCTO_ALLOWED_PROVIDERS=codex,uberllm,api-route" "OPENAI_API_KEY=fixture-key" \
        "UBERLLM_API_KEY=fixture-key" "UBERLLM_MODEL=$model" \
        "UBERLLM_ALLOWED_MODELS=openai/gpt-5.6-sol" \
        "API_ROUTE_API_KEY=fixture-key" "API_ROUTE_MODEL=google/gemini-4-argon" \
        "$BUILD_FLEET" research quick fixture 2>/dev/null)"
    if ! grep -q '^codex' <<< "$fleet" || ! grep -q '^api-route-agent|' <<< "$fleet" ||
       grep -q '^uberllm-agent|' <<< "$fleet"; then
        printf 'fleet selected duplicate model families: %s\n' "$fleet"
        return 1
    fi
}

for model in openai/gpt-5.6-sol vendor/blocked; do
    parity_case "fleet skips an UberLLM OpenAI-family duplicate after resolving $model" reject_duplicate_family "$model"
done

parity_finish

test_case "parity supervisor stops descendant processes and removes scratch on SIGTERM"
probe_dir="$TEST_TMP_DIR/supervisor-cancel-probe"
mkdir -p "$probe_dir/tmp"
probe_script="$probe_dir/fixture.sh"
probe_pid_file="$probe_dir/descendant.pid"
probe_root_file="$probe_dir/inner.root"
cat > "$probe_script" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "--parity-worker" ]] && shift
python3 - "$1" <<'PY' >/dev/null 2>&1 &
import os, sys, time
os.setpgrp()
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    handle.write(f"{os.getpid()}\n")
time.sleep(60)
PY
printf '%s\n' "$TEST_TMP_DIR" > "$2"
sleep 60
EOF
chmod +x "$probe_script"

TEST_TMP_DIR="$probe_dir/tmp" \
    python3 "$PROJECT_ROOT/tests/fixtures/provider_parity/run.py" \
    "$BASH" "$probe_script" "$probe_pid_file" "$probe_root_file" >/dev/null 2>&1 &
sup_pid=$!

waited=0
while [[ ( ! -s "$probe_pid_file" || ! -s "$probe_root_file" ) && "$waited" -lt 200 ]]; do
    sleep 0.05
    waited=$((waited + 1))
done

if [[ ! -s "$probe_pid_file" || ! -s "$probe_root_file" ]]; then
    kill -KILL "$sup_pid" 2>/dev/null || true
    wait "$sup_pid" 2>/dev/null || true
    test_fail "parity cancellation fixture never published descendant PID and scratch root"
else
    desc_pid="$(tr -d '[:space:]' < "$probe_pid_file")"
    inner_root="$(tr -d '\r\n' < "$probe_root_file")"
    kill -TERM "$sup_pid" 2>/dev/null || true
    sup_rc=0
    wait "$sup_pid" || sup_rc=$?
    desc_stat="$(ps -p "$desc_pid" -o stat= 2>/dev/null | tr -d '[:space:]' || true)"
    desc_alive=0
    if [[ -n "$desc_stat" && "${desc_stat#Z}" == "$desc_stat" ]]; then
        desc_alive=1
        kill -KILL "$desc_pid" 2>/dev/null || true
    fi
    if [[ "$sup_rc" -ne 143 ]]; then
        test_fail "expected supervisor exit 143 on SIGTERM, got $sup_rc (desc_alive=$desc_alive)"
    elif [[ "$desc_alive" -ne 0 ]]; then
        test_fail "descendant PID $desc_pid stayed alive (stat=$desc_stat) after supervisor exited"
    elif [[ -e "$inner_root" ]]; then
        test_fail "inner scratch root $inner_root remained after supervisor SIGTERM"
    else
        test_pass
    fi
fi

test_summary
