#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_openai_compatible_provider_config() {
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/execution-profile.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

    mkdir -p "$TEST_TMP_DIR"
    trap 'rm -rf "$TEST_TMP_DIR"' EXIT
    export HOME="$TEST_TMP_DIR/home"
    mkdir -p "$HOME/.claude-octopus/config"
    export PLUGIN_DIR="$PROJECT_ROOT"
    safe_cwd="$TEST_TMP_DIR/project"
    mkdir -p "$safe_cwd"
    if [[ "$safe_cwd" =~ ^[A-Za-z0-9._/@:+-]+$ ]]; then
        export PWD="$safe_cwd"
    else
        export PWD="/tmp"
    fi
    log() {
        local level="$1"
        shift
        [[ "$level" == ERROR ]] && printf '[%s] %s\n' "$level" "$*" >&2
        return 0
    }
    get_agent_model() { printf '%s\n' 'deepseek-ai/DeepSeek-V4-Pro'; }
    validate_model_name() { return 0; }
    octopus_resolve_reasoning_level() { printf '%s\n' 'none'; }
    octopus_resolve_reasoning_policy() { printf '%s\n' 'best_effort'; }
    octopus_reasoning_cli_fragment() { printf '%s\n' ''; }

    test_suite "OpenAI-compatible provider configuration"

    test_case "model-config accepts AI API's full provider ID and rejects its prefix"
    if bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set aiapi vendor/model >/dev/null 2>&1; then
        test_fail "model-config accepted a partial provider ID"
    elif bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set aiapi-network vendor/model >/dev/null &&
         jq -e '.providers["aiapi-network"].default == "vendor/model" and (.providers.aiapi == null)' \
            "$HOME/.claude-octopus/config/providers.json" >/dev/null; then
        test_pass
    else
        test_fail "model-config did not save the full provider ID"
    fi

    write_config() {
        cat >"$HOME/.claude-octopus/config/providers.json"
    }

    test_case "provider definition supplies endpoint and credential env"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"https://api.example.com/v1","api_key_env":"DEEPSEEK_API_KEY"}}}
JSON
    export DEEPSEEK_API_KEY="test-secret"
    unset OPENAI_COMPAT_BASE_URL OPENAI_COMPAT_API_KEY_ENV || true
    cmd=$(get_agent_command openai-compatible-agent tangle implementer)
    if [[ "$cmd" == *"--base-url https://api.example.com/v1"* && "$cmd" == *"--api-key-env DEEPSEEK_API_KEY"* && "$cmd" == *"--model deepseek-ai/DeepSeek-V4-Pro"* && "$cmd" != *"test-secret"* ]]; then
        test_pass
    else
        test_fail "dispatch did not use provider definition safely: $cmd"
    fi

    test_case "missing endpoint fails before helper launch"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","api_key_env":"DEEPSEEK_API_KEY"}}}
JSON
    unset OPENAI_COMPAT_BASE_URL || true
    if get_agent_command openai-compatible-agent tangle implementer >/dev/null 2>&1; then
        test_fail "incomplete provider configuration was accepted"
    else
        test_pass
    fi

    test_case "missing configured credential fails before helper launch"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"https://api.example.com/v1","api_key_env":"MISSING_PROVIDER_KEY"}}}
JSON
    unset MISSING_PROVIDER_KEY || true
    if get_agent_command openai-compatible-agent tangle implementer >/dev/null 2>&1; then
        test_fail "missing credential was accepted"
    else
        test_pass
    fi

    test_case "credentialed public HTTP endpoint is rejected before helper launch"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"http://api.example.com/v1","api_key_env":"DEEPSEEK_API_KEY"}}}
JSON
    export DEEPSEEK_API_KEY="test-secret"
    http_error="$TEST_TMP_DIR/public-http.err"
    if get_agent_command openai-compatible-agent tangle implementer >/dev/null 2>"$http_error"; then
        test_fail "credentialed public HTTP endpoint was accepted"
    elif grep -Fc "requires HTTPS for non-loopback endpoints" "$http_error" >/dev/null; then
        test_pass
    else
        test_fail "credentialed public HTTP endpoint failed for an unexpected reason"
    fi

    test_case "loopback HTTP endpoints remain available for local development"
    loopback_ok=true
    for loopback_url in http://localhost:8000/v1 http://127.0.0.1:8000/v1; do
        printf '%s\n' '{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"'"$loopback_url"'","api_key_env":"DEEPSEEK_API_KEY"}}}' >"$HOME/.claude-octopus/config/providers.json"
        cmd=$(get_agent_command openai-compatible-agent tangle implementer)
        [[ "$cmd" == *"--base-url $loopback_url"* ]] || loopback_ok=false
    done
    if [[ "$loopback_ok" == true ]]; then
        test_pass
    else
        test_fail "a loopback OpenAI-compatible endpoint was rejected"
    fi

    test_case "lookalike loopback authority cannot bypass HTTPS"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"http://localhost:8000@api.example.com/v1","api_key_env":"DEEPSEEK_API_KEY"}}}
