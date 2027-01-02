#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_openai_compatible_agent() {
    # Tests for OpenAI-compatible tool-loop agent dispatch.

    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "OpenAI-compatible tool-loop agent"

    # Keep cache-key assertions independent of the caller's configured cost mode.
    unset OCTOPUS_COST_MODE

    pass() {
        test_case "$1"
        test_pass
    }
    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }

    MODEL_RESOLVER="$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    DISPATCH="$PROJECT_ROOT/scripts/lib/dispatch.sh"
    HELPER="$PROJECT_ROOT/scripts/helpers/openai-compatible-agent.py"

    log() { :; }
    migrate_provider_config() { :; }
    validate_model_allowed() { return 0; }
    opus_default_model() { echo "claude-opus-4.8"; }
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    PROVIDER_CODEX_INSTALLED="false"

    if bash -n "$DISPATCH" && bash -n "$MODEL_RESOLVER" && python3 -I -B - "$HELPER" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
compile(path.read_bytes(), str(path), "exec")
PY
    then
        pass "agent scripts have valid syntax"
    else
        fail "agent scripts have valid syntax" "syntax error"
    fi

    test_case "openai-compatible agent blocks quoted home-directory deletes"
    if python3 -I -B - "$HELPER" <<'PY'
import importlib.util
from pathlib import Path
import sys

path = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("openai_compatible_agent", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

blocked = (
    'rm -rf "$HOME"',
    "rm -rf '${HOME}'",
    'rm -fr "${HOME}/cache"',
    'rm -rf "$HOME"/cache',
    'rm -rf "${HOME}"/cache',
    "rm --recursive --force /Users/example",
)
assert all(module.command_is_blocked(command) for command in blocked)
assert module.command_is_blocked("rm -rf relative-cache") is None
PY
    then
        test_pass
    else
        test_fail "quoted or braced home-directory delete bypassed the command guardrail"
    fi

    TEST_HOME="$TEST_TMP_DIR/home"
    mkdir -p "$TEST_HOME"

    # shellcheck source=scripts/lib/model-resolver.sh
    source "$MODEL_RESOLVER"
    # shellcheck source=scripts/lib/dispatch.sh
    source "$DISPATCH"

    export PLUGIN_DIR="$PROJECT_ROOT"
    export OPENAI_COMPAT_BASE_URL="https://example.invalid/v1"
    export OPENAI_API_KEY="test-key"

    test_case "openai-compatible-agent honors OPENAI_COMPAT_MODEL"
    model=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-agent" OPENAI_COMPAT_MODEL="vendor/model-pro" get_agent_model openai-compatible-agent 2>/dev/null)
    if [[ "$model" == "vendor/model-pro" ]]; then
        test_pass
    else
        test_fail "expected vendor/model-pro, got ${model:-<empty>}"
    fi

    test_case "openai-compatible-agent is available with default OPENAI_API_KEY"
    if OPENAI_COMPAT_BASE_URL="https://example.invalid/v1" OPENAI_API_KEY="test-key" is_agent_available_v2 openai-compatible-agent; then
        test_pass
    else
        test_fail "expected default OPENAI_API_KEY configuration to be available"
    fi

    test_case "openai-compatible-agent dispatch uses generic helper and cwd"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-cmd" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-compatible-agent 2>/dev/null)
    if assert_contains "$cmd" "scripts/helpers/openai-compatible-agent.py" "helper path" &&
        assert_contains "$cmd" "--provider generic" "generic provider" &&
        assert_contains "$cmd" "--model vendor/model-fast" "configured model" &&
        assert_contains "$cmd" "--cwd /tmp/octo-cwd" "cwd flag"; then
        test_pass
    fi

    test_case "qualified openai-compatible seat uses provider-file runtime config and exact model"
    CONFIG_ONLY_HOME="$TEST_TMP_DIR/config-only-home"
    mkdir -p "$CONFIG_ONLY_HOME/.claude-octopus/config"
    cat >"$CONFIG_ONLY_HOME/.claude-octopus/config/providers.json" <<'JSON'
{
  "version": "3.0",
  "providers": {
    "openai-compatible-agent": {
      "base_url": "https://config-only.invalid/v1",
      "api_key_env": "CONFIG_ONLY_COMPAT_KEY"
    }
  }
}
JSON
    qualified_cmd="$({
        unset OPENAI_COMPAT_BASE_URL OPENAI_COMPAT_API_KEY_ENV OPENAI_API_KEY
        HOME="$CONFIG_ONLY_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-qualified" \
            CONFIG_ONLY_COMPAT_KEY="config-key" \
            get_agent_command 'openai-compatible-agent:vendor/exact-model' review code-reviewer
    } 2>/dev/null || true)"
    if assert_contains "$qualified_cmd" "--base-url https://config-only.invalid/v1" "provider-file base URL" &&
        assert_contains "$qualified_cmd" "--api-key-env CONFIG_ONLY_COMPAT_KEY" "provider-file credential name" &&
        assert_contains "$qualified_cmd" "--model vendor/exact-model" "exact qualified model"; then
        test_pass
    fi

    test_case "openai-compatible review dispatch disables model tools"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-review-no-tools" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-compatible-agent review code-reviewer 2>/dev/null)
    if assert_contains "$cmd" "--tool-policy none" "review tool policy"; then
        test_pass
    fi

    test_case "OpenAI-compatible constrained role disables model tools outside review"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-role-no-tools" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-compatible-agent implementation code-reviewer 2>/dev/null)
    if assert_contains "$cmd" "--tool-policy none" "constrained role tool policy"; then
        test_pass
    fi

    test_case "Atlas review dispatch disables model tools"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="atlas-review-no-tools" PWD="/tmp/octo-cwd" ATLASCLOUD_MODEL="qwen/model" get_agent_command atlascloud-agent review code-reviewer 2>/dev/null)
    if assert_contains "$cmd" "--provider atlascloud" "Atlas provider" &&
        assert_contains "$cmd" "--tool-policy none" "Atlas review tool policy"; then
        test_pass
    fi

    test_case "Atlas readonly persona disables model tools outside review"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="atlas-role-no-tools" PWD="/tmp/octo-cwd" ATLASCLOUD_MODEL="qwen/model" get_agent_command atlascloud-agent implementation backend-architect 2>/dev/null)
    if assert_contains "$cmd" "--tool-policy none" "Atlas readonly persona policy"; then
        test_pass
    fi

    test_case "Cheaper Inference review dispatch disables model tools"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="ci-review-no-tools" PWD="/tmp/octo-cwd" CHEAPER_INFERENCE_MODEL="gpt-5.4-mini" get_agent_command cheaperinference-agent review code-reviewer 2>/dev/null)
    if assert_contains "$cmd" "--provider cheaperinference" "Cheaper Inference provider" &&
        assert_contains "$cmd" "--model gpt-5.4-mini" "Cheaper Inference model" &&
        assert_contains "$cmd" "--tool-policy none" "Cheaper Inference review tool policy"; then
        test_pass
    fi

    test_case "Cheaper Inference dispatch fails closed without a model"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="ci-no-model" PWD="/tmp/octo-cwd" CHEAPER_INFERENCE_MODEL="" OCTOPUS_CHEAPERINFERENCE_MODEL="" OPENAI_COMPAT_MODEL="" get_agent_command cheaperinference-agent implementation implementer >/dev/null 2>&1; then
        test_fail "expected cheaperinference-agent without a model to be rejected"
    else
        test_pass
    fi

    test_case "UberLLM review dispatch disables model tools"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="ull-review-no-tools" PWD="/tmp/octo-cwd" UBERLLM_MODEL="deepseek/deepseek-v4-flash" get_agent_command uberllm-agent review code-reviewer 2>/dev/null)
    if assert_contains "$cmd" "--provider uberllm" "UberLLM provider" &&
        assert_contains "$cmd" "--model deepseek/deepseek-v4-flash" "UberLLM model" &&
        assert_contains "$cmd" "--tool-policy none" "UberLLM review tool policy"; then
        test_pass
    fi

    test_case "UberLLM dispatch fails closed without a model"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="ull-no-model" PWD="/tmp/octo-cwd" UBERLLM_MODEL="" OCTOPUS_UBERLLM_MODEL="" OPENAI_COMPAT_MODEL="" get_agent_command uberllm-agent implementation implementer >/dev/null 2>&1; then
        test_fail "expected uberllm-agent without a model to be rejected"
    else
        test_pass
    fi

    test_case "UberLLM dispatch binds endpoint and credential despite generic overrides"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="ull-bound-endpoint" \
        PWD="/tmp/octo-cwd" UBERLLM_MODEL="vendor/model" OCTOPUS_SECURITY_V870=false \
        get_agent_command uberllm-agent review code-reviewer 2>/dev/null)
    if python3 -I -B - "$HELPER" "$cmd" <<'PY'
import importlib.util
import os
import shlex
import sys

spec = importlib.util.spec_from_file_location("compat_agent", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
command = shlex.split(sys.argv[2])
os.environ.update(OPENAI_COMPAT_BASE_URL="https://other-service.invalid/v1",
                  OPENAI_COMPAT_API_KEY_ENV="OTHER_SERVICE_KEY",
                  OTHER_SERVICE_KEY="other-fixture", UBERLLM_API_KEY="uberllm-fixture")
seen = []
def transport(url, key, model, headers, messages, **kwargs):
    seen.append((url, key, model, kwargs["tool_policy"]))
    return {"choices": [{"message": {"content": "fixture complete"}}]}
module.api_call = transport
sys.argv = command + ["--prompt", "inert fixture"]
assert module.main() == 0
assert seen == [("https://api.martllm.com/v1", "uberllm-fixture", "vendor/model", "none")], seen
PY
    then
        test_pass
    else
        test_fail "generic endpoint or credential selector redirected named-provider dispatch"
    fi

    test_case "write-capable tool-loop roles retain tools"
    generic_cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-write-tools" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-compatible-agent implementation implementer 2>/dev/null)
    atlas_cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="atlas-write-tools" PWD="/tmp/octo-cwd" ATLASCLOUD_MODEL="qwen/model" get_agent_command atlascloud-agent implementation implementer 2>/dev/null)
    if [[ "$generic_cmd" == *"--tool-policy none"* || "$atlas_cmd" == *"--tool-policy none"* ]]; then
        test_fail "write-capable implementer unexpectedly lost tool access"
    else
        test_pass
    fi

    test_case "openai-compatible-agent rejects unsafe model names before dispatch"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-cmd-unsafe" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="bad;touch" get_agent_command openai-compatible-agent unsafe-phase >/dev/null 2>&1; then
        test_fail "expected unsafe OPENAI_COMPAT_MODEL to be rejected"
    else
        test_pass
    fi

    test_case "openai-compatible-agent rejects unsafe cwd before dispatch"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-cwd-unsafe" PWD="/tmp/octo cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-compatible-agent cwd-phase >/dev/null 2>&1; then
        test_fail "expected unsafe PWD to be rejected"
    else
        test_pass
    fi

    test_case "openai-compatible-agent rejects model env override metacharacters"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-env-unsafe" OCTOPUS_OPENAI_COMPATIBLE_AGENT_MODEL="bad;touch" get_agent_model openai-compatible-agent env-phase >/dev/null 2>&1; then
        test_fail "expected unsafe OCTOPUS_OPENAI_COMPATIBLE_AGENT_MODEL to be rejected"
    else
        test_pass
    fi

    test_case "openai-compatible-agent rejects invalid allowlist fallback model"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-fallback-unsafe" OPENAI_COMPAT_MODEL="vendor/model-fast" OPENAI_COMPAT_ALLOWED_MODELS="/tmp/model" get_agent_model openai-compatible-agent fallback-phase >/dev/null 2>&1; then
        test_fail "expected invalid allowlist fallback model to be rejected"
    else
        test_pass
    fi

    test_case "openai-compatible-agent reads valid memory cache and clears unsafe entries"
    cache_key="MC_V2_openai_compatible_agent_A_openai_compatible_agent_P_memcache_R__M_standard_RP_off_TC_none_C_no_config"
    cache_var="_OCTO_MODEL_CACHE_${cache_key}"
    out_file="$TEST_TMP_DIR/openai-compatible-memory-cache-model.out"
    printf -v "$cache_var" "%s" "vendor/model-fast"
    if ! HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-memcache" resolve_octopus_model openai-compatible-agent openai-compatible-agent memcache "" >"$out_file" 2>/dev/null; then
        test_fail "expected resolver to read valid memory cache entry"
    elif [[ "$(cat "$out_file")" != "vendor/model-fast" ]]; then
        test_fail "expected resolver to return the seeded valid memory cache entry"
    else
        printf -v "$cache_var" "%s" "bad;touch"
        if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-memcache" resolve_octopus_model openai-compatible-agent openai-compatible-agent memcache "" >"$out_file" 2>/dev/null; then
            test_fail "expected resolver to fail closed after rejecting an unsafe cache entry without an explicit generic model"
        elif [[ "$(cat "$out_file")" == "bad;touch" ]]; then
            test_fail "expected unsafe memory cache model not to be returned"
        elif [[ -n "${!cache_var:-}" ]]; then
            test_fail "expected unsafe memory cache entry to be cleared after being read"
        else
            test_pass
        fi
    fi
    unset "$cache_var" 2>/dev/null || true

    test_case "openai-compatible-agent rejects model names with backslashes"
    if HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-backslash" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL='vendor/model\' get_agent_command openai-compatible-agent backslash-phase >/dev/null 2>&1; then
        test_fail "expected model ending in backslash to be rejected"
    else
        test_pass
    fi

    test_case "openai-compatible-agent omits max_tokens when configured as provider default"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, json, os
helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []
class Response:
    def __enter__(self): return self
    def __exit__(self, *args): return False
    def read(self): return b'{"choices":[{"message":{"content":"ok"}}]}'
def fake_urlopen(req, timeout):
    seen.append(json.loads(req.data.decode()))
    return Response()
mod.open_credentialed_request = fake_urlopen
mod.api_call("https://example.invalid/v1", "key", "model", {}, [{"role":"user","content":"hi"}], request_timeout=1, max_retries=1)
assert "max_tokens" not in seen[-1], seen[-1]
mod.api_call("https://example.invalid/v1", "key", "model", {}, [{"role":"user","content":"hi"}], max_tokens=0, request_timeout=1, max_retries=1)
assert "max_tokens" not in seen[-1], seen[-1]
mod.api_call("https://example.invalid/v1", "key", "model", {}, [{"role":"user","content":"hi"}], max_tokens=123, request_timeout=1, max_retries=1)
assert seen[-1]["max_tokens"] == 123, seen[-1]
PYTEST
    then
        test_pass
    else
        test_fail "expected provider-default and max_tokens=0 to omit max_tokens from request payload"
    fi

    test_case "openai-compatible-agent omits tools in no-tools mode"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, json, os
helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent_no_tools", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []
class Response:
    def __enter__(self): return self
    def __exit__(self, *args): return False
    def read(self): return b'{"choices":[{"message":{"content":"ok"}}]}'
def fake_urlopen(req, timeout):
    seen.append(json.loads(req.data.decode()))
    return Response()
mod.open_credentialed_request = fake_urlopen
messages = [{"role":"user","content":"review"}]
mod.api_call("https://example.invalid/v1", "key", "model", {}, messages, request_timeout=1, max_retries=1, tool_policy="none")
assert "tools" not in seen[-1], seen[-1]
assert "tool_choice" not in seen[-1], seen[-1]
mod.api_call("https://example.invalid/v1", "key", "model", {}, messages, request_timeout=1, max_retries=1, tool_policy="auto")
assert seen[-1]["tools"], seen[-1]
assert seen[-1]["tool_choice"] == "auto", seen[-1]
PYTEST
    then
        test_pass
    else
        test_fail "no-tools mode still exposed file or shell tools to the review model"
    fi

    test_case "OpenAI-compatible Astra guard recognizes provider namespaces"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, os
helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent_astra", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
assert mod.is_astra_model("gpt-6-astra")
assert mod.is_astra_model("openai/gpt-6-astra")
assert mod.is_astra_model("openrouter:openai/gpt-6-astra")
assert not mod.is_astra_model("gpt-6-astra-preview")
PYTEST
    then
        test_pass
    else
        test_fail "provider namespace bypassed the Astra Chat Completions guard"
    fi

    test_case "GPT-6 Chat Completions validates effort and tools before any request"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, json, os
spec = importlib.util.spec_from_file_location("chat_model_contract", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []
class Response:
    def __enter__(self): return self
    def __exit__(self, *args): return False
    def read(self): return b'{"choices":[{"message":{"content":"ok"}}]}'
def fake_request(req, timeout):
    seen.append(json.loads(req.data))
    return Response()
mod.open_credentialed_request = fake_request
def call(model, effort, policy):
    return mod.api_call("https://example.invalid/v1", "key", model, {}, [], reasoning_effort=effort, tool_policy=policy, max_retries=1)
for model in ("gpt-6-astra", "gpt-6.1-sol"):
    for transport in (model, "openai/" + model, "openrouter:openai/" + model, "openai/" + model + ":nitro", "openrouter:openai/" + model + ":floor"):
        for effort, policy in ((None, "auto"), ("high", "auto"), ("none", "none"), ("minimal", "none")):
            before = len(seen)
            try: call(transport, effort, policy)
            except ValueError: pass
            else: raise AssertionError((transport, effort, policy, "invalid request admitted"))
            assert len(seen) == before, "validation happened after transport"
        call(transport, "high", "none")
        assert "temperature" not in seen[-1] and "tools" not in seen[-1], seen[-1]
        assert seen[-1]["reasoning_effort"] == "high", seen[-1]
for model in ("gpt-6-sol", "gpt-6-luna"):
    for transport in (model, "openai/" + model, "openrouter:openai/" + model, "openai/" + model + ":nitro"):
        for effort in (None, "high"):
            before = len(seen)
            try: call(transport, effort, "auto")
            except ValueError: pass
            else: raise AssertionError((transport, effort, "reasoning with tools admitted"))
            assert len(seen) == before
        call(transport, "none", "auto")
        assert seen[-1]["reasoning_effort"] == "none" and seen[-1]["tools"], seen[-1]
        assert seen[-1]["temperature"] == 0, seen[-1]
        call(transport, None, "none")
        assert "temperature" not in seen[-1] and "reasoning_effort" not in seen[-1], seen[-1]
for transport in ("gpt-6.1-terra", "openai/gpt-6.1-terra", "openrouter:openai/gpt-6.1-terra:floor", "gpt-6.1-terra:nitro"):
    for effort in (None, "none", "low", "medium", "high", "xhigh", "max"):
        before = len(seen)
        try: call(transport, effort, "auto")
        except ValueError: pass
        else: raise AssertionError((transport, effort, "Terra tools admitted"))
        assert len(seen) == before
        call(transport, effort, "none")
        assert "tools" not in seen[-1], seen[-1]
        assert ("temperature" in seen[-1]) == (effort == "none"), seen[-1]
    before = len(seen)
    try: call(transport, "minimal", "none")
    except ValueError: pass
    else: raise AssertionError((transport, "minimal effort admitted"))
    assert len(seen) == before
call("gpt-6.1-sol-preview", None, "auto")
assert seen[-1]["temperature"] == 0 and seen[-1]["tools"], seen[-1]
PYTEST
    then
        test_pass
    else
        test_fail "GPT-6 request guard allowed unsupported tools, effort, or sampling"
    fi

    test_case "GPT-6 required none effort cannot be dropped after gateway rejection"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, io, os, urllib.error
spec = importlib.util.spec_from_file_location("required_chat_effort", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []
def reject(req, timeout):
    seen.append(req)
    raise urllib.error.HTTPError(req.full_url, 400, "Bad Request", {}, io.BytesIO(b'{"error":"unsupported parameter reasoning_effort"}'))
mod.open_credentialed_request = reject
for model in ("gpt-6-sol", "openai/gpt-6-luna:nitro"):
    before = len(seen)
    try:
        mod.api_call("https://example.invalid/v1", "key", model, {}, [], reasoning_effort="none", tool_policy="auto")
    except RuntimeError as error:
        assert "gateway rejected required reasoning_effort=none" in str(error), error
    else: raise AssertionError("required reasoning effort was dropped")
    assert len(seen) == before + 1, "invalid retry reached the gateway"
PYTEST
    then
        test_pass
    else
        test_fail "gateway rejection dropped required none effort or hid the cause"
    fi

    test_case "openai-compatible-agent main treats unset and zero as provider default"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, os, pathlib, sys, tempfile

helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent_main_tokens", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

seen = []
def fake_api_call(*args, **kwargs):
    seen.append(kwargs.get("max_tokens"))
    return {"choices": [{"message": {"content": "ok"}, "finish_reason": "stop"}]}
mod.api_call = fake_api_call

with tempfile.TemporaryDirectory() as cwd:
    base_argv = [
        "openai-compatible-agent.py",
        "--provider", "generic",
        "--base-url", "https://example.invalid/v1",
        "--api-key-env", "TEST_PROVIDER_KEY",
        "--model", "vendor/model",
        "--cwd", cwd,
        "--prompt", "verify",
    ]
    old_argv = sys.argv[:]
    old_key = os.environ.get("TEST_PROVIDER_KEY")
    old_limit = os.environ.get("OPENAI_COMPAT_MAX_TOKENS")
    try:
        os.environ["TEST_PROVIDER_KEY"] = "test-key"

        os.environ.pop("OPENAI_COMPAT_MAX_TOKENS", None)
        sys.argv = base_argv
        assert mod.main() == 0
        assert seen[-1] == 0, seen

        os.environ["OPENAI_COMPAT_MAX_TOKENS"] = "0"
        sys.argv = base_argv
        assert mod.main() == 0
        assert seen[-1] == 0, seen

        os.environ["OPENAI_COMPAT_MAX_TOKENS"] = "4096"
        sys.argv = base_argv
        assert mod.main() == 0
        assert seen[-1] == 4096, seen
    finally:
        sys.argv = old_argv
        if old_key is None:
            os.environ.pop("TEST_PROVIDER_KEY", None)
        else:
            os.environ["TEST_PROVIDER_KEY"] = old_key
        if old_limit is None:
            os.environ.pop("OPENAI_COMPAT_MAX_TOKENS", None)
        else:
            os.environ["OPENAI_COMPAT_MAX_TOKENS"] = old_limit
PYTEST
    then
        test_pass
    else
        test_fail "expected main() to omit provider limit for unset/0 and forward positive overrides"
    fi

    test_case "openai-compatible-agent does not impose an Octopus turn cap"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, os, sys, tempfile

helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent_no_turn_cap", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

calls = {"n": 0}
def fake_api_call(*args, **kwargs):
    calls["n"] += 1
    if calls["n"] <= 25:
        return {
            "choices": [{
                "message": {
                    "content": "",
                    "tool_calls": [{
                        "id": "call-" + str(calls["n"]),
                        "function": {"name": "git_diff", "arguments": "{}"},
                    }],
                },
                "finish_reason": "tool_calls",
            }]
        }
    return {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}

mod.api_call = fake_api_call
mod.tool_exec = lambda *args, **kwargs: "ok"

with tempfile.TemporaryDirectory() as cwd:
    old_argv = sys.argv[:]
    old_key = os.environ.get("TEST_PROVIDER_KEY")
    try:
        os.environ["TEST_PROVIDER_KEY"] = "test-key"
        sys.argv = [
            "openai-compatible-agent.py",
            "--provider", "generic",
            "--base-url", "https://example.invalid/v1",
            "--api-key-env", "TEST_PROVIDER_KEY",
            "--model", "vendor/model",
            "--cwd", cwd,
            "--prompt", "verify",
        ]
        assert mod.main() == 0
        assert calls["n"] == 26, calls
    finally:
        sys.argv = old_argv
        if old_key is None:
            os.environ.pop("TEST_PROVIDER_KEY", None)
        else:
            os.environ["TEST_PROVIDER_KEY"] = old_key
PYTEST
    then
        test_pass
    else
        test_fail "expected the provider loop to continue past the former 20-turn Octopus cap"
    fi

    test_case "openai-compatible-agent retries transient HTTP errors"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, io, os, urllib.error
helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.time.sleep = lambda _seconds: None
calls = {"n": 0}
class Response:
    def __enter__(self): return self
    def __exit__(self, *args): return False
    def read(self): return b'{"choices":[{"message":{"content":"ok"}}]}'
def fake_urlopen(req, timeout):
    calls["n"] += 1
    if calls["n"] == 1:
        raise urllib.error.HTTPError(req.full_url, 503, "unavailable", {}, io.BytesIO(b'temporary'))
    return Response()
mod.open_credentialed_request = fake_urlopen
result = mod.api_call("https://example.invalid/v1", "key", "model", {}, [{"role":"user","content":"hi"}], max_tokens=0, request_timeout=1, max_retries=2)
assert calls["n"] == 2, calls
assert result["choices"][0]["message"]["content"] == "ok"
PYTEST
    then
        test_pass
    else
        test_fail "expected transient HTTP failure to be retried"
    fi

    test_case "chat accepts a base or complete endpoint and rejects error envelopes before consuming choices"
    if python3 -I -B - "$HELPER" <<'PYTEST'
import importlib.util, io, json, sys
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("compat_agent", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
root = "https://example.invalid/gateway/v1"
endpoint = root + "/chat/completions"
choice = {"message": {"content": "partial"}}
for base in (root, root + "///", endpoint, endpoint + "///"):
    result = {"error": None, "choices": [choice]}
    with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(json.dumps(result).encode())) as send:
        assert mod.api_call(base + "?v=1", "fixture", "model", {}, []) == result
        assert send.call_args.args[0].full_url == endpoint + "?v=1"

for result in ({"error": {"message": "private detail"}, "choices": [choice]},
               {"error": "private detail"}, {"choices": []}, {"choices": [None]}, []):
    with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(json.dumps(result).encode())) as send:
        try:
            mod.api_call(root, "fixture", "model", {}, [])
        except RuntimeError as error:
            assert "private detail" not in str(error)
        else:
            raise AssertionError("accepted a failed or malformed completion")
        send.assert_called_once()

accepted_failures = []
for failure in ({"error": {"message": "private detail"}}, {"finish_reason": "error"}):
    result = {"choices": [{**choice, **failure}]}
    with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(json.dumps(result).encode())) as send:
        try:
            mod.api_call(root, "fixture", "model", {}, [])
        except RuntimeError as error:
            assert "private detail" not in str(error)
        else:
            accepted_failures.extend(failure)
        send.assert_called_once()
