#!/usr/bin/env bash
# lib/preflight.sh — Preflight checks and provider detection
# Extracted from orchestrate.sh (v9.7.x decomposition)
# shellcheck source=/dev/null
_preflight_registry_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_preflight_registry_dir}/provider-registry.sh" 2>/dev/null || true

for _preflight_dependency in provider-allowlist auth provider-routing atlascloud cheaperinference uberllm aiapi-network api-route litellm qwen openai-compatible grok kimi copilot quota-watcher events; do
    # shellcheck source=/dev/null
    source "${_preflight_registry_dir}/${_preflight_dependency}.sh" 2>/dev/null || true
done

if ! declare -f _is_cursor_agent_binary >/dev/null 2>&1; then
    _preflight_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    source "${_preflight_lib_dir}/cursor-agent.sh" 2>/dev/null || true
fi

# Bootstrap utilities must not change identity when a probe enters the project.
_octo_preflight_system_tool() {
    local candidate directory root current home remaining entry reader="" target hops
    case "$1" in env|bash|date) ;; *) return 1 ;; esac
    for candidate in "/usr/bin/$1" "/bin/$1"; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    # Bootstrap link inspection uses a known host utility, never a project PATH.
    for directory in /usr/bin /bin /run/current-system/sw/bin /nix/var/nix/profiles/default/bin; do
        if [[ -x "$directory/readlink" ]]; then reader="$directory/readlink"; break; fi
    done
    # Resolve PATH tools before testing the project boundary. If link inspection
    # is unavailable, regular external executables remain usable.
    current="$(pwd -P)" || return 1
    home="$(cd "${HOME:-/}" 2>/dev/null && pwd -P)" || return 1
    [[ "$current" != "$home" ]] || current=""
    remaining="${PATH:-}"
    while [[ -n "$remaining" ]]; do
        entry="${remaining%%:*}"
        if [[ "$remaining" == *:* ]]; then remaining="${remaining#*:}"; else remaining=""; fi
        [[ "$entry" == /* ]] || continue
        directory="$(cd "$entry" 2>/dev/null && pwd -P)" || continue
        candidate="$directory/$1"
        for ((hops=0; hops<16; hops++)); do
            directory="$(cd "${candidate%/*}" 2>/dev/null && pwd -P)" || break
            candidate="$directory/${candidate##*/}"
            [[ -L "$candidate" ]] || break
            [[ -n "$reader" ]] || break
            target="$("$reader" "$candidate")" || break
            if [[ "$target" == /* ]]; then candidate="$target"; else candidate="$directory/$target"; fi
        done
        directory="$(cd "${candidate%/*}" 2>/dev/null && pwd -P)" || continue
        candidate="$directory/${candidate##*/}"
        [[ -f "$candidate" && -x "$candidate" && ! -L "$candidate" ]] || continue
        for root in "${PROJECT_ROOT:-}" "$current"; do
            [[ -n "$root" ]] || continue
            root="$(cd "$root" 2>/dev/null && pwd -P)" || return 1
            case "$candidate" in "$root"|"${root%/}/"*) candidate=""; break ;; esac
        done
        [[ -n "$candidate" ]] || continue
        printf '%s\n' "$candidate"
        return 0
    done
    return 1
}

# The council roster a session has pinned, if any. A Codex-led session sets
# OCTOPUS_COUNCIL_DEFAULT_PROVIDERS=claude,agy because Codex is the lead, not a
# seat, so preflight must check exactly those seats rather than every
# detectable provider (sail-cruisey #2901). Prints canonical provider ids, one
# per line, without duplicates; nothing when unset or "auto". Returns 2 when
# the list is not a valid council roster.
octo_preflight_roster() {
    local raw="${OCTOPUS_COUNCIL_DEFAULT_PROVIDERS:-}" seat provider seen=" "
    [[ -n "$raw" && "$raw" != auto ]] || return 0
    if ! declare -f octo_validate_provider_policy_list >/dev/null 2>&1; then
        source "${_preflight_registry_dir}/provider-policy.sh" 2>/dev/null || return 2
    fi
    octo_validate_provider_policy_list "$raw" council OCTOPUS_COUNCIL_DEFAULT_PROVIDERS >/dev/null 2>&1 || return 2
    for seat in ${raw//,/ }; do
        provider="$(octo_provider_canonical "${seat%%:*}" 2>/dev/null)" || return 2
        [[ -n "$provider" ]] || return 2
        [[ "$seen" == *" $provider "* ]] && continue
        seen="${seen}${provider} "
        printf '%s\n' "$provider"
    done
    # A separator-only policy can validate without yielding a council seat.
    [[ "$seen" != " " ]] || return 2
}

# A fixed internal panel is separate from the user's council policy.
octo_preflight_panel() {
    local raw="${1:-${OCTOPUS_PREFLIGHT_PROVIDERS:-}}" seat provider seen=" "
    [[ -n "$raw" ]] || return 2
    case "$raw" in *,|,*|*,,*|*[!a-zA-Z0-9,_-]*) echo "ERROR: invalid preflight panel" >&2; return 2 ;; esac
    for seat in ${raw//,/ }; do
        provider="$(octo_provider_canonical "$seat")" || { echo "ERROR: unknown required preflight provider: $seat" >&2; return 2; }
        if [[ -z "$provider" ]] || ! octo_provider_has_capability "$provider" detect; then
            echo "ERROR: unsupported required preflight provider: $seat" >&2
            return 2
        fi
        [[ "$seen" == *" $provider "* ]] && continue
        seen="${seen}${provider} "
        printf '%s\n' "$provider"
    done
}

# NUL fields preserve empty strings and embedded/trailing newlines on Bash 3.2.
# Null follows the legacy scalar helper's empty-string convention.
_octo_readiness_json_fields() {
    local json="$1" jq_bin; shift
    jq_bin="$(type -P jq 2>/dev/null || true)"
    if [[ -n "$jq_bin" ]]; then
        printf '%s' "$json" | "$jq_bin" -j --args '. as $o | $ARGS.positional[] | . as $k | ($o[$k] // ""), "\u0000"' -- "$@"
    else
        OCTO_READINESS_JSON="$json" python3 - "$@" <<'PYFIELDS'
import json, os, sys
row = json.loads(os.environ["OCTO_READINESS_JSON"])
for field in sys.argv[1:]:
    value = row.get(field)
    sys.stdout.write(("" if value is None or value is False else str(value)) + "\0")
PYFIELDS
    fi
}

# True when no roster is pinned, or the provider is on it.
octo_preflight_in_roster() {
    local roster
    roster="$(octo_preflight_roster)" || return 0
    [[ -z "$roster" ]] || grep -qxF "$1" <<< "$roster"
}

# A valid council seat the registry gives no detect capability (openai-tools:
# an API-configured runtime with no local CLI) cannot be checked by preflight;
# readiness reports it not-detectable on every run. Preflight lists it as not
# checked instead of failing the roster on it; the council checks it when it
# dispatches.
octo_preflight_seat_checkable() {
    octo_provider_has_capability "$1" detect 2>/dev/null
}

# The sandbox this process runs in, if any. Codex sets CODEX_SANDBOX for its
# workspace-write and read-only sandboxes; Claude Code's Bash sandbox sets
# SANDBOX_RUNTIME.
octo_preflight_sandbox() {
    if [[ -n "${CODEX_SANDBOX:-}" ]]; then
        printf 'Codex sandbox (CODEX_SANDBOX=%s)\n' "$CODEX_SANDBOX"
    elif [[ -n "${SANDBOX_RUNTIME:-}" ]]; then
        printf 'Claude Code sandbox (SANDBOX_RUNTIME)\n'
    fi
}

# A provider that needs a keychain login, the network or files outside the
# workspace can fail inside a sandbox and work outside it (the claude seat
# reported missing auth inside Codex's workspace-write sandbox). Says so, with
# the remedy, instead of leaving the failure to read as missing auth.
octo_preflight_sandbox_note() {
    local sandbox
    sandbox="$(octo_preflight_sandbox)"
    [[ -n "$sandbox" ]] || return 0
    printf 'Note: preflight ran inside the %s. A provider that needs a keychain login, the network or files outside the workspace can fail here and work outside it. Re-run orchestrate.sh preflight outside the sandbox before treating it as missing or unauthenticated.\n' "$sandbox"
}

_preflight_agy_configured_model() {
    local model="${OCTOPUS_AGY_MODEL:-}"
    local config_file="${HOME}/.claude-octopus/config/providers.json"
    if [[ -z "$model" && -f "$config_file" ]] && command -v jq >/dev/null 2>&1; then
        model=$(jq -r '.providers.agy.default // empty' "$config_file" 2>/dev/null || true)
    fi
    printf '%s\n' "${model:-default}"
}

_preflight_env_value() {
    local env_text="$1" wanted="$2" key value
    while IFS='=' read -r key value; do
        if [[ "$key" == "$wanted" ]]; then
            printf '%s\n' "$value"
            return 0
        fi
    done <<< "$env_text"
    return 1
}

_preflight_agy_model_status() {
    local model
    model="$(_preflight_agy_configured_model)"
    if ! declare -f validate_agy_model_name >/dev/null 2>&1; then
        printf '%s\n' "unchecked"
        return 0
    fi
    if validate_agy_model_name "$model" >/dev/null 2>&1; then
        printf '%s\n' "ok"
    else
        printf '%s\n' "model-invalid"
    fi
}

_octo_provider_readiness_emit() {
    local provider="$1" status="$2" reason_code="$3" check_kind="$4"
    local checked_at="$5" duration_ms="$6" remediation="$7"

    if command -v jq >/dev/null 2>&1; then
        jq -cn \
            --arg provider "$provider" \
            --arg status "$status" \
            --arg reason_code "$reason_code" \
            --arg check_kind "$check_kind" \
            --arg checked_at "$checked_at" \
            --argjson duration_ms "$duration_ms" \
            --arg remediation "$remediation" \
            '{provider:$provider,status:$status,reason_code:$reason_code,
              check_kind:$check_kind,checked_at:$checked_at,
              duration_ms:$duration_ms,remediation:$remediation}'
        return
    fi

    OCTO_READINESS_PROVIDER="$provider" \
    OCTO_READINESS_STATUS="$status" \
    OCTO_READINESS_REASON="$reason_code" \
    OCTO_READINESS_KIND="$check_kind" \
    OCTO_READINESS_CHECKED_AT="$checked_at" \
    OCTO_READINESS_DURATION_MS="$duration_ms" \
    OCTO_READINESS_REMEDIATION="$remediation" \
        python3 - <<'PY'
import json
import os

print(json.dumps({
    "provider": os.environ["OCTO_READINESS_PROVIDER"],
    "status": os.environ["OCTO_READINESS_STATUS"],
    "reason_code": os.environ["OCTO_READINESS_REASON"],
    "check_kind": os.environ["OCTO_READINESS_KIND"],
    "checked_at": os.environ["OCTO_READINESS_CHECKED_AT"],
    "duration_ms": int(os.environ["OCTO_READINESS_DURATION_MS"]),
    "remediation": os.environ["OCTO_READINESS_REMEDIATION"],
}, separators=(",", ":")))
PY
}

