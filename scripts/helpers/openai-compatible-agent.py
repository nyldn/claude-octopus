#!/usr/bin/env python3
import argparse, importlib.util, json, os, re, subprocess, sys, time, urllib.parse, urllib.request, urllib.error
from pathlib import Path

_SUPERVISOR_PATH = Path(__file__).resolve().parents[2] / "shared" / "process_supervisor.py"
_SUPERVISOR_SPEC = importlib.util.spec_from_file_location(
    "octopus_process_supervisor", _SUPERVISOR_PATH
)
if _SUPERVISOR_SPEC is None or _SUPERVISOR_SPEC.loader is None:
    raise RuntimeError("unable to load shared process supervisor")
_SUPERVISOR = importlib.util.module_from_spec(_SUPERVISOR_SPEC)
_SUPERVISOR_SPEC.loader.exec_module(_SUPERVISOR)

PROVIDERS = {
    "generic": {"base_url": "", "api_key_env": "OPENAI_API_KEY", "model": "", "headers": {}},
    "atlascloud": {
        "base_url": "https://api.atlascloud.ai/v1",
        "api_key_env": "ATLASCLOUD_API_KEY",
        "model": "",
        "headers": {},
    },
    "cheaperinference": {
        "base_url": "https://api.cheaperinference.com/v1",
        "api_key_env": "CHEAPER_INFERENCE_API_KEY",
        "model": "",
        "headers": {},
    },
    "uberllm": {
        "base_url": "https://api.martllm.com/v1",
        "api_key_env": "UBERLLM_API_KEY",
        "model": "",
        "headers": {},
    },
    "xindu": {
        "base_url": "https://xindu.xyz/v1",
        "api_key_env": "XINDU_API_KEY",
        "model": "",
        "headers": {},
    },
    "api-route": {
        "base_url": "https://global.api-route.com/v1",
        "api_key_env": "API_ROUTE_API_KEY",
        "model": "",
        "headers": {},
    },
    # Self-hosted LiteLLM proxy; dispatch passes the validated LITELLM_BASE_URL
    # as --base-url, so this default only applies to direct helper runs.
    "litellm": {
        "base_url": "http://localhost:4000/v1",
        "api_key_env": "LITELLM_API_KEY",
        "model": "",
        "headers": {},
    },
}


def litellm_base_url(url: str) -> str:
    """Normalize a LiteLLM proxy URL to its OpenAI-compatible /v1 root."""
    root = url.rstrip("/")
    if root.endswith("/v1"):
        root = root[: -len("/v1")].rstrip("/")
    return root + "/v1"


def env_int(name: str, default: int, minimum: int = 0) -> int:
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    try:
        value = int(raw)
    except ValueError:
        print(f"WARN: invalid {name}={raw!r}; using {default}", file=sys.stderr)
        return default
    return max(minimum, value)

def env_float(name: str, default: float, minimum: float = 0.1) -> float:
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    try:
        value = float(raw)
    except ValueError:
        print(f"WARN: invalid {name}={raw!r}; using {default}", file=sys.stderr)
        return default
    return max(minimum, value)

