#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_anthropic_api_provider() {
    # Text-only API dispatch and environment contract. All transports are inert.
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Anthropic Messages text seat"
    log() { :; }
    export PLUGIN_DIR="$PROJECT_ROOT" _BARE_OPT="" TMPDIR="$TEST_TMP_DIR" CLAUDE_CODE_SESSION="api-fixture-$$"
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
    printf '%s\n' '{"version":"3.0","providers":{}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    source "$PROJECT_ROOT/scripts/lib/utils.sh"
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch-plan.sh"

    test_case "Messages payload, effort compatibility, response types and HTTP errors"
    if python3 -I -B - "$PROJECT_ROOT" <<'PY_ANTHROPIC_API'
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
import urllib.error

ROOT = Path(sys.argv.pop(1))
SPEC = importlib.util.spec_from_file_location("anthropic_api", ROOT / "scripts/helpers/anthropic-api.py")
api = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(api)

class Response(io.BytesIO):
    pass

class AnthropicAPI(unittest.TestCase):
    def invoke(self, *, effort="high", thinking="auto", model="claude-sonnet-5-5", response=None, env=None):
        received = []
        result = response or {"content": [{"type": "thinking", "thinking": "", "signature": "signed"}, {"type": "text", "text": "answer"}], "stop_reason": "end_turn"}
        def transport(request, timeout):
            received.append((request, timeout))
            return Response(json.dumps(result).encode())
        with patch.dict(os.environ, {"ANTHROPIC_API_KEY": "inert-fixture", **(env or {})}, clear=True), patch.object(api, "urlopen", side_effect=transport):
            text = api.execute("supplied evidence", model=model, effort=effort, thinking=thinking)
        return text, received

    def test_between_tools_reaches_the_messages_transport(self):
        text, requests = self.invoke()
        request, timeout = requests[0]
        payload = json.loads(request.data)
        self.assertEqual(payload["thinking"], {"type": "between_tools"})
        self.assertEqual(payload["output_config"], {"effort": "high"})
        self.assertEqual(payload["model"], "claude-sonnet-5-5")
        self.assertEqual(payload["messages"], [{"role": "user", "content": "supplied evidence"}])
        self.assertEqual(request.full_url, "https://api.anthropic.com/v1/messages")
        self.assertEqual(request.get_header("X-api-key"), "inert-fixture")
        self.assertEqual(request.get_header("Anthropic-version"), "2023-06-01")
        self.assertGreater(timeout, 0)
        self.assertEqual(text, "answer")
        for absent in ("tools", "tool_choice", "temperature", "top_p", "top_k"):
            self.assertNotIn(absent, payload)
        self.assertIsNone(request.get_header("Anthropic-beta"))

    def test_effort_modes_and_opus_preserve_adaptive_thinking(self):
        for effort in ("low", "medium", "high", "xhigh", "max"):
            text, requests = self.invoke(effort=effort)
            payload = json.loads(requests[0][0].data)
            expected = "between_tools" if effort in ("low", "medium", "high") else "adaptive"
            self.assertEqual(payload["thinking"], {"type": expected})
            self.assertEqual(payload["output_config"]["effort"], effort)
        for model in sorted(api.MODELS - {"claude-sonnet-5-5"}):
            with self.subTest(model=model):
                _, requests = self.invoke(model=model)
                self.assertEqual(json.loads(requests[0][0].data)["thinking"], {"type": "adaptive"})

    def test_automatic_effort_leaves_the_api_parameter_unset(self):
        for model in api.MODELS:
            with self.subTest(model=model):
                _, requests = self.invoke(model=model, effort="auto")
                payload = json.loads(requests[0][0].data)
                self.assertNotIn("output_config", payload)
                self.assertEqual(payload["thinking"], {"type": "adaptive"})

    def test_automatic_effort_rejects_explicit_between_tools_before_transport(self):
        with patch.dict(os.environ, {"ANTHROPIC_API_KEY": "inert-fixture"}, clear=True), patch.object(api, "urlopen") as transport:
            with self.assertRaises(ValueError):
                api.execute("prompt", effort="auto", thinking="between_tools")
            transport.assert_not_called()

    def test_invalid_configuration_never_contacts_transport(self):
        for config in ({"effort": "max", "thinking": "between_tools"}, {"effort": "xhigh", "thinking": "between_tools"}, {"model": "claude-opus-5-5", "thinking": "between_tools"}, {"model": "claude-opus-5-6", "thinking": "between_tools"}, {"model": "claude-sonnet-5-6", "thinking": "between_tools"}, {"thinking": "disabled"}, {"model": "claude-sonnet-5"}, {"effort": "bogus"}):
            with patch.dict(os.environ, {"ANTHROPIC_API_KEY": "inert-fixture"}, clear=True), patch.object(api, "urlopen") as transport:
                with self.assertRaises(ValueError):
                    api.execute("prompt", **config)
                transport.assert_not_called()

    def test_missing_key_empty_prompt_and_invalid_transport_settings_fail_before_http(self):
        for env, prompt in (({}, "p"), ({"ANTHROPIC_API_KEY": " "}, "p"), ({"ANTHROPIC_API_KEY": "k"}, " "), ({"ANTHROPIC_API_KEY": "k", "OCTOPUS_ANTHROPIC_API_TIMEOUT": "nan"}, "p"), ({"ANTHROPIC_API_KEY": "k", "OCTOPUS_ANTHROPIC_API_TIMEOUT": "0"}, "p"), ({"ANTHROPIC_API_KEY": "k", "OCTOPUS_ANTHROPIC_API_MAX_TOKENS": "0"}, "p")):
            with patch.dict(os.environ, env, clear=True), patch.object(api, "urlopen") as transport:
                with self.assertRaises(ValueError):
                    api.execute(prompt)
                transport.assert_not_called()

    def test_no_redirect_can_forward_the_api_key(self):
        handler = api.NoRedirect()
        self.assertIsNone(handler.redirect_request(None, None, 307, "redirect", {}, "https://other.example/messages"))

    def test_http_error_is_redacted(self):
        error = urllib.error.HTTPError("url", 401, "failed", {}, io.BytesIO(b"secret response"))
        with patch.dict(os.environ, {"ANTHROPIC_API_KEY": "inert-fixture"}, clear=True), patch.object(api, "urlopen", side_effect=error):
            with self.assertRaisesRegex(RuntimeError, "HTTP 401") as result:
                api.execute("p")
            self.assertNotIn("secret response", str(result.exception))
            self.assertNotIn("inert-fixture", str(result.exception))

    def test_refusal_tool_calls_truncation_empty_and_malformed_responses_fail(self):
        for response in ({"stop_reason": "refusal", "content": [{"type": "text", "text": "refused"}]}, {"stop_reason": "max_tokens", "content": [{"type": "text", "text": "cut"}]}, {"stop_reason": "tool_use", "content": [{"type": "tool_use", "id": "call"}]}, {"stop_reason": "end_turn", "content": [{"type": "thinking", "thinking": "", "signature": "s"}]}, {"stop_reason": "end_turn", "content": "wrong"}):
            with self.assertRaises(RuntimeError):
                self.invoke(response=response)

    def test_adaptive_pin_is_sent_unchanged(self):
        _, requests = self.invoke(thinking="adaptive", effort="medium")
        self.assertEqual(json.loads(requests[0][0].data)["thinking"], {"type": "adaptive"})