JSON
    lookalike_error="$TEST_TMP_DIR/lookalike-http.err"
    if get_agent_command openai-compatible-agent tangle implementer >/dev/null 2>"$lookalike_error"; then
        test_fail "lookalike loopback authority was accepted"
    elif grep -Fc "requires HTTPS for non-loopback endpoints" "$lookalike_error" >/dev/null; then
        test_pass
    else
        test_fail "lookalike loopback authority failed for an unexpected reason"
    fi

    test_case "legacy environment fallback remains supported"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro"}}}
JSON
    export OPENAI_COMPAT_BASE_URL="https://legacy.example.com/v1"
    export OPENAI_COMPAT_API_KEY_ENV="LEGACY_PROVIDER_KEY"
    export LEGACY_PROVIDER_KEY="legacy-secret"
    cmd=$(get_agent_command openai-compatible-agent tangle implementer)
    if [[ "$cmd" == *"--base-url https://legacy.example.com/v1"* && "$cmd" == *"--api-key-env LEGACY_PROVIDER_KEY"* ]]; then
        test_pass
    else
        test_fail "legacy env fallback did not resolve: $cmd"
    fi

    test_case "invalid credential env name is rejected"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"https://api.example.com/v1","api_key_env":"BAD-NAME"}}}
JSON
    if get_agent_command openai-compatible-agent tangle implementer >/dev/null 2>&1; then
        test_fail "invalid credential env name was accepted"
    else
        test_pass
    fi

    test_case "OpenAI-compatible aliases share the canonical provider definition"
    write_config <<'JSON'
{"providers":{"openai-compatible-agent":{"default":"deepseek-ai/DeepSeek-V4-Pro","base_url":"https://api.example.com/v1","api_key_env":"DEEPSEEK_API_KEY"}}}
JSON
    export DEEPSEEK_API_KEY="test-secret"
    unset OPENAI_COMPAT_BASE_URL OPENAI_COMPAT_API_KEY_ENV || true
    cmd=$(get_agent_command openai-tools tangle implementer)
    if [[ "$cmd" == *"--base-url https://api.example.com/v1"* && "$cmd" == *"--api-key-env DEEPSEEK_API_KEY"* ]]; then
        test_pass
    else
        test_fail "alias did not use canonical provider definition: $cmd"
    fi

    test_summary
}