TOOLS = [
    {"type":"function","function":{"name":"read_file","description":"Read a UTF-8 file under cwd.","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}},
    {"type":"function","function":{"name":"write_file","description":"Write UTF-8 content to a file under cwd.","parameters":{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}}},
    {"type":"function","function":{"name":"run_command","description":"Run a shell command in cwd with a short timeout.","parameters":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}}},
    {"type":"function","function":{"name":"git_diff","description":"Return git diff for cwd.","parameters":{"type":"object","properties":{}}}},
]

def resolve_path(cwd: Path, rel: str) -> Path:
    p = (cwd / rel).resolve(); c = cwd.resolve()
    if p != c and c not in p.parents:
        raise ValueError("path escapes cwd")
    return p


# Guardrails for run_command.
#
# read_file/write_file are confined to cwd by resolve_path, but run_command
# runs an arbitrary string through a shell, so that confinement was decorative:
# the model could delete or exfiltrate anything the invoking user can reach.
# This is a guardrail against an unsupervised model doing something destructive,
# NOT a sandbox — a determined adversary can trivially encode around it. Real
# isolation needs a container or a restricted user.
#
# Set OPENAI_COMPAT_UNSAFE_COMMANDS=1 to disable (e.g. inside a throwaway
# container where the blast radius is already bounded).
_BLOCKED_COMMAND_PATTERNS = [
    # Destructive recursive deletes outside the working tree
    (r'\brm\s+(?:(?:(?:-[A-Za-z]+|--[A-Za-z-]+)\s+)*(?:-[A-Za-z]*[rR][A-Za-z]*|--recursive)'
     r'(?:\s+(?:-[A-Za-z]+|--[A-Za-z-]+))*)\s+(?:[^\s|;&]+\s+)*'
     r'(?:"(?:/[^"]*|\$(?:\{HOME\}|HOME)(?:/[^"]*)?)"(?:/[^\s|;&]*)?|'
     r"'(?:/[^']*|\$(?:\{HOME\}|HOME)(?:/[^']*)?)'(?:/[^\s|;&]*)?|"
     r'(?:/[^\s|;&]*|~(?:/[^\s|;&]*)?|\$(?:\{HOME\}|HOME)(?:/[^\s|;&]*)?))(?:\s|$)',
     "recursive delete targeting an absolute or home path"),
    # Privilege escalation
    (r'(^|[|;&]\s*)sudo\s', "sudo"),
    (r'(^|[|;&]\s*)(doas|su)\s', "privilege escalation"),
    # Download-and-execute
    (r'(curl|wget)\b[^|;&]*\|\s*(sudo\s+)?(ba|z|k)?sh', "piping a download into a shell"),
    # Reading credential stores
    (r'(/etc/(shadow|sudoers)|\.ssh/id_[a-z0-9]+|\.aws/credentials|\.netrc|\.git-credentials)',
     "reading a credential file"),
    # Environment / shell secret dumping
    (r'(^|[|;&(\s])printenv(\s|$|[|;&)>])', "dumping environment variables"),
    (r'(^|[|;&(]\s*)env(?:\s+(?:-0|--null)\b)?(?:\s*($|[|;&)>]))', "dumping environment variables"),
    (r'(^|[|;&(]\s*)set(?:\s*($|[|;&)>]))', "dumping shell variables"),
    (r'(^|[|;&(]\s*)(?:export|declare)\s+-p(?:\s|$|[|;&)>])', "dumping shell variables"),
    (r'(^|[|;&(]\s*)export(?:\s*($|[|;&)>]))', "dumping shell variables"),
    # Disk / device level writes
    (r'\b(mkfs|dd)\b[^|;&]*\bof=/dev/', "raw device write"),
    # Whole-history rewrites and forced pushes to a remote
    (r'\bgit\s+push\b[^|;&]*(--force(?!-with-lease)|\s-f(\s|$))', "forced push"),
]


def command_is_blocked(cmd: str):
    """Return a human-readable reason when cmd matches a guardrail, else None."""
    if os.environ.get("OPENAI_COMPAT_UNSAFE_COMMANDS", "") == "1":
        return None
    import re as _re
    for pattern, reason in _BLOCKED_COMMAND_PATTERNS:
        if _re.search(pattern, cmd):
            return reason
    return None


_SCRUB_ENV_KEYS = set()


def _is_sensitive_env_key(name: str) -> bool:
    if name in _SCRUB_ENV_KEYS:
        return True
    upper = name.upper()
    return (
        upper.endswith((
            "_API_KEY",
            "_TOKEN",
            "_PASSWORD",
            "_PASSWD",
            "_AUTH_CONFIG",
            "_AUTH",
            "_PRIVATE_KEY",
            "_CLIENT_SECRET",
            "_ACCESS_KEY",
            "_SECRET_KEY",
        ))
        or "_SECRET" in upper
        or "_CREDENTIAL" in upper
        or "_PASSWORD" in upper
        or "_AUTH_CONFIG" in upper
        or upper.startswith(("AWS_", "AZURE_CLIENT_", "GCP_"))
        or upper in {
            "API_KEY",
            "TOKEN",
            "SECRET",
            "CREDENTIAL",
            "PASSWORD",
            "PASSWD",
            "AUTH_CONFIG",
            "PRIVATE_KEY",
        }
    )


def _sanitized_child_env() -> dict:
    """Return a copy of os.environ with API keys, tokens, secrets, and AWS creds removed."""
    return {k: v for k, v in os.environ.items() if not _is_sensitive_env_key(k)}


def run_bounded_process(command, cwd: Path, timeout: float, *, shell: bool, output_limit: int):
    """Run one owned process group while retaining only a bounded output tail."""
    grace = env_float("OPENAI_COMPAT_COMMAND_KILL_GRACE", 0.5, minimum=0.05)
    return _SUPERVISOR.run_bounded_process(
        command,
        cwd,
        timeout,
        shell=shell,
        output_limit=output_limit,
        env=_sanitized_child_env(),
        kill_grace=grace,
    )


def _timeout_result(expired: subprocess.TimeoutExpired, timeout: float, output_limit: int) -> str:
    marker = f"exit=timeout after {timeout}s\n"
    partial = expired.output or ""
    if isinstance(partial, bytes):
        partial = partial.decode("utf-8", errors="replace")
    return marker + partial[-max(0, output_limit - len(marker)):]

def tool_exec(cwd: Path, name: str, args: dict) -> str:
    try:
        if name == "read_file":
            return resolve_path(cwd, str(args.get("path", ""))).read_text(encoding="utf-8", errors="replace")[:20000]
        if name == "write_file":
            p = resolve_path(cwd, str(args.get("path", ""))); p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(str(args.get("content", "")), encoding="utf-8")
            return f"wrote {p.relative_to(cwd.resolve())} ({p.stat().st_size} bytes)"
        if name == "run_command":
            cmd = str(args.get("command", ""))
            if len(cmd) > 600: return "ERROR: command too long"
            blocked = command_is_blocked(cmd)
            if blocked:
                print(f"tool run_command BLOCKED ({blocked}): {cmd[:200]}", file=sys.stderr)
                return (f"ERROR: refused — {blocked}. This agent may not run that. "
                        f"Work within the project directory, or ask the operator to run it.")
            timeout = env_float("OPENAI_COMPAT_COMMAND_TIMEOUT", 20.0)
            try:
                returncode, output = run_bounded_process(
                    cmd, cwd, timeout, shell=True, output_limit=20000
                )
            except subprocess.TimeoutExpired as expired:
                return _timeout_result(expired, timeout, 20000)
            return (f"exit={returncode}\n" + output)[-20000:]
        if name == "git_diff":
            timeout = env_float("OPENAI_COMPAT_COMMAND_TIMEOUT", 20.0)
            try:
                returncode, output = run_bounded_process(
                    ["git", "diff", "--", "."], cwd, timeout, shell=False, output_limit=30000
                )
            except subprocess.TimeoutExpired as expired:
                return _timeout_result(expired, timeout, 30000)
            return (f"exit={returncode}\n" + output)[-30000:]
        return f"ERROR: unknown tool {name}"
    except Exception as e:
        return f"ERROR: {type(e).__name__}: {e}"


def normalize_reasoning_effort(value):
    if value in {"xhigh", "max"}:
        return "high"
    return value


def is_astra_model(model):
    return canonical_model_id(model) == "gpt-6-astra"


def canonical_model_id(model):
    transport_model = model
    # Provider qualifiers precede the vendor namespace. A colon after the
    # slash is a model modifier, which must not hide a GPT-6 transport guard.
    colon, slash = model.find(":"), model.find("/")
    if colon >= 0 and (slash < 0 or colon < slash):
        prefix, remainder = model.split(":", 1)
        if prefix not in {"gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-sol", "gpt-6-luna"}:
            transport_model = remainder
    return transport_model.rsplit("/", 1)[-1].split(":", 1)[0]


def validate_chat_model(model, reasoning_effort, tool_policy):
    model_id = canonical_model_id(model)
    if model_id in {"gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra"} and tool_policy == "auto":
        raise ValueError(f"{model_id} tools require the Responses API; use Codex CLI or --tool-policy none")
    if model_id == "gpt-6.1-terra" and reasoning_effort == "minimal":
        raise ValueError(f"{model_id} does not support reasoning effort minimal; use none or low or higher")
    if model_id in {"gpt-6-astra", "gpt-6.1-sol"}:
        if reasoning_effort in {"none", "minimal"}:
            raise ValueError(f"{model_id} does not support reasoning effort {reasoning_effort}; use low or higher")
    if model_id in {"gpt-6-sol", "gpt-6-luna"} and tool_policy == "auto" and reasoning_effort != "none":
        raise ValueError(f"{model_id} Chat Completions tools require --reasoning-effort none; use Codex CLI for reasoning with tools")


def rejects_reasoning_effort(body_text):
    text = body_text.lower()
    field = r"(?<![A-Za-z0-9_-])reasoning(?:_effort| effort|-effort)(?![A-Za-z0-9_-])"
    kind = r"(?:field|parameter|argument|property)"
    rejection = r"(?:unsupported|not supported|unrecognized|unknown|unexpected|not allowed|not permitted)"
    patterns = (
        rf"{rejection}\s+{kind}\s*:?\s*[\"'`]?{field}",
        rf"{kind}\s+[\"'`]?{field}[\"'`]?\s+(?:is\s+)?{rejection}",
        rf"{field}[\"'`]?\s+(?:{kind}\s+)?(?:is\s+)?{rejection}",
    )
    return any(re.search(pattern, text) for pattern in patterns)


class SameOriginRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Permit credentialed redirects only within the request's origin."""

    @staticmethod
    def _origin(url):
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            return None
        default_port = 443 if parsed.scheme == "https" else 80
        return parsed.scheme, parsed.hostname.lower(), parsed.port or default_port

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if self._origin(req.full_url) != self._origin(newurl):
            raise urllib.error.HTTPError(
                req.full_url,
                code,
                "refused cross-origin redirect for credentialed request",
                headers,
                fp,
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def open_credentialed_request(req, timeout):
    opener = urllib.request.build_opener(SameOriginRedirectHandler())
    return opener.open(req, timeout=timeout)


def valid_chat_tool_call(call):
    if not isinstance(call, dict) or call.get("type", "function") != "function":
        return False
    call_id, function = call.get("id"), call.get("function")
    if not isinstance(call_id, str) or not call_id.strip() or not isinstance(function, dict):
        return False
    name = function.get("name")
    arguments = function.get("arguments", "{}")
    return (isinstance(name, str) and bool(name.strip())
            and (isinstance(arguments, str) or (name == "git_diff" and arguments is None)))


def api_call(base_url, key, model, headers_extra, messages, max_tokens=0, request_timeout=60.0, max_retries=3, reasoning_effort=None, reasoning_policy="best_effort", tool_policy="auto"):
    validate_chat_model(model, reasoning_effort, tool_policy)
    payload = {"model": model, "messages": messages}
    model_id = canonical_model_id(model)
    if model_id not in {"gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-sol", "gpt-6-luna"} or reasoning_effort == "none":
        payload["temperature"] = 0
    if tool_policy == "auto":
        payload["tools"] = TOOLS
        payload["tool_choice"] = "auto"
    if reasoning_effort:
        payload["reasoning_effort"] = reasoning_effort
    if max_tokens > 0:
        payload["max_tokens"] = max_tokens
    headers = {"Authorization": "Bearer " + key, "Content-Type": "application/json", **headers_extra}
    body = json.dumps(payload).encode()
    parsed_endpoint = urllib.parse.urlsplit(base_url)
    path = parsed_endpoint.path.rstrip("/")
    if not path.endswith("/chat/completions"):
        path += "/chat/completions"
    endpoint = parsed_endpoint._replace(path=path).geturl()
    scheme = parsed_endpoint.scheme
    if scheme not in {"http", "https"}:
        raise ValueError(f"unsupported OPENAI-compatible base URL scheme: {scheme or '<missing>'}")
    if scheme == "http" and parsed_endpoint.hostname not in {"localhost", "127.0.0.1"}:
        raise ValueError("OPENAI-compatible base URL must use HTTPS for non-loopback endpoints")
    retry_statuses = {429, 502, 503, 504}
    last_error = None
    for attempt in range(1, max(1, max_retries) + 1):
        print(f"chat_start attempt={attempt}/{max(1, max_retries)} messages={len(messages)} bytes={len(body)} timeout={request_timeout} max_tokens={max_tokens if max_tokens > 0 else 'provider_default'}", file=sys.stderr)
        req = urllib.request.Request(endpoint, data=body, headers=headers, method="POST")
        started = time.time()
        try:
            with open_credentialed_request(req, timeout=request_timeout) as r:
                raw = r.read().decode()
                result = json.loads(raw)
        except urllib.error.HTTPError as e:
            body_text = e.read().decode(errors="replace")[:2000]
            if (
                reasoning_effort
                and reasoning_policy == "best_effort"
                and e.code in {400, 422}
                and rejects_reasoning_effort(body_text)
            ):
                try:
                    validate_chat_model(model, None, tool_policy)
                except ValueError as error:
                    raise RuntimeError(
                        f"HTTP {e.code}: gateway rejected required reasoning_effort={reasoning_effort}; "
                        "cannot retry without it. Use Codex CLI or --tool-policy none"
                    ) from error
                print("chat_reasoning_fallback unsupported reasoning_effort; retrying without it", file=sys.stderr)
                return api_call(
                    base_url, key, model, headers_extra, messages,
                    max_tokens=max_tokens,
                    request_timeout=request_timeout,
                    max_retries=max_retries,
                    reasoning_effort=None,
                    reasoning_policy="strict",
                    tool_policy=tool_policy,
                )
            last_error = RuntimeError(f"HTTP {e.code}: {body_text}")
            print(f"chat_error attempt={attempt}/{max(1, max_retries)} status={e.code} elapsed={time.time() - started:.2f}s", file=sys.stderr)
            if e.code not in retry_statuses or attempt >= max(1, max_retries):
                raise last_error
        except Exception as e:
            last_error = e
            print(f"chat_error attempt={attempt}/{max(1, max_retries)} error={type(e).__name__}: {str(e)[:300]}", file=sys.stderr)
            if attempt >= max(1, max_retries):
                raise RuntimeError(f"request failed after {attempt} attempt(s): {e}") from e
        else:
            # Some gateways return an error alongside partial choices. Do not
            # retry the request, expose its body, or act on those choices.
            if not isinstance(result, dict) or result.get("error") is not None:
                raise RuntimeError("OpenAI-compatible chat returned an error or invalid response")
            choices = result.get("choices")
            if (not isinstance(choices, list) or not choices
                    or not isinstance(choices[0], dict) or not isinstance(choices[0].get("message"), dict)):
                raise RuntimeError("OpenAI-compatible chat returned no valid message")
            choice = choices[0]
            if choice.get("error") is not None or choice.get("finish_reason") == "error":
                raise RuntimeError("OpenAI-compatible chat returned a choice-level error")
            # Validate the entire batch before the caller can execute any tool.
            calls = choice["message"].get("tool_calls")
            if calls is not None and (not isinstance(calls, list) or not all(map(valid_chat_tool_call, calls))):
                raise RuntimeError("OpenAI-compatible chat returned invalid tool calls")
            print(f"chat_done attempt={attempt}/{max(1, max_retries)} status=200 elapsed={time.time() - started:.2f}s bytes={len(raw)}", file=sys.stderr)
            return result
        time.sleep(min(float(attempt), 5.0))
    raise RuntimeError(f"request failed after retries: {last_error}")

def parse_args(function: dict) -> dict:
    arguments = json.loads(function.get("arguments") or "{}")
    # git_diff takes no arguments. Some gateways send JSON null instead of {}.
    if arguments is None and function["name"] == "git_diff":
        return {}
    if not isinstance(arguments, dict):
        raise ValueError("OpenAI-compatible tool arguments must be a JSON object")
    return arguments

def _parse_arguments():
    ap = argparse.ArgumentParser()
    provider_choice = ap.add_mutually_exclusive_group()
    provider_choice.add_argument("--provider", choices=sorted(PROVIDERS), default="generic")
    provider_choice.add_argument("--custom-provider", help="Explicit custom_providers entry from providers.json")
    ap.add_argument("--base-url"); ap.add_argument("--api-key-env"); ap.add_argument("--model")
    ap.add_argument("--cwd", required=True)
    ap.add_argument("--prompt")
    ap.add_argument("--reasoning-effort", choices=["none", "low", "medium", "high", "xhigh", "max"])
    ap.add_argument("--reasoning-policy", choices=["strict", "best_effort"], default="best_effort")
    ap.add_argument("--tool-policy", choices=["auto", "none"], default="auto")
    return ap.parse_args()


def _provider_configuration(args):
    if args.custom_provider is None:
        return PROVIDERS[args.provider], None
    config_spec = importlib.util.spec_from_file_location(
        "octopus_custom_provider_config", Path(__file__).with_name("custom_provider_config.py")
    )
    config_module = importlib.util.module_from_spec(config_spec)
    config_spec.loader.exec_module(config_module)
    custom = config_module.load_custom_provider(args.custom_provider)
    if args.base_url is not None or args.api_key_env is not None:
        raise ValueError("custom providers bind endpoint and credential in providers.json")
    if (args.model or custom["default_model"]) not in custom["allowed_models"]:
        raise ValueError("custom provider model is outside allowed_models")
    cfg = {"base_url": custom["base_url"], "api_key_env": custom["api_key_env"],
           "model": custom["default_model"], "headers": {}}
    args.provider = args.custom_provider
    isolated_env = config_module.custom_provider_environment(cfg["api_key_env"])
    os.environ.clear()
    os.environ.update(isolated_env)
    return cfg, custom


def main() -> int:
    args = _parse_arguments()
    try:
        cfg, custom = _provider_configuration(args)
    except (OSError, ValueError) as error:
        # Do not echo config contents or paths, which can contain secrets.
        print(f"ERROR: invalid custom provider configuration ({type(error).__name__}); check the file, endpoint, key name and model allowlist", file=sys.stderr)
        return 2
    # Generic-slot configuration must not redirect a named preset or select
    # another vendor's credential. Xindu always binds the preset endpoint and key.
    generic = custom is None and args.provider == "generic"
    base_url = args.base_url or (os.environ.get("OPENAI_COMPAT_BASE_URL") if generic else None) or cfg["base_url"]
    key_env = args.api_key_env or (os.environ.get("OPENAI_COMPAT_API_KEY_ENV") if generic else None) or cfg["api_key_env"]
    if (custom is None and args.provider == "xindu"
            and (key_env != cfg["api_key_env"] or base_url != cfg["base_url"])):
        print("ERROR: Xindu requires its preset endpoint and XINDU_API_KEY", file=sys.stderr)
        return 2
    if custom is not None:
        model = args.model or cfg["model"]
    elif args.provider == "atlascloud":
        model = args.model or os.environ.get("ATLASCLOUD_MODEL") or os.environ.get("OCTOPUS_ATLASCLOUD_MODEL") or cfg["model"]
    elif args.provider == "cheaperinference":
        model = args.model or os.environ.get("CHEAPER_INFERENCE_MODEL") or os.environ.get("OCTOPUS_CHEAPERINFERENCE_MODEL") or cfg["model"]
    elif args.provider == "uberllm":
        model = args.model or os.environ.get("UBERLLM_MODEL") or os.environ.get("OCTOPUS_UBERLLM_MODEL") or cfg["model"]
    elif args.provider == "xindu":
        model = args.model or os.environ.get("XINDU_MODEL") or os.environ.get("OCTOPUS_XINDU_MODEL") or cfg["model"]
        allowed = os.environ.get("XINDU_ALLOWED_MODELS", "")
        if model and (not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:/@-]*", model)
                      or (allowed and model not in allowed.split(","))):
            print("ERROR: invalid or disallowed Xindu model", file=sys.stderr)
            return 2
    elif args.provider == "api-route":
        model = args.model or os.environ.get("API_ROUTE_MODEL") or os.environ.get("OCTOPUS_API_ROUTE_MODEL") or cfg["model"]
    elif args.provider == "litellm":
        model = args.model or os.environ.get("LITELLM_MODEL") or os.environ.get("OCTOPUS_LITELLM_MODEL") or cfg["model"]
    else:
        model = args.model or os.environ.get("OPENAI_COMPAT_MODEL") or cfg["model"]
    if not model:
        if args.provider == "atlascloud":
            model_hint = "ATLASCLOUD_MODEL, OCTOPUS_ATLASCLOUD_MODEL, or --model"
        elif args.provider == "cheaperinference":
            model_hint = "CHEAPER_INFERENCE_MODEL, OCTOPUS_CHEAPERINFERENCE_MODEL, or --model"
        elif args.provider == "uberllm":
            model_hint = "UBERLLM_MODEL, OCTOPUS_UBERLLM_MODEL, or --model"
        elif args.provider == "xindu":
            model_hint = "XINDU_MODEL, OCTOPUS_XINDU_MODEL, or --model"
        elif args.provider == "api-route":
            model_hint = "API_ROUTE_MODEL, OCTOPUS_API_ROUTE_MODEL, or --model"
        elif args.provider == "litellm":
            model_hint = "LITELLM_MODEL, OCTOPUS_LITELLM_MODEL, or --model"
        else:
            model_hint = "OPENAI_COMPAT_MODEL or --model"
        print(f"ERROR: missing {model_hint}", file=sys.stderr); return 2
    try:
        validate_chat_model(model, args.reasoning_effort, args.tool_policy)
    except ValueError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 2
    if not base_url:
        print("ERROR: missing OPENAI_COMPAT_BASE_URL or --base-url", file=sys.stderr); return 2
    if custom is None and args.provider == "litellm":
        base_url = litellm_base_url(base_url)
    key = os.environ.get(key_env)
    if not key or not key.strip():
        print(f"ERROR: missing {key_env}", file=sys.stderr); return 2
    _SCRUB_ENV_KEYS.clear()
    _SCRUB_ENV_KEYS.add(key_env)
    max_tokens = env_int("OPENAI_COMPAT_MAX_TOKENS", 0, 0)
    request_timeout = env_float("OPENAI_COMPAT_REQUEST_TIMEOUT", 60.0)
    max_retries = env_int("OPENAI_COMPAT_MAX_RETRIES", 3, 1)
    cwd = Path(args.cwd).resolve(); prompt = args.prompt if args.prompt is not None else sys.stdin.read()
    messages = [
        {"role":"system","content":"You are a coding agent. Use tools when needed. For implementation tasks, edit files, call git_diff before final, and do not stop after only reading files. Final answer must be visible text. If a verification command fails because a local dependency or tool is missing, stop retrying that same command, call git_diff if not already done, and give a final answer that reports the blocker and the worktree changes."},
        {"role":"user","content":prompt},
    ]
    print(f"provider={args.provider} base_url={base_url} model={model} cwd={cwd}", file=sys.stderr)
    requested_reasoning = args.reasoning_effort if args.reasoning_effort is not None else "omitted"
    effective_reasoning = normalize_reasoning_effort(args.reasoning_effort)
    effective_label = effective_reasoning if effective_reasoning is not None else "provider_default"
    print(f"chat_reasoning requested={requested_reasoning} effective={effective_label} policy={args.reasoning_policy}", file=sys.stderr)
    turn = 0
    while True:
        turn += 1
        try:
            d = api_call(base_url, key, model, cfg.get("headers", {}), messages, max_tokens=max_tokens, request_timeout=request_timeout, max_retries=max_retries, reasoning_effort=effective_reasoning, reasoning_policy=args.reasoning_policy, tool_policy=args.tool_policy)
            ch = d["choices"][0]
            msg = ch["message"]
            calls = msg.get("tool_calls") or []
            # Finish parsing the batch before any tool can change the worktree.
            arguments = [parse_args(tc["function"]) for tc in calls]
        except (ValueError, RuntimeError) as error:
            print(f"ERROR: {error}", file=sys.stderr)
            return 2
        finish = ch.get("finish_reason")
        raw_content = msg.get("content")
        if isinstance(raw_content, str):
            content = raw_content
        elif raw_content is None:
            content = ""
        else:
            content = json.dumps(raw_content, ensure_ascii=False)
        print(f"turn={turn} finish={finish} content_len={len(content)} tool_calls={len(calls)}", file=sys.stderr)
        if calls:
            if args.tool_policy == "none":
                print("ERROR: provider returned tool calls while tool policy is none", file=sys.stderr)
                return 1
            messages.append({"role":"assistant", "content": content, "tool_calls": calls})
            for tc, tool_args in zip(calls, arguments):
                fn = tc["function"]["name"]
                out = tool_exec(cwd, fn, tool_args)
                print(f"tool {fn} -> {len(out)} chars", file=sys.stderr)
                messages.append({"role":"tool", "tool_call_id": tc.get("id"), "name": fn, "content": out})
            continue
        if content.strip():
            print(content); return 0
        messages.append({"role":"user","content":"Your previous assistant message was empty. Provide a visible final answer, or continue with tools if work remains."})

if __name__ == "__main__":
    raise SystemExit(main())