if __name__ == "__main__":
    unittest.main()
PY_ANTHROPIC_API
    then
        test_pass
    else
        test_fail "Messages transport contracts failed"
    fi

    test_case "provider identity, runtime and text-only restrictions agree"
    if octo_provider_validate_contracts &&
        [[ "$(octo_provider_canonical anthropic-api)" == anthropic-api ]] &&
        octo_provider_has_capability anthropic-api text-only &&
        ! octo_provider_has_capability anthropic-api council &&
        [[ "$(get_agent_model anthropic-api probe researcher)" == claude-sonnet-5-5 ]] &&
        is_api_based_provider anthropic-api; then
        test_pass
    else
        test_fail "text-only provider metadata diverged"
    fi

    test_case "tool-requiring and unspecified roles fail before dispatch"
    failed=false
    for role in implementer developer debugger verifier release unknown ''; do
        if get_agent_command anthropic-api develop "$role" >/dev/null 2>&1; then failed=true; fi
    done
    if [[ "$failed" == false ]]; then test_pass; else test_fail "a tool-requiring role received a text-only seat"; fi

    test_case "explicit incompatible thinking and effort settings fail before dispatch"
    if OCTOPUS_ANTHROPIC_API_THINKING=between_tools OCTOPUS_ANTHROPIC_API_REASONING=max get_agent_command anthropic-api probe planner >/dev/null 2>&1 ||
        OCTOPUS_ANTHROPIC_API_THINKING=disabled get_agent_command anthropic-api probe planner >/dev/null 2>&1 ||
        OCTOPUS_ANTHROPIC_API_MODEL=claude-opus-5-5 OCTOPUS_ANTHROPIC_API_THINKING=between_tools get_agent_command anthropic-api probe planner >/dev/null 2>&1 ||
        OCTOPUS_ANTHROPIC_API_MODEL='claude-sonnet-5-5 --tools' get_agent_command anthropic-api probe planner >/dev/null 2>&1; then
        test_fail "unsafe or unsupported thinking/model configuration was admitted"
    else
        test_pass
    fi

    test_case "local health requires an explicit API key and never infers CLI login"
    if (
        unset ANTHROPIC_API_KEY
        check_provider_health anthropic-api >/dev/null 2>&1
    ); then
        test_fail "CLI login was used instead of an explicit API key"
    elif ANTHROPIC_API_KEY=inert-fixture check_provider_health anthropic-api; then
        test_pass
    else
        test_fail "an explicit API key and Python did not pass local prerequisite checks"
    fi

    real_python="$(command -v python3)"
    fixture="$TEST_TMP_DIR/transport"
    mkdir -p "$fixture"
    cat >"$fixture/driver.py" <<'PYDRIVER'