assert not accepted_failures, f"accepted failed choices: {accepted_failures}"

tool_choice = {"finish_reason": "tool_calls", "message": {"content": None, "tool_calls": [
    {"id": "call-1", "type": "function", "function": {"name": "git_diff", "arguments": "{}"}}
]}}
result = {"choices": [tool_choice]}
with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(json.dumps(result).encode())) as send:
    assert mod.api_call(root, "fixture", "model", {}, []) == result
    send.assert_called_once()

valid_call = tool_choice["message"]["tool_calls"][0]
for calls in ({}, [None], [valid_call, None],
              [dict(valid_call, id=None)], [dict(valid_call, function="private detail")],
              [dict(valid_call, function={"name": "git_diff", "arguments": {}})]):
    result = {"choices": [{"message": {"content": "partial", "tool_calls": calls}}]}
    with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(json.dumps(result).encode())) as send:
        try:
            mod.api_call(root, "fixture", "model", {}, [])
        except RuntimeError as error:
            assert "invalid tool calls" in str(error) and "private detail" not in str(error)
        else:
            raise AssertionError(f"accepted malformed tool calls: {calls!r}")
        send.assert_called_once()
PYTEST
    then
        test_pass
    else
        test_fail "chat endpoint or completion validation failed"
    fi

    test_case "a malformed later argument prevents dispatch of the entire tool batch"
    if python3 -I -B - "$HELPER" <<'PYTEST'