_octo_provider_static_readiness() {
    local provider="$1" status="missing" reason_code="not-installed" remediation=""
    local command_name=""

    if declare -f octo_provider_allowed >/dev/null 2>&1 && ! octo_provider_allowed "$provider"; then
        printf '%s|%s|%s\n' "missing" "disabled" "Enable $provider in the provider allowlist."
        return
    fi

    # Shell/profile fallback is local configuration metadata, not a live probe.
    # Resolve only the credential used by the provider currently being checked.
    if declare -f resolve_provider_env >/dev/null 2>&1; then
        case "$provider" in
            commandcode) [[ -n "${COMMAND_CODE_API_KEY:-}" ]] || resolve_provider_env COMMAND_CODE_API_KEY 2>/dev/null || true ;;
            orcarouter) [[ -n "${ORCAROUTER_API_KEY:-}" ]] || resolve_provider_env ORCAROUTER_API_KEY 2>/dev/null || true ;;
            atlascloud) [[ -n "${ATLASCLOUD_API_KEY:-}" ]] || resolve_provider_env ATLASCLOUD_API_KEY 2>/dev/null || true ;;
            cheaperinference) [[ -n "${CHEAPER_INFERENCE_API_KEY:-}" ]] || resolve_provider_env CHEAPER_INFERENCE_API_KEY 2>/dev/null || true ;;
            uberllm) [[ -n "${UBERLLM_API_KEY:-}" ]] || resolve_provider_env UBERLLM_API_KEY 2>/dev/null || true ;;
            aiapi-network) [[ -n "${AIAPI_NETWORK_API_KEY:-}" ]] || resolve_provider_env AIAPI_NETWORK_API_KEY 2>/dev/null || true ;;
            api-route) [[ -n "${API_ROUTE_API_KEY:-}" ]] || resolve_provider_env API_ROUTE_API_KEY 2>/dev/null || true ;;
            litellm) [[ -n "${LITELLM_API_KEY:-}" ]] || resolve_provider_env LITELLM_API_KEY 2>/dev/null || true ;;
            grok) [[ -n "${XAI_API_KEY:-}" ]] || resolve_provider_env XAI_API_KEY 2>/dev/null || true ;;
            vibe) [[ -n "${MISTRAL_API_KEY:-}" ]] || resolve_provider_env MISTRAL_API_KEY 2>/dev/null || true ;;
        esac
    fi

    case "$provider" in
        codex)
            remediation="Install Codex, then run: codex login"
            if command -v codex >/dev/null 2>&1; then
                if [[ -f "${HOME}/.codex/auth.json" ]] || _octo_value_has_nonwhitespace "${OPENAI_API_KEY:-}"; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"; remediation="Run: codex login, or set OPENAI_API_KEY."
                fi
            fi
            ;;
        commandcode)
            command_name="${OCTOPUS_COMMANDCODE_BIN:-}"
            if [[ -z "$command_name" ]]; then
                command -v command-code >/dev/null 2>&1 && command_name="command-code"
                [[ -z "$command_name" ]] && command -v cmd >/dev/null 2>&1 && command_name="cmd"
            fi
            remediation="Install Command Code and configure its API key or CLI session."
            if [[ -n "$command_name" ]] && { [[ -x "$command_name" ]] || command -v "$command_name" >/dev/null 2>&1; }; then
                if _octo_value_has_nonwhitespace "${COMMAND_CODE_API_KEY:-}"; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="live-check-required"; remediation="Run a live preflight to verify the Command Code CLI session."
                fi
            fi
            ;;
        claude)
            remediation="Install Claude Code."
            if command -v claude >/dev/null 2>&1; then
                status="available"; reason_code="ready"; remediation=""
            fi
            ;;
        anthropic-api)
            remediation="Install Python 3 and supply ANTHROPIC_API_KEY explicitly."
            if command -v python3 >/dev/null 2>&1; then
                if _octo_value_has_nonwhitespace "${ANTHROPIC_API_KEY:-}"; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"
                fi
            fi
            ;;
        claude-sdk)
            remediation="Install claude-agent or Claude Code, then set CLAUDE_SDK_API_KEY."
            if command -v claude-agent >/dev/null 2>&1 || command -v claude >/dev/null 2>&1; then
                if _octo_value_has_nonwhitespace "${CLAUDE_SDK_API_KEY:-}"; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"; remediation="Set CLAUDE_SDK_API_KEY."
                fi
            fi
            ;;
        agy)
            remediation="Install Antigravity CLI, then launch plain agy to sign in."
            if command -v agy >/dev/null 2>&1; then
                status="available"; reason_code="ready"; remediation=""
            fi
            ;;
        perplexity)
            remediation="Set PERPLEXITY_API_KEY."
            if _octo_value_has_nonwhitespace "${PERPLEXITY_API_KEY:-}"; then
                status="available"; reason_code="ready"; remediation=""
            fi
            ;;
        openrouter)
            remediation="Set OPENROUTER_API_KEY."
            if _octo_value_has_nonwhitespace "${OPENROUTER_API_KEY:-}"; then
                status="available"; reason_code="ready"; remediation=""
            fi
            ;;
        orcarouter)
            remediation="Set ORCAROUTER_API_KEY."
            if declare -f octo_api_key_provider_is_available >/dev/null 2>&1 &&
               octo_api_key_provider_is_available orcarouter ORCAROUTER_API_KEY; then
                status="available"; reason_code="ready"; remediation=""
            elif _octo_value_has_nonwhitespace "${ORCAROUTER_API_KEY:-}"; then
                status="missing"; reason_code="disabled"; remediation="Enable OrcaRouter in provider configuration."
            fi
            ;;
        atlascloud)
            remediation="Set ATLASCLOUD_API_KEY and ATLASCLOUD_MODEL."
            if _octo_value_has_nonwhitespace "${ATLASCLOUD_API_KEY:-}"; then
                if octo_atlascloud_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set ATLASCLOUD_MODEL or OCTOPUS_ATLASCLOUD_MODEL."
                fi
            fi
            ;;
        cheaperinference)
            remediation="Set CHEAPER_INFERENCE_API_KEY and CHEAPER_INFERENCE_MODEL."
            if _octo_value_has_nonwhitespace "${CHEAPER_INFERENCE_API_KEY:-}"; then
                if octo_cheaperinference_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set CHEAPER_INFERENCE_MODEL, OCTOPUS_CHEAPERINFERENCE_MODEL, or providers.json cheaperinference.default."
                fi
            fi
            ;;
        uberllm)
            remediation="Set UBERLLM_API_KEY and UBERLLM_MODEL."
            if _octo_value_has_nonwhitespace "${UBERLLM_API_KEY:-}"; then
                if octo_uberllm_effective_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set UBERLLM_MODEL, OCTOPUS_UBERLLM_MODEL, or providers.json uberllm.default."
                fi
            fi
            ;;
        aiapi-network)
            remediation="Install Python 3 and set AIAPI_NETWORK_API_KEY and AIAPI_NETWORK_MODEL."
            if command -v python3 >/dev/null 2>&1 &&
               _octo_value_has_nonwhitespace "${AIAPI_NETWORK_API_KEY:-}"; then
                if octo_aiapi_network_effective_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set AIAPI_NETWORK_MODEL, OCTOPUS_AIAPI_NETWORK_MODEL, or providers.json aiapi-network.default."
                fi
            fi
            ;;
        api-route)
            remediation="Set API_ROUTE_API_KEY and API_ROUTE_MODEL."
            if _octo_value_has_nonwhitespace "${API_ROUTE_API_KEY:-}"; then
                if octo_api_route_effective_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set API_ROUTE_MODEL, OCTOPUS_API_ROUTE_MODEL, or providers.json api-route.default."
                fi
            fi
            ;;
        litellm)
            remediation="Set LITELLM_API_KEY, LITELLM_MODEL, and LITELLM_BASE_URL."
            if _octo_value_has_nonwhitespace "${LITELLM_API_KEY:-}"; then
                if ! octo_litellm_base_url >/dev/null; then
                    status="degraded"; reason_code="config-invalid"; remediation="Export LITELLM_BASE_URL using HTTPS, or HTTP on localhost or 127.0.0.1, without credentials."
                elif octo_litellm_effective_model >/dev/null; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="model-missing"; remediation="Set LITELLM_MODEL, OCTOPUS_LITELLM_MODEL, or providers.json litellm.default."
                fi
            fi
            ;;
        openai-compatible)
            remediation="Set OPENAI_COMPAT_BASE_URL and an API key."
            if declare -f openai_compatible_is_available >/dev/null 2>&1 && openai_compatible_is_available; then
                status="available"; reason_code="ready"; remediation=""
            elif _octo_value_has_nonwhitespace "${OPENAI_COMPAT_BASE_URL:-}" ||
                 _octo_value_has_nonwhitespace "${OPENAI_COMPAT_API_KEY:-}"; then
                status="degraded"; reason_code="config-incomplete"
            fi
            ;;
        cursor-agent)
            remediation="Install Cursor Agent, then run: agent login"
            if declare -f _is_cursor_agent_binary >/dev/null 2>&1 && _is_cursor_agent_binary; then
                if _octo_value_has_nonwhitespace "${CURSOR_API_KEY:-}" ||
                   { declare -f cursor_agent_session_authenticated >/dev/null 2>&1 && cursor_agent_session_authenticated; }; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"; remediation="Run: agent login, or set CURSOR_API_KEY."
                fi
            fi
            ;;
        grok)
            remediation="Install Grok CLI, then run: grok login"
            if command -v grok >/dev/null 2>&1; then
                if _octo_value_has_nonwhitespace "${XAI_API_KEY:-}" || [[ -f "${HOME}/.grok/auth.json" ]]; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"; remediation="Run: grok login, or set XAI_API_KEY."
                fi
            fi
            ;;
        kimi)
            remediation="Install Kimi Code, run kimi, then enter /login."
            if command -v kimi >/dev/null 2>&1; then
                local kimi_config_path
                kimi_config_path="$(kimi_config_file 2>/dev/null || printf '%s' "${KIMI_CODE_HOME:-${HOME}/.kimi-code}/config.toml")"
                if declare -f kimi_configured_credential_method >/dev/null 2>&1 && \
                   kimi_configured_credential_method >/dev/null 2>&1; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"
                    case "$(kimi_credential_issue 2>/dev/null || true)" in
                        model-missing)
                            reason_code="model-missing"
                            remediation="Run kimi and enter /login, or configure default_model and its model/provider mapping in ${kimi_config_path}. OCTOPUS_KIMI_MODEL cannot create a missing Kimi model alias."
                            ;;
                        keyring-migration-required)
                            reason_code="auth-migration-required"
                            remediation="Kimi Code cannot use the legacy keyring session. Run kimi with the same KIMI_CODE_HOME and enter /login again."
                            ;;
                        vertex-adc-unsupported)
                            reason_code="auth-unsupported"
                            remediation="Vertex ADC is not supported through the Octopus Kimi integration. Configure VERTEXAI_API_KEY or GOOGLE_API_KEY in the selected provider's env table in ${kimi_config_path}."
                            ;;
                        config-invalid)
                            reason_code="config-invalid"
                            remediation="Repair ${kimi_config_path}; Kimi requires valid TOML with a complete default model and selected provider mapping."
                            ;;
                        validator-unavailable)
                            reason_code="config-validator-unavailable"
                            remediation="Reinstall or update Kimi Code so its built-in config validator is available, then retry."
                            ;;
                        oauth-invalid)
                            reason_code="auth-invalid"
                            remediation="The OAuth session referenced by ${kimi_config_path} is missing or malformed. Run kimi and enter /login again."
                            ;;
                        *)
                            reason_code="auth-missing"
                            remediation="Run kimi and enter /login, or configure credentials on the selected provider in ${kimi_config_path}. Shell-only API keys are not read automatically."
                            ;;
                    esac
                fi
            fi
            ;;
        qwen)
            remediation="Install Qwen, then set QWEN_API_KEY or configure Coding-Plan."
            if command -v qwen >/dev/null 2>&1; then
                if declare -f qwen_is_usable >/dev/null 2>&1 && qwen_is_usable; then
                    status="available"; reason_code="ready"; remediation=""
                elif [[ "$(qwen_auth_method 2>/dev/null || true)" == "oauth-expired" ]]; then
                    status="degraded"; reason_code="auth-expired"; remediation="Set QWEN_API_KEY or configure Coding-Plan; the retired free OAuth token cannot refresh."
                else
                    status="degraded"; reason_code="auth-missing"
                fi
            fi
            ;;
        ollama)
            remediation="Install Ollama and run: ollama serve"
            if command -v ollama >/dev/null 2>&1; then
                status="degraded"; reason_code="live-check-required"; remediation="Run an explicit live preflight to verify the local Ollama server."
            fi
            ;;
        copilot)
            remediation="Install Copilot CLI, then run: copilot login"
            if command -v copilot >/dev/null 2>&1; then
                if _octo_value_has_nonwhitespace "${COPILOT_GITHUB_TOKEN:-${GH_TOKEN:-${GITHUB_TOKEN:-}}}" ||
                   [[ -f "${HOME}/.copilot/config.json" ]]; then
                    status="available"; reason_code="ready"; remediation=""
                else
                    status="degraded"; reason_code="auth-missing"
                fi
            fi
            ;;
        vibe)
            remediation="Install Vibe, then run: vibe --setup"
            if command -v vibe >/dev/null 2>&1; then
                if _octo_value_has_nonwhitespace "${MISTRAL_API_KEY:-}" ||
                   _octo_assignment_has_nonempty_value "${HOME}/.vibe/.env" "MISTRAL_API_KEY" ||
                   _octo_assignment_has_nonempty_value "${HOME}/.vibe/config.toml" "api_key" ||
                   _octo_vibe_keyring_has_key "${_octo_vibe_check_context:-selected}"; then
                    status="available"; reason_code="ready"; remediation=""
                elif [[ "${_octo_vibe_check_context:-selected}" != selected ]]; then
                    status="degraded"; reason_code="live-check-required"
                    remediation="Run /octo:setup and select Vibe to inspect the OS keyring, or set MISTRAL_API_KEY."
                else
                    status="degraded"; reason_code="auth-missing"
                fi
            fi
            ;;
        opencode)
            remediation="Install OpenCode, then run: opencode auth login"
            if (cd -- "${2:-$PWD}" && command -v opencode >/dev/null 2>&1); then
                if [[ -f "${XDG_DATA_HOME:-${HOME}/.local/share}/opencode/auth.json" ]] ||
                   _octo_opencode_environment_auth_present; then
                    status="available"; reason_code="ready"; remediation=""
                elif _octo_opencode_auth_store_present; then
                    status="degraded"; reason_code="live-check-required"
                    remediation="OpenCode login storage detected; run an explicit live readiness check to confirm a saved login."
                else
                    status="degraded"; reason_code="auth-missing"
                fi
            fi
            ;;
        *)
            status="missing"; reason_code="unsupported"; remediation="Provider readiness is not registered."
            ;;
    esac

    # OpenCode can confirm SQLite or environment logins only in live mode.
    # Pending authentication must not bypass an existing run/quota exclusion.
    if [[ "$status" == available || ( "$provider" == opencode && "$status" == degraded ) ]] &&
       declare -f octo_quota_failed_this_run >/dev/null 2>&1 &&
       octo_quota_failed_this_run "$provider"; then
        # An inconclusive smoke failure in this run: excluded for now, not cached.
        status="degraded"
        reason_code="health-failed"
        remediation="Failed this run's smoke test (not cached); excluded for the rest of this run."
    elif [[ "$status" == available || ( "$provider" == opencode && "$status" == degraded ) ]] &&
         declare -f octo_quota_is_dead >/dev/null 2>&1 && octo_quota_is_dead "$provider"; then
        status="degraded"
        reason_code="quota"
        remediation="Wait for the provider quota window to reset or choose another provider."
        # The mark is cached from an earlier quota or auth failure; say so, so a
        # lead does not report it as a live quota error.
        local _quota_marked_at _quota_marked_time=""
        if declare -f octo_quota_dead_marked_at >/dev/null 2>&1; then
            _quota_marked_at="$(octo_quota_dead_marked_at "$provider" 2>/dev/null)" || _quota_marked_at=""
            if [[ "$_quota_marked_at" =~ ^[0-9]+$ ]]; then
                _quota_marked_time="$(date -r "$_quota_marked_at" +%H:%M 2>/dev/null ||
                    date -d "@$_quota_marked_at" +%H:%M 2>/dev/null)" || _quota_marked_time=""
            fi
            remediation="Quota or auth failure (cached${_quota_marked_time:+ ${_quota_marked_time}}, not re-checked). A passing smoke test clears it; otherwise wait for the provider quota window to reset or choose another provider."
        fi
    fi

    printf '%s|%s|%s\n' "$status" "$reason_code" "$remediation"
}