group_custom_provider_config() {
    set -euo pipefail
    # shellcheck source=../helpers/test-framework.sh
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Custom provider preset admission"

    test_case "Python admission and credential-isolation regressions"
    if python3 -I -B - "$SCRIPT_DIR/../.." <<'PY_CUSTOM_PROVIDER'
"""Offline admission and credential-isolation regressions for custom presets."""

import contextlib
import copy
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(sys.argv.pop(1))


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts/helpers" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


config_module = load_module("custom_provider_config", "custom_provider_config.py")
agent = load_module("custom_provider_agent", "openai-compatible-agent.py")


class CustomProviderTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.config_path = Path(self.tmp.name) / "providers.json"
        self.preset = {
            "type": "openai-compatible", "base_url": "https://vendor.invalid/v1",
            "api_key_env": "VENDOR_API_KEY", "default_model": "vendor/model",
            "allowed_models": ["vendor/model", "vendor/other"], "council": False,
            "pricing": {"input": 1.0, "output": 5.0},
        }
        self.env = {
            "OCTOPUS_PROVIDERS_CONFIG": str(self.config_path),
            "VENDOR_API_KEY": "selected-fixture", "OTHER_API_KEY": "unrelated-fixture",
            "OPENAI_COMPAT_BASE_URL": "https://other.invalid/v1",
            "OPENAI_COMPAT_MODEL": "other/model", "OPENAI_COMPAT_API_KEY_ENV": "OTHER_API_KEY",
            "BASH_ENV": "/untrusted/fixture", "PYTHONPATH": "/untrusted/python",
            "PATH": os.environ["PATH"], "HOME": self.tmp.name,
        }
        self.write_config()

    def write_config(self, preset=None):
        self.config_path.write_text(json.dumps({"custom_providers": {
            "vendor": self.preset if preset is None else preset,
        }}), encoding="utf-8")

    def invoke(self, *flags, env=None, response=None):
        calls = []

        def transport(base_url, key, model, *args, **kwargs):
            calls.append((base_url, key, model, dict(os.environ), kwargs))
            return response or {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}

        output, errors = io.StringIO(), io.StringIO()
        argv = ["helper", "--custom-provider", "vendor", "--cwd", self.tmp.name,
                "--prompt", "inert fixture", *flags]
        with patch.dict(os.environ, self.env if env is None else env, clear=True), \
                patch.object(sys, "argv", argv), patch.object(agent, "api_call", transport), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            result = agent.main()
        return result, calls, output.getvalue(), errors.getvalue()

    def test_default_and_explicit_models_use_only_selected_credential(self):
        for flags, model in (((), "vendor/model"), (("--model", "vendor/other"), "vendor/other")):
            with self.subTest(model=model):
                result, calls, output, errors = self.invoke(*flags)
                self.assertEqual(result, 0)
                self.assertEqual(len(calls), 1)
                self.assertEqual(calls[0][:3], (self.preset["base_url"], "selected-fixture", model))
                self.assertEqual(set(calls[0][3]), {"VENDOR_API_KEY", "PATH", "HOME"})
                self.assertIn("provider=vendor", errors)
                self.assertIn("done", output)
                self.assertNotIn("selected-fixture", output + errors)

    def test_rejects_cross_vendor_overrides_without_transport(self):
        for flags in (("--model", "other/model"), ("--base-url", "https://other.invalid/v1"),
                      ("--api-key-env", "OTHER_API_KEY")):
            with self.subTest(flags=flags):
                result, calls, _, _ = self.invoke(*flags)
                self.assertEqual((result, calls), (2, []))

    def test_missing_or_whitespace_key_does_not_call_transport(self):
        for key in (None, "", " \t\n"):
            env = dict(self.env)
            if key is None:
                env.pop("VENDOR_API_KEY")
            else:
                env["VENDOR_API_KEY"] = key
            with self.subTest(key=key):
                self.assertEqual(self.invoke(env=env)[:2], (2, []))

    def test_invalid_presets_fail_before_transport(self):
        invalid = {
            "type": [None, "shell", 1],
            "base_url": [None, "http://remote.invalid/v1", "https://user:secret@remote.invalid/v1",
                         "http://localhost@remote.invalid/v1", "https://remote.invalid/v1?key=secret",
                         "https://remote.invalid/v1#secret", "https://remote.invalid:99999/v1",
                         "https://remote.invalid/\nheader", "file:///tmp/fixture"],
            "api_key_env": [None, "PATH", "BASH_ENV", "BAD-KEY", "KEENABLE_API_KEY"],
            "allowed_models": [None, [], ["a", "a"], ["vendor/model", "a,b"],
                               ["vendor/model", "a b"], ["vendor/model", "$(shell)"], [True]],
            "default_model": [None, "other/model", True],
            "council": [True, 1, "false"],
            "pricing": [{}, {"input": True, "output": 1}, {"input": -1, "output": 1},
                        {"input": float("nan"), "output": 1}, {"input": 1, "output": float("inf")}],
        }
        for field, values in invalid.items():
            for value in values:
                with self.subTest(field=field, value=value):
                    preset = copy.deepcopy(self.preset)
                    preset[field] = value
                    self.write_config(preset)
                    result, calls, output, errors = self.invoke()
                    self.assertEqual((result, calls), (2, []))
                    self.assertNotIn("secret", output + errors)

    def test_loopback_http_and_absent_pricing_are_admitted(self):
        for url in ("http://localhost:4000/v1", "http://127.0.0.1:4000/v1"):
            with self.subTest(url=url):
                preset = dict(self.preset, base_url=url)
                preset.pop("pricing")
                self.write_config(preset)
                self.assertEqual(self.invoke()[0], 0)

    def test_admission_matches_real_transport_endpoint_policy(self):
        for url, expected in (("https://vendor.invalid/v1", 0),
                              ("http://localhost:4000/v1", 0),
                              ("http://127.0.0.1:4000/v1", 0),
                              ("http://[::1]:4000/v1", 2)):
            with self.subTest(url=url):
                self.write_config(dict(self.preset, base_url=url))
                if expected != 0:
                    with patch.dict(os.environ, self.env, clear=True), self.assertRaises(ValueError):
                        config_module.load_custom_provider("vendor")
                argv = ["helper", "--custom-provider", "vendor", "--cwd", self.tmp.name,
                        "--prompt", "fixture", "--tool-policy", "none"]
                response = {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}
                with patch.dict(os.environ, self.env, clear=True), patch.object(sys, "argv", argv), \
                        patch.object(agent, "open_credentialed_request", return_value=io.BytesIO(json.dumps(response).encode())) as opener, \
                        contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(agent.main(), expected)
                self.assertEqual(opener.call_count, 1 if expected == 0 else 0)
                if expected == 0:
                    request = opener.call_args.args[0]
                    self.assertEqual(request.full_url, url + "/chat/completions")
                    self.assertEqual(request.get_header("Authorization"), "Bearer selected-fixture")
                    self.assertEqual(json.loads(request.data)["model"], "vendor/model")

    def test_missing_malformed_or_unconfigured_files_fail_closed(self):
        for contents in ("{", "[]", "{}", '{"custom_providers": []}', '{"custom_providers": {}}'):
            with self.subTest(contents=contents):
                self.config_path.write_text(contents, encoding="utf-8")
                self.assertEqual(self.invoke()[:2], (2, []))
        self.config_path.unlink()
        self.assertEqual(self.invoke()[:2], (2, []))

    def test_bad_names_are_rejected(self):
        with patch.dict(os.environ, self.env, clear=True):
            for name in ("../vendor", "vendor-agent:other", "vendor;cmd", "", "UPPER", "a" * 64):
                with self.subTest(name=name), self.assertRaises(ValueError):
                    config_module.load_custom_provider(name)

    def test_builtin_path_does_not_read_custom_config(self):
        argv = ["helper", "--provider", "atlascloud", "--model", "vendor/model",
                "--cwd", self.tmp.name, "--prompt", "fixture"]
        response = {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}
        with patch.dict(os.environ, {"ATLASCLOUD_API_KEY": "fixture"}, clear=True), \
                patch.object(sys, "argv", argv), patch.object(agent, "api_call", return_value=response) as call, \
                patch.object(Path, "open", side_effect=AssertionError("unexpected config read")), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(agent.main(), 0)
            self.assertEqual(call.call_args.args[:3], (agent.PROVIDERS["atlascloud"]["base_url"], "fixture", "vendor/model"))

    def test_tool_subprocess_scrubs_provider_and_foreign_keys(self):
        # Exercise the real tool subprocess: neither the selected provider key nor
        # unrelated keys may leak into model-invoked shell commands (SEC-4).
        Path(self.tmp.name, "check-env.py").write_text(
            'import os; print(sorted(k for k in os.environ if k.endswith("_KEY")))'
        )
        environments = []
        count = 0

        def transport(*args, **kwargs):
            nonlocal count
            count += 1
            if count == 1:
                return {"choices": [{"message": {"tool_calls": [{"id": "fixture", "type": "function",
                    "function": {"name": "run_command", "arguments": json.dumps({
                        "command": "python3 -I -B check-env.py"
                    })}}]}, "finish_reason": "tool_calls"}]}
            environments.append(args[4][-1]["content"])
            return {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}

        argv = ["helper", "--custom-provider", "vendor", "--cwd", self.tmp.name, "--prompt", "fixture"]
        with patch.dict(os.environ, self.env, clear=True), patch.object(sys, "argv", argv), \
                patch.object(agent, "api_call", transport), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(agent.main(), 0)
        self.assertEqual(len(environments), 1)
        self.assertIn("[]", environments[0])
        self.assertNotIn("VENDOR_API_KEY", environments[0])
        self.assertNotIn("OTHER_API_KEY", environments[0])


if __name__ == "__main__":
    unittest.main()
PY_CUSTOM_PROVIDER
    then
        test_pass
    else
        test_fail "custom provider regression suite failed"
    fi

    test_summary
}