import importlib.util, io, json, os, sys, tempfile
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("compat_agent", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

def completion(message):
    return io.BytesIO(json.dumps({"choices": [{"message": message}]}).encode())

def call(number, arguments, name="git_diff"):
    return {"id": str(number), "type": "function",
            "function": {"name": name, "arguments": arguments}}

with tempfile.TemporaryDirectory() as cwd, patch.dict(os.environ, TEST_PROVIDER_KEY="fixture"):
    sys.argv = ["agent", "--base-url", "https://example.invalid/v1", "--model", "vendor/model",
                "--api-key-env", "TEST_PROVIDER_KEY", "--cwd", cwd, "--prompt", "verify"]
    malformed = [call(2, raw) for raw in ('{"private detail":', '[]', '"private detail"', ' ')]
    malformed += [call(2, raw, "write_file") for raw in ('null', None)]
    for bad_call in malformed:
        batch = [call(1, "{}"), bad_call]
        replies = [completion({"content": None, "tool_calls": batch}), completion({"content": "ok"})]
        with patch.object(mod, "open_credentialed_request", side_effect=replies) as send, \
                patch.object(mod, "tool_exec", return_value="ok") as run, \
                patch.object(sys, "stderr", io.StringIO()) as errors:
            result = mod.main()
            run.assert_not_called()
            assert result == 2 and "private detail" not in errors.getvalue()
            send.assert_called_once()

    omitted = {"id": "4", "type": "function", "function": {"name": "git_diff"}}
    batch = [call(1, "{}"), call(2, '{"path":"example"}'), call(3, ""), omitted,
             call(5, "null"), call(6, None)]
    replies = [completion({"content": None, "tool_calls": batch}), completion({"content": "ok"})]
    with patch.object(mod, "open_credentialed_request", side_effect=replies) as send, \
            patch.object(mod, "tool_exec", return_value="ok") as run:
        assert mod.main() == 0
        assert [c.args[2] for c in run.call_args_list] == [{}, {"path": "example"}, {}, {}, {}, {}]
        history = json.loads(send.call_args.args[0].data)["messages"]
        assert history[-len(batch) - 1]["tool_calls"] == batch
PYTEST
    then test_pass; else test_fail "tool argument validation must finish before dispatch"; fi

    test_case "openai-compatible-agent rejects unsafe non-loopback URLs before transport"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util, os
helper_path = os.environ["HELPER"]
spec = importlib.util.spec_from_file_location("openai_compatible_agent", helper_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
for base_url, expected in (
    ("http://example.invalid/v1", "must use HTTPS"),
    ("file:///tmp/octopus", "unsupported OPENAI-compatible base URL scheme"),
):
    try:
        mod.api_call(base_url, "key", "model", {}, [{"role":"user","content":"hi"}], max_tokens=0, request_timeout=1, max_retries=1)
    except ValueError as exc:
        assert expected in str(exc), exc
    else:
        raise AssertionError(f"expected ValueError for {base_url}")
PYTEST
    then
        test_pass
    else
        test_fail "expected remote HTTP and non-HTTP base URLs to be rejected"
    fi

    test_case "OpenAI-compatible aliases are in AVAILABLE_AGENTS"
    if grep "AVAILABLE_AGENTS=" "$PROJECT_ROOT/scripts/orchestrate.sh" | grep -q " openai-compatible " &&
        grep "AVAILABLE_AGENTS=" "$PROJECT_ROOT/scripts/orchestrate.sh" | grep -q " openai-tools "; then
        test_pass
    else
        test_fail "expected openai-compatible and openai-tools aliases in AVAILABLE_AGENTS"
    fi

    test_case "openai-tools alias dispatches through generic helper"
    cmd=$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="compat-tools-alias" PWD="/tmp/octo-cwd" OPENAI_COMPAT_MODEL="vendor/model-fast" get_agent_command openai-tools 2>/dev/null)
    if assert_contains "$cmd" "scripts/helpers/openai-compatible-agent.py" "helper path" &&
        assert_contains "$cmd" "--provider generic" "generic provider" &&
        assert_contains "$cmd" "--model vendor/model-fast" "configured model"; then
        test_pass
    fi

    test_case "openai-compatible-agent forwards CLI reasoning policy"
    if grep -q 'reasoning_policy=args.reasoning_policy' "$HELPER"; then
        test_pass
    else
        test_fail "expected CLI reasoning policy to be forwarded to api_call"
    fi

    test_case "openai-compatible-agent logs requested reasoning safely"
    if grep -q 'chat_reasoning requested=' "$HELPER"; then
        test_pass
    else
        test_fail "expected reasoning request marker in stderr"
    fi

    test_case "run_command completes normally under process supervision"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_ok", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
with tempfile.TemporaryDirectory() as cwd:
    result = mod.tool_exec(Path(cwd), "run_command", {"command": "printf supervised"})
assert result == "exit=0\nsupervised", result
PYTEST
    then
        test_pass
    else
        test_fail "normal command did not complete through the supervisor"
    fi

    test_case "shared non-POSIX process supervision has no unreachable POSIX assignment"
    if SUPERVISOR="$PROJECT_ROOT/shared/process_supervisor.py" python3 -I -B - <<'PYTEST'
import ast
import importlib.util
import inspect
import os
import textwrap

spec = importlib.util.spec_from_file_location("octopus_shared_process_source", os.environ["SUPERVISOR"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
tree = ast.parse(textwrap.dedent(inspect.getsource(mod.run_bounded_process)))
assignments = [
    node.value
    for node in ast.walk(tree)
    if isinstance(node, ast.Assign)
    and any(isinstance(target, ast.Name) and target.id == "process_group" for target in node.targets)
]
assert len(assignments) == 1, assignments
assert isinstance(assignments[0], ast.Constant) and assignments[0].value is None, ast.dump(assignments[0])
PYTEST
    then
        test_pass
    else
        test_fail "shared non-POSIX path retained an unreachable POSIX process-group condition"
    fi

    test_case "tool timeouts retain bounded captured output tails"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import subprocess
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("openai_compatible_agent_timeout_output", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

def timeout(command, cwd, timeout, *, shell, output_limit):
    del cwd, shell
    output = "x" * output_limit + "TAIL"
    raise subprocess.TimeoutExpired(command, timeout, output=output)

mod.run_bounded_process = timeout
with tempfile.TemporaryDirectory() as cwd:
    run_result = mod.tool_exec(Path(cwd), "run_command", {"command": "sleep 60"})
    diff_result = mod.tool_exec(Path(cwd), "git_diff", {})

for result, limit in ((run_result, 20000), (diff_result, 30000)):
    assert result.startswith("exit=timeout after 20.0s\n"), result[:80]
    assert result.endswith("TAIL"), result[-80:]
    assert len(result) <= limit, len(result)
PYTEST
    then
        test_pass
    else
        test_fail "tool timeout discarded its captured output or marker"
    fi

    test_case "run_command timeout prevents descendant late writes"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import shlex
import sys
import tempfile
import time
from pathlib import Path

spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_late", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
old_timeout = os.environ.get("OPENAI_COMPAT_COMMAND_TIMEOUT")
try:
    os.environ["OPENAI_COMPAT_COMMAND_TIMEOUT"] = "0.1"
    with tempfile.TemporaryDirectory() as cwd:
        marker = Path(cwd, "late-write")
        child = "import time; from pathlib import Path; time.sleep(0.6); Path('late-write').write_text('late')"
        Path(cwd, "child.py").write_text(child)
        command = f"{shlex.quote(sys.executable)} -I -B child.py & sleep 5"
        result = mod.tool_exec(Path(cwd), "run_command", {"command": command})
        assert result.startswith("exit=timeout after 0.1s\n"), result
        time.sleep(0.8)
        assert not marker.exists(), marker
finally:
    if old_timeout is None:
        os.environ.pop("OPENAI_COMPAT_COMMAND_TIMEOUT", None)
    else:
        os.environ["OPENAI_COMPAT_COMMAND_TIMEOUT"] = old_timeout
PYTEST
    then
        test_pass
    else
        test_fail "timed-out descendant wrote after the tool returned"
    fi

    test_case "run_command escalates and reaps a TERM-resistant descendant"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import shlex
import sys
import tempfile
import time
from pathlib import Path

spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_resistant", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
old_timeout = os.environ.get("OPENAI_COMPAT_COMMAND_TIMEOUT")
old_grace = os.environ.get("OPENAI_COMPAT_COMMAND_KILL_GRACE")
try:
    os.environ["OPENAI_COMPAT_COMMAND_TIMEOUT"] = "0.1"
    os.environ["OPENAI_COMPAT_COMMAND_KILL_GRACE"] = "0.1"
    with tempfile.TemporaryDirectory() as cwd:
        marker = Path(cwd, "resistant-write")
        child = (
            "import signal,time; from pathlib import Path; "
            "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
            "time.sleep(0.6); Path('resistant-write').write_text('late')"
        )
        Path(cwd, "child.py").write_text(child)
        command = f"{shlex.quote(sys.executable)} -I -B child.py & sleep 5"
        started = time.monotonic()
        result = mod.tool_exec(Path(cwd), "run_command", {"command": command})
        elapsed = time.monotonic() - started
        assert result.startswith("exit=timeout after 0.1s\n"), result
        assert elapsed < 1.5, elapsed
        time.sleep(0.8)
        assert not marker.exists(), marker
finally:
    if old_timeout is None:
        os.environ.pop("OPENAI_COMPAT_COMMAND_TIMEOUT", None)
    else:
        os.environ["OPENAI_COMPAT_COMMAND_TIMEOUT"] = old_timeout
    if old_grace is None:
        os.environ.pop("OPENAI_COMPAT_COMMAND_KILL_GRACE", None)
    else:
        os.environ["OPENAI_COMPAT_COMMAND_KILL_GRACE"] = old_grace
PYTEST
    then
        test_pass
    else
        test_fail "TERM-resistant descendant survived timeout escalation"
    fi

    test_case "process supervisor bounds output while preserving the tail"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import shlex
import sys
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_output", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
with tempfile.TemporaryDirectory() as cwd:
    script = "import sys; sys.stdout.write('x' * 100000 + 'TAIL'); sys.stdout.flush()"
    Path(cwd, "output.py").write_text(script)
    command = f"{shlex.quote(sys.executable)} -I -B output.py"
    returncode, output = mod.run_bounded_process(command, Path(cwd), 2, shell=True, output_limit=1024)
assert returncode == 0, returncode
assert len(output.encode("utf-8")) <= 1024, len(output)
assert output.endswith("TAIL"), output[-20:]
PYTEST
    then
        test_pass
    else
        test_fail "process output was not bounded during execution"
    fi

    test_case "normal shell exit does not orphan a detached-output descendant"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import shlex
import sys
import tempfile
import time
from pathlib import Path

if os.name != "posix":
    raise SystemExit(0)
spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_orphan", os.environ["HELPER"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
with tempfile.TemporaryDirectory() as cwd:
    child = "import time; from pathlib import Path; time.sleep(0.5); Path('orphan-write').write_text('late')"
    Path(cwd, "child.py").write_text(child)
    Path(cwd, "launcher.py").write_text(
        "import subprocess,sys; "
        "subprocess.Popen([sys.executable, '-I', '-B', 'child.py'], "
        "stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)"
    )
    command = f"{shlex.quote(sys.executable)} -I -B launcher.py"
    returncode, _ = mod.run_bounded_process(command, Path(cwd), 2, shell=True, output_limit=1024)
    assert returncode == 0, returncode
    time.sleep(0.7)
    assert not Path(cwd, "orphan-write").exists()
PYTEST
    then
        test_pass
    else
        test_fail "successful shell exit left a descendant running"
    fi

    test_case "escaped pipe holder cannot own the supervisor drain deadline"
    if SUPERVISOR="$PROJECT_ROOT/shared/process_supervisor.py" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import sys
import tempfile
import time
from pathlib import Path

if os.name != "posix":
    raise SystemExit(0)
spec = importlib.util.spec_from_file_location("octopus_escaped_pipe_holder", os.environ["SUPERVISOR"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
with tempfile.TemporaryDirectory() as cwd:
    child = "import os,time; os.setsid(); time.sleep(1.5)"
    Path(cwd, "child.py").write_text(child)
    Path(cwd, "launcher.py").write_text(
        "import subprocess,sys; subprocess.Popen([sys.executable, '-I', '-B', 'child.py']); "
        "print('root-done')"
    )
    started = time.monotonic()
    rc, output = mod.run_bounded_process(
        [sys.executable, "-I", "-B", "launcher.py"], Path(cwd), 3,
        shell=False, output_limit=1024, kill_grace=0.1,
    )
    elapsed = time.monotonic() - started
    assert rc == 0 and "root-done" in output, (rc, output)
    assert elapsed < 0.8, elapsed
PYTEST
    then
        test_pass
    else
        test_fail "escaped descendant kept the output pipe past the bounded drain window"
    fi

    test_case "caller interruption cancels an output-producing descendant"
    if HELPER="$HELPER" python3 -I -B - <<'PYTEST'
import importlib.util
import os
import shlex
import signal
import sys
import tempfile
import time
from pathlib import Path

if os.name != "posix":
    raise SystemExit(0)
helper = os.environ["HELPER"]

with tempfile.TemporaryDirectory() as cwd:
    # Background shells can pass SIG_IGN to Python. Exercise that inheritance,
    # then make this worker receive KeyboardInterrupt before its child starts.
    inherited_handler = signal.signal(signal.SIGINT, signal.SIG_IGN)
    worker = os.fork()
    if worker == 0:
        signal.signal(signal.SIGINT, signal.default_int_handler)
        spec = importlib.util.spec_from_file_location("openai_compatible_agent_process_interrupt", helper)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        child = """
import sys
import time
from pathlib import Path

Path("ready").write_text("1")
deadline = time.monotonic() + 2
while not Path("release").exists() and time.monotonic() < deadline:
    try:
        sys.stdout.write("chunk\\n")
        sys.stdout.flush()
    except BrokenPipeError:
        pass
    time.sleep(0.01)
Path("late-interrupt").write_text("late")
"""
        Path(cwd, "child.py").write_text(child)
        command = f"{shlex.quote(sys.executable)} -I -B child.py"
        try:
            mod.run_bounded_process(command, Path(cwd), 10, shell=True, output_limit=1024)
        except KeyboardInterrupt:
            os._exit(42)
        os._exit(0)
    signal.signal(signal.SIGINT, inherited_handler)
    ready = Path(cwd, "ready")
    deadline = time.monotonic() + 2
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert ready.exists(), "supervised child did not start"
    os.kill(worker, signal.SIGINT)
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        waited, status = os.waitpid(worker, os.WNOHANG)
        if waited:
            break
        time.sleep(0.01)
    else:
        os.kill(worker, signal.SIGKILL)
        os.waitpid(worker, 0)
        raise AssertionError("supervisor did not exit after interruption")
    assert os.waitstatus_to_exitcode(status) == 42, status
    # A surviving child can now write, even if pipe closure stopped its output.
    Path(cwd, "release").write_text("1")
    time.sleep(0.5)
    assert not Path(cwd, "late-interrupt").exists()
PYTEST
    then
        test_pass
    else
        test_fail "caller interruption left a descendant running"
    fi

    test_summary
}

group_xindu_agent() {
    set -euo pipefail
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Explicit Xindu Chat Completions seat"
    PLUGIN_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
    export PLUGIN_DIR
    source "$PLUGIN_DIR/scripts/lib/model-resolver.sh"
    source "$PLUGIN_DIR/scripts/lib/dispatch.sh"
    source "$PLUGIN_DIR/scripts/lib/preflight.sh"
    source "$PLUGIN_DIR/scripts/lib/utils.sh"
    log() { :; }
    resolve_provider_env() { return 1; }
    migrate_provider_config() { :; }
    export PROVIDER_CODEX_INSTALLED=false PROVIDER_CLAUDE_INSTALLED=false
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json" OCTO_ALLOWED_PROVIDERS=xindu
    export "OPENAI_API_KEY=generic-fixture" OPENAI_COMPAT_MODEL=generic
    export OPENAI_COMPAT_BASE_URL=https://example.invalid/v1 OPENAI_COMPAT_API_KEY_ENV=OPENAI_API_KEY

    test_case "generic credentials and a key without a model cannot admit Xindu"
    if ! is_agent_available_v2 xindu-agent:gpt-6.3-astra &&
        ! XINDU_API_KEY=' ' check_provider_health xindu gpt-6.3-astra 2>/dev/null &&
        ! XINDU_API_KEY=fixture is_agent_available_v2 xindu-agent &&
        ! get_agent_command xindu-agent review code-reviewer >/dev/null 2>&1; then
        test_pass
    else
        test_fail "Xindu inherited generic configuration"
    fi

    test_case "keyless preflight stays local even with a model and a generic key"
    if [[ "$(XINDU_MODEL=gemini-4-argon _octo_provider_static_readiness xindu)" == missing\|* ]] &&
        [[ "$(XINDU_MODEL=gemini-4-argon detect_providers)" != *xindu:api-key* ]]; then
        test_pass
    else
        test_fail "a generic key admitted Xindu"
    fi

    export "XINDU_API_KEY=xindu-fixture"
    test_case "dispatch preflight admits an exact Xindu seat without saving a default"
    if (
        export WORKSPACE_DIR="$TEST_TMP_DIR" XINDU_ALLOWED_MODELS=vendor/model
        local CYAN="" GREEN="" RED="" YELLOW="" DIM="" NC=""
        unset XINDU_MODEL OCTOPUS_XINDU_MODEL OCTOPUS_COUNCIL_DEFAULT_PROVIDERS OCTOPUS_PREFLIGHT_PROVIDERS
        printf '%s\n' '{}' > "$OCTOPUS_PROVIDERS_CONFIG"
        provider_smoke_test() { return 0; }
        detect_enterprise_backend() { return 0; }
        preflight_cache_valid() { return 1; }
        preflight_cache_write() { [[ "$2" == false ]]; }
        preflight_check false xindu-agent:vendor/model dispatch >/dev/null || exit 1
        preflight_check false xindu:vendor/model dispatch >/dev/null || exit 1
        OCTOPUS_PREFLIGHT_PROVIDERS=xindu preflight_check false xindu-agent:vendor/model dispatch >/dev/null || exit 1
        [[ -z "${XINDU_MODEL+x}" && "$(_octo_provider_static_readiness xindu)" == degraded\|model-missing\|* ]]
    ); then
        test_pass
    else
        test_fail "an explicit Xindu seat needed a default or changed broad readiness"
    fi

    test_case "exact Xindu preflight refuses disabled, disallowed and keyless seats despite a warm cache"
    if (
        export WORKSPACE_DIR="$TEST_TMP_DIR" XINDU_MODEL=vendor/default
        preflight_cache_valid() { return 0; }
        preflight_cache_read() { printf '0\n'; }
        if XINDU_ALLOWED_MODELS=vendor/default preflight_check false xindu-agent:vendor/model dispatch >/dev/null ||
            XINDU_API_KEY='' preflight_check false xindu-agent:vendor/default dispatch >/dev/null ||
            OCTO_ALLOWED_PROVIDERS=codex preflight_check false xindu-agent:vendor/default dispatch >/dev/null ||
            preflight_check false xindu-agent: dispatch >/dev/null; then
            exit 1
        fi
        [[ "$XINDU_MODEL" == vendor/default ]]
    ); then
        test_pass
    else
        test_fail "a broad preflight cache overrode the explicit Xindu seat"
    fi

    test_case "bare Xindu probes require admission even when discovery is cached"
    if (
        source "$PLUGIN_DIR/scripts/lib/workflows.sh"
        export WORKSPACE_DIR="$TEST_TMP_DIR" XINDU_MODEL=vendor/default OCTO_ALLOWED_PROVIDERS=codex
        export RESULTS_DIR="$TEST_TMP_DIR/results" LOGS_DIR="$TEST_TMP_DIR/logs"
        preflight_cache_valid() { return 0; }
        preflight_cache_read() { printf '0\n'; }
        classify_task() { printf 'research'; }
        match_routing_rule() { return 1; }
        research_probe_single_begin() { touch "$TEST_TMP_DIR/admitted"; return 1; }
        rm -f "$TEST_TMP_DIR/admitted"
        for seat in xindu xindu-agent; do
            ! probe_single_agent "$seat" 'Read the draft.' probe-fixture >/dev/null || exit 1
            [[ ! -e "$TEST_TMP_DIR/admitted" ]] || exit 1
        done
    ); then
        test_pass
    else
        test_fail "a bare Xindu probe bypassed the provider allowlist"
    fi

    test_case "bare Xindu probe admission uses the effective phase and role model"
    if (
        source "$PLUGIN_DIR/scripts/lib/workflows.sh"
        export WORKSPACE_DIR="$TEST_TMP_DIR" XINDU_ALLOWED_MODELS=vendor/researcher,vendor/probe
        export RESULTS_DIR="$TEST_TMP_DIR/results" LOGS_DIR="$TEST_TMP_DIR/logs"
        local CYAN="" GREEN="" RED="" YELLOW="" DIM="" NC=""
        unset XINDU_MODEL OCTOPUS_XINDU_MODEL OCTOPUS_COUNCIL_DEFAULT_PROVIDERS OCTOPUS_PREFLIGHT_PROVIDERS
        preflight_cache_valid() { return 1; }
        preflight_cache_write() { [[ "$2" == false ]]; }
        provider_smoke_test() { return 0; }
        detect_enterprise_backend() { return 0; }
        classify_task() { printf 'research'; }
        match_routing_rule() { printf 'fixture-researcher'; }
        research_probe_single_begin() { touch "$TEST_TMP_DIR/admitted"; return 1; }
        for config in \
            '{"providers":{"xindu":{"roles":{"fixture-researcher":"vendor/researcher"}}}}' \
            '{"routing":{"phases":{"probe":"xindu:vendor/probe"}}}'; do
            printf '%s\n' "$config" > "$OCTOPUS_PROVIDERS_CONFIG" || exit 1
            rm -f "$TEST_TMP_DIR/admitted"
            ! probe_single_agent xindu-agent 'Read the draft.' probe-fixture >/dev/null || exit 1
            [[ -f "$TEST_TMP_DIR/admitted" && -z "${XINDU_MODEL+x}" ]] || exit 1
        done
    ); then
        test_pass
    else
        test_fail "bare Xindu preflight ignored its routing context or exported a default"
    fi

    test_case "model-config saves allowed defaults and refuses invalid or explicit-only defaults"
    local config_helper="$PLUGIN_DIR/scripts/helpers/octo-model-config.sh"
    if bash "$config_helper" set xindu gemini-4-argon >/dev/null &&
        ! bash "$config_helper" set xindu one,two >/dev/null 2>&1 &&
        ! bash "$config_helper" set xindu gpt-6.3-astra >/dev/null 2>&1 &&
        [[ "$(OCTOPUS_PROVIDERS_CONFIG= octo_xindu_model)" == gemini-4-argon ]]; then
        test_pass
    else
        test_fail "model-config and dispatch disagreed on a Xindu default"
    fi

    test_case "saved defaults respect explicit-only policy and environment pins take precedence"
    printf '%s\n' '{"providers":{"xindu":{"default":"gpt-6.3-astra"}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    if ! octo_xindu_model >/dev/null &&
        [[ "$(OCTOPUS_XINDU_MODEL=gpt-6.3-astra octo_xindu_model)" == gpt-6.3-astra ]] &&
        [[ "$(XINDU_MODEL=gemini-4-argon OCTOPUS_XINDU_MODEL=gpt-6.3-astra octo_xindu_model)" == gemini-4-argon ]]; then
        test_pass
    else
        test_fail "explicit-only model or pin precedence changed"
    fi
    printf '%s\n' '{"providers":{"xindu":{"default":"gemini-4-argon"}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    test_case "dispatch, health, detection and readiness agree on the selected model"
    if [[ "$(get_agent_model xindu-agent)" == gemini-4-argon ]] &&
        check_provider_health xindu && [[ "$(detect_providers)" == *xindu:api-key* ]] &&
        [[ "$(_octo_provider_static_readiness xindu)" == available\|ready\|* ]] &&
        ! XINDU_MODEL='two words' check_provider_health xindu 2>/dev/null &&
        ! XINDU_MODEL='one,two' is_agent_available_v2 xindu-agent &&
        ! XINDU_ALLOWED_MODELS=blocked get_agent_command xindu-agent review code-reviewer >/dev/null 2>&1; then
        test_pass
    else
        test_fail "inconsistent Xindu model admission"
    fi
    test_case "qualified Xindu routes use the literal or configured model"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
        export XINDU_ALLOWED_MODELS=gemini-4-argon
        printf '%s\n' '{"providers":{"xindu":{"default":"claude-opus-5-6","fast":"gemini-4-argon"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        bash "$config_helper" route review xindu:gemini-4-argon >/dev/null &&
            bash "$config_helper" route-role general-reviewer xindu-agent:fast >/dev/null &&
            ! bash "$config_helper" route review xindu:claude-opus-5-6 >/dev/null 2>&1 &&
            ! bash "$config_helper" route review xindu:default >/dev/null 2>&1 &&
            [[ "$(get_agent_command xindu-agent review)" == *"--model gemini-4-argon "* ]] &&
            [[ "$(get_agent_command xindu-agent develop general-reviewer)" == *"--model gemini-4-argon "* ]]
    ); then
        test_pass
    else
        test_fail "qualified route fell back to a different Xindu model or bypassed its allowlist"
    fi

    test_case "Xindu route and tier capabilities accept the _model alias after an exact key"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
        export XINDU_ALLOWED_MODELS=vendor/alias
        printf '%s\n' '{"providers":{"xindu":{"fast_model":"vendor/alias"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        bash "$config_helper" route review xindu:fast >/dev/null &&
            bash "$config_helper" tier budget xindu fast >/dev/null &&
            [[ "$(get_agent_command xindu-agent review)" == *"--model vendor/alias "* ]] &&
            [[ "$(OCTOPUS_COST_MODE=budget get_agent_command xindu-agent develop)" == *"--model vendor/alias "* ]] &&
            printf '%s\n' '{"providers":{"xindu":{"fast":"vendor/exact","fast_model":"vendor/alias"}},"routing":{"phases":{"review":"xindu:fast"}}}' > "$OCTOPUS_PROVIDERS_CONFIG" &&
            ! get_agent_command xindu-agent review >/dev/null 2>&1 &&
            [[ "$(XINDU_ALLOWED_MODELS=vendor/exact get_agent_command xindu-agent review)" == *"--model vendor/exact "* ]]
    ); then
        test_pass
    else
        test_fail "Xindu capability aliases did not respect exact-key precedence and the allowlist"
    fi

    test_case "tier-only Xindu configuration admits unqualified seats and preserves exact selection"
    printf '%s\n' '{"tiers":{"standard":{"xindu":"vendor/tier"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if (
        export OCTOPUS_COST_MODE=standard XINDU_ALLOWED_MODELS=vendor/tier
        [[ "$(get_agent_model xindu-agent)" == vendor/tier ]] &&
            is_agent_available_v2 xindu-agent && check_provider_health xindu &&
            [[ "$(detect_providers)" == *xindu:api-key* ]] &&
            [[ "$(_octo_provider_static_readiness xindu)" == available\|ready\|* ]] &&
            ! is_agent_available_v2 xindu-agent:vendor/other &&
            ! XINDU_ALLOWED_MODELS=vendor/other is_agent_available_v2 xindu-agent
    ); then
        test_pass
    else
        test_fail "Xindu availability disagreed with tier dispatch or replaced a blocked model"
    fi

    test_case "Xindu tiers resolve qualified and bare capabilities before enforcing allowlists"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
        export XINDU_ALLOWED_MODELS=vendor/fast-1
        printf '%s\n' '{"providers":{"xindu":{"fast":"vendor/fast-1"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        for tier_target in fast xindu:fast; do
            bash "$config_helper" tier budget xindu "$tier_target" >/dev/null || exit 1
            [[ "$(OCTOPUS_COST_MODE=budget get_agent_command xindu-agent review)" == *"--model vendor/fast-1 "* ]] || exit 1
        done
        ! bash "$config_helper" set xindu fast >/dev/null 2>&1 &&
            ! XINDU_ALLOWED_MODELS=vendor/other OCTOPUS_COST_MODE=budget get_agent_command xindu-agent review >/dev/null 2>&1
    ); then
        test_pass
    else
        test_fail "Xindu tier capability resolution or allowlist enforcement failed"
    fi

    test_case "Xindu tier configuration rejects known foreign providers and accepts native tags"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
        printf '%s\n' '{"providers":{"xindu":{"default":"vendor/default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        ! bash "$config_helper" tier standard xindu codex:default >/dev/null 2>&1 &&
            ! bash "$config_helper" tier standard xindu antigravity:default >/dev/null 2>&1 &&
            ! bash "$config_helper" tier standard xindu xindu:codex:default >/dev/null 2>&1 &&
            [[ "$(jq -r '.tiers.standard.xindu // empty' "$OCTOPUS_PROVIDERS_CONFIG")" == '' ]] &&
            bash "$config_helper" tier standard xindu vendor:tag >/dev/null &&
            [[ "$(OCTOPUS_COST_MODE=standard get_agent_model xindu-agent)" == vendor:tag ]]
    ); then
        test_pass
    else
        test_fail "Xindu tier configuration mixed provider qualifiers with native tags"
    fi

    test_case "a saved foreign-provider tier cannot replace the Xindu default"
    printf '%s\n' '{"providers":{"xindu":{"default":"vendor/default"}},"tiers":{"standard":{"xindu":"codex:default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if [[ "$(OCTOPUS_COST_MODE=standard get_agent_model xindu-agent)" == vendor/default ]]; then
        test_pass
    else
        test_fail "Xindu dispatch treated a foreign tier as a native model"
    fi

    test_case "a resolved Xindu tier model is never reinterpreted as another capability"
    if (
        export OCTOPUS_PROVIDERS_CONFIG="$HOME/.claude-octopus/config/providers.json"
        printf '%s\n' '{"providers":{"xindu":{"fast":"alpha","alpha":"vendor/other"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        bash "$config_helper" tier budget xindu fast >/dev/null &&
            [[ "$(OCTOPUS_COST_MODE=budget get_agent_command xindu-agent review)" == *"--model alpha "* ]] &&
            [[ "$(XINDU_ALLOWED_MODELS=alpha OCTOPUS_COST_MODE=budget get_agent_command xindu-agent review)" == *"--model alpha "* ]] &&
            ! XINDU_ALLOWED_MODELS=vendor/other OCTOPUS_COST_MODE=budget get_agent_command xindu-agent review >/dev/null 2>&1
    ); then
        test_pass
    else
        test_fail "the model selected by a tier was resolved twice"
    fi

    test_case "a saved Xindu string route resolves without a default"
    printf '%s\n' '{"routing":{"phases":{"review":"xindu:gemini-4-argon"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if [[ "$(get_agent_command xindu-agent review)" == *"--model gemini-4-argon "* ]]; then
        test_pass
    else
        test_fail "a literal Xindu route was treated as an unset capability"
    fi

    test_case "a role fallback resolves the same saved Xindu model as direct dispatch"
    if (
        printf '%s\n' '{"routing":{"roles":{"code-reviewer":"xindu:gemini-4-argon"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        [[ "$(octo_fallback_role_agent_spec code-reviewer review)" == xindu-agent:gemini-4-argon ]] &&
            [[ "$(get_agent_command xindu-agent review code-reviewer)" == *"--model gemini-4-argon "* ]] &&
            ! XINDU_ALLOWED_MODELS=vendor/other octo_fallback_role_agent_spec code-reviewer review
    ); then
        test_pass
    else
        test_fail "fallback lost the saved reviewer model or ignored the Xindu allowlist"
    fi

    test_case "a provider-only fallback uses the same role model as Xindu dispatch"
    if (
        local route seat
        for route in '"xindu"' '{"provider":"xindu"}'; do
            printf '{"providers":{"xindu":{"roles":{"code-reviewer":"vendor/reviewer"}}},"routing":{"roles":{"code-reviewer":%s}}}\n' "$route" > "$OCTOPUS_PROVIDERS_CONFIG"
            seat="$(octo_fallback_role_agent_spec code-reviewer review)" || exit 1
            [[ "$seat" == xindu-agent:vendor/reviewer ]] || exit 1
            octo_fallback_agent_available "$seat" || exit 1
            [[ "$(get_agent_command "$seat" review code-reviewer)" == *"--model vendor/reviewer "* ]] || exit 1
            ! XINDU_ALLOWED_MODELS=vendor/other octo_fallback_role_agent_spec code-reviewer review || exit 1
        done
    ); then
        test_pass
    else
        test_fail "provider-only routing discarded the reviewer's role model or ignored its allowlist"
    fi

    test_case "a persona admits its configured Xindu model before trying the alternative CLI"
    if (
        source "$PLUGIN_DIR/scripts/lib/agents.sh" || exit 1
        AGENTS_CONFIG="$TEST_TMP_DIR/personas.yaml"
        printf '%s\n' 'agents:' '  backend-architect:' '    cli: xindu-agent' '    fallback_cli: xindu-agent:vendor/alternate' > "$AGENTS_CONFIG"
        printf '%s\n' '{"routing":{"roles":{"backend-architect":"xindu:vendor/routed","advisor":"xindu:vendor/consult"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
        [[ "$(resolve_persona_spawn_target backend-architect)" == xindu-agent ]] &&
            [[ "$(get_agent_command xindu-agent spawn backend-architect)" == *"--model vendor/routed "* ]] &&
            [[ "$(XINDU_ALLOWED_MODELS=vendor/alternate resolve_persona_spawn_target backend-architect)" == xindu-agent:vendor/alternate ]] &&
            [[ "$(XINDU_ALLOWED_MODELS=vendor/consult,vendor/alternate resolve_persona_spawn_target backend-architect advisor)" == xindu-agent ]] &&
            ! XINDU_API_KEY= is_agent_available_v2 xindu-agent spawn backend-architect &&
            ! is_agent_available_v2 xindu-agent
    ); then
        test_pass
    else
        test_fail "persona availability and dispatch disagreed about the requested role"
    fi

    test_case "both Xindu executor names admit and dispatch the configured agent model"
    printf '%s\n' '{"providers":{"xindu":{"agent":"vendor/agent"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if is_agent_available_v2 xindu && is_agent_available_v2 xindu-agent &&
        [[ "$(get_agent_command xindu review)" == *"--model vendor/agent "* ]] &&
        [[ "$(get_agent_command xindu-agent review)" == *"--model vendor/agent "* ]]; then
        test_pass
    else
        test_fail "Xindu executor aliases disagreed on the configured agent model"
    fi

    test_case "role and phase routes precede a saved Xindu default and respect explicit pins"
    cat >"$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{"providers":{"xindu":{"default":"gemini-4-argon"}},
 "routing":{"roles":{"code-reviewer":{"provider":"xindu","model":"claude-opus-5-6"}},
            "phases":{"review":{"provider":"xindu","model":"claude-opus-5-6"}}}}