octo_provider_readiness_result() {
    local requested="${1:-}" check_kind="${2:-static}" provider=""
    local auth_mode health_handler detect_handler static_state status reason_code remediation
    local checked_at started_at finished_at duration_ms=0 live_timeout live_rc=0
    local readiness_date readiness_env readiness_bash readiness_workdir="$PWD"
    readiness_date="$(_octo_preflight_system_tool date)" || return 1
    readiness_env="$(_octo_preflight_system_tool env)" || return 1
    readiness_bash="$(_octo_preflight_system_tool bash)" || return 1

    provider="$(octo_provider_canonical "$requested" 2>/dev/null || true)"
    if [[ -z "$provider" ]]; then
        _octo_provider_readiness_emit "${requested:-unknown}" "missing" "unsupported" "$check_kind" \
            "$("$readiness_date" -u '+%Y-%m-%dT%H:%M:%SZ')" 0 "Use a provider registered in Provider Registry 2.0."
        return 0
    fi
    case "$check_kind" in static|live) ;; *) check_kind="static" ;; esac
    if [[ "$provider" == opencode ]]; then
        readiness_workdir="${3:-${PROJECT_ROOT:-$PWD}}"
        [[ -d "$readiness_workdir" ]] || readiness_workdir="$PWD"
        readiness_workdir="$(cd -- "$readiness_workdir" && pwd -P)" || return 1
    fi

    # These lookups are the authority for readiness participation and live-probe routing.
    auth_mode="$(octo_provider_auth_mode "$provider" 2>/dev/null || printf 'none')"
    health_handler="$(octo_provider_health_handler "$provider" 2>/dev/null || printf 'none')"
    detect_handler="$(octo_provider_detect_handler "$provider" 2>/dev/null || printf 'none')"
    checked_at="$("$readiness_date" -u '+%Y-%m-%dT%H:%M:%SZ')"
    started_at="$("$readiness_date" +%s)"

    if [[ "$detect_handler" == "none" ]] || ! octo_provider_has_capability "$provider" detect; then
        status="missing"; reason_code="not-detectable"; remediation="This provider is not exposed by provider detection."
    else
        static_state="$(_octo_provider_static_readiness "$provider" "$readiness_workdir")"
        IFS='|' read -r status reason_code remediation <<EOF