import importlib.util, io, json, os, pathlib, sys
base = pathlib.Path(__file__).parent
argv = sys.argv[1:]
assert argv.pop(0) == '-I'
helper = argv.pop(0)
spec = importlib.util.spec_from_file_location('api', helper)
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
def transport(request, timeout):
    (base / 'request.json').write_bytes(request.data)
    (base / 'env.json').write_text(json.dumps(sorted(os.environ)))
    return io.BytesIO(b'{"content":[{"type":"thinking","thinking":"","signature":"s"},{"type":"text","text":"fixture answer"}],"stop_reason":"end_turn"}')
api.urlopen = transport
sys.argv = [helper] + argv
sys.exit(api.main())
PYDRIVER
    printf '#!/usr/bin/env bash\nexec %q -I -B %q "$@"\n' "$real_python" "$fixture/driver.py" >"$fixture/python3"
    chmod +x "$fixture/python3"

    export ANTHROPIC_API_KEY=inert-fixture OPENAI_API_KEY=unrelated-fixture CLAUDE_SDK_API_KEY=unrelated-sdk
    export PATH="$fixture:$PATH" OCTOPUS_ANTHROPIC_API_MAX_TOKENS=4096
    command="$(OCTOPUS_ANTHROPIC_API_REASONING=medium get_agent_command anthropic-api probe researcher)"
    test_case "emitted command validates while extra arguments and foreign helper paths fail"
    if validate_agent_command "$command" &&
        ! validate_agent_command "$command --endpoint https://other.example" &&
        ! validate_agent_command "/tmp/scripts/helpers/anthropic-api-exec.sh --model claude-sonnet-5-5 --effort medium --thinking auto"; then
        test_pass
    else
        test_fail "API command did not survive validation or admitted an untrusted helper"
    fi
    read -r -a argv <<<"$command"
    build_provider_env anthropic-api
    test_case "actual isolated adapter emits between_tools and returns text without leaking parent credentials"
    out="$(printf 'supplied evidence' | "${PROVIDER_ENV_ARRAY[@]}" "${argv[@]}")"
    if [[ "$out" == 'fixture answer' ]] && "$real_python" -I - "$fixture" <<'PYASSERT'
import json, pathlib, sys
base = pathlib.Path(sys.argv[1])
payload = json.loads((base / 'request.json').read_text())
names = json.loads((base / 'env.json').read_text())
assert payload['thinking'] == {'type': 'between_tools'}
assert payload['output_config'] == {'effort': 'medium'}
assert payload['max_tokens'] == 4096
assert payload['messages'] == [{'role':'user','content':'supplied evidence'}]
assert 'ANTHROPIC_API_KEY' in names
assert 'OPENAI_API_KEY' not in names and 'CLAUDE_SDK_API_KEY' not in names
assert 'ANTHROPIC_AUTH_TOKEN' not in names and 'ANTHROPIC_BASE_URL' not in names
PYASSERT
    then test_pass; else test_fail "isolated adapter lost request settings or credential isolation"; fi

    test_case "automatic tier effort reaches the isolated adapter without an effort parameter"
    printf '%s\n' '{"cost_mode":"budget","providers":{"anthropic-api":{"default":"claude-sonnet-5-5","reasoning_effort":"high"}},"tiers":{"budget":{"anthropic-api":{"capability":"default","reasoning":"auto"}}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    auto_command="$(get_agent_command anthropic-api probe researcher)"
    read -r -a auto_argv <<<"$auto_command"
    if validate_agent_command "$auto_command" &&
        printf 'supplied evidence' | "${PROVIDER_ENV_ARRAY[@]}" "${auto_argv[@]}" >"$TEST_TMP_DIR/auto-answer" &&
        [[ "$(cat "$TEST_TMP_DIR/auto-answer")" == 'fixture answer' ]] && "$real_python" -I - "$fixture" <<'PYASSERT'