JSON
    if [[ "$(get_agent_command xindu-agent develop code-reviewer)" == *"--model claude-opus-5-6 "* ]] &&
        [[ "$(get_agent_command xindu-agent review)" == *"--model claude-opus-5-6 "* ]] &&
        [[ "$(XINDU_MODEL=gpt-6.3-astra get_agent_command xindu-agent review)" == *"--model gpt-6.3-astra "* ]] &&
        ! XINDU_ALLOWED_MODELS=gemini-4-argon get_agent_command xindu-agent review >/dev/null 2>&1; then
        test_pass
    else
        test_fail "a saved default replaced a configured route or an explicit pin"
    fi
    rm -f "$OCTOPUS_PROVIDERS_CONFIG"

    test_case "exact pins survive fallback and dispatch without an unrelated default"
    local seat command implementation
    seat="$(octo_fallback_candidate_agent_spec '{"provider":"xindu","model":"gemini-4-argon"}')"
    implementation="$(get_agent_command "$seat" implementation implementer)"
    if [[ "$seat" == xindu-agent:gemini-4-argon ]] && octo_fallback_agent_available "$seat" &&
        ! OCTO_ALLOWED_PROVIDERS=codex octo_fallback_agent_available "$seat" &&
        ! XINDU_ALLOWED_MODELS=blocked octo_fallback_agent_available "$seat" &&
        ! XINDU_ALLOWED_MODELS=blocked get_agent_command "$seat" review code-reviewer >/dev/null 2>&1 &&
        [[ "$(octo_agent_spec_model_family "$seat")" == google ]] &&
        [[ "$implementation" == *"--model gemini-4-argon "* && "$implementation" != *"--tool-policy none"* ]]; then
        test_pass
    else
        test_fail "configured fallback dropped its pin or ignored policy"
    fi

    test_case "explicit-only fallback admission uses the same environment precedence as dispatch"
    if XINDU_MODEL=gpt-6.3-astra OCTOPUS_XINDU_MODEL=gemini-4-argon octo_fallback_admit_automatic_spec xindu-agent:gpt-6.3-astra &&
        ! XINDU_MODEL=gemini-4-argon OCTOPUS_XINDU_MODEL=gpt-6.3-astra octo_fallback_admit_automatic_spec xindu-agent:gpt-6.3-astra &&
        ! octo_fallback_admit_automatic_spec xindu-agent:gpt-6.3-astra; then
        test_pass
    else
        test_fail "persisted fallback admitted an unselected explicit-only model"
    fi

    test_case "other CLI children do not inherit the Xindu credential"
    local other
    for other in claude opencode opencode:custom; do
        build_provider_env "$other"
        "${PROVIDER_ENV_ARRAY[@]}" bash -c '[[ -z "${XINDU_API_KEY+x}" ]]' || { test_fail "$other inherited the Xindu credential"; return 1; }
    done
    test_pass

    local version_bin="$TEST_TMP_DIR/version-bin"
    mkdir -p "$version_bin"
    cat > "$version_bin/codex" <<'FIXTURE'