$static_state
EOF
    fi

    if [[ "$check_kind" == "live" && "$health_handler" != "none" ]] &&
       { [[ "$status" == "available" ]] || [[ "$reason_code" == "live-check-required" ]] ||
         { [[ "$provider" == opencode && "$reason_code" == auth-missing ]]; }; } &&
       ! [[ "$provider" == vibe && "$reason_code" == live-check-required &&
            "${_octo_vibe_check_context:-selected}" != selected ]]; then
        # Live mode is explicit. Execute the registry-selected health handler in
        # a fresh bounded shell so a provider CLI cannot stall setup or Doctor.
        source "${_preflight_registry_dir}/providers.sh" 2>/dev/null || true
        # OpenCode checks version and login sequentially, each within three
        # seconds. Include shell startup while preserving an explicit deadline.
        local default_live_timeout=5
        [[ "$provider" != opencode ]] || default_live_timeout=8
        live_timeout="${OCTOPUS_PROVIDER_LIVE_TIMEOUT:-$default_live_timeout}"
        case "$live_timeout" in ''|*[!0-9]*) live_timeout="$default_live_timeout" ;; esac
        (( live_timeout > 30 )) && live_timeout=30
        (( live_timeout < 1 )) && live_timeout=1
        if declare -f _octo_run_bare_probe_with_timeout >/dev/null 2>&1; then
            local -a health_probe_flags=()
            # Only the registered AI API health handler needs this credential.
            [[ "$provider" != aiapi-network ]] || health_probe_flags+=(--aiapi-health-check)
            _octo_run_bare_probe_with_timeout "$live_timeout" "$live_timeout" 0 \
                ${health_probe_flags[@]+"${health_probe_flags[@]}"} \
                "$readiness_env" -u BASH_ENV "_octo_vibe_check_context=${_octo_vibe_check_context:-selected}" \
                "$readiness_bash" -c '
                    source "$1" 2>/dev/null || exit 125
                    if [[ "$3" == opencode ]]; then
                        # Load bootstrap dependencies before changing relative PATH meaning.
                        source "${1%/*}/pid-ledger.sh" 2>/dev/null || exit 125
                        if [[ "${OCTOPUS_TANGLE_EXECUTION_BOUNDARY:-false}" == true ||
                              "${OCTOPUS_TANGLE_WRITE_SCOPE_MODE:-strict}" == adaptive ]]; then
                            source "${1%/*}/spawn.sh" 2>/dev/null || exit 125
                        fi
                        cd -- "$4" || exit 125
                        export PROJECT_ROOT="$PWD"
                    fi
                    "$2" "$3"
                ' _ "${_preflight_registry_dir}/providers.sh" "$health_handler" "$provider" "$readiness_workdir" \
                >/dev/null || live_rc=$?
        else
            live_rc=125
        fi
        if [[ "$live_rc" -eq 0 ]]; then
            status="available"
            reason_code="ready"
            remediation=""
            case "$provider" in
                perplexity|openrouter|orcarouter|litellm)
                    _octo_run_bare_probe_with_timeout "$live_timeout" "$live_timeout" 0 \
                        "$readiness_env" -u BASH_ENV "$readiness_bash" -c 'source "$1" 2>/dev/null; octo_provider_probe "$2"' _ \
                        "${_preflight_registry_dir}/quota-watcher.sh" "$provider" \
                        >/dev/null || live_rc=$?
                    if [[ "$live_rc" -eq 2 ]]; then
                        # The probe's definitive auth or configuration rejection.
                        status="degraded"
                        reason_code="auth-invalid"
                        remediation="The provider rejected the credential; check the API key and its access to the configured endpoint."
                    elif [[ "$live_rc" -ne 0 ]]; then
                        status="degraded"
                        reason_code="quota"
                        remediation="Verify the provider credential or wait for its quota window to reset."
                    fi
                    ;;
            esac
        fi
        if [[ "$live_rc" -ne 0 && "$reason_code" != "quota" && "$reason_code" != "auth-invalid" ]]; then
            status="degraded"
            reason_code="health-failed"
            if [[ "$provider" == opencode ]]; then
                if [[ "$live_rc" -eq 125 ]]; then
                    reason_code="execution-refused"
                    remediation="Inspect the OpenCode admission diagnostic. Use an installed executable and configuration outside the project; OpenCode 2.x bounded Tangle remains unavailable."
                else
                    remediation="Run: opencode auth login, or set a supported provider environment credential, then retry the live preflight."
                fi
            else
                remediation="Run the provider's authentication or service check, then retry the live preflight."
            fi
        fi
        if [[ "$live_rc" -ne 0 ]]; then
            printf 'provider live check failed: %s (exit %s)\n' "$provider" "$live_rc" >&2
        fi
    fi

    # auth_mode is intentionally consulted even though credentials never enter output.
    : "$auth_mode"
    finished_at="$("$readiness_date" +%s)"
    duration_ms=$(( (finished_at - started_at) * 1000 ))
    _octo_provider_readiness_emit "$provider" "$status" "$reason_code" "$check_kind" \
        "$checked_at" "$duration_ms" "$remediation"
}