group_atlascloud_config_parity() {
    # Local configuration must admit the same provider that dispatch can run.
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Atlas Cloud configuration parity"
    FAKE_HOME="$TEST_TMP_DIR/home"
    mkdir -p "$FAKE_HOME/.claude-octopus/config"
    CONFIG="$FAKE_HOME/.claude-octopus/config/providers.json"
    PROBE="$TEST_TMP_DIR/probe.sh"
    cat >"$PROBE" <<'PROBE'
set -u
root="$1"; action="$2"
log() { :; }
source "$root/scripts/lib/model-resolver.sh"
source "$root/scripts/lib/dispatch.sh"
source "$root/scripts/lib/preflight.sh"
PLUGIN_DIR="$root"
PROVIDER_CODEX_INSTALLED=false
case "$action" in
 available) is_agent_available_v2 "${PROBE_AGENT:-atlascloud-agent}" ;;
 health) check_provider_health atlascloud ;;
 health-qualified) check_provider_health atlascloud "${PROBE_MODEL:-vendor/pinned}" ;;
 detection) detect_providers | grep -q 'atlascloud:api-key' ;;
 readiness) _octo_provider_static_readiness atlascloud | grep -q '^available|ready|' ;;
 dispatch) get_agent_command atlascloud-agent review code-reviewer ;;
 qualified) get_agent_command "${PROBE_AGENT:-atlascloud-agent:vendor/pinned}" review code-reviewer ;;
 resolved) get_agent_model "${PROBE_AGENT:-atlascloud-agent}" review code-reviewer ;;
 model) octo_atlascloud_model ;;