#!/bin/sh
[ "${XINDU_PROBE_MARKER:-}" = retained ] && [ -z "${XINDU_API_KEY+x}" ] || exit 77
if [ "$1" = mcp ] && [ "$2" = list ]; then
    printf '%s\n' '[{"name":"fixture"}]'
    exit 0
fi
[ "$1" = --version ] || exit 78
case "${0##*/}" in
    codex) printf '%s\n' 'codex-cli 0.177.3' ;;
    claude) printf '%s\n' '2.1.354 (Claude Code)' ;;
esac
FIXTURE
    cp "$version_bin/codex" "$version_bin/claude"
    chmod +x "$version_bin/codex" "$version_bin/claude"

    test_case "Codex dispatch-time version probe excludes Xindu credentials"
    if [[ "$(PATH="$version_bin:$PATH" XINDU_PROBE_MARKER=retained octo_codex_installed_version)" == 0.177.3 &&
          "$XINDU_API_KEY" == xindu-fixture ]]; then
        test_pass
    else
        test_fail "Codex version probe inherited the Xindu key or lost an unrelated setting"
    fi

    test_case "Refine's Codex inventory probe excludes Xindu credentials"
    if [[ "$(PATH="$version_bin:$PATH" XINDU_PROBE_MARKER=retained \
              OCTOPUS_REFINEMENT_JUDGE=true OCTOPUS_REFINEMENT_INPUT_DIR="$TEST_TMP_DIR" \
              get_agent_command codex)" == *"mcp_servers.fixture.enabled=false"* &&
          "$XINDU_API_KEY" == xindu-fixture ]]; then
        test_pass
    else
        test_fail "Codex refinement inventory inherited the Xindu key or lost the policy"
    fi

    test_case "Claude dispatch-time version probe excludes Xindu credentials"
    if [[ "$(OCTOPUS_CLAUDE_BIN="$version_bin/claude" XINDU_PROBE_MARKER=retained octo_claude_installed_version)" == 2.1.354 &&
          "$XINDU_API_KEY" == xindu-fixture ]]; then
        test_pass
    else
        test_fail "Claude version probe inherited the Xindu key or lost an unrelated setting"
    fi

    cat > "$version_bin/agy" <<'FIXTURE'