octo_provider_readiness_all() {
    # An optional provider list (a pinned council roster) replaces the
    # registry's detectable providers.
    local check_kind="${1:-static}" providers="${2:-}" provider result
    local _octo_vibe_check_context="${_octo_vibe_check_context:-automatic}"
    [[ -z "$providers" ]] || _octo_vibe_check_context=selected
    [[ -n "$providers" ]] || providers="$(octo_provider_ids detect)"
    for provider in $providers; do
        # Stderr already passes through; a "2> >(cat >&2)" redirect writes to
        # /dev/fd, which macOS sandboxes deny, and turned every provider into
        # check-failed there.
        result="$(octo_provider_readiness_result "$provider" "$check_kind")" || result=""
        if [[ -n "$result" ]]; then
            printf '%s\n' "$result"
        else
            _octo_provider_readiness_emit "$provider" "degraded" "check-failed" "$check_kind" \
                "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" 0 "Retry preflight and inspect stderr diagnostics."
        fi
    done
}

# Convert one shared readiness result to the legacy status text expected by callers.
octo_provider_readiness_legacy() {
    local check_kind="${1:-static}" result provider status
    printf '%s\n' "PROVIDER_CHECK_START"
    while IFS= read -r result; do
        [[ -n "$result" ]] || continue
        { IFS= read -r -d '' provider; IFS= read -r -d '' status; } < <(_octo_readiness_json_fields "$result" provider status)
        printf '%s:%s\n' "$provider" "$status"
        if declare -f octo_event_emit >/dev/null 2>&1; then
            octo_event_emit "provider.status" provider="$provider" status="$status" source="check-providers" || true
        fi
    done < <(octo_provider_readiness_all "$check_kind")
    printf '%s\n' "PROVIDER_CHECK_END"
}