import json, pathlib, sys
payload = json.loads((pathlib.Path(sys.argv[1]) / 'request.json').read_text())
assert 'output_config' not in payload
assert payload['thinking'] == {'type': 'adaptive'}
assert payload['messages'] == [{'role':'user','content':'supplied evidence'}]
PYASSERT
    then test_pass; else test_fail "automatic tier effort was replaced or lost at the adapter boundary"; fi

    test_case "automatic effort rejects explicit between_tools thinking before dispatch"
    if OCTOPUS_ANTHROPIC_API_THINKING=between_tools get_agent_command anthropic-api probe researcher >/dev/null 2>&1; then
        test_fail "unknown automatic effort admitted between_tools thinking"
    else test_pass; fi
    printf '%s\n' '{"version":"3.0","providers":{}}' >"$OCTOPUS_PROVIDERS_CONFIG"

    test_case "API context admission reserves output while allowing an explicit larger input budget"
    if [[ "$(get_provider_context_limit anthropic-api probe researcher)" == 7392 ]] &&
        [[ "$(OCTOPUS_ANTHROPIC_API_CONTEXT_BUDGET=50000 get_provider_context_limit anthropic-api probe researcher)" == 45392 ]]; then
        test_pass
    else
        test_fail "text-seat context allowance ignored output reserve or explicit input budget"
    fi

    test_case "dispatch plan records no tools, metered billing and the API output reserve"
    export PROJECT_ROOT WORKSPACE_DIR="$TEST_TMP_DIR"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    argv_json="$(octo_dispatch_command_argv_json "$command")"
    plan="$(octo_dispatch_plan_create anthropic-api probe researcher "$argv_json" claude-sonnet-5-5)"
    if [[ "$(jq -r '.provider' <<<"$plan")" == anthropic-api ]] &&
        [[ "$(jq -r '.tool_policy' <<<"$plan")" == none ]] &&
        [[ "$(jq -r '.budgets.output_reserve_tokens' <<<"$plan")" == 4096 ]] &&
        [[ "$(jq -r ' .billing_mode' <<<"$plan")" == api ]] &&
        ! grep -Fq inert-fixture <<<"$plan"; then
        test_pass
    else
        test_fail "API dispatch plan lost its restrictions or exposed credentials"
    fi

    test_summary
}