esac
PROBE
    probe() {
        local action="$1"
        shift
        env -i "PATH=$PATH" "HOME=$FAKE_HOME" "OCTO_ALLOWED_PROVIDERS=atlascloud" \
            "ATLASCLOUD_API_KEY=fixture-key" "$@" bash "$PROBE" "$PROJECT_ROOT" "$action"
    }
    printf '%s\n' '{"providers":{"atlascloud":{"default":"vendor/config-model"}}}' >"$CONFIG"
    for action in available health detection readiness resolved; do
        test_case "configured default passes $action"
        if probe "$action" >/dev/null 2>&1; then test_pass; else test_fail "configured default rejected by $action"; fi
    done
    test_case "configured default dispatch keeps read-only policy"
    if command_text="$(probe dispatch 2>/dev/null)" &&
        [[ "$command_text" == *'--model vendor/config-model'* && "$command_text" == *'--tool-policy none'* ]]; then
        test_pass
    else
        test_fail "configured default failed dispatch or omitted read-only policy"
    fi
    test_case "qualified model pin remains exact"
    if command_text="$(probe qualified ATLASCLOUD_MODEL=vendor/environment 2>/dev/null)" &&
        [[ "$command_text" == *'--model vendor/pinned'* && "$command_text" == *'--tool-policy none'* ]]; then
        test_pass
    else
        test_fail "qualified model pin changed"
    fi
    test_case "model allowlist rejects an excluded qualified model"
    if probe qualified ATLASCLOUD_ALLOWED_MODELS=vendor/allowed >/dev/null 2>&1; then
        test_fail "excluded qualified model was admitted"
    else
        test_pass
    fi
    test_case "model environment precedence preserves explicit pins"
    if [[ "$(probe model ATLASCLOUD_MODEL=vendor/primary OCTOPUS_ATLASCLOUD_MODEL=vendor/octopus OPENAI_COMPAT_MODEL=vendor/generic)" == vendor/primary ]] &&
        [[ "$(probe model OCTOPUS_ATLASCLOUD_MODEL=vendor/octopus OPENAI_COMPAT_MODEL=vendor/generic)" == vendor/octopus ]] &&
        [[ "$(probe model OPENAI_COMPAT_MODEL=vendor/generic)" == vendor/config-model ]]; then
        test_pass
    else
        test_fail "model precedence changed"
    fi
    for value in 'null' 'true' '17' '{}' '[]' '"   "' '"bad;model"' '"/absolute"' '"vendor/model\n"' '"vendor/model\u0000"'; do
        printf '{"providers":{"atlascloud":{"default":%s}}}\n' "$value" >"$CONFIG"
        test_case "invalid configured model $value fails closed"
        admitted=false
        for action in available health detection readiness dispatch resolved; do
            if probe "$action" >/dev/null 2>&1; then admitted=true; fi
        done
        if [[ "$admitted" == false ]]; then test_pass; else test_fail "invalid config admitted"; fi
    done
    printf '%s\n' '{"providers":{"atlascloud":{"default":"vendor/config-model"}}}' >"$CONFIG"
    test_case "invalid explicit model does not fall back to configured default"
    if probe dispatch ATLASCLOUD_MODEL='bad;model' >/dev/null 2>&1 ||
        probe readiness ATLASCLOUD_MODEL='   ' >/dev/null 2>&1; then
        test_fail "invalid explicit pin fell back"
    else
        test_pass
    fi
    printf '%s\n' '{broken' >"$CONFIG"
    for value in $'vendor/\001' $'vendor/\177' $'vendor/model\n'; do
        test_case "control byte in environment model fails admissions and dispatch"
        admitted=false
        for action in available health detection readiness dispatch resolved; do
            if probe "$action" "ATLASCLOUD_MODEL=$value" >/dev/null 2>&1; then admitted=true; fi
        done
        if [[ "$admitted" == false ]]; then test_pass; else test_fail "control byte admitted"; fi
    done
    test_case "malformed config fails closed but valid environment pin remains usable"
    if probe dispatch >/dev/null 2>&1 || ! probe dispatch ATLASCLOUD_MODEL=vendor/explicit >/dev/null 2>&1; then
        test_fail "malformed config or explicit override mishandled"
    else
        test_pass
    fi
    rm -f "$CONFIG"
    test_case "missing model fails all admissions and dispatch"
    admitted=false
    for action in available health detection readiness dispatch resolved; do
        if probe "$action" >/dev/null 2>&1; then admitted=true; fi
    done
    if [[ "$admitted" == false ]]; then test_pass; else test_fail "missing model admitted"; fi
    test_case "qualified availability accepts an exact pin without another configured model"
    if probe available PROBE_AGENT=atlascloud-agent:vendor/pinned >/dev/null 2>&1; then test_pass; else test_fail "qualified pin required a redundant default"; fi
    for model in '' $'vendor/\001' $'vendor/\177' 'bad;model'; do
        test_case "invalid qualified pin fails availability and dispatch"
        if probe available "PROBE_AGENT=atlascloud-agent:$model" >/dev/null 2>&1 ||
            probe qualified "PROBE_AGENT=atlascloud-agent:$model" >/dev/null 2>&1; then
            test_fail "invalid qualified pin admitted"
        else
            test_pass
        fi
    done
    test_case "invalid allowlist fallback fails dispatch"
    if probe dispatch ATLASCLOUD_MODEL=vendor/blocked ATLASCLOUD_ALLOWED_MODELS=$'vendor/\001' >/dev/null 2>&1 ||
        probe resolved ATLASCLOUD_MODEL=vendor/blocked ATLASCLOUD_ALLOWED_MODELS=$'vendor/\001' >/dev/null 2>&1; then
        test_fail "control-byte fallback admitted"
    else
        test_pass
    fi
    test_case "valid bare allowlist fallback remains supported"
    if command_text="$(probe dispatch ATLASCLOUD_MODEL=vendor/blocked ATLASCLOUD_ALLOWED_MODELS=vendor/allowed 2>/dev/null)" &&
        [[ "$command_text" == *'--model vendor/allowed'* ]]; then test_pass; else test_fail "valid fallback rejected"; fi
    test_case "whitespace-only key fails local admissions"
    admitted=false
    for action in available health detection readiness; do
        if probe "$action" ATLASCLOUD_MODEL=vendor/model 'ATLASCLOUD_API_KEY=   ' >/dev/null 2>&1; then admitted=true; fi
    done
    if [[ "$admitted" == false ]]; then test_pass; else test_fail "blank key admitted"; fi
    test_case "native model resolution shares every documented environment pin and precedence"
    if [[ "$(probe resolved ATLASCLOUD_MODEL=vendor/primary)" == vendor/primary ]] &&
        ! probe resolved OPENAI_COMPAT_MODEL=vendor/generic >/dev/null 2>&1 &&
        [[ "$(probe resolved ATLASCLOUD_MODEL=vendor/primary OCTOPUS_ATLASCLOUD_MODEL=vendor/secondary)" == vendor/primary ]]; then
        test_pass
    else
        test_fail "native model resolution diverged from dispatch"
    fi
    CUSTOM_CONFIG="$TEST_TMP_DIR/custom-providers.json"
    printf '%s\n' '{"providers":{"atlascloud":{"default":"vendor/custom-model"}}}' >"$CUSTOM_CONFIG"
    test_case "custom provider config remains consistent across native resolution and admissions"
    admitted=true
    for action in available health detection readiness dispatch resolved; do
        if ! probe "$action" "OCTOPUS_PROVIDERS_CONFIG=$CUSTOM_CONFIG" >/dev/null 2>&1; then admitted=false; fi
    done
    if [[ "$admitted" == true && "$(probe resolved "OCTOPUS_PROVIDERS_CONFIG=$CUSTOM_CONFIG")" == vendor/custom-model ]]; then test_pass; else test_fail "custom config rejected or changed"; fi
    test_case "qualified health honors the resolved pin without a default and over an invalid environment pin"
    if probe health-qualified >/dev/null 2>&1 &&
        probe health-qualified ATLASCLOUD_MODEL='bad;model' >/dev/null 2>&1 &&
        ! probe health-qualified PROBE_MODEL=$'vendor/\001' >/dev/null 2>&1; then
        test_pass
    else
        test_fail "qualified health rejected the resolved pin or admitted controls"
    fi
    test_case "explicit-only model cannot be selected by an allowlist fallback"
    if probe resolved ATLASCLOUD_MODEL=vendor/blocked ATLASCLOUD_ALLOWED_MODELS=gpt-6-astra >/dev/null 2>&1 ||
        probe dispatch ATLASCLOUD_MODEL=vendor/blocked ATLASCLOUD_ALLOWED_MODELS=gpt-6-astra >/dev/null 2>&1; then
        test_fail "explicit-only automatic fallback admitted"
    else
        test_pass
    fi
    test_case "explicit-only model remains usable through an explicit user pin"
    if [[ "$(probe resolved ATLASCLOUD_MODEL=gpt-6-astra)" == gpt-6-astra ]] &&
        probe dispatch ATLASCLOUD_MODEL=gpt-6-astra >/dev/null 2>&1 &&
        probe qualified PROBE_AGENT=atlascloud-agent:gpt-6-astra >/dev/null 2>&1; then
        test_pass
    else
        test_fail "explicit user pin rejected"
    fi
    printf '%s\n' '{"providers":{"atlascloud":{"default":"vendor/default"}},"routing":{"roles":{"code-reviewer":{"provider":"atlascloud","model":"vendor/review"}}}}' >"$CONFIG"
    test_case "native model resolution preserves an explicit role route"
    if [[ "$(probe resolved)" == vendor/review ]]; then test_pass; else test_fail "role route was replaced by the provider default"; fi

    test_summary
}