# Command: detect-providers
# Output parseable provider status for Claude Code skill
cmd_detect_providers() {
    local readiness_result provider status reason_code env_name env_status
    local cache_file="${WORKSPACE_DIR}/.provider-cache"
    local version_output claude_status claude_version min_version

    echo "Detecting Claude Code version..."
    echo ""
    if declare -f check_claude_version >/dev/null 2>&1; then
        version_output="$(check_claude_version)"
    else
        version_output=$'CLAUDE_CODE_VERSION=unknown\nCLAUDE_CODE_STATUS=unknown\nCLAUDE_CODE_MINIMUM=2.1.346'
    fi
    printf '%s\n' "$version_output"
    echo ""

    claude_status="$(_preflight_env_value "$version_output" CLAUDE_CODE_STATUS 2>/dev/null || printf unknown)"
    claude_version="$(_preflight_env_value "$version_output" CLAUDE_CODE_VERSION 2>/dev/null || printf unknown)"
    min_version="$(_preflight_env_value "$version_output" CLAUDE_CODE_MINIMUM 2>/dev/null || printf 2.1.346)"

    if [[ "$claude_status" == "outdated" ]]; then
        echo "⚠️  WARNING: Claude Code is outdated!"
        echo ""
        echo "  Current version: $claude_version"
        echo "  Required version: $min_version or higher"
        echo ""
        echo "How to update:"
        echo "  npm: npm update -g @anthropic/claude-code"
        echo "  Homebrew: brew upgrade claude-code"
        echo "  Download: https://github.com/anthropics/claude-code/releases"
        echo ""
        echo "After updating, restart Claude Code."
        echo ""
    elif [[ "$claude_status" == "ok" ]]; then
        echo "✓ Claude Code version: $claude_version (meets minimum $min_version)"
        echo ""
    fi

    echo "Detecting providers from shared readiness contract..."
    echo ""
    mkdir -p "$WORKSPACE_DIR"
    {
        printf '# Auto-generated on %s\n' "$(date)"
        printf '# Generated from Provider Registry 2.0 readiness results\n\n'
        printf '%s\n\n' "$version_output"
    } > "$cache_file"
    {
        while IFS= read -r readiness_result; do
            [[ -n "$readiness_result" ]] || continue
            { IFS= read -r -d '' provider; IFS= read -r -d '' status; IFS= read -r -d '' reason_code; } < <(_octo_readiness_json_fields "$readiness_result" provider status reason_code)
            env_name="$(printf '%s' "$provider" | tr '[:lower:]-' '[:upper:]_')"
            case "$status" in
                available) env_status="ok" ;;
                degraded)
                    case "$reason_code" in
                        auth-missing|live-check-required) env_status="unauthenticated" ;;
                        *) env_status="$reason_code" ;;
                    esac
                    ;;
                *) env_status="not-installed" ;;
            esac
            printf '%s_STATUS=%s\n' "$env_name" "$env_status"
            if [[ "$provider" == "agy" ]]; then
                printf 'AGY_AUTH=%s\n' "$([[ "$status" == "available" ]] && printf cli || printf none)"
                printf 'AGY_MODEL=%s\n' "$(_preflight_agy_configured_model)"
            fi
            if [[ "$provider" == "commandcode" ]]; then
                printf 'COMMANDCODE_AUTH=%s\n' "$([[ "$status" == "available" ]] && printf api-key || printf none)"
            fi
        done < <(octo_provider_readiness_all static)
        printf '\nCACHE_TIME=%s\n' "$(date +%s)"
    } | tee -a "$cache_file"
    echo ""
    echo "Detection complete. Cache written to $cache_file"
    return 0
}

# List external providers that can both dispatch and participate in readiness
# detection. Claude host runtimes are intentionally excluded: preflight proves
# that at least one independent provider seat can execute the workflow.
_preflight_provider_candidates() {
    local provider
    for provider in $(octo_provider_ids dispatch); do
        case "$provider" in claude|claude-sdk) continue ;; esac
        octo_provider_has_capability "$provider" detect || continue
        printf '%s\n' "$provider"
    done
}