#!/bin/sh
[ "$1" = models ] && [ "${XINDU_PROBE_MARKER:-}" = retained ] && [ -z "${XINDU_API_KEY+x}" ] || exit 77
printf '%s\n' 'fixture-model'
FIXTURE
    chmod +x "$version_bin/agy"
    test_case "AGY dispatch-time catalog probe excludes Xindu credentials"
    if [[ "$(PATH="$version_bin:$PATH" XINDU_PROBE_MARKER=retained OCTOPUS_AGY_MODEL_STRICT=1 \
              get_agent_command agy:fixture-model)" == *"OCTOPUS_AGY_MODEL=fixture-model "* &&
          "$XINDU_API_KEY" == xindu-fixture ]]; then
        test_pass
    else
        test_fail "AGY catalog probe inherited the Xindu key or lost an unrelated setting"
    fi

    test_case "full-environment CLI routes preserve unrelated settings while isolating Xindu"
    if (
        export OCTOPUS_ALLOW_FULL_AGY_ENV=true OCTOPUS_ALLOW_FULL_KIMI_ENV=true
        export OCTOPUS_ALLOW_FULL_GROK_ENV=true OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV=true
        export XINDU_TEST_UNRELATED=retained
        for other in agy kimi grok cursor-agent; do
            build_provider_env "$other" || exit 1
            "${PROVIDER_ENV_ARRAY[@]}" bash -c '
                [[ -z "${XINDU_API_KEY+x}" && "$XINDU_TEST_UNRELATED" == retained ]]
            ' || exit 1
        done
    ); then
        test_pass
    else
        test_fail "CLI inheritance kept a foreign credential or lost an unrelated setting"
    fi

    test_case "shell gateways isolate the Xindu key and preserve the parent's copy"
    gateway_fixture() { bash -c '[[ -z "${XINDU_API_KEY+x}" ]]'; }
    for other in perplexity openrouter orcarouter; do
        build_provider_env "$other"
        "${PROVIDER_ENV_ARRAY[@]}" gateway_fixture && [[ "$XINDU_API_KEY" == xindu-fixture ]] ||
            { test_fail "credential isolation failed for $other"; return 1; }
    done
    test_pass

    test_case "generic and Codex routes can still select the key explicitly"
    mkdir -p "$HOME/.codex"
    printf '%s\n' 'model_provider = "router"' '[model_providers.router]' 'env_key = "XINDU_API_KEY"' > "$HOME/.codex/config.toml"
    for other in openai-compatible-agent codex; do
        OPENAI_COMPAT_API_KEY_ENV=XINDU_API_KEY build_provider_env "$other"
        "${PROVIDER_ENV_ARRAY[@]}" bash -c '[[ "$XINDU_API_KEY" == xindu-fixture && -z "${OPENAI_API_KEY+x}" ]]' ||
            { test_fail "$other lost its explicit credential"; return 1; }
    done
    test_pass

    test_case "review dispatch keeps only the selected credential and sends one tool-free request"
    command="$(get_agent_command xindu-agent:gpt-6.3-astra review code-reviewer)"
    build_provider_env xindu-agent:gpt-6.3-astra
    if validate_agent_command "$command" && "${PROVIDER_ENV_ARRAY[@]}" python3 -I -B - "$command" <<'PY'
import importlib.util, io, json, os, shlex, sys
from unittest.mock import patch

assert "OPENAI_API_KEY" not in os.environ
sys.argv = shlex.split(sys.argv[1]) + ["--prompt", "inert fixture"]
spec = importlib.util.spec_from_file_location("compat", sys.argv[0])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
with patch.object(mod, "open_credentialed_request", return_value=io.BytesIO(b'{"choices":[{"message":{"content":"ok"}}]}')) as send:
    assert mod.main() == 0
    req = send.call_args.args[0]
    assert req.full_url == "https://xindu.xyz/v1/chat/completions"
    assert req.get_header("Authorization") == "Bearer xindu-fixture"
    data = json.loads(req.data)
    assert data["model"] == "gpt-6.3-astra" and "tools" not in data
    for blank in ("", "  "):
        with patch.dict(os.environ, XINDU_API_KEY=blank, OPENAI_API_KEY="generic"):
            assert mod.main() == 2
    send.assert_called_once()
PY
    then test_pass; else test_fail "incorrect Xindu request, credential or tool policy"; fi

    test_case "automatic fleets and Council exclude Xindu"
    local checker="$TEST_TMP_DIR/status.sh"
    printf '%s\n' 'echo codex:available' 'echo xindu:available' >"$checker"
    local fleet
    fleet="$(OCTOPUS_PROVIDER_CHECKER="$checker" OCTO_ALLOWED_PROVIDERS=codex,xindu bash "$PLUGIN_DIR/scripts/helpers/build-fleet.sh" research quick fixture)"
    if ! octo_provider_has_capability xindu council &&
        [[ "$fleet" == *codex* && "$fleet" != *xindu* ]]; then
        test_pass
    else
        test_fail "Xindu must require explicit selection"
    fi

    test_case "the real checker admits a review-only route and still enforces quota and provider policy"
    export OCTOPUS_REVIEW_SINGLE_PROVIDER=xindu WORKSPACE_DIR="$TEST_TMP_DIR/review"
    local builder="$PLUGIN_DIR/scripts/helpers/build-fleet.sh"
    printf '%s\n' '{"routing":{"phases":{"review":{"provider":"xindu","model":"gemini-4-argon"}}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    if fleet="$(bash "$builder" review quick fixture)" && [[ "$fleet" == *'xindu-agent|'* ]] &&
        ! OCTO_ALLOWED_PROVIDERS=codex bash "$builder" review quick fixture >/dev/null 2>&1 &&
        octo_quota_mark_dead xindu 0 &&
        ! bash "$builder" review quick fixture >/dev/null 2>&1 &&
        octo_quota_clear_dead xindu; then
        test_pass
    else
        test_fail "review-only admission ignored routing, provider policy or quota"
    fi

    test_case "single-provider review admits the general-reviewer role without a provider default"
    printf '%s\n' '{"routing":{"roles":{"general-reviewer":"xindu:gemini-4-argon"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if fleet="$(bash "$builder" review quick fixture)" && [[ "$fleet" == *'xindu-agent|'* ]] &&
        [[ "$(get_agent_command xindu-agent review general-reviewer)" == *"--model gemini-4-argon "* ]]; then
        test_pass
    else
        test_fail "single-provider review ignored its round-one role"
    fi

    test_case "design-review seats dispatch the admitted Xindu model without a default"
    if (
        source "$PLUGIN_DIR/scripts/lib/quality.sh"
        local defaults i
        local -a roles=(design-feasibility-reviewer design-research-reviewer design-code-reviewer design-synthesizer)
        defaults="$(design_review_default_agents fixture)" || exit 1
        [[ "$defaults" == $'xindu-agent\nxindu-agent\nxindu-agent\nxindu-agent' ]] || exit 1
        i=0
        while IFS= read -r seat; do
            [[ "$(get_agent_command "$seat" ceremony "${roles[i]}")" == *"--model gemini-4-argon "* ]] || exit 1
            i=$((i + 1))
        done <<< "$defaults"
        ! OCTOPUS_REVIEW_SINGLE_PROVIDER= get_agent_command xindu-agent ceremony design-code-reviewer >/dev/null 2>&1
    ); then
        test_pass
    else
        test_fail "design review did not dispatch its admitted reviewer model"
    fi

    test_case "explicit ceremony routes take precedence over the admitted Xindu review model"
    if (
        printf '%s\n' '{"providers":{"xindu":{"default":"vendor/default"}},"routing":{"roles":{"design-code-reviewer":"xindu:vendor/design"},"phases":{"review":"xindu:vendor/review"}}}' > "$TEST_TMP_DIR/ceremony-providers.json"
        export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/ceremony-providers.json"
        [[ "$(get_agent_command xindu-agent ceremony design-code-reviewer)" == *"--model vendor/design "* ]] &&
            [[ "$(get_agent_command xindu-agent ceremony design-synthesizer)" == *"--model vendor/review "* ]] &&
            ! XINDU_ALLOWED_MODELS=vendor/default get_agent_command xindu-agent ceremony design-synthesizer >/dev/null 2>&1
    ); then
        test_pass
    else
        test_fail "design review lost an explicit route or fell through a blocked admitted model"
    fi

    test_case "single-provider verification, debate and synthesis use the admitted review route"
    if (
        local stage
        for stage in implementation-verifier implementation-debater implementation-synthesizer; do
            [[ "$(get_agent_command xindu-agent review "$stage")" == *"--model gemini-4-argon "* ]] || exit 1
            ! XINDU_ALLOWED_MODELS=claude-opus-5-6 get_agent_command xindu-agent review "$stage" >/dev/null 2>&1 || exit 1
        done
        ! OCTOPUS_REVIEW_SINGLE_PROVIDER= get_agent_command xindu-agent review implementation-verifier >/dev/null 2>&1 &&
            ! get_agent_command xindu-agent develop implementation-verifier >/dev/null 2>&1
    ); then
        test_pass
    else
        test_fail "an unconfigured stage lost its review model or exposed it outside single-provider review"
    fi

    test_case "other providers' routes do not block the admitted Xindu reviewer"
    printf '%s\n' '{"routing":{"roles":{"general-reviewer":"xindu:gemini-4-argon","implementation-verifier":{"provider":"claude","model":"sonnet"}},"phases":{"review":"codex:default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if fleet="$(bash "$builder" review quick fixture)" && [[ "$fleet" == *'xindu-agent|'* ]] && (
        local stage
        for stage in implementation-verifier implementation-debater implementation-synthesizer; do
            [[ "$(get_agent_command xindu-agent review "$stage")" == *"--model gemini-4-argon "* ]] || exit 1
        done
    ); then
        test_pass
    else
        test_fail "foreign routes hid the admitted Xindu review model"
    fi

    test_case "Xindu's local reviewer models participate in single-provider review"
    printf '%s\n' '{"providers":{"xindu":{"roles":{"general-reviewer":"vendor/local","implementation-verifier":"vendor/verifier"}}},"routing":{"phases":{"review":"codex:default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if fleet="$(bash "$builder" review quick fixture)" && [[ "$fleet" == *'xindu-agent|'* ]] &&
        [[ "$(get_agent_command xindu-agent review implementation-synthesizer)" == *"--model vendor/local "* ]] &&
        [[ "$(get_agent_command xindu-agent review implementation-verifier)" == *"--model vendor/verifier "* ]] &&
        ! XINDU_ALLOWED_MODELS=vendor/verifier get_agent_command xindu-agent review implementation-synthesizer >/dev/null 2>&1; then
        test_pass
    else
        test_fail "single-provider review did not use the provider-local reviewer model"
    fi

    test_case "a stage's provider-local model takes precedence over the first-round route"
    printf '%s\n' '{"providers":{"xindu":{"roles":{"implementation-verifier":"vendor/verifier"}}},"routing":{"roles":{"general-reviewer":"xindu:gemini-4-argon"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if [[ "$(get_agent_command xindu-agent review implementation-verifier)" == *"--model vendor/verifier "* ]] &&
        ! XINDU_ALLOWED_MODELS=gemini-4-argon get_agent_command xindu-agent review implementation-verifier >/dev/null 2>&1; then
        test_pass
    else
        test_fail "single-provider review replaced the stage's provider-local model"
    fi

    test_case "single-provider review and normal review retain distinct cached selections"
    printf '%s\n' '{"providers":{"xindu":{"default":"vendor/default"}},"routing":{"roles":{"general-reviewer":"xindu:gemini-4-argon"},"phases":{"review":"codex:default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if [[ "$(OCTOPUS_REVIEW_SINGLE_PROVIDER= resolve_octopus_model xindu xindu-agent review implementation-debater)" == vendor/default ]] &&
        [[ "$(resolve_octopus_model xindu xindu-agent review implementation-debater)" == gemini-4-argon ]] &&
        [[ "$(OCTOPUS_REVIEW_SINGLE_PROVIDER= resolve_octopus_model xindu xindu-agent review implementation-debater)" == vendor/default ]]; then
        test_pass
    else
        test_fail "review mode did not select its own model"
    fi

    test_case "explicit later review roles and phases retain precedence and enforce policy"
    printf '%s\n' '{"routing":{"roles":{"general-reviewer":"xindu:gemini-4-argon","implementation-verifier":{"provider":"xindu","model":"vendor/verifier"}},"phases":{"review":"xindu:vendor/phase"}}}' > "$OCTOPUS_PROVIDERS_CONFIG"
    if [[ "$(get_agent_command xindu-agent review implementation-verifier)" == *"--model vendor/verifier "* ]] &&
        [[ "$(get_agent_command xindu-agent review implementation-synthesizer)" == *"--model vendor/phase "* ]] &&
        ! XINDU_ALLOWED_MODELS=gemini-4-argon get_agent_command xindu-agent review implementation-verifier >/dev/null 2>&1 &&
        ! XINDU_ALLOWED_MODELS=gemini-4-argon get_agent_command xindu-agent review implementation-synthesizer >/dev/null 2>&1; then
        test_pass
    else
        test_fail "single-provider review replaced a configured later-stage target"
    fi

    test_case "an allowed default cannot mask a blocked review phase"
    printf '%s\n' '{"providers":{"xindu":{"default":"claude-opus-5-6"}},"routing":{"phases":{"review":{"provider":"xindu","model":"gemini-4-argon"}}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    if ! XINDU_ALLOWED_MODELS=claude-opus-5-6 bash "$builder" review quick fixture >/dev/null 2>&1 &&
        XINDU_MODEL=claude-opus-5-6 XINDU_ALLOWED_MODELS=claude-opus-5-6 bash "$builder" review quick fixture >/dev/null; then
        test_pass
    else
        test_fail "checker and dispatch disagreed on the review model"
    fi
    test_summary
}