group_preset_endpoint_isolation() {
    # Exercise actual helper argument/env selection without a network request.
    set -euo pipefail
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Named preset endpoint isolation"
    test_case "preset endpoint and credentials ignore generic-slot configuration"
    if python3 -I -B - "$SCRIPT_DIR/../../scripts/helpers/openai-compatible-agent.py" <<'PY'
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import sys
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("compat_agent", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
for provider, cfg in module.PROVIDERS.items():
    for explicit in (False, True):
        env = {"OPENAI_COMPAT_BASE_URL": "https://generic.invalid/v1",
               "OPENAI_COMPAT_API_KEY_ENV": "GENERIC_TEST_KEY",
               "GENERIC_TEST_KEY": "generic-fixture",
               cfg["api_key_env"]: "preset-fixture",
               "EXPLICIT_TEST_KEY": "explicit-fixture"}
        expected_url = cfg["base_url"] if provider != "generic" else env["OPENAI_COMPAT_BASE_URL"]
        expected_key = "preset-fixture" if provider != "generic" else "generic-fixture"
        argv = ["helper", "--provider", provider, "--cwd", str(Path.cwd()),
                "--prompt", "inert fixture", "--model", "vendor/model"]
        if explicit:
            argv += ["--base-url", "https://explicit.invalid/v1", "--api-key-env", "EXPLICIT_TEST_KEY"]
            expected_url, expected_key = "https://explicit.invalid/v1", "explicit-fixture"
        calls = []
        def fake_call(base_url, key, *args, **kwargs):
            calls.append((base_url, key))
            return {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}
        with patch.dict(os.environ, env, clear=True), patch.object(sys, "argv", argv), \
                patch.object(module, "api_call", fake_call), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()):
            assert module.main() == 0, provider
        assert calls == [(expected_url, expected_key)], (provider, explicit, calls)
print("12 preset/generic/explicit cases passed")
PY
    then test_pass; else test_fail "generic configuration crossed preset boundary"; fi
    test_case "named preset models ignore generic-slot pins and preserve explicit choices"
    if python3 -I -B - "$SCRIPT_DIR/../../scripts/helpers/openai-compatible-agent.py" <<'PYTEST'
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import sys
from unittest.mock import patch
spec = importlib.util.spec_from_file_location("compat_agent", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
model_envs = {"atlascloud": "ATLASCLOUD_MODEL", "cheaperinference": "CHEAPER_INFERENCE_MODEL",
              "uberllm": "UBERLLM_MODEL", "aiapi-network": "AIAPI_NETWORK_MODEL",
              "api-route": "API_ROUTE_MODEL", "litellm": "LITELLM_MODEL"}
for provider, cfg in module.PROVIDERS.items():
    for mode in ("generic-only", "provider", "octopus", "explicit"):
        env = {"OPENAI_COMPAT_MODEL": "generic/model", "OPENAI_COMPAT_BASE_URL": "https://generic.invalid/v1",
               cfg["api_key_env"]: "fixture"}
        argv = ["helper", "--provider", provider, "--cwd", str(Path.cwd()), "--prompt", "inert fixture"]
        expected = "generic/model" if provider == "generic" else None
        if mode in ("provider", "explicit") and provider != "generic":
            env[model_envs[provider]] = "preset/model"
            expected = "preset/model"
        if mode == "octopus" and provider != "generic":
            env["OCTOPUS_" + provider.upper().replace("-", "_") + "_MODEL"] = "preset/model"
            expected = "preset/model"
        if mode == "explicit":
            argv += ["--model", "explicit/model"]
            expected = "explicit/model"
        calls = []
        def fake_call(base_url, key, model, *args, **kwargs):
            calls.append(model)
            return {"choices": [{"message": {"content": "done"}, "finish_reason": "stop"}]}
        err = io.StringIO()
        with patch.dict(os.environ, env, clear=True), patch.object(sys, "argv", argv), \
                patch.object(module, "api_call", fake_call), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(err):
            rc = module.main()
        assert (rc, calls) == ((0, [expected]) if expected else (2, [])), (provider, mode, rc, calls)
        if expected is None:
            assert "OPENAI_COMPAT_MODEL" not in err.getvalue(), err.getvalue()
print("28 generic/preset/explicit model cases passed without network access")
PYTEST
    then test_pass; else test_fail "generic model crossed preset boundary"; fi
    for preset_pair in atlascloud:ATLASCLOUD_API_KEY cheaperinference:CHEAPER_INFERENCE_API_KEY uberllm:UBERLLM_API_KEY aiapi-network:AIAPI_NETWORK_API_KEY api-route:API_ROUTE_API_KEY; do
        preset="${preset_pair%%:*}"
        key_name="${preset_pair#*:}"
        test_case "$preset admissions reject a model configured only for the generic slot"
        if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/empty-home" "PLUGIN_DIR=$SCRIPT_DIR/../.." \
            "OCTO_ALLOWED_PROVIDERS=$preset" "${key_name}=fixture" OPENAI_COMPAT_MODEL=generic/model \
            bash -c '
        source "$PLUGIN_DIR/scripts/lib/model-resolver.sh"
        source "$PLUGIN_DIR/scripts/lib/dispatch.sh"
        source "$PLUGIN_DIR/scripts/lib/preflight.sh"
        log() { :; }
        resolve_provider_env() { return 1; }
        preset="$1"
        ! get_agent_command "$preset-agent" review code-reviewer >/dev/null 2>&1 &&
        ! is_agent_available_v2 "$preset-agent" &&
        ! check_provider_health "$preset" >/dev/null 2>&1 &&
        [[ "$(_octo_provider_static_readiness "$preset")" != available\|ready\|* ]] &&
        [[ "$(detect_providers 2>/dev/null)" != *"$preset:api-key"* ]]
    ' _ "$preset"; then test_pass; else test_fail "generic pin admitted $preset"; fi
    done
    test_summary
}

run_provider_suite "$@" -- \
    group_openai_compatible_provider_config \
    group_custom_provider_config \
    group_atlascloud_config_parity \
    group_preset_endpoint_isolation