# Pre-flight dependency validation
# Performance: Uses 1-hour cache to avoid repeated CLI checks
# Supports single-provider mode with any detectable dispatch provider.
preflight_check() {
    local force_check="${1:-false}"
    local selected_provider="${2:-}"
    local check_context="${3:-static}"
    local workflow_dispatch=false
    case "$check_context" in dispatch|auto-dispatch|non-roster-dispatch) workflow_dispatch=true ;; esac
    local exact_aiapi=false
    if [[ "$workflow_dispatch" == true ]]; then
        case "$selected_provider" in
            aiapi-network:*|aiapi-network-agent:*)
                local pinned_model effective_model readiness_state readiness_status readiness_reason readiness_hint
                pinned_model="${selected_provider#*:}"
                if ! effective_model="$(octo_aiapi_network_effective_model "$pinned_model")" ||
                   [[ "$effective_model" != "$pinned_model" ]]; then
                    log ERROR "The requested AI API model is invalid or excluded by the model allowlist."
                    return 1
                fi
                # Use the selected model for readiness only. Do not seed a
                # default for later discovery or reuse a broad cache entry.
                local AIAPI_NETWORK_MODEL="$pinned_model"
                export AIAPI_NETWORK_MODEL
                readiness_state="$(_octo_provider_static_readiness aiapi-network)" || return 1
                IFS='|' read -r readiness_status readiness_reason readiness_hint <<< "$readiness_state"
                if [[ "$readiness_status" != available ]]; then
                    log ERROR "AI API seat is not ready ($readiness_reason). $readiness_hint"
                    return 1
                fi
                exact_aiapi=true
                ;;
        esac
    fi
    if [[ "$check_context" == non-roster-dispatch ]]; then
        # These workflows select their own seats. The local value also keeps
        # their broad cache separate from evidence for a pinned council roster.
        local OCTOPUS_COUNCIL_DEFAULT_PROVIDERS=""
    fi
    local preflight_env preflight_bash
    preflight_env="$(_octo_preflight_system_tool env)" || return 1
    preflight_bash="$(_octo_preflight_system_tool bash)" || return 1
    local opencode_workdir="${PROJECT_ROOT:-$PWD}"
    [[ -d "$opencode_workdir" ]] || opencode_workdir="$PWD"
    local _octo_vibe_check_context=automatic
    local selected_opencode=false
    case "${selected_provider%%:*}" in
        opencode|opencode-fast|opencode-research) selected_opencode=true ;;
    esac
    local opencode_admission="$selected_opencode"
    [[ "$check_context" != auto-dispatch ]] || _octo_opencode_research_ready=false
    # A running workflow can confirm the user's pinned roster. Inspection of
    # that same roster does not authorize login probes.
    if [[ "$workflow_dispatch" == true && -n "${OCTOPUS_COUNCIL_DEFAULT_PROVIDERS:-}" &&
          "${OCTOPUS_COUNCIL_DEFAULT_PROVIDERS:-}" != auto ]] && octo_preflight_in_roster opencode; then
        opencode_admission=true
    fi

    # Automatic research selects its fleet after admission. Confirm an
    # unpinned OpenCode candidate there, never during broad inspection.
    if [[ "$check_context" == auto-dispatch && -z "$selected_provider" &&
          "${OCTOPUS_COUNCIL_DEFAULT_PROVIDERS:-auto}" == auto ]] &&
       (cd "$opencode_workdir" && command -v opencode >/dev/null 2>&1); then
        local oc_status oc_reason oc_remediation
        IFS='|' read -r oc_status oc_reason oc_remediation < <(_octo_provider_static_readiness opencode "$opencode_workdir")
        if [[ "$oc_status" != missing ]]; then
            case "$oc_reason" in
                ready|live-check-required|auth-missing) opencode_admission=true ;;
            esac
        fi
    fi

    local broad_cache=true
    if [[ "$selected_provider" == vibe || "$opencode_admission" == true || "$exact_aiapi" == true ]]; then
        broad_cache=false
    fi

    # Fixed panels never consume or populate the broad discovery cache.
    if [[ -n "${OCTOPUS_PREFLIGHT_PROVIDERS:-}" ]]; then
        local panel_report panel_args=(--json --providers "$OCTOPUS_PREFLIGHT_PROVIDERS")
        if [[ -n "${OCTOPUS_PREFLIGHT_REPORT:-}" ]]; then
            panel_args+=(--report-in "$OCTOPUS_PREFLIGHT_REPORT" --run-id "${OCTOPUS_PREFLIGHT_RUN_ID:-}")
        fi
        panel_report="$("$preflight_env" -u BASH_ENV "WORKSPACE_DIR=$WORKSPACE_DIR" "$preflight_bash" "${_preflight_registry_dir}/../helpers/preflight.sh" "${panel_args[@]}")" || return 1
        # Panel inspection stays static. Actual dispatch must confirm only its
        # selected OpenCode seat before accepting or rejecting static evidence.
        if [[ "$selected_opencode" == true ]] ||
           { [[ "$workflow_dispatch" == true ]] &&
             jq -e '.results | any(.provider == "opencode")' <<< "$panel_report" >/dev/null; }; then
            local panel_opencode
            panel_opencode="$(octo_provider_readiness_result opencode live "$opencode_workdir")" || return 1
            panel_report="$(jq --argjson readiness "$panel_opencode" '
                .results |= (if any(.[]; .provider == "opencode")
                    then map(if .provider == "opencode" then $readiness else . end)
                    else . + [$readiness] end) |
                .providers_ready = ([.results[] | select(.status == "available")] | length) |
                .providers_degraded = ([.results[] | select(.status != "available")] | length)
            ' <<< "$panel_report")" || return 1
        fi
        jq -e '.providers_degraded == 0' <<< "$panel_report" >/dev/null || { log ERROR "Required provider panel is not ready"; return 1; }
        if [[ "$check_context" == auto-dispatch ]] &&
           jq -e '.results | any(.provider == "opencode" and .status == "available")' <<< "$panel_report" >/dev/null; then
            _octo_opencode_research_ready=true
        fi
        if [[ ",$OCTOPUS_PREFLIGHT_PROVIDERS," == *,codex,* ]]; then
            check_codex_auth_freshness || return 1
        fi
        [[ -d "$WORKSPACE_DIR" ]] || init_workspace
        return 0
    fi

    # Performance: Return cached result if valid (unless forced)
    # Selected Vibe checks inspect the keyring that automatic scans defer.
    if [[ "$force_check" != "true" && "$broad_cache" == true ]] && preflight_cache_valid; then
        local cached_status
        cached_status=$(preflight_cache_read)
        if [[ "$cached_status" == "0" ]]; then
            log DEBUG "Preflight check: using cached result (passed)"
            return 0
        fi
    fi

    log INFO "Running pre-flight checks... 🐙"
    local errors=0
    local providers_found=0 ready_provider_count=0 codex_auth=false
    local readiness status reason remediation provider available_providers=""
    local other_ready_providers=""
    local candidate_ids=() candidate_statuses=() candidate_reasons=() candidate_remediations=()
    local candidate_index=0 roster="" roster_rc=0 candidates

    # A pinned council roster is checked seat by seat, Claude included;
    # otherwise any one independent provider is enough.
    roster="$(octo_preflight_roster)" || roster_rc=$?
    if [[ "$roster_rc" -ne 0 ]]; then
        log ERROR "OCTOPUS_COUNCIL_DEFAULT_PROVIDERS is not a valid council roster: ${OCTOPUS_COUNCIL_DEFAULT_PROVIDERS}"
        preflight_cache_write "1" "$broad_cache"
        return 1
    fi
    if [[ -n "$roster" ]]; then
        _octo_vibe_check_context=selected
        candidates="$roster"
        echo -e "Checking the council roster from OCTOPUS_COUNCIL_DEFAULT_PROVIDERS: ${CYAN}${roster//$'\n'/ }${NC}"
    elif [[ "$selected_provider" == vibe ]]; then
        _octo_vibe_check_context=selected
        candidates=vibe
    elif [[ "$selected_opencode" == true ]]; then
        candidates=opencode
    else
        candidates="$(_preflight_provider_candidates)"
    fi
    if [[ "$selected_opencode" == true ]] &&
       [[ " ${candidates//$'\n'/ } " != *" opencode "* ]]; then
        candidates="${candidates}${candidates:+$'\n'}opencode"
    fi

    local roster_unchecked=""
    for provider in $candidates; do
        if [[ -n "$roster" ]] && ! octo_preflight_seat_checkable "$provider"; then
            roster_unchecked="${roster_unchecked}${roster_unchecked:+ }${provider}"
            continue
        fi
        if [[ "$provider" == opencode ]]; then
            readiness="$(octo_provider_readiness_result "$provider" static "$opencode_workdir")"
        else
            readiness="$(octo_provider_readiness_result "$provider" static)"
        fi
        { IFS= read -r -d '' status; IFS= read -r -d '' reason; IFS= read -r -d '' remediation; } < <(_octo_readiness_json_fields "$readiness" status reason_code remediation)
        # Only an OpenCode seat selected for dispatch, individually or through
        # a workflow's pinned roster, can confirm its login.
        if [[ "$provider" == opencode && "$opencode_admission" == true ]] &&
           [[ "$status" == available || "$reason" == live-check-required || "$reason" == auth-missing ]]; then
            readiness="$(octo_provider_readiness_result "$provider" live "$opencode_workdir")"
            { IFS= read -r -d '' status; IFS= read -r -d '' reason; IFS= read -r -d '' remediation; } < <(_octo_readiness_json_fields "$readiness" status reason_code remediation)
        fi
        candidate_ids+=("$provider")
        candidate_statuses+=("$status")
        candidate_reasons+=("$reason")
        candidate_remediations+=("$remediation")
        if [[ "$status" != "missing" ]]; then
            ((providers_found++)) || true
        fi
        if [[ "$status" == "available" ]]; then
            if [[ "$provider" == opencode && "$opencode_admission" == true &&
                  "$check_context" == auto-dispatch ]]; then
                _octo_opencode_research_ready=true
            fi
            ((ready_provider_count++)) || true
            available_providers="${available_providers}${available_providers:+ }${provider}"
            if [[ "$provider" == "codex" ]]; then
                codex_auth=true
            else
                other_ready_providers="${other_ready_providers}${other_ready_providers:+ }${provider}"
            fi
        fi
    done

    # A pinned roster needs every seat ready.
    if [[ -n "$roster" ]]; then
        local roster_unready=""
        for ((candidate_index=0; candidate_index<${#candidate_ids[@]}; candidate_index++)); do
            provider="${candidate_ids[$candidate_index]}"
            status="${candidate_statuses[$candidate_index]}"
            if [[ "$status" == "available" ]]; then
                echo -e "  ${GREEN}✓${NC} ${provider}"
            else
                echo -e "  ${RED}✗${NC} ${provider}: ${status} (${candidate_reasons[$candidate_index]}) ${candidate_remediations[$candidate_index]}"
                roster_unready="${roster_unready}${roster_unready:+ }${provider}"
            fi
        done
        for provider in $roster_unchecked; do
            echo -e "  ${DIM}-${NC} ${provider}: not checked (the registry gives it no provider detection; the council checks it when it dispatches)"
        done
        if [[ -n "$roster_unready" ]]; then
            echo ""
            echo -e "${YELLOW}Council roster seat(s) not ready: ${roster_unready}${NC}"
            octo_preflight_sandbox_note
            preflight_cache_write "1" "$broad_cache"
            return 1
        fi
    fi

    # Without a pinned roster, at least one detectable provider must work.
    # Pinned rosters were checked above; unchecked seats stay unchecked.
    if [[ -z "$roster" && "$providers_found" -eq 0 ]]; then
        echo ""
        echo -e "${RED}╔═══════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${RED}║  ❌ NO AI PROVIDERS FOUND                                     ║${NC}"
        echo -e "${RED}╚═══════════════════════════════════════════════════════════════╝${NC}"
        echo ""
        echo -e "Claude Octopus needs at least ${YELLOW}ONE${NC} external AI provider."
        echo ""
        echo -e "${CYAN}Quick option 1: Install Codex CLI (OpenAI)${NC}"
        echo -e "  npm install -g @openai/codex"
        echo -e "  codex login  ${DIM}# OAuth recommended${NC}"
        echo ""
        echo -e "${CYAN}Quick option 2: Install Antigravity CLI (Google)${NC}"
        echo -e "  agy          ${DIM}# complete browser sign-in when prompted${NC}"
        echo ""
        echo -e "${CYAN}Quick option 3: Install Cursor Agent CLI${NC}"
        echo -e "  curl -fsSL https://cursor.com/install | bash"
        echo -e "  agent login  ${DIM}# Cursor session${NC}"
        echo ""
        echo -e "Run ${GREEN}/octo:setup${NC} to configure these or another supported provider."
        echo ""
        preflight_cache_write "1" "$broad_cache"
        return 1
    fi

    # Check if at least one provider is authenticated
    if [[ -z "$roster" && "$ready_provider_count" -eq 0 ]]; then
        echo ""
        echo -e "${YELLOW}╔═══════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${YELLOW}║  ⚠️  PROVIDERS FOUND BUT NOT READY                            ║${NC}"
        echo -e "${YELLOW}╚═══════════════════════════════════════════════════════════════╝${NC}"
        echo ""
        for ((candidate_index=0; candidate_index<${#candidate_ids[@]}; candidate_index++)); do
            provider="${candidate_ids[$candidate_index]}"
            status="${candidate_statuses[$candidate_index]}"
            remediation="${candidate_remediations[$candidate_index]}"
            [[ "$status" == "degraded" ]] || continue
            echo -e "${CYAN}${provider}:${NC} ${remediation}"
        done
        echo ""
        octo_preflight_sandbox_note
        echo -e "Run ${GREEN}/octo:setup${NC} for guided configuration."
        echo ""
        preflight_cache_write "1" "$broad_cache"
        return 1
    fi

    # Show what's available
    log INFO "Available providers: $available_providers"

    # v8.48: Codex OAuth token freshness check (P1-A)
    # Warn early if token is expired/expiring — saves a failed smoke test round-trip
    if [[ "$codex_auth" == "true" ]]; then
        if ! check_codex_auth_freshness; then
            # A pinned codex seat needs a live token; another ready seat is no
            # substitute. Without a roster, degrade gracefully as before.
            if [[ -n "$roster" ]]; then
                echo ""
                echo -e "${YELLOW}Council roster seat(s) not ready: codex (OAuth token expired; run: codex login)${NC}"
                octo_preflight_sandbox_note
                preflight_cache_write "1" "$broad_cache"
                return 1
            fi
            # Token expired but another authenticated provider may still work — degrade gracefully
            if [[ "$ready_provider_count" -gt 1 ]]; then
                log WARN "Codex OAuth expired; continuing with other ready providers: $other_ready_providers"
            else
                log ERROR "Codex OAuth expired and no other authenticated provider"
                preflight_cache_write "1" "$broad_cache"
                return 1
            fi
        fi
    fi

    # Check Claude CLI (optional - for grapple/squeeze)
    if command -v claude &>/dev/null; then
        log DEBUG "Claude CLI: $(command -v claude)"
    fi

    # v8.16: Detect enterprise backend
    detect_enterprise_backend

    # Check workspace
    if [[ ! -d "$WORKSPACE_DIR" ]]; then
        log WARN "Workspace not initialized. Running init..."
        init_workspace
    fi

    # Legacy plugin name warning (Issue #196)
    # Detect if user still has the old "claude-octopus" install alongside or instead of "octo"
    local claude_plugins_dir="$HOME/.claude/plugins"
    if [[ -d "$claude_plugins_dir/cache/nyldn-plugins/claude-octopus" ]]; then
        log WARN "Legacy install detected: 'claude-octopus' (renamed to 'octo' in v9.0)"
        echo -e "${YELLOW}⚠${NC}  You have a leftover 'claude-octopus' install that causes 'not found in marketplace'."
        echo -e "   Fix: ${CYAN}claude plugin uninstall claude-octopus && claude plugin install octo@nyldn-plugins${NC}"
    fi

    # Check for potentially conflicting plugins (informational only)
    local conflicts=0

    if [[ -d "$claude_plugins_dir/oh-my-claude-code" ]]; then
        log WARN "Detected: oh-my-claude-code (has own cost-aware routing)"
        ((conflicts++)) || true
    fi

    if [[ -d "$claude_plugins_dir/claude-flow" ]]; then
        log WARN "Detected: claude-flow (may spawn competing subagents)"
        ((conflicts++)) || true
    fi

    if [[ -d "$claude_plugins_dir/agents" ]] || [[ -d "$claude_plugins_dir/wshobson-agents" ]]; then
        log WARN "Detected: wshobson/agents (large context consumption)"
        ((conflicts++)) || true
    fi

    if [[ $conflicts -gt 0 ]]; then
        log INFO "Found $conflicts potentially overlapping orchestrator(s)"
        log INFO "  Claude Octopus uses external CLIs, so conflicts are unlikely"
    fi

    if [[ $errors -gt 0 ]]; then
        log ERROR "$errors pre-flight check(s) failed"
        preflight_cache_write "1" "$broad_cache"
        return 1
    fi

    if [[ -n "$roster_unchecked" ]]; then
        log INFO "Preflight completed with unchecked council seats: $roster_unchecked"
    else
        log INFO "Pre-flight checks passed 🐙"
        echo -e "${GREEN}✓${NC} All 8 tentacles accounted for and ready to work!"
    fi

    # v8.19: Provider smoke test (Issue #34)
    if ! provider_smoke_test "$force_check"; then
        log ERROR "Provider smoke test failed"
        preflight_cache_write "1" "$broad_cache"
        return 1
    fi

    # A selected-only result cannot replace the general discovery cache.
    [[ "$broad_cache" == true ]] || return 0

    # A provider that failed inconclusively is excluded only in this process, so
    # do not cache a pass that would let the next run skip checking it again.
    if declare -f octo_quota_needs_recheck >/dev/null 2>&1 && octo_quota_needs_recheck; then
        preflight_cache_write "1" "$broad_cache"
    else
        preflight_cache_write "0" "$broad_cache"  # Cache success
    fi
    return 0
}