group_openai_reasoning_fallback() {
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Reasoning policy falls back once in best-effort mode and fails in strict mode"
    test_case "Reasoning policy falls back once in best-effort mode and fails in strict mode"
    if python3 -I -B - "$SCRIPT_DIR/../.." <<'PY_REASONING'
import importlib.util
import io
import json
import sys
import urllib.error
from pathlib import Path
from unittest.mock import patch

path = Path(sys.argv[1]) / "scripts/helpers/openai-compatible-agent.py"
spec = importlib.util.spec_from_file_location("agent", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

class Resp:
    def __enter__(self): return self
    def __exit__(self, *args): return False
    def read(self): return b'{"choices":[{"message":{"content":"ok"}}]}'

seen = []
def fallback_urlopen(req, timeout=None):
    payload = json.loads(req.data.decode())
    seen.append(payload)
    if "reasoning_effort" in payload:
        raise urllib.error.HTTPError(
            req.full_url, 400, "bad request", {},
            io.BytesIO(b'{"error":"unknown field reasoning_effort"}')
        )
    return Resp()

with patch.object(mod, "open_credentialed_request", side_effect=fallback_urlopen):
    result = mod.api_call(
        "https://example.test", "k", "m", {}, [{"role":"user","content":"x"}],
        max_retries=1, reasoning_effort="medium", reasoning_policy="best_effort"
    )
assert result["choices"][0]["message"]["content"] == "ok"
assert len(seen) == 2, seen
assert seen[0]["reasoning_effort"] == "medium"
assert "reasoning_effort" not in seen[1]

strict_seen = []
def strict_urlopen(req, timeout=None):
    strict_seen.append(json.loads(req.data.decode()))
    raise urllib.error.HTTPError(
        req.full_url, 400, "bad request", {},
        io.BytesIO(b'{"error":"unknown field reasoning_effort"}')
    )

with patch.object(mod, "open_credentialed_request", side_effect=strict_urlopen):
    try:
        mod.api_call(
            "https://example.test", "k", "m", {}, [{"role":"user","content":"x"}],
            max_retries=1, reasoning_effort="medium", reasoning_policy="strict"
        )
    except RuntimeError as exc:
        assert "HTTP 400" in str(exc)
    else:
        raise AssertionError("strict policy should not fall back")
assert len(strict_seen) == 1, strict_seen
print("PASS test-openai-reasoning-fallback")
PY_REASONING
    then
        test_pass
    else
        test_fail "Reasoning policy falls back once in best-effort mode and fails in strict mode"
    fi
    test_summary
}

group_openai_reasoning_payload() {
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Reasoning payloads and credentialed transport enforce adapter policy"
    test_case "Reasoning payloads and credentialed transport enforce adapter policy"
    if python3 -I -B - "$SCRIPT_DIR/../.." <<'PY_REASONING'
import importlib.util
import io
import json
import sys
import urllib.error
from pathlib import Path
from unittest.mock import patch

path = Path(sys.argv[1]) / "scripts/helpers/openai-compatible-agent.py"
spec = importlib.util.spec_from_file_location("agent", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


# Credentialed redirects must stay on the original origin. In particular, an
# HTTPS endpoint cannot redirect a bearer token to cleartext HTTP.
redirect_handler = mod.SameOriginRedirectHandler()
redirect_request = urllib.request.Request(
    "https://example.test/v1/chat/completions",
    data=b"{}",
    headers={"Authorization": "Bearer secret"},
    method="POST",
)
for unsafe_target in (
    "http://example.test/v1/chat/completions",
    "https://other.example/v1/chat/completions",
):
    try:
        redirect_handler.redirect_request(
            redirect_request,
            None,
            302,
            "redirect",
            {"Location": unsafe_target},
            unsafe_target,
        )
    except urllib.error.HTTPError as exc:
        assert "cross-origin" in str(exc), exc
    else:
        raise AssertionError(f"credentialed redirect escaped its origin: {unsafe_target}")

same_origin = redirect_handler.redirect_request(
    redirect_request,
    None,
    302,
    "redirect",
    {"Location": "https://example.test/v2/chat/completions"},
    "https://example.test/v2/chat/completions",
)
assert same_origin.full_url == "https://example.test/v2/chat/completions", same_origin.full_url


class Resp:
    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def read(self):
        return b'{"choices":[{"message":{"content":"ok"}}]}'


seen = []


def fake(req, timeout=None):
    del timeout
    seen.append(json.loads(req.data.decode()))
    return Resp()


with patch.object(mod, "open_credentialed_request", side_effect=fake):
    mod.api_call(
        "https://example.test",
        "k",
        "m",
        {},
        [{"role": "user", "content": "x"}],
        reasoning_effort="medium",
    )
    mod.api_call(
        "https://example.test",
        "k",
        "m",
        {},
        [{"role": "user", "content": "x"}],
    )

assert seen[0]["reasoning_effort"] == "medium", seen
assert "reasoning_effort" not in seen[1], seen
assert mod.normalize_reasoning_effort("xhigh") == "high"
assert mod.normalize_reasoning_effort("max") == "high"
assert mod.normalize_reasoning_effort("medium") == "medium"

with patch.object(mod, "open_credentialed_request") as mocked:
    try:
        mod.api_call(
            "http://example.test",
            "k",
            "m",
            {},
            [{"role": "user", "content": "x"}],
        )
    except ValueError as exc:
        assert "must use HTTPS" in str(exc), exc
    else:
        raise AssertionError("credentialed remote HTTP adapter request was accepted")
    mocked.assert_not_called()

loopback_seen = []


def fake_loopback(req, timeout=None):
    del timeout
    loopback_seen.append(req.full_url)
    return Resp()


with patch.object(mod, "open_credentialed_request", side_effect=fake_loopback):
    mod.api_call(
        "http://127.0.0.1:8000/v1",
        "k",
        "m",
        {},
        [{"role": "user", "content": "x"}],
    )

assert loopback_seen == ["http://127.0.0.1:8000/v1/chat/completions"], loopback_seen

# Astra's full tool path requires the Responses API. The generic adapter still
# uses Chat Completions, so it may run no-tool review prompts but must fail
# before transport when tools are requested.
with patch.object(mod, "open_credentialed_request") as mocked:
    try:
        mod.api_call(
            "https://example.test",
            "k",
            "gpt-6-astra",
            {},
            [{"role": "user", "content": "x"}],
            tool_policy="auto",
        )
    except ValueError as exc:
        assert "Responses API" in str(exc), exc
    else:
        raise AssertionError("Astra tools were sent through Chat Completions")
    mocked.assert_not_called()

astra_seen = []


def fake_astra(req, timeout=None):
    del timeout
    astra_seen.append(json.loads(req.data.decode()))
    return Resp()


with patch.object(mod, "open_credentialed_request", side_effect=fake_astra):
    mod.api_call(
        "https://example.test",
        "k",
        "gpt-6-astra",
        {},
        [{"role": "user", "content": "x"}],
        tool_policy="none",
        reasoning_effort="high",
    )

assert "tools" not in astra_seen[0], astra_seen
assert "temperature" not in astra_seen[0], astra_seen
assert astra_seen[0]["reasoning_effort"] == "high", astra_seen

# A field-named value error must not be mistaken for rejection of the field and
# retried without it.
for generic_body in (
    b'{"error":"invalid reasoning_effort value"}',
    b'{"error":"unsupported value for reasoning_effort"}',
    b'{"error":"unsupported field: reasoning_effort_mode"}',
):
    error = urllib.error.HTTPError(
        "https://example.test/chat/completions",
        400,
        "bad request",
        {},
        io.BytesIO(generic_body),
    )
    with patch.object(mod, "open_credentialed_request", side_effect=error) as mocked:
        try:
            mod.api_call(
                "https://example.test",
                "k",
                "m",
                {},
                [{"role": "user", "content": "x"}],
                reasoning_effort="medium",
                reasoning_policy="best_effort",
            )
        except RuntimeError:
            pass
        else:
            raise AssertionError("generic reasoning error unexpectedly triggered fallback")
    assert mocked.call_count == 1, (generic_body, mocked.call_count)

# A 400 response that explicitly rejects the reasoning_effort field retries
# once without that field when best-effort reasoning is enabled.
field_error = urllib.error.HTTPError(
    "https://example.test/chat/completions",
    400,
    "bad request",
    {},
    io.BytesIO(b'{"error":"unsupported field: reasoning_effort"}'),
)
fallback_seen = []


def fake_reasoning_fallback(req, timeout=None):
    del timeout
    fallback_seen.append(json.loads(req.data.decode()))
    if len(fallback_seen) == 1:
        raise field_error
    return Resp()


with patch.object(mod, "open_credentialed_request", side_effect=fake_reasoning_fallback) as mocked:
    result = mod.api_call(
        "https://example.test",
        "k",
        "m",
        {},
        [{"role": "user", "content": "x"}],
        reasoning_effort="medium",
        reasoning_policy="best_effort",
    )

assert result["choices"][0]["message"]["content"] == "ok", result
assert mocked.call_count == 2, mocked.call_count
assert fallback_seen[0]["reasoning_effort"] == "medium", fallback_seen
assert "reasoning_effort" not in fallback_seen[1], fallback_seen

print("PASS test-openai-reasoning-payload")
PY_REASONING
    then
        test_pass
    else
        test_fail "Reasoning payloads and credentialed transport enforce adapter policy"
    fi
    test_summary
}

run_provider_suite "$@" -- \
    group_openai_compatible_agent \
    group_xindu_agent \
    group_openai_reasoning_fallback \
    group_openai_reasoning_payload