group_claude_sdk_provider() {
    # Tests for the claude-sdk provider shim and its dispatch wiring.
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "claude-sdk provider"

    SHIM="$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh"
    TMP_DIR="$TEST_TMP_DIR/claude-sdk"
    mkdir -p "$TMP_DIR"

    test_case "shim refuses to run without CLAUDE_SDK_API_KEY"
    set +e
    out=$(printf 'hello' | env -u CLAUDE_SDK_API_KEY bash "$SHIM" 2>&1)
    rc=$?
    set -e
    if [[ $rc -eq 78 && "$out" == *"CLAUDE_SDK_API_KEY is not set"* ]]; then
        test_pass
    else
        test_fail "expected exit 78 without key, got rc=$rc out=$out"
    fi

    test_case "shim refuses empty stdin prompt"
    set +e
    out=$(printf '   ' | CLAUDE_SDK_API_KEY=test-key bash "$SHIM" 2>&1)
    rc=$?
    set -e
    if [[ $rc -eq 64 && "$out" == *"no prompt provided on stdin"* ]]; then
        test_pass
    else
        test_fail "expected exit 64 for empty prompt, got rc=$rc out=$out"
    fi

    test_case "shim prefers claude-agent SDK CLI and passes model + key"
    cat >"$TMP_DIR/claude-agent" <<'STUB'
#!/usr/bin/env bash
echo "argv:$*"
echo "key:${ANTHROPIC_API_KEY:-unset}"
echo "nested:${CLAUDECODE:-unset}"
cat
STUB
    chmod +x "$TMP_DIR/claude-agent"
    out=$(printf 'test prompt' | PATH="$TMP_DIR:$PATH" CLAUDECODE=1 CLAUDE_SDK_API_KEY=sk-sdk-test bash "$SHIM")
    if [[ "$out" == *"--model claude-opus-5"* &&
        "$out" == *"key:sk-sdk-test"* &&
        "$out" == *"nested:unset"* &&
        "$out" == *"test prompt"* ]]; then
        test_pass
    else
        test_fail "SDK CLI invocation wrong: $out"
    fi

    test_case "OCTOPUS_CLAUDE_SDK_MODEL overrides the default model"
    out=$(printf 'p' | PATH="$TMP_DIR:$PATH" CLAUDE_SDK_API_KEY=k OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 bash "$SHIM")
    if [[ "$out" == *"--model claude-fable-5"* ]]; then
        test_pass
    else
        test_fail "model override ignored: $out"
    fi

    test_case "Fable 5.1 and 5.2 SDK pins retain refusal recovery"
    retry_dir="$TMP_DIR/fable-retry"
    retry_log="$TMP_DIR/fable-retry.log"
    mkdir -p "$retry_dir"
    cat >"$retry_dir/claude-agent" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$OCTOPUS_TEST_CAPTURE"
if [[ "$*" == *claude-fable-5-* ]]; then
    exit 0
fi
printf '%s\n' 'opus recovery'
STUB
    chmod +x "$retry_dir/claude-agent"
    retry_ok=true
    for fable_model in claude-fable-5-1 claude-fable-5-2; do
        : >"$retry_log"
        out=$(printf 'p' | PATH="$retry_dir:/usr/bin:/bin" CLAUDE_SDK_API_KEY=k \
            OCTOPUS_TEST_CAPTURE="$retry_log" OCTOPUS_CLAUDE_SDK_MODEL="$fable_model" \
            OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5-2 bash "$SHIM" 2>/dev/null)
        if [[ "$out" != "opus recovery" ]] || ! grep -Fq -- "--model $fable_model" "$retry_log" ||
            ! grep -Fq -- '--model claude-opus-5' "$retry_log" || [[ "$(wc -l <"$retry_log" | tr -d ' ')" != 2 ]]; then
            retry_ok=false
            break
        fi
    done
    if [[ "$retry_ok" == true ]]; then
        test_pass
    else
        test_fail "$fable_model did not recover once through Opus: out=$out"
    fi

    test_case "claude CLI fallback receives the configured output-token limit"
    CLI_DIR="$TMP_DIR/claude-only"
    mkdir -p "$CLI_DIR"
    cat >"$CLI_DIR/claude" <<'STUB'
#!/usr/bin/env bash
echo "argv:$*"
echo "max:${CLAUDE_CODE_MAX_OUTPUT_TOKENS:-unset}"
cat
STUB
    chmod +x "$CLI_DIR/claude"
    ln -s "$BASH" "$CLI_DIR/bash"
    ln -s "$(command -v cat)" "$CLI_DIR/cat"
    ln -s "$(command -v env)" "$CLI_DIR/env"
    out=$(printf 'fallback prompt' | env "PATH=$CLI_DIR" \
        "CLAUDE_SDK_API_KEY=k" "OCTOPUS_CLAUDE_SDK_MAX_TOKENS=777" bash "$SHIM")
    if [[ "$out" == *"--model claude-opus-5"* &&
        "$out" == *"max:777"* &&
        "$out" == *"fallback prompt"* ]]; then
        test_pass
    else
        test_fail "Claude CLI token limit missing: $out"
    fi

    test_case "dispatch resolves claude-sdk identity through the canonical registry"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
    if grep -q 'octo_provider_canonical "$agent_executor"' "$PROJECT_ROOT/scripts/lib/dispatch.sh" &&
        [[ "$(octo_provider_canonical claude-sdk-agent)" == "claude-sdk" ]] &&
        [[ "$(octo_provider_canonical claude-sonnet)" == "claude" ]]; then
        test_pass
    else
        test_fail "registry-backed dispatch did not preserve distinct claude-sdk identity"
    fi

    test_case "dispatch routes claude-sdk agent types to the shim"
    if grep -q 'claude-sdk-exec.sh' "$PROJECT_ROOT/scripts/lib/dispatch.sh"; then
        test_pass
    else
        test_fail "dispatch.sh does not reference claude-sdk-exec.sh"
    fi

    test_case "provider registry exposes claude-sdk for model configuration"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    if octo_provider_has_capability claude-sdk model-config && octo_model_config_provider_valid claude-sdk; then
        test_pass
    else
        test_fail "claude-sdk must be accepted through the provider registry"
    fi

    test_case "provider detection reports claude-sdk when key is set"
    if grep -q 'CLAUDE_SDK_API_KEY' "$PROJECT_ROOT/scripts/lib/providers.sh"; then
        test_pass
    else
        test_fail "providers.sh does not detect CLAUDE_SDK_API_KEY"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_anthropic_api_provider \
    group_claude_sdk_provider
